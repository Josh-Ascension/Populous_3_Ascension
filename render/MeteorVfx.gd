extends "res://render/BlastVfx.gd"
#
# THE METEOR'S LOOK (OURS; the Ascension custom spell, sim/MeteorStrike.gd).
#
# RENDER ONLY. The sim decides when the meteor lands, what the crater is, who
# dies and what burns; this draws over those beats and reads nothing but the
# grid's altitudes. One node per cast (Main._meteor_vfx), stepped by Main with
# advance(dt) on the game clock, told `impact()` on the sim's impact turn.
#
#   FALL    (fall_s, the sim's FALL_TURNS): the world's light turns — a dark,
#           blood-red dusk graded over the frame (arma_atmos.gdshader, the
#           Armageddon omen's two screen passes, retuned) — while a white-hot
#           rock streaks in at an angle from high above, trailing fire,
#           embers and smoke.
#   IMPACT  a white flash over the screen, a fireball that swells and rises
#           into a mushroom of smoke, a ground shock ring and dust wall
#           rolling out to the blast radius, sparks and a spray of earth.
#           Fires (flame things) and the molten crater are the SIM's, drawn by
#           Main and the terrain.
#   AFTER   the crater smokes and spits embers while it is molten; the sky
#           recovers over a few seconds.
#
# Like BlastVfx everything is unlit and nothing casts a shadow; pieces are
# built once and animated by uniforms. The meteor and the fireball draw AFTER
# the sky grade (render_priority above its 120/121) so the grade never dims
# the light source of the scene. Positions are seated once (GlobeMesh.cell_pos,
# curvature included) — fine for a fixed or slowly moving camera; the effect
# does not re-seat on a camera move (BlastVfx's own rule).

const FireKit = preload("res://render/vfx/FireKit.gd")
const LavaFlowField = preload("res://render/vfx/LavaFlowField.gd")
const MeteorStrike = preload("res://sim/MeteorStrike.gd")
const SummonFx = preload("res://render/SummonFx.gd")
const SpellTrail = preload("res://render/vfx/SpellTrail.gd")
const CloudVolume = preload("res://render/CloudVolume.gd")

# OUR look constants (wu: 1 wu = 1 cell).
const START_FAR := 20.0         # the meteor starts this far beyond the target...
const START_ACROSS := 15.0      # ...this far to the left of the view...
const START_HIGH := 9.5        # ...and this high: down out of the top of the
								# frame, its trail across the sky behind it
const FALL_EASE := 1.3          # progress^ease: it accelerates in
const SKY_MAX := 1.0            # the grade's strength at impact
const SKY_HOLD_S := 2.5         # after impact, the sky holds this long...
const SKY_RECOVER_S := 5.0      # ...then recovers over this
const FLASH_S := 0.35           # the screen flash
const SMOKE_S := 12.0           # the crater smokes this long (the sim's burn, 12 s)
const PRI := 125                # draw after the sky grade (120/121)
const TURN_S := 1.0 / 12.0      # the game turn the lava field steps on
const LAVA_BOX := 8             # cells either side of the crater the field covers
const LAVA_TAIL_S := 200.0      # the cooled skin may outlive the smoke this long

# TRAILS (Settings.spell_trails, OURS): one thick plume of fire and smoke along
# the rock's whole path (render/vfx/meteor_plume.gdshader), which hangs in the
# air after the strike, and burning pieces thrown in arcs from the strike.
const PLUME_LIFE_S := 2.4      # it outlives the strike by this
const SHARD_N := 14
const SHARD_LEN := 3.4
const SHARD_G := 15.0          # wu/s^2 (the earth debris falls at 16)
const SHARD_S := 1.6           # a piece has burnt out by then

var mode := "meteor"            # "meteor" (the cast's node) | "impact"
var _world: PopWorld = null
var _gx := 0
var _gy := 0
var _cam: Camera3D = null
var _fall_s := 2.5
var _start := Vector3.ZERO
var _target := Vector3.ZERO
var _head: Node3D = null
var _head_mats: Array = []
var _streak_mat: ShaderMaterial = null
var _old_streak: MeshInstance3D = null
var _rock_halo: ShaderMaterial = null
var _trail_parts: Array = []    # [embers, smoke puffs]
var _sky_mul: ShaderMaterial = null
var _sky_mix: ShaderMaterial = null
var _sky_quads: Array = []
var _flash_layer: CanvasLayer = null
var _flash_rect: ColorRect = null
var _impact_at := -1.0
var _fall_light := -1           # VfxLights id of the burning head
var _impact_node: Node3D = null
var _smoke: Array = []          # impact-node emitters that stop on a timer: [node, stop_at]
var _terrain_mat: Material = null
var _lava = null                # LavaFlowField over the crater
var _lava_root: Node3D = null
var _turn_acc := 0.0
var _warm := false              # prewarm: everything built far down the view, no flash
var _steps: Array = []          # impact node: build steps still to run (one per frame)
var _started := false           # impact node: the impact has happened
var _on_start: Array = []       # impact node: emitters switched on at the impact


