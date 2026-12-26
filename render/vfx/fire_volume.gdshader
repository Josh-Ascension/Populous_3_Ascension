// OURS (Ascension's fire, "volume"; docs/ascension/fire.md). A box holding the simulated fire as 3D
// data; each pixel walks a ray through it, so the fire has a front, a back and
// an inside from every angle. The box's back faces are drawn with no depth test
// and the walk is cut where the scene's own depth says a wall or the ground is.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, depth_test_disabled, cull_front,
	fog_disabled, shadows_disabled, skip_vertex_transform;
#include "res://render/vfx/fire_sim.gdshaderinc"

uniform sampler3D vol : filter_linear, repeat_disable;
uniform int steps = 40;
uniform float density = 15.0;
uniform float upright = 0.6;         // 1 = rises straight up the SCREEN, 0 = straight up the world
uniform float soft = 0.22;           // thins out this close (wu) to a wall or the ground
const float VX = 48.0;

varying vec3 v_local;                // the box: x,z -0.5..0.5, y 0..1
varying flat vec3 v_cam;
varying flat vec4 v_c;
varying flat float v_s;

void vertex() {
	v_c = INSTANCE_CUSTOM;
	v_s = body_strength(v_c);
	mat4 m = MODEL_MATRIX;
	m[3].y -= curve_drop(m[3].xyz);
	float k = mix(0.45, 1.0, clamp(v_s, 0.0, 1.0));
	m[0] *= k;
	m[1] *= k;
	m[2] *= k;
	// Seen from above, a vertical thing away from the middle of the screen fans
	// outwards, and a flame that does so reads as leaning. Shear it back.
	vec3 foot = (VIEW_MATRIX * m[3]).xyz;
	vec3 upv = mat3(VIEW_MATRIX) * m[1].xyz;
	m[1].xyz += INV_VIEW_MATRIX[0].xyz * (foot.x / foot.z * upv.z - upv.x) * upright;
	v_local = VERTEX + vec3(0.0, 0.5, 0.0);
	v_cam = (inverse(m) * vec4(INV_VIEW_MATRIX[3].xyz, 1.0)).xyz;
	vec4 vp = VIEW_MATRIX * m * vec4(v_local, 1.0);
	VERTEX = vp.xyz;
	POSITION = PROJECTION_MATRIX * vp;
}

float voxel(vec3 p, vec2 cell) {
	vec2 q = clamp(p.xz + 0.5, 0.75 / VX, 1.0 - 0.75 / VX);
	float s = textureLod(vol, vec3((cell + q) / grid, p.y), 0.0).r;
	return s * s;
}

void fragment() {
	if (v_s < 0.01) {
		discard;
	}
	vec3 rd = v_local - v_cam;                       // s = 1 at this back face
	vec3 inv = 1.0 / (rd + vec3(1e-6));
	vec3 a0 = (vec3(-0.5, 0.0, -0.5) - v_cam) * inv;
	vec3 a1 = (vec3(0.5, 1.0, 0.5) - v_cam) * inv;
	vec3 mn = min(a0, a1);
	float s0 = max(max(mn.x, max(mn.y, mn.z)), 0.0);
	float dz = textureLod(depth_tex, SCREEN_UV, 0.0).x;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, dz, 1.0);
	float wall = (sv.z / sv.w) / VERTEX.z;           // the first solid thing
	float s1 = min(1.0, wall);
	if (s1 <= s0) {
		discard;
	}
	float f = time_s * fps + v_c.x * 5.0;
	float ff = fract(f);
	vec2 ca = cell_of(floor(f));
	vec2 cb = cell_of(floor(f) + 1.0);
	float seg = length(rd) * (s1 - s0);
	float n = clamp(ceil(seg * float(steps)), 5.0, float(steps));
	float dt = (s1 - s0) / n;
	float step_len = seg / n;
	float jit = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	float T = 1.0;
	vec3 C = vec3(0.0);
	for (float i = 0.0; i < n; i += 1.0) {
		vec3 p = v_cam + rd * (s0 + dt * (i + 0.25 + 0.5 * jit));
		// The two stored frames, each slid along the rise so they line up.
		float ya = p.y - rise * ff * p.y;
		float yb = p.y + rise * (1.0 - ff) * p.y;
		float d = mix(voxel(vec3(p.x, ya, p.z), ca), voxel(vec3(p.x, min(yb, 0.999), p.z), cb), ff);
		// A rounded, ragged foot instead of the box's flat floor.
		d *= smoothstep(0.0, 0.07, p.y - dot(p.xz, p.xz) * 0.35);
		// Thinning out towards a wall or a roof tip, so none cuts a hard edge.
		d *= smoothstep(0.0, soft, (wall - s0 - dt * (i + 0.5)) * length(rd));
		if (d > 0.012) {
			float al = 1.0 - exp(-d * density * step_len);
			C += T * al * fire_ramp(min(d * heat, 1.0));
			T *= 1.0 - al;
			if (T < 0.03) {
				break;
			}
		}
	}
	float a = 1.0 - T;
	if (a < 0.004) {
		discard;
	}
	float show = clamp(v_s * 2.0, 0.0, 1.0);
	ALBEDO = C * show;
	ALPHA = a * 0.75 * show;
}
