extends Control
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# The debug menu — OURS. Options (the engine's menu 13, ui/OptionsModel.gd)
# no longer carries a button for it: the menu opens from the key chord
# Ctrl+` (Main.is_debug_chord) on the title and in-game alike, or at launch with
# `--dev` / `--debug-menu` (harness shots). ESC closes it.
#
# THERE IS NO DEBUG MENU IN THE ORIGINAL, so its look is a styling choice, not a
# decode: it is dressed as the game's own in-game menus (PauseMenu's menus 16
# and 13, docs/formats/menu-system.md §5 and §12) by REUSING their drawing rules
# through ui/MenuStyle.gd and PauseMenu's pinned statics —
#   * no panel, no backdrop: centred text on the world, the real bitmap font
#     (in-game font 9, data/f00t9, via ui/BitmapFont.gd) in the level's palette;
#   * the engine's fade-in, the normal font at 2/3 alpha and the highlighted
#     item (keyboard selection, or the pointer in mouse mode) at full alpha;
#   * one centred line per setting, menu 13's "Name : <Value>" shape; a toggle
#     is On/Off, a list setting (Level, Resolution) cycles — left click or
#     Right/Enter for the next value, right click or Left for the previous;
#   * the curvature setting is the in-game slider (igmslidr.spr, bar at alpha
#     170), driven the engine's way: drag the knob, click the bar to step 1/16,
#     Left/Right step 1/16 (OptionsModel.step_value);
#   * Up/Down + Enter move through the items like every engine menu.
# Rows are placed as fractions of the screen height (design y of 480), the way
# the engine places menu items, and the glyph scale is PauseMenu's (UI scale,
# never below 1:1), so it reads the same at 640x480, 720p and 1080p.
#
# The same tools are ALSO the Debug tab of the Ascension page (ESC menu, Ascension
# edition; ui/OptionsModel.gd ASC_DEBUG): that tab shows this menu's rows and
# drives THIS instance through activate_id / item_text_id, so a row changes the
# same state and fires the same signals either way. This standalone menu stays
# because the Faithful edition and the title have no Ascension page. A release
# build hides the tab (OptionsModel.SHOW_DEBUG_TAB, docs/release/README.md).
#
# It exists because F3 is not reachable on the playtester's Mac (macOS claims the
# function-key row for system actions unless you hold Fn, and the game never
# sees the key). Anything diagnostic that used to need a keystroke belongs
# here instead — a menu works on every keyboard and is discoverable.
#
# It also owns the RESOLUTION, which is a first-class debugging control in
# this project rather than a comfort setting: the camera's VCONFIG mode is
# chosen by window height, and each mode has its own focal length, curvature
# and terrain region (see docs/rendering.md). Comparing against original
# footage means matching its resolution, so switching modes has to be one
# click, not an app restart with an env var.

signal debug_hud_toggled(on: bool)
signal region_debug_toggled(on: bool)
signal all_spells_toggled(on: bool)
signal all_buildings_toggled(on: bool)
signal instant_build_toggled(on: bool)
signal unlimited_mana_toggled(on: bool)
signal unlimited_range_toggled(on: bool)
signal spell_area_toggled(on: bool)
# OURS: show Ascension's second spell page (the custom spells), hidden by default.
signal ascension_spells_toggled(on: bool)
signal curve_scale_changed(scale: float)
# TESTING ONLY: play any level in gamedata/ straight away (Main._play_level).
signal level_chosen(res: String)
# OURS: win the level being played, so a stuck one can be skipped
# (Main.debug_win_level).
signal win_level_asked
# OURS: the Faithful / Ascension look row. Carries the look the row asks for;
# Main applies it live (Main._set_look) and persists it.
signal look_chosen(name: String)
# One look key set from its own row (Main._set_look_key): the overview build.
signal look_key_chosen(key: String, value: String)

const LevelHeader = preload("res://sim/LevelHeader.gd")
const LevelSets = preload("res://sim/LevelSets.gd")
const PM = preload("res://ui/PauseMenu.gd")
const WindowRes = preload("res://ui/WindowRes.gd")
const OM = preload("res://ui/OptionsModel.gd")
const MenuStyle = preload("res://ui/MenuStyle.gd")

