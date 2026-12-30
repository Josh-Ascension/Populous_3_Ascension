extends Node3D
# GROUND SCATTER (OURS, Ascension; Settings.ground_scatter). Render-only: it
# reads the world's altitudes and the buildings' footprints and draws small
# clutter on the ground, so the terrain stops reading as one painted sheet up
# close. Nothing in sim/ knows it exists.
#
#   green ground  -> grass tufts, an occasional wild flower, rarer pebbles
#   sandy ground  -> sparse pebbles and dry twigs, no grass
#   rock / steep  -> nothing
#
# WHICH MATERIAL a cell is comes from the colour the terrain actually draws
# there: the level's bigf0 image read on the CPU at the same (light column,
# altitude row) the shader indexes (terrain.gdshader bigfade_colour; row =
# altitude + LAND_ROW, column = cell_light_at), averaged over three rows to
# undo the ramp's dithering. Greenness q = (g - r) / (r + g + b) in LINEAR rgb;
# the grass weight ramps smoothly across q = 0.05 and every instance rolls its
# own die against it, so the boundary is a mix of the two, not a line.
# (q is ESTIMATED from level 2008: grass ~ +0.31, dirt/sand ~ -0.19.)
#
# One MultiMesh per terrain chunk (8x8), in chunk-LOCAL coordinates, linked to
# every ring MeshInstance showing that chunk (Main._sync_chunk_instances ->
# sync_ring), so the rebase ring carries them. A chunk is rebuilt only when the
# terrain under it changes (mark_chunks, from Main._drain_terrain_changes) or a
# building appears or leaves (watch_buildings). Builds are queued and metered
# (BUILDS_PER_FRAME) so no frame pays for a level's worth.
#
# Placement is deterministic per cell: a hash of the wrapped cell coordinates,
# never the clock, so nothing flickers and a rebuild reproduces the same field.

const GlobeMeshScript = preload("res://render/GlobeMesh.gd")
const TerrainMaterialScript = preload("res://render/TerrainMaterial.gd")
const SCATTER_SHADER = preload("res://render/ground_scatter.gdshader")

const TILE := 32
const TILES := 4
const T_GRASS := 0
const T_FLOWER := 1
const T_PEBBLE := 2
const T_TWIG := 3

# A cell whose four corners span more than this many raw altitude units is too
# steep to clutter (1024 raw = 4 wu, so 110 is ~0.43 wu of rise over one cell).
const STEEP := 110
const GREEN_Q0 := -0.03     # grass weight 0 at or below
const GREEN_Q1 := 0.13      # ... and 1 at or above (0.5 at q = 0.05)
const BUILDS_PER_FRAME := 4
const MAX_VIEW := 1         # cam views 0 and 1 only
const FLOATS := 20          # 12 transform + 4 colour + 4 custom

var world = null
var buildings = null
var _img: Image = null
var _axes: Dictionary = {}
var _flat_u := -1.0
var _disp: Image = null            # disp0 (RGBA8; R = field + 128, G = diagonal shift)
var _disp_strength := 1.0
var _mat: ShaderMaterial = null
var _mesh: ArrayMesh = null
var _mm := {}                      # Vector2i chunk -> MultiMesh
var _queue: Array = []
var _queued := {}
var _slots: Array = []             # ring MultiMeshInstance3D, row-major
var _slot_key: Array = []          # Vector2i chunk each slot shows
var _bld_known := {}               # building id -> Array of chunk keys
var _bld_ver := -1
var instances_total := 0
var builds_done := 0


