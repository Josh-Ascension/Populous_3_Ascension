extends Node3D
#
# THE HURRICANE's LOOK (OURS — an Ascension spell, sim/HurricaneSpell.gd; there
# is no original to be faithful to). One of these per live storm. Main hands it
# the storm once per drawn frame (`set_storm`), the ground heights round the
# eye now and then (`set_ground`), and thunder (`strike`); it animates itself.
#
# RENDER ONLY: it reads the sim's storm record and never writes it.
#
# THE CLOUD is one of several looks (Settings.hurricane_clouds). The Ascension
# default, "volume", is one ray-walked cloud with depth plus a rain curtain and a
# ground shadow (hurricane_storm / hurricane_curtain.gdshader, `_add_volume`;
# docs/ascension/hurricane.md). The deck and the wall below are the flat look
# ("deck", and spell_clouds = original):
#
#   the deck    - two annular cloud layers with spiral rain bands, a dense ring
#                 over the eyewall and a clear eye, turning counter-clockwise
#                 with differential rotation (render/hurricane_clouds.gdshader);
#   the wall    - the eyewall's cloud "stadium", an open cone round the eye;
#   rain        - GPU streaks falling from the deck, swept round by the wind,
#                 denser in the bands, none in the eye;
#   dust/debris - low spray and tumbling chips/leaves whipped round the eyewall
#                 (render/hurricane_particles.gdshader);
#   the gloom   - while the camera is under the storm the whole 3D view darkens
#                 and greys (Environment adjustments; the UI is untouched);
#   wind        - WIND_N Trail3D streaks circling the eye (Settings.spell_trails);
#   lightning   - a bolt from the deck to the ground and a flash of the whole
#                 scene on every sim thunder event.
#
# Cost: 3 GPU particle systems (rain 6000, dust 900, debris 500 at full
# strength, scaled down by amount_ratio as the storm spins up and dies), 3
# alpha meshes, a 21x21 height texture refreshed a few times a second, a few
# uniform writes a frame, no per-frame allocation outside a lightning bolt.
#
# Every number here is OURS, chosen by eye for the trailer and play.
#
# THE CALM MODE (`make_calm`, the Thunderstorm, sim/ThunderstormSpell.gd): the
# same cloud decks and rain over a smaller disc, with no eye, no eyewall cone,
# no dust or debris, the decks barely turning and the rain falling straight;
# darker cloud. Its bolts are the real Lightning (Main._storm_strike); `flash()`
# lifts the deck and the gloom for each one without drawing a second bolt.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PARTICLES := preload("res://render/hurricane_particles.gdshader")
const DRAW := preload("res://render/hurricane_draw.gdshader")
const CLOUDS := preload("res://render/hurricane_clouds.gdshader")
const STORM := preload("res://render/hurricane_storm.gdshader")
const CURTAIN := preload("res://render/hurricane_curtain.gdshader")
const NOISE_PNG := "res://ascension_data/vfx/hurricane_noise.png"
const SpellCloud = preload("res://render/SpellCloud.gd")
const CloudVolume = preload("res://render/CloudVolume.gd")
const GradeDirector = preload("res://render/GradeDirector.gd")
const SpellTrail = preload("res://render/vfx/SpellTrail.gd")
const AscShade = preload("res://render/AscShade.gd")

# WIND STREAKS (Settings.spell_trails): thin pale lines swept round the eye, so
# the storm's turning reads. Not in the calm mode.
const WIND_N := 30
const WIND_LEN := 3.8        # wu of path each streak shows
const WIND_SPEED := 8.0      # wu/s along the circle at full strength

const R_EYE := 1.25        # wu = cells: sim R_EYE / 512
const R_WALL := 3.0        # sim R_WALL / 512
const R_OUT := 9.0         # sim R_OUT / 512
const R_RAIN := 8.0        # sim RAIN_R / 512
const DECK_H := 4.4        # wu above sea level (altitude 1024 = 4 wu)
const DECK2_H := 5.0
# The VOLUME look (Settings.hurricane_clouds = volume): the cloud's floor and the
# eyewall's top. The floor stands above any land the game can make (4 wu).
const VOL_H0 := 4.3
const VOL_H1 := 6.7
const VOL_R := 10.0         # the drum: the trailing rim reaches past the wind's edge
# HOW SOLID THE CLOUD LOOKS, 0..1. LOW is for rays that run along or up into it:
# a thick dark roof across the top of the view, with nothing to follow behind it.
# CLOUD_OPACITY is for looking down through it at the people: the opacity of its
# crests, with hollows and the middle of the disc as little as a seventh of it.
const CLOUD_OPACITY := 0.50
const CLOUD_OPACITY_LOW := 0.97
const CURTAIN_OPACITY := 0.35
const VOL_RAIN_N := 0.75    # share of the rain and debris particles it draws: the curtain
const VOL_DEBRIS_N := 0.55  # carries the mass of the rain, and debris is an accent
const VOL_SHADOW := 0.35
const HMAP_N := 21         # height texture, cells across
const RAIN_N := 6000
const DUST_N := 900
const DEBRIS_N := 500
const GLOOM_BRIGHT := 0.25   # the 3D view's brightness drops by this under the storm
const GLOOM_SAT := 0.50      # ...and its saturation by this
const FLASH_S := 0.35
const FOG_COL := Color(0.30, 0.33, 0.38)
const FOG_DENSITY := 0.022   # exponential, per wu, at full gloom
const FOG_SKY := 0.75        # how much of the sky the murk greys

