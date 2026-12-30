// THE ASCENSION TORNADO, WITH DEPTH (OURS; render/TornadoVfx.gd, tornado_vfx =
// storm). One cylinder stands round the whole column and only its far side is
// drawn; each fragment walks the view ray through it and gathers dust, so the
// funnel has a near side, a far side and an inside from any camera, and a ray
// that crosses it twice is still one fragment.
//
// THE COLUMN is the sim's: sixteen points, evenly spaced in height, top first,
// with a radius each, sent once a game turn (this turn's and the last's; `blend`
// slides between them). Nothing here feeds back.
//
// TWO THINGS are gathered. The funnel: a real simulated tornado (JangaFX's CC0
// loop, straightened by tools/bake_tornado.py), read in the column's own frame so
// it follows the sim's path and radius. It is stored as 32 moments; between two
// of them each is carried round by the turn measured at that height, so the dust
// moves instead of cross-fading. The foot: a low, wide skirt of dust torn off the
// ground, turning slower, from a small repeating 3D noise.
//
// The funnel's thickness is set per RADIUS, not per wu: a ray through the
// middle meets about as much dust at the thin foot as at the wide top, or the
// foot would be glass and the top a wall.
//
// WALLS AND GROUND cut the walk through the scene's own depth, as the fire's do
// (render/vfx/fire_volume.gdshader). Cost: clear air is crossed in strides as
// long as the distance to the dust; at most STEPS reads, and a solid ray stops.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_front,
	fog_disabled, shadows_disabled;

uniform sampler3D dust_tex : filter_linear, repeat_disable;      // moments side by side
uniform vec2 dust_grid = vec2(8.0, 4.0);
uniform float dust_frames = 32.0;
uniform float dust_fps = 7.5;
uniform float dust_turn[17];          // radians from one moment to the next, foot to top
uniform float dust_reach = 2.5;       // the stored square's half width, in column radii
uniform sampler3D noise_tex : filter_linear, repeat_enable;     // R lumps, G fine
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform vec4 spine_prev[16];
uniform vec4 spine_cur[16];
uniform vec4 tint[16];                // linear
uniform int count = 16;
uniform float blend = 1.0;
uniform float clock = 0.0;            // seconds, from the node (game clock)
uniform float fade_in = 1.0;
uniform float hull_r = 3.0;           // the cylinder: radius, floor and ceiling, wu
uniform float hull_lo = -0.6;
uniform float hull_hi = 6.0;
uniform float spin = 3.6;             // the skirt's, rad/s
uniform float solid = 5.0;            // optical depth across one radius of solid dust
uniform float skirt_r = 1.15;         // the foot's dust: reach and height, wu
uniform float skirt_h = 1.0;
uniform float opacity = 0.93;
uniform vec3 sun = vec3(0.5774, 0.5774, -0.5774);

const int SEGS = 16;
const int STEPS = 40;

varying vec3 v_local;
varying flat vec3 v_cam;

void vertex() {
	VERTEX = vec3(VERTEX.x * hull_r, mix(hull_lo, hull_hi, VERTEX.y + 0.5), VERTEX.z * hull_r);
	v_local = VERTEX;
	v_cam = CAMERA_POSITION_WORLD - MODEL_MATRIX[3].xyz;      // the node is only ever moved
}

vec4 spine_at(float f) {
	int i = clamp(int(f), 0, count - 1);
	int j = min(i + 1, count - 1);
	float u = clamp(f - float(i), 0.0, 1.0);
	vec4 a = mix(spine_prev[i], spine_cur[i], blend);
	vec4 b = mix(spine_prev[j], spine_cur[j], blend);
	vec4 s = mix(a, b, u);
	// Radii shrink like 1 / k down the column: between two, follow that curve.
	s.w = 1.0 / mix(1.0 / max(a.w, 0.02), 1.0 / max(b.w, 0.02), u);
	return s;
}

vec2 turned(vec2 v, float a) {
	float c = cos(a);
	float n = sin(a);
	return vec2(v.x * c - v.y * n, v.x * n + v.y * c);
}

vec2 cell_of(float f) {
	f = mod(f, dust_frames);
	return vec2(mod(f, dust_grid.x), floor(f / dust_grid.x));
}

// The stored dust at `u` (-1..1 across the square) and height y (0..1).
float dust_at(vec2 u, float y, vec2 cell) {
	vec2 q = u * 0.5 + 0.5;
	if (min(q.x, q.y) < 0.0 || max(q.x, q.y) > 1.0) return 0.0;
	q = clamp(q, 0.5 / 48.0, 1.0 - 0.5 / 48.0);
	return textureLod(dust_tex, vec3((cell + q) / dust_grid, y), 0.0).r;
}

