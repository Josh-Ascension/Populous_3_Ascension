// OURS (the Ascension Meteor; docs/ascension/README.md "The Meteor's trail"). The one
// thick trail behind the falling rock, a cone: as wide as the rock's fire right behind it,
// narrowing to a point further back. White fire at the head, flame streaming back and
// tearing up, sooty and glowing in its hollows toward the tip.
//
// It has real depth. One hull stands round the whole path and only its far side is drawn;
// each pixel walks its view ray through it, so the trail holds up seen from the side or
// nearly along its length, where a flat ribbon folds. How far a place is behind the rock
// sets its width and heat; its billows stay in the air where the rock left them. No
// particles. Once the rock has struck, the cone hangs there, cools and wears away.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_front,
	fog_disabled, shadows_disabled, skip_vertex_transform;

uniform sampler3D noise_tex : filter_linear_mipmap, repeat_enable;    // CloudVolume's fine noise
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 p_start;                // world: where the fall began
uniform vec3 dir = vec3(0.0, 0.0, 1.0);      // unit, the way it falls
uniform float span = 50.0;           // the whole path, wu
uniform float flown = 1.0;           // how much of it the rock has done
uniform float fall_s = 2.5;          // seconds the whole path takes...
uniform float ease = 1.3;            // ...speeding up: distance = span * (t / fall_s) ^ ease
uniform float now = 0.0;             // seconds since the fall began (runs on after the strike)
uniform float after = 0.0;           // seconds since the strike
uniform float life = 2.4;            // seconds the trail outlives it
uniform float r_wide = 1.25;         // half width right behind the rock, wu
uniform float reach = 11.0;          // wu from the rock to the tip
uniform float cool = 2.3;            // how much the fire dies from the rock to the tip
uniform float heat = 1.0;
uniform vec3 drift = vec3(0.05, 0.12, -0.03);        // the smoke's own way, wu a second
uniform vec3 c_lit : source_color = vec3(0.46, 0.35, 0.31);
uniform vec3 c_dark : source_color = vec3(0.09, 0.065, 0.065);

const int STEPS = 44;
const float NOSE = 0.75;             // the fire reaches this far ahead of the rock's middle

varying vec3 v_rel;                  // from p_start
varying flat vec3 v_cam;

float tip() {                        // the trail's length now
	return min(flown + 1.5, reach) * (1.0 - 0.45 * smoothstep(0.0, 1.0, after / life));
}

// `k` 0 at the rock, 1 at the tip.
float width_at(float k) {
	return r_wide * pow(clamp(1.0 - k, 0.0, 1.0), 0.85) * (1.0 + 0.30 * after);
}

