extends RefCounted
# THE ASCENSION MODEL SHADE, script side (OURS; docs/ascension/README.md "Model
# shading"). Settings.model_shade = "ascension" compiles
# render/asc_shade.gdshaderinc into the three model shaders (model.gdshader,
# model_ascension.gdshader, unit_vat.gdshader) with `#define ASC_SHADE`; the two
# unit rim key does the same for unit_vat.gdshader alone (UNIT_RIM; the outline
# is its own pair of hull materials, UnitModels.set_outline). With a key off its code is not compiled, so the Faithful
# look runs the shaders exactly as they were.
#
# A material's shader may already be a variant: AscensionModels injects its own
# ASC_* defines at build time, and VfxLights puts VFX_LIGHTS on top while the
# light field is on. apply() keeps both: it takes the light define off, swaps
# the variant underneath, and puts the light define back.
#
# The law reads two GLOBAL uniforms, set per level by push_sky() from the
# level's own sky art, so nothing is pushed per frame or per material.

const VfxLights = preload("res://render/VfxLights.gd")

const DEFINES := ["ASC_SHADE", "UNIT_RIM", "HQ_LIT", "HQ_RAYS"]
const HEAD := "shader_type spatial;"

# The most a far model is taken toward the horizon colour, and the strength of
# the sky's cast on unlit faces. OURS, by eye (docs/ascension/model_shading/).
const HAZE_MAX := 0.25   # was 0.38: far huts read washed out on level 22 (2026-11-14)
# The haze colour is the horizon's with this much of its saturation: air pales
# what it covers, and a deep blue horizon at full saturation reads as paint.
const HAZE_SAT := 0.6
const SKY_CAST := 0.45
# The cast is a tint of luma 1; a channel is held inside this band so a deep red
# sky colours the shadows without blacking out their green and blue.
const CAST_MIN := 0.62
const CAST_MAX := 1.45

# ONE SUN (OURS, look key `one_sun`; docs/ascension/README.md "One sun"). The
# engine lights its models from world (1, 1, 1), grid south-east, and bakes its
# terrain light from grid north-east (GlobeMesh.cell_light_at); the sky art's
# sun is north-east too. With the key on the models join the other two.
const SUN_ENGINE := Vector3(0.5774, 0.5774, 0.5774)
const SUN_ONE := Vector3(0.5774, 0.5774, -0.5774)
# The High quality look's sun: 40 degrees up and swung from the north-east toward
# the east. The game opens looking north-east, straight at the other sun, so
# every wall and tree would show its dark side; from here the light crosses the
# view. Everything that reads a sun in that look takes this one. OURS, by eye.
const SUN_HIGH := Vector3(0.6815, 0.6358, -0.3624)

static var _globals_ready := false
static var _root_of := {}     # variant Shader id -> its root Shader
static var _variants := {}    # "<root id>|DEF,DEF" -> Shader
static var _supports := {}    # root Shader id -> Array of DEFINES its code tests
static var _settled := {}    # Shader id -> true: already on _settled_key's defines
static var _settled_key := "-"
static var _sky_cache := {}   # theme -> [horizon Color, cast Color] (sRGB / linear)


static func ensure_globals() -> void:
	if _globals_ready:
		return
	# project.godot declares them; a scene run without it adds its own.
	if not ProjectSettings.has_setting("shader_globals/asc_sky"):
		RenderingServer.global_shader_parameter_add(&"asc_horizon",
			RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(0.6, 0.7, 0.9, HAZE_MAX))
		RenderingServer.global_shader_parameter_add(&"asc_sky",
			RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(1.0, 1.0, 1.0, 0.0))
	if not ProjectSettings.has_setting("shader_globals/asc_murk"):
		RenderingServer.global_shader_parameter_add(&"asc_murk",
			RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4())
	_globals_ready = true


# The defines the two keys ask for.
# `high` = Settings.quality "high": the lit look (HQ_LIT), which reads the sky
# globals the Ascension shade declares, so it always brings ASC_SHADE along. `rays`
# = its sun shadows are traced (render/SunRays.gd).
static func defines_for(model_shade: String, unit_rim: String, high := false, rays := false) -> Array:
	var d: Array = []
	if model_shade == "ascension" or high:
		d.append("ASC_SHADE")
	if unit_rim == "tribe":
		d.append("UNIT_RIM")
	if high:
		d.append("HQ_LIT")
		if rays:
			d.append("HQ_RAYS")
	return d


