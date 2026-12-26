extends RefCounted
#
# SACRIFICE — an ASCENSION spell (CLAUDE.md rule 5). OURS, not a decode: the
# original has no such spell, so every number here is a DESIGN CONSTANT, named
# and explained where it is declared. It changes what the sim computes, so it is
# a RULE: `allowed(rules)` refuses it outside an Ascension-rules game and no
# Faithful path calls in.
#
# THE SPELL, in one paragraph. Cast on the caster's own shaman (a cast aimed at
# any other cell snaps to her; Main refuses it when she is not alive on the
# map). Every FRIENDLY person of her tribe within GATHER_R of her is gathered —
# the nearest MAX_SACRIFICED of them. For FLOW_TURNS turns each gathered person
# feeds mana to her (the streams are the renderer's: render/SacrificeVfx.gd
# reads the record and draws them, the shaman is lifted into the air). Then, on
# BLAST_AT, in this order: the gathered people die, the blast hurts every
# ENEMY person and building around her, and she dies too. Her death and every
# sacrificed person's go through the game's NORMAL death path — they are dealt
# their own health as damage (People.damage, shield ignored, as the force-lose
# branch's People.kill_all_of does) and their next think enters the death
# state: the corpse, the statistics, and for her the mana transfer and the
# reincarnation (Main._person_died) all run as for any shaman killed in battle.
# NO MANA IS REFUNDED: the sacrificed feed only the explosion.
#
# The tribe's last follower is never sacrificed (KEEP_FOLLOWERS): with none left
# the level is lost outright and there is nobody to be reborn among.
#
# If she dies (or is taken off the map) while the streams still flow the spell
# FIZZLES: nobody is sacrificed, nothing explodes (event `sacrifice_abort`).
#
# INVULNERABLE FROM THE CAST TO THE BLAST: the spell cannot be stopped. `guard`
# marks her with `sac_guard`, which People.damage (every damage path, melee and
# falls that ignore a shield included), People._die_bit (the fire / area kill
# bit) and People.drowns all honour, and with the ordinary Magical Shield bit
# (FLAG3_SHIELDED) so the paths that already respect a shield (the Blast's
# shockwave and knock, the tornado and hurricane, lightning, hypnotism) leave her
# alone too. `release` lifts both at the blast (just before her own death, which
# is the normal path) or on a fizzle. The fizzle is therefore only a safety net
# (the level ending, a force-lose, her removal from the map).
#
# THE NUMBERS. It is a very powerful spell: she gives her own life and her
# followers' lives for it, and it should be devastating. People carry (rolled at
# 75-100% of constant.dat's LIFE) about 1000 health (brave; the compiled table
# says 1400), 1800 (warrior), 2000 (shaman); a building's hit points are its wood (a
# small hut 300, a guard tower a few hundred; one load of wood is 100). Let n be
# the people actually sacrificed (still alive at the blast), capped at
# MAX_SACRIFICED:
#
#     radius  = RADIUS_BASE + RADIUS_PER * n         (5 .. 12 cells)
#     person  = DAMAGE_BASE + DAMAGE_PER * n         (1500 .. 7500)
#     building= BLDG_BASE + BLDG_PER * n             (300 .. 2300 wood)
#
# each scaled by distance d from her: full out to FALLOFF_START percent of the
# radius, then linearly down to EDGE_PCT percent at the rim. With nobody
# sacrificed it is already lethal near her: 1500 kills a brave (1000) within the
# inner 3 cells and a small hut (300 wood) goes in the core, while a brave at the
# rim of its 5 cells is only half-hurt. Five sacrificed (radius 6.8 cells, 3000
# to a person, 800 wood to a building) wipe out every brave and most warriors in
# the area and the huts and towers with them; ten (8.5 cells, 4500, 1300 wood)
# flatten most of what is inside, and the cap of twenty is a 12-cell, 7500-point
# blast that leaves nothing standing near her. Distances
# use the engine's own cheap norm (max + min*3/8) in position units, 512 a cell.
#
# BUILDINGS take their damage through the game's own path, never directly: the
# blast adds to each enemy building's DAMAGE ACCUMULATOR (Buildings.blast_hit,
# the Blast's own route, +0x9e) in the same units the Blast uses, `wood *
# threshold / 100` (a wood load costs the type's threshold, 2000). Buildings.turn
# then converts it a load at a time (_damage_turn), changing the building's
# stage, shaking it, burning it down or collapsing it, and EJECTING its
# occupants on the stage change exactly as under a Blast or Lightning hit; it
# can never be left housing someone in a part-built stage.
#
# Integer, engine units, wrap-safe through Phys.s16, on the fixed game turn
# (rule 4). No random numbers at all: the gather order is (distance, then the
# person's cell and arrival order), so a replay is exact.
#
# NOT MODELLED: knock-back of the enemies (the blast hurts, it does not throw),
# and the spell in a saved game (no spell effect is saved yet — as Hurricane).

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const CastGuard = preload("res://sim/CastGuard.gd")

