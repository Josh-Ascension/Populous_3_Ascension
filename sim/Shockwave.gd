extends RefCounted
#
# THE BLAST SHOCKWAVE — effect state 1, create FUN_0050b630, think
# FUN_0050b740. Decoded 2026-10-04 (Ghidra + the disassembly; the field map is
# docs/formats/building-destruction-visuals.md §1.4, which already had it from
# the building shatter).
#
# It DRAWS NOTHING; it is the damage. Blast's impact spawns effect 78, whose
# create is this one plus `+0x7d = 1` (0x50a470); the building shatter and the
# Angel of Death's death spawn effect 1 (the same, `+0x7d = 0`). Each turn for
# `life` turns it walks rings 0..r of the ring walker (FUN_0049a2f0(2, 0, 0,
# +0x70) at 0x50b76f — data/MWSEARCH.DAT, sim/Idle.gd `walk`; r = 2 -> 4 -> 5
# cells, `+0x70 += +0x76` capped at `+0x72`) and, for every thing found:
#
#   person   skipped: its own tribe's SHAMAN, an ANGEL, anyone in a vehicle
#            (+0x9f), anyone with +0x16 & 2, anyone SHIELDED (+0x14 & 0x8000);
#            a FRIEND (FUN_00416d70: same tribe, ally, or unowned) is skipped
#            unless `+0x7b` — and then only on the LAST turn and only the
#            first BLAST_FRIEND_AFFECT (5) of them, knocked but never hurt.
#            KNOCKED: an impulse away from the centre, `lateral*(R-d)/R`, and
#            `vz += up*(R-d)/R`, d the distance clamped to R = `+0x6c`.
#            HURT (not a friend): BLAST_DAMAGE_PERSON = 50 (compiled; no
#            constant.dat line binds it) through FUN_004da080, every turn the
#            sweep reaches him. With `+0x7d`, someone on the CENTRE cell also
#            gets `+0xa4 = 16 + (rng & 15)`.
#   building on the first turn only (`+0x7c == 0`), not a friend's:
#            BLAST_DAMAGE_BLDG = 40 through FUN_00409200 — see below for how
#            many times.
#
# Defaults (the `[0x89c668] & 4 == 0` branch, 0x50b66b): life 3, r 2, step 2,
# rmax 5, R 0x500, up 0x62, lateral 0x8c, +0x7b 1, +0x7d 0.
#
# A REPEATED CELL IS HIT TWICE (decoded 2026-10-12, and settled by running
# FUN_0050b740 itself — the `shockwave` oracle). The walker hands every ring's
# start cell back twice except the last ring's, so the centre (ring 0) and
# (0, +k) for k < r come round twice in one turn, and the think keeps no
# per-thing mark: a person there is hurt twice (2 x 50) and knocked twice (the
# impulse added twice), and a friend there spends two of the five
# BLAST_FRIEND_AFFECT visits. Per cell the order is the engine's:
#   1. the cell's thing list, NEWEST FIRST (People keeps arrival order, so it
#      is walked backwards): each person, then the building whose thing is
#      anchored here. A building carries no `+0x10 & 0x100`, so the think
#      never asks FUN_00416d70 about it and reads the friend flag LEFT BY THE
#      LAST PERSON it processed this turn (0 at the start) — an enemy
#      building just past one of the caster's own people is spared.
#   2. the cell's footprint building (`cell[+1] & 2`, `cell[+8] & 0x3ff`,
#      0x50bb3b), asked FUN_00416d70 properly — once per VISITED footprint
#      cell. A 3x3 hut on the centre of a fresh Blast takes 13 x 40 = 520 into
#      its accumulator, not 40.
# THE MARK (decoded 2026-10-15): every building the walk reaches, on every
# turn, gets `+0x65/+0x61` (Buildings.mark_bend) — the bend its drawer plays.
# (`+0xa4`'s reader, the centre-cell timer, is People._puff_turn.)
# `+0x14 |= 8` is write-only on a person (combat.md 23.1). The one knockable
# SCENERY is the Volcano rock (`+0x10 & 0x100`, set by its create at 0x4a6050;
# no tree or other scenery create sets it): knocked like a person and, being
# unowned, a friend for the building arm that follows (`knock_rock`).
# NOT MODELLED: the scenery `+0x65` mark (no scenery drawer reads it),
# `+0x16 & 2`, `[0x89c668] & 4`'s kill-outright damage, and a building that is
# not standing (under construction or collapsing — the thing exists in the
# engine; ours is left alone, as the tornado's is). Every person on the map is
# taken to carry the knockable bit.

