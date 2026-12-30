extends RefCounted
#
# The Ascension look of the REINCARNATION RITE (OURS; Settings.rite_vfx,
# render/vfx/RiteVfx.gd, docs/ascension/README.md "The reincarnation rite").
# run_tests.gd's test_rite_vfx hands itself in as `t`.
#
# Through the real code: the look key and its Options row; the node's beats and
# its clean end; the cord variant of the spell rope; the soft disturbed-earth
# mark; that nothing writes the world; and that the two shaders' ring constants
# are the sim's (parsed from the files and held to sim/ReincarnationSite.gd, so
# the drawn heads stand where the decoded ones do).

const PopWorld = preload("res://sim/World.gd")
const ReincSite = preload("res://sim/ReincarnationSite.gd")
const RiteVfx = preload("res://render/vfx/RiteVfx.gd")
const SpellShotVfx = preload("res://render/vfx/SpellShotVfx.gd")
const SpellShot = preload("res://sim/SpellShot.gd")
const GroundDisturb = preload("res://render/GroundDisturb.gd")
const Settings = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")


func run(t) -> void:
	print("\n[rite vfx]")
	_key(t)
	_shader_constants(t)
	_node(t)
	_cord(t)
	_sparkle(t)
	_marker(t)
	_disturb(t)
	_main_hooks(t)


func _key(t) -> void:
	var k := "rite_vfx"
	var s = Settings.new()
	t.eq(s.get(k), "ascension", "rite_vfx: ascension is the Ascension default")
	t.eq(Settings.RITE_VFX_CHOICES, ["original", "ascension"], "...its choices")
	t.check(k in Settings.look_keys(), "rite_vfx is a look key")
	s.apply_preset("faithful")
	t.eq(s.get(k), "original", "the faithful preset draws the decoded rite")
	s.set_look("ascension")
	t.eq(s.get(k), "ascension", "flipping back restores the Ascension value")
	s.set_look("faithful")
	t.eq(s.get(k), "original", "...and the live toggle flips it again")
	for v in Settings.RITE_VFX_CHOICES:
		t.check(s.set_look_value(k, v), "the row can set %s" % v)
		t.eq(s.get(k), v, "...and it sticks")
	var row: Dictionary = LookRows.row_for(k)
	t.check(not row.is_empty(), "an Options row exists for rite_vfx")
	if not row.is_empty():
		t.eq(row["group"], "Effects", "...in the Effects group")
		t.eq(row["choices"], ["ascension", "original"], "...offering Ascension and Original")
	t.check(RiteVfx.uses("ascension") and not RiteVfx.uses("original"),
		"only \"ascension\" takes the rite from the decoded sprites")
	t.check(not ("rite" in Settings.SPELL_SHOT_VFX_CHOICES),
		"the rite's cord is not a spell_shot_vfx choice (rite_vfx owns it)")


static func _const(src: String, name: String) -> float:
	var at := src.find("const float %s = " % name)
	if at < 0:
		return NAN
	var a := at + ("const float %s = " % name).length()
	return float(src.substr(a, src.find(";", a) - a))


