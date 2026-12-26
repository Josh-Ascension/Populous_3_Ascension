# The BLUE shaman's STAFF, modelled from the original intro film (OURS):
# a slim gold-brown shaft, a small collar, and a smooth gold open hand with four
# slim splayed fingers, a thumb toward her body, and an oval blue gem in a double
# gold ring on BOTH faces of the palm (docs/ascension/units.md "Blue's staff").
#
#   Blender -b --factory-startup --python tools/blender/make_blue_staff.py -- out.glb [look.png]
#
# Same frame as the Meshy staffs: Z up, 1.9 long, centred, the gem facing -Y.
# A smooth HIGH mesh is painted (gold darkened in its hollows) and baked onto a
# LOW mesh of under 1000 triangles that keeps the fingers and rings round.
import bpy, sys, math, os
from mathutils import Vector

OUT = sys.argv[sys.argv.index("--") + 1:]
TEX = 1024
bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene

PALM = Vector((0.0, 0.0, 0.66))      # centre of the gem
PA, PB, PT = 0.118, 0.138, 0.036     # palm half width, half height, half thickness
SHAFT_R = 0.031
# points along each finger (x, z) and the radius at each
FINGERS = [
    ([(-0.070, 0.715), (-0.125, 0.800), (-0.158, 0.868)], [0.034, 0.024, 0.021]),
    ([(-0.034, 0.755), (-0.052, 0.860), (-0.062, 0.945)], [0.036, 0.026, 0.022]),
    ([(0.028, 0.755), (0.040, 0.860), (0.046, 0.952)], [0.036, 0.026, 0.022]),
    ([(0.072, 0.715), (0.118, 0.810), (0.146, 0.886)], [0.034, 0.024, 0.021]),
    ([(0.070, 0.625), (0.146, 0.632), (0.196, 0.664)], [0.038, 0.028, 0.024]),   # thumb
]
# (z, radius) of everything below the palm
NECK = [(0.575, 0.050), (0.530, 0.038), (0.500, 0.036)]
COLLAR = [(0.500, 0.036), (0.494, 0.050), (0.462, 0.050), (0.454, 0.034)]
SHAFT = [(0.455, SHAFT_R), (0.20, SHAFT_R * 1.04), (-0.30, SHAFT_R), (-0.90, SHAFT_R * 0.94),
         (-0.95, SHAFT_R * 0.60)]


def mesh(name, v, f, mat, smooth=True):
    m = bpy.data.meshes.new(name)
    m.from_pydata(v, [], f)
    m.materials.append(mat)
    m.shade_smooth() if smooth else None
    o = bpy.data.objects.new(name, m)
    sc.collection.objects.link(o)
    return o


def lathe(name, prof, n, mat, cap=True):
    v, f = [], []
    for z, r in prof:
        v += [(r * math.cos(a), r * math.sin(a), z) for a in (math.tau * i / n for i in range(n))]
    for k in range(len(prof) - 1):
        for i in range(n):
            j = (i + 1) % n
            f.append((k * n + i, (k + 1) * n + i, (k + 1) * n + j, k * n + j))
    if cap:
        f.append(tuple(range(n)))
        f.append(tuple(reversed(range((len(prof) - 1) * n, len(prof) * n))))
    return mesh(name, v, f, mat)


def dome(name, side, prof, n, mat):
    """Rings of an oval on one face of the palm: prof = [(share of the oval, out)],
    closed at the middle when the last share is 0."""
    v, f = [], []
    for s, y in prof:
        if s == 0:
            v.append((PALM.x, side * y, PALM.z))
        else:
            v += [(PALM.x + s * PA * math.cos(a), side * y, PALM.z + s * PB * math.sin(a))
                  for a in (math.tau * i / n for i in range(n))]
    for k in range(len(prof) - 1):
        for i in range(n):
            j = (i + 1) % n
            if prof[k + 1][0] == 0:
                f.append((k * n + i, k * n + j, (k + 1) * n))
            else:
                f.append((k * n + i, k * n + j, (k + 1) * n + j, (k + 1) * n + i))
    if side > 0:
        f = [tuple(reversed(q)) for q in f]
    return mesh(name, v, f, mat)


