extends "res://render/vfx/EarthFx.gd"
#
# THE ASCENSION LOOK OF THE REINCARNATION RITE (OURS). Settings.rite_vfx =
# "ascension"; one node per live rite (Main._rite_fx_for). RENDER ONLY: every
# beat is the decoded rite's (docs/formats/reincarnation-site.md) and is handed
# in by Main's orchestration, which runs unchanged under either look:
#
#   ring_turn(t)      one PREPARE_RS_LAND think with the 32 heads alive (t is the
#                     think number sim/ReincarnationSite.gd sparkle_pos takes)
#   ring_end()        the heads died (the think whose k passed 20, or the phase)
#   stone_landed(..)  a stone's shot arrived: its rise begins this turn
#   finish()          the order ended
#   frame(dt)         every drawn frame, on the game clock
#
# What it draws:
#   * THE RING: the heads and their trail as light on the ground (one patch,
#     render/vfx/rite_ground.gdshader: band, a bead per head, 32 spiral arms for
#     the 6-turn trail copies), 32 standing glints in one MultiMesh
#     (rite_glint.gdshader) and gold motes lifting off the rim. The heads move on
#     the decoded polar, eased between thinks: half a think either side of where
#     the original's 12-a-second steps put them.
#   * THE STONE BREAKING THROUGH: cracks and a heaved rim of soil in the same
#     ground patch, lit from below; clods thrown up as it breaks the surface,
#     soil crumbling off it while it rises (the decoded 16 turns), and a low
#     roll of warm dust; a light camera impulse (Settings.camera_impulse), the
#     arrivals that sound (rokrise, odd ones) a little harder.
#   * EACH STONE'S MARKER (Settings.rite_marker): "sparks" the original's own
#     burst redrawn, pale motes flying straight out of the ground; "glow" the
#     earlier half-second pool of light.
#   * AFTER: the levelled disc keeps a faint light until the order ends.
#
# Cost: nothing per frame but eight uniform writes. Per think: 32 ground heights
# and, while the flatten moves the ground, one 14x14-point patch rebuild.

const ReincSite = preload("res://sim/ReincarnationSite.gd")

const GROUND_FILE := "res://render/vfx/rite_ground.gdshader"
const GLINT_FILE := "res://render/vfx/rite_glint.gdshader"
const ASCENSION := "ascension"
const HEADS := ReincSite.SPARKLE_COUNT
const GLINT_SIZE := 1.7
const RING_FADE_S := float(ReincSite.TRAIL_LIFE) / 12.0   # the last trail copies' 6 turns
const RISE_S := float(ReincSite.RISE_TURNS) / 12.0        # a stone's rise
const WASH_OUT_S := 3.0
const BURST_LINGER_S := 2.6       # the dust already in the air runs out its life
const CRACK_S := 14.0            # rite_ground's settle: a stone's broken earth is gone by here
const KICK_LOUD := 0.16          # camera impulse, an arrival that sounds
const KICK_SOFT := 0.07
const KICK_CAP := 0.30
const C_CORE := Color(1.0, 0.98, 0.90)
const C_GOLD := Color(1.0, 0.80, 0.42)
const C_PALE := Color(0.86, 0.94, 1.0)       # the original burst's silver
const DUST_LIT := Color(0.84, 0.74, 0.58)
const DUST_SHADE := Color(0.60, 0.52, 0.42)

static var _shaders := {}

var now := 0.0
var ring_t := 0                 # the last think handed in
var ring_on := false
var stones_landed := 0
var _ring_lvl := 0.0
var _wash := 0.0
var _turn_acc := 1.0
var _finished := false
var _done_at := -1.0
var _gmat: ShaderMaterial = null
var _glint_mat: ShaderMaterial = null
var _glints: MultiMeshInstance3D = null
var _heights := PackedFloat32Array()
var _motes: GPUParticles3D = null
var _motes_pm: ParticleProcessMaterial = null
var _stones: Array = []          # shader uniform: Vector4 x 8
var _bursts: Array = []          # {t0, nodes}: per-stone emitters, freed when spent
var _stone_pm := {}              # the three process materials, shared by all stones


const MARKERS := ["glow", "sparks"]   # the shader's `marker` is the index
var marker := "sparks"            # Settings.rite_marker


static func uses(v: String) -> bool:
	return v == ASCENSION