func setup(p_world, p_buildings, theme: String, terrain_mat: ShaderMaterial) -> bool:
	world = p_world
	buildings = p_buildings
	if not TerrainMaterialScript.bigfade_available(theme):
		return false
	_img = Image.load_from_file(
		TerrainMaterialScript.bigfade_path(theme))
	if _img == null or _img.is_empty():
		return false
	if _img.is_compressed():
		_img.decompress()
	_axes = TerrainMaterialScript.bigfade_axes()
	if terrain_mat != null:
		var fu = terrain_mat.get_shader_parameter("bigfade_flat_u")
		_flat_u = float(fu) if fu != null else -1.0
		var ds = terrain_mat.get_shader_parameter("disp_strength")
		_disp_strength = float(ds) if ds != null else 1.0
		var use_d = terrain_mat.get_shader_parameter("use_disp")
		var dpath: String = TerrainMaterialScript.DIR + "disp0_%s.png" % theme
		if (use_d == null or bool(use_d)) and FileAccess.file_exists(dpath):
			_disp = Image.load_from_file(dpath)
			if _disp != null and _disp.is_compressed():
				_disp.decompress()
			if _disp != null and (_disp.get_width() != 256 or _disp.get_height() != 256):
				_disp = null
	_mesh = _make_mesh()
	_mat = ShaderMaterial.new()
	_mat.shader = SCATTER_SHADER
	set_high(_high, _rays)
	_mat.set_shader_parameter("atlas", _make_atlas())
	return true


# The High quality look (OURS, Settings.quality): the clutter compiled with
# HQ_LIT, so it takes the ground's sun and shadows.
static var _lit_shaders := {}      # traced shadows or not -> Shader
var _high := false
var _rays := false


func set_high(on: bool, rays := false) -> void:
	_high = on
	_rays = rays
	if _mat == null:
		return
	if on and not _lit_shaders.has(rays):
		var sh := Shader.new()
		sh.code = (SCATTER_SHADER.code as String).replace("\nshader_type spatial;",
			"\nshader_type spatial;\n#define HQ_LIT" + ("\n#define HQ_RAYS" if rays else ""))
		_lit_shaders[rays] = sh
	var want: Shader = _lit_shaders[rays] if on else SCATTER_SHADER
	if _mat.shader != want:
		_mat.shader = want


# --- Ring wiring -----------------------------------------------------------

# One MultiMeshInstance3D per ring slot, positioned with its terrain instance.
func sync_ring(ring: Array, ring_chunk: Vector2i, chunk_cells: int) -> void:
	var n: int = GlobeMeshScript.CHUNKS
	var size := ring.size()
	if _slots.is_empty():
		for j in range(size):
			for i in range(size):
				var mmi := MultiMeshInstance3D.new()
				mmi.material_override = _mat
				mmi.extra_cull_margin = 80.0
				mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				add_child(mmi)
				_slots.append(mmi)
				_slot_key.append(Vector2i(-1, -1))
	var half := size / 2
	for j in range(size):
		for i in range(size):
			var s := j * size + i
			var ux := ring_chunk.x + i - half
			var uy := ring_chunk.y + j - half
			var key := Vector2i(posmod(ux, n), posmod(uy, n))
			var mmi: MultiMeshInstance3D = _slots[s]
			mmi.position = Vector3(float(ux * chunk_cells) - GlobeMeshScript.CELL_SHIFT, 0.0,
				-float(uy * chunk_cells) + GlobeMeshScript.CELL_SHIFT)
			_slot_key[s] = key
			mmi.multimesh = _mm.get(key, null)


func _relink(key: Vector2i) -> void:
	var mm = _mm.get(key, null)
	for s in range(_slots.size()):
		if _slot_key[s] == key:
			(_slots[s] as MultiMeshInstance3D).multimesh = mm


# --- Queue -----------------------------------------------------------------

func mark_chunks(keys) -> void:
	for k in keys:
		var key: Vector2i = k
		if not _queued.has(key):
			_queued[key] = true
			_queue.append(key)


func mark_all() -> void:
	var n: int = GlobeMeshScript.CHUNKS
	var all := []
	for cy in range(n):
		for cx in range(n):
			all.append(Vector2i(cx, cy))
	mark_chunks(all)


# Metered work, once per drawn frame. `view` is the camera's ladder index.
func pump(view: int, budget := BUILDS_PER_FRAME) -> void:
	var show := view <= MAX_VIEW
	if visible != show:
		visible = show
	if not show:
		return        # hidden: do no building either; the queue keeps
	watch_buildings()
	var done := 0
	while done < budget and not _queue.is_empty():
		var key: Vector2i = _queue.pop_front()
		_queued.erase(key)
		build_chunk(key)
		done += 1


