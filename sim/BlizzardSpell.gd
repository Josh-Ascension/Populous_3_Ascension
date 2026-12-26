extends RefCounted
#
# BLIZZARD — an ASCENSION spell (CLAUDE.md rule 5). OURS, not a decode: the
# original game has no such spell, so rule 7 does not apply and every number in
# this file is a DESIGN CONSTANT chosen for play, named and explained where it
# is declared ("OURS, tune by play"). It changes what the simulation computes,
# so it is a RULE: `allowed(rules)` refuses it outside an Ascension-rules game,
# and nothing here is reached on a Faithful path (Main only builds a storm when
# `cast_custom` allows it, and the two fields it writes - a person's `chill`, a
# building's or plan's `frost` - are set by nothing else).
#
# The storm, in one paragraph. A STATIONARY whiteout settles on the target disc
# (radius R_AREA, 8 cells) for LIFE turns (25 s), ramping up over FADE_IN and
# dying away over FADE_OUT. While its intensity is up:
#   * PEOPLE inside the disc, of every tribe (the caster's own too, as the
#     Hurricane: only her own shaman stands in her storm unharmed), are
#       - HURT: DAMAGE (scaled by the intensity) every DAMAGE_PERIOD turns,
#         through People.damage like every other hit, so Bloodlust, the Shield,
#         the kill credit, the death path and its statistics all apply. A fresh
#         brave (1000 health, regenerating as usual between hits) standing in
#         the full storm dies after 35 hits, 210 turns (17.5 s; tests/blizzard_tests.gd);
#       - CHILLED: `person.chill` is set to CHILL_LINGER turns each turn he is
#         inside and counts down once he is out. While it is above zero the
#         generic mover (sim/PersonMover.gd `physics`) walks him at HALF his
#         stored speed, and a melee fighter's blow and his choice of the next
#         blow run on alternate melee turns (sim/Combat.gd) - he fights at half
#         pace. The slow therefore lingers CHILL_LINGER turns (3 s) after he
#         leaves the disc or the storm ends.
#   * BUILDINGS whose centre is inside the disc, and construction PLANS (a site,
#     a shell going up, a repair shell), are FROZEN: `frost` is set to
#     FROST_LINGER turns each turn they are inside, and counts down after. While
#     it is above zero every countdown the building owns runs at half rate
#     (sim/Frost.gd: hut births, hut upgrades, a trainer's paid share, a boat
#     hut's repair, the crew's job clocks), so frozen sites build half as fast.
#     The frost lingers FROST_LINGER turns (5 s) after.
# No randomness: the storm is a pure function of its age, so it needs no RNG
# stream and replays exactly. Integer, engine units (512 a cell), wrap-safe
# through Phys.s16, on the fixed game turn (rule 4).
#
# SAVED GAMES: everything here is ordinary script state reachable from Main
# (`list`, `chilled`, `frozen`, the per-record `chill` / `frost` fields), so the
# generic snapshot (sim/SaveState.gd) carries it whole, person and building
# records by identity. The look is rebuilt from `list` after a load
# (Main._blizzard_rebuild_fx, called from SaveGame._rederive).
#
# The renderer (render/BlizzardFx.gd) reads the storm records in `list` and the
# `chill` / `frost` fields, and never writes them.

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Frost = preload("res://sim/Frost.gd")

const NAME := "blizzard"
# The cast (Main.cast_blizzard_at) and the panel's registry entry. OURS.
const COST := 450000         # mana units of 1,000,000 — the tooltip's figure (OURS, tune by play)
const RANGE_UNITS := 5120    # 10 cells, the Hurricane's reach (OURS, tune by play)
const INCANT_SPELL_ID := 4   # the Tornado's (Whirlwind) incantation, as the Hurricane