static func make(world: PopWorld, gx: int, gy: int, cam: Camera3D, fall_s: float,
		terrain_mat: Material = null) -> Node3D:
	var n: Node3D = new()
	n.set("_terrain_mat", terrain_mat)
	n.call("_build_meteor", world, gx, gy, cam, fall_s)
	return n


# FIRST-USE COST (BlastVfx.prewarm's reason): every new pipeline compiles on its
# first draw, and until then Godot skips the object — measured here as a meteor
# and sky that did not appear for the first second of the fall. Main calls this
# once per Ascension-rules level: the whole fall and impact are built at `at`,
# far down the view axis where they are sub-pixel, drawn for a few frames, freed.
static func prewarm_meteor(parent: Node, world: PopWorld, at: Vector3, cam: Camera3D,
		terrain_mat: Material) -> void:
	var n: Node3D = new()
	n.set("_warm", true)
	n.set("warm_at", at)
	n.set("_terrain_mat", terrain_mat)
	n.call("_build_meteor", world, 0, 0, cam, 1.0)
	# The rock's two glow quads are drawn WITHOUT the depth test (_glow_material),
	# so no ground can hide them: left at their built intensity they stood as a
	# white-hot orb in an orange halo at the warm point (the prewarm's whole
	# life, and every drawn frame of a slow level start) - "the orange orb".
	# Intensity 0 still draws them (the pipeline compiles) and adds nothing.
	for m in n.get("_head_mats"):
		(m as ShaderMaterial).set_shader_parameter("intensity", 0.0)
	parent.add_child(n)
	# The thrown pieces' pipeline: a trail draws nothing until it has moved.
	var wm := SpellTrail.material(Color.BLACK, Color.BLACK, 0.0, 1.0, PRI + 1)
	var wt := SpellTrail.make(n, wm, 0.05, 1.0, at)
	if wt != null and n.is_inside_tree():
		n.create_tween().tween_property(wt, "position", at + Vector3(1, 0, 0), 0.5)
	# The plume's: a short one behind the warm point's ground, its fire out.
	n.call("_make_plume", at, at + Vector3(1, 0, 0))
	var pm = n.get("_plume_mat")
	if pm != null:
		(pm as ShaderMaterial).set_shader_parameter("flown", 1.0)
		(pm as ShaderMaterial).set_shader_parameter("heat", 0.0)
	n.call("impact")
	hush_particles(n)
	if n.get("_impact_node") != null:
		hush_particles(n.get("_impact_node"))
	for q in n.get("_sky_quads"):
		(q as Node3D).visible = true
	if not parent.is_inside_tree():
		return
	var tm := parent.get_tree().create_timer(0.7)
	tm.timeout.connect(func():
		if is_instance_valid(n):
			var imp = n.get("_impact_node")
			if imp != null and is_instance_valid(imp):
				(imp as Node).queue_free()
			n.queue_free())


# --- the fall -----------------------------------------------------------------