# A building appearing or leaving changes which cells may carry clutter without
# touching an altitude. Diff the id set; mark the chunks its footprint covers.
func watch_buildings() -> void:
	if buildings == null:
		return
	var ver: int = buildings._cells_version
	var cnt: int = buildings.items.size()
	if ver == _bld_ver and cnt == _bld_known.size():
		return
	_bld_ver = ver
	var c: int = GlobeMeshScript.CHUNK
	var touched := {}
	for id in buildings.items:
		if not _bld_known.has(id):
			var keys := {}
			for cell in buildings.items[id]["cells"]:
				keys[Vector2i(posmod(cell.x, 128) / c, posmod(cell.y, 128) / c)] = true
			_bld_known[id] = keys.keys()
			for k in keys:
				touched[k] = true
	for id in _bld_known.keys():
		if not buildings.items.has(id):
			for k in _bld_known[id]:
				touched[k] = true
			_bld_known.erase(id)
	mark_chunks(touched.keys())


# --- The ground look's fields ----------------------------------------------

# Worn paths and disturbed earth (render/GroundWear.gd, render/GroundDisturb.gd,
# or null for off) thin the clutter where they act, so the terrain and its
# clutter tell one story. The textures update in place, so this is set once per
# look change (Main._apply_ground_look), not per frame. An unset sampler reads
# WHITE in Godot, i.e. full suppression, so off is an explicit black texel.
static var _black: ImageTexture = null


static func black_tex() -> ImageTexture:
	if _black == null:
		var im := Image.create(1, 1, false, Image.FORMAT_R8)
		im.fill(Color(0, 0, 0))
		_black = ImageTexture.create_from_image(im)
	return _black


func set_ground_fields(wear, disturb, lo: float, hi: float) -> void:
	if _mat == null:
		return
	_mat.set_shader_parameter("suppress_on", wear != null or disturb != null)
	_mat.set_shader_parameter("wear_tex", wear.tex if wear != null else black_tex())
	_mat.set_shader_parameter("disturb_tex", disturb.tex if disturb != null else black_tex())
	_mat.set_shader_parameter("wear_lo", lo)
	_mat.set_shader_parameter("wear_hi", hi)


# --- Frame uniforms --------------------------------------------------------

# Settings.wind: how far a tuft leans, cells at one cell of height; 0 = still.
func set_wind(k: float) -> void:
	if _mat != null and _mat.get_shader_parameter("wind") != k:
		_mat.set_shader_parameter("wind", k)


func copy_frame(src: ShaderMaterial) -> void:
	for u in ["curve_k", "curve_focus", "curve_right_w", "curve_fwd_w",
			"curve_sinp", "curve_cosp", "region_on", "region_t", "region_a_quad",
			"region_a_p", "region_b_quad", "region_b_p", "use_fog", "fog_tex",
			"fog_size"]:
		var v = src.get_shader_parameter(u)
		if v != null:
			_mat.set_shader_parameter(u, v)


# --- Placement -------------------------------------------------------------

static func hash01(x: int, y: int, salt: int) -> float:
	var h: int = (x * 374761393 + y * 668265263 + salt * 2246822519) & 0xFFFFFFFF
	h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
	h = h ^ (h >> 16)
	return float(h & 0xFFFFFF) / 16777216.0


