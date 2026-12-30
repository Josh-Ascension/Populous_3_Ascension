extends RefCounted
#
# MENU 13, OPTIONS — the model both screens draw (docs/formats/menu-system.md
# §12). The front end's title (ui/TitleScreen.gd) and the in-game pause menu
# (ui/PauseMenu.gd) open the SAME menu: the per-frame callback 0x4c4840 that
# lays it out has no game-state test anywhere, so the items, the tabs and the
# rows are identical in-game; what differs is only the drawing (the in-game
# text pass fades and has no shadow, the in-game slider is igmslidr.spr) and
# that some setters act at once in a level (resolution, footsteps, landscape
# detail — they test `[0x89c66c] & 0x80`).
#
# Every item is identified by its GET callback, which names the global it
# reads. SOURCES maps that to the Settings key that stands for the global
# here, and Main applies the key (Main._apply_option): this file decides what
# the VALUE is, Main decides what it DOES.
#
# Decoded getters/setters (all D3DPopTB.exe):
#   Game      0x4c4e00/20 Tooltips      0x499a40/50/60  bit 0x40000 of 0x895da8
#             0x4c4e40/60 Rotation      0x4999a0/b0/c0  bit 0x200000
#             0x4c4e80/a0 Flip Rotation 0x499a10/20/30  bit 0x80000
#             0x4c4ec0/e0 Stay Selected 0x4999d0/f0/a00 bit 0x100000 INVERTED
#             0x4c4f00/20 Autocast      0x499a70/80/90  bit 0x20000
#   Sound     0x4c4c50/70 Sound   byte 0x895db0; off -> 0x48b480 stops voices
#             0x4c4c90/b0 SFX     byte 0x895db4, v = b << 9, b = clamp(v >> 9, 0, 127)
#             0x4c4cd0/f0 Music   byte 0x895db1; on -> 0x48b500, off -> 0x48b8d0
#             0x4c4d20/40 music   byte 0x895db5, as SFX, then 0x48b350 re-applies
#             0x4c4d70/90 quality bit 0x4000000 via 0x4998b0/c0/e0 -> 0x48bc90
#   Graphics  0x4c4f40/5060 Screen Resolution: the mode index [0x749cf0] steps
#                         through the table 0x89cf1c (12 B: w, h, bpp; count
#                         [0x89d15c]); in a level 0x4c4f40 switches at once
#             0x4c50f0/5110 Sky        bit 0x8000 of 0x895da4
#             0x4c5130/5150 Footsteps  bit 0x10000 INVERTED; in a level 0x4bd650
#             0x4c5260/5280 Landscape  bit 0x80000000; in a level 0x4bd950 + 0x4b4ff0
#             0x4c4db0/dd0  Gamma      word 0x89d16f, v = 150 (g - 76),
#                         g = clamp(v / 150 + 76, 0, 0x200), then 0x4a3530
#             0x4c5390/54e0 Quick Defaults: a preset over the other five
#   Direct3D  0x4c5750/57e0 Device Selection; 0x4c5a00/10 Filtering [0x5d54c8]
#
# OURS, labelled: the mode table (the engine enumerates display modes; ours is
# the window plus DebugMenu's list) and Device Selection (one device). The
# Faithful menu carries NO control of ours: DebugMenu is reached by a key chord
# (Main.is_debug_chord) or `--dev`, never from a button here.

signal changed(key: String)
# OURS (Ascension edition only): the look keys a row just changed, for Main to
# apply live (Main._apply_look_live).
signal look_applied(keys: Array)

const LookRows = preload("res://ui/LookRows.gd")

const FE_PATH := "res://gamedata/frontend.json"
const MENUS_PATH := "res://gamedata/menus.json"
const OPTIONS_MENU := 13
# The tab buttons (0x4c4c10..40) only store the tab in the header's +0x0c.
const TAB_CALLBACK := {"0x004c4c10": 0, "0x004c4c20": 1, "0x004c4c30": 2,
	"0x004c4c40": 3}
