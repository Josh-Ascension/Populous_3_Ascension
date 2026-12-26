extends RefCounted
# OURS: the first-run setup's rules, with no UI - so they can be tested.
#
# A tester build ships without any of the original game's data. On first run the
# player points the game at their own GOG copy; the bundled converter turns it
# into user://gamedata.zip (+ user://gamedata.json), which DataMount mounts over
# res://. docs/release/README.md section 3.2 is the plan this implements.
#
# THE CONVERTER CONTRACT (the converter lives in tools/convert_all.py, frozen as
# converter/convert_all[.exe] beside the game):
#   convert_all --player --src <game dir> --out <dir>
#   writes <dir>/gamedata.zip (stored; entries "gamedata/...") and then
#   <dir>/gamedata.json {"converter_version": int, "exe_sha256": str,
#   "constant_sha256": str, "file_count": int}
#   stdout: "PROGRESS <i>/<n> <step name>" lines, finally "DONE" or "ERROR <msg>";
#   exit code 0 on success.

# Bump with tools/convert_all.py's CONVERTER_VERSION whenever its output changes:
# a stored manifest of another version is stale and the setup runs again.
const CONVERTER_VERSION := 1

# The retail 1.02 build the decoders read at fixed addresses (GOG's; the Steam
# release, app 2616430, ships the same two files byte for byte). A patched copy
# is as good when the parts the converter reads are 1.02's: EXE_TABLES_SHA256
# hashes just those (the official US 1.01, the community 1.03 and the D3D fix all
# match). Another build would convert into plausible garbage, so it is refused.
# tools/exe_tables.py holds the same numbers and says how they were found.
const EXE_SHA256 := "815ba8a550f571c38b602cf3386f65aab942667a4a2d9c7096b3660deac2eacd"
const EXE_TABLES_SHA256 := "243573ece486053292115d3f3a1850081ca060af03704de352211a79d817af54"
const EXE_REGIONS := [
	[0x401000, 0x4000],
	[0x40b000, 0x1000],
	[0x457000, 0x3000],
	[0x45b000, 0x1000],
	[0x48b000, 0x1000],
	[0x4a4000, 0x1000],
	[0x4c3000, 0x3000],
	[0x4fd000, 0x2000],
	[0x58f000, 0x8578],
	[0x598000, 0x58600],
]
const EXE_IGNORED := [0x5d54d8]
const CONSTANT_SHA256 := "e905e513c798171d5540082565b8addc9f54e5851006b56e8d1976687ba42f24"
const EXE_NAME := "D3DPopTB.exe"
const CONSTANT_PATH := "levels/constant.dat"
const REQUIRED_DIRS := ["data", "levels", "objects"]

const ZIP_NAME := "gamedata.zip"
const MANIFEST_NAME := "gamedata.json"
const INSTALLER_MIN_BYTES := 100 * 1024 * 1024   # the 1.02 offline installer is 394 MiB

const GOG_REG_KEY := "HKLM\\SOFTWARE\\WOW6432Node\\GOG.com\\Games\\1207659027"
const DEFAULT_DIRS := [
	"C:/GOG Games/Populous - The Beginning",
	"C:/Program Files (x86)/GOG Galaxy/Games/Populous - The Beginning",
	"C:/Program Files/GOG Galaxy/Games/Populous - The Beginning",
	"D:/GOG Games/Populous - The Beginning",
]
# Steam: steamapps/common/<STEAM_FOLDER> in the main install or any library listed
# in steamapps/libraryfolders.vdf.
const STEAM_FOLDER := "Populous 3"
const STEAM_REG_KEY := "HKCU\\SOFTWARE\\Valve\\Steam"
const STEAM_WINDOWS_ROOTS := ["C:/Program Files (x86)/Steam", "C:/Program Files/Steam"]


# ---- the manifest -------------------------------------------------------------

# "" when `m` (the parsed gamedata.json) describes data this build can use, else
# the reason it cannot. A different converter version, or data made from another
# source build, means convert again.
static func manifest_problem(m: Dictionary, version := CONVERTER_VERSION,
		exe_sha := EXE_SHA256, const_sha := CONSTANT_SHA256) -> String:
	if m.is_empty():
		return "no manifest"
	if not (m.get("converter_version") is int or m.get("converter_version") is float):
		return "manifest has no converter_version"
	if int(m["converter_version"]) != version:
		return "converter version %d, this build needs %d" % [int(m["converter_version"]), version]
	if String(m.get("exe_sha256", "")).to_lower() != exe_sha \
			and String(m.get("exe_tables_sha256", "")) != EXE_TABLES_SHA256:
		return "converted from a different %s" % EXE_NAME
	if String(m.get("constant_sha256", "")).to_lower() != const_sha:
		return "converted from a different constant.dat"
	if int(m.get("file_count", 0)) <= 0:
		return "manifest lists no files"
	return ""


