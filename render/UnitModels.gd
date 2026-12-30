extends Node3D
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# ASCENSION 3D PEOPLE (OURS) - Settings.unit_model "meshy" (docs/ascension/units.md).
#
# Draws people as animated 3D models instead of billboard sprites, as ONE
# MultiMesh per unit type: a VERTEX ANIMATION TEXTURE (tools/blender/
# bake_unit_vat.py) holds every baked clip, and each instance carries its two
# clip rows, the blend between them and its tribe (render/unit_vat.gdshader).
# No Skeleton3D or AnimationPlayer per person: a crowd of hundreds is one draw.
#
# RENDER ONLY. Nothing here decides anything: every input is what the sprite
# path already computed for this frame -
#   * WHERE: the person's sprite node position (UnitSprite, placed by Main's
#     _tick_units / _replace_walkers: the dropped anchor, lift and sink);
#   * WHICH CLIP: the sprite's live BANK, through ascension_data/units/
#     <unit>_clips.json (+ a few overrides on sim flags: the builder's
#     hammering, drowning);
#   * HOW FAR: the sprite's FRAME counter (UnitSprite._frame = the engine's
#     +0x39, stepped once per turn by the stepper pass) - so the model takes a
#     pose on exactly the turn the sprite does - plus the share of the current
#     turn, so a 12 Hz frame counter does not read as a 12 Hz stutter on a
#     smooth mesh. A frozen sprite (worship's pause, a held sit) holds still;
#   * FACING: the sim's own heading, as a real 3D direction - the drawn angle
#     (+0x26 `drawn`, else +0x5d `facing`; 2048ths, Combat.offset) for a
#     free-positioned person, the glide's grid step (gx,gy -> tx,ty) for a cell
#     walker, and the last of those for one standing still. Not the sprite's
#     screen-space bank: a model faces where he walks at every camera bearing.
# A person whose bank has no clip (or who is not a listed subtype) keeps his
# sprite for that frame; one with a clip has his sprite's art hidden but its
# ground SHADOW kept (UnitSprite.art_hidden), which grounds the model the way
# the original grounds the sprite - unless the models cast real sun shadows
# (Main._unit_model_cast), which replace it (UnitSprite.sun_shadowed).

const UnitSpriteScene = preload("res://render/UnitSprite.gd")
const Combat = preload("res://sim/Combat.gd")
const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const FireKit = preload("res://render/vfx/FireKit.gd")
const SHADER = preload("res://render/unit_vat.gdshader")
const Person = preload("res://sim/Person.gd")
const DIR := "res://ascension_data/units/"
# Engine angle units (2048ths) per radian, for the drawn heading.
const STRIDE := 16                 # floats per instance: 12 transform + 4 custom
# The model's scale over the sprite's world height. Matching BODY heights in
# world units left the 3D brave reading small: the camera looks down ~20 deg,
# so the upright model foreshortens where the billboard (always facing the
# camera) does not. Measured with --unit-model-side --unit-model-measure
# (UNIT_SIZE_UPRIGHT: medians over ~250 brave-frames of the WALK and STAND
# banks, --walk walkers on level 2001; the model's screen height from its pose
# VERTICES, the sprite's from its opaque element rects). At scale 1.40 the
# upright model stood 1.21x the sprite at view 1 (1.24 view 0, 0.88 view 2) at
# 800x600, 1280x720 and 1920x1080 alike — sprite and model are both
# world-scaled, so the window size does not move the ratio. 1.40 had been fitted
# on a scene of WORSHIPPERS through the pose's AABB corners: the pray/kneel
# pose is not the sprite's proportions, and a box projects its depth into
# screen height, and the two together read the model ~20% short. 1.16 matches
# the upright brave at the DEFAULT view.
const SCREEN_MATCH := 1.16
# The Blizzard's icy tint (OURS): a chilled person's tint fades out over the
# last CHILL_FADE_TURNS turns of his chill; CHILL_W is its share of INSTANCE_CUSTOM.w.
const CHILL_FADE_TURNS := 12.0
const CHILL_W := 0.45

var unit := ""
var info := {}                     # <unit>.json
var table := {}                    # <unit>_clips.json
var clips := {}                    # clip name -> {row, frames, loop}
var subtypes := {}                 # subtype -> true
var kinds := {}                    # unit "kind" -> true (table "kinds", default brave)
# Table "owners": the tribes (owner 0 blue, 1 red, 2 yellow, 3 green) this renderer
# draws; empty = every owner. The four tribal shamans are four units, each
# owning one tribe's shaman.
var owners := {}                   # owner -> true
# Per unit, from the clip table: the model's scale over the sprite's height
# ("screen_match", default SCREEN_MATCH), the unit key read FIRST for the
# facing ("heading": the shaman's pface, Main's +0x26 for her), and the banks
# the --unit-model-measure upright median is taken over ("upright_banks").
var screen_match := SCREEN_MATCH
var heading_key := ""
var upright_banks := {5: true, 6: true}
var loaded := false
var vat_cols := 0                  # VAT columns the mesh uses (max column + 1)
var vat_width := 0                 # the VAT's width as loaded
var mm: MultiMesh
var mmi: MultiMeshInstance3D
var mat: ShaderMaterial
var _buf := PackedFloat32Array()
var _cap := 0

# GHOST ARMY (OURS, docs/ascension/units.md "Ghost Army"). In the original the
# caster's OWN ghosts carry +0x35 & 0x4000 (0x50d84f) and draw at the 85/255
# translucent blend (Main.PERSON_FLAG4_ALPHA); to every other tribe a ghost is
# drawn exactly as the real thing - that deception is the spell. An opaque model
# would lose the tell, so the local player's ghosts go to a SECOND MultiMesh of
# the same mesh and VAT whose material is the same shader with UNIT_GHOST
# defined (translucent; one extra draw only while such a ghost is on screen).
# Its look follows Settings.ghost_army_vfx (Main sets ghost_look each frame):
# "original" is the flat 85/255 blend, the others a cold rim / shimmer / flicker.
const GHOST_DEFINE := "UNIT_GHOST"
const GHOST_STYLE := {"original": 0, "glow": 1, "wisps": 2, "spectral": 3}
const LOCAL_TRIBE := 0             # Main's local player (as its PERSON_FLAG4_ALPHA branch)
const GHOST_ALPHA := 85.0 / 255.0  # Main.PERSON_FLAG4_ALPHA (UnitAnimation.LEVEL_BLEND_ALPHA)
var ghost_look := "original"
var ghost_mm: MultiMesh
var ghost_mmi: MultiMeshInstance3D
var ghost_mat: ShaderMaterial
var ghosts_drawn := 0
var _gbuf := PackedFloat32Array()
var _gcap := 0
var _ghost_src: Shader = null      # the mat.shader ghost_mat's variant was made from
static var _ghost_variants := {}   # source Shader instance id -> its UNIT_GHOST variant
var drawn := 0                     # instances drawn last update
var sprite_fallbacks := 0          # listed-subtype people left on their sprite
# Per sprite node (instance id), an Array indexed by the S_* constants: the
# bank and frame last seen, completed plays, the heading, the drawn angle it
# was taken from, the last VAT rows and the frame stamp it was last seen on.
var _st := {}
const S_BANK := 0
const S_FRAME := 1
const S_LOOPS := 2
const S_HEAD := 3
const S_ANGLE := 4
const S_ROWS := 5
const S_SEEN := 6
const S_NFR := 7
const S_HAS := 8                   # true once a sim heading has set S_HEAD
const S_VAR := 9                   # the idle variant playing (-1 = the base clip), cosmetic
const S_VSTART := 10               # the S_LOOPS count at which that variant began
const S_BEAT := 11                 # the longest look-round timer seen this beat (its length)
const S_T0 := 12                   # model clock when the sprite's current frame began (see step_age)
const S_AGE := 13                  # the in-between share drawn last update, 0..1
const S_SP := 14                   # STRIDE SYNC: the phase drawn last frame while the stride runs, 0..1; -1 = not running
const S_PREV := 15                 # ... the drawn (x, z) last frame (NAN x = none yet)
const S_OFF := 16                  # ... drawn phase minus the sprite-timed phase (0..1): kept when he stops, so the pose never jumps
const S_SPF := 17                  # ... the _stamp of the last frame this ran (a gap resets it)
const S_SPROW := 18                # ... the clip (first VAT row) it ran on (a change resets it)
const S_APH := 19                  # audit only: the phase drawn last frame
const S_CALM_T0 := 20              # calm pray: model clock when the bow between gestures began; NAN = not bowing
const S_DUR := 21                  # how many turns the sprite's current frame lasts (see step_age)
var _stamp := 0
# STRIDE SYNC (OURS, look key `stride_sync`, Main sets `stride_on` each frame). A
# locomotion clip normally takes its phase from the SPRITE's frame clock, so its
# stride rate is the sprite's, not the person's speed, and the planted foot
# slides whenever the clip's travel per cycle and the ground he covers differ.
# With the key on, the phase of a LOCOMOTION_CLIPS clip advances by the ground
# he covers: distance moved this frame / (the clip's stance-foot sweep per cycle
# in body heights * his drawn body height). The sweep is MEASURED from the VAT,
# once, the first time a clip is needed (measure_stride) - `travel` in the unit
# json is only the root motion the bake removed, ~0 for the in-place run clips.
const LOCOMOTION_CLIPS := ["run", "walk", "flee", "carry_run"]
const STRIDE_STILL := 0.004        # less than this share of a body height per drawn frame = not moving
const STRIDE_MAX_STEP := 0.45      # most of a cycle one drawn frame may advance: past half a cycle a loop reads as running backwards
const STRIDE_JUMP := 3.5           # more than this many body heights in one frame = a teleport (~2 cells)
var stride_on := false
var stride_audit := {}             # --unit-model-perf only (audit_on): "unit:clip" -> [sum phase*sweep, sum heights moved, back steps, frames, worst back step]
var audit_on := false
var _stride := {}                  # first VAT row of a clip -> sweep in body heights per cycle (0 = not a stride clip; -1 = not measured yet)
# THE MODEL CLOCK, in game turns: the newest turn's count plus `frac`, kept
# here from the frac Main hands each update (a drop in frac = a turn ran).
# `hold` (Main: the stepper's pause gate) stops it, so a paused model holds
# its pose instead of snapping back to its sprite frame.
var hold := false
var _clock := 0.0
var _clock_turns := 0
var _clock_last := 0.0
# Lookup tables built once from the clip table (the per-person loop runs every
# drawn frame for hundreds of people, so nothing in it parses the json):
# bank -> spec, state -> spec, bank -> [[flag, spec], ...]. A spec is
# [row, frames, loop, cycles, phase (-1 = none), warp (Array or null), entry].
var _lut_bank := {}
var _lut_state := {}
var _lut_flag := {}
var _lut_dict := {}                # bank -> [[dict key, field, value, spec], ...]
var _lut_sub := {}                 # bank -> [[stand sub-states, spec], ...] (the look-round beat)
var _lut_any := []                 # [[flag, spec], ...]: flag overrides that hold on ANY bank (the knock)
var _ko := {}                      # sprite instance id -> wall second his knock clip began
# ASCENSION-ONLY idle variety (Main sets it from the edition each frame): a standing person
# starts one of the entry's "variety" clips now and then, picked by this COSMETIC generator -
# never the sim's RNG, and nothing the sim reads - seeded so a harness run repeats.
var variety_on := false
# Settings.pray_motion "calm" (OURS, render only; Main hands it in each frame): see
# calm_pray_phase.
var calm_pray_on := false
var _crng := RandomNumberGenerator.new()
# The nodes whose art this renderer hid, so turning it off restores every one.
var _hidden := {}
# Verification only (--unit-model-clip NAME:PHASE): every model plays this clip
# at this phase, so a still can show any baked pose on the real renderer.
var force_clip := ""
# Verification only (--unit-model-side): the sprite keeps its art and the model
# stands this far beside it (Main sets it along the camera's right each frame),
# so ONE still shows every person's sprite and 3D twin on the same drawn frame.
var side_offset := Vector3.ZERO
var force_phase := 0.0
# The camera basis (Main sets it each frame). For a person the sim has never
# given a heading - the shaman standing at the reincarnation site from the
# level's first turn, with no walk behind her - the model faces the way her
# SPRITE faces: its screen-space compass bank (UnitSprite.direction, binned
# by UnitAnimation.direction_from) turned back into a ground direction. Without
# it she stood with her back to the camera while the sprite faced it.
var cam_basis := Basis()
var has_cam := false

