extends RefCounted
#
# THUNDERSTORM — an ASCENSION spell (CLAUDE.md rule 5). OURS, not a decode: the
# original has no such spell, so every number here is a DESIGN CONSTANT, named
# and explained where it is declared. It changes what the sim computes, so it is
# a RULE: `allowed(rules)` refuses it outside an Ascension-rules game, and no
# Faithful path calls in.
#
# The storm, in one paragraph. A calm, STATIONARY storm of dark cloud and rain
# sits over the target for LIFE turns (60 s). Every STRIKE_GAP..STRIKE_GAP +
# STRIKE_SPREAD turns (2-4 s) it throws one bolt of the REAL Lightning — Main
# hands each `strike` event to the decoded Lightning landing (the bolt, its
# kills, the shockwave, the fire, the scorch), so a bolt here does exactly what
# the engine's Lightning does where it lands. Where it lands is biased, not
# aimed: a random point in the disc of radius R_STORM; if a person, a building
# or a tree stands within SNAP_R of it, the bolt snaps to the nearest one with a
# SNAP_PCT in 100 chance; if nothing is there (or the snap roll fails) it
# re-rolls the point ONCE and tries again, then strikes wherever it lands.
# FRIENDLY FIRE: every tribe's people and buildings are fair game, the caster's
# included, like real weather — the caster's own shaman too (Main passes
# spare_own_shaman false); angels and the Shielded are still spared, as by the
# decoded strike (Main._lightning_strike).
#
# Integer, engine units (512 a cell), wrap-safe through Phys.s16, on the fixed
# game turn (rule 4), drawing from its OWN RNG stream (the Hurricane's LCG) so a
# storm replays exactly. The renderer (render/HurricaneFx.gd in its calm mode)
# reads the records in `list` and never writes them.
#
# NOT MODELLED (yet): the storm in a saved game (no spell effect is saved yet,
# Hurricane and Tornado included).

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const NAME := "thunderstorm"
# The cast (Main.cast_thunderstorm_at) and the panel's registry entry. OURS.
const COST := 500000         # mana units of 1,000,000 — the tooltip's figure (as Hurricane)
const RANGE_UNITS := 5120    # 10 cells, the Hurricane's reach
const INCANT_SPELL_ID := 3   # the Lightning incantation (spell 3)

# --- DESIGN CONSTANTS (ours; see the header) ---------------------------------
const LIFE := 720            # turns: 60 s at the game's 12 turns a second
const FADE_IN := 36          # 3 s for the clouds to gather before the first bolt
const FADE_OUT := 48         # the last 4 s clear; no bolts in them
const R_STORM := 2048        # 4 cells: the storm is about 8 cells across
const RAIN_R := 2304         # 4.5 cells: rain falls (and douses fire) inside this
const RAIN_DOUSE := 2        # extra turns a fire agent's burning clock loses
const STRIKE_GAP := 24       # turns between bolts: 24 + (rand % (SPREAD + 1)),
const STRIKE_SPREAD := 24    # i.e. every 2..4 s
const SNAP_R := 1536         # 3 cells: what a bolt can snap to
const SNAP_PCT := 70         # ...and how often it does
const SND_THUNDER := 162     # SP_LIGHTNING (the strike's own sound is Main's)

var world = null
var people = null            # sim/People.gd
var buildings = null         # sim/Buildings.gd
var construction = null      # sim/Construction.gd — trees
var spells = null            # sim/Spells.gd — fire agents
var list: Array = []         # live storms
var events: Array = []
var seed: int = 0x2b1d93c7
var _next_id := 1


static func allowed(rules: String) -> bool:
	return rules == "ascension"


func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


func is_busy() -> bool:
	return not list.is_empty()


# THE ENTRY POINT. (tx, ty) the target in engine units, `owner` the casting
# tribe (the strikes are credited to it). Returns the storm record.
func cast(owner: int, tx: int, ty: int) -> Dictionary:
	var h := {"id": _next_id, "owner": owner, "x": tx & 0xffff, "y": ty & 0xffff,
		"age": 0, "life": LIFE, "intensity": 0, "next_strike": FADE_IN, "strikes": 0}
	_next_id += 1
	list.append(h)
	events.append({"kind": "thunderstorm_new", "storm": h})
	return h