# The shaders place the 32 heads from four constants. Held to the sim's.
func _shader_constants(t) -> void:
	var da := TAU / float(ReincSite.ANGLE_UNITS)
	for f in [RiteVfx.GROUND_FILE, RiteVfx.GLINT_FILE]:
		var src := FileAccess.get_file_as_string(f)
		t.check(not src.is_empty(), "%s exists" % f.get_file())
		var adv := _const(src, "ADV")
		var sp := _const(src, "SP")
		var grow := _const(src, "GROW")
		var cap := _const(src, "CAP")
		t.close(adv, float(ReincSite.SPARKLE_ADVANCE) * da, 1e-4, "%s: the ring turns 91/2048 a think" % f.get_file())
		t.close(sp, float(ReincSite.SPARKLE_SPACING) * da, 1e-4, "...heads 64/2048 apart")
		t.close(grow, float(ReincSite.FLATTEN_GROW) / float(ReincSite.UNITS_PER_CELL), 1e-6, "...growing 160 units a think")
		t.close(cap, float(ReincSite.RING_CAP) / float(ReincSite.UNITS_PER_CELL), 1e-6, "...to 2048 units")
		# The shader's polar at whole thinks against sparkle_pos (x on SIN).
		var worst := 0.0
		for turn in [1, 2, 5, 11, 12, 16, 20]:
			for i in [0, 7, 31]:
				var r := minf((float(turn) + 1.0) * grow, cap)
				var a := float(turn) * adv + float(i) * sp
				var p: Vector2 = ReincSite.sparkle_pos(0, 0, i, turn)
				worst = maxf(worst, p.distance_to(Vector2(sin(a) * r, cos(a) * r)))
		t.check(worst < 0.02, "...and its heads stand on sparkle_pos (worst %.4f cell)" % worst)
	t.eq(RiteVfx.HEADS, ReincSite.SPARKLE_COUNT, "32 heads")


func _node(t) -> void:
	var w := PopWorld.new()
	for i in range(w.alt.size()):
		w.alt[i] = 64 + (i * 37) % 300
	var before := w.alt.duplicate()
	var rec := {"cx": 40, "cy": 41, "phase": "flatten"}
	var rec_before := rec.duplicate(true)
	var n: Node3D = RiteVfx.new()
	n.setup(w, rec, RiteVfx.ASCENSION)
	t.check(n._gmat != null and n._gmat.shader != null, "the ground patch carries the rite shader")
	t.eq(n._glints.multimesh.instance_count, 32, "one MultiMesh of 32 glints")
	t.check(not n._glints.visible, "...hidden until the heads live")
	_on_anchor(t, n, true, "the rite's ground ring")
	for f in [["Swamp", "murky", true], ["Quake", "ascension", false]]:
		var e: Node3D = load("res://render/vfx/%sVfx.gd" % f[0]).new()
		e.setup(w, {"cx": 40, "cy": 41}, f[1])
		_on_anchor(t, e, f[2], "%s's ground" % f[0])
		e.free()
	t.check(n.frame(0.016), "an idle node stays (the cast is still running)")
	t.close(float(n._gmat.get_shader_parameter("ring")), 0.0, 1e-6, "no ring light before the first think")
	# The ring: eased half a think either side of the decoded step.
	for turn in range(1, 21):
		n.ring_turn(turn)
		if turn in [1, 20]:
			t.close(n.turn_f(), float(turn) - 0.5, 1e-6, "think %d starts half a think behind" % turn)
		n.frame(RiteVfx.TURN_S * 0.5)
		if turn in [1, 9, 20]:
			t.close(n.turn_f(), float(turn), 1e-4, "...is on the decoded position mid-think (%d)" % turn)
		n.frame(RiteVfx.TURN_S * 0.5)
		n.frame(RiteVfx.TURN_S)          # a late think never runs ahead
		if turn == 20:
			t.close(n.turn_f(), 20.5, 1e-4, "...and never runs more than half a think ahead")
	if GlobeMesh.flat:
		t.check(n._glints.visible, "the glints show while the ring lives")
	t.close(float(n._gmat.get_shader_parameter("ring")), 1.0, 1e-6, "the ring is at full level")
	t.check(n._motes.emitting, "motes lift off the rim")
	n.ring_end()
	t.check(not n._motes.emitting, "the heads die: the motes stop")
	var g := 0
	while float(n._gmat.get_shader_parameter("ring")) > 0.0 and g < 100:
		n.frame(0.05)
		g += 1
	t.close(float(g) * 0.05, RiteVfx.RING_FADE_S, 0.06, "the ring fades over the trail copies' 6 turns")
	t.check(not n._glints.visible, "...and the glints go with it")
	# The stones.
	var loud: float = n.stone_landed(7, 38, 43, true)
	var soft: float = n.stone_landed(6, 37, 41, false)
	t.check(loud > soft and soft > 0.0, "a sounding arrival asks for the harder camera impulse")
	t.check(loud <= RiteVfx.KICK_CAP, "...a light one")
	var st: Array = n._gmat.get_shader_parameter("stone")
	t.eq(Vector2(st[7].x, st[7].y), Vector2(-2, 2), "the stone's break is drawn at its cell")
	t.eq(st[7].w, 1.0, "...live")
	t.eq(n._bursts.size(), 2, "one set of emitters a stone")
	t.eq((n._bursts[0]["nodes"] as Array).size(), 4, "...clods, crumbling soil, dust, and the sparks")
	n.frame(RiteVfx.RISE_S + 0.01)
	var crumble: GPUParticles3D = n._bursts[0]["nodes"][1]
	t.check(not crumble.emitting, "the soil stops crumbling when the rise ends (16 turns)")
	n.frame(RiteVfx.BURST_LINGER_S)
	n.frame(0.01)
	t.eq((n._bursts[0]["nodes"] as Array).size(), 0, "spent emitters are freed")
	# The end.
	n.finish()
	g = 0
	while n.frame(0.1) and g < 400:
		g += 1
	t.check(g > 20 and g < 200, "after the order ends the node runs out by itself (%.1f s)" % (g * 0.1))
	t.close(float(n._gmat.get_shader_parameter("wash")), 0.0, 1e-6, "...with its light gone")
	t.eq(w.alt, before, "nothing wrote the world")
	t.eq(rec, rec_before, "...or the rite's record")
	n.free()


