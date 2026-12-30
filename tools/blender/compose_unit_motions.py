#!/usr/bin/env python3
"""Cut the Meshy text-to-motion takes of ascension/meshy/fight_motions_v1/ into the
signature clips of the firewarrior, the preacher and the warrior (OURS, Ascension;
docs/ascension/units.md "Signature moves").

    python3 tools/blender/compose_unit_motions.py [<motion dir>]      (needs numpy only)

Reads the raw takes (<dir>/*.bvh, 30 fps) and writes <dir>/composed/*.bvh, which
retarget_units.sh fits to the units. Every composed clip is FRAMES rows long and its
first and last rows are the same pose, so clip phase = bank phase and a loop closes.
A take is used where it is good and spliced where it is not: joints are copied in their
own parent's space, so an arm taken from one take sits on the torso of another. The
firewarrior's legs are posed here (two-bone IK): no take went as low as the sprite does.
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "../../ascension/meshy/fight_motions_v1")
FRAMES = 61          # rows per composed clip: phase = row / 60


def rot(axis, deg):
    c, s = np.cos(np.radians(deg)), np.sin(np.radians(deg))
    return np.array({"X": [[1, 0, 0], [0, c, -s], [0, s, c]], "Y": [[c, 0, s], [0, 1, 0], [-s, 0, c]],
                     "Z": [[c, -s, 0], [s, c, 0], [0, 0, 1]]}[axis])


def euler_zyx(r):
    y = np.arcsin(np.clip(-r[2, 0], -1, 1))
    return np.degrees([np.arctan2(r[1, 0], r[0, 0]), y, np.arctan2(r[2, 1], r[2, 2])])


def blend(a, b, t):
    """Shortest-arc rotation from a to b, matrices."""
    if t <= 0:
        return a
    if t >= 1:
        return b
    d = a.T @ b
    ang = np.arccos(np.clip((np.trace(d) - 1) / 2, -1, 1))
    if ang < 1e-5:
        return b
    k = (d - d.T) / (2 * np.sin(ang))
    th = ang * t
    return a @ (np.eye(3) + np.sin(th) * k + (1 - np.cos(th)) * k @ k)


class Take:
    def __init__(self, name):
        lines = open(os.path.join(SRC, name + ".bvh")).read().split("\n")
        m = next(i for i, l in enumerate(lines) if l.startswith("MOTION"))
        self.head = lines[:m]
        self.names, self.parent, self.off, self.ch, stack = [], [], [], [], []
        for l in self.head:
            t = l.split()
            if not t:
                continue
            if t[0] in ("ROOT", "JOINT", "End"):
                self.names.append(t[1])
                self.parent.append(stack[-1] if stack else -1)
                self.off.append(None)
                self.ch.append([])
            elif t[0] == "{":
                stack.append(len(self.names) - 1)
            elif t[0] == "}":
                stack.pop()
            elif t[0] == "OFFSET":
                self.off[-1 if len(stack) == 0 else stack[-1]] = np.array([float(x) for x in t[1:4]])
            elif t[0] == "CHANNELS":
                self.ch[stack[-1]] = t[2:]
        self.idx = {n: i for i, n in enumerate(self.names)}
        self.rows = np.array([[float(x) for x in l.split()] for l in lines[m + 3:] if l.strip()])

    def pose(self, f):
        """{joint: local rotation}, plus "pos" = the Hips' position, at a (fractional) frame."""
        a, t = int(np.floor(f)), f - np.floor(f)
        p = self._row(a)
        return mix(p, self._row(min(a + 1, len(self.rows) - 1)), t) if t > 1e-6 else p

    def _row(self, a):
        out, k = {}, 0
        for n, ch in zip(self.names, self.ch):
            r = np.eye(3)
            for c in ch:
                v = self.rows[a][k]
                k += 1
                if c.endswith("rotation"):
                    r = r @ rot(c[0], v)
                elif n == "Hips":
                    out.setdefault("pos", np.zeros(3))["XYZ".index(c[0])] = v
            if ch:
                out[n] = r
        return out

    def world(self, p):
        R, P = [], []
        for i, n in enumerate(self.names):
            r = p.get(n, np.eye(3))
            o = p["pos"] if n == "Hips" else self.off[i]
            j = self.parent[i]
            P.append(o if j < 0 else P[j] + R[j] @ o)
            R.append(r if j < 0 else R[j] @ r)
        return R, P

    def under(self, root):
        """root and every joint below it."""
        keep = set()
        for i, n in enumerate(self.names):
            if n == root or (self.parent[i] >= 0 and self.names[self.parent[i]] in keep and n != "Site"):
                keep.add(n)
        return keep


