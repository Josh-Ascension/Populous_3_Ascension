extends RefCounted
#
# The PROTOTYPES on top of the sparkle spell shot (OURS; Settings.sparkle_plus,
# render/vfx/SpellShotVfx.gd PLUS_CHOICES, docs/ascension/spell_rope_review/).
# run_tests.gd's test_sparkle_plus hands itself in as `t`.
#
# Through the real code: the key (off by default, --gfx only, not a look key,
# no Options row); that the plain shaders compile none of it and the rite's
# chain never takes it; each prototype's own effect on a fed rope; a clean end.

const SpellShotVfx = preload("res://render/vfx/SpellShotVfx.gd")
const SpellShot = preload("res://sim/SpellShot.gd")
const VfxLights = preload("res://render/VfxLights.gd")
const Settings = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")

const TURN := 1.0 / 12.0


func run(t) -> void:
	print("\n[sparkle plus]")
	_key(t)
	_shaders(t)
	_ropes(t)
	_light(t)


func _key(t) -> void:
	var s = Settings.new()
	t.eq(s.get("sparkle_plus"), "off", "sparkle_plus: off by default")
	t.eq(Settings.SPARKLE_PLUS_CHOICES, SpellShotVfx.PLUS_CHOICES, "Settings and the node agree on its choices")
	t.eq(Settings.SPARKLE_PLUS_CHOICES, ["off", "glow", "light", "character", "burst", "all"], "...which are")
	t.check(FileAccess.get_file_as_string("res://Settings.gd").contains(
		'"sparkle_plus": sparkle_plus = v if v in SPARKLE_PLUS_CHOICES else "off"'),
		"--gfx sparkle_plus=<v> reaches it, and a bad value falls back to off")
	t.check("sparkle_plus" in Settings.look_keys(), "it is a look key (Faithful turns it off)")
	t.check(Settings.LOOK_FAITHFUL.get("sparkle_plus", "") == "off", "...whose faithful value is off")
	var spr: Dictionary = LookRows.row_for("sparkle_plus")
	t.check(not spr.is_empty() and spr["group"] == "Spells", "it has a Spells row on the Ascension page")
	t.check(not spr.is_empty() and spr["choices"] == Settings.SPARKLE_PLUS_CHOICES, "...offering every extra")
	t.eq(s.get("spell_shot_vfx"), "plume", "the spell shot's default is unchanged")
	s.apply_preset("faithful")
	t.eq(s.get("spell_shot_vfx"), "original", "Faithful draws the decoded sparks, so the key is inert there")
	t.eq(s.get("sparkle_plus"), "off", "...and the preset leaves it off")
	t.check(FileAccess.get_file_as_string("res://Main.gd").contains(
		"_spell_rope.plus = String(settings.sparkle_plus)"), "Main hands the key to the rope node")
	for p in SpellShotVfx.PLUS_CHOICES:
		t.eq(SpellShotVfx.plus_for(SpellShotVfx.SPARKLE, "reinc_stone", p), "off",
			"the rite's chain never takes %s" % p)
		for v in [SpellShotVfx.RIBBON, SpellShotVfx.MOTES, SpellShotVfx.WEAVE, SpellShotVfx.RITE]:
			t.eq(SpellShotVfx.plus_for(v, "swamp", p), "off", "%s never takes %s" % [v, p])
		t.eq(SpellShotVfx.plus_for(SpellShotVfx.SPARKLE, "swamp", p), p, "a spell's sparkle shot takes %s" % p)
	t.eq(SpellShotVfx.plus_for(SpellShotVfx.SPARKLE, "swamp", "?"), "off", "an unknown value is off")
	for f in ["glow", "light", "character", "burst"]:
		t.check(SpellShotVfx.plus_has("all", f) and SpellShotVfx.plus_has(f, f), "all and %s turn %s on" % [f, f])
		t.check(not SpellShotVfx.plus_has("off", f), "off does not")
	t.check(not SpellShotVfx.plus_has("glow", "burst"), "one prototype does not turn on another")
	for sp in SpellShotVfx.SPELL_FAMILY:
		t.eq(SpellShotVfx.shed_for(sp).size(), 6, "%s has a shed row" % sp)
		t.eq(SpellShotVfx.burst_for(sp).size(), 6, "%s has a burst row" % sp)
	t.check(SpellShotVfx.shed_for("firestorm")[3].y > 0.0, "fire's shed glints rise (embers)")
	t.check(SpellShotVfx.shed_for("swamp")[3].y < 0.0, "swamp's fall (drips)")
	t.check(SpellShotVfx.shed_for("swarm")[2] > 0.0, "swarm's buzz")
	t.eq(SpellShotVfx.shed_for("lightning")[5], 1.0, "Lightning's crackle")


