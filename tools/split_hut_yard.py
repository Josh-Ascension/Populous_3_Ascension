#!/usr/bin/env python3
"""Split the baked YARD FLOOR out of the Ascension Meshy huts (OURS, rule 3 exempt).

The original game's huts have no ground faces: the yard inside the fence IS the
terrain, which the engine darkens under every finished building
(docs/engine/decodes/hut_yard_shadow.md). Our Meshy huts instead carry a floor
slab baked into the model (a few hundred near-horizontal triangles a hair above
y = 0, sharing the tribe atlas with everything else), which hides that
darkening. Some models (several green and yellow ones) were generated with no
floor at all, and that is the look `hut_yard=none` reproduces everywhere.

This script gives the floor its OWN glTF PRIMITIVE and MATERIAL so the loader
(render/AscensionModels.gd, Settings.hut_yard) can hide or tint it live:

  primitive 0..n   the model, materials <set>_t<k>_tribe / _wood   (unchanged)
  last primitive   the floor,  material  <set>_t<k>_tribe_yard

The yard material is a copy of the tribe material (same texture), so
hut_yard=floor looks exactly as before. A triangle is FLOOR when it is nearly
horizontal (|normal.y| > FLAT) and at the ground (highest vertex y < YARD_Y
world units; 1 unit = 1 cell, a hut is ~1.5 high), which takes both faces of
the slab. Posts, vertical slab edges and props stay in the main primitive.

  python3 tools/split_hut_yard.py            report what would be split
  python3 tools/split_hut_yard.py --apply    rewrite the glbs in place
  python3 tools/split_hut_yard.py --revert   merge every floor back

The balloon and boat huts (sheet_floor) keep their decks, ramps and slipway: the
yard there is only the ground-level sheet, found by edge-connected islands of at
least SHEET_MIN units^2, minus the boat hut's slipway corridor, and not at all on
the blue balloon hut, whose planked deck lies on the ground. The guard towers, the
Vault and the props are not split (their pad is wholly under the plinth).

Idempotent (an already split file is merged and re-split), so it runs after
tools/regrade_hut_wood.py in any order:
  regrade_hut_wood.py --apply [--buildings]  ->  split_hut_yard.py --apply
The floor primitive indexes the SAME vertex accessors as the main one (only an
index list is added), so files grow by a few KB (the tests cap a set at 6 MB).
"""
import json, os, re, struct, sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
MODELS = os.path.join(HERE, "..", "ascension_data", "models")

FLAT = 0.8          # |normal.y| above this = a horizontal face
YARD_Y = 0.06       # highest vertex below this = at ground level
LOW_Y = 0.30        # raised-pad floors are searched for below this height
BAND = 0.02         # height band width for the sheet search
SHEET_AREA = 1.0    # world units^2 of near-horizontal faces in one band that make a sheet

# The buildings whose flat low faces are NOT all yard (their own DECKS, ramps and
# slipways share the height band), found by connectivity instead of height alone:
# the yard is a big connected sheet of ground-level faces; decks stand on stilts
# (>= 0.3 up), and ramps, stairs, rungs and landings are small islands of faces or
# sit in a corridor. See sheet_floor().
SHEET_MIN = 0.9     # world units^2: a connected ground sheet below this is a tread, a pad, a cap
SHEET_Y = 0.12      # highest vertex of a ground-sheet face
# boat hut: the slipway runs along +z out of the door; its landing is fused to the
# yard sheet by the rails, so the faces in the corridor |x| < SLIP_X beyond the
# per-tribe z where the landing starts are the slipway, not yard (blue, red, yellow, green)
# tribes whose ground-level sheet IS the deck (the blue balloon hut's wooden octagon
# floor is the planked deck itself, 0.06 thick, on the ground; the other three stand
# their deck 0.4+ up on stilts and only a hidden ground slab lies beneath): not split
DECK_ON_GROUND = {"balloonhut_tribes": [0]}
SLIP_X = 0.42
SLIP_Z = {"boathut_tribes": [0.05, -0.28, -0.30, 0.40]}

# LOOSE PIECES OF FLOOR the height rule misses: scraps that tilt or stand a little
# proud of the slab, so with the floor hidden they were left behind as sheets, thin
# poles and hairlines lying in the yard (docs/ascension/README.md "Loose pieces in
# the yards"). Per set and tribe, polygons in the (x, z) plan, door side at -z: a
# triangle whose centre is inside one and whose highest vertex is below LOOSE_Y is
# floor, at any slope. Read off a plan of each model, clear of fences and walls; the
# same polygons serve the construction and damage stages, which share the frame.
LOOSE_Y = 0.25


