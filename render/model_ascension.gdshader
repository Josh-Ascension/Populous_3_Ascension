shader_type spatial;
// ASCENSION MODELS (OURS) - the material for an improved model that replaces an
// original one in place (render/AscensionModels.gd, docs/ascension/README.md).
//
// It keeps everything that makes a model belong in THIS renderer, copied from
// render/model.gdshader so an Ascension hut stands beside an original one under
// the same light:
//   * the engine's model lighting - shade = ambient + sun_scale * max(0, N.L),
//     the distance haze past fade_knee, and the gamma-space multiply
//     2^((shade - 32) / 16) - with the same uniforms, pushed by the same
//     ModelLoader.set_curve_frame / materials() list;
//   * the per-vertex CURVATURE drop (curve_drop must stay byte-identical to
//     model.gdshader's: tests/run_tests.gd test_ascension_hut_model checks it);
//   * the blast bend (BuildingWobble) and the D3D hover mark (hover_flat), both
//     per-instance, so Main's hover and wobble code reach it unchanged.
// What it does differently, on purpose:
//   * the shade is evaluated PER PIXEL from a smooth interpolated normal, where
//     the engine shades flat per face - the improved model has rounded thatch
//     and posts that a flat shade would facet;
//   * a filtered, mipmapped texture rather than the nearest-sampled atlas;
//   * baked ambient occlusion from the vertex colour (COLOR.r, authored as a
//     gamma-space factor like the shade, so it is raised to 2.2 here);
//   * back faces are culled: the Ascension meshes are wound consistently
//     outward, unlike the decoded data model.gdshader has to draw two-sided.
// ASC_TWO_SIDED (injected for the Meshy flying creatures, AscensionModels.
// creature_mesh): their wing membranes and feathers are single sheets, seen
// from above and below as they beat, so nothing is culled and a back face
// takes the flipped normal.
// ASC_DAMAGED (injected for the Meshy buildings' construction and damage
// stages, AscensionModels.meshy_stage_mesh): a cut leaves the model's walls as
// open shells, so nothing is culled and a back face - the inside of a wall
// seen through a break - is drawn DARK (DAMAGED_INSIDE of its albedo), never
// see-through.
#if defined(HQ_LIT) && (defined(ASC_TWO_SIDED) || defined(ASC_DAMAGED))
render_mode cull_disabled, depth_draw_opaque, world_vertex_coords;
#elif defined(HQ_LIT)
render_mode cull_back, depth_draw_opaque, world_vertex_coords;
#elif defined(ASC_TWO_SIDED) || defined(ASC_DAMAGED)
render_mode unshaded, cull_disabled, depth_draw_opaque, world_vertex_coords;
#else
render_mode unshaded, cull_back, depth_draw_opaque, world_vertex_coords;
#endif

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
// ASC_NORMAL_MAP (injected by AscensionModels for a material that ships a
// "<material>_normal.png" beside its glb - the sculpted stone head): an
// OBJECT-SPACE normal map baked off a high-poly sculpt, stored in the mesh's
// own (game) frame as n * 0.5 + 0.5. It replaces the interpolated normal for
// the engine shade, so the sculpt's detail takes the same light as the rest
// of the model. Object space needs no tangents, so blend shapes (the nod)
// cannot shear it; like the vertex normals, it does not turn with a morph.
// Compiled out of every other Ascension material.
#ifdef ASC_NORMAL_MAP
uniform sampler2D normal_tex : filter_linear_mipmap_anisotropic, repeat_disable;
#endif

