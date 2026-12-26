#!/usr/bin/env python3
"""Convert the small files D3DPopTB.exe loads that no other converter covers.

    tools/convert_misc_art.py <extracted-game-dir> <gamedata-dir>

Writes gamedata/misc/ (docs/formats/leftover-files.md has the decode and the
evidence for each):

  loadlog2.png       data/LOADLOG2.DAT — the Bullfrog "TM" logo the wait /
                     loading screen blits (D3D 0x522c00, via 0x5231c0, file
                     record 0x5a3b30 -> buffer 0x5cd8e8). The file is a raw
                     130 x 161 one-byte-per-pixel MASK: any non-zero byte is a
                     lit pixel, written as 0xffff (white) at
                     ((W-130)/2, (H-161)/2). Written here white-on-transparent.
  rolling_demo.json  rddata/rdmn001.dat — the Rolling Demo PLAYLIST, parsed
                     with the engine's own grammar (FUN_004b30e0, below). The
                     replay files it names (RDnnnGM/GP/CP) are save-game.md's.
  d3d/<name>.png     data/d3d/{sun,pls,ring,insect}.png — D3D-only textures
                     loaded by name at level init (0x428910.. for sun/pls/ring,
                     0x4b59bc for insect). Shipped as PNG; copied after a
                     strict IHDR check (convert_backgrounds.png_header), the
                     same policy as the sky sheets. tst1.bmp, the 8x8 test
                     pattern loaded beside insect, is not copied.
  misc.json          what each output is, with its engine provenance.

Nothing here has a consumer in the port yet (CLAUDE.md: "a converted asset is
not a used asset") — they are converted so the data is in the repo when the
loading screen, the Rolling Demo or the D3D effect that samples each texture is
built. test_misc_art.py pins the parsers and the reproducibility of the output.
"""
import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import popdata  # noqa: E402
from convert_backgrounds import png_header  # noqa: E402

LOGO_W, LOGO_H = 130, 161          # 0x82 / 0xa1, the blit loop's bounds at 0x522e39..0x522ec9
D3D_TEXTURES = ("sun", "pls", "ring", "insect")

# FUN_004b30e0's entry type codes, stored at byte +0 of each 4-byte entry of
# the playlist array 0x98f66c (count byte 0x98f669): STOP 1, RESTART 2, GAME 3.
MON_TYPES = {"STOP": 1, "RESTART": 2, "GAME": 3}


def _find(root, rel):
    """Case-insensitive path lookup (the GOG install mixes DATA/dat)."""
    p = os.path.join(root, rel)
    if os.path.exists(p):
        return p
    cur = root
    for part in rel.replace("\\", "/").split("/"):
        try:
            names = os.listdir(cur)
        except OSError:
            return None
        hit = [n for n in names if n.lower() == part.lower()]
        if not hit:
            return None
        cur = os.path.join(cur, hit[0])
    return cur


def logo_mask_to_rgba(data, w=LOGO_W, h=LOGO_H):
    """LOADLOG2.DAT -> RGBA. Exactly w*h bytes; non-zero = lit (the engine
    tests `cmp byte [edx], 0` and writes 0xffff, 0x522ee9..0x522eee)."""
    if len(data) != w * h:
        raise ValueError("logo mask is %d bytes, expected %d x %d = %d"
                         % (len(data), w, h, w * h))
    out = bytearray(w * h * 4)
    for k, b in enumerate(data):
        if b:
            out[4 * k:4 * k + 4] = b"\xff\xff\xff\xff"
    return bytes(out)


def _isspace(c):
    # 0x55b540(c, 8) is the CRT ctype test with mask _SPACE (0x08):
    # space, \t \n \v \f \r.
    return c in " \t\n\v\f\r"


def parse_rolling_demo(text):
    """The playlist grammar of D3D FUN_004b30e0, line by line.

    The buffer is split on '\\n' (each 0x0a replaced by NUL, 0x4b319d). For
    every line: skip leading whitespace; a line whose first character is '#'
    is ignored; a line must begin with the 8 characters "MONTYPE_"
    (0x4b31fc..0x4b3244, byte by byte); the rest is read with
    sscanf("%s %ld %ld") (0x5ce08c) and ignored unless all THREE fields
    convert; the word is then compared with "GAME", "STOP", "RESTART"
    (0x5ce084 / 0x5ce07c / 0x5ce074) through 0x56bc60, the CRT's _stricmp
    (it folds A-Z to lower case before comparing, 0x56bc8a..), so the TYPE is
    case-insensitive while the "MONTYPE_" prefix is not; anything else is
    dropped. GAME keeps
    the first number as the game (byte +1, the RD%03d of the replay) and the
    second as frames (word +2); STOP and RESTART keep neither. There is NO
    bound check against the 32 the file's own comment promises — the array is
    32 x 4 bytes (0x98f66c..0x98f6eb) and nothing tests the count.
    """
    entries = []
    for raw in text.split("\n"):
        i = 0
        while i < len(raw) and _isspace(raw[i]):
            i += 1
        line = raw[i:]
        if not line or line[0] == "#" or not line.startswith("MONTYPE_"):
            continue
        fields = line[8:].split()
        if len(fields) < 3:
            continue
        word = fields[0].upper()
        try:
            a = _ld(fields[1])
            b = _ld(fields[2])
        except ValueError:
            continue
        if word not in MON_TYPES:
            continue
        e = {"type": word, "code": MON_TYPES[word]}
        if word == "GAME":
            e["game"] = a & 0xff          # stored as a byte
            e["frames"] = b & 0xffff      # stored as a word
        entries.append(e)
    return entries


