#!/usr/bin/env python3
"""Turn a simulated smoke plume into the loop the game plays over a burning building.

OURS (Ascension; docs/ascension/fire.md). usage:
  python3 tools/bake_smoke.py <folder from tools/blender/shrink_vdb.py smoke>
Source: JangaFX's free "Industrial Chimney Smoke", CC0.

The plume is straightened: its bent centre line is found, and each slice across
it is scaled by a width that grows steadily from the foot, so the game can lean
the column with its own wind. Written to ascension_data/vfx/:
  smoke_volume.png   slices foot first, each a page of COLS x ROWS moments:
                     red = square root of the smoke, green = the light in it
  smoke_volume.json  the layout
"""
import glob, json, os, sys
import numpy as np
from PIL import Image

NX, NS, FRAMES, COLS, ROWS = 40, 72, 32, 8, 4
STEP, FADE = 3, 28                      # samples a stored moment; samples melted at the seam
R0, R1 = 6.0, 30.0                      # half width of the stored square at foot and top, in cells
# The sun in the column's frame: across the wind, down the wind, up it (the
# game's one sun (1, 1, -1) against its smoke wind (0.3, 0, -0.18)).
WIND = np.array([0.857, 0.0, -0.514])
SUN = np.array([1.0, 1.0, -1.0]) / 3 ** 0.5
SIDE = np.cross(WIND, [0, 1, 0])
OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "ascension_data/vfx")

files = sorted(glob.glob(os.path.join(sys.argv[1], "s*.npy")))
v = np.stack([np.load(f) for f in files]).astype(np.float32) / 255      # sample, x, y (down wind), z (up)


def smooth(a, w):
    k = np.exp(-0.5 * (np.arange(-3 * w, 3 * w + 1) / w) ** 2)
    return np.convolve(np.pad(a, 3 * w, mode="reflect", reflect_type="odd"), k / k.sum(), "valid")


def sample(im, *at):
    """Trilinear (or bilinear) read of im at float positions; outside is empty."""
    at = [np.asarray(a, np.float32) for a in at]
    ok = np.ones(np.broadcast(*at).shape, bool)
    for a, n in zip(at, im.shape):
        ok &= (a >= 0) & (a <= n - 1.001)
    lo = [np.clip(a, 0, n - 1.001).astype(np.int32) for a, n in zip(at, im.shape)]
    fr = [np.clip(a, 0, n - 1.001) - i for a, i, n in zip(at, lo, im.shape)]
    r = 0.0
    for c in range(1 << len(at)):
        w, ix = 1.0, []
        for d in range(len(at)):
            b = c >> d & 1
            w = w * (fr[d] if b else 1 - fr[d])
            ix.append(lo[d] + b)
        r = r + im[tuple(ix)] * w
    return np.where(ok, r, 0)


def blur(a):
    """Spread by two cells each way, so light is kept a little past the smoke's edge."""
    for ax in range(3):
        a = sum(np.roll(a, d, ax) for d in (-2, -1, 0, 1, 2))
    return a / 125


# The centre line of the mean plume, seen from the side.
mean = v.mean(0)
side = mean.sum(0)
t = np.linspace(0, 1, NS)
P = np.stack([9 + 92 * t, 4 + 66 * t ** 0.85], 1)
w = np.arange(-32, 32.5)
for _ in range(12):
    T = np.gradient(P, axis=0)
    T /= np.linalg.norm(T, axis=1)[:, None]
    Q = np.stack([-T[:, 1], T[:, 0]], 1)
    prof = np.stack([sample(side, P[i, 0] + Q[i, 0] * w, P[i, 1] + Q[i, 1] * w) for i in range(NS)])
    P = P + Q * (smooth((prof * w).sum(1) / (prof.sum(1) + 1e-3), 5) * 0.6)[:, None]
    P = np.stack([smooth(P[:, 0], 3), smooth(P[:, 1], 3)], 1)
xs = np.arange(v.shape[1])
cx = smooth((mean.sum(2) * xs[:, None]).sum(0) / (mean.sum((0, 2)) + 1e-3), 8)       # by y
cx = np.interp(P[:, 0], np.arange(20, 110), cx[20:110])

