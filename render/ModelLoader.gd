extends RefCounted
#
# Loads the decoded Populous building/scenery models.
#
# tools/convert_models.py exports gamedata/models/models0-0.obj — every object
# in world 0, grouped (`o objNNN`), with UVs already remapped into the baked
# texture atlas gamedata/models/texpage-0.png. See docs/formats/models.md.
#
# Parsed at runtime rather than through Godot's OBJ importer, for the same
# reason as every other converted asset: the import pipeline only runs in the
# editor, so an imported resource is invisible to CLI/headless runs.
#
# NOT every face is textured. The game marks some faces as carrying no tile at
# all (no tile index, all-zero UVs) — 26 of world 0's 141 objects are built
# entirely from them, including the fifteen Angel of Death animation frames,
# obj101-obj116. Those faces are split into their OWN mesh surface with a flat
# material; texturing them samples the atlas corner and paints the whole model
# an arbitrary brown. The converter marks them with `usemtl pop_untextured`
# and emits their `f` lines with no `vt` reference.
#
# A third face kind exists: faces whose tile is an ANIBL ANIMATED BLOCK
# (`usemtl pop_anim_<block>`). Those are the fire panels and the windmill sail
# — the engine flips which 32x32 block their tile index points at every drawn
# frame. They get one surface and one shared material per block, and the
# animation is a UV slide; see advance_texture_blocks() below.
#
# A fourth: FULLBRIGHT faces (`usemtl pop_fullbright`, PolyDrawMode 0x03). The
# engine hands those to a rasteriser that writes the raw palette texel with no
# FADE lookup at all, so they carry no shade and no distance haze — see
# _lit_material and the decode in tools/convert_models.py (MAT_LIT).
#
# A fifth: KEYED faces (`usemtl pop_keyed`, PolyDrawMode 0x04). The same raw
# texel, plus a test that SKIPS the store when the fetched byte is zero — so
# palette index 0 is a transparency key on these faces and nowhere else. The
# converter punches alpha into their tiles' atlas cells; nothing but this
# material discards on it, which is what lets the boat house's reed screen have
# slits while the 28 ordinary faces sharing its tile stay solid.
#
# A sixth: FLAT-FILL faces (`usemtl pop_fill_<index>`, PolyDrawMode 0x01). That
# span never fetches a texel at all; it floods the run with one byte that the
# display-list executor precomputed as FADE[shade][FACS +2] — i.e. the tile
# byte read as a PALETTE INDEX, shaded like ordinary geometry. They carry no
# UVs, and their colour comes out of models.mtl's `Kd`, which is the only thing
# in the pipeline that knows the palette. See tools/convert_models.py MAT_FILL.
#
# Source models are ~700-1700 units across; meshes are normalised to a target
# world height on load, since one grid cell is about 1 world unit here.

const ModelIds = preload("res://render/ModelIds.gd")
const OBJ_PATH := "res://gamedata/models/models0-0.obj"
const TEX_PATH := "res://gamedata/models/texpage-0.png"
const ANIM_PATH := "res://gamedata/models/animation.json"
# The material library the OBJ's `mtllib` names. Load-bearing, not decoration:
# it is where the PolyDrawMode 0x01 fill colours live (`pop_fill_<index>`, Kd),
# because nothing else downstream of the converter carries the palette.
const MTL_PATH := "res://gamedata/models/models.mtl"

const MAT_FLAT := "pop_untextured"   # material name written by convert_models.py
# PolyDrawMode 0x00 faces WITH a tile: never drawn by the engine — its executor
# skips them (popTB.exe 0x46dbbd) or only mouse-picks them (D3D 0x46a608). Kept
# per group under "pick" for hit-testing, never put in a drawn surface. The
# log piles under every building flame were these (feedback: "odd fires like
# little logs were burning").
const MAT_PICK := "pop_pick"
# Faces on an ANIBL animated block: `usemtl pop_anim_<block>`. See
# advance_texture_blocks() below and tools/popdata.py:load_anibl.
const MAT_ANIM_PREFIX := "pop_anim_"
# PolyDrawMode 0x03 faces — the engine's raw-texel span. See _lit_material.
const MAT_LIT := "pop_fullbright"
# PolyDrawMode 0x04 faces — raw texel plus the index-0 colour key.
const MAT_KEYED := "pop_keyed"
# PolyDrawMode 0x07 faces — SHADED and keyed on index 0. See _kshade_material.
const MAT_KEYED_SHADED := "pop_keyed_shaded"
# PolyDrawMode 0x01 faces — `pop_fill_<palette index>`, one per index used.
const MAT_FILL_PREFIX := "pop_fill_"

# The shade value that makes model.gdshader's FADE stand-in the IDENTITY: the
# shader multiplies by 2^((shade - 32) / 16), and FADE's own row 32 is the
# exact identity row (see model.gdshader's header). So "the engine never looks
# the texel up in FADE" is expressed here as "shade is pinned to row 32", which
# is the same statement rather than a second, unrelated code path.
const FADE_IDENTITY_ROW := 32.0

# The baked atlas is TEX_COLS x TEX_ROWS uniform cells (34px each: a 32x32
# block plus a 1px wrapped gutter), so one cell is exactly 1/8 x 1/32 of the
# image whatever the gutter is. tools/popdata.py owns the same two numbers.
const TEX_COLS := 8
const TEX_ROWS := 32
# Neutral, slightly warm. Mirrors `Kd` of pop_untextured in models.mtl and
# FLAT_RGB in tools/model_sheet.py; the untextured faces carry no colour of
# their own, so this is our choice, not the game's data. It is also never seen
# in play: the untextured objects are morph keyframes, and the engine's blend
# FUN_0040cc60 copies only their VERTICES into the base, whose textured faces
# are drawn (docs/formats/models.md, tools/test_morph_lerp.py) - as
# mesh_with_morphs below does.
const FLAT_ALBEDO := Color(0.60, 0.58, 0.55)
# Models are lit by render/model.gdshader, which IS the engine's own chain
# (decoded 2026-08-02): shade = 28 + 15*max(0, N.L) minus a distance haze,
# then a 2^((shade-32)/16) multiply standing in for the FADE palette ramp.
# It replaces both Godot's PBR and the ALBEDO_GAIN = 1.8 fudge that used to
# compensate for it — that constant was fitted to a luma measurement off the
# playthrough (props read 0.43 of the ground beside them against a reference
# 0.83) and is exactly the kind of curve-fit rule 7 now forbids. The real
# numbers explain the observation: the engine floors an unlit face at 0.84x
# and lifts a sunlit one to ~1.47x, so nothing is ever dim.
const MODEL_SHADER := "res://render/model.gdshader"
# Mode-0x20 fire panels: unshaded dst blend (see _load_texture_animation).
const FireBlend = preload("res://render/FireBlend.gd")
const FIRE_SHADER := "res://render/model_fire.gdshader"
# Settings.panel_fire_vfx = "flames": the same panels, drawn as a real fire.
const FIRE_FLAMES_SHADER := "res://render/model_fire_flames.gdshader"
# World units of slack added to every cached mesh's AABB, because that shader
# moves vertices and Godot's culler reads the unmoved bounds — see _pad_aabb.
const CURVE_CULL_MARGIN := 12.0

var _verts := PackedVector3Array()
var _uvs := PackedVector2Array()
# name -> {"tex": Array, "lit": Array, "flat": Array, "anim": {block:int ->
# Array}} of face index-arrays [[vi, uvi], ...]
var _groups := {}
var _group_vbase := {}   # name -> index of its first vertex in _verts
var _scales := {}          # objNNN -> shape draw scale (+0x0C), see world_size
var _bboxes := {}          # objNNN -> OBJS +0x20..+0x2b, see objs_bbox
var _texture: ImageTexture
var _material: ShaderMaterial
var _lit_material: ShaderMaterial
var _keyed_material: ShaderMaterial
var _kshade_material: ShaderMaterial
var _flat_material: ShaderMaterial
# palette index -> ShaderMaterial, and index -> Color read out of models.mtl.
var _fill_materials := {}
var _fill_colours := {}
var _cache := {}           # "name@height" -> ArrayMesh
# objNNN -> per-face FACS +0x3b construction masks, in OBJ face order (the
# converter's `_construct.json` sidecar), and the frame tile it names.
var _construct := {}
var _frame_tile := 250
var loaded := false
# The Ascension model set (render/AscensionModels.gd) whose materials join
# materials(); null until Main makes one.
var ascension = null
# The model shade law, render/model.gdshader `shade_law`: 0 = D3DPopTB.exe's
# (docs/engine/decodes/model_shade_d3d.md), 1 = popTB.exe's FADE ramp. Main
# sets it from Settings.model_shade; set_shade_law pushes it live.
var shade_law := 0

# --- ANIBL animated texture blocks ------------------------------------------
# target block -> ShaderMaterial (one per block, shared by every mesh: the
# engine's swap is global, not per-object).
var _anim_materials := {}
var _anim_records := []    # [{target, frames}] in table order, live records only
var _anim_frame := 0       # ticks since load; frame i = _anim_frame % count
var anim_advance_hz := 40.0


# The Filtering option (render/model.gdshader `tex_point`): every material
# that runs the model shader. Main sets it after load_models and whenever the
# option changes; owner materials made later duplicate _material, so they
# inherit it.
var tex_point := false

