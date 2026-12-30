extends "res://render/BlastVfx.gd"
#
# THE LOOK OF SACRIFICE (OURS; the Ascension custom spell, sim/SacrificeSpell.gd).
#
# RENDER ONLY. The sim decides who is gathered, when the blast goes off and
# what it hurts; this reads that record and draws over it. One node per cast
# (Main._sac_fx), told `charge(...)` every drawn frame while the streams flow
# and `blast(...)` on the sim's blast turn.
#
# The reference is the original's own outro cutscene (gamedata/fmv/outro,
# frames ~1230-1700): mana is ELECTRIC BLUE shading to violet, drawn as
# turbulent wisps and streaks that all run into one point; the point swells to a
# white-hot core with long radial spikes (frame ~1520-1545); and a column of
# white-cyan light with violet edges stands on it (frames ~1580-1650).
#
#   CHARGE  each gathered person glows blue where he stands and a stream of
#           comet-streaks twists from him to her, brightening as it nears;
#           where they gather a halo with rays swells on the shaman, and a
#           column of light stands up through her, thin at first. She is lifted
#           by Main (the sim's cell never moves) while this plays.
#   BLAST   a white-blue flash, a many-pointed star, the column surging up and
#           out, a shell and a ground ring rolling out to the blast's radius,
#           a spray of mana sparks, and a short screen flash.
#
# Everything is unlit and additive; nothing casts a shadow. The streams are ONE
# MultiMesh drawn by sacrifice_stream.gdshader (every streak is computed in the
# vertex shader from a few uniforms), the rest a handful of quads, a cylinder
# and a sphere, so a cast is a dozen draw calls and no per-frame node churn.

const SacrificeSpell = preload("res://sim/SacrificeSpell.gd")

# --- OUR LOOK CONSTANTS (wu: 1 wu = 1 cell; intensities are multipliers) -------
const LIFT_HEIGHT := 1.1        # how high she rises: about a body-height off the ground
const LIFT_BOB := 0.06          # her hover's bob, amplitude
const FALL_SPEED := 14.0        # wu/s she drops under the blast's light (a rite's fall)
const ABORT_FALL_SPEED := 3.0   # wu/s when the spell fizzles
const CHEST := 0.85             # the streams' target above her feet, plus her lift
const RIBBONS := 3              # ribbons per gathered person, each running the whole way to her
const RIBBON_SEGMENTS := 36     # segments along each
const STREAM_INTENSITY := 0.5
const STREAM_GROW_S := 0.7      # a ribbon takes this long to reach her
const STREAM_PULSE_SPEED := 2.2 # its crests' travel, ribbon-lengths a second
const STREAM_PULSE_FREQ := 2.6  # crests along one ribbon
const STREAM_TURNS := 1.8       # spiral turns from him to her
const STREAM_WIDTH := 0.15      # ribbon width, wu
const GLOW_INTENSITY := 0.9     # the soft aura on her at full charge
const HALO_SIZE := 2.4          # its size at full charge, wu
const HALO_HOLE := 0.85         # how much of its middle is cleared so she shows through
const HALO_CORE := 0.55         # the white-hot core's strength at full charge (it is small)
const PILLAR_RADIUS := 0.6
const PILLAR_HEIGHT := 18.0     # the light column stands tall
const PILLAR_CHARGE_AMOUNT := 0.9
const PILLAR_BLAST_AMOUNT := 1.5
const PILLAR_BLAST_WIDEN := 0.35   # its blast width, wu of radius per cell of blast radius
const PILLAR_BLAST_S := 1.8
const ORB_SIZE_PER_CELL := 0.28 # the energy ball's radius, times the blast radius in cells
const ORB_S := 1.5              # its swell and thin
const ORB_INTENSITY := 0.5
const BURST_INTENSITY := 1.3    # the star at her point on the blast
const BURST_SIZE_PER_CELL := 0.9   # its size, times the blast radius in cells
const SPIKES := 72              # radial light streaks, in 3D
const SPIKES_S := 1.1           # their burst
const SPIKES_REACH := 0.95      # the longest reaches this fraction of the blast radius
const SPIKES_INTENSITY := 1.1
const RING_S := 1.1             # the ground shockwave ring's run
const LINGER_SIZE_PER_CELL := 1.6  # the lingering ground glow, times the blast radius
const LINGER_AMOUNT := 0.5
const LINGER_S := 3.2
const SPARKS_BASE := 120        # spark particles, plus
const SPARKS_PER_PERSON := 16   # ...this many per person sacrificed
const MOTES_BASE := 60          # slow rising motes that linger, plus
const MOTES_PER_PERSON := 6
const MOTES_S := 3.4
const FLASH_ALPHA := 0.2        # the screen flash's peak (blue, so the scene stays readable)
const FLASH_S := 0.2
const MAX_PEOPLE := 24          # the stream shader's source array
const END_S := 3.6              # the whole effect is gone by this long after the blast

