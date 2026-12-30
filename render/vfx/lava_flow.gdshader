// OURS (Ascension Volcano look "flow"; render/vfx/LavaFlowField.gd builds the
// mesh and the per-turn textures, render/vfx/VolcanoVfx.gd drives it;
// docs/ascension/lava.md).
//
// A liquid lava surface over the cells the SIM has set burning. Everything about
// WHERE and HOW HOT comes from heat_tex (one texel per grid cell, uploaded once a
// game turn). This shader adds only the look:
//   * THE SURFACE is a photographed one (ambientCG Lava 001, CC0, packed by
//     tools/pack_lava_textures.py): black folded crust with streaks of melt. It is
//     laid in soft tiles, one per grid corner, each TURNED to the way the lava
//     runs there and slid along it (run_tex), so the streaks lie down the slope
//     and nothing pulses: a tile only ever slides, it never resets;
//   * how much of it is MELTED: most of a channel (flow_tex.a, the lava that
//     drains through a cell) and the vent, a little of the rest, less as it
//     cools and none of the banks;
//   * AGE: new lava runs open and yellow, cools to orange with torn scraps of skin
//     on it, and then the black crust closes over it (heat_tex.a);
//   * colour by local temperature: near-black crust, red breaks, orange, and
//     yellow only at the vent and in the fastest channels, in HDR for the bloom;
//   * the FRONT: heat = min(mix(prev, cur, turn_frac), cur) — it creeps toward
//     this turn's state and never past it — with a glowing toe where hot lava
//     stands behind a thin edge, and the surface raised by the heat so the
//     edge has thickness.
// LAVA_HIGH (Settings.quality "high", LavaFlowField.set_high): the crust is lit by
// the scene's sun and sky with its shadows, its folds have depth, and the melt is
// emission between them.
shader_type spatial;
#ifdef LAVA_HIGH
render_mode blend_mix, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;
#else
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;
#endif

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform sampler2D heat_tex : filter_linear, repeat_disable;
uniform sampler2D flow_tex : filter_linear, repeat_disable;
uniform sampler2D run_tex : filter_nearest, repeat_disable;   // RGBAF, see run_at
uniform sampler2D alt_tex : filter_nearest, repeat_disable;   // R32F, wu
uniform sampler2D crust_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float lift = 0.03;                // wu above the ground
uniform float n_cells = 34.0;
uniform float turn_frac = 0.0;
uniform float glow = 1.0;
uniform float fade_out = 1.0;
uniform float bulge = 0.16;               // wu the surface rises at full heat
uniform float cold_bulge = 0.05;          // ...and stands at once it is black
uniform float tex_cells = 4.6;            // cells one repeat of the art covers
uniform vec3 c_hot : source_color = vec3(1.0, 0.86, 0.42);
uniform vec3 c_yel : source_color = vec3(1.0, 0.56, 0.10);
uniform vec3 c_mid : source_color = vec3(0.90, 0.30, 0.05);
uniform vec3 c_deep : source_color = vec3(0.40, 0.035, 0.01);
uniform vec3 c_crust : source_color = vec3(0.155, 0.14, 0.14);

const vec3 SUN = vec3(0.42, 0.78, -0.46);  // the Standard crust's fixed light

varying vec2 cell;
varying vec3 v_n;
varying vec3 v_wp;

#ifdef LAVA_HIGH
#include "res://render/hq_light.gdshaderinc"
#ifdef LAVA_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#endif

vec2 hash2(vec2 p) {
	return fract(sin(vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3))))
			* 43758.5453);
}

// The drawn heat: toward this turn's value, never above it.
float front_heat(vec4 ht) {
	return min(mix(ht.g, ht.r, turn_frac), ht.r);
}

vec2 tuv(vec2 c) {
	return (c + 0.5) / n_cells;
}

vec3 ramp(float t) {
	vec3 c = mix(c_deep, c_mid, smoothstep(0.1, 0.5, t));
	c = mix(c, c_yel, smoothstep(0.42, 0.78, t));
	return mix(c, c_hot, smoothstep(0.84, 1.0, t));
}

