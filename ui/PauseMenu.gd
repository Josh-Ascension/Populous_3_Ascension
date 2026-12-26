extends Control
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# THE IN-GAME PAUSE MENU — the engine's menu 16, read out of D3DPopTB.exe's
# menu table by tools/convert_menus.py into gamedata/menus.json. Full decode
# with addresses: docs/formats/menu-system.md. In brief:
#
#   * ESC (key action 0x9b, 0x4ab61a) opens it through FUN_00458060, which
#     sets bit 31 of the flag word 0x89c669 (menu open), sends PAUSE as a game
#     command (FUN_00479f00 case 10 -> bit 1 of 0x89c661, the sim stops and
#     "Paused" goes into the bottom-right message line), and sets bit 2 of
#     0x89c661, which HIDES THE SIDE PANEL: FUN_00417270 recomputes the 3D
#     viewport at the full screen width. No dimming, no backdrop.
#   * The on-open callback (header +0x04, 0x004581f0) hides every item, then
#     shows Continue / Options / Quit Game / Back, and — on a level in the
#     table at 0x0045838c, single player, not level 79 — Load, Save, Restart
#     and (unless [0x89d17c] & 1) Quit Level, stacking them from y 0x5555 in
#     steps of 0x1000 (16.16 fractions of the screen height).
#   * Each button is drawn by FUN_004fe730: x = W/2 - textwidth/2, y = fy*H
#     >> 16 (the TOP of the text), in font SLOT 2 = front-end fonts 6..10. The
#     hovered (mouse) or keyboard-selected item swaps to the slot's HIGHLIGHT
#     font (FUN_004fe4b0) — fehi33 instead of feft33. Labels use variant 2.
#   * In-game, the text pass FUN_004fdbc0 fades the menu in (sine table
#     0x5ddde8, 0 -> 0x200 at 1000 units a second) and draws the normal font
#     at 2/3 of that alpha, "ti" at 1/3, everything else at full. The front
#     end's drop-shadow pass (FUN_004fe070) is NOT run in-game.
#   * ...and it does not draw the front-end FONT either (decoded 2026-10-14,
#     menu-system.md §5). With the menu open in a level it switches on the
#     font id (0x4fdcab) and draws slot 2's fonts 6..9 ALL from in-game font 9
#     — data/f00t9-0.dat, the panel's font table — and slot 1's 1..4 from
#     f00t3. So normal, highlight and "lo" are the SAME glyphs in-game: cream
#     body, gold base, a hard black shadow at (+1, +1), in the level's palette
#     (every index they use is identical in 34 of 36 pal0s). Only the alpha
#     tells them apart. popTB.exe does the same through its ghost table (flag
#     0x10 = 66% text), and that predicts the retail 1.02 capture.
#
#   * Options is the engine's menu 13 (§12), the same menu the title opens,
#     drawn the in-game way: the text through this fade, no shadow, no
#     background, and the sliders from igmslidr.spr (FUN_00459810 picks that
#     bank whenever the menu is open in a level) with the bar at alpha 170
#     (blit flag 0x10 against the 0x55 the text pass leaves, 0x4fdffd). Its
#     values are ui/OptionsModel.gd's, shared with the title; Main applies
#     them. Back returns to menu 16 (0x4c3800 reopens it in-game, and its
#     on-open restarts the fade); menu 13's own on-open (0x4c47f0) does not
#     touch the fade, so the text stays up when Options opens.
#
# What is OURS, and labelled so:
#   * Ascension edition only: an "Ascension" entry under Options opens OUR tabbed
#     settings page (OM.ASC_MENU, ui/OptionsModel.gd asc_items). The Faithful
#     ESC menu is the decoded one with no extra item and cannot open the page.
#   * Options carries no button of ours: our DebugMenu opens from a key chord
#     (Main.is_debug_chord) or `--dev`; ESC from it returns to Options.
#   * Load Game / Save Game (menus 3 and 14) open their slot lists. The rows
#     are the list filler's (FUN_004c4040, docs/formats/save-game.md 1.1):
#     Save shows slots 1..8, Load the same plus 9 "Quicksave"; a used slot
#     with no name reads "(No Name)". Picking a Save row opens its name for
#     typing (FUN_004fe8d0, 31 characters) with OK / Cancel shown, as
#     0x4c4560 does; Enter or OK saves (0x4c44b0). Picking a Load row selects
#     it and Load loads it (0x4c4250). The list box itself is DECODED
#     (FUN_0045b6e0 case 6, 0x45ba3b; menu-system.md "The list box"): in a
#     level a 16x16-tile translucent pane (FUN_00523d40, record cols x rows)
#     with one row of text per entry, slot_list_layout() below. The keyboard
#     is the engine's (menu-system.md 6.1, "Keyboard focus"): the rows are
#     NOT keyboard items; Tab hands the menu's list focus (+0x14) to the list
#     and back, and while it holds it Up / Down move the list's selected row
#     (+0x24, kept for the session) and Enter picks it. See _list_key_row.
#   * The glyph scale: the engine blits fonts 1:1 at any resolution; we follow
#     the rest of our UI (Settings.menu_scale, 0 = ui_scale * height / 720,
#     never below 1), and the faithful preset pins 1.0.
#   * The opening input mode. The engine keeps whichever of mouse/keyboard
#     mode it was last in (bit 0x20 of 0x749dfc); we open in keyboard mode,
#     so the default item — Continue Game — is lit until the mouse moves.
#   * The single-colour in-game path (fonts 0, 5, 10, 11 -> f00t4 tinted by
#     the queued colour byte) has no consumer here: no in-game menu record
#     names those fonts, so they fall back to the front-end cut.
#   * Settings.menu_palette can force another palette (fe, a theme letter);
#     the default "level" is the engine's.

signal chosen(action: String)

const EditionPrompt = preload("res://ui/EditionPrompt.gd")   # OURS (rule 5)
const BitmapFont = preload("res://ui/BitmapFont.gd")
const OM = preload("res://ui/OptionsModel.gd")
const ExeRules = preload("res://sim/ExeRules.gd")   # which exe's full-menu table
const MenuFocus = preload("res://ui/MenuFocus.gd")  # menu +0x10 kept between openings
const MenuStyle = preload("res://ui/MenuStyle.gd")    # fonts, palette, glyph scale, slider art
const TitleExtras = preload("res://ui/TitleExtras.gd")  # OURS: the Faithful corner link
const ModelViewer = preload("res://ui/ModelViewer.gd")  # OURS: the Ascension page's Viewer tab

const MENUS_PATH := "res://gamedata/menus.json"
const FE_FONT_DIR := "res://gamedata/fe_fonts/"
const IG_FONT_DIR := "res://gamedata/ig_fonts/"   # data/f00t<n>-0.dat
const PANEL_FONT_DIR := "res://gamedata/ui_fonts/"

