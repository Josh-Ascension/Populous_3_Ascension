# Bake a rigged Meshy person into VERTEX ANIMATION TEXTURES (VAT) for the
# Ascension 3D unit renderer (render/UnitModels.gd, render/unit_vat.gdshader,
# docs/ascension/units.md).
#
# Run headless:
#   /Applications/Blender.app/Contents/MacOS/Blender -b --python \
#     tools/blender/bake_unit_vat.py -- \
#     --unit brave \
#     --rig  ascension/meshy/brave_concept_v1/brave_rigged.glb \
#     --clip run=ascension/meshy/brave_concept_v1/brave_run.glb \
#     --clip walk=ascension/meshy/brave_concept_v1/brave_walk.glb \
#     --keyed stand,pray,work,sit \
#     --out ascension_data/units [--tris 2500] [--tex 1024] [--preview sheet.png]
#
# Every unit shares Meshy's auto-rig skeleton (24 bones: Hips, Spine02..Head,
# Left/Right Shoulder/Arm/ForeArm/Hand, Left/Right UpLeg/Leg/Foot/ToeBase), so
# a clip file made for one unit plays on any other, and the hand-keyed clips
# below (KEYED) are written once as bone DIRECTIONS in the rig's own frame.
#
# What it writes, for unit U (all OURS - CLAUDE.md rule 3's exemption - but
# reproducible from the Meshy files by this script):
#   U_mesh.bin   the static mesh: u32 nverts, u32 nidx, f32 rest pos[nverts*3]
#                (Godot frame), f32 uv[nverts*2], f32 vat column[nverts],
#                u32 indices[nidx] (Godot's clockwise front faces).
#   U_vat.bin    the animation: RGBA half floats W x H (positions, Godot frame,
#                model units: 1.0 = the rest pose's height), then RGBA8 W x H
#                (normals, n * 0.5 + 0.5). W = the rig mesh's vertices, H = the
#                sum of every clip's sampled frames; clip rows are contiguous.
#   U_albedo.png the base colour, downsized, with the TRIBE MASK in alpha: the
#                blue cloth found in the albedo by blueness = b - max(r, g) of
#                the sRGB texel, smoothstep(mask_lo, mask_hi) (the hut's rule,
#                tools/blender/fit_meshy_hut.py, retired).
#   U.json       W, H, clips {name: {row, frames, loop, src}}, bounds, the
#                mask's luma range and each tribe's two colours (copied from
#                ascension_data/models/guardtower_tribes_v2_meshy.json - the original building
#                emblem's tribe colours).
#
# MODEL FRAME: Godot axes, feet at y = 0, the rest pose's height 1.0, facing
# +Z (Meshy's characters face Blender -Y; Godot (x, y, z) = (x, z, -y)).
# Root motion is taken out of every clip (the Hips' horizontal travel, as a
# linear trend over the clip), because the SIM moves the person.
import bpy, sys, os, json, math, argparse, re
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import shaman_grip as SG
from mathutils import Vector, Matrix

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
ap = argparse.ArgumentParser()
ap.add_argument("--unit", required=True)
ap.add_argument("--rig", required=True)
ap.add_argument("--clip", action="append", default=[], help="name=file.glb")
ap.add_argument("--keyed", default="", help="comma list of KEYED clip names")
ap.add_argument("--out", required=True)
ap.add_argument("--tris", type=int, default=2500)
ap.add_argument("--tex", type=int, default=1024)
ap.add_argument("--samples", type=int, default=24, help="max sampled frames per clip")
ap.add_argument("--preview", default="", help="write a workbench contact sheet of every clip")
ap.add_argument("--hut-json", default="")
ap.add_argument("--albedo", default="", help="base colour to use instead of the rig's "
                "(a repaint of the same UVs, e.g. tools/blender/paint_brave_outfit.py)")
ap.add_argument("--preview-size", type=int, default=96)
ap.add_argument("--web-audit", default="", help="write a json of 'hand web' triangle counts per clip: "
                "triangles that stretch past 2.5x their rest edge between a forearm/hand-weighted "
                "vertex and a hip/leg-weighted one. Always printed as VAT_WEB lines.")
ap.add_argument("--no-mask", action="store_true", help="no tribe mask (alpha 0): a model painted in "
                "its own tribe's colours, the tribal shamans, is never recoloured")
ap.add_argument("--upright", default="", help="json {upright_bone, upright_axis}: the held "
                "prop's rest-pose axis (tools/blender/prep_shaman_staff.py writes it), for +upright clips")
ap.add_argument("--stow", default="", help="json (tools/blender/warrior_stow.json): hand-held props "
                "(the warrior's shield and sword) that clips marked +stow re-seat on the body, "
                "rigidly, for that clip only")
args = ap.parse_args(argv)

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
HUT_JSON = args.hut_json or os.path.join(REPO, "ascension_data/models/guardtower_tribes_v2_meshy.json")
os.makedirs(args.out, exist_ok=True)

# The hut's mask ramp (fit_meshy_hut.py MASK_LO/HI were 10/255..24/255 for its
# paint); cloth is a broader, less saturated blue, so the ramp starts lower.
MASK_LO, MASK_HI = 6.0 / 255.0, 20.0 / 255.0

# ----------------------------------------------------------------- the rig
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=args.rig)
arm = next(o for o in bpy.data.objects if o.type == 'ARMATURE')
mesh = max((o for o in bpy.data.objects if o.type == 'MESH' and o.parent == arm),
           key=lambda o: len(o.data.vertices))
for o in list(bpy.data.objects):
    if o not in (arm, mesh):
        bpy.data.objects.remove(o, do_unlink=True)
scene = bpy.context.scene
scene.render.fps = 24
src_tris = sum(len(p.vertices) - 2 for p in mesh.data.polygons)

# Decimate a heavy stand-in (the shaman is ~15k triangles) ahead of the
# armature, so every frame evaluates to the same topology.
if src_tris > args.tris * 1.2:
    if mesh.data.shape_keys:
        mesh.shape_key_clear()
    bpy.context.view_layer.objects.active = mesh
    dm = mesh.modifiers.new("vat_decimate", 'DECIMATE')
    dm.ratio = args.tris / src_tris
    while mesh.modifiers[0] != dm:
        bpy.ops.object.modifier_move_up(modifier=dm.name)
    bpy.ops.object.modifier_apply(modifier=dm.name)

# --stow: CUT the props out of the body's mesh. The skinned mesh is one connected piece, so a
# prop moved alone drags long sheets of triangles behind it. Faces whose vertices are mostly
# the prop's (the shield: the vertices skinned 100% to one forearm bone; the sword: 100% to
# the hand and beyond `min_dist` of the fist) are marked, and every edge between a marked and
# an unmarked face is SPLIT, so each prop is its own island (a duplicate vertex sits where
# the old one did: in every clip but the +stow ones nothing moves a pixel).
STOW = json.load(open(args.stow)) if args.stow else None
_stow = None


def _bone_name(k):
    if "mixamorig:Hips" not in arm.data.bones:
        return k
    return "mixamorig:" + {"Spine02": "Spine", "Spine01": "Spine1", "Spine": "Spine2", "neck": "Neck",
                           "head_end": "HeadTop_End"}.get(k, k)


def stow_split():
    me = mesh.data
    vg_name = {g.index: g.name for g in mesh.vertex_groups}
    wts = [{vg_name[g.group]: g.weight for g in v.groups if g.weight > 0.001} for v in me.vertices]
    mwx = mesh.matrix_world
    R = np.array([tuple(mwx @ v.co) for v in me.vertices])
    masks = {}
    sh = STOW.get("shield")
    if sh:
        g = _bone_name(sh["group"])
        masks["shield"] = np.array([len(w) == 1 and g in w for w in wts])
    sw = STOW.get("sword")
    if sw:
        g = _bone_name(sw["group"])
        single = np.array([len(w) == 1 and g in w for w in wts])
        fist = [i for i, w in enumerate(wts) if len(w) > 1 and w.get(g, 0) > 0.3]
        dist = np.linalg.norm(R - R[fist].mean(0), axis=1)
        masks["sword"] = single & (dist > sw["min_dist"])
    # Give each prop's faces vertices of their own: a copy of every vertex a prop face uses
    # (same place, same weights), the face corners re-pointed at the copies. The originals the
    # prop leaves behind stay in the mesh, unused, so the model's bounds - and so the scale
    # of every baked row - are exactly what they were.
    nv0 = len(me.vertices)
    for k, m in masks.items():
        prop_polys = [p for p in me.polygons if any(i < nv0 and m[i] for i in p.vertices)]
        used = sorted({i for p in prop_polys for i in p.vertices})
        base = len(me.vertices)
        me.vertices.add(len(used))
        remap = {}
        for j, i in enumerate(used):
            remap[i] = base + j
            me.vertices[base + j].co = me.vertices[i].co
            for g in list(me.vertices[i].groups):
                mesh.vertex_groups[g.group].add([base + j], g.weight, 'REPLACE')
        flag = me.attributes.new("stow_" + k, 'INT', 'FACE')
        for p in prop_polys:
            flag.data[p.index].value = 1
            for li in range(p.loop_start, p.loop_start + p.loop_total):
                me.loops[li].vertex_index = remap[me.loops[li].vertex_index]
    me.update(calc_edges=True)
    print("VAT_STOW_SPLIT %s: %d -> %d vertices" % (
        {k: int(v.sum()) for k, v in masks.items()}, nv0, len(me.vertices)))


