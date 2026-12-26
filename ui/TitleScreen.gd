extends Control
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
const BuildInfoScript = preload("res://BuildInfo.gd")   # OURS: the build id label
#
# THE TITLE SCREEN — the engine's FRONT END (process_fenew, game state 7),
# read out of D3DPopTB.exe by tools/convert_menus.py into
# gamedata/frontend.json + gamedata/fe_art/, on top of the menu table it
# shares with the pause menu (gamedata/menus.json). Full decode with
# addresses: docs/formats/menu-system.md §11. In brief:
#
#   * Boot (0x4a51ca): the Bullfrog logo FMV (FMV/blogo.tgq: EA TQI 320x352,
#     25 fps, 188 frames = 7.52 s; skipped by any key or button PRESS) —
#     ui/IntroFmv.gd, from the frame sequence tools/convert_fmv.py wrote;
#     docs/engine/decodes/clocks.md §5.5 — then state 7. The front end's FIRST screen is menu 20
#     (0x458a94): febackg1 — the winged-mask splash with the Bullfrog and
#     QSound marks — under three copyright paragraphs, for 5000 ms or until
#     ANY key (0x45a523), then 0x4c5cd0 opens menu 0 on febackg0.
#   * The whole front end is a 640x480x8 frame ("process_fenew(), STATE_INIT :
#     Setting 640x480x8 mode"), so it is laid out in 640x480 design pixels and
#     the finished frame is scaled to the window — the faithful equivalent of
#     the display mode switching under it. Menu items use the same rules as
#     the pause menu (`ui/PauseMenu.gd` statics): y = fy*480 >> 16, centred.
#   * Menu 0's on-open (0x4c3290) un-hides EVERY item and stacks the nine
#     buttons from 0x4aaa in steps of 0x1000; the version line ("Version 1.01
#     @ Nov 25 1998 14:19:50", a type-3 item) sits at (10, 459).
#   * Draw order (0x459100): background; the SHADOW-TEXT pass (0x4fe070); the
#     logo's shadow; the pointer's glow (mouse mode only); the text; the logo.
#     The shadows and the glow are not drawn in colour: their texels are
#     BRIGHTNESS LEVELS looked up in fefade0 (row L = colour at level L, 32 is
#     the identity) against the frame underneath (shade blit 0x459d60). And
#     every shadow is OFFSET AWAY FROM THE POINTER by (pointer - centre) >> 5
#     (0x4591ac, 0x459d00) — the front end is lit by the mouse.
#   * Mouse mode on entry (0x4587a0); a key clears it, moving the pointer sets
#     it (0x458d6d). In mouse mode the hovered item takes the highlight cut and
#     the pointer is fepointe.spr; in keyboard mode the selection is lit and
#     the pointer is hidden (0x459223..0x4592f8 pass a null sprite to
#     0x4fca00, which restores the background under the old pointer and
#     records none; the per-frame draw 0x4fd370 then draws nothing — DECODED,
#     menu-system.md §11).
#
# So the composite is done the engine's way, in palette-index space, by one
# shader: background index -> fade[shadow levels] -> fade[glow level] ->
# palette; then the text and logo are drawn over it as plain sprites, exactly
# as the 8-bit blits would. Overlapping shadows COMPOUND in the engine (each
# glyph is applied to the frame as it stands); only consecutive text lines can
# overlap (the boot screen's 20-px glyphs on a 15-px line step), so lines go
# round-robin into THREE shade maps and the shader applies whichever pair is
# present in queue order — exact (the pair rule in COMPOSITE_SHADER).
#
# Options is menu 13 (§12): four tabs whose per-frame callback (0x4c4840)
# lays out the visible items, every one drawn as "Label : <value>" or a
# feslider bar, starting from the compiled defaults (0x5a9a60).
#
# What is OURS, and labelled so:
#   * Load Game opens menu 3, the engine's save-slot list (SAVGAM slots,
#     FUN_004c4040; a pick loads the slot, 0x4c4250 / 0x4c4300 ->
#     FUN_00427730). Tutorial is 0x4c5a40 -> 0x4b1e10: level 0x4f as a single
#     level (Main). Multiplayer opens menu 4 as its on-open 0x40cf70 leaves it
#     with NO service enumerated (ours has no DirectPlay): "No multiplayer
#     services available", Play on Internet Matchup Service, Back. NOT
#     MODELLED: the Matchup button (0x40d590 sets [0x59991c] and quits through
#     0x4c3610 so the launcher can start the service) is inert. Credits is the
#     engine's (0x4c5af0 -> state 12): Main opens ui/CreditsScreen.gd and
#     reopens the title when it is dismissed (docs/formats/credits.md). Rolling Demo
#     (and the 180 s idle trigger, 0x45adb0) runs the real playlist walk —
#     ui/RollingDemo.gd — but no replay player exists, so the first GAME entry
#     fails to open and the demo ends, as the engine's does for a bad replay.
#   * New Game / Load Game draw the loading screen (ui/LoadingScreen.gd) first.
#   * New Game skips the first-run question (menu 2, gated on a bulk-loaded
#     config bit [0x895daa] & 0x40), the intro FMV (p3intro<n>.tgq) and the
#     planet select (state 10, process_pls) — it starts campaign level 1.
#   * Options (menu 13) is ui/OptionsModel.gd, shared with the in-game pause
#     menu: every value lives in Settings ([options]) and Main applies it
#     (Main._apply_option). From the front end the engine only STORES the
#     screen resolution (0x4c4f40 switches modes only in a level), so ours
#     does too. Device Selection shows the GPU. Our debug menu is NOT
#     reachable from it (key chord / `--dev`, Main.is_debug_chord).
#   * The Gamma pair is hidden: the engine shows it only with a DirectDraw
#     gamma interface, and the 1080p let's play's Graphics page has none.
#   * title_smooth: the frame is upscaled bilinear by default; the faithful
#     preset uses nearest.
#   * Undiscovered Worlds (menu 0, in Coming Soon's place): the one entry of
#     ours on the faithful menus, in both editions — see UW_CALLBACK below.
#
# Harness hooks (verification only): --title-screen shows it in a --shot run,
# --title-menu <n> / --title-tab <t> open a menu or Options tab, --title-mouse
# x,y pins the pointer (640x480 design px), --title-select <n> walks the
# keyboard selection, --title-choose <action> acts as if picked; --title-uw
# shows the Undiscovered Worlds front end (§13), --title-uw-return shows it as
# a finished UW level comes back to it (on the Single Level list).

signal chosen(action: String)
signal intro_finished
signal edition_picked(edition: String)     # OURS: ui/TitleExtras.gd

const PM = preload("res://ui/PauseMenu.gd")
const BitmapFont = preload("res://ui/BitmapFont.gd")
const OM = preload("res://ui/OptionsModel.gd")
const MenuFocus = preload("res://ui/MenuFocus.gd")  # menu +0x10 kept between openings
const MenuStyle = preload("res://ui/MenuStyle.gd")
const IntroFmv = preload("res://ui/IntroFmv.gd")
const RollingDemo = preload("res://ui/RollingDemo.gd")
const LoadingScreen = preload("res://ui/LoadingScreen.gd")
const EditionPrompt = preload("res://ui/EditionPrompt.gd")   # OURS (rule 5)
const TitleExtras = preload("res://ui/TitleExtras.gd")       # OURS: the corner switch

const FE_PATH := "res://gamedata/frontend.json"
const ART_DIR := "res://gamedata/fe_art/"
const FONT_DIR := "res://gamedata/fe_fonts/"
const W := 640
const H := 480
const BOOT_MENU := 20
const OPTIONS_MENU := 13
# What each decoded callback does here. Unlisted callbacks are inert.
const CALLBACK_ACTION := {
	"0x004c3520": "new_game",       # New Game (-> menu 2 / intro FMV / planet select)
	"0x004c5a40": "tutorial",       # state 2 on the tutorial level
	"0x004c3600": "multiplayer",    # menu 4
	"0x004c5a80": "rolling_demo",   # 0x4b36e0: play a recorded game
	"0x004c5af0": "credits",        # state 12
	"0x004c3540": "coming_soon",    # FMV/trailer.tgq
	"0x004c3610": "quit",           # menu 1 Yes: save config, set the quit bit
	"0x004c3970": "back",           # Back: the current menu's back callback
	"0x0040d590": "internet_matchup",  # menu 4: [0x59991c] = 1, then quit (0x4c3610)
}
const MULTIPLAYER_MENU := 4
# Menu 4's on-open 0x40cf70 first hides every item (`or [item], 3`, 0x40cfdb),
# then shows by the service count [0x599c34]: none -> items 1, 4, 5 (the "No
# multiplayer services available" label, Internet Matchup, Back); some ->
# items 0, 2, 3, 4, 5 (Choose Service, the list, OK, Matchup, Back).
const MP_SHOWN_NONE := [1, 4, 5]
const MP_SHOWN_SOME := [0, 2, 3, 4, 5]
const INERT := ["coming_soon", "internet_matchup"]
# The picks that build a level: the loading screen (ui/LoadingScreen.gd) is
# drawn for two frames first, because the build freezes the frame for seconds.
const LOADING_ACTIONS := ["new_game", "load_game", "uw_single_level", "uw_load_slot",
	"load_slot", "tutorial"]

# OURS — the one change to the faithful front end (CLAUDE.md rule 5,
# docs/formats/menu-system.md §11.9): menu 0's "Coming Soon" button (which
# played FMV/trailer.tgq, the trailer for this very expansion) becomes an
# "Undiscovered Worlds" button that starts or continues the expansion's
# campaign (sim/Campaign.gd UW_ORDER). In the original the expansion was a
# separate exe with its own front end; ours is one program. Only the
# button's text and callback change: its record (type, font slot, position,
# highlight/shadow/hover rules) is Coming Soon's own, so no other row moves;
# the decoded records are not edited.
const UW_CALLBACK := "ours:uw_campaign"
const UW_SLOT_CALLBACK := "0x004c3540"      # Coming Soon: ours takes its place
const UW_TITLE_FALLBACK := "Undiscovered Worlds"
const LANG_UW_PATH := "res://gamedata/lang00UW.json"
const STR_LOAD_GAME := 310
const PARAGRAPH_STACKER := "0x004c5c30"

# [0x59d104]: set once the title has opened (0x4c5cd0), so a return to the
# front end skips the boot screen. Static: survives reload_current_scene.
static var boot_done := false

