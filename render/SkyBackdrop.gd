extends RefCounted
#
# THE SKY, BYTE-DECODED (2026-08-02).
#
# The original's sky is not a dome, a skybox or a gradient. It is a SCREEN-SPACE
# BACKDROP painted into the top `horizon_row` rows of the viewport before the
# terrain overdraws it, and the clouds in it are a 512x512 sheet mapped through
# a perspective CEILING PLANE — the same trick as a Doom floor, run upside down.
#
# Everything here is the engine's own arithmetic. Addresses are popTB.exe (the
# software renderer, whose plain integer x86 is the readable witness) unless
# marked D3D = D3DPopTB.exe.
#
# THE BAND
#   0x494280 is the sky entry point. Called with 1 or 2 it fills the first
#   `DAT_00884c19` BYTES of the backbuffer with the flat colour byte at
#   0x8853ca (`rep stosd` at 0x4942ef); called with 0 it hands off to the cloud
#   renderer at 0x4dc0e0. 0x450240 computes that byte count as
#     clamp(horizon_row, 0, screen_h) * stride
#   so horizon_row is a ROW COUNT, nothing geometric. It comes from VCONFIG0
#   +0x2e, per view and per resolution mode (gamedata/camera.json), and it is
#   eased through zoom transitions like every other view field (0x417780).
#   The D3D build agrees exactly: 0x517630 reads horizon_row into 0xa69174 and
#   emits a screen-space quad (0,0)-(width, horizon_row) at 0x5dd338..0x5dd3a8.
#
# THE CLOUD PLANE (0x4dc0e0 setup, 0x4dcc30 rasteriser)
#   The band is mapped onto a REFERENCE 640x200 sky viewport, whatever the real
#   resolution: 0x4dc1f6 stores (640<<16)/drawn_width and 0x4dc211 stores
#   (200<<16)/horizon_rows as 16.16 scales, and 0x4dc1ea puts the projection
#   centre at x = left + (width-left)/2, y = 0 (the top of the screen, not the
#   middle of the band). In those reference units, for a pixel (a, b) with a
#   measured from the centre column and b down from row 0:
#
#     d = b - a*a/4096                 (0x4dcca4: `sub eax, (ax*ax)>>12` — the
#                                       DOME: the horizon bows down 25 of 200
#                                       rows at the screen edge)
#     p = Z / (Z - d),  Z = 269        (0x4dc21e: (200 * 0x15999) >> 16, i.e.
#                                       200 * 1.35 — the plane's vanishing line
#                                       sits 1.345x horizon_row down the frame,
#                                       BELOW the painted band, which is why the
#                                       clouds compress but never degenerate)
#     lateral = a * p / 2              (0x4dccc7: `(a * p) >> 1`)
#     forward = p * 256                (0x4dccd6: `p << 8`)
#     u = ox + lateral*cos + forward*sin
#     v = oy - lateral*sin + forward*cos
#
#   and the texel is `sheet[(v>>16) & 511][(u>>16) & 511]` — u/v are 16.16 with
#   one unit per texel, wrapped into the 512x512 sheet (mask 0x3fe00 at
#   0x4dce3d). At the top row that spans 320 texels across the screen; by the
#   bottom of the band it spans ~914. The clouds are MEANT to be huge.
#
# THE SCROLL (0x4dc710, applied at 0x4dc850)
#   The sky keeps its own bearing, and it advances by HALF the camera's angular
#   delta each frame (0x4dc7f4: `state[3] += d_angle >> 1`, angles in 2048ths of
#   a turn). Camera translation is rotated into that frame and accumulated
#   (0x4dc7b4/0x4dc7d8 against the sin table at 0x5ac6a0, cos = &sin[512]), then
#   read out shifted left 9 into the 16.16 texture origin — so 1 texel per 128
#   world units, i.e. 4 texels per grid cell, and the 512-texel sheet covers the
#   whole 128-cell torus exactly once.
#
# WHICH ART
#   Software: data/sky0-<x>.dat, 512x512, one byte per texel, +0x70 added at
#   load (0x4513ed) so the bytes index palette entries 112..127 — 16 colours.
#   D3D: three PNGs per theme, loaded at 0x42a140 into the handles set up by
#   D3D_InitSky (0x4b60d0): `DSky0-<x>1.PNG` and `Dsky0-<x>2.PNG` are 512x512
#   RGBA cloud layers, `Dsky0-<x>b.PNG` is a 128x128 base gradient stretched
#   over the whole band. 0x524a30 picks the sky mode: 0 = base only, 1 = one
#   opaque cloud layer and no base, 2 = base + both layers alpha-blended, the
#   second sampled at 0xc0/0x100 = 0.75x the plane's vertical parameter
#   (0x517420's `(y * param_2) >> 8`) so it parallaxes against the first.
#
# NOT SHADED. The rasteriser writes the texel straight to the framebuffer; the
# only remap is the global fade table during screen transitions (0x4dce0e). A
# sky pixel's colour is its palette colour, exactly — the same exact oracle the
# sprites gave us.
#
# NOTHING UNDECODED HERE: data/skylens.dat is a 81x26 grid of 16.16 (lateral,
# forward) pairs that the D3D build loads INSTEAD of computing the field
# (0x524a30 -> 0x525f80 -> 0xd01140, rotated into place by 0x523720 with the
# same <<9 scale). Its rows are iso-depth curves — a resampling of the same
# field, made OFFLINE: the D3D build reads the file as is (its only two
# references, 0x523734 / 0x524b03) and popTB never touches it, so popTB's art
# uses the analytic form below, which is its decoded field. The D3D lens is
# built (rendering.md "The D3D sky", oracle sky_lens; render_ui_r1.md 7).


