extends RefCounted
#
# Graphics/display settings, persisted to user://settings.cfg.
#
# Everything here is an ENHANCEMENT over the 1998 original, which had none of
# it. Each is a toggle; `preset = "faithful"` turns the lot off in one go so the
# original look stays available as the reference.
#
# Verification override, no config file needed:
#   godot --path . -- --gfx msaa=0 --gfx sky=flat

const PATH := "user://settings_v2.cfg"
# The config file in use: PATH, except where a test points it elsewhere.
var path := PATH

# --- Defaults ---------------------------------------------------------------
# How the 128x128 toroidal grid is PROJECTED for rendering. "flat" is the
# original's own model: a flat world of SQUARE cells, drawn rebased around the
# camera focus so the torus seam is never visible, with the famous curvature
# applied per-view as the engine's screen trick (y_drop = dist^2 * K, K from
# VCONFIG0 via gamedata/camera.json). "globe" is the literal sphere this
# project rendered first — kept reachable because a whole-planet space view is
# its future role, and because A/B against it is how the flat path was
# verified. The sphere's ~2:1 cell anisotropy (128 cells wrap the equator but
# also span pole-to-pole) is what made the reincarnation ring oval and N-S
# scrolling run twice the E-W cell rate.
var world := "flat"
# VERIFICATION HOOK: multiplies the flat world's per-view curvature K. 1.0 is
# the engine's own value; 0 renders a truly flat world at any zoom, larger
# values exaggerate the drop so a screenshot can prove the vertex path runs.
var curve_scale := 1.0
var msaa := 2               # 0=off 1=2x 2=4x 3=8x  (3D multisampling)
var fxaa := false           # cheap post AA; softens, use with msaa=0
var taa := false            # temporal AA; ghosts on fast camera moves
# Directional shadows are OFF by default since 2026-08-02: on the standard
# art path they are visually INERT — terrain, models and sprites are all
# unlit, so nothing on screen can receive one (pixel-diffed on/off at an
# identical sim tick: the delta was smaller than run-to-run noise) — while
# cascade re-renders DOUBLE the frame cost whenever terrain deforms
# (33->91fps mid-reincarnation at 720p, PERF harness). The original casts
# no real-time shadows either, so off is also the faithful reading. The
# toggle stays for the shaded FALLBACK materials (ramp terrain, scaffold,
# placeholder props) — the only receivers in the project.
# ON by default again since 2026-11-18 (Ascension; Faithful forces it off):
# the unlit ground now RECEIVES them (terrain.gdshader TERRAIN_SHADOWS, a
# darken-only pass that leaves unshadowed ground at today's pixel), the 3D
# people cast, and the terrain itself never casts, so a deforming chunk no
# longer dirties a cascade. Measured on level 2025 at 1080p: +0.15 ms a frame.
var shadows := true
# A `shadows` saved before that change is a stale `false` written by every
# save, not a choice: it is honoured only when this marker was saved with it.
const SHADOWS_REV := 2
var _shadows_saved_ok := false
var glow := true            # subtle bloom on snow peaks and stars
# "textured" draws the ground with the ORIGINAL game's BL320 art; "flat" is the
# invented vertex-colour ramp it replaced, kept as the no-gamedata fallback.
var terrain := "textured"
# Which of the 36 per-world asset sets colours the ground. "auto" takes it from
# the LEVEL, which is where it actually lives: byte +96 of the level's .hdr,
# traced through the original's loader to set_theme (sim/LevelHeader.gd).
# Setting a letter here overrides that, which is how themes get compared.
var terrain_theme := "auto"
var terrain_detail := true  # repeat-breaking + per-pixel bump; ours, not 1998's
var terrain_scale := 3.0    # ground tiles per terrain cell (grain size)
# "enhanced" = upscaled tiles + normal maps from tools/enhance_textures.py;
# "original" = the raw 32x32 texels the game shipped.
var terrain_quality := "enhanced"
# Where ground COLOUR comes from. "bigfade" = the game's own bigf0 texture
# (decoded 2026-07-29), sampled as bigf0[altitude + 140][64] per fragment by
# the textured path and as a baked 1x1024 ramp by the flat one; "ramp" = the
# hand-tuned colour constants in GlobeMesh matched to the video before bigf0
# was understood.
#
# DEFAULT IS "bigfade" — the engine's own table, as of 2026-07-30.
#
# It was switched to bigfade on 2026-07-29, reverted the same day, and is now
# back. Worth understanding why, because the revert was the right call on the
# evidence available and the second switch rests on different evidence.
#
# The revert: bigfade was made default off a MEAN-colour fit, the playtester looked at it
# and said the ground was sand where level 1 should be grass. A mean can match
# while the spatial structure is wrong, so the report beat the statistic.
#
# What actually settled it: the colour path was checked against the engine's own
# arithmetic instead of against a video. `V = altitude + 150` and the per-cell
# light column come from D3DPopTB.exe, not from a community source, and on flat
# test worlds at known altitudes our render matches the engine's own output to
# 2-5 RGB units per channel at 40/120/220/340. Shown the two side by side, the playtester
# picked bigfade: "the one on the right looks much more like the original game,
# maybe slightly more green in the actual game". That residual green is an open
# question, tracked in docs/history/BLOCKERS.md — it is not a reason to keep a hand-tuned
# ramp standing in for the shipped data.
#
# The old measurements said theme c "does not turn green until altitude 344",
# which is true and was never the problem: level 1's ground IS mostly sand in
# the original. The ramp's green was our invention.
#
# "ramp" stays reachable with --gfx ground_colour=ramp for A/B.
var ground_colour := "bigfade"
# Rows of bigf0 per unit of level-file altitude — the open question in
# docs/history/BLOCKERS.md, exposed so it can be tested by rendering.
var ground_alt_scale := 1.0
# Which LIGHT column of bigf0 stands for lit ground. 0 overrides nothing and
# takes the converter's flat_u (64). The engine's real ground light comes from a
# per-cell byte, and fitting the reference video says it is far darker than 64
# — see docs/history/BLOCKERS.md.
var ground_light := 0.0
# Where the ground's GRAIN comes from. "disp0" is the original's own detail
# field, which is what the engine actually composes its ground from; "bl320" is
# the grass/dirt tile luminance we used as a substitute before that was known.
# Default disp0 since 2026-07-30: the engine's tile builder never reads a BL320
# page for ground at all, so bl320 grain was always a stand-in. Reachable with
# --gfx ground_grain=bl320.
var ground_grain := "disp0"
# Reconstruct the ground the way the engine's tile builder does — a lattice of
# disp0 samples, each looked up in bigf0, blending the COLOURS — rather than
# filtering the displacement and looking up once. Off reverts to the older
# filter-first path, which is what makes an A/B possible.
var ground_recon := true
# Samples per cell of disp0 — and it turns out to be an OPTION of the original,
# not a fixed number. The Options menu's "Landscape Detail" (bit 0x80000000 of
# 0x895da4) picks the D3D tile builder: Low (the compiled default) runs the
# inline builder that copies every OTHER disp0 texel into a 16x16 tile
# (`add edi, 2`, 0x4beba0; tile = idx << 8), High calls FUN_004bf860, which
# copies a 33x33 window and reads EVERY texel into a 32x32 tile (idx << 10;
# the switch at 0x4be75c / 0x4be857, decoded 2026-10-13). So 16 is Low and 32
# is High. 0 (the default) follows `landscape_detail_high`; `--gfx
# ground_lattice=<n>` still forces a value for A/B renders.
var ground_lattice := 0.0


# The lattice the terrain shader is given (see ground_lattice).
func disp_lattice() -> float:
	if ground_lattice > 0.0:
		return ground_lattice
	if ground_detail == "high":
		return 32.0
	return 32.0 if landscape_detail_high else 16.0


# The footprint wear grid, in texels a cell. The engine's is the tile's own
# (16 Low, 32 High; docs/formats/footprints.md 4.1), which at High spreads each
# stamp over four texels and leaves trails ~1/5 as bright. footprint_grid "low"
# (Ascension) counts wear on the Low grid whatever the ground's detail.
func foot_lattice() -> float:
	if footprint_grid == "low" and ground_lattice <= 0.0:
		return 16.0
	return disp_lattice()
