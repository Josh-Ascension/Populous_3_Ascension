extends RefCounted
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# ASCENSION MODELS (OURS) - improved meshes that replace an original model in
# place, behind a LOOK key (Settings.hut_model for the 36 dwellings and the
# seven non-dwelling buildings). See docs/ascension/README.md for the pipeline.
#
# Each entry is a .glb written by a checked-in Blender script (tools/blender/
# make_*_ascension.py, fit_meshy_*.py) in EXACTLY the frame render/ModelLoader.gd builds the
# original in: x/z centred on the original's vertex bbox, base at y = 0, one
# unit = one grid cell, already mirrored like the loaded mesh. So the mesh drops
# into the original's MeshInstance3D with no transform of its own, and the
# building seat (Main._place_building_node / ModelLoader.seat_shift), the
# chimney smoke point (BuildingSmoke.attach_local), the door and the pick
# triangles all still line up.
#
# Loaded at runtime through GLTFDocument (CLAUDE.md: the import pipeline only
# runs in the editor, so `load("res://...glb")` is not an option), then rebuilt
# as a plain ArrayMesh whose surfaces carry render/model_ascension.gdshader -
# the engine's model lighting, curvature, blast bend and D3D hover - with the
# glb's own base-colour texture.

const SHADER_PATH := "res://render/model_ascension.gdshader"
# Same margin as ModelLoader: the curvature drop moves vertices on the GPU.
const CURVE_CULL_MARGIN := 12.0

# THE DWELLINGS: every finished dwelling the engine can place - obj145..obj180,
# SetBuildingShape's `145 + variant*12 + tribe*3 + size` (3 variants x 4 tribes
# x 3 sizes; docs/formats/models.md). Each draws its own Meshy model under
# Settings.hut_model "meshy" (below), the original under "original". (The
# hand-made Ascension huts.glb and the earlier Meshy rounds are gone.)
const DWELLING_FIRST := 145
const DWELLING_LAST := 180

# THE DWELLINGS' MESHY MODELS (hut_model "meshy"; tools/blender/fit_meshy_tribes.py):
# three designs (variant 0..2 of `145 + variant*12 + tribe*3 + size`) x three sizes,
# one glb per design and SIZE (D1_SETS[size]: a node per tribe that has one, named
# after that tribe's original, each with its own material "<set>_t<k>_tribe").
const D1_SETS := ["dwelling1_small_tribes", "dwelling1_medium_tribes", "dwelling1_large_tribes"]
# DESIGN 2 (variant 1, obj157..168): the same three sizes.
const D2_SETS := ["dwelling2_small_tribes", "dwelling2_medium_tribes", "dwelling2_large_tribes"]
# DESIGN 3 (variant 2, obj169..180): likewise (thin open rail fences).
const D3_SETS := ["dwelling3_small_tribes", "dwelling3_medium_tribes", "dwelling3_large_tribes"]
# the sets of each design, indexed by variant (`k / 12`), then by size
const DESIGN_SETS := [D1_SETS, D2_SETS, D3_SETS]
# ...and which tribes have a node in them: all four (blue 0, red 1, yellow 2,
# green 3) - except the models listed in DESIGN_PENDING.
const DESIGN_READY := [0, 1, 2, 3]
# MODELS OF A READY TRIBE THAT HAVE NO MESHY NODE YET: they keep their non-Meshy
# model (design_on / hut_meshy_any are false for them, so Main never swaps them and
# no stage file is looked for). Empty now: red's Design-1 large (obj150, from the
# glyph-repainted Twin Thatched Tribal hut) has landed. To park a model again, list its
# name here and put None in its slot of tools/blender/fit_meshy_tribes.py.
const DESIGN_PENDING: Array = []

# THE MESHY BUILDINGS (hut_model "meshy"): the seven non-dwelling buildings, each
# tribe its OWN Meshy model (tools/blender/fit_meshy_tribes.py, fitted into the
# blue model's frame via fit_meshy_buildings.py): MESHY_TRIBE_SETS, <set>_meshy.glb,
# a node per tribe named after that tribe's original, material "<set>_t<k>_tribe"
# whose blue glyph paint ASC_TRIBE_PANEL recolours per tribe (<set>_meshy.json).
# Four models per building, in the order blue, red, yellow, green
# (docs/formats/models.md: the engine's building table adds the tribe to the
# shape). Under "meshy" every one draws its Meshy model; under "original" they
# keep the decoded one.
const MESHY_BUILDINGS := {
	"guardtower": 117, "boathut": 121, "balloonhut": 125, "spyhut": 129,
	"temple": 133, "firewarriorhut": 137, "warriorhut": 141}
# building -> its per-tribe set's file (all four tribes have a node in each).
const MESHY_TRIBE_SETS := {"guardtower": "guardtower_tribes_v2", "spyhut": "spyhut_tribes",
	"boathut": "boathut_tribes", "warriorhut": "warriorhut_tribes", "temple": "temple_tribes",
	"firewarriorhut": "firewarriorhut_tribes", "balloonhut": "balloonhut_tribes"}
const MESHY_DIR := "res://ascension_data/models/"
# THE GUARD TOWERS' LOOKOUT (Settings.tower_lookout): "original" draws the
# decoded tower, "v2" the REMADE towers (tools/blender/make_towers_v2.py: Meshy
# models with real open lookout windows, set MESHY_TRIBE_SETS["guardtower"]).
# The retired "trimmed" and "v1" towers and their files are gone (2026-11-28);
# their tools are kept as a record. Main copies the setting here before it asks
# for a tower's mesh (_sync_tower_lookout); static because meshy_building_file is.
const TOWER_V2_SET := "guardtower_tribes_v2"
static var tower_lookout := "v2"
# THE DWELLINGS' WALL CREST (Settings.hut_crest, docs/ascension/README.md "The
# new crests"): "new" paints each Meshy dwelling's wall-panel emblem with the
# hand-painted tribe crest (a PNG overlay per node, made by
# tools/blender/stamp_hut_crests.py, laid over the glb's albedo); "meshy" keeps
# Meshy's own panel art. Read when a material is made and re-applied live by
# set_crest_look; static because Main copies it across before any hut mesh.
static var crest_look := "meshy"
const CREST_DIR := "res://ascension_data/models/crest/"
const ModelAnchors = preload("res://render/ModelAnchors.gd")
var _bld_meshy := {}         # "<file name>:<tribe>" -> ArrayMesh (null if the glb is missing)
var _bld_meshy_info := {}    # file name -> its json, parsed ({} if missing)

# THE TREES: every tree model the engine draws (docs/formats/models.md "Which
# model a thing draws"): scenery 1-6 are engine ids 13-18, remapped per OBJS
# world to obj013-015 (worlds 0/2/7) and the themed worlds' obj060-062 (3),
# obj063-065 (4), obj066-068 (5), obj069-071 (6). Settings.tree_model "meshy"
# draws the Meshy-generated trees: one glb of those fifteen nodes
# (tools/blender/fit_meshy_trees.py), one material "trees_meshy" with its
# object-space normal map "trees_meshy_normal.png" (baked from the high-poly).
# Cached under the key "objNNN@meshy". "original" draws the decoded models.
const TREES_MESHY_GLB := "res://ascension_data/models/trees_meshy.glb"
const TREE_MODELS := ["obj013", "obj014", "obj015", "obj060", "obj061", "obj062",
	"obj063", "obj064", "obj065", "obj066", "obj067", "obj068", "obj069", "obj070", "obj071"]

# Any other original model -> [Settings key, glb path, node name ("" = every
# mesh in the file)].
const SWAPS := {}

# THE MONUMENTS: the nodding stone head and the Vault of Knowledge are MORPH
# models (ModelLoader.mesh_with_morphs: a base plus keyframes as blend shapes,
# played by StoneHeadAnimator / VaultAnimator by NAME). Their Ascension meshes
# carry the same keyframes as glTF morph targets named after the original
# frames (tools/blender/make_monuments_ascension.py), and are built through
# monument_mesh(), never mesh_for(). Base -> its keyframes, in the order the
# game builds the original's blend shapes.
const MONUMENTS_GLB := "res://ascension_data/models/monuments.glb"
const MONUMENTS := {
	"obj082": ["obj083", "obj084"],             # Main.STONEHEAD_MORPH_FRAMES
	"obj190": ["obj191", "obj192", "obj193"],   # Main.VAULT_MORPH_FRAMES
	"obj187": ["obj188", "obj189"],             # the worship totem (Main.WORSHIP_MODELS)
	"obj001": ["obj002", "obj003", "obj004"],   # the worship obelisk (Main.WORSHIP_MODELS)
}
# OURS: world units (1 cell = 1 wu) an Ascension monument's mesh is moved DOWN.
# The original's stone head floats too: its flat plinth rests at the cell
# centre's altitude, and on a slope (level 1's middle island) the downhill
# corners hang in the air. The original's chunky texels hid it; the Ascension
# plinth's clean edge shows it. Faithful (monument_model original) is untouched.
# ESTIMATED by eye against level 2001's head (not decoded).
const MONUMENT_SINK := {"obj082": 0.12}
# Monuments that exist ONLY as a variant: no "ascension" (sculpted) glb, so
# that look keeps the original's mesh. The thunderbird totem is Meshy-only.
# The nodding stone head is on this list too, but it has a design under every
# non-original monument_model (MONUMENT_ASCENSION_REDIRECT below).
const MONUMENT_VARIANT_ONLY := ["obj187", "obj001", "obj082"]
# Monuments whose "ascension" look is another variant's glb: the stone head
# is ONE design, the fitted Meshy sentinel (tools/blender/fit_meshy_head.py),
# so "ascension" and "meshy" draw the same head. (monuments.glb still carries
# the earlier sculpted obj082; nothing reads it.)
const MONUMENT_ASCENSION_REDIRECT := {"obj082": "meshy"}
# Other VARIANTS of a monument (Settings.monument_model's other values), each
# its own glb with a node named after the base and the same named keyframes.
# "meshy": the Meshy-generated stone head (the ancient stone sentinel) and
# Vault, fitted into obj082's / obj190's frames by tools/blender/
# fit_meshy_head.py and fit_meshy_vault.py.
const MONUMENT_VARIANTS := {
	"meshy": {"obj082": "res://ascension_data/models/monument_head_sentinel.glb",
		"obj190": "res://ascension_data/models/monument_vault_meshy.glb",
		"obj187": "res://ascension_data/models/monument_totem_meshy.glb",
		# the Meshy obelisk (tools/blender/fit_meshy_props.py): its middle tiers
		# turn as the original's outer shell does, -45 / -90 degrees in obj003 /
		# obj004 against obj002, so StoneHeadAnimator's 25/25/2 loop plays it
		"obj001": "res://ascension_data/models/monument_obelisk_meshy.glb"},
	# "meshy_door": the Meshy Vault with a big door that carries the hand glyph
	# (tools/blender/fit_meshy_vault_door.py). Its head and totem are "meshy"'s
	# (variant_for), so only the Vault has an entry of its own.
	"meshy_door": {"obj190": "res://ascension_data/models/monument_vault_meshy_door.glb"},
}
# Variants that borrow the models they do not carry from another variant.
const MONUMENT_VARIANT_FALLBACK := {"meshy_door": "meshy"}

# THE FLYING CREATURES (Settings.creature_model): morph models like the
# monuments, built the same way (_build_monument: the glb's shape keys named
# after the original keyframes, so Main's MorphAnimator plays them with the
# original's steps). Base -> its keyframes, as Main builds the originals
# (Main.AOD_CRUISE_* / AOD_DIVE_*; the eagle, docs/engine/decodes/creatures.md
# 4.3), the angel's two loops followed by its three pose-change shapes
# (Main.AOD_TWEEN_FRAMES). tools/blender/fit_meshy_creatures.py rigs, animates
# and bakes them.
const CREATURES := {
	"obj107": ["obj108", "obj109", "obj110", "obj111", "obj112", "obj113",
		"obj114", "obj115", "obj116"],   # AoD cruise
	"obj100": ["obj101", "obj102", "obj103", "obj104", "obj105", "obj106",
		"obj114", "obj115", "obj116"],   # AoD dive
	"obj007": ["obj008", "obj009", "obj010", "obj011"],                       # the eagle
}
const CREATURE_VARIANTS := {
	"meshy": {"obj107": "res://ascension_data/models/aod_meshy.glb",
		"obj100": "res://ascension_data/models/aod_meshy.glb",
		"obj007": "res://ascension_data/models/bird_meshy.glb"},
}
# The angel's blue scales take the OWNER's colour, as the original's do (OBJS
# flag 1 on obj100/obj107, 73 of their 111 faces on tiles 170 / 162 + owner):
# the material's mask and each tribe's colours (fit_meshy_creatures.py).
const AOD_MESHY_JSON := "res://ascension_data/models/aod_meshy.json"
const AOD_MESHY_MATERIAL := "aod_meshy_tribe"
var _aod_meshy_info = null
var _creature_owner := {}    # "base@variant#owner" -> ArrayMesh with that owner's materials
# A variant glb may ship "<glb name>_fire.json" beside it: the fire panels to
# draw, each CLONED from one of the original's kept fire panels ({"panels":
# [{"from": its 4 corners, "to": where each corner goes, "two_sided": bool}]},
# game frame; fit_meshy_vault.py stands two crossed copies in each fire bowl
# on the Meshy Vault's tier corners). A clone keeps the source's UVs, fire
# material (ANIBL UV slide) and per-vertex keyframe deltas (the frame shift
# only), so it animates and morphs exactly as the original panel does. A panel
# may also carry "closed": its 4 corners where the brazier-shut pose (the LAST
# keyframe, obj193) puts it; the difference is added to that vertex's delta in
# that keyframe (the crown flame collapses into the closing bud).
const FIRE_REMAP_SUFFIX := "_fire.json"

