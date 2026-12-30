extends "res://render/vfx/EarthFx.gd"
#
# THE ASCENSION LOOK OF EARTHQUAKE (OURS). Settings.earthquake_vfx:
#   "dust" — while the shaking builds (turns 1..60) hairline cracks creep along the
#            coming fault, dust lifts off the ground and pebbles jump; on the rift
#            turn the cracks open (a jagged fissure, a web of branch cracks and
#            concentric slump cracks across the sunk half disc), a dust plume
#            boils out of the hole and clods are thrown. Replaces the original's
#            rift puff sprites (effect 3), whose timing it keeps: the plume is
#            born on the rift turn, where they were.
#   "rift" — "dust", with the fault opening as a real hole (quake_rift.gdshader):
#            rock walls, lava at the bottom that crusts over through the second
#            half of the shaking, and the crack drawing shut after it. The sim's
#            BURNING STRIP is dark torn rock with embers in it, a few low flames
#            and smoke, read per turn from the sim's burn byte
#            (render/vfx/QuakeFireField.gd); nothing here writes it. The lava
#            lights the ground and huts beside it (VfxLights).
#
# Read from the sim's effect (sim/Spells.gd _quake_turn): cx, cy, dir (which side
# sinks), life (120 down to 0; the rift at life 60). The camera shake is the sim's
# (sim/CamShake.gd) and untouched; nothing here moves the camera.

const Spells = preload("res://sim/Spells.gd")
const QuakeFireField = preload("res://render/vfx/QuakeFireField.gd")
const FireKit = preload("res://render/vfx/FireKit.gd")
const RIFT := "rift"
const OPEN_TURNS := 5.0
# OURS, all by eye: the rift's half-length and widest half-width (cells), how deep
# its lava lies (wu), and the samples along rift_tex.
const REACH := 10.0                 # quake_rift.gdshader REACH
const HALF_LEN := 9.4
const HALF_WIDTH := 0.78
const DEPTH := 0.62
const SAMPLES := 256

var _mat: ShaderMaterial = null
var _rifted := false
var _since := 0.0                  # turns since the rift
var _pre_dust: GPUParticles3D = null
var _pre_crumbs: GPUParticles3D = null
var _rift_embers: GPUParticles3D = null
var _fire: QuakeFireField = null
var _fire_smoke: GPUParticles3D = null
var _frame_mat: ShaderMaterial = null
var _n := Vector2i(0, -1)
var _off := 0.5
var _rift_tex: ImageTexture = null
var _lids := [-1, -1, -1]          # the lava's lights along the fault
var _heat := 0.0
var _high := false
var _rays := false


func _build() -> void:
	tail_len = 5.0 if variant == RIFT else 3.0
	var d := int(eff.get("dir", 0)) & 3
	_n = [Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0)][d]
	_off = 0.5 if d == 0 or d == 3 else -0.5
	_mat = ground_patch(0, -10, -10, 10, 10)
	_mat.set_shader_parameter("fault_n", Vector2(_n))
	_mat.set_shader_parameter("fault_off", _off)
	if variant == RIFT:
		_mat.shader = FireKit.shader("quake_rift")
		_mat.set_shader_parameter("rock_tex", FireKit.surface("dark_rock"))
		_mat.set_shader_parameter("crust_tex", FireKit.surface("lava_crust"))
		_bake_rift()
		_look()
	# Before the rift: dust lifting along the coming fault, pebbles jumping
	# over the ground that will sink.
	var fc := _fault_centre()
	_pre_dust = emitter(dust_cloud(36, _along(7.5, 0.8), 2.4, 1.1, 0.35), fc.x, fc.y, 0.1)
	_pre_dust.amount_ratio = 0.0
	var sc := _sunk_centre()
	_pre_crumbs = emitter(crumbs(40, Vector2(5.0, 5.0), 0.55, 1.2, 2.6, 0.06), sc.x, sc.y, 0.05)
	_pre_crumbs.amount_ratio = 0.0
	if int(eff.get("life", 120)) <= Spells.QUAKE_RIFT_AT:
		_rift(prewarm_at == Vector3.INF)
	_update()


