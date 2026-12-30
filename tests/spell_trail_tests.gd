extends RefCounted
#
# THE SPELL STREAKS (render/vfx/SpellTrail.gd, Godot's Trail3D): ours, so these
# hold the design. The key and its Faithful value, no menu row, the cap and the
# count, the Meteor's plume and thrown pieces and the Hurricane's wind lines
# appearing with the key on, going with it off, and freed with their owners; and
# the Hurricane's bolts hung from its own cloud.
# Headless compiles no shader: the look is checked by a render.

const SpellTrail = preload("res://render/vfx/SpellTrail.gd")
const MeteorVfx = preload("res://render/MeteorVfx.gd")
const HurricaneFx = preload("res://render/HurricaneFx.gd")
const St = preload("res://Settings.gd")
const LR = preload("res://ui/LookRows.gd")
const LightningBolt = preload("res://sim/LightningBolt.gd")
const GraphicsPrep = preload("res://ui/GraphicsPrep.gd")


func run(t) -> void:
	print("\n[spell trails]")
	_key(t)
	_cap(t)
	_meteor(t)
	_wind(t)
	_deck(t)
	_shot_plume(t)


# The Hurricane's lightning leaves the storm's own cloud: the decoded walk with
# its heights stretched, ends and plan positions kept.
func _deck(t) -> void:
	var SC = load("res://render/SpellCloud.gd")
	var was_on: bool = SC.enabled
	var was_style: String = SC.hurricane_style
	SC.enabled = true
	SC.hurricane_style = "volume"
	var h: float = HurricaneFx.bolt_deck()
	t.check(h > HurricaneFx.VOL_H0 and h < HurricaneFx.VOL_H1, "bolts start inside the cloud")
	SC.hurricane_style = "deck"
	t.eq(HurricaneFx.bolt_deck(), 0.0, "another cloud look keeps its own bolts")
	SC.hurricane_style = "volume"
	SC.enabled = false
	t.eq(HurricaneFx.bolt_deck(), 0.0, "and so does Faithful")
	SC.enabled = was_on
	SC.hurricane_style = was_style
	var g := 300
	var foot := Vector3i(5000, 6000, g)
	var r: Dictionary = LightningBolt.strike(foot + Vector3i(0, 0, LightningBolt.LIFT_UNITS), foot, g, 7)
	var s: Array = LightningBolt.stretched(r.strands, g, 1200)
	t.eq(s.size(), r.strands.size(), "every strand kept")
	var ok := true
	for i in s.size():
		var a: Array = r.strands[i]
		var b: Array = s[i]
		ok = ok and a.size() == b.size() and b[0].z == 1200 and absi(b[-1].z - g) <= 1
		for j in b.size():
			ok = ok and a[j].x == b[j].x and a[j].y == b[j].y
	t.check(ok, "from the cloud to the ground, over the same places")


func _key(t) -> void:
	var s = St.new()
	t.eq(s.get("spell_trails"), "on", "spell_trails: on by default")
	t.eq(St.LOOK_FAITHFUL["spell_trails"], "off", "spell_trails: Faithful has none")
	t.check(LR.row_for("spell_trails").is_empty(), "spell_trails: no menu row")
	s._apply_gfx_kv("spell_trails", "off")
	t.eq(s.get("spell_trails"), "off", "--gfx spell_trails=off")
	s._apply_gfx_kv("spell_trails", "1")
	t.eq(s.get("spell_trails"), "on", "--gfx spell_trails=1")


func _cap(t) -> void:
	var holder := Node3D.new()
	t.root.add_child(holder)
	var before: int = SpellTrail.live()
	var m := SpellTrail.material(Color.WHITE, Color.BLACK, 1.0, 1.0)
	var made: Array = []
	for i in SpellTrail.MAX_LIVE + 5:
		var tr := SpellTrail.make(holder, m, 0.1, 1.0, Vector3.ZERO)
		if tr != null:
			made.append(tr)
	t.eq(SpellTrail.live(), SpellTrail.MAX_LIVE, "the cap holds")
	t.eq(made.size(), SpellTrail.MAX_LIVE - before, "...and past it make() returns null")
	t.check(m in GraphicsPrep.materials_of(made[0]), "the shader list sees a trail's material")
	t.eq((made[0] as Trail3D).limit_mode, Trail3D.LIMIT_MODE_MAX_LENGTH,
		"length limited: a held effect keeps its streaks")
	holder.free()
	t.eq(SpellTrail.live(), before, "freed with their owner, and uncounted")


