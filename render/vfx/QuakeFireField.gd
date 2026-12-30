extends RefCounted
#
# THE GROUND FIRE OF THE "rift" EARTHQUAKE (OURS; render/vfx/QuakeVfx.gd).
#
# RENDER ONLY. The sim decides which cells burn: effect 40 sets the strip's burn
# byte to 196 and it falls 2 a turn (docs/engine/decodes/volcano_quake_fire.md
# §2), the two short fire agents spread it; a cell burns while the byte is in
# the fire half (> 128). This reads the byte and altitudes ONCE PER GAME TURN
# and writes neither. The terrain's own cliff0 burn colouring is left alone and
# this sits ON TOP of it:
#   * heat_tex + alt_tex -> quake_burn.gdshader, one fixed grid mesh: dark torn
#     rock over the burning cells, embers in its cracks, and the scorch it leaves
#     (OURS: gone MEM_TURNS after the sim's fire there);
#   * a MultiMesh of 3D fires (SimFire.gd, the building-fire look), a fixed pool:
#     low, uneven flames on FLAME_SHARE of the burning cells, sized by the cell's
#     heat, rewritten once a turn (and re-seated when the camera frame moves).
# Flames and embers therefore appear and die exactly where and when the sim burns.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")
const FireKit = preload("res://render/vfx/FireKit.gd")
const SimFire = preload("res://render/vfx/SimFire.gd")

const BURN_FIRE := 128            # the burn byte's fire half
const BURN_FULL := 196            # the strip's first byte: a full-size flame
const BOX := 14                   # region half-size, cells
const SUB := 2
const POOL := 128                 # flame instances
const FLAME_SHARE := 0.3          # OURS: burning cells that carry a flame
const MEM_TURNS := 60.0
const LIFT := 0.05

var cx := 0
var cy := 0
var n := 2 * BOX + 2
var heat := PackedFloat32Array()   # this turn's heat per region corner, 0..1
var hot_cells := 0
var mat: ShaderMaterial = null
var fire_mat: ShaderMaterial = null
var mi: MeshInstance3D = null
var mm: MultiMesh = null
var mmi: MultiMeshInstance3D = null
var heat_tex: ImageTexture = null
var alt_tex: ImageTexture = null
var _hb := PackedByteArray()
var _alt := PackedFloat32Array()
var _mem := PackedFloat32Array()   # 1 while a corner burns, then down
var _tongues: Array = []           # [fx, fy, seed, heat, size]
var _world: PopWorld = null
var prewarm := false


static func heat_of(burn: int) -> float:
	return clampf(float(burn - BURN_FIRE) / float(BURN_FULL - BURN_FIRE), 0.0, 1.0) if burn > BURN_FIRE else 0.0


# `at` (a world point) builds a PREWARM stand-in instead: the same materials and
# vertex formats drawn once, sub-pixel, in front of the camera, so the first real
# cast does not stall compiling the glow, flame and smoke pipelines.
func _init(parent: Node3D, fx: int, fy: int, at := Vector3.INF) -> void:
	cx = fx
	cy = fy
	prewarm = at != Vector3.INF
	heat.resize(n * n)
	_mem.resize(n * n)
	_hb.resize(n * n * 4)
	_alt.resize(n * n)
	for k in range(n * n):
		_hb[4 * k + 3] = 255
	mat = FireKit.material("quake_burn")
	mat.render_priority = -1             # under the rift's own patch
	mat.set_shader_parameter("rock_tex", FireKit.surface("dark_rock"))
	mat.set_shader_parameter("n_cells", float(n))
	mat.set_shader_parameter("lift", LIFT)
	if prewarm:
		for k in range(n * n):
			_hb[4 * k] = 255
			_alt[k] = at.y
	_upload()
	mat.set_shader_parameter("heat_tex", heat_tex)
	mat.set_shader_parameter("alt_tex", alt_tex)
	if parent == null:
		return
	mi = MeshInstance3D.new()
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 80.0          # the shader drops the vertices (CLAUDE.md)
	mi.visible = false
	parent.add_child(mi)
	mm = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = SimFire.mesh()
	mm.instance_count = POOL
	mm.visible_instance_count = 0
	mmi = MultiMeshInstance3D.new()
	mmi.multimesh = mm
	fire_mat = SimFire.material()
	fire_mat.set_shader_parameter("density", 20.0)
	fire_mat.set_shader_parameter("steps", 20)
	fire_mat.set_shader_parameter("soft", 0.05)      # it stands ON the ground
	mmi.material_override = fire_mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.extra_cull_margin = 6.0
	mmi.visible = false
	parent.add_child(mmi)
	if prewarm:
		_prewarm_pieces(at)


