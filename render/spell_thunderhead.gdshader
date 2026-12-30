// OURS (Ascension; docs/ascension/lightning_cloud.md). The small thunderhead a Lightning
// bolt falls out of, with real depth: each pixel walks a ray through a heap of lumps
// (render/SpellCloud.gd `bolt`) worn into billows by the sky's own 3D cloud noise
// (render/CloudVolume.gd). It gathers by growing out of its middle and goes by being
// eaten away, never by fading, and the strokes light it from inside.
// The curvature drop is applied to the box as a whole, so the ray stays straight.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_front,
	fog_disabled, shadows_disabled, skip_vertex_transform;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler3D vol_shape : filter_linear_mipmap, repeat_enable;
uniform sampler3D vol_detail : filter_linear_mipmap, repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
const int LUMPS = 7;
uniform vec4 lumps[LUMPS];           // centre (wu, from the node) and radius
uniform vec3 box_lo = vec3(-3.0, -0.6, -3.0);
uniform vec3 box_hi = vec3(3.0, 2.2, 3.0);
uniform float seed = 0.0;
uniform float age = 0.0;
uniform float shown = 1.0;           // 0..1 gathered
uniform float fade = 1.0;
uniform float gone = 0.0;            // 0..1 eaten away
uniform float solid = 5.5;
uniform vec4 col_lit : source_color = vec4(0.60, 0.63, 0.74, 1.0);
uniform vec4 col_mid : source_color = vec4(0.23, 0.245, 0.33, 1.0);
uniform vec4 col_dark : source_color = vec4(0.055, 0.055, 0.095, 1.0);
uniform vec4 glow_a = vec4(0.0);     // where a stroke burns inside, and how bright
uniform vec4 glow_b = vec4(0.0);
uniform vec4 glow_col : source_color = vec4(0.66, 0.76, 1.0, 1.0);
uniform vec3 sun = vec3(-0.40, 0.80, 0.45);
uniform int steps = 30;

varying vec3 v_local;
varying flat vec3 v_cam;