const BACK_CALLBACK := "0x004c3970"
const SCREEN_RES_REFRESH := "0x004c4f40"
const DEVICE_REFRESH := "0x004c5750"
const QUICK_DEFAULTS_GET := "0x004c5390"
# get callback -> [Settings key, kind, global, mask, inverted]
#   kind "bool": the bit (or, mask 0, the byte) as 1/0, through `inverted`
#        "slider9": a 0..127 byte shown as a slider, v = b << 9
#        "gamma": the word g, v = 150 * (g - 76)
#        "index": a cycler index kept as is
const SOURCES := {
	"0x004c4e00": ["tooltips_scrolling", "bool", 0x895da8, 0x40000, false],
	"0x004c4e40": ["rotation_control_cursor", "bool", 0x895da8, 0x200000, false],
	"0x004c4e80": ["flip_rotation", "bool", 0x895da8, 0x80000, false],
	"0x004c4ec0": ["stay_selected", "bool", 0x895da8, 0x100000, true],
	"0x004c4f00": ["autocast", "bool", 0x895da8, 0x20000, false],
	"0x004c4c50": ["sound_on", "bool", 0x895db0, 0, false],
	"0x004c4c90": ["sfx_volume", "slider9", 0x895db4, 0, false],
	"0x004c4cd0": ["music_on", "bool", 0x895db1, 0, false],
	"0x004c4d20": ["music_volume", "slider9", 0x895db5, 0, false],
	"0x004c4d70": ["sound_quality_high", "bool", 0x895da8, 0x4000000, false],
	"0x004c50f0": ["sky_on", "bool", 0x895da4, 0x8000, false],
	"0x004c5130": ["footsteps", "bool", 0x895da4, 0x10000, true],
	"0x004c5260": ["landscape_detail_high", "bool", 0x895da4, 0x80000000, false],
	"0x004c4db0": ["gamma", "gamma", 0x89d16f, 0, false],
	"0x004c5390": ["quick_defaults", "index", 0, 0, false],
	"0x004c5a00": ["filtering", "index", 0x5d54c8, 0, false],
}
# OURS: the mode table. "" is the window as it is; the rest are DebugMenu's
# resolutions, rendered at that size and scaled to the window (the stretch the
# debug menu uses), which is what switching the display mode amounts to here.
const SCREEN_MODES := ["", "640x480", "800x600", "1024x768", "1280x720",
	"1280x1024", "1920x1080"]

var settings = null
var fe := {}
var recs: Array = []
var strings := {}
var tab := 0
# The Gamma pair shows only with a DirectDraw gamma ramp and no calibrator
# (0x4c49ce: [[0xafc2f4]+0x6f4] != 0 && +0xd10 == 0; the ramp is queried at
# 0x521740 only from a primary surface whose caps carry it, 0x52173e). A
# window has no primary gamma ramp, and the 1080p let's play shows no pair:
# hidden. Kept as a switch so the layout with it stays testable.
var gamma_shown := false
# OURS (the Ascension page's scrolling list): the first list entry shown (the
# list scrolls by whole entries, so no row is ever half clipped). It outlives
# a Back and is kept while the menu object lives; a tab change resets it.
var list_scroll := 0
var _list_h: Array = []               # the entries' heights, design units, this build
var live := false                     # in a level: resolution applies at once
var _session := {}                    # values when there is no Settings (tests)


# ---- data -------------------------------------------------------------------

static func load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d if d is Dictionary else {}


func load_data(menus_doc := {}, fe_doc := {}) -> void:
	var md: Dictionary = menus_doc if not menus_doc.is_empty() else load_json(MENUS_PATH)
	fe = fe_doc if not fe_doc.is_empty() else load_json(FE_PATH)
	strings = md.get("strings", {})
	recs = []
	for m in md.get("menus", []):
		if int(m.get("index", -1)) == OPTIONS_MENU:
			recs = m.get("items", [])


func has_data() -> bool:
	return not recs.is_empty() and fe.has("options")


# 0x4c47f0, the on-open: Options always opens on the Game tab.
func open() -> void:
	tab = 0


# ---- the decoded rules, static so the suite can pin them --------------------

# Menu 13's per-frame layout (0x4c4840): the visible list indices for `tab`
# and their rows, as [[k, fy], ...] in list order. Every visible item of an
# advancing type takes the next row from row_start (fy = (y << 16) / 480,
# truncating), then the tab row and Back are moved by the overrides.
static func options_rows(opt: Dictionary, records: Array, which_tab: int,
		gamma := false) -> Array:
	var vis := {}
	for k in opt.get("always", []):
		vis[int(k)] = true
	var tabs: Array = opt.get("tabs", [])
	if which_tab >= 0 and which_tab < tabs.size():
		for k in tabs[which_tab]:
			vis[int(k)] = true
	if not gamma:
		for k in opt.get("gamma_gated", []):
			vis.erase(int(k))
	var adv := {}
	for t in opt.get("advancing_types", []):
		adv[int(t)] = true
	var over := {}
	for o in opt.get("overrides", []):
		over[int(o[0])] = int(o[1])
	var y := int(opt.get("row_start", 140))
	var div := int(opt.get("row_divisor", 480))
	var out: Array = []
	for k in range(records.size()):
		if not vis.has(k):
			continue
		var t := int((records[k] as Dictionary).get("type", 0))
		var fy := int((records[k] as Dictionary).get("fy", 0))
		if adv.has(t):
			fy = (y << 16) / div
			y += int(opt.get("row_step", 30))
		if over.has(k):
			fy = over[k]
		if t != 1:
			out.append([k, fy])
	return out


# The VALUE an item starts with: its source global's compiled default (the
# table 0x5a9a60, frontend.json "defaults"), as the item holds it. -1 when
# the table has no row for it.
static func compiled_default(get_cb: String, defaults: Array) -> int:
	if not SOURCES.has(get_cb):
		return -1
	var s: Array = SOURCES[get_cb]
	var kind := String(s[1])
	for d in defaults:
		if String(d.get("address", "0")).hex_to_int() != int(s[2]):
			continue
		var v := int(d.get("value", 0))
		match kind:
			"bool":
				if int(s[3]) != 0:
					if int(d.get("mask", 0)) != int(s[3]):
						continue
					return 1 if ((v & int(s[3])) != 0) != bool(s[4]) else 0
				return 1 if (v != 0) != bool(s[4]) else 0
			"slider9":
				return v << 9
			"gamma":
				return 150 * (v - 76)
			_:
				return v
	return -1


