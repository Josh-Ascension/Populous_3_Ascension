extends RefCounted
#
# METEOR — the Ascension custom spell (sim/MeteorStrike.gd, OURS). The crater's
# shape, the burn and its cooling, the impact's notices (kill core, shockwave,
# shatter, ignition), the fires, the timing, determinism, and the rules gate
# that keeps it out of every Faithful game. run_tests.gd's test_meteor hands
# itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const MeteorStrike = preload("res://sim/MeteorStrike.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Shockwave = preload("res://sim/Shockwave.gd")
const Spells = preload("res://sim/Spells.gd")
const MeteorVfx = preload("res://render/MeteorVfx.gd")

const CX := 64
const CY := 64


func run(t) -> void:
	print("\n[meteor: crater, burn, impact notices, fires, timing, determinism, rules gate]")
	_profile(t)
	_timing(t)
	_crater(t)
	_sea(t)
	_burn_and_cool(t)
	_impact_notices(t)
	_kill_radius(t)
	_shock_reach(t)
	_fires(t)
	_determinism(t)
	_rules_gate(t)
	_prewarm_orb(t)


func _flat(h: int):
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = h
	return w


# Run one meteor to (and including) turn `n`; returns every turn's fx/notices.
func _run(w, m, n: int) -> Array:
	var lg: Array = []
	for i in range(n):
		m.turn(w)
		lg.append({"fx": m.fx.duplicate(true), "notices": m.notices.duplicate(true),
			"shake": m.shake_amp})
	return lg


func _profile(t) -> void:
	t.eq(MeteorStrike.profile(0), -MeteorStrike.CRATER_DEPTH, "profile: the full depth at the centre")
	t.eq(MeteorStrike.profile(MeteorStrike.CRATER_R), MeteorStrike.RIM_HEIGHT,
		"profile: the rim's height at the lip")
	t.eq(MeteorStrike.profile(MeteorStrike.RIM_OUTER), 0, "profile: nothing at the rim's outer edge")
	var prev := MeteorStrike.profile(MeteorStrike.CRATER_R)
	var mono := true
	for d in range(MeteorStrike.CRATER_R, MeteorStrike.RIM_OUTER + 1, 16):
		var v := MeteorStrike.profile(d)
		if v > prev:
			mono = false
		prev = v
	t.check(mono, "profile: the rim falls away monotonically outside the lip")
	var bowl := true
	for d in range(0, MeteorStrike.RIM_INNER, 16):
		if MeteorStrike.profile(d + 16) < MeteorStrike.profile(d):
			bowl = false
	t.check(bowl, "profile: the bowl rises monotonically from the centre")


func _timing(t) -> void:
	var w = _flat(300)
	var m = MeteorStrike.new()
	m.cast(w, 0, CX, CY)
	var kinds: Array = m.fx.map(func(e): return String(e["kind"]))
	t.check(kinds.has("meteor_cast"), "cast: raises the render's meteor_cast")
	m.fx.clear()
	var impact_turn := -1
	var moved_early := false
	for i in range(1, MeteorStrike.FALL_TURNS + 3):
		m.turn(w)
		for e in m.fx:
			if String(e["kind"]) == "meteor_impact" and impact_turn < 0:
				impact_turn = i
		if impact_turn < 0 and w.get_alt(CX, CY) != 300:
			moved_early = true
	t.eq(impact_turn, MeteorStrike.FALL_TURNS, "impact lands on turn FALL_TURNS")
	t.check(not moved_early, "nothing moves the ground before the impact")
	# The fall rumbles before the impact; the impact shakes hardest.
	var w2 = _flat(300)
	var m2 = MeteorStrike.new()
	m2.cast(w2, 0, CX, CY)
	var lg := _run(w2, m2, MeteorStrike.FALL_TURNS + 4)
	t.eq(int(lg[0]["shake"]), 0, "no shake on the first turn of the fall")
	t.check(int(lg[MeteorStrike.FALL_TURNS - 2]["shake"]) > 0, "the fall's last turns rumble")
	t.eq(int(lg[MeteorStrike.FALL_TURNS - 1]["shake"]), MeteorStrike.IMPACT_SHAKE,
		"the impact turn asks for IMPACT_SHAKE")


