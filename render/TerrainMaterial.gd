extends RefCounted
#
# Builds the textured terrain material from the ORIGINAL game's ground art.
#
# tools/convert_landscape.py bakes BL320 into gamedata/landscape/terrain_<t>.png
# — a 272x1088 atlas of 256 tiles at 32x32, laid out in 34px cells with a 1px
# wrapped gutter. See docs/formats/landscape.md.
#
# We do NOT sample that atlas directly. The terrain shader needs one tile
# repeating once per cell, and sampling an atlas with fract() UVs spikes the
# mip level at every cell boundary, drawing a dark grid over the whole world.
# So each ground tile is lifted into its own small texture with repeat and
# mipmaps, and the shader just does texture(tex, grid_uv).
#
# Loaded with Image.load_from_file rather than load("res://..."), because
# gamedata/ is not part of Godot's import pipeline and is invisible to CLI runs
# (see CLAUDE.md).

const SHADER = preload("res://render/terrain.gdshader")
# Compile-time specialisations of SHADER, one per define set, shared by every
# material that asks for the same set (so one compile and one pipeline each).
static var _specialised := {}
const GlobeMeshScript = preload("res://render/GlobeMesh.gd")
const VfxLightsScript = preload("res://render/VfxLights.gd")
const GroundPlusScript = preload("res://render/GroundPlus.gd")

const DIR := "res://gamedata/landscape/"
const TILE := 32          # texels per tile edge
const CELL := 34          # atlas cell pitch: tile + 2 x gutter
const GUTTER := 1
const ATLAS_COLS := 8

# Ground tiles. These are read off the ENGINE's own case table, not chosen by
# eye — and the previous reading, which WAS chosen by eye, was one slot out.
#
# Rows 0, 6 and 8 are the only theme-coloured ground sets (terrain.json), but
# they are not eight interchangeable ground variants and they are not "one fill
# plus seven decals" either. Each is a colour variant of ONE marching-squares
# set belonging to the BUILD-PLACEMENT MARKER: `FUN_00474ba0` in D3DPopTB.exe
# tests a cell's four orthogonal neighbours against the pending footprint and
# picks a piece, falling back to the diagonals for the inside corners. Its case
# order names every slot (decoded in render/PlacementMarker.gd's header, and
# tabulated in docs/formats/landscape.md):
#
#   [0] two adjacent inside corners   [1] four inside corners
#   [2] two opposite edges            [3] three edges
#   [4] ONE inside corner             [5] one edge
#   [6] outside corner                [7] isolated ring
#
# The plain interior fill is slot [7] of the FOLLOWING row — tiles 15/63/79 —
# because the 16-case switch spans two atlas rows. So the ground fill was never
# in the row we were reading.
#
# Slot [4] is a fill with one corner overpainted, which is exactly why it
# survived four sessions of eyeballing: at 320x240 a 32-texel arc in one corner
# of one cell is a smudge, and only tiling it and hunting for the lattice shows
# it. Measured here on the converted atlas under theme 'c', tile 4 differs from
# tile 15 in 113 of 1024 texels and ALL 113 fall in a single quadrant; tile 0
# differs in 222 across two quadrants, tile 1 in 457 across four — the case
# order, recovered from the art alone.
#
# The check that settles it is compositional rather than a count: for all 29
# themes and all three variants, each marker piece's UNTOUCHED quadrants are
# bit-identical to the fill tile's, and the corner motif is bit-identical
# between the one-, two- and four-corner pieces. 1131 such comparisons, zero
# failures. The pieces are the fill with corners stamped on top.
#
# Note terrain.json's `theme_coloured_tiles` does NOT list 15/63/79 — it is
# derived from THEME_COLOURED_ROWS, which predates this and covers only rows
# 0/6/8. Measured, the fills do recolour per theme (29 distinct renderings
# across 29 themes, same as tiles 4/68), so the metadata undercounts; nothing
# consumes that key, so it is left for the converter to fix.
const GRASS_TILE := 15    # row 1 slot 7, the row-0 set's plain olive fill
const DIRT_TILE := 79     # row 9 slot 7, the same fill in bare earth brown
# Cliff material. Found by scoring every tile for low saturation, mid
# luminance, no transparent texels and low large-scale structure — tile 78 is
# the only plain stone that comes out. Outside the theme-coloured rows, so it
# is the same in every world, which is how the original works.
#
# UNAFFECTED by the marker correction above, and checked rather than assumed:
# 78 renders identically in all 29 converted themes (its neighbour 79 gives 29
# distinct renderings), and it shares no texel with 79 — 1024 of 1024 differ.
# It is ordinary stone art that happens to sit beside a marker fill, not a
# marker piece. Still a heuristic pick, so still the weakest of the three.
const ROCK_TILE := 78

# Sampled from the playthrough video (deep water and the shore band) — ONE
# theme's sea, hand-copied onto all thirty-six. Kept as the A/B reference
# (--gfx water=constants) and as the fallback when bigf0 is not converted; the
# real sea colour comes from bigf0's water band, see terrain.gdshader.
const WATER_DEEP := Color(0.055, 0.145, 0.235)
const WATER_SHALLOW := Color(0.125, 0.255, 0.345)

