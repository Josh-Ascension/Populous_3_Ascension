# ASCENSION BUILDING DEBRIS (OURS) - every Meshy building cut into chunks, so a
# building that shatters in the Ascension look throws pieces of ITSELF instead
# of the original's flat 1998 polygons. Our own asset: exempt from CLAUDE.md
# rule 3 for now; the script is checked in so the chunks can be rebuilt.
#
#   pip install bpy            # Blender as a Python module (5.3 here)
#   python3 tools/blender/fracture_debris.py              # every set, ~10 min
#   python3 tools/blender/fracture_debris.py temple_tribes dwelling1_small_tribes
#   (or: Blender --background --python tools/blender/fracture_debris.py -- <sets>)
#
# IN, per per-tribe set <set> and tribe k (render/AscensionModels.gd):
#   ascension_data/models/<set>_meshy.glb           node "objNNN" = tribe k's
#       finished building, in the game's model frame (fit_meshy_tribes.py)
#   ascension_data/models/<set>_t<k>_meshy_stages.glb  nodes c0..c3 / d0..d3,
#       its construction and damage stages (make_meshy_building_stages.py)
#   gamedata/models/models0-0.obj + _construct.json    the ORIGINAL model's faces,
#       only to COUNT them: a burst throws one piece per face, so that count is
#       how many chunks each stage is cut into.
#
# OUT:
#   ascension_data/models/debris/<set>_t<k>.scn   one node per chunk, named
#       "<stage>_<nnn>" (stage f = finished, c0..c3, d0..d3). Each node sits at
#       the chunk's own centroid (translation) and its mesh is centred on it, so
#       the runtime can spin it about that point. Written as a glb to a temp
#       directory, then packed by tools/ascension/pack_debris.gd (run with
#       $GODOT, default `godot`) into Godot's compressed vertex format - a
#       third of the glb's size. Surfaces carry slot NAMES only, no
#       materials - the runtime gives each the building's own material:
#         tribe  the building's faces (the finished material, or the stage's)
#         wood   the stage's wood material (char shade, no normal map)
#         cap    the cut faces: drawn with the wood material, UVs on the
#                building atlas's own brown wood patch, COLOR_0.r darkened
#   ascension_data/models/debris/debris.json      per "<set>_t<k>": the model
#       it replaces, and per stage the chunk count, triangle count and every
#       chunk's centroid in the game model frame (render/AscensionDebris.gd maps
#       engine pieces to chunks from these, deterministically, at load).
#
# THE CUT: the stage's mesh minus its yard floor is decimated to a budget, N
# seeds are spread over its surface by farthest-point sampling (N = the
# original's face count for that stage), and each seed's Voronoi cell is cut out
# with bisect planes against its neighbours, every cut capped where it closes a
# loop. Open shells (Meshy walls are often single sheets) simply stay open along
# a cut - the stage material is two-sided, so a cut wall never shows through.
# Everything is seeded by the set and stage name: a re-run writes the same
# chunks.
import sys, os

ARGS = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else sys.argv[1:]
if "bpy" not in sys.modules:
    sys.argv = sys.argv[:1]     # the bpy module parses argv as Blender's
import bpy, bmesh, json, math, zlib, time, tempfile, shutil, subprocess
import numpy as np
from mathutils import Vector, Matrix

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
MODELS = os.path.join(ROOT, "ascension_data", "models")
OUT = os.path.join(MODELS, "debris")
GLB_DIR = tempfile.mkdtemp(prefix="fracture_debris_")   # the glbs, until packed
GODOT = os.environ.get("GODOT", "godot")
OBJ = os.path.join(ROOT, "gamedata", "models", "models0-0.obj")
CONSTRUCT = os.path.join(ROOT, "gamedata", "models", "models0-0_construct.json")

# Every per-tribe set (render/AscensionModels.gd D1..D3_SETS, MESHY_TRIBE_SETS,
# TOWER_V2_SET): (first model, stride per tribe).
SETS = {
    "guardtower_tribes_v2": (117, 1), "boathut_tribes": (121, 1),
    "balloonhut_tribes": (125, 1), "spyhut_tribes": (129, 1),
    "temple_tribes": (133, 1), "firewarriorhut_tribes": (137, 1),
    "warriorhut_tribes": (141, 1),
}
for _v, _d in enumerate(("dwelling1", "dwelling2", "dwelling3")):
    for _s, _sz in enumerate(("small", "medium", "large")):
        SETS["%s_%s_tribes" % (_d, _sz)] = (145 + 12 * _v + _s, 3)

