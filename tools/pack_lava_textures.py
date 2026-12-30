#!/usr/bin/env python3
"""Pack the two CC0 textures the Ascension lava is drawn with (OURS).

    python3 tools/pack_lava_textures.py <folder with the 1K source JPGs>

Sources (not committed; docs/ascension/lava.md):
  Lava 001   https://ambientcg.com/view?id=Lava001      CC0 1.0
  Dark Rock  https://polyhaven.com/a/dark_rock (Amal Kumar)  CC0
Expects lava_emission.jpg, lava_disp.jpg, lava_normal.jpg, rock_diff.jpg,
rock_disp.jpg, rock_normal.jpg (the OpenGL normal maps). Writes, into
ascension_data/vfx/:
  lava_crust.png  R how readily a texel melts, spread evenly over 0..1, so
                    "melted where R > 1 - c" covers a fraction c of the ground
                  G height, BA the normal's x and y
  dark_rock.png   R how light the rock is (its cracks are the light part)
                  G height, BA the normal's x and y
"""
import os
import sys

import numpy as np
from PIL import Image

SIZE = 1024
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ascension_data", "vfx")


def load(folder, name, mode):
    im = Image.open(os.path.join(folder, name + ".jpg")).convert(mode)
    return np.asarray(im.resize((SIZE, SIZE), Image.LANCZOS), dtype=np.float64) / 255.0


def stretch(a, lo=0.5, hi=99.5):
    p, q = np.percentile(a, [lo, hi])
    return np.clip((a - p) / (q - p), 0.0, 1.0)


def soften(a, n):
    """A small box blur that wraps, so the tile still meets itself."""
    for axis in (0, 1):
        a = sum(np.roll(a, k, axis) for k in range(-n, n + 1)) / (2 * n + 1)
    return a


def spread(a):
    """Each texel's rank, 0..1."""
    r = np.empty(a.size)
    r[np.argsort(a, axis=None, kind="stable")] = np.linspace(0.0, 1.0, a.size)
    return r.reshape(a.shape)


def save(name, *channels):
    px = np.stack([np.rint(np.clip(c, 0, 1) * 255) for c in channels], -1).astype(np.uint8)
    path = os.path.normpath(os.path.join(OUT, name))
    Image.fromarray(px, "RGBA").save(path, optimize=True)
    print(path, os.path.getsize(path))


def main(folder):
    glow = load(folder, "lava_emission", "RGB").max(-1)
    height = stretch(load(folder, "lava_disp", "L"))
    n = load(folder, "lava_normal", "RGB")
    melt = 0.55 * glow + 0.35 * soften(glow, 5) + 0.22 * (1.0 - height)
    save("lava_crust.png", spread(melt), height, n[..., 0], n[..., 1])
    n = load(folder, "rock_normal", "RGB")
    save("dark_rock.png", stretch(load(folder, "rock_diff", "L")),
         stretch(load(folder, "rock_disp", "L")), n[..., 0], n[..., 1])


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