# --- bigf0, the original's own ground colour ---------------------------------
#
# tools/convert_bigfade.py writes bigfade_<x>.png (the whole 256x1152 texture)
# and bigfade.json (the axis constants, so they are not restated here). The
# shader samples it as bigf0[altitude + sea_row][flat_u]; see terrain.gdshader
# for why only the flat-lit column is read.
const BIGFADE_MANIFEST := DIR + "bigfade.json"
# Rows averaged along bigf0's altitude axis in the enhanced path. 5 covers the
# 1-3 row runs the art's dither actually uses without smearing the real bands,
# whose narrowest (theme 0's altitude 0..142 orange) is 143 rows wide.
const BIGFADE_TAPS := 5
# How much of the ground's shading comes from the ENGINE rather than from
# Godot's lights. 1.0 means the terrain is unlit, which is what the original
# does: there is no runtime directional light on its ground at all, only the
# per-cell sun already baked into bigf0's light column plus a per-vertex fade0
# row that is the identity on land (GlobeMesh's wave section).
#
# This was 0.85 — a 15% share left in ALBEDO so Godot's sun could still cast
# shadows and light the detail bump. That share WAS the double-lighting: the
# same surface shaded once by the engine and again by a sun the engine does not
# have. Below 1 is now only reachable by editing this constant, and the shader
# documents what it costs.
const ENGINE_SHADING := 1.0

# --- cliff0, the ground's third stage ----------------------------------------
#
# tools/convert_cliff.py writes cliff_<x>.png (128 wide x 64 tall, already
# resolved through the theme palette) and cliff.json. The shader applies it as
# cliff0[relief >> 2][bigf0 index]; see terrain.gdshader and
# docs/formats/landscape.md.
const CLIFF_MANIFEST := DIR + "cliff.json"


static func cliff_path(theme: String) -> String:
	return DIR + "cliff_%s.png" % theme


static func cliff_available(theme := "0") -> bool:
	return FileAccess.file_exists(cliff_path(theme))


# The cliff table's geometry and the engine constants it was built with, read
# from the manifest for the same reason bigfade_axes() reads its own: a
# converter change must not be able to disagree with the shader in silence.
static func cliff_axes() -> Dictionary:
	var axes := {"cols": 128.0, "rows": 64.0, "cliff_shift": 2.0}
	if not FileAccess.file_exists(CLIFF_MANIFEST):
		return axes
	var parsed = JSON.parse_string(
		FileAccess.get_file_as_string(CLIFF_MANIFEST))
	if typeof(parsed) != TYPE_DICTIONARY:
		return axes
	var size = parsed.get("size", null)
	if typeof(size) == TYPE_ARRAY and size.size() == 2:
		axes["cols"] = float(size[0])
		axes["rows"] = float(size[1])
	if parsed.has("cliff_shift"):
		axes["cliff_shift"] = float(parsed["cliff_shift"])
	return axes


# Hand the shader the world's relief field, and switch cliff0 on.
#
# One texel per sim cell, R8, NO mipmaps and NO sRGB: it is a value field, not a
# colour. The shader samples it at (cell_uv + 0.5)/size so texel centres land on
# integer cell coordinates, which turns the hardware's bilinear filter into the
# engine's own bilerp across the cell's four corners.
#
# Returns the texture it created, so the caller can push later edits into it
# with ImageTexture.update() instead of building a new one on every sculpt.
# Returns null when the material is not the cliff0-capable one (no cliff table
# converted, or --gfx ground_cliff=0).
static func set_relief(mat: ShaderMaterial, img: Image) -> ImageTexture:
	if mat == null or img == null:
		return null
	if mat.get_shader_parameter("cliff_tex") == null:
		return null
	var tex := ImageTexture.create_from_image(img)
	mat.set_shader_parameter("relief_tex", tex)
	mat.set_shader_parameter("relief_size", float(img.get_width()))
	mat.set_shader_parameter("use_cliff", true)
	return tex


# The dynamic-light field (sim/DynamicLights.gd), 128x128 R8 with 0..31 per
# cell. Unlike set_relief this does not depend on any converted table — the
# land branch's shade is arithmetic, not art — so the only gate is that the
# material really is the terrain shader.
static func set_dyn_light(mat: ShaderMaterial, img: Image) -> ImageTexture:
	if mat == null or img == null:
		return null
	if mat.shader == null:
		return null
	var tex := ImageTexture.create_from_image(img)
	mat.set_shader_parameter("dyn_light_tex", tex)
	mat.set_shader_parameter("dyn_light_size", float(img.get_width()))
	mat.set_shader_parameter("use_dyn_light", true)
	return tex


# The fog-of-war field (World.explored via GlobeMesh.fog_image): 128x128 R8,
# 32 on an explored cell and 0 on an unexplored one. Setting it re-specialises
# the shader with TERRAIN_FOG (see defines_for), so a level without fog never
# compiles the branch. Returns the texture for in-place updates.
static func set_fog(mat: ShaderMaterial, img: Image) -> ImageTexture:
	if mat == null or img == null or mat.shader == null:
		return null
	var tex := ImageTexture.create_from_image(img)
	mat.set_shader_parameter("fog_tex", tex)
	mat.set_shader_parameter("fog_size", float(img.get_width()))
	mat.set_shader_parameter("use_fog", true)
	mat.shader = specialised(defines_for(mat))
	return tex


