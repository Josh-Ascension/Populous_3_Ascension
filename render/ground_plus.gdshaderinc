// THE GROUND, SECOND PASS (OURS, Ascension; docs/ascension/README.md "Ground
// v2", docs/ascension/research_ground.md shortlist 1-4). Included by
// terrain.gdshader under TERRAIN_GROUND_PLUS, which TerrainMaterial.defines_for
// sets when any of the six look keys below is on (render/GroundPlus.gd records
// them on the material as the `ground_plus` bit mask). Each key has ITS OWN
// define as well, so a key that is off compiles no code and no texture tap, and
// the Faithful terrain compiles none of this file:
//
//   TERRAIN_GP_MACRO      ground_macro     slow lush / dry patches
//   TERRAIN_GP_EDGES      ground_edges     crisp, ragged grass edges
//   TERRAIN_GP_CLOUD      cloud_shadows    drifting cloud shadows (land and sea)
//   TERRAIN_CONTACT       ground_contact   soil aprons and soft shade under
//                                          buildings, trees and stones
//                                          (render/GroundContact.gd)
//   TERRAIN_GROUND_LIGHT  ground_shade     the models' light on the ground:
//                                          relief from the smooth normal, the
//                                          sky's cast in the shade, horizon haze
//   TERRAIN_GROUND_DETAIL ground_material  material detail layers up close
//
// Colour only. Nothing in sim/ reads any of it, none of it is saved, and every
// tone is the THEME'S OWN: the soil and grass tones are read off the level's
// bigf0 ramp (GroundPlus.theme_tones) and the sky's from the level's sky art
// (the asc_sky / asc_horizon globals the Ascension model shade already uses).
// It does not depend on the older ground pass (TERRAIN_GROUND_FX).

// One 256x256 RGBA noise sheet, tileable in every channel, read at whole-number
// repeats over the 128-cell torus (tools/make_ground_art.py): R macro, G cloud,
// B and A two mid noises.
uniform sampler2D gp_noise : filter_linear_mipmap, repeat_enable;
// The theme's bare soil and its grass, LINEAR (GroundPlus.theme_tones): the
// least-green and the most-green eighth of bigf0's land rows.
uniform vec3 gp_soil = vec3(0.42, 0.30, 0.18);
uniform vec3 gp_grass = vec3(0.20, 0.28, 0.08);
// Their greenness q = (g - r) / (r + g + b).
uniform float gp_qs = -0.13;
uniform float gp_qg = 0.14;
// 1 on a theme that HAS grass (its greenest rows are green, and greener than
// its soil), 0 on sand, ash, rock and snow themes: the readers that move a
// colour between soil and grass do nothing there.
uniform float gp_grass_k = 1.0;

const vec3 GP_Y = vec3(0.299, 0.587, 0.114);
// The models' sun (model.gdshader sun_dir), in the flat world's axes.
uniform vec3 gp_sun = vec3(0.5774, 0.5774, 0.5774);   // GroundPlus.apply (one_sun)


// Grass fraction 0..1 of a linear ground colour, on the theme's own axis.
float gp_green(vec3 c) {
	float q = (c.g - c.r) / max(c.r + c.g + c.b, 1e-4);
	return clamp((q - gp_qs) / max(gp_qg - gp_qs, 0.02), 0.0, 1.0) * gp_grass_k;
}


// Move a colour whose grass fraction is `f` to grass fraction `f2`, along the
// theme's soil -> grass line (a ratio of the two blends, so the pixel keeps
// its own shading and grain).
vec3 gp_regreen(vec3 c, float f, float f2) {
	vec3 a = mix(gp_soil, gp_grass, f);
	vec3 b = mix(gp_soil, gp_grass, f2);
	return c * clamp(b / max(a, vec3(0.004)), vec3(0.4), vec3(2.5));
}


#ifdef TERRAIN_GP_MACRO
// MACRO VARIATION: patches some 8-12 cells across drift lusher (toward the
// theme's grass, a little deeper) or drier (toward its soil, a little paler).
// The hue part acts on grass only; the value part on every ground.
uniform float gp_macro_k = 1.0;