// ASC_TRIBE_PANEL (injected for a glb material named "*_tribe" - the talon
// stone, tools/blender/fit_meshy_talon.py): the glyph panel recoloured per
// owner. Colours are LINEAR (set from ascension_data/models/talon.json's
// tile colours by AscensionModels); thresholds are on the sRGB texel.
#ifdef ASC_TRIBE_PANEL
uniform vec3 tribe_dark = vec3(0.017, 0.033, 0.159);
uniform vec3 tribe_bright = vec3(0.033, 0.050, 0.597);
uniform float panel_luma_lo = 0.094;
uniform float panel_luma_hi = 0.279;
uniform float panel_mask_lo = 0.0235;
uniform float panel_mask_hi = 0.0549;
// The STONE body's per-channel gain, applied in sRGB (so linear * gain^2.2),
// off the panel. 1.0 = untouched (the Meshy hut); the talon designs set it
// from AscensionModels.TALON_STONE_MEAN / TALON_STONE_TARGET.
uniform vec3 stone_gain = vec3(1.0);
#endif

// ASC_SPIN (injected for a Meshy prop whose json has a "spin" - the windmill,
// tools/blender/fit_meshy_props.py): vertices with COLOR.g < 0.5 (the sails,
// hub and axle) turn about spin_axis through spin_centre (both in the mesh's
// own frame) at spin_rate radians per second of wall time, as the original's
// sail turns per drawn frame (ANIBL block 84). Their normals turn with them,
// the normal map's too. Compiled out of every other Ascension material.
#ifdef ASC_SPIN
uniform vec3 spin_centre = vec3(0.0);
uniform vec3 spin_axis = vec3(0.0, 0.0, 1.0);
uniform float spin_rate = 0.0;
varying float v_spin;

vec3 spin_rot(vec3 v, vec3 k, float a) {
	return v * cos(a) + cross(k, v) * sin(a) + k * dot(k, v) * (1.0 - cos(a));
}
#endif

// ASC_COLLAPSE (injected for a falling building, render/BuildingCollapse.gd): the
// mesh is every piece of the building where it stood, UV2.x says which piece a
// vertex belongs to, and the table says how each piece has moved and turned at
// each frame. Done before the curvature, so a fall bends with the ground.
#ifdef ASC_COLLAPSE
uniform sampler2D collapse_tab : filter_nearest, repeat_disable;
uniform sampler2D collapse_ground : filter_nearest, repeat_disable;
// frame, row of collapse_ground, how far into the game turn, how far sunk away
instance uniform vec4 collapse = vec4(0.0);
// OURS: a piece off a burning building: how black it is, how hot, the building's height
instance uniform vec3 collapse_burn = vec3(0.0, 0.0, 1.0);
varying vec4 v_turn;
varying vec3 v_stood;
#include "res://render/vfx/burn_char.gdshaderinc"

vec3 collapse_rot(vec4 q, vec3 v) {
	vec3 t = 2.0 * cross(q.xyz, v);
	return v + q.w * t + cross(q.xyz, t);
}
#endif

uniform vec3 sun_dir = vec3(0.5774, 0.5774, 0.5774);
uniform float ambient = 28.0;
uniform float sun_scale = 15.0;
uniform float fade_knee = 12.4;
uniform bool fade_enabled = true;
// FULLBRIGHT faces (PolyDrawMode 0x03, the Vault's ledges and brazier): the
// shade is the identity row 32 and there is no haze, as ModelLoader's lit
// material (ambient 32, sun 0, fade off). Set per material by AscensionModels.
uniform bool fullbright = false;
// ASC_SHADE only: this material's share of the distance darkening asc_shade()
// keeps up to the camera focus (1 = the engine's full 13 rows). The trees take
// less (AscensionModels.TREE_DIM_K), or the dark foliage reads black on the
// horizon. Unused by the non-Ascension path.
uniform float asc_dim_k = 1.0;
// OURS (Settings.wind): how far a tree's crown leans, 0 = still. Trees only.
uniform float asc_wind = 0.0;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

instance uniform vec4 blast_bend = vec4(0.0);
// D3D hover mark: 1.0 = grey 200, 2.0 = the white phase ([0x897987], see model.gdshader).
instance uniform float hover_flat = 0.0;
// OURS: the Blizzard's frost on a frozen building (Main._blizzard_draw), 0..1:
// rime on the up-facing faces (roofs, ledges), melting back as it falls.
instance uniform float asc_frost = 0.0;

