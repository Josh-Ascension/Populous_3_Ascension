extends MultiMeshInstance3D
#
# THE SHAMAN'S CAST LIGHTNING (OURS; Settings.cast_lightning, the Effects page).
# The original paints purple lightning into one animation, S_ANIM_FSHAMEN_CAST /
# S_ANIM_SHAMEN_LEVITATE (banks 65-68 per tribe: every spell, and the rebirth
# rite). It is a small story over its twelve frames, not a constant crackle:
#   1      a spit from the free hand
#   2-3    a ball in the free hand and a long arc looping from it to the ground;
#          a spark on the staff's tip
#   3-4    the staff arcs over to her face, which lights up; the first foot earths
#   5-6    lightning climbs the staff; the other leg earths; the ball is at its biggest
#   7-9    small arcs off the staff's tip, dying out
#   10-11  nothing
# This file plays that story round the 3D model, which hides the sprite.
#
# UnitModels hands over the sprite's own frame clock (`fpos`, 0..12) and the
# anchors of the current pose (hands, staff, head, feet). Each piece is ONE
# MultiMesh instance: its ends, bow, width and seed. render/cast_lightning.gdshader
# bends, forks and flickers it, so a caster costs a few dozen numbers a frame.
# The clock is the frame clock alone, so a paused game holds the arcs still.

const SHADER = preload("res://render/cast_lightning.gdshader")
const VfxLights = preload("res://render/VfxLights.gd")

const STRIDE := 20                 # 12 transform + 4 colour + 4 custom
const SEGMENTS := 24               # the shader's kinks sit on 6, 12 and 24 nodes
const FRAME_S := 0.0833            # one sprite frame = one game turn
const LAST_FRAME := 9.2            # nothing is drawn from here on (the pose is held 10)

# widths in model units (x the person's scale)
const W_CORE := 0.0095
const LIGHT := Color(0.72, 0.34, 0.86)
const LIGHT_RADIUS := 2.2          # cells
const LIGHT_PEAK := 0.8

# anchor slots
const A_HAND_L := 0
const A_HAND_R := 1
const A_TIP := 2
const A_STAFF := 3
const A_TORSO := 4
const A_FOOT_L := 5
const A_FOOT_R := 6
const A_HEAD := 7
const A_COUNT := 8

const KIND_ARC := 0.0
const KIND_GLOW := 1.0
const SPARKS := 7

var shown := false
var arcs_drawn := 0
var _state := {}                   # person id -> [last fpos, casts so far, light id]
var _used := {}
var _buf := PackedFloat32Array()
var _cap := 0
var _n := 0
# the caster in hand: his placement (as UnitModels' instance transform) and clock
var _o := Vector3.ZERO
var _r := Vector3.RIGHT
var _f := Vector3.BACK
var _sc := 1.0
var _t := 0.0


func _init() -> void:
	name = "CastLightning"
	var m := ShaderMaterial.new()
	m.shader = SHADER
	material_override = m
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.use_custom_data = true
	multimesh.mesh = _strip()
	multimesh.custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 200, 800))
	visible = false


# UV.x runs along the strip, UV.y is the side (-1 / +1); the shader places it.
static func _strip() -> ArrayMesh:
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var ix := PackedInt32Array()
	for i in range(SEGMENTS + 1):
		for side in [-1.0, 1.0]:
			v.append(Vector3(float(i) / SEGMENTS, side, 0.0))
			uv.append(Vector2(float(i) / SEGMENTS, side))
		if i < SEGMENTS:
			var a := i * 2
			ix.append_array([a, a + 1, a + 2, a + 1, a + 3, a + 2])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_INDEX] = ix
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


# 0 before a, up to 1 at b, 1 until c, back to 0 at d (sprite frames).
static func window(x: float, a: float, b: float, c: float, d: float) -> float:
	return smoothstep(a, b, x) * (1.0 - smoothstep(c, d, x))


# The whole effect's strength over the sprite's frames. The shape is the
# original's own: its frames hold 0, 15, 84, 88, 97, 94, 95, 75, 41, 11, 0, 0
# purple pixels (bank 65, facing the viewer).
static func envelope(fpos: float) -> float:
	return window(fpos, 0.6, 2.2, 6.4, LAST_FRAME)


func begin() -> void:
	_n = 0
	arcs_drawn = 0
	_used = {}


