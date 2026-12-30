extends RefCounted
# The High quality look (OURS, Settings.quality "high"; docs/ascension/
# high_quality_plan.md): lit ground, models, people and clutter. What matters most
# here is that the other looks compile none of it.

const TerrainMaterial = preload("res://render/TerrainMaterial.gd")
const AscShade = preload("res://render/AscShade.gd")
const GroundScatter = preload("res://render/GroundScatter.gd")
const LIT := ["model", "model_ascension", "unit_vat", "ground_scatter"]


func run(t) -> void:
	print("\n[the High quality look: lit surfaces, and nothing of it anywhere else]")
	var St = load("res://Settings.gd")
	t.eq(St.new().quality, "standard", "off unless asked for")
	t.eq(St.LOOK_FAITHFUL["quality"], "standard", "...and never in the Faithful look")
	t.check(load("res://ui/LookRows.gd").row_for("quality").is_empty(), "no registry row: it sits under the master Look row")
	_choosing(t, St)
	_prepared(t)
	_traced(t, St)
	_switches(t, St)

	# Models and people: the define comes with "high" alone, and brings ASC_SHADE.
	t.check(not "HQ_LIT" in AscShade.defines_for("ascension", "tribe"), "Ascension's models are not lit")
	t.check(not "HQ_LIT" in AscShade.defines_for("d3d", "off"), "...nor Faithful's")
	var defs: Array = AscShade.defines_for("d3d", "off", true)
	t.check("HQ_LIT" in defs and "ASC_SHADE" in defs, "high: lit, with the sky globals' define")
	for n in ["model", "model_ascension", "unit_vat"]:
		var root: Shader = load("res://render/%s.gdshader" % n)
		var hi: Shader = AscShade.variant(root, defs)
		t.check(hi != root and hi.code.contains("\n#define HQ_LIT\n"), "%s: compiled lit" % n)
		t.eq(AscShade.variant(root, []), root, "%s: untouched without it" % n)
		var m := ShaderMaterial.new()
		m.shader = root
		AscShade.apply(m, defs)
		t.eq(m.shader, hi, "%s: a material goes lit" % n)
		AscShade.apply(m, [])
		t.eq(m.shader, root, "%s: ...and comes back" % n)
	# UNIT_LIT stands for HQ_LIT on the people's body alone: set in one place, under it.
	var vat := FileAccess.get_file_as_string("res://render/unit_vat.gdshader")
	var at := vat.find("#define UNIT_LIT")
	t.check(vat.count("#define UNIT_LIT") == 1
		and vat.rfind("#elif", at) == vat.find("#elif defined(HQ_LIT)"), "UNIT_LIT comes only with HQ_LIT")
	# Every render_mode the plain compile can reach is still the unlit one.
	for n in LIT:
		var src := FileAccess.get_file_as_string("res://render/%s.gdshader" % n)
		var guarded := false
		for line in src.split("\n"):
			if line.begins_with("#if") or line.begins_with("#elif") or line.begins_with("#else"):
				guarded = line.contains("HQ_LIT")
			elif line.begins_with("render_mode"):
				t.check(line.contains("unshaded") != guarded, "%s: lit only under HQ_LIT (%s)" % [n, line])

	# The ground: TERRAIN_HQ stands in the place of TERRAIN_UNLIT, never beside it.
	var mat := ShaderMaterial.new()
	mat.shader = TerrainMaterial.SHADER
	for u in ["use_bigfade", "water_bigfade", "ground_shadows"]:
		mat.set_shader_parameter(u, true)
	mat.set_shader_parameter("engine_shading", 1.0)
	var plain := TerrainMaterial.defines_for(mat)
	t.check(plain.has("TERRAIN_UNLIT") and not plain.has("TERRAIN_HQ"), "the plain ground is unlit")
	mat.set_shader_parameter("hq_lit", true)
	var high := TerrainMaterial.defines_for(mat)
	t.check(high.has("TERRAIN_HQ") and not high.has("TERRAIN_UNLIT")
		and not high.has("TERRAIN_SHADOWS"), "high: the lit ground, without the unlit one's shadow pass")

	# The light's levels: flat open ground lands a little over the other looks'
	# brightness, and ground in shadow well under it.
	var inc := FileAccess.get_file_as_string("res://render/hq_light.gdshaderinc")
	var re := RegEx.create_from_string("HQ_SKY = vec3\\(([0-9.]+), ([0-9.]+), ([0-9.]+)\\)")
	var hit := re.search(inc)
	var e := RegEx.create_from_string("light_energy = ([0-9.]+) if hq").search(
		FileAccess.get_file_as_string("res://Main.gd"))
	t.check(hit != null and e != null, "the sky level and the sun's energy are where the test reads them")
	if hit != null and e != null:
		var sky := 0.2126 * float(hit.get_string(1)) + 0.7152 * float(hit.get_string(2)) \
			+ 0.0722 * float(hit.get_string(3))
		var flat: float = sky + float(e.get_string(1)) * AscShade.SUN_HIGH.normalized().y
		t.check(flat > 1.1 and flat < 1.5, "open ground at %.2f of its own colour" % flat)
		t.check(sky < 0.5 * flat, "shade under half of it (%.2f)" % sky)
	t.close(AscShade.SUN_HIGH.length(), 1.0, 0.001, "the sun's direction is a unit vector")

	# Headless runs never compile a shader, so this one is read off the text: Godot
	# refuses a changeable variable at file level (it drew the ground plain white).
	var loose := RegEx.create_from_string("(?m)^(?:float|int|bool|vec[234]|ivec[234]|mat[234]) \\w+\\s*(?:=|;)")
	for f in ["model.gdshader", "model_ascension.gdshader", "unit_vat.gdshader", "ground_scatter.gdshader",
			"terrain.gdshader", "ground_plus.gdshaderinc", "asc_shade.gdshaderinc", "hq_light.gdshaderinc",
			"sun_rays.gdshaderinc"]:
		var m0 := loose.search(FileAccess.get_file_as_string("res://render/" + f))
		t.check(m0 == null, "%s: nothing changeable at file level%s" % [f, "" if m0 == null else " (%s)" % m0.get_string()])

	# A shader that writes FOG loses the scene's own, so each must take the storm's
	# murk with it (hq_fog), and HurricaneFx must send it and take it away again.
	for f in ["model.gdshader", "model_ascension.gdshader", "unit_vat.gdshader", "terrain.gdshader",
			"ground_scatter.gdshader"]:
		for line in FileAccess.get_file_as_string("res://render/" + f).split("\n"):
			if line.strip_edges().begins_with("FOG = "):
				t.check(line.contains("FOG = hq_fog("), "%s: the storm's murk reaches it" % f)
	t.check(ProjectSettings.has_setting("shader_globals/asc_murk"), "the murk is a declared global")
	var murk := AscShade.push_murk(Color(0.5, 0.5, 0.5), 2.0, 0.02)
	t.close(murk.x, 0.428, 0.002, "...sent in linear light, times its energy")
	t.close(murk.w, 0.02, 0.0001, "...with the fog's density")
	AscShade.push_murk(Color.BLACK, 1.0, 0.0)
	var hf := FileAccess.get_file_as_string("res://render/HurricaneFx.gd")
	t.check(hf.count("AscShade.push_murk(FOG_COL, 1.0, 0.0)") == 2, "cleared with the storm and with the level")

	# One sun, written twice (a shader cannot read the script's).
	var sv := RegEx.create_from_string("HQ_SUN = vec3\\(([-0-9.]+), ([-0-9.]+), ([-0-9.]+)\\)").search(inc)
	t.check(sv != null and Vector3(float(sv.get_string(1)), float(sv.get_string(2)),
		float(sv.get_string(3))).is_equal_approx(AscShade.SUN_HIGH), "the shaders' sun is the scene's")
	# The level's own light: a warm horizon warms the sun, a blue one leaves it alone.
	t.eq(AscShade.sun_tint("k"), Vector3.ONE, "a blue noon sky leaves the sun white")
	var pink: Vector3 = AscShade.sun_tint("i")
	t.check(pink.x > 1.1 and pink.y < 0.9 and pink.z > 1.1, "level 25's pink sky colours it")

	# The clutter swaps with it, both ways.
	var gs = GroundScatter.new()
	gs._mat = ShaderMaterial.new()
	gs._mat.shader = GroundScatter.SCATTER_SHADER
	gs.set_high(true)
	t.check(gs._mat.shader.code.contains("shader_type spatial;\n#define HQ_LIT"), "clutter: lit")
	gs.set_high(false)
	t.eq(gs._mat.shader, GroundScatter.SCATTER_SHADER, "clutter: back to its own shader")
	gs.free()