# THE CARRIED WOOD. The sprite draws the brave's load INTO his body art (banks
# 9 RUN_WOOD / 10 STAND_WOOD: class-0 sprites 330.. hold man and wood in one
# image), so hiding the art for the model hid the wood too. The model gets a
# bundle of three logs as a second MultiMesh, laid across his forearms: the
# carry clip holds both hands out at chest height, and the bundle follows the
# hands' centroid frame by frame (read off the VAT at load, carry_anchor).
# Drawn for every instance playing the carry clip, which is exactly banks 9/10.
const LOG_LEN := 0.62              # model units (the brave is ~1.0 tall)
const LOG_R := 0.052
# THE MESHY BUNDLE (Settings.carry_bundle "meshy", OURS): Meshy's "Bound Timber
# Bundle" (four split logs two by two, a knotted rope band), reduced to 500
# triangles with baked albedo + normal by tools/blender/make_log_bundle.py.
# Long axis along model X (across his forearms), rope knot up. Drawn BUNDLE_LEN
# long: 20% shorter than the three cylinders (LOG_LEN) it replaces. The simple
# cylinders stay as the fallback (a missing GLB) and the Faithful look's choice.
const BUNDLE_GLB := "res://ascension_data/models/log_bundle.glb"
const BUNDLE_SHADER := "res://render/log_bundle.gdshader"
const BUNDLE_LEN := LOG_LEN * 0.8
# The colour of cut wood, shared with the pile on the ground (Main.PILE_TINT,
# fitted there to the original's pile sprite). The bundle's own paint is a
# little lighter than the pile's, hence its own gain: drawn means, linear,
# (0.061, 0.038, 0.020) against the pile's (0.063, 0.037, 0.019).
const WOOD_SATURATION := 0.1
const WOOD_TINT := Vector3(0.95, 0.70, 0.38)
const BUNDLE_ALBEDO_GAIN := 0.45
# Every clip in CARRY_CLIPS that the baked unit holds is a carry clip: the Meshy
# jog and planted stand of banks 9/10 (the bundle is hugged to the chest, so its
# anchor is the hands and forearms found in the REST pose, which cannot be
# confused with a chest or a head that leans into the hands), and the old
# walk kept for A/B (arms out in front: found in the clip's first pose).
# Value: the bundle's offset from the anchor, model units (right, up, forward).
const CARRY_CLIPS := {
	"carry_run": Vector3(0.0, -0.025, 0.10),
	"carry_stand": Vector3(0.0, -0.035, 0.06),
	"carry": Vector3(0.0, -0.03, 0.06),
}
const CARRY_REST_HANDS := {"min_abs_x": 0.19, "y0": 0.28, "y1": 0.62}   # the A-pose forearms and hands
var carry_anchors := {}            # first VAT row of a carry clip -> PackedVector3Array, one bundle centre per row (model space)
var log_mm: MultiMesh
var log_mmi: MultiMeshInstance3D
var log_mat_simple: Material
var log_mat_meshy: ShaderMaterial          # null when the GLB did not load
var log_mesh_simple: ArrayMesh
var log_mesh_meshy: ArrayMesh
var bundle_meshy := true                   # Settings.carry_bundle, live (Main hands it in)
static var _bundle_cache := {}
var _log_buf := PackedFloat32Array()
var _log_cap := 0
var logs_drawn := 0

# THE PREACHER'S BOOK (OURS). His sermon sprites hold an open book, which hiding the art took
# away. tools/unit_book_anchors.py writes where it sits (on his left hand, turned to the crowd
# when he lifts it) into <unit>.json "book", one 3x4 matrix per row of each sermon clip; the
# book is one more MultiMesh, blended between rows exactly as the body is. Only a unit whose
# json has "book" gets it, and only its listed clips draw one.
const BOOK_SIZE := Vector3(0.36, 0.03, 0.25)   # open width, thickness, height along the spine; model units
var book_rows := {}                # first VAT row of a clip -> PackedFloat32Array, 12 per row
var book_mm: MultiMesh
var book_mmi: MultiMeshInstance3D
var _book_buf := PackedFloat32Array()
var _book_cap := 0
var books_drawn := 0

# THE FIREWARRIOR'S HAND FLAMES (OURS). The sprite draws a flame in each of his
# hands into its art (footage of the original: "orange flame marks at the
# hands", walking, fighting and cheering alike), so hiding the art for the
# model put the fire out. The model gets one flame TONGUE per hand - the
# burning people's own render/vfx/fire_tongue.gdshader, in its calm palette -
# as a third MultiMesh, at each hand's position read off the VAT at load: the
# hand is the cluster of rest-pose vertices the clip table's "hand_flames"
# names (his arms hang at his sides in the bind pose, so a hand is the outer
# vertices in a band of height), and its anchor in every baked row is that
# cluster's centroid, so the flame follows the hand through every clip, blended
# between rows exactly as the body is. Only a unit whose table has
# "hand_flames" gets them (the firewarrior's).
var hand_cols: Array = []          # per hand: PackedInt32Array of VAT columns
var hand_anchor: Array = []        # per hand: PackedVector3Array, one point per VAT row (model space)
var hand_size := Vector2(0.11, 0.2)   # a flame's width and height, model units
var hand_pray := Vector2.ONE         # size multiplier while the pray clip plays ("pray_scale")
var flame_mm: MultiMesh
var flame_mmi: MultiMeshInstance3D
var flame_mat: ShaderMaterial
var _flame_buf := PackedFloat32Array()
var _flame_cap := 0
var flames_drawn := 0
const FLAME_STRIDE := 16           # 12 transform + 4 custom

# THE SHAMAN'S CAST LIGHTNING (OURS, Settings.cast_lightning; render/CastLightning.gd).
# The sprite paints purple arcs into its cast frames, which the model hides. For a
# unit whose clip table has a "cast" clip and the shaman kind, the anchors the arcs
# ride (both hands, the staff's tip and middle, torso, both feet) are found ONCE at
# load as VAT COLUMNS in a reference pose of the cast, then read back per row:
# the staff is the small connected component of the mesh (its own welded island),
# the hands are the outermost body vertices on each side at the pose where both
# arms are flung out, and every anchor is the centroid of its columns in each row.
var cast_fx = null
var cast_anch := PackedVector3Array()    # cast clip: frames x CastLightning.A_COUNT
var cast_row := -1
var cast_frames := 0
var cast_on := false                     # Settings.cast_lightning, pushed by Main every frame
var cast_casters := 0

# Verification only (--unit-model-measure): with --unit-model-side, every drawn
# frame compares each brave's SPRITE (its visible non-shadow elements) with his
# MODEL (the AABB of his current VAT pose) as screen-space boxes, and prints the
# medians every MEASURE_EVERY frames as UNIT_SIZE.
var measure_cam: Camera3D = null
const MEASURE_EVERY := 30
var _pimg: Image
var _meas: Array = []              # [sprite_h, model_h, sprite_area, model_area, bank]


# Is this person one of THIS renderer's: his subtype and kind, and his tribe when
# the table lists "owners" (the four tribal shamans).
func owns(u: Dictionary) -> bool:
	return subtypes.has(int(u.get("subtype", -1))) and kinds.has(String(u.get("kind", ""))) \
		and (owners.is_empty() or owners.has(int(u.get("owner", 0))))


# THE MODEL'S HEAD, for the marks drawn over a person (the selection arrow).
# The engine puts them on the top of the SPRITE's frame box; a model stands
# taller than that box (screen_match, and its head rises in a stride), so a mark
# at the sprite's top sat inside the model's head and the opaque head hid it.
# head_top() is the highest vertex, in model units, over every baked row of the
# unit's stand / walk / run clips - measured from its own VAT, because it varies
# by model (brave 1.02, blue shaman 1.04, red shaman 1.10, warrior 1.13); the
# rarer clips (a staff thrown up in a cast) are left out on purpose. Measured
# once, on first use (every 4th vertex: the head is dense), so a load pays
# nothing; HEAD_TOP_DEFAULT stands in if the file cannot be read.
const HEAD_TOP_CLIPS := ["stand", "walk", "run"]
const HEAD_TOP_DEFAULT := 1.05
var _head_top := -1.0


func head_top() -> float:
	if _head_top > 0.0:
		return _head_top
	_head_top = HEAD_TOP_DEFAULT
	if info.is_empty() or not info.has("files"):
		return _head_top
	var w := int(info["vat_width"])
	var raw := FileAccess.get_file_as_bytes(path_of(String(info["files"]["vat"])))
	var t := -1.0
	for c in HEAD_TOP_CLIPS:
		var cl = (info.get("clips", {}) as Dictionary).get(c)
		if cl == null:
			continue
		for r in range(int(cl["row"]), int(cl["row"]) + int(cl["frames"])):
			var base := r * w * 8 + 2                # RGBAH: y is the second half
			if base + w * 8 > raw.size():
				break
			for x in range(0, vat_cols if vat_cols > 0 and vat_cols <= w else w, 4):
				t = maxf(t, raw.decode_half(base + x * 8))
	if t > 0.0:
		_head_top = t
	return _head_top


# World height of this person's model head above his feet (s: his UnitSprite).
func head_height(s) -> float:
	return float(s.height) * screen_match * head_top()


# BENCH ONLY (`--unit-dir <dir>`, docs/ascension/README.md "Budgets" > "People
# (VAT)"): read a unit's files from <dir> when they are there, else from DIR -
# so a directory holding only synthetic heavier braves/warriors
# (tools/multiply_unit_vat.py) swaps those two and leaves every other unit as
# shipped. "" = off. Read once from the command line; a test may set it.
static var dir_override := ""
static var _dir_read := false


static func unit_dir_override() -> String:
	if not _dir_read:
		_dir_read = true
		var a := LaunchArgs.user_args()
		var i := a.find("--unit-dir")
		if i >= 0 and i + 1 < a.size():
			dir_override = a[i + 1]
	return dir_override


static func path_of(file: String) -> String:
	var od := unit_dir_override()
	if od != "":
		var p := ProjectSettings.globalize_path(od).path_join(file)
		if FileAccess.file_exists(p):
			return p
	return DIR + file  # res:// directly: readable from a mounted pack


func load_unit(u: String) -> bool:
	unit = u
	var jp := path_of(u + ".json")
	var tp := path_of(u + "_clips.json")
	if not FileAccess.file_exists(jp) or not FileAccess.file_exists(tp):
		push_warning("UnitModels: no baked %s" % u)
		return false
	info = JSON.parse_string(FileAccess.get_file_as_string(jp))
	table = JSON.parse_string(FileAccess.get_file_as_string(tp))
	if not (info is Dictionary) or not (table is Dictionary):
		return false
	clips = info.get("clips", {})
	for s in table.get("subtypes", []):
		subtypes[int(s)] = true
	for k in table.get("kinds", ["brave"]):
		kinds[String(k)] = true
	for o in table.get("owners", []):
		owners[int(o)] = true
	screen_match = float(table.get("screen_match", SCREEN_MATCH))
	heading_key = String(table.get("heading", ""))
	if table.has("upright_banks"):
		upright_banks.clear()
		for b in table["upright_banks"]:
			upright_banks[int(b)] = true
	_build_luts()
	var mesh := _build_mesh(path_of(String(info["files"]["mesh"])))
	if mesh == null:
		return false
	mat = ShaderMaterial.new()
	mat.shader = SHADER
	var w := int(info["vat_width"])
	var h := int(info["vat_height"])
	# One VAT column per welded vertex: a column past the width would read
	# nothing (texelFetch out of range) and that vertex would collapse to the
	# origin. And a GPU caps a texture side at 16384 (~16k welded vertices).
	vat_cols = int(mesh.get_meta(&"vat_cols", 0))
	if vat_cols > w or w > 16384:
		push_warning("UnitModels: %s mesh uses %d VAT columns, VAT is %d wide (max 16384)" % [u, vat_cols, w])
		return false
	vat_width = w
	var raw := FileAccess.get_file_as_bytes(path_of(String(info["files"]["vat"])))
	if raw.size() != w * h * 8 + w * h * 4:
		push_warning("UnitModels: %s VAT is %d bytes, want %d" % [u, raw.size(), w * h * 12])
		return false
	var pimg := Image.create_from_data(w, h, false, Image.FORMAT_RGBAH, raw.slice(0, w * h * 8))
	var nimg := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, raw.slice(w * h * 8))
	mat.set_shader_parameter("vat_pos", ImageTexture.create_from_image(pimg))
	mat.set_shader_parameter("vat_nrm", ImageTexture.create_from_image(nimg))
	var aimg := Image.load_from_file(path_of(String(info["files"]["albedo"])))
	if aimg == null or aimg.is_empty():
		return false
	aimg.generate_mipmaps()
	mat.set_shader_parameter("albedo_tex", ImageTexture.create_from_image(aimg))
	mat.set_shader_parameter("panel_luma_lo", float(info.get("panel_luma_lo", 0.12)))
	mat.set_shader_parameter("panel_luma_hi", float(info.get("panel_luma_hi", 0.29)))
	var dark := PackedVector3Array()
	var bright := PackedVector3Array()
	for t in info.get("tribes", []):
		dark.append(_lin(t["dark"]))
		bright.append(_lin(t["bright"]))
	while dark.size() < 4:
		dark.append(Vector3(0.05, 0.05, 0.3))
		bright.append(Vector3(0.1, 0.1, 0.6))
	mat.set_shader_parameter("tribe_dark", dark)
	mat.set_shader_parameter("tribe_bright", bright)
	mm = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = mesh
	# Instances span the whole drawn map; the culler must not judge them by
	# the mesh's own box (and the shader drops vertices, CLAUDE.md).
	mm.custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 200, 800))
	mmi = MultiMeshInstance3D.new()
	mmi.name = "UnitModels_" + u
	mmi.multimesh = mm
	mmi.material_override = mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	_grow(64)
	_build_ghost()
	_build_carry_prop(pimg, mesh)
	_build_hand_flames(pimg, mesh)
	_build_book()
	_build_cast_anchors(pimg, mesh)
	_pimg = pimg
	for cn in clips:
		_stride[int((clips[cn] as Dictionary)["row"])] = -1.0 if cn in LOCOMOTION_CLIPS and bool((clips[cn] as Dictionary).get("loop", true)) else 0.0
	loaded = true
	return true


