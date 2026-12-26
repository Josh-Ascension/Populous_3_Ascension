extends RefCounted
#
# A bitmap font converted from one of the engine's PSFB glyph banks.
#
# Generic on purpose: it reads ANY directory written in the fonts.json schema
# tools/convert_ui.py and tools/convert_menus.py share —
#
#   {"fonts": {"<id>": {"image": "x.png", "rects": {"<glyph>": [x, y, w, h]},
#                       "first_char": 32, "line_height": h, ...}}}
#
# so the panel's in-game fonts (gamedata/ui_fonts/) and the front-end menu
# fonts (gamedata/fe_fonts/) are drawn by the same code.
#
# A directory whose fonts.json says `"indexed": true` stores palette INDICES
# (R=G=B=index, alpha 0 = transparent) plus a sheet of palettes, one row per
# key in `palette_rows`; `load_font(dir, id, palette)` colours the strip with
# that row on load (default `default_palette`). The front-end fonts and the
# in-game menu fonts (gamedata/ig_fonts/, f00t<n>) are stored this way: the
# same art is drawn through the front end's palette or the level's
# (docs/formats/menu-system.md §5).
#
# The metrics are the engine's, not a typesetter's:
#   * a glyph is `char - 32`, CLAMPED to the bank (FUN_004fe270: `c - 0x20`,
#     below 0 -> 0, past the end -> the last glyph);
#   * a string's width is the plain sum of its glyphs' bank-entry widths — no
#     kerning, no spacing — and its height is the TALLEST glyph in it
#     (FUN_004fea70 via the font vtable's 0x516b80, which reads entry +4/+6);
#   * each glyph is blitted from its TOP-LEFT at the pen position (FUN_00459d00).
#
# Usage (no class_name — CLI runs cannot resolve one, see CLAUDE.md):
#   const BitmapFont = preload("res://ui/BitmapFont.gd")
#   var f = BitmapFont.load_font("res://gamedata/fe_fonts/", 6)
#   f.draw(self, Vector2(10, 10), "Continue Game", 1.0)

# What every drawer draws with. It holds the original strip, or (Ascension's
# `smooth_text` look, ui/SmoothFont.gd) the same strip redrawn larger, standing
# in at the original's size: rects, widths and drawing code are the same for both.
var texture: Texture2D
var rects := {}            # glyph index -> Rect2 (source rect in `texture`)
var count := 0
var first_char := 32
var line_height := 0
var meta := {}             # the font's own fonts.json entry, untouched

static var _cache := {}
static var smooth_on := false
static var _smoother: Node = null
var _plain: ImageTexture = null
var _smooth: ImageTexture = null
var _asked := false


# Null when the converted assets are missing — callers must cope, because a
# clean checkout without gamedata/ still has to boot.
static func load_font(dir: String, id: int, palette := ""):
	var key := "%s#%d#%s" % [dir, id, palette]
	if _cache.has(key):
		return _cache[key]
	var out = null
	var path := dir.path_join("fonts.json")
	if FileAccess.file_exists(path):
		var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
		if doc is Dictionary and (doc.get("fonts", {}) as Dictionary).has(str(id)):
			var f: Dictionary = doc["fonts"][str(id)]
			# Image.load_from_file, not load(): gamedata/ PNGs are not
			# imported in a CLI run (CLAUDE.md).
			var img := Image.load_from_file(dir.path_join(String(f.get("image", ""))))
			if img != null and not img.is_empty() and bool(doc.get("indexed", false)):
				img = colour_indexed(img, palette_row(dir, doc, palette))
			if img != null and not img.is_empty():
				out = (load("res://ui/BitmapFont.gd") as GDScript).new()
				out._plain = ImageTexture.create_from_image(img)
				out.texture = CanvasTexture.new()
				out._show()
				out.first_char = int(f.get("first_char", 32))
				out.line_height = int(f.get("line_height", img.get_height()))
				out.meta = f
				var rd: Dictionary = f.get("rects", {})
				for k in rd:
					var r: Array = rd[k]
					out.rects[int(k)] = Rect2(r[0], r[1], r[2], r[3])
				out.count = out.rects.size()
	_cache[key] = out
	return out