# THE TALON STONE: the reincarnation site's pillar (engine scenery type 12 ->
# RS_PILLAR -> obj030), fitted from a Meshy model by tools/blender/
# fit_meshy_talon.py. The original paints its glyph band with tile 194 + OWNER,
# so the replacement is per owner too: talon_mesh(owner) - one mesh and
# material per tribe, sharing the glb's textures, whose ASC_TRIBE_PANEL
# shader recolours the panel with that tribe's two colours from tiles
# 194..197 (talon.json, written by the same script). Look key
# Settings.talon_model; Main._talon_instance / _apply_talon_swaps.
const TALON_MODEL := "obj030"
const TALON_GLB := "res://ascension_data/models/talon.glb"
const TALON_JSON := "res://ascension_data/models/talon.json"
# Five DESIGNS: "carved" is talon.glb (Settings.talon_model "ascension"), the
# other four are talon_<design>.glb from tools/blender/fit_meshy_talon.py's
# TALON_VARIANT runs, each with its own "talon_<design>_tribe" material, normal
# map and json. Settings.talon_model picks one design for every stone, or
# "tribe" reads Settings.talon_blue/red/yellow/green by the stone's owner
# (0 blue, 1 red, 2 yellow, 3 green); a stone with no tribe is a claw.
const TALON_DESIGNS := ["carved", "claw", "fork", "twin", "stack", "crescent"]
const TALON_TRIBE_KEYS := ["talon_blue", "talon_red", "talon_yellow", "talon_green"]
# The stone body's colour. TALON_STONE_MEAN is each design's albedo mean (sRGB,
# 0..255, over the texels that are not the blue glyph panel, 512px downsample;
# measured 2026-10-28), TALON_STONE_TARGET the ORIGINAL talon's (tile 194's
# non-blue texels 160,149,111, x0.92: calibrated so the SCREEN mean of a
# level-2008 view-0 render matches the original's). The shader multiplies the
# stone by their ratio (model_ascension.gdshader stone_gain), so every design
# lands on the original's weathered grey-beige instead of Meshy's dark brown;
# the glyph panel is untouched.
const TALON_STONE_TARGET := Vector3(147.0, 137.0, 102.0)
const TALON_STONE_MEAN := {
	"carved": Vector3(160.7, 151.0, 134.5),
	"claw": Vector3(89.3, 72.0, 48.8),
	"fork": Vector3(96.5, 82.5, 63.5),
	"twin": Vector3(77.9, 66.0, 54.5),
	"stack": Vector3(103.2, 86.1, 65.4),
	# the crescent keeps its own blue-grey and sandstone (the intro cinematic's
	# standing stones): its mean is set to the target, so its gain is 1
	"crescent": TALON_STONE_TARGET,
}
var _talon := {}         # "design:owner" -> ArrayMesh (null if the glb is missing)
var _talon_info := {}    # design -> parsed json


static func talon_glb(design: String) -> String:
	if design == "carved":
		return TALON_GLB
	return "res://ascension_data/models/talon_%s.glb" % design


static func talon_json(design: String) -> String:
	if design == "carved":
		return TALON_JSON
	return "res://ascension_data/models/talon_%s.json" % design


# The material name a design's glb carries ("talon_tribe", "talon_claw_tribe").
static func talon_material(design: String) -> String:
	return "talon_tribe" if design == "carved" else "talon_%s_tribe" % design


static func _talon_design_of_material(mat_name: String) -> String:
	for d in TALON_DESIGNS:
		if talon_material(d) == mat_name:
			return d
	return "carved"


# The design a stone owned by `owner` is drawn in under the look value `choice`
# ("" for the original model). `tribe_designs` is [blue, red, yellow, green].
static func talon_design_for(choice: String, owner: int, tribe_designs: Array) -> String:
	match choice:
		"original":
			return ""
		"ascension":
			return "carved"
		"claw", "fork", "twin", "stack", "crescent":
			return choice
	if owner < 0 or owner > 3 or tribe_designs.size() < 4:
		return "claw"
	var d := String(tribe_designs[owner])
	return d if d in TALON_DESIGNS else "claw"

var _meshes := {}        # model -> ArrayMesh, or null once a load has failed
var _loaded_files := {}  # glb path -> true once read
var _materials: Array = []
var _raw := {}             # monument key (base, or "base@variant") -> [Mesh, Transform3D] from the glb
var _monument_cache := {}  # monument key -> finished ArrayMesh
var _mat_cache := {}     # source Material -> ShaderMaterial (one per glb material)
var _tex_cache := {}     # source Texture2D -> the mipmapped ImageTexture made from it
var _shader: Shader


static func is_dwelling(model: String) -> bool:
	if not model.begins_with("obj") or not model.substr(3).is_valid_int():
		return false
	var i := model.substr(3).to_int()
	return i >= DWELLING_FIRST and i <= DWELLING_LAST


static func is_monument(model: String) -> bool:
	return MONUMENTS.has(model)


# The size (0..2) of a dwelling model of a design that has Meshy sets, else -1.
static func design_size(model: String) -> int:
	if not is_dwelling(model):
		return -1
	var k := model.substr(3).to_int() - DWELLING_FIRST
	return k % 3 if k / 12 < DESIGN_SETS.size() else -1


# The set file (DESIGN_SETS) a design model draws, else "".
static func design_file(model: String) -> String:
	var sz := design_size(model)
	return String(DESIGN_SETS[(model.substr(3).to_int() - DWELLING_FIRST) / 12][sz]) if sz >= 0 else ""


# Does the Meshy choice `choice` draw `model` its Meshy model?
static func design_on(model: String, choice: String) -> bool:
	return design_size(model) >= 0 and dwelling_tribe(model) in DESIGN_READY and not DESIGN_PENDING.has(model) \
		and choice.begins_with("meshy")


# Does `model` have a Meshy hut (any of the 36 dwellings, bar DESIGN_PENDING)?
static func hut_meshy_any(model: String) -> bool:
	return design_size(model) >= 0 and dwelling_tribe(model) in DESIGN_READY and not DESIGN_PENDING.has(model)


# The tribe (0..3) a dwelling model belongs to (`145 + variant*12 + tribe*3 +
# size`), else -1.
static func dwelling_tribe(model: String) -> int:
	if not is_dwelling(model):
		return -1
	return ((model.substr(3).to_int() - DWELLING_FIRST) % 12) / 3


# [key, glb, node] for `model`, or [] when it has no Ascension replacement.
static func swap_of(model: String) -> Array:
	if is_dwelling(model):
		return ["hut_model", "", model]    # no glb: the Meshy sets draw it (hut_meshy_mesh)
	if model in TREE_MODELS:
		return ["tree_model", "", model]    # no swap glb: _meshy_tree
	if MONUMENTS.has(model):
		return ["monument_model", MONUMENTS_GLB, model]
	if model == TALON_MODEL:
		return ["talon_model", TALON_GLB, model]
	return SWAPS.get(model, [])


static func is_talon(model: String) -> bool:
	return model == TALON_MODEL


# Every DWELLING and SWAPS model with an Ascension replacement (the trees: all_models).
static func models() -> Array:
	var out: Array = []
	for i in range(DWELLING_FIRST, DWELLING_LAST + 1):
		out.append("obj%03d" % i)
	out.append_array(SWAPS.keys())
	return out


# Every original model with an Ascension replacement, the trees included.
static func all_models() -> Array:
	return models() + TREE_MODELS


static func setting_key(model: String) -> String:
	var s := swap_of(model)
	return String(s[0]) if not s.is_empty() else ""


static func glb_path(model: String) -> String:
	var s := swap_of(model)
	return String(s[1]) if not s.is_empty() else ""


# Every ShaderMaterial handed out so far (ModelLoader.materials() includes them,
# so the per-frame curvature push reaches them).
func materials() -> Array:
	return _materials


# The cached mesh if it has been loaded, without loading it.
func cached(model: String) -> ArrayMesh:
	return _meshes.get(model, null)


# The Ascension mesh for `model`, loading it on first use; null if the model
# has none or the file cannot be read. A glb is read ONCE, and every node in it
# that stands for a swapped model is built then.
func mesh_for(model: String, variant: String = "ascension") -> ArrayMesh:
	if model in TREE_MODELS:
		return _meshy_tree(model)
	if _meshes.has(model):
		return _meshes[model]
	if MONUMENTS.has(model):
		return null    # morph models: monument_mesh()
	var s := swap_of(model)
	if s.is_empty():
		return null
	var path := String(s[1])
	if path == "":
		return null    # the dwellings: no Ascension glb, only the Meshy sets
	if not _loaded_files.has(path):
		_loaded_files[path] = true
		_load_file(path)
	if not _meshes.has(model):
		_meshes[model] = null
		push_warning("Ascension model for %s missing: %s node %s" % [model, path, str(s[2])])
	return _meshes[model]


func _meshy_tree(model: String) -> ArrayMesh:
	var key := model + "@meshy"
	if not _loaded_files.has(TREES_MESHY_GLB):
		_loaded_files[TREES_MESHY_GLB] = true
		_load_file(TREES_MESHY_GLB)
	if not _meshes.has(key):
		_meshes[key] = null
		push_warning("Meshy tree for %s missing: %s" % [model, TREES_MESHY_GLB])
	return _meshes[key]


# The cached Meshy tree, without loading it.
func cached_meshy(model: String) -> ArrayMesh:
	return _meshes.get(model + "@meshy", null)


# The glb a monument `variant` of `model` comes from ("" for none). The default
# variant, "ascension", is MONUMENTS_GLB.
static func monument_glb(model: String, variant: String = "ascension") -> String:
	if not MONUMENTS.has(model):
		return ""
	variant = _resolve_variant(model, variant)
	if variant == "ascension":
		return "" if MONUMENT_VARIANT_ONLY.has(model) else MONUMENTS_GLB
	return String((MONUMENT_VARIANTS.get(variant, {}) as Dictionary).get(model, ""))


# The variant whose glb actually draws `model` under `variant`: itself when it
# has one, else the variant it borrows from (MONUMENT_VARIANT_FALLBACK), else
# "ascension".
static func variant_for(model: String, variant: String) -> String:
	variant = _resolve_variant(model, variant)
	if monument_glb(model, variant) != "":
		return variant
	var fb := String(MONUMENT_VARIANT_FALLBACK.get(variant, ""))
	if fb != "" and monument_glb(model, fb) != "":
		return fb
	return "ascension"


# "ascension" -> the variant that draws it, for a monument that has no glb of
# its own under that name (MONUMENT_ASCENSION_REDIRECT); any other as given.
static func _resolve_variant(model: String, variant: String) -> String:
	if variant == "ascension" and MONUMENT_ASCENSION_REDIRECT.has(model):
		return String(MONUMENT_ASCENSION_REDIRECT[model])
	return variant


static func _monument_key(model: String, variant: String) -> String:
	return model if variant == "ascension" else model + "@" + variant


# TEXTURE BUDGET. The Meshy glbs embed 2048^2 JPEG albedos; with every Meshy
# look on (buildings, props, vehicles, creatures, monuments, trees) the game
# measured vram_mb=1362 on level 2002 (2026-10-29), most of it those albedos at
# 16 MB each with mips. At game zoom a building spans a few hundred pixels at
# most, so 1024^2 holds its look (A/B'd at the default and closest views) for a
# quarter of the memory. `--asc-tex-max N` overrides (0 = no cap) for A/B.
const TEX_MAX := 1024
static var _tex_max := -1


static func tex_max() -> int:
	if _tex_max < 0:
		_tex_max = TEX_MAX
		var ua := LaunchArgs.user_args()
		var i := ua.find("--asc-tex-max")
		if i >= 0 and i + 1 < ua.size():
			_tex_max = int(ua[i + 1])
	return _tex_max