# Is this person drawn by the ghost MultiMesh? The local player's own Ghost
# Army people only (Main._tick_status_overlays' PERSON_FLAG4_ALPHA branch: ghost,
# not invisible, owner the local tribe). An enemy's ghost stays opaque.
static func draws_as_ghost(u: Dictionary) -> bool:
	var f2 := int(u.get("flags2", 0))
	return (f2 & Person.FLAG2_GHOST) != 0 and (f2 & Person.FLAG2_INVISIBLE) == 0 \
		and int(u.get("owner", -1)) == LOCAL_TRIBE


# `sh` with UNIT_GHOST defined (cached per source shader, so the AscShade /
# VfxLights variants each compile one ghost twin, once).
static func ghost_variant(sh: Shader) -> Shader:
	var key := sh.get_instance_id()
	var v = _ghost_variants.get(key)
	if v == null:
		var code := sh.code
		var head := "shader_type spatial;"
		var at := code.find(head)
		v = Shader.new()
		if at < 0:
			v.code = code
		else:
			at += head.length()
			v.code = code.substr(0, at) + "\n#define " + GHOST_DEFINE + "\n" + code.substr(at)
		_ghost_variants[key] = v
	return v


func _build_ghost() -> void:
	ghost_mat = ShaderMaterial.new()
	ghost_mat.shader = ghost_variant(mat.shader)
	_ghost_src = mat.shader
	for p in mat.shader.get_shader_uniform_list():
		var nm := StringName(p["name"])
		var val = mat.get_shader_parameter(nm)
		if val != null:
			ghost_mat.set_shader_parameter(nm, val)
	ghost_mat.set_shader_parameter("ghost_alpha", GHOST_ALPHA)
	ghost_mm = MultiMesh.new()
	ghost_mm.transform_format = MultiMesh.TRANSFORM_3D
	ghost_mm.use_custom_data = true
	ghost_mm.mesh = mm.mesh
	ghost_mm.custom_aabb = mm.custom_aabb
	ghost_mmi = MultiMeshInstance3D.new()
	ghost_mmi.name = "UnitGhosts_" + unit
	ghost_mmi.multimesh = ghost_mm
	ghost_mmi.material_override = ghost_mat
	ghost_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ghost_mmi)


func _grow_ghosts(n: int) -> void:
	_gcap = maxi(n, maxi(16, _gcap * 2))
	_gbuf.resize(_gcap * STRIDE)
	ghost_mm.instance_count = _gcap


# The bundle's anchor in every row of each carry clip: the centroid of the
# vertices that are the hands and forearms (CARRY_CLIPS says how they are
# found), plus the clip's offset so the logs rest ON the forearms and clear the
# chest. Then the bundle mesh and its MultiMesh.
func _build_carry_prop(pimg: Image, mesh: ArrayMesh) -> void:
	var w := pimg.get_width()
	var rest_sel := PackedInt32Array()
	if mesh != null:
		var arr := mesh.surface_get_arrays(0)
		var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var col: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV2]
		var seen := {}
		for i in range(vs.size()):
			var v := vs[i]
			if absf(v.x) >= float(CARRY_REST_HANDS["min_abs_x"]) and v.y >= float(CARRY_REST_HANDS["y0"]) \
					and v.y <= float(CARRY_REST_HANDS["y1"]):
				seen[int(col[i].x)] = true
		rest_sel = PackedInt32Array(seen.keys())
	for cn in CARRY_CLIPS:
		var c = clips.get(cn, null)
		if c == null:
			continue
		var r0 := int(c["row"])
		var nf := int(c["frames"])
		var sel := PackedInt32Array()
		if cn == "carry":
			for x in range(w):
				var p := pimg.get_pixel(x, r0)
				if p.b > 0.12 and p.g > 0.45 and p.g < 0.8:
					sel.append(x)
		else:
			sel = rest_sel
		if sel.is_empty():
			continue
		var anc := PackedVector3Array()
		anc.resize(nf)
		for f in range(nf):
			var acc := Vector3.ZERO
			for x in sel:
				var p := pimg.get_pixel(x, r0 + f)
				acc += Vector3(p.r, p.g, p.b)
			anc[f] = acc / float(sel.size()) + (CARRY_CLIPS[cn] as Vector3)
		carry_anchors[r0] = anc
	if carry_anchors.is_empty():
		return
	var lm := StandardMaterial3D.new()
	lm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	lm.vertex_color_use_as_albedo = true
	lm.vertex_color_is_srgb = true      # the colours below are authored sRGB
	log_mat_simple = lm
	log_mesh_simple = log_bundle_mesh()
	var mb := load_bundle()
	if not mb.is_empty():
		log_mesh_meshy = mb["mesh"]
		var sm := ShaderMaterial.new()
		sm.shader = load(BUNDLE_SHADER)
		sm.set_shader_parameter("albedo_tex", mb["albedo"])
		sm.set_shader_parameter("normal_tex", mb["normal"])
		sm.set_shader_parameter("albedo_gain", BUNDLE_ALBEDO_GAIN)
		sm.set_shader_parameter("saturation", WOOD_SATURATION)
		sm.set_shader_parameter("tint", WOOD_TINT)
		log_mat_meshy = sm
	log_mm = MultiMesh.new()
	log_mm.transform_format = MultiMesh.TRANSFORM_3D
	log_mm.mesh = log_mesh_simple
	log_mm.custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 200, 800))
	log_mmi = MultiMeshInstance3D.new()
	log_mmi.name = "UnitModels_%s_wood" % unit
	log_mmi.multimesh = log_mm
	log_mmi.material_override = lm
	log_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(log_mmi)
	set_bundle_style(bundle_meshy)


# Cylinders or the Meshy bundle, live. Falls back to the cylinders when the GLB
# is missing.
func set_bundle_style(meshy: bool) -> void:
	bundle_meshy = meshy
	if log_mm == null:
		return
	var m := meshy and log_mesh_meshy != null
	var want_mesh: ArrayMesh = log_mesh_meshy if m else log_mesh_simple
	if log_mm.mesh != want_mesh:
		log_mm.mesh = want_mesh
		log_mmi.material_override = log_mat_meshy if m else log_mat_simple


# The GLB's mesh (recentred on its bounds, scaled to BUNDLE_LEN along X) and its
# two textures; {} if it will not load. Loaded once per run.
static func load_bundle() -> Dictionary:
	if _bundle_cache.has("b"):
		return _bundle_cache["b"]
	var out := {}
	_bundle_cache["b"] = out
	if not FileAccess.file_exists(BUNDLE_GLB):
		return out
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(BUNDLE_GLB, st) != OK:
		return out
	var root: Node = doc.generate_scene(st)
	if root == null:
		return out
	var mi: MeshInstance3D = null
	var stack: Array = [root]
	while not stack.is_empty() and mi == null:
		var n: Node = stack.pop_back()
		if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
			mi = n
		else:
			stack.append_array(n.get_children())
	if mi != null:
		var src: Mesh = mi.mesh
		var arr := src.surface_get_arrays(0)
		var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var box := AABB(vs[0], Vector3.ZERO)
		for v in vs:
			box = box.expand(v)
		var k := BUNDLE_LEN / maxf(box.size.x, 0.001)
		var c := box.get_center()
		for i in range(vs.size()):
			vs[i] = (vs[i] - c) * k
		arr[Mesh.ARRAY_VERTEX] = vs
		arr[Mesh.ARRAY_TANGENT] = null
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		var bm := src.surface_get_material(0)
		if bm is BaseMaterial3D and (bm as BaseMaterial3D).albedo_texture != null \
				and (bm as BaseMaterial3D).normal_texture != null:
			out = {"mesh": am, "albedo": (bm as BaseMaterial3D).albedo_texture,
				"normal": (bm as BaseMaterial3D).normal_texture}
			_bundle_cache["b"] = out
	root.free()
	return out


# The hand clusters and their per-row anchors, then the flame MultiMesh.
# table "hand_flames": {"band": [y0, y1] (rest-pose height of the hands, model
# units), "min_abs_x": the hands' distance off the body axis, "size": [w, h]}.
func _build_hand_flames(pimg: Image, mesh: ArrayMesh) -> void:
	var cfg = table.get("hand_flames", null)
	if not (cfg is Dictionary) or mesh == null:
		return
	var band: Array = cfg.get("band", [0.32, 0.48])
	var min_x := float(cfg.get("min_abs_x", 0.2))
	var sz: Array = cfg.get("size", [hand_size.x, hand_size.y])
	hand_size = Vector2(float(sz[0]), float(sz[1]))
	var ps: Array = cfg.get("pray_scale", [1.0, 1.0])
	hand_pray = Vector2(float(ps[0]), float(ps[1]))
	var arr := mesh.surface_get_arrays(0)
	var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var col: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV2]
	var sides := [{}, {}]              # dict as a set of columns, -x / +x
	for i in range(vs.size()):
		var v := vs[i]
		if v.y < float(band[0]) or v.y > float(band[1]) or absf(v.x) < min_x:
			continue
		sides[0 if v.x < 0.0 else 1][int(col[i].x)] = true
	hand_cols.clear()
	hand_anchor.clear()
	var h := pimg.get_height()
	for sd in sides:
		if (sd as Dictionary).is_empty():
			continue
		var cols := PackedInt32Array((sd as Dictionary).keys())
		var anc := PackedVector3Array()
		anc.resize(h)
		for r in range(h):
			var acc := Vector3.ZERO
			for x in cols:
				var p := pimg.get_pixel(x, r)
				acc += Vector3(p.r, p.g, p.b)
			anc[r] = acc / float(cols.size())
		hand_cols.append(cols)
		hand_anchor.append(anc)
	if hand_anchor.is_empty():
		return
	flame_mat = FireKit.material("fire_tongue")
	flame_mat.set_shader_parameter("climb", 2.0)
	flame_mat.set_shader_parameter("intensity", 1.0)
	flame_mat.set_shader_parameter("calm", 1.0)
	flame_mat.set_shader_parameter("hdr", 1.6)
	flame_mat.set_shader_parameter("lean", 0.4)
	flame_mat.set_shader_parameter("wind", Vector2.ZERO)
	var q := QuadMesh.new()
	q.size = Vector2.ONE
	flame_mm = MultiMesh.new()
	flame_mm.transform_format = MultiMesh.TRANSFORM_3D
	flame_mm.use_custom_data = true
	flame_mm.mesh = q
	flame_mm.custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 200, 800))
	flame_mmi = MultiMeshInstance3D.new()
	flame_mmi.name = "UnitModels_%s_hand_flames" % unit
	flame_mmi.multimesh = flame_mm
	flame_mmi.material_override = flame_mat
	flame_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(flame_mmi)


func _build_book() -> void:
	var cfg = info.get("book", null)
	if not (cfg is Dictionary):
		return
	for cn in cfg:
		var c = clips.get(cn, null)
		var src: Array = cfg[cn]
		if c == null or src.size() != int(c["frames"]):
			push_warning("UnitModels: %s book rows of %s do not match its clip" % [unit, cn])
			continue
		var out := PackedFloat32Array()
		for r in src:
			for v in r:
				out.append(float(v))
		book_rows[int(c["row"])] = out
	if book_rows.is_empty():
		return
	var bm := StandardMaterial3D.new()
	bm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bm.vertex_color_use_as_albedo = true
	bm.vertex_color_is_srgb = true
	book_mm = MultiMesh.new()
	book_mm.transform_format = MultiMesh.TRANSFORM_3D
	book_mm.mesh = book_mesh()
	book_mm.custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 200, 800))
	book_mmi = MultiMeshInstance3D.new()
	book_mmi.name = "UnitModels_%s_book" % unit
	book_mmi.multimesh = book_mm
	book_mmi.material_override = bm
	book_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(book_mmi)


# An open book: two leather boards in a shallow V with a block of pages on each, the spine
# along Z, the pages facing +Y. Lit in its vertex colours like the simple log bundle.
static func book_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var hw := BOOK_SIZE.x * 0.5
	var th := BOOK_SIZE.y
	var hl := BOOK_SIZE.z * 0.5
	var rise := hw * 0.28               # the outer edges stand above the spine
	for sd in [-1.0, 1.0]:
		# [inner x, outer x, bottom, thickness, half length, top, side]
		for q in [[0.0, hw, 0.0, th * 0.35, hl, Color(0.30, 0.17, 0.09), Color(0.20, 0.11, 0.06)],
				[0.0, hw * 0.93, th * 0.35, th * 0.65, hl * 0.92, Color(0.88, 0.82, 0.66), Color(0.66, 0.58, 0.42)]]:
			var c := []
			for x in [float(q[0]), float(q[1])]:
				var lift: float = rise * x / hw
				for y in [float(q[2]), float(q[2]) + float(q[3])]:
					for z in [-float(q[4]), float(q[4])]:
						c.append(Vector3(x * sd, y + lift, z))
			# corners: bit 2 = outer, bit 1 = top, bit 0 = far
			var faces := [[2, 3, 7, 6, q[5]], [0, 4, 5, 1, q[6]], [4, 6, 7, 5, q[6]],
				[0, 2, 6, 4, q[6]], [1, 5, 7, 3, q[6]]]
			for f in faces:
				var order := [0, 1, 2, 0, 2, 3] if sd > 0.0 else [0, 2, 1, 0, 3, 2]
				for k in order:
					st.set_color(f[4])
					st.add_vertex(c[f[k]])
	return st.commit()


