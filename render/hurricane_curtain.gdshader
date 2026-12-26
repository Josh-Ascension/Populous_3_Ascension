// THE HURRICANE's RAIN CURTAIN (OURS, Ascension; render/HurricaneFx.gd,
// hurricane_clouds = volume). An open cone from the cloud base to the land:
// the grey shaft of heavy rain that joins a storm to the ground when it is seen
// from the side. Streaked by one read of the storm's noise, slanted and turning
// with the wind, faded where the cone is edge-on (no outline), under the cloud
// base, and into the ground, whose height it follows.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D hmap : filter_linear, repeat_disable;   // ground heights round the eye, wu
uniform vec2 hmap_origin = vec2(-10.0);
uniform float hmap_n = 21.0;
uniform vec3 cone = vec3(2.3, 3.4, 4.8);     // radius at the ground, at the top, top height
uniform float turn = 0.95;                   // rad/s
uniform float opacity = 0.62;
uniform float strength = 1.0;
uniform float age = 0.0;
uniform float flash = 0.0;
uniform vec4 col : source_color = vec4(0.42, 0.45, 0.51, 1.0);

varying float v_up;      // 0 at the ground .. 1 at the cloud base
varying float v_edge;
varying vec2 v_uv;

void vertex() {
	float r = mix(cone.x, cone.y, VERTEX.y);
	vec3 v = vec3(VERTEX.x * r, 0.0, VERTEX.z * r);
	float gnd = textureLod(hmap, (vec2(v.x, -v.z) - hmap_origin + 0.5) / hmap_n, 0.0).r;
	v.y = mix(min(gnd, cone.z - 0.4), cone.z, VERTEX.y);
	vec3 w = (MODEL_MATRIX * vec4(v, 1.0)).xyz;
	vec3 n = normalize((MODEL_MATRIX * vec4(VERTEX.x, 0.0, VERTEX.z, 0.0)).xyz);
	v_edge = abs(dot(n, normalize(CAMERA_POSITION_WORLD - w)));
	v_up = VERTEX.y;
	v_uv = UV;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
}

void fragment() {
	// UV.x runs once round, counter-clockwise; whole repeats keep the seam shut.
	float u = v_uv.x - age * turn / 6.2831853;
	float s = texture(noise_tex, vec2(u * 5.0, v_up * 0.10 + age * 0.35)).r;
	float a = 0.4 + 0.6 * s;
	a *= smoothstep(0.0, 0.35, v_up) * (1.0 - smoothstep(0.88, 1.0, v_up));
	a *= smoothstep(0.08, 0.75, v_edge);
	ALBEDO = col.rgb * (0.75 + 0.35 * s) * (1.0 + 1.2 * flash);
	ALPHA = clamp(a * opacity * strength, 0.0, 1.0);
}