# The rift's own line, one row along the fault: where its middle lies, how wide it
# is and how high its floor stands. It runs along the FOOT of the scarp, wide in the
# middle and pinched to nothing at the ends; the floor follows the ground.
func _bake_rift() -> void:
	var f := PackedFloat32Array()
	f.resize(SAMPLES * 4)
	var t := Vector2(-_n.y, _n.x)
	var hw := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	var noise := FastNoiseLite.new()
	noise.seed = int(ax) * 31 + int(ay)
	noise.frequency = 0.35
	noise.fractal_octaves = 3
	# Where the foot of the scarp went under the sea, the crack climbs back onto it.
	var foot := PackedFloat32Array()
	foot.resize(SAMPLES)
	for i in range(SAMPLES):
		var a := ((float(i) + 0.5) / SAMPLES * 2.0 - 1.0) * REACH
		var m := 1.05
		while m > -0.4 and _ground(Vector2(_n) * (_off + m + HALF_WIDTH) + t * a) < 24.0:
			m -= 0.15
		foot[i] = m
	for i in range(SAMPLES):
		var a := ((float(i) + 0.5) / SAMPLES * 2.0 - 1.0) * REACH
		var pinch := pow(maxf(0.0, 1.0 - pow(absf(a) / HALF_LEN, 2.0)), 0.75)
		var m := 0.0
		for d in range(-12, 13):
			m += foot[clampi(i + d, 0, SAMPLES - 1)] / 25.0
		var mid := m * pinch + 0.75 * noise.get_noise_1d(a * 1.6)
		var wide := HALF_WIDTH * pinch * (1.0 + 0.9 * noise.get_noise_1d(a * 2.6 + 300.0))
		var g := Vector2(_n) * (_off + mid) + t * a
		var low := minf(_ground(g), minf(_ground(g + Vector2(_n) * wide), _ground(g - Vector2(_n) * wide)))
		f[4 * i] = mid
		f[4 * i + 1] = maxf(wide, 0.0)
		f[4 * i + 2] = low * hw - DEPTH * (0.25 + 0.75 * pinch)
	var img := Image.create_from_data(SAMPLES, 1, false, Image.FORMAT_RGBAF, f.to_byte_array())
	img.convert(Image.FORMAT_RGBAH)     # filtered on every GPU, which RGBAF is not
	if _rift_tex == null:
		_rift_tex = ImageTexture.create_from_image(img)
		_mat.set_shader_parameter("rift_tex", _rift_tex)
	else:
		_rift_tex.update(img)


# The altitude at an offset from the cast cell, bilinear.
func _ground(g: Vector2) -> float:
	var c := g.floor()
	var fr := g - c
	var x := int(ax) + int(c.x)
	var y := int(ay) + int(c.y)
	return lerpf(lerpf(world.get_alt(x, y), world.get_alt(x + 1, y), fr.x),
		lerpf(world.get_alt(x, y + 1), world.get_alt(x + 1, y + 1), fr.x), fr.y)


# Standard or High (Settings.quality), live.
func _look() -> void:
	var mgr = get_parent()
	var s = mgr.get("settings") if mgr != null else null
	var high := s != null and String(s.quality) == "high" and GlobeMesh.flat
	var rays := high and bool(mgr.get("rays"))
	if high != _high or rays != _rays:
		_high = high
		_rays = rays
		_mat.shader = FireKit.lit_shader("quake_rift", rays) if high else FireKit.shader("quake_rift")
		if _fire != null:
			_fire.set_high(high, rays)


# The rock of the burning strip takes the lava's light too (VfxLights reaches only
# the terrain and the models).
func _warm_scarp(heat: float) -> void:
	if _fire == null:
		return
	_fire.mat.set_shader_parameter("rift_heat", heat)
	_fire.mat.set_shader_parameter("rift_n", Vector2(_n))
	_fire.mat.set_shader_parameter("rift_at", Vector2(ax - _fire.cx + QuakeFireField.BOX,
		ay - _fire.cy + QuakeFireField.BOX) + Vector2(_n) * (_off + 1.0))


# Three soft lights along the lava, on the ground and the huts beside it.
func _light(heat: float) -> void:
	var t := Vector2(-_n.y, _n.x)
	for i in range(3):
		if heat > 0.03 and prewarm_at == Vector3.INF:
			var p := _fault_centre() + Vector2(_n) * 0.5 + t * (float(i) - 1.0) * 4.0
			_lids[i] = VfxLights.track(int(_lids[i]), p.x, p.y, Color(1.0, 0.36, 0.10), 3.4,
				(0.9 if i == 1 else 0.65) * heat, 0.3, 0.6, 0.2)
		elif int(_lids[i]) >= 0:
			VfxLights.kill(int(_lids[i]))
			_lids[i] = -1


