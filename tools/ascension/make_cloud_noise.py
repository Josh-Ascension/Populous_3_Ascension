#!/usr/bin/env python3
"""The two 3D noise tiles of the volumetric clouds (look key sky_depth=volume).

OURS, generated, nothing taken from the game or anywhere else. Writes one
greyscale PNG whose pixels, read row by row, are the raw bytes of

  shape   128 x 128 x 32  the cloud bodies: broad swells carrying round
                          billows. Tiles in x and y; z is the slab's own height.
  detail   64 x  64 x 64  fine billows that wear the edges. Tiles in x, y, z.

each followed by its mip levels (halved per axis down to 1), the order
Godot's ImageTexture3D.create takes. The shape is rank-equalised, so a
threshold t leaves exactly 1 - t of the volume: cover is a share, not a guess.

    python3 tools/ascension/make_cloud_noise.py      # ascension_data/sky/cloud_noise.png
"""
import os
import sys

import numpy as np
from PIL import Image

SHAPE = (32, 128, 128)          # z, y, x
DETAIL = (64, 64, 64)
WIDTH = 256                     # of the PNG; any width works
# The slab's thickness in tiles (render/sky_volume.gdshaderinc VOL_THICK): what
# makes a billow as tall as it is wide.
THICK = 0.20


def grid(dims, freq):
    """Sample points of the block in lattice units, voxel centres."""
    ax = [(np.arange(n) + 0.5) / n * f for n, f in zip(dims, freq)]
    return np.meshgrid(*ax, indexing="ij")


def lattice(rng, freq, wrap, k):
    """Random vectors on the lattice; an axis that does not tile has spare ends."""
    n = [int(np.ceil(f)) + (0 if w else 3) for f, w in zip(freq, wrap)]
    return rng.random(n + [k]), n


def swell(rng, dims, freq, wrap):
    """Gradient noise, about -1..1."""
    p = grid(dims, freq)
    g, n = lattice(rng, freq, wrap, 3)
    g = g * 2 - 1
    g /= np.linalg.norm(g, axis=-1, keepdims=True) + 1e-6
    i = [np.floor(q).astype(int) for q in p]
    f = [q - j for q, j in zip(p, i)]
    s = [t * t * t * (t * (t * 6 - 15) + 10) for t in f]
    out = np.zeros(dims)
    for c in np.ndindex(2, 2, 2):
        at = tuple((i[a] + c[a]) % n[a] for a in range(3))
        w = 1.0
        for a in range(3):
            w = w * (s[a] if c[a] else 1 - s[a])
        v = g[at]
        out += w * sum(v[..., a] * (f[a] - c[a]) for a in range(3))
    return out * 1.6


def billow(rng, dims, freq, wrap):
    """1 at a random point of each lattice cell, falling to 0: round lumps."""
    p = grid(dims, freq)
    pts, n = lattice(rng, freq, wrap, 3)
    i = [np.floor(q).astype(int) for q in p]
    best = np.full(dims, 9.0)
    for c in np.ndindex(3, 3, 3):
        o = [v - 1 for v in c]
        cell = [i[a] + o[a] for a in range(3)]
        v = pts[tuple(cell[a] % n[a] for a in range(3))]
        d = sum((cell[a] + v[..., a] - p[a]) ** 2 for a in range(3))
        best = np.minimum(best, d)
    return 1 - np.clip(np.sqrt(best), 0, 1)


def equalise(v):
    r = np.empty(v.size)
    r[np.argsort(v, axis=None, kind="stable")] = np.linspace(0, 1, v.size)
    return r.reshape(v.shape)


def mips(v):
    """Raw bytes of every level, box filtered."""
    out = []
    while True:
        out.append(np.round(v * 255).astype(np.uint8).tobytes())
        if v.size == 1:
            return b"".join(out)
        for a in range(3):
            if v.shape[a] > 1:
                s = list(v.shape)
                s[a] //= 2
                s.insert(a + 1, 2)
                v = v.reshape(s).mean(axis=a + 1)


def shape():
    rng = np.random.default_rng(20261223)
    flat = (False, True, True)

    def f(n):
        return (n * THICK, n, n)
    v = 0.95 * swell(rng, SHAPE, (0.5, 4, 4), flat)
    v += 0.30 * swell(rng, SHAPE, f(9), flat)
    v += 0.62 * billow(rng, SHAPE, f(9), flat)
    v += 0.30 * billow(rng, SHAPE, f(19), flat)
    v += 0.13 * billow(rng, SHAPE, f(38), flat)
    return equalise(v)


def detail():
    rng = np.random.default_rng(7)
    t = (True, True, True)
    v = 0.50 * billow(rng, DETAIL, (4, 4, 4), t)
    v += 0.32 * billow(rng, DETAIL, (8, 8, 8), t)
    v += 0.18 * billow(rng, DETAIL, (16, 16, 16), t)
    return equalise(v)


def main():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(root, "ascension_data/sky/cloud_noise.png")
    raw = mips(shape()) + mips(detail())
    rows = -(-len(raw) // WIDTH)
    raw = raw.ljust(rows * WIDTH, b"\0")
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    Image.frombytes("L", (WIDTH, rows), raw).save(out, optimize=True)
    print(out, rows, os.path.getsize(out))


if __name__ == "__main__":
    main()