func _crater(t) -> void:
	var w = _flat(500)
	var m = MeteorStrike.new()
	m.cast(w, 0, CX, CY)
	_run(w, m, MeteorStrike.FALL_TURNS)
	var tol := MeteorStrike.ROUGH / 2
	t.check(absi(w.get_alt(CX, CY) - (500 - MeteorStrike.CRATER_DEPTH)) <= tol,
		"crater: the centre is CRATER_DEPTH down (got %d)" % w.get_alt(CX, CY))
	var lip := MeteorStrike.CRATER_R / MeteorStrike.UNITS_PER_CELL
	for o in [Vector2i(lip, 0), Vector2i(-lip, 0), Vector2i(0, lip), Vector2i(0, -lip)]:
		var a: int = w.get_alt(CX + o.x, CY + o.y)
		t.check(absi(a - (500 + MeteorStrike.RIM_HEIGHT)) <= tol,
			"crater: the lip at %s stands RIM_HEIGHT up (got %d)" % [str(o), a])
	var far := MeteorStrike.RIM_OUTER / MeteorStrike.UNITS_PER_CELL
	var untouched := true
	for dy in range(-far - 2, far + 3):
		for dx in range(-far - 2, far + 3):
			if MeteorStrike.dist_units(dx, dy) >= MeteorStrike.RIM_OUTER \
					and w.get_alt(CX + dx, CY + dy) != 500:
				untouched = false
	t.check(untouched, "crater: nothing at or beyond RIM_OUTER moves")
	# Every written cell is the profile plus at most ROUGH/2 of rubble.
	var ok := true
	for dy in range(-far, far + 1):
		for dx in range(-far, far + 1):
			var d := MeteorStrike.dist_units(dx, dy)
			if d >= MeteorStrike.RIM_OUTER:
				continue
			var want := clampi(500 + MeteorStrike.profile(d), MeteorStrike.FLOOR_MIN, PopWorld.MAX_ALT)
			if absi(w.get_alt(CX + dx, CY + dy) - want) > tol:
				ok = false
	t.check(ok, "crater: every cell is the profile within the rubble")
	# Low land keeps a floor: a lava pit, never a new sea.
	var w2 = _flat(120)
	var m2 = MeteorStrike.new()
	m2.cast(w2, 0, CX, CY)
	_run(w2, m2, MeteorStrike.FALL_TURNS)
	t.check(w2.is_land(CX, CY), "crater: low land stays land at the floor")
	t.check(w2.get_alt(CX, CY) >= MeteorStrike.FLOOR_MIN, "crater: floored at FLOOR_MIN")
	# The crater wraps the torus like every other edit.
	var w3 = _flat(500)
	var m3 = MeteorStrike.new()
	m3.cast(w3, 0, 0, 0)
	_run(w3, m3, MeteorStrike.FALL_TURNS)
	t.check(absi(w3.get_alt(127, 0) - w3.get_alt(1, 0)) <= 2 * tol,
		"crater: symmetric across the torus seam")


func _sea(t) -> void:
	var w = _flat(0)
	var m = MeteorStrike.new()
	m.cast(w, 0, CX, CY)
	_run(w, m, MeteorStrike.FALL_TURNS + 2)
	var all_sea := true
	for i in range(PopWorld.CELLS):
		if w.alt[i] != 0:
			all_sea = false
	t.check(all_sea, "sea: a meteor into open sea digs no crater and raises no rim")


