extends RefCounted
#
# THE PERSON RECORD — the engine's `thing` when its type byte says "person".
#
# >>> DOCUMENTED IN docs/engine/person.md <<<
# Everything below this line was migrated there on 2026-08-18, address for
# address. The doc is the home for it now — including the `M_PERSON` numbering
# upgrade it forces on docs/formats/engine-enums.md. Prefer reading it there;
# this header is kept so the constants have their reasons beside them.
#
# Decoded 2026-08-04 from D3DPopTB.exe. This file holds the LAYOUT and the
# per-type balance table; sim/People.gd holds the per-turn update that reads
# them. Nothing here touches world space: a person lives on the 128x128 grid
# like everything else in sim/ (CLAUDE.md rule 1).
#
# =============================================================================
# WHERE A PERSON LIVES IN THE ENGINE
# =============================================================================
#
# Every entity is a fixed-size `thing`. Things are drawn from one pool, linked
# through `+0x04`, and driven once a GAME TURN (~12 Hz) by the main loop
# `FUN_004ec6f0 @0x4ec6f0`:
#
#     DAT_0089d188++                       ; the global turn counter
#     for (t = DAT_00890324; t; t = t[+4])
#         if (t[+0x2c] != 0) {             ; state 0 = not running
#             t[+0x2e]++                   ; this thing's OWN turn counter
#             FUN_004ed700(t)              ; dispatch on the TYPE byte +0x2a
#         }
#
# `FUN_004ed700 @0x4ed700` is an 11-case switch on `+0x2a`; case 1 is the
# person, and it calls `FUN_004d32b0 @0x4d32b0` — the person think.
#
# TWO clocks, and they are not interchangeable:
#   * `DAT_0089d188`, global, drives health REGENERATION (`& 7`, so one turn
#     in 8, the same turn for everybody).
#   * `thing[+0x2e]`, per-thing, drives the spell-status countdowns (`& 7` and
#     `& 3`). It is seeded at creation from a rolling per-type counter
#     (`DAT_0096eac1[type]`, 0x4ed943) so things are STAGGERED across the
#     8-turn wheel rather than all firing together.
#
# That is what the "_X8" in constant.dat's P3CONST_SHIELD_COUNT_X8,
# P3CONST_INVISIBLE_COUNT_X8, P3CONST_HYPNO_COUNT_X8 and
# P3CONST_BLOODLUST_COUNT_X8 means: those counters step once per EIGHT turns.
# The engine never states it; the `& 7` gate at 0x4d3a5c does.
#
# =============================================================================
# THE FIELDS  (offsets are into the thing; DECODED unless marked)
# =============================================================================
#
#   +0x04  u32   next thing in the live list                  (0x4ec8a4)
#   +0x0c  u32   flag word A — see FLAG_* below               (many)
#   +0x10  u32   flag word B — see FLAG2_* below              (many)
#   +0x14  u32   flag word C — see FLAG3_* below              (0x4da080, 0x4d43a0)
#   +0x18  u32   turn last updated (DAT_00897981)             (0x4ed70e)
#   +0x20  u16   next thing ON THIS CELL                      (0x512397)
#   +0x24  u16   this thing's index in the pool               (0x4d7ff6)
#   +0x26  u16   drawn facing angle, 2048 to a turn           (0x4d24b8)
#   +0x2a  u8    THING TYPE. 1 = person.                      (0x4ed700)
#   +0x2b  u8    SUBTYPE. For a person: M_PERSON (below).     (0x402e3d)
#   +0x2c  u8    STATE. 0 = inactive; the think switches on   (0x4d337f)
#                it. Also the byte FUN_004f62c0 tests.
#   +0x2d  u8    state sub-counter (death delay, cast phase)  (0x4d5d0a)
#   +0x2e  u8    this thing's own turn counter                (0x4ec8b3)
#   +0x2f  s8    OWNER. -1 (0xff) = nobody.                   (0x4c1be6)
#   +0x30  u8    movement class, copied from the type table   (0x4d5a05)
#   +0x33  u16   current sprite  (see docs/formats/unit-anim.md)
#   +0x35  u16   display flags
#   +0x3d  u16   world X, 512 units per cell (torus)          (0x4d5b7a)
#   +0x3f  u16   world Y, likewise
#   +0x41  s16   Z / altitude in the same units
#   +0x49  s16   velocity X    \
#   +0x4b  s16   velocity Z     >  physics, FUN_004e6d00      (0x4e6d00)
#   +0x4d  s16   velocity Y    /
#   +0x57  u16   target/steer angle
#   +0x5d  u16   facing angle
#   +0x6c  s16   MAX HEALTH for this individual               (0x4d59f9)
#   +0x6e  s16   CURRENT HEALTH                               (0x4da0a8)
#   +0x70  s16   general state timer
#   +0x72  u16   target thing index
#   +0x7d  u8    previous state (restored after a pose)       (0x4d3a10)
#   +0x9f  s16   "held" counter — nonzero means something     (0x4d32d6)
#                else owns this person this turn
#   +0xa3  u8    invisibility countdown  (x8 turns)           (0x4d3a2b)
#   +0xa5  u8    shield countdown        (x8 turns)           (0x4d3a5c)
#   +0xb0  s8    LAST ATTACKER's owner id                     (0x4da0c0)
#   +0xb1  u8    bloodlust countdown     (x8 turns)           (0x4d3a86)
#   +0xb2  u8    spy-disguise countdown                       (0x4d42b4)
#
# =============================================================================
# THE PERSON TYPE TABLE — 0x5a7064, stride 50, indexed by SUBTYPE
# =============================================================================
#
# Every field below is named by the engine ITSELF, not by us. constant.dat's
# loader (`FUN_0049c1a0 @0x49c1a0`) walks a binding table at `0x5aa5f0`,
# stride 31: 25 bytes of name, a size byte, a flags byte, then a POINTER to
# the destination. Dumping that table maps each P3CONST_* name onto an exact
# address, and 44 of them land inside this table at
# `0x5a7064 + 50*subtype + field`:
#
#     MANA_F_BRAVE   -> 0x5a70d2 = table[2] + 0x0a
#     LIFE_WARR      -> 0x5a7106 = table[3] + 0x0c
#     FIGHT_DAMAGE_* -> table[k] + 0x17            CONV_*   -> table[k] + 0x1b
#     WOOD_*         -> table[k] + 0x10            *_DT_RADIUS -> table[k] + 0x1e
#     HUMAN_TRAIN_MANA_* -> +0x20   CP_TRAIN_MANA_* -> +0x24
#     SW_BLAST_DAMAGE_*  -> +0x28   (flags bit 0: stored as (v<<8)/100, 8.8)
#
# That simultaneously pins the table BASE, the STRIDE, and — because the six
# `_BRAVE/_WARR/_PREACH/_SPY/_SWARR/_SHAMEN` families land on records
# 2/3/4/5/6/7 in that order — the M_PERSON NUMBERING that
# docs/formats/engine-enums.md could only rate MEDIUM.
#
# A second, independent check on the numbering, from the level data rather
# than the exe: across all 65 shipped levels, person type 1 appears 6315
# times and is owned by NOBODY in every single one, while type 7 appears
# exactly once per tribe per level. WILD and MEDICINE_MAN. 6315/6315 and
# 188/188 — the level files never say either thing.
#
# The values below are the exe's COMPILED defaults. constant.dat overrides
# most of them at load and wins (tools/convert_constants.py); People.gd
# applies gamedata/constants.json over these on top, by the same name->field
# map the binding table gives.
const M_PERSON_NONE := 0
const M_PERSON_WILD := 1
const M_PERSON_BRAVE := 2
const M_PERSON_WARRIOR := 3
const M_PERSON_RELIGIOUS := 4
const M_PERSON_SPY := 5
const M_PERSON_SUPER_WARRIOR := 6
const M_PERSON_MEDICINE_MAN := 7
const M_PERSON_ANGEL := 8