const PAUSE_MENU := 16
# THE PLANET SELECT'S MENU (DECODED 2026-10-24): ESC there runs FUN_0042cde0
# (popTB FUN_004e80f0, from the key handler 0x4112f3): unless the menu-open
# bit [0x5fc9f4] & 0x100 is already set, it sets it, opens menu 21
# (`0x45a3c0(0x15)`) and puts the front-end pointer up (0x4fca00 with
# [0x749d94]). Menu 21 is Continue Game / Load Game / Save Game / Quit Game;
# its on-open 0x42cf30 un-hides all four and lays them at fy 0x5555, 0x6555,
# 0x7555, 0x8555 (no fade restart: it ends in `ret`, not `jmp 0x4fdbb0`);
# Continue (0x42cf90) and the back (0x42cf00) clear the bit and close. A
# confirmation's No (0x4c3800) reopens menu 21 while the bit is set, and
# menu 19's Yes (0x458630 -> 0x4586da) stops every sound, closes the menu
# and goes to game state 7, the front end - our "quit_game".
const PLANET_MENU := 21
const OPTIONS_MENU := 13
# OURS, Ascension edition only: the Ascension settings page (OM.ASC_MENU), an
# entry under Options in menu 16. Not an engine menu; its index is ours.
const ASC_MENU := OM.ASC_MENU
const DEBUG_ITEM := "ours_debug"          # OURS: the "Debug menu" item's callback
const FE_ART_DIR := "res://gamedata/fe_art/"
# lang00 string ids, as the item records carry them.
const STR_CONTINUE := 303
const STR_LOAD := 310
const STR_SAVE := 311
const STR_OPTIONS := 326
const STR_RESTART := 434
const STR_QUIT_LEVEL := 1191
const STR_QUIT_GAME := 251
const STR_BACK := 328
const STR_PAUSED := 231
# The on-open callback's layout: first row and pitch, 16.16 of screen height.
const Y_FIRST := 0x5555
const Y_STEP := 0x1000
const LEVEL_NO_FULL_REFUSED := 79      # 0x458280: cmp word [0x89c6dd], 0x4f
# The fade-in (FUN_004fdbc0): a quarter turn of the 2048-entry sine table at
# 1000 table units per second.
const FADE_FULL := 0x200
const FADE_RATE := 1000.0
# What each decoded callback / submenu does here.
const CALLBACK_ACTION := {
	"0x004584f0": "continue",    # Continue Game: the close path
	"0x004c3970": "back",        # Back: the CURRENT menu's back callback
	"0x004583e0": "restart",     # menu 17 Yes
	"0x00458570": "quit_level",  # menu 18 Yes: forfeit (sets LOST, 0x458616)
	"0x00458630": "quit_game",   # menu 19 Yes
	"0x00458700": "back",        # No: jmp 0x4c3800
	"0x0042cf90": "continue",    # menu 21's Continue Game: clears 0x100, closes
}
const SUBMENU_ACTION := {3: "load", 14: "save"}
const LOAD_MENU := 3
const SAVE_MENU := 14
const CB_LOAD := "0x004c4300"          # menu 3 "Load"
const CB_OK := "0x004c45c0"            # menu 14 "OK" (flags 3 until a row is picked)
const CB_CANCEL := "0x004c45d0"        # menu 14 "Cancel"
const NAME_MAX := 31                   # 0x4c457d: FUN_004fe8d0(name, 0x1f, ...)
# The list box (record type 6, 0x5c bytes; FUN_0045b6e0 case 0x45ba3b). Its
# size is measured in TILES: FUN_00459420 sums the 16x16 frames of
# fenew/feboxes.spr cols x rows times, and in a level FUN_00459720 draws the
# pane with FUN_00523d40 at [0x59df14]+0x2db4/0x2db6 = hfx 0x5b6's 16x16.
const LIST_TILE := 16
const LIST_INSET := 6                  # [0x749dc0] = 6 (0x4589c1)
const LIST_ARROW_W := 16               # a row's hit box stops 16 short (0x45bb7e)
const LIST_PANE_ALPHA := MenuStyle.D3D_GHOST_ALPHA   # FUN_00523d40: `or [0x5da074], 8`
const LIST_BLINK_MS := 0xfa            # the edit cursor flips after > 250 ms (0x45bfcd)
const STR_EMPTY := 345                 # [0x97310c]: "(Empty)", flag 0x20 lists
const LIST_CURSOR := "_"               # 0x59d120
# GetDoubleClickTime (read once into [0x749c8c], 0x45901e): the system's
# double-click time, 500 ms by default on Windows; a press strictly inside it
# of the previous left press is a double click (0x45908f `jae`).
const DOUBLE_CLICK_MS := 500
const CONFIRM_MENUS := [17, 18, 19]
# The paused caption's font: FUN_0042bde0 sets [0x8928d4] = 3 when W*H is at
# least 640x480 (0x4b000), else 4 — the in-game font table, gamedata/ui_fonts.
const PAUSED_FONT_BIG := 3
const PAUSED_FONT_SMALL := 4

var settings = null                    # Main's Settings, for the glyph scale
var options = null                     # ui/OptionsModel.gd, menu 13's values
var debug_menu = null                  # OURS: Main's DebugMenu (its chord closes it here)
var campaign = null                    # OURS: Main's Campaign, for Options' Rules row
var rules_source := Callable()         # OURS: Main.rules, what the Rules row reads
var _doc := {}
var _menu := -1                        # shown menu index, -1 = closed
var _root := PAUSE_MENU                # 16 in a level, 21 on the planet select
var _items: Array = []                 # see _build_items
var _selected := -1
var _hover := -1
var _mouse_mode := false
var _fade := 0.0
var _boxes: Array = []                 # per item: Rect2 in screen px
var _ctx := {"level_no": 0, "network": false, "single_level": false}
var _grab := -1                        # the slider whose knob is held
var _pointer := Vector2(-1, -1)        # the last pointer position, screen px
var _sart := {}                        # MenuStyle.slider_art: igmslidr coloured, + rects
var _slider_key := ""
# The slot lists (menus 3 / 14): Main's rows source, (for_load) -> [{slot,
# name, used}] (sim/SaveGame.gd slot_rows), and what was picked.
var slot_source := Callable()
var picked_slot := -1                  # the row chosen (Load) / being named (Save)
# OURS (rule 5): Main's check before a Load runs — false when the slot is a save
# of the other edition, in which case Main has put up ui/EditionPrompt.gd and
# the Load list stays open under it (Cancel returns to it as it was).
var load_guard := Callable()
var picked_name := ""
var _editing := false                  # a Save row's name is open for typing
var _blink_on := false                 # [0x59d180]: the edit cursor is shown
var _blink_ms := 0                     # [0x749cf8]: when it last flipped
# The list records' runtime fields, per list menu. They live in the static
# records (0x5d8350 Load, 0x5d851c Save), which no on-open resets: +0x24 starts
# 0 and keeps the last row for the session, +0x3c (first row shown) likewise,
# and the menu's list focus +0x14 starts -1 (FUN_00459f40, 0x45a269) and is
# moved only by Tab (0x45a987). Each menu has one list, so the focus reads as
# a bool here.
var _list_row := {LOAD_MENU: 0, SAVE_MENU: 0}
var _list_top := {LOAD_MENU: 0, SAVE_MENU: 0}
var _list_focus := {LOAD_MENU: false, SAVE_MENU: false}
var _last_press_ms := -1000000         # [0x59d160]: the last left press (double-click test)
# OURS: the Ascension page's model viewer (ui/ModelViewer.gd), alive only while
# its tab shows. `viewer_source` is Main's: () -> {"models", "asc"}.
var viewer_source := Callable()
var _viewer = null
var _link = null                       # OURS: the Faithful ESC menu's corner "Debug menu"
var _bar_grab_dy := -1.0               # OURS: the list scrollbar's thumb is held this far (design units) below its top


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	process_mode = Node.PROCESS_MODE_ALWAYS
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_doc = load_menus()
	_ensure_options()
	hide()


# Menu 13's model (shared with the title). Lazy, so the suite can drive a bare
# PauseMenu.new() with only `_doc` set.
func _ensure_options() -> void:
	if options == null:
		options = OM.new()
		options.settings = settings
	options.campaign = campaign
	options.rules_source = rules_source
	options.debug_menu = debug_menu          # OURS: the Ascension page's Debug tab
	if not options.has_data():
		options.load_data(_doc)
	options.live = true                   # in a level: setters act at once


# OURS: the Debug menu from the in-game ESC menu. Ascension has it as an item;
# the Faithful menu gains nothing, so there it is a link in the screen's corner.
func _open_debug() -> void:
	if debug_menu != null and not debug_menu.visible:
		debug_menu.toggle()


func _sync_link() -> void:
	var on: bool = _menu == PAUSE_MENU and options != null and not options.is_ascension() \
		and debug_menu != null and not debug_menu.visible \
		and TitleExtras.wanted(LaunchArgs.user_args())
	if on and _link == null:
		_link = TitleExtras.new()
		_link.in_game = true
		_link.debug_asked.connect(_open_debug)
		add_child(_link)
	if _link != null:
		_link.visible = on


static func load_menus() -> Dictionary:
	if not FileAccess.file_exists(MENUS_PATH):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(MENUS_PATH))
	return d if d is Dictionary else {}


func has_data() -> bool:
	return not _doc.is_empty()


func is_open() -> bool:
	return _menu >= 0


# ---- the decoded rules, static so the suite can pin them -----------------

# FUN_004581f0's visibility and layout for menu 16: [{"id", "fy"}] in draw
# order, Back last. `full_levels` is the bytes' own list (menus.json
# pause_full_levels, or pause_full_levels_uw for the UW exe's twin 0x46ec60 —
# ExeRules picks the key); `full_outside` is whether a level number outside
# the switch's 1..79 takes the full path (the `ja` target: base no, UW yes).
# A level the engine has no number for (ours: 0) gets the full menu — there
# is no engine answer for a test map, so this is OURS.
static func pause_rows(level_no: int, network: bool, single_level: bool,
		full_levels: Array, full_outside: bool = false) -> Array:
	# JSON hands the level list back as floats; compare as ints.
	var listed := full_outside and (level_no < 1 or level_no > 79)
	for v in full_levels:
		listed = listed or int(v) == level_no
	var full := not network and level_no != LEVEL_NO_FULL_REFUSED \
		and (level_no == 0 or listed)
	var ids: Array = [STR_CONTINUE]
	if full:
		ids.append_array([STR_LOAD, STR_SAVE, STR_OPTIONS, STR_RESTART])
		if not single_level:
			ids.append(STR_QUIT_LEVEL)
	else:
		ids.append(STR_OPTIONS)
	ids.append(STR_QUIT_GAME)
	var out: Array = []
	for i in range(ids.size()):
		out.append({"id": ids[i], "fy": Y_FIRST + i * Y_STEP})
	out.append({"id": STR_BACK, "fy": -1})        # keeps its record's y
	return out


# FUN_004fe730 with anchor (1, 0) and align (1, 0): the top-left of a centred
# item, in screen pixels. `text_w` is the measured width in SCREEN pixels.
static func item_origin(fx: int, fy: int, text_w: int, screen: Vector2i) -> Vector2i:
	var x := ((fx * screen.x) >> 16) + (screen.x >> 1)
	var y := (fy * screen.y) >> 16
	return Vector2i(x - (text_w >> 1), y)


