extends RefCounted
#
# The ground's second pass (OURS, Ascension; render/GroundPlus.gd,
# render/GroundContact.gd, render/ground_plus.gdshaderinc,
# docs/ascension/README.md "Ground v2"). run_tests.gd's test_ground_v2 hands
# itself in as `t`.
#
# Through the real code: the six look keys and their Options rows, the
# per-key build-time defines (and that an "off" key compiles nothing, and the
# Faithful terrain none of the file), the theme tones read off bigf0, the
# contact field's stamping, and the live flip through Main's own material path.
# The shader's arithmetic runs on the GPU; the contact sheets in
# docs/ascension/ground_v2/ are the check on the picture.

const PopWorld = preload("res://sim/World.gd")
const GP = preload("res://render/GroundPlus.gd")
const GC = preload("res://render/GroundContact.gd")
const INC := "res://render/ground_plus.gdshaderinc"

# key -> [Ascension default, Faithful value, the value that compiles it, define]
const KEYS := {
	"ground_macro": ["on", "off", "on", "TERRAIN_GP_MACRO"],
	"ground_edges": ["off", "off", "on", "TERRAIN_GP_EDGES"],
	"cloud_shadows": ["on", "off", "on", "TERRAIN_GP_CLOUD"],
	"ground_contact": ["on", "off", "on", "TERRAIN_CONTACT"],
	"ground_shade": ["haze", "engine", "ascension", "TERRAIN_GROUND_LIGHT"],
	"ground_material": ["detail", "original", "detail", "TERRAIN_GROUND_DETAIL"],
}


func run(t) -> void:
	print("\n[ground v2]")
	_keys(t)
	_defines(t)
	_include(t)
	_tones(t)
	_contact(t)
	_live(t)


func _keys(t) -> void:
	var St = load("res://Settings.gd")
	var LR = load("res://ui/LookRows.gd")
	var MainScript = load("res://Main.gd")
	var s = St.new()
	for k in KEYS:
		var e: Array = KEYS[k]
		t.eq(str(s.get(k)), e[0], "%s: the Ascension default" % k)
		t.check(k in St.look_keys(), "%s is a look key" % k)
		t.check(k in St.GROUND_LOOK_KEYS, "%s is persisted with the ground look keys" % k)
		t.eq(St.LOOK_FAITHFUL.get(k), e[1], "%s: the Faithful value" % k)
		var row: Dictionary = LR.row_for(k)
		t.check(not row.is_empty() and String(row["group"]) == "Terrain", "%s has a Terrain row" % k)
		if not row.is_empty():
			# ground_shade's row is Faithful / Ascension (haze); "ascension" (the
			# models' sun) left the page 2026-11-21 and is reached by --gfx.
			var shown: String = e[0] if k == "ground_shade" else e[2]
			t.check(e[1] in row["choices"] and shown in row["choices"],
				"%s: the row offers both its values" % k)
		t.check(k in MainScript.LOOK_TERRAIN_KEYS, "%s rebuilds the terrain material live" % k)
		t.check(GP.KEYS.has(k) and String(GP.KEYS[k][1]) == e[2] and String(GP.KEYS[k][2]) == e[3],
			"%s: GroundPlus maps it to %s" % [k, e[3]])
	# A saved "Models' light" (no longer a row) reads back as Ascension's haze.
	var mcfg := ConfigFile.new()
	mcfg.set_value("look", "values", {"ground_shade": "ascension"})
	var ms = St.new()
	ms.load_look(mcfg)
	t.eq(String(ms.ground_shade), "haze", "ground_shade: a saved ascension (models' light) loads as haze")
	t.check(not ("ascension" in LR.row_for("ground_shade")["choices"]), "ground_shade: no Models' light row choice")
	t.eq(LR.row_for("ground_material")["names"], ["Faithful", "Ascension"], "ground_material: named Faithful / Ascension")
	# 2026-11-21 row tidy: two-choice rows and moved groups.
	t.eq(LR.row_for("model_shade")["choices"], ["d3d", "ascension"], "model_shade: Faithful (Direct3D) / Ascension")
	t.eq(LR.row_for("building_fire_vfx")["choices"], ["original", "volume"], "building_fire_vfx: Faithful / Ascension (the 3D fire)")
	t.eq(String(LR.row_for("fireball_flinch")["group"]), "Effects", "fireball_flinch sits on Effects")
	t.eq(String(LR.row_for("unit_rim")["group"]), "Interface", "unit_rim sits on Interface")
	t.eq(String(LR.row_for("unit_outline")["group"]), "Interface", "unit_outline sits on Interface")
	var mc2 := ConfigFile.new()
	mc2.set_value("look", "values", {"model_shade": "poptb", "building_fire_vfx": "flames", "spell_peak": "off"})
	var m2 = St.new()
	m2.load_look(mc2)
	t.eq([String(m2.model_shade), String(m2.building_fire_vfx), String(m2.spell_peak)], ["ascension", "volume", "on"],
		"saved Software / Flames / peak off read back as Ascension / 3D fire / on")
	s.apply_preset("faithful")
	for k in KEYS:
		t.eq(str(s.get(k)), KEYS[k][1], "%s: the faithful preset turns it off" % k)
	t.eq(GP.mask_for(s, true), 0, "the Faithful look's mask is 0")
	s.set_look("ascension")
	for k in KEYS:
		t.eq(str(s.get(k)), KEYS[k][0], "%s: flipping back restores it" % k)