# --- DESIGN CONSTANTS (OURS, tune by play) ------------------------------------
const LIFE := 300            # turns: 25 s at 12.05 turns/s
const FADE_IN := 24          # 2 s to full strength
const FADE_OUT := 48         # the last 4 s die away
const R_AREA := 4096         # 8 cells: the whiteout's radius (the Hurricane's rain is 8)
const ACT_MIN := 64          # intensity (of 256) below which nothing is chilled or frozen
const DAMAGE := 32           # health per hit at full intensity ...
const DAMAGE_PERIOD := 6     # ... every 6 turns (half a second): 64/s; a fresh 1000-health
                             # brave, regenerating as usual, dies in 210 turns (17.5 s)
const CHILL_LINGER := 36     # turns a person stays slowed after leaving (3 s)
const FROST_LINGER := 60     # turns a building stays frozen after the storm passes (5 s)
const SLOW_SHIFT := 1        # a chilled walker's speed >> 1: half speed

# Sounds (gamedata/audio.json event ids): the bank's wind, re-triggered by Main
# at a softer gain (there is no snow sample in the original's bank).
const SND_WIND := 163        # SP_WHIRLWIND, Wind_01..04

var world = null
var people = null            # sim/People.gd
var buildings = null         # sim/Buildings.gd
var construction = null      # sim/Construction.gd — plans
var list: Array = []         # live storms
var chilled: Array = []      # person records with `chill` > 0
var frozen: Array = []       # building and plan records with `frost` > 0
var events: Array = []
var _next_id := 1


# The edition gate (rule 5): a Blizzard exists only under Ascension rules.
static func allowed(rules: String) -> bool:
	return rules == "ascension"


# Busy while a storm lives or anything it touched is still thawing.
func is_busy() -> bool:
	return not list.is_empty() or not chilled.is_empty() or not frozen.is_empty()


# THE ENTRY POINT. (tx, ty) the target in engine units, `owner` the casting
# tribe. Returns the storm record.
func cast(owner: int, tx: int, ty: int) -> Dictionary:
	var h := {"id": _next_id, "owner": owner, "x": tx & 0xffff, "y": ty & 0xffff,
		"age": 0, "life": LIFE, "intensity": 0}
	_next_id += 1
	list.append(h)
	events.append({"kind": "blizzard_new", "storm": h})
	return h


# The cast's own `blizzard_new`, taken out of the pending events so the caster
# can dress the storm at once.
func take_new() -> Array:
	var out: Array = []
	var keep: Array = []
	for e in events:
		(out if String(e.get("kind", "")) == "blizzard_new" else keep).append(e)
	events = keep
	return out


static func envelope(age: int) -> int:
	if age < FADE_IN:
		return 256 * age / FADE_IN
	var left := LIFE - age
	if left < FADE_OUT:
		return maxi(0, 256 * left / FADE_OUT)
	return 256


# Distance in units, the octagon approximation (the Hurricane's): integer, so
# every machine agrees.
static func dist(dx: int, dy: int) -> int:
	var ax := absi(dx)
	var ay := absi(dy)
	return maxi(ax, ay) + mini(ax, ay) * 3 / 8


# Is engine point (x, y) inside storm `h`'s disc?
static func inside(h: Dictionary, x: int, y: int) -> bool:
	return dist(Phys.s16(x - int(h["x"])), Phys.s16(y - int(h["y"]))) < R_AREA


# A chilled walker's speed (sim/PersonMover.gd).
static func slowed(speed: int) -> int:
	return speed >> SLOW_SHIFT if speed >= 0 else -((-speed) >> SLOW_SHIFT)


# --- THE TURN ----------------------------------------------------------------
func turn() -> Array:
	# The lingers first, so a record still inside is topped up again below and
	# one outside counts down exactly once a turn.
	_age_chill()
	_age_frost()
	for h in list.duplicate():
		_think(h)
	var out := events
	events = []
	return out


func _age_chill() -> void:
	if chilled.is_empty():
		return
	var keep: Array = []
	for p in chilled:
		var c := int(p.get("chill", 0)) - 1
		if c <= 0 or bool(p.get("dead", false)):
			p.erase("chill")
			continue
		p["chill"] = c
		keep.append(p)
	chilled = keep


