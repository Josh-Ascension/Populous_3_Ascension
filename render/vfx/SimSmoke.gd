extends RefCounted
# OURS (Ascension; docs/ascension/fire.md). One simulated column of smoke stored as
# 3D data (tools/bake_smoke.py; JangaFX's CC0 chimney smoke), used over burning
# buildings (BuildingFireVfx) and ruins (SmokeColumnView). Settings.fire_smoke:
# "volume" is this, "puffs" the older billow of flat puffs.

const FireKit = preload("res://render/vfx/FireKit.gd")
const FILE := "res://ascension_data/vfx/smoke_volume"
const BURST := "res://ascension_data/vfx/burst.png"
const CLIMB_S := 3.2              # seconds for new smoke to climb the column

static var on := false            # Settings.fire_smoke == "volume" (Main sets it)
static var _tex: ImageTexture3D = null
static var _info := {}
static var _box: BoxMesh = null
static var _sheet: ImageTexture = null


static func info() -> Dictionary:
	if _info.is_empty():
		_info = JSON.parse_string(FileAccess.get_file_as_string(FILE + ".json"))
	return _info


static func texture() -> ImageTexture3D:
	if _tex == null:
		var i := info()
		var w := int(i["cell"]) * int(i["cols"])
		var h := int(i["cell"]) * int(i["rows"])
		var n := int(i["height"])
		var img := Image.load_from_file(FILE + ".png")
		img.convert(Image.FORMAT_RG8)
		var raw := img.get_data()
		var slices: Array[Image] = []
		for z in range(n):
			slices.append(Image.create_from_data(w, h, false, Image.FORMAT_RG8,
				raw.slice(z * w * h * 2, (z + 1) * w * h * 2)))
		_tex = ImageTexture3D.new()
		_tex.create(Image.FORMAT_RG8, w, h, n, false, slices)
	return _tex


# A column of smoke standing at `parent`'s own point. `look`: the shader's
# height, widths, colours and thickness.
static func make(parent: Node, look: Dictionary) -> MeshInstance3D:
	if _box == null:
		_box = BoxMesh.new()
		_box.size = Vector3.ONE
	var m := FireKit.material("smoke_volume")
	var i := info()
	m.set_shader_parameter("vol", texture())
	m.set_shader_parameter("grid", Vector2(i["cols"], i["rows"]))
	m.set_shader_parameter("frames", float(i["frames"]))
	for k in look:
		m.set_shader_parameter(k, look[k])
	var mi := MeshInstance3D.new()
	mi.mesh = _box
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.sorting_offset = -3.0          # under the flames it rises from, so they glow through
	# The shader builds the column, so the culler gets its real size.
	var h := float(look.get("height", 4.5))
	mi.custom_aabb = AABB(Vector3(-h, -0.5, -h), Vector3(h * 2.0, h + 1.0, h * 2.0))
	parent.add_child(mi)
	return mi


# One simulated explosion, played off a picture sheet (fire_burst.gdshader; from
# JangaFX's CC0 Ground Explosion). The caller sets `age` 0..1 and the node's scale:
# the fireball is about half of it across.
static func burst_material(seed: float) -> ShaderMaterial:
	var m := FireKit.material("fire_burst")
	m.set_shader_parameter("sheet", _burst_sheet())
	m.set_shader_parameter("seed", seed)
	return m


static func _burst_sheet() -> ImageTexture:
	if _sheet == null:
		var img := Image.load_from_file(BURST)
		img.generate_mipmaps()
		_sheet = ImageTexture.create_from_image(img)
	return _sheet


# Particles of dust that are each a simulated billow (dust_billow.gdshader): the
# process material moves and colours them. A few big ones do the work of many puffs.
static func dust(parent: Node, amount: int, life: float, pm: ParticleProcessMaterial,
		size: float) -> GPUParticles3D:
	var p := FireKit.billow(parent, amount, life, pm, size, 0.0, "dust_billow")
	((p.draw_pass_1 as QuadMesh).material as ShaderMaterial).set_shader_parameter("sheet", _burst_sheet())
	return p


# A rock on fire (meteor_head.gdshader), `size` across, flames and all.
static func rock(parent: Node, seed: float, size: float) -> ShaderMaterial:
	var h := FireKit.material("meteor_head")
	h.set_shader_parameter("seed", seed)
	FireKit.billboard(parent, h, size)
	return h


