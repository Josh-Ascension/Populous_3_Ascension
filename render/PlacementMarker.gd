extends Node3D
#
# THE BUILDING PLACEMENT MARKER — the outline the original draws under a
# building you are about to place.
#
# 2026-10-12: THE ART BELOW IS READ WRONG, the case table is right. BL320's
# marker tiles are ALPHA MASKS (high nibble an AL0 colour block, low nibble a
# 4-bit opacity; D3DPopTB.exe table 0x005d2910, blit FUN_0042fb30), not palette
# colours — which is why this drew "a thick olive band with a dark rim".
# render/GroundMarkers.gd draws the same marker correctly in the terrain shader
# and uses `case_tile` / `corner_uv` / `anchor_rotation` from here; the sheet
# and mesh below are unused. docs/formats/ground-markers.md.
#
# Self-contained: hand it the world, the hovered cell, the building's footprint
# and a per-cell buildable predicate, and it draws the engine's own marker.
#
#   var marker = PlacementMarker.new()
#   marker.setup(self, world, theme)
#   marker.set_buildable(func(x, y): return _cell_buildable(x, y))
#   marker.show_at(gx, gy, PlacementMarker.rect_footprint(3, 3), Vector2i(1, 1), angle)
#   marker.refresh()                       # after any camera move
#   marker.hide_marker()
#
# Everything below is decoded from D3DPopTB.exe (cross-checked against
# popTB.exe, the software twin) — CLAUDE.md rule 7. Nothing is fitted to a
# screenshot. The chalk-stain outline this replaces was: an invented ring of
# wobbled vertices, hashed per cell so the rim looked like spilt lime. The playtester
# rejected it three times ("not a neat rectangle, rough edges, not a consistent
# colour"), and was describing the difference between a guess and this.
#
# --- IT IS A CELL FLAG, NOT A DECAL OR A SPRITE ------------------------------
#
# Three earlier sessions hunted for a chalk SPRITE and found nothing, because
# the marker is two bits in the 16-byte terrain cell record at 0x8a03e4:
#
#   0x0080  PLANNED — this cell is inside the pending footprint
#   0x0100  BLOCKED — ...and something refuses the placement here
#   0x0800  ANCHOR  — the footprint's own anchor cell (draws the arrow)
#   0x0010  dirty, so the tile is rebuilt
#
# WRITER `FUN_004b9190`. It walks the shape record at `DAT_0059df3c +
# shape*0x30` (+0 width, +1 height, +2/+3 origin offset, +6/+7 anchor offset,
# +0x2c -> the footprint mask array, bit 0 = this cell is in the footprint) and
# per cell: mode 0 sets 0x90 and clears 0x100, then runs the buildable test
# `FUN_0044ee50` and sets 0x100 on failure; mode 1 clears 0x80/0x100/0x800.
# It runs EVERY FRAME from `FUN_004b8f50` while the cursor mode
# (`DAT_0089c6e7`) is 7 — clear at the old cell, copy the cell under the
# cursor, set at the new one. There is no decay and no fade: it is undone
# explicitly, which is why the marker never lags the cursor by a frame.
#
# The engine has a SECOND blocking route we do not model: a footprint-level
# condition (`local_c`, fed by FUN_0044eca0 / FUN_00518200) re-walks the
# footprint at the end of mode 0 and sets 0x100 on every cell. So the original
# shows both a partially-red footprint (per-cell failures) and an all-red one
# (footprint-level refusal). `set_blocked_all(true)` reproduces the second.
#
# --- THE OUTLINE IS MARCHING SQUARES (`FUN_00474ba0`) ------------------------
#
# Reached from the terrain quad emitter `FUN_0046d070` at 0x46d8cd, which
# passes `cell_flags & 0x180` as the mask. It recovers the cell's coordinate
# from the pointer, tests the four ORTHOGONAL neighbours against that same
# mask — (x, y-1) -> bit 0, (x+1, y) -> bit 1, (x, y+1) -> bit 2,
# (x-1, y) -> bit 3, set when the neighbour is NOT in the region — and a
# 16-case switch picks a tile id plus a quarter-turn. If all four are present
# it tests the four DIAGONALS (-x-y 0x10, +x-y 0x20, -x+y 0x40, +x+y 0x80)
# for the inside-corner pieces, and otherwise draws the plain fill. Everything
# here is written in grid deltas rather than compass names on purpose: this
# project's GlobeMesh calls increasing grid y NORTH and the original's own map
# calls it south, and one wrong compass word would outlive this comment.
# Wrapping is free: the engine steps a packed
# (x*2, y*2) byte pair, so ±1 cell is ±2 on a byte and the torus wrap is the
# byte overflow.
#
# That is why an L-shaped or a 2x5 footprint comes out as a real region
# outline with square corners, and why the marker has ONE consistent colour:
# it is a texture, not a painted gradient.
#
# --- THE ART WAS ALREADY IN gamedata/ ----------------------------------------
#
# The tile id is offset by the style: +0x30 for PLANNED, +0x40 for BLOCKED,
# nothing for the 0x1000 marker class, +0x30 again for 0x400. Those land on
# BL320 rows 0/1, 6/7 and 8/9 — the "seven decals" `docs/formats/landscape.md`
# recorded next to each ground row. They are not decals: rows 0, 6 and 8 are
# THREE COLOUR VARIANTS OF THIS MARKER SET, and the slot order is the
# marching-squares case order:
#
#   id 0  two adjacent inside corners     id 4  one inside corner
#   id 1  four inside corners             id 5  one straight edge
#   id 2  two opposite edges (a strip)    id 6  an outside corner
#   id 3  three edges (a spur)            id 7  a closed ring (isolated)
#   id 15 the plain fill (interior)  <- row+1 slot 7: tiles 15 / 63 / 79
#
# So the original's own artwork ships in `gamedata/landscape/terrain_<x>.png`
# and this module samples it directly. No converter change was needed.
#
# --- WHICH WAY UP -------------------------------------------------------------
#
# The engine assigns UVs from a 4-entry table at `DAT_005a2f30` (0x18 bytes
# each: three (u,v) pairs at 0x1fffff = 1.0), one per quarter turn, and the
# quad's diagonal-split bit rotates it back by one because the split changes
# the poly's VERTEX ORDER. We assign UVs per geometric corner instead, so the
# split correction has no analogue here and is deliberately not ported.
#
# Rotation r maps the tile's own TOP edge to a grid direction, and the whole
# family carries one fixed mirror (a = cell-local +x, b = cell-local +y):
#
#   r  TOP is   RIGHT is    u(a, b)   v(a, b)
#   0  +y       +x          a         1 - b
#   1  -x       +y          b         a
#   2  -y       -x          1 - a     b
#   3  +x       -y          1 - b     1 - a
#
# THE CHIRALITY CAME OFF THE ART, because the case table alone cannot pin it
# (mirror the world and the table still agrees with itself — the same trap as
# the unit-sprite banks). Five shapes agree independently at r = 0: id 5's bar
# is on the tile's top edge and its case is "+y missing"; id 6 borders TOP and
# RIGHT and its case is "+x and +y"; id 4's single arc is in the TOP-RIGHT
# corner and its case is the +x+y diagonal; id 2's bars are left/right against
# "+x and -x"; and id 0's two arcs are in the two TOP corners, which was
# PREDICTED from the table's 0xc0 case before the tile was looked at, and is
# what tile 48 draws. test_placement_marker re-measures all of it.
#
# --- COLOUR (`FUN_00474ba0` + the D3D vertex builder at 0x46a8ab) ------------
#
# Each vertex carries a colour dword at poly+0x16/+0x2a/+0x3e. The display
# list's type-8 arm reads it as: if the TOP BYTE is non-zero the dword is a
# literal D3DCOLOR (0xAARRGGBB); otherwise it is a shade level, and 0x20 = 32
# produces ARGB(255,255,255,255) with no specular. The poly clone
# `FUN_0046eb80` writes 0x20 by default, so a PLANNED marker draws the tile
# UNMODULATED — one flat colour, no fade, no per-cell noise.
#
# Blocked is the SAME geometry and the SAME tile: the D3D build subtracts
# 0x10 to come back into the 0x30 band and writes 0xffff2020 = (255, 32, 32)
# into the three vertex colours instead. (The software renderer does not: it
# draws the +0x40 band, i.e. BL320 row 8's own colour variant. We follow the
# D3D build, which is the one this project targets.) The modulate happens in
# 8-bit fixed-function D3D, i.e. in sRGB units, so the red state is baked here
# by multiplying the tile BYTES rather than by tinting in Godot's linear
# albedo — same numbers the original's rasteriser produces.
#
# --- THE ANCHOR ARROW --------------------------------------------------------
#
# A cell with 0x800 draws tile 0xf2 = 242 (a gold arrowhead pointing at the
# tile's BOTTOM edge) INSTEAD of its outline piece, at rotation
# (6 - orientation) & 3 — so orientation 0 points along +y, 1 along +x,
# 2 along -y, 3 along -x. The orientation is byte +0x0a of the selected build
# slot's record (`DAT_005a885a`, stride 0x12 — the same table whose +8 holds
# the building type that `FUN_004b8f50` passes to the writer), and it is the
# byte the writer uses to pick which of the four per-orientation shape records
# to walk. Shipped as 0 in the static table; the player rotates it at runtime.
#
# --- WHAT IS NOT DECODED -----------------------------------------------------
#
# * The poly's translucency byte at +0x43 = 0x1f. The D3D display list reads
#   +0x43 exactly once (0x46b30d, in the type-27 terrain arm, as a skip test)
#   and the type-8 arm ignores it, so it is a SOFTWARE-renderer field. We draw
#   the marker opaque, which is what the D3D build does.
# * The footprint shapes themselves (`SHAPES.DAT` record 0x30, mask at +0x2c).
#   Callers pass a footprint; `rect_footprint` covers the rectangular ones.
#   `DAT_0059df3c` IS decoded (docs/formats/building-footprints.md: box w/h with
#   a gutter, origin in half-cells, mask bit 0x02 = mine; gamedata/
#   footprints.json, used by sim/Buildings.gd) — a caller wanting a real
#   building builds its offsets from there (docs/engine/decodes/
#   render_ui_r1.md 2). The live marker is render/GroundMarkers.gd.

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")

