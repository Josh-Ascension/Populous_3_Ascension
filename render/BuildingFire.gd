extends Node3D
# The flames on a BURNING building — thing type 5 subtype 10.
#
# DECODED in docs/formats/building-destruction-visuals.md §3, from
# `FUN_00408840 @0x408840` (the state-4 enter, which plants them),
# `FUN_004a6b20 @0x4a6b20` (the flame's create) and
# `FUN_004a7170 @0x4a7170` (its state-3 think).
#
# Three facts shape the whole module and each of them is easy to get wrong:
#
# 1. **A FLAME IS A MODEL, NOT A SPRITE.** `thing[+0x33] = 5` is an index into
#    the loaded OBJS, and graphic kind 2 puts it in class 3 = 3D model. The
#    engine's hard-coded model numbers use the `objs0-1..7` numbering rather
#    than `OBJS0-0`'s — the same +38 shift `building-footprints.md` records for
#    shape ids — so in the file this project renders, engine model 5 is
#    **obj012**. That is one of the two meshes an earlier session filed as
#    "junk with billboard panels sticking out"; the panels are the fire.
#
# 2. **THE FIRE POINTS ARE SHAPES ATTACH SLOTS 6..11**, the same 13-entry array
#    whose slots 0..2 are the chimneys `BuildingSmoke` already reads, with the
#    same 32-unit x/z step and the same `(0,0,0)` = unused convention.
#    `convert_smoke.py` exports them as `fire_cells`, per model and orientation.
#
# 3. **THE THIRD BYTE IS A SIZE, NOT A HEIGHT.** The engine passes `ay + 1` in
#    the create's parameter record and turns it into the flame's target scale
#    (`+0x7e = OBJS[5].scale * (ay + 1) / 16` at 0x4a6c42); the flame's altitude
#    is the ground under its (x, z). Read as a height it would bury or float
#    every flame, which is why the exporter never returns a y for these.
#
# The flames OUTLIVE the building: 135 turns against the building's teardown 48
# turns into the burn, so they go on burning over the rubble for ~87 more. They
# are therefore parented to the building's PARENT, not to the building.

const ModelLoader = preload("res://render/ModelLoader.gd")

const SMOKE_JSON := "res://gamedata/smoke/smoke.json"

# `FUN_004a8c60(f, 0x87)` at the create's tail: 135 turns of life.
const LIFE_TURNS := 135
# `+0x82 = +0x7e / 10` at 0x4a6c60 — the grow rate, so ~10 turns to full size.
const GROW_DIVISOR := 10
# `if (cx <= 0x1c) +0x82 = +0x7e / -28` at 0x4a7231 — the last 28 turns shrink.
const SHRINK_TURNS := 28
# FUN_004a8c60's bands: `cmp edi, 0x26 ; jge` (life only) and `cmp edi, 0x1c ; jge`.
const LIFE_ONLY_FROM := 0x26
# `every 8th turn ((+0x2e & 7) == 0)` at 0x4a71db: the flame re-aims itself at
# the local player's camera. It is not a billboard — it is a model that turns,
# and only every eighth turn, which is visible as a slight snap.
const FACE_EVERY := 8

# The engine's own scale divisor, `(ay + 1) / 16`.
const SIZE_DIVISOR := 16.0

static var _doc = null

# Main's per-turn sound ask for a flame (Callable(flame)); invalid in headless
# runs and in the model tests, where nothing sounds.
static var sound_hook: Callable = Callable()


static func data() -> Dictionary:
	if _doc == null:
		_doc = {}
		if FileAccess.file_exists(SMOKE_JSON):
			var parsed = JSON.parse_string(
				FileAccess.get_file_as_string(SMOKE_JSON))
			if parsed is Dictionary:
				_doc = parsed
	return _doc


# The flame model's name, from the converter rather than hard-coded here: the
# engine index -> obj mapping is a decode and belongs beside the decode.
static func model_name() -> String:
	var fm = data().get("fire_model", {})
	return String(fm.get("obj", "obj012"))


# Every fire point of `model` at `angle`, as [x_cells, z_cells, size].
#
# `orient = angle >> 9` is the engine's own `sar eax, 9`, and it is a TRUNCATING
# signed shift rather than a rounding one — CLAUDE.md records the half hour a
# `+ 0x1ff` bias cost, and a facing read one step early picks a neighbouring
# SHAPES record, which on a non-square building is the footprint rotated 90
# degrees.
static func points_for(model: String, angle: int) -> Array:
	var models = data().get("models", {})
	if not models.has(model):
		return []
	var per_orient: Array = models[model].get("fire_cells", [])
	if per_orient.is_empty():
		return []
	var orient := (angle >> 9) & 3
	if orient >= per_orient.size() or per_orient[orient] == null:
		return []
	var out: Array = []
	for p in per_orient[orient]:
		if p == null:
			continue
		out.append([float(p[0]), float(p[1]), float(p[2])])
	return out


