# Measure the draw-only ATTACHMENT POINTS of Ascension models from their
# geometry, and write each glb's sidecar `<glb>.anchors.json` (OURS;
# docs/ascension/README.md "Attachment points", render/ModelAnchors.gd).
#
# A sidecar holds, per node (= the original model the node stands for), points
# in that node's MESH frame: the game frame the glb is exported in (mirrored
# like ModelLoader's mesh, x/z centred, base y = 0, one unit = one cell). The
# renderer reads a key when it draws the Ascension model and falls back to the
# original's decoded point for any key that is missing; the Faithful look never
# reads them and the simulation never sees them.
#
# Keys written here (every value comes from a ray cast against the model):
#   occupant  guard towers: the lookout FLOOR under the pod's centre - where the
#             tower man's feet go (decoded: SHAPES marker 1, 1.875 cells up).
#   riders    vehicles: one point per decoded seat slot - the rider's FEET.
#             The seat keeps the decoded seat's x/z (Vehicles.SEATS) unless a
#             sail or boom stands there, in which case it moves to the mirror
#             side; its height puts the basket or gunwale RIM at RIM_AT of a
#             rider's height (head and shoulders above it), but never below
#             the floor the ray finds there.
#   flames    the firewarrior hut: one entry per gate torch, {"from": the
#             original torch's foot (its ANIBL-92 fire panels, centre x/z and
#             lowest y), "at": where that foot goes on the Meshy model - the
#             cap of the gate post standing at the original torch's place,
#             plus the original's own gap between post top and flame foot}.
#   door      the huts (dwellings, boat house, temple, warrior and spy huts): the
#             centre of the doorway on the ground at the wall's front surface,
#             with `door_width`, found as the run of columns a ray along -y runs
#             well past the wall (a hole), nearest the original's door. The edit
#             that opens the closed doors is edit_meshy_hut_doors.py.
#   popup     buildings: the model's TOP SURFACE straight above the original's
#             popup point (BuildingSmoke.attach_local with the building's
#             attach slot), so the info popup sits on the Meshy roof rather
#             than in the air above it or inside it.
#
# Run (Blender 5.0.1, a few seconds):
#   /Applications/Blender.app/Contents/MacOS/Blender --background \
#       --python tools/blender/measure_anchors.py
# after any edit of the glbs below (tools/blender/edit_meshy_towers.py etc.).
import bpy, json, math, os, subprocess, sys, tempfile
from mathutils import Vector
from mathutils.bvhtree import BVHTree

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
MODELS = os.path.join(ROOT, "ascension_data/models")
SMOKE = json.load(open(os.path.join(ROOT, "gamedata/smoke/smoke.json")))

RIDER_H = 0.55        # a rider's drawn height in cells: the sprite's 0.5 wu,
                      # the 3D units' ~0.58 (docs/ascension/units.md)
RIM_AT = 0.62         # the rim at this fraction of his height: chest height
# Vehicles.SEATS (vehicles.md 3.5): {side, fore, up} in engine units; node-local
# x = -side/512 (the mirrored frame), z = fore/512
SEATS = {"boat": [(-40, -128, 48), (-40, -64, 48), (-40, -16, 48), (-40, 64, 48), (-40, 128, 48)],
         "balloon": [(0, -64, 60), (0, 64, 60)]}


def G(x, y, z):
    """game (x, y, z) -> Blender (x, -z, y)"""
    return Vector((x, -z, y))


def load(glb):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=glb)
    dg = bpy.context.evaluated_depsgraph_get()
    return {o.name: BVHTree.FromObject(o, dg) for o in bpy.context.scene.objects if o.type == "MESH"}


def down(bvh, x, z, top):
    """height of the first surface under (x, top, z), or None"""
    loc, n, i, d = bvh.ray_cast(G(x, top, z), Vector((0, 0, -1)))
    return loc.z if loc else None


def r3(v):
    return [round(float(c), 4) for c in v]


def popup_point(bvh, model):
    row = next((b for b in SMOKE["buildings"] if b["model"] == model), None)
    slot = row["attach_slot"] if row else 0
    cells = SMOKE["models"].get(model, {}).get("attach_cells", [None])[0]
    if not cells or slot >= len(cells) or cells[slot] is None or cells[slot][1] == 0:
        return None
    # attach_local: the engine's model frame, x negated into the mesh frame (the
    # per-tribe correction of slots 0..2 is zero at orientation 0 for blue and
    # moves x/z only; the top is re-measured here anyway)
    x, z = -cells[slot][0], cells[slot][2]
    h = down(bvh, x, z, 10.0)
    return None if h is None else [x, h, z]