def mix(a, b, t, only=None):
    out = dict(a)
    for n in a:
        if only is None or n in only:
            out[n] = (1 - t) * a[n] + t * b[n] if n == "pos" else blend(a[n], b[n], t)
    return out


def take(p, src, joints):
    return {n: (src[n] if n in joints else r) for n, r in p.items()}


def turn(p, deg):
    """The whole figure turned about the vertical."""
    q = dict(p)
    q["Hips"] = rot("Y", deg) @ p["Hips"]
    q["pos"] = rot("Y", deg) @ p["pos"]
    return q


def key(x, pts):
    """Smoothstepped piecewise value: pts = [(phase, value), ...]."""
    for (x0, v0), (x1, v1) in zip(pts, pts[1:]):
        if x <= x1:
            t = (x - x0) / (x1 - x0)
            t = t * t * (3 - 2 * t)
            return v0 + (v1 - v0) * t
    return pts[-1][1]


def unit(v):
    return np.array(v, float) / np.linalg.norm(v)


def arc(a, b):
    """The shortest rotation taking direction a to direction b."""
    a, b = unit(a), unit(b)
    v, c = np.cross(a, b), a @ b
    if c < -0.9999:
        return rot("Y", 180)
    k = np.array([[0, -v[2], v[1]], [v[2], 0, -v[0]], [-v[1], v[0], 0]])
    return np.eye(3) + k + k @ k / (1 + c)


def aim(t, p, joint, to, w=1.0, axis=None):
    """Turn a joint so its bone (or `axis`, in its own space) points along `to` in the figure's
    space (+Z ahead, +X his left), `w` of the way."""
    if w <= 0:
        return p
    R, _ = t.world(p)
    i = t.idx[joint]
    if axis is None:
        axis = (1.0, 0, 0) if joint.startswith("Left") else (-1.0, 0, 0)     # the T-pose arm
    q = dict(p)
    q[joint] = blend(p[joint], R[t.parent[i]].T @ arc(R[i] @ np.array(axis), to) @ R[i], w)
    return q


def arm(t, p, side, upper, fore, w=1.0):
    return aim(t, aim(t, p, side + "Arm", upper, w), side + "ForeArm", fore, w)


def write(t, name, poses):
    d = os.path.join(SRC, "composed")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, name + ".bvh"), "w") as fh:
        fh.write("\n".join(t.head) + "\nMOTION\nFrames: %d\nFrame Time: 0.033333\n" % len(poses))
        for p in poses:
            row = []
            for n, ch in zip(t.names, t.ch):
                e = euler_zyx(p[n]) if ch else ()
                if len(ch) == 6:
                    row += list(p["pos"] if n == "Hips" else np.zeros(3))
                row += list(e)
            fh.write(" ".join("%.4f" % v for v in row) + "\n")
    print("composed", name, len(poses))


fire, read, one, up, thrust = (Take(n) for n in ("fire_blast", "sermon_read", "sermon_one", "arms_up", "sword_thrust"))
T = read
R_ARM, L_ARM, HEAD = T.under("RightShoulder"), T.under("LeftShoulder"), T.under("Neck1")
PH = [i / (FRAMES - 1) for i in range(FRAMES)]