static func _load(path: String) -> Shader:
	if not _shaders.has(path):
		_shaders[path] = load(path)
	return _shaders[path]


func _build() -> void:
	tail_len = WASH_OUT_S
	for i in range(8):
		_stones.append(Vector4(0, 0, 0, 0))
	_heights.resize(HEADS)
	# The ground patch: EarthFx's mesh (corners at the terrain's altitudes),
	# our shader.
	on_thing_grid = true               # the ring is centred on the shaman, not on an altitude point
	_gmat = ground_patch(0, -6, -6, 7, 7)
	_gmat.shader = _load(GROUND_FILE)
	_gmat.set_shader_parameter("c_core", C_CORE)
	_gmat.set_shader_parameter("c_gold", C_GOLD)
	_gmat.set_shader_parameter("stone", _stones)
	# The 32 heads.
	_glint_mat = ShaderMaterial.new()
	_glint_mat.shader = _load(GLINT_FILE)
	_glint_mat.set_shader_parameter("size", GLINT_SIZE)
	_glint_mat.set_shader_parameter("c_core", C_CORE)
	_glint_mat.set_shader_parameter("c_gold", C_GOLD)
	var q := QuadMesh.new()
	q.size = Vector2(GLINT_SIZE, GLINT_SIZE)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = q
	mm.instance_count = HEADS
	for i in range(HEADS):
		mm.set_instance_transform(i, Transform3D.IDENTITY)
		mm.set_instance_custom_data(i, Color(0, 0, float(i), 0))
	_glints = MultiMeshInstance3D.new()
	_glints.multimesh = mm
	_glints.material_override = _glint_mat
	_glints.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_glints.custom_aabb = AABB(Vector3(-7, -6, -7), Vector3(14, 16, 14))
	_glints.extra_cull_margin = 40.0
	_glints.visible = false
	add_child(_glints)
	# Motes lifting off the rim.
	_motes_pm = ParticleProcessMaterial.new()
	_motes_pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	_motes_pm.emission_ring_axis = Vector3(0, 1, 0)
	_motes_pm.emission_ring_radius = 0.4
	_motes_pm.emission_ring_inner_radius = 0.3
	_motes_pm.emission_ring_height = 0.05
	_motes_pm.direction = Vector3(0, 1, 0)
	_motes_pm.spread = 14.0
	_motes_pm.initial_velocity_min = 0.5
	_motes_pm.initial_velocity_max = 1.5
	_motes_pm.gravity = Vector3(0, 0.5, 0)
	_motes_pm.orbit_velocity_min = 0.10
	_motes_pm.orbit_velocity_max = 0.22
	_motes_pm.scale_min = 0.5
	_motes_pm.scale_max = 1.2
	_motes_pm.color_ramp = _ramp([Color(C_CORE, 0.0), C_CORE, C_GOLD, Color(C_GOLD, 0.0)],
			[0.0, 0.12, 0.55, 1.0])
	_motes = _particles(110, 1.1, false, _motes_pm, 0.085, false, true)
	_motes.emitting = false
	emitter(_motes, ax, ay, 0.12)
	_apply()


# --- the beats (Main) ----------------------------------------------------------------

func ring_turn(t: int) -> void:
	ring_t = t
	ring_on = true
	_turn_acc = 0.0
	if GlobeMesh.flat and prewarm_at == Vector3.INF:
		var mm := _glints.multimesh
		var r := float(ReincSite.ring_radius_units(t)) / float(ReincSite.UNITS_PER_CELL)
		var da := TAU / float(ReincSite.ANGLE_UNITS)
		for i in range(HEADS):
			var a := float(t * ReincSite.SPARKLE_ADVANCE + i * ReincSite.SPARKLE_SPACING) * da
			var h := GlobeMesh.alt_bilinear(world, ax + sin(a) * r, ay + cos(a) * r) \
					/ float(PopWorld.MAX_ALT) * GlobeMesh.height_wu()
			var prev := _heights[i] if t > 1 else h
			_heights[i] = h
			mm.set_instance_custom_data(i, Color(prev, h, float(i), 0))
		_glints.visible = true
	rebuild_patches()                  # the flatten is moving the ground
	reseat()
	var rr := float(ReincSite.ring_radius_units(t)) / float(ReincSite.UNITS_PER_CELL)
	_motes_pm.emission_ring_radius = rr + 0.08
	_motes_pm.emission_ring_inner_radius = maxf(rr - 0.08, 0.0)
	_motes.emitting = true


