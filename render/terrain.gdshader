shader_type spatial;
// TWO BUILD-TIME SPECIALISATIONS, injected as #defines by
// TerrainMaterial.specialised() from choices that are fixed once the material
// is built. Each compiles out code that CANNOT reach the output on its path, so
// the drawn pixels are unchanged — checked by drawing the same frozen frame
// through both shaders (tools/ScreenshotHarness.gd --ab-shader). They exist for
// SPEED: uniform toggles skip work at runtime but leave the compiled shader,
// and with it the register allocation, untouched. (Ported from aa8a46d,
// 2026-10-05, onto the current shader 2026-10-20.)
//
//   TERRAIN_ENGINE_GROUND  bigf0 is the colour and disp0 the grain. The BL320
//                          grass/dirt tiles then only enter through
//                          mix(raw, tint, tint_strength) at tint_strength 1,
//                          and the normal-map/bump tail is gated on !use_disp,
//                          so neither is compiled. (The rock blend stays
//                          compiled on every path; Settings.rock_blend sets
//                          its weight, 0 in the Faithful look.) This is the
//                          compile-time twin of the runtime `raw_live` skip.
//   TERRAIN_FOG           fog of war: fog_tex / v_fog and the fade0-row darkening
//                         (TerrainMaterial.set_fog). The one define that CHANGES the picture,
//                         by design; a level without fog compiles none of it.
//   TERRAIN_LAVA          the software build's lava crust (enhancement, --gfx lava=;
//                         docs/formats/landscape.md, alavaa): a moving black
//                         mottle over ground whose quad has a corner burn > 170.
//                         Compiled only when on, so default-off variants pay nothing.
//   TERRAIN_WATER_STYLISED the Ascension "stylised" sea (OURS, Settings.water_style):
//                         shallows, foam, per-pixel wave, grazing tint
//                         (render/water_stylised.gdshaderinc). CHANGES the
//                         picture by design; the faithful sea compiles none of it.
//   TERRAIN_COAST_STYLISED the Ascension "stylised" coast (OURS, Settings.coast_style):
//                         beach band, wet sand, and with the stylised sea a smooth
//                         waterline and swash (render/coast_stylised.gdshaderinc).
//                         CHANGES the picture by design; colour only, the sim's
//                         coast (alt > 0) is untouched.
//   TERRAIN_GROUND_FX     the Ascension ground look (OURS, Settings.GROUND_LOOK_KEYS):
//                         hollows and ridges, moist hollows, worn paths,
//                         disturbed earth (render/ground_fx.gdshaderinc), each
//                         behind its own key. Independent of the sea and coast
//                         choice; colour only, land only. TERRAIN_GROUND_DEV
//                         adds the exploration knobs for `--tu gfx_*` renders.
//   TERRAIN_GROUND_PLUS   the Ascension ground, second pass (OURS; render/
//                         ground_plus.gdshaderinc, render/GroundPlus.gd): macro
//                         variation, crisp grass edges, cloud shadows, the
//                         contact field, the models' light on the ground and
//                         the material detail layers. One umbrella define plus
//                         ONE PER KEY (TERRAIN_GP_MACRO, TERRAIN_GP_EDGES,
//                         TERRAIN_GP_CLOUD, TERRAIN_CONTACT,
//                         TERRAIN_GROUND_LIGHT, TERRAIN_GROUND_DETAIL), so a
//                         key that is off compiles nothing. CHANGES the picture
//                         by design; the faithful terrain compiles none of it.
//   TERRAIN_UNLIT          the whole surface is engine-shaded (bigf0 ground
//                          AND bigf0 sea, engine_shading 1), i.e. ALBEDO and
//                          SPECULAR are zero everywhere and EMISSION carries
//                          the colour. Godot's entire lighting stage then adds
//                          exactly zero, so the material is `unshaded` and
//                          writes the colour straight out.
//   TERRAIN_SHADOWS        (OURS, only beside TERRAIN_UNLIT; Settings.shadows)
//                          the unlit colour exactly, PLUS the key light's cast
//                          shadows: not `unshaded`, but with ambient and
//                          specular disabled the colour still rides out on
//                          EMISSION, and light() only ever SUBTRACTS, by
//                          shadow_strength where the sun's shadow map says a
//                          caster blocks it. Lambert, N.L and ambient play no
//                          part, so unshadowed ground is today's pixel. The
//                          terrain itself never casts (Main._apply_shadows),
//                          so slopes do not shadow valleys.
//   TERRAIN_HQ             (OURS, Settings.quality "high", in the place of
//                          TERRAIN_UNLIT) the ground lit for real: the colour
//                          with every baked shade taken out of it goes to
//                          ALBEDO, and Godot's sun, its shadows and the sky
//                          light it (render/hq_light.gdshaderinc).
//   TERRAIN_SHADOW_PASS    (OURS) this file again as a next_pass: the same vertex
//                          stage, and a fragment that only MULTIPLIES what is
//                          already drawn by the sun's cast shadow. The big ground
//                          shader then stays `unshaded`. Compiled alone.
#ifdef TERRAIN_SHADOW_PASS
render_mode blend_mul, depth_draw_never, cull_back, ambient_light_disabled, specular_disabled;
uniform float shadow_strength : hint_range(0.0, 1.0) = 0.6;
#elif defined(TERRAIN_UNLIT) && defined(TERRAIN_SHADOWS)
render_mode cull_back, ambient_light_disabled, specular_disabled;
uniform float shadow_strength : hint_range(0.0, 1.0) = 0.6;
#elif defined(TERRAIN_UNLIT)
render_mode cull_back, unshaded;
#elif defined(TERRAIN_HQ)
render_mode cull_back;
#include "res://render/hq_light.gdshaderinc"
// The sun's tint (linear, luma-free) taken back out of the ground's colour, all but
// HQ_GROUND_TINT of it. Main._apply_sun_colour.
uniform vec3 hq_sun_tint = vec3(1.0);
#ifdef HQ_RAYS
#include "res://render/sun_rays.gdshaderinc"
#endif
#else
render_mode cull_back, specular_schlick_ggx;
#endif
//
// Terrain surface, textured with the ORIGINAL game's ground art.
//
// The original supplies the GRAIN, the per-cell ramp supplies the COLOUR.
// That split is not a shortcut, it is what the game does: its ground shows the
// same swirl pattern in green areas and in tan ones, and no single pal0-*
// palette contains both a green grass tile and a tan earth tile. Taking colour
// from the texels instead paints the whole world one hue — checked against the
// playthrough under ten palettes, and every one of them looked wrong.
//
// UV here is GRID COORDINATES (cell units, continuous across the world), and
// each ground tile is its own 32x32 texture with repeat + mipmaps, so
// `texture(tex, UV * tiles_per_cell)` tiles cleanly with correct derivatives.
// Sampling out of the packed atlas with fract() instead would spike the mip
// level at every cell boundary and draw a dark grid over everything.
//
// The ground tiles are not seamless with each other, which is fine: the engine
// never relied on cross-cell continuity either.
//
// UV2 carries per-vertex material data, not texture coordinates:
//   UV2.x = dirt weight     (0 = grass tile, 1 = dirt tile)
//   UV2.y = terrain CLASS, the engine's own three-way split (GlobeMesh):
//             0.00 open sea    — every cell of the 3x3 neighbourhood at sea level
//             0.25 shore water — at sea level, but touching land
//             1.00 land        — the integer alt > 0 test, never a height threshold
//           The land mask this used to be is recovered exactly by rescaling
//           away the shore step; the extra state is what picks bigf0's water
//           row base. See GlobeMesh.cell_class_at.
//
// See docs/formats/landscape.md for the texture page, docs/rendering.md for
// the projection.

// --- The original art -------------------------------------------------------
uniform sampler2D grass_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D dirt_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// Cliff stone. Unlike grass and dirt this keeps its OWN colours rather than
// being tinted: it sits outside the theme-coloured atlas rows, so there is no
// green-versus-tan ambiguity to resolve — the texels are simply right.
uniform sampler2D rock_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_nrm : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;

// Enhanced materials from tools/enhance_textures.py: a 4x upscale of the same
// tiles with grain re-injected, plus a normal map derived from them. Derived
// from the original texels, but emphatically NOT what 1998 displayed — hence
// the toggle. hint_normal keeps Godot from sRGB-decoding them.
uniform sampler2D grass_nrm : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D dirt_nrm : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool use_normal_map = false;
uniform float normal_strength : hint_range(0.0, 2.0) = 0.45;

// How many times the ground tile repeats across one terrain cell. 1.0 is the
// reading that one tile covers one cell; raise it if the ground grain is
// coarser than the original's.
uniform float tiles_per_cell : hint_range(0.25, 8.0) = 3.0;

// --- THE SEA'S SURFACE: the engine's own wave --------------------------------
//
// data/watdisp.dat, a 256x256 field the engine addresses as ONE FLAT
// 65,536-entry array (tools/convert_landscape.py -> water_disp.png, whose
// pixel (i & 255, i >> 8) is byte i of the file). A water vertex takes BOTH
// its height and its brightness from two counter-scrolling copies of it:
//
//     idx    = 16 * ((cy << 8) | cx)
//     a      = watdisp[(idx + 257*turn)       & 0xffff]
//     b      = watdisp[(idx - 257*turn + 76) & 0xffff]
//     height = (a + b) >> 3          raw altitude units
//     shade  = clamp(((a + b) >> 4) + 16, 1, 32)     fade0's row
//
// See GlobeMesh's wave section for the disassembly. The addressing constants
// are FORWARDED from there rather than restated, so the CPU decode and the
// shader cannot drift; the two shifts stay literal below because they are
// structure (`s >> 3` and `s >> 4`) rather than tunable numbers, and the test
// suite pins them on the GDScript side.
//
// NEAREST and no mipmaps: this is a lookup TABLE indexed at a computed
// coordinate, and filtering it would average unrelated entries of a flat array.
uniform sampler2D water_disp : filter_nearest, repeat_enable;
uniform bool water_wave = true;
// The engine's game-turn counter, low byte. Main advances it on the fixed
// timestep at the engine's turn rate; it is NOT a frame time.
uniform float water_turn = 0.0;
// World units per raw altitude unit, so the wave's `s >> 3` lands at the same
// scale as every other altitude (GlobeMesh.alt_to_world_height).
// OURS (water_style "modern", render/ModernWater.gd). That look draws its own
// water surface at y = 0, so the terrain's sea-level vertices are pushed DOWN
// under it — render-side only (the sim, alt > 0 and picking never see it) — by
// a depth that grows with distance from land (sink_dist_tex, cells, 0 on land; render/ModernWater.gd's
// own field, distinct from the stylised sea's sea_dist_tex).
// That gives the water's DEPTH_TEXTURE a real shore slope to measure
// shallows and foam against. sea_sink 0 (every other look) skips it.
uniform float sea_sink = 0.0;
uniform float sea_sink_min = 0.02;
uniform float sea_sink_ramp = 6.0;
uniform sampler2D sink_dist_tex : filter_linear, repeat_enable;
uniform float wave_alt_wu = 0.00390625;
uniform float wave_cell_step = 16.0;
uniform float wave_field = 65536.0;
uniform float wave_scroll = 257.0;
uniform float wave_phase = 76.0;
uniform float wave_shade_max = 32.0;
uniform float wave_shade_min = 1.0;
// fade0's identity row: an unlit terrain vertex renders its albedo at 1.0x.
uniform float fade_identity = 32.0;
uniform float land_shade = 32.0;      // GlobeMesh.LAND_SHADE: land's base fade0 row, no point light

// THE SEA'S COLOUR. Two blues sampled off a level-1 video capture — which is
// to say, one theme's water hand-copied onto all thirty-six. They are kept only
// as the A/B reference (--gfx water=constants) and as the fallback when bigf0
// has not been converted; `water_bigfade` below is the decode.
uniform vec3 water_deep : source_color = vec3(0.055, 0.145, 0.235);
uniform vec3 water_shallow : source_color = vec3(0.125, 0.255, 0.345);
// Take the sea's colour from bigf0's water band instead, exactly as the engine
// does — see bigfade_open_sea_row below. Water is per-THEME in the original:
// theme 'u' (Inferno) has orange sea, and every theme rendered blue until this
// was wired up.
uniform bool water_bigfade = true;
// Set by TerrainMaterial.build for the Ascension stylised sea; read back by
// defines_for to choose TERRAIN_WATER_STYLISED. Unused by the shader itself.
uniform bool water_stylised = false;
// The same for the stylised coast (TERRAIN_COAST_STYLISED).
uniform bool coast_stylised = false;
// ...and for the ground look (TERRAIN_GROUND_FX, Main._apply_ground_look: on
// when any Settings.GROUND_LOOK_KEYS reader is on) and its exploration knobs
// (TERRAIN_GROUND_DEV, on when a `--tu gfx_*` override names one).
uniform bool ground_look = false;
uniform bool ground_look_dev = false;
// ...and for the second ground pass (TERRAIN_GROUND_PLUS and its per-key
// defines): the bits of GroundPlus.KEYS, one per look key that is on.
uniform int ground_plus = 0;
// The middle of UV2.y's three terrain states; must match GlobeMesh.SHORE_CLASS.
uniform float shore_class : hint_range(0.05, 0.5) = 0.25;

// Width of the land/water crossfade, in units of the interpolated land mask.
// The original's shoreline is soft, not a hard polygon edge.
uniform float shore_softness : hint_range(0.0, 1.0) = 0.45;

// Steep faces blend toward stone (OURS): grass on a near-vertical face reads
// as haze rather than rock. Main sets it from Settings.rock_blend: 1.0 for the
// Ascension look, 0.0 for Faithful, whose only steepness term is cliff0.
uniform float cliff_amount : hint_range(0.0, 1.0) = 1.0;
// Cliff faces are near-vertical, and the terrain UV only varies with HORIZONTAL
// grid position — so a wall gets almost no UV change down its height and the
// stone smears into vertical streaks. Triplanar projection fixes it: sample on
// whichever world axis the face actually points along. One cell is very nearly
// one world unit here (radius 20, 128 cells round the equator), so the scale
// matches tiles_per_cell.
uniform bool rock_triplanar = true;
uniform float rock_blend_sharpness : hint_range(1.0, 16.0) = 5.0;
// Matches GlobeMesh.C_CLIFF, the brown the vertex-colour path uses for cliffs.
const vec3 C_CLIFF = vec3(0.34, 0.27, 0.19);

