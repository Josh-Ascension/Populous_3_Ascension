// THE ASCENSION TORNADO's PARTICLES (OURS; render/TornadoVfx.gd). A process
// shader, so every particle's path is computed on the GPU from its own seed:
//   mode 0 SKIRT  - dust kicked up at the foot, spiralling out and up a little;
//   mode 1 DEBRIS - dark chips climbing a spiral up the funnel at its radius,
//                   flung out from the mouth;
//   mode 2 WAKE   - slow dust left behind where the foot has been (world space).
// Positions are local to the emitter (the funnel's foot) for modes 0 and 1.
// The funnel's radius at height h follows the sim's profile r ~ k / (16 - i).
shader_type particles;
render_mode disable_force, disable_velocity;

uniform int mode = 0;
uniform float spin = 3.0;          // rad/s
uniform float r0 = 0.25;           // radius at the foot, wu
uniform float height = 5.6;        // column height, wu
uniform float r_top = 1.6;         // radius at the top, wu
uniform float size = 0.5;          // quad scale
uniform vec4 col_a : source_color = vec4(0.6, 0.5, 0.38, 0.5);
uniform vec4 col_b : source_color = vec4(0.4, 0.33, 0.25, 0.0);
uniform float strength = 1.0;      // the node's fade

float rnd(uint s) {
	s = (s ^ 61u) ^ (s >> 16u);
	s *= 9u;
	s = s ^ (s >> 4u);
	s *= 0x27d4eb2du;
	s = s ^ (s >> 15u);
	return float(s) / 4294967295.0;
}

float funnel_r(float h) {
	// i = 15 at the foot ... 0 at the top: r = r_top / (i + 1) scaled to r0.
	float i = clamp(15.0 * (1.0 - h / max(height, 0.01)), 0.0, 15.0);
	return max(r_top / (i + 1.0), r0);
}

void start() {
	CUSTOM = vec4(rnd(NUMBER * 7u + RANDOM_SEED) * 6.2831853,
			rnd(NUMBER * 13u + RANDOM_SEED + 1u),
			rnd(NUMBER * 31u + RANDOM_SEED + 2u), 0.0);
	if (mode == 2) {
		// The wake starts where the foot is NOW and stays there.
		vec3 o = EMISSION_TRANSFORM[3].xyz;
		float a = CUSTOM.x;
		float rr = r0 * (1.0 + 2.0 * CUSTOM.y);
		TRANSFORM = mat4(1.0);
		TRANSFORM[3].xyz = o + vec3(cos(a) * rr, 0.1 + 0.2 * CUSTOM.z, sin(a) * rr);
	}
}

void process() {
	CUSTOM.w = clamp(CUSTOM.w + DELTA / max(LIFETIME, 1e-3), 0.0, 1.0);
	float life = CUSTOM.w;
	float a0 = CUSTOM.x;
	float s1 = CUSTOM.y;
	float s2 = CUSTOM.z;
	vec3 p = vec3(0.0);
	float sc = size;
	vec4 c = mix(col_a, col_b, life);
	if (mode == 0) {
		float rr = r0 * (1.2 + 3.0 * life * (0.5 + s1));
		float a = a0 + spin * life * LIFETIME * (1.6 - life);
		p = vec3(cos(a) * rr, 0.05 + 0.7 * life * (0.3 + s2), -sin(a) * rr);   // the way the cloud above turns
		sc = size * (0.6 + 1.4 * life) * (0.7 + 0.6 * s2);
		c.a *= smoothstep(0.0, 0.15, life);
	} else if (mode == 1) {
		float h = height * min(life * 1.25, 1.0) * (0.85 + 0.15 * s2);
		float out_t = max(life * 1.25 - 1.0, 0.0) * 4.0;   // flung from the mouth
		float rr = funnel_r(h) * (1.1 + 1.1 * s1) + 0.1 * s2 + out_t * 2.5;
		float a = a0 + spin * life * LIFETIME * 1.5 / max(rr * 0.6, 0.35);
		p = vec3(cos(a) * rr, h - out_t * out_t * 1.2, -sin(a) * rr);
		sc = size * (0.5 + s2);
		c.a *= smoothstep(0.0, 0.05, life) * (1.0 - smoothstep(0.85, 1.0, life));
	} else {
		p = TRANSFORM[3].xyz;
		// Hangs and drifts up slowly, curling.
		p += vec3(cos(a0 + TIME) * 0.15, 0.25, sin(a0 + TIME) * 0.15) * DELTA;
		sc = size * (0.7 + 1.3 * life);
		c.a *= smoothstep(0.0, 0.2, life);
	}
	c.a *= strength;
	COLOR = c;
	float rot = a0 + life * 3.0;
	TRANSFORM[0] = vec4(cos(rot) * sc, sin(rot) * sc, 0.0, 0.0);
	TRANSFORM[1] = vec4(-sin(rot) * sc, cos(rot) * sc, 0.0, 0.0);
	TRANSFORM[2] = vec4(0.0, 0.0, sc, 0.0);
	TRANSFORM[3].xyz = p;
}
