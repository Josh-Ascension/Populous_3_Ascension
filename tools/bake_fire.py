#!/usr/bin/env python3
"""Turn tools/blender/sim_fire.py's flame grids into the 3D fire the game plays.

OURS (Ascension). usage: bake_fire.py <sim.npz> <out dir>
  fire_volume.png  8x4 loop frames of 48x48x72 voxels, L8 (sqrt of the flame),
                   as one tall picture: 72 slices of 384x192, bottom first
  fire_sim.json    layout, playback rate and the flames' mean rise per frame
"""
import json, os, sys
import numpy as np
from PIL import Image

src, out = sys.argv[1], sys.argv[2]
v = np.load(src)["flame"].astype(np.float32)      # frame, x, y, z(up)
START, LOOP, FADE, STEP, FPS = 38, 64, 16, 2, 30
f = v[START:START + LOOP + FADE]
loop = f[:LOOP].copy()
for i in range(FADE):                             # the end dissolves into the start
    w = (i + 0.5) / FADE
    loop[i] = f[i] * w + f[LOOP + i] * (1 - w)


def straighten(a, keep=0.0):
    """Slide every height slice back over the foot, so the fire rises straight up
    and only its licks wander (`keep` = the share of the drift left in)."""
    n = a.shape[0]
    ax = np.arange(n) - (n - 1) / 2
    m = a.sum((0, 1)) + 1e-3
    c = np.stack([(a.sum(1) * ax[:, None]).sum(0), (a.sum(0) * ax[:, None]).sum(0)]) / m
    k = np.exp(-0.5 * (np.arange(-12, 13) / 5.0) ** 2)
    wsum = np.convolve(m, k, "same")
    c = np.stack([np.convolve(q * m, k, "same") / wsum for q in c]) * (1 - keep)
    out = np.empty_like(a)
    for z in range(a.shape[2]):
        s = a[:, :, z]
        for axis in (0, 1):
            x = np.clip(np.arange(n) + c[axis][z], 0, n - 1)
            i = np.floor(x).astype(int); j = np.minimum(i + 1, n - 1)
            t = (x - i).reshape((-1, 1) if axis == 0 else (1, -1))
            s = np.take(s, i, axis) * (1 - t) + np.take(s, j, axis) * t
        out[:, :, z] = s
    return out


def resize3(a, shape):
    for ax, n in enumerate(shape):
        m = a.shape[ax]
        x = np.clip((np.arange(n) + 0.5) * m / n - 0.5, 0, m - 1)
        i = np.floor(x).astype(int); j = np.minimum(i + 1, m - 1)
        t = (x - i).reshape([-1 if k == ax else 1 for k in range(3)]).astype(np.float32)
        a = np.take(a, i, ax) * (1 - t) + np.take(a, j, ax) * t
    return a


# Rise per played frame, as a fraction of the height: best vertical match.
def rise():
    best = []
    for i in range(0, LOOP - STEP, 6):
        a, b = loop[i][:, :, 20:80], loop[i + STEP]
        s = [float((a * b[:, :, 20 + k:80 + k]).sum() /
             (np.linalg.norm(b[:, :, 20 + k:80 + k]) + 1e-6)) for k in range(0, 14)]
        best.append(int(np.argmax(s)))
    return float(np.median(best)) / v.shape[3]


loop = np.stack([straighten(a) for a in loop])
frames = loop[::STEP]
N = len(frames); COLS, ROWS = 8, N // 8
VX, VZ = 48, 72
vol = np.zeros((VZ, ROWS * VX, COLS * VX), np.uint8)
edge = np.clip(np.minimum(np.arange(VX), VX - 1 - np.arange(VX)) / 4.0, 0, 1)
fz = np.clip((VZ - 1 - np.arange(VZ)) / 8.0, 0, 1)
for n, a in enumerate(frames):
    cx, cy = n % COLS, n // COLS
    s = resize3(a, (VX, VX, VZ)) * edge[:, None, None] * edge[None, :, None] * fz
    vol[:, cy * VX:(cy + 1) * VX, cx * VX:(cx + 1) * VX] = \
        (np.sqrt(np.clip(s, 0, 1)) * 255 + 0.5).astype(np.uint8).transpose(2, 1, 0)
os.makedirs(out, exist_ok=True)
Image.fromarray(vol.reshape(VZ * ROWS * VX, COLS * VX)).save(os.path.join(out, "fire_volume.png"), optimize=True)
info = {"frames": N, "cols": COLS, "rows": ROWS, "fps": FPS / STEP, "voxels": [VX, VX, VZ], "rise": round(rise(), 4)}
json.dump(info, open(os.path.join(out, "fire_sim.json"), "w"), indent=1)
print(info)
