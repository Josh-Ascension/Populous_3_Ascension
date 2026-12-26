#!/usr/bin/env python3
"""The Hurricane cloud's noise (OURS): ascension_data/vfx/hurricane_noise.png.

    python3 tools/hurricane_noise.py [out.png]

A 512x256 RGBA texture read by render/hurricane_storm.gdshader in the storm's own
SPIRAL coordinates: u runs along a cloud band, v across the bands, and once round
the eye is one whole repeat of both. It tiles both ways.
  R  bands: noise drawn out along u, then WARPED across it by a slow field, so
     bands widen, narrow, lean, merge and split instead of running parallel; a
     second slow field makes some stretches bold and others faint
  G  lumps: rounded domes of many sizes, scattered (convective cloud tops),
     drawn 4.5 times taller in v so that the spiral lays them down round
  B  slope of the height the shader builds (0.35 R + 0.65 G) along u, 0.5 = flat
  A  its slope along v
The slopes are baked so a sample lights itself with no extra texture reads.
"""
import sys
import numpy as np
from PIL import Image

W, H = 512, 256


def stretch(a, lo=1, hi=99):
    p, q = np.percentile(a, [lo, hi])
    return np.clip((a - p) / (q - p), 0, 1)


KU = np.fft.fftfreq(W, 1 / W)[None, :]                # cycles per turn
KV = np.fft.fftfreq(H, 1 / H)[:, None]


def slow(rng, nu, nv):
    """Smooth tiling noise of about nu x nv features, mean 0, deviation 1."""
    amp = np.exp(-(KU / nu) ** 2 - (KV / nv) ** 2)
    amp[0, 0] = 0
    a = np.fft.ifft2(np.fft.fft2(rng.standard_normal((H, W))) * amp).real
    return a / a.std()


def shifted(a, du, dv):
    """a read at (u + du, v + dv), in turns; tiles."""
    y, x = np.mgrid[0:H, 0:W].astype(float)
    x = (x + du * W) % W
    y = (y + dv * H) % H
    x0, y0 = x.astype(int), y.astype(int)
    fx, fy = x - x0, y - y0
    at = lambda j, i: a[j % H, i % W]
    return ((at(y0, x0) * (1 - fx) + at(y0, x0 + 1) * fx) * (1 - fy)
            + (at(y0 + 1, x0) * (1 - fx) + at(y0 + 1, x0 + 1) * fx) * fy)


def streaks(rng):
    k = np.abs(KV)
    along = np.exp(-(KU / (1.6 + 0.16 * k)) ** 2)
    amp = along * np.where(k > 0, 1 / np.maximum(k, 1) ** 1.8, 0)
    amp *= (1 - np.exp(-(k / 4.5) ** 3)) * np.exp(-(k / 40.0) ** 2)
    a = np.fft.ifft2(np.fft.fft2(rng.standard_normal((H, W))) * amp).real
    a = shifted(a / a.std(), 0.03 * slow(rng, 3, 4), 0.050 * slow(rng, 3, 3.5))
    return stretch(a * (0.75 + 0.35 * np.clip(slow(rng, 3, 4), -1.6, 1.6))
                   + 0.35 * slow(rng, 2.5, 3))


def lumps(rng, n, aspect):
    """n rounded domes of mixed size scattered at random, aspect wide in v per u,
    tiling. A soft maximum, so neighbours merge without creases."""
    y, x = np.mgrid[0:H, 0:W].astype(float)
    x /= W; y /= H
    acc = np.zeros((H, W))
    base = np.sqrt(1.0 / (n * aspect))
    for _ in range(n):
        size = base * np.exp(rng.normal(0, 0.4))
        du = ((x - rng.random() + 0.5) % 1.0 - 0.5) / size
        dv = ((y - rng.random() + 0.5) % 1.0 - 0.5) / (size * aspect)
        acc += size / base * np.exp(-(du * du + dv * dv) * 3.0)
    return np.sqrt(np.clip(1 + np.log(np.maximum(acc, 1e-9)) / 3.5, 0, None))


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "ascension_data/vfx/hurricane_noise.png"
    rng = np.random.default_rng(1926)
    r = streaks(rng)
    g = stretch(0.6 * lumps(rng, 260, 4.5) + 0.4 * lumps(rng, 1300, 4.5))
    h = 0.35 * r + 0.65 * g
    du = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * 0.5
    dv = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * 0.5
    enc = lambda d: np.clip(0.5 + d * 8.0, 0, 1)      # the shader divides by 8 again
    px = np.stack([r, g, enc(du), enc(dv)], -1)
    Image.fromarray((px * 255 + 0.5).astype(np.uint8), "RGBA").save(out, optimize=True)


if __name__ == "__main__":
    main()