func _burn_and_cool(t) -> void:
	var w = _flat(400)
	var m = MeteorStrike.new()
	m.cast(w, 0, CX, CY)
	_run(w, m, MeteorStrike.FALL_TURNS)
	t.eq(w.get_burn(CX, CY), MeteorStrike.BURN_CENTRE, "burn: the centre is molten")
	var r := MeteorStrike.CRATER_R / MeteorStrike.UNITS_PER_CELL
	var bowl_hot := true
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			if MeteorStrike.dist_units(dx, dy) < MeteorStrike.CRATER_R \
					and w.get_burn(CX + dx, CY + dy) <= MeteorStrike.KILL_MIN:
				bowl_hot = false
	t.check(bowl_hot, "burn: the whole bowl is above the kill line")
	var ring_b: int = w.get_burn(CX + r, CY)          # d == CRATER_R
	t.check(ring_b >= 0x80 and ring_b <= MeteorStrike.KILL_MIN,
		"burn: the lip ring is charred, not lethal (got %d)" % ring_b)
	t.eq(w.get_burn(CX + 7, CY), 0, "burn: nothing beyond the charred ring")
	var scars0: int = w.scars.size()
	var turns := 0
	while m.is_busy() and turns < 1000:
		m.turn(w)
		turns += 1
	t.check(not m.is_busy(), "burn: the meteor ends")
	t.eq(turns, MeteorStrike.BURN_TURNS + MeteorStrike.COOL_TURNS + 1,
		"burn: it ends BURN + COOL turns after the impact")
	var cooled := true
	for dy in range(-8, 9):
		for dx in range(-8, 9):
			if w.get_burn(CX + dx, CY + dy) > 0x7f:
				cooled = false
	t.check(cooled, "burn: every cell has cooled out of the fire half")
	t.eq(w.scars.size(), scars0 + 1, "burn: the scar is handed to the DME registry")


func _impact_notices(t) -> void:
	var w = _flat(300)
	var m = MeteorStrike.new()
	m.cast(w, 2, CX, CY)
	var lg := _run(w, m, MeteorStrike.FALL_TURNS)
	var notes: Array = lg[MeteorStrike.FALL_TURNS - 1]["notices"]
	var kill := 0
	var kill_ok := true
	var shock = null
	var shatter = null
	var ignite = null
	for n in notes:
		match String(n["kind"]):
			"notify":
				kill += 1
				var dx := PopWorld.wrap_delta(CX, int(n["cx"]))
				var dy := PopWorld.wrap_delta(CY, int(n["cy"]))
				if int(n["flags"]) != 3 or int(n["r"]) != 0 or int(n["owner"]) != 2 \
						or MeteorStrike.dist_units(dx, dy) > MeteorStrike.KILL_R:
					kill_ok = false
			"meteor_shock": shock = n
			"meteor_shatter": shatter = n
			"meteor_ignite": ignite = n
	var want := 0
	for dy in range(-4, 5):
		for dx in range(-4, 5):
			if MeteorStrike.dist_units(dx, dy) <= MeteorStrike.KILL_R:
				want += 1
	t.eq(kill, want, "impact: one kill notice per cell of the KILL_R disc")
	t.check(kill_ok, "impact: every kill notice is flags 3, radius 0, the caster's, inside KILL_R")
	t.check(shock != null and int(shock["R"]) == MeteorStrike.SHOCK_REACH
		and int(shock["rmax"]) == MeteorStrike.SHOCK_RMAX
		and int(shock["x"]) == CX * 512 + 256 and int(shock["owner"]) == 2,
		"impact: the shockwave at the cell centre with the meteor's reach")
	t.check(shatter != null and int(shatter["r"]) == MeteorStrike.SHATTER_R,
		"impact: the shatter sweep at SHATTER_R")
	var ign_ok := ignite != null and not (ignite["cells"] as Array).is_empty()
	if ignite != null:
		for c in ignite["cells"]:
			if MeteorStrike.dist_units(PopWorld.wrap_delta(CX, c.x),
					PopWorld.wrap_delta(CY, c.y)) >= MeteorStrike.IGNITE_R:
				ign_ok = false
	t.check(ign_ok, "impact: ignition cells all inside IGNITE_R")
	# The molten floor keeps notifying every KILL_EVERY turns while it burns.
	var later := _run(w, m, MeteorStrike.KILL_EVERY)
	var again := false
	for e in later:
		for n in e["notices"]:
			if String(n["kind"]) == "notify":
				again = true
	t.check(again, "burn: the molten bowl re-notifies the kill bit")


# The kill core through the real People.notify: a brave inside KILL_R gets the
# die bit, one outside does not, the caster's own shaman is spared.
func _kill_radius(t) -> void:
	var w = _flat(300)
	var ppl = People.new()
	var inner: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 2, CY + 2)
	var outer: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 5, CY)
	var own_sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var m = MeteorStrike.new()
	m.cast(w, 0, CX, CY)
	var lg := _run(w, m, MeteorStrike.FALL_TURNS)
	ppl.apply_notices(lg[MeteorStrike.FALL_TURNS - 1]["notices"])
	t.check((int(inner["flags"]) & Person.FLAG_DIE) != 0, "kill: a brave 2.8 cells out dies")
	t.check((int(outer["flags"]) & Person.FLAG_DIE) == 0, "kill: a brave 5 cells out does not")
	t.check((int(own_sh["flags"]) & Person.FLAG_DIE) == 0, "kill: the caster's own shaman is spared")