const COL_FAR := Color(0.12, 0.25, 1.00)
const COL_NEAR := Color(0.35, 0.45, 1.00)
const COL_VIOLET := Color(0.55, 0.25, 1.00)
const COL_FLASH := Color(0.35, 0.45, 1.00)

var _nv := 0
var _stream_mat: ShaderMaterial = null
var _stream_mm: MultiMeshInstance3D = null
var _src := PackedVector4Array()
var _aura: MeshInstance3D = null
var _aura_mat: ShaderMaterial = null
var _pillar: MeshInstance3D = null
var _pillar_mat: ShaderMaterial = null
var _target := Vector3.ZERO     # her chest, lifted
var _ground := Vector3.ZERO     # under her, on the ground
var _charge_age := 0.0
var _refract_it: Dictionary = {}   # the refraction ring's item (refract_ring on), driven by advance()
var _blast_at := -1.0           # own clock (age) at the blast
var _aborted_at := -1.0
var _blast_radius := 3.0
var _blast_n := 0
var _flash_layer: CanvasLayer = null
var _flash_rect: ColorRect = null
var _charge_light := -1         # VfxLights id of the gathering light
var _burst: MeshInstance3D = null
var _burst_mat: ShaderMaterial = null
var _orb: MeshInstance3D = null
var _orb_mat: ShaderMaterial = null
var _spikes: MultiMeshInstance3D = null
var _spikes_mat: ShaderMaterial = null
var _linger: MeshInstance3D = null
var _linger_mat: ShaderMaterial = null
var _motes: GPUParticles3D = null
var _sparks: GPUParticles3D = null
var _flow_s := 1.0
var _ring_mat: ShaderMaterial = null
var _ring_node: Node3D = null


static func make() -> Node3D:
	return new()


# FIRST-USE COST (BlastVfx.prewarm's reason): a new pipeline compiles on its
# first draw and until then Godot skips the object, so the first cast would lose
# its streams. Main calls this once per Ascension-rules level: the whole effect
# is built far down the view axis where it is sub-pixel, drawn for a few frames
# and freed.
static func prewarm_sacrifice(parent: Node, at: Vector3) -> void:
	var n: Node3D = new()
	n.set("warm_at", at)
	parent.add_child(n)
	n.call("begin", PackedFloat32Array([0.0]), 1.0)
	n.call("charge", 0.5, at, at, PackedVector3Array([at + Vector3(1, 0, 0)]))
	n.call("blast", at, 1.0, 1)
	hush_particles(n)
	var tm := parent.get_tree().create_timer(0.7)
	tm.timeout.connect(func():
		if is_instance_valid(n):
			n.queue_free())


# One ribbon: vertices at x = 0..1 along it, y = -0.5 / +0.5 across it; the stream
# shader places every vertex (so one shared mesh, drawn once per instance).
static var _ribbon: ArrayMesh = null


