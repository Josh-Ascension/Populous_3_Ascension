extends "res://render/BlastVfx.gd"
#
# THE ASCENSION LOOK OF LIGHTNING (OURS). Settings.lightning_vfx = "strike" | "storm"
# builds one of these per STRIKE, on top of the bolt ribbon Main._draw_bolts draws
# ("glow" is the ribbon alone, no node). It borrows BlastVfx's billboards,
# particle helper, ground-seated ring and item animator, and Main drives it with
# advance(dt) from the game clock exactly as it does the Blast impact.
#
# RENDER ONLY. The shot, the strike turn, the bolt's polyline, the shockwave, the
# kills and the scorch fire are the sim's and are untouched; this draws over the
# same beat (flash, ground ring, sparks, embers, smoke), and for "storm" one
# additive screen rect that lights the surroundings. Nothing casts a shadow, no
# per-frame allocation: pieces are built once and animated by uniforms.

const STORM_V := "storm"
const C_SPARK_HOT := Color(0.85, 0.92, 1.0, 1.0)
const C_RING := Color(0.55, 0.70, 1.0)

var _sky_layer: CanvasLayer = null
var _sky_mat: ShaderMaterial = null
var _flick := RandomNumberGenerator.new()


static func make_strike(v: String, world: PopWorld, gx: int, gy: int,
		cam: Camera3D = null, warm_at := Vector3.INF) -> Node3D:
	var n: Node3D = new()
	n.set("warm_at", warm_at)
	n.call("_build_strike", v, world, gx, gy, cam)
	return n


# First-use cost, as BlastVfx.prewarm: compile the strike's pipelines far down the
# view axis (sub-pixel) once per look change instead of on the first cast.
static func prewarm_strike(parent: Node3D, world: PopWorld, v: String, at: Vector3) -> Node3D:
	var imp: Node3D = make_strike(v, world, 0, 0, null, at)
	parent.add_child(imp)
	imp.call("_prewarm_extras", v)
	hush_particles(imp)
	return imp


# The pieces make_strike does not own: the bolt ribbon's shader (a speck of quad),
# the forks' additive canvas material and, for storm, the sky rect (one pixel,
# amount 0). All of them draw for the node's few frames, then go with it.
func _prewarm_extras(v: String) -> void:
	var q := MeshInstance3D.new()
	q.mesh = _quad_mesh()
	var bm := ShaderMaterial.new()
	bm.shader = load("res://render/lightning_bolt.gdshader")
	q.material_override = bm
	q.scale = Vector3.ONE * 0.01
	q.extra_cull_margin = 40.0
	add_child(q)
	if v == STORM_V:
		var cl := CanvasLayer.new()
		cl.layer = 1
		add_child(cl)
		var r := ColorRect.new()
		r.size = Vector2(1, 1)
		var m := ShaderMaterial.new()
		m.shader = _shader("lightning_sky", false)
		r.material = m
		cl.add_child(r)


