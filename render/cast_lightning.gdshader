shader_type spatial;
// The shaman's purple cast lightning (OURS, render/CastLightning.gd). One strip
// per instance, and the instance's matrix carries the bolt, not a transform:
//   MODEL_MATRIX[0] the bow (world), [1] (core half width, jag, fork position),
//   [2] the far end, [3] the near end
//   COLOR           strength, seed, 1 = loose far end, 1 = a round glow
//   INSTANCE_CUSTOM clock (s), strikes a second, fork length (share), reach
// Every strike re-rolls the kinks, and the bolt dims and spreads until the next.
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled,
	shadows_disabled, skip_vertex_transform;

// The sprite's own four purples run (135,55,135) to (199,139,199).
uniform vec3 c_halo : source_color = vec3(0.52, 0.13, 0.64);
uniform vec3 c_body : source_color = vec3(0.71, 0.29, 0.80);
uniform vec3 c_core : source_color = vec3(0.97, 0.74, 1.0);
uniform float bias = 0.04;       // toward the camera, so an arc on a hand is not buried in it
uniform float min_px = 0.85;     // the core is never thinner than this half width

varying flat vec4 v_a;           // strength, core share of the half width, loose end, kind
varying flat vec2 v_b;           // reach, 1 = a fork

float hash(float n) {
	n = fract(n * 0.1031);
	n *= n + 33.33;
	n *= n + n;
	return fract(n);
}

// One screen pixel in world units at view depth z. A flat (orthographic) camera,
// as in the comparison sheets, has no perspective divide.
float pixel(float z, mat4 proj, float height) {
	return (proj[3][3] > 0.5 ? 1.0 : -z) * 2.0 / (abs(proj[1][1]) * height);
}

// Straight runs between n + 1 random points: the kinks of a bolt.
vec2 jag(float s, float n, float seed) {
	float x = s * n;
	float i = floor(x);
	vec2 a = vec2(hash(i + seed), hash(i + seed + 71.7));
	vec2 b = vec2(hash(i + 1.0 + seed), hash(i + 1.0 + seed + 71.7));
	return mix(a, b, x - i) * 2.0 - 1.0;
}

vec3 path(float s, vec3 p0, vec3 p1, vec3 bow, vec3 u, vec3 v, float amp, float loose, float roll, float spread) {
	vec3 p = mix(p0, p1, s) + bow * 4.0 * s * (1.0 - s);
	vec2 j = jag(s, 6.0, roll) * 0.60 + jag(s, 12.0, roll + 131.0) * 0.28 + jag(s, 24.0, roll + 277.0) * 0.12;
	float pin = smoothstep(0.0, 0.18, s) * mix(smoothstep(1.0, 0.82, s), 1.0, loose);
	return p + (u * j.x + v * j.y) * amp * pin * spread;
}