func _grow_books(n: int) -> void:
	if n <= _book_cap:
		return
	_book_cap = maxi(n, maxi(8, _book_cap * 2))
	book_mm.instance_count = _book_cap
	_book_buf.resize(_book_cap * 12)


const CastLightning = preload("res://render/CastLightning.gd")
const CAST_STAFF_FROM := 0.9           # the staff is the last tenth of the welded vertices
const CAST_SPRITE_FRAMES := 12         # S_ANIM_FSHAMEN_CAST, banks 65-68
const CAST_REF_PHASE := 0.5          # the cast pose with both arms out, as a share of the clip's frames


func _build_cast_anchors(pimg: Image, mesh: ArrayMesh) -> void:
	var c = clips.get("cast", null)
	if c == null or mesh == null or not kinds.has("shaman"):
		return
	var arr := mesh.surface_get_arrays(0)
	var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var uv2: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV2]
	var nv := vs.size()
	var r0 := int(c["row"])
	var nf := int(c["frames"])
	var ref := r0 + int(float(nf - 1) * CAST_REF_PHASE)
	# The mesh is a triangle soup (thousands of islands), so there is no staff
	# component to find; but the bake appends the staff last, as the final ~10% of
	# the vertices, in all four tribes (measured: it is the thin rod at x ~ -0.2
	# in the flung-arms pose, 0.885-0.91 of the way through the vertex list).
	var staff_from := int(float(nv) * CAST_STAFF_FROM)
	var pose := PackedVector3Array()
	pose.resize(nv)
	for i in range(nv):
		var p := pimg.get_pixel(int(uv2[i].x), ref)
		pose[i] = Vector3(p.r, p.g, p.b)
	var tip := {}
	var mid := {}
	var ymax := -1e9
	var smx := 0.0
	var ns := 0
	var grid := {}                       # staff vertices hashed on a 0.04 grid (for the grip)
	for i in range(staff_from, nv):
		ymax = maxf(ymax, pose[i].y)
		smx += pose[i].x
		ns += 1
		var gk := Vector3i((pose[i] / 0.04).floor())
		grid[gk] = true
		mid[int(uv2[i].x)] = true
	if ns < 50:
		return
	for i in range(staff_from, nv):
		if pose[i].y >= ymax - 0.06:
			tip[int(uv2[i].x)] = true
	smx /= float(ns)
	# hands. The one on the staff is the body vertices touching the rod; the free
	# one is the outermost body vertex on the other side and its neighbours.
	var grip := {}
	var gx := 1e9
	var gi := -1
	for i in range(staff_from):
		if pose[i].y < 0.4:
			continue
		var g := Vector3i((pose[i] / 0.04).floor())
		var hit := false
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for dz in range(-1, 2):
					if grid.has(g + Vector3i(dx, dy, dz)):
						hit = true
		if hit and pose[i].y < 0.9:
			grip[int(uv2[i].x)] = true
			if pose[i].x < gx:           # (the outermost touching vertex, on the staff's side)
				gx = pose[i].x
				gi = i
	if gi >= 0:
		grip.clear()
		for i in range(staff_from):
			if pose[i].distance_to(pose[gi]) < 0.08:
				grip[int(uv2[i].x)] = true
	var free_sg := -1.0 if smx > 0.0 else 1.0
	var bi := -1
	var bx := -1e9
	for i in range(staff_from):
		if pose[i].y > 0.45 and free_sg * pose[i].x > bx:
			bx = free_sg * pose[i].x
			bi = i
	var free_h := {}
	for i in range(staff_from):
		if pose[i].distance_to(pose[bi]) < 0.08:
			free_h[int(uv2[i].x)] = true
	var hands := [grip, free_h] if smx < 0.0 else [free_h, grip]
	var torso := {}
	var head := {}
	var foot := [{}, {}]
	for i in range(staff_from):
		var v := vs[i]
		var cc := int(uv2[i].x)
		if absf(v.x) < 0.1 and v.y > 0.45 and v.y < 0.7:
			torso[cc] = true
		if absf(v.x) < 0.07 and v.y > 0.78 and v.y < 0.90:
			head[cc] = true
		if v.y < 0.08:
			foot[0 if v.x < 0.0 else 1][cc] = true
	# slot order = CastLightning.A_*: hand L, hand R, tip, staff middle, torso, feet, head
	var sets := [hands[0], hands[1], tip, mid, torso, foot[0], foot[1], head]
	cast_anch.resize(nf * CastLightning.A_COUNT)
	for f in range(nf):
		for slot in range(CastLightning.A_COUNT):
			var cols: Dictionary = sets[slot]
			var acc := Vector3.ZERO
			for x in cols:
				var p := pimg.get_pixel(int(x), r0 + f)
				acc += Vector3(p.r, p.g, p.b)
			cast_anch[f * CastLightning.A_COUNT + slot] = acc / float(maxi(cols.size(), 1))
	cast_row = r0
	cast_frames = nf
	if LaunchArgs.user_args().has("--cast-fx-log"):
		var fr0 := int(float(nf - 1) * CAST_REF_PHASE) * CastLightning.A_COUNT
		print("CAST_ANCHORS ", unit, " staff_x=", smx, " sets=", sets.map(func(d): return d.size()), " ref=", cast_anch.slice(fr0, fr0 + CastLightning.A_COUNT))
	cast_fx = CastLightning.new()
	cast_fx.name = "CastLightning_" + unit
	add_child(cast_fx)


func _grow_flames(n: int) -> void:
	if n <= _flame_cap:
		return
	_flame_cap = maxi(n, maxi(16, _flame_cap * 2))
	flame_mm.instance_count = _flame_cap
	_flame_buf.resize(_flame_cap * FLAME_STRIDE)


# Three logs along model X (across the chest), two below and one on top, with
# light end grain and bark that is lit from above in its vertex colour (the
# brave's own shader lights him from a fixed sun; an unshaded prop with baked
# top-light matches it without a second lighting model).
static func log_bundle_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var bark := Color(0.30, 0.17, 0.08)
	var grain := Color(0.78, 0.60, 0.36)
	var seg := 7
	for lg in [Vector3(0, -LOG_R * 0.9, -LOG_R), Vector3(0, -LOG_R * 0.9, LOG_R),
			Vector3(LOG_LEN * 0.06, LOG_R * 0.75, 0)]:
		var c: Vector3 = lg
		var hl := LOG_LEN * 0.5
		for i in range(seg):
			var a0 := TAU * float(i) / seg
			var a1 := TAU * float(i + 1) / seg
			var p0 := Vector3(0, cos(a0), sin(a0)) * LOG_R
			var p1 := Vector3(0, cos(a1), sin(a1)) * LOG_R
			var lit := 0.55 + 0.45 * clampf(0.5 * (cos(a0) + cos(a1)) * 0.5 + 0.5, 0.0, 1.0)
			var col := bark * lit
			col.a = 1.0
			var q := [c + p0 - Vector3(hl, 0, 0), c + p1 - Vector3(hl, 0, 0),
				c + p1 + Vector3(hl, 0, 0), c + p0 + Vector3(hl, 0, 0)]
			for k in [0, 1, 2, 0, 2, 3]:
				st.set_color(col)
				st.add_vertex(q[k])
			for e in [-1.0, 1.0]:
				var cc := c + Vector3(e * hl, 0, 0)
				for v in [cc, cc + p0, cc + p1]:
					st.set_color(grain)
					st.add_vertex(v)
	return st.commit()


func _grow_logs(n: int) -> void:
	if n <= _log_cap:
		return
	_log_cap = maxi(n, maxi(16, _log_cap * 2))
	log_mm.instance_count = _log_cap
	_log_buf.resize(_log_cap * 12)


static func _lin(c: Array) -> Vector3:
	return Vector3(pow(float(c[0]) / 255.0, 2.2), pow(float(c[1]) / 255.0, 2.2),
		pow(float(c[2]) / 255.0, 2.2))


static func _build_mesh(p: String) -> ArrayMesh:
	var b := FileAccess.get_file_as_bytes(p)
	if b.size() < 8:
		return null
	var nv := b.decode_u32(0)
	var ni := b.decode_u32(4)
	var o := 8
	var pos := b.slice(o, o + nv * 12).to_float32_array()
	o += nv * 12
	var uv := b.slice(o, o + nv * 8).to_float32_array()
	o += nv * 8
	var vid := b.slice(o, o + nv * 4).to_float32_array()
	o += nv * 4
	var idx := b.slice(o, o + ni * 4).to_int32_array()
	var cmax := -1
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var nrm := PackedVector3Array()
	verts.resize(nv)
	uvs.resize(nv)
	uv2.resize(nv)
	nrm.resize(nv)
	for i in range(nv):
		verts[i] = Vector3(pos[3 * i], pos[3 * i + 1], pos[3 * i + 2])
		uvs[i] = Vector2(uv[2 * i], uv[2 * i + 1])
		uv2[i] = Vector2(vid[i], 0.0)
		cmax = maxi(cmax, int(vid[i] + 0.5))
		nrm[i] = Vector3.UP
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = nrm
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	m.set_meta(&"vat_cols", cmax + 1)
	m.set_meta(&"triangles", ni / 3)
	return m


func _grow(n: int) -> void:
	if n <= _cap:
		return
	_cap = maxi(n, _cap * 2)
	mm.instance_count = _cap
	_buf.resize(_cap * STRIDE)


var _mclip_specs := {}              # clip name -> spec, for `model_clip`


func _spec(e: Dictionary):
	var c = clips.get(String(e.get("clip", "")), null)
	if c == null:
		return null
	var sp := [int(c["row"]), int(c["frames"]), bool(c.get("loop", true)),
		maxi(1, int(e.get("cycles", 1))), float(e.get("phase", -1.0)),
		e.get("warp", null), e, null]
	if e.has("variety"):
		# [7] = the variant specs, [8] = the odds a finished play is followed by a variant
		var vs := []
		for v in e["variety"]:
			var vsp = _spec(v)
			if vsp != null:
				vs.append(vsp)
		sp[7] = vs
		sp.append(float(e.get("variety_odds", 0.4)))
	return sp


func _build_luts() -> void:
	_lut_bank.clear()
	_lut_state.clear()
	_lut_flag.clear()
	_lut_sub.clear()
	_lut_any.clear()
	_lut_dict.clear()
	var banks: Dictionary = table.get("banks", {})
	for k in banks:
		var sp = _spec(banks[k])
		if sp != null:
			_lut_bank[int(k)] = sp
	for o in table.get("overrides", []):
		var sp = _spec(o)
		if sp == null:
			continue
		if o.has("state") and not o.has("bank"):
			_lut_state[int(o["state"])] = sp
		elif o.has("flag") and not o.has("bank"):
			# {"flag": "fthrown", ...}: a sim flag that picks the clip whatever bank the sprite holds
			_lut_any.append([String(o["flag"]), sp])
		elif o.has("bank") and o.has("dict"):
			# {"bank": 11, "dict": "batk", "field": "a8", "value": 37}: a field of a sub-dictionary
			# of the person (the building attack's step, sim/BuildingAttack.gd A8_PULL)
			var b3 := int(o["bank"])
			if not _lut_dict.has(b3):
				_lut_dict[b3] = []
			(_lut_dict[b3] as Array).append([String(o["dict"]), String(o["field"]), int(o["value"]), sp])
		elif o.has("bank") and o.has("stand_sub"):
			var b2 := int(o["bank"])
			if not _lut_sub.has(b2):
				_lut_sub[b2] = []
			(_lut_sub[b2] as Array).append([o["stand_sub"], sp])
		elif o.has("bank") and o.has("flag"):
			var b := int(o["bank"])
			if not _lut_flag.has(b):
				_lut_flag[b] = []
			(_lut_flag[b] as Array).append([String(o["flag"]), sp])


# clip_entry through the lookup tables (same answer; held equal by
# test_unit_models_table): the spec, or null for "draw the sprite".
func _lookup(u: Dictionary, bank: int):
	for pair in _lut_any:
		if bool(u.get(pair[0], false)):
			return pair[1]
	if not _lut_state.is_empty():
		var st = _lut_state.get(int(u.get("state", -1)))
		if st != null:
			return st
	var dl = _lut_dict.get(bank)
	if dl != null:
		for q in dl:
			var dd = u.get(q[0])
			if dd is Dictionary and int((dd as Dictionary).get(q[1], -1)) == int(q[2]):
				return q[3]
	var sb = _lut_sub.get(bank)
	if sb != null:
		# the look-round beat: a STANDING person (state 19 sub 6/7, sim/Idle.gd) - the sim snaps
		# his heading and counts a timer; the model plays the look clip over that timer
		var stn = u.get("stand")
		if stn is Dictionary:
			var sub := int((stn as Dictionary).get("sub", 0))
			for pair in sb:
				if _in_list(pair[0], sub):
					return pair[1]
	var fl = _lut_flag.get(bank)
	if fl != null:
		for pair in fl:
			if bool(u.get(pair[0], false)):
				return pair[1]
	return _lut_bank.get(bank)


# The clip a person plays now, as {clip, cycles, phase?}, or {} for "draw the
# sprite". Static so a test can hold the table without a renderer.
# `v` in a JSON list of numbers (parsed as floats: Array.has(7) does not find 7.0)
static func _in_list(a: Array, v: int) -> bool:
	for x in a:
		if int(x) == v:
			return true
	return false