# Width x height, and the VCONFIG camera mode each one selects. The label
# spells the mode out so the connection is visible while flipping through.
const RESOLUTIONS := [
	{"size": Vector2i(640, 480), "note": "mode 0"},
	{"size": Vector2i(800, 600), "note": "mode 1"},
	{"size": Vector2i(1024, 768), "note": "mode 2"},
	{"size": Vector2i(1280, 720), "note": "mode 2"},
	{"size": Vector2i(1280, 1024), "note": "mode 3"},
	{"size": Vector2i(1920, 1080), "note": "mode 3"},
]

# Curvature runs 0..2x over the slider's 0..0x10000 (1.0, faithful, mid-bar).
const CURVE_MAX := 2.0
const CURVE_FAITHFUL_V := 0x8000
# The longest level line before it is cut: the font is ~16 art px a glyph and
# the screen is 640 design units across.
const LEVEL_TEXT_MAX := 24

# Row layout in the engine's 640x480 design space: (y << 16) / 480 of the screen
# height, like OptionsModel.options_rows. 30 is the font's own height.
# The backdrop wash's strength at full fade (OURS, see _draw).
const DIM_ALPHA := 0.45
const DESIGN_H := 480
const ROW_STEP := 28        # the short toggles pair up two to a row (PAIR_DX) so the list clears Back
# A paired toggle sits PAIR_DX design units left or right of the centre column.
const PAIR_DX := 150
const Y_TITLE := 14
const Y_FIRST := 54
const Y_BACK := 0xf2aa * DESIGN_H / 0x10000     # menu 13's Back row, bottom centre

# item kinds: label (title, caption), toggle, cycle, slider, button
var settings = null                    # Main's Settings, for glyph scale / palette
var in_level := true                   # false on the title: no level there to win
var _doc := {}
var _fe := {}
var _items: Array = []
var _selected := -1
var _hover := -1
var _mouse_mode := false
var _fade := 0.0
var _boxes: Array = []                 # per item: Rect2 in screen px
var _pointer := Vector2(-1, -1)
var _grab := -1                        # the slider whose knob is held
var _sart := {}
var _sart_key := ""

# The settings themselves.
var _hud_on := false
var _region_on := false
var _spells_on := false
var _buildings_on := false
var _instant_on := false
var _mana_on := false
var _area_on := false   # outline each live area spell's decoded disc on the ground
var _range_on := false
var _custom_on := false   # Ascension spells: the second spell page and its page-turn tile
var _stretch := true
var _fullscreen := false
var _curve_v := CURVE_FAITHFUL_V
var _res_i := -1                       # RESOLUTIONS index, -1 = none of them
var _res_actual := Vector2i.ZERO       # the window's own size when _res_i is -1
var _level_i := 0
var _level_res: Array = []             # res:// path per level entry
var _level_label: Array = []
var _reconvert_note := ""             # the Re-run conversion button's answer


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# Visible: it takes the pointer so the world underneath does not act on it.
	mouse_filter = Control.MOUSE_FILTER_STOP
	# Above the game UI and the debug HUD, and it must keep taking input
	# while the rest of the game is paused-ish.
	process_mode = Node.PROCESS_MODE_ALWAYS
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_doc = PM.load_menus()
	_fe = OM.load_json(OM.FE_PATH)
	_fill_levels()
	_build_items()
	hide()
	_sync_resolution_to_window()


