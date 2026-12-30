extends CanvasLayer
#
# OURS — "Preparing graphics", the Ascension edition's first-launch screen. The
# original has no shaders and no such screen; the Faithful edition never shows
# it (its loading screen is ui/LoadingScreen.gd, a decode).
#
# A graphics driver compiles each shader the first time it is drawn, and Godot
# waits for it inside the frame. On an empty cache that froze the game twice
# (once at the level's first frame, once when the land first came into view)
# and then again for each spell family as it warmed. This screen does the same
# work behind a bar, in three parts:
#   1. SHADERS   every shader text in ascension_data/shader_manifest.json, one
#                at a time, drawn on a speck under the screen before the
#                level is built, on the kinds of mesh it is used on. The
#                engine keeps each result on disk by its text, so the
#                level's own copies are read back instead of compiled.
#   2. THE LEVEL the built level, sim held at tick 0, uncovered behind the
#                screen a few instances per frame: the driver's final step for
#                each material on each kind of mesh.
#   3. EFFECTS   the spell looks' own prewarms (Main.vfx_warm_take), one family
#                per frame instead of one every half second of play.
# Afterwards user://graphics_ready.cfg records what was prepared (`fingerprint`),
# and the screen stays away until the shaders, the game build, the engine, the
# graphics card or the operating system changes.
#
# The manifest lists where each text comes from, not the text: a .gdshader and
# the lines a look inserts into it, so an edited shader needs no new manifest.
# Regenerate it when a look gains a new variant: tools/shader_manifest.sh. A
# missing or stale entry costs a longer wait later, never an error.

const BitmapFont = preload("res://ui/BitmapFont.gd")
const MenuStyle = preload("res://ui/MenuStyle.gd")
const BuildInfo = preload("res://BuildInfo.gd")
const LaunchArgs = preload("res://LaunchArgs.gd")
const VfxLights = preload("res://render/VfxLights.gd")
const SunRays = preload("res://render/SunRays.gd")

const STAMP := "user://graphics_ready.cfg"
const CACHE_DIR := "user://shader_cache"
const MANIFEST := "res://ascension_data/shader_manifest.json"
# What the High quality look (Settings.quality) draws with besides: prepared only
# for a player who has it on, on the first level opened with it.
const MANIFEST_HIGH := "res://ascension_data/shader_manifest_high.json"
const SHADER_DIRS := ["res://render", "res://render/vfx", "res://ui"]
const FE_FONT_DIR := "res://gamedata/fe_fonts/"
const FONT_TEXT := 3
const FONT_TITLE := 7
# The front end font has no comma: keep these to words and full stops.
const TITLE := "Preparing graphics"
const NOTE := "This happens once and can take a few minutes"
const BAR_BACK := Color(0.10, 0.07, 0.03)
const BAR_FILL := Color(0.93, 0.72, 0.25)
const BAR_EDGE := Color(0.93, 0.80, 0.45)

# The bar's share of each part, from first launches timed on an M1.
const SHARE := [0.90, 0.08, 0.02]
const DEFAULT_FORMAT := Mesh.ARRAY_FORMAT_VERTEX | Mesh.ARRAY_FORMAT_NORMAL \
	| Mesh.ARRAY_FORMAT_TANGENT | Mesh.ARRAY_FORMAT_TEX_UV | Mesh.ARRAY_FORMAT_INDEX
const SPECK_LAYER := 1 << 19
const FENCE := "shader_type particles;\nvoid start() { CUSTOM.x = %f; }\n"
const FAMILIES := 12            # about how many spell families warm
const QUIET_FRAMES := 4         # frames with no family asking = all warmed

var high := false               # Main sets it: the High quality look is on
var rays := false               # ...with traced sun shadows
var _view: Control = null
var _part := 0
var _frac := 0.0
var _label := ""
var _token := false
var _taken := 0
var _fences := 0
var _t0 := 0


# --- when it shows ------------------------------------------------------------

# Pure, so the suite pins it: `ready` is the stamp's fingerprint.
static func needed(edition: String, harness: bool, headless: bool, forced: bool,
		cache_there: bool, ready: String, now: String) -> bool:
	if headless or edition != "ascension":
		return false
	if forced:
		return true
	return not harness and (not cache_there or ready != now)


