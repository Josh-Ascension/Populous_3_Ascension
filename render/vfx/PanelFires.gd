extends Node
# OURS (Settings.panel_fire_vfx "volume"; docs/ascension/fire.md). The fires that stand ON models - the
# Vault's bowls and crown, temples, firewarrior huts, the Guard Post - drawn as
# simulated fires instead of flames painted on the model's flat panels. The
# panels are found by their material (ModelLoader.fire_materials), grouped into
# separate fires, and one MultiMesh of fires is hung on each model.

const SimFire = preload("res://render/vfx/SimFire.gd")
const FireKit = preload("res://render/vfx/FireKit.gd")
const SCAN_S := 0.5
const JOIN := 0.12              # panels whose bounds come this close are one fire

var variant := ""
var _mat: ShaderMaterial = null
var _feet := {}                 # mesh instance id -> fires of that mesh
var _made: Array = []
var _next := 0.0
var _time := 0.0


func update(delta: float, main, v: String) -> void:
	if v != variant:
		clear()
		variant = v
	if not SimFire.is_sim(v):
		return
	_time += delta
	_next -= delta
	if _next <= 0.0:
		_next = SCAN_S
		_scan(main)
	if _mat != null:
		_mat.set_shader_parameter("time_s", _time)
		FireKit.copy_curve(main.terrain_mat, _mat)


func clear() -> void:
	for m in _made:
		if is_instance_valid(m):
			(m as Node).queue_free()
	_made.clear()
	_mat = null
	_next = 0.0


func _scan(main) -> void:
	_made = _made.filter(func(m): return is_instance_valid(m))
	var mats: Array = main.models.fire_materials()
	for n in main.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh == null:
			continue
		var key := mi.mesh.get_instance_id()
		var old = mi.get_meta(&"panel_fire") if mi.has_meta(&"panel_fire") else null
		if old != null and is_instance_valid(old):
			if int(old.get_meta(&"for_mesh")) == key:
				continue
			(old as Node).queue_free()
		if not _feet.has(key):
			_feet[key] = _fires_of(mi.mesh, mats)
		if (_feet[key] as Array).is_empty():
			continue
		_hang(mi, _feet[key], key)


func _hang(mi: MeshInstance3D, fires: Array, key: int) -> void:
	if _mat == null:
		_mat = SimFire.material()
		_mat.set_shader_parameter("heat", 1.6)      # a small fire in a bowl burns bright
		_mat.set_shader_parameter("density", 24.0)
		_mat.set_shader_parameter("upright", 1.0)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = SimFire.mesh()
	var rng := RandomNumberGenerator.new()
	rng.seed = mi.get_instance_id()
	SimFire.fill(mm, fires, rng)
	var out := MultiMeshInstance3D.new()
	out.multimesh = mm
	out.material_override = _mat
	out.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	out.extra_cull_margin = 80.0
	out.set_meta(&"for_mesh", key)
	mi.add_child(out)
	mi.set_meta(&"panel_fire", out)
	_made.append(out)


# The separate fires of a mesh: its fire panels' triangles joined where they
# touch, each as [foot, 0, flame height, width factor].
static func _fires_of(mesh: Mesh, mats: Array) -> Array:
	var boxes: Array = []
	for si in range(mesh.get_surface_count()):
		if not mats.has(mesh.surface_get_material(si)):
			continue
		var arr := mesh.surface_get_arrays(si)
		var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var idx = arr[Mesh.ARRAY_INDEX]
		var n: int = (idx as PackedInt32Array).size() if idx != null else vs.size()
		for i in range(0, n, 3):
			var bb := AABB(vs[idx[i] if idx != null else i], Vector3.ZERO)
			for k in [1, 2]:
				bb = bb.expand(vs[idx[i + k] if idx != null else i + k])
			boxes.append(bb)
	var joined := true
	while joined:
		joined = false
		for i in range(boxes.size()):
			for j in range(boxes.size() - 1, i, -1):
				if (boxes[i] as AABB).grow(JOIN * 0.5).intersects((boxes[j] as AABB).grow(JOIN * 0.5)):
					boxes[i] = (boxes[i] as AABB).merge(boxes[j])
					boxes.remove_at(j)
					joined = true
	var out: Array = []
	for b in boxes:
		var bb: AABB = b
		var c := bb.get_center()
		var h := bb.size.y * 1.25
		var w := maxf(bb.size.x, bb.size.z)
		out.append([Vector3(c.x, bb.position.y, c.z), 0.0, h, clampf(w / maxf(h, 0.01) * 1.5, 0.5, 1.6)])
	return out
