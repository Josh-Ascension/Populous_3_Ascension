#!/usr/bin/env python3
"""The parts of D3DPopTB.exe the player converter reads, as one hash. A copy
whose hash matches converts to the same files as the retail 1.02 one, whatever a
patch did to the rest of the program. ui/SetupModel.gd computes the same hash
(tools/test_exe_builds.py holds the two together).

REGIONS are load addresses: the data tables, and the few code pages that hold a
name table or a constant some converter checks. Everything outside them can be
scrambled without changing a converted file (measured 2026-12-26 over every step
that opens the exe; only model_ids.json's `literal_sites`, which the game never
reads, moved). A converter that starts reading somewhere else needs its page
added here, and the hash remade:

    python3 tools/exe_tables.py <D3DPopTB.exe>
"""
import hashlib
import struct
import sys

REGIONS = [
    (0x401000, 0x4000), (0x40b000, 0x1000), (0x457000, 0x3000), (0x45b000, 0x1000),
    (0x48b000, 0x1000), (0x4a4000, 0x1000), (0x4c3000, 0x3000), (0x4fd000, 0x2000),
    (0x58f000, 0x8578), (0x598000, 0x58600),
]
# A flag the 1.01, 1.03 and D3D-fix programs clear; no converter reads it.
IGNORED = (0x5d54d8,)
TABLES_SHA256 = "243573ece486053292115d3f3a1850081ca060af03704de352211a79d817af54"


def tables_sha256(blob):
    """The hash of REGIONS as the program loads them, or "" if `blob` is not a
    32-bit Windows program holding them all."""
    try:
        if blob[:2] != b"MZ":
            return ""
        pe = struct.unpack_from("<I", blob, 0x3c)[0]
        if blob[pe:pe + 4] != b"PE\0\0":
            return ""
        count = struct.unpack_from("<H", blob, pe + 6)[0]
        first = pe + 24 + struct.unpack_from("<H", blob, pe + 20)[0]
        base = struct.unpack_from("<I", blob, pe + 52)[0]
        sections = [struct.unpack_from("<IIII", blob, first + 40 * i + 8) for i in range(count)]
    except struct.error:
        return ""
    h = hashlib.sha256()
    for va, size in REGIONS:
        for vsize, rva, rsize, raw in sections:
            at = va - base - rva
            if 0 <= at and at + size <= max(vsize, rsize):
                break
        else:
            return ""
        part = bytearray(blob[raw + at:raw + min(at + size, rsize)] if at < rsize else b"")
        part += bytes(size - len(part))          # past the file's part: zeros, as loaded
        for a in IGNORED:
            if va <= a < va + size:
                part[a - va] = 0
        h.update(part)
    return h.hexdigest()


if __name__ == "__main__":
    for path in sys.argv[1:]:
        with open(path, "rb") as f:
            got = tables_sha256(f.read())
        print(got or "not a readable game program", "OK" if got == TABLES_SHA256 else "DIFFERENT", path)