STAGES = ["f", "c0", "c1", "c2", "c3", "d0", "d1", "d2", "d3"]
# THE TRIANGLE BUDGET: a stage's outer surface is decimated to
# BUDGET_FRAC of its own triangles, clamped to [BUDGET_MIN, BUDGET_MAX] -
# a pristine dwelling (~9k tris) is ~580 tris before the cut; the cuts and caps
# bring its 75 chunks to ~4k. A burst is on screen for a few seconds as small tumbling pieces.
BUDGET_FRAC = 0.065
BUDGET_MIN = 120
BUDGET_MAX = 640
MIN_CHUNKS = 6
CAP_SHADE = 0.55          # COLOR_0.r on a cut face (pow 2.2 in the shader)
SAMPLES = 6000            # surface samples the seeds are chosen from


def original_face_counts():
    """model -> [all faces, faces drawn at stage 0..3] of the ORIGINAL model:
    every face that is not an attachment group or a pick face (ModelLoader
    `allm`), and of those the ones whose FACS +59 mask has bit s set - what
    the engine's burst throws for a building at stage s (burst_pick)."""
    cons = json.load(open(CONSTRUCT))["masks"]
    faces = {}
    obj = cur = mat = None
    fi = 0
    for line in open(OBJ):
        if line.startswith("o "):
            obj = cur = line.split()[1]
            fi = 0
        elif line.startswith("g "):
            cur = line.split()[1]
        elif line.startswith("usemtl "):
            mat = line.split()[1]
        elif line.startswith("f "):
            c = cons.get(obj, [])
            m = int(c[fi]) if fi < len(c) else 0
            fi += 1
            if cur.endswith("_attach") or mat == "pop_pick" or len(line.split()) < 4:
                continue
            faces.setdefault(obj, []).append(m)
    out = {}
    for o, ms in faces.items():
        out[o] = [len(ms)] + [sum(1 for m in ms if m & (1 << s)) for s in range(4)]
    return out


def clear_scene():
    for o in list(bpy.data.objects):
        bpy.data.objects.remove(o)
    for m in list(bpy.data.meshes):
        bpy.data.meshes.remove(m)
    for m in list(bpy.data.materials):
        bpy.data.materials.remove(m)
    for i in list(bpy.data.images):
        bpy.data.images.remove(i)


def import_nodes(path):
    """{node name: (bmesh in world space, [source material names])}."""
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=path)
    out = {}
    for o in set(bpy.data.objects) - before:
        if o.type != "MESH":
            continue
        bm = bmesh.new()
        bm.from_mesh(o.data)
        bm.transform(o.matrix_world)
        out[o.name] = (bm, [m.name if m else "" for m in o.data.materials])
    return out


def slot_of(mat_name):
    """The debris material slot a source material becomes: 0 tribe, 1 wood,
    -1 dropped (the yard floor lies on the ground and never flies)."""
    stem = mat_name.split(".")[0]
    if stem.endswith("_yard"):
        return -1
    if stem.endswith("_wood"):
        return 1
    return 0


def wood_uv_of(bm, mats):
    """The median UV of the wood-material loops: a texel on the building
    atlas's own brown patch (make_meshy_building_stages.py pick_wood_uv put
    every wood face there). None when the mesh has no wood faces."""
    uvl = bm.loops.layers.uv.active
    us = []
    for f in bm.faces:
        if f.material_index < len(mats) and slot_of(mats[f.material_index]) == 1:
            for l in f.loops:
                us.append(tuple(l[uvl].uv))
    if not us:
        return None
    a = np.array(us)
    return Vector((float(np.median(a[:, 0])), float(np.median(a[:, 1]))))