func set_tex_point(on: bool) -> void:
	tex_point = on
	for m in materials():
		if m is ShaderMaterial and (m as ShaderMaterial).shader != null \
				and (m as ShaderMaterial).shader.resource_path == MODEL_SHADER:
			(m as ShaderMaterial).set_shader_parameter("tex_point", on)


func load_models() -> bool:
	if not FileAccess.file_exists(OBJ_PATH):
		push_warning("No decoded models — run tools/convert_models.py")
		return false
	var f := FileAccess.open(OBJ_PATH, FileAccess.READ)
	if f == null:
		return false

	_fill_colours = _load_fill_colours()

	_construct = _load_construct_masks()
	var current := ""
	# The object the next `f` belongs to, attachment group or not, and how many
	# of its faces have gone by: the construction masks are listed in the order
	# the converter WROTE the faces, which is the only key they can share.
	var cur_obj := ""
	var face_i := 0
	# Current material; OBJ `usemtl` persists until changed. "" = pop_textured,
	# MAT_FLAT, or an animated block index as an int.
	var mat := ""
	var n_flat := 0
	var n_anim := 0
	var n_lit := 0
	var n_keyed := 0
	var n_fill := 0
	while not f.eof_reached():
		var line := f.get_line()
		if line.begins_with("v "):
			var p := line.split(" ", false)
			_verts.append(Vector3(float(p[1]), float(p[2]), float(p[3])))
		elif line.begins_with("vt "):
			var t := line.split(" ", false)
			_uvs.append(Vector2(float(t[1]), float(t[2])))
		elif line.begins_with("usemtl "):
			mat = line.split(" ", false)[1]
		elif line.begins_with("o ") or line.begins_with("g "):
			current = line.split(" ", false)[1]
			if line.begins_with("o "):
				cur_obj = current
				face_i = 0
			# Attachment faces (mounting points, "_attach") are not part of the
			# visible shell — skip them entirely rather than drawing them.
			if current.ends_with("_attach"):
				current = ""
				continue
			if not _groups.has(current):
				_groups[current] = {"tex": [], "lit": [], "keyed": [], "kshade": [],
					"flat": [], "anim": {}, "fill": {}, "cons": [], "pick": [],
					"allm": [], "ord": []}
				# The OBJ writes a group's own vertex block right after its
				# `o` line, so the next `v` is this group's vertex 0. Morphing
				# needs that base, because a keyframe's vertices live in a
				# different block and are addressed by the SAME local index.
				_group_vbase[current] = _verts.size()
		elif line.begins_with("f "):
			var cmask := 0
			if _construct.has(cur_obj):
				var masks: Array = _construct[cur_obj]
				cmask = int(masks[face_i]) if face_i < masks.size() else 0
			face_i += 1
			if current == "":
				continue
			var face := []
			var has_uv := false
			for tok in line.split(" ", false).slice(1):
				var bits := tok.split("/")
				var vi := int(bits[0])
				var ti := int(bits[1]) if bits.size() > 1 and bits[1] != "" else 0
				if ti > 0:
					has_uv = true
				face.append(Vector2i(vi, ti))
			if face.size() >= 3 and mat == MAT_PICK:
				_groups[current]["pick"].append(face)
				_groups[current]["ord"].append(["pick", -1, face, 0])
				continue
			if face.size() >= 3:
				var kind := "tex"
				var sub := -1
				# Either signal alone is enough to keep a face off the atlas:
				# the material name, or the absence of any UV index.
				if mat.begins_with(MAT_FILL_PREFIX):
					# PolyDrawMode 0x01 arrives with no `vt` — it is flat
					# COLOUR, not untextured — so this has to be tested before
					# the "no UV means flat" rule below, or 25 of the bird's
					# faces would come out neutral grey instead of brown.
					var idx := int(mat.substr(MAT_FILL_PREFIX.length()))
					var fills: Dictionary = _groups[current]["fill"]
					if not fills.has(idx):
						fills[idx] = []
					fills[idx].append(face)
					n_fill += 1
					kind = "fill"
					sub = idx
				elif mat == MAT_FLAT or not has_uv:
					_groups[current]["flat"].append(face)
					n_flat += 1
					kind = "flat"
				elif mat == MAT_KEYED_SHADED:
					_groups[current]["kshade"].append(face)
					kind = "kshade"
				elif mat == MAT_KEYED:
					_groups[current]["keyed"].append(face)
					n_keyed += 1
					kind = "keyed"
				elif mat.begins_with(MAT_ANIM_PREFIX):
					var blk := int(mat.substr(MAT_ANIM_PREFIX.length()))
					var per: Dictionary = _groups[current]["anim"]
					if not per.has(blk):
						per[blk] = []
					per[blk].append(face)
					n_anim += 1
					kind = "anim"
					sub = blk
				elif mat == MAT_LIT:
					_groups[current]["lit"].append(face)
					n_lit += 1
					kind = "lit"
				else:
					_groups[current]["tex"].append(face)
				if cmask != 0:
					_groups[current]["cons"].append([kind, sub, face, cmask])
				# Every face with its mask, 0 included — the debris families
				# (stage_burst_pieces) select on mask-0 faces too.
				_groups[current]["allm"].append([kind, sub, face, cmask])
				_groups[current]["ord"].append([kind, sub, face, cmask])
	f.close()

	# Per-shape draw scales, written beside the mesh by convert_models.py.
	var spath := OBJ_PATH.get_basename() + "_scales.json"
	if FileAccess.file_exists(spath):
		var doc = JSON.parse_string(FileAccess.get_file_as_string(spath))
		if doc != null and doc.has("scales"):
			_scales = doc["scales"]
		if doc != null and doc.has("bbox"):
			_bboxes = doc["bbox"]
	else:
		push_warning("Models: no %s — rerun tools/convert_models.py" % spath)

	var img := Image.load_from_file(TEX_PATH)
	if img != null:
		_texture = ImageTexture.create_from_image(img)
	# Both materials run the engine's shading chain; cull and single-sidedness
	# are baked into the shader's render_mode (models are open shells in
	# places, so nothing may disappear at grazing angles).
	var shader: Shader = load(MODEL_SHADER)
	_material = ShaderMaterial.new()
	_material.shader = shader
	_material.set_shader_parameter("atlas", _texture)
	_material.set_shader_parameter("textured", true)

	# FULLBRIGHT faces (PolyDrawMode 0x03). The engine's span for these writes
	# the texel straight to the framebuffer — it never reads the FADE ramp
	# (popTB.exe 0x97f038; the whole span holds ZERO references to FADE's base
	# 0x957078, against 64 in the ordinary model span). So: no ambient, no
	# sun term and no distance haze, which is exactly shade == the identity
	# row. Same shader as everything else, so the curvature drop still applies
	# and a fullbright face never detaches from the model it belongs to.
	_lit_material = ShaderMaterial.new()
	_lit_material.shader = shader
	_lit_material.set_shader_parameter("atlas", _texture)
	_lit_material.set_shader_parameter("textured", true)
	_lit_material.set_shader_parameter("ambient", FADE_IDENTITY_ROW)
	_lit_material.set_shader_parameter("sun_scale", 0.0)
	_lit_material.set_shader_parameter("fade_enabled", false)

	# KEYED faces (PolyDrawMode 0x04). The same raw-texel span as fullbright —
	# the whole span holds zero references to FADE's base 0x957078 — plus one
	# extra instruction pair: `OR AL,AL / JE` at popTB.exe 0x982294 sends a zero
	# texel to a run that advances the gradients and stores NOTHING. So palette
	# index 0 is a hole here, and only here: the converter punches alpha into
	# these tiles' atlas cells, and every other material ignores the alpha
	# channel, which is what keeps the 28 ordinary faces sharing tile 159 solid.
	_keyed_material = ShaderMaterial.new()
	_keyed_material.shader = shader
	_keyed_material.set_shader_parameter("atlas", _texture)
	_keyed_material.set_shader_parameter("textured", true)
	_keyed_material.set_shader_parameter("ambient", FADE_IDENTITY_ROW)
	_keyed_material.set_shader_parameter("sun_scale", 0.0)
	_keyed_material.set_shader_parameter("fade_enabled", false)
	_keyed_material.set_shader_parameter("alpha_cut", true)

	# SHADED + KEYED faces (PolyDrawMode 0x07), the most common textured mode.
	# The software span is the ordinary FADE[shade][texel] one with the same
	# `OR AL,AL / JE` skip as mode 4 (popTB.exe 0x98306c), and the D3D arm
	# pushes the key bit 0x02 with no fullbright bit (flags 0x82 at 0x46a20a).
	# So: the default lighting chain, plus the cut. The hut fence's gaps and
	# the construction frame's open panels are both this.
	_kshade_material = ShaderMaterial.new()
	_kshade_material.shader = shader
	_kshade_material.set_shader_parameter("atlas", _texture)
	_kshade_material.set_shader_parameter("textured", true)
	_kshade_material.set_shader_parameter("alpha_cut", true)

	# Untextured faces: same lighting, no atlas sample anywhere.
	_flat_material = ShaderMaterial.new()
	_flat_material.shader = shader
	_flat_material.set_shader_parameter("textured", false)
	_flat_material.set_shader_parameter("flat_albedo", FLAT_ALBEDO)

	# FLAT-FILL faces (PolyDrawMode 0x01), one material per palette index. This
	# mode is SHADED — unlike 0x03 and 0x04 the engine does look the colour up
	# in FADE, it just does it once per polygon in the display-list prepare
	# (popTB.exe 0x46db34: FADE[shade][FACS +2]) instead of once per pixel. So
	# these keep the shader's default ambient/sun/haze and differ from an
	# ordinary face only in taking their albedo from a constant.
	for idx in _fill_colours:
		var fm := ShaderMaterial.new()
		fm.shader = shader
		fm.set_shader_parameter("textured", false)
		fm.set_shader_parameter("flat_albedo", _fill_colours[idx])
		_fill_materials[idx] = fm

	_load_texture_animation(shader)
	set_shade_law(shade_law)

	loaded = true
	print("Models: %d groups, %d verts, %d uvs, %d untextured faces, %d animated faces on %d blocks, %d fullbright faces, %d keyed faces, %d flat-fill faces (%d colours declared)" % [
		_groups.size(), _verts.size(), _uvs.size(), n_flat, n_anim,
		_anim_records.size(), n_lit, n_keyed, n_fill, _fill_materials.size()])
	return true


