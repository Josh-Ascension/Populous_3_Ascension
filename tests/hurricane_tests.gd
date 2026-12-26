extends RefCounted
#
# HURRICANE (sim/HurricaneSpell.gd) — an Ascension spell of ours, so these hold
# the DESIGN, not a decode: the wind field's shape (calm eye, peak at the
# eyewall, zero at the edge, counter-clockwise with inflow), where a gust
# throws a person, that buildings and trees go, determinism, and that the
# Faithful edition never gets it. run_tests.gd's test_hurricane hands itself
# in as `t`.

const World = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Tornado = preload("res://sim/Tornado.gd")
const Hurricane = preload("res://sim/HurricaneSpell.gd")


func run(t) -> void:
	print("\n[hurricane]")
	_gate(t)
	_field(t)
	_direction(t)
	_life(t)
	_people(t)
	_buildings_trees(t)
	_douse(t)
	_determinism(t)
	_volume_look(t)


func _flat_world(alt := 300):
	var w = World.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, alt)
	return w


func _gate(t) -> void:
	t.check(Hurricane.allowed("ascension"), "Hurricane: allowed under Ascension rules")
	t.check(not Hurricane.allowed("faithful"), "…and refused under Faithful rules")
	var h = Hurricane.new()
	t.check(not h.is_busy(), "…a fresh module is idle")
	t.eq(h.turn(), [], "…and an idle turn does nothing at all")


func _field(t) -> void:
	t.eq(Hurricane.profile(0), 0, "the eye's centre is dead calm")
	t.check(Hurricane.profile(Hurricane.R_EYE) < 52,
		"the eye's rim is under a fifth of peak (%d)" % Hurricane.profile(Hurricane.R_EYE))
	t.eq(Hurricane.profile(Hurricane.R_WALL), Hurricane.S_MAX, "peak at the eyewall")
	t.eq(Hurricane.profile(Hurricane.R_OUT), 0, "zero at the storm's edge")
	t.eq(Hurricane.profile(Hurricane.R_OUT + 5000), 0, "…and beyond it")
	var best := 0
	var best_d := 0
	var rising := true
	var falling := true
	var prev := -1
	for d in range(0, Hurricane.R_OUT + 64, 32):
		var s := Hurricane.profile(d)
		if s > best:
			best = s
			best_d = d
		if d <= Hurricane.R_WALL and s < prev:
			rising = false
		if d > Hurricane.R_WALL and s > prev:
			falling = false
		prev = s
	t.eq(best_d, Hurricane.R_WALL, "the field's maximum is AT the eyewall radius")
	t.check(rising, "…rising all the way out from the eye")
	t.check(falling, "…and falling all the way to the edge")


func _direction(t) -> void:
	var h := {"x": 64 * 512, "y": 64 * 512, "intensity": 256}
	# East of the eye a counter-clockwise storm blows NORTH (+y), and the inflow
	# leans it WEST, toward the eye.
	var e: Dictionary = Hurricane.wind_at(h, 64 * 512 + Hurricane.R_WALL, 64 * 512)
	var ev := Phys.move(0, 0, int(e["a"]), 1000)
	t.check(Phys.s16(ev.y) > 800 and Phys.s16(ev.x) < -200,
		"east of the eye the wind blows north, leaning in (%d,%d)" % [Phys.s16(ev.x), Phys.s16(ev.y)])
	var n: Dictionary = Hurricane.wind_at(h, 64 * 512, 64 * 512 + Hurricane.R_WALL)
	var nv := Phys.move(0, 0, int(n["a"]), 1000)
	t.check(Phys.s16(nv.x) < -800 and Phys.s16(nv.y) < -200,
		"north of it, west and in (%d,%d)" % [Phys.s16(nv.x), Phys.s16(nv.y)])
	t.eq(int(e["s"]), 256, "…at full strength on the eyewall")
	# Wrap-safe: a storm by the seam sees a point across it as near.
	var hs := {"x": 127 * 512 + 256, "y": 10 * 512, "intensity": 256}
	var ws: Dictionary = Hurricane.wind_at(hs, 1 * 512 + 256, 10 * 512)
	t.check(int(ws["d"]) < 2048, "the field wraps across the torus seam (d %d)" % int(ws["d"]))
	var hq := {"x": 64 * 512, "y": 64 * 512, "intensity": 128}
	t.eq(int(Hurricane.wind_at(hq, 64 * 512 + Hurricane.R_WALL, 64 * 512)["s"]), 128,
		"strength scales with the storm's intensity")


