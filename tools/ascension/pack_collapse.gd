extends SceneTree
#
# Pack the falls tools/blender/sim_collapse.py wrote (<name>.glb, .f16, .json) into
# ascension_data/models/collapse/<set>_t<k>_<old>_<new>.res, what
# render/BuildingCollapse.gd plays:
#   "$(tools/godot_bin.sh)" --headless --path . -s res://tools/ascension/pack_collapse.gd -- <dir>
# One ArrayMesh, surfaces named by material slot, with metas: frames, fps, pieces
# and clips, {clip: table} - every fall of the same pieces. A table is an RGBAH
# image, pieces wide: row 0 the pivots (and how high above the ground each piece ends
# up, in alpha), then per frame an offset row and a turn row.

const OUT := "res://ascension_data/models/collapse/"


func _init() -> void:
	var dir: String = OS.get_cmdline_user_args()[0]
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	var n := 0
	var groups := {}
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".glb"):
			var src := dir.path_join(f.get_basename())
			var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(src + ".json"))
			var g := f.get_basename().trim_suffix("_" + String(doc["clip"])) + "_" + String(doc["group"])
			if not groups.has(g):
				groups[g] = _mesh(src)
			if groups[g] == null or not _add(src, doc, groups[g]):
				quit(1)
				return
			n += 1
	for g in groups:
		if ResourceSaver.save(groups[g], OUT + g + ".res", ResourceSaver.FLAG_COMPRESS) != OK:
			quit(1)
			return
	print("PACK_COLLAPSE %d falls in %d files" % [n, groups.size()])
	quit(0)


func _mesh(src: String) -> ArrayMesh:
	var gd := GLTFDocument.new()
	var st := GLTFState.new()
	if gd.append_from_file(src + ".glb", st) != OK:
		push_error("pack_collapse: cannot read " + src)
		return null
	var scene: Node = gd.generate_scene(st)
	var out := ArrayMesh.new()
	for node in scene.find_children("*", "", true, false):
		var m: Mesh = null
		if node is MeshInstance3D:
			m = (node as MeshInstance3D).mesh
		elif node is ImporterMeshInstance3D:
			m = (node as ImporterMeshInstance3D).mesh.get_mesh()
		if m == null:
			continue
		assert((node as Node3D).transform == Transform3D.IDENTITY)
		for si in range(m.get_surface_count()):
			var a: Array = m.surface_get_arrays(si)
			a[Mesh.ARRAY_TANGENT] = null
			var slot := String(m.surface_get_material(si).resource_name).get_slice(".", 0)
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {},
				Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
			out.surface_set_name(out.get_surface_count() - 1, slot)
	scene.free()
	return out


func _add(src: String, doc: Dictionary, out: ArrayMesh) -> bool:
	var n := int(doc["pieces"])
	var frames := int(doc["frames"])
	var raw := FileAccess.get_file_as_bytes(src + ".f16")
	if raw.size() != frames * 2 * n * 8:
		push_error("pack_collapse: %s.f16 is %d bytes" % [src, raw.size()])
		return false
	var head := PackedByteArray()
	head.resize(n * 8)
	for i in range(n):
		var p: Array = doc["pivots"][i]
		for c in range(3):
			head.encode_half(i * 8 + c * 2, float(p[c]))
		head.encode_half(i * 8 + 6, float(doc["rest"][i]))
	head.append_array(raw)
	var clips: Dictionary = out.get_meta(&"clips", {})
	var img := Image.create_from_data(n, 1 + frames * 2, false, Image.FORMAT_RGBAH, head)
	var same := clips.is_empty() or int(out.get_meta(&"pieces")) == n
	if same and not clips.is_empty():
		for i in range(n):
			var a := (clips.values()[0] as Image).get_pixel(i, 0)
			var b := img.get_pixel(i, 0)
			same = same and a.r == b.r and a.g == b.g and a.b == b.b
	if not same:
		push_error("pack_collapse: %s is not cut like its group" % src)
		return false
	clips[String(doc["clip"])] = img
	out.set_meta(&"clips", clips)
	out.set_meta(&"frames", frames)
	out.set_meta(&"fps", float(doc["fps"]))
	out.set_meta(&"pieces", n)
	return true
