// OURS (Ascension Earthquake look "rift"; render/vfx/QuakeVfx.gd builds the patch
// and bakes rift_tex, docs/ascension/lava.md).
//
// The fault as a HOLE in the ground. The patch is a sheet over the terrain; inside
// the fissure each pixel follows the eye's own line down past the sheet until it
// meets a rock wall or the lava at the bottom, so the near lip hides the floor, the
// far wall shows, and both slide as the camera moves. Nothing is cut or moved: the
// sim's ground is as it was.
//   * rift_tex: one row along the fault (R = how far the crack's middle wanders
//     across it, G = its half-width, B = the height of its floor), wide in the
//     middle and pinched at the ends;
//   * walls: Dark Rock (Poly Haven, CC0), lit from below by the lava;
//   * floor: the Volcano's own crust art, molten while `heat` lasts and crusting
//     over from the edges inwards;
//   * the lip: torn rock, ragged by its own height;
//   * thin dark cracks over the sunk ground, a little red near the fault.
// LAVA_HIGH: more steps, and the rock lit by the scene's sun and sky.
// UV = offset from the cast cell in cells (+y = grid y), COLOR.a = 1 on land, as
// EarthFx.ground_patch makes them.
shader_type spatial;
#ifdef LAVA_HIGH
render_mode cull_disabled, depth_draw_never, blend_mix, world_vertex_coords, fog_disabled;
#else
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, world_vertex_coords,
	fog_disabled;
#endif

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;
uniform float depth_pull = 0.30;

uniform float fade_out = 1.0;
uniform float prog = 0.0;                 // the shaking before the rift, 0..1
uniform float open = 0.0;                 // 0 hairline .. 1 open; back to 0 as it shuts
uniform float heat = 0.0;                 // the lava, 0..1
uniform float flow_t = 0.0;               // how far the lava has crept, cells
uniform vec2 fault_n = vec2(0.0, -1.0);   // into the dropped side (grid axes)
uniform float fault_off = 0.5;
uniform float seed = 0.0;
uniform sampler2D rift_tex : filter_linear, repeat_disable;   // RGBAH, REACH either way
uniform sampler2D rock_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D crust_tex : filter_linear_mipmap_anisotropic, repeat_enable;

const float REACH = 10.0;                 // QuakeVfx.REACH
const vec3 SUN = vec3(0.42, 0.78, -0.46);
const vec3 ROCK = vec3(0.095, 0.078, 0.07); // linear, times the rock's lightness
#ifdef LAVA_HIGH
const int STEPS = 20;
#else
const int STEPS = 8;
#endif

varying vec2 v_g;
varying float v_h;
varying float v_land;
varying vec3 v_wp;

#ifdef LAVA_HIGH
#include "res://render/hq_light.gdshaderinc"
#ifdef LAVA_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#endif

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	v_g = UV;
	v_land = COLOR.a;
	v_h = VERTEX.y - MODEL_MATRIX[3].y;
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz)) * up_view;
	}
	v_wp = VERTEX;
	VERTEX += normalize(CAMERA_POSITION_WORLD - VERTEX) * depth_pull;
}

float h21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
vec2 h22(vec2 p) {
	float n = h21(p);
	return vec2(n, h21(p + n + 17.0));
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(h21(i), h21(i + vec2(1.0, 0.0)), f.x),
			mix(h21(i + vec2(0.0, 1.0)), h21(i + vec2(1.0, 1.0)), f.x), f.y);
}
// Distance to the nearest Voronoi edge.
float vedge(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 o = vec2(float(x), float(y));
			float d = length(o + h22(i + o) - f);
			if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) { d2 = d; }
		}
	}
	return d2 - d1;
}

// The Volcano's colours (lava_flow.gdshader ramp), linear.
vec3 lava(float t) {
	vec3 c = mix(vec3(0.13, 0.003, 0.001), vec3(0.79, 0.073, 0.004), smoothstep(0.1, 0.5, t));
	c = mix(c, vec3(1.0, 0.27, 0.01), smoothstep(0.42, 0.78, t));
	return mix(c, vec3(1.0, 0.71, 0.15), smoothstep(0.84, 1.0, t));
}

vec4 rift_at(float a) {
	return textureLod(rift_tex, vec2(clamp(a / (2.0 * REACH) + 0.5, 0.0, 1.0), 0.5), 0.0);
}

