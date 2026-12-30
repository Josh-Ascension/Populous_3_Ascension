shader_type sky;
//
// The original's sky: a SCREEN-SPACE BACKDROP, not a dome.
//
// Everything here is decoded from the exes; the derivation, the addresses and
// the reasoning live in render/SkyBackdrop.gd, which also holds the CPU twin of
// `plane_uv` that tests/run_tests.gd pins against the engine's integer form.
// The short version:
//
//   * the sky occupies the top `horizon_frac` of the viewport (VCONFIG0's
//     horizon_row / the mode's reference height) and terrain overdraws the rest;
//   * inside that band the clouds are a 512x512 sheet mapped through a
//     perspective CEILING PLANE, in a reference 640x200 frame so the shape is
//     identical at every resolution;
//   * the plane carries a quadratic DOME term, which is what bows the cloud
//     horizon down at the screen edges;
//   * the sheet is drawn UNSHADED — a sky pixel's colour is its palette colour.
//
// This is a `sky` shader driven by SCREEN_UV rather than EYEDIR precisely
// because the effect is screen-space: EYEDIR cannot express "the top N rows of
// the viewport", and every previous attempt to fake it as a sky plane in world
// space needed hand-fitted haze bands to hide where the projection diverged.
// Godot draws the sky wherever nothing else wrote depth, which is exactly the
// "painted first, overdrawn by terrain" order the engine uses.

// The band: rows of sky / viewport height. Fed per frame from the eased camera
// state, because horizon_row eases through a zoom like every other view field.
uniform float horizon_frac : hint_range(0.0, 1.0) = 0.406;
// The engine projects into a viewport that EXCLUDES the side panel, and centres
// the sky on that viewport (0x4dc1ea). We draw 3D across the whole window with
// the panel on top, so the sky's centre column has to be shifted the same way
// the camera's frustum is.
uniform float left_frac : hint_range(0.0, 0.5) = 0.0;

// NO `source_color` ON ANY OF THESE, on purpose. The engine composites the
// layers as 8-BIT VALUES — a D3D fixed-function alpha blend over a palettised
// backdrop — so the blend has to happen in the art's own gamma space and the
// RESULT gets decoded to linear at the end. Letting Godot decode each sample
// first and mixing in linear is the same class of error as the vertex-colour
// one in CLAUDE.md, and it is visible: white cloud at alpha 0.5 over this
// theme's dark slate zenith lands on 180 blended linearly against 155 blended
// in gamma, which is most of why our first render of this shader still read as
// a pale wash.
//
// Base gradient, stretched over the whole band (D3D `Dsky0-<x>b.PNG`).
// repeat_DISABLE is load-bearing: this one is a gradient, not a tiling sheet,
// and Godot's default repeat wraps v = 1.0 back to the zenith row. Every row
// at or below the band's bottom asks for exactly v = 1.0, so the whole region
// under the band was being painted with the TOP of the gradient — a hard
// horizontal line at `horizon_row` (the playtester, over open sea, 1080p: row 448,
// exactly mode 3's 425/1024). Clamping holds the horizon row, which is what
// stretching a gradient over the band means.
uniform sampler2D sky_base : filter_linear, repeat_disable;
// Cloud sheets, tiled through the plane. `clouds_a` is `DSky0-<x>1.PNG` (or the
// software build's whole `sky0-<x>.dat` sheet); `clouds_b` is `Dsky0-<x>2.PNG`.
uniform sampler2D clouds_a : filter_linear_mipmap, repeat_enable;
uniform sampler2D clouds_b : filter_linear_mipmap, repeat_enable;
// 0 = base only, 1 = one cloud layer, 2 = both — the engine's own sky modes
// (D3DPopTB.exe 0x524a30 / DAT_005d54d0).
uniform int layers : hint_range(0, 2) = 2;
uniform bool base_on = true;
// The second layer samples the plane at 0xc0/0x100 of the first's vertical
// parameter (0x517420), which parallaxes it against the first.
uniform float layer_b_scale : hint_range(0.1, 1.0) = 0.75;

// Scroll origin in TEXELS and the sky's own bearing, both accumulated by
// SkyBackdrop.advance() exactly as 0x4dc710 does.
uniform vec2 scroll = vec2(0.0, 0.0);
uniform float sky_cos = 1.0;
uniform float sky_sin = 0.0;

// The sky is NOT shaded by the engine, so this defaults to 1.0 and should stay
// there: `--gfx sky_brightness=` exists to re-check that claim against footage,
// not to be tuned by eye. (Screen brightness is not linear in it either —
// Godot tonemaps — so fit it by rendering twice, never arithmetically.)
uniform float brightness : hint_range(0.1, 3.0) = 1.0;
// THE FOG DIMS THE SKY (docs/engine/decodes/visibility.md 4.2.1, 0x4a2ee5): on a
// fog level the engine rescales the sky's palette ramp (entries 0x70..0x7f) by
// k / 16, k = min(16, explored cells drawn * 16 / 50). A palette scale is a
// multiply of the art's own 8-bit value, i.e. in GAMMA space like everything
// else here. 1.0 = no fog.
uniform float fog_dim : hint_range(0.0, 1.0) = 1.0;
// Used for the radiance cubemap pass, where SCREEN_UV means nothing, and as the
// fallback when no art loaded. Gamma-space like the samplers above — NOT
// `source_color`, or it would be decoded twice.
uniform vec3 flat_color = vec3(0.55, 0.62, 0.75);
// THE ELIMINATION FLASH (docs/formats/victory-and-endgame.md A.4): a flat
// tribe-coloured quad over exactly the sky band, alpha-blended in display
// space, drawn in the sky pass BEFORE the terrain (FUN_00524a30 0x524bfb..
// 0x524cd1) — so blending it into the sky's own output is the same picture.
// rgb in gamma space, a = alpha/255; a = 0 draws nothing.
uniform vec4 flash = vec4(0.0);
// THE FIRESTORM'S SKY (OURS; render/vfx/FirestormVfx.gd, Ascension look only): a
// small darkening (`ember_dim`, 0..1 of the colour taken away) and a pull toward
// a dull ember tint (`ember.rgb` gamma, `ember.a` the mix). Both 0 draws the
// sky exactly as before. Strongest at the horizon, a little weaker overhead.
uniform vec4 ember = vec4(0.0);
uniform float ember_dim : hint_range(0.0, 1.0) = 0.0;
// THE LIGHTNING SKY (render/SkyStorm.gd; docs/formats/lightning.md "The storm
// sky"): popTB.exe's sky rasteriser reads every texel through the FADE table,
// `[0x957078 + row*256 + texel]` (0x4dd83a), while a strike's palette script
// runs. `sky_fade` is that table resolved to colours by
// tools/convert_backgrounds.py — texel (c, L) = pal[fade0[L][c]], and row 32 is
// the identity, i.e. the palette itself. `storm_row` < 0 draws the sky plain.
uniform sampler2D sky_fade : filter_nearest, repeat_disable;

