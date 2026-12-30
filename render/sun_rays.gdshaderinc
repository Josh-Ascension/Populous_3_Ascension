// THE HIGH QUALITY LOOK'S TRACED SUN (OURS; Settings.sun_shadows "traced",
// render/SunRays.gd, docs/ascension/ray_tracing.md). Included by the lit surfaces
// under HQ_RAYS only: with shadow maps, and in every other look, none of it is
// compiled.
//
// rt_mask is the LAST frame's screen: x = 1 where the sun reached that pixel, y =
// its distance along the view (below 0 = a stray, on no surface). A point here is lifted out of this frame's curve of
// the world, dropped into that frame's, and looked up where it stood then.
#ifndef SUN_RAYS_INC
#define SUN_RAYS_INC

global uniform sampler2D rt_mask : filter_nearest, repeat_disable;
global uniform vec4 rt_now;            // on, cos pitch now, cos pitch then
global uniform vec4 rt_vp0;            // then: world to clip, by columns
global uniform vec4 rt_vp1;
global uniform vec4 rt_vp2;
global uniform vec4 rt_vp3;
global uniform vec4 rt_curve;          // k, focus x, focus z, sin pitch
global uniform vec4 rt_axes;           // right x, right z, forward x, forward z
global uniform vec4 rt_curve_was;
global uniform vec4 rt_axes_was;

varying float rt_spec;                 // this surface's SPECULAR, which light() is not told

// How far world point p sinks, as a vector along view-up (GlobeMesh.model_drop_at).
vec3 rt_drop(vec3 p, vec4 c, vec4 a, float cosp) {
	vec2 r = p.xz - c.yz;
	float xv = dot(r, a.xy);
	float zv = cosp * dot(r, a.zw) - c.w * p.y;
	return c.x * (xv * xv + zv * zv) * vec3(c.w * a.z, cosp, c.w * a.w);
}

// 1 = the sun reaches the drawn world point p, 0 = shadow.
float rt_sun(vec3 p) {
	if (rt_now.x < 0.5) return 1.0;
	vec3 q = p + rt_drop(p, rt_curve, rt_axes, rt_now.y);
	q -= rt_drop(q, rt_curve_was, rt_axes_was, rt_now.z);
	vec4 h = rt_vp0 * q.x + rt_vp1 * q.y + rt_vp2 * q.z + rt_vp3;
	vec2 size = vec2(textureSize(rt_mask, 0));
	vec2 at = (h.xy / h.w * vec2(0.5, -0.5) + 0.5) * size - 0.5;
	vec2 whole = floor(at);
	vec2 f = at - whole;
	float room = 0.02 + 0.004 * h.w + 1.5 * fwidth(h.w);
	float sum = 0.0;
	float weight = 0.0;
	for (int i = 0; i < 4; i++) {
		vec2 o = vec2(float(i & 1), float(i >> 1));
		vec2 m = texelFetch(rt_mask, ivec2(clamp(whole + o, vec2(0.0), size - 1.0)), 0).xy;
		vec2 s = mix(1.0 - f, f, o);
		float w = abs(m.y - h.w) < room ? s.x * s.y + 1e-4 : 0.0;
		sum += w * m.x;
		weight += w;
	}
	if (weight > 0.0) return sum / weight;
	// None of the four lies on this surface (the edge of a roof, or just come into
	// view): ask the ring of twelve around them, then settle for the nearest.
	float near_off = 1e9;
	float near_lit = 1.0;
	for (int i = 0; i < 16; i++) {
		vec2 o = vec2(float(i & 3), float(i >> 2)) - 1.0;
		vec2 m = texelFetch(rt_mask, ivec2(clamp(whole + o, vec2(0.0), size - 1.0)), 0).xy;
		float off = abs(abs(m.y) - h.w);
		if (abs(m.y - h.w) < room) {
			sum += m.x;
			weight += 1.0;
		}
		if (off < near_off) {
			near_off = off;
			near_lit = m.x;
		}
	}
	return weight > 0.0 ? sum / weight : near_lit;
}

// Godot's own light on a surface (Burley's diffuse, GGX, and BACKLIGHT through
// leaves), with the traced shadow in the place of the shadow map's.
void light() {
	float NdotL = dot(NORMAL, LIGHT);
	float cl = max(NdotL, 0.0);
	float cv = max(dot(NORMAL, VIEW), 1e-4);
	vec3 half_way = normalize(VIEW + LIGHT);
	float ch = clamp(dot(NORMAL, half_way), 0.0, 1.0);
	float lh = clamp(dot(LIGHT, half_way), 0.0, 1.0);
	float sun = ATTENUATION;
	if (LIGHT_IS_DIRECTIONAL) {
		vec4 v = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, FRAGCOORD.z, 1.0);
		sun *= rt_sun((INV_VIEW_MATRIX * vec4(v.xyz / v.w, 1.0)).xyz);
	}
	float f90 = 2.0 * lh * lh * ROUGHNESS - 0.5;
	float burley = (1.0 + f90 * pow(1.0 - cv, 5.0)) * (1.0 + f90 * pow(1.0 - cl, 5.0)) * cl / PI;
	DIFFUSE_LIGHT += LIGHT_COLOR * sun * (vec3(burley) + BACKLIGHT * (1.0 / PI - burley));
	if (cl > 0.0) {
		float a = ROUGHNESS * ROUGHNESS;
		float k = ch * ch * (a * a - 1.0) + 1.0;
		float d = a * a / (PI * k * k);
		float g = 0.5 / mix(2.0 * cl * cv, cl + cv, a);
		float f0 = 0.16 * rt_spec * rt_spec;
		float fr = f0 + (clamp(50.0 * f0, 0.0, 1.0) - f0) * pow(1.0 - lh, 5.0);
		SPECULAR_LIGHT += LIGHT_COLOR * sun * cl * d * g * fr;
	}
}
#endif