#ifdef ASC_DAMAGED
// OURS: the inside of a broken wall, as a fraction of its albedo (linear) -
// chosen by eye on the stage sheets, ascension/previews/building_stages/.
const float DAMAGED_INSIDE = 0.22;
#endif

#ifdef ASC_YARD
// OURS (Settings.hut_yard): the hut's baked yard floor, its own glb primitive
// (tools/split_hut_yard.py). 0 = not drawn (the terrain's engine-darkened yard
// shows through, like the original), 1 = as modelled, between = the "dark" floor.
uniform float yard_gain = 1.0;
#endif

varying vec3 v_nw;
varying float v_fade;
#ifdef ASC_SHADE
// OURS (Settings.model_shade "ascension"): see render/asc_shade.gdshaderinc.
#include "res://render/asc_shade.gdshaderinc"
varying vec3 v_asc_wp;
#endif
#ifdef HQ_LIT
#include "res://render/hq_light.gdshaderinc"
// The painted textures were drawn for the engine's darker model light.
const float HQ_TREE_GAIN = 1.75;
const float HQ_MODEL_GAIN = 0.85;
#ifdef HQ_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#endif
#ifdef VFX_LIGHTS
#include "res://render/vfx_lights.gdshaderinc"
varying vec3 v_vfx;   // OURS: the spell light field at this vertex
#endif

// The engine's drop at a world point, in world units.
float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
#ifdef ASC_COLLAPSE
	{
		int pc = int(UV2.x * float(textureSize(collapse_tab, 0).x));
		int f0 = int(collapse.x);
		int f1 = min(f0 + 1, (textureSize(collapse_tab, 0).y - 1) / 2 - 1);
		float fk = fract(collapse.x);
		mat3 m3 = mat3(MODEL_MATRIX);
		v_stood = (VERTEX - MODEL_MATRIX[3].xyz) * m3 / dot(m3[0], m3[0]);
		vec3 pivot = (MODEL_MATRIX * vec4(texelFetch(collapse_tab, ivec2(pc, 0), 0).xyz, 1.0)).xyz;
		vec3 off = mix(texelFetch(collapse_tab, ivec2(pc, 1 + 2 * f0), 0).xyz,
			texelFetch(collapse_tab, ivec2(pc, 1 + 2 * f1), 0).xyz, fk);
		vec4 q = mix(texelFetch(collapse_tab, ivec2(pc, 2 + 2 * f0), 0),
			texelFetch(collapse_tab, ivec2(pc, 2 + 2 * f1), 0), fk);
		// the turn is in the model's frame: carry its axis into the world's
		q.xyz = m3 * q.xyz / length(m3[0]);
		q = normalize(q);
		vec2 g = texelFetch(collapse_ground, ivec2(pc, int(collapse.y)), 0).rg;
		// the rubble goes into the ground a piece at a time
		float late = fract(float(pc) * 0.618034);
		float sunk = clamp(collapse.w * 1.7 - 0.7 * late, 0.0, 1.0);
		vec3 arm = sunk >= 1.0 ? vec3(0.0) : collapse_rot(q, VERTEX - pivot);
		VERTEX = pivot + m3 * off + arm;
		VERTEX.y += mix(g.x, g.y, collapse.z) - 0.5 * sunk * sunk;
		NORMAL = collapse_rot(q, NORMAL);
		v_turn = q;
	}
#endif
#ifdef ASC_SPIN
	v_spin = 0.0;
	if (COLOR.g < 0.5) {
		float sa = TIME * spin_rate;
		vec3 sc = (MODEL_MATRIX * vec4(spin_centre, 1.0)).xyz;
		vec3 sk = normalize(mat3(MODEL_MATRIX) * spin_axis);
		VERTEX = sc + spin_rot(VERTEX - sc, sk, sa);
		NORMAL = spin_rot(NORMAL, sk, sa);
		v_spin = sa;
	}