# The slider maths (FUN_00459810 draws, 0x45b212 / 0x45b31a / 0x45aee6 act).
# Knob x: bar_x + ((bar_w - knob_w) * v >> 16), v clamped to 0..0x10000.
static func knob_x(bar_x: int, bar_w: int, knob_w: int, v: int) -> int:
	return bar_x + (((bar_w - knob_w) * clampi(v, 0, 0x10000)) >> 16)


# While the knob is held: v = ((mx - bar_x - knob_w/2) << 16) / (bar_w - knob_w).
static func drag_value(mx: int, bar_x: int, bar_w: int, knob_w: int) -> int:
	var span := maxi(1, bar_w - knob_w)
	return clampi(((mx - bar_x - (knob_w >> 1)) << 16) / span, 0, 0x10000)


# Right / Left (actions 2 / 3) and a click on the bar off the knob move 0x1000.
static func step_value(v: int, up: bool) -> int:
	return clampi(v + (0x1000 if up else -0x1000), 0, 0x10000)


# The knob's art (FUN_00459810): entry 2, the lit knob, when the pointer is
# over it in mouse mode (FUN_004feb60) or when `held` (param_5: grabbed, or
# the keyboard's selection, 0x45d549); only `held` adds the (1, 1) offset.
static func knob_art(hover: bool, held: bool) -> Array:
	if held:
		return [2, Vector2i.ONE]
	return [2 if hover else 1, Vector2i.ZERO]


# 0x4c54e0, Quick Defaults: what each preset sets. Low takes the 640x480
# mode, Medium the same, High 800x600 (0x4c52d0(0/1/2)); Medium and High
# differ ONLY in that. (The hidden Reduce Screen is set too and does nothing:
# 0x499920 clears its bit unconditionally and 0x499900 returns 0.)
static func quick_default(index: int) -> Dictionary:
	var hi := index != 0
	return {"sky_on": hi, "footsteps": hi, "landscape_detail_high": hi,
		"sound_quality_high": hi, "screen_res": "800x600" if index == 2 else "640x480"}


# Screen Resolution's activate (0x4c5060): action 1/2 steps forward, 3 back,
# wrapping through the mode table.
static func next_mode(cur: String, action: int, modes: Array = SCREEN_MODES) -> String:
	var i := modes.find(cur)
	if i < 0:
		i = 0
	i = posmod(i + (1 if action == 1 or action == 2 else -1), modes.size())
	return String(modes[i])


# A menu record as the screens hold it. Shared by every menu the title draws.
static func item_from(r: Dictionary) -> Dictionary:
	var t := int(r.get("type", 0))
	var it := {
		"kind": "label" if t == 2 else ("text" if t == 3 else "button"),
		"type": t,
		"id": int(r.get("string_id", -1)),
		"text": String(r.get("text", "")),
		"fx": int(r.get("fx", 0)),
		"fy": int(r.get("fy", 0)),
		"anchor": r.get("anchor", [1, 0]),
		"align": r.get("align", [1, 0]),
		"slot": int(r.get("font_slot", 2)),
		"style_select": int(r.get("style_select", 0)),
		"wrap": int(r.get("wrap_width", 640)),
		"step": int(r.get("line_step", 30)),
		"submenu": int(r.get("submenu", -1)),
		"callback": String(r.get("callback", "")),
	}
	if t in [8, 10, 11, 12]:
		it["kind"] = "value"
		it["disabled"] = (int(r.get("flags", 0)) & 0x10) != 0
		it["values"] = r.get("values", [])
		it["value_text"] = r.get("value_text", [])
		it["numbers"] = (int(r.get("flags", 0)) & 0x20) != 0
		it["toggle_kind"] = int(r.get("kind", 2))
		it["get"] = String(r.get("get", r.get("refresh", "")))
		it["activate"] = String(r.get("activate", ""))
		it["min"] = int(r.get("min", 0))
		it["max"] = int(r.get("max", 0))
	elif t == 13:
		it["kind"] = "slider"
		it["get"] = String(r.get("get", ""))
	return it


# FUN_00459f40's selectable rule: buttons, value items and sliders, unless
# the record's flags say disabled (0x10, the cyclers' and toggles' own bit).
static func selectable(it: Dictionary) -> bool:
	var k := String(it.get("kind", ""))
	return (k == "button" or k == "value" or k == "slider") \
		and not bool(it.get("disabled", false))


# ---- the menu for the current tab -------------------------------------------

func items() -> Array:
	var out: Array = []
	for row in options_rows(fe.get("options", {}), recs, tab, gamma_shown):
		var k := int(row[0])
		var it := item_from(recs[k])
		it["fy"] = int(row[1])
		it["k"] = k
		out.append(it)
	return out


