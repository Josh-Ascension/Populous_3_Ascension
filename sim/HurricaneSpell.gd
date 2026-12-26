extends RefCounted
#
# HURRICANE — an ASCENSION spell (CLAUDE.md rule 5). OURS, not a decode: the
# original game has no such spell, so rule 7 does not apply and every number
# in this file is a DESIGN CONSTANT chosen for play and spectacle, named and
# explained where it is declared. Because it changes what the simulation
# computes it is a RULE: `allowed(rules)` refuses it outside an Ascension-rules
# game, and nothing here is reached on a Faithful path (no Faithful module
# calls in; Main only builds the storm when `cast` is allowed).
#
# The storm, in one paragraph. A rotating storm is centred on the target and
# drifts slowly along a wandering track for LIFE turns (25 s at the game's
# 12 turns a second). Its wind field is a Rankine-style vortex in grid space:
# CALM in the eye, rising to a peak at the EYEWALL radius, then falling away
# to nothing at the storm's edge. The wind blows counter-clockwise round the
# eye (seen from above, grid x east and grid y north, as a northern-hemisphere
# hurricane does) and spirals INWARD by INFLOW, the way surface winds cross
# the isobars toward low pressure. Every turn the wind:
#   * GUSTS people off their feet — a roll scaled by the local wind speed
#     knocks a person along the wind with a lift; from there the person flies,
#     lands, takes FALL_OUT_OF_WW_DAMAGE on a hard landing, drowns in the sea
#     and gets up again through the SAME machinery the Blast and the Tornado
#     use (sim/Tornado.gd `launch`, sim/EnginePhysics.gd `thrown_turn`);
#   * CARRIES anyone already airborne a little further downwind each turn, so
#     the eyewall sweeps people round the storm;
#   * BATTERS buildings — wood buildings in the wind lose a load (100 wood,
#     the Tornado's own hit, Buildings.tornado_hit) on a roll scaled by the
#     wind, thatched HUTS twice as readily; stone (the Vault, the prison) is
#     immune, exactly as it is to the Tornado; and every building in the wind
#     is marked to bend away from it (Buildings.mark_bend, the Blast's bend);
#   * STRIPS and FELLS trees — 100 wood a hit through Construction.tree_delta,
#     the Tornado's tree case: below 100 the tree goes and a DORMANT tree
#     regrows in its place, and a hit on a tree with a load to spare throws a
#     flying BRANCH (effect 57, the Tornado's own, flung downwind);
#   * DOUSES fire agents under the rain (sim/Spells.gd "fire": the burning
#     phase runs down RAIN_DOUSE turns faster).
# Everything is integer, in engine units (512 a cell), wrap-safe through
# Phys.s16, on the fixed game turn (rule 4), and draws from its OWN RNG stream
# (same LCG as Tornado's) so the storm is deterministic and replays exactly.
#
# The renderer (render/HurricaneFx.gd) reads the storm records in `list`
# (x, y, intensity, age, radii) and never writes them.
#
# NOT MODELLED (yet): the storm in a saved game (no spell effect is saved yet,
# Tornado included); burning BUILDINGS are not put out (only fire agents);
# boats and balloons are not pushed.

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const BuildingTypes = preload("res://sim/BuildingTypes.gd")
const Tornado = preload("res://sim/Tornado.gd")

const NAME := "hurricane"
# The cast (Main.cast_hurricane_at) and the panel's registry entry. OURS.
const COST := 500000         # mana units of 1,000,000 — the tooltip's figure
const RANGE_UNITS := 5120    # 10 cells, the Meteor's and Land Bridge's reach
const INCANT_SPELL_ID := 4   # the Tornado's incantation (spell 4, Whirlwind)