static var _live: Array = []
static var _env: Environment = null
static var _env_saved := {}

# Radii (cells) and the calm switch: the hurricane's by default, set by
# make_calm before _ready.
var r_eye := R_EYE
var r_wall := R_WALL
var r_out := R_OUT
var r_rain := R_RAIN
var calm := false
var cx := 64.0             # the eye, grid cells (fx convention: (x - 256) / 512)
var cy := 64.0
var strength := 0.0        # the sim's intensity, 0..1
var age := 0.0             # seconds since the storm began
var _shown := 0.0          # eased strength x fade
var _dying := false
var _fade := 1.0
var _flash := 0.0
var _rain: GPUParticles3D
var _dust: GPUParticles3D
var _debris: GPUParticles3D
var _pmats: Array = []     # process materials
var _dmats: Array = []     # draw materials
var _cmats: Array = []     # cloud materials
var _hmap_img: Image
var _hmap_tex: ImageTexture
var _hmap_origin := Vector2.ZERO
var _bolts: Array = []     # [MeshInstance3D, life]
# THE ASCENSION CLOUDS (Settings.spell_clouds, render/SpellCloud.gd): the decks
# and the eyewall cone above are the ORIGINAL look; with the key on they hide and
# `_sc` (built once, a child) draws the storm's cloud instead. Both exist, so the
# key swaps on the next frame with no rebuild.
var _sc: Node3D = null
var _sc2: Node3D = null    # the calm storm's tower (Settings.thunder_clouds); _sc is its deck
var _old_clouds: Array = []   # [MeshInstance3D, hidden by the debug env]
var _sc_style := ""        # the hurricane cloud look _sc was built as (SpellCloud.hurricane_style)
var _vol: Array = []       # the volume look's meshes: [MeshInstance3D, hidden by the debug env]
var _vmats: Array = []     # ...and their materials (the drum first, then the curtain)
var _vol_on := false
static var _noise: ImageTexture = null
var _alt := Callable()     # the last ground callable, handed to a rebuilt cloud


static func make() -> Node3D:
	var n = load("res://render/HurricaneFx.gd").new()
	return n


# The Thunderstorm's look: a calm stationary storm `radius` cells across its
# rain, `cloud_r` across its deck.
static func make_calm(radius: float, cloud_r: float) -> Node3D:
	var n = load("res://render/HurricaneFx.gd").new()
	n.calm = true
	n.r_eye = 0.05
	n.r_wall = cloud_r * 0.3
	n.r_out = cloud_r
	n.r_rain = radius
	return n


# The 3D view's colour grading lives on the WorldEnvironment's Environment.
static func set_environment(env: Environment) -> void:
	_env = env
	_env_saved.clear()
	AscShade.push_murk(FOG_COL, 1.0, 0.0)   # a level left mid-storm leaves none behind


func _ready() -> void:
	_live.append(self)
	_hmap_img = Image.create(HMAP_N, HMAP_N, false, Image.FORMAT_RF)
	_hmap_tex = ImageTexture.create_from_image(_hmap_img)
	_rain = _make_particles(0, RAIN_N / 3 if calm else RAIN_N, 0.75, 0,
		Color(0.70, 0.76, 0.86, 0.55) if calm else Color(0.74, 0.80, 0.90, 0.5))
	_dust = _make_particles(1, DUST_N, 2.2, 1, Color(0.50, 0.44, 0.36, 0.22))
	_debris = _make_particles(2, DEBRIS_N, 2.6, 2, Color(0.24, 0.19, 0.13, 0.9))
	if calm:
		# Straight-falling rain, no dust or debris.
		var rp: ShaderMaterial = _pmats[0]
		rp.set_shader_parameter("v_max", 0.5)
		rp.set_shader_parameter("inflow", 0.0)
		_dust.emitting = false
		_debris.emitting = false
		_dust.visible = false
		_debris.visible = false
		_add_deck(DECK_H, 0.0, 1.0, 0.06)
		_add_deck(DECK2_H, 1.7, 0.90, 0.04)
	else:
		_add_deck(DECK_H, 0.0, 0.78, 1.0)
		_add_deck(DECK2_H, 1.7, 0.55, 0.7)
		_add_wall()
	if calm:
		_sc = SpellCloud.thunder(r_out)
		_sc2 = SpellCloud.thunder_alt(r_out, 0.55, (maxi(int(OS.get_environment("THUNDER_CLOUD_VARIANT")) - 1, 1) if OS.get_environment("THUNDER_CLOUD_VARIANT") != "" else SpellCloud.THUNDER_DEFAULT_SHAPE))
		_sc2.set_centre(cx, cy)
		add_child(_sc2)
	else:
		_sc_style = _want_style()
		_sc = _make_hurricane_cloud(_sc_style)
	_sc.set_centre(cx, cy)
	add_child(_sc)
	_apply_uniforms()
	# Debug: HURRICANE_FX_HIDE=rain,dust,debris,deck,wall hides parts (A/B by eye).
	var hide := OS.get_environment("HURRICANE_FX_HIDE").split(",", false)
	_rain.visible = not hide.has("rain")
	_dust.visible = not hide.has("dust")
	_debris.visible = not hide.has("debris")
	for c in get_children():
		if c is MeshInstance3D:
			var part := int((c as MeshInstance3D).material_override.get_shader_parameter("part"))
			var hidden := hide.has("deck" if part == 0 else "wall")
			c.visible = not hidden
			_old_clouds.append([c, hidden])
	if not calm:
		_add_volume(hide.has("deck"), hide.has("wall"))


