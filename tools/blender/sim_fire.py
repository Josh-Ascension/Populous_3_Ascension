"""Simulate a bed of fire (Mantaflow) and write its flame grids as one .npz.

OURS (Ascension; not derived from the original game). Run in Blender:
    Blender -b --factory-startup -P tools/blender/sim_fire.py -- <cache dir> <out.npz> [res] [frames]
tools/bake_fire.py turns the grids into the 3D fire the game plays.
"""
import bpy, sys, os, glob
import numpy as np

a = sys.argv[sys.argv.index("--") + 1:]
CACHE, OUT = a[0], a[1]
RES = int(a[2]) if len(a) > 2 else 96
FRAMES = int(a[3]) if len(a) > 3 else 110

bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
sc.frame_start, sc.frame_end = 1, FRAMES
sc.render.fps = 30

# The domain: 2 wide, 2 deep, 3.2 tall.
bpy.ops.mesh.primitive_cube_add(size=1, location=(0, 0, 1.6))
dom = bpy.context.object
dom.scale = (2, 2, 3.2)
bpy.ops.object.transform_apply(scale=True)
m = dom.modifiers.new("f", 'FLUID'); m.fluid_type = 'DOMAIN'
d = m.domain_settings
d.domain_type = 'GAS'
d.resolution_max = RES
d.cache_directory = CACHE
d.cache_type = 'ALL'
d.cache_data_format = 'OPENVDB'
d.cache_frame_start, d.cache_frame_end = 1, FRAMES
d.use_adaptive_domain = False
d.burning_rate = 0.62
d.flame_smoke = 0.1
d.flame_vorticity = 0.9
d.flame_ignition = 1.4
d.flame_max_temp = 2.6
d.vorticity = 0.25
d.alpha, d.beta = 0.4, 1.6
d.time_scale = 1.0
for s in ("front", "back", "left", "right", "top", "bottom"):
    setattr(d, "use_collision_border_" + s, False)

# The fuel: a ragged bed of lumps, so the fire has several feet that merge.
rng = np.random.default_rng(7)
for i in range(7):
    ang = i * 2.399
    r = 0.36 * np.sqrt(i / 7.0)
    bpy.ops.mesh.primitive_uv_sphere_add(radius=float(rng.uniform(0.10, 0.18)), segments=16, ring_count=8,
        location=(r * np.cos(ang), r * np.sin(ang), 0.14))
    o = bpy.context.object
    f = o.modifiers.new("f", 'FLUID'); f.fluid_type = 'FLOW'
    fs = f.flow_settings
    fs.flow_type = 'FIRE'
    fs.flow_behavior = 'INFLOW'
    fs.fuel_amount = 1.0
    fs.surface_distance = 1.0
    fs.use_initial_velocity = True
    fs.velocity_coord = (0, 0, 0.5)
    # Each lump breathes on its own, so the flames never stand still.
    for fr in range(1, FRAMES + 1, 5):
        fs.fuel_amount = float(rng.uniform(0.45, 1.35))
        fs.keyframe_insert("fuel_amount", frame=fr)

turb = bpy.data.objects.new("turb", None); sc.collection.objects.link(turb)
bpy.context.view_layer.objects.active = turb
bpy.ops.object.select_all(action='DESELECT'); turb.select_set(True)
bpy.ops.object.effector_add(type='TURBULENCE', location=(0, 0, 1))
t = bpy.context.object.field
t.strength, t.size, t.flow, t.noise = 2.2, 0.55, 0.0, 1.0

bpy.ops.object.select_all(action='DESELECT')
dom.select_set(True); bpy.context.view_layer.objects.active = dom
bpy.ops.fluid.bake_all()

import openvdb as vdb
out = []
dims = (round(RES * 2 / 3.2), round(RES * 2 / 3.2), RES)
files = sorted(glob.glob(os.path.join(CACHE, "data", "*.vdb")))
print("VDB", len(files))
for n, f in enumerate(files):
    grids, _ = vdb.readAll(f)
    by = {g.name: g for g in grids}
    if n == 0:
        print("GRIDS", list(by))
    g = by["flame"]
    arr = np.zeros(dims, np.float32)
    if g.activeVoxelCount() > 0:
        g.copyToArray(arr)
    out.append(arr.astype(np.float16))
v = np.stack(out)
print("FLAME", v.shape, float(v.max()), [round(float((v[i] > 0.05).mean()), 4) for i in range(0, len(v), 15)])
np.savez_compressed(OUT, flame=v)
print("DONE_SIM")