static func wanted(settings) -> bool:
	var args := LaunchArgs.user_args()
	if settings == null:
		return false
	return needed(String(settings.edition), "--shot" in args,
		DisplayServer.get_name() == "headless", "--prep-graphics" in args,
		DirAccess.dir_exists_absolute(CACHE_DIR), stamped(is_high(settings)),
		fingerprint(is_high(settings)))


# High's sun shadows will be traced here.
static func is_rayed(settings) -> bool:
	return is_high(settings) and str(settings.sun_shadows) == "traced" and SunRays.available()


static func is_high(settings) -> bool:
	return settings != null and str(settings.quality) == "high"


static func stamped(high := false) -> String:
	var c := ConfigFile.new()
	return String(c.get_value("graphics", "ready_high" if high else "ready", "")) if c.load(STAMP) == OK else ""


static func fingerprint(high := false) -> String:
	var h := HashingContext.new()
	h.start(HashingContext.HASH_SHA256)
	for s in [BuildInfo.label(), Engine.get_version_info().get("string", ""),
			RenderingServer.get_video_adapter_name(),
			RenderingServer.get_video_adapter_api_version(),
			OS.get_name(), OS.get_version(),
			FileAccess.get_file_as_string(MANIFEST),
			FileAccess.get_file_as_string(MANIFEST_HIGH) if high else ""]:
		h.update((String(s) + "\n").to_utf8_buffer())
	for path in shader_files():
		h.update((path + "\n" + base_code(path) + "\n").to_utf8_buffer())
	return h.finish().hex_encode()


# An export lists a text shader under its own name; includes are resources too.
static func shader_files() -> PackedStringArray:
	var out := PackedStringArray()
	for d in SHADER_DIRS:
		for f in ResourceLoader.list_directory(d):
			if f.ends_with(".gdshader") or f.ends_with(".gdshaderinc"):
				out.append(d + "/" + f)
	out.sort()
	return out


static func base_code(path: String) -> String:
	var r = load(path) if ResourceLoader.exists(path) else null
	return String(r.code) if r is Shader or r is ShaderInclude else ""


# --- the manifest ---------------------------------------------------------------

# One entry -> shader text. {"file": path} is the file as it stands; "after" and
# "insert" put lines straight after a marker; "swap" [[from, to]..] rewrites
# text; {"code": ...} is a shader that lives inside a script.
static func entry_code(e: Dictionary) -> String:
	if e.has("code"):
		return String(e["code"])
	var code := base_code(String(e.get("file", "")))
	for s in e.get("swap", []):
		code = code.replace(String(s[0]), String(s[1]))
	if e.has("insert"):
		var after := String(e.get("after", ""))
		var at := code.find(after)
		if at < 0:
			return ""
		at += after.length()
		code = code.substr(0, at) + String(e["insert"]) + code.substr(at)
	return code


# "draw" lists what the shader was seen on, since a driver's final step depends
# on the mesh too: [surface format, primitive, instancing], instancing being -1
# for a plain mesh, else 1 for per-instance colours + 2 for custom data.
# A fourth number, 1, means it was seen fading out (instance transparency).
# Returns [[text, draw], ..], or [[{"class", ..}, draw], ..] for one of Godot's
# own materials, whose shader the engine writes from its settings.
static func manifest(high := false, rays := false) -> Array:
	var out := _read_list(MANIFEST)
	if high:
		out.append_array(_read_list(MANIFEST_HIGH))
		if rays:
			for e in out:
				if e[0] is String:
					e[0] = rayed(e[0])
	return out


# A lit shader as it is with traced sun shadows (render/SunRays.gd): the define
# goes in straight after the lit one, as AscShade, TerrainMaterial and
# GroundScatter put it. So the one list serves both kinds of shadow.
static func rayed(code: String) -> String:
	for d in ["\n#define HQ_LIT\n", "\n#define TERRAIN_HQ\n"]:
		code = code.replace(d, d + "#define HQ_RAYS\n")
	return code


static func _read_list(path: String) -> Array:
	var out: Array = []
	var d = JSON.parse_string(FileAccess.get_file_as_string(path)) \
		if FileAccess.file_exists(path) else null
	if not (d is Array):
		return out
	for e in d:
		if e.has("class"):
			out.append([e, e.get("draw", [])])
			continue
		var c := entry_code(e)
		if c != "":
			out.append([c, e.get("draw", [])])
	return out


