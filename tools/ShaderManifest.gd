extends Node
# Writes ascension_data/shader_manifest.json, the list ui/GraphicsPrep.gd
# compiles on a first launch. Run through tools/shader_manifest.sh: Main adds
# this node under `--shader-manifest <out.json>`, it looks at every material in
# the tree on every drawn frame, and writes what it saw as it leaves.
const GraphicsPrep = preload("res://ui/GraphicsPrep.gd")

# The rewrites the looks make: BlastVfx, SummonFx "arma_atmos", MeteorVfx's
# glow and QuakeFireField's flames. One missing here is written out in full.
const SWAPS := [[], [["blend_add", "blend_mix"]], [["blend_mul", "blend_mix"]],
	[["depth_draw_never,", "depth_draw_never, depth_test_disabled,"]],
	[["uniform float time_s = 0.0;", "#define time_s TIME"]]]

var out_path := ""
var _codes := {}          # shader text, or JSON of GraphicsPrep.describe -> its mesh
                          # layouts, in the order seen
var _ids := {}
var _layouts := {}


func _process(_d: float) -> void:
	var prep = get_parent().get("_graphics_prep")     # its own specks are not the game's
	for n in get_tree().root.find_children("*", "", true, false):
		if prep != null and prep.is_ancestor_of(n):
			continue
		if n is CanvasItem or n is GeometryInstance3D or n is WorldEnvironment:
			if n is GeometryInstance3D:
				_note_draws(n)           # hidden ones too: the engine compiles for them
			for m in GraphicsPrep.materials_of(n):
				var k := _key(m)
				if k != "" and not _codes.has(k):
					_codes[k] = []


# "" = nothing to compile (a flat 2D material draws with the engine's own).
func _key(m: Material) -> String:
	if m is ShaderMaterial:              # read every time: a look rewrites it in place
		return m.shader.code if m.shader != null else ""
	if not (m is BaseMaterial3D or m is ParticleProcessMaterial):
		return ""
	var id := m.get_instance_id()
	if not _ids.has(id):
		_ids[id] = JSON.stringify(GraphicsPrep.describe(m))
	return _ids[id]


# Which mesh layouts each shader is drawn on (GraphicsPrep "draw").
func _note_draws(g: GeometryInstance3D) -> void:
	var mesh: Mesh = null
	var inst := -1
	if g is MeshInstance3D:
		mesh = g.mesh
	elif g is MultiMeshInstance3D and g.multimesh != null:
		mesh = g.multimesh.mesh
		inst = int(g.multimesh.use_colors) + 2 * int(g.multimesh.use_custom_data)
	if mesh == null or mesh.get_surface_count() == 0:
		return
	var key := "%d/%d" % [mesh.get_instance_id(), mesh.get_surface_count()]
	if not _layouts.has(key):
		var ls: Array = []
		for s in range(mesh.get_surface_count()):
			var d := RenderingServer.mesh_get_surface(mesh.get_rid(), s)
			ls.append([int(d["format"]), int(d["primitive"])])
		_layouts[key] = ls
	for s in range(mesh.get_surface_count()):
		var m: Material = g.material_override
		if m == null and g is MeshInstance3D:
			m = g.get_active_material(s)
		if m == null:
			m = mesh.surface_get_material(s)
		for top in [m, g.material_overlay]:
			var at: Material = top
			while at != null:
				var k := _key(at)
				if k != "":
					var draws: Array = _codes.get_or_add(k, [])
					var one: Array = [_layouts[key][s][0], _layouts[key][s][1], inst]
					if g.transparency > 0.0:     # fading out: drawn by another pass
						one.append(1)
					if one not in draws:
						draws.append(one)
				at = at.next_pass


func _exit_tree() -> void:
	var bases := {}
	for f in GraphicsPrep.shader_files():
		if f.ends_with(".gdshader"):
			bases[f] = GraphicsPrep.base_code(f)
	var lines := PackedStringArray()
	for c in _codes:
		var e: Dictionary = JSON.parse_string(c) if c.begins_with("{") else entry_for(c, bases)
		if not (_codes[c] as Array).is_empty():
			e["draw"] = _codes[c]
		lines.append("\t" + JSON.stringify(e))
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	f.store_string("[\n" + ",\n".join(lines) + "\n]\n")
	f.close()
	print("SHADER_MANIFEST %d shaders -> %s" % [_codes.size(), out_path])


# The shortest description of `code`: a file, a file with lines put in after
# its shader_type line, either with its blend mode swapped, or the text itself.
static func entry_for(code: String, bases: Dictionary) -> Dictionary:
	for swap in SWAPS:
		for f in bases:
			var b := String(bases[f])
			for s in swap:
				b = b.replace(s[0], s[1])
			var e := {"file": f}
			if not swap.is_empty():
				e["swap"] = swap
			if b == code:
				return e
			if code.length() <= b.length():
				continue
			for after in ["shader_type spatial;", "shader_type sky;",
					"shader_type canvas_item;", "shader_type particles;", "\n"]:
				var at := b.find(after)
				if at < 0:
					continue
				at += after.length()
				var extra := code.length() - b.length()
				if code.substr(0, at) == b.substr(0, at) and code.substr(at + extra) == b.substr(at):
					e["after"] = after
					e["insert"] = code.substr(at, extra)
					return e
	return {"code": code}