// How the ground gets its COLOUR, as opposed to its grain.
//
// 0 = straight from the texture's own texels.
// 1 = the per-cell colour ramp, modulated by the texture's luminance.
//
// 1 is the default because it is what the original does. Its ground shows the
// SAME swirl pattern in green areas and in tan areas — one texture, tinted per
// cell — and no single pal0-* palette produces both a green grass tile and a
// tan earth tile at once. Rendering raw texels instead gives a monochrome
// world in whichever hue the palette happens to be.
uniform float tint_strength : hint_range(0.0, 1.0) = 1.0;
// Contrast of the texture's grain over the tint. Full strength leaves the
// tile's arc motifs reading as discrete marks; the original's are subtler.
uniform float grain_strength : hint_range(0.0, 2.0) = 0.75;

// --- bigf0: where the tint actually comes FROM ------------------------------
//
// The tint above was reverse-engineered by eye against the playthrough video.
// data/bigf0-<x>.dat is the original's own source for it (decoded 2026-07-29,
// docs/formats/landscape.md): authored art, 256 columns x 1152 rows of palette
// indices, sampled by the engine as
//
//     colour = bigf0[altitude + 140][light]
//
// CORRECTED 2026-07-30 by reading the engine (D3DPopTB.exe), which overturned
// both constants this shader used to carry:
//
//   * The row base for the 3D terrain is **alt + 150** on land and alt + 75 on
//     open sea, clamped to 1022 (0x4be8ea / 0x4be8fc / 0x4be90b). The
//     `alt + 140` this used to apply, clamped at 1151, is the MINIMAP's
//     constant (0x4207e8) — a different renderer entirely.
//   * Flat ground is light **128**, not 64. 64 came from the minimap path's
//     hard-coded column. Sampling it made every surface twice as bright as the
//     engine's, which is why our ground bleached to sand.
//
// The light is per-CELL, computed on the simulation grid from forward altitude
// differences against a fixed sun and bilinearly interpolated across the quad —
// see GlobeMesh.cell_light_at for the formula and its engine addresses. It
// arrives here in COLOR.a.
//
// An earlier revision argued that because the U axis is near-pure brightness we
// could sample one column and let Godot light the result. That is right about
// brightness and wrong about consequence: U IS the engine's shading, so using a
// constant column throws away all of the original's relief and leaves the
// ground flat and pale.
//
// Altitude comes from the vertex's own radius, not a vertex attribute: the
// globe node keeps an identity transform (CLAUDE.md), so |v_local| is
// RADIUS + height and the altitude falls straight out. That also keeps it
// per-FRAGMENT — the vertex-colour path quantises the same ramp to 8 bits per
// channel, which bands a 1012-row gradient into 256 steps.
uniform sampler2D bigfade_tex : source_color, filter_linear, repeat_disable;
uniform bool use_bigfade = false;
uniform float bigfade_cols = 256.0;    // U extent: the light axis
uniform float bigfade_rows = 1152.0;   // V extent: sub-sea rows + altitude
// THE TWO ROW BASES, and the fact that there are two.
//
// The engine adds 0x4b (75) to every cell's altitude, then adds it AGAIN — and
// only then clamps — when the cell's relief byte is non-zero:
//
//     0x4be8ea  add  esi, 0x4b                      ; V = alt + 75
//     0x4be8f1  mov  al, byte ptr [eax + 0xa]       ; relief
//     0x4be8fa  je   0x4be913                       ; zero -> keep 75
//     0x4be8fc  add  dword ptr [esp + 0x20], 0x4b   ; -> 150
//     0x4be90b  mov  dword ptr [esp + 0x20], 0x3fe  ; clamp 1022, this branch only
//
// The relief byte is zero exactly on OPEN SEA (0x44e243: the 3x3 altitude
// maximum is 0), so 75 is the sea's row base and 150 is everything else's. The
// same four sites with the same constants are in the expansion's separate build
// at 0x4d15d3, so this is not one binary's quirk.
//
// bigfade_open_sea_row sat here unread for a session: the water band it points
// at was never sampled, and the sea came from water_deep/water_shallow above —
// two blues hand-picked off a level-1 capture, painted onto all 36 themes.
uniform float bigfade_sea_row = 150.0;   // land row base, 0x4be8fc
uniform float bigfade_open_sea_row = 75.0;  // open sea only, 0x4be8ea
uniform float bigfade_row_clamp = 1022.0;   // 0x3fe at 0x4be90b (NOT 1151)
// < 0 means "use the per-cell light in COLOR.a". A value >= 0 pins the column,
// which is how --gfx ground_light reproduces the old render for comparison.
uniform float bigfade_flat_u = -1.0;
// How much of the shading comes from the engine rather than from Godot's
// lights. 1 = the terrain is UNLIT, which is what the engine does and is now
// the only setting anything ships with; below 1 hands a share back to Godot,
// which shades an already-shaded value twice and exists only for the A/B.
uniform float engine_shading : hint_range(0.0, 1.0) = 1.0;
uniform float bigfade_max_alt = 1024.0;
// Rows of bigf0 per unit of LEVEL-FILE altitude. The engine indexes bigf0 with
// the int16 at cell+4, which the level loader (0x484bd1) copies 1:1 from the
// file's uint16 altitude block (docs/formats/landscape.md "THE FULL 3D
// LOOKUP"), so 1.0 is exact; kept as a uniform for A/B only.
uniform float bigfade_alt_scale : hint_range(0.25, 8.0) = 1.0;
// RADIUS and HEIGHT_SCALE from GlobeMesh, forwarded so the mapping from world
// height back to Populous altitude lives in one place.
uniform float globe_radius = 20.0;
uniform float globe_height = 3.0;
// Rows averaged along V. The art is DITHERED down the altitude axis — theme 0's
// flat column changes 466 times over its 1012 land rows, alternating between
// two or three neighbouring palette entries to fake shades 8-bit could not
// hold. Reading one row reproduces that dither faithfully and, at 720p on
// smooth terrain, isolated rows become hairline contours: theme 0's altitude
// 945 is a lone bright yellow-green (156,159,65) and draws a lime line round
// the mountain. Low-passing V is how a dithered signal is correctly
// reconstructed at higher resolution — the same lesson as the ground tiles'
// bilinear filtering — so it is the "enhanced" reading, with 1 tap left as the
// literal one. Odd values only; the taps are centred on the altitude's row.
uniform int bigfade_taps : hint_range(1, 9) = 1;
// Options > Direct3D > Filtering = OFF (Settings.filtering, [0x5d54c8]).
// D3DPopTB.exe's draw-command flush (0x47d7ca) sets TEXTUREMAG and TEXTUREMIN
// (render states 0x11/0x12) to NEAREST (1) for a command carrying bit 0x20,
// else LINEAR (2) -- never a mip filter -- and Filtering Off forces that bit on
// every command (0x4c5a10 -> [0x5d56e8] |= 0x20, 0x5171ab). popTB.exe's
// software rasteriser has no such flag and always point-samples. So `true`
// here is the literal, mip-less, unblended reading of the built ground tile:
// every lookup lands on one texel (bigf0 on an integer column and row, the
// disp0 lattice on its nearest point, the BL320/rock tiles by texelFetch) and
// the fade back to the filter-first path under minification is switched off,
// since the engine has none. Driven live by Main._apply_option("filtering");
// a plain uniform, so toggling it never recompiles the shader.
uniform bool tex_point = false;
// disp0, the original's ground grain. NOT source_color: it is a signed value
// field stored +128 biased, not a colour, so it must not be sRGB-decoded.
// filter_linear_mipmap_ANISOTROPIC, like the ground tiles above and for the same
// reason: disp0 is sampled across a SURFACE, and on a globe that surface is
// nearly always seen at a grazing angle. Sampled without mipmaps it aliases into
// a crunchy high-frequency shimmer, which is the opposite of the original's
// blended look (feedback: "the game looks more blended and smooth, and the tiles are
// more visible on ours"). It is NOT a lookup table like bigfade_tex — that one
// is indexed at a computed coordinate and correctly has no mipmaps.
uniform sampler2D disp_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool use_disp = false;
uniform float disp_strength : hint_range(0.0, 2.0) = 1.0;
// Samples per cell of disp0. 16 is the ENGINE's lattice at Landscape Detail
// Low (the compiled default): its inline tile builder copies every OTHER texel
// of the 32 a cell spans (`addl $0x2, %edi` at 0x4beba0). Landscape Detail
// High (Options menu, bit 0x80000000 of 0x895da4) runs FUN_004bf860 instead,
// which reads every texel: 32. Settings.disp_lattice() picks; --gfx
// ground_lattice=<n> still forces a value.
uniform float disp_lattice = 16.0;
uniform bool use_disp_recon = true;

// --- cliff0, the ground's THIRD stage ---------------------------------------
//
// The engine finishes every ground texel by remapping bigf0's palette INDEX
// through a second table before the palette resolves it:
//
//     out = cliff0[(cell+0xA bilerped across the tile) >> 2][ bigf0[row][col] ]
//
// (0x4bec94 in D3DPopTB.exe, and the same three instructions end all eight of
// its tile-builder variants: `sar acc,0x12` — a 16.16 value >> 18 is the byte
// >> 2 — then `shl 7` and an index add.)
//
// `cell+0xA` is one byte with two tenants, which is why the table looks like
// two tables stacked:
//   0..127  LOCAL RELIEF, clamp((max-min of the 3x3 altitudes) >> 3, 1, 127),
//           0 at open sea (0x44e26e) -> cliff rows 0..31, the CLIFF half:
//           identity on gentle ground, darker and rockier as it steepens.
//   128..255 BURN INTENSITY from the fire system (0x513550) -> rows 32..63,
//           the charring and lava ramp. Our sim has no fire yet, so nothing
//           drives that half; the shader would render it correctly if it did.
//
// Two things make this cheap and safe to bolt on:
//  * ROW 0 IS THE EXACT IDENTITY RAMP in all 36 themes, so flat ground is
//    untouched — and the `crow < 0.5` branch below keeps it on the byte-for-byte
//    same code path it was on before cliff0 existed. tools/verify_ground_colour.sh
//    must therefore still pass unchanged, and that is the point.
//  * the remap is on an INDEX, so it has to happen before the palette. That is
//    why bigfade_<x>.png carries bigf0's index in its alpha channel and is bound
//    a second time here with filter_NEAREST: interpolating a palette index is
//    meaningless, so this tap must not be filtered.
uniform sampler2D bigfade_idx : filter_nearest, repeat_disable;
// cliff_<x>.png: 128 wide (bigf0 index) x 64 tall (cliff row), already resolved
// through the theme palette by tools/convert_cliff.py. Nearest for the same
// reason — its rows are separate remaps, not a gradient between them.
uniform sampler2D cliff_tex : source_color, filter_nearest, repeat_disable;
// The per-cell relief byte as a 128x128 field, one texel per SIM CELL.
// filter_linear and sampled at (UV + 0.5)/128 so that UV = x lands exactly on
// texel x: that makes the hardware's bilinear the engine's own bilerp across the
// cell's four corners, which is what its 16.16 accumulator computes per texel.
uniform sampler2D relief_tex : filter_linear, repeat_enable;
uniform bool use_cliff = false;
uniform float cliff_cols = 128.0;
uniform float cliff_rows = 64.0;
uniform float relief_size = 128.0;
uniform float cliff_shift = 4.0;    // 2^CLIFF_SHIFT; row = relief / this

// FOOTSTEPS — the wear walkers leave (render/Footprints.gd,
// docs/formats/footprints.md). The engine's tile builder counts each cell's
// footprint points into a 16x16 (low detail) or 32x32 (high) grid, +3 a point
// up to 12, and remaps every tile texel through fade0 row 32 + that level
// (FUN_004be330 `[0x970ae0 + level*256 + texel]`, 0x970ae0 = fade0 row 32).
// Rows above 32 brighten, so worn ground is PALER.
//
// foot_tex holds those LEVELS, one R8 layer per 16x16-cell block (8 x 8
// layers), texel (x, y) of the world at foot_lattice texels per cell, in the
// ENGINE's frame — a point at engine x lands in texel floor(x * lattice / 512).
// The terrain's own coordinate (UV, the altitude point index) IS the engine's
// frame since the chunks were moved half a cell into it (GlobeMesh.CELL_SHIFT:
// UV u is drawn at engine x = 512 u), so u maps to texel floor(u * lattice) and
// the marks sit under the feet that made them (a foot at grid g stands at
// engine x = 512 g + 256).
//
// The level is applied as the engine applies it, to the palette INDEX: bigf0's
// index (bigfade_idx alpha), through cliff0 when that is on (cliff_idx alpha),
// then fade_tex = pal0[fade0[row][index]] (tools/convert_landscape.py).
uniform highp sampler2DArray foot_tex : filter_nearest, repeat_disable;
uniform bool use_foot = false;
uniform float foot_lattice = 16.0;
uniform sampler2D fade_tex : source_color, filter_nearest, repeat_disable;
uniform sampler2D cliff_idx : filter_nearest, repeat_disable;

// THE DYNAMIC LIGHT FIELD, the land branch's own shade source. One texel per
// SIM CELL holding `word[cell+8] >> 10` in 0..31 (sim/DynamicLights.gd), added
// to fade0's identity row by the vertex stage exactly as 0x46cd38 does. Same
// sampling convention as relief_tex above, for the same reason: at a cell
// corner it is that cell's value, between corners it is the engine's Gouraud
// interpolation of the two. Zero everywhere with no light in range, which is
// the identity and is what ordinary ground has always drawn.
uniform sampler2D dyn_light_tex : filter_linear, repeat_enable;
uniform bool use_dyn_light = false;
uniform float dyn_light_size = 128.0;
// OURS (Settings.fire_light "smooth"): the texel is the eased level times 8.
uniform bool dyn_light_smooth = false;

// FOG OF WAR (sim/World.gd `explored`, docs/engine/decodes/visibility.md
// §4.1). The engine's tile composer for a fog level (FUN_004c0ec0) gives each
// cell corner a fog value 32 if that cell is explored, else 0, interpolates it
// bilinearly across the cell and remaps every texel through fade0 row
// floor(fog) — row 32 the identity, row 0 the darkest. fog_tex holds the 0/32
// per corner, sampled in the vertex stage exactly like dyn_light_tex (a corner
// is its cell's value, between corners the Gouraud blend); the fragment
// applies the row as the same brightness curve v_shade uses. `use_fog` is the
// switch TerrainMaterial.defines_for reads to compile this in (TERRAIN_FOG);
// a level without fog compiles none of it.
uniform bool use_fog = false;
#ifdef TERRAIN_FOG
uniform sampler2D fog_tex : filter_linear, repeat_enable;
uniform float fog_size = 128.0;
varying float v_fog;
#endif