# What `manifest` lists -> a material to draw or to bake.
static func material_from(what) -> Material:
	if what is String:
		var sm := ShaderMaterial.new()
		sm.shader = Shader.new()
		sm.shader.code = what
		return sm
	var m: Material = ClassDB.instantiate(String(what["class"]))
	for k in what.get("set", {}):
		var v = what["set"][k]
		m.set(k, v if v is bool else int(v))
	for k in what.get("textures", {}):
		m.set(k, ClassDB.instantiate(String(what["textures"][k])))
	return m


# The reverse, for the list: the settings of `m` that differ from a new one's.
# Colours and amounts are left out, since they never change the shader.
static func describe(m: Material) -> Dictionary:
	var set_ := {}
	var tex := {}
	var plain: Material = ClassDB.instantiate(m.get_class())
	for p in m.get_property_list():
		var k := String(p["name"])
		if not (int(p["usage"]) & PROPERTY_USAGE_STORAGE) or k.begins_with("resource_") \
				or k in ["script", "render_priority", "next_pass"]:
			continue
		if int(p["type"]) in [TYPE_BOOL, TYPE_INT] and m.get(k) != plain.get(k):
			set_[k] = m.get(k)
		elif int(p["type"]) == TYPE_OBJECT and m.get(k) is Texture:
			tex[k] = "CurveTexture" if m.get(k) is CurveTexture else "GradientTexture1D"
	var out := {"class": m.get_class()}
	if not set_.is_empty():
		out["set"] = set_
	if not tex.is_empty():
		out["textures"] = tex
	return out


# A speck of a mesh in surface format `fmt`: one triangle with every array the
# format names, laid out as the format says.
static func speck(fmt: int, prim: int) -> ArrayMesh:
	var n := 3 if prim >= Mesh.PRIMITIVE_TRIANGLES else 2
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var v := PackedVector3Array()
	var nm := PackedVector3Array()
	var tn := PackedFloat32Array()
	var col := PackedColorArray()
	var uv := PackedVector2Array()
	for i in range(n):
		v.append(Vector3(0.001 * (i % 2), 0.001 * (i / 2), 0))
		nm.append(Vector3.BACK)
		tn.append_array([1.0, 0.0, 0.0, 1.0])
		col.append(Color.WHITE)
		uv.append(Vector2(0.5 * i, 0.5))
	a[Mesh.ARRAY_VERTEX] = v
	if fmt & Mesh.ARRAY_FORMAT_NORMAL:
		a[Mesh.ARRAY_NORMAL] = nm
	if fmt & Mesh.ARRAY_FORMAT_TANGENT:
		a[Mesh.ARRAY_TANGENT] = tn
	if fmt & Mesh.ARRAY_FORMAT_COLOR:
		a[Mesh.ARRAY_COLOR] = col
	if fmt & Mesh.ARRAY_FORMAT_TEX_UV:
		a[Mesh.ARRAY_TEX_UV] = uv
	if fmt & Mesh.ARRAY_FORMAT_TEX_UV2:
		a[Mesh.ARRAY_TEX_UV2] = uv
	for c in range(4):
		if fmt & (Mesh.ARRAY_FORMAT_CUSTOM0 << c):
			var kind := (fmt >> (Mesh.ARRAY_FORMAT_CUSTOM_BASE
				+ c * Mesh.ARRAY_FORMAT_CUSTOM_BITS)) & Mesh.ARRAY_FORMAT_CUSTOM_MASK
			if kind >= Mesh.ARRAY_CUSTOM_R_FLOAT:
				var fl := PackedFloat32Array()
				fl.resize(n * (kind - Mesh.ARRAY_CUSTOM_R_FLOAT + 1))
				a[Mesh.ARRAY_CUSTOM0 + c] = fl
			else:
				var by := PackedByteArray()
				by.resize(n * (8 if kind == Mesh.ARRAY_CUSTOM_RGBA_HALF else 4))
				a[Mesh.ARRAY_CUSTOM0 + c] = by
	if fmt & Mesh.ARRAY_FORMAT_INDEX:
		a[Mesh.ARRAY_INDEX] = PackedInt32Array(range(n))
	var keep := fmt & (Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES | Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE)
	for c in range(4):
		keep |= fmt & (Mesh.ARRAY_FORMAT_CUSTOM_MASK << (Mesh.ARRAY_FORMAT_CUSTOM_BASE
			+ c * Mesh.ARRAY_FORMAT_CUSTOM_BITS))
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(prim, a, [], {}, keep)
	return mesh


