extends Node3D
#
# THE ASCENSION SPELL CLOUD (OURS). One reusable cloud for every spell that draws
# one: the Thunderstorm's and Hurricane's decks, Lightning's cloud (and so every
# storm bolt's), and the Tornado's parent cloud. Settings.spell_clouds =
# "ascension" | "original"; "original" never shows one of these, so every
# spell keeps its decoded sprites (or, for the two Ascension storms, their
# first flat decks) exactly as before.
#
# RENDER ONLY. Nothing here reads or writes the sim; a cloud ages on its own
# clock (or the storm's), seeded from its placement, so two runs draw alike.
#
#   the mass    - one MultiMesh of soft billboard puffs (render/spell_cloud.
#                 gdshader): ONE draw call, ~25-220 quads, 3 texture taps a
#                 fragment. Each puff is shaded as a lumpy sphere (lit tops, dark
#                 undersides, a silver rim), its noise turning slowly so the
#                 mass churns; the puffs orbit with a differential swirl, bob,
#                 and gather/disperse puff by puff.
#   lightning   - flash() lights the puffs from inside, strongest near the strike.
#   the shadow  - a terrain-seated soft dark patch (spell_cloud_shadow.gdshader),
#                 one more draw call, drifting with the swirl.
#
# Parameters (the `opts` of `build`): radius, clear (eye), count, base/thick (the
# deck's height and depth, wu), smin/smax (puff radius), arms/twist (spiral
# bands), wall_r/wall_h/wall_n (an eyewall column), lit/dark (tint colours),
# darkness, density, swirl, life/grow/fade (self-timed) or set_level() (driven),
# lightning (auto flash at birth), shadow (strength), seed.
#
# A cloud is built either SELF-PLACED (place(fx, fy, h): it stands where the
# grid says, rebased round the camera focus like HurricaneFx) or as a CHILD of
# a node that already stands there (self_place = false).

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PUFF := preload("res://render/spell_cloud.gdshader")
const STYLES := preload("res://render/SpellCloudStyles.gd")
const SHADOW := preload("res://render/spell_cloud_shadow.gdshader")
const BANDS := preload("res://render/spell_cloud_bands.gdshader")
const RAIN := preload("res://render/spell_cloud_rain.gdshader")
const HEAD := preload("res://render/spell_thunderhead.gdshader")
const CloudVolume := preload("res://render/CloudVolume.gd")

# Settings.spell_clouds != "original", pushed by Main every frame so a spell in
# progress swaps on its next frame.
static var enabled := true
# Settings.hurricane_clouds != "bands", pushed by Main: which of the Hurricane's
# two built styles draws (puffs, or the v2 spiral bands).
static var hurricane_puffs := true
# Settings.hurricane_clouds, pushed by Main: "puffs" | "bands" | "storm1".."storm5".
# HurricaneFx builds the matching cloud and rebuilds it when this changes.
static var hurricane_style := "volume"
# Per cloud: never draw (the Hurricane's "deck" look builds one but shows only the deck).
var hidden := false
# Settings.thunder_clouds != "deck", pushed by Main: which of the Thunderstorm's
# two built clouds draws (the towering thunderhead, or the first flat deck).
static var thunder_tower := true

# Dev-only (THUNDER_CLOUD_RENDER set): the render comparison sheet wants the storm's
# cloud alone, so a bolt's own flash-cloud is not built.
static var dev_no_bolt := false

# Settings.bolt_cloud == "volume", pushed by Main: a bolt falls out of a small
# thunderhead with real depth (spell_thunderhead.gdshader) instead of flat puffs.
static var bolt_volume := true

const FLASH_S := 0.35
const NOISE_N := 256
const SHADOW_GRID := 32

static var _noise: ImageTexture = null
static var _quad: QuadMesh = null
static var _shadow_mesh: ArrayMesh = null

# --- per-cloud state ---------------------------------------------------------
var self_place := true
var cx := 64.0
var cy := 64.0
var life := -1.0           # > 0: self-timed (seconds)
var grow_s := 1.0
var fade_s := 1.0
var age := 0.0
var ext_age := -1.0        # >= 0: the owner's clock
var level := 1.0           # driven level 0..1 (life <= 0)
var swirl := 0.0
var base_h := 4.4          # puff stack base above the node, wu
var thick := 1.2
var radius := 5.0
var clear := 0.0
var shadow_k := 0.5
var _mat: ShaderMaterial
var _smat: ShaderMaterial = null
var _mmi: MultiMeshInstance3D
var _smi: MeshInstance3D = null
var _bmat: ShaderMaterial = null   # band layers (Hurricane, Tornado)
var _bmi: MultiMeshInstance3D = null
var _rmat: ShaderMaterial = null   # rain curtains (Thunderstorm)
var _rmi: MultiMeshInstance3D = null
var _switch := false       # builds both styles (the Hurricane); one draws
var _flash := 0.0
var _flash_pos := Vector3.ZERO
var _shadow_extent := 6.0
var _hmap_img: Image = null
var _hmap_tex: ImageTexture = null
var _hmap_n := 0
var _hmap_org := Vector2.ZERO
var _alt_cb := Callable()
var _dying := false
var _fade := 1.0
var _seed := 0.0
var _kind := ""            # "deck" / "tower": a Thunderstorm cloud shown by thunder_tower
var _xmats: Array = []     # DEV-ONLY alternative rendering (THUNDER_CLOUD_RENDER): its materials
var _render := 0
var _head: ShaderMaterial = null   # the bolt's thunderhead
var _strokes: Array = []           # ...and the strokes that light it: [when, how bright, where]


# --- construction ------------------------------------------------------------

# opts keys documented at the top; presets below fill them.
static func build(opts: Dictionary) -> Node3D:
	var n: Node3D = load("res://render/SpellCloud.gd").new()
	n.call("_setup", opts)
	return n


# The Thunderstorm's deck: a slate thunderhead about the storm's own area (a
# little under `cloud_r`), flat and held high above the action, with rain
# curtains hanging from it.
static func thunder(cloud_r: float, shadow := 0.55) -> Node3D:
	var n: Node3D = build({"radius": cloud_r * 0.82, "count": 40, "base": 5.6, "thick": 0.6,
		"smin": 0.9, "smax": 2.0, "darkness": 0.78, "swirl": 0.06, "density": 1.0,
		"lit": Color(0.72, 0.74, 0.82), "dark": Color(0.08, 0.08, 0.11),
		"shadow": shadow, "seed": 3.0, "dome": 1.0, "self_place": false,
		"rain": 16, "read_cap": 0.5})
	n._kind = "deck"
	return n


# Dev-only (harness: THUNDER_CLOUD_VARIANT env var, or --gfx thunder_cloud_variant
# via Main): which of the 16 Thunderstorm cloud IDEAS thunder_tower() builds.
# 1 is the flat deck (reference, the other build); 2..16 are the tower family.
# The shipped Thunderstorm tower (2026-11-16, from thunder_cloud_anvil_grid.jpg):
# idea 17 "Anvil: classic" (thunder_alt variant 16) drawn with render 21, technique 2's
# lit puffs + 11's storm veins in the darker smoky edge-falloff style. The env vars
# above still override both for comparison sheets.
const THUNDER_DEFAULT_SHAPE := 16
const THUNDER_DEFAULT_RENDER := 21
const THUNDER_NAMES := ["Flat deck (current)", "Classic anvil", "Narrow tower", "Tight cluster",
	"Stacked tiers", "Shelf wall", "Mammatus deck", "Swirling head", "Low rain shaft",
	"Multi-cell", "Wispy plume", "Boiling dome", "Lit top, black base", "Cauliflower",
	"Stem and canopy", "Wall-cloud collar",
	"Anvil: classic", "Anvil: low and broad", "Anvil: multi-cell"]


