#!/usr/bin/env python3
"""Append freshly baked clips to a unit's committed vertex-animation texture.

    python3 tools/append_unit_clips.py <unit> <bake dir> <ascension_data/units>

<bake dir> holds a bake_unit_vat.py run of ONLY the new clips. The two bakes must be the same
model: triangle corner k of one is corner k of the other, at the same rest position and UV, or
nothing is written. The bakes may number (and split) their VAT columns differently, so the new
rows are re-ordered into the committed file's columns through those corners. A clip the unit
already ends with is replaced in place, so a re-run does not grow the file; every other row, the
mesh and the texture keep their bytes. docs/ascension/units.md "Signature moves".
"""
import json
import os
import sys

import numpy as np

unit, new_dir, dst = sys.argv[1:4]


def vat(d):
    info = json.load(open(os.path.join(d, unit + ".json")))
    raw = open(os.path.join(d, unit + "_vat.bin"), "rb").read()
    w, h = info["vat_width"], info["vat_height"]
    assert len(raw) == w * h * 12, "%s: %d bytes, want %d" % (d, len(raw), w * h * 12)
    pos = np.frombuffer(raw, "<f2", w * h * 4).reshape(h, w, 4)
    return info, pos, np.frombuffer(raw, "u1", w * h * 4, w * h * 8).reshape(h, w, 4)


def corners(d):
    """(rest position, UV, VAT column) of every triangle corner, in file order"""
    b = open(os.path.join(d, unit + "_mesh.bin"), "rb").read()
    nv, ni = (int(v) for v in np.frombuffer(b, "<u4", 2))
    pos = np.frombuffer(b, "<f4", nv * 3, 8).reshape(-1, 3)
    uv = np.frombuffer(b, "<f4", nv * 2, 8 + nv * 12).reshape(-1, 2)
    col = np.frombuffer(b, "<f4", nv, 8 + nv * 20).astype(int)
    ix = np.frombuffer(b, "<u4", ni, 8 + nv * 24)
    return pos[ix], uv[ix], col[ix]


(op, ou, oc), (np_, nu, nc) = corners(dst), corners(new_dir)
if op.shape != np_.shape or np.abs(op - np_).max() > 1e-4 or np.abs(ou - nu).max() > 1e-4:
    raise SystemExit("REFUSED: the new bake of %s is not the committed model" % unit)
old, pos, nrm = vat(dst)
new, pos2, nrm2 = vat(new_dir)
h, w = pos.shape[:2]
# columns no triangle uses take column 0: they are never drawn
src = np.zeros(w, int)
src[oc[::-1]] = nc[::-1]
gap = np.abs(pos2[:, src[oc], :3].astype(float) - pos2[:, nc, :3]).max()
if gap > 1e-3:
    raise SystemExit("REFUSED: one committed column stands for two moving points (%.4f)" % gap)

keep = h
known = [c["row"] for n, c in old["clips"].items() if n in new["clips"]]
if known:
    keep = min(known)
    late = [n for n, c in old["clips"].items() if c["row"] >= keep and n not in new["clips"]]
    if late:
        raise SystemExit("REFUSED: %s sit after the clips being replaced" % late)
clips = {n: c for n, c in old["clips"].items() if n not in new["clips"]}
for n, c in new["clips"].items():
    clips[n] = dict(c, row=c["row"] + keep, src=c["src"].replace(unit + "_fixed.glb", unit + ".glb"))
old["clips"] = clips
old["vat_height"] = keep + len(pos2)
with open(os.path.join(dst, unit + "_vat.bin"), "wb") as fh:
    for a, b in ((pos, pos2), (nrm, nrm2)):
        fh.write(a[:keep].tobytes())
        fh.write(b[:, src].tobytes())
with open(os.path.join(dst, unit + ".json"), "w") as fh:
    json.dump(old, fh, indent=1)
print("APPENDED %s: %s at row %d, now %d rows" % (unit, list(new["clips"]), keep, old["vat_height"]))