func _exit_tree() -> void:
	_light(0.0)


# The fault's midpoint and the sunk half disc's middle, grid points.
func _fault_centre() -> Vector2:
	return Vector2(ax, ay) + Vector2(_n) * _off


func _sunk_centre() -> Vector2:
	return Vector2(ax, ay) + Vector2(_n) * (_off + 3.5)


# A box half-size `long` along the fault and `short` across it, in WORLD x/z
# order (grid y runs along world -z, which a half-size does not care about).
func _along(long: float, short: float) -> Vector2:
	return Vector2(long, short) if _n.y != 0 else Vector2(short, long)


func _rift(late: bool) -> void:
	_rifted = true
	if late:
		_since = OPEN_TURNS + 1.0
	rebuild_patches()
	if variant == RIFT:
		_bake_rift()
	if _pre_dust != null:
		_pre_dust.emitting = false
	if _pre_crumbs != null:
		_pre_crumbs.emitting = false
	if variant == RIFT and _fire == null:
		_make_fire()
	if late:
		return
	var sc := _sunk_centre()
	var fc := _fault_centre()
	# The plume: a dense, slow cloud boiling up out of the hole where the land was.
	var m := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX,
			Vector3(_along(6.5, 3.0).x, 0.9, _along(6.5, 3.0).y),
			Vector3(0, 1, 0), 45.0, 0.6, 1.8, Vector3(0, -0.25, 0), 0.8, 1.5)
	m.damping_min = 0.6
	m.damping_max = 1.2
	m.scale_curve = grow_curve(0.5, 1.6)
	var sim := SimSmoke.on
	m.color_ramp = _ramp([Color(DUST, 0.0), Color(DUST, 0.62 if sim else 0.42),
			Color(DUST.darkened(0.15), 0.42 if sim else 0.25), Color(DUST, 0.0)], [0.0, 0.08, 0.5, 1.0])
	var plume := dust(26, 4.2, m, 5.2) if sim else _particles(48, 4.0, true, m, 1.3, false, false)
	plume.one_shot = true
	plume.explosiveness = 0.85
	emitter(plume, sc.x, sc.y, 0.6)
	plume.emitting = true
	# Clods and stones flung off the fault's lips.
	var cm := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX,
			Vector3(_along(7.0, 0.6).x, 0.2, _along(7.0, 0.6).y),
			Vector3(0, 1, 0), 40.0, 3.0, 7.0, Vector3(0, -12.0, 0), 0.6, 1.6)
	cm.color_ramp = _ramp([SOIL.lightened(0.1), SOIL, SOIL.darkened(0.4)], [0.0, 0.5, 1.0])
	var clods := _particles(60, 1.3, true, cm, 0.11, true, false)
	emitter(clods, fc.x, fc.y, 0.2)
	clods.emitting = true
	# A low skirt of dust rolling out over the surrounding ground.
	var sk := dust_cloud(30, _along(9.0, 5.0), 3.2, 1.6, 0.3)
	emitter(sk, sc.x, sc.y, 0.05)
	if variant == RIFT:
		var em := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX,
				Vector3(_along(6.5, 0.3).x, 0.1, _along(6.5, 0.3).y),
				Vector3(0, 1, 0), 25.0, 0.8, 2.2, Vector3(0, 0.6, 0), 0.4, 1.0)
		em.damping_min = 0.3
		em.damping_max = 0.8
		em.color_ramp = _ramp([Color(1.0, 0.85, 0.45, 1.0), Color(1.0, 0.45, 0.08, 0.9),
				Color(0.6, 0.08, 0.02, 0.0)], [0.0, 0.4, 1.0])
		_rift_embers = _particles(40, 1.6, false, em, 0.09, false, true)
		_rift_embers.explosiveness = 0.0
		emitter(_rift_embers, fc.x, fc.y, 0.0)