# --- the work --------------------------------------------------------------------

func _ready() -> void:
	layer = 210                          # over the loading screen (200)
	process_mode = Node.PROCESS_MODE_ALWAYS
	_t0 = Time.get_ticks_msec()
	_view = Control.new()
	_view.set_anchors_preset(Control.PRESET_FULL_RECT)
	_view.mouse_filter = Control.MOUSE_FILTER_STOP
	_view.draw.connect(_paint)
	add_child(_view)


# Nothing under the screen may take a key or a click.
func _input(event: InputEvent) -> void:
	if event is InputEventKey or event is InputEventMouse:
		get_viewport().set_input_as_handled()


# Show `label` at this point of the bar and let it reach the screen BEFORE the
# work that follows freezes the frame.
func _show(part: int, frac: float, label: String) -> void:
	_part = part
	_frac = clampf(frac, 0.0, 1.0)
	_label = label
	_view.queue_redraw()
	await get_tree().process_frame


func progress() -> float:
	var p := 0.0
	for i in range(_part):
		p += float(SHARE[i])
	return p + float(SHARE[_part]) * _frac


# Part 1. A shader compiles when something is first DRAWN with it, and that
# frame waits. So each one is drawn, one per frame, on a speck under the screen
# in front of a camera of its own.
func compile_shaders() -> void:
	VfxLights.ensure_globals()           # shaders name these; they must exist first
	await _show(0, 0.0, "Land and people")
	await get_tree().process_frame
	var back := get_viewport().get_camera_3d()
	var stage := _make_stage()
	var list := manifest(high, rays)
	for i in range(list.size()):
		await _show(0, float(i) / list.size(),
			"Land and people" if i * 3 < list.size() else "Spells")
		var m := material_from(list[i][0])
		var n := _draw_once(stage, m, list[i][1])
		await get_tree().process_frame       # placed...
		await get_tree().process_frame       # ...and drawn
		_catch_up()
		if n != null:
			n.queue_free()
	if back != null:
		back.make_current()
	stage.queue_free()
	await get_tree().process_frame
	print("GRAPHICS_PREP shaders=%d ms=%d" % [list.size(), Time.get_ticks_msec() - _t0])


# After a shader is first drawn the engine queues its final, faster version on
# its worker threads, and that backlog (up to a minute of it) would land on
# whatever waited next. There is no call to ask how far it has got, but freeing
# a PARTICLES shader waits for that shader's own compile, which was queued last:
# so a throwaway one is a fence. Each needs a text of its own, or the driver
# answers from its cache without queueing.
func _catch_up() -> void:
	_fences += 1
	var sh := Shader.new()
	sh.code = FENCE % (float(_fences) / 1024.0)
	sh = null


# The level's own light and environment are already up (Main._setup_render), so
# a speck compiles for the same passes the level draws. A camera of its own that
# sees only the specks' layer keeps the half-built level out of the picture.
func _make_stage() -> Node3D:
	var stage := Node3D.new()
	add_child(stage)
	var cam := Camera3D.new()
	stage.add_child(cam)
	cam.cull_mask = SPECK_LAYER
	cam.current = true
	return stage


