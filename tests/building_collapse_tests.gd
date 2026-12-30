extends RefCounted
#
# A Meshy building falling down (Settings.building_collapse,
# render/BuildingCollapse.gd). run_tests.gd's test_building_collapse hands
# itself in as `t`.

const Collapse = preload("res://render/BuildingCollapse.gd")
const Settings = preload("res://Settings.gd")
const SaveGame = preload("res://sim/SaveGame.gd")
const LookRows = preload("res://ui/LookRows.gd")
const SETS := "dwelling1_small_tribes_t%d"


func run(t) -> void:
	print("\n[building collapse]")
	_settings(t)
	_falls(t)
	_files(t)
	_material(t)
	_unseen(t)
	_fire(t)


func _settings(t) -> void:
	var s = Settings.new()
	t.eq(s.building_collapse, "on", "on in Ascension")
	t.eq(Settings.LOOK_FAITHFUL["building_collapse"], "off", "off in Faithful")
	s.set_look("faithful")
	t.eq(s.building_collapse, "off", "the Faithful look turns it off")
	s.set_look("ascension")
	t.eq(s.building_collapse, "on", "...and flipping back turns it on")
	for r in LookRows.ROWS:
		t.check(r["key"] != "building_collapse", "no row on the Ascension page: it is never a player's choice")
	for k in ["_asc_debris", "_collapses"]:
		t.check(k in SaveGame.SKIP["res://Main.gd"], "a save leaves out %s" % k)
	t.check(FileAccess.get_file_as_string("res://sim/SaveGame.gd").contains("\"._collapses\""),
		"a fall is render only: the state dump leaves it out")


func _falls(t) -> void:
	var g: int = Collapse.GONE
	var hut: Array = Collapse.steps_of("dwelling1_small_tribes_t0")
	t.eq(Collapse.falls(4, g, "volcano", hut), [["volcano", 4, g]], "a Volcano bursts a whole hut")
	t.eq(Collapse.falls(4, g, "land", hut), [["quake", 4, g]], "moved land folds it")
	t.eq(Collapse.falls(4, 2, "fire", hut), [["fire", 4, 2]], "a fire put out leaves stage 2")
	t.eq(Collapse.falls(4, 2, "attack", hut), [["war1", 4, 2]], "the first warrior hit")
	t.eq(Collapse.falls(2, 1, "attack", hut), [["war2", 2, 1]], "the second")
	t.eq(Collapse.falls(1, g, "attack", hut), [["war3", 1, g]], "the last")
	t.eq(Collapse.falls(4, 1, "attack", hut), [["war1", 4, 2], ["war2", 2, 1]],
		"hit while burning (still drawn whole): both stages fall at once")
	t.eq(Collapse.falls(4, g, "fire", hut), [["fire", 4, 2], ["war2", 2, 1], ["fire_end", 1, g]],
		"burned to the ground from whole: every stage falls at once")
	t.eq(Collapse.falls(3, 1, "attack", hut), [], "a half repaired hut keeps the flying chunks")
	t.eq(Collapse.falls(2, 2, "attack", hut), [], "nothing changed, nothing falls")
	var big: Array = Collapse.steps_of("temple_tribes_t0")
	t.eq(Collapse.falls(4, 3, "attack", big), [["war1", 4, 3]], "a bigger building goes through every stage")
	t.eq(Collapse.falls(1, 0, "attack", big), [["war4", 1, 0]], "...down to its frame")
	t.eq(Collapse.falls(0, g, "attack", big), [["war5", 0, g]], "...and then that goes")
	t.eq(Collapse.falls(3, 1, "attack", big), [["war2", 3, 2], ["war3", 2, 1]], "two stages at once")
	t.eq(Collapse.falls(4, 3, "fire", big), [["fire", 4, 3]], "one that survives its fire")
	t.eq(Collapse.falls(2, g, "volcano", big), [["war3", 2, 1], ["war4", 1, 0], ["fire_end", 0, g]],
		"a damaged one in a Volcano")
	_stages_by_hp(t)


# steps_of against the rule the game itself draws stages by.
func _stages_by_hp(t) -> void:
	var b = preload("res://sim/Buildings.gd").new()
	for row in [[300, "dwelling2_large_tribes_t1"], [500, "guardtower_tribes_v2_t0"],
			[800, "warriorhut_tribes_t2"], [1100, "balloonhut_tribes_t3"]]:
		var seen := []
		for hp in range(int(row[0]) - 100, 0, -100):
			var st: int = b.hp_stage(hp, row[0])
			if not seen.has(st):
				seen.append(st)
		t.eq(seen, Collapse.steps_of(row[1]), "%d hit points: its stages on the way down" % row[0])