# The Quality row (ui/OptionsModel.gd, Settings.choose_quality).
func _choosing(t, St) -> void:
	var s = St.new()
	s.persist_options = false
	t.eq(s.look_state(), "ascension", "a fresh look reads Ascension")
	t.check(s.choose_quality("high") and s.quality == "high", "High is chosen")
	t.eq(s.look_state(), "ascension", "...and the look still reads Ascension, not Custom")
	t.check(not s.choose_quality("ultra") and s.quality == "high", "nothing else is taken")
	s.choose_look("faithful")
	t.eq(s.quality, "standard", "Faithful has no High")
	s.choose_look("ascension")
	t.eq(s.quality, "high", "...and Ascension brings it back")
	s.set_look_value("wind", "off")
	t.eq(s.look_state(), "custom", "a moved row still reads Custom")
	s.choose_look("ascension")
	t.eq(s.quality, "high", "clearing the rows leaves Quality alone")
	s.choose_look("custom")
	t.check(s.quality == "high" and s.wind == "off", "...and so does going back to them")
	s.set_look("faithful")
	t.check(s.choose_quality("high") and s.look == "ascension" and s.wind == "off",
		"High asked for in Faithful brings the player's own look back with it")

	# It is kept between launches, and only as one of its two values.
	for pair in [["high", "high"], ["ultra", "standard"]]:
		var cfg := ConfigFile.new()
		cfg.set_value("look", "preset", "ascension")
		cfg.set_value("look", "values", {"quality": pair[0]})
		var r = St.new()
		r.persist_options = false
		r.load_look(cfg)
		t.eq(r.quality, pair[1], "a saved %s loads as %s" % pair)

	var om = load("res://ui/OptionsModel.gd").new()
	om.settings = St.new()
	om.settings.persist_options = false
	om.load_data()
	om.asc_open = true
	om.set_asc_tab(0)
	var rows: Array = om.asc_items().filter(func(it): return String(it.get("ours", "")) == "quality")
	t.eq(rows.size(), 1, "one Quality row on a tab of look rows")
	if rows.size() == 1:
		t.eq(om.value_text(rows[0]), "Quality : <Standard>", "...reading Standard")
		var got := []
		om.look_applied.connect(func(keys): got.append_array(keys))
		om.activate(rows[0], 1)
		t.eq(om.value_text(rows[0]), "Quality : <High>", "...then High")
		t.eq(got, ["quality"], "...and the game is told that one key changed")
	if om is Node:
		om.free()


