// OURS (Ascension; docs/ascension/firestorm.md). Dust thrown up by the ground, a particle a
// billow. Each one plays the smoke of a real simulated explosion (ascension_data/vfx/
// burst.png, 8 x 8 moments; green = the light on it, alpha = how much it covers) in the
// particle's own colour, so it has lumps, a lit side and a shaded one.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, skip_vertex_transform;

uniform sampler2D sheet : filter_linear_mipmap, repeat_disable;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform float soft = 0.9;
uniform float first = 25.0;          // the moments of the sheet that are smoke and no fire
uniform float last = 55.0;
#include "res://render/vfx_soft.gdshaderinc"

varying flat float v_at;

void vertex() {
	vec3 c = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	float id = fract(float(INSTANCE_ID) * 0.6180339 + 0.17);
	// Half of them mirrored, each leaning its own way a little.
	float a = (fract(id * 7.31) - 0.5) * 1.1;
	vec2 q = vec2((UV.x - 0.5) * (id < 0.5 ? 1.0 : -1.0), UV.y - 0.5);
	UV = vec2(q.x * cos(a) - q.y * sin(a), q.x * sin(a) + q.y * cos(a)) + 0.5;
	VERTEX = c + vec3(VERTEX.xy * length(MODEL_MATRIX[1].xyz), 0.0);
	v_at = mix(first, last - 8.0, clamp(INSTANCE_CUSTOM.y, 0.0, 1.0)) + fract(id * 3.7) * 7.0;
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

vec4 moment(vec2 uv, float i, vec2 dx, vec2 dy) {
	return textureGrad(sheet, (vec2(mod(i, 8.0), floor(i / 8.0)) + clamp(uv, 0.008, 0.992)) / 8.0, dx, dy);
}

void fragment() {
	if (min(UV.x, UV.y) < 0.0 || max(UV.x, UV.y) > 1.0) {
		discard;
	}
	float i = floor(v_at);
	vec2 dx = dFdx(UV) / 8.0;
	vec2 dy = dFdy(UV) / 8.0;
	vec4 s = mix(moment(UV, i, dx, dy), moment(UV, i + 1.0, dx, dy), v_at - i);
	// Dust has no firm edge: thin each billow outwards, so neighbours melt together.
	float a = s.a * smoothstep(0.46, 0.06, length((UV - vec2(0.47, 0.46)) * vec2(1.15, 0.95))) * COLOR.a
		* vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft);
	if (a < 0.003) {
		discard;
	}
	vec3 tint = pow(COLOR.rgb, vec3(2.2));
	ALBEDO = tint * (0.30 + 1.15 * s.g) * a;
	ALPHA = a;
}
