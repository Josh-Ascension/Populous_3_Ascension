shader_type spatial;
// The ENGINE's model lighting, decoded 2026-08-02 from popTB.exe (LUT builder
// 0x453e50, face shade pick 0x472330, distance fade 0x4727c6, and the
// rasteriser's FADE lookup at CSEG 0x97fbe1). Not Godot's PBR — that was an
// invention, and it read far too dark. Feedback: "the trees in the game seem
// brighter".
//
// The chain the original runs per FACE:
//   shade = AMBIENT + SCALE * max(0, N . L)         // 28 + 15*NdL  ->  28..42
//   shade -= max(0, depth - 12.4 cells)             // model-only haze
//   pixel  = FADE[shade][texel]
// FADE (data/fade0-x.dat, 64 rows x 256 palette entries) is a brightness
// ramp whose row 32 is the exact identity, and whose measured multiplier is
// 2^((shade-32)/16) to within a percent. So the whole palette pipeline
// collapses to one multiply on a linear texel — which is what this shader is.
//
// Consequences worth keeping in mind before "fixing" the look:
//   * An UNLIT face is 0.84x, never black. The ambient floor of 28 is never
//     undercut by the directional term.
//   * A LIT face is ~1.47x — the engine deliberately OVER-brightens. Total
//     range is only ~1.75:1, which is why the original reads flat and bright.
//   * Shading is FLAT per face (all three vertices get one value), so `flat`
//     on the varying is faithful, not an optimisation.
//   * No specular, no shadows, no ambient occlusion, no smoothing.
//
// `world_vertex_coords` puts VERTEX and NORMAL in WORLD space, which is what
// the curvature block below needs (the drop is measured from the camera focus,
// and a model's node transform is a rebased world position that moves every
// frame). Nothing else in here changes meaning: the shade normal was already
// being pushed through MODEL_MATRIX by hand, and the haze depth now goes
// through VIEW_MATRIX instead of MODELVIEW_MATRIX — the same product.
#ifdef HQ_LIT
render_mode cull_disabled, depth_draw_opaque, world_vertex_coords;
#else
render_mode unshaded, cull_disabled, depth_draw_opaque, world_vertex_coords;
#endif

// THE FILTERING OPTION (DECODED 2026-11-05, formats/menu-system.md 12).
// D3DPopTB.exe filters a model face's texture BILINEARLY: the face commands
// (0x47d8a0, states 0x00 / 0x01 / 0x82 from the executor 0x4673b0) carry no
// bit 0x20 ("nfilt"), so the state applier 0x47d7ca sets TEXTUREMAG / MIN to
// LINEAR (2) — no mip filter — on any card but a PowerVR. Filtering Off ORs
// 0x20 into every command (0x517100 -> [0x5d56e8], 0x47c920), and then the
// face is point-sampled. popTB.exe's software rasteriser always point-samples
// (the look the lighting chain above was decoded from); `tex_point` is that.
uniform sampler2D atlas : source_color, filter_linear;
uniform bool tex_point = false;
uniform bool textured = true;
uniform vec4 flat_albedo : source_color = vec4(0.6, 0.58, 0.55, 1.0);

// ANIMATED TEXTURE BLOCKS (data/ANIBL0-0.DAT). The engine never moves these
// faces' UVs — it repoints the block-pointer table entry for the face's tile
// at another 32x32 block every drawn frame (executor popTB.exe 0x4ea0e0, page
// table 0x95c6f8). Our UVs are baked into an atlas, so the same remap is a
// whole-cell UV SLIDE: cells are a uniform 1/8 x 1/32 of the atlas including
// the gutter, so moving n columns / m rows is exactly (n/8, m/32).
// Set per animated target block by ModelLoader; zero for every other surface.
uniform vec2 uv_offset = vec2(0.0, 0.0);

// Colour-key cutout for the fire/sail panels. Palette index 0 is BL320's
// transparency key (tools/convert_landscape.py already relies on that for the
// terrain decals) but ONLY on the keyed blocks: ordinary model faces use index
// 0 as an opaque dark brown, so the converter punches alpha out of the ANIBL
// frame cells alone and only these materials discard on it. `discard` keeps
// the surface on the OPAQUE path — writing ALPHA would move it to Godot's
// blended path, which with cull_disabled renders every model see-through
// (CLAUDE.md, 2026-08-02).
uniform bool alpha_cut = false;

