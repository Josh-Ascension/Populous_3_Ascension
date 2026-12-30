# ASCENSION BUILDING COLLAPSES (OURS) - a Meshy building broken into pieces and
# dropped with Blender's own rigid bodies, once, offline. The game only replays
# the movements (tools/ascension/pack_collapse.gd, render/BuildingCollapse.gd).
# Numbers marked TUNE were chosen by looking at the falls, not decoded.
#
#   Blender -b --factory-startup --python-exit-code 1 \
#       -P tools/blender/sim_collapse.py -- <out dir> [set] [tribe 0..3 | all] [clip ...]
#   e.g.  ... -- /tmp/collapse dwelling1_small_tribes 0 volcano fire
#
# No add-on is needed. One Blender at a time on the 8 GB Mac.
#
# A CLIP is one change the game already makes to a building: from the mesh it is
# drawn with (`old`) to the mesh it is drawn with next (`new`, None = gone). The
# old mesh is cut into Voronoi pieces (fracture_debris.py's own cut, but at close
# to full detail: at the instant of the swap the pieces still stand together as
# the building, so a thinned mesh would show). Pieces that are part of `new` are
# LEFT OUT: the game draws the `new` mesh, which is a fixed obstacle here, and
# only the pieces that break off are simulated and written.
#
# A 300-point hut loses 100 a hit and its stage is clamp((4*hp-1)/(max-1), 0, 3)
# (docs/formats/building-destruction-visuals.md 1.1), so it goes f -> d2 -> d1 ->
# gone. The other buildings have 500 to 1100 points and go through every stage.
#
# OUT, per clip, in <out dir>/<set>_t<k>_<clip>:
#   .glb    ONE mesh, all pieces joined in their standing places, in the game's
#           model frame. Second UV map x = (piece + 0.5) / pieces. Material slots
#           "tribe", "wood", "cap" as in fracture_debris.py, and "yard" (the
#           floor, last piece, never moves; only when nothing is left standing).
#   .f16    half floats, little endian, frames x 2 rows x pieces x RGBA, game frame:
#             row 2f     xyz = how far the piece's pivot has moved, w = 0
#             row 2f+1   xyzw = its turn as a quaternion
#   .json   frames, fps, pieces, each piece's pivot (where it stands) and the
#           checks below.
# Drawn as: p = pivot + offset + rotate(turn, vertex - pivot), before the world's
# curvature, so a fall bends with the planet as the standing building does.
#
# FLAT GROUND: the ground here is level. On a slope the game adds the real
# ground's height difference under each piece as it comes down.
import heapq
import json
import os
import sys
import time
import zlib

import bpy
import bmesh
import numpy as np
from mathutils import Matrix, Quaternion, Vector
from mathutils.bvhtree import BVHTree

ARGV = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:]
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fracture_debris as FD                                       # noqa: E402

os.rmdir(FD.GLB_DIR)        # its import makes a temp folder only its main() uses

FPS = 30
SECONDS = 2.6               # TUNE: the longest a clip runs
SCALE = 5.0                 # simulated this much larger: Bullet is poor at small pieces
GRAVITY = 11.0              # TUNE, cells/s^2 (the engine's own debris falls at 18)
PIECES = 120                # per whole building; stages get their share by area
PIECES_STAGE = 200          # for a building that stays up: only a few break off
BUDGET = 5500               # triangles before the cut
PROXY = 0.82                # the simulated hull, shrunk so neighbours start apart
KEEP_DIST = 0.045           # TUNE, cells: a piece this near `new` is still standing
KEEP_SHARE = 0.6            # ... for this share of its points
# TUNE: the cut bits are joined into about this many chunks, per stage pair, so a
# wall comes away as slabs and not as crumbs. A pair not here keeps its bits.
CHUNKS = {"f_d2": 12, "d2_d1": 12, "d1_gone": 18,
          "f_d3": 10, "d3_d2": 12, "d1_d0": 12, "d0_gone": 18}
TOUCH = 0.012               # cells: bits with points this near are joined to each other
BEND = 3.0                  # how strongly a chunk avoids going round a corner
WRENCH_FRAMES = 7           # a torn piece is worked loose for this long first
ROLLS = 9                   # tries at a fall with no stray piece ...
GENTLE = 3                  # ... from this one on with thinner hulls and a softer pull
RISE = 0.8                  # cells: only a Volcano throws a piece higher than this
DEEP = 0.25                 # cells: a piece may end this far into the ground
FAST = 16.0                 # cells/s
LAUNCH_FRAMES = 2           # a pushed piece is carried this long, then let go