# A ground patch's UV is the shader's distance from the effect's centre. For an
# effect centred on a THING's cell it must be zero where things stand (the patch
# node rides CELL_SHIFT behind that grid); a ground-shaping one counts from the
# altitude point it moves.
func _on_anchor(t, n: Node3D, things: bool, what: String) -> void:
	if not GlobeMesh.flat:
		return
	var arr: Array = (n._patches[0]["mi"] as MeshInstance3D).mesh.surface_get_arrays(0)
	var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
	var back := GlobeMesh.CELL_SHIFT if things else 0.0
	if things:
		# On the drawn ground exactly, so the shader needs no pull that would
		# paint it over the foot of what stands there.
		t.eq(GlobeMesh.SUBDIV, 2, "%s: _half_cells is the terrain's own subdivision" % what)
		var off := 0.0
		for v in vs:
			off = maxf(off, absf(v.y - GlobeMesh.alt_bilinear_raw(n.world, n.ax + v.x, n.ay - v.z)
				/ float(PopWorld.MAX_ALT) * GlobeMesh.height_wu()))
		t.check(off < 1e-4, "%s lies on the drawn ground at every half cell" % what)
		t.check(float((n._patches[0]["mat"] as ShaderMaterial).get_shader_parameter("depth_pull")) < 0.05,
			"%s is not pulled over what stands in it" % what)
	var worst := 0.0
	for i in range(vs.size()):
		worst = maxf(worst, (uv[i] - (Vector2(vs[i].x, -vs[i].z) - Vector2.ONE * back)).length())
	t.check(worst < 1e-5, "%s is centred on the %s" % [what,
		"cell people stand in" if things else "altitude point it moves"])


