# MESHY FLYING CREATURES (OURS) - rig, animate and bake two Meshy-generated
# creatures into EXACTLY the frames of the original morph models they replace
# under Settings.creature_model "meshy" (CLAUDE.md rule 3 scope: our own
# assets, exempt; rerunning OVERWRITES the outputs). Blender 5.0.1:
#
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/fit_meshy_creatures.py
#
#   env CREATURE=angel|bird|both   which to build (default both)
#   env MESHY_DIR=<dir>            the Meshy downloads (default ascension/meshy;
#       angel_concept_v1/angel_3d.glb and bird_concept_v1/bird_3d.glb, ~25 MB
#       each with 4K maps, NOT committed)
#   env CREATURE_PREVIEW=<dir>     also render every pose, original | Meshy,
#                                  side and front (workbench) for a contact sheet
#
# Writes
#   ascension_data/models/aod_meshy.glb    nodes "obj107" (cruise, shape
#        keys obj108..obj113) and "obj100" (dive, shape keys obj101..obj106),
#        one material "aod_meshy_tribe" (1024^2 JPEG albedo)
#   ascension_data/models/aod_meshy.json   the tribe recolour of the blue
#        scales (AscensionModels ASC_TRIBE_PANEL; tiles 170 + owner)
#   ascension_data/models/bird_meshy.glb   node "obj007" (shape keys
#        obj008..obj011), material "bird_meshy"
#   ascension/blend/creatures_meshy.blend      the rigs, weights and the keyed
#        actions (one frame per original keyframe), for hand editing
#
# THE ORIGINALS. Both are morph0 animations (docs/formats/models.md "morph0"):
# a textured base plus untextured keyframes sharing its vertex order, played by
# render/MorphAnimator.gd on the engine's own clock (4 ticks per step):
#   the Angel of Death  cruise obj107 -> obj108..113, steps 2,2,2,2,2,2
#                       dive   obj100 -> obj101..106, steps 2,2,2,2,2,2
#                       (Main.AOD_*; sim/Angel.gd POSE_CRUISE / POSE_DIVE)
#   the eagle           obj007 -> obj008..011, steps 2,2,2,7 (creatures.md 4.3)
# Each output node carries one shape key PER ORIGINAL KEYFRAME, named after it,
# so Main's MorphAnimator plays it with the original's steps and the
# original's timing, unchanged. The base (Basis) is our pose of the original
# base.
#
# THE RIG. Meshy's auto-rig is biped-only, so each creature gets a small
# armature here: a torso (hips -> chest), a neck and head (the angel), a
# three-bone tail (the angel; one bone for the bird), and two bones per wing
# (shoulder -> wrist, wrist -> tip). Weights: Blender's bone heat on a WELDED
# copy (the glb splits vertices on UV seams, which heat weighting would tear
# apart), carried back by position, then cleaned: a vertex on one side of the
# body may not follow the other side's wing, empty vertices take their nearest
# bone, and every vertex keeps at most four influences.
#
# THE POSES are RETARGETED from the original keyframes, one per keyframe, so
# frame k of ours is frame k of the original in phase and in shape:
#   torso  - the original's torso frame (right = shoulder to shoulder,
#            forward = hips to chest), our chest put on its chest point;
#   neck, head, tail - each bone turned (minimal swing, roll inherited from its
#            parent) to the original's segment direction in that keyframe:
#            the angel's S-curve, its tail curl and the dive's raised tail are
#            the original's own;
#   wings  - DELTA retarget: the rotation the original's wing segment makes,
#            in its torso's frame, away from a REFERENCE keyframe whose wing
#            is spread level like Meshy's rest (cruise obj110, dive obj102,
#            eagle obj009), applied to our wing bone about our own joints.
#            Meshy's membrane and feathers keep their designed shape; the beat
#            is the original's.
# On top of that (OURS): a small sideways tail and neck sway on the angel,
# phase-locked to the six-keyframe beat, so the serpent body reads as alive.
#
# THE FIT: uniform scale, the geometric mean of the body-length ratio (snout to
# tail tip along the bones) and the span ratio (wingspan at the reference
# keyframe) - Meshy's wings are longer for their body than the originals', so
# matching either alone would shrink the other (ESTIMATED: our choice, not
# decoded; the printout gives both ratios). Orientation: head along game +z
# (the engine's nose, tests/angel_facing), back +y. Position: our chest on
# the original's chest point in every pose, so the creature sits in the
# original's own frame (ModelLoader: x mirrored, centred on the base bbox,
# base y = 0, one unit = one cell; tools/blender/export_reference.py).
import bpy, bmesh, math, os, sys, json, subprocess, tempfile
import numpy as np
from mathutils import Matrix, Vector, kdtree

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
MESHY = os.environ.get("MESHY_DIR", os.path.join(ROOT, "ascension", "meshy"))
if not os.path.exists(os.path.join(MESHY, "angel_concept_v1", "angel_3d.glb")):
    # a git worktree has ascension/meshy/ but not the uncommitted downloads
    MESHY = os.path.join(os.path.normpath(os.path.join(ROOT, *([".."] * 3))), "ascension", "meshy")
OUT_DIR = os.path.join(ROOT, "ascension_data", "models")
BLEND_OUT = os.path.join(ROOT, "ascension", "blend", "creatures_meshy.blend")
TEXPAGE = os.path.join(ROOT, "gamedata", "models", "texpage-0.png")
PREVIEW = os.environ.get("CREATURE_PREVIEW", "")
WHICH = os.environ.get("CREATURE", "both")
ALBEDO_PX = 1024
CELL_PX, TILE_PX, TEX_COLS = 34, 32, 8

# game (x, y, z) <-> Blender (x, -z, y): the glTF exporter's y-up turns it back
CB = np.array([[1.0, 0, 0], [0, 0, -1.0], [0, 1.0, 0]])