# The construction masks beside the mesh — see construction_mesh. Missing is
# not an error (an older conversion): has_construction() then answers false and
# Main keeps whatever it draws without them.
func _load_construct_masks() -> Dictionary:
	var cpath := OBJ_PATH.get_basename() + "_construct.json"
	if not FileAccess.file_exists(cpath):
		push_warning("Models: no %s — rerun tools/convert_models.py" % cpath)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(cpath))
	if doc == null or not doc.has("masks"):
		return {}
	_frame_tile = int(doc.get("frame_tile", _frame_tile))
	return doc["masks"]


# `pop_fill_<index>` -> Kd, read out of models.mtl. The palette lives nowhere
# else on this side of the converter: an atlas is texels, and a mode-0x01 face
# names a palette INDEX that need not appear in the page at all (world 8's
# index 136 does not). Returns {} when the file is missing, which just leaves
# those faces on the neutral flat material.
func _load_fill_colours() -> Dictionary:
	var out := {}
	if not FileAccess.file_exists(MTL_PATH):
		push_warning("Models: no %s — rerun tools/convert_models.py" % MTL_PATH)
		return out
	var f := FileAccess.open(MTL_PATH, FileAccess.READ)
	if f == null:
		return out
	var idx := -1
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line.begins_with("newmtl "):
			var name := line.split(" ", false)[1]
			idx = int(name.substr(MAT_FILL_PREFIX.length())) \
				if name.begins_with(MAT_FILL_PREFIX) else -1
		elif idx >= 0 and line.begins_with("Kd "):
			var p := line.split(" ", false)
			if p.size() >= 4:
				# `Kd` is written as the palette entry / 255, i.e. an sRGB
				# value — the same space `flat_albedo : source_color` expects,
				# and the same space the atlas texels arrive in.
				out[idx] = Color(float(p[1]), float(p[2]), float(p[3]))
			idx = -1
	f.close()
	return out


# --- ANIBL animated texture blocks ------------------------------------------
#
# data/ANIBL0-0.DAT, decoded in tools/popdata.py:load_anibl. Five records are
# live in the shipped table; the one that matters visually is target block 92,
# used by the Vault of Knowledge (obj190-193), the four temples (obj133-136)
# and the four firewarrior huts (obj137-140) — the braziers and flames.
#
# The engine does NOT move UVs: it rewrites the 256-entry block-pointer table
# at 0x95c6f8 so the target block's entry points at the current frame's block
# (executor 0x4ea0e0). With the page baked into an atlas the identical effect
# is a whole-cell UV slide, which is what `uv_offset` in model.gdshader does.
#
# Rate: one advance per DRAWN FRAME. 0x4ea0e0 is called unconditionally from
# the main loop at 0x4ba7c8, and that loop is capped by the registry value
# "DrawFrameRateLimit" — default 0x28 = 40 (stored at 0x4ba39e, clamped to
# 12..60 at 0x4ba3c9/0x4ba3d6, deadline at 0x4ba699, spin-wait at 0x4ba8ac).
# So 40 Hz on a stock install.
# The fire panels' blend (render/FireBlend.gd): true = the gamma-matched alpha
# table, false = raw alpha (`--gfx fire_blend=linear`). Main sets it through
# set_fire_blend; materials made later read this.
var fire_blend_gamma := true
var _fire_materials: Array = []


func set_fire_blend(gamma: bool) -> void:
	fire_blend_gamma = gamma
	for m in _fire_materials:
		(m as ShaderMaterial).set_shader_parameter("use_lut", gamma)


func fire_materials() -> Array:
	return _fire_materials


# THE ASCENSION FIRE (Settings.panel_fire_vfx): switch every fire-panel material
# between the original's pixel-art blend (model_fire.gdshader) and the flame
# shader, in place - the faces, their morph, UV slide and curvature are the
# material's and the mesh's, so nothing is rebuilt and nothing else moves.
var panel_fire_flames := false
var panel_fire_hidden := false     # the 3D fires (vfx/PanelFires.gd) draw instead
const FIRE_NONE_SHADER := "res://render/vfx/fire_none.gdshader"


func _panel_fire_shader() -> Shader:
	if panel_fire_hidden:
		return load(FIRE_NONE_SHADER)
	return load(FIRE_FLAMES_SHADER if panel_fire_flames else FIRE_SHADER)


func set_panel_fire(flames: bool) -> void:
	panel_fire_flames = flames
	if _fire_materials.is_empty():
		return
	var sh := _panel_fire_shader()
	for m in _fire_materials:
		var sm := m as ShaderMaterial
		if sm.shader == sh:
			continue
		var off = sm.get_shader_parameter("uv_offset")
		var keep := {}
		for k in ["atlas", "alpha_lut", "use_lut", "curve_k", "curve_focus", "curve_right_w",
				"curve_fwd_w", "curve_sinp", "curve_cosp"]:
			keep[k] = sm.get_shader_parameter(k)
		sm.shader = sh
		for k in keep:
			if keep[k] != null:
				sm.set_shader_parameter(k, keep[k])
		sm.set_shader_parameter("uv_offset", off if off != null else Vector2.ZERO)


func _load_texture_animation(shader: Shader) -> void:
	if not FileAccess.file_exists(ANIM_PATH):
		return
	var doc = JSON.parse_string(FileAccess.get_file_as_string(ANIM_PATH))
	if doc == null or not doc.has("texblocks"):
		return
	var tb: Dictionary = doc["texblocks"]
	anim_advance_hz = float(tb.get("advance_hz", 40))
	# Targets the engine draws with the mode-0x20 FIRE rasteriser (popTB.exe
	# span 0x981478): an UNSHADED destination blend — texel t blends the
	# pixel behind the face toward a bank colour at alpha (t&15)/15. The
	# converter bakes that RGBA into these blocks' atlas cells
	# (convert_models.py FIRE_BANKS has the full decode), so their material
	# is plain alpha-blended unshaded texturing: render/model_fire.gdshader.
	var fire := {}
	for t in tb.get("fire_targets", []):
		fire[int(t)] = true
	var fire_shader: Shader = _panel_fire_shader() \
		if not fire.is_empty() else null
	for rec in tb.get("records", []):
		var target := int(rec["target"])
		var frames := []
		for fr in rec["frames"]:
			frames.append(int(fr))
		if frames.is_empty():
			continue
		_anim_records.append({"target": target, "frames": frames})
		var m := ShaderMaterial.new()
		if fire.has(target):
			m.shader = fire_shader
			m.set_shader_parameter("atlas", _texture)
			m.set_shader_parameter("uv_offset", Vector2.ZERO)
			m.set_shader_parameter("alpha_lut", FireBlend.packed())
			m.set_shader_parameter("use_lut", fire_blend_gamma)
			_fire_materials.append(m)
		else:
			m.shader = shader
			m.set_shader_parameter("atlas", _texture)
			m.set_shader_parameter("textured", true)
			m.set_shader_parameter("uv_offset", Vector2.ZERO)
			# Non-fire animated blocks (the windmill sail) are silhouettes
			# on a keyed background — palette index 0 is a hole, not dark
			# brown. The converter writes alpha 0 into those cells only;
			# see model.gdshader.
			m.set_shader_parameter("alpha_cut", true)
		_anim_materials[target] = m


# Advance every animated block by `steps` engine frames and push the new atlas
# offsets into the shared materials. Called from Main once per drawn frame with
# that frame's steps (DrawClock).
func advance_texture_blocks(steps: int = 1) -> void:
	if _anim_records.is_empty():
		return
	_anim_frame += steps
	for rec in _anim_records:
		var frames: Array = rec["frames"]
		var blk: int = frames[_anim_frame % frames.size()]
		_anim_materials[rec["target"]].set_shader_parameter(
			"uv_offset", atlas_cell_offset(rec["target"], blk))


# The uv_offset an animated-block material `m` shows at frame `frame` of its
# own cycle, or null when `m` is not one (the model viewer runs its copies of
# these materials on its own clock, so the game's shared ones are untouched).
func anim_offset_for(m: Material, frame: int):
	for rec in _anim_records:
		if _anim_materials.get(rec["target"]) == m:
			var frames: Array = rec["frames"]
			return atlas_cell_offset(rec["target"], frames[posmod(frame, frames.size())])
	return null