const TYPE_NAMES := ["none", "wild", "brave", "warrior", "religious", "spy",
	"super_warrior", "medicine_man", "angel"]

# Bit 3 of the type record's `+0x2c` flags byte. Only types that carry it get
# a randomised spawn health and per-8-turn regeneration (0x4d59d6, 0x4d4425).
const TYPEFLAG_HAS_HEALTH := 0x08

# base = 0x5a7064 + 50*subtype. `idle` is +0x00, and it is what
# FUN_00402e30 returns as "go back to what you normally do".
const TYPE_TABLE := [
	# 0 NONE — an all-zero record; nothing is ever this subtype.
	{"idle": 0, "move_class": 0, "mana_f": 0, "life": 0, "wood": 0,
		"regen": 0, "damage": 0, "conv": 0, "dt_radius": 0, "flags": 0},
	# 1 WILD — no owner, no mana value, no regen, 32 life.
	{"idle": 8, "move_class": 0, "mana_f": 0, "life": 32, "wood": 0,
		"regen": 0, "damage": 0, "conv": 0, "dt_radius": 0, "flags": 0x01},
	{"idle": 10, "move_class": 2, "mana_f": 15, "life": 1400, "wood": 100,
		"regen": 4, "damage": 60, "conv": 1, "dt_radius": 4, "flags": 0xaf},
	{"idle": 10, "move_class": 14, "mana_f": 4, "life": 1800, "wood": 100,
		"regen": 6, "damage": 180, "conv": 3, "dt_radius": 7, "flags": 0xaf},
	{"idle": 10, "move_class": 15, "mana_f": 4, "life": 1400, "wood": 100,
		"regen": 4, "damage": 60, "conv": 3, "dt_radius": 5, "flags": 0x8f},
	{"idle": 10, "move_class": 16, "mana_f": 4, "life": 1400, "wood": 100,
		"regen": 4, "damage": 60, "conv": 3, "dt_radius": 5, "flags": 0xaf},
	{"idle": 10, "move_class": 17, "mana_f": 4, "life": 1200, "wood": 100,
		"regen": 6, "damage": 180, "conv": 6, "dt_radius": 8, "flags": 0x6f},
	{"idle": 10, "move_class": 18, "mana_f": 32, "life": 900, "wood": 100,
		"regen": 32, "damage": 60, "conv": 0, "dt_radius": 3, "flags": 0x1f},
	# 8 ANGEL — the Angel of Death's creature. No regen, 10000 life.
	{"idle": 28, "move_class": 19, "mana_f": 0, "life": 10000, "wood": 0,
		"regen": 0, "damage": 60, "conv": 0, "dt_radius": 0, "flags": 0x10},
]