def clips_of(name):
    """clip -> (stage drawn before, after, style: how release() lets the pieces go).
    The same steps as render/BuildingCollapse.gd steps_of()."""
    steps = ["d2", "d1"] if name.startswith("dwelling") else ["d3", "d2", "d1", "d0"]
    chain = ["f"] + steps + [None]
    out = {"volcano": ("f", None, "burst"), "quake": ("f", None, "fold"),
           "fire": ("f", steps[0], "cave"), "fire_end": (steps[-1], None, "cave")}
    for i in range(len(chain) - 1):
        out["war%d" % (i + 1)] = (chain[i], chain[i + 1], "tear")
    return out


def to_game(v):
    return (v[0], v[2], -v[1])          # Blender Z up -> the game's Y up


def quat_game(q):
    return (q.x, q.z, -q.y, q.w)        # the same turn of axes, scalar last


def release(style, c, lo, hi, rng):
    """(seconds until this piece lets go, launch velocity, spin) for a piece
    standing at `c`, in cells; lo/hi are the building's bounds."""
    mid = (lo + hi) * 0.5
    h = (c.z - lo.z) / max(1e-6, hi.z - lo.z)                      # 0 foot, 1 top
    out = Vector((c.x - mid.x, c.y - mid.y, 0.0))
    r = out.length / max(1e-6, 0.5 * max(hi.x - lo.x, hi.y - lo.y))  # 0 middle, 1 rim
    if out.length > 1e-6:
        out.normalize()
    j = lambda a: rng.uniform(-a, a)                               # noqa: E731
    spin = Vector((j(1), j(1), j(1)))
    if style == "burst":            # thrown up and out from below, all but at once
        v = out * (1.2 + 2.2 * r) + Vector((j(.5), j(.5), rng.uniform(3.0, 6.0)))
        return 0.04 * h, v, spin * 7.0
    if style == "fold":             # the low side (+x) gives way, the rest follows it
        side = (c.x - lo.x) / max(1e-6, hi.x - lo.x)
        v = Vector((0.9 * h, j(.15), 0.0))
        return 0.35 * (1.0 - side) + 0.12 * h + rng.uniform(0, .06), v, spin * 1.2
    if style == "cave":             # the roof's middle first, the walls lean in after
        v = -out * (0.5 * r) + Vector((j(.1), j(.1), 0.0))
        return 0.45 * r + 0.35 * (1.0 - h) + rng.uniform(0, .1), v, spin * 0.8
    if style == "tear":             # pulled off from outside: rim and foot first
        if h < 0.08:                # rubble already lying there
            return 0.0, Vector(), Vector()
        tip = Vector((-out.y, out.x, 0.0))                 # turning about it leans the top out
        v = out * rng.uniform(0.9, 1.7) * (0.4 + 0.6 * r) + Vector((0, 0, rng.uniform(0, .3)))
        wait = 0.35 * (1.0 - min(1.0, r)) + 0.25 * h + rng.uniform(0, .25)
        return wait, v, tip * rng.uniform(1.0, 2.2) + spin * 0.4
    raise ValueError(style)


def link(ob):
    bpy.context.scene.collection.objects.link(ob)
    return ob


def rigid(ob, kind, shape, mass=1.0):
    bpy.context.view_layer.objects.active = ob
    bpy.ops.rigidbody.object_add(type=kind)
    rb = ob.rigid_body
    rb.collision_shape = shape
    rb.friction = 0.8
    rb.restitution = 0.08
    rb.use_margin = True
    rb.collision_margin = 0.005
    if kind == "ACTIVE":
        rb.mass = mass
        rb.linear_damping = 0.06
        rb.angular_damping = 0.25
    return rb


def world():
    sc = bpy.context.scene
    sc.render.fps = FPS
    sc.frame_start = 1
    sc.frame_end = int(round(FPS * SECONDS))
    if sc.rigidbody_world is not None:
        bpy.ops.rigidbody.world_remove()
    bpy.ops.rigidbody.world_add()
    rw = sc.rigidbody_world
    rw.substeps_per_frame = 20
    rw.solver_iterations = 30
    rw.point_cache.frame_start = 1
    rw.point_cache.frame_end = sc.frame_end
    sc.gravity = (0.0, 0.0, -GRAVITY * SCALE)