# TESTING ONLY items marked below. Each item is {"id": action name, "kind":
# ..., "text": its label, "y": design row}. The id is what activate() acts on.
func _build_items() -> void:
	_items.clear()
	var y := Y_FIRST
	_items.append({"id": "title", "kind": "label", "text": "Debug", "y": Y_TITLE})
	# OURS: the whole look in one row - Faithful (the original's) or Ascension
	# (ours, the player's own settings). A cycler: any activation flips it.
	_items.append({"id": "look", "kind": "cycle", "text": "Look", "y": y})
	y += ROW_STEP
	# OURS: which build's planet overview (Settings.overview_build, a look key):
	# D3DPopTB's (the reference) or popTB's software globe, for the A/B.
	_items.append({"id": "overview", "kind": "cycle", "text": "Overview", "y": y})
	y += ROW_STEP
	# Short toggles come two to a row (the list would not clear Back otherwise):
	# [left id, left text, right id, right text]. "" = a single, centred item.
	for r in [
			["hud", "Show stats", "region", "Region border"],
			# TESTING ONLY. A level's spells and buildings come from its .hdr masks
			# (decoded — docs/formats/level-hdr-masks.md); these offer every id in
			# the tables instead, so the panel's pages can be exercised without
			# hunting for a level that grants the one you want. All spells also
			# makes them castable (charges); All buildings only shows the tiles.
			["spells", "All spells", "buildings", "All buildings"],
			# TESTING ONLY. Every owned spell's charges topped to its cap and the
			# pool held full each game turn, so a spell can be cast again at once.
			# The player's casts skip the range test (_in_cast_range).
			# TESTING ONLY. Spell areas: each live area spell's decoded discs drawn on
			# the ground (Main._draw_spell_areas), to check a look lines up with the sim.
			["mana", "Unlimited mana", "area", "Spell areas"],
			["range", "Unlimited range", "", ""],
			# TESTING ONLY. A plan the player places finishes at once and free
			# (Main._debug_instant_finish).
			# OURS (tester build): Re-run conversion forgets the converted game
			# data so the next launch runs the first-run Setup again
			# (DataMount.rerun_conversion); a button, paired to save a row.
			["instant", "Instant build", "@button", "Re-run conversion"],
			# OURS: Ascension's second spell page, hidden by default (Main.set_debug_ascension_spells).
			["custom", "Ascension spells", "", ""]]:
		if String(r[2]) == "@button":
			_items.append({"id": r[0], "kind": "toggle", "text": r[1], "y": y, "x": -PAIR_DX})
			_items.append({"id": "reconvert", "kind": "button", "text": r[3], "y": y, "x": PAIR_DX})
		elif String(r[2]) == "":
			_items.append({"id": r[0], "kind": "toggle", "text": r[1], "y": y})
		else:
			_items.append({"id": r[0], "kind": "toggle", "text": r[1], "y": y, "x": -PAIR_DX})
			_items.append({"id": r[2], "kind": "toggle", "text": r[3], "y": y, "x": PAIR_DX})
		y += ROW_STEP
	# TESTING ONLY. Jump straight into any level. It runs on the level's OWN
	# .hdr masks, like `--level 20NN`, not on a campaign's accumulated ones,
	# and Restart Level replays it; New Game on the title goes back to the
	# campaign.
	_items.append({"id": "level", "kind": "cycle", "text": "Level", "y": y})
	y += ROW_STEP
	_items.append({"id": "res", "kind": "cycle", "text": "Resolution", "y": y})
	y += ROW_STEP
	# Render at the chosen resolution and SCALE the result to the window,
	# instead of shrinking the window to it. This is what makes a 640x480
	# pick usable on a big display — chunky pixels filling the screen rather
	# than a small image in a sea of black.
	_items.append({"id": "stretch", "kind": "toggle", "text": "Stretch", "y": y, "x": -PAIR_DX})
	_items.append({"id": "fullscreen", "kind": "toggle", "text": "Fullscreen", "y": y, "x": PAIR_DX})
	y += ROW_STEP
	# Curvature is the one camera constant worth sweeping by hand: it is
	# decoded (K/2^22) but comparing the arc against footage is still the
	# quickest sanity check, and 1.0 is the faithful value.
	_items.append({"id": "curve_caption", "kind": "label", "text": "", "y": y})
	y += ROW_STEP
	_items.append({"id": "curve", "kind": "slider", "text": "World curvature", "y": y})
	y += ROW_STEP + 6
	if in_level:
		_items.append({"id": "play", "kind": "button", "text": "Play level", "y": y, "x": -PAIR_DX})
		_items.append({"id": "win", "kind": "button", "text": "Win this level", "y": y, "x": PAIR_DX})
	else:
		_items.append({"id": "play", "kind": "button", "text": "Play level", "y": y})
	_items.append({"id": "back", "kind": "button", "text": "Back", "y": Y_BACK})
	_select_first()