# TEXTURE MEMORY (OURS). Measured on level 25 at the default view (2026-12-23,
# Godot's texture count under lavapipe): the Ascension models held 769 of the
# game's 1241 MB of textures, three ways:
# - 202 MB was a second, never drawn copy of every capped albedo: cap_textures'
#   texture stayed in the parse cache's glb material while _material_from drew a
#   mipmapped copy of it. cap_textures now makes the finished texture, and the
#   cache and every loader share it.
# - 288 MB of object-space normal maps (_normal_map), as RGBA8. They go up as
#   RGB565 (2 bytes a texel, half): 2.3 deg off on average, 6 at most, and the
#   frame moved 0.2-0.4/255 on average, no pixel more than 8 (same frozen frame,
#   closest and default zoom). Not S3TC: BC1 bent them 7 deg on average and 26
#   at the 95th percentile, and they replace the shading normal outright.
# - 275 MB of albedos, as RGBA8, left so: BC1 shifts a texel a few levels, and a
#   tribe-panel material (48 of the level's 52 albedos, 74 of the 97 in the
#   glbs) finds its glyph panel in a 6-14/255 window on the texel's blue
#   (ASC_TRIBE_PANEL): the panel broke into grey and brown patches at the
#   closest zoom. The other four would have saved 17 MB, for the GPU
#   compressor's start-up and ~10 ms a texture.
# Together: 1241 -> 883 MB on level 25 (--asc-tex-compress 0: 1019).
# `--asc-tex-compress 0` keeps the normal maps RGB8 for an A/B, as Metal always
# does (rgb565_ok).
const TEX_COMPRESS := true
const TEX_READY := &"asc_tex_ready"   # meta on a texture model_texture() made
static var _tex_compress := -1


# Godot's Metal driver (4.6.3 and 4.8) samples RGB565 with red and blue swapped: an orange
# texel draws blue, and a normal map lights the model from the wrong side (level
# 25's roofs and trees went pale and green on an M1). Macs keep RGB8, which
# still leaves level 25 ~230 MB better off than two copies did.
static func rgb565_ok(driver: String) -> bool:
	return driver != "metal"


static func tex_compress() -> bool:
	if _tex_compress < 0:
		_tex_compress = 1 if TEX_COMPRESS and rgb565_ok(
			RenderingServer.get_current_rendering_driver_name()) else 0
		var ua := LaunchArgs.user_args()
		var i := ua.find("--asc-tex-compress")
		if i >= 0 and i + 1 < ua.size():
			_tex_compress = 0 if ua[i + 1] == "0" else 1
	return _tex_compress == 1


# The texture a model material draws with: `img` mipmapped, marked as finished.
# Consumes `img`.
static func model_texture(img: Image) -> ImageTexture:
	if img.is_compressed() and not img.has_mipmaps():
		img.decompress()
	if not img.is_compressed() and not img.has_mipmaps():
		img.generate_mipmaps()
	var t := ImageTexture.create_from_image(img)
	t.set_meta(TEX_READY, true)
	return t


# Halve every texture the parsed glb's materials use until it fits tex_max(),
# before the scene is generated from them (materials are built at parse time,
# so it is their texture slots that are replaced, not GLTFState's image list).
# The albedo, the one slot _material_from draws, is made the finished texture
# here (model_texture), so the parse cache and every loader share one copy.
static func cap_textures(st: GLTFState) -> void:
	var cap := tex_max()
	var done := {}
	for m in st.get_materials():
		if not (m is BaseMaterial3D):
			continue
		var bm := m as BaseMaterial3D
		for slot in [BaseMaterial3D.TEXTURE_ALBEDO, BaseMaterial3D.TEXTURE_NORMAL,
				BaseMaterial3D.TEXTURE_ORM, BaseMaterial3D.TEXTURE_ROUGHNESS,
				BaseMaterial3D.TEXTURE_METALLIC, BaseMaterial3D.TEXTURE_EMISSION]:
			var t: Texture2D = bm.get_texture(slot)
			var albedo: bool = slot == BaseMaterial3D.TEXTURE_ALBEDO
			if t == null or t.has_meta(TEX_READY) or (not albedo
					and (cap <= 0 or maxi(t.get_width(), t.get_height()) <= cap)):
				continue
			var k := t.get_rid()
			if not done.has(k):
				var img := t.get_image()
				if img == null or img.is_empty():
					done[k] = t
				else:
					if img.is_compressed():
						img.decompress()
					var mips := img.has_mipmaps()
					while cap > 0 and maxi(img.get_width(), img.get_height()) > cap:
						img.resize(maxi(1, img.get_width() / 2),
							maxi(1, img.get_height() / 2), Image.INTERPOLATE_BILINEAR)
					if albedo:
						done[k] = model_texture(img)
					else:
						if mips and not img.has_mipmaps():
							img.generate_mipmaps()
						done[k] = ImageTexture.create_from_image(img)
			bm.set_texture(slot, done[k])


# A glTF read state. In the Godot EDITOR (the level preview, tools/LevelPreview.tscn)
# the default would EXTRACT each glb's embedded textures as .jpg files beside it
# and try to import them, writing into gamedata/; embedding them as the running
# game does keeps the editor read side-effect free.
static func _gltf_state() -> GLTFState:
	var st := GLTFState.new()
	if Engine.is_editor_hint():
		st.handle_binary_image = GLTFState.HANDLE_BINARY_EMBED_AS_UNCOMPRESSED
	return st


func _load_file(path: String) -> void:
	if not FileAccess.file_exists(path):
		return
	var t0 := Time.get_ticks_usec()
	var doc := GLTFDocument.new()
	var st := _gltf_state()
	# `--asc-dir <dir>` reads huts/trees/monuments.glb from <dir> instead (budget
	# measurement with synthetic heavier files, docs/ascension/README.md "Budgets").
	var src_path := path
	var alt := ""
	var ua := LaunchArgs.user_args()
	var ai := ua.find("--asc-dir")
	if ai >= 0 and ai + 1 < ua.size():
		alt = ua[ai + 1]
	if alt != "" and FileAccess.file_exists(alt.path_join(path.get_file())):
		src_path = alt.path_join(path.get_file())
	# The parse (the glb, its embedded textures, the texture cap) is the costly
	# part and depends only on the file and the cap, so it is done once a
	# session; everything this loader builds from it (meshes, materials, yard
	# and crest state) is still made per loader, as before.
	var pk := "%s|%d" % [src_path, tex_max()]
	_parse_used[pk] = _generation
	var parts: Array = _parse_cache.get(pk, [])
	var cached := _parse_cache.has(pk)
	if not cached:
		if doc.append_from_file(src_path, st) != OK:
			return
		cap_textures(st)
		var root: Node = doc.generate_scene(st)
		if root == null:
			return
		for n in root.find_children("*", "", true, false) + [root]:
			var pm: Mesh = null
			if n is MeshInstance3D:
				pm = (n as MeshInstance3D).mesh
			elif n is ImporterMeshInstance3D:
				var pim: ImporterMesh = (n as ImporterMeshInstance3D).mesh
				pm = pim.get_mesh() if pim != null else null
			if pm != null:
				parts.append([String(n.name), pm, (n as Node3D).transform])
		root.free()
		_parse_cache[pk] = parts
		parse_count += 1
	if _shader == null:
		_shader = load(SHADER_PATH)
	# which models this file serves, by node name ("" = the whole file)
	var want := {}
	for m in all_models() + MONUMENTS.keys() + [TALON_MODEL]:
		var s := swap_of(m)
		if String(s[1]) == path:
			want[String(s[2])] = m
	for d in TALON_DESIGNS:
		if d != "carved" and talon_glb(d) == path:
			want[TALON_MODEL] = TALON_MODEL + "@" + d
	for v in range(DESIGN_SETS.size()):
		for sz in range(3):
			if path == meshy_building_glb(DESIGN_SETS[v][sz]):
				for t in range(4):
					want["obj%03d" % (DWELLING_FIRST + 12 * v + 3 * t + sz)] = "%s@meshy:%d" % [DESIGN_SETS[v][sz], t]
	for f in meshy_building_files():
		if path != meshy_building_glb(f):
			continue
		var tb := tribe_set_building(f)
		# a per-tribe set: one node per tribe, each tribe's own original
		for t in range(4):
			want["obj%03d" % (int(MESHY_BUILDINGS[tb]) + t)] = "%s@meshy:%d" % [f, t]
	for pm in MESHY_PROPS:
		for pf in meshy_prop_variant_files(pm):
			if path == meshy_prop_glb(pf):
				want[pm] = pm + "@prop@" + pf
	if path == TREES_MESHY_GLB:
		for m in TREE_MODELS:
			want[m] = m + "@meshy"
	for v in MONUMENT_VARIANTS:
		for m in MONUMENT_VARIANTS[v]:
			if String(MONUMENT_VARIANTS[v][m]) == path:
				want[m] = _monument_key(m, v)
	for v in CREATURE_VARIANTS:
		for m in CREATURE_VARIANTS[v]:
			if String(CREATURE_VARIANTS[v][m]) == path:
				want[m] = _monument_key(m, v)
	var whole := ArrayMesh.new()
	for part in parts:
		var nm: String = part[0]
		var src: Mesh = part[1]
		var xf: Transform3D = part[2]
		if want.has(nm) and morph_frames(String(want[nm]).get_slice("@", 0)).size() > 0:
			_raw[want[nm]] = [src, xf]
		elif want.has(nm):
			var out := ArrayMesh.new()
			_append(out, src, xf)
			if out.get_surface_count() > 0:
				out.custom_aabb = out.get_aabb().grow(CURVE_CULL_MARGIN)
				_meshes[want[nm]] = out
		elif want.has(""):
			_append(whole, src, xf)
	if want.has("") and whole.get_surface_count() > 0:
		whole.custom_aabb = whole.get_aabb().grow(CURVE_CULL_MARGIN)
		_meshes[want[""]] = whole
	print("ASCENSION_LOAD %s meshes=%d ms=%.0f%s" % [path.get_file(), want.size(),
		(Time.get_ticks_usec() - t0) / 1000.0, " parse-cached" if cached else ""])


# OURS: each glb parsed this session, as [node name, Mesh, Transform3D] parts, so
# a level change does not read and decode it again (a Meshy building file is
# ~0.5 s; level 2 re-read 13 files that level 1 had already read). Keyed by the
# file actually read and the texture cap.
# LIMITED to the files the PREVIOUS loader used (one loader per level, Main):
# consecutive levels and restarts share most of their models, while an unlimited
# cache would keep every model a long session ever drew resident on the GPU
# (all 110 files: ~590 MB measured headless). A new loader drops the rest.
static var _parse_cache := {}
static var _normal_cache := {}  # normal map path|cap|rgb565 -> Texture2D (_normal_map), same LIMIT
static var _parse_used := {}    # cache key -> the loader generation that last used it
static var _generation := 0     # bumped by every new loader
static var parse_count := 0     # files actually parsed this session (tests)


func _init() -> void:
	_generation += 1
	for cache in [_parse_cache, _normal_cache]:
		for pk in cache.keys():
			if int(_parse_used.get(pk, 0)) < _generation - 1:
				cache.erase(pk)
				_parse_used.erase(pk)


# Forget every parsed file and normal map (tests that need a fresh read;
# DataMount at quit).
static func clear_parse_cache() -> void:
	_parse_cache.clear()
	_normal_cache.clear()
	_parse_used.clear()


static func parse_cached_count() -> int:
	return _parse_cache.size()


func _append(out: ArrayMesh, src: Mesh, xf: Transform3D) -> void:
	for si in range(src.get_surface_count()):
		var arr: Array = src.surface_get_arrays(si)
		if xf != Transform3D.IDENTITY:
			var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var ns: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
			for i in range(vs.size()):
				vs[i] = xf * vs[i]
				if i < ns.size():
					ns[i] = (xf.basis * ns[i]).normalized()
			arr[Mesh.ARRAY_VERTEX] = vs
			arr[Mesh.ARRAY_NORMAL] = ns
		# Tangents and the like are not used; keep the arrays we draw with.
		arr[Mesh.ARRAY_TANGENT] = null
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		var sm_src := src.surface_get_material(si)
		if is_yard_material(sm_src) and out.get_surface_count() > 1 \
				and out.surface_get_material(0) is ShaderMaterial:
			# the hut's floor primitive: its sibling main surface's material, yard variant
			out.surface_set_material(out.get_surface_count() - 1,
				yard_material(out.surface_get_material(0) as ShaderMaterial))
		else:
			out.surface_set_material(out.get_surface_count() - 1, _material_from(sm_src))


# The trees' share of the distance darkening model_shade "ascension" keeps up to
# the camera focus (render/asc_shade.gdshaderinc; model_ascension.gdshader's `asc_dim_k`): the full
# 13 rows (0.29x) turned the dark Meshy foliage near-black against the sky on a
# low camera. OURS, by eye; buildings keep 1.0.
const TREE_MATERIALS := ["trees_meshy"]
const TREE_DIM_K := 0.5