def mesh_object(name, bm, scale=1.0):
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    if scale != 1.0:
        me.transform(Matrix.Scale(scale, 4))
    return link(bpy.data.objects.new(name, me))


def cut(bm, seed, cap_uv, full_area, whole):
    """[(piece bmesh centred on its pivot, pivot)] of a prepared mesh."""
    area = sum(f.calc_area() for f in bm.faces)
    n = max(8, int(round(whole * min(1.0, area / max(1e-6, full_area)))))
    seeds = FD.seeds_for(bm, n, seed)
    out = []
    for i in range(len(seeds)):
        p = FD.cell(bm, seeds, i, cap_uv)
        if p is None:
            continue
        c = FD.centroid(p)
        p.transform(Matrix.Translation(-c))
        out.append((p, c))
    return out


def grow(points, pivots, normals, areas, target):
    """Which chunk each cut bit belongs to: about `target` chunks, each grown over
    bits that touch, and rather along a wall than round its corner. Bits touching
    nothing (rubble, a loose post) stay chunks of their own."""
    n = len(points)
    lo = np.array([p.min(axis=0) for p in points]) - TOUCH
    hi = np.array([p.max(axis=0) for p in points]) + TOUCH
    links = [[] for _ in range(n)]
    for a in range(n):
        for b in range(a + 1, n):
            if (lo[a] > hi[b]).any() or (lo[b] > hi[a]).any():
                continue
            d = np.linalg.norm(points[a][:, None] - points[b][None], axis=2)
            if d.min() <= TOUCH:
                cost = np.linalg.norm(pivots[a] - pivots[b]) \
                    * (1.0 + BEND * (1.0 - abs(float(normals[a] @ normals[b]))))
                links[a].append((b, cost))
                links[b].append((a, cost))

    def spread(best, owner, start):
        heap = [(0.0, start)]
        best[start], owner[start] = 0.0, start
        while heap:
            c, a = heapq.heappop(heap)
            if c > best[a]:
                continue
            for b, w in links[a]:
                if c + w < best[b]:
                    best[b], owner[b] = c + w, start
                    heapq.heappush(heap, (c + w, b))

    # One start in every group that hangs together, then the bit farthest from any
    # start, bigger bits first, until there are enough.
    best, owner = np.full(n, np.inf), np.full(n, -1)
    for a in np.argsort(-areas, kind="stable"):
        if owner[a] < 0:
            spread(best, owner, int(a))
    linked = sum(1 for a in set(owner.tolist()) if (owner == a).sum() > 1)
    for _ in range(max(0, target - linked)):
        a = int(np.argmax(best))
        if best[a] <= 0.0:
            break
        spread(best, owner, a)
    return owner


def chunky(pieces, target):
    """`pieces` joined into bigger chunks by grow(), and each chunk's own bits: a
    curved slab's hull would reach into its neighbours and be shot out of them, so
    it collides as its bits do."""
    pts, piv, nrm, area = [], [], [], []
    for bm, c in pieces:
        pts.append(np.array([tuple(v.co + c) for v in bm.verts]))
        piv.append(tuple(c))
        # Which way the bit's own skin faces; its cut faces (slot 2) do not count.
        skin = [f for f in bm.faces if f.material_index != 2] or list(bm.faces)
        ns = np.array([tuple(f.normal * f.calc_area()) for f in skin])
        _, _, axes = np.linalg.svd(ns, full_matrices=False)
        nrm.append(axes[0])
        area.append(sum(f.calc_area() for f in bm.faces))
    parts = []
    owner = grow(pts, np.array(piv), np.array(nrm), np.array(area), target)
    out = []
    for o in sorted(set(owner.tolist())):
        whole = bmesh.new()
        whole.from_mesh(_as_mesh(pieces[o]))
        for i in np.flatnonzero(owner == o):
            if i != o:
                whole.from_mesh(_as_mesh(pieces[i]))
        for me in [m for m in bpy.data.meshes if m.name.startswith("bit")]:
            bpy.data.meshes.remove(me)
        whole.normal_update()
        c = FD.centroid(whole)
        whole.transform(Matrix.Translation(-c))
        out.append((whole, c))
        parts.append([pieces[i] for i in np.flatnonzero(owner == o)])
    return out, parts


