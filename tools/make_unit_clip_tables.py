#!/usr/bin/env python3
"""Wire the Mixamo and Meshy-motion clips into every unit's state-to-clip table.

OURS (Ascension, CLAUDE.md rule 5; docs/ascension/units.md "Mixamo and motion clips").
Reads ascension_data/units/<unit>_clips.json (the hand-written tables from the first
pilots), adds the banks below to each unit that plays them, takes each wired bank out of
`sprite_fallback`, and writes the file back. Re-runnable: every entry it owns is rewritten
from the dictionaries below, so a change of cycles or warp is made HERE and the script run.

    python3 tools/make_unit_clip_tables.py

Per entry: `cycles` = plays of the sprite bank that make one play of a loop clip; `phase`
pins a one-frame bank; `warp` = [[bank phase, clip phase], ...] re-times the clip so its
key poses fall on the frames the sprite's do (UnitModels.warp). A one-shot runs over ONE
play of the bank (bank phase f / (frames - 1)) and holds its last pose.

The playtester's picks (cheer, death): the Meshy clip is wired by default and the Mixamo alternative is
baked beside it. To swap: change the clip name in CHEER / DEATH below and rerun.
"""
import json
import os

D = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ascension_data", "units")

# --- the picks -------------------------------------------------------------------
CHEER = {"48": "cheer_a", "49": "cheer_b", "50": "cheer_c"}   # Mixamo Cheering / Fist Pump / Clapping (2026-11-06); alternative: cheer (Meshy)
DEATH = "death"                                             # Mixamo standing fall back (2026-11-06); alternative: die (Meshy)

# --- bank -> entry, for every person that plays the brave's banks ------------------
# (anim names are checked by test_unit_models against gamedata/animations.json bank_names)
COMMON = {
    "12": {"clip": "jump", "anim": "S_ANIM_BRAVE_JUMP",
           "warp": [[0, 0], [0.33, 0.25], [0.67, 0.45], [1, 0.62]]},
    "13": {"clip": "punch", "anim": "S_ANIM_BRAVE_PUNCH",
           "warp": [[0, 0], [0.33, 0.43], [0.5, 0.6], [1, 1]]},
    "14": {"clip": "flinch", "anim": "S_ANIM_BRAVE_FLINCH",
           "warp": [[0, 0], [0.33, 0.25], [0.67, 0.7], [1, 1]]},
    "15": {"clip": "push", "anim": "S_ANIM_BRAVE_PUSH"},
    "16": {"clip": "pushed", "anim": "S_ANIM_BRAVE_PUSHED", "phase": 0.25},
    "25": {"clip": "kick", "anim": "S_ANIM_BRAVE_KICK",
           "warp": [[0, 0], [0.5, 0.43], [1, 1]]},
    "48": {"clip": CHEER["48"], "anim": "S_ANIM_BRAVE_CHEER_A", "cycles": 5},
    "49": {"clip": CHEER["49"], "anim": "S_ANIM_BRAVE_CHEER_B", "cycles": 4},
    "50": {"clip": CHEER["50"], "anim": "S_ANIM_BRAVE_CHEER_C", "cycles": 6},
    "51": {"clip": "paddle", "anim": "S_ANIM_BRAVE_PADDLE", "cycles": 6},
    "97": {"clip": "electric", "anim": "S_ANIM_BRAVE_ELECTRIC", "cycles": 6},
    "38": {"clip": DEATH, "anim": "S_ANIM_BRAVE_FALL"},
    "39": {"clip": DEATH, "anim": "S_ANIM_BRAVE_LAY", "phase": 1.0},
    "8": {"clip": "pray", "anim": "S_ANIM_BRAVE_PRAY", "cycles": 1,
          "warp": [[0, 0], [0.3333, 0.30], [0.8333, 0.64], [1, 1]],
          # Settings.pray_motion "calm" (UnitModels.calm_pray_phase): rise over the
          # last `rise` turns of the bow before the gesture as well as its frames 0..1,
          # lower over frame 5 and the first `fall` turns of the next bow.
          "calm": {"rise": 2, "fall": 2}},
    "40": {"clip": "getup", "anim": "S_ANIM_BRAVE_RISE"},
    "89": {"clip": "scratch", "anim": "S_ANIM_BRAVE_SCRATCH"},
    "17": {"clip": "throw", "anim": "S_ANIM_BRAVE_SET_FIRE", "warp": [[0, 0], [0.5, 0.45], [1, 1]]},
}
# the STAND bank: the base clip plus the Ascension-only idle variety (UnitModels.variety_on),
# and the look-round beat of the sim's standing person (sim/Idle.gd sub 6/7)
# The base is `idle7`: weight on one hip, breathing, facing the way he stands, as the original's
# standing sprite does. Meshy's `stand` (Idle) swings the torso round to show his side and back
# every four seconds, so it is one of the occasional clips instead.
STAND_BASE = {"clip": "idle7", "cycles": 17}
STAND_VARIETY = [{"clip": "idle3", "cycles": 20}, {"clip": "stand", "cycles": 8},
                 {"clip": "stretch_arms", "cycles": 18}, {"clip": "stretch_neck", "cycles": 6}]
