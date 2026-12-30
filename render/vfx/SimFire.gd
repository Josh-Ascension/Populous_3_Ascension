extends RefCounted
# OURS (Ascension's fire since beta 10; docs/ascension/fire.md). One simulated
# fire stored as 3D data, its material and mesh, shared by burning buildings
# (BuildingFireVfx) and the fires that stand on models (PanelFires).

const FireKit = preload("res://render/vfx/FireKit.gd")
const DIR := "res://ascension_data/vfx/"
const VOLUME := "volume"
# One fire's drawn size for a flame of height 1: the stored flames fill about
# the lower two thirds of the box.
const TALL := 1.55
const WIDE := 0.97

static var _vol: ImageTexture3D = null
static var _info := {}
static var _box: BoxMesh = null


static func is_sim(v: String) -> bool:
	return v == VOLUME


static func info() -> Dictionary:
	if _info.is_empty():
		var d = JSON.parse_string(FileAccess.get_file_as_string(DIR + "fire_sim.json"))
		_info = d if typeof(d) == TYPE_DICTIONARY else {"frames": 32, "cols": 8, "rows": 4,
			"fps": 15.0, "voxels": [48, 48, 72], "rise": 0.0}
	return _info


static func volume_texture() -> ImageTexture3D:
	if _vol == null:
		var i := info()
		var w := int(i["voxels"][0]) * int(i["cols"])
		var h := int(i["voxels"][1]) * int(i["rows"])
		var n := int(i["voxels"][2])
		var img := Image.load_from_file(DIR + "fire_volume.png")
		img.convert(Image.FORMAT_L8)
		var raw := img.get_data()
		var slices: Array[Image] = []
		for z in range(n):
			slices.append(Image.create_from_data(w, h, false, Image.FORMAT_L8,
				raw.slice(z * w * h, (z + 1) * w * h)))
		_vol = ImageTexture3D.new()
		_vol.create(Image.FORMAT_L8, w, h, n, false, slices)
	return _vol


static func material() -> ShaderMaterial:
	var m := FireKit.material("fire_volume")
	var i := info()
	m.set_shader_parameter("frames", float(i["frames"]))
	m.set_shader_parameter("fps", float(i["fps"]))
	m.set_shader_parameter("rise", float(i["rise"]))
	m.set_shader_parameter("grid", Vector2(float(i["cols"]), float(i["rows"])))
	m.set_shader_parameter("vol", volume_texture())
	m.set_shader_parameter("heat", 1.1)
	return m


static func mesh() -> Mesh:
	if _box == null:
		_box = BoxMesh.new()
		_box.size = Vector3.ONE
	return _box


# A MultiMesh of fires: `bodies` is [[foot, height fraction, flame height,
# width factor], ...].
static func fill(mm: MultiMesh, bodies: Array, rng: RandomNumberGenerator) -> void:
	mm.instance_count = bodies.size()
	for i in range(bodies.size()):
		var b: Array = bodies[i]
		place(mm, i, b[0], float(b[2]), float(b[3]), rng.randf() * TAU,
			Color(rng.randf() * 40.0, float(b[1]), 0.0, rng.randf_range(0.85, 1.0)))


# One of them: `data` is (its own phase, the height fraction it lights at, -, strength).
static func place(mm: MultiMesh, i: int, foot: Vector3, height: float, wide: float,
		yaw: float, data: Color) -> void:
	var h := height * TALL
	var w := height * WIDE * wide
	var bas := Basis(Vector3.UP, yaw) * Basis.from_scale(Vector3(w, h, w))
	mm.set_instance_transform(i, Transform3D(bas, foot - Vector3(0, h * 0.03, 0)))
	mm.set_instance_custom_data(i, data)