# The constant.dat name for each patchable field, per subtype. Straight off
# the binding table at 0x5aa5f0 — the suffixes are Bullfrog's own and are NOT
# in M_PERSON order (SPY comes before PREACH in the file, and lands on
# record 5 while PREACH lands on 4, which is exactly the point).
const CONST_SUFFIX := {
	M_PERSON_BRAVE: "BRAVE", M_PERSON_WARRIOR: "WARR",
	M_PERSON_RELIGIOUS: "PREACH", M_PERSON_SPY: "SPY",
	M_PERSON_SUPER_WARRIOR: "SWARR", M_PERSON_MEDICINE_MAN: "SHAMEN",
}
# field name -> the constant.dat family that patches it.
const CONST_FIELD := {
	"life": "LIFE", "mana_f": "MANA_F", "damage": "FIGHT_DAMAGE",
	"wood": "WOOD", "conv": "CONV",
}
# *_DT_RADIUS uses the long spelling instead of the short suffix.
const DT_RADIUS_NAME := {
	M_PERSON_BRAVE: "BRAVE_DT_RADIUS", M_PERSON_WARRIOR: "WARRIOR_DT_RADIUS",
	M_PERSON_RELIGIOUS: "RELIGIOUS_DT_RADIUS", M_PERSON_SPY: "SPY_DT_RADIUS",
	M_PERSON_SUPER_WARRIOR: "SUPER_WARRIOR_DT_RADIUS",
	M_PERSON_MEDICINE_MAN: "MEDICINE_MAN_DT_RADIUS",
}

# =============================================================================
# STATES  (the byte at +0x2c; the think's switch is `state - 1`)
# =============================================================================
#
# The engine has 44 of them. Named here are only the ones whose handler this
# project has actually read; the rest stay numbers on purpose.
#
const STATE_NONE := 0            # not running at all — the turn loop skips it
const STATE_SINK := 2            # in water and going under (0x4d5b60)
const STATE_DEATH := 3           # dying (0x4d5cf0) — see People._die
const STATE_CONVERTED := 8       # being preached at (set by 0x512396)
const STATE_IDLE := 10           # the default for every owned person type
const STATE_CAST := 0x16         # the shaman's spell pose (0x4c1c19)
# 0x2b - the Guard Post's bystanders SCATTER (FUN_004e2fe0, combat.md 22.11):
# a random heading at walking speed with the FLEE animation for 12 turns, then
# the type's default state.
const STATE_SCATTER := 0x2b
const STATE_STUNNED := 0x1a      # knocked down by a shockwave (0x50c8f5)
# 0x23 - INTERRUPT / STAND ASIDE. Enter (0x4d2f81): `+0x70 = 0x18`, speed 0,
# the stand animation (`+0x78 ? row 4 : row 0`, FUN_004d3ff0), and the person is
# turned to face the local camera (FUN_004eee50, People._face_camera). Think (case at
# 0x4d39b3): `--+0x70`, while > 0 stay; then his type's default state
# (`typerec[+0x00]`; the shaman's 0x27 while Armageddon runs), changed through
# the epilogue at 0x4d3ae1, which a `+0x0e & 0x10` lock refuses. Entered by
# FUN_004ba940 (the plan's crew on a player's cancel) and FUN_004e3300.
const STATE_STAND_ASIDE := 0x23
const STAND_ASIDE_TURNS := 0x18
const STATE_SWAMPED := 0x1b      # swallowed by a swamp (0x511489)
const STATE_WILD_IDLE := 8       # the wild man's default
# 31 — DEATH BY AREA EFFECT. The only state `+0x0c & 8` can put you in
# (FUN_004d43a0 @0x4d4464), and the only consumer of that bit anywhere.
# think FUN_004d9080 @0x4d9080, enter FUN_004d8fc0 @0x4d8fc0; both read in
# full 2026-08-08 and written up in docs/formats/spell-damage.md 6.
# It is NOT an instant kill: the victim runs about at speed 110 losing
# LIFE/32 health a turn, so a full-health brave burns for 32 turns and one
# spawned at the low end of the randomised max for 24. The 70-turn timer at
# +0x70 outlives that by design — reaching it means you SURVIVED.
const STATE_AREA_DEATH := 0x1f
# 0x2c — struck by lightning (0x511f70 puts the victims here): case 0x2c at
# 0x4d3a80 counts `+0x2d` up; at 2 the anim of action row 27
# (`word[0x5a6f36 + 2*subtype]`), at 18 DEATH. Its state flags (0x65) skip the
# health check, so the timer alone kills.
const STATE_ZAPPED := 0x2c
const ZAP_ANIM_AT := 2
const ZAP_DEATH_AT := 0x12