def to_bl(g):
    g = np.asarray(g, float)
    return np.stack([g[..., 0], -g[..., 2], g[..., 1]], axis=-1)


def from_bl(b):
    b = np.asarray(b, float)
    return np.stack([b[..., 0], b[..., 2], -b[..., 1]], axis=-1)


def unit(v):
    v = np.asarray(v, float)
    return v / max(np.linalg.norm(v), 1e-12)


def frame3(a, b, p):
    """orthonormal columns: x along a->b, z the normal of (a, b, p), y = z x x"""
    x = unit(b - a)
    z = unit(np.cross(x, p - a))
    y = np.cross(z, x)
    return np.stack([x, y, z], axis=1)


def torso_frame(right, fwd):
    """columns right, up, forward (game axes x, y, z) from two directions"""
    r = unit(right)
    f = unit(fwd - r * np.dot(fwd, r))
    u = np.cross(f, r)
    return np.stack([r, u, f], axis=1)


def swing(u, v):
    """the minimal rotation taking direction u onto v (Rodrigues)"""
    u, v = unit(u), unit(v)
    c = float(np.dot(u, v))
    ax = np.cross(u, v)
    s = np.linalg.norm(ax)
    if s < 1e-9:
        if c > 0:
            return np.eye(3)
        p = unit(np.cross(u, [1, 0, 0] if abs(u[0]) < 0.9 else [0, 1, 0]))
        return 2 * np.outer(p, p) - np.eye(3)
    k = ax / s
    K = np.array([[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]])
    return np.eye(3) + s * K + (1 - c) * K @ K


def axis_rot(axis, ang):
    k = unit(axis)
    K = np.array([[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]])
    return np.eye(3) + math.sin(ang) * K + (1 - math.cos(ang)) * K @ K


def morph_doc(base, frames, wd):
    out = os.path.join(wd, "morph_%s.json" % base)
    subprocess.run(["python3", os.path.join(ROOT, "tools", "blender", "export_reference.py"),
                    "--morph", out, base] + frames, check=True, stdout=subprocess.DEVNULL)
    return json.load(open(out))


# ---------------------------------------------------------------- the creatures
# Original landmarks are vertex-index lists (their mean) in the morph base's
# local order, which every keyframe shares. Read off the models (verts and
# edges of obj107/obj100, which share one layout, and of obj007).
ANGEL = {
    "name": "angel",
    "src": os.path.join(MESHY, "angel_concept_v1", "angel_3d.glb"),
    "out": os.path.join(OUT_DIR, "aod_meshy.glb"),
    "material": "aod_meshy_tribe",
    "tribe_json": os.path.join(OUT_DIR, "aod_meshy.json"),
    "tribe_tile": 170,              # the scales: tile 170 + owner (162 + owner on 20 faces)
    "nodes": [("obj107", ["obj108", "obj109", "obj110", "obj111", "obj112", "obj113"], "obj110"),
              ("obj100", ["obj101", "obj102", "obj103", "obj104", "obj105", "obj106"], "obj102")],
    # THE POSE CHANGE between the two bodies (Main.AOD_TWEEN_FRAMES, models 76..78):
    # shapes of both nodes after their loops, posed alike in both (one wing
    # reference, no sway), so the change of body mid-tween does not show
    "tweens": ["obj114", "obj115", "obj116"], "tween_ref": ("obj107", "obj110"),
    # which keyframe the BASE pose equals (obj107 == obj109 vertex for vertex), for the sway phase
    "base_phase": {"obj107": 1, "obj100": None},
    "orig": {
        "chest": [83], "hips": [85], "neck": [12, 77, 78],
        "skull": [15, 16, 17, 65, 66], "snout": [0, 1, 2, 3, 4, 5, 6, 7],
        "t1": [86], "t2": [56, 57, 58, 59], "tip": [60],
        "shR": [37, 38], "wrR": [51], "tipR": [76], "apR": [71], "hpR": [72],
        "shL": [35, 36], "wrL": [45, 46], "tipL": [75], "apL": [73], "hpL": [74],
    },
    # (bone, head, tail, parent, mode)
    "bones": [("torso", "hips", "chest", None, "torso"),
              ("neck", "chest", "neck", "torso", "abs"),
              ("head", "neck", "snout", "neck", "abs"),
              ("tail1", "hips", "t1", "torso", "abs"),
              ("tail2", "t1", "t2", "tail1", "abs"),
              ("tail3", "t2", "tip", "tail2", "abs"),
              ("arm.R", "shR", "wrR", "torso", "delta"),
              ("hand.R", "wrR", "tipR", "arm.R", "delta"),
              ("arm.L", "shL", "wrL", "torso", "delta"),
              ("hand.L", "wrL", "tipL", "arm.L", "delta")],
    "planes": {"arm.R": ("shR", "wrR", "apR"), "hand.R": ("wrR", "tipR", "hpR"),
               "arm.L": ("shL", "wrL", "apL"), "hand.L": ("wrL", "tipL", "hpL")},
    "chain": ["snout", "skull", "neck", "chest", "hips", "t1", "t2", "tip"],
    "wing_x": 1.3,             # |x| past 1.3 shoulders: wing + torso weights only
    # OURS: sideways sway (degrees) per bone, sin(2 pi k / 6 + phase)
    "sway": {"tail1": (5.0, 0.0), "tail2": (7.0, -0.6), "tail3": (9.0, -1.2), "neck": (3.0, 1.6)},
    # OURS: Meshy hung its wings straight down the body, which in level flight
    # sweeps them ~45 degrees back; the arm and the hand turn forward about the
    # vertical by this much (degrees) so they spread across the flight path
    "sweep": {"arm": 20.0, "hand": 40.0},
    # the whole head (beyond this rest landmark along z, within |x| < head_x)
    # follows the head bone: bone heat gave most of it to the neck
    "head_from": "neck", "head_x": 0.2,
    # OURS: the body and tail thickened before rigging (thicken() below)
    "girth": True,
}
BIRD = {
    "name": "bird",
    "src": os.path.join(MESHY, "bird_concept_v1", "bird_3d.glb"),
    "out": os.path.join(OUT_DIR, "bird_meshy.glb"),
    "material": "bird_meshy",
    "nodes": [("obj007", ["obj008", "obj009", "obj010", "obj011"], "obj009")],
    "base_phase": {"obj007": 0},
    "orig": {
        "chest": [16, 25], "hips": [14, 23], "skull": [3, 4, 8, 9], "snout": [5, 6, 10, 11, 12],
        "tip": [31, 32],
        "shR": [17], "wrR": [18], "tipR": [20], "apR": [15], "hpR": [21],
        "shL": [26], "wrL": [27], "tipL": [29], "apL": [24], "hpL": [30],
    },
    "bones": [("torso", "hips", "chest", None, "torso"),
              # the eagle's head is three vertices of beak; its "direction"
              # reads 50 degrees nose-down, so ours just rides the torso
              ("head", "skull", "snout", "torso", "follow"),
              ("tail", "hips", "tip", "torso", "abs"),
              ("arm.R", "shR", "wrR", "torso", "delta"),
              ("hand.R", "wrR", "tipR", "arm.R", "delta"),
              ("arm.L", "shL", "wrL", "torso", "delta"),
              ("hand.L", "wrL", "tipL", "arm.L", "delta")],
    "planes": {"arm.R": ("shR", "wrR", "apR"), "hand.R": ("wrR", "tipR", "hpR"),
               "arm.L": ("shL", "wrL", "apL"), "hand.L": ("wrL", "tipL", "hpL")},
    "chain": ["snout", "skull", "chest", "hips", "tip"],
    "wing_x": 1.3,
    "sway": {},
    "sweep": {"arm": 0.0, "hand": 0.0},
    "head_from": "skull", "head_x": 0.06,
}