if STOW:
    stow_split()
me0 = mesh.data
me0.calc_loop_triangles()
NV = len(me0.vertices)
print("VAT_MESH src_tris=%d tris=%d verts=%d" % (src_tris, len(me0.loop_triangles), NV))

# ----------------------------------------------------------------- albedo + tribe mask
mat = me0.materials[0]
bsdf = next(n for n in mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
img = next(l.from_node.image for l in mat.node_tree.links
           if l.to_node == bsdf and l.to_socket.name == "Base Color")
if args.albedo:
    img = bpy.data.images.load(os.path.abspath(args.albedo))
    print("VAT_ALBEDO", args.albedo)
if img.size[0] != args.tex:
    img.scale(args.tex, args.tex)
px = np.array(img.pixels[:], dtype=np.float32).reshape(args.tex, args.tex, 4)
# Image.pixels are LINEAR for an sRGB image? No: for byte images Blender
# returns the stored (sRGB-encoded) values, which is what the hut rule reads.
srgb = px[:, :, :3]
blue = srgb[:, :, 2] - np.maximum(srgb[:, :, 0], srgb[:, :, 1])
t = np.clip((blue - MASK_LO) / (MASK_HI - MASK_LO), 0.0, 1.0)
mask = t * t * (3.0 - 2.0 * t)
if args.no_mask:
    mask = np.zeros_like(mask)
luma = srgb @ np.array([0.299, 0.587, 0.114], dtype=np.float32)
sel = mask > 0.5
luma_lo = float(np.percentile(luma[sel], 5)) if sel.any() else 0.1
luma_hi = float(np.percentile(luma[sel], 95)) if sel.any() else 0.3
print("VAT_MASK texels>0.5: %.4f  luma 5/95 pct %.4f %.4f" % (sel.mean(), luma_lo, luma_hi))
px[:, :, 3] = mask
out_img = bpy.data.images.new(args.unit + "_albedo", args.tex, args.tex, alpha=True)
out_img.pixels = px.ravel()
out_img.filepath_raw = os.path.join(args.out, args.unit + "_albedo.png")
out_img.file_format = 'PNG'
out_img.save()

# ----------------------------------------------------------------- model frame
mw = mesh.matrix_world.copy()
rest = np.array([tuple(mw @ v.co) for v in me0.vertices], dtype=np.float64)
HEIGHT = rest[:, 2].max() - rest[:, 2].min()
# THE FLOOR is under the figure's own lowest point. A held staff (--upright; the atlas's
# top-right corner, prep_shaman_staff.py) may hang below the feet in the rest pose and in a
# kneel, and is no floor: it goes into the ground instead of holding the figure off it.
stands = np.ones(NV, bool)
if args.upright:
    _uv = me0.uv_layers.active.data
    for _l in me0.loops:
        if _uv[_l.index].uv[0] > 0.751 and _uv[_l.index].uv[1] > 0.751:
            stands[_l.vertex_index] = False
zmin = rest[stands, 2].min()
CX = 0.5 * (rest[:, 0].min() + rest[:, 0].max())
CY = 0.5 * (rest[:, 1].min() + rest[:, 1].max())


def to_godot(p):          # Blender world (N x 3) -> model frame
    q = np.empty_like(p)
    q[:, 0] = (p[:, 0] - CX) / HEIGHT
    q[:, 1] = (p[:, 2] - zmin) / HEIGHT
    q[:, 2] = -(p[:, 1] - CY) / HEIGHT
    return q


def dir_godot(n):
    q = np.empty_like(n)
    q[:, 0] = n[:, 0]
    q[:, 1] = n[:, 2]
    q[:, 2] = -n[:, 1]
    return q


# ----------------------------------------------------------------- clip actions
def assign(action):
    ad = arm.animation_data or arm.animation_data_create()
    ad.action = action
    if hasattr(ad, "action_slot") and action is not None and len(action.slots) > 0:
        ad.action_slot = action.slots[0]


clips = []      # (name, action, frame_start, frame_end, loop, src)
_imported = {}  # path -> {action name: action}


def import_actions(path):
    if path in _imported:
        return _imported[path]
    before = set(bpy.data.objects)
    acts_before = set(bpy.data.actions)
    bpy.ops.import_scene.gltf(filepath=path)
    got = {}
    for a in bpy.data.actions:
        if a not in acts_before:
            a.use_fake_user = True
            got[a.name] = a
    for o in set(bpy.data.objects) - before:
        bpy.data.objects.remove(o, do_unlink=True)
    _imported[path] = got
    return got


clip_samples = {}  # clip name -> its own sample count (%N)
clip_hop = {}  # clip name -> peak foot lift (body heights) of +hop=P
FLOOR_CAP = 0.25  # +floor: the most air a thrown body keeps (body heights), see the modifier
FLOOR_AIR_MARGIN = 0.08  # +floor: rise above the first sample that is not yet air
clip_idle = {}  # clip name -> loop seconds of +idle=SECONDS
clip_mods = {}  # clip name -> set of "kneel", "upright"
UPRIGHT = json.load(open(args.upright)) if args.upright else None
# --clip NAME=FILE[#ACTION][@F0-F1][+kneel][+ground][+inplace][%N][!once]:  (%N = N samples for this clip)
# file's actions (substring match), F0-F1 a sub-range of it in its own frames
# (one swing of a long chop), !once marks a one-shot (no wrap), +kneel lays
# the KNEEL legs (below) under the clip and bows the torso while the hands are
# low - Meshy's standing cheer becomes the PRAY bank's kneeling worship
# (bow, arms up, bow; animations.json bank 8); +upright turns the --upright
# bone about its head every sample so the prop it holds (the shaman's staff)
# stands vertical whatever the clip does with the arm.
for spec in args.clip:
    name, rest_s = spec.split("=", 1)
    loop = True
    if "+kneel" in rest_s:
        clip_mods.setdefault(name, set()).add("kneel")
        rest_s = rest_s.replace("+kneel", "")
    if "+ground" in rest_s:
        # lowest vertex of the whole clip on the floor: a Meshy text-to-motion (SMPL) clip keys
        # the pelvis about 0.6 body heights above where its rest pose puts it
        clip_mods.setdefault(name, set()).add("ground")
        rest_s = rest_s.replace("+ground", "")
    if "+floor" in rest_s:
        # a FALL: every sample's own lowest vertex goes to the rest pose's floor (a thrown body keeps a
        # little air, see FLOOR_CAP), where +ground lifts the whole clip by its single lowest sample - which
        # left the standing start of a Meshy death 0.03-0.45 heights above the ground (the SMPL pelvis does
        # not sit where the rest pose's does, and the lying body sits lower than the man stood)
        clip_mods.setdefault(name, set()).add("floor")
        rest_s = rest_s.replace("+floor", "")
    if "+feet" in rest_s:
        # like +ground, but her FEET stand where they stand at rest (the lowest vertex weighted
        # to a foot or toe bone, over the clip, goes to the rest pose's lowest foot vertex):
        # the staff's foot is not the floor, so a clip that lifts the staff (the shaman's hop)
        # does not leave her standing above the ground
        clip_mods.setdefault(name, set()).add("feet")
        rest_s = rest_s.replace("+feet", "")
    if "+knees" in rest_s:
        # a KNEEL: the lowest vertex of her shins and feet, over the clip, goes to the floor. Her
        # headdress and staff reach lower in the bow and would hold her knees off the ground.
        clip_mods.setdefault(name, set()).add("knees")
        rest_s = rest_s.replace("+knees", "")
    if "+inplace" in rest_s:
        # the hips' horizontal position held at the clip's first sample (a walk-up-and-bend such
        # as the fountain drink would otherwise leave the linear root-motion fit wandering)
        clip_mods.setdefault(name, set()).add("inplace")
        rest_s = rest_s.replace("+inplace", "")
    if "+upright" in rest_s:
        clip_mods.setdefault(name, set()).add("upright")
        rest_s = rest_s.replace("+upright", "")
    if "+armsout" in rest_s:
        # the staff arm is already held out to the side (the shaman's cast): skip the staff
        # arm's abduct swing (a fixed turn about the front axis, which lifts an arm held
        # out sideways up over her head) and the lean; the wrist still stands the staff up
        clip_mods.setdefault(name, set()).add("armsout")
        rest_s = rest_s.replace("+armsout", "")
    _mh = re.search(r"\+hop=([0-9.]+)", rest_s)
    if _mh:
        # +hop=P: the airborne rows (the stretch where her feet are off the floor, around the
        # clip's highest foot sample) are raised so the feet's lift follows a parabola peaking
        # at P body heights, in the clip's own timing: 0 at takeoff and landing, so the crouch
        # and the landing stay grounded (needs +feet). Only ever adds height.
        clip_hop[name] = float(_mh.group(1))
        rest_s = rest_s.replace(_mh.group(0), "")
    _mi = re.search(r"\+idle=([0-9.]+)", rest_s)
    if _mi:
        # +idle=SECONDS: the clip is ONE STILL POSE (its first frame), held for a loop of that
        # length while she breathes and lifts and taps the held staff (idle_motion below)
        clip_idle[name] = float(_mi.group(1))
        rest_s = rest_s.replace(_mi.group(0), "")
    if "+stow" in rest_s:
        # --stow's props leave the hand and ride the spine / hip for this clip only (with
        # no --stow given the modifier does nothing, so the A/B bake is the same command)
        clip_mods.setdefault(name, set()).add("stow")
        rest_s = rest_s.replace("+stow", "")
    if rest_s.endswith("!once"):
        loop = False
        rest_s = rest_s[:-5]
    nsamp = None
    if "%" in rest_s:
        # %N: sample this clip at N frames instead of --samples (a short strike
        # needs no 24 rows; the VAT is rows x points x 12 bytes per unit)
        rest_s, nsamp_s = rest_s.rsplit("%", 1)
        nsamp = int(nsamp_s)
    rng = None
    if "@" in rest_s:
        rest_s, r = rest_s.rsplit("@", 1)
        rng = tuple(float(x) for x in r.split("-"))
    aname = None
    if "#" in rest_s:
        rest_s, aname = rest_s.split("#", 1)
    path = rest_s
    acts = import_actions(path)
    if aname:
        # an exact name wins ("Walk" is also inside "Carry_..._Walk_inplace")
        cand = [a for n, a in acts.items() if aname == n] or [a for n, a in acts.items() if aname in n]
        if not cand:
            raise SystemExit("no action %r in %s (have %s)" % (aname, path, list(acts)))
        act = cand[0]
    else:
        act = max(acts.values(), key=lambda a: a.frame_range[1] - a.frame_range[0])
    f0, f1 = rng if rng else tuple(act.frame_range)
    if name in clip_idle:
        f1, loop = f0 + 24.0 * clip_idle[name], True
    clips.append((name, act, f0, f1, loop, os.path.basename(path) + (("#" + aname) if aname else "")
                  + ("@%g-%g" % rng if rng else "")))
    if nsamp:
        clip_samples[name] = nsamp


# --- HAND-KEYED clips: poses as absolute bone DIRECTIONS in the rig frame
# (Blender: +Z up, the character faces -Y, his left is +X). Each pose names a
# Hips height (fraction of the rest hips height, None = rest) and per-bone aims;
# a bone not named keeps its rest rotation relative to its parent. Mirrored
# pairs are written once for the left side ("L*") and reflected in x.
F = (0.0, -1.0, 0.0)


def mirror(d):
    return (-d[0], d[1], d[2])


def pose(hips=None, spine=None, head=None, arm=None, fore=None, hand=None,
         rarm=None, rfore=None, rhand=None, upleg=None, leg=None, foot=None,
         rupleg=None, rleg=None, rfoot=None, hips_fwd=0.0):
    p = {"_hips": hips, "_hips_fwd": hips_fwd}
    if spine: p["Spine02"] = spine
    if head: p["Head"] = head
    for side, a, fo, ha in (("Left", arm, fore, hand),
                            ("Right", rarm or (arm and mirror(arm)),
                             rfore or (fore and mirror(fore)), rhand or (hand and mirror(hand)))):
        if a: p[side + "Arm"] = a
        if fo: p[side + "ForeArm"] = fo
        if ha: p[side + "Hand"] = ha
    for side, u, l, f in (("Left", upleg, leg, foot),
                          ("Right", rupleg or (upleg and mirror(upleg)),
                           rleg or (leg and mirror(leg)), rfoot or (foot and mirror(foot)))):
        if u: p[side + "UpLeg"] = u
        if l: p[side + "Leg"] = l
        if f: p[side + "Foot"] = f
    return p


# Arms folded across the chest, as the STAND sprite (bank 6) holds them.
FOLD = dict(arm=(0.22, -0.30, -0.93), fore=(-0.80, -0.55, 0.22), hand=(-0.85, -0.45, 0.25))
FOLD_B = dict(arm=(0.22, -0.30, -0.93), fore=(-0.80, -0.55, 0.26), hand=(-0.85, -0.45, 0.28))
KNEEL = dict(hips=0.40, upleg=(0.12, -0.62, -0.78), leg=(0.0, 0.98, -0.18), foot=(0.0, 0.9, -0.3))
SIT = dict(hips=0.17, upleg=(0.18, -0.62, 0.76), leg=(0.05, -0.28, -0.96), foot=(0.1, -0.9, -0.4))

KEYED = {
    # name: (loop, [(frame, pose), ...]) - frames at 24 fps; a loop's last key
    # is its first again.
    "stand": (True, [
        (0, pose(spine=(0.0, 0.02, 1.0), **FOLD)),
        (24, pose(spine=(0.0, -0.03, 1.0), head=(0.0, -0.12, 0.99), **FOLD_B)),
        (48, pose(spine=(0.0, 0.02, 1.0), **FOLD)),
    ]),
    # PRAY (bank 8): kneeling, bowed to the ground, arms swept up overhead and
    # back down - six sprite frames: bow, reach, up, up, up, reach.
    "pray": (True, [
        (0, pose(spine=(0.0, -0.85, 0.25), head=(0.0, -0.95, -0.1),
                 arm=(0.18, -0.75, -0.62), fore=(0.05, -0.85, -0.52), hand=(0.0, -0.9, -0.4), **KNEEL)),
        (4, pose(spine=(0.0, -0.6, 0.8), head=(0.0, -0.8, 0.5),
                 arm=(0.2, -0.97, 0.05), fore=(0.1, -0.99, 0.05), hand=(0.05, -1.0, 0.0), **KNEEL)),
        (8, pose(spine=(0.0, 0.12, 0.99), head=(0.0, 0.35, 0.94),
                 arm=(0.42, -0.05, 0.9), fore=(0.3, 0.0, 0.95), hand=(0.25, 0.0, 0.97), **KNEEL)),
        (16, pose(spine=(0.0, 0.15, 0.99), head=(0.0, 0.4, 0.92),
                  arm=(0.45, -0.05, 0.89), fore=(0.33, 0.0, 0.94), hand=(0.3, 0.0, 0.95), **KNEEL)),
        (20, pose(spine=(0.0, -0.6, 0.8), head=(0.0, -0.8, 0.5),
                  arm=(0.2, -0.97, 0.05), fore=(0.1, -0.99, 0.05), hand=(0.05, -1.0, 0.0), **KNEEL)),
        (24, pose(spine=(0.0, -0.85, 0.25), head=(0.0, -0.95, -0.1),
                  arm=(0.18, -0.75, -0.62), fore=(0.05, -0.85, -0.52), hand=(0.0, -0.9, -0.4), **KNEEL)),
    ]),
    # WORK (bank 11, the chop and the builder's hammering): both hands raised
    # over the head and brought down in front, four sprite frames.
    "work": (True, [
        (0, pose(spine=(0.0, 0.15, 0.99), arm=(0.12, 0.25, 0.96), fore=(-0.25, 0.55, 0.8),
                 hand=(-0.3, 0.6, 0.75), upleg=(0.22, -0.1, -0.97))),
        (6, pose(spine=(0.0, -0.2, 0.98), arm=(0.1, -0.85, 0.5), fore=(-0.2, -0.95, 0.2),
                 hand=(-0.25, -0.95, 0.15), upleg=(0.22, -0.1, -0.97))),
        (12, pose(hips=0.95, spine=(0.0, -0.5, 0.87), arm=(0.08, -0.8, -0.6), fore=(-0.15, -0.6, -0.78),
                  hand=(-0.2, -0.5, -0.84), upleg=(0.22, -0.2, -0.95))),
        (18, pose(spine=(0.0, -0.1, 0.99), arm=(0.12, -0.35, 0.93), fore=(-0.2, 0.0, 0.98),
                  hand=(-0.25, 0.1, 0.96), upleg=(0.22, -0.1, -0.97))),
        (24, pose(spine=(0.0, 0.15, 0.99), arm=(0.12, 0.25, 0.96), fore=(-0.25, 0.55, 0.8),
                  hand=(-0.3, 0.6, 0.75), upleg=(0.22, -0.1, -0.97))),
    ]),
    # SIT (bank 18, a listener sitting down; the engine holds its last frame):
    # standing, crouching, then seated hugging the knees - one shot.
    "sit": (False, [
        (0, pose(spine=(0.0, 0.02, 1.0), **FOLD)),
        (4, pose(spine=(0.0, 0.02, 1.0), **FOLD)),
        (8, pose(hips=0.6, spine=(0.0, -0.45, 0.89), upleg=(0.15, -0.8, -0.58), leg=(0.0, 0.45, -0.89),
                 arm=(0.2, -0.6, -0.78), fore=(-0.3, -0.9, -0.3), hand=(-0.4, -0.9, -0.2))),
        (12, pose(spine=(0.0, -0.3, 0.95), head=(0.0, -0.2, 0.98), arm=(0.25, -0.8, -0.55),
                  fore=(-0.75, -0.6, 0.1), hand=(-0.85, -0.5, 0.1), **SIT)),
        (24, pose(spine=(0.0, -0.3, 0.95), head=(0.0, -0.2, 0.98), arm=(0.25, -0.8, -0.55),
                  fore=(-0.75, -0.6, 0.1), hand=(-0.85, -0.5, 0.1), **SIT)),
    ]),
}

BOW_DEG = 55.0
ORDER = ["Spine02", "Head", "LeftArm", "LeftForeArm", "LeftHand", "RightArm",
         "RightForeArm", "RightHand", "LeftUpLeg", "LeftLeg", "LeftFoot",
         "RightUpLeg", "RightLeg", "RightFoot"]


class _Bones:
    """The pose bones by the API rig's names. A web-rigged unit (`mixamorig:` names, the
    retargeted units of tools/blender/retarget_unit_clips.py) answers the same keys:
    Spine02 -> mixamorig:Spine, Spine01 -> Spine1, Spine -> Spine2, neck -> Neck;
    every other bone is its own name with the prefix."""
    WEB = {"Spine02": "Spine", "Spine01": "Spine1", "Spine": "Spine2", "neck": "Neck",
           "head_end": "HeadTop_End"}

    def __init__(self, bones):
        self.b = bones
        self.prefix = "mixamorig:" if "mixamorig:Hips" in bones else ""

    def __getitem__(self, k):
        return self.b[self.prefix + self.WEB.get(k, k) if self.prefix else k]

    def __iter__(self):
        return iter(self.b)


pbs = _Bones(arm.pose.bones)
rest_hips = (arm.matrix_world @ pbs["Hips"].bone.head_local)
aw_inv = arm.matrix_world.inverted()


def reset_pose():
    for pb in pbs:
        pb.rotation_mode = 'QUATERNION'
        pb.rotation_quaternion = (1, 0, 0, 0)
        pb.location = (0, 0, 0)
        pb.scale = (1, 1, 1)
    bpy.context.view_layer.update()


def apply_pose(p, reset=True):
    if reset:
        reset_pose()
    if p.get("_hips") is not None:
        hb = pbs["Hips"]
        m = hb.matrix.copy()
        target = Vector((rest_hips.x, rest_hips.y, rest_hips.z * p["_hips"]))
        m.translation = aw_inv @ target
        hb.matrix = m
        bpy.context.view_layer.update()
    for name in ORDER:
        if name not in p:
            continue
        pb = pbs[name]
        m = pb.matrix.copy()
        cur = (m.to_3x3() @ Vector((0, 1, 0))).normalized()
        want = Vector(p[name]).normalized()
        q = cur.rotation_difference(want)
        head = m.translation.copy()
        pb.matrix = Matrix.Translation(head) @ q.to_matrix().to_4x4() @ Matrix.Translation(-head) @ m
        bpy.context.view_layer.update()


for name in [s for s in args.keyed.split(",") if s]:
    loop, keys = KEYED[name]
    assign(None)
    stored = []
    for fr, p in keys:
        apply_pose(p)
        stored.append((fr, {pb.name: (pb.location.copy(), pb.rotation_quaternion.copy()) for pb in pbs}))
    act = bpy.data.actions.new("vat_" + name)
    act.use_fake_user = True
    assign(act)
    for fr, vals in stored:
        for pb in pbs:
            pb.location, pb.rotation_quaternion = vals[pb.name]
            pb.keyframe_insert("location", frame=fr)
            pb.keyframe_insert("rotation_quaternion", frame=fr)
    clips.append((name, act, float(keys[0][0]), float(keys[-1][0]), loop, "keyed"))

# ----------------------------------------------------------------- stow
# A PER-CLIP PROP OVERRIDE (warrior, praying): the shield and sword are skinned to his
# hand bones, so a clip with raised hands lifts them overhead. The original's sprite
# prays with empty hands, shield on the back and sword at the hip. For a clip marked
# +stow the prop vertices are moved in the REST pose to their stowed place and weighted
# 100% to a body bone (spine / hips), so the armature carries them rigidly with it; the
# rest co and weights are put back afterwards, so every other clip bakes the same bytes.
def _rot_to(a, b):
    return Vector(a).normalized().rotation_difference(Vector(b).normalized()).to_matrix()


def _island(label):
    att = me0.attributes.get("stow_" + label)
    vs = set()
    for poly in me0.polygons:
        if att.data[poly.index].value:
            vs.update(poly.vertices)
    return sorted(vs)


def _fold(new, rest_sel, is_prop):
    """The island carries a one-face ring of the body's own vertices (the cut runs through
    faces that touch the prop): fold each onto its nearest true prop vertex, so those faces
    collapse into the prop's rim instead of travelling as shards of skin."""
    is_prop = np.array(is_prop)
    pi = np.where(is_prop)[0]
    for k in np.where(~is_prop)[0]:
        new[k] = new[pi[np.argmin(np.linalg.norm(rest_sel[pi] - rest_sel[k], axis=1))]]
    return new


def stow_prepare():
    global _stow
    if _stow is not None or not STOW:
        return
    mwi = mw.inverted()
    R = np.array(rest)
    vg_name = {g.index: g.name for g in mesh.vertex_groups}
    wts = [{vg_name[g.group]: g.weight for g in v.groups if g.weight > 0.001} for v in me0.vertices]
    items = []
    sh = STOW.get("shield")
    if sh:
        sel = _island("shield")
        c0 = R[sel].mean(0)
        u, sv, vt = np.linalg.svd(R[sel] - c0)
        n0 = vt[2]                       # the plate's thinnest axis
        if n0 @ (c0 - np.array(tuple(arm.matrix_world @ pbs["Spine"].bone.head_local))) < 0:
            n0 = -n0                     # the convex face: away from the body
        M = _rot_to(n0, sh["normal_to"])
        if sh.get("spin_deg"):
            M = Matrix.Rotation(math.radians(sh["spin_deg"]), 3, Vector(sh["normal_to"]).normalized()) @ M
        new = (np.array(M) @ (R[sel] - c0).T).T + np.array(sh["centre_to"])
        gm = pbs[sh["group"]].name
        new = _fold(new, R[sel], [len(wts[i]) == 1 and gm in wts[i] for i in sel])
        items.append(("shield", sel, new, pbs[sh["bone"]].name))
    sw = STOW.get("sword")
    if sw:
        gname = pbs[sw["group"]].name
        sel = _island("sword")
        fist = [i for i, w in enumerate(wts) if len(w) > 1 and w.get(gname, 0) > 0.3]
        fc = R[fist].mean(0)
        d = np.linalg.norm(R[sel] - fc, axis=1)
        order = np.argsort(d)
        b0 = R[sel][order[:max(3, len(sel) // 8)]].mean(0)
        tip = R[sel][order[-max(3, len(sel) // 10):]].mean(0)
        M = _rot_to(tip - b0, sw["dir_to"])
        if sw.get("roll_deg"):
            M = Matrix.Rotation(math.radians(sw["roll_deg"]), 3, Vector(sw["dir_to"]).normalized()) @ M
        new = (np.array(M) @ (R[sel] - b0).T).T + np.array(sw["base_to"])
        new = _fold(new, R[sel], [len(wts[i]) == 1 and gname in wts[i] and d[k] > sw["min_dist"]
                                  for k, i in enumerate(sel)])
        items.append(("sword", sel, new, pbs[sw["bone"]].name))
    _stow = []
    for label, sel, new, bone in items:
        saved = [(me0.vertices[i].co.copy(), [(g.group, g.weight) for g in me0.vertices[i].groups]) for i in sel]
        _stow.append((label, sel, [mwi @ Vector(tuple(p)) for p in new], bone, saved))
        print("VAT_STOW %s: %d vertices -> %s" % (label, len(sel), bone))


def stow_apply(on):
    if not _stow:
        return
    for label, sel, new, bone, saved in _stow:
        tg = mesh.vertex_groups.get(bone) or mesh.vertex_groups.new(name=bone)
        for k, i in enumerate(sel):
            v = me0.vertices[i]
            if on:
                for g in list(v.groups):
                    mesh.vertex_groups[g.group].remove([i])
                tg.add([i], 1.0, 'REPLACE')
                v.co = new[k]
            else:
                tg.remove([i])
                v.co = saved[k][0]
                for gi, w in saved[k][1]:
                    mesh.vertex_groups[gi].add([i], w, 'REPLACE')
    me0.update()
    bpy.context.view_layer.update()


# ----------------------------------------------------------------- staff check
_staff_mask = _body_mask = _fist_mask = None


def staff_check(name, frames):
    """VAT_STAFF_CHECK=1 (verification only): the nearest approach of the held
    staff to the body in every sample of an upright clip, in cm of a 1.7 m
    figure. The staff is the mesh's top-right atlas quadrant (u and v >= 0.75,
    prep_shaman_staff.py); the body is everything except her right arm, forearm and
    hand, which carry it. Prints the clip's minimum and the minimum over the
    staff's upper 25% (its head)."""
    from mathutils import kdtree
    staff_masks()
    sidx = np.where(_staff_mask)[0]
    bidx = np.where(_body_mask)[0]
    cm = 170.0 / HEIGHT
    worst, worst_head = 1e9, 1e9
    who = None
    gnm = {g.index: g.name for g in mesh.vertex_groups}
    for co, nr in frames:
        kd = kdtree.KDTree(len(bidx))
        for k, i in enumerate(bidx):
            kd.insert(Vector(co[i]), k)
        kd.balance()
        sz = co[sidx, 2]
        top = sz >= sz.max() - 0.25 * (sz.max() - sz.min())
        for k, i in enumerate(sidx):
            _, bk, d = kd.find(Vector(co[i]))
            if d < worst:
                bv = me0.vertices[int(bidx[bk])]
                top_g = max(bv.groups, key=lambda g: g.weight)
                who = (gnm[top_g.group].replace("mixamorig:", ""), round((co[i][2] - sz.min()) / max(1e-9, sz.max() - sz.min()), 2))
                if os.environ.get("VAT_STAFF_CHECK") == "2":
                    print("   WORST", name, "staff", i, tuple(round(float(c), 3) for c in co[i]), "body", int(bidx[bk]),
                          tuple(round(float(c), 3) for c in co[int(bidx[bk])]), [(gnm[g.group], round(g.weight, 2)) for g in bv.groups], round(d, 4))
            worst = min(worst, d)
            if top[k]:
                worst_head = min(worst_head, d)
    skip = float((UPRIGHT.get("lean") or {}).get("grip_skip_cm", 12.0)) * HEIGHT / 170.0
    beyond = min(staff_clearance(co, skip) for co, nr in frames)
    print("STAFF_CHECK %-6s nearest %.1f cm (body bone %s, staff height %s), head nearest %.1f cm, beyond %.0f cm of the fist %.1f cm"
          % (name, worst * cm, who[0], who[1], worst_head * cm, skip * cm, beyond * cm))


def staff_masks():
    global _staff_mask, _body_mask, _fist_mask
    if _staff_mask is None:
        uvl = me0.uv_layers.active.data
        sm = np.zeros(NV, bool)
        for li, l in enumerate(me0.loops):
            u = uvl[li].uv
            if u[0] > 0.755 and u[1] > 0.755:
                sm[l.vertex_index] = True
        gname = {g.index: g.name for g in mesh.vertex_groups}
        hand = np.zeros(NV, bool)
        for v in me0.vertices:
            w = sum(g.weight for g in v.groups
                    if gname[g.group].split(":")[-1] in ("RightArm", "RightForeArm") or "RightHand" in gname[g.group])
            hand[v.index] = w > 0.3
        _staff_mask, _body_mask = sm, ~sm & ~hand
        fist = np.zeros(NV, bool)       # the hand proper (not arm or forearm): where the fist closes
        for v in me0.vertices:
            fist[v.index] = sum(g.weight for g in v.groups if "RightHand" in gname[g.group]) > 0.5
        _fist_mask = fist
        print("STAFF_CHECK staff verts %d body verts %d" % (sm.sum(), _body_mask.sum()))


def staff_clearance(co, grip_skip=0.0):
    """Nearest staff vertex to the body (not her gripping hand and forearm), in
    the same units as co. Shares staff_check's masks. grip_skip > 0 leaves out
    the staff vertices within that distance of her fist: where she holds it the
    staff is, by definition, beside her hand - and beside her head when the hand
    is raised to it (cast, pray) - so only the rest of the staff can be asked to
    keep clear."""
    from mathutils import kdtree
    staff_masks()
    sidx = np.where(_staff_mask)[0]
    if grip_skip > 0.0:
        hand = co[_fist_mask].mean(axis=0)
        sidx = sidx[np.linalg.norm(co[sidx] - hand, axis=1) > grip_skip]
    bidx = np.where(_body_mask)[0]
    kd = kdtree.KDTree(len(bidx))
    for k, i in enumerate(bidx):
        kd.insert(Vector(co[i]), k)
    kd.balance()
    return min(kd.find(Vector(co[i]))[2] for i in sidx)


def adaptive_abduct(ts, sample):
    """HOLD THE STAFF CLEAR OF HER, whatever the clip does with the arm. For each
    sample find the smallest abduction (from the base deg, in 6-degree steps, to
    max) at which the staff's nearest approach to the body is clear_cm of a 1.7 m
    figure, then smooth the track over +-2 samples (a max filter, then a mean,
    which can never fall below any sample's own need) so the arm does not
    twitch. A loop wraps. Returns degrees per sample."""
    AB = UPRIGHT["abduct"]
    base, top = float(AB["deg"]), float(AB.get("max", 75.0))
    want = AB["clear_cm"] * HEIGHT / 170.0
    need = []
    for tt in ts:
        a, best = base, (-1.0, base)
        while True:
            (co, _), _h = sample(tt, a)
            c = staff_clearance(co)
            if c > best[0]:
                best = (c, a)
            if c >= want or a >= top:
                break
            a = min(top, a + 6.0)
        need.append(a if best[0] >= want else best[1])
    n = len(need)
    mx = [max(need[(i + d) % n] for d in range(-2, 3)) for i in range(n)]
    out = [sum(mx[(i + d) % n] for d in range(-2, 3)) / 5.0 for i in range(n)]
    print("ABDUCT %s: need %s -> %s" % (name, [round(v) for v in need], [round(v) for v in out]))
    return out


def adaptive_lean(ts, sample, abd):
    """LEAN THE STAFF for a clip whose arm swing alone (adaptive_abduct,
    saturated at its max) cannot keep it clear of her: run, cast, pray, where
    the hand is at her chin or overhead so a vertical staff passes beside her
    head. One lean for the whole clip - a staff that tips a different way every
    few samples reads as flailing, and clearance is far from monotonic in the
    angle, so a per-sample search came out fragmented (tried). Over the eight
    horizontal directions and lean angles in 6-degree steps to lean.max (and no
    lean), take the one that maximises the mean over the clip's samples of the
    staff's clearance from her body capped at clear_cm - the staff's own
    neighbourhood of her fist (grip_skip_cm) left out - breaking ties toward the
    smaller lean. Returns [(deg, (x, y))] per sample."""
    AB = UPRIGHT["abduct"]
    LN = UPRIGHT["lean"]
    top = float(LN["max"])
    want = AB["clear_cm"] * HEIGHT / 170.0
    skip = float(LN.get("grip_skip_cm", 0.0)) * HEIGHT / 170.0
    dirs = [(math.cos(k * math.pi / 4), math.sin(k * math.pi / 4)) for k in range(8)]
    cands = [(0.0, dirs[0])] + [(a, d) for a in [6.0 * i for i in range(1, int(top // 6) + 1)] for d in dirs]
    best = None
    for a, d in cands:
        cs = []
        for k, tt in enumerate(ts):
            (co, _), _h = sample(tt, abd[k], (a, d))
            cs.append(min(staff_clearance(co, skip), want))
        key = (sum(cs) / len(cs) - 1e-4 * a, min(cs))
        if best is None or key > best[0]:
            best = (key, a, d, cs)
    cm = 170.0 / HEIGHT
    print("LEAN %s: %.0f degrees toward %.0f deg (model XY), mean capped clearance %.2f cm, worst sample %.2f cm"
          % (name, best[1], math.degrees(math.atan2(best[2][1], best[2][0])), best[0][0] * cm, best[0][1] * cm))
    return [(best[1], best[2])] * len(ts)


# ----------------------------------------------------------------- the standing idle (+idle)
# OURS. The original's S_ANIM_SHAMEN_STAND keeps her body still, left hand on her hip, and
# flicks the short stick in her right hand; with a tall staff that becomes a lift and a tap.
IDLE_CHEST_DEG = 1.3          # the ribcage's pitch over a breath, either way
IDLE_LOOK_DEG = 3.0           # the head's slow turn, either way
IDLE_TAP = 0.030              # the staff's lift before a tap, body heights
IDLE_TAPS = ((0.50, 0.16), (0.66, 0.13))     # (start, length) in shares of the loop
_idle_drop = {}               # clip -> hand height change that stands the staff on the floor


def turn_bone(bone, q3):
    """Turn a pose bone about its own head by a world-space rotation."""
    W = arm.matrix_world
    pb = pbs[bone]
    m = W @ pb.matrix
    h = m.translation.copy()
    pb.matrix = W.inverted() @ (Matrix.Translation(h) @ q3.to_4x4() @ Matrix.Translation(-h) @ m)
    bpy.context.view_layer.update()


def idle_breathe(u):
    b = math.sin(2.0 * math.pi * u)
    turn_bone("Spine02", Matrix.Rotation(math.radians(IDLE_CHEST_DEG * b), 3, 'X'))
    look = math.radians(IDLE_LOOK_DEG) * math.sin(2.0 * math.pi * (u + 0.2))
    turn_bone("Head", Matrix.Rotation(look, 3, 'Z')
              @ Matrix.Rotation(math.radians(-0.8 * IDLE_CHEST_DEG * b), 3, 'X'))


def idle_tap(u):
    """The staff's lift at loop share u, body heights: an eased rise, then a quicker drop."""
    for t0, n in IDLE_TAPS:
        x = (u - t0) / n
        if 0.0 < x < 1.0:
            k = x / 0.62 if x < 0.62 else (1.0 - x) / 0.38
            return IDLE_TAP * (k * k * (3.0 - 2.0 * k) if x < 0.62 else 1.0 - (1.0 - k) ** 2)
    return 0.0


def raise_hand(side, dz):
    """Two-bone IK: the wrist moves straight up by dz, the elbow stays in its own plane."""
    W = arm.matrix_world
    sh, el, wr = [(W @ pbs[side + b].head).copy() for b in ("Arm", "ForeArm", "Hand")]
    a, b = (el - sh).length, (wr - el).length
    to = wr + Vector((0.0, 0.0, dz)) - sh
    d = min(max(to.length, abs(a - b) * 1.01), (a + b) * 0.998)
    ax = to.normalized()
    pole = (el - sh) - ax * (el - sh).dot(ax)
    pole.normalize()
    along = (a * a - b * b + d * d) / (2.0 * d)
    el2 = sh + ax * along + pole * math.sqrt(max(0.0, a * a - along * along))
    turn_bone(side + "Arm", (el - sh).rotation_difference(el2 - sh).to_matrix())
    e, w = [(W @ pbs[side + b].head).copy() for b in ("ForeArm", "Hand")]
    turn_bone(side + "ForeArm", (w - e).rotation_difference(sh + ax * d - e).to_matrix())


# ----------------------------------------------------------------- sample
pos_rows, nrm_rows, meta = [], [], {}
row = 0
for name, act, f0, f1, loop, src in clips:
    assign(act)
    _stowed = "stow" in clip_mods.get(name, ()) and bool(STOW)
    if _stowed:
        stow_prepare()
        stow_apply(True)
    span = f1 - f0
    n = max(2, min(clip_samples.get(name, args.samples), int(round(span)) + (0 if loop else 1)))
    idle = name in clip_idle
    # A loop samples [f0, f1) - its last frame IS its first; a one-shot [f0, f1].
    ts = [f0 + span * i / (n if loop else n - 1) for i in range(n)]
    hips_xy = []
    frames = []
    def _sample(tt, abd=None, lean=None):
        if idle:
            scene.frame_set(int(round(f0)))
            idle_breathe((tt - f0) / span)
        else:
            scene.frame_set(int(math.floor(tt)), subframe=tt - math.floor(tt))
        if "kneel" in clip_mods.get(name, ()):
            # Legs and hips from the KNEEL pose over the clip's upper body, then
            # the bow: Spine02 pitched forward about the character's left axis
            # (+X) by up to BOW_DEG, full while the hands are below the
            # shoulders, none once they are a quarter-height above.
            apply_pose({k: v for k, v in pose(**KNEEL).items()
                        if k == "_hips" or "Leg" in k or "Foot" in k}, reset=False)
            W = arm.matrix_world
            hz = max((W @ pbs["LeftHand"].head).z, (W @ pbs["RightHand"].head).z)
            sz = (W @ pbs["LeftArm"].head).z
            up = min(1.0, max(0.0, (hz - sz) / (0.25 * HEIGHT)))
            ang = math.radians(BOW_DEG) * (1.0 - up)
            if ang > 1e-4:
                sp = pbs["Spine02"]
                m = sp.matrix.copy()
                head = m.translation.copy()
                sp.matrix = Matrix.Translation(head) @ Matrix.Rotation(ang, 4, 'X') \
                    @ Matrix.Translation(-head) @ m
            bpy.context.view_layer.update()
        if UPRIGHT and UPRIGHT.get("abduct") and "upright" in clip_mods.get(name, ()) \
                and "armsout" not in clip_mods.get(name, ()):
            # HOLD THE STAFF OUT: the staff arm swings out from the torso about the
            # model's front axis (Y), through the shoulder, by abduct.deg. The
            # upright turn keeps the staff vertical whatever the arm does, so
            # without this its head rides against her chest in the walk and run.
            AB = UPRIGHT["abduct"]
            W = arm.matrix_world
            sb = pbs[AB["bone"]]
            hb2 = pbs[UPRIGHT["upright_bone"]]
            sh_w = (W @ sb.head).copy()
            off = (W @ hb2.head) - sh_w
            outward = 1.0 if (sh_w.x - (W @ pbs["Hips"].head).x) >= 0 else -1.0   # her shoulder's side, not the hand's (a hand can cross the midline)
            th = math.radians(float(AB["deg"] if abd is None else abd))
            # a fixed sense (positive angle about +Y swings a hanging arm toward -X).
            # Tried and dropped: reversing it for a hand above the shoulder (blended
            # through shoulder height) so an overhead arm swings out too - no clearer
            # of her head in cast or pray, and the run came out worse.
            th = -outward * abs(th)
            m0 = W @ sb.matrix
            sb.matrix = W.inverted() @ (Matrix.Translation(sh_w) @ Matrix.Rotation(th, 4, 'Y')
                                        @ Matrix.Translation(-sh_w) @ m0)
            bpy.context.view_layer.update()
        if idle and UPRIGHT:
            raise_hand("Right", _idle_drop.get(name, 0.0) + idle_tap((tt - f0) / span) * HEIGHT)
        if UPRIGHT and UPRIGHT.get("grip"):
            # THE FIST (shaman_grip.py): the finger bones, which the retargeted clips
            # leave at rest, curl about the staff's axis as the hand carries it this
            # sample - in every clip, before any upright turn of the wrist.
            GR = UPRIGHT["grip"]
            W = arm.matrix_world
            hb = pbs[UPRIGHT["upright_bone"]]
            grot = (W @ hb.matrix).to_3x3().normalized() @ (W @ arm.data.bones[hb.name].matrix_local).to_3x3().normalized().inverted()
            SG.curl(arm, pbs, grot @ Vector(GR["axis"]), GR["sign"], SG.joint_spec(GR["side"], GR["curl"]))
        if "upright" in clip_mods.get(name, ()):
            # The wrist turn that stands the held prop up: its rest axis carried
            # by the hand's rest->pose rotation, then the smallest rotation from
            # there to world up, about the hand bone's head.
            W = arm.matrix_world
            ub = pbs[UPRIGHT["upright_bone"]]
            mw = W @ ub.matrix
            mr = W @ arm.data.bones[ub.name].matrix_local
            rot = mw.to_3x3().normalized() @ mr.to_3x3().normalized().inverted()
            now = (rot @ Vector(UPRIGHT["upright_axis"])).normalized()
            q = now.rotation_difference(Vector((0.0, 0.0, 1.0)))
            if "upright_normal" in UPRIGHT:
                # Also spin it about the vertical so the prop's face (the
                # staff glyph's gem side) looks along the MODEL's front (-Y
                # here, +Z in the game): the way the sim heads her. Not her
                # hips: Meshy's Idle stands with them turned ~45 degrees.
                want = Vector((0.0, -1.0, 0.0))
                have = q.to_matrix() @ (rot @ Vector(UPRIGHT["upright_normal"]))
                want.z = 0.0
                have.z = 0.0
                if want.length > 1e-4 and have.length > 1e-4:
                    yaw = math.atan2(want.y, want.x) - math.atan2(have.y, have.x)
                    q = Matrix.Rotation(yaw, 3, 'Z').to_quaternion() @ q
            if lean and lean[0] > 1e-6:
                # LEAN THE STAFF: after standing it up, tip its head toward the
                # horizontal direction lean[1] (a unit vector in XY, model axes)
                # by lean[0] degrees about the grip, so its foot swings the
                # other way - clear of the head the vertical staff passes beside
                # when her hand is at her chin (run) or overhead (cast, pray).
                lx, ly = lean[1]
                q = Matrix.Rotation(math.radians(lean[0]), 3, Vector((-ly, lx, 0.0))).to_quaternion() @ q
            if os.environ.get("VAT_UPRIGHT_DEBUG"):
                print("UPRIGHT", name, round(tt, 2), tuple(round(c, 3) for c in now), round(math.degrees(q.angle), 1))
            hw = mw.translation.copy()
            ub.matrix = W.inverted() @ (Matrix.Translation(hw) @ q.to_matrix().to_4x4()
                                        @ Matrix.Translation(-hw) @ mw)
            bpy.context.view_layer.update()
        dg = bpy.context.evaluated_depsgraph_get()
        eo = mesh.evaluated_get(dg)
        em = eo.to_mesh()
        if len(em.vertices) != NV:
            raise SystemExit("topology changed under the armature (%d != %d)" % (len(em.vertices), NV))
        co = np.empty(NV * 3, dtype=np.float64)
        em.vertices.foreach_get("co", co)
        nr = np.empty(NV * 3, dtype=np.float64)
        em.vertices.foreach_get("normal", nr)
        eo.to_mesh_clear()
        co = co.reshape(-1, 3)
        co = (np.c_[co, np.ones(NV)] @ np.array(eo.matrix_world).T)[:, :3]
        return (co, nr.reshape(-1, 3)), np.array(tuple(arm.matrix_world @ pbs["Hips"].head))[:2]

    _ang = [None] * len(ts)
    if UPRIGHT and UPRIGHT.get("abduct") and UPRIGHT["abduct"].get("clear_cm") \
            and "upright" in clip_mods.get(name, ()) and "armsout" not in clip_mods.get(name, ()):
        _ang = adaptive_abduct(ts, _sample)
        if idle:
            _ang = [max(_ang)] * len(ts)      # one still pose: the arm must not swing under the tap
    _lean = [None] * len(ts)
    if UPRIGHT and UPRIGHT.get("lean") and UPRIGHT["abduct"].get("clear_cm") \
            and name in UPRIGHT["lean"].get("clips", []) and "upright" in clip_mods.get(name, ()) \
            and "armsout" not in clip_mods.get(name, ()):
        _lean = adaptive_lean(ts, _sample, _ang)
    if idle and UPRIGHT:
        # stand the staff's foot on the floor her feet are on, as far as her arm reaches
        staff_masks()
        for _ in range(3):
            (co, _n), _h = _sample(ts[0], _ang[0], _lean[0])
            gap = float(co[_staff_mask, 2].min() - co[_body_mask, 2].min())
            _idle_drop[name] = _idle_drop.get(name, 0.0) - gap
        (co, _n), _h = _sample(ts[0], _ang[0], _lean[0])
        print("VAT_IDLE %s: hand moved %.1f cm to stand the staff, %.1f cm left" % (
            name, _idle_drop[name] * 170.0 / HEIGHT,
            float(co[_staff_mask, 2].min() - co[_body_mask, 2].min()) * 170.0 / HEIGHT))
    for _k, tt in enumerate(ts):
        _fr, _hp = _sample(tt, _ang[_k], _lean[_k])
        frames.append(_fr)
        hips_xy.append(_hp)
    if _stowed:
        stow_apply(False)
    if os.environ.get("VAT_STAFF_CHECK") and "upright" in clip_mods.get(name, ()):
        staff_check(name, frames)
    if "feet" in clip_mods.get(name, ()):
        _fg = {g.index for g in mesh.vertex_groups if g.name.endswith(("Foot", "ToeBase", "Toe_End"))}
        _fw = np.zeros(NV)
        for _v in mesh.data.vertices:
            _fw[_v.index] = sum(g.weight for g in _v.groups if g.group in _fg)
        _fi = np.nonzero(_fw > 0.5)[0]
        lift = min(float(co[_fi, 2].min()) for co, nr in frames) - float(rest[_fi, 2].min())
        for co, nr in frames:
            co[:, 2] -= lift
        print("VAT_GROUND %s by feet (%d vertices) lifted by %.3f heights" % (name, len(_fi), lift / HEIGHT))
    if name in clip_hop and "feet" in clip_mods.get(name, ()):
        _fl = np.array([float(co[_fi, 2].min()) for co, nr in frames]) - float(rest[_fi, 2].min())
        _fl /= HEIGHT                        # foot lift, body heights, per sample
        _pk = int(np.argmax(_fl))
        # the hop spans the rise out of the crouch to the landing: back from the peak while the
        # foot lift keeps falling (to the crouch's low), forward likewise (to the landing's)
        _a = _pk
        while _a > 0 and _fl[_a - 1] <= _fl[_a]:
            _a -= 1
        _b = _pk
        while _b < len(_fl) - 1 and _fl[_b + 1] <= _fl[_b]:
            _b += 1
        _k0, _k1 = _a, _b
        _ex = np.zeros(len(_fl))
        for _k in range(max(0, _a), min(len(_fl) - 1, _b) + 1):
            _t = (_k - _a) / float(_b - _a)
            _ex[_k] = max(0.0, clip_hop[name] * 4.0 * _t * (1.0 - _t) - _fl[_k])
        for _k, (co, nr) in enumerate(frames):
            co[:, 2] += _ex[_k] * HEIGHT
        print("VAT_HOP %s airborne samples %d..%d (of %d), peak sample %d, foot lift before %s after %s (body heights, from sample %d)" % (
            name, _k0, _k1, len(_fl), _pk,
            " ".join("%.3f" % v for v in _fl[_a:_b + 1]), " ".join("%.3f" % (_fl[_k] + _ex[_k]) for _k in range(max(0, _a), min(len(_fl) - 1, _b) + 1)), max(0, _a)))
    if "ground" in clip_mods.get(name, ()):
        lift = min(float(co[stands, 2].min()) for co, nr in frames) - zmin
        for co, nr in frames:
            co[:, 2] -= lift
        print("VAT_GROUND %s lifted by %.3f heights" % (name, lift / HEIGHT))
    if "knees" in clip_mods.get(name, ()):
        _kg = {g.index for g in mesh.vertex_groups
               if g.name.endswith(("LeftLeg", "RightLeg", "Foot", "ToeBase", "Toe_End"))}
        _ki = np.array([sum(g.weight for g in v.groups if g.group in _kg) > 0.5 for v in mesh.data.vertices])
        lift = min(float(co[_ki, 2].min()) for co, nr in frames) - zmin
        for co, nr in frames:
            co[:, 2] -= lift
        print("VAT_GROUND %s by knees (%d vertices) lifted by %.3f heights" % (name, _ki.sum(), lift / HEIGHT))
    if "floor" in clip_mods.get(name, ()):
        # every sample's own lowest vertex goes to the rest pose's floor, except the AIR a thrown body
        # has: how far a sample's lowest vertex rises above the clip's FIRST sample (a standing man
        # on the floor), past FLOOR_AIR_MARGIN, up to FLOOR_CAP body heights. A fall that keeps its
        # feet down, and a body lying lower than it stood, have none.
        _lifts = []
        _m0 = float(frames[0][0][:, 2].min())
        for co, nr in frames:
            _m = float(co[:, 2].min())
            _air = min(max(_m - _m0 - FLOOR_AIR_MARGIN * HEIGHT, 0.0), FLOOR_CAP * HEIGHT)
            lf = _m - zmin - _air
            co[:, 2] -= lf
            _lifts.append(_air / HEIGHT)
        print("VAT_FLOOR %s air per sample (heights) %s" % (name, " ".join("%.2f" % v for v in _lifts)))
    # Root motion out: the Hips' horizontal travel as a straight line from the
    # first sample to where a loop would arrive (the next cycle's first).
    h0 = hips_xy[0]
    h_end = hips_xy[-1] + (hips_xy[-1] - hips_xy[-2]) if loop else hips_xy[-1]
    travel = h_end - h0
    for i, (co, nr) in enumerate(frames):
        k = i / (len(frames) if loop else max(1, len(frames) - 1))
        if "inplace" in clip_mods.get(name, ()):
            co[:, 0] -= hips_xy[i][0] - h0[0]
            co[:, 1] -= hips_xy[i][1] - h0[1]
        else:
            co[:, 0] -= (h0[0] - CX) * 0.0 + travel[0] * k
            co[:, 1] -= travel[1] * k
        # And centre the clip on the hips' own start, so a clip whose rest
        # stance sits off the origin does not slide the figure off its feet.
        co[:, 0] -= (h0[0] - rest_hips.x)
        co[:, 1] -= (h0[1] - rest_hips.y)
        pos_rows.append(to_godot(co))
        nn = dir_godot(nr)
        nn /= np.maximum(1e-9, np.linalg.norm(nn, axis=1, keepdims=True))
        nrm_rows.append(nn)
    meta[name] = {"row": row, "frames": len(frames), "loop": loop, "src": src,
                  "fps": 24.0 * len(frames) / max(1e-6, span),
                  "travel": round(float(np.linalg.norm(travel)) / HEIGHT, 4)}
    print("VAT_CLIP %-6s rows %d..%d loop=%s src=%s travel=%.3f" % (
        name, row, row + len(frames) - 1, loop, src, float(np.linalg.norm(travel)) / HEIGHT))
    row += len(frames)

H = row
P_all = np.stack(pos_rows)        # H x NV x 3 (per Blender vertex)

# ------------------------------------------------------------- hand-web audit
# The Meshy models stand with their hands against their hips. Skin weight left on the wrong
# side of that gap (a thigh vertex that is partly forearm, a fingertip that is partly thigh)
# drags a web of triangles between hand and hip when an arm leaves the body. Count them per
# clip row: stretched past WEB_RATIO x the rest edge, with one vertex mostly forearm/hand and
# another mostly hips/leg/spine. A clean unit scores ~0 everywhere (fix_unit_hand_weights.py).
def _web_audit():
    WEB_RATIO, WEB_MIN, WEB_W = 2.5, 0.004 * HEIGHT, 0.5
    chain = {}
    for b in arm.data.bones:
        c, k = [], b
        while k:
            c.append(k.name); k = k.parent
        chain[b.name] = c
    def cat(n):
        ch = chain.get(n, [])
        if any(x.endswith("Hand") for x in ch): return "dist"
        if any(x.endswith("ForeArm") for x in ch): return "dist"
        if any(x.endswith("UpLeg") for x in ch): return "low"
        if ch and ch[0].endswith("Hips"): return "low"
        if any(x.endswith("Hips") for x in ch) and not any("Spine" in x for x in ch): return "low"
        return "other"
    gcat = {g.index: cat(g.name) for g in mesh.vertex_groups}
    wd, wl = np.zeros(NV), np.zeros(NV)
    for v in me0.vertices:
        for g in v.groups:
            c = gcat.get(g.group)
            if c == "dist": wd[v.index] += g.weight
            elif c == "low": wl[v.index] += g.weight
    tri = np.array([t.vertices[:] for t in me0.loop_triangles])
    rest0 = P_all[0]
    e = [(tri[:, i], tri[:, (i + 1) % 3]) for i in range(3)]
    rl = np.stack([np.linalg.norm(rest0[p] - rest0[q], axis=1) for p, q in e], 1)
    # what the stretched triangles ARE: dominant-bone class of each vertex, per triangle's set
    def fine(n):
        ch = chain.get(n, [])
        side = "L" if any("Left" in x for x in ch) else "R" if any("Right" in x for x in ch) else ""
        c = cat(n)
        if c == "dist": return ("hand" if any(x.endswith("Hand") for x in ch) else "fore") + side
        if c == "low": return "leg" + side if any(x.endswith("UpLeg") for x in ch) else "hips"
        if ch and ch[0].endswith("Arm") or any(x.endswith("Shoulder") for x in ch): return "arm" + side
        if any("Spine" in x for x in ch): return "spine"
        if any(x.endswith(("Neck", "Head")) for x in ch): return "head"
        return "other"
    gfine = {g.index: fine(g.name) for g in mesh.vertex_groups}
    dom = []
    for v in me0.vertices:
        d = {}
        for g in v.groups:
            k = gfine.get(g.group, "other"); d[k] = d.get(k, 0.0) + g.weight
        dom.append(max(d, key=d.get) if d else "none")
    dom = np.array(dom)
    # a web = stretched triangle joining a forearm/hand vertex to one that is mostly body:
    # hips, a leg, the spine, the head, or an unclassified (cloth / prop) bone
    dist_v = np.isin(dom, ["handL", "handR", "foreL", "foreR"])
    body_v = np.isin(dom, ["hips", "legL", "legR", "spine", "head", "other"])
    mixed = int(((wd >= 0.15) & ((wl >= 0.15))).sum())
    cand = dist_v[tri].any(1) & body_v[tri].any(1)
    pairs = {}
    out = {}
    for nm, m in meta.items():
        worst, wr = 0, 0
        for r in range(m["row"], m["row"] + m["frames"]):
            L = np.stack([np.linalg.norm(P_all[r][p] - P_all[r][q], axis=1) for p, q in e], 1)
            bad = int((((L > WEB_RATIO * np.maximum(rl, 1e-9)) & (rl > WEB_MIN)).any(1) & cand).sum())
            if bad > worst: worst, wr = bad, r - m["row"]
            any_bad = ((L > WEB_RATIO * np.maximum(rl, 1e-9)) & (rl > WEB_MIN)).any(1)
            for t in np.nonzero(any_bad)[0]:
                k = "+".join(sorted(set(dom[tri[t]])))
                pairs[k] = pairs.get(k, 0) + 1
        out[nm] = [worst, wr]
    tot = max(v[0] for v in out.values())
    print("VAT_WEB %s max=%d mixed_verts=%d cand_tris=%d  %s" % (args.unit, tot, mixed, int(cand.sum()),
          " ".join("%s=%d@%d" % (k, v[0], v[1]) for k, v in sorted(out.items(), key=lambda kv: -kv[1][0])[:10])))
    if os.environ.get("VAT_WEB_DEBUG"):
        seen = set()
        for nm, m in meta.items():
            for r in range(m["row"], m["row"] + m["frames"]):
                L = np.stack([np.linalg.norm(P_all[r][p] - P_all[r][q], axis=1) for p, q in e], 1)
                for t in np.nonzero(((L > WEB_RATIO * np.maximum(rl, 1e-9)) & (rl > WEB_MIN)).any(1) & cand)[0]:
                    if t not in seen and len(seen) < 24:
                        seen.add(t)
                        print("VAT_WEBTRI", nm, r - m["row"], int(t), [int(v) for v in tri[t]], [dom[v] for v in tri[t]],
                              [tuple(round(float(c), 3) for c in rest0[v]) for v in tri[t]])
    print("VAT_WEBPAIRS %s %s" % (args.unit, " ".join("%s=%d" % kv for kv in sorted(pairs.items(), key=lambda kv: -kv[1])[:14])))
    if args.web_audit:
        json.dump({"unit": args.unit, "max": tot, "mixed_vertices": mixed, "candidate_triangles": int(cand.sum()),
                   "clips": out}, open(args.web_audit, "w"), indent=1)

_web_audit()
N_all = np.stack(nrm_rows)
# ONE VAT COLUMN PER POINT, not per glTF vertex: the importer splits a vertex
# at every UV seam, so ~4x as many vertices share a rest position (and so a
# skin). Columns merge them - the texture shrinks by that factor and the seam's
# two sides get ONE averaged normal, so the shading has no seam either.
_keys = np.round(rest, 5)
if STOW:
    # a cut-out prop's vertices are never merged with the body's (they separate in a +stow clip)
    _isl = np.zeros(NV)
    for _k, _lab in enumerate(("shield", "sword")):
        if me0.attributes.get("stow_" + _lab):
            _isl[_island(_lab)] = _k + 1
    _keys = np.c_[_keys, _isl]
_, col_of, inv_count = np.unique(_keys, axis=0, return_inverse=True, return_counts=True)
col_of = col_of.ravel()
W = int(col_of.max()) + 1
first = np.full(W, -1)
for v in range(NV - 1, -1, -1):
    first[col_of[v]] = v
P = P_all[:, first, :]
N = np.zeros((H, W, 3))
for v in range(NV):
    N[:, col_of[v], :] += N_all[:, v, :]
N /= np.maximum(1e-9, np.linalg.norm(N, axis=2, keepdims=True))
print("VAT_COLUMNS %d points for %d vertices" % (W, NV))
pos_tex = np.zeros((H, W, 4), dtype=np.float16)
pos_tex[:, :, :3] = P.astype(np.float16)
pos_tex[:, :, 3] = 1.0
nrm_tex = np.zeros((H, W, 4), dtype=np.uint8)
nrm_tex[:, :, :3] = np.clip(np.round((N * 0.5 + 0.5) * 255.0), 0, 255).astype(np.uint8)
nrm_tex[:, :, 3] = 255
with open(os.path.join(args.out, args.unit + "_vat.bin"), "wb") as fh:
    fh.write(pos_tex.tobytes())
    fh.write(nrm_tex.tobytes())

# ----------------------------------------------------------------- static mesh
uvl = me0.uv_layers.active.data
keymap, out_vid, out_uv = {}, [], []
idx = []
for tri in me0.loop_triangles:
    ids = []
    for li in tri.loops:
        v = me0.loops[li].vertex_index
        uv = uvl[li].uv
        k = (v, round(uv[0], 5), round(uv[1], 5))
        j = keymap.get(k)
        if j is None:
            j = len(out_vid)
            keymap[k] = j
            out_vid.append(int(col_of[v]))
            out_uv.append((uv[0], 1.0 - uv[1]))
        ids.append(j)
    # Godot's front face is CLOCKWISE; Blender's counter-clockwise, and the
    # axis change is a proper rotation, so reverse each triangle.
    idx.extend([ids[0], ids[2], ids[1]])
rest_g = to_godot(rest)
vpos = rest_g[first[np.array(out_vid)]].astype(np.float32)
with open(os.path.join(args.out, args.unit + "_mesh.bin"), "wb") as fh:
    fh.write(np.array([len(out_vid), len(idx)], dtype=np.uint32).tobytes())
    fh.write(vpos.tobytes())
    fh.write(np.array(out_uv, dtype=np.float32).tobytes())
    fh.write(np.array(out_vid, dtype=np.float32).tobytes())
    fh.write(np.array(idx, dtype=np.uint32).tobytes())

tribes = []
try:
    tribes = json.load(open(HUT_JSON))["tribes"]
except Exception as e:
    print("VAT_WARN no hut tribe colours:", e)
bmin = P.reshape(-1, 3).min(0)
bmax = P.reshape(-1, 3).max(0)
info = {
    "unit": args.unit, "rig": os.path.basename(args.rig), "vat_width": W, "rig_vertices": NV, "vat_height": H,
    "mesh_vertices": len(out_vid), "triangles": len(idx) // 3, "source_triangles": src_tris,
    "height_m": round(HEIGHT, 4), "clips": meta,
    "bounds": [[round(float(x), 4) for x in bmin], [round(float(x), 4) for x in bmax]],
    "mask_lo": MASK_LO, "mask_hi": MASK_HI,
    "panel_luma_lo": round(luma_lo, 4), "panel_luma_hi": round(luma_hi, 4),
    "tribes": tribes,
    "files": {"mesh": args.unit + "_mesh.bin", "vat": args.unit + "_vat.bin",
              "albedo": args.unit + "_albedo.png"},
}
json.dump(info, open(os.path.join(args.out, args.unit + ".json"), "w"), indent=1)
print("VAT_DONE %s W=%d H=%d mesh_verts=%d tris=%d" % (args.unit, W, H, len(out_vid), len(idx) // 3))

# ----------------------------------------------------------------- preview
if args.preview:
    # A contact sheet straight from the BAKED rows (not the rig), so it shows
    # what the game will draw: each clip's samples left to right, side view.
    import struct
    try:
        from PIL import Image, ImageDraw
    except ImportError:
        Image = None
    cols = max(m["frames"] for m in meta.values())
    S = args.preview_size
    tris = np.array(idx).reshape(-1, 3)
    vid = np.array(out_vid)
    sheet = np.full((S * len(meta), S * cols, 3), 40, dtype=np.uint8)
    for r, (name, m) in enumerate(meta.items()):
        for c in range(m["frames"]):
            p = P[m["row"] + c][vid]           # mesh verts, model frame
            nn = N[m["row"] + c][vid]
            # side view: screen x = model +z (his forward to the right), y = up
            sx = (p[:, 2] * 0.8 + 0.5) * S
            sy = (1.0 - (p[:, 1] * 0.85 + 0.07)) * S
            depth = p[:, 0]
            shade = np.clip(0.35 + 0.65 * np.maximum(0, nn @ np.array([0.3, 0.5, 0.8])), 0, 1)
            # Vertex splats, far to near (a preview, not a rasteriser).
            tile = np.full((S, S, 3), 40, dtype=np.uint8)
            order = np.argsort(-depth)
            xi = np.clip(sx[order].astype(int), 0, S - 2)
            yi = np.clip(sy[order].astype(int), 0, S - 2)
            v = (255 * shade[order]).astype(np.uint8)
            for dx in (0, 1):
                for dy in (0, 1):
                    tile[yi + dy, xi + dx] = v[:, None]
            sheet[r * S:(r + 1) * S, c * S:(c + 1) * S] = tile
    if Image is not None:
        im = Image.fromarray(sheet)
        dr = ImageDraw.Draw(im)
        for r, name in enumerate(meta):
            dr.text((2, r * S + 2), name, fill=(255, 220, 0))
        im.save(args.preview, quality=88)
    else:
        pi = bpy.data.images.new("vat_preview", sheet.shape[1], sheet.shape[0])
        rgba = np.ones((sheet.shape[0], sheet.shape[1], 4), np.float32)
        rgba[:, :, :3] = sheet[::-1] / 255.0
        pi.pixels = rgba.ravel()
        pi.filepath_raw = args.preview
        pi.file_format = 'PNG'
        pi.save()
    print("VAT_PREVIEW", args.preview)