#endif
	if (asc_wind > 0.0) {
		// Bends with height, so the trunk stays planted; each tree on its own
		// phase, gusts crossing the land together. The flutter is a function of
		// position alone, so a seam in the mesh cannot open.
		vec3 org = MODEL_MATRIX[3].xyz;
		float h = max(VERTEX.y - org.y, 0.0);
		float gust = 0.6 + 0.4 * sin(TIME * 0.45 - dot(org.xz, vec2(0.16, 0.11)));
		float ph = dot(org.xz, vec2(1.7, 2.3));
		float lean = gust * (0.5 + 0.5 * sin(TIME * 1.3 + ph) + 0.25 * sin(TIME * 2.9 + ph * 1.7));
		VERTEX.xz += asc_wind * h * h / (0.6 + h) * lean * vec2(0.79, -0.61);
		VERTEX.xz += asc_wind * 0.22 * min(h, 1.0) * gust
			* sin(TIME * vec2(3.7, 4.3) + VERTEX.yz * 7.0 + VERTEX.xx * 5.0 + ph);
	}
	v_nw = NORMAL;
	v_fade = 0.0;
	if (fade_enabled) {
		float depth = -(VIEW_MATRIX * vec4(VERTEX, 1.0)).z;
		v_fade = max(0.0, depth - fade_knee);
	}
	if (blast_bend.w > 0.0) {
		float h = (VERTEX.y - MODEL_MATRIX[3].y) * blast_bend.z;
		if (h > 0.0) {
			h = min(h, 256.0);
			vec2 d = (VERTEX.xz - blast_bend.xy) * blast_bend.z;
			float d2 = min(dot(d, d), 1048576.0);
			float a = floor(h * 20.0 / 256.0);
			float amp = floor(a * (1048576.0 - d2) / 1048576.0);
			amp = floor(amp * blast_bend.w);
			if (amp > 0.0 && d2 > 0.0) {
				VERTEX.xz += normalize(d) * (amp / blast_bend.z);
			}
		}
	}
#ifdef VFX_LIGHTS
	v_vfx = vfx_model(VERTEX, NORMAL);
#endif
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz))
			* up_view;
	}
#ifdef ASC_SHADE
	v_asc_wp = VERTEX;
#endif
}

void fragment() {
#ifdef ASC_YARD
	if (yard_gain <= 0.0) {
		discard;
	}
#endif
	vec3 tex = texture(albedo_tex, UV).rgb;
#ifdef ASC_TRIBE_PANEL
	// The talon stone's glyph panel in the owner's colour (tile 194 + owner).
	// The panel is found in the albedo itself - its navy is the only texel with
	// blue above red and green - and its brightness picks between the tribe's
	// two tile colours, so the carving's shading survives the recolour.
	vec3 srgb = pow(max(tex, vec3(0.0)), vec3(1.0 / 2.2));
	float pm = smoothstep(panel_mask_lo, panel_mask_hi, srgb.b - max(srgb.r, srgb.g));
	float pt = clamp((dot(srgb, vec3(0.299, 0.587, 0.114)) - panel_luma_lo)
		/ (panel_luma_hi - panel_luma_lo), 0.0, 1.0);
	vec3 stone = min(tex * pow(stone_gain, vec3(2.2)), vec3(1.0));
	tex = mix(stone, mix(tribe_dark, tribe_bright, pt), pm);
#endif
	vec3 base = tex * pow(clamp(COLOR.r, 0.0, 1.0), 2.2);
	vec3 n = normalize(v_nw);
#ifdef ASC_NORMAL_MAP
	n = normalize(mat3(MODEL_MATRIX) * (texture(normal_tex, UV).rgb * 2.0 - 1.0));
#ifdef ASC_COLLAPSE
	n = collapse_rot(normalize(v_turn), n);
#endif
#ifdef ASC_SPIN
	n = spin_rot(n, normalize(mat3(MODEL_MATRIX) * spin_axis), v_spin);
#endif
#endif
#if defined(ASC_TWO_SIDED) || defined(ASC_DAMAGED)
	if (!FRONT_FACING) {
		n = -n;
#ifdef ASC_DAMAGED
		base *= DAMAGED_INSIDE;
#endif
	}
#endif
#ifdef ASC_COLLAPSE
	vec2 soot = burn_char(v_stood, v_stood.y / collapse_burn.z, collapse_burn.x);
	// still lit by its own fire while there is one
	float lick = bc_noise(vec2(v_stood.x * 2.3 + v_stood.z * 1.7, v_stood.y * 2.6 - TIME * 1.4));
	base *= vec3(1.0 - soot.x) + vec3(1.0, 0.36, 0.09) * (collapse_burn.y * lick * 0.9);
#endif
#ifdef HQ_LIT
	// OURS (Settings.quality "high"): the colour alone; the sun, its shadows and
	// the sky light it (hq_light.gdshaderinc).
	ALBEDO = base * (asc_wind > 0.0 ? HQ_TREE_GAIN : HQ_MODEL_GAIN);
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);
	ROUGHNESS = 0.85;
	SPECULAR = 0.25;