LOOK = {"bank": 6, "stand_sub": [6, 7], "clip": "look", "beat": "look",
        "_doc": "the look-round beat (sim/Idle.gd sub 6 -> 7: heading snap, then 4..31 turns): the look clip runs once over the sim's own timer, the body keeping its heading"}
PUSH_OUT = {"bank": 11, "dict": "batk", "field": "a8", "value": 37, "clip": "push_out", "cycles": 16,
            "_doc": "pulling the occupants out of a building (BuildingAttack A8_PULL = 0x25) plays the WORK bank on the attacker; the Mixamo push replaces the hammer for that step only"}

# CAN'T GET THERE (person state 0x21, sim/CantGetThere.gd): the original holds frame 1 of the JUMP
# row, a man standing with both arms in the air, until he is given another order. The jump CLIP at
# that point is a man off the ground with his arms down, so the model hung in mid-air. The Meshy
# cheer's top pose (its row 5 of 12, both fists up, feet planted) is held instead. Main sets
# `cgt_pose` on the person for as long as he is in the state.
CANT_REACH = {"bank": 12, "flag": "cgt_pose", "clip": "cheer", "phase": round(5 / 12, 4),
              "_doc": "a person who cannot reach his target (state 0x21) is held on frame 1 of the JUMP row, both arms raised: the cheer's top pose, feet on the ground"}

# the KNOCK: a fighter the duel or melee shoves (sim `fthrown`, Combat._knock) is flown by the
# person physics for ~5 turns while the engine draws ONE frame of PUSHED for the first two and
# STAND after, so the 3D person slid standing ("floated forwards", no hit animation). On any bank
# while the flag holds the model plays the shove reaction, eased 0 -> `phase_to` over `over`
# seconds of wall clock and keeping the heading it had (UnitModels, "knock").
KNOCK = {"flag": "fthrown", "clip": "pushed", "over": 0.35, "phase_to": 0.5,
         "_doc": "a shoved fighter (Combat._knock sets fthrown while the person physics flies him): the shove-reaction clip plays over the whole slide, whatever bank the sprite holds (PUSHED for two turns, then STAND), the body keeping its heading"}

PER_UNIT = {
    "brave": dict(banks=["12", "13", "14", "15", "16", "17", "25", "48", "49", "50", "51", "97",
                         "38", "39", "40", "8", "89"], push_out=True),
    "warrior": dict(banks=["12", "13", "14", "15", "16", "17", "25", "48", "49", "50", "51", "97",
                           "38", "39", "40", "8", "89"], push_out=True, extra={"91": {
        "clip": "pushups", "anim": "S_ANIM_WARRIOR_PRESS_UP", "cycles": 1},
        # his PUNCH sprites sweep the sword round on a straight arm; the clip is cut to the bank's own phase
        "13": {"clip": "sword_thrust", "anim": "S_ANIM_WARRIOR_PUNCH"}}),
    "firewarrior": dict(banks=["12", "13", "14", "15", "16", "17", "25", "48", "49", "50", "51", "97",
                               "38", "39", "40", "8", "89"], push_out=True, extra={"90": {
        "clip": "pushups", "anim": "S_ANIM_SUPER_PRESS_UP", "cycles": 1},
        # both fists thrust out from a low lunge
        "7": {"clip": "fire_blast", "anim": "S_ANIM_SUPER_FIST_ATTACK", "cycles": 1}}),
    "preacher": dict(extra={
        # the sermon with the book (docs/ascension/units.md "Signature moves"): all five banks begin
        # and end in one reading pose, so any may follow any
        "20": {"clip": "book_out", "anim": "S_ANIM_RELIGIOUS_BOOK_OUT"},
        "21": {"clip": "sermon_read", "anim": "S_ANIM_RELIGIOUS_PREACH", "cycles": 16},
        "22": {"clip": "sermon_one", "anim": "S_ANIM_RELIGIOUS_PREACH_ONE", "cycles": 1},
        "23": {"clip": "sermon_two", "anim": "S_ANIM_RELIGIOUS_PREACH_TWO", "cycles": 1},
        "24": {"clip": "book_out", "anim": "S_ANIM_RELIGIOUS_BOOK_IN", "warp": [[0, 1], [1, 0]]}}, banks=["12", "13", "14", "15", "16", "17", "25", "48", "49", "50", "51", "97",
                            "38", "39", "40", "8", "89"], push_out=True),
    # bank 92 SPY_JUGGLE (17 frames, ~1.4 s): the Meshy text-to-motion three-ball juggle, two plays of the bank per loop
    "spy": dict(banks=["12", "13", "14", "15", "16", "25", "48", "49", "50", "51", "97",
                       "38", "39", "40", "8", "89"], push_out=True,
                extra={"92": {"clip": "juggle", "anim": "S_ANIM_SPY_JUGGLE", "cycles": 2}}),
}
UNIT_BANK_ANIMS = {"warrior": "WARRIOR", "firewarrior": "SUPER", "preacher": "RELIGIOUS", "spy": "SPY",
                   "brave": "BRAVE"}