# THE PER-STATE FLAGS BYTE — `(&DAT_005a6f79)[state * 5]`, read at 0x4d39ad:
#
#     if (((&DAT_005a6f79)[person[+0x2c] * 5] & 1) == 0) FUN_004d43a0(person)
#
# Bit 0 means "this state runs WITHOUT the health, regeneration and death
# check". Reading it out settles a question the substrate has to answer: a
# person who is already dying must not be re-killed, and a person the swamp
# has swallowed must not heal out of it on the same turn the credit is
# recorded. The table says both, plus the cast pose:
#
#     2 SINK, 3 DEATH, 0x16 CAST, 0x18, 0x1b SWAMPED, 0x1c, 0x25, 0x28,
#     0x2a, 0x2c
#
# The other bits are DECODED (ai_worship_residue.md §8): 0x02 may get bored,
# 0x04 entering releases the standing slot, 0x08 available/jobless, 0x10 CLEAR
# = entering clears the fight target, 0x20 not convertible by a sermon, 0x40
# never scans for enemies, 0x80 no reader. Kept as the engine's bytes.
const STATE_FLAGS := [
	0, 10, 101, 101, 6, 64, 64, 4, 0, 64, 4, 80, 16, 14, 112, 64,
	64, 10, 14, 10, 100, 8, 65, 100, 101, 116, 100, 69, 97, 100, 8, 96,
	0, 128, 0, 0, 64, 97, 64, 96, 97, 96, 97, 4, 101, 0, 0, 0,
]

# The SECOND byte of the same five-byte rows (`0x5a6f7a + 5*state`), read from
# D3DPopTB.exe 2026-10-15 for the ordinary units' target picker, whose person
# rule refuses a state with bit 4 (FUN_0051c4c0, firewarrior.md section 5):
# the death and dying states (3, 24, 26, 27, 31), 37, 39..42 and 44. Only the
# bit-4 test is read anywhere here; the other bits are named at their sites in
# docs/formats/person-states.md section 8.
const STATE_FLAGS1 := [
	0, 16, 32, 36, 16, 0, 0, 0, 0, 0, 27, 16, 16, 16, 16, 0,
	0, 24, 24, 24, 32, 16, 2, 33, 36, 33, 36, 36, 32, 32, 16, 36,
	0, 16, 0, 16, 17, 4, 0, 36, 38, 4, 36, 25, 4, 0, 0, 0,
]
const STATEFLAG1_NO_PICK := 0x04
# Byte +1 bit 0x02 (the dword test `ebp & 0x200` at 0x4d286b in the state-enter
# prologue FUN_004d2740): SET keeps the walking speed `+0x5f` across the state
# change, CLEAR rolls a fresh one. Set only for states 10 (command execution),
# 22 (cast) and 40 - the rest of the 48 re-roll on every entry.
const STATEFLAG1_KEEP_SPEED := 0x02


static func state_keeps_speed(state: int) -> bool:
	if state < 0 or state >= STATE_FLAGS1.size():
		return true            # an unknown state: leave the speed alone
	return (int(STATE_FLAGS1[state]) & STATEFLAG1_KEEP_SPEED) != 0


# `0x5a6f7a[state*5] & 4` — the ordinary picker refuses such a person.
static func state_refuses_pick(state: int) -> bool:
	if state < 0 or state >= STATE_FLAGS1.size():
		return false
	return (int(STATE_FLAGS1[state]) & STATEFLAG1_NO_PICK) != 0


# `+0x76 & 0x800`, "RESERVED FOR TRAINING" (ai_worship_residue.md section 7):
# set by the TRAIN (6) and BUILD_VEHICLE (16) tasks on every person they gather
# and by command 8 on its first step into a trainer (BLDG +0x48 & 1); cleared by
# every state entry (the prologue's `and word [esi+0x76], 0xf51f`, 0x4d282a).
# Read by the house finder's first pass, the TRAIN re-gather and the AI gather
# sweeps (`+0x76 & 0x804`).
const RESERVED_TRAIN := "reserved_train"


const STATEFLAG_NO_HEALTH_CHECK := 0x01
# The remaining byte-0 bits (ai_worship_residue.md section 8, B-AIW9): every
# reader is named; 0x80 has none.
const STATEFLAG_MAY_BORED := 0x02        # FUN_004d9bd0 0x4d9bf5: idle volunteering
const STATEFLAG_RELEASES_SLOT := 0x04    # FUN_004d47d0 0x4d47e5: entering frees the standing slot
const STATEFLAG_AVAILABLE := 0x08        # FUN_004f25b0 and ~30 AI / spell sites: jobless
const STATEFLAG_KEEPS_FIGHT_TARGET := 0x10  # CLEAR = entering clears the fight target (0x4d2837)
const STATEFLAG_NOT_CONVERTIBLE := 0x20  # FUN_0043abf0 0x43acf2: a sermon skips him
const STATEFLAG_UNUSED := 0x80           # no reader anywhere in the exe
# Byte +0 bit 0x40: the enemy scan's gate FUN_004d44e0 refuses a person in such
# a state (`test [0x5a6f79 + 5*state], 0x40 ; jne refuse` at 0x4d4599).
const STATEFLAG_NO_SCAN := 0x40