def vehicle(out, file, node, seats, kind):
    glb = os.path.join(MODELS, file)
    bvh = load(glb)[node]
    riders = []
    for side, fore, up in seats:
        x, z = -side / 512.0, fore / 512.0
        # the floor under the seat, on the decoded side and its mirror: a sail
        # or boom over the deck reads HIGHER than the deck, so the lower one
        # is the deck (rays from just under the envelope / over the gunwale)
        cands = [(xx, down(bvh, xx, z, 0.62)) for xx in ((x, -x) if x != 0.0 else (x,))]
        cands = [c for c in cands if c[1] is not None]
        xx, floor = min(cands, key=lambda c: (round(c[1], 2), c[0] != x))
        # the rim at this seat. A BASKET (nothing but ropes above it): the
        # highest surface across the side axis. A HULL (a sail and boom over
        # the deck): its OUTERMOST surface on each side, the gunwale, averaged.
        # A hit at the start height is a rope or the sail running up through
        # it, not the rim.
        rims = []
        for sgn in (1, -1):
            for k in range(60, 0, -1):
                h = down(bvh, sgn * k * 0.01, z, 0.62)
                if h is not None and h < 0.60:
                    rims.append(h)
                    if kind == "hull":
                        break
        rim = (sum(rims) / len(rims)) if kind == "hull" else max(rims)
        feet = max(floor, rim - RIM_AT * RIDER_H)
        riders.append(r3((xx, feet, z)))
        print("ANCHORS %s seat side %d fore %d: x %.3f (%s) floor %.3f rim %.3f feet %.3f" % (
            node, side, fore, xx, "decoded" if xx == x else "mirrored: a sail or boom over the decoded x",
            floor, rim, feet))
    out[glb] = {node: {"riders": riders}}


def torch_feet(model):
    """the original's gate torches: cluster its ANIBL-92 panels by side"""
    with tempfile.TemporaryDirectory() as td:
        fj = os.path.join(td, "f.json")
        subprocess.run(["python3",
                        os.path.join(ROOT, "tools/blender/export_reference.py"), "--faces", fj, model],
                       check=True, capture_output=True)
        faces = json.load(open(fj))["models"][model]
    groups = {}
    for f in faces:
        xs = [p[0] for p in f["p"]]
        if f["mat"].startswith("pop_anim_92"):
            g = groups.setdefault(1 if sum(xs) > 0 else -1, [])
            g.extend(f["p"])
    out = []
    for s, ps in sorted(groups.items()):
        cx = sum(p[0] for p in ps) / len(ps)
        cz = sum(p[2] for p in ps) / len(ps)
        fy = min(p[1] for p in ps)
        # the original's gate post under it: the faces standing on the ground
        # within 0.35 of the torch's centre (the post's four sides); its top
        top = 0.0
        for f in faces:
            ys = [p[1] for p in f["p"]]
            if f["mat"].startswith("pop_anim") or min(ys) > 0.01:
                continue
            fcx = sum(p[0] for p in f["p"]) / len(f["p"])
            fcz = sum(p[2] for p in f["p"]) / len(f["p"])
            if math.hypot(fcx - cx, fcz - cz) < 0.35:
                top = max(top, max(ys))
        out.append(((cx, fy, cz), top))
    return out