# FUN_0045b6e0's list box case (0x45ba3b..0x45bbd1 and the row loops), in a
# level. `rec` is menus.json's type-6 record, `font_h` the row font's
# descriptor +0x28 (its tallest glyph: feft20, 20), `px` our glyph scale (the
# engine's is 1). Returns the pane rect, its tile counts, the rows' text x,
# their pitch and each visible row's text top, all in screen px.
#   x = fx*W >> 16, + W>>1 (anchor 1) or + W-1 (anchor 2); y the same on H.
#   The box is cols x rows tiles (FUN_00459420); align 1 / 2 take half / all
#   of its width (height) off. FUN_00459720 returns (x, x + 16 cols, y,
#   y + 16 rows) and draws the pane there.
#   Text x = x + inset (record +0x18 == 0), x - inset (== 2), else x.
#   pitch = (box height - 2 inset) / visible, `idiv` (truncating).
#   Row i's centre = y + inset + pitch/2 + i*pitch (`sar 1`), and the text
#   top is centre - font_h/2 (0x45c0d9: alignment 1 hard-coded).
static func slot_list_layout(rec: Dictionary, vp: Vector2i, px: float, font_h: int) -> Dictionary:
	var cols := int(rec.get("cols", 30))
	var rows := int(rec.get("rows", 12))
	var vis := maxi(1, int(rec.get("visible", 9)))
	var anchor: Array = rec.get("anchor", [1, 0])
	var align: Array = rec.get("align", [1, 0])
	var w_art := LIST_TILE * cols
	var h_art := LIST_TILE * rows
	var w := int(w_art * px)
	var h := int(h_art * px)
	var x := (int(rec.get("fx", 0)) * vp.x) >> 16
	match int(anchor[0]):
		1: x += vp.x >> 1
		2: x += vp.x - 1
	var y := (int(rec.get("fy", 0)) * vp.y) >> 16
	match int(anchor[1]):
		1: y += vp.y >> 1
		2: y += vp.y - 1
	match int(align[0]):
		1: x -= w >> 1
		2: x -= w
	match int(align[1]):
		1: y -= h >> 1
		2: y -= h
	var inset := int(LIST_INSET * px)
	var tx := x
	match int(rec.get("inset", 0)):
		0: tx = x + inset
		2: tx = x - inset
	var pitch_art := int((h_art - 2 * LIST_INSET) / vis)
	var tops: Array = []
	for i in range(vis):
		var centre := (LIST_INSET + (pitch_art >> 1) + i * pitch_art)
		tops.append(y + int((centre - (font_h >> 1)) * px))
	return {"box": Rect2(x, y, w, h), "cols": cols, "rows": rows,
		"text_x": tx, "pitch": pitch_art * px, "tops": tops,
		"hit_end": x + w - int(LIST_ARROW_W * px)}


# FUN_004fe4b0's font VARIANT for a text command: 0 normal, 1 highlight,
# 2 "lo", 3 "ti". `mouse_mode` is bit 0x20 of 0x749dfc.
static func variant_for(style: int, mouse_mode: bool, hovered: bool) -> int:
	if style & 2:
		return 1
	if style & 4:
		return 3
	if style & 8:
		return 2
	if not mouse_mode:
		return 1 if style & 0x20 else 0
	return 1 if (style & 0x10) and hovered else 0


# The style a button is queued with (FUN_0045b6e0 case 0x45b9bb): 0x11, or
# 0x31 for the menu's keyboard-selected item.
static func button_style(selected: bool) -> int:
	return 0x31 if selected else 0x11


# A label's style (case 0x45b741): record +0x18 picks 3/9/5 (else 1), then |8.
static func label_style(style_select: int) -> int:
	var s := 1
	match style_select:
		1: s = 3
		2: s = 9
		3: s = 5
	return s | 8


# FUN_004fdbc0, in-game branch: the fade alpha is sin(t) * 255 >> 16 for
# t in 0..0x200, and each font role takes a share of it. The table at
# 0x5ddde8 is TRUNCATED, int(65536 sin(2 pi i / 2048)) — exact on all 2048
# entries, where round() misses 976 of them; it was round() here until the
# menu_text oracle caught t = 0x1ff (65535 -> 254, not 255).
static func fade_alpha(t_units: float) -> int:
	var t := clampi(int(t_units), 0, FADE_FULL)
	var s := int(65536.0 * sin(TAU * float(t) / 2048.0))
	return (s * 0xff) >> 16


static func role_alpha(font_id: int, alpha: int) -> int:
	match font_id:
		1, 6:
			return (alpha * 2) / 3
		4, 9:
			return alpha / 3
	return alpha


# FUN_004fe4b0's hover test on the measured box (x0, x1, y0, y1).
static func box_hit(box: Rect2, p: Vector2) -> bool:
	return box.position.x < p.x and p.x <= box.end.x \
		and box.position.y < p.y and p.y <= box.end.y


# Items the keyboard may land on (FUN_00459f40 / 0x45ab98): a type 4/5 button,
# or menu 13's value items and sliders, whose flags have neither hidden nor
# unselectable (nor a cycler's disabled 0x10) set.
static func selectable(it: Dictionary) -> bool:
	return OM.selectable(it)


# The fade restarts only where an on-open callback tail-calls 0x4fdbb0: menu
# 16's (0x4581f0, `jmp 0x4fdbb0`). Menu 13's on-open 0x4c47f0 does not, and
# the confirmations 17-19 have no header at all, so the text stays up.
static func restarts_fade(menu: int) -> bool:
	return menu == PAUSE_MENU


# FUN_0042cf30's layout for menu 21: its four items in record order, every
# one shown, at fy 0x5555 + i * 0x1000.
static func planet_rows(recs: Array) -> Array:
	var out: Array = []
	for r in recs:
		var t := int(r.get("type", 0))
		if t == 4 or t == 5:
			out.append({"id": int(r.get("string_id", 0)), "fy": Y_FIRST + out.size() * Y_STEP})
	return out


# ---- opening and closing --------------------------------------------------

func open(ctx := {}) -> void:
	if not has_data():
		push_warning("PauseMenu: no gamedata/menus.json — run tools/convert_menus.py")
		return
	for k in ctx:
		_ctx[k] = ctx[k]
	_ensure_options()
	_root = int(ctx.get("menu", PAUSE_MENU))
	_open_menu(_root)
	if _root == PLANET_MENU:
		_fade = FADE_FULL                  # 0x42cf30 does not restart the fade
	show()
	# Harness hooks (verification only): move the keyboard selection, open a
	# submenu (13 = Options, 17-19 = the confirmations) or an Options tab, so a
	# screenshot can show those states.
	var a := LaunchArgs.user_args()
	for i in range(a.size() - 1):
		if a[i] == "--pause-submenu":
			_open_menu(int(a[i + 1]))
	for i in range(a.size() - 1):
		if a[i] == "--pause-tab" and _menu == OPTIONS_MENU:
			options.tab = int(a[i + 1])
			_rebuild()
		if a[i] == "--pause-tab" and _menu == ASC_MENU:
			options.set_asc_tab(int(a[i + 1]))     # the Ascension page's tab
			_rebuild()
	for i in range(a.size() - 1):
		if a[i] == "--pause-inject":
			# Harness: `--pause-inject wheel:3,pan:2.5,wheel:-9` injects those
			# events through _input at the screen centre and logs the offset.
			for tok in String(a[i + 1]).split(","):
				var kv := tok.split(":")
				if kv.size() != 2:
					continue
				var v := float(kv[1])
				var ctr := get_viewport_rect().size * 0.5
				if kv[0] == "wheel":
					for _n in range(absi(int(v))):
						var mb := InputEventMouseButton.new()
						mb.button_index = MOUSE_BUTTON_WHEEL_UP if v < 0.0 else MOUSE_BUTTON_WHEEL_DOWN
						mb.pressed = true
						mb.position = ctr
						_input(mb)
				elif kv[0] == "pan":
					var pg := InputEventPanGesture.new()
					pg.position = ctr
					pg.delta = Vector2(0.0, v)
					_input(pg)
			print("PAUSE_SCROLL list_scroll=", options.list_scroll if options != null else -1)
	for i in range(a.size() - 1):
		if a[i] == "--pause-select":
			for _k in range(int(a[i + 1])):
				_step_selection(1)
		# `--pause-keys tab,down,enter` presses those keys through _input.
		if a[i] == "--pause-keys":
			var codes := {"tab": KEY_TAB, "up": KEY_UP, "down": KEY_DOWN, "enter": KEY_ENTER}
			for k in String(a[i + 1]).split(","):
				if codes.has(k):
					var ev := InputEventKey.new()
					ev.pressed = true
					ev.keycode = codes[k]
					_input(ev)
	# The Ascension page's list scrolls (OptionsModel): `--pause-scroll N`
	# scrolls to entry N; `--pause-enter` activates the selected item
	# (verification of the rows' live effect).
	for i in range(a.size() - 1):
		if a[i] == "--pause-scroll" and _list_on():
			options.scroll_set(int(a[i + 1]))
			_rebuild()
	if "--pause-enter" in a and _selected >= 0 and _selected < _items.size():
		_activate(_selected)
	# Mouse mode with nothing hovered — the state the retail 1.02 captures were
	# taken in (the engine keeps whichever mode it was in, bit 0x20 of
	# 0x749dfc), so no item draws in the opaque highlight.
	if "--pause-mouse" in a:
		_mouse_mode = true
		_hover = -1
	# A harness shot skips the half-second fade (test_pause_menu pins it), so
	# it can be taken one tick after opening: a paused process goes idle, and
	# under the harness's background launch macOS then throttles it — a
	# 30-tick wait after pausing took minutes.
	if "--shot" in a and "--pause-menu" in a:
		_fade = FADE_FULL


