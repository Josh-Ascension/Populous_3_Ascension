# Open the Meshy huts' doorways (OURS; docs/ascension/README.md "Open doorways
# on every hut"). Same method as edit_meshy_towers.py.
#
# Every per-tribe Meshy hut (ascension_data/models/<set>_tribes_meshy.glb,
# nodes obj121..obj180) was looked at from the door side, with its door
# MEASURED by ray casts (first hit along -Y through the door column over
# z 0.15..0.40, against the wall either side). Models whose doorway is already
# a real hole (the ray runs on past 0.5 cell behind the wall: the spy huts, the
# temples 133-135, the balloon huts, the firewarrior pavilions, the towers'
# porches, dwellings 145 148 150 152 154 158 159 163 164 166 167 169 172 175
# 176 178-180) are left alone. The rest came out of Meshy with a solid door
# slab, a plank door, or a painted dark recess in the wall: boat houses
# 121-124, temple 136, warrior huts 141-144 (the wooden door of the inner back
# wall, seen through the gap in the ring), and the dwellings in DOORS below.
#
# For each one this script
#   * casts a ray along -Y through the door's column at mid height to find the
#     door's front surface (y_h), then cuts an arched prism (a rectangle
#     topped by a half circle, width w, height h) from y_h + 0.12 to
#     y_h - DEPTH out of the model (boolean difference, exact solver);
#   * gives the new faces (the jambs, the lintel and the back of the cavity)
#     the model's own material on ONE dark, unsaturated texel of its own atlas
#     (never a tribe-blue hue, so ASC_TRIBE_PANEL leaves it alone), so the
#     doorway reads as an entrance into a dark room;
#   * leaves every other face as it was.
# The table values were read off the model's door (width and height from the
# door slab or recess, centre x from the ray scan); the render sheets are in
# docs/ascension/hut_doors/.
#
# Four of the 21 (obj121, obj142, obj143, obj144) came out wrong here and are cut by
# tools/recut_hut_doors.py instead; they are no longer in DOORS.
#
# Run (Blender 5.0.1, ~1 minute; it rewrites the glbs and writes one .blend of
# the edited nodes per set in ascension/blend/<set>_meshy_doors.blend):
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/edit_meshy_hut_doors.py [-- set_name ...]
# Idempotent: a second run cuts nothing new. After any refit
# (fit_meshy_tribes.py ...) run tools/recolour_meshy_huts.py, then this, then
# tools/blender/measure_anchors.py.
#
# Frames: Blender imports the glb as (x, -z, y): z up = game y; Blender +Y =
# game -z, the door side. x is the mesh x (mirrored like ModelLoader's).
import bpy, bmesh, math, os, sys, json
import numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
MODELS = os.path.join(ROOT, "ascension_data/models")
BLENDS = os.path.join(ROOT, "ascension/blend")

DEPTH = 0.36            # how far behind the door's front surface the cavity goes
FRONT_PAD = 0.12        # the cutter starts this far in front of the surface
DARK_V = (0.06, 0.15)   # HSV value range of the interior texel
# node: (set, door x, width, height). The door's z0 is 0.0 (the sill).
DOORS = {
    # boat houses: wide plank doors on the land-side wall
    "obj122": ("boathut", 0.00, 0.28, 0.52),
    "obj123": ("boathut", -0.05, 0.28, 0.52),
    "obj124": ("boathut", 0.00, 0.42, 0.62),
    # temple 136: the plank door at the end of the porch
    "obj136": ("temple", 0.00, 0.36, 0.72),
    # warrior huts: the inner back wall's wooden door, through the ring's gap
    "obj141": ("warriorhut", -0.01, 0.28, 0.52),
    # dwellings, design 1
    "obj147": ("dwelling1_large", 0.53, 0.30, 0.55),
    "obj149": ("dwelling1_medium", 0.30, 0.26, 0.50),
    "obj151": ("dwelling1_small", 0.15, 0.30, 0.50),
    "obj153": ("dwelling1_large", 0.51, 0.30, 0.55),
    "obj155": ("dwelling1_medium", 0.42, 0.26, 0.50),
    "obj156": ("dwelling1_large", 0.41, 0.28, 0.55),
    # design 2
    "obj157": ("dwelling2_small", -0.01, 0.30, 0.50),
    "obj160": ("dwelling2_small", 0.01, 0.30, 0.48),
    "obj161": ("dwelling2_medium", 0.09, 0.28, 0.50),
    "obj162": ("dwelling2_large", 0.04, 0.26, 0.55),
    "obj165": ("dwelling2_large", 0.02, 0.28, 0.55),
    "obj168": ("dwelling2_large", 0.04, 0.28, 0.55),
    # design 3
    "obj170": ("dwelling3_medium", 0.10, 0.30, 0.55),
    "obj171": ("dwelling3_large", 0.05, 0.30, 0.55),
    "obj173": ("dwelling3_medium", 0.10, 0.28, 0.50),
    "obj174": ("dwelling3_large", 0.05, 0.24, 0.50),
}
# how far behind the roof's front edge the door's first surface may be; further = already a hole
# (the warrior huts' door is the inner wall's, seen through the ring's gap)
MAX_DIST = {"warriorhut": 3.0}
# cavity depth per set where the wall is thin (the ring's inner wall: a deeper cut
# came out of its back as a slot of sky)
DEPTHS = {"warriorhut": 0.20}