# ---------------------------------------------------------------- the firewarrior's shot
def leg_ik(t, p, side, foot, knee_out=0.15):
    """Stand the ankle at `foot` (world), the knee bending forward and a little outward."""
    p = dict(p)
    names = [side + n for n in ("Leg", "Shin", "Foot")]
    R, P = t.world(p)
    h = t.idx["Hips"]
    hip = P[h] + R[h] @ t.off[t.idx[names[0]]]
    l1, l2 = (np.linalg.norm(t.off[t.idx[n]]) for n in names[1:])
    d = np.array(foot, float) - hip
    r = min(np.linalg.norm(d), 0.995 * (l1 + l2))
    d /= np.linalg.norm(d)
    pole = np.array([knee_out if side == "Left" else -knee_out, 0.0, 1.0])
    pole -= d * (pole @ d)
    pole /= np.linalg.norm(pole)
    a = np.arccos(np.clip((l1 * l1 + r * r - l2 * l2) / (2 * l1 * r), -1, 1))
    knee = hip + l1 * (np.cos(a) * d + np.sin(a) * pole)
    ankle = hip + r * d
    par = R[h]
    for n, frm, to in ((names[0], hip, knee), (names[1], knee, ankle)):
        y = (frm - to) / np.linalg.norm(frm - to)       # the bone hangs down its own -Y
        z = pole - y * (pole @ y)
        if np.linalg.norm(z) < 1e-3:
            z = np.array([0, 0, 1.0])
        z /= np.linalg.norm(z)
        w = np.stack([np.cross(y, z), y, z], axis=1)
        p[n] = par.T @ w
        par = w
    p[names[2]] = par.T @ rot("Y", 12 if side == "Left" else -40)
    return p


def fire_blast():
    out = []
    for x in PH:
        # arms: thrust out by the first turn, held, drawn back in the last tenth for the next shot
        f = key(x, [(0, 21), (0.12, 31), (0.35, 44), (0.8, 47), (0.92, 14), (1, 21)])
        p = fire.pose(f)
        low = key(x, [(0, 0), (0.12, 1), (0.3, 0.4), (0.8, 0.3), (0.92, -0.5), (1, 0)])
        p["Hips"] = rot("X", 4)
        p["Spine1"] = rot("X", 3 + 5 * low)
        p["pos"] = np.array([0.0, 52.0 - 2.0 * low, -12.0 + 5.0 * low])
        # the fists out level at the shot, then thrown up by the recoil
        up_y = key(x, [(0, 0.2), (0.12, 0.2), (0.5, 0.6), (0.8, 0.45), (1, 0.2)])
        w = key(x, [(0, 0.5), (0.12, 1), (0.8, 1), (0.92, 0), (1, 0.5)])
        for side, sx in (("Left", 1), ("Right", -1)):
            p = arm(fire, p, side, (0.12 * sx, up_y - 0.12, 1), (-0.12 * sx, up_y, 1), w)
        p = leg_ik(fire, p, "Left", (13, 9, 68))        # the front leg, nearly straight, as the sprite's
        p = leg_ik(fire, p, "Right", (-20, 9, -22), 0.5)
        out.append(p)
    write(fire, "fire_blast", out)


# ---------------------------------------------------------------- the sermon
def reading(f):
    """The book on the left forearm at the chest, the right arm at his side."""
    return take(read.pose(f), one.pose(0), R_ARM)


def book_arm(p):
    """The left forearm level in front of him, under the book."""
    p = arm(T, p, "Left", (0.28, -0.88, 0.38), (0.05, 0.12, 1))
    p["LeftHand"] = np.eye(3)
    return p


BASE = book_arm(reading(84))


def right_up(p, x, a, b, c, d):
    """The right arm swung out to his side at a, up by b, held to c, out again at d."""
    p = arm(T, p, "Right", (-1, 0.0, 0.25), (-1, 0.12, 0.35), key(x, [(0, 0), (a, 1), (b, 0), (c, 0), (d, 1), (1, 0)]))
    return arm(T, p, "Right", (-0.75, 0.62, 0.2), (-0.32, 0.94, 0.12), key(x, [(0, 0), (a, 0), (b, 1), (c, 1), (d, 0), (1, 0)]))