// THE FILTERING OPTION (DECODED 2026-11-05, formats/menu-system.md 12): the
// sky's quads are display-list commands like every other draw, so Filtering
// Off point-samples them too (0x517100 ORs bit 0x20 — the engine's own
// "nfilt" — into every command, 0x5171bc / 0x47c920; 0x47d7ca sets MAG and
// MIN to NEAREST). `true` takes one texel per lookup, wrapping like the
// sampler it replaces. Main._apply_filtering drives it live.
uniform bool tex_point = false;

vec4 fetch_wrap(sampler2D s, vec2 uv) {
	ivec2 sz = textureSize(s, 0);
	ivec2 p = ivec2(floor(uv * vec2(sz)));
	return texelFetch(s, ((p % sz) + sz) % sz, 0);
}

vec4 fetch_clamp(sampler2D s, vec2 uv) {
	ivec2 sz = textureSize(s, 0);
	return texelFetch(s, clamp(ivec2(floor(uv * vec2(sz))), ivec2(0), sz - 1), 0);
}
uniform float storm_row = -1.0;

// popTB.exe 0x4dc1f6 / 0x4dc211: the band is always mapped onto 640x200.
const float REF_W = 640.0;
const float REF_H = 200.0;
// (200 * 0x15999) >> 16 at 0x4dc21e.
const float PLANE_Z = 269.0;
const float SHEET = 512.0;

// COLOR is linear and the pipeline re-encodes at the end, so putting the
// gamma-space composite through the exact sRGB transfer makes an unshaded sky
// pixel come out as its own palette byte — the sprites' exact oracle again.
vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

// The dome-adjusted plane row: `sub eax, (ax*ax) >> 12` at 0x4dcca4. The
// projection is defined for d < PLANE_Z (the vanishing line); callers use d
// both for the UV and to fade at that singularity.
float dome_d(float a, float b) {
	return b - a * a / 4096.0;
}

// The plane. `a` = reference column from the centre, `b` = reference row from
// the top of the screen. Returns sheet UV (0..1 per 512 texels).
vec2 plane_uv(float a, float b) {
	float d = dome_d(a, b);
	// `(269 << 16) / (269 - d)` at 0x4dccb2.
	float p = PLANE_Z / max(PLANE_Z - d, 1.0);
	float lat = a * p * 0.5;      // `(a * p) >> 1`
	float fwd = p * 256.0;        // `p << 8`
	return vec2(scroll.x + lat * sky_cos + fwd * sky_sin,
			scroll.y - lat * sky_sin + fwd * sky_cos) / SHEET;
}

// NO ALPHA FADE ANYWHERE — the clouds recede into DISTANCE instead.
//
// Two wrong answers came first, and both are worth remembering. Fading the
// clouds out along a curve of constant `d` draws an ARCH across the screen
// (`b = d + a*a/4096` peaks at the centre column), and terrain covers those
// rows in almost no mode — the band sits at 0.53-0.62 of the frame — so it
// read as a bright line through the sky (the playtester). Removing the fade outright
// instead aliases: past the band the sheet compresses so hard that the
// hardware's derivative-chosen mip cannot keep up, and the vanishing region
// hatches into vertical streaks (measured on the globe view, row deltas up
// to 70/255).
//
// What is actually happening below the band is that the plane is FURTHER
// AWAY, and distance means minification. So the depth term is added to the
// sampler's own LOD as a bias: zero everywhere the engine itself draws
// (in-band `b` reaches 200, where `d <= 200` and the bias is exactly 0, so
// the band is untouched to the bit), ramping to the full mip chain — a
// 512x512 sheet is 9 levels, whose top is its mean colour — by the vanishing
// line at `d = PLANE_Z`. The clouds blur into their own average with no edge
// to see and nothing left to alias. The engine never rendered these rows, so
// this is a chosen completion of its projection, not a decode.
const float BAND_D = 200.0;                       // `b` at the band's last row
const float SHEET_MIPS = 9.0;                     // log2(512)
float depth_bias(float a, float b) {
	return max(dome_d(a, b) - BAND_D, 0.0) * (SHEET_MIPS / (PLANE_Z - BAND_D));
}

// A sky pixel through fade row `storm_row`. The software build's texels ARE
// palette entries (sky0-<x> + 0x70), so the entry is found as the nearest
// colour on the identity row — exact for that art. The D3D art is not
// palettised at all (and its build never storms, see SkyStorm.gd), so for it
// this is the same two steps an 8-bit renderer would take with that picture:
// quantise to the palette, then fade. CHOSEN for the D3D art, decoded for sky0.
vec3 storm_remap(vec3 c) {
#ifdef SKY_DEPTH
	// The Ascension sky is smooth, and snapping it to 256 colours broke it into flat
	// patches. Same fade row, but the change is a blend over the entries near this
	// colour, so the sky darkens and flickers as the original's does and stays smooth.
	vec3 from = vec3(0.0);
	vec3 to = vec3(0.0);
	float sum = 0.0;
	for (int i = 0; i < 256; i += 2) {      // half the entries: two reads each, the same cost
		vec3 e0 = texelFetch(sky_fade, ivec2(i, 32), 0).rgb;
		vec3 d0 = e0 - c;
		float w = 1.0 / (0.004 + dot(d0, d0));
		w *= w;
		from += e0 * w;
		to += texelFetch(sky_fade, ivec2(i, int(storm_row)), 0).rgb * w;
		sum += w;
	}
	vec3 r = c * (to + 0.02 * sum) / (from + 0.02 * sum);
	// The flash's row brightens every colour to white. Lit clouds, not a blank sheet:
	// the flash goes mostly to what is already pale, and the blue between only part way.
	if (storm_row > 32.0) {
		float pale = dot(c, vec3(0.30, 0.59, 0.11));
		r = mix(c * vec3(0.92, 0.97, 1.08), min(r, vec3(1.0)), 0.10 + 0.45 * pale * pale);
	}
	return r;
#else
	float best = 1e9;
	int bi = 0;
	for (int i = 0; i < 256; i++) {
		vec3 d = texelFetch(sky_fade, ivec2(i, 32), 0).rgb - c;
		float e = dot(d, d);
		if (e < best) {
			best = e;
			bi = i;
		}
	}
	return texelFetch(sky_fade, ivec2(bi, int(storm_row)), 0).rgb;
#endif
}

