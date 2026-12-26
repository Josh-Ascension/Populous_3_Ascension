extends RefCounted
# OURS: the first-launch "Preparing graphics" screen (ui/GraphicsPrep.gd): when
# it shows, that its shader list still builds real shader text, and that the
# list names the looks' own variants.
const GraphicsPrep = preload("res://ui/GraphicsPrep.gd")
const ShaderManifest = preload("res://tools/ShaderManifest.gd")
const TerrainMaterial = preload("res://render/TerrainMaterial.gd")
const UnitModels = preload("res://render/UnitModels.gd")


func run(t) -> void:
	_when(t)
	_manifest(t)
	_entries(t)
	_token(t)
	_standard(t)
	_save_waits(t)


# A save loaded on a first launch is poured after the screen, not under it.
func _save_waits(t) -> void:
	var SaveGame = load("res://sim/SaveGame.gd")
	var keep := [SaveGame.load_path, SaveGame._loaded]
	SaveGame.load_path = "user://no_such_save.sav"
	SaveGame._loaded = false
	var m = load("res://Main.gd").new()
	var screen := Node.new()
	m._graphics_prep = screen
	m._sim_frame(0.0)
	t.check(SaveGame.loading(), "prep: a save waits while the screen is up")
	m._graphics_prep = null
	m._sim_frame(0.0)
	t.check(not SaveGame.loading(), "prep: ...and is loaded on the first frame after it")
	screen.free()
	m.free()
	SaveGame.load_path = keep[0]
	SaveGame._loaded = keep[1]


func _when(t) -> void:
	# needed(edition, harness, headless, forced, cache_there, ready, now)
	t.check(GraphicsPrep.needed("ascension", false, false, false, true, "", "a"),
		"prep: a first Ascension launch shows it")
	t.check(not GraphicsPrep.needed("ascension", false, false, false, true, "a", "a"),
		"prep: ...and the next launch does not")
	t.check(GraphicsPrep.needed("ascension", false, false, false, true, "a", "b"),
		"prep: changed shaders, build or graphics card show it again")
	t.check(GraphicsPrep.needed("ascension", false, false, false, false, "a", "a"),
		"prep: a deleted shader cache shows it again")
	t.check(not GraphicsPrep.needed("faithful", false, false, true, false, "", "a"),
		"prep: never in the Faithful edition, even forced")
	t.check(not GraphicsPrep.needed("ascension", true, false, false, false, "", "a"),
		"prep: never in a harness shot...")
	t.check(GraphicsPrep.needed("ascension", true, false, true, true, "a", "a"),
		"prep: ...unless --prep-graphics asks")
	t.check(not GraphicsPrep.needed("ascension", false, true, true, false, "", "a"),
		"prep: never headless, where nothing is drawn")
	t.eq(GraphicsPrep.fingerprint(), GraphicsPrep.fingerprint(),
		"prep: the fingerprint is repeatable")


