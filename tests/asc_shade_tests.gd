extends RefCounted
#
# The Ascension model shade and the unit readability keys (OURS;
# docs/ascension/README.md "Model shading", render/AscShade.gd,
# render/asc_shade.gdshaderinc). run_tests.gd's test_asc_model_shade hands
# itself in as `t`.
#
#   1. the keys: registered in Settings (choices, LOOK_FAITHFUL, --gfx) and in
#      ui/LookRows.gd, each row offering its Faithful value;
#   2. FAITHFUL UNCHANGED: every line of ours in the three model shaders sits
#      inside a block compiled only under one of our defines, so with the keys
#      off the shaders are the code they were; and a material the keys never
#      asked anything of keeps its very Shader object;
#   3. LIVE APPLY: AscShade.apply puts the define on every model.gdshader
#      material and takes it off again, back to the same Shader object, under
#      and over VfxLights' own define; the fire panels are left alone;
#   4. the level's sky: the horizon colour and the cast come from the theme's
#      art, differ between themes, and the cast is held in its band.

const AscShade = preload("res://render/AscShade.gd")
const VfxLights = preload("res://render/VfxLights.gd")
const SHADERS := ["res://render/model.gdshader", "res://render/model_ascension.gdshader",
	"res://render/unit_vat.gdshader"]
const OURS := ["asc_shade(", "asc_horizon", "asc_sky", "v_asc_", "ASC_UNIT_", "UNIT_RIM_",
	"UNIT_OUTLINE_", "asc_shade.gdshaderinc"]


# True if every line of `src` that names something of ours is inside an
# #if/#ifdef block that tests one of AscShade.DEFINES (and not in its #else).
func _ours_is_gated(src: String) -> Array:
	var stack: Array = []        # per open block: true = compiled only under a define of ours
	var bad: Array = []
	var n := 0
	for line in src.split("\n"):
		n += 1
		var s := line.strip_edges()
		if s.begins_with("#if") or s.begins_with("#elif"):
			var mine := false
			if not s.begins_with("#ifndef"):
				# UNIT_LIT: unit_vat.gdshader's own, defined only under HQ_LIT
				for d in AscShade.DEFINES + ["UNIT_LIT"]:
					if s.contains(d):
						mine = true
			if s.begins_with("#elif"):       # each branch on its own condition
				stack.pop_back()
			stack.append(mine)
			continue
		if s.begins_with("#else"):
			if not stack.is_empty():
				stack[stack.size() - 1] = false
			continue
		if s.begins_with("#endif"):
			if not stack.is_empty():
				stack.pop_back()
			continue
		if s.begins_with("//"):
			continue
		var names := false
		for o in OURS:
			if s.contains(o):
				names = true
		if names and not (true in stack):
			bad.append(n)
	return bad