def post_cap(bvh, cx, cz):
    """the Meshy gate post at (cx, cz): its centre and cap height - the median
    height of the post's footprint (the flag poles and banners that rise from
    it are a few texels and leave the median alone)"""
    pts = []
    for i in range(-15, 16):
        for j in range(-15, 16):
            x, z = cx + i * 0.02, cz + j * 0.02
            if math.hypot(x - cx, z - cz) > 0.30:
                continue
            h = down(bvh, x, z, 10.0)
            if h is not None and h > 0.3:
                pts.append((x, z, h))
    hs = sorted(p[2] for p in pts)
    return (sum(p[0] for p in pts) / len(pts), hs[len(hs) // 2], sum(p[1] for p in pts) / len(pts))


def firewarrior_huts(out):
    glb = os.path.join(MODELS, "firewarriorhut_tribes_meshy.glb")
    nodes = {}
    for name, bvh in sorted(load(glb).items()):
        flames = []
        for (fx, fy, fz), post_top in torch_feet(name):
            px, cap, pz = post_cap(bvh, fx, fz)
            at = (px, cap + (fy - post_top), pz)
            flames.append({"from": r3((fx, fy, fz)), "at": r3(at)})
            print("ANCHORS %s torch from (%.3f,%.3f,%.3f) post top %.3f -> post (%.3f,%.3f) cap %.3f at y %.3f" % (
                name, fx, fy, fz, post_top, px, pz, cap, at[1]))
        nodes[name] = {"flames": flames}
        p = popup_point(bvh, name)
        if p:
            nodes[name]["popup"] = r3(p)
    out[glb] = nodes


TEMPLE_OFF = 0.09       # OURS: a flame's centre stands this far out from our wall
TEMPLE_TURN = 20        # OURS: ...and may slide this many degrees round it, off an awning


def temples(out):
    """`flames` for the four temples: the original burns four torches against its
    walls (two crossed pairs of ANIBL-92 panels each). Ours has rounder, wider
    walls, so each keeps its height and moves out to stand just clear of ours, sliding
    a little round it where a post or an awning is in the way."""
    glb = os.path.join(MODELS, "temple_tribes_meshy.glb")
    bvhs = load(glb)
    nodes = out.setdefault(glb, {})
    names = sorted(bvhs)
    with tempfile.TemporaryDirectory() as td:
        fj = os.path.join(td, "f.json")
        subprocess.run(["python3", os.path.join(ROOT, "tools/blender/export_reference.py"), "--faces", fj]
                       + names, check=True, capture_output=True)
        models = json.load(open(fj))["models"]
    for name in names:
        groups = {}
        for f in models[name]:
            if f["mat"].startswith("pop_anim_92"):
                n = len(f["p"])
                c = (sum(p[0] for p in f["p"]) / n, sum(p[2] for p in f["p"]) / n)
                groups.setdefault((c[0] > 0, c[1] > 0), []).extend(f["p"])
        flames = []
        for _, ps in sorted(groups.items()):
            fx, fz = sum(p[0] for p in ps) / len(ps), sum(p[2] for p in ps) / len(ps)
            fy, top = min(p[1] for p in ps), max(p[1] for p in ps)
            r = math.hypot(fx, fz)
            best = None
            for deg in range(-TEMPLE_TURN, TEMPLE_TURN + 1, 2):
                t = math.atan2(fx, fz) + math.radians(deg)
                reach = 0.0
                for i in range(4):
                    y = fy + (top - fy) * i / 4.0
                    a, b = G(math.sin(t) * 4.0, y, math.cos(t) * 4.0), G(0.0, y, 0.0)
                    loc, nrm, fi, d = bvhs[name].ray_cast(a, (b - a).normalized())
                    if loc is not None:
                        reach = max(reach, 4.0 - d)
                # a turn has to earn its place: 0.01 of reach per degree
                score = reach + 0.01 * abs(deg)
                if reach > 0.0 and (best is None or score < best[0]):
                    best = (score, reach + TEMPLE_OFF, t, deg)
            _, at, t, deg = best
            flames.append({"from": r3((fx, fy, fz)), "at": r3((math.sin(t) * at, fy, math.cos(t) * at))})
            print("ANCHORS %s wall torch (%.3f,%.3f,%.3f) r %.3f -> r %.3f, turned %d deg" % (
                name, fx, fy, fz, r, at, deg))
        nodes.setdefault(name, {})["flames"] = flames


def roof_front_y(bvh, bb_x, bb_y, H, yard):
    """front (Blender +y) edge of the roof: the 99th-percentile y of top-down hits
    above 35% of the height (dwellings: inside the central 62% of the yard's box)"""
    ys = []
    for i in range(-int(bb_x / 0.05), int(bb_x / 0.05) + 1):
        x = i * 0.05
        if yard and abs(x) > 0.62 * bb_x:
            continue
        for j in range(-int(bb_y / 0.05), int(bb_y / 0.05) + 1):
            y = j * 0.05
            if yard and abs(y) > 0.62 * bb_y:
                continue
            loc, n, fi, d = bvh.ray_cast(Vector((x, y, 9.0)), Vector((0, 0, -1)))
            if loc is not None and loc.z > 0.35 * H and n.z > 0.4:
                ys.append(y)
    ys.sort()
    return ys[min(len(ys) - 1, int(0.99 * len(ys)))]


# where each dwelling-1 door was read off (the original's doorway tile (1,21), as
# the mesh x; every other hut: 0): the search for the opening starts here
DOOR_PRIOR = {k: 0.36 for k in range(145, 157)}
DOOR_SETS = ("dwelling1_small", "dwelling1_medium", "dwelling1_large", "dwelling2_small", "dwelling2_medium",
             "dwelling2_large", "dwelling3_small", "dwelling3_medium", "dwelling3_large", "boathut", "temple",
             "warriorhut", "spyhut")
DOOR_OPEN = 0.28        # a ray through the door runs this much further than past the wall beside it


def hut_doors(out):
    """`door` for every hut: the centre of the doorway, on the ground, at the wall's
    front surface (mesh frame), and `door_width`. The opening is the run of columns,
    nearest the original's door, where a ray along -y at z 0.2 / 0.3 / 0.4 runs more
    than DOOR_OPEN further than the wall beside it (a hole); a model with no such run
    gets no `door` and the renderer falls back to the decoded point."""
    for setname in DOOR_SETS:
        glb = os.path.join(MODELS, setname + "_tribes_meshy.glb")
        bvhs = load(glb)
        nodes = out.setdefault(glb, {})
        for name, bvh in sorted(bvhs.items()):
            k = int(name[3:])
            co = [v.co for v in bpy.data.objects[name].data.vertices]
            bx = max(abs(c.x) for c in co)
            by = max(abs(c.y) for c in co)
            H = max(c.z for c in co)
            ys = roof_front_y(bvh, bx, by, H, setname.startswith("dwelling")) + 0.10
            prior = DOOR_PRIOR.get(k, 0.0)
            xs = [prior - 0.9 + i * 0.02 for i in range(91)]
            D = []
            for x in xs:
                hits = []
                for z in (0.2, 0.3, 0.4):
                    loc, n, fi, d = bvh.ray_cast(Vector((x, ys, z)), Vector((0, -1, 0)))
                    hits.append(ys - loc.y if loc else 9.0)
                D.append(sorted(hits)[1])
            base = sorted(d for d, x in zip(D, xs) if abs(x - prior) < 0.7)[int(0.2 * 70)]
            runs, cur = [], []
            for x, d in zip(xs, D):
                if d - base > DOOR_OPEN:
                    cur.append(x)
                elif cur:
                    runs.append(cur)
                    cur = []
            if cur:
                runs.append(cur)
            runs = [r for r in runs if 0.10 <= r[-1] - r[0] + 0.02 <= 1.0 and abs((r[0] + r[-1]) / 2 - prior) < 0.55]
            if not runs:
                print("ANCHORS %s no open doorway found (prior %.2f)" % (name, prior))
                continue
            run = min(runs, key=lambda r: abs((r[0] + r[-1]) / 2 - prior))
            cx = (run[0] + run[-1]) / 2
            side = []
            for x in (run[0] - 0.06, run[-1] + 0.06):
                loc, n, fi, d = bvh.ray_cast(Vector((x, ys, 0.3)), Vector((0, -1, 0)))
                if loc:
                    side.append(loc.y)
            yf = sum(side) / len(side) if side else ys - base
            nodes.setdefault(name, {})["door"] = r3((cx, 0.0, -yf))
            nodes[name]["door_width"] = round(run[-1] - run[0] + 0.02, 3)
            print("ANCHORS %s door x %.3f width %.2f front z %.3f" % (name, cx, run[-1] - run[0] + 0.02, -yf))


def guard_towers_v2(out):
    """The REMADE towers (guardtower_tribes_v2, make_towers_v2.py). Their lookouts are
    real open windows, so no pit is cut: the pod's slab (floor ~1.86) is left as it
    is and the tower man's feet go BELOW its top, so that her head tops out at the
    window's head and the slab hides her legs (the v1 towers' hand-lowered
    anchors do the same). The window head: rays from outside at every 15 degrees
    toward the axis over heights 1.85..2.30 (step 0.01); a ray that reaches the
    axis region (first hit within 0.3 of it, or none) is open there; the head is
    the median top of each azimuth's tallest open run (>= 0.15). Occupant y =
    head - MAN_V2 (her 0.55 drawn height plus 0.02). A tribe whose node is a v1
    fallback copies the v1 set's anchors unchanged."""
    glb = os.path.join(MODELS, "guardtower_tribes_v2_meshy.glb")
    info = json.load(open(glb[:-4] + ".json"))
    v1 = {}     # the v1 set (and its anchors) was removed 2026-11-28; no tribe falls back now
    nodes = {}
    for name, bvh in sorted(load(glb).items()):
        if name in info.get("fallback", {}):
            nodes[name] = dict(v1[name])   # unreachable while "fallback" is empty
            print("ANCHORS %s falls back to v1: %s" % (name, nodes[name]))
            continue
        tops = []
        for az in range(0, 360, 15):
            a = math.radians(az)
            d = Vector((-math.cos(a), -math.sin(a), 0))
            runs, cur = [], None
            for k in range(185, 231):
                h = k * 0.01
                loc, n, i, dist = bvh.ray_cast(Vector((math.cos(a) * 1.6, math.sin(a) * 1.6, h)), d)
                op = loc is None or math.hypot(loc.x, loc.y) < 0.3
                if op and cur is None:
                    cur = h
                if not op and cur is not None:
                    runs.append((cur, h))
                    cur = None
            if cur is not None:
                runs.append((cur, 2.31))
            runs = [r for r in runs if r[1] - r[0] >= 0.15]
            if runs:
                tops.append(max(runs, key=lambda r: r[1] - r[0])[1])
        tops.sort()
        head = tops[len(tops) // 2]
        nodes[name] = {"occupant": r3((0.0, head - (RIDER_H + 0.02), 0.0))}
        if name == "obj117":
            # The BLUE pod is the widest (radius 0.86 against 0.74) with the
            # lowest windows (ceiling 2.2), so the rule above seats him with
            # only his crown above the slab and the lattice hides the rest:
            # raised 0.10 (his head tops out under the roof) and drawn
            # "occupant_pull" cells toward the camera (Main._place_tower_occupant).
            # The v1 sidecar's obj117 carries a pull of 0.6 (hand-edited).
            nodes[name]["occupant"][1] = 1.69
            nodes[name]["occupant_pull"] = 0.45
        else:
            # Red, yellow and green had the same fault at a smaller scale (the
            # warrior near-invisible behind the lattice from the default
            # camera): seat raised 0.10 over the rule, same pull as blue.
            nodes[name]["occupant"][1] = r3((0.0, nodes[name]["occupant"][1] + 0.10, 0.0))[1]
            nodes[name]["occupant_pull"] = 0.45
        p = popup_point(bvh, name)
        if p:
            nodes[name]["popup"] = r3(p)
        print("ANCHORS %s window head %.3f (%d azimuths open) -> occupant y %.3f popup %s" % (
            name, head, len(tops), nodes[name]["occupant"][1], nodes[name].get("popup")))
    out[glb] = nodes


def main():
    out = {}
    if os.environ.get("ANCHORS_ONLY") == "towers_v2":
        guard_towers_v2(out)
    elif os.environ.get("ANCHORS_ONLY") == "temples":
        glb = os.path.join(MODELS, "temple_tribes_meshy.glb")
        out[glb] = json.load(open(glb[:-4] + ".anchors.json"))["nodes"]      # the doors stay
        temples(out)
    else:
        guard_towers_v2(out)
        firewarrior_huts(out)
        hut_doors(out)
        temples(out)
        vehicle(out, "balloon_v3_meshy.glb", "obj182", SEATS["balloon"], "basket")
        vehicle(out, "boat_v2_meshy.glb", "obj181", SEATS["boat"], "hull")
    for glb, nodes in out.items():
        path = glb[:-4] + ".anchors.json"
        json.dump({"source": "tools/blender/measure_anchors.py",
                   "frame": "mesh frame of each node: game axes, mirrored like ModelLoader, base y 0, cells",
                   "nodes": nodes}, open(path, "w"), indent=1)
        print("ANCHORS wrote", os.path.relpath(path, ROOT))


main()
