#!/usr/bin/env python3
"""Recut four Ascension hut doorways where the door actually is (OURS, rule 3 exempt).

tools/blender/edit_meshy_hut_doors.py opened 21 closed doors. Four came out wrong:

  obj142 obj143 obj144  red, yellow and green warrior huts: the opening was cut at
                        x = 0, about 0.2 of a cell beside the arched plank door
  obj121                blue boat hut: the boolean failed on its split shell and the
                        fallback removed whole triangles, leaving a ragged edge

This takes each of those four meshes as it was BEFORE that cut (from git), slices the
triangles that cross the doorway's outline exactly along it, removes what lies inside,
and lines the recess with one dark texel (the texel the first cut used). The atlas,
its later recolouring and regrading, and every other node stay as they are.

  python3 tools/recut_hut_doors.py && python3 tools/split_hut_yard.py --apply

Reads the uncut meshes every time, so running it again gives the same files.
Frame: the glb's own, y up, the door side at -z, one unit = one cell.
"""
import json, math, os, struct, subprocess
import numpy as np

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
PRE = {"warriorhut": "ee865e21", "boathut": "fce4088b"}     # the last commit before the first cut
# node: set, centre x, width, sill y, top y, arched, front z, back z, dark texel (u, v)
DOORS = {
    "obj142": ("warriorhut", 0.208, 0.27, 0.080, 0.475, True, 0.60, 0.95, (0.040771484375, 0.018310546875)),
    "obj143": ("warriorhut", 0.152, 0.25, 0.070, 0.455, True, 0.58, 0.92, (0.155029296875, 0.455810546875)),
    "obj144": ("warriorhut", 0.188, 0.27, 0.065, 0.485, True, 0.72, 1.07, (0.180908203125, 0.626708984375)),
    "obj121": ("boathut", 0.005, 0.60, 0.065, 0.560, False, -1.72, -1.18, (0.577880859375, 0.966552734375)),
}
DTYPE = {5126: "<f4", 5123: "<u2", 5125: "<u4"}
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3}


def parse(b):
    n = struct.unpack("<I", b[12:16])[0]
    o = 20 + n
    return json.loads(b[20:o]), b[o + 8:o + 8 + struct.unpack("<I", b[o:o + 4])[0]]


def read(j, b, i):
    a = j["accessors"][i]
    v = j["bufferViews"][a["bufferView"]]
    k = WIDTH[a["type"]]
    return np.frombuffer(b, DTYPE[a["componentType"]], a["count"] * k,
                         v.get("byteOffset", 0) + a.get("byteOffset", 0)).reshape(-1, k)


def outline(x, w, y0, y1, arched, n=16):
    """The doorway in the x/y plane, anticlockwise."""
    r = w / 2
    if not arched:
        return [(x - r, y0), (x + r, y0), (x + r, y1), (x - r, y1)]
    yc = y1 - r
    return [(x - r, y0), (x + r, y0)] + [(x + r * math.cos(k * math.pi / n), yc + r * math.sin(k * math.pi / n))
                                        for k in range(n + 1)]


def split(poly, d):
    """Split a polygon (rows of position+normal+uv) by signed distances d: (outside d > 0, inside)."""
    out, ins = [], []
    for i in range(len(poly)):
        k = (i + 1) % len(poly)
        (out if d[i] > 0 else ins).append(poly[i])
        if (d[i] > 0) != (d[k] > 0):
            p = poly[i] + (poly[k] - poly[i]) * (d[i] / (d[i] - d[k]))
            out.append(p)
            ins.append(p)
    return out, ins


def recut(tris, door):
    """tris: (n, 3, 8) rows of position, normal, uv. Returns the cut mesh in the same form."""
    _, x, w, y0, y1, arched, z0, z1, uv = door
    ring = outline(x, w, y0, y1, arched)
    planes = [(np.array([0.0, 0, -1]), -z0), (np.array([0.0, 0, 1]), z1)]
    for (ax, ay), (bx, by) in zip(ring, ring[1:] + ring[:1]):
        n = np.array([by - ay, ax - bx, 0.0])
        n /= np.linalg.norm(n)
        planes.append((n, float(n @ (ax, ay, 0))))
    kept = []
    for t in tris:
        d = np.array([[p @ n - c for p in t[:, :3]] for n, c in planes])
        if (d.min(1) >= 0).any():           # wholly outside one plane: untouched
            kept.append(t)
            continue
        poly = list(t)
        for n, c in planes:
            out, poly = split(poly, [p[:3] @ n - c for p in poly])
            kept += [np.array([out[0], out[i], out[i + 1]]) for i in range(1, len(out) - 1)]
            if len(poly) < 3:
                break
    mid = np.array([x, (y0 + y1) / 2, (z0 + z1) / 2])
    front = min(p[2] for t in tris for p in t[:, :3] if abs(p[0] - x) < w / 2 and y0 < p[1] < y1 and z0 < p[2] < z1)

    def face(pts):
        for i in range(1, len(pts) - 1):
            a, b, c = (np.array(pts[k], float) for k in (0, i, i + 1))
            n = np.cross(b - a, c - a)
            if n @ (mid - a) < 0:
                b, c, n = c, b, -n
            n /= np.linalg.norm(n)
            kept.append(np.array([[*p, *n, *uv] for p in (a, b, c)]))

    for (ax, ay), (bx, by) in zip(ring, ring[1:] + ring[:1]):
        face([(ax, ay, front), (bx, by, front), (bx, by, z1), (ax, ay, z1)])
    face([(px, py, z1) for px, py in ring])
    area = lambda t: np.linalg.norm(np.cross(t[1, :3] - t[0, :3], t[2, :3] - t[0, :3]))
    return np.array([t for t in kept if area(t) > 1e-9])