def dark_texel(obj):
    """(u, v) of a texel whose whole 7x7 neighbourhood is dark and not tribe paint."""
    mat = obj.data.materials[0]
    img = next(n.image for n in mat.node_tree.nodes if n.type == "TEX_IMAGE" and n.image
               and n.image.colorspace_settings.name.lower().startswith("srgb"))
    w, h = img.size
    px = np.empty(w * h * 4, dtype=np.float32)
    img.pixels.foreach_get(px)
    a = px.reshape(h, w, 4)[..., :3]
    v = a.max(-1)
    s = np.where(v > 1e-6, (v - a.min(-1)) / np.maximum(v, 1e-6), 0)
    blue = (a[..., 2] - np.maximum(a[..., 0], a[..., 1])) > 0.02
    # the darkest texels that are neither tribe paint nor saturated, preferring
    # ones whose whole neighbourhood is dark too (bilinear sampling must not
    # bleed a lighter neighbour in); relax the window, then the value range
    found = None
    for hi in (DARK_V[1], 0.20, 0.26):
        ok = (v >= DARK_V[0]) & (v <= hi) & (s < 0.6) & ~blue
        for r in (3, 2, 1):
            e = ok.copy()
            for dy in range(-r, r + 1):
                for dx in range(-r, r + 1):
                    e &= np.roll(np.roll(ok, dy, 0), dx, 1)
            ys, xs = np.nonzero(e)
            if len(ys):
                found = (ys, xs)
                break
        if found:
            break
    if not found:
        raise SystemExit("no dark texel in %s" % obj.name)
    ys, xs = found
    # the one nearest the middle of the candidates' value range
    k = len(ys) // 2
    # Blender image rows run bottom-up; glTF/Blender UV v = row / h
    uv = ((xs[k] + 0.5) / w, (ys[k] + 0.5) / h)
    print("DOOR_EDIT %s interior texel uv=(%.4f, %.4f) linear rgb=%s" % (obj.name, uv[0], uv[1], tuple(round(float(c), 3) for c in a[ys[k], xs[k]])))
    return uv


def arch_prism(x, w, h, y0, y1, n=14, zb=-0.05):
    """verts, faces: an arch (rectangle + half circle top) in the x/z plane at
    centre x, from z = -0.05 up to h, extruded from y = y0 to y = y1 (y1 < y0)."""
    r = w / 2
    prof = [(x - r, zb), (x + r, zb)]
    zc = h - r
    for k in range(n + 1):
        a = k * math.pi / n
        prof.append((x + r * math.cos(a), zc + r * math.sin(a)))
    m = len(prof)
    verts = [(px, y0, pz) for px, pz in prof] + [(px, y1, pz) for px, pz in prof]
    faces = [[k, (k + 1) % m, m + (k + 1) % m, m + k] for k in range(m)]
    faces.append(list(reversed(range(m))))
    faces.append([m + k for k in range(m)])
    # orientation: make normals point out (the exact solver wants a closed manifold; fix by checking signed volume)
    vol = 0.0
    for f in faces:
        p0 = Vector(verts[f[0]])
        for i in range(1, len(f) - 1):
            vol += p0.dot(Vector(verts[f[i]]).cross(Vector(verts[f[i + 1]]))) / 6.0
    if vol < 0:
        faces = [list(reversed(f)) for f in faces]
    return verts, faces


