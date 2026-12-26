extends RefCounted
# OURS: the Ascension clouds' thickness (look key `sky_depth`,
# render/sky_backdrop.gdshader SKY_DEPTH): the key's wiring, when it is compiled
# in, the three cloud tones, and the sun the clouds are lit from.
const St = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")
const CloudLook = preload("res://render/CloudLook.gd")
const SkyBackdrop = preload("res://render/SkyBackdrop.gd")
const AscShade = preload("res://render/AscShade.gd")
const MainScript = preload("res://Main.gd")


func run(t) -> void:
	_setting(t)
	_compiled(t)
	_tones(t)
	_sun(t)


func _setting(t) -> void:
	t.check("sky_depth" in St.look_keys(), "sky_depth is a look key")
	t.eq(St.LOOK_FAITHFUL.get("sky_depth", "?"), "off", "sky_depth: off in Faithful")
	t.check(LookRows.row_for("sky_depth").is_empty(), "sky_depth has no row")
	t.check("sky_depth" in MainScript.LOOK_ENV_KEYS, "sky_depth applies live")
	var s = St.new()
	t.eq(s.sky_depth, "volume", "sky_depth: volume in Ascension")
	s.set_look("faithful")
	t.eq(s.sky_depth, "off", "...the Faithful look turns it off")
	s.set_look("ascension")
	t.eq(s.sky_depth, "volume", "...and back")
	var old = St.new()
	var cfg := ConfigFile.new()
	cfg.set_value("look", "values", {"sky_depth": "off"})
	old.load_look(cfg)
	t.eq(old.sky_depth, "volume", "a saved value cannot pin it off")


func _compiled(t) -> void:
	var lit: int = CloudLook.mode_of("lit")
	t.check("SKY_DEPTH" in SkyBackdrop.defines_for(true, 0, lit, true), "on + lit clouds: compiled in")
	t.check(not ("SKY_DEPTH" in SkyBackdrop.defines_for(true, 0, lit, false)), "off: compiled out")
	for style in ["original", "soft", "painterly", "cirrus"]:
		t.check(not ("SKY_DEPTH" in SkyBackdrop.defines_for(true, 0, CloudLook.mode_of(style), true)),
			"%s clouds: no depth" % style)
	t.eq(Array(SkyBackdrop.defines_for(true, 0, 0, true)), Array(SkyBackdrop.defines_for(true, 0, 0)),
		"the original's sky is built the same either way")
	# everything the key adds sits behind the define, declaration and call alike
	var depth := false
	var outside := 0
	var inside := 0
	for line in String(SkyBackdrop.SHADER.code).split("\n"):
		if line.begins_with("#ifdef SKY_DEPTH"):
			depth = true
		elif line.begins_with("#endif"):
			depth = false
		elif not line.strip_edges().begins_with("//"):
			for w in ["clouds_deep(", "cloud_shade", "cloud_mid", "cloud_sun", "cloud_back", "DEEP_"]:
				if line.contains(w):
					if depth:
						inside += 1
					else:
						outside += 1
	t.check(inside > 5, "the depth code is there (%d lines)" % inside)
	t.eq(outside, 0, "nothing of it is outside #ifdef SKY_DEPTH")


func _luma(c: Vector3) -> float:
	return 0.299 * c.x + 0.587 * c.y + 0.114 * c.z


func _tones(t) -> void:
	# a dark enough painted cloud is its own shade
	var lit := Color(0.9, 0.9, 0.9)
	var g := 0.9 * (CloudLook.SHADE_MIN + CloudLook.SHADE_MAX) * 0.5     # between the two limits (shares of lit): kept as painted
	var dark := Color(g, g, g)
	t.check((CloudLook.shades_of(lit, dark, Color(0, 0, 1))[0] as Vector3).is_equal_approx(Vector3(g, g, g)),
		"a dark painted cloud is its own shade")
	# every theme: shade < mid < lit, with enough between them to see
	var n := 0
	var bad := []
	for th in "0123456789abcdefghijklmnopqrstuvwxyz":
		if not FileAccess.file_exists("res://gamedata/backgrounds/dsky_%s_1.png" % th) \
				or not FileAccess.file_exists("res://gamedata/backgrounds/dsky_%s_b.png" % th):
			continue
		n += 1
		var p: Dictionary = CloudLook.palette_for(th, true)
		var base := Image.load_from_file("res://gamedata/backgrounds/dsky_%s_b.png" % th)
		var sky := base.get_pixel(base.get_width() / 2, base.get_height() / 4)
		var tones: Array = CloudLook.shades_of(CloudLook.as_drawn(p["lit"]),
			CloudLook.as_drawn(p["dark"]), sky)
		var a := _luma(tones[0])
		var b := _luma(tones[1])
		var c := _luma(tones[2])
		if not (a < b and b < c and a <= c * (CloudLook.SHADE_MAX + 0.001)
				and a >= c * (CloudLook.SHADE_MIN - 0.001)):
			bad.append(th)
	t.check(n >= 20, "the themes are there (%d)" % n)
	t.eq(bad, [], "every theme has three separate cloud tones")


func _sun(t) -> void:
	# The sun in view space, from the camera's own basis: x right, y ahead.
	var sun: Vector3 = AscShade.SUN_ONE          # north-east: +x, -z
	var r := sqrt(0.5)
	var north: Vector2 = MainScript.sky_sun_view(sun, Basis())       # looks along -z
	t.check(north.is_equal_approx(Vector2(r, r)), "facing north: the sun is ahead and right (%s)" % north)
	var south: Vector2 = MainScript.sky_sun_view(sun, Basis(Vector3.UP, PI))
	t.check(south.is_equal_approx(Vector2(-r, -r)), "facing south: behind and left (%s)" % south)
	var at_it: Vector2 = MainScript.sky_sun_view(sun, Basis(Vector3.UP, -PI / 4))
	t.check(at_it.is_equal_approx(Vector2(0, 1)), "facing north-east: straight ahead (%s)" % at_it)
	# a tilted camera agrees with a level one
	var tilt := Basis(Vector3.UP, -PI / 4) * Basis(Vector3.RIGHT, -0.4)
	t.check(MainScript.sky_sun_view(sun, tilt).is_equal_approx(Vector2(0, 1)), "...whatever the pitch")