const Person = preload("res://sim/Person.gd")
const Angel = preload("res://sim/Angel.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Idle = preload("res://sim/Idle.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const PopBuildings = preload("res://sim/Buildings.gd")

const BLAST_DAMAGE_PERSON := 50       # [0x5aa510], no constant.dat binding
const BLAST_DAMAGE_BLDG := 40         # [0x5aa50c]
const BLAST_FRIEND_AFFECT := 5        # [0x5aa5b8]
const FLAG3_UNTOUCHED := 0x20000      # +0x14 & 0x20000: the think skips him (oracle, shockwave_stun)
const STUN_PUFFS := 0x18              # +0xa4 written by the stun arm (0x50b8f3)

var people = null
var world = null
var buildings = null
var tornado = null                    # sim/Tornado.gd: the thrown-person flight
var vehicles = null                   # sim/Vehicles.gd: boats and airships (5.2, 5.7.2)
# The Volcano's rocks (Spells.rocks, sim/VolcanoRock.gd): the one KNOCKABLE
# scenery (its create, FUN_004a5ef0 case 0xd at 0x4a6050, sets `+0x10 |= 0x100`).
# The owner of the list (sim/Spells.gd), since that list is rebuilt each turn.
var rock_src = null
var rand: Callable = Callable()       # the sim LCG
var allied: Callable = Callable()     # (a, b) -> bool
var list: Array = []
var events: Array = []


# FUN_0050b630's defaults; `stun_centre` is effect 78's `+0x7d = 1`.
# `stun` is `+0x7a & 1` (Firestorm's meteor landing, 0x511967): every person
# the think knocks is also STUNNED (docs/engine/spells.md, "Firestorm — how it
# hurts people").
func spawn(x: int, y: int, owner: int, stun_centre := false, stun := false) -> Dictionary:
	var sw := {"order": ThingOrder.stamp(), "x": x & 0xffff, "y": y & 0xffff,
		"owner": owner, "life": 3,
		"r": 2, "step": 2, "rmax": 5, "R": 0x500, "up": 0x62, "lateral": 0x8c,
		"hit_friends": true, "stun_centre": stun_centre, "first": true, "stun": stun}
	list.append(sw)
	return sw


# MUCH_SIMPLER_BLAST (effect 56, create 0x50b630 then `+0x6c = 0x100`, state
# 0x2b, think FUN_0050b340): ONE turn, ONLY the things on its own cell - no ring
# walk, no building hits, no stun - radius R = 0x100 (half a cell), the same
# 0x8c push and 0x62 lift, friends hit (the cap of five), 50 damage to the rest.
# docs/formats/level-dat.md "MUCH_SIMPLER_BLAST". Levl2072's 3x3 trap.
func spawn_simple(x: int, y: int, owner: int) -> Dictionary:
	var sw := {"order": ThingOrder.stamp(), "x": x & 0xffff, "y": y & 0xffff,
		"owner": owner, "life": 1,
		"r": 0, "step": 0, "rmax": 0, "R": 0x100, "up": 0x62, "lateral": 0x8c,
		"hit_friends": true, "stun_centre": false, "first": true, "stun": false,
		"simple": true}
	list.append(sw)
	return sw


func is_busy() -> bool:
	return not list.is_empty()


func turn() -> Array:
	for sw in list.duplicate():
		_think(sw)
	return take_events()


# One shockwave's think, for Main's creation-ordered pass (turn_order.md §1).
func think_one(sw: Dictionary) -> void:
	if list.has(sw):
		_think(sw)


func take_events() -> Array:
	var out := events
	events = []
	return out


func _friend(p: Dictionary, owner: int) -> bool:            # FUN_00416d70
	return _friend_owner(int(p.get("owner", Person.OWNER_NONE)), owner)


# FUN_00416d70(thing, shockwave) answers allied(shockwave.owner, thing.owner):
# the ROW is the shockwave's tribe (docs/engine/decodes/alliances.md §1, the
# callers 0x50b3d2 / 0x50b83e / 0x50bb74 all pass the shockwave second).
func _friend_owner(o: int, owner: int) -> bool:
	if o < 0 or o == Person.OWNER_NONE or owner == Person.OWNER_NONE or o == owner:
		return true
	return allied.is_valid() and bool(allied.call(owner, o))


func _think(sw: Dictionary) -> void:
	var cx := (int(sw["x"]) >> 9) & 127
	var cy := (int(sw["y"]) >> 9) & 127
	var r := int(sw["r"])
	var owner := int(sw["owner"])
	var last: bool = int(sw["life"]) == 1
	var first := bool(sw["first"])
	var centre_cell := Vector2i(cx, cy)        # [esp+0x12], 0x50b78b
	var friends_hit := 0
	var friend_flag := false              # [esp+0x10], see the header
	var cells: Array = [Vector2i.ZERO] if bool(sw.get("simple", false)) \
		else Idle.walk(0, r, 0)
	for d in cells:
		var gx := PopWorld.wrapc(cx + int(d.x))
		var gy := PopWorld.wrapc(cy + int(d.y))
		var centre: bool = d == Vector2i.ZERO
		# The cell's thing list is ONE list, newest arrival first across all types
		# (FUN_004ee470 / FUN_004ee580 push on the head; DECODED, docs/engine/
		# decodes/mover.md §6.2): people and vehicles interleave by their `link`
		# serial (ThingOrder.link_stamp), so a boat that sailed in after a person
		# was standing there is hit BEFORE him, and one there first AFTER him.
		# A vehicle's visit hurts (50) and knocks - 0x50b8c8..0x50ba05 - and, being
		# knockable, leaves the stale friend flag.
		var things: Array = []
		if people != null:
			for p in people.on_map_at(gx, gy):
				things.append([int(p.get("link", 0)), 0, p])
		if vehicles != null:
			for V in vehicles.at_cell(gx, gy):
				things.append([int(V.get("link", 0)), 1, V])
		if rock_src != null:
			for R in rock_src.rocks:
				if not bool(R.get("gone", false)) and (int(R["x"]) >> 9) & 127 == gx \
						and (int(R["y"]) >> 9) & 127 == gy:
					things.append([int(R.get("link", 0)), 2, R])
		things.sort_custom(func(a, b): return int(a[0]) > int(b[0]))     # newest first
		for th in things:
			if int(th[1]) == 0:
				var p: Dictionary = th[2]
				if bool(p.get("dead", false)):
					continue
				friend_flag = _friend(p, owner)
				friends_hit = _hit_person(sw, p, centre, last, friends_hit)
			elif int(th[1]) == 2:
				# A rock is unowned, so FUN_00416d70 (0x50b83e, asked of every
				# knockable thing) calls it a friend: the flag the building arm
				# reads next is left SET by a rock.
				friend_flag = _friend_owner(Person.OWNER_NONE, owner)
				knock_rock(sw, th[2])
			else:
				var V: Dictionary = th[2]
				friend_flag = _friend_owner(int(V["owner"]), owner)
				vehicles.hit_by_shockwave(V, sw, first)
		if buildings == null or bool(sw.get("simple", false)):
			continue
		# The building's own thing, anchored on this cell, after the people
		# who walked up to it: MARKED every turn (0x50baec — the bend its
		# drawer plays, Buildings.mark_bend), then on the first turn only the
		# damage under the STALE friend flag (0x50bb0b).
		# No state test in either arm (0x50bacf: `+0x2a == 2` -> 0x50baec mark;
		# 0x50bb05 type again, 0x50bb0b the friend flag, FUN_00409200) — a
		# building under repair, burning or collapsing is marked and damaged
		# like a standing one. `struck_at` is that set (Buildings.gd).
		if buildings.has_method("struck_at"):
			var aid := int(buildings.struck_at(gx, gy))
			if aid >= 0:
				_mark(aid, centre_cell)
				if first and not friend_flag:
					_blast_building(aid, owner)
		# The footprint (0x50bb3b): marked every turn too (0x50bb59); then,
		# first turn only, FUN_00416d70 asked — under which an UNOWNED
		# building (the Vault of Knowledge) is a friend too, so the shockwave
		# passes it by (feedback: a Blast shattered the Vault).
		if buildings.has_method("building_on_cell"):
			var fid := int(buildings.building_on_cell(gx, gy))
			if fid >= 0 and _standing(fid):
				_mark(fid, centre_cell)
				var b = buildings.get_building(fid)
				if first and not _friend_owner(int(b.get("owner", -1)), owner):
					_blast_building(fid, owner)
	sw["first"] = false
	sw["life"] = int(sw["life"]) - 1
	if int(sw["life"]) < 1:
		list.erase(sw)
	else:
		sw["r"] = mini(int(sw["r"]) + int(sw["step"]), int(sw["rmax"]))


# A building the shockwave can reach through the footprint arm (0x50bb3b):
# `cell[+8] & 0x3ff` with the footprint bit `cell[+1] & 2`, and NO state test
# before the mark (0x50bb59) or FUN_00416d70 / FUN_00409200. So any state
# counts — Buildings.struck. It used to demand state 2, so a building the
# first hit had sent to state 1 (any 100-wood loss does, FUN_00498140) was
# skipped by every later Blast: no bend, no accumulator.
func _standing(id: int) -> bool:
	if buildings.has_method("struck"):
		return bool(buildings.struck(id))
	return buildings.get_building(id) != null


func _mark(id: int, centre: Vector2i) -> void:
	if buildings.has_method("mark_bend"):
		buildings.mark_bend(id, centre)


# FUN_00409200(b, BLAST_DAMAGE_BLDG, owner) — into the damage accumulator.
func _blast_building(id: int, owner: int) -> void:
	if not buildings.has_method("blast_hit"):
		return
	var hit: Dictionary = buildings.blast_hit(id, BLAST_DAMAGE_BLDG, owner)
	if not hit.is_empty():
		hit["kind"] = "building_hit"
		hit["id"] = id
		events.append(hit)


# Returns the updated count of friends knocked this turn.
func _hit_person(sw: Dictionary, p: Dictionary, centre: bool, last: bool,
		friends_hit: int) -> int:
	var owner := int(sw["owner"])
	var st := int(p.get("subtype", 0))
	var knock := true
	var hurt := true
	var friend := _friend(p, owner)
	if st == Person.M_PERSON_MEDICINE_MAN and int(p.get("owner", -1)) == owner:
		knock = false
	if st == Person.M_PERSON_ANGEL:
		knock = false
	if friend and not bool(sw["hit_friends"]):
		knock = false
	if int(p.get("held", 0)) != 0:
		knock = false
	if friend:
		if last and friends_hit < BLAST_FRIEND_AFFECT:
			friends_hit += 1
		else:
			knock = false
			hurt = false
	if (int(p.get("flags3", 0)) & (Person.FLAG3_SHIELDED | FLAG3_UNTOUCHED)) != 0:
		knock = false
		hurt = false
	if knock:
		if bool(sw.get("stun", false)):
			_stun(p)                        # 0x50b8f3, before the throw
		_knock(sw, p)
		# 0x50b9c0: after the throw, anyone in state 0x1a (stunned just now or
		# before) is "stunned in flight" — +0x10 |= 0x2000, read by the landing.
		if int(p["state"]) == Person.STATE_STUNNED:
			p["stun_flight"] = true
	if not hurt:
		return friends_hit
	# `hurt` is FUN_004d3ea0's call (0x50b584 / 0x50ba28): not a hurt pose but
	# the picker that restarts the animation of his STATE (state_pose); a
	# friend on the last turn gets it and no damage.
	p["fanim"] = state_pose(p)
	p.erase("anim_frame")
	var dmg := 0
	if not friend:
		if bool(sw["stun_centre"]) and centre and int(p.get("owner", -1)) != Person.OWNER_NONE:
			var rv := int(rand.call()) if rand.is_valid() else 0
			p["blast_timer"] = (rv & 15) + 16       # +0xa4, read by People._puff_turn
		people.damage(p, BLAST_DAMAGE_PERSON, owner)
		dmg = BLAST_DAMAGE_PERSON
		# 0x50b5f0: right after the damage, a GHOST (`+0x11 & 8`) is
		# destroyed outright (FUN_004ef180) - no death routine, no soul.
		if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0 and not bool(p.get("dead", false)):
			people.remove(p)
			people.events.append({"kind": "death", "person": p, "killer": owner,
				"shaman": int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN, "ghost": true})
			return friends_hit
	events.append({"kind": "hurt", "person": p, "damage": dmg})
	return friends_hit


# The +0x7a & 1 arm (0x50b8f3..0x50b92c). Anyone not already in state 0x1a is
# moved into it (save/leave/enter skipped when LOCKED, +0x0c & 0x100000) and
# gets the 16-puff counter +0xa4 = 0x18 either way (`blast_timer` is +0xa4). A
# burning person (state 31) is stunned out of burning. Someone ALREADY in
# state 0x1a is passed over entirely, +0xa4 included — the oracle's 120 such
# cases keep their own value (spells.md's "still gets 0x18" was wrong).
func _stun(p: Dictionary) -> void:
	if int(p["state"]) == Person.STATE_STUNNED:
		return
	if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) == 0:
		p["saved_state"] = int(p["state"])             # +0x7d
		people.set_state(p, Person.STATE_STUNNED)
	p["blast_timer"] = STUN_PUFFS