// ---------------------------------------------------------------------------
// THE D3D SKY MESH (D3DPopTB.exe 0x517310 / 0x517420; render/SkyBackdrop.gd,
// held to gamedata/oracle/sky_lens.json). The D3D build draws NO per-pixel
// field: 31 fixed screen points carry a UV (skylens.dat rotated and bilerped,
// computed on the CPU per frame) and a vertex alpha `255 - 160*y/h`, and
// Direct3D interpolates both AFFINELY across 42 triangles. So here a pixel
// finds its triangle in the 640-wide reference (X = 640*u, Y = 180*y/h, since
// the engine's y = Y*h/180) and takes barycentric UV/alpha. The clouds fade to
// ~37% opacity at the horizon, and the strip below the mesh's bottom edge (it
// rises to 0.944h at the centre) shows the base gradient only.
// Pixels outside every triangle (the mesh ends at Y = 170..192) get the base
// gradient and no cloud: our chosen completion, the engine drew nothing there.
uniform bool lens_mesh = false;
uniform vec2 mesh_uv_a[31];
uniform vec2 mesh_uv_b[31];
uniform float mesh_fade[31];     // vertex alpha 0..1
uniform int mesh_first_tri = 6;   // 0 draws the X<=70 strip (panel hidden); SkyBackdrop.first_tri
uniform vec2 view_px = vec2(1280.0, 720.0);
// D3D SKY MESH — see render/SkyBackdrop.gd ("THE D3D SKY MESH"). 0x58f910 / 0x58fa08.
const vec2 MESH_XY[31] = vec2[31](
	vec2(0.0, 0.0), vec2(70.0, 0.0), vec2(200.0, 0.0),
	vec2(320.0, 0.0), vec2(440.0, 0.0), vec2(570.0, 0.0),
	vec2(640.0, 0.0), vec2(200.0, 30.0), vec2(320.0, 50.0),
	vec2(440.0, 30.0), vec2(0.0, 80.0), vec2(70.0, 80.0),
	vec2(200.0, 80.0), vec2(320.0, 80.0), vec2(440.0, 80.0),
	vec2(570.0, 80.0), vec2(640.0, 80.0), vec2(0.0, 120.0),
	vec2(70.0, 120.0), vec2(200.0, 120.0), vec2(320.0, 120.0),
	vec2(440.0, 120.0), vec2(570.0, 120.0), vec2(640.0, 120.0),
	vec2(0.0, 192.0), vec2(70.0, 180.0), vec2(200.0, 170.0),
	vec2(320.0, 170.0), vec2(440.0, 170.0), vec2(570.0, 180.0),
	vec2(640.0, 192.0));
const ivec3 MESH_TRIS[42] = ivec3[42](
	ivec3(0, 10, 11), ivec3(0, 11, 1), ivec3(10, 17, 18),
	ivec3(10, 18, 11), ivec3(17, 24, 25), ivec3(17, 25, 18),
	ivec3(1, 7, 2), ivec3(2, 7, 8), ivec3(2, 8, 3),
	ivec3(3, 8, 4), ivec3(4, 8, 9), ivec3(4, 9, 5),
	ivec3(1, 11, 12), ivec3(1, 12, 7), ivec3(7, 12, 13),
	ivec3(7, 13, 8), ivec3(8, 13, 9), ivec3(9, 13, 14),
	ivec3(9, 14, 5), ivec3(5, 14, 15), ivec3(5, 15, 6),
	ivec3(6, 15, 16), ivec3(11, 18, 19), ivec3(11, 19, 12),
	ivec3(12, 19, 20), ivec3(12, 20, 13), ivec3(13, 20, 14),
	ivec3(14, 20, 21), ivec3(14, 21, 15), ivec3(15, 21, 22),
	ivec3(15, 22, 16), ivec3(16, 22, 23), ivec3(18, 25, 26),
	ivec3(18, 26, 19), ivec3(19, 26, 27), ivec3(19, 27, 20),
	ivec3(20, 27, 21), ivec3(21, 27, 28), ivec3(21, 28, 22),
	ivec3(22, 28, 29), ivec3(22, 29, 23), ivec3(23, 29, 30));

// Barycentric lookup, the plain form: every triangle in table order, first
// hit wins. Kept as the definition mesh_find below is held to (compile with
// SKY_MESH_CHECK and any pixel where the two disagree draws magenta).
int mesh_find_ref(vec2 p, out vec3 w) {
	int first = mesh_first_tri;
	for (int t = first; t < 42; t++) {
		ivec3 id = MESH_TRIS[t];
		vec2 p0 = MESH_XY[id.x];
		vec2 e1 = MESH_XY[id.y] - p0;
		vec2 e2 = MESH_XY[id.z] - p0;
		vec2 q = p - p0;
		float det = e1.x * e2.y - e1.y * e2.x;
		float w1 = (q.x * e2.y - q.y * e2.x) / det;
		float w2 = (e1.x * q.y - e1.y * q.x) / det;
		float w0 = 1.0 - w1 - w2;
		if (w0 >= -1e-5 && w1 >= -1e-5 && w2 >= -1e-5) {
			w = vec3(w0, w1, w2);
			return t;
		}
	}
	return -1;
}

// One triangle's barycentric test (the same arithmetic as mesh_find_ref).
bool mesh_hit(int t, vec2 p, out vec3 w) {
	ivec3 id = MESH_TRIS[t];
	vec2 p0 = MESH_XY[id.x];
	vec2 e1 = MESH_XY[id.y] - p0;
	vec2 e2 = MESH_XY[id.z] - p0;
	vec2 q = p - p0;
	float det = e1.x * e2.y - e1.y * e2.x;
	float w1 = (q.x * e2.y - q.y * e2.x) / det;
	float w2 = (e1.x * q.y - e1.y * q.x) / det;
	float w0 = 1.0 - w1 - w2;
	w = vec3(w0, w1, w2);
	return w0 >= -1e-5 && w1 >= -1e-5 && w2 >= -1e-5;
}

