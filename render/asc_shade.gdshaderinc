// THE ASCENSION MODEL SHADE (OURS; docs/ascension/README.md "Model shading",
// render/AscShade.gd). Shared by model.gdshader (the decoded models),
// model_ascension.gdshader (the Meshy buildings) and unit_vat.gdshader (the 3D
// people), so all three sit under one light.
//
// Included only under `#ifdef ASC_SHADE`, which AscShade.apply() injects while
// Settings.model_shade is "ascension": with any other choice (the Faithful
// look's "d3d" among them) not one line of this is compiled.
//
// The two globals are per LEVEL, read off the level's own sky art by
// AscShade.push_sky() - set once at load, never per frame:
//   asc_horizon = (linear rgb of the sky at the horizon, the most a far model
//                  is taken toward it, 0..1)
//   asc_sky     = (the sky's cast as a linear tint of mean luma 1, its
//                  strength 0..1)
#ifndef ASC_SHADE_INC
#define ASC_SHADE_INC

global uniform vec4 asc_horizon;
global uniform vec4 asc_sky;

// The engine's haze knee sits 13 cells IN FRONT of the camera focus (the eye is
// 25.4 cells up the view axis, the knee at 12.4), so its distance darkening is
// already 13 shade rows deep at the focus. That near part is kept - it is the
// brightness the game's models have always had where you look. Past the focus
// the darkening STOPS and the haze takes over.
const float ASC_FOCUS_FADE = 13.0;
// ... starting this many cells beyond the focus, so what stands round the place
// you are looking at keeps its own colours.
const float ASC_HAZE_START = 8.0;   // was 6.0 (2026-11-14: less haze near the focus)
// How fast the haze comes on past its start (per cell): a model 10 cells beyond
// the focus is ~43% of the way to its limit, one at the horizon (~20 beyond)
// ~86%. OURS, by eye on the model_shading sheet.
const float ASC_HAZE_RATE = 0.14;
// The rim: how much brighter a face that looks away from the sun gets where it
// turns edge-on to the camera. OURS, by eye.
const float ASC_RIM_GAIN = 1.4;
const float ASC_RIM_POWER = 2.5;

// The haze's share at `fade` cells past the knee (the lit look, HQ_LIT, hands it
// to FOG instead of mixing it into the colour).
float asc_haze(float fade) {
	return asc_horizon.a
		* (1.0 - exp(-max(fade - ASC_FOCUS_FADE - ASC_HAZE_START, 0.0) * ASC_HAZE_RATE));
}

// base   - the surface colour (linear), before any light
// n      - the unit shade normal (world)
// v      - unit vector from the surface to the camera (world)
// sun    - unit sun direction
// amb, sun_k - the engine's ambient and sun rows (28 / 15 for a building)
// fade   - cells past the haze knee (0 nearer than it)
// dim_k  - 1 keeps the engine's darkening up to the focus (a building), 0 has
//          none (a person: the engine never shades a sprite by distance)
// haze_k - this kind of thing's share of the haze (1 a building, less a person)
// lit_k  - 0 for a fullbright face (no sky cast, no rim), 1 otherwise
vec3 asc_shade(vec3 base, vec3 n, vec3 v, vec3 sun, float amb, float sun_k,
		float fade, float dim_k, float haze_k, float lit_k) {
	float nds = dot(n, sun);
	float ndl = max(0.0, nds);
	// The engine's own sun law (popTB.exe's FADE ramp), with its distance
	// darkening only as far as the focus: beyond it, distance tints (below).
	float row = amb + sun_k * ndl - dim_k * min(fade, ASC_FOCUS_FADE);
	vec3 col = base * exp2(2.2 * (max(row, 1.0) - 32.0) / 16.0);
	// The sky's cast on what the sun does not reach, strongest on faces that
	// look up at it.
	float shadow = (1.0 - ndl) * lit_k;
	col *= mix(vec3(1.0), asc_sky.rgb, asc_sky.a * shadow * (0.5 + 0.5 * n.y));
	// A soft rim of sky light on the side away from the sun, so a model's dark
	// side separates from the ground behind it.
	float edge = 1.0 - abs(dot(n, v));
	float back = clamp(0.5 - 0.5 * nds, 0.0, 1.0);
	col += col * asc_sky.rgb * (ASC_RIM_GAIN * lit_k * back * pow(edge, ASC_RIM_POWER));
	// Aerial perspective: toward the level's horizon colour, never to black.
	float h = asc_horizon.a * haze_k
		* (1.0 - exp(-max(fade - ASC_FOCUS_FADE - ASC_HAZE_START, 0.0) * ASC_HAZE_RATE));
	// Mixed in gamma space, not linear: a linear 25% of a bright horizon over a
	// dark model reads ~50% on screen (level 22's far hut went ghostly).
	vec3 g = mix(pow(max(col, vec3(0.0)), vec3(1.0 / 2.2)),
		pow(max(asc_horizon.rgb, vec3(0.0)), vec3(1.0 / 2.2)), h);
	return pow(g, vec3(2.2));
}
#endif