# ---- the ASCENSION PAGE (OURS) -----------------------------------------------
# The Ascension edition's settings page, opened from the pause menu's "Ascension"
# entry (ui/PauseMenu.gd, menu ASC_MENU). Menu 13 above is the decoded Options in
# BOTH editions and carries nothing of ours: the FAITHFUL edition builds none of
# this, and the Ascension edition's Options is the original's own rows.
#
# The page is laid out in the original menus' own style (item_from's rows, the
# same anchors and fonts), top to bottom, in 640x480 design units:
#   tab strip   one small-face button per registry group that has rows (Terrain,
#               Models, Effects, Sky, Interface - ui/LookRows.gd GROUPS order),
#               then "Gameplay"; the open tab is drawn lit.
#   master row  "Look : <Ascension|Faithful|Custom>", on every tab but
#               Gameplay and the Viewer.
#   quality row "Quality : <Standard|High>", under it on the same tabs.
#   the list    the open tab's rows - from the registry, never listed here - in
#               a window LIST_TOP..LIST_BOTTOM that scrolls by whole entries:
#               items outside it carry vis = false and are neither drawn nor
#               hit. Gameplay holds the campaign's read-only "Rules : <..>".
#   Back        the decoded Options page's own Back item.
# Every row acts through _ours_activate (Settings.choose_look / set_look_value,
# announced on look_applied for Main's live apply).

const ASC_MENU := 100
const ASC_GAMEPLAY := "Gameplay"
# The MODEL VIEWER tab (ui/ModelViewer.gd): no rows of its own; the pause menu
# puts the viewer where the list would be.
const ASC_VIEWER := "Viewer"
# The DEBUG tab (OURS): every row of the standalone Debug menu (ui/DebugMenu.gd),
# driven by the same DebugMenu instance (PauseMenu hands it over as `debug_menu`)
# so a row changes exactly the state the chord's menu changes.
const ASC_DEBUG := "Debug"
# A RELEASE BUILD HIDES THE DEBUG TAB (docs/release/README.md): flip this to
# false for a tester/public build. The Ctrl+` chord and --dev keep the
# standalone menu either way. Default: visible.
const SHOW_DEBUG_TAB := true
# The Debug tab's rows after the master Look row (which is on every tab), in
# the Debug menu's own order; DebugMenu.activate_id / item_text_id take these ids.
const DEBUG_ROW_IDS := ["hud", "region", "spells", "buildings", "mana",
	"area", "range", "instant", "reconvert", "custom", "level", "res", "stretch", "fullscreen",
	"curve_caption", "curve", "play", "win"]
const TAB_Y := 104                    # the tab strip's top
const MASTER_Y := 136                 # the master row's top
const QUALITY_Y := 163                # the Quality row's top
const TAB_PITCH := 108.0              # art pixels between tab centres (the widest label is ~80)

# The list window and its entry heights, in 640x480 design units.
const LIST_TOP := 199
const LIST_BOTTOM := 388
const ROW_H := 27
# The scrollbar's track (right of the widest row, which ends near x 560).
const BAR_X := 590
const BAR_W := 8
const BAR_MIN_THUMB := 16
# The description strip under the list (OURS): the hovered or selected row's
# LookRows.DESC text, wrapped, between DESC_TOP and DESC_BOTTOM.
const DESC_TOP := 392
const DESC_BOTTOM := 436
const DESC_TEXT_BOTTOM := 452        # lines may run past the panel, stopping above Back
const MASTER_DESC := "Ascension turns on every improvement, Faithful draws the original. Changing any row makes it Custom."
const QUALITY_DESC := "High lights the Ascension look with real sunlight and shadows. It needs a fast computer, and the first change to it can pause the game for a few seconds."
const ASK_EDITION_DESC := "Show the Faithful / Ascension choice each time the game starts. Holding Shift at launch shows it anyway."
const RULES_DESC := "The rules this campaign plays by. Chosen when a new game starts and fixed until it ends."

var asc_open := false                 # the Ascension page is the one showing
var asc_tab := 0


func is_ascension() -> bool:
	return settings != null and String(settings.get("edition")) == "ascension"


# The campaign's rules, for the read-only row (sim/Campaign.gd `rules`, set by
# the edition a campaign was started under; Main.rules() is what the sim reads).
var campaign = null


# Main.rules, when wired: the rules the sim is actually reading (a level played
# outside a campaign takes the edition's, which `campaign` alone cannot say).
var rules_source := Callable()


func rules_text() -> String:
	if rules_source.is_valid():
		return "Ascension" if String(rules_source.call()) == "ascension" else "Faithful"
	var r := String(campaign.get("rules")) if campaign != null and campaign.get("rules") != null else "faithful"
	return "Ascension" if r == "ascension" else "Faithful"


# The tabs: every registry group that has a row, in registry order, then
# Gameplay. A group with no rows has no tab.
static func asc_tabs() -> Array:
	var out: Array = []
	for g in LookRows.GROUPS:
		if not LookRows.rows_in(String(g)).is_empty():
			out.append(String(g))
	out.append(ASC_GAMEPLAY)
	out.append(ASC_VIEWER)
	if SHOW_DEBUG_TAB:
		out.append(ASC_DEBUG)
	return out


