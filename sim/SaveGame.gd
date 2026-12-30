extends RefCounted
#
# SAVED GAMES — ours. docs/formats/save-game.md §7, "Our save format".
#
# sim/SaveState.gd does the generic work (an identity-preserving snapshot of
# everything reachable from Main); this file is the policy around it — what is
# bound rather than saved, which class statics belong to the game, how the
# nodes a snapshot cannot carry are rebuilt — and the harness hooks the
# round-trip check (tools/verify_save_roundtrip.sh) drives.
#
# The load sequence mirrors the original's FUN_00427730 (save-game.md §4.2):
# the level is built fresh from its files (our scene reload, their 0x485660 +
# 0x485f80), the snapshot is poured over it (their 0x426e60 fread), and only
# then are the derived things rebuilt — the original rebuilds its thing lists,
# census and caches (0x4ee300, 0x4ecac0), we rebuild the scene nodes, the
# terrain mesh and the ground markers.

const SaveState = preload("res://sim/SaveState.gd")
const UnitSpriteScene = preload("res://render/UnitSprite.gd")
const Buildings = preload("res://sim/Buildings.gd")
const ReincSite = preload("res://sim/ReincarnationSite.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const TerrainMaterial = preload("res://render/TerrainMaterial.gd")

const MAGIC := "POPGSAVE"
const VERSION := 1

# Static (class-level) variables that are GAME state. Everything else static is
# a load-once table or a cache, rebuilt identically by any run.
const STATICS := {
	"res://sim/DrawClock.gd": ["limit", "throttle", "steps", "frames", "iter_steps",
		"iterations", "turn_pending", "turned", "person_steps", "_acc", "_iter_acc",
		"measured_fps", "_fps_acc", "_fps_n"],
	"res://sim/ThingOrder.gd": ["_next_serial", "_next_link"],
	"res://sim/Person.gd": ["arma_mode"],
	# The alliance matrix (0x9608b6, the original's snapshot +0xa0).
	"res://sim/Alliances.gd": ["masks"],
	"res://render/GlobeMesh.gd": ["game_speed"],
	# Not game state: the differ's names for building ids (id_labels). Carried
	# so an id of a building already gone at the save, still held in some
	# cache, prints under the same name in the run that loads it.
	"res://sim/SaveGame.gd": ["_known_labels"],
}

# Main variables bound to the loading run's own object instead of saved: the
# player's options and read-only data every load rebuilds the same.
const MAIN_BIND := ["settings", "constants", "models", "atlas", "unit_anim",
	"effect_sprites",
	# The Ascension mesh caches: a mesh is not saved, so a carried cache came back
	# holding nulls and drew the original's model in their place.
	"ascension_models"]

# Node scripts whose variables ARE saved (their nodes are rebuilt and the
# state poured in): a person's sprite carries the animation clocks the sim
# reads back (bank, frame, the stepper countdown, the freeze).
const NODE_STATE := ["res://render/UnitSprite.gd", "res://audio/SfxPlayer.gd",
	"res://render/BuildingSmoke.gd", "res://render/BuildingDebris.gd",
	"res://render/BuildingFire.gd"]

const SKIP := {
	# Main's building-pick memo (_building_at_screen): keyed by Godot's process
	# frame counter, which a loading run counts from its own start, so a carried
	# memo could answer a later frame's pick with the saving run's pointer.
	"res://Main.gd": ["_bpick_memo_frame", "_bpick_memo_pos", "_bpick_memo",
		# The native route oracle's marker snapshot (derived; keyed by instance id).
		"_oracle_markers", "_oracle_markers_key",
		# The Ascension debris chunks, whose meshes a save cannot carry (they came
		# back empty), and the falls being drawn: the loading run makes its own.
		"_asc_debris", "_collapses"],
	# The route planner's derived caches (RoutePlanner "THE PROBE MEMOS" and the
	# on-foot early-out's land labels): stamped, so a loading run rebuilds them
	# on its first search, and ~300 KB of packed arrays a save need not carry.
	"res://sim/RoutePlanner.gd": ["_pass_memo", "_slope_memo", "_cls_memo", "_foot_memo", "_tm_valid",
		"_tm_world", "_tm_epoch", "_tm_ne", "_nav", "_nav_world_id",
		# The native core (sim/NativeRoute.gd): the loading run's own object.
		"native", "native_check", "native_oracle",
		# The pass-through memo: per search (cleared at the start of every
		# find), and the native core keeps its own copy in C++.
		"_memo_ctx"],
	"res://render/UnitSprite.gd": ["_pool", "_half"],
	# A chimney's plume: its clocks, RNG and lifetime are saved; the sprite,
	# the effect bank and the Ascension plume mesh are the rebuilt node's own.
	"res://render/BuildingSmoke.gd": ["_fx", "_sprite", "_asc_mi"],   # _asc_mi: the Ascension plume, made on first use
	# A flame: its counters and end mark are state; the model is the rebuilt node's own.
	"res://render/BuildingFire.gd": ["_mesh", "_camera"],
	# The sound bank: its two RNGs are state (which variant plays decides how
	# long the sound lives), its tables and stream caches are the loading run's.
	"res://audio/AudioBank.gd": ["sfx", "music", "events", "drones", "loaded", "low_bank",
		"low_quality", "event_table", "_event_by_name", "_by_index", "_cache", "_drone_cache"],
	# The effect voices: the records, the per-slot bookkeeping and the RNG are
	# state; the players, the bank and the wiring are the loading run's own.
	"res://audio/SfxPlayer.gd": ["bank", "listener", "trace", "trace_tick", "now_ms",
		"_voices", "start_count", "debounced", "space_rolls", "silenced", "last_length",
		"virtual_clock"],
}

# Harness (verification) state, kept out of Main so a load cannot overwrite it.
static var save_at := -1
static var save_path := ""
static var dump_at := -1
static var dump_path := ""
static var dump_ticks: Array = []    # --dump-ticks a,b,c <dir>: one dump per tick, no quit
static var dump_dir := ""
static var load_path := ""          # survives the scene reload a load is
static var _loaded := false
# The in-game path, driven by the harness: save into a slot at a tick, and
# load a slot at a tick through the same scene reload the pause menu uses.
static var save_slot_at := -1
static var save_slot_no := 0
static var load_slot_at := -1
static var load_slot_no := 0
# --menu-load-slot-at T slot: the player's own Load — the game paused, then the
# pause menu's action with its loading screen (menu_action).
static var menu_load_at := -1
static var menu_load_no := 0
# --load-file-at T path: the same begin_load a slot gets, from a named file —
# how a harness loads a save of the OTHER campaign, whose slots that
# campaign's Load list never shows (SaveGame.slot_path is per campaign).
static var load_file_at := -1
static var load_file_path := ""
# --pause-action-at T action: the pause menu's action (Main._on_pause_menu:
# restart, quit_level...) once, at sim tick T — after a load, the player's
# Restart Level. Static, so it outlives the load's scene reload.
static var pause_action_at := -1
static var pause_action := ""


static var _args_parsed := false
# The harness's reproducible mode (--deterministic, implied by the harness
# flags below; use it with Godot's --fixed-fps 20). The turn scheduler runs on
# the sum of the frames' deltas, which --fixed-fps N makes exactly 1/N s each,
# so the turns fall on the same frames every run. Three other wall clocks reach
# the sim and this mode removes each: Main's route-planning budget (OURS, a cap on
# planning cost per tick) is lifted; the effect voices end on drawn-frame time
# instead of the audio thread's (SfxPlayer.virtual_clock — a sound record's
# life gates the sim through has_sound); and the sound bank's variant RNG is
# seeded fixed instead of from the clock (AudioBank — the variant's length is
# the record's life). Without it a run does not even repeat itself, saved or
# not.
static var deterministic := false


static func parse_args(a: PackedStringArray) -> void:
	if _args_parsed:
		return
	_args_parsed = true
	for i in a.size():
		if a[i] in ["--deterministic", "--save-at", "--dump-at", "--dump-ticks", "--load-save",
				"--save-slot-at", "--load-slot-at", "--menu-load-slot-at", "--load-file-at"]:
			deterministic = true
		if a[i] == "--save-at" and i + 2 < a.size():
			save_at = int(a[i + 1])
			save_path = a[i + 2]
		elif a[i] == "--dump-ticks" and i + 2 < a.size():
			for t in a[i + 1].split(","):
				dump_ticks.append(int(t))
			dump_dir = a[i + 2]
		elif a[i] == "--dump-at" and i + 2 < a.size():
			dump_at = int(a[i + 1])
			dump_path = a[i + 2]
		elif a[i] == "--load-save" and i + 1 < a.size():
			load_path = a[i + 1]
		elif a[i] == "--save-dir" and i + 1 < a.size():
			slot_dir = a[i + 1]             # keeps a harness out of the player's saves
			load("res://sim/Campaign.gd").file_dir = slot_dir   # ...and its campaign files
		elif a[i] == "--save-slot-at" and i + 2 < a.size():
			save_slot_at = int(a[i + 1])
			save_slot_no = int(a[i + 2])
		elif a[i] == "--load-slot-at" and i + 2 < a.size():
			load_slot_at = int(a[i + 1])
			load_slot_no = int(a[i + 2])
		elif a[i] == "--menu-load-slot-at" and i + 2 < a.size():
			menu_load_at = int(a[i + 1])
			menu_load_no = int(a[i + 2])
		elif a[i] == "--pause-action-at" and i + 2 < a.size():
			pause_action_at = int(a[i + 1])
			pause_action = a[i + 2]
		elif a[i] == "--load-file-at" and i + 2 < a.size():
			load_file_at = int(a[i + 1])
			load_file_path = a[i + 2]


# True while a load is waiting to be poured in: the level-start actions that
# the snapshot already contains (the opening rite) must not run.
static func loading() -> bool:
	return load_path != "" and not _loaded


static func _policy(s: SaveState, main: Object) -> void:
	var sk := {}
	for p in SKIP:
		var d := {}
		for n in SKIP[p]:
			d[n] = true
		sk[p] = d
	s.skip = sk
	for n in MAIN_BIND:
		s.bind[n] = true
	for p in NODE_STATE:
		s.node_state[p] = true
	var b = main.get("buildings")
	if b != null:
		for id in b.items:
			s.id_tokens[int(id)] = true
	# ...and the ids of buildings already gone, still held elsewhere (the light
	# field's per-cell building record): the same tokens, so the differ names
	# them alike in both runs.
	for id in _known_labels:
		s.id_tokens[int(id)] = true


static func snapshot(main: Object) -> SaveState:
	id_labels(main)
	var sv = main.get("sfx_voices")
	if sv != null and sv.has_method("prepare_save"):
		sv.prepare_save()
	var s := SaveState.new()
	_policy(s, main)
	s.encode(main, STATICS)
	return s


static func write(main: Object, path: String, name := "") -> int:
	var t0 := Time.get_ticks_msec()
	var s := snapshot(main)
	var t1 := Time.get_ticks_msec()
	var body := s.to_bytes()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open_compressed(path, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return FileAccess.get_open_error()
	f.store_pascal_string(MAGIC)
	f.store_32(VERSION)
	f.store_var({"level_res": str(main.get("level_res")) if main.get("level_res") != null else "",
		"campaign": _campaign_block(main.get("campaign")),
		# A standalone game's hints word (a campaign's rides in its block).
		"hints": _standalone_hints_of(main),
		# The rules the game was played under (rule 5), for a load of the other
		# edition to be refused (ui/EditionPrompt.gd): a campaign's also ride
		# in its block; a standalone level's are only here. Header only — the
		# snapshot body, and so the round trip, is untouched.
		"rules": String(main.call("rules")) if main.has_method("rules") else "",
		"name": name,
		"turn": int(main.get("sim_ticks")) if main.get("sim_ticks") != null else 0,
		"saved": Time.get_datetime_string_from_system()})
	f.store_64(body.size())
	f.store_buffer(body)
	f.close()
	print("SAVE_WRITE %s records=%d bytes=%d keep=%d encode_ms=%d total_ms=%d"
		% [path, s.recs.size(), body.size(), s.keep_count, t1 - t0,
			Time.get_ticks_msec() - t0])
	return OK


# The campaign progress a save was made with (the original's SAVGAMnn.HDR,
# §2): {} for a standalone level.
static func _campaign_block(c) -> Dictionary:
	if c == null:
		return {}
	var out := {}
	for k in ["level", "spells", "buildings", "completed", "opened", "rules", "hints",
			"set_name"]:
		out[k] = c.get(k)
	return out


static func _standalone_hints_of(main: Object) -> int:
	var m = main.get("messages")
	if m != null:
		return int(m.hints_shown)
	var sh = main.get("_standalone_hints")
	return int(sh) if sh != null else 0


# A save's header (level, name, turn, when), without decoding the body; {} if
# the file is missing or not ours.
static func header(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return {}
	if f.get_pascal_string() != MAGIC or f.get_32() != VERSION:
		return {}
	var h = f.get_var()
	return h if h is Dictionary else {}


static func level_of(path: String) -> String:
	return String(header(path).get("level_res", ""))


static func read(path: String) -> SaveState:
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return null
	if f.get_pascal_string() != MAGIC or f.get_32() != VERSION:
		return null
	f.get_var()
	var n := f.get_64()
	var body := f.get_buffer(n)
	var s := SaveState.new()
	if not s.from_bytes(body):
		return null
	return s


# ------------------------------------------------------------- the slots --
#
# The original's slots (save-game.md 1.1, DECODED from the list filler
# FUN_004c4040): the Save Game list holds slots 1..8, the Load Game list the
# same eight plus slot 9 named lang 1183 "Quicksave"; an entry whose saved
# name is empty reads lang 284 "(No Name)", a missing file an empty row. The
# quick save / quick load keys and the Auto Quick Save write slot 9 or 10.
# Our files are our own format (one file per slot, header + snapshot) under
# user://save/, named after the original's SAVGAMnn.

const ExeRules = preload("res://sim/ExeRules.gd")
const SLOT_DIR := "user://save"
const SAVE_ROWS := 8                # FUN_004c4040: [list+0x1c] = 8 for the Save list
const LOAD_ROWS := 9                # ...and 9 for the Load list (arg 1)
const QUICK_SLOT := 9               # 0x4ab77d: [0x89ce5b] != 1 -> slot 9
const QUICK_SLOT_ALT := 10          # 0x4ab78b: [0x89ce5b] == 1 -> slot 10
const STR_NO_NAME := 284            # [0x973018]
const STR_QUICKSAVE := 1183         # [0x973e24]

static var slot_dir := SLOT_DIR     # a test points this somewhere else


# The prefix is the campaign's: "SAVGAM" in D3DPopTB.exe (0x0059c1d0),
# "MDSGAM" in D3DPopTBUW.exe (0x005a4094), so the two games keep separate
# slots (docs/formats/uw-exe.md; ExeRules.select picks it at level load).
static func slot_path(n: int, prefix := "") -> String:
	var pre := prefix if prefix != "" else String(ExeRules.current["save_prefix"])
	return "%s/%s%02d.sav" % [slot_dir, pre, n]


# The rows of the Save (8) or Load (9) list: [{slot, name, used, path}], names
# as FUN_004c4040 builds them. `strings` is lang00 (id -> text) when
# available. `prefix` names the game whose slots to list ("MDSGAM" for the UW
# front end's Load, menu-system.md §13); empty = the level's own
# (ExeRules.current).
static func slot_rows(for_load: bool, strings: Dictionary = {}, prefix := "") -> Array:
	var out: Array = []
	var n := LOAD_ROWS if for_load else SAVE_ROWS
	for slot in range(1, n + 1):
		var path := slot_path(slot, prefix)
		var h := header(path)
		var nm := ""
		if not h.is_empty():
			nm = String(h.get("name", ""))
			if nm == "":
				nm = String(strings.get(str(STR_NO_NAME), "(No Name)"))
			if slot == QUICK_SLOT:
				nm = String(strings.get(str(STR_QUICKSAVE), "Quicksave"))
		out.append({"slot": slot, "name": nm, "used": not h.is_empty(), "path": path})
	return out


# FUN_00427220 for slot n: silence the effects (0x426de0 -> 0x48b450(1)),
# write the snapshot under the typed name. True on success.
static func save_slot(main: Object, n: int, name: String) -> bool:
	if main.has_method("_silence_sfx"):
		main.call("_silence_sfx")
	return write(main, slot_path(n), name) == OK


# lang00 as {"id": text}, read once (the slot rows' "(No Name)" / "Quicksave").
static var _lang: Dictionary = {}

static func lang_strings() -> Dictionary:
	if not _lang.is_empty():
		return _lang
	var f := FileAccess.open("res://gamedata/lang00.json", FileAccess.READ)
	if f == null:
		return _lang
	var d = JSON.parse_string(f.get_as_text())
	var arr = d.get("strings", []) if d is Dictionary else d
	if arr is Array:
		for i in (arr as Array).size():
			_lang[str(i)] = String(arr[i])
	return _lang


# The pause menu's Save (OK / Enter on a named row) and Load (the Load button)
# — 0x4c44b0 and 0x4c4250.
static func menu_action(main: Object, action: String, slot: int, name: String) -> void:
	if slot <= 0:
		return
	if action == "save_slot":
		var ok := save_slot(main, slot, name)
		print("SAVE_SLOT %d name=%s %s" % [slot, name, "OK" if ok else "FAILED"])
	elif action == "load_slot":
		print("LOAD_SLOT %d" % slot)
		if not begin_load(main, slot, true):
			print("LOAD_SLOT %d failed: no save" % slot)
			if main.has_method("_set_paused"):
				main.call("_set_paused", false)


# FUN_00427730 for slot n: rebuild the save's level from its files and pour
# the snapshot over it (the scene reload; physics_hook does the pour).
static func begin_load(main: Object, n: int, screen := false) -> bool:
	return begin_load_path(main, slot_path(n), screen)


# `screen`: a load from the menu draws the loading screen first, as
# FUN_00427730 does (0x427854, "Loading..."). Those are drawn FRAMES of the
# level being left, and physics_hook runs at the top of every one of them, so
# the load is armed only in the step that reloads the scene: armed earlier,
# the old scene takes the snapshot and the reload then opens the level from
# its start.
static func begin_load_path(main: Object, path: String, screen := false) -> bool:
	var h := header(path)
	if String(h.get("level_res", "")) == "":
		return false
	var go := func():
		arm_load(path, h, main.get_script())
		main.get_tree().paused = false
		main.get_tree().reload_current_scene()
	if screen and main.has_method("_loading_then"):
		main.call("_loading_then", 0x427854, go)
	else:
		go.call()
	return true


# The load is pending from here: the next scene's first frame pours `path`.
static func arm_load(path: String, h: Dictionary, scr: Object) -> void:
	load_path = path
	_loaded = false
	restore_campaign(h, scr)
	scr.set("_front_end_passed", true)
	scr.set("_front_end_choice", "")


# FUN_00427730 step 2 for a save's header `h`, onto `scr` (Main's script, whose
# statics carry the choice through the reload): the slot's campaign block
# becomes the WORKING copy (SAVGAM00.HDR; ours the campaign file) before the
# level is built, so the reload starts the save's campaign level the ordinary
# way — and a later Restart Level or the next level carries on from it.
# OURS, Undiscovered Worlds: the original shipped the expansion as a separate
# program whose saves (MDSGAM, snapshot 0x6c) the base game cannot open, so it
# never had to switch campaigns on a load. Ours is one program: a save of
# either campaign restores THAT campaign — its set, so its levels and exe rules
# (ExeRules.select runs off the rebuilt level), and its own progress file —
# whichever campaign was being played when it was loaded. A block with no
# set_name (older saves) is the base campaign. Returns the Campaign written,
# or null for a standalone level, which is rebuilt by path.
static func restore_campaign(h: Dictionary, scr: Object) -> RefCounted:
	var lv := String(h.get("level_res", ""))
	var camp: Dictionary = h.get("campaign", {})
	if camp.is_empty():
		# A standalone level (a test map, the debug picker): rebuild it by path.
		scr.set("_level_override", lv)
		scr.set("_standalone_hints", int(h.get("hints", 0)))   # older saves: none
		return null
	var c = load("res://sim/Campaign.gd").new()
	var uw := String(camp.get("set_name", "levels")) == "levluw"
	if uw:
		c.use_uw()
	for k in camp:
		c.set(k, camp[k])
	c.save()
	scr.set("_campaign_set", "levluw" if uw else "levels")
	scr.set("_level_override", "")
	return c


# Stable names for building ids (node instance ids differ between processes):
# the building's creation order, `born`. Every id ever seen at a save, a load
# or a dump keeps its name, so an id still held after its building went (the
# light field's per-cell building record, say) prints the same in both runs.
static var _known_labels: Dictionary = {}

static func id_labels(main: Object) -> Dictionary:
	var b = main.get("buildings")
	if b != null:
		for id in b.items:
			_known_labels[int(id)] = "bld#%d" % int(b.items[id].get("born", -1))
	return _known_labels


# Paths that are not game state and legitimately differ between two runs of
# the same game (wall-clock timers, profilers, render caches, random visual
# seeds). tools/verify_save_roundtrip.sh ignores them; everything else must
# match to the bit.
const DUMP_IGNORE := [
	".sky_backdrop.", "._sky_last_ms", ".level_stats.timer_ms", ".combat.prof",
	".effect_sprites._tinted",
	".chunk_meshes", "._chunk_builder", "._walkers_drawn", "._units_basis",
	".terrain_stamp", "._portrait_node_id", ".overview", "._bracket",
	"._route_budget_left", ".planner.stat_find_us", "._swarm_marks", "*[pause]", "~._sim.prof[",
	"._sky_mu_",              # the sky shader-uniform cache (render only)
	"._blast_warm", "._blast_fx",   # the Blast look: variant warmed, effect nodes (render only)
	"._phys_frame_seen",      # Godot's own physics-frame counter, per process (the --press-key clock's cache)
	"._vfx_warm_next",        # the Ascension effects' shader-prewarm queue (render only; a loaded run rewarms)
	"._sunk_sprite_mats",     # sunk-sprite materials keyed by texture instance id (render cache, per process)
	"~combat.prof[",          # every Combat's wall-clock profiler (the angel's own sim too)
	"*[node]._stale",         # UnitSprite's "frame needs redrawing" flag (render only; set by the draw pass)
	"._audit_unit_since",     # --ai-log's stuck-unit audit, keyed by node instance id (per process)
	".ascension_models.",     # the Ascension mesh/material caches (render only; filled lazily as models come into view)
	"._spell_rope",           # the Ascension spell-rope VFX node (render only, built on first use)
	"._pile_meshes[",         # wood-pile mesh cache (render only, built on first use)
	"._blizzard_fx", "._bliz_tinted", "._bliz_roofs", "*[frost_age]",   # the Blizzard's look (render only, rebuilt on load)
	"._asc_debris", "._debris_dress", "._debris_fades", "._collapses",   # the Ascension debris look (render only)
	"._curved_asc",           # how many Ascension materials have the curvature so far (render only)
	"._bpick_memo",           # the building-pick memo, per process frame (render only, not saved)
	"._info_popup_subject[person]", "._popup_rest.key[person]",   # hover popup's subject: a node instance id (per process; UI only)
	"._bolt_mesh", "._bolt_plain_mat", "._bolt_glow_mat",   # the lightning look, made on
	"._bolt_after_mesh", "._bolt_after_mat", "._forks",     # first use (render only)
	"._scenery_shadow_tex", "._bfire_vfx", "._pfire_vfx",   # shadow texture, building/person fire looks
	"*[node].art_hidden",     # a sprite hidden under its Ascension 3D model (the look decides; render only)
	"~[asc][",                # a soul's Ascension spirit look (SpiritVfx: its random seed, model refs)
	"*[blid]",                # the Ascension angel breath's VfxLights handle (per-process allocator)
	"*.stat_find_us",         # RoutePlanner's wall-clock time in find() (--tick-prof only; measurement)
]


static func dump(main: Object, path: String) -> void:
	var s := snapshot(main)
	var lines := s.dump_lines(id_labels(main), DUMP_IGNORE)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string("\n".join(lines))
		f.store_string("\n")
		f.close()
	print("SAVE_DUMP %s lines=%d records=%d tick=%d" % [path, lines.size(), s.recs.size(),
		int(main.get("sim_ticks"))])


# Called first thing every frame, before the turn scheduler (Main._sim_frame):
# the harness's save / dump points and a pending load. True = the scene is
# going (a load began): skip the rest of this frame.
static func physics_hook(main: Object) -> bool:
	var t: int = int(main.get("sim_ticks"))
	if load_path != "" and not _loaded:
		_loaded = true
		var s := read(load_path)
		if s == null:
			print("SAVE_LOAD failed: %s" % load_path)
		else:
			apply(main, s)
		# The snapshot was taken at the top of a tick; this tick now runs on
		# from it exactly as the saving run's did.
	t = int(main.get("sim_ticks"))
	if save_at >= 0 and t >= save_at:
		save_at = -1
		write(main, save_path)
	if save_slot_at >= 0 and t >= save_slot_at:
		save_slot_at = -1
		print("SAVE_SLOT %d %s" % [save_slot_no, "OK" if save_slot(main, save_slot_no,
			"harness") else "FAILED"])
	if load_slot_at >= 0 and t >= load_slot_at:
		load_slot_at = -1
		if begin_load(main, load_slot_no):
			return true                     # the scene is going: nothing more this tick
	if menu_load_at >= 0 and t >= menu_load_at:
		menu_load_at = -1
		main.call("_set_paused", true)
		menu_action(main, "load_slot", menu_load_no, "")
		return true
	if load_file_at >= 0 and t >= load_file_at:
		load_file_at = -1
		if begin_load_path(main, load_file_path):
			return true
	if pause_action_at >= 0 and t >= pause_action_at and _loaded == (load_path != ""):
		pause_action_at = -1
		print("PAUSE_ACTION %s tick=%d" % [pause_action, t])
		if main.has_method("_on_pause_menu"):
			main.call("_on_pause_menu", pause_action)
		return true
	if dump_at >= 0 or not dump_ticks.is_empty():
		id_labels(main)                 # name every building id while it lives
	if not dump_ticks.is_empty() and t >= int(dump_ticks[0]):
		dump(main, "%s/dump_%d.txt" % [dump_dir, t])
		dump_ticks.pop_front()
	if dump_at >= 0 and t >= dump_at:
		dump_at = -1
		dump(main, dump_path)
		main.get_tree().quit()
	return false


# ------------------------------------------------------------------ the load --

static func apply(main: Object, s: SaveState) -> void:
	var t0 := Time.get_ticks_msec()
	_drop_old_caches(s)
	# The fresh level may already be in its opening planet view (the start
	# camera enters it on the first tick): leave it cleanly first, so its
	# node, sound mode and panel state are the ordinary ones the snapshot
	# expects to be poured over. _rederive re-enters it if the save was made
	# there.
	if bool(main.get("overview_on")) and main.has_method("_exit_overview"):
		main.call("_exit_overview")
	# What the fresh level holds before it is overwritten: its nodes (freed
	# unless the snapshot rebinds them) and its buildings (whose nodes are
	# reused when the same building still stands).
	var fresh := SaveState.new()
	_policy(fresh, main)
	fresh.encode(main, {})
	var fresh_nodes: Array = fresh.node_objs.values()
	var b = main.get("buildings")
	var fresh_items: Dictionary = b.items if b != null else {}
	var fresh_sites: Dictionary = main.get("_site_nodes")

	s.rebind_filter = func(sid: int, w: String) -> bool:
		# A person's (or a soul's) sprite belongs to that person: the fresh
		# level's node at the same list index is somebody else's. A chimney's
		# plume belongs to its building (_rebuild_smokes finds it there).
		return not w.ends_with("[node]") and not w.begins_with("._smokes[")
	SaveState.pouring = true
	s.apply(main)

	var made: Array = []
	_rebuild_unit_sprites(main, s, made)
	var id_map := _rebuild_buildings(main, fresh_items, fresh_sites, made)
	s.fix_ids(id_map)
	SaveState.pouring = false
	# A saved node whose instance id was a building id is that building's
	# (new) node — a burning hut's sound emitter, a plan's shell.
	for sid in s.unresolved_nodes:
		if s.live[sid] != null:
			continue
		var oiid := int(s.node_builtins(sid).get("iid", 0))
		if id_map.has(oiid):
			s.live[sid] = instance_from_id(int(id_map[oiid]))
	# ...and a site node is whatever _rebuild_buildings put in its plan's slot.
	var slots := _unresolved_slots(s)
	var sites: Dictionary = main.get("_site_nodes")
	for pid in sites:
		var sid2 := _slot_sid(slots, sites, pid)
		if sid2 > 0 and s.live[sid2] == null:
			s.live[sid2] = sites[pid]
	_rebuild_smokes(main, s, made)
	_rebuild_debris(main, s, made)
	_rebuild_flames(main, s, made)
	# Put every new node where the snapshot had it, and its own state in.
	_refill_nodes(s)
	_finish_unit_sprites(s)
	_finish_smokes(s)
	_finish_flames(main, s, id_map)
	_rebuild_piles(main, made)
	_rebuild_pillars(main, s, made)

	# Free every fresh node the snapshot did not take over.
	var keep := {}
	for v in s.live:
		if v is Node and is_instance_valid(v):
			keep[(v as Node).get_instance_id()] = true
	for n in made:
		keep[(n as Node).get_instance_id()] = true
	for fid in fresh_items:
		var fn = instance_from_id(int(fid))
		if fn is Node:
			fresh_nodes.append(fn)
	var freed := 0
	for n in fresh_nodes:
		if n is Node and is_instance_valid(n) and not keep.has((n as Node).get_instance_id()):
			if not _has_kept_descendant(n, keep):
				(n as Node).queue_free()
				freed += 1

	var sv = main.get("sfx_voices")
	if sv != null and sv.has_method("finish_load"):
		sv.finish_load()
	_rederive(main)
	print("SAVE_LOAD records=%d new_objects=%d unresolved_nodes=%d rebuilt=%d freed=%d buildings=%d ms=%d"
		% [s.recs.size(), s.new_objects.size(), s.unresolved_nodes.size(), made.size(),
			freed, id_map.size(), Time.get_ticks_msec() - t0])
	var left := {}
	for sid in s.unresolved_nodes:
		if s.live[sid] == null and s.parents[sid][1] != null:
			var w := String(s.where.get(sid, "?"))
			var key := w.get_slice("[", 0) + " " + String(s.recs[sid][1])
			left[key] = int(left.get(key, 0)) + 1
	for k in left:
		print("SAVE_LOAD unrebuilt %s x%d" % [k, int(left[k])])


# A save from before the Ascension mesh caches were bound (MAIN_BIND) carries them:
# use the running game's.
static func _drop_old_caches(s: SaveState) -> void:
	for i in range(2, s.recs.size()):
		if int(s.recs[i][0]) == SaveState.T_OBJ and int(s.parents[i][0]) == 1 \
				and String(s.recs[i][1]) == "res://render/AscensionModels.gd":
			s.recs[i] = [SaveState.T_BIND, "ascension_models"]


static func _has_kept_descendant(n: Node, keep: Dictionary) -> bool:
	for c in n.get_children():
		if keep.has(c.get_instance_id()) or _has_kept_descendant(c, keep):
			return true
	return false


static func _val(rec: Array, name: String, dflt):
	var names: Array = rec[3]
	var i := names.find(name)
	if i < 0:
		return dflt
	var v = rec[4][i]
	return dflt if typeof(v) == TYPE_DICTIONARY else v


# Every person and soul sprite: a new UnitSprite set up from the saved bank,
# height and tribe, then the saved animation state poured in.
static func _rebuild_unit_sprites(main: Object, s: SaveState, made: Array) -> void:
	var root: Node = main.get("units_root")
	for sid in s.unresolved_nodes:
		var rec: Array = s.recs[sid]
		if String(rec[2]) != "res://render/UnitSprite.gd" or root == null:
			continue
		var us := UnitSpriteScene.new()
		var lay = _val(rec, "layers", null)
		var li := (rec[3] as Array).find("layers")
		if li >= 0:
			lay = s._dec(rec[4][li], null)
		if lay is Dictionary:
			us.layers = (lay as Dictionary).duplicate()
		us.setup(main.get("atlas"), main.get("unit_anim"), int(_val(rec, "walk_bank", 0)),
			float(_val(rec, "height", 1.0)), int(_val(rec, "tribe", 0)))
		root.add_child(us)
		s.live[sid] = us
		made.append(us)
	# Plain effect sprites (a conversion spark, a beam spark...): the same
	# billboard every effect makes (Main._make_fx_sprite) with the saved size,
	# tint and placement. The texture comes back on the effect's next
	# per-frame apply, which every animated effect does.
	for sid in s.unresolved_nodes:
		var rec2: Array = s.recs[sid]
		if String(rec2[1]) != "Sprite3D" or String(rec2[2]) != "" or not main.has_method("_make_fx_sprite"):
			continue
		var par = s.node_parent(sid)
		if par == null or not (par is Node3D):
			par = main
		var spr: Sprite3D = main.call("_make_fx_sprite", par, 0.0)
		var bi2 := s.node_builtins(sid)
		for k in ["pixel_size", "modulate", "offset", "flip_h", "flip_v", "render_priority",
				"visible", "transform"]:
			if bi2.has(k):
				spr.set(k, bi2[k])
		s.live[sid] = spr
		made.append(spr)


# Draw each rebuilt sprite's restored frame without disturbing the restored
# state (after _refill_nodes has poured it in): _apply() writes the frame memo
# fields and the stale flag, which must read back exactly as saved for the
# next advance() to behave the same.
static func _finish_unit_sprites(s: SaveState) -> void:
	for sid in s.unresolved_nodes:
		var n = s.live[sid]
		if not (n is UnitSpriteScene):
			continue
		var u := n as UnitSpriteScene
		var bi := s.node_builtins(sid)
		if bi.has("visible"):
			u.visible = bool(bi["visible"])
		if bi.has("transform"):
			u.transform = bi["transform"]
		var keep := {}
		for k in ["_stale", "_applied", "_applied_dir", "frame_px", "frame_h", "frame_w"]:
			keep[k] = u.get(k)
		# The 3D-people renderers' "art I hid" sets are keyed by node and not
		# saved, so a sprite coming back hidden would never be handed its art
		# back. Start every rebuilt sprite with its art: whichever renderer
		# draws him hides it again on its first update, and the death look
		# re-hides the souls it owns (Main._spirit_rebuild_after_load).
		u.art_hidden = false
		var was_visible := u.visible
		u.visible = true
		u.call("_apply")
		u.visible = was_visible
		for k in keep:
			u.set(k, keep[k])


# A second fill for the node slots pass 2 left null: re-run the containers
# and objects that referenced a rebuilt node, and pour each rebuilt node's
# own saved variables in.
static func _refill_nodes(s: SaveState) -> void:
	var rebuilt := {}
	for sid in s.unresolved_nodes:
		if s.live[sid] != null:
			rebuilt[sid] = true
	if rebuilt.is_empty():
		return
	for sid in range(1, s.recs.size()):
		var r: Array = s.recs[sid]
		match int(r[0]):
			SaveState.T_DICT:
				var d: Dictionary = s.live[sid]
				var ks: Array = r[1]
				var vs: Array = r[2]
				for j in vs.size():
					var v = vs[j]
					if typeof(v) == TYPE_DICTIONARY and v.has("r") and rebuilt.has(int(v["r"])):
						d[s._dec(ks[j], null)] = s.live[int(v["r"])]
			SaveState.T_ARR:
				var a: Array = s.live[sid]
				var vs2: Array = r[1]
				for j in vs2.size():
					var v = vs2[j]
					if typeof(v) == TYPE_DICTIONARY and v.has("r") and rebuilt.has(int(v["r"])):
						a[j] = s.live[int(v["r"])]
			SaveState.T_OBJ, SaveState.T_NODE:
				var o = s.live[sid]
				if o == null:
					continue
				var nidx := 2 if int(r[0]) == SaveState.T_OBJ else 3
				var names: Array = r[nidx]
				var vals: Array = r[nidx + 1]
				var own := rebuilt.has(sid)
				for j in names.size():
					var v = vals[j]
					if typeof(v) == TYPE_DICTIONARY and v.has("r") and rebuilt.has(int(v["r"])):
						(o as Object).set(names[j], s.live[int(v["r"])])
					elif own and not s._keeps_live(v):
						(o as Object).set(names[j], s._dec(v, null))


# Buildings: a building that still stands as the fresh level built it keeps
# its node; anything else (built, upgraded or damaged in play) gets a new one.
# Returns old id -> new id for the pointer fix-up.
static func _rebuild_buildings(main: Object, fresh_items: Dictionary,
		fresh_sites: Dictionary, made: Array) -> Dictionary:
	var map := {}
	var b = main.get("buildings")
	if b == null:
		return map
	var by_born := {}
	for fid in fresh_items:
		var fb: Dictionary = fresh_items[fid]
		by_born[int(fb.get("born", -1))] = [int(fid), fb]
	var broot: Node = main.get("buildings_root")
	var cons = main.get("construction")
	# Plans first: a site node is the shell building's node once 100 wood is in.
	var sites: Dictionary = main.get("_site_nodes")
	var plan_of_building := {}
	if cons != null:
		for pid in cons.plans:
			var p: Dictionary = cons.plans[pid]
			if int(p.get("building", -1)) != -1:
				plan_of_building[int(p["building"])] = int(pid)
	for pid in sites.keys():
		var sn = sites[pid]
		if sn is Node and is_instance_valid(sn):
			continue
		var p2: Dictionary = cons.plans.get(pid, {}) if cons != null else {}
		# A plan carries its type's fixed shape; once the shell exists the site
		# draws the BUILDING's model, whose variant the create drew
		# (Main._raise_shell, level1_hut_race.md §20).
		var model := String(p2.get("model", ""))
		var bid := int(p2.get("building", -1))
		if bid != -1 and b.items.has(bid) and String(b.items[bid].get("model", "")) != "":
			model = String(b.items[bid]["model"])
		var node: Node3D = main.call("_make_site_node", model)
		main.call("_place_building_node", node, int(p2.get("gx", 0)), int(p2.get("gy", 0)),
			int(p2.get("angle", 0)))
		broot.add_child(node)
		var st := -1
		if bid != -1 and b.items.has(bid):
			st = int(b.items[bid].get("stage", 0))
		if st >= 0:
			main.call("_show_construction_stage", node, st)
		sites[pid] = node
		made.append(node)
	for old in b.items.keys():
		var bb: Dictionary = b.items[old]
		var node: Node3D = null
		if plan_of_building.has(int(old)):
			node = sites.get(plan_of_building[int(old)])
		if node == null:
			var f = by_born.get(int(bb.get("born", -1)))
			if f != null and String(f[1].get("model", "")) == String(bb.get("model", "")) \
					and int(f[1].get("gx", -1)) == int(bb.get("gx", -2)) \
					and int(f[1].get("gy", -1)) == int(bb.get("gy", -2)):
				var fn = instance_from_id(int(f[0]))
				if fn is Node3D and is_instance_valid(fn) and not fresh_sites.values().has(fn):
					node = fn
		if node == null:
			node = main.call("_make_building_mesh", String(bb.get("model", "")))
			main.call("_place_building_node", node, int(bb.get("gx", 0)), int(bb.get("gy", 0)),
				int(bb.get("angle", 0)))
			broot.add_child(node)
		made.append(node)
		map[int(old)] = node.get_instance_id()
	return map


# Chimney plumes (render/BuildingSmoke.gd), each a child of its building's
# node: the building's own plume when the building kept its node, else a new
# one set up on the rebuilt node; the saved clocks are poured in after.
static func _rebuild_smokes(main: Object, s: SaveState, made: Array) -> void:
	var b = main.get("buildings")
	for sid in s.unresolved_nodes:
		if s.live[sid] != null:
			continue
		var rec: Array = s.recs[sid]
		if String(rec[2]) != "res://render/BuildingSmoke.gd":
			continue
		var par = s.node_parent(sid)
		if not (par is Node3D):
			continue
		var found = null
		for c in (par as Node).get_children():
			if c.get_script() != null and String(c.get_script().resource_path) == String(rec[2]):
				found = c
				break
		if found == null and b != null:
			var bb = b.items.get((par as Node).get_instance_id())
			if bb is Dictionary:
				var sm = load(String(rec[2])).new()
				if sm.setup(par, String(bb.get("model", "")), int(bb.get("subtype", 0)),
						int(bb.get("angle", 0)), main.get("effect_sprites")):
					found = sm
					made.append(sm)
		if found != null:
			s.live[sid] = found


# Building debris in flight (render/BuildingDebris.gd): a flying face polygon
# is a node, and its flight is the engine's integer arithmetic drawing on
# Main._debris_rng, so a load that lost the pieces would also lose the stream's
# consumption — the next building to shatter would roll different throws, and
# every landing puff and shrapnel sound after it would differ. Each piece is
# rebuilt from its provenance (`src`: the model and burst arguments, and which
# face), added under Main and re-listed by _refill_nodes; its record, base
# rotation and turn counters come from the snapshot.
static func _rebuild_debris(main: Object, s: SaveState, made: Array) -> void:
	var models = main.get("models")
	if models == null:
		return
	var cache := {}
	for sid in s.unresolved_nodes:
		if s.live[sid] != null:
			continue
		var rec: Array = s.recs[sid]
		if String(rec[2]) != "res://render/BuildingDebris.gd":
			continue
		var vals := _node_vars(s, sid)
		var src: Array = vals.get("src", [])
		if src.size() < 7 or not models.has_model(String(src[0])):
			continue
		var key := str(src.slice(0, 6))
		if not cache.has(key):
			var pcs: Array = models.burst_pieces(String(src[0]), models.world_size(String(src[0])),
				int(src[1]), int(src[2]), int(src[3]))
			var skip := int(src[4])
			var cnt := int(src[5])
			if skip > 0 or cnt >= 0:
				pcs = pcs.slice(skip, pcs.size() if cnt < 0 else skip + cnt)
			cache[key] = pcs
		var pcs2: Array = cache[key]
		var idx := int(src[6])
		if idx < 0 or idx >= pcs2.size():
			continue
		# A Meshy building's piece also redraws its Ascension chunk (src[7..9]).
		var chunk: ArrayMesh = main.call("_debris_chunk_for", src) \
			if src.size() >= 10 and main.has_method("_debris_chunk_for") else null
		var piece = load("res://render/BuildingDebris.gd").make(pcs2[idx]["mesh"] as ArrayMesh,
			(vals.get("_base", Basis.IDENTITY) as Basis), vals.get("rec", {}), chunk)
		piece.set_meta("turns", int(s.node_meta(sid, "turns", 0)))
		piece.set_meta("born", int(s.node_meta(sid, "born", -1)))
		(main as Node).add_child(piece)
		s.live[sid] = piece
		made.append(piece)


# Flames (render/BuildingFire.gd): a burning building's, a burning tree's, a scorch's.
# Each is a node whose counter, end mark and death are sim events, and the owner of
# a dynamic light, so a load that lost them put the fire out and its light with it.
# _refill_nodes re-lists them (Main._fires, _ground_flames, the light owners).
static func _rebuild_flames(main: Object, s: SaveState, made: Array) -> void:
	for sid in s.unresolved_nodes:
		if s.live[sid] != null or String(s.recs[sid][2]) != "res://render/BuildingFire.gd":
			continue
		var par := s.node_parent(sid)
		var vals := _node_vars(s, sid)
		if par == null or not vals.has("_target"):      # a save from before flames were kept
			continue
		var scr = load("res://render/BuildingFire.gd")
		var f = scr.new()
		var at: Transform3D = s.node_builtins(sid).get("transform", Transform3D.IDENTITY)
		if not f.setup(main.get("models"), at.origin, float(vals["_target"]) * scr.SIZE_DIVISOR,
				float(vals.get("_turn_s", 1.0 / 12.0)), main.get("camera")):
			f.free()
			continue
		for m in ["burn", "burn_seat", "shade_at", "ground_moved"]:
			var mv = s.node_meta(sid, m)
			if mv != null:
				f.set_meta(m, mv)
		par.add_child(f)
		s.live[sid] = f
		made.append(f)


# Once the saved counters are in: the size they give, the shade each leaves when it
# dies, and the look of a burning building (its flames grouped as they were lit).
static func _finish_flames(main: Object, s: SaveState, id_map: Dictionary) -> void:
	var burns := {}
	for sid in s.unresolved_nodes:
		var f = s.live[sid]
		if f == null or String(s.recs[sid][2]) != "res://render/BuildingFire.gd":
			continue
		f.call("_apply_scale")
		if f.has_meta("shade_at"):
			main.call("_flame_shade_ends", f)
		if f.has_meta("burn"):
			var old := int(f.get_meta("burn"))
			if not burns.has(old):
				burns[old] = []
			burns[old].append(f)
	for old in burns:
		var id := int(id_map.get(old, old))
		for f in burns[old]:
			f.set_meta("burn", id)
		main.call("_relight_burn", instance_from_id(id) if id_map.has(old) else null, burns[old])


# A node record's saved variables, decoded by name.
static func _node_vars(s: SaveState, sid: int) -> Dictionary:
	var r: Array = s.recs[sid]
	var out := {}
	var names: Array = r[3]
	var vals: Array = r[4]
	for j in names.size():
		out[String(names[j])] = s._dec(vals[j], null)
	return out


static func _finish_smokes(s: SaveState) -> void:
	for sid in s.unresolved_nodes:
		var n = s.live[sid]
		if n == null or String(s.recs[sid][2]) != "res://render/BuildingSmoke.gd":
			continue
		var on: bool = int(n.get("_sub")) != int(n.get("SUB_NONE"))
		if on and n.get("_sprite") == null:
			var spr = n.call("_make_sprite")
			n.add_child(spr)
			n.set("_sprite", spr)
		var was: bool = n.is_processing()
		n.set_process(on)
		# A plume switched on during Main's own _process (the load hook sits at
		# its top) joins the tree's process list too late to be called THIS
		# frame, where the saving run's plume was; it would trail the
		# unsaved run by one drawn frame for ever (its frame, its turn clock,
		# its life). Take that frame's step by hand.
		if on and not was and n.is_inside_tree():
			n.call("_process", n.get_process_delta_time())
		n.call("_apply_frame")


# Wood piles on the ground (sim/WoodPiles.gd): one sprite holder per pile.
static func _rebuild_piles(main: Object, made: Array) -> void:
	var wp = main.get("wood_piles")
	var nodes: Dictionary = main.get("_pile_nodes")
	if wp == null:
		return
	for id in wp.piles:
		var n = nodes.get(int(id))
		if n is Node and is_instance_valid(n):
			continue
		main.call("_spawn_pile_node", wp.piles[id])
		var nn = nodes.get(int(id))
		if nn is Node:
			made.append(nn)


# The reincarnation site's talon stones. A stone record (Main._reinc_make_stone:
# cell, height, turn, holder, mesh) is plain data and comes back; its holder
# and mesh are nodes and do not. Every list a stone can be on is walked —
# site_pillars (owner -> {slot: stone}), a live rite's `rising`, the stones
# still rising after their rite ended (Main._reinc_orphan_rising) and the ones
# sinking (Main._pillar_sinks) — each record once (by identity: a stone is
# usually on two of them). A stone's facing is its holder's saved
# `stand_cell`; it is re-seated at the depth its turn put it, as
# Main._rise_stone_list (rising) or Main._pillar_sink_step (sinking) would.
static func _rebuild_pillars(main: Object, s: SaveState, made: Array) -> void:
	var stones: Array = []
	var sp: Dictionary = main.get("site_pillars")
	for owner in sp:
		var per: Dictionary = sp[owner]
		for slot in per:
			stones.append([per[slot], int(owner)])
	var rites: Array = []
	var r0 = main.get("_reinc")
	if r0 is Dictionary:
		rites.append(r0)
	var ai = main.get("_reinc_ai")
	if ai is Array:
		rites.append_array(ai)
	for r in rites:
		var own := int(main.call("_reinc_owner", r)) if main.has_method("_reinc_owner") else 0
		for st in (r as Dictionary).get("rising", []):
			stones.append([st, own])
	for lname in ["_reinc_orphan_rising", "_pillar_sinks"]:
		var lst = main.get(lname)
		if lst is Array:
			for st in lst:
				stones.append([st, -1])
	var slots := _unresolved_slots(s)
	var seen: Array = []
	for pair in stones:
		var st = pair[0]
		if not (st is Dictionary):
			continue
		var dup := false
		for o in seen:
			if is_same(o, st):
				dup = true
				break
		if dup:
			continue
		seen.append(st)
		var hd = st.get("holder")
		if hd is Node and is_instance_valid(hd):
			continue
		var cell: Vector2i = st.get("cell", Vector2i.ZERO)
		var angle := 0
		var hsid := _slot_sid(slots, st, "holder")
		if hsid > 0:
			var sc = s.node_meta(hsid, "stand_cell")
			if sc is Vector3i:
				angle = (sc as Vector3i).z
		var owner := int(st.get("owner", pair[1]))
		if owner < 0:
			owner = _stone_owner(sp, st)
		var fresh_st = main.call("_reinc_make_stone", cell, angle, owner)
		if not (fresh_st is Dictionary):
			continue
		st["holder"] = fresh_st["holder"]
		st["mesh"] = fresh_st["mesh"]
		(st["mesh"] as Node3D).position = Vector3(0.0, float(main.call("_stone_depth", st)), 0.0)
		# The records' node slots now hold live nodes: say so, or the load's
		# "unrebuilt" report would list them.
		if hsid > 0:
			s.live[hsid] = st["holder"]
		var msid := _slot_sid(slots, st, "mesh")
		if msid > 0:
			s.live[msid] = st["mesh"]
		made.append(st["holder"])
		made.append(st["mesh"])


# The tribe whose talon a stone is (its texture), for a record made before
# stones carried their `owner`: site_pillars names it, else 0.
static func _stone_owner(sp: Dictionary, st) -> int:
	for owner in sp:
		var per: Dictionary = sp[owner]
		for slot in per:
			if is_same(per[slot], st):
				return int(owner)
	return 0


# [live container, key, sid] for every node record that came back null.
# Matched by IDENTITY (_slot_sid), never used as Dictionary keys: a key holding
# a container is hashed by content, and game state that refers back to itself
# (a preacher and his listeners) recursed without end on load.
static func _unresolved_slots(s: SaveState) -> Array:
	var out := []
	for sid in s.unresolved_nodes:
		var par: Array = s.parents[sid]
		var c = s.live[int(par[0])]
		if c != null:
			out.append([c, par[1], sid])
	return out


static func _slot_sid(slots: Array, c, key) -> int:
	for e in slots:
		if is_same(e[0], c) and typeof(e[1]) == typeof(key) and e[1] == key:
			return int(e[2])
	return 0


# What the original re-derives after the fread (FUN_00427730 step 7 and
# FUN_00426e60's tail), in our terms: the terrain mesh from the loaded
# altitudes, the ground markers, the camera from the loaded focus.
static func _rederive(main: Object) -> void:
	# An Angel of Death in flight (a statue's or a cast one): its body is a
	# node made mid-game, rebuilt FIRST — the mesh rebuild below re-seats
	# everything standing on the world, the angel included.
	if main.has_method("_angel_rebuild_fx"):
		main.call("_angel_rebuild_fx")
	# The terrain mesh, the relief field, the dynamic-light field and the
	# minimap (Main._rebuild_mesh does all four from the loaded altitudes).
	if main.has_method("_rebuild_mesh"):
		main.call("_rebuild_mesh")
	# Trees that regrew after the level started: no fresh node to rebind.
	if main.has_method("_replant_lost_trees"):
		main.call("_replant_lost_trees")
	# A spell shot in flight: its sprites (the flight itself is state).
	if main.has_method("_rebuild_spell_shot_nodes"):
		main.call("_rebuild_spell_shot_nodes")
	# A Blizzard in progress (OURS, Ascension): the storm, the chill and the
	# frost are state and came back with the snapshot; its look is rebuilt.
	if main.has_method("_blizzard_rebuild_fx"):
		main.call("_blizzard_rebuild_fx")
	# The Ascension death look of souls already falling or rising, and the
	# effect roots of a rite or flatten in progress (nodes; their records are
	# state and came back).
	if main.has_method("_spirit_rebuild_after_load"):
		main.call("_spirit_rebuild_after_load")
	if main.has_method("_rite_rebuild_after_load"):
		main.call("_rite_rebuild_after_load")
	# Effect runs in progress (a landing or trail puff in the air, a burst):
	# their records came back, their billboards are redrawn at the saved frame.
	if main.has_method("_fx_runs_rebuild_after_load"):
		main.call("_fx_runs_rebuild_after_load")
	# The fog texture from the loaded explored map.
	var w = main.get("world")
	var mat = main.get("terrain_mat")
	if w != null and main.get("fog_img") != null and mat is ShaderMaterial:
		var img: Image = GlobeMesh.fog_image(w)
		main.set("fog_img", img)
		main.set("fog_tex", TerrainMaterial.set_fog(mat as ShaderMaterial, img))
	# The side panel's spell and building tiles and the HUD, from the loaded
	# masks and charges (the panel is a node: it kept the fresh level's).
	if main.has_method("_push_availability"):
		main.call("_push_availability")
	if main.has_method("_update_hud"):
		main.call("_update_hud")
	if main.has_method("_sync_ground_markers"):
		main.call("_sync_ground_markers")
	if main.has_method("_update_camera"):
		main.call("_update_camera")
	# A save made from the pause menu holds the PAUSE; the original's load
	# returns to the game (0x4c42a4: game state 2), so the pause goes.
	if bool(main.get("_paused")) and main.has_method("_set_paused"):
		main.call("_set_paused", false)
	# The overview (the opening planet view) is made on first use; a save made
	# while it showed comes back with the flag and no node.
	if bool(main.get("overview_on")) and main.get("overview") == null:
		main.set("overview_on", false)
		if main.has_method("_enter_overview"):
			main.call("_enter_overview")
	# FUN_00427730 step 2: the loaded slot becomes the working copy
	# (SAVGAM00.HDR); ours is the campaign file.
	var c = main.get("campaign")
	var CampaignScr = load("res://sim/Campaign.gd")
	if c != null and c.has_method("save") and String(c.get("save_path")) in \
			[CampaignScr.default_path(false), CampaignScr.default_path(true)]:
		c.save()
