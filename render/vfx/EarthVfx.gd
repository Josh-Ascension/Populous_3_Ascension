extends Node3D
#
# THE ASCENSION LOOK OF THE EARTH SPELLS (OURS) — the manager Main owns. Once per
# GAME TURN (Main._scenery_burn_turn, after the spells have moved the ground)
# turn() matches every live Earthquake / Erosion / Flatten / Land Bridge effect
# (sim/Spells.gd `active`) and every Swamp (sim/PersonSpells.gd `active`) to a
# node of render/vfx/<Spell>Vfx.gd under the look its Settings key asks for,
# ends the nodes whose effect has gone, and steps them. on_frame() follows the
# camera frame (Main._refresh_flat_anchor_body). Nothing runs per drawn frame
# while no earth spell is live.
#
# RENDER ONLY: the effects are matched by IDENTITY (is_same) and read, never
# written — a dictionary key would hash their changing contents, and a field
# written into them would ride into saves.
#
# LIVE: a look changed mid-spell frees the old node; the new look's node is
# built from the effect's state as it stands (an Earthquake past its rift turn
# builds already opened). A look change also prewarms the new look's pipelines
# (one of each node, built far down the view axis for a few turns), so the first
# cast does not stall on shader compiles.

const SCRIPTS := {
	"quake": preload("res://render/vfx/QuakeVfx.gd"),
	"erode": preload("res://render/vfx/ErosionVfx.gd"),
	"flatten": preload("res://render/vfx/FlattenVfx.gd"),
	"landbridge": preload("res://render/vfx/BridgeVfx.gd"),
	"swamp": preload("res://render/vfx/SwampVfx.gd"),
}
const KEYS := {
	"quake": "earthquake_vfx", "erode": "erosion_vfx", "flatten": "flatten_vfx",
	"landbridge": "landbridge_vfx", "swamp": "swamp_vfx",
}
const ORIGINAL := "original"
const WARM_TURNS := 6

var settings = null
var world = null
var camera: Camera3D = null
var rays := false                # the traced sun is on (Main._sun_rays)
var _live: Array = []            # {"e", "spell", "v", "node", "warm"}
var _frame_src: ShaderMaterial = null
var _warm_sig := ""
var warm_gate := Callable()      # Main.vfx_warm_take: when a prewarm may run


func variant(spell: String) -> String:
	if settings == null or not KEYS.has(spell):
		return ORIGINAL
	return String(settings.get(KEYS[spell]))


func is_idle() -> bool:
	return _live.is_empty() and _warm_sig == _signature()


func _signature() -> String:
	var s := ""
	for k in KEYS:
		s += variant(k) + ","
	return s


func turn(spells, person_spells) -> void:
	var sig := _signature()
	if sig != _warm_sig and (not warm_gate.is_valid() or bool(warm_gate.call())):
		_warm_sig = sig
		_prewarm()
	var effs: Array = []
	if spells != null:
		for e in spells.active:
			if KEYS.has(String(e.get("spell", ""))) and not bool(e.get("done", false)):
				effs.append(e)
	if person_spells != null:
		for e in person_spells.active:
			if String(e.get("spell", "")) == "swamp" and not bool(e.get("done", false)):
				effs.append(e)
	var seen := {}
	for e in effs:
		var spell := String(e["spell"])
		var v := variant(spell)
		var ri := _find(e)
		if ri >= 0 and String(_live[ri]["v"]) != v:
			_free(ri)
			ri = -1
		if ri < 0 and v != ORIGINAL:
			var n: Node3D = SCRIPTS[spell].new()
			add_child(n)
			n.call("setup", world, e, v)
			if _frame_src != null:
				n.call("on_frame", _frame_src)
			_live.append({"e": e, "spell": spell, "v": v, "node": n, "warm": -1})
			ri = _live.size() - 1
		if ri >= 0:
			seen[(_live[ri]["node"] as Node3D).get_instance_id()] = true
	var keep: Array = []
	for i in range(_live.size()):
		var r: Dictionary = _live[i]
		var n: Node3D = r["node"]
		if not is_instance_valid(n):
			continue
		if int(r["warm"]) >= 0:
			r["warm"] = int(r["warm"]) - 1
			if int(r["warm"]) < 0:
				n.queue_free()
				continue
			keep.append(r)
			continue
		if String(r["v"]) != variant(String(r["spell"])):
			n.queue_free()              # a fading node of a look switched away
			continue
		if not seen.has(n.get_instance_id()):
			n.call("end")
		if bool(n.call("turn_update")):
			keep.append(r)
		else:
			n.queue_free()
	_live = keep


func _find(e: Dictionary) -> int:
	for i in range(_live.size()):
		var r: Dictionary = _live[i]
		if int(r["warm"]) < 0 and is_same(r["e"], e) and not bool(r["node"].get("ended")):
			return i
	return -1


func _free(i: int) -> void:
	var n: Node3D = _live[i]["node"]
	if is_instance_valid(n):
		n.queue_free()
	_live.remove_at(i)


func on_frame(src: ShaderMaterial) -> void:
	_frame_src = src
	for r in _live:
		var n: Node3D = r["node"]
		if is_instance_valid(n):
			n.call("on_frame", src)


# True when Main should NOT draw this dust puff (effect 3) because the look in
# force draws its own: Earthquake's rift puffs carry the pre-drop "z". Land
# Bridge's sparkling dots (no "z") are kept under every look: the Ascension
# bridge looks draw on top of them rather than replacing them.
func take_dust(it: Dictionary) -> bool:
	if not it.has("z"):
		return false
	return variant("quake") != ORIGINAL


func hides_swamp_mist() -> bool:
	return variant("swamp") == "misty"


# One node of every non-original look, built at a sub-pixel point far down the
# view axis and freed after a few turns.
func _prewarm() -> void:
	if camera == null or world == null or not camera.is_inside_tree():
		return
	var cam_t := camera.global_transform
	var at := cam_t.origin - cam_t.basis.z * 90.0
	var fakes := {
		"quake": {"spell": "quake", "cx": 0, "cy": 0, "dir": 0, "life": 59, "turn": 61},
		"erode": {"spell": "erode", "cx": 0, "cy": 0, "life": 40, "turn": 24},
		"flatten": {"spell": "flatten", "cx": 0, "cy": 0, "life": 10, "radius": 900},
		"landbridge": {"spell": "landbridge", "cx": 0, "cy": 0, "sx": 4, "sy": 0,
			"ready": true, "life": 10},
		"swamp": {"spell": "swamp", "cx": 0, "cy": 0},
	}
	for spell in KEYS:
		var v := variant(spell)
		if v == ORIGINAL:
			continue
		var n: Node3D = SCRIPTS[spell].new()
		n.set("prewarm_at", at)
		add_child(n)
		n.call("setup", world, fakes[spell], v)
		_live.append({"e": {}, "spell": spell, "v": v, "node": n, "warm": WARM_TURNS})