# cliff0, the engine's third ground stage: a remap of bigf0's palette INDEX,
# keyed on the cell's local relief (docs/formats/landscape.md). On by default
# because it is what the original does, and because its row 0 is the exact
# identity — flat ground is bit-for-bit unchanged either way, so the toggle
# only exists to A/B the slopes.
var ground_cliff := true
# THE ROCK BLEND (OURS, Ascension): steep faces mixed toward BL320 tile 78 as
# triplanar stone above a slope threshold (terrain.gdshader `cliff_amount`).
# The engine draws no such overlay — its only steepness term is cliff0, the
# per-cell relief row above (ground_cliff) — so Faithful turns it off.
# "on" | "off"; Faithful "off".
var rock_blend := "on"
# The software build's LAVA CRUST (docs/formats/landscape.md, alavaa): a moving
# black mottle over ground burning hotter than 170. The D3D build never draws
# it, so it is an enhancement: "crust" (opt-in) or "off" (default, faithful).
# OFF by default since 2026-10-24: over a whole Volcano's flow the 0.315-mean
# black mottle read as "too many black bits" against the retail (D3D) game,
# whose lava is cliff0's burn rows alone — glowing red to yellow, no crust.
var lava := "off"
# VERIFICATION HOOK, -1 = off. Forces every cell's relief byte to this value, so
# a FLAT world (uniform altitude, uniform light) can be rendered at a chosen
# cliff row and compared against tools/engine_ground.py. Without it the only way
# to see a cliff row is to build a slope, and a slope moves the altitude and the
# light at the same time — three variables at once, which is how you end up
# "verifying" a remap against a colour it never produced.
var ground_relief := -1
# Where the SEA's colour comes from. "bigfade" is the engine's own answer: a sea
# cell is terrain like any other, sampled from bigf0 at row base 75 (open sea)
# or 150 (anything touching land) instead of the land-only 150 — read out of
# D3DPopTB.exe at 0x4be8ea, and out of the expansion's separate build at
# 0x4d15d3. "constants" is the pair of blues we sampled off a level-1 video
# capture and painted onto all 36 themes, kept for A/B.
#
# The reason this matters is falsifiable and was checked: theme 'u' (Inferno)
# has ORANGE water in bigf0 and rendered blue under the constants. Nobody tints
# it — wiring the band correctly is the whole change.
var water := "bigfade"
# The sea's WAVE, from data/watdisp.dat. Not an enhancement — the engine's own
# terrain vertex builder replaces every water vertex's height and shade with it
# (GlobeMesh's wave section), so this is on in every path including
# preset=faithful.
#
# It is a VERIFICATION HOOK, in the same spirit as ground_relief: with the wave
# running, a sea pixel is bigf0's row multiplied by a per-cell fade0 level in
# 0.5x..1.0x, so the mean over an all-sea world is NOT bigf0's flat row.
# --gfx water_wave=0 pins the surface flat so tools/verify_water_colour.sh can
# compare one variable against tools/engine_ground.py.
var water_wave := true
# THE SEA'S LOOK (OURS, Ascension). "original" is the sea exactly as the engine
# draws it (bigf0 rows, watdisp wave) and is the faithful value. "stylised"
# layers shoreline foam, a distance-to-land shallows gradient tinted from the
# level's own bigf0 sea, a per-pixel watdisp shade and a restrained grazing sky
# tint / glint on top (render/water_stylised.gdshaderinc, behind the build-time
# TERRAIN_WATER_STYLISED define). "modern" is a separate surface in the style of
# a contemporary Godot game (render/ModernWater.gd: normal maps, small Gerstner
# waves, fresnel sky reflection, sun glints, depth-texture shallows, foam) over
# a render-side-sunk sea floor. The two Ascension styles exist side by side for
# comparison.
var water_style := "stylised"
# THE COAST'S LOOK (OURS, Ascension). "original" is the land side of the
# shoreline exactly as the engine draws it (bigf0's low rows, the cell-stepped
# edge) and is the faithful value. "stylised" lays a smooth beach band in the
# level's own low-ground bigf0 colours and a darker wet-sand strip at the
# waterline on the land side; with the stylised sea it also smooths the visible
# coastline off the cell grid and lets the foam wash up and wet the sand
# (render/coast_stylised.gdshaderinc, build-time TERRAIN_COAST_STYLISED). The
# simulation's coast is untouched: land is still exactly alt > 0.
var coast_style := "stylised"
# THE SHORE'S WAVES (OURS, Ascension; the stylised sea only). "surf" (the
# Ascension default, render/shore_surf.gdshaderinc, build-time
# TERRAIN_SHORE_SURF): swells that are born faint offshore, slow and steepen as
# they come in, whiten where they break, leave foam that dissolves, and run up
# the sand and drain back; two trains of about 7 s and 4 s with every wave its
# own size. "lapping" is the stylised sea's earlier shore (one thin line every
# 1.8 s), kept for A/B. No effect under the original or modern seas, so the
# faithful look never compiles either.
const SHORE_WAVES_CHOICES := ["lapping", "surf"]
# The Ascension page offers no choice since 2026-11-14 (surf only); "lapping"
# stays for --gfx A/B checks.
var shore_waves := "surf"
# The Blast spell's look (OURS, render/BlastVfx.gd). Draw only: every beat (launch,
# flight, impact turn, knock, shockwave, scorch) is the sim's. "original" is the
# decoded sprites; "upscaled" the same frames at 4x (tools/upscale_blast_sprites.py);
# "particles" a modern additive fireball + embers, ground ring, debris and flash;
# "stylised" a toon take (chunky flame, puffy smoke, crisp star and ring).
const BLAST_VFX_CHOICES := ["original", "upscaled", "particles", "stylised"]
var blast_vfx := "particles"
# The Lightning spell's look (OURS, render/LightningVfx.gd, Main._draw_bolts). Draw
# only: the shot, the strike turn, the bolt's decoded polyline, the damage and the
# scorch are the sim's. "original" is the decoded white ribbon + screen forks.
# "glow" redraws the same polyline as an additive bolt (white-hot core, blue
# halo, flicker) with glowing forks. "strike" adds the ground strike: flash, ring,
# sparks, embers and lingering smoke. "storm" is "strike" plus the sky and the
# surrounding land lit by the flash.
const LIGHTNING_VFX_CHOICES := ["original", "glow", "strike", "storm"]
var lightning_vfx := "storm"
# The "original" bolt's stroke profile (Main._bolt_quad). "flat" — the engine's
# hard line, 0xc8ffffff over the whole quad (0x46b142): Faithful. "soft" — OURS:
# the same white faded to alpha 0 over the outer 55% of the half-width
# (LightningBolt.CORE_FRACTION), against aliasing at modern resolutions.
const LIGHTNING_STROKE_CHOICES := ["flat", "soft"]
var lightning_stroke := "soft"
# The SPELL SHOT's look (OURS, render/vfx/SpellShotVfx.gd): the travelling bolt
# every spell but Blast throws, and the reincarnation rite's tracer. Draw only:
# the flight, its speed, lead, jitter draws and impact turn are the sim's.
# "original" is the decoded sparks; "ribbon" one glowing rope tinted per spell,
# with a head, launch and arrival flash; "motes" sheds glowing motes and sprays
# sparks at the arrival; "weave" twists three strands round a fainter core;
# "sparkle" is the original's spark chain made finer (a small twinkling glint
# per decoded trail point, a pixel-thin thread, a bright head; no rope);
# "plume", the default, is the Meteor's tapering trail made small.
const SPELL_SHOT_VFX_CHOICES := ["original", "ribbon", "motes", "weave", "sparkle", "plume"]
var spell_shot_vfx := "plume"
# The REINCARNATION RITE's look (OURS, render/vfx/RiteVfx.gd): the shaman's
# level-start or rebuild rite at her site. Draw only: the cast, the 21 thinks of
# the flatten, the 32 heads' polar, the stone shots, each stone's arrival turn,
# rise and sound are the decoded rite's under either value. "original" is the
# decoded sprites (the SPARKLE ring and its trail copies, the spark-chain shots,
# 32 burst pieces and a dust puff per stone). "ascension" draws the ring as
# light on the ground with 32 standing glints and rising motes, the shots as
# the rite's own cord of light, and each stone breaking up through the earth
# (cracks lit from below, clods, crumbling soil, warm dust, a light camera
# impulse through camera_impulse); and marks the rite's own flatten lightly in
# the disturbed-earth field, so the levelled disc is not left looking ploughed.
const RITE_VFX_CHOICES := ["original", "ascension"]
var rite_vfx := "ascension"
# DEATH AND THE SPIRIT'S ASCENT (OURS, render/vfx/SpiritVfx.gd), for people
# drawn as 3D models (unit_model "meshy"). Draw only: the soul's FALL / LAY /
# RISE / ASCENT phases, its timers and its z are the sim's (sim/Souls.gd).
#   "original" — the original's soul sprites take over at the death. Faithful.
#   "spirit"   — the 3D body plays its death clip and lies for the decoded LAY
#                time; a translucent tribe-coloured copy of the person gets up
#                out of it and rises on the soul's own path, with a soft light
#                shaft, a pool of light and motes; the body sinks away.
#   "light"    — the 3D body and the light, without the spectral figure.
const DEATH_VFX_CHOICES := ["original", "spirit", "light"]
var death_vfx := "spirit"
# Which fall the 3D body plays when death_vfx draws it (render/vfx/DeathClips.gd):
#   "varied" — the cause's clip (lightning, fire, Blast, the swarm, a blow) or, for any other
#              death, one of the generic falls picked by a hash of the person's own id
#   "single" — the one older Mixamo fall, for everyone. Faithful (the sprites fall anyway).
const DEATH_CLIPS_CHOICES := ["single", "varied"]
var death_clips := "varied"
# What the rite's stone shots draw under rite_vfx=ascension (inert under
# "original"): "sparkle" the original's spark chain made finer (the
# spell_shot_vfx look of that name, in the spark's own gold); "cord" the
# earlier thick cord of light, kept for A/B only (--gfx rite_rope=cord; it has
# no Options row).
const RITE_ROPE_CHOICES := ["sparkle", "cord"]
var rite_rope := "sparkle"
# The light round each stone as it starts to rise, under rite_vfx=ascension:
# "sparks" the original's pale burst redrawn (the default), "glow" the earlier
# half-second pool of light, kept to compare against. --gfx rite_marker=...;
# no Options row, not a look key: rite_vfx gates it.
const RITE_MARKER_CHOICES := ["glow", "sparks"]
var rite_marker := "sparks"
# PROTOTYPES on top of spell_shot_vfx=sparkle (OURS, under review; inert under
# every other spell-shot look, and the rite's chain never takes them):
# "glow" HDR cores for the environment glow and a soft fade against the scene,
# "light" the head lights the ground (vfx_lights), "character" a shed glint per
# trail point moved by the spell's family, "burst" a landing ring and star
# spray per spell, "all" every one (render/vfx/SpellShotVfx.gd PLUS_CHOICES).
# A look key with its own row ("Sparkle extras") on the Ascension page's Spells
# tab since 2026-11-15; default off (the spell shot stays "motes").
const SPARKLE_PLUS_CHOICES := ["off", "glow", "light", "character", "burst", "all"]
var sparkle_plus := "off"
# The FIRE spells' looks (OURS, render/vfx/FirestormVfx.gd, render/vfx/VolcanoVfx.gd).
# Draw only: every meteor, flame, cone height, lava byte, rock and fireball is
# the sim's. Firestorm: "meteors" a white-hot head with a streak and a scorching
# impact; "inferno" adds the storm's heat glow on the ground, smoke columns and
# drifting embers; "skyfire" adds a smoke-darkened sky lit red from below.
# Volcano: "lava" flowing, glowing lava with a cooling crust over the burning
# cells; "eruption" adds the ash plume, lava fountain, trails on its bombs and
# heat haze; "inferno" adds the ash-darkened sky lit by the crater; "flow" is
# eruption with the lava as a liquid flowing down the sim's downhill directions
# (the Ascension default).
const FIRESTORM_VFX_CHOICES := ["original", "meteors", "inferno", "skyfire"]
var firestorm_vfx := "skyfire"
const VOLCANO_VFX_CHOICES := ["original", "lava", "eruption", "inferno", "flow"]
var volcano_vfx := "flow"
# BURNING BUILDINGS and BURNING PEOPLE (OURS; render/vfx/BuildingFireVfx.gd,
# render/vfx/PersonFireVfx.gd). Draw only: the flames' course (BuildingFire's
# decoded 135 turns), the burn, the teardown and the people's blast_timer are
# the sim's. "original" is the decoded obj012 fire panels / puff sprite runs.
# "flames": noise-shaped flame tongues that climb the walls as the fire grows,
# embers, and heat light on the walls and ground (on a person: tongues on the
# body and a trail of embers). "blaze" adds a smoke column and charring that
# spreads over the building (on a person: a smoke trail).
# "volume": the blaze's smoke and charring with a real simulated fire, drawn in
# 3D (render/vfx/SimFire.gd, docs/ascension/fire.md); Ascension's since beta 10.
const BUILDING_FIRE_VFX_CHOICES := ["original", "flames", "blaze", "volume"]
var building_fire_vfx := "volume"
# The smoke over a burning building and a ruin, wherever those are ours: "volume"
# is a simulated column (render/vfx/SimSmoke.gd), "puffs" the older flat puffs.
# No row (rule 5): nobody would turn it off inside Ascension.
var fire_smoke := "volume"
# Burning people: Faithful or Ascension (flames on the body, embers, smoke trail).
# The old "flames" choice (blaze without the smoke) was dropped 2026-12-06 and
# a stored "flames" now reads as "blaze".
# "volume" is the same with the 3D fire on him (2026-12-26); a stored "blaze" reads as it.
const PERSON_FIRE_VFX_CHOICES := ["original", "blaze", "volume"]
var person_fire_vfx := "volume"
# THE ORIGINAL'S FIRE PANELS (OURS; render/model_fire_flames.gdshader). The
# Vault of Knowledge's bowls and crown, the temples, the firewarrior huts, the
# Guard Post's pit: PolyDrawMode 0x20 faces on ANIBL block 92. "original" is
# the decoded 32x32 pixel-art frames; "flames" draws a real fire on the SAME
# faces, shaped by the same frame (so it is lit exactly when, and where, the
# original is) but smooth, noise-driven and coloured like a burning building.
# "volume" stands a small simulated 3D fire at each instead (PanelFires.gd).
const PANEL_FIRE_VFX_CHOICES := ["original", "flames", "volume"]
var panel_fire_vfx := "volume"
# The Tornado's look (OURS, render/TornadoVfx.gd). Draw only: the column's 16
# segment points, their widths and tints, the foot's path and every person or
# piece it carries are the sim's. "original" is the decoded ring sprites.
# "dust" keeps those rings and adds a swirling dust skirt and orbiting debris.
# "funnel" redraws the column as a smooth two-shell funnel of rotating, rising
# dust (layered noise) through the same points, with a skirt at the foot.
# "storm" is "funnel" plus debris, a ground shadow and dust left in its wake.
const TORNADO_VFX_CHOICES := ["original", "dust", "funnel", "storm"]
var tornado_vfx := "storm"
# The Swarm's look (OURS, render/SwarmVfx3D.gd). Draw only: every insect's
# point, colour and visibility is the sim's (sim/Insects.gd). "original" is the
# decoded marks (block or D3D moth, Settings.insects). "flutter" draws a small
# winged insect at each mark plus more buzzing round it, wings flickering,
# gliding between turns. "cloud" adds motion streaks, a faint dark haze
# through the cloud and its shadow on the ground.
const SWARM_VFX_CHOICES := ["original", "flutter", "cloud"]
var swarm_vfx := "cloud"
# THE SPELL CLOUDS (OURS, render/SpellCloud.gd): one soft, billowing cloud
# component shared by every spell that draws a cloud: Lightning's (and so each
# storm bolt's), the Thunderstorm's and Hurricane's decks, the Tornado's parent
# cloud. "ascension" is the volumetric puffs (inner lightning flicker, a soft
# moving shadow on the ground); "original" keeps the decoded cloud sprites (and
# the Ascension storms' first flat decks) exactly as they were. Live: a spell in
# progress swaps on its next drawn frame (a Lightning cloud already in flight
# finishes as the sprite it started as).
const SPELL_CLOUDS_CHOICES := ["original", "ascension"]
var spell_clouds := "ascension"
# The cloud a Lightning bolt falls out of (OURS, no row; docs/ascension/lightning_cloud.md):
# "volume" = a small thunderhead with real depth, "puffs" = the older heap of flat puffs.
var bolt_cloud := "volume"
# QUALITY (OURS; its row sits under the page's master Look row, choose_quality;
# docs/ascension/high_quality_plan.md).
# "high" = the Ascension look under real light: the ground, models, people and
# clutter are lit by Godot's sun with cast shadows, a sky light, ambient occlusion
# and bounced colour, with every baked shade taken out. "standard" = as before.
# Never the default: it takes about twice as long to draw.
const QUALITY_CHOICES := ["standard", "high"]
var quality := "standard"
# How High's sun shadows are made (OURS, no row; docs/ascension/ray_tracing.md).
# "traced" = one ray a pixel on a Mac that can (render/SunRays.gd), shadow maps
# anywhere else; "maps" = Godot's shadow maps everywhere.
var sun_shadows := "traced"
# The Ascension Hurricane's cloud STYLE (only read while spell_clouds is not
# "original"): "puffs" = the first pass's volumetric cumulus, spread loosely over
# the original's whole swirl with gaps and thinning toward the rim; "bands" = the
# v2 streaming spiral bands. storm1..storm5 = the 2026-11-17 candidates (dense dark
# spiral bands into a clear eye with a towering eyewall, lit undersides, inner
# lightning; SpellCloud.HURRICANE_NAMES, docs/ascension/hurricane_cloud_grid.jpg).
# Puffs and bands are both built; a storm look is built when chosen (live: the
# cloud rebuilds on the next frame).
const HURRICANE_CLOUDS_CHOICES := ["volume", "deck", "puffs", "bands", "storm1", "storm2", "storm3", "storm4", "storm5", "winds", "winds2"]
var hurricane_clouds := "volume"    # not a row: one cloud with depth (docs/ascension/hurricane.md); --gfx reaches the rest ("deck" = the flat decks)
# The Ascension Thunderstorm's cloud SHAPE: "tower" (the default since 2026-11-16) =
# a cumulonimbus anvil high over the strike, rain falling from its flat dark base
# (SpellCloud.THUNDER_DEFAULT_SHAPE / _RENDER; docs/ascension/thunder_cloud_anvil_grid.jpg);
# "deck" = the first flat slate deck. The dev env vars THUNDER_CLOUD_VARIANT /
# THUNDER_CLOUD_RENDER still override the tower for comparison sheets. Both are
# built, so it swaps live.
const THUNDER_CLOUDS_CHOICES := ["tower", "deck"]
var thunder_clouds := "tower"
# The EARTH spells' looks (OURS, render/vfx/*Vfx.gd driven by render/vfx/EarthVfx.gd).
# Draw only: every altitude, rift, dust turn and swallow is the sim's. "original"
# is the decoded sprites; the others add particles, ground decals and light.
const QUAKE_VFX_CHOICES := ["original", "dust", "rift"]
var earthquake_vfx := "rift"
const EROSION_VFX_CHOICES := ["original", "dust", "torrent"]
var erosion_vfx := "torrent"
const FLATTEN_VFX_CHOICES := ["original", "dust", "press"]
var flatten_vfx := "press"
const BRIDGE_VFX_CHOICES := ["original", "dust", "earthworks"]
var landbridge_vfx := "earthworks"
const SWAMP_VFX_CHOICES := ["original", "murky", "misty"]
var swamp_vfx := "murky"
# The PEOPLE spells' looks (OURS, render/vfx/*Vfx.gd, driven by
# render/vfx/PeopleVfx.gd). Draw only: who is shielded, lusted, hypnotised or
# invisible, who converts and when the shaman teleports are the sim's.
# "original" is the decoded sprites; the rest are ours.
const INVISIBILITY_VFX_CHOICES := ["original", "shimmer", "cloak"]
var invisibility_vfx := "shimmer"
const SHIELD_VFX_CHOICES := ["original", "rings", "bubble", "flames", "wards"]
var shield_vfx := "rings"
const BLOODLUST_VFX_CHOICES := ["original", "pulse", "rage"]
var bloodlust_vfx := "rage"
const HYPNOTISM_VFX_CHOICES := ["original", "stars", "swirl"]
var hypnotism_vfx := "stars"
const CONVERT_VFX_CHOICES := ["original", "radiant", "halo"]
var convert_vfx := "radiant"
const TELEPORT_VFX_CHOICES := ["original", "flash", "beam"]
var teleport_vfx := "beam"
# The SUMMONS spells' looks (OURS, render-only; render/GhostArmyVfx.gd,
# render/AngelVfx.gd, render/ArmageddonVfx.gd). Draw only: every beat is the
# sim's. "original" is the decoded draw (own ghosts at the 85/255 blend; the
# angel's morph model and sparkles; Armageddon's puffs, shake and spin).
# Ghost Army: "glow" a cold halo on the caster's own ghosts (an enemy's still
# look real, as in the original); "wisps" adds rising spectral wisps and a
# summoning column; "spectral" adds a mist at the feet and a breathing glow.
const GHOST_ARMY_VFX_CHOICES := ["original", "glow", "wisps", "spectral"]
var ghost_army_vfx := "spectral"
# Angel of Death: "glow" an ethereal rim light on the model; "shroud" a dark
# smoke aura and trail; "harbinger" both, plus embers and a summoning vortex.
const ANGEL_VFX_CHOICES := ["original", "glow", "shroud", "harbinger"]
var angel_vfx := "harbinger"
# Armageddon: "omen" a blood-red sky and haze while it runs; "gathering" adds
# the raise's dust and embers and a light column per person called to the
# arena; "apocalypse" adds falling ash and a sky that flickers with fire.
const ARMAGEDDON_VFX_CHOICES := ["original", "omen", "gathering", "apocalypse"]
var armageddon_vfx := "apocalypse"
# GROUND SCATTER (OURS, render-only; render/GroundScatter.gd): small grass
# tufts and wild flowers on green ground, pebbles and dry twigs on sandy
# ground, nothing on rock or steep cells, drawn at the two closest zoom views
# only. "on" (the Ascension look) or "off" (the faithful preset: the original
# has no ground clutter). Nothing in sim/ reads it.
var ground_scatter := "on"
# GROUND LOOK (OURS, Ascension; render-only, shader uniforms set by
# Main._apply_ground_look). Faithful values in LOOK_FAITHFUL.
#   ground_detail  "high" draws the ground at the original's High landscape
#                  detail (32 samples a cell) whatever the Option says;
#                  "option" follows landscape_detail_high, as the original.
#   footprint_grid "low" counts footprint wear on the 16 grid (see
#                  foot_lattice); "detail" uses the ground's own grid.
#   coast_rag      "eroded": the drawn waterline bitten into coves and islets
#                  (mild: speckle 0.35, out 0.6 cells); stylised coast only.
#   ground_cavity  "on": hollows darker, ridges lighter (SeaDistance alpha).
#   ground_moisture "on": the same hollows a little lusher and the ridges a
#                  little drier, on grass only (render/ground_fx.gdshaderinc).
#   worn_paths     "on": ground people keep crossing wears to the theme's own
#                  soil and grows back (render/GroundWear.gd).
#   disturbed_earth "on": ground whose altitude just moved shows as fresh
#                  turned soil and settles back (render/GroundDisturb.gd).
# The last four compile the terrain's ground pass (TERRAIN_GROUND_FX) and
# build its field whenever any of them is on, whatever water_style and
# coast_style say; with all four off neither exists.
var ground_detail := "high"
var footprint_grid := "detail"   # the engine's grid in Ascension too (2026-11-19; row removed)
#   footprint_soft "on": footprint wear read as a smooth field (render/
#                  terrain.gdshader TERRAIN_FOOT_SOFT): round, antialiased,
#                  frayed marks at the engine's strength, instead of its
#                  16-unit square texels. No row (not a taste choice); the
#                  look toggle and `--gfx footprint_soft=off` reach it.
var footprint_soft := "on"
var coast_rag := "eroded"
var ground_cavity := "on"
var ground_moisture := "on"
var worn_paths := "on"
#   worn_far       "on": worn paths read more strongly the smaller a cell is on
#                  screen (the far views), so a route stays visible from there.
var worn_far := "on"
var disturbed_earth := "on"
# THE GROUND, SECOND PASS (OURS, Ascension; render/GroundPlus.gd,
# render/ground_plus.gdshaderinc, docs/ascension/README.md "Ground v2").
# Render-only; each compiles into the terrain shader under its own define and
# out of it when off; Faithful values in LOOK_FAITHFUL. Flat world, bigf0 ground.
#   ground_macro    "on": slow lush / dry patches over tens of cells.
#   ground_edges    "on": grass ends in a crisp ragged fringe against soil. An
#                   OPTION (off by default): it reads the grass fraction off
#                   the drawn colour and is fragile on plains between the
#                   theme's soil and grass.
#   cloud_shadows   "on": soft cloud shadows drift over land and sea (still
#                   when sky_wind is off).
#   ground_contact  "on": soil aprons and soft shade under buildings, trees and
#                   stones (render/GroundContact.gd, a 256x256 torus field).
#   ground_shade    "ascension": the models' sun on the ground's smooth normal,
#                   the sky's cast in the shade and the models' horizon haze;
#                   "haze" (the default): the horizon haze alone, over the
#                   original's baked light; "engine": the original's baked
#                   per-cell light alone. The full relight is an option: it
#                   moves the lit side of every hill (docs/ascension/README.md).
#   ground_material "detail" (the Ascension default since 2026-12-06): grass /
#                   soil / sand / snow detail layers at the close views,
#                   height-blended; "original": the disp0 grain alone.
#                   Measured +1.1 ms a frame at 720p on level 3, for a gain
#                   seen at the closest views.
var ground_macro := "on"
var ground_edges := "off"
var cloud_shadows := "on"
var ground_contact := "on"
var ground_shade := "haze"
var ground_material := "detail"
# THE CINEMATIC SPELL LAYER, phase A (OURS; docs/ascension/research_cinematic_spells.md
# 5.1-5.3). All render-only; Faithful has all three off/original.
#   vfx_lights     "on": the spell effects light the unlit terrain, models and
#                  units (render/VfxLights.gd, vfx_lights.gdshaderinc); compiled
#                  out of every shader when "off" (the define is injected only
#                  while on, so the Faithful look pays nothing).
#   camera_impulse "off" | "reduced" | "full": a trauma shake on the DRAWN
#                  camera for big impacts (render/CameraImpulse.gd) - never the
#                  sim, the decoded CamShake, or the picking ray. Reduced halves
#                  the amplitude (a comfort setting; the harness pins it off).
#   spell_flash    "exposure": Lightning, Meteor and Sacrifice flash through the
#                  grade director's exposure spike (render/GradeDirector.gd)
#                  instead of a white full-screen rectangle; "rect" keeps the
#                  rectangle (Faithful's and the older Ascension look).
var vfx_lights := "on"
const VFX_LIGHTS_CHOICES := ["off", "on"]
var camera_impulse := "reduced"
const CAMERA_IMPULSE_CHOICES := ["off", "reduced", "full"]
var spell_flash := "exposure"
const SPELL_FLASH_CHOICES := ["rect", "exposure"]
# PHASE B (OURS; research_cinematic_spells.md 5.4 and section 4). Render-only; Faithful off.
#   ground_scars   "on": Firestorm, Blast, Meteor, Lightning, Volcano and Sacrifice
#                  leave soot, cooling embers and (Thunderstorm) wet ground that
#                  fade over time: one world-space texture the terrain's ground
#                  pass reads (render/GroundScar.gd, ground_fx.gdshaderinc, under
#                  TERRAIN_SCARS - compiled out when "off"). Never sim state,
#                  never saved. A ground look key (GROUND_LOOK_KEYS).
#   lightning_afterimage "on": a bolt's last polyline is held for ~0.2 s, widened
#                  and fading, when the strike ends (Main._tick_bolts).
#   spell_peak     "on": the Meteor and the Sacrifice get a darken-then-light beat
#                  through the grade director and a 3-frame VISUAL hold on the
#                  peak frame (the effect's own clock stops; the simulation, the
#                  input and the audio never pause).
#   firestorm_detail "on": the Firestorm's smoke is a few dark, depth-faded
#                  billows lit orange from below and each landing throws up a low
#                  crown of fire (needs firestorm_vfx = inferno / skyfire). The
#                  Firestorm's and the Volcano's smoke PALL follows spell_flash:
#                  "exposure" drives it as a held grade through the director
#                  (no screen rectangle), "rect" keeps the old rectangle.
var ground_scars := "on"
var lightning_afterimage := "on"
var spell_peak := "on"
#   spell_trails   "on": streaks drawn by Godot's Trail3D in the Ascension spells
#                  (sparks round the falling Meteor and pieces thrown from its
#                  strike, wind lines round the Hurricane). No row: --gfx only.
var spell_trails := "on"
var firestorm_detail := "on"
# PHASE C (OURS; research_cinematic_spells.md 5.5 and shortlist 8-10). Render-only; Faithful off.
#   refract_ring   "on": a screen-texture ripple rides the shock ring of Blast,
#                  Shockwave, the Meteor's impact and the Sacrifice's blast
#                  (render/refract_ring.gdshader; one full-resolution screen copy
#                  while a ring is alive). The effect is simply not built when
#                  "off". DEFAULT OFF: measured +0.95 ms at 1280x720 and +2.0 ms
#                  at 1920x1080 for the ~0.6 s a ring lives (the screen copy is
#                  fill-bound), over the ~1 ms line the research set.
#   vfx_kit        "on": the shared spell-effect kit (render/VfxKit.gd): pooled
#                  effect pieces, a per-frame budget that sheds atmosphere before
#                  cores, and zoom-view LOD that drops secondary layers at the
#                  far views. "off" builds every piece fresh and at full detail,
#                  as before.
var refract_ring := "off"
#   cast_lightning "on": the 3D shaman's spell cast crackles with purple
#                  lightning (render/CastLightning.gd, drawn by UnitModels
#                  while the cast clip plays): the original paints it into the
#                  cast sprites, which the model hides. "off" is the model alone.
var cast_lightning := "on"
#   stride_sync    "on": a 3D person's run/walk clip advances by the GROUND he
#                  covers (distance / the clip's stance-foot sweep per cycle,
#                  UnitModels.stride_phase) instead of the sprite's frame clock,
#                  so his planted foot stays planted. "off" is the sprite's
#                  timing (feet slide whenever the clip's stride and his speed
#                  differ). Draw only; nothing the sim reads.
var stride_sync := "on"
#   carry_bundle   "meshy": the wood a 3D brave carries is Meshy's bound timber
#                  bundle (500 triangles, baked textures, UnitModels.load_bundle);
#                  "simple" the three code-built cylinders. Draw only.
var carry_bundle := "meshy"
#   pray_motion    "calm": a 3D person's pray gesture rises through the bow before
#                  it and lowers through the bow after it, arms up on exactly the
#                  sprite's turns (UnitModels.calm_pray_phase); "turn" plays the
#                  clip turn for turn with the sprite (bow to arms up in two
#                  turns). Draw only.
var pray_motion := "calm"
#   fire_light     "smooth": the light fires and blasts throw on the ground
#                  (sim/DynamicLights.gd) glides between the levels the original
#                  rolls each game turn; "stepped" jumps to each, as it does.
#                  Draw only.
var fire_light := "smooth"
#   smooth_text    "on": the original's lettering redrawn at 3-4 times its size,
#                  same shapes, widths and colours (ui/SmoothFont.gd), so text is
#                  sharp in a modern window. "off" is the original's pixels.
var smooth_text := "on"
#   one_sun        "on": models, people, cast shadows, contact shade and the sea's
#                  highlight all take the north-east sun the ground and the sky
#                  are already painted with. "off": the engine's own model sun
#                  (south-east) and our older shadow light (north-west). Draw only.
var one_sun := "on"
#   sky_depth      "volume": the Ascension clouds are a ray-marched layer of 3D
#                  cloud (render/sky_volume.gdshaderinc). Only with cloud_style =
#                  lit. "on": four flat layers in the same colours, shaded to look
#                  thick (sky_backdrop.gdshader SKY_DEPTH), and what is drawn
#                  without the noise file. "off": one flat layer. Draw only.
var sky_depth := "volume"
#   sea_light      "on": sun sparkle and the sky's reflection on the stylised sea
#                  (render/sea_light.gdshaderinc), in place of its older glints.
var sea_light := "on"
#   wind           "on": the Ascension trees and the grass sway. Draw only; holds
#                  still with sky_wind=0 (A/B renders).
var wind := "on"
#   unit_pop       "on": 3D people are lit a little brighter than the ground they
#                  stand on, with a thin bright rim (unit_vat.gdshader UNIT_POP).
var unit_pop := "on"
var vfx_kit := "on"
# Sky: "backdrop" = THE DECODED ONE — a screen-space band `horizon_row` rows
# deep with the cloud sheet mapped through the engine's own perspective ceiling
# plane (render/SkyBackdrop.gd has the exe addresses);
# "clouds" = the older world-space sky-plane material, kept as the A/B against
# it; "day"/"night" = the procedural shaders we wrote before either;
# "flat" = plain colour.
var sky := "backdrop"
# Which sky ART the backdrop draws.
#   "d3d"  — the Direct3D build's own three files per theme (base gradient plus
#            one or two alpha cloud layers). This is what the GOG install runs
#            and what its screenshots show.
#   "sky0" — the software build's single 512x512 16-colour sheet. Faithful to
#            popTB.exe, and much flatter: theme c's whole ramp lives in palette
#            entries 113..126, all of them pale blue-white.
# Both go through the same decoded projection; only the art differs.
var sky_art := "d3d"
# The D3D sky is a 31-vertex SCREEN MESH on skylens.dat (render/SkyBackdrop.gd
# "THE D3D SKY MESH"): "mesh" draws it, clouds fading to ~37% at the horizon.
# "plane" is the older analytic ceiling plane (popTB.exe's dome, no fade),
# kept as the A/B. Only meaningful with sky_art=d3d; sky0 always uses the plane.
var sky_lens := "mesh"
# ASCENSION SKY STYLES (ours): see sky_backdrop.gdshader "ASCENSION SKY STYLES".
# original | haze | sun | grade | detail | glow | all.
var sky_style := "original"
# ASCENSION CLOUDS (ours): how the cloud layers are DRAWN. See
# sky_backdrop.gdshader "ASCENSION CLOUDS". Candidates side by side, so one can
# be chosen (docs/ascension/clouds_v1.png):
#   original  - the engine's own cloud sheets (the Faithful value)
#   soft      - A: procedural fbm layers, soft edges, two parallax heights
#   lit       - B: procedural cumulus lit from the sun side, self-shadowed,
#               with a bright rim
#   painterly - C: the original sheets, softened, warped and edge-eroded
#   cirrus    - D: high wind-drawn wisps over small fair-weather puffs
# All four take their colours from the level's own sky art.
const CLOUD_STYLE_CHOICES := ["original", "soft", "lit", "painterly", "cirrus"]
# The Options rows offer only Faithful / Ascension (2026-11-19): clouds B, the
# sky's sun glow. The other designs stay reachable through `--gfx`.
const CLOUD_STYLE_ROW := ["original", "lit"]
const SKY_STYLE_ROW := ["original", "sun"]
var cloud_style := "lit"   # B, chosen as the Ascension default 2026-11-11
# "1" is the hazy overcast sheet: a defensible PLACEHOLDER, not a decode.
# Mean colour ranks it first, but two gain-invariant metrics rank the sheets
# in disjoint orders (backgrounds.md) — pixel-matching the video cannot pick
# a sheet, the same dead end the ground colours hit. Main overwrites this from
# the level header's theme, so it only stands when no level loads.
var sky_theme := "1"
# How bright the cloud sheet is drawn.
#
# 1.0 for the decoded backdrop, and that is not a tuning choice: the sky
# rasteriser writes the sheet's texel straight into the framebuffer (popTB.exe
# 0x4dce3d..0x4dce8c), with no shade field and no FADE lookup except the global
# screen-transition remap. A sky pixel's colour IS its palette colour — the same
# exact oracle the sprites gave us.
#
# It RETRACTS the old 0.37. That came from matching the sheet's mean against a
# compressed video capture, exactly the free-gain mistake documented in
# CLAUDE.md, and it is what made our sky a flat wash. The knob stays so the
# claim can be re-checked against footage; screen brightness is not linear in it
# (Godot tonemaps), so re-fit by rendering twice, never arithmetically.
#
# The old world-space `sky=clouds` path still wants ~0.37 and gets it from
# sky_brightness_clouds below, so the A/B compares two paths at their own best.
var sky_brightness := 1.0
var sky_brightness_clouds := 0.37
# The cloud DRIFT. D3DPopTB.exe adds a constant world-frame wind to the sky
# scroll (0x523830: 17/8 and 9/8 world units per millisecond, integrated from
# GetTickCount deltas at 0x49c9f0), so its clouds move over still ground —
# which is what the footage shows and what popTB.exe does NOT do: the software
# build's accumulator is pure camera delta. Faithful therefore means ON for the
# D3D art we default to and OFF for `sky_art=sky0`, and Main sets it that way.
#
# It is also the verification hook: the drift is wall-clock driven, so two
# renders of the same frame differ unless it is pinned. `--gfx sky_wind=0`
# pins it for any A/B that needs pixel comparison.
var sky_wind := true
# THE LIGHTNING SKY (render/SkyStorm.gd, docs/formats/lightning.md "The storm
# sky"): for 22 frames after a strike the sky is drawn through a fade0 row —
# grey and teal on theme c, as the retail 1.02 software-build frames show. It is
# popTB.exe's: D3DPopTB.exe's arm (0x4a2950) is a bare `ret`, so a GOG install
# never storms. On by default because it is the original's own behaviour in the
# build that has it; `--gfx sky_storm=0` gives the D3D build's plain sky. Not
# touched by the faithful preset, which mirrors D3D for its ART but is not
# meant to drop decoded behaviour.
var sky_storm := true
# THE CLOUD SHEET DOES NOT TILE, and at a modern resolution that shows.
#
# `DSky0-<x>1.PNG` and `Dsky0-<x>2.PNG` are wrapped with `& 511` by the engine
# (mask 0x3fe00 at popTB.exe 0x4dce3d) and with repeat_enable by us, but their
# own edges do not match: for theme 1, |row 0 - row 511| averages 6.15/255
# against 2.92 for an ordinary adjacent row pair, and peaks at 71. That step is
# Bullfrog's, not ours — our converted PNG is byte-identical to the shipped one.
#
# It draws as ONE arch across the sky, because the plane's forward parameter
# `fwd = p * 256` sweeps 256..998 texels over the band and so crosses a
# multiple of 512 exactly once, and curves of constant `fwd` are arches
# (`b = d + a*a/4096`). It drifts as the sky scrolls, which is how the playtester
# described it. At the original's ~320x200, point-sampled from a dithered
# 8-bit palette, one texel there is sub-pixel and the step is buried; at 1080p
# one seam texel is ~1 screen pixel and the step reads as a clean hairline.
# Same lesson as the ground tiles: the original's low resolution was doing
# aesthetic work.
#
#   "fix"   — cancel the step. Per column, half the row-0/row-511 mismatch is
#             ramped away over SEAM_MARGIN rows on each side (and likewise for
#             the column wrap), so the two edges meet. It is a low-frequency DC
#             correction: no blur, no duplicated art, nothing moved.
#   "off"   — the art exactly as shipped, seam and all. This is the reference.
#   "debug" — paint the wrap row and column magenta. The verification hook:
#             the arch it draws is where the seam is, so "is the line the seam?"
#             is answered by one screenshot instead of by argument.
var sky_seam := "fix"
# The fire panels' blend (render/model_fire.gdshader, render/FireBlend.gd):
#   "gamma"  — alpha remapped so Godot's linear-light blend lands nearest the
#              engine's gamma-space one (the default, and the faithful preset's:
#              it is the closer reproduction, not an enhancement).
#   "linear" — the raw alpha (t & 15) / 15 blended in linear light, as shipped
#              until 2026-10-22: the faint glow fringe reads up to ~35/255 too
#              bright over dark ground. The A/B reference for the remap.
var fire_blend := "gamma"
# The Swarm's insects (ui/SwarmMarks.gd, leftover-files.md "The Swarm insect"):
#   "block" - popTB's 2x2 pixel block, six per insect (the faithful default)
#   "moth"  - D3D's alpha-tested insect.png moth on a 7x7 px right triangle
# `--gfx insects=moth`; not persisted.
var insects := "block"
# THE ROUTE PLANNER'S ENGINE (sim/NativeRoute.gd): "auto" runs the native C++
# core when its library is built and loads (native/README.md), else the
# GDScript; "off" always the GDScript. Not a look key and not a rule: the two
# are byte-identical (tests/native_route_tests.gd, `--route-native-check`),
# so this only changes speed. `--gfx route_native=off`; not persisted.
var route_native := "auto"
# The planet-select screen (ui/PlanetSelect.gd, leftover-files.md "The D3D
# planet-select screen"):
#   "d3d"   - D3DPopTB.exe's screen, which is what a GOG install runs: every
#             body a screen-space sphere textured with its own level's world
#             map (the sun: sun.png), the orbit rings ring.png ribbons. The
#             default, and the faithful preset's.
#   "poptb" - the software build's: the plssphr GeoSphere, the selected body
#             the in-game overview's globe, the rings stroked with the plscv
#             brush. Kept as the reference for the software-build footage.
# `--gfx planets=poptb`; not persisted.
var planets := "d3d"
# Which build's IN-GAME planet overview (docs/engine/decodes/overview_d3d.md):
#   "d3d"   - D3DPopTB.exe's, the reference build and what a GOG install runs:
#             the same rational disc, but the eased toggle (plain Enter, the
#             zoom ladder) flies the 3D camera up to the overhead view and
#             MORPHS a flat map (21 px a cell) into the globe, and back through
#             an 18 px map on the way down; left-drag with inertia (the globe
#             keeps spinning); right-click flies to the spot and drops back to
#             the ground there. Drawn as the hardware path draws it: the
#             cache as bilinear-filtered palette colours, the DECODED vertex
#             colours (grey diffuse min(S >> 13, 255) + specular), D3D's rim
#             gain 2.0 and no halo - what the retail D3D captures show.
#   "poptb" - the software build's (render/PlanetOverview.gd's first decode):
#             FADE-table shading per texel, the halo, instant toggle,
#             left-click drops to the ground, drag without inertia.
#   ("d3d_vertex", the hardware shading on unfiltered texels, is retired; a
#   stored value reads as "d3d".)
# A look key with no menu row (always Direct3D for a player since 2026-12-28; a
# saved value is not read back). `--gfx overview_build=poptb` still reaches the
# software build's, for checking the decode. Applies live.
var overview_build := "d3d"
# The campaign's planet-select screen (the solar system between levels).
#   "original"  - the decoded screen (ui/PlanetSelect.gd: D3DPopTB.exe's, or
#                 popTB.exe's under `--gfx planets=poptb`).
#   "ascension" - OURS (ui/PlanetSelectAscension.gd): a real 3D scene of lit
#                 planets built from each level's own map, a glowing sun,
#                 anti-aliased orbit rings and a layered starfield. Same camera,
#                 same bodies, same bar.
# Shown only in the ASCENSION edition (the Faithful edition's front end is the
# original's, CLAUDE.md rule 5); there the look toggle flips it live.
# A look key: `--gfx planet_screen=original`, the Ascension Options' Interface
# group.
var planet_screen := "ascension"
# Three parts of the Ascension solar system above (OURS; they draw nothing
# unless planet_screen is "ascension"), each its own A/B:
#   solar_sun      "fiery"   - the intro movie's sun: a yellow-white core, an
#                              orange-red limb, flame tongues licking off the
#                              rim and a warm glow with a faint lens ring;
#                  "plasma"  - the first Ascension sun (convection + streamers).
#   solar_sky      "cool"    - a blue-black backdrop, teal/blue nebulae, an
#                              ember haze toward the sun, purple only as an
#                              accent; cool-white stars with some warm ones;
#                  "nebula"  - the first Ascension sky (purple/blue nebula).
#   solar_planets  "map"     - each world wears its own plstx<level> image as
#                              its surface (its seas, its land, its coasts) and
#                              an atmosphere tinted from that sea;
#                  "terrain" - the first Ascension planets (shared Earth-like
#                              oceans, ice caps and clouds over the land art).
# A look key each: `--gfx solar_sun=plasma` etc.; the Ascension Options'
# Interface group. Applies live.
var solar_sun := "fiery"
var solar_sky := "cool"
var solar_planets := "map"
# The Undiscovered Worlds solar system's layout (OURS, ui/UwSolarSystem.gd;
# shown only in the Ascension edition, from the UW menu 0's "Single Level
# (Ascension)"): "chapters" (groups of 4, 3, 2 and 3 worlds, the default),
# "triads" (four worlds with two moons each),
# "quartets" (three worlds with three moons) or "spiral" (twelve rings). The
# layout has no original to be faithful to, so the Faithful look keeps the
# default; contact sheet in docs/ascension/uw_solar/. `--gfx uw_solar_layout=
# spiral`; the Ascension Options' Interface group. Applies the next time the
# screen opens.
var uw_solar_layout := "chapters"
# The sun's corona on the D3D screen: "vertex" (default) fades it with the
# Gouraud alpha of the vertex colours, "pls" takes the ramp from pls.png's
# gradient column — what the engine does on a device that cannot Gouraud-shade
# alpha (0x4e41de). The two draw the same ramp.
var planet_corona := "vertex"
# The software screen's body texture (`--gfx planets=poptb` only): "file" lights
# every unselected body with its plsnoise.dat block (the decoded default);
# "zero" reproduces an install whose plsnoise.dat is CRLF-damaged (8,846 bytes,
# refused by popTB's loader 0x5119b0, so the buffer stays zero): every body but
# the selected globe is an exact black disc, seen only where it covers a ring,
# a star or the globe — the look of the retail 1.02 captures from that install
# (docs/engine/globe-renderer.md §7). `--gfx planet_noise=zero`; not persisted.
var planet_noise := "file"
# GAMEPLAY, FAITHFUL: group walking ("formations", sim/FormationWalk.gd). The
# engine's own debug option "No Formations" ([0x895da6] & 4) is `0` here -
# `--gfx formations=0` - and stops new groups forming (the executor skips the join).
var formations := true
# GAMEPLAY, FAITHFUL: how an ORDERED walker moves (Main._step_order).
#   "engine" - the engine's person mover FUN_004e6d00 (sim/PersonMover.gd,
#              oracle mv_walk: heading turn, rolled speed, step test, the
#              sidestep fan) stepping the route's waypoints by FUN_004eadc0
#              (sim/EngineWalk.gd, docs/engine/decodes/waypoint_step.md).
#   "glide"  - the old cell-to-cell glide (World.step_toward, 1.6 cells/s),
#              kept as the A/B while the engine walker beds in.
# `--gfx walker=glide`; not persisted.
var walker := "engine"
# FAITHFUL: where a free-positioned person (the engine walker, a wild man, a
# group walker) is DRAWN between game turns (Main._replace_walkers).
#   "engine" - the class-1 sprite build FUN_0046f080: his position less his
#              last move, plus that move scaled by the time since the turn
#              (frames since the think x turns/s over frames/s), unclamped,
#              and his previous point while paused - one turn behind the sim
#              (docs/engine/decodes/walker_draw.md, oracle draw_lerp).
#              At game speed s the share is in INPUT turns ([0x5ca84c] counts
#              [0x89d184], never speed-scaled), so he slides along the LAST of
#              the s + 1 moves for one input turn, then jumps the rest.
#   "smooth" - OURS, the default: the same, but the share runs in GAME turns
#              (s + 1 times as fast along the last move), which for a steady
#              walker lands where the next input turn puts him. Identical to
#              "engine" at game speed 0. preset=faithful selects "engine".
#   "lag"    - OURS: a fixed 133 ms (one turn plus one host tick) behind, along
#              the last two steps (waypoint_step.md §5's old reading).
# `--gfx walker_draw=engine|smooth|lag`; not persisted.
var walker_draw := "smooth"
# NON-FAITHFUL: the debug sculpt tools (the "raise" / "lower" modes and the
# middle-click lower) repeat their 32-unit element every sim tick while the
# button is held. The engine does NOT: land shaping is Alt+click in the
# multiplayer land-shaping phase, ONE element per button press (the input pump
# re-sends nothing, docs/formats/land-shaping-sparkles.md section 5). The repeat
# is kept because one 32/1024 element is invisible on its own and these are
# editing tools, not the game; the faithful preset turns it off.
var sculpt_repeat := true
# The land-shaping RANGE GATE (FUN_004c2830): the engine refuses a raise/lower
# whose target is more than LSME_WRANGE_RAISE_LOWER (7168 units = 14 cells)
# from the local player's reincarnation site. false (default) leaves the debug
# sculpt tools free to edit anywhere — OURS, like the repeat; the faithful
# preset applies the engine's reach (land-shaping-sparkles.md section 3).
var sculpt_range := false
# The guard-tower occupant's 1.17-cell DEPTH PULL (Main._place_tower_occupant):
# false (default) draws him at his true depth, so the near lattice and the roof
# paint over him exactly as the engine's face buckets do (guard-tower.md 4.1,
# DECODED 2026-10-21); true is the retracted reading, kept as a departure that
# keeps him visible from overhead (docs/history/DECISIONS.md 2026-10-21).
var tower_pull := false
# The zoomed-out and overhead views draw a CIRCLE of whole cells
# (FUN_0046e450: per-row spans, half-width isqrt(r^2 - i^2)), and at the
# original's own resolutions that circle overfilled the screen — the overhead
# view's 25-cell disc against a 14.7-cell half-width at 640x480. The focal
# length is in PIXELS, so a 1080p window sees ~44 cells each side and exposes
# the stair-stepped rim the original's players never saw. true (ours, the
# default) grows a circular region to cover the window; false draws the
# decoded radius, rim and all — the faithful preset's reference path.
var region_fill := true
# The world info popups' scale. The original blits them 1:1 at any resolution
# (building-info-popup.md §7.3.8), which on a high-DPI window is a speck —
# Feedback, 2026-10-05: "working but it's tiny". 0 (OURS, the default) follows the
# rest of our UI (the UI layer's scale, ui_scale * height/720); any positive
# value is used as is; the faithful preset pins 1.0, the original's own size.
var popup_scale := 0.0
# The pause menu's glyph scale (ui/PauseMenu.gd, docs/formats/menu-system.md).
# Same contract as popup_scale: the engine blits its menu fonts 1:1 at any
# resolution, 0 (OURS, the default) follows the UI layer (ui_scale *
# height/720, never below 1), a positive value is used as is, the faithful
# preset pins 1.0.
var menu_scale := 0.0
# Which palette colours the in-game menu text. DECODED 2026-10-14
# (docs/formats/menu-system.md §5): in a level the text pass draws the menu
# from the IN-GAME font f00t9 (FUN_004fdbc0's switch at 0x4fdcab), through the
# palette both builds have loaded there — the level's pal0-<theme> (popTB: the
# 8-bit DAC; D3D: the texture LUT 0x476570 builds from the *PALETTE buffer
# 0x87eff8, which the theme loader 0x429c70 fills from data/pal0-<theme>.dat).
#   "level" (the default) the running level's pal0-<theme>; pal0-0 on a map
#           with no theme. f00t9's indices are the same colour in 34 of 36
#           pal0s, so in practice only themes y and z look different.
#   "fe"    the front end's fepal0 (an override; not what any level shows)
#   a theme letter forces that world's palette.
# "0" was the default while this was open (2026-10-12..14).
var menu_palette := "level"
# The options menu's "Autocast Spell" (lang00 430): an out-of-range spell
# click sends the shaman walking and, with this on, she casts when she gets
# in range; Alt flips it per click (0x4ac495). Decoded 2026-10-11. It starts
# ON: the compiled defaults table 0x5a9a60 (applied at start-up by 0x49a940)
# sets bit 0x20000 of 0x895da8 — decoded 2026-10-12 with the Options menu
# (docs/formats/menu-system.md §12), and the 1080p let's play's Options page
# reads "Autocast Spell : <On>". The earlier "starts OFF (INFERRED)" had found
# no start-up code because the write is a table row, not a store.
var autocast := true
# --- THE OPTIONS MENU (menu 13, docs/formats/menu-system.md §12) -----------
# Every value the engine's Options screen edits, with its global and the
# reader that makes it DO something here. The starting values are the
# compiled defaults table 0x5a9a60 (applied at start-up by 0x49a940);
# test_options_menu holds them to frontend.json's copy of that table.
# Persisted in the [options] section of the config — but a harness run
# (--shot) never reads or writes it: a screenshot must not depend on what a
# player last picked (CLAUDE.md, "an input the harness does not own").
#
# Game tab, 0x895da8:
var tooltips_scrolling := false   # bit 0x40000  -> FUN_0044a2f0 (0x44a3ba..0x44aa5d)
var rotation_control_cursor := false  # bit 0x200000 -> the key handler 0x4ae291
var flip_rotation := false        # bit 0x80000  -> 0x4ae411 / 0x4ae452
var stay_selected := true         # bit 0x100000 CLEAR (Auto Deselect off) -> 0x4acf3c
# (Autocast Spell is `autocast` above, bit 0x20000 -> 0x4ac495.)
# Sound tab: bytes 0x895db0/1/4/5, bit 0x4000000 of 0x895da8.
var sound_on := true              # 0x895db0 -> play_event 0x48a0b5, off stops voices 0x48b480
var sfx_volume := 127             # 0x895db4, 0..127 -> voice * b / 127 (0x489659 ...)
var music_on := true              # 0x895db1 -> start 0x48b500 / stop 0x48b8d0
var music_volume := 55            # 0x895db5, 0..127 -> the music request, 0x48b350
# Our default is HIGH (2026-10-21); the compiled default is Low, which
# reset_options() -- and so the faithful preset -- still pins.
var sound_quality_high := true    # bit 0x4000000 -> 0x48bc90: soundd2.sdt vs soundd2low.sdt
# Graphics tab, 0x895da4 (+ the mode index, gamma word and preset index):
var sky_on := true                # bit 0x8000 -> 0x524a54: clouds, or the base gradient only
var footsteps := true             # bit 0x10000 CLEAR -> FUN_004ee7b0 -> FUN_004bf630
var landscape_detail_high := false    # bit 0x80000000 -> the tile builder 0x4be75c
var quick_defaults := 0           # the cycler's index: 0 Low, 1 Medium, 2 High (0x4c54e0)
var screen_res := ""              # "" = the window; else "WxH" (OURS: the mode table)
var gamma := 256                  # word 0x89d16f (the pair is hidden, §12)
# [0x5d54c8], static .data, 1 = Bilinear: NOT persisted (the engine does not
# either). 0 = Off: D3DPopTB.exe point-samples every draw command (`nfilt`
# below); popTB.exe's rasteriser always does. Reaches the terrain and sea, the
# models and the sky through their shaders' `tex_point` (Main._apply_filtering).
var filtering := 1