# Whether this state skips FUN_004d43a0 — regeneration, the wounded flag, and
# the health < 1 death transition.
static func skips_health_check(state: int) -> bool:
	if state < 0 or state >= STATE_FLAGS.size():
		return false
	return (int(STATE_FLAGS[state]) & STATEFLAG_NO_HEALTH_CHECK) != 0


# `0x5a7091 + 50*subtype`, byte 0: the person-type flags (read from the exe;
# sim/Combat.gd keeps the same row for its scan gate's bit 8). Bit 4 exempts a
# type from the standing-slot release below: only the shaman (subtype 7, 0x1d)
# has it, so she keeps her slot through every state change.
const PERSON_TYPE_FLAGS := [0x00, 0x00, 0x08, 0x0a, 0x4a, 0x08, 0x38, 0x1d, 0x11]
const TYPEFLAG_KEEPS_SLOT := 0x04


# FUN_004d47d0's gate, called from the enter prologue FUN_004d2740 (0x4d284f)
# on EVERY state change, with `+0x2c` already the NEW state:
#     if (P[+0x76] & 1) && (stflags[new].byte0 & 4) && !(type[sub][+0x2d] & 4)
# The caller tests `+0x76 & 1` (he holds a slot). DECODED, idle_movement.md 3.6.
static func state_releases_slot(state: int, subtype: int) -> bool:
	if state < 0 or state >= STATE_FLAGS.size():
		return false
	if (int(STATE_FLAGS[state]) & STATEFLAG_RELEASES_SLOT) == 0:
		return false
	var tf: int = int(PERSON_TYPE_FLAGS[subtype]) if subtype >= 0 and subtype < PERSON_TYPE_FLAGS.size() else 0
	return (tf & TYPEFLAG_KEEPS_SLOT) == 0


# Whether a person in this state may never start a fight (FUN_004d4690's gate).
static func state_blocks_scan(state: int) -> bool:
	if state < 0 or state >= STATE_FLAGS.size():
		return false
	return (int(STATE_FLAGS[state]) & STATEFLAG_NO_SCAN) != 0

# =============================================================================
# FLAGS
# =============================================================================
# +0x0c
#
# THE TWO AREA-EFFECT BITS. `FUN_0044f2f0 @0x44f2f0` is the engine's ONE area
# notification and it ORs these into every thing standing in a square block:
# bit 2 for `flags & 1` ("your ground moved") and bit 3 for `flags & 2`
# ("die"). A building consumes both; a person consumes only the die bit, in
# `FUN_004d43a0 @0x4d4464`, and is put into STATE_AREA_DEATH.
#
# We OR both in for a person anyway, exactly as the engine does — bit 2 has no
# person-side reader that I found (the only one I can name is the building
# think at 0x4032fc), and storing what the engine stores costs nothing and
# asserts no absence.
const FLAG_GROUND_MOVED := 0x4   # set 0x44f3b9 (mask built at 0x44f307)
# `+0x0c & 0x2000`: "KNOCKED THIS TURN" (idle_movement.md 17.2) - set from
# OUTSIDE the person's think wherever the physics' ballistic pre-step is armed
# (tornado release, angel throws, shockwave, fireball, melee). With
# FLAG_GROUND_MOVED it is a PULSE: cleared at the foot of his think (0x4d3cf0).
# `+0x0c & 0x80`: "STEER BY HEADING" (idle_movement.md 17.8) - the wanted
# direction is the WORD `+0x57` itself; clear, it is atan to the point
# (+0x57, +0x59). Cleared by every point-walk start. Wild.F_ANGLE and
# CantGetThere.F_HEADING are this bit.
const FLAG_STEER_HEADING := 0x80
const FLAG_KNOCKED := 0x2000
const FLAG_PULSES := 0x2004      # the `& 0x2004` every gate reads
const FLAG_DIE := 0x8            # set 0x44f3b9 / 0x50e5d3, consumed 0x4d4464
const FLAG_DYING := 0x80000      # skip the health/death check (0x4d43ba)
# Nothing may change `+0x2c`. The die-bit path refuses a locked person
# (0x4d4479), and so does the ordinary death transition, which CLEARS it first
# (`and edi, 0xffefffff` at 0x4d449d, then a test that can no longer fire).
const FLAG_LOCKED := 0x100000
const FLAG_IN_BUILDING := 0x800000   # +0x0c, inside a building (guard-tower.md 2.2)
# +0x10
const FLAG2_INVISIBLE := 0x1000  # (0x4d3a0e)


# FUN_004da170 — an invisible person is SEEN: when `+0x10 & 0x1000` is set,
# sound event 0x35 (Invisoff) at him and the bit cleared (0x4da175..0x4da185),
# then only draw bits (+0x35). Called when he fires (a firewarrior's volley),
# when a sermon sweep catches someone (0x43ab62) and on spy discovery. The
# countdown +0xa3 runs only while the bit is set (`and eax, 0x1000 ; jz` at
# 0x4d3ba7), so it stops dead; ours zeroes it, which every reader of
# `invisible_turns` sees the same way. True when he was invisible.
static func reveal(p: Dictionary) -> bool:
	if (int(p.get("flags2", 0)) & FLAG2_INVISIBLE) == 0:
		return false
	p["flags2"] = int(p["flags2"]) & ~FLAG2_INVISIBLE
	p["invisible_turns"] = 0
	return true