# The colour the terrain draws at a point INSIDE a cell, read the way
# terrain.gdshader's bigfade_colour does (without the cliff0 row, which only
# darkens rock): altitude and light are the cell corners' bilinear values, and
# disp0's grain moves the row and the column exactly as the shader does,
#   V  += clamp(3V - 64, 320, 1024) * s.r / 1024 * strength
#   lu += (s.g - s.r) * 0.25 * strength
# with s the disp0 texel under the point (8-cell repeat, 32 texels a cell, the
# red byte biased by 128). Rows are averaged over -3/0/+3, undoing the ramp's
# dithering. This is what lets grass follow the mottled green patches rather
# than the cell mean.
func ground_at(px: float, py: float, alt: float, light: float) -> Color:
	var max_alt: float = _axes.get("max_alt", 1024.0)
	var v := alt * max_alt / 1024.0 + float(GlobeMeshScript.LAND_ROW)
	var lu := light
	if _disp != null:
		var tx := int(floor(px * 32.0)) & 255
		var ty := int(floor(py * 32.0)) & 255
		var d := _disp.get_pixel(tx, ty)
		var sr := d.r * 255.0 - 128.0
		var sg := d.g * 255.0 - 128.0
		v += clampf(3.0 * v - 64.0, 320.0, 1024.0) * sr / 1024.0 * _disp_strength
		lu += (sg - sr) * 0.25 * _disp_strength
	if _flat_u >= 0.0:
		lu = _flat_u
	var col := clampi(int(lu), 0, _img.get_width() - 1)
	var acc := Color(0, 0, 0, 1)
	for dr in [-3, 0, 3]:
		var r := clampi(int(v) + dr, 0, mini(1022, _img.get_height() - 1))
		var c := _img.get_pixel(col, r)
		acc.r += c.r
		acc.g += c.g
		acc.b += c.b
	acc.r /= 3.0
	acc.g /= 3.0
	acc.b /= 3.0
	return acc


static func greenness(srgb: Color) -> float:
	var c := srgb.srgb_to_linear()
	return (c.g - c.r) / maxf(c.r + c.g + c.b, 1e-4)


# Can this cell carry clutter at all? Land with land all round (>= 1 cell from
# any coast), gentle, unburnt, and not under a building.
func cell_ok(gx: int, gy: int) -> bool:
	var alt: PackedInt32Array = world.alt
	var mn := 100000
	var mx := -100000
	for dy in range(-1, 3):
		var row := ((gy + dy) & 127) << 7
		for dx in range(-1, 3):
			var a: int = alt[row + ((gx + dx) & 127)]
			if a <= 0:
				return false
			if dx >= 0 and dx <= 1 and dy >= 0 and dy <= 1:
				mn = mini(mn, a)
				mx = maxi(mx, a)
	if mx - mn > STEEP:
		return false
	if world.burn[((gy & 127) << 7) + (gx & 127)] != 0:
		return false
	if buildings != null:
		if buildings.building_on_cell(gx, gy) >= 0 or buildings.blocks_cell(gx, gy):
			return false
	return true


const GRASS_SLOTS := 5
const SAND_SLOTS := 3
const GRASS_ACCEPT := 0.24        # x gw x altf per slot: ~1.2 tufts on full green
const SAND_ACCEPT := 0.1          # x (1 - gw) per slot
const FLOWER_CLUSTER := 0.04      # per cell, x altf; 3-5 flowers each


# One instance's 20 floats. (lx, ly) are chunk-local cell coordinates + fraction.
func _emit(buf: PackedFloat32Array, tile: int, lx: float, ly: float, ha: float,
		yaw: float, sc: Vector2, col: Color, rnd: float, hwu: float) -> void:
	var oy := ha / 1024.0 * hwu - 0.015
	var sn := sin(yaw)
	var cs := cos(yaw)
	buf.append_array(PackedFloat32Array([
		cs * sc.x, 0.0, sn * sc.x, lx,
		0.0, sc.y, 0.0, oy,
		-sn * sc.x, 0.0, cs * sc.x, -ly,
		col.r, col.g, col.b, 1.0,
		float(tile), rnd, 0.0, 0.0]))


