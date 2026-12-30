// GROUND SCATTER (OURS, Ascension; render/GroundScatter.gd).
//
// One MultiMesh per terrain chunk, drawn UNLIT like everything else here. The
// instances live in chunk-local coordinates under a node that sits where the
// chunk's ring instance sits, so the rebase ring moves them for free; this
// shader only has to do what render/terrain.gdshader does to the ground they
// stand on, so a tuft keeps its feet in the grass:
//
//   * the curvature drop, per vertex, with the same uniforms and the same
//     formula (copied each camera move by GroundScatter.copy_frame), and
//   * the drawn-region cut, tested at the INSTANCE origin so a tuft is in or
//     out as a whole (the ground is cut by cell; a tuft stands in one cell).
//
// Plus a distance thinning: past fade_start cells from the focus an instance
// survives only if its own random number (INSTANCE_CUSTOM.y) is under a ramp
// that reaches zero at fade_end. Dropped instances collapse to a point in the
// vertex stage, so they cost no fragments.
//
// INSTANCE_CUSTOM.x = atlas tile (0 grass, 1 flower, 2 pebble, 3 twig).
// Instance COLOR is an sRGB tint; a flower's tint colours only its petals
// (texels with red >= 0.9), its stem keeps the atlas green.
shader_type spatial;
#ifdef HQ_LIT
render_mode cull_disabled, world_vertex_coords;
#include "res://render/hq_light.gdshaderinc"
#ifdef HQ_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#else
render_mode unshaded, cull_disabled, world_vertex_coords;
#endif

uniform sampler2D atlas : source_color, filter_linear, repeat_disable;
uniform float tiles = 4.0;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform bool region_on = false;
uniform float region_t = 1.0;
uniform bool region_a_quad = false;
uniform vec4 region_a_p = vec4(25.0, 0.0, 0.0, 0.0);
uniform bool region_b_quad = false;
uniform vec4 region_b_p = vec4(25.0, 0.0, 0.0, 0.0);

// Fog of war, as terrain.gdshader's TERRAIN_FOG: fog_tex holds 0 (unexplored)
// or 32 per cell corner, bilinear; the ground is darkened by fade0 row
// floor(fog) as exp2(2.2 * (row - 32) / 16). A tuft takes the same factor at its
// own position and vanishes where the ground is still fully unexplored.
uniform bool use_fog = false;
uniform sampler2D fog_tex : filter_linear, repeat_enable;
uniform float fog_size = 128.0;

uniform float fade_start = 24.0;
uniform float fade_end = 40.0;
// The ground look's fields (render/ground_fx.gdshaderinc, set by
// GroundScatter.set_ground_fields): worn paths and disturbed earth carry no
// clutter, so a path reads as one thing from the terrain up, and fresh-turned
// soil has no tufts on it. The same ramps the terrain applies.
uniform bool suppress_on = false;
uniform sampler2D wear_tex : filter_linear, repeat_enable;
uniform sampler2D disturb_tex : filter_linear, repeat_enable;
uniform float wear_lo = 0.06;
uniform float wear_hi = 0.85;

// OURS (Settings.wind): grass and flowers bend, in cells at one cell of height.
uniform float wind = 0.0;

varying vec2 v_uv;
varying vec3 v_col;
varying flat float v_tile;
varying flat float v_fogmul;

float region_sd(bool is_quad, vec4 p, float rx, float along) {
	if (!is_quad) {
		return length(vec2(rx, along)) - p.x;
	}
	float hw = mix(p.z, p.w, clamp((along - p.x) / (p.y - p.x), 0.0, 1.0));
	return max(max(p.x - along, along - p.y), abs(rx) - hw);
}

bool region_test(vec2 wxz) {
	vec2 cell = floor(wxz) + vec2(0.5);
	vec2 d = cell - curve_focus;
	float rx = dot(d, curve_right_w);
	float along = dot(d, curve_fwd_w);
	float sd = region_sd(region_b_quad, region_b_p, rx, along);
	if (region_t < 1.0) {
		sd = mix(region_sd(region_a_quad, region_a_p, rx, along), sd, region_t);
	}
	return sd <= 0.0;
}

void vertex() {
	vec3 org = MODEL_MATRIX[3].xyz;
	float dist = length(org.xz - curve_focus);
	float keep = 1.0 - smoothstep(fade_start, fade_end, dist);
	if (suppress_on) {
		// At the instance's own grid point (grid x -> +X, grid y -> -Z), the
		// terrain's texel convention ((g + 0.5) / 128).
		vec2 fuv = (vec2(org.x, -org.z) + 0.5) / 128.0;
		float w = smoothstep(wear_lo, wear_hi, texture(wear_tex, fuv).r);
		float d = smoothstep(0.0, 0.7, texture(disturb_tex, fuv).r);
		keep *= 1.0 - max(w, d);
	}
	bool vis = INSTANCE_CUSTOM.y <= keep;
	if (vis && curve_k > 0.0 && region_on) {
		vis = region_test(org.xz);
	}
	v_fogmul = 1.0;
	if (vis && use_fog) {
		float fog = texture(fog_tex, (vec2(org.x, -org.z) + 0.5) / fog_size).r * 255.0;
		if (fog < 1.0) {
			vis = false;
		}
		v_fogmul = exp2(2.2 * (floor(fog + 0.01) - 32.0) / 16.0);
	}
	if (vis && wind > 0.0 && INSTANCE_CUSTOM.x < 1.5) {
		float h = max(VERTEX.y - org.y, 0.0);
		float gust = 0.6 + 0.4 * sin(TIME * 0.45 - dot(org.xz, vec2(0.16, 0.11)));
		VERTEX.xz += wind * h * gust * (0.5 + 0.5 * sin(TIME * 2.4
			+ dot(org.xz, vec2(1.1, 1.9)))) * vec2(0.79, -0.61);
	}
	if (!vis) {
		VERTEX = org;               // degenerate: no fragments at all
	} else if (curve_k > 0.0) {
		vec2 d = VERTEX.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * VERTEX.y;
		float drop = curve_k * (xv * xv + zv * zv);
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
	}
	v_tile = INSTANCE_CUSTOM.x;
	v_uv = vec2((UV.x + INSTANCE_CUSTOM.x) / tiles, UV.y);
	// COLOR is authored sRGB; ALBEDO is linear.
	v_col = pow(COLOR.rgb, vec3(2.2));
}

void fragment() {
	vec4 t = texture(atlas, v_uv);
	if (t.a < 0.5) {
		discard;
	}
	vec3 c = t.rgb * v_col;
	if (v_tile > 0.5 && v_tile < 1.5) {
		// Flower: tint the petals only.
		c = mix(t.rgb, t.rgb * v_col, step(0.9, t.r));
	}
	ALBEDO = c * v_fogmul;
#ifdef HQ_LIT
	// OURS (Settings.quality "high"): lit as the flat ground it stands on, so a
	// tuft takes the same sun and the same shadows as the grass around it.
	NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
#ifdef HQ_RAYS
	rt_spec = SPECULAR;
#endif
	IRRADIANCE = vec4(hq_ambient(vec3(0.0, 1.0, 0.0), HQ_GROUND_TINT), 1.0);
#endif
}