# What High draws with is prepared on a first launch like the rest.
func _prepared(t) -> void:
	const GP := preload("res://ui/GraphicsPrep.gd")
	var plain: Array = GP.manifest()
	var high: Array = GP.manifest(true)
	t.check(high.size() > plain.size() + 10, "High's list adds its own shaders (%d)" % (high.size() - plain.size()))
	var codes := {}
	for e in high:
		if e[0] is String:
			codes[e[0]] = true
	t.check(plain.filter(func(e): return e[0] is String and (e[0].contains("\n#define HQ_LIT")
		or e[0].contains("\n#define TERRAIN_HQ"))).is_empty(), "the ordinary list has none of them")
	var land := 0
	var lit := 0
	for c in codes:
		land += int(c.contains("\n#define TERRAIN_HQ") and c.contains("\n#define TERRAIN_GROUND_DETAIL"))
		lit += int(c.contains("\n#define HQ_LIT"))
	t.check(land >= 1 and lit >= 8, "the lit land (%d) and the lit models (%d) are on it" % [land, lit])
	t.check(GP.fingerprint(true) != GP.fingerprint(false), "turning High on asks for its own preparation")


# The Shadows and Ambient occlusion rows work in High as they do in Standard.
func _switches(t, St) -> void:
	t.check(St.new().shadows and St.new().ssao, "High starts with shadows and occlusion on")
	var m = load("res://Main.gd").new()
	m.settings = St.new()
	m.flat_world = true
	m.settings.quality = "high"
	m.sun_light = DirectionalLight3D.new()
	for on in [true, false, true]:
		m.settings.shadows = on
		m._apply_shadows()
		t.eq(m.sun_light.shadow_enabled, on, "High, Shadows %s: the sun's shadows" % on)
		t.eq(m._ground_shadows_on(), on, "...and the people cast, or keep their painted shadow")
	m.sun_light.free()
	m.free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("env.ssao_enabled = settings.ssao and _hq_part"), "High's occlusion asks its row")
	t.check("ssao" in load("res://Main.gd").LOOK_ENV_KEYS, "...and the row applies live")
	t.check(src.contains("_sun_rays.on = settings.shadows"), "the traced sun asks the Shadows row")