func _age_frost() -> void:
	if frozen.is_empty():
		return
	var keep: Array = []
	for r in frozen:
		var f := int(r.get("frost", 0)) - 1
		if f <= 0:
			Frost.thaw(r)
			continue
		r["frost"] = f
		keep.append(r)
	frozen = keep


func _think(h: Dictionary) -> void:
	h["age"] = int(h["age"]) + 1
	var age := int(h["age"])
	if age > LIFE:
		list.erase(h)
		events.append({"kind": "blizzard_gone", "storm": h})
		return
	h["intensity"] = envelope(age)
	var k := int(h["intensity"])
	if k < ACT_MIN:
		return
	var hit := (age % DAMAGE_PERIOD) == 0
	_people(h, k, hit)
	_buildings(h)


# The cells that can hold a point inside the disc, in a fixed order.
func _disk_cells(h: Dictionary) -> Array:
	var cx := (int(h["x"]) >> 9) & 127
	var cy := (int(h["y"]) >> 9) & 127
	var rc := (R_AREA >> 9) + 1
	var out: Array = []
	for dy in range(-rc, rc + 1):
		for dx in range(-rc, rc + 1):
			out.append(Vector2i(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy)))
	return out


# Who the storm leaves alone: the dead and dying, ghosts, angels, anyone held
# (in a vehicle, carried) or locked, the Shielded (Magical Shield keeps out the
# cold as it keeps out the wind) and the caster's own shaman — the Hurricane's
# list, less its flight test.
static func spared(h: Dictionary, p: Dictionary) -> bool:
	if bool(p.get("dead", false)):
		return true
	if int(p.get("state", 0)) == Person.STATE_DEATH:
		return true
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		return true
	var st := int(p.get("subtype", 0))
	if st == Person.M_PERSON_ANGEL:
		return true
	if st == Person.M_PERSON_MEDICINE_MAN and int(p.get("owner", -1)) == int(h["owner"]):
		return true
	if (int(p.get("flags3", 0)) & Person.FLAG3_SHIELDED) != 0:
		return true
	if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
		return true
	if int(p.get("held", 0)) != 0:
		return true
	return false


func chill(p: Dictionary) -> void:
	if int(p.get("chill", 0)) <= 0:
		chilled.append(p)
	p["chill"] = CHILL_LINGER


func freeze(r: Dictionary) -> void:
	if int(r.get("frost", 0)) <= 0:
		frozen.append(r)
	r["frost"] = FROST_LINGER


func _people(h: Dictionary, k: int, hit: bool) -> void:
	if people == null:
		return
	var dmg := DAMAGE * k / 256
	for c in _disk_cells(h):
		for p in people.on_map_at(c.x, c.y):
			if spared(h, p):
				continue
			var px := int(p.get("px", int(p["gx"]) * 512 + 256))
			var py := int(p.get("py", int(p["gy"]) * 512 + 256))
			if not inside(h, px, py):
				continue
			chill(p)
			if hit and dmg > 0:
				# The caster's own people take the cold with no kill credit
				# (a tribe does not score its own dead).
				var by := int(h["owner"])
				if int(p.get("owner", -1)) == by:
					by = Person.OWNER_NONE
				var before := int(p.get("health", 0))
				people.damage(p, dmg, by)
				if before >= 1 and int(p.get("health", 0)) < 1:
					p["death_by"] = "frozen"      # People.death_cause's witness
					events.append({"kind": "frozen_kill", "storm": h, "person": p})


func _buildings(h: Dictionary) -> void:
	if buildings != null:
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			if inside(h, int(b["gx"]) * 512 + 256, int(b["gy"]) * 512 + 256):
				freeze(b)
	if construction != null:
		for id in construction.plans:
			var pl: Dictionary = construction.plans[id]
			if inside(h, int(pl["gx"]) * 512 + 256, int(pl["gy"]) * 512 + 256):
				freeze(pl)


# For tests and the renderer: the live storm over engine point (x, y), or {}.
func storm_over(x: int, y: int) -> Dictionary:
	for h in list:
		if inside(h, x, y):
			return h
	return {}
