"""Average each frame of a zipped VDB simulation down to a small grid.

  /Applications/Blender.app/Contents/Resources/5.3/python/bin/python3.13 -I \
      tools/blender/shrink_vdb.py tornado|smoke <downloaded .zip> <out folder>

Reads the frames straight out of the zip, one at a time and in slabs, so it
needs neither the unpacked files nor much memory (Blender's own Python carries
the openvdb module). Sources: JangaFX's free VDB animations, CC0:
  tornado  TornadoLoopingVDB.zip          -> tools/bake_tornado.py
  smoke    IndustrialChimneySmokeVDB.zip  -> tools/bake_smoke.py
Writes sNNN.npy, axes x, y, height, bytes (1.0 = 255 after the gain). OURS.
"""
import os, re, sys, tempfile, zipfile
import numpy as np
import openvdb

# grid, lowest corner (file cells), size, cells averaged, every nth frame, gain, cells a slab
SETS = {
    "tornado": ("density", (0, 0, 0), (360, 360, 460), (3, 3, 4), 2, 1.0, 92),
    "smoke": ("density", (-8, 0, 0), (192, 540, 360), (4, 4, 4), 2, 1.6, 72),
}

grid, lo, size, cut, step, gain, slab = SETS[sys.argv[1]]
src, out = sys.argv[2:4]
os.makedirs(out, exist_ok=True)
z = zipfile.ZipFile(src)
names = sorted(n for n in z.namelist() if re.search(r"_\d+\.vdb$", n) and "__MACOSX" not in n)
for k in range(0, len(names), step):
    with tempfile.NamedTemporaryFile(suffix=".vdb") as t:
        t.write(z.read(names[k]))
        t.flush()
        g = openvdb.read(t.name, grid)
    r = np.zeros([n // c for n, c in zip(size, cut)], np.float32)
    for s in range(0, size[2], slab):
        a = np.zeros((size[0], size[1], slab), np.float32)
        g.copyToArray(a, ijk=(lo[0], lo[1], lo[2] + s))
        r[:, :, s // cut[2]:(s + slab) // cut[2]] = a.reshape(
            r.shape[0], cut[0], r.shape[1], cut[1], slab // cut[2], cut[2]).mean((1, 3, 5))
    np.save(os.path.join(out, "s%03d.npy" % k), (np.clip(r * gain, 0, 1) * 255).round().astype(np.uint8))
print("frames:", len(range(0, len(names), step)))
