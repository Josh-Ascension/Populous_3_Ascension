extends Node3D
# A SHATTERED building's flying polygons — thing type 10 subtype 7.
#
# DECODED in docs/formats/building-destruction-visuals.md §1, from the burst
# `FUN_00407860 @0x407860`, the piece's create `FUN_00502460 @0x502460`, its
# state-7 think `FUN_00502660 @0x502660`, the shared ballistic step
# `FUN_004e7a80 @0x4e7a80` and — for a TORNADO's burst — the follow
# `FUN_004a8220 @0x4a8220` that carries the piece up the funnel and flings it.
#
# **NONE OF THIS IS A PARTICLE SYSTEM.** The engine takes the building's own
# model, transforms every vertex, and throws ONE THING PER VISIBLE FACE,
# copying `vertex_i - centroid` into the piece so it draws that face's real
# polygon with that face's real texture. A pristine dwelling is 75 pieces.
#
# Since 2026-10-14 the flight is the engine's integer arithmetic, run by
# sim/DebrisFlight.gd in engine units and held to D3DPopTB.exe by the
# `debris_turns` oracle fixture. This node is only the drawing: Main steps it
# once per GAME TURN on the sim clock (`Main._debris_turn`), and it places
# itself where the record says through Main's own engine->world mapping, so
# the curvature drop and the seam rebase apply exactly as they do to the
# funnel it follows.
#
# The spin: yaw/pitch/roll (`+0x26/+0x6c/+0x6e`, 2048 to the turn) on top of
# the building's own rotation, which the burst bakes into the vertices
# (0x40795c). How the debris drawer composes the three angles is DECODED
# (FUN_00470160 0x4701c1: Ry(+0x26) . Rz(+0x6e) . Rx(+0x6c) — pitch first, yaw
# last; docs/engine/decodes/render_ui_r1.md 5.4, oracle r1_face_tumble) and is
# what _orient builds (render/EngineMatrix.gd, conjugated by the x mirror).

const DebrisFlight = preload("res://sim/DebrisFlight.gd")
const EM = preload("res://render/EngineMatrix.gd")
const DebrisFade = preload("res://render/DebrisFade.gd")

const TURN_UNITS := 2048.0

var rec: Dictionary = {}          # the DebrisFlight record
var _base := Basis.IDENTITY       # the building's rotation at the burst
# Where this piece's polygon came from, so a LOADED game can draw it again:
# [model, override, stage, mode, skip, count, index in the (sliced) burst].
# Saved with the node (sim/SaveGame.gd NODE_STATE); render provenance only.
# A building drawn as its Meshy model appends what its chunk is:
# [..., "<set>_t<k>", stage, chunk index] (render/AscensionDebris.gd).
var src: Array = []

# THE ASCENSION CHUNK (OURS; Settings.debris_style, render/AscensionDebris.gd):
# a piece of a Meshy building also carries a chunk of that building, drawn in
# place of the face polygon while `chunks_on` (Main sets it every frame from
# the look). Both are children; only visibility changes, so the look flips live
# mid-flight. A piece of a building drawn as the original never gets one, and
# then this node is exactly what it always was.
# The two are found by position and name rather than held in variables: the
# node's variables are its saved state (sim/SaveGame.gd NODE_STATE), and a
# mesh child is rebuilt from `src`, never saved.
static var chunks_on := false
const CHUNK_NODE := &"chunk"


# One piece. `mesh` is that face's own polygon (ModelLoader.burst_pieces),
# `base` the building's basis, `d` the piece's engine record; `chunk` the
# Ascension chunk it may draw instead (null: none).
static func make(mesh: ArrayMesh, base: Basis, d: Dictionary, chunk: ArrayMesh = null):
	var n = new()
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	n.add_child(mi)
	if chunk != null:
		n.set_chunk(chunk)
	n.rec = d
	n._base = base.orthonormalized()
	n._orient()
	return n


func set_chunk(chunk: ArrayMesh) -> void:
	var c := chunk_node()
	if c == null:
		c = MeshInstance3D.new()
		c.name = CHUNK_NODE
		c.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(c)
	c.mesh = chunk
	apply_style()


# The face polygon (always the first child) and the chunk (null: none).
func poly_node() -> MeshInstance3D:
	return get_child(0) as MeshInstance3D if get_child_count() > 0 else null


func chunk_node() -> MeshInstance3D:
	return get_node_or_null(NodePath(CHUNK_NODE)) as MeshInstance3D


func has_chunk() -> bool:
	return chunk_node() != null


# Is the chunk what this piece draws right now?
func chunk_drawn() -> bool:
	return chunks_on and has_chunk() and not has_meta(&"unseen")


# Show the chunk or the polygon, by `chunks_on`.
func apply_style() -> void:
	var c := chunk_node()
	if c == null:
		return
	if has_meta(&"unseen"):          # a fall is drawn in its place (Main._collapse_begin)
		c.visible = false
		poly_node().visible = false
		return
	c.visible = chunks_on
	var p := poly_node()
	if p != null:
		p.visible = not chunks_on


# The piece has come to rest (DebrisFlight's "gone"): hand its chunk to a
# render-only fade node (render/DebrisFade.gd) under `parent` - the piece's
# own parent, Main, so its local transform carries over - where the chunk
# settles and fades while this node, the sim's piece, is freed exactly when it
# always was. Returns the fade node, or null when no chunk is drawn.
func hand_off_chunk(parent: Node, splash: bool) -> Node3D:
	if not chunk_drawn():
		return null
	var f := DebrisFade.new()
	f.setup(chunk_node().mesh, transform, splash)
	parent.add_child(f)
	return f


func _orient() -> void:
	basis = EM.to_mesh(EM.debris(int(rec["yaw"]), int(rec["pitch"]), int(rec["roll"]))) * _base


# One game turn: the engine's think, then the drawing follows. `carrier` is
# the followed tornado ({} once it is gone), `place(x, y, z)` Main's
# engine-point -> world mapping. Returns the think's landing event ({} while
# the piece is still flying).
func turn(w, carrier: Dictionary, stream: Dictionary, blocks: Callable,
		place: Callable) -> Dictionary:
	var ev := DebrisFlight.think(w, rec, carrier, stream, blocks)
	_orient()
	position = place.call(int(rec["x"]), int(rec["y"]), int(rec["z"]))
	return ev