static func clip_entry(tbl: Dictionary, u: Dictionary, bank: int) -> Dictionary:
	for o in tbl.get("overrides", []):
		if o.has("bank") and int(o["bank"]) != bank:
			continue
		if o.has("state") and int(u.get("state", -1)) != int(o["state"]):
			continue
		if o.has("flag") and not (u.has(String(o["flag"])) and bool(u[String(o["flag"])])):
			continue
		if o.has("dict"):
			var dd = u.get(String(o["dict"]))
			if not (dd is Dictionary and int((dd as Dictionary).get(String(o["field"]), -1)) == int(o["value"])):
				continue
		if o.has("stand_sub"):
			var stn = u.get("stand")
			if not (stn is Dictionary and _in_list(o["stand_sub"], int((stn as Dictionary).get("sub", 0)))):
				continue
		return o
	return tbl.get("banks", {}).get(str(bank), {})


# Where in a clip a sprite (bank frame `f` of `n`, `loops` completed plays,
# `frac` of a turn since its last step) puts the model, as 0..1. A loop clip
# spans `cycles` plays of the bank; a one-shot runs over the bank once and
# holds its end; a 1-frame bank stands at the entry's `phase`.
static func clip_phase(e: Dictionary, loop: bool, f: int, n: int, loops: int,
		frac: float) -> float:
	if e.has("phase"):
		return clampf(float(e["phase"]), 0.0, 1.0)
	if n <= 1:
		return 0.0
	if not loop:
		return warp(e, clampf((float(f) + frac) / float(n - 1), 0.0, 1.0))
	var k := maxi(1, int(e.get("cycles", 1)))
	return warp(e, fposmod((float(posmod(loops, k) * n + f) + frac) / float(n * k), 1.0))


# THE IN-BETWEEN (OURS, render only): how far a model is from its sprite's
# current frame toward the next, 0..1, timed from the moment that frame BEGAN
# rather than from the newest turn. The two differ, because the sprite steps
# on DrawClock's capped pass (40/s) and a turn can run on a Godot frame that
# gets no pass: `frac` then wraps to ~0 while the frame waits a frame for its
# step, and blending by `frac` stepped the pose BACK and then twice forward -
# the "blur"/"bounce" on idle, praying and walking people (about one Godot
# frame in 30 per person). Here:
#  - a frame that changed began at the newest turn (`clock - frac`) for a
#    turn-gated person, whose step that turn caused; at once for one that
#    steps on every pass (a soul);
#  - a held (frozen) frame keeps the share it was drawn at - a freeze
#    mid-interval no longer snaps the pose back - and a frame newly set while
#    frozen stands exactly on it;
#  - the share never passes 1, so a late step holds the pose on the next
#    frame's key until the sprite catches up.
#  - the share runs over the frame's OWN length, `dur` turns: the sprite's reload
#    count plus one. A firewarrior holds every frame for two turns, and so do a few
#    banks on everyone (UnitSprite.BANK_STEP: setting fire, the book out and away);
#    timed over one turn, the body moved for a turn and stood still for the next.
# So within a clip the phase only ever moves forward. Sprite timing and the
# sim are untouched.
static func step_age(st: Array, stepped: bool, frozen: bool, turn_gated: bool,
		clock: float, frac: float, dur := 1.0) -> float:
	if stepped:
		st[S_T0] = clock if frozen or not turn_gated else clock - frac
	elif frozen:
		st[S_T0] = clock - float(st[S_AGE]) * dur
	var age := clampf((clock - float(st[S_T0])) / dur, 0.0, 1.0)
	st[S_AGE] = age
	return age


# The ground a loop clip's planted foot sweeps back per cycle, in body heights
# (the model is 1.0 tall), read off the VAT: the foot columns are those that
# come within 0.06 of the floor at some row; per side (the sign of the foot's
# mean x) and per step to the next row, a foot whose points under 0.04 high stay
# under it counts as planted, and its sole's z (the mean of those points) moved
# back by the step's sweep. The median step times the rows of the loop is the
# stride a body must cover per cycle for the foot to stand still. 0 when fewer
# than max(3, rows / 4) planted steps are found or the sweep is under 0.1 (the
# clip is not a locomotion cycle). `pimg` is the RGBAH position image.
static func measure_stride(pimg: Image, row: int, frames: int) -> float:
	if frames < 4:
		return 0.0
	var w := pimg.get_width()
	var d := pimg.get_data()
	var cmin := PackedFloat32Array()
	var xs := PackedFloat32Array()
	cmin.resize(w)
	xs.resize(w)
	for c in range(w):
		cmin[c] = 9.0
	for r in range(frames):
		var base := (row + r) * w * 8
		for c in range(w):
			var y := d.decode_half(base + c * 8 + 2)
			if y < cmin[c]:
				cmin[c] = y
	var foot := PackedInt32Array()
	for c in range(w):
		if cmin[c] < 0.06:
			foot.append(c)
			var sx := 0.0
			for r in range(frames):
				sx += d.decode_half((row + r) * w * 8 + c * 8)
			xs[c] = sx / float(frames)
	var sweeps := PackedFloat32Array()
	for side in range(2):
		var cols := PackedInt32Array()
		for c in foot:
			if (xs[c] < 0.0) == (side == 0):
				cols.append(c)
		for r in range(frames):
			var b0 := (row + r) * w * 8
			var b1 := (row + (r + 1) % frames) * w * 8
			var n := 0
			var dz := 0.0
			for c in cols:
				if d.decode_half(b0 + c * 8 + 2) < 0.04 and d.decode_half(b1 + c * 8 + 2) < 0.04:
					n += 1
					dz += d.decode_half(b0 + c * 8 + 4) - d.decode_half(b1 + c * 8 + 4)
			if n >= 3:
				sweeps.append(dz / float(n))
	if sweeps.size() < maxi(3, frames / 4):
		return 0.0
	var sl := Array(sweeps)
	sl.sort()
	var per_cycle := float(sl[sl.size() / 2]) * float(frames)
	return per_cycle if per_cycle >= 0.1 else 0.0


# STRIDE SYNC: the clip phase of a person who moved `dm` world units this drawn
# frame (negative = no previous position), his drawn body `h` units tall, on a
# clip whose planted foot sweeps `stride` body heights per cycle. `ph` is the
# sprite-timed phase this frame; `st` is his state row (S_SP, S_OFF). Moving:
# the phase advances by dm / (stride * h) from where it was drawn last (the
# sprite's phase on the first moving frame, so nothing pops), and S_OFF keeps
# how far that is from the sprite's. Standing, turning on the spot, or a jump
# of STRIDE_JUMP body heights (a teleport): the sprite's timing - its rate, laid
# over that offset, so the pose carries on from where it stood instead of
# snapping to the sprite's phase (a backward step). A person who never moved has
# no offset and draws the sprite's phase exactly. The phase only moves forward,
# by at most STRIDE_MAX_STEP of a cycle a frame (a short-stride clip at a high
# speed or a low frame rate would otherwise alias into running backwards).
static func stride_phase(st: Array, ph: float, dm: float, h: float, stride: float) -> float:
	var active := float(st[S_SP]) >= 0.0
	if dm < STRIDE_STILL * h or dm > STRIDE_JUMP * h:
		if not active:
			return ph
		var o := fposmod(ph + float(st[S_OFF]), 1.0)
		st[S_SP] = o
		return o
	var p := fposmod((float(st[S_SP]) if active else ph) + minf(dm / (stride * h), STRIDE_MAX_STEP), 1.0)
	st[S_SP] = p
	st[S_OFF] = fposmod(p - ph, 1.0)
	return p


# An entry's "warp": [[bank phase, clip phase], ...] (increasing, from [0, 0] to
# [1, 1]) re-times a clip piecewise-linearly so its key poses land on the
# bank's - the cheer's arms are up over PRAY frames 2..4, where Meshy's clip
# has them up for less of its length. No warp = the identity.
static func warp(e: Dictionary, p: float) -> float:
	var w = e.get("warp", null)
	if not (w is Array) or (w as Array).size() < 2:
		return p
	var pts: Array = w
	for i in range(pts.size() - 1):
		var a: Array = pts[i]
		var b: Array = pts[i + 1]
		if p <= float(b[0]) or i == pts.size() - 2:
			var span := float(b[0]) - float(a[0])
			var t := 0.0 if span <= 0.0 else clampf((p - float(a[0])) / span, 0.0, 1.0)
			return lerpf(float(a[1]), float(b[1]), t)
	return p


# warp backwards: which phase of the bank shows phase `p` of the clip.
static func unwarp(e: Dictionary, p: float) -> float:
	var w = e.get("warp", null)
	if not (w is Array) or (w as Array).size() < 2:
		return p
	var inv := []
	for q in w:
		inv.append([q[1], q[0]])
	return warp({"warp": inv}, p)


# THE CALM PRAY (OURS, render only, Settings.pray_motion "calm"). The engine's
# pray is a six-frame gesture - bow, reach, arms up for frames 2..4, reach - then
# a bow held 4..23 turns (sim/Idle.gd _pray_hold, sim/Worship.gd sub 3). Turn for
# turn, the model rises from the bow to arms overhead in two turns (0.17 s) and
# lowers in one, which a sprite's three snapped poses carry and a smoothly
# moving body does not: it reads as flapping. Calm keeps every arms-up turn
# where the sprite has it (frames 2..4, the same clip span the warp gives) and
# spends the bow instead: the rise starts `rise` turns before the gesture and
# runs through frames 0..1, the lowering runs through frame 5 and the first
# `fall` turns of the bow. Both are eased, and continuous across the frame-0
# boundary (the same parameter on either side). Clip phases are the pray
# clip's keys (tools/blender/bake_unit_vat.py "pray", 24 frames): bow 0 and 1;
# frames 2..4 are the entry's own warp, so the arms-up span is the
# turn-for-turn one by construction.
#   e:      the PRAY bank entry (its "calm" {rise, fall} and its "warp")
#   hold:   true in the bow (frame 0 with the sim in its bow state)
#   g:      gesture time, sprite frame + in-between share (0..6), when not hold
#   elapsed / remaining: turns of the bow gone / left until the gesture starts
static func calm_pray_phase(e: Dictionary, hold: bool, g: float, elapsed: float,
		remaining: float) -> float:
	var c: Dictionary = e.get("calm", {})
	var rise := maxf(0.0, float(c.get("rise", 2)))
	var fall := maxf(0.0, float(c.get("fall", 2)))
	var up_a := warp(e, 2.0 / 6.0)
	var up_b := warp(e, 5.0 / 6.0)
	if hold:
		# the lowering first: the bow's countdown is set a turn in, so early on
		# `remaining` can still read the last bow's spent count
		if elapsed < fall:
			return up_b + (1.0 - up_b) * smoothstep(0.0, 1.0, (1.0 + elapsed) / (1.0 + fall))
		if remaining < rise:
			return up_a * smoothstep(0.0, 1.0, (rise - remaining) / (rise + 2.0))
		return 0.0
	if g < 2.0:
		return up_a * smoothstep(0.0, 1.0, (rise + g) / (rise + 2.0))
	if g < 5.0:
		return warp(e, g / 6.0)
	return up_b + (1.0 - up_b) * smoothstep(0.0, 1.0, (g - 5.0) / (1.0 + fall))


# A clip phase as (row A, row B, blend) in the VAT.
static func clip_rows(c: Dictionary, phase: float) -> Vector3:
	var row := int(c["row"])
	var fr := int(c["frames"])
	var loop := bool(c.get("loop", true))
	var x := phase * float(fr if loop else fr - 1)
	var a := int(floor(x))
	var t := x - float(a)
	if loop:
		a = posmod(a, fr)
		return Vector3(row + a, row + posmod(a + 1, fr), t)
	a = clampi(a, 0, fr - 1)
	return Vector3(row + a, row + mini(a + 1, fr - 1), t)


# The sim's heading for a person as a grid vector (x east, y "south" =
# increasing grid y), or ZERO if he has none this frame.
static func sim_heading(u: Dictionary) -> Vector2:
	if u.has("px") and (u.has("drawn") or u.has("facing")):
		var a := int(u.get("drawn", u.get("facing", 0)))
		var o: Vector2i = Combat.offset(a, 1024)
		return Vector2(o.x, o.y)
	if float(u.get("t", 1.0)) < 1.0 and u.has("tx"):
		return Vector2(PopWorld.wrap_delta(int(u["gx"]), int(u["tx"])),
			PopWorld.wrap_delta(int(u["gy"]), int(u["ty"])))
	return Vector2.ZERO


# The ground heading (grid x east, grid y "south") a sprite's compass bank
# shows at this camera: direction d is the screen angle d * 45 - 90 degrees
# (UnitAnimation.direction_from: 0 = toward the viewer), on the camera's right
# and its up laid flat on the ground (away from the viewer).
static func sprite_heading(d: int, cam: Basis) -> Vector2:
	var a := float(d) * TAU / 8.0 - PI * 0.5
	var fwd := Vector3(cam.y.x, 0.0, cam.y.z)
	var right := Vector3(cam.x.x, 0.0, cam.x.z)
	if fwd.length_squared() < 1e-8 or right.length_squared() < 1e-8:
		return Vector2(0, 1)
	var w := right.normalized() * cos(a) + fwd.normalized() * sin(a)
	return Vector2(w.x, -w.z).normalized()