func _cord(t) -> void:
	t.check(SpellShotVfx.uses_rope(SpellShotVfx.RITE), "the rite's cord is a rope")
	var m: Node3D = SpellShotVfx.new()
	var shot := {"spell": "reinc_stone"}
	var turn := 1.0 / 12.0
	var decoded := 4.0 * turn                # the rite spark's 4 thinks
	m.feed(shot, SpellShotVfx.RITE, [Vector3.ZERO, Vector3(0.2, 0, 0), Vector3(0.4, 0, 0)],
		decoded, turn, false)
	var r: Dictionary = m._ropes[int(shot["rope_fx"])]
	t.check(float(r.life) >= SpellShotVfx.RITE_HOLD_S and float(r.life) > decoded,
		"the cord holds past the decoded spark life")
	t.check(r.motes != null, "...sheds motes")
	t.eq(float(r.mat.get_shader_parameter("hold")), 1.0, "...and asks the shader to hold")
	var verts: PackedVector3Array = r.mesh.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	t.eq(verts.size(), 3 * 2 * 4, "a core and three strands")
	m.place_head(shot, Vector3(1, 0, 0))
	t.check(r.head.position.y > 0.0, "its head rides clear of the ground")
	m.feed(shot, SpellShotVfx.RITE, [Vector3(0.6, 0, 0)], decoded, turn, true)
	t.check(not shot.has("rope_fx"), "the arrival releases it")
	var g := 0
	while m.live_count() > 0 and g < 200:
		m.tick(0.05)
		g += 1
	t.eq(m.live_count(), 0, "the cord and its flashes run out (%d steps)" % g)
	m.free()