static func _ribbon_mesh() -> ArrayMesh:
	if _ribbon != null:
		return _ribbon
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for i in range(RIBBON_SEGMENTS + 1):
		var x := float(i) / float(RIBBON_SEGMENTS)
		verts.append(Vector3(x, -0.5, 0.0))
		verts.append(Vector3(x, 0.5, 0.0))
	for i in range(RIBBON_SEGMENTS):
		var k := i * 2
		idx.append_array(PackedInt32Array([k, k + 1, k + 2, k + 1, k + 3, k + 2]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_INDEX] = idx
	_ribbon = ArrayMesh.new()
	_ribbon.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return _ribbon


func _sh(name: String) -> ShaderMaterial:
	return _material(name, false)


# One streak/glow instance per entry; `starts` are each person's stream start
# in seconds from the cast, `flow_s` how long each stream runs.
func begin(starts: PackedFloat32Array, flow_s: float) -> void:
	_flow_s = flow_s
	_nv = mini(starts.size(), MAX_PEOPLE)
	_src.resize(MAX_PEOPLE)
	for i in range(MAX_PEOPLE):
		_src[i] = Vector4(0, -1000.0, 0, 1e9)
	for i in range(_nv):
		_src[i] = Vector4(0, 0, 0, starts[i])
	_rng.seed = 0x5ac1f1ce + _nv
	var per := RIBBONS + 1
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _ribbon_mesh()
	mm.instance_count = maxi(1, _nv * per)
	for i in range(_nv):
		for j in range(per):
			var k := i * per + j
			mm.set_instance_transform(k, Transform3D.IDENTITY)
			var glow := j == RIBBONS
			mm.set_instance_custom_data(k, Color(float(i),
				-1.0 if glow else (float(j) + _rng.randf() * 0.5) / float(RIBBONS),
				_rng.randf(), _rng.randf()))
	if _nv == 0:
		mm.set_instance_custom_data(0, Color(0, -1.0, 0, 0))
	mm.custom_aabb = AABB(Vector3(-400, -400, -400), Vector3(800, 800, 800))
	_stream_mat = _sh("sacrifice_stream")
	_stream_mat.set_shader_parameter("flow_s", flow_s)
	_stream_mat.set_shader_parameter("intensity", STREAM_INTENSITY)
	_stream_mat.set_shader_parameter("grow_s", STREAM_GROW_S)
	_stream_mat.set_shader_parameter("pulse_speed", STREAM_PULSE_SPEED)
	_stream_mat.set_shader_parameter("pulse_freq", STREAM_PULSE_FREQ)
	_stream_mat.set_shader_parameter("turns", STREAM_TURNS)
	_stream_mat.set_shader_parameter("width", STREAM_WIDTH)
	_stream_mat.set_shader_parameter("col_far", COL_FAR)
	_stream_mat.set_shader_parameter("col_near", COL_NEAR)
	_stream_mat.set_shader_parameter("col_violet", COL_VIOLET)
	_stream_mm = MultiMeshInstance3D.new()
	_stream_mm.multimesh = mm
	_stream_mm.material_override = _stream_mat
	_stream_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_stream_mm.extra_cull_margin = 400.0
	add_child(_stream_mm)
	# The halo on her.
	_aura_mat = _sh("sacrifice_glow")
	_aura_mat.set_shader_parameter("rays", 10.0)
	_aura_mat.set_shader_parameter("hole", HALO_HOLE)
	_aura_mat.set_shader_parameter("amount", 0.0)
	_aura = _billboard(_aura_mat, 0.01)
	# The column.
	var cyl := CylinderMesh.new()
	cyl.top_radius = PILLAR_RADIUS
	cyl.bottom_radius = PILLAR_RADIUS
	cyl.height = PILLAR_HEIGHT
	cyl.radial_segments = 24
	cyl.rings = 1
	cyl.cap_top = false
	cyl.cap_bottom = false
	_pillar_mat = _sh("sacrifice_pillar")
	_pillar_mat.set_shader_parameter("height", PILLAR_HEIGHT)
	_pillar_mat.set_shader_parameter("amount", 0.0)
	_pillar = MeshInstance3D.new()
	_pillar.mesh = cyl
	_pillar.material_override = _pillar_mat
	_pillar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_pillar.extra_cull_margin = 80.0
	add_child(_pillar)
	_place()


# The lift over the cast: she stands through the CHARGE stage, rises through the
# FLOAT stage (smoothstep) and hangs at the top, bobbing a little, for the CAST
# beat. `age_turns` is the sim age in turns (fractional); `secs` the bob's clock.
static func lift_at(age_turns: float, secs: float) -> float:
	var f0 := float(SacrificeSpell.FLOAT_FROM)
	var e := clampf((age_turns - f0) / (float(SacrificeSpell.CAST_FROM) - f0), 0.0, 1.0)
	e = e * e * (3.0 - 2.0 * e)
	return LIFT_HEIGHT * e + LIFT_BOB * e * sin(secs * 6.0)


# Every drawn frame while the streams flow. `age_s` is the sim time since the
# cast; `target` her (lifted) chest, `ground` the point under her, `victims`
# each gathered person's world point in the order `begin` was given.
func charge(age_s: float, target: Vector3, ground: Vector3, victims: PackedVector3Array) -> void:
	_charge_age = age_s
	_target = target
	_ground = ground
	for i in range(mini(_nv, victims.size())):
		var v: Vector3 = victims[i]
		var w := _src[i].w
		_src[i] = Vector4(v.x, v.y, v.z, w)
	_place()


var _hold := 0                  # drawn frames of the peak hold left (Settings.spell_peak)
const DIM_BRIGHT := -0.2        # the charge sinks the frame's exposure this far at its end...
const DIM_SAT := -0.1
const DIM_CONTRAST := 0.05      # ...so the blast has somewhere to go (released at the blast)


func _place() -> void:
	if _stream_mat == null:
		return
	if warm_at == Vector3.INF and _blast_at < 0.0 and _aborted_at < 0.0:
		# OURS: the gathering mana lights her surroundings, blue-violet, growing
		# with the charge (the outro's look: the light is ON the faces).
		var g := VfxLights.grid_of(_ground)
		if _charge_light < 0:
			_charge_light = VfxLights.add(g.x, g.y, COL_NEAR, 6.0, 0.3, 0.4, 0.0, -1.0, 2.0, 0.15)
		else:
			VfxLights.move(_charge_light, g.x, g.y)
			var ct := clampf(_charge_age / maxf(0.001, _flow_s + 0.5), 0.0, 1.0)
			VfxLights.peak(_charge_light, 0.3 + 1.3 * ct * ct)
			if GradeDirector.peak_on():
				# OURS (spell_peak): the world darkens as the charge builds.
				GradeDirector.request_grade(get_instance_id(), DIM_BRIGHT * ct * ct,
					DIM_SAT * ct * ct, DIM_CONTRAST * ct * ct, 1.0)
	_stream_mat.set_shader_parameter("src", _src)
	_stream_mat.set_shader_parameter("tgt", _target)
	_stream_mat.set_shader_parameter("age", _charge_age)
	var t := clampf(_charge_age / maxf(0.001, _flow_s + 0.5), 0.0, 1.0)
	if _blast_at < 0.0 and _aborted_at < 0.0:
		# the halo swells, the column thickens and brightens with the charge
		var hs := HALO_SIZE * (0.15 + 0.85 * t * t)
		_aura.scale = Vector3.ONE * hs
		_aura.position = _target
		_aura_mat.set_shader_parameter("amount", GLOW_INTENSITY * (0.2 + 0.8 * t))
		_aura_mat.set_shader_parameter("core", HALO_CORE * t * t)
		_aura_mat.set_shader_parameter("spin", _charge_age * 1.1)
		_pillar.position = _ground + Vector3(0, PILLAR_HEIGHT * 0.5, 0)
		var w := 0.25 + 0.75 * t
		_pillar.scale = Vector3(w, 1.0, w)
		_pillar_mat.set_shader_parameter("amount", PILLAR_CHARGE_AMOUNT * t * t)
		_pillar_mat.set_shader_parameter("time_s", _charge_age)


# The sim's blast turn. `at` her point (lifted: the burst is born where she hangs),
# `radius` the blast's radius in cells (== wu), `n` how many were sacrificed. It
# is meant to be the biggest effect in the game, and it scales with the radius:
#   * an energy BALL (solid sphere of light) that swells at her point,
#   * radial light STREAKS bursting out in 3D, upward and sideways (one MultiMesh),
#   * a tall LIGHT COLUMN that surges wide through the blast, and a vertical flash,
#   * a SHOCKWAVE RING rolling out along the ground to the blast radius,
#   * sparks, a lingering ground GLOW and slow rising MOTES that fade,
#   * a short blue screen flash (never a white-out).
func blast(at: Vector3, radius: float, n: int, world: PopWorld = null, gx := 0, gy := 0) -> void:
	_blast_at = age
	if warm_at == Vector3.INF and GradeDirector.peak_on():
		_hold = GradeDirector.HOLD_FRAMES
		print("SPELL_HOLD sacrifice frames=%d" % _hold)
	if warm_at == Vector3.INF:
		# OURS: the biggest light in the game: a blue-white flash over the whole
		# blast radius and a long violet afterglow; the biggest kick.
		VfxLights.kill(_charge_light)
		_charge_light = -1
		var bg := VfxLights.grid_of(_ground)
		VfxLights.add(bg.x, bg.y, Color(0.38, 0.52, 1.0), radius + 6.0, 3.0,
			0.02, 0.25, 1.8, 3.0, 0.15)
		VfxLights.add(bg.x, bg.y, COL_VIOLET, radius + 3.0, 1.6, 0.4, 0.6, 3.0, 1.5, 0.3)
		CameraImpulse.kick_at(0.9, bg.x, bg.y)
		# OURS (ground_scars): a ring of flattened, scorched ground at the blast's
		# edge, a bald disc inside it.
		GroundScar.ring(bg.x, bg.y, radius * 0.85, 1.7, 0.85, 0.0)
		GroundScar.mark(bg.x, bg.y, radius * 0.6, 0.35, 0.0)
	_blast_radius = radius
	_blast_n = n
	_target = at
	_aura.visible = false
	_stream_mm.visible = false
	# the star at her point: a small white-hot core, blue-violet spikes
	var s := clampf(radius * BURST_SIZE_PER_CELL, 3.0, 12.0)
	_burst_mat = _sh("sacrifice_glow")
	_burst_mat.set_shader_parameter("rays", 14.0)
	_burst_mat.set_shader_parameter("amount", BURST_INTENSITY)
	_burst_mat.set_shader_parameter("core", 1.0)
	_burst = _billboard(_burst_mat, s)
	_burst.position = at
	# the energy ball
	var sph := SphereMesh.new()
	sph.radius = 1.0
	sph.height = 2.0
	sph.radial_segments = 32
	sph.rings = 16
	_orb_mat = _sh("sacrifice_orb")
	_orb_mat.set_shader_parameter("amount", ORB_INTENSITY)
	_orb = MeshInstance3D.new()
	_orb.mesh = sph
	_orb.material_override = _orb_mat
	_orb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_orb.extra_cull_margin = 80.0
	_orb.position = at
	_orb.scale = Vector3.ONE * 0.1
	add_child(_orb)
	# the 3D streaks
	var smm := MultiMesh.new()
	smm.transform_format = MultiMesh.TRANSFORM_3D
	smm.use_custom_data = true
	smm.mesh = _quad_mesh()
	smm.instance_count = SPIKES
	var rg := RandomNumberGenerator.new()
	rg.seed = 0x5b17 + n
	for i in range(SPIKES):
		var az := rg.randf() * TAU
		var y := clampf(pow(rg.randf(), 0.7) * 1.1 - 0.12, -0.12, 1.0)   # upward and sideways
		var hz := sqrt(maxf(0.0, 1.0 - y * y))
		smm.set_instance_transform(i, Transform3D.IDENTITY)
		smm.set_instance_custom_data(i, Color(cos(az) * hz, y, sin(az) * hz, 0.45 + rg.randf() * 0.55))
	smm.custom_aabb = AABB(Vector3(-400, -400, -400), Vector3(800, 800, 800))
	_spikes_mat = _sh("sacrifice_spikes")
	_spikes_mat.set_shader_parameter("reach", radius * SPIKES_REACH)
	_spikes_mat.set_shader_parameter("centre", at)
	_spikes_mat.set_shader_parameter("intensity", SPIKES_INTENSITY)
	_spikes = MultiMeshInstance3D.new()
	_spikes.multimesh = smm
	_spikes.material_override = _spikes_mat
	_spikes.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_spikes.extra_cull_margin = 400.0
	add_child(_spikes)
	# the column surges (its width follows in advance())
	_pillar.position = _ground + Vector3(0, PILLAR_HEIGHT * 0.5, 0)
	# the lingering ground glow
	_linger_mat = _sh("sacrifice_glow")
	_linger_mat.set_shader_parameter("rays", 0.0)
	_linger_mat.set_shader_parameter("core", 0.0)
	_linger_mat.set_shader_parameter("hole", 0.0)
	_linger_mat.set_shader_parameter("amount", 0.0)
	_linger = _billboard(_linger_mat, clampf(radius * LINGER_SIZE_PER_CELL, 6.0, 24.0))
	_linger.position = _ground + Vector3(0, 0.8, 0)
	# the ground shockwave ring, blue-violet
	if world != null and warm_at == Vector3.INF:
		_add_ring(world, gx, gy, radius, false, RING_S)
		var it: Dictionary = _items[-1]
		_ring_mat = it["mat"]
		_ring_node = it["node"]
		_ring_mat.set_shader_parameter("c_ring", Color(0.28, 0.32, 0.9))
		var n_items := _items.size()
		_add_refract(world, float(gx), float(gy), radius, RING_S + 0.15, 1.5)
		if _items.size() > n_items:
			_refract_it = _items[-1]          # advance() drives it (see "the ring")
	# sparks, flung outward
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.35
	pm.direction = Vector3(0, 1, 0)
	pm.spread = 180.0
	pm.initial_velocity_min = radius * 0.8
	pm.initial_velocity_max = radius * 3.0
	pm.gravity = Vector3(0, -2.5, 0)
	pm.damping_min = 1.0
	pm.damping_max = 2.0
	pm.scale_min = 0.5
	pm.scale_max = 1.3
	pm.color_ramp = _spark_ramp()
	_sparks = _particles(SPARKS_BASE + SPARKS_PER_PERSON * n, 1.2, true, pm, 0.22, false, true)
	_sparks.position = at
	_sparks.emitting = true
	# motes: slow, soft, rising from the whole blasted disc, lingering
	var mm := ParticleProcessMaterial.new()
	mm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	mm.emission_sphere_radius = maxf(1.0, radius * 0.5)
	mm.direction = Vector3(0, 1, 0)
	mm.spread = 25.0
	mm.initial_velocity_min = 0.6
	mm.initial_velocity_max = 2.0
	mm.gravity = Vector3(0, 0.15, 0)
	mm.scale_min = 0.6
	mm.scale_max = 1.6
	mm.color_ramp = _spark_ramp()
	_motes = _particles(MOTES_BASE + MOTES_PER_PERSON * n, MOTES_S, true, mm, 0.3, false, true)
	_motes.explosiveness = 0.3
	_motes.position = _ground + Vector3(0, 0.3, 0)
	_motes.emitting = true
	# the screen flash (the exposure spike in the Ascension look: advance() asks
	# the grade director instead, and no rectangle is built)
	_flash_layer = CanvasLayer.new()
	_flash_layer.layer = 90
	_flash_rect = ColorRect.new()
	_flash_rect.color = Color(COL_FLASH.r, COL_FLASH.g, COL_FLASH.b, 0.0)
	_flash_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flash_layer.add_child(_flash_rect)
	add_child(_flash_layer)
	if warm_at != Vector3.INF:
		_flash_layer.visible = false


static func _spark_ramp() -> GradientTexture1D:
	var ramp := Gradient.new()
	ramp.offsets = PackedFloat32Array([0.0, 0.25, 1.0])
	ramp.colors = PackedColorArray([Color(0.75, 0.85, 1.0, 1), Color(0.40, 0.50, 1.0, 0.9),
			Color(0.45, 0.25, 1.0, 0.0)])
	var rt := GradientTexture1D.new()
	rt.gradient = ramp
	return rt


# She was killed before the blast: the streams fade, the light goes out.
func abort() -> void:
	_aborted_at = age


# Her chest/ground follow her while the blast plays (she falls under the light).
func follow(target: Vector3, ground: Vector3) -> void:
	_target = target
	_ground = ground


func advance(dt: float) -> bool:
	if not is_instance_valid(self):
		return false
	if _hold > 0 and _blast_at >= 0.0:
		# THE VISUAL HOLD (see MeteorVfx): the blast frame stands, graded; the
		# sim, the input and the audio go on.
		_hold -= 1
		GradeDirector.request_hold(get_instance_id())
		return true
	age += dt
	if _aborted_at >= 0.0:
		VfxLights.kill(_charge_light)
		_charge_light = -1
		var f := 1.0 - clampf((age - _aborted_at) / 0.5, 0.0, 1.0)
		if _stream_mat != null:
			_stream_mat.set_shader_parameter("intensity", STREAM_INTENSITY * f)
		_aura_mat.set_shader_parameter("amount", GLOW_INTENSITY * f)
		_pillar_mat.set_shader_parameter("amount", PILLAR_CHARGE_AMOUNT * f)
		if f <= 0.0:
			queue_free()
			return false
		return true
	if _blast_at < 0.0:
		return true
	var t := age - _blast_at
	var cells := _blast_radius
	# the column: surges wide with the blast's radius and rises, then thins and fades
	var pt := clampf(t / PILLAR_BLAST_S, 0.0, 1.0)
	var surge := sin(minf(pt * 1.6, 1.0) * PI * 0.5)
	var wid := lerpf(0.6, 1.0 + cells * PILLAR_BLAST_WIDEN, surge) * (1.0 - 0.75 * pt)
	_pillar.scale = Vector3(wid, 1.0 + 0.3 * surge, wid)
	_pillar.position = _ground + Vector3(0, PILLAR_HEIGHT * 0.5 * (1.0 + 0.3 * surge), 0)
	_pillar_mat.set_shader_parameter("amount", PILLAR_BLAST_AMOUNT * (1.0 - pt) * (1.0 - pt))
	_pillar_mat.set_shader_parameter("time_s", t * 3.0)
	_pillar.visible = pt < 1.0
	# the star at her point: blooms and fades fast
	var st := clampf(t / 0.55, 0.0, 1.0)
	_burst.position = _target
	_burst_mat.set_shader_parameter("amount", BURST_INTENSITY * (1.0 - st) * (1.0 - st))
	_burst_mat.set_shader_parameter("spin", t * 0.9)
	_burst.scale = Vector3.ONE * clampf(cells * BURST_SIZE_PER_CELL, 3.0, 12.0) * (0.5 + 0.8 * sqrt(st))
	_burst.visible = st < 1.0
	# the energy ball: swells fast, then thins away, drifting up
	var ot := clampf(t / ORB_S, 0.0, 1.0)
	var swell := 1.0 - pow(1.0 - minf(ot * 2.2, 1.0), 2.0)
	_orb.position = _target + Vector3(0, 0.6 * ot * cells * 0.1, 0)
	_orb.scale = Vector3.ONE * maxf(0.1, clampf(cells * ORB_SIZE_PER_CELL, 1.5, 5.5) * swell * (1.0 + 0.25 * ot))
	_orb_mat.set_shader_parameter("prog", ot)
	_orb.visible = ot < 1.0
	# the 3D streaks
	var kt := clampf(t / SPIKES_S, 0.0, 1.0)
	_spikes_mat.set_shader_parameter("t", kt)
	_spikes.visible = kt < 1.0
	# the lingering glow: rises with the blast and decays slowly
	var lt := clampf(t / LINGER_S, 0.0, 1.0)
	_linger.position = _ground + Vector3(0, 0.8, 0)
	_linger_mat.set_shader_parameter("amount", LINGER_AMOUNT * minf(t * 4.0, 1.0) * pow(1.0 - lt, 1.5))
	_linger.visible = lt < 1.0
	_sparks.position = _target
	# the ring
	if _ring_mat != null:
		var rp := clampf(t / RING_S, 0.0, 1.0)
		_ring_mat.set_shader_parameter("prog", rp)
		_ring_node.visible = rp < 1.0
	# The refraction ring (Settings.refract_ring) is a BlastVfx item, but this
	# class never calls _apply_items, so its `prog` stayed 0 for ever and the
	# shader (which discards at prog 0) drew nothing: drive it like the ring.
	if not _refract_it.is_empty():
		var ft := clampf(t / float(_refract_it["life"]), 0.0, 1.0)
		(_refract_it["mat"] as ShaderMaterial).set_shader_parameter("prog", ft)
		(_refract_it["node"] as Node3D).visible = ft < 1.0
	# the screen flash: short, blue
	if warm_at == Vector3.INF and GradeDirector.uses_exposure():
		var xt := clampf(t / FLASH_S, 0.0, 1.0)
		GradeDirector.request_flash(get_instance_id(), (1.0 - xt) * (1.0 - xt), 2.0)
		_flash_layer.visible = false
	elif _flash_rect != null:
		var ft := clampf(t / FLASH_S, 0.0, 1.0)
		var a := FLASH_ALPHA * (1.0 - ft) * (1.0 - ft)
		_flash_rect.color = Color(COL_FLASH.r, COL_FLASH.g, COL_FLASH.b, a)
	if t >= END_S:
		queue_free()
		return false
	return true