def _as_mesh(piece):
    me = bpy.data.meshes.new("bit")
    piece[0].to_mesh(me)
    me.transform(Matrix.Translation(piece[1]))
    return me


def still_standing(piece, pivot, tree):
    """Is this piece part of the mesh the game draws next?"""
    if tree is None:
        return False
    pts = [v.co + pivot for v in piece.verts]
    near = sum(1 for p in pts if tree.find_nearest(p, KEEP_DIST)[0] is not None)
    return near >= KEEP_SHARE * len(pts)


def buried(bm, pivot, scale, tree):
    """Does the convex hull of this piece, at `scale`, touch the tree's surface?"""
    h = bmesh.new()
    for v in bm.verts:
        h.verts.new(v.co * scale + pivot)
    bmesh.ops.convex_hull(h, input=h.verts)
    hit = bool(BVHTree.FromBMesh(h).overlap(tree))
    h.free()
    return hit


def yard_of(bm, mats):
    """The floor of the yard as one piece that never moves (the cut drops it), or
    None: without it the floor would vanish the instant the building breaks."""
    y = bm.copy()
    bmesh.ops.delete(y, geom=[f for f in y.faces if f.material_index >= len(mats)
                              or FD.slot_of(mats[f.material_index]) >= 0], context="FACES")
    if not y.faces:
        y.free()
        return None
    for f in y.faces:
        f.material_index = 3
    bmesh.ops.triangulate(y, faces=y.faces)
    c = FD.centroid(y)
    y.transform(Matrix.Translation(-c))
    return y, c