func _build_meteor(world: PopWorld, gx: int, gy: int, cam: Camera3D, fall_s: float) -> void:
	mode = "meteor"
	_world = world
	_gx = gx
	_gy = gy
	_cam = cam
	_fall_s = maxf(fall_s, 0.1)
	_rng.seed = gx * 131 + gy * 7 + 77
	total = 1e9
	_target = GlobeMesh.cell_pos(world, gx, gy) if not _warm else warm_at
	# In from the upper left of the view, slightly from behind the camera's
	# shoulder, so the streak crosses the frame diagonally toward the target.
	var across := Vector3(-1, 0, 0)
	var back := Vector3(0, 0, 1)
	if cam != null and cam.is_inside_tree():
		across = cam.global_transform.basis.x
		across.y = 0.0
		back = cam.global_transform.basis.z
		back.y = 0.0
	if across.length() < 0.01:
		across = Vector3(-1, 0, 0)
	if back.length() < 0.01:
		back = Vector3(0, 0, 1)
	_start = _target - back.normalized() * START_FAR + across.normalized() * START_ACROSS \
			+ Vector3(0, START_HIGH, 0)
	_head = Node3D.new()
	add_child(_head)
	# The rock's light: a white-hot core in a big orange halo, and a long streak
	# trailing back up the path.
	var halo := _glow_material()
	halo.set_shader_parameter("intensity", 0.4)
	halo.set_shader_parameter("c_hot", Color(1.0, 0.62, 0.25))
	halo.set_shader_parameter("c_mid", Color(1.0, 0.35, 0.08))
	halo.set_shader_parameter("seed", 3.0)
	halo.set_shader_parameter("rise", 0.0)
	halo.render_priority = PRI
	_rock_halo = halo
	_head_mats.append(halo)
	_billboard_on(_head, halo, 5.5)
	var core := _glow_material()
	core.set_shader_parameter("intensity", 2.4)
	core.set_shader_parameter("c_hot", Color(1.0, 0.98, 0.9))
	core.set_shader_parameter("c_mid", Color(1.0, 0.75, 0.35))
	core.set_shader_parameter("seed", 1.0)
	core.set_shader_parameter("rise", 0.0)
	core.render_priority = PRI + 1
	_head_mats.append(core)
	_billboard_on(_head, core, 2.4)
	_streak_mat = FireKit.material("fire_streak")
	_streak_mat.set_shader_parameter("axis", (_start - _target).normalized())
	_streak_mat.set_shader_parameter("len", 16.0)
	_streak_mat.set_shader_parameter("width", 1.3)
	_streak_mat.set_shader_parameter("intensity", 0.9)
	_streak_mat.render_priority = PRI
	_old_streak = _billboard_on(_head, _streak_mat, 1.0)
	# The trail: embers shed along the path and smoke that hangs in the air
	# behind it (world-space particles, so moving the head draws the trail).
	var emb := FireKit.particles(_head, 260, 1.1,
			FireKit.ember_pm(0.6, 0.5, 2.5, 180.0, 1.5), 0.32, "dot", true, 2.0)
	_wide(emb)
	var smk := FireKit.billow(_head, 90, 3.6,
			FireKit.smoke_pm(Vector3(0.5, 0.5, 0.5), 0.4, 60.0,
				Color(0.42, 0.34, 0.30, 0.8), Vector3(0.15, 0.3, 0)), 3.2, 1.6)
	_wide(smk)
	_trail_parts = [emb, smk]
	# The sky: the omen's two passes, ours from the first frame at amount 0.
	if cam != null and cam.is_inside_tree():
		_sky_mul = ShaderMaterial.new()
		_sky_mul.shader = SummonFx.shader("arma_atmos")
		_sky_mul.render_priority = 120
		_sky_mix = ShaderMaterial.new()
		_sky_mix.shader = SummonFx.shader("arma_atmos", "blend_mul", "blend_mix")
		_sky_mix.set_shader_parameter("pass_id", 1.0)
		_sky_mix.render_priority = 121
		for m in [_sky_mul, _sky_mix]:
			m.set_shader_parameter("amount", 0.0)
			m.set_shader_parameter("c_sky_top", Color(0.10, 0.025, 0.035))
			m.set_shader_parameter("c_sky_low", Color(0.85, 0.28, 0.10))
			m.set_shader_parameter("c_ground", Color(0.50, 0.37, 0.34))
			m.set_shader_parameter("c_haze", Color(0.22, 0.05, 0.03))
			m.set_shader_parameter("c_flash", Color(1.0, 0.72, 0.40))
			m.set_shader_parameter("haze_near", 10.0)
			m.set_shader_parameter("haze_far", 60.0)
			var q := _screen_quad(m)
			cam.add_child(q)
			q.position = Vector3(0, 0, -1)
			_sky_quads.append(q)
	_place_head(0.0)
	if _warm:
		_head.position = warm_at
	# The impact's pieces are PREPARED now and built a step per drawn frame
	# during the fall (advance), seated on the crater the sim is about to dig
	# (_pred_alt) — so the impact turn itself only switches them on. Building
	# them all on that turn measured a ~100 ms hitch at the worst moment.
	_impact_node = new()
	_impact_node.set("_terrain_mat", _terrain_mat)
	if _warm:
		_impact_node.set("warm_at", warm_at)
	_impact_node.call("_prepare", world, gx, gy)


func _billboard_on(parent: Node3D, mat: ShaderMaterial, size: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = _quad_mesh()
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.scale = Vector3.ONE * size
	mi.extra_cull_margin = 60.0
	parent.add_child(mi)
	return mi


# blast_fire drawn WITHOUT the depth test: the rock's light is a glow on the
# air, and near the ground a depth-tested halo is sliced flat by the terrain.
static var _glow_shader: Shader = null


static func _glow_material() -> ShaderMaterial:
	if _glow_shader == null:
		_glow_shader = Shader.new()
		_glow_shader.code = FileAccess.get_file_as_string(SHADER_DIR + "blast_fire.gdshader") \
				.replace("depth_draw_never,", "depth_draw_never, depth_test_disabled,")
	var m := ShaderMaterial.new()
	m.shader = _glow_shader
	return m


static func _screen_quad(mat: ShaderMaterial) -> MeshInstance3D:
	var q := QuadMesh.new()
	q.size = Vector2(2, 2)
	var mi := MeshInstance3D.new()
	mi.mesh = q
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3(-1e5, -1e5, -1e5), Vector3(2e5, 2e5, 2e5))
	mi.ignore_occlusion_culling = true
	return mi


# A particle system that travels (the trail) or spreads wide (the impact)
# must not be culled by the default box round its node.
static func _wide(p: GPUParticles3D, r := 60.0) -> void:
	p.visibility_aabb = AABB(Vector3(-r, -r, -r), Vector3(2 * r, 2 * r, 2 * r))