func _meteor(t) -> void:
	var before: int = SpellTrail.live()
	var was: bool = SpellTrail.enabled
	SpellTrail.enabled = true
	var n = MeteorVfx.new()
	t.root.add_child(n)
	n._fall_s = 2.5
	n._start = Vector3(10, 7, 0)
	n._target = Vector3.ZERO
	n.age = 1.0
	n._advance_trails()
	var pm: ShaderMaterial = n._plume_mat
	t.check(n._plume != null and n._plume.visible, "one plume behind the falling rock")
	var f1: float = pm.get_shader_parameter("flown")
	n.age = 1.5
	n._advance_trails()
	t.check(float(pm.get_shader_parameter("flown")) > f1, "it follows the rock down")
	t.check(pm in GraphicsPrep.materials_of(n._plume), "the shader list sees the plume")
	n._impact_at = 2.5
	n.age = 2.6
	n._advance_trails()
	t.eq(n._shards.size(), MeteorVfx.SHARD_N, "pieces thrown at the strike")
	t.check(n._plume.visible and is_equal_approx(float(pm.get_shader_parameter("after")), 0.1),
		"the plume hangs there after the strike")
	n.age = 2.5 + MeteorVfx.SHARD_S + 0.01
	n._advance_trails()
	t.eq(n._shards.size(), 0, "the pieces burn out")
	n.age = 2.5 + MeteorVfx.PLUME_LIFE_S + 0.01
	n._advance_trails()
	t.check(not n._plume.visible, "the plume wears away")
	n._impact_at = -1.0
	n.age = 1.0
	n._advance_trails()
	SpellTrail.enabled = false
	n._advance_trails()
	t.check(n._plume == null, "switching the key off removes it live")
	var up: Vector3 = MeteorVfx.shard_offset(Vector3(1, MeteorVfx.SHARD_G, 0), 1.0)
	t.check(is_equal_approx(up.y, MeteorVfx.SHARD_G * 0.5) and is_equal_approx(up.x, 1.0),
		"a piece flies a ballistic arc")
	n.free()
	SpellTrail.enabled = was
	_drain(t, before)


func _wind(t) -> void:
	var before: int = SpellTrail.live()
	var was: bool = SpellTrail.enabled
	SpellTrail.enabled = true
	var h = HurricaneFx.new()
	t.root.add_child(h)
	h._shown = 1.0
	h._drive_wind(0.016)
	t.eq(h._wind.size(), HurricaneFx.WIND_N, "wind lines round the eye")
	var w: Dictionary = h._wind[0]
	var a0: float = w["a"]
	w["age"] = 0.0
	h._drive_wind(0.05)
	t.check(float(w["a"]) > a0, "they turn the way the rain does")
	SpellTrail.enabled = false
	h._drive_wind(0.016)
	t.eq(h._wind.size(), 0, "switching the key off removes them live")
	var calm = HurricaneFx.make_calm(6.0, 8.0)
	t.root.add_child(calm)
	SpellTrail.enabled = true
	calm._drive_wind(0.016)
	t.eq(calm._wind.size(), 0, "none in the calm (Thunderstorm) mode")
	calm.free()
	h.free()
	SpellTrail.enabled = was
	_drain(t, before)


# Trails queued for freeing leave the count when they leave the tree.
func _drain(t, before: int) -> void:
	t.check(SpellTrail.live() <= before, "none left counted once the owner is freed")