// Barycentric lookup. Returns the triangle index (-1: none) and fills `w`.
//
// The mesh is a 6 x 3 grid of screen cells (columns at X = 70, 200, 320, 440,
// 570; rows at Y = 80, 120) and every triangle lies inside one cell, so a
// pixel tests only its own cell's 2-4 triangles, in table order, where the
// plain loop tested up to 36. Same hit, same weights: the loop was most of
// this shader's cost (measured, docs/ascension/README.md "Sky").
//
// `edge` moves the cell borders: a pixel ON a border passes the test of the
// triangles on both sides, and the plain loop gives it to the lower index,
// which is always the cell to the left / above. So mesh_find asks the cell a
// hair (0.01 unit) toward that side first and the pixel's own cell second.
int mesh_cell_find(vec2 p, float edge, out vec3 w) {
	float px = p.x - edge;
	float py = p.y - edge;
	int col = px < 70.0 ? 0 : (px < 200.0 ? 1 : (px < 320.0 ? 2
		: (px < 440.0 ? 3 : (px < 570.0 ? 4 : 5))));
	int band = py < 80.0 ? 0 : (py < 120.0 ? 1 : 2);
	ivec4 c = ivec4(-1);
	if (col == 0) {
		// the X <= 70 strip: triangles 0..5, drawn only with the panel hidden
		if (mesh_first_tri > 0) {
			return -1;
		}
		c.xy = ivec2(band * 2, band * 2 + 1);
	} else if (band > 0) {
		int t0 = (band == 1 ? 22 : 32) + (col - 1) * 2;
		c.xy = ivec2(t0, t0 + 1);
	} else if (col == 1) {
		c = ivec4(6, 12, 13, -1);
	} else if (col == 2) {
		c = ivec4(7, 8, 14, 15);
	} else if (col == 3) {
		c = ivec4(9, 10, 16, 17);
	} else if (col == 4) {
		c = ivec4(11, 18, 19, -1);
	} else {
		c.xy = ivec2(20, 21);
	}
	for (int i = 0; i < 4; i++) {
		if (c[i] >= 0 && mesh_hit(c[i], p, w)) {
			return c[i];
		}
	}
	return -1;
}

int mesh_find(vec2 p, out vec3 w) {
#ifdef SKY_MESH_LOOP
	return mesh_find_ref(p, w);      // the bench A/B against the plain loop
#endif
	int t = mesh_cell_find(p, 0.01, w);
	if (t < 0) {
		t = mesh_cell_find(p, 0.0, w);
	}
	return t;
}

// One cloud layer through the mesh: premultiplied sample modulated by the
// interpolated vertex alpha (MODULATEALPHA + SRCALPHA blend). The gradients
// are the triangle's own constant Jacobian, so the mip is chosen without
// derivatives (this is non-uniform control flow).
//
// The three corner UVs arrive as values: handing the whole 31-entry uniform
// array to a function copies it per pixel, per layer, and that copy was about
// two thirds of this shader's cost (docs/ascension/README.md "Sky").
vec4 mesh_layer(sampler2D tex, vec2 u0, vec2 u1, vec2 u2, int t, vec3 w, float fade) {
	ivec3 id = MESH_TRIS[t];
	vec2 uv = u0 * w.x + u1 * w.y + u2 * w.z;
	vec2 p0 = MESH_XY[id.x];
	vec2 e1 = MESH_XY[id.y] - p0;
	vec2 e2 = MESH_XY[id.z] - p0;
	float det = e1.x * e2.y - e1.y * e2.x;
	vec2 d1 = u1 - u0;
	vec2 d2 = u2 - u0;
	vec2 duv_dX = (d1 * e2.y - d2 * e1.y) / det;
	vec2 duv_dY = (d2 * e1.x - d1 * e2.x) / det;
	float h_px = max(horizon_frac, 0.001) * view_px.y;
	vec2 step_px = vec2(640.0 / view_px.x, 180.0 / h_px);
	vec4 c = tex_point ? fetch_wrap(tex, uv)
		: textureGrad(tex, uv, duv_dX * step_px.x, duv_dY * step_px.y);
	return c * fade;
}


// ---------------------------------------------------------------------------
// ASCENSION SKY STYLES (ours, not decoded; Settings.sky_style). A bit mask so
// the ideas can be compared alone or together; 0 draws the original's sky to
// the bit (every branch below is skipped).
//   1 haze   - the horizon melts into a pale atmospheric colour, hiding the
//              plane's compression and tying the sky to the terrain's far haze
//   2 sun    - a soft warm sun glow that sits in a fixed compass direction and
//              slides across the sky as the camera turns
//   4 grade  - deeper zenith, warm horizon, a touch more saturation
//   8 detail - an extra fine-grained cloud layer (procedural fbm) so the
//              512-texel sheets are not magnified into blobs at 1080p+
//  16 glow   - the horizon brightens and warms toward the sun's compass
//              side, in the theme's own horizon colour (no sun disc)
//
// BUILD-TIME SPECIALISATION (SkyBackdrop.specialised / defines_for): a uniform
// branch skips work but the compiled shader still carries it. Main compiles
// out what the built sky can never reach - SKY_NO_STYLES (style_mask 0),
// SKY_NO_CLOUDS (cloud_mode 0), SKY_ONLY_MESH / SKY_ONLY_PLANE (the lens that
// is not in use) - and compiles IN what a key asks for: SKY_DEPTH (sky_depth on
// with the `lit` clouds). With no defines this file is the whole shader. Every one is
// pixel-identical to the branch it replaces.
uniform int style_mask = 0;
uniform vec3 sun_px = vec3(0.5, 0.3, 0.0);   // x frac, y frac of screen, visibility 0..1
uniform float cam_aspect = 1.78;

float h21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h21(i), h21(i + vec2(1, 0)), f.x),
			mix(h21(i + vec2(0, 1)), h21(i + vec2(1, 1)), f.x), f.y);
}
float fbm4(vec2 p) {
	float a = 0.5;
	float v = 0.0;
	for (int i = 0; i < 4; i++) {
		v += a * vnoise(p);
		p = p * 2.03 + vec2(17.1, 9.7);
		a *= 0.5;
	}
	return v;
}

// All in gamma space, like the rest of the composite.
vec3 ascension_sky(vec3 col, float below, float a, float b, vec3 horizon_col, vec2 suv) {
	if ((style_mask & 8) != 0) {
		// Fine cloud layer. The coordinates are the plane's own, so the layer
		// anchors to the ground and drifts with the wind; 7x the sheet's
		// frequency, fading out toward the horizon where the plane compresses
		// it past anything a mip could rescue.
		vec2 uv = plane_uv(a, b) * 7.0;
		float n = fbm4(uv);
		float n2 = fbm4(uv + vec2(0.14, 0.22));
		float m = smoothstep(0.42, 0.72, n);
		float fade = (1.0 - smoothstep(0.30, 0.85, below));
		float lit = clamp((n - n2) * 6.0 + 0.5, 0.0, 1.0);
		// tinted by the sky underneath, so the layer takes the theme's colours
		vec3 cc = mix(col * 0.78, min(col * 1.22 + 0.10, vec3(1.0)), lit);
		col = mix(col, cc, m * fade * 0.60);
	}
	if ((style_mask & 4) != 0) {
		float t = clamp(below, 0.0, 1.0);
		col *= mix(vec3(0.88, 0.93, 1.06), vec3(1.0), smoothstep(0.0, 0.7, t));
		col = mix(col, col * vec3(1.10, 1.01, 0.88), smoothstep(0.45, 1.0, t) * 0.7);
		float l = dot(col, vec3(0.299, 0.587, 0.114));
		col = mix(vec3(l), col, 1.18);
		col = clamp((col - 0.5) * 1.06 + 0.5, 0.0, 1.0);
	}
	if ((style_mask & 1) != 0) {
		float hz = smoothstep(0.12, 1.0, below);
		col = mix(col, horizon_col, hz * hz * 0.30 + hz * 0.55);
	}
	if ((style_mask & 16) != 0 && sun_px.z > 0.0) {
		float dx = (suv.x - sun_px.x) * cam_aspect;
		float g = exp(-dx * dx / 0.45) * smoothstep(0.20, 1.0, below) * sun_px.z;
		vec3 warm = min(horizon_col * 1.22 + vec3(0.12, 0.08, 0.02), vec3(1.0));
		col = mix(col, warm, g * 0.60);
	}
	if ((style_mask & 2) != 0 && sun_px.z > 0.0) {
		vec2 d = (suv - sun_px.xy) * vec2(cam_aspect, 1.0);
		float r2 = dot(d, d);
		float core = exp(-r2 / 0.0016);
		float halo = exp(-sqrt(r2) / 0.20);
		vec3 warm = vec3(1.0, 0.86, 0.60);
		col += warm * (core * 0.9 + halo * 0.30) * sun_px.z;
		col = mix(col, col * vec3(1.06, 1.0, 0.92), halo * 0.5 * sun_px.z);
		col = min(col, vec3(1.0));
	}
	return col;
}