# `+0x10 & 0x80`: "NOT SELECTABLE IN THIS STATE" (combat.md 22.6, DECODED
# 2026-10-21). FUN_004d2740 (the state enter) clears it on every entry
# (`&= 0xffff7f7f`; the ANGEL, subtype 8, clears only 0x8000 and keeps it) and
# the entries of NOT_SELECTABLE_STATES set it and deselect the person
# (FUN_00445750). Readers are all selection: cmd 0x79 (0x440c97), the vehicle
# picker (0x4516b5), FUN_004e31f0 (0x4e324d) and FUN_004e3430.
const FLAG2_NOT_SELECTABLE := 0x80
# Listening (0x17), whirlwind (0x18), stunned (0x1a), area death (0x1f), 0x25,
# celebrate (0x29, not the shaman), and — found by the register-store sweep
# (popwrites.py +0x10 --bit=0x80, REG rows) — 0x28 (`FUN_004e05e0`, `0x4e0616`)
# and 0x2a, the prison (`FUN_004e2770`, `0x4e27b5`), both after the deselect.
# The Vault (command 0x21, `no_orders`) and Armageddon's re-create set it by
# other paths.
const NOT_SELECTABLE_STATES := [0x17, 0x18, 0x1a, 0x1f, 0x25, 0x28, 0x29, 0x2a]
# ...and with NO deselect: `FUN_004ef100` (`or edx, 0x80` at 0x4ef119, stored
# 0x4ef122), the first call of the SINK (2) and SWAMPED (0x1b) enters. A
# person already selected stays selected; no picker can take him.
const NOT_SELECTABLE_KEEP_SEL := [2, 0x1b]


# FUN_004e3430(p, shift): may a picker take this person?
#   !(+0x10 & 0x80) && (!(+0x10 & 0x800) || shift)
# - the People tab's plain picks skip Ghost Army ghosts and Shift takes them.
# The Library walk-in's `no_orders` IS its `+0x10 |= 0x80` (0x43c9c2).
static func selectable(p: Dictionary, shift := false) -> bool:
	var f := int(p.get("flags2", 0))
	if (f & FLAG2_NOT_SELECTABLE) != 0 or bool(p.get("no_orders", false)):
		return false
	return (f & FLAG2_GHOST) == 0 or shift
const FLAG2_SPAWNED := 0x800000  # set by the spawn path (0x4d59e9)
# DECODED 2026-08-04: `+0x10 & 0x800` marks a GHOST ARMY ghost. The engine says
# so itself — destroying such a person plays `SND_EVENT_GHOST_DIE` rather than
# an ordinary death.
#
# The two consumers already read here were both right about the behaviour and
# the guess drawn from them was wrong:
#   * the Vault's worship test (0x4faf71) refuses such a person outright;
#   * the Swamp's think (0x5114b9) DESTROYS him where it would have swallowed
#     anyone else — `FUN_004ef180` rather than state 0x1b.
# "Inside a building or a vehicle" fitted both and was a guess. A ghost fits
# them better and explains WHY: a ghost is not a real body, so it cannot pray
# and cannot be drowned in a swamp — it is simply removed. Two consumers
# agreeing narrows a field's behaviour; naming it needs a third witness that
# says what the thing IS, and the sound event was that witness.
const FLAG2_GHOST := 0x800
const FLAG2_UNPLACED := FLAG2_GHOST   # the old, wrong name — kept for callers
# HYPNOTISED. Set by Hypnotism's handler (`or [edi+0x10], 0x4000` at
# 0x50ebde); the person think steps `+0xac` down once per eight turns and, at
# zero, hands him back by creating a new person for the player byte at `+0xad`
# (FUN_004d92b0). Shield and Bloodlust both refuse a hypnotised target
# (0x5156e5 / 0x515685).
const FLAG2_HYPNOTISED := 0x4000
# +0x10 & 0x40000 — a CONVERT: set only on the brave Convert Wild makes
# (0x4d804b) and on the new person a preacher's conversion makes (0x4d8755).
# Boredom's branch (A) clears it and walks him home (idle_movement.md §6).
const FLAG2_CONVERT := 0x40000
# +0x14
const FLAG3_SHIELDED := 0x8000   # Magical Shield: damage is refused (0x4da093)
const FLAG3_WOUNDED := 0x1000    # health at or below a quarter (0x4d444e)
const FLAG3_BLOODLUST := 0x80000 # (0x4d3a95)

const OWNER_NONE := -1

# Sound events of the voice a selected person speaks.
const SELECT_VOICE_PREACHER := 0x57      # 87, v_pre_bow*
const SELECT_VOICE_SPY := 0x56           # 86, v_spy_bow*
const SELECT_VOICE_SHAMAN := 0x18        # 24, Sv_sel*
const SELECT_VOICE_OTHER := 0x58         # 88, v_bow*