def make_cutter(name, me_src, vf, uv):
    verts, faces = vf
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    me.update()
    for m in me_src.materials:
        me.materials.append(m)
    uvl = me.uv_layers.new(name=me_src.uv_layers.active.name)
    for d in uvl.data:
        d.uv = uv
    for p in me.polygons:
        p.use_smooth = False
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def cut(obj, cutter, solver="EXACT"):
    mod = obj.modifiers.new("cut", "BOOLEAN")
    mod.operation = "DIFFERENCE"
    mod.operand_type = "OBJECT"
    mod.object = cutter
    mod.solver = solver
    mod.material_mode = "TRANSFER"
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.modifier_apply(modifier=mod.name)


def carve(obj, x, w, h, y0, y1, uv):
    """Fallback when the boolean will not cut a shell (121's door is one): delete
    every triangle whose centre lies inside the arched prism and add the prism's
    own side and back faces, flipped to face into the cavity, on the dark texel.
    The jambs keep the staircase of the triangles that straddle the prism."""
    r = w / 2
    zc = h - r
    me = obj.data
    bm = bmesh.new(); bm.from_mesh(me)

    def inside(c):
        if not (y1 < c.y < y0) or c.z < -0.04 or c.z > h:
            return False
        if c.z <= zc:
            return abs(c.x - x) < r
        return (c.x - x) ** 2 + (c.z - zc) ** 2 < r * r

    dead = [f for f in bm.faces if inside(f.calc_center_median())]
    bmesh.ops.delete(bm, geom=dead, context="FACES")
    verts, faces = arch_prism(x, w, h, y0, y1, zb=0.0)     # the cavity's floor on the ground, not under it
    m = len(faces) - 2
    uvl = bm.loops.layers.uv.active
    nv = [bm.verts.new(v) for v in verts]
    # sides (index 0..m-1) and the back cap (the last face, at y1); not the front cap
    for fi in list(range(m)) + [len(faces) - 1]:
        f = bm.faces.new([nv[i] for i in reversed(faces[fi])])
        f.material_index = 0
        for l in f.loops:
            l[uvl].uv = uv
    bm.to_mesh(me); bm.free()
    me.update()
    return len(dead)


def door_hit_now(obj, x, y_start):
    dg = bpy.context.evaluated_depsgraph_get()
    dg.update()
    return door_hit(BVHTree.FromObject(obj, dg), x, 0.3, y_start)


def restore(obj, pristine):
    old = obj.data
    obj.data = pristine.copy()
    bpy.data.meshes.remove(old)


def roof_front(obj, yard):
    """Blender y of the roof's front edge (1st-percentile game z = 99th-percentile
    Blender y of the roof faces): rays for the door start just beyond it, so the
    yard's fence and gate posts are never hit. The roof = up-facing faces above
    35% of the height (dwellings: inside the central 62% of the yard's box)."""
    me = obj.data
    n = len(me.polygons)
    nz = np.empty(n * 3, dtype=np.float32); me.polygons.foreach_get("normal", nz); nz = nz.reshape(n, 3)[:, 2]
    c = np.empty(n * 3, dtype=np.float32); me.polygons.foreach_get("center", c); c = c.reshape(n, 3)
    H = c[:, 2].max()
    m = (nz > 0.4) & (c[:, 2] > 0.35 * H)
    if yard:
        co = np.array([tuple(v.co) for v in me.vertices])
        m &= (np.abs(c[:, 0]) < 0.62 * np.abs(co[:, 0]).max()) & (np.abs(c[:, 1]) < 0.62 * np.abs(co[:, 1]).max())
    verts = np.array([[me.vertices[i].co.y for i in p.vertices] for p, k in zip(me.polygons, m) if k]).ravel()
    return float(np.percentile(verts, 99))