# Whether a draw command is point-sampled on any card but a PowerVR, the
# retail case (oracle filter_state; formats/menu-system.md 12): Off ORs bit
# 0x20 ("nfilt") into every command each in-game frame (0x5171bc, 0x47c920),
# and the state applier 0x47d7ca sets TEXTUREMAG / MIN to NEAREST for the bit,
# else LINEAR. `own` is the command's own bit 0x20 (the 2D sprite blits).
static func nfilt(filtering_value: int, own: bool) -> bool:
	return own or filtering_value == 0
# True when the [options] section may be written: set by load_or_default on a
# real run, never by a harness run or a test's bare Settings.new().
var persist_options := false
# How a drag-select region is drawn (docs/formats/ground-markers.md).
#   "band"     — the decoded drag band (sim/DragBand.gd, ground-markers.md
#                section 12): the camera-aligned rotated rectangle D3DPopTB.exe
#                builds in mouse mode 9, from the pressed point to the pointer,
#                at the fill piece's opacity, with the engine's screen-space
#                edge layer (display-list opcode 0x1c, section 12.8). The
#                default, and the faithful preset's: the retail game's only
#                drag region. (An old "observed" in a saved config means the
#                same thing: only "cells" is special.)
#   "cells"    — OURS (Ascension): the retail drawer's UNUSED style for cell
#                flag 0x1000 (ME_FLAGS_PLAYER_DRAGGED), which no emitter arm
#                dispatches and nothing writes — the marching-squares wash on
#                whole cells, rounded a full cell at each corner, like a
#                planned plot. ui/LookRows.gd "Drag region".
var drag_region := "band"
# OURS (Ascension): how the decoded BAND is dressed (drag_region "band" only;
# "cells" ignores it). docs/ascension/README.md "Drag select".
#   "original" — the engine's own fill piece and 8 px edge layer. Faithful.
#   "glow"     — a pool of light on the ground (brightest under the middle,
#                feathered to nothing past the edge, no outline), and a
#                small glow under every follower the band would take. All in
#                the terrain shader's existing drag branch (render/terrain.
#                gdshader, drag_style); the caught list is a uniform array.
var drag_style := "glow"
const DRAG_STYLE_CHOICES := ["original", "glow"]
# How the decoded band's FILL is drawn (drag_style "original" only; "glow"
# draws its own pool). docs/formats/ground-markers.md 12.10.
#   "mesh"   - the engine's own cut mesh (sim/DragBandMesh.gd = FUN_00422fc0,
#              oracle-held): template triangles and polygon fans, each dropped
#              when it faces away on screen (FUN_00423900 +0x43), drawn by
#              render/DragBandFill.gd. One-sided, so a face turned away from
#              the camera loses its fill. Faithful.
#   "shader" - OURS: terrain.gdshader fills every fragment inside the
#              rectangle; no triangle can face away, so no gaps.
var drag_fill := "shader"
const DRAG_FILL_CHOICES := ["mesh", "shader"]
# OURS (Ascension): the light the sky drops onto the band.
#   "kite"  — the decoded screen-space wedge (render/PlacementBeam.gd,
#             ground-markers.md section 9). Faithful.
#   "shaft" — a volumetric god ray: a tapered prism standing on the band's
#             corners in the 3D pass, additive, bright at the foot and fading
#             with height, with soft silhouettes, slow streaks and drifting
#             dust motes (render/DragShaft.gd + drag_shaft.gdshader). One static
#             mesh; per frame only four corner uniforms move.
#   "none"  — no beam.
var drag_beam := "shaft"
const DRAG_BEAM_CHOICES := ["kite", "shaft", "none"]
# How a selected / hovered person is marked (docs/formats/pointer-and-markers.md).
#   "classic" — the engine's own: hfx sprite 53, a small gold down-arrow over
#               each selected person's head (FUN_004673b0 @0x469432), and the
#               pulsing white corner bracket round the hovered one
#               (FUN_00475860). The default and the faithful preset's.
#   "rings"   — OURS: blue/pale rings on the ground at the feet. Kept for when
#               enhancing starts (2026-10-12: "perhaps we can use the
#               circles once we're done with recreating the classic version").
var unit_marker := "classic"
# How a hovered MODEL (tree, building, head) is marked. D3DPopTB.exe 1.02 never
# draws the software build's rim: it replaces the hovered model's per-face shade
# word with the flat unlit diffuse 0xffc8c8c8 (200,200,200) or 0xffffffff, picked
# by [0x897987] = (input_turn / 2) & 1, so it FLASHES grey/white every two input
# turns (pointer-and-markers.md; armageddon.md 8.5).
#   "d3d" - the retail 1.02 D3D look: the model drawn flat at (200,200,200) / white
#           through the ordinary depth test, no rim - so the buried part of a
#           sinking Vault, or anything behind terrain, stays unmarked. The
#           default (play-tested on D3DPopTB.exe 1.02).
#   "rim" - the software build's pale pulsing rim (render/HoverOutline.gd),
#           drawn over the 3D view so it shows through terrain. The faithful
#           preset's, like the other popTB-vs-D3D toggles (insects, popup_dissolve):
#           it is what the popTB footage we compare against shows.
var hover_style := "d3d"
# The hover bracket's marks (render/HoverBracket.gd). "fixed" — the engine's:
# 6-px arms and 1-px passes in screen pixels round the drawn sprite box
# (FUN_00475860; the box alone follows the sprite's scale): Faithful. "scaled"
# — OURS: arms, thickness and pass step scaled with the sprite.
var hover_bracket := "scaled"
# A drag pressed on the SKY: the screen marquee (ui/DragMarquee.gd) is OURS.
# The engine has no screen-rectangle select, and a press on the sky starts
# nothing at all (no anchor, no drag mode: every press arm needs the pointer
# over the map, `[0x87cac0] & 1`, unit-selection.md), so Faithful ("off")
# draws no box and selects nothing for it.
var sky_marquee := "on"
# The unit health bars' size (render/HealthBars.gd). "fixed" — the engine's:
# a plain 6 x 26 screen-pixel bar at any window size (FUN_00525450, no
# resolution term; only its anchor follows the sprite): Faithful. "scaled" —
# OURS: every pixel quantity scaled by the sprite's art-px factor.
var health_bar_px := "scaled"
# The hover rim's size (render/HoverOutline.gd). "fixed" — the engine's plain
# screen pixels at every window size: Faithful. "scaled" — OURS: the pixel grid
# scaled by floor(height / 480) above 959 px.
var hover_rim_px := "scaled"
# The in-game pointer art (ui/OsPointer.gd, ui/ActionCursor.gd). "original" -
# the engine's POINT0-0 pixels, NEAREST: Faithful. "upscaled" - OURS: the same
# sprites 4x AI-upscaled (tools/convert_cursors_hd.py), drawn at the same size
# and hotspot (docs/ascension/README.md "Cursors"). The front end keeps its own.
var cursor_art := "upscaled"
# THE BUILDINGS' MODELS (OURS, Ascension models - docs/ascension/README.md):
#   "meshy"     - every dwelling (obj145..obj180: three designs, four tribes,
#                 three sizes) and the seven non-dwelling buildings (guard
#                 tower, boat hut, balloon hut, spy hut, temple, firewarrior
#                 hut, warrior hut: obj117..obj144) draws its Meshy-generated
#                 model, each tribe its OWN model, the blue paint recoloured per
#                 tribe (tools/blender/fit_meshy_tribes.py); the Guard Post
#                 (obj000) draws a Meshy fire pit with the original's flames on
#                 it (tools/blender/fit_meshy_props.py). The default.
#   "original"  - the decoded models, as the engine draws them. Faithful.
# A saved or --gfx value that is no longer offered (the retired "ascension",
# "meshy_v1/v3/v4" and "tribe") reads as "meshy". Construction stages, damage
# stages and debris: the stages are Meshy under "meshy", the debris keeps the
# original models. Applies live (Main._apply_model_swaps).
var hut_model := "meshy"
const HUT_MODEL_CHOICES := ["meshy", "original"]
# Which Meshy GUARD POST (obj000, the Guard Post and its campfire) hut_model
# "meshy" draws (AscensionModels.MESHY_PROP_VARIANTS):
#   "fire"     - the bonfire: a tall teepee of rope-bound logs on a stone
#                ring, the original's animated flames rising out of its top like
#                a lit beacon (tools/blender/fit_meshy_props.py
#                guardpost_bonfire). The default.
#   "fire_low" - the same bonfire with the flames burning low inside it.
#   "banner"   - the first Meshy guard post: the pit with totems and a big
#                tribe banner.
#   "original" - the decoded guard post even under a Meshy hut_model. Faithful.
# The original's own fire panels burn on every one. Applies live.
# The ROW offers only "fire_low" (Ascension, the default since 2026-11-19) and
# "original"; "fire" and "banner" stay reachable through --gfx for A/B, and a
# saved one reads as "fire_low".
var guardpost_model := "fire_low"
const GUARDPOST_ROW := ["fire_low", "original"]
const GUARDPOST_MODEL_CHOICES := ["fire", "fire_low", "banner", "original"]
# Which LOOKOUT the Meshy guard towers (hut_model "meshy") draw
# (AscensionModels.tower_lookout, docs/ascension/README.md "The remade towers"):
#   "v2"       - the REMADE towers (Meshy, real open lookout windows), all four
#                tribes. The Ascension DEFAULT since 2026-11-14.
#   "original" - (OURS, 2026-11-18) the decoded tower even under a Meshy
#                hut_model, like guardpost_model "original"; the Faithful value.
# The retired "trimmed" and "v1" towers were removed 2026-11-28; a stored or
# --gfx value of either reads as "v2". Applies live.
var tower_lookout := "v2"
const TOWER_LOOKOUT_CHOICES := ["original", "v2"]
const TOWER_LOOKOUT_ROW := ["original", "v2"]
# The CREST on the Meshy dwellings' wall panels (AscensionModels.crest_look,
# docs/ascension/README.md "The new crests"): "new" paints the hand-made tribe
# crest (ascension/emblems/) over each panel's old glyph; "meshy" is Meshy's own
# panel art. The Faithful look reads "meshy" (unused there: hut_model "original"
# draws the decoded huts). Applies live.
var hut_crest := "meshy"
const HUT_CREST_CHOICES := ["new", "meshy"]
# THE YARD INSIDE A MESHY HUT'S FENCE (AscensionModels.yard_look, docs/ascension/
# hut_colours/yard_options.png). The original's huts have no ground faces: the
# yard IS the terrain, darkened by the building's light stamp. Our Meshy huts
# bake a floor into the model (its own glb primitive, tools/split_hut_yard.py):
#   "none"  - the floor is not drawn; the terrain shows through, darkened
#             exactly as in the original (also how some green and yellow models
#             were generated). The Faithful look reads this.
#   "dark"  - the floor stays, darkened to the shaded yard's brightness.
#   "floor" - the floor as modelled.
# Applies live. The Ascension page no longer offers it (fixed at "none",
# 2026-11-14); the floor looks stay for --gfx A/B checks.
var hut_yard := "none"
const HUT_YARD_CHOICES := ["floor", "dark", "none"]
# PEOPLE AS 3D MODELS (OURS, docs/ascension/units.md): "meshy" draws a person
# whose animation has a baked clip as an animated Meshy model (one VAT
# MultiMesh per unit type, render/UnitModels.gd) - the pilot covers the BRAVE;
# every other person, and any brave animation without a clip, stays a sprite.
# "original" - the billboard sprites, as the engine draws them. Faithful.
# Render only (the sim, the sprite's bank, frame and clock are untouched), and
# it applies live.
var unit_model := "meshy"
const UNIT_MODEL_CHOICES := ["meshy", "original"]
# TREE MODELS (OURS, docs/ascension/README.md "Trees"): "ascension" draws our
# improved tree for every tree model the engine draws (obj013-015 and the
# themed worlds' obj060-071: layered leaf clumps on the original's crown, a
# tiered conifer, arching palm fronds, bark), same silhouette and footprint;
# "original" the decoded models. Faithful. Applies live (Main._apply_model_swaps).
# The DEFAULT is "meshy", the Meshy-generated trees (2026-10-29, after the
# concept-C obj015 landed).
var tree_model := "meshy"
# Every value tree_model takes. A stored or --gfx value of a retired variant
# ("ascension", "meshy_a/b/c") falls back to "meshy" (fix_tree_model).
const TREE_MODEL_CHOICES := ["meshy", "original"]
func fix_tree_model() -> void:
	if not (tree_model in TREE_MODEL_CHOICES):
		tree_model = "meshy"