# One ShaderMaterial per glb material, so every hut in the dwellings' file shares
# one material and one texture.
func _material_from(src: Material) -> ShaderMaterial:
	if src != null and _mat_cache.has(src):
		return _mat_cache[src]
	var sm := ShaderMaterial.new()
	sm.shader = _shader
	var tex: Texture2D = null
	if src is BaseMaterial3D:
		tex = (src as BaseMaterial3D).albedo_texture
	if tex != null:
		# two glb materials on one image (a stone and a fullbright "_lit"
		# material) share one GPU texture; one cap_textures made is drawn as is
		var src_tex := tex
		if tex.has_meta(TEX_READY):
			pass
		elif _tex_cache.has(src_tex):
			tex = _tex_cache[src_tex]
		else:
			var img: Image = tex.get_image()
			if img != null and not img.is_empty():
				tex = model_texture(img)
			_tex_cache[src_tex] = tex
		sm.set_shader_parameter("albedo_tex", tex)
	# A material that ships "<name>_normal.png" beside the glbs (the sculpted
	# stone head, tools/blender/make_monuments_ascension.py) gets its
	# object-space normal map, through the shader compiled with ASC_NORMAL_MAP.
	if src != null:
		var nt := _normal_map(String(src.resource_name))
		if nt != null:
			sm.shader = _normal_shader()
			sm.set_shader_parameter("normal_tex", nt)
	# A "*_tribe" material (the talon stone) recolours its glyph panel per owner:
	# compiled with ASC_TRIBE_PANEL, owner 0's colours here, talon_mesh() for
	# the others.
	if src != null and String(src.resource_name).ends_with("_tribe"):
		var defs := ["ASC_TRIBE_PANEL"]
		if sm.shader == _nm_shader and _nm_shader != null:
			defs.push_front("ASC_NORMAL_MAP")
		sm.shader = _variant_shader(defs)
		var mname := String(src.resource_name)
		var binfo := _meshy_building_info_for_material(mname)
		if _tribe_set_material(mname).size() == 2:
			# a per-tribe model's own material: its tribe's colours, its paint range
			var tm: Array = _tribe_set_material(mname)
			_set_tribe_params(sm, int(tm[1]), meshy_tribe_info(String(tm[0]), int(tm[1])))
			_register_crest(sm, String(tm[0]), int(tm[1]))
		elif mname == AOD_MESHY_MATERIAL:
			_set_tribe_params(sm, 0, aod_meshy_info())
		elif not binfo.is_empty():
			_set_tribe_params(sm, 0, binfo)
		else:
			var td := _talon_design_of_material(mname)
			_set_tribe_params(sm, 0, talon_info(td), td)
	# The Vault's PolyDrawMode 0x03 faces are FULLBRIGHT (ModelLoader's lit
	# material: shade pinned at the identity row 32, no haze); the monuments
	# glb carries them in their own material, "monument_lit".
	# A Meshy prop whose json carries a "spin" (the windmill's sails, flagged by
	# COLOR.g = 0): compiled with ASC_SPIN, the hub and rate from the json.
	if src != null:
		var pf := String(src.resource_name).trim_suffix("_meshy")
		if meshy_prop_files().has(pf) and not (meshy_prop_info(pf).get("spin", {}) as Dictionary).is_empty():
			var sdefs := ["ASC_SPIN"]
			if sm.shader == _nm_shader and _nm_shader != null:
				sdefs.push_front("ASC_NORMAL_MAP")
			sm.shader = _variant_shader(sdefs)
			_set_spin_params(sm, meshy_prop_info(pf))
	if src != null and String(src.resource_name).ends_with("_lit"):
		sm.set_shader_parameter("fullbright", true)
	if src != null and TREE_MATERIALS.has(String(src.resource_name)):
		sm.set_shader_parameter("asc_dim_k", TREE_DIM_K)
	_materials.append(sm)
	if src != null:
		_mat_cache[src] = sm
	return sm


# --- The hut YARD FLOOR (Settings.hut_yard, tools/split_hut_yard.py) ------------
# A split glb ships the floor as the node's last primitive, material
# "<set>_t<k>_tribe_yard". It is drawn with a copy of the main surface's material
# compiled with ASC_YARD, whose `yard_gain` uniform hides it (0) or scales it.
# Static because Main copies the setting across before any hut mesh is made.
static var yard_look := "none"
# "dark": the linear albedo gain that brings the floor's SCREEN luma to the
# engine-darkened yard's. docs/engine/decodes/hut_yard_shadow.md section 4:
# Faithful yard / ground = 0.47 (55.2 / 118.2), the Ascension floor / ground =
# 0.95 (114.7 / 121.1), so the floor must lose 0.47 / 0.95 = 0.495 of its luma.
# Screen luma follows albedo^0.478 (measured: gain 0.5 -> 0.718, level 2025 hut
# yards), so the gain is 0.495^(1/0.478) = 0.23. The engine's darkening is a
# bigf0 column, so its ratio moves with the level's theme (0.45 tan, ~0.3 on
# level 2025's purple); one constant matches the tan themes.
const YARD_DARK_GAIN := 0.23
var _yard_mats: Array = []      # every yard ShaderMaterial made so far
var _yard_of := {}              # base ShaderMaterial -> its yard variant


static func is_yard_material(m: Material) -> bool:
	return m != null and String(m.resource_name).ends_with("_yard")


static func yard_gain_for(look: String) -> float:
	match look:
		"floor":
			return 1.0
		"dark":
			return YARD_DARK_GAIN
	return 0.0


# `sh` with `define` added, one Shader for each result: a new one for each copy would
# be compiled each time. `sh` may be on the spells' light field already, and the
# sweep that puts it there cannot know a copy: that define comes out, as twice does
# not compile.
var _variants := {}            # code -> Shader


func _with_define(sh: Shader, define: String) -> Shader:
	var code := sh.code.replace("\n#define VFX_LIGHTS\n", "\n")
	var head := "shader_type spatial;"
	var at := code.find(head) + head.length()
	code = code.substr(0, at) + "\n#define " + define + code.substr(at)
	if not _variants.has(code):
		_variants[code] = Shader.new()
		_variants[code].code = code
	return _variants[code]


# The yard variant of material `base` (same texture, same parameters), built once.
func yard_material(base: ShaderMaterial) -> ShaderMaterial:
	if _yard_of.has(base):
		return _yard_of[base]
	var ym: ShaderMaterial = base.duplicate()
	ym.set_meta(&"yard", true)
	ym.shader = _with_define(base.shader, "ASC_YARD")
	ym.set_shader_parameter("yard_gain", yard_gain_for(yard_look))
	_materials.append(ym)
	_yard_mats.append(ym)
	_yard_of[base] = ym
	return ym


# Apply `look` ("floor" / "dark" / "none") to every yard floor made so far, live.
func set_yard_look(look: String) -> void:
	yard_look = look
	for m in _yard_mats:
		(m as ShaderMaterial).set_shader_parameter("yard_gain", yard_gain_for(look))


const NORMAL_DIR := "res://ascension_data/models/"
var _nm_shader: Shader
var _crest_tex := {}     # "<set>_t<k>" -> the albedo with the crest overlay laid on it (null: no overlay)


static func crest_overlay_path(set_name: String, t: int) -> String:
	return "%s%s_t%d_crest.png" % [CREST_DIR, set_name, t]


# Remember a dwelling material's plain albedo and which overlay belongs to it, and
# show the crest straight away when the look already says "new".
func _register_crest(sm: ShaderMaterial, set_name: String, t: int) -> void:
	if not (D1_SETS.has(set_name) or D2_SETS.has(set_name) or D3_SETS.has(set_name)):
		return
	var key := "%s_t%d" % [set_name, t]
	sm.set_meta(&"crest_key", key)
	sm.set_meta(&"crest_plain", sm.get_shader_parameter("albedo_tex"))
	if crest_look == "new":
		_show_crest(sm)


# The albedo of `key` with its overlay painted on (alpha 255 texels replace the
# albedo's), cached; null when the node has no overlay file.
func _crest_texture(key: String, plain: Texture2D) -> Texture2D:
	if _crest_tex.has(key):
		return _crest_tex[key]
	var out: Texture2D = null
	var i := key.rfind("_t")
	var path := crest_overlay_path(key.substr(0, i), key.substr(i + 2).to_int())
	if plain != null and FileAccess.file_exists(path):
		var ov := Image.load_from_file(path)
		var base: Image = plain.get_image()
		if ov != null and not ov.is_empty() and base != null and not base.is_empty():
			base = base.duplicate()
			if base.is_compressed():
				base.decompress()
			base.convert(Image.FORMAT_RGBA8)
			ov.convert(Image.FORMAT_RGBA8)
			if ov.get_size() != base.get_size():
				# the overlay is made for the 1024 cap; --asc-tex-max 0 / other
				# caps just rescale it (soft edges, fine for an A/B)
				ov.resize(base.get_width(), base.get_height(), Image.INTERPOLATE_BILINEAR)
			if ov.get_size() == base.get_size():
				base.blend_rect(ov, Rect2i(Vector2i.ZERO, ov.get_size()), Vector2i.ZERO)
				base.generate_mipmaps()
				out = model_texture(base)
	_crest_tex[key] = out
	return out


func _show_crest(sm: ShaderMaterial) -> void:
	if not sm.has_meta(&"crest_key"):
		return
	var plain: Texture2D = sm.get_meta(&"crest_plain", null)
	var on := crest_look == "new"
	var tex: Texture2D = _crest_texture(String(sm.get_meta(&"crest_key")), plain) if on else plain
	if tex != null:
		sm.set_shader_parameter("albedo_tex", tex)


# Apply `look` ("new" / "meshy") to every dwelling material made so far (the
# finished mesh's and the stage materials derived from it), live.
func set_crest_look(look: String) -> void:
	crest_look = look
	for m in _materials:
		if m is ShaderMaterial:
			_show_crest(m)


static func normal_map_path(material_name: String) -> String:
	return NORMAL_DIR + material_name + "_normal.png"


# The object-space normal map for a glb material, or null when it has none.
# Loaded at runtime (CLAUDE.md: never through the import pipeline), linear
# data, mipmapped, halved to tex_max() like the albedos (the trees' was 2048^2,
# 22 MB, over a 768^2 albedo), RGB565 when tex_compress() (TEXTURE MEMORY).
# Kept across levels like the parsed glbs (_normal_cache): the PNG decode and
# the conversion, ~35 ms a map, are paid once a session, not once a level.
func _normal_map(material_name: String) -> Texture2D:
	if material_name == "":
		return null
	var path := normal_map_path(material_name)
	if not FileAccess.file_exists(path):
		return null
	var nk := "%s|%d|%d" % [path, tex_max(), int(tex_compress())]
	_parse_used[nk] = _generation
	if _normal_cache.has(nk):
		return _normal_cache[nk]
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		return null
	img.convert(Image.FORMAT_RGB8)
	var cap := tex_max()
	while cap > 0 and maxi(img.get_width(), img.get_height()) > cap:
		img.resize(maxi(1, img.get_width() / 2), maxi(1, img.get_height() / 2),
			Image.INTERPOLATE_BILINEAR)
	img.generate_mipmaps()
	if tex_compress():
		img.convert(Image.FORMAT_RGB565)
	var t := ImageTexture.create_from_image(img)
	_normal_cache[nk] = t
	return t


# model_ascension.gdshader with ASC_NORMAL_MAP defined (the define goes right
# after shader_type, as TerrainMaterial.specialised does).
func _normal_shader() -> Shader:
	if _nm_shader == null:
		var code: String = _shader.code
		var head := "shader_type spatial;"
		var at := code.find(head) + head.length()
		_nm_shader = Shader.new()
		_nm_shader.code = code.substr(0, at) + "\n#define ASC_NORMAL_MAP" + code.substr(at)
	return _nm_shader


var _variant_shaders := {}   # "DEF1,DEF2" -> Shader


# model_ascension.gdshader with every define in `defs`, one Shader per set.
func _variant_shader(defs: Array) -> Shader:
	var key := ",".join(PackedStringArray(defs))
	if not _variant_shaders.has(key):
		var code: String = _shader.code
		var head := "shader_type spatial;"
		var at := code.find(head) + head.length()
		var inject := ""
		for d in defs:
			inject += "\n#define " + String(d)
		var sh := Shader.new()
		sh.code = code.substr(0, at) + inject + code.substr(at)
		_variant_shaders[key] = sh
	return _variant_shaders[key]


# --- Any glb node, by path (render/AscensionCatalog.gd kind "glb") ------------

var _glb_nodes := {}   # "path#node" -> ArrayMesh, or null once a read failed


