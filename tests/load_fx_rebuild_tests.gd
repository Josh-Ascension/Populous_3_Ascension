extends RefCounted
#
# Render-only effects in progress at a save, drawn again after the load
# (docs/save-roundtrip-matrix.md, docs/formats/save-game.md §7). Two kinds:
#
# * Effect runs (Main._fx_runs): a landing or trail puff already in the air.
#   The run's record (turn, phase, air path) is plain data and comes back; its
#   billboard is a node, which SaveGame rebuilds as a bare Sprite3D with no
#   texture. Main._fx_runs_rebuild_after_load draws the run's current frame.
# * Reincarnation stones (Main._reinc_make_stone records): still rising after
#   their rite ended (Main._reinc_orphan_rising) or sinking (Main._pillar_sinks).
#   SaveGame._rebuild_pillars makes the holder and mesh again and seats the
#   mesh at the depth the record's turn puts it (Main._stone_depth).
#
# Each case saves a real Main mid-effect, pours the snapshot into a fresh Main
# through the load's own steps, and holds the rebuilt node to the original —
# then runs both on a turn and holds them again.

const SaveState = preload("res://sim/SaveState.gd")
const SaveGame = preload("res://sim/SaveGame.gd")
const PopWorld = preload("res://sim/World.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")
const ModelLoader = preload("res://render/ModelLoader.gd")

var t_ok := false      # _save_load: the snapshot decoded


func run(t) -> void:
	_fx_runs_round_trip(t)
	_stones_round_trip(t)
	_orphans_rise_without_a_rite(t)
	_flames_round_trip(t)
	_asc_cache_stays_the_games_own(t)


func _flat_world(alt := 300) -> PopWorld:
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = alt
	return w


# Save `a`, load into `b` through SaveGame.apply's own node steps (rebuild the
# plain sprites, refill the records, rebuild the stones), WITHOUT _rederive:
# the caller runs the after-load hook it is testing.
func _save_load(a: Node, b: Node) -> SaveState:
	var s := SaveState.new()
	SaveGame._policy(s, a)
	s.encode(a, {})
	var s2 := SaveState.new()
	t_ok = s2.from_bytes(s.to_bytes())
	SaveGame._policy(s2, b)
	SaveState.pouring = true
	s2.apply(b)
	var made: Array = []
	SaveGame._rebuild_unit_sprites(b, s2, made)
	SaveState.pouring = false
	SaveGame._refill_nodes(s2)
	SaveGame._rebuild_pillars(b, s2, made)
	return s2


func _fx_main(w: PopWorld, bank) -> Node:
	var m = load("res://Main.gd").new()
	m.world = w
	m.effect_sprites = bank
	return m


func _same_look(t, a: Dictionary, b: Dictionary, what: String) -> void:
	var sa: Sprite3D = a["node"]
	var sb: Sprite3D = b["node"]
	t.check(is_instance_valid(sb), what + ": the billboard exists after the load")
	if not is_instance_valid(sb):
		return
	t.eq([int(b["turn"]), int(b["base"]), int(b["turns"])],
		[int(a["turn"]), int(a["base"]), int(a["turns"])], what + ": same phase and turn")
	t.check(sb.texture != null and is_same(sb.texture, sa.texture),
		what + ": draws the same frame")
	t.check(sb.position.is_equal_approx(sa.position), what + ": at the same point (%s vs %s)"
		% [str(sb.position), str(sa.position)])
	t.check(sb.offset.is_equal_approx(sa.offset) and is_equal_approx(sb.pixel_size, sa.pixel_size),
		what + ": same anchor and size")
	t.eq(sb.material_override != null, sa.material_override != null,
		what + ": same sink material use")


