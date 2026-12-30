#!/usr/bin/env python3
"""Bake the Ascension tornado's dust (OURS; docs/ascension/tornado.md).

  python3 tools/bake_tornado.py <folder of sNNN.npy>  -> ascension_data/vfx/

Source: JangaFX's free "Tornado Looping" (CC0, jangafx.com, 128 looping frames),
each frame's density first averaged down to 120 x 120 x 115 bytes (axis 2 is
height) with Blender's own openvdb module: tools/blender/shrink_vdb.py.

The game bends the column along the sim's path, so what is stored is the
tornado STRAIGHTENED: at each height the slice is centred on the column's own
middle and scaled by its own (smoothed) radius, and its thickness evened out.
The shader puts back the game's path, radius and thickness. The turn from one
stored frame to the next is measured per height and written beside it, so the
shader can carry the dust round between frames instead of cross-fading it.
"""
import json, os, sys
import numpy as np
from PIL import Image

SRC = sys.argv[1]
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ascension_data", "vfx")
STEP, NX, NY, COLS = 4, 48, 64, 8      # stored frames 0, 4, ...; cells across, up; frames a row
Z0, Z1 = 5.0, 103.0                    # the heights that hold dust
REACH = 2.1                            # the stored square's half width, in rms radii
FRAMES = 128 // STEP


def load(k):
    return np.load(os.path.join(SRC, "s%03d.npy" % (k % 128))).astype(np.float32) / 255.0


X, Y = np.meshgrid(np.arange(120) + 0.5, np.arange(120) + 0.5, indexing="ij")


def smooth(v, n):
    k = np.hanning(n + 2)[1:-1]
    return np.convolve(np.pad(v, n, mode="edge"), k / k.sum(), "same")[n:-n]


def shape(a):
    w = a ** 2 + 1e-9
    m = w.sum((0, 1))
    cx, cy = (w * X[..., None]).sum((0, 1)) / m, (w * Y[..., None]).sum((0, 1)) / m
    r2 = (a * ((X[..., None] - cx) ** 2 + (Y[..., None] - cy) ** 2)).sum((0, 1)) / (a.sum((0, 1)) + 1e-6)
    return cx, cy, np.sqrt(r2)


def slice_at(a, x, y):
    """Bilinear read of a[x, y] (cell centres at .5)."""
    x, y = np.clip(x - 0.5, 0, 118.99), np.clip(y - 0.5, 0, 118.99)
    i, j = x.astype(int), y.astype(int)
    u, v = x - i, y - j
    return ((a[i, j] * (1 - v) + a[i, j + 1] * v) * (1 - u) + (a[i + 1, j] * (1 - v) + a[i + 1, j + 1] * v) * u)


frames = [load(k * STEP) for k in range(FRAMES)]
shapes = [shape(f) for f in frames]
radius = smooth(np.mean([s[2] for s in shapes], 0), 9)
g = (np.arange(NX) + 0.5) / NX * 2 - 1
gx, gy = np.meshgrid(g * REACH, g * REACH, indexing="ij")
zs = Z0 + (np.arange(NY) + 0.5) / NY * (Z1 - Z0)
vol = np.zeros((FRAMES, NY, NX, NX), np.float32)
for f, (a, s) in enumerate(zip(frames, shapes)):
    cx, cy = smooth(s[0], 9), smooth(s[1], 9)
    for y, z in enumerate(zs):
        i = int(z)
        t = z - i
        r = radius[i] * (1 - t) + radius[i + 1] * t
        mx, my = cx[i] * (1 - t) + cx[i + 1] * t, cy[i] * (1 - t) + cy[i + 1] * t
        vol[f, y] = slice_at(a[:, :, i] * (1 - t) + a[:, :, i + 1] * t, mx + gx * r, my + gy * r)
# Even out the thickness: every height's densest dust reads the same.
top = smooth(np.percentile(vol.reshape(FRAMES, NY, -1).transpose(1, 0, 2).reshape(NY, -1), 97, axis=1), 7)
vol = np.clip(vol / top[None, :, None, None] * 0.8, 0, 1)

# The turn between neighbouring stored frames, per height: the shift that lines
# rings of dust up best, near where the source's own frame-to-frame turn puts it.
th = np.arange(360) * np.pi / 180


def rings(a, y):
    out = []
    for q in (0.5, 0.75, 1.0, 1.25):
        out.append(slice_at(np.pad(a[y], ((0, 72), (0, 72))), (q / REACH * np.cos(th) + 1) * NX / 2,
                            (q / REACH * np.sin(th) + 1) * NX / 2))
    o = np.array(out)
    return o - o.mean(1, keepdims=True)


turn = np.zeros(NY)
for y in range(NY):
    cc = np.zeros(360)
    for f in range(0, FRAMES):
        u, w = rings(vol[f], y), rings(vol[(f + 1) % FRAMES], y)
        cc += np.fft.ifft(np.fft.fft(w, axis=1) * np.conj(np.fft.fft(u, axis=1)), axis=1).real.sum(0)
    lo, hi = 8, 75                     # degrees: 2 to 19 a source frame
    turn[y] = lo + int(cc[lo:hi].argmax())
turn = smooth(turn, 15)
print("turn, degrees a stored frame, foot to top:", [round(float(t)) for t in turn[::7]])

rows = (FRAMES + COLS - 1) // COLS
page = np.zeros((NY, rows * NX, COLS * NX), np.uint8)
for f in range(FRAMES):
    r, c = divmod(f, COLS)
    # page[y][z][x]: grid axis 0 is the shader's x, axis 1 its z.
    page[:, r * NX:(r + 1) * NX, c * NX:(c + 1) * NX] = (vol[f].transpose(0, 2, 1) * 255).round()
Image.fromarray(page.reshape(NY * rows * NX, COLS * NX)).save(os.path.join(OUT, "tornado_volume.png"), optimize=True)
json.dump({"cell": NX, "height": NY, "frames": FRAMES, "cols": COLS, "rows": rows, "fps": 30.0 / STEP,
           "reach": REACH, "turn": [round(float(np.radians(t)), 4) for t in turn[::4]] + [round(float(np.radians(turn[-1])), 4)]},
          open(os.path.join(OUT, "tornado_volume.json"), "w"))
print(os.path.getsize(os.path.join(OUT, "tornado_volume.png")) // 1024, "KB")