def sermon():
    # reading: 4 s of the take, eased to BASE at both ends so it loops and joins the gestures
    out = []
    for x in PH:
        p = reading(48 + 78 * x)
        p = mix(p, BASE, 0.85, L_ARM)
        out.append(mix(BASE, p, key(x, [(0, 0), (0.12, 1), (0.88, 1), (1, 0)])))
    write(T, "sermon_read", out)
    # gesture one: 10 frames; the right arm out at 2, up 3-8, out at 9
    out = []
    for x in PH:
        g = one.pose(key(x, [(0, 0), (0.2, 12), (0.32, 24), (0.8, 50), (0.9, 80), (1, 89)]))
        p = take(BASE, g, R_ARM)
        p = right_up(p, x, 0.2, 0.3, 0.82, 0.9)
        p = mix(p, g, key(x, [(0, 0), (0.3, 0.8), (0.8, 0.8), (1, 0)]), HEAD)
        out.append(mix(p, BASE, key(x, [(0, 1), (0.1, 0), (0.93, 0), (1, 1)])))
    write(T, "sermon_one", out)
    # gesture two: 18 frames; the right arm up by 4, the book up 8-15, down by 17
    out = []
    for x in PH:
        g = one.pose(key(x, [(0, 0), (0.12, 12), (0.22, 24), (0.86, 50), (0.94, 80), (1, 89)]))
        u = up.pose(key(x, [(0, 40), (1, 71)]))
        p = take(BASE, g, R_ARM)
        b = key(x, [(0, 0), (0.33, 0), (0.44, 1), (0.84, 1), (0.95, 0), (1, 0)])
        p = right_up(p, x, 0.12, 0.2, 0.86, 0.94)
        p = arm(T, p, "Left", (0.8, 0.6, 0.15), (0.45, 0.88, 0.15), b)      # the book held aloft
        p = mix(p, u, max(b, key(x, [(0, 0), (0.22, 0.5), (0.9, 0.5), (1, 0)])), HEAD)
        out.append(mix(p, BASE, key(x, [(0, 1), (0.06, 0), (0.96, 0), (1, 1)])))
    write(T, "sermon_two", out)
    # the book out: from his hip to the chest (played backwards it is the book away)
    out = []
    for x in PH:
        p = read.pose(key(x, [(0, 0), (0.4, 14), (0.9, 40), (1, 48)]))
        p = mix(p, one.pose(0), key(x, [(0, 1), (0.25, 0), (0.6, 0), (0.95, 1), (1, 1)]), R_ARM)
        out.append(mix(p, BASE, key(x, [(0, 0), (0.6, 0), (1, 1)])))
    write(T, "book_out", out)


# ---------------------------------------------------------------- the warrior's thrust
THRUST_YAW = -45.0       # the take lunges off to its left; turned to face forward


# His sword hand with the wrist as his model stands, in the forearm's own space, and which way the
# thumb (so the blade) then lies: both measured off the baked rows.
STRAIGHT = np.array([[0.9474, 0.1284, -0.2933], [-0.1558, 0.9852, -0.0719], [0.2797, 0.1138, 0.9533]])
THUMB = np.array([0.0, 0.729, 0.685])
WRIST = 12.0             # the wrist's own give towards the blade: his other moves bend it 15-30


def swing(x, pts):
    """A direction keyed like key(), turning along the arc between the keyed directions."""
    for (x0, v0), (x1, v1) in zip(pts, pts[1:]):
        if x <= x1:
            t = (x - x0) / (x1 - x0)
            return blend(np.eye(3), arc(v0, v1), t * t * (3 - 2 * t)) @ unit(v0)
    return unit(pts[-1][1])


