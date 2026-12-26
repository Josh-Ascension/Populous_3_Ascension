// OURS: hides a model's flat fire panels while PanelFires draws real fires there.
shader_type spatial;
render_mode unshaded, shadows_disabled;

void vertex() {
	POSITION = vec4(0.0, 0.0, -2.0, 1.0);
}

void fragment() {
	discard;
}