// ---------------------------------------------------------------------------
// ASCENSION CLOUDS (ours, not decoded; Settings.cloud_style). 0 draws the
// engine's cloud sheets exactly as above. 1..4 REPLACE how the cloud layers are
// drawn; the base gradient, the storm, the styles, the fog and the flash are
// untouched. They are candidates kept side by side so one can be chosen:
//   1 soft      (A) two procedural fbm layers with soft edges, the upper one
//                   smaller and drifting at its own rate (parallax)
//   2 lit       (B) procedural cumulus lit from one compass direction: the
//                   density is sampled twice more toward the sun and the cloud
//                   shadows itself, with a bright rim on its thin edges
//   3 painterly (C) the engine's own sheets, softened (higher mip), warped so
//                   the tile's blobs lose their outline, edges eroded by noise
//   4 cirrus    (D) high, wind-drawn streaks over small fair-weather puffs
// Why the sheets read as chunky at a modern size: the top of the band shows
// about 0.6 of one 512-texel sheet across the whole window, so at 1080p every
// texel is ~6 px; the art is a handful of hard-rimmed clumps repeated per
// sheet, some with only ~34 alpha levels; and nothing lights or thins them.
//
// All of it stays in the plane's own frame (scroll + bearing), so the clouds
// anchor to the world and take the wind like the sheets do, and all colours
// are the THEME's: `cloud_lit` / `cloud_dark` are read off the level's cloud
// art (render/CloudLook.gd), so a red, purple or night sky keeps its mood.
// Gamma space, like the rest of the composite.
uniform int cloud_mode = 0;
uniform vec3 cloud_lit = vec3(0.95, 0.96, 0.98);
uniform vec3 cloud_dark = vec3(0.52, 0.56, 0.66);
uniform float cloud_cover : hint_range(0.0, 1.0) = 0.25;
// Unit vector toward the sun in sheet space (a fixed compass direction).
const vec2 CLOUD_SUN = vec2(0.6216, 0.7833);
// Each octave: rotate ~36 degrees and double, so the lattice never lines up.
const mat2 CLOUD_OCT = mat2(vec2(1.62, 1.18), vec2(-1.18, 1.62));

// Its own hash (Hoskins' hash12): h21 above repeats along lines on an integer
// lattice, which a thresholded cloud edge shows as marbling.
float chash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float cnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(chash(i), chash(i + vec2(1, 0)), f.x),
			mix(chash(i + vec2(0, 1)), chash(i + vec2(1, 1)), f.x), f.y);
}

float cfbm(vec2 p, int oct) {
	float amp = 0.5;
	float v = 0.0;
	for (int i = 0; i < oct; i++) {
		v += amp * cnoise(p);
		p = CLOUD_OCT * p + vec2(11.3, 4.7);
		amp *= 0.5;
	}
	return v;
}

// plane_uv with the scroll scaled: a layer at another height drifts at its
// own rate against the camera and the wind.
vec2 cloud_uv(float a, float b, float drift) {
	float d = dome_d(a, b);
	float p = PLANE_Z / max(PLANE_Z - d, 1.0);
	float lat = a * p * 0.5;
	float fwd = p * 256.0;
	return vec2(scroll.x * drift + lat * sky_cos + fwd * sky_sin,
			scroll.y * drift - lat * sky_sin + fwd * sky_cos) / SHEET;
}

// Coverage threshold from the theme's own cloud amount (alpha mean 0.05..0.5).
float cloud_thresh() {
	return mix(0.52, 0.43, clamp(cloud_cover * 2.5, 0.0, 1.0));
}

vec3 clouds_soft(vec3 col, float a, float b, float thin, vec3 hz, float aerial) {
	float th = cloud_thresh();
	// upper layer: smaller, fainter, slower
	vec2 u2 = cloud_uv(a, b * 0.75, 0.6) * 17.0 + vec2(3.1, 7.7);
	float n2 = cfbm(u2, 4);
	float d2 = smoothstep(th + 0.02, th + 0.34, n2) * 0.55;
	col = mix(col, mix(cloud_lit, hz, aerial * 0.7), d2 * thin);
	// lower layer: domain-warped, thick centres go to the shadow colour
	vec2 u1 = cloud_uv(a, b, 1.0) * 8.0;
	u1 += (vec2(cnoise(u1 * 1.7 + 5.2), cnoise(u1 * 1.7 + 19.4)) - 0.5) * 0.7;
	float n1 = cfbm(u1, 5);
	float d1 = smoothstep(th - 0.04, th + 0.22, n1);
	float core = smoothstep(th + 0.08, th + 0.42, n1);
	vec3 cc = mix(cloud_lit, cloud_dark, core * 0.35);
	return mix(col, mix(cc, hz, aerial * 0.55), d1 * thin * 0.92);
}