func _fill_levels() -> void:
	_level_res.clear()
	_level_label.clear()
	var names: Array = []
	var dir := DirAccess.open("res://gamedata")
	if dir == null:
		return
	for f in dir.get_files():
		if f.begins_with("levl") and f.ends_with(".dat"):
			names.append("res://gamedata/" + f)
	names.sort()
	# The maps BOTH sets ship are listed a second time as the Undiscovered
	# Worlds copy (its own header and scripts, LevelSets / level-sets.md); a
	# UW-only map in gamedata/ is already played from the UW set.
	var uw := DirAccess.open(LevelSets.UW_DIR)
	if uw != null:
		var extra: Array = []
		for f in uw.get_files():
			if f.begins_with("levl") and f.ends_with(".dat") \
					and names.has("res://gamedata/" + f) \
					and not LevelSets.is_uw("res://gamedata/" + f):
				extra.append(LevelSets.UW_DIR + f)
		extra.sort()
		names.append_array(extra)
	for f in names:
		var res: String = f
		var num: String = res.get_file().trim_prefix("levl").trim_suffix(".dat")
		var h = LevelHeader.new()
		var title := ""
		if h.load_header(LevelSets.header_path(res)):
			title = h.level_name
		var label := "levl" + num + (" UW" if LevelSets.is_uw(res) else "")
		if num.is_valid_int() and int(num) > 2000 and int(num) <= 2025:
			label = "Level %d" % (int(num) - 2000)
		# Campaign headers are named "Level N" themselves; say it once. The
		# bitmap font is ASCII-only, so the separator is a plain hyphen.
		if title != "" and title.strip_edges() != label:
			label += " - " + title
		if label.length() > LEVEL_TEXT_MAX:
			label = label.substr(0, LEVEL_TEXT_MAX - 3) + "..."
		_level_label.append(label)
		_level_res.append(res)


# The level being played, so the picker opens on it.
func select_level(res: String) -> void:
	var i := _level_res.find(res)
	if i >= 0:
		_level_i = i


func toggle() -> void:
	visible = not visible
	if visible:
		_sync_resolution_to_window()
		if is_inside_tree():
			_fullscreen = DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
		_select_first()
		_hover = -1
		_grab = -1
		_mouse_mode = false
		# Opens through the engine's fade-in (a harness shot skips it, as
		# PauseMenu's does, so one frame after opening is enough).
		var a := LaunchArgs.user_args()
		_fade = PM.FADE_FULL if "--shot" in a else 0.0
		queue_redraw()


# Reflect the ACTUAL window size on open, so the resolution line never claims a
# one the window is not at (the user can resize the window directly).
func _sync_resolution_to_window() -> void:
	if not is_inside_tree():   # freed by a level reload
		return
	var win := get_window()
	var sz := win.content_scale_size \
		if win.content_scale_mode == Window.CONTENT_SCALE_MODE_VIEWPORT \
			and win.content_scale_size.y > 0 \
		else DisplayServer.window_get_size()
	_res_actual = sz
	_res_i = -1
	for i in range(RESOLUTIONS.size()):
		if RESOLUTIONS[i]["size"] == sz:
			_res_i = i
			return


# Re-read what the window can change behind our back (fullscreen, size); the
# Ascension page's Debug tab (ui/OptionsModel.gd) calls it on entering the tab.
func sync_state() -> void:
	_sync_resolution_to_window()
	if is_inside_tree():
		_fullscreen = DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
	queue_redraw()


# ---- the Ascension page's Debug tab drives these (same state, same signals) ---

# The row's plain label ("Show stats"), for the tab's item.
func row_label(id: String) -> String:
	return String(_item(id).get("text", id))


func item_text_id(id: String) -> String:
	var it := _item(id)
	return item_text(it) if not it.is_empty() else id


