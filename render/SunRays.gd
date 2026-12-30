extends Node
# OURS: the High quality look's sun shadows, TRACED (Settings.sun_shadows "traced",
# docs/ascension/ray_tracing.md). Mac only, and only where the library has been
# built (native/sun_rays/, native/build_sun_rays.sh); everywhere else, and with the
# key at "maps", High keeps Godot's shadow maps. Main._apply_sun_rays owns it.
#
# Each frame: Godot draws, `Copy` hands its depth to Metal, and once the frame is on
# its way (frame_post_draw) Metal traces one ray a pixel toward the sun. The next
# frame's shaders read the answer (render/hq_light.gdshaderinc hq_sunlit), finding
# each point where it stood on that earlier picture. So shadows are one frame old,
# and a point that was hidden in it borrows its nearest neighbour's.
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const LaunchArgs = preload("res://LaunchArgs.gd")
const NativeRoute = preload("res://sim/NativeRoute.gd")

const CFG := "res://native/sun_rays.gdext.cfg"
const CLASS := "SunRays"
enum { START, TEXTURE, MESH, FORGET, PEOPLE, NODES, CROWD, FRAME, STAT }     # sun_rays.mm Op
enum { LAND = 1, MODEL = 2 }
const REACH := 60.0             # world units from the focus that can cast
const PERSON_SKIP := 0.10       # a person's ray starts this far out (his pose is the nearest held)
const FIRST_MODEL := 1000       # mesh numbers below this are the land's chunks
const READ_MS := 3.0            # reading a new model back costs a stall: this much a frame, once drawing
const MODELS_KEPT := 400
static var NONE := PackedByteArray()

