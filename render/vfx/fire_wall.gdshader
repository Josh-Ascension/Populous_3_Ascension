// OURS (Ascension burning buildings; render/vfx/BuildingFireVfx.gd). An OVERLAY
// pass (GeometryInstance3D.material_overlay) over a burning building's own
// model, which is untouched. Two things a fire does to the walls it burns:
//   * LIGHT: warm, flickering light thrown on the walls by the flames at the
//     building's fire points (`spots`, building-local), reaching higher as the
//     fire climbs (`climb`). The models are unlit, so this is how the fire
//     lights them;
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

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	float s = vnoise(p) * 0.5;
	s += vnoise(p * 2.03 + vec2(17.1, 9.3)) * 0.3;
	s += vnoise(p * 4.07 + vec2(3.7, 41.9)) * 0.2;
	return s;
}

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
			+ 0.22 * (vnoise(vec2(t * 3.3, lp.x + lp.z)) - 0.5);
	L = min(L, 1.0) * intensity * flick * glow;
	vec3 light = vec3(1.0, 0.36, 0.08) * L * 0.13;
	// 2. Char, creeping up from the base.
	float c = 0.0;
	float crack = 0.0;
	if (char_amount > 0.0) {
		float n = fbm(lp.xz * 2.1 + vec2(lp.y * 1.6, lp.y * 0.7));
		float front = char_amount * 1.35 - h * 0.6;
		c = smoothstep(0.0, 0.22, front + (n - 0.5) * 0.7) * min(1.0, char_amount * 3.0);
		float cr = fbm(lp.xz * 5.5 + vec2(lp.y * 4.0, -lp.y * 3.0));
		// Glowing cracks only in patches of the deepest char, not a web over
		// every wall.
		float patch = smoothstep(0.58, 0.72, fbm(lp.xz * 1.3 + vec2(-lp.y * 1.1, 4.7)));
		crack = (1.0 - smoothstep(0.0, 0.018, abs(cr - 0.5))) * c * intensity * patch;
	}
	vec3 ember = vec3(1.0, 0.30, 0.04) * crack * (0.9 + 0.5 * sin(t * 4.0 + lp.y * 9.0));
	ALBEDO = light + ember;
	ALPHA = c * 0.8;
}