# THE UNDISCOVERED WORLDS FRONT END (D3DPopTBUW.exe's own, decoded in
# docs/formats/menu-system.md §13, read by tools/convert_uw_front_end.py into
# gamedata/uw_frontend.json + gamedata/uw_fe_art/). Ours reaches it from the
# base title's Undiscovered Worlds entry (OURS, above) and draws it with this
# same screen in `uw` mode: its own records, feMD backgrounds and logo, its
# menu 0 (Single Level, Load Game, Multiplayer, Options and — OURS — Back in
# Quit's place), the Single Level list (menu 15) and the MDSGAM Load list
# (menu 3). What differs from the base front end, all decoded:
#   * menu 0's on-open 0x4fddd0 HIDES New Game, Tutorial, Rolling Demo,
#     Credits and Coming Soon (`or [rec], 3`) and stacks the other five from
#     0x4aaa — the expansion had no campaign, only Single Level;
#   * the logo is centred on row 64 (base 60) and its TM is drawn twice
#     (0x470860): at x0 + w0, and at (x0 + 270, y0 + 103) after the
#     "Undiscovered Worlds" line;
#   * the text and the logo are drawn BEFORE the pointer's glow (0x46fcaf), so
#     the glow shades them: ours puts them into palette-index space (the
#     `over` map) ahead of the glow in the composite;
#   * list panes (feboxes, FUN_00459580's 9-slice) are GHOST-blitted through
#     feghost<n> (0x459e70) — the `pane` map;
#   * every entry to state 7 after the first opens menu 15 (0x46e6ac), so a
#     finished level comes back to the Single Level list (uw_reentry_menu).
# The records' code addresses are UW ones; `uw_as_base` swaps each for its
# base twin (uw_match's routine pairing, written by the converter) so the
# decoded behaviour already modelled here — and in OptionsModel — applies.
const UW_FE_PATH := "res://gamedata/uw_frontend.json"
const UW_ART_DIR := "res://gamedata/uw_fe_art/"
const SINGLE_LEVEL_MENU := 15
const LOAD_MENU := 3
const STR_BACK := 328
const UW_ADDR_FIELDS := ["callback", "pick", "on_open", "get", "set", "refresh", "activate"]
# The three UW callbacks with no base twin: New Game 0x4fdf20 (first-run
# test, 0x43bac0, state 10 — hidden by menu 0's on-open, never reachable),
# Coming Soon 0x4fdfe0 (hidden too) and Multiplayer 0x4fe080 (menu 4).
const UW_ONLY_ACTION := {"0x004fdf20": "new_game", "0x004fdfe0": "coming_soon",
	"0x004fe080": "multiplayer"}
# The base twins of the UW list menus' callbacks (menu-system.md §6.1, §13).
const SINGLE_LEVEL_START := "0x004c46f0"   # UW 0x4ff5e0 -> 0x4ac5a0, state 2
const LOAD_BUTTON := "0x004c4300"          # UW 0x4ff100: load row +0x24
# OURS: the UW menu 0's Quit (menu 1 "Quit?" -> Yes 0x4fe090, which ended the
# separate program) becomes Back, to the base title: the record keeps its
# type, row, font slot and style; only its text (lang 328 "Back") and its
# action change. ESC on UW menu 0 does the same (the UW exe's own menu-0 back,
# 0x4fe1c0, does nothing at its boot).
const UW_BACK_CALLBACK := "ours:uw_back"
# OURS, ASCENSION EDITION ONLY: "Single Level (Ascension)" on the UW menu 0,
# right after Single Level — the expansion's twelve worlds as a solar system
# that opens them in order (ui/UwSolarSystem.gd, docs/ascension/README.md
# "Undiscovered Worlds solar system"). Built from Single Level's own record
# (font slot, style, alignment), one row step below it; the rows after it move
# down one step. The FAITHFUL edition's UW menu 0 keeps exactly the decoded
# rows (menu0_open), so nothing of ours is added to a faithful menu.
const UwSolarSystem = preload("res://ui/UwSolarSystem.gd")
const UW_SOLAR_CALLBACK := "ours:uw_solar"
const UW_SOLAR_TEXT := "Single Level (Ascension)"
const UW_SINGLE_LEVEL_ITEM := 11           # menu 0's Single Level record (menu0_open rows[0])
# Set while the UW solar system is the screen a UW level returns to (it was
# started from there); Back / ESC on the screen, or a start from the plain
# list, clear it. Static: survives the scene reload a level is.
static var uw_solar := false
const DOUBLE_CLICK_MS := 500             # GetDoubleClickTime, as PauseMenu

# The UW front end is the one showing, or the one a UW level returns to.
# Static: survives the scene reload a level is.
static var uw_mode := false
var uw := false
var picked_level := 0          # the Single Level pick (its number 01..12)
var picked_path := ""          # the Load list's pick (an MDSGAM slot file)
var slot_source := Callable()  # harness/test: (for_load) -> rows; else _load_rows
var _uw_slot_prefix := "MDSGAM"
var _art_dir := ART_DIR
var _list_row := {}            # per list menu: record +0x24 (selected row)
var _list_top := {}            # +0x3c (first row shown)
var _list_focus := {}          # menu +0x14 holds the list (Tab)
var _row_hover := -1
var _last_press_ms := -1000000
var _pane: Image
var _pane_tex: ImageTexture
var _over: Image
var _over_tex: ImageTexture
var _over_key := ""
var _pane_key := ""
var _raw_fonts := {}           # font id -> raw index Image (UW over map)
var _logo_raw: Image
var _boxes_raw: Image          # feboxes.spr, raw texels (the pane)
var _pane_rect: Array = []     # [Rect2 box, cols, rows] of the shown list

var settings = null
# OURS (rule 5): Main's check before Load Game / Undiscovered Worlds continue a
# campaign or the UW Load list opens a slot — false when that campaign was started under the other edition, in
# which case Main has put up ui/EditionPrompt.gd and the menu stays as it was.
var load_guard := Callable()
var _extras = null                    # OURS: ui/TitleExtras.gd
var debug_menu = null                 # OURS: Main's DebugMenu, from Options
var options = null                    # ui/OptionsModel.gd: menu 13's values
var _fe := {}
var _menus := {}
var _slots: Array = []
var _strings := {}                    # menus.json "strings" (lang00 by id)
var _font_meta := {}                  # fonts.json "fonts"
var _menu := -1
var _items: Array = []
var _selected := -1
var _hover := -1
var _mouse_mode := true
var _pointer := Vector2(-1.0, -1.0)   # design px; outside = no pointer
var _light := Vector2.ZERO            # [0xa69070]: last pointer in mouse mode
var _pinned := false                  # a harness pinned the pointer
var _screen_ms := 0.0
var _glow_ms := 0.0
var _glow_frame := 0
var _cmds: Array = []                 # the text queue, see _layout
var _boxes: Array = []
var _shade_key := ""

var _vp: SubViewport
var _bg: ColorRect
var _fg: Control
var _view: TextureRect
var _text: Control               # smooth lettering, over the frame
var _mat: ShaderMaterial
var _maps: Array = []                 # 3 x Image (R = level, A = present)
var _map_tex: Array = []
var _shadow_img := {}                 # shadow font id -> raw index Image
var _logo_shadow: Image
var _logo_tex: Texture2D
var _logo_rects: Array = []
var _glow_rects: Array = []
var _bg_index := -1
var _cursor_scale := 0.0
var _grab := -1                       # the slider whose knob is held
var _bar_grab_dy := -1.0              # OURS: the Ascension list's scrollbar thumb is held this far below its top
var _slider_tex: Texture2D
var _slider_rects: Array = []
var _slider_draws: Array = []         # this frame's sliders, for _draw_fg
var _intro = null                     # ui/IntroFmv.gd while the boot logo plays
var _loading = null                   # ui/LoadingScreen.gd once a launch is picked
# The Rolling Demo (ui/RollingDemo.gd). `demo_loader` is the replay player's
# seam: Callable(game) -> bool. Unset, a GAME entry fails to open and the demo
# ends, exactly as the engine's does for a replay it cannot load.
var demo = null
var demo_loader: Callable = Callable()
var _idle_at := 0                     # [0x749e00]: ms of the last key / pointer move
var _idle_limit := RollingDemo.IDLE_MS


# ---- the decoded rules, static so the suite can pin them -----------------

# Whether a launch shows the front end at all. Harness runs (--shot), and any
# flag that names a level or the campaign, go straight into the game — every
# screenshot in the project depends on that. `--title-screen` forces it (a
# harness shot OF the title).
static func should_show(args: PackedStringArray, enabled: bool, passed: bool,
		have_data: bool) -> bool:
	if not have_data or passed:
		return false
	if "--title-screen" in args:
		return true
	for a in ["--shot", "--level", "--campaign", "--new-campaign", "--uw-campaign"]:
		if a in args:
			return false
	return enabled


# The pointer-lit shadow offset (0x459d00 / 0x4591ac): a sprite of size `sz`
# whose top-left is `at` is drawn at at - ((light - sz/2 - at) >> 5), each
# axis on its own, with an ARITHMETIC shift (floor for negatives).
static func shadow_at(at: Vector2i, sz: Vector2i, light: Vector2i, shift := 5) -> Vector2i:
	var dx := (light.x - (sz.x >> 1) - at.x) >> shift
	var dy := (light.y - (sz.y >> 1) - at.y) >> shift
	return Vector2i(at.x - dx, at.y - dy)


# FUN_004febc0, the word wrap. The width starts at the font's WIDEST glyph
# (descriptor +0x24) and characters are taken while it is below `wrap`; the
# line breaks at the LAST break character taken (space - , . : ; — 0x493230,
# Latin languages), which is DROPPED; with none, the line is hard-cut.
# Returns the lines.
static func wrap_lines(text: String, advance: Callable, max_w: int, wrap: int,
		max_chars := 0x100) -> PackedStringArray:
	var out := PackedStringArray()
	var s := text
	while true:
		var w := max_w
		var i := 0
		var brk := -1
		while i < s.length() and w < wrap and i < max_chars:
			var c := s.unicode_at(i)
			w += int(advance.call(c))
			if c in [0x20, 0x2d, 0x2c, 0x2e, 0x3a, 0x3b]:
				brk = i
			i += 1
		if i >= s.length():
			out.append(s)
			break
		if brk < 0:
			out.append(s.substr(0, i))
			s = s.substr(i)
		else:
			out.append(s.substr(0, brk))
			s = s.substr(brk + 1)
		if s.is_empty():
			break
	return out


# 0x4c5c30, the boot screen's paragraph stacker: every later label moves to
# fy = ((next_y + gap) << 16) / 480, truncating like `idiv`.
static func stacked_fy(next_y: int, gap := 10) -> int:
	return ((next_y + gap) << 16) / 480


# The type-3 version line (0x4c3690): swprintf("%s %d.%02d @ %s %s", ...).
static func version_text(vl: Dictionary) -> String:
	var v: Array = vl.get("version_default", [1, 1])
	return "%s %d.%02d @ %s %s" % [String(vl.get("label", "Version")), int(v[0]),
		int(v[1]), String(vl.get("date", "")), String(vl.get("time", ""))]


# OURS: the entry's text. lang00UW string 0 is the expansion's product title
# ("Populous: The Beginning Undiscovered Worlds", the caption of its message
# boxes, text-data.md); the menu shows it without the base game's name, which
# the title screen's logo already carries. The literal if the table is absent.
static func uw_title(path := LANG_UW_PATH) -> String:
	var d := load_json(path)
	var st: Array = d.get("strings", [])
	if st.is_empty():
		return UW_TITLE_FALLBACK
	var t := String(st[0]).strip_edges()
	for pre in ["Populous: The Beginning", "Populous The Beginning"]:
		if t.begins_with(pre):
			t = t.substr(pre.length()).strip_edges().trim_prefix(":").trim_prefix("-").strip_edges()
	return t if t != "" else UW_TITLE_FALLBACK


# OURS: menu 0's items with Coming Soon's button turned into the
# Undiscovered Worlds entry (same record, our text and callback); nothing
# else changes. Returns a new array; `items` is not modified.
static func with_uw_entry(items: Array, text: String) -> Array:
	var out: Array = []
	for i in range(items.size()):
		var it: Dictionary = (items[i] as Dictionary).duplicate()
		if String(it.get("callback", "")) == UW_SLOT_CALLBACK:
			it["id"] = -1
			it["text"] = text
			it["callback"] = UW_CALLBACK
			it["ours"] = "uw_campaign"
		out.append(it)
	return out