# Which MONUMENTS are drawn: the nodding stone head (obj082 + its nod keyframes)
# and the Vault of Knowledge (obj190 + its door/brazier keyframes).
#   "ascension" - our replacements (docs/ascension/README.md "Monuments"): the
#                 stone head is the fitted Meshy sentinel (the one stone head
#                 design: tools/blender/fit_meshy_head.py), the Vault our
#                 carved one. The default.
#   "meshy"     - the Meshy-generated head and Vault, fitted into obj082's /
#                 obj190's frames (tools/blender/fit_meshy_head.py,
#                 fit_meshy_vault.py; docs/ascension/README.md "The stone
#                 head", "The Meshy Vault"), for A/B against ours.
#   "meshy_door" - as "meshy", except the Vault: a taller, wider door that
#                 carries the hand glyph and slides up as one into the wall
#                 (tools/blender/fit_meshy_vault_door.py), for A/B against
#                 "meshy", whose hand sits above a small door.
#   "original"  - the decoded models, as the engine draws them. Faithful.
# Every "meshy*" value also draw the Meshy PROPS (AscensionModels.MESHY_PROPS,
# tools/blender/fit_meshy_props.py): the worship obelisk (obj001, its middle
# tiers turning to the original's morph), the gargoyle (obj019), the magic gate
# (obj078..080), the magical prison (obj094), the stone pillars (obj075..077)
# and the hut dressing - store hut, windmill with turning sails, Nodding Donkey
# (obj089..091). Under "ascension" those keep the original models (there is no
# Ascension model of them).
# Applies live (Main._apply_monument_swaps, Main._apply_model_swaps).
var monument_model := "meshy"
# Every value monument_model takes but "original". The selector offers only
# "meshy" (shown as "Ascension") and "original"; the carved "ascension" set and
# the big-door Vault ("meshy_door") stay loadable for the model viewer but a
# stored value of either now maps to "meshy" (fix_monument_model).
const MONUMENT_MODEL_CHOICES := ["meshy"]
# Which BOAT (obj181) and which BALLOON (obj182) are drawn, each on its own key:
#   "meshy"     - the Meshy model (tools/blender/fit_meshy_props.py), the sail /
#                 envelope recoloured per owner (boat_v2, balloon_v3). The default.
#   "original"  - the decoded model (the Faithful look).
# The slipway's and balloon hut's construction stages keep the original. Both
# apply live (Main._apply_model_swaps). They replace the retired single
# vehicle_model row: a saved vehicle_model seeds both (migrate_vehicle_model),
# and `--gfx vehicle_model=X` still sets both.
var boat_model := "meshy"
var balloon_model := "meshy"
const VEHICLE_MODEL_CHOICES := ["meshy", "original"]
# Which REINCARNATION-SITE TALON STONE is drawn (obj030, engine scenery type 12):
#   "tribe"     - each tribe's stone is its own design, chosen by the four
#                 talon_<tribe> keys below (defaults: blue crescent, red stack,
#                 yellow fork, green twin; a stone with no tribe is a claw).
#                 The default.
#   "ascension" - the first Ascension talon (the "carved" design, fitted from a
#                 Meshy model; docs/ascension/README.md "Talon stone").
#   "claw" | "fork" | "twin" | "stack" | "crescent" - that design for every stone
#                 (stones_concept_v1, tools/blender/fit_meshy_talon.py).
#   "original"  - the decoded model, tile 194 + owner. Faithful.
# Every Ascension design's glyph band takes the owner's colour from the
# original's tiles 194..197. Applies live (Main._apply_talon_swaps).
var talon_model := "tribe"
# `tribe` mode's mapping, one key per tribe (owner 0 blue, 1 red, 2 yellow,
# 3 green): crescent | claw | stack | fork | twin | carved. Applies live.
var talon_blue := "crescent"
var talon_red := "stack"
var talon_yellow := "fork"
var talon_green := "twin"
const TALON_MODEL_CHOICES := ["tribe", "ascension", "claw", "fork", "twin", "stack", "crescent", "original"]
const TALON_DESIGN_CHOICES := ["crescent", "claw", "stack", "fork", "twin", "carved"]
# Which FLYING CREATURES are drawn: the Angel of Death (cruise obj107 + its
# wing cycle obj108..113, dive obj100 + obj101..106) and the eagle (obj007 +
# obj008..011).
#   "meshy"    - Meshy-generated creatures, rigged and baked to one shape key
#                per original keyframe (tools/blender/fit_meshy_creatures.py;
#                docs/ascension/README.md "Meshy creatures"), so they beat on
#                the original's morph clock. The angel's blue scales take the
#                caster's tribe colour, as the original's tile 170 + owner does.
#   "original" - the decoded models. Faithful. The default until chosen.
# Applies live (Main._apply_creature_swaps).
var creature_model := "meshy"
const CREATURE_MODEL_CHOICES := ["meshy", "original"]
# The WOOD PILE (scenery 11, a thing holding 100 wood). OURS:
#   "ascension" - Meshy's Flat Wood Bundle (a bound row of four logs), stacked
#                 in layers turned 90 degrees (tools/blender/make_woodpile_meshy.py,
#                 ascension_data/models/woodpile.glb): 1 or 2 layers by
#                 the pile's wood (Main.pile_stage); piles on one cell stack
#                 higher. The default.
#   "original"  - the HFX 23 sprite, 17x11 px. Faithful.
# Applies live (Main._apply_pile_look); the sim never reads it.
var woodpile_model := "ascension"
const WOODPILE_MODEL_CHOICES := ["ascension", "original"]
# FIREBALL FLINCH (OURS, visual only). A fireball spares a warrior and a
# preacher (`person_type[+0x2d] & 2`, sim/FireWarriors._knock): the original
# shows nothing for them. "ascension" plays the Mixamo "Head Hit" clip (the
# flinch bank 14 of the 3D person) once on a spared person the fireball hurt.
# "original" shows nothing. Applies live; Main reads the sim, never writes it.
var fireball_flinch := "ascension"
const FIREBALL_FLINCH_CHOICES := ["ascension", "original"]
# The info-popup OPEN/CLOSE DISSOLVE (building-info-popup.md 7.3.13). popTB.exe
# draws it: the popup is blitted through a 14-style mask for its 3 opening and
# 3 closing drawn frames, clipped to the CREATE-time box. D3DPopTB.exe builds
# and steps the same masks but never paints them, so its popup is solid from
# frame one. The playtester's captures are popTB (the 1.02 wrapper launches popTB_102),
# so the look that matches the footage is the DEFAULT and the faithful preset's:
#   "on"  - the popTB dissolve (default, faithful).
#   "off" - the D3D look: no mask, popup shown and hidden at once.
var popup_dissolve := "on"
# THE SMOKE COLUMN'S BLEND (render/SmokeColumnView.gd; effect 7/0x4c, the one a
# destroyed building leaves over its scorched footprint). Both builds draw the
# same art at tint 7, differently (docs/engine/decodes/render_ui_r1.md 1):
#   "d3d"   - D3DPopTB.exe: black, alpha 17*step, alpha-tested at > 0x7f, so
#             only the art's steps 8/9 (2.9 % of its texels) survive - thin
#             dark wisps. The default and the faithful preset's: it is what a
#             GOG install runs and what the D3D footage of a burnt-out village
#             shows (docs/engine/decodes/scorch_stain.md).
#   "poptb" - popTB.exe's software blend: every texel darkens the ground toward
#             black by step/15 (mean 21 %), a soft dark blob the size of the
#             sprite that reads as a feathered near-black stain.
# Applies live (SmokeColumnView.d3d_blend, read every frame).
# No row since 2026-11-20 (fixed at "d3d"; --gfx reaches poptb for comparison).
const SMOKE_BLEND_CHOICES := ["d3d", "poptb"]
var smoke_blend := "d3d"
# OURS: the two building smokes, each Faithful ("original") or Ascension.
#   chimney_smoke - the plume an OCCUPIED hut puts out. "original" is the decoded
#     sprite plume (render/BuildingSmoke.gd); "ascension" billows of simulated
#     smoke that rise and drift with the wind out of the same chimney point, thicker the
#     fuller the hut (render/vfx/AscSmoke.gd, asc_chimney_smoke.gdshader). Same
#     trigger either way: an empty hut never smokes.
#   ruin_smoke - the column over a burnt-out building or a spent flame (the
#     sim's Buildings.smoke_columns). "original" is the decoded sprite column
#     (render/SmokeColumnView.gd, in smoke_blend's build); "ascension" the Blaze
#     burning-building look's own dark billow, thinning with the entry's scale
#     and life, so a burning building hands over to its ruin as one fire.
# Both draw-only and live (BuildingSmoke.ascension / SmokeColumnView.ascension,
# set by Main every frame).
const CHIMNEY_SMOKE_CHOICES := ["original", "ascension"]
var chimney_smoke := "ascension"
const RUIN_SMOKE_CHOICES := ["original", "ascension"]
var ruin_smoke := "ascension"
# OURS: what a shattered building's flying pieces draw (render/BuildingDebris.gd,
# render/AscensionDebris.gd; docs/ascension/README.md "Debris").
#   "original" - each piece is the original model's own face polygon, exactly
#     the decoded burst (building-destruction-visuals.md).
#   "chunks"   - a building drawn as its Meshy model (hut_model "meshy") throws
#     chunks of that model instead (tools/blender/fracture_debris.py), with a
#     dust burst, splinters, landing puffs, and pieces that fade where they lie
#     rather than vanish. A building drawn as the original keeps its polygons.
# Draw-only and live: the pieces, their count, flight, spin and tornado carry
# are the sim's (sim/DebrisFlight.gd), the same under both.
const DEBRIS_STYLE_CHOICES := ["chunks", "original"]
var debris_style := "chunks"
# How a building drawn as its Meshy model comes down (render/BuildingCollapse.gd):
#   "on"  - where a fall was made for it (tools/blender/sim_collapse.py), it breaks
#     up and falls down in one piece of movement, drawn over the sim's own debris,
#     which is thrown exactly as before but not shown.
#   "off" - debris_style alone.
# Draw-only and live. It needs debris_style "chunks". No row: always on in
# Ascension.
const BUILDING_COLLAPSE_CHOICES := ["on", "off"]
var building_collapse := "on"
# Which build's MODEL SHADE LAW render/model.gdshader runs on the decoded models
# (docs/engine/decodes/model_shade_d3d.md):
#   "d3d"   - D3DPopTB.exe, DECODED and oracle-held (model_shade_d3d): the face
#             shade becomes a MODULATE grey min(8s, 255) - linear, capped at the
#             texel - after the distance haze, so models ~12+ cells beyond the
#             camera focus draw as BLACK silhouettes against the sky, as every
#             retail recording shows. The faithful look's value.
#   "poptb" - popTB.exe's FADE ramp 2^((s-32)/16): far models only dim to 0.26
#             and sunlit faces brighten to 1.47x. Ascension's default (our
#             models read brighter and never go black at a distance).
#   "ascension" - OURS (render/asc_shade.gdshaderinc, docs/ascension/README.md
#             "Model shading"): popTB's sun law, plus a cast from the level's
#             sky on unlit faces, a soft rim on the side away from the sun, and
#             AERIAL PERSPECTIVE - a far model goes toward the level's horizon
#             colour instead of dimming. Reaches the decoded models, the Meshy
#             buildings and the 3D people alike; compiled in by a define, so
#             the other two choices run the shaders as they were.
# Applies live (ModelLoader.set_shade_law, Main._apply_model_shade).
# "ascension" is the Ascension DEFAULT since 2026-11-14, with the haze
# capped at 25% and mixed in gamma space (AscShade.HAZE_MAX).
const MODEL_SHADE_CHOICES := ["d3d", "poptb", "ascension"]
var model_shade := "ascension"
# UNIT READABILITY (OURS, the 3D people of unit_model "meshy" only; each its own
# define in render/unit_vat.gdshader, independent of model_shade; live):
#   unit_rim "tribe"      - a rim in the owner's colour round each person's
#                           silhouette, so pale people read against pale ground.
#   unit_outline "on"     - ACCESSIBILITY: a bold solid outline in the owner's
#                           colour (dark inner edge) round every person, 3D and
#                           sprite alike, constant on-screen width. Clothes are
#                           not touched. (Replaces unit_tribe_boost, whose
#                           saturation boost read like Bloodlust; a saved boost
#                           is dropped, not carried over: a different look.)
# Both default "off" (an accessibility option stays the player's choice).
const UNIT_RIM_CHOICES := ["off", "tribe"]
var unit_rim := "off"
const UNIT_OUTLINE_CHOICES := ["off", "on"]
var unit_outline := "off"
var ssao := true            # ambient occlusion in terrain creases and under props
var vsync := true
var fullscreen := false
var resolution_scale := 1.0 # render scale; <1 for performance, >1 supersamples
# OURS: the 3D render's pixel budget. "auto" leaves a window of up to
# RENDER_NATIVE_PIXELS (1080p, a little over) at its own resolution; a bigger
# one (a Retina window is 2880x1544 = 4.4 Mpx) is rendered at
# RENDER_CAP_PIXELS and upscaled to the window with FSR 1.0 - the UI is 2D and
# stays at window resolution. "off" renders at the window's own resolution times
# resolution_scale. Measured on an M1 (docs/ascension/perf_retina/): the 3D
# frame costs ~10 ms per Mpx here (terrain fill, sea, bigf0 taps), so a
# 2880x1544 window ran at ~21 fps and 1.7 Mpx brings it to 60. It is a look key
# (Faithful is native resolution).
var render_cap := "auto"
# THE DRAWN-FRAME CAP (the original's DrawFrameRateLimit, default 40, clamped
# 12..60; sim/DrawClock.gd). It clocks every drawn-frame animation (fire
# panels, sparkles, blinks, the start camera, flybys) and NEVER the game speed.
# A look key: Ascension runs 60, Faithful the original's 40. `--gfx draw_cap=N`
# takes any N in 12..60 (the harness's range); the Options row offers 40 / 60.
var draw_cap := 60
# The level flyby is throttled to 24 steps a second (decoded, both editions: its
# ~25 s length depends on it). Ascension keeps DRAWING at the full frame rate and
# interpolates the camera between those steps; Faithful steps it bare. The same
# key smooths the rolling demo's replayed camera (one step per game turn).
var flyby_smooth := true
const RENDER_NATIVE_PIXELS := 2300000.0
const RENDER_CAP_PIXELS := 1700000.0
var ui_scale := 1.0         # UI scales independently of the world view
# The FRONT END on launch (ui/TitleScreen.gd, docs/formats/menu-system.md
# §11): the boot screen, then the title. Off boots straight into the campaign,
# as every launch did before the front end existed. Harness runs and level
# flags skip it regardless (TitleScreen.should_show).
var show_splash := true
# The Bullfrog logo movie before the boot screen (ui/IntroFmv.gd): the engine
# always plays it (0x4a51ca), so this is on by default and in the faithful
# preset. `--gfx intro=0` / `--skip-intro` skip it; harness runs always do.
var intro_fmv := true
# The front end is a 640x480 frame (the engine switches the display mode to
# 640x480x8 for it), scaled to fit the window. true (OURS, the default)
# upscales it bilinear; the faithful preset uses nearest, the frame's pixels.
var title_smooth := true
# The side panel's mini-globe glyph (ui/SidePanel.gd globe_glyph_visible_x):
#   "engine"  - default and faithful: 0x405c80's box centring, which puts the
#               art ~1.5*screen_w/640 - 1 px left of its tile above 800, as the
#               original does;
#   "visible" - OURS, opt-in: the opaque art centred on the frame's opaque
#               columns (identical at 640, within half a pixel at 800).
var panel_glyphs := "engine"
# How the side panel sizes its ICON sprites (ui/SidePanel.gd icon_scale_mode):
# "width" - Faithful: the engine's rule, art px * screen_w/640 on both axes
# (FUN_004018a0 @0x401974), which makes a glyph taller against its tile on a
# wide window; "fit" - OURS: art px * min(screen_w/640, screen_h/480), the
# 640x480 icon-to-tile proportion at every window shape. The live portrait
# follows it too (SidePanel.portrait_k).
var panel_icon_scale := "fit"
# How big the side panel's COUNT digits are drawn (ui/SidePanel.gd
# count_scale_mode): "engine" - Faithful: the engine's font blitted at 1:1
# screen pixels at every resolution (the 0x404909 / 0x404bf8 count paints), so
# on a 4K window a count is ~6 px tall under a glyph ~6x its art size;
# "scaled" - OURS: the same font at an integer scale, floor(min(w/640,
# h/480)), so a count keeps its 640x480 size against its tile. Ascension-only,
# no row (rule 5): nobody would turn it off inside Ascension.
var panel_count_scale := "scaled"
var invert_pan_x := false   # flip A/D map scrolling
var invert_pan_y := false   # flip W/S map scrolling