func build_chunk(key: Vector2i) -> void:
	var c: int = GlobeMeshScript.CHUNK
	var hwu: float = GlobeMeshScript.height_wu()
	var alt: PackedInt32Array = world.alt
	var buf := PackedFloat32Array()
	var count := 0
	for ly in range(c):
		for lx in range(c):
			var gx := key.x * c + lx
			var gy := key.y * c + ly
			if not cell_ok(gx, gy):
				continue
			var a00 := float(alt[((gy & 127) << 7) + (gx & 127)])
			var a10 := float(alt[((gy & 127) << 7) + ((gx + 1) & 127)])
			var a01 := float(alt[(((gy + 1) & 127) << 7) + (gx & 127)])
			var a11 := float(alt[(((gy + 1) & 127) << 7) + ((gx + 1) & 127)])
			var l00 := float(GlobeMeshScript.cell_light_at(world, gx, gy))
			var l10 := float(GlobeMeshScript.cell_light_at(world, gx + 1, gy))
			var l01 := float(GlobeMeshScript.cell_light_at(world, gx, gy + 1))
			var l11 := float(GlobeMeshScript.cell_light_at(world, gx + 1, gy + 1))
			var wgx := gx & 127
			var wgy := gy & 127
			var abar := (a00 + a10 + a01 + a11) * 0.25
			var altf := smoothstep(0.0, 160.0, abar) * (1.0 - 0.6 * smoothstep(500.0, 900.0, abar))
			# Grass and sand candidates: each at its own spot, judged by the
			# ground colour THERE.
			for k in range(GRASS_SLOTS + SAND_SLOTS):
				var s := 100 + k
				var fx := 0.06 + 0.88 * hash01(wgx, wgy, s)
				var fy := 0.06 + 0.88 * hash01(wgx, wgy, s + 1000)
				var ha := lerpf(lerpf(a00, a10, fx), lerpf(a01, a11, fx), fy)
				var li := lerpf(lerpf(l00, l10, fx), lerpf(l01, l11, fx), fy)
				var ground := ground_at(float(wgx) + fx, float(wgy) + fy, ha, li)
				var gw := smoothstep(GREEN_Q0, GREEN_Q1, greenness(ground))
				var roll := hash01(wgx, wgy, s + 2000)
				var yaw := TAU * hash01(wgx, wgy, s + 3000)
				var v := hash01(wgx, wgy, s + 4000)
				var rnd := hash01(wgx, wgy, s + 5000)
				var tile := -1
				if k < GRASS_SLOTS:
					if roll < GRASS_ACCEPT * gw * altf:
						tile = T_GRASS
				elif roll < SAND_ACCEPT * (1.0 - gw) + 0.01 * gw:
					tile = T_PEBBLE if (hash01(wgx, wgy, s + 6000) < 0.7 or gw > 0.5) else T_TWIG
				if tile < 0:
					continue
				_emit(buf, tile, float(lx) + fx, float(ly) + fy, ha, yaw,
					_scale_for(tile, v), _tint_for(tile, ground, gw, v, 0.0), rnd, hwu)
				count += 1
			# Wild flowers: a few cells carry a small cluster of 3-5, only
			# where the ground at the cluster's centre is properly green.
			if hash01(wgx, wgy, 77) < FLOWER_CLUSTER * altf:
				var cx := 0.2 + 0.6 * hash01(wgx, wgy, 78)
				var cy := 0.2 + 0.6 * hash01(wgx, wgy, 79)
				var cha := lerpf(lerpf(a00, a10, cx), lerpf(a01, a11, cx), cy)
				var cli := lerpf(lerpf(l00, l10, cx), lerpf(l01, l11, cx), cy)
				var cg := ground_at(float(wgx) + cx, float(wgy) + cy, cha, cli)
				if smoothstep(GREEN_Q0, GREEN_Q1, greenness(cg)) > 0.7:
					var n := 3 + int(hash01(wgx, wgy, 80) * 3.0)
					var base_pick := hash01(wgx, wgy, 81)
					for k in range(n):
						var s := 200 + k
						var fx := clampf(cx + (hash01(wgx, wgy, s) - 0.5) * 0.7, 0.05, 0.95)
						var fy := clampf(cy + (hash01(wgx, wgy, s + 1000) - 0.5) * 0.7, 0.05, 0.95)
						var ha := lerpf(lerpf(a00, a10, fx), lerpf(a01, a11, fx), fy)
						var pick := base_pick if hash01(wgx, wgy, s + 2000) < 0.8 \
							else hash01(wgx, wgy, s + 3000)
						_emit(buf, T_FLOWER, float(lx) + fx, float(ly) + fy, ha,
							TAU * hash01(wgx, wgy, s + 4000),
							_scale_for(T_FLOWER, hash01(wgx, wgy, s + 5000)),
							_tint_for(T_FLOWER, cg, 1.0, 1.0, pick),
							hash01(wgx, wgy, s + 6000), hwu)
						count += 1
	var mm: MultiMesh = _mm.get(key, null)
	var fresh := mm == null
	if fresh:
		mm = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = _mesh
		mm.custom_aabb = AABB(Vector3(-1, -1, -17), Vector3(18, 8, 18))
		_mm[key] = mm
	instances_total += count - mm.instance_count
	mm.instance_count = count
	if count > 0:
		mm.buffer = buf
	builds_done += 1
	if fresh:
		_relink(key)