# The reference sky viewport the band is always mapped onto: 0x2800000 = 640<<16
# and 0xc80000 = 200<<16 (popTB.exe 0x4dc1f6 / 0x4dc211).
const REF_W := 640.0
const REF_H := 200.0
# The plane distance: (200 * 0x15999) >> 16 at 0x4dc21e.
const PLANE_Z := 269.0
# The dome term's shift: `(a*a) >> 12`.
const DOME_DIV := 4096.0
# `(a * p) >> 1` and `p << 8`.
const LATERAL := 0.5
const FORWARD := 256.0
# sky0-<x>.dat and the D3D cloud layers are all 512x512.
const SHEET := 512.0
# Engine angles: 2048 to the turn (the masks are 0x7ff).
const TURN := 2048.0
# World units per grid cell — the sky scroll wraps at 0x10000 over 128 cells.
const UNITS_PER_CELL := 512.0
# The accumulator is read out `<< 9` into a 16.16 texel origin: 1 texel per 128
# world units.
const TEXELS_PER_UNIT := 1.0 / 128.0


# --- the scroll/bearing state (popTB.exe 0x4dc710) --------------------------
#
# Deliberately delta-driven, exactly like the engine's: there is no closed form
# for it, because the accumulator is rotated by the sky's own lagging bearing
# before being added.
var angle := 0.0        # the sky's bearing, engine units (0..2048)
var acc_u := 0.0        # accumulated scroll, world units
var acc_v := 0.0
var _started := false
var _last_ang := 0.0
var _last_x := 0.0
var _last_z := 0.0


static func _wrap_pm(v: float, period: float) -> float:
	# The engine's `if (d > half) d -= period; if (d < -half) d += period`.
	return v - period * roundf(v / period)