# The mesh of node `node` ("" = every mesh in the file) of the glb at `path`,
# with this file's materials and shader - for a family whose variants are only
# files so far (a model being fitted). Read once per (path, node); null if the
# file or the node is missing.
func glb_node_mesh(path: String, node: String) -> ArrayMesh:
	var key := path + "#" + node
	if _glb_nodes.has(key):
		return _glb_nodes[key]
	_glb_nodes[key] = null
	if not FileAccess.file_exists(path):
		return null
	var doc := GLTFDocument.new()
	var st := _gltf_state()
	if doc.append_from_file(path, st) != OK:
		return null
	cap_textures(st)
	var root: Node = doc.generate_scene(st)
	if root == null:
		return null
	if _shader == null:
		_shader = load(SHADER_PATH)
	var out := ArrayMesh.new()
	for n in root.find_children("*", "", true, false) + [root]:
		if node != "" and String(n.name) != node:
			continue
		var src: Mesh = null
		if n is MeshInstance3D:
			src = (n as MeshInstance3D).mesh
		elif n is ImporterMeshInstance3D:
			var im: ImporterMesh = (n as ImporterMeshInstance3D).mesh
			src = im.get_mesh() if im != null else null
		if src != null:
			_append(out, src, (n as Node3D).transform)
	root.free()
	if out.get_surface_count() > 0:
		out.custom_aabb = out.get_aabb().grow(CURVE_CULL_MARGIN)
		_glb_nodes[key] = out
	return _glb_nodes[key]


# --- The talon stone, per owner ----------------------------------------------

# A design's json (fit_meshy_talon.py): the panel's mask and luma range, and
# each tribe's {tile, dark, bright} colours read off tiles 194..197. {} if missing.
func talon_info(design: String = "carved") -> Dictionary:
	if not _talon_info.has(design):
		var out := {}
		var path := talon_json(design)
		if FileAccess.file_exists(path):
			var d = JSON.parse_string(FileAccess.get_file_as_string(path))
			if typeof(d) == TYPE_DICTIONARY:
				out = d
		_talon_info[design] = out
	return _talon_info[design]


static func _srgb_vec(c: Array) -> Vector3:
	var col := Color8(int(c[0]), int(c[1]), int(c[2])).srgb_to_linear()
	return Vector3(col.r, col.g, col.b)


# The recolour data for a "*_tribe" material: a per-tribe set's, else the talon's.
func _tribe_info(material_name: String) -> Dictionary:
	var tm := _tribe_set_material(material_name)
	if tm.size() == 2:
		return meshy_tribe_info(String(tm[0]), int(tm[1]))
	var binfo := _meshy_building_info_for_material(material_name)
	return binfo if not binfo.is_empty() else talon_info()


# `info` is the recolour data (talon_info(design) or a set's);
# `design` names a talon design for the material's meta, "" for anything else.
func _set_tribe_params(sm: ShaderMaterial, owner: int, info: Dictionary = {},
		design: String = "") -> void:
	if info.is_empty():
		info = talon_info()
	var tribes: Array = info.get("tribes", [])
	if tribes.size() < 4:
		return
	var t: Dictionary = tribes[clampi(owner, 0, 3)]
	sm.set_shader_parameter("tribe_dark", _srgb_vec(t["dark"]))
	sm.set_shader_parameter("tribe_bright", _srgb_vec(t["bright"]))
	sm.set_shader_parameter("panel_luma_lo", float(info["panel_luma_lo"]))
	sm.set_shader_parameter("panel_luma_hi", float(info["panel_luma_hi"]))
	sm.set_shader_parameter("panel_mask_lo", float(info["mask_lo"]))
	sm.set_shader_parameter("panel_mask_hi", float(info["mask_hi"]))
	sm.set_meta(&"tribe_owner", clampi(owner, 0, 3))
	if design != "":
		sm.set_meta(&"talon_design", design)
		var m: Vector3 = TALON_STONE_MEAN.get(design, TALON_STONE_TARGET)
		sm.set_shader_parameter("stone_gain", Vector3(
			TALON_STONE_TARGET.x / m.x, TALON_STONE_TARGET.y / m.y, TALON_STONE_TARGET.z / m.z))


# The glb's own mesh for a design (owner 0's colours), loading it on first use;
# null if the file cannot be read.
func talon_base_mesh(design: String) -> ArrayMesh:
	if design == "carved":
		return mesh_for(TALON_MODEL)
	var key := TALON_MODEL + "@" + design
	if _meshes.has(key):
		return _meshes[key]
	if not design in TALON_DESIGNS:
		return null
	var path := talon_glb(design)
	if not _loaded_files.has(path):
		_loaded_files[path] = true
		_load_file(path)
	if not _meshes.has(key):
		_meshes[key] = null
		push_warning("Ascension talon %s missing: %s" % [design, path])
	return _meshes[key]


# The Ascension talon stone of `design` for `owner` (0..3): the glb's mesh with a
# material whose panel takes that tribe's colours. Owner 0 is the glb's own
# mesh; the others share its vertex data layout and textures, one material
# each. Null if the glb cannot be read.
func talon_mesh(owner: int, design: String = "carved") -> ArrayMesh:
	var o := clampi(owner, 0, 3)
	var ck := "%s:%d" % [design, o]
	if _talon.has(ck):
		return _talon[ck]
	var base := talon_base_mesh(design)
	var out: ArrayMesh = base
	if base != null and o != 0:
		out = ArrayMesh.new()
		for si in range(base.get_surface_count()):
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, base.surface_get_arrays(si))
			var m := base.surface_get_material(si) as ShaderMaterial
			var tm: ShaderMaterial = m.duplicate() if m != null else null
			if tm != null:
				_set_tribe_params(tm, o, talon_info(design), design)
				_materials.append(tm)
			out.surface_set_material(si, tm)
		out.custom_aabb = base.custom_aabb
	_talon[ck] = out
	return out


# The cached talon mesh for `owner` and `design`, without loading it.
func cached_talon(owner: int, design: String = "carved") -> ArrayMesh:
	return _talon.get("%s:%d" % [design, clampi(owner, 0, 3)], null)


# --- The Meshy dwellings, per tribe ---------------------------------------------

# The Meshy hut for `model` (any dwelling) under the Meshy choice `choice`: the
# tribe's own node of its design and size's set (D1_SETS...). Null for a model
# with no Meshy hut, or if the glb cannot be read.
func hut_meshy_mesh(model: String, choice: String = "meshy") -> ArrayMesh:
	if design_on(model, choice):
		var f: String = design_file(model)
		return _tribe_node_mesh(f, meshy_building_glb(f), dwelling_tribe(model))
	return null


# Every Meshy hut mesh loaded so far for `model`, without loading.
func cached_hut_meshy(model: String) -> Array:
	var out: Array = []
	if design_size(model) >= 0:
		for sfx in ["", ":nf"]:
			var dm = _bld_meshy.get("%s:%d%s" % [design_file(model), dwelling_tribe(model), sfx], null)
			if dm != null and not out.has(dm):
				out.append(dm)
	return out


# --- The per-tribe sets (fit_meshy_tribes.py) -----------------------------------

# The building (a MESHY_BUILDINGS key) whose per-tribe set `file` is, else "".
static func tribe_set_building(file: String) -> String:
	for b in MESHY_TRIBE_SETS:
		if String(MESHY_TRIBE_SETS[b]) == file:
			return b
	return ""


# Is `file` a per-tribe set (a node and a material per tribe)?
static func is_tribe_set(file: String) -> bool:
	return D1_SETS.has(file) or D2_SETS.has(file) or D3_SETS.has(file) or tribe_set_building(file) != ""


# [set, tribe] of a per-tribe model's material "<set>_t<k>_tribe", else [].
static func _tribe_set_material(mat_name: String) -> Array:
	if not mat_name.ends_with("_tribe"):
		return []
	var stem := mat_name.trim_suffix("_tribe")
	var i := stem.rfind("_t")
	if i < 0 or not stem.substr(i + 2).is_valid_int():
		return []
	var f := stem.substr(0, i)
	return [f, stem.substr(i + 2).to_int()] if is_tribe_set(f) else []


# The recolour data of tribe `t`'s model in the per-tribe set `file`: the set's
# tribe colours and mask, that model's own paint range. {} if missing.
func meshy_tribe_info(file: String, t: int) -> Dictionary:
	var j := meshy_building_info(file)
	var per: Array = j.get("per_tribe", [])
	if t < 0 or t >= per.size() or typeof(per[t]) != TYPE_DICTIONARY:
		return {}
	var out: Dictionary = (per[t] as Dictionary).duplicate()
	out["tribes"] = j.get("tribes", [])
	out["mask_lo"] = j.get("mask_lo", 0.04)
	out["mask_hi"] = j.get("mask_hi", 0.09)
	return out


# Tribe `t`'s own node of the per-tribe set `file` (glb `path`), its material
# in that tribe's colours. Cached as "<file>:<t>" beside the Meshy buildings;
# null when the set has no node for the tribe or the glb cannot be read.
func _tribe_node_mesh(file: String, path: String, t: int) -> ArrayMesh:
	var ck := "%s:%d%s" % [file, t, yard_suffix()]
	if _bld_meshy.has(ck):
		return _bld_meshy[ck]
	if not _loaded_files.has(path):
		_loaded_files[path] = true
		_load_file(path)
	var base: ArrayMesh = _meshes.get("%s@meshy:%d" % [file, t], null)
	if base == null:
		push_warning("Ascension Meshy per-tribe model missing: %s tribe %d" % [path, t])
	elif yard_look == "none":
		base = _floorless(base)    # no floor surface at all: no extra draw call
	_bld_meshy[ck] = base
	return base


# The cache-key suffix of the yard variant being drawn: "none" builds meshes
# WITHOUT the floor surface (the floor would be discarded anyway, and an unseen
# surface still costs a draw call per hut); "floor" / "dark" share the full mesh.
static func yard_suffix() -> String:
	return ":nf" if yard_look == "none" else ""


var _nofloor := {}      # full ArrayMesh -> the same without its floor surface


static func is_yard_surface(mesh: Mesh, si: int) -> bool:
	var m := mesh.surface_get_material(si)
	return m != null and m.has_meta(&"yard")


# `mesh` without its floor surface(s); `mesh` itself when it has none.
func _floorless(mesh: ArrayMesh) -> ArrayMesh:
	var has := false
	for si in range(mesh.get_surface_count()):
		has = has or is_yard_surface(mesh, si)
	if not has:
		return mesh
	if _nofloor.has(mesh):
		return _nofloor[mesh]
	var out := ArrayMesh.new()
	for si in range(mesh.get_surface_count()):
		if is_yard_surface(mesh, si):
			continue
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, mesh.surface_get_arrays(si))
		out.surface_set_material(out.get_surface_count() - 1, mesh.surface_get_material(si))
	out.custom_aabb = mesh.custom_aabb
	out.resource_name = mesh.resource_name
	_nofloor[mesh] = out
	return out


# --- The Meshy buildings, per tribe -------------------------------------------

# The building (a MESHY_BUILDINGS key) `model` is one of the four tribes' models
# of, else "".
static func meshy_building(model: String) -> String:
	if not model.begins_with("obj") or not model.substr(3).is_valid_int():
		return ""
	var i := model.substr(3).to_int()
	for b in MESHY_BUILDINGS:
		var first: int = MESHY_BUILDINGS[b]
		if i >= first and i < first + 4:
			return b
	return ""


# The tribe (0..3) of a Meshy building's model, else -1.
static func meshy_building_tribe(model: String) -> int:
	var b := meshy_building(model)
	if b == "":
		return -1
	return model.substr(3).to_int() - int(MESHY_BUILDINGS[b])


# Every original model a Meshy building replaces (28: seven buildings x four tribes).
static func meshy_building_models() -> Array:
	var out: Array = []
	for b in MESHY_BUILDINGS:
		for t in range(4):
			out.append("obj%03d" % (int(MESHY_BUILDINGS[b]) + t))
	return out


# The file name (<name>_meshy.glb's <name>) `model` draws under hut_model
# `choice` ("meshy"), "" if none: its building's per-tribe set.
static func meshy_building_file(model: String, _choice: String = "meshy") -> String:
	var b := meshy_building(model)
	return String(MESHY_TRIBE_SETS.get(b, ""))


static func meshy_building_glb(file: String) -> String:
	return MESHY_DIR + file + "_meshy.glb"


static func meshy_building_json(file: String) -> String:
	return MESHY_DIR + file + "_meshy.json"


# Every Meshy building file (the per-tribe sets).
static func meshy_building_files() -> Array:
	return MESHY_TRIBE_SETS.values()


# <file>_meshy.json (fit_meshy_buildings.py): the paint's mask and luma range,
# each tribe's {tile, dark, bright}, and the fit. {} if missing.
func meshy_building_info(file: String) -> Dictionary:
	if not _bld_meshy_info.has(file):
		var d = null
		if FileAccess.file_exists(meshy_building_json(file)):
			d = JSON.parse_string(FileAccess.get_file_as_string(meshy_building_json(file)))
		_bld_meshy_info[file] = d if typeof(d) == TYPE_DICTIONARY else {}
	return _bld_meshy_info[file]


