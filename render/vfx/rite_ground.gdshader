shader_type spatial;
// OURS (Ascension look of the REINCARNATION RITE, Settings.rite_vfx;
// render/vfx/RiteVfx.gd). ONE ground patch per rite: a grid mesh on the cell
// corners at the terrain's own altitudes (render/vfx/EarthFx.gd ground_patch,
// rebuilt on the turns the flatten moves the ground), curvature dropped per
// vertex exactly as render/vfx/earth_ground.gdshader does it.
//
// It draws three things, all from uniforms (nothing per fragment on the CPU):
//   * THE RING. The decoded 32 heads (sim/ReincarnationSite.gd sparkle_pos:
//     angle = turn * 91 + i * 64 of 2048, radius (turn + 1) * 160 units capped
//     at 2048, x on SIN) drawn as a band of light with a bright bead per head,
//     and their trail copies as 32 spiral arms: the arm through a fragment at
//     radius r is where a head stood when the ring had that radius, lit for the
//     decoded 6 turns. `turn_f` is the think number, eased between thinks.
//   * THE GROUND'S ANSWER: a first flash at the centre, a soft wash of light
//     inside the ring, and a glow that lingers through the stones (`wash`).
//   * EACH STONE'S BREAK: stone[i] = (dx, dy, t0, live). Cracks and a heaved
//     rim of dark soil round the cell the stone comes up through, lit from
//     below for the first half second, settling back over ~14 s.
//   * EACH STONE'S MARKER (Settings.rite_marker): `marker` 1 ("sparks") leaves the
//     ground nearly dark, one brief pale glimmer where the stone breaks through
//     (the burst itself is particles); 0 is the earlier half-second pool of light.
//
// Premultiplied alpha, so one pass both darkens (soil) and adds (light).
// Light is written above 1.0 on purpose: the Ascension glow picks it up.
render_mode unshaded, cull_disabled, depth_draw_never, blend_premul_alpha, world_vertex_coords,
	fog_disabled;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;
uniform float depth_pull = 0.30;

uniform float fade = 1.0;
uniform float turn_f = 0.0;       // the PREPARE think, eased
uniform float ring = 0.0;         // the ring's level 0..1
uniform float wash = 0.0;         // lingering light on the levelled disc 0..1
uniform float now = 0.0;          // seconds on the rite's own clock
uniform vec4 stone[8];
uniform vec3 c_core : source_color = vec3(1.0, 0.98, 0.90);
uniform vec3 c_gold : source_color = vec3(1.0, 0.80, 0.42);
uniform float intensity = 1.0;
uniform float marker = 0.0;       // RiteVfx.MARKERS: 0 glow, 1 sparks
uniform vec3 c_pale : source_color = vec3(0.86, 0.94, 1.0);

const float ADV = 0.27918;        // 91 / 2048 of a turn, radians per think
const float SP = 0.19635;         // 64 / 2048 of a turn between heads
const float GROW = 0.3125;        // 160 units a think, in cells
const float CAP = 4.0;            // 2048 units

varying vec2 v_g;
varying float v_land;

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	v_g = UV;
	v_land = COLOR.a;
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz)) * up_view;
	}
	VERTEX += normalize(CAMERA_POSITION_WORLD - VERTEX) * depth_pull;
}

float sq(float x) {
	return x * x;
}
float h21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h21(i), h21(i + vec2(1.0, 0.0)), f.x),
		mix(h21(i + vec2(0.0, 1.0)), h21(i + vec2(1.0, 1.0)), f.x), f.y);
}

// Distance (radians) from angle x to the nearest multiple of SP.
float near_sp(float x) {
	return abs(fract(x / SP + 0.5) - 0.5) * SP;
}