func _defines(t) -> void:
	var TM = load("res://render/TerrainMaterial.gd")
	var St = load("res://Settings.gd")
	var bits := 0
	for k in KEYS:
		var bit := int(GP.KEYS[k][0])
		t.check(bit != 0 and (bits & bit) == 0, "%s has its own bit" % k)
		bits |= bit
		var d: PackedStringArray = GP.defines_of(bit)
		t.eq(Array(d), [GP.UMBRELLA, KEYS[k][3]], "%s alone compiles the umbrella and %s only" % [k, KEYS[k][3]])
	t.eq(GP.defines_of(0).size(), 0, "mask 0 compiles nothing")
	t.eq(GP.defines_of(bits).size(), KEYS.size() + 1, "every key on: every define")
	# mask_for: only on a usable ground, only the keys that are on
	var s = St.new()
	for k in KEYS:
		s.set(k, KEYS[k][1])
	t.eq(GP.mask_for(s, true), 0, "every key off: mask 0")
	s.ground_contact = "on"
	t.eq(GP.mask_for(s, true), GP.BIT_CONTACT, "contact alone: its bit")
	t.eq(GP.mask_for(s, false), 0, "...and 0 off the flat bigf0 ground")
	# defines_for reads the mask off the material
	var mk := ShaderMaterial.new()
	mk.shader = TM.SHADER
	t.check(not (GP.UMBRELLA in TM.defines_for(mk)), "no mask on the material: no define")
	mk.set_shader_parameter("ground_plus", 0)
	t.check(not (GP.UMBRELLA in TM.defines_for(mk)), "...nor at 0")
	mk.set_shader_parameter("ground_plus", GP.BIT_CONTACT | GP.BIT_LIGHT)
	var dd: PackedStringArray = TM.defines_for(mk)
	t.check(GP.UMBRELLA in dd and "TERRAIN_CONTACT" in dd and "TERRAIN_GROUND_LIGHT" in dd,
		"contact + light on the material: their defines")
	t.check(not ("TERRAIN_GP_MACRO" in dd) and not ("TERRAIN_GROUND_DETAIL" in dd)
		and not ("TERRAIN_GP_EDGES" in dd) and not ("TERRAIN_GP_CLOUD" in dd),
		"...and none of the others")
	var code: String = TM.specialised(dd).code
	t.check(code.contains("#define TERRAIN_CONTACT") and code.contains("#define TERRAIN_GROUND_PLUS"),
		"...injected into the specialised shader")


