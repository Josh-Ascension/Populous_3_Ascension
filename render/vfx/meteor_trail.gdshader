// OURS (Ascension Firestorm; docs/ascension/firestorm.md). What a falling meteor leaves
// behind it, in one quad stretched from where it entered to where it is now: flame
// close behind the rock, cooling to smoke that swells, drifts and thins. How far along
// the trail a point lies says how long ago the rock passed, and that alone sets its
// width, colour and thickness, so the trail outlives the meteor without any particles.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, skip_vertex_transform;

uniform vec3 p_head;
uniform vec3 p_top;
uniform float speed = 6.0;           // world units a second
uniform float after = 0.0;           // seconds since it landed
uniform float seed = 0.0;
uniform float life = 2.2;            // seconds the smoke lasts
uniform vec3 wind = vec3(0.3, 0.05, -0.18);
uniform vec3 c_lit : source_color = vec3(0.50, 0.45, 0.42);
uniform vec3 c_dark : source_color = vec3(0.12, 0.10, 0.10);

varying float v_t;                   // seconds since the rock went by
varying float v_from;                // world units from where it started: stays with the smoke
varying float v_side;                // world units off the axis
const float WIDE = 0.85;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	return vnoise(p) * 0.55 + vnoise(p * 2.1 + 7.3) * 0.3 + vnoise(p * 4.3 + 2.9) * 0.15;
}

void vertex() {
	vec3 axis = p_top - p_head;
	float len = max(length(axis), 0.01);
	axis /= len;
	float k = UV.y;                  // 0 at the head, 1 at the top
	vec3 w = p_head + axis * len * k;
	v_t = len * k / speed + after;
	v_from = len * (1.0 - k);
	w += wind * v_t * 0.6;
	vec3 eye = normalize(INV_VIEW_MATRIX[3].xyz - w);
	vec3 side = cross(axis, eye);
	float sl = length(side);
	side = sl > 0.05 ? side / sl : INV_VIEW_MATRIX[0].xyz;
	v_side = (UV.x * 2.0 - 1.0) * WIDE * mix(0.45, 1.0, clamp(v_t / life * 2.0, 0.0, 1.0));
	w += side * v_side;
	VERTEX = (VIEW_MATRIX * vec4(w, 1.0)).xyz;
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

void fragment() {
	float t = v_t;
	float tn = t / life;
	if (tn >= 1.0) {
		discard;
	}
	float half_w = 0.13 + 0.42 * pow(tn, 0.6);
	vec2 q = vec2(v_side / half_w, 0.0);
	float n = fbm(vec2(q.x * 1.1 + seed, v_from * 2.4 + t * 0.4));
	float wob = (fbm(vec2(v_from * 0.9 + seed * 3.0, t * 0.5)) - 0.5) * 0.9 * tn;
	float r = abs(q.x - wob / half_w * 0.5) + (n - 0.5) * 1.1;
	float body = smoothstep(1.0, 0.25, r);
	body *= smoothstep(0.0, 0.7, v_from + (n - 0.5) * 0.5);      // no square end up there
	float smoke = body * pow(1.0 - tn, 1.4) * smoothstep(0.03, 0.16, t) * 0.72;
	float lit = clamp(0.5 - q.x * 0.35 + (n - 0.5) * 1.2, 0.0, 1.0);
	// The flame: gone in a quarter of a second.
	float hot = exp(-t * 9.0) * smoothstep(1.0, 0.1, r + t * 1.6) * smoothstep(0.0, 0.7, v_from);
	vec3 fire = mix(vec3(0.8, 0.12, 0.01), vec3(1.0, 0.62, 0.18), smoothstep(0.15, 0.7, hot)) * hot * 2.4;
	vec3 col = mix(c_dark, c_lit, lit) + vec3(1.0, 0.3, 0.05) * exp(-t * 5.0) * 0.6;
	ALBEDO = col * smoke + fire;
	ALPHA = max(smoke, min(hot * 0.6, 1.0));
	if (ALPHA < 0.004) {
		discard;
	}
}
