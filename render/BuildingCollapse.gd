extends MeshInstance3D
#
# A MESHY BUILDING FALLING DOWN (OURS; Settings.building_collapse, render only).
#
# tools/blender/sim_collapse.py breaks a building into pieces and drops them with
# Blender's rigid bodies, once, offline. This node replays one of those falls: ONE
# mesh (all the pieces, standing), its material turning and moving each piece in
# the vertex shader (ASC_COLLAPSE in render/model_ascension.gdshader) from a table
# of movements. So a falling building is a few draw calls and no physics.
#
# THE SIM IS UNTOUCHED. The engine's own flying pieces (render/BuildingDebris.gd)
# are thrown, fly, land and sound exactly as before; Main only hides them while a
# fall is drawn in their place. It runs on the GAME TURN clock, so it slows,
# speeds up and pauses with the game. Never saved: a game loaded in the middle
# of a fall shows the engine's pieces instead.
#
# THE GROUND: the falls were simulated on level ground. Each game turn turn()
# reads the real ground under every piece and hands the difference to the shader,
# so rubble lies on a slope and rides ground that is still moving.
#
# THE FALLS: ascension_data/models/collapse/<set>_t<k>_<old>_<new>.res, the pieces
# between two of the stages the game draws and every fall made for them
# (tools/ascension/pack_collapse.gd). A building with no file for what happened to
# it keeps the flying chunks.

const DIR := "res://ascension_data/models/collapse/"
const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const CULL_MARGIN := 16.0
const TURN_S := 0.083
const HOLD_TURNS := 26        # rubble lies this long after the fall (about 2 s)
const SINK_TURNS := 22        # then goes into the ground
const SLOTS := 16             # falls drawn at once; past that, the flying chunks
const MAX_PIECES := 256
const GRAVITY := 11.0          # cells/s2, as tools/blender/sim_collapse.py
const GONE := -1              # `now` of a building with nothing left standing
# A piece standing over uneven ground keeps its place until it has moved this far
# (cells), so nothing jumps at the instant the fall starts.
const SETTLE_DIST := 0.5

static var _clips := {}       # path -> ArrayMesh (null: none)
static var _ground_img: Image
static var _ground_tex: ImageTexture
static var _slots := {}       # slot -> instance id of the fall using it

var clip := ""
var age := 0                  # game turns since it began
var of := 0                   # instance id of the building it came from
var gave_way := -1            # `age` when the stage its rubble lies on fell in turn
var dust_turn := 0            # when the dust goes up: as the first big pieces land
var _slot := -1
var _now := 0.0               # game turns since it began, as last drawn
var _soot := 0.0
var _frames := 1
var _fps := 30.0
var _table: Image
var _width := 0
var _base := Vector3i.ZERO    # the building's engine point at the start
var _err := PackedFloat32Array()    # ground under each standing piece, from the base
var _dy := PackedFloat32Array()


# The damage stages building `key` (AscensionModels.meshy_stage_file) is drawn at on
# its way down, a 100-point hit at a time. A dwelling has 300 hit points and skips
# stages 3 and 0; the others have 500 to 1100. As clips_of() in sim_collapse.py.
static func steps_of(key: String) -> Array:
	return [2, 1] if key.begins_with("dwelling") else [3, 2, 1, 0]


# The fall made for going from `old` (4: the finished model) straight to `now`.
static func clip_name(old: int, now: int, cause: String, steps: Array) -> String:
	if old == 4 and now == GONE:
		return {"volcano": "volcano", "land": "quake"}.get(cause, "")
	var chain: Array = [4] + steps + [GONE]
	var i := chain.find(old)
	if i < 0 or i + 1 >= chain.size() or chain[i + 1] != now:
		return ""
	if old == 4 and cause == "fire":
		return "fire"
	if now == GONE and cause != "attack":
		return "fire_end"
	return "war%d" % (i + 1)


# The falls that take a building drawn at `old` to `now`, as [clip, old, now]: the
# one made for it, else one per stage in between, all played at once. A building
# hit while it burns needs that: it is drawn whole until the fire is out, though
# the fire has already cost it a stage.
static func falls(old: int, now: int, cause: String, steps: Array) -> Array:
	var one := clip_name(old, now, cause, steps)
	if one != "":
		return [[one, old, now]]
	var out := []
	var at := old
	for to in steps + [GONE]:
		if to >= at or to < now:
			continue
		var step := clip_name(at, to, cause, steps)
		if step == "":
			return []
		out.append([step, at, to])
		at = to
	return out if at == now else []


static func clip_mesh(key: String, name_: String, old: int, now: int) -> ArrayMesh:
	if key == "" or name_ == "":
		return null
	var path := "%s%s_%s_%s.res" % [DIR, key, "f" if old > 3 else "d%d" % old,
		"gone" if now == GONE else "d%d" % now]
	if not _clips.has(path):
		_clips[path] = load(path) if ResourceLoader.exists(path) else null
	var m: ArrayMesh = _clips[path]
	return m if m != null and (m.get_meta(&"clips") as Dictionary).has(name_) else null


static func table_of(m: ArrayMesh, name_: String) -> Image:
	return (m.get_meta(&"clips") as Dictionary)[name_]


static func ground_texture() -> ImageTexture:
	if _ground_tex == null:
		_ground_img = Image.create(MAX_PIECES, SLOTS, false, Image.FORMAT_RGF)
		_ground_tex = ImageTexture.create_from_image(_ground_img)
	return _ground_tex