# --- the WIND (D3DPopTB.exe 0x523830) ---------------------------------------
#
# The clouds drift over the ground even with the camera still — the playtester, against
# footage. That is not in popTB.exe at all: the software build's accumulator
# (0x4dc710) is pure camera delta, so its sky really is static. The D3D build,
# which is what a GOG install runs and what our default art comes from, adds a
# constant WORLD-FRAME wind before the rotation, integrated from the wall clock:
#
#   0x49c9f0:            dt64 = (GetTickCount() - prev) * 0x40    ; ms * 64
#   0x523890..0x5238a5:  wind_x = (dt64 * 17) >> 9                ; 17/8 wu/ms
#                        wind_z = (dt64 *  9) >> 9                ;  9/8 wu/ms
#   0x5238a8/0x5238aa:   delta  = wind - d_camera
#
# so the wind is (2125, 1125) world units per SECOND, and being integrated from
# tick deltas it is frame-rate independent by construction. In sheet terms that
# is 18.79 texels/s at 27.9 deg off the world x axis: the 512-texel sheet, which
# covers the 128-cell torus exactly once, crosses in ~27 s.
#
# The SIGN is decoded, not chosen. D3D's camera term looks negated against
# popTB's because `skylens.dat` stores the NEGATED (lateral, forward) field —
# measured from the file: lateral positive on the LEFT, forward negative
# everywhere, exactly -1x the software's analytic form. The D3D build therefore
# samples a point-mirrored sheet (invisible for clouds, which have no chirality)
# and both builds anchor the clouds to the ground identically. Mapping D3D's
# `wind - d_cam` back through that mirror into our software-convention
# accumulator gives `d_cam - wind*dt`, which is what runs below.
#
# Both layers share one origin, so they drift at the same texel rate; the 0.75x
# second-layer factor scales only the plane geometry (0x517310), which is why
# the parallax is purely geometric.
const WIND_X := 2125.0   # world units per second, (17/8) * 1000
const WIND_Z := 1125.0   # world units per second, ( 9/8) * 1000
# The software build has no wind. `--gfx sky_art=sky0` selects its sheet, and
# with it the static sky, so the two stay faithful to their own builds.
var wind := true
# OURS (sky_depth=volume): the sheet turns WITH the camera, not half as far, and
# starts at the map's own origin. A cloud then keeps its compass direction and its
# place over the land, as a solid thing must, and its sunlit side stays its
# sunlit side while the view orbits. False is the engine's sky.
var anchored := false


# One frame of 0x4dc710. `cell` is the camera focus in grid cells, `bearing` in
# radians, `dt` REAL seconds since the last call — the engine's drift is driven
# by the wall clock at render cadence (GetTickCount deltas), not by the sim
# tick, so it keeps moving in a paused or slow frame exactly as the original
# does. Idempotent when nothing moved and dt is 0.
func advance(cell: Vector2, bearing: float, dt: float = 0.0) -> void:
	var ang := fposmod(bearing / TAU * TURN, TURN)
	var x := cell.x * UNITS_PER_CELL
	var z := cell.y * UNITS_PER_CELL
	if not _started:
		# 0x4dc284: the state latches the current camera and starts the
		# accumulators and the sky's own bearing at zero.
		_started = true
		_last_ang = ang
		_last_x = x
		_last_z = z
		if anchored:
			angle = ang
			acc_u = x
			acc_v = z
		return
	var d_ang := _wrap_pm(ang - _last_ang, TURN)
	var dx := _wrap_pm(x - _last_x, 65536.0)
	var dz := _wrap_pm(z - _last_z, 65536.0)
	_last_ang = ang
	_last_x = x
	_last_z = z
	# The wind, in the WORLD frame — before the rotation below, exactly where
	# 0x5238a8 puts it.
	if wind:
		dx -= WIND_X * dt
		dz -= WIND_Z * dt
	if anchored:
		angle = ang
		d_ang = 0.0
	# The translation is rotated by (sky bearing - camera bearing) before it is
	# accumulated, so the clouds stay put over the ground while the sky's own
	# frame turns underneath them.
	var rel := fposmod(angle - ang, TURN) / TURN * TAU
	acc_u += dx * cos(rel) + dz * sin(rel)
	acc_v += dz * cos(rel) - dx * sin(rel)
	# HALF the camera's turn. Not a bug on our side: `sar eax, 1` at 0x4dc7f4.
	angle = fposmod(angle + d_ang * 0.5, TURN)


# --- build-time shader specialisation ---------------------------------------
# sky_backdrop.gdshader "BUILD-TIME SPECIALISATION". `defines_for` names what
# a built sky can never reach; `specialised` returns the base shader with
# those #defines injected (cached per set, like TerrainMaterial.specialised).
const CloudLook = preload("res://render/CloudLook.gd")
const SHADER = preload("res://render/sky_backdrop.gdshader")
static var _specialised := {}


