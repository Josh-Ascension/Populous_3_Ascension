extends Node3D
#
# THE 7/0x4c SMOKE COLUMN, DRAWN (class 17, display item 0x12, executor case
# `0x46ae97`; docs/formats/building-destruction-visuals.md 4.1). A SCALED
# sprite: anim 48's 16 frames (sprites 1345..1360) at `sprite_size * s >> 8`,
# anchored BOTTOM-CENTRE on the ground point, tint 7 through the AL0 path.
# That path is popTB's (block 9: darken toward black by step/15, mean 21 % —
# faint by construction, and faithful). D3D draws the same art differently —
# black, alpha 17*step, alpha-tested at > 127 so only steps 8/9 (2.9 % of the
# texels) survive: docs/engine/decodes/render_ui_r1.md 1 (decoded, oracle
# r1_effect_lut; a D3D variant of EffectSprites is a D2 brief there).
#
# WHICH BUILD'S BLEND (Settings.smoke_blend, `d3d_blend` below, read every
# frame so the toggle applies live): "d3d" (the default and the faithful
# preset's — the D3D build is what a GOG install runs, and what the footage of a
# burnt-out village shows: thin dark wisps over a crisp grey stain) draws
# EffectSprites.d3d_tint_texture; "poptb" draws the software blend. Over a
# scorched footprint the popTB column is a soft dark blob the size of the
# sprite, which reads as a feathered near-black stain on the ground
# (docs/engine/decodes/scorch_stain.md §4).
#
# The numbers (life, scale) belong to the sim — `Buildings.smoke_columns`
# entries, ticked by `Buildings._smoke_turn` with `sim/SmokeColumn.gd`'s rule,
# which is held to the engine's own routine. This node only DRAWS one entry:
# the frame steps once per DRAWN frame (a kind-1, step-4 stepper — the same
# clock as `BuildingSmoke`, frame_clock.md), looping 16 frames; the scale and
# the life are read from the entry every frame.
#
# Depth: the engine pulls the item 128 units toward the camera (bucket
# `(d + 0x6f80) >> 4`, a -128 pull against the person's -300). Our sprites
# depth-test, so no bias is applied; a column standing behind a ridge is cut by
# it, which the painter's order would too.

