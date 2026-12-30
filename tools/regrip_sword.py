#!/usr/bin/env python3
"""Turn the warrior's sword in his fist for the rows of `sword_thrust`, in place.

    python3 tools/regrip_sword.py <ascension_data/units>

His fist holds the sword about square to the forearm (100 degrees), so pointing it ahead by the
hand alone breaks the wrist. A swordsman lets the hilt lie diagonally in the hand instead: here
the sword turns GRIP degrees about the middle of the fist, towards the forearm's line, eased in
and out with the clip so its two ends keep the model's own grip. The curved blade then sweeps up
to its point with the cutting edge below, so it needs no roll about its own length. The sword is a
piece of its own (tools/blender/build_warrior.sh), found as the loose pieces on his right in the
rest pose (the shield is the one on his left). Run once, straight after the rows are baked
(add_unit_clips.sh and bake_unit.sh do). docs/ascension/units.md "Signature moves".
"""
import json
import os
import sys

import numpy as np

GRIP = 80.0
EASE = [(0.0, 0.0), (0.14, 1.0), (0.76, 1.0), (1.0, 0.0)]      # clip phase -> share of GRIP
FOREARM = np.array([-0.242, -0.173, 0.130])                    # elbow to wrist, rest pose, Godot axes
AXIS = np.array([0.33643, 0.45946, 0.82201])                   # the blade's line, rest pose (warrior/build.py seats it)
FIST = 0.076                                                   # pommel to the middle of the fist (the sword's origin)
LENGTH = 0.483                                                 # pommel to tip; both in his heights

D = sys.argv[1]
info = json.load(open(os.path.join(D, "warrior.json")))
w, h = info["vat_width"], info["vat_height"]
clip = info["clips"]["sword_thrust"]
raw = bytearray(open(os.path.join(D, "warrior_vat.bin"), "rb").read())
pos = np.frombuffer(raw, "<f2", w * h * 4).reshape(h, w, 4)
nrm = np.frombuffer(raw, "u1", w * h * 4, w * h * 8).reshape(h, w, 4)
b = open(os.path.join(D, "warrior_mesh.bin"), "rb").read()
nv, ni = (int(v) for v in np.frombuffer(b, "<u4", 2))
col = np.frombuffer(b, "<f4", nv, 8 + nv * 20).astype(int)
rest = np.zeros((w, 3))
rest[col] = np.frombuffer(b, "<f4", nv * 3, 8).reshape(-1, 3)
tri = col[np.frombuffer(b, "<u4", ni, 8 + nv * 24).reshape(-1, 3)]

# connected pieces, by where the points are (a hard edge has two columns in one place)
place = np.unique(np.round(rest * 20000).astype(int), axis=0, return_inverse=True)[1].ravel()
label = np.arange(place.max() + 1)
while True:
    low = label[place[tri]].min(1)
    new = label.copy()
    for k in range(3):
        np.minimum.at(new, place[tri[:, k]], low)
    if (new == label).all():
        break
    label = new
piece = label[place]
used = np.unique(tri)
body = np.bincount(piece[used]).argmax()
sword = np.zeros(w, bool)
for p in np.unique(piece[used]):                 # blade, guard, grip and pommel: his right side's loose pieces
    if p != body and rest[used[piece[used] == p], 0].mean() < -0.2:
        sword[used[piece[used] == p]] = True
ids = np.where(sword)[0]
mid = rest[ids].mean(0)
axis = AXIS / np.linalg.norm(AXIS)
along = (rest[ids] - mid) @ axis
hilt = rest[ids][along < along.min() + 1.6 * FIST].mean(0)     # grip and pommel, round about the blade's line
pivot = hilt + ((along.min() + FIST) - (hilt - mid) @ axis) * axis
print("regrip: %d of %d points are the sword, %.3f of his height long" % (len(ids), w, np.ptp(along)))
if not (abs(np.ptp(along) - LENGTH) < 0.02 and len(ids) < w / 2):
    sys.exit("regrip: that is not his sword")


def about(n, deg):
    k = np.array([[0, -n[2], n[1]], [n[2], 0, -n[0]], [-n[1], n[0], 0]])
    a = np.radians(deg)
    return np.eye(3) + np.sin(a) * k + (1 - np.cos(a)) * k @ k


turn_axis = np.cross(axis, FOREARM)
turn_axis /= np.linalg.norm(turn_axis)
for f in range(clip["frames"]):
    row = clip["row"] + f
    x = f / (clip["frames"] - 1.0)
    k = 0.0
    for (x0, v0), (x1, v1) in zip(EASE, EASE[1:]):
        if x0 <= x <= x1:
            t = (x - x0) / (x1 - x0)
            k = v0 + (v1 - v0) * t * t * (3 - 2 * t)
    if k <= 0:
        continue
    now = pos[row, ids, :3].astype(float)
    u, _, vt = np.linalg.svd((rest[ids] - mid).T @ (now - now.mean(0)))
    R = vt.T @ np.diag([1, 1, np.sign(np.linalg.det(vt.T @ u.T))]) @ u.T
    T = now.mean(0) - R @ mid
    G = about(turn_axis, GRIP * k)
    pos[row, ids, :3] = (R @ (pivot + (G @ (rest[ids] - pivot).T).T).T).T + T
    n = (R @ G @ R.T @ (nrm[row, ids, :3] / 127.5 - 1.0).T).T
    nrm[row, ids, :3] = np.clip(np.round((n / np.linalg.norm(n, axis=1, keepdims=True) * 0.5 + 0.5) * 255), 0, 255)
open(os.path.join(D, "warrior_vat.bin"), "wb").write(raw)