# The High quality look's sun over sky theme `theme`: warm white, taken toward the
# horizon's own colour as far as that horizon is a warm one. A blue horizon at
# noon does not turn the sun blue. OURS, by eye.
const SUN_WARM := Color(1.0, 0.93, 0.82)
const SUN_LEVEL := 0.5


static func sun_colour(theme: String) -> Color:
	var c := SUN_WARM.srgb_to_linear()
	var t := sun_tint(theme)
	return Color(c.r * t.x, c.g * t.y, c.b * t.z).linear_to_srgb()


# What the level's horizon multiplies that warm white by (linear).
static func sun_tint(theme: String) -> Vector3:
	var h := cast_of(sky_colours(theme)[0])
	return Vector3.ONE.lerp(h, SUN_LEVEL * clampf((h.x - 1.0) / (CAST_MAX - 1.0), 0.0, 1.0))


static func _supported(root: Shader) -> Array:
	var id := root.get_instance_id()
	if not _supports.has(id):
		var code: String = root.code
		var out: Array = []
		for d in DEFINES:
			if code.contains("#ifdef " + d) or code.contains("defined(" + d + ")"):
				out.append(d)
		_supports[id] = out
	return _supports[id]


# `root` with exactly the defines of `defs` that its code tests. A root that
# was itself copied from a variant (AscensionModels.yard_material copies the
# code of whatever shader its base had) has its stale defines taken out first.
static func variant(root: Shader, defs: Array) -> Shader:
	var mine: Array = []
	for d in _supported(root):
		if d in defs:
			mine.append(d)
	var key := "%d|%s" % [root.get_instance_id(), ",".join(PackedStringArray(mine))]
	if _variants.has(key):
		return _variants[key]
	var code: String = root.code
	var clean := code
	for d in DEFINES:
		clean = clean.replace("\n#define %s\n" % d, "\n")
	var out: Shader = root
	if not mine.is_empty() or clean != code:
		var at := clean.find(HEAD)
		if at >= 0:
			at += HEAD.length()
			var inject := ""
			for d in mine:
				inject += "\n#define " + String(d)
			out = Shader.new()
			out.code = clean.substr(0, at) + inject + clean.substr(at)
			_root_of[out.get_instance_id()] = root
	_variants[key] = out
	return out


# The defines of ours `sh` is compiled with (a test, the sweep).
static func defines_of(sh: Shader) -> Array:
	var out: Array = []
	if sh == null:
		return out
	var plain: Shader = VfxLights.with_define(sh, false)
	var code: String = plain.code
	for d in DEFINES:
		if code.contains("\n#define %s\n" % d):
			out.append(d)
	return out


# Put `mat` on exactly `defs` (of the ones its shader knows). True if its
# shader changed.
static func apply(mat: Material, defs: Array) -> bool:
	if not (mat is ShaderMaterial):
		return false
	var sm := mat as ShaderMaterial
	var cur: Shader = sm.shader
	if cur == null:
		return false
	# the sweep's fast path: this very shader was already settled on these defs
	var dk := ",".join(PackedStringArray(defs))
	if dk != _settled_key:
		_settled_key = dk
		_settled.clear()
	var cid := cur.get_instance_id()
	if _settled.has(cid):
		return false
	var lit: bool = VfxLights.is_lit(cur)
	var plain: Shader = VfxLights.with_define(cur, false)
	var root: Shader = _root_of.get(plain.get_instance_id(), plain)
	var want := variant(root, defs)
	if want == plain:
		_settled[cid] = true
		return false
	if "ASC_SHADE" in defs:
		ensure_globals()
	var out: Shader = VfxLights.with_define(want, lit)
	sm.shader = out
	_settled[out.get_instance_id()] = true
	return true


static func sun_for(one_sun: String) -> Vector3:
	return SUN_ONE if one_sun == "on" else SUN_ENGINE


# Point `mat`'s model sun along `sun`. True if it moved.
static func set_sun(mat: Material, sun: Vector3) -> bool:
	if not (mat is ShaderMaterial):
		return false
	var sm := mat as ShaderMaterial
	var cur = sm.get_shader_parameter("sun_dir")
	if (cur if cur is Vector3 else SUN_ENGINE) == sun:
		return false
	sm.set_shader_parameter("sun_dir", sun)
	return true