# One small thing wearing `m`, of the kind its shader_type draws.
func _draw_once(stage: Node3D, m: Material, draw: Array) -> Node:
	var out: Node = null
	var mode := Shader.MODE_SPATIAL
	if m is ShaderMaterial:
		mode = m.shader.get_mode()
	elif m is ParticleProcessMaterial:
		mode = Shader.MODE_PARTICLES
	match mode:
		Shader.MODE_SPATIAL:
			out = Node3D.new()
			for d in (draw if not draw.is_empty() else [[int(DEFAULT_FORMAT),
					Mesh.PRIMITIVE_TRIANGLES, -1]]):
				var mesh := speck(int(d[0]), int(d[1]))
				var g: GeometryInstance3D
				if int(d[2]) < 0:
					g = MeshInstance3D.new()
					g.mesh = mesh
				else:
					g = MultiMeshInstance3D.new()
					g.multimesh = MultiMesh.new()
					g.multimesh.transform_format = MultiMesh.TRANSFORM_3D
					g.multimesh.use_colors = int(d[2]) & 1 != 0
					g.multimesh.use_custom_data = int(d[2]) & 2 != 0
					g.multimesh.mesh = mesh
					g.multimesh.instance_count = 1
					g.multimesh.set_instance_transform(0, Transform3D.IDENTITY)
				g.material_override = m
				g.layers = SPECK_LAYER
				if d.size() > 3:
					g.transparency = 0.5         # seen fading out: another pass draws it
				g.extra_cull_margin = 100.0  # some looks move their vertices
				g.position = Vector3(0, 0, -2)
				out.add_child(g)
		Shader.MODE_PARTICLES:
			var p := GPUParticles3D.new()
			p.amount = 1
			p.process_material = m
			p.layers = SPECK_LAYER
			p.draw_pass_1 = QuadMesh.new()
			p.draw_pass_1.size = Vector2(0.002, 0.002)
			p.visibility_aabb = AABB(Vector3.ONE * -50.0, Vector3.ONE * 100.0)
			p.position = Vector3(0, 0, -2)
			out = p
		Shader.MODE_SKY:
			return null                      # the level's own sky is already drawing
		Shader.MODE_CANVAS_ITEM:
			var r := ColorRect.new()
			r.size = Vector2(1, 1)
			r.material = m
			r.z_index = -1
			add_child(r)
			move_child(r, 0)                 # under the screen
			return r
	if out != null:
		stage.add_child(out)
	return out


# Part 2: every 3D instance under `root` that would draw is hidden at the
# rendering server (the nodes' own `visible` is never touched), then shown one
# new material-and-mesh pairing per frame.
func reveal(root: Node) -> void:
	var seen := {}
	var firsts: Array = []
	var hidden: Array = []
	for n in root.find_children("*", "GeometryInstance3D", true, false):
		var g := n as GeometryInstance3D
		if not g.is_visible_in_tree():
			continue
		RenderingServer.instance_set_visible(g.get_instance(), false)
		hidden.append(g)
		var k := pairing(g)
		if not seen.has(k):
			seen[k] = true
			firsts.append(g)
	get_viewport().disable_3d = false
	await _show(1, 0.0, "Building the world")
	await get_tree().process_frame       # sky, light and screen effects alone
	_catch_up()
	for i in range(firsts.size()):
		_uncover(firsts[i])
		await _show(1, float(i + 1) / firsts.size(), "Building the world")
		_catch_up()
	for g in hidden:
		_uncover(g)
	await get_tree().process_frame
	await get_tree().process_frame
	print("GRAPHICS_PREP pairings=%d instances=%d ms=%d"
		% [firsts.size(), hidden.size(), Time.get_ticks_msec() - _t0])


static func _uncover(g) -> void:
	if is_instance_valid(g) and (g as Node3D).is_inside_tree():
		RenderingServer.instance_set_visible(g.get_instance(), g.is_visible_in_tree())


# What decides a pipeline: the kind of node, the vertex format, the shaders.
static func pairing(g: GeometryInstance3D) -> String:
	var parts := PackedStringArray([g.get_class(), str(g.cast_shadow)])
	for m in materials_of(g):
		parts.append(_material_key(m))
	var mesh = g.get("mesh")
	if mesh == null and g is MultiMeshInstance3D and g.multimesh != null:
		mesh = g.multimesh.mesh
		parts.append("%s%s" % [g.multimesh.use_colors, g.multimesh.use_custom_data])
	if mesh is ArrayMesh:
		for s in range(mesh.get_surface_count()):
			parts.append(str(mesh.surface_get_format(s)))
	elif mesh != null:
		parts.append(mesh.get_class())
	return "|".join(parts)


static func _material_key(m: Material) -> String:
	if m is ShaderMaterial:
		return str(m.shader.get_instance_id()) if m.shader != null else "-"
	if m is BaseMaterial3D:
		return "b%d%d%d%d%d" % [m.shading_mode, m.transparency, m.blend_mode, m.cull_mode,
			m.billboard_mode]
	return "-"


