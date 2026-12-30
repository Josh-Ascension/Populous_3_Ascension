// THE HURRICANE's CLOUD, WITH DEPTH (OURS, Ascension; render/HurricaneFx.gd,
// hurricane_clouds = volume). One closed drum over the storm; each fragment walks
// the view ray through it and gathers a cloud whose TOP is a height field with
// the shape a satellite sees: a small clear eye, a broad nearly solid disc round
// it with faint uneven streaks, and many bands of every width winding out of it,
// merging, splitting and breaking into clumps with distance, to a ragged edge.
// So the bands have flanks, the eye has walls and the storm has a dark flat
// base, from any camera.
//
// THE SPIRAL. s = angle + W(ln r) is constant along a band. W is steep near the
// eye (bands nearly circular, about 11 degrees of pitch) and gentler outside
// (about 17), and the noise texture (tools/hurricane_noise.py) is read with s
// across the bands and the angle along them, so its long streaks ARE the bands:
// no count of arms is set anywhere, and no two are alike.
//
// The far side of the drum is what is drawn (cull_front): each of its fragments
// is one place the ray LEAVES the drum, and the entry is solved here, so a camera
// inside the cloud works and no pixel is counted twice. The drum's floor is above
// the highest land the game can make, so the depth test alone hides it correctly.
//
// CURVATURE. The original's drop moves a point along the screen's up axis by
// k |q|^2, q being its place in the view (which the move leaves alone). A cloud
// bent like the ground reads as a dome, so the deck is LEVEL: it takes the drop's
// tangent plane at the storm's centre, k (|qn|^2 + 2 qn.(q - qn)). That is never
// lower than the ground's own drop, so the deck never sinks into the land, and
// being linear it leaves the view ray straight: p = A + Bt.
//
// Cost: at most STEPS steps of four texture reads; steps above the cloud's height
// envelope or outside its radius read nothing, and an opaque ray stops early.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_front, shadows_disabled, fog_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform sampler3D vol_detail : filter_linear_mipmap, repeat_enable;   // the sky clouds' billows
uniform float r_eye = 0.80;        // the drawn eye: cloud overhangs the calm's rim
uniform float r_wall = 3.0;
uniform float r_disc = 5.7;        // the solid disc's edge
uniform float r_out = 9.0;
uniform float r_drum = 10.0;       // the mesh's radius
uniform float h0 = 4.3;            // floor and ceiling of the drum, wu above the node
uniform float h1 = 6.7;
uniform float spin = 2.4;
uniform float age = 0.0;           // the storm's age in seconds (not TIME)
uniform float strength = 1.0;      // the cloud gathers and tears away with it
uniform float opacity = 0.46;      // of the brightest crests (HurricaneFx.CLOUD_OPACITY)
uniform float opacity_low = 0.97;  // ...and of the whole cloud along a low ray
uniform float thickness = 6.0;     // extinction per wu
uniform float relief = 3.6;        // how strongly the slopes catch the light
uniform float flash = 0.0;
uniform vec3 flash_pos = vec3(0.0, 5.5, 0.0);
uniform vec2 sun_g = vec2(-0.45, -0.89);   // toward the sun, grid plane (x east, y north)
uniform vec4 col_dark : source_color = vec4(0.030, 0.033, 0.050, 1.0);
uniform vec4 col_light : source_color = vec4(0.27, 0.285, 0.345, 1.0);

const int STEPS = 30;              // at most; a ray takes one per STEP_WU
const float STEP_WU = 0.25;
const float FLOW_P = 3.0;          // seconds a cloud sample is carried before it fades

varying vec3 v_dw;                 // the drawn (dropped) world point
varying flat vec3 v_node;

// Where a world point (or, with y and d a direction, a direction) lies in the view.
vec2 in_view(vec2 d, float y) {
	return vec2(dot(d, curve_right_w), curve_cosp * dot(d, curve_fwd_w) - curve_sinp * y);
}