# The re-parameterised shockwave reaches past Blast's: a brave 6 cells out is
# knocked and hurt; Blast's own (R 0x500, 5 rings) leaves him alone.
func _shock_reach(t) -> void:
	for meteor in [true, false]:
		var w = _flat(300)
		var ppl = People.new()
		var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 6, CY)
		var h0 := int(b["health"])
		var sw = Shockwave.new()
		sw.world = w
		sw.people = ppl
		var d: Dictionary = sw.spawn(CX * 512 + 256, CY * 512 + 256, 0, true, true)
		if meteor:
			d["life"] = MeteorStrike.SHOCK_LIFE
			d["r"] = MeteorStrike.SHOCK_R0
			d["step"] = MeteorStrike.SHOCK_STEP
			d["rmax"] = MeteorStrike.SHOCK_RMAX
			d["R"] = MeteorStrike.SHOCK_REACH
			d["up"] = MeteorStrike.SHOCK_UP
			d["lateral"] = MeteorStrike.SHOCK_LATERAL
		for i in range(6):
			sw.turn()
		if meteor:
			t.check(int(b["health"]) < h0, "shock: the meteor's wave hurts a brave 6 cells out")
		else:
			t.eq(int(b["health"]), h0, "shock: Blast's own wave does not reach 6 cells")


func _fires(t) -> void:
	var w = _flat(300)
	var m = MeteorStrike.new()
	m.cast(w, 0, CX, CY)
	var lg := _run(w, m, MeteorStrike.FALL_TURNS + MeteorStrike.FLAMES * MeteorStrike.FLAME_EVERY + 4)
	var flames: Array = []
	for i in range(lg.size()):
		for e in lg[i]["fx"]:
			if String(e["kind"]) == "meteor_flame":
				flames.append(e)
				if i < MeteorStrike.FALL_TURNS - 1:
					t.check(false, "fires: a flame before the impact")
	t.eq(flames.size(), MeteorStrike.FLAMES, "fires: FLAMES flames on land")
	var ok := true
	var reach := float(MeteorStrike.RIM_OUTER) / MeteorStrike.UNITS_PER_CELL + 0.01
	for f in flames:
		var r := Vector2(float(f["fx"]) - CX, float(f["fy"]) - CY).length()
		var life := int(f["life"])
		if r > reach or life < MeteorStrike.FLAME_LIFE \
				or life >= MeteorStrike.FLAME_LIFE + MeteorStrike.FLAME_LIFE_JITTER:
			ok = false
	t.check(ok, "fires: every flame inside the rim, with a life in range")
	# Over the sea there is nothing to burn.
	var ws = _flat(0)
	var ms = MeteorStrike.new()
	ms.cast(ws, 0, CX, CY)
	var n := 0
	for e in _run(ws, ms, MeteorStrike.FALL_TURNS + 40):
		for f in e["fx"]:
			if String(f["kind"]) == "meteor_flame":
				n += 1
	t.eq(n, 0, "fires: no flame on open sea")


func _determinism(t) -> void:
	var out: Array = []
	for k in range(2):
		var w = _flat(300)
		for i in range(PopWorld.CELLS):
			w.alt[i] = 200 + (i * 37) % 300
		var m = MeteorStrike.new()
		m.cast(w, 1, 40, 90)
		var lg := _run(w, m, MeteorStrike.FALL_TURNS + 30)
		out.append([w.alt.duplicate(), w.burn.duplicate(), lg])
	t.check(out[0][0] == out[1][0], "determinism: identical altitudes from identical casts")
	t.check(out[0][1] == out[1][1], "determinism: identical burn bytes")
	t.check(str(out[0][2]) == str(out[1][2]), "determinism: identical fx and notices, turn by turn")
	# Its own generator: the game RNG a Spells instance carries is never drawn.
	var sp = Spells.new()
	var s0: int = sp.seed
	var w2 = _flat(300)
	var m2 = MeteorStrike.new()
	m2.cast(w2, 0, CX, CY)
	_run(w2, m2, MeteorStrike.FALL_TURNS + 5)
	t.eq(sp.seed, s0, "determinism: the meteor never draws the game RNG")


