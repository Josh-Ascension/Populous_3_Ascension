extends RefCounted
#
# BUILDINGS, and how the world knocks them down.
#
# Decoded in docs/formats/spell-damage.md; footprints in
# docs/formats/building-footprints.md. Pure simulation — nothing here knows
# what a building looks like. Main registers each placed building, drains the
# event list every turn and does the visual half.
#
# THE ONE IDEA WORTH KEEPING IN YOUR HEAD
# ---------------------------------------
# A terrain edit does NOT walk buildings and kill them. It raises a flag
# (`FUN_0044f2f0(1, coord, radius)`, the engine's only area notification) and
# the building decides for itself on its own next think. That split is why the
# sculpt brush, the volcano and Land Bridge all behave the same for free, and
# it is why implementing deformation without the notification produces exactly
# what the playtester reported: land moves, buildings float on unchanged.
#
# The building's own check (`FUN_00408080 @0x408080`, whose ONLY caller is the
# building think at 0x403301) re-measures the ground under its footprint and:
#
#   * DROWNS if more than 62.5% of the footprint is at or below sea level,
#   * SHATTERS if any footprint cell differs from the footprint's own mean
#     altitude by more than 200 raw units,
#   * otherwise DRAGS the disturbed cells back toward itself, 2 units per
#     check. That last part is not garnish: it is what stops a building dying
#     to a one-unit ripple, and it is why the original's huts sit on flat pads.
#     The game levels the ground under a hut *with the hut*, not before it.
#
# Fire is separate and simpler: a second bit (`flags & 2` to the same
# notification) puts the building into a fixed 48-turn burn-down. It is a
# COUNTDOWN, not a health pool — there is no hit-point field on a building.