def orig_points(spec, P):
    return {k: np.asarray(P)[idx].mean(axis=0) for k, idx in spec["orig"].items()}


def orig_torso(L):
    return torso_frame(0.5 * ((L["shR"] - L["shL"])), L["chest"] - L["hips"])


def chain_len(L, keys):
    return sum(np.linalg.norm(L[a] - L[b]) for a, b in zip(keys, keys[1:]))


# ---------------------------------------------------------------- Meshy landmarks
def centre(g, z, half=0.04, w=0.1):
    m = (np.abs(g[:, 2] - z) < half) & (np.abs(g[:, 0]) < w)
    return g[m].mean(axis=0) * [0, 1, 1]


def side_pts(L, g, sel_sh, sel_wr, sel_tip):
    for s, sg in (("R", 1.0), ("L", -1.0)):
        x = g[:, 0] * sg
        sh = g[sel_sh(x, g)].mean(axis=0)
        cand = np.where(sel_wr(x, g))[0]
        wr = g[cand[np.argsort(-g[cand, 2])[:15]]].mean(axis=0)
        tip = g[x > 0.97 * x.max()].mean(axis=0)
        L["sh" + s], L["wr" + s], L["tip" + s] = sh, wr, tip


def meshy_angel(g):
    """the hanging Meshy dragon, already in the game frame (head +z, back +y)"""
    L = {"chest": centre(g, 0.45), "hips": centre(g, -0.15), "neck": centre(g, 0.60),
         "t1": centre(g, -0.40), "t2": centre(g, -0.68)}
    L["tip"] = g[g[:, 2] < g[:, 2].min() + 0.03].mean(axis=0)
    head = g[g[:, 2] > 0.66]
    L["skull"] = head.mean(axis=0)
    L["snout"] = head[np.argsort(head[:, 1])[:30]].mean(axis=0)
    side_pts(L, g,
             lambda x, g: (x > 0.11) & (x < 0.17) & (g[:, 2] > 0.40) & (g[:, 2] < 0.56),
             lambda x, g: x > 0.45,
             None)
    return L


def meshy_bird(g):
    L = {"chest": centre(g, 0.10, 0.03, 0.06), "hips": centre(g, -0.08, 0.03, 0.06)}
    L["tip"] = g[g[:, 2] < g[:, 2].min() + 0.03].mean(axis=0)
    head = g[g[:, 2] > 0.16]
    L["skull"] = head.mean(axis=0)
    L["snout"] = g[g[:, 2] > g[:, 2].max() - 0.02].mean(axis=0)
    side_pts(L, g,
             lambda x, g: (x > 0.07) & (x < 0.12),
             lambda x, g: (x > 0.45 * x.max()) & (x < 0.55 * x.max()),
             None)
    return L


# ---------------------------------------------------------------- posing
# OURS: the beat's limits. The original folds its little wings right under the
# body at the bottom of the stroke (obj109: hand tips under the chin); Meshy's
# membranes are many times deeper, so the same fold would pass them through
# the body. Changes of elevation past these are clamped (degrees).
ARM_LIMIT = (-70.0, 70.0)
HAND_LIMIT = (-60.0, 50.0)


def _wrap(a):
    return (a + math.pi) % (2 * math.pi) - math.pi


def elevation(L, a, b, sg):
    """the angle of a -> b above the horizontal, in the plane across the flight
    direction (game x/y), measured outward from the body on side sg"""
    d = L[b] - L[a]
    return math.atan2(d[1], d[0] * sg)