# The trail of something thrown in a curve: `note` where it is each frame.
class Trail:
	const N := 24
	const PUFFS := 46                # bomb_trail.gdshader's `puffs`
	static var _mesh: ArrayMesh = null
	const EVERY := 0.055
	var mi: MeshInstance3D
	var mat: ShaderMaterial
	var pts: Array[Vector4] = []     # newest first; w = the time it was there
	var gone: Array[float] = []      # ...and how far it had flown by then

	func _init(parent: Node, seed: float, life: float) -> void:
		mat = FireKit.material("bomb_trail")
		mat.set_shader_parameter("seed", seed)
		mat.set_shader_parameter("life", life)
		mi = FireKit.billboard(parent, mat, 1.0)
		mi.mesh = _puffs()
		mi.sorting_offset = -1.0
		mi.visible = false

	# A quad a puff: UV its corner, UV2.x how far down the trail it sits.
	static func _puffs() -> ArrayMesh:
		if _mesh == null:
			var v := PackedVector3Array()
			var uv := PackedVector2Array()
			var uv2 := PackedVector2Array()
			var ix := PackedInt32Array()
			for i in range(PUFFS):
				var o := (PUFFS - 1 - i)     # the oldest first: the flame is drawn over the smoke
				for c in [Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(1, 1)]:
					v.append(Vector3.ZERO)
					uv.append(c)
					uv2.append(Vector2(float(o) / float(PUFFS - 1), 0.0))
				for k in [0, 1, 2, 2, 1, 3]:
					ix.append(i * 4 + k)
			var a := []
			a.resize(Mesh.ARRAY_MAX)
			a[Mesh.ARRAY_VERTEX] = v
			a[Mesh.ARRAY_TEX_UV] = uv
			a[Mesh.ARRAY_TEX_UV2] = uv2
			a[Mesh.ARRAY_INDEX] = ix
			_mesh = ArrayMesh.new()
			_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
			_mesh.custom_aabb = AABB(-Vector3.ONE * 300.0, Vector3.ONE * 600.0)
		return _mesh

	func note(at: Vector3, now: float) -> void:
		if not pts.is_empty() and Vector3(pts[0].x, pts[0].y, pts[0].z).distance_to(at) > 30.0:
			gone.clear()
			pts.clear()                # the world was laid out afresh round the camera
		var far := 0.0
		var k := 1 if pts.size() > 1 and now - pts[1].w < EVERY else 0
		if pts.size() > k:
			far = gone[k] + at.distance_to(Vector3(pts[k].x, pts[k].y, pts[k].z))
		if pts.size() < 2 or now - pts[1].w >= EVERY:
			pts.push_front(Vector4(at.x, at.y, at.z, now))
			gone.push_front(far)
			if pts.size() > N:
				pts.pop_back()
				gone.pop_back()
		else:
			pts[0] = Vector4(at.x, at.y, at.z, now)
			gone[0] = far
		var out := PackedVector4Array()
		out.resize(N)
		for i in range(pts.size()):
			out[i] = Vector4(pts[i].x, pts[i].y, pts[i].z, now - pts[i].w)
		var d := PackedFloat32Array(gone)
		d.resize(N)
		mat.set_shader_parameter("path", out)
		mat.set_shader_parameter("gone", d)
		mat.set_shader_parameter("path_n", pts.size())
		mi.visible = pts.size() > 1

	# Which way the flames blow.
	func back() -> Vector3:
		if pts.size() < 2:
			return Vector3.UP
		var i := mini(2, pts.size() - 1)
		var d := Vector3(pts[i].x - pts[0].x, pts[i].y - pts[0].y, pts[i].z - pts[0].z)
		return d.normalized() if d.length() > 0.01 else Vector3.UP


# Each frame: `age` seconds since it was lit, `out` seconds since it went out (< 0 while alight).
static func drive(mi: MeshInstance3D, time_s: float, strength: float, age: float, out: float) -> void:
	var m := mi.material_override as ShaderMaterial
	m.set_shader_parameter("time_s", time_s)
	m.set_shader_parameter("strength", strength)
	m.set_shader_parameter("head", age / CLIMB_S)
	m.set_shader_parameter("tail", out / CLIMB_S if out >= 0.0 else -1.0)
	mi.visible = strength > 0.01
