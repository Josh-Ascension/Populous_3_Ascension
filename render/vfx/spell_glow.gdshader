// OURS (Ascension spell shot, the "plume" look): the round glow at the head of the shot
// and the flash where it lands. lightning_flash.gdshader draws the same glow, but as an
// upright card the ground slices off in a straight line, which reads as a hard block of
// light. This one is not depth tested: it fades by how far each pixel of the card has gone
// behind what stands there, so its foot melts away and a hill well in front still hides it.
// With `ground` up it also lights the land round the landing: a pool and one spreading
// ring, placed by each pixel's own distance from the landing, so they lie on any slope.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, depth_test_disabled, cull_disabled,
	fog_disabled, shadows_disabled;

uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float intensity = 1.0;
uniform float ground = 0.0;
uniform float soft = 1.6;            // wu behind the land at which the glow is gone
uniform vec3 c_hot : source_color = vec3(1.0);
uniform vec3 c_rim : source_color = vec3(0.35, 0.50, 1.0);

varying flat vec3 v_mid;             // the glow's middle, view space
varying flat float v_half;           // half the card, wu

void vertex() {
	v_half = 0.5 * length(MODEL_MATRIX[0].xyz);
	v_mid = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	MODELVIEW_MATRIX = mat4(vec4(2.0 * v_half, 0.0, 0.0, 0.0), vec4(0.0, 2.0 * v_half, 0.0, 0.0),
			vec4(0.0, 0.0, 1.0, 0.0), vec4(v_mid, 1.0));
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float edge = smoothstep(1.0, 0.6, r);
	float dz = max(textureLod(depth_tex, SCREEN_UV, 0.0).x, 1e-6);
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
	vec3 there = sv.xyz / sv.w;      // what stands at this pixel, view space
	float f = (1.0 - age) * (1.0 - age);
	float shown = 1.0 - smoothstep(0.0, soft, there.z - VERTEX.z);
	float k = (exp(-r * r * 6.0) + exp(-r * 3.0) * 0.25) * shown;
	vec3 col = mix(c_rim, c_hot, clamp(exp(-r * r * 9.0) * 1.3, 0.0, 1.0)) * k;
	float d = min(distance(there, v_mid) / max(v_half, 1e-4), 4.0);
	float ring = (d - 0.50) / 0.13;
	col += c_rim * ground * (exp(-d * d * 7.0) * 0.55 + exp(-ring * ring) * 0.35);
	ALBEDO = col * edge * f * intensity;
	ALPHA = 1.0;
}