# What a type-5 button does here: its decoded callback's action, or OURS.
static func action_for(it: Dictionary) -> String:
	var cb := String(it.get("callback", ""))
	if cb == UW_CALLBACK:
		return "uw_front_end"                     # OURS
	if cb == UW_BACK_CALLBACK:
		return "uw_back"                          # OURS
	if cb == UW_SOLAR_CALLBACK:
		return "uw_solar"                         # OURS (Ascension only)
	if it.has("uw_callback") and UW_ONLY_ACTION.has(String(it["uw_callback"])):
		return String(UW_ONLY_ACTION[String(it["uw_callback"])])
	if bool(it.get("uw", false)):
		if cb == SINGLE_LEVEL_START:
			return "uw_single_level"
		if cb == LOAD_BUTTON:
			return "uw_load_slot"
	if cb == LOAD_BUTTON:
		return "load_slot"                        # menu 3's Load, 0x4c4300
	return String(CALLBACK_ACTION.get(cb, ""))


# Menu 4's items as 0x40cf70 leaves them for `services` enumerated services:
# the record indices it shows, in record order (types 2, 5 and 6 only).
static func multiplayer_shown(recs: Array, services: int) -> Array:
	var keep: Array = MP_SHOWN_SOME if services > 0 else MP_SHOWN_NONE
	var out: Array = []
	for k in range(recs.size()):
		if k in keep:
			out.append(k)
	return out


# ---- the Undiscovered Worlds front end (§13) ---------------------------------

static func uw_have_data() -> bool:
	return FileAccess.file_exists(UW_FE_PATH) and have_data()


# The UW records with every code address replaced by its base twin (the
# original kept as uw_<field>), and `uw` marked, so the base tables apply.
static func uw_as_base(menus: Array, twins: Dictionary) -> Array:
	var out: Array = []
	for m in menus:
		var mm: Dictionary = (m as Dictionary).duplicate(true)
		var items: Array = []
		for r in mm.get("items", []):
			var it: Dictionary = (r as Dictionary).duplicate(true)
			it["uw"] = true
			for f in UW_ADDR_FIELDS:
				if it.has(f):
					var a := String(it[f])
					it["uw_" + f] = a
					var tw = twins.get(a, null)
					if tw != null:
						it[f] = String(tw)
			items.append(it)
		mm["items"] = items
		var back := String(mm.get("back", ""))
		mm["uw_back"] = back
		if twins.get(back, null) != null:
			mm["back"] = String(twins[back])
		out.append(mm)
	return out


# process_fenew's UW-only re-entry branch (0x46e6ac, oracle uw_fe_reentry):
# after the set-up, a non-network entry with the first-entry flag [0x5a4d4c]
# already spent opens menu 15; one with it still set spends it. Returns
# [menu opened or -1, the flag afterwards].
static func uw_reentry_menu(network: bool, first_flag: int) -> Array:
	if network:
		return [-1, first_flag]
	if first_flag == 0:
		return [SINGLE_LEVEL_MENU, 0]
	return [-1, 0]


# Menu 0 of the UW front end: the on-open's hides and rows (0x4fddd0), the
# version line, and Quit turned into OURS Back. `menu0` is the translated
# record list, `open` uw_frontend.json's menu0_open.
static func uw_menu0_items(menu0: Array, open: Dictionary, strings: Dictionary,
		vl := {}, ascension := false) -> Array:
	var hide: Array = []
	for h in open.get("hide", []):
		hide.append(int(h))           # JSON numbers arrive as floats
	var rows := {}
	var order: Array = []
	for r in open.get("rows", []):
		rows[int(r[0])] = int(r[1])
		order.append(int(r[0]))
	# OURS (Ascension only): room for the solar row after Single Level — every
	# row below it one row step (the on-open's own spacing) further down.
	var step := 0
	if ascension and order.size() >= 2 and rows.has(UW_SINGLE_LEVEL_ITEM):
		step = rows[order[1]] - rows[order[0]]
		for k2 in order:
			if rows[k2] > rows[UW_SINGLE_LEVEL_ITEM]:
				rows[k2] += step
	var out: Array = []
	for k in range(menu0.size()):
		var r: Dictionary = menu0[k]
		var t := int(r.get("type", 0))
		if t == 3:
			# The version line (0x4fe120): "Version 1.02 @ Feb 19 1999 11:11:36".
			var v := OM.item_from(vl if not vl.is_empty() else r)
			v["kind"] = "text"
			v["text"] = version_text(vl)
			v["uw"] = true
			out.append(v)
			continue
		if t != 2 and t != 4 and t != 5:
			continue
		if hide.has(k):
			continue                  # `or [rec], 3`: not drawn, not selectable
		var it := uw_item(r)
		if rows.has(k):
			it["fy"] = rows[k]
		if t == 4 and int(r.get("submenu", -1)) == 1:
			# OURS: Quit -> Back (to the base title), same record otherwise.
			it["type"] = 5
			it["id"] = STR_BACK
			it["text"] = String(strings.get(str(STR_BACK), "Back"))
			it["callback"] = UW_BACK_CALLBACK
			it["ours"] = "uw_back"
		out.append(it)
		if step != 0 and k == UW_SINGLE_LEVEL_ITEM:
			var sol := uw_item(r)
			sol["type"] = 5
			sol["submenu"] = -1
			sol["id"] = -1
			sol["text"] = UW_SOLAR_TEXT
			sol["fy"] = int(it["fy"]) + step
			sol["callback"] = UW_SOLAR_CALLBACK
			sol["uw_callback"] = ""
			sol["ours"] = "uw_solar"
			out.append(sol)
	return out


# OM.item_from, keeping the UW marks action_for reads.
static func uw_item(r: Dictionary) -> Dictionary:
	var it := OM.item_from(r)
	it["uw"] = true
	it["uw_callback"] = String(r.get("uw_callback", ""))
	return it


# The Single Level list's rows as the engine builds them (§13: the scan with
# its remap, the probe's filter, the formatter's labels), written by the
# converter from the shipped LEVLUW: [{level, number, text}].
static func uw_single_levels(fe: Dictionary) -> Array:
	return (fe.get("single_level", {}) as Dictionary).get("list", [])


# Menu 0's rows: its on-open callback's own (list index, fy) pairs.
static func title_rows(fe: Dictionary) -> Dictionary:
	var out := {}
	for r in fe.get("menu0_rows", []):
		out[int(r[0])] = int(r[1])
	return out


# Menu 13's per-frame layout lives in ui/OptionsModel.gd (shared in-game).
static func options_rows(opt: Dictionary, recs: Array, tab: int, gamma := false) -> Array:
	return OM.options_rows(opt, recs, tab, gamma)


# ---- setup ----------------------------------------------------------------

static func load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d if d is Dictionary else {}


static func have_data() -> bool:
	return FileAccess.file_exists(FE_PATH) and FileAccess.file_exists(PM.MENUS_PATH)


func _ready() -> void:
	# Entering the front end runs the menu set-up FUN_00458790 (0x457cb0),
	# whose FUN_00459f40 puts every menu back on its first item.
	MenuFocus.reset()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	process_mode = Node.PROCESS_MODE_ALWAYS
	_fe = load_json(FE_PATH)
	var doc := PM.load_menus()
	for m in doc.get("menus", []):
		_menus[int(m.get("index", -1))] = m
	_slots = doc.get("font_slots", [])
	_strings = doc.get("strings", {})
	_font_meta = load_json(FONT_DIR.path_join("fonts.json")).get("fonts", {})
	if options == null:
		options = OM.new()
		options.settings = settings
	options.load_data(doc, _fe)
	var black := ColorRect.new()
	black.color = Color.BLACK
	black.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(black)
	_build_viewport()
	_load_art()
	var a := LaunchArgs.user_args()
	for i in range(a.size() - 1):
		if a[i] == "--title-mouse":
			var xy := a[i + 1].split(",")
			if xy.size() == 2:
				_pointer = Vector2(float(xy[0]), float(xy[1]))
				_light = _pointer
				_pinned = true
	if "--shot" in a and not _pinned:
		# A harness has no pointer: pin it so a shot never depends on where the
		# developer's mouse rests (CLAUDE.md, edge scroll). Nothing is hovered
		# and no glow drawn; the shadows are lit from the frame's centre, where
		# they barely move (HARNESS ONLY — in the engine light and pointer are
		# one position, [0xa69070]).
		_pinned = true
		_light = Vector2(W >> 1, H >> 1)
	var start := BOOT_MENU if not boot_done else 0
	for i in range(a.size() - 1):
		if a[i] == "--title-menu":
			start = int(a[i + 1])
	# The UW front end: back from a UW level (uw_mode, Main), or a harness
	# shot of it (--title-uw: entered from the base title; --title-uw-return:
	# as a finished level comes back).
	var uw_return := uw_mode or "--title-uw-return" in a
	if (uw_return or "--title-uw" in a) and uw_have_data():
		boot_done = true
		_enter_uw(uw_return)
		if start != 0 and start != BOOT_MENU:
			_open_menu(start)
	elif start == BOOT_MENU and not _fe.get("boot_screens", []).is_empty():
		_open_menu(BOOT_MENU)
	else:
		_open_title()
		if start != 0:
			_open_menu(start)
	for i in range(a.size() - 1):
		if a[i] == "--title-tab" and _menu == OPTIONS_MENU:
			options.tab = int(a[i + 1])
			_items = options.items()
			_select_first()
	# Harness: the Ascension Graphics list (see PauseMenu's --pause-scroll).
	for i in range(a.size() - 1):
		if a[i] == "--title-scroll" and _menu == OPTIONS_MENU:
			options.scroll_set(int(a[i + 1]))
			_items = options.items()
	for i in range(a.size() - 1):
		# Harness: act as if an item had been picked (new_game, load_game...),
		# so a shot can follow the title into the game.
		if a[i] == "--title-choose":
			call_deferred("_choose", a[i + 1])
	for i in range(a.size() - 1):
		if a[i] == "--title-select":
			_mouse_mode = false
			for _k in range(int(a[i + 1])):
				_step_selection(1)
	for i in range(a.size() - 1):
		if a[i] == "--title-idle":
			_idle_limit = int(a[i + 1])     # verification: a shorter clock
	_idle_at = Time.get_ticks_msec()
	get_viewport().size_changed.connect(_fit)
	_fit()
	var want_intro := start == BOOT_MENU and not boot_done and IntroFmv.should_play(
			a, settings.intro_fmv if settings != null else true, IntroFmv.have_data())
	if want_intro:
		_play_intro(a)
	if "--title-loading" in a:
		_show_loading()


# OURS, not the original's: the build id (git short hash + date) small in the
# bottom-right corner, so a tester's screenshot says which build it is. A plain
# overlay Label above the composited front end: it draws nothing into the
# faithful menu's own layout and takes no input. Absent in a dev checkout
# (BuildInfo reads "dev"), so developer screenshots of the title are unchanged.
func _add_build_label() -> void:
	var text: String = BuildInfoScript.label()
	if text == "dev":
		return
	var l := Label.new()
	l.name = "BuildId"
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", Color(1, 1, 1, 0.55))
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	l.add_theme_constant_override("shadow_offset_x", 1)
	l.add_theme_constant_override("shadow_offset_y", 1)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_MINSIZE, 8)
	l.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	l.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(l)