# FUN_00489c40(player, thing, 1) @0x489c49..0x489ca8 — the voice when ONE person
# is selected: `thing[+0x2b]` 4 (preacher) -> 0x57, 5 (spy) -> 0x56, 7 (shaman)
# -> 0x18, anything else -> 0x58. The click that selects a person (command
# message 0x2a, 0x43ef7c) reaches it with the flag set at 0x43f0e2 and the
# dispatcher's epilogue (0x4422ad) makes the call.
static func select_voice_event(subtype: int) -> int:
	match subtype:
		M_PERSON_RELIGIOUS: return SELECT_VOICE_PREACHER
		M_PERSON_SPY: return SELECT_VOICE_SPY
		M_PERSON_MEDICINE_MAN: return SELECT_VOICE_SHAMAN
	return SELECT_VOICE_OTHER


# FUN_00489c40(player, thing, 0) @0x489ca9..0x489dcc — the voice when the
# selection CHANGES as a group (box select, the panel's unit cells and portrait).
# It is NOT one voice picked by who is selected: it counts the local player's
# selected people (0x418d70) and by subtype (0x418da0), then plays up to FOUR
# events back to back through 0x48a050(thing, event, 0), in this order, each
# only if its group is non-empty (jump tables 0x489dd4 / 0x489de4 / 0x489df4,
# entry 0 skips):
#   spies      (subtype 5):  1 -> 0x56, 2 -> 0x46, 3 -> 0x47, 4+ -> 0x48
#   preachers  (subtype 4):  1 -> 0x57, 2 -> 0x49, 3 -> 0x4a, 4+ -> 0x4b
#   shaman     (subtype 7):  any count -> 0x18
#   everyone else (total - spies - preachers - shaman): 1 -> 0x58, 2 -> 0x43,
#              3 -> 0x44, 4+ -> 0x45
# A selection of ONE person therefore reduces to select_voice_event.
const GROUP_VOICE_SPY := [0x56, 0x46, 0x47, 0x48]
const GROUP_VOICE_PREACHER := [0x57, 0x49, 0x4a, 0x4b]
const GROUP_VOICE_OTHER := [0x58, 0x43, 0x44, 0x45]


static func group_select_voice_events(spies: int, preachers: int, shamans: int,
		total: int) -> Array:
	var out: Array = []
	if spies > 0:
		out.append(GROUP_VOICE_SPY[mini(spies, 4) - 1])
	if preachers > 0:
		out.append(GROUP_VOICE_PREACHER[mini(preachers, 4) - 1])
	if shamans > 0:
		out.append(SELECT_VOICE_SHAMAN)
	var others := total - spies - preachers - shamans
	if others > 0:
		out.append(GROUP_VOICE_OTHER[mini(others, 4) - 1])
	return out


# The same, from a list of selected subtypes.
static func group_select_voice_for(subtypes: Array) -> Array:
	var sp := 0
	var pr := 0
	var sh := 0
	for st in subtypes:
		match int(st):
			M_PERSON_SPY: sp += 1
			M_PERSON_RELIGIOUS: pr += 1
			M_PERSON_MEDICINE_MAN: sh += 1
	return group_select_voice_events(sp, pr, sh, subtypes.size())


# A person's default state, `FUN_00402e30 @0x402e30`: table[subtype] + 0x00.
# The engine has one exception, and it is Armageddon (`[0x89d17c] & 2`): the
# shaman's default is 0x27 instead — 51 sites compute the fallback with that
# idiom (armageddon.md §4.3). `arma_mode` is that mode bit; sim/Armageddon.gd
# owns it and clears it at the tear-down.
const STATE_ARMAGEDDON := 0x27
static var arma_mode := false


# FUN_004e32a0, default_state_for(thing) — the state the command executor's
# no-command tail (FUN_00432590 0x432a5d, its only caller) hands a person whose
# job is done. DECODED (docs/formats/victory-and-endgame.md B.2): 0x29, the
# celebration, once the game is decided and the celebration claims him (won:
# his owner is the winner; lost: at most one tribe survives — `celebrate`,
# Celebration.claims); otherwise the person type's byte +1 (0x5a7065 +
# 0x32*model; read from the exe through gamedata/building_types.json's raw
# records): 0x11 (17, jobless) for every tribal person, 8 for a wild man, 0x1c
# for the angel. (+0 is `idle_state`, the state a new person starts in.)
const DONE_STATE := [0, 8, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1c]
const STATE_CELEBRATE := 0x29


static func default_state_for(subtype: int, celebrate: bool) -> int:
	if celebrate:
		return STATE_CELEBRATE
	return int(DONE_STATE[subtype]) if subtype >= 0 and subtype < DONE_STATE.size() else 0


static func idle_state(subtype: int) -> int:
	if arma_mode and subtype == M_PERSON_MEDICINE_MAN:
		return STATE_ARMAGEDDON
	return int(_rec(subtype)["idle"])


static func has_health(subtype: int) -> bool:
	return (int(_rec(subtype)["flags"]) & TYPEFLAG_HAS_HEALTH) != 0


static func _rec(subtype: int) -> Dictionary:
	if subtype < 0 or subtype >= TYPE_TABLE.size():
		return TYPE_TABLE[0]
	return TYPE_TABLE[subtype]


