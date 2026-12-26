extends RefCounted
# OURS: the volumetric clouds (look key sky_depth=volume;
# render/sky_volume.gdshaderinc): the key's third value, that no other sky's
# shader text moves because of it, the noise file, and the anchored sheet.
const St = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")
const CloudLook = preload("res://render/CloudLook.gd")
const CloudVolume = preload("res://render/CloudVolume.gd")
const SkyBackdrop = preload("res://render/SkyBackdrop.gd")


func run(t) -> void:
	_setting(t)
	_compiled(t)
	_noise(t)
	_anchored(t)
	_lift(t)


# Clouds are lifted only where the sky is nearly as bright as they are.
func _lift(t) -> void:
	var lit := Color(0.8, 0.8, 0.8)
	t.eq(CloudLook.lift_for(lit, Color(0.2, 0.2, 0.2)), 0.0, "a dark sky: no lift")
	var mid := CloudLook.lift_for(lit, Color(0.4, 0.4, 0.4))
	t.check(mid > 0.25 and mid < CloudLook.LIFT_MAX, "a sky half as bright: lifted")
	t.eq(CloudLook.lift_for(lit, Color(0.7, 0.7, 0.7)), CloudLook.LIFT_MAX, "a bright sky: the most")
	t.eq(CloudLook.lift_for(lit, Color(0.9, 0.9, 0.9)), 0.0, "clouds darker than the sky stay dark")


func _setting(t) -> void:
	var s = St.new()
	for v in [["volume", "volume"], ["on", "on"], ["1", "on"], ["off", "off"], ["junk", "off"]]:
		s._apply_gfx_kv("sky_depth", v[0])
		t.eq(s.sky_depth, v[1], "sky_depth=%s reads as %s" % v)
	t.eq(St.new().sky_depth, "volume", "3D clouds are the Ascension default")
	s._apply_gfx_kv("sky_depth", "volume")
	s.set_look("faithful")
	t.eq(s.sky_depth, "off", "Faithful has no volume")
	s.set_look("ascension")
	t.eq(s.sky_depth, "volume", "...and the flip back restores it")
	t.check(LookRows.row_for("sky_depth").is_empty(), "no menu row")


func _compiled(t) -> void:
	var lit: int = CloudLook.mode_of("lit")
	var vol := SkyBackdrop.defines_for(true, 0, lit, true, true)
	t.check("SKY_VOLUME" in vol and "SKY_DEPTH" in vol, "volume: compiled in, over SKY_DEPTH's tones")
	t.check(not ("SKY_VOLUME" in SkyBackdrop.defines_for(true, 0, lit, true)), "on: not compiled")
	for style in ["original", "soft", "painterly", "cirrus"]:
		t.check(not ("SKY_VOLUME" in SkyBackdrop.defines_for(true, 0, CloudLook.mode_of(style), true, true)),
			"%s clouds: no volume" % style)
	var base: String = SkyBackdrop.SHADER.code
	t.check(not base.contains("vol_") and not base.contains("sky_volume"),
		"the shared shader file carries nothing of it")
	# on / off: exactly the file and its defines
	for depth in [true, false]:
		var d := SkyBackdrop.defines_for(true, 0, lit, depth)
		var inject := ""
		for n in d:
			inject += "\n#define " + n
		t.eq(SkyBackdrop.specialised(d).code, base.replace("shader_type sky;", "shader_type sky;" + inject),
			"depth=%s: the text is the file plus its defines" % depth)
	var code: String = SkyBackdrop.specialised(vol).code
	# The first-launch preparation keeps this shader's whole text (tools/shader_manifest.sh).
	var listed := false
	for e in JSON.parse_string(FileAccess.get_file_as_string("res://ascension_data/shader_manifest.json")):
		listed = listed or str(e.get("code", "")) == code
	t.check(listed, "the graphics preparation list has today's sky (else rerun tools/shader_manifest.sh)")
	t.eq(code.count(SkyBackdrop.VOLUME_NEW), 1, "the volume is drawn")
	t.eq(code.count(SkyBackdrop.VOLUME_CALL), 0, "...in place of the four layers")
	t.check(code.find("sky_volume.gdshaderinc") > code.find("vec3 deep_tone(")
		and code.find("sky_volume.gdshaderinc") < code.find("void sky()"),
		"the include sits after what it uses and before its call")
	t.eq(code.replace(SkyBackdrop.VOLUME_INC, "").replace(SkyBackdrop.VOLUME_NEW, SkyBackdrop.VOLUME_CALL),
		SkyBackdrop.specialised(vol.slice(0, -1)).code.replace("#define SKY_DEPTH", "#define SKY_DEPTH\n#define SKY_VOLUME"),
		"nothing else differs")