def wing_beat(LO, LR):
    """(arm, hand relative to arm) change of elevation from the reference
    keyframe LR to LO, both sides averaged, clamped, radians"""
    def both(L, a, b):
        return 0.5 * (elevation(L, a + "R", b + "R", 1.0) + elevation(L, a + "L", b + "L", -1.0))
    ea, eh = both(LO, "sh", "wr"), both(LO, "wr", "tip")
    ra, rh = both(LR, "sh", "wr"), both(LR, "wr", "tip")
    da = _wrap(ea - ra)
    dh = _wrap((eh - ea) - (rh - ra))
    da = min(max(da, math.radians(ARM_LIMIT[0])), math.radians(ARM_LIMIT[1]))
    dh = min(max(dh, math.radians(HAND_LIMIT[0])), math.radians(HAND_LIMIT[1]))
    return da, dh


def pose_bones(spec, rest, LO, LR_ref, sway_k, n_cycle):
    """bone -> (R, posed head): the world transform p -> R (p - rest_head) + posed_head
    of every bone, game frame. `rest` = our landmarks (rest), LO = the original's
    landmarks in this pose, LR_ref = in the reference keyframe."""
    M = torso_frame(np.array([1.0, 0, 0]), rest["chest"] - rest["hips"])
    T = orig_torso(LO)
    Tref = orig_torso(LR_ref)
    out = {}
    for name, h, t, parent, mode in spec["bones"]:
        if mode == "torso":
            R = T @ M.T
            head = R @ (rest[h] - rest["chest"]) + LO["chest"]
        else:
            Rp, hp = out[parent]
            pr = [b for b in spec["bones"] if b[0] == parent][0]
            head = Rp @ (rest[h] - rest[pr[1]]) + hp
            if mode == "follow":
                R = Rp
            elif mode == "abs":
                R = swing(Rp @ (rest[t] - rest[h]), LO[t] - LO[h]) @ Rp
            else:
                # THE BEAT: the wing turns about the flight direction (game +z)
                # through its own joint by the original's change of elevation
                # away from the reference keyframe, where our rest wing
                # (spread level in the horizontal plane) stands for the
                # original's. The hand adds the original's change of hand
                # elevation relative to the arm.
                sg = 1.0 if name.endswith(".R") else -1.0
                da, dh = wing_beat(LO, LR_ref)
                ang = da if name.startswith("arm") else da + dh
                sw = math.radians(spec["sweep"]["arm" if name.startswith("arm") else "hand"])
                R = axis_rot([0.0, 0.0, 1.0], sg * ang) @ axis_rot([0.0, 1.0, 0.0], -sg * sw)
            if name in spec["sway"] and sway_k is not None:
                amp, ph = spec["sway"][name]
                ang = math.radians(amp) * math.sin(2 * math.pi * sway_k / n_cycle + ph)
                R = axis_rot(T[:, 1], ang) @ R
        out[name] = (R, head)
    return out


# ---------------------------------------------------------------- girth (OURS)
# Meshy's serpent is slender for its wings: from the high game camera the body
# and tail read as a thread between two big membranes. Before any pose is
# keyed, the REST mesh's cross-section is scaled about the body's own centre
# line (the body hangs along game z in Meshy's rest, so a cross-section is an
# x/y slice), so every shape key inherits it and UVs are untouched:
#   GIRTH_BODY  the factor over the torso (hips to chest), easing down the
#               neck to 1.0 where the head begins;
#   GIRTH_TAIL  the factor at the tail root (the hips), easing smoothly down
#               the tail to GIRTH_TIP at the tip. Meshy's tail is a thread
#               (a third of the torso's radius halfway down), so the tail
#               takes a LARGER factor than the body for the radius to run
#               continuously from the hips; Meshy's own radius still tapers,
#               so the tip stays fine.
# Per vertex the factor is masked by (1 - 2 x wing weight - head weight) and by
# distance from the centre line (full inside 1.6x the local body's MEDIAN
# radius, none past 2.6x), so the wing roots, membranes and face do not swell. Env
# GIRTH_BODY / GIRTH_TAIL override (for A/B sheets). ESTIMATED by eye from the
# game camera, not decoded.
GIRTH_BODY = float(os.environ.get("GIRTH_BODY", "1.7"))
GIRTH_TAIL = float(os.environ.get("GIRTH_TAIL", "2.4"))
GIRTH_TIP = float(os.environ.get("GIRTH_TIP", "1.3"))


