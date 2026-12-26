extends RefCounted
#
# LEVEL PREVIEW BUILDER - lays a level out as plain 3D nodes with the game's own
# builders, WITHOUT Main: so the Godot editor's 3D viewport (tools/LevelPreview.gd
# is the @tool node that calls this) and the screenshot harness
# (tools/level_preview_shot.gd) show the same thing from the same code.
#
# What it reuses, not re-derives:
#   sim/World.gd + sim/LevelHeader.gd + sim/LevelObjects.gd  the level, its theme, its objects
#   render/GlobeMesh.gd + ChunkBuilder.gd                    the flat-world terrain chunks
#   render/TerrainMaterial.gd                                the ground shader and its textures
#   render/ModelLoader.gd + ModelIds.gd                      the faithful models
#   render/LevelDress.gd                                     the Ascension mesh choice and the
#                                                            building seat/basis (Main calls it too)
#   render/UnitSprite.gd                                     the people, as the game's own sprites
#
# What it leaves out (the game draws them; a still preview does not need to):
# the sim (nobody walks, builds or fights), fire / smoke / wobble effects, the
# Vault's and stone heads' morph animation (the base mesh stands), sprite scenery
# (plants, wood piles), the sky backdrop art (a plain day sky stands in), fog of
# war, water motion, and the Ascension ground-look passes that live in Main's
# `_apply_ground_look` (cavity, wear, scatter, scars).
#
# NOT a class_name script: `class_name` does not resolve in CLI runs (CLAUDE.md),
# and a non-@tool script is fine to .new() from an @tool one (probed 4.6.3).