# Straighten: a = across the wind, b = down the wind (the plume's underside), s = along.
R = R0 + (R1 - R0) * t
g = ((np.arange(NX) + 0.5) / NX * 2 - 1)
A, B, I = np.meshgrid(g, g, np.arange(NS), indexing="ij")
px = cx[I] + A * R[I]
py = P[I, 0] - B * R[I] * Q[I, 0]
pz = P[I, 1] - B * R[I] * Q[I, 1]
s = np.stack([sample(f, px, py, pz) for f in v]).astype(np.float32)

# The loop: the end melts into what comes before the start.
n = FRAMES * STEP
loop = s[FADE:FADE + n].copy()
assert len(loop) == n, len(loop)
for i in range(FADE):
    k = (i + 0.5) / FADE
    loop[n - FADE + i] = loop[n - FADE + i] * np.sqrt(1 - k) + s[i] * np.sqrt(k)
f = loop[::STEP]

# Even out how thick it is along the way, then soften the square's edge and the top.
thick = f.sum((1, 2)).mean(0) / NX ** 2 * R
gain = np.clip(np.median(thick[8:48]) / np.maximum(smooth(thick, 4), 1e-4), 0.5, 2.5)
r2 = np.sqrt(A[:, :, 0] ** 2 + B[:, :, 0] ** 2)
edge = np.clip((1.0 - r2) / 0.4, 0, 1)
top = np.clip((NS - 1 - np.arange(NS)) / (NS * 0.35), 0, 1)
f = np.clip(f * gain * edge[:, :, None] * top, 0, 1)

# Light: how much smoke stands between each cell and the sun, and the sky above.
sun = np.array([SUN @ SIDE, SUN @ WIND, SUN[1]])
ds = P.shape[0] and float(np.linalg.norm(np.diff(P, axis=0), axis=1).mean())        # cells of the source a slice
lit = np.zeros_like(f)
for k, m in enumerate(f):
    for d, share in ((sun, 0.75), (np.array([0.0, 0.0, 1.0]), 0.25)):
        depth = 0.0
        for q in range(1, 15):
            L = q * 1.4                                          # source cells toward the light
            i = I + d[2] * L / ds
            ri = np.interp(i, np.arange(NS), R)
            depth = depth + sample(m, ((A * R[I] + d[0] * L) / ri + 1) * NX / 2 - 0.5,
                                   ((B * R[I] + d[1] * L) / ri + 1) * NX / 2 - 0.5, i) * 1.4
        lit[k] += share * np.exp(-depth * 0.55)

vol = np.zeros((NS, ROWS * NX, COLS * NX, 3), np.uint8)
for k in range(FRAMES):
    y, x = k // COLS * NX, k % COLS * NX
    for c, m in ((0, np.sqrt(f[k])), (1, np.where(blur(f[k]) > 0.004, lit[k], 0.6))):
        vol[:, y:y + NX, x:x + NX, c] = (m * 255 + 0.5).astype(np.uint8).transpose(2, 1, 0)
name = os.path.join(OUT, "smoke_volume")
Image.fromarray(vol.reshape(NS * ROWS * NX, COLS * NX, 3)).save(name + ".png", optimize=True)
info = {"cell": NX, "height": NS, "frames": FRAMES, "cols": COLS, "rows": ROWS}
json.dump(info, open(name + ".json", "w"), indent=1)
print(info, os.path.getsize(name + ".png") // 1024, "KB; light", round(float(lit[f > 0.05].mean()), 2), round(float(lit[f > 0.05].std()), 2))
if len(sys.argv) > 2:                                            # a look at a few moments from the side
    im = []
    for k in (0, 8, 16, 24):
        tr, c = np.ones((NX, NS)), np.zeros((NX, NS))
        for a in range(NX):
            al = 1 - np.exp(-f[k][a] * R * 0.12)
            c += tr * al * lit[k][a]
            tr *= 1 - al
        im.append((c + tr * 0.25).T[::-1])
    Image.fromarray((np.concatenate(im, 1) * 255).astype(np.uint8)).resize((1280, 576)).save(sys.argv[2])