def pack(j, blob):
    """Drop accessors and buffer views nothing uses any more, and rebuild the file."""
    used = sorted({i for m in j["meshes"] for p in m["primitives"] for i in [p["indices"], *p["attributes"].values()]})
    remap = {a: k for k, a in enumerate(used)}
    for m in j["meshes"]:
        for p in m["primitives"]:
            p["indices"] = remap[p["indices"]]
            p["attributes"] = {k: remap[v] for k, v in p["attributes"].items()}
    j["accessors"] = [j["accessors"][a] for a in used]
    data, views, vmap = bytearray(), [], {}

    def move(i):
        if i not in vmap:
            v = dict(j["bufferViews"][i])
            o = v.get("byteOffset", 0)
            data.extend(b"\0" * (-len(data) % 4))
            v["byteOffset"] = len(data)
            data.extend(blob[o:o + v["byteLength"]])
            vmap[i] = len(views)
            views.append(v)
        return vmap[i]

    for a in j["accessors"]:
        a["bufferView"] = move(a["bufferView"])
    for im in j["images"]:
        im["bufferView"] = move(im["bufferView"])
    data.extend(b"\0" * (-len(data) % 4))
    j["bufferViews"] = views
    j["buffers"] = [{"byteLength": len(data)}]
    s = json.dumps(j, separators=(",", ":")).encode()
    s += b" " * (-len(s) % 4)
    return struct.pack("<4sII", b"glTF", 2, 28 + len(s) + len(data)) + struct.pack("<I4s", len(s), b"JSON") + s \
        + struct.pack("<I4s", len(data), b"BIN\0") + bytes(data)


def main():
    for setname in PRE:
        path = os.path.join(ROOT, "ascension_data/models", setname + "_tribes_meshy.glb")
        j, blob = parse(open(path, "rb").read())
        blob = bytearray(blob)
        old, oldb = parse(subprocess.check_output(
            ["git", "show", "%s:gamedata/ascension/models/%s_tribes_meshy.glb" % (PRE[setname], setname)], cwd=ROOT))
        for node, door in DOORS.items():
            if door[0] != setname:
                continue
            op, = old["meshes"][next(n["mesh"] for n in old["nodes"] if n["name"] == node)]["primitives"]
            ix = read(old, oldb, op["indices"]).ravel()
            rows = np.hstack([read(old, oldb, op["attributes"][k]) for k in ("POSITION", "NORMAL", "TEXCOORD_0")])
            tris = recut(rows[ix].reshape(-1, 3, 8).astype(float), door)
            verts, idx = np.unique(tris.reshape(-1, 8).astype("<f4"), axis=0, return_inverse=True)
            assert len(verts) < 65535
            mesh = j["meshes"][next(n["mesh"] for n in j["nodes"] if n.get("name") == node)]
            prim = mesh["primitives"][0]
            assert not j["materials"][prim["material"]]["name"].endswith("_yard")

            def add(a, kind, comp, target):
                blob.extend(b"\0" * (-len(blob) % 4))
                j["bufferViews"].append({"buffer": 0, "byteOffset": len(blob), "byteLength": a.nbytes, "target": target})
                blob.extend(a.tobytes())
                acc = {"bufferView": len(j["bufferViews"]) - 1, "componentType": comp, "count": len(a), "type": kind}
                if kind == "VEC3":
                    acc["min"], acc["max"] = a.min(0).tolist(), a.max(0).tolist()
                j["accessors"].append(acc)
                return len(j["accessors"]) - 1

            prim["attributes"] = {"POSITION": add(np.ascontiguousarray(verts[:, :3]), "VEC3", 5126, 34962),
                                  "NORMAL": add(np.ascontiguousarray(verts[:, 3:6]), "VEC3", 5126, 34962),
                                  "TEXCOORD_0": add(np.ascontiguousarray(verts[:, 6:8]), "VEC2", 5126, 34962)}
            prim["indices"] = add(idx.astype("<u2").ravel(), "SCALAR", 5123, 34963)
            mesh["primitives"] = [prim]     # split_hut_yard.py gives the floor its own again
            print("RECUT %s: %d triangles, was %d uncut" % (node, len(tris), len(ix) // 3))
        open(path, "wb").write(pack(j, bytes(blob)))


main()