void vertex() {
	vec3 bow = MODEL_MATRIX[0].xyz;
	vec3 shape = MODEL_MATRIX[1].xyz;
	vec3 p1 = MODEL_MATRIX[2].xyz;
	vec3 p0 = MODEL_MATRIX[3].xyz;
	float strength = COLOR.r;
	float seed = COLOR.g;
	float beat = INSTANCE_CUSTOM.x * INSTANCE_CUSTOM.y + seed * 7.0;
	float strike = floor(beat);
	float k = beat - strike;                       // 0 at a strike, 1 just before the next
	float roll = seed * 613.0 + strike * 37.0;
	// a strike flashes and dims; now and then one is weak
	float bright = mix(1.0, 0.66, smoothstep(0.0, 1.0, k)) * mix(0.65, 1.0, step(0.22, hash(roll + 5.0)));
	v_a = vec4(strength * bright, 1.0, COLOR.b, COLOR.a);
	v_b = vec2(INSTANCE_CUSTOM.w, step(0.001, shape.z));

	if (COLOR.a > 0.5) {
		vec4 c = VIEW_MATRIX * vec4(p0, 1.0);
		float wupp = pixel(c.z, PROJECTION_MATRIX, VIEWPORT_SIZE.y);
		c.xy += vec2(UV.x * 2.0 - 1.0, UV.y) * max(shape.x, 1.2 * wupp) * (0.9 + 0.2 * hash(roll + 9.0));
		c.z += bias;
		v_a.x = strength * mix(0.8, 1.0, bright);
		VERTEX = c.xyz;
	} else {
		vec3 chord = p1 - p0;
		float len = max(length(chord), 1e-4);
		vec3 dir = chord / len;
		vec3 u = normalize(cross(dir, abs(dir.y) > 0.9 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0)));
		vec3 v = cross(dir, u);
		float amp = shape.y * len;
		float spread = 0.85 + 0.35 * k;
		float s = UV.x;
		const float D = 1.0 / 24.0;
		vec3 here;
		vec3 along;
		if (shape.z > 0.001) {
			// a fork: it leaves the parent's own path and heads off to one side
			vec3 root = path(shape.z, p0, p1, bow, u, v, amp, COLOR.b, roll, spread);
			float turn = hash(roll + shape.z * 91.0) * 6.2832;
			vec3 fd = normalize(dir * 0.9 + (u * cos(turn) + v * sin(turn)) * 0.9);
			vec3 tip = root + fd * len * INSTANCE_CUSTOM.z;
			float fr = roll + 400.0 + floor(shape.z * 50.0);
			float fa = amp * INSTANCE_CUSTOM.z * 1.3;
			here = path(s, root, tip, vec3(0.0), u, v, fa, 1.0, fr, spread);
			along = path(min(s + D, 1.0), root, tip, vec3(0.0), u, v, fa, 1.0, fr, spread)
				- path(max(s - D, 0.0), root, tip, vec3(0.0), u, v, fa, 1.0, fr, spread);
		} else {
			here = path(s, p0, p1, bow, u, v, amp, COLOR.b, roll, spread);
			along = path(min(s + D, 1.0), p0, p1, bow, u, v, amp, COLOR.b, roll, spread)
				- path(max(s - D, 0.0), p0, p1, bow, u, v, amp, COLOR.b, roll, spread);
		}
		vec4 c = VIEW_MATRIX * vec4(here, 1.0);
		vec2 t = (VIEW_MATRIX * vec4(along, 0.0)).xy;
		t = length(t) < 1e-6 ? vec2(0.0, 1.0) : normalize(t);
		float wupp = pixel(c.z, PROJECTION_MATRIX, VIEWPORT_SIZE.y);
		float core = max(shape.x, min_px * wupp);
		// held at a pixel's width far away, it gets fainter instead of thinner
		v_a.x *= sqrt(clamp(shape.x / core, 0.45, 1.0));
		float half_w = max(core * 5.0, 3.0 * wupp);
		v_a.y = core / half_w;
		c.xy += vec2(-t.y, t.x) * UV.y * half_w;
		c.z += bias;
		VERTEX = c.xyz;
	}
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

void fragment() {
	float core;
	float body;
	float halo;
	if (v_a.w > 0.5) {
		float d = length(vec2(UV.x * 2.0 - 1.0, UV.y));
		float edge = clamp(1.0 - d, 0.0, 1.0);
		core = 0.75 * exp(-d * d * 22.0);
		body = 0.60 * exp(-d * d * 6.5);
		halo = 0.55 * edge * edge;
	} else {
		float s = UV.x;
		float d = abs(UV.y);
		// it thins away toward a loose end, and shows only as far as it has struck
		float thin = 1.0 - 0.55 * smoothstep(0.3, 1.0, s) * max(v_a.z, v_b.y);
		float show = 1.0 - smoothstep(v_b.x - 0.02, v_b.x + 0.10, s - 0.10);
		show *= 1.0 - smoothstep(0.80, 1.0, s) * max(v_a.z, v_b.y);
		float w = v_a.y * thin;
		float edge = clamp(1.0 - d, 0.0, 1.0);
		core = exp(-pow(d / (w * 0.75), 2.0)) * show;
		body = exp(-pow(d / (w * 2.1), 2.0)) * show;
		halo = 0.42 * edge * edge * edge * show;
	}
	float a = v_a.x;
	// the halo is mostly added light, the bolt itself covers what is behind it, so
	// it stays purple in front of a bright sky as well as over dark ground
	vec3 light = mix(c_halo * halo, c_body, clamp(body, 0.0, 1.0));
	light = mix(light, c_core, clamp(core * 0.85, 0.0, 1.0));
	ALBEDO = light * a;
	ALPHA = clamp(halo * 0.65 + body * 0.90 + core * 0.3, 0.0, 0.96) * a;
}