static func defines_for(lens_mesh: bool, style_mask: int, cloud_mode: int,
		depth: bool = false, volume: bool = false) -> PackedStringArray:
	var d := PackedStringArray()
	if style_mask == 0:
		d.append("SKY_NO_STYLES")
	if cloud_mode == 0:
		d.append("SKY_NO_CLOUDS")
	d.append("SKY_ONLY_MESH" if lens_mesh else "SKY_ONLY_PLANE")
	# Settings.sky_depth: a thickness for the `lit` clouds (the one style it is
	# written for). Compiled in, so with the key off the shader is unchanged.
	if depth and cloud_mode == CloudLook.MODES["lit"]:
		d.append("SKY_DEPTH")
		# sky_depth=volume: SKY_DEPTH's helpers, and the ray-marched slab.
		if volume:
			d.append(VOLUME)
	return d


# --- the volumetric clouds (sky_depth=volume, render/sky_volume.gdshaderinc) ---
# Spliced into the shader's text for that one variant, NOT written into
# sky_backdrop.gdshader behind an #ifdef: every other sky keeps the text, and so
# the compiled shader and its cache entry, that it had.
const VOLUME := "SKY_VOLUME"
const VOLUME_INC := "#include \"res://render/sky_volume.gdshaderinc\"\n\n"
const VOLUME_AT := "void sky() {"
const VOLUME_CALL := "col = clouds_deep(col, a, b, hz);"
const VOLUME_NEW := "col = clouds_volume(col, a, b, hz);"


static func volume_code(code: String) -> String:
	assert(code.count(VOLUME_AT) == 1 and code.count(VOLUME_CALL) == 1)
	return code.replace(VOLUME_CALL, VOLUME_NEW).replace(VOLUME_AT, VOLUME_INC + VOLUME_AT)


static func specialised(defines: PackedStringArray) -> Shader:
	if defines.is_empty():
		return SHADER
	var key := ",".join(defines)
	if _specialised.has(key):
		return _specialised[key]
	var code: String = SHADER.code
	var head := "shader_type sky;"
	var at := code.find(head) + head.length()
	var inject := ""
	for name in defines:
		inject += "\n#define " + name
	var sh := Shader.new()
	var text := code.substr(0, at) + inject + code.substr(at)
	sh.code = volume_code(text) if VOLUME in defines else text
	_specialised[key] = sh
	return sh


# The 16.16 texture origin, in texels.
func offset_texels() -> Vector2:
	return Vector2(acc_u, acc_v) * TEXELS_PER_UNIT


func angle_rad() -> float:
	return angle / TURN * TAU


# --- the projection (popTB.exe 0x4dcc30) ------------------------------------
#
# CPU twin of render/sky_backdrop.gdshader. `a` is the reference-640 column
# measured from the projection centre, `b` the reference-200 row from the top of
# the screen. Returns TEXELS, unwrapped.
static func plane_uv(a: float, b: float, ang: float, off: Vector2) -> Vector2:
	var d := b - a * a / DOME_DIV
	# The engine divides by (Z - d) with d < Z everywhere inside the band; the
	# floor keeps a caller that walks past the vanishing line finite.
	var p := PLANE_Z / maxf(PLANE_Z - d, 1.0)
	var lat := a * p * LATERAL
	var fwd := p * FORWARD
	var c := cos(ang)
	var s := sin(ang)
	return Vector2(off.x + lat * c + fwd * s, off.y - lat * s + fwd * c)


# The engine's integer form of the same thing, for the test to pin the float
# version against. Screen pixel (px, py) inside a band of `rows` rows in a
# viewport `width` wide starting at column `left`; `off` in 16.16 texels.
static func plane_uv_fixed(px: int, py: int, left: int, width: int, rows: int,
		ang_units: int, off_u: int, off_v: int, sin_tab: Callable) -> Array:
	var drawn := width - left
	var cx := left + (drawn >> 1)              # 0x4dc1ea
	var sx := int((int(REF_W) << 16) / drawn)         # 0x4dc1f6
	var sy := int((int(REF_H) << 16) / maxi(rows, 1)) # 0x4dc211
	var a := ((px - cx) * sx) >> 16
	var b := ((py - 0) * sy) >> 16
	var d := b - ((a * a) >> 12)
	var p := 0x10000 if d == 269 else int((269 << 16) / (269 - d))
	var lat := (a * p) >> 1
	var fwd := p << 8
	var cs: int = sin_tab.call((ang_units + 512) & 0x7ff)
	var sn: int = sin_tab.call(ang_units & 0x7ff)
	return [off_u + ((lat * cs) >> 16) + ((fwd * sn) >> 16),
			off_v - ((lat * sn) >> 16) + ((fwd * cs) >> 16)]