# --- DESIGN CONSTANTS (ours; see the header) ---------------------------------
const LIFE := 300            # turns: 25 s at 12.05 turns/s
const FADE_IN := 36          # turns to full strength (3 s: the storm "spins up")
const FADE_OUT := 60         # the last 5 s wind down to calm
const R_EYE := 640           # 1.25 cells: the eye, where the wind is near calm
const R_WALL := 1536         # 3 cells: the eyewall, peak wind
const R_OUT := 4608          # 9 cells: the edge of the storm
const INFLOW := 0x8e         # 142/2048 = 25 degrees of inward spiral
const S_MAX := 256           # wind strength at the eyewall, full intensity (1.0)
const DRIFT_SPEED := 7       # units a turn: ~4 cells over the storm's life
const DRIFT_WANDER := 0x3f   # heading random walk, +-31/2048 a turn
const RAIN_R := 4096         # 8 cells: rain falls (and douses fire) inside this
const RAIN_DOUSE := 3        # extra turns a fire agent's burning clock loses

# People.
const GUST_MIN_S := 40       # below ~0.16 of peak the wind never lifts anyone
const GUST_CHANCE := 22      # per turn: s*22/65536 -> 1 in ~12 turns at the eyewall
const GUST_LATERAL := 70     # horizontal throw at s = 0 ...
const GUST_LATERAL_S := 130  # ... plus this much at s = 256 (so 200 at peak)
const GUST_UP := 90          # lift at s = 0 ...
const GUST_UP_S := 180       # ... plus this at s = 256: past s ~145 the landing is hard (vz <= -200: FALL_OUT_OF_WW_DAMAGE)
const GUST_JITTER := 0x7f    # +-63/2048 on the throw's bearing
const CARRY := 20            # airborne: +s*20/256 units/turn along the wind

# Buildings and trees.
const BLDG_CHANCE := 6       # per turn: s*6*mult/65536 (mult 2 for huts)
const HUT_MULT := 2          # thatch goes first
const TREE_CHANCE := 20      # per turn: s*20/65536 -> 1 in ~13 turns at peak: a
                             # 400-wood tree on the eyewall falls in ~50 turns (4 s)
const BRANCH_SPEED := 0x90   # a branch's throw along the wind, units a turn ...
const BRANCH_SPEED_S := 0x60 # ... plus this much at s = 256
const BRANCH_UP := 0xc0      # its lift (the Tornado's own branch throw is 0xc0 / 0xe6)
const LIGHTNING_ONE_IN := 4  # 1 thunder clap in 4 is a REAL Lightning strike

# Sounds (gamedata/audio.json event ids — the bank's own wind, sea and
# thunder; there is no rain sample in the original's bank, so the sea's surf
# loop stands in for the rain's hiss).
const SND_WIND := 163        # SP_WHIRLWIND, Wind_01..04
const SND_RAIN := 32         # SEA_AMB_LOOP, amb_sea01..04
const SND_THUNDER := 162     # SP_LIGHTNING, Lghtng / Lghtng2
const THUNDER_GAP := 30     # turns between claps: 30 + (rand & THUNDER_MASK),
const THUNDER_MASK := 0x1f   # i.e. every 2.5..5 s once the storm has spun up

var world = null
var people = null
var buildings = null         # sim/Buildings.gd
var construction = null      # sim/Construction.gd — trees
var tornado = null           # sim/Tornado.gd — the thrown-person flight
var spells = null            # sim/Spells.gd — fire agents
var list: Array = []         # live storms
var events: Array = []
var seed: int = 0x4a77c4e5
var _next_id := 1


# The edition gate (rule 5): a Hurricane exists only under Ascension rules.
static func allowed(rules: String) -> bool:
	return rules == "ascension"


func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


func is_busy() -> bool:
	return not list.is_empty()


# THE ENTRY POINT. (tx, ty) the target in engine units, `owner` the casting
# tribe (its own shaman stands firm in her storm). Returns the storm record.
func cast(owner: int, tx: int, ty: int) -> Dictionary:
	var h := {"id": _next_id, "owner": owner,
		"x": tx & 0xffff, "y": ty & 0xffff, "x0": tx & 0xffff, "y0": ty & 0xffff,
		"age": 0, "life": LIFE, "intensity": 0, "heading": rand() & 0x7ff,
		"next_thunder": FADE_IN + 6}
	_next_id += 1
	list.append(h)
	events.append({"kind": "hurricane_new", "storm": h})
	return h


