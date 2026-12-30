// A SPELL'S STREAK (OURS; render/vfx/SpellTrail.gd): the material of a Godot
// Trail3D behind a moving spark or wisp of wind. Additive and unlit, hot at the
// head (UV.x 0) and gone at the tail (UV.x 1), soft across (UV.y).
//
// The vertex stage faces the ribbon to the camera itself (the node hands the
// centre line, its tangent in CUSTOM0.xyz and the signed half width in
// CUSTOM0.w) and does two things the built-in material does not: a segment
// seen nearly end-on fades out instead of folding into a bar, and the flat
// world's curvature drop is applied per vertex (curve_k 0 = off, for heads
// that were already placed on the curved ground).
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled,
		skip_vertex_transform, fog_disabled;

uniform vec3 c_head : source_color = vec3(1.0, 0.9, 0.6);
uniform vec3 c_tail : source_color = vec3(0.8, 0.2, 0.02);
uniform float intensity = 1.5;
uniform float taper = 1.3;      // how fast the light falls along the tail
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;
uniform float soft = 1.6;       // world units in front of a surface over which it fades (0 = off)
uniform float head_fade = 0.04;  // the share of its length over which the head comes in
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

varying float v_facing;

vec3 dropped(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	float dr = curve_k * (xv * xv + zv * zv);
	return w - dr * vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
}

void vertex() {
	vec3 p = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 t = mat3(MODELVIEW_MATRIX) * CUSTOM0.xyz;
	if (curve_k > 0.0) {
		vec3 w = (INV_VIEW_MATRIX * vec4(p, 1.0)).xyz;
		p = (VIEW_MATRIX * vec4(dropped(w), 1.0)).xyz;
	}
	v_facing = 0.0;
	if (dot(t, t) > 1e-10) {
		vec3 side = cross(normalize(t), normalize(-p));
		float s = length(side);
		v_facing = smoothstep(0.08, 0.35, s);
		if (s > 1e-4) {
			p += side / s * CUSTOM0.w;
		}
	}
	VERTEX = p;
	NORMAL = vec3(0.0, 0.0, 1.0);
}

void fragment() {
	float along = clamp(UV.x, 0.0, 1.0);
	float across = 1.0 - abs(UV.y * 2.0 - 1.0);
	float body = smoothstep(0.0, 0.75, across);
	float a = body * pow(1.0 - along, taper) * smoothstep(0.0, head_fade, along) * v_facing * COLOR.a;
	// Fades out as it nears the land, so a hill's edge does not slice it.
	if (soft > 0.0) {
		vec4 behind = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, texture(depth_tex, SCREEN_UV).r, 1.0);
		a *= smoothstep(0.0, soft, VERTEX.z - behind.z / behind.w);
	}
	ALBEDO = mix(c_head, c_tail, smoothstep(0.0, 0.7, along)) * COLOR.rgb * intensity;
	ALPHA = clamp(a, 0.0, 1.0);
}
