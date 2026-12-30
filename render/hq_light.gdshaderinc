// THE HIGH QUALITY LOOK'S LIGHT (OURS; Settings.quality "high",
// docs/ascension/high_quality_plan.md). Shared by the ground, the models, the
// people and the ground clutter, so all of them stand under ONE light: Godot's
// sun (Main._apply_quality) plus the two-colour sky light below. Included only
// under HQ_LIT / TERRAIN_HQ, so Faithful and Ascension compile none of it.
//
// The levels are set so flat, unshadowed ground comes out a little brighter
// than the other looks draw it (sun energy * sun height + sky = about 1.3) and
// shaded ground well under it, so the level's own colours stay.
#ifndef HQ_LIGHT_INC
#define HQ_LIGHT_INC

#include "res://render/asc_shade.gdshaderinc"

// Light from the sky on faces that look up, and light thrown back by the ground
// on faces that look down (linear). Cool above, warm below, then both taken this
// far toward the level's own sky (asc_sky, a tint of luma 1): a pink sky lights
// pink. The sun's colour does the same (AscShade.sun_colour). OURS, by eye.
const vec3 HQ_SKY = vec3(0.33, 0.40, 0.53);
const vec3 HQ_BOUNCE = vec3(0.30, 0.25, 0.17);
const float HQ_SKY_LEVEL = 0.65;
const float HQ_BOUNCE_LEVEL = 0.35;
// The ground's share of that: its bigf0 colours were painted under this very sky,
// so at full strength level 5's land goes pink twice over.
const float HQ_GROUND_TINT = 0.3;

// `tint` = how much of the level's sky colour this surface takes (1 = a model).
vec3 hq_ambient(vec3 n_world, float tint) {
	vec3 sky = mix(HQ_SKY, asc_sky.rgb * dot(HQ_SKY, vec3(0.2126, 0.7152, 0.0722)), HQ_SKY_LEVEL * tint);
	vec3 bounce = mix(HQ_BOUNCE, asc_sky.rgb * dot(HQ_BOUNCE, vec3(0.2126, 0.7152, 0.0722)),
		HQ_BOUNCE_LEVEL * tint);
	return mix(bounce, sky, smoothstep(-0.7, 0.9, n_world.y));
}

// The ground's bigf0 light column (128 = flat). Down the lit columns the art does
// not only brighten, it changes hue: level 5's cliffs turn gold. The sun itself
// brightens here, so a slope toward it moves only this far along them.
const vec3 HQ_SUN = vec3(0.6815, 0.6358, -0.3624);     // AscShade.SUN_HIGH
const float HQ_GILD = 45.0;
float hq_column(vec3 n_world) {
	float lean = max(dot(n_world, HQ_SUN) - HQ_SUN.y, 0.0);
	return 128.0 - HQ_GILD * (1.0 - exp(-120.0 * lean / HQ_GILD));
}

// FOG is mixed in linear light, where the haze the other looks mix in gamma space
// reads about twice as strong.
const float HQ_HAZE = 0.45;
// A shader that writes FOG switches the scene's own fog off for that surface, and
// the Hurricane's murk IS the scene's fog. So it comes in here as well, laid over
// the level's haze: (linear colour, density per wu; density 0 = no storm).
// HurricaneFx._push_murk, through AscShade.push_murk.
global uniform vec4 asc_murk;
// `haze` = the level's haze here (0..1), `dist` = distance from the eye.
vec4 hq_fog(float haze, float dist) {
	float murk = 1.0 - exp(-dist * asc_murk.a);
	float a = 1.0 - (1.0 - haze) * (1.0 - murk);
	return vec4(mix(asc_horizon.rgb, asc_murk.rgb, murk / max(a, 1e-4)), a);
}
// The ground normal's lean, times this (1 = as the land lies). OURS, by eye.
const float HQ_RELIEF = 1.6;
#endif