# =============================================================================
# THE D3D SKY MESH (D3DPopTB.exe 0x517310 / 0x517420 / 0x523720; DECODED
# 2026-10-21, docs/rendering.md "The D3D sky: skylens.dat on a 31-vertex mesh";
# held to gamedata/oracle/sky_lens.json by tests/d2f_tests.gd).
#
# Everything above is popTB.exe's analytic ceiling plane. The D3D build — the
# one a GOG install runs — draws no per-pixel field at all: it rotates the
# 26x81 table in `skylens.dat` (a pinhole view of a flat ceiling), reads it at
# 31 FIXED screen points, and lets Direct3D interpolate UV (affine) and alpha
# across 42 triangles. The clouds fade to ~37% opacity at the horizon because
# the vertex alpha is `255 - 160*y/h`.
# =============================================================================

const CamShake = preload("res://sim/CamShake.gd")
const LENS_ROWS := 26
const LENS_COLS := 81

# 0x58f910: (X, Y) in a 640-wide reference, Y 0..192.
const MESH_XY := [[0, 0], [70, 0], [200, 0], [320, 0], [440, 0], [570, 0],
	[640, 0], [200, 30], [320, 50], [440, 30], [0, 80], [70, 80], [200, 80],
	[320, 80], [440, 80], [570, 80], [640, 80], [0, 120], [70, 120], [200, 120],
	[320, 120], [440, 120], [570, 120], [640, 120], [0, 192], [70, 180],
	[200, 170], [320, 170], [440, 170], [570, 180], [640, 192]]
# 0x58fa08: 42 index triples. The first six (the X <= 70 strip) are drawn only
# with the side panel hidden (`[0x89c661] & 4`).
const MESH_TRIS := [[0, 10, 11], [0, 11, 1], [10, 17, 18], [10, 18, 11],
	[17, 24, 25], [17, 25, 18], [1, 7, 2], [2, 7, 8], [2, 8, 3], [3, 8, 4],
	[4, 8, 9], [4, 9, 5], [1, 11, 12], [1, 12, 7], [7, 12, 13], [7, 13, 8],
	[8, 13, 9], [9, 13, 14], [9, 14, 5], [5, 14, 15], [5, 15, 6], [6, 15, 16],
	[11, 18, 19], [11, 19, 12], [12, 19, 20], [12, 20, 13], [13, 20, 14],
	[14, 20, 21], [14, 21, 15], [15, 21, 22], [15, 22, 16], [16, 22, 23],
	[18, 25, 26], [18, 26, 19], [19, 26, 27], [19, 27, 20], [20, 27, 21],
	[21, 27, 28], [21, 28, 22], [22, 28, 29], [22, 29, 23], [23, 29, 30]]
const LEFT_STRIP_TRIS := 6

# The first triangle the mesh draws: the X <= 70 strip leads the table and is
# drawn only with the side panel hidden (the shader's `mesh_first_tri`).
static func first_tri(panel_hidden: bool) -> int:
	return 0 if panel_hidden else LEFT_STRIP_TRIS

# `vscale` of the two cloud layers (0x517630): layer 1 0x100, layer 2 0xc0.
const VSCALE_A := 256
const VSCALE_B := 192

static var _lens: PackedInt32Array = PackedInt32Array()


static func _f32(x: float) -> float:
	return PackedFloat32Array([x])[0]


# Load `gamedata/backgrounds/skylens.bin` (tools/convert_backgrounds.py): 26x81
# (int32 L, int32 F) pairs. Cached; empty when the file is missing.
static func load_lens(path: String = "res://gamedata/backgrounds/skylens.bin") -> PackedInt32Array:
	if _lens.size() == LENS_ROWS * LENS_COLS * 2:
		return _lens
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedInt32Array()
	var out := PackedInt32Array()
	out.resize(LENS_ROWS * LENS_COLS * 2)
	for i in range(out.size()):
		out[i] = f.get_32() if f.get_position() + 4 <= f.get_length() else 0
		if out[i] >= 0x80000000:
			out[i] -= 0x100000000
	_lens = out
	return out


