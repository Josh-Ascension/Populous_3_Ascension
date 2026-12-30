// OURS (Ascension Firestorm; docs/ascension/firestorm.md). The falling rock: a dark
// ragged stone split by glowing cracks, inside a sheath of flame blown back along its
// path, with a soft halo. One camera-facing quad.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, skip_vertex_transform;

uniform float time_s = 0.0;
uniform float seed = 0.0;
uniform vec3 back = vec3(0.0, 1.0, 0.0);     // world direction the flames blow
varying vec2 v_q;
varying flat vec2 v_back;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	return vnoise(p) * 0.55 + vnoise(p * 2.1 + 7.3) * 0.3 + vnoise(p * 4.3 + 2.9) * 0.15;
}

void vertex() {
	vec3 c = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	v_q = VERTEX.xy * 2.0;
	v_back = (VIEW_MATRIX * vec4(back, 0.0)).xy;     // short when it falls toward the eye
	VERTEX = c + vec3(VERTEX.xy * length(MODEL_MATRIX[1].xyz), 0.0);
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
}

void fragment() {
	float bl = length(v_back);
	vec2 b = bl > 0.05 ? v_back / bl : vec2(0.0, 1.0);
	float al = dot(v_q, b);                          // along the flames
	float ac = dot(v_q, vec2(b.y, -b.x));
	float r = length(v_q);
	float halo = exp(-r * r * 7.0) * 0.30 * smoothstep(1.0, 0.6, r);
	// The sheath: a teardrop, licked by noise running back along it.
	float stretch = mix(1.0, al > 0.0 ? 0.42 : 1.25, bl);
	float d = length(vec2(ac, al * stretch));
	float n = fbm(vec2(ac * 6.0, al * 3.0 - time_s * 9.0));
	float flame = smoothstep(0.42, 0.10, d + (n - 0.45) * 0.34);
	// The rock.
	float edge = 0.17 + 0.035 * vnoise(vec2(atan(v_q.y, v_q.x) * 2.2, seed));
	float rock = smoothstep(edge, edge - 0.03, r);
	vec2 rp = v_q * 9.0 + vec2(seed, time_s * 1.3);
	float crack = smoothstep(0.07, 0.0, abs(vnoise(rp) * 0.75 + vnoise(rp * 2.3) * 0.25 - 0.5));
	vec3 stone = mix(vec3(0.10, 0.05, 0.035), vec3(1.7, 0.62, 0.10), crack);
	stone += vec3(1.1, 0.42, 0.08) * smoothstep(0.35, 1.0, r / edge);     // hot at the rim
	vec3 fire = mix(vec3(0.75, 0.10, 0.01), vec3(1.0, 0.5, 0.1), smoothstep(0.1, 0.55, flame));
	fire = mix(fire, vec3(1.35, 1.1, 0.62), smoothstep(0.6, 1.0, flame));
	vec3 c = fire * flame * 1.7 + vec3(1.0, 0.42, 0.1) * halo;
	ALBEDO = mix(c, stone, rock);
	ALPHA = max(rock, flame * 0.75);
	if (max(ALPHA, halo) < 0.004) {
		discard;
	}
}