# The per-instance half of stride sync: the ground he covered since the last
# drawn frame (the drawn position, wrap-safe on the 128-wu torus), then
# stride_phase (key on) and the audit tally (--unit-model-perf).
func _stride_step(st: Array, ph: float, s, h: float, sv: float, row: int, e: Dictionary) -> float:
	var cur := Vector2(s.position.x, s.position.z)
	if int(st[S_SPF]) != _stamp - 1 or int(st[S_SPROW]) != row:
		st[S_SP] = -1.0
		st[S_OFF] = 0.0
		st[S_APH] = -1.0
		st[S_PREV] = Vector2(NAN, 0.0)
	st[S_SPF] = _stamp
	st[S_SPROW] = row
	var pv: Vector2 = st[S_PREV]
	var dm := -1.0
	if not is_nan(pv.x):
		var dd := cur - pv
		dm = Vector2(wrapf(dd.x, -64.0, 64.0), wrapf(dd.y, -64.0, 64.0)).length()
	st[S_PREV] = cur
	var out := ph
	if stride_on:
		out = stride_phase(st, ph, dm, h, sv)
	if audit_on:
		var ap: float = st[S_APH]
		st[S_APH] = out
		if dm >= STRIDE_STILL * h and dm <= STRIDE_JUMP * h and ap >= 0.0:
			var k := "%s:%s" % [unit, String(e.get("clip", "?"))]
			var au: Array = stride_audit.get(k, [0.0, 0.0, 0, 0, 0.0])
			var dp := out - ap
			if dp < -0.5:
				dp += 1.0
			if dp < -1e-6:
				au[2] = int(au[2]) + 1
				au[4] = minf(float(au[4]), dp)
			else:
				au[0] = float(au[0]) + dp * sv
				au[1] = float(au[1]) + dm / h
			au[3] = int(au[3]) + 1
			stride_audit[k] = au
		else:
			st[S_APH] = out if dm >= 0.0 else -1.0
	return out


# Every drawn frame, after the walkers are placed (Main._process). `frac` is
# the share of a game turn since the newest one.
func update(units: Array, frac: float) -> void:
	if not loaded:
		return
	var n := 0
	var ng := 0
	var nl := 0
	var nf := 0
	var nb := 0
	var ncast := 0
	if cast_fx != null:
		cast_fx.begin()        # even with the key off, or a cast in progress would stay on screen
	sprite_fallbacks = 0
	_stamp += 1
	if not hold:
		if frac < _clock_last:
			_clock_turns += 1
		_clock_last = frac
		_clock = float(_clock_turns) + frac
	var casts := mmi != null and mmi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var forced = null
	if force_clip != "" and clips.has(force_clip):
		forced = _spec({"clip": force_clip})
	for u in units:
		var node = u.get("node")
		if node == null or not (node is UnitSpriteScene) or not is_instance_valid(node):
			continue
		var s := node as UnitSpriteScene
		if not owns(u):
			# Trained out of this unit's subtypes (a brave made a warrior keeps
			# his node): give him his sprite back - only if THIS renderer hid
			# it; another unit type's renderer owns everyone else's art.
			if s.art_hidden and _hidden.has(s.get_instance_id()):
				s.set_art_hidden(false)
				_hidden.erase(s.get_instance_id())
			continue
		if not s.visible:
			continue                 # nothing of him shows either way
		var id := s.get_instance_id()
		# `model_bank` (OURS, render only): a person whose MODEL plays a clip the
		# sprite has no art for (Sacrifice's two clips, banks 201+/205+ of the
		# shaman's table) keeps a real fallback bank on the sprite node and names
		# the model's bank here; absent, the model follows the sprite's bank.
		var bank := int(u.get("model_bank", s.bank))
		var sp = _lookup(u, bank)
		# `model_clip` (OURS, render only): the corpse's own death clip, picked by
		# render/vfx/DeathClips.gd (the cause and the person's id); a name this unit
		# has not baked is ignored and the bank's clip plays.
		var mclip = u.get("model_clip")
		if mclip != null and clips.has(mclip):
			if not _mclip_specs.has(mclip):
				_mclip_specs[mclip] = _spec({"clip": mclip})
			sp = _mclip_specs[mclip]
		if sp == null:
			if s.art_hidden:
				s.set_art_hidden(false)
				_hidden.erase(id)
			sprite_fallbacks += 1
			continue
		if not s.art_hidden and side_offset == Vector3.ZERO:
			s.set_art_hidden(true)
			_hidden[id] = s
		# The ghosts' MultiMesh never casts, so a ghost keeps his painted shadow.
		s.set_sun_shadowed(casts and not draws_as_ghost(u))
		# FIREBALL FLINCH (OURS): a spared person's one-shot "hit" clip, laid over
		# whatever he is doing for its length. Drawn art only; nothing is written
		# back to the person or the sim.
		var fl_ph := -1.0
		if not _flinch.is_empty() and _flinch.has(id):
			var fe: Array = _flinch[id]
			var fsp = _lut_bank.get(FLINCH_BANK)
			var el: float = Time.get_ticks_msec() * 0.001 - float(fe[0])
			if fsp == null or el >= float(fe[1]) or el < 0.0:
				_flinch.erase(id)
			else:
				sp = fsp
				fl_ph = clampf(el / float(fe[1]), 0.0, 1.0)
		# THE KNOCK (OURS, "knock" entries: sim `fthrown`): a fighter the duel or melee shoves
		# is flown by the person physics for several turns, while the engine draws its ONE
		# frame of PUSHED for the first two and STAND after - so the sprite slides standing.
		# The model plays the shove-reaction clip for the whole slide (wall clock from the
		# first frame the flag is seen, eased up to `phase_to` over `over` seconds) and keeps
		# the heading it had (the physics turns him to face his own motion).
		var ko_ph := -1.0
		var ko_hold := false
		var ko_e: Dictionary = sp[6]
		if ko_e.has("over"):
			var ko_now: float = Time.get_ticks_msec() * 0.001
			if not _ko.has(id):
				_ko[id] = ko_now
			ko_ph = float(ko_e.get("phase_to", 0.5)) * clampf((ko_now - float(_ko[id])) / maxf(0.05, float(ko_e["over"])), 0.0, 1.0)
			ko_hold = true
		elif not _ko.is_empty():
			_ko.erase(id)
		var f := s.current_frame()
		var st = _st.get(id)
		var stepped := true
		if st == null:
			st = [bank, f, 0, Vector2(0, 1), -1, Vector3.ZERO, 0, s.frame_total(), false, -1, 0, 0, 0.0, 0.0,
				-1.0, Vector2(NAN, 0.0), 0.0, -2, -1, -1.0, NAN, 1.0]
			_st[id] = st
		elif int(st[S_BANK]) != bank:
			st[S_BANK] = bank
			st[S_LOOPS] = 0
			st[S_VAR] = -1
			st[S_VSTART] = 0
			st[S_NFR] = s.frame_total()
		elif f < int(st[S_FRAME]):
			st[S_LOOPS] = int(st[S_LOOPS]) + 1
			if calm_pray_on and f == 0 and int(st[S_FRAME]) == 5 and is_nan(float(st[S_CALM_T0])):
				st[S_CALM_T0] = _clock          # calm pray: the gesture ended, the bow starts here
		else:
			stepped = f != int(st[S_FRAME])
		st[S_FRAME] = f
		if stepped:
			# read off the sprite's own countdown, so a bank's first frame (no count
			# yet: it steps next turn) runs over one turn and the rest over theirs
			st[S_DUR] = float(s._cnt + 1) if s.turn_gated else 1.0
		var age := step_age(st, stepped, s.frozen, s.turn_gated, _clock, frac, st[S_DUR])
		st[S_SEEN] = _stamp
		# THE SIM'S HEADING (sim_heading, inlined): the drawn angle when he has
		# an engine point, the glide's grid step while he glides, else the last.
		# A unit whose table names a heading key (the shaman's pface, which
		# Main keeps as her +0x26 through walk, cast and rite) reads it first.
		var beat: bool = (sp[6] as Dictionary).has("beat")
		if beat or (ko_hold and fl_ph < 0.0):
			pass                     # the look clip turns his head; his body keeps its heading
		elif heading_key != "" and u.has(heading_key):
			var hang := int(u[heading_key]) & 0x7ff
			if hang != int(st[S_ANGLE]):
				st[S_ANGLE] = hang
				var hr := float(hang) * PI / 1024.0
				st[S_HEAD] = Vector2(sin(hr), cos(hr))
				st[S_HAS] = true
		elif u.has("px") and (u.has("drawn") or u.has("facing")):
			var ang := int(u.get("drawn", u.get("facing", 0))) & 0x7ff
			if ang != int(st[S_ANGLE]):
				st[S_ANGLE] = ang
				var r := float(ang) * PI / 1024.0
				st[S_HEAD] = Vector2(sin(r), cos(r))
				st[S_HAS] = true
		elif float(u.get("t", 1.0)) < 1.0 and u.has("tx"):
			var hv := Vector2(PopWorld.wrap_delta(int(u["gx"]), int(u["tx"])),
				PopWorld.wrap_delta(int(u["gy"]), int(u["ty"])))
			if hv != Vector2.ZERO:
				st[S_HEAD] = hv.normalized()
				st[S_ANGLE] = -1
				st[S_HAS] = true
		elif not bool(st[S_HAS]) and has_cam:
			st[S_HEAD] = sprite_heading(s.direction, cam_basis)
		var use = sp if forced == null else forced
		if not beat and int(st[S_BEAT]) != 0:
			st[S_BEAT] = 0
		var row: int = use[0]
		var fr: int = use[1]
		var loop: bool = use[2]
		var ph: float
		if forced != null:
			ph = force_phase
		elif fl_ph >= 0.0:
			ph = warp(use[6], fl_ph) if use[5] != null else fl_ph
		elif ko_ph >= 0.0:
			ph = ko_ph
		elif u.has("model_phase"):
			# `model_phase` (OURS): the caller drives the clip's phase 0..1 itself
			# (Sacrifice: its stages are sim turns, not sprite frames).
			ph = clampf(float(u["model_phase"]), 0.0, 1.0)
		elif float(use[4]) >= 0.0:
			ph = clampf(float(use[4]), 0.0, 1.0)
		else:
			var nfr: int = st[S_NFR]
			var fq := age
			if beat:
				# the look-round beat: the clip runs once over the sim's own timer (the turns
				# left of the 4..31 he looks away), its first sample the turn he started
				var tm := int((u["stand"] as Dictionary).get("timer", 1))
				if tm > int(st[S_BEAT]):
					st[S_BEAT] = tm
				var fqt := 0.0 if s.frozen else frac     # the timer counts sim turns: turn time
				ph = clampf(1.0 - (float(tm) - fqt) / float(maxi(1, int(st[S_BEAT]))), 0.0, 1.0)
				if use[5] != null:
					ph = warp(use[6], ph)
			elif nfr <= 1:
				ph = 0.0
			elif not loop:
				ph = clampf((float(f) + fq) / float(nfr - 1), 0.0, 1.0)
			else:
				var k: int = use[3]
				var lp := int(st[S_LOOPS])
				if variety_on and use[7] != null and not (use[7] as Array).is_empty():
					# Idle variety: when the play in hand has run its `cycles` bank plays, roll
					# (cosmetic RNG) for the next - the base clip, or one of the variants.
					var vi := int(st[S_VAR])
					var cur: Array = use if vi < 0 else (use[7] as Array)[vi]
					if lp - int(st[S_VSTART]) >= int(cur[3]):
						st[S_VSTART] = lp
						if _crng.randf() < float(use[8]):
							vi = _crng.randi() % (use[7] as Array).size()
						else:
							vi = -1
						st[S_VAR] = vi
						cur = use if vi < 0 else (use[7] as Array)[vi]
					row = cur[0]
					fr = cur[1]
					loop = cur[2]
					k = cur[3]
					lp -= int(st[S_VSTART])
					ph = fposmod((float(posmod(lp, k) * nfr + f) + fq) / float(nfr * k), 1.0)
					if cur[5] != null:
						ph = warp(cur[6], ph)
				else:
					ph = fposmod((float(posmod(lp, k) * nfr + f) + fq) / float(nfr * k), 1.0)
			if use[5] != null and not beat and not (variety_on and use[7] != null and not (use[7] as Array).is_empty()):
				ph = warp(use[6], ph)
			var calm = (use[6] as Dictionary).get("calm") if calm_pray_on and not beat else null
			if calm is Dictionary and loop and nfr == 6:
				# the bow between gestures: the sprite frozen on frame 0 while the sim's
				# hold counts down (Idle `stand.phold`, Worship `worship.pause`)
				var left := -1
				var ws = u.get("worship")
				var sd = u.get("stand")
				if ws is Dictionary and int((ws as Dictionary).get("sub", 0)) == 3:
					left = int((ws as Dictionary).get("pause", 0))
				elif sd is Dictionary and int((sd as Dictionary).get("pmode", 0)) == 2:
					left = int((sd as Dictionary).get("phold", 0))
				# The bow starts where the sprite wraps from frame 5 to 0 (above), a
				# pass or two before the sim's state and the freeze catch up.
				var t0 := float(st[S_CALM_T0])
				if f == 0 and left >= 0:
					if is_nan(t0):
						t0 = _clock
						st[S_CALM_T0] = t0
					# the turn the counter reaches 0 leaves the bow (Worship sub 3 -> 2,
					# Idle pmode 2 -> 1), so the gesture's frame 0 starts `left` turns on
					ph = calm_pray_phase(use[6], true, 0.0, _clock - t0, float(left) - frac)
				elif f == 0 and not is_nan(t0) and _clock - t0 < float((calm as Dictionary).get("fall", 2)):
					ph = calm_pray_phase(use[6], true, 0.0, _clock - t0, 99.0)
				else:
					if f != 0:
						st[S_CALM_T0] = NAN
					ph = calm_pray_phase(use[6], false, float(f) + fq, 0.0, 0.0)
			if loop and nfr > 1 and (stride_on or audit_on) and use[5] == null and not beat:
				var sv: float = _stride.get(row, 0.0)
				if sv < 0.0:
					sv = measure_stride(_pimg, row, fr)
					_stride[row] = sv
				if sv > 0.0:
					ph = _stride_step(st, ph, s, s.height * screen_match, sv, row, use[6])
		# clip_rows, inlined.
		var x := ph * float(fr if loop else fr - 1)
		var ra := int(x)
		var t := x - float(ra)
		var rb: int
		if loop:
			ra = posmod(ra, fr)
			rb = row + (ra + 1) % fr
		else:
			ra = clampi(ra, 0, fr - 1)
			rb = row + mini(ra + 1, fr - 1)
		ra += row
		var hd: Vector2 = st[S_HEAD]
		var sc := s.height * screen_match
		var o: Vector3 = s.position + side_offset
		if n >= _cap:
			_grow(n + 1)
		var i := n * STRIDE
		# Row-major 3x4, basis columns (right, up, fwd) * scale, with fwd =
		# (hd.x, 0, -hd.y) (grid x -> +X, grid y -> -Z; the model faces +Z) and
		# right = UP x fwd = (-hd.y, 0, -hd.x).
		_buf[i] = -hd.y * sc
		_buf[i + 1] = 0.0
		_buf[i + 2] = hd.x * sc
		_buf[i + 3] = o.x
		_buf[i + 4] = 0.0
		_buf[i + 5] = sc
		_buf[i + 6] = 0.0
		_buf[i + 7] = o.y
		_buf[i + 8] = -hd.x * sc
		_buf[i + 9] = 0.0
		_buf[i + 10] = -hd.y * sc
		_buf[i + 11] = o.z
		_buf[i + 12] = float(ra)
		_buf[i + 13] = float(rb)
		_buf[i + 14] = t
		# w = tribe, plus the Blizzard's chill (OURS) as a fraction under 0.5
		# (render/unit_vat.gdshader rounds the tribe back out and reads the rest).
		var chill_k := 0.0
		if u.has("chill"):
			chill_k = minf(float(u["chill"]) / CHILL_FADE_TURNS, 1.0) * CHILL_W
		_buf[i + 15] = float(clampi(int(u.get("owner", 0)), 0, 3)) + chill_k
		var gh := ghost_mm != null and draws_as_ghost(u)
		if gh:
			# the local player's ghost: his instance moves to the ghost MultiMesh
			# and this slot is reused by the next person
			if ng >= _gcap:
				_grow_ghosts(ng + 1)
			var gi := ng * STRIDE
			for k in range(STRIDE):
				_gbuf[gi + k] = _buf[i + k]
			ng += 1
		if _keep_rows:
			st[S_ROWS] = Vector3(ra, rb, t)
		if measure_cam != null:
			_measure_one(s, ra, hd, sc, o)
		if log_mm != null and carry_anchors.has(row):
			# The bundle on his forearms: the anchor of this pose, through the
			# same basis as the body.
			var cav: PackedVector3Array = carry_anchors[row]
			var ca: Vector3 = cav[ra - row].lerp(cav[rb - row], t)
			if nl >= _log_cap:
				_grow_logs(nl + 1)
			var j := nl * 12
			var rx := -hd.y * sc
			var rz := -hd.x * sc
			var fx := hd.x * sc
			var fz := -hd.y * sc
			_log_buf[j] = rx
			_log_buf[j + 1] = 0.0
			_log_buf[j + 2] = fx
			_log_buf[j + 3] = o.x + rx * ca.x + fx * ca.z
			_log_buf[j + 4] = 0.0
			_log_buf[j + 5] = sc
			_log_buf[j + 6] = 0.0
			_log_buf[j + 7] = o.y + sc * ca.y
			_log_buf[j + 8] = rz
			_log_buf[j + 9] = 0.0
			_log_buf[j + 10] = fz
			_log_buf[j + 11] = o.z + rz * ca.x + fz * ca.z
			nl += 1
		if book_mm != null and book_rows.has(row):
			# his basis (right, up, fwd) * scale, times the book's blended matrix
			var bk: PackedFloat32Array = book_rows[row]
			var b0 := (ra - row) * 12
			var b1 := (rb - row) * 12
			if nb >= _book_cap:
				_grow_books(nb + 1)
			var bj := nb * 12
			for ci in range(4):
				var bx := lerpf(bk[b0 + ci], bk[b1 + ci], t)
				var by := lerpf(bk[b0 + 4 + ci], bk[b1 + 4 + ci], t)
				var bz := lerpf(bk[b0 + 8 + ci], bk[b1 + 8 + ci], t)
				_book_buf[bj + ci] = (-hd.y * bx + hd.x * bz) * sc
				_book_buf[bj + 4 + ci] = by * sc
				_book_buf[bj + 8 + ci] = (-hd.x * bx - hd.y * bz) * sc
			_book_buf[bj + 3] += o.x
			_book_buf[bj + 7] += o.y
			_book_buf[bj + 11] += o.z
			nb += 1
		if cast_fx != null and cast_on and row == cast_row and not gh:
			# the cast clip: lightning rides the blended anchors of this pose
			var cb := (ra - row) * CastLightning.A_COUNT
			var cb2 := (rb - row) * CastLightning.A_COUNT
			var anc := PackedVector3Array()
			anc.resize(CastLightning.A_COUNT)
			for q in range(CastLightning.A_COUNT):
				anc[q] = cast_anch[cb + q].lerp(cast_anch[cb2 + q], t)
			# the lightning keeps the SPRITE's time (its twelve frames), not the clip's
			var fpos := float(f) + age
			if forced != null or u.has("model_phase"):
				fpos = unwarp(use[6], ph) * float(CAST_SPRITE_FRAMES - 1)
			cast_fx.add_caster(s.get_instance_id(), fpos, anc, o, hd, sc)
			ncast += 1
		if flame_mm != null:
			# One tongue per hand, standing on the hand's blended anchor: the
			# base a third of a flame below it so the fire wraps the fist.
			for hi in range(hand_anchor.size()):
				var ha: PackedVector3Array = hand_anchor[hi]
				var hp: Vector3 = ha[ra].lerp(ha[rb], t)
				if nf >= _flame_cap:
					_grow_flames(nf + 1)
				var j := nf * FLAME_STRIDE
				var fw := hand_size.x * sc
				var fh := hand_size.y * sc
				var fh0 := fh                    # the walking flame's height: its base wraps the fist
				if String((use[6] as Dictionary).get("clip", "")) == "pray":
					fw *= hand_pray.x
					fh *= hand_pray.y
				_flame_buf[j] = fw
				_flame_buf[j + 1] = 0.0
				_flame_buf[j + 2] = 0.0
				_flame_buf[j + 3] = o.x + (-hd.y * sc) * hp.x + (hd.x * sc) * hp.z
				_flame_buf[j + 4] = 0.0
				_flame_buf[j + 5] = fh
				_flame_buf[j + 6] = 0.0
				# the quad stands on its base (fire_tongue.gdshader), so the base is held
				# where the walking flame's is (a third of IT below the hand): a taller
				# pray flame grows up from the fist instead of hanging below it
				_flame_buf[j + 7] = o.y + sc * hp.y - fh0 * 0.3
				_flame_buf[j + 8] = 0.0
				_flame_buf[j + 9] = 0.0
				_flame_buf[j + 10] = 1.0
				_flame_buf[j + 11] = o.z + (-hd.x * sc) * hp.x + (-hd.y * sc) * hp.z
				# custom: seed (per person and hand), height gate 0, spare, strength 1
				_flame_buf[j + 12] = float((s.get_instance_id() % 997) * 2 + hi) * 1.37
				_flame_buf[j + 13] = 0.0
				_flame_buf[j + 14] = 0.0
				_flame_buf[j + 15] = 1.0
				nf += 1
		if not gh:
			n += 1
	# People who left the list (died, retired, hidden) take their state with
	# them; checked once a second, not per frame.
	if _stamp % 60 == 0:
		for k in _st.keys():
			if _stamp - int(_st[k][S_SEEN]) > 60:
				_st.erase(k)
				_flinch.erase(k)
				_ko.erase(k)
				var hs = _hidden.get(k)
				if hs != null and is_instance_valid(hs):
					(hs as UnitSpriteScene).set_art_hidden(false)
				_hidden.erase(k)
	drawn = n + ng
	RenderingServer.multimesh_set_buffer(mm.get_rid(), _buf)
	mm.visible_instance_count = n
	ghosts_drawn = ng
	if ghost_mm != null:
		if ng > 0:
			RenderingServer.multimesh_set_buffer(ghost_mm.get_rid(), _gbuf)
			ghost_mat.set_shader_parameter("ghost_style", int(GHOST_STYLE.get(ghost_look, 0)))
			ghost_mat.set_shader_parameter("time_s", float(Time.get_ticks_msec() % 3600000) / 1000.0)
		ghost_mm.visible_instance_count = ng
	logs_drawn = nl
	if measure_cam != null and _stamp % MEASURE_EVERY == 0 and not _meas.is_empty():
		_measure_flush()
	if log_mm != null:
		if nl > 0:
			RenderingServer.multimesh_set_buffer(log_mm.get_rid(), _log_buf)
		log_mm.visible_instance_count = nl
	books_drawn = nb
	if book_mm != null:
		if nb > 0:
			RenderingServer.multimesh_set_buffer(book_mm.get_rid(), _book_buf)
		book_mm.visible_instance_count = nb
	cast_casters = ncast
	if cast_fx != null:
		cast_fx.finish()
	flames_drawn = nf
	if flame_mm != null:
		if nf > 0:
			RenderingServer.multimesh_set_buffer(flame_mm.get_rid(), _flame_buf)
		flame_mm.visible_instance_count = nf
		flame_mat.set_shader_parameter("time_s", float(Time.get_ticks_msec() % 3600000) / 1000.0)
	_push_frame()