// Sun. The engine stores (147,147,147) at 0x920040/42/44 — a unit (1,1,1)
// diagonal — and its dot takes the Z term negated, which lands on plain
// (1,1,1) in our axes (grid x -> +X, grid y -> -Z). The day/night sweep at
// 0x453a10 exists but its enable bit is never set in the shipped build, so
// this is static.
uniform vec3 sun_dir = vec3(0.5774, 0.5774, 0.5774);
uniform float ambient = 28.0;    // 0x920046, engine default 0x1C
uniform float sun_scale = 15.0;  // 0x920047, engine default 0x0F

// Model haze: shade -= (viewZ + 3328)/256 once viewZ > -3328 engine units.
// viewZ is measured from the FOCUS, and the eye sits a constant 6500 units
// (25.4 cells) up the view axis, so in camera depth the knee is at
// 25.4 - 13 = 12.4 cells. Terrain does NOT share this fade (its own
// attenuation constants ship as zero).
uniform float fade_knee = 12.4;
uniform bool fade_enabled = true;

// WHICH BUILD'S SHADE LAW (Settings.model_shade, pushed by ModelLoader):
//   0 = D3DPopTB.exe (docs/engine/decodes/model_shade_d3d.md, DECODED, oracle
//       model_shade_d3d; reference: render/ModelShade.gd). The haze is the
//       same knee but in whole engine steps, s -= floor((z + 3328) / 256) with
//       z = depth*256 - 6500, floor 1; and the shade becomes a D3D MODULATE
//       grey min(8s, 255)/255 — LINEAR in s, capped at 1.0 (the converter's
//       specular for s >= 32 is never enabled for models). So a lit face draws
//       at exactly its texel, and a face ~12 cells past the focus is near
//       BLACK: the retail game's black silhouettes of far trees, Vaults and
//       huts against the sky, on every level (not a fog effect).
//   1 = popTB.exe's FADE ramp, 2^((s-32)/16): never below 0.26, lit 1.47x.
// The default here is 1 so a material nobody configures (the encyclopaedia,
// the model viewer) keeps its old look; the game's models get the setting.
uniform int shade_law = 1;

// --- THE CURVATURE, PER VERTEX ----------------------------------------------
//
// The engine sends EVERY model vertex through the projector on its own. In
// popTB.exe FUN_00472330 (the model draw) the vertex loop at 0x4725f3 reads
// the shape's vertex count, points EDI at the transformed-vertex buffer
// 0x68a050 and runs `PUSH EDI; CALL 0x46ebd0; ADD EDI,0x20` once per vertex —
// and 0x46ebd0 is the projector, which rotates the point into the view frame
// and then does
//     y_view -= ((2*x_view)^2 + (2*z_view)^2) * K >> 32
// with x_view carrying NO altitude term and z_view = cos(tilt)*along -
// sin(tilt)*altitude (K is the global at 0x7b8fb4; same arithmetic as
// D3DPopTB.exe 0x46de00 and as the flag-setting twin popTB 0x46ea30). So each
// vertex gets its OWN drop, and a model genuinely deforms under the
// curvature: its footprint tilts with the ground it stands on, and a vertex
// high up gets a SMALLER drop than its base, because the altitude term
// shortens z_view.
//
// We used to drop a model ONCE at its base cell and translate the rigid mesh
// (Main._refresh_flat_anchor -> GlobeMesh.cell_pos). That is uniformly the
// wrong drop across a footprint: the drop's gradient is 2*k*dist, which at the
// closest zoom rung (K = 58800, tilt 10.55 deg) is ~1.5 wu per cell twenty
// cells out — so a 2-3 cell building sank into the ground on one side and
// floated on the other, and because the frame rotates with the camera,
// panning swapped which side. Feedback, 2026-08-02: buildings curve, and panning
// tilts them from one side to the other.
//
// The uniforms mirror render/terrain.gdshader's block exactly — same names,
// same world-xz axes, same view-up subtraction — and Main pushes both from one
// camera frame in _refresh_flat_anchor. curve_k = 0 (zoomed out, overhead, the
// sphere, every harness path) costs one compare and changes nothing.
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);  // world-xz screen-right
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);   // world-xz horizontal look dir
uniform float curve_sinp = 0.0;               // sin/cos of the look-down pitch
uniform float curve_cosp = 1.0;

varying flat float v_shade;
#ifdef ASC_SHADE
// OURS (Settings.model_shade "ascension", render/asc_shade.gdshaderinc): the
// face normal, the haze depth and the world point go to the fragment stage,
// where the Ascension law replaces the two decoded ones. Compiled out otherwise.
#include "res://render/asc_shade.gdshaderinc"
varying flat vec3 v_asc_n;
varying flat float v_asc_fade;
varying vec3 v_asc_wp;
#endif
#ifdef HQ_LIT
#include "res://render/hq_light.gdshaderinc"
const float HQ_MODEL_GAIN = 0.85;
#ifdef HQ_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#endif
#ifdef VFX_LIGHTS
#include "res://render/vfx_lights.gdshaderinc"
varying vec3 v_vfx;   // OURS: the spell light field at this vertex
#endif