void vertex() {
	vec3 u = normalize(cross(dir, vec3(0.0, 1.0, 0.0)));
	vec3 v = cross(dir, u);
	float k = VERTEX.z + 0.5;        // 0 where it began, 1 at the rock
	float r = 1.45 * width_at(0.0) + 0.5;
	v_rel = dir * mix(flown - tip(), flown + NOSE + 0.2, k) + (u * VERTEX.x + v * VERTEX.y) * 2.0 * r;
	v_cam = INV_VIEW_MATRIX[3].xyz - p_start;
	VERTEX = (VIEW_MATRIX * vec4(p_start + v_rel, 1.0)).xyz;
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

vec3 flame_colour(float h) {         // linear light
	vec3 c = mix(vec3(0.35, 0.015, 0.0), vec3(1.25, 0.20, 0.015), smoothstep(0.05, 0.38, h));
	c = mix(c, vec3(2.3, 0.95, 0.17), smoothstep(0.36, 0.68, h));
	return mix(c, vec3(3.4, 2.7, 1.55), smoothstep(0.68, 1.0, h));
}

void fragment() {
	vec3 rd = v_rel - v_cam;
	float far = length(rd);
	rd /= far;
	// Into the hull: a round cylinder as wide as its widest part, between its two ends.
	float len = tip();
	float hull = 1.4 * width_at(0.0) + 0.45;
	float da = dot(rd, dir);
	float oa = dot(v_cam, dir);
	vec3 dq = rd - dir * da;
	vec3 oq = v_cam - dir * oa;
	float t0 = 0.0;
	float qa = dot(dq, dq);
	float qb = dot(oq, dq);
	float qc = dot(oq, oq) - hull * hull;
	if (qc > 0.0) {
		float disc = qb * qb - qa * qc;
		if (disc < 0.0) {
			discard;
		}
		t0 = max((-qb - sqrt(disc)) / max(qa, 1e-6), 0.0);
	}
	float e0 = flown - len;
	float e1 = flown + NOSE;
	float ta = (e0 - oa) / (abs(da) > 1e-5 ? da : 1e-5);
	float tb = (e1 - oa) / (abs(da) > 1e-5 ? da : 1e-5);
	t0 = max(t0, min(ta, tb));
	float dz = textureLod(depth_tex, SCREEN_UV, 0.0).x;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
	float wall = far * (sv.z / sv.w) / VERTEX.z;
	float t1 = min(min(far, max(ta, tb)), wall);
	if (t1 <= t0) {
		discard;
	}
	float jit = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	float t = t0;
	float T = 1.0;
	vec3 C = vec3(0.0);
	for (int i = 0; i < STEPS && t < t1; i++) {
		vec3 p = v_cam + rd * t;
		float x = dot(p, dir);
		float age = max(now - fall_s * pow(clamp(x / span, 0.0, 1.0), 1.0 / ease), 0.0);
		float k = clamp((flown - x) / len, 0.0, 1.0);
		float R = width_at(k);
		vec3 q = p - dir * x - drift * age;
		// The column wanders more the longer it has hung there.
		q += vec3(sin(x * 0.41 + 1.0), sin(x * 0.33 + age * 0.5), cos(x * 0.29)) * 0.10 * min(age, 2.0);
		float d = length(q);
		if (d > R * 1.12) {
			t += max((d - R * 1.05) * 0.85, 0.12);
			continue;
		}
		float ds = clamp(R * 0.24, 0.10, 0.40);
		p += rd * ds * jit;
		q += (rd - dir * da) * ds * jit;
		x += da * ds * jit;
		d = length(q);
		float behind = flown - x;                          // wu behind the rock
		float nose = sqrt(clamp((behind + NOSE) / (NOSE + 0.9), 0.0, 1.0));
		float rr = d / max(R * nose, 0.02);
		if (rr < 1.12) {
			// The air's own billows: they stay where the rock left them, and roll outward.
			vec3 a = p - drift * age - normalize(q + 1e-4) * age * 0.35;
			float big = textureLod(noise_tex, a * 0.105, 0.0).r;
			float mid = textureLod(noise_tex, a.zxy * 0.27 + 0.31, 0.0).r;
			// Close behind the rock the fire is dragged along and drawn out into tongues.
			float pull = exp(-behind * 0.13);
			vec3 b = q * 0.36 + dir * (behind * 0.075 - now * 1.15);
			float lick = textureLod(noise_tex, b, 0.0).r;
			float n = mix(big * 0.6 + mid * 0.4, lick, pull * 0.75);
			float old = after / life;
			float skin = 1.0 - rr - (1.0 - n) * (0.30 + 0.30 * k) - old * 0.75;
			float dens = smoothstep(-0.03, 0.22, skin) * smoothstep(1.0, 0.55, old)
				* smoothstep(1.0, 0.72, k);
			dens *= smoothstep(0.0, 0.5, wall - t);
			if (dens > 0.004) {
				// How hot: the middle of the trail, close to the rock, longest where it is thick.
				float hot = exp(-k * cool - after * 1.5);
				float h = clamp((1.12 - rr * 1.05 + (n - 0.55) * 2.0) * hot, 0.0, 1.0) * heat;
				// Embers in the hollows of the smoke, long after the flame has gone.
				float seam = smoothstep(0.52, 0.25, mid) * smoothstep(0.9, 0.2, rr) * exp(-k * 1.2 - after * 0.8);
				// Smoke: lit from above and by how far it bulges out, and by the fire ahead of it.
				float bulge = textureLod(noise_tex, (a + vec3(-0.35, 0.9, 0.35)).zxy * 0.27 + 0.31, 0.0).r;
				float lit = clamp(0.32 + 0.30 * q.y / R + 1.5 * (mid - bulge) + 0.5 * (big - 0.5), 0.0, 1.0);
				vec3 smoke = mix(c_dark, c_lit, lit);
				smoke += vec3(1.0, 0.27, 0.045) * (0.03 + 0.97 * lit * lit) * exp(-max(behind, 0.0) * 0.16) * 0.75 * heat;
				float al = 1.0 - exp(-dens * mix(2.7, 4.2, hot) / R * ds);
				vec3 glow = flame_colour(h) * smoothstep(0.04, 0.30, h) + vec3(1.1, 0.16, 0.012) * seam * 0.9;
				C += T * al * (smoke * (1.0 - smoothstep(0.1, 0.5, h)) + glow);
				T *= 1.0 - al;
				if (T < 0.03) {
					break;
				}
			}
		}
		t += ds;
	}
	if (1.0 - T < 0.004) {
		discard;
	}
	ALBEDO = C;
	ALPHA = 1.0 - T;
}