func _prewarm_pieces(at: Vector3) -> void:
	var e := 0.01
	var verts := PackedVector3Array([at + Vector3(-e, 0, -e), at + Vector3(e, 0, -e),
			at + Vector3(-e, 0, e), at + Vector3(e, 0, e)])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(1, 1)])
	arr[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 2, 1, 1, 2, 3])
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mi.mesh = am
	mi.visible = true
	mm.visible_instance_count = 1
	mm.set_instance_transform(0, Transform3D(Basis.from_scale(Vector3(e, e, e)), at))
	mm.set_instance_custom_data(0, Color(1.0, 0.0, 0.0, 1.0))
	mmi.visible = true


func _upload() -> void:
	var hi := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, _hb)
	var ai := Image.create_from_data(n, n, false, Image.FORMAT_RF, _alt.to_byte_array())
	if heat_tex == null:
		heat_tex = ImageTexture.create_from_image(hi)
		alt_tex = ImageTexture.create_from_image(ai)
	else:
		heat_tex.update(hi)
		alt_tex.update(ai)


# One game turn: read the burn bytes, refill the textures and the flame list.
# Returns the burning-cell count (0 when nothing burns).
func update_turn(w: PopWorld) -> int:
	_world = w
	var hs := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	var B: PackedByteArray = w.burn
	var A: PackedInt32Array = w.alt
	hot_cells = 0
	var scorched := false
	_tongues.clear()
	for j in range(n):
		var r := PopWorld.wrapc(cy - BOX + j) * PopWorld.SIZE
		for i in range(n):
			var k := j * n + i
			var c := PopWorld.wrapc(cx - BOX + i)
			var h := heat_of(int(B[r + c]))
			heat[k] = h
			_alt[k] = float(A[r + c]) * hs
			_hb[4 * k] = int(round(h * 255.0))
			_mem[k] = 1.0 if h > 0.0 else maxf(0.0, _mem[k] - 1.0 / MEM_TURNS)
			_hb[4 * k + 1] = int(round(_mem[k] * 255.0))
			scorched = scorched or _mem[k] > 0.0
			if h > 0.0:
				hot_cells += 1
				if _tongues.size() < POOL:
					var fx := float(cx - BOX + i)
					var fy := float(cy - BOX + j)
					var s := fposmod(sin(float(c * 73 + (r / PopWorld.SIZE) * 151)) * 43758.5, 1.0)
					if fposmod(s * 37.3, 1.0) < FLAME_SHARE:
						var s2 := fposmod(s * 91.7, 1.0)
						_tongues.append([fx + 0.2 + 0.6 * s, fy + 0.2 + 0.6 * s2, s * 100.0, h, 0.4 + 0.6 * s2])
	_upload()
	if mi != null:
		mi.visible = scorched
		mmi.visible = hot_cells > 0
		if mi.mesh == null:
			mi.mesh = _build_mesh()
	seat()
	return hot_cells


# Write the flame transforms at the current camera frame (curvature drop included).
func seat() -> void:
	if prewarm or mm == null or _world == null:
		return
	# The rock's mesh is about its own middle: the drawn world is rebased every frame.
	mi.position = FireKit.flat_raw_cell(float(cx), float(cy), 0.0)
	var cnt := mini(_tongues.size(), POOL)
	mm.visible_instance_count = cnt
	for q in range(cnt):
		var t: Array = _tongues[q]
		var p := GlobeMesh.cell_pos_f(_world, float(t[0]), float(t[1])) + Vector3.UP * 0.02
		var hh := float(t[3])
		var sz := float(t[4])
		var height := (0.45 + 0.75 * hh) * sz
		var width := (0.75 + 0.45 * hh) * sz * SimFire.WIDE
		mm.set_instance_transform(q, Transform3D(Basis(Vector3.UP, float(t[2])) \
				* Basis.from_scale(Vector3(width, height * SimFire.TALL, width)), p))
		mm.set_instance_custom_data(q, Color(float(t[2]), 0.0, 0.0, clampf(0.35 + hh, 0.0, 1.0)))


func set_frame(terrain_mat: Material, glow := 1.0, fade := 1.0) -> void:
	if prewarm or fire_mat == null:
		return
	if terrain_mat != null:
		FireKit.copy_curve(terrain_mat, mat)
	fire_mat.set_shader_parameter("time_s", fmod(Time.get_ticks_msec() * 0.001, 600.0))
	fire_mat.set_shader_parameter("intensity", fade)
	mat.set_shader_parameter("glow", glow)
	mat.set_shader_parameter("fade_out", fade)
	seat()


# The High quality look's lit rock (live).
func set_high(on: bool, traced: bool) -> void:
	mat.shader = FireKit.lit_shader("quake_burn", traced) if on else FireKit.shader("quake_burn")


func _build_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	var g := (n - 1) * SUB + 1
	for j in range(g):
		for i in range(g):
			var fx := float(i) / float(SUB)
			var fy := float(j) / float(SUB)
			verts.append(Vector3(fx - float(BOX), 0.0, float(BOX) - fy))
			uvs.append(Vector2(fx, fy))
	for j in range(g - 1):
		for i in range(g - 1):
			var a := j * g + i
			idx.append_array(PackedInt32Array([a, a + g, a + 1, a + 1, a + g, a + g + 1]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return am