# --- the level's sky -----------------------------------------------------------

static func _mean(img: Image, y0: int, y1: int) -> Color:
	var acc := Vector3.ZERO
	var n := 0
	var step := maxi(1, img.get_width() / 64)
	for y in range(y0, y1, maxi(1, (y1 - y0) / 32)):
		for x in range(0, img.get_width(), step):
			var c := img.get_pixel(x, y)
			acc += Vector3(c.r, c.g, c.b)
			n += 1
	if n == 0:
		return Color(0.6, 0.7, 0.9)
	acc /= float(n)
	return Color(acc.x, acc.y, acc.z)


# [horizon colour, whole-sky mean], both sRGB as the art stores them, for sky
# theme letter `theme`. The horizon is the bottom rows of the D3D build's base
# gradient (Dsky0-<x>b, what the backdrop holds at and below the horizon row);
# a theme without one uses its software sky sheet's mean for both.
static func sky_colours(theme: String) -> Array:
	if _sky_cache.has(theme):
		return _sky_cache[theme]
	var out: Array = [Color(0.6, 0.7, 0.9), Color(0.6, 0.7, 0.9)]
	var base := "res://gamedata/backgrounds/dsky_%s_b.png" % theme
	var sheet := "res://gamedata/backgrounds/sky_%s.png" % theme
	if FileAccess.file_exists(base):
		var img := Image.load_from_file(base)
		if img != null and not img.is_empty():
			var h := img.get_height()
			out = [_mean(img, h - maxi(1, h / 16), h), _mean(img, 0, h)]
	elif FileAccess.file_exists(sheet):
		var img2 := Image.load_from_file(sheet)
		if img2 != null and not img2.is_empty():
			var m := _mean(img2, 0, img2.get_height())
			out = [m, m]
	_sky_cache[theme] = out
	return out


# The sky's cast: its mean colour as a LINEAR tint of luma 1, each channel held
# in CAST_MIN..CAST_MAX.
static func cast_of(sky_srgb: Color) -> Vector3:
	var l := sky_srgb.srgb_to_linear()
	var luma := maxf(0.2126 * l.r + 0.7152 * l.g + 0.0722 * l.b, 0.001)
	return Vector3(clampf(l.r / luma, CAST_MIN, CAST_MAX),
		clampf(l.g / luma, CAST_MIN, CAST_MAX), clampf(l.b / luma, CAST_MIN, CAST_MAX))


# The scene fog's colour and density for the High quality look, whose surfaces write
# FOG themselves (hq_light.gdshaderinc hq_fog). Density 0 = none. Returns the value.
static func push_murk(col: Color, energy: float, density: float) -> Vector4:
	ensure_globals()
	var l := col.srgb_to_linear()
	var v := Vector4(l.r * energy, l.g * energy, l.b * energy, density)
	RenderingServer.global_shader_parameter_set(&"asc_murk", v)
	return v


# Set the two globals for sky theme `theme`. `brightness` is the backdrop's own
# gain (Settings.sky_brightness), which the horizon on screen carries too.
# Returns [asc_horizon, asc_sky] as pushed.
static func push_sky(theme: String, brightness := 1.0) -> Array:
	ensure_globals()
	var sc := sky_colours(theme)
	var hl: Color = (sc[0] as Color).srgb_to_linear()
	var hy := 0.2126 * hl.r + 0.7152 * hl.g + 0.0722 * hl.b
	hl = Color(lerpf(hy, hl.r, HAZE_SAT), lerpf(hy, hl.g, HAZE_SAT), lerpf(hy, hl.b, HAZE_SAT))
	var hz := Vector4(minf(hl.r * brightness, 1.0), minf(hl.g * brightness, 1.0),
		minf(hl.b * brightness, 1.0), HAZE_MAX)
	var cast := cast_of(sc[1])
	var sk := Vector4(cast.x, cast.y, cast.z, SKY_CAST)
	RenderingServer.global_shader_parameter_set(&"asc_horizon", hz)
	RenderingServer.global_shader_parameter_set(&"asc_sky", sk)
	return [hz, sk]