func take_new() -> Array:
	var out: Array = []
	var keep: Array = []
	for e in events:
		(out if String(e.get("kind", "")) == "thunderstorm_new" else keep).append(e)
	events = keep
	return out


static func envelope(age: int) -> int:
	if age < FADE_IN:
		return 256 * age / FADE_IN
	var left := LIFE - age
	if left < FADE_OUT:
		return maxi(0, 256 * left / FADE_OUT)
	return 256


static func dist(dx: int, dy: int) -> int:
	var ax := absi(dx)
	var ay := absi(dy)
	return maxi(ax, ay) + mini(ax, ay) * 3 / 8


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
		events.append({"kind": "thunderstorm_gone", "storm": h})
		return
	h["intensity"] = envelope(age)
	_douse(h)
	if age >= int(h["next_strike"]) and age < LIFE - FADE_OUT:
		h["next_strike"] = age + STRIKE_GAP + rand() % (STRIKE_SPREAD + 1)
		var p := place_strike(h)
		h["strikes"] = int(h["strikes"]) + 1
		events.append({"kind": "strike", "storm": h, "x": p.x, "y": p.y,
			"snapped": p.z != 0, "owner": int(h["owner"]), "sound": SND_THUNDER})


# Where the next bolt lands: Vector3i(x, y, snapped 0/1) in engine units.
func place_strike(h: Dictionary) -> Vector3i:
	for attempt in range(2):
		var p := _roll_point(h)
		var t := nearest_target(p.x, p.y)
		if t.x >= 0 and (rand() % 100) < SNAP_PCT:
			return Vector3i(t.x, t.y, 1)
		if attempt == 1:
			return Vector3i(p.x, p.y, 0)
	return Vector3i(int(h["x"]), int(h["y"]), 0)


# A uniform point in the storm's disc (the rejection square keeps it uniform
# and integer).
func _roll_point(h: Dictionary) -> Vector2i:
	for _i in range(8):
		var dx := (rand() % (2 * R_STORM + 1)) - R_STORM
		var dy := (rand() % (2 * R_STORM + 1)) - R_STORM
		if dx * dx + dy * dy <= R_STORM * R_STORM:
			return Vector2i((int(h["x"]) + dx) & 0xffff, (int(h["y"]) + dy) & 0xffff)
	return Vector2i(int(h["x"]), int(h["y"]))


# The nearest person, building or tree to engine point (x, y) within SNAP_R, as
# its engine point; (-1, -1) for none. Scanned in a fixed order (cells row by
# row, people in their cell order, buildings by id) and ties keep the first, so
# a replay picks the same one.
func nearest_target(x: int, y: int) -> Vector2i:
	var best := Vector2i(-1, -1)
	var best_d := SNAP_R + 1
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	var rc := (SNAP_R >> 9) + 1
	for dy in range(-rc, rc + 1):
		for dx in range(-rc, rc + 1):
			var c := Vector2i(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy))
			if people != null:
				for p in people.on_map_at(c.x, c.y):
					if not _strikeable(p):
						continue
					var px := int(p.get("px", int(p["gx"]) * 512 + 256))
					var py := int(p.get("py", int(p["gy"]) * 512 + 256))
					var d := dist(Phys.s16(px - x), Phys.s16(py - y))
					if d < best_d:
						best_d = d
						best = Vector2i(px & 0xffff, py & 0xffff)
			if construction != null and construction.tree_wood(c.x, c.y) > 0:
				var tx := c.x * 512 + 256
				var ty := c.y * 512 + 256
				var td := dist(Phys.s16(tx - x), Phys.s16(ty - y))
				if td < best_d:
					best_d = td
					best = Vector2i(tx, ty)
	if buildings != null:
		var ids: Array = buildings.items.keys()
		ids.sort()
		for id in ids:
			var b: Dictionary = buildings.items[id]
			var bx := int(b["gx"]) * 512 + 256
			var by := int(b["gy"]) * 512 + 256
			var bd := dist(Phys.s16(bx - x), Phys.s16(by - y))
			if bd < best_d:
				best_d = bd
				best = Vector2i(bx, by)
	return best


func _strikeable(p: Dictionary) -> bool:
	if bool(p.get("dead", false)):
		return false
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		return false
	if int(p.get("subtype", 0)) == Person.M_PERSON_ANGEL:
		return false
	return int(p.get("held", 0)) == 0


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