func _manifest(t) -> void:
	var d = JSON.parse_string(FileAccess.get_file_as_string(GraphicsPrep.MANIFEST))
	t.check(d is Array and d.size() > 60, "prep: the shader list is there")
	if not (d is Array):
		return
	var bad := PackedStringArray()
	for e in d:
		if e.has("class"):
			if GraphicsPrep.material_from(e) == null:
				bad.append(String(e["class"]))
			continue
		var c := GraphicsPrep.entry_code(e)
		if not c.contains("shader_type "):
			bad.append(String(e.get("file", "code")))
	t.eq(",".join(bad), "", "prep: every entry builds shader text (else tools/shader_manifest.sh)")
	var codes := PackedStringArray()
	var layouts := 0
	var wrong := PackedStringArray()
	for e in GraphicsPrep.manifest():
		if e[0] is String:
			codes.append(e[0])
		for dr in e[1]:
			layouts += 1
			# The version bits are the engine's own and not ours to ask for.
			var mask := (1 << 35) - 1
			var got := GraphicsPrep.speck(int(dr[0]), int(dr[1])).surface_get_format(0)
			if (got & mask) != (int(dr[0]) & mask):
				wrong.append("%x!=%x" % [got, int(dr[0])])
	t.check(layouts > 60, "prep: the list names the meshes each shader is drawn on")
	t.eq(",".join(wrong), "", "prep: a speck has exactly the layout asked for")
	# The list has to be a new player's (tools/shader_manifest.sh): the land's
	# shader is the biggest, and saved graphics settings change it.
	var land := false
	for c in codes:
		land = land or (c.contains("\n#define TERRAIN_UNLIT") and c.contains("\n#define TERRAIN_GROUND_DETAIL"))
	t.check(land, "prep: the list has the land as the default settings draw it")
	t.check(UnitModels.ghost_variant(UnitModels.SHADER).code in codes,
		"prep: the list's text is the look's own, byte for byte (the ghost people)")
	var ground := false
	for c in codes:
		ground = ground or (c.contains("#define TERRAIN_ENGINE_GROUND")
			and c.contains("#define TERRAIN_UNLIT"))
	t.check(ground, "prep: the land's built variant is on the list")
	# What only play brings (a list made from a quiet level lacks them, and the
	# first building a spell broke then stopped the game for seconds).
	var broken := 0
	for c in codes:
		broken += 1 if c.contains("\n#define ASC_DAMAGED") else 0
	t.check(broken >= 4, "prep: a wrecked building's looks are on the list (%d)" % broken)
	var fading := 0
	for e in GraphicsPrep.manifest():
		for dr in e[1]:
			fading += 1 if dr.size() > 3 else 0
	t.check(fading > 0, "prep: and its pieces fading out")
	for f in ["spell_cloud_bands", "spell_cloud_shadow", "vfx/asc_chimney_smoke",
			"hurricane_draw", "hurricane_particles", "blizzard_particles", "swarm_marks"]:
		t.check(GraphicsPrep.base_code("res://render/%s.gdshader" % f) in codes, "prep: %s is on the list" % f)


# What the tool writes down, the screen reads back to the same text.
func _entries(t) -> void:
	var base := "shader_type spatial;\nrender_mode blend_add;\nvoid fragment() {}\n"
	var bases := {"res://x.gdshader": base}
	var put := base.replace("spatial;", "spatial;\n#define A\n#define B")
	var e := ShaderManifest.entry_for(put, bases)
	t.eq(String(e.get("insert", "")), "\n#define A\n#define B", "prep: a variant is its added lines")
	t.eq(String(e.get("after", "")), "shader_type spatial;", "prep: ...and where they go")
	var sw := ShaderManifest.entry_for(base.replace("blend_add", "blend_mix"), bases)
	t.check(sw.has("swap") and not sw.has("code"), "prep: a blend rewrite is a swap")
	t.check(ShaderManifest.entry_for("shader_type fog;", bases).has("code"),
		"prep: anything else is written out")
	var real := UnitModels.ghost_variant(UnitModels.SHADER).code
	var files := {}
	for f in GraphicsPrep.shader_files():
		if f.ends_with(".gdshader"):
			files[f] = GraphicsPrep.base_code(f)
	t.check(files.size() > 60, "prep: the shader files are found")
	t.eq(GraphicsPrep.entry_code(ShaderManifest.entry_for(real, files)), real,
		"prep: written down and read back, a real variant is unchanged")


func _token(t) -> void:
	var p = GraphicsPrep.new()
	t.check(not p.take_token(), "prep: no family warms before its part")
	p._token = true
	t.check(p.take_token() and not p.take_token(), "prep: one family a frame")
	p._part = 0
	p._frac = 0.0
	p._part = 2
	p._frac = 1.0
	t.check(absf(p.progress() - 1.0) < 0.0001, "prep: ...and ends full")
	p.free()


# One of Godot's own materials survives being listed and rebuilt.
func _standard(t) -> void:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.no_depth_test = true
	m.albedo_color = Color.RED
	m.albedo_texture = GradientTexture1D.new()
	var e: Dictionary = JSON.parse_string(JSON.stringify(GraphicsPrep.describe(m)))
	var back := GraphicsPrep.material_from(e) as StandardMaterial3D
	t.check(back != null and back.no_depth_test and back.albedo_texture != null
		and back.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED,
		"prep: a standard material's settings come back from the list")
	t.eq(GraphicsPrep.describe(back), GraphicsPrep.describe(m), "prep: ...all of them")
