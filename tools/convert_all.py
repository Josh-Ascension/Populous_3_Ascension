#!/usr/bin/env python3
"""Convert an extracted GOG copy of Populous: The Beginning into gamedata/.

    tools/convert_all.py --src <extracted game dir> --out <dir> [--player]
    tools/convert_assets.sh <extracted game dir>          (thin wrapper, as before)

This is the ONE step list (CLAUDE.md rule 3: every file in gamedata/ comes out
of a checked-in script). `convert_assets.sh` calls it for the developer
profile; the tester build ships it frozen (tools/release/freeze_converter.sh)
and the game's first-run setup runs it with --player (docs/release/README.md
section 3.2 / 3.3).

Profiles
  default   writes the converted files straight into --out (default: the repo's
            gamedata/), every step, the test-only ones included.
  --player  converts into a temp folder under --out, then writes
              <out>/gamedata.zip   ZIP_STORED, entries "gamedata/<path>"
              <out>/gamedata.json  {"converter_version", "exe_sha256",
                                    "constant_sha256", "file_count",
                                    "skipped", "profile_skipped"}
            and deletes the temp folder. --out is required.

Skipped with --player (and why)
  x86 oracle (x86_oracle.py, oracle_cases.py)  test fixtures only (gamedata/
                  oracle/, 117 MB, read by test_engine_oracle). With the
                  level variants below these are the only steps that need
                  `unicorn`, so the player build does not bundle it (the
                  audio step's low-quality codec is plain Python:
                  sdt_lowcodec.py)
  alpha/tint check (verify_alpha.py)           a self-test, writes nothing
  HD cursors (convert_cursors_hd.py)           needs torch + spandrel + an
                  ESRGAN model download (hundreds of MB); already optional
  level model variants (convert_level_variants.py)  runs the exe's level
                  loader in Unicorn (game read from --src); without
                  gamedata/level_variants.json Main.gd falls back to a per-cell
                  hash for level-placed dwellings (wrong variant, so wrong
                  front point, for some huts)
  test level levl9990 (make_test_level.py)     a test fixture
  vertex point clouds (export_models.py)       debug output, faces undecoded;
                  nothing in the game loads gamedata/models/

Skipped when ffmpeg/ffprobe are missing (any profile; "WARN <msg>", and the
step names go in the manifest's "skipped"): the boot logo FMV (convert_fmv.py)
and the media step (convert_media.py: FMV stills, drone music).
ffmpeg is looked for beside the executable (frozen build) first, then PATH.

Protocol on stdout, one flushed line each (child scripts write to stderr):
  PROGRESS <i>/<n> <step name>   before each step
  WARN <message>
  DONE                           last line, exit 0
  ERROR <message>                on failure, exit 1 (exit 2: bad input, e.g.
                                 a game build other than GOG 1.02)
"""
import argparse
import hashlib
import json
import os
import runpy
import shutil
import subprocess
import sys
import time
import zipfile

CONVERTER_VERSION = 1
CONSTANT_SHA256 = "e905e513c798171d5540082565b8addc9f54e5851006b56e8d1976687ba42f24"
CAMPAIGN_LEVEL_BYTES = 192137
V102_FILES = "v102_files.json"   # tools/make_v102_files.py   # campaign maps; the rest are stubs

if getattr(sys, "frozen", False):
    TOOLS = getattr(sys, "_MEIPASS", os.path.dirname(sys.executable))
    EXE_DIR = os.path.dirname(sys.executable)
    REPO = None
else:
    TOOLS = os.path.dirname(os.path.abspath(__file__))
    EXE_DIR = TOOLS
    REPO = os.path.abspath(os.path.join(TOOLS, ".."))
if TOOLS not in sys.path:
    sys.path.insert(0, TOOLS)
import exe_tables   # which copies of D3DPopTB.exe convert correctly

# Real stdout is kept for the protocol; fd 1 is pointed at stderr so nothing a
# child script (or a subprocess it spawns) prints can interleave with it.
_PROTO = None