const ATLAS_DIR := "res://gamedata/landscape/"
const ATLAS_COLS := 8            # terrain.json: 8 x 32 tiles of 32 px
const TILE := 32
const GUTTER := 1
const CELL := TILE + GUTTER * 2  # 34, the converter's padded cell

# Style offsets, from the flag test at 0x474ef4..0x474f1a.
const STYLE_PLANNED := 0x30      # cell flag 0x80  -> BL320 rows 6/7
# The software renderer's blocked style is +0x40 (cell flag 0x100 -> BL320
# rows 8/9). The D3D build, which this port follows (see COLOUR above), draws
# a blocked cell from the PLANNED band and tints it red, so no code here
# selects the +0x40 band; `atlas_tile`'s style argument stays general.
const TILE_FILL := 0x0f          # the interior case; +0x30 -> tile 63
const TILE_ANCHOR := 0xf2        # 242, the orientation arrow

# 0xffff2020 at 0x475061, an ARGB D3DCOLOR, applied by the fixed-function
# MODULATE — i.e. multiplied into the 8-bit texel, not in linear light.
const BLOCKED_RGB := Vector3i(255, 32, 32)

# The marker sits ON the ground; this lifts it clear of z-fighting with the
# terrain quad it exactly covers. Not an engine constant — the original draws
# the marker INSTEAD of the ground tile, so it needs no offset at all.
const LIFT := 0.02