# Begin the fall `mesh` (clip_mesh) where the building's node stands. `mats` is
# AscensionModels.collapse_materials'. False when every slot is taken.
func begin(m: ArrayMesh, mats: Dictionary, name_: String, xf: Transform3D, w) -> bool:
	for s in range(SLOTS):
		if not _slots.has(s) or not is_instance_id_valid(int(_slots[s])):
			_slot = s
			break
	if _slot < 0:
		return false
	_slots[_slot] = get_instance_id()
	clip = name_
	dust_turn = 0 if clip == "volcano" else 6
	_frames = int(m.get_meta(&"frames"))
	_fps = float(m.get_meta(&"fps"))
	_width = int(m.get_meta(&"pieces"))
	_table = table_of(m, name_)
	mesh = m
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for si in range(m.get_surface_count()):
		set_surface_override_material(si, mats[m.surface_get_name(si)])
	extra_cull_margin = CULL_MARGIN
	basis = xf.basis
	var o := GlobeMesh.world_to_grid_f(xf.origin)
	_base.x = int(round(o.x * 512.0)) + 256
	_base.y = int(round(o.y * 512.0)) + 256
	_base.z = EnginePhysics.ground_at(w, _base.x & 0xffff, _base.y & 0xffff)
	_err.resize(_width)
	_dy.resize(_width)
	var k := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	for i in range(_width):
		_err[i] = _ground(w, i, Vector3.ZERO) * k
	_sample(w)
	_sample(w)
	return true


# The ground under piece `i` moved by `off` (model frame), above the base altitude.
func _ground(w, i: int, off: Vector3) -> int:
	var c := _table.get_pixel(i, 0)
	var p := basis * (Vector3(c.r, c.g, c.b) + off)
	return EnginePhysics.ground_at(w, (_base.x + int(p.x * 512.0)) & 0xffff,
		(_base.y - int(p.z * 512.0)) & 0xffff) - _base.z


func frame_at(turns: float) -> float:
	return clampf(turns * TURN_S * _fps, 0.0, float(_frames - 1))


func _sample(w) -> void:
	var k := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	var row := 1 + 2 * int(frame_at(float(age)))
	for i in range(_width):
		var c := _table.get_pixel(i, row)
		var off := Vector3(c.r, c.g, c.b)
		var old := _dy[i]
		var far := clampf(off.length() / SETTLE_DIST, 0.0, 1.0)
		_dy[i] = float(_ground(w, i, off)) * k - _err[i] * (1.0 - far)
		if gave_way >= 0:
			var t := float(age - gave_way) * TURN_S
			_dy[i] -= minf(_table.get_pixel(i, 0).a * basis.y.length(), 0.5 * GRAVITY * t * t)
		_ground_img.set_pixel(i, _slot, Color(old, _dy[i], 0.0))
	_ground_tex.update(_ground_img)


# What the rubble of this fall was lying on has gone: whatever ended up off the
# ground comes down to it.
func give_way() -> void:
	if gave_way < 0:
		gave_way = age


func cell() -> Vector2i:
	return Vector2i((_base.x >> 9) & 127, (_base.y >> 9) & 127)


# One game turn; false once it has gone.
func turn(w) -> bool:
	age += 1
	var fall := int(ceil(float(_frames) / (_fps * TURN_S)))
	if age > fall + HOLD_TURNS + SINK_TURNS:
		return false
	_sample(w)
	return true


# Each drawn frame. `place(x, y, z)` is Main's engine point -> world mapping, so the
# fall stays on its spot while the camera moves; `frac` how far into the turn.
func show_at(place: Callable, frac: float) -> void:
	position = place.call(_base.x, _base.y, _base.z)
	var fall := int(ceil(float(_frames) / (_fps * TURN_S)))
	var t := float(age) + frac
	_now = t
	set_instance_shader_parameter(&"collapse", Vector4(frame_at(t), float(_slot), frac,
		clampf((t - float(fall + HOLD_TURNS)) / float(SINK_TURNS), 0.0, 1.0)))


# The pieces of a building that burns are as black as its walls were, and stay so.
# `soot` and `heat` 0..1, `height` the building's (BuildingFireVfx.burn_of).
func set_burn(soot: float, heat: float, height: float) -> void:
	_soot = maxf(_soot, soot)
	set_instance_shader_parameter(&"collapse_burn", Vector3(_soot, heat, maxf(height, 0.1)))


# The piece that stood nearest to `p` (the building's own frame), as [piece, how far].
func nearest_piece(p: Vector3) -> Array:
	var best := -1
	var far := INF
	for i in range(_width):
		var c := _table.get_pixel(i, 0)
		var d := p.distance_to(Vector3(c.r, c.g, c.b))
		if d < far:
			far = d
			best = i
	return [best, far]


# Where the point `p` of the standing building is now if it went with piece `i`, in
# the building's own frame. `hold` 1 keeps it on its spot, 0 draws it to the middle.
func point_on(i: int, p: Vector3, hold: float) -> Vector3:
	var f := frame_at(_now)
	var a := 1 + 2 * int(f)
	var b := 1 + 2 * mini(int(f) + 1, _frames - 1)
	var c := _table.get_pixel(i, a).lerp(_table.get_pixel(i, b), f - floorf(f))
	var q := _table.get_pixel(i, a + 1).lerp(_table.get_pixel(i, b + 1), f - floorf(f))
	var m := _table.get_pixel(i, 0)
	var mid := Vector3(m.r, m.g, m.b)
	return mid + Vector3(c.r, c.g + _dy[i] / basis.y.length(), c.b) \
		+ Quaternion(q.r, q.g, q.b, q.a).normalized() * ((p - mid) * hold)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _slot >= 0 \
			and int(_slots.get(_slot, 0)) == get_instance_id():
		_slots.erase(_slot)