def modified_copy(game):
    """The copy's data files against the retail 1.02 list (tools/v102_files.json):
    None when identical, else counts and the first names of what is changed,
    added or missing. A community patch (1.6 keeps the 1.02 exe and changes 69
    data files) converts fine; this only records whose data it was, so a bug
    report's log says so. Never fatal."""
    try:
        import make_v102_files
        with open(os.path.join(TOOLS, V102_FILES)) as f:
            ref = json.load(f)["files"]
        changed, added, missing = make_v102_files.compare(game, ref)
    except Exception as e:
        print("modified-copy check skipped: %s" % e)
        return None
    if not (changed or added or missing):
        return None
    return {"changed_count": len(changed), "added_count": len(added),
            "missing_count": len(missing), "changed": changed[:40],
            "added": added[:20], "missing": missing[:40]}


def missing_note(game):
    """One sentence naming the files this copy lacks, for the message a player
    sees when a step fails: everything at once, not one file per attempt."""
    mod = modified_copy(game)
    if not mod or not mod["missing_count"]:
        return ""
    first = mod["missing"][:6]
    more = mod["missing_count"] - len(first)
    return (". This copy of the game lacks %d of the original 1.02 files (%s%s). "
            "The GOG installer, or a fresh GOG or Steam install, has them all."
            % (mod["missing_count"], ", ".join(first),
               " and %d more" % more if more > 0 else ""))


UW_OUTPUTS = ("levluw", "uw_frontend.json", "uw_fe_art")


def drop_uw(out):
    """Remove what the Undiscovered Worlds steps wrote, so the game sees a copy
    without the expansion rather than half of it."""
    for name in UW_OUTPUTS:
        p = os.path.join(out, name)
        if os.path.isdir(p):
            shutil.rmtree(p)
        elif os.path.exists(p):
            os.remove(p)


def _claim_stdout():
    global _PROTO
    sys.stdout.flush()
    _PROTO = os.fdopen(os.dup(1), "w", buffering=1, encoding="utf-8")
    os.dup2(2, 1)
    sys.stdout = sys.stderr


def say(line):
    out = _PROTO or sys.stdout
    out.write(line + "\n")
    out.flush()


class Fail(Exception):
    def __init__(self, msg, code=1):
        super().__init__(msg)
        self.code = code


def _find_ci(base, rel):
    """Case-insensitive path lookup under base (GOG extracts vary in case)."""
    cur = base
    for part in rel.replace("\\", "/").split("/"):
        try:
            names = os.listdir(cur)
        except OSError:
            return None
        hit = next((n for n in names if n.lower() == part.lower()), None)
        if hit is None:
            return None
        cur = os.path.join(cur, hit)
    return cur


def _step_levels(ctx):
    n = h = 0
    levels = os.path.join(ctx.game, "levels")
    names = sorted(os.listdir(levels))
    for f in names:
        if f.lower().startswith("levl") and f.lower().endswith(".dat"):
            p = os.path.join(levels, f)
            if os.path.getsize(p) == CAMPAIGN_LEVEL_BYTES:
                shutil.copyfile(p, os.path.join(ctx.out, f))
                n += 1
    # The .hdr sidecar: level name + spell/building masks (level-dat.md).
    for f in names:
        if f.lower().startswith("levl") and f.lower().endswith(".hdr"):
            if os.path.exists(os.path.join(ctx.out, f[:-4] + ".dat")):
                shutil.copyfile(os.path.join(levels, f), os.path.join(ctx.out, f))
                h += 1
    print("copied %d campaign levels, %d level headers" % (n, h))


def _g(c):
    return [c.game, c.out]