# Sheet layout: 16 slots per row, cell 34 like the source atlas, so a tile id
# 0..15 indexes a column directly. Row 0 is the plain art, row 1 the arrow.
const SHEET_SLOTS := 16
const SHEET_ROWS := 2

# --- shared, built once per theme --------------------------------------------
static var _sheets: Dictionary = {}      # theme -> [plain, red] ImageTextures


# The nine tiles the marker can ask for, in the engine's own id order.
static func marker_tile_ids() -> Array:
	return [0, 1, 2, 3, 4, 5, 6, 7, TILE_FILL]


# The atlas tile a marching-squares id resolves to for a style offset.
static func atlas_tile(id: int, style := STYLE_PLANNED) -> int:
	return id + style


# The engine's case table, verbatim (`FUN_00474ba0` 0x474c4a..0x474ef4).
#
# `orth` is the mask of MISSING orthogonal neighbours (1 N, 2 E, 4 S, 8 W),
# `diag` the mask of missing diagonals (0x10 NW, 0x20 NE, 0x40 SW, 0x80 SE);
# diag is only consulted when every orthogonal neighbour is present, exactly
# as the engine does. Returns [tile_id, rotation].
static func case_tile(orth: int, diag: int) -> Array:
	match orth:
		3:  return [6, 3]
		5:  return [2, 1]
		6:  return [6, 0]
		7:  return [3, 1]
		9:  return [6, 2]
		10: return [2, 0]
		11: return [3, 0]
		12: return [6, 1]
		13: return [3, 3]
		14: return [3, 2]
		15: return [7, 0]
	# The default arm only ever sees 0, 1, 2, 4 or 8.
	if orth & 1:
		return [5, 2]
	if orth & 2:
		return [5, 3]
	if orth & 4:
		return [5, 0]
	if orth & 8:
		return [5, 1]
	# Fully surrounded: the inside corners.
	match diag & 0xf0:
		0x10: return [4, 2]
		0x20: return [4, 3]
		0x30: return [0, 2]
		0x40: return [4, 1]
		0x50: return [0, 1]
		0x80: return [4, 0]
		0xa0: return [0, 3]
		0xc0: return [0, 0]
		0xf0: return [1, 0]
	return [TILE_FILL, 0]