#ifdef TERRAIN_LAVA
// alavaa as an RGBA8 image: alpha = AL0 block-15 opacity (b & 15) / 15.
uniform sampler2D lava_tex : filter_linear, repeat_disable;
uniform bool use_lava = false;
uniform float lava_turn = 0.0;      // input-turn counter, low 6 bits
const float LAVA_BURN_MIN = 170.0;  // quad flag 0x40000: any corner burn > 0xAA

// Per-vertex swim, 16.16 texels in the engine: 8 * SIN[(256 cx + 32 T) & 0x7ff].
vec2 lava_wobble(float cx, float cy, float t) {
	float a = 6.2831853 * (cx / 8.0 + t / 64.0);
	float b = 6.2831853 * (cy / 8.0 + t / 64.0);
	return vec2(8.0 * sin(a), 8.0 * cos(b));
}

ivec2 lava_wrap(ivec2 p) {
	return ivec2(p.x & 127, p.y & 127);
}

// Opacity of the black crust at a fragment (0 where the quad is not flagged).
float lava_alpha(vec2 cell_uv) {
	if (!use_lava || !use_cliff) {
		return 0.0;
	}
	vec2 g = mod(cell_uv, 128.0);
	vec2 c = floor(g);
	vec2 f = g - c;
	ivec2 ci = ivec2(c);
	float b0 = texelFetch(relief_tex, lava_wrap(ci), 0).r;
	float b1 = texelFetch(relief_tex, lava_wrap(ci + ivec2(1, 0)), 0).r;
	float b2 = texelFetch(relief_tex, lava_wrap(ci + ivec2(0, 1)), 0).r;
	float b3 = texelFetch(relief_tex, lava_wrap(ci + ivec2(1, 1)), 0).r;
	if (max(max(b0, b1), max(b2, b3)) * 255.0 <= LAVA_BURN_MIN + 0.5) {
		return 0.0;
	}
	float t = mod(lava_turn, 64.0);
	float ph = mod(t, 8.0);
	vec2 origin = vec2(128.0 * mod(ph, 2.0), 128.0 * floor(ph * 0.5));
	vec2 w0 = lava_wobble(c.x, c.y, t);
	vec2 w1 = lava_wobble(c.x + 1.0, c.y + 1.0, t);
	vec2 tx = vec2(32.0 * mod(c.x, 2.0), 32.0 * mod(c.y, 2.0)) + 32.0 + 32.0 * f
		+ vec2(mix(w0.x, w1.x, f.x), mix(w0.y, w1.y, f.y));
	return texture(lava_tex, (origin + tx) / vec2(256.0, 512.0)).a;
}
#endif

// --- Enhancements (toggles; every one of these is ours, not the original) ---
// One tile repeating once per cell is exactly what 1998 did — but the original
// ran at ~320x240 with bilinear filtering, and that blur was doing aesthetic
// work: the tile read as soft mottling, not as a stamp. Sharp, at 720p, the
// same texels read as a regular grid of identical motifs.
//
// So: rotate/mirror each cell's tile by a hash of its grid coordinate, one of
// the 8 symmetries of the square. Not one texel is invented — the same art is
// laid down in a different orientation per cell, which kills the grid. Costs
// nothing, and the tiles are not seamless with each other anyway, so nothing
// is lost at the joins.
uniform bool detail_vary = true;

// Better still: hex-lattice STOCHASTIC sampling (Heitz & Neyret). Three taps at
// randomised offsets, blended over a triangular lattice, so the art appears at
// irregular positions with no lattice at all. The per-cell symmetry above only
// reorients a grid that is still a grid; this removes it. Six texture fetches.
//
// Blending three samples averages their variance away, which would mute the
// grain, so the deviation from the tile's mean is renormalised by 1/|w|.
uniform bool detail_stochastic = true;

// Per-pixel normal derived from the texture's own luminance gradient, so the
// ground catches the light instead of reading as a flat decal.
// Keep this gentle. The ground art has concentric arcs in its corners that
// join into rings across a cell; a strong bump embosses those into obvious 3D
// donuts, which is nothing like the original's soft ground.
uniform bool detail_bump = true;
uniform float bump_strength : hint_range(0.0, 4.0) = 0.55;

// Only reaches anything on the vertex-colour RAMP fallback, which is the one
// terrain path Godot's lights still touch. The engine-coloured path is unlit
// (see the ALBEDO/EMISSION split at the end of fragment()).
uniform float land_roughness : hint_range(0.0, 1.0) = 0.95;

// --- The FLAT world and the original's curvature -----------------------------
//
// flat_world switches this shader from the sphere projection to the original's
// own model: a flat world of square cells (1 cell = 1 wu, altitude 1024 = 4 wu)
// whose "curvature" is a per-view drawing trick. Decoded byte-level from
// D3DPopTB.exe 0x46de00 / popTB.exe 0x46ea30 (2026-08-02): the drop is
// measured in the ROTATED view frame about the sea-level focus —
//   x_v = right component (no altitude term)
//   z_v = cos(pitch)*along - sin(pitch)*altitude
//   drop = curve_k * (x_v^2 + z_v^2),   curve_k = K / 2^22 wu per wu^2
// — and is subtracted along VIEW-UP, not world-up. K per zoom view and
// resolution mode from gamedata/camera.json; 0 must give a truly flat world,
// and does, because the term vanishes rather than being toggled.
//
// The drop happens in the VERTEX stage on the world-space position, because
// flat chunks are chunk-local meshes positioned by their instance transform
// (the toroidal rebase moves them). v_local keeps the PRE-drop position: the
// altitude the colour tables index by is the terrain's real height, not the
// drawn one. Main applies the SAME formula in GDScript to everything standing
// on the ground (units, buildings, effects), or they would float at screen
// edges — the engine curves everything it draws.
uniform bool flat_world = false;
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);  // world-xz screen-right
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);   // world-xz horizontal look dir
uniform float curve_sinp = 0.0;               // sin/cos of look-down pitch
uniform float curve_cosp = 1.0;

// The engine's per-view drawn REGION (D3DPopTB.exe 0x46e450/0x46e510):
// terrain tiles exist only inside a camera-rotated trapezoid (default view)
// or circle (other views) around the focus; the dropped far edge IS the
// planet's rim. Fragments of cells outside are discarded — per whole CELL,
// so the rim pops tile-by-tile as the camera turns, like the original.
// Zoom transitions blend the signed distance of the eased-from (a) and
// target (b) shapes by the camera's own ease t, so the rim grows smoothly
// the way the engine's per-step span rebuild does. Quad shapes pack
// (near z, far z, near half-width, far half-width) cells along/across the
// look; circles put the radius in p.x.
uniform bool region_on = false;
uniform float region_t = 1.0;
uniform bool region_a_quad = false;
uniform vec4 region_a_p = vec4(25.0, 0.0, 0.0, 0.0);
uniform bool region_b_quad = false;
uniform vec4 region_b_p = vec4(25.0, 0.0, 0.0, 0.0);

// THE GROUND MARKERS — a building being placed, a planned site (and the drag
// region, with --gfx drag_region=cells): FUN_00474ba0's marching-squares
// wash, one piece per cell. Decoded in
// docs/formats/ground-markers.md; render/GroundMarkers.gd runs the engine's
// case selection and fills `marker_cells` (one texel per cell: R the piece's
// layer in the strip, G its quarter turn, B 1 for the blocked red, A drawn).
// The piece is an ALPHA MASK (BL320's AL0-coded tiles, low nibble = opacity,
// converted to marker_alpha.png) in the theme's AL0 near-white, `marker_rgb`.
// The engine draws it as a translucent copy of the cell's ground triangles,
// UVs inset half a texel (0x46a7e7), alpha-blended in the 8-bit frame buffer —
// so the blend is done here in sRGB on the ground's own colour, after the
// engine shade. Godot's linear-light blend of the same alpha would come out
// far brighter. The original's textures carry no mip levels (dwFlags 0x1007 at
// FUN_0042f4f0: no DDSD_MIPMAPCOUNT), hence filter_linear.
uniform bool marker_on = false;
uniform sampler2D marker_cells : filter_nearest, repeat_enable;
uniform sampler2D marker_sheet : filter_linear, repeat_disable;
uniform float marker_layers = 21.0;
uniform vec3 marker_rgb = vec3(0.898, 0.863, 0.839);   // (229,220,214), AL0 block 2

// THE DRAG-SELECT BAND (docs/formats/ground-markers.md section 12; geometry
// sim/DragBand.gd, decoded from D3DPopTB.exe 0x422fc0 and 0x4440a0): a
// camera-aligned ROTATED rectangle on the ground, from the pressed point to the
// pointer. The engine cuts that rectangle along the terrain's grid lines and
// diagonals into triangles so it follows the ground (ported:
// sim/DragBandMesh.gd, drawn by render/DragBandFill.gd under drag_fill
// "mesh"); evaluating it per fragment on the ground's own grid coordinates,
// as here, is the limit of that cut (drag_fill "shader").
// `drag_o` is the anchor corner p0 in grid coordinates, `drag_e1` / `drag_e3`
// the edge vectors p1 - p0 and p3 - p0 (grid units, unwrapped), so a
// fragment's band-frame distances along each edge are what the engine keeps in
// each vertex (+0x14 / +0x1c, 0x424eb0).
//
// THE EDGE LAYER (DECODED 2026-10-22, ground-markers.md section 12.8; display-
// list opcode 0x1c, built by 0x423bbe..0x423e5a and drawn by the executor's
// arm 0x46b745, run in Unicorn): the fill is its plain tile-15 piece (opacity
// 5..7/15 = the 0.40 measured) at full strength up to the rectangle's edge,
// and OUTSIDE it the engine adds, in SCREEN space, a strip K = 8 pixels deep
// (float 0x58f484) along each side - extruded straight down / left / up /
// right, never perpendicular to a slanted side - on BL320 tile 23 from its
// middle row (v 0.5, at the edge) to its bottom row (v 1, transparent), and a
// K x K square at each corner on tile 31 (u along one axis, v 0.5..1 along the
// other, the axis pair turning with the corner: `drag_corner_ax`). White,
// unmodulated, block-2 colour like the fill. `drag_edge` = 0 is the engine's
// other branch: a band with a side of 32 units or less draws the plain fill
// only, no edge layer (0x4232aa). `drag_k_px` is K in RENDER pixels.
uniform bool drag_on = false;
uniform vec2 drag_o = vec2(0.0);
uniform vec2 drag_e1 = vec2(0.0);
uniform vec2 drag_e3 = vec2(0.0);
uniform float drag_k_px = 8.0;
uniform float drag_edge_layer = 19.0;    // tile 23's layer in marker_sheet
uniform float drag_corner_layer = 20.0;  // tile 31's
// Per corner p0..p3: 1 when its square's u runs along screen x (the upper-left
// and lower-right corners on screen), 0 when along y - Main, from the projected
// corners (0x46b8c8..0x46b9d2: the four corner cases).
uniform vec4 drag_corner_ax = vec4(0.0);
uniform bool drag_edge = true;
// false when Settings.drag_fill is "mesh": render/DragBandFill.gd draws the
// interior from the engine's own cut mesh instead (ground-markers.md 12.10).
uniform bool drag_fill = true;
uniform float marker_fill_layer = 8.0;   // tile 15's layer in marker_sheet

// OURS (Ascension, Settings.drag_style "glow"; docs/ascension/README.md "Drag
// select"): the same band dressed as light. 0 = the engine's fill and edge
// layer above, untouched. 1 = a pool of light feathered past the edge (no
// outline, like the original) and a glow on
// the ground under each follower the band would take (`drag_caught`, grid
// coordinates, set once per turn by Main._drag_glow_caught). Sizes are 720p
// pixels times `drag_px_scale`, so the rim holds its proportion at any window.
uniform int drag_style = 0;
uniform vec3 drag_tribe = vec3(0.0844, 0.2664, 1.0);   // linear
uniform float drag_px_scale = 1.0;
uniform vec2 drag_caught[48];
uniform int drag_caught_n = 0;

// The piece's own 0..1 coordinates for a cell-local (a = +x, b = +y) under
// quarter turn r — PlacementMarker.corner_uv, whose chirality came off the art.
vec2 marker_piece_uv(int r, vec2 ab) {
	if (r == 1) return vec2(ab.y, ab.x);
	if (r == 2) return vec2(1.0 - ab.x, ab.y);
	if (r == 3) return vec2(1.0 - ab.y, 1.0 - ab.x);
	return vec2(ab.x, 1.0 - ab.y);
}

// One marker_sheet tile, sampled at its own (u, v) with the half-texel inset
// the fill uses (the strip has no gutter between layers).
float marker_tile_a(float layer, vec2 uv) {
	vec2 q = (0.5 + clamp(uv, 0.0, 1.0) * 31.0) / 32.0;
	return texture(marker_sheet, vec2(q.x, (layer + q.y) / marker_layers)).a;
}

// The drag band's edge layer at a fragment OUTSIDE the rectangle (s, t band
// coordinates, l1 / l3 the side lengths, jx / jy the band change per screen
// pixel in x and y). Each side strip is the side swept K pixels along the
// screen axis its line moves along least - the engine's straight
// down/left/up/right extrusion - and each corner square is the K x K block
// beyond the corner on screen. The strip's u runs 0..1 per mesh segment in
// the engine; here per grid cell along the side (tile 23 is flat along u
// below its row 19, so only the first 1.5 px see the difference).
float drag_edge_alpha(float s, float t, float l1, float l3, vec2 jx, vec2 jy) {
	float k = max(drag_k_px, 1e-3);
	float best = 0.0;
	// The four sides: the s-lines (s = 0, l1) and the t-lines (t = 0, l3).
	for (int i = 0; i < 4; i++) {
		bool on_s = i < 2;
		bool at_far = (i == 1) || (i == 3);
		float lv = at_far ? (on_s ? l1 : l3) : 0.0;
		float a = on_s ? s : t;            // the coordinate the line fixes
		float o = on_s ? t : s;            // ...and the one along it
		float lo = on_s ? l3 : l1;
		bool out_side = at_far ? (a > lv) : (a < 0.0);
		if (!out_side) {
			continue;
		}
		float ax_ = on_s ? jx.x : jx.y;    // d a / d x
		float ay_ = on_s ? jy.x : jy.y;    // d a / d y
		float ox_ = on_s ? jx.y : jx.x;
		float oy_ = on_s ? jy.y : jy.x;
		// extrude along x when the line's coordinate changes most with x
		bool ex = abs(ax_) >= abs(ay_);
		float da = ex ? ax_ : ay_;
		float dob = ex ? ox_ : oy_;
		if (abs(da) < 1e-9) {
			continue;
		}
		float p = (a - lv) / da;           // signed pixels back to the line
		float pp = abs(p);
		if (pp > k) {
			continue;
		}
		float osrc = o - p * dob;          // where on the line it came from
		if (osrc < 0.0 || osrc > lo) {
			continue;
		}
		float v = 0.5 + 0.5 * pp / k;
		best = max(best, marker_tile_a(drag_edge_layer, vec2(fract(osrc), v)));
	}
	// The four corner squares.
	float det = jx.x * jy.y - jy.x * jx.y;
	if (abs(det) > 1e-12) {
		for (int c = 0; c < 4; c++) {
			bool cs = (c == 1) || (c == 2);
			bool ct = (c == 2) || (c == 3);
			vec2 cc = vec2(cs ? l1 : 0.0, ct ? l3 : 0.0);
			// screen offset (pixels) from the corner, and toward the centre
			vec2 d = vec2(s, t) - cc;
			vec2 o = vec2(jy.y * d.x - jy.x * d.y, -jx.y * d.x + jx.x * d.y) / det;
			vec2 dc = vec2(0.5 * l1, 0.5 * l3) - cc;
			vec2 oc = vec2(jy.y * dc.x - jy.x * dc.y, -jx.y * dc.x + jx.x * dc.y) / det;
			if (o.x * oc.x > 0.0 || o.y * oc.y > 0.0) {
				continue;                  // not beyond the corner on screen
			}
			vec2 ao = abs(o) / k;
			if (ao.x > 1.0 || ao.y > 1.0) {
				continue;
			}
			vec2 uv = (drag_corner_ax[c] > 0.5) ? vec2(ao.x, 0.5 + 0.5 * ao.y)
				: vec2(ao.y, 0.5 + 0.5 * ao.x);
			best = max(best, marker_tile_a(drag_corner_layer, uv));
		}
	}
	return best;
}