def _smooth(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def girth_factor(rest, z):
    """the cross-section scale at rest height z (game frame, head +z)"""
    zt, zh, zc = rest["tip"][2], rest["hips"][2], rest["chest"][2]
    zn, zs = rest["neck"][2], rest["skull"][2]
    z = np.asarray(z, float)
    # the tail: GIRTH_TIP at the tip rising to GIRTH_TAIL at the hips, with
    # zero slope at the root so the hips carry no crease
    u = np.clip((z - zt) / (zh - zt), 0.0, 1.0)
    f = GIRTH_TIP + (GIRTH_TAIL - GIRTH_TIP) * (1.0 - (1.0 - u) ** 2)
    # tail root -> torso, over the lower half of the torso
    f = f + (GIRTH_BODY - GIRTH_TAIL) * _smooth(zh, 0.5 * (zh + zc), z)
    # chest -> neck -> the head (1.0 halfway from the neck point to the skull)
    f = f + (1.0 - GIRTH_BODY) * _smooth(zc, zn + 0.5 * (zs - zn), z)
    return f


def thicken(spec, ob, rest, W):
    names = [b[0] for b in spec["bones"]]
    g = from_bl(get_co(ob.data))
    w_wing = W[:, [i for i, n in enumerate(names) if n[:4] in ("arm.", "hand")]].sum(1)
    w_head = W[:, names.index("head")]
    z = g[:, 2]
    zlo, zhi = z.min(), z.max()
    nb = 60
    edges = np.linspace(zlo, zhi, nb + 1)
    span_x = np.abs(g[:, 0]).max()
    core = (w_wing < 0.05) & (w_head < 0.5) & (np.abs(g[:, 0]) < 0.3 * span_x)
    zc, cx, cy, rr = [], [], [], []
    for i in range(nb):
        m = core & (z >= edges[i]) & (z < edges[i + 1])
        if m.sum() < 4:
            continue
        p = g[m]
        c = 0.5 * (p.min(0) + p.max(0))
        zc.append(0.5 * (edges[i] + edges[i + 1]))
        cx.append(c[0])
        cy.append(c[1])
        rr.append(np.median(np.hypot(p[:, 0] - c[0], p[:, 1] - c[1])))
    zc = np.array(zc)
    k = np.ones(5) / 5.0      # a moving average: no steps in the centre line

    def sm(a):
        a = np.asarray(a, float)
        return np.convolve(np.pad(a, 2, mode="edge"), k, mode="valid")
    cx, cy, rr = sm(cx), sm(cy), sm(rr)
    Cx, Cy, R = np.interp(z, zc, cx), np.interp(z, zc, cy), np.interp(z, zc, rr)
    dx, dy = g[:, 0] - Cx, g[:, 1] - Cy
    d = np.hypot(dx, dy)
    mask = np.clip(1.0 - 2.0 * w_wing - w_head, 0.0, 1.0) * (1.0 - _smooth(1.6 * R, 2.6 * R, d))
    f = 1.0 + (girth_factor(rest, z) - 1.0) * mask
    before = {}
    for nm, (a, b) in (("torso", ("hips", "chest")), ("tail_root", ("t1", "hips")),
                       ("tail_mid", ("t2", "t1")), ("tail_end", ("tip", "t2"))):
        sel = core & (z >= rest[a][2]) & (z < rest[b][2])
        before[nm] = float(np.mean(d[sel])) if sel.any() else 0.0
    # the surface moves out by (f - 1) x its distance from the centre line,
    # but no further than it would at 1.2x the local radius: an appendage
    # standing off the body (a hind leg, a claw, a spine) is carried out with
    # the surface under it at its own size, not scaled away from the body
    push = (f - 1.0) * np.minimum(d, 1.2 * R) / np.maximum(d, 1e-9)
    g[:, 0] = Cx + dx * (1.0 + push)
    g[:, 1] = Cy + dy * (1.0 + push)
    set_co(ob.data, to_bl(g))
    d2 = np.hypot(g[:, 0] - Cx, g[:, 1] - Cy)
    after = {}
    for nm, (a, b) in (("torso", ("hips", "chest")), ("tail_root", ("t1", "hips")),
                       ("tail_mid", ("t2", "t1")), ("tail_end", ("tip", "t2"))):
        sel = core & (z >= rest[a][2]) & (z < rest[b][2])
        after[nm] = float(np.mean(d2[sel])) if sel.any() else 0.0
    print("GIRTH %s body %.2f tail %.2f tip %.2f: mean cross-section radius %s; %d of %d vertices moved" % (
        spec["name"], GIRTH_BODY, GIRTH_TAIL, GIRTH_TIP,
        {n: "%.4f -> %.4f (x%.2f)" % (before[n], after[n], after[n] / max(before[n], 1e-9)) for n in before},
        int((f > 1.001).sum()), len(f)))


# ---------------------------------------------------------------- Blender helpers
def import_meshy(path):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=path)
    meshes = [o for o in bpy.data.objects if o.type == "MESH"]
    assert len(meshes) == 1, "expected one Meshy mesh, got %d" % len(meshes)
    ob = meshes[0]
    for o in list(bpy.data.objects):
        if o != ob:
            bpy.data.objects.remove(o)
    ob.parent = None
    ob.data.transform(ob.matrix_world.copy())
    ob.matrix_world.identity()
    return ob


def get_co(me):
    co = np.empty(len(me.vertices) * 3)
    me.vertices.foreach_get("co", co)
    return co.reshape(-1, 3)


def set_co(me, co):
    me.vertices.foreach_set("co", np.asarray(co, float).ravel())
    me.update()


def seg_dist(p, a, b):
    ab = b - a
    t = np.clip(((p - a) @ ab) / max(ab @ ab, 1e-12), 0, 1)
    return np.linalg.norm(p - (a + t[:, None] * ab), axis=1)