vec3 gp_macro(vec3 c, vec2 g, float soilw) {
	float m = texture(gp_noise, g / 128.0).r;
	float t = clamp((m - 0.5) * 2.8, -1.0, 1.0) * gp_macro_k * soilw;
	float f = gp_green(c);
	float l = max(dot(c, GP_Y), 1e-4);
	vec3 gch = gp_grass / max(dot(gp_grass, GP_Y), 1e-4);
	vec3 sch = gp_soil / max(dot(gp_soil, GP_Y), 1e-4);
	vec3 lush = mix(c, gch * l, 0.30 * f) * 0.93;
	vec3 dry = mix(c, sch * l, 0.22 * f) * 1.07;
	return t > 0.0 ? mix(c, lush, t) : mix(c, dry, -t);
}
#endif


#ifdef TERRAIN_GP_EDGES
// CRISP GRASS EDGES: the ground's grass fraction is sharpened round a noisy
// threshold, so grass ends in a ragged fringe against soil and sand instead of
// a blur. The band widens with the pixel's footprint (no aliasing far away).
// Only where the fraction really CHANGES across the ground (its screen
// derivative, per cell): a broad plain that sits half way between the theme's
// soil and grass (level 3's pale sand) has no edge to sharpen, and thresholding
// it paints green blotches.
uniform float gp_edges_k = 1.0;

vec3 gp_edges(vec3 c, vec2 g, float fw, float soilw) {
	float f = gp_green(c);
	float slope = fwidth(f) / max(fw, 1e-4);          // change per cell
	float border = smoothstep(0.05, 0.22, slope);
	float nn = (texture(gp_noise, g * (5.0 / 128.0)).b - 0.5) * 0.4
		+ (texture(gp_noise, g * (17.0 / 128.0)).a - 0.5) * 0.2
			* (1.0 - smoothstep(0.04, 0.12, fw));
	float h = mix(0.08, 0.45, clamp(fw * 3.0, 0.0, 1.0));
	float fs = smoothstep(0.56 - h, 0.56 + h, f + nn);
	// Asymmetric: the grass side goes fully crisp, the soil side only a
	// third of the way (a plain of pale sand must not pale further).
	float k = gp_edges_k * soilw * gp_grass_k * border * (fs > f ? 1.0 : 0.35);
	return gp_regreen(c, f, mix(f, fs, k));
}
#endif


#ifdef TERRAIN_GP_CLOUD
// CLOUD SHADOWS: one soft drifting layer over land and sea. The drift is TIME
// times gp_cloud_speed, which GroundPlus sets to 0 when the sky's own wind is
// off (--gfx sky_wind=0), so an A/B render holds still.
uniform float gp_cloud_k = 0.24;
uniform float gp_cloud_speed = 0.35;        // cells per second
uniform vec2 gp_cloud_dir = vec2(0.94, 0.34);

float gp_cloud(vec2 g) {
	vec2 p = (g + gp_cloud_dir * (TIME * gp_cloud_speed)) / 128.0;
	float n = texture(gp_noise, p).g;
	return 1.0 - gp_cloud_k * smoothstep(0.50, 0.72, n);
}
#endif


#ifdef TERRAIN_CONTACT
// THE CONTACT FIELD (render/GroundContact.gd): a 256x256 torus texture, two
// texels a cell (texel i sits on grid coordinate i / 2).
//   R  occlusion: soft shade at a building's walls and under trees and stones
//   G  apron: trodden bare ground round a building
uniform sampler2D contact_tex : filter_linear, repeat_enable;
uniform float gp_contact_occ = 0.42;
uniform float gp_contact_apron = 0.85;

vec2 gp_contact_at(vec2 g) {
	return texture(contact_tex, (g + 0.25) / 128.0).rg;
}

