#!/usr/bin/env python3
"""Give the temples' banners, and the yellow and green firewarrior huts' gate drums and
flags, their own tribe's colour (OURS, rule 3 exempt).

Meshy painted red and orange cloth on buildings that are not the red tribe's: the
blue, yellow and green temples and the yellow and green firewarrior huts. Every red
texel of those five atlases is moved to the tribe's colour, keeping its brightness and the
white streaks in it, so the folds stay. Red paint is told from wood, thatch and the
yellow roof ring by its green / red ratio (paint 0.1..0.45, wood and thatch 0.65+,
the ring 0.75). The red tribe's own models are not touched.

  python3 tools/recolour_tribe_banners.py [--dry]

A second run finds no red left and writes nothing. Run it after
tools/recolour_meshy_huts.py when a set is refitted.
"""
import io
import os
import sys

import numpy as np
from PIL import Image
from pygltflib import GLTF2

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from recolour_meshy_huts import MODELS, replace_images

# node -> (set, the paint at full brightness: the tribe's own colour on that model,
# the green / red ratio where paint starts and is certain). The green firewarrior
# hut's round shields are rust brown (0.45+) and meant to be, so its limits are tighter
PAINT = (0.62, 0.48)
JOBS = {
    "obj133": ("temple_tribes", (46, 84, 208), PAINT),
    "obj135": ("temple_tribes", (236, 172, 40), PAINT),
    "obj136": ("temple_tribes", (44, 158, 104), PAINT),
    "obj139": ("firewarriorhut_tribes", (236, 172, 40), PAINT),
    "obj140": ("firewarriorhut_tribes", (44, 158, 104), (0.40, 0.28)),
}
LEAST = 0.0004          # share of the atlas that must be red for a file to be rewritten


def smooth(lo, hi, x):
    t = np.clip((x - lo) / (hi - lo), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def repaint(A, paint, limits):
    """(new atlas, how red each texel was 0..1)"""
    r, g, b = A[..., 0], A[..., 1], A[..., 2]
    w = smooth(limits[0], limits[1], g / np.maximum(r, 1.0)) * smooth(28.0, 60.0, r - g) * smooth(20.0, 50.0, r - b)
    white = A.min(-1)
    new = white[..., None] + ((r - white) / 225.0)[..., None] * np.array(paint, float)
    return A * (1 - w[..., None]) + np.clip(new, 0, 255) * w[..., None], w


def main():
    dry = "--dry" in sys.argv
    for name in sorted({j[0] for j in JOBS.values()}):
        path = os.path.join(MODELS, name + "_meshy.glb")
        g = GLTF2().load(path)
        blob = g.binary_blob()
        new = {}
        for node in g.nodes:
            if node.name not in JOBS or JOBS[node.name][0] != name:
                continue
            mat = g.materials[g.meshes[node.mesh].primitives[0].material]
            ii = g.textures[mat.pbrMetallicRoughness.baseColorTexture.index].source
            bv = g.bufferViews[g.images[ii].bufferView]
            o = bv.byteOffset or 0
            A = np.asarray(Image.open(io.BytesIO(blob[o:o + bv.byteLength])).convert("RGB"), float)
            B, w = repaint(A, *JOBS[node.name][1:])
            share = float((w > 0.5).mean())
            print("%s %s: %.3f%% of the atlas is red paint" % (name, node.name, 100 * share))
            if share < LEAST:
                continue
            buf = io.BytesIO()
            Image.fromarray(np.round(B).astype(np.uint8)).save(buf, "JPEG", quality=85)
            new[ii] = buf.getvalue()
        if new and not dry:
            replace_images(g, blob, new)
            g.save(path)
            print("   wrote %s (%d bytes)" % (os.path.basename(path), os.path.getsize(path)))


if __name__ == "__main__":
    main()
