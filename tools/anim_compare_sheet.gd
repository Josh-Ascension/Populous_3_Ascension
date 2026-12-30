extends SceneTree
# Side-by-side strips of the ORIGINAL sprite animations and the Ascension 3D
# clips that replace them: the same person, facing and game turns through the
# real renderers (render/UnitSprite.gd and render/UnitModels.gd), sprite above
# and model below. Written for docs/ascension/animation_review_2026-12.md.
#
#   tools/anim_compare.sh <out_dir> [case-id-prefix ...]
#
# runs this (WINDOWED: --headless draws nothing) and lays the tiles out with
# tools/anim_compare_layout.py. Cases live in tools/anim_compare_cases.json:
#   id, unit (baked model folder), kind ("brave"|"wild"|"shaman"), subtype,
#   anim (original anim id: gives the bank and the profession kit),
#   dir (VSTART direction, 0 faces the viewer, 2 = screen right, 4 = away),
#   turns (list of game turns to photograph) or every + n, tribe,
#   extra (fields added to the person dict, what the overrides read),
#   clip + clip_turns (a render-only clip driven over that many turns),
#   freeze (hold this sprite frame), knock (the shove: wall-clock clip).
const UnitModels = preload("res://render/UnitModels.gd")
const UnitSprite = preload("res://render/UnitSprite.gd")
const ModelLoader = preload("res://render/ModelLoader.gd")
const AscensionModels = preload("res://render/AscensionModels.gd")
const TURN_S := 1.0 / 12.0
const W := 370
const H := 330
const CAM_PITCH := 20.4              # the decoded default view
const PROFESSION_TWO_TURN := 6       # the firewarrior: every anim two turns a frame

var atlas
var anim
var cam: Camera3D
var world: Node3D
var ums := {}


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var a := OS.get_cmdline_user_args()
	var out: String = a[0]
	DirAccess.make_dir_recursive_absolute(out)
	var cases: Array = JSON.parse_string(FileAccess.get_file_as_string(
		OS.get_environment("ANIM_CASES") if OS.has_environment("ANIM_CASES") else "res://tools/anim_compare_cases.json"))
	atlas = load("res://render/SpriteAtlas.gd").new()
	atlas.load_atlas()
	anim = load("res://render/UnitAnimation.gd").new()
	anim.load_animations()
	root.size = Vector2i(W * 2, H)
	world = Node3D.new()
	root.add_child(world)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color("9aa38c")
	world.add_child(env)
	cam = Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.near = 0.1
	cam.far = 60.0
	world.add_child(cam)
	cam.rotation_degrees = Vector3(-CAM_PITCH, 0, 0)
	cam.make_current()
	var manifest := []
	for c in cases:
		var want := a.size() < 2
		for i in range(1, a.size()):
			want = want or String(c["id"]).begins_with(a[i])
		if want:
			if c.has("model"):
				manifest.append(await _creature_case(c, out))
			else:
				manifest.append(await _case(c, out))
	var f := FileAccess.open(out + "/manifest.json", FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest))
	f.close()
	print("ANIM_COMPARE ", manifest.size(), " cases -> ", out)
	quit()


func _model(unit: String):
	if not ums.has(unit):
		var um = UnitModels.new()
		world.add_child(um)
		if not um.load_unit(unit):
			push_error("no baked unit " + unit)
		um._keep_rows = true
		ums[unit] = um
	return ums[unit]