# The Thunderstorm's alternative clouds (Settings.thunder_clouds = "tower"; the
# shape is one of THUNDER_NAMES, `variant` 1..15 -> idea 2..16). Many small
# puffs so none reads as a huge blob; the rain curtains and shadow keep the
# storm's strike area (`rain_r`, `shadow_r`), the rain falling from the base.
static func thunder_alt(cloud_r: float, shadow := 0.55, variant := 1) -> Node3D:
	var rr := cloud_r * 0.82
	dev_no_bolt = OS.get_environment("THUNDER_CLOUD_RENDER") != ""
	var m := clampi(variant, 1, 18)
	# per idea: [mode, column radius (of rr), height, anvil radius (of rr), count,
	#   smin, smax, base, rain_r (of rr), darkness]
	var P: Array = [
		["column", 0.26, 6.2, 0.62, 120, 0.42, 1.0, 4.4, 0.7, 0.8],     # classic anvil
		["column", 0.14, 8.6, 0.20, 110, 0.34, 0.8, 4.4, 0.45, 0.8],    # narrow tower
		["cluster", 0.30, 3.4, 0.0, 130, 0.30, 0.7, 4.6, 0.6, 0.78],    # tight cluster
		["tiers", 0.34, 5.6, 0.0, 120, 0.40, 0.9, 4.4, 0.7, 0.8],       # stacked tiers
		["wall", 0.9, 2.6, 0.0, 130, 0.45, 1.0, 4.2, 0.8, 0.85],        # shelf wall
		["mammatus", 0.6, 1.2, 0.0, 130, 0.30, 0.9, 5.0, 0.75, 0.8],    # mammatus
		["swirl", 0.26, 6.0, 0.55, 130, 0.38, 0.9, 4.4, 0.7, 0.8],      # swirling head
		["shaft", 0.34, 2.4, 0.0, 70, 0.8, 1.5, 3.2, 0.55, 0.9],        # low rain shaft
		["multi", 0.16, 5.0, 0.0, 130, 0.34, 0.8, 4.4, 0.8, 0.8],       # multi-cell
		["plume", 0.10, 9.0, 0.0, 70, 0.25, 0.6, 4.6, 0.5, 0.75],       # wispy plume
		["dome", 0.36, 3.6, 0.0, 120, 0.4, 0.95, 4.4, 0.65, 0.8],       # boiling dome
		["column", 0.22, 6.6, 0.36, 120, 0.4, 0.95, 4.4, 0.65, 0.95],   # lit top, black base
		["cauli", 0.34, 6.0, 0.0, 130, 0.4, 1.1, 4.4, 0.7, 0.8],        # cauliflower
		["stem", 0.12, 6.0, 0.78, 110, 0.4, 0.9, 4.4, 0.7, 0.8],        # stem + canopy
		["collar", 0.36, 2.2, 0.0, 110, 0.4, 0.85, 4.0, 0.7, 0.85],     # wall-cloud collar
		# Round 3, the cumulonimbus shapes (idea 17..19). OURS (Ascension), heights chosen
		# by eye in wu (1 cell = 1 wu, altitude 1024 = 4 wu; the default view frames ~12 cells):
		# the base floats 5 wu up (a hut is ~1 wu), the body is wider than tall, the top
		# flattens into an anvil about as wide as the storm's cloud area, and the rain
		# covers the decoded RAIN_R (4.5 cells = rr) from the base down.
		["anvil", 0.62, 3.0, 0.95, 200, 0.40, 0.85, 4.6, 1.0, 0.85],     # classic anvil
		["anvil", 0.85, 2.2, 1.05, 190, 0.45, 0.95, 4.0, 1.0, 0.85],     # lower and broader
		["anvil", 0.42, 3.6, 0.60, 220, 0.38, 0.8, 4.6, 1.0, 0.85],      # multi-cell (3 cells)
	]
	var v: Array = P[m - 1]
	var n: Node3D = build({"radius": rr * (0.9 if v[0] == "anvil" else float(v[1]) * 2.0), "tower": true, "mode": v[0],
		"tower_r": rr * float(v[1]), "tower_h": float(v[2]), "anvil_r": rr * float(v[3]),
		"count": int(v[4]), "base": float(v[7]), "thick": float(v[2]),
		"smin": float(v[5]), "smax": float(v[6]), "darkness": float(v[9]), "swirl": 0.05 if v[0] != "swirl" else 0.5,
		"density": 1.0, "lit": Color(0.80, 0.82, 0.90), "dark": Color(0.06, 0.06, 0.09),
		"cells": 3 if m == 18 else 1, "neck": {16: 0.5, 17: 0.75, 18: 0.6}.get(m, 0.5),
		"shadow": shadow, "seed": 5.0 + m, "self_place": false,
		"rain": 16, "rain_r": rr * float(v[8]), "shadow_r": rr, "read_cap": 0.5,
		# Dev-only: THUNDER_CLOUD_RENDER=2..16 draws the same puffs another way
		# (render/SpellCloudStyles.gd); unset or 1 is the shipped billboard puffs.
		"render": clampi(int(OS.get_environment("THUNDER_CLOUD_RENDER")), 0, 23) \
			if OS.get_environment("THUNDER_CLOUD_RENDER") != "" else THUNDER_DEFAULT_RENDER})
	n._kind = "tower"
	return n


# The Hurricane's deck: streaming spiral bands in three layers (long, wispy,
# stretched along the spiral) round a clear eye, with the original's eyewall
# cone kept beside them.
static func hurricane(r_eye: float, r_wall: float, r_out: float, shadow := 0.5) -> Node3D:
	# Both styles are built (one draws, Settings.hurricane_clouds). PUFFS: the
	# first pass's lit cumulus, spread over the whole swirl (`spread` layout).
	var n: Node3D = build({"radius": r_out, "clear": r_eye + 0.9, "count": 160, "base": 4.2,
		"thick": 1.0, "smin": 0.28, "smax": 0.95, "spread": true, "spread_r": r_out * 0.92, "arms": 3.0, "twist": 3.2,
		"wall_r": r_wall, "wall_h": 3.6, "wall_n": 14, "darkness": 0.5, "swirl": -0.5,
		"lit": Color(0.78, 0.81, 0.90), "dark": Color(0.16, 0.17, 0.22),
		"shadow": shadow, "seed": 9.0, "self_place": false, "read_cap": 0.55,
		"switch": true,
		"bands": [[3.9, 1.02, 1.0, 0.8, 0.31], [4.5, 0.96, 0.8, 0.8, 0.62], [5.1, 0.9, 0.6, 0.7, 0.93]],
		"b_eye": r_eye + 0.4, "b_wall": r_wall, "b_twist": 2.1, "b_arms": 3.0,
		"b_spin": 1.0, "lift_r": r_out})
	n._kind = "hurricane"
	return n


# The Hurricane's STORM looks (OURS, Ascension; Settings.hurricane_clouds = storm1..5;
# 2026-11-17, from the Thunderstorm's treatment): dense dark bands that spiral into
# a clear eye, a towering eyewall, sun-lit normals so the undersides sink to black,
# inner lightning veins, drawn through render 21 (render/SpellCloudStyles.gd). Not
# separate puffs: the puffs overlap along each arm until they read as one band.
# Layout `_storm_layout`. Row 1 of docs/ascension/hurricane_cloud_grid.jpg is the
# puffs look; rows 2..6 are these.
const HURRICANE_NAMES := ["Puffs (current)", "Storm 1: dark bands", "Storm 2: towering wall",
	"Storm 3: tight fast bands", "Storm 4: broad overcast", "Storm 5: silver-lit"]


static func hurricane_storm(r_eye: float, r_wall: float, r_out: float, variant := 1, shadow := 0.5) -> Node3D:
	var m := clampi(variant, 1, 5)
	# per look: [arms, twist, count, band width at the eye (wu), at the rim (wu),
	#   thick, wall height, wall puffs, darkness, smoke, swirl, base, smin, smax, fade_k]
	var P: Array = [
		[3, 4.0, 420, 0.9, 1.4, 1.0, 5.5, 60, 0.85, 0.90, -0.45, 4.2, 0.38, 0.95, 1.0],   # dark bands
		[4, 3.6, 460, 0.8, 1.2, 1.1, 8.0, 110, 0.90, 1.00, -0.35, 4.2, 0.38, 0.95, 1.0],  # towering wall
		[6, 5.0, 480, 0.55, 0.9, 0.9, 5.5, 70, 0.85, 0.90, -0.90, 4.2, 0.32, 0.80, 1.0],  # tight, fast
		[3, 3.0, 520, 1.6, 3.0, 0.7, 4.2, 40, 0.95, 1.00, -0.30, 4.0, 0.45, 1.10, 0.5],   # broad overcast
		[3, 3.6, 420, 0.9, 1.4, 1.0, 6.5, 70, 0.60, 0.45, -0.50, 4.2, 0.38, 0.95, 1.0]]   # silver-lit
	var v: Array = P[m - 1]
	var n: Node3D = build({"radius": r_out, "clear": r_eye + 0.9, "storm": true, "spread_r": r_out * 0.95,
		"arms": float(v[0]), "twist": float(v[1]), "count": int(v[2]), "bw0": float(v[3]), "bw1": float(v[4]),
		"thick": float(v[5]), "wall_r": r_wall, "wall_h": float(v[6]), "wall_n": int(v[7]),
		"darkness": float(v[8]), "smoke": float(v[9]), "swirl": float(v[10]), "base": float(v[11]),
		"smin": float(v[12]), "smax": float(v[13]), "fade_r": r_out * 1.05, "fade_k": float(v[14]),
		"swirl_flat": 0.85, "lit": Color(0.80, 0.82, 0.90), "dark": Color(0.06, 0.06, 0.09),
		"shadow": shadow, "seed": 9.0 + m, "self_place": false, "read_cap": 0.55, "lift_r": r_out,
		"render": 21, "density": 1.0})
	n._kind = "hurricane"
	return n


# The Hurricane's WINDS looks (OURS, Ascension; Settings.hurricane_clouds = winds |
# winds2; 2026-11-17, feedback: "I prefer the original winds, move back towards that
# style with some improved clouds"). The ORIGINAL's wind (HurricaneFx's spiral
# deck, its streaked bands and the eyewall cone) draws at FULL strength; this is
# only the cloud mass over it: sparse cauliflower CUMULUS clumps (flat dark base,
# domed lit top, drawn like the Thunderstorm tower, render 21) standing above the
# deck on the spiral, leaving its streaks showing between them, plus a tower of
# cloud round the eyewall. `_winds_layout`.
const WINDS_NAMES := ["Winds: cumulus over the original", "Winds 2: heavier cloud"]


