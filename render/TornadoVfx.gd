extends Node3D
#
# THE ASCENSION LOOK OF TORNADO (OURS). Settings.tornado_vfx = "dust" | "funnel"
# | "storm" builds one of these per live tornado ("original" is the decoded ring
# sprites alone, Main._tornado_draw). Main hands it the column once a game turn
# (set_column) and it animates itself between turns.
#
# RENDER ONLY. The column's sixteen points, their widths (+0x68) and climbing
# tints, the foot's path and everything the funnel carries are the sim's
# (sim/Tornado.gd) and are only read: this node never touches a dictionary it
# is handed. The people and building pieces in the air keep their own sim-
# driven draw.
#
#   dust   - the original rings stay; a dust skirt swirls at the foot and dark
#            debris chips climb a spiral up the column and fly off the top.
#   funnel - the rings are hidden; two noise shells (an outer dust sheath and a
#            darker, faster inner core) are bent through the same points
#            (render/tornado_funnel.gdshader), with the dust skirt.
#   storm  - the column as one cloud with depth (render/tornado_volume.gdshader):
#            a simulated tornado's dust bent along the column, with a lit
#            and a dark side, and a skirt of dust torn off the ground; debris climbing it
#            and dust left hanging in its wake. (A dark ground Decal under it
#            was tried and dropped: the first Decal in a scene recompiles every
#            scene shader, a measured 12 s stall.)
#
# Cost: one draw call of a cylinder whose pixels walk the ray through it (storm),
# or two of a 1,000-vertex tube (funnel), shaped from 2 x 16 uniforms set once a
# turn; up to two GPU particle systems; per frame a handful of uniform writes.

const DUST := "dust"
const FUNNEL := "funnel"
const STORM := "storm"
const SEGS := 16
const RINGS := 44                # tube rings along the column
const SIDES := 28                # tube sides
const FLARE := 0.12              # mouth above the top segment, in column t
const TURN_S := 1.0 / 12.0       # one game turn (TurnClock.PERIOD_S, ~83 ms)
# The ring sprite is 80 px wide at scale 256 (FX_WORLD_PER_PX 0.0199 wu/px),
# and its dust fills about 70% of that: half of that is the radius per unit
# of `+0x68 / 256`. ESTIMATED from the A/B render against the rings.
const RADIUS_PER_SCALE := 0.80 * 0.70 * 0.5 * 2.0
# The storm's cloud: the ground dust's reach, and how far below the foot the
# cylinder starts (the land may fall away beside it). OURS.
const SKIRT_R := 1.15
const HULL_LO := -0.8
const DUST_REACH := 2.5        # half the stored square, in the column's radii
const DUST_FILE := "res://ascension_data/vfx/tornado_volume"
const AscShade = preload("res://render/AscShade.gd")

static var _tube: ArrayMesh = null
static var _tint_cache := {}
static var _noise: ImageTexture3D = null
static var _dust: ImageTexture3D = null

var variant := STORM
var clock := 0.0
var _fade := 0.0
var _dying := false
var _since := 0.0
var _prev := PackedVector4Array()
var _cur := PackedVector4Array()
var _tints := PackedVector4Array()
var _count := 0
var _foot_prev := Vector3.ZERO
var _foot_cur := Vector3.ZERO
var _has := false
var _shells: Array = []          # [MeshInstance3D, ShaderMaterial]
var _parts: Array = []           # [GPUParticles3D, ShaderMaterial]
var _warm_left := -1.0           # prewarm: dissolve after this many seconds


# First-use cost (as BlastVfx.prewarm): build one far down the view axis, where
# it is sub-pixel, so its shaders compile on a look change rather than on the
# first cast. It frees itself after a few frames.
static func prewarm(parent: Node3D, v: String, at: Vector3) -> Node3D:
	var n: Node3D = make(v)
	parent.add_child(n)
	var pts := PackedVector3Array()
	var sc := PackedFloat32Array()
	var tc := PackedColorArray()
	for i in range(SEGS):
		pts.append(at + Vector3(0, 0.01 * float(SEGS - i), 0))
		sc.append(0.01)
		tc.append(Color(0.5, 0.4, 0.3))
	n.call("set_column", pts, sc, tc)
	n.set("_warm_left", 0.25)
	return n


static func make(v: String) -> Node3D:
	var n: Node3D = new()
	n.set("variant", v)
	n.call("_build")
	return n


