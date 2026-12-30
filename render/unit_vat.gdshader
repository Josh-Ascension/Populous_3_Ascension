shader_type spatial;
// ASCENSION 3D PEOPLE (OURS) - one MultiMesh per unit type, animated by a
// VERTEX ANIMATION TEXTURE (render/UnitModels.gd, tools/blender/bake_unit_vat.py,
// docs/ascension/units.md). No skeleton at run time: every vertex reads its
// baked position for the instance's two clip rows and blends them.
//
// Per instance (INSTANCE_CUSTOM): x = clip row A, y = clip row B, z = blend
// A -> B, w = tribe (0 blue .. 3 green). The heading, scale and the person's
// dropped anchor are the instance transform.
//
// The light law and the per-vertex CURVATURE drop are model_ascension.gdshader's
// (and so model.gdshader's), so a 3D brave is lit from the huts' sun and bends
// with the same ground; the light's LEVEL is a person's (see sun_dir below).
#ifdef UNIT_HULL
// OURS (Settings.unit_outline "on", render/UnitModels.gd set_outline): the
// HIGH-VISIBILITY OUTLINE. An inverted hull - this same vertex animation, back
// faces only, each vertex pushed outward along its normal by a constant number
// of SCREEN pixels - in the owner's solid colour. Two passes hang off the body
// material: a wide colour hull and a 1 px dark one over it (UNIT_HULL_DARK), so
// the colour reads against any ground. It writes no depth and is hidden behind
// the body, so the person's own pixels are never touched.
render_mode unshaded, cull_front, blend_mix, depth_draw_never, world_vertex_coords;
// Width and opacity come from UnitSprite.OUTLINE_STYLE (the one place to tune).
uniform float hull_px = 3.0;           // at 1080 px of window height, dark edge included
uniform float hull_alpha = 1.0;
const float HULL_DEEP = 0.06;
uniform vec3 hull_col[4];              // LINEAR, per tribe
#elif defined(UNIT_GHOST)
// OURS (render/UnitModels.gd ghost_mm): the LOCAL player's Ghost Army people,
// drawn as a second MultiMesh with this define. Translucent, writing depth so a
// ghost shows its own near surface only (as the original's flat translucent
// sprite does) instead of its back faces and limbs through its chest.
render_mode unshaded, cull_back, blend_mix, depth_draw_always, world_vertex_coords;
#elif defined(HQ_LIT)
// OURS (Settings.quality "high"): the body alone is lit; the hull and the ghosts
// above keep their own flat colours.
#define UNIT_LIT
render_mode cull_back, depth_draw_opaque, world_vertex_coords;
#include "res://render/hq_light.gdshaderinc"
const float HQ_UNIT_GAIN = 1.75;
const float HQ_UNIT_POP = 0.35;
#ifdef HQ_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#else
render_mode unshaded, cull_back, depth_draw_opaque, world_vertex_coords;
#endif

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
// RGBA half floats: model-frame positions (1.0 = rest height, feet at y 0).
uniform highp sampler2D vat_pos : filter_nearest, repeat_disable;
// RGBA8: normals as n * 0.5 + 0.5.
uniform sampler2D vat_nrm : filter_nearest, repeat_disable;

// TRIBE COLOUR BY MASK: the albedo's alpha is the blue cloth's mask (the hut's
// blueness rule, computed at bake time); red/yellow/green replace it with that
// tribe's two emblem colours (LINEAR), picked by the texel's sRGB luma so the
// folds' shading survives. Blue keeps the painted cloth.
uniform vec3 tribe_dark[4];
uniform vec3 tribe_bright[4];
uniform float panel_luma_lo = 0.12;
uniform float panel_luma_hi = 0.29;