func _case(c: Dictionary, out: String) -> Dictionary:
	var um = _model(c["unit"])
	var ar: Dictionary = _anims()[str(int(c["anim"]))]
	var sel: Dictionary = _selectors()[str(int(ar["selector"]))]
	var tribe := int(c.get("tribe", 0))
	var layers := {1: 2 * tribe}
	if int(sel["kit_class"]) > 0:
		layers[int(sel["kit_class"])] = 2 * int(sel["kit_id"])
	var shaman := String(c.get("kind", "brave")) == "shaman"
	var bank := int(ar["bank"]) + (tribe if shaman and int(ar["bank"]) < 98 else 0)  # 98: one skeleton for all
	var s = UnitSprite.new()
	world.add_child(s)
	s.direction = int(c.get("dir", 1))
	s.layers = {} if shaman else layers
	# the height is the stand pose's: set up on it, then change bank
	var stand := 53 + tribe if shaman else (1 if String(c.get("kind", "")) == "wild" else 6)
	s.setup(atlas, anim, stand, 1.0, 0 if shaman else tribe)
	if int(c.get("subtype", 2)) == PROFESSION_TWO_TURN:
		s.profession_step = 1
	# Ortho view, 1.9 units high, feet a little above the bottom edge.
	var zoom := float(c.get("zoom", 1.9))
	cam.size = zoom
	var half := zoom * float(W) / float(H) * 0.5
	var mid := zoom * 0.5 - float(c.get("floor", 0.45))
	cam.position = Vector3(half, 0, 0) + Basis.from_euler(Vector3(deg_to_rad(-CAM_PITCH), 0, 0)) * Vector3(0, mid, 20)
	s.position = Vector3.ZERO
	# (`shift` moves both bodies left, for a pose longer than the tile is wide)
	cam.position.x += float(c.get("shift", 0.0))
	um.side_offset = Vector3(half * 2.0, 0, 0)
	um.cam_basis = cam.global_transform.basis
	um.has_cam = true
	um.variety_on = bool(c.get("variety", false))
	um.calm_pray_on = true
	um.cast_on = true                      # the cast's lightning is part of its picture
	um.stride_on = false                   # nobody moves here; the clip's own clock
	var u := {"node": s, "subtype": int(c.get("subtype", 2)), "kind": c.get("kind", "brave"), "owner": tribe}
	var turns: Array = c.get("turns", [])
	if turns.is_empty():
		for i in range(int(c["n"])):
			turns.append(i * int(c.get("every", 1)))
	for r in ums.values():
		r.update([], 0.0)
	# One update standing still and unmarked, so the renderer has read a heading:
	# a shove or a look-round keeps the heading it already had.
	um.update([u], 0.0)
	u.merge((c.get("extra", {}) as Dictionary).duplicate(true), true)
	s.set_bank(bank)
	if c.has("freeze"):
		s.freeze_at(int(c["freeze"]))
	var tiles := []
	var last := int(turns.max())
	var clip_turns := float(c.get("clip_turns", 0))
	if c.has("clip"):
		u["model_clip"] = c["clip"]
	for t in range(last + 1):
		if t > 0:
			s.draw_tick(true)
			if u.get("stand") is Dictionary:
				u["stand"]["timer"] = int(u["stand"]["timer"]) - 1
		if clip_turns > 0:
			u["model_phase"] = clampf(float(c.get("phase0", 0.0)) + (1.0 - float(c.get("phase0", 0.0))) * float(t) / clip_turns, 0.0, 1.0)
		if bool(c.get("knock", false)):
			um._ko[s.get_instance_id()] = Time.get_ticks_msec() * 0.001 - t * TURN_S
		um.update([u], 0.0)
		if t in turns:
			await process_frame
			# not `await frame_post_draw`: a window macOS has covered is never drawn, and that waits for ever
			RenderingServer.force_draw(false)
			var img := root.get_texture().get_image()
			var p := "%s/%s_%03d" % [out, c["id"], t]
			img.get_region(Rect2i(0, 0, W, H)).save_png(p + "_s.png")
			img.get_region(Rect2i(W, 0, W, H)).save_png(p + "_m.png")
			var rows: Vector3 = um._st[s.get_instance_id()][UnitModels.S_ROWS] if um._st.has(s.get_instance_id()) and um._st[s.get_instance_id()][UnitModels.S_ROWS] is Vector3 else Vector3(-1, -1, 0)
			tiles.append({"t": t, "frame": s.current_frame(), "row": rows.x + rows.z, "clip": _clip_at(um, int(rows.x))})
		um.update([u], 0.5)
		um.update([u], 0.95)
	var res := c.duplicate()
	res["bank"] = bank
	res["anim_name"] = ar["name"]
	res["frames"] = s.frame_total()
	res["tiles"] = tiles
	res["fallback"] = um.sprite_fallbacks
	um.update([], 0.0)
	s.queue_free()
	return res


# A creature (the Angel of Death): the original's morph keyframes against the
# replacement's shape keys, one tile per keyframe, both turned `yaw` degrees.
var _models = null
var _asc = null


func _creature_case(c: Dictionary, out: String) -> Dictionary:
	if _models == null:
		_models = ModelLoader.new()
		_models.load_models()
		_asc = AscensionModels.new()
	for r in ums.values():
		r.update([], 0.0)
	var id := String(c["model"])
	var ws: float = _models.world_size(id)
	var orig: ArrayMesh = _models.mesh_with_morphs(id, c["frames_of"], ws)
	var both := [orig, _asc.creature_mesh(id, orig, 0)]
	var box: AABB = orig.get_aabb().merge((both[1] as Mesh).get_aabb())
	var r := box.size.length() * float(c.get("zoom", 0.62))
	cam.size = r
	var half := r * float(W) / float(H) * 0.5
	cam.position = Vector3(half, 0, 0) + cam.basis * Vector3(0, 0, 20)
	var mis := []
	for i in range(2):
		var mi := MeshInstance3D.new()
		mi.mesh = both[i]
		mi.extra_cull_margin = 8.0
		world.add_child(mi)
		mi.rotation_degrees.y = float(c.get("yaw", 0))
		mi.position = Vector3(i * 2.0 * half, 0, 0) - mi.basis * box.get_center()
		for si in range(mi.mesh.get_surface_count()):
			var m := mi.mesh.surface_get_material(si)
			if m is ShaderMaterial:
				m = m.duplicate()
				m.set_shader_parameter("curve_k", 0.0)
				m.set_shader_parameter("fade_enabled", false)
				mi.set_surface_override_material(si, m)
		mis.append(mi)
	var tiles := []
	for k in range(orig.get_blend_shape_count()):
		for mi in mis:
			for j in range(mi.mesh.get_blend_shape_count()):
				mi.set_blend_shape_value(j, 1.0 if j == k else 0.0)
		for _i in range(2):
			await process_frame
		RenderingServer.force_draw(false)
		var img := root.get_texture().get_image()
		var p := "%s/%s_%03d" % [out, c["id"], k]
		img.get_region(Rect2i(0, 0, W, H)).save_png(p + "_s.png")
		img.get_region(Rect2i(W, 0, W, H)).save_png(p + "_m.png")
		tiles.append({"t": k, "frame": k, "row": k, "clip": (both[1] as ArrayMesh).get_blend_shape_name(k)})
	for mi in mis:
		mi.queue_free()
	var res := c.duplicate()
	res["anim_name"] = id
	res["frames"] = orig.get_blend_shape_count()
	res["tiles"] = tiles
	return res


func _clip_at(um, row: int) -> String:
	for k in um.clips:
		var e: Dictionary = um.clips[k]
		if row >= int(e["row"]) and row < int(e["row"]) + int(e["frames"]):
			return "%s@%d/%d" % [k, row - int(e["row"]), int(e["frames"])]
	return "-"


var _raw = null


func _load_raw() -> Dictionary:
	if _raw == null:
		_raw = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/animations.json"))
	return _raw


func _anims() -> Dictionary:
	return _load_raw()["anims"]


func _selectors() -> Dictionary:
	return _load_raw()["selectors"]