func _files(t) -> void:
	var g: int = Collapse.GONE
	var keys: Array = preload("res://render/AscensionModels.gd").meshy_stage_files()
	t.eq(keys.size(), 64, "sixteen buildings, four tribes")
	for key: String in keys:
		var steps: Array = Collapse.steps_of(key)
		var chain: Array = [4] + steps + [g]
		var falls := [["volcano", 4, g], ["quake", 4, g], ["fire", 4, steps[0]], ["fire_end", steps[-1], g]]
		for i in range(chain.size() - 1):
			falls.append(["war%d" % (i + 1), chain[i], chain[i + 1]])
		for f in falls:
			var m: ArrayMesh = Collapse.clip_mesh(key, f[0], f[1], f[2])
			t.check(m != null, "%s %s is there" % [key, f[0]])
			if m == null:
				continue
			var img: Image = Collapse.table_of(m, f[0])
			var n := int(m.get_meta(&"pieces"))
			var frames := int(m.get_meta(&"frames"))
			t.check(n > 0 and n <= Collapse.MAX_PIECES, "%s %s: %d pieces fit the ground table" % [key, f[0], n])
			if f[1] == steps[-1]:
				t.check(n <= 45, "%s %s: the last stage breaks into chunks, not crumbs (%d)" % [key, f[0], n])
			t.eq(img.get_size(), Vector2i(n, 1 + 2 * frames), "%s %s: a pivot row, then two rows a frame" % [key, f[0]])
			# The first frame is the standing building; the last is down.
			var start := 0.0
			var low := 0.0
			var fell := 0.0
			var rest := 0.0
			var top := 0.0
			var ends := 0.0
			for i in range(n):
				var a := img.get_pixel(i, 1)
				var z := img.get_pixel(i, 1 + 2 * (frames - 1))
				var piv := img.get_pixel(i, 0)
				start = maxf(start, Vector3(a.r, a.g, a.b).length())
				low = minf(low, piv.g + z.g)
				fell += z.g
				rest = maxf(rest, absf(piv.a))
				top = maxf(top, piv.g)
				ends = maxf(ends, piv.g + z.g)
			t.check(start < 0.02, "%s %s starts as the standing building (%.3f)" % [key, f[0], start])
			if f[2] == g:
				t.check(ends < 1.0 and ends < top + 0.15, "%s %s: it ends up lying low (%.2f to %.2f)" % [key, f[0], top, ends])
			else:
				t.check(fell / n < -0.05, "%s %s: the pieces come down (%.2f)" % [key, f[0], fell / n])
			t.check(rest < top + 0.1, "%s %s: nothing is left in the air (%.2f)" % [key, f[0], rest])
			t.check(low > -0.3, "%s %s: nothing ends far under the ground (%.2f)" % [key, f[0], low])
	t.check(Collapse.clip_mesh("no_such_building_t0", "volcano", 4, g) == null,
		"a building with no fall made for it says so")


# A material copied from one already on the spells' light field must not carry
# that define into the copy: the sweep would add a second and it cannot compile.
func _material(t) -> void:
	var am = load("res://render/AscensionModels.gd").new()
	var lit := Shader.new()
	lit.code = "shader_type spatial;\n#define VFX_LIGHTS\n#define ASC_SHADE\nvoid fragment() {}\n"
	for d in ["ASC_YARD", "ASC_COLLAPSE"]:
		var made: Shader = am._with_define(lit, d)
		t.check(not made.code.contains("VFX_LIGHTS"), "the light define is taken out of the %s copy" % d)
		t.check(made.code.begins_with("shader_type spatial;\n#define %s\n#define ASC_SHADE\n" % d), "...and its own put in")
		t.check(am._with_define(lit, d) == made, "...once: every copy shares it")
	var sh := FileAccess.get_file_as_string("res://render/model_ascension.gdshader")
	t.eq(sh.count("#ifdef ASC_COLLAPSE"), 5, "the shader's fall code is all behind its define")
	t.check(sh.find("collapse_rot(q, NORMAL)") < sh.find("v_nw ="), "the turn comes before the world normal is taken")


# The engine's own pieces still fly; the look only stops drawing them.
func _unseen(t) -> void:
	var src := FileAccess.get_file_as_string("res://render/BuildingDebris.gd")
	t.check(src.contains("not has_meta(&\"unseen\")"), "an unseen piece's chunk is not drawn")
	var main := FileAccess.get_file_as_string("res://Main.gd")
	var a := main.find("func _collapse_begin(")
	var b := main.find("func _collapse_turn(")
	t.check(a >= 0 and b > a, "Main starts and steps the falls")
	var body := main.substr(a, b - a)
	for bad in ["rng", "rand(", "randi", "randf", "_event_sfx"]:
		t.check(not body.contains(bad), "starting a fall draws no random number and plays nothing (%s)" % bad)