func run(t) -> void:
	print("\n[Ascension model shade: keys, gating, live apply, sky colours]")
	var S = load("res://Settings.gd")
	# 1. the keys
	t.check("ascension" in S.MODEL_SHADE_CHOICES and "d3d" in S.MODEL_SHADE_CHOICES
		and "poptb" in S.MODEL_SHADE_CHOICES, "model_shade offers d3d, poptb and ascension")
	t.eq(S.LOOK_FAITHFUL.get("model_shade", ""), "d3d", "the faithful look keeps the D3D model shade")
	t.eq(S.LOOK_FAITHFUL.get("unit_rim", ""), "off", "the faithful look has no unit rim")
	t.eq(S.LOOK_FAITHFUL.get("unit_outline", ""), "off", "the faithful look has no unit outline")
	var rows: Array = load("res://ui/LookRows.gd").ROWS
	var seen := {}
	for r in rows:
		if r["key"] in ["model_shade", "unit_rim", "unit_outline"]:
			seen[r["key"]] = r
			# 2026-11-21: the tribe rim and boost moved to Interface; shading stays on Models.
			t.eq(r["group"], "Models" if r["key"] == "model_shade" else "Interface", "%s is on its tab" % r["key"])
			t.check(S.LOOK_FAITHFUL[r["key"]] in r["choices"],
				"the %s row offers its Faithful value" % r["key"])
			t.eq((r["choices"] as Array).size(), (r["names"] as Array).size(),
				"the %s row names every choice" % r["key"])
	t.eq(seen.size(), 3, "all three keys have a LookRows line")
	t.check(seen.has("model_shade") and "ascension" in seen["model_shade"]["choices"],
		"the Model shading row offers Ascension")
	t.eq(AscShade.defines_for("d3d", "off"), [], "the faithful values ask for no define")
	t.eq(AscShade.defines_for("poptb", "off"), [], "poptb asks for no define")
	t.eq(AscShade.defines_for("ascension", "tribe"),
		["ASC_SHADE", "UNIT_RIM"], "each key maps to its define")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("\"unit_rim\" in changed") and msrc.contains("_apply_model_shade()"),
		"Main applies the three keys live")
	t.check(msrc.contains("_tick_model_shade(delta)"), "Main sweeps late-made materials")

	# 2. Faithful unchanged: our code is all behind our defines
	for p in SHADERS:
		var src := FileAccess.get_file_as_string(p)
		t.check(src.contains("ASC_SHADE"), "%s has the Ascension path" % p.get_file())
		t.eq(_ours_is_gated(src), [], "%s: every line of ours is compiled out without a define" % p.get_file())
	t.eq(_ours_is_gated("a\n#ifdef ASC_SHADE\nx\n#else\nasc_sky\n#endif\n"), [5],
		"(the gate check sees a line of ours in an #else)")
	t.eq(_ours_is_gated("asc_horizon\n"), [1], "(the gate check sees an ungated line)")
	var d3d := FileAccess.get_file_as_string(SHADERS[0])
	t.check(d3d.contains("ALBEDO = base.rgb * pow(min(8.0 * v_shade, 255.0) / 255.0, 2.2);"),
		"the D3D law's line is untouched")

	# 3. variants and live apply
	var unit: Shader = load(SHADERS[2])
	var uv := AscShade.variant(unit, ["ASC_SHADE", "UNIT_RIM"])
	t.eq(AscShade.defines_of(uv), ["ASC_SHADE", "UNIT_RIM"],
		"the unit shader takes both defines")
	t.check(AscShade.variant(unit, []) == unit, "no define -> the unit shader itself")
	t.check(AscShade.variant(unit, ["UNIT_RIM"]) == AscShade.variant(unit, ["UNIT_RIM"]),
		"a variant is built once")
	var model: Shader = load(SHADERS[0])
	t.check(AscShade.variant(model, ["UNIT_RIM"]) == model,
		"model.gdshader ignores the unit defines")
	# a root copied from a variant (AscensionModels.yard_material) is cleaned first
	var asc: Shader = load(SHADERS[1])
	var av := AscShade.variant(asc, ["ASC_SHADE"])
	var copy := Shader.new()
	copy.code = av.code.replace("shader_type spatial;", "shader_type spatial;\n#define ASC_YARD")
	var cv := AscShade.variant(copy, ["ASC_SHADE"])
	t.eq(cv.code.count("#define ASC_SHADE\n"), 1, "a copied variant is not given the define twice")
	t.check(cv.code.contains("#define ASC_YARD"), "... and keeps its own define")
	t.eq(AscShade.variant(copy, []).code.count("#define ASC_SHADE\n"), 0,
		"... and loses the stale one when the key is off")

	var sm := ShaderMaterial.new()
	sm.shader = model
	t.check(not AscShade.apply(sm, []) and sm.shader == model, "keys off: the material keeps its Shader object")
	t.check(AscShade.apply(sm, ["ASC_SHADE"]), "apply puts the define on")
	t.eq(AscShade.defines_of(sm.shader), ["ASC_SHADE"], "the material's shader carries ASC_SHADE")
	t.check(not AscShade.apply(sm, ["ASC_SHADE"]), "a second apply changes nothing")
	VfxLights.set_material(sm, true)
	t.check(VfxLights.is_lit(sm.shader) and AscShade.defines_of(sm.shader) == ["ASC_SHADE"],
		"the light field's define goes on over ours")
	t.check(AscShade.apply(sm, []), "ours comes off under the light field's")
	t.check(VfxLights.is_lit(sm.shader) and AscShade.defines_of(sm.shader).is_empty(),
		"... leaving the light field's on")
	t.check(AscShade.apply(sm, ["ASC_SHADE"]) and VfxLights.is_lit(sm.shader),
		"ours goes on under the light field's")
	VfxLights.set_material(sm, false)
	t.eq(AscShade.defines_of(sm.shader), ["ASC_SHADE"], "the light field off leaves ours")
	AscShade.apply(sm, [])
	t.check(sm.shader == model, "all off: the very Shader object the material began with")

	var ML = load("res://render/ModelLoader.gd")
	if not FileAccess.file_exists(ML.OBJ_PATH):
		t.skipped += 1
	else:
		var ml = ML.new()
		ml.shade_law = 0
		ml.load_models()
		var before := {}
		for m in ml.materials():
			before[m] = m.shader
		var n_on := 0
		var n_model := 0
		for m in ml.materials():
			if m.shader != null and m.shader.resource_path == ML.MODEL_SHADER:
				n_model += 1
			if AscShade.apply(m, ["ASC_SHADE"]):
				n_on += 1
		t.check(n_model > 0 and n_on >= n_model, "every model.gdshader material takes the define live (%d of %d)" % [n_on, n_model])
		var others_kept := true
		for m in ml.materials():
			var root_is_model: bool = (before[m] as Shader).resource_path == ML.MODEL_SHADER
			if root_is_model != ("ASC_SHADE" in AscShade.defines_of(m.shader)):
				others_kept = false
		t.check(others_kept, "only the model.gdshader materials changed (the fire panels keep theirs)")
		for m in ml.materials():
			AscShade.apply(m, [])
		var restored := true
		var law_kept := true
		for m in ml.materials():
			if m.shader != before[m]:
				restored = false
			if m.shader.resource_path == ML.MODEL_SHADER and int(m.get_shader_parameter("shade_law")) != 0:
				law_kept = false
		t.check(restored, "keys off again: every material is back on its own Shader object")
		t.check(law_kept, "the D3D shade_law uniform survives the round trip")

	# 4. the level's sky
	var c: Array = AscShade.sky_colours("c")
	var p3: Array = AscShade.sky_colours("p")
	if not FileAccess.file_exists("res://gamedata/backgrounds/dsky_p_b.png"):
		t.skipped += 1
	else:
		var hp: Color = p3[0]
		var hc: Color = c[0]
		t.check(absf(hp.r - hc.r) + absf(hp.g - hc.g) + absf(hp.b - hc.b) > 0.1,
			"level 3's horizon (theme p) is not level 1's (theme c)")
		t.check(hp.r > hp.b, "theme p's horizon is warm (the sunset)")
	var none: Array = AscShade.sky_colours("zz")
	t.eq(none[0], Color(0.6, 0.7, 0.9), "a theme with no art falls back to a pale sky")
	var cast: Vector3 = AscShade.cast_of(Color(1.0, 0.05, 0.02))
	t.check(cast.x <= AscShade.CAST_MAX + 0.001 and cast.y >= AscShade.CAST_MIN - 0.001
			and cast.z >= AscShade.CAST_MIN - 0.001 and cast.x > 1.2,
		"a deep red sky's cast is held in its band")
	var grey: Vector3 = AscShade.cast_of(Color(0.5, 0.5, 0.5))
	t.check(absf(grey.x - 1.0) < 0.01 and absf(grey.y - 1.0) < 0.01 and absf(grey.z - 1.0) < 0.01,
		"a grey sky casts no colour")

	_outline(t, S)