def paint(name, light, dark, grain=0.0):
    """Emission = colour, darker in hollows (AO) and a little lighter where it faces up."""
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    t = m.node_tree
    t.nodes.clear()
    N, K = t.nodes.new, t.links.new
    ao = N("ShaderNodeAmbientOcclusion"); ao.samples = 32; ao.inputs["Distance"].default_value = 0.10
    ramp = N("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].position, ramp.color_ramp.elements[1].position = 0.25, 0.92
    ramp.color_ramp.elements[0].color, ramp.color_ramp.elements[1].color = (*dark, 1), (*light, 1)
    fac = ao.outputs["AO"]
    if grain:
        tc, mp, no = N("ShaderNodeTexCoord"), N("ShaderNodeMapping"), N("ShaderNodeTexNoise")
        mp.inputs["Scale"].default_value = (40, 40, 3)
        no.inputs["Scale"].default_value = 1.0
        K(tc.outputs["Object"], mp.inputs["Vector"]); K(mp.outputs["Vector"], no.inputs["Vector"])
        g = N("ShaderNodeMath"); g.operation = 'MULTIPLY_ADD'
        g.inputs[1].default_value, g.inputs[2].default_value = grain, -grain * 0.5
        K(no.outputs[0], g.inputs[0])
        s = N("ShaderNodeMath"); s.operation = 'ADD'
        K(fac, s.inputs[0]); K(g.outputs[0], s.inputs[1])
        fac = s.outputs[0]
    K(fac, ramp.inputs[0])
    em, mo = N("ShaderNodeEmission"), N("ShaderNodeOutputMaterial")
    K(ramp.outputs[0], em.inputs[0]); K(em.outputs[0], mo.inputs[0])
    return m


def gem_paint():
    """Deep blue, paler low down, with one soft glint high on the stone."""
    m = bpy.data.materials.new("gem")
    m.use_nodes = True
    t = m.node_tree
    t.nodes.clear()
    N, K = t.nodes.new, t.links.new
    tc = N("ShaderNodeTexCoord")
    d = N("ShaderNodeVectorMath"); d.operation = 'DISTANCE'
    sq = N("ShaderNodeVectorMath"); sq.operation = 'MULTIPLY'; sq.inputs[1].default_value = (1, 0, 1)
    d.inputs[1].default_value = (-0.016, 0, PALM.z + 0.028)
    K(tc.outputs["Object"], sq.inputs[0]); K(sq.outputs[0], d.inputs[0])
    r = N("ShaderNodeValToRGB"); e = r.color_ramp.elements
    e[0].position, e[0].color = 0.010, (0.62, 0.76, 1.0, 1)
    e[1].position, e[1].color = 0.080, (0.010, 0.025, 0.42, 1)
    x = e.new(0.022); x.color = (0.03, 0.09, 0.80, 1)
    K(d.outputs["Value"], r.inputs[0])
    em, mo = N("ShaderNodeEmission"), N("ShaderNodeOutputMaterial")
    K(r.outputs[0], em.inputs[0]); K(em.outputs[0], mo.inputs[0])
    return m


GOLD = paint("gold", (0.83, 0.42, 0.055), (0.22, 0.075, 0.008))
WOOD = paint("shaft", (0.42, 0.21, 0.045), (0.12, 0.05, 0.010), 0.7)
GEM = gem_paint()


def hand_body(voxel):
    """Palm, fingers and neck run together as one smooth skin."""
    parts = []
    bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=24, location=PALM)
    p = bpy.context.object
    p.scale = (PA, PT, PB)
    parts.append(p)
    for pts, rad in FINGERS:
        cu = bpy.data.curves.new("f", 'CURVE')
        cu.dimensions = '3D'; cu.bevel_depth = 1.0; cu.bevel_resolution = 6; cu.use_fill_caps = True
        sp = cu.splines.new('BEZIER')
        sp.bezier_points.add(len(pts) - 1)
        for b, (x, z), r in zip(sp.bezier_points, pts, rad):
            b.co = (x, 0, z); b.radius = r
            b.handle_left_type = b.handle_right_type = 'AUTO'
        o = bpy.data.objects.new("f", cu)
        sc.collection.objects.link(o)
        parts.append(o)
        bpy.ops.mesh.primitive_uv_sphere_add(segments=24, ring_count=12, radius=rad[-1],
                                             location=(pts[-1][0], 0, pts[-1][1]))
        parts.append(bpy.context.object)
    parts.append(lathe("neck", NECK, 24, GOLD))
    for o in bpy.data.objects:
        o.select_set(o in parts)
    bpy.context.view_layer.objects.active = parts[0]
    bpy.ops.object.convert(target='MESH')
    bpy.ops.object.join()
    h = bpy.context.object
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    rm = h.modifiers.new("r", 'REMESH'); rm.mode = 'VOXEL'; rm.voxel_size = voxel
    sm = h.modifiers.new("s", 'SMOOTH'); sm.iterations = 10; sm.factor = 0.5
    bpy.ops.object.modifier_apply(modifier="r")
    bpy.ops.object.modifier_apply(modifier="s")
    h.data.materials.clear(); h.data.materials.append(GOLD)
    h.data.shade_smooth()
    return h