// The apron: the theme's soil on grass, packed darker ground elsewhere, its
// edge frayed by the mid noise. Before paths and scars (they lie on top).
vec3 gp_apron(vec3 c, vec2 ct, vec2 g, vec2 dgx, vec2 dgy, float rock) {
	// Nothing stands near most pixels: they leave here, one tap spent. (The
	// noise tap below sits in the branch, so it takes explicit derivatives.)
	if (ct.g <= 0.004) {
		return c;
	}
	float n = textureGrad(gp_noise, g * (9.0 / 128.0), dgx * (9.0 / 128.0),
		dgy * (9.0 / 128.0)).a;
	float a = smoothstep(0.30, 0.62, ct.g * (0.3 + 1.4 * n)) * gp_contact_apron
		* (1.0 - rock);
	float l = max(dot(c, GP_Y), 1e-4);
	float f = gp_green(c);
	vec3 sch = gp_soil / max(dot(gp_soil, GP_Y), 1e-4);
	vec3 earth = mix(vec3(1.0), sch, 0.55) * l * 0.90;
	vec3 packed = c * 0.92;
	return mix(c, mix(packed, earth, f), a);
}

// The shade, last on the land (it darkens whatever lies there).
vec3 gp_occlude(vec3 c, vec2 ct) {
	float o = ct.r * ct.r * (3.0 - 2.0 * ct.r);
#ifdef TERRAIN_HQ
	o *= 0.4;            // the real shadows and the occlusion pass do most of it
#endif
	return c * (1.0 - gp_contact_occ * o);
}
#endif


#ifdef TERRAIN_GROUND_LIGHT
// ONE LIGHT FOR GROUND AND MODELS. The engine bakes the terrain's sun per cell
// into the bigf0 COLUMN (GlobeMesh.cell_light_at: L = 128 + 0.42 * (gx + gy) on
// raw altitude steps; a higher column is DARKER, about 2x per 60 columns). That
// term lights the faces that look (+x, +y) on the grid, i.e. world (+X, -Z):
// the opposite side in Z from the sun its models are shaded by (model.gdshader
// sun_dir = (1, 1, 1)), so a hill and the hut on it are lit from different
// sides. Here the baked slope term is taken back out of the column (the object
// shadows the engine stamps into the same byte stay) and the MODELS' sun on the
// smooth normal is put in its place - still as a bigf0 column, so the shade
// keeps the theme's own palette (several themes shift hue along the light
// axis: dark rock goes blue in shade, Inferno red; a plain multiplier would
// lose that). On top: the models' sky cast in the shade and their horizon haze.
#include "res://render/asc_shade.gdshaderinc"
uniform float gp_light_flat = 1.0;      // share of the engine's slope term removed
uniform float gp_light_k = 120.0;       // bigf0 columns per unit of n.sun
uniform float gp_light_cast = 0.6;      // share of the models' sky cast
uniform float gp_light_haze = 1.0;      // share of the models' haze

// The engine's slope term at normal n, in light-column units (0.42 * 256 raw
// altitude units a cell): what cell_light_at added to 128.
float gp_engine_slope(vec3 n) {
	return clamp(107.5 * (n.z - n.x) / max(n.y, 0.05), -127.0, 127.0);
}

// The bigf0 column for this fragment: the engine's, with its slope term
// replaced by the models' sun. Flat ground (n.sun = 0.5774) is unchanged.
float gp_light_column(float cell_light, vec3 n) {
	float ndl = max(dot(n, gp_sun), 0.0);
	float d = -gp_light_k * (ndl - 0.5774);
	// The lit side is compressed toward 45 columns (bigf0 doubles about every
	// 60, and the dark-rock themes run to 5x by column 48): a whole hillside
	// facing the sun must not bleach.
	if (d < 0.0) {
		d = -45.0 * (1.0 - exp(d / 45.0));
	}
	return clamp(cell_light - gp_light_flat * gp_engine_slope(n) + d, 0.0, 255.0);
}

// The sky's cast on ground turned away from the sun.
vec3 gp_light(vec3 c, vec3 n) {
	float ndl = max(dot(n, gp_sun), 0.0);
	float shadow = clamp((0.5774 - ndl) / 0.5774, 0.0, 1.0);
	c *= mix(vec3(1.0), asc_sky.rgb, asc_sky.a * gp_light_cast * shadow * (0.5 + 0.5 * n.y));
	return c;
}

