// OURS (Ascension chimney smoke, Settings.chimney_smoke = "ascension";
// render/BuildingSmoke.gd draws it, render/vfx/AscSmoke.gd builds the mesh).
//
// A whole plume in ONE static mesh and ONE draw, animated entirely here: no
// particle process, no per-frame CPU work. The mesh holds PUFFS quads, each
// vertex carrying its quad's corner (VERTEX.xy, +-0.5) and, in COLOR, the puff's
// phase (r, 0..1 in index order), two seeds (g, b) and its index rank (a). Each
// puff loops on its own clock, t = fract(TIME / life + phase + seed): born small
// at the chimney mouth, rising, swelling, leaning down the wind and fading out.
// Each is a billow of simulated smoke (burst.png, as dust_billow.gdshader reads
// it) that ages through the sheet, so it unrolls as it climbs.
//
// Rank < density decides which puffs are drawn at all, so a part-filled hut puts
// out a run of puffs and then a gap, and a full one a steady trail; density 0
// draws nothing (BuildingSmoke hides the node then anyway).
//
// Positions are built in WORLD space from the node's own origin (the chimney
// point, a child of the building node), then billboarded: the plume rises along
// world up and drifts with a world-space wind whatever the hut's rotation.
// The vertices move on the GPU, so the instance carries a custom AABB.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, skip_vertex_transform;

instance uniform float density = 1.0;
instance uniform float seed = 0.0;

uniform sampler2D sheet : filter_linear_mipmap, repeat_disable;
uniform float life_s = 6.0;
uniform float rise = 0.40;
uniform vec3 wind = vec3(0.22, 0.0, -0.13);
uniform float size0 = 0.30;
uniform float size1 = 1.25;
uniform float opacity = 0.85;
uniform float first = 27.0;             // the moments of the sheet that are smoke and no fire
uniform float last = 52.0;
uniform vec3 c_lit : source_color = vec3(1.0, 0.96, 0.89);
uniform vec3 c_shade : source_color = vec3(0.52, 0.50, 0.50);
uniform float soft = 0.30;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
#include "res://render/vfx_soft.gdshaderinc"

varying flat float v_at;
varying flat float v_alpha;

void vertex() {
	float s1 = COLOR.g;
	float s2 = COLOR.b;
	float t = fract(TIME / life_s + COLOR.r + seed);
	float age_s = t * life_s;
	float up = rise * life_s * (1.0 - pow(1.0 - t, 1.7));
	vec3 drift = wind * age_s * (0.35 + 0.65 * t);
	vec3 wander = vec3(sin(age_s * 0.9 + s1 * 6.28), 0.0, cos(age_s * 0.7 + s2 * 6.28)) * 0.16 * t;
	vec3 origin = MODEL_MATRIX[3].xyz;
	float size = mix(size0, size1, pow(t, 0.8)) * (0.8 + 0.4 * s2);
	// Half of them mirrored, each turning its own way.
	float a = (s1 - 0.5) * 1.1 + age_s * (s2 - 0.5) * 0.25;
	vec2 c = vec2(VERTEX.x * cos(a) - VERTEX.y * sin(a), VERTEX.x * sin(a) + VERTEX.y * cos(a));
	float on = step(COLOR.a, density - 0.0001);      // rank against the head count
	vec3 at = (VIEW_MATRIX * vec4(origin + vec3(0.0, up, 0.0) + drift + wander, 1.0)).xyz;
	VERTEX = at + vec3(c * size * on, 0.0);
	if (s2 < 0.5) {
		UV.x = 1.0 - UV.x;
	}
	v_at = mix(first, last - 5.0, t) + s1 * 4.0;
	v_alpha = opacity * smoothstep(0.0, 0.035, t) * pow(1.0 - t, 1.3) * (0.55 + 0.45 * density);
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

vec2 moment(vec2 uv, float i, vec2 dx, vec2 dy) {
	return textureGrad(sheet, (vec2(mod(i, 8.0), floor(i / 8.0)) + clamp(uv, 0.008, 0.992)) / 8.0, dx, dy).ga;
}

void fragment() {
	float i = floor(v_at);
	vec2 dx = dFdx(UV) / 8.0;
	vec2 dy = dFdy(UV) / 8.0;
	vec2 s = mix(moment(UV, i, dx, dy), moment(UV, i + 1.0, dx, dy), v_at - i);
	float a = s.y * smoothstep(0.48, 0.10, length(UV - vec2(0.47, 0.46))) * v_alpha;
	if (a < 0.004) {
		discard;
	}
	a *= vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft);
	ALBEDO = mix(c_shade, c_lit, clamp(s.x * 1.3, 0.0, 1.0)) * a;
	ALPHA = a;
}