# The include: every feature's code sits under its own #ifdef, and the terrain
# shader only reaches the file under the umbrella.
func _include(t) -> void:
	var inc := FileAccess.get_file_as_string(INC)
	var sh := FileAccess.get_file_as_string("res://render/terrain.gdshader")
	t.check(inc.length() > 0, "the include exists")
	var at := sh.find('#include "res://render/ground_plus.gdshaderinc"')
	t.check(at > 0, "terrain.gdshader includes it")
	var guard := sh.rfind("#ifdef", at)
	t.check(sh.substr(guard, at - guard).begins_with("#ifdef TERRAIN_GROUND_PLUS"),
		"...under TERRAIN_GROUND_PLUS only")
	# every call into the file sits under an #ifdef of ours
	for fn in ["gp_land(", "gp_land_post(", "gp_surface(", "gp_light_column("]:
		var c := sh.find(fn)
		t.check(c > 0, "terrain.gdshader calls %s" % fn)
		var g := sh.rfind("#ifdef", c)
		var e := sh.rfind("#endif", c)
		t.check(g > e and (sh.substr(g, 40).begins_with("#ifdef TERRAIN_GROUND_PLUS")
			or sh.substr(g, 40).begins_with("#ifdef TERRAIN_GROUND_LIGHT")),
			"...%s under one of our defines" % fn)
	# a feature's uniforms and functions appear only inside its #ifdef block
	var owned := {
		"TERRAIN_GP_MACRO": ["gp_macro_k", "vec3 gp_macro("],
		"TERRAIN_GP_EDGES": ["gp_edges_k", "vec3 gp_edges("],
		"TERRAIN_GP_CLOUD": ["gp_cloud_k", "float gp_cloud("],
		"TERRAIN_CONTACT": ["uniform sampler2D contact_tex", "vec3 gp_apron(", "vec3 gp_occlude("],
		"TERRAIN_GROUND_LIGHT": ["gp_light_flat", "vec3 gp_light(", "vec3 gp_haze(", "asc_shade.gdshaderinc"],
		"TERRAIN_GROUND_DETAIL": ["uniform sampler2DArray gp_detail", "vec3 gp_detail_apply("],
	}
	for def in owned:
		var b0 := inc.find("#ifdef %s\n" % def)
		t.check(b0 >= 0, "the include has a %s block" % def)
		var b1 := inc.find("\n#endif", b0)
		for name in owned[def]:
			var p := inc.find(name)
			t.check(p > b0 and p < b1, "%s is declared inside #ifdef %s" % [name, def])
	# no fixed ground colour: the only vec3 colour defaults are the theme tones'
	# placeholders, which GroundPlus.apply always overwrites
	t.check(inc.contains("uniform vec3 gp_soil") and inc.contains("uniform vec3 gp_grass"),
		"the tones are uniforms (set per theme)")


func _tones(t) -> void:
	# A synthetic bigf0: green highlands over brown lowlands.
	var img := Image.create(256, 1152, false, Image.FORMAT_RGB8)
	for y in range(1152):
		var c := Color(0.45, 0.32, 0.18) if y < 500 else Color(0.25, 0.42, 0.12)
		for x in range(0, 256, 4):
			img.set_pixel(x, y, c)
	var tn: Dictionary = GP.tones_of(img)
	t.check(float(tn["qg"]) > float(tn["qs"]) + 0.1, "grass is greener than soil")
	t.eq(float(tn["grass_k"]), 1.0, "a green-over-brown ramp HAS grass")
	t.check((tn["soil"] as Color).r > (tn["soil"] as Color).g, "the soil tone is the brown rows'")
	t.check((tn["grass"] as Color).g > (tn["grass"] as Color).r, "the grass tone is the green rows'")
	t.eq(int(tn["bare"]), GP.LAYER_SOIL, "dark soil: the soil detail layer")
	# A sand theme: pale tan from top to bottom.
	var sand := Image.create(256, 1152, false, Image.FORMAT_RGB8)
	sand.fill(Color(0.78, 0.66, 0.45))
	var ts: Dictionary = GP.tones_of(sand)
	t.eq(float(ts["grass_k"]), 0.0, "an all-sand ramp has no grass: the grass readers do nothing")
	t.eq(int(ts["bare"]), GP.LAYER_SAND, "pale soil: the sand detail layer")
	# Real themes, when converted.
	var TM = load("res://render/TerrainMaterial.gd")
	if not TM.bigfade_available("c") or not TM.bigfade_available("a"):
		t.skipped += 1
		return
	var tc: Dictionary = GP.theme_tones(TM.bigfade_path("c"))
	t.check(float(tc["grass_k"]) > 0.5, "theme c (level 1) has grass")
	var ta: Dictionary = GP.theme_tones(TM.bigfade_path("a"))
	t.check(float(ta["grass_k"]) < 0.5, "theme a (dark rock, level 14) has none")
	t.check(FileAccess.file_exists(GP.ART_DIR + "noise.png"), "the noise sheet is shipped")
	for m in GP.LAYERS:
		t.check(FileAccess.file_exists(GP.ART_DIR + "detail_%s.png" % m), "detail layer %s is shipped" % m)
	t.eq(GP.detail_tex().get_layers(), GP.LAYERS.size(), "the detail array has one layer per material")
	t.check(GP.noise_tex().get_image().has_mipmaps(), "the noise sheet carries mipmaps")