void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_node = MODEL_MATRIX[3].xyz;
	vec3 up = vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
	vec2 qn = in_view(v_node.xz - curve_focus, v_node.y + h0);
	vec2 q = in_view(w.xz - curve_focus, w.y);
	v_dw = w - up * (curve_k * (2.0 * dot(qn, q) - dot(qn, qn)));
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(v_dw, 1.0);
}

float profile(float r) {
	if (r >= r_out) return 0.0;
	if (r <= r_wall) return (r * r) / (r_wall * r_wall);
	float u = (r - r_wall) / (r_out - r_wall);
	return (r_wall / r) * (1.0 - u * u);
}

// How high above the floor the cloud can stand at radius r (0..1 of the drum):
// nothing in the eye, then a level deck, lower only out at the rim. (Sinking all
// the way from the eye's wall, it read as a dome from the side.)
float envelope(float r) {
	return smoothstep(r_eye * 0.7, r_eye * 2.1, r)
		* mix(1.0, 0.5, smoothstep(r_disc * 0.8, r_out, r));
}

// What a point of the cloud is made of. Returns how far under the cloud's surface
// p stands (wu; <= 0 = clear air).
struct Cloud {
	float m;           // how much cloud the column holds
	float top;         // its top, wu above the floor
	float h;           // the lumps' height, 0..1
	float bump;        // light gained or lost to the slope
	float base;        // the ragged underside
};

float cloud_at(vec3 p, float lod, out Cloud c) {
	c.m = 0.0;
	vec2 g = vec2(p.x, -p.z);
	float r = length(g);
	float y = p.y - h0;
	float env = envelope(r) * (h1 - h0);
	if (r > r_drum || y > env || y < 0.0) return min(min(r_drum - r, env - y), y);
	vec2 er = g / max(r, 0.05);
	float th = atan(g.y, g.x);
	float lr = log(max(r, 0.3));
	float pat = spin * 0.75 / r_wall;             // the bands turn as one
	float wind_up = 0.72 + 0.28 * strength;       // and tighten as the storm spins up
	// W = (5.2 - 0.45 ln r) ln r, and its slope.
	float wd = wind_up * (5.2 - 0.9 * lr);
	float tb = th - pat * age;                    // the angle in the bands' own frame
	float s = tb + wind_up * (5.2 - 0.45 * lr) * lr;
	// No storm is a perfect spiral: two slow waves lean the bands in and out, and
	// `uneven` (-1..1) makes one side of the storm fuller than another.
	float w1 = sin(tb + 2.3 * lr + 0.7);
	float w2 = sin(2.0 * tb - 3.1 * lr + 2.1);
	s += 0.42 * w1 + 0.26 * w2;
	float uneven = 0.6 * sin(tb + 0.8 * lr - 1.0) + 0.4 * w2;
	// Cloud runs ALONG its band with the wind: a two-sample flow map, each
	// sample carried for FLOW_P seconds and cross-faded with the other. Both
	// read the same v, so the bands themselves never double or swim.
	float ph0 = fract(age / FLOW_P);
	float ph1 = fract(age / FLOW_P + 0.5);
	float om = spin * (0.12 + profile(r)) / max(r, 0.9);
	float u = tb / 6.2831853;
	float v = s / 6.2831853;
	float run = (om - pat) * FLOW_P / 6.2831853;
	// The spiral crowds together toward the eye: read a blurrier level there.
	float l = lod + 1.3 * max(1.7 - lr, 0.0);
	vec4 n = mix(textureLod(noise_tex, vec2(u - run * ph1 + 0.37, v), l),
		textureLod(noise_tex, vec2(u - run * ph0, v), l), 1.0 - abs(2.0 * ph0 - 1.0));
	// The disc is smooth, with faint uneven streaks; the lumps come up outward.
	float far = smoothstep(r_disc * 0.65, r_out * 0.95, r);
	float rough = mix(0.45, 1.0, smoothstep(r_wall * 0.7, r_disc * 1.25, r + 1.1 * uneven));
	c.h = mix(0.55, mix(0.35, 0.2, far) * n.r + mix(0.65, 0.8, far) * n.g, rough);
	// The disc, its edge torn by the bands; the bands, breaking into clumps with
	// clear air between them outward; the rim, ragged and further out on one side.
	float disc_m = 1.0 - smoothstep(r_disc * 0.70, r_disc * 1.15,
		r + (0.5 - n.r) * 3.4 - 0.9 * uneven);
	float thr = mix(0.20, 0.50, far) - 0.13 * uneven;
	float band = smoothstep(thr, thr + mix(0.42, 0.22, far), mix(n.r, 0.42 * n.r + 0.58 * n.g, far));
	float rim = 1.0 - smoothstep(r_out * 0.74, r_out * 1.08,
		r - 1.0 * uneven - 4.2 * (0.4 * n.r + 0.6 * n.g - 0.5));
	c.m = max(disc_m, band * mix(1.0, 0.8, far)) * rim
		- 0.3 * (1.0 - rim) - (1.0 - strength) * (0.35 + 1.0 * (1.0 - n.r));
	c.top = env * clamp(-0.08 + 0.30 * min(c.m, 1.0) + 0.95 * c.h, 0.06, 1.0)
		* mix(0.4, 1.0, strength);
	c.base = 0.15 * n.g;
	// The slopes: the noise's own (baked; v's points across the band) and the
	// eye's wall.
	float st = dot(sun_g, vec2(-er.y, er.x));
	float sr = dot(sun_g, er);
	c.bump = -relief * rough * ((n.b - 0.5) * st + (n.a - 0.5) * (st + wd * sr) / sqrt(1.0 + wd * wd))
		- 0.35 * (1.0 - smoothstep(r_eye, r_eye * 2.2, r)) * sr;
	return min(c.top - y, c.m - 0.05);
}