def simulate(pieces, parts, new_bm, style, rng, lo, hi, soft=0.0):
    """Offsets and turns [frame][piece] of the pieces, in cells. `soft` 0..1 thins
    the hulls (big slabs that start touching push each other off) and the launch."""
    full = PROXY * (1.0 - 0.45 * soft)
    world()
    size = max(hi - lo)
    ground = bmesh.new()
    bmesh.ops.create_cube(ground, size=1.0)
    ground.transform(Matrix.Diagonal((60, 60, 4, 1)))
    g = mesh_object("ground", ground, SCALE)
    g.location.z = (lo.z - 2.0) * SCALE        # a box collider sits on its own origin
    ground.free()
    rigid(g, "PASSIVE", "BOX").collision_collections = [k < 2 for k in range(20)]
    if new_bm is not None:
        rigid(mesh_object("standing", new_bm, SCALE), "PASSIVE", "MESH")
    last = bpy.context.scene.frame_end
    wall = BVHTree.FromBMesh(new_bm) if new_bm is not None else None
    ghosts = 0
    obs = []
    for i, (bm, pivot) in enumerate(pieces):
        # A hull that starts inside the standing mesh would be shot out of it:
        # shrink it until it is clear, else leave it out. A piece that would
        # lose much of itself that way keeps all of it and touches only the ground.
        hulls = []
        for part, at in parts[i]:
            proxy = full
            while wall is not None and proxy > 0.3 and buried(part, at, proxy, wall):
                proxy -= 0.13
            if proxy > 0.3:
                hulls.append((part, at, proxy))
        skin = lambda bits: sum(f.calc_area() for b in bits for f in b[0].faces)   # noqa: E731
        ghost = skin(hulls) < 0.7 * skin(parts[i])
        if ghost:
            hulls = [(part, at, full) for part, at in parts[i]]
        mass = max(0.05, sum(f.calc_area() for f in bm.faces) * SCALE)
        if len(hulls) == 1 and len(parts[i]) == 1:
            ob = mesh_object("p%03d" % i, bm, SCALE * hulls[0][2])
            rb = rigid(ob, "ACTIVE", "CONVEX_HULL", mass)
        else:
            ob = mesh_object("p%03d" % i, bm, SCALE)
            for part, at, proxy in hulls:
                kid = mesh_object("k%03d" % i, part, SCALE * proxy)
                kid.parent = ob
                kid.location = (at - pivot) * SCALE
                rigid(kid, "ACTIVE", "CONVEX_HULL")
            rb = rigid(ob, "ACTIVE", "COMPOUND", mass)
        ob.rotation_mode = "QUATERNION"
        if ghost:
            rb.collision_collections = [k == 1 for k in range(20)]
            ghosts += 1
        wait, v, w = release(style, pivot, lo, hi, rng)
        v, w = v * (1.0 - 0.6 * soft), w * (1.0 - 0.6 * soft)
        # A wide slab tilted where it lies would be pressed into the ground, which
        # throws it up when it is let go: tilt it less, and lift it clear.
        pts = np.array([tuple(p.co) for p in bm.verts])
        tilt = min(1.0, 0.9 / max(1e-6, np.linalg.norm(pts, axis=1).max())) if soft else 1.0
        w = w * tilt

        def clear(turn):
            if not soft:
                return Vector()
            z = (pts @ np.array(turn.to_matrix()).T)[:, 2].min()
            return Vector((0.0, 0.0, max(0.0, lo.z - (z + pivot.z))))
        f0 = min(last - 2, 1 + int(round(wait * FPS)))
        f1 = f0 + LAUNCH_FRAMES
        # Held, then carried at its launch speed, then let go: a body released
        # from a keyed move keeps that move's speed.
        dt = LAUNCH_FRAMES / FPS
        ob.location = pivot * SCALE
        ob.rotation_quaternion = Quaternion()
        for f in sorted({1, f0}):
            ob.keyframe_insert("location", frame=f)
            ob.keyframe_insert("rotation_quaternion", frame=f)
        at, turn = pivot, Quaternion()
        if style == "tear" and v.length > 1e-6 and f1 + WRENCH_FRAMES < last - 2:
            # Worked loose: a tug, half way back, a harder tug, and it comes away.
            pull = Vector((v.x, v.y, 0.0)) * 0.035
            for part, f in ((0.6, f0 + 2), (0.25, f0 + 4), (1.0, f0 + WRENCH_FRAMES)):
                at = pivot + pull * part
                turn = Quaternion(w.normalized(), 0.22 * tilt * part)
                at = at + clear(turn)
                ob.location = at * SCALE
                ob.rotation_quaternion = turn
                ob.keyframe_insert("location", frame=f)
                ob.keyframe_insert("rotation_quaternion", frame=f)
            f1 += WRENCH_FRAMES
        if w.length > 1e-6:
            turn = Quaternion(w.normalized(), w.length * dt) @ turn
            ob.rotation_quaternion = turn
        at = at + v * dt
        ob.location = (at + (clear(turn) if at.z < pivot.z + 1e-3 else Vector())) * SCALE
        ob.keyframe_insert("location", frame=f1)
        ob.keyframe_insert("rotation_quaternion", frame=f1)
        rb.kinematic = True
        rb.keyframe_insert("kinematic", frame=1)
        rb.kinematic = False
        rb.keyframe_insert("kinematic", frame=f1)
        obs.append(ob)
    linear_keys(obs)
    if ghosts:
        print("  %d of %d pieces fall through the standing mesh" % (ghosts, len(obs)))
    sc = bpy.context.scene
    off = np.zeros((last, len(obs), 3))
    rot = np.zeros((last, len(obs), 4))
    for f in range(1, last + 1):        # in order: each frame builds on the last
        sc.frame_set(f)
        dg = bpy.context.evaluated_depsgraph_get()
        for i, ob in enumerate(obs):
            m = ob.evaluated_get(dg).matrix_world
            off[f - 1, i] = m.translation / SCALE - pieces[i][1]
            q = m.to_quaternion().normalized()
            if f > 1 and np.dot(rot[f - 2, i], (q.w, q.x, q.y, q.z)) < 0:
                q.negate()              # the game blends frames: keep to the short way
            rot[f - 1, i] = (q.w, q.x, q.y, q.z)
    return off, rot, size


def linear_keys(obs):
    """Straight-line keys (the default eases, which would lose the launch speed)."""
    for ob in obs:
        act = ob.animation_data.action
        curves = getattr(act, "fcurves", None)
        if curves is None:              # Blender 5: curves live in a channelbag
            curves = [c for la in act.layers for st in la.strips
                      for bag in st.channelbags for c in bag.fcurves]
        for c in curves:
            if not c.data_path.endswith("kinematic"):
                for k in c.keyframe_points:
                    k.interpolation = "LINEAR"