vec3 clouds_lit(vec3 col, float a, float b, float thin, vec3 hz, float aerial) {
	float th = cloud_thresh() + 0.02;
	// a thin high veil behind, for depth
	vec2 u2 = cloud_uv(a, b * 0.7, 0.5) * vec2(6.0, 13.0) + vec2(9.0, 2.0);
	float d2 = smoothstep(0.46, 0.86, cfbm(u2, 3)) * 0.40;
	col = mix(col, mix(cloud_lit, hz, aerial * 0.7), d2 * thin);
	vec2 u = cloud_uv(a, b, 1.0) * 7.0;
	u += (vec2(cnoise(u * 2.1 + 1.3), cnoise(u * 2.1 + 8.9)) - 0.5) * 0.30;
	// the body (3 octaves) and the billows that break its outline
	float body = cfbm(u, 3);
	float n = body + (cfbm(u * 8.3 + 2.0, 3) - 0.44) * 0.16;
	float d = smoothstep(th - 0.05, th + 0.13, n);
	// self-shadow: the body a step and a longer step toward the sun. More
	// cloud that way than here = this side faces away and sits in shade.
	float s1 = cfbm(u + CLOUD_SUN * 0.16, 3);
	float s2 = cfbm(u + CLOUD_SUN * 0.42, 3);
	float lit = clamp((body - s1) * 5.5 + 0.72, 0.0, 1.0);
	lit *= 1.0 - 0.35 * smoothstep(th - 0.05, th + 0.20, s2);
	// thick middles are a little darker from below as well
	lit *= 1.0 - 0.25 * smoothstep(th + 0.10, th + 0.40, body);
	vec3 shade = mix(cloud_dark, cloud_lit, 0.22);
	vec3 cc = mix(shade, cloud_lit, lit);
	// the rim: thin edges on the sun side glow past the lit colour
	float rim = d * (1.0 - d) * 4.0 * clamp((body - s1) * 9.0 + 0.5, 0.0, 1.0);
	cc = min(cc + (vec3(1.0) - cc) * rim * 0.40, vec3(1.0));
	return mix(col, mix(cc, hz, aerial * 0.5), d * thin);
}

#ifdef SKY_DEPTH
// ---------------------------------------------------------------------------
// SKY DEPTH (ours; Settings.sky_depth, docs/ascension/README.md "Sky depth").
// Style 2's clouds given a thickness. The plane is a ceiling at one height; a
// layer k times as high meets the same view ray k times as far along it, so
// sampling the SAME cloud field at a few heights shows a cloud's side as well
// as its base, and the two slide against each other as the camera moves. The
// field says how tall the cloud stands over each point of the plane (DEEP_RISE):
// a ray that enters at the base sees the dark underside, one that enters
// higher up sees the lit flank. Front to back, DEEP_STEPS samples, no loop
// over distance. Compiled in only when the key is on (SkyBackdrop.defines_for).
uniform vec3 cloud_shade = vec3(0.45, 0.50, 0.60);   // CloudLook.shades_of
uniform vec3 cloud_mid = vec3(0.74, 0.76, 0.82);
uniform vec2 cloud_sun = vec2(0.6216, 0.7833);        // toward the scene's sun, sheet space
uniform float cloud_back = 0.0;      // 1 = the camera looks at the sun, -1 = away from it
const int DEEP_STEPS = 4;
const float DEEP_THICK = 0.26;       // the tallest cloud, as a share of the ceiling's height
const float DEEP_RISE = 0.24;        // how much denser the field must be at the full height

// cfbm whose finer octaves fade out as they shrink under a pixel: far clouds
// go smooth instead of shimmering. `fw` = lattice units per pixel.
float dfbm3(vec2 p, float fw) {
	float v = 0.5 * cnoise(p);
	p = CLOUD_OCT * p + vec2(11.3, 4.7);
	v += 0.25 * mix(cnoise(p), 0.5, smoothstep(0.25, 0.8, fw * 2.0));
	p = CLOUD_OCT * p + vec2(11.3, 4.7);
	return v + 0.125 * mix(cnoise(p), 0.5, smoothstep(0.25, 0.8, fw * 4.0));
}

// The cloud's colour at a light level 0..1: shade, the theme's own cloud
// colour, lit. Three stops keep the painted hue in the middle tones.
vec3 deep_tone(float l) {
	return l < 0.5 ? mix(cloud_shade, cloud_mid, l * 2.0) : mix(cloud_mid, cloud_lit, l * 2.0 - 1.0);
}

vec3 clouds_deep(vec3 col, float a, float b, vec3 hz) {
	float d = dome_d(a, b);
	float p = PLANE_Z / max(PLANE_Z - d, 26.0);
	// the view ray along the plane, in sheet units per unit of height
	float lat = a * p * 0.5;
	float fwd = p * 256.0;
	vec2 ray = vec2(lat * sky_cos + fwd * sky_sin, fwd * sky_cos - lat * sky_sin) / SHEET;
	vec2 org = scroll / SHEET;
	// lattice units per screen row, the plane's fastest direction
	float fw = 7.0 / SHEET * 256.0 * p * p / PLANE_Z
		* REF_H / max(horizon_frac * view_px.y, 1.0);
	// distance: the haze thickens with the length of the ray
	float far = smoothstep(1.2, 5.0, p);
	float gone = 1.0 - smoothstep(2.8, 6.0, p);
	if (gone <= 0.0) {
		return col;
	}
	// the high layer: thin streaks far above, half the drift, seen between
	// the cumulus
	vec2 u2 = (org * 0.5 + ray) * vec2(6.0, 13.0) + vec2(9.0, 2.0);
	float veil = smoothstep(0.44, 0.84, dfbm3(u2, fw * 1.8)) * 0.42;
	col = mix(col, mix(cloud_lit, hz, far * 0.7), veil * gone);

	float th = cloud_thresh() + 0.03 + 0.05 * far;
	vec2 u0 = (org + ray) * 7.0;
	vec2 warp = (vec2(cnoise(u0 * 2.1 + 1.3), cnoise(u0 * 2.1 + 8.9)) - 0.5) * 0.30;
	u0 += warp;
	// the climb: far rays are nearly level, so the same thickness spans more
	// of the plane; held back there so four samples still overlap
	vec2 climb = ray * 7.0 * DEEP_THICK / (1.0 + 0.35 * (p - 1.0)) / float(DEEP_STEPS - 1);
	float trans = 1.0;
	float acc = 0.0;
	float fine = 0.0;
	float n0 = 0.0;
	for (int i = 0; i < DEEP_STEPS; i++) {
		float h = float(i) / float(DEEP_STEPS - 1);
		float n = dfbm3(u0 + climb * float(i), fw);
		if (i == 0) {
			n0 = n;
			float f1 = 1.0 - smoothstep(0.04, 0.22, fw);
			if (f1 > 0.0) {
				fine = (dfbm3(u0 * 8.3 + 2.0, fw * 8.3) - 0.44) * 0.16 * f1;
			}
		}
		// how far the cloud's top stands over this height
		float cut = th + DEEP_RISE * h;
		float dens = smoothstep(cut - 0.05, cut + 0.12, n + fine);
		// thick cloud overhead darkens the base; its thin edge lets light through
		float heavy = smoothstep(th + 0.01, th + 0.31, n + fine * 0.7);
		acc += trans * dens * mix(1.0 - 0.95 * heavy, 0.70 + 0.30 * h, smoothstep(0.0, 0.8, h));
		trans *= 1.0 - dens;
		if (trans < 0.02) {
			break;
		}
	}
	float cover = 1.0 - trans;
	if (cover > 0.001) {
		// the flank toward the sun against the flank away from it
		float side = clamp((n0 - fine * 0.5 - dfbm3(u0 + cloud_sun * 0.28, fw)) * 4.0, -1.0, 1.0);
		vec3 cc = deep_tone(clamp(acc / cover + side * 0.45 + 0.02, 0.0, 1.0));
		// a bright rim on thin edges, strongest against the sun
		float rim = cover * (1.0 - cover) * 4.0 * (0.15 + 0.30 * cloud_back + 0.35 * max(side, 0.0));
		cc += (vec3(1.0) - cc) * max(rim, 0.0) * 0.6;
		col = mix(col, mix(cc, hz, far * 0.80), cover * gone);
	}
	return col;
}
#endif