# Traced sun shadows (Settings.sun_shadows, render/SunRays.gd): a second kind of
# High, compiled only where a Mac can draw it.
func _traced(t, St) -> void:
	const GP := preload("res://ui/GraphicsPrep.gd")
	const SR := preload("res://render/SunRays.gd")
	const GM := preload("res://render/GlobeMesh.gd")
	var s = St.new()
	t.eq(s.sun_shadows, "traced", "High traces its sun shadows where it can")
	t.eq(St.LOOK_FAITHFUL["sun_shadows"], "maps", "...and Faithful does not")
	t.check(load("res://ui/LookRows.gd").row_for("sun_shadows").is_empty(), "no menu row")
	s._apply_gfx_kv("sun_shadows", "maps")
	t.eq(s.sun_shadows, "maps", "--gfx sun_shadows=maps")
	t.check(not SR.available(), "no window, no tracing (%s)" % SR.load_note)
	t.check(not "HQ_RAYS" in AscShade.defines_for("ascension", "tribe", false, true), "never outside High")
	t.check(not "HQ_RAYS" in AscShade.defines_for("ascension", "tribe", true), "...nor in High with maps")
	var defs: Array = AscShade.defines_for("ascension", "tribe", true, true)
	t.check("HQ_RAYS" in defs, "High with rays asks for the define")

	# Every include sits under the define, and each surface tells it its SPECULAR.
	for n in LIT + ["terrain"]:
		var src := FileAccess.get_file_as_string("res://render/%s.gdshader" % n)
		t.check(src.count("sun_rays.gdshaderinc") == 1
			and src.contains("#ifdef HQ_RAYS\n#include \"res://render/sun_rays.gdshaderinc\"\n#endif"),
			"%s: the traced light comes with HQ_RAYS alone" % n)
		t.check(src.contains("rt_spec = SPECULAR;"), "%s: ...and knows the surface's shine" % n)
	var mat := ShaderMaterial.new()
	mat.shader = TerrainMaterial.SHADER
	for u in ["use_bigfade", "water_bigfade", "hq_rays"]:
		mat.set_shader_parameter(u, true)
	mat.set_shader_parameter("engine_shading", 1.0)
	t.check(not TerrainMaterial.defines_for(mat).has("HQ_RAYS"), "the unlit ground never asks for it")
	mat.set_shader_parameter("hq_lit", true)
	t.check(TerrainMaterial.defines_for(mat).has("HQ_RAYS"), "the lit ground does")

	# The prepared list is one list for both: its lit shaders with the define put in
	# must be, letter for letter, what the looks compile.
	var listed := {}
	for e in GP.manifest(true, true):
		if e[0] is String:
			listed[e[0]] = true
	var n_rayed := 0
	for c in listed:
		n_rayed += int(c.contains("#define HQ_RAYS\n"))
	t.check(n_rayed >= 9, "prepared with the traced light: %d" % n_rayed)
	var asc: Shader = load("res://render/model_ascension.gdshader")
	t.eq(AscShade.variant(asc, defs).code, GP.rayed(AscShade.variant(asc, AscShade.defines_for(
		"ascension", "tribe", true)).code), "a model's traced shader is the listed one")

	# The curve taken out, as the tracer and the shaders write it, is GlobeMesh's.
	var keep := [GM.origin, GM.curve_k, GM.curve_fwd, GM.curve_sinp, GM.curve_cosp]
	GM.origin = Vector2(40.0, 25.0)
	GM.curve_k = 0.01
	GM.curve_fwd = Vector2(0.6, 0.8)
	GM.curve_sinp = 0.35
	GM.curve_cosp = sqrt(1.0 - 0.35 * 0.35)
	var c := SR.curve_of()
	var p := Vector3(52.0, 1.5, -31.0)
	var r := Vector2(p.x - c[0].y, p.z - c[0].z)
	var xv: float = r.x * c[1].x + r.y * c[1].y
	var zv: float = c[2] * (r.x * c[1].z + r.y * c[1].w) - c[0].w * p.y
	t.close(c[0].x * (xv * xv + zv * zv), GM.model_drop_at(p), 0.0001, "the drop is the world's own")
	var up := Vector3(c[0].w * c[1].z, c[2], c[0].w * c[1].w)
	t.check(up.is_equal_approx(GM.model_up_view()), "...along the same up")
	var sunk := p - GM.model_drop_at(p) * up
	t.close(GM.model_drop_at(sunk), GM.model_drop_at(p), 0.0005, "...and a sunk point knows how far it sank")
	GM.origin = keep[0]
	GM.curve_k = keep[1]
	GM.curve_fwd = keep[2]
	GM.curve_sinp = keep[3]
	GM.curve_cosp = keep[4]

	# The land's numbers must not run into the models'.
	t.check(SR.land_number(Vector2i(GM.CHUNKS - 1, GM.CHUNKS - 1)) < SR.FIRST_MODEL, "chunk numbers stay below the models'")
	for g in ["rt_mask", "rt_now", "rt_vp0", "rt_vp3", "rt_curve", "rt_axes", "rt_curve_was", "rt_axes_was"]:
		t.check(ProjectSettings.has_setting("shader_globals/" + g), "%s is a declared global" % g)
	# A Mac build must carry the library and its config.
	var b := FileAccess.get_file_as_string("res://tools/release/build.sh")
	t.check(b.contains('"$PROJ/native/bin/$RAYS_LIB" "$APP/Contents/Frameworks/"'), "the Mac app carries the library")
	var cfg := ConfigFile.new()
	t.check(cfg.load(SR.CFG) == OK and b.contains(str(cfg.get_value("libraries", "macos.release")).get_file()),
		"...the one its config names")