def checks(pieces, off, rot, size, lo):
    """Numbers that say whether a run is sane before anyone looks at it."""
    low, moving, rest = 0.0, 0, []
    for i, (bm, pivot) in enumerate(pieces):
        q = Quaternion(rot[-1, i])
        base = pivot + Vector(off[-1, i])
        rest.append(round(max(0.0, min((q @ v.co + base).z for v in bm.verts) - lo.z), 4))
        low = min(low, min((q @ v.co + base).z for v in bm.verts) - lo.z)
        step = np.linalg.norm(off[-1, i] - off[-4, i]) * FPS / 3.0
        moving += step > 0.1
    speed = np.linalg.norm(np.diff(off, axis=0), axis=2) * FPS
    return {"deepest_below_ground": round(float(low), 3),
            "still_moving_at_end": int(moving),
            "top_speed_cells_s": round(float(speed.max()), 2),
            "farthest_cells": round(float(np.linalg.norm(off[-1, :, :2], axis=1).max()), 2),
            "highest_rise": round(float(off[:, :, 2].max()), 2),
            "building_size": round(float(size), 2),
            "rest": rest,
            "finite": bool(np.isfinite(off).all() and np.isfinite(rot).all())}


def sane(info, reach, high):
    return info["finite"] and info["deepest_below_ground"] > -DEEP \
        and info["top_speed_cells_s"] < FAST and info["farthest_cells"] < reach \
        and info["highest_rise"] < high


def rein_in(pieces, off, rot, lo, reach):
    """Shorten the path of a piece that goes too far or too fast, and lift one that
    sinks into the ground, both evenly along its way so neither shows as a jump."""
    for i, (bm, pivot) in enumerate(pieces):
        far = np.linalg.norm(off[:, i, :2], axis=1).max()
        fast = np.linalg.norm(np.diff(off[:, i], axis=0), axis=1).max() * FPS
        off[:, i, :2] *= min(1.0, 0.95 * reach / max(1e-6, far), 0.8 * FAST / max(1e-6, fast))
        pts = np.array([tuple(v.co) for v in bm.verts])
        for f in range(len(off)):
            m = np.array(Quaternion(rot[f, i]).to_matrix())
            low = (pts @ m.T)[:, 2].min() + pivot.z + off[f, i, 2] - lo.z
            off[f, i, 2] += max(0.0, -0.8 * DEEP - low)


def write(base, clip, group, pieces, off, rot, info):
    n = len(pieces)
    rest = info.pop("rest")
    # The joined, standing mesh with each vertex's piece in a second UV map.
    whole = bmesh.new()
    for i, (bm, pivot) in enumerate(pieces):
        uv2 = bm.loops.layers.uv.new("piece")
        for f in bm.faces:
            for l in f.loops:
                l[uv2].uv = ((i + 0.5) / n, 0.5)
        tmp = bpy.data.meshes.new("tmp")
        bm.to_mesh(tmp)
        tmp.transform(Matrix.Translation(pivot))
        whole.from_mesh(tmp)
        bpy.data.meshes.remove(tmp)
    ob = mesh_object(clip, whole)
    tris = sum(len(f.verts) - 2 for f in whole.faces)
    whole.free()
    for slot in ("tribe", "wood", "cap", "yard"):
        ob.data.materials.append(bpy.data.materials.get(slot) or bpy.data.materials.new(slot))
    bpy.ops.object.select_all(action="DESELECT")
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob
    bpy.ops.export_scene.gltf(filepath=base + ".glb", use_selection=True, export_format="GLB",
                              export_yup=True, export_texcoords=True, export_normals=True,
                              export_vertex_color="ACTIVE", export_materials="EXPORT",
                              export_image_format="NONE", export_animations=False)
    frames = off.shape[0]
    tex = np.zeros((frames * 2, n, 4), "<f2")
    for f in range(frames):
        for i in range(n):
            tex[2 * f, i, :3] = to_game(off[f, i])
            tex[2 * f + 1, i] = quat_game(Quaternion(rot[f, i]))
    tex.tofile(base + ".f16")
    doc = {"clip": clip, "group": group, "frames": frames, "fps": FPS, "pieces": n, "tris": tris,
           "pivots": [[round(x, 5) for x in to_game(p)] for _, p in pieces],
           "rest": rest, "checks": info}
    with open(base + ".json", "w") as fh:
        json.dump(doc, fh, indent=1)
    print("COLLAPSE %s pieces=%d tris=%d frames=%d bytes=%d %s"
          % (os.path.basename(base), n, tris, frames, tex.nbytes, json.dumps(info)))


def bounds(bm):
    a = np.array([tuple(v.co) for v in bm.verts])
    return Vector(a.min(axis=0)), Vector(a.max(axis=0))