# --- the lava crust (enhancement; the D3D build never draws it) ---------------
#
# docs/formats/landscape.md, alavaa. gamedata/landscape/lava_alpha.png is a
# 256x512 image of eight 128x128 phase tiles; alpha is AL0 block-15 opacity.
const LAVA_PATH := DIR + "lava_alpha.png"
const LAVA_BURN_MIN := 170       # quad flag 0x40000: any corner burn > 0xAA
# The clock is the INPUT-turn counter [0x89d184]: one per 83 ms deadline,
# whatever the game speed (0x43e871).
const LAVA_TURN_S := 0.083


static func lava_available() -> bool:
	return FileAccess.file_exists(LAVA_PATH)


# The cell flag 0x40000: any of the quad's four corner relief/burn bytes > 170.
static func lava_quad_flag(b0: int, b1: int, b2: int, b3: int) -> bool:
	return maxi(maxi(b0, b1), maxi(b2, b3)) > LAVA_BURN_MIN


# Origin of the phase tile for input turn T: (col = T & 1, row = (T >> 1) & 3).
static func lava_phase_origin(turn: int) -> Vector2i:
	return Vector2i(128 * (turn & 1), 128 * ((turn >> 1) & 3))


# The per-vertex swim at a corner cell, in texels (u from x, v from y).
static func lava_wobble(cx: int, cy: int, turn: int) -> Vector2:
	var t := turn & 63
	return Vector2(8.0 * sin(TAU * (float(cx) / 8.0 + t / 64.0)),
		8.0 * cos(TAU * (float(cy) / 8.0 + t / 64.0)))


# The crust's RGBA8 texture, or null if not converted.
static func lava_texture() -> ImageTexture:
	return _texture(LAVA_PATH, Image.FORMAT_RGBA8, false)


static func bigfade_path(theme: String) -> String:
	return DIR + "bigfade_%s.png" % theme


static func bigfade_available(theme := "0") -> bool:
	return FileAccess.file_exists(bigfade_path(theme))


# The axis constants bigf0 was converted with. Read from the manifest rather
# than hardcoded, so a converter change cannot silently disagree with the
# shader. Falls back to the documented values if the manifest is missing.
static func bigfade_axes() -> Dictionary:
	var axes := {"sea_row": 140.0, "flat_u": 64.0, "cols": 256.0,
		"rows": 1152.0, "max_alt": 1024.0}
	if not FileAccess.file_exists(BIGFADE_MANIFEST):
		return axes
	var parsed = JSON.parse_string(
		FileAccess.get_file_as_string(BIGFADE_MANIFEST))
	if typeof(parsed) != TYPE_DICTIONARY:
		return axes
	if parsed.has("sea_row"):
		axes["sea_row"] = float(parsed["sea_row"])
	if parsed.has("flat_u"):
		axes["flat_u"] = float(parsed["flat_u"])
	if parsed.has("max_alt"):
		axes["max_alt"] = float(parsed["max_alt"])
	var size = parsed.get("size", null)
	if typeof(size) == TYPE_ARRAY and size.size() == 2:
		axes["cols"] = float(size[0])
		axes["rows"] = float(size[1])
	return axes


# Which of terrain.gdshader's build-time specialisations a finished material
# qualifies for, read off the uniforms build() actually set — so the defines
# can never claim a path the material is not on. See the shader's header for
# what each one compiles out and why the output is unchanged.
# (Ported from aa8a46d, 2026-10-05: uniform toggles skip work at runtime but
# leave the compiled shader and its register allocation as they were.)
static func defines_for(mat: ShaderMaterial) -> PackedStringArray:
	var d := PackedStringArray()
	var bigfade: bool = mat.get_shader_parameter("use_bigfade") == true
	# tint_strength is never moved off its default 1.0 by any caller.
	if bigfade and mat.get_shader_parameter("use_disp") == true:
		d.append("TERRAIN_ENGINE_GROUND")
	# Unlit needs EVERY fragment engine-shaded: bigf0 ground, bigf0 sea, and
	# no share handed back to Godot's lights.
	if bigfade and mat.get_shader_parameter("water_bigfade") == true \
			and is_equal_approx(float(mat.get_shader_parameter("engine_shading")), 1.0):
		# The High quality look (OURS, Settings.quality) lights the ground for
		# real instead: recorded on the material by Main._apply_ground_look.
		var hq: bool = mat.get_shader_parameter("hq_lit") == true
		d.append("TERRAIN_HQ" if hq else "TERRAIN_UNLIT")
		if hq and mat.get_shader_parameter("hq_rays") == true:
			d.append("HQ_RAYS")            # its sun shadows are traced (render/SunRays.gd)
		# Cast shadows on the unlit ground (OURS, Settings.shadows): recorded
		# on the material by Main._apply_ground_look like ground_scars.
		if not hq and mat.get_shader_parameter("ground_shadows") == true:
			d.append("TERRAIN_SHADOWS")
	if mat.get_shader_parameter("use_fog") == true:
		d.append("TERRAIN_FOG")
	# Smooth footprint wear (OURS, Settings.footprint_soft): recorded on the
	# material by Main._bind_footprints; Faithful compiles none of it.
	if mat.get_shader_parameter("foot_soft") == true:
		d.append("TERRAIN_FOOT_SOFT")
	if mat.get_shader_parameter("use_lava") == true:
		d.append("TERRAIN_LAVA")
	# Not a real uniform of the base shader: build() records the choice on the
	# material so this reads it back like every other one.
	if mat.get_shader_parameter("water_stylised") == true:
		d.append("TERRAIN_WATER_STYLISED")
		if mat.get_shader_parameter("sea_light_on") == true:
			d.append("TERRAIN_SEA_LIGHT")
	if mat.get_shader_parameter("coast_stylised") == true:
		d.append("TERRAIN_COAST_STYLISED")
	# Settings.shore_waves "surf": only ever alongside the stylised sea.
	if mat.get_shader_parameter("water_stylised") == true \
			and mat.get_shader_parameter("shore_surf") == true:
		d.append("TERRAIN_SHORE_SURF")
	# The second ground pass (OURS, render/GroundPlus.gd): one define per look
	# key that is on, from the `ground_plus` bit mask GroundPlus.apply records.
	var gp = mat.get_shader_parameter("ground_plus")
	if gp != null and int(gp) != 0:
		d.append_array(GroundPlusScript.defines_of(int(gp)))
	# The ground look (OURS): set by Main._apply_ground_look when any ground
	# look key has a reader on, whatever the sea and coast choice. Its
	# exploration knobs compile only when a `--tu gfx_*` override asks.
	if mat.get_shader_parameter("ground_look") == true:
		d.append("TERRAIN_GROUND_FX")
		if mat.get_shader_parameter("ground_look_dev") == true:
			d.append("TERRAIN_GROUND_DEV")
		# The spell scar field (OURS, Settings.ground_scars): its reader lives in
		# the ground pass, so it compiles only inside TERRAIN_GROUND_FX.
		if mat.get_shader_parameter("ground_scars") == true:
			d.append("TERRAIN_SCARS")
	# The spell light field (OURS, Settings.vfx_lights): recorded on the
	# material by Main._apply_ground_look like ground_look. Registers the
	# global uniforms the include declares before the shader can compile.
	if mat.get_shader_parameter("vfx_lights") == true:
		VfxLightsScript.ensure_globals()
		d.append("TERRAIN_VFX_LIGHTS")
	return d