def build_rig(spec, ob, rest):
    arm = bpy.data.armatures.new(spec["name"] + "_rig")
    rig = bpy.data.objects.new(spec["name"] + "_rig", arm)
    bpy.context.scene.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.mode_set(mode="EDIT")
    for name, h, t, parent, mode in spec["bones"]:
        eb = arm.edit_bones.new(name)
        eb.head = Vector(to_bl(rest[h]))
        eb.tail = Vector(to_bl(rest[t]))
        if parent:
            eb.parent = arm.edit_bones[parent]
            pt = [b for b in spec["bones"] if b[0] == parent][0][2]
            eb.use_connect = bool(np.allclose(rest[pt], rest[h]))
    bpy.ops.object.mode_set(mode="OBJECT")

    # bone heat on a welded copy, carried back by position
    wcopy = ob.copy()
    wcopy.data = ob.data.copy()
    bpy.context.scene.collection.objects.link(wcopy)
    bm = bmesh.new()
    bm.from_mesh(wcopy.data)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
    bm.to_mesh(wcopy.data)
    bm.free()
    for o in bpy.context.scene.objects:
        o.select_set(False)
    wcopy.select_set(True)
    rig.select_set(True)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.parent_set(type="ARMATURE_AUTO")
    names = [b[0] for b in spec["bones"]]
    wv = np.zeros((len(wcopy.data.vertices), len(names)))
    gi = {vg.index: names.index(vg.name) for vg in wcopy.vertex_groups if vg.name in names}
    for v in wcopy.data.vertices:
        for ge in v.groups:
            if ge.group in gi:
                wv[v.index, gi[ge.group]] = ge.weight
    kd = kdtree.KDTree(len(wcopy.data.vertices))
    for v in wcopy.data.vertices:
        kd.insert(v.co, v.index)
    kd.balance()
    co = get_co(ob.data)
    W = np.array([wv[kd.find(Vector(c))[1]] for c in co])
    bpy.data.objects.remove(wcopy)

    # cleanup
    g = from_bl(co)
    heat_empty = int((W.sum(1) < 1e-4).sum())
    side = np.array([1 if n.endswith(".R") else (-1 if n.endswith(".L") else 0) for n in names])
    W[(g[:, 0] > 0.02)[:, None] & (side == -1)[None, :]] = 0.0
    W[(g[:, 0] < -0.02)[:, None] & (side == 1)[None, :]] = 0.0
    # out on a wing (past the shoulders) only the wing and the torso may pull:
    # bone heat lets the neck and tail reach into the membrane beside them
    chainb = np.array([n not in ("torso",) and side[i] == 0 for i, n in enumerate(names)])
    out_wing = np.abs(g[:, 0]) > spec["wing_x"] * np.abs(rest["shR"][0])
    W[out_wing[:, None] & chainb[None, :]] = 0.0
    empty = W.sum(1) < 1e-4
    if empty.any():
        dd = np.stack([seg_dist(g[empty], rest[h], rest[t]) for _, h, t, _, _ in spec["bones"]], 1)
        dd[(g[empty, 0] > 0.02)[:, None] & (side == -1)[None, :]] = 1e9
        dd[(g[empty, 0] < -0.02)[:, None] & (side == 1)[None, :]] = 1e9
        dd[out_wing[empty][:, None] & chainb[None, :]] = 1e9
        W[np.where(empty)[0], dd.argmin(1)] = 1.0
    # the head: everything past head_from (ramped over +-0.04) near the midline
    hz = rest[spec["head_from"]][2]
    hw = np.clip((g[:, 2] - (hz - 0.04)) / 0.08, 0.0, 1.0) * (np.abs(g[:, 0]) < spec["head_x"])
    hi = names.index("head")
    W *= (1.0 - hw)[:, None]
    W[:, hi] += hw
    keep = np.argsort(-W, axis=1)[:, :4]
    mask = np.zeros_like(W, bool)
    np.put_along_axis(mask, keep, True, axis=1)
    W = np.where(mask, W, 0.0)
    W /= W.sum(1, keepdims=True)
    print("RIG %s: bone heat left %d / %d vertices empty (filled by nearest bone: %d); per-bone weight %s"
          % (spec["name"], heat_empty, len(W), int(empty.sum()),
             {n: round(float(W[:, i].sum()), 1) for i, n in enumerate(names)}))
    for vg in list(ob.vertex_groups):
        ob.vertex_groups.remove(vg)
    for i, n in enumerate(names):
        vg = ob.vertex_groups.new(name=n)
        nz = np.where(W[:, i] > 0)[0]
        for vi in nz:
            vg.add([int(vi)], float(W[vi, i]), "REPLACE")
    mod = ob.modifiers.new("rig", "ARMATURE")
    mod.object = rig
    return rig, W


def apply_pose(spec, rig, rest, bones, frame):
    for name, h, t, parent, mode in spec["bones"]:
        R, head = bones[name]
        pb = rig.pose.bones[name]
        pb.rotation_mode = "QUATERNION"
        rest_m = rig.data.bones[name].matrix_local
        Rb = Matrix((CB @ R @ CB.T).tolist())
        m = (Rb @ rest_m.to_3x3()).to_4x4()
        m.translation = Vector(to_bl(head))
        pb.matrix = m
        bpy.context.view_layer.update()
        if frame is not None:
            pb.keyframe_insert("location", frame=frame)
            pb.keyframe_insert("rotation_quaternion", frame=frame)
            pb.keyframe_insert("scale", frame=frame)


def evaluated_co(ob):
    dg = bpy.context.evaluated_depsgraph_get()
    oe = ob.evaluated_get(dg)
    me = oe.to_mesh()
    co = get_co(me)
    oe.to_mesh_clear()
    return co


def base_color_image(ob):
    nt = ob.data.materials[0].node_tree
    bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
    return bsdf.inputs["Base Color"].links[0].from_node.image


def image_px(im):
    a = np.empty(im.size[0] * im.size[1] * 4, np.float32)
    im.pixels.foreach_get(a)
    return a.reshape(im.size[1], im.size[0], 4)