func activate_id(id: String, action := 1) -> void:
	activate(_index_of(id), action)


func curve_value() -> int:
	return _curve_v


func set_curve_value(v: int) -> void:
	_set_curve_v(v)
	queue_redraw()


func set_hud_state(on: bool) -> void:
	_hud_on = on
	queue_redraw()


# ---- the model: what each item shows, and what activating it does ----------

func _item(id: String) -> Dictionary:
	for it in _items:
		if String(it["id"]) == id:
			return it
	return {}


func _index_of(id: String) -> int:
	for i in range(_items.size()):
		if String(_items[i]["id"]) == id:
			return i
	return -1


func curve_scale() -> float:
	return CURVE_MAX * float(_curve_v) / 0x10000


static func on_off(on: bool) -> String:
	return "On" if on else "Off"


static func resolution_text(i: int, actual: Vector2i) -> String:
	if i >= 0 and i < RESOLUTIONS.size():
		var s: Vector2i = RESOLUTIONS[i]["size"]
		return "%d x %d (%s)" % [s.x, s.y, RESOLUTIONS[i]["note"]]
	return "%d x %d (custom)" % [actual.x, actual.y]


# The look row's value: the active preset's name, capitalised ("Faithful" /
# "Ascension"). Ascension with no settings (a bare menu).
static func look_text(st) -> String:
	var n: String = str(st.look) if st != null else "ascension"
	return n.capitalize()


# The overview row's value: the build its overview follows.
static func overview_text(st) -> String:
	var b: String = str(st.overview_build) if st != null else "d3d"
	match b:
		"poptb": return "Software"
	return "Direct3D"


# menu 13's "%s : <%s>" (OptionsModel.value_text).
static func value_line(label: String, value: String) -> String:
	return "%s : <%s>" % [label, value]


func item_text(it: Dictionary) -> String:
	match String(it["id"]):
		"look": return value_line(it["text"], look_text(settings))
		"overview": return value_line(it["text"], overview_text(settings))
		"hud": return value_line(it["text"], on_off(_hud_on))
		"region": return value_line(it["text"], on_off(_region_on))
		"spells": return value_line(it["text"], on_off(_spells_on))
		"buildings": return value_line(it["text"], on_off(_buildings_on))
		"instant": return value_line(it["text"], on_off(_instant_on))
		"mana": return value_line(it["text"], on_off(_mana_on))
		"area": return value_line(it["text"], on_off(_area_on))
		"range": return value_line(it["text"], on_off(_range_on))
		"custom": return value_line(it["text"], on_off(_custom_on))
		"reconvert": return _reconvert_note if _reconvert_note != "" else String(it["text"])
		"stretch": return value_line(it["text"], on_off(_stretch))
		"fullscreen": return value_line(it["text"], on_off(_fullscreen))
		"level":
			return value_line(it["text"],
				_level_label[_level_i] if _level_i < _level_label.size() else "none")
		"res": return value_line(it["text"], resolution_text(_res_i, _res_actual))
		"curve_caption":
			return value_line(_item("curve")["text"], "%.2fx%s" % [curve_scale(),
				", faithful" if _curve_v == CURVE_FAITHFUL_V else ""])
	return String(it["text"])


static func selectable(it: Dictionary) -> bool:
	return String(it["kind"]) != "label"