# The Options page offers each spell's look as Ascension (the chosen default)
# or Original only; the other variants stay reachable through --gfx. A saved
# value that is now unlisted (an older pick) moves to the default.
const SPELL_VFX_DEFAULTS := {"blast_vfx": "particles", "lightning_vfx": "storm",
	"spell_shot_vfx": "plume", "firestorm_vfx": "skyfire", "volcano_vfx": "flow",
	"tornado_vfx": "storm", "swarm_vfx": "cloud", "spell_clouds": "ascension",
	"earthquake_vfx": "rift",
	"erosion_vfx": "torrent", "flatten_vfx": "press", "landbridge_vfx": "earthworks",
	"swamp_vfx": "murky", "invisibility_vfx": "shimmer", "shield_vfx": "rings",
	"bloodlust_vfx": "rage", "hypnotism_vfx": "stars", "convert_vfx": "radiant",
	"teleport_vfx": "beam", "ghost_army_vfx": "spectral", "angel_vfx": "harbinger",
	"armageddon_vfx": "apocalypse"}


# Variants offered on the Ascension page beside the default (kept on load).
const SPELL_VFX_EXTRA := {"spell_shot_vfx": ["sparkle"]}


func fix_spell_vfx() -> void:
	for k in SPELL_VFX_DEFAULTS:
		var v = get(k)
		if v != "original" and v != SPELL_VFX_DEFAULTS[k] \
				and not (v in SPELL_VFX_EXTRA.get(k, [])):
			set(k, SPELL_VFX_DEFAULTS[k])


# A retired monument_model value (the old "meshy_cine" head) falls back to the
# default.
func fix_monument_model() -> void:
	if monument_model != "original" and not (monument_model in MONUMENT_MODEL_CHOICES):
		monument_model = "meshy"