// Screen blend toward `c` by `a` (linear light): brightens without clipping.
vec3 drag_screen(vec3 dst, vec3 c, float a) {
	return 1.0 - (1.0 - dst) * (1.0 - clamp(c * a, 0.0, 1.0));
}

// drag_style 1. s, t: band coordinates; l1, l3: side lengths; jx, jy: band
// change per screen pixel in x and y; uv: the ground's grid coordinate.
vec3 drag_glow(vec3 surface, float s, float t, float l1, float l3, vec2 jx, vec2 jy, vec2 uv) {
	float S = max(drag_px_scale, 0.25);
	vec2 hs = 0.5 * vec2(l1, l3);
	vec2 p = vec2(s, t) - hs;
	vec2 q = abs(p) - hs;
	float sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
	// The SDF's gradient in band space, then in screen pixels: an exact
	// screen-space distance to the rectangle at any slant.
	vec2 g;
	if (q.x > 0.0 || q.y > 0.0) {
		g = normalize(max(q, 0.0)) * sign(p);
	} else {
		g = (q.x > q.y) ? vec2(sign(p.x), 0.0) : vec2(0.0, sign(p.y));
	}
	vec2 gp = vec2(dot(g, jx), dot(g, jy));
	float spx = sd / max(length(gp), 1e-6);      // signed pixels, < 0 inside
	float pulse = 0.88 + 0.12 * sin(TIME * 3.6);
	// The pool: brightest in the middle, feathered over ~14 px past the rim.
	vec2 rn = p / max(hs, vec2(1e-3));
	float r2 = clamp(dot(rn, rn) * 0.5, 0.0, 1.0);
	float shimmer = 0.92 + 0.08 * sin(uv.x * 2.3 + TIME * 0.8) * sin(uv.y * 1.9 - TIME * 0.6);
	float pool = (0.30 - 0.14 * r2) * shimmer * (1.0 - smoothstep(-6.0 * S, 14.0 * S, spx));
	vec3 warm = vec3(1.0, 0.92, 0.78);
	surface = drag_screen(surface, mix(warm, drag_tribe, 0.18), pool);
	// No rim (2026-11-22): the original's band has no coloured outline, only
	// its fill fading out at the edge, which the pool's feather above already
	// gives. The caught markers keep the tribe tint.
	vec3 rim_col = mix(drag_tribe, vec3(1.0), 0.55);
	// The caught: a soft disc and a thin ring under each follower.
	if (spx < 12.0 * S) {
		for (int i = 0; i < 48; i++) {
			if (i >= drag_caught_n) {
				break;
			}
			vec2 d = uv - drag_caught[i];
			d -= 128.0 * floor(d / 128.0 + 0.5);
			float r = length(d);
			if (r > 0.9) {
				continue;
			}
			float disc = exp(-pow(r / 0.32, 2.0));
			float ring = exp(-pow((r - 0.42) / 0.05, 2.0));
			surface = drag_screen(surface, rim_col, (disc * 0.55 + ring * 0.6) * pulse);
		}
	}
	return surface;
}

vec3 linear_to_srgb(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055,
		step(vec3(0.0031308), c));
}

// Model-space position and normal. On the sphere the globe node keeps an
// identity transform (see CLAUDE.md), so model space is world space and
// normalize(v_local) is the outward radial direction. On the flat world
// v_local is chunk-local with +Y up, and "up" is simply +Y.
varying vec3 v_local;
varying vec3 v_lnormal;
varying vec2 v_wxz;   // pre-drop world xz, for the per-cell region test
// The engine's per-vertex fade0 row. 32 (the identity) on land, 16..32 on the
// sea, Gouraud-interpolated between — which is exactly what a varying is.
varying float v_shade;
#ifdef TERRAIN_VFX_LIGHTS
#include "res://render/vfx_lights.gdshaderinc"
// The VFX light field at this vertex (linear rgb, signed). Vertex stage only.
varying vec3 v_vfx;
#endif


// One entry of watdisp, addressed as the engine does: a flat array of 65,536
// bytes, laid out in the PNG so that entry i is pixel (i & 255, i >> 8).
float watdisp_at(float i) {
	float q = mod(i, wave_field);
	vec2 t = vec2(mod(q, 256.0), floor(q / 256.0));
	return texture(water_disp, (t + 0.5) / 256.0).r * 255.0;
}


// `s = a + b` for one INTEGER cell.
float wave_sum_cell(vec2 c) {
	float idx = wave_cell_step * (256.0 * c.y + c.x);
	float t = wave_scroll * water_turn;
	return watdisp_at(idx + t) + watdisp_at(idx - t + wave_phase);
}


// `s` at a grid position that need not be a cell corner.
//
// The engine builds ONE vertex per corner and its rasteriser interpolates
// between them; our mesh subdivides each cell (GlobeMesh.SUBDIV), so the extra
// vertices have to land on that same interpolated surface or they would sample
// the field at a stride the original never uses and double the wave's spatial
// frequency. Hence the bilerp of the four corners rather than evaluating the
// index formula at a fractional coordinate: at a corner this is the engine's
// own value exactly, and between corners it is the engine's own interpolant.
float wave_sum(vec2 g) {
	vec2 b = floor(g + 1e-3);
	vec2 f = clamp(g - b, 0.0, 1.0);
	// Cell coordinates wrap: the world is a 128x128 torus, and the engine's
	// index is built from a cell INDEX whose x is `i & 0x7f`.
	vec2 c0 = mod(b, 128.0);
	vec2 c1 = mod(b + 1.0, 128.0);
	float s00 = wave_sum_cell(vec2(c0.x, c0.y));
	float s10 = wave_sum_cell(vec2(c1.x, c0.y));
	float s01 = wave_sum_cell(vec2(c0.x, c1.y));
	float s11 = wave_sum_cell(vec2(c1.x, c1.y));
	return mix(mix(s00, s10, f.x), mix(s01, s11, f.x), f.y);
}


#if defined(TERRAIN_WATER_STYLISED) || defined(TERRAIN_COAST_STYLISED) || defined(TERRAIN_GROUND_FX)
#include "res://render/sea_field.gdshaderinc"
#endif
#ifdef TERRAIN_GROUND_FX
#include "res://render/ground_fx.gdshaderinc"
#endif
#ifdef TERRAIN_GROUND_PLUS
#include "res://render/ground_plus.gdshaderinc"
#endif
#ifdef TERRAIN_WATER_STYLISED
#include "res://render/water_stylised.gdshaderinc"
#ifdef TERRAIN_SEA_LIGHT
#include "res://render/sea_light.gdshaderinc"
#endif
#endif
#ifdef TERRAIN_COAST_STYLISED
#include "res://render/coast_stylised.gdshaderinc"
#endif
#ifdef TERRAIN_SHORE_SURF
#include "res://render/shore_surf.gdshaderinc"
#endif


void vertex() {
	v_local = VERTEX;
	v_lnormal = NORMAL;
	v_wxz = vec2(0.0);
	// Land: shade = (word[cell+8] >> 10) + 0x20 (0x46cd38). That word's top six
	// bits are the engine's dynamic point-light accumulator, saturating at 31,
	// so this spans fade0 rows 32..63 — 1.0x to 3.86x. sim/DynamicLights.gd
	// writes it; with no light in range the texture is 0 and this is the
	// identity, which is what unlit ground has always drawn.
	v_shade = land_shade;
	if (use_dyn_light) {
		float dl = texture(dyn_light_tex, (UV + 0.5) / dyn_light_size).r * 255.0;
		v_shade += dyn_light_smooth ? dl / 8.0 : floor(dl + 0.5);
	}
#ifdef TERRAIN_FOG
	v_fog = texture(fog_tex, (UV + 0.5) / fog_size).r * 255.0;
#endif
#ifdef TERRAIN_VFX_LIGHTS
	v_vfx = vfx_ground(UV);
#endif

	// THE SEA. A water vertex's height is not its altitude (which is 0): the
	// engine replaces it with the wave.
	//
	// WHICH vertices, decoded from the vertex builder (D3DPopTB FUN_0046cb90,
	// predicate FUN_0046cfc0; popTB twins FUN_0046dc10/FUN_0046e040): a vertex
	// waves iff its own cell is OPEN SEA. The predicate reads the cell's coast
	// TYPE nibble (cell+0xC & 0xf) through a 14-byte-stride property table at
	// 0x5aa328, and the nibble itself is written in the terrain-update pass
	// (FUN_0044df40) from table 0x5aa318 indexed by which of the quad's four
	// corner cells have relief (cell+0xA) == 0 — and relief is 0 exactly when
	// the 3x3 neighbourhood's max altitude is 0. All 16 corner masks collapse
	// to: wave <=> relief == 0 <=> UV2.y's class 0 (open sea). SHORE water —
	// at sea level but within one cell of land — takes the LAND branch: height
	// = its real altitude (0), shade = the identity. So the wave, height and
	// ripple shade both, always dies one full cell before the beach.
	//
	// `wet` is therefore 1 only at class 0, already 0 at SHORE_CLASS, and the
	// bilerped UV2.y ramps it across the one open-sea -> shore quad — the same
	// interpolant the engine's rasteriser draws between a waved vertex and a
	// flat one. v_local is deliberately left at the PRE-wave position: the
	// colour tables index by the cell's real altitude, and for sea that is 0.
#ifdef TERRAIN_WATER_STYLISED
	// The stylised sea's smooth wave: `s` at this turn and the next, unfloored,
	// handed to the fragment (see water_stylised.gdshaderinc, layer 3).
	v_wave_s = vec2(0.0);
	if (water_wave && !wave_exact_px) {
		v_wave_s.x = sea_wave_sum(UV, water_turn);
		v_wave_s.y = wave_smooth_time
			? sea_wave_sum(UV, mod(water_turn + 1.0, 256.0)) : v_wave_s.x;
	}
#endif
	if (water_wave) {
		float wet = 1.0 - clamp(UV2.y / max(shore_class, 1e-3), 0.0, 1.0);
		if (wet > 0.0) {
			float s = wave_sum(UV);
			vec3 up_l = flat_world ? vec3(0.0, 1.0, 0.0) : normalize(VERTEX);
			VERTEX += up_l * (floor(s / 8.0) * wave_alt_wu * wet);
			float shine = clamp(floor(s / 16.0) + 16.0,
				wave_shade_min, wave_shade_max);
			// Mixing against v_shade, not fade_identity, so a lit vertex on
			// the open-sea -> shore quad keeps its land shade at wet = 0.
			// Identical wherever nothing is lit, since v_shade IS the
			// identity there.
#ifdef TERRAIN_WATER_STYLISED
			// Smooth wave: the fragment evaluates the shade itself
			// (sea_wave_shine); the vertex keeps only the height.
			if (!wave_per_pixel) {
				v_shade = mix(v_shade, shine, wet);
			}
#else
			v_shade = mix(v_shade, shine, wet);
#endif
		}
	}

	if (flat_world && sea_sink > 0.0 && v_local.y <= 0.0) {
		float sd = texture(sink_dist_tex, (UV + 0.5) / 128.0).r * 255.0 / 16.0;
		VERTEX.y -= sea_sink_min
			+ sea_sink * pow(clamp((sd - 0.5) / sea_sink_ramp, 0.0, 1.0), 0.7);
	}

	if (flat_world) {
		vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		v_wxz = wpos.xz;
		vec2 d = wpos.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * wpos.y;
		float drop = curve_k * (xv * xv + zv * zv);
		// Subtract along view-up (leans toward the look direction when the
		// camera pitches down), exactly as the engine drops y_view.
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
	}
#ifdef TERRAIN_SHADOW_PASS
	// A hair toward the eye, along the sight line: wins the depth test against
	// the ground it lies on without moving on screen.
	vec3 eye_l = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
	VERTEX += normalize(eye_l - VERTEX) * 0.02;
#endif
}


// Signed distance (cells, negative inside) from a region shape's border.
float region_sd(bool is_quad, vec4 p, float rx, float along) {
	if (!is_quad) {
		return length(vec2(rx, along)) - p.x;
	}
	float hw = mix(p.z, p.w, clamp((along - p.x) / (p.y - p.x), 0.0, 1.0));
	return max(max(p.x - along, along - p.y), abs(rx) - hw);
}


// Whether this fragment's CELL is inside the drawn region. Quantised to the
// cell centre so the border steps whole tiles, like the original's spans.
bool region_test(vec2 wxz) {
	vec2 cell = floor(wxz) + vec2(0.5);
	vec2 d = cell - curve_focus;
	float rx = dot(d, curve_right_w);
	float along = dot(d, curve_fwd_w);
	float sd = region_sd(region_b_quad, region_b_p, rx, along);
	if (region_t < 1.0) {
		sd = mix(region_sd(region_a_quad, region_a_p, rx, along), sd, region_t);
	}
	return sd <= 0.0;
}