static func hurricane_winds(r_eye: float, r_wall: float, r_out: float, variant := 1, shadow := 0.5) -> Node3D:
	var m := clampi(variant, 1, 2)
	# per look: [clumps, puffs per clump, clump radius at the eye .. rim (wu), wall puffs,
	#   wall height, darkness, smoke, base height]
	var P: Array = [
		[24, 8, 1.15, 0.8, 22, 2.6, 0.45, 0.8, 5.0],
		[30, 9, 1.2, 0.85, 30, 3.2, 0.5, 0.9, 5.0]]
	var v: Array = P[m - 1]
	var n: Node3D = build({"radius": r_out, "clear": r_eye + 0.9, "winds": true, "spread_r": r_out * 0.92,
		"clumps": int(v[0]), "per": int(v[1]), "rc0": float(v[2]), "rc1": float(v[3]),
		"arms": 3.0, "twist": 2.1, "wall_r": r_wall, "wall_n": int(v[4]), "wall_h": float(v[5]),
		"darkness": float(v[6]), "smoke": float(v[7]), "base": float(v[8]), "swirl": -0.3,
		"fade_r": r_out * 1.05, "fade_k": 1.0, "swirl_flat": 0.85,
		"lit": Color(0.82, 0.85, 0.93), "dark": Color(0.30, 0.32, 0.40),
		"shadow": shadow, "seed": 21.0 + m, "self_place": false, "read_cap": 0.55, "lift_r": r_out,
		"render": int(OS.get_environment("HW_RENDER")) if OS.get_environment("HW_RENDER") != "" else 0, "density": 1.0})
	n._kind = "hurricane"
	return n


# The Hurricane's VOLUME look draws its own cloud (render/HurricaneFx.gd); this is
# only that cloud's shadow on the land: no puffs, no noise layers.
static func hurricane_shadow(r_eye: float, r_out: float, shadow: float) -> Node3D:
	var n: Node3D = build({"radius": r_out * 0.9, "clear": r_eye, "count": 0, "swirl": -0.5,
		"shadow": shadow, "seed": 9.0, "self_place": false})
	n._kind = "hurricane"
	return n


# The cloud a bolt falls out of (Lightning, effect 32's cloud): small, born in a
# flash, gone in a couple of seconds.
static func bolt(seed_v: float, big := 1.0) -> Node3D:
	if dev_no_bolt:
		return build({"radius": 0.1, "count": 0, "life": 0.05, "self_place": true})
	if bolt_volume and not CloudVolume.textures().is_empty():
		var n: Node3D = build({"radius": 3.1 * big, "count": 0, "base": 0.0, "thick": 1.4 * big,
			"life": 2.0, "grow": 0.2, "fade": 1.15, "shadow": 0.4, "seed": seed_v,
			"self_place": true})
		n._make_head(big * 1.2)
		return n
	# Feedback, 2026-11-09: v2's 2.8 wu / 2.8 s read as a lingering lump; smaller,
	# finer puffs and a short life keep it a brief flash-cloud over the bolt.
	return build({"radius": 1.9 * big, "count": 40, "base": 0.0, "thick": 0.55 * big,
		"smin": 0.38 * big, "smax": 0.85 * big, "darkness": 0.72, "swirl": 0.25,
		"lit": Color(0.62, 0.64, 0.72), "dark": Color(0.10, 0.10, 0.14),
		"life": 1.5, "grow": 0.15, "fade": 0.6, "lightning": true,
		"shadow": 0.4, "seed": seed_v, "dome": 1.0, "self_place": true, "read_cap": 0.5})


# The Tornado's parent cloud: a thin, wide, dark storm deck over the funnel, as
# stacked discs (small and darkest at the bottom, where the funnel hangs from
# it; wide, lit-edged and translucent on top).
static func tornado(seed_v: float) -> Node3D:
	return build({"radius": 3.9, "count": 0, "base": 0.0, "thick": 0.5, "b_crisp": 0.4, "b_lit_hi": 0.62,
		"darkness": 0.7, "swirl": 0.0, "lit": Color(0.62, 0.57, 0.52),
		"dark": Color(0.07, 0.065, 0.07),
		"level": 0.0, "shadow": 0.45, "seed": seed_v, "self_place": true, "read_cap": 0.62,
		"bands": [[-0.2, 0.26, 0.5, 0.9, 0.11], [0.0, 0.5, 0.6, 0.6, 0.47],
			[0.2, 0.8, 0.45, 0.5, 0.73], [0.36, 1.0, 0.35, 0.45, 0.29]],
		"b_eye": 0.0, "b_wall": 0.0, "b_twist": 0.7, "b_arms": 0.0, "b_spin": 0.6,
		"b_core_dark": 0.9, "b_edge_lit": 0.9, "b_fill": 1.0})


static func _noise_tex() -> ImageTexture:
	if _noise != null:
		return _noise
	var a := FastNoiseLite.new()
	a.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	a.fractal_type = FastNoiseLite.FRACTAL_FBM
	a.fractal_octaves = 4
	a.frequency = 0.012
	a.seed = 11
	var b := FastNoiseLite.new()
	b.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	b.fractal_type = FastNoiseLite.FRACTAL_FBM
	b.fractal_octaves = 3
	b.frequency = 0.03
	b.seed = 47
	var ia := a.get_seamless_image(NOISE_N, NOISE_N)
	var ib := b.get_seamless_image(NOISE_N, NOISE_N)
	ia.convert(Image.FORMAT_L8)
	ib.convert(Image.FORMAT_L8)
	var da := ia.get_data()
	var db := ib.get_data()
	var rg := PackedByteArray()
	rg.resize(NOISE_N * NOISE_N * 2)
	# Stretch each channel to the full range: raw fbm sits in a narrow band.
	var lo_a := 255
	var hi_a := 0
	var lo_b := 255
	var hi_b := 0
	for i in range(da.size()):
		lo_a = mini(lo_a, da[i])
		hi_a = maxi(hi_a, da[i])
		lo_b = mini(lo_b, db[i])
		hi_b = maxi(hi_b, db[i])
	var sa := 255.0 / maxf(float(hi_a - lo_a), 1.0)
	var sb := 255.0 / maxf(float(hi_b - lo_b), 1.0)
	for i in range(da.size()):
		rg[i * 2] = clampi(int(float(da[i] - lo_a) * sa), 0, 255)
		rg[i * 2 + 1] = clampi(int(float(db[i] - lo_b) * sb), 0, 255)
	var img := Image.create_from_data(NOISE_N, NOISE_N, false, Image.FORMAT_RG8, rg)
	img.generate_mipmaps()
	_noise = ImageTexture.create_from_image(img)
	return _noise


static func _quad_mesh() -> QuadMesh:
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2(2, 2)
	return _quad