const PopWorld = preload("res://sim/World.gd")
const Settings = preload("res://Settings.gd")
const LevelHeader = preload("res://sim/LevelHeader.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")
const LevelSets = preload("res://sim/LevelSets.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const ChunkBuilder = preload("res://render/ChunkBuilder.gd")
const TerrainMaterial = preload("res://render/TerrainMaterial.gd")
const ModelLoader = preload("res://render/ModelLoader.gd")
const ModelIds = preload("res://render/ModelIds.gd")
const LevelDress = preload("res://render/LevelDress.gd")
const AscensionModels = preload("res://render/AscensionModels.gd")
const AscShade = preload("res://render/AscShade.gd")
const Buildings = preload("res://sim/Buildings.gd")
const SpriteAtlas = preload("res://render/SpriteAtlas.gd")
const SpriteIds = preload("res://render/SpriteIds.gd")
const UnitAnimation = preload("res://render/UnitAnimation.gd")
const UnitSprite = preload("res://render/UnitSprite.gd")
const Person = preload("res://sim/Person.gd")
const SeaDistance = preload("res://render/SeaDistance.gd")
const GroundPlus = preload("res://render/GroundPlus.gd")
const GroundWear = preload("res://render/GroundWear.gd")

const SKY_DAY_SHADER = preload("res://render/sky_day.gdshader")

const RING := 9                       # Main.RING: the 9x9 rebase ring of chunks
const BRAVE_WORLD_HEIGHT := 0.5       # Main.BRAVE_WORLD_HEIGHT
const BANK_BRAVE_STAND := 6           # Main.BANK_BRAVE_STAND

# The members LevelDress.ascension_mesh reads off its host (Main in the game).
var settings
var flat_world := true                 # GroundPlus.apply reads it off its host
var models
var ascension_models = null

var world: PopWorld
var header: LevelHeader
var buildings                          # sim/Buildings.gd, for the model seats
var level_res := ""
var objects: Array = []                # level records, game-frame cells
var focus := Vector2(64.0, 64.0)       # the player's start focus, game-frame cells
var terrain_mat: ShaderMaterial

# What the last build produced (the test and the harness read these).
var stats := {}


# Resolve `level` (campaign 2001..2025, tutorial 2079, UW id, or a "levl####.dat"
# path) to the file the game loads.
static func level_path(level) -> String:
	var s := str(level)
	if s.begins_with("res://"):
		return s
	return LevelSets.resolve(s)


# Build the level under `root` (an empty Node3D this call fills). Returns true
# when the level loaded.
func build(root: Node3D, level, look := "ascension", show_buildings := true,
		show_trees_scenery := true, show_units := false) -> bool:
	stats = {"chunks": 0, "buildings": 0, "scenery": 0, "trees": 0, "units": 0}
	level_res = level_path(level)

	# --- Settings: bare (reads and writes NO file), then the edition's look.
	settings = Settings.new()
	settings.persist_options = false
	settings.set_look("faithful" if look == "faithful" else "ascension")

	# --- The level and its header (the theme decides ground, palette and sky).
	header = LevelHeader.new()
	var have_header := header.load_header(LevelSets.header_path(level_res))
	world = PopWorld.new()
	if not world.load_level(level_res):
		push_warning("LevelPreview: no level at " + level_res)
		return false
	world.recenter_on_land()
	if have_header:
		settings.terrain_theme = header.theme_letter
		settings.sky_theme = header.theme_letter

	# --- The projection: the flat world, no curvature (Main's view-0 state).
	GlobeMesh.flat = true
	GlobeMesh.curve_k = 0.0
	GlobeMesh.region_on = false
	if settings.ground_colour == "bigfade":
		GlobeMesh.load_ramp(settings.terrain_theme)
	else:
		GlobeMesh.clear_ramp()

	# --- Objects (Main._setup_units: parse, the loader's rules, the recentre shift).
	objects = LevelObjects.parse(level_res)
	objects = LevelObjects.loader_rules(objects, header.player_count if have_header else -1)
	for o in objects:
		o["x"] = PopWorld.wrapc(o["x"] + world.recenter_shift.x)
		o["y"] = PopWorld.wrapc(o["y"] + world.recenter_shift.y)
	focus = _start_focus()
	GlobeMesh.origin = focus

	_build_environment(root)
	_build_terrain(root)

	models = ModelLoader.new()
	models.fire_blend_gamma = settings.fire_blend != "linear"
	models.panel_fire_flames = str(settings.panel_fire_vfx) != "original"
	models.shade_law = 0 if str(settings.model_shade) == "d3d" else 1
	models.load_models()
	models.set_tex_point(int(settings.filtering) == 0)
	buildings = Buildings.new()
	_apply_model_shade()

	var props := Node3D.new()
	props.name = "Props"
	root.add_child(props)
	if show_buildings or show_trees_scenery:
		_dress(props, show_buildings, show_trees_scenery)
	if show_units:
		_units(root)
	_build_camera(root)
	return true


# The shaman's cell (the original opens looking at her), else the level's land
# centre (Main.start_view_focus: level 25 has no shaman).
func _start_focus() -> Vector2:
	var shaman := Vector2i(-1, -1)
	for o in objects:
		if int(o["cat"]) == LevelObjects.CAT_PERSON and int(o["type"]) == LevelObjects.PERSON_SHAMAN \
				and int(o["owner"]) == 0:
			shaman = Vector2i(int(o["x"]), int(o["y"]))
			break
	return LevelDress.start_view_focus(shaman, world.recenter_shift)


# --- Terrain ------------------------------------------------------------------

func _build_terrain(root: Node3D) -> void:
	# The same call Main._build_terrain_material makes (textured, not the flat one).
	terrain_mat = TerrainMaterial.build(settings.terrain_theme,
		settings.terrain_detail, settings.terrain_scale,
		settings.terrain_quality, settings.ground_colour,
		settings.ground_alt_scale, settings.ground_light,
		settings.ground_grain, settings.ground_recon,
		settings.disp_lattice(), settings.ground_cliff, settings.water,
		settings.water_wave, settings.lava == "crust",
		settings.water_style, settings.coast_style, settings.shore_waves)
	if terrain_mat != null:
		terrain_mat.set_shader_parameter("tex_point",
			Settings.nfilt(int(settings.filtering), false))
		terrain_mat.set_shader_parameter("coast_rag_mode",
			2 if settings.coast_rag == "eroded" else 0)
		TerrainMaterial.set_relief(terrain_mat, GlobeMesh.relief_image(world))
		TerrainMaterial.set_dyn_light(terrain_mat, GlobeMesh.light_image(world))
		_apply_ground_look(terrain_mat)
	var n: int = GlobeMesh.CHUNKS
	var keys := []
	for cy in range(n):
		for cx in range(n):
			keys.append(Vector2i(cx, cy))
	# The chunk builder Main uses: the fast flat path over the worker pool.
	var meshes: Array = ChunkBuilder.new().build_chunks(world, keys, true, {})
	var chunk_meshes := {}
	for i in range(keys.size()):
		chunk_meshes[keys[i]] = meshes[i]
	# Main._sync_chunk_instances: the 9x9 ring rebased on the focus chunk, one
	# ArrayMesh shown at both of the seam column's torus representatives.
	var c: int = GlobeMesh.CHUNK
	var oc := Vector2i(int(floor(GlobeMesh.origin.x / float(c))),
		int(floor(GlobeMesh.origin.y / float(c))))
	var terrain := Node3D.new()
	terrain.name = "Terrain"
	root.add_child(terrain)
	for j in range(RING):
		for i in range(RING):
			var ux := oc.x + i - RING / 2
			var uy := oc.y + j - RING / 2
			var mi := MeshInstance3D.new()
			mi.mesh = chunk_meshes[Vector2i(posmod(ux, n), posmod(uy, n))]
			if terrain_mat != null:
				mi.material_override = terrain_mat
			mi.position = Vector3(float(ux * c) - GlobeMesh.CELL_SHIFT, 0.0,
				-float(uy * c) + GlobeMesh.CELL_SHIFT)
			mi.extra_cull_margin = 80.0     # Main: vertex displacement defeats culling
			terrain.add_child(mi)
			stats["chunks"] += 1


# Main._rebuild_sea_dist + the part of Main._apply_ground_look that shows on a
# still frame: the stylised sea / coast and the ground look read a distance
# field (render/SeaDistance.gd), and the second ground pass (render/GroundPlus.gd,
# which takes this builder as its `main`) adds macro variation, grass edges, the
# ground light and detail layers. Worn paths, disturbed earth and spell scars
# need the running sim's textures and stay off.
func _apply_ground_look(sm: ShaderMaterial) -> void:
	var want: bool = settings.ground_cavity == "on" or settings.ground_moisture == "on"
	if sm.get_shader_parameter("water_stylised") == true \
			or sm.get_shader_parameter("coast_stylised") == true or want:
		var sea_img := SeaDistance.full_image(world)
		sm.set_shader_parameter("sea_dist_tex", ImageTexture.create_from_image(sea_img))
		sm.set_shader_parameter("sea_dist_cap", float(SeaDistance.CAP))
	var changed: bool = (sm.get_shader_parameter("ground_look") == true) != want
	sm.set_shader_parameter("ground_look", want)
	sm.set_shader_parameter("ground_look_dev", false)
	sm.set_shader_parameter("vfx_lights", false)
	sm.set_shader_parameter("ground_scars", false)
	sm.set_shader_parameter("gfx_cavity", 1.0 if settings.ground_cavity == "on" else 0.0)
	sm.set_shader_parameter("gfx_moist", 1.0 if settings.ground_moisture == "on" else 0.0)
	sm.set_shader_parameter("gfx_wear", 0.0)
	sm.set_shader_parameter("gfx_disturb", 0.0)
	var soil: Color = GroundWear.soil_from_bigfade(
		TerrainMaterial.bigfade_path(String(settings.terrain_theme)))
	sm.set_shader_parameter("wear_soil", Vector3(soil.r, soil.g, soil.b))
	sm.set_shader_parameter("wear_lo", GroundWear.RAMP_LO)
	sm.set_shader_parameter("wear_hi", GroundWear.RAMP_HI)
	if GroundPlus.apply(self, sm):
		changed = true
	if changed:
		sm.shader = TerrainMaterial.specialised(TerrainMaterial.defines_for(sm))


# --- Sky, light ---------------------------------------------------------------

func _build_environment(root: Node3D) -> void:
	# Main._setup_lighting: a warm key and a cool fill.
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42, -55, 0)
	sun.light_energy = 1.15
	sun.light_color = Color(1.0, 0.96, 0.90)
	root.add_child(sun)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(18, 125, 0)
	fill.light_energy = 0.14
	fill.light_color = Color(0.62, 0.72, 1.0)
	root.add_child(fill)
	# A plain day sky (the game's decoded backdrop is a screen-space band that
	# needs its camera; this is the procedural sky Main falls back to).
	var sky_mat := ShaderMaterial.new()
	sky_mat.shader = SKY_DAY_SHADER
	var sky := Sky.new()
	sky.sky_material = sky_mat
	var env := Environment.new()
	env.sky = sky
	env.background_mode = Environment.BG_SKY
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.40, 0.44, 0.54)
	env.ambient_light_energy = 0.30
	var we := WorldEnvironment.new()
	we.environment = env
	root.add_child(we)


