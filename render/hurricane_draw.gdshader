// THE HURRICANE's PARTICLE DRAW (OURS; render/HurricaneFx.gd). One quad per
// particle, built in the vertex stage from the particle's TRANSFORM as
// hurricane_particles.gdshader writes it (basis Y = streak vector, |basis X| =
// width, origin = centre):
//   kind 0 STREAK - a rain streak, a quad along its velocity turned to face
//                   the camera about that axis, bright at the leading end;
//   kind 1 PUFF   - a soft camera-facing blob smeared along its motion;
//   kind 2 CHIP   - a small solid chip (debris, leaves).
// The original's curvature drop (render/terrain.gdshader, "The FLAT world")
// is applied to the particle's centre with the terrain's own uniforms, so the
// storm stays on the curved ground at the edge of the view.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

uniform int kind = 0;
uniform float flash = 0.0;
uniform float fine = 0.0;      // 1 = the volume look: hair-thin rain, leaf-shaped chips
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

varying vec2 v_uv;

vec3 dropped(vec3 w) {
	if (curve_k <= 0.0) return w;
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	float dr = curve_k * (xv * xv + zv * zv);
	return w - dr * vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
}

void vertex() {
	vec3 c = dropped(MODEL_MATRIX[3].xyz);
	vec3 ax = MODEL_MATRIX[1].xyz;
	float wid = length(MODEL_MATRIX[0].xyz);
	vec3 wp;
	if (kind == 1) {
		vec3 r = INV_VIEW_MATRIX[0].xyz;
		vec3 u = INV_VIEW_MATRIX[1].xyz;
		wp = c + r * VERTEX.x * wid + u * VERTEX.y * wid * 0.6 + ax * VERTEX.x * 0.6;
	} else {
		vec3 to_cam = normalize(CAMERA_POSITION_WORLD - c);
		float l = max(length(ax), 1e-4);
		vec3 axn = ax / l;
		vec3 side = cross(axn, to_cam);
		side = length(side) < 1e-3 ? INV_VIEW_MATRIX[0].xyz : normalize(side);
		if (kind == 0 && fine > 0.5) {
			// Never thinner than a pixel: a thinner streak fades instead of
			// breaking up, so far rain is a veil and near rain is fine lines.
			float px = distance(CAMERA_POSITION_WORLD, c) * 2.0
				/ (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y) * 1.5;
			COLOR.a *= min(1.0, wid / px);
			wid = max(wid, px);
		}
		wp = c + side * VERTEX.x * wid + ax * VERTEX.y;
	}
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(wp, 1.0);
	v_uv = UV;
}

void fragment() {
	float a = COLOR.a;
	vec3 rgb = COLOR.rgb;
	if (kind == 0) {
		float across = 1.0 - abs(v_uv.x * 2.0 - 1.0);
		// UV.y runs 0 at the top of the quad (the trailing end, up the
		// velocity's negative) to 1 at the leading end.
		float along = smoothstep(0.0, 0.85, v_uv.y) * (1.0 - smoothstep(0.92, 1.0, v_uv.y));
		a *= across * along;
	} else if (kind == 1) {
		vec2 q = v_uv * 2.0 - 1.0;
		float d = dot(q, q);
		a *= (1.0 - smoothstep(0.15, 1.0, d));
	} else {
		vec2 q = abs(v_uv * 2.0 - 1.0);
		float leaf = q.y * q.y + 5.0 * q.x * q.x;    // a pointed sliver
		a *= 1.0 - (fine > 0.5 ? smoothstep(0.6, 1.0, leaf) : smoothstep(0.75, 1.0, max(q.x, q.y)));
	}
	ALBEDO = rgb * (1.0 + flash * 1.2);
	ALPHA = clamp(a, 0.0, 1.0);
}