# True when the open Ascension tab is the model viewer.
func asc_viewer_open() -> bool:
	if not (is_ascension() and asc_open):
		return false
	var tabs := asc_tabs()
	return String(tabs[clampi(asc_tab, 0, tabs.size() - 1)]) == ASC_VIEWER


# Several look keys at once (the model viewer's per-tribe pick): each through
# set_look_value, then one look_applied for Main's live apply.
func apply_look_values(changes: Dictionary) -> void:
	if settings == null or changes.is_empty():
		return
	var before: Dictionary = settings.look_values()
	for k in changes:
		settings.set_look_value(String(k), changes[k])
	_look_done(before)


func set_asc_tab(i: int) -> void:
	var n := asc_tabs().size()
	var to := posmod(i, n)
	if to != asc_tab:
		list_scroll = 0
		# Entering the Debug tab: re-read the window (fullscreen, resolution),
		# which the standalone menu does on open.
		if String(asc_tabs()[to]) == ASC_DEBUG and debug_menu != null:
			debug_menu.sync_state()
	asc_tab = to


# OURS: the PauseMenu's DebugMenu, the Debug tab's whole model.
var debug_menu = null


# A row of the page, shaped like the engine's items (same x, anchor, font slot).
static func _asc_base(kind: String, type: int, text: String, slot := 2) -> Dictionary:
	return {"kind": kind, "type": type, "id": -1, "text": text, "fx": 0, "fy": 0,
		"anchor": [1, 0], "align": [1, 0], "slot": slot, "style_select": 0,
		"wrap": 640, "step": 30, "submenu": -1, "callback": ""}


static func _fy(y: int) -> int:
	return (y << 16) / 480


# A value row of ours.
static func _ours_item(ours: String, label: String, key := "") -> Dictionary:
	var it := _asc_base("value", 10, label)
	it["k"] = -1
	it["get"] = ""
	it["values"] = []
	it["value_text"] = []
	it["numbers"] = false
	it["disabled"] = false
	it["ours"] = ours
	it["key"] = key
	return it


# The page's items: tab strip, master row, the open tab's list, Back.
func asc_items() -> Array:
	var tabs := asc_tabs()
	asc_tab = clampi(asc_tab, 0, tabs.size() - 1)
	var out: Array = []
	for i in range(tabs.size()):
		var t := _asc_base("button", 5, String(tabs[i]), 1)
		t["ours"] = "asc_tab"
		t["key"] = String(tabs[i])
		t["tab_index"] = i
		t["lit"] = i == asc_tab
		# Centred on the screen, TAB_PITCH art pixels apart (glyph pixels, so
		# the strip keeps its shape at every resolution and menu scale).
		t["fx_px"] = (float(i) + 0.5 - float(tabs.size()) * 0.5) * TAB_PITCH
		t["fy"] = _fy(TAB_Y)
		out.append(t)
	var entries: Array = []
	var tab_name := String(tabs[asc_tab])
	# The master Look row sits on every tab of look rows (and Debug); Gameplay
	# and the Viewer go without it, and their content moves up into its place.
	var has_master := tab_name != ASC_GAMEPLAY and tab_name != ASC_VIEWER
	if has_master:
		var master := _ours_item("look_master", "Look")
		master["fy"] = _fy(MASTER_Y)
		master["first"] = true            # where the keyboard starts
		master["desc"] = MASTER_DESC
		out.append(master)
		var qual := _ours_item("quality", "Quality")
		qual["fy"] = _fy(QUALITY_Y)
		qual["desc"] = QUALITY_DESC
		out.append(qual)
	else:
		out[asc_tab]["first"] = true      # the keyboard starts on the open tab
	if tab_name == ASC_GAMEPLAY:
		var rules := _ours_item("rules", "Rules")
		rules["disabled"] = true          # read-only
		rules["desc"] = RULES_DESC
		entries.append(rules)
		entries.append(_asc_base("text", 3, "Fixed when a campaign starts", 1))
		var ask := _ours_item("ask_edition", "Ask edition at launch")
		ask["desc"] = ASK_EDITION_DESC
		entries.append(ask)
	elif tab_name == ASC_VIEWER:
		pass                              # the viewer draws itself (PauseMenu)
	elif tab_name == ASC_DEBUG:
		if debug_menu != null:
			for id in DEBUG_ROW_IDS:
				var d: Dictionary
				if id == "curve":
					d = _asc_base("slider", 13, "World curvature", 2)
					d["get"] = ""
					d["k"] = -1
				else:
					d = _ours_item("debug", String(debug_menu.row_label(id)), id)
					d["disabled"] = id == "curve_caption"     # a caption, not a control
				d["ours"] = "debug"
				d["key"] = id
				entries.append(d)
	else:
		for r in LookRows.rows_in(tab_name):
			var row_it := _ours_item("look_key", String(r["label"]), String(r["key"]))
			row_it["desc"] = LookRows.desc_for(String(r["key"]))
			entries.append(row_it)
	for e in entries:
		e["h"] = ROW_H
	_layout_list(entries, LIST_TOP if has_master else MASTER_Y)
	out.append_array(entries)
	for k in range(recs.size()):
		if String((recs[k] as Dictionary).get("callback", "")) == BACK_CALLBACK:
			var back := item_from(recs[k])
			back["k"] = k
			back["fy"] = _fy(440)
			for row in options_rows(fe.get("options", {}), recs, 0, gamma_shown):
				if int(row[0]) == k:
					back["fy"] = int(row[1])
			out.append(back)
			break
	return out