# OURS: the edition switch and the Debug menu link (ui/TitleExtras.gd), an overlay
# in the corner of the main menu. No faithful menu gains an item.
func _add_extras() -> void:
	if settings == null or not TitleExtras.wanted(LaunchArgs.user_args()):
		return
	_extras = TitleExtras.new()
	_extras.edition = String(settings.edition)
	_extras.visible = false
	_extras.edition_picked.connect(func(ed: String) -> void: edition_picked.emit(ed))
	_extras.debug_asked.connect(func() -> void:
		if debug_menu != null and not debug_menu.visible:
			debug_menu.toggle())
	add_child(_extras)


func _show_extras() -> void:
	if _extras != null:
		_extras.visible = _menu == 0 and not uw and _intro == null and _loading == null \
			and not (debug_menu != null and debug_menu.visible) and not EditionPrompt.is_up()


func _exit_tree() -> void:
	Input.set_custom_mouse_cursor(null)
	if Input.mouse_mode == Input.MOUSE_MODE_HIDDEN:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _build_viewport() -> void:
	_vp = SubViewport.new()
	_vp.size = Vector2i(W, H)
	_vp.disable_3d = true
	_vp.transparent_bg = false
	_vp.gui_disable_input = true
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	add_child(_vp)
	_bg = ColorRect.new()
	_bg.size = Vector2(W, H)
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sh := Shader.new()
	sh.code = COMPOSITE_SHADER
	_mat = ShaderMaterial.new()
	_mat.shader = sh
	_bg.material = _mat
	_vp.add_child(_bg)
	_fg = Control.new()
	_fg.size = Vector2(W, H)
	_fg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fg.draw.connect(_draw_fg)
	_vp.add_child(_fg)
	_view = TextureRect.new()
	_view.texture = _vp.get_texture()
	_view.stretch_mode = TextureRect.STRETCH_SCALE
	_view.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_view)
	_text = Control.new()
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_text.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_text.draw.connect(_draw_text)
	_view.add_child(_text)
	_add_build_label()
	_add_extras()
	for k in range(3):
		var img := Image.create(W, H, false, Image.FORMAT_RGBA8)
		_maps.append(img)
		var t := ImageTexture.create_from_image(img)
		_map_tex.append(t)
		_mat.set_shader_parameter("shade%d" % k, t)


func _art_image(name: String) -> Image:
	var img := Image.load_from_file(_art_dir.path_join(name))
	if img != null and not img.is_empty():
		img.convert(Image.FORMAT_RGBA8)
	return img


func _bank_rects(key: String) -> Array:
	var out: Array = []
	var b: Dictionary = (_fe.get("art", {}) as Dictionary).get("banks", {}).get(key, {})
	var rd: Dictionary = b.get("rects", {})
	for i in range(rd.size()):
		var r: Array = rd.get(str(i), [0, 0, 0, 0])
		out.append(Rect2i(int(r[0]), int(r[1]), int(r[2]), int(r[3])))
	return out


func _load_art() -> void:
	var art: Dictionary = _fe.get("art", {})
	var pal := _art_image("pal0.png")
	# The logo and pointer are COLOURED sprites: indices through fepal0.
	var logo := _art_image("logo.png")
	if logo != null and pal != null:
		_logo_tex = ImageTexture.create_from_image(_colour(logo, pal))
	_logo_rects = _bank_rects("logo")
	# The sliders' bar, knob and lit knob (feslider.spr, FUN_00459810).
	var slider := _art_image("slider.png")
	if slider != null and pal != null:
		_slider_tex = ImageTexture.create_from_image(_colour(slider, pal))
	_slider_rects = _bank_rects("slider")
	_logo_shadow = _art_image("logo_shadow.png")
	_boxes_raw = _art_image("boxes.png")   # the list pane (both front ends)
	if uw:
		_logo_raw = logo
	var glow := _art_image("glow.png")
	_glow_rects = _bank_rects("glow")
	if glow != null:
		_mat.set_shader_parameter("glow", ImageTexture.create_from_image(glow))
	# The shadow fonts are SHADE banks too: their texels are fade levels.
	for id in [5, 10]:
		var m: Dictionary = _font_meta.get(str(id), {})
		var img := Image.load_from_file(FONT_DIR.path_join(String(m.get("image", ""))))
		if img != null and not img.is_empty():
			img.convert(Image.FORMAT_RGBA8)
			_shadow_img[id] = img
	if art.is_empty():
		push_warning("TitleScreen: no gamedata/frontend.json art — run tools/convert_menus.py")


static func _colour(img: Image, pal_img: Image) -> Image:
	var pal := PackedColorArray()
	for i in range(256):
		pal.append(pal_img.get_pixel(i, 0))
	return BitmapFont.colour_indexed(img, pal)


# 0x459940 loads a background row and then, every time, draws the loading
# screen without its line (0x459b31) before installing the palette — so each
# load (the front end's entry, 0x45883d; the boot screen, 0x4c5b7b; the boot
# screen's end, 0x4c5cdc) presents one frame of the bare logo.
func _set_background(n: int) -> void:
	_flash_logo()
	if n == _bg_index:
		return
	_bg_index = n
	for b in (_fe.get("art", {}) as Dictionary).get("backgrounds", []):
		if int(b.get("index", -1)) != n:
			continue
		for pair in [["back", "image"], ["palette", "palette"], ["fade", "fade"], ["ghost", "ghost"]]:
			if not b.has(pair[1]):
				continue                  # base rows carry no ghost table
			var img := _art_image(String(b[pair[1]]))
			if img != null:
				_mat.set_shader_parameter(pair[0], ImageTexture.create_from_image(img))


# ---- menus ----------------------------------------------------------------

# Into the UW front end (§13). `from_level`: a UW level just ended (the
# first-entry flag [0x5a4d4c] is spent), so the re-entry rule opens menu 15
# over menu 0; from the base title it is the program's first entry, menu 0.
func _enter_uw(from_level: bool) -> void:
	var u := load_json(UW_FE_PATH)
	if u.is_empty():
		return
	uw = true
	uw_mode = true
	# The engine constants the UW routines share with the base (their twins
	# are byte-identical: the shadow shift, the glow clock, the Options layout
	# in a Western language, the compiled defaults) come from frontend.json.
	var fe := u.duplicate()
	var base_fe := load_json(FE_PATH)
	for k in base_fe:
		if not fe.has(k):
			fe[k] = base_fe[k]
	fe["logo_centre_y"] = int((u.get("logo", {}) as Dictionary).get("centre_y", 64))
	fe["menu0_rows"] = (u.get("menu0_open", {}) as Dictionary).get("rows", [])
	fe["boot_screens"] = []
	_fe = fe
	var menus := uw_as_base(u.get("menus", []), u.get("callback_twins", {}))
	_menus.clear()
	for m in menus:
		_menus[int(m.get("index", -1))] = m
	var doc := PM.load_menus().duplicate()
	doc["menus"] = menus
	options.load_data(doc, _fe)
	# UW's Load lists its own MDSGAM slots (0x4fedb0), never SAVGAM.
	_uw_slot_prefix = String((u.get("load", {}) as Dictionary).get("slot_prefix", "MDSGAM"))
	_switch_art(UW_ART_DIR)
	_list_row.clear()
	_list_top.clear()
	_list_focus.clear()
	var t: Dictionary = _fe.get("title", {"background": 0, "menu": 0})
	_set_background(int(t.get("background", 0)))
	_open_menu(int(t.get("menu", 0)))
	var r := uw_reentry_menu(false, 0 if from_level else 1)
	if not uw_solar_return(from_level, settings) and int(r[0]) >= 0:
		_open_menu(int(r[0]))
	print("TITLE uw front end (%s)" % ("return" if from_level else "entry"))


# OURS (Ascension): a UW level started from the solar system comes back to it,
# over menu 0, instead of the Single Level list (Main opens the screen when it
# sees this). Only in the Ascension edition, which is the only one that shows
# the solar row; anything else clears the mark.
static func uw_solar_return(from_level: bool, s) -> bool:
	if not uw_solar:
		return false
	if not from_level or s == null or String(s.edition) != "ascension":
		uw_solar = false
		return false
	return true


# The loading frame _show_loading put up for a step that did not reload the
# scene (the UW solar system's first map build) comes down again.
func hide_loading() -> void:
	if _loading != null:
		_loading.queue_free()
		_loading = null


# OURS: Back (or ESC) on the UW menu 0 — to the base title's menu 0.
func _leave_uw() -> void:
	uw = false
	uw_mode = false
	_fe = load_json(FE_PATH)
	_menus.clear()
	var doc := PM.load_menus()
	for m in doc.get("menus", []):
		_menus[int(m.get("index", -1))] = m
	options.load_data(doc, _fe)
	_switch_art(ART_DIR)
	_mat.set_shader_parameter("pane_on", false)
	_mat.set_shader_parameter("over_on", false)
	_open_title()
	print("TITLE base front end (back from Undiscovered Worlds)")


func _switch_art(dir: String) -> void:
	_art_dir = dir
	_bg_index = -1
	_raw_fonts.clear()
	_over_key = ""
	_pane_key = ""
	_shade_key = ""
	_cursor_scale = 0.0
	MenuFocus.reset()
	_load_art()
	_update_cursor()

# 0x4c5cd0: background 0 and menu 0, and the boot screen is never shown again.
func _open_title() -> void:
	boot_done = true
	var t: Dictionary = _fe.get("title", {"background": 0, "menu": 0})
	_set_background(int(t.get("background", 0)))
	_open_menu(int(t.get("menu", 0)))


# The Bullfrog logo movie, before the boot screen (0x4a51ca). The boot screen
# is already built underneath; its 5 s clock restarts when the movie ends.
func _play_intro(args: PackedStringArray) -> void:
	_intro = IntroFmv.new()
	_intro.smooth = settings == null or settings.title_smooth
	var i := args.find("--intro-frame")
	if i >= 0 and i + 1 < args.size():
		_intro.pinned_frame = maxi(1, int(args[i + 1]))
	_intro.finished.connect(_on_intro_finished)
	add_child(_intro)


func intro_active() -> bool:
	return _intro != null


func _on_intro_finished(_skipped: bool) -> void:
	if _intro != null:
		_intro.queue_free()
		_intro = null
	_screen_ms = 0.0
	_idle_at = Time.get_ticks_msec()
	intro_finished.emit()
	_fg.queue_redraw()


var _flash = null

func _flash_logo() -> void:
	if _flash != null or not LoadingScreen.have_data():
		return
	_flash = LoadingScreen.new()
	_flash.show_text = LoadingScreen.text_at(0x459b31)
	_flash.smooth = settings == null or settings.title_smooth
	add_child(_flash)
	_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE   # after its _ready
	await get_tree().process_frame      # presented once, then gone
	if is_instance_valid(_flash):
		_flash.queue_free()
	_flash = null


func _show_loading() -> void:
	if _loading != null or not LoadingScreen.have_data():
		return
	_loading = LoadingScreen.new()
	_loading.smooth = settings == null or settings.title_smooth
	add_child(_loading)


# The idle trigger (0x45adb0): menus 0 / 1, no game open, the clock past
# 180000 ms. Fires once; the demo's end returns to the front end, whose entry
# restarts the clock.
func _check_idle() -> void:
	if _intro != null or _loading != null or (demo != null and demo.running):
		return
	var now := Time.get_ticks_msec()
	if RollingDemo.idle_fires(_menu, false, now, _idle_at, _idle_limit):
		print("ROLLING_DEMO idle trigger after %d ms on menu %d" % [now - _idle_at, _menu])
		start_demo()