def _ld(s):
    """sscanf %ld: optional sign and leading digits; at least one digit."""
    j = 0
    if j < len(s) and s[j] in "+-":
        j += 1
    k = j
    while k < len(s) and s[k].isdigit():
        k += 1
    if k == j:
        raise ValueError(s)
    return int(s[:k])


def main(game, out):
    dst = os.path.join(out, "misc")
    os.makedirs(os.path.join(dst, "d3d"), exist_ok=True)
    meta = {}

    p = _find(game, "data/LOADLOG2.DAT")
    if not p:
        sys.exit("ERROR: data/LOADLOG2.DAT not found under %s" % game)
    popdata.write_png(os.path.join(dst, "loadlog2.png"), LOGO_W, LOGO_H,
                      logo_mask_to_rgba(open(p, "rb").read()))
    meta["loadlog2.png"] = {
        "source": "data/LOADLOG2.DAT (raw %dx%d mask, non-zero = lit)" % (LOGO_W, LOGO_H),
        "loader": "D3D file record 0x5a3b30 -> 0x5cd8e8; drawn by 0x522c00 (wrapper 0x5231c0) "
                  "as 0xffff at ((W-130)/2, (H-161)/2) when [0x59df40] is set",
        "note": "data/LOADLOGO.DAT is the same logo with (R) for TM; no exe opens it",
    }

    p = _find(game, "rddata/rdmn001.dat")
    if not p:
        sys.exit("ERROR: rddata/rdmn001.dat not found under %s" % game)
    entries = parse_rolling_demo(open(p, "rb").read().decode("latin-1"))
    with open(os.path.join(dst, "rolling_demo.json"), "w") as f:
        json.dump({
            "source": "rddata/rdmn001.dat — opened as RDDATA\\RD%s%03d.%s with 'MN', 1, 'DAT' "
                      "(D3D 0x5ce0a4/0x5ce0b0/0x599850) by FUN_004b30e0",
            "entry_types": {"1": "STOP", "2": "RESTART (reload this playlist from the top; only when it has > 1 entry, 0x4b3dfe)",
                            "3": "GAME (play replay RD<game>GM/GP/CP)"},
            "frames_rule": "a GAME entry with frames > 1 ends when (turn - start) >> 4 > frames "
                           "(0x4b3d57..0x4b3d75, turn = [0x89d188], start = [0x98f70a]); with 0 or 1 that test "
                           "never fires and the entry runs until the replay itself stops (INFERRED)",
            "entries": entries,
        }, f, indent=1)
        f.write("\n")
    meta["rolling_demo.json"] = {"source": "rddata/rdmn001.dat", "entries": len(entries)}

    for name in D3D_TEXTURES:
        p = _find(game, "data/d3d/%s.png" % name)
        if not p:
            # A patched copy can lack these; the game draws without them.
            print("skip d3d/%s.png: not in this copy" % name)
            continue
        hdr = png_header(p)
        if hdr is None:
            sys.exit("ERROR: %s is not a plain 8-bit PNG" % p)
        shutil.copyfile(p, os.path.join(dst, "d3d", name + ".png"))
        # The name the exe opens (`d3d\sun.png`), not the case the filesystem
        # hands back: the GOG install ships `Sun.png`, so os.path.basename(p)
        # read "sun.png" on a case-insensitive Mac and "Sun.png" on Linux, and
        # misc.json changed with the machine that ran the converter.
        meta["d3d/%s.png" % name] = {"source": "data/d3d/%s.png" % name,
                                     "size": [hdr[0], hdr[1]], "colour_type": hdr[3]}

    with open(os.path.join(dst, "misc.json"), "w") as f:
        json.dump(meta, f, indent=1, sort_keys=True)
        f.write("\n")
    print("misc: loadlog2.png, rolling_demo.json (%d entries), %d d3d textures"
          % (len(entries), sum(k.startswith("d3d/") for k in meta)))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
