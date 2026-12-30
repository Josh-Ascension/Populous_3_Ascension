// OURS (Ascension Volcano; docs/ascension/firestorm.md). What a lava bomb leaves behind it
// as it flies its curve: flame close behind, cooling to smoke that swells, drifts and
// thins. It is a string of soft, stretched puffs along the places the bomb has been, not
// a ribbon: a bomb often flies straight at the eye, and a ribbon seen end-on folds over
// itself. One mesh, one draw a bomb.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, skip_vertex_transform;

uniform int path_n = 0;              // points in `path`, newest first
uniform vec4 path[24];               // where it was, and how many seconds ago
uniform float gone[24];              // ...and how far it had flown by then
uniform float puffs = 46.0;
uniform float after = 0.0;           // seconds since it landed
uniform float seed = 0.0;
uniform float life = 1.3;            // seconds the smoke lasts
uniform vec3 wind = vec3(0.3, 0.05, -0.18);
uniform vec3 c_lit : source_color = vec3(0.50, 0.45, 0.42);
uniform vec3 c_dark : source_color = vec3(0.12, 0.10, 0.10);

varying vec2 v_p;                    // from the puff's middle: across, along (world units)
varying flat vec4 v_puff;            // its half stretch, radius, age, how far the bomb had flown
varying flat float v_share;          // its part of the smoke where neighbours overlap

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
	float k = UV2.x;                 // 0 at the bomb, 1 at the oldest
	float at = k * float(max(path_n - 1, 1));
	int i = clamp(int(at), 0, max(path_n - 2, 0));
	float f = at - float(i);
	float g = 1.0 - f;
	vec4 a = path[max(i - 1, 0)];
	vec4 b = path[i];
	vec4 c = path[min(i + 1, 23)];
	vec4 d = path[min(i + 2, max(path_n - 1, 0))];
	vec4 q = (g * g * g * a + (3.0 * f * f * f - 6.0 * f * f + 4.0) * b
		+ (3.0 * g * g * g - 6.0 * g * g + 4.0) * c + f * f * f * d) / 6.0;
	float t = q.w + after;
	float rad = 0.16 + 0.46 * pow(clamp(t / life, 0.0, 1.0), 0.6);
	vec3 step_w = (c.xyz - b.xyz) * float(max(path_n - 1, 1)) / puffs;
	vec2 run = (VIEW_MATRIX * vec4(step_w, 0.0)).xy;
	float half_run = length(run) * 0.5;
	vec2 al = half_run > 0.0005 ? run / (half_run * 2.0) : vec2(0.0, 1.0);
	vec2 ac = vec2(al.y, -al.x);
	v_p = (UV * 2.0 - 1.0) * vec2(rad, rad + half_run);
	v_puff = vec4(half_run, rad, t, mix(gone[i], gone[min(i + 1, 23)], f));
	v_share = clamp((length(step_w) + 0.01) / (length(step_w) + rad), 0.04, 1.0);
	VERTEX = (VIEW_MATRIX * vec4(q.xyz + wind * t * 0.6, 1.0)).xyz + vec3(ac * v_p.x + al * v_p.y, 0.0);
	POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
	if (path_n < 2 || t >= life) {
		POSITION = vec4(0.0, 0.0, -10.0, 1.0);
	}
}

void fragment() {
	float rad = v_puff.y;
	float t = v_puff.z;
	float tn = clamp(t / life, 0.0, 1.0);
	float r = length(vec2(v_p.x, max(abs(v_p.y) - v_puff.x, 0.0))) / rad;
	float n = fbm(vec2(v_p.x * 2.6 + seed, (v_puff.w - v_p.y) * 2.4 + t * 0.4));
	float rn = r + (n - 0.5) * 0.9;
	float edge = smoothstep(1.0, 0.7, r);
	float smoke = smoothstep(0.95, 0.15, rn) * edge * pow(1.0 - tn, 1.4) * smoothstep(0.03, 0.16, t) * 0.8;
	float hot = exp(-t * 7.0) * smoothstep(0.9, 0.0, rn + t * 1.6) * edge;
	float lit = clamp(0.5 - v_p.x / rad * 0.35 + (n - 0.5) * 1.2, 0.0, 1.0);
	vec3 fire = mix(vec3(0.8, 0.12, 0.01), vec3(1.0, 0.62, 0.18), smoothstep(0.15, 0.7, hot)) * hot * 2.6;
	vec3 col = mix(c_dark, c_lit, lit) + vec3(1.0, 0.3, 0.05) * exp(-t * 5.0) * 0.6;
	float a = max(smoke, min(hot * 0.6, 0.95));
	float part = (1.0 - pow(1.0 - a, v_share)) / max(a, 0.001);
	ALBEDO = (col * smoke + fire) * part;
	ALPHA = a * part;
	if (ALPHA < 0.002) {
		discard;
	}
}