# The rite's stone shots under rite_vfx=ascension: the original's spark chain
# made finer (SpellShotVfx.SPARKLE). One glint per decoded trail point, living
# the DECODED spark life (no hold), a single thin thread, no strands, no motes.
func _sparkle(t) -> void:
	var s = Settings.new()
	t.eq(s.get("rite_rope"), "sparkle", "rite_rope: the sparkle chain is the default")
	t.eq(Settings.RITE_ROPE_CHOICES, ["sparkle", "cord"], "...its choices")
	t.eq(SpellShotVfx.rite_variant("sparkle"), SpellShotVfx.SPARKLE, "sparkle draws the sparkle chain")
	t.eq(SpellShotVfx.rite_variant("cord"), SpellShotVfx.RITE, "cord keeps the earlier cord for A/B")
	t.eq(SpellShotVfx.rite_variant("?"), SpellShotVfx.SPARKLE, "an unknown value draws the sparkle chain")
	t.check(FileAccess.get_file_as_string("res://Settings.gd").contains(
		'"rite_rope": rite_rope = v if v in RITE_ROPE_CHOICES else "sparkle"'),
		"--gfx rite_rope=cord reaches it, and a bad value falls back to sparkle")
	t.check(not ("rite_rope" in Settings.look_keys()), "...it is not a look key: rite_vfx is the look, and gates it")
	t.check(LookRows.row_for("rite_rope").is_empty(), "rite_rope has no Options row (A/B only)")
	t.check("sparkle" in Settings.SPELL_SHOT_VFX_CHOICES, "sparkle is also a spell_shot_vfx choice")
	t.eq(s.get("spell_shot_vfx"), "plume", "...but not the spell shot's default")
	t.check(SpellShotVfx.uses_rope(SpellShotVfx.SPARKLE), "the sparkle chain takes the shot from the sprites")
	for f in [SpellShotVfx.SPARKLE_SHADER, SpellShotVfx.THREAD_SHADER]:
		t.check(FileAccess.file_exists(f), "%s exists" % f.get_file())
	var m: Node3D = SpellShotVfx.new()
	var shot := {"spell": "reinc_stone"}
	var turn := 1.0 / 12.0
	var decoded := 4.0 * turn                # the rite spark's 4 thinks
	var pts: Array = []
	for i in range(SpellShot.BOLT_SUBSTEPS):
		pts.append(Vector3(0.1 * i, 0, 0))
	m.feed(shot, SpellShotVfx.SPARKLE, pts, decoded, turn, false)
	var r: Dictionary = m._ropes[int(shot["rope_fx"])]
	t.close(float(r.life), decoded, 1e-9, "a glint lives the decoded spark life, no hold")
	t.eq(float(r.glint_mat.get_shader_parameter("life")), decoded, "...and the shader is told so")
	t.check(r.motes == null, "it sheds no motes")
	t.eq(r.tint, SpellShotVfx.TINTS["gold"], "the rite's sparkles are the original spark's gold")
	var mm: MultiMesh = r.glints.multimesh
	t.eq(mm.instance_count, SpellShot.BOLT_SUBSTEPS + 1, "one glint per decoded trail point, plus the head")
	# (The headless renderer keeps no MultiMesh buffer to read back: the rows
	# are checked where they are made.)
	t.eq(r.pts[7][0], pts[7], "each glint sits ON its trail point")
	t.close(SpellShotVfx.glint_custom(r.pts[10]).r - SpellShotVfx.glint_custom(r.pts[0]).r, 0.5 * turn, 1e-6,
		"...born at the head's pace (sub-step 10 half a turn after sub-step 0)")
	var sizes := {}
	for i in range(SpellShot.BOLT_SUBSTEPS):
		sizes[SpellShotVfx.glint_custom(r.pts[i]).b] = true
	t.eq(sizes.size(), SpellShotVfx.SPARKLE_VARIANTS.size(), "four sizes cycle, as the original's four sprites")
	var verts: PackedVector3Array = r.mesh.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	t.eq(verts.size(), SpellShot.BOLT_SUBSTEPS * 2, "one thin thread: no strands")
	var th := FileAccess.get_file_as_string(SpellShotVfx.THREAD_SHADER)
	var w0 := th.find("uniform float width = ")
	t.check(w0 >= 0 and th.substr(w0 + 22, 8).to_float() <= 0.02,
		"the thread is hair-thin (half width <= 0.02 wu; the old cord's strands sat 0.09 wu out)")
	t.check(SpellShotVfx.SPARKLE_SIZE * SpellShotVfx.SPARKLE_VARIANTS.max() <= 0.18,
		"a glint's whole halo is under 0.18 wu half extent")
	var seed3: float = SpellShotVfx.glint_custom(r.pts[3]).g
	m.place_head(shot, Vector3(1, 0, 0))
	t.eq(r.head_at, Vector3(1, 0, 0), "the head glint rides the drawn position")
	t.eq(SpellShotVfx.head_custom(r).a, 1.0, "...flagged as the head")
	t.eq(SpellShotVfx.head_custom(r).b, SpellShotVfx.SPARKLE_HEAD, "...the largest glint of the chain")
	t.check(not r.head.visible, "...and the rope's big head flash is not used")
	m.feed(shot, SpellShotVfx.SPARKLE, [Vector3(2.0, 0, 0)], decoded, turn, true)
	t.eq(SpellShotVfx.glint_custom(r.pts[3]).g, seed3, "a glint keeps its look across the per-turn rebuild")
	t.check(not shot.has("rope_fx"), "the arrival releases it")
	t.eq(SpellShotVfx.head_custom(r).a, 0.0, "...and the head dims out as a glint")
	var g := 0
	while m.live_count() > 0 and g < 200:
		m.tick(0.05)
		g += 1
	t.eq(m.live_count(), 0, "the chain and its flashes run out (%d steps)" % g)
	t.check(g < 25, "...sooner than the held cord did (%d steps)" % g)
	# As a spell_shot_vfx choice it keeps each spell's own colour.
	var bolt := {"spell": "lightning"}
	m.feed(bolt, SpellShotVfx.SPARKLE, [Vector3.ZERO, Vector3(0.1, 0, 0)], 7.0 * turn, turn, false)
	t.eq(m._ropes[int(bolt["rope_fx"])].tint, SpellShotVfx.tint_for("lightning"),
		"an ordinary spell's sparkles take the spell's own tint")
	m.release(bolt)
	m.prewarm(SpellShotVfx.SPARKLE, Vector3(0, -50, 0), Vector3.RIGHT)
	t.check(m.live_count() > 0, "prewarm builds a sparkle chain")
	m.free()