# THE STYLISED COAST'S PER-THEME SAND (OURS), from the theme's own bigf0 so no
# theme's shore is repainted: Inferno's coast keeps its pinkish ash, level 1's
# its tan. Read at the flat light column (GlobeMesh.LIGHT_FLAT) averaged over
# rows 160..229 — the land row base (150) plus the low altitudes a beach spans,
# widened by the band disp0's grain moves a low cell's row across. Every derived
# colour keeps that mean's HUE; only value and saturation move:
#   dry  value x1.06, saturation x0.88: sun-bleached. The shader uses its
#        CHROMA, rescaled to each point's own brightness, as the sand tint.
#   wet  value x0.72, saturation x1.15: the darker, richer strip the sea wets,
#        applied as the per-channel gain wet / dry, so on rock at a cliff
#        foot it darkens the rock rather than painting it sand.
# Returned as LINEAR shader uniforms, plus the sRGB Colors (tests, docs).
static func stylised_coast_tints(img: Image) -> Dictionary:
	var sum := Vector3.ZERO
	var count := 0
	var col := clampi(GlobeMeshScript.LIGHT_FLAT, 0, img.get_width() - 1)
	for r in range(160, mini(230, img.get_height())):
		var c := img.get_pixel(col, r)
		sum += Vector3(c.r, c.g, c.b)
		count += 1
	var m: Vector3 = sum / maxf(1.0, float(count))
	var low := Color(m.x, m.y, m.z)
	var dry := Color.from_hsv(low.h, clampf(low.s * 0.88, 0.0, 1.0),
		clampf(low.v * 1.06, 0.0, 1.0))
	var wet := Color.from_hsv(low.h, clampf(low.s * 1.15, 0.0, 1.0),
		clampf(low.v * 0.72, 0.0, 1.0))
	return {
		"coast_dry_rgb": _lin(dry),
		"coast_wet_gain": _ratio(_lin(wet), _lin(dry)),
		"low_srgb": low, "dry_srgb": dry, "wet_srgb": wet,
	}