func _life(t) -> void:
	var h = Hurricane.new()
	h.world = _flat_world()
	var st: Dictionary = h.cast(0, 64 * 512, 64 * 512)
	var evs: Array = h.turn()
	var kinds := []
	for e in evs:
		kinds.append(String(e["kind"]))
	t.check(kinds.has("hurricane_new"), "the cast reports the new storm")
	var turns := 1
	var gone := false
	var peak := 0
	while h.is_busy() and turns < 1000:
		for e in h.turn():
			if String(e["kind"]) == "hurricane_gone":
				gone = true
		peak = maxi(peak, int(st["intensity"]))
		turns += 1
	t.eq(turns, Hurricane.LIFE + 1, "the storm lives LIFE turns and goes on the next")
	t.check(gone, "…and reports going")
	t.eq(peak, 256, "…reaching full intensity between spin-up and wind-down")
	var drift := Hurricane.dist(Phys.s16(int(st["x"]) - int(st["x0"])),
		Phys.s16(int(st["y"]) - int(st["y0"])))
	t.check(drift > 512 and drift < Hurricane.LIFE * Hurricane.DRIFT_SPEED + 1,
		"the storm drifts along a track (%d units)" % drift)


# One storm turn as Main runs it: the storm, then the tornado's flight pass.
func _step(h, tor) -> Array:
	var evs: Array = h.turn()
	if tor.is_busy():
		evs.append_array(tor.turn())
	return evs


func _setup(seed_val := 0x4a77c4e5) -> Dictionary:
	var w = _flat_world()
	var ppl = People.new()
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	var h = Hurricane.new()
	h.seed = seed_val
	h.world = w
	h.people = ppl
	h.tornado = tor
	return {"w": w, "ppl": ppl, "tor": tor, "h": h}


func _people(t) -> void:
	var s := _setup()
	var ppl = s["ppl"]
	var h = s["h"]
	var tor = s["tor"]
	# A brave on the eyewall due EAST of the eye, one in the eye, and the
	# caster's own shaman on the eyewall to the west.
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 67, 64)
	var calm: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 64, 64)
	var sham: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 61, 64)
	var start := Vector2i(int(b["gx"]) * 512 + 256, int(b["gy"]) * 512 + 256)
	h.cast(0, 64 * 512 + 256, 64 * 512 + 256)
	var thrown_at := -1
	var landed_at := Vector2i(-1, -1)
	var calm_knocked := false
	var sham_knocked := false
	for i in range(Hurricane.LIFE):
		for e in _step(h, tor):
			var k := String(e["kind"])
			if k == "knock" and e["person"] == calm and i < 60:
				calm_knocked = true
			if k == "knock" and e["person"] == sham:
				sham_knocked = true
			if k == "knock" and e["person"] == b and thrown_at < 0:
				thrown_at = i
			if k == "settle" and e["person"] == b and landed_at.x < 0:
				landed_at = Vector2i(int(b["px"]), int(b["py"]))
		if landed_at.x >= 0 and i > 200:
			break
	t.check(thrown_at >= 0, "a brave on the eyewall is blown off his feet (turn %d)" % thrown_at)
	t.check(landed_at.x >= 0, "…lands and gets up again")
	if landed_at.x >= 0:
		var dx := Phys.s16(landed_at.x - start.x)
		var dy := Phys.s16(landed_at.y - start.y)
		t.check(dy > 256 and dy > absi(dx) / 2,
			"…carried NORTH, downwind of the eye's east side (d %d,%d)" % [dx, dy])
	t.check(not calm_knocked, "the eye stays calm: nobody there is lifted while it holds")
	t.check(not sham_knocked, "the caster's shaman stands firm in her own storm")
	# A hard eyewall landing hurts: FALL_OUT_OF_WW_DAMAGE through the shared flight.
	var s2 := _setup(0x1234)
	var b2: Dictionary = s2["ppl"].spawn(Person.M_PERSON_BRAVE, 1, 67, 64)
	s2["h"].cast(0, 64 * 512 + 256, 64 * 512 + 256)
	var hurt := false
	for i in range(Hurricane.LIFE):
		for e in _step(s2["h"], s2["tor"]):
			if String(e["kind"]) == "land" and e["person"] == b2 and bool(e["damage"]):
				hurt = true
	t.check(hurt, "an eyewall gust can throw a man hard enough to hurt on landing")