func load_or_default() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(path) == OK:
		msaa = cfg.get_value("graphics", "msaa", msaa)
		fxaa = cfg.get_value("graphics", "fxaa", fxaa)
		taa = cfg.get_value("graphics", "taa", taa)
		_shadows_saved_ok = int(cfg.get_value("graphics", "shadows_rev", 0)) >= SHADOWS_REV
		if _shadows_saved_ok:
			shadows = cfg.get_value("graphics", "shadows", shadows)
		glow = cfg.get_value("graphics", "glow", glow)
		sky = cfg.get_value("graphics", "sky", sky)
		# sky_art and sky_lens are no longer player choices (2026-11-19: fixed at
		# the Direct3D art and its fading mesh, what the GOG build draws); a saved
		# value is not read back. `--gfx sky_art=sky0` / `sky_lens=plane` still
		# reach the software sheet and the flat plane for comparison.
		sky_style = cfg.get_value("graphics", "sky_style", sky_style)
		cloud_style = cfg.get_value("graphics", "cloud_style", cloud_style)
		if not (cloud_style in CLOUD_STYLE_ROW):
			cloud_style = "lit"
		if not (sky_style in SKY_STYLE_ROW):
			sky_style = "original"
		terrain = cfg.get_value("graphics", "terrain", terrain)
		terrain_theme = cfg.get_value("graphics", "terrain_theme", terrain_theme)
		# terrain_detail is no longer a player choice (2026-11-19: on the engine
		# ground its tile flips and bump map are compiled out, so On and Off
		# drew the same frame); a saved value is not read back.
		# terrain_scale is no longer a player choice (2026-11-19: fixed at 3 —
		# on the engine ground it only scales the rock on steep faces); a saved
		# value is not read back. `--gfx terrain_scale=N` still reaches it.
		terrain_quality = cfg.get_value("graphics", "terrain_quality", terrain_quality)
		sky_theme = cfg.get_value("graphics", "sky_theme", sky_theme)
		sky_brightness = cfg.get_value("graphics", "sky_brightness", sky_brightness)
		sky_seam = cfg.get_value("graphics", "sky_seam", sky_seam)
		ground_scatter = cfg.get_value("graphics", "ground_scatter", ground_scatter)
		for k in GROUND_LOOK_KEYS:
			set(k, cfg.get_value("graphics", k, get(k)))
		planet_screen = cfg.get_value("graphics", "planet_screen", planet_screen)
		for k in SOLAR_KEYS:
			var sv = cfg.get_value("graphics", k, get(k))
			if sv in SOLAR_KEYS[k]:
				set(k, sv)
		fire_blend = cfg.get_value("graphics", "fire_blend", fire_blend)
		sculpt_repeat = cfg.get_value("graphics", "sculpt_repeat", sculpt_repeat)
		sculpt_range = cfg.get_value("graphics", "sculpt_range", sculpt_range)
		region_fill = cfg.get_value("graphics", "region_fill", region_fill)
		drag_region = cfg.get_value("graphics", "drag_region", drag_region)
		unit_marker = cfg.get_value("graphics", "unit_marker", unit_marker)
		hover_style = cfg.get_value("graphics", "hover_style", hover_style)
		hut_model = cfg.get_value("graphics", "hut_model", hut_model)
		fix_hut_model()
		guardpost_model = cfg.get_value("graphics", "guardpost_model", guardpost_model)
		if not guardpost_model in GUARDPOST_ROW:
			guardpost_model = "fire_low"
		# hut_crest is no longer a player choice (2026-11-18: the Meshy panels,
		# row removed); a saved "new" is not read back. `--gfx hut_crest=new`
		# still reaches the other crest for comparison.
		var dsv := str(cfg.get_value("graphics", "drag_style", drag_style))
		drag_style = dsv if dsv in DRAG_STYLE_CHOICES else drag_style
		var dfv := str(cfg.get_value("graphics", "drag_fill", drag_fill))
		drag_fill = dfv if dfv in DRAG_FILL_CHOICES else drag_fill
		var dbv := str(cfg.get_value("graphics", "drag_beam", drag_beam))
		drag_beam = dbv if dbv in DRAG_BEAM_CHOICES else drag_beam
		# hut_yard is fixed at "none" (2026-11-14: the original's terrain yard
		# is the best; the row was removed). A stored floor/dark choice is ignored;
		# --gfx hut_yard= still reaches it for A/B checks.
		tower_lookout = cfg.get_value("graphics", "tower_lookout", tower_lookout)
		if not tower_lookout in TOWER_LOOKOUT_ROW:
			tower_lookout = "v2"
		unit_model = cfg.get_value("graphics", "unit_model", unit_model)
		if not (unit_model in UNIT_MODEL_CHOICES):
			unit_model = "meshy"
		tree_model = cfg.get_value("graphics", "tree_model", tree_model)
		fix_tree_model()
		monument_model = cfg.get_value("graphics", "monument_model", monument_model)
		fix_monument_model()
		fix_spell_vfx()
		boat_model = cfg.get_value("graphics", "boat_model", boat_model)
		balloon_model = cfg.get_value("graphics", "balloon_model", balloon_model)
		if cfg.has_section_key("graphics", "vehicle_model") \
				and not cfg.has_section_key("graphics", "boat_model"):
			seed_vehicle_models(str(cfg.get_value("graphics", "vehicle_model")))
		fix_vehicle_model()
		woodpile_model = cfg.get_value("graphics", "woodpile_model", woodpile_model)
		if not woodpile_model in WOODPILE_MODEL_CHOICES:
			woodpile_model = "ascension"
		fireball_flinch = cfg.get_value("graphics", "fireball_flinch", fireball_flinch)
		if not fireball_flinch in FIREBALL_FLINCH_CHOICES:
			fireball_flinch = "ascension"
		creature_model = cfg.get_value("graphics", "creature_model", creature_model)
		if not creature_model in CREATURE_MODEL_CHOICES:
			creature_model = "original"
		talon_model = cfg.get_value("graphics", "talon_model", talon_model)
		if not talon_model in TALON_MODEL_CHOICES:
			talon_model = "tribe"
		for tk in ["talon_blue", "talon_red", "talon_yellow", "talon_green"]:
			var tv = cfg.get_value("graphics", tk, get(tk))
			if tv in TALON_DESIGN_CHOICES:
				set(tk, tv)
		popup_dissolve = cfg.get_value("graphics", "popup_dissolve", popup_dissolve)
		# smoke_blend is no longer a player choice (2026-11-20: its row gave way
		# to Chimney smoke and Ruin smoke); a saved value is not read back.
		# `--gfx smoke_blend=poptb` still reaches the software blend.
		model_shade = cfg.get_value("graphics", "model_shade", model_shade)
		if not model_shade in MODEL_SHADE_CHOICES:
			model_shade = "poptb"
		# Software left the Model shading row (2026-11-21): Faithful is the
		# Direct3D law, Ascension ours. A saved Software reads as Ascension;
		# `--gfx model_shade=poptb` still reaches it.
		if model_shade == "poptb":
			model_shade = "ascension"
		unit_rim = cfg.get_value("graphics", "unit_rim", unit_rim)
		if not unit_rim in UNIT_RIM_CHOICES:
			unit_rim = "off"
		unit_outline = cfg.get_value("graphics", "unit_outline", unit_outline)
		if not unit_outline in UNIT_OUTLINE_CHOICES:
			unit_outline = "off"
		popup_scale = cfg.get_value("graphics", "popup_scale", popup_scale)
		menu_scale = cfg.get_value("graphics", "menu_scale", menu_scale)
		# Stored under a new key since 2026-10-14: a file saved while "0" was
		# the default would otherwise pin the retired guess forever.
		menu_palette = cfg.get_value("graphics", "menu_text_palette", menu_palette)
		ground_colour = cfg.get_value("graphics", "ground_colour", ground_colour)
		ssao = cfg.get_value("graphics", "ssao", ssao)
		draw_cap = clampi(int(cfg.get_value("graphics", "draw_cap", draw_cap)), 12, 60)
		flyby_smooth = bool(cfg.get_value("graphics", "flyby_smooth", flyby_smooth))
		invert_pan_x = cfg.get_value("controls", "invert_pan_x", invert_pan_x)
		invert_pan_y = cfg.get_value("controls", "invert_pan_y", invert_pan_y)
		vsync = cfg.get_value("display", "vsync", vsync)
		fullscreen = cfg.get_value("display", "fullscreen", fullscreen)
		resolution_scale = cfg.get_value("display", "resolution_scale", resolution_scale)
		ui_scale = cfg.get_value("ui", "scale", ui_scale)
		show_splash = cfg.get_value("ui", "show_splash", show_splash)
		intro_fmv = cfg.get_value("ui", "intro_fmv", intro_fmv)
		title_smooth = cfg.get_value("ui", "title_smooth", title_smooth)
		panel_glyphs = cfg.get_value("ui", "panel_glyphs", panel_glyphs)
		if not harness_run():
			_load_options(cfg)
			load_look(cfg)
	persist_options = not harness_run()
	var args := user_args()
	ask_edition = bool(cfg.get_value("edition", "ask", true))
	_edition = resolve_edition(args, String(cfg.get_value("edition", "played", "")),
		harness_run(), launch_choice)
	# Every run, harness included: a --shot run is the Faithful edition unless
	# it says otherwise, and so draws the Faithful LOOK unless told (`--gfx
	# look=ascension`, `--edition ascension`, or any `--gfx key=` below, which
	# _apply_cmdline applies afterwards). It used to skip this for a harness,
	# which left the compiled Ascension defaults on screen in a Faithful run.
	apply_edition_look()
	save_edition()
	_apply_cmdline()


# A screenshot/verification/automation run: the options a player picked must
# not reach it, and it must never write the player's config ([edition],
# [options], [look], graphics). Decided by ONE predicate over the user args,
# by ALLOWLIST: a player's launch carries only the arguments in PLAYER_ARGS
# (the edition chosen at launch, the Debug menu chord's `--dev`, a relaunch's
# `--open-save`, and `--gfx` overrides, which save_options already keeps out of
# the file), so ANY other argument — `--shot`, `--headless`-style harness
# flags such as `--quit-tick`, `--deterministic`, `--rolling-demo`,
# `--save-dir`, `--level` ... or the explicit `--no-persist` — makes it a
# harness run. An allowlist, so a harness flag added later is covered without
# anyone remembering to list it here.
const PLAYER_ARGS := {"--edition": 1, "--choose-edition": 0, "--dev": 0, "--open-save": 1,
	"--gfx": 1}


# The user args the game may see (OURS, tester build: docs/release/README.md 3.1
# item 3). Plain OS.get_cmdline_user_args() except in an exported tester build
# (feature tag `tester`), where only PLAYER_ARGS pass and every harness flag
# (--shot, --deterministic, --level ...) is ignored. LaunchArgs.gd wraps this
# for every other runtime file.
static func user_args() -> PackedStringArray:
	var raw := OS.get_cmdline_user_args()
	return raw if not OS.has_feature("tester") else filter_player_args(raw)


