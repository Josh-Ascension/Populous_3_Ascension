extends RefCounted
# OURS: the 3D noise of the volumetric clouds (look key sky_depth=volume,
# render/sky_volume.gdshaderinc), read from the picture
# tools/ascension/make_cloud_noise.py writes. Loaded on first use and kept.

const PATH := "res://ascension_data/sky/cloud_noise.png"
const SHAPE := Vector3i(128, 128, 32)
const DETAIL := Vector3i(64, 64, 64)

static var _tex: Array = []


# [shape, detail] ImageTexture3D, or [] without the file (the caller then draws
# sky_depth=on).
static func textures() -> Array:
	if not _tex.is_empty():
		return _tex
	if not FileAccess.file_exists(PATH):
		return []
	var img := Image.load_from_file(PATH)
	if img == null:
		return []
	img.convert(Image.FORMAT_L8)
	var raw := img.get_data()
	var used := bytes_of(SHAPE)
	if raw.size() < used + bytes_of(DETAIL):
		return []
	_tex = [_build(raw, 0, SHAPE), _build(raw, used, DETAIL)]
	return _tex


# Every mip level's (width, height, depth).
static func levels(size: Vector3i) -> Array:
	var out: Array = [size]
	while size != Vector3i.ONE:
		size = (size / 2).max(Vector3i.ONE)
		out.append(size)
	return out


static func bytes_of(size: Vector3i) -> int:
	var n := 0
	for s in levels(size):
		n += s.x * s.y * s.z
	return n


static func _build(raw: PackedByteArray, at: int, size: Vector3i) -> ImageTexture3D:
	var slices: Array[Image] = []
	for s in levels(size):
		for z in range(s.z):
			slices.append(Image.create_from_data(s.x, s.y, false, Image.FORMAT_L8,
				raw.slice(at, at + s.x * s.y)))
			at += s.x * s.y
	var tex := ImageTexture3D.new()
	tex.create(Image.FORMAT_L8, size.x, size.y, size.z, true, slices)
	return tex
