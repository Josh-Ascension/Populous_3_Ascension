// THE VOLUMETRIC CLOUDS (OURS; Settings.sky_depth = "volume",
// docs/ascension/README.md "Sky volume"). Spliced into sky_backdrop.gdshader by
// SkyBackdrop.volume_code for that key value only, after SKY_DEPTH's helpers
// (cloud_shade / cloud_mid / deep_tone / dome_d), so every other sky compiles
// from exactly the text it had.
//
// The clouds fill a slab from the ceiling plane up to VOL_THICK above it (one
// unit = the ceiling's height over the eye = the 512-texel sheet = 128 cells).
// The view ray is the decoded plane's own, (ray.xy, 1) per unit of height, and
// the density is a function of the map point and the height alone: nearer cloud
// passes in front of farther cloud as the camera moves because it IS nearer.
uniform sampler3D vol_shape : filter_linear_mipmap, repeat_enable;    // render/CloudVolume.gd
uniform sampler3D vol_detail : filter_linear_mipmap, repeat_enable;
uniform float vol_lift = 0.0;                       // CloudLook.lift_for
uniform vec3 vol_sun = vec3(0.577, 0.577, 0.577);    // toward the sun, sheet space, z up

const float VOL_THICK = 0.20;
const float VOL_SIGMA = 65.0;        // extinction per unit at full density
const float VOL_EDGE = 4.0;          // how fast a cloud fills up behind its surface
// The fine billows, read at two sizes and two bearings: one tile alone shows as
// a weave across a wide underside.
const float VOL_FINE = 9.37;         // tiles per shape tile
const float VOL_LUMP = 3.43;
const mat2 VOL_TURN_A = mat2(vec2(0.829, 0.559), vec2(-0.559, 0.829));
const mat2 VOL_TURN_B = mat2(vec2(0.292, -0.956), vec2(0.956, 0.292));
const float VOL_WEAR = 0.27;         // how much the fine billows wear off
const float VOL_CREASE = 0.60;       // how much they shade
const float VOL_SHADE = 0.75;         // how fast the sun is lost inside
const float VOL_RIM = 0.05;
const float VOL_BASE = 0.78;
const float VOL_SHARE = 0.27;
const float VOL_STEPS_MIN = 24.0;
const float VOL_STEPS_MAX = 44.0;

// How far inside the cloud `q` is (negative: outside), before the fine wear.
// q: sheet units, z = height in the slab 0..1. `cut`: the share of the noise
// left out there. Flat bases; tops that only the thickest cloud reaches.
float vol_body(vec3 q, float cut, float lod) {
	float n = textureLod(vol_shape, vec3(q.xy, clamp(q.z, 0.016, 0.984)), lod).r;
	float base = max(1.0 - q.z * 8.0, 0.0);
	return n - cut - 0.34 * q.z * q.z - 0.22 * base * base;
}

// How much cloud a part of the sky carries, 0..1: a slow pattern that does not tile.
float vol_weather(vec2 q) {
	return cnoise(q * 2.3 + 31.7) * 0.65 + cnoise(q * 5.1 + 3.1) * 0.35;
}

// Integral of clamp(x, 0, 1).
float vol_area(float x) {
	x = max(x, 0.0);
	return x < 1.0 ? 0.5 * x * x : x - 0.5;
}

