"""Retarget the new brave's animation clips onto a web-rigged (Mixamo-named) unit.

The brave is rigged through the Meshy API (24 bones: Hips, Spine02, Spine01,
Spine, neck, Head, head_end, Left/Right Shoulder/Arm/ForeArm/Hand,
UpLeg/Leg/Foot/ToeBase). The other units were rigged in the Meshy web app
(`mixamorig:` names, 34-70 bones). Both stand facing Blender -Y, left = +X, but
their rest poses differ (bone lengths, the arm drop, hips height), so a clip
cannot be copied as raw matrices. What this does, per clip and per sampled
frame:

  * BONE MAP (source -> target, the `mixamorig:` prefix stripped from the web
    names; arms, legs, feet and toes share names):

        Hips->Hips  Spine02->Spine  Spine01->Spine1  Spine->Spine2
        neck->Neck  Head->Head  head_end->HeadTop_End

    The spine/neck order is DERIVED from each rig's own parent chain (Head up
    to Hips) and asserted equal to the table, never trusted from it. Fingers,
    Toe_End, cloth bones and anything else unmapped keep their rest rotation
    (they ride on their parent).
  * ROTATION, relative to each rig's own rest pose, in armature space:
        D  = R_pose(src) * R_rest(src)^-1        the source bone's swing + twist
        Q  = the minimal rotation taking the target's rest bone axis onto the
             source's rest bone axis      (undoes the rigs' rest-pose difference)
        R_target = D * Q * R_rest(target)
    so every mapped target bone points the way the source bone does at every
    frame, with the twist the source added on top of the target's own rest
    twist. The pose-bone basis is then solved from the parent chain (no
    matrices are copied).
  * HIPS TRANSLATION: the source hips' displacement from its rest head, scaled
    by (target hips-to-ankle length) / (source hips-to-ankle length), added to
    the target hips' rest head.

Output: a GLB holding the target's mesh, skin and one action per source clip
(the originals' sample frames; the free walk/run are renamed Walk/Run). A report line per clip gives
the reach error (hands and feet against the source's, scaled by the leg ratio, in
target body heights) and the planted-foot slide, source vs target.

Our own art (CLAUDE.md rule 3 exemption), kept as a script so it is repeatable:

  /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \\
    --python tools/blender/retarget_unit_clips.py -- \\
    --src-rig  ascension/meshy/units_v1/api_brave/brave_rigged.glb \\
    --clips    ascension/meshy/units_v1/api_brave/brave_clips_a.glb \\
               ascension/meshy/units_v1/api_brave/brave_clips_b.glb \\
    --walk ascension/meshy/units_v1/api_brave/brave_walk.glb \\
    --run  ascension/meshy/units_v1/api_brave/brave_run.glb \\
    --target ascension/meshy/units_v1/animated/<unit>_fixed.glb --out <unit>_retargeted.glb

then tools/blender/fix_unit_hand_weights.py on the result (tools/blender/retarget_units.sh
runs both for the five units).

OTHER SOURCE RIGS. A source clip may come from any of three skeleton families, each
mapped to the same canonical (Mixamo, prefix stripped) names through its own table:

  * `api`    the Meshy API rig (Spine02 ... Head, Left/RightArm ...): --clips / --walk / --run;
  * `mixamo` a Mixamo FBX (`mixamorig:` names, a T-pose, each file its own armature):
             --mixamo FILE ... (the action is named `mx_<file stem>`);
  * `smpl`   a Meshy text-to-motion FBX (SMPL-H: Pelvis, L_Hip, Spine1..3, L_Collar ...):
             --smpl NAME=FILE ... (the action is named `sm_<NAME>`).

  * `soma`   a Meshy text-to-motion BVH ("swift" mode: Hips, Spine1..2, Chest, LeftLeg, LeftShin ...):
             --bvh NAME=FILE ... (the action is named `sm_<NAME>`, like the FBX ones).

and a TARGET may be `mixamo` (the web-rigged units) or `api` (the brave itself, so the
Mixamo/Meshy clips reach him too). Rotation is solved in WORLD space for the source (the
FBX armature object carries a 90 degree turn and a 0.01 scale, which a bone matrix in
armature space does not), and the swing-correction Q turns the target's LIMB axis (bone head
to its child's head) onto the source's rather than the bone's own Y: an SMPL FBX imports with
every bone Y pointing up the world, along no limb at all. A rig whose bone Y already lies
within 15 degrees of its limb keeps its Y, so every earlier retarget is unchanged.
"""
import bpy, sys, os, math, json, argparse
import numpy as np
from mathutils import Matrix, Vector, Quaternion

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
ap = argparse.ArgumentParser()
ap.add_argument("--src-rig", required=True)
ap.add_argument("--clips", nargs="*", default=[])
ap.add_argument("--walk", default="")
ap.add_argument("--run", default="")
ap.add_argument("--target", required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--report", default="")
ap.add_argument("--mixamo", nargs="*", default=[])
ap.add_argument("--smpl", nargs="*", default=[], help="NAME=FILE.fbx")
ap.add_argument("--bvh", nargs="*", default=[], help="NAME=FILE.bvh")
args = ap.parse_args(argv)

# CANONICAL bone names are the web rig's, the `mixamorig:` prefix stripped. Each skeleton
# family maps its own names onto them.
SIDES = ("Left", "Right")
LIMBS = ("Shoulder", "Arm", "ForeArm", "Hand", "UpLeg", "Leg", "Foot", "ToeBase")
SPINE_CANON = ["Hips", "Spine", "Spine1", "Spine2", "Neck", "Head"]
CANON = SPINE_CANON + ["HeadTop_End"] + [sd + b for sd in SIDES for b in LIMBS]
# API rig name -> canonical (the table in the docstring)
API_TO_CANON = {"Hips": "Hips", "Spine02": "Spine", "Spine01": "Spine1", "Spine": "Spine2",
                "neck": "Neck", "Head": "Head", "head_end": "HeadTop_End"}
for _sd in SIDES:
    for _b in LIMBS:
        API_TO_CANON[_sd + _b] = _sd + _b
# SMPL-H (the Meshy text-to-motion skeleton) name -> canonical
SMPL_TO_CANON = {"Pelvis": "Hips", "Spine1": "Spine", "Spine2": "Spine1", "Spine3": "Spine2",
                 "Neck": "Neck", "Head": "Head"}
for _sd, _p in (("Left", "L_"), ("Right", "R_")):
    for _a, _b in (("Collar", "Shoulder"), ("Shoulder", "Arm"), ("Elbow", "ForeArm"), ("Wrist", "Hand"),
                   ("Hip", "UpLeg"), ("Knee", "Leg"), ("Ankle", "Foot"), ("Foot", "ToeBase")):
        SMPL_TO_CANON[_p + _a] = _sd + _b
# the BVH skeleton of Meshy's "swift" text-to-motion -> canonical
SOMA_TO_CANON = {"Hips": "Hips", "Spine1": "Spine", "Spine2": "Spine1", "Chest": "Spine2",
                 "Neck1": "Neck", "Head": "Head", "HeadEnd": "HeadTop_End"}
for _sd in SIDES:
    for _a, _b in (("Shoulder", "Shoulder"), ("Arm", "Arm"), ("ForeArm", "ForeArm"), ("Hand", "Hand"),
                   ("Leg", "UpLeg"), ("Shin", "Leg"), ("Foot", "Foot"), ("ToeBase", "ToeBase")):
        SOMA_TO_CANON[_sd + _a] = _sd + _b
# the canonical bone a limb axis points at (head of the child bone)
CHILD = {"Hips": "Spine", "Spine": "Spine1", "Spine1": "Spine2", "Spine2": "Neck", "Neck": "Head",
         "Head": "HeadTop_End"}
for _sd in SIDES:
    CHILD.update({_sd + "Shoulder": _sd + "Arm", _sd + "Arm": _sd + "ForeArm", _sd + "ForeArm": _sd + "Hand",
                  _sd + "UpLeg": _sd + "Leg", _sd + "Leg": _sd + "Foot", _sd + "Foot": _sd + "ToeBase"})
# a hand's child, where the rig has finger bones: (family -> this rig's bone name by side)
HAND_FINGER = {"mixamo": {"Left": "mixamorig:LeftHandMiddle1", "Right": "mixamorig:RightHandMiddle1"},
               "smpl": {"Left": "L_Middle1", "Right": "R_Middle1"},
               "soma": {"Left": "LeftHandMiddle1", "Right": "RightHandMiddle1"}}

scene = bpy.context.scene
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.fps = 24


def assign(arm, action):
    ad = arm.animation_data or arm.animation_data_create()
    ad.action = action
    if hasattr(ad, "action_slot") and action is not None and len(action.slots) > 0:
        ad.action_slot = action.slots[0]


def rig_kind(arm):
    n = arm.data.bones
    if "mixamorig:Hips" in n:
        return "mixamo"
    if "Spine02" in n:
        return "api"
    if "Pelvis" in n and "L_Hip" in n:
        return "smpl"
    if "Chest" in n and "LeftShin" in n:
        return "soma"
    raise SystemExit("unknown skeleton family: %s" % list(n.keys())[:8])


def canon_names(arm, kind):
    """canonical name -> this rig's bone name, for the bones the rig has."""
    out = {}
    if kind == "mixamo":
        for c in CANON:
            if "mixamorig:" + c in arm.data.bones:
                out[c] = "mixamorig:" + c
    else:
        table = {"api": API_TO_CANON, "smpl": SMPL_TO_CANON, "soma": SOMA_TO_CANON}[kind]
        for nm, c in table.items():
            if nm in arm.data.bones:
                out[c] = nm
    return out


def chain_up(arm, name):
    out, b = [], arm.data.bones.get(name)
    while b:
        out.append(b.name)
        b = b.parent
    return out[::-1]


def rot3(m):
    return m.to_3x3().normalized()


class Rig:
    """One skeleton family member (a source file's armature, or the target): its
    canonical name table and its rest data in the frame the solve works in - WORLD
    space for a source, armature space for the target (whose object turn is identity)."""

    def __init__(self, arm, is_target=False):
        self.arm = arm
        self.kind = rig_kind(arm)
        self.name = canon_names(arm, self.kind)
        self.W = Matrix.Identity(4) if is_target else arm.matrix_world.copy()
        if is_target:
            d = rot3(arm.matrix_world) - Matrix.Identity(3)
            assert max(abs(d[i][j]) for i in range(3) for j in range(3)) < 1e-4, "target armature object is turned"
        # the spine order from the rig's own parent chain, never trusted from the table
        inv = dict((v, k) for k, v in self.name.items())
        chain = [inv[n] for n in chain_up(arm, self.name["Head"]) if n in inv and inv[n] in SPINE_CANON]
        assert chain == SPINE_CANON, "%s spine order differs from the table: %s" % (self.kind, chain)
        self.L = {b.name: self.W @ b.matrix_local for b in arm.data.bones}
        self.bad_axes = 0

    def axis(self, c):
        """The limb direction of canonical bone c in the solve frame: the bone's own Y where
        it lies within 15 degrees of the limb (every Meshy rig), else the direction to the
        child's head (an SMPL FBX imports every bone Y up the world)."""
        b = self.arm.data.bones[self.name[c]]
        y = rot3(self.L[b.name]).col[1].to_3d().normalized()
        chn = None
        if c.endswith("Hand") and self.kind in HAND_FINGER:
            chn = HAND_FINGER[self.kind][c[:-4]]
        elif CHILD.get(c) is not None:
            chn = self.name.get(CHILD[c])
        if chn is not None and chn not in self.arm.data.bones:
            chn = None
        if chn is not None:
            d = (self.L[chn].translation - self.L[b.name].translation).normalized()
        elif b.parent is not None and self.kind == "smpl":
            d = (self.L[b.name].translation - self.L[b.parent.name].translation).normalized()
        else:
            return y
        if y.angle(d) < math.radians(15.0):
            return y
        self.bad_axes += 1
        return d


# ----------------------------------------------------------------- source rigs + their actions
bpy.ops.import_scene.gltf(filepath=args.src_rig)
api_arm = next(o for o in bpy.data.objects if o.type == 'ARMATURE')
for o in list(bpy.data.objects):
    if o.type != 'ARMATURE':
        bpy.data.objects.remove(o, do_unlink=True)
for a in list(bpy.data.actions):
    bpy.data.actions.remove(a)
src_rigs = {"api": Rig(api_arm)}

src_actions = {}   # output name -> (action, f0, f1, source Rig)


def harvest(path, rename=None):
    before_obj = set(bpy.data.objects)
    before_act = set(bpy.data.actions)
    bpy.ops.import_scene.gltf(filepath=path)
    new = [a for a in bpy.data.actions if a not in before_act]
    for a in new:
        a.use_fake_user = True
    for o in set(bpy.data.objects) - before_obj:
        bpy.data.objects.remove(o, do_unlink=True)
    for a in new:
        nm = rename if rename else a.name
        a.name = "SRC_" + nm
        src_actions[nm] = (a, a.frame_range[0], a.frame_range[1], src_rigs["api"])


def harvest_fbx(path, out_name):
    """An FBX or BVH with its OWN armature (Mixamo: a T-pose per file; Meshy motion: SMPL-H, or
    the BVH skeleton, whose importer turns Y up / +Z ahead into the scene's Z up / -Y ahead)."""
    before_obj = set(bpy.data.objects)
    before_act = set(bpy.data.actions)
    if path.lower().endswith(".bvh"):
        bpy.ops.import_anim.bvh(filepath=path, global_scale=0.01, use_fps_scale=False,
                                update_scene_fps=False, update_scene_duration=False)
    else:
        bpy.ops.import_scene.fbx(filepath=path)
    new_objs = set(bpy.data.objects) - before_obj
    arm = next(o for o in new_objs if o.type == 'ARMATURE')
    for o in new_objs:
        if o is not arm:
            bpy.data.objects.remove(o, do_unlink=True)
    acts = [a for a in bpy.data.actions if a not in before_act]
    act = max(acts, key=lambda a: a.frame_range[1] - a.frame_range[0])
    for a in acts:
        if a is not act:
            bpy.data.actions.remove(a)
    act.use_fake_user = True
    act.name = "SRC_" + out_name
    rig = Rig(arm)
    src_rigs[out_name] = rig
    arm.hide_set(True)
    src_actions[out_name] = (act, act.frame_range[0], act.frame_range[1], rig)


for p in args.clips:
    harvest(p)
if args.walk:
    harvest(args.walk, "Walk")
if args.run:
    harvest(args.run, "Run")
for p in args.mixamo:
    harvest_fbx(p, "mx_" + os.path.splitext(os.path.basename(p))[0])
for spec in args.smpl + args.bvh:
    nm, p = spec.split("=", 1)
    harvest_fbx(p, "sm_" + nm)
print("RETARGET sources:", {k: (round(v[1], 2), round(v[2], 2)) for k, v in src_actions.items()})

# ----------------------------------------------------------------- target rig
before = set(bpy.data.objects)
bpy.ops.import_scene.gltf(filepath=args.target)
new_objs = set(bpy.data.objects) - before
tgt = [o for o in new_objs if o.type == 'ARMATURE'][0]
meshes = [o for o in new_objs if o.type == 'MESH']
main_mesh = max(meshes, key=lambda m: len(m.data.vertices))
for m in meshes:
    if m != main_mesh:
        bpy.data.objects.remove(m, do_unlink=True)
for a in list(bpy.data.actions):
    if not a.name.startswith("SRC_"):
        bpy.data.actions.remove(a)
tgt.animation_data_clear()
trig = Rig(tgt, is_target=True)
print("RETARGET target family %s, %d canonical bones" % (trig.kind, len(trig.name)))

for q in src_rigs.values():
    for c in CANON:
        if (c in q.name) != (c in trig.name):
            print("RETARGET unmapped (missing on one rig): %s (%s -> %s)" % (c, q.kind, trig.kind))

Lt = trig.L
Lt_rot = {b.name: rot3(Lt[b.name]) for b in tgt.data.bones}


def leg_len(rig):
    h = rig.L[rig.name["Hips"]].translation
    f = 0.5 * (rig.L[rig.name["LeftFoot"]].translation + rig.L[rig.name["RightFoot"]].translation)
    return (h - f).length


# the body height in the TARGET'S OWN armature units (the API rig is in centimetres, the web
# rigs in metres), the unit its reach and slide errors are divided by
_to_arm = tgt.matrix_world.inverted() @ main_mesh.matrix_world
body_h_t = max((_to_arm @ v.co).z for v in main_mesh.data.vertices) - \
    min((_to_arm @ v.co).z for v in main_mesh.data.vertices)


class Plan:
    """Source rig -> target: the mapped pairs, the swing fix Q and the length ratio."""

    def __init__(self, rig):
        self.rig = rig
        self.pairs = [(rig.name[c], trig.name[c], c) for c in CANON if c in rig.name and c in trig.name]
        self.tmap = dict((t, s) for s, t, c in self.pairs)
        self.Q = {}
        for s, t, c in self.pairs:
            self.Q[t] = trig.axis(c).rotation_difference(rig.axis(c)).to_matrix()
        self.rest_s = dict((s, rot3(rig.L[s])) for s, t, c in self.pairs)
        self.ratio = leg_len(trig) / leg_len(rig)
        print("RETARGET plan %-12s %s: %d bones mapped, ratio %.5f, limb axes from the child (src %d, tgt %d)" % (
            rig.arm.name, rig.kind, len(self.pairs), self.ratio, rig.bad_axes, trig.bad_axes))


plans = {}


def plan_for(rig):
    if id(rig) not in plans:
        plans[id(rig)] = Plan(rig)
    return plans[id(rig)]


# bones in parent-first order
def topo(arm):
    out, seen = [], set()
    def visit(b):
        if b.name in seen:
            return
        if b.parent:
            visit(b.parent)
        seen.add(b.name)
        out.append(b)
    for b in arm.data.bones:
        visit(b)
    return out


t_order = topo(tgt)
tpb = tgt.pose.bones
for pb in tpb:
    # The imported sample animation left its last pose on the bones; clearing the
    # action does not reset them, and a stale location on an unkeyed bone offsets it.
    pb.rotation_mode = 'QUATERNION'
    pb.location = (0.0, 0.0, 0.0)
    pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
    pb.scale = (1.0, 1.0, 1.0)
HIPS_T = trig.name["Hips"]


def solve_pose(spose, pl):
    """Source posed matrices (solve frame) -> target basis per bone and the
    target's posed armature-space matrices."""
    M = {}
    basis = {}
    R_of = {}
    for t, s in pl.tmap.items():
        Rs = rot3(spose[s])
        D = Rs @ pl.rest_s[s].inverted()
        R_of[t] = D @ pl.Q[t] @ Lt_rot[t]
    s_hips_n = pl.rig.name["Hips"]
    s_hips = spose[s_hips_n].translation - pl.rig.L[s_hips_n].translation
    T = Lt[HIPS_T].translation + pl.ratio * s_hips
    for b in t_order:
        n = b.name
        if b.parent is None:
            rest_in_pose = Lt[n]
        else:
            rest_in_pose = M[b.parent.name] @ Lt[b.parent.name].inverted() @ Lt[n]
        if n in R_of:
            if b.parent is None:
                target = Matrix.Translation(T) @ R_of[n].to_4x4()
            else:
                target = Matrix.Translation(rest_in_pose.translation) @ R_of[n].to_4x4()
            basis[n] = rest_in_pose.inverted() @ target
            M[n] = target
        else:
            basis[n] = Matrix.Identity(4)
            M[n] = rest_in_pose
    return basis, M


def eval_source(action, frame, rig):
    assign(rig.arm, action)
    fl = math.floor(frame)
    scene.frame_set(fl, subframe=frame - fl)
    return {pb.name: rig.W @ pb.matrix for pb in rig.arm.pose.bones}


def sample_frames(f0, f1):
    n = int(math.floor(f1 - f0 + 1e-6))
    fr = [f0 + i for i in range(n + 1)]
    if f1 - fr[-1] > 1e-3:
        fr.append(f1)
    return fr


report = {}
made = []
for name, (act, f0, f1, srig) in src_actions.items():
    pl = plan_for(srig)
    ratio = pl.ratio
    sn = srig.name
    out_act = bpy.data.actions.new(name)
    out_act.use_fake_user = True
    made.append(name)
    assign(tgt, out_act)
    prev_q = {}
    stats = {"reach": [], "slide_t": [], "slide_s": []}
    series = {"s": [], "t": []}
    for fr in sample_frames(f0, f1):
        sp = eval_source(act, fr, srig)
        basis, M = solve_pose(sp, pl)
        assign(tgt, out_act)
        for b in t_order:
            n = b.name
            if n not in pl.tmap:
                continue
            pb = tpb[n]
            q = basis[n].to_quaternion()
            if n in prev_q:
                q.make_compatible(prev_q[n])
            prev_q[n] = q
            pb.rotation_quaternion = q
            pb.keyframe_insert("rotation_quaternion", frame=fr)
            if b.parent is None:
                pb.location = basis[n].to_translation()
                pb.keyframe_insert("location", frame=fr)
        # reach error: wrist/ankle position relative to the hips, source scaled by the ratio
        err = 0.0
        sh = sp[sn["Hips"]].translation
        th = M[HIPS_T].translation
        for side in SIDES:
            for jn in ("Hand", "Foot"):
                ps = (sp[sn[side + jn]].translation - sh) * ratio
                pt = M[trig.name[side + jn]].translation - th
                err = max(err, (ps - pt).length)
        stats["reach"].append(err / body_h_t)
        series["s"].append((sp[sn["LeftFoot"]].translation * ratio, sp[sn["RightFoot"]].translation * ratio, sp[sn["Hips"]].translation * ratio))
        series["t"].append((M[trig.name["LeftFoot"]].translation, M[trig.name["RightFoot"]].translation, M[HIPS_T].translation))

    def slide(ser):
        # planted-foot slide: horizontal speed (target heights per second, root motion
        # INCLUDED) of the lower foot over the frames it is in the lowest quarter
        # of its own height range.
        tot, cnt = 0.0, 0
        for k in (0, 1):
            z = np.array([p[k].z for p in ser])
            xy = np.array([[p[k].x, p[k].y] for p in ser])
            lo = z < z.min() + 0.25 * (z.max() - z.min() + 1e-9)
            v = np.linalg.norm(np.diff(xy, axis=0), axis=1)
            for i in range(len(v)):
                if lo[i] and lo[i + 1]:
                    tot += v[i]
                    cnt += 1
        return (tot / max(cnt, 1)) * 24.0 / body_h_t

    report[name] = {"frames": len(stats["reach"]), "reach_err_max": round(max(stats["reach"]), 3),
                    "reach_err_mean": round(float(np.mean(stats["reach"])), 3),
                    "foot_slide_src": round(slide(series["s"]), 3), "foot_slide_tgt": round(slide(series["t"]), 3)}
    print("RETARGET_CLIP %-28s %s" % (name, json.dumps(report[name])))

# Self-check: Blender's own evaluation of a keyed frame must land on the solved matrices.
chk = "Idle" if "Idle" in src_actions else made[0]
cact, cf0, cf1, crig = src_actions[chk]
fchk = math.floor(0.5 * (cf0 + cf1))
cpl = plan_for(crig)
sp = eval_source(cact, fchk, crig)
basis, M = solve_pose(sp, cpl)
assign(tgt, bpy.data.actions[chk])
scene.frame_set(fchk)
bpy.context.view_layer.update()
worst = 0.0
for t in cpl.tmap:
    got = tpb[t].matrix
    e = max(abs(got[i][j] - M[t][i][j]) for i in range(3) for j in range(4))
    if e > 1e-4:
        print("RETARGET selfcheck off:", t, "%.2e" % e)
    worst = max(worst, e)
print("RETARGET selfcheck max matrix error %.2e" % worst)
assert worst < 1e-3 * max(1.0, body_h_t), "pose solve disagrees with Blender's evaluation"

if args.report:
    json.dump(report, open(args.report, "w"), indent=1)

# ----------------------------------------------------------------- export
for o in bpy.data.objects:
    o.select_set(False)
for r in src_rigs.values():
    if r.arm.name in bpy.data.objects:
        bpy.data.objects.remove(r.arm, do_unlink=True)
for a in list(bpy.data.actions):
    if a.name.startswith("SRC_"):
        bpy.data.actions.remove(a)
# NLA-free export of every action: push each to its own track.
tgt.animation_data_clear()
ad = tgt.animation_data_create()
for a in bpy.data.actions:
    tr = ad.nla_tracks.new()
    tr.name = a.name
    st = tr.strips.new(a.name, int(math.floor(a.frame_range[0])), a)
    st.name = a.name
os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
bpy.ops.export_scene.gltf(filepath=args.out, export_format='GLB', export_animations=True,
                          export_animation_mode='NLA_TRACKS', export_force_sampling=True,
                          export_apply=False, export_yup=True)
print("RETARGET_DONE", args.out)