// The engine's model light law (shade = ambient + sun * max(0, N.L), row 32 =
// the art's own colour), but a PERSON's numbers, not a building's: the
// original never lights or hazes a sprite (docs/rendering.md "Sprites are
// never lit"), so a 3D person is centred on row 32 - his sunlit side a little
// over the sprite's brightness, his shadow side a little under - and takes no
// distance haze. With the hut's 28 / 15 + haze he read as a dark figure beside
// the sprites he replaces. ESTIMATED (ours, by eye against the sprites).
uniform vec3 sun_dir = vec3(0.5774, 0.5774, 0.5774);
uniform float ambient = 30.0;
uniform float sun_scale = 7.0;
uniform float fade_knee = 12.4;
uniform bool fade_enabled = false;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

varying vec3 v_nw;
varying float v_fade;
#ifdef VFX_LIGHTS
#include "res://render/vfx_lights.gdshaderinc"
varying vec3 v_vfx;   // OURS: the spell light field at this vertex
#endif
varying flat int v_tribe;
// OURS: the Blizzard's chill, 0..1 (UnitModels packs it into INSTANCE_CUSTOM.w
// above the tribe, as a fraction under 0.5 so the tribe still rounds out).
varying flat float v_chill;
#ifdef UNIT_GHOST
// Settings.ghost_army_vfx, as UnitModels.GHOST_STYLE: 0 "original" = the engine's
// flat 85/255 blend of the caster's own ghosts (Main.PERSON_FLAG4_ALPHA, 0x50d84f
// +0x36 |= 0x40 -> blit flag 8), nothing added; 1 "glow" a cold pale body with a
// fresnel rim; 2 "wisps" + a slow dissolve shimmer; 3 "spectral" + a breathing
// flicker and the strongest rim. OURS, by eye, past style 0.
uniform int ghost_style = 0;
uniform float ghost_alpha = 0.3333;
uniform vec3 ghost_core = vec3(0.64, 0.85, 1.0);   // linear, pale cold blue
uniform vec3 ghost_edge = vec3(0.07, 0.24, 1.0);   // linear, the rim
uniform float time_s = 0.0;
varying vec3 v_g_wp;
varying flat float v_g_seed;
#endif
#ifdef ASC_SHADE
// OURS (Settings.model_shade "ascension", render/asc_shade.gdshaderinc): the
// buildings' sky cast, rim and aerial perspective on a person too - but he
// takes only ASC_UNIT_HAZE of their haze and is lifted ASC_UNIT_LIFT shade rows
// (x1.1 in sRGB), so a far brave stays readable. OURS, by eye.
#include "res://render/asc_shade.gdshaderinc"
const float ASC_UNIT_HAZE = 0.15;
const float ASC_UNIT_LIFT = 1.5;
// OURS (Settings.unit_pop): skin and ground share a hue, so people are told
// apart by brightness instead: UNIT_POP_LIFT shade rows more and a bright rim.
uniform float unit_pop = 0.0;
const float UNIT_POP_LIFT = 2.5;
const float UNIT_POP_RIM = 1.1;
#endif
#if defined(ASC_SHADE) || defined(UNIT_RIM)
varying vec3 v_asc_wp;
#endif
#ifdef UNIT_RIM
// OURS (Settings.unit_rim "tribe"): a rim in the owner's colour all round a
// person's silhouette, so he reads against ground of his own brightness.
const float UNIT_RIM_POWER = 2.4;
const float UNIT_RIM_MIX = 0.75;
#endif

// The engine's drop at a world point (model_ascension.gdshader's, verbatim).
float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	int col = int(UV2.x + 0.5);
	int ra = int(INSTANCE_CUSTOM.x + 0.5);
	int rb = int(INSTANCE_CUSTOM.y + 0.5);
	float t = INSTANCE_CUSTOM.z;
	vec3 p = mix(texelFetch(vat_pos, ivec2(col, ra), 0).xyz,
		texelFetch(vat_pos, ivec2(col, rb), 0).xyz, t);
	vec3 n = mix(texelFetch(vat_nrm, ivec2(col, ra), 0).xyz,
		texelFetch(vat_nrm, ivec2(col, rb), 0).xyz, t) * 2.0 - 1.0;
	// world_vertex_coords: VERTEX is world space; MODEL_MATRIX already holds
	// the MultiMesh instance's transform.
	VERTEX = (MODEL_MATRIX * vec4(p, 1.0)).xyz;
	NORMAL = normalize(mat3(MODEL_MATRIX) * n);
	v_nw = NORMAL;
	v_tribe = int(INSTANCE_CUSTOM.w + 0.5);
	v_chill = clamp((INSTANCE_CUSTOM.w - float(v_tribe)) / 0.45, 0.0, 1.0);
	v_fade = 0.0;