# The average colour of the ring sprite in each tint (the funnel keeps the
# original's colour language: brown on land, pale blue over water, the burn
# reds), in LINEAR for ALBEDO. Cached per tint.
static func tint_colour(effect_sprites, frame_id: int, tint: int) -> Color:
	if _tint_cache.has(tint):
		return _tint_cache[tint]
	var c := Color(0.55, 0.45, 0.33)
	if effect_sprites != null:
		var tex: Texture2D = effect_sprites.tint_texture(frame_id, tint)
		if tex != null:
			var img := tex.get_image()
			if img != null:
				var sum := Vector3.ZERO
				var wsum := 0.0
				for y in range(0, img.get_height(), 2):
					for x in range(0, img.get_width(), 2):
						var p := img.get_pixel(x, y)
						if p.a > 0.1:
							sum += Vector3(p.r, p.g, p.b) * p.a
							wsum += p.a
				if wsum > 0.0:
					sum /= wsum
					c = Color(sum.x, sum.y, sum.z)
	var lin := c.srgb_to_linear()
	_tint_cache[tint] = lin
	return lin


static func _tube_mesh() -> ArrayMesh:
	if _tube != null:
		return _tube
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var idx := PackedInt32Array()
	for r in range(RINGS + 1):
		var t := -FLARE + (1.0 + FLARE) * float(r) / float(RINGS)
		for s in range(SIDES + 1):
			v.append(Vector3.ZERO)
			uv.append(Vector2(float(s) / float(SIDES), t))
	for r in range(RINGS):
		for s in range(SIDES):
			var a := r * (SIDES + 1) + s
			var b := a + SIDES + 1
			idx.append_array([a, b, a + 1, a + 1, b, b + 1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_INDEX] = idx
	_tube = ArrayMesh.new()
	_tube.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return _tube


func _build() -> void:
	_prev.resize(SEGS)
	_cur.resize(SEGS)
	_tints.resize(SEGS)
	if variant == STORM:
		_add_volume()
	elif variant == FUNNEL:
		# Outer sheath: wide, slow, pale. Inner core: narrow, fast, dense, dark.
		_add_shell(1.3, 2.0, 0.55, 0.85, 1.15, 0.22)
		_add_shell(0.6, 3.4, 0.9, 0.95, 0.9, 0.12)
	if variant != STORM:
		_add_particles(0, 90, 1.6, 0.9, true, false)       # skirt (storm's is in its cloud)
	if variant != FUNNEL:
		_add_particles(1, 64, 2.6, 0.15, true, true)       # debris
	if variant == STORM:
		_add_particles(2, 60, 3.0, 0.7, false, false)      # wake


# The cylinder the cloud is walked through. Its size follows the column
# (_fit_volume, once a turn).
func _add_volume() -> void:
	var mi := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 1.03          # a 20-sided drum must still cover the circle
	cyl.bottom_radius = 1.03
	cyl.height = 1.0
	cyl.radial_segments = 20
	cyl.rings = 0
	mi.mesh = cyl
	var m := ShaderMaterial.new()
	m.shader = load("res://render/tornado_volume.gdshader")
	m.set_shader_parameter("noise_tex", _noise_tex())
	var d := _dust_info()
	m.set_shader_parameter("dust_tex", _dust_tex())
	m.set_shader_parameter("dust_grid", Vector2(d["cols"], d["rows"]))
	m.set_shader_parameter("dust_frames", float(d["frames"]))
	m.set_shader_parameter("dust_fps", float(d["fps"]))
	m.set_shader_parameter("dust_turn", PackedFloat32Array(d["turn"]))
	m.set_shader_parameter("dust_reach", DUST_REACH)
	m.set_shader_parameter("sun", AscShade.SUN_ONE)
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	_shells.append([mi, m])


func _fit_volume(top_h: float) -> void:
	var r := SKIRT_R * 1.35
	for i in range(SEGS):
		# The dust reaches DUST_REACH radii; the mouth opens wider.
		var k := DUST_REACH * (1.55 if i == 0 else 1.05)
		for q: Vector4 in [_prev[i], _cur[i]]:
			r = maxf(r, Vector2(q.x, q.z).length() + q.w * k)
	var hi := maxf(top_h, _prev[0].y) + 1.1
	var m: ShaderMaterial = _shells[0][1]
	m.set_shader_parameter("hull_r", r)
	m.set_shader_parameter("hull_lo", HULL_LO)
	m.set_shader_parameter("hull_hi", hi)
	m.set_shader_parameter("skirt_r", SKIRT_R)
	(_shells[0][0] as MeshInstance3D).custom_aabb = AABB(
		Vector3(-r, HULL_LO, -r), Vector3(2.0 * r, hi - HULL_LO, 2.0 * r))


# The simulated tornado (tools/bake_tornado.py): 32 moments side by side.
static func _dust_info() -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(DUST_FILE + ".json"))