# --- Models -------------------------------------------------------------------

# Main._apply_model_shade over the loader's materials.
func _apply_model_shade() -> void:
	var defs := AscShade.defines_for(str(settings.model_shade), str(settings.unit_rim))
	if "ASC_SHADE" in defs:
		AscShade.push_sky(str(settings.sky_theme), float(settings.sky_brightness))
	for m in models.materials():
		AscShade.apply(m, defs)


# Main._dwelling_variant over gamedata/level_variants.json (the loader's own
# rng draw per dwelling, run in Unicorn by tools/convert_level_variants.py).
var _variants := {}
var _variants_loaded := false


func _dwelling_variant(o: Dictionary) -> int:
	if not _variants_loaded:
		_variants_loaded = true
		var f := FileAccess.open("res://gamedata/level_variants.json", FileAccess.READ)
		var key := level_res.get_file().get_basename().trim_prefix("levl")
		if f != null:
			var d = JSON.parse_string(f.get_as_text())
			if d is Dictionary and (d.get("levels", {}) as Dictionary).has(key):
				var lv: Dictionary = d["levels"][key]
				for s in lv:
					_variants[int(s)] = int(lv[s])
	if o.has("slot") and _variants.has(int(o["slot"])):
		return int(_variants[int(o["slot"])])
	return int(GlobeMesh._mottle(int(o.get("x", 0)) * 3 + 7,
		int(o.get("y", 0)) * 5 + 11) * 3.0) % 3