# ---- the step list ---------------------------------------------------------
# (name, kind, payload, flags). kind "py": payload = (module, args fn), run
# in-process as __main__ with sys.argv set; kind "fn": payload = callable(ctx).
# flags: "dev" = skipped with --player (reasons in the header),
#        "ffmpeg" = needs ffmpeg, "uw"/"uwexe" = only when those files exist,
#        "soft" = a failure is reported and ignored.
STEPS = [
    ("levels (campaign maps + headers)", "fn", _step_levels, ()),
    ("Undiscovered Worlds level set (levluw/)", "py",
     ("import_expansion_levels", lambda c: [os.path.join(c.game, "levluw"), c.out]), ("uw",)),
    ("Undiscovered Worlds scripts and headers", "py", ("convert_uw_levels", _g), ("uw",)),
    ("spell table (from D3DPopTB.exe)", "py", ("convert_spell_table", _g), ()),
    ("key table (from D3DPopTB.exe)", "py", ("convert_key_table", _g), ()),
    ("building/person types (D3DPopTB.exe + constant.dat)", "py",
     ("convert_building_types", _g), ()),
    ("x86 oracle self-test (D3DPopTB.exe in Unicorn)", "py",
     ("x86_oracle", lambda c: []), ("dev",)),
    ("x86 oracle fixtures", "py", ("oracle_cases", _g), ("dev",)),
    ("commands + action cursors (D3DPopTB.exe)", "py", ("convert_commands", _g), ()),
    ("messages + strings (D3DPopTB.exe + language/lang00.dat)", "py",
     ("convert_messages", _g), ()),
    ("named colours (per pal0-*.dat)", "py", ("convert_named_colours", _g), ()),
    ("campaign objectives (OBJECTIV.DAT + LEVLSPC2.DAT)", "py",
     ("decode_objectives",
      lambda c: [c.game, "-o", os.path.join(c.out, "objectives.json")]), ()),
    ("camera presets (VCONFIG0.DAT)", "py", ("convert_camera", _g), ()),
    ("gameplay constants (levels/constant.dat)", "py", ("convert_constants", _g), ()),
    ("sprites", "py", ("convert_sprites", _g), ()),
    ("unit animations (VSTART/VFRA/VELE)", "py", ("convert_animations", _g), ()),
    ("tribe colours", "py", ("tribe_sprites", _g), ()),
    # bigfade BEFORE cliff: the remap works on bigf0's palette index, which
    # convert_bigfade writes into bigfade_<x>.png's alpha channel.
    ("bigfade (altitude/light colour texture)", "py", ("convert_bigfade", _g), ()),
    ("cliff0 (index remap)", "py", ("convert_cliff", _g), ()),
    ("alpha/tint tables check (verify_alpha)", "py",
     ("verify_alpha", lambda c: [c.game]), ("dev",)),
    ("audio", "py", ("convert_audio", _g), ()),
    ("ui (icons, cursors, title screen)", "py", ("convert_ui", _g), ()),
    ("HD cursors (torch ESRGAN, optional)", "py",
     ("convert_cursors_hd", _g), ("dev", "soft")),
    ("encyclopaedia (D3DPopTB.exe tables, hfx0-0)", "py",
     ("convert_encyclopaedia", _g), ()),
    ("menus + front-end fonts (D3DPopTB.exe menu table)", "py", ("convert_menus", _g), ()),
    ("Undiscovered Worlds front end (D3DPopTBUW.exe)", "py",
     ("convert_uw_front_end", _g), ("uw", "uwexe")),
    ("misc (loading logo, rolling-demo playlist, d3d textures)", "py",
     ("convert_misc_art", _g), ()),
    ("credits (data/credits.txt)", "py", ("convert_credits", _g), ()),
    ("rolling demo replays (rddata/)", "py",
     ("rolling_demo", lambda c: [os.path.join(c.game, "rddata"),
                                 os.path.join(c.game, "levels"),
                                 os.path.join(c.out, "misc", "rolling_demo")]), ()),
    ("boot logo FMV (frame sequence + wav)", "py", ("convert_fmv", _g), ("ffmpeg",)),
    ("landscape textures (BL320 per-theme atlases)", "py", ("convert_landscape", _g), ()),
    ("enhanced ground materials (upscale + normal maps)", "py", ("enhance_textures", _g), ()),
    ("backgrounds and skies", "py", ("convert_backgrounds", _g), ()),
    ("panel chrome", "py", ("convert_panel", _g), ()),
    ("effects (spell glyphs, captions, blast frames)", "py", ("convert_effects", _g), ()),
    ("Ascension Blast frames (4x)", "py", ("upscale_blast_sprites", lambda c: [c.out]), ()),
    ("chimney smoke", "py", ("convert_smoke", _g), ()),
    ("building footprints", "py", ("convert_footprints", _g), ()),
    ("model ids (D3DPopTB.exe tables + OBJS0-* remap)", "py", ("convert_model_ids", _g), ()),
    ("model meshes (OBJS/FACS/PNTS -> models0-*.obj)", "py",
     ("convert_models", lambda c: [c.game, os.path.join(c.out, "models")]), ()),
    ("computer-player AI (disassembled scripts + attributes)", "py",
     ("dump_ai_scripts", lambda c: ["--all", os.path.join(c.game, "levels"),
                                    os.path.join(c.out, "ai")]), ()),
    ("media (FMV stills, ambient drone music)", "py", ("convert_media", _g), ("ffmpeg",)),
    # Runs the engine's level loader in Unicorn (the game from --src, the
    # levels from gamedata/levl*.dat above). Unicorn is not in the player build.
    ("level model variants (level loader in Unicorn)", "py",
     ("convert_level_variants", lambda c: ["--src", c.game, c.out]), ("dev",)),
    ("test level levl9990 (every spell and building)", "py",
     ("make_test_level", lambda c: ["2128", "9990", c.out]), ("dev",)),
    ("models (vertex point clouds, debug)", "py",
     ("export_models", lambda c: [c.game, os.path.join(c.out, "models")]), ("dev",)),
]