void vertex() {
	vec3 node_w = MODEL_MATRIX[3].xyz;
	v_local = mix(box_lo, box_hi, VERTEX + 0.5);
	vec3 mid = node_w + 0.5 * (box_lo + box_hi);
	vec3 drop = dropped(mid) - mid;
	v_cam = INV_VIEW_MATRIX[3].xyz - node_w - drop;
	VERTEX = (VIEW_MATRIX * vec4(node_w + v_local + drop, 1.0)).xyz;
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

// How far inside the heap `p` is: about 1 in the middle of a lump, 0 at its skin.
float heap(vec3 p) {
	float f = 0.0;
	for (int i = 0; i < LUMPS; i++) {
		vec3 d = (p - lumps[i].xyz) / lumps[i].w;
		d.y *= d.y < 0.0 ? 2.6 : 1.0;            // flat underneath, heaped on top
		float k = max(1.0 - dot(d, d) * 0.5, 0.0);
		f += k * k * k;
	}
	return f;
}

// The body with its big billows; negative outside.
float body(vec3 p) {
	float n = textureLod(vol_shape, vec3(p.xz * 0.155 + vec2(seed, seed * 1.7) + age * 0.006,
		clamp(p.y * 0.34 + 0.25, 0.02, 0.98)), 0.0).r;
	float f = heap(p);
	return min(f, 1.1) - 0.24 - 0.62 * n * (1.0 + 0.5 * gone) - (1.0 - shown) * 0.9 - gone * 0.95;
}

// Integral of clamp(x, 0, 1).
float area(float x) {
	x = max(x, 0.0);
	return x < 1.0 ? 0.5 * x * x : x - 0.5;
}

void fragment() {
	vec3 rd = v_local - v_cam;                   // s = 1 at this back face
	vec3 inv = 1.0 / rd;
	vec3 a = (box_lo - v_cam) * inv;
	vec3 b = (box_hi - v_cam) * inv;
	vec3 lo = min(a, b);
	vec3 hi = max(a, b);
	float s0 = max(max(lo.x, lo.y), max(lo.z, 0.0));
	float s1 = min(min(hi.x, hi.y), hi.z);
	float dz = textureLod(depth_tex, SCREEN_UV, 0.0).x;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
	float wall = (sv.z / sv.w) / VERTEX.z;
	s1 = min(s1, wall);
	if (s1 <= s0) {
		discard;
	}
	float len = length(rd);
	float n = clamp(ceil((s1 - s0) * len / 0.16), 6.0, float(steps));
	float dt = (s1 - s0) / n;
	float st = dt * len;
	vec3 to_sun = normalize(sun);
	float T = 1.0;
	vec3 C = vec3(0.0);
	float v0 = -1.0;
	for (float i = 0.0; i <= n; i += 1.0) {
		vec3 p = v_cam + rd * (s0 + dt * i);
		float v1 = body(p);
		float fine = 0.5;
		if (v1 > -0.02) {
			// The billows boil upwards as they wear the skin away.
			vec3 q = p + vec3(seed, -age * 0.10, seed * 0.7);
			fine = textureLod(vol_detail, q.xzy * 0.42, 0.0).r * 0.62
				+ textureLod(vol_detail, q.zxy * 1.07 + 0.3, 0.0).r * 0.38;
			v1 -= (0.30 + 0.30 * gone) * (1.0 - fine) * (1.0 - smoothstep(0.25, 0.75, v1));
		}
		v1 *= 3.6;
		// As the sky's clouds do it (sky_volume.gdshaderinc): the density runs straight from
		// the last sample to this one and its integral is exact, so no slices and no grain.
		float dv = v1 - v0;
		float dens = 0.0;
		if (i > 0.0 && max(v0, v1) > 0.0) {
			dens = abs(dv) > 1e-3 ? (area(v1) - area(v0)) / dv : clamp(v1, 0.0, 1.0);
			float in0 = v0 < 0.0 ? -v0 / dv : 0.0;
			float in1 = v1 < 0.0 ? v0 / -dv : 1.0;
			p -= rd * dt * (1.0 - 0.5 * (in0 + in1));      // the middle of the part inside
		}
		v0 = v1;
		dens *= smoothstep(0.0, 0.35, (wall * len) - length(p - v_cam));
		if (dens < 0.003) {
			continue;
		}
		// Two looks toward the sun, and a crease wherever the billow turns in.
		float up = max(body(p + to_sun * 0.20), 0.0) + 1.5 * max(body(p + to_sun * 0.55), 0.0);
		float high = clamp((p.y - box_lo.y) / (box_hi.y - box_lo.y), 0.0, 1.0);
		float lit = exp(-up * 3.4) * (0.25 + 0.95 * fine) * smoothstep(-0.1, 0.65, high);
		vec3 col = mix(col_dark.rgb, col_mid.rgb, clamp(high * 1.25 - 0.22 + (fine - 0.5) * 0.5, 0.0, 1.0));
		col = mix(col, col_lit.rgb, clamp(lit, 0.0, 1.0));
		// The strokes: a hot place inside, soaked up by the cloud round it.
		vec3 da = p - glow_a.xyz;
		vec3 db = p - glow_b.xyz;
		float g = glow_a.w * exp(-dot(da, da) * 0.9) + glow_b.w * exp(-dot(db, db) * 1.6)
			+ (glow_a.w + glow_b.w) * 0.03;
		col += glow_col.rgb * g * (0.12 + 1.9 * fine * fine * fine);
		float al = 1.0 - exp(-dens * solid * st);
		C += T * al * col;
		T *= 1.0 - al;
		if (T < 0.02) {
			break;
		}
	}
	float k = fade * cloud_readable(SCREEN_UV, VIEWPORT_SIZE, -VERTEX.z);
	if ((1.0 - T) * k < 0.004) {
		discard;
	}
	ALBEDO = C * k;
	ALPHA = (1.0 - T) * k;
}