func ring_end() -> void:
	if not ring_on:
		return
	ring_on = false
	_motes.emitting = false
	rebuild_patches()


# A stone's shot has landed at grid cell (gx, gy): `slot` its stone slot,
# `sounds` whether this arrival raises rokrise. Returns the camera impulse asked
# for (0 with none), for the harness log.
func stone_landed(slot: int, gx: int, gy: int, sounds: bool) -> float:
	var dx := float(PopWorld.wrap_delta(int(ax), gx))
	var dy := float(PopWorld.wrap_delta(int(ay), gy))
	_stones[clampi(slot, 0, 7)] = Vector4(dx, dy, now, 1.0)
	_gmat.set_shader_parameter("stone", _stones)
	stones_landed += 1
	if stones_landed == 1:
		rebuild_patches()              # the disc is level now: seat the patch on it
	var fx := ax + dx
	var fy := ay + dy
	var nodes: Array = []
	# Clods thrown up as the stone breaks the surface.
	var clods := _particles(48, 1.15, true, _pm("clods"), 0.07, true, false)
	clods.explosiveness = 0.9
	nodes.append(emitter(clods, fx, fy, 0.08))
	# Soil crumbling off the stone for the length of its rise.
	var crumble := _particles(30, 0.8, false, _pm("crumble"), 0.045, true, false)
	nodes.append(emitter(crumble, fx, fy, 0.25))
	# A low roll of warm dust round its foot.
	# (Half as many with the sparks: thirty bury them.)
	var dust := _particles(30 if marker == "glow" else 15, 2.3, false, _pm("dust"), 1.3, false, false)
	nodes.append(emitter(dust, fx, fy, 0.18))
	if marker == "sparks":
		# The original throws 32 pale pieces (effect 7/3) straight out, at 60
		# units a turn in every direction, gone in four or five turns.
		var burst := _particles(ReincSite.SPARKLE_COUNT, 0.55, true, _pm("burst"), 0.085, false, true)
		burst.explosiveness = 0.92
		nodes.append(emitter(burst, fx, fy, 0.18))
	_bursts.append({"t0": now, "nodes": nodes, "stopped": false})
	reseat()
	var k := KICK_LOUD if sounds else KICK_SOFT
	CameraImpulse.kick_at(k, float(gx), float(gy), KICK_CAP)
	return k


func finish() -> void:
	if _finished:
		return
	_finished = true
	ring_end()
	end()


# The three shared process materials of a stone's break.
func _pm(kind: String) -> ParticleProcessMaterial:
	if _stone_pm.has(kind):
		return _stone_pm[kind]
	var m: ParticleProcessMaterial
	match kind:
		"clods":
			m = pmat(ParticleProcessMaterial.EMISSION_SHAPE_SPHERE, Vector3(0.28, 0, 0),
					Vector3(0, 1, 0), 38.0, 2.2, 5.6, Vector3(0, -9.5, 0), 0.45, 1.5)
			m.angular_velocity_min = -360.0
			m.angular_velocity_max = 360.0
			m.color_ramp = _ramp([SOIL.lightened(0.18), SOIL, SOIL.darkened(0.3),
					Color(SOIL.darkened(0.3), 0.0)], [0.0, 0.45, 0.9, 1.0])
		"burst":
			m = pmat(ParticleProcessMaterial.EMISSION_SHAPE_SPHERE, Vector3(0.18, 0, 0),
					Vector3(0, 1, 0), 100.0, 0.7, 1.9, Vector3.ZERO, 0.45, 1.25)
			m.color_ramp = _ramp([Color(C_PALE, 0.45), Color(C_PALE, 0.8), Color(C_PALE, 0.0)],
					[0.0, 0.45, 1.0])
		"crumble":
			m = pmat(ParticleProcessMaterial.EMISSION_SHAPE_SPHERE, Vector3(0.30, 0, 0),
					Vector3(0, 1, 0), 75.0, 0.4, 1.7, Vector3(0, -8.0, 0), 0.5, 1.3)
			m.color_ramp = _ramp([SOIL.lightened(0.25), SOIL, Color(SOIL.darkened(0.25), 0.0)],
					[0.0, 0.6, 1.0])
		_:
			m = ParticleProcessMaterial.new()
			m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
			m.emission_ring_axis = Vector3(0, 1, 0)
			m.emission_ring_radius = 0.5
			m.emission_ring_inner_radius = 0.2
			m.emission_ring_height = 0.1
			m.direction = Vector3(0, 0.25, 0)
			m.spread = 80.0
			m.radial_velocity_min = 0.25
			m.radial_velocity_max = 0.9
			m.initial_velocity_min = 0.15
			m.initial_velocity_max = 0.6
			m.gravity = Vector3(0, 0.10, 0)
			m.damping_min = 0.6
			m.damping_max = 1.2
			m.scale_min = 0.6
			m.scale_max = 1.25
			m.scale_curve = grow_curve(0.4, 1.4)
			# Lit as it leaves the light under the stone, cooler as it thins.
			m.color_ramp = _ramp([Color(DUST_LIT, 0.0), Color(DUST_LIT.lightened(0.12), 0.46),
					Color(DUST_LIT, 0.30), Color(DUST_SHADE, 0.0)], [0.0, 0.14, 0.5, 1.0])
	_stone_pm[kind] = m
	return m