// THE BLAST'S BEND — FUN_004762b0, called by both building drawers while the
// shockwave's mark +0x65 is live (render/BuildingWobble.gd has the decode and
// the exact integer reference). Per instance: (centre x, centre z) of the
// marked cell in world units, in z the drawer's units per world unit
// (BuildingWobble.UNITS_PER_WU, 256 on every axis) and, in w, the frame's
// 1/2^shift — 0 is no bend. The engine works in that buffer; the base is the thing's own z, which is the instance origin here.
instance uniform vec4 blast_bend = vec4(0.0);

// THE D3D HOVER (pointer-and-markers.md, DECODED 2026-10-21d): the hovered model's
// face shade word is replaced (0x472509) by the flat unlit ARGB 0xffc8c8c8 - the
// white alternative is picked by [0x897987], the main loop's blink byte
// (input_turn / 2) & 1 (armageddon.md 8.5): 0 -> 0xffc8c8c8, 1 -> 0xffffffff.
// 1.0 draws every texel at 200/255 of itself (a gamma-space multiply, like the
// shade above); 2.0 is the white phase: the texel untouched (white diffuse x
// texture). Both with no per-face lighting and no haze. Per instance;
// Settings.hover_style = "d3d"; Main drives the phase.
instance uniform float hover_flat = 0.0;

// The engine's drop at a world point, in world units.
float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	// World space already (world_vertex_coords), and deliberately the
	// UNDROPPED normal: the engine shades a face from its world geometry
	// BEFORE the projector runs (the shade pick sits above the vertex loop in
	// 0x472330), so the curvature's shear must never reach the lighting.
	vec3 nw = normalize(NORMAL);
	float shade = ambient + sun_scale * max(0.0, dot(nw, normalize(sun_dir)));
	if (fade_enabled) {
		// The engine takes v0's depth for the whole face; a flat varying on
		// the provoking vertex is the same thing. The drop moves points along
		// VIEW-UP, which leaves view-space z alone, so it makes no difference
		// whether this is measured before or after it.
		float depth = -(VIEW_MATRIX * vec4(VERTEX, 1.0)).z;
		if (shade_law == 0) {
			// D3D: the LUT byte is an integer shade, floored (0x401890..
			// 0x4018ad: ambient + (gain * dot) >> 16 by `cdq/and/add/sar`,
			// a truncating divide of a dot clamped >= 0; the normal itself is
			// 8.8 fixed point, which a float N.L can move by one step at a
			// boundary), the view z an integer, the haze
			// whole steps (0x47274a: `cmp ecx, -3328 ; jle` then a
			// truncating /8192 of (-3328 - z) << 5).
			shade = floor(shade);
			float z = floor(depth * 256.0 - 6500.0);
			if (z > -3328.0) {
				shade -= floor((z + 3328.0) / 256.0);
			}
		} else {
			shade -= max(0.0, depth - fade_knee);
		}
	} else if (shade_law == 0) {
		shade = floor(shade);
	}
	v_shade = max(1.0, shade);
#ifdef ASC_SHADE
	v_asc_n = nw;
	v_asc_fade = fade_enabled
		? max(0.0, -(VIEW_MATRIX * vec4(VERTEX, 1.0)).z - fade_knee) : 0.0;
#endif

	if (blast_bend.w > 0.0) {
		float h = (VERTEX.y - MODEL_MATRIX[3].y) * blast_bend.z;
		if (h > 0.0) {
			h = min(h, 256.0);                                  // 0x4763bc
			vec2 d = (VERTEX.xz - blast_bend.xy) * blast_bend.z;
			float d2 = min(dot(d, d), 1048576.0);               // 0x4763f9
			float a = floor(h * 20.0 / 256.0);                  // 0x4763c8..ea
			float amp = floor(a * (1048576.0 - d2) / 1048576.0);
			amp = floor(amp * blast_bend.w);                    // `sar edi, cl`
			if (amp > 0.0 && d2 > 0.0) {
				// Straight away from the blast (the engine's atan/sin16/cos16).
				VERTEX.xz += normalize(d) * (amp / blast_bend.z);
			}
		}
	}

#ifdef VFX_LIGHTS
	v_vfx = vfx_model(VERTEX, nw);