func close() -> void:
	_menu = -1
	_grab = -1
	_sync_viewer()
	if debug_menu != null and debug_menu.visible:
		debug_menu.toggle()
	hide()


func current_menu() -> int:
	return _menu


# FUN_0045a3c0 + the opened menu's on-open callback.
func _open_menu(idx: int) -> void:
	if idx == ASC_MENU:
		_ensure_options()
		if not options.is_ascension():
			return                         # the Faithful edition has no such page
	_menu = idx
	if options != null:
		options.asc_open = idx == ASC_MENU
	if idx == LOAD_MENU or idx == SAVE_MENU:
		# 0x45a3c0 ends any edit (0x4fe9a0) and runs the on-open; the list's
		# +0x24 / +0x3c and the menu's focus +0x14 are left as they were.
		picked_slot = -1
		picked_name = ""
		_editing = false
	if idx == OPTIONS_MENU:
		_ensure_options()
		options.open()                     # 0x4c47f0: always the Game tab
	_items = _build_items(idx)
	_select_first()
	_hover = -1
	_grab = -1
	_mouse_mode = false
	if restarts_fade(idx):
		_fade = 0.0
	_sync_viewer()
	queue_redraw()


func _select_first() -> void:
	_selected = -1
	# Menu record +0x10 survives the opening (MenuFocus, menu-system.md 6.1).
	if _menu != ASC_MENU:
		var kept := MenuFocus.find(_menu, _items)
		if kept >= 0 and selectable(_items[kept]):
			_selected = kept
			return
	for i in range(_items.size()):
		if bool(_items[i].get("first", false)) and selectable(_items[i]):
			_selected = i                  # OURS: a page names where the keyboard starts
			return
	for i in range(_items.size()):
		if selectable(_items[i]):
			_selected = i
			break


# The Options tab changed (the per-frame callback re-lays it out).
func _rebuild() -> void:
	_items = _build_items(_menu)
	_select_first()
	_hover = -1
	_sync_viewer()
	queue_redraw()


func _menu_doc(idx: int) -> Dictionary:
	for m in _doc.get("menus", []):
		if int(m.get("index", -1)) == idx:
			return m
	return {}


func _build_items(idx: int) -> Array:
	if idx == OPTIONS_MENU:
		return options.items()
	if idx == ASC_MENU:
		return options.asc_items() if options.is_ascension() else []
	var m := _menu_doc(idx)
	var recs: Array = m.get("items", [])
	var out: Array = []
	if idx == PLANET_MENU:
		var rows := planet_rows(recs)
		var k := 0
		for r in recs:
			var t := int(r.get("type", 0))
			if t != 4 and t != 5:
				continue
			var it := _item_from(r)
			it["fy"] = int(rows[k]["fy"])
			it["flags"] = int(it.get("flags", 0)) & ~3      # 0x42cf47: and [eax], ~3
			out.append(it)
			k += 1
		return out
	if idx == PAUSE_MENU:
		var by_id := {}
		for r in recs:
			if r.has("string_id"):
				by_id[int(r["string_id"])] = r
		for row in pause_rows(int(_ctx.get("level_no", 0)),
				bool(_ctx.get("network", false)),
				bool(_ctx.get("single_level", false)),
				_doc.get(String(ExeRules.current["pause_levels_key"]), []),
				bool(_doc.get(String(ExeRules.current["pause_outside_key"]), false))):
			var r: Dictionary = by_id.get(int(row["id"]), {})
			if r.is_empty():
				continue
			var it := _item_from(r)
			if int(row["fy"]) >= 0:
				it["fy"] = int(row["fy"])
			out.append(it)
			# OURS, Ascension edition only: "Ascension" under Options. The rows
			# after it move down a step; Back keeps its record's y.
			if int(row["id"]) == STR_OPTIONS and options != null and options.is_ascension():
				var asc := _item_from(r)
				asc["text"] = "Ascension"
				asc["submenu"] = ASC_MENU
				asc["id"] = -1
				out.append(asc)
				var dbg := _item_from(r)
				dbg["text"] = "Debug menu"
				dbg["type"] = 5
				dbg["submenu"] = -1
				dbg["callback"] = DEBUG_ITEM
				dbg["id"] = -1
				out.append(dbg)
		var n := 0
		for it2 in out:
			if String(it2.get("callback", "")) == "0x004c3970" and int(it2["type"]) == 5 \
					and int(it2["id"]) == STR_BACK:
				continue
			it2["fy"] = Y_FIRST + n * Y_STEP
			n += 1
		return out
	if idx == LOAD_MENU or idx == SAVE_MENU:
		return _slot_items(idx, recs)
	for r in recs:
		var t := int(r.get("type", 0))
		if t == 2 or t == 4 or t == 5:
			if int(r.get("flags", 0)) & 1:
				continue
			out.append(_item_from(r))
	return out


# Menu 3 / 14: the title, one row per slot, then the buttons. OK and Cancel
# (flags 3) only while a name is being typed, Load only with a row chosen.
func _slot_items(idx: int, recs: Array) -> Array:
	var out: Array = []
	var rows: Array = slot_source.call(idx == LOAD_MENU) if slot_source.is_valid() else []
	for r in recs:
		var t := int(r.get("type", 0))
		if t == 6:
			for j in rows.size():
				var row: Dictionary = rows[j]
				var it := {"kind": "slot_row", "type": 6, "id": -1, "fx": 0, "fy": 0,
					"slot": int(r.get("font_slot", 1)), "style_select": 0, "callback": "",
					"list": r, "row": j,
					"slot_no": int(row["slot"]), "name": String(row["name"]),
					"used": bool(row["used"])}
				it["text"] = _row_text(it)
				out.append(it)
		elif t == 2 or t == 5:
			var it2 := _item_from(r)
			var cb := String(r.get("callback", ""))
			if (cb == CB_OK or cb == CB_CANCEL) and not _editing:
				continue
			# 0x4c4210..0x4c4245: the Load list's on-open hides Load (`|= 3`)
			# when every row is empty.
			if cb == CB_LOAD and not rows.any(func(rw): return bool(rw["used"])):
				continue
			out.append(it2)
	return out


# The entry's own text (FUN_004c4040 filled it: the name, "(No Name)",
# "Quicksave" or empty). The row being edited shows the edit buffer, which IS
# the entry (FUN_004fe8d0 edits it in place). An empty entry in a list with
# flag 0x20 (Save's 0x30) that is not being edited reads "(Empty)" (0x45bf1d);
# without the flag (Load) it draws nothing.
func _row_text(it: Dictionary) -> String:
	if _row_edited(it):
		return picked_name
	var nm := String(it["name"])
	if nm == "" and int((it.get("list", {}) as Dictionary).get("flags", 0)) & 0x20:
		return String((_doc.get("strings", {}) as Dictionary).get(str(STR_EMPTY), "(Empty)"))
	return nm


func _row_edited(it: Dictionary) -> bool:
	return _editing and int(it["slot_no"]) == picked_slot


# The row's text style (0x45bdd8 / 0x45c0a5): 2 (the HIGHLIGHT variant) when it
# is the list's selected row +0x24, else 0 — whatever the mouse mode and
# whether or not the list has the focus. A list with flag 0x10 (Save) instead
# lights its selected row only when the menu's KEYBOARD item +0x10 is the list
# itself (0x45bde8), which never happens: +0x10 holds only selectable items
# (FUN_00459f40 and Up / Down, 0x45a2a7 / 0x45aa56, whose tables send types 6
# and 7 to "not selectable"). So the Save list lights only the row being
# edited ([0xa6905c], the edit buffer) and opens with no row lit.
static func row_style(flags: int, row: int, list_row: int, edited: bool) -> int:
	if flags & 0x10:
		return 2 if edited else 0
	return 2 if row == list_row else 0


func _row_style(_i: int, it: Dictionary) -> int:
	return row_style(int((it.get("list", {}) as Dictionary).get("flags", 0)),
		int(it["row"]), int(_list_row.get(_menu, 0)), _row_edited(it))


# The list's pick callback, `pick(record, bits)` (+0x2c), on the row +0x24.
# Load's (0x4c4250) does nothing for bits 0 (a single click, an arrow) and
# loads the slot for any other (a double click, Enter while the list has the
# focus). Save's (0x4c4560) ignores the bits and opens the row's name for
# typing (FUN_004fe8d0 on the entry itself, 0x1f characters, commit 0x4c44b0),
# disabling the list (`|= 1`) and showing OK / Cancel (`&= ~3`).
func _list_pick(bits: int) -> void:
	var r := _row_item(int(_list_row.get(_menu, 0)))
	if r < 0:
		return
	var it: Dictionary = _items[r]
	if _menu == SAVE_MENU:
		picked_slot = int(it["slot_no"])
		_editing = true
		# 0x4c4589: the edit opens on the row's own text (a used slot's name).
		picked_name = String(it["name"]) if bool(it["used"]) else ""
		_rebuild_keep()
	elif _menu == LOAD_MENU and bits != 0:
		_load_selected()