# UV delta that turns block `from`'s atlas cell into block `to`'s. Cells are a
# uniform 1/TEX_COLS x 1/TEX_ROWS of the atlas (the gutter is inside the cell),
# so this needs no pixel sizes. UV here is TOP-left, as ModelLoader hands it to
# the shader.
func atlas_cell_offset(from_block: int, to_block: int) -> Vector2:
	return Vector2(
		float(to_block % TEX_COLS - from_block % TEX_COLS) / float(TEX_COLS),
		float(to_block / TEX_COLS - from_block / TEX_COLS) / float(TEX_ROWS))


func texture_block_frame(target: int) -> int:
	for rec in _anim_records:
		if rec["target"] == target:
			var frames: Array = rec["frames"]
			return frames[_anim_frame % frames.size()]
	return target


func animated_blocks() -> Array:
	var out := []
	for rec in _anim_records:
		out.append(rec["target"])
	return out


func _faces(name: String, kind: String) -> Array:
	return _groups[name][kind] if _groups.has(name) else []


# block -> face array for this object's ANIBL-animated faces.
func _anim_faces(name: String) -> Dictionary:
	return _groups[name]["anim"] if _groups.has(name) else {}


# palette index -> face array for this object's PolyDrawMode 0x01 faces.
func _fill_faces(name: String) -> Dictionary:
	return _groups[name]["fill"] if _groups.has(name) else {}


# Every face of an object, whatever surface it will end up on. Bounds, scale
# and the model's origin must be taken over ALL of them: splitting faces into
# surfaces must never move or resize the model.
func _all_faces(name: String) -> Array:
	if not _groups.has(name):
		return []
	var out: Array = _groups[name]["tex"] + _groups[name]["lit"] \
		+ _groups[name]["keyed"] + _groups[name]["kshade"] + _groups[name]["flat"]
	for blk in _groups[name]["anim"]:
		out += _groups[name]["anim"][blk]
	for idx in _groups[name]["fill"]:
		out += _groups[name]["fill"][idx]
	return out


func has_model(name: String) -> bool:
	return not _all_faces(name).is_empty()


# Build (or fetch) a mesh for one object, scaled so its FOOTPRINT is
# `world_size` across, with its base at y = 0. Footprint rather than height
# because these models are wider than tall (a hut is 1599x1032x1900), and the
# game places them on a 3x3 grid footprint.
func mesh_for(name: String, world_size: float, owner := 0) -> ArrayMesh:
	# `owner` 1..3 re-skins the faces on an OWNER-FLAGGED tile (tribe 0 = blue
	# = the tile as authored). See _split_tribe_faces.
	var tint := owner if owner >= 1 and owner <= 3 else 0
	var key := "%s@%.3f" % [name, world_size] if tint == 0 \
		else "%s@%.3f#o%d" % [name, world_size, tint]
	if _cache.has(key):
		return _cache[key]
	if not has_model(name):
		return null

	var tex_faces: Array = _faces(name, "tex")
	var tinted_faces: Array = []
	if tint > 0:
		var split := _split_tribe_faces(tex_faces)
		tex_faces = split[0]
		tinted_faces = split[1]
	var lit_faces: Array = _faces(name, "lit")
	var keyed_faces: Array = _faces(name, "keyed")
	var kshade_faces: Array = _faces(name, "kshade")
	var flat_faces: Array = _faces(name, "flat")
	# Bounds over EVERY set: splitting the surfaces must not change the scale
	# or the origin a model is built around.
	var origin_scale := _origin_scale(name, world_size)
	var origin: Vector3 = origin_scale[0]
	var scale: float = origin_scale[1]

	var mesh := ArrayMesh.new()
	if not tex_faces.is_empty():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(tex_faces, origin, scale, true))
		mesh.surface_set_material(mesh.get_surface_count() - 1, _material)
	if not tinted_faces.is_empty():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(tinted_faces, origin, scale, true))
		mesh.surface_set_material(mesh.get_surface_count() - 1, _owner_material(tint))
	if not lit_faces.is_empty():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(lit_faces, origin, scale, true))
		mesh.surface_set_material(mesh.get_surface_count() - 1, _lit_material)
	if not keyed_faces.is_empty():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(keyed_faces, origin, scale, true))
		mesh.surface_set_material(mesh.get_surface_count() - 1, _keyed_material)
	if not kshade_faces.is_empty():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(kshade_faces, origin, scale, true))
		mesh.surface_set_material(mesh.get_surface_count() - 1, _kshade_material)
	# One surface per ANIBL block, each with that block's shared material, so
	# the whole surface slides to the animation's current cell in one uniform.
	var anim: Dictionary = _anim_faces(name)
	for blk in anim.keys():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(anim[blk], origin, scale, true))
		mesh.surface_set_material(mesh.get_surface_count() - 1,
			_anim_materials.get(blk, _material))
	# One surface per flat-fill palette index — no UVs, like the untextured set.
	var fills: Dictionary = _fill_faces(name)
	for idx in fills.keys():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(fills[idx], origin, scale, false))
		mesh.surface_set_material(mesh.get_surface_count() - 1,
			_fill_materials.get(idx, _flat_material))
	if not flat_faces.is_empty():
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _surface(flat_faces, origin, scale, false))
		mesh.surface_set_material(mesh.get_surface_count() - 1, _flat_material)
	_pad_aabb(mesh)
	_cache[key] = mesh
	return mesh


# --- Owner-tinted tiles -------------------------------------------------------
#
# OBJS flag 0x01 plus a tile with bit 0 set in the table at 0x5aa218 (162, 170,
# 178, 186, 194, 202, 210, 218, 226, 251) draws tile + owner. The per-tribe
# building families already bake their colour (their tribe-0 member uses 226,
# the others 227-229, which are unflagged), but obj030 — the Reincarnation
# Pillar's talon stone — is flag 1 with six faces on tile 194: a red tribe's
# talons are tile 195, yellow 196, green 197 (docs/formats/models.md "Owner
# tint"). Those tiles sit in the same atlas row, so the re-skin is a whole-cell
# UV slide of `owner` columns.
const TRIBE_TILES := [162, 170, 178, 186, 194, 202, 210, 218, 226, 251]
# Only the models that carry the flag (OBJS +0x00 bit 0) — kept narrow on
# purpose: the tribe families' tribe-0 tile 226 would otherwise be shifted
# on top of the model number they already advanced by.
#
# The engine ORs flag 0x01 onto five FILE models after loading any OBJS set
# except objs0-1 (FUN_00418de0, call at 0x40c869): 30 (the talon stone), 62
# (the Angel of Death's dive pose), 69 (its cruise pose), 143 (boats) and 144
# (airships) — record byte offsets 0x654, 0xd14, 0xe8e, 0x1e2a, 0x1e60 in the
# model table. They are WORLD-RELATIVE file indices, so each is mapped through
# the per-world remap to the world-0 `objNNN` this project renders (docs/engine/
# unmapped/0x401000-0x460000.md D10).
const OWNER_FLAGGED_FILE_MODELS := [30, 62, 69, 143, 144]
var _owner_materials := {}   # owner (1..3) -> ShaderMaterial
static var _owner_tint_set: Dictionary = {}


# The world-0 model names the engine flags for owner tint in `objs_world`
# (header byte +97, 0 -> 2). World 1 (the frontend set) is never flagged, and a
# file model with no world-0 twin (world 8's 30/62/69/144) drops out.
static func owner_flagged_models(objs_world: int) -> Array:
	var out: Array = []
	if objs_world == 1:
		return out
	for id in OWNER_FLAGGED_FILE_MODELS:
		var n: String = ModelIds.name_of(ModelIds.world0_index(id, objs_world))
		if n != "":
			out.append(n)
	return out


func owner_tinted(name: String) -> bool:
	if _owner_tint_set.is_empty():
		# The remap is a function and worlds 2-7 agree on all five, so one set
		# serves every level this project renders. (World 8 would add obj070,
		# a tree with no flagged tile, so it could not change a pixel.)
		for w in range(2, 8):
			for n in owner_flagged_models(w):
				_owner_tint_set[n] = true
	return _owner_tint_set.has(name)


# The atlas tile a face samples (centroid of its UVs, so a face on a cell edge
# cannot fall into its neighbour).
func face_tile(face: Array) -> int:
	var c := Vector2.ZERO
	var n := 0
	for pair in face:
		var ti: int = pair.y
		if ti > 0 and ti <= _uvs.size():
			c += _uvs[ti - 1]
			n += 1
	if n == 0:
		return -1
	c /= float(n)
	var col := clampi(int(floor(c.x * TEX_COLS)), 0, TEX_COLS - 1)
	var row := clampi(int(floor((1.0 - c.y) * TEX_ROWS)), 0, TEX_ROWS - 1)
	return row * TEX_COLS + col


# [plain faces, faces on an owner-flagged tile] — empty second half for a model
# that does not carry the OBJS owner flag.
func _split_tribe_faces(faces: Array) -> Array:
	var plain: Array = []
	var flagged: Array = []
	for face in faces:
		if face_tile(face) in TRIBE_TILES:
			flagged.append(face)
		else:
			plain.append(face)
	return [plain, flagged]