# `action` is the engine's: 1 left click / Enter, 2 Right key, 3 Left key or
# right click. Toggles flip on any of them; a cycler goes forward on 1 and 2 and
# back on 3; a slider's keys step it; a button acts on 1 only.
func activate(i: int, action := 1) -> void:
	if i < 0 or i >= _items.size():
		return
	var id := String(_items[i]["id"])
	match id:
		"look":
			var cur: String = str(settings.look) if settings != null else "ascension"
			look_chosen.emit("ascension" if cur == "faithful" else "faithful")
		"overview":
			var ob: String = str(settings.overview_build) if settings != null else "d3d"
			var builds := ["d3d", "poptb"]
			var bi := maxi(0, builds.find(ob))
			look_key_chosen.emit("overview_build",
				builds[posmod(bi + (-1 if action == 3 else 1), builds.size())])
		"hud":
			_hud_on = not _hud_on
			debug_hud_toggled.emit(_hud_on)
		"region":
			_region_on = not _region_on
			region_debug_toggled.emit(_region_on)
		"spells":
			_spells_on = not _spells_on
			all_spells_toggled.emit(_spells_on)
		"buildings":
			_buildings_on = not _buildings_on
			all_buildings_toggled.emit(_buildings_on)
		"instant":
			_instant_on = not _instant_on
			instant_build_toggled.emit(_instant_on)
		"mana":
			_mana_on = not _mana_on
			unlimited_mana_toggled.emit(_mana_on)
		"area":
			_area_on = not _area_on
			spell_area_toggled.emit(_area_on)
		"range":
			_range_on = not _range_on
			unlimited_range_toggled.emit(_range_on)
		"custom":
			_custom_on = not _custom_on
			ascension_spells_toggled.emit(_custom_on)
		"stretch":
			_stretch = not _stretch
			if _res_i >= 0:
				_apply_resolution(RESOLUTIONS[_res_i]["size"])
		"fullscreen":
			_on_fullscreen_toggled(not _fullscreen)
		"level":
			if not _level_res.is_empty():
				_level_i = posmod(_level_i + (-1 if action == 3 else 1), _level_res.size())
		"res":
			var n := RESOLUTIONS.size()
			# From "none of them", forward lands on the first and back the last.
			_res_i = posmod(_res_i + (-1 if action == 3 else 1), n)
			_apply_resolution(RESOLUTIONS[_res_i]["size"])
		"curve":
			if action == 2 or action == 3:
				_set_curve_v(OM.step_value(_curve_v, action == 2))
		"play":
			if action == 1 and _level_i >= 0 and _level_i < _level_res.size():
				level_chosen.emit(_level_res[_level_i])
		"win":
			if action == 1:
				win_level_asked.emit()
		"reconvert":
			if action == 1:
				var dm := get_node_or_null("/root/DataMount")
				if dm != null:
					_reconvert_note = "Cleared: restart" if dm.rerun_conversion() else "Nothing to clear"
		"back":
			if action == 1:
				toggle()
	queue_redraw()


func _set_curve_v(v: int) -> void:
	v = clampi(v, 0, 0x10000)
	if v == _curve_v:
		return
	_curve_v = v
	curve_scale_changed.emit(curve_scale())


# ---- input: the engine menus' keys and mouse -------------------------------

func _select_first() -> void:
	_selected = -1
	for i in range(_items.size()):
		if selectable(_items[i]):
			_selected = i
			break


# 0x48/0x50: walk to the previous/next selectable item, wrapping, and leave
# mouse mode.
func _step_selection(dir: int) -> void:
	_mouse_mode = false
	if _items.is_empty():
		return
	var i := _selected if _selected >= 0 else 0
	for _n in range(_items.size()):
		i = posmod(i + dir, _items.size())
		if selectable(_items[i]):
			_selected = i
			break
	queue_redraw()


func _update_hover(p: Vector2) -> void:
	var h := -1
	for i in range(mini(_boxes.size(), _items.size())):
		if selectable(_items[i]) and PM.box_hit(_boxes[i], p):
			h = i
	if h != _hover:
		_hover = h
		queue_redraw()


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventKey:
		# Only the menu's own keys are taken: ESC is left to whoever opened us
		# (Main / PauseMenu / Title close it) and F3 still reaches Main.
		if event.pressed and event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_UP,
				KEY_DOWN, KEY_LEFT, KEY_RIGHT]:
			match event.keycode:
				KEY_ENTER, KEY_KP_ENTER:
					_mouse_mode = false
					if _selected >= 0:
						activate(_selected, 1)
				KEY_UP:
					_step_selection(-1)
				KEY_DOWN:
					_step_selection(1)
				KEY_RIGHT, KEY_LEFT:
					_mouse_mode = false
					if _selected >= 0:
						activate(_selected, 2 if event.keycode == KEY_RIGHT else 3)
			queue_redraw()
			_handled()
	elif event is InputEventMouseMotion:
		_mouse_mode = true
		_pointer = event.position
		if _grab >= 0:
			_drag(_grab)
		_update_hover(event.position)
		queue_redraw()
		_handled()
	elif event is InputEventMouseButton:
		_pointer = event.position
		_update_hover(event.position)
		if not event.pressed:
			_grab = -1
		elif event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			_mouse_mode = true
			if _hover >= 0:
				# Left button is action 1, right is action 3 (FUN_0045ae30).
				if String(_items[_hover]["kind"]) == "slider":
					_press_slider(_hover)
				else:
					_selected = _hover
					activate(_hover, 1 if event.button_index == MOUSE_BUTTON_LEFT else 3)
		queue_redraw()
		_handled()