def sword_arm(t, p, upper, fore, roll):
    """Aim the sword arm and ROLL it `roll` degrees from its unrolled aim (minus = palm up); the hand
    only follows. The upper arm and the forearm share the roll, as a real arm does, never the wrist.
    The blade leans the rest of the way forward in his grip (tools/regrip_sword.py)."""
    q = dict(p)
    q["RightArm"], q["RightForeArm"] = np.eye(3), np.eye(3)
    q = aim(t, q, "RightArm", upper)
    q["RightArm"] = q["RightArm"] @ rot("X", roll * 0.5)
    q = aim(t, q, "RightForeArm", fore)
    q["RightForeArm"] = q["RightForeArm"] @ rot("X", roll * 0.5)
    ax = np.array([-1.0, 0, 0])
    give = np.cross(THUMB, ax)
    k = np.array([[0, -give[2], give[1]], [give[2], 0, -give[0]], [-give[1], give[0], 0]])
    w = np.radians(WRIST)
    q["RightHand"] = (np.eye(3) + np.sin(w) * k + (1 - np.cos(w)) * k @ k) @ STRAIGHT
    return q


def lean(t, p, axis, deg):
    """Turn the trunk from the waist about an axis of the figure's space."""
    R, _ = t.world(p)
    h = R[t.idx["Hips"]]
    q = dict(p)
    q["Spine1"] = h.T @ rot(axis, deg) @ h @ p["Spine1"]
    return q


def crouch(t, p, drop):
    """The hips `drop` lower over feet that stay where they are."""
    if drop < 0.01:
        return p
    R, P = t.world(p)
    q = dict(p)
    q["pos"] = p["pos"] - np.array([0, drop, 0])
    for side in ("Left", "Right"):
        i = t.idx[side + "Foot"]
        q = leg_ik(t, q, side, P[i], 0.6)
        q[side + "Foot"] = t.world(q)[0][t.idx[side + "Shin"]].T @ R[i]
    return q


ROLL = (0, -112, -115, -120, -122, -115, -62, -50, 0)     # the arm's roll at each key of the attack


def sword_thrust():
    """The sprite's attack, read off all five of its drawn directions: the sword out behind him at
    arm's length in a crouch (frame 1), swept round and forward on a straight arm at shoulder
    height as he steps in (2), carried across to his left with the shield flung back (3), home."""
    guard = turn(thrust.pose(74), THRUST_YAW)
    out = []
    for x in PH:
        f = key(x, [(0, 3), (0.2, 3), (0.33, 30), (0.72, 44), (1, 74)])
        p = turn(thrust.pose(f), THRUST_YAW)
        lunge = key(x, [(0, 0), (0.2, 0), (0.33, 1), (0.72, 1), (1, 0)])
        p = mix(p, guard, 0.3 * lunge)                       # the take dives; the sprite stays up
        p = lean(thrust, p, "X", -16 * lunge)
        p = lean(thrust, p, "Y", key(x, [(0, 0), (0.16, -38), (0.22, -38), (0.33, 0), (0.46, 5), (0.6, 28), (0.75, 28), (1, 0)]))
        p = crouch(thrust, p, 13.0 * key(x, [(0, 0), (0.16, 1), (0.23, 1), (0.33, 0), (1, 0)]))
        p = mix(p, guard, key(x, [(0, 1), (0.15, 0), (0.75, 0), (1, 1)]))
        K = (0.0, 0.16, 0.22, 0.27, 0.33, 0.46, 0.57, 0.75, 1.0)
        home, back, side, fwd, over = (-0.45, -0.85, -0.25), (-0.6, -0.4, -0.8), (-1, -0.05, 0.1), (0.1, 0.12, 1), (0.42, 0.1, 0.9)
        upper = swing(x, list(zip(K, (home, back, back, side, fwd, fwd, over, over, home))))
        home, over = (-0.15, -0.1, 1), (0.7, 0.15, 0.7)
        fore = swing(x, list(zip(K, (home, back, back, side, fwd, fwd, over, over, home))))
        roll = key(x, list(zip(K, ROLL)))
        p = sword_arm(thrust, p, upper, fore, roll)
        out.append(p)
    write(thrust, "sword_thrust", out)


fire_blast()
sermon()
sword_thrust()