static func _unit_grid() -> ArrayMesh:
	if _shadow_mesh != null:
		return _shadow_mesh
	var v := PackedVector3Array()
	var idx := PackedInt32Array()
	for j in range(SHADOW_GRID + 1):
		for i in range(SHADOW_GRID + 1):
			v.append(Vector3(2.0 * float(i) / SHADOW_GRID - 1.0, 0.0,
				2.0 * float(j) / SHADOW_GRID - 1.0))
	for j in range(SHADOW_GRID):
		for i in range(SHADOW_GRID):
			var a := j * (SHADOW_GRID + 1) + i
			idx.append_array([a, a + 1, a + SHADOW_GRID + 1, a + 1, a + SHADOW_GRID + 2,
				a + SHADOW_GRID + 1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_INDEX] = idx
	_shadow_mesh = ArrayMesh.new()
	_shadow_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return _shadow_mesh


# The puffs: [position, radius, seed, layer, gate] sorted bottom first (a
# MultiMesh draws in instance order, and from above the upper puffs are nearer).
# Deterministic from the `seed` option; no global RNG.
static func layout(o: Dictionary) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = int(float(o.get("seed", 1.0)) * 1000.0) + 17
	var R: float = o.get("radius", 5.0)
	var clr: float = o.get("clear", 0.0)
	var n: int = int(o.get("count", 60))
	var base: float = o.get("base", 4.0)
	var thk: float = o.get("thick", 1.2)
	var smin: float = o.get("smin", 1.0)
	var smax: float = o.get("smax", 2.0)
	var arms: float = o.get("arms", 0.0)
	var twist: float = o.get("twist", 0.0)
	var dome: float = o.get("dome", 1.0)
	var out: Array = []
	if o.get("spread", false):
		_spread_layout(o, rng, out)
		n = 0
	if o.get("tower", false):
		_tower_layout(o, rng, out)
		n = 0
	if o.get("storm", false):
		_storm_layout(o, rng, out)
		return _sorted(out)
	if o.get("winds", false):
		_winds_layout(o, rng, out)
		return _sorted(out)
	for i in range(n):
		var r := clr + (R - clr) * pow(rng.randf(), 0.7)
		var th := rng.randf() * TAU
		if arms > 0.0:
			th = floorf(rng.randf() * arms) / arms * TAU + twist * log(maxf(r, 0.5)) \
				+ (rng.randf() - 0.5) * float(o.get("arm_jitter", 0.95))
		var edge := r / maxf(R, 0.01)
		var layer := rng.randf()
		var y := base + layer * thk * (1.0 - 0.55 * edge * dome)
		var sz := lerpf(smax, smin, clampf(edge * 0.8, 0.0, 1.0)) * (0.75 + 0.5 * rng.randf())
		if o.get("near_small", 0.0) > 0.0:
			# Puffs beside an eye stay small so none hangs over it.
			sz *= clampf((r - clr) / 2.5 + 0.45, 0.45, 1.0)
		var gate := clampf(edge * 0.65 + rng.randf() * 0.35, 0.0, 1.0)
		out.append([Vector3(cos(th) * r, y, sin(th) * r), sz, rng.randf(), layer, gate])
	# The eyewall: columns of puffs on a ring from the ground-ish up to the deck.
	var wall_n: int = int(o.get("wall_n", 0))
	var wall_r: float = o.get("wall_r", 0.0)
	var wall_h: float = o.get("wall_h", 0.0)
	for i in range(wall_n):
		var th2 := rng.randf() * TAU
		var rw := wall_r * (0.9 + 0.2 * rng.randf())
		var hy := 0.3 + rng.randf() * (wall_h - 0.3)
		var gate2 := 0.1 + 0.4 * (hy / maxf(wall_h, 0.1)) + 0.2 * rng.randf()
		out.append([Vector3(cos(th2) * rw, hy, sin(th2) * rw),
			lerpf(0.9, 1.6, rng.randf()) * (0.8 + 0.5 * hy / maxf(wall_h, 0.1)),
			rng.randf(), 0.15 + 0.5 * hy / maxf(wall_h, 0.1), gate2])
	return _sorted(out)


static func _sorted(out: Array) -> Array:
	out.sort_custom(func(a, b): return a[0].y < b[0].y)
	return out


# The Thunderstorm idea layouts (see THUNDER_NAMES). Every puff is
# [pos, size, seed, layer, gate]; `layer` (0 bottom .. 1 top) drives the shader's
# dark-undersides term, so each shape's base is its darkest part.
static func _blob(out: Array, rng: RandomNumberGenerator, c: Vector3, rx: float, ry: float,
		rz: float, n: int, smin: float, smax: float, l0: float, l1: float) -> void:
	for i in range(n):
		var u := Vector3(rng.randf() - 0.5, rng.randf() - 0.5, rng.randf() - 0.5) * 2.0
		if u.length() > 1.0:
			u = u.normalized() * rng.randf()
		var edge := u.length()
		var sz := lerpf(smax, smin, edge * 0.8) * (0.75 + 0.5 * rng.randf())
		out.append([c + Vector3(u.x * rx, u.y * ry, u.z * rz), sz, rng.randf(),
			lerpf(l0, l1, u.y * 0.5 + 0.5), clampf(0.2 + edge * 0.5 + rng.randf() * 0.3, 0.0, 1.0)])


static func _tower_layout(o: Dictionary, rng: RandomNumberGenerator, out: Array) -> void:
	var rc: float = o.get("tower_r", 1.2)
	var ra: float = o.get("anvil_r", 2.0)
	var h: float = o.get("tower_h", 6.0)
	var base: float = o.get("base", 4.6)
	var smin: float = o.get("smin", 0.4)
	var smax: float = o.get("smax", 1.0)
	var n: int = int(o.get("count", 100))
	var mode: String = o.get("mode", "column")
	match mode:
		"column", "swirl", "stem":
			for i in range(n):
				var t := pow(rng.randf(), 0.85)
				var prof := rc * (0.85 + 0.35 * sin(t * PI * 0.9))
				if mode == "stem":
					prof = rc
				var flare := smoothstep(0.72, 0.97, t) if mode != "stem" else smoothstep(0.78, 0.9, t)
				prof = lerpf(prof, ra, flare)
				var skin := sqrt(rng.randf())
				var r := prof * skin
				var th := rng.randf() * TAU
				if mode == "swirl":
					th = floorf(rng.randf() * 3.0) / 3.0 * TAU + 2.4 * log(maxf(r, 0.4)) \
						+ (rng.randf() - 0.5) * 0.5 + t * 2.0
				var y := base + t * h
				if flare > 0.0:
					y = base + h * lerpf(t, 0.88 + 0.1 * rng.randf(), flare * 0.7)
				var sz := lerpf(smax, smin, clampf(skin * 0.7 + t * 0.35, 0.0, 1.0)) * (0.75 + 0.5 * rng.randf())
				if mode == "stem" and t < 0.8:
					sz *= 0.8
				out.append([Vector3(cos(th) * r, y, sin(th) * r), sz, rng.randf(), t,
					clampf(0.2 + skin * 0.5 + rng.randf() * 0.3, 0.0, 1.0)])
		"anvil":
			# A cumulonimbus: a flat dark base slab, a billowing body that narrows to a
			# neck, and a flat spreading anvil on top. `cells` > 1 makes side cells of
			# differing heights over one shared base slab. OURS (Ascension).
			var cells: int = int(o.get("cells", 1))
			var cdef := [[Vector3.ZERO, 1.0, 1.0]]
			if cells > 1:
				cdef = [[Vector3(-rc * 1.5, 0, rc * 0.4), 0.72, 0.8], [Vector3(rc * 0.2, 0, -rc * 1.3), 1.0, 1.0],
					[Vector3(rc * 1.6, 0, rc * 0.8), 0.58, 0.75]]
			var slab_n := int(n * 0.22)
			var slab_r := rc * (2.4 if cells > 1 else 1.0)
			for i in range(slab_n):
				var r := slab_r * sqrt(rng.randf())
				var th := rng.randf() * TAU
				var edge := r / slab_r
				out.append([Vector3(cos(th) * r, base + rng.randf() * 0.35, sin(th) * r),
					lerpf(smax * 1.15, smin, edge * 0.7) * (0.8 + 0.4 * rng.randf()), rng.randf(),
					rng.randf() * 0.12, clampf(0.2 + edge * 0.5 + rng.randf() * 0.3, 0.0, 1.0)])
			for cdf in cdef:
				var cc: Vector3 = cdf[0]
				var hh: float = h * float(cdf[1])
				var rb: float = rc * float(cdf[2])
				var ran: float = ra * (float(cdf[2]) if cells > 1 else 1.0)
				var per := int(n * 0.78 / float(cells))
				for i in range(per):
					var t := rng.randf()
					var part := rng.randf()
					var r := 0.0
					var y := 0.0
					var lay := 0.0
					if part < 0.40:
						# the body: wide at the base, narrowing to the neck
						t = pow(t, 0.9)
						var prof := rb * lerpf(1.0, float(o.get("neck", 0.5)), smoothstep(0.0, 0.85, t)) * (1.0 + 0.12 * sin(t * 9.0))
						r = prof * sqrt(rng.randf())
						y = base + 0.2 + t * hh * 0.82
						lay = t * 0.8
					else:
						# the anvil: a flat disc spreading out at the top, thin at the rim
						var u := sqrt(rng.randf())
						if cells > 1 and float(cdf[1]) < 1.0:
							# the side cells stay rounded domes; only the tallest spreads
							r = rb * 0.9 * u
							y = base + hh * (0.78 + 0.2 * (1.0 - u * u) * rng.randf() + 0.05)
						else:
							r = ran * u
							y = base + hh * (0.84 + 0.1 * rng.randf()) - 0.25 * u
						lay = 0.75 + 0.25 * rng.randf()
					var thh := rng.randf() * TAU
					var f := r / maxf(ran, rb)
					var sz := lerpf(smax, smin, clampf(f * 0.8, 0.0, 1.0)) * (0.75 + 0.5 * rng.randf())
					out.append([cc + Vector3(cos(thh) * r, y, sin(thh) * r), sz, rng.randf(), lay,
						clampf(0.2 + f * 0.5 + rng.randf() * 0.3, 0.0, 1.0)])
		"cluster":
			_blob(out, rng, Vector3(0, base + h * 0.5, 0), rc, h * 0.5, rc, n, smin, smax, 0.0, 1.0)
		"dome":
			for i in range(n):
				var u := Vector3(rng.randf() - 0.5, rng.randf(), rng.randf() - 0.5) * 2.0
				u.y = absf(u.y) * 0.5
				if u.length() > 1.0:
					u = u.normalized() * sqrt(rng.randf())
				out.append([Vector3(u.x * rc, base + u.y * 2.0 * h * 0.5 + 0.2, u.z * rc),
					lerpf(smax, smin, u.length() * 0.7) * (0.75 + 0.5 * rng.randf()),
					rng.randf(), clampf(u.y * 2.0, 0.0, 1.0), clampf(0.2 + u.length() * 0.5 + rng.randf() * 0.3, 0.0, 1.0)])
		"tiers":
			var tiers := 4
			for k in range(tiers):
				var f := float(k) / float(tiers - 1)
				var rad := rc * lerpf(1.25, 0.45, f)
				var y := base + f * h
				_blob(out, rng, Vector3(0, y, 0), rad, 0.28, rad, n / tiers, smin, smax,
					f * 0.8, f * 0.8 + 0.2)
		"wall":
			for i in range(n):
				var x := (rng.randf() - 0.5) * 2.0 * rc
				var z := (rng.randf() - 0.5) * 2.0 * rc * 0.28
				var edge := absf(x) / rc
				var y := base + rng.randf() * h * (1.0 - 0.5 * edge)
				out.append([Vector3(x, y, z), lerpf(smax, smin, edge * 0.6) * (0.75 + 0.5 * rng.randf()),
					rng.randf(), clampf((y - base) / h, 0.0, 1.0), clampf(0.2 + edge * 0.4 + rng.randf() * 0.4, 0.0, 1.0)])
		"mammatus":
			# A thin deck of puffs with pouches hanging beneath it.
			for i in range(n):
				var r := rc * sqrt(rng.randf())
				var th := rng.randf() * TAU
				var pouch := rng.randf() < 0.55
				var y := base + (rng.randf() * 0.5 if not pouch else -rng.randf() * 0.7)
				out.append([Vector3(cos(th) * r, y, sin(th) * r),
					(smin * (0.8 + 0.5 * rng.randf())) if pouch else lerpf(smax, smin, r / rc * 0.7) * (0.8 + 0.4 * rng.randf()),
					rng.randf(), 0.05 if pouch else 0.6 + 0.4 * rng.randf(), clampf(0.2 + r / rc * 0.5 + rng.randf() * 0.3, 0.0, 1.0)])
		"shaft":
			_blob(out, rng, Vector3(0, base + h * 0.5, 0), rc, h * 0.5, rc, n, smin, smax, 0.0, 0.7)
		"multi":
			var cells := [Vector3(-rc * 1.7, 0, rc * 0.4), Vector3(rc * 0.2, 0, -rc * 1.2), Vector3(rc * 1.7, 0, rc * 0.7)]
			var hs := [0.7, 1.0, 0.55]
			for k in range(3):
				var ch: float = h * hs[k]
				_blob(out, rng, cells[k] + Vector3(0, base + ch * 0.5, 0), rc * 0.8, ch * 0.5, rc * 0.8,
					n / 3, smin, smax, 0.0, 1.0)
		"plume":
			for i in range(n):
				var t := rng.randf()
				var lean := Vector3(t * t * rc * 4.0, 0, t * rc * 1.5)
				var prof := rc * (1.0 - 0.5 * t) * sqrt(rng.randf())
				var th := rng.randf() * TAU
				out.append([lean + Vector3(cos(th) * prof, base + t * h, sin(th) * prof),
					lerpf(smax, smin, t) * (0.6 + 0.8 * rng.randf()), rng.randf(), t,
					clampf(0.15 + t * 0.4 + rng.randf() * 0.45, 0.0, 1.0)])
		"cauli":
			var subs := 7
			for k in range(subs):
				var f := float(k) / float(subs - 1)
				var ang := float(k) * 2.4
				var c := Vector3(cos(ang) * rc * 0.55 * (1.0 - f * 0.6), base + f * h, sin(ang) * rc * 0.55 * (1.0 - f * 0.6))
				_blob(out, rng, c, rc * 0.55, h * 0.12, rc * 0.55, n / subs, smin, smax, f * 0.9, f * 0.9 + 0.1)
		"collar":
			# A hollow ring of puffs under a lowered ceiling.
			for i in range(n):
				var th := rng.randf() * TAU
				var r := rc * (0.75 + 0.35 * rng.randf())
				var y := base + rng.randf() * h
				out.append([Vector3(cos(th) * r, y, sin(th) * r), lerpf(smax, smin, rng.randf() * 0.5) * (0.8 + 0.4 * rng.randf()),
					rng.randf(), clampf((y - base) / h, 0.0, 1.0) * 0.6, clampf(0.2 + rng.randf() * 0.7, 0.0, 1.0)])
			_blob(out, rng, Vector3(0, base + h + 0.2, 0), rc * 1.5, 0.3, rc * 1.5, n / 3, smin, smax * 1.1, 0.7, 1.0)


# The Hurricane's STORM layout (see hurricane_storm): puffs strung along `arms`
# logarithmic spiral arms with a bell-shaped scatter across each band (so the
# middle of the band is solid and the edge ragged), the band tapering lower and
# lighter toward the rim, a few fill puffs between the arms, and an eyewall of
# towers that flare outward at the top. Every puff is [pos, size, seed, layer,
# gate]; `layer` 0 (underside) .. 1 (top) feeds the shader's lit-normals AO.
static func _storm_layout(o: Dictionary, rng: RandomNumberGenerator, out: Array) -> void:
	var R: float = o.get("spread_r", o.get("radius", 5.0))
	var clr: float = o.get("clear", 0.0)
	var n: int = int(o.get("count", 300))
	var base: float = o.get("base", 4.2)
	var thk: float = o.get("thick", 1.2)
	var smin: float = o.get("smin", 0.4)
	var smax: float = o.get("smax", 1.0)
	var arms: float = maxf(o.get("arms", 3.0), 1.0)
	var twist: float = o.get("twist", 3.2)
	var bw0: float = o.get("bw0", 0.1)
	var bw1: float = o.get("bw1", 0.3)
	var wall_r: float = o.get("wall_r", 3.0)
	for i in range(n):
		var r := clr + (R - clr) * pow(rng.randf(), 0.7)
		var edge := (r - clr) / maxf(R - clr, 0.01)
		var arm_pt := rng.randf() < 0.9
		var th := rng.randf() * TAU
		if arm_pt:
			var g := (rng.randf() + rng.randf() + rng.randf() - 1.5) * 0.8     # bell, +-1.2
			th = floorf(rng.randf() * arms) / arms * TAU + twist * log(maxf(r, 0.5)) \
				+ g * lerpf(bw0, bw1, edge) * 2.0 / maxf(r, 1.5)
		var lay := pow(rng.randf(), 1.25)
		# The band thins and drops toward the rim; near the wall it banks up.
		var bank := exp(-pow((r - wall_r - 0.8) / 1.6, 2.0))
		var y := base + lay * thk * (1.0 - 0.6 * edge) + bank * thk * 0.9 * rng.randf()
		var sz := lerpf(smax, smin, clampf(edge * 0.85, 0.0, 1.0)) * (0.75 + 0.5 * rng.randf())
		sz *= clampf((r - clr) / 2.0 + 0.55, 0.55, 1.0)
		if not arm_pt:
			sz *= 0.8
			y += 0.15 * thk
		out.append([Vector3(cos(th) * r, y, sin(th) * r), sz, rng.randf(), lay,
			clampf(edge * 0.6 + rng.randf() * 0.4, 0.0, 1.0)])
	# The eyewall: towers on a ring just outside the eye, flaring at the top.
	var wh: float = o.get("wall_h", 5.0)
	var wn: int = int(o.get("wall_n", 50))
	var low := 1.9
	for i in range(wn):
		var t := pow(rng.randf(), 0.8)
		var th2 := rng.randf() * TAU
		var rw := lerpf(clr + 0.15, wall_r + 0.35, rng.randf()) + t * t * 0.9
		var hy := low + t * (base + wh - low)
		var szw := lerpf(1.0, 1.55, rng.randf()) * (0.75 + 0.5 * t)
		out.append([Vector3(cos(th2) * rw, hy, sin(th2) * rw), szw, rng.randf(), 0.1 + 0.9 * t,
			clampf(0.1 + 0.35 * t + 0.25 * rng.randf(), 0.0, 1.0)])


# The WINDS layout (see hurricane_winds): cumulus clumps on loose spiral arms. A
# clump is a flat base slab of the biggest puffs, with smaller puffs heaped in a
# dome above it, so it reads as one cauliflower cloud with a dark underside and a
# lit crown (`layer` 0 at the base .. 1 at the crown). Sparse, so the wind below
# shows between clumps; the eyewall is a ring of taller towers.
static func _winds_layout(o: Dictionary, rng: RandomNumberGenerator, out: Array) -> void:
	var R: float = o.get("spread_r", o.get("radius", 5.0))
	var clr: float = o.get("clear", 0.0)
	var nc: int = int(o.get("clumps", 20))
	var per: int = int(o.get("per", 9))
	var base: float = o.get("base", 5.0)
	var rc0: float = o.get("rc0", 0.8)
	var rc1: float = o.get("rc1", 0.45)
	var arms: float = maxf(o.get("arms", 3.0), 1.0)
	var twist: float = o.get("twist", 2.1)
	for c in range(nc):
		# Even in radius by area, thinned toward the rim.
		var r := clr + 0.5 + (R - clr - 0.5) * pow((float(c) + rng.randf()) / float(nc), 0.75)
		var edge := (r - clr) / maxf(R - clr, 0.01)
		var th := floorf(rng.randf() * arms) / arms * TAU + twist * log(maxf(r, 0.5)) \
			+ (rng.randf() - 0.5) * (0.3 + 0.8 * edge)
		var rc := lerpf(rc0, rc1, clampf(edge, 0.0, 1.0)) * (0.8 + 0.5 * rng.randf())
		var ht := rc * (1.1 + 0.5 * rng.randf())          # the dome's height
		var y0 := base + 0.25 * rng.randf() - 0.15 * edge
		var cx := cos(th) * r
		var cz := sin(th) * r
		for i in range(per):
			var a := rng.randf() * TAU
			var d := sqrt(rng.randf()) * 0.85                # 0 centre .. 0.85 edge of the slab
			var dome := sqrt(maxf(1.0 - d * d, 0.0))
			var up := pow(rng.randf(), 0.8) * dome
			if i < per / 3:
				up = 0.0                                     # the flat base slab
				d = lerpf(d, 1.0, 0.35)
			var sz := rc * lerpf(0.75, 0.5, up) * (1.0 - 0.25 * d) * (0.8 + 0.4 * rng.randf())
			var y := y0 + ht * up + sz * 0.3
			var lay := clampf(up * 0.8 + 0.1 * rng.randf(), 0.0, 1.0)
			out.append([Vector3(cx + cos(a) * d * rc, y, cz + sin(a) * d * rc), sz, rng.randf(), lay,
				clampf(edge * 0.6 + rng.randf() * 0.4, 0.0, 1.0)])
	# The eyewall: towers on a ring beside the eye, flaring at the top.
	var wh: float = o.get("wall_h", 4.0)
	var wn: int = int(o.get("wall_n", 40))
	var wall_r: float = o.get("wall_r", 3.0)
	var low := 1.9
	for i in range(wn):
		var t := pow(rng.randf(), 0.8)
		var th2 := rng.randf() * TAU
		var rw := lerpf(clr + 0.2, wall_r + 0.3, rng.randf()) + t * t * 0.8
		var hy := low + t * (base + wh - low)
		var szw := lerpf(0.55, 0.95, rng.randf()) * (0.75 + 0.5 * t)
		out.append([Vector3(cos(th2) * rw, hy, sin(th2) * rw), szw, rng.randf(), 0.1 + 0.9 * t,
			clampf(0.1 + 0.35 * t + 0.25 * rng.randf(), 0.0, 1.0)])


# The Hurricane's PUFFS layout: the first pass's cumulus, but spread like the
# original's swirl over the whole disc. Three populations: puffs strung along
# `arms` loose spiral arms (jitter widening with radius), a scatter over the
# whole disc, and small wispy fragments between. Density thins toward the rim
# (a rejection on radius), the eye stays clear, big puffs sit nearer the middle,
# and every puff has its own height.
static func _spread_layout(o: Dictionary, rng: RandomNumberGenerator, out: Array) -> void:
	var R: float = o.get("spread_r", o.get("radius", 5.0))
	var clr: float = o.get("clear", 0.0)
	var n: int = int(o.get("count", 60))
	var base: float = o.get("base", 4.0)
	var thk: float = o.get("thick", 1.2)
	var smin: float = o.get("smin", 1.0)
	var smax: float = o.get("smax", 2.0)
	var arms: float = maxf(o.get("arms", 5.0), 1.0)
	var twist: float = o.get("twist", 2.1)
	var made := 0
	var guard := 0
	while made < n and guard < n * 40:
		guard += 1
		var kind := rng.randf()      # < 0.75 arm, < 0.92 scatter, else wisp
		var r := clr + (R - clr) * pow(rng.randf(), 0.52)
		var edge := (r - clr) / maxf(R - clr, 0.01)
		# Thin toward the rim, and a ragged outer boundary.
		if rng.randf() > 1.0 - 0.9 * pow(edge, 1.8):
			continue
		var th := rng.randf() * TAU
		if kind < 0.75:
			th = floorf(rng.randf() * arms) / arms * TAU + twist * log(maxf(r, 0.5)) \
				+ (rng.randf() - 0.5) * (0.16 + 0.6 * edge)
		var sz := lerpf(smax, smin, clampf(edge, 0.0, 1.0) * 0.85) * (0.6 + 0.8 * rng.randf())
		if kind >= 0.92:
			sz = smin * (0.55 + 0.9 * rng.randf())
		sz *= clampf((r - clr) / 2.2 + 0.5, 0.5, 1.0)
		var layer := rng.randf()
		var y := base + layer * thk * (1.0 - 0.5 * edge)
		if kind >= 0.92:
			y += 0.25 * thk * rng.randf()
		var gate := clampf(edge * 0.65 + rng.randf() * 0.35, 0.0, 1.0)
		out.append([Vector3(cos(th) * r, y, sin(th) * r), sz, rng.randf(), layer, gate])
		made += 1


func _setup(o: Dictionary) -> void:
	_switch = bool(o.get("switch", false))
	self_place = bool(o.get("self_place", true))
	radius = float(o.get("radius", 5.0))
	clear = float(o.get("clear", 0.0))
	swirl = float(o.get("swirl", 0.0))
	base_h = float(o.get("base", 4.0))
	thick = float(o.get("thick", 1.2))
	life = float(o.get("life", -1.0))
	grow_s = maxf(float(o.get("grow", 1.0)), 0.01)
	fade_s = maxf(float(o.get("fade", 1.0)), 0.01)
	level = float(o.get("level", 1.0))
	shadow_k = float(o.get("shadow", 0.0))
	_seed = float(o.get("seed", 1.0))
	_lift_r = float(o.get("lift_r", 0.0))
	var puffs := layout(o)
	_render = int(o.get("render", 0))
	if _render >= 2 and puffs.size() > 0:
		_xmats = STYLES.build(self, puffs, o, _render, _noise_tex(), _quad_mesh())
	if puffs.size() > 0 and _render < 2:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.mesh = _quad_mesh()
		mm.instance_count = puffs.size()
		for i in range(puffs.size()):
			var p: Array = puffs[i]
			mm.set_instance_transform(i, Transform3D(Basis(), p[0]))
			mm.set_instance_custom_data(i, Color(p[1], p[2], p[3], p[4]))
		_mat = ShaderMaterial.new()
		_mat.shader = PUFF
		_mat.set_shader_parameter("noise_tex", _noise_tex())
		_mat.set_shader_parameter("density", float(o.get("density", 1.0)))
		_mat.set_shader_parameter("darkness", float(o.get("darkness", 0.5)))
		_mat.set_shader_parameter("col_lit", o.get("lit", Color(0.82, 0.84, 0.88)))
		_mat.set_shader_parameter("col_dark", o.get("dark", Color(0.12, 0.12, 0.15)))
		_mat.set_shader_parameter("swirl", swirl)
		_mat.set_shader_parameter("size_mul", float(o.get("size", 1.0)))
		_mat.set_shader_parameter("flash_r", maxf(radius * 0.55, 1.5))
		_mat.set_shader_parameter("read_cap", float(o.get("read_cap", 0.5)))
		_mat.render_priority = 2
		_mmi = MultiMeshInstance3D.new()
		_mmi.multimesh = mm
		_mmi.material_override = _mat
		_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# The mass is dropped by the curvature in the vertex shader, which the culler
		# cannot see: give it room (CLAUDE.md, "Vertex-shader displacement").
		_mmi.custom_aabb = AABB(Vector3(-radius - 3.0, -1.0, -radius - 3.0),
			Vector3(2.0 * radius + 6.0, base_h + thick + 6.0, 2.0 * radius + 6.0))
		_mmi.extra_cull_margin = 40.0
		add_child(_mmi)
	var bands: Array = o.get("bands", [])
	if bands.size() > 0:
		var bm := MultiMesh.new()
		bm.transform_format = MultiMesh.TRANSFORM_3D
		bm.use_custom_data = true
		bm.mesh = _unit_grid()
		bm.instance_count = bands.size()
		for i in range(bands.size()):
			var L: Array = bands[i]
			bm.set_instance_transform(i, Transform3D(Basis().scaled(Vector3(L[1], 1.0, L[1])),
				Vector3(0.0, L[0], 0.0)))
			bm.set_instance_custom_data(i, Color(float(i) / maxf(bands.size() - 1.0, 1.0),
				L[2], L[4], L[3]))
		_bmat = ShaderMaterial.new()
		_bmat.shader = BANDS
		_bmat.set_shader_parameter("noise_tex", _noise_tex())
		_bmat.set_shader_parameter("extent", radius * 1.0)
		_bmat.set_shader_parameter("r_eye", float(o.get("b_eye", 0.0)))
		_bmat.set_shader_parameter("r_wall", float(o.get("b_wall", 0.0)))
		_bmat.set_shader_parameter("twist", float(o.get("b_twist", 2.1)))
		_bmat.set_shader_parameter("arms", float(o.get("b_arms", 3.0)))
		_bmat.set_shader_parameter("spin", float(o.get("b_spin", 1.0)))
		_bmat.set_shader_parameter("darkness", float(o.get("darkness", 0.5)))
		_bmat.set_shader_parameter("crisp", float(o.get("b_crisp", 1.0)))
		_bmat.set_shader_parameter("lit_hi", float(o.get("b_lit_hi", 0.9)))
		_bmat.set_shader_parameter("core_dark", float(o.get("b_core_dark", 0.0)))
		_bmat.set_shader_parameter("edge_lit", float(o.get("b_edge_lit", 0.0)))
		_bmat.set_shader_parameter("centre_fill", float(o.get("b_fill", 0.0)))
		_bmat.set_shader_parameter("col_lit", o.get("lit", Color(0.82, 0.84, 0.88)))
		_bmat.set_shader_parameter("col_dark", o.get("dark", Color(0.12, 0.12, 0.15)))
		_bmat.set_shader_parameter("read_cap", float(o.get("read_cap", 0.5)))
		_bmat.render_priority = 2
		_bmi = MultiMeshInstance3D.new()
		_bmi.multimesh = bm
		_bmi.material_override = _bmat
		_bmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_bmi.custom_aabb = AABB(Vector3(-radius - 3.0, -1.0, -radius - 3.0),
			Vector3(2.0 * radius + 6.0, 14.0, 2.0 * radius + 6.0))
		_bmi.extra_cull_margin = 40.0
		add_child(_bmi)
	var rain_ext := maxf(float(o.get("rain_r", 0.0)), float(o.get("shadow_r", 0.0)))
	var nrain: int = int(o.get("rain", 0))
	if nrain > 0:
		var rng := RandomNumberGenerator.new()
		rng.seed = int(_seed * 1000.0) + 91
		var rm := MultiMesh.new()
		rm.transform_format = MultiMesh.TRANSFORM_3D
		rm.use_custom_data = true
		rm.mesh = _quad_mesh()
		rm.instance_count = nrain
		var top := maxf(base_h - 0.25, 0.5)
		for i in range(nrain):
			# Denser (darker cloud above) toward the middle, thinning to the rim.
			var rr := float(o.get("rain_r", radius * 0.8)) * sqrt(rng.randf())
			var th := rng.randf() * TAU
			var dens := clampf(1.15 - rr / (float(o.get("rain_r", radius * 0.8)) * 1.06) + (rng.randf() - 0.5) * 0.4, 0.15, 1.0)
			rm.set_instance_transform(i, Transform3D(Basis(),
				Vector3(cos(th) * rr, top, sin(th) * rr)))
			rm.set_instance_custom_data(i, Color(lerpf(0.5, 1.0, rng.randf()),
				top * lerpf(0.8, 1.0, rng.randf()), rng.randf(), dens))
		_rmat = ShaderMaterial.new()
		_rmat.shader = RAIN
		_rmat.set_shader_parameter("noise_tex", _noise_tex())
		_rmat.set_shader_parameter("read_cap", float(o.get("read_cap", 0.5)) * 0.8)
		_rmat.render_priority = 3
		_rmi = MultiMeshInstance3D.new()
		_rmi.multimesh = rm
		_rmi.material_override = _rmat
		_rmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_rmi.custom_aabb = AABB(Vector3(-radius - 3.0, -1.0, -radius - 3.0),
			Vector3(2.0 * radius + 6.0, top + 4.0, 2.0 * radius + 6.0))
		_rmi.extra_cull_margin = 40.0
		add_child(_rmi)
	_flash_pos = Vector3(0.0, base_h, 0.0)
	if shadow_k > 0.0:
		_shadow_extent = maxf(radius, float(o.get("shadow_r", radius))) * 1.3 + 1.0
		_smat = ShaderMaterial.new()
		_smat.shader = SHADOW
		_smat.set_shader_parameter("noise_tex", _noise_tex())
		_smat.set_shader_parameter("extent", _shadow_extent)
		_smat.set_shader_parameter("radius", maxf(radius, float(o.get("shadow_r", radius))) * 0.95)
		_smat.set_shader_parameter("clear_r", clear)
		_smat.set_shader_parameter("swirl", swirl)
		_smat.set_shader_parameter("seed", _seed)
		_smat.render_priority = 1
		_smi = MeshInstance3D.new()
		_smi.mesh = _unit_grid()
		_smi.material_override = _smat
		_smi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_smi.custom_aabb = AABB(Vector3(-_shadow_extent, -1.0, -_shadow_extent),
			Vector3(2.0 * _shadow_extent, 12.0, 2.0 * _shadow_extent))
		_smi.extra_cull_margin = 40.0
		add_child(_smi)
		_flat_ground()
	if bool(o.get("lightning", false)):
		flash(1.0)


# The bolt's thunderhead: a heap of lumps, broad and flat below, one or two crowns
# above, no two alike (from the seed), and the strokes that light it from inside.
static func head_lumps(seed_v: float, big := 1.0) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = int(seed_v * 1000.0) + 29
	var out: Array = [Vector4(0.0, 0.40, 0.0, 1.45)]
	var turn := rng.randf() * TAU
	for i in range(4):
		var a := turn + (float(i) + rng.randf_range(-0.3, 0.3)) * TAU / 4.0
		var r := rng.randf_range(1.25, 1.75)
		out.append(Vector4(cos(a) * r, rng.randf_range(0.18, 0.36), sin(a) * r, rng.randf_range(0.9, 1.2)))
	for i in range(2):
		var a := turn + PI * float(i) + rng.randf()
		out.append(Vector4(cos(a) * 0.6, rng.randf_range(0.95, 1.3), sin(a) * 0.6, rng.randf_range(0.75, 1.0)))
	for i in range(out.size()):
		out[i] *= big
	return out


func _make_head(big: float) -> void:
	var lumps := head_lumps(_seed, big)
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for l: Vector4 in lumps:
		var c := Vector3(l.x, l.y, l.z)
		lo = lo.min(c - Vector3.ONE * l.w * 1.2)
		hi = hi.max(c + Vector3.ONE * l.w * 1.2)
	lo.y = maxf(lo.y, -0.55 * big)
	_head = ShaderMaterial.new()
	_head.shader = HEAD
	_head.render_priority = 2
	var tex := CloudVolume.textures()
	_head.set_shader_parameter("vol_shape", tex[0])
	_head.set_shader_parameter("vol_detail", tex[1])
	_head.set_shader_parameter("lumps", lumps)
	_head.set_shader_parameter("box_lo", lo)
	_head.set_shader_parameter("box_hi", hi)
	_head.set_shader_parameter("seed", fposmod(_seed * 0.618, 1.0))
	_head.set_shader_parameter("read_cap", 0.75)
	_head.set_shader_parameter("near_fade", Vector2(2.0, 5.0))
	var mi := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	mi.mesh = box
	mi.material_override = _head
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(lo, hi - lo)
	mi.extra_cull_margin = 40.0
	add_child(mi)
	# The stroke itself, its two return strokes, then a last glow or two wandering off.
	var rng := RandomNumberGenerator.new()
	rng.seed = int(_seed * 1000.0) + 71
	_strokes = [[0.0, 3.4, Vector3(0.0, 0.25, 0.0) * big], [0.13, 2.6, Vector3(0.0, 0.35, 0.0) * big]]
	for w in [0.34, 0.62, 0.98]:
		var l: Vector4 = lumps[rng.randi_range(1, lumps.size() - 1)]
		_strokes.append([w + rng.randf() * 0.12, rng.randf_range(1.1, 2.2), Vector3(l.x, l.y + 0.1, l.z)])
	_light_head(0.0)          # lit on the very frame the bolt falls


func _light_head(t: float) -> void:
	var lights := stroke_light(_strokes, t)
	_head.set_shader_parameter("glow_a", lights[0])
	_head.set_shader_parameter("glow_b", lights[1])
	_head.set_shader_parameter("shown", clampf(0.6 + t / grow_s, 0.0, 1.0))
	_head.set_shader_parameter("gone", smoothstep(life - fade_s, life, t))


# The two brightest strokes at `t` seconds: (where, how bright) each.
static func stroke_light(strokes: Array, t: float) -> Array:
	var out: Array = [Vector4(), Vector4()]
	for s in strokes:
		var dt: float = t - float(s[0])
		if dt < 0.0:
			continue
		var p: Vector3 = s[2]
		var v := Vector4(p.x, p.y, p.z, float(s[1]) * exp(-dt * 11.0))
		if v.w > out[0].w:
			out[1] = out[0]
			out[0] = v
		elif v.w > out[1].w:
			out[1] = v
	return out


# --- Main's / the owner's calls ------------------------------------------------

# Self-placed: stand at grid (fx, fy), `h` wu up. fx/fy are the same grid
# coordinates the sim's engine points convert to (SpellShot.units_to_cell_f).
func place(fx: float, fy: float, h := 0.0) -> void:
	cx = fx
	cy = fy
	position.y = h
	_follow()


# A cloud that is a child of a node standing at the centre only needs the
# centre's grid coordinates (the shadow's height texture and flash positions).
func set_centre(fx: float, fy: float) -> void:
	cx = fx
	cy = fy


func set_level(v: float) -> void:
	level = clampf(v, 0.0, 1.0)


# The owner's clock (a storm's age in seconds) so the churn does not depend on
# how long the game has run.
func set_age(s: float) -> void:
	ext_age = s


# Lightning: light the puffs from inside. `fx, fy` (grid) say where the bolt
# strikes so the puffs nearest it flare most; NAN = the cloud's own middle.
func flash(strength := 1.0, fx := NAN, fy := NAN) -> void:
	_flash = clampf(strength, 0.0, 1.0)
	if is_nan(fx) or is_nan(fy):
		_flash_pos = Vector3(0.0, base_h + thick * 0.5, 0.0)
	else:
		_flash_pos = Vector3(GlobeMesh.wrap_deltaf(cx, fx), base_h + thick * 0.5,
			-GlobeMesh.wrap_deltaf(cy, fy))


# Occasional flashes (the combo looks, THUNDER_CLOUD_RENDER 17+): every ~4.3 s a
# main flash with a quick re-strike, dark in between. THUNDER_CLOUD_FLASH_PIN=<0..1>
# holds it at a level, for the comparison sheet.
func _storm_glow(t: float) -> float:
	var pin := OS.get_environment("THUNDER_CLOUD_FLASH_PIN")
	if pin != "":
		return float(pin)
	var ph := fmod(t + _seed * 1.7, 4.3)
	var f := 0.0
	if ph < 0.45:
		f = exp(-ph * 7.0) * (1.0 if fmod(ph * 14.0, 1.0) > 0.25 else 0.55)
	elif ph > 0.62 and ph < 0.9:
		f = 0.7 * exp(-(ph - 0.62) * 12.0)
	return clampf(f + 0.03, 0.0, 1.0)


func dissolve() -> void:
	_dying = true


# The ground under the cloud for its shadow: `alt(x, y)` -> raw altitude at
# integer grid points. Re-callable (a drifting storm refreshes it now and then).
func set_ground(alt: Callable) -> void:
	_alt_cb = alt
	_build_hmap()
	_apply_ground_lift()


# A Thunderstorm cloud's heights (base_h etc.) are ABOVE SEA LEVEL, so over a
# hill the base sank to a hut's height above the ground and the mass read as a
# column standing on the land. OURS (Ascension, 2026-11-16): lift everything
# that draws the cloud and the tops of the rain curtains by the HIGHEST ground
# under the rain, and lengthen the curtains by the same so they still reach the
# land; the shadow keeps its own heightmap and stays on the ground. Calm-storm
# clouds only (deck / tower); the Hurricane and the others are untouched.
var ground_lift := 0.0
var _lift_r := 0.0         # > 0: the ground that lifts the cloud is this many cells round the centre
# How far below the full lift the cloud sits (wu; OURS, by eye 2026-11-16): the
# full lift put the base ~4.6 wu over the highest ground, out of the default
# view on a hill; this keeps it in frame and still ~3.4 wu (three huts) up.
const GROUND_LIFT_DROP := 1.2


func _apply_ground_lift() -> void:
	if _kind == "" or not _alt_cb.is_valid():
		return
	var r := ceili(maxf(_shadow_extent, radius)) if _lift_r <= 0.0 else ceili(_lift_r)
	var hi := 0
	for j in range(-r, r + 1):
		for i in range(-r, r + 1):
			if i * i + j * j > r * r:
				continue
			hi = maxi(hi, int(_alt_cb.call(int(floor(cx)) + i, int(floor(cy)) + j)))
	var lift := maxf(float(maxi(hi, 0)) / 1024.0 * 4.0 - GROUND_LIFT_DROP, 0.0)
	var dl := lift - ground_lift
	if absf(dl) < 0.001:
		return
	ground_lift = lift
	for c in get_children():
		if c == _smi or not (c is Node3D):
			continue
		(c as Node3D).position.y += dl
	if _rmi != null:
		_rmi.position.y -= dl        # the curtains move with the base instead (below)
		var mm := _rmi.multimesh
		for i in range(mm.instance_count):
			var t := mm.get_instance_transform(i)
			t.origin.y += dl
			mm.set_instance_transform(i, t)
			var cd := mm.get_instance_custom_data(i)
			cd.g += dl
			mm.set_instance_custom_data(i, cd)
		var bb := _rmi.custom_aabb
		_rmi.custom_aabb = AABB(bb.position, bb.size + Vector3(0.0, maxf(dl, 0.0), 0.0))


func _flat_ground() -> void:
	# Until a ground is given the shadow lies at sea level (a harness test's Main).
	_hmap_n = 3
	_hmap_img = Image.create(3, 3, false, Image.FORMAT_RF)
	_hmap_tex = ImageTexture.create_from_image(_hmap_img)
	_smat.set_shader_parameter("hmap", _hmap_tex)
	_smat.set_shader_parameter("hmap_n", 3.0)
	_smat.set_shader_parameter("hmap_org", Vector2(-1.0, -1.0))


func _build_hmap() -> void:
	if _smat == null or not _alt_cb.is_valid():
		return
	var n := int(ceil(_shadow_extent * 2.0)) + 4
	if _hmap_img == null or _hmap_n != n:
		_hmap_n = n
		_hmap_img = Image.create(n, n, false, Image.FORMAT_RF)
		_hmap_tex = ImageTexture.create_from_image(_hmap_img)
		_smat.set_shader_parameter("hmap", _hmap_tex)
		_smat.set_shader_parameter("hmap_n", float(n))
	var c0x := int(floor(cx)) - n / 2
	var c0y := int(floor(cy)) - n / 2
	var k := GlobeMesh.height_wu() / 1024.0
	for j in range(n):
		for i in range(n):
			var a := float(_alt_cb.call(c0x + i, c0y + j))
			_hmap_img.set_pixel(i, j, Color(maxf(a, 0.0) * k, 0, 0))
	_hmap_tex.update(_hmap_img)
	_hmap_org = Vector2(float(c0x) - cx, float(c0y) - cy)
	_smat.set_shader_parameter("hmap_org", _hmap_org)


# --- per frame -----------------------------------------------------------------

func _follow() -> void:
	var dx := GlobeMesh.wrap_deltaf(GlobeMesh.origin.x, cx)
	var dy := GlobeMesh.wrap_deltaf(GlobeMesh.origin.y, cy)
	position.x = GlobeMesh.origin.x + dx
	position.z = -(GlobeMesh.origin.y + dy)


func _process(delta: float) -> void:
	_apply(delta)


func _apply(delta: float) -> void:
	if self_place:
		_follow()
	visible = enabled and not hidden and (_kind == "" or _kind == "hurricane" or (_kind == "tower") == thunder_tower)
	age += delta
	var t := age if ext_age < 0.0 else ext_age
	var shown := level
	if life > 0.0:
		shown = minf(minf(age / grow_s, (life - age) / fade_s), 1.0)
		if age >= life:
			queue_free()
			return
	if _dying:
		_fade = maxf(0.0, _fade - delta / 1.5)
		if _fade <= 0.0:
			queue_free()
			return
	shown = clampf(shown, 0.0, 1.0)
	_flash = maxf(0.0, _flash - delta / FLASH_S)
	var fl := _flash * (1.0 if fmod(_flash * 9.0, 1.0) > 0.35 else 0.4)
	var f := GlobeMesh.curve_fwd
	var focus := Vector2(GlobeMesh.origin.x, -GlobeMesh.origin.y)
	var fwd := Vector2(f.x, -f.y)
	var right := Vector2(f.y, f.x)
	var k := GlobeMesh.curve_k if GlobeMesh.flat else 0.0
	for m: ShaderMaterial in [_mat, _smat, _bmat, _rmat, _head] + _xmats:
		if m == null:
			continue
		m.set_shader_parameter("curve_k", k)
		m.set_shader_parameter("curve_focus", focus)
		m.set_shader_parameter("curve_fwd_w", fwd)
		m.set_shader_parameter("curve_right_w", right)
		m.set_shader_parameter("curve_sinp", GlobeMesh.curve_sinp)
		m.set_shader_parameter("curve_cosp", GlobeMesh.curve_cosp)
		m.set_shader_parameter("age", t)
	var fd := _fade * smoothstep(0.0, 0.2, shown)
	if _mat != null:
		_mat.set_shader_parameter("shown", shown)
		_mat.set_shader_parameter("fade", fd)
		_mat.set_shader_parameter("flash", fl)
		_mat.set_shader_parameter("flash_pos", _flash_pos)
		_mmi.visible = enabled and (not _switch or hurricane_puffs or _bmi == null)
	for m: ShaderMaterial in [_bmat, _rmat] + _xmats:
		if m != null:
			if not _xmats.is_empty():
				m.set_shader_parameter("flash_pos", _flash_pos)
				m.set_shader_parameter("glow", _storm_glow(t) if _render >= 17 else 0.45 + 0.55 * maxf(0.0, sin(t * 2.7) * sin(t * 6.1 + 1.3)))
			m.set_shader_parameter("shown", shown)
			m.set_shader_parameter("fade", fd)
			m.set_shader_parameter("flash", fl)
	if _head != null:
		_light_head(t)
		_head.set_shader_parameter("fade", _fade)
	if _bmi != null:
		_bmi.visible = enabled and (not _switch or not hurricane_puffs or _mmi == null)
	if _rmi != null:
		_rmi.visible = enabled
	if _smat != null:
		_smat.set_shader_parameter("strength", shadow_k * shown * _fade)
		_smi.visible = enabled