func _noise(t) -> void:
	t.eq(CloudVolume.levels(CloudVolume.SHAPE).size(), 8, "128 has eight mip levels")
	t.eq(CloudVolume.levels(CloudVolume.SHAPE)[-1], Vector3i.ONE, "...down to one voxel")
	var img := Image.load_from_file(CloudVolume.PATH)
	t.check(img != null, "the noise file is there")
	if img == null:
		return
	img.convert(Image.FORMAT_L8)
	var raw := img.get_data()
	var n := CloudVolume.bytes_of(CloudVolume.SHAPE) + CloudVolume.bytes_of(CloudVolume.DETAIL)
	t.check(raw.size() >= n and raw.size() < n + img.get_width(), "it holds both tiles and no more (%d)" % raw.size())
	# rank-equalised: a threshold is a share of the volume
	var over := 0
	var voxels := CloudVolume.SHAPE.x * CloudVolume.SHAPE.y * CloudVolume.SHAPE.z
	for i in range(0, voxels, 7):
		over += int(raw[i] > 191)
	t.check(absf(over / (voxels / 7.0) - 0.25) < 0.02, "a quarter of the shape is over 0.75")
	# it tiles in x: the wrap is no sharper than the inside
	var wrap := 0.0
	var inner := 0.0
	for row in range(0, 128 * 32, 5):
		wrap += absf(raw[row * 128] - raw[row * 128 + 127])
		inner += absf(raw[row * 128 + 63] - raw[row * 128 + 64])
	t.check(wrap < inner * 1.4, "no seam across x (%d against %d)" % [wrap, inner])
	var tex: Array = CloudVolume.textures()
	t.eq(tex.size(), 2, "both textures build")
	t.eq([tex[0].get_width(), tex[0].get_height(), tex[0].get_depth()], [128, 128, 32], "the shape's size")


func _anchored(t) -> void:
	# The sheet is fixed to the map: a camera path that comes back finds the same
	# sky, and the bearing is the camera's own.
	var sky = SkyBackdrop.new()
	sky.wind = false
	sky.anchored = true
	sky.advance(Vector2(10, 20), 0.5)
	t.check(sky.offset_texels().is_equal_approx(Vector2(40, 80)), "four texels a cell from the map's origin")
	sky.advance(Vector2(15, 20), 2.0)
	t.check(sky.offset_texels().is_equal_approx(Vector2(60, 80)), "east is east at any bearing")
	t.check(absf(sky.angle_rad() - 2.0) < 1e-4, "the sheet turns with the camera")
	sky.wind = true
	sky.advance(Vector2(15, 20), 2.0, 1.0)
	t.check(sky.offset_texels().is_equal_approx(
		Vector2(60 - SkyBackdrop.WIND_X / 128.0, 80 - SkyBackdrop.WIND_Z / 128.0)), "the wind is the engine's")
	# the engine's own sky is untouched: half the turn
	var old = SkyBackdrop.new()
	old.advance(Vector2(10, 20), 0.0)
	old.advance(Vector2(10, 20), 1.0)
	t.check(absf(old.angle_rad() - 0.5) < 1e-3, "without it the sheet turns half as far")