def _box(x0, z0, x1, z1):
    return [(x0, z0), (x1, z0), (x1, z1), (x0, z1)]


LOOSE = {
    "warriorhut_tribes": {
        1: [[(-0.56, 0.08), (-0.45, 0.12), (0.47, -1.13), (0.37, -1.18)],
            _box(-0.40, -1.52, 0.38, -1.20)],
        3: [_box(-0.30, -1.52, 0.46, -1.36)]},
    "firewarriorhut_tribes": {
        1: [_box(-0.45, -1.62, 0.45, -1.52)],
        2: [_box(-0.48, -1.82, 0.48, -1.74)],
        3: [_box(-0.42, -1.76, 0.33, -1.36), _box(0.60, -1.32, 0.80, -1.08),
            _box(-1.32, 0.00, -0.92, 0.68), _box(-0.90, 0.48, -0.53, 0.86),
            _box(0.42, 0.50, 0.93, 1.12), _box(0.90, 0.26, 1.20, 0.68),
            _box(-0.16, 0.99, 0.40, 1.34)]},
    "dwelling1_large_tribes": {
        0: [_box(-0.32, -1.40, 0.36, -1.22), _box(-0.36, -1.22, -0.18, -0.58)]},
    "dwelling3_large_tribes": {
        2: [_box(-0.50, -1.29, 0.52, -0.58)]},
    "dwelling3_small_tribes": {
        3: [_box(0.80, 0.08, 1.12, 0.66), _box(0.00, -1.46, 0.32, -1.18)]},
}

DWELLINGS = ["dwelling%d_%s_tribes" % (d, s) for d in (1, 2, 3) for s in ("small", "medium", "large")]
# the other fenced buildings that stand in a stamped yard
BUILDINGS = ["warriorhut_tribes", "firewarriorhut_tribes", "spyhut_tribes", "temple_tribes"]
# balloon and boat huts: decks / slipway share the band, so they use sheet_floor()
SHEET_SETS = ["balloonhut_tribes", "boathut_tribes"]
# Checked and deliberately NOT split (docs/ascension/hut_colours/yard_options.md):
# the guard towers (guardtower_tribes, _v1, _v2) carry a 0.5-unit^2 ground pad that
# lies wholly under the stone plinth (0.00 of it seen from above), and so do the
# Vault, the obelisk, the pillars and the store hut; the Guard Post's default (fire)
# models have no ground faces at all.
SETS = DWELLINGS + BUILDINGS + SHEET_SETS

COMP = {5126: "<f4", 5123: "<u2", 5125: "<u4", 5121: "u1"}
NCOMP = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}


def read_glb(p):
    d = open(p, "rb").read()
    jl = struct.unpack("<I", d[12:16])[0]
    j = json.loads(d[20:20 + jl])
    bo = 20 + jl + 8
    return j, d[bo:bo + struct.unpack("<I", d[20 + jl:24 + jl])[0]]


def accessor(j, b, i):
    a = j["accessors"][i]
    bv = j["bufferViews"][a["bufferView"]]
    n = NCOMP[a["type"]]
    o = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    return np.frombuffer(b, COMP[a["componentType"]], a["count"] * n, o).reshape(-1, n)


class Writer:
    def __init__(self):
        self.parts, self.off, self.views, self.accs = [], 0, [], []

    def view(self, data, target=None):
        v = {"buffer": 0, "byteOffset": self.off, "byteLength": len(data)}
        if target:
            v["target"] = target
        pad = (-len(data)) % 4
        self.parts.append(data + b"\0" * pad)
        self.off += len(data) + pad
        self.views.append(v)
        return len(self.views) - 1

    def attr(self, arr, ctype, typ, target, minmax=False):
        arr = np.ascontiguousarray(arr)
        a = {"bufferView": self.view(arr.tobytes(), target), "componentType": ctype,
             "count": int(len(arr)), "type": typ}
        if minmax:
            a["min"] = [float(x) for x in arr.min(0)]
            a["max"] = [float(x) for x in arr.max(0)]
        self.accs.append(a)
        return len(self.accs) - 1