func _owner_material(owner: int) -> ShaderMaterial:
	if not _owner_materials.has(owner):
		var m: ShaderMaterial = _material.duplicate()
		m.set_shader_parameter("uv_offset", Vector2(float(owner) / float(TEX_COLS), 0.0))
		_owner_materials[owner] = m
	return _owner_materials[owner]


# --- A building under construction -----------------------------------------
#
# The original has NO scaffold model. A building being built is its own
# finished model drawn by a second drawer: the build state's enter
# (`0x4030ec`) sets the thing's draw type to 10, whose kind byte (table
# `0x5a6af8`, stride 11) is 4, and kind 4 dispatches (`0x46ecf5`, function
# pointer `0x74a34c`) to FUN_00471c40 instead of the ordinary model drawer
# FUN_004708d0. That drawer is the ordinary one plus two masks built from the
# building's 0..4 stage at `+0x78` (0x471d3c):
#
#     draw   = 1    << stage      ; face skipped unless FACS[+0x3b] & draw
#     frame  = 0x10 << stage      ; ...and drawn in the FRAME style if & frame
#
# A frame-style face keeps its own geometry and shading but is skinned with
# BL320 tile 250 stretched corner to corner over the face (`item+0x44 = 0xfb`,
# `+0x45 = 7`, UV block `0x87cb03` filled by FUN_0040cde0 with the tile's four
# corners). Mode 7 is keyed on palette index 0 and 728 of the tile's 1024
# texels are index 0 — everything but a speckled rim — so a frame face draws as
# its OUTLINE: the shell is a cage of thin timber sticks along the model's own
# edges, which is exactly what the 1080p let's play shows at 858 s. So the
# building climbs out of the ground as framing that is progressively replaced
# by its real surfaces; a face whose mask is 0 appears only once the
# building is finished and the ordinary drawer takes over again (state 2's
# enter restores the type, `0x4049d0`). Nothing scales or sinks with the stage.
func has_construction(name: String) -> bool:
	return _groups.has(name) and not (_groups[name]["cons"] as Array).is_empty()


func construction_mesh(name: String, world_size: float, stage: int) -> ArrayMesh:
	var key := "%s@%.3f#%d" % [name, world_size, stage]
	if _cache.has(key):
		return _cache[key]
	if not has_construction(name):
		return null
	var draw := 1 << clampi(stage, 0, 4)
	var frame := 0x10 << clampi(stage, 0, 4)
	# The FINISHED model's origin and scale, so the shell stands exactly where
	# the building will — over every face, drawn this stage or not.
	var origin_scale := _origin_scale(name, world_size)
	var origin: Vector3 = origin_scale[0]
	var scale: float = origin_scale[1]
	var sets := {}         # [kind, sub] key string -> [faces, material, with_uv]
	var frame_faces: Array = []
	for e in _groups[name]["cons"]:
		var m: int = e[3]
		if m & draw == 0:
			continue
		if m & frame != 0:
			frame_faces.append(e[2])
			continue
		var kind: String = e[0]
		var sub: int = e[1]
		var k := "%s:%d" % [kind, sub]
		if not sets.has(k):
			var mat: Material = _material
			var with_uv := true
			match kind:
				"lit": mat = _lit_material
				"keyed": mat = _keyed_material
				"kshade": mat = _kshade_material
				"flat":
					mat = _flat_material
					with_uv = false
				"anim": mat = _anim_materials.get(sub, _material)
				"fill":
					mat = _fill_materials.get(sub, _flat_material)
					with_uv = false
			sets[k] = [[], mat, with_uv]
		sets[k][0].append(e[2])
	var mesh := ArrayMesh.new()
	for k in sets:
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,
			_surface(sets[k][0], origin, scale, bool(sets[k][2])))
		mesh.surface_set_material(mesh.get_surface_count() - 1, sets[k][1])
	if not frame_faces.is_empty():
		var arrays := _surface(frame_faces, origin, scale, false)
		arrays[Mesh.ARRAY_TEX_UV] = _frame_uvs(frame_faces)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		# Drawn as mode 7 — shaded and KEYED — so tile 250's index-0 interior
		# (728 of 1024 texels) is a hole and only its rim is drawn.
		mesh.surface_set_material(mesh.get_surface_count() - 1, _kshade_material)
	_pad_aabb(mesh)
	_cache[key] = mesh
	return mesh


# {"drawn": faces this stage draws, "frame": how many of them in the frame
# skin, "never": faces no construction stage draws (mask 0)} — the same filter
# construction_mesh applies, counted rather than built.
func construction_face_counts(name: String, stage: int) -> Dictionary:
	var out := {"drawn": 0, "frame": 0, "never": 0}
	if not _groups.has(name):
		return out
	var draw := 1 << clampi(stage, 0, 4)
	var frame := 0x10 << clampi(stage, 0, 4)
	var cons: Array = _groups[name]["cons"]
	out["never"] = _all_faces(name).size() - cons.size()
	for e in cons:
		var m: int = e[3]
		if m & draw != 0:
			out["drawn"] += 1
			if m & frame != 0:
				out["frame"] += 1
	return out


# Vertex k of a frame face takes corner k of the frame tile — (0,0), (32,0),
# (32,32), (0,32) in the engine's texel space — fanned exactly as _surface
# fans the geometry, so the two arrays stay vertex-for-vertex in step.
func _frame_uvs(faces: Array) -> PackedVector2Array:
	var cw := 34.0
	var ch := 34.0
	var gut := 1.0
	var tw := 272.0
	var th := 1088.0
	if _texture != null:
		tw = float(_texture.get_width())
		th = float(_texture.get_height())
		cw = tw / float(TEX_COLS)
		ch = th / float(TEX_ROWS)
		gut = (cw - 32.0) * 0.5
	var col := _frame_tile % TEX_COLS
	var row := _frame_tile / TEX_COLS
	var corners: Array[Vector2] = []
	for c in [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]:
		corners.append(Vector2((col * cw + gut + c.x * 32.0) / tw,
			(row * ch + gut + c.y * 32.0) / th))
	var uvs := PackedVector2Array()
	for face in faces:
		for i in range(1, face.size() - 1):
			for k in [0, i + 1, i]:
				uvs.append(corners[mini(k, 3)])
	return uvs


# ONE MESH PER FACE, for the shatter — docs/formats/building-destruction-visuals
# .md §1: a destroyed building throws every face of its own model off as an
# independent flying polygon (thing type 10 subtype 7), carrying that face's own
# vertices and texture. Not a particle system standing in for one: the engine
# copies `vertex_i - centroid` into the piece and draws the real polygon.
#
# Each entry is {"mesh": ArrayMesh, "centre": Vector3}, the centre being the
# face's centroid in the SAME model space `mesh_for` builds into — so a piece
# placed at `model_node.global_transform * centre` starts exactly where that
# face was, and the model can then be hidden with nothing appearing to move.
#
# Materials come from the same group -> material mapping `mesh_for` uses, and
# by the same route, because a face's group is what decides whether it has UVs
# at all: an untextured face given a zero UV samples atlas (0,0) and turns
# brown, which CLAUDE.md records as a whole session's confusion.
func face_meshes(name: String, world_size: float) -> Array:
	if not has_model(name):
		return []
	var origin_scale := _origin_scale(name, world_size)
	var origin: Vector3 = origin_scale[0]
	var scale: float = origin_scale[1]
	var out: Array = []
	var groups: Array = [
		[_faces(name, "tex"), _material, true],
		[_faces(name, "lit"), _lit_material, true],
		[_faces(name, "keyed"), _keyed_material, true],
		[_faces(name, "kshade"), _kshade_material, true],
		[_faces(name, "flat"), _flat_material, false],
	]
	var anim: Dictionary = _anim_faces(name)
	for blk in anim.keys():
		groups.append([anim[blk], _anim_materials.get(blk, _material), true])
	var fills: Dictionary = _fill_faces(name)
	for idx in fills.keys():
		groups.append([fills[idx], _fill_materials.get(idx, _flat_material),
			false])
	for g in groups:
		var faces: Array = g[0]
		for face in faces:
			# The centroid in model space, then the face rebuilt AROUND it:
			# a piece spins about its own centre, so the mesh has to be
			# centred there rather than on the model's origin.
			var c := Vector3.ZERO
			for pair in face:
				c += _mirror((_verts[pair.x - 1] - origin) * scale)
			c /= float(maxi(1, face.size()))
			var arrays: Array = _surface([face], origin, scale, bool(g[2]))
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			for i in range(verts.size()):
				verts[i] -= c
			arrays[Mesh.ARRAY_VERTEX] = verts
			var m := ArrayMesh.new()
			m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
			m.surface_set_material(0, g[1])
			_pad_aabb(m)
			out.append({"mesh": m, "centre": c})
	return out


