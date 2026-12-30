extends Node3D
#
# THE ASCENSION LOOK OF BLAST (OURS). Settings.blast_vfx = "particles" | "stylised"
# (the "original" and "upscaled" looks keep the decoded sprites and live in Main
# and EffectSprites). One node per FIREBALL IN FLIGHT (make_shot) and one per
# IMPACT (make_impact); Main drives both with advance(dt) from the game clock and
# frees them through it.
#
# RENDER ONLY. Nothing here reads or writes the simulation: the shot's launch,
# path and impact turn, the shockwave's knock, the scorch, the building bend and
# the dynamic light at the explosion are all the sim's, untouched. This draws
# over the same beats, and Main hides the original sprite run (it is kept alive
# because the explosion's dynamic light is attached to it).
#
# Everything is unlit (additive or alpha blended), as the original's effects
# are. Positions are in the flat world's own frame: the caller hands this the
# engine-seated world points (GlobeMesh.flat_pos, curvature drop included), and
# the ground ring is a disc whose every vertex is seated on the ground and
# dropped the same way. Nothing re-seats on a camera move (as the sprite runs do
# only per turn): the whole effect lives under a second and a half.
#
# Sizes are in world units, 1 wu = 1 grid cell; the original's explosion sprite
# is 100 px = ~2 wu wide and its fireball head 16 px = ~0.32 wu.

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const VfxLights = preload("res://render/VfxLights.gd")
const CameraImpulse = preload("res://render/CameraImpulse.gd")
const GradeDirector = preload("res://render/GradeDirector.gd")
const GroundScar = preload("res://render/GroundScar.gd")
const VfxKit = preload("res://render/VfxKit.gd")

const SHADER_DIR := "res://render/"
const PARTICLES := "particles"
const STYLISED := "stylised"

# The ground tint when the cell's own colour is not at hand: a neutral earth.
const EARTH := Color(0.46, 0.34, 0.21)
const GRASS_FLECK := Color(0.30, 0.42, 0.16)

static var _shader_cache := {}
static var _quad: QuadMesh = null
static var _tex_cache := {}

var variant := PARTICLES
var age := 0.0
var total := 1.0
var is_shot := false
var finished := false
var _items: Array = []          # animated impact pieces (dictionaries)
var _rng := RandomNumberGenerator.new()

# shot parts
var _core: MeshInstance3D = null
var _halo: MeshInstance3D = null
var _core_mat: ShaderMaterial = null
var _halo_mat: ShaderMaterial = null
var _trail: Array = []          # MeshInstance3D x4
var _trail_mats: Array = []
var _embers: GPUParticles3D = null
var _finish_at := 0.0
var warm_at := Vector3.INF      # prewarm: build at this point, skip the ground ring


# --- shared resources -----------------------------------------------------------

# The shader file's text with `blend_add` rewritten to `blend_mix` for the toon
# looks (a render_mode cannot be switched at runtime).
static func _shader(name: String, mix: bool) -> Shader:
	var key := "%s:%d" % [name, 1 if mix else 0]
	if _shader_cache.has(key):
		return _shader_cache[key]
	var code := FileAccess.get_file_as_string(SHADER_DIR + name + ".gdshader")
	if mix:
		code = code.replace("blend_add", "blend_mix")
	var sh := Shader.new()
	sh.code = code
	_shader_cache[key] = sh
	return sh


static func _material(name: String, mix: bool) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = _shader(name, mix)
	return m


static func _quad_mesh() -> QuadMesh:
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2.ONE
	return _quad


# A radial dot: soft (smooth falloff) or hard (crisp disc), for particle quads.
static func _dot(hard: bool) -> GradientTexture2D:
	var key := "dot:%d" % (1 if hard else 0)
	if _tex_cache.has(key):
		return _tex_cache[key]
	var g := Gradient.new()
	if hard:
		g.offsets = PackedFloat32Array([0.0, 0.78, 0.82, 1.0])
		g.colors = PackedColorArray([Color.WHITE, Color.WHITE,
				Color(1, 1, 1, 0), Color(1, 1, 1, 0)])
	else:
		g.offsets = PackedFloat32Array([0.0, 0.35, 1.0])
		g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.45),
				Color(1, 1, 1, 0)])
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(1.0, 0.5)
	t.width = 64
	t.height = 64
	_tex_cache[key] = t
	return t