# Place the entries from list_scroll: clamps the scroll, gives each its design
# y ("ly"), height ("lh"), list index ("list"), `fy` and whether it is inside the
# window ("vis"). Entries above the scroll or past the bottom are not visible.
func _layout_list(entries: Array, top := LIST_TOP) -> void:
	_list_h = []
	for e in entries:
		_list_h.append(int(e["h"]))
	list_scroll = clamp_scroll(_list_h, list_scroll)
	var y := top
	for i in range(entries.size()):
		var e: Dictionary = entries[i]
		var h := int(e["h"])
		e["list"] = i
		e["lh"] = h
		if i < list_scroll:
			e["vis"] = false
			e["ly"] = top
		else:
			e["vis"] = y + h <= LIST_BOTTOM
			e["ly"] = y
			y += h
		e["fy"] = (int(e["ly"]) << 16) / 480


# The list scroll maths, static so the suite can pin it. `h` is the entries'
# heights; the window is `view` tall.
static func max_scroll(h: Array, view := LIST_BOTTOM - LIST_TOP) -> int:
	var s := h.size()
	var acc := 0
	while s > 0 and acc + int(h[s - 1]) <= view:
		acc += int(h[s - 1])
		s -= 1
	return s


static func clamp_scroll(h: Array, s: int, view := LIST_BOTTOM - LIST_TOP) -> int:
	return clampi(s, 0, max_scroll(h, view))


# How many entries from `s` on fit in the window.
static func visible_count(h: Array, s: int, view := LIST_BOTTOM - LIST_TOP) -> int:
	var acc := 0
	var n := 0
	for i in range(s, h.size()):
		acc += int(h[i])
		if acc > view:
			break
		n += 1
	return n


# The smallest move of `s` that puts entry `idx` in the window.
static func scroll_to_show(h: Array, s: int, idx: int, view := LIST_BOTTOM - LIST_TOP) -> int:
	s = clamp_scroll(h, s, view)
	if idx < s:
		return clamp_scroll(h, idx, view)
	while idx >= s + visible_count(h, s, view) and s < h.size() - 1:
		s += 1
	return clamp_scroll(h, s, view)


# The visible entry whose band holds design y, or -1 (items as items() built).
static func list_item_at(items: Array, y: float) -> int:
	for i in range(items.size()):
		var it: Dictionary = items[i]
		if it.has("list") and bool(it["vis"]) and y >= float(it["ly"]) \
				and y < float(it["ly"] + it["lh"]):
			return i
	return -1


# The scrollbar in design units: {"track": Rect2, "thumb": Rect2}, or {} when
# the whole list fits.
static func bar_geometry(h: Array, s: int, view := LIST_BOTTOM - LIST_TOP) -> Dictionary:
	var mx := max_scroll(h, view)
	if mx <= 0:
		return {}
	var total := 0
	for v in h:
		total += int(v)
	var th := float(view)
	var thumb_h := clampf(th * float(view) / float(total), BAR_MIN_THUMB, th)
	var ty := float(LIST_TOP) + (th - thumb_h) * float(clampi(s, 0, mx)) / float(mx)
	return {"track": Rect2(BAR_X, LIST_TOP, BAR_W, th),
		"thumb": Rect2(BAR_X, ty, BAR_W, thumb_h)}


# The scroll a thumb grabbed `grab_dy` below its top puts under design y `y`.
static func scroll_from_bar(h: Array, y: float, grab_dy: float,
		view := LIST_BOTTOM - LIST_TOP) -> int:
	var g := bar_geometry(h, 0, view)
	if g.is_empty():
		return 0
	var free: float = (g["track"] as Rect2).size.y - (g["thumb"] as Rect2).size.y
	var t := clampf((y - grab_dy - float(LIST_TOP)) / maxf(free, 1.0), 0.0, 1.0)
	return clamp_scroll(h, int(round(t * float(max_scroll(h, view)))), view)


# True when design point `p` is over the list window (wheel target).
static func over_list(p: Vector2) -> bool:
	return p.y >= LIST_TOP and p.y < LIST_BOTTOM


# True when the Ascension page (its scrolling list) is the one showing.
func has_list() -> bool:
	return is_ascension() and asc_open


func bar() -> Dictionary:
	return bar_geometry(_list_h, list_scroll) if has_list() else {}


# Screens call these after the input; each returns true when the scroll moved
# (the screen then rebuilds its items).
func scroll_by(n: int) -> bool:
	var was := list_scroll
	list_scroll = clamp_scroll(_list_h, list_scroll + n)
	return list_scroll != was


func scroll_set(s: int) -> bool:
	var was := list_scroll
	list_scroll = clamp_scroll(_list_h, s)
	return list_scroll != was