# 0x4c5a80 -> 0x4b36e0: parse the playlist and begin its first entry.
func start_demo() -> void:
	demo = RollingDemo.new()
	demo.loader = demo_loader
	demo.reparse = RollingDemo.load_playlist
	var list := RollingDemo.load_playlist()
	print("ROLLING_DEMO start: %d playlist entries" % list.size())
	var ok: bool = demo.start(list)
	for st in demo.steps:
		print("ROLLING_DEMO %s" % st)
	if ok:
		chosen.emit("rolling_demo")
	else:
		print("ROLLING_DEMO ended (no replay could be opened) - back to the title")
	_idle_at = Time.get_ticks_msec()


func current_menu() -> int:
	return _menu


func _open_menu(idx: int) -> void:
	_menu = idx
	_screen_ms = 0.0
	if idx == OPTIONS_MENU:
		options.open()                # 0x4c47f0: Options always opens on Game
	_items = _build_items(idx)
	_select_first()
	_hover = -1
	_grab = -1
	_shade_key = ""
	if idx == BOOT_MENU:
		var bs: Array = _fe.get("boot_screens", [])
		if not bs.is_empty():
			_set_background(int(bs[0].get("background", 1)))
	print("TITLE menu %d (%d items)" % [idx, _items.size()])
	_fg.queue_redraw()


func _select_first() -> void:
	_selected = -1
	# Menu record +0x10 survives the opening (MenuFocus, menu-system.md 6.1).
	var kept := MenuFocus.find(_menu, _items)
	if kept >= 0 and _sel(_items[kept]):
		_selected = kept
		return
	for i in range(_items.size()):
		if _sel(_items[i]):
			_selected = i
			break


# FUN_00459f40's selectable rule (OptionsModel.selectable).
static func _sel(it: Dictionary) -> bool:
	return OM.selectable(it)


func _build_items(idx: int) -> Array:
	var out: Array = []
	if idx == OPTIONS_MENU:
		return options.items()
	if idx == BOOT_MENU:
		var bs: Array = _fe.get("boot_screens", [])
		for r in (bs[0].get("labels", []) if not bs.is_empty() else []):
			out.append(_item_from(r))
		return out
	var m: Dictionary = _menus.get(idx, {})
	if uw:
		if idx == 0:
			return uw_menu0_items(m.get("items", []), _fe.get("menu0_open", {}),
				{str(STR_BACK): _back_text()}, _fe.get("version_label", {}),
				settings != null and String(settings.edition) == "ascension")
		if idx == SINGLE_LEVEL_MENU or idx == LOAD_MENU:
			return _list_items(idx, m.get("items", []))
		var gen: Array = []
		for r in m.get("items", []):
			var tt := int(r.get("type", 0))
			if (tt == 2 or tt == 4 or tt == 5) and not (int(r.get("flags", 0)) & 1):
				gen.append(uw_item(r))
		return gen
	if idx == LOAD_MENU:
		return _list_items(idx, m.get("items", []))   # 0x4c41f0: the SAVGAM slots
	var rows := title_rows(_fe) if idx == 0 else {}
	var recs: Array = m.get("items", [])
	if idx == MULTIPLAYER_MENU:
		# 0x40cf70: no service enumerated here (ours has no DirectPlay).
		for k in multiplayer_shown(recs, 0):
			var tk := int((recs[k] as Dictionary).get("type", 0))
			if tk == 2 or tk == 4 or tk == 5:
				out.append(_item_from(recs[k]))
		return out
	for k in range(recs.size()):
		var r: Dictionary = recs[k]
		var t := int(r.get("type", 0))
		if t == 3 and idx == 0:
			var vl: Dictionary = _fe.get("version_label", {})
			var it := _item_from(vl)
			it["kind"] = "text"
			it["text"] = version_text(vl)
			out.append(it)
		elif t == 2 or t == 4 or t == 5:
			# Menu 0's on-open un-hides everything; elsewhere the hidden bit holds.
			if idx != 0 and int(r.get("flags", 0)) & 1:
				continue
			var it := _item_from(r)
			if rows.has(k):
				it["fy"] = rows[k]
			out.append(it)
	if idx == 0:
		return with_uw_entry(out, uw_title())     # OURS, see UW_CALLBACK
	return out


func _item_from(r: Dictionary) -> Dictionary:
	return OM.item_from(r)


# lang 328 "Back", as the decoded Back records carry it.
func _back_text() -> String:
	for idx in _menus:
		for r in (_menus[idx] as Dictionary).get("items", []):
			if int(r.get("string_id", -1)) == STR_BACK and String(r.get("text", "")) != "":
				return String(r["text"])
	return "Back"


# The UW list menus (§13): 15 the Single Level list (title line, list, Start,
# Back) and 3 the Load list (label, list, Load, Back). A list record expands
# into one "row" item per entry: Single Level's from uw_single_levels, Load's
# from the slots (_load_rows). The base title's menu 3 is the same record
# (its on-open 0x4c41f0 fills the SAVGAM slots through FUN_004c4040).
func _list_items(idx: int, recs: Array) -> Array:
	var out: Array = []
	var rows: Array = []
	if idx == SINGLE_LEVEL_MENU:
		rows = uw_single_levels(_fe)
	else:
		rows = _load_rows()
	if not _list_row.has(idx):
		_list_row[idx] = 0                     # +0x24 starts at 0 (0x4ff483)
		_list_top[idx] = 0
		_list_focus[idx] = false
	for r in recs:
		var t := int(r.get("type", 0))
		if t == 6:
			for j in range(rows.size()):
				var row: Dictionary = rows[j]
				var it := {"kind": "row", "type": 6, "id": -1, "uw": true,
					"slot": int(r.get("font_slot", 1)), "callback": "", "list": r,
					"row": j, "fx": 0, "fy": 0, "anchor": [1, 0], "align": [1, 0]}
				if idx == SINGLE_LEVEL_MENU:
					it["text"] = String(row.get("text", ""))
					it["level"] = int(row.get("level", 0))
					it["number"] = int(row.get("number", 0))
				else:
					it["text"] = String(row.get("name", ""))
					it["slot_no"] = int(row.get("slot", 0))
					it["used"] = bool(row.get("used", false))
					it["path"] = String(row.get("path", ""))
				out.append(it)
		elif t == 3 and idx == SINGLE_LEVEL_MENU:
			# 0x4ff4f0: the selected level's name, or lang 331 "None".
			var title := uw_item(r)
			title["kind"] = "text"
			title["text"] = _single_level_title(rows)
			out.append(title)
		elif t == 2 or t == 5:
			if int(r.get("flags", 0)) & 1:
				continue
			var it2 := uw_item(r) if uw else _item_from(r)
			# Load's on-open hides Load when every slot is empty (0x4c4210).
			if idx == LOAD_MENU and String(it2["callback"]) == LOAD_BUTTON \
					and not rows.any(func(rw): return bool(rw.get("used", false))):
				continue
			out.append(it2)
	return out


# The Load list's rows: the UW front end's MDSGAM slots (0x4fedb0), the base
# title's SAVGAM ones (0x4c4040), or a harness's injected source.
func _load_rows() -> Array:
	if slot_source.is_valid():
		return slot_source.call(true)
	var sg = load("res://sim/SaveGame.gd")
	return sg.slot_rows(true, sg.lang_strings(), _uw_slot_prefix if uw else "SAVGAM")


func _single_level_title(rows: Array) -> String:
	var k := int(_list_row.get(SINGLE_LEVEL_MENU, 0))
	if k >= 0 and k < rows.size():
		picked_level = int(rows[k].get("number", 0))
		return String(rows[k].get("text", ""))
	picked_level = 0
	var sid := int((_fe.get("single_level", {}) as Dictionary).get("title_none_string", 331))
	return String(_strings.get(str(sid), "None"))


# ---- input (FUN_0045a500 keys, FUN_0045ae30 mouse) ------------------------

func _to_design(p: Vector2) -> Vector2:
	var s := _view.size.x / float(W) if _view.size.x > 0.0 else 1.0
	return (p - _view.position) / s


func _gui_input(event: InputEvent) -> void:
	if (debug_menu != null and debug_menu.visible) or EditionPrompt.is_up():
		return
	if _intro != null or _loading != null:
		return
	if event is InputEventMouseMotion:
		if _pinned:
			return
		var moved := _to_design(event.position) != _pointer
		if moved:
			_idle_at = Time.get_ticks_msec()     # 0x458db3: only when it MOVED
		_pointer = _to_design(event.position)
		_light = _pointer
		_mouse_mode = true
		_update_cursor()
		if _bar_grab_dy >= 0.0:
			_bar_drag()
		if _grab >= 0:
			_drag_slider(_grab)
		_fg.queue_redraw()
	elif event is InputEventMouseButton:
		if not _pinned:
			_pointer = _to_design(event.position)
		_fg.queue_redraw()
		if not event.pressed:
			_grab = -1                # releasing the button lets the knob go
			_bar_grab_dy = -1.0
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			# OURS: the wheel over the Ascension list scrolls it a row a notch.
			if _list_on() and OM.over_list(_pointer):
				if options.scroll_by(-1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1):
					_list_refresh()
		elif event.button_index == MOUSE_BUTTON_LEFT and _bar_press():
			_mouse_mode = true
		elif event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			_layout()
			if event.button_index == MOUSE_BUTTON_LEFT and _row_hover >= 0:
				_click_row(_row_hover)
			elif _hover >= 0:
				# FUN_0045ae30: the left button is action 1, the right action 3.
				var action := 1 if event.button_index == MOUSE_BUTTON_LEFT else 3
				if String(_items[_hover]["kind"]) == "slider":
					_press_slider(_hover, action)
				else:
					_activate(_hover, action)
		accept_event()


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if EditionPrompt.is_up():
		return
	if _intro != null or _loading != null:
		return
	_idle_at = Time.get_ticks_msec()             # 0x458dd0: any key
	get_viewport().set_input_as_handled()
	if debug_menu != null and debug_menu.visible:
		if event.keycode == KEY_ESCAPE:
			debug_menu.toggle()
		return
	if _menu == BOOT_MENU:
		_open_title()                 # 0x45a523: any key runs the screen's next
		return
	_mouse_mode = false
	_update_cursor()
	var lf := _has_list() and bool(_list_focus.get(_menu, false))
	match event.keycode:
		KEY_ESCAPE:
			_back()
		KEY_TAB:
			# 0x45a987: Tab hands the menu's focus to its list and back.
			if _has_list():
				_list_focus[_menu] = not lf
		KEY_ENTER, KEY_KP_ENTER:
			if lf:
				_list_pick(1)
			elif _selected >= 0:
				_activate(_selected)
		KEY_UP:
			if lf:
				_list_key_row(-1)
			else:
				_step_selection(-1)
		KEY_DOWN:
			if lf:
				_list_key_row(1)
			else:
				_step_selection(1)
		KEY_PAGEUP, KEY_PAGEDOWN, KEY_HOME, KEY_END:
			_list_key(event.keycode)          # OURS: the Ascension list
		KEY_RIGHT, KEY_LEFT:
			# 0x4d / 0x4b: the selected cycler's or slider's direction
			# (action 2 / 3); a type 4/5 button ignores it.
			if _selected >= 0:
				var a := 2 if event.keycode == KEY_RIGHT else 3
				if String(_items[_selected]["kind"]) == "slider":
					_step_slider(_selected, a)
				elif String(_items[_selected]["kind"]) == "value":
					_activate(_selected, a)
	_fg.queue_redraw()


func _step_selection(dir: int) -> void:
	if _items.is_empty():
		return
	var i := _selected if _selected >= 0 else 0
	for _n in range(_items.size()):
		i = posmod(i + dir, _items.size())
		if _sel(_items[i]):
			_selected = i
			break
	if _selected >= 0:
		MenuFocus.store(_menu, _items[_selected])      # 0x45aa2c
	_reveal_selected()
	_fg.queue_redraw()


