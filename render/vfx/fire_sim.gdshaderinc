// OURS (Ascension's fire; render/vfx/SimFire.gd). What fire_volume.gdshader needs
// to play one simulated fire (tools/blender/sim_fire.py, tools/bake_fire.py): the
// uniforms, the curvature, each body's strength and the colour by heat.
uniform float time_s = 0.0;
uniform float intensity = 1.0;       // the whole fire's size, 0..1
uniform float climb = 2.0;           // bodies whose height fraction is below this burn
uniform float hdr = 1.5;             // how far the hottest part goes past white (bloom)
uniform float heat = 1.0;            // hotter (yellower, brighter) than the stored flame
uniform float frames = 32.0;
uniform float fps = 15.0;
uniform float rise = 0.036;          // how far the flames climb in one stored frame (0..1)
uniform vec2 grid = vec2(8.0, 4.0);  // stored frames across and down
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
// The terrain's curvature, for a fire whose node is not dropped by Main.
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

// How strongly this body burns now: lit by the climb, breathing a little.
float body_strength(vec4 c) {
	float g = smoothstep(c.y - 0.02, c.y + 0.14, climb) * intensity * c.w;
	return g * (0.93 + 0.07 * sin(time_s * 2.3 + c.x * 7.0));
}

// Fire's own light by heat: deep red, orange, yellow, and a small pale core.
vec3 fire_ramp(float h) {
	vec3 c = mix(vec3(0.16, 0.012, 0.002), vec3(0.85, 0.13, 0.012), smoothstep(0.02, 0.32, h));
	c = mix(c, vec3(1.0, 0.46, 0.07), smoothstep(0.22, 0.52, h));
	c = mix(c, vec3(1.0, 0.74, 0.26), smoothstep(0.48, 0.86, h));
	return c * mix(0.75, hdr, smoothstep(0.35, 1.0, h));
}

vec2 cell_of(float f) {
	f = mod(f, frames);
	return vec2(mod(f, grid.x), floor(f / grid.x));
}