# UVs for the tile's four corners under a quarter-turn, in tile-local 0..1.
# `a` is cell-local +x and `b` cell-local +y — see the header's table.
static func corner_uv(rot: int, a: float, b: float) -> Vector2:
	match rot & 3:
		0: return Vector2(a, 1.0 - b)
		1: return Vector2(b, a)
		2: return Vector2(1.0 - a, b)
		3: return Vector2(1.0 - b, 1.0 - a)
	return Vector2(a, b)


# The arrow's quarter-turn for a building orientation, from
# `((split == 0) - orientation) + 5` at 0x474fdc with the split correction
# folded out (we assign UVs per corner, not per vertex index).
static func anchor_rotation(orient: int) -> int:
	return (6 - (orient & 3)) & 3


# Offsets for a w x h rectangular footprint whose origin offset is the
# engine's shape record +2/+3. Defaults to centring on the hovered cell,
# which is what a 3x3 hut does.
static func rect_footprint(w: int, h: int, ox := -1, oy := -1) -> Array:
	var offx := ox if ox >= 0 else w / 2
	var offy := oy if oy >= 0 else h / 2
	var out: Array = []
	for y in range(h):
		for x in range(w):
			out.append(Vector2i(x - offx, y - offy))
	return out


# --- art ---------------------------------------------------------------------

static func atlas_path(theme: String) -> String:
	return ATLAS_DIR + "terrain_%s.png" % theme


# [plain, red] sheets for a theme, or [] if the atlas has not been converted.
static func sheets(theme := "0") -> Array:
	if _sheets.has(theme):
		return _sheets[theme]
	var path := atlas_path(theme)
	if not FileAccess.file_exists(path):
		push_warning("Missing %s — run tools/convert_landscape.py" % path)
		_sheets[theme] = []
		return []
	var atlas := Image.load_from_file(path)
	if atlas == null:
		_sheets[theme] = []
		return []
	atlas.convert(Image.FORMAT_RGBA8)
	var sheet := Image.create(SHEET_SLOTS * CELL, SHEET_ROWS * CELL, false,
		Image.FORMAT_RGBA8)
	sheet.fill(Color(0, 0, 0, 0))
	for id in marker_tile_ids():
		_blit_tile(atlas, sheet, atlas_tile(id, STYLE_PLANNED), id, 0)
	_blit_tile(atlas, sheet, TILE_ANCHOR, 0, 1)
	_alpha_bleed(sheet)
	_clamp_gutters(sheet)
	var plain := ImageTexture.create_from_image(sheet)
	var red := ImageTexture.create_from_image(_modulate(sheet, BLOCKED_RGB))
	_sheets[theme] = [plain, red]
	return _sheets[theme]