func _exit_tree() -> void:
	_live.erase(self)
	if _live.is_empty():
		_restore_env()


func _make_particles(mode: int, n: int, life: float, kind: int, c: Color) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	var pm := ShaderMaterial.new()
	pm.shader = PARTICLES
	pm.set_shader_parameter("mode", mode)
	pm.set_shader_parameter("col", c)
	pm.set_shader_parameter("r_eye", r_eye)
	pm.set_shader_parameter("r_wall", r_wall)
	pm.set_shader_parameter("r_out", r_out)
	pm.set_shader_parameter("r_rain", r_rain)
	pm.set_shader_parameter("deck_h", DECK_H)
	pm.set_shader_parameter("hmap", _hmap_tex)
	pm.set_shader_parameter("hmap_n", float(HMAP_N))
	p.process_material = pm
	p.amount = n
	p.lifetime = life
	p.preprocess = life
	p.local_coords = true
	p.fixed_fps = 0
	p.interpolate = false
	p.visibility_aabb = AABB(Vector3(-11, -2, -11), Vector3(22, 10, 22))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var q := QuadMesh.new()
	q.size = Vector2(1, 1)
	var dm := ShaderMaterial.new()
	dm.shader = DRAW
	dm.set_shader_parameter("kind", kind)
	dm.render_priority = 2
	q.material = dm
	p.draw_pass_1 = q
	p.amount_ratio = 0.0
	add_child(p)
	_pmats.append(pm)
	_dmats.append(dm)
	return p


func _annulus(r0: float, r1: float, rings: int, segs: int) -> ArrayMesh:
	var v := PackedVector3Array()
	var idx := PackedInt32Array()
	for i in range(rings + 1):
		var r := lerpf(r0, r1, float(i) / rings)
		for j in range(segs):
			var a := TAU * float(j) / segs
			v.append(Vector3(cos(a) * r, 0.0, sin(a) * r))
	for i in range(rings):
		for j in range(segs):
			var a := i * segs + j
			var b := i * segs + (j + 1) % segs
			var c := a + segs
			var d := b + segs
			idx.append_array([a, b, c, b, d, c])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