func _fx_runs_round_trip(t) -> void:
	var bank = EffectSprites.new()
	bank.load_bank()
	if not bank.loaded:
		t.skipped += 1
		return
	var w := _flat_world()
	var a = _fx_main(w, bank)
	var RT: float = a.REINC_TURN_S
	# An Earthquake dust puff made in the air: it climbs 10 units a turn and
	# hands over to its break-up phase after 4 turns.
	a._spawn_dust_puff(40, 40, 4, 600)
	# A fireball's smoke-trail puff (a non-contiguous sprite run, `seq`).
	a._fireball_puff({"x": 50 * 512 + 256, "y": 41 * 512 + 256, "z": 900,
		"cloud": false, "trail": true})
	# A fireball spark-spray puff, life 1: its break-up phase starts on the
	# next turn, so at the save it is the landing puff mid-air.
	a._spawn_shot_puff(Vector3i(45 * 512, 45 * 512, 800))
	t.eq(a._fx_runs.size(), 3, "fx: three runs spawned")
	for _k in 2:
		a._tick_fx_runs(RT)
	t.check(a._fx_runs.size() == 3 and int(a._fx_runs[0]["turn"]) == 2,
		"fx: the dust puff is mid-flight at the save (turn 2 of 4)")
	t.check(a._fx_runs.size() == 3 and int(a._fx_runs[2]["base"]) == EffectSprites.DUST_BREAK_BASE,
		"fx: the spark puff is in its break-up phase at the save")
	var b = _fx_main(w, bank)
	_save_load(a, b)
	t.check(t_ok, "fx: the snapshot decodes")
	t.eq(b._fx_runs.size(), a._fx_runs.size(), "fx: every run's record comes back")
	if b._fx_runs.size() != a._fx_runs.size():
		a.free()
		b.free()
		return
	# The gap the hook closes: the rebuilt billboard has no texture until the
	# run's next turn, so a puff in its last turn never draws again.
	var blank := 0
	for e in b._fx_runs:
		var n = e["node"]
		if n is Sprite3D and is_instance_valid(n) and (n as Sprite3D).texture == null:
			blank += 1
	t.eq(blank, 3, "fx: before the hook every rebuilt billboard is blank")
	b._fx_runs_rebuild_after_load()
	var names := ["dust puff", "trail puff", "spark puff"]
	for i in 3:
		_same_look(t, a._fx_runs[i], b._fx_runs[i], "fx " + names[i] + " after the load")
	# ...and both runs carry on alike: one more turn each.
	a._tick_fx_runs(RT)
	b._tick_fx_runs(RT)
	t.eq(b._fx_runs.size(), a._fx_runs.size(), "fx: the same runs live a turn later")
	for i in mini(a._fx_runs.size(), b._fx_runs.size()):
		_same_look(t, a._fx_runs[i], b._fx_runs[i], "fx run %d a turn after the load" % i)
	# A billboard that did not come back at all gets a new one.
	var e0: Dictionary = b._fx_runs[0]
	(e0["node"] as Node).free()
	b._fx_runs_rebuild_after_load()
	t.check(is_instance_valid(e0["node"]) and (e0["node"] as Sprite3D).texture != null,
		"fx: a lost billboard is made again and drawn")
	a.free()
	b.free()


func _stone_main(w: PopWorld, models) -> Node:
	var m = load("res://Main.gd").new()
	m.world = w
	m.models = models
	m.buildings_root = Node3D.new()
	m.add_child(m.buildings_root)
	return m


