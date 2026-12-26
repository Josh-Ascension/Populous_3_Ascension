// THE HURRICANE's PARTICLES (OURS; render/HurricaneFx.gd). A process shader:
// every particle's path is computed on the GPU from its seed, in the storm's
// own frame (local to the HurricaneFx node, which sits on the eye at the
// storm's base height). "Grid plane" g = (x, y) maps to local (x, h, -y), the
// renderer's own axes (grid x -> +X, grid y -> -Z), so a counter-clockwise
// angle in g is counter-clockwise seen from above, as the sim's wind blows.
//
//   mode 0 RAIN   - streaks falling from the cloud deck, swept round the eye
//                   by the wind (slanted along their velocity), denser in the
//                   spiral rain bands, none in the eye;
//   mode 1 DUST   - low brown spray whipped round near the ground, densest at
//                   the eyewall, drawn in toward it by the inflow;
//   mode 2 DEBRIS - dark chips and leaves torn up and flung round the storm at
//                   roof height, tumbling.
//
// The streak/chip draw shader (hurricane_draw.gdshader) reads each particle's
// TRANSFORM: basis Y = the streak vector (direction x length), |basis X| = its
// width, origin = its centre.
shader_type particles;
render_mode disable_force, disable_velocity;

uniform int mode = 0;
uniform float r_eye = 1.25;       // wu (cells) — sim/HurricaneSpell.gd R_EYE
uniform float r_wall = 3.0;       // R_WALL
uniform float r_out = 9.0;        // R_OUT
uniform float r_rain = 8.0;       // RAIN_R
uniform float v_max = 6.0;        // wu/s, the drawn wind at the eyewall
uniform float inflow = 0.436;     // rad, sim INFLOW (25 degrees)
uniform float deck_h = 4.0;       // wu above the node, where the rain starts
uniform float fall = 11.0;        // wu/s
uniform float strength = 1.0;     // the storm's intensity x the node's fade
uniform float band_twist = 2.1;   // the bands' log-spiral tightness (1/tan(inflow))
uniform float arms = 3.0;
uniform float fine = 0.0;         // 1 = the volume look (hurricane_draw.gdshader)
uniform vec4 col : source_color = vec4(0.72, 0.78, 0.86, 0.32);
// Ground heights (wu) round the eye: texel (i, j) is the terrain vertex at
// g = hmap_origin + (i, j) (HurricaneFx.set_ground).
uniform sampler2D hmap : filter_linear, repeat_disable;
uniform vec2 hmap_origin = vec2(-10.0);
uniform float hmap_n = 21.0;

float ground(vec2 g) {
	return texture(hmap, (g - hmap_origin + 0.5) / hmap_n).r;
}

float rnd(uint s) {
	s = (s ^ 61u) ^ (s >> 16u);
	s *= 9u;
	s = s ^ (s >> 4u);
	s *= 0x27d4eb2du;
	s = s ^ (s >> 15u);
	return float(s) / 4294967295.0;
}

// The sim's profile (HurricaneSpell.profile) in wu, 0..1.
float profile(float r) {
	if (r >= r_out) return 0.0;
	if (r <= r_wall) return (r * r) / (r_wall * r_wall);
	float u = (r - r_wall) / (r_out - r_wall);
	return (r_wall / r) * (1.0 - u * u);
}

float bands(float r, float th, float t) {
	float w = profile(r);
	float om = v_max * w / max(r, 0.6);
	float ph = arms * (th - om * t * 0.35 + band_twist * log(max(r, 0.3)));
	return 0.5 + 0.5 * sin(ph);
}

void start() {
	CUSTOM = vec4(rnd(NUMBER * 7u + RANDOM_SEED) * 6.2831853,
			rnd(NUMBER * 13u + RANDOM_SEED + 1u),
			rnd(NUMBER * 31u + RANDOM_SEED + 2u), 0.0);
	if (mode == 0) {
		// Uniform over the rain disc.
		CUSTOM.y = sqrt(CUSTOM.y) * r_rain;
	} else if (mode == 1) {
		// Biased toward the eyewall.
		CUSTOM.y = r_eye + pow(CUSTOM.y, 1.6) * (r_out * 0.85 - r_eye);
	} else {
		CUSTOM.y = r_eye * 1.3 + CUSTOM.y * (r_out * 0.7 - r_eye * 1.3);
	}
}