var _turns_left := LIFE_TURNS
# Called with this flame when its counter reaches 4, if it is one of the fires
# that leave an end mark (`+0x90 & 0x10`). Empty for the rest.
var end_mark: Callable = Callable()
var _target := 1.0        # the model's own scale times (size + 1) / 16
# The engine's own integers (docs/engine/decodes/scenery_fields.md §3, oracle
# `flame_course`): +0x68 the drawn scale, +0x7e the full size
# `(size * OBJS[5].+0xc) >> 4`, +0x82 the per-turn step. The drawn mesh is
# _target * c68 / c7e, so the integer truncation the engine does (a /28 shrink
# that leaves `+0x7e mod 28` when the flame dies) is drawn, not smoothed away.
var c68 := 1
var c7e := 1
var c82 := 0
var _turn_t := 0.0
var _turn_s := 1.0 / 12.0
var _turns := 0
var _mesh: MeshInstance3D = null
var _camera: Camera3D = null


# One flame. `world_pos` is where it stands, `size` is the attach byte's
# `ay + 1`, `models` the shared ModelLoader.
func setup(models, world_pos: Vector3, size: float, turn_s: float,
		cam: Camera3D) -> bool:
	if models == null:
		return false
	var name := model_name()
	var base: float = models.world_size(name)
	if base <= 0.0:
		return false
	_mesh = models.instance(name, base)
	if _mesh == null:
		return false
	_target = size / SIZE_DIVISOR
	# FUN_004a6b20: `+0x7e = (scale * typerec[+0xc]) >> 4`, `+0x68 = 1`,
	# `+0x82 = +0x7e / 10`.
	var objs_scale := int(data().get("fire_model", {}).get("scale", 160))
	c7e = maxi(1, (int(round(size)) * objs_scale) >> 4)
	c68 = 1
	c82 = _short16(c7e / GROW_DIVISOR)
	_turn_s = turn_s
	_camera = cam
	position = world_pos
	add_child(_mesh)
	_apply_scale()
	return true


# FUN_004a8c60(f, n) @0x4a8c60, the life setter, on the fire's own fields.
# Returns [+0x7c, +0x68, +0x82]. Four bands (oracle `flame_course`):
#   n <= 0 or n >= 0x26  the life only — the ordinary course runs on
#   n < 0x1c             FULL size at once, step `-(+0x7e / n)`: already
#                        shrinking (a Firestorm meteor's flame, 0x16; Lightning's
#                        scorch, 0x18)
#   n - 0x1c >= 2        step `+0x7e / (n - 0x1c)`: growing again (no shipped caller)
#   n = 0x1c, 0x1d       full size, step 0
# Every division is `idiv` (truncates toward zero), the step a word.
static func life_fields(n: int, c68_in: int, c7e_in: int, c82_in: int) -> Array:
	if n <= 0 or n >= LIFE_ONLY_FROM:
		return [_short16(n), c68_in, c82_in]
	if n < SHRINK_TURNS:
		return [n, c7e_in, _short16(-(c7e_in / n))]
	if n - SHRINK_TURNS >= 2:
		return [n, c68_in, _short16(c7e_in / (n - SHRINK_TURNS))]
	return [n, c7e_in, 0]


# One think of FUN_004a7170 @0x4a7170 on the scale fields (0x4a71f8..0x4a728d,
# 0x4a7398..0x4a73c1). Returns [+0x7c, +0x82, +0x68, dies, end_mark_turn]:
#   if (+0x7c) { cx = --+0x7c; if (cx <= 0x1c) { mark = cx == 4;
#       if (+0x82 >= 0) +0x82 = +0x7e / -28; if (cx == 0) { +0x82 = 0; die } } }
#   if (+0x82) { +0x68 += +0x82; shrinking: below 2 -> 1;
#       growing: at +0x7e -> +0x7e and +0x82 = 0 }
# `end_mark_turn` still needs `+0x90 & 0x10` (the caller's hook).
static func turn_fields(c7c: int, c68_in: int, c7e_in: int, c82_in: int) -> Array:
	var die := false
	var mark := false
	var step := c82_in
	var cur := c68_in
	if c7c != 0:
		c7c = _short16(c7c - 1)
		if c7c <= SHRINK_TURNS:
			mark = c7c == 4
			if step >= 0:
				step = _short16(c7e_in / -SHRINK_TURNS)
			if c7c == 0:
				step = 0
				die = true
	if step != 0:
		cur += step
		if step < 0:
			if cur <= 1:
				cur = 1
		elif cur >= c7e_in:
			step = 0
			cur = c7e_in
	return [c7c, step, cur, die, mark]


