extends Node
# OURS, a test (docs/ascension/ray_tracing.md): hands one frame of the High
# quality look to tools/raytrace/trace.swift, which traces its light with Metal's
# ray tracing (Godot has none on a Mac). Main adds this node under
# `--ray-dump <dir>[,<tick>[,<frames>[,<degrees a frame>]]]`. It stops the
# world and writes, per frame:
#   geo.bin     what stands on screen, as triangles in world space
#   full.bin    the frame as drawn, plain.bin the same with no shadows or
#               occlusion, sky.bin that without the sun (linear, pre-tonemap)
#   frame.json  the camera, the sun and the world's curve
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const AscShade = preload("res://render/AscShade.gd")
const LaunchArgs = preload("res://LaunchArgs.gd")
const REACH := 48.0            # world units from the focus that are written out

const GRAB := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D col;
layout(set = 0, binding = 1) uniform sampler2D dep;
layout(set = 0, binding = 2) uniform sampler2D nrm;
layout(set = 0, binding = 3, std430) buffer O { vec4 o[]; };
void main() {
	ivec2 s = textureSize(col, 0);
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	if (p.x >= s.x || p.y >= s.y) return;
	int i = (p.y * s.x + p.x) * 2;
	o[i] = vec4(texelFetch(col, p, 0).rgb, texelFetch(dep, p, 0).r);
	o[i + 1] = texelFetch(nrm, p, 0);
}
"""

class Grab extends CompositorEffect:
	var rd: RenderingDevice
	var shader: RID
	var pipe: RID
	var smp: RID
	var buf: RID
	var size := Vector2i.ZERO
	var want := false
	var done := false

	func _init() -> void:
		effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
		needs_normal_roughness = true
		access_resolved_color = true
		access_resolved_depth = true

	func _render_callback(_t: int, data: RenderData) -> void:
		if not want:
			return
		var sb := data.get_render_scene_buffers() as RenderSceneBuffersRD
		if not sb.has_texture("forward_clustered", "normal_roughness"):
			return
		rd = RenderingServer.get_rendering_device()
		if not shader.is_valid():
			var src := RDShaderSource.new()
			src.source_compute = GRAB
			shader = rd.shader_create_from_spirv(rd.shader_compile_spirv_from_source(src))
			pipe = rd.compute_pipeline_create(shader)
			smp = rd.sampler_create(RDSamplerState.new())
		if size != sb.get_internal_size():
			size = sb.get_internal_size()
			buf = rd.storage_buffer_create(size.x * size.y * 32)
		var us: Array[RDUniform] = []
		for t in [sb.get_color_layer(0), sb.get_depth_layer(0),
				sb.get_texture("forward_clustered", "normal_roughness")]:
			var u := RDUniform.new()
			u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
			u.binding = us.size()
			u.add_id(smp)
			u.add_id(t)
			us.append(u)
		var b := RDUniform.new()
		b.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		b.binding = 3
		b.add_id(buf)
		us.append(b)
		var set_rid := rd.uniform_set_create(us, shader, 0)
		var cl := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(cl, pipe)
		rd.compute_list_bind_uniform_set(cl, set_rid, 0)
		rd.compute_list_dispatch(cl, (size.x + 7) / 8, (size.y + 7) / 8, 1)
		rd.compute_list_end()
		want = false
		done = true

var main: Node
var spec := ""
var _grab := Grab.new()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	main = get_parent()
	_run()


func _run() -> void:
	var f := spec.split(",")
	var dir := f[0]
	var tick := int(f[1]) if f.size() > 1 else 60
	var frames := int(f[2]) if f.size() > 2 else 1
	var step := float(f[3]) if f.size() > 3 else 0.0
	while Engine.get_physics_frames() < tick or main.camera == null:
		await get_tree().process_frame
	var cam: Camera3D = main.camera
	var comp := Compositor.new()
	comp.compositor_effects = [_grab]
	cam.compositor = comp
	var sun: DirectionalLight3D = main.sun_light
	var env: Environment = main._world_env.environment
	var energy := sun.light_energy
	for i in range(frames):
		Engine.time_scale = 1.0
		if i > 0 and step != 0.0:
			main.cam_bearing = wrapf(main.cam_bearing + deg_to_rad(step), -PI, PI)
			main._update_camera()
			await get_tree().process_frame
			await get_tree().process_frame
		Engine.time_scale = 0.0
		var d := dir if frames == 1 else "%s/%04d" % [dir, i]
		DirAccess.make_dir_recursive_absolute(d)
		await _shot(d + "/full.bin")
		_geometry(d, cam, sun, energy)
		var was := [env.ssao_enabled, env.ssil_enabled, sun.shadow_enabled]
		env.ssao_enabled = false
		env.ssil_enabled = false
		sun.shadow_enabled = false
		await _shot(d + "/plain.bin")
		sun.light_energy = 0.0
		await _shot(d + "/sky.bin")
		sun.light_energy = energy
		env.ssao_enabled = was[0]
		env.ssil_enabled = was[1]
		sun.shadow_enabled = was[2]
		FileAccess.open(d + "/done", FileAccess.WRITE).close()     # trace.sh waits for it
		while i + 1 < frames and DirAccess.dir_exists_absolute(d) and "--ray-wait" in LaunchArgs.user_args():
			await get_tree().process_frame     # ...and takes it away: one frame on disk at a time
	Engine.time_scale = 1.0
	cam.compositor = null
	print("RAY_DUMP %d frames -> %s" % [frames, dir])


func _shot(path: String) -> void:
	for _i in range(4):                     # the light's change, then its shadow maps
		await get_tree().process_frame
	_grab.done = false
	_grab.want = true
	while not _grab.done:
		await get_tree().process_frame
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(_grab.rd.buffer_get_data(_grab.buf))
	f.close()


func _geometry(d: String, cam: Camera3D, sun: DirectionalLight3D, energy: float) -> void:
	var out := FileAccess.open(d + "/geo.bin", FileAccess.WRITE)
	var focus := Vector3(GlobeMesh.origin.x, 0.0, -GlobeMesh.origin.y)
	var terrain := {}
	for mi in main._all_terrain_instances():
		terrain[mi] = true
	var n := [0, 0, 0]
	for g in get_tree().root.find_children("*", "GeometryInstance3D", true, false):
		if not g.is_visible_in_tree():
			continue
		if g is MeshInstance3D and g.mesh != null:
			var box: AABB = g.global_transform * g.get_aabb()
			if box.grow(REACH).has_point(Vector3(focus.x, box.get_center().y, focus.z)):
				for s in range(g.mesh.get_surface_count()):
					var m: Material = g.material_override if g.material_override != null \
						else g.get_active_material(s)
					var land: bool = terrain.has(g)
					if land or _lit(m, "#define HQ_LIT"):
						var a: Array = g.mesh.surface_get_arrays(s)
						_put(out, 0 if land else 1, g.global_transform * (a[Mesh.ARRAY_VERTEX] as PackedVector3Array),
							a[Mesh.ARRAY_INDEX], Vector3.ZERO if land else g.global_position)
						n[0 if land else 1] += 1
		elif g is MultiMeshInstance3D and g.multimesh != null and _lit(g.material_override, "#define UNIT_LIT"):
			n[2] += _people(out, g, focus)
	out.close()
	var up := GlobeMesh.model_up_view()
	var fw := GlobeMesh.curve_fwd
	var tint: Color = sun.light_color
	var st = main.settings
	var sky: Vector4 = AscShade.push_sky(str(st.sky_theme), float(st.sky_brightness))[1]
	var h := FileAccess.open(d + "/frame.json", FileAccess.WRITE)
	h.store_string(JSON.stringify({"size": [_grab.size.x, _grab.size.y],
		"view": _m(Projection(cam.get_camera_transform().affine_inverse())),
		"proj": _m(cam.get_camera_projection()),
		"eye": _v(cam.global_position), "sun": _v(sun.global_transform.basis.z.normalized()),
		"sun_colour": [tint.srgb_to_linear().r * energy, tint.srgb_to_linear().g * energy, tint.srgb_to_linear().b * energy],
		"curve": [GlobeMesh.curve_k, GlobeMesh.origin.x, -GlobeMesh.origin.y, fw.y, fw.x, fw.x, -fw.y,
			GlobeMesh.curve_sinp, GlobeMesh.curve_cosp], "up": _v(up), "sky": [sky.x, sky.y, sky.z]}))
	h.close()
	print("RAY_DUMP land=%d models=%d people=%d" % n)


static func _lit(m: Material, what: String) -> bool:
	return m is ShaderMaterial and m.shader != null and m.shader.code.contains(what)


# class, vertex count, index count, anchor (the shaders drop a model's vertices by
# the difference from its anchor), then the points and the triangles.
static func _put(out: FileAccess, cls: int, v: PackedVector3Array, idx, anchor: Vector3) -> void:
	var ix := PackedInt32Array()
	if idx is PackedInt32Array and not idx.is_empty():
		ix = idx
	else:
		ix = PackedInt32Array(range(v.size()))
	out.store_buffer(PackedInt32Array([cls, v.size(), ix.size()]).to_byte_array())
	out.store_buffer(PackedFloat32Array([anchor.x, anchor.y, anchor.z]).to_byte_array())
	out.store_buffer(v.to_byte_array())
	out.store_buffer(ix.to_byte_array())


# People are posed by their shader from a texture, so pose them here as it does.
func _people(out: FileAccess, g: MultiMeshInstance3D, focus: Vector3) -> int:
	var mm := g.multimesh
	var a: Array = mm.mesh.surface_get_arrays(0)
	var uv2: PackedVector2Array = a[Mesh.ARRAY_TEX_UV2]
	var pos: Image = (g.material_override as ShaderMaterial).get_shader_parameter("vat_pos").get_image()
	var count := mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
	var n := 0
	for i in range(count):
		var xf := g.global_transform * mm.get_instance_transform(i)
		if Vector2(xf.origin.x - focus.x, xf.origin.z - focus.z).length() > REACH * 0.6 \
				or xf.basis.get_scale().x < 0.0001:
			continue
		var c := mm.get_instance_custom_data(i)
		var ra := int(c.r + 0.5)
		var rb := int(c.g + 0.5)
		var v := PackedVector3Array()
		v.resize(uv2.size())
		for k in range(uv2.size()):
			var col := int(uv2[k].x + 0.5)
			var p := pos.get_pixel(col, ra).lerp(pos.get_pixel(col, rb), c.b)
			v[k] = xf * Vector3(p.r, p.g, p.b)
		_put(out, 2, v, a[Mesh.ARRAY_INDEX], xf.origin)
		n += 1
	return n


static func _v(v: Vector3) -> Array:
	return [v.x, v.y, v.z]


static func _m(p: Projection) -> Array:
	var o := []
	for c in range(4):
		for r in range(4):
			o.append(p[c][r])
	return o