void process() {
	CUSTOM.w = clamp(CUSTOM.w + DELTA / max(LIFETIME, 1e-3), 0.0, 1.0);
	float life = CUSTOM.w;
	float age = life * LIFETIME;
	float th0 = CUSTOM.x;
	float r0 = CUSTOM.y;
	float s2 = CUSTOM.z;
	vec3 p;
	vec3 vel;
	float width;
	float len;
	vec4 c = col;
	if (mode == 0) {
		float w = profile(r0);
		float vt = v_max * (0.25 + w) * strength;
		float om = vt / max(r0, 0.6);
		float th = th0 + om * age;
		float rr = r0 - vt * sin(inflow) * age * 0.3;
		vec2 g = vec2(cos(th), sin(th)) * rr;
		float y = deck_h * (0.9 + 0.2 * s2) - fall * age;
		p = vec3(g.x, y, -g.y);
		// Tangent CCW in g, turned in by the inflow.
		vec2 tg = vec2(-sin(th + inflow), cos(th + inflow)) * vt;
		vel = vec3(tg.x, -fall, -tg.y);
		len = 0.32 + 0.25 * s2;
		width = 0.04;
		if (fine > 0.5) {
			len = 0.45 + 0.55 * s2;
			width = 0.012 + 0.012 * s2;
		}
		float eye = smoothstep(r_eye * 0.7, r_eye * 1.3, r0);
		float b = mix(0.3, 1.0, bands(r0, th0, TIME));
		float edge = 1.0 - smoothstep(r_rain * 0.75, r_rain, r0);
		c.a *= eye * b * edge * strength
			* smoothstep(0.0, 0.08, life) * (1.0 - smoothstep(0.9, 1.0, life));
	} else if (mode == 1) {
		float w = profile(r0);
		float vt = v_max * 1.2 * (0.15 + w) * strength;
		float om = vt / max(r0, 0.6);
		float th = th0 + om * age;
		float rr = max(r0 - 0.6 * life, r_eye);
		vec2 g = vec2(cos(th), sin(th)) * rr;
		p = vec3(g.x, ground(g) + 0.05 + 0.9 * life * (0.3 + s2) * (0.4 + w), -g.y);
		vec2 tg = vec2(-sin(th + inflow), cos(th + inflow)) * vt;
		vel = vec3(tg.x, 0.3, -tg.y);
		len = 0.7 + 1.2 * w;
		width = 0.35 + 0.35 * s2;
		// Over open water the wind lifts white spray, not dust.
		float sea = fine * (1.0 - smoothstep(0.0, 0.08, ground(g)));
		c.rgb = mix(c.rgb, vec3(0.60, 0.66, 0.72), sea);
		c.a *= 1.0 - 0.6 * sea;
		c.a *= strength * (0.25 + w) * smoothstep(0.0, 0.2, life) * (1.0 - smoothstep(0.6, 1.0, life));
	} else {
		float w = profile(r0);
		float vt = v_max * 1.35 * (0.2 + w) * strength;
		float om = vt / max(r0, 0.6);
		float th = th0 + om * age;
		vec2 g = vec2(cos(th), sin(th)) * (r0 + 0.3 * sin(age * 3.0 + s2 * 9.0));
		float hop = sin(3.14159 * life);
		p = vec3(g.x, ground(g) + 0.15 + (0.8 + 1.6 * s2) * hop * (0.4 + w), -g.y);
		// Tumble: the chip's axis spins.
		float sp = age * (6.0 + 10.0 * s2);
		vel = vec3(cos(sp), sin(sp), cos(sp * 0.7)) ;
		len = 0.07 + 0.06 * s2;
		width = 0.06 + 0.05 * s2;
		c.a *= strength * smoothstep(0.0, 0.1, life) * (1.0 - smoothstep(0.85, 1.0, life));
		// Leaves and splinters: green-brown or dark wood.
		c.rgb = mix(c.rgb, vec3(0.22, 0.30, 0.12), step(0.55, s2));
		if (fine > 0.5) {
			c.rgb *= 0.55;
			len *= 1.5;
		}
	}
	vec3 ax = normalize(vel) * len;
	TRANSFORM = mat4(vec4(width, 0.0, 0.0, 0.0), vec4(ax, 0.0),
		vec4(0.0, 0.0, 1.0, 0.0), vec4(p, 1.0));
	COLOR = c;
}