func _stones_round_trip(t) -> void:
	if not FileAccess.file_exists(ModelLoader.OBJ_PATH):
		t.skipped += 1
		return
	var models = ModelLoader.new()
	if not models.load_models() or not models.has_model(load("res://Main.gd").MODEL_TALON_STONE):
		t.skipped += 1
		return
	var w := _flat_world()
	var a = _stone_main(w, models)
	# Stone R: tribe 1's, landed after its rite ended, 5 turns into its rise.
	var r = a._reinc_make_stone(Vector2i(30, 30), 0x200, 1)
	a.site_pillars[1] = {3: r}
	a._reinc_orphan_rising.append(r)
	for _k in 5:
		a._rise_stone_list(a._reinc_orphan_rising)
	# Stone S: tribe 2's, rising when its slot was cleared — sinking, 10 thinks
	# in, out of site_pillars but still on the orphan list.
	var sk = a._reinc_make_stone(Vector2i(34, 30), 0x400, 2)
	a.site_pillars[2] = {0: sk}
	a._reinc_orphan_rising.append(sk)
	for _k in 3:
		a._rise_stone_list(a._reinc_orphan_rising)
	(a.site_pillars[2] as Dictionary).erase(0)
	sk["sink"] = 0
	a._pillar_sinks.append(sk)
	for _k in 10:
		a._pillar_sink_step(sk)
	# Stone T: tribe 3's, standing, then cleared — sinking, on no other list.
	var tk = a._reinc_make_stone(Vector2i(38, 30), 0, 3)
	tk["turn"] = 16
	(tk["mesh"] as Node3D).position = Vector3.ZERO
	tk["sink"] = 0
	a._pillar_sinks.append(tk)
	for _k in 4:
		a._pillar_sink_step(tk)
	var ra: float = (r["mesh"] as Node3D).position.y
	var sa: float = (sk["mesh"] as Node3D).position.y
	t.check(ra < -0.01 and ra > -float(r["height"]), "stones: R is part-way up at the save")
	t.check(is_equal_approx(sa, -float(sk["height"]) * 80.0 / 256.0), "stones: S is 10 thinks into its sink")
	var b = _stone_main(w, models)
	var s2 := _save_load(a, b)
	t.check(t_ok, "stones: the snapshot decodes")
	t.eq(b._reinc_orphan_rising.size(), 2, "stones: both records come back on the orphan list")
	t.eq(b._pillar_sinks.size(), 2, "stones: the sinking ones are still sinking")
	if b._reinc_orphan_rising.size() != 2 or b._pillar_sinks.size() != 2:
		a.free()
		b.free()
		return
	var rb: Dictionary = b._reinc_orphan_rising[0]
	var sb: Dictionary = b._pillar_sinks[0]
	var tb: Dictionary = b._pillar_sinks[1]
	t.check(is_same(rb, b.site_pillars[1][3]), "stones: R is the same record in both lists")
	t.check(is_same(sb, b._reinc_orphan_rising[1]), "stones: S is the same record in both lists")
	for pair in [[rb, r, "R"], [sb, sk, "S"], [tb, tk, "T"]]:
		var nb: Dictionary = pair[0]
		var na: Dictionary = pair[1]
		var nm: String = pair[2]
		t.check(nb["holder"] is Node3D and is_instance_valid(nb["holder"]) \
			and (nb["holder"] as Node).get_parent() == b.buildings_root,
			"stones: %s's holder is rebuilt under the buildings root" % nm)
		t.check(nb["mesh"] is MeshInstance3D and is_instance_valid(nb["mesh"]),
			"stones: %s's mesh is rebuilt" % nm)
		if not (nb["mesh"] is MeshInstance3D and is_instance_valid(nb["mesh"])):
			continue
		t.check(is_equal_approx((nb["mesh"] as Node3D).position.y, (na["mesh"] as Node3D).position.y),
			"stones: %s at the saved depth (%.4f vs %.4f)" % [nm, (nb["mesh"] as Node3D).position.y,
				(na["mesh"] as Node3D).position.y])
		t.check((nb["holder"] as Node3D).transform.is_equal_approx((na["holder"] as Node3D).transform),
			"stones: %s faces and stands where it did" % nm)
		t.eq((nb["mesh"] as Node).get_meta(&"talon", []), (na["mesh"] as Node).get_meta(&"talon", []),
			"stones: %s is its own tribe's talon" % nm)
	# Nothing of theirs is left on the load's "unrebuilt" list.
	var left := 0
	for sid in s2.unresolved_nodes:
		if s2.live[sid] == null:
			left += 1
	t.eq(left, 0, "stones: no node left unrebuilt")
	# ...and both run on alike: R finishes its rise, S keeps sinking.
	for _k in 12:
		a._rise_stone_list(a._reinc_orphan_rising)
		b._rise_stone_list(b._reinc_orphan_rising)
		a._pillar_sink_turn()
		b._pillar_sink_turn()
	t.eq(b._reinc_orphan_rising.size(), a._reinc_orphan_rising.size(), "stones: the same stones still rising")
	t.check(is_equal_approx((rb["mesh"] as Node3D).position.y, 0.0)
		and is_equal_approx((r["mesh"] as Node3D).position.y, 0.0), "stones: R ends standing in both")
	t.check(is_equal_approx((sb["mesh"] as Node3D).position.y, (sk["mesh"] as Node3D).position.y)
		and (sb["mesh"] as Node3D).position.y < sa, "stones: S keeps sinking alike, never back up")
	a.free()
	b.free()


# A stone that lands after its rite has ended is a scenery thing of its own and
# keeps rising (scenery state 6): Main must tick the orphan list when no rite is
# in progress, or every such stone stands part-sunk for the rest of the level.
func _orphans_rise_without_a_rite(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("if _reinc != null or not _reinc_ai.is_empty() or not _reinc_orphan_rising.is_empty():\n\t\t_tick_reincarnation(delta)"),
		"stones: the orphan list is ticked with no rite in progress")
	var at := src.find("func _tick_reincarnation(")
	var body := src.substr(at, 400)
	t.check(body.find("_rise_stone_list(_reinc_orphan_rising)") < body.find("return"),
		"stones: _tick_reincarnation rises the orphans before its no-rite early return")