# A building on fire that goes takes its flames down with it: none goes out at once.
func _fire(t) -> void:
	var Vfx = load("res://render/vfx/BuildingFireVfx.gd")
	var c = Collapse.new()
	var m: ArrayMesh = Collapse.clip_mesh(SETS % 0, "fire", 4, 2)
	c._table = Collapse.table_of(m, "fire")
	c._width = int(m.get_meta(&"pieces"))
	c._frames = int(m.get_meta(&"frames"))
	c._fps = float(m.get_meta(&"fps"))
	c._dy.resize(c._width)
	c.of = 77
	var top := 0
	for i in range(c._width):
		if c._table.get_pixel(i, 0).g > c._table.get_pixel(top, 0).g:
			top = i
	var mid: Color = c._table.get_pixel(top, 0)
	var p := Vector3(mid.r + 0.1, mid.g, mid.b)
	t.eq(int(c.nearest_piece(p)[0]), top, "a fire on the roof goes with the roof's piece")
	t.check(c.point_on(top, p, 1.0).distance_to(p) < 0.02, "...from exactly where it stood")
	c._now = 200.0
	t.check(c.point_on(top, p, 0.35).y < p.y * 0.6, "...down to the ground")
	# The big fire in the middle stands on something: in the roof where there is one,
	# down in the yard of a building that is a ring round open ground.
	for e in [[SETS % 0, 0.6, 1.0], ["warriorhut_tribes_t3", 0.0, 0.1]]:
		var faces: PackedVector3Array = Collapse.clip_mesh(e[0], "volcano", 4, Collapse.GONE).get_faces()
		var big: Array = Vfx._sim_bodies(faces, [], 1.5, RandomNumberGenerator.new())[0]
		var part := (big[0] as Vector3).y / float(big[2])
		t.check(part >= e[1] and part <= e[2], "%s: its big fire stands at %.2f of its height" % [e[0], part])
	var pole := PackedVector3Array([Vector3(-1, 1, -1), Vector3(1, 1, -1), Vector3(0, 1, 1),
		Vector3(0, 1, 0), Vector3(0.05, 1, 0), Vector3(0, 3, 0.05)])
	var fl: Dictionary = Vfx._floors_of(pole)
	t.check(absf(Vfx._floor_at(fl, Vector3(0, 3, 0.05), 0.3, 2) - 1.0) < 0.01,
		"a fire at the tip of a pole stands on the roof below it")
	var v = Vfx.new()
	v._falls = [c]
	var b := {"bid": 77, "bodies": [], "climb": 1.12, "mesh_key": 1, "mmi": MultiMeshInstance3D.new(),
		"smoke_y": 0.0}
	b["mmi"].multimesh = MultiMesh.new()
	b["mmi"].multimesh.transform_format = MultiMesh.TRANSFORM_3D
	b["mmi"].multimesh.use_custom_data = true
	var rng := RandomNumberGenerator.new()
	c._now = 0.0
	v._hand_over(b, [[p, 0.6, 2.0, 1.0], [Vector3(9, 1, 9), 0.0, 1.0, 1.0]], rng)
	v._move_bodies(b, 0.05, 1.12)
	var full: float = b["bodies"][0]["k"]
	t.check(full > 0.8, "the first fires are at full strength at once")
	b["mesh_key"] = null                     # the building goes
	v._hand_over(b, [[Vector3.ZERO, 0.0, 0.6, 1.3]], rng)
	v._move_bodies(b, 0.05, 2.0)
	t.eq(b["bodies"].size(), 3, "the old fires burn on beside the wreck's new one")
	t.check(absf(b["bodies"][0]["k"] - full) < 0.01 and b["bodies"][0]["size"] > 1.95,
		"no drop in strength or size as the building goes")
	t.check(b["bodies"][2]["k"] < 0.1, "...while the new one grows from nothing")
	for i in range(100):
		c._now += 0.6
		v._move_bodies(b, 0.05, 2.0)
	t.check(b["bodies"][0]["foot"].y < p.y * 0.6 and b["bodies"][1]["foot"].y < 0.01,
		"one rides its piece down; one with no piece sinks to the ground")
	t.check(b["bodies"][0]["size"] < 1.0, "...and they burn lower there")
	b["mesh_key"] = 2                        # a stage still stands: the fire is up there now
	for i in range(100):
		v._move_bodies(b, 0.05, 2.0)
	t.eq(b["bodies"].size(), 1, "with a stage still standing the fallen fires die out")
	b["mmi"].free()
	v.free()
	c.free()
	t.check(FileAccess.get_file_as_string("res://Main.gd").contains("c.set_burn("),
		"Main blackens the pieces of a burning building")
