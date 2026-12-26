extends RefCounted
#
# SHOCKWAVE — an ASCENSION spell (CLAUDE.md rule 5). OURS, not a decode: the
# original has no such spell, so every number here is a DESIGN CONSTANT, named
# and explained where it is declared. It changes what the sim computes, so it is
# a RULE: Main refuses it outside an Ascension-rules game and no Faithful path
# calls in.
#
# THE SPELL. "She lifts, then slams her staff on the ground, creating a blast
# wave that pushes everyone away from her in a circle: push everyone and slight
# damage, useful for escaping." Cast on the caster's own shaman (a cast aimed at
# any other cell snaps to her; Main refuses it when she is not alive on the map).
# For SLAM_AT turns she winds up (the renderer lifts her a little, the baked
# `shock_cast` clip plays); on turn SLAM_AT, the exact turn the clip's staff
# reaches the ground (see SLAM_ROW), the wave fires:
#
#   * EVERY person within RADIUS of her is pushed away from her, enemies, allies,
#     her own tribe and the wild men alike, but not her. Not pushed: a person
#     under a Magical Shield (the game's own rule for every shockwave), an
#     angel (flies itself), someone aboard a vehicle or held in a building or
#     an angel's claw, and the dead.
#   * THE PUSH IS THE GAME'S OWN. It calls Shockwave._knock, the Blast
#     shockwave's knock (sim/Shockwave.gd, DECODED: an impulse away from the
#     centre `lateral * (R - d) / R`, `vz += up * (R - d) / R`, the person
#     marked thrown and handed to Tornado.launch). So the people tumble through
#     the same flight, land, take the landing damage (a fall at vz <= -200
#     hurts, FALL_OUT_OF_WW_DAMAGE), and are DROWNED when thrown into water, all
#     in sim/Tornado.gd and sim/EnginePhysics.gd, exactly as from a Blast. Only
#     the three numbers differ: R, lateral and up are ours (below).
#   * The falloff is therefore LINEAR to nothing at the rim: full strength at
#     her feet, half at half the radius, none at RADIUS.
#   * SLIGHT DIRECT DAMAGE on top, to ENEMIES only (people not of her tribe, not
#     allied, not wild): DAMAGE_CORE at her feet down to DAMAGE_EDGE_PCT percent
#     of it at the rim, through People.damage (the normal path: the shield is
#     respected, a kill goes through the person's own think). Friends take no
#     direct damage (DAMAGE_FRIENDS = false): they are thrown, and the landing
#     may hurt them, which is the price of a push.
#   * BUILDINGS are not touched or moved.
#
# INVULNERABLE FROM THE CAST TO END_AT: sim/CastGuard.gd, Sacrifice's guard. If
# she dies or leaves the map first the spell FIZZLES (nothing is pushed).
#
# THE NUMBERS (pick-and-explain; tuned against the Blast, whose knock throws a
# brave about 1.6 cells at 2.5 cells radius):
#
#     RADIUS    2816 units = 5.5 cells   the reach of the wave (Blast's knock R is 2.5)
#     LATERAL   192                      the engine's horizontal speed clamp
#                                        (EnginePhysics.MC_MAX_H): at her feet
#                                        a person leaves at the fastest a man can
#     UP        224                      vz: ~14 turns in the air (gravity 32),
#                                        landing at vz -224, which is past the
#                                        -200 fall-damage line, so a man
#                                        thrown at her feet lands hurt
#     DAMAGE    90 -> 27                 about a tenth of a brave's ~1000 life at
#                                        her feet: slight, never a kill by itself
#
# Integer, engine units, wrap-safe through Phys.s16, on the fixed game turn
# (rule 4). No random numbers: the scan order is the grid's, so a replay is exact.
#
# NOT MODELLED: the push of vehicles (boats, balloons) and of buildings; the
# spell in a saved game (no spell effect is saved yet — as Hurricane).

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Angel = preload("res://sim/Angel.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const CastGuard = preload("res://sim/CastGuard.gd")

const NAME := "shockwave"
# The registry's figures (sim/ShockwaveCustomSpell.gd). OURS.
const COST := 250000          # mana units of 1,000,000: half a Hurricane, an escape tool
const INCANT_SPELL_ID := 2    # the Blast's incantation

# --- THE TIMELINE (turns are the game's 12 a second) ---------------------------
# The baked clip `shock_cast` (ascension_data/units/shaman_<tribe>_clips.json,
# banks 209+tribe) is 24 sampled rows, 5 fps, one-shot, 23 intervals. Rendering
# the rows (tools/blender/render_vat_pose.py) and reading the VAT: rows 3..7 the
# staff is raised overhead (top of the model at 1.37 m), rows 8..11 it swings
# forward and down (the lowest vertex stays at the ground, -0.003 .. -0.024 m),
# and on row 12 the staff is buried (lowest vertex -0.334 m, the whole body
# sunk into the crouch) and stays there to row 17; rows 18..23 she rises. The
# tip first reaches y = 0 at row 11.07, so SLAM_ROW is 11.1: the blast is
# anchored to THAT PHASE of the clip, not to a guess at the time.
const CLIP_ROWS := 23         # intervals in the clip (24 rows)
const CLIP_FPS := 5.0         # the clip's own rate
const TURNS_PER_S := 12.0
const SLAM_ROW := 11.1        # the clip row at which the staff meets the ground
const SLAM_PHASE := SLAM_ROW / float(CLIP_ROWS)      # 0.4826
const SLAM_AT := 27           # the blast turn: 2.25 s of wind-up (the clip's natural 26.6)
const END_AT := 51            # the spell ends (guard lifted) as she stands back up: rows ~21
const RISE_END := 18          # she has risen fully by this turn
const DROP_FROM := 21         # and drops hard from here to the slam

const STAGE_WINDUP := "windup"
const STAGE_SLAM := "slam"

# THE SHAMAN CLIP'S PHASE (0..1), driven by the sim age: the wind-up is played
# at the pace that lands SLAM_PHASE on SLAM_AT exactly; after the slam the clip
# runs at its own natural rate (rows per turn = CLIP_FPS / TURNS_PER_S).
static func clip_phase(age_turns: float) -> float:
	if age_turns < float(SLAM_AT):
		return clampf(SLAM_PHASE * age_turns / float(SLAM_AT), 0.0, SLAM_PHASE)
	return clampf(SLAM_PHASE + (age_turns - float(SLAM_AT)) * CLIP_FPS
		/ TURNS_PER_S / float(CLIP_ROWS), SLAM_PHASE, 1.0)


static func stage_at(age_turns: int) -> String:
	return STAGE_SLAM if age_turns >= SLAM_AT else STAGE_WINDUP


# Her lift as a fraction (0..1) of the renderer's LIFT_HEIGHT: a smoothstep up
# over the first RISE_END turns, hold, then a quadratic (accelerating) drop that
# reaches the ground exactly on SLAM_AT. Zero from the slam on.
static func lift_frac(age_turns: float) -> float:
	if age_turns >= float(SLAM_AT) or age_turns <= 0.0:
		return 0.0
	var e := clampf(age_turns / float(RISE_END), 0.0, 1.0)
	e = e * e * (3.0 - 2.0 * e)
	if age_turns > float(DROP_FROM):
		var k := (age_turns - float(DROP_FROM)) / float(SLAM_AT - DROP_FROM)
		e *= 1.0 - k * k
	return e

# --- THE WAVE ------------------------------------------------------------------
const RADIUS := 2816          # units (512 a cell): 5.5 cells
const LATERAL := 192          # horizontal impulse at her feet (the engine's clamp)
const UP := 224               # vertical impulse at her feet
const DAMAGE_CORE := 90       # direct damage to an enemy at her feet
const DAMAGE_EDGE_PCT := 30   # percent of it left at the rim
const DAMAGE_FRIENDS := false # friends are pushed, not hurt

var world = null
var people = null             # sim/People.gd
var shock = null              # sim/Shockwave.gd: the Blast's knock, borrowed (its tornado)
var list: Array = []          # live spells (Main allows one at a time)
var events: Array = []
var _next_id := 1


static func allowed(rules: String) -> bool:
	return rules == "ascension"


func is_busy() -> bool:
	return not list.is_empty()


# --- the pure rules (held by tests) --------------------------------------------

# Push strength at distance `d` (the engine's FUN_004503f0 norm), per cent of the
# full impulse: the Blast knock's `(R - d) / R`, d clamped to R.
static func strength_pct(d: int) -> int:
	return 100 * (RADIUS - clampi(d, 0, RADIUS)) / RADIUS


# Direct damage at distance `d`: DAMAGE_CORE at her feet to DAMAGE_EDGE_PCT of it
# at the rim, a straight line.
static func damage_at(d: int) -> int:
	var dd := clampi(d, 0, RADIUS)
	var pct := 100 - (100 - DAMAGE_EDGE_PCT) * dd / RADIUS
	return DAMAGE_CORE * pct / 100


static func point_of(p: Dictionary) -> Vector2i:
	return Vector2i(int(p.get("px", int(p["gx"]) * 512 + 256)) & 0xffff,
		int(p.get("py", int(p["gy"]) * 512 + 256)) & 0xffff)


# Is the shaman able to cast it: alive, on the map, not already dying?
static func shaman_ready(sh) -> bool:
	if sh == null or not (sh is Dictionary):
		return false
	var d: Dictionary = sh
	if bool(d.get("dead", false)) or int(d.get("veh", 0)) != 0:
		return false
	if int(d.get("subtype", 0)) != Person.M_PERSON_MEDICINE_MAN:
		return false
	return int(d.get("health", 0)) > 0 and int(d.get("state", 0)) != Person.STATE_DEATH


# Can the wave push this person? Everyone but the caster, the dead, the shielded,
# angels, people aboard a vehicle or held.
static func pushable(p: Dictionary, caster: Dictionary) -> bool:
	if is_same(p, caster) or bool(p.get("dead", false)):
		return false
	if int(p.get("subtype", 0)) == Person.M_PERSON_NONE:
		return false
	if int(p.get("health", 0)) <= 0 or int(p.get("state", 0)) == Person.STATE_DEATH:
		return false
	if int(p.get("held", 0)) != 0 or int(p.get("veh", 0)) != 0 or Angel.moves_itself(p):
		return false
	return (int(p.get("flags3", 0)) & Person.FLAG3_SHIELDED) == 0


# --- the cast ------------------------------------------------------------------

# THE ENTRY POINT. `shaman` is the caster's own shaman. Returns the record, or an
# empty Dictionary when she cannot cast.
func cast(owner: int, shaman: Dictionary) -> Dictionary:
	if not shaman_ready(shaman):
		return {}
	var c := point_of(shaman)
	CastGuard.guard(shaman)
	var h := {"id": _next_id, "owner": owner, "shaman": shaman, "x": c.x, "y": c.y,
		"age": 0, "done": false}
	_next_id += 1
	list.append(h)
	events.append({"kind": "shockwave_new", "spell": h})
	return h


# Drop every live spell's guard (a level reset, a quit): Main calls this.
func release_all() -> void:
	for h in list:
		CastGuard.release(h["shaman"])


func take_new() -> Array:
	var out: Array = []
	var keep: Array = []
	for e in events:
		(out if String(e.get("kind", "")) == "shockwave_new" else keep).append(e)
	events = keep
	return out


func turn() -> Array:
	for h in list.duplicate():
		_think(h)
	var out := events
	events = []
	return out


func _think(h: Dictionary) -> void:
	var sh: Dictionary = h["shaman"]
	if not shaman_ready(sh):
		CastGuard.release(sh)
		list.erase(h)
		events.append({"kind": "shockwave_abort", "spell": h})
		return
	h["age"] = int(h["age"]) + 1
	var c := point_of(sh)
	h["x"] = c.x
	h["y"] = c.y
	if int(h["age"]) == SLAM_AT:
		_slam(h)
	if int(h["age"]) >= END_AT:
		CastGuard.release(sh)
		list.erase(h)
		events.append({"kind": "shockwave_end", "spell": h})


# An enemy for the direct damage: another tribe that is not the caster's ally;
# the wild (unowned) are friends of everyone, as in the Blast shockwave.
func _enemy(p: Dictionary, owner: int) -> bool:
	var po := int(p.get("owner", Person.OWNER_NONE))
	if po == Person.OWNER_NONE or po == owner:
		return false
	return not (people != null and people.allied(owner, po))


func _slam(h: Dictionary) -> void:
	var owner := int(h["owner"])
	var x := int(h["x"])
	var y := int(h["y"])
	var caster: Dictionary = h["shaman"]
	var rc := (RADIUS >> 9) + 1
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	var pushed: Array = []
	var hurt: Array = []
	var sw := {"order": -1, "x": x, "y": y, "owner": owner, "R": RADIUS,
		"up": UP, "lateral": LATERAL}
	if people != null and shock != null:
		shock.world = world
		for dy in range(-rc, rc + 1):
			for dx in range(-rc, rc + 1):
				# a copy: a push moves the person to another cell's list mid-scan
				for p in people.on_map_at(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy)).duplicate():
					if not pushable(p, caster):
						continue
					var q := point_of(p)
					var d: int = SpellRange.distance(q.x, q.y, x, y)
					if d > RADIUS:
						continue
					# The Blast's own knock. Its event is ours to report (below), so
					# the borrowed shockwave's list is left as it was.
					var saved: Array = shock.events
					shock.events = []
					shock._knock(sw, p)
					shock.events = saved
					pushed.append(p)
					var dmg := 0
					if DAMAGE_FRIENDS or _enemy(p, owner):
						dmg = people.damage(p, damage_at(d), owner)
						if dmg > 0:
							hurt.append({"person": p, "damage": dmg})
	h["done"] = true
	events.append({"kind": "shockwave_slam", "spell": h, "x": x, "y": y, "radius": RADIUS,
		"pushed": pushed, "hurt": hurt})