func _contact(t) -> void:
	var f = GC.new()
	t.eq(f.tex.get_width(), 256, "the field is 256 square (two texels a cell)")
	t.eq(f.tex.get_format(), Image.FORMAT_RG8, "...RG8")
	# one 3x3 building at cells (40..42, 60..62)
	var cells: Array = []
	for y in range(60, 63):
		for x in range(40, 43):
			cells.append(Vector2i(x, y))
	var items := {7: {"cells": cells}}
	t.check(f.sync(items, {}, {}), "a new building changes the field")
	t.check(not f.sync(items, {}, {}), "the same set changes nothing")
	t.eq(f.item_count(), 1, "one item held")
	var mid: Vector2 = f.value_at(41.5, 61.5)
	t.check(absf(mid.x - GC.B_SHADE) < 0.02 and mid.y > 0.95, "inside the footprint: the building's shade and a full apron")
	var near: Vector2 = f.value_at(43.5, 61.5)      # half a cell past the east wall
	t.check(near.y > 0.15 and near.y < 0.6, "half a cell out: the apron is falling off")
	var far: Vector2 = f.value_at(46.0, 61.5)
	t.eq(far, Vector2.ZERO, "three cells out: nothing")
	# the shade leans away from the sun (grid +x, -y): further on the -x / +y side
	var lee: float = f.value_at(39.5, 61.5).x         # half a cell past the west wall
	var sun: float = f.value_at(43.5, 61.5).x         # half a cell past the east wall
	t.check(lee > sun + 0.1, "the shade reaches further on the side away from the sun")
	# one sun (grid +x, +y): the lean turns with it, and moving the sun restamps
	t.check(f.value_at(41.5, 63.5).x > f.value_at(41.5, 59.5).x + 0.1, "the engine's model sun leans the shade to +y")
	f.set_sun_gy(0.7071)
	t.check(f.item_count() == 0 and f.sync(items, {}, {}), "moving the sun stamps everything again")
	t.check(f.value_at(41.5, 59.5).x > f.value_at(41.5, 63.5).x + 0.1, "one sun leans it to -y")
	f.set_sun_gy(-0.7071)
	f.sync(items, {}, {})
	# a tree beside it and a stone far away
	var trees := {Vector2i(50, 61): true}
	var stones := {Vector2i(100, 20): 9}
	t.check(f.sync(items, trees, stones), "a tree and a stone change the field")
	var tv: Vector2 = f.value_at(50.5, 61.5)
	t.check(tv.x > 0.4 and tv.y == 0.0, "under the tree: shade, no apron")
	var sv: Vector2 = f.value_at(100.5, 20.5)
	t.check(sv.x > 0.5 and sv.y > 0.3, "under the stone: shade and a worn apron")
	# idempotent: the field is a function of the set
	var before: PackedByteArray = f._px.duplicate()
	f._stamp(f._items["b7"])
	t.eq(f._px, before, "stamping an item twice changes nothing (max blend)")
	# removal: the tree goes, the building beside it stays whole
	t.check(f.sync(items, {}, stones), "the tree felled changes the field")
	t.eq(f.value_at(50.5, 61.5), Vector2.ZERO, "...its shade is gone")
	t.eq(f.value_at(41.5, 61.5), mid, "...the building's is untouched")
	var g2 = GC.new()
	g2.sync(items, {}, stones)
	t.eq(f._px, g2._px, "after a removal the field equals a fresh build of the same set")
	# overlapping neighbours: removing one restamps the other
	var two := {7: {"cells": cells}, 8: {"cells": [Vector2i(44, 61)]}}
	var h = GC.new()
	h.sync(two, {}, {})
	h.sync({7: {"cells": cells}}, {}, {})
	var solo = GC.new()
	solo.sync({7: {"cells": cells}}, {}, {})
	t.eq(h._px, solo._px, "removing an overlapping neighbour leaves the survivor's stamp whole")
	# the torus: a building across the seam stamps both sides
	var seam = GC.new()
	seam.sync({1: {"cells": [Vector2i(127, 0), Vector2i(0, 0)]}}, {}, {})
	t.check(seam.value_at(127.5, 0.5).y > 0.9 and seam.value_at(0.5, 0.5).y > 0.9,
		"a footprint across the seam marks both sides")
	t.check(seam.value_at(0.5, 127.5).y > 0.2, "...and wraps north-south")
	var ups: int = f.counters["uploads"]
	f.sync(items, {}, stones)
	t.eq(int(f.counters["uploads"]), ups, "an unchanged set uploads nothing")