# the wild man's own banks: 2 = EAT (the crouched eating clip of Meshy's text-to-motion)
WILD = {"2": {"clip": "eat", "anim": "S_ANIM_WILD_EAT", "cycles": 16},
        "3": {"clip": "kneel", "anim": "S_ANIM_WILD_KNEEL", "phase": 0.6},
        "4": {"clip": "drink", "anim": "S_ANIM_WILD_DRINK", "cycles": 12}}

# the shamans: per-tribe banks are base + tribe
SHAMAN = {
    57: {"clip": "punch", "anim": "S_ANIM_SHAMEN_PUNCH", "warp": COMMON["13"]["warp"]},
    69: {"clip": "kick", "anim": "S_ANIM_FSHAMEN_KICK", "warp": COMMON["25"]["warp"]},
    98: {"clip": "electric", "anim": "S_ANIM_SHAMAN_ELECTRIC", "cycles": 6, "single": True},
}


def load(unit):
    return json.load(open(os.path.join(D, unit + "_clips.json")))


def save(unit, j):
    with open(os.path.join(D, unit + "_clips.json"), "w") as fh:
        json.dump(j, fh, indent=1)
        fh.write("\n")


def drop_fallback(j, banks):
    fb = j.get("sprite_fallback")
    if not fb:
        return
    keep = [(b, a) for b, a in zip(fb["banks"], fb["anims"]) if str(b) not in banks]
    fb["banks"] = [b for b, a in keep]
    fb["anims"] = [a for b, a in keep]


def strip_owned(j):
    j["overrides"] = [o for o in j.get("overrides", []) if not (o.get("beat") or o.get("dict") or o.get("over")
                                                                or o.get("flag") == "cgt_pose")]


def person_unit(unit):
    j = load(unit)
    spec = PER_UNIT[unit]
    banks = {}
    for b in spec["banks"]:
        e = dict(COMMON[b])
        if b == "17":
            # BRAVE_SET_FIRE (the spell-cast "set fire" beat): the throw clip on every unit that
            # plays the brave's bank 17 (the spy's 17 is his own sabotage clip, never listed here)
            banks["17"] = dict(COMMON["17"])
            if unit == "firewarrior":
                # his own `throw` is the Meshy over-shoulder fireball throw (bank 7); set-fire gets the
                # Mixamo throw baked beside it as `set_fire` (bake_unit.sh TAIL), the brave's clip
                banks["17"]["clip"] = "set_fire"
            continue
        e["anim"] = e["anim"].replace("BRAVE", UNIT_BANK_ANIMS[unit], 1)
        if b == "89":
            e["anim"] = "S_ANIM_BRAVE_SCRATCH"          # the one scratch bank every subtype shares
        banks[b] = e
    if unit == "spy":
        pass                                            # bank 17 stays his own sabotage clip
    for b, e in spec.get("extra", {}).items():
        banks[b] = e
    # bank 6 gets the variety
    s6 = dict(j["banks"]["6"])
    s6.update(STAND_BASE)
    s6["variety"] = STAND_VARIETY
    s6["variety_odds"] = 0.4
    banks["6"] = s6
    for b, e in banks.items():
        j["banks"][b] = e
    strip_owned(j)
    j["overrides"].insert(0, dict(KNOCK))
    j["overrides"].insert(1, dict(LOOK))
    j["overrides"].insert(2, dict(CANT_REACH))
    if spec.get("push_out"):
        j["overrides"].insert(3, dict(PUSH_OUT))
    drop_fallback(j, set(banks))
    j["sprite_fallback"]["_doc"] = "banks left on the sprite: no clip for them"
    save(unit, j)
    return j


def wildman():
    j = load("wildman")
    for b, e in WILD.items():
        j["banks"][b] = e
    drop_fallback(j, set(WILD))
    save("wildman", j)


def shamans():
    for tribe in ("blue", "red", "yellow", "green"):
        u = "shaman_" + tribe
        j = load(u)
        done = set()
        for base, e in SHAMAN.items():
            span = [base] if e.get("single") else [base + t for t in range(4)]
            for b in span:
                ee = {k: v for k, v in e.items() if k != "single"}
                j["banks"][str(b)] = ee
                done.add(str(b))
        drop_fallback(j, done)
        save(u, j)


if __name__ == "__main__":
    for u in PER_UNIT:
        person_unit(u)
    wildman()
    shamans()
    print("tables written")