def prepare(bm, mats, budget):
    """A copy with the yard dropped, material indices remapped to the debris
    slots, a colour layer guaranteed, triangulated and decimated to `budget`."""
    bm = bm.copy()
    kill = [f for f in bm.faces
            if f.material_index >= len(mats) or slot_of(mats[f.material_index]) < 0]
    bmesh.ops.delete(bm, geom=kill, context="FACES")
    for f in bm.faces:
        f.material_index = slot_of(mats[f.material_index])
    if bm.loops.layers.float_color.get("Color") is None \
            and not bm.loops.layers.color.items() and not bm.loops.layers.float_color.items():
        col = bm.loops.layers.float_color.new("Color")
        for f in bm.faces:
            for l in f.loops:
                l[col] = (1.0, 1.0, 1.0, 1.0)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
    bmesh.ops.triangulate(bm, faces=bm.faces)
    # Collapse to the budget. Some meshes stall well above it (the collapse
    # refuses edges that would fold a face): then cluster vertices - merge all
    # within a growing distance, which turns small triangles degenerate - and
    # collapse again; as a last resort drop the smallest loose islands. A
    # chunk is a small tumbling piece: none of this shows.
    bm = decimate(bm, budget / float(max(1, len(bm.faces))))
    for dist in (0.01, 0.02, 0.035, 0.05, 0.08):
        if len(bm.faces) <= budget * 1.15:
            break
        bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=dist)
        bmesh.ops.dissolve_degenerate(bm, edges=bm.edges, dist=1e-6)
        bmesh.ops.triangulate(bm, faces=bm.faces)
        bm = decimate(bm, budget / float(max(1, len(bm.faces))))
    if len(bm.faces) > budget * 1.15:
        bm = drop_small_islands(bm, budget)
    return bm


def decimate(bm, ratio):
    if ratio >= 1.0:
        return bm
    me = bpy.data.meshes.new("dec")
    bm.to_mesh(me)
    bm.free()
    ob = bpy.data.objects.new("dec", me)
    bpy.context.scene.collection.objects.link(ob)
    mod = ob.modifiers.new("dec", "DECIMATE")
    mod.ratio = max(0.01, ratio)
    mod.use_collapse_triangulate = True
    dg = bpy.context.evaluated_depsgraph_get()
    ev = ob.evaluated_get(dg)
    out = bmesh.new()
    out.from_mesh(ev.to_mesh())
    ev.to_mesh_clear()
    bpy.data.objects.remove(ob)
    bpy.data.meshes.remove(me)
    bmesh.ops.triangulate(out, faces=out.faces)
    return out


def drop_small_islands(bm, budget):
    """Delete loose islands, smallest area first, until the mesh fits."""
    bm.faces.ensure_lookup_table()
    seen = set()
    islands = []
    for f0 in bm.faces:
        if f0.index in seen:
            continue
        stack, isl = [f0], []
        seen.add(f0.index)
        while stack:
            f = stack.pop()
            isl.append(f)
            for e in f.edges:
                for g in e.link_faces:
                    if g.index not in seen:
                        seen.add(g.index)
                        stack.append(g)
        islands.append((sum(f.calc_area() for f in isl), isl))
    islands.sort(key=lambda a: a[0])
    n = len(bm.faces)
    kill = []
    for area, isl in islands[:-1]:
        if n <= budget * 1.15:
            break
        kill.extend(isl)
        n -= len(isl)
    bmesh.ops.delete(bm, geom=kill, context="FACES")
    return bm


    return bm


def seeds_for(bm, n, seed):
    """N seeds on the surface: SAMPLES area-weighted points (seeded), then
    farthest-point sampling from the one nearest the centroid."""
    tris = [[v.co.copy() for v in f.verts] for f in bm.faces]
    if not tris:
        return []
    t = np.array([[tuple(v) for v in tr] for tr in tris])
    area = 0.5 * np.linalg.norm(np.cross(t[:, 1] - t[:, 0], t[:, 2] - t[:, 0]), axis=1)
    if area.sum() <= 0:
        return []
    rng = np.random.RandomState(seed)
    pick = rng.choice(len(t), size=SAMPLES, p=area / area.sum())
    r1 = np.sqrt(rng.rand(SAMPLES))[:, None]
    r2 = rng.rand(SAMPLES)[:, None]
    pts = (1 - r1) * t[pick, 0] + r1 * (1 - r2) * t[pick, 1] + r1 * r2 * t[pick, 2]
    first = int(np.argmin(np.linalg.norm(pts - pts.mean(axis=0), axis=1)))
    chosen = [first]
    d = np.linalg.norm(pts - pts[first], axis=1)
    for _ in range(min(n, SAMPLES) - 1):
        i = int(np.argmax(d))
        chosen.append(i)
        d = np.minimum(d, np.linalg.norm(pts - pts[i], axis=1))
    return [Vector(tuple(pts[i])) for i in chosen]