vec3 clouds_cirrus(vec3 col, float a, float b, float thin, vec3 hz, float aerial) {
	// streaks: noise stretched 5:1 along one direction, bent by a slow warp
	vec2 u = cloud_uv(a, b * 0.6, 0.45) * 3.0;
	vec2 w = vec2(cnoise(u * 2.2 + 2.0), cnoise(u * 2.2 + 13.0)) - 0.5;
	vec2 q = mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80)) * (u + w * 0.75);
	float n = cfbm(q * vec2(2.8, 8.5), 5);
	float patchy = smoothstep(0.22, 0.50, cfbm(u * 0.6 + 40.0, 2));
	float d = smoothstep(0.36, 0.72, n) * patchy * 0.85;
	vec3 hi = min(cloud_lit * 1.08 + 0.03, vec3(1.0));
	col = mix(col, mix(hi, hz, aerial * 0.7), d * thin);
	// small low puffs, sparse, at the sheet's own rate
	vec2 u1 = cloud_uv(a, b, 1.0) * 14.0 + vec2(1.0, 6.0);
	float n1 = cfbm(u1, 4);
	float th = cloud_thresh() + 0.10;
	float d1 = smoothstep(th, th + 0.20, n1);
	float lit = clamp((n1 - cfbm(u1 + CLOUD_SUN * 0.12, 2)) * 5.0 + 0.6, 0.0, 1.0);
	vec3 cc = mix(cloud_dark, cloud_lit, lit);
	return mix(col, mix(cc, hz, aerial * 0.5), d1 * thin * 0.85);
}

// One sheet layer, painterly. `c` and `cs` are the PREMULTIPLIED sheet at the
// warped position and a step toward the sun, both from a higher mip.
vec3 painterly_over(vec3 col, vec4 c, vec4 cs, vec2 uv, float fade) {
	vec3 rgb = c.rgb / max(c.a, 0.02);
	float n = cfbm(uv * 22.0, 4);
	// erode the edge with noise: a wide soft ramp in place of the art's rim
	float al = smoothstep(0.06, 0.80, c.a + (n - 0.47) * 0.42 * smoothstep(0.0, 0.25, c.a));
	float sh = clamp((c.a - cs.a) * 2.2, -1.0, 1.0);
	rgb = mix(rgb, cloud_lit, max(sh, 0.0) * 0.55);
	rgb = mix(rgb, cloud_dark, max(-sh, 0.0) * 0.40);
	return mix(col, rgb, al * fade);
}

vec2 painterly_warp(vec2 uv) {
	return (vec2(cnoise(uv * 5.0 + 3.7), cnoise(uv * 5.0 + 17.9)) - 0.5) * 0.085
		+ (vec2(cnoise(uv * 17.0 + 1.1), cnoise(uv * 17.0 + 23.3)) - 0.5) * 0.022;
}

const float PAINT_LOD = 2.0;          // mip levels of softening
const float PAINT_SUN_STEP = 0.022;   // sheet units toward the sun


