#!/usr/bin/env python3
"""Which copies of D3DPopTB.exe convert: tools/exe_tables.py and Setup
(ui/SetupModel.gd) must hash the same parts and expect the same answer. One
without the other would let a player past Setup and fail in the converter, or
convert again at every launch. The game's own file is used when it is here.

    python3 tools/test_exe_builds.py
"""
import hashlib, os, re, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import convert_all as C
import exe_tables as X

fails = []


def check(cond, msg):
    if not cond:
        fails.append(msg)
        print("FAIL:", msg)


with open(os.path.join(HERE, "..", "ui", "SetupModel.gd"), encoding="utf-8") as f:
    gd = f.read()
m = re.search(r'^const EXE_TABLES_SHA256 := "([0-9a-f]{64})"', gd, re.M)
check(m and m.group(1) == X.TABLES_SHA256, "Setup and the converter expect the same tables")
m = re.search(r"^const EXE_REGIONS := \[(.*?)^\]", gd, re.M | re.S)
regions = [tuple(int(v, 16) for v in r) for r in re.findall(r"\[(0x\w+), (0x\w+)\]", m.group(1))] if m else []
check(regions == X.REGIONS, "Setup and the converter hash the same parts")
m = re.search(r"^const EXE_IGNORED := \[(.*?)\]", gd, re.M)
check(m and tuple(int(v, 16) for v in m.group(1).split(",")) == X.IGNORED, "...and skip the same byte")
check(X.tables_sha256(b"") == "" and X.tables_sha256(b"MZ" + bytes(100)) == "", "not a program: no hash")
real_exe = os.path.join(HERE, "..", "oldgamefiles", "extracted", "D3DPopTB.exe")
if os.path.exists(real_exe):
    with open(real_exe, "rb") as f:
        check(X.tables_sha256(f.read()) == X.TABLES_SHA256, "retail 1.02 has the expected tables")

sha = lambda b: hashlib.sha256(b).hexdigest()
with tempfile.TemporaryDirectory() as d:
    for sub in ("data", "levels", "objects"):
        os.makedirs(os.path.join(d, sub))
    with open(os.path.join(d, "levels", "constant.dat"), "wb") as f:
        f.write(b"constants")
    real = X.tables_sha256, C.CONSTANT_SHA256
    try:
        X.tables_sha256 = lambda b: X.TABLES_SHA256 if b in (b"retail", b"patched") else sha(b)
        C.CONSTANT_SHA256 = sha(b"constants")
        for body, ok in ((b"retail", True), (b"patched", True), (b"other", False)):
            with open(os.path.join(d, "D3DPopTB.exe"), "wb") as f:
                f.write(body)
            try:
                got = C.check_source(d)
            except C.Fail as e:
                got = None
                check(sha(body) in str(e), "a refusal names the file's own hash")
            check((got is not None) == ok, "%s: accepted=%s" % (body.decode(), ok))
            if ok:
                check(got == (sha(body), sha(b"constants")), "the manifest records the build it was made from")
    finally:
        X.tables_sha256, C.CONSTANT_SHA256 = real

print("test_exe_builds: %d checks failed" % len(fails) if fails else "test_exe_builds: all passed")
sys.exit(1 if fails else 0)