# THE RULES GATE (CLAUDE.md rule 5): Main casts a Meteor only under Ascension
# rules, and a refused cast leaves the sim untouched.
func _rules_gate(t) -> void:
	var MainScript = load("res://Main.gd")
	var m = MainScript.new()
	m.world = _flat(300)
	m.set("_rules_override", "faithful")
	t.check(not bool(m.cast_meteor_at(CX, CY, true)), "rules: Faithful refuses the Meteor")
	t.check(not m.meteor_sim.is_busy(), "rules: and nothing falls")
	t.check(not bool(m.cast_custom("meteor", CX, CY, true)),
		"rules: the custom-spell entry point refuses it too")
	m.set("_rules_override", "ascension")
	t.check(bool(m.cast_meteor_at(CX, CY, true)), "rules: Ascension casts it")
	t.check(m.meteor_sim.is_busy(), "rules: and it falls")
	m.free()
	# The engine's own spell book never learns it: Faithful's dispatch is untouched.
	t.check(not Spells.BOOK.has("meteor") and not Spells.BOOK.has("meteor_strike"),
		"rules: sim/Spells.gd's BOOK has no meteor spell")


# THE ORANGE ORB. The rock's light (a white-hot core in an orange halo) is
# blast_fire drawn WITHOUT the depth test, so no ground can hide it; the
# first-use prewarm builds the whole fall at a point down the view axis and
# leaves it standing for its timer, so for that long (and every drawn frame of
# a slow level start) the orb floated over the focus - on a reincarnation site,
# beside the stones, or over open ground. Prewarm must still DRAW the quads
# (that is how the pipeline compiles) but at intensity 0, which adds nothing.
func _prewarm_orb(t) -> void:
	print("\n[meteor prewarm: the glow quads are drawn but add no light]")
	var probe := MeteorVfx._glow_material()
	t.check(probe.shader.code.contains("depth_test_disabled"),
		"premise: the rock's glow shader has no depth test (nothing can occlude it)")
	var w = _flat(64)
	var parent := Node3D.new()
	t.root.add_child(parent)
	MeteorVfx.prewarm_meteor(parent, w, Vector3(0, -5, -50), null, null)
	var live := 0
	var lit := 0
	var stack: Array = [parent]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		stack.append_array(n.get_children())
		if not (n is MeshInstance3D) or not (n as MeshInstance3D).visible:
			continue
		var m = (n as MeshInstance3D).material_override
		if not (m is ShaderMaterial) or (m as ShaderMaterial).shader == null:
			continue
		var code: String = (m as ShaderMaterial).shader.code
		if code.contains("depth_test_disabled") and code.contains("uniform float intensity"):
			live += 1
			if float((m as ShaderMaterial).get_shader_parameter("intensity")) > 0.0:
				lit += 1
	t.check(live >= 2, "the prewarm still draws the depth-free glow quads (%d) so their pipeline compiles" % live)
	t.check(lit == 0, "...and every one of them is at intensity 0 (%d still lit would be an orb)" % lit)
	# ...and what it throws up is drawn too small to see (it clears a low horizon).
	var systems := 0
	var seen := 0
	var parts: Array = [parent]
	for c in parent.get_children():
		if c.get("_impact_node") != null:
			parts.append(c.get("_impact_node"))
	while not parts.is_empty():
		var n: Node = parts.pop_back()
		parts.append_array(n.get_children())
		if n is GPUParticles3D and (n as GPUParticles3D).draw_pass_1 is QuadMesh:
			systems += 1
			if ((n as GPUParticles3D).draw_pass_1 as QuadMesh).size.x > 0.01:
				seen += 1
	t.check(systems >= 4, "the prewarm still builds its particle systems (%d)" % systems)
	t.check(seen == 0, "...every one with quads far under a pixel (%d large)" % seen)
	# Headless the tree is not live, so impact() never hung the impact node on the
	# parent: free it ourselves or the run reports leaked instances.
	for c in parent.get_children():
		var imp = c.get("_impact_node")
		if imp != null and is_instance_valid(imp) and (imp as Node).get_parent() == null:
			(imp as Node).free()
	parent.free()