# One caster. `fpos`: the sprite's frame clock. `anchors`: A_COUNT model-space
# points at this pose. o / hd / sc: his placement exactly as UnitModels'
# instance transform.
func add_caster(pid: int, fpos: float, anchors: PackedVector3Array, o: Vector3, hd: Vector2, sc: float) -> void:
	var st = _state.get(pid)
	if st == null:
		st = [fpos, 0, -1]
	elif fpos < float(st[0]) - 1.0:
		st[1] = int(st[1]) + 1             # the clock went back: another cast
	st[0] = fpos
	_used[pid] = st
	var env := envelope(fpos)
	if env <= 0.004:
		return
	_o = o
	_sc = sc
	_r = Vector3(-hd.y, 0.0, -hd.x) * sc
	_f = Vector3(hd.x, 0.0, -hd.y) * sc
	_t = fpos * FRAME_S
	var seed_ := fposmod(float(posmod(pid, 977)) * 0.6180340 + float(st[1]) * 0.3819660, 1.0)

	# which hand holds the staff, and which way is out from her on each side
	var tip := anchors[A_TIP]
	var torso := anchors[A_TORSO]
	var left_staff := anchors[A_HAND_L].distance_squared_to(anchors[A_STAFF]) \
		< anchors[A_HAND_R].distance_squared_to(anchors[A_STAFF])
	var grip := anchors[A_HAND_L if left_staff else A_HAND_R]
	var free := anchors[A_HAND_R if left_staff else A_HAND_L]
	var free_foot := anchors[A_FOOT_R if left_staff else A_FOOT_L]
	var staff_foot := anchors[A_FOOT_L if left_staff else A_FOOT_R]
	var out := Vector3(1.0 if free.x > torso.x else -1.0, 0.0, 0.0)
	var up := Vector3.UP
	var fwd := Vector3.BACK                # the model faces +Z
	var face := anchors[A_HEAD] + fwd * 0.09

	# 1: the spit from the free hand
	_arc(free, free + out * 0.13 - up * 0.15, out * 0.03, 0.8, 0.16, window(fpos, 0.6, 1.1, 1.6, 2.4),
		seed_, true, fpos - 0.6)
	# 2-3: the long loop from the free hand to the ground
	var earth := Vector3(free.x, 0.01, free.z) + out * 0.02 + fwd * 0.05
	_arc(free, earth, out * 0.20 + fwd * 0.04, 1.15, 0.13, window(fpos, 1.5, 2.1, 3.4, 4.6),
		seed_ + 0.13, false, (fpos - 1.5) * 1.3, 2)
	# 3-4: the tail of it runs in from the ground to her foot, and the foot earths
	_arc(free_foot + up * 0.05, Vector3(free_foot.x, 0.01, free_foot.z) + out * 0.26 + fwd * 0.06,
		up * 0.03, 1.15, 0.17, window(fpos, 2.9, 3.5, 4.6, 5.8), seed_ + 0.29, true, (fpos - 2.9) * 1.3, 1)
	# 3-4: the staff's tip over to her face
	_arc(tip, face + up * 0.03, up * 0.09 + fwd * 0.05, 0.95, 0.15, window(fpos, 2.4, 3.0, 4.6, 5.7),
		seed_ + 0.41, false, (fpos - 2.4) * 1.4, 1)
	# 4-7: it climbs the staff, on past the tip
	_arc(grip, tip + up * 0.24 - out * 0.16, -out * 0.13, 1.35, 0.13, window(fpos, 4.2, 4.9, 6.4, 7.7),
		seed_ + 0.53, true, (fpos - 4.2) * 1.3, 2)
	# 5-7: the other leg earths
	_arc(staff_foot + up * 0.20, Vector3(staff_foot.x, 0.01, staff_foot.z) - out * 0.22 + fwd * 0.05,
		-out * 0.06, 1.15, 0.16, window(fpos, 4.6, 5.2, 6.4, 7.5), seed_ + 0.67, true, (fpos - 4.6) * 1.3, 1)
	# 7-9: small arcs off the tip, dying out
	_arc(tip, tip - out * 0.24 - up * 0.20, -out * 0.11 + up * 0.05, 1.1, 0.18, window(fpos, 6.6, 7.2, 7.9, LAST_FRAME),
		seed_ + 0.79, true, (fpos - 6.6) * 1.3)
	# the ball in the free hand: a glow and a few short threads that wander round it
	var ball := window(fpos, 0.8, 2.2, 6.4, 8.4) * lerpf(0.7, 1.0, smoothstep(2.0, 5.8, fpos))
	_glow(free, 0.12, ball, seed_ + 0.05)
	for k in range(3):
		var a := TAU * (seed_ * 3.0 + float(k) / 3.0) + _t * (5.0 - 3.0 * float(k))
		var dir := out * (0.5 + 0.5 * cos(a)) + up * sin(a) + fwd * 0.6 * sin(a * 0.7 + 1.3 * float(k))
		_arc(free, free + dir * 0.115, up * 0.02, 0.6, 0.24, ball * 0.8, seed_ + 0.07 + 0.11 * float(k), true, 1.0)
	# the staff's tip, and the light on her face
	_glow(tip, 0.075, window(fpos, 1.5, 2.3, 7.0, LAST_FRAME) * 0.75, seed_ + 0.23)
	_glow(face, 0.13, window(fpos, 2.2, 3.4, 6.0, 8.2) * 0.38, seed_ + 0.37)
	# sparks that drop off the hand and the tip
	for k in range(SPARKS):
		var age := (fpos - 1.6 - 0.85 * float(k)) / 2.6
		if age <= 0.0 or age >= 1.0:
			continue
		var h1 := fposmod(seed_ * 7.13 + float(k) * 0.618, 1.0) * 2.0 - 1.0
		var h2 := fposmod(seed_ * 3.71 + float(k) * 0.382, 1.0)
		var from := free if k % 3 != 2 else tip
		var vel := Vector3(h1 * 0.16, 0.05 + 0.10 * h2, 0.12 * (h2 * 2.0 - 1.0))
		_glow(from + vel * age - up * 0.30 * age * age, 0.014, (1.0 - age) * minf(age * 6.0, 1.0), seed_ + 0.1 * float(k))

	# her own purple light on the ground, on herself and on whoever stands near
	var g := VfxLights.grid_of(o)
	st[2] = VfxLights.track(int(st[2]), g.x, g.y, LIGHT, LIGHT_RADIUS, LIGHT_PEAK * env, 0.05, 0.8, 0.35)