# The burning strip: flames, glow and smoke over the band, driven by the sim.
func _make_fire() -> void:
	var fc := _fault_centre()
	_fire = QuakeFireField.new(self, int(round(fc.x)), int(round(fc.y)), prewarm_at)
	_fire.set_high(_high, _rays)
	if _frame_mat != null:
		_fire.set_frame(_frame_mat)
	var pm := FireKit.smoke_pm(Vector3(_along(6.0, 1.2).x, 0.1, _along(6.0, 1.2).y), 1.5, 14.0,
			Color(0.17, 0.14, 0.13, 0.7), Vector3(0.3, 0.05, -0.15))
	_fire_smoke = FireKit.billow(self, 28, 3.5, pm, 1.5, 0.8)
	pin(_fire_smoke, fc.x, fc.y, 0.3)
	_emitters.append(_fire_smoke)
	_fire_smoke.amount_ratio = 1.0 if prewarm_at != Vector3.INF else 0.0


func on_frame(src: ShaderMaterial) -> void:
	_frame_mat = src
	super(src)
	if _fire != null:
		_fire.set_frame(src, 1.0, _fire_fade())


func _fire_fade() -> float:
	return clampf(1.0 - tail / tail_len, 0.0, 1.0) if ended else 1.0


func _fire_turn() -> void:
	if _fire == null or prewarm_at != Vector3.INF:
		return
	var hot := _fire.update_turn(world)
	_fire.set_frame(_frame_mat, 1.0, _fire_fade())
	if _fire_smoke != null:
		_fire_smoke.amount_ratio = clampf(float(hot) / 14.0, 0.0, 1.0) if not ended else 0.0
		_fire_smoke.emitting = hot > 0 and not ended
	if _rift_embers != null and hot > 0:
		_rift_embers.amount_ratio = maxf(_rift_embers.amount_ratio, clampf(float(hot) / 16.0, 0.0, 1.0))


func turn_update() -> bool:
	if variant == RIFT:
		_look()
	if ended:
		_fire_turn()
		var more := _tail_step()
		if variant == RIFT and _rifted:
			# The crack draws shut, and only then does its torn edge go.
			var k := clampf(tail / tail_len, 0.0, 1.0)
			_mat.set_shader_parameter("open", 1.0 - smoothstep(0.0, 0.85, k))
			_mat.set_shader_parameter("fade_out", 1.0 - smoothstep(0.6, 1.0, k))
			_mat.set_shader_parameter("prog", 0.0)
			_mat.set_shader_parameter("heat", _heat * (1.0 - smoothstep(0.0, 0.6, k)))
			_light(_heat * (1.0 - smoothstep(0.0, 0.6, k)))
			_warm_scarp(_heat * (1.0 - smoothstep(0.0, 0.6, k)))
		return more
	var life := int(eff.get("life", 0))
	if not _rifted and life <= Spells.QUAKE_RIFT_AT:
		_rift(false)
		_since = 0.0
	elif _rifted:
		_since += 1.0
	_update()
	_fire_turn()
	return true


func _update() -> void:
	var life := int(eff.get("life", 0))
	var t := float(Spells.QUAKE_TURNS - life)              # turns elapsed
	var shake := sin(clampf(t / float(Spells.QUAKE_TURNS), 0.0, 1.0) * PI)
	_mat.set_shader_parameter("prog", clampf(t / float(Spells.QUAKE_RIFT_AT), 0.0, 1.0))
	var open := clampf(_since / OPEN_TURNS, 0.0, 1.0) if _rifted else 0.0
	_mat.set_shader_parameter("open", open)
	_mat.set_shader_parameter("settle", clampf((_since - 10.0) / 50.0, 0.0, 1.0) if _rifted else 0.0)
	_mat.set_shader_parameter("fade", 1.0)
	if not _rifted:
		_pre_dust.amount_ratio = clampf(shake * 1.3, 0.0, 1.0)
		_pre_crumbs.amount_ratio = clampf(shake * shake * 1.2, 0.0, 1.0)
	var heat := 0.0
	if variant == RIFT and _rifted:
		# Hot as it opens, cooling over the rest of the shaking.
		heat = open * clampf(1.0 - 0.75 * (_since - OPEN_TURNS) / float(Spells.QUAKE_RIFT_AT), 0.0, 1.0)
		_mat.set_shader_parameter("flow_t", _since * 0.008)
		_light(heat)
		if _rift_embers != null:
			_rift_embers.amount_ratio = clampf(heat * 1.4, 0.0, 1.0)
	_heat = heat
	_warm_scarp(heat)
	_mat.set_shader_parameter("heat", heat)