# The spell shot's trial "plume" (SpellShotVfx.PLUME): the centre line it hands
# the shader follows a bent path, starts and ends on it, and shrugs off jitter;
# the trail is shown once the head is placed, follows it, and clears itself.
func _shot_plume(t) -> void:
	var SV = load("res://render/vfx/SpellShotVfx.gd")
	var SS = load("res://sim/SpellShot.gd")
	t.check(FileAccess.file_exists(SV.PLUME_SHADER), "the plume shader exists")
	t.check(SV.uses_rope("plume"), "plume is drawn by SpellShotVfx")
	t.close(SV.path_lift("swamp", 9.0, 0.02), 0.09, 1e-6,
		"the trail's middle is half a spark sprite above the path, as the original's is")
	t.eq(SV.path_lift("reinc_stone", 9.0, 0.02), 0.0, "...but not a rite's stone shots")
	var pts: Array = []
	for i in range(101):
		var f := float(i) / 100.0
		var jit := 0.03 if i % 2 == 0 else -0.03
		pts.append([Vector3(f * 10.0, sin(f * PI) * 0.8 + jit, 3.0), 0.0, 0.0])
	var p: Dictionary = SV.plume_path(pts)
	t.eq(p.bend.size(), SV.PLUME_BENDS, "one bend for each step the shader reads")
	t.close(p.length, 10.0, 0.01, "the chord spans the path")
	var worst := 0.0
	for i in range(SV.PLUME_BENDS):
		var f2 := float(i) / float(SV.PLUME_BENDS - 1)
		var at: Vector3 = p.start + p.dir * (f2 * float(p.length)) + p.bend[i]
		worst = maxf(worst, at.distance_to(Vector3(f2 * 10.0, sin(f2 * PI) * 0.8, 3.0)))
	t.check(worst < 0.08, "the centre line keeps to the path (worst %.3f wu)" % worst)
	var m: Node3D = SV.new()
	var shot := {"spell": "swamp"}
	var turn := 0.083
	for k in range(2):
		var fed: Array = []
		for i in range(SS.BOLT_SUBSTEPS):
			fed.append(Vector3(float(k * SS.BOLT_SUBSTEPS + i) * 0.137, 1.0, 0.0))
		m.feed(shot, "plume", fed, 7.0 * turn, turn, false)
	var r: Dictionary = m._ropes[int(shot["rope_fx"])]
	t.check(not r.mesh.visible, "no trail before the head is placed")
	m.place_head(shot, Vector3(3.0, 1.0, 0.0))
	t.check(r.mesh.visible, "...then it shows")
	t.eq(r.head_mat.shader.resource_path, SV.GLOW_SHADER, "its head glow melts into the land")
	t.close(float(r.mat.get_shader_parameter("flown")), 3.0, 1e-4, "...reaching to the head")
	t.eq(r.mat.get_shader_parameter("c_glow"), SV.tint_for("swamp")[1], "...in the spell's colour")
	m.feed(shot, "plume", [Vector3(5.5, 1.0, 0.0)], 7.0 * turn, turn, true)
	var soft := 0
	for it in m._items:
		if it.mat != null and it.mat.shader.resource_path == SV.GLOW_SHADER \
				and float(it.mat.get_shader_parameter("ground")) == 1.0:
			soft += 1
	t.eq(soft, 2, "the launch and the landing light the land, with no hard-cut card")
	var g := 0
	while m.live_count() > 0 and g < 200:
		m.tick(0.05)
		g += 1
	t.check(g > 8 and g < 40, "...and it clears itself after the landing (%d steps)" % g)
	m.free()
	_starburst(t)


# Hypnotism's starburst sits on the end of a trail of ours, and stands where the
# original stands it under `original`. The run's record is the same either way.
func _starburst(t) -> void:
	var main = load("res://Main.gd").new()
	main.settings = load("res://Settings.gd").new()
	var run := {"land": Vector3i(100, 200, 64)}
	t.check(main._fx_run_on_trail(run), "the starburst sits on the trail's end by default")
	t.check(not main._fx_run_on_trail({}), "...and no other effect run is moved")
	main.settings.apply_preset("faithful")
	t.check(not main._fx_run_on_trail(run), "Faithful keeps the original's place for it")
	var m: ShaderMaterial = main._burst_sprite_material(ImageTexture.new())
	t.eq(m.get_shader_parameter("clear_ground"), 1.0, "its lower half is drawn over the ground")
	t.check("uniform float clear_ground = 0.0" in FileAccess.get_file_as_string("res://render/sunk_sprite.gdshader"),
		"...and every sprite of the original's keeps its own depth")
	main.free()