# --- per frame ------------------------------------------------------------------------

# One drawn frame of `dt` seconds (game clock). False once nothing is left.
func frame(dt: float) -> bool:
	now += dt
	_turn_acc = minf(_turn_acc + dt / TURN_S, 1.0)
	_ring_lvl = move_toward(_ring_lvl, 1.0 if ring_on else 0.0,
			dt / (0.12 if ring_on else RING_FADE_S))
	var wash_to := 0.0
	if not _finished and (ring_on or ring_t > 0):
		wash_to = 1.0
	_wash = move_toward(_wash, wash_to, dt / (1.2 if wash_to > 0.0 else WASH_OUT_S))
	if _glints.visible and _ring_lvl <= 0.0 and not ring_on:
		_glints.visible = false
	for b in _bursts:
		var age := now - float(b["t0"])
		if not bool(b["stopped"]) and age >= RISE_S:
			b["stopped"] = true
			for n in b["nodes"]:
				if is_instance_valid(n):
					(n as GPUParticles3D).emitting = false
		elif age >= RISE_S + BURST_LINGER_S and not (b["nodes"] as Array).is_empty():
			for n in b["nodes"]:
				if is_instance_valid(n):
					(n as Node).queue_free()
			b["nodes"] = []
	_apply()
	if _finished:
		if _done_at < 0.0:
			_done_at = now
		var last := 0.0
		for s in _stones:
			if (s as Vector4).w > 0.5:
				last = maxf(last, (s as Vector4).z + CRACK_S)
		return now < maxf(_done_at + WASH_OUT_S + 0.5, last)
	return true


func turn_f() -> float:
	return maxf(float(ring_t) - 0.5 + _turn_acc, 0.0)


func _apply() -> void:
	var tf := turn_f()
	_gmat.set_shader_parameter("turn_f", tf)
	_gmat.set_shader_parameter("ring", _ring_lvl)
	_gmat.set_shader_parameter("wash", _wash)
	_gmat.set_shader_parameter("now", now)
	_gmat.set_shader_parameter("marker", float(maxi(MARKERS.find(marker), 0)))
	_glint_mat.set_shader_parameter("turn_f", tf)
	_glint_mat.set_shader_parameter("frac", _turn_acc)
	_glint_mat.set_shader_parameter("level", _ring_lvl)
	_glint_mat.set_shader_parameter("now", now)


# EarthFx fades its patches by the sim effect's tail; this node's fade is its own
# levels (ring, wash, the stones' ages), so the patch stays at full strength.
func _set_fade(_g: Dictionary, _f: float) -> void:
	pass


func reseat() -> void:
	super()
	if _glints != null and GlobeMesh.flat:
		_glints.position = prewarm_at if prewarm_at != Vector3.INF \
				else GlobeMesh.flat_pos(ax, ay, 0.0)


func on_frame(src: ShaderMaterial) -> void:
	if src != null and _glint_mat != null:
		for k in CURVE_KEYS:
			var v = src.get_shader_parameter(k)
			if v != null:
				_glint_mat.set_shader_parameter(k, v)
	super(src)