# HIGH-VISIBILITY OUTLINE (Settings.unit_outline): the row, the live flip, the
# 3D hull passes and the sprite twin shader.
func _outline(t, S) -> void:
	print("\n[High-visibility outline: row, live flip, 3D hull, sprite twin, clothes untouched]")
	var LR = load("res://ui/LookRows.gd")
	var row: Dictionary = LR.row_for("unit_outline")
	t.check(not row.is_empty(), "a LookRows line exists for unit_outline")
	t.eq(row.get("group", ""), "Interface", "the outline row is on the Interface tab")
	t.eq(row.get("label", ""), "High-visibility outline", "the row is named for what it does")
	t.eq(row.get("choices", []), ["off", "on"], "Off / On")
	var desc := String(LR.DESC.get("unit_outline", ""))
	t.check(desc != "" and not desc.contains("'"), "unit_outline has a description, no apostrophe")
	t.check(LR.row_for("unit_tribe_boost").is_empty() and not LR.DESC.has("unit_tribe_boost"),
		"the old Tribe colour boost row is gone")
	var s1 = S.new()
	t.eq(s1.unit_outline, "off", "off by default")
	t.eq(S.LOOK_FAITHFUL.get("unit_outline", ""), "off", "Faithful: off")
	s1.unit_outline = "on"
	s1.set_look("faithful")
	t.eq(s1.unit_outline, "off", "the Faithful look turns it off live")
	s1.set_look("ascension")
	t.eq(s1.unit_outline, "on", "flipping back restores the player's choice")

	# the 3D shader: the hull is behind its own define; no clothing code changed
	var src := FileAccess.get_file_as_string("res://render/unit_vat.gdshader")
	t.check(not src.contains("#define UNIT_HULL") and not src.contains("UNIT_TRIBE_BOOST")
		and not src.contains("UNIT_BOOST_"), "the shared shader defines no hull itself and has no tribe boost left")
	var hv: Shader = load("res://render/UnitModels.gd").hull_variant(false)
	var hd: Shader = load("res://render/UnitModels.gd").hull_variant(true)
	t.check(hv.code.contains("\n#define UNIT_HULL\n") and not hv.code.contains("#define UNIT_HULL_DARK"),
		"the colour hull is the shader with UNIT_HULL")
	t.check(hd.code.contains("#define UNIT_HULL_DARK"), "the dark edge pass adds UNIT_HULL_DARK")
	var fi := src.find("void fragment()")
	var fb := src.substr(fi)
	var hull_block := fb.find("#ifdef UNIT_HULL")
	var else_at := fb.rfind("#else", fb.find("vec4 a = texture(albedo_tex, UV);"))
	var tint_at := fb.find("tex = mix(tex, mix(tribe_dark[v_tribe], tribe_bright[v_tribe], pt), a.a);")
	t.check(hull_block >= 0 and else_at > hull_block and tint_at > else_at,
		"the clothing recolour sits in the non-hull branch, unmodified")
	t.check(not fb.substr(else_at).contains("hull_"), "no hull term reaches a body fragment")
	# every hull line of the vertex stage is under UNIT_HULL
	var vtx := src.substr(src.find("void vertex()"), fi - src.find("void vertex()"))
	var vi := vtx.find("hull_px")
	t.check(vi > vtx.find("#ifdef UNIT_HULL") and vtx.find("#ifdef UNIT_HULL") >= 0,
		"the vertex push is gated")
	# the sprite twin never writes depth or lights, and discards the art's own texels
	var ssrc := FileAccess.get_file_as_string("res://render/sprite_outline.gdshader")
	t.check(ssrc.contains("depth_draw_never") and ssrc.contains("unshaded")
		and ssrc.contains("discard"), "the sprite twin is unshaded, writes no depth and discards its own texels")

	# 3D renderer: off adds nothing; on chains two hull materials; off again frees them
	var UM = load("res://render/UnitModels.gd")
	var um = UM.new()
	if not um.load_unit("brave"):
		t.skipped += 1
		um.free()
		return
	t.check(um.mat.next_pass == null and not um.outline_on(), "outline off: the body material has no next pass")
	var shader_before: Shader = um.mat.shader
	um.set_outline(true)
	t.check(um.outline_on() and um.mat.next_pass != null
		and um.mat.next_pass.next_pass != null, "outline on: a colour hull then a dark hull hang off the body")
	t.check(um.mat.shader == shader_before, "the body shader is untouched by the outline")
	t.check(um.mat.next_pass.render_priority < um.mat.next_pass.next_pass.render_priority
		and um.mat.next_pass.render_priority > um.mat.render_priority, "body, then colour, then dark")
	var USP = load("res://render/UnitSprite.gd")
	t.check(USP.OUTLINE_STYLES.has(USP.OUTLINE_STYLE) and USP.outline_reach() <= 4.0,
		"the outline style is one of the table and no wider than the old 4 px")
	t.check(USP.outline_alpha_at(0.5) >= USP.outline_alpha_at(2.5) and USP.outline_alpha_at(USP.outline_reach() + 0.5) == 0.0,
		"the outline never gets stronger away from the person")
	um.set_outline(false)
	t.check(um.mat.next_pass == null and not um.outline_on(), "outline off again: the chain is gone")
	um.free()
