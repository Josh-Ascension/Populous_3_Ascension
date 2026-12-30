#!/usr/bin/env python3
"""Where the preacher's open book sits in every row of his sermon clips (OURS, Ascension).

    python3 tools/unit_book_anchors.py [<ascension_data/units>]

Reads his baked mesh and VAT, follows his LEFT HAND (the bind-pose vertices of that hand), and
writes "book" into preacher.json: {clip: [[12 numbers] per row]}, a row-major 3x4 matrix that
takes the book (render/UnitModels.gd book_mesh: spine along +Z, pages up +Y, width X) into his
model space. render/UnitModels.gd draws it. docs/ascension/units.md "Signature moves".
"""
import json
import os
import sys

import numpy as np

D = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                       "..", "ascension_data", "units")
HAND = dict(x=0.12, y0=0.31, y1=0.42)        # bind pose: his left hand hangs at his side, +X
READ_N, READ_T = (0.0, 0.88, -0.48), (0.0, 0.48, 0.88)      # pages up and tilted to his face
HIGH_N, HIGH_T = (0.05, -0.30, 0.95), (0.25, 0.92, 0.30)    # held aloft, pages to the crowd
LIFT = (0.72, 0.98)                          # hand height over which it turns from one to the other
OPENS = (0.36, 0.72)                         # share of book_out over which it appears and opens


def frame(n, t):
    n, t = np.array(n, float), np.array(t, float)
    n /= np.linalg.norm(n)
    t -= n * (t @ n)
    t /= np.linalg.norm(t)
    return np.stack([np.cross(n, t), n, t], axis=1)          # columns: width, pages, spine


def between(a, b, w):
    d = a.T @ b
    ang = np.arccos(np.clip((np.trace(d) - 1) / 2, -1, 1))
    if ang < 1e-5:
        return a
    k = (d - d.T) / (2 * np.sin(ang))
    return a @ (np.eye(3) + np.sin(ang * w) * k + (1 - np.cos(ang * w)) * k @ k)


def smooth(x, lo, hi):
    t = np.clip((x - lo) / (hi - lo), 0, 1)
    return t * t * (3 - 2 * t)


path = os.path.join(D, "preacher.json")
info = json.load(open(path))
w, h = info["vat_width"], info["vat_height"]
b = open(os.path.join(D, info["files"]["mesh"]), "rb").read()
nv = int(np.frombuffer(b, "<u4", 1)[0])
rest = np.frombuffer(b, "<f4", nv * 3, 8).reshape(-1, 3)
col = np.frombuffer(b, "<f4", nv, 8 + nv * 20).astype(int)
sel = np.unique(col[(rest[:, 0] > HAND["x"]) & (rest[:, 1] > HAND["y0"]) & (rest[:, 1] < HAND["y1"])])
assert len(sel) > 40, "the left hand was not found"
vat = np.fromfile(os.path.join(D, info["files"]["vat"]), "<f2", w * h * 4).reshape(h, w, 4)
hand = vat[:, sel, :3].astype(float).mean(1)
RD, HI = frame(READ_N, READ_T), frame(HIGH_N, HIGH_T)
book = {}
for clip in ("book_out", "sermon_read", "sermon_one", "sermon_two"):
    c = info["clips"][clip]
    rows = []
    for f in range(c["frames"]):
        p = hand[c["row"] + f]
        k = smooth(p[1], *LIFT) if clip == "sermon_two" else 0.0
        r = between(RD, HI, k)
        at = p + r[:, 1] * 0.035 + r[:, 2] * (0.03 + 0.05 * k)
        size = np.ones(3)
        if clip == "book_out":
            x = f / (c["frames"] - 1)
            s = smooth(x, OPENS[0], OPENS[0] + 0.12)
            size = np.array([s * (0.2 + 0.8 * smooth(x, *OPENS)), s, s])      # it opens as it comes up
        m = np.c_[r * size, at]
        rows.append([round(float(v), 4) for v in m.ravel()])
    book[clip] = rows
info["book"] = book
with open(path, "w") as fh:
    json.dump(info, fh, indent=1)
print("BOOK anchors: %d hand columns, hand height %.2f reading, %.2f aloft" % (
    len(sel), hand[info["clips"]["sermon_read"]["row"], 1],
    max(hand[info["clips"]["sermon_two"]["row"] + f, 1] for f in range(info["clips"]["sermon_two"]["frames"]))))