# The cast's own `hurricane_new`, taken out of the pending events so the caster
# can dress the storm at once (the rest wait for the turn).
func take_new() -> Array:
	var out: Array = []
	var keep: Array = []
	for e in events:
		(out if String(e.get("kind", "")) == "hurricane_new" else keep).append(e)
	events = keep
	return out


# --- THE WIND FIELD ----------------------------------------------------------
# Strength 0..256 at distance d (units) from the eye, at full intensity.
# Inside the eyewall it grows as (d/R_WALL)^2 (near calm in the eye, 17% at
# its rim); outside it falls as R_WALL/d (the Rankine vortex's outer law)
# times a taper 1 - u^2 that brings it to exactly zero at R_OUT.
static func profile(d: int) -> int:
	if d >= R_OUT:
		return 0
	if d <= R_WALL:
		return (S_MAX * d * d) / (R_WALL * R_WALL)
	var u := d - R_WALL
	var span := R_OUT - R_WALL
	var taper := 256 - (256 * u * u) / (span * span)          # 256 = 1.0
	return (S_MAX * R_WALL / d) * taper / 256


# Distance in units, the octagon approximation: exact enough for a wind field
# and free of floats, so every machine agrees.
static func dist(dx: int, dy: int) -> int:
	var ax := absi(dx)
	var ay := absi(dy)
	return maxi(ax, ay) + mini(ax, ay) * 3 / 8


# The wind at engine point (x, y): {"s": strength 0..256 (intensity applied),
# "a": the bearing it blows TOWARD (2048ths, Phys.bearing's convention: x +=
# sin a, y += cos a), "d": distance from the eye}.
static func wind_at(h: Dictionary, x: int, y: int) -> Dictionary:
	var dx := Phys.s16(x - int(h["x"]))
	var dy := Phys.s16(y - int(h["y"]))
	var d := dist(dx, dy)
	var s := profile(d) * int(h["intensity"]) / 256
	var out := Phys.bearing(dx, dy)             # away from the eye
	# Counter-clockwise seen from above is the outward bearing turned a quarter
	# ANTI-clockwise (bearings run clockwise), then INFLOW further toward the eye.
	var a := (out - 0x200 - INFLOW) & 0x7ff
	return {"s": s, "a": a, "d": d}


static func envelope(age: int) -> int:
	if age < FADE_IN:
		return 256 * age / FADE_IN
	var left := LIFE - age
	if left < FADE_OUT:
		return maxi(0, 256 * left / FADE_OUT)
	return 256


# --- THE TURN ----------------------------------------------------------------
func turn() -> Array:
	for h in list.duplicate():
		_think(h)
	var out := events
	events = []
	return out


func _think(h: Dictionary) -> void:
	h["age"] = int(h["age"]) + 1
	var age := int(h["age"])
	if age > LIFE:
		list.erase(h)
		events.append({"kind": "hurricane_gone", "storm": h})
		return
	h["intensity"] = envelope(age)
	# Drift along a wandering track.
	h["heading"] = (int(h["heading"]) + (rand() & DRIFT_WANDER) - (DRIFT_WANDER >> 1)) & 0x7ff
	var m := Phys.move(int(h["x"]), int(h["y"]), int(h["heading"]), DRIFT_SPEED)
	h["x"] = m.x & 0xffff
	h["y"] = m.y & 0xffff
	if int(h["intensity"]) <= 0:
		return
	_people(h)
	_buildings(h)
	_trees(h)
	_douse(h)
	# Thunder: a sim-side roll so a replay (and a trailer take) is identical.
	if age >= int(h["next_thunder"]) and age < LIFE - FADE_OUT / 2:
		h["next_thunder"] = age + THUNDER_GAP + (rand() & THUNDER_MASK)
		var r := rand()
		# The flash lands somewhere in the rain bands, not in the eye.
		var ang := r & 0x7ff
		var rr := R_WALL + ((r >> 11) & 0x7ff) * (RAIN_R - R_WALL) / 0x800
		var p := Phys.move(int(h["x"]), int(h["y"]), ang, rr)
		# One clap in LIGHTNING_ONE_IN is a real Lightning strike: Main lands
		# the decoded Lightning (bolt, kills, shockwave, fire) on that point.
		events.append({"kind": "thunder", "storm": h, "x": p.x & 0xffff,
			"y": p.y & 0xffff, "sound": SND_THUNDER,
			"real": rand() % LIGHTNING_ONE_IN == 0, "owner": int(h["owner"])})