# An activation (a LEVEL pick) can take the menu out of the tree before
# _input returns, and get_viewport() is then null.
func _handled() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()


func _knob_w() -> int:
	return MenuStyle.knob_w(_sart) if not _sart.is_empty() else 0


func _bar_art_px(i: int) -> int:
	var bar: Rect2 = _boxes[i] if i < _boxes.size() else Rect2()
	return int(round(bar.size.x / glyph_px()))


func _slider_x(i: int) -> int:
	var bar: Rect2 = _boxes[i] if i < _boxes.size() else Rect2()
	return int(floor((_pointer.x - bar.position.x) / glyph_px()))


# A click on a slider bar: on the knob it grabs; anywhere else it steps 1/16 of
# the range towards the pointer (OptionsModel.press_slider's rule).
func _press_slider(i: int) -> void:
	var mx := _slider_x(i)
	var kx := OM.knob_x(0, _bar_art_px(i), _knob_w(), _curve_v)
	if mx >= kx and mx < kx + _knob_w():
		_grab = i
	else:
		_set_curve_v(OM.step_value(_curve_v, mx > kx))


func _drag(i: int) -> void:
	if i < _boxes.size():
		_set_curve_v(OM.drag_value(_slider_x(i), 0, _bar_art_px(i), _knob_w()))


# ---- drawing: PauseMenu's pass, over our own rows ---------------------------

func _process(delta: float) -> void:
	if visible and _fade < PM.FADE_FULL:
		_fade = minf(PM.FADE_FULL, _fade + PM.FADE_RATE * delta)
		queue_redraw()


func palette_key() -> String:
	return MenuStyle.palette_key(settings)


func glyph_px() -> float:
	return MenuStyle.glyph_px(get_viewport_rect().size, settings)


func _font(id: int):
	return MenuStyle.font(_doc, id, palette_key())


# The font slot every pause-menu record names (2): variants 0 normal, 1
# highlight, 2 "lo". Falls back to the front-end ids 6/7/8 if the table is gone.
func _font_id(variant: int) -> int:
	var slots: Array = _doc.get("font_slots", [])
	if slots.size() > 2:
		return int((slots[2] as Array)[variant])
	return 6 + variant


func _draw() -> void:
	if not visible:
		return
	var vp := Vector2i(get_viewport_rect().size)
	var px := glyph_px()
	_boxes.clear()
	var alpha := PM.fade_alpha(_fade)
	# OURS: the engine draws no backdrop, but this list is twice the length of
	# any engine menu and the 2/3-alpha font washes out over a bright world. A
	# plain black wash, fading in with the text, keeps it readable.
	draw_rect(Rect2(Vector2.ZERO, Vector2(vp)), Color(0, 0, 0, DIM_ALPHA * alpha / 255.0))
	for i in range(_items.size()):
		var it: Dictionary = _items[i]
		var kind := String(it["kind"])
		var fy := (int(it["y"]) << 16) / DESIGN_H
		if kind == "slider":
			_draw_slider(i, it, vp, px, fy)
			continue
		var lit := selectable(it) and (i == _hover if _mouse_mode else i == _selected)
		# The title is a label (variant 2, full alpha); a lit item takes the
		# highlight font; the rest the normal one at 2/3 alpha.
		var variant := 2 if kind == "label" and String(it["id"]) == "title" \
			else (1 if lit else 0)
		var fid := _font_id(variant)
		var f = _font(fid)
		if f == null:
			_boxes.append(Rect2())
			continue
		var text := item_text(it)
		var art: Vector2i = f.measure(text)
		var sz := Vector2i(int(art.x * px), int(art.y * px))
		var o := PM.item_origin(0, fy, sz.x, vp)
		o.x += int(float(it.get("x", 0)) * float(vp.y) / DESIGN_H)   # a paired toggle's column (design units)
		_boxes.append(Rect2(Vector2(o), Vector2(sz)))
		f.draw(self, Vector2(o), text, px,
			Color(1, 1, 1, PM.role_alpha(fid, alpha) / 255.0))