def step_modules():
    """Module names run in-process (the freeze script feeds these to PyInstaller)."""
    return [s[2][0] for s in STEPS if s[1] == "py"]


class Ctx:
    pass


def find_innoextract():
    """innoextract beside the executable (frozen build: converter/innoextract/)
    first, then PATH; the path or None."""
    name = "innoextract" + (".exe" if os.name == "nt" else "")
    for d in (os.path.join(EXE_DIR, "innoextract"), EXE_DIR):
        p = os.path.join(d, name)
        if os.path.isfile(p):
            return p
    return shutil.which("innoextract")


# The installer route reads only what the converters read; the FMV folder and
# the GOG wrapper files stay packed (smaller temp folder, faster).
INSTALLER_SKIP = ("app/", "tmp/", "commonappdata/", "__redist/", "__support/")


def unpack_installer(installer, dest):
    """Unpack the GOG offline installer (setup_populous_the_beginning_*.exe and
    its .bin parts beside it) into `dest` with innoextract --gog, and return
    the game folder inside it. Fail with a plain message when innoextract is
    missing or cannot read the file."""
    tool = find_innoextract()
    if not tool:
        raise Fail("innoextract was not found, so the installer cannot be unpacked; "
                   "install the game and choose its folder instead", 2)
    shutil.rmtree(dest, ignore_errors=True)
    os.makedirs(dest)
    print("unpacking %s with %s" % (installer, tool))
    proc = subprocess.Popen([tool, "--gog", "--silent", "--progress=0", "-d", dest, installer],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    # Setup kills the converter outright on Cancel or quit, which would leave
    # this child unpacking on its own: name it, so Setup can stop it too.
    say("CHILD %d" % proc.pid)
    output = proc.communicate()[0]
    print(output[-2000:])
    if proc.returncode != 0:
        lines = [l.strip() for l in output.splitlines()
                 if l.strip() and not l.strip().startswith("Done")]
        tail = lines[-1:] or ["exit code %d" % proc.returncode]
        raise Fail("this file is not a GOG installer innoextract can read (%s)" % tail[0], 2)
    for top in sorted(os.listdir(dest)):
        if top.lower() + "/" in INSTALLER_SKIP:
            shutil.rmtree(os.path.join(dest, top), ignore_errors=True)
    # Older GOG installers put the game under app/; this one at the top.
    for cand in (dest, os.path.join(dest, "app")):
        if _find_ci(cand, "D3DPopTB.exe"):
            return cand
    raise Fail("the installer unpacked, but it holds no D3DPopTB.exe; is it the "
               "Populous: The Beginning installer?", 2)


def find_ffmpeg():
    """ffmpeg+ffprobe beside the executable (frozen build) first, then PATH; the dir or None."""
    suffix = ".exe" if os.name == "nt" else ""
    for d in (EXE_DIR, os.path.join(EXE_DIR, "ffmpeg"), os.path.join(EXE_DIR, "bin")):
        if (os.path.isfile(os.path.join(d, "ffmpeg" + suffix))
                and os.path.isfile(os.path.join(d, "ffprobe" + suffix))):
            return d
    a, b = shutil.which("ffmpeg"), shutil.which("ffprobe")
    if a and b:
        return os.path.dirname(a)
    return None


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_source(game):
    if not os.path.isdir(game):
        raise Fail("source folder not found: %s" % game, 2)
    for d in ("data", "levels"):
        if not _find_ci(game, d):
            raise Fail("%s has no %s/ folder; pick the folder that holds data/, "
                       "levels/ and objects/" % (game, d), 2)
    exe = _find_ci(game, "D3DPopTB.exe")
    const = _find_ci(game, "levels/constant.dat")
    if not exe:
        raise Fail("D3DPopTB.exe not found in %s; this is not the GOG install" % game, 2)
    if not const:
        raise Fail("levels/constant.dat not found in %s" % game, 2)
    he, hc = sha256(exe), sha256(const)
    # Any copy whose tables are the retail 1.02 ones converts to the same files.
    with open(exe, "rb") as f:
        tables = exe_tables.tables_sha256(f.read())
    if tables != exe_tables.TABLES_SHA256:
        raise Fail("D3DPopTB.exe does not hold the 1.02 tables. Its SHA-256 is "
                   "%s (%d bytes); the tables' is %s. The converters read them at fixed addresses, "
                   "so this build would convert into garbage. If this copy came from "
                   "elsewhere (a CD, a patch), please report the hash at "
                   "https://github.com/Josh-Ascension/Populous_3_Ascension/issues"
                   % (he, os.path.getsize(exe), tables or "unreadable"), 2)
    if hc != CONSTANT_SHA256:
        raise Fail("levels/constant.dat is not the supported version. Its SHA-256 is "
                   "%s, expected %s." % (hc, CONSTANT_SHA256), 2)
    return he, hc


def unix_newlines():
    """On Windows, make every step's text files UTF-8 with "\n" line ends, as on
    macOS and Linux, so the converter's output is byte-identical on every
    platform (Windows text mode defaults to the cp1252 code page and turns each
    "\n" into "\r\n"). The steps
    run in-process (run_py), so one wrapper around open() covers all of them;
    an explicit encoding=/newline= or a binary mode is left alone."""
    import builtins
    if os.name != "nt" or getattr(builtins.open, "_unix_newlines", False):
        return
    real = builtins.open

    def open_lf(file, mode="r", buffering=-1, encoding=None, errors=None, newline=None, *a, **k):
        if "b" not in mode:
            if encoding is None:
                encoding = "utf-8"    # not the Windows locale code page (cp1252)
            if newline is None and any(c in mode for c in "wax+"):
                newline = "\n"
        return real(file, mode, buffering, encoding, errors, newline, *a, **k)
    open_lf._unix_newlines = True
    builtins.open = open_lf


def run_py(module, argv):
    saved = sys.argv
    sys.argv = [module + ".py"] + [str(a) for a in argv]
    try:
        runpy.run_module(module, run_name="__main__", alter_sys=False)
    except SystemExit as e:
        if e.code not in (None, 0):
            raise Fail("%s exited with %r" % (module, e.code))
    finally:
        sys.argv = saved


def write_zip(root, zip_path):
    names = []
    for dp, dn, fn in os.walk(root):
        dn.sort()
        for f in fn:
            if f != ".DS_Store":
                names.append(os.path.relpath(os.path.join(dp, f), root).replace(os.sep, "/"))
    names.sort()
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_STORED, allowZip64=True) as z:
        for rel in names:
            zi = zipfile.ZipInfo("gamedata/" + rel, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_STORED
            zi.external_attr = 0o644 << 16
            with open(os.path.join(root, rel), "rb") as src, \
                    z.open(zi, "w", force_zip64=True) as dst:
                shutil.copyfileobj(src, dst, 1 << 20)
    return len(names)


def main(argv=None):
    unix_newlines()
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--src", required=True, help="the game folder, or the GOG offline installer .exe (unpacked with innoextract)")
    ap.add_argument("--out", help="output dir (default: the repo's gamedata/; "
                                  "required with --player)")
    ap.add_argument("--player", action="store_true", help="tester profile: zip + manifest")
    ap.add_argument("--skip", action="append", default=[], metavar="TEXT",
                    help="developer aid: also skip every step whose name contains TEXT "
                         "(repeatable; e.g. --skip oracle, which takes about an hour)")
    args = ap.parse_args(argv)

    _claim_stdout()
    t0 = time.time()
    tmp = None
    unpacked = None
    try:
        game = os.path.abspath(args.src)
        if args.player and not args.out:
            raise Fail("--player needs --out", 2)
        if not args.out and REPO is None:
            raise Fail("--out is required in the frozen converter", 2)
        out = os.path.abspath(args.out) if args.out else os.path.join(REPO, "gamedata")
        if os.path.isfile(game):
            # The GOG offline installer: unpack it first (the only route on a
            # Mac without Windows), then convert from the unpacked folder.
            say("PROGRESS 0/1 unpacking the installer")
            unpacked = os.path.join(out, "installer_tmp")
            game = unpack_installer(game, unpacked)
        exe_sha, const_sha = check_source(game)
        os.environ["POP_GAME_DIR"] = game   # twin_match / x86_oracle read the game from here
        # Fail early and clearly rather than halfway through. Unicorn is only
        # needed by the developer-only steps (oracle, level variants).
        for mod in ("pefile", "capstone", "PIL") + (() if args.player else ("unicorn",)):
            try:
                __import__(mod)
            except ImportError:
                raise Fail("the converter is missing the Python module '%s'" % mod, 2)

        ffdir = find_ffmpeg()
        if ffdir:
            os.environ["PATH"] = ffdir + os.pathsep + os.environ.get("PATH", "")
        have_uw = bool(_find_ci(game, "levluw"))
        have_uwexe = bool(_find_ci(game, "D3DPopTBUW.exe"))

        steps, skipped, profile_skipped = [], [], []
        for s in STEPS:
            name, flags = s[0], s[3]
            if any(t.lower() in name.lower() for t in args.skip):
                profile_skipped.append(name)
            elif "dev" in flags and args.player:
                profile_skipped.append(name)
            elif "uw" in flags and not have_uw:
                pass
            elif "uwexe" in flags and not have_uwexe:
                pass
            elif "ffmpeg" in flags and not ffdir:
                say("WARN ffmpeg/ffprobe not found; skipping '%s'" % name)
                skipped.append(name)
            else:
                steps.append(s)

        if args.player:
            os.makedirs(out, exist_ok=True)
            tmp = os.path.join(out, "convert_tmp")
            shutil.rmtree(tmp, ignore_errors=True)
            work = os.path.join(tmp, "gamedata")
        else:
            work = out
        os.makedirs(work, exist_ok=True)

        ctx = Ctx()
        ctx.game, ctx.out = game, work
        n = len(steps)
        uw_failed = None
        for i, (name, kind, payload, flags) in enumerate(steps, 1):
            say("PROGRESS %d/%d %s" % (i, n, name))
            print("== %s ==" % name)
            if uw_failed and "uw" in flags:
                continue
            try:
                if kind == "fn":
                    payload(ctx)
                else:
                    run_py(payload[0], payload[1](ctx))
            except Exception as e:
                if not isinstance(e, Fail):
                    import traceback
                    traceback.print_exc()
                if "soft" in flags:
                    say("WARN %s failed (non-fatal): %s" % (name, e))
                    continue
                if "uw" in flags and args.player:
                    # The main game is whole without the expansion.
                    uw_failed = "%s: %s" % (name, e)
                    say("WARN left Undiscovered Worlds out: %s" % uw_failed)
                    drop_uw(work)
                    continue
                raise Fail("step '%s' failed: %s%s"
                           % (name, e, missing_note(game) if args.player else ""))

        if args.player:
            zip_path = os.path.join(out, "gamedata.zip")
            count = write_zip(work, zip_path)
            manifest = {"converter_version": CONVERTER_VERSION, "exe_sha256": exe_sha,
                        "exe_tables_sha256": exe_tables.TABLES_SHA256,
                        "constant_sha256": const_sha, "file_count": count,
                        "skipped": skipped, "profile_skipped": profile_skipped}
            if uw_failed:
                manifest["uw_left_out"] = uw_failed
            mod = modified_copy(game)
            if mod:
                manifest["modified"] = mod
                print("MODIFIED_COPY %d changed, %d added, %d missing (first changed: %s)"
                      % (mod["changed_count"], mod["added_count"], mod["missing_count"],
                         ", ".join(mod["changed"][:5])))
            with open(os.path.join(out, "gamedata.json"), "w") as f:
                json.dump(manifest, f, indent=1)
            print("wrote %s (%d files, %.0f MB)"
                  % (zip_path, count, os.path.getsize(zip_path) / 1e6))
        print("converted in %.0f s" % (time.time() - t0))
        say("DONE")
        return 0
    except Fail as e:
        say("ERROR %s" % e)
        return e.code
    except Exception as e:
        import traceback
        traceback.print_exc()
        say("ERROR unexpected failure: %r" % e)
        return 1
    finally:
        if tmp:
            shutil.rmtree(tmp, ignore_errors=True)
        if unpacked:
            shutil.rmtree(unpacked, ignore_errors=True)


if __name__ == "__main__":
    import multiprocessing
    multiprocessing.freeze_support()    # convert_audio spawns workers; needed when frozen
    sys.exit(main())