# EVERY face in the ENGINE'S face order (the OBJ's `f` order, pick faces
# included — the Discovery flight's per-face tables are indexed by it,
# docs/engine/decodes/discovery_swirl.md 7.3). One entry per face:
# {"mesh": ArrayMesh centred on its centroid (null for an invisible pick face),
#  "centre": Vector3, "v0": the face's FIRST vertex (the engine pushes and
#  shifts by it), "pick": bool}, in the same model-local units `mesh_for` uses.
func ordered_pieces(name: String, world_size: float) -> Array:
	if not _groups.has(name):
		return []
	var origin_scale := _origin_scale(name, world_size)
	var origin: Vector3 = origin_scale[0]
	var scale: float = origin_scale[1]
	var out: Array = []
	for e in _groups[name]["ord"]:
		var kind: String = e[0]
		var face: Array = e[2]
		var c := Vector3.ZERO
		for pair in face:
			c += _mirror((_verts[pair.x - 1] - origin) * scale)
		c /= float(maxi(1, face.size()))
		var v0 := _mirror((_verts[face[0].x - 1] - origin) * scale)
		if kind == "pick":
			out.append({"mesh": null, "centre": c, "v0": v0, "pick": true})
			continue
		var mat: Material = _material
		var textured := true
		match kind:
			"lit":
				mat = _lit_material
			"keyed":
				mat = _keyed_material
			"kshade":
				mat = _kshade_material
			"flat":
				mat = _flat_material
				textured = false
			"anim":
				mat = _anim_materials.get(int(e[1]), _material)
			"fill":
				mat = _fill_materials.get(int(e[1]), _flat_material)
				textured = false
		var arrays: Array = _surface([face], origin, scale, textured)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for i in range(verts.size()):
			verts[i] -= c
		arrays[Mesh.ARRAY_VERTEX] = verts
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		m.surface_set_material(0, mat)
		_pad_aabb(m)
		out.append({"mesh": m, "centre": c, "v0": v0, "pick": false})
	return out


# World units per model unit for `mesh_for(name, world_size)` — the engine's push
# distances are in model units.
func unit_scale(name: String, world_size: float) -> float:
	return float(_origin_scale(name, world_size)[1])


# Where the engine's model ORIGIN (raw (0, 0)) lies in the mesh's own frame,
# negated: the mesh is built about the vertex-bbox centre, so a node standing
# that centre on a point has the raw origin at -seat_shift. Adding this shift
# to the mesh frame (node-local, mirrored like the mesh) turns "bbox centre on
# the point" into "raw origin on the point", which is what FUN_00403d50's seat
# assumes (docs/formats/building-footprints.md). Horizontal only: a building
# stands on its ground plane (y = 0 is the lowest vertex).
func seat_shift(name: String, world_size: float) -> Vector3:
	if not has_model(name):
		return Vector3.ZERO
	var os := _origin_scale(name, world_size)
	var o: Vector3 = os[0]
	var s: float = os[1]
	return Vector3(-o.x * s, 0.0, o.z * s)


# [origin, scale] that mesh_for(name, world_size) was built around: a mesh
# vertex is _mirror((raw - origin) * scale), raw in the shape's own units. For
# a caller that must put the engine's raw model frame back (the help window's
# model picture, ui/EncyclopaediaModels.gd).
func mesh_frame(name: String, world_size: float) -> Array:
	return _origin_scale(name, world_size)


# THE DEBRIS A STAGE CHANGE THROWS — FUN_00407860's face families.
#
# A building that loses wood to the damage accumulator bursts through
# FUN_00407860(b, mode 0, use_stage 1, OLD stage, 0, spin 1, -1, -1, 0)
# (0x4093f4). With a stage override >= 0, mode 0 selects one of five FACE
# FAMILIES by that stage (jump table 0x408060) instead of the plain draw mask,
# and each family has a FRAME arm (the piece flies in the timber skin, the
# piece's `[esp+0x14]` = 1) and a SOLID arm:
#
#     old 0  (0x407aed)  m & 1                          frame = m & 0x10
#     old 1  (0x407b08)  m & 2 && m & 0x20 -> frame ;   m & 1 && m & 0x10 -> solid
#     old 2  (0x407b43)  m & 4 && m & 0x40 -> frame ;   m & 2 && m & 0x20 -> solid
#     old 3  (0x407b7e)  m & 8 && m & 0x80 -> frame ;   m & 4 && m & 0x40 -> solid
#     old 4  (0x407bb9)  (m & 0xf) == 0    -> solid ;   m & 8 && m & 0x80 -> solid
#
# `m` is FACS +59, the construction mask (see construction_mesh). So a
# finished hut's first loss throws the faces only a FINISHED building has —
# the panels — and the last throws the frame's own sticks. Returns the same
# {"mesh", "centre"} pieces face_meshes does.
static func burst_family(m: int, old_stage: int) -> int:
	# -1 = not thrown, 0 = solid, 1 = frame skin.
	match old_stage:
		0:
			if (m & 1) == 0:
				return -1
			return 1 if (m & 0x10) != 0 else 0
		1:
			if (m & 2) != 0 and (m & 0x20) != 0:
				return 1
			return 0 if ((m & 1) != 0 and (m & 0x10) != 0) else -1
		2:
			if (m & 4) != 0 and (m & 0x40) != 0:
				return 1
			return 0 if ((m & 2) != 0 and (m & 0x20) != 0) else -1
		3:
			if (m & 8) != 0 and (m & 0x80) != 0:
				return 1
			return 0 if ((m & 4) != 0 and (m & 0x40) != 0) else -1
		4:
			if (m & 0xf) == 0:
				return 0
			return 0 if ((m & 8) != 0 and (m & 0x80) != 0) else -1
	return -1

# FUN_00407860's whole FACE FILTER (mode 0, use_stage 1) — burst_family is
# the override >= 0 half; `override < 0` is state 3's shatter (0x407c5e),
# which filters by the building's OWN stage: every face at stage 4, below it
# `mask & (1 << stage)`, frame iff `mask & (0x10 << stage)` (0x407ee9..0x407f24).
# The tornado decode (2026-10-14) read the same jump table independently and
# agreed with burst_family entry for entry. -1 = not thrown, 0 = solid,
# 1 = the frame skin.
static func burst_pick(mask: int, override: int, stage: int) -> int:
	if override >= 0:
		return burst_family(mask, override)
	if stage >= 4:
		return 0
	if mask & (1 << stage) == 0:
		return -1
	return 1 if mask & (0x10 << stage) != 0 else 0


# FUN_00407860's MODE 1 family (0x407bf4), the statue's crack (FUN_00479890):
# with a stage override s < 3 a face flies when `m & (1 << (s+1))` and not
# `m & (1 << s)`; with s >= 3 when not `m & (1 << s)`. Every piece is solid
# (`[esp+0x14] = 0`). These are exactly the faces the stage-masked drawer stops
# drawing when the stage drops to s. -1 = not thrown, 0 = solid.
static func burst_mode1(m: int, s: int) -> int:
	if s < 3:
		if (m & (1 << (s + 1))) != 0 and (m & (1 << s)) == 0:
			return 0
		return -1
	return 0 if (m & (1 << s)) == 0 else -1


# The family pieces for an old stage — what the tornado (0x50f909) and the
# damage accumulator (0x4093f4) throw.
func stage_burst_pieces(name: String, world_size: float, old_stage: int) -> Array:
	return burst_pieces(name, world_size, old_stage, 4)


# Every burst: `override` is arg 4 (-1 for the shatter), `stage` the
# building's own +0x78. [{mesh, centre, frame}] in FACS order, the order the
# engine creates the pieces in.
func burst_pieces(name: String, world_size: float, override: int, stage: int,
		mode := 0) -> Array:
	if not _groups.has(name) or (_groups[name]["allm"] as Array).is_empty():
		return []
	var origin_scale := _origin_scale(name, world_size)
	var origin: Vector3 = origin_scale[0]
	var scale: float = origin_scale[1]
	var out: Array = []
	for e in _groups[name]["allm"]:
		var pick := burst_mode1(int(e[3]), override) if mode == 1 and override >= 0 \
			else burst_pick(int(e[3]), override, stage)
		if pick < 0:
			continue
		var face: Array = e[2]
		var c := Vector3.ZERO
		for pair in face:
			c += _mirror((_verts[pair.x - 1] - origin) * scale)
		c /= float(maxi(1, face.size()))
		var mat: Material = _material
		var with_uv := true
		match String(e[0]):
			"lit": mat = _lit_material
			"keyed": mat = _keyed_material
			"kshade": mat = _kshade_material
			"flat":
				mat = _flat_material
				with_uv = false
			"anim": mat = _anim_materials.get(int(e[1]), _material)
			"fill":
				mat = _fill_materials.get(int(e[1]), _flat_material)
				with_uv = false
		var arrays: Array
		if pick == 1:
			arrays = _surface([face], origin, scale, false)
			arrays[Mesh.ARRAY_TEX_UV] = _frame_uvs([face])
			mat = _kshade_material
		else:
			arrays = _surface([face], origin, scale, with_uv)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		for i in range(verts.size()):
			verts[i] -= c
		arrays[Mesh.ARRAY_VERTEX] = verts
		var m := ArrayMesh.new()
		m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		m.surface_set_material(0, mat)
		_pad_aabb(m)
		out.append({"mesh": m, "centre": c, "frame": pick == 1})
	return out