void fragment() {
	vec3 rd = v_local - v_cam;
	float far = length(rd);
	rd /= far;
	// Where the ray comes in: the side, the ceiling or the floor.
	float t0 = 0.0;
	float qa = dot(rd.xz, rd.xz);
	float qb = dot(v_cam.xz, rd.xz);
	float qc = dot(v_cam.xz, v_cam.xz) - hull_r * hull_r;
	if (qc > 0.0) {
		t0 = max(t0, (-qb - sqrt(max(qb * qb - qa * qc, 0.0))) / max(qa, 1e-5));
	}
	if (v_cam.y > hull_hi) {
		t0 = max(t0, (hull_hi - v_cam.y) / min(rd.y, -1e-4));
	}
	float dz = textureLod(depth_tex, SCREEN_UV, 0.0).x;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
	float wall = far * (sv.z / sv.w) / VERTEX.z;      // the first solid thing
	float t1 = min(far, wall);
	if (t1 <= t0) {
		discard;
	}
	vec4 top = mix(spine_prev[0], spine_cur[0], blend);
	float n1 = float(max(count - 1, 1));
	float h = max(top.y, 0.05);
	float cs2 = cos(clock * spin * 0.45);
	float sn2 = sin(clock * spin * 0.45);
	float jit = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	float t = t0;
	float df = clock * dust_fps;
	float dk = fract(df);
	vec2 cell_a = cell_of(floor(df));
	vec2 cell_b = cell_of(floor(df) + 1.0);
	float T = 1.0;
	vec3 C = vec3(0.0);
	for (int i = 0; i < STEPS && t < t1; i++) {
		vec3 p = v_cam + rd * t;
		float f = clamp((1.0 - p.y / h) * n1, 0.0, n1);
		vec4 s = spine_at(f);
		vec2 o = p.xz - s.xz;
		float d = length(o);
		// Above the top segment the mouth opens into the cloud.
		float over = max(p.y - h, 0.0);
		float r = max(s.w, 0.17) * (1.0 + 0.5 * over);
		float sk_top = skirt_h * (0.45 + 0.55 * smoothstep(0.1, skirt_r, d));
		float gap_f = d - dust_reach * r;
		float gap_s = max(d - skirt_r * 1.25, p.y - skirt_h * 1.2);
		float gap = min(gap_f, gap_s);
		if (gap > 0.0) {
			// Clear air. The radius grows upward, so a stride is a little short.
			t += max(gap * 0.7, 0.07);
			continue;
		}
		float ds = gap_f <= 0.0 ? clamp(r * 0.2, 0.05, 0.18) : 0.13;
		float tj = t + ds * (0.25 + 0.5 * jit);
		p = v_cam + rd * tj;
		o = p.xz - s.xz;
		d = length(o);
		vec2 er = o / max(d, 1e-3);
		float near_wall = smoothstep(0.0, 0.25, wall - tj);
		float dens = 0.0;
		float lump = 0.0;
		if (gap_f <= 0.0) {
			// Stored as seen from below: z is turned over, so it winds the way the
			// cloud above and the flying debris do.
			vec2 u = vec2(o.x, -o.y) / (r * dust_reach);
			float y = clamp(p.y / (h * n1) * float(count - 1) * float(count) / float(SEGS), 0.0, 1.0);
			float ti = y * 16.0;
			int i0 = min(int(ti), 15);
			float turn = mix(dust_turn[i0], dust_turn[i0 + 1], ti - float(i0));
			float aa = -turn * dk;
			float ab = turn * (1.0 - dk);
			float v = mix(dust_at(turned(u, aa), y, cell_a), dust_at(turned(u, ab), y, cell_b), dk);
			dens = smoothstep(0.02, 0.55, v) * smoothstep(1.1, 0.0, over) * solid / r;
			if (dens > 0.05) {
				// How much more dust there is a little way toward the sun: the
				// billows' own shadows.
				vec2 us = u + vec2(sun.x, -sun.z) * 0.18;
				float ys = min(y + 0.02, 1.0);
				float w = mix(dust_at(turned(us, aa), ys, cell_a), dust_at(turned(us, ab), ys, cell_b), dk);
				lump = clamp(0.60 + 1.5 * (v - w), 0.0, 1.0);
			}
		}
		if (gap_s <= 0.0) {
			// Wound tighter toward the middle: the dust comes in along spiral arms.
			float wd = 1.6 * log(max(d, 0.12));
			vec2 oo = vec2(o.x * cos(wd) - o.y * sin(wd), o.x * sin(wd) + o.y * cos(wd));
			vec2 e2 = vec2(oo.x * cs2 - oo.y * sn2, oo.x * sn2 + oo.y * cs2);
			float n = textureLod(noise_tex, vec3(e2 * 0.42, p.y * 0.4 - clock * 0.22), 0.0).r;
			float n3 = textureLod(noise_tex, vec3(e2 * 1.05, p.y * 0.8 - clock * 0.5), 0.0).g;
			float m = 0.65 * n + 0.35 * n3;
			float ring = smoothstep(skirt_r * 1.2, skirt_r * 0.45, d + (0.5 - m) * 0.9);
			float low = smoothstep(sk_top, sk_top * 0.15, p.y + (0.5 - m) * 0.5);
			float sk = ring * low * smoothstep(0.30, 0.60, m) * 5.5;
			lump = mix(lump, m, sk / max(sk + dens, 1e-3));
			dens += sk;
		}
		dens *= near_wall;
		if (dens > 0.01) {
			float a = 1.0 - exp(-dens * ds);
			// Lit from the sun's side and from above; the hollows between the
			// streaks and the side turned away are dark.
			float q1 = min(d / r, 1.0);
			float side = dot(er, sun.xz) * 1.22 * q1;
			// ...and it rounds off toward its outline, as a column of anything does.
			float face = max(-dot(er, normalize(rd.xz)), 0.0);
			float lit = clamp(0.10 + 0.24 * side + 0.26 * face * q1 + 0.95 * (lump - 0.35)
				+ 0.02 * p.y, 0.0, 1.0);
			vec3 base = tint[clamp(int(f + 0.5), 0, count - 1)].rgb;
			vec3 c = base * mix(vec3(0.10, 0.10, 0.13), vec3(1.45, 1.36, 1.22), lit);
			C += T * a * c;
			T *= 1.0 - a;
			if (T < 0.03) {
				break;
			}
		}
		t += ds;
	}
	float al = 1.0 - T;
	if (al < 0.004) {
		discard;
	}
	ALBEDO = C * opacity * fade_in;
	ALPHA = al * opacity * fade_in;
}