static func _dust_tex() -> ImageTexture3D:
	if _dust != null:
		return _dust
	var i := _dust_info()
	var w := int(i["cell"]) * int(i["cols"])
	var h := int(i["cell"]) * int(i["rows"])
	var n := int(i["height"])
	var img := Image.load_from_file(DUST_FILE + ".png")
	img.convert(Image.FORMAT_L8)
	var raw := img.get_data()
	var slices: Array[Image] = []
	for y in range(n):
		slices.append(Image.create_from_data(w, h, false, Image.FORMAT_L8,
			raw.slice(y * w * h, (y + 1) * w * h)))
	_dust = ImageTexture3D.new()
	_dust.create(Image.FORMAT_L8, w, h, n, false, slices)
	return _dust


# One small repeating 3D noise: R broad lumps, G finer ones. Made once, on the
# look's prewarm.
static func _noise_tex() -> ImageTexture3D:
	if _noise != null:
		return _noise
	const N := 32
	var layers := []
	for c in range(2):
		var fn := FastNoiseLite.new()
		fn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		fn.seed = 41 + c
		fn.frequency = 0.085 if c == 0 else 0.17
		fn.fractal_octaves = 3
		layers.append(fn.get_seamless_image_3d(N, N, N))
	var out: Array[Image] = []
	for z in range(N):
		var a: PackedByteArray = (layers[0][z] as Image).get_data()
		var b: PackedByteArray = (layers[1][z] as Image).get_data()
		var rg := PackedByteArray()
		rg.resize(N * N * 2)
		for i in range(N * N):
			rg[i * 2] = a[i]
			rg[i * 2 + 1] = b[i]
		out.append(Image.create_from_data(N, N, false, Image.FORMAT_RG8, rg))
	_noise = ImageTexture3D.new()
	_noise.create(Image.FORMAT_RG8, N, N, N, false, out)
	return _noise


func _add_shell(rk: float, spin: float, rise: float, opacity: float, shade: float,
		lumpy: float) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = _tube_mesh()
	var m := ShaderMaterial.new()
	m.shader = load("res://render/tornado_funnel.gdshader")
	m.set_shader_parameter("radius_k", rk)
	m.set_shader_parameter("spin", spin)
	m.set_shader_parameter("rise", rise)
	m.set_shader_parameter("opacity", opacity)
	m.set_shader_parameter("shade", shade)
	m.set_shader_parameter("lumpy", lumpy)
	m.set_shader_parameter("flare", FLARE)
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The tube is bent in the vertex shader: its own AABB is a point.
	mi.custom_aabb = AABB(Vector3(-8, -2, -8), Vector3(16, 14, 16))
	add_child(mi)
	_shells.append([mi, m])


func _add_particles(mode: int, amount: int, life: float, size: float, local: bool,
		hard: bool) -> void:
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.local_coords = local
	p.explosiveness = 0.0
	p.randomness = 0.3
	p.fixed_fps = 0
	p.visibility_aabb = AABB(Vector3(-10, -2, -10), Vector3(20, 16, 20))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pm := ShaderMaterial.new()
	pm.shader = load("res://render/tornado_dust.gdshader")
	pm.set_shader_parameter("mode", mode)
	pm.set_shader_parameter("size", 1.0)       # the quad carries the size; TRANSFORM a factor
	p.process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(size, size)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = _chip_tex() if hard else _puff_tex()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.disable_fog = true
	q.material = m
	p.draw_pass_1 = q
	add_child(p)
	_parts.append([p, pm, mode])


static func _puff_tex() -> Texture2D:
	if _tint_cache.has("puff"):
		return _tint_cache["puff"]
	var img := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	for y in range(64):
		for x in range(64):
			var d := Vector2(x - 31.5, y - 31.5).length() / 32.0
			var n := 0.75 + 0.25 * sin(x * 0.45 + sin(y * 0.3) * 2.0) * cos(y * 0.37)
			var a := clampf((1.0 - d) * 1.3, 0.0, 1.0)
			a = a * a * n
			img.set_pixel(x, y, Color(1, 1, 1, a))
	var t := ImageTexture.create_from_image(img)
	_tint_cache["puff"] = t
	return t


static func _chip_tex() -> Texture2D:
	if _tint_cache.has("chip"):
		return _tint_cache["chip"]
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	for y in range(16):
		for x in range(16):
			# An irregular shard: a rotated rectangle with a notch.
			var u := (x - 7.5) * 0.8 + (y - 7.5) * 0.6
			var w := -(x - 7.5) * 0.6 + (y - 7.5) * 0.8
			var inside := absf(u) < 6.5 and absf(w) < 2.8 and not (u > 2.0 and w > 0.5)
			img.set_pixel(x, y, Color(1, 1, 1, 1.0 if inside else 0.0))
	var t := ImageTexture.create_from_image(img)
	_tint_cache["chip"] = t
	return t