# The Load button (0x4c4300) and Load's pick: FUN_00427730 on the slot of row
# +0x24 (entry +0x20c). A slot with no file fails there and nothing happens.
func _load_selected() -> void:
	var r := _row_item(int(_list_row.get(LOAD_MENU, 0)))
	if r < 0 or not bool(_items[r]["used"]):
		return
	if load_guard.is_valid() and not bool(load_guard.call(int(_items[r]["slot_no"]))):
		return
	picked_slot = int(_items[r]["slot_no"])
	close()
	chosen.emit("load_slot")


# The item index of the list's row `row`, or -1.
func _row_item(row: int) -> int:
	for i in range(_items.size()):
		if String(_items[i].get("kind", "")) == "slot_row" and int(_items[i]["row"]) == row:
			return i
	return -1


func _row_count() -> int:
	var n := 0
	for it in _items:
		if String(it.get("kind", "")) == "slot_row":
			n += 1
	return n


func _has_list() -> bool:
	return _menu == LOAD_MENU or _menu == SAVE_MENU


func list_row() -> int:
	return int(_list_row.get(_menu, -1))


func list_focused() -> bool:
	return _has_list() and bool(_list_focus[_menu])


# FUN_0045a500's arrows while the list holds the focus (Up 0x45aa9e, Down
# 0x45abd0): +0x24 moves one row, wrapping (Up from row 0 goes to the last row
# with the window at its end, Down from the last to row 0 with the window at
# the top), the window +0x3c follows by one row, and pick(record, 0) runs.
static func list_step(sel: int, top: int, n: int, shown: int, dir: int) -> Vector2i:
	if dir < 0:
		if sel > 0:
			sel -= 1
			if sel < top:
				top -= 1
		else:
			sel = n - 1
			top = maxi(0, sel - shown + 1)
	else:
		if n - 1 > sel:
			sel += 1
			if top + shown <= sel and top + shown < n:
				top += 1
		else:
			sel = 0
			top = 0
	return Vector2i(sel, top)


func _list_key_row(dir: int) -> void:
	var n := _row_count()
	if n <= 0:
		return
	var st := list_step(int(_list_row[_menu]), int(_list_top[_menu]), n, _list_shown(), dir)
	_list_row[_menu] = st.x
	_list_top[_menu] = st.y
	_list_pick(0)
	queue_redraw()


func _list_shown() -> int:
	for it in _items:
		if String(it.get("kind", "")) == "slot_row":
			return int((it["list"] as Dictionary).get("visible", 9))
	return 9


# A left or right press over a row (FUN_0045ae30's case 0x45b044): for every
# shown row whose hover flag is set, +0x24 = row and pick(record, [0x749dfc] &
# 2) — bit 2 is the double click, a left press less than GetDoubleClickTime
# after the last one (0x459089..0x459097). A disabled list (`flags & 1`, while
# a name is typed) takes no clicks.
func _click_row(p: Vector2, double: bool) -> bool:
	if not _has_list() or _editing:
		return false
	for i in range(mini(_boxes.size(), _items.size())):
		if String(_items[i].get("kind", "")) == "slot_row" and box_hit(_boxes[i], p):
			_list_row[_menu] = int(_items[i]["row"])
			_list_pick(2 if double else 0)
			queue_redraw()
			return true
	return false


func _commit_name() -> void:
	if not _editing or picked_slot <= 0:
		return
	_editing = false
	chosen.emit("save_slot")
	# 0x4c4535: FUN_0045a3c0(0x10) — with the in-game menu bit (0x89c669
	# bit 31 = byte 0x89c66c & 0x80) set, the save returns to menu 16.
	if is_open():
		_open_menu(PAUSE_MENU)


func _end_edit() -> void:
	_editing = false
	picked_slot = -1
	_rebuild_keep()


# A rebuild that keeps the keyboard selection where it was.
func _rebuild_keep() -> void:
	var sel := _selected
	_items = _build_items(_menu)
	_selected = sel if sel >= 0 and sel < _items.size() and selectable(_items[sel]) else -1
	if _selected < 0:
		_select_first()
	_sync_viewer()
	queue_redraw()


# ---- the model viewer (OURS, Ascension edition) --------------------------------

func viewer():
	return _viewer


# Make the viewer exist exactly while the Ascension page shows its Viewer tab,
# and free it (every SubViewport, mesh copy and material copy with it) the
# moment it does not.
func _sync_viewer() -> void:
	var want: bool = _menu == ASC_MENU and options != null and options.asc_viewer_open()
	if want and _viewer == null:
		var src: Dictionary = viewer_source.call() if viewer_source.is_valid() else {}
		_viewer = ModelViewer.new()
		_viewer.settings = settings
		_viewer.models = src.get("models")
		_viewer.asc = src.get("asc")
		_viewer.look_changed.connect(_on_viewer_look)
		add_child(_viewer)
		_place_viewer()
		_viewer.build(viewer_font_size(_screen_size()))
		_viewer.harness_variant()
	elif not want and _viewer != null:
		var v = _viewer
		_viewer = null
		remove_child(v)
		v.free()


func _on_viewer_look(changes: Dictionary) -> void:
	if options != null:
		options.apply_look_values(changes)
	queue_redraw()                         # the master row may now read Custom


# The screen size (a 720p stand-in off the tree: the suite drives a bare menu).
func _screen_size() -> Vector2:
	return get_viewport_rect().size if is_inside_tree() else Vector2(1280, 720)


# The viewer's font size: 14 px at 720p, scaled with the window height.
static func viewer_font_size(vp: Vector2) -> int:
	return maxi(11, int(round(14.0 * vp.y / 720.0)))


# The viewer's rect in screen px: from where the master row sits on other tabs
# (the Viewer tab has none), above Back, most of the width (two views and the
# list need it more than the rows' narrow column).
static func viewer_rect(vp: Vector2) -> Rect2:
	var k := vp.y / 480.0
	var top := OM.MASTER_Y * k
	var bottom := 430.0 * k
	var half := vp.x * 0.45
	return Rect2(vp.x * 0.5 - half, top, half * 2.0, bottom - top)


func _place_viewer() -> void:
	if _viewer == null:
		return
	var r := viewer_rect(_screen_size())
	if _viewer.position != r.position or _viewer.size != r.size:
		_viewer.position = r.position
		_viewer.size = r.size


func _item_from(r: Dictionary) -> Dictionary:
	return OM.item_from(r)


# ---- input: FUN_0045a500 (keys) and FUN_0045ae30 (mouse) ------------------

func _debug_open() -> bool:
	return debug_menu != null and debug_menu.visible


func _input(event: InputEvent) -> void:
	if not is_open() or EditionPrompt.is_up():
		return
	if _debug_open():
		# OURS: our debug menu has the screen; ESC brings Options back.
		if event is InputEventKey and event.pressed and not event.echo \
				and event.keycode == KEY_ESCAPE:
			debug_menu.toggle()
			get_viewport().set_input_as_handled()
		return
	if _link != null and _link.visible and event is InputEventMouse \
			and (_link as Control).get_global_rect().has_point(event.position):
		return                             # OURS: the corner link takes its own clicks
	if _viewer != null:
		# OURS: the model viewer's own widgets take the mouse over it; its keys
		# (arrows, + / -, Space, 1..4, Page Up / Down) turn the models.
		if event is InputEventMouse and (_viewer as Control).get_global_rect().has_point(event.position):
			_mouse_mode = true
			if _hover >= 0:
				_hover = -1
				queue_redraw()
			return
		if event is InputEventKey and event.pressed and _viewer.handle_key(event):
			get_viewport().set_input_as_handled()
			return
	if event is InputEventKey and _editing:
		if event.pressed:
			_edit_key(event)
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey:
		if event.pressed:
			match event.keycode:
				KEY_ESCAPE:
					_back()
				KEY_ENTER, KEY_KP_ENTER:
					_mouse_mode = false
					if list_focused():
						_list_pick(1)              # 0x45b3a7: pick(record, 1)
					elif _selected >= 0:
						_activate(_selected, 1)
				KEY_UP, KEY_DOWN:
					var d := -1 if event.keycode == KEY_UP else 1
					if list_focused():
						_mouse_mode = false        # every arrow clears mouse mode
						_list_key_row(d)
					else:
						_step_selection(d)
				KEY_PAGEUP, KEY_PAGEDOWN, KEY_HOME, KEY_END:
					_list_key(event.keycode)    # OURS: the Ascension list
				KEY_TAB:
					if _has_list():
						_list_tab()
					else:
						_step_asc_tab(-1 if event.shift_pressed else 1)
				KEY_RIGHT, KEY_LEFT:
					# 0x4d / 0x4b: the selected cycler's or slider's direction
					# (action 2 / 3); a type 4/5 button ignores it.
					_mouse_mode = false
					if _selected >= 0:
						_activate(_selected, 2 if event.keycode == KEY_RIGHT else 3)
			queue_redraw()
		get_viewport().set_input_as_handled()
	elif event is InputEventPanGesture:
		# OURS: a macOS trackpad two-finger scroll. The deltas add up and every
		# PAN_ROW of them moves the list one row (whole entries, as the wheel).
		if _over_panel(event.position):
			_pan_scroll((event as InputEventPanGesture).delta.y)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion:
		_mouse_mode = true
		_pointer = event.position
		if _bar_grab_dy >= 0.0:
			_bar_drag()
		if _grab >= 0:
			_drag(_grab)
		_update_hover(event.position)
		queue_redraw()
	elif event is InputEventMouseButton:
		_pointer = event.position
		_update_hover(event.position)
		if not event.pressed:
			_grab = -1                     # releasing the button lets the knob go
			_bar_grab_dy = -1.0
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			# OURS: the wheel over the Ascension list scrolls it a row a notch.
			if _over_panel(event.position):
				_scroll_rows(-1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1)
		elif event.button_index == MOUSE_BUTTON_LEFT and _bar_press():
			_mouse_mode = true
		elif event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			_mouse_mode = true
			var double := false
			if event.button_index == MOUSE_BUTTON_LEFT:
				var now := Time.get_ticks_msec()
				double = now - _last_press_ms < DOUBLE_CLICK_MS
				_last_press_ms = now
			if _click_row(event.position, double):
				pass
			elif _hover >= 0:
				# FUN_0045ae30: the left button is action 1, the right action 3.
				var action := 1 if event.button_index == MOUSE_BUTTON_LEFT else 3
				if String(_items[_hover].get("kind", "")) == "slider":
					_press_slider(_hover)
				else:
					_activate(_hover, action)
		queue_redraw()
		get_viewport().set_input_as_handled()