# Copy one 32x32 atlas tile into a sheet slot, gutter left for _clamp_gutters.
static func _blit_tile(atlas: Image, sheet: Image, n: int, slot: int,
		row: int) -> void:
	var src := Rect2i((n % ATLAS_COLS) * CELL + GUTTER,
		(n / ATLAS_COLS) * CELL + GUTTER, TILE, TILE)
	sheet.blit_rect(atlas, src,
		Vector2i(slot * CELL + GUTTER, row * CELL + GUTTER))


# Give every transparent texel the colour of its nearest opaque neighbour.
# Index 0 in BL320 is a real dark colour (13,15,6 under theme c), so a linear
# filter across an alpha edge would drag the art toward near-black and ring
# every corner piece with a dark fringe — the same failure the converter's own
# gutter exists to prevent, one level down. Alpha is untouched.
static func _alpha_bleed(img: Image) -> void:
	var w := img.get_width()
	var h := img.get_height()
	# One step is enough: a linear filter never reaches past one texel.
	var src: Image = img.duplicate()
	for y in range(h):
		for x in range(w):
			if src.get_pixel(x, y).a > 0.0:
				continue
			var acc := Color(0, 0, 0, 0)
			var n := 0
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					if dx == 0 and dy == 0:
						continue
					var nx := x + dx
					var ny := y + dy
					if nx < 0 or ny < 0 or nx >= w or ny >= h:
						continue
					var c := src.get_pixel(nx, ny)
					if c.a <= 0.0:
						continue
					acc += c
					n += 1
			if n > 0:
				img.set_pixel(x, y,
					Color(acc.r / n, acc.g / n, acc.b / n, 0.0))


# Replicate each slot's edge texels into its 1 px border, so a quad textured
# 0..1 across the tile blends the edge texel with a copy of ITSELF. The source
# atlas wraps its gutter instead (right for a repeating ground tile, wrong
# here: adjacent cells draw DIFFERENT marker pieces, so a wrapped gutter drew
# a hairline of foreign art along every cell join).
static func _clamp_gutters(img: Image) -> void:
	for row in range(SHEET_ROWS):
		for slot in range(SHEET_SLOTS):
			var ox := slot * CELL
			var oy := row * CELL
			for i in range(CELL):
				var xi: int = clampi(i, GUTTER, GUTTER + TILE - 1)
				img.set_pixel(ox + i, oy, img.get_pixel(ox + xi, oy + GUTTER))
				img.set_pixel(ox + i, oy + CELL - 1,
					img.get_pixel(ox + xi, oy + GUTTER + TILE - 1))
			for i in range(CELL):
				var yi: int = clampi(i, GUTTER, GUTTER + TILE - 1)
				img.set_pixel(ox, oy + i, img.get_pixel(ox + GUTTER, oy + yi))
				img.set_pixel(ox + CELL - 1, oy + i,
					img.get_pixel(ox + GUTTER + TILE - 1, oy + yi))


# The engine's fixed-function MODULATE: an 8-bit multiply, in stored (sRGB)
# units. Doing it in Godot's linear albedo instead would come out far darker.
static func _modulate(src: Image, rgb: Vector3i) -> Image:
	var out := Image.create(src.get_width(), src.get_height(), false,
		Image.FORMAT_RGBA8)
	for y in range(src.get_height()):
		for x in range(src.get_width()):
			var c := src.get_pixel(x, y)
			# Whole numbers, cut off as the original's 8-bit multiply does it:
			# set_pixel cut fractions off itself until Godot 4.8, which rounds.
			out.set_pixel(x, y, Color8(c.r8 * rgb.x / 255, c.g8 * rgb.y / 255,
				c.b8 * rgb.z / 255, c.a8))
	return out


