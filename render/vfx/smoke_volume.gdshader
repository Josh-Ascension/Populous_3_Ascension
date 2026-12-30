// OURS (Ascension; docs/ascension/fire.md). A column of real simulated smoke, stored
// straightened as 3D data (tools/bake_smoke.py) and leaned with the wind here. Each
// pixel walks a ray through it. The stored green channel is how much sun and sky
// reach that bit of smoke, so the billows shade themselves for one read.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_front,
	fog_disabled, shadows_disabled, skip_vertex_transform;

uniform sampler3D vol : filter_linear, repeat_disable;
uniform vec2 grid = vec2(8.0, 4.0);
uniform float frames = 32.0;
uniform float carry_s = 1.5;         // each stored moment is carried up this long,
uniform float carry = 0.30;          // ...this far (0..1), while it fades in and out
uniform float time_s = 0.0;
uniform float height = 4.5;          // world units
uniform float r0 = 0.6;              // half width of the stored square at the foot and the top
uniform float r1 = 1.5;
uniform vec2 wind = vec2(0.857, -0.514);     // the way the smokes drift (bake_smoke.py's WIND)
uniform float lean = 0.42;           // how far the top is blown over, in heights
uniform float strength = 1.0;
uniform float head = 2.0;            // the smoke has climbed this far (0..1)
uniform float tail = -1.0;           // ...and has cleared below this
uniform float solid = 5.0;
uniform vec3 c_smoke : source_color = vec3(0.42, 0.40, 0.38);
uniform vec3 c_shade : source_color = vec3(0.13, 0.12, 0.125);
uniform float warm = 0.5;            // the fire's light on the lowest smoke
uniform float soft = 0.3;
uniform int steps = 26;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;

varying vec3 v_w;
varying flat vec3 v_foot;

const float BEND = 0.09;             // the bent centre line strays this far from a straight one

void vertex() {
	v_foot = MODEL_MATRIX[3].xyz;
	float y = VERTEX.y + 0.5;
	float r = mix(r0, r1, y) + BEND * lean * height;
	v_w = v_foot + vec3(VERTEX.x * 2.0 * r, y * height, VERTEX.z * 2.0 * r);
	v_w.xz += wind * lean * height * y;
	VERTEX = (VIEW_MATRIX * vec4(v_w, 1.0)).xyz;
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

vec2 cell_of(float f) {
	f = mod(f, frames);
	return vec2(mod(f, grid.x), floor(f / grid.x));
}

vec2 smoke_at(vec2 q, float y, vec2 c) {
	return textureLod(vol, vec3((c + q) / grid, y), 0.0).rg;
}

void fragment() {
	if (strength < 0.01) {
		discard;
	}
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 rd = v_w - cam;                             // s = 1 at this back face
	// Into the column's own space, where it stands straight.
	vec3 o = vec3(cam.xz - v_foot.xz, (cam.y - v_foot.y) / height).xzy;
	vec3 d = vec3(rd.xz, rd.y / height).xzy;
	o.xz -= wind * lean * height * o.y;
	d.xz -= wind * lean * height * d.y;
	float s0 = 0.0;
	float s1 = 1.0;
	float a = -o.y / d.y;
	float b = (1.0 - o.y) / d.y;
	s0 = max(s0, min(a, b));
	s1 = min(s1, max(a, b));
	float m0 = r0 + BEND * lean * height;
	float k = r1 - r0;
	for (int i = 0; i < 4; i++) {                    // the four slanted sides
		vec2 n = i == 0 ? vec2(1.0, 0.0) : i == 1 ? vec2(-1.0, 0.0) : i == 2 ? vec2(0.0, 1.0) : vec2(0.0, -1.0);
		float f0 = dot(o.xz, n) - m0 - k * o.y;
		float fd = dot(d.xz, n) - k * d.y;
		if (fd > 0.0) {
			s1 = min(s1, -f0 / fd);
		} else {
			s0 = max(s0, -f0 / fd);
		}
	}
	float dz = textureLod(depth_tex, SCREEN_UV, 0.0).x;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
	float wall = (sv.z / sv.w) / VERTEX.z;
	s1 = min(s1, wall);
	if (s1 <= s0) {
		discard;
	}
	// The source is a big, slow chimney. Two of its moments are always on their way
	// up, half a turn apart, each at its thickest half way: the smoke climbs as fast
	// as a hut fire's does, and stepping 11 moments a time it hardly repeats.
	float ta = time_s / carry_s;
	float tb = ta + 0.5;
	vec2 ca = cell_of(floor(ta) * 11.0);
	vec2 cb = cell_of(floor(tb) * 11.0 + 5.0);
	float ya = (fract(ta) - 0.5) * carry;
	float yb = (fract(tb) - 0.5) * carry;
	float ma = mod(floor(ta), 2.0);              // every other one mirrored
	float mb = 1.0 - mod(floor(tb), 2.0);
	float ff = smoothstep(0.0, 1.0, abs(fract(ta) * 2.0 - 1.0));
	float len = length(rd);
	float n = clamp(ceil((s1 - s0) * len / (r1 * 0.11)), 5.0, float(steps));
	float dt = (s1 - s0) / n;
	float st = dt * len;
	float jit = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	vec2 side = vec2(-wind.y, wind.x);
	float T = 1.0;
	vec3 C = vec3(0.0);
	for (float i = 0.0; i < n; i += 1.0) {
		float s = s0 + dt * (i + 0.15 + 0.7 * jit);
		vec3 p = o + d * s;
		float y = p.y;
		p.xz -= wind * lean * height * (pow(max(y, 0.0), 1.5) - y) * 0.6;
		float r = mix(r0, r1, y);
		vec2 q = vec2(dot(p.xz, side), dot(p.xz, wind)) / r * 0.5 + 0.5;
		if (min(q.x, q.y) < 0.02 || max(q.x, q.y) > 0.98) {
			continue;
		}
		float up = smoothstep(-0.05, 0.25, y);
		vec2 v = mix(smoke_at(vec2(mix(q.x, 1.0 - q.x, ma), q.y), clamp(y - ya * up, 0.0, 1.0), ca),
			smoke_at(vec2(mix(q.x, 1.0 - q.x, mb), q.y), clamp(y - yb * up, 0.0, 1.0), cb), ff);
		float dens = v.r * v.r * smoothstep(0.0, 0.05, y)
			* smoothstep(head, head - 0.25, y) * smoothstep(tail - 0.12, tail + 0.12, y)
			* smoothstep(0.0, soft, (wall - s) * len);
		if (dens < 0.006) {
			continue;
		}
		float al = 1.0 - exp(-dens * solid * strength * st);
		// Thinner, paler and better lit as it climbs; the fire's glow underneath.
		vec3 col = mix(c_shade, c_smoke, clamp((v.g - 0.2) * 1.45, 0.0, 1.0));
		col += vec3(1.0, 0.32, 0.06) * warm * exp(-y * 9.0) * (1.1 - v.g);
		C += T * al * col;
		T *= 1.0 - al;
		if (T < 0.03) {
			break;
		}
	}
	if (T > 0.996) {
		discard;
	}
	ALBEDO = C;
	ALPHA = 1.0 - T;
}