# THE STYLISED SEA'S PER-THEME TINTS (OURS), derived from the theme's own bigf0
# open-sea colour so no theme's water is repainted: Inferno's orange sea stays
# orange, level 1's teal stays teal. Read at the flat-sea light column (128,
# GlobeMesh.LIGHT_FLAT) averaged over rows 35..115 — the band disp0's +/-40-row
# grain moves the open-sea row (75) across, so this is the sea's MEAN colour.
#   shallow  value x1.5, saturation x0.92, hue turned 8 degrees toward green
#            (120): blue goes turquoise, orange goes warmer — never the other
#            hue family.
#   deep     value x0.82: the far offshore deepening.
#   foam     the shallow colour 75% of the way to white.
#   sky      foam blended half-way to a pale neutral: the grazing-angle tint.
# Gains are LINEAR ratios to the mean, so the shader multiplies the per-fragment
# bigf0 colour (grain included) by them. Returned keys are shader uniforms, plus
# "sea_srgb" etc. (sRGB Colors) for tests and the docs.
static func stylised_sea_tints(img: Image) -> Dictionary:
	var sum := Vector3.ZERO
	var count := 0
	var col := clampi(GlobeMeshScript.LIGHT_FLAT, 0, img.get_width() - 1)
	for r in range(35, mini(116, img.get_height())):
		var c := img.get_pixel(col, r)
		sum += Vector3(c.r, c.g, c.b)
		count += 1
	var m: Vector3 = sum / maxf(1.0, float(count))
	var sea := Color(m.x, m.y, m.z)
	var h := sea.h
	var toward := 1.0 / 3.0                    # 120 degrees
	var dh := toward - h
	if dh > 0.5:
		dh -= 1.0
	elif dh < -0.5:
		dh += 1.0
	var shallow := Color.from_hsv(fposmod(h + signf(dh) * minf(absf(dh), 8.0 / 360.0), 1.0),
		clampf(sea.s * 0.92, 0.0, 1.0), clampf(sea.v * 1.5, 0.0, 1.0))
	var deep := Color.from_hsv(h, sea.s, clampf(sea.v * 0.82, 0.0, 1.0))
	var foam := shallow.lerp(Color(1, 1, 1), 0.75)
	var sky := foam.lerp(Color(0.72, 0.76, 0.8), 0.5)
	var lin_sea := _lin(sea)
	return {
		"sea_mean_rgb": lin_sea,
		"sea_shallow_gain": _ratio(_lin(shallow), lin_sea),
		"sea_deep_gain": _ratio(_lin(deep), lin_sea),
		"sea_foam_rgb": _lin(foam),
		"sea_sky_rgb": _lin(sky),
		"sea_srgb": sea, "shallow_srgb": shallow, "deep_srgb": deep,
		"foam_srgb": foam,
	}


static func _lin(c: Color) -> Vector3:
	var l := c.srgb_to_linear()
	return Vector3(l.r, l.g, l.b)


# Per-channel ratio; a near-black channel (Inferno's blue) keeps gain 1 rather
# than blowing up a 0.5/255 value into a visible tint.
static func _ratio(a: Vector3, b: Vector3) -> Vector3:
	var out := Vector3.ONE
	for i in range(3):
		if b[i] > 0.002:
			out[i] = clampf(a[i] / b[i], 0.0, 6.0)
	return out


# SHADER with `defines` injected straight after its shader_type line. The
# preprocessor runs on the text, so a runtime Shader built this way needs no
# import step and works in CLI runs like the preloaded one.
static func specialised(defines: PackedStringArray) -> Shader:
	if defines.is_empty():
		return SHADER
	var key := ",".join(defines)
	if _specialised.has(key):
		return _specialised[key]
	var code: String = SHADER.code
	var head := "shader_type spatial;"
	var at := code.find(head) + head.length()
	var inject := ""
	for name in defines:
		inject += "\n#define " + name
	var sh := Shader.new()
	sh.code = code.substr(0, at) + inject + code.substr(at)
	_specialised[key] = sh
	return sh


# THE GROUND'S CAST SHADOWS AS THEIR OWN PASS (OURS, Settings.shadows). Lighting
# the big ground shader to receive them costs 6-7 ms a frame at 720p on an M1,
# nearly all of it Godot's lit path round our own code, not the shadow map. This
# is the same file with TERRAIN_SHADOW_PASS: the same vertices, a few lines of
# fragment, multiplied over the unshaded ground.
const SHADOW_PASS_KEYS := ["curve_k", "curve_focus", "curve_right_w", "curve_fwd_w",
	"curve_sinp", "curve_cosp", "region_on", "region_t", "region_a_quad", "region_a_p",
	"region_b_quad", "region_b_p", "water_turn", "water_wave", "sea_sink", "sea_sink_min",
	"sea_sink_ramp", "sink_dist_tex"]


static func shadow_pass_for(mat: ShaderMaterial) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = specialised(PackedStringArray(["TERRAIN_SHADOW_PASS"]))
	sm.render_priority = Material.RENDER_PRIORITY_MIN      # before every other blended mark
	for u in sm.shader.get_shader_uniform_list():
		var v = mat.get_shader_parameter(u["name"])
		if v != null:
			sm.set_shader_parameter(u["name"], v)
	return sm


# What moves from frame to frame (the drop, the drawn region, the wave).
static func sync_shadow_pass(mat: ShaderMaterial) -> void:
	var sp := mat.next_pass as ShaderMaterial
	if sp == null:
		return
	for k in SHADOW_PASS_KEYS:
		var v = mat.get_shader_parameter(k)
		if v != null and sp.get_shader_parameter(k) != v:
			sp.set_shader_parameter(k, v)


static func atlas_path(theme: String) -> String:
	return DIR + "terrain_%s.png" % theme


static func available(theme := "0") -> bool:
	return FileAccess.file_exists(atlas_path(theme))


# One 32x32 tile as a standalone repeating, mipmapped texture.
static func tile_texture(atlas: Image, n: int) -> ImageTexture:
	var ox := (n % ATLAS_COLS) * CELL + GUTTER
	var oy := (n / ATLAS_COLS) * CELL + GUTTER
	var sub := atlas.get_region(Rect2i(ox, oy, TILE, TILE))
	# Ground is opaque. Dropping alpha also drops the atlas's transparent
	# index-0 texels, which would otherwise show as holes in the terrain.
	sub.convert(Image.FORMAT_RGB8)
	sub.generate_mipmaps()
	return ImageTexture.create_from_image(sub)