func _knock(sw: Dictionary, p: Dictionary) -> void:
	# The angel is never knocked here (0x50b86c / 0x50b403, `_hit_person`);
	# a victim in its claw is, in the engine, but nothing flies him until the
	# throw (the angel owns his position) — DEPARTURE, named: ours drops it.
	if Angel.moves_itself(p):
		return
	if not p.has("px"):
		p["px"] = int(p["gx"]) * 512 + 256
		p["py"] = int(p["gy"]) * 512 + 256
	if not bool(p.get("thrown", false)) or not p.has("pz"):
		p["pz"] = Phys.ground_at(world, int(p["px"]), int(p["py"])) if world != null else 0
	var dxu := Phys.s16(int(sw["x"]) - int(p["px"]))
	var dyu := Phys.s16(int(sw["y"]) - int(p["py"]))
	var ang := (Phys.bearing(dxu, dyu) + 0x400) & 0x7ff  # away from the centre
	var R := int(sw["R"])
	var d := clampi(SpellRange.distance(int(p["px"]), int(p["py"]),
		int(sw["x"]), int(sw["y"])), 0, R)                         # FUN_004503f0
	var speed := (int(sw["lateral"]) * (R - d)) / R
	var v := Phys.impulse(world, int(p["px"]), int(p["py"]), speed, ang) if world != null \
		else Vector2i.ZERO
	p["vx"] = int(p.get("vx", 0)) + v.x
	p["vy"] = int(p.get("vy", 0)) + v.y
	p["vz"] = int(p.get("vz", 0)) + (int(sw["up"]) * (R - d)) / R
	# `+0x0c |= 0x2000 | 0x80000`: thrown, and moved once by the physics'
	# pre-step on his next turn (EnginePhysics.thrown_turn).
	p["prestep"] = true
	if tornado != null and tornado.has_method("launch"):
		tornado.launch(p, int(sw["owner"]), int(sw.get("order", -1)))
	events.append({"kind": "knock", "person": p})