# model.gdshader displaces vertices (the curvature drop), and Godot culls by
# the mesh's own AABB — which knows nothing about it. That is exactly how the
# terrain ring lost chunks near the horizon while their props kept drawing
# (CLAUDE.md); here it would be models popping out at the screen edges. The
# shader only ever applies the DIFFERENCE in drop across one model, so the
# margin is the drop gradient (2*k*dist, ~1.5 wu per cell at the closest rung's
# far rim) times the model's own extent, a few wu: CURVE_CULL_MARGIN is
# comfortably past that and costs nothing but a few extra draw calls.
func _pad_aabb(mesh: ArrayMesh) -> void:
	if mesh.get_surface_count() > 0:
		mesh.custom_aabb = mesh.get_aabb().grow(CURVE_CULL_MARGIN)


# [origin, scale] for a model at a target footprint — over every face set.
func _origin_scale(name: String, world_size: float) -> Array:
	var lo := Vector3(1e20, 1e20, 1e20)
	var hi := Vector3(-1e20, -1e20, -1e20)
	for face in _all_faces(name):
		for pair in face:
			var v: Vector3 = _verts[pair.x - 1]
			lo = lo.min(v)
			hi = hi.max(v)
	var span := hi - lo
	return [Vector3((lo.x + hi.x) * 0.5, lo.y, (lo.z + hi.z) * 0.5),
		world_size / maxf(maxf(span.x, span.z), 0.001)]


# THE MIRROR (decoded 2026-10-20, docs/formats/models.md "Model orientation"):
# the engine's model transform is a REFLECTION in our world frame (model +z
# along the bearing `a`, model +x on the side `(cos a, -sin a)` in grid terms,
# which is the opposite of a proper rotation of our grid->world mapping). Every
# model has therefore been drawn left-for-right all along: a dwelling's chimney
# side, a temple's door detail. We mirror at LOAD (negate x about the model's
# own centre, reverse the winding) rather than negate a basis column at each
# of the many placement sites: a negative-determinant node transform would
# also have to survive BuildingWobble's rest basis, the boat/angel bases and
# every debris piece. Positions given in the engine's raw model units
# (model_vertex, the SHAPES attach points) are NOT mirrored — those feed the
# engine's own grid-space arithmetic, which already includes the reflection.
static func _mirror(v: Vector3) -> Vector3:
	return Vector3(-v.x, v.y, v.z)


# Triangulate one face set into mesh arrays. `with_uv` is false for untextured
# faces, which get NO ARRAY_TEX_UV at all rather than a run of zeros — a zero
# UV is a real atlas coordinate and samples the corner texel.
func _surface(faces: Array, origin: Vector3, scale: float, with_uv: bool) -> Array:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var norms := PackedVector3Array()
	for face in faces:
		# Fan-triangulate (faces are triangles or quads).
		for i in range(1, face.size() - 1):
			# Mirrored in x, so the winding is reversed (second and third
			# corner swapped) to keep the outward-facing sense.
			var trio := [face[0], face[i + 1], face[i]]
			var p := []
			for pair in trio:
				p.append(_mirror((_verts[pair.x - 1] - origin) * scale))
			var n: Vector3 = (p[1] - p[0]).cross(p[2] - p[0])
			n = n.normalized() if n.length_squared() > 1e-12 else Vector3.UP
			# Orient outward from the model's own axis, or the mesh lights
			# from the inside and reads almost black (same class of bug as
			# the globe's winding — see docs/rendering.md).
			var centre: Vector3 = (p[0] + p[1] + p[2]) / 3.0
			var outward := Vector3(centre.x, 0.0, centre.z)
			if outward.length_squared() < 1e-6:
				outward = Vector3.UP
			if n.dot(outward.normalized()) < 0.0 and absf(n.y) < 0.75:
				n = -n
			elif n.y < 0.0 and absf(n.y) >= 0.75 and centre.y > 0.0:
				n = -n
			for k in range(3):
				verts.append(p[k])
				norms.append(n)
				if with_uv:
					var ti: int = trio[k].y
					var uv: Vector2 = _uvs[ti - 1] if ti > 0 and ti <= _uvs.size() else Vector2.ZERO
					# OBJ `vt` has a BOTTOM-left origin; ARRAY_TEX_UV is TOP-left.
					# Copying v straight through mirrors the whole 32-row atlas,
					# so a face lands 31-row away from its tile: the hut's fence
					# (tile 21, brown) sampled tile 237, which is bright teal.
					uvs.append(Vector2(uv.x, 1.0 - uv.y))

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	if with_uv:
		arrays[Mesh.ARRAY_TEX_UV] = uvs
	return arrays


# --- The engine's curvature -------------------------------------------------
#
# model.gdshader drops every vertex by its own distance from the focus, the way
# the engine's per-vertex projector does; these are the camera frame it measures
# in. Main calls this from _refresh_flat_anchor, beside the identical push into
# the terrain material — one frame, two shaders, or props and the ground they
# stand on would curve to different rules.
#
# Every model material shares one shader, but a ShaderMaterial's uniforms are
# per-material, so the textured, untextured and per-ANIBL-block materials all
# have to be told.
func set_curve_frame(k: float, focus: Vector2, right_w: Vector2, fwd_w: Vector2,
		sinp: float, cosp: float) -> void:
	for m in materials():
		m.set_shader_parameter("curve_k", k)
		m.set_shader_parameter("curve_focus", focus)
		m.set_shader_parameter("curve_right_w", right_w)
		m.set_shader_parameter("curve_fwd_w", fwd_w)
		m.set_shader_parameter("curve_sinp", sinp)
		m.set_shader_parameter("curve_cosp", cosp)


# The shade law onto every model.gdshader material of ours (not the Ascension
# set's, which keep their own law, nor the fire panels', which are unshaded).
# Lazily made owner materials duplicate _material and so inherit it.
func set_shade_law(law: int) -> void:
	shade_law = law
	var own: Array = [_material, _lit_material, _keyed_material, _kshade_material,
		_flat_material]
	own.append_array(_fill_materials.values())
	own.append_array(_owner_materials.values())
	for blk in _anim_materials:
		own.append(_anim_materials[blk])
	for m in own:
		if m != null and not (m in _fire_materials):
			(m as ShaderMaterial).set_shader_parameter("shade_law", law)


# Every material this loader hands to a mesh surface.
func materials() -> Array:
	var out: Array = []
	if _material != null:
		out.append(_material)
	if _lit_material != null:
		out.append(_lit_material)
	if _keyed_material != null:
		out.append(_keyed_material)
	if _kshade_material != null:
		out.append(_kshade_material)
	if _flat_material != null:
		out.append(_flat_material)
	for idx in _fill_materials:
		out.append(_fill_materials[idx])
	for blk in _anim_materials:
		out.append(_anim_materials[blk])
	for o in _owner_materials:
		out.append(_owner_materials[o])
	# Ascension replacements (render/AscensionModels.gd) share the curvature
	# frame and the hover/haze uniforms, so they ride on this list too.
	if ascension != null:
		out.append_array(ascension.materials())
	# A loaded save's first frames can reach here with an entry not built yet
	# (tools/verify_save_roundtrip.sh run B: set_curve_frame on a Nil); the
	# callers set uniforms on every entry, so hand them only real materials.
	return out.filter(func(m) -> bool: return m != null)


func material() -> ShaderMaterial:
	return _material


func flat_material() -> ShaderMaterial:
	return _flat_material


# The PolyDrawMode 0x03 material — the engine's raw-texel span. Exposed so a
# test can assert it really is the FADE identity rather than trusting the
# constructor.
func lit_material() -> ShaderMaterial:
	return _lit_material


# The PolyDrawMode 0x04 material — raw texel plus the index-0 colour key.
func keyed_material() -> ShaderMaterial:
	return _keyed_material


# The PolyDrawMode 0x01 material for one palette index, or null.
func fill_material(index: int) -> ShaderMaterial:
	return _fill_materials.get(index, null)


# palette index -> Color, as read back out of models.mtl.
func fill_colours() -> Dictionary:
	return _fill_colours


# The engine's pick-only faces of `name` (PolyDrawMode 0x00 with a tile), as
# triangles of model-space vertices — what FUN_0046a608 hit-tests the pointer
# against. Empty for most models.
func pick_triangles(name: String) -> Array:
	var out: Array = []
	if not _groups.has(name):
		return out
	for face in _groups[name]["pick"]:
		for k in range(1, face.size() - 1):
			out.append([_verts[int(face[0].x) - 1], _verts[int(face[k].x) - 1],
				_verts[int(face[k + 1].x) - 1]])
	return out


# How many faces of `name` the engine draws fullbright (PolyDrawMode 0x03).
func lit_face_count(name: String) -> int:
	return _faces(name, "lit").size()


# The PolyDrawMode 0x07 material — shaded, plus the index-0 key.
func kshade_material() -> ShaderMaterial:
	return _kshade_material


# How many faces of `name` are shaded AND keyed (PolyDrawMode 0x07).
func kshade_face_count(name: String) -> int:
	return _faces(name, "kshade").size()


# How many faces of `name` are colour-keyed (PolyDrawMode 0x04).
func keyed_face_count(name: String) -> int:
	return _faces(name, "keyed").size()


# palette index -> face count for `name`'s PolyDrawMode 0x01 faces.
func fill_face_counts(name: String) -> Dictionary:
	var out := {}
	for idx in _fill_faces(name):
		out[idx] = (_fill_faces(name)[idx] as Array).size()
	return out


