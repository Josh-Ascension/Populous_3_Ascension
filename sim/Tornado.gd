extends RefCounted
#
# TORNADO — spell 4, effect 20, model 0x15. Decoded 2026-10-04 from
# D3DPopTB.exe; the full write-up with every address is
# docs/engine/decodes/tornado.md, and this file follows its sections.
#
#   create  FUN_0050f270     think  FUN_0050f490 (0x50a750 case 0x14)
#   victim  person state 0x18: enter 0x4d2cf5, think FUN_004d8e40
#   flight  FUN_004e6d00's `+0x0c & 0x80000` branch — sim/EnginePhysics.gd
#
# In one paragraph: an INVISIBLE controller drags a column of 16 ring sprites
# around for 200 turns (homing on the cast point for the first 100, then
# fleeing the point the shaman cast from), shrinks for 24 more and is gone. It
# acts on ONE cell a turn — the one under the foot of the funnel — and takes
# everybody there regardless of tribe: people are spun up a 19-step spiral
# and flung ~6.5 cells, landing for 700 (FALL_OUT_OF_WW_DAMAGE) unless the sea
# catches them; the building anchored on the cell loses 100 HP one turn in
# four; a tree loses 100 wood one turn in two.
#
# Engine units throughout: x, y u16 at 512 a cell; z RAW altitude.
#
# Also here, decoded since: the BRANCH a hit tree throws (effect 57, think
# FUN_00513930: `branch_think`, held to the engine by the `branch_turns` oracle
# fixture), the dormant tree a felled tree leaves (Construction.tree_delta, the
# tornado's FUN_004a79f0(t, -100, -1)), and the swarm insects it sweeps up
# (the insect case below; their own think FUN_00510cb0 is sim/Insects.gd).
#
# The ghost mark `+0x93 |= 2` (0x50f7c3) is INERT and dropped (decodes/
# tornado.md Addendum B): every reader of a person's `+0x93 & 2` is the
# Angel's (state 28), which no ghost can enter, so a ghost is simply skipped,
# as the tornado itself does. The Blast dropped on a vehicle is Shockwave's.
#
# ONE RNG STREAM PER MODULE, as everywhere in this sim: the engine draws from
# one global seed; this file keeps its own with the same arithmetic (the
# branches draw from it too, in their place in the pass).

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")
const Angel = preload("res://sim/Angel.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const DebrisFlight = preload("res://sim/DebrisFlight.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")

const STATE_WHIRLWIND := 0x18

const LIFE := 200                 # +0x72 = 0xc8, 0x50f2a1
const LINGER := 24                # the second expiry, 0x50fe2c
const SPEED := 120                # +0x5f = 0x78
const HOME_TURNS := 100           # +0x61 = 0x64
const SEGMENTS := 16              # `cmp ebx, 0x10` at 0x50f47b
const COLUMN_Z := 0x5a0           # 1440 above the ground, the top segment
const SEG_DZ := 0x5a              # 90 between segments
const JITTER_MASK := 0x27         # `(rng & 0x27) - 0x14`
const JITTER_BIAS := 0x14
const HOME_SPREAD := 0x1c7        # +-227/2048, 0x50fd4b
const HOME_HALF := 0xe3
const FLEE_SPREAD := 0x355        # +-426/2048, 0x50fe19
const FLEE_HALF := 0x1aa
const BLDG_ROLL := 2              # `(rng & 7) >= 2 -> skip`: 1 turn in 4
const TREE_ROLL := 4              # `(rng & 7) >= 4 -> skip`: 1 turn in 2
const TREE_HIT := 100
const INSECT_CARRIED := 4         # `cmp cl, 4 ; jb` at 0x510cbd
const INSECT_DROP := 0x17         # 23, 0x510ce4
const SPIRAL_STEPS := 19          # release on the think that reaches 19
const THROW_SPEED := 0xc0         # 192, 0x4d8f44
const THROW_UP := 0xe6            # 230, 0x4d8f50
const FALL_DAMAGE_DEFAULT := 700  # [0x5aa534], no constant.dat line

# The tint the bottom segment takes from the ground (0x50f673..0x50f6a2): the
# AL0 block is 2 + this, because every funnel texel sits in block 2.
const TINT_LAND := 4              # brown
const TINT_WATER := 5             # pale blue
const TINT_BURN_RED := -2         # cell+0xa 128..200
const TINT_BURN_YELLOW := 3       # 201..212
const TINT_BURN_ORANGE := -1      # 213..255

# Sound events (gamedata/audio.json names).
const SND_WHIRLWIND := 163        # SP_WHIRLWIND, looping
const SND_INTO_WWIND := 210
const SND_SCREAM := 26            # own shaman
const SND_ESCREAM := 137          # someone else's
const SND_INTO_AIR := 196
const SND_LAND_OOF := 9
const SND_GRUNT := 27
const SND_BLDG_EXPLODE := 18
const SND_BRANCH := 212

# The funnel art: sprites 1136..1151 (hfx0-0, 80x50), a segment's frame fixed
# at creation; the base splash 1152..1159, 8 frames over its 8-turn life.
const FUNNEL_BASE := 1136
const SPLASH_BASE := 1152
const SPLASH_FRAMES := 8
const BRANCH_BASE := 1584
const BRANCH_FRAMES := 9

# The walking speed each class regains control at (`mc+0x04`): the *_SPEED
# rows of constant.dat, with the compiled values as fallbacks.
const SPEED_NAME := {
	Person.M_PERSON_BRAVE: ["BRAVE_SPEED", 64],
	Person.M_PERSON_WARRIOR: ["WARRIOR_SPEED", 48],
	Person.M_PERSON_RELIGIOUS: ["RELIGIOUS_SPEED", 48],
	Person.M_PERSON_SPY: ["SPY_SPEED", 64],
	Person.M_PERSON_SUPER_WARRIOR: ["SUPER_WARRIOR_SPEED", 32],
	Person.M_PERSON_MEDICINE_MAN: ["MEDICINE_MAN_SPEED", 56],
}

var world = null
var people = null
var buildings = null       # sim/Buildings.gd — tornado_hit(id, owner)
var construction = null    # sim/Construction.gd — the trees' wood
var piles = null           # sim/WoodPiles.gd — the scenery case links a pile (s == 0xb)
var on_settle: Callable = Callable()   # (person) — control regained (FireWarriors.landed)
var constants = null
var list: Array = []       # live tornadoes
var trace := false         # --tornado-trace: TORNADO_CAST / TORNADO_POS / TORNADO_END lines
var victims: Array = []    # people carried or in flight — the only ones the
                           # victim pass looks at
var latched: Array = []    # knocked while FROZEN (+0x0c & 0x4000): see launch()
var events: Array = []
var branches: Array = []   # live effect-57 branches (branch_think)
var insects: Array = []    # Swarm insects on the funnel's spiral (insect_think)
# () -> Array of every live Swarm insect (sim/Insects.gd records); unset, none.
var swarm_bugs: Callable = Callable()
var seed: int = 0x5eed7ad0
var _next_id := 1
var frame := 0             # [0x897981], the frame counter the segments read


func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


func _fall_damage() -> int:
	return constants.geti("FALL_OUT_OF_WW_DAMAGE", FALL_DAMAGE_DEFAULT) \
		if constants != null else FALL_DAMAGE_DEFAULT


func walk_speed(subtype: int) -> int:
	var rec: Array = SPEED_NAME.get(subtype, ["", 64])
	if constants != null and String(rec[0]) != "":
		return constants.geti(String(rec[0]), int(rec[1]))
	return int(rec[1])


static func cell_of(x: int, y: int) -> Vector2i:
	return Vector2i((x >> 9) & 127, (y >> 9) & 127)


func _ground_tint(x: int, y: int) -> int:
	if Phys.is_water(world, x, y):
		return TINT_WATER
	var c := cell_of(x, y)
	var r: int = int(world.relief_byte(c.x, c.y))
	if r > 0xd4:
		return TINT_BURN_ORANGE
	if r > 0xc8:
		return TINT_BURN_YELLOW
	if r > 0x7f:
		return TINT_BURN_RED
	return TINT_LAND


# --- CREATE, FUN_0050f270 ----------------------------------------------------
#
# (tx, ty) the frozen target, (sx, sy) where the shaman stood when she cast —
# the impact copies the shot's START into `+0x57` (0x4c1f7e).
func cast(owner: int, tx: int, ty: int, sx: int, sy: int) -> Dictionary:
	var t := {"id": _next_id, "order": ThingOrder.stamp(), "owner": owner, "x": tx & 0xffff, "y": ty & 0xffff,
		"z": Phys.ground_at(world, tx, ty), "life": LIFE, "phase": 0,
		"speed": SPEED, "home": HOME_TURNS, "hx": tx & 0xffff, "hy": ty & 0xffff,
		"sx": sx & 0xffff, "sy": sy & 0xffff, "segs": [], "sound": false}
	_next_id += 1
	t["aim"] = rand() & 7                                  # 0x50f2d9
	t["heading"] = rand() & 0x7ff                          # 0x50f32f
	var water := Phys.is_water(world, tx, ty)
	var px: int = t["x"]
	var py: int = t["y"]
	var pz: int = int(t["z"]) + COLUMN_Z
	for i in range(SEGMENTS):
		px = (px + (rand() & JITTER_MASK) - JITTER_BIAS) & 0xffff
		py = (py + (rand() & JITTER_MASK) - JITTER_BIAS) & 0xffff
		pz -= SEG_DZ
		(t["segs"] as Array).append({"x": px, "y": py, "z": pz,
			"tint": TINT_WATER if water else TINT_LAND,
			"scale": 0x200 / (i + 1),                      # 512 .. 32
			"frame": (frame - i) & 15})
	list.append(t)
	events.append({"kind": "tornado_new", "tornado": t})
	if trace:
		print("TORNADO_CAST id=%d owner=%d target=(%.1f,%.1f) caster=(%.1f,%.1f)" % [
			int(t["id"]), owner, tx / 512.0, ty / 512.0, sx / 512.0, sy / 512.0])
	return t


# --- THE TURN ----------------------------------------------------------------
func is_busy() -> bool:
	return not list.is_empty() or not victims.is_empty() or not branches.is_empty() \
		or not insects.is_empty()


# Everything since the last turn, the cast's own `tornado_new` included — a
# cast lands between turns, so clearing at the top would drop it.
#
# THE PASS, turn_order.md §1/§5: the funnel and the people it carries are all on
# the one live list, newest first. So a carried person NEWER than the tornado
# thinks before it (and sees the funnel where it stood last turn), one OLDER
# thinks after it (and sees it where it stands now). And a person the funnel
# picks up on this very think is stepped this turn only if he is older than
# the funnel — he sits later in the walk, so his first state-24 think
# (FUN_004d8e40) follows at once; a younger one has already had his turn and
# starts next turn (`_enqueue`). One queue, sorted by descending creation
# serial, replaces the old "all funnels, then all victims".
var _queue: Array = []      # [{order, t | p}] still to think this turn, newest first
var _qpos := 0
# A test seam: with `log_order` on, every think of the pass is appended to
# `order_log` (the funnel or the person), in the order it ran.
var log_order := false
var order_log: Array = []


func turn() -> Array:
	if not pass_open:
		begin_pass()
	_run_to(-1)                    # whatever the interleaved walk has not reached
	pass_open = false
	_queue = []
	var out := events
	events = []
	return out


# THE INTERLEAVED WALK (turn_order.md §1, §5). The engine has ONE live list:
# the funnel thinks at its place in it, and a person OLDER than the funnel (later
# on the list) who it picks up has his only think of the turn AFTER, as state 24
# - he never takes his ordinary think too. `People.turn` walks the same list
# newest first, so it calls `run_until(order)` before each person: every funnel
# and victim think newer than him has run by then. `begin_pass` opens the walk,
# `turn()` finishes it. With no walk open (tests, a funnel cast after the
# people), `turn()` opens and runs the whole pass at once, as before.
var pass_open := false


func begin_pass() -> void:
	frame += 1
	if not latched.is_empty():
		_release_latched()
	_queue = []
	_qpos = 0
	for t in list:
		_queue.append({"order": int(t.get("order", 0)), "t": t})
	if people != null:
		for p in victims:
			_queue.append({"order": int(p.get("order", 0)), "p": p})
	for b in branches:
		_queue.append({"order": int(b.get("order", 0)), "b": b})
	for b in insects:
		_queue.append({"order": int(b.get("order", 0)), "bug": b})
	# Newest first. The sort must be STABLE-in-effect for equal serials
	# (hand-built test records carry no order): funnels stay before victims,
	# the old behaviour - so the key carries the original index.
	for i in range(_queue.size()):
		_queue[i]["i"] = i
	_queue.sort_custom(func(a, b):
		if int(a["order"]) != int(b["order"]):
			return int(a["order"]) > int(b["order"])
		return int(a["i"]) < int(b["i"]))
	pass_open = true


# Run every queued think NEWER than `order` (-1: all that remain).
func run_until(order: int) -> void:
	if pass_open:
		_run_to(order)


func _run_to(order: int) -> void:
	while _qpos < _queue.size() and int(_queue[_qpos]["order"]) > order:
		var it: Dictionary = _queue[_qpos]
		_qpos += 1
		if it.has("t"):
			if list.has(it["t"]):
				if log_order:
					order_log.append(it["t"])
				_think(it["t"])
		elif it.has("b"):
			if branches.has(it["b"]):
				_branch_turn(it["b"])
		elif it.has("bug"):
			if insects.has(it["bug"]):
				_insect_turn(it["bug"])
		else:
			if log_order:
				order_log.append(it["p"])
			_victim_think(it["p"])


# A person the funnel just took. Older than the funnel -> later on the list ->
# thinks this turn, right after the funnel (insert in sorted position among the
# not-yet-run entries). Younger -> already ran this turn -> next turn.
func _enqueue(p: Dictionary, t: Dictionary) -> void:
	var o := int(p.get("order", 0))
	if o > int(t.get("order", 0)):
		return
	var i := _qpos
	while i < _queue.size() and int(_queue[i]["order"]) > o:
		i += 1
	_queue.insert(i, {"order": o, "p": p})


func _think(t: Dictionary) -> void:                          # FUN_0050f490
	t["life"] = int(t["life"]) - 1
	if int(t["home"]) > 0:
		t["home"] = int(t["home"]) - 1
	if trace and (int(t["life"]) % 10 == 0 or int(t["life"]) < 2):
		print("TORNADO_POS id=%d owner=%d age=%d phase=%d pos=(%.2f,%.2f) from_cast=%.2f home=%d" % [
			int(t["id"]), int(t["owner"]), LIFE - int(t["life"]) if int(t["phase"]) == 0 else LIFE + LINGER - int(t["life"]),
			int(t["phase"]), int(t["x"]) / 512.0, int(t["y"]) / 512.0,
			Vector2(float(int(t["x"]) - int(t["hx"])), float(int(t["y"]) - int(t["hy"]))).length() / 512.0,
			int(t["home"])])
	if int(t["life"]) == 0 and int(t["phase"]) != 0:
		_end(t)
		return
	if not bool(t["sound"]):
		t["sound"] = true
		events.append({"kind": "sound_loop", "tornado": t, "id": SND_WHIRLWIND})
	# Move: 120 units along the heading, then sit on the ground.
	var m := Phys.move(int(t["x"]), int(t["y"]), int(t["heading"]), int(t["speed"]))
	t["x"] = m.x
	t["y"] = m.y
	t["z"] = Phys.ground_at(world, m.x, m.y)
	var segs: Array = t["segs"]
	var px: int = t["x"]
	var py: int = t["y"]
	var pz: int = int(t["z"]) + COLUMN_Z
	if int(t["phase"]) != 0:
		if int(t["life"]) < 12:
			events.append({"kind": "sound_stop", "tornado": t, "id": SND_WHIRLWIND})
		pz = int(t["z"]) + (int(t["life"]) - 8) * SEG_DZ   # the column sinks
	for i in range(segs.size()):
		px = (px + (rand() & JITTER_MASK) - JITTER_BIAS) & 0xffff
		py = (py + (rand() & JITTER_MASK) - JITTER_BIAS) & 0xffff
		pz -= SEG_DZ
		var s: Dictionary = segs[i]
		s["x"] = px
		s["y"] = py
		s["z"] = pz
		if i + 1 < segs.size():
			s["tint"] = int((segs[i + 1] as Dictionary)["tint"])   # climbs a segment a turn
	if not segs.is_empty():
		(segs[segs.size() - 1] as Dictionary)["tint"] = _ground_tint(px, py)
	t["foot"] = Vector3i(px, py, pz)
	if int(t["phase"]) == 0:
		if trace:
			var fc := cell_of(px, py)
			var on: int = int(buildings.tornado_target_at(fc.x, fc.y)) \
				if buildings != null and buildings.has_method("tornado_target_at") else -1
			print("TORNADO_FOOT id=%d age=%d foot=(%d,%d) centre=(%d,%d) bldg=%d" % [
				int(t["id"]), LIFE - int(t["life"]), fc.x, fc.y,
				(int(t["x"]) >> 9) & 127, (int(t["y"]) >> 9) & 127, on])
		_scan(t, cell_of(px, py))
	elif not segs.is_empty():
		segs.remove_at(0)                                   # lose the TOP segment
	# The base splash, every turn of both phases (effect 43). Its own tint rule
	# never yields yellow or orange — red, blue or brown only (0x51379a).
	var water := Phys.is_water(world, px, py)
	var c := cell_of(px, py)
	var burnt: bool = int(world.relief_byte(c.x, c.y)) > 0x7f
	events.append({"kind": "splash", "tornado": t, "x": px, "y": py,
		"z": Phys.ground_at(world, px, py),
		"tint": TINT_WATER if water else (TINT_BURN_RED if burnt else TINT_LAND),
		"water": water})
	_reaim(t)
	if int(t["life"]) == 0:
		_end(t)


func _reaim(t: Dictionary) -> void:                           # 0x50fc61
	t["aim"] = int(t["aim"]) - 1
	if int(t["aim"]) > 0:
		return
	if int(t["home"]) != 0:
		t["aim"] = rand() & 7
		var a := Phys.bearing(Phys.s16(int(t["hx"]) - int(t["x"])),
			Phys.s16(int(t["hy"]) - int(t["y"])))
		t["heading"] = (a + (rand() % HOME_SPREAD) - HOME_HALF) & 0x7ff
	else:
		t["aim"] = rand() & 0x1f
		var a2 := Phys.bearing(Phys.s16(int(t["x"]) - int(t["sx"])),
			Phys.s16(int(t["y"]) - int(t["sy"])))
		t["heading"] = (a2 + (rand() % FLEE_SPREAD) - FLEE_HALF) & 0x7ff


func _end(t: Dictionary) -> void:                             # 0x50fe2c
	if int(t["life"]) != 0:
		return
	t["life"] = LINGER
	var old := int(t["phase"])
	t["phase"] = old + 1
	if old != 0:
		list.erase(t)
		events.append({"kind": "tornado_gone", "tornado": t})
		if trace:
			print("TORNADO_END id=%d owner=%d pos=(%.2f,%.2f) from_cast=%.2f" % [
				int(t["id"]), int(t["owner"]), int(t["x"]) / 512.0, int(t["y"]) / 512.0,
				Vector2(float(int(t["x"]) - int(t["hx"])), float(int(t["y"]) - int(t["hy"]))).length() / 512.0])


# --- THE ONE-CELL SCAN, phase 0 ----------------------------------------------
func _scan(t: Dictionary, c: Vector2i) -> void:
	if people != null:
		for p in people.on_map_at(c.x, c.y).duplicate():
			_person_case(t, p)
	if swarm_bugs.is_valid():
		for b in swarm_bugs.call():
			if ((int(b["x"]) >> 9) & 127) == c.x and ((int(b["y"]) >> 9) & 127) == c.y:
				_insect_case(t, b)
	if buildings != null and buildings.has_method("tornado_target_at"):
		var bid: int = int(buildings.tornado_target_at(c.x, c.y))
		if bid >= 0:
			_building_case(t, bid)
	if construction != null and construction.tree_wood(c.x, c.y) > 0:
		_tree_case(t, c)
	# PLANT_1 / PLANT_2 (scenery 7, 8): `else if (s <= 8) FUN_004ef180(t)` -
	# deleted outright, no roll (tornado.md 2.4).
	# WOOD_PILE (0xb): `if (!live(t[+0x91])) { t[+0x91] = T; +0x10 |= 0x400 }`
	# - no roll; the pile's own state-4 think does the carrying.
	if piles != null:
		for pid in piles.piles_on(c):
			piles.capture(int(pid), int(t["id"]), Phys.ground_at(world, c.x * 512 + 256, c.y * 512 + 256) if world != null else 0)
	if construction != null and construction.get("plants") is Dictionary \
			and (construction.get("plants") as Dictionary).has(c):
		construction.eat_plant(c)


func _person_case(t: Dictionary, p: Dictionary) -> void:     # 0x50f6d9..0x50f7be
	if bool(p.get("dead", false)):
		return
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		return                                     # marked +0x93|=2, not taken
	if int(p["subtype"]) == Person.M_PERSON_ANGEL:
		return
	if (int(p.get("flags3", 0)) & Person.FLAG3_SHIELDED) != 0:
		return
	if int(p["state"]) == STATE_WHIRLWIND:
		return
	var left := _eject_first(p)
	if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
		return
	_take_from_slide(p)
	people.set_state(p, STATE_WHIRLWIND)
	if not victims.has(p):
		victims.append(p)
		_enqueue(p, t)
	# The enter's common prologue rolls a walking speed — one RNG draw — and
	# then the carry counter starts at rand & 7 (0x4d2899, 0x4d2d1a).
	rand()
	p["ww_n"] = rand() & 7
	p["ww_by"] = int(t["id"])
	p["airborne"] = true
	p["thrown"] = false
	p["px"] = int(p.get("px", int(p["gx"]) * 512 + 256))
	p["py"] = int(p.get("py", int(p["gy"]) * 512 + 256))
	p["pz"] = Phys.ground_at(world, int(p["px"]), int(p["py"]))
	p["vx"] = 0
	p["vy"] = 0
	p["vz"] = 0
	var sid := SND_INTO_WWIND
	if int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
		sid = SND_SCREAM if int(p["owner"]) == 0 else SND_ESCREAM
	events.append({"kind": "pickup", "person": p, "tornado": t, "sound": sid,
		"left": left})


# INSIDE A BUILDING, HE IS PUT OUT FIRST (0x50f71b..0x50f74e, tornado.md 2.2):
# `if (P[+0x0c] & 0x800000) FUN_00407490(thing(cell_at(P.pos)[+8] & 0x3ff), P)`
# — before the lock test, so a locked man is put out and then left. The
# people on the map with that bit are a guard tower's man (FUN_004d80e0 mode
# 0 keeps him on the cell, FROZEN) and a vehicle yard's worker (mode 3).
# FUN_00407490 clears his slot only when this building holds him, and its
# mode 1 (0x4d81b8..0x4d821f) clears FROZEN and the inside bit and drops him
# to the ground WHERE HE STANDS (guard-tower.md 8). Ours used to carry the
# tower's man off with his tower record still on him: simulated where the
# funnel threw him, drawn on top of the tower he had left, unpickable and
# unreachable for the rest of the level. Returns "tower" / "inside" when he
# was put out (Main undoes the render half: the tower pose, a yard's claim),
# "" when not.
func _eject_first(p: Dictionary) -> String:
	if (int(p.get("flags", 0)) & FLAG_IN_BUILDING) == 0 or buildings == null:
		return ""
	var cx := int(p.get("gx", 0)) & 127
	var cy := int(p.get("gy", 0)) & 127
	if p.has("px") and p.has("py"):
		cx = (int(p["px"]) >> 9) & 127
		cy = (int(p["py"]) >> 9) & 127
	var bid: int = int(buildings.building_on_cell(cx, cy))
	if bid < 0 or not buildings.eject_person(bid, p):
		return ""
	var was_tower := p.has("tower")
	var keep_x = p.get("px")
	var keep_y = p.get("py")
	if was_tower:
		TowerOccupant.vacate(p, people)
	if keep_x != null and keep_y != null:
		p["px"] = int(keep_x)
		p["py"] = int(keep_y)
	p["flags"] = int(p.get("flags", 0)) & ~(FLAG_FROZEN | FLAG_IN_BUILDING)
	return "tower" if was_tower else "inside"


# Case 7 on a Swarm insect (effect 0x1b) whose `+0x2d` is below 4 — every one
# the swarm is steering (0x50f7f4..0x50f82c): `+0x2d = (rng & 3) + 4` and
# `+0x74` = the funnel. The swarm's own steering skips it from then on (its
# switch at 0x510af5 has cases 0..3 only), and its think FUN_00510cb0 rides the
# spiral (insect_think). An insect older than the funnel thinks this turn,
# right after it, as a person does (_enqueue).
func _insect_case(t: Dictionary, b: Dictionary) -> void:
	if int(b["sub"]) >= INSECT_CARRIED or bool(b.get("gone", false)):
		return
	b["sub"] = (rand() & 3) + INSECT_CARRIED
	b["carrier"] = int(t["id"])
	if not insects.has(b):
		insects.append(b)
		var o := int(b.get("order", 0))
		if o < int(t.get("order", 0)):
			var i := _qpos
			while i < _queue.size() and int(_queue[i]["order"]) > o:
				i += 1
			_queue.insert(i, {"order": o, "bug": b})


# FUN_00510cb0, a Swarm insect's own think (effect think case 0x1b, 0x50aec8),
# DECODED:
#
#     c = +0x2d;
#     if (c >= 4) {
#         T = live(+0x74);                       // type != 0 and not dying
#         if (c != 0x17 && T) { pos = +0x3d; FUN_0049bcf0(T, &pos, c - 3);
#                               +0x2d++; relink(pos); return; }
#         +0x2d = 0;                             // back to the swarm: wander
#     }
#
# Taken at 4..7, it climbs spiral steps 1..4 up to 19 and drops at 23 (0x17)
# with NO throw: from the top of the spiral it wanders back on the swarm's
# steering, sinking 35 a turn (Insects.settle_z).
static func insect_think(b: Dictionary, carrier: Dictionary, rnd: Callable) -> void:
	var c := int(b["sub"])
	if c < INSECT_CARRIED:
		return
	if c != INSECT_DROP and not carrier.is_empty():
		var p := Phys.spiral(int(carrier["x"]), int(carrier["y"]), int(carrier["z"]),
			int(b["z"]), c - 3, int(rnd.call()))
		b["x"] = Phys.s16(p.x)
		b["y"] = Phys.s16(p.y)
		b["z"] = p.z
		b["sub"] = (c + 1) & 0xff
		return
	b["sub"] = 0


func _insect_turn(b: Dictionary) -> void:
	if bool(b.get("gone", false)):
		insects.erase(b)
		return
	insect_think(b, _find(int(b.get("carrier", -1))), Callable(self, "rand"))
	if int(b["sub"]) < INSECT_CARRIED:
		insects.erase(b)


func _building_case(t: Dictionary, bid: int) -> void:        # 0x50f835..0x50f91e
	if not buildings.tornado_can_hit(bid):
		return                                     # typerec flag 0x8000: stone
	if (rand() & 7) >= BLDG_ROLL:
		return
	var r: Dictionary = buildings.tornado_hit(bid, int(t["owner"]))
	if r.is_empty():
		return
	r["kind"] = "building_hit"
	r["tornado"] = t
	r["id"] = bid
	if trace:
		print("TORNADO_HIT id=%d age=%d bldg=%d hp=%d/%d stage=%d->%d destroyed=%s" % [
			int(t["id"]), LIFE - int(t["life"]), bid, int(r.get("hp", -1)),
			int(r.get("max_hp", -1)), int(r.get("old_stage", -1)), int(r.get("stage", -1)),
			str(bool(r.get("destroyed", false)))])
	events.append(r)


func _tree_case(t: Dictionary, c: Vector2i) -> void:         # 0x50f923..0x50fa1d
	if (rand() & 7) >= TREE_ROLL:
		return
	var w: int = construction.tree_wood(c.x, c.y)
	var branch := w >= TREE_HIT
	if branch:
		# FUN_004ed8a0(7, 0x39, 0xff, &tree.pos), then BRANCH_BREAK, `+0x72` =
		# the funnel and airborne (0x50f97d..0x50f9a9). The create puts it on
		# the ground at the tree (0x50a0be); a scenery thing stands on its
		# cell's centre.
		var b := make_branch(world, c.x * 512 + 256, c.y * 512 + 256, int(t["id"]))
		b["order"] = ThingOrder.stamp()
		b["id"] = _next_id
		_next_id += 1
		branches.append(b)
		events.append({"kind": "branch_new", "branch": b, "cell": c})
	# FUN_004a79f0(tree, -100, -1): below 100 the tree goes and a DORMANT tree
	# (scenery 0x11, TREEn_DORMANT_TIME) takes its place — player -1, so the
	# computer tribe's 5/8 never applies (construction.md 3.9). The model
	# follows through Construction.on_tree_wood, as for every chopper.
	construction.tree_delta(c, -TREE_HIT, -1)
	var left: int = construction.tree_wood(c.x, c.y)
	events.append({"kind": "tree_hit", "tornado": t, "cell": c, "wood": left,
		"branch": branch, "gone": left <= 0})


# --- THE BRANCH, effect 57 -----------------------------------------------------
# The create (0x50a0be): z = the ground, model 0x2c, sprites 1584.. (anim 0x26:
# nine frames, step 4 = one per drawn frame, mode 1 looping — 1584 lies past
# the run table at 0x4eea00, so the stepper only wraps it), and the generic
# create zeroed the rest: carry counter `+0x2d` 0, movement class 0, `+0x0c`
# 0. The tornado then links it (`+0x72`) and marks it airborne.
static func make_branch(w, x: int, y: int, follow: int) -> Dictionary:
	return {"x": x & 0xffff, "y": y & 0xffff,
		"z": Phys.ground_at(w, x & 0xffff, y & 0xffff) if w != null else 0,
		"vx": 0, "vy": 0, "vz": 0, "follow": follow, "step": 0, "air": true,
		"held": false, "pre": false, "phys": false, "frame": false, "e6d00": true}


# OURS (the Ascension Hurricane, sim/HurricaneSpell.gd): a branch torn off a
# tree by wind rather than by a funnel — the same effect-57 record and the same
# branch_think, but with no funnel to carry it (`follow` -1): it starts already
# THROWN (the carry's pre-step and physics flags, as DebrisFlight.carry sets on
# release) along bearing `a` at `speed` with lift `up`, and lands as any branch.
func throw_branch(x: int, y: int, a: int, speed: int, up: int) -> Dictionary:
	var b := make_branch(world, x, y, -1)
	b["order"] = ThingOrder.stamp()
	b["id"] = _next_id
	_next_id += 1
	var v := Phys.impulse(world, x & 0xffff, y & 0xffff, speed, a & 0x7ff) if world != null \
		else Vector2i.ZERO
	b["vx"] = v.x
	b["vy"] = v.y
	b["vz"] = up
	b["pre"] = true
	b["phys"] = true
	branches.append(b)
	return b


# FUN_00513930, one turn of a branch (`carrier`: the followed funnel, {} once it
# is gone; `s`: the RNG stream). DECODED, held to the engine by `branch_turns`:
#
#     if (+0x10 & 0x400) {                       // airborne
#         if (+0x72 && !FUN_004a8220(b, +0x72)) +0x72 = 0;   // the throw
#         FUN_004e6d00(b);                        // ALWAYS, as a wood pile's
#         if (!(+0x10 & 0x400)) FUN_004edcf0(b);  // landed: destroyed
#     }
#
# FUN_004e6d00 is the person physics; on a thing with no route (`+0x63` 0, so
# its tail FUN_004eadc0 returns at once) and movement class 0 it computes what
# FUN_004e7a80 does (DebrisFlight.step): two moves a turn once thrown, because
# nothing clears the throw's 0x2000. Its landing (0x4e7324..0x4e7403) makes a
# DUST PUFF, effect 7/3, at the point after the pre-step, on land and water
# alike (the fall damage it also deals lands on the branch's own `+0x6e`, and
# the landing sound needs `+0x6e > 0`, so neither shows). Returns {} while it
# flies, else {"x", "y", "z", "dust": Vector2i} — the branch is gone.
static func branch_think(w, b: Dictionary, carrier: Dictionary, s: Dictionary) -> Dictionary:
	if not bool(b["air"]):
		return {"x": int(b["x"]), "y": int(b["y"]), "z": int(b["z"]),
			"dust": Vector2i(-1, -1)}
	if int(b["follow"]) >= 0:
		if not DebrisFlight.carry(w, b, carrier, s):
			b["follow"] = -1
	b.erase("touch")
	DebrisFlight.step(w, b)
	if bool(b["air"]):
		return {}
	var tp: Vector2i = b.get("touch", Vector2i(int(b["x"]), int(b["y"])))
	return {"x": int(b["x"]), "y": int(b["y"]), "z": int(b["z"]), "dust": tp}


func _branch_turn(b: Dictionary) -> void:
	var carrier := _find(int(b["follow"])) if int(b["follow"]) >= 0 else {}
	var s := {"seed": seed}
	var r := branch_think(world, b, carrier, s)
	seed = int(s["seed"])
	if r.is_empty():
		events.append({"kind": "branch_move", "branch": b})
		return
	branches.erase(b)
	var d: Vector2i = r["dust"]
	events.append({"kind": "branch_gone", "branch": b, "dust": d,
		"z": Phys.ground_at(world, d.x & 0xffff, d.y & 0xffff) if world != null else 0})


# --- THE VICTIMS: state 0x18 and the flight ------------------------------------
# The live tornado with this id, {} once it is gone — what a carried thing's
# `+0x9f` link resolves to (the debris follow, sim/DebrisFlight.gd).
func find(id: int) -> Dictionary:
	return _find(id)


func _find(id: int) -> Dictionary:
	for t in list:
		if int(t["id"]) == id:
			return t
	return {}


func _victim_think(p: Dictionary) -> void:
	if people == null:
		return
	if bool(p.get("dead", false)):
		victims.erase(p)
		return
	if not victims.has(p):
		return
	if bool(p.get("fly_late", false)):
		p.erase("fly_late")       # thrown by a thing older than him: next turn
		return
	if int(p["state"]) == STATE_WHIRLWIND:
		_carried_turn(p)
	elif bool(p.get("thrown", false)):
		_flight_turn(p)
	else:
		victims.erase(p)          # something else took him (a death, a spell)


func _carried_turn(p: Dictionary) -> void:                   # FUN_004d8e40
	var t := _find(int(p.get("ww_by", -1)))
	if not t.is_empty():
		var n := int(p["ww_n"]) + 1
		p["ww_n"] = n
		if n < SPIRAL_STEPS and int(t["phase"]) == 0:
			_spiral(p, t, n)
			return
	# RELEASE: a random bearing at ~192 (slope-scaled), 230 up.
	var a := rand() & 0x7ff
	p["vx"] = 0
	p["vy"] = 0
	var v := Phys.impulse(world, int(p["px"]), int(p["py"]), THROW_SPEED, a)
	p["vx"] = v.x
	p["vy"] = v.y
	p["vz"] = THROW_UP
	p["thrown"] = true
	WalkCast.drop_drawn(p)       # drawn from px/py from here (Main._draw_fighter / _draw_tossed)
	p["airborne"] = true
	# 0x4d8ee3 sets 0x2000 here too, but this is the victim's OWN think, whose
	# foot (0x4d3cf0) clears it the same turn: no other gate ever sees it.
	if not t.is_empty():
		p["last_hit_by"] = int(t["owner"])         # +0xb0: the kill is the caster's
	p.erase("ww_by")
	people.set_state(p, Person.idle_state(int(p["subtype"])))
	p["flags"] = int(p["flags"]) | Person.FLAG_DYING    # 0x80000: under physics
	events.append({"kind": "release", "person": p})


# FUN_0049bcf0(carrier, pos, n): up a spiral round the funnel.
func _spiral(p: Dictionary, t: Dictionary, n: int) -> void:
	var s := Phys.spiral(int(t["x"]), int(t["y"]), int(t["z"]), int(p["pz"]), n, rand())
	p["px"] = s.x
	p["py"] = s.y
	p["pz"] = s.z
	var c := cell_of(int(p["px"]), int(p["py"]))
	if c != Vector2i(int(p["gx"]), int(p["gy"])):
		people.move_to(p, c.x, c.y)


func _flight_turn(p: Dictionary) -> void:
	var blocks := Callable()
	if buildings != null and buildings.has_method("blocks_cell"):
		blocks = func(cx: int, cy: int) -> bool: return bool(buildings.blocks_cell(cx, cy))
	var ev: Dictionary = Phys.thrown_turn(world, p, walk_speed(int(p["subtype"])), blocks)
	var c := cell_of(int(p["px"]), int(p["py"]))
	if c != Vector2i(int(p["gx"]), int(p["gy"])):
		people.move_to(p, c.x, c.y)
	# The take-off cry (0x4e75db..0x4e760d): the SHAMAN screams on her first
	# airborne turn whatever her speed — 0x1a for your own, 0x89 for anyone
	# else's; everyone else says 0xc4 only above an upward speed of 0x5a.
	# The shaman's arm was missing, so a Blasted shaman flew in silence.
	if bool(ev.get("takeoff", false)):
		if int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
			events.append({"kind": "sound", "person": p,
				"id": SND_SCREAM if int(p["owner"]) == 0 else SND_ESCREAM})
		elif int(p["vz"]) > 0x5a:
			events.append({"kind": "sound", "person": p, "id": SND_INTO_AIR})
	if bool(ev["landed"]):
		if bool(ev["fall_damage"]):
			people.damage(p, _fall_damage(), Person.OWNER_NONE, true)
		var snd := -1
		if bool(ev.get("oof", false)) and int(p["health"]) > 0:
			if int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
				snd = SND_GRUNT
			elif int(p["subtype"]) != Person.M_PERSON_WILD:
				snd = SND_LAND_OOF
		events.append({"kind": "land", "person": p, "sound": snd,
			"water": bool(ev["water"]), "damage": bool(ev["fall_damage"])})
	if bool(ev["settled"]):
		# FUN_004e9160: control is back — the default state, and the health
		# check runs again from the next turn (death waits until now).
		p["thrown"] = false
		p["airborne"] = false
		p["flags"] = int(p["flags"]) & ~Person.FLAG_DYING
		p["vx"] = 0
		p["vy"] = 0
		p["vz"] = 0
		victims.erase(p)
		# 0x4e9293: "stunned in flight" (+0x10 & 0x2000) — the hurt animation,
		# the bit cleared, and he stays in state 0x1a (the 64-turn run goes on).
		p.erase("stun_flight")
		events.append({"kind": "settle", "person": p})
		# FUN_004e9160's tail: a struck firewarrior's pending return fire
		# (sim/FireWarriors.gd `landed`, combat.md §13.3).
		if on_settle.is_valid():
			on_settle.call(p)


# ONE thrown bit, ONE physics (`+0x0c & 0x80000`, FUN_004e6d00 at 0x4d32d6).
# Ours has two drivers for it: this victim list and MoverPass's slide down bad
# ground. A person knocked or picked up WHILE sliding is this list's from here,
# with the velocity and height he already has. Left marked `mv_slide`, both
# moved him every turn, and once the flight had handed him back (Main drops
# px/py/pz) the slide went on reading a position that was gone: a script error
# a turn, and a man stuck under physics (a Volcano on a crowded slope).
static func _take_from_slide(p: Dictionary) -> void:
	p.erase("mv_slide")
	p.erase("mv_fall")


# Something else threw this person (the Blast shockwave, sim/Shockwave.gd):
# velocities are already set; the flight, the landing and its fall damage are
# the same thrown-person turn (FUN_004e6d00's 0x80000 branch) the tornado's
# own victims fly with.
#
# `by_order` is the thrower's creation serial (sim/ThingOrder.gd): a person
# YOUNGER than the shockwave has already had this turn's think, so his flight
# starts next turn; an older one flies at once (turn_order.md §5). -1 = unknown
# (the old behaviour: fly now).
func launch(p: Dictionary, owner: int, by_order := -1) -> void:
	if int(p["state"]) == STATE_WHIRLWIND:
		return                                     # the funnel has him
	if Angel.moves_itself(p):
		return       # an angel / its carried victim: Angel.gd flies them (knockback_recovery.md 7)
	if (int(p.get("flags", 0)) & FLAG_FROZEN) != 0:
		_latch(p, owner)
		return
	_take_from_slide(p)
	p["thrown"] = true
	WalkCast.drop_drawn(p)       # drawn from px/py from here (Main._draw_fighter / _draw_tossed)
	p["flags"] = int(p["flags"]) | Person.FLAG_KNOCKED     # +0x0c |= 0x2000 (0x50b490 ...)
	# NOT airborne: he is still standing. `airborne` is the engine's "was in
	# the air last turn" (set only by the in-air branch of the thrown step),
	# and setting it here made the very first step read as a LANDING —
	# Feedback, 2026-10-05: a Blasted brave "just teleported to another location".
	if owner != Person.OWNER_NONE:
		p["last_hit_by"] = owner
	# A STUNNED person (Firestorm's shockwave, sim/Shockwave.gd) keeps state
	# 0x1a through the flight and the landing (FUN_004e9160's 0x2000 exit).
	# A firewarrior with RETURN FIRE armed (FireWarriors.arm_return_fire, which
	# runs before the knock) keeps his state: the engine's default-state reset
	# lives in FUN_004e9160's landing tail, which the return-fire arm SKIPS when
	# its test fails (combat.md 13.3) — FireWarriors.landed does the reset in
	# the cases that reach it (`rf_keep`).
	if p.has("rf_pending"):
		p["rf_keep"] = true
	elif int(p["state"]) != Person.idle_state(int(p["subtype"])) \
			and int(p["state"]) != Person.STATE_STUNNED \
			and (int(p["flags"]) & Person.FLAG_LOCKED) == 0:
		# A LOCKED person (the magical prison's inmate, state 0x2a, +0x0c &
		# 0x100000) keeps his state through the flight and the landing:
		# FUN_004e9160 does the default-state reset "unless LOCKED"
		# (knockback_recovery.md section 1, prison.md section 4). She leaves
		# 0x2a only when the prison falls. The area loops do NOT skip her for
		# +0x0c & 0x10000 ("not a target" is read only by the target pickers):
		# DECODED, oracle shockwave_locked (prison.md section 2).
		people.set_state(p, Person.idle_state(int(p["subtype"])))
	p["flags"] = int(p["flags"]) | Person.FLAG_DYING
	if not victims.has(p):
		victims.append(p)
		if pass_open:
			# The interleaved walk is already open (people.turn ran it): the new
			# victim joins its queue at his place, as turn() would have put him.
			var o := int(p.get("order", 0))
			var i := _qpos
			while i < _queue.size() and int(_queue[i]["order"]) > o:
				i += 1
			_queue.insert(i, {"order": o, "p": p})
		if by_order >= 0 and int(p.get("order", 0)) > by_order:
			p["fly_late"] = true       # already thought this turn: first step next turn


# A KNOCK ON A FROZEN PERSON IS LATCHED, NOT FLOWN (DECODED 2026-10-25,
# docs/engine/guard-tower.md §5.6). The shockwave (FUN_0050b740, 0x50b92c..
# 0x50ba05), the fireball and Lightning only OR `+0x0c |= 0x2000 | 0x80000` and
# ADD the impulse to +0x49/+0x4b/+0x4d; the one routine that moves a thrown
# person is the person physics FUN_004e6d00 (flight 0x4e7980, landing, get-up
# FUN_004e9160 — reached from nowhere else), and its FIRST test is
# `test ch, 0x40 ; jne return` (0x4e6d14): `+0x0c & 0x4000`, FROZEN. A guard
# tower's man carries that bit for as long as he is up there (FUN_004d80e0
# mode 0, 0x4d811f), so a Blast hurts him and leaves him ON HIS TOWER, with the
# knock bits and the velocity held. Ours used to fly him five cells off while
# leaving the tower record on him — drawn on the tower, simulated on the hill,
# until he came down at the sim's cell ("he disappeared, then reappeared on the
# cliff next to it").
#
# While latched (`+0x0c & 0x80000` held — nothing outside the physics clears
# it): the scan gate FUN_004d44e0 refuses him (Combat._gate_view) and the death
# check FUN_004d43a0 returns before the health test (0x4d43e4, our FLAG_DYING).
# His state is untouched (the knock writes none). When FUN_00407490 ->
# FUN_004d80e0 mode 1 puts him out (0x4d81d2 clears 0x4000; +0x49.. are not
# touched), the physics runs on his next think with the held velocity: he
# flies from where the exit left him (`_release_latched`).
const FLAG_FROZEN := 0x4000        # +0x0c, FUN_004e6d00's early-out (0x4e6d14)
const FLAG_IN_BUILDING := 0x800000  # +0x0c, inside a building (Buildings.FLAG_IN_BUILDING)


func _latch(p: Dictionary, owner: int) -> void:
	p["flags"] = int(p["flags"]) | Person.FLAG_KNOCKED | Person.FLAG_DYING
	p["knock_latched"] = true
	if owner != Person.OWNER_NONE:
		p["last_hit_by"] = owner
	if not latched.has(p):
		latched.append(p)


static func is_latched(p: Dictionary) -> bool:
	return bool(p.get("knock_latched", false))


# Each pass, before the queue is built: a latched person who is no longer
# FROZEN (put out of his building) flies now on the velocity he has held; one
# who died or left the roster is dropped.
func _release_latched() -> void:
	for p in latched.duplicate():
		if bool(p.get("dead", false)) or (people != null and not people.list.has(p)):
			latched.erase(p)
			continue
		if (int(p.get("flags", 0)) & FLAG_FROZEN) != 0:
			continue
		latched.erase(p)
		p.erase("knock_latched")
		# The 0x2000 pulse went at the foot of his next think (0x4d3cf0), so
		# no pre-step: only the 0x80000 flight runs.
		p.erase("prestep")
		if not p.has("px"):
			p["px"] = int(p["gx"]) * 512 + 256
			p["py"] = int(p["gy"]) * 512 + 256
		p.erase("pz")                 # mode 1: z back to the ground (0x4d8200)
		if world != null:
			p["pz"] = Phys.ground_at(world, int(p["px"]), int(p["py"]))
		launch(p, int(p.get("last_hit_by", Person.OWNER_NONE)))


# WHAT A THROW DOES TO A PERSON'S ORDERS — nothing (DECODED 2026-10-21,
# docs/engine/decodes/knockback_recovery.md). The shockwave (FUN_0050b740)
# only ORs +0x0c |= 0x2000 | 0x80000 and adds an impulse: it never touches the
# command queue (+0x8b..+0x9b) or the state, and the person think keeps running
# his state handler under physics. When control comes back FUN_004e9160 puts
# him into his type's DEFAULT state (IDLE 10) through the ordinary leave/enter,
# and IDLE's handler (FUN_00432590) carries on with whatever command is still
# queued — so a Blasted brave who was walking, chopping or building gets up and
# GOES BACK TO IT; only one with no command goes idle (17 -> 19, a standing
# slot). Ours dropped `ordered` on the knock and again on the landing, so every
# Blasted worker stood where he landed for good (2026-10-21: "he lands
# then stands there not moving ... the AI must be off").
#
# on_thrown: Main's "knock"/"release" handling. The flight pose only.
static func on_thrown(p: Dictionary) -> void:
	# A latched (FROZEN) victim never left the ground: FUN_004d3ea0 with
	# 0x80000 set and `+0x10 & 0x400` clear is ROLL (0x4d3f0c..0x4d3f1d).
	p["fanim"] = "roll" if is_latched(p) else "fly"


# settle_person: Main's "settle" handling. Returns true when the person still holds
# a walk order that Main must re-plan from where he landed (the engine's IDLE
# re-routes the queued command from his current position). Idle's own slot
# shuffle (`order_idle`) is not a command: the re-entry into IDLE releases the
# slot (FUN_004d2740 -> FUN_004d47d0) and he looks for a new one. A STUNNED
# lander keeps his 64-turn run (the 0x2000 exit) and is not walked.
static func settle_person(p: Dictionary) -> bool:
	p["fanim"] = settle_pose(p)
	p["tx"] = int(p["gx"])
	p["ty"] = int(p["gy"])
	p["t"] = 1.0
	if int(p.get("state", 0)) == Person.STATE_STUNNED or bool(p.get("order_idle", false)):
		p["ordered"] = false
		return false
	return bool(p.get("ordered", false))


# The pose a person takes when control comes back (FUN_004e9160 -> FUN_004d3ea0,
# docs/engine/spells.md "Which animation that is"). A stunned person lands
# STILL STUNNED (the 0x2000 early exit skips the default-state re-entry), and
# FUN_004d3ea0 then picks the animation for his STATE: state 0x1a is action
# 0x19, the FLEE run (anim 156..160 for brave..firewarrior, wild man 1, shaman
# 26) — not a hurt or roll pose. Everyone else settles to the idle pose ("").
static func settle_pose(p: Dictionary) -> String:
	return "flee" if int(p.get("state", 0)) == Person.STATE_STUNNED else ""


# May Main hand this person back to the cell glide (erase px/py/pz)? Main
# does so from event handlers - "settle" (control regained) and the vehicle
# "unload" - that drain AFTER the turn which queued them. A Blast or a
# tornado scan in that same turn may already have taken him again, and the
# stale event then erased the point the flight reads every turn
# (`_flight_turn`/`thrown_turn` 'px'/'pz' SCRIPT ERRORs: a brave unloaded
# from a balloon the turn a Blast threw him, level-12 soak). The engine never
# drops a person's +0x3c point; ours is only dropped when he is a walker.
static func hands_back_to_glide(p: Dictionary) -> bool:
	return not is_airborne(p)


# For the renderer: is this person under the tornado's control at all?
static func is_airborne(p: Dictionary) -> bool:
	return int(p.get("state", 0)) == STATE_WHIRLWIND or bool(p.get("thrown", false))