# The Meshy building for `model` under hut_model `choice`: its tribe's own node
# of the building's set, in that tribe's colours. Null for a model with no Meshy
# building, or if the glb cannot be read.
#
# `original` and `keep` as meshy_prop_mesh: when the node's sidecar
# (ModelAnchors, `<glb>.anchors.json`) lists `flames`, the original's surfaces
# whose material is in `keep` (its ANIBL fire panels, ModelLoader.fire_materials)
# are appended, each torch MOVED from its original foot to the Meshy model's own
# post ("from" -> "at") - the firewarrior hut's gate torches. Every mesh returned
# is tagged with its node's anchors (ModelAnchors.tag).
func meshy_building_mesh(model: String, choice: String = "meshy", original: ArrayMesh = null,
		keep: Array = []) -> ArrayMesh:
	var t := meshy_building_tribe(model)
	if t < 0:
		return null
	var file := meshy_building_file(model, choice)
	var glb := meshy_building_glb(file)
	var base := _tribe_node_mesh(file, glb, t)
	if base == null:
		return null
	ModelAnchors.tag(base, glb, model)
	var flames := ModelAnchors.flames_of(glb, model)
	if flames.is_empty() or original == null or keep.is_empty():
		return base
	var ck := "%s:%d:flames%s" % [file, t, yard_suffix()]
	if _bld_meshy.has(ck):
		return _bld_meshy[ck]
	var out := ArrayMesh.new()
	for si in range(base.get_surface_count()):
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, base.surface_get_arrays(si))
		out.surface_set_material(si, base.surface_get_material(si))
	for si in range(original.get_surface_count()):
		var om: Material = original.surface_get_material(si)
		if keep.has(om):
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,
				moved_fire(original.surface_get_arrays(si), flames))
			out.surface_set_material(out.get_surface_count() - 1, om)
	out.custom_aabb = base.custom_aabb if base.custom_aabb.size != Vector3.ZERO \
		else out.get_aabb().grow(CURVE_CULL_MARGIN)
	ModelAnchors.tag(out, glb, model)
	_bld_meshy[ck] = out
	return out


# Fire-panel arrays with each TORCH moved: a triangle goes with the flame entry
# whose "from" foot is nearest its centre on x/z, translated by at - from (no
# scale: the panels keep the original's size and their per-drawn-frame slide).
static func moved_fire(arrays: Array, flames: Array) -> Array:
	var out := arrays.duplicate()
	var vs: PackedVector3Array = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
	var idx = arrays[Mesh.ARRAY_INDEX]
	var tri_of_vertex := {}
	var n: int = (idx as PackedInt32Array).size() if idx != null else vs.size()
	for i in range(0, n, 3):
		var a: int = idx[i] if idx != null else i
		var b: int = idx[i + 1] if idx != null else i + 1
		var c: int = idx[i + 2] if idx != null else i + 2
		var ctr := (vs[a] + vs[b] + vs[c]) / 3.0
		var best := 0
		var bd := INF
		for k in range(flames.size()):
			var f: Vector3 = flames[k][0]
			var d := Vector2(ctr.x - f.x, ctr.z - f.z).length()
			if d < bd:
				bd = d
				best = k
		for v in [a, b, c]:
			tri_of_vertex[v] = best
	var moved: PackedVector3Array = vs.duplicate()
	for v in tri_of_vertex:
		var fl: Array = flames[tri_of_vertex[v]]
		moved[v] = vs[v] + ((fl[1] as Vector3) - (fl[0] as Vector3))
	out[Mesh.ARRAY_VERTEX] = moved
	return out


# Every Meshy building mesh loaded so far for `model`, without loading.
func cached_meshy_buildings(model: String) -> Array:
	var t := meshy_building_tribe(model)
	var out: Array = []
	if t < 0:
		return out
	for f in meshy_building_files():
		for ck in ["%s:%d" % [f, t], "%s:%d:flames" % [f, t], "%s:%d:nf" % [f, t],
				"%s:%d:flames:nf" % [f, t]]:
			var m = _bld_meshy.get(ck, null)
			if m != null and not out.has(m):
				out.append(m)
	return out


# The recolour data of a "<file>_tribe" material of a Meshy building, else {}.
func _meshy_building_info_for_material(mat_name: String) -> Dictionary:
	if not mat_name.ends_with("_tribe"):
		return {}
	var ts := _tribe_set_material(mat_name)
	if ts.size() == 2:
		return meshy_tribe_info(String(ts[0]), int(ts[1]))
	var file := mat_name.trim_suffix("_tribe")
	if meshy_prop_files().has(file):
		return meshy_prop_info(file)
	return {}


# --- The Meshy buildings' construction and damage STAGES -----------------------
#
# A Meshy building under construction, hit, burnt, dismantled or repaired is
# drawn at a STAGE, 0..3 (4 = finished). The engine draws both a site and a
# damaged building through one set of per-face masks (docs/formats/models.md
# "FACS +59"); a Meshy model has none, so tools/blender/
# make_meshy_building_stages.py builds <file>_meshy_stages.glb beside each
# building: nodes c0..c3 (construction: the model cut at a rising height inside
# a pole scaffold) and d0..d3 (damage: a jagged cut, roof holes, char, rubble),
# 0 the least standing. The glb has NO images: its "<file>_tribe" material is
# the finished mesh's own (albedo, tribe recolour, normal map) and
# "<file>_wood" the same albedo without the normal map (the scaffold, logs and
# rubble sample texels of the building's own atlas), both compiled with
# ASC_DAMAGED (no culling, a broken wall's inside drawn dark). One mesh per
# file, tribe, kind and stage; built on first use.
const STAGE_KINDS := ["c", "d"]
var _stage_raw := {}     # file -> {"c0": [[arrays, material name], ...], ...} ({} if missing)
var _stage_mesh := {}    # "file:tribe:kind<stage>" -> ArrayMesh (null if unavailable)
var _stage_mat := {}     # "file:tribe:tribe|wood" -> ShaderMaterial


static func meshy_stages_glb(file: String) -> String:
	return MESHY_DIR + file + "_meshy_stages.glb"


# The stage file `model` draws under the Meshy choice `choice`, "" if it has no
# Meshy model. A per-tribe set's stages are one file per tribe, "<set>_t<k>".
static func meshy_stage_file(model: String, choice: String = "meshy") -> String:
	if meshy_building(model) != "":
		var f := meshy_building_file(model, choice)
		return "%s_t%d" % [f, meshy_building_tribe(model)]
	if design_on(model, choice):
		return "%s_t%d" % [design_file(model), dwelling_tribe(model)]
	return ""


# Every stage file (each per-tribe building model's and each dwelling's).
static func meshy_stage_files() -> Array:
	var out: Array = []
	for f in meshy_building_files():
		for t in range(4):
			out.append("%s_t%d" % [f, t])
	for ds in DESIGN_SETS:
		for sf in ds:
			for t in DESIGN_READY:
				if not DESIGN_PENDING.has("obj%03d" % (DWELLING_FIRST + 12 * DESIGN_SETS.find(ds) + 3 * t + ds.find(sf))):
					out.append("%s_t%d" % [sf, t])
	return out


func _meshy_finished(model: String, choice: String) -> ArrayMesh:
	if meshy_building(model) != "":
		return meshy_building_mesh(model, choice)
	if hut_meshy_any(model):
		return hut_meshy_mesh(model, choice)
	return null


func _stage_nodes(file: String) -> Dictionary:
	if _stage_raw.has(file):
		return _stage_raw[file]
	var out := {}
	_stage_raw[file] = out
	var path := meshy_stages_glb(file)
	if not FileAccess.file_exists(path):
		push_warning("Ascension Meshy stages missing: " + path)
		return out
	var t0 := Time.get_ticks_usec()
	var doc := GLTFDocument.new()
	var st := _gltf_state()
	if doc.append_from_file(path, st) != OK:
		return out
	var root: Node = doc.generate_scene(st)
	if root == null:
		return out
	for n in root.find_children("*", "", true, false):
		var nm := String(n.name)
		if nm.length() != 2 or not STAGE_KINDS.has(nm.substr(0, 1)):
			continue
		var src: Mesh = null
		if n is MeshInstance3D:
			src = (n as MeshInstance3D).mesh
		elif n is ImporterMeshInstance3D:
			var im: ImporterMesh = (n as ImporterMeshInstance3D).mesh
			src = im.get_mesh() if im != null else null
		if src == null:
			continue
		var xf := (n as Node3D).transform
		var surfs: Array = []
		for si in range(src.get_surface_count()):
			var arr: Array = src.surface_get_arrays(si)
			if xf != Transform3D.IDENTITY:
				var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
				var ns: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
				for i in range(vs.size()):
					vs[i] = xf * vs[i]
					if i < ns.size():
						ns[i] = (xf.basis * ns[i]).normalized()
				arr[Mesh.ARRAY_VERTEX] = vs
				arr[Mesh.ARRAY_NORMAL] = ns
			arr[Mesh.ARRAY_TANGENT] = null
			var m := src.surface_get_material(si)
			surfs.append([arr, String(m.resource_name) if m != null else ""])
		out[nm] = surfs
	root.free()
	print("ASCENSION_LOAD %s stages=%d ms=%.0f" % [path.get_file(), out.size(),
		(Time.get_ticks_usec() - t0) / 1000.0])
	return out


# The stage material of `file` for tribe `t`, derived from the finished mesh's
# own: "tribe" keeps its normal map, "wood" drops it; both ASC_DAMAGED.
func _stage_material(file: String, t: int, finished: ArrayMesh, wood: bool) -> ShaderMaterial:
	var ck := "%s:%d:%s" % [file, t, "wood" if wood else "tribe"]
	if _stage_mat.has(ck):
		return _stage_mat[ck]
	var base := finished.surface_get_material(0) as ShaderMaterial
	var sm: ShaderMaterial = base.duplicate() if base != null else ShaderMaterial.new()
	var nm := base != null and base.get_shader_parameter("normal_tex") != null
	var defs: Array = []
	if nm and not wood:
		defs.append("ASC_NORMAL_MAP")
	defs.append_array(["ASC_TRIBE_PANEL", "ASC_DAMAGED"])
	if _shader == null:
		_shader = load(SHADER_PATH)
	sm.shader = _variant_shader(defs)
	if wood:
		sm.set_shader_parameter("normal_tex", null)
	sm.set_meta(&"meshy_stage", true)
	if base != null and base.has_meta(&"crest_key"):
		sm.set_meta(&"crest_key", base.get_meta(&"crest_key"))
		sm.set_meta(&"crest_plain", base.get_meta(&"crest_plain"))
		_show_crest(sm)
	_materials.append(sm)
	_stage_mat[ck] = sm
	return sm


# The materials a shattered Meshy building's debris chunks draw with
# (render/AscensionDebris.gd): [tribe, wood] - the building's own stage
# materials, so a chunk has its tribe colours, normal map and lighting, and is
# two-sided with dark insides (ASC_DAMAGED) where a cut leaves a shell open.
# [] if `model` draws no Meshy model under `choice`.
func debris_materials(model: String, choice: String) -> Array:
	var file := meshy_stage_file(model, choice)
	if file == "":
		return []
	var t := meshy_building_tribe(model) if meshy_building(model) != "" else dwelling_tribe(model)
	var finished := _meshy_finished(model, choice)
	if finished == null:
		return []
	return [_stage_material(file, t, finished, false), _stage_material(file, t, finished, true)]


# The materials one fall of `model` draws with (render/BuildingCollapse.gd), by
# surface name: debris_materials' own two and the yard floor's, made to replay the
# movement `table`. Built once per `key` and kept, as every material here is.
var _collapse_mats := {}


func collapse_materials(model: String, choice: String, key: String, table: Image,
		ground: Texture2D) -> Dictionary:
	if _collapse_mats.has(key):
		return _collapse_mats[key]
	var two := debris_materials(model, choice)
	if two.is_empty():
		return {}
	var tab := ImageTexture.create_from_image(table)
	var out := {}
	for e in [["tribe", two[0]], ["wood", two[1]], ["yard", yard_material(two[0])]]:
		var sm: ShaderMaterial = (e[1] as ShaderMaterial).duplicate()
		sm.shader = _with_define(sm.shader, "ASC_COLLAPSE")
		sm.set_shader_parameter("collapse_tab", tab)
		sm.set_shader_parameter("collapse_ground", ground)
		_materials.append(sm)
		if e[0] == "yard":
			_yard_mats.append(sm)
		out[e[0]] = sm
	out["cap"] = out["wood"]
	_collapse_mats[key] = out
	return out


