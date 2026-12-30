// A billboard that the engine draws BELOW its ground point but paints whole.
//
// Wood piles carry +0x1c = -32 (0x4a6df0): the sprite command projects the
// pile 32 altitude units into the ground, and the ground shadow is drawn
// 2 px under its point (models.md "Sprite scenery", "The ground shadow").
// The engine's display list is depth-SORTED, not z-tested per pixel, so that
// sink only moves the sprite down the screen; nothing of it is hidden. A
// plain Sprite3D z-tests against the terrain instead, and 32 units is 0.125
// wu of an 11-texel (0.22 wu) sprite: about 60% of every pile vanished into
// flat ground and the rest read as a thin strip of plank tops.
//
// So the vertex is drawn where the sink puts it, and the whole billboard (all
// of it at its anchor's one view depth, as the engine's one bucket is) is
// depth-tested at the PAINTER'S effective depth (render/PainterDepth.gd):
// the insert files it under (depth + 0x7000 + bias) / 16 and a ground triangle
// under 255/256 * (mean depth + 0x7000), so it covers ground of mean depth g
// exactly when g > 256/255 * (d + 112 + bias), d its view depth about the
// sea-level pivot in 1/256 cell. bias = -300 for the class-1 thing sprite
// (0x46f1c9: 188.7 units, 0.737 cell, nearer at the pivot), -192 for the
// ground shadow's opcode 0x0f (0x46f969). The pile's anchor is its SUNK point
// (Main places the node at -sink), which is where the engine's +0x1c offset
// projects it from, so its depth is the engine's too. RESIDUAL (a z-buffer's
// limit): the ground is tested per pixel, not at each triangle's mean depth,
// and the /16 bucket and its tie order are continuous here.
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, fog_disabled, blend_mix,
	depth_draw_opaque;

uniform sampler2D tex : source_color, filter_linear, repeat_disable;
uniform float bias_units = -300.0;
// OURS, 0 for everything the original draws: 1 brings the part below the anchor in
// front of flat ground there, so a burst centred on the ground is not cut across.
uniform float clear_ground = 0.0;

void vertex() {
	// BaseMaterial3D's BILLBOARD_ENABLED, scale kept.
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(
		INV_VIEW_MATRIX[0] * length(MODEL_MATRIX[0].xyz),
		INV_VIEW_MATRIX[1] * length(MODEL_MATRIX[1].xyz),
		INV_VIEW_MATRIX[2] * length(MODEL_MATRIX[2].xyz),
		MODEL_MATRIX[3]);
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
	vec4 v = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	POSITION = PROJECTION_MATRIX * v;
	vec4 a = MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0);
	float eye_d = -a.z;
	float fy = -INV_VIEW_MATRIX[2].y;          // the camera's forward, world y
	float pivot_d = fy < -0.05 ? CAMERA_POSITION_WORLD.y / -fy : eye_d;
	float dd = (eye_d - pivot_d) * 256.0;
	float eff = max(pivot_d + (dd + 112.0 + bias_units) * (256.0 / 255.0) / 256.0, 0.05);
	if (clear_ground > 0.0) {
		float below = max(a.y - v.y, 0.0);
		eff = max(eff - clear_ground * below * INV_VIEW_MATRIX[1].y
				/ max(INV_VIEW_MATRIX[2].y, 0.2), 0.05);
	}
	vec4 pc = PROJECTION_MATRIX * vec4(v.xy, -eff, 1.0);
	POSITION.z = pc.z / pc.w * POSITION.w;
}

void fragment() {
	vec4 c = texture(tex, UV);
	ALBEDO = c.rgb;
	ALPHA = c.a;
}