static func type_name(subtype: int) -> String:
	if subtype < 0 or subtype >= TYPE_NAMES.size():
		return "?"
	return TYPE_NAMES[subtype]


# =============================================================================
# THE CURRENT COMMAND — `person[+0xa7]`, decoded 2026-10-13
# (docs/formats/person-states.md §2.7; docs/engine/mana.md §4c).
#
# +0xa7 caches the TYPE of the command the person is executing. It has exactly
# two person writers in D3DPopTB.exe (whole-.text scan for stores to +0xa7;
# the rest are building and effect records): 0x43335f in FUN_00432df0, the
# command START, which copies the record's kind byte, and 0x43668a in
# FUN_004364d0, the slot RETIRE, which zeroes it unconditionally. START runs
# when a person enters state 10 holding a command (FUN_004d2740 case 10 ->
# FUN_00432260) and when the job selector FUN_004366b0 picks the next one;
# RETIRE runs when a command's handler reports it finished (0x432b94), when the
# queue is cleared (FUN_00436ca0 — every new player order at 0x4baa4d, every
# building ENTRY at 0x4d8112) and when an override is replaced. Nothing else
# touches it, so it is non-zero exactly while a command is held — in ANY state,
# not just state 10 — and zero from the turn that command finishes.
#
# Our people have no command layer, so this DERIVES the type from the fields
# each module already keeps for the activity that the engine runs as a
# command. It cannot go stale: the activity's own start and end are the
# command's. Precedence follows what replaces what (a new order clears the
# queue; worship and the Vault are the only commands whose walks keep them).
const CMD_NONE := 0
const CMD_MOVE := 3             # FUN_004336c0; finishes on ARRIVAL (FUN_0043bb60)
const CMD_BUILD := 6            # the construction crew (FUN_00495520)
const CMD_GATHER := 7           # fetch wood from a tree or pile (FUN_004340a0)
const CMD_ENTER := 8            # walk into a building (FUN_00434610)
const CMD_BOARD := 0x16         # board a vehicle (FUN_00435160; Main `board`)
const CMD_ATTACK := 0x15        # FUN_0051e5e0 / FUN_0051e9a0 push it on a scan hit
const CMD_PRAY := 0x1b          # worship at a head (FUN_0043bcc0)
const CMD_PREACH_TOWER := 0x1f  # preach from inside (FUN_004deff0)
const CMD_PREACH := 0x20        # sit down and preach (FUN_0051e7b0 -> 0x51e97f)
const CMD_VAULT := 0x21         # the Vault of Knowledge (FUN_0043c7a0)

static func command_type(p: Dictionary) -> int:
	if p.has("library"):
		return CMD_VAULT
	if p.has("worship"):
		return CMD_PRAY
	if int(p.get("preach", 0)) != 0:
		return CMD_PREACH_TOWER if int(p.get("tower", 0)) != 0 else CMD_PREACH
	# The attacker holds 0x15 from the scan hit through the approach AND the
	# fight: nothing on the melee/duel path retires a command (only state 10's
	# executor and the queue clears do), so it survives until he is back in
	# state 10 and its handler finishes. The DEFENDER was never given one.
	# `cmd_fight` is the fight he joined as the aggressor (Combat._engage).
	if p.get("attack") != null or p.get("fw_target") != null \
			or int(p.get("fw_bldg", -1)) >= 0:
		return CMD_ATTACK
	var f := int(p.get("fight", 0))
	if f != 0 and f == int(p.get("cmd_fight", 0)):
		return CMD_ATTACK
	if int(p.get("plan", -1)) >= 0:
		return CMD_BUILD
	if p.has("gather"):
		return CMD_GATHER
	if int(p.get("to_hut", 0)) != 0:
		return CMD_ENTER
	# Command 0x16, get in that vehicle (FUN_00435160): Main holds it as `board`
	# from the order until he is aboard or the order fails (Main._board_step).
	if p.has("board"):
		return CMD_BOARD
	# The command QUEUE (sim/PersonCommands.gd, the engine's +0x8b slots): its
	# head is the current command, and +0xa7 = rec[0] is its type (set by the
	# command START, FUN_00432df0 0x43335f). That is how guard 0xb / patrol 0x19,
	# dismantle 0xa, the spy's 0xd / 0xf / 0x10, preach-at-a-point 0x11, board
	# 0x16, follow 0x1e and the rest count — not as a generic walk (3).
	var cq: Array = p.get("cmds", [])
	if not cq.is_empty() and cq[0] is Dictionary:
		var ct := int((cq[0] as Dictionary).get("type", 0))
		if ct != 0:
			return ct
	# Any other walk Main gives (player orders, AI orders, boredom's walk home,
	# a crew's bystander pushed off a site — FUN_00496220 mints 3 at 0x4965c6)
	# is command 3 — except Idle's standing-slot shuffle, which is state 19's
	# own walk with no command (`order_idle`, set by Main._order_unit).
	if bool(p.get("ordered", false)) and not bool(p.get("order_idle", false)):
		return CMD_MOVE
	return CMD_NONE