# The Meshy `kind` ("c" construction / "d" damage) stage `stage` (0..3) of
# `model` under the Meshy choice `choice`, in the tribe's colours. Null if the
# model has no Meshy model, or its finished or stage glb cannot be read.
func meshy_stage_mesh(model: String, choice: String, kind: String, stage: int) -> ArrayMesh:
	var file := meshy_stage_file(model, choice)
	if file == "" or not STAGE_KINDS.has(kind):
		return null
	var t := meshy_building_tribe(model) if meshy_building(model) != "" else dwelling_tribe(model)
	var node := "%s%d" % [kind, clampi(stage, 0, 3)]
	var ck := "%s:%d:%s%s" % [file, t, node, yard_suffix()]
	if _stage_mesh.has(ck):
		return _stage_mesh[ck]
	var finished := _meshy_finished(model, choice)
	var raw := _stage_nodes(file)
	var out: ArrayMesh = null
	if finished != null and raw.has(node):
		out = ArrayMesh.new()
		for s in raw[node]:
			if yard_look == "none" and String(s[1]).ends_with("_yard"):
				continue         # the floor is not built at all
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, s[0])
			if String(s[1]).ends_with("_yard"):
				# the floor's primitive: the stage's tribe material, yard variant
				out.surface_set_material(out.get_surface_count() - 1,
					yard_material(_stage_material(file, t, finished, false)))
				continue
			out.surface_set_material(out.get_surface_count() - 1,
				_stage_material(file, t, finished, String(s[1]).ends_with("_wood")))
		out.custom_aabb = out.get_aabb().grow(CURVE_CULL_MARGIN)
		out.resource_name = "%s_meshy_stages:%s:t%d" % [file, node, t]
	_stage_mesh[ck] = out
	return out


# Is `mesh` one of the Meshy stage meshes built so far?
func is_meshy_stage(mesh: Mesh) -> bool:
	return mesh != null and _stage_mesh.values().has(mesh)


# --- The Meshy props -----------------------------------------------------------
#
# Eleven static props fitted from Meshy models by tools/blender/fit_meshy_props.py
# (the eleventh, the obelisk, is a morph monument: MONUMENT_VARIANTS). One glb
# per prop, <file>_meshy.glb, one node per original model it replaces. Each
# model swaps on its own look key, drawing the Meshy prop when the key's value
# begins with "meshy":
#   hut_model      - the Guard Post's log fire, obj000 (engine 7): the Meshy
#                    bonfire (a log teepee on a stone ring) or the banner post,
#                    and the campfire obj012 (engine 5, the scenery Fire): a
#                    log teepee on a stone ring. The ORIGINAL's fire panels are
#                    kept on both (meshy_prop_mesh's `keep`), placed by the
#                    glb's json "fire_place". The burning-building flames
#                    (BuildingFire, obj012 too) are not swapped: they draw the
#                    original's panels or the building_fire_vfx look.
#   boat_model     - the boat obj181, per owner
#   balloon_model  - the balloon obj182, per owner
#   monument_model - the gargoyle obj019, the magic gate obj078..080, the
#                    prison obj094, the stone pillars obj075..077 and the hut
#                    dressing obj089 (store hut), obj090 (windmill, its sails
#                    turned by the shader: ASC_SPIN) and obj091 (Nodding Donkey)
# The tribe-owned ones (Guard Post, boat, balloon) carry a "<file>_tribe"
# material whose blue paint ASC_TRIBE_PANEL recolours per owner, as the Meshy
# buildings do; the rest have no owner.
const MESHY_PROPS := {
	"obj000": ["guardpost", "hut_model"],
	"obj012": ["campfire", "hut_model"],
	"obj181": ["boat", "boat_model"],
	"obj182": ["balloon", "balloon_model"],
	"obj019": ["gargoyle", "monument_model"],
	"obj078": ["magicgate", "monument_model"],
	"obj079": ["magicgate", "monument_model"],
	"obj080": ["magicgate", "monument_model"],
	"obj094": ["prison", "monument_model"],
	"obj075": ["pillars", "monument_model"],
	"obj076": ["pillars", "monument_model"],
	"obj077": ["pillars", "monument_model"],
	"obj089": ["storehut", "monument_model"],
	"obj090": ["windmill", "monument_model"],
	"obj091": ["donkey", "monument_model"],
}
const MESHY_PROP_TRIBE := ["guardpost", "boat_v2", "balloon_v3"]
# A prop with more than one Meshy model: the look key that picks it and the
# file per value, the DEFAULT first (what meshy_prop(model) names). The Guard
# Post: Settings.guardpost_model ("original" draws the decoded model); the
# boat: boat_model ("meshy": boat_v2) and the balloon: balloon_model ("meshy":
# balloon_v3), each on its own key.
const MESHY_PROP_VARIANTS := {
	"obj000": {"key": "guardpost_model", "files": {"fire": "guardpost_bonfire", "fire_low": "guardpost_bonfire",
		"banner": "guardpost"}},
	"obj181": {"key": "boat_model", "files": {"meshy": "boat_v2"}},
	"obj182": {"key": "balloon_model", "files": {"meshy": "balloon_v3"}},
}
var _prop_meshy := {}        # "<model>:<owner>" -> ArrayMesh (null if the glb is missing)
var _prop_meshy_info := {}   # file -> its json ({} if missing)


# The Meshy prop file `model` draws for `variant` (a MESHY_PROP_VARIANTS value;
# "" or an unknown one = the default).
static func meshy_prop(model: String, variant: String = "") -> String:
	if MESHY_PROP_VARIANTS.has(model):
		var files: Dictionary = MESHY_PROP_VARIANTS[model]["files"]
		return String(files.get(variant, files.values()[0]))
	return String(MESHY_PROPS[model][0]) if MESHY_PROPS.has(model) else ""


# Every Meshy file `model` can draw.
static func meshy_prop_variant_files(model: String) -> Array:
	if MESHY_PROP_VARIANTS.has(model):
		var u: Array = []
		for f in (MESHY_PROP_VARIANTS[model]["files"] as Dictionary).values():
			if not u.has(f):
				u.append(f)
		return u
	return [meshy_prop(model)] if MESHY_PROPS.has(model) else []


# The variant `settings` picks for `model` (its MESHY_PROP_VARIANTS key's
# value), "" for a prop with one model.
static func meshy_prop_variant(model: String, settings) -> String:
	if not MESHY_PROP_VARIANTS.has(model) or settings == null:
		return ""
	return str(settings.get(String(MESHY_PROP_VARIANTS[model]["key"])))


static func meshy_prop_key(model: String) -> String:
	return String(MESHY_PROPS[model][1]) if MESHY_PROPS.has(model) else ""


static func meshy_prop_models() -> Array:
	return MESHY_PROPS.keys()


static func meshy_prop_files() -> Array:
	var out: Array = []
	for m in MESHY_PROPS:
		for f in meshy_prop_variant_files(m):
			if not out.has(f):
				out.append(f)
	return out


static func meshy_prop_glb(file: String) -> String:
	return MESHY_DIR + file + "_meshy.glb"


static func meshy_prop_json(file: String) -> String:
	return MESHY_DIR + file + "_meshy.json"


# Whether `model` swaps to its Meshy prop under the look value `choice`.
static func meshy_prop_on(model: String, choice: String) -> bool:
	return MESHY_PROPS.has(model) and choice.begins_with("meshy")


func meshy_prop_info(file: String) -> Dictionary:
	if not _prop_meshy_info.has(file):
		var d = null
		if FileAccess.file_exists(meshy_prop_json(file)):
			d = JSON.parse_string(FileAccess.get_file_as_string(meshy_prop_json(file)))
		_prop_meshy_info[file] = d if typeof(d) == TYPE_DICTIONARY else {}
	return _prop_meshy_info[file]


# The Meshy prop for `model`, `owner`'s colours on a tribe prop's paint (owner is
# ignored on the others). `original` and `keep`: surfaces of the game's own mesh
# of the model whose material is in `keep` are appended verbatim - the Guard
# Post's fire panels (ModelLoader.fire_materials), so the flames still burn and
# animate on the pit. Null when the model has no Meshy prop or the glb is missing.
func meshy_prop_mesh(model: String, owner: int = 0, original: ArrayMesh = null,
		keep: Array = [], variant: String = "") -> ArrayMesh:
	var file := meshy_prop(model, variant)
	if file == "":
		return null
	var t := clampi(owner, 0, 3) if MESHY_PROP_TRIBE.has(file) else 0
	var ck := "%s:%s:%s:%d" % [model, file, variant, t]
	if _prop_meshy.has(ck):
		return _prop_meshy[ck]
	var path := meshy_prop_glb(file)
	if not _loaded_files.has(path):
		_loaded_files[path] = true
		_load_file(path)
	var base: ArrayMesh = _meshes.get(model + "@prop@" + file, null)
	var out: ArrayMesh = null
	if base == null:
		push_warning("Ascension Meshy prop missing: %s node %s" % [path, model])
	else:
		out = ArrayMesh.new()
		for si in range(base.get_surface_count()):
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, base.surface_get_arrays(si))
			var m := base.surface_get_material(si) as ShaderMaterial
			var tm: ShaderMaterial = m
			if m != null and t != 0:
				tm = m.duplicate()
				_set_tribe_params(tm, t, meshy_prop_info(file))
				_materials.append(tm)
			out.surface_set_material(si, tm)
		if original != null:
			for si in range(original.get_surface_count()):
				var om: Material = original.surface_get_material(si)
				if keep.has(om):
					out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,
						_placed_fire(original.surface_get_arrays(si), meshy_prop_info(file), variant))
					out.surface_set_material(out.get_surface_count() - 1, om)
		out.custom_aabb = out.get_aabb().grow(CURVE_CULL_MARGIN)
		ModelAnchors.tag(out, path, model)
	_prop_meshy[ck] = out
	return out


# The original's fire panels as a Meshy prop draws them: moved and scaled
# uniformly about their foot (the model's origin on x/z, y = 0) by the glb's json
# "fire_place" (tools/blender/fit_meshy_props.py FIRE_PLACE), the entry named
# `variant` or else "fire". Untouched when the json has none.
static func _placed_fire(arrays: Array, info: Dictionary, variant: String) -> Array:
	var fp: Dictionary = info.get("fire_place", {})
	if fp.is_empty():
		return arrays
	var pl: Dictionary = fp.get(variant, fp.get("fire", {}))
	if pl.is_empty():
		return arrays
	var k := float(pl.get("scale", 1.0))
	var dy := float(pl.get("y", 0.0))
	var out := arrays.duplicate()
	var vs: PackedVector3Array = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
	for i in range(vs.size()):
		var v := vs[i]
		vs[i] = Vector3(v.x * k, v.y * k + dy, v.z * k)
	out[Mesh.ARRAY_VERTEX] = vs
	return out


# Every Meshy prop mesh loaded so far for `model` (all files, variants and owners), without loading.
func cached_meshy_props(model: String) -> Array:
	var out: Array = []
	for ck in _prop_meshy:
		if String(ck).begins_with(model + ":") and _prop_meshy[ck] != null and not out.has(_prop_meshy[ck]):
			out.append(_prop_meshy[ck])
	return out


# The windmill's spin (fit_meshy_props.py "spin"): the hub, the axis and the rate.
func _set_spin_params(sm: ShaderMaterial, info: Dictionary) -> void:
	var sp: Dictionary = info.get("spin", {})
	if sp.is_empty():
		return
	var c: Array = sp["centre"]
	var a: Array = sp["axis"]
	sm.set_shader_parameter("spin_centre", Vector3(c[0], c[1], c[2]))
	sm.set_shader_parameter("spin_axis", Vector3(a[0], a[1], a[2]).normalized())
	sm.set_shader_parameter("spin_rate", TAU * float(sp["turns_per_s"]))


# THE MONUMENT MESH: the glb's carved model with its keyframes as RELATIVE blend
# shapes named exactly as ModelLoader names the original's (so the animators
# find them), plus every surface of `original` (the game's own morph mesh of
# the same base, frames and size) whose material is in `keep` - the Vault's
# FIRE PANELS (PolyDrawMode 0x20, ANIBL block 92), with their fire material,
# ANIBL UV slide and morph untouched. Null if the glb lacks the model.
# `variant` picks the glb (monument_glb): "ascension" (MONUMENTS_GLB) or one of
# MONUMENT_VARIANTS; null when that variant has no such model.
func monument_mesh(model: String, original: ArrayMesh, keep: Array,
		variant: String = "ascension") -> ArrayMesh:
	variant = _resolve_variant(model, variant)
	var key := _monument_key(model, variant)
	if _monument_cache.has(key):
		return _monument_cache[key]
	var path := monument_glb(model, variant)
	if path == "":
		return null
	if not _loaded_files.has(path):
		_loaded_files[path] = true
		_load_file(path)
	var out: ArrayMesh = null
	if _raw.has(key):
		out = _build_monument(model, _raw[key][0], _raw[key][1], original, keep, fire_remap(path))
	if out == null:
		push_warning("Ascension monument %s missing from %s" % [model, path])
	_monument_cache[key] = out
	return out