func _buildings_trees(t) -> void:
	var s := _setup()
	var bld = Buildings.new()
	s["h"].buildings = bld
	var cons = load("res://sim/Construction.gd").new()
	s["h"].construction = cons
	bld.register(91, "obj145", 67, 64, 0, 1, 2)       # a hut on the eyewall
	bld.register(92, "obj145", 64, 80, 0, 1, 2)       # one far outside the storm
	for x in range(60, 70):
		cons.add_tree(x, 62, 300)
	cons.add_tree(64, 90, 300)
	s["h"].cast(0, 64 * 512 + 256, 64 * 512 + 256)
	var destroyed := false
	var far_hit := false
	var trees_hit := 0
	var branches := 0
	var branch_landed := 0
	var bent := false
	for i in range(Hurricane.LIFE):
		for e in _step(s["h"], s["tor"]):
			if String(e["kind"]) == "building_hit":
				if int(e["id"]) == 91 and bool(e["destroyed"]):
					destroyed = true
				if int(e["id"]) == 92:
					far_hit = true
			if String(e["kind"]) == "tree_hit":
				trees_hit += 1
			if String(e["kind"]) == "branch_new":
				branches += 1
			if String(e["kind"]) == "branch_gone":
				branch_landed += 1
		if bld.items.has(91) and int(bld.items[91].get("bend", 0)) != 0:
			bent = true
	t.check(destroyed, "a hut on the eyewall is torn down within the storm's life")
	t.check(not far_hit, "…a hut outside the storm is untouched")
	t.check(bent, "…and buildings in the wind are marked to bend")
	t.check(trees_hit >= 20, "trees in the wind are battered often (%d hits)" % trees_hit)
	var felled := 0
	for x in range(60, 70):
		if not cons.trees.has(Vector2i(x, 62)):
			felled += 1
	t.check(felled >= 5, "…and most of a row near the eyewall falls (%d of 10)" % felled)
	t.check(cons.stumps.size() >= felled and felled > 0,
		"…each felled through tree_delta, leaving a dormant tree to regrow (%d)" % cons.stumps.size())
	t.check(branches > 0, "hit trees throw the Tornado's flying branches (%d)" % branches)
	t.check(branch_landed > 0, "…which fly and come down (%d)" % branch_landed)
	t.check(cons.trees.has(Vector2i(64, 90)), "…a tree outside it stands")


class _FireHolder:
	extends RefCounted
	var active: Array = []


func _douse(t) -> void:
	var h = Hurricane.new()
	h.world = _flat_world()
	var sp := _FireHolder.new()
	sp.active.append({"spell": "fire", "cx": 66, "cy": 64, "phase": 0, "life": 192})
	sp.active.append({"spell": "fire", "cx": 64, "cy": 100, "phase": 0, "life": 192})
	h.spells = sp
	h.cast(0, 64 * 512 + 256, 64 * 512 + 256)
	for i in range(10):
		h.turn()
	t.check(int(sp.active[0]["life"]) < 192 - 20, "rain runs a fire under the storm down")
	t.eq(int(sp.active[1]["life"]), 192, "…and leaves one outside it alone")