# The knock on a knockable SCENERY thing — a Volcano rock (0x50b8df..0x50b9c0,
# the same arm as a person's): no friend gate (that test is inside the person
# branch, 0x50b873), no stun, no animation pick and no damage; `+0x0c |= 0x2000
# | 0x80000` (0x50b92c) and the shockwave's push added to its velocity. Its
# next rest think (FUN_004a80b0's 0x2000 arm, VolcanoRock._recheck) sends it
# back to state 7; in state 7 the flight already reads both bits.
func knock_rock(sw: Dictionary, d: Dictionary) -> void:
	var x := int(d["x"])
	var y := int(d["y"])
	var dxu := Phys.s16(int(sw["x"]) - x)
	var dyu := Phys.s16(int(sw["y"]) - y)
	var ang := (Phys.bearing(dxu, dyu) + 0x400) & 0x7ff  # away from the centre
	var R := int(sw["R"])
	var dist := clampi(SpellRange.distance(x, y, int(sw["x"]), int(sw["y"])), 0, R)
	var speed := (int(sw["lateral"]) * (R - dist)) / R
	var v := Phys.impulse(world, x, y, speed, ang) if world != null else Vector2i.ZERO
	d["vx"] = int(d.get("vx", 0)) + v.x
	d["vy"] = int(d.get("vy", 0)) + v.y
	d["vz"] = int(d.get("vz", 0)) + (int(sw["up"]) * (R - dist)) / R
	d["pre"] = true                          # +0x0c |= 0x2000
	d["phys"] = true                         # +0x0c |= 0x80000
	events.append({"kind": "knock_rock", "rock": d})