# The look: true = the smooth lettering. Live, for every font already loaded.
static func set_smooth(on: bool) -> void:
	if on == smooth_on:
		return
	smooth_on = on
	for k in _cache:
		if _cache[k] != null:
			_cache[k]._show()


# Put the strip the look wants into `texture`, asking for the smooth one the
# first time it is wanted. A run with no picture (the tests) never asks.
func _show() -> void:
	if smooth_on and _smooth == null and not _asked and DisplayServer.get_name() != "headless":
		_asked = true
		if _smoother == null:
			_smoother = (load("res://ui/SmoothFont.gd") as GDScript).new()
			_smoother.name = "SmoothFont"
			(Engine.get_main_loop() as SceneTree).root.add_child.call_deferred(_smoother)
		_smoother.ask(self, _plain.get_image())
	var use := smooth_on and _smooth != null
	texture.diffuse_texture = _smooth if use else _plain
	# The smooth strip chooses its own filter; the original's is the drawer's.
	texture.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS if use \
		else CanvasItem.TEXTURE_FILTER_PARENT_NODE


func smooth_ready(img: Image) -> void:
	_smooth = ImageTexture.create_from_image(img)
	_smooth.set_size_override(Vector2i(_plain.get_size()))
	_show()


# True once `texture` is showing the smooth strip.
func is_smooth() -> bool:
	return smooth_on and _smooth != null


# The palette for `key` from an indexed directory's sheet: 256 Colors, or
# empty when the sheet or the key is missing (the key falls back to the
# directory's default_palette).
static func palette_row(dir: String, doc: Dictionary, key: String) -> PackedColorArray:
	var out := PackedColorArray()
	var rows: Dictionary = doc.get("palette_rows", {})
	var k := key if rows.has(key) else String(doc.get("default_palette", ""))
	if not rows.has(k):
		return out
	var sheet := Image.load_from_file(dir.path_join(String(doc.get("palette_image", ""))))
	if sheet == null or sheet.is_empty():
		return out
	var row := int(rows[k])
	if row >= sheet.get_height():
		return out
	for i in range(mini(256, sheet.get_width())):
		out.append(sheet.get_pixel(i, row))
	return out


# Index image -> colour image through `pal`. Alpha is the index image's own
# (0 where the PSFB stream left index 0).
static func colour_indexed(img: Image, pal: PackedColorArray) -> Image:
	if pal.size() < 256:
		return img
	var src := img.duplicate() as Image
	src.convert(Image.FORMAT_RGBA8)
	var data := src.get_data()
	var lut := PackedByteArray()
	lut.resize(256 * 3)
	for i in range(256):
		lut[i * 3] = pal[i].r8
		lut[i * 3 + 1] = pal[i].g8
		lut[i * 3 + 2] = pal[i].b8
	for p in range(0, data.size(), 4):
		if data[p + 3] == 0:
			continue
		var v := data[p] * 3
		data[p] = lut[v]
		data[p + 1] = lut[v + 1]
		data[p + 2] = lut[v + 2]
	return Image.create_from_data(src.get_width(), src.get_height(), false,
		Image.FORMAT_RGBA8, data)


func glyph_of(code: int) -> int:
	return clampi(code - first_char, 0, maxi(count - 1, 0))


func glyph_size(code: int) -> Vector2i:
	var r: Rect2 = rects.get(glyph_of(code), Rect2())
	return Vector2i(int(r.size.x), int(r.size.y))


# (sum of widths, tallest glyph) — FUN_004fea70's measured box, in art pixels.
func measure(text: String) -> Vector2i:
	var w := 0
	var h := 0
	for i in range(text.length()):
		var s := glyph_size(text.unicode_at(i))
		w += s.x
		h = maxi(h, s.y)
	return Vector2i(w, h)


# Draw `text` with its top-left at `pos`, each art pixel `px` screen pixels.
func draw(ci: CanvasItem, pos: Vector2, text: String, px := 1.0,
		modulate := Color.WHITE) -> void:
	if texture == null:
		return
	var x := 0.0
	for i in range(text.length()):
		var g := glyph_of(text.unicode_at(i))
		var src: Rect2 = rects.get(g, Rect2())
		if src.size.x > 0.0 and src.size.y > 0.0:
			ci.draw_texture_rect_region(texture,
				Rect2(pos + Vector2(x, 0.0), src.size * px), src, modulate)
		x += src.size.x * px