func _w(p: Vector3) -> Vector3:
	return _o + _r * p.x + Vector3(0.0, _sc * p.y, 0.0) + _f * p.z


# A bolt from p0 to p1 (model space), bent by `bow` at its middle. `width` x the
# core width; `jag`: kink size as a share of its length; `open`: the far end is
# loose and frays out (else it is pinned to p1). `reach` 0..1: how far along it
# has struck. `forks`: side branches, which the shader hangs on the same path.
func _arc(p0: Vector3, p1: Vector3, bow: Vector3, width: float, jag: float, strength: float,
		seed_: float, open: bool, reach: float, forks := 0) -> void:
	if strength <= 0.01:
		return
	var a := _w(p0)
	var b := _w(p1)
	var c := _r * bow.x + Vector3(0.0, _sc * bow.y, 0.0) + _f * bow.z
	var s := fposmod(seed_, 1.0)
	var rate := 9.0 + 5.0 * fposmod(s * 5.7, 1.0)       # strikes a second: no two arcs in step
	var end := 1.0 if open else 0.0
	reach = clampf(reach, 0.0, 1.0)
	_put(a, b, c, width * W_CORE * _sc, jag, 0.0, strength, s, end, KIND_ARC, rate, 0.0, reach)
	arcs_drawn += 1
	for k in range(forks):
		var at := 0.30 + 0.32 * float(k) + 0.12 * s
		if reach > at:
			_put(a, b, c, width * 0.7 * W_CORE * _sc, jag, at, strength * 0.75, s, end, KIND_ARC, rate,
				0.26 + 0.12 * fposmod(s * 3.3 + 0.4 * float(k), 1.0), smoothstep(at, 1.0, reach))


func _glow(p: Vector3, radius: float, strength: float, seed_: float) -> void:
	if strength <= 0.01:
		return
	var q := _w(p)
	_put(q, q, Vector3.ZERO, radius * _sc, 0.0, 0.0, strength, fposmod(seed_, 1.0), 0.0, KIND_GLOW, 13.0, 0.0, 1.0)


# One instance. The transform is not a transform: its columns are the bow,
# (width, jag, fork position), the far end and the near end.
func _put(a: Vector3, b: Vector3, bow: Vector3, width: float, jag: float, fork_at: float, strength: float,
		seed_: float, open: float, kind: float, rate: float, fork_len: float, reach: float) -> void:
	if _n >= _cap:
		_cap = maxi(48, _cap * 2)
		_buf.resize(_cap * STRIDE)
	var i := _n * STRIDE
	_buf[i] = bow.x
	_buf[i + 1] = width
	_buf[i + 2] = b.x
	_buf[i + 3] = a.x
	_buf[i + 4] = bow.y
	_buf[i + 5] = jag
	_buf[i + 6] = b.y
	_buf[i + 7] = a.y
	_buf[i + 8] = bow.z
	_buf[i + 9] = fork_at
	_buf[i + 10] = b.z
	_buf[i + 11] = a.z
	_buf[i + 12] = strength
	_buf[i + 13] = seed_
	_buf[i + 14] = open
	_buf[i + 15] = kind
	_buf[i + 16] = _t
	_buf[i + 17] = rate
	_buf[i + 18] = fork_len
	_buf[i + 19] = reach
	_n += 1


# Push what was built (or hide the node when nobody cast).
func finish() -> void:
	_state = _used
	if _n == 0:
		if shown:
			multimesh.visible_instance_count = 0
			visible = false
			shown = false
		return
	if multimesh.instance_count != _cap:
		multimesh.instance_count = _cap
	RenderingServer.multimesh_set_buffer(multimesh.get_rid(), _buf)
	multimesh.visible_instance_count = _n
	visible = true
	shown = true


# The floats of the instances in use (a test compares two frames by them).
func written() -> PackedFloat32Array:
	return _buf.slice(0, _n * STRIDE)