const COPY := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D from_depth;
layout(set = 0, binding = 1, r32f) uniform restrict writeonly image2D to_depth;
void main() {
	ivec2 p = ivec2(gl_GlobalInvocationID.xy);
	if (all(lessThan(p, imageSize(to_depth)))) imageStore(to_depth, p, vec4(texelFetch(from_depth, p, 0).r));
}
"""


class Copy extends CompositorEffect:
	var core
	var rd: RenderingDevice
	var shader: RID
	var pipe: RID
	var smp: RID
	var size := Vector2i.ZERO
	var depth: RID
	var mask: RID
	var old: Array[RID] = []            # masks to free once `_tex` shows the new one
	var fresh := false              # this frame's depth was copied
	var resized := false

	func _init() -> void:
		effect_callback_type = EFFECT_CALLBACK_TYPE_POST_OPAQUE
		access_resolved_depth = true

	func _render_callback(_t: int, data: RenderData) -> void:
		var sb := data.get_render_scene_buffers() as RenderSceneBuffersRD
		if sb == null or core == null:
			return
		rd = RenderingServer.get_rendering_device()
		if not shader.is_valid():
			var src := RDShaderSource.new()
			src.source_compute = COPY
			shader = rd.shader_create_from_spirv(rd.shader_compile_spirv_from_source(src))
			pipe = rd.compute_pipeline_create(shader)
			smp = rd.sampler_create(RDSamplerState.new())
		if size != sb.get_internal_size():
			free_pictures()
			size = sb.get_internal_size()
			var wh := PackedInt32Array([size.x, size.y]).to_byte_array()
			depth = _picture(core.run(TEXTURE, 0, wh, PackedByteArray()), RenderingDevice.DATA_FORMAT_R32_SFLOAT)
			mask = _picture(core.run(TEXTURE, 1, wh, PackedByteArray()), RenderingDevice.DATA_FORMAT_R32G32_SFLOAT)
			resized = true
		var a := RDUniform.new()
		a.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
		a.binding = 0
		a.add_id(smp)
		a.add_id(sb.get_depth_layer(0))
		var b := RDUniform.new()
		b.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		b.binding = 1
		b.add_id(depth)
		var us := UniformSetCacheRD.get_cache(shader, 0, [a, b])
		var cl := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(cl, pipe)
		rd.compute_list_bind_uniform_set(cl, us, 0)
		rd.compute_list_dispatch(cl, (size.x + 7) / 8, (size.y + 7) / 8, 1)
		rd.compute_list_end()
		fresh = true

	func _picture(ptr: int, format: int) -> RID:
		return rd.texture_create_from_extension(RenderingDevice.TEXTURE_TYPE_2D, format,
			RenderingDevice.TEXTURE_SAMPLES_1, RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
			| RenderingDevice.TEXTURE_USAGE_STORAGE_BIT, ptr, size.x, size.y, 1, 1, 1)

	# The old mask is freed only once `_tex` has let go of it (free_old): freeing it
	# first takes `_tex`'s own view of it too, which `_tex` then frees again.
	func free_pictures() -> void:
		if depth.is_valid():
			rd.free_rid(depth)
		if mask.is_valid():
			old.append(mask)
		depth = RID()
		mask = RID()
		size = Vector2i.ZERO

	func free_old() -> void:
		for r in old:
			rd.free_rid(r)
		old.clear()

	func free_all() -> void:
		if rd == null:
			return
		free_pictures()
		free_old()
		for r in [pipe, shader, smp]:
			if r.is_valid():
				rd.free_rid(r)
		shader = RID()


static var _tried := false
static var _ok := false
static var load_note := ""

var main: Node
var core
# The Shadows row. Off: nothing is copied or traced and every point is sunlit, but the
# surfaces keep their traced shaders, so the row flips without compiling any.
var on := true
var land_meshes := {}               # chunk (Vector2i) -> true once handed over
var _copy := Copy.new()
var _comp := Compositor.new()
var _tex := Texture2DRD.new()
var _nodes := {}                    # MeshInstance3D id -> [node, mesh, mesh number, casts]
var _keys: Array = []
var _numbers := {}                  # Mesh -> its number, or 0: nothing in it casts
var _next := FIRST_MODEL
var _turn := 0
var _dirty := true
var _new: Array = []                # nodes that entered the tree since last frame
var _land := {}                     # the ring's own nodes, id -> true
var _crowds := {}                   # UnitModels id -> number
var _now: Array = []                # this frame's camera, as the shaders want it
var _traced: Array = []             # the frame the mask shows
var _mode := 0.0
var frames := 0
var _say := false


static func available() -> bool:
	if _tried:
		return _ok
	_tried = true
	if OS.get_name() != "macOS" or DisplayServer.get_name() == "headless" \
			or RenderingServer.get_rendering_device() == null:
		load_note = "not a Mac with Metal"
		return false
	if not ClassDB.class_exists(CLASS):
		var cfg := ConfigFile.new()
		var lib := "" if cfg.load(CFG) != OK else str(cfg.get_value("libraries", "macos.release", ""))
		if lib == "" or not (FileAccess.file_exists(lib)
				or NativeRoute.beside_exe(lib) != ""):
			load_note = "no library (%s)" % lib
			return false
		GDExtensionManager.load_extension(CFG)
	if not ClassDB.class_exists(CLASS):
		load_note = "the library did not load"
		return false
	var c = _make_core()
	_ok = c != null
	load_note = "ready" if _ok else "this Mac cannot trace"
	return _ok


static func _make_core():
	var rd := RenderingServer.get_rendering_device()
	var at := PackedInt64Array([rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_LOGICAL_DEVICE, RID(), 0),
		rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_COMMAND_QUEUE, RID(), 0)])
	var c = ClassDB.instantiate(CLASS)
	return c if c != null and c.run(START, 0, at.to_byte_array(), NONE) == 1 else null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var args := LaunchArgs.user_args()
	_mode = 1.0 if "--rays-test" in args else 0.0      # a chequer on the land in the shadow's place
	_say = "--rays-report" in args
	for e in main.land_ring():
		_land[e[0].get_instance_id()] = true
	core = _make_core()
	_copy.core = core
	_comp.compositor_effects = [_copy]
	for n in get_tree().root.find_children("*", "MeshInstance3D", true, false):
		_new.append(n)
	get_tree().node_added.connect(_on_added)
	RenderingServer.frame_pre_draw.connect(_before)
	RenderingServer.frame_post_draw.connect(_after)


func _exit_tree() -> void:
	get_tree().node_added.disconnect(_on_added)
	RenderingServer.frame_pre_draw.disconnect(_before)
	RenderingServer.frame_post_draw.disconnect(_after)
	RenderingServer.global_shader_parameter_set(&"rt_now", Vector4())
	RenderingServer.global_shader_parameter_set(&"rt_mask", RID())
	if main != null and main.camera != null and main.camera.compositor == _comp:
		main.camera.compositor = null
	_tex.texture_rd_rid = RID()
	_copy.free_all()
	_copy.core = null
	core = null


func _on_added(n: Node) -> void:
	if n is MeshInstance3D:
		_new.append(n)


# --- what casts ---------------------------------------------------------------

static func land_number(chunk: Vector2i) -> int:
	return chunk.y * 64 + chunk.x + 1


# A chunk of land was built: its triangles, three points each.
func land(chunk: Vector2i, points: PackedVector3Array) -> void:
	core.run(MESH, land_number(chunk), points.to_byte_array(), NONE)
	land_meshes[chunk] = true


# The ring's chunks were dealt out again (the camera crossed into another chunk).
func land_moved() -> void:
	_dirty = true


# The number the tracer knows `n`'s mesh by; 0 = none of it casts; -1 = not yet.
func _number(n: MeshInstance3D, may_read: bool) -> int:
	var m := n.mesh
	if m == null:
		return 0
	if _numbers.has(m):
		return _numbers[m]
	var pts := PackedVector3Array()
	for s in range(m.get_surface_count()):
		if not casts(n.get_active_material(s)):
			continue
		if not may_read:
			return -1
		var a := m.surface_get_arrays(s)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		if a[Mesh.ARRAY_INDEX] == null or (a[Mesh.ARRAY_INDEX] as PackedInt32Array).is_empty():
			pts.append_array(v)
		else:
			for i in (a[Mesh.ARRAY_INDEX] as PackedInt32Array):
				pts.append(v[i])
	var id := 0
	if not pts.is_empty():
		id = _next
		_next += 1
		core.run(MESH, id, pts.to_byte_array(), NONE)
	_numbers[m] = id
	return id


# The models' shaders, the ones High can light (AscShade HQ_LIT): what its shadow
# maps drew too. A new model may not have been given that define yet.
static func casts(m: Material) -> bool:
	return m is ShaderMaterial and m.shader != null and m.shader.code.contains("#ifdef HQ_LIT")


func _look(n: MeshInstance3D, may_read: bool) -> bool:
	var id := n.get_instance_id()
	var row = _nodes.get(id)
	var on := n.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if row != null and row[1] == n.mesh and row[3] == on:
		return true
	var num := _number(n, may_read) if on else 0
	if num < 0:
		return false
	_nodes[id] = [n, n.mesh, num, on]
	_dirty = true
	return true


func _gather() -> void:
	var t0 := Time.get_ticks_usec()
	var wait: Array = []
	for n in _new:
		if is_instance_valid(n) and n.is_inside_tree() and n.get_viewport() == main.get_viewport() and not _land.has(n.get_instance_id()) \
				and not _look(n, frames < 5 or Time.get_ticks_usec() - t0 < READ_MS * 1000.0):
			wait.append(n)
	_new = wait
	# A model changes under its node as a hut goes up or burns: every node is looked
	# at again a few times a second, a slice a frame.
	if _turn >= _keys.size():
		_keys = _nodes.keys()
		_turn = 0
	var stop := mini(_turn + maxi(16, _keys.size() / 10), _keys.size())
	while _turn < stop:
		var row = _nodes.get(_keys[_turn])
		if row != null:
			if not is_instance_valid(row[0]):
				_nodes.erase(_keys[_turn])
				_dirty = true
			else:
				_look(row[0], Time.get_ticks_usec() - t0 < READ_MS * 1000.0)
		_turn += 1
	if not _dirty:
		return
	_dirty = false
	var ids := PackedInt64Array()
	var what := PackedInt32Array()
	for id in _nodes:
		if _nodes[id][2] > 0:
			ids.append(id)
			what.append(_nodes[id][2])
			what.append(MODEL)
	if main._hq_part("hills"):
		for e in main.land_ring():               # [node, chunk]
			var ground: Mesh = e[0].mesh
			if ground == null or ground.get_surface_count() == 0:
				_dirty = true                    # not built yet (the first-launch screen): next frame
				continue
			if not land_meshes.has(e[1]):
				land(e[1], ground.surface_get_arrays(0)[Mesh.ARRAY_VERTEX])
			ids.append(e[0].get_instance_id())
			what.append(land_number(e[1]))
			what.append(LAND)
	if _numbers.size() > MODELS_KEPT:        # drop the ones no node wears any more
		var worn := {}
		for id in _nodes:
			worn[_nodes[id][1]] = true
		for m in _numbers.keys():
			if not worn.has(m):
				core.run(FORGET, _numbers[m], NONE, NONE)
				_numbers.erase(m)
	core.run(NODES, ids.size(), ids.to_byte_array(), what.to_byte_array())


# The people's shapes: the pose texture, and which of its columns each point reads.
func _meet_people() -> void:
	for um in main.unit_model_renderers():
		if um == null or not um.loaded or _crowds.has(um.get_instance_id()):
			continue
		var a: Array = um.mm.mesh.surface_get_arrays(0)
		var uv2: PackedVector2Array = a[Mesh.ARRAY_TEX_UV2]
		var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		var h := PackedInt32Array([um._pimg.get_width(), um._pimg.get_height(), uv2.size(), idx.size()])
		for c in uv2:
			h.append(int(c.x + 0.5))
		h.append_array(idx)
		var n := _crowds.size()
		_crowds[um.get_instance_id()] = n
		core.run(PEOPLE, n, um._pimg.get_data(), h.to_byte_array())


func _people() -> void:
	for um in main.unit_model_renderers():
		if um != null and _crowds.has(um.get_instance_id()):
			var n: int = um.mm.visible_instance_count if um.is_visible_in_tree() else 0
			core.run(CROWD, _crowds[um.get_instance_id()],
				um._buf.slice(0, maxi(n, 0) * 16).to_byte_array(), NONE)


# Between frames, never in _after: reading a mesh back waits for the GPU.
func _process(_delta: float) -> void:
	_gather()
	_meet_people()


# --- the frame ----------------------------------------------------------------

# This frame's curve of the world (GlobeMesh.model_drop_at) as the shaders and the
# tracer read it: (k, focus x, focus z, sin pitch), (right x z, forward x z), cos pitch.
static func curve_of() -> Array:
	var f := GlobeMesh.curve_fwd
	var o := GlobeMesh.origin
	return [Vector4(GlobeMesh.curve_k, o.x, -o.y, GlobeMesh.curve_sinp),
		Vector4(f.y, f.x, f.x, -f.y), GlobeMesh.curve_cosp]


func _before() -> void:
	var cam: Camera3D = main.camera
	if core == null or cam == null:
		return
	var wants: Compositor = _comp if on else null
	if cam.compositor != wants:
		cam.compositor = wants
	var c := curve_of()
	_now = [cam.get_camera_projection() * Projection(cam.get_camera_transform().affine_inverse()),
		c[0], c[1], c[2], cam.global_position,
		-cam.global_transform.basis.z.normalized(), cam.get_camera_projection()]
	_copy.fresh = false
	var usable := on and not _traced.is_empty() and not _copy.resized
	RenderingServer.global_shader_parameter_set(&"rt_now", Vector4(1.0 if usable else 0.0,
		_now[3], _traced[3] if usable else 1.0, 0.0))
	if not usable:
		return
	# Crossing the edge of the world moves the focus, and everything with it, a whole
	# world over: the picture before it is that far away.
	var was: Vector4 = _traced[1]
	was.y += 128.0 * roundf((_now[1].y - was.y) / 128.0)
	was.z += 128.0 * roundf((_now[1].z - was.z) / 128.0)
	var vp: Projection = _traced[0] * Projection(Transform3D(Basis(),
		Vector3(_traced[1].y - was.y, 0.0, _traced[1].z - was.z)))
	for i in range(4):
		RenderingServer.global_shader_parameter_set([&"rt_vp0", &"rt_vp1", &"rt_vp2", &"rt_vp3"][i], vp[i])
	RenderingServer.global_shader_parameter_set(&"rt_curve", _now[1])
	RenderingServer.global_shader_parameter_set(&"rt_axes", _now[2])
	RenderingServer.global_shader_parameter_set(&"rt_curve_was", was)
	RenderingServer.global_shader_parameter_set(&"rt_axes_was", _traced[2])


func _after() -> void:
	if core == null or _now.is_empty() or not _copy.fresh:
		_traced = []                 # nothing in 3D was drawn: the mask is too old to use
		return
	if _copy.resized:
		_tex.texture_rd_rid = _copy.mask
		RenderingServer.global_shader_parameter_set(&"rt_mask", _tex.get_rid())
		_copy.free_old()
		_copy.resized = false
	_people()
	core.run(FRAME, 0, _params(), NONE)
	_traced = _now
	frames += 1
	if _say and frames % 40 == 0:
		print(report())


# sun_rays.mm Params.
func _params() -> PackedByteArray:
	var inv: Projection = (_now[0] as Projection).inverse()
	var eye: Vector3 = _now[4]
	var fwd: Vector3 = _now[5]
	var sun: Vector3 = main._scene_sun().normalized()
	var up := GlobeMesh.model_up_view()
	var c: Vector4 = _now[1]
	var a: Vector4 = _now[2]
	var out := PackedFloat32Array()
	for i in range(4):
		out.append_array([inv[i].x, inv[i].y, inv[i].z, inv[i].w])
	var pixel: float = 2.0 / (absf((_now[6] as Projection)[1].y) * float(_copy.size.y))
	out.append_array([eye.x, eye.y, eye.z, REACH, fwd.x, fwd.y, fwd.z, 0.0, sun.x, sun.y, sun.z, 0.0,
		up.x, up.y, up.z, 0.0, c.x, c.y, c.z, c.w, a.x, a.y, a.z, a.w, _now[3], pixel, PERSON_SKIP, _mode])
	return out.to_byte_array()


func report() -> String:
	return "SUN_RAYS frames=%d trace_ms=%.2f cast=%d models=%d poses=%d mesh_mb=%.1f pose_mb=%.1f errors=%d" % [
		frames, core.run(STAT, 0, NONE, NONE) / 1000.0, core.run(STAT, 1, NONE, NONE), _next - FIRST_MODEL,
		core.run(STAT, 4, NONE, NONE), core.run(STAT, 5, NONE, NONE) / 1048576.0,
		core.run(STAT, 6, NONE, NONE) / 1048576.0, core.run(STAT, 3, NONE, NONE)]