# The cells within R_OUT of the eye, in a fixed order (row by row).
func _disk_cells(h: Dictionary) -> Array:
	var cx := (int(h["x"]) >> 9) & 127
	var cy := (int(h["y"]) >> 9) & 127
	var rc := (R_OUT >> 9) + 1
	var out: Array = []
	for dy in range(-rc, rc + 1):
		for dx in range(-rc, rc + 1):
			out.append(Vector2i(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy)))
	return out


func _skip(h: Dictionary, p: Dictionary) -> bool:
	if bool(p.get("dead", false)):
		return true
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		return true
	var st := int(p.get("subtype", 0))
	if st == Person.M_PERSON_ANGEL:
		return true
	if st == Person.M_PERSON_MEDICINE_MAN and int(p.get("owner", -1)) == int(h["owner"]):
		return true                                # the caster stands in her own storm
	if (int(p.get("flags3", 0)) & Person.FLAG3_SHIELDED) != 0:
		return true                                # Magical Shield holds against wind
	if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
		return true
	if int(p.get("held", 0)) != 0:
		return true                                # in a vehicle / carried
	if int(p.get("state", 0)) == Tornado.STATE_WHIRLWIND:
		return true                                # a funnel has him
	return false


func _people(h: Dictionary) -> void:
	if people == null:
		return
	for c in _disk_cells(h):
		for p in people.on_map_at(c.x, c.y):
			if _skip(h, p):
				continue
			var px := int(p.get("px", int(p["gx"]) * 512 + 256))
			var py := int(p.get("py", int(p["gy"]) * 512 + 256))
			var wd := wind_at(h, px, py)
			var s := int(wd["s"])
			if s <= 0:
				continue
			if bool(p.get("thrown", false)):
				# Already flying: the wind carries him on.
				if bool(p.get("airborne", false)):
					var k := s * CARRY / 256
					var v := Phys.impulse(world, px, py, k, int(wd["a"])) if world != null \
						else Vector2i.ZERO
					p["vx"] = int(p.get("vx", 0)) + v.x
					p["vy"] = int(p.get("vy", 0)) + v.y
				continue
			if s < GUST_MIN_S:
				continue
			if (rand() & 0xffff) >= s * GUST_CHANCE:
				continue
			_gust(h, p, px, py, s, int(wd["a"]))


func _gust(h: Dictionary, p: Dictionary, px: int, py: int, s: int, a: int) -> void:
	p["px"] = px
	p["py"] = py
	p["pz"] = Phys.ground_at(world, px, py) if world != null else 0
	var ang := (a + (rand() & GUST_JITTER) - (GUST_JITTER >> 1)) & 0x7ff
	var lateral := GUST_LATERAL + s * GUST_LATERAL_S / 256
	var v := Phys.impulse(world, px, py, lateral, ang) if world != null else Vector2i.ZERO
	p["vx"] = int(p.get("vx", 0)) + v.x
	p["vy"] = int(p.get("vy", 0)) + v.y
	p["vz"] = int(p.get("vz", 0)) + GUST_UP + s * GUST_UP_S / 256 + (rand() & 15)
	p["prestep"] = true
	if tornado != null:
		tornado.launch(p, int(h["owner"]), -1)
	events.append({"kind": "knock", "person": p, "storm": h})