static func _short16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_004a8c60(f, n): Main's callers — a Firestorm meteor's flame (0x16),
# Lightning's scorch (0x18) and a burning tree's (0x4c). The building's own
# flames take 0x87 at their create, which is setup()'s default.
func shorten(n: int) -> void:
	_life(n)


func set_life(n: int) -> void:
	_life(n)


# A raw `+0x7c` write (FUN_004a7170 0x4a71cf, a ground flame whose ground went
# to water: life 10): only the counter moves. The shrink step is then set by
# the flame's own think (`+0x82 = +0x7e / -28` once the counter is <= 0x1c).
func set_raw_life(n: int) -> void:
	_turns_left = n


func _life(n: int) -> void:
	var f := life_fields(n, c68, c7e, c82)
	_turns_left = int(f[0])
	c68 = int(f[1])
	c82 = int(f[2])
	_apply_scale()


# THE ASCENSION LOOK'S READ-OUTS (render/vfx/BuildingFireVfx.gd; OURS). How
# big this flame is as a fraction of its full size (engine `+0x68 / +0x7e`),
# and how many turns of life it has left. Read only.
func intensity() -> float:
	return clampf(float(c68) / float(c7e), 0.0, 1.0) if c7e > 0 else 0.0


func turns_left() -> int:
	return _turns_left


# Turns since it was lit.
func age_turns() -> int:
	return _turns


# The Ascension look draws its own fire and hides the obj012 panels. The flame
# itself (its course, sound, light, shade source and end mark) runs unchanged.
func set_model_visible(on: bool) -> void:
	if _mesh != null:
		_mesh.visible = on


func _apply_scale() -> void:
	if _mesh == null:
		return
	# `+0x68` (1..+0x7e, 0x4a7261) as a fraction of the full size.
	_mesh.scale = Vector3.ONE * maxf(_target * float(c68) / float(maxi(1, c7e)), 0.001)


# A flame's turn is a GAME turn: its counter, its end mark (which writes sim
# state, Buildings.add_end_mark) and its death (which Main's `_ground_flame_turn`
# reads, then draws the game RNG for) are sim events. Main sets `turn_driven`
# and calls step_turn() from its own turn, so none of it depends on how many
# drawn frames, or how long, the wall clock gave the flame. A flame nobody
# drives (the harnesses') still ticks from _process on its own clock.
var turn_driven := false


func step_turn() -> void:
	_tick_turn()


func _process(delta: float) -> void:
	if turn_driven:
		return
	_turn_t += delta
	while _turn_t >= _turn_s:
		_turn_t -= _turn_s
		_tick_turn()


func _tick_turn() -> void:
	_turns += 1
	var f := turn_fields(_turns_left, c68, c7e, c82)
	_turns_left = int(f[0])
	c82 = int(f[1])
	c68 = int(f[2])
	# FUN_004a7170 asks for SND_EVENT_FIRE (6) every turn of the flame's life
	# (0x4a7191, flag 0x40, behind the thing's own guard); Main installs the
	# hook and owns the voice. Nothing stops it explicitly: it ends with the
	# flame, because a looping sound whose emitter is gone is stopped (0x48ab27).
	if _turns_left > 0 and sound_hook.is_valid():
		sound_hook.call(self)
	# FUN_004a7170: `if (cx == 4 && +0x90 & 0x10) FUN_004ed8a0(7, 0x4c, ...)` —
	# the END MARK, a smoke column dropped at the flame's point four turns
	# before it dies. Only flames made with param[0xc] == 1 (the building
	# fire's and the burning tree's records) carry the 0x10 flag; Main installs
	# the hook on exactly those. `cx` is the counter AFTER its decrement.
	if bool(f[4]) and end_mark.is_valid():
		end_mark.call(self)
	if bool(f[3]):
		queue_free()
		return
	_apply_scale()
	if _camera != null and is_instance_valid(_camera) and _turns % FACE_EVERY == 0:
		var to_cam := _camera.global_position - global_position
		to_cam.y = 0.0
		if to_cam.length_squared() > 1e-6:
			rotation.y = atan2(to_cam.x, to_cam.z)