# BENCH ONLY (`--stress-units`, Main._stress_units; docs/ascension/README.md
# "Budgets" > "People (VAT)"): fill this renderer with one instance per anchor
# node, no sim person behind any of them. Even anchors RUN, odd ones FIGHT
# (the unit's "slash", else "punch"); each has its own heading, tribe and phase,
# and the clock is the WALL clock, so the crowd animates while --bench-frozen
# holds the sim (Engine.time_scale 0). Same instance layout, material and
# per-frame curvature push as update(), so the GPU sees what a real crowd costs.
var stress := false
var stress_anchors: Array = []     # Node3D, placed like a building (anchor refresh keeps them seated)
var stress_offsets := PackedVector3Array()   # per anchor, world units within its cell
var stress_height := 1.0           # the sprite's world height a person is scaled from
var stress_carry := false          # --stress-carry: every stress person runs the carry_run clip WITH his bundle (bench of the carried wood)


func stress_clip_names() -> Array:
	var fight := "slash" if clips.has("slash") else "punch"
	if stress_carry and clips.has("carry_run"):
		return ["carry_run", "carry_run"]
	return ["run", fight]


func stress_update(t_s: float) -> void:
	if not loaded:
		return
	var names := stress_clip_names()
	var specs := []
	for nm in names:
		var c = clips.get(nm, clips.get("stand"))
		specs.append([int(c["row"]), int(c["frames"]), bool(c.get("loop", true)),
			maxf(0.5, float(c.get("fps", 12.0)))])
	var n := 0
	var nl := 0
	var sc := stress_height * screen_match
	for i in range(stress_anchors.size()):
		var a = stress_anchors[i]
		if a == null or not is_instance_valid(a) or not (a as Node3D).visible:
			continue                 # outside the view's drawn region, as a real person would be
		var sp: Array = specs[i % 2]
		var row: int = sp[0]
		var fr: int = sp[1]
		var loop: bool = sp[2]
		var ph := fposmod(t_s * float(sp[3]) / float(fr) + float(i) * 0.618034, 1.0)
		var x := ph * float(fr if loop else fr - 1)
		var ra := int(x)
		var t := x - float(ra)
		var rb: int
		if loop:
			ra = posmod(ra, fr)
			rb = row + (ra + 1) % fr
		else:
			ra = clampi(ra, 0, fr - 1)
			rb = row + mini(ra + 1, fr - 1)
		ra += row
		var ang := float(i) * 2.399963
		var hd := Vector2(cos(ang), sin(ang))
		var o: Vector3 = (a as Node3D).position + (stress_offsets[i] if i < stress_offsets.size() else Vector3.ZERO)
		if n >= _cap:
			_grow(n + 1)
		var j := n * STRIDE
		_buf[j] = -hd.y * sc
		_buf[j + 1] = 0.0
		_buf[j + 2] = hd.x * sc
		_buf[j + 3] = o.x
		_buf[j + 4] = 0.0
		_buf[j + 5] = sc
		_buf[j + 6] = 0.0
		_buf[j + 7] = o.y
		_buf[j + 8] = -hd.x * sc
		_buf[j + 9] = 0.0
		_buf[j + 10] = -hd.y * sc
		_buf[j + 11] = o.z
		_buf[j + 12] = float(ra)
		_buf[j + 13] = float(rb)
		_buf[j + 14] = t
		_buf[j + 15] = float(i % 4)
		if stress_carry and log_mm != null and carry_anchors.has(row):
			var cav: PackedVector3Array = carry_anchors[row]
			var ca: Vector3 = cav[ra - row].lerp(cav[rb - row], t)
			if nl >= _log_cap:
				_grow_logs(nl + 1)
			var q := nl * 12
			var fx := hd.x * sc
			var fz := -hd.y * sc
			_log_buf[q] = -hd.y * sc
			_log_buf[q + 1] = 0.0
			_log_buf[q + 2] = fx
			_log_buf[q + 3] = o.x + (-hd.y * sc) * ca.x + fx * ca.z
			_log_buf[q + 4] = 0.0
			_log_buf[q + 5] = sc
			_log_buf[q + 6] = 0.0
			_log_buf[q + 7] = o.y + sc * ca.y
			_log_buf[q + 8] = -hd.x * sc
			_log_buf[q + 9] = 0.0
			_log_buf[q + 10] = fz
			_log_buf[q + 11] = o.z + (-hd.x * sc) * ca.x + fz * ca.z
			nl += 1
		n += 1
	drawn = n
	RenderingServer.multimesh_set_buffer(mm.get_rid(), _buf)
	mm.visible_instance_count = n
	if log_mm != null:
		logs_drawn = nl
		if nl > 0:
			RenderingServer.multimesh_set_buffer(log_mm.get_rid(), _log_buf)
		log_mm.visible_instance_count = nl
	_push_frame()