func _bldg_mult(subtype: int) -> int:
	return HUT_MULT if subtype >= BuildingTypes.SMALL_HUT \
		and subtype <= BuildingTypes.LARGE_HUT else 1


func _buildings(h: Dictionary) -> void:
	if buildings == null:
		return
	for id in buildings.items.keys():
		var b: Dictionary = buildings.items[id]
		var bx := int(b["gx"]) * 512 + 256
		var by := int(b["gy"]) * 512 + 256
		var dx := Phys.s16(bx - int(h["x"]))
		var dy := Phys.s16(by - int(h["y"]))
		if dist(dx, dy) >= R_OUT:
			continue
		if not buildings.struck(int(id)):
			continue
		var wd := wind_at(h, bx, by)
		var s := int(wd["s"])
		if s <= 0:
			continue
		# Bend away from the wind: the bend leans a model away from its mark
		# cell, so mark the cell UPWIND of the building.
		var up := Phys.move(bx, by, (int(wd["a"]) + 0x400) & 0x7ff, 512)
		buildings.mark_bend(int(id), Vector2i((up.x >> 9) & 127, (up.y >> 9) & 127))
		if not buildings.tornado_can_hit(int(id)):
			continue                               # stone
		if (rand() & 0xffff) >= s * BLDG_CHANCE * _bldg_mult(int(b["subtype"])):
			continue
		var r: Dictionary = buildings.tornado_hit(int(id), int(h["owner"]))
		if r.is_empty():
			continue
		r["kind"] = "building_hit"
		r["tornado"] = {}                          # debris flies free, no funnel
		r["storm"] = h
		r["id"] = int(id)
		events.append(r)


func _trees(h: Dictionary) -> void:
	if construction == null:
		return
	for c in _disk_cells(h):
		var w: int = construction.tree_wood(c.x, c.y)
		if w <= 0:
			continue
		var wd := wind_at(h, c.x * 512 + 256, c.y * 512 + 256)
		var s := int(wd["s"])
		if s <= 0 or (rand() & 0xffff) >= s * TREE_CHANCE:
			continue
		# The Tornado's tree case (sim/Tornado.gd _tree_case): a tree with a
		# load to spare throws a branch, and the hit goes through tree_delta so
		# a felled tree leaves its dormant successor and the model follows
		# (Construction.on_tree_wood).
		var branch := w >= Tornado.TREE_HIT
		if branch and tornado != null:
			var b: Dictionary = tornado.throw_branch(c.x * 512 + 256, c.y * 512 + 256,
				int(wd["a"]), BRANCH_SPEED + s * BRANCH_SPEED_S / 256, BRANCH_UP)
			events.append({"kind": "branch_new", "branch": b, "cell": c})
		construction.tree_delta(c, -Tornado.TREE_HIT, -1)
		var left: int = construction.tree_wood(c.x, c.y)
		events.append({"kind": "tree_hit", "storm": h, "cell": c, "wood": left,
			"branch": branch, "gone": left <= 0})


func _douse(h: Dictionary) -> void:
	if spells == null:
		return
	for e in spells.active:
		if String(e.get("spell", "")) != "fire" or int(e.get("phase", 0)) != 0:
			continue
		var dx := Phys.s16(int(e["cx"]) * 512 + 256 - int(h["x"]))
		var dy := Phys.s16(int(e["cy"]) * 512 + 256 - int(h["y"]))
		if dist(dx, dy) < RAIN_R:
			e["life"] = maxi(1, int(e["life"]) - RAIN_DOUSE)


# For tests and the renderer: the live storm whose rain covers engine point
# (x, y), or {}.
func storm_over(x: int, y: int) -> Dictionary:
	for h in list:
		if dist(Phys.s16(x - int(h["x"])), Phys.s16(y - int(h["y"]))) < R_OUT:
			return h
	return {}