func _place_head(p: float) -> void:
	var e := pow(clampf(p, 0.0, 1.0), FALL_EASE)
	_head.position = _start.lerp(_target, e)
	# Grows a little as it nears (it is coming at the viewer too).
	_head.scale = Vector3.ONE * lerpf(0.75, 1.15, e)


# The sim's impact turn: hide the rock, flash the screen, start the impact.
func impact() -> void:
	if _impact_at >= 0.0:
		return
	_impact_at = age
	if _head != null and not _warm:
		_head.visible = false
		for p in _trail_parts:
			(p as GPUParticles3D).emitting = false
	if _impact_node != null:
		if not _impact_node.is_inside_tree() and is_inside_tree():
			get_parent().add_child(_impact_node)
		_impact_node.call("start")
	if not _warm and GradeDirector.peak_on():
		_hold = GradeDirector.HOLD_FRAMES          # the peak frame is held (visual only)
		print("SPELL_HOLD meteor frames=%d" % _hold)
	if not _warm:
		# OURS: the head's light goes out and the strike lights the whole
		# region, then a long ember glow over the crater, and the camera takes
		# the hit.
		VfxLights.kill(_fall_light)
		_fall_light = -1
		VfxLights.add(float(_gx), float(_gy), Color(1.0, 0.8, 0.5), 13.0, 3.5,
			0.02, 0.2, 1.6, 2.5, 0.2)
		VfxLights.add(float(_gx), float(_gy), Color(1.0, 0.4, 0.1), 6.0, 1.5,
			0.3, 1.0, SMOKE_S, 1.2, 0.45)
		CameraImpulse.kick_at(0.95, float(_gx), float(_gy))
		# OURS (ground_scars): the crater's soot out to the rim and past it, ejecta
		# streaking radially, and a hot bed that cools over ~10 s (the molten
		# floor itself is the sim's burn bytes, drawn by the lava field).
		GroundScar.mark(float(_gx), float(_gy), 8.5, 0.75, 0.0)
		GroundScar.mark(float(_gx), float(_gy), 5.0, 0.4, 1.0)
		GroundScar.streaks(float(_gx), float(_gy), 12.0, 0.55)
	if is_inside_tree() and not _warm and not GradeDirector.uses_exposure():
		_flash_layer = CanvasLayer.new()
		_flash_layer.layer = 1
		add_child(_flash_layer)
		_flash_rect = ColorRect.new()
		_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_flash_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
		_flash_rect.color = Color(1.0, 0.93, 0.8, 0.0)
		_flash_layer.add_child(_flash_rect)


var _hold := 0                  # drawn frames of the peak hold left (Settings.spell_peak)


# The darken-then-light beat's DARK half: over the last stretch of the fall the
# whole frame sinks (exposure and a little colour), so the impact's flash lands
# against a dimmer world. It ends the frame the rock does; the flash lifts it.
const DIM_FROM := 0.5          # fraction of the fall where the dimming starts
const DIM_BRIGHT := -0.45
const DIM_SAT := -0.2
const DIM_CONTRAST := 0.08


