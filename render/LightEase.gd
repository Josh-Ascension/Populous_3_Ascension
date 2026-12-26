extends RefCounted
# OURS (Ascension, Settings.fire_light "smooth"). The original re-rolls the light
# a fire throws on the ground once per game turn, and the ground jumps to it. This
# eases the DRAWN level towards the sim's between turns; the sim's field
# (World.dyn_light) is only read. Levels are stored times 8 in the same R8
# texture (terrain.gdshader dyn_light_smooth), so an ease has steps to land on.

const DynamicLights = preload("res://sim/DynamicLights.gd")
const PopWorld = preload("res://sim/World.gd")
const TAU_S := 0.22                 # seconds to cover most of a change
const SCALE := 8.0

var _drawn := {}                    # cell -> level now drawn; only cells lit or fading
var _bytes := PackedByteArray()


func start(field: PackedByteArray, img: Image) -> void:
	_drawn.clear()
	_bytes.resize(field.size())
	_bytes.fill(0)
	for i in range(field.size()):
		if field[i] != 0:
			_drawn[i] = float(field[i])
			_bytes[i] = int(field[i] * SCALE)
	_write(img)


# A turn has rewritten the field: take up any newly lit cell, looking only where
# the lights are (`lights` = sim/DynamicLights.gd's pool).
func turned(field: PackedByteArray, lights: Array) -> void:
	for l in lights:
		if not l.alive:
			continue
		var cx: int = l.px / DynamicLights.UNITS_PER_CELL - DynamicLights.PATCH_BACK
		var cy: int = l.py / DynamicLights.UNITS_PER_CELL - DynamicLights.PATCH_BACK
		for k in range(DynamicLights.RECORD_CELLS):
			var i := PopWorld.idx(cx + k % DynamicLights.PATCH, cy + k / DynamicLights.PATCH)
			if field[i] != 0 and not _drawn.has(i):
				_drawn[i] = 0.0


# One drawn frame. Returns whether the picture changed.
func step(field: PackedByteArray, delta: float, img: Image) -> bool:
	if _drawn.is_empty() or field.size() != _bytes.size():
		return false
	var k := 1.0 - exp(-delta / TAU_S)
	var gone: Array = []
	for i in _drawn:
		var want := float(field[i])
		var v: float = _drawn[i]
		v += (want - v) * k
		if want == 0.0 and v < 0.06:
			v = 0.0
			gone.append(i)
		_drawn[i] = v
		_bytes[i] = int(v * SCALE + 0.5)
	for i in gone:
		_drawn.erase(i)
	_write(img)
	return true


func _write(img: Image) -> void:
	var n := int(sqrt(float(_bytes.size())))
	if n > 0:
		img.set_data(n, n, false, Image.FORMAT_R8, _bytes)