def cell(bm_src, seeds, i, cap_uv):
    """Seed i's Voronoi cell of the mesh, cuts capped. None if empty."""
    bm = bm_src.copy()
    uvl = bm.loops.layers.uv.active
    col = bm.loops.layers.float_color.get("Color") or \
        (bm.loops.layers.float_color.items()[0][1] if bm.loops.layers.float_color.items() else None)
    s = seeds[i]
    order = sorted((j for j in range(len(seeds)) if j != i), key=lambda j: (seeds[j] - s).length)
    for j in order:
        if not bm.verts:
            break
        nrm = seeds[j] - s
        if nrm.length < 1e-7:
            continue
        mid = (seeds[j] + s) * 0.5
        nrm.normalize()
        # this neighbour's plane only matters if part of the cell lies past it
        if max((v.co - mid).dot(nrm) for v in bm.verts) <= 1e-6:
            continue
        r = bmesh.ops.bisect_plane(bm, geom=bm.verts[:] + bm.edges[:] + bm.faces[:],
                                   dist=1e-6, plane_co=mid, plane_no=nrm, clear_outer=True)
        cut = [e for e in r["geom_cut"] if isinstance(e, bmesh.types.BMEdge) and e.is_valid
               and e.is_boundary]
        if cut:
            made = bmesh.ops.holes_fill(bm, edges=cut, sides=0)["faces"]
            for f in made:
                f.material_index = 2
                for l in f.loops:
                    if uvl is not None:
                        l[uvl].uv = cap_uv
                    if col is not None:
                        l[col] = (CAP_SHADE, 1.0, 1.0, 1.0)
    if not bm.faces:
        bm.free()
        return None
    bmesh.ops.triangulate(bm, faces=bm.faces)
    return bm


def centroid(bm):
    """Area-weighted centroid of the surface."""
    acc = Vector((0, 0, 0))
    tot = 0.0
    for f in bm.faces:
        a = f.calc_area()
        acc += f.calc_center_median() * a
        tot += a
    if tot <= 0:
        return sum((v.co for v in bm.verts), Vector()) / max(1, len(bm.verts))
    return acc / tot


def game(v):
    """Blender (Z up) -> the glTF / Godot model frame (Y up)."""
    return [round(v.x, 4), round(v.z, 4), round(-v.y, 4)]