func _draw_slider(i: int, it: Dictionary, vp: Vector2i, px: float, fy: int) -> void:
	var key := palette_key()
	if _sart.is_empty() or key != _sart_key:
		_sart_key = key
		_sart = MenuStyle.slider_art(_fe, key)
	if not MenuStyle.slider_ok(_sart):
		_boxes.append(Rect2())
		return
	var bs: Vector2i = ((_sart["rects"] as Array)[0] as Rect2i).size
	var bsz := Vector2(bs) * px
	var o := PM.item_origin(0, fy, int(bsz.x), vp)
	var bar := Rect2(Vector2(o), bsz)
	_boxes.append(bar)
	var held := (_mouse_mode and _grab == i) or (not _mouse_mode and i == _selected)
	var kx := OM.knob_x(0, bs.x, _knob_w(), _curve_v)
	var kr1: Rect2i = (_sart["rects"] as Array)[1]
	var knob_box := Rect2(bar.position + Vector2(kx, 0) * px, Vector2(kr1.size) * px)
	var over := _mouse_mode and PM.box_hit(knob_box, _pointer)
	MenuStyle.draw_slider(self, _sart, bar, _curve_v, px, over, held)


# ---- resolution and window: unchanged from the plain-controls version -------

# Two ways to "be at" a resolution:
#
#  * STRETCHED (default): the window keeps its size and the game RENDERS at
#    the chosen one, scaled up to fill. CONTENT_SCALE_ASPECT_EXPAND rather
#    than KEEP, deliberately — KEEP pillarboxes a 4:3 mode on a 16:9 display,
#    which is the black border this was meant to remove. EXPAND keeps the
#    vertical field of view and widens the horizontal one, which is exactly
#    what the engine's own resolution modes do (see docs/rendering.md: focal
#    length is in PIXELS, so a wider frame shows more world, not bigger
#    pixels). The camera picks its VCONFIG mode from the VIEWPORT height, so
#    a stretched 640x480 correctly selects mode 0 while filling a 4K screen.
#  * WINDOWED: resize the window itself, as before.
func _apply_resolution(size: Vector2i) -> void:
	_res_actual = size
	if not is_inside_tree():
		return
	var win := get_window()
	if _stretch:
		win.content_scale_mode = Window.CONTENT_SCALE_MODE_VIEWPORT
		win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
		win.content_scale_size = size
		return
	# WINDOWED: a window WxH POINTS across rendering WxH pixels, as the
	# original's windowed mode is (ui/WindowRes.gd) — on a Retina screen the
	# raw pixel size was a window half as big as the label said.
	if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_WINDOWED:
		WindowRes.apply(win, size)
	else:
		win.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
		win.content_scale_size = Vector2i(0, 0)


func _on_fullscreen_toggled(on: bool) -> void:
	_fullscreen = on
	if not is_inside_tree():
		return
	DisplayServer.window_set_mode(
		DisplayServer.WINDOW_MODE_FULLSCREEN if on
		else DisplayServer.WINDOW_MODE_WINDOWED)
	# Fullscreen changes the window size under a windowed-mode pick, so
	# re-apply whichever resolution is selected.
	if _res_i >= 0:
		call_deferred("_apply_resolution", RESOLUTIONS[_res_i]["size"])