vec3 ring_light(vec2 g) {
	float r = length(g);
	if (r > CAP + 1.6) {
		return vec3(0.0);
	}
	float a = atan(g.x, g.y);                 // the engine's polar: x on SIN
	float t = turn_f;
	float R = min((t + 1.0) * GROW, CAP) * smoothstep(0.0, 1.0, t);
	float band = exp(-sq((r - R) / 0.075));
	float halo = exp(-sq((r - R) / 0.42));
	// A bead per head, and a comet tail behind it along the band.
	float bead = exp(-sq(near_sp(a - t * ADV) * max(r, 0.2) / 0.13));
	float lag = fract((t * ADV - a) / SP);
	float tail = exp(-lag * 2.6);
	// The trail copies: where a head stood when the ring had this radius.
	float tr = r / GROW - 1.0;
	float tau = t - tr;
	float arm = 0.0;
	if (tau > 0.0 && tr > -0.5 && r < R) {
		float d = near_sp(a - tr * ADV) * r;
		arm = exp(-sq(d / (0.06 + 0.02 * tau))) * sq(clamp(1.0 - tau / 6.0, 0.0, 1.0))
			* smoothstep(0.25, 0.9, r);
	}
	// The ground lit inside the ring, with a slow ripple running outward.
	float inside = smoothstep(R + 0.3, R - 0.6, r);
	float ripple = 0.5 + 0.5 * sin((r - t * GROW * 0.8) * 7.0);
	float glow = inside * (0.07 + 0.05 * ripple);
	float burst = exp(-r * r / 0.9) * clamp(1.0 - t / 3.5, 0.0, 1.0);
	return c_core * (band * (0.35 + 1.5 * bead + 0.55 * tail) + burst * 1.6 + arm * 0.5)
		+ c_gold * (halo * 0.30 + arm * 0.75 + glow);
}

void fragment() {
	vec2 g = v_g;
	vec3 add = vec3(0.0);
	vec3 soil = vec3(0.0);
	float alpha = 0.0;
	if (ring > 0.003) {
		add += ring_light(g) * ring;
	}
	if (wash > 0.003) {
		float r = length(g);
		float w = smoothstep(5.2, 2.0, r) * (0.75 + 0.25 * vnoise(g * 1.7 + now * 0.25));
		add += c_gold * w * wash * 0.085;
	}
	for (int i = 0; i < 8; i++) {
		vec4 s = stone[i];
		float age = now - s.z;
		if (s.w < 0.5 || age < 0.0) {
			continue;
		}
		vec2 q = g - s.xy;
		float d = length(q);
		if (d > 1.5) {
			continue;
		}
		float appear = smoothstep(0.0, 0.22, age);
		float settle = 1.0 - smoothstep(5.0, 14.0, age);
		// Fissures: seven short rays from the stone's foot, each its own length,
		// opening as it breaks through and thinning toward their tips.
		float wob = vnoise(q * 9.0 + s.xy * 3.7) - 0.5;
		float sec = (atan(q.y, q.x) + wob * 0.45) / 6.2832 * 7.0 + h21(s.xy) * 7.0;
		float len = (0.34 + 0.26 * h21(vec2(floor(sec), s.x + s.y * 7.0))) * (0.3 + 0.7 * appear);
		float across = abs(fract(sec) - 0.5) * d * 0.8976;      // cells from the ray
		float crack = smoothstep(0.10 * clamp(1.0 - d / len, 0.0, 1.0) + 0.002, 0.0, across)
			* step(d, len) * smoothstep(0.10, 0.25, d);
		// The heaved rim: soil pushed up and out round the stone's foot.
		float lump = vnoise(q * 11.0 + s.xy * 5.3);
		float mound = exp(-sq((d - 0.50) / 0.20)) * (0.45 + 0.55 * lump)
			+ smoothstep(0.55, 0.15, d) * 0.5;
		float dark = clamp(crack * 0.62 + mound * 0.55, 0.0, 0.8) * appear * settle;
		vec3 sc = mix(vec3(0.17, 0.115, 0.07), vec3(0.36, 0.27, 0.17), lump);
		soil = mix(soil, sc, dark / max(alpha + dark, 1e-4));
		alpha = alpha + dark * (1.0 - alpha);
		float hot = exp(-age * 2.4);
		if (marker > 0.5) {
			add += c_pale * exp(-sq(d / 0.24)) * 0.4 * exp(-age * 6.0);
			continue;
		}
		add += (c_core * crack * 1.3 + c_gold * (exp(-sq(d / 0.45)) * 1.1
			+ exp(-sq((d - 1.6 * age) / 0.12)) * 0.5 * smoothstep(1.4, 0.6, d))) * hot;
	}
	float m = fade * smoothstep(0.0, 1.0, v_land);
	alpha = clamp(alpha * m, 0.0, 1.0);
	add *= m * intensity;
	if (alpha < 0.004 && max(add.r, max(add.g, add.b)) < 0.004) {
		discard;
	}
	// Soil is authored in sRGB like the art round it; ALBEDO is linear.
	ALBEDO = pow(soil, vec3(2.2)) * alpha + add;
	ALPHA = alpha;
}