def fracture_set(name, first, stride, counts, index):
    for k in range(4):
        model = "obj%03d" % (first + stride * k)
        fin_path = os.path.join(MODELS, name + "_meshy.glb")
        stg_path = os.path.join(MODELS, "%s_t%d_meshy_stages.glb" % (name, k))
        if not os.path.exists(fin_path) or not os.path.exists(stg_path):
            print("skip %s t%d: missing glb" % (name, k))
            continue
        clear_scene()
        mats = [bpy.data.materials.new(n) for n in ("tribe", "wood", "cap")]
        fin = import_nodes(fin_path)
        stg = import_nodes(stg_path)
        if model not in fin:
            print("skip %s t%d: no node %s" % (name, k, model))
            continue
        src = {"f": fin[model]}
        for st in STAGES[1:]:
            if st in stg:
                src[st] = stg[st]
        # one wood texel for every stage's caps, finished included
        cap_uv = None
        for st in ("d3", "d2", "d1", "d0", "c3"):
            if st in src:
                cap_uv = wood_uv_of(*src[st])
                if cap_uv is not None:
                    break
        cap_uv = cap_uv or Vector((0.5, 0.5))
        for o in list(bpy.data.objects):
            bpy.data.objects.remove(o)
        cnt = counts.get(model, [0, 0, 0, 0, 0])
        entry = {"model": model, "cap_uv": [round(cap_uv.x, 4), round(cap_uv.y, 4)],
                 "stages": {}}
        made = []
        for st, (bm0, smats) in src.items():
            n_src = len(bm0.faces)
            budget = int(min(BUDGET_MAX, max(BUDGET_MIN, n_src * BUDGET_FRAC)))
            bm = prepare(bm0, smats, budget)
            n_chunks = cnt[0] if st == "f" else cnt[1 + int(st[1])]
            n_chunks = max(MIN_CHUNKS, n_chunks)
            seeds = seeds_for(bm, n_chunks, zlib.crc32(("%s_t%d_%s" % (name, k, st)).encode()))
            cents, tris = [], 0
            for i in range(len(seeds)):
                c = cell(bm, seeds, i, cap_uv)
                if c is None:
                    continue
                ctr = centroid(c)
                c.transform(Matrix.Translation(-ctr))
                me = bpy.data.meshes.new("%s_%03d" % (st, len(cents)))
                c.to_mesh(me)
                c.free()
                for m in mats:
                    me.materials.append(m)
                if me.color_attributes:
                    me.color_attributes.active_color_index = 0
                    me.color_attributes.render_color_index = 0
                ob = bpy.data.objects.new(me.name, me)
                ob.location = ctr
                bpy.context.scene.collection.objects.link(ob)
                made.append(ob)
                cents.append(game(ctr))
                tris += len(me.polygons)
            bm.free()
            entry["stages"][st] = {"chunks": len(cents), "tris": tris,
                                   "src_tris": n_src, "centres": cents}
            print("  %s t%d %-2s src %5d -> %3d chunks %5d tris (original faces %d)"
                  % (name, k, st, n_src, len(cents), tris, n_chunks))
        for bm0, _ in list(fin.values()) + list(stg.values()):
            bm0.free()
        bpy.ops.object.select_all(action="DESELECT")
        for ob in made:
            ob.select_set(True)
        out = os.path.join(GLB_DIR, "%s_t%d.glb" % (name, k))
        bpy.ops.export_scene.gltf(filepath=out, use_selection=True, export_format="GLB",
                                  export_yup=True, export_apply=False, export_texcoords=True,
                                  export_normals=True, export_tangents=False,
                                  export_vertex_color="ACTIVE", export_all_vertex_colors=False,
                                  export_active_vertex_color_when_no_material=True,
                                  export_materials="EXPORT", export_image_format="NONE",
                                  export_animations=False, export_skins=False,
                                  export_morph=False, export_extras=False)
        index["%s_t%d" % (name, k)] = entry


def main():
    os.makedirs(OUT, exist_ok=True)
    counts = original_face_counts()
    idx_path = os.path.join(OUT, "debris.json")
    sets = json.load(open(idx_path)).get("sets", {}) if os.path.exists(idx_path) else {}
    want = ARGS or list(SETS)
    t0 = time.time()
    for name in want:
        first, stride = SETS[name]
        fracture_set(name, first, stride, counts, sets)
        print("%s done, %.0f s" % (name, time.time() - t0))
    doc = {"source": "tools/blender/fracture_debris.py",
           "frame": "game model frame (Y up, mirrored like ModelLoader), cells",
           "stages": STAGES, "sets": {k: sets[k] for k in sorted(sets)}}
    with open(idx_path, "w") as f:
        json.dump(doc, f, indent=1)
    # glb -> compressed .scn (tools/ascension/pack_debris.gd)
    r = subprocess.run([GODOT, "--headless", "--path", ROOT, "--script",
                        "res://tools/ascension/pack_debris.gd", "--", GLB_DIR], text=True,
                       capture_output=True, timeout=1800)
    print("\n".join(l for l in r.stdout.splitlines() if l.startswith("PACK")))
    shutil.rmtree(GLB_DIR, ignore_errors=True)
    if r.returncode != 0 or "PACK_DEBRIS" not in r.stdout:
        print(r.stderr[-3000:])
        sys.exit("pack_debris failed")


if __name__ == "__main__":     # sim_collapse.py imports the cutting functions
    main()