const EffectSprites = preload("res://render/EffectSprites.gd")
const SpriteAnchor = preload("res://render/SpriteAnchor.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const SmokeColumn = preload("res://sim/SmokeColumn.gd")
const AscSmoke = preload("res://render/vfx/AscSmoke.gd")
const SimSmoke = preload("res://render/vfx/SimSmoke.gd")

static var d3d_blend := true        # Settings.smoke_blend == "d3d" (Main sets it)
# THE LOOK (OURS, Settings.ruin_smoke == "ascension"; Main sets it every frame):
# the Blaze's dark billow (render/vfx/AscSmoke.gd make_ruin) in place of the
# decoded sprite, its emission following the same entry's scale and life. Read
# every frame, so a flip applies live.
static var ascension := false

var entry: Dictionary = {}          # the sim's column record (life, scale)
# The ground point, asked for again every frame: the flat world's curvature drop
# depends on the camera focus (GlobeMesh.cell_pos_f), so a node placed once
# floats or sinks as soon as the view moves. Set by Main; empty = fixed `position`.
var anchor: Callable = Callable()
var _fx = null                      # EffectSprites
var _sprite: Sprite3D = null
var _frame := 0
var _per_texel := 0.0
var _billow: GPUParticles3D = null  # the Ascension column, made on first use
var _column: MeshInstance3D = null  # the simulated one (Settings.fire_smoke)
var _age := 0.0
var _life0 := 0                     # the entry's life when this view first saw it
var _linger := 0.0                  # seconds since the entry ran out (Ascension)
const RUIN_LINGER_S := 5.0          # the billow's particle lifetime


# `fx` is the shared EffectSprites bank; `at` the world point on the ground;
# `world_per_texel` one art texel in world units (Main's SPRITE_WORLD_PER_TEXEL).
func setup(fx, col: Dictionary, at: Vector3, world_per_texel: float) -> bool:
	if fx == null or not fx.loaded or not fx.has_sprite(SmokeColumn.SPRITE_BASE):
		return false
	_fx = fx
	entry = col
	_life0 = maxi(int(col.get("life", 0)), 1)
	_per_texel = world_per_texel
	position = at
	_sprite = Sprite3D.new()
	_sprite.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_sprite.shaded = false
	_sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_sprite.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	_sprite.pixel_size = world_per_texel
	_sprite.centered = true
	add_child(_sprite)
	_apply()
	return true


# The sim's scale, as a fraction of 1:1 (0x100).
func scale_fraction() -> float:
	return float(int(entry.get("scale", SmokeColumn.SCALE_START))) / float(SmokeColumn.SCALE_FULL)


# Done when the sim's entry is spent - and, for the Ascension billow, once the
# puffs already in the air have had their lifetime to clear (no pop at the end).
func is_done() -> bool:
	if int(entry.get("life", 0)) > 0:
		return false
	if _column != null and _column.visible:
		return _linger >= RUIN_LINGER_S
	return _billow == null or not _billow.visible or _linger >= RUIN_LINGER_S


# The Ascension column's strength now (0..1), from the entry's scale and life.
func ascension_strength() -> float:
	return AscSmoke.ruin_strength(scale_fraction(), int(entry.get("life", 0)), _life0)


func is_ascension_drawn() -> bool:
	if _column != null and _column.visible:
		return true
	return _billow != null and _billow.visible and _billow.emitting


func _apply_ascension() -> void:
	if _sprite != null:
		_sprite.visible = false
	scale = Vector3.ONE                 # the billow is sized in world units
	var k := ascension_strength()
	if SimSmoke.on:
		if _billow != null:
			_billow.emitting = false
			_billow.visible = false
		if _column == null:
			if k <= 0.0:
				return
			_column = AscSmoke.make_ruin_column(self)
		SimSmoke.drive(_column, float(Time.get_ticks_msec()) / 1000.0 + float(get_instance_id() % 97),
			clampf(k, 0.35, 1.0), _age + 1.6, _linger if int(entry.get("life", 0)) <= 0 else -1.0)
		return
	if _column != null:
		_column.visible = false
	if _billow == null:
		if k <= 0.0:
			return
		_billow = AscSmoke.make_ruin(self)
	_billow.visible = true
	_billow.emitting = k > 0.02
	_billow.amount_ratio = clampf(k, 0.1, 1.0)
	var q := _billow.draw_pass_1 as QuadMesh
	if q != null and q.material is ShaderMaterial:
		(q.material as ShaderMaterial).set_shader_parameter("time_s",
			float(Time.get_ticks_msec()) / 1000.0)


func _apply() -> void:
	if _sprite == null:
		return
	if ascension:
		_apply_ascension()
		return
	if _billow != null:
		_billow.emitting = false
		_billow.visible = false
	if _column != null:
		_column.visible = false
	var s := maxf(scale_fraction(), 0.0)
	var id := SmokeColumn.SPRITE_BASE + (_frame % SmokeColumn.SPRITE_FRAMES)
	var tex: ImageTexture = _fx.texture_for_tint_d3d(id, SmokeColumn.TINT) if d3d_blend \
		else _fx.texture_for_tint(id, SmokeColumn.TINT)
	if tex == null or s <= 0.0:
		_sprite.visible = false
		return
	_sprite.texture = tex
	_sprite.visible = true
	# W = w * s >> 8, H = h * s >> 8, bottom-centre on the point: the node's
	# scale does the multiply; the frame hangs off the point in screen space
	# (render/SpriteAnchor.gd), the offset scaling with the node.
	scale = Vector3.ONE * s
	_sprite.offset = SpriteAnchor.sprite3d_offset(id, tex.get_width(), tex.get_height())
	_sprite.position = Vector3.ZERO


func _process(delta: float) -> void:
	_age += delta
	if int(entry.get("life", 0)) <= 0:
		_linger += delta
	if anchor.is_valid():
		position = anchor.call()
	if DrawClock.steps > 0:
		_frame = (_frame + DrawClock.steps) % SmokeColumn.SPRITE_FRAMES
	_apply()
