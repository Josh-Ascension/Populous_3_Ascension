// OURS (Ascension; docs/ascension/firestorm.md). A real simulated explosion played off
// a picture sheet of 8 x 8 moments (ascension_data/vfx/burst.png): red = square root of
// the fire's heat / 6, green = the light on the smoke, alpha = how much the smoke
// covers. Fire adds light and smoke hides what is behind it, in one quad.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_disabled,
	fog_disabled, skip_vertex_transform;

uniform sampler2D sheet : filter_linear_mipmap, repeat_disable;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float time_s = 0.0;
uniform float seed = 0.0;
uniform float glow = 0.85;           // how bright the fire burns
uniform float low = 0.2;             // the burst's own ground, below the picture's middle (in heights)
uniform float soft = 0.35;
uniform vec3 c_smoke : source_color = vec3(0.52, 0.47, 0.42);
#include "res://render/vfx_soft.gdshaderinc"

void vertex() {
	vec3 c = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	float size = length(MODEL_MATRIX[1].xyz);
	VERTEX = c + vec3(VERTEX.x, VERTEX.y + low, 0.0) * size;
	VERTEX *= 1.0 - size * 0.12 / length(VERTEX);      // a little nearer: less of it sinks in a slope
	// Half of them mirrored, and each leaning its own way a little.
	float m = fract(seed * 0.618) < 0.5 ? 1.0 : -1.0;
	float a = (fract(seed * 1.37) - 0.5) * 0.5;
	vec2 q = vec2((UV.x - 0.5) * m, UV.y - 0.5 - low);
	UV = vec2(q.x * cos(a) - q.y * sin(a), q.x * sin(a) + q.y * cos(a)) + vec2(0.5, 0.5 + low);
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

vec4 moment(vec2 uv, float i, vec2 dx, vec2 dy) {
	return textureGrad(sheet, (vec2(mod(i, 8.0), floor(i / 8.0)) + clamp(uv, 0.008, 0.992)) / 8.0, dx, dy);
}

void fragment() {
	if (min(UV.x, UV.y) < 0.0 || max(UV.x, UV.y) > 1.0) {
		discard;
	}
	float at = age * 63.0;
	float i = floor(at);
	vec2 dx = dFdx(UV) / 8.0;
	vec2 dy = dFdy(UV) / 8.0;
	vec4 s = mix(moment(UV, i, dx, dy), moment(UV, min(i + 1.0, 63.0), dx, dy), at - i);
	float heat = s.r * s.r * 6.0;
	vec3 c = mix(vec3(0.0), vec3(0.42, 0.035, 0.002), smoothstep(0.0, 0.35, heat));
	c = mix(c, vec3(0.95, 0.2, 0.012), smoothstep(0.25, 1.1, heat));
	c = mix(c, vec3(1.0, 0.5, 0.06), smoothstep(0.9, 2.8, heat));
	c = mix(c, vec3(1.3, 0.95, 0.38), smoothstep(3.2, 6.0, heat));
	float fade = 1.0 - smoothstep(0.55, 1.0, age);
	float smoke = s.a * fade;
	float cover = max(smoke, smoothstep(0.0, 0.7, heat) * 0.75);
	float f = vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft);
	ALBEDO = (c * glow + c_smoke * (0.07 + 0.93 * s.g) * smoke) * f;
	ALPHA = cover * f;
	if (cover < 0.003) {
		discard;
	}
}