# ---- the Ascension Graphics list (OURS): scrolling, scrollbar ----------------
# The same rules as PauseMenu's, in design units (this screen draws at 640x480).

func _list_on() -> bool:
	return _menu == OPTIONS_MENU and options != null and options.has_list()


# Rebuild the items after the list scrolled, keeping the selection.
func _list_refresh() -> void:
	var keep := _selected
	_items = options.items()
	_selected = keep if keep >= 0 and keep < _items.size() and _sel(_items[keep]) else -1
	if _selected < 0:
		_select_first()
	_shade_key = ""
	_fg.queue_redraw()


func _bar_rects() -> Dictionary:
	if not _list_on():
		return {}
	return options.bar()


func _bar_press() -> bool:
	var r := _bar_rects()
	if r.is_empty() or not (r["track"] as Rect2).grow(4.0).has_point(_pointer):
		return false
	var thumb: Rect2 = r["thumb"]
	if thumb.grow(4.0).has_point(_pointer):
		_bar_grab_dy = _pointer.y - thumb.position.y
	else:
		var n: int = OM.visible_count(options._list_h, options.list_scroll)
		if options.scroll_by(n if _pointer.y > thumb.position.y else -n):
			_list_refresh()
	_fg.queue_redraw()
	return true


func _bar_drag() -> void:
	if options.scroll_set(OM.scroll_from_bar(options._list_h, _pointer.y, _bar_grab_dy)):
		_list_refresh()


func _reveal_selected() -> void:
	if _list_on() and _selected >= 0 and _selected < _items.size() \
			and _items[_selected].has("list"):
		if options.reveal(int(_items[_selected]["list"])):
			_list_refresh()


func _list_key(code: int) -> void:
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
	var dir := -1 if to >= _selected else 1
	while to > 0 and to < options.list_size() - 1 and not _sel(_items[to]):
		to += dir
	_selected = clampi(to, 0, options.list_size() - 1)
	_reveal_selected()
	_list_refresh()


# ---- sliders (type 13: OptionsModel has the maths) ---------------------------

func _slider_box(i: int) -> Rect2:
	return _boxes[i] if i < _boxes.size() else Rect2()


func _knob_w() -> int:
	return (_slider_rects[1] as Rect2i).size.x if _slider_rects.size() > 1 else 0


func _press_slider(i: int, _action: int) -> void:
	var bar := _slider_box(i)
	if options.press_slider(_items[i], int(_pointer.x), int(bar.position.x),
			int(bar.size.x), _knob_w()):
		_grab = i


func _step_slider(i: int, action: int) -> void:
	options.activate(_items[i], action)


func _drag_slider(i: int) -> void:
	if i >= _items.size() or _slider_rects.size() < 2:
		return
	var bar := _slider_box(i)
	options.drag_slider(_items[i], int(_pointer.x), int(bar.position.x),
		int(bar.size.x), _knob_w())


# FUN_0045b460 and the per-type activations (action 1 = Enter / left click,
# 2 = Right, 3 = Left / right click). Buttons act on 1 only.
func _activate(i: int, action := 1) -> void:
	var it: Dictionary = _items[i]
	if _menu == OPTIONS_MENU:
		match options.activate(it, action):
			"tab":
				var keep := _selected
				_items = options.items()
				if it.has("ours") and keep >= 0 and keep < _items.size():
					_selected = keep            # a group row: stay on it
				else:
					_select_first()
				_shade_key = ""
				return
			"back":
				_back()
				return
			"":
				return
	if String(it["kind"]) == "value" or action != 1:
		return
	if int(it["type"]) == 4:
		var sub := int(it["submenu"])
		if uw:
			# UW: Load Game opens the MDSGAM list (menu 3), Single Level
			# menu 15, Options menu 13; Multiplayer (menu 4) is not built.
			if _menus.has(sub) and sub != 4:
				_open_menu(sub)
			else:
				print("TITLE menu %d: not implemented" % sub)
			return
		if _menus.has(sub) and sub != MULTIPLAYER_MENU:
			_open_menu(sub)           # Load Game: menu 3, the slot list
		else:
			print("TITLE menu %d: not implemented" % sub)
		return
	var act := action_for(it)
	if act == "uw_front_end":
		if uw_have_data():
			_enter_uw(false)          # OURS: the expansion's own front end
		else:
			print("TITLE uw_front_end: no gamedata/uw_frontend.json")
		return
	if act == "uw_back":
		_leave_uw()                   # OURS
		return
	if act == "uw_solar":
		print("TITLE uw_solar")       # OURS (Ascension): Main opens the solar system
		if not UwSolarSystem.maps_ready() and _loading == null and LoadingScreen.have_data():
			# The twelve planet maps are painted once per process (~0.2 s
			# each): the loading frame covers the first build.
			_show_loading()
			await get_tree().process_frame
			await get_tree().process_frame
		chosen.emit(act)
		return
	if act == "uw_single_level":
		if picked_level <= 0:
			return                    # 0x4ff5e6: no level selected, nothing
		uw_solar = false              # the plain list's start returns to the list
		_choose(act)
		return
	if act == "uw_load_slot" or act == "load_slot":
		_load_row()
		return
	if act == "multiplayer" and not uw:
		_open_menu(MULTIPLAYER_MENU)  # 0x4c3600: menu 4 (the UW twin's menu 4 is not built)
		return
	if act == "multiplayer":
		print("TITLE multiplayer: not implemented (UW)")
		return
	if act == "back":
		_back()
	elif act == "rolling_demo":
		start_demo()
	elif act in INERT:
		print("TITLE %s: not implemented" % act)
	elif act != "":
		_choose(act)


func _choose(act: String) -> void:
	if act in ["load_game", "uw_campaign", "uw_load_slot", "load_slot"] and load_guard.is_valid() \
			and not bool(load_guard.call(act)):
		return
	print("TITLE %s" % act)
	if act == "uw_front_end":         # OURS, handled here: no level, no reload
		if uw_have_data():
			_enter_uw(false)
		return
	if act == "uw_back":
		_leave_uw()
		return
	if act in LOADING_ACTIONS and _loading == null and LoadingScreen.have_data():
		# Draw the loading frame BEFORE the level builds (it freezes the
		# frame for seconds): two presented frames, then the launch.
		_show_loading()
		await get_tree().process_frame
		await get_tree().process_frame
	chosen.emit(act)


# The current menu's back callback. Menu 0's (0x4c3730) does nothing at boot
# ([0x89d17c] & 1 is set and the level is -1); the shared one (0x4c3800)
# returns a front-end submenu to menu 0.
func _back() -> void:
	if uw and _menu == 0:
		_leave_uw()                   # OURS: ESC = Back on the UW menu 0
		return
	if _menu == 0 or _menu == BOOT_MENU:
		return
	_open_menu(0)


# ---- the UW list boxes (§13, menu-system.md §6.1) ----------------------------

func _has_list() -> bool:
	return _menu == LOAD_MENU or (uw and _menu == SINGLE_LEVEL_MENU)


func _row_items() -> Array:
	var out: Array = []
	for i in range(_items.size()):
		if String(_items[i].get("kind", "")) == "row":
			out.append(i)
	return out


func _shown_rows() -> int:
	for i in _row_items():
		return int((_items[i]["list"] as Dictionary).get("visible", 16))
	return 0


# A click on a row (0x45b069): it becomes +0x24, then pick(record, bits) with
# bit 2 = a double click (a left press inside GetDoubleClickTime).
func _click_row(i: int) -> void:
	var now := Time.get_ticks_msec()
	var double := now - _last_press_ms < DOUBLE_CLICK_MS
	_last_press_ms = now
	_list_row[_menu] = int(_items[i]["row"])
	_list_pick(2 if double else 0)


# The picks: Single Level's 0x4ff4c0 sets the selected level (the title line
# follows, 0x4ff4f0) whatever the bits; Load's 0x4c4250 loads on bits != 0.
func _list_pick(bits: int) -> void:
	if _menu == LOAD_MENU and bits != 0:
		_load_row()
		return
	var keep := _selected
	_items = _build_items(_menu)
	_selected = keep if keep >= 0 and keep < _items.size() and _sel(_items[keep]) else -1
	if _selected < 0:
		_select_first()
	_over_key = ""
	_fg.queue_redraw()


func _load_row() -> void:
	var row := int(_list_row.get(LOAD_MENU, 0))
	for i in _row_items():
		if int(_items[i]["row"]) == row and bool(_items[i].get("used", false)):
			picked_path = String(_items[i].get("path", ""))
			picked_level = int(_items[i].get("slot_no", 0))
			_choose("uw_load_slot" if uw else "load_slot")
			return


func _list_key_row(dir: int) -> void:
	var n := _row_items().size()
	if n <= 0:
		return
	var st := PM.list_step(int(_list_row.get(_menu, 0)), int(_list_top.get(_menu, 0)),
		n, _shown_rows(), dir)
	_list_row[_menu] = st.x
	_list_top[_menu] = st.y
	_list_pick(0)


# ---- per frame --------------------------------------------------------------

func _process(delta: float) -> void:
	_show_extras()
	if _intro != null:
		return
	var ms := delta * 1000.0
	_screen_ms += ms
	_check_idle()
	if _menu == BOOT_MENU:
		var bs: Array = _fe.get("boot_screens", [])
		var limit := int(bs[0].get("ms", 5000)) if not bs.is_empty() else 0
		# The harness holds the boot screen still; a shot of it is a shot.
		if limit >= 0 and _screen_ms >= limit and not _pinned:
			_open_title()
	_glow_ms += ms
	var step := float(_fe.get("glow_frame_ms", 100))
	if _glow_ms >= step and not _glow_rects.is_empty():
		_glow_ms = fmod(_glow_ms, step)
		_glow_frame = (_glow_frame + 1) % _glow_rects.size()
	_layout()
	_update_pane()
	if EditionPrompt.is_up():
		# OURS (rule 5): the edition prompt replaces the menu while it is up,
		# as one engine menu replaces another — no text, no shadows — and the
		# Rolling Demo's idle clock waits for its answer (ui/EditionPrompt.gd).
		_cmds.clear()
		_idle_at = Time.get_ticks_msec()
	_update_shade()
	_update_over()
	_update_glow()