# Bring list entry `idx` into the window (keyboard selection).
func reveal(idx: int) -> bool:
	var was := list_scroll
	list_scroll = scroll_to_show(_list_h, list_scroll, idx)
	return list_scroll != was


# Page Up / Down: the selection (an entry index) and the window both move by a
# screenful. Returns the new selection.
func page(sel: int, dir: int) -> int:
	var n := maxi(visible_count(_list_h, list_scroll), 1)
	var to := clampi(sel + dir * n, 0, maxi(_list_h.size() - 1, 0))
	list_scroll = clamp_scroll(_list_h, list_scroll + dir * n)
	reveal(to)
	return to


# ---- values ----------------------------------------------------------------

func _raw(key: String):
	if settings != null:
		return settings.get(key)
	if not _session.has(key):
		_session[key] = _default_raw(key)
	return _session[key]


func _default_raw(key: String):
	for cb in SOURCES:
		var s: Array = SOURCES[cb]
		if String(s[0]) != key:
			continue
		var v := compiled_default(cb, fe.get("defaults", []))
		match String(s[1]):
			"bool":
				return v == 1
			"slider9":
				return (v >> 9) if v >= 0 else 0
			"gamma":
				return (v / 150 + 76) if v >= 0 else 256
			_:
				if key == "filtering":
					return int((fe.get("options", {}) as Dictionary).get("filtering_index", 1))
				return maxi(v, 0)
	if key == "screen_res":
		return ""
	return 0


func _store(key: String, val) -> void:
	if settings != null:
		settings.set(key, val)
	else:
		_session[key] = val


# The item's current value, as its record holds it.
func value(it: Dictionary) -> int:
	if it.has("ours"):
		return _ours_value(it)
	var cb := String(it.get("get", ""))
	if not SOURCES.has(cb):
		return 0
	var s: Array = SOURCES[cb]
	var raw = _raw(String(s[0]))
	match String(s[1]):
		"bool":
			return 1 if bool(raw) else 0
		"slider9":
			return int(raw) << 9
		"gamma":
			return 150 * (int(raw) - 76)
	return int(raw)


func set_value(it: Dictionary, v: int) -> void:
	if it.has("ours"):
		if String(it.get("key", "")) == "curve" and debug_menu != null:
			debug_menu.set_curve_value(v)       # the Debug tab's slider
		return                                  # the rest act through activate()
	var cb := String(it.get("get", ""))
	if not SOURCES.has(cb):
		return
	var s: Array = SOURCES[cb]
	var key := String(s[0])
	match String(s[1]):
		"bool":
			_store(key, v != 0)
		"slider9":
			_store(key, clampi(v >> 9, 0, 127))       # 0x4c4cb0: sar 9, clamp
		"gamma":
			_store(key, clampi(v / 150 + 76, 0, 0x200))   # 0x4c4dd0: idiv, clamp
		_:
			_store(key, v)
	var keys: Array = [key]
	if cb == QUICK_DEFAULTS_GET:
		var q := quick_default(v)
		for k in q:
			_store(k, q[k])
			keys.append(k)
	_persist(keys)
	for k in keys:
		changed.emit(k)


func _persist(keys: Array) -> void:
	if settings != null and settings.has_method("save_options"):
		settings.save_options(keys)


# "%s : <%s>" (types 8/10/11, 0x45ca66 / 0x45d15f / 0x45d26c) or "<%d>" (12).
func value_text(it: Dictionary) -> String:
	if String(it.get("ours", "")) == "debug":
		return debug_menu.item_text_id(String(it["key"])) if debug_menu != null else String(it["text"])
	if it.has("ours"):
		return "%s : <%s>" % [it["text"], _ours_word(it)]
	var t := int(it["type"])
	var v := value(it)
	var word := ""
	match t:
		10:
			var vals: Array = it["values"]
			var idx := clampi(v, 0, maxi(vals.size() - 1, 0))
			if bool(it["numbers"]):
				word = str(int(vals[idx])) if not vals.is_empty() else ""
			else:
				var vt: Array = it["value_text"]
				word = String(vt[idx]) if idx < vt.size() else ""
		11:
			var pair: Array = {1: [235, 236], 2: [233, 234], 3: [265, 266]}.get(
				int(it["toggle_kind"]), [233, 234])
			word = String(strings.get(str(pair[0] if v != 0 else pair[1]), ""))
		8:
			if String(it.get("get", "")) == SCREEN_RES_REFRESH:
				word = screen_res_text(String(_raw("screen_res")))
			else:
				# OURS: Device Selection names the one device we have.
				word = RenderingServer.get_video_adapter_name()
			if word == "":
				word = String(strings.get("331", "None"))
		12:
			return "%s : <%d>" % [it["text"], v]
	return "%s : <%s>" % [it["text"], word]


# L"%d x %d" (0x5d4798) of the mode; "" is the window.
static func screen_res_text(res: String) -> String:
	var wh := res.split("x")
	if wh.size() == 2:
		return "%d x %d" % [int(wh[0]), int(wh[1])]
	var sz := DisplayServer.window_get_size()
	return "%d x %d" % [sz.x, sz.y]