# The fire panels shipped beside a monument glb (FIRE_REMAP_SUFFIX):
# [[from: PackedVector3Array(4), to: PackedVector3Array(4), two_sided,
# closed: PackedVector3Array(4) or empty], ...],
# or [] when there is none.
static func fire_remap(glb_path: String) -> Array:
	var p := glb_path.get_basename() + FIRE_REMAP_SUFFIX
	if not FileAccess.file_exists(p):
		return []
	var d = JSON.parse_string(FileAccess.get_file_as_string(p))
	var out: Array = []
	if d is Dictionary and d.get("panels") is Array:
		for e in d["panels"]:
			var f := PackedVector3Array()
			var t := PackedVector3Array()
			var cl := PackedVector3Array()
			for k in range(4):
				f.append(Vector3(e["from"][k][0], e["from"][k][1], e["from"][k][2]))
				t.append(Vector3(e["to"][k][0], e["to"][k][1], e["to"][k][2]))
				if e.has("closed"):
					cl.append(Vector3(e["closed"][k][0], e["closed"][k][1], e["closed"][k][2]))
			out.append([f, t, bool(e.get("two_sided", false)), cl])
	return out


# Clone fire panels out of one kept surface: for each entry, every triangle
# whose three vertices are corners of its "from" panel is emitted with each
# vertex moved to that corner's "to" (and again reversed when two-sided),
# every other per-vertex attribute and blend-shape delta copied from the
# source vertex, normals set to the new face's. Returns [arrays, shapes], or
# [] when no triangle matched.
static func clone_fire_panels(arr: Array, shapes: Array, panels: Array, closed_shape: int = -1) -> Array:
	var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var n := vs.size()
	var ix = arr[Mesh.ARRAY_INDEX]
	var tris := PackedInt32Array()
	if ix != null and (ix as PackedInt32Array).size() > 0:
		tris = ix
	else:
		for i in range(n):
			tris.append(i)
	# per-vertex slots (packed arrays are values in GDScript, so build plain
	# Arrays and convert once at the end)
	var slots: Array = []   # [slot, stride]
	var lists := {}
	for k in range(Mesh.ARRAY_MAX):
		if k == Mesh.ARRAY_INDEX or arr[k] == null:
			continue
		var sz: int = arr[k].size()
		if sz > 0 and sz % n == 0:
			slots.append([k, sz / n])
			lists[k] = []
	var shape_lists: Array = []
	for sh in shapes:
		var d := {}
		for k in range(Mesh.ARRAY_MAX):
			if k != Mesh.ARRAY_INDEX and sh[k] != null and sh[k].size() == n:
				d[k] = []
		shape_lists.append(d)
	var emitted := 0
	for pnl in panels:
		var f: PackedVector3Array = pnl[0]
		var t: PackedVector3Array = pnl[1]
		var nrm := (t[1] - t[0]).cross(t[2] - t[0]).normalized()
		for ti in range(0, tris.size(), 3):
			var corner := [-1, -1, -1]
			for j in range(3):
				for c in range(4):
					if vs[tris[ti + j]].distance_to(f[c]) < 2e-3:
						corner[j] = c
						break
			if corner.has(-1):
				continue
			var sides := [[0, 1, 2]]
			if pnl[2]:
				sides.append([0, 2, 1])
			for si in range(sides.size()):
				for j in sides[si]:
					var src: int = tris[ti + j]
					for sl in slots:
						var k: int = sl[0]
						if k == Mesh.ARRAY_VERTEX:
							lists[k].append(t[corner[j]])
						elif k == Mesh.ARRAY_NORMAL:
							lists[k].append(nrm if si == 0 else -nrm)
						else:
							for q in range(sl[1]):
								lists[k].append(arr[k][src * sl[1] + q])
					for s in range(shapes.size()):
						for k in shape_lists[s]:
							var dv = shapes[s][k][src]
							if s == closed_shape and k == Mesh.ARRAY_VERTEX and pnl.size() > 3 \
									and pnl[3].size() == 4:
								dv += pnl[3][corner[j]] - t[corner[j]]
							shape_lists[s][k].append(dv)
				emitted += 1
	if emitted == 0:
		return []
	var out: Array = []
	out.resize(Mesh.ARRAY_MAX)
	for sl in slots:
		out[sl[0]] = type_convert(lists[sl[0]], typeof(arr[sl[0]]))
	var out_shapes: Array = []
	for s in range(shapes.size()):
		var o: Array = []
		o.resize(Mesh.ARRAY_MAX)
		for k in shape_lists[s]:
			o[k] = type_convert(shape_lists[s][k], typeof(shapes[s][k]))
		out_shapes.append(o)
	return [out, out_shapes]


# The keyframe names of a morph model this file can replace (a monument or a
# creature), [] for any other.
static func morph_frames(model: String) -> Array:
	if MONUMENTS.has(model):
		return MONUMENTS[model]
	return CREATURES.get(model, [])


static func is_creature(model: String) -> bool:
	return CREATURES.has(model)


# The glb a creature `variant` of `model` comes from ("" for none).
static func creature_glb(model: String, variant: String) -> String:
	return String(CREATURE_VARIANTS.get(variant, {}).get(model, ""))


# aod_meshy.json (fit_meshy_creatures.py): the blue scales' mask and luma
# range and each tribe's {tile, dark, bright}. {} if missing.
func aod_meshy_info() -> Dictionary:
	if _aod_meshy_info == null:
		_aod_meshy_info = {}
		if FileAccess.file_exists(AOD_MESHY_JSON):
			var d = JSON.parse_string(FileAccess.get_file_as_string(AOD_MESHY_JSON))
			if typeof(d) == TYPE_DICTIONARY:
				_aod_meshy_info = d
	return _aod_meshy_info


# THE CREATURE MESH for `model` (a CREATURES base) in `variant`, for `owner`:
# the glb's morph mesh built as a monument's (named relative blend shapes, the
# original's keyframe order), and for an owner other than 0 a copy sharing its
# vertex data whose "*_tribe" materials take that tribe's colours. Null when
# the variant has no such model or its glb cannot be read. `original` is the
# game's own morph mesh of the same base (nothing of it is kept).
func creature_mesh(model: String, original: ArrayMesh, owner: int = 0,
		variant: String = "meshy") -> ArrayMesh:
	var path := creature_glb(model, variant)
	if path == "":
		return null
	var key := _monument_key(model, variant)
	var base: ArrayMesh = null
	if _monument_cache.has(key):
		base = _monument_cache[key]
	else:
		if not _loaded_files.has(path):
			_loaded_files[path] = true
			_load_file(path)
		if _raw.has(key):
			base = _build_monument(model, _raw[key][0], _raw[key][1], original, [])
		if base != null:
			# single-sheet wings: drawn from both sides (ASC_TWO_SIDED)
			for si in range(base.get_surface_count()):
				var sm := base.surface_get_material(si) as ShaderMaterial
				if sm != null and not sm.has_meta(&"two_sided"):
					var defs := ["ASC_TRIBE_PANEL"] if sm.has_meta(&"tribe_owner") else []
					defs.append("ASC_TWO_SIDED")
					sm.shader = _variant_shader(defs)
					sm.set_meta(&"two_sided", true)
		if base == null:
			push_warning("Ascension creature %s missing from %s" % [model, path])
		_monument_cache[key] = base
	var o := clampi(owner, 0, 3)
	if base == null or o == 0 or not _has_tribe_material(base):
		return base       # the eagle: one mesh for every owner
	var ck := "%s#%d" % [key, o]
	if _creature_owner.has(ck):
		return _creature_owner[ck]
	var out := ArrayMesh.new()
	out.blend_shape_mode = base.blend_shape_mode
	for i in range(base.get_blend_shape_count()):
		out.add_blend_shape(base.get_blend_shape_name(i))
	for si in range(base.get_surface_count()):
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, base.surface_get_arrays(si),
			base.surface_get_blend_shape_arrays(si))
		var m := base.surface_get_material(si) as ShaderMaterial
		var tm: ShaderMaterial = m
		if m != null and m.has_meta(&"tribe_owner"):
			tm = m.duplicate()
			_set_tribe_params(tm, o, aod_meshy_info())
			_materials.append(tm)
		out.surface_set_material(si, tm)
	out.custom_aabb = base.custom_aabb
	_creature_owner[ck] = out
	return out


# The cached creature mesh, without building it.
func cached_creature(model: String, owner: int = 0, variant: String = "meshy") -> ArrayMesh:
	var key := _monument_key(model, variant)
	var base: ArrayMesh = _monument_cache.get(key, null)
	if clampi(owner, 0, 3) == 0 or base == null or not _has_tribe_material(base):
		return base
	return _creature_owner.get("%s#%d" % [key, clampi(owner, 0, 3)], null)


static func _has_tribe_material(mesh: ArrayMesh) -> bool:
	for si in range(mesh.get_surface_count()):
		var m := mesh.surface_get_material(si)
		if m != null and m.has_meta(&"tribe_owner"):
			return true
	return false


# The cached monument mesh, without building it.
func cached_monument(model: String, variant: String = "ascension") -> ArrayMesh:
	variant = _resolve_variant(model, variant)
	return _monument_cache.get(_monument_key(model, variant), null)


func _build_monument(model: String, src: Mesh, xf: Transform3D, original: ArrayMesh,
		keep: Array, remap: Array = []) -> ArrayMesh:
	var names: Array = morph_frames(model)
	var am := src as ArrayMesh
	if am == null or am.get_blend_shape_count() != names.size():
		push_warning("Ascension monument %s: %d morph targets, want %d" % [model,
			am.get_blend_shape_count() if am != null else -1, names.size()])
		return null
	# glTF targets arrive in file order; map them by name when the importer
	# kept the names, else by order (the exporter writes them in key order).
	var order: Array = []
	for n in names:
		var k := -1
		for i in range(am.get_blend_shape_count()):
			if String(am.get_blend_shape_name(i)) == String(n):
				k = i
		order.append(k)
	if order.has(-1):
		order = range(names.size())
	var absolute := am.blend_shape_mode == Mesh.BLEND_SHAPE_MODE_NORMALIZED
	var out := ArrayMesh.new()
	out.blend_shape_mode = Mesh.BLEND_SHAPE_MODE_RELATIVE
	for n in names:
		out.add_blend_shape(StringName(n))
	for si in range(am.get_surface_count()):
		var arr: Array = am.surface_get_arrays(si)
		var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var ns: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
		var bsa: Array = am.surface_get_blend_shape_arrays(si)
		var shapes: Array = []
		for k in order:
			var tv: PackedVector3Array = (bsa[k] as Array)[Mesh.ARRAY_VERTEX]
			var d := PackedVector3Array()
			d.resize(vs.size())
			var z := PackedVector3Array()
			z.resize(vs.size())
			for i in range(vs.size()):
				# NORMALIZED targets are absolute positions, RELATIVE ones deltas
				d[i] = (xf.basis * (tv[i] - vs[i])) if absolute else (xf.basis * tv[i])
			var sh := []
			sh.resize(Mesh.ARRAY_MAX)
			sh[Mesh.ARRAY_VERTEX] = d
			sh[Mesh.ARRAY_NORMAL] = z   # as ModelLoader: a morph keeps its normals
			shapes.append(sh)
		if xf != Transform3D.IDENTITY:
			for i in range(vs.size()):
				vs[i] = xf * vs[i]
				if i < ns.size():
					ns[i] = (xf.basis * ns[i]).normalized()
			arr[Mesh.ARRAY_VERTEX] = vs
			arr[Mesh.ARRAY_NORMAL] = ns
		arr[Mesh.ARRAY_TANGENT] = null
		var sink: float = float(MONUMENT_SINK.get(model, 0.0))
		if sink != 0.0:
			# Base vertices only: the morph targets are RELATIVE deltas, so a
			# uniform shift of the base grounds the plinth in every nod frame.
			var sv: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			for i in range(sv.size()):
				sv[i].y -= sink
			arr[Mesh.ARRAY_VERTEX] = sv
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, shapes)
		out.surface_set_material(out.get_surface_count() - 1,
			_material_from(am.surface_get_material(si)))
	# the original's kept surfaces (the fire panels), verbatim
	if original != null and original.get_blend_shape_count() == names.size():
		for si in range(original.get_surface_count()):
			var m: Material = original.surface_get_material(si)
			if not keep.has(m):
				continue
			var arr: Array = original.surface_get_arrays(si)
			var shp: Array = original.surface_get_blend_shape_arrays(si)
			if not remap.is_empty():
				var cl := clone_fire_panels(arr, shp, remap, names.size() - 1)
				if cl.is_empty():
					push_warning("Ascension monument %s: no fire panel matched its _fire.json" % model)
					continue
				arr = cl[0]
				shp = cl[1]
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, shp)
			out.surface_set_material(out.get_surface_count() - 1, m)
	out.custom_aabb = out.get_aabb().grow(CURVE_CULL_MARGIN)
	print("ASCENSION_MONUMENT %s surfaces=%d shapes=%d absolute_targets=%s" % [model,
		out.get_surface_count(), out.get_blend_shape_count(), str(absolute)])
	return out


# Settings.wind: sway for the tree materials (the ones with TREE_DIM_K), 0 = still.
static func set_wind(mat: Material, k: float) -> void:
	var sm := mat as ShaderMaterial
	if sm == null or sm.get_shader_parameter("asc_dim_k") != TREE_DIM_K:
		return
	if sm.get_shader_parameter("asc_wind") != k:
		sm.set_shader_parameter("asc_wind", k)