// The models' aerial perspective (asc_shade's last step), on the finished
// surface: `depth` is the view depth in cells.
vec3 gp_haze(vec3 c, float depth) {
	float past = depth - 12.4 - ASC_FOCUS_FADE - ASC_HAZE_START;
	// Nearer than the haze's start (33.4 cells from the eye: the near half of
	// the default view) nothing changes: skip the six pow()s.
	if (past <= 0.0) {
		return c;
	}
	float h = asc_horizon.a * gp_light_haze * (1.0 - exp(-past * ASC_HAZE_RATE));
	vec3 g = mix(pow(max(c, vec3(0.0)), vec3(1.0 / 2.2)),
		pow(max(asc_horizon.rgb, vec3(0.0)), vec3(1.0 / 2.2)), h);
	return pow(g, vec3(2.2));
}
#endif


#ifdef TERRAIN_HQ
// The lit ground takes the detail normal as a NORMAL (terrain.gdshader's end), so
// under TERRAIN_HQ these functions hand its lean back in one more argument.
uniform float gp_hq_bump = 0.9;
#define GP_DN_OUT , inout vec2 gp_hq_dn
#define GP_DN , gp_hq_dn
#else
#define GP_DN_OUT
#define GP_DN
#endif


#ifdef TERRAIN_GROUND_DETAIL
// MATERIAL DETAIL LAYERS. Four tileable layers (grass, soil, sand, snow), each
// RGBA = (luminance about mid-grey, height, normal x, normal y), carrying NO
// hue: the theme's bigf0 colour stays the colour. A pixel takes two layers
// (A: grass on a grass theme, snow on any other; B: the theme's bare ground,
// soil or sand), each at two unrelated scales, and blends them by HEIGHT, so
// the lower material shows first in the gaps of the higher. Fades out before a
// pixel spans a few texels of the coarse scale: the far views pay one branch.
uniform sampler2DArray gp_detail : filter_linear_mipmap, repeat_enable;
uniform float gp_layer_a = 0.0;
uniform float gp_layer_b = 1.0;
uniform float gp_detail_k = 0.30;       // luminance amplitude
uniform float gp_detail_bump = 0.48;    // shade from the detail normal
uniform float gp_detail_fine = 0.75;    // repeats per cell, fine scale
uniform float gp_detail_coarse = 0.171875;  // 22 / 128: whole repeats on the torus