static func _ramp(cols: Array, offs: Array) -> GradientTexture1D:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array(offs)
	g.colors = PackedColorArray(cols)
	var t := GradientTexture1D.new()
	t.gradient = g
	return t


func _billboard(mat: ShaderMaterial, size: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = _quad_mesh()
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.scale = Vector3.ONE * size
	# Billboards sit a few wu off the ground the terrain shader drops.
	mi.extra_cull_margin = 40.0
	add_child(mi)
	return mi


func _particles(amount: int, life: float, one_shot: bool, pm: ParticleProcessMaterial,
		size: float, hard: bool, additive: bool, tint_ramp := true) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.one_shot = one_shot
	p.explosiveness = 1.0 if one_shot else 0.0
	p.local_coords = false
	p.use_fixed_seed = true
	p.seed = 1234
	p.fixed_fps = 0
	p.visibility_aabb = AABB(Vector3(-12, -12, -12), Vector3(24, 24, 24))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(size, size)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = _dot(hard)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	m.disable_fog = true
	m.no_depth_test = false
	q.material = m
	p.draw_pass_1 = q
	add_child(p)
	return p


# --- the fireball in flight -----------------------------------------------------

static func make_shot(v: String) -> Node3D:
	var n: Node3D = new()
	n.call("_build_shot", v)
	return n


func _build_shot(v: String) -> void:
	variant = v
	is_shot = true
	_rng.seed = 77
	var toon := v == STYLISED
	_core_mat = _material("blast_fire", toon)
	_core_mat.set_shader_parameter("toon", 1.0 if toon else 0.0)
	_core_mat.set_shader_parameter("intensity", 1.0 if toon else 1.5)
	_core_mat.set_shader_parameter("rise", 1.6)
	_core = _billboard(_core_mat, 1.15 if toon else 0.95)
	if not toon:
		_halo_mat = _material("blast_fire", false)
		_halo_mat.set_shader_parameter("intensity", 0.32)
		_halo_mat.set_shader_parameter("seed", 3.0)
		_halo_mat.set_shader_parameter("c_hot", Color(1.0, 0.62, 0.22))
		_halo = _billboard(_halo_mat, 2.1)
	# The four trail puffs the sim keeps (SpellShot.BLAST_TRAIL_COUNT): soft smoke
	# balls here, cel-shaded balls in the toon look. Sizes follow the original's
	# 14/11/9/5 px shrink, scaled up.
	var sizes := [0.78, 0.64, 0.52, 0.40]
	for i in range(4):
		var pm := _material("blast_puff", false)
		pm.set_shader_parameter("toon", 1.0 if toon else 0.0)
		pm.set_shader_parameter("seed", float(i) * 1.7 + 0.3)
		pm.set_shader_parameter("opacity", 0.55)
		if not toon:
			pm.set_shader_parameter("c_light", Color(0.62, 0.50, 0.40))
			pm.set_shader_parameter("c_dark", Color(0.22, 0.18, 0.16))
		_trail_mats.append(pm)
		_trail.append(_billboard(pm, sizes[i] * (1.15 if toon else 1.0)))
	if not toon:
		var e := ParticleProcessMaterial.new()
		e.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		e.emission_sphere_radius = 0.10
		e.direction = Vector3(0, 1, 0)
		e.spread = 180.0
		e.initial_velocity_min = 0.2
		e.initial_velocity_max = 1.1
		e.gravity = Vector3(0, 0.7, 0)
		e.damping_min = 0.6
		e.damping_max = 1.4
		e.scale_min = 0.35
		e.scale_max = 1.0
		var sc := Curve.new()
		sc.add_point(Vector2(0, 1))
		sc.add_point(Vector2(1, 0.05))
		var sct := CurveTexture.new()
		sct.curve = sc
		e.scale_curve = sct
		e.color_ramp = _ramp([Color(1, 0.95, 0.7, 1), Color(1, 0.55, 0.10, 0.9),
				Color(0.55, 0.08, 0.02, 0.0)], [0.0, 0.35, 1.0])
		_embers = _particles(70, 0.55, false, e, 0.16, false, true)


# The shot's world points this frame: the head, and the trail's four (a Vector3,
# or null where the sim does not show that puff — it has not flown that far, or
# the shot has landed).
func place(head: Vector3, trail: Array) -> void:
	if finished:
		return
	position = Vector3.ZERO     # children are placed in world coordinates
	if _core != null:
		_core.position = head
	if _halo != null:
		_halo.position = head
	if _embers != null:
		_embers.position = head
	for i in range(_trail.size()):
		var mi: MeshInstance3D = _trail[i]
		var tp = trail[i] if i < trail.size() else null
		mi.visible = tp != null
		if tp != null:
			mi.position = tp as Vector3


# The shot has arrived: the head and puffs go, the embers already in the air
# live out their own half second.
func finish() -> void:
	if finished:
		return
	finished = true
	for mi in [_core, _halo]:
		if mi != null:
			(mi as Node3D).visible = false
	for mi in _trail:
		(mi as Node3D).visible = false
	if _embers != null:
		_embers.emitting = false
	_finish_at = age + 0.65


# --- the impact ---------------------------------------------------------------

static func make_impact(v: String, world: PopWorld, gx: int, gy: int,
		warm_at := Vector3.INF) -> Node3D:
	var n: Node3D = new()
	n.set("warm_at", warm_at)
	n.call("_build_impact", v, world, gx, gy)
	return n


# FIRST-USE COST. Every new shader and particle pipeline compiles on its first
# draw (measured: a 3 s stall on the first Blast, with these six shaders). Main
# calls this once per look change: it draws one of each far down the view axis,
# where it is sub-pixel, for a few frames, then frees itself — so the stall lands
# at level start and not on the player's first cast.
# Returns the nodes it added, every one of which the timer frees.
# A warm-up copy stands 90 wu ahead, behind the ground, but what it throws up can
# clear a low horizon: the Meteor's sparks and stones showed as yellow and flat grey
# discs over the reincarnation site. Its particles are drawn (so their pipelines
# compile) with quads far under a pixel.
static func hush_particles(root: Node) -> void:
	if root is GPUParticles3D and (root as GPUParticles3D).draw_pass_1 is QuadMesh:
		var q: QuadMesh = (root as GPUParticles3D).draw_pass_1.duplicate()
		q.size *= 0.001
		(root as GPUParticles3D).draw_pass_1 = q
	# (nothing steps a warm-up copy, so its billboards keep the size set here)
	if root.get("_items") is Array:
		for it in root.get("_items"):
			if it is Dictionary and is_instance_valid(it.get("node")):
				(it["node"] as Node3D).scale *= 0.01
	for c in root.get_children():
		hush_particles(c)


static func prewarm(parent: Node3D, world: PopWorld, v: String, at: Vector3) -> Array:
	var shot: Node3D = make_shot(v)
	parent.add_child(shot)
	shot.call("place", at, [at, at, at, at])
	var imp: Node3D = make_impact(v, world, 0, 0, at)
	parent.add_child(imp)
	hush_particles(shot)
	hush_particles(imp)
	# Both go with the timer. The impact is driven by nobody (it is not in
	# Main._blast_fx, whose advance would end it), so left alone it stood
	# frozen on its first frame — the white-hot flash in its orange halo —
	# 90 wu down the view axis for the rest of the level: one orb in the sky
	# per look change (play-test 2026-11-05, the "orange orbs").
	var nodes: Array = [shot, imp]
	if parent.is_inside_tree():
		parent.get_tree().create_timer(0.6).timeout.connect(func():
			for n in nodes:
				if is_instance_valid(n):
					(n as Node).queue_free())
	return nodes


func _item(node: Node3D, mat: ShaderMaterial, life: float, s0: float, s1: float,
		lift0: float, lift1: float, ease_pow := 2.0) -> Dictionary:
	var d := {"node": node, "mat": mat, "life": life, "s0": s0, "s1": s1,
			"l0": lift0, "l1": lift1, "ep": ease_pow, "vel": Vector3.ZERO,
			"flip": false}
	_items.append(d)
	return d


func _build_impact(v: String, world: PopWorld, gx: int, gy: int) -> void:
	variant = v
	_rng.seed = gx * 131 + gy * 7 + 5
	var c: Vector3 = GlobeMesh.cell_pos(world, gx, gy) if warm_at == Vector3.INF else warm_at
	position = c            # the node IS the cell; pieces hang off it
	if warm_at == Vector3.INF:
		# OURS: the fireball lights the ground and huts round it (VfxLights), and
		# kicks the camera a little. A warm flash that peaks fast, then a short
		# flickering ember glow.
		VfxLights.add(float(gx), float(gy), Color(1.0, 0.62, 0.28), 6.5, 2.4,
			0.03, 0.08, 0.5, 1.3, 0.25)
		VfxLights.add(float(gx), float(gy), Color(1.0, 0.45, 0.15), 3.2, 0.9,
			0.1, 0.2, 1.4, 0.8, 0.5)
		CameraImpulse.kick_at(0.28, float(gx), float(gy))
		# OURS (ground_scars): a scorch with a few seconds of ember glow.
		GroundScar.mark(float(gx), float(gy), 2.7, 0.8, 0.85)
	var toon := v == STYLISED
	if toon:
		_impact_stylised(world, gx, gy)
	else:
		_impact_particles(world, gx, gy)
	_add_refract(world, float(gx), float(gy), 3.4, 0.55)
	for it in _items:
		total = maxf(total, float(it["life"]))
	total += 0.05
	_apply_items()


func _impact_particles(world: PopWorld, gx: int, gy: int) -> void:
	# 1. The flash: a hard white-hot burst for the first ~0.16 s.
	var fm := _material("blast_fire", false)
	fm.set_shader_parameter("intensity", 1.25)
	fm.set_shader_parameter("c_mid", Color(1.0, 0.85, 0.5))
	fm.set_shader_parameter("seed", 1.0)
	_item(_billboard(fm, 1.0), fm, 0.14, 1.8, 3.0, 0.6, 0.8, 1.0)
	# 2. A wide faint halo: the short flare of light on the air and ground round it.
	var hm := _material("blast_fire", false)
	hm.set_shader_parameter("intensity", 0.2)
	hm.set_shader_parameter("c_hot", Color(1.0, 0.60, 0.20))
	hm.set_shader_parameter("c_mid", Color(1.0, 0.45, 0.10))
	hm.set_shader_parameter("seed", 5.0)
	_item(_billboard(hm, 1.0), hm, 0.36, 2.4, 3.6, 0.5, 0.7, 1.0)
	# 3. The fireball itself: a simulated explosion that turns to smoke
	# (Settings.fire_smoke = "volume"), else animated noise fire that swells and thins.
	var sim = load("res://render/vfx/SimSmoke.gd")
	if sim.on:
		var xm: ShaderMaterial = sim.burst_material(float((gx * 7 + gy * 3) % 31) * 0.7)
		xm.set_shader_parameter("glow", 1.1)
		_item(_billboard(xm, 1.0), xm, 1.7, 3.2, 4.8, 0.1, 0.5, 2.0)
	else:
		var bm := _material("blast_fire", false)
		bm.set_shader_parameter("intensity", 0.95)
		bm.set_shader_parameter("c_hot", Color(1.0, 0.88, 0.5))
		bm.set_shader_parameter("seed", 2.0)
		_item(_billboard(bm, 1.0), bm, 0.78, 1.3, 2.6, 0.7, 1.7, 2.0)
	# 4. The ground: an uneven dust-laden shockwave, a scorch splash and a heat
	# glow that cools patch by patch (render/blast_ground.gdshader) — no circle.
	_add_ground(world, gx, gy, 2.6, 1.7, false)
	# 5. Hot sparks.
	var sp := ParticleProcessMaterial.new()
	sp.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	sp.emission_sphere_radius = 0.25
	sp.direction = Vector3(0, 1, 0)
	sp.spread = 75.0
	sp.initial_velocity_min = 2.0
	sp.initial_velocity_max = 6.5
	sp.gravity = Vector3(0, -7.0, 0)
	sp.scale_min = 0.3
	sp.scale_max = 0.9
	sp.color_ramp = _ramp([Color(1, 0.95, 0.65, 1), Color(1, 0.5, 0.08, 0.95),
			Color(0.5, 0.06, 0.02, 0.0)], [0.0, 0.4, 1.0])
	var spp := _particles(36, 0.8, true, sp, 0.14, false, true)
	spp.position = Vector3(0, 0.5, 0)
	spp.emitting = true
	# 6. Dirt and grass debris, thrown up and falling back.
	var db := ParticleProcessMaterial.new()
	db.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	db.emission_sphere_radius = 0.35
	db.direction = Vector3(0, 1, 0)
	db.spread = 55.0
	db.initial_velocity_min = 2.5
	db.initial_velocity_max = 5.8
	db.gravity = Vector3(0, -15.0, 0)
	db.scale_min = 0.5
	db.scale_max = 1.3
	db.color_ramp = _ramp([EARTH.lightened(0.25), EARTH, GRASS_FLECK, EARTH.darkened(0.4)],
			[0.0, 0.4, 0.7, 1.0])
	var dbp := _particles(26, 0.95, true, db, 0.13, true, false)
	dbp.position = Vector3(0, 0.2, 0)
	dbp.emitting = true
	# 7. The dust: a few big billowing puffs (fire_smoke.gdshader: every puff's
	# shape is noise, no shared round stamp), rolling out and rising slowly.
	var dup := billow_dust(self, 7, 1.1, Color(0.66, 0.56, 0.42, 0.5), 0.55, 1.5, 0.5, 0.45)
	dup.position = Vector3(0, 0.25, 0)
	total = 1.1


func _impact_stylised(world: PopWorld, gx: int, gy: int) -> void:
	# The crisp white star, popping with a little overshoot.
	var st := _material("blast_star", false)
	var sd := _item(_billboard(st, 1.0), st, 0.3, 1.2, 4.6, 0.9, 1.0, 0.5)
	sd["pop"] = true
	# The flame blob: banded, bold rim.
	var fm := _material("blast_fire", true)
	fm.set_shader_parameter("toon", 1.0)
	fm.set_shader_parameter("seed", 4.0)
	fm.set_shader_parameter("rise", 1.2)
	_item(_billboard(fm, 1.0), fm, 0.52, 1.6, 3.5, 0.7, 1.4, 2.0)
	# The ring, crisp and thick.
	_add_ring(world, gx, gy, 3.2, true, 0.5)
	# Puffy cel-shaded smoke balls flung out and rising.
	for i in range(7):
		var pm := _material("blast_puff", false)
		pm.set_shader_parameter("toon", 1.0)
		pm.set_shader_parameter("seed", float(i) * 1.3)
		var a := TAU * (float(i) + _rng.randf() * 0.6) / 7.0
		var spd := 1.8 + _rng.randf() * 1.4
		var it := _item(_billboard(pm, 1.0), pm, 0.85, 0.7, 1.35, 0.5, 1.1, 0.6)
		it["vel"] = Vector3(cos(a) * spd, 0.9 + _rng.randf() * 0.8, sin(a) * spd)
		it["drag"] = 2.2
	# Chunky rock bits on a parabola.
	for i in range(6):
		var rm := _material("blast_puff", false)
		rm.set_shader_parameter("toon", 1.0)
		rm.set_shader_parameter("seed", 9.0 + float(i))
		rm.set_shader_parameter("c_light", EARTH.lightened(0.3))
		rm.set_shader_parameter("c_dark", EARTH.darkened(0.25))
		var a2 := TAU * float(i) / 6.0 + _rng.randf()
		var it2 := _item(_billboard(rm, 1.0), rm, 0.7, 0.28, 0.2, 0.4, 0.4, 1.0)
		it2["vel"] = Vector3(cos(a2) * (1.2 + _rng.randf()), 4.2 + _rng.randf() * 2.0,
				sin(a2) * (1.2 + _rng.randf()))
		it2["grav"] = 14.0
	total = 0.9


# The ground ring: a disc mesh, every vertex seated on the ground. See the header
# of blast_ring.gdshader.
func _add_ring(world: PopWorld, gx: int, gy: int, radius: float, toon: bool,
		life: float) -> void:
	_add_ring_f(world, float(gx), float(gy), radius, toon, life)


# The same ring seated on a FRACTIONAL grid point (Shockwave rings the caster
# where she stands, not on her cell's corner). The node must sit at
# `GlobeMesh.cell_pos_f(world, fx0, fy0)`: the mesh is built relative to it.
func _add_ring_f(world: PopWorld, fx0: float, fy0: float, radius: float, toon: bool,
		life: float) -> void:
	if not GlobeMesh.flat:
		return
	if warm_at != Vector3.INF:
		# prewarm: just the material, on a speck of quad
		var wm := _material("blast_ring", toon)
		var wq := MeshInstance3D.new()
		wq.mesh = _quad_mesh()
		wq.material_override = wm
		wq.scale = Vector3.ONE * 0.01
		add_child(wq)
		var wd := _item(wq, wm, life, 1.0, 1.0, 0.0, 0.0, 1.0)
		wd["ring"] = true
		return
	var mesh := _ring_mesh(world, fx0, fy0, radius)
	var mat := _material("blast_ring", toon)
	mat.set_shader_parameter("radius", radius)
	mat.set_shader_parameter("toon", 1.0 if toon else 0.0)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	add_child(mi)
	var d := _item(mi, mat, life, 1.0, 1.0, 0.0, 0.0, 1.0)
	d["ring"] = true


# The ground-seated disc both rings use: 15 rings x 40 spokes out to 1.1 radius,
# every vertex on the ground (and dropped by the world's curvature), relative to
# the node at (fx0, fy0).
func _ring_mesh(world: PopWorld, fx0: float, fy0: float, radius: float) -> ArrayMesh:
	var nr := 14
	var ns := 40
	var centre: Vector3 = GlobeMesh.cell_pos_f(world, fx0, fy0) if fx0 != floorf(fx0) or fy0 != floorf(fy0) \
		else GlobeMesh.cell_pos(world, int(fx0), int(fy0))
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for ri in range(nr + 1):
		var rad := radius * 1.1 * float(ri) / float(nr)
		for si in range(ns):
			var ang := TAU * float(si) / float(ns)
			var fx := fx0 + cos(ang) * rad
			var fy := fy0 + sin(ang) * rad
			var h := GlobeMesh.alt_bilinear(world, fx, fy) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu() + 0.11
			verts.append(GlobeMesh.flat_pos(fx, fy, h) - centre)
	for ri in range(nr):
		for si in range(ns):
			var a := ri * ns + si
			var b := ri * ns + (si + 1) % ns
			var c2 := (ri + 1) * ns + si
			var d := (ri + 1) * ns + (si + 1) % ns
			idx.append_array(PackedInt32Array([a, b, c2, b, d, c2]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return mesh


# OURS (Settings.refract_ring; render/refract_ring.gdshader): the shock ring's
# screen refraction, riding the same ground disc and the same ease as the visible
# ring. No-op while the key is off (Faithful and the default Ascension look).
# `strength` scales the peak offset (a bigger blast bends more).
static var refract_on := false
const REFRACT_BASE := 0.04            # peak screen offset (uv) at the reference depth, strength 1
const REFRACT_PRIORITY := -90        # first among the transparents (fire_haze convention)

func _add_refract(world: PopWorld, fx0: float, fy0: float, radius: float, life: float,
		strength := 1.0) -> void:
	if not refract_on or not GlobeMesh.flat:
		return
	# the kit's one-screen-reader budget (warm builds are a sub-pixel speck: exempt)
	if warm_at == Vector3.INF and not VfxKit.try_reader(life):
		return
	var mat := _material("refract_ring", false)
	mat.render_priority = REFRACT_PRIORITY
	mat.set_shader_parameter("radius", radius)
	mat.set_shader_parameter("strength", REFRACT_BASE * strength)
	var mi := MeshInstance3D.new()
	if warm_at != Vector3.INF:
		mi.mesh = _quad_mesh()                   # prewarm: the pipeline on a speck of quad
		mi.scale = Vector3.ONE * 0.01
	else:
		mi.mesh = _ring_mesh(world, fx0, fy0, radius)
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	add_child(mi)
	var d := _item(mi, mat, life, 1.0, 1.0, 0.0, 0.0, 1.0)
	d["ring"] = true


# Noise-shaped billowing smoke/dust for the Ascension looks (FireKit.billow).
# FireKit preloads this script, so it is loaded at call time, not preloaded.
static func billow_dust(parent: Node3D, amount: int, life: float, col: Color, rise: float,
		size: float, warm: float, explosiveness: float) -> GPUParticles3D:
	var kit = load("res://render/vfx/FireKit.gd")
	var pm: ParticleProcessMaterial = kit.smoke_pm(Vector3(0.5, 0.05, 0.5), rise, 70.0, col,
			Vector3(0.2, 0.0, -0.1))
	var sim = load("res://render/vfx/SimSmoke.gd")
	var p: GPUParticles3D = sim.dust(parent, amount, life, pm, size * 2.2) if sim.on \
		else kit.billow(parent, amount, life, pm, size, warm)
	p.one_shot = true
	p.explosiveness = explosiveness
	p.emitting = true
	return p


# The ground mark of an impact (Blast "particles", Lightning "strike"/"storm"):
# one seated mesh, 1.9x the shock's radius so the shader's warped field never
# reaches the mesh rim, drawn by blast_ground.gdshader. Returns the item (its
# material takes per-look colours). See `_add_ring` for the toon ring.
func _add_ground(world: PopWorld, gx: int, gy: int, radius: float, life: float,
		lit: bool) -> Dictionary:
	var seed_v := float((gx * 131 + gy * 7) % 97) * 0.37 + (13.0 if lit else 0.0)
	var mat := _material("blast_ground", false)
	mat.set_shader_parameter("radius", radius)
	mat.set_shader_parameter("life", life)
	mat.set_shader_parameter("seed", seed_v)
	mat.set_shader_parameter("mode", 1.0 if lit else 0.0)
	if lit:
		mat.set_shader_parameter("shock_t", 0.5)
		mat.set_shader_parameter("scorch_r", 0.26)
		mat.set_shader_parameter("dust_amt", 0.9)
	if not GlobeMesh.flat:
		return {}
	if warm_at != Vector3.INF:
		var wq := MeshInstance3D.new()
		wq.mesh = _quad_mesh()
		wq.material_override = mat
		wq.scale = Vector3.ONE * 0.01
		add_child(wq)
		var wd := _item(wq, mat, life, 1.0, 1.0, 0.0, 0.0, 1.0)
		wd["ring"] = true
		return wd
	var nr := 18
	var ns := 48
	var span := radius * 1.9
	var centre: Vector3 = GlobeMesh.cell_pos(world, gx, gy)
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for ri in range(nr + 1):
		var rad := span * float(ri) / float(nr)
		for si in range(ns):
			var ang := TAU * float(si) / float(ns)
			var fx := float(gx) + cos(ang) * rad
			var fy := float(gy) + sin(ang) * rad
			var h := GlobeMesh.alt_bilinear(world, fx, fy) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu() + 0.11
			verts.append(GlobeMesh.flat_pos(fx, fy, h) - centre)
	for ri in range(nr):
		for si in range(ns):
			var a := ri * ns + si
			var b := ri * ns + (si + 1) % ns
			var c2 := (ri + 1) * ns + si
			var d := (ri + 1) * ns + (si + 1) % ns
			idx.append_array(PackedInt32Array([a, b, c2, b, d, c2]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	add_child(mi)
	var it := _item(mi, mat, life, 1.0, 1.0, 0.0, 0.0, 1.0)
	it["ring"] = true
	return it


func _apply_items() -> void:
	for it in _items:
		var node: Node3D = it["node"]
		var t := clampf(age / float(it["life"]), 0.0, 1.0)
		var mat: ShaderMaterial = it["mat"]
		if bool(it.get("ring", false)):
			mat.set_shader_parameter("prog", t)
			node.visible = age < float(it["life"])
			continue
		node.visible = age < float(it["life"])
		var e := 1.0 - pow(1.0 - t, float(it["ep"]))
		var s: float = lerpf(float(it["s0"]), float(it["s1"]), e)
		if bool(it.get("pop", false)):
			s *= 1.0 + 0.25 * sin(minf(t * 3.0, 1.0) * PI)
		# Toon smoke shrinks away at the end instead of fading.
		if it.has("drag") and t > 0.7:
			s *= 1.0 - (t - 0.7) / 0.3 * 0.7
		if it.has("grav") and t > 0.8:
			s *= 1.0 - (t - 0.8) / 0.2
		node.scale = Vector3.ONE * s
		var vel: Vector3 = it["vel"]
		var drag := float(it.get("drag", 0.0))
		var p: Vector3
		if drag > 0.0:
			# x(t) = v (1 - e^{-drag t}) / drag
			var k := (1.0 - exp(-drag * age)) / drag
			p = vel * k
		else:
			var g := float(it.get("grav", 0.0))
			p = vel * age + Vector3(0, -0.5 * g * age * age, 0)
		p.y += lerpf(float(it["l0"]), float(it["l1"]), e)
		node.position = p
		mat.set_shader_parameter("age", t)
		mat.set_shader_parameter("time_s", age)


# Game-clock step; returns false once the node has freed itself.
func advance(dt: float) -> bool:
	if not is_instance_valid(self):
		return false
	age += dt
	if is_shot:
		if _core_mat != null:
			_core_mat.set_shader_parameter("time_s", age)
		if _halo_mat != null:
			_halo_mat.set_shader_parameter("time_s", age * 0.7)
		if finished and age >= _finish_at:
			queue_free()
			return false
		return true
	_apply_items()
	if age >= total:
		queue_free()
		return false
	return true