static func _scale_for(tile: int, v: float) -> Vector2:
	match tile:
		T_GRASS:
			var w := lerpf(0.10, 0.17, v)
			return Vector2(w, w * lerpf(0.55, 0.8, fmod(v * 7.3, 1.0)))
		T_FLOWER:
			var w := lerpf(0.21, 0.30, v)
			return Vector2(w, w)
		T_PEBBLE:
			var w := lerpf(0.08, 0.15, v)
			return Vector2(w, w)
	var w := lerpf(0.12, 0.20, v)
	return Vector2(w, w)


func _tint_for(tile: int, ground: Color, gw: float, v: float, v2: float) -> Color:
	var shade := lerpf(0.85, 1.15, v)
	var c := Color.WHITE
	match tile:
		T_GRASS:
			c = Color(ground.r * 1.0, ground.g * 1.25, ground.b * 0.85)
			c = c.lerp(Color(0.33, 0.52, 0.16), 0.2)
			shade *= 1.0
		T_FLOWER:
			var pal := [Color(1.0, 0.95, 0.85), Color(1.0, 0.85, 0.2),
				Color(0.95, 0.45, 0.65), Color(0.6, 0.65, 1.0), Color(1.0, 0.55, 0.25)]
			c = pal[int(v2 * float(pal.size())) % pal.size()]
			shade = 1.0
		T_PEBBLE:
			c = Color(0.62, 0.58, 0.54).lerp(ground, 0.3)
		_:
			c = Color(0.42, 0.30, 0.20).lerp(ground, 0.25)
	return Color(clampf(c.r * shade, 0.0, 1.0), clampf(c.g * shade, 0.0, 1.0),
		clampf(c.b * shade, 0.0, 1.0), 1.0)


# --- Art -------------------------------------------------------------------