// How far outside the hole a point is (cells, < 0 inside): `down` its depth below
// the sheet as a share of the whole. The walls lean in, and step in ledges.
float outside(float a, float s, float down, out float side) {
	vec4 k = rift_at(a);
	float hair = 0.05 * prog * smoothstep(9.5 * (0.25 + 0.6 * prog), 4.0 * prog, abs(a));
	float w = max(k.g * open, hair * (1.0 - open));
	float d = s - k.r;
	side = d < 0.0 ? -1.0 : 1.0;
	float ledge = (vnoise(vec2(a * 2.3 + side * 9.0, down * 4.0 + seed)) - 0.5) * 0.3;
	return abs(d) - w * (1.0 - 0.42 * down + ledge * smoothstep(0.0, 0.25, down));
}

void fragment() {
	vec2 n = normalize(fault_n);
	vec2 t = vec2(-n.y, n.x);
	float s = dot(v_g, n) - fault_off;
	float a = dot(v_g, t);
	vec4 k = rift_at(a);
	// Derivatives first: every texture below is read under a branch.
	vec2 dgx = dFdx(v_g);
	vec2 dgy = dFdy(v_g);
	vec2 gdx = vec2(dot(dgx, t), dot(dgx, n));
	vec2 gdy = vec2(dot(dgy, t), dot(dgy, n));
	vec3 ground_n = normalize(cross(dFdy(v_wp), dFdx(v_wp)));
	ground_n *= ground_n.y < 0.0 ? -1.0 : 1.0;

	float side = 1.0;
	float out0 = outside(a, s, 0.0, side);
	float alpha = 0.0;
	vec3 rock = vec3(0.0);                // surface colour, before any light
	vec3 fire = vec3(0.0);                // light of its own
	vec3 nn = ground_n;
	float sky = 1.0;                      // how open to the sky it is
	float px = max(length(gdx), length(gdy));

	if (out0 < 0.0) {
		// INSIDE: follow the eye down.
		vec3 rd = normalize(v_wp - CAMERA_POSITION_WORLD);
		vec2 rg = vec2(rd.x, -rd.z);
		vec3 dir = vec3(dot(rg, t), dot(rg, n), rd.y);         // along, across, up
		float deep = max(v_h - k.b, 0.05) * open + 0.05;
		float reach = min(deep / max(-dir.z, 0.12), 6.0);
		vec3 p0 = vec3(a, s, 0.0);
		float u0 = 0.0;
		float u1 = reach;
		float o0 = out0;
		bool wall = false;
		for (int i = 1; i <= STEPS; i++) {
			// Short steps first: the near lip is what the eye is on.
			float f = float(i) / float(STEPS);
			float u = reach * f * mix(f, 1.0, 0.35);
			vec3 p = p0 + dir * u;
			float sd;
			float o = outside(p.x, p.y, clamp(-p.z / deep, 0.0, 1.0), sd);
			if (o > 0.0) {
				u1 = mix(u0, u, o0 / min(o0 - o, -1e-4));
				side = sd;
				wall = true;
				break;
			}
			u0 = u;
			o0 = o;
		}
		vec3 p = p0 + dir * u1;
		float below = clamp(-p.z / deep, 0.0, 1.0);
		sky = exp(-2.6 * below) * 0.9 + 0.04;
		// The lava's light climbs the walls and dies on the way up.
		float glow = heat * (2.2 * exp(-(1.0 - below) * deep * 4.0) + 0.12);
		alpha = 1.0;
		if (wall) {
			vec2 uv = vec2(p.x, p.z * 1.2 + side * 3.7) * 0.42;
			vec4 r = textureGrad(rock_tex, uv, gdx * 0.42, gdy * 0.42);
			vec2 b = r.ba * 2.0 - 1.0;
			vec2 nx = -side * n;
			nn = normalize(vec3(nx.x + t.x * b.x * 0.9, 0.35 + b.y * 0.9, -(nx.y + t.y * b.x * 0.9)));
			rock = ROCK * mix(0.35, 1.5, r.r) * mix(0.45, 1.1, r.g);
			fire = vec3(1.0, 0.20, 0.025) * glow * mix(0.10, 0.85, r.r) * mix(0.5, 1.0, r.g);
			// Drips of melt still on the wall just above the lava.
			fire += lava(0.45) * heat * smoothstep(0.80, 0.98, below + (r.g - 0.5) * 0.22);
		} else {
			vec4 kk = rift_at(p.x);
			float mid = 1.0 - clamp(abs(p.y - kk.r) / max(kk.g * 0.6 * open, 0.02), 0.0, 1.0);
			vec2 uv = vec2(p.x - flow_t, p.y) / 3.2 + seed * 0.13;
			vec4 c = textureGrad(crust_tex, uv, gdx / 3.2, gdy / 3.2);
			// It crusts over from the edges inwards as the heat goes.
			float cover = clamp(heat * smoothstep(0.0, 0.75, mid + heat * 0.4 - 0.25), 0.0, 0.72);
			float over = c.r - (1.0 - cover);
			float melt = smoothstep(-0.10, 0.10, over) * step(0.01, cover);
			float T = clamp(heat * (0.45 + 0.6 * over / max(cover, 0.2) + 0.2 * mid), 0.0, 1.0);
			nn = vec3(0.0, 1.0, 0.0);
			rock = vec3(0.022, 0.018, 0.018) * mix(0.4, 1.3, c.g);
			fire = mix(lava(0.12) * heat * 0.6, lava(T) * (1.0 + 1.3 * T * T), melt);
		}
	} else {
		// OUTSIDE: the torn lip, then the cracks across the sunk ground.
		vec4 r = textureGrad(rock_tex, vec2(a, s) * 0.42, gdx * 0.42, gdy * 0.42);
		vec2 b = r.ba * 2.0 - 1.0;
		float torn = (0.16 + 0.62 * smoothstep(0.05, 0.5, k.g)) * open * smoothstep(0.0, 0.12, k.g);
		float lip = smoothstep(0.0, 0.16, r.g * 0.75 + 0.25 - out0 / max(torn, 0.001));
		lip *= step(0.001, torn);
		float rr = length(v_g);
		float zone = smoothstep(8.4, 5.5, rr) * smoothstep(-0.3, 0.5, s) * open;
		vec2 wg = v_g * 0.62 + seed + vec2(vnoise(v_g * 1.1), vnoise(v_g * 1.1 + 5.2)) * 1.3;
		float keep = smoothstep(0.45, 0.62, vnoise(v_g * 0.5 + 11.0)) * smoothstep(7.5, 0.5, s);
		float wb = 0.07 * zone * keep * (0.4 + 0.9 * vnoise(v_g * 1.9));
		float web = wb > 0.002 ? 1.0 - smoothstep(wb * 0.4, wb + px, vedge(wg)) : 0.0;
		rock = mix(ROCK * mix(0.3, 1.5, r.r) * mix(0.55, 1.1, r.g), vec3(0.004), web * (1.0 - lip * 0.5));
		nn = normalize(ground_n + vec3(t.x * b.x + n.x * b.y, 0.0, -(t.y * b.x + n.y * b.y)) * 0.8);
		alpha = max(lip, web * 0.85);
		// A thin line of light on the very edge, and red down the nearest cracks.
		fire = vec3(1.0, 0.16, 0.02) * heat * (0.55 * exp(-out0 * 14.0) * r.r * lip
				+ 0.35 * web * smoothstep(2.0, 0.2, abs(s)));
	}
	ALPHA = clamp(alpha * fade_out * smoothstep(0.0, 1.0, v_land), 0.0, 1.0);
	if (ALPHA < 0.004) {
		discard;
	}
#ifdef LAVA_HIGH
	ALBEDO = rock;
	NORMAL = normalize((VIEW_MATRIX * vec4(nn, 0.0)).xyz);
	ROUGHNESS = 0.85;
	SPECULAR = 0.3 * sky;
#ifdef LAVA_RAYS
	rt_spec = SPECULAR;
#endif
	AO = 1.0;
	IRRADIANCE = vec4(hq_ambient(nn, 1.0) * sky, 1.0);
	// The sun reaches only the top of a crack: take the rest back out of the rock.
	ALBEDO *= mix(0.25, 1.0, sky);
	EMISSION = fire;
#else
	ALBEDO = rock * sky * (0.45 + 1.0 * max(dot(nn, SUN), 0.0)) + fire;
#endif
}