#ifdef ASC_SHADE
	v_fade = max(0.0, -(VIEW_MATRIX * vec4(VERTEX, 1.0)).z - fade_knee);
#else
	if (fade_enabled) {
		float depth = -(VIEW_MATRIX * vec4(VERTEX, 1.0)).z;
		v_fade = max(0.0, depth - fade_knee);
	}
#endif
#ifdef VFX_LIGHTS
	v_vfx = vfx_model(VERTEX, NORMAL);
#endif
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz)) * up_view;
	}
#if defined(ASC_SHADE) || defined(UNIT_RIM)
	v_asc_wp = VERTEX;
#endif
#ifdef UNIT_HULL
	{
		// pushed HULL_DEEP world units away from the lens: a thin shell (an arm, a
		// fold of cloth) has its back faces almost at the front faces' depth, and
		// without this the hull would pass the depth test and paint over the body
		vec3 hv = VERTEX + normalize(VERTEX - CAMERA_POSITION_WORLD) * HULL_DEEP;
		vec4 hc = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(hv, 1.0));
		vec2 hn = (PROJECTION_MATRIX * (VIEW_MATRIX * vec4(NORMAL, 0.0))).xy;
		float hl = length(hn);
		float hpx = hull_px * VIEWPORT_SIZE.y / 1080.0;
		if (hl > 0.00001) {
			hc.xy += hn / hl * hpx * 2.0 / VIEWPORT_SIZE * hc.w;
		}
		POSITION = hc;
	}
#endif
#ifdef UNIT_GHOST
	v_g_wp = VERTEX;
	v_g_seed = fract(dot(MODEL_MATRIX[3].xz, vec2(0.1031, 0.1173)) * 43.17);
#endif
}