# Two crossed unit quads standing on y = 0, 1 wide, 1 tall; UV 0..1 per tile.
static func _make_mesh() -> ArrayMesh:
	var verts := PackedVector3Array([
		Vector3(-0.5, 0, 0), Vector3(0.5, 0, 0), Vector3(0.5, 1, 0), Vector3(-0.5, 1, 0),
		Vector3(0, 0, -0.5), Vector3(0, 0, 0.5), Vector3(0, 1, 0.5), Vector3(0, 1, -0.5)])
	var uvs := PackedVector2Array([
		Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0),
		Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0)])
	var cols := PackedColorArray()
	cols.resize(8)
	cols.fill(Color.WHITE)
	var idx := PackedInt32Array([0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	m.custom_aabb = AABB(Vector3(-0.5, 0, -0.5), Vector3(1, 1, 1))
	return m


# The atlas: TILES tiles of TILE x TILE, painted in code (our own art). Grass,
# pebble and twig are greyscale ramps the instance tint multiplies; the flower
# has white petals (tinted) over a fixed green stem.
static func atlas_image() -> Image:
	var img := Image.create(TILE * TILES, TILE, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	# Grass: nine blades fanning from the base.
	var blades := [[-9.0, 17.0, -4.0], [-6.0, 24.0, -2.5], [-3.0, 28.0, -1.0],
		[-1.0, 21.0, 0.5], [1.5, 29.0, 1.5], [3.5, 22.0, 3.0], [6.0, 26.0, 4.5],
		[8.0, 18.0, 6.0], [10.0, 14.0, 5.0]]
	for b in blades:
		_blade(img, 0, 16.0 + float(b[2]) * 0.6, float(b[0]) * 0.55, float(b[1]))
	# Flower: stem, two leaves, five petals.
	var green := Color(0.25, 0.55, 0.18, 1.0)
	_line(img, TILE + 16, 31, TILE + 16, 14, 1, green)
	_line(img, TILE + 16, 26, TILE + 10, 21, 1, green)
	_line(img, TILE + 16, 23, TILE + 22, 18, 1, green)
	for a in range(5):
		var ang := TAU * float(a) / 5.0
		_disc(img, TILE + 16 + int(round(cos(ang) * 4.0)),
			10 + int(round(sin(ang) * 4.0)), 3, Color(1, 1, 1, 1))
	_disc(img, TILE + 16, 10, 2, Color(0.95, 0.75, 0.1, 1))
	# Pebbles: two shaded ellipses, light from the top left.
	_pebble(img, 2 * TILE + 13, 26, 8, 5)
	_pebble(img, 2 * TILE + 24, 28, 5, 3)
	# Twig: a fork of sticks lying nearly flat.
	var tw := Color(0.8, 0.8, 0.8, 1)
	_line(img, 3 * TILE + 3, 27, 3 * TILE + 28, 21, 1, tw)
	_line(img, 3 * TILE + 14, 25, 3 * TILE + 22, 15, 1, tw)
	_line(img, 3 * TILE + 20, 23, 3 * TILE + 29, 27, 0, tw)
	return img


static func _make_atlas() -> ImageTexture:
	return ImageTexture.create_from_image(atlas_image())


static func _px(img: Image, x: int, y: int, c: Color) -> void:
	if x >= 0 and y >= 0 and x < img.get_width() and y < img.get_height():
		img.set_pixel(x, y, c)


# A tapering blade from the tile's base up `h` pixels, leaning by `lean`;
# shade ramps dark at the root to light at the tip.
static func _blade(img: Image, tile: int, bx: float, lean: float, h: float) -> void:
	var steps := int(h * 2.0)
	for i in range(steps + 1):
		var t := float(i) / float(steps)
		var x := bx + lean * t * t * 2.0
		var y := float(TILE - 1) - h * t
		var w := lerpf(1.6, 0.0, t)
		var v := lerpf(0.55, 1.0, t)
		var col := Color(v, v, v, 1)
		var x0 := int(floor(x - w * 0.5))
		var x1 := int(floor(x + w * 0.5))
		for xx in range(x0, x1 + 1):
			_px(img, tile * TILE + xx, int(y), col)


static func _line(img: Image, x0: int, y0: int, x1: int, y1: int, th: int, c: Color) -> void:
	var n := maxi(absi(x1 - x0), absi(y1 - y0))
	for i in range(n + 1):
		var t := float(i) / float(maxi(n, 1))
		var x := int(round(lerpf(float(x0), float(x1), t)))
		var y := int(round(lerpf(float(y0), float(y1), t)))
		for d in range(-th / 2, th / 2 + 1):
			_px(img, x + d, y, c)
		if th > 0:
			_px(img, x, y + 1, c)


static func _disc(img: Image, cx: int, cy: int, r: int, c: Color) -> void:
	for y in range(cy - r, cy + r + 1):
		for x in range(cx - r, cx + r + 1):
			if (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r:
				_px(img, x, y, c)


static func _pebble(img: Image, cx: int, cy: int, rx: int, ry: int) -> void:
	for y in range(cy - ry, cy + ry + 1):
		for x in range(cx - rx, cx + rx + 1):
			var u := float(x - cx) / float(rx)
			var v := float(y - cy) / float(ry)
			if u * u + v * v <= 1.0:
				var lit := clampf(0.78 - 0.30 * (u * 0.6 + v * 0.8), 0.35, 1.0)
				_px(img, x, y, Color(lit, lit, lit, 1))