// Altitude as a 0..1 fraction of the full range, from the pre-drop position.
// Sphere: radius above RADIUS. Flat: plain height (globe_height is 4.0 wu
// there — 1024 raw altitude = 4 cells, the engine's own ratio).
float alt_fraction(vec3 local) {
	if (flat_world) {
		return clamp(local.y / globe_height, 0.0, 1.0);
	}
	return clamp((length(local) - globe_radius) / globe_height, 0.0, 1.0);
}


float luma(vec3 c) {
	return dot(c, vec3(0.299, 0.587, 0.114));
}


// COLOR comes off the mesh as authored sRGB values (they were tuned by eye
// against the video), but ALBEDO is linear — and the ground textures are
// already sRGB-decoded by their source_color hint. Without this the tinted
// path renders about 45% too bright and washes the ground out.
vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}


// The cliff0 row for a point, from the per-cell relief field.
//
// The engine seeds a 16.16 accumulator with `cell+0xA << 16` at each of the
// tile's four corners and bilerps it across the 16x16 texels, then takes
// `>> 18`. Sampling a 128x128 texture at (cell_uv + 0.5)/128 with bilinear
// filtering IS that bilerp: texel centres sit at (x + 0.5)/128, so cell_uv = x
// lands exactly on texel x and cell_uv = x + f blends texel x and x+1 by f.
float cliff_row(vec2 cell_uv) {
	if (!use_cliff) {
		return 0.0;
	}
	float relief = texture(relief_tex,
		(cell_uv + 0.5) / relief_size).r * 255.0;
	return floor(clamp(relief, 0.0, 255.0) / cliff_shift);
}


// The footstep level at one display texel of the world (see foot_tex).
float foot_level(vec2 t) {
	if (!use_foot) {
		return 0.0;
	}
	float lp = 16.0 * foot_lattice;
	vec2 g = mod(t, 128.0 * foot_lattice);
	vec2 blk = floor(g / lp);
	vec2 l = g - blk * lp;
	int layer = int(blk.y) * 8 + int(blk.x);
	return floor(texelFetch(foot_tex, ivec3(int(l.x), int(l.y), layer), 0).r
		* 255.0 + 0.5);
}


#ifdef TERRAIN_FOOT_SOFT
// SMOOTH FOOTSTEPS (OURS, Settings.footprint_soft; Faithful and the engine
// read foot_level at one texel). The engine's levels are the SAME 12-step
// counts, but a trail of squares 16 units across reads as blocks at our
// resolutions, so Ascension reads them as a field instead: the four texels
// around the fragment's (noise-warped) position are bilinearly interpolated,
// and the level is that field's iso-contour at ~40% of the local peak, painted
// at the local peak's strength with a ~0.4 texel antialiased edge. Marks keep
// the engine's brightness (a plain bilinear read halves a lone footprint and
// blurs it away), get round, smooth outlines, and the warp (two octaves of
// coherent noise, under a texel) frays the edge the way the ground's own
// grain does instead of leaving a geometric outline. The result is a level in
// 0..12 with a FRACTION; bigfade_fetch blends fade0's two rows around it.
float foot_hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float foot_vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(foot_hash(i), foot_hash(i + vec2(1.0, 0.0)), f.x),
		mix(foot_hash(i + vec2(0.0, 1.0)), foot_hash(i + vec2(1.0, 1.0)), f.x), f.y);
}
float foot_level_soft(vec2 g) {
	if (!use_foot) {
		return 0.0;
	}
	vec2 t = g * foot_lattice;   // terrain coordinate = engine frame; texel centres at i + 0.5
	t += (vec2(foot_vnoise(g * 20.0), foot_vnoise(g * 20.0 + 17.0)) - 0.5) * 0.9;
	vec2 tc = t - 0.5;
	vec2 i0 = floor(tc);
	vec2 f = tc - i0;
	float a = foot_level(i0);
	float b = foot_level(i0 + vec2(1.0, 0.0));
	float c = foot_level(i0 + vec2(0.0, 1.0));
	float d = foot_level(i0 + vec2(1.0, 1.0));
	float m = max(max(a, b), max(c, d));
	if (m < 0.5) {
		return 0.0;
	}
	float l = mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
	return m * smoothstep(0.25, 0.55, l / m);
}
#endif


// The display texel a TERRAIN coordinate falls in: engine x = 512 u.
vec2 foot_texel(vec2 u) {
	return floor(u * foot_lattice + 1e-4);
}