def bake(out, name, k, clip):
    old, new, style = clips_of(name)[clip]
    first, stride = FD.SETS[name]
    FD.clear_scene()
    fin = FD.import_nodes(os.path.join(FD.MODELS, name + "_meshy.glb"))
    stg = FD.import_nodes(os.path.join(FD.MODELS, "%s_t%d_meshy_stages.glb" % (name, k)))
    src = dict(stg)
    src["f"] = fin["obj%03d" % (first + stride * k)]
    cap_uv = next((u for u in (FD.wood_uv_of(*src[s]) for s in ("d3", "d2", "d1", "d0")) if u),
                  Vector((0.5, 0.5)))
    for ob in list(bpy.data.objects):
        bpy.data.objects.remove(ob)
    full = FD.prepare(*src["f"], BUDGET)
    full_area = sum(f.calc_area() for f in full.faces)
    # Falls from and to the same stages are cut alike, so they share one mesh.
    group = "%s_%s" % (old, new or "gone")
    seed = zlib.crc32(("%s_t%d_%s" % (name, k, group)).encode())
    bm = full if old == "f" else FD.prepare(*src[old], BUDGET)
    lo, hi = bounds(bm)
    new_bm = FD.prepare(*src[new], BUDGET) if new else None
    tree = BVHTree.FromBMesh(new_bm) if new_bm else None
    every = cut(bm, seed, cap_uv, full_area, PIECES_STAGE if new else PIECES)
    pieces = [p for p in every if not still_standing(p[0], p[1], tree)]
    bits = len(pieces)
    parts = [[p] for p in pieces]
    if group in CHUNKS and pieces:
        pieces, parts = chunky(pieces, CHUNKS[group])
    print("CUT %s t%d %s: %d bits, %d break off, in %d chunks"
          % (name, k, clip, len(every), bits, len(pieces)))
    if not pieces:
        raise SystemExit("nothing breaks off in %s: KEEP_DIST is too large" % clip)
    # Two pieces that start pressed together can fling one of them away: roll again,
    # and if every roll has a stray, rein it in.
    reach = 10.0 if style == "burst" else 3.0
    high = 99.0 if style == "burst" else RISE
    for again in range(ROLLS):
        soft = max(0.0, (again - GENTLE + 1.0) / (ROLLS - GENTLE))
        off, rot, size = simulate(pieces, parts, new_bm, style, np.random.RandomState(seed + again), lo, hi,
                                  soft)
        info = checks(pieces, off, rot, size, lo)
        if sane(info, reach, high):
            break
    else:
        rein_in(pieces, off, rot, lo, reach)
        info = checks(pieces, off, rot, size, lo)
        info["reined_in"] = True
        if not sane(info, reach, high):
            i = int(np.argmax(off[:, :, 2].max(axis=0)))
            print("  rises: piece %d at %s frame %d" % (i, tuple(round(x, 2) for x in pieces[i][1]), int(np.argmax(off[:, i, 2]))))
            print("  STRAY %s" % json.dumps({k: v for k, v in info.items() if k != "rest"}))
            raise SystemExit("%s: a piece fell through the ground or was shot away: %s" % (clip, info))
    yard = None if new else yard_of(*src[old])
    if yard is not None:
        pieces.append(yard)
        info["rest"].append(0.0)
        off = np.concatenate([off, np.zeros((len(off), 1, 3))], axis=1)
        rot = np.concatenate([rot, np.tile((1.0, 0, 0, 0), (len(rot), 1, 1))], axis=1)
    write(os.path.join(out, "%s_t%d_%s" % (name, k, clip)), clip, group, pieces, off, rot, info)


def main():
    if not ARGV:
        raise SystemExit("usage: ... -- <out dir> [set] [tribe] [clip ...]")
    out = os.path.abspath(ARGV[0])
    os.makedirs(out, exist_ok=True)
    name = ARGV[1] if len(ARGV) > 1 else "dwelling1_small_tribes"
    tribes = range(4) if ARGV[2:3] == ["all"] else [int(ARGV[2]) if len(ARGV) > 2 else 0]
    for k in tribes:
        for clip in ARGV[3:] or list(clips_of(name)):
            t0 = time.time()
            bake(out, name, k, clip)
            print("  %.0f s" % (time.time() - t0), flush=True)


if __name__ == "__main__":
    main()