# FUN_004fe8d0's text entry: printable characters up to NAME_MAX, Backspace,
# Enter accepts (0x4c44b0 with 0), Escape abandons.
func _edit_key(event: InputEventKey) -> void:
	match event.keycode:
		KEY_ENTER, KEY_KP_ENTER:
			_commit_name()
			return
		KEY_ESCAPE:
			_end_edit()
			return
		KEY_BACKSPACE:
			picked_name = picked_name.substr(0, maxi(0, picked_name.length() - 1))
		_:
			var u := event.unicode
			if u >= 32 and u != 127 and picked_name.length() < NAME_MAX:
				picked_name += String.chr(u)
	_rebuild_keep()


# Tab (0x0f, 0x45a987) in a menu with lists: the focus +0x14 steps to the next
# list and past the last back to -1 (none); one list here, so it toggles. It
# clears mouse mode, and while a list has it no button is keyboard-lit
# (0x45b9c4).
func _list_tab() -> void:
	_mouse_mode = false
	_list_focus[_menu] = not bool(_list_focus[_menu])
	queue_redraw()


# 0x48/0x50: walk to the previous/next SELECTABLE item, wrapping, and leave
# mouse mode (`and [0x749dfc], ~0x20`).
func _step_selection(dir: int) -> void:
	_mouse_mode = false
	if _items.is_empty():
		return
	var start := _selected if _selected >= 0 else 0
	var i := start
	for _n in range(_items.size()):
		i = posmod(i + dir, _items.size())
		if selectable(_items[i]):
			_selected = i
			break
	if _selected >= 0 and _menu != ASC_MENU:
		MenuFocus.store(_menu, _items[_selected])      # 0x45aa2c
	_reveal_selected()
	queue_redraw()


# ---- the Ascension Graphics list (OURS): scrolling, scrollbar -------------

func _list_on() -> bool:
	return _menu == ASC_MENU and options != null and options.has_list()


# Pan-gesture delta that moves the list one row (the sum over events).
const PAN_ROW := 0.5
var _pan_acc := 0.0


func _pan_scroll(dy: float) -> void:
	_pan_acc += dy
	var rows := int(_pan_acc / PAN_ROW)
	if rows != 0:
		_pan_acc -= float(rows) * PAN_ROW
		_scroll_rows(rows)


# Anywhere on the Ascension page's panel (tab strip, rows, bar, margins) counts
# as "over the list" for scrolling.
func _over_panel(p: Vector2) -> bool:
	if not _list_on():
		return false
	return backdrop_rect(_screen_size(), glyph_px(), false).grow(14.0 * glyph_px()).has_point(p)


# Scroll the list by whole rows, clamped at the ends; true when it moved. A
# keyboard selection the scroll carried out of the window moves to the nearest
# row still shown, so Enter / Left / Right never act on an unseen row.
func _scroll_rows(n: int) -> bool:
	if not _list_on() or n == 0:
		return false
	if not options.scroll_by(n):
		return false
	_rebuild_keep()
	if _selected >= 0 and _items[_selected].has("list") and not bool(_items[_selected].get("vis", true)):
		var want: int = options.list_scroll if n < 0 else options.list_scroll \
			+ OM.visible_count(options._list_h, options.list_scroll) - 1
		for i in range(_items.size()):
			if _items[i].has("list") and bool(_items[i].get("vis", true)) \
					and selectable(_items[i]) and (n < 0 or int(_items[i]["list"]) <= want):
				_selected = i
				if n < 0:
					break
	queue_redraw()
	return true


# OURS: Tab / Shift+Tab walk the Ascension page's tabs from anywhere on it.
func _step_asc_tab(dir: int) -> void:
	if _menu != ASC_MENU:
		return
	_mouse_mode = false
	options.set_asc_tab(options.asc_tab + dir)
	if _selected >= 0 and _selected < _items.size() \
			and String(_items[_selected].get("ours", "")) == "asc_tab":
		_selected = options.asc_tab        # the tab items lead the list, in order
	_rebuild_keep()


# Screen px -> the 640x480 design units the list is laid out in.
func _design(p: Vector2) -> Vector2:
	var vp := get_viewport_rect().size
	return Vector2(p.x * 640.0 / vp.x, p.y * 480.0 / vp.y)


# The scrollbar on screen: {"track": Rect2, "thumb": Rect2} or {}. It sits a
# fixed number of glyph-pixels right of the centre, clear of the widest row.
func _bar_rects() -> Dictionary:
	if not _list_on():
		return {}
	var g: Dictionary = options.bar()
	if g.is_empty():
		return {}
	var vp := get_viewport_rect().size
	var px := glyph_px()
	var x := vp.x * 0.5 + (OM.BAR_X - 320) * px
	var out := {}
	for k in ["track", "thumb"]:
		var r: Rect2 = g[k]
		out[k] = Rect2(x, r.position.y * vp.y / 480.0, OM.BAR_W * px, r.size.y * vp.y / 480.0)
	return out


func _bar_press() -> bool:
	var r := _bar_rects()
	if r.is_empty():
		return false
	var track: Rect2 = r["track"]
	if not track.grow(4.0 * glyph_px()).has_point(_pointer):
		return false
	var thumb: Rect2 = r["thumb"]
	if thumb.has_point(_pointer) or thumb.grow_individual(4.0, 0, 4.0, 0).has_point(_pointer):
		_bar_grab_dy = (_pointer.y - thumb.position.y) * 480.0 / get_viewport_rect().size.y
	else:
		# A click on the track pages towards it.
		var n: int = OM.visible_count(options._list_h, options.list_scroll)
		if options.scroll_by(n if _pointer.y > thumb.position.y else -n):
			_rebuild_keep()
	queue_redraw()
	return true


func _bar_drag() -> void:
	var y := _pointer.y * 480.0 / get_viewport_rect().size.y
	if options.scroll_set(OM.scroll_from_bar(options._list_h, y, _bar_grab_dy)):
		_rebuild_keep()


# The selection moved: keep it inside the window.
func _reveal_selected() -> void:
	if _list_on() and _selected >= 0 and _selected < _items.size() \
			and _items[_selected].has("list"):
		if options.reveal(int(_items[_selected]["list"])):
			_rebuild_keep()


# Page Up / Down, Home, End on the list: the selection and window move together.
func _list_key(code: int) -> void:
	_mouse_mode = false
	if not _list_on() or _selected < 0 or not _items[_selected].has("list"):
		return
	var to := _selected
	match code:
		KEY_PAGEUP:
			to = options.page(_selected, -1)
		KEY_PAGEDOWN:
			to = options.page(_selected, 1)
		KEY_HOME:
			to = 0
		KEY_END:
			to = options.list_size() - 1
	# land on something selectable, searching back towards where we came from
	var dir := -1 if to >= _selected else 1
	while to > 0 and to < options.list_size() - 1 and not selectable(_items[to]):
		to += dir
	_selected = clampi(to, 0, options.list_size() - 1)
	_reveal_selected()
	_rebuild_keep()


func _update_hover(p: Vector2) -> void:
	var h := -1
	for i in range(mini(_boxes.size(), _items.size())):
		if selectable(_items[i]) and box_hit(_boxes[i], p):
			h = i
	if h != _hover:
		_hover = h
		queue_redraw()