void fragment() {
	vec3 cam = CAMERA_POSITION_WORLD;
	vec3 dir = v_dw - cam;         // t = 1 on the drum's far side
	vec3 up = vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
	vec2 qn = in_view(v_node.xz - curve_focus, v_node.y + h0);
	vec2 q0 = in_view(cam.xz - curve_focus, cam.y);
	vec2 q1 = in_view(dir.xz, dir.y);
	vec3 A = cam - v_node + up * (curve_k * (2.0 * dot(qn, q0) - dot(qn, qn)));
	vec3 B = dir + up * (2.0 * curve_k * dot(qn, q1));

	// Where the ray came in: through the ceiling, the floor or the side.
	float t0 = 0.0;
	if (A.y > h1) t0 = (h1 - A.y) / min(B.y, -1e-5);
	else if (A.y < h0) t0 = (h0 - A.y) / max(B.y, 1e-5);
	float qa = dot(B.xz, B.xz);
	float qb = dot(A.xz, B.xz);
	float qc = dot(A.xz, A.xz) - (r_drum + 0.3) * (r_drum + 0.3);
	if (qc > 0.0) t0 = max(t0, (-qb - sqrt(max(qb * qb - qa * qc, 0.0))) / max(qa, 1e-6));
	float span = 1.0 - t0;
	if (span <= 0.0) discard;

	float dl = length(dir);
	// Grazing rays are long and few, rays from above short and many.
	int steps = clamp(int(dl * span / STEP_WU), 8, STEPS);
	float dt = span / float(steps);
	float ds = dt * dl;
	float px = dl * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	// A low ray crosses the cloud top's detail faster than a high one.
	float lod = clamp(log2(px * 512.0 / (6.2831853 * r_wall))
		+ 0.35 * log2(dl / max(abs(B.y), 0.05 * dl)), 0.3, 4.0);

	// 1 looking down through it at the play (clear enough to follow), 0 along or up
	// into it (a thick dark roof).
	float down = smoothstep(0.26, 0.60, -B.y / dl);
	float ang = spin * 0.75 / r_wall * age;        // the billows turn with the bands
	float cs = cos(ang);
	float sn = sin(ang);
	float T = 1.0;
	vec3 acc = vec3(0.0);
	float see = 0.0;               // how solid the crossed cloud should look, 0..1
	float t = t0 + 0.25 * dt;
	float prev = t0;
	float u_prev = -0.5;
	bool in_cloud = false;
	for (int i = 0; i < steps + 2 && t < 1.0; i++, t += dt) {
		vec3 p = A + B * t;
		Cloud k;
		float under = cloud_at(p, lod, k);
		if (under <= 0.0) {
			prev = t;
			u_prev = under;
			in_cloud = false;
			continue;
		}
		if (!in_cloud) {
			// Just gone in. Close on the surface itself (two halvings, then a
			// straight-line guess) and take the slices from there, so what is
			// lit is the cloud's face and not the step pattern's.
			in_cloud = true;
			float a0 = prev;
			float b0 = t;
			float ua = min(u_prev, -0.001);
			for (int b = 0; b < 2; b++) {
				float mid = 0.5 * (a0 + b0);
				float um = cloud_at(A + B * mid, lod, k);
				if (um > 0.0) {
					b0 = mid;
					under = um;
				} else {
					a0 = mid;
					ua = min(um, -0.001);
				}
			}
			t = mix(a0, b0, ua / (ua - under)) - 0.6 * dt;
			continue;
		}
		float y = p.y - h0;
		// Billows with real depth: they hang in lumps under the floor and wear its
		// edges away, most where the cloud is seen from the side or below.
		vec3 q = vec3(p.x * cs - p.z * sn, y * 1.25 - age * 0.05, p.x * sn + p.z * cs);
		float fine = 0.62 * textureLod(vol_detail, q * 0.125, 0.0).r
			+ 0.38 * textureLod(vol_detail, q.zxy * 0.33 + 0.3, 0.0).r;
		float wear = (1.0 - fine) * mix(1.0, 0.35, down);
		float dens = smoothstep(0.05, 0.95, k.m) * clamp((under - 0.38 * wear) * 2.6, 0.0, 1.0)
			* clamp((y - k.base - 0.75 * wear) * 4.0, 0.0, 1.0);
		float lit = clamp(-0.22 + 0.42 * y / max(k.top, 0.05) + 0.62 * k.h
			+ 0.28 * y / (h1 - h0) + k.bump, 0.0, 1.0);
		// Seen from below the cloud shows its unlit base.
		lit *= 1.0 - 0.6 * smoothstep(0.0, 0.12, B.y / dl);
		lit = clamp(mix(0.45 * lit + 1.5 * (fine - 0.44), lit + 0.6 * (fine - 0.5), down), 0.0, 1.0);
		vec3 c = mix(col_dark.rgb, col_light.rgb, lit);
		vec3 fd = p - flash_pos;
		c += vec3(0.62, 0.74, 1.0) * flash * (0.10 + 1.5 * (0.2 + lit) * exp(-dot(fd, fd) * 0.42)
			+ 0.30 * (0.3 + lit) * exp(-dot(fd, fd) * 0.07));
		float a = 1.0 - exp(-dens * thickness * ds);
		acc += T * a * c;
		// THE PLAYER LOOKS THROUGH THIS. Crests and band edges carry the shape, so
		// they keep the opacity; the hollows between them and the middle of the
		// disc, where there is most cloud to look through, give way.
		see += T * a * mix(0.30, 1.0, smoothstep(0.30, 0.80, lit))
			* mix(0.50, 1.0, smoothstep(r_wall * 0.5, r_disc, length(p.xz)));
		T *= 1.0 - a;
		if (T < 0.07) break;           // (the rest counts as solid)
	}
	if (T > 0.996) discard;
	float solid = 1.0 - T;
	ALBEDO = acc / solid;
	float full = T < 0.07 ? 1.0 : solid;
	ALPHA = mix(full * opacity_low * smoothstep(1.0, 8.0, dl * t0 + 4.0 * smoothstep(0.0, 0.2, B.y / dl)),
			see / solid * full * opacity * smoothstep(5.0, 20.0, dl * t0), down)
		* smoothstep(0.0, 0.7, strength);   // thin veils while it gathers and as it dies
}