# UV rect of a sheet slot, inset to the tile's own 32x32 (the gutter is there
# for the filter, not to be sampled directly).
static func slot_rect(slot: int, row: int) -> Rect2:
	var w := float(SHEET_SLOTS * CELL)
	var h := float(SHEET_ROWS * CELL)
	return Rect2(float(slot * CELL + GUTTER) / w, float(row * CELL + GUTTER) / h,
		float(TILE) / w, float(TILE) / h)


# --- instance ----------------------------------------------------------------
var _mesh: MeshInstance3D
var _world: PopWorld = null
var _mat_plain: StandardMaterial3D
var _mat_red: StandardMaterial3D
var _buildable: Callable = Callable()
var _blocked_all := false
var _cells: Array = []            # Vector2i, absolute grid cells (wrapped)
var _cell_set: Dictionary = {}    # y*SIZE + x -> true, the outlined region
var _anchor := Vector2i(-1, -1)   # absolute cell, or (-1,-1) for none
var _orient := 0
var _shown := false
var _ready_ok := false


# Attach to a parent node. `theme` is the level's landscape theme letter.
func setup(parent: Node3D, w: PopWorld, theme := "0") -> bool:
	_world = w
	var s := sheets(theme)
	if s.is_empty():
		return false
	_mat_plain = _make_material(s[0])
	_mat_red = _make_material(s[1])
	_mesh = MeshInstance3D.new()
	_mesh.mesh = ImmediateMesh.new()
	_mesh.visible = false
	# The marker hugs terrain the vertex shader has not dropped (we drop it on
	# the CPU through cell_pos_f), so it needs no cull margin of its own — but
	# it is rebuilt whenever the camera moves, like everything else standing
	# on the flat world.
	_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mesh)
	parent.add_child(self)
	_ready_ok = true
	return true


func _make_material(tex: ImageTexture) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_texture = tex
	# Index 0 in the source art is transparent; the corner and ring tiles are
	# mostly it. Alpha blending (not a scissor) keeps the filtered edge smooth.
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	# No mipmaps: the sheet's 1 px gutter cannot survive minification, and the
	# original had none either.
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	return m


# The per-cell buildable test. Callable(x: int, y: int) -> bool; an empty
# Callable means nothing is blocked.
func set_buildable(f: Callable) -> void:
	_buildable = f


# The engine's footprint-level refusal: every cell goes red at once.
func set_blocked_all(v: bool) -> void:
	_blocked_all = v


func is_shown() -> bool:
	return _shown and _ready_ok


# Absolute cells currently marked (for tests and for the caller's own logic).
func cells() -> Array:
	return _cells.duplicate()


# Place the marker. `footprint` is an array of Vector2i offsets from (gx, gy)
# — see rect_footprint. `anchor_off` is one of those offsets (the cell that
# draws the arrow), or null for no arrow. `angle` is the raw level-file
# orientation (2048 to a turn), the same number Main hands
# _place_building_node; the engine's own `sar eax, 9` turns it into 0..3.
func show_at(gx: int, gy: int, footprint: Array, anchor_off = null,
		angle := 0) -> void:
	set_region(gx, gy, footprint, anchor_off, angle)
	if _ready_ok:
		_rebuild()


# The region alone, with no mesh: everything show_at does except drawing, so
# the case logic can be tested without a scene, an atlas or a viewport.
func set_region(gx: int, gy: int, footprint: Array, anchor_off = null,
		angle := 0) -> void:
	_cells.clear()
	_cell_set.clear()
	for off in footprint:
		var o: Vector2i = off
		var c := Vector2i(PopWorld.wrapc(gx + o.x), PopWorld.wrapc(gy + o.y))
		_cells.append(c)
		_cell_set[_key(c.x, c.y)] = true
	_anchor = Vector2i(-1, -1)
	if anchor_off != null:
		var a: Vector2i = anchor_off
		_anchor = Vector2i(PopWorld.wrapc(gx + a.x), PopWorld.wrapc(gy + a.y))
	_orient = (angle >> 9) & 3
	_shown = true


func hide_marker() -> void:
	_shown = false
	_cells.clear()
	_cell_set.clear()
	if _mesh != null:
		_mesh.visible = false