def door_hit(bvh, x, z, y_start):
    loc, n, i, d = bvh.ray_cast(Vector((x, y_start, z)), Vector((0, -1, 0)))
    return None if loc is None else loc.y


def main():
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    by_set = {}
    for name, (setname, *_r) in DOORS.items():
        by_set.setdefault(setname, []).append(name)
    for setname, nodes in sorted(by_set.items()):
        if argv and setname not in argv:
            continue
        run_one(setname, nodes)


def run_one(setname, nodes):
    glb = os.path.join(MODELS, setname + "_tribes_meshy.glb")
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=glb)
    dg = bpy.context.evaluated_depsgraph_get()
    done = []
    for name in nodes:
        _, x, w, h = DOORS[name]
        obj = bpy.data.objects[name]
        bvh = BVHTree.FromObject(obj, dg)
        y_start = roof_front(obj, setname.startswith("dwelling")) + 0.10
        ys = [door_hit(bvh, x, z, y_start) for z in (0.2, 0.3, 0.4)]
        ys = [y for y in ys if y is not None]
        if not ys:
            print("DOOR_EDIT %s: no surface at the door column, skipped" % name)
            continue
        y_h = float(np.median(ys))
        if y_start - y_h > MAX_DIST.get(setname, 0.75):
            # the column is already a hole (the first surface is far behind the front): idempotence
            print("DOOR_EDIT %s: already open at x %.2f (first surface %.2f behind the front), left alone" % (name, x, y_start - y_h))
            continue
        uv = dark_texel(obj)
        n0 = len(obj.data.polygons)
        cutter = make_cutter(name + "_door", obj.data, arch_prism(x, w, h, y_h + FRONT_PAD, y_h - DEPTHS.get(setname, DEPTH)), uv)
        pristine = obj.data.copy()
        cut(obj, cutter)
        after = door_hit_now(obj, x, y_start)
        if after is not None and after > y_h - 0.15:
            # the exact solver left the door as it was: the shell is split into
            # per-face vertices (thousands of non-manifold edges). Restore the mesh,
            # weld its coincident vertices (UVs live on the loops and stay), cut again.
            print("DOOR_EDIT %s: exact cut left the door (hit %.3f), welding and retrying" % (name, after))
            restore(obj, pristine)
            bm = bmesh.new(); bm.from_mesh(obj.data)
            bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
            bm.to_mesh(obj.data); bm.free()
            obj.data.update()
            cut(obj, cutter)
            after = door_hit_now(obj, x, y_start)
            if after is not None and after > y_h - 0.15:
                print("DOOR_EDIT %s: still closed (hit %.3f), carving the triangles inside the prism instead" % (name, after))
                restore(obj, pristine)
                nd = carve(obj, x, w, h, y_h + FRONT_PAD, y_h - DEPTHS.get(setname, DEPTH), uv)
                after = door_hit_now(obj, x, y_start)
                print("DOOR_EDIT %s: carved %d triangles" % (name, nd))
        bpy.data.meshes.remove(pristine)
        bpy.data.objects.remove(cutter, do_unlink=True)
        print("DOOR_EDIT %s door column now hits at %s (was %.3f)" % (name, None if after is None else round(after, 3), y_h))
        print("DOOR_EDIT %s x %.2f w %.2f h %.2f front y %.3f faces %d -> %d" % (name, x, w, h, y_h, n0, len(obj.data.polygons)))
        done.append(name)
    if not done:
        return
    os.makedirs(BLENDS, exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(BLENDS, setname + "_meshy_doors.blend"))
    bpy.ops.object.select_all(action="DESELECT")
    for o in bpy.context.scene.objects:
        if o.type == "MESH":
            o.select_set(True)
    bpy.ops.export_scene.gltf(filepath=glb, use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT",
                              export_image_format="JPEG", export_jpeg_quality=80,
                              export_vertex_color="NAME", export_vertex_color_name="Col",
                              export_all_vertex_colors=False)
    print("DOOR_EDIT wrote", glb, os.path.getsize(glb))


main()