static func filter_player_args(args: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	var i := 0
	while i < args.size():
		var a := String(args[i])
		if PLAYER_ARGS.has(a):
			var n: int = PLAYER_ARGS[a]
			for k in range(n + 1):
				if i + k < args.size():
					out.append(args[i + k])
			i += n + 1
		else:
			i += 1
	return out

static func harness_run() -> bool:
	return harness_args(user_args())


static func harness_args(args: PackedStringArray) -> bool:
	var i := 0
	while i < args.size():
		var a := String(args[i])
		if not PLAYER_ARGS.has(a):
			return true        # --no-persist, --shot, any harness flag or stray word
		if i + int(PLAYER_ARGS[a]) >= args.size():
			return true        # a player flag missing its value: not a launcher's
		i += 1 + int(PLAYER_ARGS[a])
	return false


# The option keys, in the [options] section, with their kinds.
const OPTION_KEYS := ["tooltips_scrolling", "rotation_control_cursor", "flip_rotation",
	"stay_selected", "autocast", "sound_on", "sfx_volume", "music_on", "music_volume",
	"sound_quality_high", "sky_on", "footsteps", "landscape_detail_high",
	"quick_defaults", "screen_res", "gamma"]


func _load_options(cfg: ConfigFile) -> void:
	# Autocast predates the section; its old key still counts.
	autocast = cfg.get_value("game", "autocast", autocast)
	for k in OPTION_KEYS:
		set(k, cfg.get_value("options", k, get(k)))


# Write the option `keys` the player just changed (all of them when empty),
# leaving every other key as the file has it — so a run under --gfx overrides
# or the faithful preset cannot persist those overrides just because the
# player touched an option.
func save_options(keys: Array = []) -> void:
	if not persist_options:
		return
	var cfg := ConfigFile.new()
	cfg.load(path)
	for k in (keys if not keys.is_empty() else OPTION_KEYS):
		if String(k) in OPTION_KEYS:
			cfg.set_value("options", String(k), get(String(k)))
		if String(k) == "autocast":
			cfg.set_value("game", "autocast", autocast)
	cfg.save(path)


# The compiled defaults (0x5a9a60) for every option — what a fresh 1.02
# install starts from, and what the faithful preset pins.
func reset_options() -> void:
	tooltips_scrolling = false; rotation_control_cursor = false
	flip_rotation = false; stay_selected = true; autocast = true
	sound_on = true; sfx_volume = 127; music_on = true; music_volume = 55
	sound_quality_high = false
	sky_on = true; footsteps = true; landscape_detail_high = false
	quick_defaults = 0; screen_res = ""; gamma = 256; filtering = 1


func save() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("graphics", "msaa", msaa)
	cfg.set_value("graphics", "fxaa", fxaa)
	cfg.set_value("graphics", "taa", taa)
	cfg.set_value("graphics", "shadows", shadows)
	cfg.set_value("graphics", "shadows_rev", SHADOWS_REV)
	cfg.set_value("graphics", "glow", glow)
	cfg.set_value("graphics", "sky", sky)
	cfg.set_value("graphics", "sky_art", sky_art)
	cfg.set_value("graphics", "sky_lens", sky_lens)
	cfg.set_value("graphics", "sky_style", sky_style)
	cfg.set_value("graphics", "cloud_style", cloud_style)
	cfg.set_value("graphics", "terrain", terrain)
	cfg.set_value("graphics", "terrain_theme", terrain_theme)
	cfg.set_value("graphics", "terrain_detail", terrain_detail)
	cfg.set_value("graphics", "terrain_scale", terrain_scale)
	cfg.set_value("graphics", "terrain_quality", terrain_quality)
	cfg.set_value("graphics", "sky_theme", sky_theme)
	cfg.set_value("graphics", "sky_brightness", sky_brightness)
	cfg.set_value("graphics", "sky_seam", sky_seam)
	cfg.set_value("graphics", "ground_scatter", ground_scatter)
	for k in GROUND_LOOK_KEYS:
		cfg.set_value("graphics", k, get(k))
	cfg.set_value("graphics", "planet_screen", planet_screen)
	for k in SOLAR_KEYS:
		cfg.set_value("graphics", k, get(k))
	cfg.set_value("graphics", "fire_blend", fire_blend)
	cfg.set_value("graphics", "sculpt_repeat", sculpt_repeat)
	cfg.set_value("graphics", "sculpt_range", sculpt_range)
	cfg.set_value("graphics", "drag_region", drag_region)
	cfg.set_value("graphics", "unit_marker", unit_marker)
	cfg.set_value("graphics", "hover_style", hover_style)
	cfg.set_value("graphics", "hut_model", hut_model)
	cfg.set_value("graphics", "guardpost_model", guardpost_model)
	cfg.set_value("graphics", "hut_crest", hut_crest)
	cfg.set_value("graphics", "hut_yard", hut_yard)
	cfg.set_value("graphics", "tower_lookout", tower_lookout)
	cfg.set_value("graphics", "unit_model", unit_model)
	cfg.set_value("graphics", "tree_model", tree_model)
	cfg.set_value("graphics", "monument_model", monument_model)
	cfg.set_value("graphics", "boat_model", boat_model)
	cfg.set_value("graphics", "balloon_model", balloon_model)
	cfg.set_value("graphics", "drag_style", drag_style)
	cfg.set_value("graphics", "drag_fill", drag_fill)
	cfg.set_value("graphics", "drag_beam", drag_beam)
	cfg.set_value("graphics", "creature_model", creature_model)
	cfg.set_value("graphics", "woodpile_model", woodpile_model)
	cfg.set_value("graphics", "fireball_flinch", fireball_flinch)
	cfg.set_value("graphics", "talon_model", talon_model)
	cfg.set_value("graphics", "talon_blue", talon_blue)
	cfg.set_value("graphics", "talon_red", talon_red)
	cfg.set_value("graphics", "talon_yellow", talon_yellow)
	cfg.set_value("graphics", "talon_green", talon_green)
	cfg.set_value("graphics", "popup_dissolve", popup_dissolve)
	cfg.set_value("graphics", "smoke_blend", smoke_blend)
	cfg.set_value("graphics", "model_shade", model_shade)
	cfg.set_value("graphics", "unit_rim", unit_rim)
	cfg.set_value("graphics", "unit_outline", unit_outline)
	cfg.set_value("graphics", "region_fill", region_fill)
	cfg.set_value("graphics", "popup_scale", popup_scale)
	cfg.set_value("graphics", "menu_scale", menu_scale)
	cfg.set_value("graphics", "menu_text_palette", menu_palette)
	cfg.set_value("game", "autocast", autocast)
	cfg.set_value("graphics", "ground_colour", ground_colour)
	cfg.set_value("graphics", "ssao", ssao)
	cfg.set_value("graphics", "draw_cap", draw_cap)
	cfg.set_value("graphics", "flyby_smooth", flyby_smooth)
	cfg.set_value("controls", "invert_pan_x", invert_pan_x)
	cfg.set_value("controls", "invert_pan_y", invert_pan_y)
	cfg.set_value("display", "vsync", vsync)
	cfg.set_value("display", "fullscreen", fullscreen)
	cfg.set_value("display", "resolution_scale", resolution_scale)
	cfg.set_value("ui", "scale", ui_scale)
	cfg.set_value("ui", "show_splash", show_splash)
	cfg.set_value("ui", "intro_fmv", intro_fmv)
	cfg.set_value("ui", "title_smooth", title_smooth)
	cfg.set_value("ui", "panel_glyphs", panel_glyphs)
	cfg.save(path)


# The faithful preset is our VERIFICATION path (CLAUDE.md rule 5): it renders
# what the game rendered, which is how we check a decode is right. Kept as a
# named function rather than inline in the command-line parser so the test
# suite can assert its contents without going through a command line.
#
# Note what it does NOT turn off: the ORIGINAL ground art stays. What goes is
# our detail work on top of it. "Faithful" means the game's own look, not
# "every feature off".
func apply_preset(name: String) -> bool:
	if name != "faithful":
		return false
	# The LOOK part (every visual key) is shared with the live Faithful /
	# Ascension toggle: LOOK_FAITHFUL below holds each value with the reasoning
	# the keys used to carry inline. What stays here is the part the live toggle
	# must NOT touch: the sim-side sculpt keys and the player's Options.
	set_look("faithful")
	sculpt_repeat = false      # one element per press, as the engine does
	sculpt_range = true        # ...and only within 14 cells of the site
	# The walker draw's share in INPUT turns (FUN_0046f080, [0x5ca84c]): above
	# game speed 0 the figure slides the last move and jumps the rest. Not a
	# look key (it moves with the clock, not the art), so it lives here.
	walker_draw = "engine"
	# Every Options-menu value at its compiled default (0x5a9a60) — what a
	# fresh 1.02 install runs: Autocast on (row 47), sky on, Landscape Detail
	# Low (the 16-sample lattice), SFX 127, music 55... (menu-system.md §12).
	reset_options()
	return true


# --- THE LOOK: Faithful <-> Ascension (OURS) ---------------------------------
# One control flips the whole VISUAL side of the game between two named presets:
#   "faithful"  - the original's look: LOOK_FAITHFUL, the table below.
#   "ascension" - ours: the player's own values for the same keys.
# "Look" means pixels only. The simulation-side keys the faithful preset also
# sets (sculpt_repeat, sculpt_range) and the player's Options-menu values
# (reset_options: sound, music, autocast, tooltips, landscape detail...) are NOT
# in it - they keep their own per-level / per-player setting (CLAUDE.md rule 5).
#
# Flipping to Faithful snapshots the current look values; flipping back restores
# THAT snapshot, so Ascension is whatever the player had, not a default.
#
# Each value below is what the old inline preset forced, with its reasoning:
#  * The sky is the decoded backdrop with the D3D art (D3DPopTB.exe is what a GOG
#    install runs), the mesh lens, and NO seam repair (that is our change to
#    Bullfrog's art; this is what the original drew, hairline included).
#  * The ground is FORCED to the game's own sources (bigf0 colour, disp0 grain,
#    cliff0, the bigf0 sea, the watdisp wave) rather than left to whatever the
#    user set; terrain_quality "original" makes the shader read bigf0's dithered
#    rows literally rather than low-passing them. (The reference path must not
#    inherit a hand-tuned ramp - that was our invention.)
#  * region_fill off: the decoded circle, rim exposed at big windows. popup /
#    menu scale 1.0: the original's 1:1 blits. title_smooth off: the front end's
#    640x480 pixels, unfiltered. panel_glyphs engine: 0x405c80's own centring.
#  * drag band / classic unit markers; hover "rim" and popup dissolve "on" are
#    popTB's look, which is what the footage we compare against shows.
#  * planets: D3DPopTB.exe's planet-select screen.
#  * hut_model original: the decoded dwellings (obj145..obj180), not our
#    Ascension huts. tree_model original: likewise the decoded trees.
#    Ascension huts. monument_model original: the decoded stone head and Vault.
#    talon_model original: the decoded reincarnation-site talon stone.
#    unit_model original: people as the engine's billboard sprites.
const LOOK_FAITHFUL := {
	"msaa": 0, "fxaa": false, "taa": false, "shadows": false, "glow": false,
	"sky": "backdrop", "sky_art": "d3d", "sky_brightness": 1.0, "sky_lens": "mesh", "sky_style": "original",
	"cloud_style": "original",
	"sky_seam": "off",
	"region_fill": false, "popup_scale": 1.0, "menu_scale": 1.0,
	"title_smooth": false, "panel_glyphs": "engine", "panel_icon_scale": "width", "panel_count_scale": "engine",
	"drag_region": "band", "drag_style": "original", "drag_fill": "mesh", "drag_beam": "kite", "unit_marker": "classic", "hover_style": "rim",
	"hover_bracket": "fixed", "health_bar_px": "fixed", "hover_rim_px": "fixed",
	"sky_marquee": "off",
	"cursor_art": "original",
	"popup_dissolve": "on", "smoke_blend": "d3d", "chimney_smoke": "original", "ruin_smoke": "original", "debris_style": "original", "building_collapse": "off", "model_shade": "d3d", "unit_rim": "off", "unit_outline": "off", "hut_model": "original", "tree_model": "original",
	"guardpost_model": "original", "tower_lookout": "original", "hut_crest": "meshy", "hut_yard": "none",
	"unit_model": "original",
	"monument_model": "original", "talon_model": "original", "boat_model": "original", "balloon_model": "original",
	"creature_model": "original", "woodpile_model": "original",
	"fireball_flinch": "original",
	"talon_blue": "crescent", "talon_red": "stack", "talon_yellow": "fork", "talon_green": "twin",
	"planets": "d3d", "planet_corona": "vertex", "planet_noise": "file",
	"overview_build": "d3d", "planet_screen": "original",
	"solar_sun": "plasma", "solar_sky": "nebula", "solar_planets": "terrain",
	"uw_solar_layout": "chapters",
	"terrain": "textured", "terrain_detail": false,
	"terrain_quality": "original", "terrain_scale": 1.0,
	"ground_colour": "bigfade", "ground_grain": "disp0", "ground_cliff": true,
	"rock_blend": "off",
	"lava": "off", "water": "bigfade", "water_wave": true,
	"water_style": "original",
	"coast_style": "original",
	"blast_vfx": "original", "lightning_vfx": "original", "lightning_stroke": "flat",
	"ground_scatter": "off",
	"spell_shot_vfx": "original", "sparkle_plus": "off",
	"firestorm_vfx": "original", "volcano_vfx": "original",
	"building_fire_vfx": "original", "fire_smoke": "puffs", "bolt_cloud": "puffs", "person_fire_vfx": "original",
	"panel_fire_vfx": "original",
	"tornado_vfx": "original", "swarm_vfx": "original", "spell_clouds": "original", "hurricane_clouds": "bands", "thunder_clouds": "deck",
	"earthquake_vfx": "original", "erosion_vfx": "original", "flatten_vfx": "original",
	"landbridge_vfx": "original", "swamp_vfx": "original",
	"invisibility_vfx": "original", "shield_vfx": "original",
	"bloodlust_vfx": "original", "hypnotism_vfx": "original",
	"convert_vfx": "original", "teleport_vfx": "original",
	"ghost_army_vfx": "original", "angel_vfx": "original", "armageddon_vfx": "original",
	"shore_waves": "lapping",
	"ground_detail": "option", "footprint_grid": "detail", "footprint_soft": "off",
	"coast_rag": "off",
	"ground_cavity": "off", "ground_moisture": "off", "worn_paths": "off", "worn_far": "off",
	"disturbed_earth": "off", "rite_vfx": "original", "death_vfx": "original", "death_clips": "single",
	"ground_macro": "off", "ground_edges": "off", "cloud_shadows": "off",
	"ground_contact": "off", "ground_shade": "engine", "ground_material": "original",
	"vfx_lights": "off", "camera_impulse": "off", "spell_flash": "rect",
	"ground_scars": "off", "lightning_afterimage": "off", "spell_peak": "off", "spell_trails": "off",
	"firestorm_detail": "off", "refract_ring": "off", "vfx_kit": "off", "cast_lightning": "off", "stride_sync": "off", "carry_bundle": "simple", "pray_motion": "turn", "fire_light": "stepped", "smooth_text": "off", "one_sun": "off", "sky_depth": "off", "sea_light": "off", "wind": "off", "unit_pop": "off",
	"quality": "standard", "sun_shadows": "maps",
	"ssao": false, "render_cap": "off", "draw_cap": 40, "flyby_smooth": false,
}
# The Ascension solar system's sub-looks: key -> choices, Ascension's first.
const SOLAR_KEYS := {"solar_sun": ["fiery", "plasma"], "solar_sky": ["cool", "nebula"],
	"solar_planets": ["map", "terrain"], "uw_solar_layout": ["chapters", "triads", "quartets", "spiral"]}
const GROUND_LOOK_KEYS := ["ground_detail", "footprint_grid", "footprint_soft", "coast_rag",
	"ground_cavity", "ground_moisture", "worn_paths", "worn_far", "disturbed_earth",
	"ground_scars", "ground_macro", "ground_edges", "cloud_shadows", "ground_contact", "ground_shade",
	"ground_material"]
const LOOK_NAMES := ["faithful", "ascension"]

# The active look, and the player's own values while Faithful is showing.
var look := "ascension"
var look_snapshot := {}
# The player's custom look (the values the Options "Look : Custom" row holds
# while the master row is on Faithful or Ascension).
var look_custom := {}


# --- THE EDITION (CLAUDE.md rule 5) ---------------------------------------------
# "faithful" (the original) or "ascension" (ours), chosen at LAUNCH and read-only
# afterwards: `--edition faithful|ascension`, else the last edition played
# ([edition] played in the config), else Faithful. A harness run (harness_run:
# --shot or any other non-player argument) defaults to Faithful, reads no config and NEVER writes one. The edition sets
# the default LOOK at launch (apply_edition_look); the live look toggle stays
# independent of it afterwards.
const EDITIONS := ["faithful", "ascension"]
var _edition := "faithful"
var edition: String:
	get:
		return _edition
	set(_v):
		pass        # read-only: chosen at launch (--edition), never assigned


# The edition a launch asks for: the one picked in this process (the launch
# chooser, the main menu's switch), else the `--edition` argument when valid,
# else the stored one when valid, else Faithful. The pick comes first because it
# is always the later answer: a save of the other edition relaunches the game
# with the flag, and the switch then did nothing until the player quit.
static func resolve_edition(args: PackedStringArray, stored := "", harness := false,
		chosen := "") -> String:
	if chosen in EDITIONS:
		return chosen
	for i in range(args.size() - 1):
		if args[i] == "--edition" and args[i + 1] in EDITIONS:
			return args[i + 1]
	# A harness run reads no stored edition: Faithful unless it asks.
	return stored if (stored in EDITIONS and not harness) else "faithful"


# --- THE LAUNCH CHOOSER (OURS, ui/EditionChooser.gd) ----------------------------
# A player's launch with no `--edition` asks which edition to play before the
# front end draws, unless the player ticked "Always start in this edition"
# ([edition] ask = false). Holding Shift at launch, or `--choose-edition`,
# asks anyway; the Ascension page's Gameplay tab turns asking back on. A
# harness run never asks. Asked once per process: the pick is kept in
# `launch_choice` through the scene reloads that follow.
static var launch_choice := ""
var ask_edition := true


static func chooser_needed(args: PackedStringArray, ask: bool, harness: bool,
		shift := false) -> bool:
	if launch_choice != "" or "--edition" in args:
		return false
	if "--choose-edition" in args:
		return true          # asked for by name (a harness shot of it too)
	return not harness and (ask or shift)


# The chooser's answer: this process plays `ed`, and `remember` stops future
# launches asking.
func choose_edition(ed: String, remember: bool) -> void:
	if not ed in EDITIONS:
		return
	print("EDITION_CHOSEN %s remember=%s" % [ed, remember])
	launch_choice = ed
	_edition = ed
	apply_edition_look()
	save_edition()
	set_ask_edition(not remember)


func set_ask_edition(v: bool) -> void:
	ask_edition = v
	if not persist_options:
		return
	var cfg := ConfigFile.new()
	cfg.load(path)
	cfg.set_value("edition", "ask", v)
	cfg.save(path)


# The default look of the edition: Faithful's look for the Faithful edition,
# the player's own for Ascension (a harness run reads no stored look, so its
# Ascension is the compiled defaults). Every run, harness included: a plain
# --shot run is Faithful, look and all, unless its arguments say otherwise.
func apply_edition_look() -> void:
	if _edition == "faithful":
		if look != "faithful":
			set_look("faithful")
	elif look == "faithful":
		set_look("ascension")


# Persist the edition played (real runs only, and only when it changed).
func save_edition() -> void:
	if not persist_options:
		return
	var cfg := ConfigFile.new()
	cfg.load(path)
	if String(cfg.get_value("edition", "played", "")) == _edition:
		return
	cfg.set_value("edition", "played", _edition)
	cfg.save(path)


# The look keys: the ones the live toggle flips.
static func look_keys() -> Array:
	return LOOK_FAITHFUL.keys()


# The current value of every look key.
func look_values() -> Dictionary:
	var d := {}
	for k in LOOK_FAITHFUL:
		d[k] = get(k)
	return d


# Switch the look; false for an unknown name. Faithful snapshots the player's
# values first (once - re-applying while already faithful keeps the snapshot);
# Ascension restores that snapshot, or the defaults when there is none (a
# fresh install, a --gfx preset=faithful run that never had a player's values).
func set_look(name: String) -> bool:
	if name == "faithful":
		if look != "faithful":
			look_snapshot = look_values()
		look = "faithful"
		for k in LOOK_FAITHFUL:
			set(k, LOOK_FAITHFUL[k])
		return true
	if name == "ascension":
		var vals: Dictionary = look_snapshot
		if vals.is_empty():
			vals = ascension_defaults()
		migrate_vehicle_model(vals)
		for k in LOOK_FAITHFUL:
			if vals.has(k) and typeof(vals[k]) == typeof(get(k)):
				set(k, vals[k])
		fix_hut_model()
		fix_vehicle_model()
		fix_tree_model()
		look = "ascension"
		look_snapshot = {}
		return true
	return false


# A hut_model that is no longer offered (a saved "ascension", "meshy_v4",
# "tribe"...) reads as "meshy".
func fix_hut_model() -> void:
	if not hut_model in HUT_MODEL_CHOICES:
		hut_model = "meshy"


# A vehicle_model no longer offered ("meshy_v1": the retired first Meshy boat
# and balloon) reads as "meshy", the Meshy choice that remains.
func fix_vehicle_model() -> void:
	boat_model = _vehicle_choice(boat_model)
	balloon_model = _vehicle_choice(balloon_model)


static func _vehicle_choice(v: String) -> String:
	if v == "meshy_v1":
		return "meshy"
	return v if v in VEHICLE_MODEL_CHOICES else "original"


# The retired combined vehicle_model (a saved value, or the `--gfx
# vehicle_model=X` shorthand) sets both new keys.
func seed_vehicle_models(v: String) -> void:
	boat_model = _vehicle_choice(v)
	balloon_model = boat_model


# A look dictionary (a snapshot or saved values) holding the retired
# vehicle_model: the key becomes boat_model and balloon_model (unless the
# dictionary already names them), and is dropped.
static func migrate_vehicle_model(d: Dictionary) -> void:
	if not d.has("vehicle_model"):
		return
	var v := _vehicle_choice(str(d["vehicle_model"]))
	if not d.has("boat_model"):
		d["boat_model"] = v
	if not d.has("balloon_model"):
		d["balloon_model"] = v
	d.erase("vehicle_model")


# What Ascension means with nothing to restore: a fresh Settings' own values.
static func ascension_defaults() -> Dictionary:
	var fresh = load("res://Settings.gd").new()
	return fresh.look_values()


# THE OPTIONS MASTER ROW ("Look : Ascension / Faithful / Custom", ui/LookRows.gd).
# "faithful" while the faithful look shows; otherwise "ascension" when every look
# key holds Ascension's default and "custom" when the player has moved any.
func look_state() -> String:
	if look == "faithful":
		return "faithful"
	var d := ascension_defaults()
	for k in LOOK_FAITHFUL:
		if k != "quality" and get(k) != d.get(k, get(k)):
			return "custom"
	return "ascension"


# THE OPTIONS QUALITY ROW (Standard / High, under the master Look row): how the
# Ascension look is lit, whatever the rows below it say. It never makes the look
# read Custom, and the master row leaves it alone. The Faithful look has no High,
# so asking for it there brings Ascension back.
func choose_quality(q: String) -> bool:
	if not (q in QUALITY_CHOICES) or q == quality:
		return false
	if look == "faithful":
		choose_look("custom" if look_kept_custom() else "ascension")
	quality = q
	if look_state() == "custom":
		look_custom = look_values()
	return true


# The look parked behind Faithful has rows the player moved.
func look_kept_custom() -> bool:
	var d := ascension_defaults()
	for k in look_snapshot:
		if k != "quality" and look_snapshot[k] != d.get(k, look_snapshot[k]):
			return true
	return false


# The master row's choice. "custom" is available once a custom look has been
# stashed (by leaving it for another state); false when it is not.
func choose_look(state: String) -> bool:
	var cur := look_state()
	var q := str(look_snapshot.get("quality", "standard")) if cur == "faithful" else quality
	if cur == "custom":
		look_custom = look_values()
	elif cur == "faithful" and state != "faithful" and look_kept_custom():
		look_custom = look_snapshot.duplicate()     # the player's own look, parked
	match state:
		"faithful":
			return set_look("faithful")
		"ascension":
			look_snapshot = {}
			set_look("ascension")
			quality = q
			return true
		"custom":
			if look_custom.is_empty():
				return false
			look_snapshot = look_custom
			set_look("ascension")
			quality = q
			return true
	return false


# One per-improvement row. Editing while Faithful shows turns the look into the
# player's own (its values become Ascension's custom ones), so the master reads
# Custom.
func set_look_value(key: String, value) -> bool:
	if not LOOK_FAITHFUL.has(key):
		return false
	if look == "faithful":
		look = "ascension"
		look_snapshot = {}
	set(key, value)
	if look_state() == "custom":
		look_custom = look_values()
	return true


# Persist which look is active and the player's snapshot, in [look] only (the
# rest of the file is left as it is). Real runs only - a harness run or a test's
# bare Settings never writes (persist_options).
func save_look() -> void:
	if not persist_options:
		return
	var cfg := ConfigFile.new()
	cfg.load(path)
	cfg.set_value("look", "preset", look)
	cfg.set_value("look", "snapshot", look_snapshot)
	cfg.set_value("look", "custom", look_custom)
	# The values themselves: a per-row Options change is the player's own look.
	cfg.set_value("look", "values", look_values() if look == "ascension" else {})
	cfg.save(path)


# Read it back. Faithful is re-applied over the loaded values (several look keys
# are never persisted, so they would otherwise come back as defaults).
func load_look(cfg: ConfigFile) -> void:
	var snap = cfg.get_value("look", "snapshot", {})
	var cus = cfg.get_value("look", "custom", {})
	if typeof(cus) == TYPE_DICTIONARY:
		look_custom = cus
	var vals = cfg.get_value("look", "values", {})
	if typeof(snap) == TYPE_DICTIONARY:
		migrate_vehicle_model(snap)
	if typeof(vals) == TYPE_DICTIONARY:
		migrate_vehicle_model(vals)
		for k in vals:
			if k == "shadows" and not _shadows_saved_ok:
				continue
			if k == "hut_crest" or k == "ground_detail" or k == "footprint_grid" \
					or k == "stride_sync" or k == "building_collapse" or k == "terrain_scale" \
					or k == "terrain_detail" or k == "sky_art" or k == "sky_lens" \
					or k == "hurricane_clouds" or k == "smoke_blend" or k == "pray_motion" or k == "smooth_text" or k == "fire_light" \
					or k == "panel_count_scale" or k == "fire_smoke" or k == "bolt_cloud" or k == "one_sun" or k == "sky_depth" or k == "sea_light" or k == "wind" or k == "unit_pop" or k == "spell_trails" or k == "sun_shadows" or k == "overview_build":
				continue   # no longer player choices (2026-11-18): Meshy panels; High
			if k == "guardpost_model" and not (vals[k] in GUARDPOST_ROW):
				guardpost_model = "fire_low"
				continue
			# The Modern sea left the page (2026-11-18); a saved one reads as the
			# Ascension sea. `--gfx water_style=modern` still reaches it.
			if k == "cloud_style" and not (vals[k] in CLOUD_STYLE_ROW):
				cloud_style = "lit"
				continue
			if k == "sky_style" and not (vals[k] in SKY_STYLE_ROW):
				sky_style = "original"
				continue
			# Ground light's "Models' light" left the page (2026-11-21); a saved one
			# reads as Ascension (the haze). `--gfx ground_shade=ascension` still reaches it.
			if k == "ground_shade" and vals[k] == "ascension":
				ground_shade = "haze"
				continue
			if k == "model_shade" and vals[k] == "poptb":
				model_shade = "ascension"
				continue
			# The fire rows are Faithful / Ascension (the 3D fire) since 2026-12-26; a
			# saved older Ascension fire reads as it. `--gfx` still reaches the old ones.
			if k in ["building_fire_vfx", "person_fire_vfx", "panel_fire_vfx"] and vals[k] in ["flames", "blaze"]:
				set(k, "volume")
				continue
			# Impact flash (spell_peak) is no longer a choice: always on for the
			# Ascension spells it touches (Meteor, Sacrifice). --gfx still reaches it.
			if k == "spell_peak":
				continue
			if k == "quality" and not (vals[k] in QUALITY_CHOICES):
				continue
			if k == "water_style" and vals[k] == "modern":
				water_style = "stylised"
				continue
			if LOOK_FAITHFUL.has(k) and typeof(vals[k]) == typeof(get(k)):
				set(k, vals[k])
		fix_hut_model()
		fix_vehicle_model()
		fix_monument_model()
		fix_tree_model()
		fix_spell_vfx()
	if typeof(snap) == TYPE_DICTIONARY and snap.has("shadows") and not _shadows_saved_ok:
		snap["shadows"] = shadows
	if typeof(snap) == TYPE_DICTIONARY and snap.has("terrain_scale"):
		snap["terrain_scale"] = terrain_scale   # no row: never restore an old pick
	if typeof(snap) == TYPE_DICTIONARY and snap.has("terrain_detail"):
		snap["terrain_detail"] = terrain_detail
	if typeof(snap) == TYPE_DICTIONARY and snap.has("cloud_style") \
			and not (snap["cloud_style"] in CLOUD_STYLE_ROW):
		snap["cloud_style"] = "lit"
	if typeof(snap) == TYPE_DICTIONARY and snap.has("sky_style") \
			and not (snap["sky_style"] in SKY_STYLE_ROW):
		snap["sky_style"] = "original"
	if typeof(snap) == TYPE_DICTIONARY and snap.get("ground_shade", "") == "ascension":
		snap["ground_shade"] = "haze"
	if typeof(snap) == TYPE_DICTIONARY and snap.get("model_shade", "") == "poptb":
		snap["model_shade"] = "ascension"
	for fk in ["building_fire_vfx", "person_fire_vfx", "panel_fire_vfx"]:
		if typeof(snap) == TYPE_DICTIONARY and snap.get(fk, "") in ["flames", "blaze"]:
			snap[fk] = "volume"
	if typeof(snap) == TYPE_DICTIONARY and snap.has("spell_peak"):
		snap["spell_peak"] = "on"
	for fixed in ["sky_art", "sky_lens", "hurricane_clouds", "smoke_blend", "spell_trails"]:
		if typeof(snap) == TYPE_DICTIONARY and snap.has(fixed):
			snap[fixed] = get(fixed)
	for d in [snap, look_custom]:
		if typeof(d) == TYPE_DICTIONARY and d.has("overview_build"):
			d["overview_build"] = overview_build
	if cfg.get_value("look", "preset", "ascension") == "faithful" \
			and typeof(snap) == TYPE_DICTIONARY:
		look = "ascension"          # so set_look takes no new snapshot
		set_look("faithful")
		look_snapshot = snap


# `--gfx key=value`, repeatable. Also `--gfx preset=faithful`.
func _apply_cmdline() -> void:
	var a := user_args()
	for i in range(a.size()):
		if a[i] != "--gfx" or i + 1 >= a.size():
			continue
		var kv := a[i + 1].split("=")
		if kv.size() != 2:
			continue
		_apply_gfx_kv(kv[0], kv[1])


# One `--gfx key=value` pair (also what a test drives).
func _apply_gfx_kv(k: String, v: String) -> void:
	match k:
		"preset":
			apply_preset(v)
		# OURS: the live toggle's two looks, by name (look part only).
		"look": set_look(v)
		"world": world = v
		"route_native": route_native = v
		"curve_scale": curve_scale = float(v)
		"msaa": msaa = int(v)
		"terrain": terrain = v
		"terrain_theme": terrain_theme = v
		"terrain_detail": terrain_detail = v == "1" or v == "true"
		"terrain_scale": terrain_scale = float(v)
		"terrain_quality": terrain_quality = v
		"ground_colour": ground_colour = v
		"ground_alt_scale": ground_alt_scale = float(v)
		"ground_light": ground_light = float(v)
		"ground_grain": ground_grain = v
		"ground_recon": ground_recon = v == "1" or v == "true"
		"ground_lattice": ground_lattice = float(v)
		"ground_cliff": ground_cliff = v == "1" or v == "true"
		"rock_blend": rock_blend = "off" if v in ["off", "0", "false"] else "on"
		"lava": lava = "off" if v in ["off", "0", "false"] else "crust"
		"ground_relief": ground_relief = int(v)
		"water": water = v
		"water_wave": water_wave = v == "1" or v == "true"
		"water_style": water_style = v if v in ["original", "stylised", "modern"] else "original"
		"coast_style": coast_style = v if v in ["original", "stylised"] else "original"
		"blast_vfx": blast_vfx = v if v in BLAST_VFX_CHOICES else "original"
		"lightning_vfx": lightning_vfx = v if v in LIGHTNING_VFX_CHOICES else "original"
		"lightning_stroke": lightning_stroke = v if v in LIGHTNING_STROKE_CHOICES else "flat"
		"spell_shot_vfx": spell_shot_vfx = v if v in SPELL_SHOT_VFX_CHOICES else "original"
		"rite_vfx": rite_vfx = v if v in RITE_VFX_CHOICES else "original"
		"death_vfx": death_vfx = v if v in DEATH_VFX_CHOICES else "original"
		"death_clips": death_clips = v if v in DEATH_CLIPS_CHOICES else "varied"
		"rite_rope": rite_rope = v if v in RITE_ROPE_CHOICES else "sparkle"
		"rite_marker": rite_marker = v if v in RITE_MARKER_CHOICES else "sparks"
		"sparkle_plus": sparkle_plus = v if v in SPARKLE_PLUS_CHOICES else "off"
		"firestorm_vfx": firestorm_vfx = v if v in FIRESTORM_VFX_CHOICES else "original"
		"volcano_vfx": volcano_vfx = v if v in VOLCANO_VFX_CHOICES else "original"
		"fire_smoke": fire_smoke = v if v in ["volume", "puffs"] else "puffs"
		"bolt_cloud": bolt_cloud = v if v in ["volume", "puffs"] else "puffs"
		"building_fire_vfx": building_fire_vfx = v if v in BUILDING_FIRE_VFX_CHOICES else "original"
		"person_fire_vfx": person_fire_vfx = "blaze" if v == "flames" else (v if v in PERSON_FIRE_VFX_CHOICES else "original")
		"panel_fire_vfx": panel_fire_vfx = v if v in PANEL_FIRE_VFX_CHOICES else "original"
		"tornado_vfx": tornado_vfx = v if v in TORNADO_VFX_CHOICES else "original"
		"swarm_vfx": swarm_vfx = v if v in SWARM_VFX_CHOICES else "original"
		"spell_clouds": spell_clouds = v if v in SPELL_CLOUDS_CHOICES else "original"
		"hurricane_clouds": hurricane_clouds = v if v in HURRICANE_CLOUDS_CHOICES else "volume"
		"thunder_clouds": thunder_clouds = v if v in THUNDER_CLOUDS_CHOICES else "deck"
		"shore_waves": shore_waves = v if v in SHORE_WAVES_CHOICES else "lapping"
		"earthquake_vfx": earthquake_vfx = v if v in QUAKE_VFX_CHOICES else "original"
		"erosion_vfx": erosion_vfx = v if v in EROSION_VFX_CHOICES else "original"
		"flatten_vfx": flatten_vfx = v if v in FLATTEN_VFX_CHOICES else "original"
		"landbridge_vfx": landbridge_vfx = v if v in BRIDGE_VFX_CHOICES else "original"
		"swamp_vfx": swamp_vfx = v if v in SWAMP_VFX_CHOICES else "original"
		"invisibility_vfx": invisibility_vfx = v if v in INVISIBILITY_VFX_CHOICES else "original"
		"shield_vfx": shield_vfx = v if v in SHIELD_VFX_CHOICES else "original"
		"bloodlust_vfx": bloodlust_vfx = v if v in BLOODLUST_VFX_CHOICES else "original"
		"hypnotism_vfx": hypnotism_vfx = v if v in HYPNOTISM_VFX_CHOICES else "original"
		"convert_vfx": convert_vfx = v if v in CONVERT_VFX_CHOICES else "original"
		"teleport_vfx": teleport_vfx = v if v in TELEPORT_VFX_CHOICES else "original"
		"ghost_army_vfx": ghost_army_vfx = v if v in GHOST_ARMY_VFX_CHOICES else "original"
		"angel_vfx": angel_vfx = v if v in ANGEL_VFX_CHOICES else "original"
		"armageddon_vfx": armageddon_vfx = v if v in ARMAGEDDON_VFX_CHOICES else "original"
		"sky_wind": sky_wind = v == "1" or v == "true"
		"sky_storm": sky_storm = v == "1" or v == "true"
		"sky_seam": sky_seam = v
		"ground_scatter": ground_scatter = "on" if v in ["on", "1", "true"] else "off"
		"ground_detail": ground_detail = "high" if v == "high" else "option"
		"footprint_grid": footprint_grid = "low" if v == "low" else "detail"
		"footprint_soft": footprint_soft = "on" if v in ["on", "1", "true"] else "off"
		"coast_rag": coast_rag = "eroded" if v == "eroded" else "off"
		"ground_cavity": ground_cavity = "on" if v in ["on", "1", "true"] else "off"
		"ground_moisture": ground_moisture = "on" if v in ["on", "1", "true"] else "off"
		"worn_paths": worn_paths = "on" if v in ["on", "1", "true"] else "off"
		"worn_far": worn_far = "on" if v in ["on", "1", "true"] else "off"
		"disturbed_earth": disturbed_earth = "on" if v in ["on", "1", "true"] else "off"
		"ground_macro": ground_macro = "on" if v in ["on", "1", "true"] else "off"
		"ground_edges": ground_edges = "on" if v in ["on", "1", "true"] else "off"
		"cloud_shadows": cloud_shadows = "on" if v in ["on", "1", "true"] else "off"
		"ground_contact": ground_contact = "on" if v in ["on", "1", "true"] else "off"
		"ground_shade": ground_shade = v if v in ["haze", "ascension"] else "engine"
		"ground_material": ground_material = "detail" if v == "detail" else "original"
		"vfx_lights": vfx_lights = "on" if v in ["on", "1", "true"] else "off"
		"camera_impulse": camera_impulse = v if v in CAMERA_IMPULSE_CHOICES else "off"
		"spell_flash": spell_flash = v if v in SPELL_FLASH_CHOICES else "rect"
		"ground_scars": ground_scars = "on" if v in ["on", "1", "true"] else "off"
		"lightning_afterimage": lightning_afterimage = "on" if v in ["on", "1", "true"] else "off"
		"spell_peak": spell_peak = "on" if v in ["on", "1", "true"] else "off"
		"spell_trails": spell_trails = "on" if v in ["on", "1", "true"] else "off"
		"firestorm_detail": firestorm_detail = "on" if v in ["on", "1", "true"] else "off"
		"refract_ring": refract_ring = "on" if v in ["on", "1", "true"] else "off"
		"cast_lightning": cast_lightning = "on" if v in ["on", "1", "true"] else "off"
		"building_collapse": building_collapse = "on" if v in ["on", "1", "true"] else "off"
		"stride_sync": stride_sync = "on" if v in ["on", "1", "true"] else "off"
		"carry_bundle": carry_bundle = "simple" if v in ["simple", "off", "0", "false"] else "meshy"
		"wind": wind = "on" if v in ["on", "1", "true"] else "off"
		"unit_pop": unit_pop = "on" if v in ["on", "1", "true"] else "off"
		"sea_light": sea_light = "on" if v in ["on", "1", "true"] else "off"
		"quality": quality = v if v in QUALITY_CHOICES else "standard"
		"sun_shadows": sun_shadows = "traced" if v in ["traced", "on", "1", "true"] else "maps"
		"one_sun": one_sun = "on" if v in ["on", "1", "true"] else "off"
		"sky_depth": sky_depth = v if v == "volume" else "on" if v in ["on", "1", "true"] else "off"
		"smooth_text": smooth_text = "on" if v in ["on", "1", "true"] else "off"
		"pray_motion": pray_motion = "turn" if v in ["turn", "off", "0", "false"] else "calm"
		"fire_light": fire_light = "stepped" if v in ["stepped", "off", "0", "false"] else "smooth"
		"vfx_kit": vfx_kit = "on" if v in ["on", "1", "true"] else "off"
		"fire_blend": fire_blend = v
		"insects": insects = v if v in ["block", "moth"] else "block"
		"walker": walker = "glide" if v == "glide" else "engine"
		"walker_draw": walker_draw = v if v in ["lag", "engine"] else "smooth"
		"planets": planets = v if v in ["d3d", "poptb"] else "d3d"
		"overview_build": overview_build = v if v in ["d3d", "poptb"] else "d3d"
		"planet_screen": planet_screen = v if v in ["original", "ascension"] else "ascension"
		"solar_sun", "solar_sky", "solar_planets", "uw_solar_layout":
			set(k, v if v in SOLAR_KEYS[k] else SOLAR_KEYS[k][0])
		"planet_corona": planet_corona = v if v in ["vertex", "pls"] else "vertex"
		"planet_noise": planet_noise = "zero" if v == "zero" else "file"
		"formations": formations = not (v == "0" or v == "false" or v == "off")
		"sculpt_repeat": sculpt_repeat = v == "1" or v == "true"
		"sculpt_range": sculpt_range = v == "1" or v == "true"
		"tower_pull": tower_pull = v == "1" or v == "true"
		"region_fill": region_fill = v == "1" or v == "true"
		"popup_scale": popup_scale = float(v)
		"menu_scale": menu_scale = float(v)
		"menu_palette": menu_palette = v
		"autocast": autocast = v == "1" or v == "true"
		# The Options menu's values (menu 13), for verification runs.
		"tooltips": tooltips_scrolling = v == "scrolling"
		"rotation": rotation_control_cursor = v == "control"
		"flip_rotation": flip_rotation = v == "1" or v == "true"
		"stay_selected": stay_selected = v == "1" or v == "true"
		"sound": sound_on = v == "1" or v == "true"
		"sfx_volume": sfx_volume = clampi(int(v), 0, 127)
		"music": music_on = v == "1" or v == "true"
		"music_volume": music_volume = clampi(int(v), 0, 127)
		"sky_clouds": sky_on = v == "1" or v == "true"
		"footsteps": footsteps = v == "1" or v == "true"
		"landscape_detail": landscape_detail_high = v == "high"
		# Options > Direct3D > Filtering: 0/off = point-sampled terrain and sea
		# (popTB.exe's look), 1/bilinear = the D3D default. See terrain.gdshader.
		"filtering": filtering = 0 if v in ["0", "off", "point", "nearest"] else 1
		"screen_res": screen_res = v
		"drag_region": drag_region = v
		"unit_marker": unit_marker = v
		"hover_style": hover_style = v if v in ["rim", "d3d"] else "d3d"
		"panel_icon_scale": panel_icon_scale = v if v in ["fit", "width"] else "width"
		"panel_count_scale": panel_count_scale = "engine" if v in ["engine", "off", "0", "false"] else "scaled"
		"hover_bracket": hover_bracket = v if v in ["fixed", "scaled"] else "fixed"
		"health_bar_px": health_bar_px = v if v in ["fixed", "scaled"] else "fixed"
		"hover_rim_px": hover_rim_px = v if v in ["fixed", "scaled"] else "fixed"
		"sky_marquee": sky_marquee = v if v in ["off", "on"] else "off"
		"cursor_art": cursor_art = v if v in ["original", "upscaled"] else "original"
		"hut_model": hut_model = "original" if v in ["original", "0", "off", "faithful"] \
			else (v if v in HUT_MODEL_CHOICES else "meshy")
		"guardpost_model": guardpost_model = v if v in GUARDPOST_MODEL_CHOICES else "fire_low"
		"tower_lookout": tower_lookout = v if v in TOWER_LOOKOUT_CHOICES else ("v2" if v in ["v1", "trimmed"] else "original")
		"hut_crest": hut_crest = v if v in HUT_CREST_CHOICES else "meshy"
		"hut_yard": hut_yard = v if v in HUT_YARD_CHOICES else "none"
		"unit_model": unit_model = "original" if v in ["original", "0", "off", "faithful", "sprite"] \
			else "meshy"
		"tree_model": tree_model = "original" if v in ["original", "0", "off", "faithful"] \
			else (v if v in TREE_MODEL_CHOICES else "meshy")
		"drag_style": drag_style = v if v in DRAG_STYLE_CHOICES else "original"
		"drag_fill": drag_fill = v if v in DRAG_FILL_CHOICES else "mesh"
		"drag_beam": drag_beam = v if v in DRAG_BEAM_CHOICES else "kite"
		"vehicle_model": seed_vehicle_models(v)
		"boat_model": boat_model = _vehicle_choice(v)
		"balloon_model": balloon_model = _vehicle_choice(v)
		"monument_model": monument_model = "original" if v in ["original", "0", "off", "faithful"] \
			else "meshy"
		"creature_model": creature_model = "meshy" if v == "meshy" else "original"
		"woodpile_model": woodpile_model = "original" \
			if v in ["original", "0", "off", "faithful", "sprite"] else "ascension"
		"fireball_flinch": fireball_flinch = "original" \
			if v in ["original", "0", "off", "faithful"] else "ascension"
		"talon_model": talon_model = "original" if v in ["0", "off", "faithful"] \
			else (v if v in TALON_MODEL_CHOICES else "tribe")
		"talon_blue", "talon_red", "talon_yellow", "talon_green":
			if v in TALON_DESIGN_CHOICES:
				set(k, v)
		"popup_dissolve": popup_dissolve = "off" if v in ["0", "off", "false", "d3d"] else "on"
		"smoke_blend": smoke_blend = v if v in SMOKE_BLEND_CHOICES else "d3d"
		"chimney_smoke": chimney_smoke = "original" \
			if v in ["original", "0", "off", "faithful"] else "ascension"
		"ruin_smoke": ruin_smoke = "original" \
			if v in ["original", "0", "off", "faithful"] else "ascension"
		"debris_style": debris_style = "original" \
			if v in ["original", "0", "off", "faithful"] else "chunks"
		"model_shade": model_shade = v if v in MODEL_SHADE_CHOICES else "poptb"
		"unit_rim": unit_rim = v if v in UNIT_RIM_CHOICES else "off"
		"unit_outline": unit_outline = v if v in UNIT_OUTLINE_CHOICES else "off"
		"ssao": ssao = v == "1" or v == "true"
		"draw_cap": draw_cap = clampi(int(v), 12, 60)
		"flyby_smooth": flyby_smooth = v == "1" or v == "true"
		"fxaa": fxaa = v == "1" or v == "true"
		"taa": taa = v == "1" or v == "true"
		"shadows": shadows = v == "1" or v == "true"
		"glow": glow = v == "1" or v == "true"
		"sky": sky = v
		"sky_art": sky_art = v
		"sky_lens": sky_lens = v
		"sky_style": sky_style = v
		"cloud_style": cloud_style = v if v in CLOUD_STYLE_CHOICES else "original"
		"sky_theme": sky_theme = v
		"sky_brightness": sky_brightness = float(v)
		"resolution_scale": resolution_scale = float(v)
		"render_cap": render_cap = "off" if v == "off" else "auto"
		"ui_scale": ui_scale = float(v)
		"vsync": vsync = v == "1" or v == "true"
		"invert_pan_x": invert_pan_x = v == "1" or v == "true"
		"invert_pan_y": invert_pan_y = v == "1" or v == "true"
		"splash": show_splash = v == "1" or v == "true"
		"intro": intro_fmv = v == "1" or v == "true" or v == "on"
		"title_smooth": title_smooth = v == "1" or v == "true"
		"panel_glyphs": panel_glyphs = v
		_: push_warning("Unknown --gfx key: " + k)


# The 3D scale actually used for a window of `win` pixels: resolution_scale,
# lowered (render_cap "auto") to RENDER_CAP_PIXELS once the 3D target would pass
# RENDER_NATIVE_PIXELS.
func effective_render_scale(win: Vector2) -> float:
	var k := resolution_scale
	if render_cap == "auto" and win.x > 0.0 and win.y > 0.0:
		var px := win.x * win.y * k * k
		if px > RENDER_NATIVE_PIXELS:
			k *= sqrt(RENDER_CAP_PIXELS / px)
	return clampf(k, 0.25, 4.0)


func msaa_mode() -> int:
	match msaa:
		1: return Viewport.MSAA_2X
		2: return Viewport.MSAA_4X
		3: return Viewport.MSAA_8X
		_: return Viewport.MSAA_DISABLED


func describe() -> String:
	return ("world=%s msaa=%s fxaa=%s taa=%s shadows=%s glow=%s sky=%s/%s scale=%.2f "
		+ "terrain=%s/%s detail=%s ground=%s") % [
		world, msaa, fxaa, taa, shadows, glow, sky, sky_art, resolution_scale,
		terrain, terrain_theme, terrain_detail, ground_colour]