# The plain shaders (and so the baseline sparkle and the rite) compile none of
# the plus paths: every plus uniform sits inside an #ifdef SPARKLE_PLUS block.
func _shaders(t) -> void:
	for path in [SpellShotVfx.SPARKLE_SHADER, SpellShotVfx.THREAD_SHADER]:
		var src := FileAccess.get_file_as_string(path)
		var inside := false
		var leaked := 0
		var re := RegEx.new()
		re.compile("\\b(hdr|soft|shade|crackle|shed_\\w+|depth_tex|blend_premul_alpha|v_front|v_half)\\b")
		for line in src.split("\n"):
			var l := line.strip_edges()
			if l.begins_with("#ifdef SPARKLE_PLUS"):
				inside = true
			elif l.begins_with("#else") or l.begins_with("#endif"):
				inside = false
			elif not inside and not l.begins_with("//") and re.search(l.split("//")[0]) != null:
				leaked += 1
		t.eq(leaked, 0, "%s: no plus code outside #ifdef SPARKLE_PLUS" % path.get_file())
		t.check(not src.contains("#define SPARKLE_PLUS"), "...and the file does not define it")
		var sh: Shader = SpellShotVfx.plus_shader(path)
		t.check(sh.code.split("\n")[1] == "#define SPARKLE_PLUS", "the plus variant defines it after shader_type")
		t.check(sh != load(path), "...as its own Shader")
		t.check(SpellShotVfx.plus_shader(path) == sh, "...built once")
	t.check(FileAccess.file_exists(SpellShotVfx.RING_SHADER), "the landing ring's shader exists")


func _pts(n: int, x0 := 0.0) -> Array:
	var pts: Array = []
	for i in range(n):
		pts.append(Vector3(x0 + 0.1 * i, 0.5, 0))
	return pts


func _fly(m: Node3D, spell: String, p: String) -> Dictionary:
	m.plus = p
	var shot := {"spell": spell}
	m.feed(shot, SpellShotVfx.SPARKLE, _pts(SpellShot.BOLT_SUBSTEPS), 7.0 * TURN, TURN, false)
	return {"shot": shot, "r": m._ropes[int(shot["rope_fx"])]}