# FUN_004d3ea0, the animation for a person's state (D3DPopTB 0x4d3ea0..0x4d3f7c),
# as a Main.FANIM_ROW name. Under physics (`+0x0c & 0x80000`) row 0xc FLY if
# `+0x11 & 4`, else 2 ROLL (clearing 0x8000). Otherwise the byte table 0x4d3fc4
# over state - 1: row 0 for states 1, 3, 0xc, 0x13, 0x19, 0x1d, 0x27, 0x2c;
# row 3 for 0xb and 0xe; row 0xc for 0x18; row 0x19 (FLEE) for 0x1a, 0x1f,
# 0x28; raw anim 2 / 3 for 0xf / 0x10 (the wild man's eat and drink, returned
# here as "" - Wild.gd owns them); every other state row 1, or row 0 at speed 0.
# A carrier type (type byte +0 bit 2, subtypes 2..7) holding wood (+0x78)
# plays row 4 for 0 and 5 for 1.
const POSE_ROW0_STATES := [1, 3, 0xc, 0x13, 0x19, 0x1d, 0x27, 0x2c]
const POSE_ROW3_STATES := [0xb, 0xe]
const POSE_FLEE_STATES := [0x1a, 0x1f, 0x28]


static func state_pose(p: Dictionary) -> String:
	var row := 1
	var f := int(p.get("flags", 0))
	if (f & 0x80000) != 0:
		row = 0xc if (int(p.get("flags2", 0)) & 0x400) != 0 else 2
	else:
		var st := int(p.get("state", 0))
		if st in POSE_ROW0_STATES:
			row = 0
		elif st in POSE_ROW3_STATES:
			row = 3
		elif st == 0x18:
			row = 0xc
		elif st in POSE_FLEE_STATES:
			row = 0x19
		elif st == 0xf or st == 0x10:
			return ""
		if row == 1 and int(p.get("speed", 0)) == 0:
			row = 0
	var sub := int(p.get("subtype", 0))
	if sub >= 2 and sub <= 7 and int(p.get("carrying", 0)) != 0:
		if row == 0:
			row = 4
		elif row == 1:
			row = 5
	match row:
		0: return "stand"
		1: return "run"
		2: return "roll"
		3: return "pray"
		4: return "stand_wood"
		5: return "run_wood"
		0xc: return "fly"
		0x19: return "flee"
	return ""
