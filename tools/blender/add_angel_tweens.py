# THE ANGEL'S THREE POSE-CHANGE SHAPES (OURS) added to the shipped aod_meshy.glb
# from the saved rig, for when Meshy's download (angel_concept_v1/angel_3d.glb,
# which fit_meshy_creatures.py starts from) is no longer on disk.
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
#       --python tools/blender/add_angel_tweens.py
#
# Reads ascension/blend/creatures_meshy.blend (the rest mesh, its weights and its
# rig), re-poses it with fit_meshy_creatures.py's own functions, and writes shapes
# obj114..obj116 into both angel nodes, the blend and the glb. It first re-poses the
# twelve shapes already there and stops if any vertex lands over 1 mm (0.001 cell)
# from where it ships: that is the proof the rig is the one the glb came from.
import bpy, os, sys, tempfile
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "fit_meshy_creatures.py")
code = open(SRC).read().split("# ---------------------------------------------------------------- main")[0]
F = {"__file__": SRC, "__name__": "fit"}
exec(compile(code, SRC, "exec"), F)
spec = F["ANGEL"]
bpy.ops.wm.open_mainfile(filepath=F["BLEND_OUT"])
ob, rig = bpy.data.objects["angel_meshy_rest"], bpy.data.objects["angel_rig"]
rest = {}
for name, h, t, _, _ in spec["bones"]:
    b = rig.data.bones[name]
    rest[h] = F["from_bl"](np.array(b.head_local))
    rest[t] = F["from_bl"](np.array(b.tail_local))
wd = tempfile.mkdtemp(prefix="angel_tweens_")
docs = {base: F["morph_doc"](base, frames + spec["tweens"], wd) for base, frames, _ in spec["nodes"]}


def posed(P, ref, k, n):
    LO = F["orig_points"](spec, P)
    F["apply_pose"](spec, rig, rest, F["pose_bones"](spec, rest, LO, ref, k, n), None)
    return F["evaluated_co"](ob)


if rig.animation_data:
    rig.animation_data.action = None      # the keyed loop would pose the rig again
nodes = []
tb, tf = spec["tween_ref"]
for base, frames, ref in spec["nodes"]:
    no = bpy.data.objects[base]
    keys = no.data.shape_keys.key_blocks
    lref = F["orig_points"](spec, docs[base]["frames"][ref])
    worst = 0.0
    for k, fr in enumerate(frames):
        co = posed(docs[base]["frames"][fr], lref, k, len(frames))
        have = np.empty(len(co) * 3)
        keys[fr].data.foreach_get("co", have)
        worst = max(worst, float(np.linalg.norm(have.reshape(-1, 3) - co, axis=1).max()))
    print("CHECK %s: the six shipped shapes re-posed, worst vertex %.6f" % (base, worst))
    if worst > 0.001:
        sys.exit("the saved rig does not reproduce %s" % base)
    tref = F["orig_points"](spec, docs[tb]["frames"][tf])
    for fr in spec["tweens"]:
        co = posed(docs[base]["frames"][fr], tref, None, len(frames))
        sk = keys.get(fr) or no.shape_key_add(name=fr)
        sk.data.foreach_set("co", np.asarray(co, float).ravel())
        sk.value = 0.0
        g = F["from_bl"](co)
        P = np.array(docs[base]["frames"][fr])
        print("TWEEN %s/%s bbox %s..%s original %s..%s" % (base, fr, g.min(0).round(2), g.max(0).round(2),
              P.min(0).round(2), P.max(0).round(2)))
    nodes.append(no)
for o in bpy.context.scene.objects:
    o.select_set(False)
for no in nodes:
    no.hide_set(False)
    no.select_set(True)
bpy.context.view_layer.objects.active = nodes[0]
out = os.environ.get("OUT", spec["out"])
bpy.ops.export_scene.gltf(filepath=out, use_selection=True, export_format="GLB",
                          export_yup=True, export_apply=False, export_texcoords=True,
                          export_normals=True, export_tangents=False,
                          export_materials="EXPORT", export_image_format="JPEG",
                          export_jpeg_quality=88, export_morph=True, export_morph_normal=False,
                          export_skins=False, export_animations=False)
print("WROTE", out, os.path.getsize(out))
if "OUT" not in os.environ:
    bpy.ops.wm.save_mainfile()