# FUN_0045b460 and the per-type activations (action 1 = Enter / left click,
# 2 = Right, 3 = Left / right click). Buttons act on 1 only. Returns what the
# SCREEN must do: "" (handled here), "tab", "back", or "other".
func activate(it: Dictionary, action := 1) -> String:
	var kind := String(it.get("kind", ""))
	if kind == "value":
		if bool(it.get("disabled", false)):
			return ""
		if it.has("ours"):
			return _ours_activate(it, action)
		var v := value(it)
		match int(it["type"]):
			10:
				var n := maxi((it["values"] as Array).size(), 1)
				set_value(it, posmod(v + (1 if action == 1 or action == 2 else -1), n))
			11:
				set_value(it, 0 if v != 0 else 1)
			12:
				var lo := int(it["min"])
				var hi := int(it["max"])
				v += 1 if action == 1 or action == 2 else -1
				set_value(it, lo if v > hi else (hi if v < lo else v))
			8:
				if String(it.get("get", "")) == SCREEN_RES_REFRESH:
					_store("screen_res", next_mode(String(_raw("screen_res")), action))
					_persist(["screen_res"])
					changed.emit("screen_res")
				else:
					print("OPTIONS %s: not implemented (one device)" % it["text"])
		return ""
	if kind == "slider":
		if action == 2 or action == 3:
			set_value(it, step_value(value(it), action == 2))
		return ""
	if String(it.get("ours", "")) == "asc_tab":
		# Enter / click opens the tab; Right / Left step to the next / previous.
		var i := int(it["tab_index"])
		set_asc_tab(i if action == 1 else i + (1 if action == 2 else -1))
		return "tab"
	if action != 1:
		return ""
	var cb := String(it.get("callback", ""))
	if TAB_CALLBACK.has(cb):
		tab = int(TAB_CALLBACK[cb])
		return "tab"
	if cb == BACK_CALLBACK:
		return "back"
	return "other"


# A click on a slider bar (screen coordinates): on the knob it grabs (returns
# true); anywhere else it steps 1/16 of the range towards the pointer.
func press_slider(it: Dictionary, mx: int, bar_x: int, bar_w: int, knob_w: int) -> bool:
	var v := value(it)
	var kx := knob_x(bar_x, bar_w, knob_w, v)
	if mx >= kx and mx < kx + knob_w:
		return true
	set_value(it, step_value(v, mx > kx))
	return false


func drag_slider(it: Dictionary, mx: int, bar_x: int, bar_w: int, knob_w: int) -> void:
	var v := drag_value(mx, bar_x, bar_w, knob_w)
	if v != value(it):
		set_value(it, v)


# ---- the Ascension rows' values and actions ---------------------------------

func _ours_value(it: Dictionary) -> int:
	if String(it["ours"]) == "debug":
		return debug_menu.curve_value() if debug_menu != null else 0
	match String(it["ours"]):
		"look_master":
			return LookRows.MASTER_STATES.find(String(settings.look_state()))
		"quality":
			return LookRows.QUALITY_NAMES.keys().find(str(settings.quality))
		"look_key":
			return maxi(LookRows.choice_index(LookRows.row_for(String(it["key"])),
				settings.get(String(it["key"]))), 0)
	return 0


func _ours_word(it: Dictionary) -> String:
	match String(it["ours"]):
		"rules":
			return rules_text()
		"ask_edition":
			return "Yes" if bool(settings.ask_edition) else "No"
		"look_master":
			return String(LookRows.MASTER_NAMES[String(settings.look_state())])
		"quality":
			return String(LookRows.QUALITY_NAMES[str(settings.quality)])
		"look_key":
			return LookRows.choice_name(LookRows.row_for(String(it["key"])),
				settings.get(String(it["key"])))
	return ""


# Returns "" (handled here) like activate()'s value arm; a group change asks
# the screen to rebuild ("tab" does that).
func _ours_activate(it: Dictionary, action: int) -> String:
	match String(it["ours"]):
		"ask_edition":
			settings.set_ask_edition(not bool(settings.ask_edition))
		"debug":
			if debug_menu != null:
				debug_menu.activate_id(String(it["key"]), action)
		"look_master":
			var cur := String(settings.look_state())
			var nxt := LookRows.next_master(cur, not settings.look_custom.is_empty(), action)
			var before: Dictionary = settings.look_values()
			if settings.choose_look(nxt):
				_look_done(before)
		"quality":
			var was: Dictionary = settings.look_values()
			if settings.choose_quality("standard" if str(settings.quality) == "high" else "high"):
				_look_done(was)
		"look_key":
			var key := String(it["key"])
			var row := LookRows.row_for(key)
			var before2: Dictionary = settings.look_values()
			settings.set_look_value(key, LookRows.step(row, settings.get(key), action))
			_look_done(before2)
	return ""


func _look_done(before: Dictionary) -> void:
	settings.save_look()
	var keys: Array = []
	for k in before:
		if before[k] != settings.get(k):
			keys.append(k)
	look_applied.emit(keys)