const NAME := "sacrifice"
# The registry's figures (sim/SacrificeCustomSpell.gd). OURS.
const COST := 700000          # mana units of 1,000,000: dearer than Meteor (600k), a heavy spell
const INCANT_SPELL_ID := 13   # the Angel of Death's incantation: the gravest voice we have

# --- GATHERING AND THE THREE STAGES (turns are the game's 12 a second) --------
const GATHER_R := 3584        # 7 cells: whom she can call
const MAX_SACRIFICED := 20    # the cap on people gathered (and on the scaling)
const KEEP_FOLLOWERS := 1     # followers the spell always leaves the tribe (see cast)
const FLOW_TURNS := 24        # one person's stream: 2 s from him to her
const STAGGER_TURNS := 24     # the streams start spread over the first 2 s
const BLAST_AT := 48          # turn of the blast: STAGGER + FLOW, 4 s after the cast
# THE STAGES: named beats of the cast, for the renderer and for any shaman clip
# (Main.SAC_STAGE_BANKS maps each to an animation bank; sim never reads them).
#   charge  turns 0 .. FLOAT_FROM-1     she stands, arms up in power-up (1.5 s), streams begin
#   float   turns FLOAT_FROM .. CAST_FROM-1   she rises and hovers (2 s)
#   cast    turns CAST_FROM .. BLAST_AT-1     the short two-handed beat (0.5 s), then the blast
const STAGE_CHARGE := "charge"
const STAGE_FLOAT := "float"
const STAGE_CAST := "cast"
const FLOAT_FROM := 18        # 1.5 s of standing charge (the charge clip plays through)
const CAST_FROM := 42         # the last 6 turns (0.5 s) are the cast beat

# THE SHAMAN CLIPS' PHASE (0..1) for each stage, driven by the sim age, so the
# model's one-shot clips land on the beats: the CHARGE clip plays once over the
# charge stage and the FLOAT stage HOLDS its last pose (phase 1); the CAST clip
# runs from CAST_FROM so that the BLAST turn lands on its thrust, CAST_THRUST of
# the way in (the clip winds up, thrusts both arms out about 45% in, then
# settles; she dies at the blast so the recovery is never drawn).
const CAST_THRUST := 0.45

static func clip_phase(age_turns: float) -> float:
	if age_turns < float(FLOAT_FROM):
		return clampf(age_turns / float(FLOAT_FROM), 0.0, 1.0)
	if age_turns < float(CAST_FROM):
		return 1.0
	return clampf(CAST_THRUST * (age_turns - float(CAST_FROM)) / float(BLAST_AT - CAST_FROM),
		0.0, CAST_THRUST)


static func stage_at(age_turns: int) -> String:
	if age_turns >= CAST_FROM:
		return STAGE_CAST
	if age_turns >= FLOAT_FROM:
		return STAGE_FLOAT
	return STAGE_CHARGE

# --- THE BLAST ----------------------------------------------------------------
const RADIUS_BASE := 2560     # 5 cells with nobody sacrificed
const RADIUS_PER := 180       # a third of a cell per person: 12 cells at the cap
const DAMAGE_BASE := 1500     # to a person at the core, nobody sacrificed: a brave dies
const DAMAGE_PER := 300
const BLDG_BASE := 300        # wood: a small hut
const BLDG_PER := 100
const FALLOFF_START := 60     # percent of the radius with full damage
const EDGE_PCT := 50          # percent of the damage left at the very rim
const THRESHOLD_FALLBACK := 2000   # a wood load's accumulator cost if the type table is absent

var world = null
var people = null             # sim/People.gd
var buildings = null          # sim/Buildings.gd
var list: Array = []          # live spells (one per cast; Main allows one at a time per tribe)
var events: Array = []
var _next_id := 1


static func allowed(rules: String) -> bool:
	return rules == "ascension"


func is_busy() -> bool:
	return not list.is_empty()