def torus_prof(s0, s1, y0, h, n):
    """A half-round ring between two shares of the oval, standing h out of y0."""
    return [(s0 + (s1 - s0) * (1 - math.cos(math.pi * i / n)) / 2, y0 + h * math.sin(math.pi * i / n))
            for i in range(n + 1)]


def build(high):
    n = 64 if high else 15
    b = hand_body(0.0045)
    if not high:
        d = b.modifiers.new("d", 'DECIMATE')
        d.ratio = 350 / sum(len(p.vertices) - 2 for p in b.data.polygons)
        bpy.context.view_layer.objects.active = b
        bpy.ops.object.modifier_apply(modifier="d")
    o = [b, lathe("collar", COLLAR, 32 if high else 8, GOLD, False),
         lathe("shaft", SHAFT, 32 if high else 7, WOOD)]
    for s in (-1, 1):
        k = 10 if high else 2
        # (the outer ring's rim starts on the hand's middle plane, so the two faces' rings meet)
        o.append(dome("outer", s, [(1.02, 0.0)] + torus_prof(1.02, 0.74, 0.016, 0.034, k), n, GOLD))
        o.append(dome("inner", s, torus_prof(0.72, 0.46, 0.024, 0.034, k), n, GOLD))
        o.append(dome("gem", s, [(0.50, 0.036), (0.38, 0.052), (0.2, 0.060), (0, 0.062)] if high
                      else [(0.50, 0.036), (0, 0.062)], n, GEM))
    for q in bpy.data.objects:
        q.select_set(q in o)
    bpy.context.view_layer.objects.active = b
    bpy.ops.object.join()
    b.name = "staff_hi" if high else "Staff"
    return b


hi = build(True)
lo = build(False)
lo.data.uv_layers.new(name="UVMap")
bpy.ops.object.mode_set(mode='EDIT')
bpy.ops.mesh.select_all(action='SELECT')
bpy.ops.uv.smart_project(angle_limit=math.radians(66), island_margin=0.01)
bpy.ops.object.mode_set(mode='OBJECT')
img = bpy.data.images.new("staff_blue", TEX, TEX, alpha=False)
mat = bpy.data.materials.new("staff_blue")
mat.use_nodes = True
tn = mat.node_tree.nodes.new("ShaderNodeTexImage")
tn.image = img
mat.node_tree.nodes.active = tn
lo.data.materials.clear()
lo.data.materials.append(mat)
for p in lo.data.polygons:
    p.material_index = 0
sc.render.engine = 'CYCLES'
sc.cycles.device = 'CPU'
sc.cycles.samples = 16
for o in bpy.data.objects:
    o.select_set(o in (hi, lo))
bpy.context.view_layer.objects.active = lo
bpy.ops.object.bake(type='EMIT', use_selected_to_active=True, cage_extrusion=0.012,
                    max_ray_distance=0.03, margin=8, margin_type='EXTEND', use_clear=True)
bs = next(n for n in mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
mat.node_tree.links.new(tn.outputs["Color"], bs.inputs["Base Color"])
bpy.data.objects.remove(hi, do_unlink=True)
print("STAFF tris", sum(len(p.vertices) - 2 for p in lo.data.polygons))
for o in bpy.data.objects:
    o.select_set(o == lo)
bpy.ops.export_scene.gltf(filepath=os.path.abspath(OUT[0]), export_format='GLB', use_selection=True)

if len(OUT) > 1:      # a look: whole staff, then the head from the front and three-quarter
    from bpy_extras.object_utils import world_to_camera_view  # noqa: F401
    sc.view_settings.view_transform = 'Standard'
    w = bpy.data.worlds.new("w"); sc.world = w; w.use_nodes = True
    w.node_tree.nodes["Background"].inputs[0].default_value = (0.30, 0.32, 0.36, 1)
    su = bpy.data.objects.new("sun", bpy.data.lights.new("sun", 'SUN')); su.data.energy = 3.0
    su.rotation_euler = (0.7, 0.3, 0.4); sc.collection.objects.link(su)
    cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam")); sc.collection.objects.link(cam)
    cam.data.type = 'ORTHO'; sc.camera = cam
    sc.render.resolution_x, sc.render.resolution_y = 420, 700
    for i, (z, size, yaw) in enumerate(((0, 2.0, 0), (0.70, 0.66, 0), (0.70, 0.66, 45), (0.70, 0.66, 90))):
        a = math.radians(yaw)
        cam.data.ortho_scale = size
        cam.location = (3 * math.sin(a), -3 * math.cos(a), z)
        cam.rotation_euler = (math.pi / 2, 0, a)
        sc.render.filepath = os.path.abspath(OUT[1]).replace(".png", "_%d.png" % i)
        bpy.ops.render.render(write_still=True)