def classify(P, ix):
    """Boolean per triangle: is it floor."""
    T = P[ix]
    nrm = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    ar = np.linalg.norm(nrm, axis=1)
    ny = np.abs(nrm[:, 1]) / np.maximum(ar, 1e-12)
    ymax = T[:, :, 1].max(1)
    flat = (ny > FLAT) & (ar > 1e-12)
    # the slab at the ground, plus any other horizontal SHEET low in the model:
    # some floors sit on a raised pad (the firewarrior hut's is at y ~ 0.16), so a
    # 0.02-wide height band holding SHEET_AREA of near-horizontal faces below
    # LOW_Y is a floor too (a roof or ledge is thinner, and higher)
    band = np.minimum((ymax / BAND).astype(int), int(LOW_Y / BAND))
    area = np.zeros(int(LOW_Y / BAND) + 1)
    sel = (ny > 0.9) & (ymax < LOW_Y)
    np.add.at(area, band[sel], ar[sel] / 2)
    sheet = (area >= SHEET_AREA)[band] & (ymax < LOW_Y)
    return flat & ((ymax < YARD_Y) | sheet)


def loose_floor(P, ix, set_name, tribe):
    """Boolean per triangle: a loose piece of floor listed in LOOSE."""
    T = P[ix]
    x, z = T[:, :, 0].mean(1), T[:, :, 2].mean(1)
    out = np.zeros(len(ix), bool)
    for poly in LOOSE.get(set_name, {}).get(tribe, []):
        odd = np.zeros(len(ix), bool)
        for (ax, az), (bx, bz) in zip(poly, poly[1:] + poly[:1]):
            if az != bz:
                odd ^= ((az > z) != (bz > z)) & (x < (bx - ax) * (z - az) / (bz - az) + ax)
        out |= odd
    return out & (T[:, :, 1].max(1) < LOOSE_Y)


def sheet_floor(P, ix, set_name, tribe):
    """Boolean per triangle: yard floor of a building with decks / a slipway.

    Candidates are near-horizontal faces with every vertex below SHEET_Y. They are
    grouped into islands by SHARED EDGES (welded to 2 mm); an island of at least
    SHEET_MIN world units^2 is a ground sheet. Treads, ramp pads and caps are small
    islands; decks are raised (> LOW_Y), so neither is a candidate. The boat hut's
    slipway landing is fused to the yard through its rails, so faces in its corridor
    are cut by SLIP_Z."""
    T = P[ix]
    nrm = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    ar = np.linalg.norm(nrm, axis=1)
    ny = np.abs(nrm[:, 1]) / np.maximum(ar, 1e-12)
    cand = (ny > FLAT) & (ar > 1e-12) & (T[:, :, 1].max(1) < SHEET_Y)
    if tribe in DECK_ON_GROUND.get(set_name, []):
        return np.zeros(len(ix), bool)
    zs = SLIP_Z.get(set_name)
    if zs is not None:
        c = T.mean(1)
        cand &= ~((np.abs(c[:, 0]) < SLIP_X) & (c[:, 2] > zs[tribe]))
    q = np.round(P / 0.002).astype(np.int64)
    key = {}
    vid = np.empty(len(P), np.int64)
    for i, k in enumerate(map(tuple, q)):
        vid[i] = key.setdefault(k, len(key))
    par = {}

    def find(a):
        while par[a] != a:
            par[a] = par[par[a]]
            a = par[a]
        return a
    edge = {}
    idx = np.nonzero(cand)[0]
    for t in idx:
        par[t] = t
    for t in idx:
        v = [int(vid[x]) for x in ix[t]]
        for a, b in ((v[0], v[1]), (v[1], v[2]), (v[0], v[2])):
            e = (min(a, b), max(a, b))
            if e in edge:
                ra, rb = find(edge[e]), find(t)
                if ra != rb:
                    par[ra] = rb
            else:
                edge[e] = t
    area = {}
    for t in idx:
        r = find(t)
        area[r] = area.get(r, 0.0) + ar[t] / 2
    out = np.zeros(len(ix), bool)
    for t in idx:
        out[t] = area[find(t)] >= SHEET_MIN
    return out


