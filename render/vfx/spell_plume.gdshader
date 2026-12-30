// OURS (Ascension spell shot, Settings.spell_shot_vfx = plume; a trial beside "motes").
// The Meteor's tapering trail (meteor_plume.gdshader) made small and quick for a spell
// shot: widest right behind the head, narrowing to a point, in the spell's own colour.
//
// It has real depth. One hull stands round the trail and only its far side is drawn; each
// pixel walks its view ray through it, so it holds up seen nearly end-on, where a flat
// ribbon folds. The shot's path follows the ground, so the centre line is not quite
// straight: `bend` carries how far it leaves the chord at 16 places along it. Once the
// shot has landed the trail hangs there, cools and wears away over `life`.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_front,
	fog_disabled, shadows_disabled, skip_vertex_transform;

uniform sampler3D noise_tex : filter_linear_mipmap, repeat_enable;    // CloudVolume's fine noise
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec3 p_start;                // world: where the shot left the caster
uniform vec3 dir = vec3(0.0, 0.0, 1.0);      // unit, the chord of the path so far
uniform vec3 bend[16];               // the centre line's offset from the chord...
uniform float bend_len = 1.0;        // ...at even steps over this many wu
uniform float bulge = 0.0;           // the largest of them, wu
uniform float flown = 0.0;           // wu from the start to the head, along the chord
uniform float speed = 33.0;          // wu a second
uniform float now = 0.0;             // seconds since the launch
uniform float after = 0.0;           // seconds since the landing
uniform float life = 0.58;           // seconds the trail outlives it
uniform float r_wide = 0.19;         // half width right behind the head, wu
uniform float reach = 6.5;           // wu from the head to the tip
uniform vec3 c_core : source_color = vec3(1.0, 0.97, 0.88);
uniform vec3 c_glow : source_color = vec3(1.0, 0.78, 0.35);
uniform vec3 c_old : source_color = vec3(0.85, 0.35, 0.08);

const int STEPS = 40;
const float NOSE = 0.25;             // the glow reaches this far ahead of the head's middle

varying vec3 v_rel;                  // from p_start
varying flat vec3 v_cam;

float tip() {                        // the trail's length now
	return min(flown + 0.3, reach) * (1.0 - 0.35 * smoothstep(0.0, 1.0, after / life));
}

// `k` 0 at the head, 1 at the tip.
float width_at(float k) {
	return r_wide * pow(clamp(1.0 - k, 0.0, 1.0), 0.65) * (1.0 + 0.5 * after / life);
}

vec3 centre(float x) {
	float f = clamp(x / max(bend_len, 1e-3), 0.0, 1.0) * 15.0;
	int i = min(int(f), 14);
	return mix(bend[i], bend[i + 1], f - float(i));
}

void vertex() {
	vec3 up = abs(dir.y) > 0.95 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
	vec3 u = normalize(cross(dir, up));
	vec3 v = cross(dir, u);
	float r = 1.45 * width_at(0.0) + bulge + 0.15 * r_wide;
	v_rel = dir * mix(flown - tip(), flown + NOSE, VERTEX.z + 0.5)
		+ (u * VERTEX.x + v * VERTEX.y) * 2.0 * r;
	v_cam = INV_VIEW_MATRIX[3].xyz - p_start;
	VERTEX = (VIEW_MATRIX * vec4(p_start + v_rel, 1.0)).xyz;
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

vec3 flame_colour(float h) {         // linear light, dim to white-hot
	vec3 c = mix(c_old * 0.6, mix(c_old, c_glow, 0.55), smoothstep(0.05, 0.38, h));
	c = mix(c, c_glow * 1.7, smoothstep(0.34, 0.66, h));
	return mix(c, c_core * 2.6, smoothstep(0.68, 1.0, h));
}

void fragment() {
	vec3 rd = v_rel - v_cam;
	float far = length(rd);
	rd /= far;
	float len = tip();
	float hull = 1.4 * width_at(0.0) + bulge;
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
	float sa = abs(da) > 1e-5 ? da : 1e-5;
	float ta = (flown - len - oa) / sa;
	float tb = (flown + NOSE - oa) / sa;
	t0 = max(t0, min(ta, tb));
	float dz = textureLod(depth_tex, SCREEN_UV, 0.0).x;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
	float wall = far * (sv.z / sv.w) / VERTEX.z;
	float t1 = min(min(far, max(ta, tb)), wall);
	if (t1 <= t0) {
		discard;
	}
	// Fine steps and only a little jitter: at this size a full one shows as a screen door.
	float jit = 0.3 * fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	float old = after / life;
	float t = t0;
	float T = 1.0;
	vec3 C = vec3(0.0);
	for (int i = 0; i < STEPS && t < t1; i++) {
		vec3 p = v_cam + rd * t;
		float x = dot(p, dir);
		float k = clamp((flown - x) / len, 0.0, 1.0);
		float R = width_at(k);
		vec3 q = p - dir * x - centre(x);
		float d = length(q);
		if (d > R * 1.12) {
			t += max((d - R * 1.05) * 0.8, 0.10 * r_wide);
			continue;
		}
		float ds = clamp(R * 0.16, 0.05 * r_wide, 0.18 * r_wide);
		p += rd * ds * jit;
		x += da * ds * jit;
		q += dq * ds * jit;
		d = length(q);
		float behind = flown - x;
		float nose = sqrt(clamp((behind + NOSE) / (NOSE * 2.2), 0.0, 1.0));
		float rr = d / max(R * nose, 0.005);
		if (rr < 1.12) {
			// Wisps that stay in the air where the shot left them, and tongues dragged along
			// behind the head.
			float age = max(now - x / speed, 0.0);
			vec3 a = p - normalize(q + 1e-4) * age * 0.12 - vec3(0.0, 0.25, 0.0) * age;
			float wisp = textureLod(noise_tex, a.zxy * 0.62 + 0.31, 0.0).r;
			vec3 b = q * 1.1 + dir * (behind * 0.16 - now * 2.2);
			float lick = textureLod(noise_tex, b, 0.0).r;
			float n = mix(wisp, lick, 0.7 * exp(-behind * 0.35) * (1.0 - old));
			float skin = 1.0 - rr - (1.0 - n) * (0.42 + 0.40 * k) - old * 0.75;
			float dens = smoothstep(-0.05, 0.50, skin) * smoothstep(1.0, 0.45, old)
				* smoothstep(1.0, 0.65, k);
			// Soft at the front, so it ends as a glow and not a spike, and soft at the land.
			dens *= smoothstep(-NOSE, 0.1, behind) * smoothstep(0.0, 0.3, wall - t);
			if (dens > 0.004) {
				float hot = exp(-k * 1.25 - old * 1.8);
				float h = clamp((1.30 - rr * 1.15 + (n - 0.55) * 1.6) * hot, 0.0, 1.0);
				float al = 1.0 - exp(-dens * mix(1.3, 3.4, hot) / R * ds);
				C += T * al * flame_colour(h);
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
	ALPHA = (1.0 - T) * 0.7;            // it glows: part of what is behind shows through
}