void sky() {
	if (AT_CUBEMAP_PASS) {
		// No screen to be screen-space in. Ambient is set from a colour in
		// Main anyway; this only keeps any radiance probe sane.
		COLOR = srgb_to_linear(flat_color) * brightness;
	} else {
		float h = max(horizon_frac, 0.001);
		// Below the band the engine paints NOTHING: it relies on terrain
		// covering every row past horizon_row. In-game that reliance is real —
		// the sky is mode 0 (FUN_00450350 sets DAT_00884c59 = 0), which never
		// flat-fills (0x494280 only memsets colour 0x8853ca for modes 1/2, the
		// menu paths) and hands straight to the cloud renderer. At the engine's
		// NATIVE modes the flat-sea silhouette dips at most ~14 rows below
		// horizon_row, in the far corners only (oracle projector, mode 2:
		// deepest dip row 349 vs horizon_row 335), so nothing readable was
		// ever exposed. Our windows are WIDER than any native mode at the same
		// per-mode f, so the quadratic curvature dip at the frame edges opens
		// a real gap there — rows the original never rendered. The plane's own
		// maths stays defined well past the band (the vanishing line sits at
		// b = 269, 1.345x horizon_row), so we keep EVALUATING it below the
		// band instead of fading at the band's bottom row: the clouds continue
		// to the sea silhouette exactly as the reference footage shows, and no
		// screen row carries an edge. This is a CHOSEN completion of the
		// engine's projection for aspects it never drew, not a decode.
		// (Clamping the row parameter instead SMEARS the sheet into streaks —
		// that is what an early globe render showed; and fading at the band
		// bottom is what painted the hard line the playtester reported over open sea.)
		float below = SCREEN_UV.y / h;
		float w = max(1.0 - left_frac, 0.001);
		float a = (SCREEN_UV.x - (left_frac + w * 0.5)) * REF_W / w;
		float b = below * REF_H;

		vec3 col = flat_color;
#ifdef SKY_MESH_CHECK
		bool mesh_bad = false;
#endif
		if (base_on) {
			// The base gradient exists only over the band (the D3D build
			// stretches Dsky0-<x>b.PNG across rows 0..horizon_row); below it
			// we hold its bottom row, the gradient's own horizon haze.
			vec2 bu = vec2(SCREEN_UV.x, min(below, 1.0));
			col = tex_point ? fetch_clamp(sky_base, bu).rgb : texture(sky_base, bu).rgb;
		}
#ifndef SKY_NO_CLOUDS
		if (cloud_mode != 0 && layers >= 1) {
			// horizon thinning and aerial perspective, shared by every mode
			float thin = 1.0 - smoothstep(0.55, 1.06, below);
			float aerial = smoothstep(0.30, 1.0, below);
			vec3 hz = base_on ? texture(sky_base, vec2(SCREEN_UV.x, 1.0)).rgb : flat_color;
#ifdef SKY_DEPTH
			// its own thinning: it reaches further down than the flat styles
			if (cloud_mode == 2) {
				col = clouds_deep(col, a, b, hz);
			} else
#endif
			if (thin > 0.0) {
				if (cloud_mode == 1) {
					col = clouds_soft(col, a, b, thin, hz, aerial);
				} else if (cloud_mode == 2) {
					col = clouds_lit(col, a, b, thin, hz, aerial);
				} else if (cloud_mode == 4) {
					col = clouds_cirrus(col, a, b, thin, hz, aerial);
				} else if (lens_mesh) {
					vec2 p = vec2(SCREEN_UV.x * 640.0, below * 180.0);
					vec3 w;
					int t = mesh_find(p, w);
					if (t >= 0) {
						ivec3 id = MESH_TRIS[t];
						float fade = mesh_fade[id.x] * w.x + mesh_fade[id.y] * w.y
								+ mesh_fade[id.z] * w.z;
						vec2 ua = mesh_uv_a[id.x] * w.x + mesh_uv_a[id.y] * w.y + mesh_uv_a[id.z] * w.z;
						vec2 wa = ua + painterly_warp(ua);
						col = painterly_over(col, textureLod(clouds_a, wa, PAINT_LOD),
							textureLod(clouds_a, wa + CLOUD_SUN * PAINT_SUN_STEP, PAINT_LOD), ua, fade);
						if (layers >= 2) {
							vec2 ub = mesh_uv_b[id.x] * w.x + mesh_uv_b[id.y] * w.y + mesh_uv_b[id.z] * w.z;
							vec2 wb = ub + painterly_warp(ub + 0.5);
							col = painterly_over(col, textureLod(clouds_b, wb, PAINT_LOD),
								textureLod(clouds_b, wb + CLOUD_SUN * PAINT_SUN_STEP, PAINT_LOD), ub, fade);
						}
					}
				} else {
					vec2 ua = plane_uv(a, b);
					vec2 wa = ua + painterly_warp(ua);
					float la = PAINT_LOD + depth_bias(a, b);
					col = painterly_over(col, textureLod(clouds_a, wa, la),
						textureLod(clouds_a, wa + CLOUD_SUN * PAINT_SUN_STEP, la), ua, thin);
					if (layers >= 2) {
						float b2 = b * layer_b_scale;
						vec2 ub = plane_uv(a, b2);
						vec2 wb = ub + painterly_warp(ub + 0.5);
						col = painterly_over(col, textureLod(clouds_b, wb, la),
							textureLod(clouds_b, wb + CLOUD_SUN * PAINT_SUN_STEP, la), ub, thin);
					}
				}
			}
		} else
#endif
#ifndef SKY_ONLY_PLANE
		if (lens_mesh) {
			vec2 p = vec2(SCREEN_UV.x * 640.0, below * 180.0);
			vec3 w;
			int t = mesh_find(p, w);
			if (t >= 0) {
				ivec3 id = MESH_TRIS[t];
				float fade = mesh_fade[id.x] * w.x + mesh_fade[id.y] * w.y
						+ mesh_fade[id.z] * w.z;
#ifdef SKY_MESH_CHECK
				vec3 wr;
				if (mesh_find_ref(p, wr) != t || any(greaterThan(abs(wr - w), vec3(1e-6)))) {
					mesh_bad = true;
				}
#endif
				// PREMULTIPLIED `over`, as below, but the layer is scaled by
				// the vertex alpha first (premult rgb and a both x fade).
				if (layers >= 1) {
					vec4 c = mesh_layer(clouds_a, mesh_uv_a[id.x], mesh_uv_a[id.y],
						mesh_uv_a[id.z], t, w, fade);
					col = col * (1.0 - c.a) + c.rgb;
				}
				if (layers >= 2) {
					vec4 c = mesh_layer(clouds_b, mesh_uv_b[id.x], mesh_uv_b[id.y],
						mesh_uv_b[id.z], t, w, fade);
					col = col * (1.0 - c.a) + c.rgb;
				}
			}
#ifdef SKY_MESH_CHECK
			else {
				vec3 wr;
				if (mesh_find_ref(p, wr) >= 0) {
					mesh_bad = true;
				}
			}
#endif
		}
#ifndef SKY_ONLY_MESH
		else
#endif
#endif
#ifndef SKY_ONLY_MESH
		{
		// PREMULTIPLIED `over` — Main._load_background premultiplies the cloud
		// sheets before generating mips, so `c.rgb` already carries its own
		// alpha and must not be multiplied again.
		if (layers >= 1) {
			vec4 c = tex_point ? fetch_wrap(clouds_a, plane_uv(a, b))
				: texture(clouds_a, plane_uv(a, b), depth_bias(a, b));
			col = col * (1.0 - c.a) + c.rgb;
		}
		if (layers >= 2) {
			float b2 = b * layer_b_scale;
			vec4 c = tex_point ? fetch_wrap(clouds_b, plane_uv(a, b2))
				: texture(clouds_b, plane_uv(a, b2), depth_bias(a, b2));
			col = col * (1.0 - c.a) + c.rgb;
		}
		}
#endif
		// The storm remaps the SKY's texels (the cloud rasteriser's own
		// reads), before the elimination flash is laid over the band.
		if (storm_row >= 0.0) {
			col = storm_remap(col);
		}
#ifndef SKY_NO_STYLES
		if (style_mask != 0 && below < 1.6) {
			// the base gradient's bottom row is the horizon haze colour
			vec3 hc = base_on ? texture(sky_base, vec2(SCREEN_UV.x, 1.0)).rgb : flat_color;
			hc = mix(hc, vec3(0.88, 0.90, 0.94), 0.55);
			col = ascension_sky(col, below, a, b, hc, SCREEN_UV);
		}
#endif
		col *= fog_dim;
		if (ember_dim > 0.0 || ember.a > 0.0) {
			float w = mix(0.7, 1.0, clamp(below, 0.0, 1.0));
			float lum = dot(col, vec3(0.30, 0.59, 0.11));
			col = mix(col * (1.0 - ember_dim * w), ember.rgb * (0.4 + lum), ember.a * w);
		}
		// The quad's rect is rows viewport_y .. + horizon_rows — the band.
		if (flash.a > 0.0 && below <= 1.0) {
			col = mix(col, flash.rgb, flash.a);
		}
		COLOR = srgb_to_linear(col) * brightness;
#ifdef SKY_MESH_CHECK
		if (mesh_bad) {
			COLOR = vec3(1.0, 0.0, 1.0);
		}
#endif
	}
}