#ifdef UNIT_GHOST
float g_hash(vec3 p) {
	p = fract(p * 0.3183099 + 0.1);
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}
float g_noise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(g_hash(i), g_hash(i + vec3(1, 0, 0)), f.x),
			mix(g_hash(i + vec3(0, 1, 0)), g_hash(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(g_hash(i + vec3(0, 0, 1)), g_hash(i + vec3(1, 0, 1)), f.x),
			mix(g_hash(i + vec3(0, 1, 1)), g_hash(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}
#endif

void fragment() {
#ifdef UNIT_HULL
#ifdef UNIT_HULL_DARK
	ALBEDO = vec3(0.004, 0.004, 0.006);
#else
	ALBEDO = hull_col[clamp(v_tribe, 0, 3)];
#endif
	ALPHA = hull_alpha;
#else
	vec4 a = texture(albedo_tex, UV);
	vec3 tex = a.rgb;
	if (v_tribe > 0 && v_tribe < 4) {
		vec3 srgb = pow(max(tex, vec3(0.0)), vec3(1.0 / 2.2));
		float pt = clamp((dot(srgb, vec3(0.299, 0.587, 0.114)) - panel_luma_lo)
			/ (panel_luma_hi - panel_luma_lo), 0.0, 1.0);
		tex = mix(tex, mix(tribe_dark[v_tribe], tribe_bright[v_tribe], pt), a.a);
	}
	vec3 nn = normalize(v_nw);
#if defined(ASC_SHADE) || defined(UNIT_RIM)
	vec3 vv = normalize(CAMERA_POSITION_WORLD - v_asc_wp);
#endif
#ifdef UNIT_LIT
	ALBEDO = tex * (HQ_UNIT_GAIN + HQ_UNIT_POP * unit_pop);
	NORMAL = normalize((VIEW_MATRIX * vec4(nn, 0.0)).xyz);
	ROUGHNESS = 0.75;
	SPECULAR = 0.3;
#ifdef HQ_RAYS
	rt_spec = SPECULAR;
#endif
	IRRADIANCE = vec4(hq_ambient(nn, 1.0), 1.0);
	FOG = hq_fog(asc_haze(v_fade) * ASC_UNIT_HAZE * HQ_HAZE, length(VERTEX));
#elif defined(ASC_SHADE)
	ALBEDO = asc_shade(tex, nn, vv, normalize(sun_dir), ambient + ASC_UNIT_LIFT
		+ UNIT_POP_LIFT * unit_pop, sun_scale, v_fade, 0.0, ASC_UNIT_HAZE, 1.0);
	// The rim: strongest on edges that look up, like light off the sky. It
	// scales the colour, so black hair stays black.
	ALBEDO *= 1.0 + UNIT_POP_RIM * (unit_pop * pow(1.0 - max(dot(nn, vv), 0.0), 2.2)
		* (0.35 + 0.65 * clamp(nn.y, 0.0, 1.0)));
#else
	float shade = ambient + sun_scale * max(0.0, dot(nn, normalize(sun_dir)));
	shade = max(1.0, shade - v_fade);
	ALBEDO = tex * exp2(2.2 * (shade - 32.0) / 16.0);
#endif
#ifdef UNIT_RIM
	if (v_tribe >= 0 && v_tribe < 4) {
		vec3 rc = tribe_bright[v_tribe];
		rc /= max(max(rc.r, max(rc.g, rc.b)), 0.001);
		float rim = pow(1.0 - max(dot(nn, vv), 0.0), UNIT_RIM_POWER);
		ALBEDO = mix(ALBEDO, rc, UNIT_RIM_MIX * rim);
	}
#endif
#ifdef VFX_LIGHTS
#ifdef UNIT_LIT
	EMISSION += vfx_apply(ALBEDO, v_vfx) - ALBEDO;
#else
	ALBEDO = vfx_apply(ALBEDO, v_vfx);
#endif
#endif
	// OURS: the Blizzard's chill - toward an icy blue (red and green pulled
	// down, blue kept), with a little frost-white lift on top-facing surfaces.
	if (v_chill > 0.0) {
		float lum = dot(ALBEDO, vec3(0.2126, 0.7152, 0.0722));
		vec3 icy = vec3(lum * 0.55, lum * 0.80, lum * 1.25 + 0.02);
		ALBEDO = mix(ALBEDO, icy, 0.75 * v_chill)
			+ vec3(0.05, 0.07, 0.10) * v_chill * smoothstep(0.3, 0.9, nn.y);
	}
#ifdef UNIT_GHOST
	ALPHA = ghost_alpha;
	if (ghost_style > 0) {
		vec3 gv = normalize(CAMERA_POSITION_WORLD - v_g_wp);
		float fres = pow(1.0 - clamp(abs(dot(nn, gv)), 0.0, 1.0), 2.0);
		float lum = dot(ALBEDO, vec3(0.2126, 0.7152, 0.0722));
		// the body drained to a cold pale echo of itself (its folds' shading kept)
		vec3 body = ghost_core * (0.35 + 1.1 * sqrt(max(lum, 0.0)));
		float rim_k = ghost_style == 3 ? 1.0 : (ghost_style == 2 ? 0.8 : 0.65);
		ALBEDO = mix(mix(ALBEDO, body, 0.8), ghost_edge * 1.6, fres * rim_k);
		float a = 0.30 + 0.55 * fres * rim_k;
		if (ghost_style >= 2) {
			// a slow shimmer drifting up through him, per ghost out of step
			float nz = g_noise(v_g_wp * 9.0 + vec3(0.0, -time_s * 1.3, v_g_seed * 31.0));
			a *= mix(0.55, 1.15, nz);
		}
		if (ghost_style == 3) {
			a *= 0.85 + 0.15 * sin(time_s * 2.6 + v_g_seed * 6.2832);
			ALBEDO *= 1.0 + 0.25 * sin(time_s * 1.7 + v_g_seed * 6.2832);
		}
		ALPHA = clamp(a, 0.0, 0.9);
	}
#endif
#endif
}
