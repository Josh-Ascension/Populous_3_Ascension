extends RefCounted
# OURS: the smooth lettering (ui/SmoothFont.gd, look key `smooth_text`): the same
# letters in the same places, larger, and the original's own strip in Faithful.
const SmoothFont = preload("res://ui/SmoothFont.gd")
const BitmapFont = preload("res://ui/BitmapFont.gd")
const St = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")


func run(t) -> void:
	_setting(t)
	_scale2x(t)
	_split(t)
	_strip(t)


func _setting(t) -> void:
	t.check("smooth_text" in St.look_keys(), "smooth_text is a look key")
	t.eq(St.LOOK_FAITHFUL.get("smooth_text", "?"), "off", "smooth_text: Faithful keeps the original's pixels")
	t.check(LookRows.row_for("smooth_text").is_empty(), "smooth_text has no row")
	var s = St.new()
	t.eq(s.smooth_text, "on", "smooth_text: on in Ascension")
	s.set_look("faithful")
	t.eq(s.smooth_text, "off", "...the Faithful look turns it off")
	s.set_look("ascension")
	t.eq(s.smooth_text, "on", "...and back")


func _scale2x(t) -> void:
	# A diagonal step: the corner between two set pixels is filled in.
	var m := PackedByteArray([255, 0, 0, 255])
	var o := SmoothFont.scale2x(m, 2, 2)
	t.eq(o.size(), 16, "scale2x: four pixels for one")
	var solid := PackedByteArray([255, 255, 255, 255])
	t.eq(SmoothFont.scale2x(solid, 2, 2).count(255), 16, "scale2x: a solid block stays solid")
	var none := PackedByteArray([0, 0, 0, 0])
	t.eq(SmoothFont.scale2x(none, 2, 2).count(0), 16, "scale2x: nothing stays nothing")
	# An L of three: the inner corner's own pixel is rounded, the L is kept.
	var l := PackedByteArray([0, 255, 0, 255, 255, 0, 0, 0, 0])
	var lo := SmoothFont.scale2x(l, 3, 3)
	t.eq(lo[0 * 6 + 0], 0, "scale2x: the far corner stays empty")
	t.eq(lo[1 * 6 + 1], 255, "scale2x: the corner between two neighbours is filled")


func _split(t) -> void:
	# white, a known shadow colour, empty
	var d := PackedByteArray([255, 255, 255, 255, 0x1b, 0x17, 0x0f, 255, 0, 0, 0, 0])
	var m := SmoothFont.split(d)
	t.eq(m[0], PackedByteArray([255, 255, 0]), "split: everything drawn")
	t.eq(m[1], PackedByteArray([255, 0, 0]), "split: the face without its shadow")
	var one := PackedByteArray([200, 180, 90, 255, 190, 170, 90, 255])
	t.eq(SmoothFont.split(one)[1], PackedByteArray([255, 255]), "split: one brightness is all face")


func _strip(t) -> void:
	var f = BitmapFont.load_font("res://gamedata/ui_fonts/", 4)
	t.check(f != null, "the small panel font is there")
	if f == null:
		return
	var was: bool = BitmapFont.smooth_on
	var src: Image = f._plain.get_image()
	var k := SmoothFont.scale_for(src.get_height())
	var out := SmoothFont.smooth(src)
	t.eq(out.get_size(), src.get_size() * k, "the smooth strip is the strip, %d times larger" % k)
	# Every letter keeps its place and its weight: the ink in each glyph's cell.
	var worst := 0.0
	for g in range(1, 95):
		var r: Rect2 = f.rects.get(g, Rect2())
		if r.size.x < 1.0 or r.size.y < 1.0:
			continue
		var a := _ink(src, Rect2i(r))
		if a < 6.0:
			continue
		var b := _ink(out, Rect2i(Rect2(r.position * k, r.size * k))) / float(k * k)
		worst = maxf(worst, absf(b - a) / a)
	t.check(worst < 0.25, "every letter keeps its ink where it was (worst %.0f%%)" % (worst * 100.0))
	# The swap: same texture object, same size, so no drawer notices.
	var tex = f.texture
	BitmapFont.set_smooth(false)
	t.check(f.texture.diffuse_texture == f._plain, "off: the original's own strip")
	BitmapFont.set_smooth(true)
	t.check(f.texture.diffuse_texture == f._plain, "on, not ready yet: still the original's strip")
	f.smooth_ready(out)
	t.check(f.is_smooth() and f.texture.diffuse_texture == f._smooth, "ready: the smooth strip")
	t.check(f.texture == tex and Vector2(f.texture.get_size()) == Vector2(f._plain.get_size()),
		"...standing in at the original's size")
	BitmapFont.set_smooth(false)
	t.check(f.texture.diffuse_texture == f._plain, "and back, live")
	f._smooth = null
	BitmapFont.set_smooth(was)


func _ink(img: Image, r: Rect2i) -> float:
	var n := 0.0
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			n += img.get_pixel(x, y).a
	return n