func _add_deck(h: float, seed: float, opacity: float, spin_k: float) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = _annulus(0.05 if calm else 0.6, r_out * 1.1, 28, 128)
	var m := ShaderMaterial.new()
	m.shader = CLOUDS
	m.set_shader_parameter("part", 0)
	m.set_shader_parameter("seed", seed)
	m.set_shader_parameter("opacity", opacity)
	m.set_shader_parameter("spin", 2.4 * spin_k)
	m.set_shader_parameter("r_eye", r_eye)
	m.set_shader_parameter("r_wall", r_wall)
	m.set_shader_parameter("r_out", r_out)
	if calm:
		# Heavy slate thunderheads, lit only from below by the flashes.
		m.set_shader_parameter("col_dark", Color(0.11, 0.11, 0.14))
		m.set_shader_parameter("col_light", Color(0.50, 0.51, 0.56))
		m.set_shader_parameter("arms", 0.0)       # no spiral bands: billows from the noise alone
	m.render_priority = 1 if seed == 0.0 else 3
	mi.material_override = m
	mi.position = Vector3(0.0, h, 0.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 12.0
	add_child(mi)
	_cmats.append(m)


func _add_wall() -> void:
	var mi := MeshInstance3D.new()
	var v := PackedVector3Array()
	var idx := PackedInt32Array()
	var segs := 64
	var rows := 8
	for i in range(rows + 1):
		var y := float(i) / rows
		for j in range(segs):
			var a := TAU * float(j) / segs
			v.append(Vector3(cos(a), y, sin(a)))
	for i in range(rows):
		for j in range(segs):
			var a := i * segs + j
			var b := i * segs + (j + 1) % segs
			idx.append_array([a, b, a + segs, b, b + segs, a + segs])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mi.mesh = m
	var sm := ShaderMaterial.new()
	sm.shader = CLOUDS
	sm.set_shader_parameter("part", 1)
	sm.set_shader_parameter("cone", Vector3(R_EYE * 1.15, R_WALL * 0.95, DECK_H))
	sm.set_shader_parameter("opacity", 0.32)
	sm.set_shader_parameter("seed", 4.0)
	sm.render_priority = 0
	mi.material_override = sm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 12.0
	add_child(mi)
	_cmats.append(sm)


# --- the volume look ---------------------------------------------------------
static func _noise_tex() -> ImageTexture:
	if _noise == null:
		var img := Image.load_from_file(NOISE_PNG)
		if img == null:
			push_error("HurricaneFx: no " + NOISE_PNG)
			img = Image.create(4, 4, false, Image.FORMAT_RGBA8)
			img.fill(Color(0.5, 0.5, 0.5, 0.5))
		img.generate_mipmaps()
		_noise = ImageTexture.create_from_image(img)
	return _noise


# The closed drum the storm shader walks through, faces outward.
func _drum(r: float, y0: float, y1: float, rings: int, segs: int) -> ArrayMesh:
	var v := PackedVector3Array()
	var idx := PackedInt32Array()
	for y: float in [y0, y1]:
		for i in range(rings + 1):
			var rr := r * float(i) / rings
			for j in range(segs):
				var a := TAU * float(j) / segs
				v.append(Vector3(cos(a) * rr, y, sin(a) * rr))
	var top := (rings + 1) * segs
	for i in range(rings):
		for j in range(segs):
			var a := i * segs + j
			var b := i * segs + (j + 1) % segs
			# Godot's front faces are clockwise.
			idx.append_array([a, b, a + segs, b, b + segs, a + segs])
			idx.append_array([top + a, top + a + segs, top + b, top + b, top + a + segs, top + b + segs])
	for j in range(segs):
		var a := rings * segs + j
		var b := rings * segs + (j + 1) % segs
		idx.append_array([a, b, top + a, b, top + b, top + a])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


# A unit open cylinder (radius 1, y 0..1), UV.x once round counter-clockwise.
func _tube(rows: int, segs: int) -> ArrayMesh:
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var idx := PackedInt32Array()
	for i in range(rows + 1):
		for j in range(segs + 1):
			var a := TAU * float(j) / segs
			v.append(Vector3(cos(a), float(i) / rows, -sin(a)))
			uv.append(Vector2(float(j) / segs, float(i) / rows))
	for i in range(rows):
		for j in range(segs):
			var a := i * (segs + 1) + j
			idx.append_array([a, a + 1, a + segs + 1, a + 1, a + segs + 2, a + segs + 1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


func _add_vol_mesh(mesh: Mesh, sh: Shader, prio: int, hidden: bool) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = sh
	m.set_shader_parameter("noise_tex", _noise_tex())
	m.render_priority = prio
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3(-VOL_R, 0.0, -VOL_R), Vector3(2.0 * VOL_R, VOL_H1, 2.0 * VOL_R))
	mi.extra_cull_margin = 12.0
	mi.visible = false
	add_child(mi)
	_vol.append([mi, hidden])
	_vmats.append(m)
	return m


func _add_volume(hide_deck: bool, hide_wall: bool) -> void:
	var d := _add_vol_mesh(_drum(VOL_R, VOL_H0, VOL_H1, 1, 48), STORM, 3, hide_deck)
	for k: Array in [["r_wall", r_wall], ["r_out", r_out], ["r_drum", VOL_R],
			["h0", VOL_H0], ["h1", VOL_H1], ["opacity", CLOUD_OPACITY],
			["opacity_low", CLOUD_OPACITY_LOW]]:
		d.set_shader_parameter(k[0], k[1])
	var billows := CloudVolume.textures()
	if not billows.is_empty():
		d.set_shader_parameter("vol_detail", billows[1])
	# The rain shaft under the eyewall.
	var m := _add_vol_mesh(_tube(6, 48), CURTAIN, 0, hide_wall)
	m.set_shader_parameter("opacity", CURTAIN_OPACITY)
	m.set_shader_parameter("hmap", _hmap_tex)
	m.set_shader_parameter("hmap_n", float(HMAP_N))


# Swap the volume look in or out: the particles' look goes with it.
func _set_volume(on: bool) -> void:
	_vol_on = on
	for v in _vol:
		(v[0] as MeshInstance3D).visible = on and not bool(v[1])
	for m: ShaderMaterial in _pmats + _dmats:
		m.set_shader_parameter("fine", 1.0 if on else 0.0)


# --- Main's calls ------------------------------------------------------------
# The eye in grid cells (fx convention), the sim's intensity 0..1, the storm's
# age in seconds.
func set_storm(fx: float, fy: float, intensity: float, age_s: float) -> void:
	cx = fx
	cy = fy
	strength = clampf(intensity, 0.0, 1.0)
	age = age_s


# Ground heights round the eye: `alt(x, y)` -> raw altitude, read at integer
# grid points (the terrain's vertices).
func set_ground(alt: Callable) -> void:
	_alt = alt
	if _sc != null:
		_sc.set_ground(alt)
	if _sc2 != null:
		_sc2.set_ground(alt)
	if _hmap_img == null:
		return                     # not in the tree yet (a headless test's Main)
	var c0x := int(floor(cx)) - HMAP_N / 2
	var c0y := int(floor(cy)) - HMAP_N / 2
	for j in range(HMAP_N):
		for i in range(HMAP_N):
			var a := float(alt.call(c0x + i, c0y + j))
			_hmap_img.set_pixel(i, j, Color(maxf(a, 0.0) / 1024.0 * 4.0, 0, 0))
	_hmap_tex.update(_hmap_img)
	_hmap_origin = Vector2(float(c0x) - cx, float(c0y) - cy)


# How high (wu above the sea) the Hurricane's lightning leaves its cloud: just
# inside the floor of the volume look's. 0 = another look, whose bolts are the
# ribbons below and whose real strikes bring a cloud each.
static func bolt_deck() -> float:
	return VOL_H0 + 0.35 if SpellCloud.enabled and _is_volume(SpellCloud.hurricane_style) else 0.0


# Thunder at grid point (fx, fy): a bolt from the clouds and a flash.
func strike(fx: float, fy: float, ground_h: float) -> void:
	_flash = 1.0
	if _sc != null:
		_sc.flash(1.0, fx, fy)
	if _sc2 != null:
		_sc2.flash(1.0, fx, fy)
	if not _vmats.is_empty():
		_vmats[0].set_shader_parameter("flash_pos", Vector3(GlobeMesh.wrap_deltaf(cx, fx),
			VOL_H0 + 1.0, -GlobeMesh.wrap_deltaf(cy, fy)))
	if bolt_deck() > 0.0 and not calm:
		return          # Main hangs the Lightning's own bolt from the cloud
	var d := Vector2(GlobeMesh.wrap_deltaf(cx, fx), GlobeMesh.wrap_deltaf(cy, fy))
	# From above the upper deck (or well above a hilltop that reaches it).
	var top := Vector3(d.x, maxf(DECK2_H + 2.0, ground_h + 4.0), -d.y)
	var bot := Vector3(d.x, ground_h, -d.y)
	var mi := MeshInstance3D.new()
	var im := ImmediateMesh.new()
	mi.mesh = im
	var mat := ShaderMaterial.new()
	mat.shader = _bolt_shader()
	mat.set_shader_parameter("alpha", 1.0)
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 12.0
	add_child(mi)
	# A jagged path with forks; ribbons turned to the camera. Render-side
	# randomness (seeded from the strike) — the sim only says where and when.
	var rng := RandomNumberGenerator.new()
	rng.seed = int(fx * 977.0 + fy * 131.0 + age * 61.0)
	var pts := [top]
	var n := 12
	var off := Vector3.ZERO
	for i in range(1, n):
		var t := float(i) / n
		off += Vector3(rng.randf_range(-0.3, 0.3), 0.0, rng.randf_range(-0.3, 0.3))
		off *= 0.8
		pts.append(top.lerp(bot, t) + off)
	pts.append(bot)
	var forks: Array = []
	for k in range(3):
		var at := rng.randi_range(2, n - 3)
		var f := [pts[at]]
		var dir := Vector3(rng.randf_range(-1, 1), -1.3, rng.randf_range(-1, 1)).normalized()
		for i in range(1, 5):
			f.append(f[i - 1] + dir * 0.4 + Vector3(rng.randf_range(-0.2, 0.2), 0,
				rng.randf_range(-0.2, 0.2)))
		forks.append(f)
	_ribbon(im, pts, 0.45, 0.18)     # glow
	_ribbon(im, pts, 0.07, 1.0)      # core
	for f in forks:
		_ribbon(im, f, 0.22, 0.12)
		_ribbon(im, f, 0.035, 0.8)
	# Debug: HURRICANE_FX_HOLD=1 holds each bolt (and a half flash) for 4 s, so
	# a harness screenshot a few ticks after a HURRICANE_THUNDER line shows it.
	_bolts.append([mi, 4.0 if OS.get_environment("HURRICANE_FX_HOLD") != "" else FLASH_S, mat])


static var _bolt_sh: Shader = null


static func _bolt_shader() -> Shader:
	if _bolt_sh == null:
		_bolt_sh = Shader.new()
		_bolt_sh.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
uniform float alpha = 1.0;
void fragment() {
	float across = 1.0 - abs(UV.x * 2.0 - 1.0);
	// HDR on purpose: the core passes the glow threshold and blooms.
	ALBEDO = vec3(0.75, 0.85, 1.0) * 3.0 * COLOR.a * alpha * across;
}
"""
	return _bolt_sh


func _ribbon(im: ImmediateMesh, pts: Array, w: float, a: float) -> void:
	var cam := get_viewport().get_camera_3d()
	var right := cam.global_transform.basis.x if cam != null else Vector3.RIGHT
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	for p in pts:
		im.surface_set_color(Color(1, 1, 1, a))
		im.surface_set_uv(Vector2(0, 0))
		im.surface_add_vertex(p - right * w)
		im.surface_set_color(Color(1, 1, 1, a))
		im.surface_set_uv(Vector2(1, 0))
		im.surface_add_vertex(p + right * w)
	im.surface_end()


# A flash of the decks and the gloom with no bolt (the calm mode's real
# Lightning draws its own).
func flash(fx := NAN, fy := NAN) -> void:
	_flash = 1.0
	if _sc != null:
		_sc.flash(1.0, fx, fy)
	if _sc2 != null:
		_sc2.flash(1.0, fx, fy)


func dissolve() -> void:
	_dying = true


# --- wind streaks ------------------------------------------------------------
var _wind: Array = []       # {t: Trail3D, a, r, h, life, age, speed}
var _wind_mat: ShaderMaterial = null
var _wind_rng := RandomNumberGenerator.new()
var _wind_at := Vector3.ZERO


func _wind_new(w: Dictionary, spent: float) -> void:
	w["a"] = _wind_rng.randf() * TAU
	w["r"] = lerpf(r_wall * 0.8, r_out * 0.85, pow(_wind_rng.randf(), 1.3))
	w["h"] = _wind_rng.randf_range(0.35, 2.9)
	w["life"] = _wind_rng.randf_range(1.1, 2.2)
	w["age"] = spent * float(w["life"])
	w["speed"] = _wind_rng.randf_range(0.75, 1.25)


# Streak `w`'s head, in this node's space: the eye at the origin, angle growing
# the way the rain turns (hurricane_particles.gdshader), a slow drift inward.
func _wind_pos(w: Dictionary) -> Vector3:
	var a: float = w["a"]
	var r: float = w["r"]
	var ground := 0.0
	if _alt.is_valid():
		ground = maxf(float(_alt.call(int(round(cx + cos(a) * r)), int(round(cy + sin(a) * r)))), 0.0) \
				/ 1024.0 * 4.0
	var y: float = w.get("y", ground)
	y = lerpf(y, ground, 0.15)            # ride over the land without steps
	w["y"] = y
	return Vector3(cos(a) * r, y + float(w["h"]), -sin(a) * r)


func _drive_wind(delta: float) -> void:
	if calm or not SpellTrail.enabled:
		if _wind_mat != null:
			for w in _wind:
				(w["t"] as Node).queue_free()
			_wind.clear()
			_wind_mat = null
		return
	if _wind_mat == null:
		_wind_mat = SpellTrail.material(Color(0.80, 0.86, 0.95), Color(0.45, 0.52, 0.66), 0.38, 0.8, 2)
		_wind_mat.set_shader_parameter("head_fade", 0.45)     # no tip: a gust, not a thrown thing
		_wind_rng.seed = 4211
		for i in WIND_N:
			var w := {}
			_wind_new(w, _wind_rng.randf())
			var t := SpellTrail.make(self, _wind_mat, _wind_rng.randf_range(0.05, 0.11), WIND_LEN,
					_wind_pos(w))
			if t == null:
				break
			w["t"] = t
			_wind.append(w)
		_wind_at = position
	# The world was rebased under the storm: the old lines are a map away.
	var jumped := position.distance_to(_wind_at) > 8.0
	_wind_at = position
	for w in _wind:
		var t: Trail3D = w["t"]
		w["age"] = float(w["age"]) + delta
		if float(w["age"]) >= float(w["life"]):
			_wind_new(w, 0.0)
			w.erase("y")
			SpellTrail.jump(t, _wind_pos(w))
		else:
			var r: float = w["r"]
			w["a"] = float(w["a"]) + delta * WIND_SPEED * float(w["speed"]) * maxf(_shown, 0.2) / r
			w["r"] = maxf(r - delta * 0.6, r_eye)
			if jumped:
				SpellTrail.jump(t, _wind_pos(w))
			else:
				t.position = _wind_pos(w)
		var k: float = float(w["age"]) / float(w["life"])
		t.color = Color(1, 1, 1, _shown * smoothstep(0.0, 0.2, k) * (1.0 - smoothstep(0.65, 1.0, k)))


# --- per frame ---------------------------------------------------------------
func _process(delta: float) -> void:
	if _dying:
		_fade = maxf(0.0, _fade - delta / 2.0)
		if _fade <= 0.0:
			queue_free()
			return
	var target := strength * _fade
	_shown = move_toward(_shown, target, delta * 0.8)
	_flash = maxf(0.0, _flash - delta / FLASH_S)
	# Where the storm is drawn: the eye, rebased round the camera focus like
	# everything else; the shaders apply the curvature drop per vertex.
	var dx := GlobeMesh.wrap_deltaf(GlobeMesh.origin.x, cx)
	var dy := GlobeMesh.wrap_deltaf(GlobeMesh.origin.y, cy)
	position = Vector3(GlobeMesh.origin.x + dx, 0.0, -(GlobeMesh.origin.y + dy))
	_rain.amount_ratio = clampf(_shown * 1.15, 0.0, 1.0) * (VOL_RAIN_N if _vol_on else 1.0)
	_dust.amount_ratio = clampf(_shown, 0.0, 1.0)
	_debris.amount_ratio = clampf(_shown * 1.3 - 0.3, 0.0, 1.0) * (VOL_DEBRIS_N if _vol_on else 1.0)
	_drive_wind(delta)
	_apply_uniforms()
	_drive_clouds()
	for b in _bolts.duplicate():
		b[1] = float(b[1]) - delta
		var mat: ShaderMaterial = b[2]
		# Flicker: two strokes.
		var l := minf(float(b[1]) / FLASH_S, 0.99)
		if float(b[1]) > FLASH_S:
			_flash = 0.5
		var on := 1.0 if (l > 0.6 or (l > 0.2 and l < 0.4)) else 0.25
		mat.set_shader_parameter("alpha", clampf(l * 1.6, 0.0, 1.0) * on)
		if float(b[1]) <= 0.0:
			(b[0] as Node).queue_free()
			_bolts.erase(b)
	if _live.size() > 0 and _live[0] == self:
		_grade()


# Which Hurricane cloud the settings ask for. HURRICANE_CLOUD_VARIANT=0..5 (dev,
# comparison sheets) overrides: 0 = the puffs, 1..5 = storm1..5.
func _want_style() -> String:
	var ev := OS.get_environment("HURRICANE_CLOUD_VARIANT")
	if ev != "":
		return "puffs" if int(ev) <= 0 else "storm%d" % clampi(int(ev), 1, 5)
	return SpellCloud.hurricane_style


static func _is_storm(style: String) -> bool:
	return style.begins_with("storm") or style.begins_with("winds")


# The winds looks keep the ORIGINAL deck and eyewall cone at full strength under
# the cloud (2026-11-17: the original winds, with improved clouds).
static func _is_winds(style: String) -> bool:
	return style.begins_with("winds") or style == "deck"


# "deck" (the Ascension default since 2026-11-20, and the only row choice): the
# original spiral deck and eyewall cone alone, no cumulus. The cloud node is still
# built (every caller expects one) but never shown.
# "volume" (the Ascension default): the storm as one cloud with depth
# (hurricane_storm.gdshader), a rain curtain under it and its shadow on the land.
# The cloud node beside it carries only that shadow.
static func _is_volume(style: String) -> bool:
	return style == "volume"


static func _is_deck_only(style: String) -> bool:
	return style == "deck"


func _make_hurricane_cloud(style: String) -> Node3D:
	if _is_volume(style):
		return SpellCloud.hurricane_shadow(r_eye, r_out, VOL_SHADOW)
	if _is_deck_only(style):
		var n: Node3D = SpellCloud.hurricane_winds(r_eye, r_wall, r_out, 1)
		n.set("hidden", true)
		return n
	if _is_winds(style):
		return SpellCloud.hurricane_winds(r_eye, r_wall, r_out, 2 if style == "winds2" else 1)
	if _is_storm(style):
		return SpellCloud.hurricane_storm(r_eye, r_wall, r_out, int(style.substr(5)))
	return SpellCloud.hurricane(r_eye, r_wall, r_out)


# The two cloud looks: exactly one draws. The Ascension one follows the storm's
# eased strength and age (so the churn is the storm's own clock).
func _drive_clouds() -> void:
	var asc: bool = SpellCloud.enabled
	var vol: bool = asc and not calm and _is_volume(_sc_style)
	if vol != _vol_on:
		_set_volume(vol)
	for o in _old_clouds:
		if is_instance_valid(o[0]):
			# The hurricane keeps its spiral deck UNDER the puffs in the Ascension
			# look (half strength: the bands stay readable, the puffs add the
			# volume); the eyewall cone and the calm storm's decks hand over.
			var part := int(((o[0] as MeshInstance3D).material_override as ShaderMaterial).get_shader_parameter("part"))
			# Puffs style: the original spiral deck (part 0) shows faintly beneath
			# the cumulus, as in the first pass; bands style: the cone (part 1).
			var keep: bool = asc and not calm and not _is_storm(_sc_style) \
				and part == (0 if SpellCloud.hurricane_puffs else 1)
			if asc and not calm and _is_winds(_sc_style):
				keep = true      # winds: the whole original (deck and cone)
			if vol:
				keep = false
			(o[0] as MeshInstance3D).visible = ((not asc) or keep) and not bool(o[1])
	if _sc != null and not calm:
		var want := _want_style()
		if want != _sc_style:
			# Every look but one is its own cloud node: rebuild (puffs <-> bands is
			# the one built pair that only flips visibility).
			var pair := ["puffs", "bands"]
			var rebuild := not (want in pair and _sc_style in pair)
			_sc_style = want
			if rebuild:
				_sc.queue_free()
				_sc = _make_hurricane_cloud(want)
				add_child(_sc)
				if _alt.is_valid():
					_sc.set_ground(_alt)
	if _sc != null:
		_sc.set_centre(cx, cy)
		_sc.set_level(_shown)
		_sc.set_age(age)
	if _sc2 != null:
		_sc2.set_centre(cx, cy)
		_sc2.set_level(_shown)
		_sc2.set_age(age)


func _apply_uniforms() -> void:
	var f := GlobeMesh.curve_fwd
	var focus := Vector2(GlobeMesh.origin.x, -GlobeMesh.origin.y)
	var fwd := Vector2(f.x, -f.y)
	var right := Vector2(f.y, f.x)
	var fl := _flash * (1.0 if fmod(_flash * 9.0, 1.0) > 0.35 else 0.4)
	var wind_mats: Array = [] if _wind_mat == null else [_wind_mat]
	for m: ShaderMaterial in _dmats + _cmats + _vmats + wind_mats:
		m.set_shader_parameter("curve_k", GlobeMesh.curve_k if GlobeMesh.flat else 0.0)
		m.set_shader_parameter("curve_focus", focus)
		m.set_shader_parameter("curve_fwd_w", fwd)
		m.set_shader_parameter("curve_right_w", right)
		m.set_shader_parameter("curve_sinp", GlobeMesh.curve_sinp)
		m.set_shader_parameter("curve_cosp", GlobeMesh.curve_cosp)
		m.set_shader_parameter("flash", fl)
	var deck_k := 0.5 if (SpellCloud.enabled and not calm and not _is_winds(_sc_style)) else 1.0
	for m: ShaderMaterial in _cmats:
		m.set_shader_parameter("strength", _shown * deck_k)
		m.set_shader_parameter("age", age)
	for m: ShaderMaterial in _vmats:
		m.set_shader_parameter("age", age)
	for m: ShaderMaterial in _pmats + _vmats:
		m.set_shader_parameter("strength", _shown)
		m.set_shader_parameter("hmap_origin", _hmap_origin)


# The gloom: how far the camera's focus is inside the storm, times its
# strength, darkens and greys the 3D view; a flash lifts it.
func _grade() -> void:
	if _env == null:
		return
	var k := 0.0
	for n in _live:
		var d := Vector2(GlobeMesh.wrap_deltaf(n.cx, GlobeMesh.origin.x),
			GlobeMesh.wrap_deltaf(n.cy, GlobeMesh.origin.y)).length()
		var near := 1.0 - smoothstep(float(n.r_out) * 0.8, float(n.r_out) * 2.2, d)
		k = maxf(k, near * float(n._shown))
	var fl := 0.0
	for n in _live:
		fl = maxf(fl, float(n._flash))
	if _env_saved.is_empty():
		# (the brightness / saturation / contrast are the GRADE DIRECTOR's now:
		# render/GradeDirector.gd saves and restores those, and arbitrates them
		# against every other spell's flash)
		_env_saved = {"fog": _env.fog_enabled, "fog_mode": _env.fog_mode,
			"fog_d": _env.fog_density, "fog_c": _env.fog_light_color,
			"fog_sky": _env.fog_sky_affect, "fog_ae": _env.fog_aerial_perspective,
			"fog_e": _env.fog_light_energy}
	if k <= 0.001 and fl <= 0.001:
		_restore_env()
		return
	GradeDirector.request_grade("hurricane", -GLOOM_BRIGHT * k + 0.35 * fl,
		-GLOOM_SAT * k, 0.08 * k)
	# Rain murk: exponential fog toward a slate grey, greying the sky too. Left
	# alone when a harness haze already owns the fog.
	if not bool(_env_saved["fog"]):
		_env.fog_enabled = k > 0.001
		_env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
		_env.fog_light_color = FOG_COL
		_env.fog_light_energy = 1.0 + 0.8 * fl
		_env.fog_density = FOG_DENSITY * k
		_env.fog_sky_affect = FOG_SKY * k
		_env.fog_aerial_perspective = 0.0
		AscShade.push_murk(FOG_COL, _env.fog_light_energy, _env.fog_density)


static func _restore_env() -> void:
	if _env == null or _env_saved.is_empty():
		return
	_env.fog_enabled = bool(_env_saved["fog"])
	_env.fog_mode = int(_env_saved["fog_mode"])
	_env.fog_density = float(_env_saved["fog_d"])
	_env.fog_light_color = _env_saved["fog_c"]
	_env.fog_sky_affect = float(_env_saved["fog_sky"])
	_env.fog_aerial_perspective = float(_env_saved["fog_ae"])
	_env.fog_light_energy = float(_env_saved["fog_e"])
	_env_saved = {}
	AscShade.push_murk(FOG_COL, 1.0, 0.0)