static func read_manifest(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var j := JSON.new()      # not parse_string: a broken file must not print an engine error
	if j.parse(FileAccess.get_file_as_string(path)) != OK:
		return {}
	return j.data if j.data is Dictionary else {}


# The line Setup adds when the converter had to leave the expansion out (a copy
# that lacks some of its files), or "".
static func left_out_note(m: Dictionary) -> String:
	if String(m.get("uw_left_out", "")) == "":
		return ""
	return "Undiscovered Worlds was left out, because this copy of the game is missing " \
		+ "some of its files. The main game is complete."


# True when `dir` (user://, or a scratch folder) holds a mountable conversion.
static func have_valid_data(dir: String, version := CONVERTER_VERSION) -> bool:
	if not FileAccess.file_exists(dir.path_join(ZIP_NAME)):
		return false
	return manifest_problem(read_manifest(dir.path_join(MANIFEST_NAME)), version) == ""


# ---- checking a game folder ---------------------------------------------------

# {"ok": bool, "error": String, "uw": bool}. Names the first thing wrong.
static func check_game_dir(dir: String, exe_sha := EXE_SHA256,
		const_sha := CONSTANT_SHA256, tables_sha := EXE_TABLES_SHA256) -> Dictionary:
	var out := {"ok": false, "error": "", "uw": false}
	if dir == "" or not DirAccess.dir_exists_absolute(dir):
		out["error"] = "That folder does not exist."
		return out
	var missing: Array = []
	for d in REQUIRED_DIRS:
		if not DirAccess.dir_exists_absolute(dir.path_join(d)):
			missing.append(d + "/")
	if not missing.is_empty():
		out["error"] = ("This is not the game folder: it has no %s. Choose the folder that "
			+ "contains data, levels and objects.") % ", ".join(missing)
		return out
	var exe := dir.path_join(EXE_NAME)
	if not FileAccess.file_exists(exe):
		out["error"] = "%s is missing from this folder." % EXE_NAME
		return out
	var got_exe := FileAccess.get_sha256(exe)
	var blob := FileAccess.get_file_as_bytes(exe) if got_exe != exe_sha else PackedByteArray()
	if got_exe != exe_sha and exe_is_packed(blob):
		out["error"] = ("This is the European 1.01 version of the game. Its %s is stored "
			+ "compressed, so Setup can't read it. Nothing is wrong with your game, and it is not "
			+ "touched. If you also own the game on GOG, download the offline installer, don't run "
			+ "it, and pick it with Browse for the GOG installer.") % EXE_NAME \
			+ version_report(exe, got_exe)
		return out
	if got_exe != exe_sha and exe_tables_sha256(blob) != tables_sha:
		out["error"] = ("This %s is not a version 1.02 file Setup recognises, so converting "
			+ "it could give broken data. It may have been changed by a patch. You don't need "
			+ "to reinstall the game: if you own it on GOG, download the offline installer, "
			+ "don't run it, and pick it with Browse for the GOG installer. Your installed "
			+ "copy is not touched.") % EXE_NAME \
			+ version_report(exe, got_exe)
		return out
	var cpath := dir.path_join(CONSTANT_PATH)
	if not FileAccess.file_exists(cpath):
		out["error"] = "%s is missing from this folder." % CONSTANT_PATH
		return out
	var got_const := FileAccess.get_sha256(cpath)
	if got_const != const_sha:
		out["error"] = "%s is not the 1.02 file (the game data is a different version)." \
			% CONSTANT_PATH + version_report(cpath, got_const)
		return out
	out["ok"] = true
	out["uw"] = FileAccess.file_exists(dir.path_join("D3DPopTBUW.exe"))
	return out


# The official 1.01 patch's European, Italian and Russian programs are packed
# (a section named .petite): their tables cannot be read from the file.
static func exe_is_packed(blob: PackedByteArray) -> bool:
	if blob.size() < 0x40 or blob.decode_u16(0) != 0x5a4d:            # MZ
		return false
	var pe := int(blob.decode_u32(0x3c))
	if pe + 56 > blob.size() or blob.decode_u32(pe) != 0x4550:        # PE
		return false
	var first := pe + 24 + int(blob.decode_u16(pe + 20))
	for i in range(int(blob.decode_u16(pe + 6))):
		var s := first + 40 * i
		if s + 40 <= blob.size() and blob.slice(s, s + 7).get_string_from_ascii() == ".petite":
			return true
	return false


# The hash of EXE_REGIONS as the program loads them, "" when `blob` is not a
# program holding them all. The same sum as tools/exe_tables.py.
static func exe_tables_sha256(blob: PackedByteArray, regions: Array = EXE_REGIONS,
		ignored: Array = EXE_IGNORED) -> String:
	if blob.size() < 0x40 or blob.decode_u16(0) != 0x5a4d:            # MZ
		return ""
	var pe := int(blob.decode_u32(0x3c))
	if pe + 56 > blob.size() or blob.decode_u32(pe) != 0x4550:        # PE
		return ""
	var count := int(blob.decode_u16(pe + 6))
	var first := pe + 24 + int(blob.decode_u16(pe + 20))
	var base := int(blob.decode_u32(pe + 52))
	if first + 40 * count > blob.size():
		return ""
	var h := HashingContext.new()
	h.start(HashingContext.HASH_SHA256)
	for r in regions:
		var part := PackedByteArray()
		for i in range(count):
			var s := first + 40 * i
			var vsize := int(blob.decode_u32(s + 8))
			var rsize := int(blob.decode_u32(s + 16))
			var raw := int(blob.decode_u32(s + 20))
			var at: int = int(r[0]) - base - int(blob.decode_u32(s + 12))
			if at < 0 or at + int(r[1]) > maxi(vsize, rsize):
				continue
			if at < rsize:
				part = blob.slice(mini(raw + at, blob.size()),
					mini(raw + mini(at + int(r[1]), rsize), blob.size()))
			part.resize(int(r[1]))        # past the file's part: zeros, as loaded
			break
		if part.is_empty():
			return ""
		for a in ignored:
			if int(a) >= int(r[0]) and int(a) < int(r[0]) + int(r[1]):
				part[int(a) - int(r[0])] = 0
		h.update(part)
	return h.finish().hex_encode()


const ISSUES_URL := "github.com/Josh-Ascension/Populous_3_Ascension/issues"


# The tail of a "not 1.02" refusal: a short code naming the build the player
# has, so a report tells us which other versions exist (a retail CD, a patch,
# a community build). The full hash and size go to the log.
static func version_report(path: String, sha: String) -> String:
	var size := 0
	var f := FileAccess.open(path, FileAccess.READ)
	if f != null:
		size = f.get_length()
	print("SETUP_VERSION %s sha256=%s size=%d" % [path.get_file(), sha, size])
	return ("\n\nIf your copy came from somewhere else (a CD, a patch, another store), "
		+ "please report it at %s with this code: %s-%d") % [ISSUES_URL, sha.substr(0, 16), size]


# Whether Browse may open the system's own folder dialog. Never on macOS: Godot
# 4.6.3's file_dialog_show opens the panel there, but the panel closes without the
# callback ever running (2026-12-15, macOS 26.4; the same in a bare project, with a
# lambda or a method), so the choice was lost and setup could not go on. Godot's
# own FileDialog is used instead. Linux uses it too: the system dialog there
# depends on the desktop's portal service, and ours can list the hidden folders
# (~/.wine) a Wine install lives in.
static func use_native_dialog(os_name: String, has_native: bool) -> bool:
	return has_native and os_name == "Windows"


# ---- finding the game ---------------------------------------------------------

# The install path out of `reg query ... /v path` output, or "".
#     path    REG_SZ    C:\GOG Games\Populous - The Beginning
static func parse_reg_path(text: String) -> String:
	return parse_reg_value(text, "path")


# Value `name` out of `reg query ... /v <name>` output, or "".
static func parse_reg_value(text: String, name: String) -> String:
	for line in text.split("\n"):
		var t := line.strip_edges()
		if not t.to_lower().begins_with(name.to_lower()):
			continue
		var k := t.find("REG_SZ")
		if k >= 0:
			return t.substr(k + 6).strip_edges()
	return ""


# Folders a Linux player's copy may be in: Wine's own prefix, Lutris
# (~/Games/<name>/drive_c/...), Heroic (~/Games/Heroic/<name>) and an unpacked
# folder in the home, Games or Downloads folder. Existing folders only; find_game
# checks what is in them.
static func linux_dirs(home: String) -> Array:
	var out: Array = []
	if home == "":
		return out
	var tries: Array = [home.path_join(".wine")]
	var games := home.path_join("Games")
	for d in DirAccess.get_directories_at(games) if DirAccess.dir_exists_absolute(games) else PackedStringArray():
		tries.append(games.path_join(d))
	var parents: Array = [home, games, games.path_join("Heroic"), home.path_join("Downloads")]
	for t in tries:
		parents.append(String(t).path_join("drive_c/GOG Games"))
	for p in parents:
		if not DirAccess.dir_exists_absolute(p):
			continue
		for d in DirAccess.get_directories_at(p):
			if d.to_lower().contains("populous"):
				out.append(String(p).path_join(d))
	return out


# Every library path in a Steam libraryfolders.vdf, with / separators:
#     "path"		"D:\\SteamLibrary"
static func parse_library_paths(text: String) -> Array:
	var out: Array = []
	for line in text.split("\n"):
		var parts := line.strip_edges().split("\"", false)
		# "path" <tab> "X"  splits to ["path", "\t\t", "X"]
		if parts.size() >= 3 and parts[0] == "path":
			var p := String(parts[parts.size() - 1]).replace("\\\\", "/").replace("\\", "/")
			if not out.has(p):
				out.append(p)
	return out


# The game's folder in each Steam library reachable from `roots` (Steam install
# folders): the root's own steamapps plus every library its libraryfolders.vdf
# lists. Existing folders only.
static func steam_dirs(roots: Array) -> Array:
	var libs: Array = []
	for r in roots:
		var root := String(r).replace("\\", "/").trim_suffix("/")
		if root == "" or not DirAccess.dir_exists_absolute(root):
			continue
		if not libs.has(root):
			libs.append(root)
		var vdf := root.path_join("steamapps/libraryfolders.vdf")
		if FileAccess.file_exists(vdf):
			for p in parse_library_paths(FileAccess.get_file_as_string(vdf)):
				if not libs.has(p):
					libs.append(p)
	var out: Array = []
	for l in libs:
		var d := String(l).path_join("steamapps/common").path_join(STEAM_FOLDER)
		if DirAccess.dir_exists_absolute(d) and not out.has(d):
			out.append(d)
	return out


# Steam's install folders on Linux: the ~/.steam/steam link every distro's Steam
# keeps, its usual target, and the Flatpak's.
static func linux_steam_roots(home: String) -> Array:
	if home == "":
		return []
	return [home.path_join(".steam/steam"), home.path_join(".local/share/Steam"),
		home.path_join(".var/app/com.valvesoftware.Steam/.local/share/Steam")]


# Folders the game may be in, best first. Nothing on macOS: neither GOG nor
# Steam ships a Mac build.
static func candidate_dirs() -> Array:
	var out: Array = []
	if OS.get_name() == "Linux":
		var home := OS.get_environment("HOME")
		out = linux_dirs(home)
		for d in steam_dirs(linux_steam_roots(home)):
			if not out.has(d):
				out.append(d)
		return out
	if OS.get_name() != "Windows":
		return out
	var o: Array = []
	if OS.execute("reg", ["query", GOG_REG_KEY, "/v", "path"], o, true) == 0 and not o.is_empty():
		var p := parse_reg_path(String(o[0]))
		if p != "":
			out.append(p.replace("\\", "/"))
	for d in DEFAULT_DIRS:
		if not out.has(d):
			out.append(d)
	var roots: Array = []
	o = []
	if OS.execute("reg", ["query", STEAM_REG_KEY, "/v", "SteamPath"], o, true) == 0 and not o.is_empty():
		var sp := parse_reg_value(String(o[0]), "SteamPath")
		if sp != "":
			roots.append(sp)
	roots.append_array(STEAM_WINDOWS_ROOTS)
	for d in steam_dirs(roots):
		if not out.has(d):
			out.append(d)
	return out


# The first candidate that passes check_game_dir, as {"dir": String, "uw": bool};
# {} when none does.
static func find_game(candidates: Array = []) -> Dictionary:
	var c: Array = candidates if not candidates.is_empty() else candidate_dirs()
	for d in c:
		var r := check_game_dir(String(d))
		if r["ok"]:
			return {"dir": String(d), "uw": r["uw"]}
	return {}


# ---- the converter ------------------------------------------------------------

# {"exe": String, "args": PackedStringArray} to run the converter, or {} when
# there is none. `override` is the harness's `--converter <path>`: a .py runs
# under python3. An exported build uses converter/convert_all[.exe] beside the
# game; a dev run falls back to python3 tools/convert_all.py.
static func converter_command(src: String, out_dir: String, override := "") -> Dictionary:
	var tail := PackedStringArray(["--player", "--src", src, "--out", out_dir])
	if override != "":
		return _wrap_script(override, tail)
	var exe_name := "convert_all.exe" if OS.has_feature("windows") else "convert_all"
	var exe_dir := OS.get_executable_path().get_base_dir()
	var beside := exe_dir.path_join("converter").path_join(exe_name)
	if FileAccess.file_exists(beside):
		return {"exe": beside, "args": tail}
	# macOS: inside the .app it lives in Contents/Resources/converter, because
	# codesign cannot seal PyInstaller's folder layout under Contents/MacOS.
	var mac := exe_dir.path_join("../Resources/converter").path_join(exe_name).simplify_path()
	if OS.has_feature("macos") and FileAccess.file_exists(mac):
		return {"exe": mac, "args": tail}
	var script := ProjectSettings.globalize_path("res://tools/convert_all.py")
	if not OS.has_feature("template") and FileAccess.file_exists(script):
		return _wrap_script(script, tail)
	return {}


# Whether the installer route can run: the frozen converter finds innoextract
# in converter/innoextract/ (tools/release/build.sh puts it there); a dev run's
# Python converter looks on PATH, which it reports itself if it fails.
static func installer_supported(cmd: Dictionary) -> bool:
	if cmd.is_empty():
		return false
	var exe := String(cmd["exe"])
	if not exe.get_file().begins_with("convert_all"):
		return true
	var tool := "innoextract.exe" if OS.has_feature("windows") else "innoextract"
	return FileAccess.file_exists(exe.get_base_dir().path_join("innoextract").path_join(tool))


# A file chosen as the GOG offline installer. Only a cheap sanity check here:
# the converter unpacks it and checks the 1.02 hashes itself, refusing with
# the same messages as for a folder.
static func check_installer(path: String) -> Dictionary:
	var out := {"ok": false, "error": ""}
	if not FileAccess.file_exists(path):
		out["error"] = "That file does not exist."
		return out
	if path.get_extension().to_lower() != "exe":
		out["error"] = ("Choose the GOG offline installer, a file named like "
			+ "setup_populous_the_beginning_1.02_(...).exe.")
		return out
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() < INSTALLER_MIN_BYTES:
		out["error"] = ("This file is too small to be the GOG offline installer (about 400 MB). "
			+ "Download the offline backup installer from your GOG library, not the GOG Galaxy one.")
		return out
	out["ok"] = true
	return out


static func _wrap_script(path: String, tail: PackedStringArray) -> Dictionary:
	if path.get_extension().to_lower() == "py":
		var py := "python" if OS.has_feature("windows") else "python3"
		var args := PackedStringArray([path])
		args.append_array(tail)
		return {"exe": py, "args": args}
	return {"exe": path, "args": tail}


# One converter stdout line -> {"kind": "progress"|"done"|"error"|"log", ...}.
static func parse_line(line: String) -> Dictionary:
	var t := line.strip_edges()
	if t == "DONE":
		return {"kind": "done"}
	if t.begins_with("ERROR"):
		return {"kind": "error", "message": t.substr(5).strip_edges()}
	if t.begins_with("PROGRESS "):
		var rest := t.substr(9)
		var sp := rest.find(" ")
		var frac := rest if sp < 0 else rest.substr(0, sp)
		var name := "" if sp < 0 else rest.substr(sp + 1).strip_edges()
		var parts := frac.split("/")
		if parts.size() == 2 and parts[0].is_valid_int() and parts[1].is_valid_int() \
				and int(parts[1]) > 0:
			return {"kind": "progress", "i": int(parts[0]), "n": int(parts[1]), "name": name}
	return {"kind": "log", "text": t}