func _ropes(t) -> void:
	var n := SpellShot.BOLT_SUBSTEPS
	var m: Node3D = SpellShotVfx.new()
	# off: the baseline, untouched.
	var f := _fly(m, "swamp", "off")
	var r: Dictionary = f.r
	t.check(r.glint_mat.shader == load(SpellShotVfx.SPARKLE_SHADER), "off: the plain glint shader")
	t.check(r.mat.shader == load(SpellShotVfx.THREAD_SHADER), "off: the plain thread shader")
	t.eq(r.glints.multimesh.instance_count, n + 1, "off: one glint per trail point, plus the head")
	t.close(float(r.keep), float(r.life), 1e-9, "off: a point is kept for the decoded spark life")
	t.check(not r.light and not r.burst, "off: no light, no burst")
	m.feed(f.shot, SpellShotVfx.SPARKLE, [Vector3(3, 0, 0)], 7.0 * TURN, TURN, true)
	var base_items: int = m._items.size()
	# The rite with every prototype asked for: still the baseline.
	f = _fly(m, "reinc_stone", "all")
	r = f.r
	t.check(r.glint_mat.shader == load(SpellShotVfx.SPARKLE_SHADER), "the rite under all: the plain shader")
	t.eq(r.glints.multimesh.instance_count, n + 1, "...no shed glints")
	t.eq(r.tint, SpellShotVfx.TINTS["gold"], "...its own gold")
	m.release(f.shot)
	# glow
	f = _fly(m, "swamp", "glow")
	r = f.r
	t.check(r.glint_mat.shader == SpellShotVfx.plus_shader(SpellShotVfx.SPARKLE_SHADER), "glow: the plus glint shader")
	t.check(float(r.glint_mat.get_shader_parameter("hdr")) > 1.25, "glow: the cores are written above the glow threshold (1.25)")
	t.eq(float(r.glint_mat.get_shader_parameter("soft")), 1.0, "glow: the soft fade is on")
	t.check(float(r.glint_mat.get_shader_parameter("shade")) > 0.0, "glow: the dark underlay is on")
	t.eq(r.glints.multimesh.instance_count, n + 1, "glow: no shed glints")
	t.eq(r.tint, SpellShotVfx.tint_for("swamp"), "glow: the spell's own tint")
	t.close(float(r.life), 7.0 * TURN, 1e-9, "glow: the decoded spark life is unchanged")
	m.release(f.shot)
	# character
	f = _fly(m, "swarm", "character")
	r = f.r
	var shed: Array = SpellShotVfx.shed_for("swarm")
	t.eq(r.glints.multimesh.instance_count, 2 * n + 1, "character: a shed glint per trail point")
	t.close(float(r.keep), float(r.life) * float(shed[0]), 1e-9, "character: points are kept for the shed glints' life")
	t.eq(float(r.glint_mat.get_shader_parameter("shed_buzz")), float(shed[2]), "character: the family's buzz reaches the shader")
	t.eq(r.glint_mat.get_shader_parameter("hdr"), null, "character: glow's HDR is not set")
	var sc: Color = SpellShotVfx.shed_custom(r.pts[5], float(shed[4]))
	var gc: Color = SpellShotVfx.glint_custom(r.pts[5])
	t.eq(sc.a, 2.0, "a shed glint is flagged w = 2")
	t.eq(sc.r, gc.r, "...born with its trail point")
	t.check(sc.b < gc.b, "...smaller than the chain's glint")
	t.check(sc.g != gc.g, "...with its own seed")
	var bolt := _fly(m, "lightning", "character")
	t.check(float(bolt.r.mat.get_shader_parameter("crackle")) > 0.0, "character: Lightning's thread crackles")
	t.eq(f.r.mat.get_shader_parameter("crackle"), 0.0, "...and Swarm's does not")
	m.release(bolt.shot)
	m.release(f.shot)
	# burst
	f = _fly(m, "swamp", "burst")
	var before: int = m._items.size()
	m.feed(f.shot, SpellShotVfx.SPARKLE, [Vector3(3, 0, 0)], 7.0 * TURN, TURN, true)
	t.eq(m._items.size() - before, 3, "burst: a flash, a ring and a spray land")
	t.check(base_items >= 2, "(the baseline lands a flash and a spray)")
	var ring_n := 0
	for it in m._items:
		if it.mat != null and (it.mat as ShaderMaterial).shader == load(SpellShotVfx.RING_SHADER):
			ring_n += 1
			t.check(absf((it.node as Node3D).rotation.x + PI * 0.5) < 1e-5, "the ring lies flat on the ground")
	t.eq(ring_n, 1, "burst: one ring")
	# all, and a prewarm, then everything runs out.
	f = _fly(m, "firestorm", "all")
	t.check(f.r.burst and f.r.light, "all: light and burst")
	t.eq(f.r.glints.multimesh.instance_count, 2 * n + 1, "all: shed glints")
	m.place_head(f.shot, Vector3(1, 0.5, 0))
	m.feed(f.shot, SpellShotVfx.SPARKLE, [Vector3(3, 0, 0)], 7.0 * TURN, TURN, true)
	m.plus = "all"
	m.prewarm(SpellShotVfx.SPARKLE, Vector3(0, -50, 0), Vector3.RIGHT)
	var g := 0
	while m.live_count() > 0 and g < 400:
		m.tick(0.05)
		g += 1
	t.eq(m.live_count(), 0, "every plus rope, ring and spray runs out (%d steps)" % g)
	t.check(g < 60, "...within three seconds")
	# The bench feeds real ropes and they too end.
	m.plus = "all"
	for i in range(30):
		m.stress(TURN, 6, SpellShotVfx.SPARKLE, Vector3.ZERO, TURN)
	t.check(m._ropes.size() >= 1, "the bench (--rope-stress) flies ropes")
	m.free()


# light: the head carries a tracked light, the arrival flashes one, and the
# prewarm lights nothing.
func _light(t) -> void:
	var was = VfxLights.shared
	var vl = VfxLights.new()
	vl.enabled = true
	VfxLights.shared = vl
	var m: Node3D = SpellShotVfx.new()
	m.plus = "light"
	m.prewarm(SpellShotVfx.SPARKLE, Vector3(0, -50, 0), Vector3.RIGHT)
	t.eq(vl.live_count(), 0, "the prewarm lights nothing")
	var f := _fly(m, "swamp", "light")
	t.eq(vl.live_count(), 0, "no light before the head is drawn")
	m.place_head(f.shot, Vector3(10.5, 0.5, -20.25))
	t.eq(vl.live_count(), 1, "light: the head carries one light")
	var l: Dictionary = vl._lights[0]
	t.close(float(l.x), 10.5, 1e-5, "...at the head's grid x")
	t.close(float(l.y), 20.25, 1e-5, "...and grid y (world -z)")
	m.place_head(f.shot, Vector3(11.5, 0.5, -20.25))
	t.eq(vl.live_count(), 1, "...the same light, moved")
	t.close(float(vl._lights[0].x), 11.5, 1e-5, "...to the new head position")
	m.feed(f.shot, SpellShotVfx.SPARKLE, [Vector3(13, 0, -20)], 7.0 * TURN, TURN, true)
	t.eq(int(vl.counters["added"]), 2, "the arrival adds a flash of light")
	var off := _fly(m, "swamp", "off")
	m.place_head(off.shot, Vector3(1, 0, 0))
	t.eq(int(vl.counters["added"]), 2, "the baseline adds no light")
	m.free()
	VfxLights.shared = was