# The textured terrain material, or null if the assets have not been converted
# — callers fall back to the vertex-colour StandardMaterial.
# A gamedata PNG as a repeating, mipmapped texture, or null if absent.
# `mips` is false for lookup textures like bigf0: the shader samples them at a
# computed coordinate rather than across a surface, so there is no footprint to
# choose a mip level from, and the sampler hint does not ask for one.
static func _texture(path: String, fmt: int, mips := true) -> ImageTexture:
	if not FileAccess.file_exists(path):
		return null
	var img := Image.load_from_file(path)
	if img == null:
		return null
	img.convert(fmt)
	if mips:
		img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


# Enhanced materials, or null if they have not been generated.
static func _hi(theme: String, n: int, kind: String) -> ImageTexture:
	var p := DIR + "hi_%s_%d_%s.png" % [theme, n, kind]
	if not FileAccess.file_exists(p):
		return null
	var img := Image.load_from_file(p)
	if img == null:
		return null
	img.convert(Image.FORMAT_RGB8)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func build(theme := "0", detail := true, scale := 3.0,
		quality := "enhanced", ground_colour := "ramp",
		alt_scale := 1.0, light_u := 0.0,
		ground_grain := "bl320", ground_recon := true,
		ground_lattice := 16.0, ground_cliff := false,
		water := "bigfade", water_wave := true, lava := false,
		water_style := "original", coast_style := "original",
		shore_waves := "lapping") -> ShaderMaterial:
	var path := atlas_path(theme)
	if not FileAccess.file_exists(path):
		push_warning("No landscape atlas at %s — run tools/convert_landscape.py"
			% path)
		return null
	var atlas := Image.load_from_file(path)
	if atlas == null:
		push_warning("Could not read landscape atlas " + path)
		return null

	var mat := ShaderMaterial.new()
	mat.shader = SHADER
	# Which projection the mesh was built for. Flat also enables the engine's
	# per-view curvature: Main drives curve_k/curve_focus from the camera every
	# update (they are focus-relative, so they cannot be set-and-forgotten here).
	mat.set_shader_parameter("flat_world", GlobeMeshScript.flat)
	var g_hi := _hi(theme, GRASS_TILE, "albedo") if quality == "enhanced" else null
	var d_hi := _hi(theme, DIRT_TILE, "albedo") if quality == "enhanced" else null
	var r_hi := _hi(theme, ROCK_TILE, "albedo") if quality == "enhanced" else null
	var r_nrm := _hi(theme, ROCK_TILE, "normal") if quality == "enhanced" else null
	var g_nrm := _hi(theme, GRASS_TILE, "normal") if quality == "enhanced" else null
	var d_nrm := _hi(theme, DIRT_TILE, "normal") if quality == "enhanced" else null
	var enhanced := g_hi != null and d_hi != null and g_nrm != null and d_nrm != null
	if quality == "enhanced" and not enhanced:
		push_warning("No enhanced textures for theme %s — run tools/enhance_textures.py"
			% theme)
	mat.set_shader_parameter("grass_tex",
		g_hi if enhanced else tile_texture(atlas, GRASS_TILE))
	mat.set_shader_parameter("dirt_tex",
		d_hi if enhanced else tile_texture(atlas, DIRT_TILE))
	mat.set_shader_parameter("rock_tex",
		r_hi if (enhanced and r_hi != null) else tile_texture(atlas, ROCK_TILE))
	if enhanced and r_nrm != null:
		mat.set_shader_parameter("rock_nrm", r_nrm)
	if enhanced:
		mat.set_shader_parameter("grass_nrm", g_nrm)
		mat.set_shader_parameter("dirt_nrm", d_nrm)
	mat.set_shader_parameter("use_normal_map", enhanced)
	mat.set_shader_parameter("tiles_per_cell", scale)
	# watdisp, the sea's wave. A LOOKUP TABLE, not a surface texture: the shader
	# addresses it as the engine does — one flat 65,536-entry array indexed by a
	# computed cell offset — so NO mipmaps (there is no footprint to pick a level
	# from) and the shader samples it with filter_nearest.
	#
	# NOT gated on `detail`. The wave is the engine's own sea surface, not an
	# enhancement of ours: the original animates it in every build, so
	# preset=faithful must have it. --gfx water_wave=0 is the verification hook
	# that pins the sea flat, which is what tools/verify_water_colour.sh needs to
	# measure the bigf0 row on its own.
	var wd := _texture(DIR + "water_disp.png", Image.FORMAT_RGB8, false)
	if wd != null:
		mat.set_shader_parameter("water_disp", wd)
	mat.set_shader_parameter("water_wave", wd != null and water_wave)
	# The engine's own constants, forwarded from GlobeMesh so the shader cannot
	# carry a second, drifting copy of the decode.
	mat.set_shader_parameter("wave_cell_step", float(GlobeMeshScript.WAVE_CELL_STEP))
	mat.set_shader_parameter("wave_field", float(GlobeMeshScript.WAVE_FIELD))
	mat.set_shader_parameter("wave_scroll", float(GlobeMeshScript.WAVE_SCROLL))
	mat.set_shader_parameter("wave_phase", float(GlobeMeshScript.WAVE_PHASE))
	mat.set_shader_parameter("wave_shade_min", float(GlobeMeshScript.WAVE_SHADE_MIN))
	mat.set_shader_parameter("wave_shade_max", float(GlobeMeshScript.WAVE_SHADE_MAX))
	mat.set_shader_parameter("fade_identity", float(GlobeMeshScript.FADE_IDENTITY))
	mat.set_shader_parameter("land_shade", float(GlobeMeshScript.LAND_SHADE))
	# The wave's `s >> 3` is in RAW altitude units, like every other altitude.
	mat.set_shader_parameter("wave_alt_wu",
		GlobeMeshScript.alt_to_world_height(1))
	mat.set_shader_parameter("water_turn", 0.0)
	mat.set_shader_parameter("water_deep", WATER_DEEP)
	mat.set_shader_parameter("water_shallow", WATER_SHALLOW)
	# The sea's colour comes from bigf0's own water band (row base 75) unless
	# asked otherwise. The shader ignores this when bigf0 is not bound, so
	# --gfx ground_colour=ramp still gets the constants.
	mat.set_shader_parameter("water_bigfade", water == "bigfade")
	# Must agree with the mesh, which is the only producer of UV2.y.
	mat.set_shader_parameter("shore_class", GlobeMeshScript.SHORE_CLASS)
	# Enhancements. Off leaves the 1998 reading: one tile per cell, flat-shaded.
	mat.set_shader_parameter("detail_vary", detail)
	mat.set_shader_parameter("detail_stochastic", detail)
	mat.set_shader_parameter("detail_bump", detail)

	# Ground colour source. bigf0 is the game's own; the vertex-colour ramp is
	# the stand-in we matched by eye before it was decoded.
	var bigfade: ImageTexture = null
	if ground_colour == "bigfade":
		bigfade = _texture(bigfade_path(theme), Image.FORMAT_RGB8, false)
		if bigfade == null:
			push_warning(("No bigf0 texture for theme %s — run "
				+ "tools/convert_bigfade.py; falling back to the ramp") % theme)
	if bigfade != null:
		var axes := bigfade_axes()
		mat.set_shader_parameter("bigfade_tex", bigfade)
		mat.set_shader_parameter("bigfade_cols", axes["cols"])
		mat.set_shader_parameter("bigfade_rows", axes["rows"])
		# NOT from the manifest. Its sea_row (140) and flat_u (64) describe the
		# TEXTURE's layout — where the beach line is painted, and the column the
		# MINIMAP samples. The 3D terrain renderer uses different constants, read
		# from D3DPopTB.exe: row = alt + 150 on land clamped to 1022, and a
		# per-cell light column. Feeding the layout constants to the shader is what
		# made our ground pale, so its engine-derived defaults stand.
		#
		# light_u >= 0 pins the column for A/B work (--gfx ground_light); -1 means
		# "use the per-cell light the mesh baked into COLOR.a".
		mat.set_shader_parameter("bigfade_flat_u",
			light_u if light_u > 0.0 else -1.0)
		# The two row bases, set explicitly rather than left to the shader's
		# defaults, so the mesh (which decides WHICH of them a vertex gets) and
		# the shader (which applies it) cannot drift apart. Both are the engine's:
		# 0x4be8fc and 0x4be8ea.
		mat.set_shader_parameter("bigfade_sea_row",
			float(GlobeMeshScript.LAND_ROW))
		mat.set_shader_parameter("bigfade_open_sea_row",
			float(GlobeMeshScript.OPEN_SEA_ROW))
		# disp0: the original's actual ground grain (see terrain.gdshader).
		# Per theme, like everything else the theme letter selects.
		# mips TRUE: disp0 is surface detail, not a lookup table.
		# RG8, not R8: red is the +128-biased signed field, GREEN is the engine's
		# baked diagonal difference. Two shader taps 1/256 apart cannot stand in
		# for it — that offset is 2^-mip texels, so the difference shrinks 2x per
		# mip level on top of the mip's own smoothing.
		var disp := _texture(DIR + "disp0_%s.png" % theme, Image.FORMAT_RG8, true)
		if disp != null:
			mat.set_shader_parameter("disp_tex", disp)
		mat.set_shader_parameter("use_disp", disp != null and ground_grain == "disp0")
		mat.set_shader_parameter("use_disp_recon", ground_recon)
		mat.set_shader_parameter("disp_lattice", maxf(ground_lattice, 1.0))
		mat.set_shader_parameter("engine_shading", ENGINE_SHADING)
		mat.set_shader_parameter("bigfade_max_alt", axes["max_alt"])
		mat.set_shader_parameter("bigfade_alt_scale", alt_scale)
		# The shader turns the vertex position back into a Populous altitude,
		# so it needs the same constants the mesh was built with: |vertex| vs
		# RADIUS on the sphere, plain height on the flat world (4.0 wu at full
		# altitude — the engine's 256-units-per-cell ratio, see GlobeMesh).
		mat.set_shader_parameter("globe_radius", GlobeMeshScript.RADIUS)
		mat.set_shader_parameter("globe_height", GlobeMeshScript.height_wu())
		# bigf0 is dithered down its altitude axis. "original" reads one row,
		# dither and all; "enhanced" low-passes it, which is how a dithered
		# signal is reconstructed at higher resolution than it was authored
		# for — see terrain.gdshader. faithful sets quality=original, so it
		# gets the literal rows without needing its own switch.
		mat.set_shader_parameter("bigfade_taps",
			BIGFADE_TAPS if quality == "enhanced" else 1)

		# cliff0. The remap is index -> index, so it runs BEFORE the palette:
		# the shader needs bigf0's raw index, which lives in the alpha channel
		# of the same PNG. Bound as its OWN ImageTexture rather than the same
		# object under two uniforms, because one uniform is source_color and the
		# other must not be — keeping them separate leaves no room for an sRGB
		# view to be shared between them.
		#
		# FORMAT_RGBA8 on this one, note: the colour tap above converts to RGB8
		# and would drop the index outright.
		var cliff: ImageTexture = null
		var big_idx: ImageTexture = null
		if ground_cliff:
			cliff = _texture(cliff_path(theme), Image.FORMAT_RGB8, false)
			big_idx = _texture(bigfade_path(theme), Image.FORMAT_RGBA8, false)
			if cliff == null:
				push_warning(("No cliff0 table for theme %s — run "
					+ "tools/convert_cliff.py; slopes will keep bigf0's own "
					+ "colour") % theme)
		if cliff != null and big_idx != null:
			var caxes := cliff_axes()
			mat.set_shader_parameter("cliff_tex", cliff)
			mat.set_shader_parameter("bigfade_idx", big_idx)
			mat.set_shader_parameter("cliff_cols", caxes["cols"])
			mat.set_shader_parameter("cliff_rows", caxes["rows"])
			mat.set_shader_parameter("cliff_shift",
				pow(2.0, caxes["cliff_shift"]))
		# FOOTSTEPS (render/Footprints.gd): a worn texel's palette index goes
		# through fade0 row 32 + level, so the shader needs the index chain —
		# bigf0's index, cliff0's OUTPUT index (alpha of cliff_<x>.png, which the
		# RGB8 colour tap above drops, hence a second binding) — and the fade
		# table itself, resolved through the palette by convert_landscape.py.
		# use_foot stays false until Main hands over the level map.
		var fade := _texture(DIR + "fade_%s.png" % theme, Image.FORMAT_RGB8, false)
		if fade != null:
			if big_idx == null:
				big_idx = _texture(bigfade_path(theme), Image.FORMAT_RGBA8, false)
				mat.set_shader_parameter("bigfade_idx", big_idx)
			mat.set_shader_parameter("fade_tex", fade)
			var cidx := _texture(cliff_path(theme), Image.FORMAT_RGBA8, false)
			if cidx != null:
				mat.set_shader_parameter("cliff_idx", cidx)
		else:
			push_warning("No fade0 table for theme %s — footsteps will not draw "
				% theme + "(tools/convert_landscape.py)")
		mat.set_shader_parameter("use_foot", false)
		# relief_tex is the WORLD's, not the theme's: Main calls set_relief()
		# once the world exists and again whenever the terrain is deformed.
		# use_cliff stays false until then — without a relief field every cell
		# would read as row 0 and the remap would be a no-op anyway.
		mat.set_shader_parameter("use_cliff", false)
		# The crust needs cliff0's relief field for its burn test, so it only
		# arms when cliff tables exist (use_cliff gates it again at runtime).
		if lava and ground_cliff and cliff != null:
			var lt := lava_texture()
			if lt != null:
				mat.set_shader_parameter("lava_tex", lt)
				mat.set_shader_parameter("use_lava", true)
	mat.set_shader_parameter("use_bigfade", bigfade != null)
	# The Ascension stylised sea (OURS). Only on the engine-coloured sea: it is
	# built from bigf0's own open-sea colour, so with no bigf0 there is nothing
	# to build it from. "modern" (another treatment) draws "original" here.
	var stylised: bool = water_style == "stylised" and bigfade != null \
		and water == "bigfade"
	mat.set_shader_parameter("water_stylised", stylised)
	# The shore's waves (OURS, Settings.shore_waves): "surf" compiles
	# shore_surf.gdshaderinc in place of the stylised sea's lapping line.
	mat.set_shader_parameter("shore_surf", stylised and shore_waves == "surf")
	if stylised:
		var tints := stylised_sea_tints(bigfade.get_image())
		for k in tints:
			mat.set_shader_parameter(k, tints[k])
	# The Ascension stylised coast (OURS). Built from bigf0's own low ground, so
	# it needs bigf0 too. Over ANY sea: the beach and the wet strip are the
	# land's; the smoothed waterline and the swash that wets the sand belong to
	# the stylised sea and compile only alongside it (coast_stylised.gdshaderinc).
	var coast: bool = coast_style == "stylised" and bigfade != null
	mat.set_shader_parameter("coast_stylised", coast)
	if coast:
		var ct := stylised_coast_tints(bigfade.get_image())
		for k in ct:
			if not (ct[k] is Color):
				mat.set_shader_parameter(k, ct[k])
	mat.shader = specialised(defines_for(mat))

	print(("Terrain: %s from %s (tiles %d/%d), scale=%.2f, detail=%s, colour=%s, "
		+ "water=%s, wave=%s, lighting=%s")
		% ["ENHANCED" if enhanced else "original", path.get_file(),
			GRASS_TILE, DIRT_TILE, scale, detail,
			("bigf0 %s" % theme) if bigfade != null else "ramp",
			("bigf0 rows %d/%d" % [GlobeMeshScript.OPEN_SEA_ROW,
				GlobeMeshScript.LAND_ROW]) if (bigfade != null and water == "bigfade")
				else "constants",
			"watdisp" if (wd != null and water_wave) else "off",
			"engine (unlit)" if bigfade != null else "godot lights (ramp)"])
	return mat