# --- the pure rules (held by tests) ------------------------------------------

static func sacrificed(n: int) -> int:
	return clampi(n, 0, MAX_SACRIFICED)


static func radius_for(n: int) -> int:
	return RADIUS_BASE + RADIUS_PER * sacrificed(n)


static func damage_for(n: int) -> int:
	return DAMAGE_BASE + DAMAGE_PER * sacrificed(n)


static func bldg_damage_for(n: int) -> int:
	return BLDG_BASE + BLDG_PER * sacrificed(n)


# `full` scaled by how far `d` is inside `radius`: all of it to FALLOFF_START of
# the way out, EDGE_PCT percent at the rim, a straight line between.
static func scaled(full: int, d: int, radius: int) -> int:
	var start := radius * FALLOFF_START / 100
	if d <= start:
		return full
	var span := maxi(1, radius - start)
	var pct := 100 - (100 - EDGE_PCT) * mini(d - start, span) / span
	return full * pct / 100


static func dist(dx: int, dy: int) -> int:
	var ax := absi(dx)
	var ay := absi(dy)
	return maxi(ax, ay) + mini(ax, ay) * 3 / 8


# Can this person be sacrificed by `owner`'s shaman `shaman`? Friends of her
# TRIBE only (not allies), on the map and on their feet: never a wild man, an
# angel, a ghost copy, another shaman, someone aboard a vehicle or carried.
static func gatherable(p: Dictionary, owner: int, shaman: Dictionary) -> bool:
	if is_same(p, shaman) or bool(p.get("dead", false)):
		return false
	if int(p.get("owner", Person.OWNER_NONE)) != owner:
		return false
	var st := int(p.get("subtype", 0))
	if st == Person.M_PERSON_NONE or st == Person.M_PERSON_WILD \
			or st == Person.M_PERSON_ANGEL or st == Person.M_PERSON_MEDICINE_MAN:
		return false
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		return false
	if int(p.get("held", 0)) != 0 or int(p.get("veh", 0)) != 0:
		return false
	return int(p.get("health", 0)) > 0 and int(p.get("state", 0)) != Person.STATE_DEATH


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


# --- the cast -----------------------------------------------------------------

# THE ENTRY POINT. `shaman` is the caster's own shaman (the cell the player
# clicked is irrelevant: Main snaps the cast to her). Returns the record, or an
# empty Dictionary when she cannot cast (no gather happens).
func cast(owner: int, shaman: Dictionary) -> Dictionary:
	if not shaman_ready(shaman):
		return {}
	var c := point_of(shaman)
	var found: Array = []
	var rc := (GATHER_R >> 9) + 1
	var cx := (c.x >> 9) & 127
	var cy := (c.y >> 9) & 127
	if people != null:
		var order := 0
		for dy in range(-rc, rc + 1):
			for dx in range(-rc, rc + 1):
				for p in people.on_map_at(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy)):
					order += 1
					if not gatherable(p, owner, shaman):
						continue
					var q := point_of(p)
					var d := dist(Phys.s16(q.x - c.x), Phys.s16(q.y - c.y))
					if d <= GATHER_R:
						found.append([d, order, p])
	found.sort_custom(func(a, b) -> bool:
		return int(a[0]) < int(b[0]) or (int(a[0]) == int(b[0]) and int(a[1]) < int(b[1])))
	var victims: Array = []
	# The tribe is never wiped by its own spell: an army with no follower left
	# (and so no one to be reborn among) is a lost level, so the farthest of the
	# gathered is spared if every follower the tribe owns was in reach.
	var followers: int = (people.count(owner) - 1) if people != null else found.size()
	var n := mini(mini(found.size(), MAX_SACRIFICED), maxi(0, followers - KEEP_FOLLOWERS))
	for k in range(n):
		victims.append({"p": found[k][2], "start": k * STAGGER_TURNS / maxi(1, n)})
	guard(shaman)
	var h := {"id": _next_id, "owner": owner, "shaman": shaman, "x": c.x, "y": c.y,
		"age": 0, "victims": victims, "n0": n, "done": false}
	_next_id += 1
	list.append(h)
	events.append({"kind": "sacrifice_new", "spell": h})
	return h


# The invulnerability (see the header): on from the cast, off at the blast. The
# mechanism is shared with Shockwave (sim/CastGuard.gd).
static func guard(sh: Dictionary) -> void:
	CastGuard.guard(sh)


static func release(sh: Dictionary) -> void:
	CastGuard.release(sh)