# ---------------------------------------------------------------- tribe colours
def tribe_info(spec, alb):
    """the blue scales' mask and luma range in OUR albedo, and each tribe's
    dark / bright colour off the original's scale tile (tile + owner)"""
    A = image_px(alb)[..., :3]                     # sRGB-encoded
    blue = A[..., 2] - np.maximum(A[..., 0], A[..., 1])
    pct = np.percentile(blue, [50, 75, 90, 99])
    mask_lo, mask_hi = 6.0 / 255.0, 20.0 / 255.0
    solid = blue > mask_hi
    luma = A @ np.array([0.299, 0.587, 0.114])
    p_lo, p_hi = np.percentile(luma[solid], [10, 90])
    print("TRIBE %s blueness p50/75/90/99 = %s; scale texels %.3f; luma p10 %.3f p90 %.3f"
          % (spec["name"], np.round(pct * 255, 1), solid.mean(), p_lo, p_hi))
    tp = bpy.data.images.load(TEXPAGE)
    T = np.round(image_px(tp)[::-1, :, :3] * 255).astype(int)
    tiles = []
    for o in range(4):
        tl = spec["tribe_tile"] + o
        r0, c0 = (tl // TEX_COLS) * CELL_PX + 1, (tl % TEX_COLS) * CELL_PX + 1
        tiles.append(T[r0:r0 + TILE_PX, c0:c0 + TILE_PX])
    diff = np.zeros(tiles[0].shape[:2], bool)
    for tl in tiles[1:]:
        diff |= np.abs(tl - tiles[0]).sum(-1) > 0
    tribes = []
    for o, tl in enumerate(tiles):
        px = tl[diff].astype(float)
        lu = px @ np.array([0.299, 0.587, 0.114])
        # the tile's own shading range, its 5-25th and 50-75th luma
        # percentiles: the extremes are lone dither texels, and the tile's
        # brightest quarter is its highlight streaks, which mapped onto the
        # top of our scales' range washed the body out to lilac (ESTIMATED,
        # by eye against the original at the game camera)
        order = np.argsort(lu)
        n = len(order)
        dark = px[order[n // 20:n // 4]].mean(0)
        bright = px[order[n // 2:n * 3 // 4]].mean(0)
        tribes.append({"tile": spec["tribe_tile"] + o, "dark": np.round(dark).astype(int).tolist(),
                       "bright": np.round(bright).astype(int).tolist()})
    print("TRIBE colours", tribes)
    return {"material": spec["material"], "models": [n for n, _, _ in spec["nodes"]],
            "mask_lo": mask_lo, "mask_hi": mask_hi,
            "panel_luma_lo": round(float(p_lo), 4), "panel_luma_hi": round(float(p_hi), 4),
            "tribes": tribes}


# ---------------------------------------------------------------- one creature
def build(spec, wd, scale=None):
    """scale None: a measuring pass - rig at unit scale, pose the reference
    keyframe, and return the uniform scale; else build and export at it"""
    tweens = spec.get("tweens", [])
    docs = {base: morph_doc(base, frames + tweens, wd) for base, frames, _ in spec["nodes"]}
    ob = import_meshy(spec["src"])
    src_img = base_color_image(ob)
    co = get_co(ob.data)
    g = co.copy() if spec["name"] == "angel" else from_bl(co)   # the game frame
    rest = (meshy_angel if spec["name"] == "angel" else meshy_bird)(g)
    s = 1.0 if scale is None else scale
    g = (g - rest["chest"]) * s
    for k in rest:
        rest[k] = (rest[k] - rest["chest"]) * s
    set_co(ob.data, to_bl(g))
    for k in sorted(rest):
        print("  REST %-6s %s" % (k, np.round(rest[k], 3)))

    rig, W = build_rig(spec, ob, rest)
    if spec.get("girth"):
        thicken(spec, ob, rest, W)
    if scale is None:
        # the scale: body length (along the bones) and span as the beat holds
        # the wings at the first node's reference keyframe; both scale
        # linearly with a uniform scale about the chest
        base0, frames0, ref0 = spec["nodes"][0]
        Lref0 = orig_points(spec, docs[base0]["frames"][ref0])
        apply_pose(spec, rig, rest, pose_bones(spec, rest, Lref0, Lref0, None, 1), None)
        pg = from_bl(evaluated_co(ob))
        len_o, len_m = chain_len(Lref0, spec["chain"]), chain_len(rest, spec["chain"])
        span_o = 2 * np.abs(np.array(docs[base0]["frames"][ref0])[:, 0]).max()
        span_m = pg[:, 0].max() - pg[:, 0].min()
        s = math.sqrt((len_o / len_m) * (span_o / span_m))
        print("FIT %s: body length ratio %.3f, span ratio %.3f -> uniform scale %.4f "
              "(our body %.2fx the original's, our span %.2fx)" % (
                  spec["name"], len_o / len_m, span_o / span_m, s, s * len_m / len_o,
                  s * span_m / span_o))
        return s
    out_objs = []
    act_frame = 0
    for base, frames, ref in spec["nodes"]:
        doc = docs[base]
        Lref = orig_points(spec, doc["frames"][ref])
        poses = [(base, doc["verts"], spec["base_phase"].get(base))] + \
                [(fr, doc["frames"][fr], k) for k, fr in enumerate(frames)] + \
                [(fr, doc["frames"][fr], None) for fr in tweens]
        baked = {}
        for name, P, k in poses:
            LO = orig_points(spec, P)
            if name in tweens:
                tb, tf = spec["tween_ref"]
                Lref = orig_points(spec, docs[tb]["frames"][tf])
            bones = pose_bones(spec, rest, LO, Lref, k, len(frames))
            apply_pose(spec, rig, rest, bones, act_frame)
            act_frame += 1
            pg = from_bl(evaluated_co(ob))
            baked[name] = pg
            Pn = np.asarray(P)
            da, dh = wing_beat(LO, Lref)
            print("POSE %s/%s beat arm %+.0f hand %+.0f deg; bbox %s..%s original %s..%s" % (
                  base, name, math.degrees(da), math.degrees(dh), np.round(pg.min(0), 3),
                  np.round(pg.max(0), 3), np.round(Pn.min(0), 3), np.round(Pn.max(0), 3)))
        # the node: our mesh in the base pose, a shape key per keyframe
        me = ob.data.copy()
        me.name = base
        no = bpy.data.objects.new(base, me)
        bpy.context.scene.collection.objects.link(no)
        set_co(me, to_bl(baked[base]))
        no.shape_key_add(name="Basis")
        for fr in frames + tweens:
            sk = no.shape_key_add(name=fr)
            sk.data.foreach_set("co", to_bl(baked[fr]).ravel())
            sk.value = 0.0
        out_objs.append((no, baked, doc))

    # material: base colour only, 1024^2
    alb = src_img.copy()
    alb.name = spec["material"]
    alb.scale(ALBEDO_PX, ALBEDO_PX)
    alb.pack()
    m = bpy.data.materials.new(spec["material"])
    m.use_nodes = True
    mb = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    mb.inputs["Roughness"].default_value = 1.0
    mb.inputs["Metallic"].default_value = 0.0
    t = m.node_tree.nodes.new("ShaderNodeTexImage")
    t.image = alb
    m.node_tree.links.new(t.outputs["Color"], mb.inputs["Base Color"])
    m.use_backface_culling = False
    for no, _, _ in out_objs:
        no.data.materials.clear()
        no.data.materials.append(m)
    if spec.get("tribe_json"):
        json.dump(tribe_info(spec, alb), open(spec["tribe_json"], "w"), indent=1)
        print("WROTE", spec["tribe_json"])

    for o in bpy.context.scene.objects:
        o.select_set(False)
    for no, _, _ in out_objs:
        no.select_set(True)
    bpy.context.view_layer.objects.active = out_objs[0][0]
    bpy.ops.export_scene.gltf(filepath=spec["out"], use_selection=True, export_format="GLB",
                              export_yup=True, export_apply=False, export_texcoords=True,
                              export_normals=True, export_tangents=False,
                              export_materials="EXPORT", export_image_format="JPEG",
                              export_jpeg_quality=88, export_morph=True, export_morph_normal=False,
                              export_skins=False, export_animations=False)
    ntris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
    print("WROTE %s (%d bytes) tris=%d verts=%d nodes=%s" % (spec["out"], os.path.getsize(spec["out"]),
          ntris, len(ob.data.vertices), [n.name for n, _, _ in out_objs]))
    # keep the rig, the source mesh (rest, weighted) and the keyed action
    ob.name = spec["name"] + "_meshy_rest"
    ob.data.materials.clear()
    ob.data.materials.append(m)
    # the .blend keeps only the shipped 1024^2 albedo (Meshy's 4K maps stay
    # with the download)
    for im in list(bpy.data.images):
        if im != alb:
            bpy.data.images.remove(im)
    if PREVIEW:
        preview(spec, out_objs, docs)
    return ob, rig, out_objs


# ---------------------------------------------------------------- previews
def preview(spec, out_objs, docs):
    os.makedirs(PREVIEW, exist_ok=True)
    sc = bpy.context.scene
    sc.render.engine = "BLENDER_WORKBENCH"
    sc.display.shading.light = "STUDIO"
    sc.display.shading.color_type = "TEXTURE"
    sc.render.resolution_x = sc.render.resolution_y = 260
    cam_d = bpy.data.cameras.new("pc")
    cam_d.type = "ORTHO"
    cam = bpy.data.objects.new("pc", cam_d)
    sc.collection.objects.link(cam)
    sc.camera = cam
    hide = [o for o in sc.objects if o.type == "MESH"]
    for no, baked, doc in out_objs:
        faces = [f["vi"] for f in doc["faces"]]
        allv = np.concatenate([baked[k] for k in baked] + [np.array(doc["verts"])])
        cy = 0.5 * (allv[:, 1].min() + allv[:, 1].max())
        cam_d.ortho_scale = 1.15 * max(np.ptp(allv[:, 0]), np.ptp(allv[:, 2]), np.ptp(allv[:, 1]))
        views = {"side": ((10, 0, cy), (math.radians(90), 0, math.radians(90))),
                 "front": ((0, -10, cy), (math.radians(90), 0, 0)),
                 "top": ((0, 0, 10), (0, 0, 0))}
        names = [no.name] + [kb.name for kb in no.data.shape_keys.key_blocks[1:]]
        for nm in names:
            P = doc["verts"] if nm == no.name else doc["frames"][nm]
            om = bpy.data.meshes.new("o_" + nm)
            om.from_pydata([tuple(v) for v in to_bl(P)], [], faces)
            oo = bpy.data.objects.new("o_" + nm, om)
            sc.collection.objects.link(oo)
            for kb in no.data.shape_keys.key_blocks[1:]:
                kb.value = 1.0 if kb.name == nm else 0.0
            for which in ("orig", "meshy"):
                for o in sc.objects:
                    if o.type == "MESH":
                        o.hide_render = True
                (oo if which == "orig" else no).hide_render = False
                for vn, (loc, rot) in views.items():
                    cam.location, cam.rotation_euler = loc, rot
                    sc.render.filepath = os.path.join(PREVIEW, "%s_%s_%s_%s.png" % (no.name, nm, vn, which))
                    bpy.ops.render.render(write_still=True)
            bpy.data.objects.remove(oo)
        for kb in no.data.shape_keys.key_blocks[1:]:
            kb.value = 0.0
    for o in hide:
        o.hide_render = False
    bpy.data.objects.remove(cam)


# ---------------------------------------------------------------- main
wd = tempfile.mkdtemp(prefix="meshy_creatures_")
kept = []
for spec in (ANGEL, BIRD):
    if WHICH not in ("both", spec["name"]):
        continue
    ob, rig, outs = build(spec, wd, build(spec, wd))
    # carry the rig, the weighted rest mesh and the baked nodes into the .blend
    path = os.path.join(wd, spec["name"] + ".blend")
    bpy.ops.wm.save_as_mainfile(filepath=path, compress=True)
    kept.append(path)
# one .blend holding every creature built this run (each build starts from a
# factory scene, so the last one is appended into by the earlier ones)
if kept:
    bpy.ops.wm.open_mainfile(filepath=kept[-1])
    for p in kept[:-1]:
        with bpy.data.libraries.load(p, link=False) as (src, dst):
            dst.objects = list(src.objects)
        for o in dst.objects:
            if o is not None and o.name not in bpy.context.scene.collection.objects:
                bpy.context.scene.collection.objects.link(o)
    os.makedirs(os.path.dirname(BLEND_OUT), exist_ok=True)
    if WHICH == "both":
        bpy.ops.wm.save_as_mainfile(filepath=BLEND_OUT, compress=True)
        print("WROTE", BLEND_OUT, os.path.getsize(BLEND_OUT))
print("MESHY_CREATURES_OK")