def split_glb(path, apply, revert=False, set_name=""):
    j, b = read_glb(path)
    w = Writer()
    for im in j.get("images", []):
        bv = j["bufferViews"][im["bufferView"]]
        o = bv.get("byteOffset", 0)
        im["bufferView"] = w.view(b[o:o + bv["byteLength"]])
    mats = j["materials"]
    by_name = {m["name"]: i for i, m in enumerate(mats)}
    wrote = {}
    report = []
    for mesh in j["meshes"]:
        groups, order = {}, []
        for p in mesh["primitives"]:
            nm = mats[p["material"]]["name"]
            base = nm[:-5] if nm.endswith("_yard") else nm
            key = tuple(sorted(p["attributes"].items()))
            ix = accessor(j, b, p["indices"]).ravel().astype(np.uint32).reshape(-1, 3)
            if key in groups:
                groups[key][1] = np.concatenate([groups[key][1], ix])
            else:
                order.append(key)
                groups[key] = [by_name[base], ix, p["attributes"]]
        prims_json, n_floor, n_tot = [], 0, 0
        for kind in ("main", "yard"):
            for key in order:
                mi, ix, attrs = groups[key]
                nm = mats[mi]["name"]
                P = accessor(j, b, attrs["POSITION"])
                if nm.endswith("_tribe") and not revert:
                    tribe = int(re.search(r"_t(\d)_tribe$", nm).group(1))
                    if set_name in SHEET_SETS:
                        fl = sheet_floor(P, ix, set_name, tribe)
                    else:
                        fl = classify(P, ix) | loose_floor(P, ix, set_name, tribe)
                else:
                    fl = np.zeros(len(ix), bool)
                sel = ix[fl] if kind == "yard" else ix[~fl]
                if kind == "main":
                    n_tot += len(ix)
                if len(sel) == 0:
                    continue
                if kind == "yard":
                    n_floor += len(sel)
                    ynm = nm + "_yard"
                    if ynm not in by_name:
                        m2 = json.loads(json.dumps(mats[mi]))
                        m2["name"] = ynm
                        mats.append(m2)
                        by_name[ynm] = len(mats) - 1
                    mi = by_name[ynm]
                pj = {"attributes": {}, "material": mi, "mode": 4}
                for k, old in attrs.items():
                    if old not in wrote:
                        ac = j["accessors"][old]
                        wrote[old] = w.attr(accessor(j, b, old), ac["componentType"], ac["type"], 34962,
                                            minmax=(k == "POSITION"))
                    pj["attributes"][k] = wrote[old]
                big = len(P) >= 65535
                pj["indices"] = w.attr(sel.ravel().astype("<u4" if big else "<u2"),
                                       5125 if big else 5123, "SCALAR", 34963)
                prims_json.append(pj)
        mesh["primitives"] = prims_json
        report.append((mesh.get("name"), n_tot, n_floor))
    used = {p["material"] for m in j["meshes"] for p in m["primitives"]}
    keepm = [i for i in range(len(mats)) if i in used or not mats[i]["name"].endswith("_yard")]
    remap = {old: new for new, old in enumerate(keepm)}
    j["materials"] = [mats[i] for i in keepm]
    for m in j["meshes"]:
        for p in m["primitives"]:
            p["material"] = remap[p["material"]]
    j["accessors"], j["bufferViews"] = w.accs, w.views
    bin_ = b"".join(w.parts)
    j["buffers"] = [{"byteLength": len(bin_)}]
    js = json.dumps(j, separators=(",", ":")).encode()
    js += b" " * ((-len(js)) % 4)
    total = 12 + 8 + len(js) + 8 + len(bin_)
    blob = (struct.pack("<III", 0x46546C67, 2, total) + struct.pack("<II", len(js), 0x4E4F534A) + js
            + struct.pack("<II", len(bin_), 0x004E4942) + bin_)
    if apply:
        open(path, "wb").write(blob)
    return report, len(blob)


def files():
    out = []
    for s in SETS:
        out.append((s, s + "_meshy.glb"))
        for t in range(4):
            f = "%s_t%d_meshy_stages.glb" % (s, t)
            if os.path.exists(os.path.join(MODELS, f)):
                out.append((s, f))
    return out


def main():
    apply = "--apply" in sys.argv or "--revert" in sys.argv
    revert = "--revert" in sys.argv
    only = [a for a in sys.argv[1:] if not a.startswith("--")]
    for s, f in files():
        if only and not any(o in f for o in only):
            continue
        p = os.path.join(MODELS, f)
        old = os.path.getsize(p)
        rep, new = split_glb(p, apply, revert, s)
        print("%-52s %8d -> %8d  total/floor tris: %s" % (
            f, old, new, " ".join("%s %d/%d" % r for r in rep)))
        if new > 5990000:
            print("   WARNING: over the 6 MB cap")


if __name__ == "__main__":
    main()