# FUN_0045b6e0 + FUN_004fe730/FUN_004fe4b0 over the current menu: the text
# queue `_cmds` ({x, y, text, font, shadow, seq}) and the hover/variant rules.
func _layout() -> void:
	_cmds.clear()
	_boxes.clear()
	_slider_draws.clear()
	_pane_rect = []
	var row_hover := -1
	var hover := -1
	var seq := 0
	var fy_override := {}
	for i in range(_items.size()):
		var it: Dictionary = _items[i]
		if it.has("vis") and not bool(it["vis"]):
			_boxes.append(Rect2())            # scrolled out of the list window
			continue
		var fy := int(fy_override.get(i, it["fy"]))
		var anchor: Array = it["anchor"]
		var align: Array = it["align"]
		var x0 := (int(it["fx"]) * W) >> 16
		if int(anchor[0]) == 1:
			x0 += W >> 1
		elif int(anchor[0]) == 2:
			x0 += W - 1
		var y0 := (fy * H) >> 16
		if int(anchor[1]) == 1:
			y0 += H >> 1
		elif int(anchor[1]) == 2:
			y0 += H - 1
		var slot := int(it["slot"])
		if it["kind"] == "label":
			var style := PM.label_style(int(it["style_select"]))
			var fid := _font_id(slot, PM.variant_for(style, _mouse_mode, false))
			var f = BitmapFont.load_font(FONT_DIR, fid, "fe")
			var lines := wrap_lines(String(it["text"]), _advance_of(f), _max_w(f),
				int(it["wrap"]))
			var y := y0
			for li in range(lines.size()):
				y = y0 + li * int(it["step"])
				var w := _measure(f, lines[li]).x
				var x := x0 - (w >> 1 if int(align[0]) == 1 else (w if int(align[0]) == 2 else 0))
				_cmds.append({"x": x, "y": y, "text": lines[li], "font": fid,
					"shadow": (style & 1) != 0, "seq": seq})
				seq += 1
			_boxes.append(Rect2())
			if String(it["callback"]) == PARAGRAPH_STACKER:
				var nfy := stacked_fy(y + int(it["step"]), int(_fe.get("paragraph_gap", 10)))
				for j in range(i + 1, _items.size()):
					fy_override[j] = nfy
			continue
		if it["kind"] == "row":
			# The list box (0x45ba3b, menu-system.md §6.1): the pane, then each
			# shown row's text centred on its pitch line; a row is lit (style 2)
			# when it is the selected row +0x24. Its hit box runs to the
			# pane's right less 16 and is as tall as its text (0 when empty).
			var rec: Dictionary = it["list"]
			var f0 = BitmapFont.load_font(FONT_DIR, _font_id(slot, 0), "fe")
			var lay: Dictionary = PM.slot_list_layout(rec, Vector2i(W, H), 1.0, _max_h(f0))
			_pane_rect = [lay["box"], int(lay["cols"]), int(lay["rows"])]
			var top := int(_list_top.get(_menu, 0))
			var shown: int = (lay["tops"] as Array).size()
			var row := int(it["row"])
			if row < top or row >= top + shown:
				_boxes.append(Rect2())
				continue
			var rs := PM.row_style(int(rec.get("flags", 0)), row,
				int(_list_row.get(_menu, 0)), false)
			var fid := _font_id(slot, PM.variant_for(rs, _mouse_mode, false))
			var txt := String(it["text"])
			var sz := _measure(f0, txt)
			var ty: int = int(lay["tops"][row - top])
			var tx := int(lay["text_x"])
			var rbox := Rect2(tx, ty, float(lay["hit_end"]) - tx, sz.y)
			_boxes.append(rbox)
			if _mouse_mode and sz.y > 0 and PM.box_hit(rbox, _pointer):
				row_hover = i
			_cmds.append({"x": tx, "y": ty, "text": txt, "font": fid,
				"shadow": (rs & 1) != 0, "seq": seq})
			seq += 1
			continue
		if it["kind"] == "slider":
			# 0x45d498: the BAR is what fx/fy/anchor/align place.
			var bs := (_slider_rects[0] as Rect2i).size if not _slider_rects.is_empty() \
				else Vector2i.ZERO
			var bx := x0 - (bs.x >> 1 if int(align[0]) == 1 else (bs.x if int(align[0]) == 2 else 0))
			var by := y0 - (bs.y >> 1 if int(align[1]) == 1 else (bs.y if int(align[1]) == 2 else 0))
			var bbox := Rect2(bx, by, bs.x, bs.y)
			_boxes.append(bbox)
			if _mouse_mode and PM.box_hit(bbox, _pointer):
				hover = i
			# Held: grabbed in mouse mode, or the keyboard's selection
			# (0x45d549); the knob also lights under the pointer (FUN_004feb60).
			var lit := (_mouse_mode and _grab == i) or (not _mouse_mode and i == _selected)
			var v: int = options.value(it)
			var kx := OM.knob_x(bx, bs.x, _knob_w(), v)
			var kr: Rect2i = _slider_rects[1] if _slider_rects.size() > 1 else Rect2i()
			var over := _mouse_mode and PM.box_hit(Rect2(kx, by, kr.size.x, kr.size.y), _pointer)
			_slider_draws.append({"x": bx, "y": by, "v": v, "lit": lit, "hover": over})
			continue
		var text: String = options.value_text(it) if it["kind"] == "value" else String(it["text"])
		var dim: bool = it["kind"] == "text" or bool(it.get("disabled", false))
		var style := 9 if dim else PM.button_style(i == _selected)
		var base_f = BitmapFont.load_font(FONT_DIR, _font_id(slot, 0), "fe")
		var sz := _measure(base_f, text)
		var x := x0 - (sz.x >> 1 if int(align[0]) == 1 else (sz.x if int(align[0]) == 2 else 0))
		var y := y0 - (sz.y >> 1 if int(align[1]) == 1 else (sz.y if int(align[1]) == 2 else 0))
		var box := Rect2(x, y, sz.x, sz.y)
		_boxes.append(box)
		var hovered := _mouse_mode and PM.box_hit(box, _pointer) and _sel(it)
		if hovered:
			hover = i
		var fid := _font_id(slot, PM.variant_for(style, _mouse_mode, hovered))
		_cmds.append({"x": x, "y": y, "text": text, "font": fid,
			"shadow": (style & 1) != 0, "seq": seq})
		seq += 1
	if hover != _hover:
		_hover = hover
	_row_hover = row_hover
	_fg.queue_redraw()


static func _max_h(f) -> int:
	var m := 0
	if f != null:
		for r in f.rects.values():
			m = maxi(m, int((r as Rect2).size.y))
	return m


func _font_id(slot: int, variant: int) -> int:
	if slot < 0 or slot >= _slots.size():
		return 6
	return int(_slots[slot][variant])


static func _measure(f, text: String) -> Vector2i:
	return f.measure(text) if f != null else Vector2i.ZERO


static func _max_w(f) -> int:
	var m := 0
	if f != null:
		for r in f.rects.values():
			m = maxi(m, int((r as Rect2).size.x))
	return m


static func _advance_of(f) -> Callable:
	return func(c: int) -> int:
		return f.glyph_size(c).x if f != null else 0


# The shade maps: the shadow-text pass then the logo's shadow, rebuilt only
# when the queue or the light moved.
func _update_shade() -> void:
	var light := Vector2i(int(floor(_light.x)), int(floor(_light.y)))
	var key := "%s|%s|%d" % [light, _cmds.size(), _menu]
	for c in _cmds:
		key += "|%d,%d,%d" % [int(c["x"]), int(c["y"]), int(c["font"])]
	if key == _shade_key:
		return
	_shade_key = key
	var shift := int(_fe.get("shadow_shift", 5))
	for img in _maps:
		(img as Image).fill(Color(0, 0, 0, 0))
	var n := 0
	for c in _cmds:
		if not bool(c["shadow"]):
			continue
		var pair := int((_font_meta.get(str(int(c["font"])), {}) as Dictionary).get("pair", -1))
		var src: Image = _shadow_img.get(pair, null)
		var sf = BitmapFont.load_font(FONT_DIR, pair, "fe")
		if src == null or sf == null:
			continue
		var dst: Image = _maps[int(c["seq"]) % 3]
		var pen := int(c["x"])
		var y := int(c["y"])
		var text := String(c["text"])
		for k in range(text.length()):
			var g: int = sf.glyph_of(text.unicode_at(k))
			var r: Rect2 = sf.rects.get(g, Rect2())
			var gs := Vector2i(int(r.size.x), int(r.size.y))
			if gs.x > 0 and gs.y > 0:
				var at := shadow_at(Vector2i(pen, y), gs, light, shift)
				dst.blit_rect_mask(src, src, Rect2i(r), at)
			pen += gs.x
		n += 1
	# The logo's shadow comes after the text's (0x4591d5): no overlap with any
	# line, so any map will do.
	if _logo_shadow != null:
		var ls := Vector2i(_logo_shadow.get_width() - 1, _logo_shadow.get_height())
		var sr := _bank_rects("logo_shadow")
		if not sr.is_empty():
			ls = (sr[0] as Rect2i).size
		var at := Vector2i((W >> 1) - (ls.x >> 1),
			int(_fe.get("logo_centre_y", 60)) - (ls.y >> 1))
		(_maps[n % 3] as Image).blit_rect_mask(_logo_shadow, _logo_shadow,
			Rect2i(Vector2i.ZERO, ls), shadow_at(at, ls, light, shift))
	# The shade blit stops a row early (0x459d96: y_end = H - 1 when the sprite
	# reaches the bottom), so row 479 is never shaded.
	for k in range(3):
		(_maps[k] as Image).fill_rect(Rect2i(0, H - 1, W, 1), Color(0, 0, 0, 0))
		(_map_tex[k] as ImageTexture).update(_maps[k])


# FUN_00459580's frame for tile (c, r) of a cols x rows pane: corners 1, 4,
# 6, 9; top and bottom edges alternating by column parity (3 / 2 and 8 / 7,
# even columns first); left 10, right 5; fill 0.
static func pane_frame(c: int, r: int, cols: int, rows: int) -> int:
	if c == 0:
		if r == 0:
			return 1
		return 6 if rows - r - 1 < 1 else 10
	if cols - c == 1:
		if r == 0:
			return 4
		return 9 if rows - r == 1 else 5
	if r == 0:
		return 3 if c & 1 == 0 else 2
	if rows - r == 1:
		return 8 if c & 1 == 0 else 7
	return 0


# The UW list pane (§13): feboxes' 16x16 frames laid by pane_frame, their raw
# texels kept as the ghost table's ROW (the composite does
# ghost[texel][frame index], 0x459e70). Drawn during layout, so under the
# shadows. Rebuilt only when the pane moves.
func _update_pane() -> void:
	var key := str(_pane_rect)
	if key == _pane_key:
		return
	_pane_key = key
	if _pane == null:
		_pane = Image.create(W, H, false, Image.FORMAT_RGBA8)
		_pane_tex = ImageTexture.create_from_image(_pane)
		_mat.set_shader_parameter("pane", _pane_tex)
	_pane.fill(Color(0, 0, 0, 0))
	var rects := _bank_rects("boxes")
	if not _pane_rect.is_empty() and _boxes_raw != null and rects.size() > 10:
		var box: Rect2 = _pane_rect[0]
		var cols := int(_pane_rect[1])
		var rows := int(_pane_rect[2])
		var y := int(box.position.y)
		for r in range(rows):
			var x := int(box.position.x)
			for c in range(cols):
				var fr: Rect2i = rects[pane_frame(c, r, cols, rows)]
				_pane.blit_rect_mask(_boxes_raw, _boxes_raw, fr, Vector2i(x, y))
				x += fr.size.x
			y += (rects[0] as Rect2i).size.y
	_pane_tex.update(_pane)
	_mat.set_shader_parameter("pane_on", not _pane_rect.is_empty())