#ifdef HQ_RAYS
	rt_spec = SPECULAR;
#endif
	IRRADIANCE = vec4(hq_ambient(n, 1.0), 1.0);
	if (asc_wind > 0.0) {
		BACKLIGHT = base * vec3(0.75, 0.80, 0.30);      // sun through the leaves
	}
	if (fullbright) {
		EMISSION = base;
		ALBEDO = vec3(0.0);
	}
	FOG = hq_fog(asc_haze(v_fade) * HQ_HAZE, length(VERTEX));
#elif defined(ASC_SHADE)
	ALBEDO = asc_shade(base, n, normalize(CAMERA_POSITION_WORLD - v_asc_wp),
		normalize(sun_dir), fullbright ? 32.0 : ambient, fullbright ? 0.0 : sun_scale,
		v_fade, fullbright ? 0.0 : asc_dim_k, 1.0, fullbright ? 0.0 : 1.0);
#else
	float shade = ambient + sun_scale * max(0.0, dot(n, normalize(sun_dir)));
	shade = max(1.0, shade - v_fade);
	if (fullbright) {
		shade = 32.0;
	}
	ALBEDO = base * exp2(2.2 * (shade - 32.0) / 16.0);
#endif
#ifdef VFX_LIGHTS
#ifdef HQ_LIT
	EMISSION += vfx_apply(ALBEDO, v_vfx) - ALBEDO;
#else
	ALBEDO = vfx_apply(ALBEDO, v_vfx);
#endif
#endif
#ifdef ASC_COLLAPSE
#ifdef HQ_LIT
	EMISSION += burn_ember(v_stood, TIME) * soot.y * collapse_burn.y;
#else
	ALBEDO += burn_ember(v_stood, TIME) * soot.y * collapse_burn.y;
#endif
#endif
	if (asc_frost > 0.0) {
		float up = smoothstep(0.15, 0.75, n.y);
		float lum = dot(ALBEDO, vec3(0.2126, 0.7152, 0.0722));
		vec3 rime = vec3(0.80, 0.86, 0.96) * clamp(lum * 2.2 + 0.06, 0.0, 0.9);
		ALBEDO = mix(ALBEDO, rime, asc_frost * (0.08 + 0.60 * up));
	}
#ifdef ASC_YARD
	// the floor takes no part in the D3D hover mark (the original has no floor to mark)
	ALBEDO *= yard_gain;
#else
	if (hover_flat > 1.5) {
		ALBEDO = tex;
	} else if (hover_flat > 0.5) {
		ALBEDO = tex * pow(200.0 / 255.0, 2.2);
	}
#ifdef HQ_LIT
	if (hover_flat > 0.5) {
		EMISSION = ALBEDO;
		ALBEDO = vec3(0.0);
	}
#endif
#endif
}