# Every material `n` draws with, the next_pass chains included.
static func materials_of(n: Node) -> Array:
	var out: Array = []
	if n is CanvasItem:
		out.append(n.material)
	if n is GeometryInstance3D:
		out.append(n.material_override)
		out.append(n.material_overlay)
	var meshes: Array = []
	if n is MeshInstance3D and n.mesh != null:
		meshes.append(n.mesh)
		for s in range(n.get_surface_override_material_count()):
			out.append(n.get_surface_override_material(s))
	elif n is MultiMeshInstance3D and n.multimesh != null and n.multimesh.mesh != null:
		meshes.append(n.multimesh.mesh)
	elif n is GPUParticles3D:
		out.append(n.process_material)
		for i in range(n.draw_passes):
			if n.get_draw_pass_mesh(i) != null:
				meshes.append(n.get_draw_pass_mesh(i))
	elif n is Trail3D:
		out.append(n.material)
	elif n is WorldEnvironment and n.environment != null and n.environment.sky != null:
		out.append(n.environment.sky.sky_material)
	for m in meshes:
		for s in range(m.get_surface_count()):
			out.append(m.surface_get_material(s))
	var all: Array = []
	for m in out:
		while m != null and m not in all:
			all.append(m)
			m = m.next_pass
	return all


# Part 3. Main's prewarms ask here instead of waiting for the game clock:
# one family a frame, until none has asked for a few frames.
func take_token() -> bool:
	if not _token:
		return false
	_token = false
	_taken += 1
	return true


func warm_effects(each_frame: Callable) -> void:
	var quiet := 0
	while quiet < QUIET_FRAMES:
		var before := _taken
		_token = true
		each_frame.call()
		await _show(2, float(_taken) / FAMILIES, "Spells")
		_catch_up()
		quiet = quiet + 1 if _taken == before else 0
	_token = false
	print("GRAPHICS_PREP families=%d ms=%d" % [_taken, Time.get_ticks_msec() - _t0])


func finish() -> void:
	var c := ConfigFile.new()
	c.load(STAMP)
	c.set_value("graphics", "ready", fingerprint())     # the high list holds the other
	if high:
		c.set_value("graphics", "ready_high", fingerprint(true))
	c.save(STAMP)
	queue_free()


# --- the picture -------------------------------------------------------------------

func _paint() -> void:
	var vp := _view.get_viewport_rect().size
	_view.draw_rect(Rect2(Vector2.ZERO, vp), Color.BLACK)
	var px := maxf(vp.y / 480.0, 1.0)
	var tf = BitmapFont.load_font(FE_FONT_DIR, FONT_TEXT, "fe")
	var bf = BitmapFont.load_font(FE_FONT_DIR, FONT_TITLE, "fe")
	if tf == null or bf == null:
		return
	var tile := 16.0 * px
	var line_h: float = tf.line_height * px
	var title_h: float = bf.line_height * px
	var bar_h := 12.0 * px
	var gap := line_h * 0.7
	var w: float = maxf(tf.measure(NOTE).x * px, 300.0 * px)
	var h := title_h + line_h + gap + bar_h + gap * 0.6 + line_h
	var cols := int(ceil((w + 2.0 * tile) / tile)) + 1
	var rows := int(ceil((h + 2.0 * tile) / tile)) + 1
	MenuStyle.draw_hfx_pane(_view, Vector2((vp.x - cols * tile) * 0.5,
		(vp.y - rows * tile) * 0.5), cols, rows, px, 1.0)
	var y := (vp.y - h) * 0.5
	_centre(bf, TITLE, y, px)
	y += title_h
	_centre(tf, NOTE, y, px)
	y += line_h + gap
	var bar := Rect2((vp.x - w) * 0.5, y, w, bar_h)
	_view.draw_rect(bar, BAR_BACK)
	_view.draw_rect(Rect2(bar.position, Vector2(bar.size.x * progress(), bar.size.y)), BAR_FILL)
	_view.draw_rect(bar, BAR_EDGE, false, maxf(1.0, px))
	y += bar_h + gap * 0.6
	_centre(tf, "%s   %d%%" % [_label, int(progress() * 100.0)], y, px)


# A dark copy a pixel down and right first: the menu fonts are close to the
# stone pane in colour.
func _centre(f, s: String, y: float, px: float) -> void:
	var o := Vector2((_view.get_viewport_rect().size.x - f.measure(s).x * px) * 0.5, y)
	f.draw(_view, o + Vector2(px, px), s, px, Color(0, 0, 0, 0.85))
	f.draw(_view, o, s, px)
