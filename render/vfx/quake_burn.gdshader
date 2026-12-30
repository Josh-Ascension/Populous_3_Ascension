// OURS (Ascension Earthquake look "rift"; render/vfx/QuakeFireField.gd,
// docs/ascension/lava.md). The ground the SIM has set burning (burn byte > 128),
// drawn as dark torn rock with embers down in its cracks, over the terrain's own
// red burn rows (cliff0). RENDER ONLY. heat_tex R = this turn's heat, G = the
// scorch it leaves, both one texel per grid cell, uploaded once a game turn. The
// rock is a photographed one (Dark Rock, Poly Haven, CC0).
// Mesh: one fixed grid, lifted onto alt_tex in the vertex shader (the quake
// sinks the ground under it), curvature dropped per vertex as lava_flow does.
// LAVA_HIGH: lit by the scene's sun and sky.
shader_type spatial;
#ifdef LAVA_HIGH
render_mode blend_mix, depth_draw_never, cull_disabled, fog_disabled, world_vertex_coords;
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
uniform sampler2D alt_tex : filter_nearest, repeat_disable;   // R32F, wu
uniform sampler2D rock_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float n_cells = 30.0;
uniform float lift = 0.05;
uniform float glow = 1.0;
uniform float fade_out = 1.0;

const vec3 SUN = vec3(0.42, 0.78, -0.46);
uniform float rift_heat = 0.0;            // the lava in the rift beside it
uniform vec2 rift_n = vec2(0.0, -1.0);    // across the rift (grid axes)
uniform vec2 rift_at = vec2(0.0);         // its middle, in this mesh's cells
const vec3 ROCK = vec3(0.095, 0.078, 0.07);

varying vec2 cell;
varying vec3 v_wp;

#ifdef LAVA_HIGH
#include "res://render/hq_light.gdshaderinc"
#ifdef LAVA_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#endif

vec2 tuv(vec2 c) {
	return (c + 0.5) / n_cells;
}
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

void vertex() {
	cell = UV;
	VERTEX.y = ground_at(UV) + lift;
	v_wp = VERTEX;
	if (curve_k > 0.0) {
		vec2 d = VERTEX.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * VERTEX.y;
		float drop = curve_k * (xv * xv + zv * zv);
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
	}
}

void fragment() {
	vec4 ht = texture(heat_tex, tuv(cell));
	if (ht.r <= 0.01 && ht.g <= 0.01) {
		discard;
	}
	vec3 n = normalize(cross(dFdy(v_wp), dFdx(v_wp)));
	n *= n.y < 0.0 ? -1.0 : 1.0;
	// Laid flat on level ground and upright on the scarp, so it never smears.
	vec2 q = vec2(cell.x, -cell.y);
	vec4 flat_r = texture(rock_tex, q * 0.36);
	vec4 wall_r = texture(rock_tex, vec2(q.x - q.y, v_wp.y) * 0.36 + 0.37);
	vec4 r = mix(flat_r, wall_r, smoothstep(0.86, 0.66, n.y));
	vec2 b = r.ba * 2.0 - 1.0;
	// Ragged by the rock's own height, never by the cell grid.
	float body = smoothstep(0.0, 0.16, max(ht.r * 1.6, ht.g) - 0.62 + (r.g - 0.5) * 0.75);
	// Embers: only the deepest cracks, breathing slowly, out as the sim's fire dies.
	float crack = smoothstep(0.30, 0.10, r.g + 0.16 * (1.0 - r.r)) * smoothstep(0.25, 0.8, ht.r);
	float beat = 0.8 + 0.2 * sin(TIME * 1.7 + cell.x * 2.1 + cell.y * 3.3);
	vec3 fire = mix(vec3(0.45, 0.02, 0.002), vec3(1.0, 0.20, 0.015), crack * ht.r) * crack * beat * glow;
	vec2 fromr = cell - rift_at;
	float across = dot(fromr, rift_n);
	float reach = 1.0 - smoothstep(4.0, 9.0, length(fromr));
	fire += vec3(1.0, 0.17, 0.02) * rift_heat * reach * exp(-abs(across) * 1.1)
			* mix(0.05, 0.42, r.r * r.g) * (0.35 + 0.65 * max(dot(n.xz, vec2(rift_n.x, -rift_n.y)), 0.0));
	vec3 rock = ROCK * mix(0.3, 1.5, r.r) * mix(0.5, 1.1, r.g);
	vec3 nn = normalize(n + vec3(b.x, 0.0, b.y) * 0.8);
	ALPHA = body * fade_out;
#ifdef LAVA_HIGH
	ALBEDO = rock;
	NORMAL = normalize((VIEW_MATRIX * vec4(nn, 0.0)).xyz);
	ROUGHNESS = 0.85;
	SPECULAR = 0.3;
#ifdef LAVA_RAYS
	rt_spec = SPECULAR;
#endif
	AO = 1.0;
	IRRADIANCE = vec4(hq_ambient(nn, 1.0) * mix(0.4, 1.0, r.g), 1.0);
	EMISSION = fire;
#else
	ALBEDO = rock * (0.45 + 1.0 * max(dot(nn, SUN), 0.0)) + fire;
#endif
}