# A burning building's flames: the counters, the light each owns, the fire's look on
# its building, and (the building fallen) over its rubble.
func _flames_round_trip(t) -> void:
	var models = ModelLoader.new()
	models.load_models()
	if not models.loaded:
		t.skipped += 1
		return
	var a := _flame_main(models)
	var hut := Node3D.new()
	hut.position = Vector3(3, 1, 4)
	hut.set_meta("stand_cell", Vector3i(40, 41, 0))
	a.buildings_root.add_child(hut)
	var id := hut.get_instance_id()
	var lit: Array = []
	for i in 2:
		var f = load("res://render/BuildingFire.gd").new()
		t.check(f.setup(models, Vector3(3 + i, 1, 4), 16.0, a.REINC_TURN_S, null), "flame: set up")
		f.turn_driven = true
		f.end_mark = a._flame_end_mark
		a._fires.append(f)
		a.buildings_root.add_child(f)
		a._dyn_light_owners.append({"slot": i, "node": f})
		f.set_meta(&"burn", id)
		f.set_meta(&"burn_seat", a._burn_seat(hut))
		lit.append(f)
	for _k in 30:
		a._fires_turn()
	var s := SaveState.new()
	SaveGame._policy(s, a)
	s.encode(a, {})
	for stands in [true, false]:
		var what := "flame (%s)" % ("the hut stands" if stands else "the hut has fallen")
		var b := _flame_main(models)
		var hut2 := Node3D.new()
		b.buildings_root.add_child(hut2)
		var s2 := SaveState.new()
		t.check(s2.from_bytes(s.to_bytes()), what + ": the snapshot decodes")
		SaveGame._policy(s2, b)
		SaveState.pouring = true
		s2.apply(b)
		SaveState.pouring = false
		var made: Array = []
		SaveGame._rebuild_flames(b, s2, made)
		SaveGame._refill_nodes(s2)
		SaveGame._finish_flames(b, s2, {id: hut2.get_instance_id()} if stands else {})
		t.eq(made.size(), 2, what + ": both come back")
		t.eq(b._fires.size(), 2, what + ": ...on Main's list")
		for i in mini(2, b._fires.size()):
			var fa = lit[i]
			var fb = b._fires[i]
			if fb == null:
				t.check(false, what + ": a flame was lost")
				continue
			t.eq([fb.turns_left(), fb.c68, fb.c7e, fb.c82, fb.age_turns(), fb.turn_driven],
				[fa.turns_left(), fa.c68, fa.c7e, fa.c82, 30, true], what + ": the same clock")
			t.check(fb.position.is_equal_approx(fa.position) and fb._mesh.scale.is_equal_approx(fa._mesh.scale),
				what + ": the same place and size")
			t.check(fb.end_mark.is_valid() and fb.end_mark.get_object() == b, what + ": its end mark is the loading game's")
			t.check(is_same(b._dyn_light_owners[i]["node"], fb), what + ": its light is still owned")
		var burns: Array = b._bfire_vfx._burns if b._bfire_vfx != null else []
		t.eq(burns.size(), 1, what + ": one fire look, both flames in it")
		if burns.size() == 1:
			t.eq((burns[0]["flames"] as Array).size(), 2, what + ": ...both flames")
			t.check(is_equal_approx(float(burns[0]["age"]), 30.0 * a.REINC_TURN_S), what + ": ...as old as it was")
			t.eq(int(burns[0]["bid"]) == hut2.get_instance_id(), stands, what + ": ...on the building only if it stands")
			if not stands:
				t.check((burns[0]["holder"] as Node3D).transform.is_equal_approx(hut.transform),
					what + ": ...where the building stood")
		b.free()
	a.free()


func _flame_main(models) -> Node:
	var m = _fx_main(_flat_world(), null)
	m.models = models
	m.buildings_root = Node3D.new()
	m.add_child(m.buildings_root)
	return m


# The Ascension mesh cache holds meshes, which a save cannot: it is never carried, and
# one inside an older save is ignored (it came back full of nulls, and the tribe's
# talon stones were drawn as the original's).
func _asc_cache_stays_the_games_own(t) -> void:
	var a = load("res://Main.gd").new()
	a.ascension_models = load("res://render/AscensionModels.gd").new()
	a.ascension_models._talon["carved:0"] = ArrayMesh.new()
	var s := SaveState.new()
	SaveGame._policy(s, a)
	t.check(s.bind.has("ascension_models"), "the Ascension mesh cache is the running game's")
	s.bind.erase("ascension_models")         # an older save carried it
	s.encode(a, {})
	SaveGame._drop_old_caches(s)
	var b = load("res://Main.gd").new()
	b.ascension_models = load("res://render/AscensionModels.gd").new()
	var mesh := ArrayMesh.new()
	b.ascension_models._talon["carved:0"] = mesh
	s.apply(b)
	t.check(is_same(b.ascension_models._talon.get("carved:0"), mesh), "...an older save's copy does not replace it")
	a.free()
	b.free()