// The surface at a point. `q` is the point in cells with y running along world z,
// so the pattern hangs on the ground and never on the bent, moving picture.
// Returns x how readily it melts (even over 0..1), y the height of the folds, zw
// the normal's lean along world x and z.
vec4 surface(vec2 q, vec2 dx, vec2 dy) {
	vec2 g = vec2(q.x, -q.y);
	vec2 g0 = floor(g);
	vec2 f = g - g0;
	f = f * f * (3.0 - 2.0 * f);
	vec4 sum = vec4(0.0);
	float wsum = 0.0;
	for (int k = 0; k < 4; k++) {
		vec2 o = vec2(float(k & 1), float(k >> 1));
		vec2 at = clamp(g0 + o, vec2(0.0), vec2(n_cells - 1.0));
		vec4 run = texelFetch(run_tex, ivec2(at), 0);
		float a = mix(run.x, run.y, turn_frac);
		vec2 along = vec2(cos(a), sin(a));
		vec2 side = vec2(-along.y, along.x);
		vec2 d = q - vec2(g0.x + o.x, -(g0.y + o.y));
		vec2 uv = vec2(dot(d, along) - mix(run.z, run.w, turn_frac), dot(d, side)) / tex_cells
				+ hash2(g0 + o);
		vec4 t = textureGrad(crust_tex, uv, vec2(dot(dx, along), dot(dx, side)) / tex_cells,
				vec2(dot(dy, along), dot(dy, side)) / tex_cells);
		vec2 w2 = mix(1.0 - f, f, o);
		// The stronger art wins, so two tiles meeting do not average to a grey.
		float w = w2.x * w2.y * (0.12 + pow(t.r, 3.0));
		vec2 n = t.ba * 2.0 - 1.0;
		sum += vec4(t.rg, along * n.x - side * n.y) * w;
		wsum += w;
	}
	return sum / max(wsum, 1e-5);
}

// The ground height under a point of the region, bilinear between corners
// (the mesh is a fixed grid; the flow moves the ground under it every turn).
float ground_at(vec2 c) {
	int last = int(n_cells) - 1;
	vec2 cl = clamp(c, vec2(0.0), vec2(float(last)));
	ivec2 i0 = ivec2(floor(cl));
	ivec2 i1 = min(i0 + ivec2(1), ivec2(last));
	vec2 f = cl - vec2(i0);
	float a00 = texelFetch(alt_tex, i0, 0).r;
	float a10 = texelFetch(alt_tex, ivec2(i1.x, i0.y), 0).r;
	float a01 = texelFetch(alt_tex, ivec2(i0.x, i1.y), 0).r;
	float a11 = texelFetch(alt_tex, i1, 0).r;
	return mix(mix(a00, a10, f.x), mix(a01, a11, f.x), f.y);
}

// ...as the terrain DRAWS it: flat triangles over half cells (GlobeMesh.SUBDIV), cut
// b-c. A finer mesh laid on the smooth height above sinks through them in the hollows.
float drawn_ground(vec2 c) {
	vec2 g = floor(c * 2.0) * 0.5;
	vec2 f = (c - g) * 2.0;
	float b = ground_at(g + vec2(0.5, 0.0));
	float d = ground_at(g + vec2(0.0, 0.5));
	if (f.x + f.y <= 1.0) {
		float a = ground_at(g);
		return a + f.x * (b - a) + f.y * (d - a);
	}
	float e = ground_at(g + vec2(0.5));
	return e + (1.0 - f.x) * (d - e) + (1.0 - f.y) * (b - e);
}

// The lava's thickness over it: raised by the heat, and a slab once it is cold.
float thick_at(vec2 c) {
	vec4 ht = textureLod(heat_tex, tuv(c), 0.0);
	return lift + max(bulge * smoothstep(0.0, 0.35, front_heat(ht)),
			cold_bulge * smoothstep(0.0, 0.5, ht.b));
}

float top_at(vec2 c) {
	return ground_at(c) + thick_at(c);
}

void vertex() {
	cell = UV;
	VERTEX.y = drawn_ground(UV) + thick_at(UV);
	v_n = normalize(vec3(top_at(UV - vec2(0.5, 0.0)) - top_at(UV + vec2(0.5, 0.0)), 1.0,
			top_at(UV + vec2(0.0, 0.5)) - top_at(UV - vec2(0.0, 0.5))));
	v_wp = VERTEX;
	if (curve_k > 0.0) {
		vec2 d = VERTEX.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * VERTEX.y;
		float drop = curve_k * (xv * xv + zv * zv);
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
	}
	// A hair toward the eye, which moves nothing on screen: far off, the depth
	// buffer cannot tell a cold crust from the ground it lies on.
	VERTEX += normalize(CAMERA_POSITION_WORLD - VERTEX) * 0.04;
}