# FIREBALL FLINCH (OURS, Settings.fireball_flinch): play the flinch bank's clip
# once on this person's model. Returns false (and does nothing) when he is not
# drawn as a model right now - a sprite fallback, a unit this renderer does
# not own, or a table with no flinch clip. Renderer-side only.
const FLINCH_BANK := 14
var _flinch := {}                  # sprite instance id -> [start seconds, length seconds]


func start_flinch(u: Dictionary) -> bool:
	var node = u.get("node")
	if not loaded or node == null or not (node is UnitSpriteScene) or not is_instance_valid(node):
		return false
	if not owns(u):
		return false
	var s := node as UnitSpriteScene
	var id := s.get_instance_id()
	if not _hidden.has(id) or not s.art_hidden:
		return false                 # drawn as a sprite: nothing to flinch
	var fsp = _lut_bank.get(FLINCH_BANK)
	if fsp == null:
		return false
	var c: Dictionary = clips.get(String((fsp[6] as Dictionary).get("clip", "")), {})
	var fps := maxf(0.5, float(c.get("fps", 8.0)))
	var len_s := clampf(float(fsp[1]) / fps, 0.3, 3.0)
	_flinch[id] = [Time.get_ticks_msec() * 0.001, len_s]
	return true


# A person's sprite is leaving the drawn list but its node lives on — a death
# hands it to the SOUL (Main._person_died), which plays FALL, LAY and the rise
# on that very sprite. Give the art back NOW: the once-a-second sweep above
# left the corpse and soul invisible for one to two seconds, and the body
# "appeared on the ground" late.
func forget(node) -> void:
	if node == null or not is_instance_valid(node) or not (node is UnitSpriteScene):
		return
	var id: int = node.get_instance_id()
	_st.erase(id)
	_flinch.erase(id)
	_ko.erase(id)
	_hidden.erase(id)
	(node as UnitSpriteScene).set_art_hidden(false)


# --unit-model-log keeps each person's last VAT rows (S_ROWS) for its lines.
var _keep_rows := false


# The camera frame the model shaders curve by (Main._refresh_flat_anchor pushes
# the same numbers into ModelLoader's materials).
func _push_frame() -> void:
	var mf := GlobeMesh.curve_fwd
	mat.set_shader_parameter("curve_k", GlobeMesh.curve_k if GlobeMesh.flat else 0.0)
	mat.set_shader_parameter("curve_focus", Vector2(GlobeMesh.origin.x, -GlobeMesh.origin.y))
	mat.set_shader_parameter("curve_right_w", Vector2(mf.y, mf.x))
	mat.set_shader_parameter("curve_fwd_w", Vector2(mf.x, -mf.y))
	mat.set_shader_parameter("curve_sinp", GlobeMesh.curve_sinp)
	mat.set_shader_parameter("curve_cosp", GlobeMesh.curve_cosp)
	if _hull_tribe != null:
		for nm in [&"curve_k", &"curve_focus", &"curve_right_w", &"curve_fwd_w",
				&"curve_sinp", &"curve_cosp"]:
			var v = mat.get_shader_parameter(nm)
			for hm in _hulls:
				hm.set_shader_parameter(nm, v)
	if ghost_mat != null and ghosts_drawn > 0:
		# the ghost twin follows whatever variant AscShade / VfxLights put mat on
		if mat.shader != _ghost_src:
			_ghost_src = mat.shader
			ghost_mat.shader = ghost_variant(mat.shader)
			ghost_mat.set_shader_parameter("ghost_alpha", GHOST_ALPHA)
		for nm in [&"curve_k", &"curve_focus", &"curve_right_w", &"curve_fwd_w",
				&"curve_sinp", &"curve_cosp"]:
			ghost_mat.set_shader_parameter(nm, mat.get_shader_parameter(nm))


# --- HIGH-VISIBILITY OUTLINE (OURS, Settings.unit_outline) ------------------------
# Inverted-hull materials chained off `mat` with next_pass, widest first: one
# tribe-colour hull per layer of UnitSprite.OUTLINE_STYLE (width and opacity are
# tuned there, nowhere else), then the dark edge hull if the style has one.
# They share the body's MultiMesh, so no instance data is written twice; only
# the six curvature uniforms are mirrored per frame, and only while on. Off
# frees them and `mat` is exactly what it was.
var _hull_tribe: ShaderMaterial = null      # the first (widest) colour hull
var _hulls: Array[ShaderMaterial] = []      # every hull of the chain, in order


static func hull_variant(dark: bool) -> Shader:
	var code := SHADER.code
	var head := "shader_type spatial;"
	var at := code.find(head) + head.length()
	var inject := "\n#define UNIT_HULL" + ("\n#define UNIT_HULL_DARK" if dark else "")
	var out := Shader.new()
	out.code = code.substr(0, at) + inject + code.substr(at)
	return out


func set_outline(on: bool) -> void:
	if not loaded or mat == null:
		return
	if not on:
		if _hull_tribe != null:
			mat.next_pass = null
			_hull_tribe = null
			_hulls.clear()
		return
	if _hull_tribe != null:
		return
	var cols := PackedVector3Array()
	for t in 4:
		var l: Color = UnitSpriteScene.outline_srgb(t).srgb_to_linear()
		cols.append(Vector3(l.r, l.g, l.b))
	var st: Dictionary = UnitSpriteScene.outline_style()
	var layers: Array = (st["layers"] as Array).duplicate()
	layers.sort_custom(func(p, q): return p[0] > q[0])   # widest first
	var prio := 1
	for l in layers:
		var m := ShaderMaterial.new()
		m.shader = hull_variant(false)
		m.set_shader_parameter("hull_col", cols)
		m.set_shader_parameter("hull_px", float(l[0]))
		m.set_shader_parameter("hull_alpha", float(l[1]))
		m.render_priority = prio
		prio += 1
		_hulls.append(m)
	var dk: Array = st["dark"]
	if float(dk[0]) > 0.0:
		var m := ShaderMaterial.new()
		m.shader = hull_variant(true)
		m.set_shader_parameter("hull_px", float(dk[0]))
		m.set_shader_parameter("hull_alpha", float(dk[1]))
		m.render_priority = prio
		_hulls.append(m)
	for m in _hulls:
		for nm in [&"vat_pos", &"vat_nrm"]:
			m.set_shader_parameter(nm, mat.get_shader_parameter(nm))
	# painted after every body (priority is the first sort key), widest first
	for i in range(_hulls.size() - 1):
		_hulls[i].next_pass = _hulls[i + 1]
	_hull_tribe = _hulls[0]
	mat.next_pass = _hull_tribe
	_push_frame()


func outline_on() -> bool:
	return _hull_tribe != null


# Off: every hidden sprite gets its art back and nothing is drawn. The
# MultiMesh stays (re-enabling is free); free() takes the node itself.
func release() -> void:
	if stress:
		return                       # a bench crowd is not the look key's to switch off
	for id in _hidden:
		var s = _hidden[id]
		if is_instance_valid(s):
			(s as UnitSpriteScene).set_art_hidden(false)
	_hidden.clear()
	_st.clear()
	drawn = 0
	logs_drawn = 0
	if mm != null:
		mm.visible_instance_count = 0
	ghosts_drawn = 0
	if ghost_mm != null:
		ghost_mm.visible_instance_count = 0
	if log_mm != null:
		log_mm.visible_instance_count = 0
	flames_drawn = 0
	if flame_mm != null:
		flame_mm.visible_instance_count = 0
	books_drawn = 0
	if book_mm != null:
		book_mm.visible_instance_count = 0
	if cast_fx != null:
		cast_fx.begin()
		cast_fx.finish()
	cast_casters = 0


var _used := {}


func _used_rect(t: Texture2D) -> Rect2:
	var k := t.get_rid()
	if _used.has(k):
		return _used[k]
	var img := t.get_image()
	var r := Rect2(Vector2.ZERO, t.get_size())
	if img != null and not img.is_empty():
		r = Rect2(img.get_used_rect())
	_used[k] = r
	return r


static func _screen_box(pts: Array, cam: Camera3D) -> Rect2:
	var r := Rect2()
	var first := true
	for p in pts:
		var q: Vector2 = cam.unproject_position(p)
		if first:
			r = Rect2(q, Vector2.ZERO)
			first = false
		else:
			r = r.expand(q)
	return r


func _measure_one(s: UnitSpriteScene, row: int, hd: Vector2, sc: float, o: Vector3) -> void:
	var cam := measure_cam
	var cx := cam.global_transform.basis.x
	var cy := cam.global_transform.basis.y
	var spts: Array = []
	for i in range(s._pool.size()):
		var sp: Sprite3D = s._pool[i]
		if not sp.visible or s._half[i] or sp.texture == null:
			continue
		# The OPAQUE part of the sprite (its used rect), not its padded quad.
		var tsz := sp.texture.get_size()
		var ur: Rect2 = _used_rect(sp.texture)
		var px := sp.pixel_size
		# Quad centre (offset is in texels; y up), then texel rect -> world.
		var c := sp.global_position + cx * sp.offset.x * px + cy * sp.offset.y * px
		var x0 := ur.position.x - tsz.x * 0.5
		var x1 := ur.end.x - tsz.x * 0.5
		if sp.flip_h:
			var t0 := -x1
			x1 = -x0
			x0 = t0
		var y0 := tsz.y * 0.5 - ur.end.y
		var y1 := tsz.y * 0.5 - ur.position.y
		for xx in [x0, x1]:
			for yy in [y0, y1]:
				spts.append(c + cx * xx * px + cy * yy * px)
	if spts.is_empty():
		return
	var right := Vector3(-hd.y, 0, -hd.x) * sc
	var fwd := Vector3(hd.x, 0, -hd.y) * sc
	# The pose's own VERTICES, not its AABB's eight corners: a box seen from
	# ~20 deg above projects its horizontal depth into screen height (arms out,
	# a stride), which read the model ~15-25% taller than his silhouette and
	# set SCREEN_MATCH that much too big ("the new brave models are too big").
	var mpts: Array = []
	for x in range(_pimg.get_width()):
		var c := _pimg.get_pixel(x, row)
		mpts.append(o + right * c.r + Vector3.UP * sc * c.g + fwd * c.b)
	var sr := _screen_box(spts, cam)
	var mr := _screen_box(mpts, cam)
	_meas.append([sr.size.y, mr.size.y, sr.get_area(), mr.get_area(), s.bank])


func _measure_flush() -> void:
	var hs: Array = []
	var as_: Array = []
	var sh: Array = []
	var mh: Array = []
	var measured := _meas.duplicate()
	for m in _meas:
		if float(m[0]) > 0.5:
			hs.append(float(m[1]) / float(m[0]))
			as_.append(float(m[3]) / maxf(float(m[2]), 1e-3))
			sh.append(float(m[0]))
			mh.append(float(m[1]))
	_meas.clear()
	if hs.is_empty():
		return
	hs.sort()
	as_.sort()
	sh.sort()
	mh.sort()
	var k := hs.size() / 2
	print("UNIT_SIZE unit=%s n=%d sprite_h_px=%.1f model_h_px=%.1f h_ratio=%.3f area_ratio=%.3f h_ratio_p10=%.3f p90=%.3f"
		% [unit, hs.size(), sh[k], mh[k], hs[k], as_[k], hs[hs.size() / 10], hs[hs.size() * 9 / 10]])
	# Upright poses only (walk bank 5, stand bank 6): the scale is matched on
	# these, because a kneeling or praying pose does not share the sprite's
	# proportions (the sprite's pray art stands taller than the model's kneel),
	# and a scene full of worshippers otherwise drags the median ~30% low.
	var up: Array = []
	for m in measured:
		if upright_banks.has(int(m[4])) and float(m[0]) > 0.5:
			up.append(float(m[1]) / float(m[0]))
	if not up.is_empty():
		up.sort()
		print("UNIT_SIZE_UPRIGHT unit=%s n=%d h_ratio=%.3f p10=%.3f p90=%.3f"
			% [unit, up.size(), up[up.size() / 2], up[up.size() / 10], up[up.size() * 9 / 10]])
