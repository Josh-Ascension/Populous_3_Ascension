// OURS (Ascension burning buildings; render/vfx/BuildingFireVfx.gd). An OVERLAY
// pass (GeometryInstance3D.material_overlay) over a burning building's own
// model, which is untouched. Two things a fire does to the walls it burns:
//   * LIGHT: warm, flickering light thrown on the walls by the flames at the
//     building's fire points (`spots`, building-local), reaching higher as the
//     fire climbs (`climb`). The models are unlit, so this is how the fire
//     lights them. It takes the wall's own light and dark, is broken up by a
//     moving noise and is red at its edge, so it never lies on a building as one
//     flat colour;
//   * CHAR ("blaze" only, `char_amount` > 0): a blackening that creeps up from
//     the base in a ragged noise front, with glowing cracks in the charred
//     part while the fire burns.
// Premultiplied: the light is added, the char covers.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled,
	shadows_disabled, world_vertex_coords;

uniform mat4 to_local;                    // world -> the building's frame
uniform float height = 2.0;               // the building's height, wu
uniform float intensity = 0.0;            // the fire's size 0..1
uniform float climb = 0.0;                // how far up the fire has reached, 0..1
uniform float glow = 1.0;
uniform float char_amount = 0.0;
uniform float time_s = 0.0;
uniform int spot_count = 0;
uniform vec4 spots[8];                    // xyz building-local, w radius
// The building's own texture, for its colour-keyed cut-outs (picket fences,
// a construction stage's open frame): an overlay pass knows nothing of the
// base pass's `discard`, so without this it paints the holes solid.
uniform bool use_cut = false;
uniform sampler2D cut_tex : filter_nearest;
// The same texture, for how light or dark the wall is where the firelight falls.
uniform sampler2D wall_tex : source_color, filter_linear_mipmap;

// The terrain's curvature: the models bend by it per vertex (model.gdshader), so
// a layer over them must bend the same way or the two surfaces cross and the
// char flashes on and off as the camera turns.
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;
const float LIFT = 0.012;                 // wu towards the camera, clear of rounding

varying vec3 lp;

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

#include "res://render/vfx/burn_char.gdshaderinc"

void vertex() {
	lp = (to_local * vec4(VERTEX, 1.0)).xyz;
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz)) * up_view;
	}
	VERTEX += normalize(CAMERA_POSITION_WORLD - VERTEX) * LIFT;
}

void fragment() {
	if (use_cut && texture(cut_tex, UV).a < 0.5) {
		discard;
	}
	float t = time_s;
	float hgt = max(height, 0.1);
	float h = lp.y / hgt;
	// 1. Firelight.
	float reach = climb * hgt;
	float L = 0.0;
	for (int i = 0; i < 8; i++) {
		if (i >= spot_count) {
			break;
		}
		vec4 s = spots[i];
		vec3 d = lp - s.xyz;
		d.y = max(0.0, d.y - reach * 0.85) * 1.2;
		L += exp(-dot(d, d) / max(s.w * s.w, 0.01));
	}
	float flick = 0.78 + 0.16 * sin(t * 9.1) * sin(t * 5.3)
			+ 0.22 * (bc_noise(vec2(t * 3.3, lp.x + lp.z)) - 0.5);
	L = min(L, 1.0) * intensity * flick * glow;
	float lick = bc_noise(vec2(lp.x * 2.3 + lp.z * 1.7, lp.y * 2.6 - t * 1.4));
	L *= mix(0.3, 1.0, smoothstep(0.25, 0.7, lick));
	float tone = use_cut ? dot(texture(wall_tex, UV).rgb, vec3(0.2126, 0.7152, 0.0722)) : 0.2;
	// 2. Soot, creeping up from the base.
	vec2 bc = burn_char(lp, h, char_amount);
	vec3 light = mix(vec3(1.0, 0.17, 0.02), vec3(1.0, 0.46, 0.13), L) * L
			* (0.02 + 0.75 * tone) * (1.0 - 0.55 * bc.x);
	ALBEDO = light + burn_ember(lp, t) * bc.y * intensity;
	ALPHA = bc.x;
}