const PopWorld = preload("res://sim/World.gd")
const BuildingTypes = preload("res://sim/BuildingTypes.gd")
const SmokeColumn = preload("res://sim/SmokeColumn.gd")
const BuildingLatch = preload("res://sim/BuildingLatch.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const BoatHutRepair = preload("res://sim/BoatHutRepair.gd")
const Frost = preload("res://sim/Frost.gd")   # OURS: the Blizzard's half-rate gate
const EnginePhysicsA = preload("res://sim/EnginePhysics.gd")

const TowerCoverage = preload("res://sim/TowerCoverage.gd")

const DOORS_PATH := "res://gamedata/smoke/smoke.json"
const FOOTPRINTS_PATH := "res://gamedata/footprints.json"

# --- thing flag word A (+0x0c) ----------------------------------------------
const FLAG_GROUND_MOVED := 0x4        # set 0x44f3b9, consumed 0x4032fc
const FLAG_DIE := 0x8                 # set 0x44f3b9, consumed 0x40330c
const FLAG_LOCKED := 0x100000         # nothing may change the state  0x403337
# +0x0c & 0x2000000: the think skips EVERYTHING (0x4032f5). It is set only by
# the state-5 enter (the sinking Vault, 0x4031b0) and the state-6 enter (a
# building RIDING a level rise/sink effect, 0x4f151b) - NOT by construction,
# which is state 1 and is not exempt from the ground check or the die bit
# (spell-damage.md 5, CORRECTED 2026-10-21). It was named
# FLAG_UNDER_CONSTRUCTION for months and Main stamped it on every shell.
const FLAG_EXEMPT := 0x2000000
# Deprecated alias, kept so a file that still names the old constant parses.
# Nothing sets the bit on a shell any more; ask `state == STATE_UNDER_CONSTRUCTION`.
const FLAG_UNDER_CONSTRUCTION := FLAG_EXEMPT
const FLAG_DESTROYED := 0x40000000    # 0x408821

# --- states (+0x2c), from the switch at 0x403527 -----------------------------
# State 1 is UNDER CONSTRUCTION (enter 0x4030ec -> FUN_00498140, which ATTACHES a
# plan - docs/engine/construction.md 2). It was misnamed STATE_DAMAGED for a
# while ("a hit building"): the engine has no damaged state, damage only moves
# +0x9e, so a damaged tower is still state 2 (finished) for the info popup.
const STATE_UNDER_CONSTRUCTION := 1
const STATE_NORMAL := 2
const STATE_COLLAPSE := 3             # terrain kill: 2 turns
const STATE_BURNING := 4              # fire: 127 turns, one 100-hp hit at 79
# 5 and 6 are the two EXEMPT states (their enters or `0x2000000 | 0x100000`):
# the used Vault of Knowledge sinking (FUN_00407060, Worship.gd keeps that one
# as its own record) and a building riding a level rise/sink (FUN_004f1530).
const STATE_SINKING := 5
const STATE_RIDING := 6
# OURS, not an engine state: a building whose wood ran out this turn
# (FUN_0040b130 / the tails of FUN_004092a0 and FUN_00408ab0 destroy it on the
# spot). Held only until turn()'s sweep hands Main the "destroyed" event, so
# that a death raised mid-iteration (or by the tornado, between turns) never
# erases from `items` while something is walking it.
const STATE_GONE := 0x7f

# --- destruction variant (+0x2d) ---------------------------------------------
const VARIANT_SHATTERED := 1          # 0x408828 with verdict 1
const VARIANT_DROWNED := 2            # verdict 2
const VARIANT_WOOD := 3               # OURS: hit points gone (FUN_0040b230's path)

# --- the building type table @0x5a7228, stride 0x4c --------------------------
# Every type 1..17 carries the same two numbers (docs/formats/spell-damage.md
# 5). The two STONE types do not: the Vault of Knowledge (18) and the prison
# (19) carry step 1024 and tolerance 2048 (`building_types.json` relevel_step /
# relevel_tol), and `typerec[+0x49] & 0x80`, which makes FUN_00408080 run
# every turn (0x4080b1) and skip the drowning verdict (0x40825e -> 0x4082a7).
# A tolerance of 2048 exceeds any possible altitude difference (0..1024), and a
# step of 1024 lands every cell on the building's Z in one call: a stone
# building is never shattered or drowned by land, and snaps its pad flat at
# the footprint's mean the turn the ground moves (docs/engine/decodes/
# monument_spells.md §3). These are the defaults for a type with no record.
const RELEVEL_STEP := 2               # typerec[+0x44]
const ALT_TOLERANCE := 200            # typerec[+0x46]
const STONE_TYPE_FLAG := 0x8000       # typerec[+0x49] & 0x80, i.e. the dword at +0x48
# `(count * 20) / 32 < under` at 0x408287 — integer, and the engine's own way
# round. 62.5%, but do not "simplify" it: the truncation is load-bearing on a
# 4-cell footprint (20*4/32 = 2, so 3 of 4 drowns and 2 of 4 does not).
const DROWN_NUM := 20
const DROWN_DEN := 32
const CHECK_MASK := 3                 # a test of +0x2e against 3 — one turn in four

# --- state 3, the collapse ---------------------------------------------------
const COLLAPSE_TURNS := 2             # +0x67 = 2 at the state-3 enter 0x40319c

# --- state 4, the burn-down --------------------------------------------------
const BURN_START := 0x7f              # +0xa7 = 0x7f at 0x40886a
const BURN_EJECT := 0x77              # occupants out and STUNNED  0x408ad1
const BURN_DESTROY := 0x4f            # the teardown               0x408b7b
const BURN_SOUND_UNTIL := 0x50        # BLDG_ONFIRE asked while the counter >= 80 (0x408b65)
const PERSON_LOCKED := 0x100000      # person +0x0c (byte +0x0e & 0x10), the state lock


# 0x408b16..0x408b39, per occupant at 0x77: the eject and `+0xa4 = 0x18` happen
# to everyone; the STUN (state 0x1a) only to a person whose state is not LOCKED
# (a byte test of p+0x0e against 0x10, nonzero skips) - so a Lightning-struck tower occupant
# (state 0x2c) keeps dying. Oracle burn_eject_lock (tests/lightning_tower_tests.gd).
static func burn_eject_stuns(p: Dictionary) -> bool:
	return (int(p.get("flags", 0)) & PERSON_LOCKED) == 0
# Sea-level exemption: the BOAT houses are allowed to stand in the water, so
# their footprint's flagged cells are measured against 0 instead of the
# building's own Z (0x408238, 0x408328). Types 13 AND 14 are both boat houses
# (they make boat subtypes 1 and 2); 14 was named SUBTYPE_BALLOON_HUT here until
# docs/engine/decodes/vehicles.md showed the balloon huts are 15 and 16 and the
# exemption is for 13/14 only. The behaviour was right, the name was not.
const SUBTYPE_BOAT_HUT := 13
const SUBTYPE_BOAT_HUT_2 := 14

# --- OCCUPANCY and POPULATION ------------------------------------------------
#
# Decoded 2026-08-08 from D3DPopTB.exe. The dwelling's operating think is
# `FUN_004055f0 @0x4055f0`, reached from the building think's per-type dispatch
# at 0x40353d (type flag bit 0x20 in the dword at `0x5a7270 + 76*type`).
#
# WANTING SOMEBODY (0x4055fd..0x405652):
#     want = ([+0xa6] + [+0xad]) < typerec[+0x20]      ; occupants + EN ROUTE
#     if (building[+0x14] & 0x40) want = 0
#     if (building[+0x2e] & 0xf)  skip                 ; ONE TURN IN SIXTEEN
# `+0xad` is the reservation count — people already walking here — and it is
# what stops six braves being called to a hut with one free bed.
#
# GETTING IN (`FUN_00407150 @0x407150`, the only writer of `+0xa6` upward at
# 0x407211):
#     if (person.owner != building.owner && !(typerec[+0x4a] & 0x10)) refuse
#     if (!(building[+0x9c] & 8)) refuse
#     find the first of six slots at +0x86 holding 0; none free -> refuse
#     ++[+0xa6] ; slot = person's pool index [+0x24]
# and the caller (0x434d02) only enters when the person has ARRIVED: both
# |dest - pos| < 0x70 position units, i.e. within 0.22 of a cell on each axis.
#
# COMING OUT is `FUN_00407490`, a decrement of the byte at +0xa6 at 0x407511 — already
# modelled above by the collapse and burn-down ejections.
#
# THE BIRTH (0x406190): the dwelling think creates thing type 1 — a PERSON —
# in a batch, subtype 2 (M_PERSON_BRAVE) for the first `n` and the type
# record's own output subtype `+0x31` for the rest. So a hut with an output
# subtype TRAINS its occupants into that type, and a plain dwelling breeds
# braves.
#
# THE RATE is DECODED (2026-08-23, docs/engine/construction.md 4), and it was
# not in the dwelling think at all — which is why the note that used to stand
# here pointed at three wrong addresses. `FUN_0041b0c0`/`+0x96`/`+0x98` are the
# TRAINING price and what has been paid toward it; the "stride-10 word table at
# 0x5a707f" is the person type table at 0x5a7064 stride 50, field +0x1b, used
# as a divisor because training costs CONV points. None of them is breeding.
#
# Breeding is `FUN_00404c80 @0x404c80`, called unconditionally for every
# OPERATING building from the building think at 0x40358b, with its own
# accumulator at `building[+0xa4]`:
#
#     if (!(typerec[+0x49] & 4)) return             ; only dwellings   0x404c98
#     if (building[+0x2e] & 3) goto birth           ; ONE TURN IN FOUR 0x404ca6
#     ok = population_headroom(owner)                                  0x404cac
#     if (!ok) { [+0xa4] = 0; goto birth }                             0x404cbb
#     need = sprog_interval(owner, type)                               0x404cca
#     [+0xa4] += ((occupants + 1) << 9) >> 8        ; = 2*(occupants+1) 0x404cdc
#     if ([+0xa4] >= need) { raise the birth bit; [+0xa4] = need }      0x404d04
#   birth:
#     if (birth bit) { clear it; if (!ok) skip; [+0xa4] = 0; spawn a brave }
#
# TWO CONSEQUENCES THIS PROJECT HAD BACKWARDS.
#
# AN EMPTY HUT STILL BREEDS. The `+1` (an increment at 0x404ce3) is not a rounding
# guard — there is no occupancy gate anywhere in the routine, so an empty
# dwelling accrues 2 a tick and a full small hut 8, i.e. a quarter rate rather
# than none. `formats/hut-occupancy.md`'s "our huts stay empty — which also
# means no breeding" is wrong, and so was `_produce_turn`'s early return.
#
# THE BIRTH BIT NEVER SURVIVES A CALL. It is raised at 0x404d04 and consumed at
# 0x404d26 in the same invocation, so the birth always lands on the same turn
# the accumulator fills, and the `if (!ok)` at the birth test is unreachable
# from the mask-skip path. It is an intra-call goto, not persistent state —
# which is why nothing below stores it.
#
# The interval is `FUN_0041b3f0 @0x41b3f0`: `(pct8_8 * typerec[+0x3c]) >> 8`,
# where pct8_8 is SPROG%_POP_BAND_* as 8.8 and the band is `(pop + 1) / 10`
# clamped to 0..19. `typerec[+0x3c]` is the field two decodes disagreed about;
# sim/BuildingTypes.gd carries the resolution and the runtime value.
const OCC_SLOTS := 6              # six slots at +0x86
const RECRUIT_MASK := 0xf         # a test of +0x2e against 0xf — one turn in sixteen
const ENTER_UNITS := 0x70         # a compare with 0x70 at 0x434d11
const UNITS_PER_CELL := 512       # sim/Person.gd's thing position scale
const QUEUE_RANGE_UNITS := 0x538  # command 8 sub 1's queue window, both axes (0x4349c5)
const WALKIN_MAX := 0x78          # +0xad saturates here (0x434cdf)
const WALKIN_WINDOW := 16         # +0xae: building turns a walk-in stays counted
const M_PERSON_BRAVE := 2         # the subtype a dwelling breeds (0x40611b)
const M_PERSON_MEDICINE_MAN := 7  # the shaman; never evicted (0x4c89f0)
const SPROG_BANDS := 20           # SPROG%_POP_BAND_xx_yy, 5% apart

# --- WHO is inside, not just how many ----------------------------------------
#
# The six slots at building `+0x86` hold the OCCUPANTS' pool indices, and two
# separate consumers read the occupant's SUBTYPE back out of them:
#
#   0x004e67f5   PUT_PERSON_IN_DT's refusal — walk the slots, and if any
#                occupant's `[thing+0x2b]` equals the requested subtype, or is
#                7 (the shaman), issue no task at all.
#   0x004c89b4   the same task's state 0 — walk the slots and EJECT
#                (`0x00407490`) every occupant whose subtype is neither of the
#                two wanted ones nor 7.
#
# A plain counter cannot answer either question, and `occupants` was one until
# 2026-08-17. `lodgers` holds the person RECORDS (sim/People.gd's own
# dictionaries, so there is one source of truth for a person) in slot order;
# a caller with no record to hand may still pass none, and that slot reads
# back as subtype -1 rather than pretending to be somebody.
const NO_SUBTYPE := -1

# id -> Dictionary. `id` is whatever the caller wants to key by; Main uses the
# node's instance id, because a GDScript Dictionary key is hashed by CONTENT
# and a live entity's contents change every tick (CLAUDE.md).
var items := {}

# Drained by Main every turn. Each entry is a Dictionary with "kind" and "id".
var events: Array = []
# Events raised BETWEEN turns — by enter(), which Main calls from its own walk
# — wait here for the next turn() to hand them over. turn() starts by clearing
# `events`, so one appended there directly would be lost unseen.
var pending_events: Array = []

var _shapes: Array = []
var _models := {}
# `+0x24`, the thing's POOL INDEX, which collapse_tribe staggers on: `pool`,
# from sim/ThingPool.gd (audit E5; docs/engine/decodes/thing_pool.md). A
# building (type flag `0x5a6832[3*type] & 1`) always takes the LOW free list
# (index < 640). `tno` is the old registration counter, kept only as the
# stand-in when no pool is wired (a unit test of this module alone).
var _next_tno := 1
# The world the last turn() ran on — the building's death writes the ground
# (FUN_0040b230's scorch) and the tornado reaches damage_building between turns.
var world_ref = null
# FUN_0040b6d0 at a boat house's creation (subtypes 13 and 14, p = 0): clears the
# dock flag on a radius-4 disc round it. Main hands in World.dock_clear_disc.
var dock_clear: Callable = Callable()
# The building footprint stamp FUN_00403a00 (sim/SceneryLight.gd stamp_building):
# Main hands in its SceneryLight. Mode 1 on register (creation, 0x4036e1, and the
# state-2 enter 0x404be6) and whenever the stage +0x78 changes (FUN_004ba2c0,
# 0x4ba37d); modes 0 then 4 on unregister (FUN_00403860, 0x4038c6 / 0x4038d1).
var light = null
# The plan registry (sim/Construction.gd), set by Main. FUN_00498140 ("give
# this building a shell") creates a PLAN thing for a hit building, and the
# repair is that plan's ordinary build phase — docs/engine/decodes/
# building_repair.md. Null (most unit tests): a hit building still enters
# state 1, with no plan to bring it back.
var construction = null
# The engine PRNG (`[0x89d178]`, ror 13). Its two draws here — the tribe
# collapse's pool fill (0x403456..0x403468) and a smoke column's life
# (FUN_005119d0, 0x5119f4..0x511a21) — both step the GAME stream, so Main sets
# `game_rand` to People.rand; `seed` is the stand-alone copy a unit test (or
# the oracle's staged seed) drives when nothing is wired.
var seed: int = 0x0b17d1e5
var game_rand: Callable = Callable()


# THE BUILDING CREATE'S DRAWS on the game RNG (FUN_00403610; rng_parity.md
# §2; oracle `bldg_create_draws`, the creator run whole in tools/exe_game.py):
#   1. FUN_0040b170: a type with typerec[+0x49] & 0x20 (the three dwellings)
#      draws once for its model variant (rng % 3) — an upgrade too, whose
#      pushed shape then overrides +0x63 (the draw is spent, not used);
#   2. 0x403756: unless the pushed creation record's [4] names an existing
#      emitter (`keep_emitter`), a type with typerec[+0x1e] != 0 (Medium and
#      Large hut) draws a smoke roll and, on (rng & 0xf) >= 10, creates its
#      hut add-on, a 6/9 thing, whose create FUN_004fc330 draws
#      `rng % 3 + 1` and, unless that is 3, one more (`& 1`). The emitter then
#      sits in state 7, whose think is empty (FUN_004fa8f0 case 6).
# `rand` returns the whole rotated word (People.rand). Returns the variant
# draw, or -1 for a type that does not draw one.
static func create_draws(subtype: int, rand: Callable, keep_emitter := false) -> int:
	return int(create_draws_ex(subtype, rand, keep_emitter)["rng"])


# The same draws, also saying whether the create made a hut add-on:
# {"rng": the variant draw or -1, "emitter": true when the smoke roll made one}.
# `keep_emitter` is the pushed record's [4] != 0 (0x403740): the plan's
# handover pushes 0 (0x4b8a26), so a building completed from a plan rolls; an
# upgrade pushes the old hut's emitter link +0x94 (0x4051d1..0x4051e2), so a
# Medium hut that has one hands it on and the Large hut rolls nothing
# (level1_hut_race.md §20). The variant is `rng % 3` (FUN_0040b170).
static func create_draws_ex(subtype: int, rand: Callable, keep_emitter := false) -> Dictionary:
	var v := -1
	var made := false
	var n := 0
	var k := -1
	if subtype >= 1 and subtype <= 3:
		v = int(rand.call())
	if (subtype == 2 or subtype == 3) and not keep_emitter:
		if (int(rand.call()) & 0xf) >= 10:
			made = true
			# FUN_004fc330 (0x4fc38b, 0x4fc3d1): n = rand % 3 + 1 picks the
			# model (1 windmill, 2 store hut, 3 Nodding Donkey); k = 2 for
			# n == 3 with no draw, else rand & 1 (slot 3 + k).
			n = (int(rand.call()) % 3) + 1
			k = 2 if n == 3 else (int(rand.call()) & 1)
	return {"rng": v, "emitter": made, "addon_n": n, "addon_k": k}


# FUN_004050c0's create of the bigger hut (0x405185..0x405206): the record's
# shape `+0x63 + 1` keeps the old variant (the variant draw is spent and
# discarded) and its [4] is the old hut's emitter link +0x94, which the new hut
# takes over (0x403804) instead of rolling smoke. Returns create_draws_ex's
# dictionary with "emitter" = whether the NEW hut has an emitter (handed on or
# just made). Oracle `plan_shell_create`, mode 1.
static func upgrade_draws(into: int, rand: Callable, old_emitter: bool) -> Dictionary:
	var d := create_draws_ex(into, rand, old_emitter)
	d["emitter"] = old_emitter or bool(d["emitter"])
	return d


func rand() -> int:
	if game_rand.is_valid():
		return int(game_rand.call())
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed

var _doors := {}                  # model -> per-orientation door points (smoke.json)
var _seats := {}                  # model -> [pivot.x - min.x, pivot.z - min.z] (OBJS)
var _loaded := false
var _constants = null

# The RUNTIME building type table — see sim/BuildingTypes.gd for why every
# per-type number comes from here instead of a const in this file.
var types = null

# The tribe's current population and its limit, set by the caller each turn.
# Only used to pick the SPROG%_POP_BAND row, which is the engine's own way of
# slowing growth as the tribe fills up.
var pop_now := 0
# FUN_0041b240 sums the population of the player it is asked about — every
# tribe's huts breed against THEIR OWN tribe's count. One shared `pop_now`
# (the local player's) made an enemy's headroom test compare its limit with
# YOUR population, so while your tribe stayed small theirs never reached its
# cap (2026-10-06: left running, the enemy outgrew its huts). Main fills
# this for every tribe each building turn; `pop_now` stays as player 0's.
var pop_by_owner := {}


# --- guard-tower coverage (docs/engine/guard-tower.md section 12) ---------------
# `byte [0x96eace]`: bit 1 << owner when that tribe's tower gained or lost a
# person, or was torn down. Rebuilt once, at the turn's tail (turn()), for just
# those tribes, then cleared.
var towers_changed := 0
var coverage := TowerCoverage.new()


func _touch_tower(b: Dictionary) -> void:
	hut_log_sub = int(b.get("subtype", -1))
	hut_log_id = int(b.get("id", -1))
	if int(b.get("subtype", -1)) == TowerCoverage.BUILDING_TOWER:
		var o := int(b.get("owner", -1))
		if o >= 0 and o < 4:
			towers_changed |= 1 << o


func pop_of(owner: int) -> int:
	if pop_by_owner.is_empty():                      # unit tests set pop_now only
		return pop_now
	return int(pop_by_owner.get(owner, 0))
var pop_limit := 0


func _init(constants = null) -> void:
	_constants = constants
	types = BuildingTypes.new()
	types.load_file()
	_load_footprints()


# Converted assets must be read at runtime, not `load()`ed — Godot's import
# pipeline only runs in the editor (CLAUDE.md).
func _load_footprints() -> void:
	if not FileAccess.file_exists(FOOTPRINTS_PATH):
		push_warning("Buildings: %s missing — run tools/convert_footprints.py"
			% FOOTPRINTS_PATH)
		return
	var f := FileAccess.open(FOOTPRINTS_PATH, FileAccess.READ)
	if f == null:
		return
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("Buildings: footprints.json did not parse")
		return
	_shapes = parsed.get("shapes", [])
	_models = parsed.get("models", {})
	_seats = parsed.get("seats", {})
	_loaded = not _shapes.is_empty()
	# The door table rides in the SHAPES export tools/convert_smoke.py writes
	# (its door_point / door_from_anchor). Optional: no file, no doors, and
	# door_point answers null.
	if FileAccess.file_exists(DOORS_PATH):
		var d = JSON.parse_string(FileAccess.get_file_as_string(DOORS_PATH))
		if typeof(d) == TYPE_DICTIONARY:
			_doors = d.get("doors", {})


# A building's DOOR — `FUN_004044b0 @0x4044b0`, the point every walk-in heads
# for (housing, training, the Vault's Library, worship at a building):
#     x = (thing.x & 0xfe00) - SHAPES[+2]*0x100 + s8(SHAPES[+6])*0x40
# i.e. in grid cells `anchor + door_grid[orientation]`, continuous; `floor()`
# of it is the door's cell. The record is per ORIENTATION (OBJS +0x2c picks
# it), and it rotates about the anchor cell's centre while the footprint mask
# does not — so facings 2 and 3 usually put the door on the footprint's own
# edge row rather than just outside it. That is the data, not a bug of ours
# (all 97 models: facings 0/1 one cell outside every time; 2/3 on the edge row
# for 69 and outside for 28; never deeper — test_popup_points_and_bars).
# `which` = "front_grid" gives 0x404420's twin point.
func door_point(b: Dictionary, which := "door_grid") -> Variant:
	var model := String(b.get("model", ""))
	if not _doors.has(model):
		return null
	var per: Array = _doors[model]
	var o := facing_of(int(b.get("angle", 0)))
	if o >= per.size() or per[o] == null:
		return null
	var p: Array = (per[o] as Dictionary).get(which, [])
	if p.size() < 2:
		return null
	return Vector2(float(int(b["gx"])) + float(p[0]),
		float(int(b["gy"])) + float(p[1]))


# WHERE THE MODEL IS DRAWN - `FUN_00403d50 @0x403d50`, the SEAT, run once
# when the building is created (0x4036d6). It moves the thing's position
# (+0x3d/+0x3f, the model's draw origin - FUN_004708d0 adds it to every
# rotated vertex) from the anchor corner (+0x7a/+0x7c, `x & 0xfe00`) by two
# terms, both switched on the facing `angle >> 9` (jump tables 0x403edc and
# 0x403eec). With p = OBJS(+0x30 - +0x20), q = OBJS(+0x34 - +0x24) (pivot
# minus bbox min) and the facing's SHAPES record (w, h, org):
#     facing 0: ( p,         q        ) + ( -C,    -D    ) * 0x100
#     facing 1: ( q,        -p + 0x200) + ( -C,    B - D ) * 0x100
#     facing 2: (-p + 0x200, -q + 0x200) + ( A - C, B - D ) * 0x100
#     facing 3: (-q + 0x200,  p       ) + ( A - C, -D    ) * 0x100
#     A = 2w - 6, B = 2h - 6, C = org.x - 2, D = org.y - 2
# The first term is the pivot rotated a quarter turn per facing in the same
# sense as the model (docs/formats/models.md "Model orientation"); the second
# re-centres it on the footprint the facing's record describes. Returns the
# draw origin in engine units (512 per cell), or the anchor's cell centre
# for a model with no record. (docs/formats/building-footprints.md
# "Where the model is drawn".)
func seat_units(model: String, angle: int, gx: int, gy: int) -> Vector2i:
	var ax := (gx & 127) << 9
	var ay := (gy & 127) << 9
	var rec := _shape_rec(model, angle)
	if rec.is_empty() or not _seats.has(model):
		return Vector2i(ax + 256, ay + 256)
	var pq: Array = _seats[model]
	var p := int(pq[0])
	var q := int(pq[1])
	var org: Array = rec["org"]
	var a := 2 * int(rec["w"]) - 6
	var bb := 2 * int(rec["h"]) - 6
	var c := int(org[0]) - 2
	var d := int(org[1]) - 2
	var t1: Vector2i
	var t2: Vector2i
	match facing_of(angle):
		0:
			t1 = Vector2i(p, q)
			t2 = Vector2i(-c, -d)
		1:
			t1 = Vector2i(q, -p + 0x200)
			t2 = Vector2i(-c, bb - d)
		2:
			t1 = Vector2i(-p + 0x200, -q + 0x200)
			t2 = Vector2i(a - c, bb - d)
		_:
			t1 = Vector2i(-q + 0x200, p)
			t2 = Vector2i(a - c, -d)
	return Vector2i((ax + t1.x + t2.x * 0x100) & 0xffff,
		(ay + t1.y + t2.y * 0x100) & 0xffff)


# The seat in the RENDERER's cell frame, as an offset from the anchor's
# drawn point. The renderer draws an engine position `u` at `(u - 256) / 512`
# (Main._place_person: a cell's centre on its integer vertex) and stands a
# building node on `cell_pos(gx, gy)`, so the model's own origin belongs at
# `(gx, gy) + draw_origin_cells(...)`.
func draw_origin_cells(model: String, angle: int, gx: int, gy: int) -> Vector2:
	var s := seat_units(model, angle, gx, gy)
	var ax := (gx & 127) << 9
	var ay := (gy & 127) << 9
	return Vector2(float(_fold16(s.x - ax) - 256) / 512.0,
		float(_fold16(s.y - ay) - 256) / 512.0)


# True when the model has a seat record (a building model; scenery and
# vehicles have none and keep their own centring).
func has_seat(model: String) -> bool:
	return _seats.has(model)


static func _fold16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# THE HUT ADD-ON'S POINT (FUN_004fc330, building-footprints.md "The hut
# add-on: slots 3..5"), in engine units (512 per cell), world-wrapped by the
# caller. `k` is 0 or 1 (2 for the Nodding Donkey): slot 3 + k of the HOST's
# facing record, byte 0 for x and byte 2 for y, 32 units a step:
#     x = (gx << 9) - org.x * 0x100 + rec[3k + 0x11] * 0x20
#     y = (gy << 9) - org.y * 0x100 + rec[3k + 0x13] * 0x20
# Returns Vector2i(-1, -1) for a model with no record (an add-on needs a
# dwelling; the slots carry data on the twelve dwelling records only).
# Held to the decode by test_hut_addon.
func addon_point_units(model: String, angle: int, gx: int, gy: int, k: int) -> Vector2i:
	var rec := _shape_rec(model, angle)
	if rec.is_empty() or not rec.has("addon") or k < 0 or k > 2:
		return Vector2i(-1, -1)
	var org: Array = rec["org"]
	var slot: Array = (rec["addon"] as Array)[k]
	return Vector2i(
		((gx & 127) << 9) - int(org[0]) * 256 + int(slot[0]) * 32,
		((gy & 127) << 9) - int(org[1]) * 256 + int(slot[2]) * 32)


# The add-on's model: engine model id 50 + n (FUN_004ee700's argument, table
# 0x5a781c + 12n), n = 1..3. Resolve through ModelIds.world0_index.
static func addon_engine_model(n: int) -> int:
	return 50 + n if n >= 1 and n <= 3 else -1


# FUN_0040a460's two side markers, in engine units: `anchor - org*0x100 +
# s8(rec[+6 | +4]) * 0x40` (x), the same with +7 / +5 (y), the anchor being
# `gx * 512` (`thing[+0x7a]`, `x & 0xfe00`). Returns [A (+6/+7), B (+4/+5)], or
# [] for a model with no SHAPES record.
func side_markers(b: Dictionary) -> Array:
	var rec := _shape_rec(String(b.get("model", "")), int(b.get("angle", 0)))
	if rec.is_empty() or not rec.has("sides"):
		return []
	var sd: Array = rec["sides"]
	var org: Array = rec["org"]
	var ax: int = int(b["gx"]) * 512 - int(org[0]) * 256
	var ay: int = int(b["gy"]) * 512 - int(org[1]) * 256
	return [Vector2i((ax + int(sd[2]) * 64) & 0xffff, (ay + int(sd[3]) * 64) & 0xffff),
		Vector2i((ax + int(sd[0]) * 64) & 0xffff, (ay + int(sd[1]) * 64) & 0xffff)]


func door_cell(b: Dictionary) -> Vector2i:
	var p = door_point(b)
	if p == null:
		return Vector2i(-1, -1)
	return Vector2i(PopWorld.wrapc(int(floor((p as Vector2).x))),
		PopWorld.wrapc(int(floor((p as Vector2).y))))


static func _s8(v: int) -> int:
	v &= 0xff
	return v - 256 if v >= 128 else v


# FUN_0040a6b0 (ai-computer-player.md S.1, oracle `sab_approach`): the SABOTAGE
# approach point. `rec` is a SHAPES record ({w, h, org, sides [+4,+5,+6,+7],
# mask}); (bx, by) the building's position words (`thing[+0x7a/+0x7c]`).
# Returns [x, y, found] in engine units: the first footprint cell whose mask has
# bit 0x20 (else the door's cell), centred, then pushed to 0x20 / 0x1e0 into the
# cell on the side that faces the building's FRONT point.
static func sabotage_approach(rec: Dictionary, bx: int, by: int) -> Array:
	var w: int = int(rec["w"])
	var h: int = int(rec["h"])
	var org: Array = rec["org"]
	var sd: Array = rec["sides"]
	var mask: Array = rec["mask"]
	var ox: int = int(org[0])
	var oy: int = int(org[1])
	var cx: int = (((bx >> 8) & 0xfe) - ox) & 0xff
	var cy: int = (((by >> 8) & 0xfe) - oy) & 0xff
	var px := 0
	var py := 0
	var found := 0
	for r in range(h):
		for c in range(w):
			var m: int = int(mask[r * w + c])      # row-major, non-zero cells only
			if m != 0 and (m & 0x20) != 0:
				px = ((((cx + 2 * c) & 0xff) & 0xfe) + 1) << 8
				py = ((((cy + 2 * r) & 0xff) & 0xfe) + 1) << 8
				found = 1
				break
		if found == 1:
			break
	if found == 0:
		px = (bx + ((_s8(int(sd[2])) - 4 * ox) << 6)) & 0xffff
		py = (by + ((_s8(int(sd[3])) - 4 * oy) << 6)) & 0xffff
	px = (px & 0xfe00) + 0x100
	py = (py & 0xfe00) + 0x100
	var fx: int = (bx + ((_s8(int(sd[0])) - 4 * ox) << 6) - px) & 0xffff
	var fy: int = (by + ((_s8(int(sd[1])) - 4 * oy) << 6) - py) & 0xffff
	var dx: int = fx - 0x10000 if fx >= 0x8000 else fx
	var dy: int = fy - 0x10000 if fy >= 0x8000 else fy
	var q: int = ((((EnginePhysicsA.atan_engine(dx, -dy) & 0x7ff) + 0x100) & 0x600) >> 9)
	var bxo := px & 0xfe00
	var byo := py & 0xfe00
	match q:
		0: return [bxo + 0x100, byo + 0x1e0, found]
		1: return [bxo + 0x1e0, byo + 0x100, found]
		2: return [bxo + 0x100, byo + 0x20, found]
		_: return [bxo + 0x20, byo + 0x100, found]


# The approach point of a PLACED building, or [] with no footprint data.
func sabotage_approach_of(b: Dictionary) -> Array:
	var rec := _shape_rec(String(b.get("model", "")), int(b.get("angle", 0)))
	if rec.is_empty() or not rec.has("mask"):
		return []
	return sabotage_approach(rec, int(b["gx"]) * 512, int(b["gy"]) * 512)


func has_data() -> bool:
	return _loaded


# The four-way facing, from the thing's 2048-per-turn angle.
#
# The engine writes it as a sign-extend, a mask of the sign by 0x1ff, an add and an arithmetic shift right by 9
# (0x408126..0x408134), which LOOKS like rounding and is not: it is the
# compiler's idiom for a signed divide by 512 truncating toward zero, so the
# 0x1ff only ever applies to a negative angle. For every real angle this is a
# plain `>> 9`, which is also how render/BuildingSmoke.gd reads the same field
# from a different call site (an arithmetic shift right by 9 at 0x40c5d8) — two decodes of the
# same quantity that have to agree, and now do.
static func facing_of(angle: int) -> int:
	if angle < 0:
		return 0
	return (angle >> 9) & 3


# Cell offsets, relative to the anchor cell, that this model stands on when
# facing `angle`. Empty for a model with no footprint record (scenery mostly),
# which is exactly the engine's "not a building" answer.
func footprint_offsets(model: String, angle: int) -> Array:
	if not _models.has(model):
		return []
	var ids: Array = _models[model]
	var sid: int = int(ids[facing_of(angle)])
	if sid <= 0 or sid >= _shapes.size():
		return []
	return _shapes[sid].get("cells", [])


# The PLACEMENT MARKER's cells (SHAPES mask bit 0x01, FUN_004b9190) — not the
# footprint: a dwelling's 4x4 footprint carries a 3x3 marker. Offsets from the
# anchor, as footprint_offsets gives them.
func marker_offsets(model: String, angle: int) -> Array:
	var rec := _shape_rec(model, angle)
	return rec.get("marker", [])


# Every NON-ZERO SHAPES mask cell of building `b`, absolute — FUN_004b9ef0's
# list (any of the footprint, marker, outline and launch bits).
func shape_cells_abs(b: Dictionary) -> Array:
	var model := String(b.get("model", ""))
	var ang := int(b.get("angle", 0))
	var rec := _shape_rec(model, ang)
	var seen := {}
	var out: Array = []
	for lst in [footprint_offsets(model, ang), rec.get("marker", []), rec.get("outline", []),
			rec.get("launch", [])]:
		for o in lst:
			var c := Vector2i(PopWorld.wrapc(int(b["gx"]) + int(o[0])), PopWorld.wrapc(int(b["gy"]) + int(o[1])))
			if not seen.has(c):
				seen[c] = true
				out.append(c)
	return out


# What the placement test walks (sim/Placement.gd): the marker cells, each
# one's SHAPES mask byte & 0xf8 (nonzero only on a boat house's sea cell, and a
# balloon hut's launch cell), and the box outline (mask bit 0x04) that a
# blocking scenery thing may not stand on. Offsets from the anchor cell.
func placement_shape(model: String, angle: int) -> Dictionary:
	var rec := _shape_rec(model, angle)
	return {"marker": rec.get("marker", []), "marker_hi": rec.get("marker_hi", []),
		"outline": rec.get("outline", [])}


# The vehicle yard's LAUNCH cell(s) — SHAPES mask bit 0x10, the cells
# `FUN_004b9ef0` lists for `FUN_00406600` (vehicles.md 2.1, 2.3). Exactly one per
# boat-house / balloon-hut record, none on any other.
func launch_offsets(model: String, angle: int) -> Array:
	return _shape_rec(model, angle).get("launch", [])


# The entrance arrow's cell offset (`(s8)rec[+6] >> 3`, `(s8)rec[+7] >> 3`), or
# null for a model with no SHAPES record.
func arrow_offset(model: String, angle: int) -> Variant:
	var rec := _shape_rec(model, angle)
	var a: Array = rec.get("arrow", [])
	return Vector2i(int(a[0]), int(a[1])) if a.size() == 2 else null


func _shape_rec(model: String, angle: int) -> Dictionary:
	if not _models.has(model):
		return {}
	var ids: Array = _models[model]
	var sid: int = int(ids[facing_of(angle)])
	if sid <= 0 or sid >= _shapes.size():
		return {}
	return _shapes[sid]


# FUN_00404420: a building's FRONT point, the point the pointer resolver
# (0x46e3a0) hands the cast-range test and the click's order when a building
# is under the pointer: the anchor corner (+0x7a / +0x7c, `gx * 0x200`) less the
# SHAPES record's origin cells (+2 / +3) times 0x100, PLUS the record's front
# offset (+4 / +5, signed) times 0x40 (0x404489..0x4044a6). The first version of
# this left the last term out because the oracle fixture's SHAPES record had
# zeros there; the front offset is what moves the point from the footprint's
# corner to its door side.
func shape_corner_units(b: Dictionary) -> Vector2i:
	var rec := _shape_rec(String(b.get("model", "")), int(b.get("angle", 0)))
	var org: Array = rec.get("org", [0, 0]) if not rec.is_empty() else [0, 0]
	var sides: Array = rec.get("sides", [0, 0, 0, 0]) if not rec.is_empty() else [0, 0, 0, 0]
	return corner_units(int(b["gx"]) * 512, int(b["gy"]) * 512, int(org[0]), int(org[1]),
		int(sides[0]), int(sides[1]))


static func corner_units(ax: int, ay: int, ox: int, oy: int, fx := 0, fy := 0) -> Vector2i:
	return Vector2i((ax - ox * 256 + fx * 64) & 0xffff, (ay - oy * 256 + fy * 64) & 0xffff)


func footprint_sea_ok(model: String, angle: int) -> Array:
	if not _models.has(model):
		return []
	var ids: Array = _models[model]
	var sid: int = int(ids[facing_of(angle)])
	if sid <= 0 or sid >= _shapes.size():
		return []
	return _shapes[sid].get("sea_ok", [])


# --- registration ------------------------------------------------------------

# `subtype` is the engine's building type (level object type). `owner` is the
# tribe, -1 for neutral. A model with no footprint record registers anyway with
# an empty footprint: it can still be set alight and it still occupies the
# registry, it simply has no ground to judge.
# The per-type +0x2e creation counter (type 2, the building): `age` below IS
# thing[+0x2e], starting at the counter's value (ThingPhase, B-AIW6).
var phase_ctr := preload("res://sim/ThingPhase.gd").new()
# THE THING POOL (sim/ThingPool.gd, audit E5), Main's. With one, a new building
# takes its record (`pool`, thing +0x24) and +0x2e from it.
var pool = null


# THE CREATION ORDER (`born`): the engine's per-player building list
# (`player[+0x885]`, next `+8`) is rebuilt by the census FUN_004ecac0, which walks
# the live thing list [0x890324] (newest first: the allocator 0x4ed9c0 pushes at
# its head) and pushes each building at the head of its owner's list
# (0x4ecf57/0x4ecf5a) — so that list runs OLDEST FIRST. The building-tile zoom
# 0x40abe0 cycles in it. `born` is that order: a counter at registration, or
# the value handed in when a building keeps its engine thing (the shell that
# becomes the finished hut). docs/formats/panel-draw.md 5.2.
var _born_next := 0


func born_at(gx: int, gy: int, owner: int) -> int:
	for k in items:
		var b: Dictionary = items[k]
		if int(b["gx"]) == PopWorld.wrapc(gx) and int(b["gy"]) == PopWorld.wrapc(gy) \
				and int(b["owner"]) == owner:
			return int(b.get("born", -1))
	return -1


# The state-2 enter's accumulator write (FUN_004049d0, 0x404bee..0x404c40),
# held by the `sprog_precharge` oracle: a dwelling (`typerec[+0x49] & 4`)
# gets `FUN_0041b3f0(owner, subtype) - 0x36` (a subtract of 0x36, no clamp — the
# smallest runtime interval is 593); a vehicle yard (`typerec[+0x48] & 0x40`)
# gets 0; any other type keeps what it had.
func precharge(b: Dictionary) -> void:
	var st := int(b["subtype"])
	if types.breeds(st):
		b["sprog"] = sprog_interval(b, pop_of(int(b["owner"]))) - SPROG_PRECHARGE
	elif types.is_vehicle_yard(st):
		b["sprog"] = 0


func register(id: int, model: String, gx: int, gy: int, angle: int,
		subtype := 0, owner := -1, born := -1, age := -1, pidx := -2) -> void:
	if born < 0:
		born = _born_next
	# `age` is thing +0x2e. A NEW thing takes the next value of the per-type
	# create counter (ThingPhase, FUN_004ed8a0). A building finished from a
	# shell passes the shell's: the engine's building thing is created ONCE,
	# at the shell (0x4b8a47; for an upgrade at commit, 0x4051fe), and
	# nothing writes +0x2e again — the thing loop just adds one before each
	# think (0x4ec8b3/0x4ec931), state 1 included. So its 16- and 128-turn
	# phases (upgrade, fetch, breeding) run on from the shell, and finishing
	# it spends no create counter value. docs/engine/decodes/hut_upgrade_wood.md §7.
	# `pidx` is the pool record: -2 = create one now (with `age`), anything
	# else = the thing already exists (the level loader's claim, the shell
	# that becomes the finished hut) and keeps its record.
	if pidx == -2:
		if pool != null:
			pidx = pool.alloc(2, subtype)
			if age < 0:
				age = pool.last_t2e if pidx >= 0 else pool.peek_ctr(2)
		else:
			pidx = -1
	if age < 0:
		age = phase_ctr.create(2)
	_born_next = maxi(_born_next, born + 1)
	var cells := footprint_offsets(model, angle)
	var abs_cells: Array = []
	for off in cells:
		abs_cells.append(Vector2i(PopWorld.wrapc(gx + int(off[0])),
			PopWorld.wrapc(gy + int(off[1]))))
	var marker_abs: Array = []
	for off in marker_offsets(model, angle):
		marker_abs.append(Vector2i(PopWorld.wrapc(gx + int(off[0])),
			PopWorld.wrapc(gy + int(off[1]))))
	var sea_ok := {}
	for off in footprint_sea_ok(model, angle):
		sea_ok[Vector2i(PopWorld.wrapc(gx + int(off[0])),
			PopWorld.wrapc(gy + int(off[1])))] = true
	_cells_version += 1
	items[id] = {
		"id": id, "born": born, "model": model, "gx": PopWorld.wrapc(gx),
		"gy": PopWorld.wrapc(gy), "angle": angle, "subtype": subtype,
		"owner": owner,
		"cells": abs_cells, "marker_cells": marker_abs, "sea_ok": sea_ok,
		"flags": 0, "state": STATE_NORMAL, "variant": 0,
		"z": 0, "under": -1, "grace": 0, "collapse": 0, "burn": 0,
		"age": age, "occupants": 0, "attacker": -1,
		"capacity": 0, "sprog": 0,
		"upgrade": 0,          # +0xa0, the upgrade accumulator
		"no_wood": false,      # +0x14 & 0x1000, the upgrade fetch found no wood
		"train_price": 0,      # +0x96 on a trainer — what this batch costs
		"train_paid": 0,       # +0x98 — mana paid in toward it
		"lodgers": [],
		# THE DOOR QUEUE of a trainer (+0xa2 head, person +0x85 links;
		# FUN_00409b10 joins at the tail, FUN_00409580 drops anyone no
		# longer waiting) and the door-busy count +0xab (12 after an eject,
		# 16 after a queued entry, -1 per building turn at 0x4032e0).
		# docs/engine/decodes/trainer_placeholder.md.
		"queue": [], "door_busy": 0,
		# THE WALK-IN COUNTER (+0xad, its 16-turn timer +0xae and the
		# over-capacity flag +0x14 & 0x40): how many people STARTED walking
		# in lately. trainer_placeholder.md 7.1; aged in turn().
		"entries": 0, "entries_timer": 0, "entries_flag": false,
		# Being attacked (FUN_0051a2a0 sub-state 3, docs/engine/guard-tower.md
		# §6): +0x9c & 4 eject-ready, & 2 shaking (+0xa7 turns left,
		# +0x6c/+0x6e the wobble), & 0x10 attacked.
		"eject_ready": false, "shaking": false, "shake": 0,
		"pitch": 0, "roll": 0, "attacked": false,
		# The Blast shockwave's mark (+0x65 the draw counter, +0x61 the
		# blast's cell) — see mark_bend; render/BuildingWobble.gd draws it.
		"bend": 0, "bend_cell": Vector2i(-1, -1),
		# +0x9c & 0x40, "the tribe is gone" — FUN_0041b8b0 (collapse_tribe).
		"collapsing": false,
		# A stand-in for the thing's pool index `+0x24`, which the tribe
		# collapse uses to stagger its buildings (0x41b9b4). The engine's is
		# allocation order too; ours is registration order.
		# thing +0x24, the pool record (ThingPool); -1 with no pool.
		"pool": pidx,
		"tno": _next_tno,
	}
	_next_tno = (_next_tno + 1) & 0x3ff
	# The building create FUN_00402ec0 (switch 0x403074 on subtype - 1): the
	# Vault's arm (0x402ff7) and the prison's (0x403044) both OR
	# `+0x0c |= 0x100000` after entering state 2 - LOCKED for life, so neither
	# the fire bit (0x403337), a terrain verdict (0x408805) nor the Volcano's
	# eruption sweep (0x50e5e6) can move it to state 3 or 4. No other arm sets it.
	if subtype == VAULT or subtype == PRISON:
		items[id]["flags"] = int(items[id]["flags"]) | FLAG_LOCKED
	cut_footprint_smoke(abs_cells)          # FUN_00403610 -> FUN_0040afd0 (0x4036c6)
	if light != null:
		light.stamp_building(items[id], 1)  # FUN_00403610 0x4036e1 / FUN_004049d0 0x404be6
	if (subtype == 13 or subtype == 14) and dock_clear.is_valid():
		dock_clear.call(PopWorld.wrapc(gx), PopWorld.wrapc(gy))     # 0x402f7d / 0x402f96
	# A FINISHED HUT IS PRE-CHARGED, it does not start from zero: the state-2
	# enter sets `building[+0xa4] = sprog_interval(owner, type) - 0x36`
	# (0x404c15). Every operating building goes through that enter, including
	# the ones a level file places, so the tribe's starting huts are 54 units
	# short of their first birth rather than a full interval away.
	#
	# The interval is evaluated HERE, at enter time, exactly as the engine does
	# — it depends on the population band, so a hut finished into a crowded
	# tribe is pre-charged against a longer interval than one finished early.
	precharge(items[id])
	# `z` starts at 0 and that is safe: the check's pass 1 recomputes it from
	# the footprint before pass 2 ever reads it, exactly as 0x408238 does, so
	# there is no uninitialised value to mistake for "the world fell 200 units".


# `person[+0x0c] & 0x800000`, "inside a building": set for EVERY entry by
# FUN_004d80e0 mode 0 at 0x4d812f — before the guard-tower test at 0x4d8137,
# so a hut's lodger has it as much as the tower's occupant — and cleared by its
# exit mode (0x4d81da). Its reader that matters here is the mana income
# (0x41af9f..: the BUSY rate). Kept on the person record by whichever function
# below takes him in or lets him out (docs/engine/mana.md, guard-tower.md).
const FLAG_IN_BUILDING := 0x800000


# `--hut-log`: one HUT_IO line per lodger in/out with the GDScript call chain
# that caused it (the harness's census of who empties and who refills huts).
static var hut_log := false
static var hut_log_tick := 0
static var hut_log_sub := -1         # the building last touched (_touch_tower)
static var hut_log_id := -1


static func _mark_inside(p, on: bool) -> void:
	if p == null or not (p is Dictionary):
		return
	var f := int(p.get("flags", 0))
	if hut_log and (((f & FLAG_IN_BUILDING) != 0) != on):
		var chain: Array = []
		for fr in get_stack().slice(1, 6):
			chain.append(String(fr["function"]))
		print("HUT_IO tick=%d %s owner=%d bsub=%d bid=%d sub=%d uid=%d cell=(%d,%d) via=%s" % [hut_log_tick,
			"IN" if on else "OUT", int(p.get("owner", -1)), hut_log_sub, hut_log_id,
			int(p.get("subtype", 0)),
			int(p.get("thing", -1)), int(p.get("gx", 0)), int(p.get("gy", 0)),
			"<".join(chain) + ((" why=" + String(p.get("hut_why", "?"))) if on else "")])
	p["flags"] = (f | FLAG_IN_BUILDING) if on else (f & ~FLAG_IN_BUILDING)


func unregister(id: int, keep_thing := false) -> void:
	if items.has(id) and pool != null and not keep_thing:
		pool.kill(int(items[id].get("pool", -1)))
	if items.has(id):
		_touch_tower(items[id])
		var own := int(items[id].get("owner", -1))
		if own < 0 or own > 3:
			_ownerless_disc_clear(items[id])
		if light != null:
			light.stamp_building(items[id], 0)      # FUN_00403860 0x4038c6
			light.stamp_building(items[id], 4)      # ...and 0x4038d1
		for q in items[id].get("lodgers", []):
			_mark_inside(q, false)
	items.erase(id)
	_cells_version += 1


# FUN_00403860's first call, FUN_004f6cc0(b, r, 1) — the territory disc's clear
# — run for a building with no owner (the Vault of Knowledge): the owner index
# is -1, so the bit cleared is `1 << 3`, tribe 3's spy-cloak bit, over the
# radius-11 disc round the building's position cell, SOLID cells only. (r = 11
# because the "is a computer player" byte read for owner -1, [0x89d182], is
# byte 2 of the thing-creation counter [0x89d180] and is 1 only between 65,536
# and 131,071 things made; then the radius byte [0x89cb21] would be read.)
func _ownerless_disc_clear(b: Dictionary) -> void:
	var AI = load("res://sim/GameAISim.gd")
	var c := Vector2i(int(b.get("gx", 0)), int(b.get("gy", 0)))
	if has_seat(String(b.get("model", ""))):
		var su: Vector2i = seat_units(String(b["model"]), int(b.get("angle", 0)), c.x, c.y)
		c = Vector2i((su.x >> 9) & 127, (su.y >> 9) & 127)
	var cells: Array = []
	for cc in AI.disc_cells(c, AI.TERRITORY_DEFAULT):
		if world_ref == null or world_ref.is_walkable(cc.x, cc.y):
			cells.append(cc)
	coverage.clear_spy_cells(3, cells)


func clear() -> void:
	towers_changed = 0xf
	items.clear()
	_cells_version += 1
	events.clear()
	pending_events.clear()


# DOES A BUILDING STAND ON THIS CELL? The engine's per-cell obstruction bit,
# `cell[+1] & 2` (0x200 in the dword): the walker's step test `FUN_005178d0`
# (answer 1), the route planner's second gate (`0x00422172`) and the sidestep's
# "standing in a footprint" test all read it. It is written by ONE routine, the
# building stamp `FUN_00403a00` (mode 1 ORs 0x200 in, at 0x403b6a), and only
# on the SHAPES cells whose mask has bit 0x01 (a byte test of the mask against 1, zero skips, at
# 0x403af7) — the MARKER cells, not the bit-0x02 footprint. A dwelling's
# footprint is 4x4 but its marker is 3x3 (ground-markers.md §10.3), so this
# answers from the marker cells: the footprint's extra column and row on the
# +x / +y sides are walkable ground. (`building_on_cell` below stays the
# FOOTPRINT: which building the ground check and the occupancy code mean.)
# A model with no SHAPES marker falls back to its footprint cells.
#
# CACHED, and exactly so. This used to rescan every footprint per call on the
# argument that a cache would go stale on collapse, drown and footprint change
# — but a building's cells are written in ONE place (`register`) and leave
# only through `unregister`, `clear` and the erase in `turn`; collapse and
# drown change its state, not its cells. Those four sites bump
# `_cells_version`, so the set can never disagree with `items`. What forced
# it: the planner probes up to ~15,000 cells per failed route, and with a
# hundred buildings on level 2025 one computer player's 60-strong assault
# order across water took 20-40 SECONDS (`--tick-prof`, 2026-10-03).
var _cells_version := 0
var _cells_built := -1
var _cells_count := -1
var _cell_set := {}
var _flag_set := {}                  # the marker cells: the 0x200 obstruction bit


func blocks_cell(gx: int, gy: int) -> bool:
	_refresh_cell_sets()
	return _flag_set.has(Vector2i(PopWorld.wrapc(gx), PopWorld.wrapc(gy)))


# `cell[+8] & 0x3ff` as the stamp leaves it: the building id on a MARKER cell,
# or -1 (the same cells as blocks_cell). What "his cell holds a building" means
# to the foot-escape's end test (mover.md 1.1).
func marker_building_on_cell(gx: int, gy: int) -> int:
	_refresh_cell_sets()
	return int(_flag_set.get(Vector2i(PopWorld.wrapc(gx), PopWorld.wrapc(gy)), -1))


# `cell[+8] & 0x3ff` behind `cell[+1] & 2`: WHICH building's footprint covers
# the cell, or -1. The same cached map as blocks_cell (the set stores the id).
# Where two footprints overlap the later-registered building wins, as the
# engine's last writer of cell[+8] would.
func building_on_cell(gx: int, gy: int) -> int:
	_refresh_cell_sets()
	return int(_cell_set.get(Vector2i(PopWorld.wrapc(gx), PopWorld.wrapc(gy)), -1))


func _refresh_cell_sets() -> void:
	# The count check also catches a caller erasing `items` directly.
	if _cells_built == _cells_version and _cells_count == items.size():
		return
	_cell_set = {}
	_flag_set = {}
	for id in items:
		var b: Dictionary = items[id]
		for cell in b["cells"]:
			_cell_set[cell] = int(id)
		var mk: Array = b.get("marker_cells", [])
		for cell in (mk if not mk.is_empty() else b["cells"]):
			_flag_set[cell] = int(id)
	_cells_built = _cells_version
	_cells_count = items.size()


# The stage `+0x78` moves (FUN_004ba2c0): when it CHANGED, the footprint is
# restamped, mode 1 (0x4ba37a). The light term reads the stage only for a
# building in state 1 (under construction, or hit: SceneryLight.shade_at).
func set_stage_of(b: Dictionary, stage: int) -> void:
	var old := int(b.get("stage", 4))
	b["stage"] = stage
	if stage != old and light != null and items.has(int(b.get("id", -1))):
		light.stamp_building(b, 1)


func set_stage(id: int, stage: int) -> void:
	if items.has(id):
		set_stage_of(items[id], stage)


func get_building(id: int):
	return items.get(id, null)


func count() -> int:
	return items.size()


func set_occupants(id: int, n: int) -> void:
	if not items.has(id):
		return
	var b: Dictionary = items[id]
	_touch_tower(b)
	b["occupants"] = maxi(0, n)
	# Keep the slot list the same length as the count. A caller who sets a raw
	# number has no people to name, so those slots read back as NO_SUBTYPE —
	# which is what stops `occupants` and `lodgers` ever disagreeing about how
	# many are inside.
	var lodgers: Array = b["lodgers"]
	while lodgers.size() > int(b["occupants"]):
		_mark_inside(lodgers.pop_back(), false)
	while lodgers.size() < int(b["occupants"]):
		lodgers.append(null)


# --- occupancy ----------------------------------------------------------------

# HOW MANY FIT INSIDE: the type record's `+0x20`, which is **3/4/5** for the
# three dwellings and which `gamedata/smoke/smoke.json` already carries (Main
# passes it in through `set_capacity`).
#
# THIS USED TO RETURN MAX_POP_VALUE__HUT_n = 3/5/7 AND THAT IS A DIFFERENT
# NUMBER. The type record holds both, four bytes apart, and they mean opposite
# ends of the same system:
#
#   typerec[+0x20]  3/4/5   how many people fit inside — the occupancy test at
#                           0x405623, the chimney gate at 0x40c51b, and the
#                           info popup's slot count
#   typerec[+0x3a]  3/5/7   MAX_POP_VALUE__HUT_n, this hut's contribution to
#                           the TRIBE'S POPULATION LIMIT
#
# Reading the population-limit field as the occupancy gave every hut two beds
# too many, and it was only visible as huts accepting more lodgers than the
# original allows. Decode and the three independent confirmations in
# docs/formats/building-info-popup.md — including that the shipped overview art
# ships exactly 4/5/6 `overview_hut_*` pictures, one per occupancy state plus
# empty.
func capacity_of(b: Dictionary) -> int:
	return int(b.get("capacity", 0))


# THE POPULATION LIMIT — `FUN_0041b330 @0x41b330`, and the same expression is
# inlined in the headroom test at `0x41b2d7`:
#
#     limit = 6 + 3*(small huts) + 5*(medium) + 7*(large), capped at 200
#
# The flat 6 is `player[+0x921]`, written to every one of the four players at
# level start (`edx = 6; ecx = 4; do { [eax+0x921] = edx; eax += 0xc65 }` at
# 0x42b418) — so a tribe with no dwellings at all may still hold six people,
# which is exactly what level 1 starts you with. This function had neither the
# 6 nor the cap, so it read 0 on a hutless tribe and would have refused every
# birth on the map.
#
# The per-hut number is `typerec[+0x3a]` (MAX_POP_VALUE__HUT_n, 3/5/7), a
# DIFFERENT field from how many fit inside (`+0x20`, 3/4/5 — see capacity_of).
# Destroy a hut and the limit falls with it.
#
# WHEN it moves (DECODED 2026-11-09, docs/engine/decodes/population_limit.md):
# both readers — the headroom test `FUN_0041b240` and the limit query
# `FUN_0041b330` that the panel gauge calls (`0x4a0a48`) — read the hut counts
# from the player record's `word[P + 0xb7d + 2*subtype]`, and the ONLY writer
# of those words is the per-turn census `FUN_004ecac0` (zeroed at `0x4ecc7b`,
# an increment of the word at [eax + ecx*2 + 0xb7d] at `0x4ecf6b` for a building in state 2).
# The census is step 12 of the world turn and runs once more in the level build
# (`0x42b403`), so a hut that completes, commits an upgrade or falls changes
# the limit at the END of that turn: every think later in the same turn still
# reads the old count. `take_census()` is that step; until it has run (a unit
# test's bare Buildings) the limit is computed on the spot. `live = true` asks
# for the on-the-spot value regardless (logs that report what a completion
# provides).
func population_limit(owner: int, live := false) -> int:
	var c: Array
	if census_armed and not live:
		c = dwelling_census[owner] if owner >= 0 and owner < 4 else [0, 0, 0]
	else:
		c = _dwelling_counts(owner)
	return limit_from(BuildingTypes.POP_BASE, c, [types.pop_value(1),
		types.pop_value(2), types.pop_value(3)])


# `FUN_0041b330` itself (oracle `pop_limit`): `base` is `player[+0x921]` (6 for
# every player, written only at 0x42b428), `counts` the census words
# `+0xb7f/+0xb81/+0xb83` (small, medium, large), `values` the runtime
# MAX_POP_VALUE__HUT_1/2/3 words at 0x5a72ae/0x5a72fa/0x5a7346. Signed sum,
# capped at 200 from above only (a signed compare against 0xc8, at-or-below keeps).
static func limit_from(base: int, counts: Array, values: Array) -> int:
	var n := base
	for k in range(3):
		n += int(counts[k]) * int(values[k])
	return mini(n, BuildingTypes.POP_CAP)


# The census's dwelling arm for one owner: buildings of subtype 1..3 in state 2
# (NORMAL). A building the engine has deleted is off the thing list the census
# walks (`+0x13 & 0x20`, 0x4ecd0b); ours marks those STATE_GONE or
# FLAG_DESTROYED (the burn kill keeps its state for its last turn), and the
# exempt bit only ever rides on states 5 and 6, so the flag test changes no
# state-2 count the engine would make.
func _dwelling_counts(owner: int) -> Array:
	var c := [0, 0, 0]
	for id in items:
		var b: Dictionary = items[id]
		if int(b["owner"]) != owner:
			continue
		if int(b["state"]) != STATE_NORMAL:
			continue
		if int(b["flags"]) & (FLAG_EXEMPT | FLAG_DESTROYED):
			continue
		var st := int(b["subtype"])
		if st >= 1 and st <= 3:
			c[st - 1] += 1
	return c


# The census step for the limit (FUN_004ecac0, world-turn step 12 and the level
# build's 0x42b403). Main calls it once per game turn after the turn's last
# think, at the same point as GameAISim.building_census().
var census_armed := false
var dwelling_census: Array = []

func take_census() -> void:
	dwelling_census = []
	for o in range(4):
		dwelling_census.append(_dwelling_counts(o))
	census_armed = true


# `FUN_0041b240(owner, 0)` — may the tribe hold one more person? The engine
# compares the limit against `1 + population`, so it wants room for the person
# about to exist:
#
#     0x41b271  pop = 1 + Σ_{k=2..6} player[+0xa27 + 2k] * person_type[k][+0x1b]
#     0x41b31c  return cap > pop
#
# `pop_now` must therefore be the CONV-WEIGHTED total that People.weighted_
# population() computes, not a raw head count: the sum runs over subtypes 2..6
# only, so the shaman is not in it (and `CONV_SHAMEN` is 0 as well, which is
# the same answer twice). At runtime every other weight is 1 — constant.dat
# flattens the compiled 1/3/3/3/6 — so it IS a head count today, minus the
# shaman. It is written as the weighted sum anyway because the weights are
# per-level data and a level that ships different ones would silently break a
# head count.
func has_headroom(owner := 0) -> bool:
	# GIVE_UP_AND_SULK (`player+0x941 & 0x40`): the population check fails.
	if sulking.is_valid() and bool(sulking.call(owner)):
		return false
	return population_limit(owner) > 1 + pop_of(owner)


var sulking: Callable = Callable()    # (owner) -> bool, set by Main


func set_capacity(id: int, n: int) -> void:
	if items.has(id):
		items[id]["capacity"] = maxi(0, n)


# `(+0xa6 + +0xad) < capacity` and no `+0x14 & 0x40` veto, the engine's own
# test at 0x4055fd..0x40562d: occupants plus the WALK-IN COUNT (`entries`,
# people who reached the door in the last 16 building turns, counted by command
# 8 sub 4 at 0x434cc5). Nobody is counted while walking: command 8 reserves no
# bed (docs/engine/decodes/hut_walk_in.md 1.3), so a hut whose last bed a walker
# is heading for still wants somebody, and one of them is refused at the door.
func wants_occupant(id: int) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	if int(b["state"]) != STATE_NORMAL:
		return false
	if int(b["flags"]) & (FLAG_EXEMPT | FLAG_DESTROYED):
		return false
	if bool(b.get("entries_flag", false)):
		return false
	return int(b["occupants"]) + int(b.get("entries", 0)) < capacity_of(b)


# The building-side gates of the door call (FUN_004055f0 @0x4055f0, 0x4055fd..
# 0x405652): a DWELLING (typerec[+0x48] & 0x20 — the three huts, the guard
# tower and unused type 12) in its operating state, `occupants + entries` short
# of capacity with no `+0x14 & 0x40` veto (`wants_occupant`), on one turn in
# sixteen of its OWN counter (+0x2e & 0xf). A guard tower calls only for a
# computer player (`player+0xc1f == 1`). Not carried: the game-mode bit
# `[0x89d17c] & 8`, which this project never sets. Who gets called is
# sim/Idle.gd's door_recruit.
func recruit_due(id: int, computer_owner := false) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	var st := int(b.get("subtype", 0))
	if not types.is_dwelling(st):
		return false
	if st == 4 and not computer_owner:
		return false
	if (int(b["age"]) & RECRUIT_MASK) != 0:
		return false
	return wants_occupant(id)


# The DOOR (FUN_004044b0) in engine units, 512 to a cell: `door_point` is the
# same arithmetic in cells, and its offsets are whole 0x40 steps, so this is
# exact. (-1,-1) when the model has no door record.
func door_units(b: Dictionary) -> Vector2i:
	var p = door_point(b)
	if p == null:
		return Vector2i(-1, -1)
	return Vector2i(int(round((p as Vector2).x * 512.0)) & 0xffff,
		int(round((p as Vector2).y * 512.0)) & 0xffff)


# Buildings that want somebody, nearest first from (gx, gy). Only checked on
# the engine's own cadence — one turn in sixteen — by the caller.
func recruiters(owner: int, gx: int, gy: int) -> Array:
	var out: Array = []
	for id in items:
		var b: Dictionary = items[id]
		if int(b["owner"]) != owner:
			continue
		if not wants_occupant(id):
			continue
		out.append({"id": id, "gx": int(b["gx"]), "gy": int(b["gy"]),
			"d": PopWorld.torus_dist(gx, gy, int(b["gx"]), int(b["gy"]))})
	out.sort_custom(func(a, c): return float(a["d"]) < float(c["d"]))
	return out


# NO BUILDING HAS RESERVATIONS (hut_walk_in.md 1.3). Command 8 is minted
# whatever the occupancy and nothing counts a walker: `+0xa6` moves only at the
# entry and the eject, `+0xad` only at the door (sub 4). Full-or-not is decided
# when he gets there - `walk_in_start` for a hut or trainer, `arrival_queues`
# for a queue type 0x538 out, `enter` for a tower. So this only answers
# whether the building is one a walk-in can be sent to (operating, not
# destroyed); it records nothing, and `release` is kept for its callers as a
# no-op.
func reserve(id: int) -> bool:
	if not items.has(id):
		return false
	var tb: Dictionary = items[id]
	return int(tb["state"]) == STATE_NORMAL \
		and (int(tb["flags"]) & (FLAG_EXEMPT | FLAG_DESTROYED)) == 0


func release(_id: int) -> void:
	pass


# Has a person walking to this building arrived close enough to go in? The
# engine tests both axes SEPARATELY against 0x70 position units (0x434d02), a
# square window rather than a radius — same shape as its notification block.
#
# The point is the DOOR (the walker's move target +0x4f, set from FUN_004044b0
# at 0x434828), not the building's anchor — which is inside the footprint, so
# testing it walked every lodger into the yard first (2026-10-21,
# docs/engine/decodes/hut_walk_in.md). In cell units, like the walker: the
# door's cell. A model with no door data falls back to the anchor.
func at_door(b: Dictionary, fx: float, fy: float) -> bool:
	var t := float(ENTER_UNITS) / float(UNITS_PER_CELL)
	var d := door_cell(b)
	var dx := float(d.x) if d.x >= 0 else float(b["gx"])
	var dy := float(d.y) if d.x >= 0 else float(b["gy"])
	return absf(PopWorld.wrap_deltaf(fx, dx)) <= t \
		and absf(PopWorld.wrap_deltaf(fy, dy)) <= t


# --- COMMAND 8 AT A DOOR: queue or walk in (FUN_00434610 sub 0/1/4/5) --------
#
# docs/engine/decodes/trainer_placeholder.md 7.1, held to the oracle fixture
# gamedata/oracle/d1_trainer_arrival.json (2400 cases). The `q_type` test is
# typerec[+0x48] & 0x800 (0x434741); `cap` is typerec[+0x20].

# A type that QUEUES at its door: flag 0x800 on a training building. (The boat
# and balloon huts carry 0x800 too but are vehicle yards with their own entry;
# ours leaves them to sim/Vehicles.)
func is_queue_type(b: Dictionary) -> bool:
	if types == null:
		return false
	var st := int(b.get("subtype", 0))
	# `[esp+0x12] = (typerec[+0x48] & 0x800) != 0` (0x434748..0x434757): the
	# flag alone - the trainers AND the boat and balloon huts (13..16) keep a
	# door queue; type 9 carries it too.
	return (types.geti(st, "flags", 0) & 0x800) != 0


# The three triggers (0x4349c5..0x4349f7): a queue already exists, the building
# is FULL (people inside, +0xa6), or `cap` walk-ins began in the last 16 turns.
static func queue_trigger(cap: int, occ: int, queue_head: bool, entries: int) -> bool:
	return queue_head or occ >= cap or entries >= cap


# The walk-in counter's update at sub 4 -> 5 (0x434cd0..): unless the flag is
# up, restart the 16-turn window, count one (saturating) and raise the flag
# once the count passes capacity. Returns [entries, timer, flag].
static func walk_in_counted(cap: int, entries: int, timer: int, flag: bool) -> Array:
	if not flag:
		timer = WALKIN_WINDOW
		entries = mini(entries + 1, WALKIN_MAX)
		if entries > cap:
			flag = true
	return [entries, timer, flag]


# The building think's ageing of that counter (0x40335f..0x40339c). With the
# flag up it drains one per 8th building turn and the flag drops at zero;
# otherwise the timer runs out and the whole count is forgotten.
static func walk_ins_aged(entries: int, timer: int, flag: bool, age: int) -> Array:
	if flag:
		if entries == 0:
			flag = false
		elif (age & 7) == 0:
			entries -= 1
	elif timer > 0:
		timer -= 1
		if timer == 0:
			entries = 0
	return [entries, timer, flag]


# COMMAND 8'S EVERY-TURN TARGET TEST (FUN_00434610 head, 0x4346f8..0x434729):
# the target thing must be live (`+0x0c & 1` clear, `+0x2a != 0`) AND usable,
# `building[+0x9c] & 8`, or the command ends where he stands (0x43511f, return
# 1). The usable bit is set by the state-2 (OPERATING) enter (`0x4049fc`) and
# cleared by the state-enter hook FUN_004030c0 on every other state's entry
# (`0x4030ce`), so "usable" is "operating": a hut under construction or
# repair, burning, collapsing or sinking ends every walk in toward it at once.
# `b` is the building record or null (deleted). Oracle `cmd8_walk_in`.
static func walk_in_target_live(b) -> bool:
	return b is Dictionary and int(b.get("state", STATE_NORMAL)) == STATE_NORMAL


# One call of the executor for a follower going into a building, as the oracle
# poses it. `sub` is person[+0x2d]; dx/dy are |person - door| in position units
# (512 to a cell); `even` is person[+0x2e] & 1 == 0. Returns {sub, done,
# entries, timer, flag}: `done` is "the command ended"; sub 12 is a trainer's
# entry (idle at 0xd after), a hut's entry ends the command at sub 5.
static func arrival_model(q_type: bool, cap: int, occ: int, queue_head: bool,
		entries: int, sub: int, even: bool, dx: int, dy: int, on_footprint: bool,
		timer := 0, flag := false) -> Dictionary:
	var r := {"sub": sub, "done": false, "entries": entries, "timer": timer, "flag": flag}
	if sub == 0:
		if on_footprint and (not q_type or not queue_trigger(cap, occ, queue_head, entries)):
			sub = 4                     # standing on the footprint, nothing to wait for
			r["sub"] = 4
		else:
			sub = 1                     # walk to the door; sub 1's test runs at once
			r["sub"] = 1
	if sub == 1:
		if not even:
			return r
		if q_type and dx < QUEUE_RANGE_UNITS and dy < QUEUE_RANGE_UNITS \
				and queue_trigger(cap, occ, queue_head, entries):
			r["sub"] = 2                # join the queue
		elif dx < ENTER_UNITS and dy < ENTER_UNITS:
			r["sub"] = 4
		return r
	# sub 4 and 5 (0x434bcc): the building filled up while he walked.
	if occ >= cap:
		if q_type:
			r["sub"] = 8                # re-walk and re-queue
		else:
			r["done"] = true            # a hut: the command is over
		return r
	if sub == 4:
		if entries >= cap:              # too many walk-ins lately: refused
			if q_type:
				r["sub"] = 8
			else:
				r["sub"] = 5
				r["done"] = true
			return r
		var c := walk_in_counted(cap, entries, timer, flag)
		r["entries"] = c[0]
		r["timer"] = c[1]
		r["flag"] = c[2]
	r["sub"] = 5
	if dx < ENTER_UNITS and dy < ENTER_UNITS and even:
		if q_type:
			r["sub"] = 12               # FUN_00407150, then trainer sub 0xc
		else:
			r["done"] = true
	return r


# The decision at the door for a walker of OURS: should he join the queue now?
# Called on his even turns while he is inside 0x538 of the door.
func arrival_queues(id: int) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	if not is_queue_type(b):
		return false
	return queue_trigger(capacity_of(b), int(b["occupants"]),
		not queue_of(b).is_empty(), int(b["entries"]))


# Sub 4 -> 5 for a walker of ours who has reached the door: refuse a building
# that is full or whose walk-in count is at capacity, else count him. Only
# huts and trainers go through this (a guard tower's shaman bumps instead, in
# enter()).
func walk_in_start(id: int) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	var cap := capacity_of(b)
	if int(b["occupants"]) >= cap or int(b["entries"]) >= cap:
		return false
	var c := walk_in_counted(cap, int(b["entries"]), int(b["entries_timer"]),
		bool(b["entries_flag"]))
	b["entries"] = c[0]
	b["entries_timer"] = c[1]
	b["entries_flag"] = c[2]
	return true


# FUN_00407150. Returns false for every case the engine refuses, so a caller
# can leave the person standing outside rather than teleporting them in.
#
# `person` is the sim's own record for whoever walked in, and it is optional
# only because the engine's own slot may legitimately hold nothing this sim
# knows about. Pass it whenever you have it: `lodgers` is what the drum-tower
# task reads subtypes out of, and what an eject has to hand back.
func enter(id: int, person_owner: int, person = null) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	if int(b["state"]) != STATE_NORMAL:
		return false
	if int(b["flags"]) & (FLAG_EXEMPT | FLAG_DESTROYED):
		return false
	# A foreigner needs the type's own permission bit (typerec[+0x4a] & 0x10);
	# no shipped dwelling has it, so in practice this is "your own tribe only".
	if person_owner != int(b["owner"]) \
			and (types == null or (types.geti(int(b["subtype"]), "flags", 0) & FOREIGN_OK_FLAG) == 0):
		return false
	if int(b["occupants"]) >= capacity_of(b):
		# 0x4071a9..0x4071be: a full building refuses everyone but the SHAMAN,
		# who throws the first occupant out (FUN_00407490(b, 0)) and takes his
		# place. With the guard tower's capacity of 1 that is the whole rule
		# for who stands on top of it. The evicted record goes out with the
		# same "eject" event the collapse uses, so Main puts him at the door.
		if person == null or int(person.get("subtype", 0)) != M_PERSON_MEDICINE_MAN \
				or int(b["occupants"]) <= 0:
			return false
		var lodgers0: Array = b["lodgers"]
		var first = lodgers0[0] if not lodgers0.is_empty() else null
		if not lodgers0.is_empty():
			lodgers0.remove_at(0)
		_mark_inside(first, false)
		b["occupants"] = int(b["occupants"]) - 1
		_emit("eject", b, {"stunned": false, "n": 1, "people": [first], "bumped": true})
		pending_events.append(events.pop_back())
	if int(b["occupants"]) >= OCC_SLOTS:
		return false
	_touch_tower(b)
	b["occupants"] = int(b["occupants"]) + 1
	var lodgers: Array = b["lodgers"]
	lodgers.append(person)
	if person is Dictionary:
		person["cp_turns"] = 0           # +0x83 = 0, FUN_00407150's tail (0x407478)
	# Where he stood as he went in: FUN_004d80e0 mode 0 moves only a tower's
	# man, and the FROZEN bit keeps the mover off him, so this is where the
	# eject's mode 1 puts him back (guard-tower.md 8, BuildingAttack._pull_out).
	# A walker whose engine walk has just ended was handed back to the cell
	# glide (EngineWalk.finish), which keeps his exact point in fx/fy
	# (WalkCast.engine_pos reads it back, `sub` marks it as a true point) and
	# drops px/py — so read it from there, or a fetcher who went in 0x6f short
	# of the front point comes back out ON the front point, ~0.2 cell deeper
	# than the engine puts him (level1_hut_race.md §17).
	if person is Dictionary:
		if person.has("px") and person.has("py"):
			person["in_pt"] = Vector2i(int(person["px"]), int(person["py"]))
		elif person.has("sub") and person.has("fx") and person.has("fy"):
			person["in_pt"] = Vector2i((int(round(float(person["fx"]) * 512.0)) + 256) & 0xffff,
				(int(round(float(person["fy"]) * 512.0)) + 256) & 0xffff)
		else:
			person.erase("in_pt")
	_mark_inside(person, true)
	release(id)
	return true


func leave(id: int) -> bool:
	if not items.has(id) or int(items[id]["occupants"]) <= 0:
		return false
	_touch_tower(items[id])
	items[id]["occupants"] = int(items[id]["occupants"]) - 1
	var lodgers: Array = items[id]["lodgers"]
	if not lodgers.is_empty():
		_mark_inside(lodgers.pop_back(), false)
	return true


# The subtypes the six slots hold, in slot order — what `0x004e67f5` and
# `0x004c89b4` both read. A slot whose person this sim never recorded answers
# NO_SUBTYPE, which matches neither a wanted type nor the shaman, so it is
# treated as an ordinary lodger by both consumers.
func occupant_subtypes(id: int) -> Array:
	var out: Array = []
	if not items.has(id):
		return out
	for p in items[id]["lodgers"]:
		out.append(int(p["subtype"]) if p != null else NO_SUBTYPE)
	return out


# `0x004e67f5`: is one of the occupants already of this subtype, or the shaman?
# Either answer stops PUT_PERSON_IN_DT dead — no task is allocated at all.
func holds_subtype_or_shaman(id: int, subtype: int) -> bool:
	for s in occupant_subtypes(id):
		if s == subtype or s == M_PERSON_MEDICINE_MAN:
			return true
	return false


# `0x004c89b4`, the drum-tower task's state 0: throw out every occupant whose
# subtype is neither of the two wanted ones nor the shaman's. Returns the
# person records evicted, in slot order, so the caller can put them back on the
# map — a `null` slot is dropped from the building and reported as null, since
# the count has to fall either way.
func eject_others(id: int, want_a: int, want_b: int) -> Array:
	var out: Array = []
	if not items.has(id):
		return out
	var b: Dictionary = items[id]
	_touch_tower(b)
	var kept: Array = []
	for p in b["lodgers"]:
		var s: int = int(p["subtype"]) if p != null else NO_SUBTYPE
		if s == want_a or s == want_b or s == M_PERSON_MEDICINE_MAN:
			kept.append(p)
		else:
			out.append(p)
	b["lodgers"] = kept
	b["occupants"] = maxi(0, int(b["occupants"]) - out.size())
	for q in out:
		_mark_inside(q, false)
	return out


# Every occupant out at once (0x407490 per slot) — what a Swarm does to a
# building it has got into (0x5105a9). Returns the person records, in slot
# order; a slot the sim never recorded comes back as null and still empties.
func eject_all(id: int) -> Array:
	if not items.has(id):
		return []
	var b: Dictionary = items[id]
	_touch_tower(b)
	var out: Array = b["lodgers"]
	b["lodgers"] = []
	b["occupants"] = 0
	for q in out:
		_mark_inside(q, false)
	return out


# WHERE FUN_00407490 PUTS A LODGER BACK (0x407525..0x407785, DECODED).
# Once his slot is cleared it calls FUN_004d80e0(P, 1), whose mode 1
# (0x4d81b8) relinks him onto the map AT HIS OWN POSITION (+0x3d/+0x3f, via
# FUN_004ee470 at 0x4d81ee unless +0x0c & 0x20000), z to the ground there and
# his velocity zeroed. Nothing on the way in moved him (mode 0 writes no
# position for anyone but a guard tower's man, and the FROZEN bit keeps the
# mover off him), so that is where he stood as he went in — `in_pt`, recorded
# by enter(). A record with no `in_pt` falls back to its own position, which
# IS the engine's rule (mode 1 relinks at +0x3d/+0x3f, whatever they hold).
# There is no engine lodger without one: `+0xa6` is raised only by
# FUN_00407150 (0x407211, the one INC in the image — popwrites +0xa6), whose
# two callers (0x434d34 command 8, 0x4e2828) are both walks that ended at the
# building, and no level-load path fills the slots. The FRONT point below is
# only for a slot holding no position at all (a bare count). Then the routine aims him OUT: FUN_004044b0's door point, slid one cell
# (FUN_004e6a70, 0x200) along the building's angle + 0x200 and snapped to
# that cell's centre (`& 0xfe00 ; + 0x100`, 0x4076d4..0x4076f2), written as
# his walk target +0x68/+0x6a; his facing +0x5d (and the heading +0x57 when
# +0x0c & 0x80) is turned with FUN_00586074(dx, -dy) (0x407757) to the slid
# point BEFORE that snap (`out_slide`). He is NOT
# put at the door or on a free cell: a Swarm's victims and a burned hut's
# people come out where they went in.
func out_point(b: Dictionary, p: Dictionary) -> Vector2i:
	if p.get("in_pt") is Vector2i:
		return p["in_pt"]
	if p.has("px") and p.has("py"):
		return Vector2i(int(p["px"]) & 0xffff, int(p["py"]) & 0xffff)
	return _units_point(b, "front_grid")


func out_target(b: Dictionary) -> Vector2i:
	var t := out_slide(b)
	return Vector2i(((t.x & 0xfe00) + 0x100) & 0xffff, ((t.y & 0xfe00) + 0x100) & 0xffff)


# The door point slid one cell along angle + 0x200, BEFORE the snap: the point
# his facing is turned to. 0x40770c..0x40771f subtract his position from the
# stack copy `[esp+0x10]/[esp+0x12]`, not from the snapped +0x68/+0x6a
# (level1_hut_race.md §19; oracle fetch_eject).
func out_slide(b: Dictionary) -> Vector2i:
	var d := _units_point(b, "door_grid")
	var t := EnginePhysicsA.move(d.x, d.y, (int(b.get("angle", 0)) + 0x200) & 0x7ff, 0x200)
	return Vector2i(t.x & 0xffff, t.y & 0xffff)


# A door/front point in engine units (512 a cell), or the anchor cell's centre
# for a model with no door record.
func _units_point(b: Dictionary, which: String) -> Vector2i:
	var v = door_point(b, which)
	if v == null:
		return Vector2i(PopWorld.wrapc(int(b["gx"])) * 512 + 256,
			PopWorld.wrapc(int(b["gy"])) * 512 + 256)
	var pt: Vector2 = v
	return Vector2i(int(round(pt.x * 512.0)) & 0xffff, int(round(pt.y * 512.0)) & 0xffff)


# The whole of that for one ex-lodger of a building that is not a guard tower:
# position, cell, facing toward the walk target. `people` relinks the cell.
func put_back(b: Dictionary, p: Dictionary, people) -> void:
	var at := out_point(b, p)
	p["px"] = at.x & 0xffff
	p["py"] = at.y & 0xffff
	p.erase("in_pt")
	if people != null:
		people.move_to(p, (int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)
	var t := out_slide(b)
	p["facing"] = EnginePhysicsA.bearing(EnginePhysicsA.s16(t.x - at.x),
		EnginePhysicsA.s16(t.y - at.y))


# FUN_00407490 with one particular person (a popup click selected him, then an
# order called him out — FUN_0043d510 -> FUN_00409ed0): his slot is cleared and
# the count drops. Matched by IDENTITY — an Array.find on dictionaries matches
# by content, and lodgers mutate.
func eject_person(id: int, p: Dictionary) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	var lodgers: Array = b["lodgers"]
	for k in range(lodgers.size()):
		if is_same(lodgers[k], p):
			_touch_tower(b)
			lodgers.remove_at(k)
			b["occupants"] = maxi(0, int(b["occupants"]) - 1)
			_mark_inside(p, false)
			return true
	return false


# FUN_004d4b50's building step (0x4d4b62..0x4d4bb1), run as a person is
# destroyed: if he is still INDOORS (`+0x0e & 0x80`) the destroy ejects him
# (FUN_00407490(b, him)) from the building on the cell under his CURRENT
# position — `cell[+8] & 0x3ff`, read without the footprint test. FUN_00407490
# only clears a slot that holds him, so a lodger who dies anywhere but on his
# own building's footprint (one the Angel of Death carried off,
# angel_of_death.md 3.4) is never ejected: the building keeps counting him
# (`+0xa6` unchanged). Ours leaves that slot as a null record (an occupant this
# sim knows nothing about, `occupant_subtypes`) rather than the engine's index
# of a freed thing, which a later FUN_00407490(b, 0) would hand to
# FUN_004d80e0 whatever had reused it — that dangling call is the one part not
# reproduced. Returns true when a slot was cleared.
func death_eject(p: Dictionary) -> bool:
	if (int(p.get("flags", 0)) & FLAG_IN_BUILDING) == 0:
		return false
	var cx := int(p.get("gx", 0)) & 127
	var cy := int(p.get("gy", 0)) & 127
	if p.has("px") and p.has("py"):
		cx = (int(p["px"]) >> 9) & 127
		cy = (int(p["py"]) >> 9) & 127
	var bid := building_on_cell(cx, cy)
	if bid >= 0 and eject_person(bid, p):
		return true
	var home := lodger_building(p)
	if home >= 0:
		var lodgers: Array = items[home]["lodgers"]
		for k in range(lodgers.size()):
			if is_same(lodgers[k], p):
				lodgers[k] = null
	return false


# FUN_004de610(thing): "up a guard tower" — the thing is in a building
# (`+0x0e & 0x80`, our FLAG_IN_BUILDING) and the building on its cell is a
# subtype-4 guard tower in state 2 (operating). The same predicate as the
# shaman's x4/3 spell range. A click on such a person selects nothing
# (unit-selection.md "[2026-10-21b]" section 3).
func up_operating_tower(p: Dictionary) -> bool:
	if (int(p.get("flags", 0)) & FLAG_IN_BUILDING) == 0:
		return false
	var id := building_on_cell(int(p.get("gx", 0)), int(p.get("gy", 0)))
	if id < 0 or not items.has(id):
		return false
	var b: Dictionary = items[id]
	return int(b["subtype"]) == TowerCoverage.BUILDING_TOWER and int(b["state"]) == STATE_NORMAL


# `b[+0x1c]`, the thing's draw-height offset (firewarrior.md, DECODED 2026-10-21):
# 0 for every building except one RAISED BY ATLANTIS_INVOKE, whose maker stores
# the snapshot's z there (`0x4792d7` / `0x47931d`: `+0x1c = stored z` for every
# re-made thing) while it rides the rising ground (state 6, `FUN_004f1530`),
# and whose ride clear (`0x4f15c5`) writes 0. A fireball aimed at it flies to
# ground + z_off + 0x10 (FireWarriors.building_z).
func set_stored_z(id: int, z: int) -> void:
	if items.has(id):
		items[id]["z_off"] = z


func clear_stored_z(id: int) -> void:
	if items.has(id):
		items[id]["z_off"] = 0


# The sprite pick's veto, FUN_004de610 (guard-tower.md section 4, DECODED
# 2026-10-21): the same predicate, and NO OWNER TEST — an enemy shaman up a
# tower is as unpickable as ours, on every path (hover, click, tracking cast).
func pick_vetoed(p: Dictionary) -> bool:
	return up_operating_tower(p)


func is_lodger(p: Dictionary) -> bool:
	return lodger_building(p) >= 0


# The building whose slots hold `p` (FUN_00409ed0's second arm walks the
# player's buildings for exactly this), or -1.
func lodger_building(p: Dictionary) -> int:
	for id in items:
		for q in items[id]["lodgers"]:
			if is_same(q, p):
				return int(id)
	return -1


# --- production ---------------------------------------------------------------

# SPROG%_POP_BAND_xx_yy, twenty bands. The values climb 30 -> 200, so births
# get slower as the tribe grows.
#
# THE BAND IS PICKED BY HEADCOUNT, NOT BY FULLNESS. This used to divide the
# population by the limit, which is exactly what the constants' own names
# ("_00_04%" ... "_95_99%") invite you to assume — and the engine does not do
# it. `FUN_00426220` computes `pct = clamp((5 * (4*n + 4)) / 200, 0, 19)`,
# which reduces to `clamp((n + 1) / 10, 0, 19)`: one band per TEN people,
# capped at twenty, with no reference to any limit at all. A tribe of 30 sits
# in the same band whether its huts allow 35 or 350.
#
# `n` is not a plain headcount but a weighted sum: the counts of subtypes 2..6
# (`player[+0xa27 + 2k]`) each times its CONV weight (`person[k][+0x1b]`, the
# words FUN_0041b3f0 reads at 0x5a70e3..0x5a71ab) — exactly what
# People.weighted_population computes and Main passes in. An older note here
# said the weights were unconverted; the x86 oracle settled it, holding
# `sprog_interval(weighted_population)` to 624 executions of FUN_0041b3f0 over
# mixed unit counts (test_engine_oracle).
func sprog_percent(pop: int, _limit: int = 0) -> int:
	if _constants == null:
		return 100
	var band := clampi((pop + 1) / 10, 0, SPROG_BANDS - 1)
	var lo := band * 5
	var hi := lo + 4
	return _constants.geti("SPROG%%_POP_BAND_%02d_%02d%%" % [lo, hi], 100)


# The band percentage as the engine holds it — 8.8 fixed point, installed by
# constant.dat's loader at 0x49c45a because the binding row carries flags bit 0.
# READ, not recomputed: GameConstants.runtime gives the value the loader left
# at 0x5aa47c + 4*band (SPROG%_POP_BAND_00_04% is the file's 30, stored
# (30 << 8) / 100 = 76), so the two truncations happen in the engine's own
# order — the loader's first, then `(that * base) >> 8` below. The
# percentage above is the fallback when no bound_constants.json is loaded.
func sprog_percent_8_8(pop: int) -> int:
	var recomputed := (sprog_percent(pop) << 8) / 100
	if _constants == null:
		return recomputed
	var lo := clampi((pop + 1) / 10, 0, SPROG_BANDS - 1) * 5
	return _constants.runtime("SPROG%%_POP_BAND_%02d_%02d%%" % [lo, lo + 4], recomputed)


# ACCUMULATOR UNITS BETWEEN BIRTHS — `FUN_0041b3f0 @0x41b3f0`:
#
#     0x41b417  sprog = typerec[+0x3c]                 ; HUTn_SPROG_TIME
#     0x41b47c  band  = (20*pop + 20) / 200            ; = (pop + 1) / 10
#     0x41b48e  band  = clamp(band, 0, 19)
#     0x41b49e  pct   = SPROG%_POP_BAND_<band>          ; 8.8 fixed point
#     0x41b4a5  return (pct * sprog) >> 8
#
# THE BASE IS `typerec[+0x3c]`, AND ITS RUNTIME VALUE IS 4000/3000/2000, not
# the 600/500/400 compiled into the executable. An earlier revision of this
# file read the compiled bytes, found 600, and "corrected" the constant.dat
# reading that was already right — both sessions had an address beside their
# number and neither checked the other. The binding table decides it:
# HUT1_SPROG_TIME binds to exactly BLDG[1]+0x3c, so the patch lands on this
# field and the compiled value never runs. sim/BuildingTypes.gd carries the
# full account; the number is no longer written down in any .gd file.
#
# Not turns — accumulator units. Divide by `2*(occupants+1)` per four turns for
# a rate: a full small hut at low population is 1187/8 ≈ 148 four-turn ticks,
# about 594 turns, and empty is four times that.
func sprog_interval(b: Dictionary, pop: int, _limit: int = 0) -> int:
	# Annotated, not inferred: `types` is untyped (it holds a BuildingTypes
	# instance created at runtime), and `:=` off an untyped value is a PARSE
	# error that kills the whole script — CLAUDE.md's note, met again here.
	var base: int = types.sprog_time(int(b["subtype"]))
	if base <= 0:
		return 0                      # only the three dwellings breed
	return (sprog_percent_8_8(pop) * base) >> 8


# `((occupants + 1) << 9) >> 8` at 0x404cdc — two per resident plus two for the
# hut itself. The `+1` is why an EMPTY dwelling still breeds.
const SPROG_PER_OCCUPANT := 2
# a byte test of +0x2e against 3 at 0x404ca6 — the accumulator runs one turn in four.
const SPROG_MASK := 3
# The state-2 enter pre-charges a finished hut to `need - 0x36` (0x404c15), so
# it starts 54 units short of its first birth rather than at zero.
const SPROG_PRECHARGE := 0x36


# One turn of breeding — FUN_00404c80, whose whole control flow is quoted
# against its addresses at the top of this file.
func _produce_turn(b: Dictionary) -> void:
	if not types.breeds(int(b["subtype"])):           # 0x404c98
		return
	if (int(b["age"]) & SPROG_MASK) != 0:              # 0x404ca6 — 1 turn in 4
		return
	# 0x404cac / 0x404cbb — no room in the tribe empties the accumulator, so a
	# hut that waited out a full population starts again from nothing rather
	# than dropping a birth the moment a slot frees.
	if not has_headroom(int(b["owner"])):
		b["sprog"] = 0
		return
	var need := sprog_interval(b, pop_of(int(b["owner"])))   # 0x404cca
	if need <= 0:
		return
	if not Frost.step(b, "sprog"):
		return                     # OURS (Ascension): a frozen hut breeds at half rate
	# NO OCCUPANCY GATE — see the header. An empty hut accrues 2, a full small
	# hut 8.
	b["sprog"] = int(b["sprog"]) \
		+ SPROG_PER_OCCUPANT * (int(b["occupants"]) + 1)
	if int(b["sprog"]) < need:                         # 0x404d04
		return
	# 0x404d43 — zeroed, not decremented by `need`. Overshoot is discarded (the
	# engine clamps to `need` at 0x404d0e first, which is the same thing given
	# the very next write is a zero), so a crowded hut cannot bank progress
	# toward a second birth.
	b["sprog"] = 0
	_emit("birth", b, {"subtype": M_PERSON_BRAVE})
	_count_birth(int(b["owner"]))


# The brave is created inside this think (`FUN_004ed8a0` at 0x404e2c,
# hut_birth.md), and the person create bumps the owner's counts on the spot
# (increments of the dword at P+0x91d and the word at P+0xa27+2*subtype, at 0x4d26e2/0x4d26eb,
# FUN_004d23d0). So a second dwelling of the same tribe thinking later in the
# SAME turn tests headroom (FUN_0041b240 sums those words) against the new
# total. Main spawns the person only after the turn's events return, and its
# snapshot was taken before the pass, so the count is carried here until the
# next snapshot replaces it (decodes/population_limit.md section 3).
func _count_birth(owner: int) -> void:
	var w: int = types.person_conv(M_PERSON_BRAVE)
	if pop_by_owner.is_empty():
		pop_now += w
		return
	pop_by_owner[owner] = int(pop_by_owner.get(owner, 0)) + w
	if owner == 0:
		pop_now += w


# Verification (`--force-birth`): the birth event FUN_00404c80 raises when the
# accumulator fills, queued for the next turn's event list. Returns false for a
# building that does not breed.
func force_birth(id: int) -> bool:
	if not items.has(id) or not types.breeds(int(items[id]["subtype"])):
		return false
	items[id]["sprog"] = 0
	_emit("birth", items[id], {"subtype": M_PERSON_BRAVE})
	pending_events.append(events.pop_back())
	return true


# =============================================================================
# THE HUT UPGRADE — FUN_004050c0 @0x4050c0
# =============================================================================
#
# Runs for EVERY building, one turn in sixteen (0x4050cd), when the type has
# somewhere to upgrade to (`typerec[+0x34] != 0` — only 1 -> 2 and 2 -> 3):
#
#     0x40510d  building[+0xa0] += (occupants << 11) >> 8      ; occupants * 8
#     0x40512a  if (building[+0xa0] >= typerec[+0x36])         ; 2400
#     0x4051f8      new = create(2, typerec[+0x34], owner, pos)
#     0x405247      give it a plan
#     0x40525d      plan[+0x96] = 0
#     0x405269      add_wood(plan, 100)                        ; open at the shell
#
# AN EMPTY HUT NEVER UPGRADES — `+0xa0 += 0` — which is the opposite of
# breeding, where the `+1` keeps an empty hut productive. The two accumulators
# sit four bytes apart and behave differently on purpose: a hut grows because
# people live in it, and breeds because it exists.
#
# A full small hut is `2400 / (3*8) = 100` sixteen-turn ticks, i.e. 1600 turns.
# The replacement starts at 100 wood, so it opens at the scaffold stage its
# wood deserves rather than as a finished building: an upgrade is a BUILD, and
# the crew have to finish it.
const UPGRADE_MASK := 0xf         # a test of +0x2e against 0xf at 0x4050cd
const UPGRADE_PER_OCCUPANT := 8   # `(occupants << 11) >> 8` at 0x40510d
const UPGRADE_START_WOOD := 100   # `FUN_004ba2c0(plan, 100)` at 0x405269


const UPGRADE_FETCH_MASK := 0x7f  # `(+0x2e & 0x7f) == 0`: the fetch arm, one turn in 128
const UPGRADE_FETCH_NUM := 12     # the 75% arm: `12 * typerec[+0x36] / 16`
# Command 7's subtype mask (commands.json, `0x5a7dc4 + 22*7`) is 4 — bit 2, the
# BRAVE. The FETCH arm picks the first lodger the mask admits.
const GATHER_MASK := 4

# `FUN_004a77d0(door point)` (via `0x40b4f0`'s `ground`): the wood lying on the
# building's DOOR cell — piles and trees, row flag 4. Main supplies it
# (`Main._ground_wood`); unset it is 0, so a hut with no hook never upgrades.
var ground_wood: Callable = Callable()


# `0x40b4f0(b, 0, 0, 0, 0)` for a built hut that can upgrade (building-info-popup
# section 4): `max(typerec[into].+0x1a - ground, 0)` (BuildingTypes.wood_need:
# the TARGET type's wood, 300 for every hut). ZERO means the 300 wood is
# stacked on the door.
func upgrade_need(b: Dictionary) -> int:
	var ground := 0
	if ground_wood.is_valid():
		ground = int(ground_wood.call(b))
	var wn: Array = types.wood_need(2, int(b["subtype"]), 0, false, 0)
	return maxi(int(wn[0]) - int(wn[1]) - ground, 0)


func _upgrade_turn(b: Dictionary) -> void:
	var subtype := int(b["subtype"])
	var into: int = types.upgrades_to(subtype)
	if into <= 0:
		return
	if (int(b["age"]) & UPGRADE_MASK) != 0:
		return
	var work: int = types.upgrade_work(subtype)
	if work <= 0:
		return
	# 0x4050e9: nobody home -> no progress, and the "no wood" mark (+0x14 &
	# 0x1000) is cleared.
	if int(b["occupants"]) <= 0:
		b["no_wood"] = false
		return
	if not Frost.step(b, "upgrade"):
		return                     # OURS (Ascension): a frozen hut upgrades at half rate
	b["upgrade"] = int(b["upgrade"]) + UPGRADE_PER_OCCUPANT * int(b["occupants"])
	if hut_log:
		print("HUT_WORK tick=%d owner=%d at (%d,%d) sub=%d age=%d occ=%d work=%d need=%d" % [hut_log_tick,
			int(b.get("owner", -1)), int(b["gx"]), int(b["gy"]), subtype, int(b["age"]), int(b["occupants"]),
			int(b["upgrade"]), upgrade_need(b)])
	var full := false
	if int(b["upgrade"]) >= work:
		b["upgrade"] = work                         # CLAMPED, not reset (0x405133)
		full = upgrade_need(b) == 0                 # the gate is `== 0` (0x405147)
	if full:
		b["upgrade"] = 0
		_emit("upgrade", b, {"into": into, "start_wood": UPGRADE_START_WOOD})
	elif (int(b["age"]) & UPGRADE_FETCH_MASK) == 0:
		b["no_wood"] = false
		# 0x405329-0x405345: the 75% arm, a SIGNED /16.
		if int(b["upgrade"]) >= (UPGRADE_FETCH_NUM * work) / 16 and upgrade_need(b) != 0:
			for p in b["lodgers"]:
				if p != null and (GATHER_MASK & (1 << int(p.get("subtype", 0)))) != 0:
					_emit("upgrade_fetch", b, {"person": p})
					break


# =============================================================================
# TRAINING — FUN_00405b80 @0x405b80
# =============================================================================
#
# THE ROUTINE AND ITS GATE ARE NOT WHAT construction.md 4.3 SAID. The building
# think tests `typerec[+0x48]`'s low byte three times in a row
# (0x40355c/0x403568/0x403574) and calls a different routine for each; training
# is a test of al against 1 leading to FUN_00405b80, and the 0x20 the doc named is the DWELLING
# think `FUN_004055f0`. The shipped flags settle it — 0x20 is set on the three
# huts, the guard tower and unused type 12, and on none of the five training
# buildings, while 0x01 holds for exactly the five. The doc's quoted arithmetic
# (0x405cb1 onward) was right and belongs to 0x405b80; only its header was
# wrong. Corrected 2026-08-24, and pinned by a converter self-check.
#
#     0x405cb1  price = train_price(owner, out, subtype, n)
#     0x405cd3  building[+0x96] = min(price, 0xffff)
#     0x405ce8  if (building[+0x98] < building[+0x96]) return   ; not paid yet
#     0x405d7d  have = Σ CONV[occupant] for occupants not already the type
#     0x405d98  cost = CONV[typerec[+0x31]]
#     0x405da0  if (cost > have) return
#     0x405fc7  q = have / cost ; r = have % cost
#     0x406102  create q of the trained type, then r braves
#
# ONE BRAVE MAKES ONE WARRIOR, and that is a runtime fact rather than a
# reading of the table: `cost` is `CONV_WARR`, which constant.dat flattens to
# 1 (see BuildingTypes.gd). The COMPILED table says 3, which would make it
# three braves per warrior — and the game plainly does not work that way, so
# the flat-CONV reading has a witness outside the binary.
const TRAIN_PRICE_CAP := 0xffff   # `min(price, 0xffff)` at 0x405cd3
# compares against 3 / 7 / 0xb / 0xf / 0x14 at 0x41b0ea..0x41b11a — the band is
# chosen by HOW MANY OF THAT UNIT the tribe already has, and the boundaries are
# the constants' own names (00_03, 04_07, 08_11, 12_15, 16_20, 21+).
const TRAIN_BAND_MAX := [3, 7, 11, 15, 20]
const TRAIN_BAND_NAMES := ["00_03", "04_07", "08_11", "12_15", "16_20", "21+"]


# `FUN_0041b0c0 @0x41b0c0`. `have` is how many of that unit the tribe owns.
func train_price(subtype: int, have: int, n := 1, human := true) -> int:
	var band := TRAIN_BAND_MAX.size()
	for i in range(TRAIN_BAND_MAX.size()):
		if have <= int(TRAIN_BAND_MAX[i]):
			band = i
			break
	# TRAIN_MANA_BAND_* as the engine holds it: a flag-1 row, so the loader
	# stored (pct << 8) / 100 (0x49c45a); read that value, don't recompute it.
	var pct_8_8 := 256
	if _constants != null:
		var tname := "TRAIN_MANA_BAND_%s" % TRAIN_BAND_NAMES[band]
		pct_8_8 = _constants.runtime(tname, (_constants.geti(tname, 100) << 8) / 100)
	var base: int = types.person_train_mana(subtype, human)
	# two multiplies (by n, then by the price), a sign-extend, a mask of the sign by 0xff, an add and
	# an arithmetic shift right by 8 (0x41b14a-0x41b15f). THE SIGN-MASK ADD IS A SIGNED DIVIDE, not a
	# rounding bias — it masks against the SIGN dword, so the correction is
	# zero for every non-negative value. Writing `(x + 0xff) >> 8` here would
	# overcharge by one mana on most prices, and it is the same idiom this
	# project already misread once on the building footprint angle.
	return (pct_8_8 * (base * n)) >> 8


func _train_turn(b: Dictionary, tribe_counts: Dictionary) -> void:
	var subtype := int(b["subtype"])
	if not types.trains_units(subtype):
		return
	var into: int = types.trains(subtype)
	if into <= 0:
		return
	if not (b.get("queue", []) as Array).is_empty():
		queue_sort(int(b["id"]), into)       # each queued man's own 16-turn clock
	# Who is inside that is not already the trained type, weighted by CONV.
	var have := 0
	for st in occupant_subtypes(int(b["id"])):
		if st == NO_SUBTYPE or st == into:
			continue
		if st == M_PERSON_MEDICINE_MAN:
			continue                       # the shaman is never a recruit
		have += types.person_conv(st)
	# `b[+0x9c] & 0x80`, "has a batch's worth of trainees" (DECODED,
	# trainer_placeholder.md §1.1): the entry FUN_00407150 sums CONV over the
	# occupants not already the trained type (0x40729f..0x4072f4) and SETS the
	# bit (0x407328) iff that sum is nonzero and >= CONV[out] (0x407301..
	# 0x40731c), else CLEARS it (0x4073fc); the eject FUN_00407490 re-runs the
	# same test through FUN_00408d20 (0x40756e) and sets (0x40757a) or clears
	# (0x4075f1) it. Nothing else writes the bit (popwrites +0x9c --bit=0x80;
	# 0x40a39d's `and word, 0x7fff` is bit 0x8000). Occupants change only at
	# entry and eject, so recomputing here every turn is the same value.
	b["train_active"] = have > 0 and have >= types.person_conv(into)
	if not bool(b["train_active"]):
		b["train_price"] = 0
		_train_idle_turn(b, into)
		return
	var owned := int(tribe_counts.get(into, 0))
	# `count` (0x405c91..0x405c9a, mana.md 7): the CONV sum of the recruits over
	# CONV[output], zero when the sum is short of it — at retail CONV (1) the
	# number of occupants not already the trained type. The price is PER HEAD.
	var cost: int = types.person_conv(into)
	var count := (have / cost) if cost > 0 and have >= cost else 0
	var price := train_price(into, owned, count, int(b["owner"]) == 0)
	b["train_price"] = mini(price, TRAIN_PRICE_CAP)
	if int(b["train_paid"]) < int(b["train_price"]):
		return                             # 0x405ce8 — not paid for yet
	if cost <= 0 or cost > have:
		return                             # 0x405da0
	var q: int = have / cost
	var r: int = have % cost
	b["train_paid"] = 0
	_emit("trained", b, {"into": into, "count": q, "braves": r,
		"price": int(b["train_price"])})


# --- THE PLACEHOLDER RULE: FUN_00405b80's no-trainee branch (0x406432) -------
#
# docs/engine/decodes/trainer_placeholder.md. A trainer whose occupants are all
# placeholders — the trained type itself, or the SHAMAN (CONV 0) — has `+0x9c &
# 0x80` clear, and on one building turn in sixteen (`+0x2e & 0xf`):
#
#     S = slot 0;  if S is not (out-type or subtype 7): stop          0x40649b..a6
#     Q = the door queue's head;  if none: stop                      0x4064ac..bd
#     if Q is neither out-type nor subtype 7: eject S                0x4064e0..f8
#     if nobody queued is anything but out-type: stop               0x406500..73
#     the out-type people at the queue's HEAD restart their command   0x40659e..d9
#         (+0x2d = 0, +0xc |= 0x40000000: they walk back and re-join at the tail)
#     +0x9d |= 0x20 (re-sort the queue);  eject S                    0x4065e4..eb
#
# One placeholder out per sixteen turns, and only ever slot 0. The second eject
# is a no-op when the first already ran (FUN_00407490 finds no slot, 0x4074f4).
# The test uses SUBTYPE alone — a foreign or stunned occupant is not special.
func _train_idle_turn(b: Dictionary, into: int) -> void:
	if (int(b["age"]) & 0xf) != 0:
		return
	var lodgers: Array = b["lodgers"]
	if int(b["occupants"]) <= 0 or lodgers.is_empty() or lodgers[0] == null:
		return
	var s: Dictionary = lodgers[0]
	var st := int(s.get("subtype", 0))
	if st != into and st != M_PERSON_MEDICINE_MAN:
		return
	var queue: Array = queue_of(b)
	if queue.is_empty():
		return
	var any_trainable := false
	for q in queue:
		if int(q.get("subtype", 0)) != into:
			any_trainable = true             # the shaman counts here (0x40653d)
			break
	# (A head that is neither out-type nor the shaman makes `any_trainable`
	# true as well, so the first eject never runs without the second.)
	if not any_trainable:
		return
	while int(queue[0].get("subtype", 0)) == into:
		var back = queue.pop_front()         # restarts: walks back, re-joins last
		queue.append(back)
	_eject_slot0(b)


func _eject_slot0(b: Dictionary) -> void:
	_touch_tower(b)
	var lodgers: Array = b["lodgers"]
	var s = lodgers.pop_front()
	b["occupants"] = maxi(0, int(b["occupants"]) - 1)
	_mark_inside(s, false)
	b["door_busy"] = 0xc                     # 0x40778c
	_emit("eject", b, {"stunned": false, "n": 1, "people": [s], "placeholder": true})


# The live queue, pruned the way FUN_00409580 prunes it every turn: a person
# stays only while he is still waiting for THIS building (ours: `queued_at`,
# cleared by any new order) and alive and not indoors.
# A rebuild that drops anyone ends as FUN_00409580 does (0x4096cf..0x4096fa):
# `b[+0x9c] |= 0x2000` and `b[+0xac]` = the index of the first person dropped,
# clamped to 0..255 (`q_restart`); the next command-8 think hands that place's
# new occupant `+0xa9 = 2` (0x43475b, Main._trainer_queue_turn).
func queue_of(b: Dictionary) -> Array:
	var q: Array = b.get("queue", [])
	var keep: Array = []
	var first_drop := -1
	for i in range(q.size()):
		var p = q[i]
		var ok: bool = p != null and p is Dictionary and not bool(p.get("dead", false)) \
			and int(p.get("queued_at", 0)) == int(b["id"]) \
			and (int(p.get("flags", 0)) & FLAG_IN_BUILDING) == 0
		if ok:
			keep.append(p)
		elif first_drop < 0:
			first_drop = i
	if first_drop >= 0:
		b["q_restart"] = clampi(first_drop, 0, 255)
	b["queue"] = keep
	return keep


# FUN_00409b10: join at the TAIL. Who may queue is the executor's business
# (command 8 sub 1 -> 2 on a 0x800-flagged type whose door is busy or full).
func queue_join(id: int, p: Dictionary) -> void:
	if not items.has(id):
		return
	var b: Dictionary = items[id]
	var q: Array = queue_of(b)
	for x in q:
		if is_same(x, p):
			return
	p["queued_at"] = id
	# Sub 2 -> 3 (0x434a4f..0x434a79): +0xa9 = 0, +0xaa = the tail's + 1 (0
	# with nobody queued), then FUN_00409b10 appends him.
	p["q_place"] = int((q.back() as Dictionary).get("q_place", q.size() - 1)) + 1 if not q.is_empty() else 0
	p["q_cd"] = 0
	q.append(p)


# Command 8 sub 3 (0x434ab6..0x434af3): the queue's HEAD goes in when there is
# room (`+0xa6 < typerec[+0x20]`) and the door is not busy (`+0xab == 0`); the
# door then counts 16 (0x4350e4). Returns the person who may enter, or null.
func queue_admit(id: int):
	if not items.has(id):
		return null
	var b: Dictionary = items[id]
	var q: Array = queue_of(b)
	if q.is_empty() or int(b.get("door_busy", 0)) != 0:
		return null
	if int(b["occupants"]) >= capacity_of(b):
		return null
	# Sub 3 admits on room and a quiet door only. The walk-in COUNT is sub 4's
	# (0x434c9e..0x434cea), taken when he is back at the door after sub 6/7's
	# walk; refused there, he re-joins at the tail (sub 8). Main does both.
	var p: Dictionary = q.pop_front()
	p.erase("queued_at")
	b["door_busy"] = 0x10
	# He leaves sub 3, so the next building turn's predicate check rebuilds the
	# queue without him (0x4034e0 -> FUN_00409580): first dropped index 0.
	b["q_restart"] = 0
	return p


# 0x434f89..0x4350a4, run by EACH QUEUED PERSON on his own clock: on a turn
# where his `+0x2e & 0xf` is 0 (a byte test of +0x2e against 0xf, 0x434f89) and his
# swap lock `+0xa9` is clear (0x434f93), if HE is the trained type
# (`typerec[+0x31]`, the compare at 0x434fb4) and the one behind him (`+0x85`)
# is not (0x434fee), they change places and both take `+0xa9 = 1`
# (0x435093/0x43509a), so neither swaps again that turn. `phase` is +0x2e.
# Called every building turn; one pass front to back, a swapped pair skipped.
# After relinking, each walks to the OTHER's place (FUN_00409710(b, N.+0xaa)
# for P, (b, P.+0xaa) for N; the places themselves are not swapped) and both
# take +0xa9 = 1 (`q_aim`, `q_cd`, acted on by Main._trainer_queue_turn), so
# each re-reads his place from his new predecessor on his next turn
# (hut_walk_in.md 1.1a). OURS: the swap test runs in queue order from the
# building turn rather than in each person's own think (thing order).
func queue_sort(id: int, into: int) -> void:
	if not items.has(id):
		return
	var q: Array = queue_of(items[id])
	var i := 0
	while i + 1 < q.size():
		if (int(q[i].get("phase", 0)) & 0xf) == 0 \
				and int(q[i].get("subtype", 0)) == into and int(q[i + 1].get("subtype", 0)) != into:
			var t = q[i]
			q[i] = q[i + 1]
			q[i + 1] = t
			q[i]["q_aim"] = int(q[i + 1].get("q_place", i + 1))   # N aims at P's place
			q[i + 1]["q_aim"] = int(q[i].get("q_place", i))       # P at N's
			q[i]["q_cd"] = 1
			q[i + 1]["q_cd"] = 1
			i += 2
		else:
			i += 1


# FUN_00405b80's tail (0x40635c..0x4063cb): after a batch, every occupant whose
# subtype is NOT the trained type is taken out (FUN_00407490), has its commands
# cleared (0x436ca0) and is DELETED (0x4ef180). Occupants already of the trained
# type are not touched — they stay inside. Returns the removed records in slot
# order; the caller decides what deletion means for each (the shaman: deleted
# under the Faithful rules as the bytes do, put out alive under the Ascension
# rules - Main._finish_training).
func remove_non_type(id: int, into: int) -> Array:
	if not items.has(id):
		return []
	var b: Dictionary = items[id]
	_touch_tower(b)
	var kept: Array = []
	var out: Array = []
	for p in b["lodgers"]:
		if p != null and int(p.get("subtype", 0)) == into:
			kept.append(p)
		else:
			out.append(p)
	b["lodgers"] = kept
	b["occupants"] = kept.size()
	for q in out:
		_mark_inside(q, false)
	return out


# Every training building one owner has — the mana commit's walk over the
# player's building list, filtered by the trainer bit (0x41a6c6).
func trainers_of(owner: int) -> Array:
	var out: Array = []
	for id in items:
		var b: Dictionary = items[id]
		if int(b["owner"]) == owner and types.trains_units(int(b["subtype"])):
			out.append(b)
	return out


# FUN_0041ae60 @0x41ae60: the mana HELD in a player's buildings — the sum of
# `+0x98` (`train_paid`) over every building with the trainer bit (the same
# walk and filter as the commit's, 0x41a6b8). The human's shaman-death base
# adds it to the banked spell mana (FUN_004d5fe0, 0x4d600d).
func held_mana(owner: int) -> int:
	var total := 0
	for b in trainers_of(owner):
		total += int(b.get("train_paid", 0)) & 0xffff
	return total


# --- the area notification — FUN_0044f2f0 ------------------------------------
#
# `flags` is the engine's: bit 0 "your ground moved", bit 1 "die". The block is
# SQUARE and radius is in CELLS, `(2r+1) x (2r+1)`, not a disc (0x44f370).
#
# The engine walks the cells and flags the things standing on them; we walk the
# buildings and test whether any footprint cell falls in the block. Same set,
# and O(buildings) rather than O(cells) — a volcano notifies a 15x15 block
# every turn for a hundred turns.
# FUN_0044f2f0 flags the SCENERY in the block too (burning trees, piles and
# flames read `+0x0c & 4` as a ground re-check, sim/SceneryFire.gd). Main hands
# in a Callable(cx, cy, radius); it runs for every notification with bit 0, from
# whichever writer raised it.
var ground_moved_hook: Callable = Callable()


func notify(flags: int, cx: int, cy: int, radius: int, owner := -1) -> void:
	if (flags & 1) and ground_moved_hook.is_valid():
		ground_moved_hook.call(cx, cy, radius)
	var mask := 0
	if flags & 1:
		mask |= FLAG_GROUND_MOVED
	if flags & 2:
		mask |= FLAG_DIE
	if mask == 0:
		return
	# The same call flags a PLANNED site through the id on its marker cells
	# (plan[+0x0c] |= 4), which its next state-1 think turns into the placement
	# re-check (Construction.notify_ground_moved, damaged_ground.md §4).
	if (flags & 1) and construction != null:
		construction.notify_ground_moved(cx, cy, radius, self)
	for id in items:
		var b: Dictionary = items[id]
		if not _touches_block(b, cx, cy, radius):
			continue
		b["flags"] = int(b["flags"]) | mask
		if flags & 2:
			b["attacker"] = owner          # FUN_00408d00, thing[+0xaf]


func notify_ground_moved(cx: int, cy: int, radius: int) -> void:
	notify(1, cx, cy, radius, -1)


func ignite(cx: int, cy: int, radius: int, owner := -1) -> void:
	notify(3, cx, cy, radius, owner)


func _touches_block(b: Dictionary, cx: int, cy: int, radius: int) -> bool:
	if _in_block(int(b["gx"]), int(b["gy"]), cx, cy, radius):
		return true
	for c in b["cells"]:
		if _in_block(c.x, c.y, cx, cy, radius):
			return true
	return false


static func _in_block(gx: int, gy: int, cx: int, cy: int, radius: int) -> bool:
	return absi(PopWorld.wrap_delta(cx, gx)) <= radius \
		and absi(PopWorld.wrap_delta(cy, gy)) <= radius


# --- the turn ----------------------------------------------------------------

# One GAME TURN for every building. Returns the event list; the caller owns the
# visual half (debris, splash, flames, removing the node).
# `tribe_counts` is subtype -> how many the owner already has, which the
# training price needs (the band at 0x41b0e2 reads `player[+0xa27 + 2*subtype]`).
# Passed in rather than looked up so this module keeps not knowing about People.
func turn(world, tribe_counts := {}) -> Array:
	world_ref = world
	_smoke_turn()
	events.clear()
	events.append_array(pending_events)
	pending_events.clear()
	var dead: Array = []
	for id in items:
		var b: Dictionary = items[id]
		if int(b["state"]) == STATE_GONE:
			continue                                 # swept below
		b["age"] = int(b["age"]) + 1                 # thing[+0x2e]
		# +0xab, the door-busy count: -1 per building turn (0x4032e0..ec).
		if int(b.get("door_busy", 0)) > 0:
			b["door_busy"] = int(b["door_busy"]) - 1
		# +0xad / +0xae / +0x14 & 0x40, the walk-in counter's ageing.
		var wa := walk_ins_aged(int(b["entries"]), int(b["entries_timer"]),
			bool(b["entries_flag"]), int(b["age"]))
		b["entries"] = wa[0]
		b["entries_timer"] = wa[1]
		b["entries_flag"] = wa[2]
		# The shell's damage delay (+0x94, FUN_004b8bb0): counted down while it
		# is above 1 - dismantle.md section 3. A building hit in the last ~1200
		# turns cannot be taken apart.
		if int(b.get("dmg_delay", 0)) > 1:
			b["dmg_delay"] = int(b["dmg_delay"]) - 1
		elif int(b.get("dmg_delay", 0)) == 1 and (int(b["age"]) & 15) == 0:
			# 0x4b8e1d: 1 -> 0 on a 16-turn boundary, then FUN_0040afd0 (0x4b8e29).
			b["dmg_delay"] = 0
			cut_footprint_smoke(b["cells"])
		_prologue_turn(b)
		# 0x403432 / 0x40347d — the collapse's pool fill and the damage
		# accumulator run for every live building BEFORE the state switch
		# (0x403527), so a burning or collapsing building takes them too, and
		# so does one under construction (0x4032f5's skip lands before them).
		_damage_turn(b)
		if not items.has(id) or int(b["state"]) == STATE_GONE:
			continue
		_attacked_latch_turn(b)
		match int(b["state"]):
			STATE_COLLAPSE:
				if _tick_collapse(b):
					dead.append(id)
				continue
			STATE_BURNING:
				if _tick_burn(b):
					dead.append(id)
				continue
		# 0x4032f5 — the exempt bit (states 5 and 6 only: a sinking Vault, a
		# building riding a rise/sink) skips the whole block. A building under
		# construction (state 1) does NOT: it still takes the ground check and
		# the die bit below, and only the per-type think (state 2's switch arm)
		# is withheld from it.
		if int(b["flags"]) & FLAG_EXEMPT:
			continue
		# 0x4033a4 — FUN_0051fed0, the target claim's decay: the bits a picker
		# left on this building (TargetPick, firewarrior.md section 4).
		if int(b.get("claim", 0)) != 0:
			TargetPick.decay(b, (int(b["age"]) & 1) == 1)
		# 0x404bc2 - the OPERATING enter (first turn seen in state 2).
		if not bool(b.get("op_seen", false)) and int(b["state"]) == STATE_NORMAL:
			b["op_seen"] = true
			check_boat_strip(world, b)
		# 0x4032fc — the ground check, one turn in four (0x4080b1) unless the
		# type is stone (`typerec[+0x49] & 0x80`: the Vault, the prison).
		if (int(b["flags"]) & FLAG_GROUND_MOVED) \
				and ((int(b["age"]) & CHECK_MASK) == 0 or is_stone_type(int(b["subtype"]))):
			_ground_check(world, b)
		# The three things the building think runs for every operating
		# building, in the engine's own order at 0x403581-0x40358b: the
		# upgrade accumulator, then breeding. Training hangs off the flag
		# chain just above them (0x403568) and is dispatched by subtype.
		# Each queued man's own 16-turn swap (command 8, 0x434f89..0x4350a4)
		# runs on any queue type against `typerec[+0x31]`: a trainer's in
		# _train_turn; a yard's here, where +0x31 is its VEHICLE type (13: 1,
		# 14: 2, 15: 3, 16: 4), read as a person subtype all the same.
		if not (b.get("queue", []) as Array).is_empty() and not types.trains_units(int(b["subtype"])):
			queue_sort(int(b["id"]), types.trains(int(b["subtype"])))
		if int(b["state"]) == STATE_NORMAL:
			_upgrade_turn(b)
			if types.trains_units(int(b["subtype"])):
				_train_turn(b, tribe_counts)
			_produce_turn(b)
		# 0x40330c — the die bit. Consumed even when it cannot be acted on.
		if int(b["flags"]) & FLAG_DIE:
			b["flags"] = int(b["flags"]) & ~FLAG_DIE
			set_burning(b, -1)      # the attacker is already on the building (notify)
	if not repairs.is_empty():
		_repairs_turn(world)
	# The wood-death sweep (STATE_GONE): whatever ran out of hit points this
	# turn — here or, for the tornado, since the last turn — leaves now.
	for id in items:
		var g: Dictionary = items[id]
		if int(g["state"]) != STATE_GONE:
			continue
		if bool(g.get("dismantled", false)):
			# FUN_004ef180 on the shell and the building: FUN_00403860's full
			# teardown (dismantle.md section 4) — everyone inside out, the
			# tower's coverage bit (the erase below touches it), the footprint
			# and territory un-stamps (both derive from `items`, so erasing is
			# the un-stamp; the LIGHT nibble does not, and the erase loop below
			# un-stamps it) — with no scorch and no message. The +0xaf kill
			# credit rides the event's `attacker` (Main).
			if int(g["occupants"]) > 0:
				_emit("eject", g, {"stunned": false, "n": g["occupants"],
					"people": eject_all(int(id))})
			_emit("destroyed", g, {"burned": false, "wood": false, "dismantled": true})
			dead.append(id)
			continue
		# FUN_00403820 -> FUN_00403860: every destroy puts everyone inside out
		# (0x4038a6..0x4038c1), a wood death as much as a dismantling. Without
		# it they were lost with the record: alive, counted, drawn nowhere, so
		# a tribe whose hut a Tornado flattened could never be finished off.
		if int(g["occupants"]) > 0:
			_emit("eject", g, {"stunned": false, "n": g["occupants"],
				"people": eject_all(int(id))})
		if bool(g.get("scorch_pending", false)):
			_scorch_footprint(g)
		# A wood death is FUN_0040b230 + destroy: the accumulator (0x4094a7)
		# and the tornado (FUN_004364a0) both score the OWNER's loss, stat 7
		# (sim/LevelStats.gd), which a terrain shatter or drowning does not.
		_emit("destroyed", g, {"burned": false, "wood": true, "owner_loss": true})
		dead.append(id)
	for id in dead:
		if items.has(id):
			_touch_tower(items[id])
			# FUN_00403820 -> FUN_00403860, every building destroy: the
			# footprint un-stamp FUN_00403a00(b, 0) then (b, 4) (0x4038c6 /
			# 0x4038d1) — the same pair `unregister` runs. Mode 0 rebuilds each
			# footprint cell's light nibble WITHOUT the building's term. Erasing
			# the item does not do it: the nibble lives in World.light_bias, so
			# a burnt-out hut left its shadow (bias 6 = 96 bigf0 columns darker)
			# baked into the ground for the rest of the level, a soft near-black
			# blob over the grey scorch (docs/engine/decodes/scorch_stain.md §4).
			if light != null:
				light.stamp_building(items[id], 0)
				light.stamp_building(items[id], 4)
		items.erase(id)
	if not dead.is_empty():
		_cells_version += 1
	# The turn's tail (0x4ec992..0x4ec9a6): coverage for the tribes whose
	# towers changed, then the byte is cleared.
	coverage_turn()
	return events


func coverage_turn() -> void:
	if towers_changed != 0:
		coverage.rebuild(items, towers_changed, _constants)
		towers_changed = 0


func _emit(kind: String, b: Dictionary, extra := {}) -> void:
	# `model` and `angle` travel WITH the event because the record does not
	# survive it: `_tick` erases every dead building before returning `events`,
	# so a consumer that looks the id back up gets null exactly when it matters
	# most — on "destroyed", which is the one event that needs the mesh. That
	# cost a debugging round (pieces=0 with every entry condition true).
	var e := {"kind": kind, "id": b["id"], "gx": b["gx"], "gy": b["gy"],
		"owner": b["owner"], "variant": b["variant"],
		"model": b.get("model", ""), "angle": int(b.get("angle", 0)),
		"building_subtype": int(b.get("subtype", 0)),
		# +0x41 and the shake's +0x6c/+0x6e: a DROWNED building's wreck is
		# cloned from them (FUN_00500d1b copies +0x68..+0xaf; sim/DrownWreck.gd).
		"z": int(b.get("z", 0)), "pitch": int(b.get("pitch", 0)),
		"roll": int(b.get("roll", 0)),
		# +0xaf, the last attacker's tribe: what the end-of-level statistics
		# credit with an enemy building destroyed (sim/LevelStats.gd).
		"attacker": int(b.get("attacker", -1))}
	e.merge(extra)
	events.append(e)


# --- BOAT_HUT_REPAIR (effect 7/0x53), sim/BoatHutRepair.gd -------------------
var repairs: Dictionary = {}           # hut id -> {hut, reach, step}
var repairs_spawned := 0


# `FUN_0040b860` refusal at the OPERATING enter (0x404bc2) and in the ground
# check (0x408605 / 0x40874c): a boat hut whose water strip is not all sea
# spawns the dredging effect. One per hut (the engine's effect sits on the
# hut's cell; a second spawn on a live one is NOT modelled).
func check_boat_strip(world, b: Dictionary) -> void:
	var st := int(b["subtype"])
	if st != SUBTYPE_BOAT_HUT and st != SUBTYPE_BOAT_HUT_2:
		return
	if repairs.has(int(b["id"])) or (b["sea_ok"] as Dictionary).is_empty():
		return
	if BoatHutRepair.hut_strip_ok(b, world, facing_of(int(b["angle"]))):
		return
	repairs[int(b["id"])] = {"hut": int(b["id"]), "reach": 0,
		"step": BoatHutRepair.REACH_STEP0}
	repairs_spawned += 1


# `+0x9c |= 0x40 ; +0x9e = typerec[+0x2e] - backoff` (0x515c33 / 0x515ccb):
# the same prime FUN_0041b8b0 writes (collapse_tribe), with a fixed backoff.
func prime_burn_down(b: Dictionary, backoff: int) -> void:
	var thr: int = types.damage_threshold(int(b["subtype"])) if types != null else 0
	b["collapsing"] = true
	b["dmg"] = (thr - backoff) & 0xffff


func _repairs_turn(world) -> void:
	for id in repairs.keys():
		# OURS (Ascension): a frozen yard's repair thinks on alternate turns.
		var rb = items.get(id, null)
		if rb is Dictionary and not Frost.step(rb, "repair"):
			continue
		if BoatHutRepair.think(self, world, repairs[id]):
			repairs.erase(id)


# --- (A) the ground check — FUN_00408080 ------------------------------------

func _ground_check(world, b: Dictionary) -> void:
	var cells: Array = b["cells"]
	if cells.is_empty():
		# Nothing to stand on, nothing to judge. Stop re-checking.
		b["flags"] = int(b["flags"]) & ~FLAG_GROUND_MOVED
		return
	var subtype := int(b["subtype"])
	var floats: bool = subtype == SUBTYPE_BOAT_HUT \
		or subtype == SUBTYPE_BOAT_HUT_2

	# --- pass 1: measure ------------------------------------------------
	var sum := 0
	var under := 0
	for c in cells:
		var a: int = world.get_alt(c.x, c.y)
		sum += a
		if a <= 0:
			under += 1
	if not floats:
		var avg: int = sum / cells.size()          # C truncating division
		b["z"] = maxi(1, avg)                      # `if (avg <= 0) avg = 1`
		# +0x41 is written here (0x40825a), so a building is RE-SEATED by every
		# ground check, not only at its create: the Vault's sink starts from
		# this (Worship.vault_alt).
		b["seated"] = true
	elif int(b["z"]) < 1:
		b["z"] = 1                                 # 0x4082a7

	var verdict := 0
	var stone := is_stone_type(subtype)
	if not floats and not stone:
		# 0x408264: the grace counter re-arms whenever the flooded count moves,
		# which is what stops a building being re-levelled INTO the sea it is
		# already sinking in.
		if int(b["under"]) != under:
			b["grace"] = 8
			b["under"] = under
		if int(b["grace"]) > 1:
			b["grace"] = int(b["grace"]) - 1
		if (cells.size() * DROWN_NUM) / DROWN_DEN < under:
			verdict = VARIANT_DROWNED

	# --- pass 2: judge every footprint cell -----------------------------
	# typerec[+0x46] / [+0x44]: 200 / 2 for every type but the stone two.
	var tol: int = types.geti(subtype, "relevel_tol", ALT_TOLERANCE) if types != null else ALT_TOLERANCE
	var step: int = types.geti(subtype, "relevel_step", RELEVEL_STEP) if types != null else RELEVEL_STEP
	var ground_moved := false
	if verdict == 0:
		var sea_ok: Dictionary = b["sea_ok"]
		for c in cells:
			var z: int = int(b["z"])
			if floats and sea_ok.has(c):
				z = 0                              # 0x408328
			var diff: int = world.get_alt(c.x, c.y) - z
			if diff == 0:
				continue
			ground_moved = true
			if absi(diff) > tol:
				# 0x4083a7 sets the verdict and the scan stops at once: the
				# inner loop's head tests it first (0x40830e a self-test of the flag;
				# nonzero jumps to 0x4083c7) and so does the outer one (0x4082f3, a
				# nonzero-jump to 0x408805). The cells BEFORE this one in SHAPES order (rows
				# outer, x inner — the order `cells` holds) were re-levelled
				# this pass; the rest are left as they lie.
				verdict = VARIANT_SHATTERED
				break
			# 0x40837f — never RAISE open sea while the grace counter is live.
			if int(b["grace"]) > 1 and world.get_alt(c.x, c.y) == 0:
				continue
			_step_alt_toward(world, c.x, c.y, z, step)

	if verdict != 0:
		_destroy(b, verdict)
		return
	if floats:
		check_boat_strip(world, b)                 # 0x408605 / 0x40874c
	if ground_moved:
		return                                     # keep re-levelling
	# 0x40849f — flat again, stop checking.
	b["grace"] = 0
	b["flags"] = int(b["flags"]) & ~FLAG_GROUND_MOVED


# FUN_0044fde0's single-cell walk: move `step` toward the target, or land on it.
static func _step_alt_toward(world, gx: int, gy: int, target: int,
		step: int) -> void:
	var cur: int = world.get_alt(gx, gy)
	var d: int = cur - target
	if d == 0:
		return
	if step < absi(d):
		world.set_alt(gx, gy, cur - signi(d) * step)
	else:
		world.set_alt(gx, gy, target)


# --- destruction --------------------------------------------------------------

func _destroy(b: Dictionary, variant: int) -> void:
	if int(b["flags"]) & FLAG_LOCKED:
		return
	b["state"] = STATE_COLLAPSE
	b["collapse"] = COLLAPSE_TURNS
	b["variant"] = variant
	b["flags"] = int(b["flags"]) | FLAG_DESTROYED
	_emit("collapse_begin", b)


# The engine's explicit kill — the Volcano's eruption sweep and anything else
# that destroys outright rather than by raising the die bit (0x50e5e6).
func shatter(id: int) -> void:
	if not items.has(id):
		return
	var b: Dictionary = items[id]
	if int(b["state"]) == STATE_COLLAPSE:
		return
	_destroy(b, VARIANT_SHATTERED)


# --- TORNADO DAMAGE: hit points are WOOD -----------------------------------
#
# FUN_004980a0(b, 1) via the tornado (docs/engine/decodes/tornado.md §2.3,
# §3.6): the building's SHELL carries its hit points at `+0x96`, starting at the
# type's runtime max (`typerec[+0x1a]`, which constant.dat's WOOD_* rows patch —
# the same number as the wood it costs: hut 300, tower 500, temple 800). Each
# hit drops one wood pile and takes 100 (`FUN_004ba2c0(shell, -100)`), so a hut
# falls to the third hit and a temple to the eighth; the stage `+0x78` is
# recomputed as `clamp((4hp-1)/(max-1), 0, 3)`, 4 at full. Stone buildings
# (typerec flag 0x8000 — only types 18 and 19, the Vault and the prison) are
# never hit. The tornado reaches a building only through its ANCHOR cell.
#
# A NEW construction site is hit too: its building (state 1) has the PLAN under
# construction as its shell (`+0x82`, so FUN_00498140 makes nothing), and the
# shell's `+0x96` is the wood delivered so far, which ours keeps on the plan. So
# the tornado knocks construction BACKWARDS, 100 wood and one pile a hit, the
# stage recomputed by FUN_004ba2c0 (`Construction.add_wood`), the 1200-turn
# repair delay set on the shell (FUN_004ba590), and at 0 FUN_0040b130 deletes
# shell and building at once (`_site_hit`). A hit that ends a building by its
# wood takes the wood death (`_wood_death`: scorch, smoke, gone).
const STONE_FLAG := 0x8000
const TORNADO_HIT := 100


# The building the tornado's scan meets on cell (cx, cy): the type-2 thing on
# that cell's thing list (`cell[+6]`, walked at 0x50f6a6). A thing sits on ONE
# list — `+0x20`/`+0x22` are a single next/prev pair, and the link FUN_004ee470
# files it under the cell of its own position — so a building is met only on
# ONE cell, never on the rest of its footprint (those cells name it through
# `cell[+8]`, which this scan never reads).
#
# THAT CELL IS THE SEAT'S, not the anchor corner's: the create seats the
# building once (FUN_00403d50, called at 0x4032b1 and 0x4036d6), and the seat
# ends in the move FUN_004ee580 (0x403eac), which relinks the thing whenever
# `(old ^ new) & 0xfe00` on either axis — i.e. under the cell of the SEAT.
# For huts, warrior huts, spy huts, guard towers and the Vault the seat lies
# in the anchor cell at every facing; for boat, balloon and firewarrior huts it
# is a neighbour at every facing, for temples at three facings of four (which
# three depends on the tribe's model: their pivots straddle 512). `thing_cell`.
#
# The building case (0x50f835..0x50f91e) tests NOTHING about the building's
# state — only the stone flag. So a building the tornado has already hit
# (which FUN_00498140 moved to STATE 1, under repair) is hit again on the next
# lucky turn, and so is a burning one. `anchored_at` (state 2 only) is the
# wrong question here: asked it, a funnel parked on a tower hit it ONCE, the
# hit sent it to state 1 and the tower was invisible to every later turn and
# every later tornado. A new construction site is met too (its building is on
# its anchor cell's list from the shell's create); a record already destroyed
# is no longer on any list.
#
# The Blast shockwave asks the same question (`struck`/`struck_at`): neither of
# its arms tests the state either (0x50bacf..0x50bb26 for the thing on the
# cell, 0x50bb3b..0x50bb94 for the footprint).
func tornado_target_at(cx: int, cy: int, sites := true) -> int:
	var x := PopWorld.wrapc(cx)
	var y := PopWorld.wrapc(cy)
	for id in items:
		var b: Dictionary = items[id]
		# The seat is never more than a cell or two from the anchor: skip the
		# rest before computing it.
		if absi(PopWorld.wrap_delta(int(b["gx"]), x)) > 3 \
				or absi(PopWorld.wrap_delta(int(b["gy"]), y)) > 3:
			continue
		if thing_cell(b) != Vector2i(x, y):
			continue
		if not struck(int(id)) and (not sites or site_plan(int(id)).is_empty()):
			continue
		return int(id)
	return -1


# The cell whose thing list holds the building: its seat's (FUN_00403d50 ->
# FUN_004ee580, see above). A model with no SHAPES record seats on its anchor's
# centre (seat_units), so this is the anchor for it.
func thing_cell(b: Dictionary) -> Vector2i:
	var s := seat_units(String(b.get("model", "")), int(b.get("angle", 0)),
		int(b["gx"]), int(b["gy"]))
	return Vector2i((s.x >> 9) & 127, (s.y >> 9) & 127)


# (The Blast's damage is the generic accumulator's; a new site takes it too, on
# its plan's wood — see `_damage_turn`.)
func struck_at(cx: int, cy: int) -> int:
	return tornado_target_at(cx, cy, false)


# A building an area effect reaches in ANY state: everything but a record
# already destroyed (no longer on a thing list, its `cell[+8]` cleared). A NEW
# construction site counts: FUN_00409200 tests only the stone bit and
# `[0x895da7] & 4`, and the building think runs FUN_004092a0 (0x40347d) with no
# state test before it, so its hit points are its plan's wood (`site_plan`,
# taken by `_damage_turn` through `_site_hit`, as the tornado's are).
func struck(id: int) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	if (int(b["flags"]) & FLAG_DESTROYED) != 0 or int(b["state"]) == STATE_GONE:
		return false
	return true


func anchored_at(cx: int, cy: int) -> int:
	var x := PopWorld.wrapc(cx)
	var y := PopWorld.wrapc(cy)
	for id in items:
		var b: Dictionary = items[id]
		if int(b["gx"]) == x and int(b["gy"]) == y \
				and (int(b["flags"]) & (FLAG_DESTROYED | FLAG_EXEMPT)) == 0 \
				and int(b["state"]) == STATE_NORMAL:
			return int(id)
	return -1


func tornado_can_hit(id: int) -> bool:
	if not items.has(id):
		return false
	var st := int(items[id]["subtype"])
	if types != null and (types.geti(st, "flags", 0) & STONE_FLAG) != 0:
		return false
	return true


func max_hp(b: Dictionary) -> int:
	var st := int(b["subtype"])
	if st == PRISON:
		return 0                  # typerec[+0x1a] = 0: a prison shell starts with no hit points
	var m: int = types.wood_cost(st) if types != null else 0
	return m if m > 0 else 300


func hp_stage(hp: int, maxhp: int) -> int:                     # FUN_004ba2c0
	if hp >= maxhp:
		return 4
	if hp <= 0:
		return 0
	return clampi((4 * hp - 1) / maxi(1, maxhp - 1), 0, 3)


const PRISON := 19                      # building subtype 0x13, docs/engine/decodes/prison.md
const FOREIGN_OK_FLAG := 0x100000     # typerec[+0x4a] & 0x10: accepts another tribe
const VAULT := 18


# The enters of states 5 and 6 (0x4031ad, 0x4031c2 -> FUN_004f1500): both set
# `+0x0c |= 0x2000000 | 0x100000` (exempt + locked), and a rider also
# `+0x14 |= 0x204000`. This is the ONLY place the exempt bit is written.
func enter_exempt_state(id: int, state: int) -> bool:
	if not items.has(id) or (state != STATE_SINKING and state != STATE_RIDING):
		return false
	var b: Dictionary = items[id]
	b["state"] = state
	b["flags"] = int(b["flags"]) | FLAG_EXEMPT | FLAG_LOCKED
	return true


# Any live prison on the level (`[0x8922e8]`, IS_PRISON_ON_LEVEL).
func prison_exists() -> bool:
	for id in items:
		if int(items[id]["subtype"]) == PRISON and int(items[id]["state"]) != STATE_GONE:
			return true
	return false


# FUN_00407150 for the prisoner: the shaman is its one occupant, but stays
# drawn and walking inside (no inside flag).
func imprison(id: int, p: Dictionary) -> void:
	if not items.has(id):
		return
	var b: Dictionary = items[id]
	_touch_tower(b)
	b["lodgers"] = [p]
	b["occupants"] = 1


# FUN_0050d9a0, every 32nd turn of an Earthquake: each building (not the Vault)
# anchored in the 16x16 cell block cx-8..cx+7 (y outer, x inner) rolls
# `rand & 0x7f < 20`; a hit turns every occupant out and strikes the building
# like a tornado hit (effect 14 -> FUN_004980a0: 100 wood; a prison has none).
# `rand` is the game RNG. Returns the hit events (also queued for Main).
func quake_pulse(cx: int, cy: int, rand: Callable, owner: int) -> Array:
	var by_cell := {}
	for id in items:
		var b: Dictionary = items[id]
		if int(b["state"]) == STATE_GONE or int(b["subtype"]) == VAULT:
			continue
		var k := Vector2i(int(b["gx"]), int(b["gy"]))
		if not by_cell.has(k):
			by_cell[k] = []
		(by_cell[k] as Array).append(id)
	var out: Array = []
	for j in range(16):
		for i in range(16):
			var c := Vector2i(PopWorld.wrapc(cx - 8 + i), PopWorld.wrapc(cy - 8 + j))
			for id in by_cell.get(c, []):
				if (int(rand.call()) & 0x7f) >= 0x14:
					continue
				dismantle_eject(int(id))
				var hit := damage_building(int(id), TORNADO_HIT, owner)
				if hit.is_empty():
					continue
				hit["kind"] = "building_hit"
				hit["id"] = int(id)
				hit["source"] = "accum"
				hit["burst"] = bool(hit["destroyed"]) or int(hit["stage"]) != int(hit["old_stage"])
				hit["burst_stage"] = int(hit["old_stage"])
				hit["sound"] = -1
				pending_events.append(hit)
				out.append(hit)
	return out


# P3CONST_SW_BLDG_DAMAGE_DELAY (1200): what every hit sets the shell's +0x94 to.
func damage_delay() -> int:
	return _constants.geti("SW_BLDG_DAMAGE_DELAY", 1200) if _constants != null else 1200


# --- DISMANTLING (docs/engine/decodes/dismantle.md) --------------------------

# FUN_0040a0c0's flag half. The orders it rewrites belong to the caller (Main /
# PersonCommands), which owns the people.
func set_dismantle(id: int, on: bool) -> void:
	if items.has(id):
		items[id]["dismantling"] = on


# FUN_004a7860(shell, p, carry) as command 0xa sub 3 calls it, after
# FUN_00498140 made the shell: take min(hp, room), the stage may drop, the
# model is rebuilt ("stage" event). At hp < 1 the shell and the building are
# unlinked outright (no destroyed-building effects). Returns {taken, gone}.
func dismantle_take(id: int, room: int) -> Dictionary:
	if not items.has(id) or room <= 0:
		return {"taken": 0, "gone": false}
	var b: Dictionary = items[id]
	if int(b["state"]) == STATE_GONE:
		return {"taken": 0, "gone": true}
	attach_shell(id)                              # FUN_00498140 at 0x497db7
	var maxhp := max_hp(b)
	var hp := int(b.get("hp", maxhp))
	var n := mini(hp, room)
	hp -= n
	b["hp"] = hp
	_sync_shell(b)
	var gone := hp < 1
	if gone:
		b["state"] = STATE_GONE
		b["variant"] = VARIANT_WOOD
		b["dismantled"] = true
		b["flags"] = int(b["flags"]) | FLAG_DESTROYED
	else:
		b["damaged"] = true
		set_stage_of(b, hp_stage(hp, maxhp))
		_emit("stage", b, {"stage": int(b["stage"]), "hp": hp})
		pending_events.append(events.pop_back())
	return {"taken": n, "gone": gone}


# Sub 5's "eject every occupant" (and the toggle's): everyone inside walks out
# of the door, as an unstunned eject event does.
func dismantle_eject(id: int) -> Array:
	if not items.has(id) or int(items[id]["occupants"]) <= 0:
		return []
	var out := eject_all(id)
	if not out.is_empty():
		_emit("eject", items[id], {"stunned": false, "n": out.size(), "people": out})
		pending_events.append(events.pop_back())
	return out


func tornado_hit(id: int, owner: int) -> Dictionary:
	# The debris is the TORNADO's own (FUN_00407860 at 0x50f909, the old
	# stage, following the funnel) — thrown by Main on this event, the kill
	# included; FUN_0040b130's wood death throws nothing.
	var sp := site_plan(id)
	if not sp.is_empty():
		return _site_hit(id, sp, TORNADO_HIT, owner)
	return damage_building(id, TORNADO_HIT, owner)


# The plan that is a NEW construction site's shell (state 1, not a repair), or
# {}: FUN_004980a0's `shell = thing(b[+0x82])`, whose `+0x96` is the wood
# delivered so far.
func site_plan(id: int) -> Dictionary:
	if construction == null or not items.has(id):
		return {}
	var b: Dictionary = items[id]
	if int(b["state"]) != STATE_UNDER_CONSTRUCTION or bool(b.get("damaged", false)) \
			or (int(b["flags"]) & FLAG_DESTROYED) != 0:
		return {}
	var pid: int = construction.plan_of_building(id)
	if pid < 0:
		return {}
	var p = construction.get_plan(pid)
	if p == null or bool(p.get("repair", false)):
		return {}
	return p


# FUN_004980a0(b, 1) on a new site (tornado.md 3.6): FUN_004ba2c0(shell, -100)
# on the plan, FUN_004ba590 (the shell's 1200-turn delay: no hauling meanwhile),
# the attacker, and at 0 FUN_0040b130 - shell and building deleted.
func _site_hit(id: int, p: Dictionary, amount: int, owner: int) -> Dictionary:
	var b: Dictionary = items[id]
	var old := int(p.get("stage", 0))
	construction.add_wood(p, -amount)
	b["dmg_delay"] = damage_delay()               # FUN_004ba590: shell +0x94
	b["attacker"] = owner                         # FUN_00408d00: +0xaf
	var hp := int(p["wood"])
	var stage := int(p.get("stage", 0))
	var destroyed := hp <= 0
	if destroyed:
		_wood_death(b)
		construction.cancel(int(p["id"]))
	else:
		set_stage_of(b, stage)
	return {"old_stage": old, "stage": stage, "hp": hp, "max_hp": max_hp(b),
		"destroyed": destroyed, "burst": destroyed or stage != old,
		"model": String(b["model"]), "gx": int(b["gx"]), "gy": int(b["gy"]),
		"angle": int(b.get("angle", 0))}


# FUN_00409200(building, amount, owner) — the generic building damage the
# tornado (100), the Blast shockwave (BLAST_DAMAGE_BLDG 40) and the firewarrior
# call. The stage arithmetic and the shatter at zero are the tornado decode's.
# FUN_00409200(building, amount, owner) — what the Blast shockwave (and the
# other area damage that routes through it) actually does to a building, and it
# is NOT a hit-point subtraction: it ADDS `amount` to the damage accumulator
# `+0x9e` and records the attacker (`+0xaf`, unless owner is 0xff). Nothing is
# seen until `_damage_turn` (FUN_004092a0) finds the accumulator past the
# type's threshold — 2000 for every real building — and only THEN does the
# building lose one load (100) of wood. Blast adds 40 and the accumulator
# bleeds 1 every 4 turns, so in practice a Blast cannot knock a building down
# (2026-10-11: "you couldn't destroy them"). Ours subtracted 40 hp a
# hit and shattered on the stage change, which is what he saw.
# `+0x14 & 0x80` refuses it all (0x409214). Its writer is the building's entry
# into state 2 (0x403739: `typerec[+0x49] & 0x80`, i.e. STONE_FLAG in the
# dword at +0x48), so it is exactly the stone types 18 and 19 — the Vault of
# Knowledge and the prison take no accumulator damage from anything, as they
# take no tornado hit.
# Not built, by decode (combat.md §30): `[0x895da7] & 4` is the debug option
# "Blow Damage Off" (off in every game). The local player's "under attack"
# latch (0x409234..0x40928d, and its twin 0x40918c..0x4091e5): on a hit to
# one of the LOCAL player's buildings, once a turn (`[0x89ce60]`, cleared at
# the top of every turn, 0x4ec785), `[0x89c6e5]` = the building's packed
# cell and `player[+0x93d] |= 0x8000`. INFERRED INERT: no instruction reads
# `[0x89c6e5]` (its three xrefs are the three writers) and none of the
# `+0x93d` / `0x89db05` references in a linear sweep of .text tests 0x8000,
# so nothing on screen or in the sim follows from it.
func blast_hit(id: int, amount: int, owner: int) -> Dictionary:
	if not items.has(id):
		return {}
	var b: Dictionary = items[id]
	if types != null and (types.geti(int(b["subtype"]), "flags", 0) & STONE_FLAG) != 0:
		return {}
	b["dmg"] = mini(int(b.get("dmg", 0)) + amount, 0xffff)       # +0x9e, a word
	if owner != 0xff and owner >= 0:
		b["attacker"] = owner
	return {}


const DAMAGE_WOOD := 100              # FUN_004ba2c0(thing, -100) in FUN_004092a0


# --- People attacking a building (FUN_0051a2a0 sub-state 3) -------------------
#
# docs/engine/guard-tower.md §6 has the decode; these are the building's half.
#
# FUN_00407810(b, n) — "being hit": unless the building is burning (state 4),
# start it shaking (`+0x9c |= 2`, its pitch and roll `+0x6c/+0x6e` zeroed on
# the first hit, `+0x35 &= ~0x20`) and (re)arm the shake for `n` turns
# (`+0xa7`, 0x10 if n <= 0). Every attacker in sub-states 0x25 and 0x2e calls
# it with 6 each turn, so the building shakes until six turns after the last
# blow. The wobble itself is `_shake_turn`.
const SHAKE_TURNS := 6                 # `push 6` at 0x51b2ff (0x25) / 0x51b3e7 (0x2e)
const SHAKE_DEFAULT := 0x10            # 0x40784d
const SHAKE_AMP := 2                   # 0x40340a: an add of 2 over a mask of 0xfffc


# THE BLAST'S MARK — the shockwave think FUN_0050b740 writes it on every
# building it reaches, on EVERY turn of its life and whoever owns the
# building: the thing anchored on a walked cell (0x50baec) and the footprint
# under it (0x50bb59) alike — `if (+0x65 == 0) { +0x65 = 1; +0x61 = the
# blast's cell }`, the cell packed as `(x >> 8) & 0xfe | ((y >> 8) & 0xfe) << 8`
# (0x50b78b). Nothing in the SIM reads it: the building DRAWERS
# (FUN_004708d0 at 0x471093, the staged FUN_00471c40 at 0x472412) see it
# non-zero and call FUN_004762b0, which bends the model's vertices away from
# that cell and counts +0x65 on per DRAWN frame — 2, 3, 4 bent, then 0. So
# the mark re-arms only once the draw has run it out, and a building off
# screen keeps its 1 until it is next drawn. render/BuildingWobble.gd has the
# arithmetic; Main runs the counter on the decoded 40-frame draw clock.
# Scenery whose row has `+0x12 & 4` (the trees) is marked the same way, but
# no scenery drawer reads +0x65 — it bends nothing, so it is not kept.
func mark_bend(id: int, cell: Vector2i) -> void:
	if not items.has(id):
		return
	var b: Dictionary = items[id]
	if int(b.get("bend", 0)) != 0:
		return
	b["bend"] = 1
	b["bend_cell"] = Vector2i(PopWorld.wrapc(cell.x), PopWorld.wrapc(cell.y))


func shake(id: int, turns := SHAKE_TURNS) -> void:
	if not items.has(id):
		return
	var b: Dictionary = items[id]
	if int(b["state"]) == STATE_BURNING:
		return
	if not bool(b.get("shaking", false)):
		b["shaking"] = true
		b["pitch"] = 0
		b["roll"] = 0
	b["shake"] = turns if turns > 0 else SHAKE_DEFAULT


# FUN_00408ed0, the attacked bit's upkeep (sim/BuildingLatch.gd): one turn in
# four while `attacked`, clear it when nobody on the footprint qualifies as an
# enemy. `latch_persons(b) -> Array` hands in the people on its cells (Main:
# People.at_cell); with no hook the scan cannot see anyone and the bit is left
# alone (the old behaviour: it never cleared).
var latch_persons: Callable = Callable()
var latch_allied: Callable = Callable()      # (owner_a, owner_b) -> bool
var latch_mode2: Callable = Callable()       # () -> bool, `[0x89d17c] & 2`
var sound_rand: Callable = Callable()        # () -> int, the visual/sound LCG [0x89bc72]


func _attacked_latch_turn(b: Dictionary) -> void:
	if not bool(b.get("attacked", false)) or (int(b["age"]) & BuildingLatch.ATTACKED_MASK) != 0:
		return
	# 0x408efa..0x408f39, BEFORE the scan: a building that is also SHAKING
	# (`+0x9c & 2`, FUN_00407810 — the attackers' pull and hammering) creaks,
	# `FUN_0048a050(b, 0x34, 0)` (WOOD_STRESS, Wstress1-3), on one roll in four
	# of the SOUND/visual stream 0x89bc72 (a test of al against 3). The roll is taken
	# only when shaking. Not wired until 2026-10-22: the attack hammered in
	# silence but for the attackers' own chop.
	if bool(b.get("shaking", false)) and sound_rand.is_valid() \
			and (int(sound_rand.call()) & 3) == 0:
		events.append({"kind": "stress_sound", "id": b["id"], "gx": b["gx"],
			"gy": b["gy"], "owner": b["owner"], "sound": SND_WOOD_STRESS})
	if not latch_persons.is_valid():
		return
	var m2: bool = latch_mode2.is_valid() and bool(latch_mode2.call())
	if not BuildingLatch.enemy_near(b, latch_persons.call(b), m2, latch_allied):
		b["attacked"] = false


# FUN_0040bae0 — `+0x9c |= 0x10`, "under attack". Its reader is the enemy
# scan's allied-building arm (FUN_0051eab0 answers 3 for an OWN building
# carrying it, so its defenders come); the bit is kept on the record.
func mark_attacked(id: int) -> void:
	if items.has(id):
		items[id]["attacked"] = true


# FUN_00409140(b, attacker) — ONE TURN OF HAMMERING. Into the damage
# accumulator `+0x9e` (a word, wrapped) goes the attacker's
# `person_type[+0x12] >> 2` (0x40915e): brave 7, warrior 12, preacher and spy
# 7, firewarrior 16, shaman 10. `+0xaf` records the attacker's tribe. Refused
# for a stone building (`+0x14 & 0x80`, the Vault and the prison — the same
# test blast_hit makes) and under the global `[0x895da7] & 4` (not modelled).
# Nothing happens to the building until _damage_turn finds the accumulator
# past the type's threshold (2000): one load of wood per threshold.
# Not built, by decode (combat.md §30): the local player's per-turn "battle
# here" latch (0x40918c..0x4091e5) has no reader found yet.
func strike(id: int, person: Dictionary) -> int:
	if not items.has(id):
		return 0
	var b: Dictionary = items[id]
	if types != null and (types.geti(int(b["subtype"]), "flags", 0) & STONE_FLAG) != 0:
		return 0
	var add: int = (types.person_building_damage(int(person.get("subtype", 0))) >> 2) \
		if types != null else 0
	b["dmg"] = (int(b.get("dmg", 0)) + add) & 0xffff
	var o := int(person.get("owner", -1))
	if o >= 0 and o != 0xff:
		b["attacker"] = o
	return add


# FUN_00407490(b, 0) as the building attack calls it (0x51b33a): the FIRST used
# slot is emptied and its person handed back; `+0x9c &= ~4` spends the
# building's eject-ready bit. A slot this sim never recorded comes back null.
func pull_first(id: int) -> Variant:
	if not items.has(id):
		return null
	var b: Dictionary = items[id]
	if int(b["occupants"]) <= 0:
		return null
	_touch_tower(b)
	var lodgers: Array = b["lodgers"]
	var q = null
	if not lodgers.is_empty():
		q = lodgers[0]
		lodgers.remove_at(0)
	b["occupants"] = maxi(0, int(b["occupants"]) - 1)
	b["eject_ready"] = false
	_mark_inside(q, false)
	return q


# The building think's prologue, every turn and every state (FUN_00403280):
#
#   0x4032d3  if ((+0x2e & 0x1f) == 0) +0x9c |= 4      ; one eject in 32 turns
#   0x4033c2  if (+0x9c & 2) {
#                 if (--+0xa7 <= 0) { +0x9c &= ~2; +0x35 |= 0x20; +0x6c = +0x6e = 0 }
#                 else { +0x6e = (+0x2e & 2) ? 2 : -2
#                        +0x6c = ((+0x2e + 1) & 2) ? 2 : -2 }      ; 2 of 2048 a turn
#             }
#
# The `& 4` bit is what an attacker at the door waits for before he can pull
# an occupant out (0x51b32a), so a building gives up at most one person a
# 32-turn cycle however many hammer at it. Its only other clearer is
# FUN_00407490 itself (0x40751c).
const EJECT_READY_MASK := 0x1f


func _prologue_turn(b: Dictionary) -> void:
	var age := int(b["age"])
	if (age & EJECT_READY_MASK) == 0:
		b["eject_ready"] = true
	if bool(b.get("shaking", false)):
		b["shake"] = int(b.get("shake", 0)) - 1
		if int(b["shake"]) <= 0:
			b["shaking"] = false
			b["pitch"] = 0
			b["roll"] = 0
		else:
			b["roll"] = SHAKE_AMP if (age & 2) != 0 else -SHAKE_AMP          # +0x6e
			b["pitch"] = SHAKE_AMP if ((age + 1) & 2) != 0 else -SHAKE_AMP   # +0x6c


# FUN_004a9030(S, 1) — the RUMBLE of a scenery thing rising or sinking
# (scenery states 11/12, FUN_004a8950 at 0x4a89ae, once every 32 of its turns;
# a spent stone head sinking is the case that matters). For each of the nine
# cells round it, a cell that is part of a building (`cell[+1] & 2`, the thing
# in `cell[+8] & 0x3ff`) puts a QUARTER of that type's damage threshold
# (typerec[+0x2e] `sar 2`, 0x4a92a7) into the accumulator through
# FUN_00409200 with no attacker (0xffffffff). Per CELL, so a building covering
# three of the nine takes it three times. A threshold of 2000 makes it 500 a
# rumble: one wood load lost every fourth, less the bleed.
#
# MODE 0 (`param_2 == 0`) runs on a rising head's last turn (FUN_004a8950,
# 0x4a89ef) and on a head created at level load (0x4a5ff9): the building hit
# skips the `/4` (a jump to 0x4a92b3 when equal, at 0x4a92a8), so each building cell takes the
# FULL threshold; a cell+8 thing on a cell WITHOUT the building bit goes to
# FUN_004ba410 (the plan's delete); and the cell's burnable scenery is lit
# (SceneryFire.rumble_fields). Mode 1 does neither of the last two
# (a jump to 0x4a9367 when not equal). Main applies the plan and scenery halves
# (`_head_rumble0`); this function is the building half of both modes.
# The nine cells in the ENGINE's order (half-cell bytes (x-2, y+2), then +2 x
# twice, -2 y twice, -2 x twice, +2 y, +2 x: 0x4a905d..0x4a90eb) — oracle
# `head_rumble`. Returns the building ids hit, one per hit cell.
const RUMBLE_ORDER := [Vector2i(-1, 1), Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, 0),
	Vector2i(1, -1), Vector2i(0, -1), Vector2i(-1, -1), Vector2i(-1, 0), Vector2i(0, 0)]


# typerec[+0x2e], quartered (signed: `cdq ; and edx, 3 ; add ; sar 2`) in mode 1.
static func rumble_damage(threshold: int, mode: int) -> int:
	return threshold if mode == 0 else threshold / 4


# What the rumble does with a cell's cell+8 thing (0x4a926a..0x4a92cc):
# "damage" (building bit set), "delete" (no building bit, mode 0 — the plan
# delete), or "" (no live thing, or mode 1 on a non-building cell).
static func rumble_cell_action(mode: int, building_bit: bool, live_thing: bool) -> String:
	if not live_thing:
		return ""
	if building_bit:
		return "damage"
	return "delete" if mode == 0 else ""


func rumble(cx: int, cy: int, mode := 1) -> Array:
	var hit: Array = []
	for off in RUMBLE_ORDER:
		var c := Vector2i(PopWorld.wrapc(cx + off.x), PopWorld.wrapc(cy + off.y))
		for id in items:
			if not (items[id]["cells"] as Array).has(c):
				continue
			var thr: int = types.damage_threshold(int(items[id]["subtype"])) \
				if types != null else 0
			if thr > 0:
				blast_hit(int(id), rumble_damage(thr, mode), -1)
				hit.append(int(id))
	return hit


# FUN_004092a0, every building turn (called at 0x40347d), with the pool fill
# that precedes it (0x403432):
#
#     if (+0x9c & 0x40) +0x9e += (rand & 0x7f) + 0x18        ; THE TRIBE IS GONE
#     if (+0x14 & 0x80) return                               ; stone (0x4092ab)
#     if ((+0x2e & 3) == 0 && +0x9e) +0x9e--                  ; the bleed
#     if (+0x9e < typerec[+0x2e]) return                     ; 2000
#     old = +0x78 ; FUN_00498140 (the shell; state 2 -> state 1, 0x4982c7)
#     changed = FUN_004ba2c0(shell, -100)                    ; one load of wood
#     if (changed) {
#         if (old >= 3) eject every occupant                 ; 0x40936f
#         FUN_0040b320: a smoke column at a fire point       ; 0x409392
#         FUN_00407860(b, 0, 1, old, 0, 1, -1, -1, 0)        ; debris, OLD stage
#     }
#     +0x9e -= typerec[+0x2e]                                ; 0x409489
#     if (shell hp <= 0) { FUN_0040b230 (the scorch) ; destroy }   0x4094a7
#     if (+0x78 > 0) sound 0x34, WOOD_STRESS                 ; 0x4094e4
#
# The fill is the only reader of `+0x9c & 0x40`; FUN_0041b8b0 (collapse_tribe)
# and the pad leveller (effect 0x53, 0x515c33) are its writers.
const COLLAPSE_FILL_MASK := 0x7f      # `and ax, 0x7f` at 0x40346d
const COLLAPSE_FILL_BASE := 0x18      # a 16-bit add of 0x18 at 0x403471
const EJECT_STAGE := 3                # a signed compare with 3, less skips, at 0x40936f
const SND_WOOD_STRESS := 0x34         # 0x4094e1: SND_EVENT_WOOD_STRESS


# 0x403432..0x40347c, the building think's inline fill (held to the exe by
# the `tribe_collapse` oracle fixture's `fill` cases).
func _collapse_fill(b: Dictionary) -> void:
	if bool(b.get("collapsing", false)):
		b["dmg"] = (int(b.get("dmg", 0)) + (rand() & COLLAPSE_FILL_MASK)
			+ COLLAPSE_FILL_BASE) & 0xffff


var wood_load_lost: Callable = Callable()   # (b): FUN_004092a0's damage credit, set by Main


func _damage_turn(b: Dictionary) -> void:
	_collapse_fill(b)
	if types != null and (types.geti(int(b["subtype"]), "flags", 0) & STONE_FLAG) != 0:
		return
	var d := int(b.get("dmg", 0))
	if d <= 0:
		return
	if (int(b["age"]) & 3) == 0:
		d -= 1
	var thr: int = types.damage_threshold(int(b["subtype"])) if types != null else 0
	if thr <= 0 or d < thr:
		b["dmg"] = d
		return
	b["dmg"] = d - thr
	# 0x409300..0x4094b4: FUN_00498140 (a new site's shell IS its plan, so it
	# makes nothing), FUN_004ba2c0(shell, -100), FUN_004ba590, and at 0 wood
	# FUN_0040b230 + the shell's delete — on a new site that is the plan's wood,
	# the same arithmetic as the tornado's `_site_hit`.
	var sp := site_plan(int(b["id"]))
	var hit := _site_hit(int(b["id"]), sp, DAMAGE_WOOD, int(b.get("attacker", -1))) \
		if not sp.is_empty() \
		else damage_building(int(b["id"]), DAMAGE_WOOD, int(b.get("attacker", -1)))
	if hit.is_empty():
		return
	hit["kind"] = "building_hit"
	hit["id"] = int(b["id"])
	hit["source"] = "accum"
	# 0x40942c..0x40947c: each load of wood lost credits a computer player's
	# attacker (GameAISim.credit_building_load, WP06-23).
	if wood_load_lost.is_valid():
		wood_load_lost.call(b)
	var changed := bool(hit["destroyed"]) or int(hit["stage"]) != int(hit["old_stage"])
	hit["burst"] = changed
	# FUN_004092a0 bursts at the OLD stage for any change, the death included.
	hit["burst_stage"] = int(hit["old_stage"])
	hit["sound"] = SND_WOOD_STRESS \
		if (int(hit["stage"]) > 0 and not bool(hit["destroyed"])) else -1
	if changed and int(hit["old_stage"]) >= EJECT_STAGE and int(b["occupants"]) > 0:
		_emit("eject", b, {"stunned": false, "n": b["occupants"],
			"people": eject_all(int(b["id"]))})
	events.append(hit)


# The Atlantis think `FUN_00478ee0` re-creating a stored building (0x479256):
# `FUN_004ba2c0(shell, -typerec[+0x1c])` — it comes back DAMAGED by 100/200/300
# by size (construction.md section 10). Only the stage/hit points move: no
# attacker, no damage delay (this is not a hit, FUN_004ba590 is not called).
func atlantis_damage(id: int) -> int:
	if not items.has(id) or types == null:
		return 0
	var b: Dictionary = items[id]
	var amount: int = types.geti(int(b["subtype"]), "damage_amount", 0)
	if amount <= 0:
		return 0
	attach_shell(id)                              # FUN_00498140 at 0x479206
	var maxhp := max_hp(b)
	var hp := int(b.get("hp", maxhp)) - amount
	b["hp"] = hp
	b["damaged"] = true
	set_stage_of(b, hp_stage(hp, maxhp))
	_sync_shell(b)
	return amount


# --- THE SHELL AND THE REPAIR (docs/engine/decodes/building_repair.md) -------
#
# FUN_00498140 @0x498140(b), "give this building a shell", the first call of
# every path that costs a building wood (the accumulator 0x409300, the burn
# 0x408b89, the tornado 0x4980ab, Atlantis 0x479206, the dismantler 0x497db7,
# and the state-1 enter itself 0x403180):
#
#     if (b[+0x82] is not a live thing) {
#         s = FUN_004ed8a0(9, 1, owner, &origin)          ; a PLAN thing
#         b[+0x82] = s ; s[+0x92] = b
#         s[+0x96] = typerec[+0x1a]                       ; FULL: the hit comes after
#         if (!(s[+0x0e] & 0x10)) s[+0x2c] = 2            ; straight to the build phase
#     }
#     if (b[+0x82] && b[+0x2c] == 2 && !(b[+0x0e] & 0x10))
#         b[+0x2c] = 1 ; enter                            ; 0x4982c7: UNDER CONSTRUCTION
#
# Ours keeps the hit points on the building record (`hp`), so the new shell's
# `+0x96 = typerec[+0x1a]` is the record's hp — which IS the maximum whenever
# no shell exists, because every path that lowers it comes through here and
# only a finished repair removes the shell. Held to the exe by the
# `shell_attach` oracle fixture. Returns true if a shell was made.
func attach_shell(id: int) -> bool:
	if not items.has(id):
		return false
	var b: Dictionary = items[id]
	var made := false
	var has_shell := true
	if construction != null and construction.plan_of_building(id) < 0:
		has_shell = construction.repair_plan(b, self) >= 0
		made = has_shell
	if has_shell and int(b["state"]) == STATE_NORMAL \
			and (int(b["flags"]) & FLAG_LOCKED) == 0:
		b["state"] = STATE_UNDER_CONSTRUCTION
		b["damaged"] = true
	return made


# The shell's +0x96 is the building's hp: mirror it into the repair plan.
func _sync_shell(b: Dictionary) -> void:
	if construction == null:
		return
	var pid: int = construction.plan_of_building(int(b["id"]))
	if pid < 0:
		return
	var p = construction.get_plan(pid)
	if p != null and bool(p.get("repair", false)):
		p["wood"] = int(b.get("hp", max_hp(b)))
		p["stage"] = int(b.get("stage", 4))


# FUN_004ba2c0 @0x4ba2c0(shell, delta) on a standing building — the repair's
# delivery (a crew's load through FUN_004a7860, 0x4a7990):
#
#     s[+0x96] += delta
#     if (typerec[+0x1a] > s[+0x96]) b[+0x78] = 0 or clamp((4hp-1)/(max-1), 0, 3)
#     else { b[+0x78] = 4 ; if (!(b[+0x0e] & 0x10)) { b[+0x2c] = 2 ; enter } }  0x4ba39a
#     if (delta > 0) { s[+0xa0] = 0xff ; b[+0xaf] = 0xff }                      0x4ba3f4
#
# Held to the exe by the `shell_repair` oracle fixture. Returns
# {hp, stage, complete}; {} for delta 0 (a compare with 0 jumping when equal, at 0x4ba2d6).
func shell_wood(id: int, delta: int) -> Dictionary:
	if not items.has(id) or delta == 0:
		return {}
	var b: Dictionary = items[id]
	var maxhp := max_hp(b)
	var hp := int(b.get("hp", maxhp)) + delta
	b["hp"] = hp
	var complete := false
	if maxhp > hp:
		set_stage_of(b, hp_stage(hp, maxhp))
	else:
		set_stage_of(b, 4)
		if (int(b["flags"]) & FLAG_LOCKED) == 0:
			_enter_operating(b)
			complete = true
	if delta > 0:
		b["attacker"] = -1                         # b[+0xaf] = 0xff
	return {"hp": hp, "stage": int(b["stage"]), "complete": complete}


# FUN_004049d0, the OPERATING enter, as a repaired building takes it: stage 4,
# usable again (+0x9c |= 8, 0x4049fc), the draw kind back to the type's own
# (0x404a0d), FUN_0040afd0's smoke cut (0x404bdb), the restamp (0x404be6),
# `+0xa0 = 0` (0x404bf5, the upgrade accumulator) and, for a breeding type
# (typerec[+0x48] & 0x400), the pre-charge `+0xa4 = interval - 0x36`
# (0x404c15) — the same enter a newly finished building gets. The boat-house
# pad check (types 13/14 only, 0x404b19..0x404b2e) re-runs from turn()'s
# op_seen test.
func _enter_operating(b: Dictionary) -> void:
	b["state"] = STATE_NORMAL
	b["damaged"] = false
	b["upgrade"] = 0
	b["op_seen"] = false
	cut_footprint_smoke(b["cells"])
	if light != null:
		light.stamp_building(b, 1)                 # 0x404be6
	if types != null and types.breeds(int(b["subtype"])):
		b["sprog"] = maxi(0, sprog_interval(b, pop_of(int(b["owner"]))) - SPROG_PRECHARGE)


func damage_building(id: int, amount: int, owner: int) -> Dictionary:
	if not items.has(id):
		return {}
	var b: Dictionary = items[id]
	if int(b["state"]) == STATE_GONE:
		return {}
	var maxhp := max_hp(b)
	# FUN_00498140, which every hit calls first: the shell (a plan) is found or
	# made, and a building that was operating (state 2) enters STATE 1
	# (0x4982c7) — under construction: drawn by its stage (kind 10, 0x4030ec),
	# no think (no breeding, training or upgrade), no entry (+0x9c & 8 cleared
	# by every enter, 0x4030ce, set only by the state-2 enter 0x4049fc).
	attach_shell(id)
	var hp := int(b.get("hp", maxhp))
	var old := hp_stage(hp, maxhp)
	hp -= amount
	b["hp"] = hp
	b["dmg_delay"] = damage_delay()               # FUN_004ba590: shell +0x94
	b["attacker"] = owner                         # FUN_00408d00: +0xaf
	var stage := hp_stage(hp, maxhp)
	var destroyed := hp <= 0
	if not destroyed:
		b["damaged"] = true
		set_stage_of(b, stage)
	else:
		_wood_death(b)
	_sync_shell(b)
	return {"old_stage": old, "stage": stage, "hp": hp, "max_hp": maxhp,
		"destroyed": destroyed, "burst": destroyed or stage != old,
		"model": String(b["model"]), "gx": int(b["gx"]), "gy": int(b["gy"]),
		"angle": int(b.get("angle", 0))}


# --- A building whose WOOD runs out: FUN_0040b230, then destroy --------------
#
# Three paths end a building by its hit points, and all three go through
# FUN_0040b230(shell) before destroying it: the burn's teardown (0x408c47),
# the damage accumulator (0x4094a7) and the tornado's FUN_0040b130 (0x40b13a).
# The state-3 shatter and the drown do NOT — they are terrain verdicts, not
# hit points. FUN_0040b230:
#
#     if (yours and type != 0x13) hint 0x4000 (lang00 595)
#     FUN_004b9e20(shape, corner, list)      ; every footprint cell (mask & 2)
#     for each:  cell[+0x0A] = 0x7f ; cell[0] |= 0x4000000    ; THE SCORCH
#     FUN_0040b320: a smoke column (effect 7/0x4c) at a random fire point
#     FUN_004509d0(1, corner, shape, 0)      ; a damaged-map-element slot
#
# `cell+0x0A` is cliff0's row operand and 0x4000000 is the flag that hands it
# to the fire system, so 0x7f is cliff0 row 31 — the darkest terrain row,
# directly under the fire half. The DME slot is what eventually heals it:
# P3CONST_DME_RESTORE_TIME (6000) turns later it cools 2 per 16 turns to 0x5c
# and hands the cell back (World.decay_turn). The playtester's "large dark scorch ...
# which stays" is this. The smoke column is `_drop_smoke` below (its class-17
# draw: building-destruction-visuals.md 4.1, and the tint-7 blend in both builds:
# docs/engine/decodes/render_ui_r1.md 1); the hint is Main's.
const SCORCH_BYTE := 0x7f             # a byte store of cl (= 0x7f) to +0xa at 0x40b298


func _wood_death(b: Dictionary) -> void:
	if int(b["state"]) == STATE_GONE:
		return
	b["state"] = STATE_GONE
	b["variant"] = VARIANT_WOOD
	b["flags"] = int(b["flags"]) | FLAG_DESTROYED
	b["scorch_pending"] = true
	if world_ref != null:
		_scorch_footprint(b)


func _scorch_footprint(b: Dictionary) -> void:
	b["scorch_pending"] = false
	if world_ref == null:
		return
	var cells: Array = b["cells"]
	for c in cells:
		world_ref.set_burn(int(c.x), int(c.y), SCORCH_BYTE)
	if world_ref.has_method("scorch_cells"):
		world_ref.scorch_cells(cells)
	_drop_smoke(b)


# --- THE FOOTPRINT'S SMOKE COLUMN (effect 7/0x4c) -----------------------------
#
# FUN_0040b320 drops one at a fire point of a destroyed building's footprint,
# life (rand & 0xff) + DME_RESTORE_TIME; FUN_0040afd0 (the building create's
# common init 0x4036c6, the OPERATING enter 0x404bdb, and the shell's repair
# delay running out at 1 -> 0, 0x4b8e29) sets every column on a footprint to 16
# turns of life — "repairs start 1200 turns after the last hit, and the smoke
# dies out within 16" (construction.md 3.12). Data only here; the draw (anim 48,
# class 17) is render/SmokeColumnView.gd — DECODED, building-destruction-visuals.md
# 4.1 and, for how tint 7 blends in popTB vs D3D, docs/engine/decodes/
# render_ui_r1.md 1. OURS: the fire point and the 8-bit
# roll come from the building's creation order (`born`) and age, not the game
# RNG, so a destruction does not move any pinned random stream. (Not its `id`:
# that is a node instance id, which differs from one process to the next, so a
# loaded game would roll differently from the one that was saved.)
const SMOKE_CUT_LIFE := 16
const SMOKE_RESTORE_TIME := 6000          # P3CONST_DME_RESTORE_TIME
var smoke_columns: Array = []             # {cell: Vector2i, life: int}


func _drop_smoke(b: Dictionary) -> void:
	var cells: Array = b.get("cells", [])
	if cells.is_empty():
		return
	var h: int = (int(b.get("born", 0)) * 31 + int(b.get("age", 0))) & 0xffff
	var restore: int = _constants.runtime("DME_RESTORE_TIME", SMOKE_RESTORE_TIME) 		if _constants != null else SMOKE_RESTORE_TIME
	smoke_columns.append({"cell": cells[h % cells.size()], "life": (h & 0xff) + restore,
		"scale": SmokeColumn.SCALE_START})


# FUN_0040afd0: every live column on these cells burns out within 16 turns.
func cut_footprint_smoke(cells: Array) -> int:
	var n := 0
	for col in smoke_columns:
		if int(col["life"]) > 0 and cells.has(col["cell"]):
			col["life"] = SMOKE_CUT_LIFE
			n += 1
	return n


func _smoke_turn() -> void:
	for i in range(smoke_columns.size() - 1, -1, -1):
		var col: Dictionary = smoke_columns[i]
		# FUN_0050be00's scale rule, from the life the turn starts with
		# (sim/SmokeColumn.gd, held to the smoke_column_scale oracle): grow
		# 16 a turn to 1:1, then `life * 16` over the last 16 turns.
		col["scale"] = SmokeColumn.next_scale(int(col["life"]),
			int(col.get("scale", SmokeColumn.SCALE_START)))
		col["life"] = int(col["life"]) - 1
		if int(col["life"]) <= 0:
			smoke_columns.remove_at(i)


# FUN_005119d0, the 7/0x4c create, from a fire thing's end mark (FUN_004a7170 at
# cx == 4, `+0x90 & 0x10`): a column at the flame's grid point (fx, fy) — cell
# units, the drawing's convention — with life `(rand & 0x3f) + 0x60`, one draw
# on the game stream (`rand`, People's in play).
func add_end_mark(fx: float, fy: float) -> Dictionary:
	var col := {"cell": Vector2i(int(floor(fx + 0.5)), int(floor(fy + 0.5))),
		"fx": fx, "fy": fy, "life": SmokeColumn.create_life(rand()),
		"scale": SmokeColumn.SCALE_START}
	smoke_columns.append(col)
	return col


# --- THE TRIBE IS GONE: FUN_0041b8b0's building arm (0x41b99c) ---------------
#
# When the win/lose evaluator eliminates a tribe (FUN_00418e30 -> FUN_0041b8b0,
# docs/formats/victory-and-endgame.md A.1), every BUILDING it owns gets
#
#     +0x9c |= 0x40
#     +0x9e  = typerec[+0x2e] - 0x10 * (thing[+0x24] & 0xf)      ; 2000 - 0..240
#
# — the damage pool primed just under the threshold, staggered by the thing's
# pool index so the base does not fall in one beat. The fill then pours 24..151
# a turn into it, so the first load of wood goes within a few turns and each
# later one every ~23: a 300-wood hut lives ~50 turns, an 800-wood warrior hut
# ~165, and each loss redraws it a stage lower (panels gone, then the timber
# frame) before the last leaves the scorch. The retail 1.02 frames 11-14.
func collapse_tribe(owner: int) -> int:
	var n := 0
	for id in items:
		var b: Dictionary = items[id]
		if int(b.get("owner", -1)) != owner or int(b["state"]) == STATE_GONE:
			continue
		var thr: int = types.damage_threshold(int(b["subtype"])) if types != null else 0
		b["collapsing"] = true
		var idx := int(b.get("pool", -1))
		if idx < 0:
			idx = int(b.get("tno", 0))
		b["dmg"] = (thr - 0x10 * (idx & 0xf)) & 0xffff
		n += 1
	return n


# Every building whose footprint touches the square block, for the Volcano's
# eruption sweep and for anything else that needs the set rather than the flag.
func ids_in_block(cx: int, cy: int, radius: int) -> Array:
	var out: Array = []
	for id in items:
		if _touches_block(items[id], cx, cy, radius):
			out.append(id)
	return out


# --- state 3, FUN_00406f40: two turns, occupants ejected on the first --------

func _tick_collapse(b: Dictionary) -> bool:
	b["collapse"] = int(b["collapse"]) - 1
	if int(b["collapse"]) == 1 and int(b["occupants"]) > 0:
		_emit("eject", b, {"stunned": false, "n": b["occupants"],
			"people": eject_all(int(b["id"]))})
	if int(b["collapse"]) > 0:
		return false
	_emit("destroyed", b, {"burned": false, "owner_loss": false})
	return true


# --- state 4, FUN_00408ab0: 127 -> 79, i.e. 48 turns ------------------------

# FUN_00408cb0(B, tribe) - SET A BUILDING BURNING (decoded 2026-10-20, docs/formats/
# ai-computer-player.md "set burning"): skipped when the subtype is FIRE-PROOF
# (`[0x5a7272 + 76*subtype] & 1`, a compiled-image bit no binding row targets;
# no subtype 1..17 carries it, the Vault and the prison do) or the
# building is already in state 4; unless it is LOCKED (`+0xc & 0x100000`) it
# then enters state 4 (leave-state hook, `+0x2c = 4`, enter-state hook =
# _enter_burning); and unless the tribe is 0xff the ATTACKER (`+0xaf`) is set to
# `tribe` - even for a LOCKED building, which does not burn. Returns whether it
# began to burn. Callers: the die-bit consumer above (the Firestorm, the
# Blast, a spy would too) and the spy's sabotage (sim/PersonCommands.gd).
# The bit is read from the table (`flags` is the dword at +0x48, so +0x4a & 1
# is 0x10000): the Vault's `+0x4a` is 0x07, the prison's 0x1f.
const FIRE_PROOF_FLAG := 0x10000
const FIRE_PROOF_SUBTYPES: Array = []       # kept for old callers; see is_fire_proof


func is_fire_proof(subtype: int) -> bool:
	if subtype in FIRE_PROOF_SUBTYPES:
		return true
	return types != null and (types.geti(subtype, "flags", 0) & FIRE_PROOF_FLAG) != 0


# `typerec[+0x49] & 0x80` - the Vault (18) and the prison (19).
func is_stone_type(subtype: int) -> bool:
	return types != null and (types.geti(subtype, "flags", 0) & STONE_TYPE_FLAG) != 0

# `deferred`: called BETWEEN turns (a spy), so the burn_begin event waits in
# `pending_events` for the next turn() instead of being cleared with the last
# turn's list - without it the flames never reach the renderer.
func set_burning(b: Dictionary, tribe := -1, deferred := false) -> bool:
	if is_fire_proof(int(b["subtype"])) or int(b["state"]) == STATE_BURNING:
		return false
	var began := false
	if not (int(b["flags"]) & FLAG_LOCKED):
		_enter_burning(b)
		began = true
		if deferred and not events.is_empty():
			pending_events.append(events.pop_back())
	if tribe >= 0:
		b["attacker"] = tribe
	return began


func _enter_burning(b: Dictionary) -> void:
	b["state"] = STATE_BURNING
	b["burn"] = BURN_START
	_emit("burn_begin", b)


# FUN_00408ab0, the burn, as decoded (fire agent, 2026-10-12; first sketched
# in docs/formats/building-destruction-visuals.md):
#
#   0x77 (8 turns in)   every occupant out, STUNNED (0x408b11)
#   0x4f (48 turns in)  ONE hit: FUN_004ba2c0(shell, -100) at 0x408bbd —
#                       a load of wood, the same 100 a tornado takes
#                       a 16-bit signed compare of shell+0x96 with 0, greater continues, at 0x408c38: torn
#                       down only if that emptied the shell
#   0    (127 turns)    the fire is out and the building drops to state 1
#                       (0x408c7d) — damaged, drawn by the construction
#                       drawer, no breeding, no entry.
#
# So a burn costs a building 100 hit points and nothing else: a 300-point
# hut survives its first strike at 200 and goes down to the third. Ours tore
# down unconditionally at 79 (2026-10-12: "it fully destroyed an enemy
# brave hut, not sure it's powerful enough"). That stand-in was waiting on
# `building[+0x9c] & 0x40`, the bit that pours damage into `+0x9e`; it is now
# traced, and it is NOT fire — its only writers are the pad leveller (effect
# 0x53, 0x515c33/0x515ccb) and the tribe collapse (0x41b99c).
# A building that survives is in state 1 with a repair plan
# (docs/engine/decodes/building_repair.md): crews bring the 100 back.
const BURN_WOOD := 100                # FUN_004ba2c0(shell, -100), 0x408bbd


func _tick_burn(b: Dictionary) -> bool:
	b["burn"] = int(b["burn"]) - 1
	var t := int(b["burn"])
	# BLDG_ONFIRE (83), flag 0x40: asked every turn while the counter is >= 80
	# (turns 1..47 of the burn, 0x408b65) and STOPPED by name on the turn it
	# reads 79 (0x408b80), the same turn the teardown below runs.
	if t >= BURN_SOUND_UNTIL:
		_emit("burn_snd", b)
	elif t == BURN_SOUND_UNTIL - 1:
		_emit("burn_snd_stop", b)
	if t == BURN_EJECT and int(b["occupants"]) > 0:
		# person[+0x2c] = 0x1a — STUNNED, not merely turfed out (0x408b39).
		# The RECORDS go out with the event. This used to zero the count and
		# leave `lodgers` alone, and nothing in Main handled "eject" at all,
		# so whoever was inside vanished from the map while staying on the
		# roster: a burned hut "killed all inside", and a tribe whose huts had
		# all gone down could never be eliminated (2026-10-12: "I killed
		# the enemy shaman and destroyed their base, no win triggered").
		_emit("eject", b, {"stunned": true, "n": b["occupants"],
			"people": eject_all(int(b["id"]))})
	if t == BURN_DESTROY:
		# 0x408b89: FUN_00498140 first (the shell; a burning building stays in
		# state 4 — the state-1 step needs state 2), then the -100 on it.
		attach_shell(int(b["id"]))
		var maxhp := max_hp(b)
		var hp := int(b.get("hp", maxhp)) - BURN_WOOD
		b["hp"] = hp
		b["dmg_delay"] = damage_delay()
		set_stage_of(b, hp_stage(hp, maxhp))
		_sync_shell(b)
		if hp <= 0:
			# FUN_0040b230 then destroy (0x408c47..0x408c6c): the scorch, and
			# NO debris — this path never calls FUN_00407860, so a burned
			# building is simply gone, flames left burning over the scorch.
			b["variant"] = VARIANT_SHATTERED
			b["flags"] = int(b["flags"]) | FLAG_DESTROYED
			_scorch_footprint(b)
			# 0x408c5c: FUN_0041b550(owner, 7, 1) — the owner's loss.
			_emit("destroyed", b, {"burned": true, "owner_loss": true})
			return true
	if t <= 0:
		# 0x408c8c: the fire is out and the building drops to STATE 1 — drawn
		# by the construction drawer at the stage its hit points give, and its
		# shell (made at the hit) is the repair plan. The enter's own
		# FUN_00498140 call (0x403180) finds that shell and changes nothing.
		b["state"] = STATE_UNDER_CONSTRUCTION
		attach_shell(int(b["id"]))
		b["damaged"] = true
		set_stage_of(b, hp_stage(int(b.get("hp", max_hp(b))), max_hp(b)))
		_emit("burn_end", b, {"hp": int(b.get("hp", max_hp(b))),
			"stage": int(b["stage"])})
	return false