# One game turn's column: the segments' world points (top first, foot last),
# their radius scale (+0x68 / 256) and their tints as LINEAR colours.
func set_column(pts: PackedVector3Array, scales: PackedFloat32Array,
		tints: PackedColorArray) -> void:
	var n := mini(pts.size(), SEGS)
	if n == 0:
		dissolve()
		return
	var foot := pts[n - 1]
	if _has:
		# Freeze where the sway is now, and drop the segments the sim lost
		# from the TOP so the indices still pair up.
		var b := _blend()
		var shown := PackedVector4Array()
		shown.resize(SEGS)
		for i in range(SEGS):
			shown[i] = _prev[i].lerp(_cur[i], b)
		var lost := maxi(_count - n, 0)
		for i in range(SEGS):
			_prev[i] = shown[mini(i + lost, SEGS - 1)]
		_foot_prev = _foot_prev.lerp(_foot_cur, b)
	for i in range(SEGS):
		var k := mini(i, n - 1)
		var rel := pts[k] - foot
		_cur[i] = Vector4(rel.x, rel.y, rel.z, scales[k] * RADIUS_PER_SCALE)
		var c: Color = tints[k]
		_tints[i] = Vector4(c.r, c.g, c.b, 1.0)
	_foot_cur = foot
	if not _has:
		_prev = _cur.duplicate()
		_foot_prev = foot
		_has = true
	_count = n
	_since = 0.0
	for s in _shells:
		var m: ShaderMaterial = s[1]
		m.set_shader_parameter("spine_prev", _prev)
		m.set_shader_parameter("spine_cur", _cur)
		m.set_shader_parameter("tint", _tints)
		m.set_shader_parameter("count", n)
	var top_h := maxf(pts[0].y - foot.y, 0.5)
	if variant == STORM:
		_fit_volume(top_h)
	var c_foot: Color = tints[n - 1]
	for pp in _parts:
		var pm: ShaderMaterial = pp[1]
		pm.set_shader_parameter("height", top_h)
		pm.set_shader_parameter("r_top", scales[0] * RADIUS_PER_SCALE)
		pm.set_shader_parameter("r0", maxf(scales[n - 1] * RADIUS_PER_SCALE, 0.15))
		var mode: int = pp[2]
		var dust := c_foot.linear_to_srgb()
		if mode == 1:
			pm.set_shader_parameter("col_a", Color(dust.r * 0.35, dust.g * 0.3, dust.b * 0.28, 0.95))
			pm.set_shader_parameter("col_b", Color(dust.r * 0.3, dust.g * 0.26, dust.b * 0.24, 0.8))
		elif mode == 0:
			pm.set_shader_parameter("col_a", Color(dust.r, dust.g, dust.b, 0.55))
			pm.set_shader_parameter("col_b", Color(dust.r * 0.85, dust.g * 0.85, dust.b * 0.85, 0.0))
		else:
			pm.set_shader_parameter("col_a", Color(dust.r * 0.95, dust.g * 0.95, dust.b * 0.95, 0.32))
			pm.set_shader_parameter("col_b", Color(dust.r, dust.g, dust.b, 0.0))
	if not is_inside_tree():
		position = foot


func _blend() -> float:
	return clampf(_since / TURN_S, 0.0, 1.0)


# The tornado is gone: fade out, then free.
func dissolve() -> void:
	if _dying:
		return
	_dying = true
	for pp in _parts:
		(pp[0] as GPUParticles3D).emitting = false


func is_dying() -> bool:
	return _dying


func _process(delta: float) -> void:
	clock += delta
	_since += delta
	if _warm_left > 0.0:
		_warm_left -= delta
		if _warm_left <= 0.0:
			queue_free()
			return
	if _dying:
		_fade -= delta / 0.6
		if _fade <= -1.5:          # let the last particles finish
			queue_free()
			return
	else:
		_fade = minf(_fade + delta / 0.4, 1.0)
	var f := clampf(_fade, 0.0, 1.0)
	var b := _blend()
	position = _foot_prev.lerp(_foot_cur, b)
	for s in _shells:
		var m: ShaderMaterial = s[1]
		m.set_shader_parameter("blend", b)
		m.set_shader_parameter("clock", clock)
		m.set_shader_parameter("fade_in", f)
	for pp in _parts:
		(pp[1] as ShaderMaterial).set_shader_parameter("strength", f)