# Drop every live spell's guard (a level reset, a quit): Main calls this.
func release_all() -> void:
	for h in list:
		release(h["shaman"])


func take_new() -> Array:
	var out: Array = []
	var keep: Array = []
	for e in events:
		(out if String(e.get("kind", "")) == "sacrifice_new" else keep).append(e)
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
		release(sh)
		list.erase(h)
		events.append({"kind": "sacrifice_abort", "spell": h})
		return
	h["age"] = int(h["age"]) + 1
	var c := point_of(sh)
	h["x"] = c.x
	h["y"] = c.y
	if int(h["age"]) >= BLAST_AT:
		_blast(h)
		list.erase(h)


# People still alive and in the record: the sacrificed.
static func living(h: Dictionary) -> Array:
	var out: Array = []
	for v in h["victims"]:
		var p: Dictionary = v["p"]
		if not bool(p.get("dead", false)) and int(p.get("health", 0)) > 0:
			out.append(p)
	return out


# The normal death path: the person is dealt his own health as damage, shield
# and bloodlust cleared first (People.kill_all_of's way), and his own next think
# enters the death state — `_die`, the "death" event, Main._person_died.
func _kill(p: Dictionary) -> void:
	p["flags3"] = int(p.get("flags3", 0)) & ~(Person.FLAG3_SHIELDED | Person.FLAG3_BLOODLUST)
	people.damage(p, int(p["health"]), Person.OWNER_NONE, true)


func _blast(h: Dictionary) -> void:
	var owner := int(h["owner"])
	var gone := living(h)
	var n := gone.size()
	var radius := radius_for(n)
	var full := damage_for(n)
	var bfull := bldg_damage_for(n)
	var x := int(h["x"])
	var y := int(h["y"])
	# 1. The sacrificed die (their death events follow on their own thinks).
	for p in gone:
		_kill(p)
	# 2. The blast: enemy people...
	var hurt: Array = []
	var rc := (radius >> 9) + 1
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	for dy in range(-rc, rc + 1):
		for dx in range(-rc, rc + 1):
			for p in people.on_map_at(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy)):
				if not _enemy_person(p, owner):
					continue
				var q := point_of(p)
				var d := dist(Phys.s16(q.x - x), Phys.s16(q.y - y))
				if d > radius:
					continue
				var dmg: int = people.damage(p, scaled(full, d, radius), owner)
				hurt.append({"person": p, "damage": dmg})
	# ...and enemy buildings, through the engine's own damage accumulator.
	var hits: Array = []
	if buildings != null:
		var ids: Array = buildings.items.keys()
		ids.sort()
		for id in ids:
			var b: Dictionary = buildings.items[id]
			var bo := int(b.get("owner", -1))
			if bo < 0 or bo > 3 or bo == owner or (people != null and people.allied(owner, bo)):
				continue
			if not buildings.struck(int(id)):
				continue
			var d := dist(Phys.s16(int(b["gx"]) * 512 + 256 - x), Phys.s16(int(b["gy"]) * 512 + 256 - y))
			if d > radius:
				continue
			var thr: int = buildings.types.damage_threshold(int(b["subtype"])) if buildings.types != null else 0
			if thr <= 0:
				thr = THRESHOLD_FALLBACK
			var accum := scaled(bfull, d, radius) * thr / 100
			buildings.blast_hit(int(id), accum, owner)      # +0x9e, as FUN_00409200
			buildings.mark_bend(int(id), Vector2i((x >> 9) & 127, (y >> 9) & 127))
			hits.append({"id": int(id), "accum": accum})
	# 3. She dies, by the same road (her guard lifted first).
	release(h["shaman"])
	_kill(h["shaman"])
	h["done"] = true
	events.append({"kind": "sacrifice_blast", "spell": h, "n": n, "radius": radius,
		"damage": full, "x": x, "y": y, "hurt": hurt, "building_hits": hits})

# An enemy person: owned by another tribe that is not the caster's ally. Angels
# are spared (10,000 life, they are the Angel of Death's own creature) and so
# are the unowned wild men.
func _enemy_person(p: Dictionary, owner: int) -> bool:
	var po := int(p.get("owner", Person.OWNER_NONE))
	if po == Person.OWNER_NONE or po == owner or bool(p.get("dead", false)):
		return false
	if int(p.get("subtype", 0)) == Person.M_PERSON_ANGEL:
		return false
	return not (people != null and people.allied(owner, po))