# FUN_0045b460: type 4 opens a menu, type 5 calls its callback; on menu 13 the
# shared model performs value items, tabs, Back.
func _activate(i: int, action := 1) -> void:
	var it: Dictionary = _items[i]
	if _menu == OPTIONS_MENU or _menu == ASC_MENU:
		match options.activate(it, action):
			"tab":
				if String(it.get("ours", "")) == "asc_tab":
					_selected = options.asc_tab    # Left / Right moved the tab: follow it
					_rebuild_keep()
				elif it.has("ours"):
					_rebuild_keep()
				else:
					_rebuild()
			"back":
				_back()
		queue_redraw()
		return
	if action != 1:
		return
	if int(it["type"]) == 4:
		var sub := int(it["submenu"])
		if CONFIRM_MENUS.has(sub) or sub == OPTIONS_MENU or sub == ASC_MENU:
			_open_menu(sub)
			if sub == OPTIONS_MENU:
				chosen.emit("options")
		elif sub == LOAD_MENU or sub == SAVE_MENU:
			_open_menu(sub)
			chosen.emit(SUBMENU_ACTION[sub])
		elif SUBMENU_ACTION.has(sub):
			chosen.emit(SUBMENU_ACTION[sub])
		return
	if String(it.get("kind", "")) == "slot_row":
		_list_row[_menu] = int(it["row"])
		_list_pick(0)
		return
	match String(it.get("callback", "")):
		DEBUG_ITEM:
			_open_debug()
			return
		CB_LOAD:
			_load_selected()
			return
		CB_OK:
			_commit_name()
			return
		CB_CANCEL:
			_end_edit()
			return
	var act: String = CALLBACK_ACTION.get(String(it["callback"]), "")
	match act:
		"back":
			_back()
		"continue":
			close()
			chosen.emit("continue")
		"":
			pass
		_:
			close()
			chosen.emit(act)


# The current menu's back callback: 0x458710 closes the pause menu (the same
# path as Continue), 0x4c3800 returns an in-game submenu — the confirmations
# and Options alike — to menu 16.
func _back() -> void:
	if _menu == _root:
		close()
		chosen.emit("continue")
	else:
		_open_menu(_root)              # 0x4c3800: 16 in a level, 21 on the planet select


# ---- sliders (OptionsModel has the maths, in the art's own pixels) ---------

func _knob_w() -> int:
	return MenuStyle.knob_w(_sart) if not _sart.is_empty() else 0


func _press_slider(i: int) -> void:
	var bar: Rect2 = _boxes[i] if i < _boxes.size() else Rect2()
	var px := glyph_px()
	# The bar is drawn `px` times up; the model works in art pixels.
	var mx := int(floor((_pointer.x - bar.position.x) / px))
	if options.press_slider(_items[i], mx, 0, int(round(bar.size.x / px)), _knob_w()):
		_grab = i


func _drag(i: int) -> void:
	if i >= _items.size() or i >= _boxes.size():
		return
	var bar: Rect2 = _boxes[i]
	var px := glyph_px()
	var mx := int(floor((_pointer.x - bar.position.x) / px))
	options.drag_slider(_items[i], mx, 0, int(round(bar.size.x / px)), _knob_w())


# ---- drawing --------------------------------------------------------------

func _process(delta: float) -> void:
	if not is_open():
		return
	_sync_link()
	if _editing:
		var now := Time.get_ticks_msec()
		if now > _blink_ms + LIST_BLINK_MS:     # 0x45bfd3: `jbe`, strictly more
			_blink_ms = now
			_blink_on = not _blink_on
			queue_redraw()
	_place_viewer()
	if _fade < FADE_FULL:
		_fade = minf(FADE_FULL, _fade + FADE_RATE * delta)
		queue_redraw()


# The bank a front-end font id is really drawn from in a level: in-game font
# n of FUN_004fdbc0's switch (menus.json ingame_fonts, read from 0x4fdcab).
# Only the SPRITE kind is drawn from its own art; the single-colour kind (and
# a converter run without the table) falls back to the front-end font.
func _font(id: int):
	return MenuStyle.font(_doc, id, palette_key())


# -1 when `fe_id` is not drawn from an in-game sprite font.
static func ingame_font(doc: Dictionary, fe_id: int) -> int:
	return MenuStyle.ingame_font(doc, fe_id)


# Settings.menu_palette -> a palette_rows key (MenuStyle.palette_key).
func palette_key() -> String:
	return MenuStyle.palette_key(settings)


func glyph_px() -> float:
	return MenuStyle.glyph_px(_screen_size(), settings)


# igmslidr.spr, coloured with the same palette as the menu's fonts.
func _slider_art() -> void:
	var key := palette_key()
	if not _sart.is_empty() and key == _slider_key:
		return
	_slider_key = key
	_sart = MenuStyle.slider_art(options.fe if options != null else {}, key)


func _draw() -> void:
	if not is_open():
		return
	var vp := Vector2i(get_viewport_rect().size)
	var px := glyph_px()
	_draw_paused(vp, px)
	if EditionPrompt.is_up():
		return          # OURS (rule 5): the edition prompt replaces the list while up
	_boxes.clear()
	if _debug_open():
		return
	if _menu == ASC_MENU:
		_draw_backdrop(vp, px)
	var slots: Array = _doc.get("font_slots", [])
	var alpha := fade_alpha(_fade)
	for i in range(_items.size()):
		var it: Dictionary = _items[i]
		if it.has("vis") and not bool(it["vis"]):
			_boxes.append(Rect2())          # scrolled out of the list window
			continue
		if String(it.get("kind", "")) == "slider":
			_draw_slider(i, it, vp, px)
			continue
		if String(it.get("kind", "")) == "slot_row":
			_draw_slot_row(i, it, vp, px, alpha, slots)
			continue
		var dim := bool(it.get("disabled", false)) or String(it["kind"]) == "text"
		var style := label_style(int(it["style_select"])) if it["kind"] == "label" \
			else (9 if dim else button_style(i == _selected and not list_focused()))
		if bool(it.get("lit", false)):
			style = 0x12                   # OURS: the open tab always reads lit
		var hovered := i == _hover and _mouse_mode
		var variant := variant_for(style, _mouse_mode, hovered)
		var slot := int(it["slot"])
		var fid := int(slots[slot][variant]) if slot < slots.size() else 6
		var f = _font(fid)
		if f == null:
			_boxes.append(Rect2())
			continue
		var text: String = options.value_text(it) if it["kind"] == "value" else String(it["text"])
		var art: Vector2i = f.measure(text)
		var sz := Vector2i(int(art.x * px), int(art.y * px))
		var o := item_origin(int(it["fx"]), int(it["fy"]), sz.x, vp)
		if it.has("fx_px"):                # OURS: the Ascension tab strip, in glyph pixels
			o.x = int(vp.x * 0.5 + float(it["fx_px"]) * asc_tab_scale(Vector2(vp), px) * px - sz.x * 0.5)
		_boxes.append(Rect2(Vector2(o), Vector2(sz)))
		var a := role_alpha(fid, alpha)
		f.draw(self, Vector2(o), text, px, Color(1, 1, 1, a / 255.0))
	if _menu == ASC_MENU and _viewer == null:
		_draw_desc(vp, px, slots)
	var bar := _bar_rects()
	if not bar.is_empty():
		var thumb: Rect2 = bar["thumb"]
		MenuStyle.draw_list_bar(self, bar["track"], thumb,
			_bar_grab_dy >= 0.0 or (_mouse_mode and thumb.has_point(_pointer)), px)
	if _mouse_mode and _bar_grab_dy < 0.0:
		_update_hover(_pointer)             # the list may have scrolled under it


# One row of the list box (0x45bdd8 / 0x45c0a5). The pane goes down with the
# list's first row: FUN_00459720 draws it straight away during the layout pass,
# before the queued text, and it is not a text command, so it does not fade.
# The text: slot 1's font (variant 1 when lit), at the layout's x and top,
# clipped to the box width less both insets (and less the cursor's width
# while editing; 0x4fecd0 / 0x4feda0). The hit box (entry +0x200) is the text
# box measured in the FRONT-END font (0x4fea70 runs on variant 0's bank: its
# max glyph height, 0 for an empty string) with its right edge moved to the
# pane's right less 16 (0x45c032). The edited row's cursor "_" blinks at the
# text's end (0x45bfc1).
func _draw_slot_row(i: int, it: Dictionary, vp: Vector2i, px: float, alpha: int,
		slots: Array) -> void:
	var rec: Dictionary = it["list"]
	var fe = BitmapFont.load_font(FE_FONT_DIR, int(slots[int(it["slot"])][0])) \
		if int(it["slot"]) < slots.size() else null
	var font_h: int = fe.line_height if fe != null else 20
	var lay := slot_list_layout(rec, vp, px, font_h)
	var row := int(it["row"])
	if row == 0:
		var box: Rect2 = lay["box"]
		MenuStyle.draw_hfx_pane(self, box.position, int(lay["cols"]), int(lay["rows"]),
			px, LIST_PANE_ALPHA)
	var tops: Array = lay["tops"]
	if row >= tops.size():
		_boxes.append(Rect2())
		return
	var style := _row_style(i, it)
	var variant := variant_for(style, _mouse_mode, false)
	var slot := int(it["slot"])
	var fid := int(slots[slot][variant]) if slot < slots.size() else 1
	var f = _font(fid)
	var text := _row_text(it)
	var edited := _row_edited(it)
	var limit := int(lay["box"].size.x) - 2 * int(LIST_INSET * px)
	if edited and f != null:
		limit -= int(f.measure(LIST_CURSOR).x * px)
	while text != "" and f != null and int(f.measure(text).x * px) > limit:
		text = text.substr(0, text.length() - 1)
	var o := Vector2(float(lay["text_x"]), float(tops[row]))
	var mh: int = fe.measure(text).y if fe != null else 0
	_boxes.append(Rect2(o, Vector2(float(lay["hit_end"]) - o.x, mh * px)))
	if f == null:
		return
	var a := role_alpha(fid, alpha)
	var tint := Color(1, 1, 1, a / 255.0)
	f.draw(self, o, text, px, tint)
	if edited and _blink_on:
		f.draw(self, o + Vector2(f.measure(text).x * px, 0), LIST_CURSOR, px, tint)