# 0x523720: the table rotated by the sky bearing and moved by the origin, as
# (u, v) 16.16 pairs. Products are 64-bit with the middle 32 bits kept (a
# floor shift); `ou`/`ov` are `(acc & 0xffff) << 9`.
static func lens_rotate(lens: PackedInt32Array, angle: int, ou: int, ov: int) -> PackedInt32Array:
	var sn: int = CamShake.sin16(angle & 0x7ff)
	var cs: int = CamShake.sin16((angle + 512) & 0x7ff)
	var out := PackedInt32Array()
	out.resize(LENS_ROWS * LENS_COLS * 2)
	for i in range(LENS_ROWS * LENS_COLS):
		var ls: int = lens[i * 2] << 9
		var fs: int = lens[i * 2 + 1] << 9
		out[i * 2] = ((ls * cs) >> 16) + ((fs * sn) >> 16) + ou
		out[i * 2 + 1] = ((fs * cs) >> 16) - ((ls * sn) >> 16) + ov
	return out


# 0x517310: the 31 mesh points sampled BILINEARLY from the rotated table at
# column X>>3, row ((Y*vscale)>>8)>>3, weights X&7 / ((Y*vscale)>>8)&7, each
# >>3. Returns UVs in sheets (value * 2^-25), 31 Vector2.
static func mesh_uvs(rot: PackedInt32Array, vscale: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in MESH_XY:
		var x: int = p[0]
		var ys: int = (int(p[1]) * vscale) >> 8
		var c := x >> 3
		var r := ys >> 3
		var fx := x & 7
		var fy := ys & 7
		var c1 := mini(c + 1, LENS_COLS - 1)
		var r1 := mini(r + 1, LENS_ROWS - 1)
		var uv: Array = [0, 0]
		for k in range(2):
			var a00: int = rot[(r * LENS_COLS + c) * 2 + k]
			var a01: int = rot[(r * LENS_COLS + c1) * 2 + k]
			var a10: int = rot[(r1 * LENS_COLS + c) * 2 + k]
			var a11: int = rot[(r1 * LENS_COLS + c1) * 2 + k]
			var t0: int = a00 + (((a01 - a00) * fx) >> 3)
			var t1: int = a10 + (((a11 - a10) * fx) >> 3)
			uv[k] = t0 + (((t1 - t0) * fy) >> 3)
		out.append(Vector2(float(uv[0]) * _f32(1.0 / 33554432.0),
				float(uv[1]) * _f32(1.0 / 33554432.0)))
	return out


# 0x517290 / 0x5174b8: vertex screen position for a W x H window whose sky band
# is `h` rows deep. x = trunc(X*W/640); y = trunc(Y*H/480) * (h/H) * 8/3 — i.e.
# about Y*h/180. float32 like the engine.
static func mesh_screen(w: int, hh: int, h: int) -> PackedVector2Array:
	var out := PackedVector2Array()
	var kx := _f32(float(w) / 640.0)
	var ky := _f32(float(hh) / 480.0)
	var kh := _f32((float(h) / float(hh)) * _f32(8.0 / 3.0))  # fidiv then fmul, one rounding (0x5174da)
	for p in MESH_XY:
		var sx := float(int(_f32(float(p[0]) * kx)))
		var sy := _f32(float(int(_f32(float(p[1]) * ky))) * kh)
		out.append(Vector2(sx, sy))
	return out


# 0x517503..0x5175d8: the vertex DIFFUSE as 0xAARRGGBB. A cloud layer with the
# device's Gouraud-alpha cap gets alpha 255 - 160*y/h; the one-opaque-layer mode
# with the Gouraud-colour cap gets grey 255 - 64*y/h; otherwise 255.
static func mesh_argb(sy: float, h: int, layer: bool, cap_alpha: bool,
		cap_colour: bool) -> int:
	var inv := _f32(1.0 / float(h))
	var a := 255
	var rgb := 255
	if layer and cap_alpha:
		a = maxi(int(_f32(255.0 - sy * inv * 160.0)), 0)  # x87: no rounding until fstp (0x517562)
	if (not layer) and cap_colour:
		rgb = maxi(int(_f32(255.0 - sy * inv * 64.0)), 0)
	return (a << 24) | (rgb << 16) | (rgb << 8) | rgb


# The per-frame path: the same 31 points as `mesh_uvs(lens_rotate(...))` but
# rotating only the (at most four) table cells each point reads instead of all
# 2106. Held equal to the full path by tests/d2f_tests.gd.
static func mesh_uvs_fast(lens: PackedInt32Array, ang: int, ou: int, ov: int,
		vscale: int) -> PackedVector2Array:
	var sn: int = CamShake.sin16(ang & 0x7ff)
	var cs: int = CamShake.sin16((ang + 512) & 0x7ff)
	var cache := {}
	var out := PackedVector2Array()
	var k25 := _f32(1.0 / 33554432.0)
	for p in MESH_XY:
		var x: int = p[0]
		var ys: int = (int(p[1]) * vscale) >> 8
		var c := x >> 3
		var r := ys >> 3
		var fx := x & 7
		var fy := ys & 7
		var c1 := mini(c + 1, LENS_COLS - 1)
		var r1 := mini(r + 1, LENS_ROWS - 1)
		var a := [_rot_cell(lens, cache, r, c, sn, cs, ou, ov),
				_rot_cell(lens, cache, r, c1, sn, cs, ou, ov),
				_rot_cell(lens, cache, r1, c, sn, cs, ou, ov),
				_rot_cell(lens, cache, r1, c1, sn, cs, ou, ov)]
		var uv: Array = [0, 0]
		for k in range(2):
			var t0: int = a[0][k] + (((a[1][k] - a[0][k]) * fx) >> 3)
			var t1: int = a[2][k] + (((a[3][k] - a[2][k]) * fx) >> 3)
			uv[k] = t0 + (((t1 - t0) * fy) >> 3)
		out.append(Vector2(float(uv[0]) * k25, float(uv[1]) * k25))
	return out


static func _rot_cell(lens: PackedInt32Array, cache: Dictionary, r: int, c: int,
		sn: int, cs: int, ou: int, ov: int) -> Array:
	var i := r * LENS_COLS + c
	if cache.has(i):
		return cache[i]
	var ls: int = lens[i * 2] << 9
	var fs: int = lens[i * 2 + 1] << 9
	var v := [((ls * cs) >> 16) + ((fs * sn) >> 16) + ou,
			((fs * cs) >> 16) - ((ls * sn) >> 16) + ov]
	cache[i] = v
	return v


# The mesh's per-frame uniforms for a W x H window with an `h`-row sky band, at
# the sky's accumulator state. D3D's accumulator is the NEGATION of this
# class's (skylens.dat stores the negated field; see the WIND note above), and
# its origin is `(acc & 0xffff) << 9`. Returns {uv_a, uv_b, fade}.
#
# Memoised on its integer inputs: the uniforms are a pure function of the
# quantised angle, origin and window, which hold still across most frames
# (always when the camera is still and the wind is off), and rebuilding them
# cost ~0.3 ms a frame. The SAME Dictionary comes back while they hold, so a
# caller can skip re-sending unchanged uniforms with `is_same`.
var _mu_key := []
var _mu_val := {}


func mesh_uniforms(lens: PackedInt32Array, w: int, hh: int, h: int) -> Dictionary:
	var ang := int(roundf(angle)) & 0x7ff
	var ou: int = (int(floorf(-acc_u)) & 0xffff) << 9
	var ov: int = (int(floorf(-acc_v)) & 0xffff) << 9
	var key := [ang, ou, ov, w, hh, h, lens]
	if key == _mu_key and not _mu_val.is_empty():
		return _mu_val
	_mu_key = key
	_mu_val = _mesh_uniforms_cached(lens, ang, ou, ov, w, hh, h)
	return _mu_val


func mesh_uniforms_uncached(lens: PackedInt32Array, ang: int, ou: int, ov: int,
		w: int, hh: int, h: int) -> Dictionary:
	var hb := maxi(h, 1)
	var scr := mesh_screen(w, hh, hb)
	var fade := PackedFloat32Array()
	for i in range(31):
		fade.append(float(mesh_argb(scr[i].y, hb, true, true, true) >> 24) / 255.0)
	return {
		"uv_a": mesh_uvs_fast(lens, ang, ou, ov, VSCALE_A),
		"uv_b": mesh_uvs_fast(lens, ang, ou, ov, VSCALE_B),
		"fade": fade,
	}


# mesh_uniforms_uncached's answer, built from two caches. With the D3D wind on
# the scroll origin moves every frame, so the whole-result memo above misses
# every frame - but the origin is a plain INTEGER ADDEND: each rotated cell is
# `rot(lens) + (ou, ov)`, and the bilinear blend only ever takes differences
# of cells before adding one back, so the integer uv of every point is its
# zero-origin uv plus (ou, ov) exactly. The zero-origin uvs depend on the angle
# alone (fixed while the camera does not turn) and the fade on the window
# alone. Equal to the uncached build - tests/perf_fastpath_tests.gd.
var _uv0_key := []
var _uv0_a := PackedInt64Array()
var _uv0_b := PackedInt64Array()
var _fade_key := []
var _fade := PackedFloat32Array()


func _mesh_uniforms_cached(lens: PackedInt32Array, ang: int, ou: int, ov: int,
		w: int, hh: int, h: int) -> Dictionary:
	var fk := [w, hh, h]
	if fk != _fade_key:
		_fade_key = fk
		var hb := maxi(h, 1)
		var scr := mesh_screen(w, hh, hb)
		_fade = PackedFloat32Array()
		for i in range(31):
			_fade.append(float(mesh_argb(scr[i].y, hb, true, true, true) >> 24) / 255.0)
	var uk := [ang, lens]
	if uk != _uv0_key:
		_uv0_key = uk
		_uv0_a = mesh_uvs_int(lens, ang, VSCALE_A)
		_uv0_b = mesh_uvs_int(lens, ang, VSCALE_B)
	var k25 := _f32(1.0 / 33554432.0)
	var ua := PackedVector2Array()
	var ub := PackedVector2Array()
	ua.resize(_uv0_a.size() / 2)
	ub.resize(_uv0_b.size() / 2)
	for i in range(ua.size()):
		ua[i] = Vector2(float(_uv0_a[2 * i] + ou) * k25, float(_uv0_a[2 * i + 1] + ov) * k25)
	for i in range(ub.size()):
		ub[i] = Vector2(float(_uv0_b[2 * i] + ou) * k25, float(_uv0_b[2 * i + 1] + ov) * k25)
	return {"uv_a": ua, "uv_b": ub, "fade": _fade.duplicate()}


# mesh_uvs_fast's integer uvs (before the 2^-25 scale) at origin (0, 0), as
# u0, v0, u1, v1, ...
static func mesh_uvs_int(lens: PackedInt32Array, ang: int, vscale: int) -> PackedInt64Array:
	var sn: int = CamShake.sin16(ang & 0x7ff)
	var cs: int = CamShake.sin16((ang + 512) & 0x7ff)
	var cache := {}
	var out := PackedInt64Array()
	for p in MESH_XY:
		var x: int = p[0]
		var ys: int = (int(p[1]) * vscale) >> 8
		var c := x >> 3
		var r := ys >> 3
		var fx := x & 7
		var fy := ys & 7
		var c1 := mini(c + 1, LENS_COLS - 1)
		var r1 := mini(r + 1, LENS_ROWS - 1)
		var a := [_rot_cell(lens, cache, r, c, sn, cs, 0, 0),
				_rot_cell(lens, cache, r, c1, sn, cs, 0, 0),
				_rot_cell(lens, cache, r1, c, sn, cs, 0, 0),
				_rot_cell(lens, cache, r1, c1, sn, cs, 0, 0)]
		for k in range(2):
			var t0: int = a[0][k] + (((a[1][k] - a[0][k]) * fx) >> 3)
			var t1: int = a[2][k] + (((a[3][k] - a[2][k]) * fx) >> 3)
			out.append(t0 + (((t1 - t0) * fy) >> 3))
	return out