func _objs_world() -> int:
	return header.objs_world if header != null and header.loaded else 0


# Main._model_for_object.
func _model_for_object(o: Dictionary) -> String:
	var w := _objs_world()
	if o["cat"] == LevelObjects.CAT_BUILDING:
		return ModelIds.building_model(int(o["type"]), int(o["owner"]), w,
			_dwelling_variant(o))
	elif o["cat"] == LevelObjects.CAT_SCENERY:
		return ModelIds.scenery_model(int(o["type"]), w, int(o.get("model_id", -1)))
	return ""


# Main._dress_props, the standing-model half of it: one node per building or
# scenery record, its mesh the Ascension one when the look keys select it,
# seated and turned by the shared LevelDress code.
func _dress(parent: Node3D, with_buildings: bool, with_trees_scenery: bool) -> void:
	for o in LevelObjects.props(objects):
		var is_bld: bool = o["cat"] == LevelObjects.CAT_BUILDING
		var is_tree: bool = o["cat"] == LevelObjects.CAT_SCENERY \
			and int(o["type"]) >= 1 and int(o["type"]) <= 6
		if is_bld and not with_buildings:
			continue
		if not is_bld and not with_trees_scenery:
			continue
		var name := _model_for_object(o)         # "" = sprite scenery: no mesh
		if name == "":
			continue
		var size: float = models.world_size(name)
		if size <= 0.0:
			continue
		var mi: MeshInstance3D = models.instance(name, size, int(o.get("owner", 0)))
		if mi == null:
			continue
		if is_bld or is_tree:
			var am := LevelDress.ascension_mesh(self, name, size, 0)
			if am != null:
				mi.mesh = am
		elif AscensionModels.meshy_prop_key(name) != "" and mi.mesh == models.mesh_for(name, size):
			var pm := LevelDress.ascension_mesh(self, name, size, 0)
			if pm != null:
				mi.mesh = pm
		var node := Node3D.new()
		node.add_child(mi)
		if is_bld:
			node.set_meta(&"seat_model", name)
		else:
			node.set_meta("model", name)
		node.name = "%s_%d_%d" % [name, int(o["x"]), int(o["y"])]
		parent.add_child(node)
		LevelDress.place_building_node(world, buildings, models, node,
			int(o["x"]), int(o["y"]), int(o.get("angle", 0)))
		if is_bld:
			stats["buildings"] += 1
		elif is_tree:
			stats["trees"] += 1
		else:
			stats["scenery"] += 1


# --- Units --------------------------------------------------------------------

# People at their start cells, standing, as the game's own sprites (Main.
# _adopt_person's brave/shaman arms). Wild men and other types draw as braves.
func _units(root: Node3D) -> void:
	var atlas := SpriteAtlas.new()
	if not atlas.load_atlas():
		return
	var anim := UnitAnimation.new()
	if not anim.load_animations():
		return
	var holder := Node3D.new()
	holder.name = "Units"
	root.add_child(holder)
	for o in LevelObjects.people(objects):
		var owner := int(o["owner"])
		var tribe := SpriteIds.clamp_tribe(owner if owner != LevelObjects.OWNER_NONE else 0)
		var us := UnitSprite.new()
		if int(o["type"]) == LevelObjects.PERSON_SHAMAN:
			us.setup(atlas, anim, SpriteIds.tribe_bank(SpriteIds.SHAMAN_RUN_BANK, tribe),
				BRAVE_WORLD_HEIGHT * 1.15)
			us.stand_bank = SpriteIds.tribe_bank(SpriteIds.SHAMAN_STAND_BANK, tribe)
		else:
			us.setup(atlas, anim, 5, BRAVE_WORLD_HEIGHT, tribe)
			us.stand_bank = BANK_BRAVE_STAND
		us.set_moving(false)
		holder.add_child(us)
		us.position = GlobeMesh.cell_pos(world, int(o["x"]), int(o["y"]))
		stats["units"] += 1


# --- Camera -------------------------------------------------------------------

# A hint for the editor (it frames the start focus; the editor viewport has its
# own camera) and the camera the screenshot harness renders through.
func _build_camera(root: Node3D) -> void:
	var cam := Camera3D.new()
	cam.name = "EditorCameraHint"
	cam.fov = 45.0
	cam.near = 0.3
	cam.far = 400.0
	root.add_child(cam)
	var at := GlobeMesh.cell_pos(world, int(focus.x), int(focus.y))
	cam.look_at_from_position(at + Vector3(0.0, 22.0, 26.0), at, Vector3.UP)