func _build_strike(v: String, world: PopWorld, gx: int, gy: int, cam: Camera3D) -> void:
	variant = v
	_flick.seed = gx * 977 + gy * 31 + 9
	_rng.seed = gx * 131 + gy * 7 + 11
	var c: Vector3 = GlobeMesh.cell_pos(world, gx, gy) if warm_at == Vector3.INF else warm_at
	position = c
	if warm_at == Vector3.INF:
		# OURS: the strike LIGHTS the land (blue-white, big, brief, with the two
		# return strokes as a flicker) instead of whiting the screen out; a short
		# sharp kick.
		VfxLights.add(float(gx), float(gy), Color(0.62, 0.78, 1.0), 10.0, 2.8,
			0.008, 0.07, 0.5, 2.0, 0.55)
		VfxLights.add(float(gx), float(gy), Color(1.0, 0.8, 0.5), 2.6, 0.8,
			0.05, 0.3, 1.2, 0.6, 0.4)
		CameraImpulse.kick_at(0.36, float(gx), float(gy))
		# OURS (ground_scars): a fulgurite, a glassy dark star with a hot centre
		# that cools, inside a faint soot halo.
		GroundScar.mark(float(gx), float(gy), 2.6, 0.3, 0.0)
		GroundScar.fulgurite(float(gx), float(gy))
	# 1. The strike flash: white-hot, blue at the rim, gone in ~0.2 s.
	var fm := _material("lightning_flash", false)
	fm.set_shader_parameter("intensity", 1.5)
	_item(_billboard(fm, 1.0), fm, 0.22, 2.0, 4.0, 0.45, 0.6, 1.0)
	# 2. A wider, fainter blue halo that lingers a little: light on the air.
	var hm := _material("lightning_flash", false)
	hm.set_shader_parameter("intensity", 0.45)
	hm.set_shader_parameter("rays", 0.0)
	hm.set_shader_parameter("c_hot", Color(0.7, 0.8, 1.0))
	_item(_billboard(hm, 1.0), hm, 0.5, 4.5, 6.5, 0.5, 0.7, 1.0)
	# 3. The ground: a scorched strike point with radial burn streaks, a brief
	# bright flash that decays unevenly and a thin broken blue-white shock
	# (render/blast_ground.gdshader, mode 1) - no circle.
	_add_ground(world, gx, gy, 2.4, 1.6, true)
	# 4. The scorch's glow: a small smouldering patch of animated fire that
	# outlasts the flash (the scorch itself is the sim's fire thing).
	var sm := _material("blast_fire", false)
	sm.set_shader_parameter("intensity", 0.85)
	sm.set_shader_parameter("seed", 3.0)
	sm.set_shader_parameter("rise", 0.9)
	sm.set_shader_parameter("c_hot", Color(1.0, 0.82, 0.45))
	sm.set_shader_parameter("c_mid", Color(1.0, 0.42, 0.08))
	_item(_billboard(sm, 1.0), sm, 1.6, 1.5, 1.0, 0.12, 0.35, 1.0)
	# 5. Sparks: a fast blue-white spray that cools to orange.
	var sp := ParticleProcessMaterial.new()
	sp.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	sp.emission_sphere_radius = 0.12
	sp.direction = Vector3(0, 1, 0)
	sp.spread = 80.0
	sp.initial_velocity_min = 2.5
	sp.initial_velocity_max = 8.0
	sp.gravity = Vector3(0, -14.0, 0)
	sp.scale_min = 0.25
	sp.scale_max = 0.8
	sp.color_ramp = _ramp([C_SPARK_HOT, Color(1.0, 0.75, 0.35, 0.95),
			Color(0.8, 0.25, 0.05, 0.0)], [0.0, 0.35, 1.0])
	var spp := _particles(40, 0.6, true, sp, 0.15, false, true)
	spp.position = Vector3(0, 0.2, 0)
	spp.emitting = true
	# 6. Embers: slow, orange, hang in the air a while.
	var em := ParticleProcessMaterial.new()
	em.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	em.emission_sphere_radius = 0.3
	em.direction = Vector3(0, 1, 0)
	em.spread = 60.0
	em.initial_velocity_min = 0.6
	em.initial_velocity_max = 2.4
	em.gravity = Vector3(0, -1.2, 0)
	em.damping_min = 0.4
	em.damping_max = 1.0
	em.scale_min = 0.4
	em.scale_max = 1.0
	em.color_ramp = _ramp([Color(1.0, 0.8, 0.4, 0.0), Color(1.0, 0.55, 0.15, 0.95),
			Color(0.6, 0.12, 0.02, 0.0)], [0.0, 0.15, 1.0])
	var emp := _particles(24, 1.6, true, em, 0.11, false, true)
	emp.explosiveness = 0.5
	emp.position = Vector3(0, 0.2, 0)
	emp.emitting = true
	# 7. Lingering smoke: noise-shaped billows rising off the scorch.
	var skp := billow_dust(self, 5, 2.4, Color(0.26, 0.25, 0.27, 0.7), 0.9, 1.6, 0.1, 0.35)
	skp.position = Vector3(0, 0.25, 0)
	total = 2.5
	# 8. STORM only: the flash lights the land round it and the sky above.
	if v == STORM_V and cam != null and warm_at == Vector3.INF \
			and not GradeDirector.uses_exposure():
		_build_sky(cam)
	for it in _items:
		total = maxf(total, float(it["life"]))
	total += 0.05
	_apply_items()


func _build_sky(cam: Camera3D) -> void:
	_sky_layer = CanvasLayer.new()
	_sky_layer.layer = 1                  # over the 3D view, under the panel
	add_child(_sky_layer)
	var rect := ColorRect.new()
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_sky_mat = ShaderMaterial.new()
	_sky_mat.shader = _shader("lightning_sky", false)
	rect.material = _sky_mat
	_sky_layer.add_child(rect)
	var vp := cam.get_viewport().get_visible_rect().size
	var centre := Vector2(0.5, 0.6)
	if not cam.is_position_behind(position):
		centre = cam.unproject_position(position) / vp
	_sky_mat.set_shader_parameter("centre", centre)
	_sky_mat.set_shader_parameter("aspect", vp.x / maxf(vp.y, 1.0))
	_sky_mat.set_shader_parameter("amount", 0.0)


# The wash: a hard first flash, a dip, a second return stroke, then a long
# flickering decay. Seconds from the strike.
static func sky_amount(t: float, jitter: float) -> float:
	var a := 0.0
	if t < 0.08:
		a = 1.0
	elif t < 0.13:
		a = 0.35
	elif t < 0.30:
		a = 0.85 - (t - 0.13) * 2.4
	else:
		a = 0.45 * exp(-(t - 0.30) * 6.0)
	return maxf(0.0, a) * (0.75 + 0.25 * jitter)


func advance(dt: float) -> bool:
	if _sky_mat != null:
		_sky_mat.set_shader_parameter("amount", sky_amount(age + dt, _flick.randf()))
	elif variant == STORM_V and warm_at == Vector3.INF and GradeDirector.uses_exposure() \
			and age < 1.5:
		# OURS: the same wash curve as an exposure SPIKE through the grade
		# director (no screen rectangle): the frame keeps its shapes.
		GradeDirector.request_flash(get_instance_id(),
			sky_amount(age + dt, _flick.randf()) * 0.9, 1.0)
	return super.advance(dt)