void fragment() {
	vec2 c = cell;
	vec4 ht = texture(heat_tex, tuv(c));
	// Nothing has lit any corner here (not burning, no skin): draw nothing,
	// before paying for the surface.
	if (ht.r <= 0.0 && ht.b <= 0.0) {
		discard;
	}
	float h = front_heat(ht);
	vec4 fl = texture(flow_tex, tuv(c));
	vec2 fg = (fl.rg * 255.0 - 127.5) / 127.0;       // grid units, downhill
	vec2 q = vec2(c.x, -c.y);
	vec2 dx = dFdx(q);
	vec2 dy = dFdy(q);
	vec4 s = surface(q, dx, dy);
#ifdef LAVA_HIGH
	// The folds have depth: look again where the eye's line meets their height.
	vec3 eye = normalize(CAMERA_POSITION_WORLD - (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	q += eye.xz / max(eye.y, 0.35) * (s.y - 0.6) * 0.13;
	s = surface(q, dx, dy);
#endif
	// hh: the heat as the surface shows it — saturating early, so a one-cell
	// streak (bilinear heat that peaks only on its centre line) still runs bright.
	float hh = smoothstep(0.0, 0.55, h);
	// Where it runs: the channels, and the vent they are fed from.
	vec2 dv = c - (n_cells - 2.0) * 0.5;
	float vent = exp(-dot(dv, dv) / 5.0);
	float near = exp(-length(dv) / 9.0);
	float run = max(smoothstep(0.12, 0.7, fl.a), vent);
	// The edge: where the heat field falls through a noisy threshold (so the
	// rim is ragged, not the cell grid), never outside the burning corners.
	float e = h - 0.13 - (s.y - 0.5) * 0.34;
	float bank = 1.0 - smoothstep(0.0, 0.42, e);
	// How much of the surface is melt, and how hot that melt is.
	float fresh = smoothstep(0.0, 0.5, ht.a);   // no crust yet
	float young = smoothstep(0.5, 1.0, ht.a);   // ...and still yellow
	float hf = smoothstep(0.02, 0.3, h);        // open to its very edge
	float cover = hh * mix(0.13, 0.62, run) * mix(0.72, 1.1, near) * (1.0 - 0.85 * bank);
	cover = mix(cover, hf * mix(0.8, 1.0, young) * (1.0 - 0.25 * bank * (1.0 - young)), fresh);
	float over = s.x - (1.0 - cover);
	float soft = 0.075 + 0.5 * max(length(dx), length(dy)) / tex_cells * 4.0;
	float melt = smoothstep(-soft, soft, over) * step(0.004, cover);
	// (Hottest in the middle of a break, in the channels, and near the vent; it
	// reddens and dims as the sim's fire dies and the farther it has come.)
	float core = clamp(over / max(cover, 0.15), 0.0, 1.0);
	float T = clamp((0.45 + 0.55 * h) * mix(hh, hf, fresh) * (0.1 + (0.3 + 0.62 * core) * mix(0.38 + 0.4 * run + 0.42 * near, 0.78, fresh)
			+ 0.3 * vent), 0.0, 1.0);
	T = mix(T, hf * (0.74 + 0.24 * core), young);
	vec3 mol = ramp(T) * mix(0.5, 1.15, core) * (0.75 + 0.5 * s.y);
	mol *= 1.0 + 1.2 * T * T;                           // HDR for the bloom
	// The crust beside a break is still red from inside.
	float warm = smoothstep(0.3, 0.0, -over) * hh * (0.25 + 0.5 * run);
	vec3 ember = c_deep * warm * (0.5 + s.y);
	// The toe of the flow glows where hot lava stands just upstream.
	float up = front_heat(texture(heat_tex, tuv(c - fg * 0.9)));
	float lip = smoothstep(0.0, 0.03, e) * (1.0 - smoothstep(0.05, 0.16, e))
			* smoothstep(0.25, 0.6, up) * smoothstep(0.55, 0.8, s.x);
	mol = mix(mol, ramp(0.5) * 1.3, lip);
	melt = max(melt, lip * 0.85);
	// Box edge: fade out over the last two cells.
	float ex = min(min(c.x, n_cells - 1.0 - c.x), min(c.y, n_cells - 1.0 - c.y));
	float boxf = clamp(ex / 2.0, 0.0, 1.0);
	// Lava where the sim burns (never where every corner is out), then the
	// cooled skin it leaves, fading on the turn clock (OURS: B falls 1 a turn),
	// its deepest breaks dull red for the first few seconds.
	float body = smoothstep(0.0, 0.035, e) * step(0.0005, ht.r);
	// (Whole while it is LavaFlowField.SKIN_COLD, 0.6, or more; then it wears away.)
	float sk = min(ht.b / 0.6, 1.0);
	float skin = 0.9 * smoothstep(0.0, 0.3, sk) * smoothstep(0.25, 0.45, s.y * 0.5 + sk * 0.5);
	vec3 dying = c_deep * 1.4 * smoothstep(0.8, 0.98, s.x) * smoothstep(0.65, 1.0, ht.b);
	vec3 fire = mix(dying, mix(ember, mol, melt), body);
	float rock = 1.0 - melt * body;
	vec3 crust = c_crust * mix(0.35, 1.25, s.y);
	vec3 n = normalize(v_n + vec3(s.z, 0.0, s.w) * mix(1.1, 0.3, melt));
	ALPHA = max(body, skin) * boxf * fade_out;
#ifdef LAVA_HIGH
	ALBEDO = crust * rock * 0.42;                       // under a sun this strong
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);
	ROUGHNESS = mix(0.55, 0.75, s.y);
	SPECULAR = 0.3 * rock;
#ifdef LAVA_RAYS
	rt_spec = SPECULAR;
#endif
	AO = 1.0;
	IRRADIANCE = vec4(hq_ambient(n, 1.0) * mix(0.35, 1.0, s.y), 1.0);
	EMISSION = fire * glow;
#else
	crust *= 0.35 + 1.1 * max(dot(n, SUN), 0.0);
	ALBEDO = crust * rock + fire * glow;
#endif
}