# The light at each rising stone: the sparks by default, the glow by --gfx.
func _marker(t) -> void:
	var s = Settings.new()
	t.eq(s.get("rite_marker"), "sparks", "rite_marker: the sparks are the default")
	t.eq(Settings.RITE_MARKER_CHOICES, RiteVfx.MARKERS, "...its choices, in the shader's order")
	t.check(FileAccess.get_file_as_string("res://Settings.gd").contains(
		'"rite_marker": rite_marker = v if v in RITE_MARKER_CHOICES else "sparks"'),
		"--gfx rite_marker reaches it, and a bad value falls back to sparks")
	t.check(not ("rite_marker" in Settings.look_keys()), "...not a look key: rite_vfx gates it")
	t.check(LookRows.row_for("rite_marker").is_empty(), "rite_marker has no Options row (A/B only)")
	t.check(FileAccess.get_file_as_string("res://Main.gd").contains(
		'n.set("marker", String(settings.rite_marker))'), "Main hands it to the node")
	var w = PopWorld.new()
	for k in range(RiteVfx.MARKERS.size()):
		var n: Node3D = RiteVfx.new()
		n.marker = RiteVfx.MARKERS[k]
		n.setup(w, {"cx": 40, "cy": 40}, RiteVfx.ASCENSION)
		n.stone_landed(7, 38, 42, false)
		n.frame(0.01)
		t.eq(n._gmat.get_shader_parameter("marker"), float(k), "the shader is told (%s)" % RiteVfx.MARKERS[k])
		t.eq((n._bursts[0]["nodes"] as Array).size(), 3 if k == 0 else 4, "...one more emitter than the glow has")
		n.free()


func _disturb(t) -> void:
	var d = GroundDisturb.new()
	d.mark_cells(PackedInt32Array([5]))
	d.mark_cells_soft(PackedInt32Array([5, 6]), 80)
	t.eq(d.value_at(5, 0), 255, "a soft mark never lowers a fresh one")
	t.eq(d.value_at(6, 0), 80, "...and marks untouched ground lightly")
	t.eq(d.live_count(), 2, "both points settle")
	for i in range(80 * GroundDisturb.DECAY_EVERY):
		d.turn()
	t.eq(d.value_at(6, 0), 0, "the rite's mark is gone in 80 settle passes")
	t.check(d.value_at(5, 0) > 0, "...long before a full one")


func _main_hooks(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	for hook in ["_rite_fx_turn(r)", "_rite_fx_stone(r, cell, slot, rise_ev != 0)",
			"_rite_fx_frame(game_dt)", "v = SpellShotVfx.rite_variant(String(settings.rite_rope))",
			"mark_cells_soft(soft, RITE_DISTURB)"]:
		t.check(src.contains(hook), "Main reaches the rite look: %s" % hook)
	var look: String = t._func_body(src, "_rite_look")
	t.check(look.contains("flat_world") and look.contains("RiteVfx.uses(String(settings.rite_vfx))"),
		"the look is on only under rite_vfx=ascension on the flat world")
	# Under "original" every decoded draw is still made: each replacement sits
	# behind _rite_look(), and the burst's pieces are drawn from their stream
	# before the look is asked, so a flip changes no later burst.
	var burst: String = t._func_body(src, "_reinc_spawn_burst")
	t.check(burst.find("EffectPiece.burst(_reinc_burst_rng") >= 0
		and burst.find("EffectPiece.burst(_reinc_burst_rng") < burst.find("_rite_look()"),
		"the burst draws its pieces before the look is asked")
	var landed: String = t._func_body(src, "_reinc_stone_landed")
	t.check(landed.contains("else:\n\t\t_spawn_sink_dust("), "the decoded dust puff stays under the original look")
	# The sim never hears of it.
	for f in ["res://sim/ReincarnationSite.gd", "res://sim/EffectPiece.gd", "res://sim/SpellShot.gd"]:
		var s := FileAccess.get_file_as_string(f)
		t.check(not s.contains("rite_vfx") and not s.contains("RiteVfx"), "%s knows nothing of the look" % f.get_file())