# OURS: the Ascension page is far denser than the engine's one-line-per-button
# menus, so it gets a soft dark panel behind the tab strip and the list (the
# engine's menus have no backdrop at all). A feathered edge, so it reads as a
# shade over the scene rather than a box; it never touches Back.
func _draw_backdrop(vp: Vector2i, px: float) -> void:
	var r := backdrop_rect(Vector2(vp), px, _viewer != null)
	var feather := 14.0 * px
	for i in range(8):
		var g := feather * float(8 - i) / 8.0
		draw_rect(r.grow(g), Color(0, 0, 0, 0.58 / 8.0))
	draw_rect(r, Color(0, 0, 0, 0.12))


# OURS: the description strip. The hovered row's text in mouse mode (the last
# one hovered stays up while the pointer crosses the gaps between rows), the
# keyboard-selected row's otherwise; wrapped to the panel in the small face.
var _desc_text := ""


func desc_shown() -> String:
	var idx := _hover if _mouse_mode else _selected
	if idx >= 0 and idx < _items.size() and String(_items[idx].get("desc", "")) != "":
		_desc_text = String(_items[idx]["desc"])
	elif not _mouse_mode:
		_desc_text = ""
	if _desc_text != "":
		for it in _items:
			if String(it.get("desc", "")) == _desc_text and bool(it.get("vis", true)):
				return _desc_text
	_desc_text = ""
	return ""


func _draw_desc(vp: Vector2i, px: float, slots: Array) -> void:
	var text := desc_shown()
	if text == "" or slots.size() < 2:
		return
	var f = _font(int(slots[1][0]))
	if f == null:
		return
	var r := backdrop_rect(Vector2(vp), px, false)
	var margin := 24.0 * px
	var lines := wrap_text(f, text, (r.size.x - 2.0 * margin) / px)
	var k := vp.y / 480.0
	var lh := float(f.measure("Ag").y + 3) * px
	var top := float(OM.DESC_TOP) * k
	var room := float(OM.DESC_TEXT_BOTTOM - OM.DESC_TOP) * k
	var n := mini(lines.size(), maxi(1, int(room / lh)))
	if lines.size() > n:                   # a small window: end the last line "..."
		var last: String = lines[n - 1] + "..."
		var max_w := (r.size.x - 2.0 * margin) / px
		while last.contains(" ") and float(f.measure(last).x) > max_w:
			last = last.substr(0, last.rfind(" ", last.length() - 4)) + "..."
		lines[n - 1] = last
	var a := role_alpha(int(slots[1][0]), fade_alpha(_fade)) / 255.0
	for i in range(n):
		var w := float(f.measure(lines[i]).x) * px
		f.draw(self, Vector2(vp.x * 0.5 - w * 0.5, top + float(i) * lh), lines[i], px,
			Color(1, 1, 1, a * 0.85))


# Greedy word wrap in art pixels (the font's own metrics).
static func wrap_text(f, text: String, max_w: float) -> Array:
	var out: Array = []
	var line := ""
	for word in text.split(" ", false):
		var trial := word if line == "" else line + " " + word
		if line != "" and float(f.measure(trial).x) > max_w:
			out.append(line)
			line = word
		else:
			line = trial
	if line != "":
		out.append(line)
	return out


# The widest tab label's half width and the margin the panel keeps beyond the
# tab strip's ends and the scrollbar, in glyph pixels (art px at 1x).
const TAB_LABEL_HALF := 48.0
const PANEL_MARGIN := 28.0
const PANEL_TOP_PAD := 34                  # design units above the tab strip's top
const PANEL_BOTTOM := 440.0                # the viewer's panel bottom (design units)


# Half the panel's width in screen px: the list's own column, but never less
# than the tab strip (its two end labels) and the scrollbar plus a margin.
static func backdrop_half(vp: Vector2, px: float, viewer: bool) -> float:
	var tabs := float(OM.asc_tabs().size())
	var strip := ((tabs - 1.0) * 0.5 * OM.TAB_PITCH * asc_tab_scale(vp, px) \
		+ TAB_LABEL_HALF + PANEL_MARGIN) * px
	var bar := (float(OM.BAR_X + OM.BAR_W) - 320.0 + PANEL_MARGIN) * px
	var half := maxf(340.0 * px, maxf(strip, bar))
	if viewer:                             # the viewer is wider than the list
		half = maxf(half, vp.x * 0.49)
	return minf(half, vp.x * 0.5)


# The tab strip's pitch scale: 1 unless the window is too narrow for seven
# tabs plus the panel's margins (a clamp the panel then still encloses).
static func asc_tab_scale(vp: Vector2, px: float) -> float:
	var tabs := float(OM.asc_tabs().size())
	var room := vp.x * 0.5 - (TAB_LABEL_HALF + PANEL_MARGIN * 0.5) * px
	return clampf(room / (maxf(tabs - 1.0, 1.0) * 0.5 * OM.TAB_PITCH * px), 0.5, 1.0)


# The Ascension page's soft panel, in screen px.
static func backdrop_rect(vp: Vector2, px: float, viewer: bool) -> Rect2:
	var k := vp.y / 480.0
	var half := backdrop_half(vp, px, viewer)
	var top := float(OM.TAB_Y - PANEL_TOP_PAD)
	var bottom := PANEL_BOTTOM if viewer else float(OM.DESC_BOTTOM + 4)
	return Rect2(vp.x * 0.5 - half, top * k, half * 2.0, (bottom - top) * k)


# FUN_00459810, in a level: the bar from igmslidr at alpha 170 (flag 0x10),
# then the knob opaque — entry 2 lit (pointer over it, or held/selected, which
# also adds the (1, 1) offset). Placement and travel use feslider's sizes. Not
# a text command, so not faded.
func _draw_slider(i: int, it: Dictionary, vp: Vector2i, px: float) -> void:
	_slider_art()
	if not MenuStyle.slider_ok(_sart):
		_boxes.append(Rect2())
		return
	var bs: Vector2i = ((_sart["rects"] as Array)[0] as Rect2i).size
	var bsz := Vector2(bs) * px
	# 0x45d498: the BAR is what fx/fy/anchor/align place.
	var o := item_origin(int(it["fx"]), int(it["fy"]), int(bsz.x), vp)
	var bar := Rect2(Vector2(o), bsz)
	_boxes.append(bar)
	# The knob lit when the pointer is over it, or held/selected.
	var held := (_mouse_mode and _grab == i) or (not _mouse_mode and i == _selected)
	var kx := OM.knob_x(0, bs.x, _knob_w(), options.value(it))
	var kr1: Rect2i = (_sart["rects"] as Array)[1]
	var knob_box := Rect2(bar.position + Vector2(kx, 0) * px, Vector2(kr1.size) * px)
	var over := _mouse_mode and box_hit(knob_box, _pointer)
	MenuStyle.draw_slider(self, _sart, bar, options.value(it), px, over, held)


# The message line (FUN_00523200): right-aligned 2 px from the right edge, its
# bottom on the screen's, in the in-game font [0x87cbd0 + [0x8928d4]*4] drawn
# untinted (the plain vtable 0x591688). Not faded — it is not menu text.
# The routine's FIRST branch, the "Flyby mode" caption ui/MessageLayer.gd
# draws, wins when it is on: `caption_taken` is Main's question for that.
var caption_taken := Callable()


func _draw_paused(vp: Vector2i, px: float) -> void:
	if caption_taken.is_valid() and bool(caption_taken.call()):
		return
	var fid := PAUSED_FONT_BIG if vp.x * vp.y >= 0x4b000 else PAUSED_FONT_SMALL
	var f = BitmapFont.load_font(PANEL_FONT_DIR, fid)
	if f == null:
		return
	var text := String((_doc.get("strings", {}) as Dictionary).get(str(STR_PAUSED), "Paused"))
	var art: Vector2i = f.measure(text)
	var sz := Vector2(art) * px
	f.draw(self, Vector2(vp.x - sz.x - 2.0 * px, vp.y - sz.y), text, px)