# Build a ready-to-place MeshInstance3D, or null if the model is missing.
# A model's footprint in the OBJ's own units — max(span x, span z), the same
# quantity mesh_for normalises against.
#
# Every object in models0-0.obj shares one coordinate system, so these units are
# comparable across models: a brave hut is 1201 across and a stone head 341, and
# that 3.5x is the original's own proportion. Scaling each object to a fixed
# world size throws it away and makes a stone head tower over a hut. Callers
# that place several kinds of object together should pick ONE units-per-world
# factor and multiply by this.
# The size the ENGINE draws this model at, in cells — no guessing, no anchor
# model. The renderer transforms every point as `p * scale >> 8` (popTB.exe
# 0x471730) and works in 256 units per cell, so world size = span * scale /
# 65536. `scale` is the shape record's +0x0C, exported beside the mesh by
# tools/convert_models.py. Returns 0.0 if the model or its scale is missing,
# which callers already treat as "skip".
func world_size(name: String) -> float:
	var sc: float = float(_scales.get(name, 0))
	if sc <= 0.0:
		return 0.0
	return footprint(name) * sc / 65536.0


# One model vertex in the model's own units (OBJ order = PNTS order), for
# FUN_00470780's "world position of vertex v". ZERO for a missing model.
func model_vertex(name: String, index: int) -> Vector3:
	if not _group_vbase.has(name):
		return Vector3.ZERO
	var i: int = int(_group_vbase[name]) + index
	return _verts[i] if i >= 0 and i < _verts.size() else Vector3.ZERO


# How many points the shape has (PNTS order, what the draw's vertex loop walks),
# and its draw scale (shape record +0x0C: the engine draws `p * scale >> 8`).
func vertex_count(name: String) -> int:
	return _vertex_count(name)


func draw_scale(name: String) -> int:
	return int(_scales.get(name, 0))


# OBJS +0x20..+0x2b, raw: [min x, min y, min z, max x, max y, max z] in the
# shape's OWN units (unscaled), or [] for a model with no record. It is wider
# than the mesh's vertex bounds — the engine stores it, it does not recompute
# it — so anything that reads the field must read this, not world_height.
func objs_bbox(name: String) -> Array:
	return _bboxes.get(name, [])


# Height in cells, same scale — for things seated by their top or centred.
func world_height(name: String) -> float:
	var sc: float = float(_scales.get(name, 0))
	if sc <= 0.0 or not has_model(name):
		return 0.0
	var lo := 1e20
	var hi := -1e20
	for face in _all_faces(name):
		for pair in face:
			var v: Vector3 = _verts[pair.x - 1]
			lo = minf(lo, v.y)
			hi = maxf(hi, v.y)
	return (hi - lo) * sc / 65536.0


# How far the model's OWN origin (its y = 0) lies above the lowest vertex, in
# world units at `world_size` — the mesh is shifted so its lowest vertex sits on
# y = 0, which is right for a building and wrong for a thing the engine draws
# about its origin: a boat floats at its waterline (V.z is the water surface), so
# the node must be lowered by exactly this.
func origin_height(name: String, world_size: float) -> float:
	if not has_model(name):
		return 0.0
	var os := _origin_scale(name, world_size)
	return -float((os[0] as Vector3).y) * float(os[1])


func footprint(name: String) -> float:
	if not has_model(name):
		return 0.0
	var lo := Vector3(1e20, 1e20, 1e20)
	var hi := Vector3(-1e20, -1e20, -1e20)
	for face in _all_faces(name):
		for pair in face:
			var v: Vector3 = _verts[pair.x - 1]
			lo = lo.min(v)
			hi = hi.max(v)
	return maxf(hi.x - lo.x, hi.z - lo.z)


func instance(name: String, world_size: float, owner := 0) -> MeshInstance3D:
	var mesh := mesh_for(name, world_size, owner if owner_tinted(name) else 0)
	if mesh == null:
		return null
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	# No material_override: it would paint EVERY surface with one material,
	# which is the bug this split exists to fix. The materials live on the
	# mesh surfaces (atlas for textured faces, flat for untextured).
	return mi


# --- Morphing -----------------------------------------------------------------
#
# morph0 stores an animation as a BASE object plus keyframe objects that share
# its vertex count and index order (docs/formats/models.md). Only the base is
# textured; the keyframes are pure geometry, which is why they decode as
# untextured and looked like a bug before the morph table was read.
#
# The base and its keyframes do NOT share face counts — obj100 has 111 faces and
# obj101-106 have 157 — so the triangulated meshes differ and cannot be blended
# directly. The morph is at the VERTEX level: the base's faces are kept, and each
# keyframe supplies new positions for the same local vertex indices.


# Build the base mesh with one blend shape per keyframe. Godot then does the
# interpolation on the GPU; setting a blend shape value is all the animation
# costs at runtime.
func mesh_with_morphs(base: String, frames: Array, world_size: float, owner := 0) -> ArrayMesh:
	if not has_model(base):
		return null
	# The FRAME LIST is part of the key. Without it, a second animation built on
	# the same base at the same size silently got the FIRST one's blend shapes —
	# the Vault (obj193 + 192/191/190) and any other chain sharing a base would
	# collide, and the caller has no way to tell. Found 2026-08-03 when a
	# one-keyframe test mesh came back with six shapes.
	var tint := owner if owner >= 1 and owner <= 3 and owner_tinted(base) else 0
	var key := "morph:%s@%.3f:%s" % [base, world_size, ",".join(frames)]
	if tint > 0:
		key += "#o%d" % tint
	if _cache.has(key):
		return _cache[key]

	var origin_scale := _origin_scale(base, world_size)
	var origin: Vector3 = origin_scale[0]
	var scale: float = origin_scale[1]

	var mesh := ArrayMesh.new()
	# RELATIVE means each blend shape is a DELTA from the base. Godot then adds
	# value * delta, so a value of 1.0 lands exactly on the keyframe pose.
	mesh.blend_shape_mode = Mesh.BLEND_SHAPE_MODE_RELATIVE
	var usable: Array = []
	for f in frames:
		if has_model(String(f)) and _vertex_count(String(f)) == _vertex_count(base):
			usable.append(String(f))
			mesh.add_blend_shape(String(f))
	if usable.is_empty():
		return mesh_for(base, world_size, tint)

	# Face sets in surface order: plain textured, one per ANIBL block, then
	# untextured. Every surface carries the same blend shapes, so the whole
	# model morphs together — and the animated blocks keep flickering through
	# the morph, because their UV slide is independent of the geometry.
	var tex_faces: Array = _faces(base, "tex")
	var tinted_faces: Array = []
	if tint > 0:
		var split := _split_tribe_faces(tex_faces)
		tex_faces = split[0]
		tinted_faces = split[1]
	var sets: Array = [["tex", tex_faces, _material, true],
		["tinted", tinted_faces, _owner_material(tint) if tint > 0 else _material, true],
		["lit", _faces(base, "lit"), _lit_material, true],
		["keyed", _faces(base, "keyed"), _keyed_material, true],
		["kshade", _faces(base, "kshade"), _kshade_material, true]]
	var anim: Dictionary = _anim_faces(base)
	for blk in anim.keys():
		sets.append(["anim%d" % blk, anim[blk],
			_anim_materials.get(blk, _material), true])
	var fills: Dictionary = _fill_faces(base)
	for idx in fills.keys():
		sets.append(["fill%d" % idx, fills[idx],
			_fill_materials.get(idx, _flat_material), false])
	sets.append(["flat", _faces(base, "flat"), _flat_material, false])

	for entry in sets:
		var faces: Array = entry[1]
		if faces.is_empty():
			continue
		var arrays := _surface(faces, origin, scale, entry[3])
		var shapes: Array = []
		for f in usable:
			shapes.append(_morph_arrays(faces, base, f, origin, scale))
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, shapes)
		mesh.surface_set_material(mesh.get_surface_count() - 1, entry[2])
	_pad_aabb(mesh)
	_cache[key] = mesh
	return mesh


func _vertex_count(name: String) -> int:
	# Vertex blocks run to the next group's base, or to the end of the file.
	if not _group_vbase.has(name):
		return 0
	var start: int = _group_vbase[name]
	var best: int = _verts.size()
	for other in _group_vbase:
		var b: int = _group_vbase[other]
		if b > start and b < best:
			best = b
	return best - start


# One blend shape: the base's faces, but each vertex taking the KEYFRAME's
# position for the same local index. Godot wants a full array set per shape,
# with ARRAY_VERTEX as a delta in RELATIVE mode.
func _morph_arrays(faces: Array, base: String, frame: String,
		origin: Vector3, scale: float) -> Array:
	var base_v: int = _group_vbase[base]
	var frame_v: int = _group_vbase[frame]
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	for face in faces:
		for i in range(1, face.size() - 1):
			for pair in [face[0], face[i + 1], face[i]]:
				var local: int = (pair.x - 1) - base_v
				var src: int = frame_v + local
				var moved: Vector3 = _verts[src] if src < _verts.size() else _verts[pair.x - 1]
				var rest: Vector3 = _verts[pair.x - 1]
				# RELATIVE mode: the delta, in the same scaled space as the base.
				verts.append(_mirror((moved - rest) * scale))
				norms.append(Vector3.ZERO)
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = verts
	out[Mesh.ARRAY_NORMAL] = norms
	return out