# Through Main's own material path: each key compiles its define and binds its
# inputs; Faithful compiles none of it; pump() stamps what stands on the map.
func _live(t) -> void:
	var TM = load("res://render/TerrainMaterial.gd")
	var St = load("res://Settings.gd")
	var MainScript = load("res://Main.gd")
	if not TM.bigfade_available("c") or not TM.cliff_available("c"):
		t.skipped += 1
		return
	var w := PopWorld.new()
	for y in range(40, 45):
		for x in range(40, 45):
			w.set_alt(x, y, 150)
	var mm = MainScript.new()
	mm.settings = St.new()
	mm.settings.terrain_theme = "c"
	mm.settings.terrain_quality = "original"
	mm.settings.ground_colour = "bigfade"
	mm.settings.ground_grain = "disp0"
	mm.flat_world = true
	mm.world = w
	w.take_changed_cells()
	for k in KEYS:
		mm.settings.set(k, KEYS[k][1])
	mm._build_terrain_material()
	var sm := mm.terrain_mat as ShaderMaterial
	t.check(sm != null, "Main builds the terrain material")
	if sm == null:
		mm.free()
		return
	t.check(not sm.shader.code.contains("#define TERRAIN_GROUND_PLUS"), "every key off: none of the pass compiles")
	for k in KEYS:
		mm.settings.set(k, KEYS[k][2])
		mm._build_terrain_material()
		sm = mm.terrain_mat as ShaderMaterial
		var code: String = sm.shader.code
		t.check(code.contains("#define TERRAIN_GROUND_PLUS") and code.contains("#define %s\n" % KEYS[k][3]),
			"%s alone compiles %s" % [k, KEYS[k][3]])
		for k2 in KEYS:
			if k2 != k:
				t.check(not code.contains("#define %s\n" % KEYS[k2][3]),
					"...and not %s" % KEYS[k2][3])
		t.check(sm.get_shader_parameter("gp_noise") == GP.noise_tex(), "...with the noise sheet bound")
		mm.settings.set(k, KEYS[k][1])
	# the tones pushed are the theme's
	mm.settings.ground_macro = "on"
	mm._build_terrain_material()
	sm = mm.terrain_mat as ShaderMaterial
	var tn: Dictionary = GP.theme_tones(TM.bigfade_path("c"))
	var soil: Color = tn["soil"]
	t.check((sm.get_shader_parameter("gp_soil") as Vector3).is_equal_approx(Vector3(soil.r, soil.g, soil.b)),
		"the soil tone pushed is the theme's own")
	# a live key change through the look path re-specialises in place
	mm.settings.ground_contact = "on"
	mm._apply_ground_look(sm)
	t.check(sm.shader.code.contains("#define TERRAIN_CONTACT\n"), "a key turned on re-specialises the live material")
	t.check(GP.contact != null and sm.get_shader_parameter("contact_tex") == GP.contact.tex,
		"...and binds the contact field")
	# ground_shade "haze": the same define, the relight and the cast at zero
	mm.settings.ground_shade = "haze"
	mm._apply_ground_look(sm)
	t.check(sm.shader.code.contains("#define TERRAIN_GROUND_LIGHT\n"), "ground_shade haze compiles the light block")
	t.eq([float(sm.get_shader_parameter("gp_light_flat")), float(sm.get_shader_parameter("gp_light_k")),
		float(sm.get_shader_parameter("gp_light_cast"))], [0.0, 0.0, 0.0],
		"...with the relight and the sky cast at zero: the haze alone")
	mm.settings.ground_shade = "ascension"
	mm._apply_ground_look(sm)
	t.eq(float(sm.get_shader_parameter("gp_light_flat")), 1.0, "ground_shade ascension takes the engine's slope term out")
	t.check(float(sm.get_shader_parameter("gp_light_k")) > 0.0, "...and puts the models' sun in")
	mm.settings.ground_shade = "engine"
	mm._apply_ground_look(sm)
	t.check(not sm.shader.code.contains("#define TERRAIN_GROUND_LIGHT\n"), "ground_shade engine compiles it out")
	# cloud shadows hold still when the sky's wind is off
	mm.settings.cloud_shadows = "on"
	mm.settings.sky_wind = false
	mm._apply_ground_look(sm)
	t.eq(float(sm.get_shader_parameter("gp_cloud_speed")), 0.0, "sky_wind off: the cloud shadows hold still")
	mm.settings.sky_wind = true
	mm._apply_ground_look(sm)
	t.check(float(sm.get_shader_parameter("gp_cloud_speed")) > 0.0, "...and drift with it on")
	# pump: what stands on the map is stamped, on the turn counter
	GP.contact.clear()
	mm._tree_nodes = {Vector2i(20, 20): null}
	mm._blocking_scenery = {}
	mm.sim_ticks = 5000
	GP.pump(mm)
	t.check(GP.contact.value_at(20.5, 20.5).x > 0.4, "pump stamps a tree that stands on the map")
	var syncs: int = GP.contact.counters["syncs"]
	for i in range(GP.CONTACT_EVERY - 1):
		mm.sim_ticks += 1
		GP.pump(mm)
	t.eq(int(GP.contact.counters["syncs"]), syncs, "pump does nothing between its turns")
	mm._tree_nodes = {}
	mm.sim_ticks += 1
	GP.pump(mm)
	t.eq(GP.contact.value_at(20.5, 20.5), Vector2.ZERO, "...and clears the tree once it is felled")
	# Faithful: nothing compiles, pump is idle
	mm.settings.set_look("faithful")
	mm._build_terrain_material()
	sm = mm.terrain_mat as ShaderMaterial
	t.check(not sm.shader.code.contains("#define TERRAIN_GROUND_PLUS"), "the Faithful look compiles none of the pass")
	for k in KEYS:
		t.check(not sm.shader.code.contains("#define %s\n" % KEYS[k][3]), "...not %s" % KEYS[k][3])
	t.eq(int(sm.get_shader_parameter("ground_plus")), 0, "...mask 0")
	syncs = GP.contact.counters["syncs"]
	mm._tree_nodes = {Vector2i(30, 30): null}
	mm.sim_ticks += 100
	GP.pump(mm)
	t.eq(int(GP.contact.counters["syncs"]), syncs, "...and pump does not touch the field")
	mm.free()