vec3 clouds_volume(vec3 col, float a, float b, vec3 hz) {
	float d = dome_d(a, b);
	float p = PLANE_Z / max(PLANE_Z - d, 26.0);
	float gone = 1.0 - smoothstep(2.8, 6.0, p);
	if (gone <= 0.0) {
		return col;
	}
	float lat = a * p * 0.5;
	float fwd = p * 256.0;
	vec2 ray = vec2(lat * sky_cos + fwd * sky_sin, fwd * sky_cos - lat * sky_sin) / SHEET;
	vec2 org = scroll / SHEET;
	float far = smoothstep(1.2, 5.0, p);
	// sheet units per pixel, the plane's fastest direction
	float fw = 256.0 / SHEET * p * p / PLANE_Z * REF_H / max(horizon_frac * view_px.y, 1.0);
	// the high thin layer behind, as SKY_DEPTH draws it
	float veil = smoothstep(0.44, 0.84,
		dfbm3((org * 0.5 + ray) * vec2(6.0, 13.0) + vec2(9.0, 2.0), fw * 12.6)) * 0.42;
	col = mix(col, mix(cloud_lit, hz, far * 0.7), veil * gone);

	float lod = max(log2(fw * 128.0), 0.0);
	float fine_on = 1.0 - smoothstep(0.008, 0.030, fw);
	float fine_lod = max(log2(fw * 64.0 * VOL_FINE), 0.0);
	float share = mix(VOL_SHARE, VOL_SHARE + 0.16, clamp(cloud_cover * 2.5, 0.0, 1.0));
	float w0 = 1.0 - share + 0.55 * (0.5 - vol_weather(org + ray));
	float w1 = 1.0 - share + 0.55 * (0.5 - vol_weather(org + ray * (1.0 + VOL_THICK)));

	// not rounded: the last step is a short one, so there is no line on screen
	// where the count changes
	float steps = mix(VOL_STEPS_MIN, VOL_STEPS_MAX, smoothstep(1.0, 3.5, p));
	float dh = 1.0 / steps;
	float path = VOL_SIGMA * VOL_THICK * sqrt(dot(ray, ray) + 1.0);
	vec3 sun = vec3(vol_sun.xy, vol_sun.z / VOL_THICK);
	float trans = 1.0;
	float acc = 0.0;
	float v0 = -1.0;
	float f0 = 0.5;
	float h0 = 0.0;
	for (float i = 0.0; i < steps + 1.0; i += 1.0) {
		float h = min(i * dh, 1.0);
		vec3 q = vec3(org + ray * (1.0 + VOL_THICK * h), h);
		float cut = mix(w0, w1, h);
		float v1 = vol_body(q, cut, lod);
		float f1 = 0.5;
		if (v1 > 0.0 && fine_on > 0.0) {
			f1 = textureLod(vol_detail, vec3(VOL_TURN_A * q.xy, q.z * VOL_THICK) * VOL_FINE, fine_lod).r * 0.5
				+ textureLod(vol_detail, vec3(VOL_TURN_B * q.xy, q.z * VOL_THICK + 0.1) * VOL_LUMP,
					max(fine_lod - 1.45, 0.0)).r * 0.5;
			f1 = mix(0.5, f1, fine_on);
			v1 -= VOL_WEAR * min(v1 * 12.0, 1.0) * (1.0 - f1);
		}
		v1 *= VOL_EDGE;
		// The density runs straight from the last sample to this one, and its
		// integral between them is exact: the surface is where the line crosses
		// zero, not at a step, so there are no slices and no need for jitter.
		if (i > 0.0 && max(v0, v1) > 0.0) {
			float dv = v1 - v0;
			float dens = abs(dv) > 1e-3 ? (vol_area(v1) - vol_area(v0)) / dv : clamp(v1, 0.0, 1.0);
			// light at the middle of the part that is inside
			float in0 = v0 < 0.0 ? -v0 / dv : 0.0;
			float in1 = v1 < 0.0 ? v0 / -dv : 1.0;
			float back = (1.0 - 0.5 * (in0 + in1)) * (h - h0);
			vec3 m = q - vec3(ray * VOL_THICK, 1.0) * back;
			// the way to the sun, two samples
			float s1 = max(vol_body(m + sun * 0.022, cut, lod), 0.0);
			float s2 = max(vol_body(m + sun * 0.070, cut, lod + 1.0), 0.0);
			float level = exp(-VOL_SHADE * (4.0 * s1 + 8.0 * s2)) * 0.78 + 0.10 + 0.30 * m.z
				+ (mix(f0, f1, 0.5) - 0.5) * VOL_CREASE;
			// no sky lights a base, so its thin edge is not a bright outline
			level *= mix(VOL_BASE, 1.0, smoothstep(0.0, 0.40, m.z));
			float t = exp(-dens * path * (h - h0));
			acc += trans * (1.0 - t) * level;
			trans *= t;
			if (trans < 0.02) {
				break;
			}
		}
		v0 = v1;
		f0 = f1;
		h0 = h;
	}
	float cover = 1.0 - trans;
	if (cover < 0.003) {
		return col;
	}
	// thin edges let the sun through, most when the camera looks toward it
	float rim = trans * cover * 4.0 * VOL_RIM * (1.0 + 2.0 * max(cloud_back, 0.0));
	vec3 cc = deep_tone(mix(clamp(acc / cover + rim, 0.0, 1.0), 1.0, vol_lift));
	return mix(col, mix(cc, hz, far * 0.80), smoothstep(0.0, 0.98, cover) * gone);
}