# The UW text and logo in palette-index space (R = index, A = present), so
# the composite can put the glow OVER them (0x46fcaf draws them first): each
# queued line's glyphs from its font's raw index strip, then the logo, its
# TM at x0 + w0 and its TM again at (x0 + dx, y0 + dy) (0x470860).
func _update_over() -> void:
	if not uw:
		return
	var key := "%d|%d" % [_menu, _cmds.size()]
	for c in _cmds:
		key += "|%d,%d,%d,%s" % [int(c["x"]), int(c["y"]), int(c["font"]), String(c["text"])]
	if key == _over_key:
		return
	_over_key = key
	if _over == null:
		_over = Image.create(W, H, false, Image.FORMAT_RGBA8)
		_over_tex = ImageTexture.create_from_image(_over)
		_mat.set_shader_parameter("over", _over_tex)
	_over.fill(Color(0, 0, 0, 0))
	for c in _cmds:
		var fid := int(c["font"])
		var src: Image = _raw_font(fid)
		var f = BitmapFont.load_font(FONT_DIR, fid, "fe")
		if src == null or f == null:
			continue
		var pen := int(c["x"])
		var text := String(c["text"])
		for k in range(text.length()):
			var g: int = f.glyph_of(text.unicode_at(k))
			var r: Rect2 = f.rects.get(g, Rect2())
			if r.size.x > 0 and r.size.y > 0:
				_over.blit_rect_mask(src, src, Rect2i(r), Vector2i(pen, int(c["y"])))
			pen += int(r.size.x)
	for d in logo_draws():
		_over.blit_rect_mask(_logo_raw, _logo_raw, d[0], d[1])
	_over_tex.update(_over)
	_mat.set_shader_parameter("over_on", true)


# The logo blits (0x470860 in UW, 0x459301.. in base): [source rect, at].
func logo_draws() -> Array:
	var out: Array = []
	if _logo_rects.is_empty():
		return out
	var r0: Rect2i = _logo_rects[0]
	var at := Vector2i((W >> 1) - (r0.size.x >> 1),
		int(_fe.get("logo_centre_y", 60)) - (r0.size.y >> 1))
	out.append([r0, at])
	if _logo_rects.size() > 1:
		var r1: Rect2i = _logo_rects[1]
		out.append([r1, at + Vector2i(r0.size.x, 0)])
		if uw:
			var tm: Dictionary = (_fe.get("logo", {}) as Dictionary).get("tm_second", {})
			if not tm.is_empty():
				var dx := int((tm.get("dx", {}) as Dictionary).get("default", 270))
				out.append([r1, at + Vector2i(dx, int(tm.get("dy", 103)))])
	return out


func _raw_font(fid: int) -> Image:
	if _raw_fonts.has(fid):
		return _raw_fonts[fid]
	var m: Dictionary = _font_meta.get(str(fid), {})
	var img := Image.load_from_file(FONT_DIR.path_join(String(m.get("image", ""))))
	if img != null and not img.is_empty():
		img.convert(Image.FORMAT_RGBA8)
	else:
		img = null
	_raw_fonts[fid] = img
	return img


func _update_glow() -> void:
	var on := _mouse_mode and Rect2(0, 0, W, H).has_point(_pointer) \
		and not _glow_rects.is_empty() and not (_pinned and _pointer.x < 0.0)
	_mat.set_shader_parameter("glow_on", on)
	if not on:
		return
	var r: Rect2i = _glow_rects[_glow_frame]
	# 0x459223: x = px - w/2 and y = py - w/2 (the width, both times).
	_mat.set_shader_parameter("glow_rect", Vector4(r.position.x, r.position.y,
		r.size.x, r.size.y))
	_mat.set_shader_parameter("glow_pos", Vector2(int(_pointer.x) - (r.size.x >> 1),
		int(_pointer.y) - (r.size.x >> 1)))


# The text, then the logo and its TM (0x4fdbc0, then 0x5162e0 twice).
func _draw_fg() -> void:
	# Sliders (FUN_00459810): the bar, then the knob at x + ((bar_w - knob_w)
	# * v >> 16) — the LIT knob (entry 2) one pixel right and down.
	if _slider_tex != null and _slider_rects.size() >= 3:
		var br: Rect2i = _slider_rects[0]
		for sd in _slider_draws:
			var at := Vector2i(int(sd["x"]), int(sd["y"]))
			_fg.draw_texture_rect_region(_slider_tex, Rect2(at, br.size), Rect2(br))
			var art: Array = OM.knob_art(bool(sd.get("hover", false)), bool(sd["lit"]))
			var kr: Rect2i = _slider_rects[int(art[0])]
			# The knob's travel uses the UNLIT knob's width (FUN_00459810 reads
			# entry 1's size, whichever entry it then blits).
			var kx := OM.knob_x(at.x, br.size.x, _knob_w(), int(sd["v"]))
			var kat := Vector2i(kx, at.y) + (art[1] as Vector2i)
			_fg.draw_texture_rect_region(_slider_tex, Rect2(kat, kr.size), Rect2(kr))
	# UW: the text and the logo are in the composite's `over` map, under the
	# glow (_update_over); only the sliders and our list bar stay up here.
	# Smooth lettering is drawn over the scaled frame instead (_draw_text).
	if not uw and not BitmapFont.smooth_on:
		_draw_cmds(_fg, 1.0)
	_text.queue_redraw()
	var bar := _bar_rects()
	if not bar.is_empty():
		var thumb: Rect2 = bar["thumb"]
		MenuStyle.draw_list_bar(_fg, bar["track"], thumb,
			_bar_grab_dy >= 0.0 or (_mouse_mode and thumb.has_point(_pointer)), 1.0)
	if _logo_tex != null and not _logo_rects.is_empty() and not uw:
		var r0: Rect2i = _logo_rects[0]
		var at := Vector2i((W >> 1) - (r0.size.x >> 1),
			int(_fe.get("logo_centre_y", 60)) - (r0.size.y >> 1))
		_fg.draw_texture_rect_region(_logo_tex, Rect2(at, r0.size), Rect2(r0))
		if _logo_rects.size() > 1:
			var r1: Rect2i = _logo_rects[1]
			_fg.draw_texture_rect_region(_logo_tex,
				Rect2(at + Vector2i(r0.size.x, 0), r1.size), Rect2(r1))


func _draw_cmds(on: Control, s: float) -> void:
	for c in _cmds:
		var f = BitmapFont.load_font(FONT_DIR, int(c["font"]), "fe")
		if f != null:
			f.draw(on, Vector2(int(c["x"]), int(c["y"])) * s, String(c["text"]), s)


# OURS (`smooth_text`): the frame is 640x480 whatever the window is, so smooth
# lettering drawn inside it would be shrunk and enlarged again. It goes on top,
# at the window's own resolution and the same places. Nothing the frame draws
# after the text (the logo, a list's bar) ever overlaps it.
func _draw_text() -> void:
	if not uw and BitmapFont.smooth_on:
		_draw_cmds(_text, _view.size.x / float(W))


# ---- presentation ---------------------------------------------------------

# The 640x480 frame, scaled to fit the window (the display mode switching under
# the front end), centred on black.
func _fit() -> void:
	var vs := get_viewport_rect().size
	var s := minf(vs.x / float(W), vs.y / float(H))
	var sz := Vector2(W, H) * s
	_view.position = ((vs - sz) * 0.5).floor()
	_view.size = sz.floor()
	_text.size = _view.size
	_text.queue_redraw()
	var smooth := settings == null or bool(settings.get("title_smooth"))
	_view.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR if smooth \
		else CanvasItem.TEXTURE_FILTER_NEAREST
	_cursor_scale = 0.0
	_update_cursor()


# fepointe.spr is the hardware cursor in mouse mode (0x4fca00); keyboard mode
# passes a null sprite. Scaled with the frame, since the original's cursor was
# a 640x480 one.
func _update_cursor() -> void:
	if _pinned:
		return
	if not _mouse_mode:
		Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
		return
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var s := maxf(1.0, round(_view.size.x / float(W) * 2.0) / 2.0)
	if s == _cursor_scale:
		return
	_cursor_scale = s
	var img := _art_image("pointer.png")
	var pal := _art_image("pal0.png")
	var r := _bank_rects("pointer")
	if img == null or pal == null or r.is_empty():
		return
	var c := _colour(img, pal).get_region(r[0])
	c.resize(int(c.get_width() * s), int(c.get_height() * s), Image.INTERPOLATE_NEAREST)
	Input.set_custom_mouse_cursor(c, Input.CURSOR_ARROW, Vector2.ZERO)


# ---- the composite --------------------------------------------------------

const COMPOSITE_SHADER := """
shader_type canvas_item;
// docs/formats/menu-system.md §11: the front end's 8-bit composite.
uniform sampler2D back : filter_nearest;      // R = palette index
uniform sampler2D palette : filter_nearest;   // 256x1
uniform sampler2D fade : filter_nearest;      // 256x64, R = index at level row
uniform sampler2D shade0 : filter_nearest;    // R = level, A = present
uniform sampler2D shade1 : filter_nearest;
uniform sampler2D shade2 : filter_nearest;
uniform sampler2D glow : filter_nearest;      // fecursor strip, R = level
uniform bool glow_on = false;
uniform vec4 glow_rect = vec4(0.0);           // frame rect in the strip
uniform vec2 glow_pos = vec2(-1000.0);        // frame top-left on screen
// The Undiscovered Worlds front end only (§13); off, the base composite is
// exactly as before.
uniform bool pane_on = false;                 // a list pane, ghost-blitted
uniform sampler2D pane : filter_nearest;      // R = feboxes texel, A = present
uniform sampler2D ghost : filter_nearest;     // 256x256: row texel, column frame index
uniform bool over_on = false;                 // text + logo before the glow
uniform sampler2D over : filter_nearest;      // R = palette index, A = present

int idx(vec4 t) { return int(round(t.r * 255.0)); }
int apply(int c, int level) {
	return idx(texelFetch(fade, ivec2(c, clamp(level, 0, 63)), 0));
}

void fragment() {
	ivec2 p = ivec2(floor(UV * vec2(640.0, 480.0)));
	int c = idx(texelFetch(back, p, 0));
	if (pane_on) {
		vec4 pt = texelFetch(pane, p, 0);
		if (pt.a > 0.5) { c = idx(texelFetch(ghost, ivec2(c, idx(pt)), 0)); }
	}
	vec4 s0 = texelFetch(shade0, p, 0);
	vec4 s1 = texelFetch(shade1, p, 0);
	vec4 s2 = texelFetch(shade2, p, 0);
	bool h0 = s0.a > 0.5, h1 = s1.a > 0.5, h2 = s2.a > 0.5;
	// Lines go round-robin into maps 0,1,2 and only CONSECUTIVE lines can
	// overlap, so the pair present says the order: 0 then 1, 1 then 2,
	// 2 then 0 (line 3k+2 before 3k+3).
	if (h0 && h1 && h2) { c = apply(c, idx(s0)); c = apply(c, idx(s1)); c = apply(c, idx(s2)); }
	else if (h0 && h1) { c = apply(c, idx(s0)); c = apply(c, idx(s1)); }
	else if (h1 && h2) { c = apply(c, idx(s1)); c = apply(c, idx(s2)); }
	else if (h2 && h0) { c = apply(c, idx(s2)); c = apply(c, idx(s0)); }
	else if (h0) { c = apply(c, idx(s0)); }
	else if (h1) { c = apply(c, idx(s1)); }
	else if (h2) { c = apply(c, idx(s2)); }
	if (over_on) {
		vec4 ov = texelFetch(over, p, 0);
		if (ov.a > 0.5) { c = idx(ov); }
	}
	if (glow_on && p.y < 479) {
		ivec2 q = p - ivec2(glow_pos);
		if (q.x >= 0 && q.y >= 0 && q.x < int(glow_rect.z) && q.y < int(glow_rect.w)) {
			vec4 g = texelFetch(glow, ivec2(int(glow_rect.x) + q.x, int(glow_rect.y) + q.y), 0);
			if (g.a > 0.5) { c = apply(c, idx(g)); }
		}
	}
	COLOR = vec4(texelFetch(palette, ivec2(c, 0), 0).rgb, 1.0);
}
"""