# Redraw in place. The flat world rebases every position around the camera
# focus and drops it by the curvature, so anything built in world space has to
# be rebuilt when the camera moves.
func refresh() -> void:
	if _shown and _ready_ok:
		_rebuild()


static func _key(x: int, y: int) -> int:
	return y * PopWorld.SIZE + x


func _in_region(x: int, y: int) -> bool:
	return _cell_set.has(_key(PopWorld.wrapc(x), PopWorld.wrapc(y)))


func _is_blocked(x: int, y: int) -> bool:
	if _blocked_all:
		return true
	if _buildable.is_null():
		return false
	return not bool(_buildable.call(x, y))


# The neighbour masks for one cell, in the engine's bit order.
func masks_at(x: int, y: int) -> Array:
	var orth := 0
	if not _in_region(x, y - 1):
		orth |= 1
	if not _in_region(x + 1, y):
		orth |= 2
	if not _in_region(x, y + 1):
		orth |= 4
	if not _in_region(x - 1, y):
		orth |= 8
	var diag := 0
	if not _in_region(x - 1, y - 1):
		diag |= 0x10
	if not _in_region(x + 1, y - 1):
		diag |= 0x20
	if not _in_region(x - 1, y + 1):
		diag |= 0x40
	if not _in_region(x + 1, y + 1):
		diag |= 0x80
	return [orth, diag]


func _rebuild() -> void:
	var im: ImmediateMesh = _mesh.mesh
	im.clear_surfaces()
	if _cells.is_empty():
		_mesh.visible = false
		return
	var plain: Array = []
	var red: Array = []
	for c in _cells:
		var cell: Vector2i = c
		if cell == _anchor:
			continue                     # the arrow replaces the outline here
		var m := masks_at(cell.x, cell.y)
		var tr := case_tile(int(m[0]), int(m[1]))
		var quad := [cell, slot_rect(int(tr[0]), 0), int(tr[1])]
		if _is_blocked(cell.x, cell.y):
			red.append(quad)
		else:
			plain.append(quad)
	if _anchor.x >= 0:
		plain.append([_anchor, slot_rect(0, 1), anchor_rotation(_orient)])
	_emit_surface(im, plain, _mat_plain)
	_emit_surface(im, red, _mat_red)
	_mesh.visible = true


func _emit_surface(im: ImmediateMesh, quads: Array, mat: Material) -> void:
	if quads.is_empty():
		return
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, mat)
	for q in quads:
		var cell: Vector2i = q[0]
		var uvr: Rect2 = q[1]
		var rot: int = q[2]
		# Corner (a, b) is cell-local +x, +y: the terrain quad for cell
		# (x, y) spans grid points (x, y) .. (x+1, y+1), same as GlobeMesh's
		# own chunk builder, so the marker lies exactly on it.
		var p := [
			_corner(cell, 0.0, 0.0), _corner(cell, 1.0, 0.0),
			_corner(cell, 0.0, 1.0), _corner(cell, 1.0, 1.0)]
		var uv := [
			_uv(uvr, rot, 0.0, 0.0), _uv(uvr, rot, 1.0, 0.0),
			_uv(uvr, rot, 0.0, 1.0), _uv(uvr, rot, 1.0, 1.0)]
		for i in [0, 2, 1, 1, 2, 3]:
			im.surface_set_uv(uv[i])
			im.surface_add_vertex(p[i])
	im.surface_end()


func _corner(cell: Vector2i, a: float, b: float) -> Vector3:
	# The terrain quad's corners are altitude points, drawn GlobeMesh.CELL_SHIFT
	# toward -x/-y of the thing frame cell_pos_f speaks (flat world).
	var sh := GlobeMesh.terrain_shift()
	var p := GlobeMesh.cell_pos_f(_world, float(cell.x) + a - sh, float(cell.y) + b - sh)
	return p + GlobeMesh.surf_up(p) * LIFT


func _uv(r: Rect2, rot: int, a: float, b: float) -> Vector2:
	var t := corner_uv(rot, a, b)
	return Vector2(r.position.x + t.x * r.size.x, r.position.y + t.y * r.size.y)