vec3 gp_detail_apply(vec3 c, vec2 g, vec2 dgx, vec2 dgy, float fw, float rock,
		float bare GP_DN_OUT) {
	// fw is the pixel's footprint in cells: fine scale gone by ~0.05 (a texel
	// of it is 1/192 cell), coarse by ~0.2.
	float f1 = 1.0 - smoothstep(0.012, 0.05, fw);
	float f2 = 1.0 - smoothstep(0.06, 0.20, fw);
	if (f2 <= 0.0) {
		return c;
	}
	float l = max(dot(c, GP_Y), 1e-4);
	float mx = max(c.r, max(c.g, c.b));
	float sat = (mx - min(c.r, min(c.g, c.b))) / max(mx, 1e-4);
	float snow = smoothstep(0.50, 0.72, l) * (1.0 - smoothstep(0.05, 0.14, sat));
	float f = gp_green(c);
	// A's weight: grass on a grass theme, snow elsewhere; bare ground (aprons,
	// from the contact field) is always B.
	float wa = mix(snow, f, gp_grass_k) * (1.0 - bare);
	vec2 u1 = g * gp_detail_fine;
	// The coarse scale turned by ~31 degrees, so the two never line up.
	vec2 u2 = mat2(vec2(0.857, 0.515), vec2(-0.515, 0.857)) * g * gp_detail_coarse;
	vec2 d2x = mat2(vec2(0.857, 0.515), vec2(-0.515, 0.857)) * dgx * gp_detail_coarse;
	vec2 d2y = mat2(vec2(0.857, 0.515), vec2(-0.515, 0.857)) * dgy * gp_detail_coarse;
	// A layer is sampled only where it can show: the fine scale only where it
	// has not faded (the near half of the default view), and each LAYER only
	// where its weight is not negligible - a sand or rock theme has no layer
	// A at all, so it pays two taps, not four. (textureGrad: the taps sit in
	// branches.)
	vec4 a1 = vec4(0.5);
	vec4 b1 = vec4(0.5);
	vec4 a2 = vec4(0.5);
	vec4 b2 = vec4(0.5);
	if (wa > 0.02) {
		a2 = textureGrad(gp_detail, vec3(u2, gp_layer_a), d2x, d2y);
		if (f1 > 0.0) {
			a1 = textureGrad(gp_detail, vec3(u1, gp_layer_a), dgx * gp_detail_fine, dgy * gp_detail_fine);
		}
	}
	if (wa < 0.98) {
		b2 = textureGrad(gp_detail, vec3(u2, gp_layer_b), d2x, d2y);
		if (f1 > 0.0) {
			b1 = textureGrad(gp_detail, vec3(u1, gp_layer_b), dgx * gp_detail_fine, dgy * gp_detail_fine);
		}
	}
	// Each layer: the two scales' signed parts added, each with its own fade.
	vec4 da = (a1 - 0.5) * f1 + (a2 - 0.5) * (0.8 * f2);
	vec4 db = (b1 - 0.5) * f1 + (b2 - 0.5) * (0.8 * f2);
	// Height-window blend (depth 0.25): the material with the higher surface
	// wins, so a border breaks up at blade / pebble scale.
	float ha = da.g + wa;
	float hb = db.g + (1.0 - wa);
	float top = max(ha, hb) - 0.25;
	float ba = max(ha - top, 0.0);
	float bb = max(hb - top, 0.0);
	float w2 = mix(wa, ba / max(ba + bb, 1e-4), f2);
	vec4 d = mix(db, da, w2);
	float soilw = 1.0 - rock;
	// (The blend picks which layer's surface shows; it does NOT move the hue.
	// Recolouring by it was tried and speckled every plain that sits between
	// the theme's soil and grass - level 3's pale sand - with dark green.)
	// Luminance about 1, and a shade from the detail normal under the sun's
	// ground direction (texture x -> +X, texture y -> +Z).
#ifdef TERRAIN_HQ
	gp_hq_dn = d.ba * (2.0 * gp_hq_bump * soilw);
	return c * (1.0 + d.r * 2.0 * gp_detail_k * soilw);
#endif
	float lum = d.r * 2.0 * gp_detail_k
		+ (d.b * gp_sun.x + d.a * gp_sun.z) * 2.0 * gp_detail_bump;
	return c * (1.0 + lum * soilw);
}
#endif


// --- the three entry points terrain.gdshader calls ----------------------------

// On the land colour after the cliff blend, BEFORE the older ground pass (worn
// paths, disturbed earth, hollows and scars lie on top of all of this).
// `ct` hands the contact field's one tap on to gp_land_post.
vec3 gp_land(vec3 c, vec2 g, vec2 dgx, vec2 dgy, vec3 n, float fw, float rock,
		out vec2 ct GP_DN_OUT) {
	ct = vec2(0.0);
	float soilw = 1.0 - rock;
#ifdef TERRAIN_GP_EDGES
	c = gp_edges(c, g, fw, soilw);
#endif
#ifdef TERRAIN_GP_MACRO
	c = gp_macro(c, g, soilw);
#endif
	float bare = 0.0;
#ifdef TERRAIN_CONTACT
	ct = gp_contact_at(g);
	c = gp_apron(c, ct, g, dgx, dgy, rock);
	bare = smoothstep(0.30, 0.62, ct.g);
#endif
#ifdef TERRAIN_GROUND_DETAIL
	c = gp_detail_apply(c, g, dgx, dgy, fw, rock, bare GP_DN);
#endif
#if defined(TERRAIN_GROUND_LIGHT) && !defined(TERRAIN_HQ)
	c = gp_light(c, n);
#endif
	return c;
}

// On the land colour AFTER the older ground pass.
vec3 gp_land_post(vec3 c, vec2 ct) {
#ifdef TERRAIN_CONTACT
	c = gp_occlude(c, ct);
#endif
	return c;
}

// On the finished surface, land and sea.
vec3 gp_surface(vec3 c, vec2 g, float depth) {
#ifdef TERRAIN_GP_CLOUD
	c *= gp_cloud(g);
#endif
#if defined(TERRAIN_GROUND_LIGHT) && !defined(TERRAIN_HQ)
	c = gp_haze(c, depth);
#endif
	return c;
}
