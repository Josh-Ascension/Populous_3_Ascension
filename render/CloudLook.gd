extends RefCounted
# The Ascension cloud styles (Settings.cloud_style; render/sky_backdrop.gdshader
# "ASCENSION CLOUDS"): the style -> shader mode table, and the THEME'S OWN
# cloud colours, read off the level's cloud art so a procedural cloud keeps the
# mood the original painted (grey storm, pink dusk, red Inferno).
#
# Ours, not decoded. "original" (mode 0) is the engine's sheets and the
# Faithful value.

const MODES := {"original": 0, "soft": 1, "lit": 2, "painterly": 3, "cirrus": 4}

const DIR := "res://gamedata/backgrounds/"
const DEFAULT := {"lit": Color(0.95, 0.96, 0.98), "dark": Color(0.52, 0.56, 0.66), "cover": 0.25}

static var _cache := {}


static func mode_of(style: String) -> int:
	return int(MODES.get(style, 0))


# {lit, dark, cover} for a theme letter. `d3d` picks the Direct3D alpha sheets
# (dsky_<t>_1/2); otherwise the software sheet (sky_<t>), which is opaque.
static func palette_for(theme: String, d3d: bool) -> Dictionary:
	var key := "%s/%s" % [theme, d3d]
	if _cache.has(key):
		return _cache[key]
	var imgs: Array = []
	var names: Array = ["dsky_%s_1" % theme, "dsky_%s_2" % theme] if d3d else ["sky_%s" % theme]
	for n in names:
		var path: String = DIR + n + ".png"
		if FileAccess.file_exists(path):
			var img := Image.load_from_file(path)
			if img != null:
				imgs.append(img)
	var out: Dictionary = palette_of(imgs)
	_cache[key] = out
	return out


# SKY DEPTH (Settings.sky_depth): the tones a cloud is shaded with, [shade,
# mid, lit] in the values the shader composites with. `lit` and `dark` are the
# colours as the flat clouds draw them: Godot linearises a Color it hands to a
# plain vec3 uniform, so `cloud_lit` reaches the shader darker and warmer than
# the art, and that is the clouds' look. as_drawn does the same step here, and
# the tones go to the shader as Vector3, which is passed through untouched.
#
# The shade is `dark` held between two shares of `lit`:
#   too dark   - in a few themes the darkest third is only the rim of the
#                painted clumps; a whole underside in it reads as a hole in the
#                sky, so it is raised to SHADE_MIN.
#   too bright - in most themes `dark` is a pale cream, pink or blue, close to
#                `lit`, which leaves nothing to shade with. There it stays as the
#                middle tone, and the shade is that colour pulled toward the open
#                sky above (`sky`, what lights an underside), at SHADE_MAX.
const SHADE_MIN := 0.50
const SHADE_MAX := 0.60
const SHADE_SKY := 0.60


static func as_drawn(c: Color) -> Color:
	return c.srgb_to_linear()


static func shades_of(lit: Color, dark: Color, sky: Color) -> Array:
	var l := _luma(lit)
	var d := _luma(dark)
	if d <= l * SHADE_MAX:
		var up := clampf((l * SHADE_MIN - d) / maxf(l - d, 0.01), 0.0, 1.0)
		var shade := dark.lerp(lit, up)
		return [_v3(shade), _v3(shade.lerp(lit, 0.5)), _v3(lit)]
	var c := dark.lerp(sky, SHADE_SKY)
	var k := l * SHADE_MAX / maxf(_luma(c), 0.01)
	var under := Color(minf(c.r * k, 1.0), minf(c.g * k, 1.0), minf(c.b * k, 1.0))
	return [_v3(under), _v3(dark.lerp(under, 0.3)), _v3(lit)]


# How far the 3D clouds are lifted toward `lit`, 0..LIFT_MAX (sky_volume.gdshaderinc
# vol_lift). A shaded underside is about half as bright as `lit`, so where the
# sky is itself half as bright as the clouds (theme p, levels 3 and 10: 1 to 2.0)
# the undersides vanish into it. Themes with a dark sky get nothing; nor does one
# whose clouds are darker than its sky (theme u), which reads by being dark.
# Ours, chosen by eye on levels 3, 10 and 17.
const LIFT_BELOW := 2.4
const LIFT_RATE := 0.8
const LIFT_MAX := 0.35


static func lift_for(lit: Color, sky: Color) -> float:
	var ratio := _luma(lit) / maxf(_luma(sky), 0.01)
	return 0.0 if ratio < 1.0 else clampf((LIFT_BELOW - ratio) * LIFT_RATE, 0.0, LIFT_MAX)


static func _v3(c: Color) -> Vector3:
	return Vector3(c.r, c.g, c.b)


static func _luma(c: Color) -> float:
	return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b


# The colours of a set of STRAIGHT-alpha cloud images:
#   lit   - mean of the brightest fifth of the cloud (alpha-weighted)
#   dark  - mean of the darkest third
#   cover - mean alpha (how much sky the theme's clouds cover)
# An opaque sheet is all "cloud", so its cover is fixed at the default.
static func palette_of(imgs: Array) -> Dictionary:
	var samples: Array = []          # [luma, weight, r, g, b]
	var a_sum := 0.0
	var n := 0
	var opaque := true
	for img in imgs:
		var has_a: bool = img.detect_alpha() != Image.ALPHA_NONE
		opaque = opaque and not has_a
		for y in range(0, img.get_height(), 4):
			for x in range(0, img.get_width(), 4):
				var c: Color = img.get_pixel(x, y)
				var w: float = c.a if has_a else 1.0
				a_sum += w
				n += 1
				if w > 0.2:
					samples.append([0.299 * c.r + 0.587 * c.g + 0.114 * c.b, w, c.r, c.g, c.b])
	if samples.size() < 16:
		return DEFAULT.duplicate()
	samples.sort_custom(func(p, q): return p[0] < q[0])
	var total := 0.0
	for s in samples:
		total += s[1]
	var dark := _band(samples, 0.0, total / 3.0)
	var lit := _band(samples, total * 0.8, total)
	return {"lit": lit, "dark": dark,
		"cover": DEFAULT["cover"] if opaque else a_sum / float(maxi(n, 1))}


# Weighted mean colour of the samples whose cumulative weight lies in [lo, hi).
static func _band(samples: Array, lo: float, hi: float) -> Color:
	var acc := Vector3.ZERO
	var wsum := 0.0
	var run := 0.0
	for s in samples:
		var w: float = s[1]
		if run + w > lo and run < hi:
			acc += Vector3(s[2], s[3], s[4]) * w
			wsum += w
		run += w
	if wsum <= 0.0:
		return Color(0.9, 0.9, 0.9)
	acc /= wsum
	return Color(acc.x, acc.y, acc.z)