// bigf0[row][col], with the dither low-pass, then cliff0's index remap. Split
// out so the reconstruction below can call it once per lattice point.
//
// The two branches are NOT two readings of the same thing. `crow < 0.5` is the
// path this shader had before cliff0, kept bit-for-bit because cliff row 0 is
// the identity permutation in every theme — so taking it is not an
// approximation, it is the same answer by a cheaper route, and it keeps flat
// ground provably unmoved. Above row 0 the lookup has to run in INDEX space:
// the remap is index -> index, and no function of the resolved RGB can stand in
// for it.
//
// Note the tap loop stays OUTSIDE the remap: the engine's dither low-pass
// averages COLOURS, so each tap is remapped first and averaged after. Averaging
// indices and remapping once would be a different (and meaningless) operation,
// the same trap `bigfade_reconstructed` documents for the displacement.
vec3 bigfade_fetch(float V, float lu, float crow, float foot) {
	if (tex_point) {
		// The engine's lookup is by INTEGER column and row (the `>> 2` and the
		// row clamp at 0x4be90b); the linear sampler would blend neighbours.
		V = floor(V + 1e-3);
		lu = floor(lu + 1e-3);
	}
	V = clamp(V, 0.0, bigfade_rows - 1.0);
	float u = (clamp(lu, 0.0, bigfade_cols - 1.0) + 0.5) / bigfade_cols;
	float row = V + 0.5;
	// source_color has already sRGB-decoded this, so it is linear like ALBEDO.
	vec3 acc = vec3(0.0);
	// The dither low-pass is ours; the literal reading is one row.
	int half_taps = tex_point ? 0 : (bigfade_taps - 1) / 2;
#ifdef TERRAIN_FOOT_SOFT
	if (foot > 0.02) {
		float fl = floor(foot);
		float ft = foot - fl;      // the smooth level's fraction: blend fade0's rows
#else
	if (foot > 0.5) {
		float fl = foot;
#endif
		// A worn texel: the whole chain in index space, each tap remapped
		// before the average exactly like the cliff branch below.
		float fv = (fade_identity + fl + 0.5) / 64.0;
		for (int i = -half_taps; i <= half_taps; i++) {
			float idx = texture(bigfade_idx,
				vec2(u, (row + float(i)) / bigfade_rows)).a * 255.0;
			if (crow >= 0.5) {
				idx = texture(cliff_idx, vec2((floor(idx + 0.5) + 0.5) / cliff_cols,
					(crow + 0.5) / cliff_rows)).a * 255.0;
			}
			vec2 fu = vec2((floor(idx + 0.5) + 0.5) / 256.0, fv);
			vec3 cc = texture(fade_tex, fu).rgb;
#ifdef TERRAIN_FOOT_SOFT
			if (ft > 0.001) {
				cc = mix(cc, texture(fade_tex, fu + vec2(0.0, 1.0 / 64.0)).rgb, ft);
			}
#endif
			acc += cc;
		}
	} else if (crow < 0.5) {
		for (int i = -half_taps; i <= half_taps; i++) {
			acc += texture(bigfade_tex,
				vec2(u, (row + float(i)) / bigfade_rows)).rgb;
		}
	} else {
		float cv = (crow + 0.5) / cliff_rows;
		for (int i = -half_taps; i <= half_taps; i++) {
			// ALPHA is bigf0's raw palette index (tools/convert_bigfade.py).
			float idx = texture(bigfade_idx,
				vec2(u, (row + float(i)) / bigfade_rows)).a * 255.0;
			acc += texture(cliff_tex,
				vec2((idx + 0.5) / cliff_cols, cv)).rgb;
		}
	}
	return acc / float(half_taps * 2 + 1);
}


// disp0 at one lattice point, as the tile builder copies it (every other raw
// texel at the engine's lattice): `.r` the signed field, `.g` the diagonal.
vec2 disp_lattice_sample(vec2 lp) {
	float step_texels = 256.0 / (disp_lattice * 8.0);
	vec2 texel = mod(lp * step_texels, 256.0);
	return textureLod(disp_tex, (texel + 0.5) / 256.0, 0.0).rg * 255.0 - 128.0;
}


// The original's ground colour for a point at this radius. Half-texel offsets
// hit texel CENTRES: without them the U lookup lands on the 63/64 boundary and
// filters two columns together. V is deliberately left to interpolate, which
// smooths bigf0's altitude bands into a gradient instead of hard contours.
// The stylised sea draws the one-cell shore ring as LAND (the sandy ring), so
// land-row ground at sea level is on screen there. disp0 swings the row by up
// to +-40 at that height, down into the shore rows beneath row 150, which are
// the WATER's colours: on the ring that reads as blue scribbles on the sand.
// Under the stylised sea a land-row lookup therefore never dips below the land
// rows (the same floor coast_ground_smooth uses). Compiled only with the
// stylised sea; the faithful terrain keeps the dip.
float land_row_floor(float V, float row_base) {
#ifdef TERRAIN_WATER_STYLISED
	if (row_base > bigfade_sea_row - 0.5) {
		V = max(V, bigfade_sea_row + 2.0);
	}
#endif
	return V;
}


vec3 bigfade_colour(vec3 local, float light, vec2 cell_uv, float row_base) {
	float alt = alt_fraction(local) * bigfade_max_alt * bigfade_alt_scale;
	float lu = bigfade_flat_u >= 0.0 ? bigfade_flat_u : light;
	float V = min(alt + row_base, bigfade_row_clamp);

	// disp0 — THE ORIGINAL'S GROUND GRAIN.
	//
	// The engine's tile builder composes each cell's texture from bigf0 + disp0
	// + cliff0 and never touches a BL320 texture page: our grass/dirt tiles were
	// always a stand-in for this. disp0 is a 256x256 SIGNED byte field, and the
	// engine gives each cell a 32x32 window at ((cx & 7)*32, (cy & 7)*32) — an
	// 8-cell repeat, which in cell-unit UV is simply `uv / 8`.
	//
	// It perturbs BOTH axes, which is why one 1D colour ramp can look like
	// textured ground:
	//   row = V + ((clamp(3V - 64, 320, 1024) * disp) >> 10)   colour mottling
	//   col = clamp(L + ((disp_diagonal - disp) >> 2), 0, 255) fake relief
	// The row term wanders up and down the altitude ramp (a full +/-128 rows
	// above V=362); the column term is a diagonal SLOPE of the noise, so it
	// lights the grain as if it had relief. Together they are the ground's
	// entire texture in the original.
	if (use_disp) {
		vec2 duv = cell_uv * 0.125;
		vec2 s = tex_point
			? disp_lattice_sample(floor(cell_uv * disp_lattice + 0.5))
			: texture(disp_tex, duv).rg * 255.0 - 128.0;
		// .r = the signed field. .g = the SAME field shifted by one lattice step
		// (disp[y+2][x+2]), so `g - r` is the engine's diagonal term. Both are
		// baked at conversion time because a second tap a fixed UV offset away
		// only works at mip 0 — at mip m that offset is 2^-m texels, so linear
		// filtering scales the difference by 2^-m and the relief lighting fades
		// out with distance (measured 8.60 -> 1.08 light units over mips 0..3 on
		// disp0-c). Storing g as the DIFFERENCE would clip: two int8s span +-255
		// and 4.6% of disp0-c overflows a byte. A shift is lossless and filters
		// identically, since box averaging is linear and shift-invariant.
		//
		// One lattice step is TWO raw texels: the engine's tile builder copies a
		// 17x17 grid with `addl $0x2, %edi` per sample (0x4beba0), and reads the
		// diagonal at +0x12 = one 17-wide row + 1.
		V += (clamp(3.0 * V - 64.0, 320.0, 1024.0) * s.r / 1024.0) * disp_strength;
		lu += ((s.g - s.r) * 0.25) * disp_strength;
		V = land_row_floor(V, row_base);
	}
	// cliff0's row is per CELL, not per disp0 lattice point: the engine reads
	// cell+0xA at the tile's four corners and interpolates, so it is sampled
	// from the cell UV and not from the displaced coordinate.
#ifdef TERRAIN_FOOT_SOFT
	if (!tex_point) {
		return bigfade_fetch(V, lu, cliff_row(cell_uv), foot_level_soft(cell_uv));
	}
#endif
	return bigfade_fetch(V, lu, cliff_row(cell_uv),
		foot_level(foot_texel(cell_uv)));
}


// THE ENGINE'S OWN RECONSTRUCTION.
//
// bigfade_colour above filters the displacement and then does ONE lookup. The
// engine does the opposite: it reads a LATTICE of disp0 samples, looks bigf0 up
// at each, and averages the COLOURS. Those are different operations, because
// bigf0 is a dithered ramp -- filtering the index first is only equivalent when
// the lookup is linear, and a dithered table is the opposite of linear.
//
// Three fixes that must land TOGETHER; the offline sweep that measured this
// found that snapping the dither alone scores worse than changing nothing
// (0.354 against 0.091 mean relative error at 40 px/cell), while all three give
// 0.003 at every pitch from 20 to 75 px/cell:
//
//  * 16 samples per cell, not 32 -- the builder takes every other texel.
//  * one bigf0 lookup per lattice point, blending the resulting colours.
//  * V snapped to an INTEGER row. The 5-tap dither low-pass exists to stop lone
//    dithered rows drawing iso-altitude hairlines when disp0 is OFF; with disp0
//    on, that dither IS the grain and smoothing it removes what we are after.
//
// Under MINIFICATION it has to stop: four point samples cannot represent a
// footprint spanning many lattice steps and would alias into swimming noise, so
// it fades back to the filter-first path past about one lattice step per pixel.
vec3 bigfade_reconstructed(vec3 local, float light, vec2 cell_uv, float row_base) {
	float alt = alt_fraction(local) * bigfade_max_alt * bigfade_alt_scale;
	float lu0 = bigfade_flat_u >= 0.0 ? bigfade_flat_u : light;
	float V0 = min(alt + row_base, bigfade_row_clamp);
	float slope = clamp(3.0 * V0 - 64.0, 320.0, 1024.0);
	float crow = cliff_row(cell_uv);

	vec2 lat = cell_uv * disp_lattice;
	vec2 base = floor(lat);
	vec2 f = lat - base;
	// Smoothstep the weights: linear blending across a point-sampled lattice
	// leaves visible diamond seams where four samples meet.
	vec2 w = f * f * (3.0 - 2.0 * f);
	// Filtering Off: the built tile is point-sampled, so the nearest lattice
	// point takes the whole texel (lattice points sit at integers).
	if (tex_point) {
		w = step(vec2(0.5), f);
	}

#ifdef TERRAIN_FOOT_SOFT
	float foot_soft_here = tex_point ? 0.0 : foot_level_soft(cell_uv);
#endif
	vec3 acc = vec3(0.0);
	for (int j = 0; j < 2; j++) {
		for (int i = 0; i < 2; i++) {
			vec2 lp = base + vec2(float(i), float(j));
			// 256 texels span the 8-cell window, so 32 per cell and
			// 256 / (8 * lattice) (= 2 at the engine's lattice) per step.
			vec2 s = disp_lattice_sample(lp);
			float V = land_row_floor(V0 + (slope * s.r / 1024.0) * disp_strength, row_base);
			float lu = lu0 + ((s.g - s.r) * 0.25) * disp_strength;
			float wt = mix(1.0 - w.x, w.x, float(i)) * mix(1.0 - w.y, w.y, float(j));
			// The tile texel this lattice point IS: footsteps are counted on
			// the same grid the builder samples disp0 on.
#ifdef TERRAIN_FOOT_SOFT
			float foot = tex_point ? foot_level(foot_texel(lp / disp_lattice))
				: foot_soft_here;
#else
			float foot = foot_level(foot_texel(lp / disp_lattice));
#endif
			acc += bigfade_fetch(floor(V), lu, crow, foot) * wt;
		}
	}

	float fp = max(length(dFdx(lat)), length(dFdy(lat)));
	float blend = tex_point ? 0.0 : smoothstep(0.7, 1.6, fp);
	if (blend <= 0.001) {
		return acc;
	}
	return mix(acc, bigfade_colour(local, light, cell_uv, row_base), blend);
}


#ifdef TERRAIN_COAST_STYLISED
// The stylised coast's GRAINLESS ground: bigf0 at this fragment's own altitude
// row and light column, with no disp0 perturbation and a wide 3-tap (6-row)
// average down the dithered altitude axis. It is the colour the ground's grain
// scatters around, so blending toward it smooths the ragged coast without
// changing its tone or its baked sun (coast_stylised.gdshaderinc, layer 2).
vec3 coast_ground_smooth(vec3 local, float light) {
	float V = min(alt_fraction(local) * bigfade_max_alt * bigfade_alt_scale
		+ bigfade_sea_row, bigfade_row_clamp);
	float lu = bigfade_flat_u >= 0.0 ? bigfade_flat_u : light;
	float u = (clamp(lu, 0.0, bigfade_cols - 1.0) + 0.5) / bigfade_cols;
	vec3 acc = vec3(0.0);
	for (int i = -1; i <= 1; i++) {
		// Never below the land rows: row 150 is the shore ring, under it the sea.
		float r = max(V + 9.0 * float(i), bigfade_sea_row + 2.0);
		// At a row BOUNDARY, so the linear filter averages two rows per tap.
		acc += texture(bigfade_tex, vec2(u, r / bigfade_rows)).rgb;
	}
	return acc / 3.0;
}
#endif


vec2 hash22(vec2 p) {
	vec3 q = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	q += dot(q, q.yzx + 33.33);
	return fract((q.xx + q.yz) * q.zy);
}


// A ground-tile fetch: the anisotropic mip chain normally, or -- Filtering Off
// -- the single texel under uv at mip 0, repeating (texelFetch ignores the
// sampler, so one uniform serves every tile with no extra sampler objects).
vec3 tile_fetch(sampler2D tex, vec2 uv, vec2 ddx, vec2 ddy) {
	if (tex_point) {
		ivec2 sz = textureSize(tex, 0);
		ivec2 t = ivec2(floor(uv * vec2(sz)));
		t = ((t % sz) + sz) % sz;
		return texelFetch(tex, t, 0).rgb;
	}
	return textureGrad(tex, uv, ddx, ddy).rgb;
}


vec3 stochastic(sampler2D tex, vec2 uv, vec2 ddx, vec2 ddy, vec3 avg) {
	// Skew to a triangular lattice and find the enclosing triangle.
	vec2 sk = vec2(uv.x - uv.y * 0.57735, uv.y * 1.1547);
	vec2 fl = floor(sk);
	vec2 fr = fract(sk);
	vec2 v0;
	vec2 v1 = fl + vec2(1.0, 0.0);
	vec2 v2 = fl + vec2(0.0, 1.0);
	vec3 w;
	if (fr.x + fr.y < 1.0) {
		v0 = fl;
		w = vec3(1.0 - fr.x - fr.y, fr.x, fr.y);
	} else {
		v0 = fl + vec2(1.0, 1.0);
		w = vec3(fr.x + fr.y - 1.0, 1.0 - fr.y, 1.0 - fr.x);
	}
	w = w * w * w;                       // narrow the blend bands
	w /= (w.x + w.y + w.z);
	vec3 c = w.x * tile_fetch(tex, uv + hash22(v0), ddx, ddy)
		+ w.y * tile_fetch(tex, uv + hash22(v1), ddx, ddy)
		+ w.z * tile_fetch(tex, uv + hash22(v2), ddx, ddy);
	return avg + (c - avg) * inversesqrt(max(dot(w, w), 1e-5));
}


// Tangent frame from screen-space derivatives. The terrain mesh carries no
// tangents, and generating them for a mesh that rebuilds on every sculpt would
// cost more than deriving them here. NORMAL and VERTEX are view-space in
// fragment(), so this frame is too.
mat3 cotangent_frame(vec3 n, vec3 p, vec2 uv) {
	vec3 dp1 = dFdx(p);
	vec3 dp2 = dFdy(p);
	vec2 duv1 = dFdx(uv);
	vec2 duv2 = dFdy(uv);
	vec3 dp2perp = cross(dp2, n);
	vec3 dp1perp = cross(n, dp2 * 0.0 + dp1);
	vec3 t = dp2perp * duv1.x + dp1perp * duv2.x;
	vec3 b = dp2perp * duv1.y + dp1perp * duv2.y;
	float inv = inversesqrt(max(max(dot(t, t), dot(b, b)), 1e-8));
	return mat3(t * inv, b * inv, n);
}


float hash21(vec2 p) {
	vec3 q = fract(vec3(p.xyx) * 0.1031);
	q += dot(q, q.yzx + 33.33);
	return fract((q.x + q.y) * q.z);
}


// One of the 8 symmetries of the square, about the tile centre. Returned as a
// matrix so the same transform can be applied to the texture derivatives —
// without that, textureGrad picks a mip level from the wrong footprint.
mat2 symmetry(int v) {
	float mirror = ((v & 4) != 0) ? -1.0 : 1.0;
	int r = v & 3;
	float c = (r == 0) ? 1.0 : ((r == 2) ? -1.0 : 0.0);
	float s = (r == 1) ? 1.0 : ((r == 3) ? -1.0 : 0.0);
	return mat2(vec2(c, s), vec2(-s, c)) * mat2(vec2(mirror, 0.0), vec2(0.0, 1.0));
}


#ifdef TERRAIN_SHADOW_PASS
void fragment() {
	if (flat_world && region_on && !region_test(v_wxz)) {
		discard;
	}
	ALBEDO = vec3(1.0);
	EMISSION = vec3(1.0);
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT -= vec3(shadow_strength * (1.0 - ATTENUATION));
	}
}
#else
void fragment() {
	if (flat_world && region_on && !region_test(v_wxz)) {
		discard;
	}
	// The engine's baked per-cell light, the bigf0 column (GlobeMesh.cell_light_at).
	float cell_light = COLOR.a * 255.0;
#ifdef TERRAIN_GROUND_LIGHT
	// OURS (ground_shade): the baked SLOPE term replaced by the models' sun on
	// the smooth normal, still as a bigf0 column; object shadows kept.
	cell_light = gp_light_column(cell_light, normalize(v_lnormal));
#endif
#ifdef TERRAIN_HQ
	// The flat column but for the lit slopes' hue: no baked building shadow.
	cell_light = hq_column(normalize(v_lnormal));
#endif
	// UV is in cell units; scaling it sets how many tiles land per cell.
	vec2 guv = UV * tiles_per_cell;
	vec2 tuv = guv;
	vec2 ddx = dFdx(guv);
	vec2 ddy = dFdy(guv);
	if (detail_vary && !detail_stochastic) {
		vec2 cell = floor(guv);
		int v = int(hash21(cell) * 8.0) & 7;
		mat2 m = symmetry(v);
		tuv = m * ((guv - cell) - 0.5) + 0.5;
		ddx = m * ddx;
		ddy = m * ddy;
	}
	float w = clamp(UV2.x, 0.0, 1.0);
	// THE BL320 TILES ARE DEAD WEIGHT ON THE ENGINE'S OWN PATH. `raw` reaches
	// the screen only through `mix(raw, tint * grain, tint_strength)` below, and
	// with disp0 on `grain` is pinned to 1.0 — so at tint_strength 1 (the
	// default; nothing sets it lower) raw is weighted by exactly zero. Its
	// eight fetches, six of them anisotropic, were measured as the largest
	// share of the terrain's fragment cost at native resolution (2026-10-12),
	// so they are skipped there. Every other configuration (no disp0, or a
	// tint below 1 — the ramp fallback, bl320 grain) samples them as before.
#ifdef TERRAIN_ENGINE_GROUND
	const bool raw_live = false;   // compiled out: see the header
#else
	bool raw_live = !(use_disp && tint_strength >= 1.0);
#endif
	vec3 raw = vec3(0.0);
	float grain = 1.0;
#ifndef TERRAIN_ENGINE_GROUND
	if (raw_live) {
		// The 1x1 mip is each tile's own average.
		vec3 grass_avg = textureLod(grass_tex, vec2(0.5), 5.0).rgb;
		vec3 dirt_avg = textureLod(dirt_tex, vec2(0.5), 5.0).rgb;
		vec3 grass;
		vec3 dirt;
		if (detail_stochastic) {
			grass = stochastic(grass_tex, tuv, ddx, ddy, grass_avg);
			dirt = stochastic(dirt_tex, tuv, ddx, ddy, dirt_avg);
		} else {
			grass = tile_fetch(grass_tex, tuv, ddx, ddy);
			dirt = tile_fetch(dirt_tex, tuv, ddx, ddy);
		}
		raw = mix(grass, dirt, w);

		// Grain normalised about 1.0 — brighter than average where the texture
		// is light, darker where it is dark, and hue-neutral. The two ground
		// tiles are NOT the same pattern in different colours (luminance
		// Pearson r = -0.34), so both must be sampled; one cannot stand in for
		// the other.
		vec3 avg = mix(grass_avg, dirt_avg, w);
		grain = luma(raw) / max(luma(avg), 1e-4);
		grain = mix(1.0, grain, grain_strength);
	}
#endif
	// disp0 IS the grain when it is on; multiplying BL320's in as well would
	// lay two different detail fields over each other.
	if (use_disp) { grain = 1.0; }
	// UV2.y is the engine's three-state terrain class. Both signals come out of
	// it by rescaling, and neither costs a vertex attribute:
	//
	//   near_land  0 on open sea, 1 the moment a cell touches land. This picks
	//              the bigf0 row base, and because it interpolates across the
	//              quad the 75 -> 150 step becomes the one-cell gradient the
	//              engine's own bilinear V produces.
	//   land_mask  the plain alt > 0 mask this shader has always used, with the
	//              shore step divided back out. An open-sea vertex never shares
	//              a quad with a land vertex, so the shoreline crossfade sees
	//              the identical 0 -> 1 sweep it saw before the class existed.
	float cls = clamp(UV2.y, 0.0, 1.0);
	float near_land = clamp(cls / max(shore_class, 1e-3), 0.0, 1.0);
	float row_base = mix(bigfade_open_sea_row, bigfade_sea_row,
		water_bigfade ? near_land : 1.0);
#ifdef TERRAIN_WATER_STYLISED
	// The WATER samples the open-sea row on every quad that holds an open-sea
	// vertex (no beach-row gradient out at sea); the land share of those quads
	// — the sandy ring's outer half — takes its own land-row lookup below.
	if (water_bigfade && near_land < 1.0) {
		row_base = bigfade_open_sea_row;
	}
#endif

	// The tint is the COLOUR half of the original's model. bigf0 is where the
	// game itself gets it; COLOR is the ramp we matched by eye before bigf0 was
	// understood, still the fallback when the asset has not been converted.
	vec3 tint = use_bigfade
		? ((use_disp && use_disp_recon)
			? bigfade_reconstructed(v_local, cell_light, UV, row_base)
			: bigfade_colour(v_local, cell_light, UV, row_base))
		: srgb_to_linear(COLOR.rgb);
#ifdef TERRAIN_ENGINE_GROUND
	// raw_live is false: the mix with the BL320 texels weighted by exactly zero.
	vec3 land = tint;
#else
	vec3 land = raw_live ? mix(raw, tint * grain, tint_strength) : tint;
#endif
#ifdef TERRAIN_WATER_STYLISED
	// THE SANDY RING. The stylised sea's waterline is the outer edge of the
	// walkable shore (sea_field's B), so the one-cell ring of sea-level points
	// touching land is drawn as LAND again, as in the original, which colours it
	// from bigf0's land row. On the open-sea -> shore quad, the only quad where
	// the waterline can fall, `tint` was forced to the open-sea row above for
	// the water's sake, so the land share there takes its own land-row lookup.
	// Paid only on that one ring of quads (near_land strictly between 0 and 1);
	// at both of its edges the result matches its neighbour (land is masked out
	// at the open-sea edge, and is the same row-150 lookup at the shore edge).
	if (use_bigfade && water_bigfade && near_land > 0.0 && near_land < 1.0) {
		vec3 ring = (use_disp && use_disp_recon)
			? bigfade_reconstructed(v_local, cell_light, UV, bigfade_sea_row)
			: bigfade_colour(v_local, cell_light, UV, bigfade_sea_row);
#ifdef TERRAIN_ENGINE_GROUND
		land = ring;
#else
		land = raw_live ? mix(raw, ring * grain, tint_strength) : ring;
#endif
	}
#endif

	// "Up" for steepness: radial on the sphere, +Y on the flat world (both in
	// model space — flat chunk transforms are pure translations).
	vec3 radial = flat_world ? vec3(0.0, 1.0, 0.0) : normalize(v_local);
	float steep = 1.0 - abs(dot(normalize(v_lnormal), radial));
	float cliff = clamp((steep - 0.30) / 0.35, 0.0, 1.0) * cliff_amount;
	// Steep faces go to real stone. This used to be `dirt * 0.72`, which made
	// every mountain look like a brown hillside.
	if (cliff > 0.0) {
		vec3 rock_avg = textureLod(rock_tex, vec2(0.5), 5.0).rgb;
		vec3 rock;
		if (rock_triplanar) {
			vec3 n = abs(normalize(v_lnormal));
			vec3 bw = pow(n, vec3(rock_blend_sharpness));
			bw /= (bw.x + bw.y + bw.z);
			vec3 wp = v_local * tiles_per_cell;
			rock = bw.x * stochastic(rock_tex, wp.zy, dFdx(wp.zy), dFdy(wp.zy), rock_avg)
				+ bw.y * stochastic(rock_tex, wp.xz, dFdx(wp.xz), dFdy(wp.xz), rock_avg)
				+ bw.z * stochastic(rock_tex, wp.xy, dFdx(wp.xy), dFdy(wp.xy), rock_avg);
		} else {
			rock = detail_stochastic
				? stochastic(rock_tex, tuv, ddx, ddy, rock_avg)
				: tile_fetch(rock_tex, tuv, ddx, ddy);
		}
		land = mix(land, rock, cliff);
	}
#ifdef TERRAIN_HQ
	vec2 gp_hq_dn = vec2(0.0);
#endif
#ifdef TERRAIN_GROUND_PLUS
	// THE SECOND GROUND PASS (OURS; ground_plus.gdshaderinc), under the older
	// one: edges, macro variation, aprons, detail layers, the models' light.
	vec2 gp_ct;
	land = gp_land(land, UV, dFdx(UV), dFdy(UV), normalize(v_lnormal),
		length(fwidth(UV)), cliff, gp_ct GP_DN);
#endif
#ifdef TERRAIN_GROUND_FX
	// THE GROUND LOOK (OURS; ground_fx.gdshaderinc): hollows, moist hollows,
	// worn paths, disturbed earth. Colour only, land only, its own define:
	// it does not depend on which sea or coast is drawn.
	land = ground_fx(land, UV, normalize(v_lnormal), length(fwidth(UV)), cliff);
#endif
#ifdef TERRAIN_GROUND_PLUS
	// ...and the contact shade on top of paths, earth and scars.
	land = gp_land_post(land, gp_ct);
#endif

	// The land mask, with the shore step divided back out (see near_land above),
	// so a coastal triangle still interpolates 0 -> 1 across the shoreline.
	float half_band = max(shore_softness * 0.5, 0.001);
	float shore_free = clamp((cls - shore_class) / max(1.0 - shore_class, 1e-3),
		0.0, 1.0);
	float land_mask = smoothstep(0.5 - half_band, 0.5 + half_band, shore_free);

#ifdef TERRAIN_COAST_STYLISED
	// THE STYLISED COAST (coast_stylised.gdshaderinc). Derivatives first: they
	// are undefined in divergent flow.
	vec3 cst_f = sea_field(UV);   // x sea distance, y signed coast, z waterline
#ifdef TERRAIN_WATER_STYLISED
	// With the stylised sea the visible water ends at the walkable ring's outer
	// edge (B); under the other seas the shore they draw is the alt > 0
	// mid-line (G), and the beach is measured from that.
	float cst_g = cst_f.z;
#else
	float cst_g = cst_f.y;
#endif
	float cst_fw = length(fwidth(UV));
	float cst_aa = max(0.03, fwidth(cst_g) * 0.75);
	float cst_lod = smoothstep(0.35, 1.2, cst_fw);
	float cst_alt = alt_fraction(v_local) * bigfade_max_alt;
	// Only fragments near the waterline pay for noise.
	bool cst_near = cst_g < 1.2 + coast_rag_out && cst_g > -(beach_width + coast_wobble + 0.2);
	float cst_n = 0.5;
	if (cst_near && coast_rag_mode == 0) {
		cst_n = mix(0.7 * sea_vnoise(UV, 1.3) + 0.3 * sea_vnoise(UV + 17.0, 3.7),
			0.5, cst_lod);
	}
	// Signed cells off the (wobbled) waterline, + at sea; and inland distance.
	float cst_s = cst_g + (cst_n - 0.5) * 2.0 * coast_wobble;
	if (cst_near && coast_rag_mode != 0) {
#ifdef TERRAIN_WATER_STYLISED
		cst_s = coast_ragged(UV, cst_g, cst_lod, cst_fw, true);
#else
		cst_s = coast_ragged(UV, cst_g, cst_lod, cst_fw, false);
#endif
	}
	float cst_ld = max(-cst_s, 0.0);
#ifdef TERRAIN_WATER_STYLISED
	// 1. THE WATERLINE: B's (wobbled) zero contour, not the triangle's
	// mid-line. B crosses zero only inside quads whose four corners are at sea
	// level (an open-sea point never neighbours land), so the water cannot
	// climb a slope: on a cliff it stops at the foot of the sandy ring, and a
	// person on any walkable point stands on land. The wobble (<= coast_wobble)
	// stays inside that ring: B is -0.5 or less at every walkable point.
	// Only over the engine-coloured sea the stylised sea draws.
	if (use_bigfade && water_bigfade) {
		land_mask = 1.0 - smoothstep(-cst_aa, cst_aa, cst_s);
	}
#endif
	float cst_wet = 0.0;
	float cst_foam = 0.0;
	if (cst_near) {
		// 2. THE BEACH: low land only, never rock.
		float low = 1.0 - smoothstep(beach_alt0, beach_alt1, cst_alt);
		float bw = (1.0 - smoothstep(beach_width * 0.45, beach_width, cst_ld))
			* low * (1.0 - cliff) * beach_strength;
		vec3 sand = coast_sand(coast_ground_smooth(v_local, cell_light), land);
		// 5. DETAIL, close only: ripples along the waterline, pebble speckle.
		if (coast_detail > 0.0 && cst_fw < 0.12) {
			float rip_fade = 1.0 - smoothstep(0.04, 0.1, cst_fw);
			float rip = sin(6.2831853 * (cst_ld * 3.2 + 0.8 * sea_vnoise(UV, 0.9)));
			float peb_fade = 1.0 - smoothstep(0.025, 0.05, cst_fw);
			float peb = peb_fade > 0.0
				? smoothstep(0.84, 0.95, sea_vnoise(UV + 41.0, 13.0)) : 0.0;
			float rip_band = smoothstep(0.25, 0.6, cst_ld);
			sand *= 1.0 + coast_detail * (0.05 * rip * rip_fade * rip_band
				- 0.22 * peb * peb_fade);
		}
		land = mix(land, sand, bw);
		// 3. WET SAND at the waterline, on ground near sea level only.
		cst_wet = (1.0 - smoothstep(wet_width * 0.3, wet_width, cst_ld))
			* (1.0 - smoothstep(wet_alt0, wet_alt1, cst_alt)) * (1.0 - 0.6 * cliff);
#ifdef TERRAIN_SHORE_SURF
		// 4. THE SWASH, shore_waves "surf" (shore_surf.gdshaderinc): each
		// train's crest lands at phase 0 and runs up the sand from there.
		{
			float turn_c = water_turn + (wave_smooth_time ? water_turn_frac : 0.0);
			vec2 phi_c = surf_phi(UV);
			vec3 tr_ca = surf_train(turn_c, surf_laps.x, phi_c.x, 3.0);
			vec3 tr_cb = surf_train(turn_c, surf_laps.y, phi_c.y, 11.0);
			tr_cb.yz *= surf_minor;
			float tex_c = sea_vnoise(UV, 4.0);
			vec2 sw = max(surf_swash(cst_ld, tr_ca, surf_laps.x, tex_c),
				surf_swash(cst_ld, tr_cb, surf_laps.y, tex_c)) * (1.0 - cst_lod);
			float sw_low = 1.0 - smoothstep(sea_reach_alt0, sea_reach_alt1, cst_alt);
			cst_wet = max(cst_wet * sw_low, sw.x * sw_low);
			cst_foam = sw.y * sw_low * swash_foam;
		}
#elif defined(TERRAIN_WATER_STYLISED)
		// 4. THE SWASH: the sea's own lapping phase (see the foam below).
		{
			float turn_c = water_turn + (wave_smooth_time ? water_turn_frac : 0.0);
			float ph_c = 6.2831853 * turn_c / 256.0;
			vec2 drift_c = vec2(cos(ph_c), sin(ph_c)) * 1.5;
			float n1_c = mix(sea_vnoise(UV + drift_c, 2.0), 0.5, cst_lod);
			float p_c = fract(turn_c * foam_laps / 256.0 + n1_c * 0.6);
			vec2 sw = coast_swash(cst_ld, p_c, swash_reach * (0.55 + 0.9 * n1_c));
			// Bounded by ALTITUDE, not distance: the reach runs past the ring
			// onto the next quad, which on a cliff is the face itself.
			float sw_low = 1.0 - smoothstep(sea_reach_alt0, sea_reach_alt1, cst_alt);
			cst_wet = max(cst_wet * sw_low, sw.x * sw_low);
			cst_foam = sw.y * sw_low * smoothstep(0.25, 0.55, cst_n) * (1.0 - cst_lod)
				* swash_foam;
		}
#endif
		cst_wet *= wet_strength;
		// A per-channel GAIN, not a colour: on sand it lands on the wet colour, on
		// rock at a cliff foot it darkens the rock instead of painting it brown.
		land *= mix(vec3(1.0), coast_wet_gain, cst_wet);
	}
#endif

	// THE SEA. In the original there is no separate water material at all: a sea
	// cell is terrain like any other, sampled from bigf0 at row base 75 instead
	// of 150. So `tint` — the same lookup the ground uses, already evaluated at
	// this fragment's row base — IS the water colour, per theme, for free.
	// water_deep/water_shallow are the two hand-picked blues, kept for A/B.
	vec3 water = (use_bigfade && water_bigfade)
		? tint
		: mix(water_deep, water_shallow, clamp(shore_free * 2.0, 0.0, 1.0));

#ifdef TERRAIN_WATER_STYLISED
	// 1. SHALLOWS. Derivatives first: they are undefined in divergent flow.
	float sw_fw = length(fwidth(UV));
	// sw_d: cells offshore, measured so the WATERLINE (B = 0) is at 0.5 as the
	// mid-line used to be: shallows, foam and glints keep their old offsets
	// from the visible edge.
#ifdef TERRAIN_COAST_STYLISED
	float sw_d = max(cst_f.z + 0.5, 0.0);   // the coast already fetched this texel
#else
	float sw_b = sea_field(UV).z;
	float sw_d = max(sw_b + 0.5, 0.0);
	float sw_aa = max(0.03, fwidth(sw_b) * 0.75);
	// The waterline without the coast's wobble: the same B contour, so the
	// sandy ring is land here too and the water never climbs a slope.
	if (use_bigfade && water_bigfade) {
		land_mask = 1.0 - smoothstep(-sw_aa, sw_aa, sw_b);
	}
#endif
	float sw_lod = smoothstep(0.35, 1.2, sw_fw);   // 1 = a pixel spans ~a cell
	if (land_mask < 1.0 && use_bigfade && water_bigfade) {
		// bigf0's OPEN-SEA row everywhere on the water, shore cells included
		// (the original draws those from the land row: its one-cell beach).
		// `tint` is the open-sea row wherever near_land < 1 (row_base above).
		// The water now ends inside the open-sea -> shore quad (the waterline),
		// so the grain only fades toward the theme's mean sea colour across
		// that quad; on the shore -> land quad, which is all land, it is unused.
		vec3 sea = mix(tint, sea_mean_rgb, near_land);   // grain fades out over the one quad
		vec3 gain = mix(sea_shallow_gain, vec3(1.0), smoothstep(0.5, shallow_reach, sw_d));
		gain = mix(gain, sea_deep_gain, smoothstep(shallow_reach, sea_dist_cap, sw_d));
		water = sea * gain;
	}
#endif
	vec3 surface = mix(water, land, land_mask);

	// THE ENGINE'S SHADE, and the only thing that lights terrain.
	//
	// The drawn pixel is FADE[shade][texel]; fade0's row 32 is the exact
	// identity, so unlit land renders at 1.0x and the sea — whose shade is the
	// wave's 16..32 — renders at 0.5x..1.0x. Where the SWELL used to be a
	// specular glint invented for it, it is now the engine's own arithmetic
	// arriving from the vertex stage.
	//
	// fade0's brightness curve is 2^((level - 32)/16) measured on 8-bit PALETTE
	// values, i.e. in gamma space, while `surface` is linear. Folding the gamma
	// into the exponent — (s*m)^2.2 == s^2.2 * m^2.2 — is the same correction
	// render/model.gdshader applies for the same reason; multiplying linearly
	// would under-apply the darkening by more than half.
#ifdef TERRAIN_WATER_STYLISED
	float sw_shade = v_shade;
	float sw_shine = fade_identity;
	if (water_wave && wave_per_pixel && near_land < 1.0) {
		sw_shine = wave_exact_px ? sea_wave_shine(UV) : sea_wave_shine_v(v_wave_s);
		sw_shade = mix(v_shade, sw_shine, 1.0 - near_land);
	}
	surface *= exp2(2.2 * (sw_shade - fade_identity) / 16.0);
	if (land_mask < 1.0) {
		float turn_f = water_turn + (wave_smooth_time ? water_turn_frac : 0.0);
		float ph = 6.2831853 * turn_f / 256.0;
		// 2. FOAM: e = cells off the visible coastline. Only near a coast:
		// the open sea beyond the lapping line's reach skips the noise.
#ifdef TERRAIN_COAST_STYLISED
		float e = cst_s;    // the coast's wobbled waterline (== sw_d - 0.5 unwobbled)
#else
		float e = sw_d - 0.5;
#endif
		vec2 drift = vec2(cos(ph), sin(ph)) * 1.5;
		float foam = 0.0;
#ifdef TERRAIN_SHORE_SURF
		// shore_waves "surf" (shore_surf.gdshaderinc). The crest travels on the
		// SMOOTH waterline field; the standing band sits on the drawn one (e).
#ifdef TERRAIN_COAST_STYLISED
		float ew = max(cst_f.z, 0.0);
#else
		float ew = max(sw_d - 0.5, 0.0);
#endif
		if (ew < surf_reach + 1.0) {
			float n1 = mix(sea_vnoise(UV + drift * 0.4, 2.0), 0.5, sw_lod);
			float n2 = mix(sea_vnoise(UV - drift * 0.3, 5.0), 0.5, sw_lod);
			float n = 0.65 * n1 + 0.35 * n2;
			vec2 phi = surf_phi(UV);
			vec3 tr_a = surf_train(turn_f, surf_laps.x, phi.x, 3.0);
			vec3 tr_b = surf_train(turn_f, surf_laps.y, phi.y, 11.0);
			tr_b.yz *= surf_minor;
			vec2 sa = surf_sea(ew, tr_a, n, surf_reach)
				+ surf_sea(ew, tr_b, n, surf_reach * surf_minor_reach);
			// The standing band at the waterline: thin while the water drains
			// back, swelling as a crest lands (z: the wave that just landed).
			float surge = max(max(tr_a.z * exp(-tr_a.x * 5.0), tr_b.z * exp(-tr_b.x * 5.0)),
				max(tr_a.y * smoothstep(0.8, 1.0, tr_a.x), tr_b.y * smoothstep(0.8, 1.0, tr_b.x)));
			float core = (1.0 - smoothstep(0.0, foam_width * (0.45 + n), e))
				* (0.55 + 0.45 * n) * mix(0.45, 1.0, mix(surge, 0.5, sw_lod));
			foam = clamp(0.85 * core + sa.x * (1.0 - sw_lod), 0.0, 1.0) * foam_strength
				* (1.0 - land_mask);
			surface *= 1.0 + sa.y * surf_swell * (1.0 - sw_lod) * (1.0 - land_mask);
		}
#else
		if (e < max(foam_reach, foam_width * 1.45) + 0.3) {
			float n1 = mix(sea_vnoise(UV + drift, 2.0), 0.5, sw_lod);
			float n2 = mix(sea_vnoise(UV - drift * 0.7, 5.0), 0.5, sw_lod);
			float n = 0.65 * n1 + 0.35 * n2;
			float core = (1.0 - smoothstep(0.0, foam_width * (0.45 + n), e))
				* (0.55 + 0.45 * n);
			float p = fract(turn_f * foam_laps / 256.0 + n1 * 0.6);
			float pos = foam_reach * (1.0 - p);
			// The lapping line: a thin crest broken into long runs by the LOW
			// octave (the high one chopped it into blobs).
			float lu = (e - pos) / 0.12;    // lu*lu: pow() of a negative base is undefined
			float line = exp(-lu * lu)
				* smoothstep(0.0, 0.25, p) * (1.0 - p)
				* smoothstep(0.3, 0.6, n1) * (1.0 - sw_lod);
			foam = clamp(core + 0.45 * line, 0.0, 1.0) * foam_strength
				* (1.0 - land_mask);
		}
#endif
		// 4. LIGHT: grazing sky tint and crest glints, open water only.
#ifdef TERRAIN_SEA_LIGHT
		surface = sea_light(surface, UV, (INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz, sw_fw,
			smoothstep(0.5, 1.6, sw_d) * (1.0 - land_mask));
#else
		vec3 up_v = flat_world ? normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz)
			: normalize(NORMAL);
		float fres = pow(1.0 - clamp(dot(up_v, VIEW), 0.0, 1.0), 5.0) * sky_tint;
		surface = mix(surface, sea_sky_rgb, fres * (1.0 - land_mask));
		// Glints only where they can show: on a crest, offshore, close up.
		if (sw_shine > 30.0 && sw_d > 1.5 && sw_fw < 0.3 && glint_strength > 0.0) {
			float gn = sea_vnoise(UV + drift * 2.0, 4.0);
			float glint = smoothstep(0.93, 0.995, gn) * smoothstep(30.0, 32.0, sw_shine)
				* smoothstep(1.5, 3.0, sw_d) * (1.0 - smoothstep(0.08, 0.3, sw_fw)) * glint_strength;
			surface += sea_foam_rgb * glint * (1.0 - land_mask);
		}
#endif
		surface = mix(surface, sea_foam_rgb, foam);
	}
#ifdef TERRAIN_COAST_STYLISED
	// The swash's foam front, on the sand it runs up (coast layer 4).
	surface = mix(surface, sea_foam_rgb, clamp(cst_foam, 0.0, 1.0) * land_mask);
#endif
#else
	surface *= exp2(2.2 * (v_shade - fade_identity) / 16.0);
#endif
#ifdef TERRAIN_FOG
	// Fog: fade0 row floor(fog), applied before the footprint pass in the
	// engine and as a multiplier here, the same stand-in v_shade uses. The
	// epsilon keeps an exactly-explored corner on row 32 (8-bit linear
	// filtering lands a hair under 32.0 otherwise).
	surface *= exp2(2.2 * (floor(v_fog + 0.01) - fade_identity) / 16.0);
#endif

	// The original's sea is a matte paletted surface: no specular, no gloss.
	// SPECULAR is killed outright on the engine-coloured path below, so this
	// only ever reaches the vertex-colour ramp fallback.
	ROUGHNESS = land_roughness;

	// TERRAIN IS UNLIT. There is no runtime directional light on the original's
	// ground at all: its sun is baked per CELL into the colour (bigf0's U axis,
	// GlobeMesh.cell_light_at), and the only per-vertex term left is the fade0
	// row applied just above — which for land is the identity. Adding a Godot
	// sun on top of that shades the same surface twice; it used to keep a 15%
	// share (engine_shading 0.85) so shadows and the detail bump would still
	// register, and that share is exactly the double-lighting.
	//
	// So the whole engine-coloured surface goes to EMISSION, which no light
	// touches, ALBEDO goes to zero (killing diffuse AND the ambient term), and
	// SPECULAR goes to zero with it — a specular lobe does NOT go through
	// ALBEDO, so leaving it set would keep adding a white highlight to an
	// otherwise unlit surface. That additive lobe is exactly what
	// docs/formats/water.md measured on the sea: (90.4, 21.9, 10.2) where bigf0
	// says (89.7, 14.2, 0.5), +8 to +10 on the two near-black channels.
	//
	// What still WANTS Godot's lights is the vertex-colour RAMP fallback (no
	// converted bigf0, or --gfx ground_colour=ramp), which is our own invented
	// palette and was never a shaded value. engine_shading < 1 keeps that A/B
	// reachable; it is 1 by default because 1 is what the engine draws.
	float water_engine = (use_bigfade && water_bigfade) ? 1.0 : 0.0;
	float from_engine = (use_bigfade ? engine_shading : 0.0)
		* mix(water_engine, 1.0, land_mask);
#ifdef TERRAIN_LAVA
	// Lava crust: a second pass over the final ground pixel, AL0 block 15 =
	// fade to black at opacity a/15. Land only.
	surface *= 1.0 - lava_alpha(UV) * land_mask;
#endif
	// The ground markers, on the FINAL ground colour (after the engine shade):
	// the original blends its marker poly over the drawn pixel.
	if (marker_on) {
		vec2 mg = mod(UV, 128.0);
		vec4 mc = texelFetch(marker_cells, ivec2(floor(mg)) & ivec2(127), 0);
		if (mc.a > 0.5) {
			vec2 puv = marker_piece_uv(int(mc.g * 255.0 + 0.5), fract(mg));
			// Half a texel in from every edge (0.5 / -0.5 at 0x5dd324/0x5dd32c).
			puv = (0.5 + puv * 31.0) / 32.0;
			float layer = floor(mc.r * 255.0 + 0.5);
			float ma = texture(marker_sheet,
				vec2(puv.x, (layer + puv.y) / marker_layers)).a;
			// Blocked: the vertex colour 0xffff2020 MODULATEs the texel, an
			// 8-bit multiply.
			vec3 mrgb = mc.b > 0.002
				? marker_rgb * vec3(1.0, 32.0 / 255.0, 32.0 / 255.0) : marker_rgb;
			surface = srgb_to_linear(mix(linear_to_srgb(surface), mrgb, ma));
		}
	}
	if (drag_on) {
		// Band-frame distances (grid units) along the two edges. Taken
		// OUTSIDE the branch below: derivatives in divergent control flow are
		// undefined. The offset is wrapped to the nearest copy of the anchor.
		vec2 dd = UV - drag_o;
		dd -= 128.0 * floor(dd / 128.0 + 0.5);
		float l1 = max(length(drag_e1), 1e-6);
		float l3 = max(length(drag_e3), 1e-6);
		float ds = dot(dd, drag_e1) / l1;
		float dt = dot(dd, drag_e3) / l3;
		// Band coordinates per screen pixel: J maps a pixel step (x, y) to (s, t).
		vec2 jx = vec2(dFdx(ds), dFdx(dt));
		vec2 jy = vec2(dFdy(ds), dFdy(dt));
		if (drag_style == 1) {
			surface = drag_glow(surface, ds, dt, l1, l3, jx, jy, mod(UV, 128.0));
		} else if (ds >= 0.0 && ds <= l1 && dt >= 0.0 && dt <= l3) {
			if (!drag_fill) {
				// drawn by render/DragBandFill.gd from the engine's mesh
			} else {
			// The interior is the engine's own plain-fill piece (tile 15),
			// one per cell, unturned: its 5..7 / 15 opacity is the 0.40 the
			// footage measures. It runs at full strength up to the edge.
			vec2 fuv = (0.5 + marker_piece_uv(0, fract(mod(UV, 128.0))) * 31.0) / 32.0;
			float fa = texture(marker_sheet,
				vec2(fuv.x, (marker_fill_layer + fuv.y) / marker_layers)).a;
			surface = srgb_to_linear(mix(linear_to_srgb(surface), marker_rgb, fa));
			}
		} else if (drag_edge) {
			float ea = drag_edge_alpha(ds, dt, l1, l3, jx, jy);
			surface = srgb_to_linear(mix(linear_to_srgb(surface), marker_rgb, ea));
		}
	}
#ifdef TERRAIN_VFX_LIGHTS
	// OURS: the spell light field (render/VfxLights.gd), on the final ground
	// colour so it takes the ground's hue. Compiled out of the Faithful look.
	surface = vfx_apply(surface, v_vfx);
#endif
#if defined(TERRAIN_GROUND_FX) && defined(TERRAIN_GROUND_DEV)
	if (gfx_cloud > 0.0) {
		surface *= ground_cloud(UV, TIME);
	}
#endif
#ifdef TERRAIN_GROUND_PLUS
	// OURS: cloud shadows and the models' horizon haze, on land and sea alike.
	// VERTEX is the view-space position here, so -z is the view depth in cells.
	surface = gp_surface(surface, UV, -VERTEX.z);
#endif
#if defined(TERRAIN_HQ)
	{
		// Slopes lean a little further than they do, so terraces and banks read
		// from the play views as the baked shade made them read.
		vec3 hn = normalize(normalize(v_lnormal) * vec3(HQ_RELIEF, 1.0, HQ_RELIEF));
#ifdef TERRAIN_GROUND_DETAIL
		hn = normalize(hn + vec3(gp_hq_dn.x, 0.0, gp_hq_dn.y) * land_mask);
#endif
		hn = normalize(mix(vec3(0.0, 1.0, 0.0), hn, land_mask));
		ALBEDO = surface / mix(hq_sun_tint, vec3(1.0), HQ_GROUND_TINT);
		NORMAL = normalize((VIEW_MATRIX * vec4(hn, 0.0)).xyz);
		ROUGHNESS = 0.95;
		SPECULAR = 0.15 * land_mask;
#ifdef HQ_RAYS
		rt_spec = SPECULAR;
#endif
		IRRADIANCE = vec4(hq_ambient(hn, HQ_GROUND_TINT), 1.0);
#ifdef TERRAIN_GROUND_LIGHT
		FOG = hq_fog(gp_light_haze * asc_haze(-VERTEX.z - 12.4) * HQ_HAZE, length(VERTEX));
#endif
	}
#elif defined(TERRAIN_UNLIT) && defined(TERRAIN_SHADOWS)
	// The unlit colour goes out on EMISSION; ALBEDO is what light() scales
	// down in shadow (final = ALBEDO * DIFFUSE_LIGHT + EMISSION, and
	// DIFFUSE_LIGHT is only ever <= 0 here).
	EMISSION = surface;
	ALBEDO = surface;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
#elif defined(TERRAIN_UNLIT)
	// from_engine is 1 on every fragment of this variant (see the header), so
	// the split below would send everything to EMISSION and light nothing.
	ALBEDO = surface;
#else
	ALBEDO = surface * (1.0 - from_engine);
	EMISSION = surface * from_engine;
	SPECULAR = 0.15 * (1.0 - from_engine);
#endif

	// disp0 already carries the original's relief, in its own column term — the
	// engine's `col = L + ((disp_diag - disp) >> 2)` IS the ground's bump. The
	// BL320 normal map is a DIFFERENT detail field at tiles_per_cell repeats
	// per cell, so laying it over disp0 ground stamps a second, regular pattern
	// on top of the first. Same reasoning as `grain = 1.0` above.
#ifndef TERRAIN_ENGINE_GROUND
	if (use_normal_map && land_mask > 0.0 && !use_disp) {
		// Renormalise about the FLAT normal, so stochastic blending restores
		// the bumps it averages away rather than the texture's mean colour.
		const vec3 FLAT = vec3(0.5, 0.5, 1.0);
		vec3 ng;
		vec3 nd;
		if (detail_stochastic) {
			ng = stochastic(grass_nrm, tuv, ddx, ddy, FLAT);
			nd = stochastic(dirt_nrm, tuv, ddx, ddy, FLAT);
		} else {
			ng = textureGrad(grass_nrm, tuv, ddx, ddy).rgb;
			nd = textureGrad(dirt_nrm, tuv, ddx, ddy).rgb;
		}
		vec3 tn = mix(ng, nd, w) * 2.0 - 1.0;
		tn.xy *= normal_strength * land_mask;
		NORMAL = normalize(cotangent_frame(NORMAL, VERTEX, tuv) * normalize(tn));
	} else if (detail_bump && land_mask > 0.0 && !use_disp) {
		// Central differences on the texture's luminance, one texel apart at
		// this cell's scale. NORMAL_MAP wants tangent space; the mesh has no
		// tangents, so perturb the view-space normal directly instead.
		float t = 1.0 / 32.0;
		float lx = luma(textureGrad(grass_tex, tuv + vec2(t, 0.0), ddx, ddy).rgb)
			- luma(textureGrad(grass_tex, tuv - vec2(t, 0.0), ddx, ddy).rgb);
		float ly = luma(textureGrad(grass_tex, tuv + vec2(0.0, t), ddx, ddy).rgb)
			- luma(textureGrad(grass_tex, tuv - vec2(0.0, t), ddx, ddy).rgb);
		vec3 du = normalize(dFdx(VERTEX));
		vec3 dv = normalize(dFdy(VERTEX));
		NORMAL = normalize(NORMAL - (du * lx + dv * ly)
			* bump_strength * land_mask);
	}
#endif
}

#if defined(TERRAIN_UNLIT) && defined(TERRAIN_SHADOWS)
// Shadow only: the fill light has no shadow map (ATTENUATION 1) and adds 0.
void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		DIFFUSE_LIGHT -= vec3(shadow_strength * (1.0 - ATTENUATION));
	}
}
#endif
#endif   // TERRAIN_SHADOW_PASS