func _determinism(t) -> void:
	var trace := []
	for run in range(2):
		var s := _setup()
		var ppl = s["ppl"]
		for i in range(12):
			ppl.spawn(Person.M_PERSON_BRAVE, 1, 60 + (i % 6), 62 + (i / 6) * 4)
		s["h"].cast(0, 63 * 512 + 100, 64 * 512 + 300)
		var log := []
		for i in range(Hurricane.LIFE + 2):
			for e in _step(s["h"], s["tor"]):
				if e.has("person"):
					log.append("%d:%s:%d,%d" % [i, String(e["kind"]),
						int(e["person"].get("px", -1)), int(e["person"].get("py", -1))])
		trace.append(log)
	t.check(not (trace[0] as Array).is_empty(), "the determinism run throws people (%d events)"
		% (trace[0] as Array).size())
	t.eq(trace[0], trace[1], "two runs of one storm are identical, event for event")


# --- the volume look (render/HurricaneFx.gd, hurricane_clouds = volume) ---------
func _volume_look(t) -> void:
	var Fx = load("res://render/HurricaneFx.gd")
	var Settings = load("res://Settings.gd")
	t.eq(Settings.new().hurricane_clouds, "volume", "Hurricane look: the Ascension default is the cloud with depth")
	t.eq(Settings.LOOK_FAITHFUL["hurricane_clouds"], "bands", "...and Faithful's value is untouched")
	t.check("deck" in Settings.HURRICANE_CLOUDS_CHOICES, "...the flat decks stay reachable")
	t.check(Fx._is_volume("volume") and not Fx._is_volume("deck") and not Fx._is_winds("volume"),
		"...volume is a look of its own")
	# The cloud's floor clears any land (1024 = 4 wu): the shader's depth test relies on it.
	t.check(Fx.VOL_H0 > 4.0 and Fx.VOL_H1 > Fx.VOL_H0, "the cloud floor stands above the highest land")
	var img := Image.load_from_file(Fx.NOISE_PNG)
	t.check(img != null and img.get_size() == Vector2i(512, 256), "the storm noise loads (tools/hurricane_noise.py)")
	if img != null:
		# It must tile across v (once round the eye) or a seam shows as a line
		# from the eye to the rim.
		var seam := 0.0
		var inner := 0.0
		for x in range(0, 512, 4):
			seam += absf(img.get_pixel(x, 255).r - img.get_pixel(x, 0).r)
			inner += absf(img.get_pixel(x, 100).r - img.get_pixel(x, 101).r)
		for y in range(256):
			seam += absf(img.get_pixel(511, y).r - img.get_pixel(0, y).r)
			inner += absf(img.get_pixel(200, y).r - img.get_pixel(201, y).r)
		t.check(seam < inner * 2.0, "...and tiles both ways (%.2f across the seam, %.2f inside)" % [seam, inner])
	# The drum's faces point outward (Godot's front face is clockwise): the
	# shader draws only the far side, so one flipped face is a hole or a double.
	var fx = Fx.make()
	var arr: Array = fx._drum(10.0, 4.3, 6.4, 3, 12).surface_get_arrays(0)
	var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var ix: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
	var bad := 0
	var faces := 0
	for i in range(0, ix.size(), 3):
		var a := v[ix[i]]
		var b := v[ix[i + 1]]
		var c := v[ix[i + 2]]
		var n := (c - a).cross(b - a)
		if n.length() < 1e-5:
			continue                   # the fans' collapsed centre triangles
		faces += 1
		if n.dot((a + b + c) / 3.0 - Vector3(0.0, 5.35, 0.0)) <= 0.0:
			bad += 1
	t.check(faces > 100 and bad == 0, "every face of the cloud drum points outward (%d of %d wrong)" % [bad, faces])
	fx.free()
