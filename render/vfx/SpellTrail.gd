extends RefCounted
#
# STREAKS BEHIND MOVING THINGS IN THE ASCENSION SPELLS (OURS), drawn by Godot's
# own Trail3D node: a ribbon through the places the node has been. The owner
# (MeteorVfx, HurricaneFx) makes a few, moves them itself and frees them with
# itself; this file only builds them, shares their materials and counts them.
#
# Every trail is LENGTH limited, not time limited, so it keeps its shape while
# the effect that moves it is held (a paused game, the meteor's impact hold).
#
# Cost: one draw call and one ribbon mesh rebuilt per moving trail per drawn
# frame; MAX_LIVE is the ceiling for all effects together.
#
# Settings.spell_trails: "on" (Ascension) | "off" (Faithful: no streaks).

const SHADER_PATH := "res://render/spell_trail.gdshader"
const MAX_LIVE := 64

# Main writes this from the setting every drawn frame; effects read it live.
static var enabled := true
static var _all: Array = []      # every trail made and not yet freed
static var _taper: Curve = null


# A thrown ember's shape: full width just behind the head, a point at the tail
# (shared; set it on a trail's width_curve).
static func ember_curve() -> Curve:
	if _taper == null:
		_taper = Curve.new()
		_taper.add_point(Vector2(0.0, 0.6))
		_taper.add_point(Vector2(0.12, 1.0))
		_taper.add_point(Vector2(1.0, 0.1))
	return _taper


# How many trails are out now.
static func live() -> int:
	for i in range(_all.size() - 1, -1, -1):
		if not is_instance_valid(_all[i]) or (_all[i] as Node).is_queued_for_deletion():
			_all.remove_at(i)
	return _all.size()


# A material of its own for one group of trails: the colours, the brightness and
# how fast the tail dies. `priority` puts it after a full-screen grade.
static func material(c_head: Color, c_tail: Color, intensity: float, taper: float,
		priority := 0) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = load(SHADER_PATH)
	m.set_shader_parameter("c_head", c_head)
	m.set_shader_parameter("c_tail", c_tail)
	m.set_shader_parameter("intensity", intensity)
	m.set_shader_parameter("taper", taper)
	m.render_priority = priority
	return m


# A trail `length` wu long and `width` wu wide under `parent`, its head at
# `at` (the parent's space). Null once MAX_LIVE are out: callers skip it.
static func make(parent: Node, mat: ShaderMaterial, width: float, length: float,
		at: Vector3) -> Trail3D:
	if live() >= MAX_LIVE:
		return null
	var t := Trail3D.new()
	t.limit_mode = Trail3D.LIMIT_MODE_MAX_LENGTH
	t.max_length = length
	t.width = width
	t.tiling_mode = 0                  # stretch: UV.x runs 0 (head) .. 1 (tail)
	t.min_section_length = 0.15
	t.material_mode = Trail3D.MATERIAL_MODE_CUSTOM
	t.material = mat
	t.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	t.position = at
	_all.append(t)
	parent.add_child(t)
	t.clear()
	return t


# Move a head without drawing the jump (a fresh life, a rebased world).
static func jump(t: Trail3D, at: Vector3) -> void:
	t.position = at
	t.clear()


static func free_all(list: Array) -> void:
	for t in list:
		if t != null and is_instance_valid(t):
			(t as Node).queue_free()
	list.clear()