static func dim_amount(fall_progress: float) -> float:
	var t := clampf((fall_progress - DIM_FROM) / (1.0 - DIM_FROM), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


func _sky_amount() -> float:
	if _impact_at < 0.0:
		# Turns quickly, so most of the fall happens under the dark sky.
		var p := clampf(age / (_fall_s * 0.7), 0.0, 1.0)
		return SKY_MAX * p * p * (3.0 - 2.0 * p)
	var ia := age - _impact_at
	return SKY_MAX * (1.0 - smoothstep(SKY_HOLD_S, SKY_HOLD_S + SKY_RECOVER_S, ia))


func _set_sky(amount: float, flash: float) -> void:
	for m in [_sky_mul, _sky_mix]:
		if m != null:
			m.set_shader_parameter("amount", amount)
			m.set_shader_parameter("flash", flash)
			m.set_shader_parameter("time_s", age)


func _teardown() -> void:
	for q in _sky_quads:
		if is_instance_valid(q):
			(q as Node).queue_free()
	_sky_quads.clear()


# --- streaks ------------------------------------------------------------------

var _plume: MeshInstance3D = null
var _plume_mat: ShaderMaterial = null
var _shards: Array = []         # [Trail3D, velocity]
var _shard_mat: ShaderMaterial = null


# Where a thrown piece is `t` seconds after the strike.
static func shard_offset(vel: Vector3, t: float) -> Vector3:
	return vel * t + Vector3(0.0, -0.5 * SHARD_G * t * t, 0.0)


# The trail along `from` -> `to`. None without the cloud noise it is made of:
# the older streak and puffs then stay.
func _make_plume(from: Vector3, to: Vector3) -> void:
	var noise := CloudVolume.textures()
	if noise.is_empty():
		return
	_plume_mat = ShaderMaterial.new()
	_plume_mat.shader = load("res://render/vfx/meteor_plume.gdshader")
	_plume_mat.render_priority = PRI
	_plume_mat.set_shader_parameter("noise_tex", noise[1])
	_plume_mat.set_shader_parameter("p_start", from)
	_plume_mat.set_shader_parameter("dir", (to - from).normalized())
	_plume_mat.set_shader_parameter("span", from.distance_to(to))
	_plume_mat.set_shader_parameter("fall_s", _fall_s)
	_plume_mat.set_shader_parameter("ease", FALL_EASE)
	_plume_mat.set_shader_parameter("life", PLUME_LIFE_S)
	_plume = MeshInstance3D.new()
	_plume.mesh = BoxMesh.new()
	_plume.material_override = _plume_mat
	_plume.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_plume.top_level = true                # the shader works in world space
	_plume.custom_aabb = AABB(from, Vector3.ZERO).expand(to).grow(8.0)
	_plume.ignore_occlusion_culling = true
	add_child(_plume)


# The older streak and smoke puffs, drawn only without the plume.
func _show_old_trail(on: bool) -> void:
	if _old_streak != null:
		_old_streak.visible = on
	if _rock_halo != null:
		# Its flames are blown nowhere: beside the plume, a brown smudge.
		_rock_halo.set_shader_parameter("intensity", 0.4 if on else 0.05)
	if _trail_parts.size() > 1:
		(_trail_parts[1] as Node3D).visible = on


func _make_shards() -> void:
	_shard_mat = SpellTrail.material(Color(1.0, 0.55, 0.16), Color(0.6, 0.07, 0.01), 1.5, 1.2, PRI + 1)
	var r := RandomNumberGenerator.new()   # its own: nothing else's draws move
	r.seed = _gx * 977 + _gy * 31 + 3
	for i in SHARD_N:
		var a := TAU * (float(i) + r.randf_range(-0.3, 0.3)) / float(SHARD_N)
		var out := r.randf_range(8.0, 15.0)
		var vel := Vector3(cos(a) * out, r.randf_range(7.0, 15.0), sin(a) * out)
		var t := SpellTrail.make(self, _shard_mat, r.randf_range(0.05, 0.13),
				SHARD_LEN * r.randf_range(0.5, 1.0),
				_target + Vector3(0, 0.3, 0))
		if t != null:
			t.width_curve = SpellTrail.ember_curve()
			_shards.append([t, vel])


# Each drawn frame: the plume follows the rock down and hangs there after the
# strike, and the thrown pieces fly and burn out. Follows the setting live.
func _advance_trails() -> void:
	if _warm:
		return
	if not SpellTrail.enabled:
		_drop_trails()
		return
	if _plume == null and _impact_at < 0.0:
		_make_plume(_start, _target)
	if _plume != null:
		_show_old_trail(false)
		var p := minf((age if _impact_at < 0.0 else _impact_at) / _fall_s, 0.985)
		_plume_mat.set_shader_parameter("flown", _start.distance_to(_target) * pow(p, FALL_EASE))
		_plume_mat.set_shader_parameter("now", age)
		_plume_mat.set_shader_parameter("after", maxf(age - _impact_at, 0.0) if _impact_at >= 0.0 else 0.0)
		_plume.visible = _impact_at < 0.0 or age - _impact_at < PLUME_LIFE_S
	if _impact_at < 0.0:
		return
	var ia := age - _impact_at
	if _shard_mat == null and ia < 0.5:
		_make_shards()
	if ia >= SHARD_S:
		for s in _shards:
			(s[0] as Node).queue_free()
		_shards.clear()
		return
	for s in _shards:
		var t: Trail3D = s[0]
		var at: Vector3 = _target + Vector3(0, 0.3, 0) + shard_offset(s[1], ia)
		# A piece stays where it comes down; its light fades with the others.
		if at.y > _target.y - 0.4:
			t.position = at
		t.color = Color(1, 1, 1, 1.0 - smoothstep(SHARD_S * 0.45, SHARD_S, ia))


func _drop_trails() -> void:
	if _plume != null:
		_plume.queue_free()
		_plume = null
		_plume_mat = null
		_show_old_trail(true)
	for s in _shards:
		if is_instance_valid(s[0]):
			(s[0] as Node).queue_free()
	_shards.clear()
	_shard_mat = null


func _exit_tree() -> void:
	_teardown()


# --- the impact ---------------------------------------------------------------

# The altitude the sim's crater will leave at cell (x, y): MeteorStrike.profile
# on land, the sea untouched — without the +-12 of rubble, which is noise to a
# ground mark lifted 0.11 wu clear of the terrain.
func _pred_alt(x: int, y: int) -> int:
	var a0: int = _world.get_alt(x, y)
	if a0 <= 0:
		return a0
	var d := MeteorStrike.dist_units(PopWorld.wrap_delta(_gx, PopWorld.wrapc(x)),
		PopWorld.wrap_delta(_gy, PopWorld.wrapc(y)))
	if d >= MeteorStrike.RIM_OUTER:
		return a0
	return clampi(a0 + MeteorStrike.profile(d), MeteorStrike.FLOOR_MIN, PopWorld.MAX_ALT)


func _pred_bilinear(fx: float, fy: float) -> float:
	# The thing frame, like GlobeMesh.alt_bilinear: the field is read at +CELL_SHIFT.
	if GlobeMesh.flat:
		fx += GlobeMesh.CELL_SHIFT
		fy += GlobeMesh.CELL_SHIFT
	var x0 := int(floor(fx))
	var y0 := int(floor(fy))
	var tx := fx - float(x0)
	var ty := fy - float(y0)
	var a := lerpf(float(_pred_alt(x0, y0)), float(_pred_alt(x0 + 1, y0)), tx)
	var b := lerpf(float(_pred_alt(x0, y0 + 1)), float(_pred_alt(x0 + 1, y0 + 1)), tx)
	return lerpf(a, b, ty)


# A disc mesh seated on the predicted crater (BlastVfx._add_ground's grid).
func _seated_disc(span: float, nr: int, ns: int) -> ArrayMesh:
	var centre: Vector3 = position
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for ri in range(nr + 1):
		var rad := span * float(ri) / float(nr)
		for si in range(ns):
			var ang := TAU * float(si) / float(ns)
			var fx := float(_gx) + cos(ang) * rad
			var fy := float(_gy) + sin(ang) * rad
			var h := _pred_bilinear(fx, fy) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu() + 0.11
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


func _ground_item(mat: ShaderMaterial, span: float, nr: int, ns: int, life: float) -> void:
	var mi := MeshInstance3D.new()
	if warm_at != Vector3.INF:
		mi.mesh = _quad_mesh()
		mi.scale = Vector3.ONE * 0.01
	else:
		mi.mesh = _seated_disc(span, nr, ns)
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	add_child(mi)
	var it := _item(mi, mat, life, 1.0, 1.0, 0.0, 0.0, 1.0)
	it["ring"] = true


func _prepare(world: PopWorld, gx: int, gy: int) -> void:
	mode = "impact"
	variant = PARTICLES
	_world = world
	_gx = gx
	_gy = gy
	_rng.seed = gx * 131 + gy * 7 + 5
	visible = false
	if warm_at != Vector3.INF:
		position = warm_at
	else:
		position = GlobeMesh.flat_pos(float(gx), float(gy),
			_pred_bilinear(float(gx), float(gy)) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu())
	_steps = [_s_fire, _s_ground, _s_ring, _s_refract, _s_sparks, _s_debris, _s_dust, _s_column,
		_s_plume, _s_lava]
	total = SMOKE_S + 6.5


# One preparation step (Main's frame while the rock falls). False when done.
func build_step() -> bool:
	if _steps.is_empty():
		return false
	(_steps.pop_front() as Callable).call()
	return not _steps.is_empty()


func start() -> void:
	while build_step():
		pass
	_started = true
	age = 0.0
	visible = true
	for p in _on_start:
		if is_instance_valid(p):
			(p as GPUParticles3D).emitting = true
	for it in _items:
		total = maxf(total, float(it["life"]))
	_apply_items()


func _emitter(p: GPUParticles3D, at: Vector3) -> void:
	p.position = at
	_wide(p)
	p.emitting = false
	_on_start.append(p)


# 1-3. The flash (white-hot, huge, a third of a second), the fireball swelling
# and rising, and its second slower head climbing into the mushroom.
func _s_fire() -> void:
	var fm := _material("blast_fire", false)
	fm.set_shader_parameter("intensity", 3.0)
	fm.set_shader_parameter("c_hot", Color(1, 1, 0.95))
	fm.set_shader_parameter("c_mid", Color(1.0, 0.9, 0.6))
	fm.set_shader_parameter("seed", 1.0)
	fm.render_priority = PRI + 2
	_item(_billboard(fm, 1.0), fm, 0.32, 6.0, 15.0, 1.0, 2.0, 1.0)
	var bm := _material("blast_fire", false)
	bm.set_shader_parameter("intensity", 1.5)
	bm.set_shader_parameter("c_hot", Color(1.0, 0.9, 0.55))
	bm.set_shader_parameter("seed", 2.0)
	bm.set_shader_parameter("rise", 1.2)
	bm.render_priority = PRI
	_item(_billboard(bm, 1.0), bm, 1.9, 4.0, 10.5, 1.5, 5.0, 2.0)
	var b2 := _material("blast_fire", false)
	b2.set_shader_parameter("intensity", 0.9)
	b2.set_shader_parameter("c_hot", Color(1.0, 0.7, 0.35))
	b2.set_shader_parameter("c_mid", Color(0.95, 0.35, 0.08))
	b2.set_shader_parameter("seed", 6.0)
	b2.set_shader_parameter("rise", 2.0)
	b2.render_priority = PRI
	_item(_billboard(b2, 1.0), b2, 3.0, 3.0, 8.0, 3.0, 10.0, 1.6)


# 4. The ground: scorch, heat glow and a dust shock out to the blast radius
# (blast_ground.gdshader, 1.9x its radius so the warped field never meets the rim).
func _s_ground() -> void:
	var r := 7.0
	var mat := _material("blast_ground", false)
	mat.set_shader_parameter("radius", r)
	mat.set_shader_parameter("life", 3.2)
	mat.set_shader_parameter("seed", float((_gx * 131 + _gy * 7) % 97) * 0.37)
	mat.set_shader_parameter("mode", 0.0)
	mat.set_shader_parameter("shock_t", 1.1)
	mat.set_shader_parameter("scorch_r", 0.5)
	_ground_item(mat, r * 1.9, 18, 48, 3.2)


# ...and the bright shock ring racing ahead of it (blast_ring.gdshader).
func _s_ring() -> void:
	var r := 8.0
	var mat := _material("blast_ring", false)
	mat.set_shader_parameter("radius", r)
	mat.set_shader_parameter("toon", 0.0)
	_ground_item(mat, r * 1.1, 14, 40, 1.1)


# ...and (Settings.refract_ring) the heat-haze ripple on the same front: it bends
# the screen as it passes (render/refract_ring.gdshader).
func _s_refract() -> void:
	if not refract_on:
		return
	var r := 8.0
	var mat := _material("refract_ring", false)
	mat.render_priority = REFRACT_PRIORITY
	mat.set_shader_parameter("radius", r)
	mat.set_shader_parameter("strength", REFRACT_BASE * 2.0)
	_ground_item(mat, r * 1.1, 14, 40, 1.2)


# 5. Sparks, high and wide.
func _s_sparks() -> void:
	var sp := FireKit.ember_pm(0.8, 6.0, 17.0, 70.0, 10.0)
	var spp := FireKit.particles(self, 200, 2.0, sp, 0.32, "dot", true, 2.2)
	spp.one_shot = true
	spp.explosiveness = 0.95
	_emitter(spp, Vector3(0, 0.6, 0))


# 6. Earth thrown up and raining back.
func _s_debris() -> void:
	var db := ParticleProcessMaterial.new()
	db.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	db.emission_sphere_radius = 1.6
	db.direction = Vector3(0, 1, 0)
	db.spread = 62.0
	db.initial_velocity_min = 5.0
	db.initial_velocity_max = 14.0
	db.gravity = Vector3(0, -16.0, 0)
	db.scale_min = 0.5
	db.scale_max = 1.6
	db.angle_min = -180.0
	db.angle_max = 180.0
	db.color_ramp = _ramp([EARTH.lightened(0.15), EARTH, EARTH.darkened(0.35),
			EARTH.darkened(0.6)], [0.0, 0.4, 0.8, 1.0])
	var dbp := _particles(110, 2.2, true, db, 0.34, true, false)
	_emitter(dbp, Vector3(0, 0.3, 0))


# 7. The dust wall: a ring of big puffs rolling outward and climbing.
func _s_dust() -> void:
	var dw := FireKit.smoke_pm(Vector3(0.1, 0.05, 0.1), 0.6, 10.0,
			Color(0.62, 0.52, 0.40, 0.65), Vector3(0, 0.15, 0))
	dw.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	dw.emission_ring_axis = Vector3(0, 1, 0)
	dw.emission_ring_radius = 3.0
	dw.emission_ring_inner_radius = 1.5
	dw.emission_ring_height = 0.2
	dw.radial_velocity_min = 3.5
	dw.radial_velocity_max = 6.0
	dw.damping_min = 1.2
	dw.damping_max = 2.2
	var dwp: GPUParticles3D = FireKit.billow(self, 34, 4.0, dw, 3.6, 0.7)
	dwp.one_shot = true
	dwp.explosiveness = 0.9
	_emitter(dwp, Vector3(0, 0.4, 0))


# 8. The mushroom stem: dark smoke boiling up for the first seconds, lit from below.
func _s_column() -> void:
	var col := FireKit.smoke_pm(Vector3(0.9, 0.3, 0.9), 3.6, 16.0,
			Color(0.20, 0.16, 0.15, 0.85), Vector3(0.12, 0.1, -0.05))
	var colp: GPUParticles3D = FireKit.billow(self, 46, 6.5, col, 4.4, 1.5)
	_emitter(colp, Vector3(0, 1.0, 0))
	_smoke.append([colp, 2.6])


# 9. The molten crater after: a thinner plume and embers spitting up, for as
# long as the sim keeps it molten.
func _s_plume() -> void:
	var pl := FireKit.smoke_pm(Vector3(1.6, 0.2, 1.6), 1.4, 20.0,
			Color(0.24, 0.19, 0.17, 0.6), Vector3(0.25, 0.15, -0.1))
	var plp: GPUParticles3D = FireKit.billow(self, 40, 5.0, pl, 2.6, 1.3)
	_emitter(plp, Vector3(0, 0.2, 0))
	_smoke.append([plp, SMOKE_S])
	var em := FireKit.particles(self, 90, 1.6, FireKit.ember_pm(1.8, 1.5, 4.5, 30.0, 2.0),
			0.22, "dot", true, 1.8)
	_emitter(em, Vector3(0, 0.1, 0))
	_smoke.append([em, SMOKE_S])


# 10. The molten floor: the Volcano's "flow" lava field over the sim's burn
# bytes (render/vfx/LavaFlowField.gd), so the crater glows, crusts and cools
# exactly as the sim's burn does. Its mesh is in world coordinates, hence the
# top-level root. Nothing burns yet, so it draws nothing until the impact.
func _s_lava() -> void:
	if warm_at != Vector3.INF:
		return
	_lava_root = Node3D.new()
	_lava_root.top_level = true
	add_child(_lava_root)
	_lava = LavaFlowField.new(_lava_root, _gx, _gy, LAVA_BOX)
	_lava.update_turn(_world)
	_lava.set_frame(1.0, _terrain_mat)


# The crater's lava in the Standard or High quality look (Main, each frame; live).
func lava_look(high: bool, rays: bool) -> void:
	if _lava != null:
		_lava.set_high(high, rays)
	if _impact_node != null and is_instance_valid(_impact_node):
		_impact_node.call("lava_look", high, rays)


# Game-clock step; false once the node has freed itself.
func advance(dt: float) -> bool:
	if not is_instance_valid(self):
		return false
	if mode == "impact":
		if not _started:
			build_step()
			return true
		for s in _smoke:
			if age + dt >= float(s[1]) and is_instance_valid(s[0]):
				(s[0] as GPUParticles3D).emitting = false
		if _lava != null:
			_turn_acc += dt
			while _turn_acc >= TURN_S:
				_turn_acc -= TURN_S
				_lava.update_turn(_world)
			_lava.set_frame(_turn_acc / TURN_S, _terrain_mat)
			# Hold the node while the cooled skin is still drawn.
			if bool(_lava.any_mem) and age >= total - dt and age < total + LAVA_TAIL_S:
				total = age + dt + 0.01
		return super.advance(dt)
	if _hold > 0 and _impact_at >= 0.0:
		# THE VISUAL HOLD: the impact frame stands for HOLD_FRAMES drawn frames
		# (the cast node's and the impact node's clocks do not advance), graded
		# desaturated and hard with the core pushed to white. The sim ticks on.
		_hold -= 1
		GradeDirector.request_hold(get_instance_id())
		return true
	age += dt
	_advance_trails()
	if _impact_at < 0.0:
		if GradeDirector.peak_on() and not _warm:
			var dq := dim_amount(age / _fall_s)
			if dq > 0.0:
				GradeDirector.request_grade(get_instance_id(), DIM_BRIGHT * dq, DIM_SAT * dq,
					DIM_CONTRAST * dq, 1.0)
		# The impact node is prepared a step a frame while the rock falls.
		if _impact_node != null and is_inside_tree():
			if not _impact_node.is_inside_tree():
				get_parent().add_child(_impact_node)
			else:
				_impact_node.call("build_step")
		var p := age / _fall_s
		# If the sim's impact turn is late by a frame or two, hover just above
		# the target rather than sinking through the ground.
		_place_head(minf(p, 0.985))
		if not _warm and is_inside_tree():
			# OURS: the burning head is a moving light over the ground it crosses.
			var hg := VfxLights.grid_of(_head.global_position)
			if _fall_light < 0:
				_fall_light = VfxLights.add(hg.x, hg.y, Color(1.0, 0.6, 0.25), 7.0,
					1.6, 0.15, 0.0, -1.0, 2.0, 0.3)
			else:
				VfxLights.move(_fall_light, hg.x, hg.y)
		for m in _head_mats:
			(m as ShaderMaterial).set_shader_parameter("time_s", age)
		_streak_mat.set_shader_parameter("time_s", age)
		_set_sky(_sky_amount(), 0.0)
		return true
	var ia := age - _impact_at
	var fl := exp(-ia * 4.0)
	_set_sky(_sky_amount(), fl)
	if _flash_rect == null and not _warm and ia < FLASH_S and GradeDirector.uses_exposure():
		# OURS: the impact's flash as an exposure spike, not a screen rectangle.
		var q := 1.0 - ia / FLASH_S
		GradeDirector.request_flash(get_instance_id(), q * q, 1.5)
	if _flash_rect != null:
		var a := 0.0
		if ia < FLASH_S:
			a = 0.65 * (1.0 - ia / FLASH_S) * (1.0 - ia / FLASH_S)
		_flash_rect.color.a = a
	var alive: bool = is_instance_valid(_impact_node) and bool(_impact_node.call("advance", dt))
	if not alive:
		_impact_node = null
	if ia > SKY_HOLD_S + SKY_RECOVER_S and _impact_node == null:
		queue_free()
		return false
	return true
