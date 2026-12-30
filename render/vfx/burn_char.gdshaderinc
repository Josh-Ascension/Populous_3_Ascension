// OURS. How a building burns black, shared by the layer over a burning building
// (fire_wall.gdshader) and the pieces that fall off it (model_ascension.gdshader's
// ASC_COLLAPSE), so a piece keeps the scorching it had on the wall. `p` is the
// point on the STANDING building, in the building's own frame.
float bc_hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float bc_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(bc_hash(i), bc_hash(i + vec2(1, 0)), f.x),
			mix(bc_hash(i + vec2(0, 1)), bc_hash(i + vec2(1, 1)), f.x), f.y);
}
float bc_fbm(vec2 p) {
	float s = bc_noise(p) * 0.5;
	s += bc_noise(p * 2.03 + vec2(17.1, 9.3)) * 0.3;
	s += bc_noise(p * 4.07 + vec2(3.7, 41.9)) * 0.2;
	return s;
}
// x: how much of the surface is covered with soot, uneven even where it is
// deepest; y: the glowing cracks. `amount` 0..1, `h` the height as a fraction.
vec2 burn_char(vec3 p, float h, float amount) {
	if (amount <= 0.0) {
		return vec2(0.0);
	}
	float n = bc_fbm(p.xz * 2.1 + vec2(p.y * 1.6, p.y * 0.7));
	float c = smoothstep(0.0, 0.22, amount * 1.35 - h * 0.6 + (n - 0.5) * 0.7)
			* min(1.0, amount * 3.0);
	float cr = bc_fbm(p.xz * 5.5 + vec2(p.y * 4.0, -p.y * 3.0));
	// Glowing cracks only in patches of the deepest soot, not a web over every wall.
	float where = smoothstep(0.58, 0.72, bc_fbm(p.xz * 1.3 + vec2(-p.y * 1.1, 4.7)));
	float crack = (1.0 - smoothstep(0.0, 0.018, abs(cr - 0.5))) * c * where;
	float deep = bc_fbm(p.xz * 3.4 + vec2(p.y * 2.7, 8.1 - p.y * 1.9));
	return vec2(c * mix(0.45, 0.82, smoothstep(0.3, 0.65, deep)), crack);
}
vec3 burn_ember(vec3 p, float t) {
	return vec3(1.0, 0.30, 0.04) * (0.9 + 0.5 * sin(t * 4.0 + p.y * 9.0));
}