#endif
	if (curve_k > 0.0) {
		// View-up: the direction the engine subtracts the drop along, leaning
		// toward the look direction as the camera pitches down.
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		// The CPU has ALREADY moved this instance by the drop at its own
		// anchor, and that must not be applied twice — so subtract only the
		// per-vertex DIFFERENCE. Both terms may be read straight off the
		// already-dropped positions, because the drop is IDEMPOTENT: it
		// displaces along view-up, and view-up is orthogonal to both
		// view-right and view-depth, so it changes neither x_view nor z_view.
		// curve_drop(p - drop*up_view) == curve_drop(p), exactly — pinned in
		// tests/run_tests.gd:test_model_curvature.
		//
		// The anchor is MODEL_MATRIX's origin, i.e. the node the CPU dropped:
		// exact for every level prop, whose mesh sits at its holder's origin.
		// Two props offset the mesh INSIDE the holder (the Angel of Death's
		// 1.2 wu float, a reincarnation stone's sink), and for those the
		// reference is off by the drop across that offset — a whole-object
		// shift under 0.2 wu at the closest rung, never a deformation.
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz))
			* up_view;
	}
#ifdef ASC_SHADE
	v_asc_wp = VERTEX;
#endif
}

void fragment() {
	vec4 base = flat_albedo;
	if (textured) {
		vec2 uv = UV + uv_offset;
		if (tex_point) {
			ivec2 sz = textureSize(atlas, 0);
			base = texelFetch(atlas, clamp(ivec2(floor(uv * vec2(sz))), ivec2(0), sz - 1), 0);
		} else {
			base = texture(atlas, uv);
		}
	}
	if (alpha_cut && base.a < 0.5) {
		discard;
	}
	// The engine's multiply lands on 8-bit palette values — i.e. in GAMMA
	// space — while `source_color` hands us linear. Multiplying linearly
	// would under-apply it (1.47x in sRGB is 1.47^2.2 in linear), so fold
	// the gamma into the exponent: (s*m)^2.2 == s^2.2 * m^2.2.
#ifdef HQ_LIT
	// OURS (Settings.quality "high"): the colour alone, lit by Godot's sun. The
	// decoded faces are wound both ways, so the normal is the stored one.
	ALBEDO = base.rgb * HQ_MODEL_GAIN;
	NORMAL = normalize((VIEW_MATRIX * vec4(v_asc_n, 0.0)).xyz);
	ROUGHNESS = 0.9;
	SPECULAR = 0.2;
#ifdef HQ_RAYS
	rt_spec = SPECULAR;
#endif
	IRRADIANCE = vec4(hq_ambient(v_asc_n, 1.0), 1.0);
	if (sun_scale <= 0.0) {
		EMISSION = base.rgb;
		ALBEDO = vec3(0.0);
	}
	FOG = hq_fog(asc_haze(v_asc_fade) * HQ_HAZE, length(VERTEX));
#elif defined(ASC_SHADE)
	// OURS: sun_scale 0 marks the fullbright materials (PolyDrawMode 0x03),
	// which take the haze but no sky cast and no rim.
	ALBEDO = asc_shade(base.rgb, v_asc_n, normalize(CAMERA_POSITION_WORLD - v_asc_wp),
		normalize(sun_dir), ambient, sun_scale, v_asc_fade, 1.0, 1.0,
		sun_scale > 0.0 ? 1.0 : 0.0);
#else
	if (shade_law == 0) {
		// D3D: diffuse grey min(8s, 255) MODULATEs the texel in 8-bit space.
		ALBEDO = base.rgb * pow(min(8.0 * v_shade, 255.0) / 255.0, 2.2);
	} else {
		ALBEDO = base.rgb * exp2(2.2 * (v_shade - 32.0) / 16.0);
	}
#endif
#ifdef VFX_LIGHTS
#ifdef HQ_LIT
	EMISSION += vfx_apply(ALBEDO, v_vfx) - ALBEDO;
#else
	ALBEDO = vfx_apply(ALBEDO, v_vfx);
#endif
#endif
	if (hover_flat > 1.5) {
		ALBEDO = base.rgb;
	} else if (hover_flat > 0.5) {
		ALBEDO = base.rgb * pow(200.0 / 255.0, 2.2);
	}
#ifdef HQ_LIT
	if (hover_flat > 0.5) {
		EMISSION = ALBEDO;
		ALBEDO = vec3(0.0);
	}
#endif
	// NO `ALPHA = base.a` here. Writing ALPHA at all puts the material on
	// Godot's alpha-blended path, which drops per-pixel depth sorting — and
	// with cull_disabled that renders every model see-through, back faces
	// showing through front ones (2026-08-02: "I can see through the
	// trees and some objects"). Model faces are opaque in the original;
	// only sprites use index-0 transparency, and they are not drawn here.
}
