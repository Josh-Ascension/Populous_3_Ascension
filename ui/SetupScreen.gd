extends Control
# OURS: the first-run Setup screen (docs/release/README.md 3.2). Plain and
# clean on purpose: it is shown ONCE, before the front end, so the faithful
# menus stay untouched. It finds the player's own GOG copy of the game, checks
# it is the 1.02 build the decoders read, runs the converter with a progress
# bar, and hands back to DataMount to mount the result.
#
# States: FIND (nothing chosen, or the choice was refused) -> READY (a verified
# folder) -> CONVERTING -> DONE (Continue) / FAILED (Back). The rules (hashes,
# manifest, progress lines, converter command) are in ui/SetupModel.gd.
#
# Harness flags (ignored in a tester build): --setup-select <dir> picks a folder
# as if Browse had returned it, --setup-auto-convert starts converting at once,
# --converter <path> swaps the converter (a .py runs under python3),
# --setup-auto-continue presses Continue when the conversion is done.

const Model = preload("res://ui/SetupModel.gd")
const LaunchArgs = preload("res://LaunchArgs.gd")

signal finished

enum State { FIND, READY, CONVERTING, DONE, FAILED }

const PANEL_W := 640.0
const BG := Color(0.055, 0.045, 0.035)
const PANEL := Color(0.12, 0.095, 0.06)
const GOLD := Color(0.72, 0.52, 0.10)
const TEXT := Color(0.93, 0.88, 0.75)
const MUTED := Color(0.68, 0.62, 0.50)
const GOOD := Color(0.55, 0.88, 0.42)
# The fan-project disclaimer, word for word as in the public README and the
# site footer (docs/release/README.md section 5 item 1).
const DISCLAIMER := ("Populous: Ascension is an unofficial fan project and is not affiliated "
	+ "with, endorsed by or sponsored by Electronic Arts or Bullfrog Productions. Populous is a "
	+ "trademark of Electronic Arts Inc. You need your own copy of Populous: The Beginning to play.")
const BAD := Color(1.0, 0.50, 0.38)

var data_dir := "user://"
var state := State.FIND
var game_dir := ""
var game_uw := false
var message := ""             # the status line under step 1
var message_bad := false
var fail_text := ""

var _panel: PanelContainer
var _status: Label
var _found_row: HBoxContainer
var _browse: Button
var _installer: Button
var _installer_note: Label
var _installer_ok := false
var _step2: VBoxContainer
var _bar: ProgressBar
var _step_label: Label
var _convert: Button
var _cancel: Button
var _continue: Button
var _back: Button
var _quit: Button
var _heading2: Label
var _sep2: HSeparator
var _dialog: FileDialog = null

# the converter process
var _pid := -1
var _child_pid := -1          # innoextract, while the converter unpacks an installer
var _threads: Array = []
var _mutex := Mutex.new()
var _lines: Array = []
var _err_lines: Array = []
var _readers_alive := 0
var _saw_done := false
var _saw_error := ""
var _left_out := ""            # Model.left_out_note of the finished conversion
var _file_count := 0
var _auto_convert := false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()
	get_viewport().size_changed.connect(_fit)
	_fit()
	var a := LaunchArgs.user_args()
	_auto_convert = "--setup-auto-convert" in a
	var pick := ""
	for i in range(a.size() - 1):
		if a[i] == "--setup-select":
			pick = a[i + 1]
	if pick != "" and FileAccess.file_exists(pick):
		_choose_installer(pick)
	elif pick != "":
		_choose_dir(pick)
	else:
		_auto_detect()
	if _auto_convert and state == State.READY:
		_start_convert()


func _exit_tree() -> void:
	_kill_converter()
	for t in _threads:
		(t as Thread).wait_to_finish()
	_threads.clear()


# ---- layout -------------------------------------------------------------------

func _label(text: String, size: int, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = PANEL_W - 56
	return l


func _button(text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_ALL
	b.add_theme_font_size_override("font_size", 16)
	b.custom_minimum_size = Vector2(0, 34)
	return b


func _box(fill: Color, border: Color, bw := 1) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	sb.set_border_width_all(bw)
	sb.set_corner_radius_all(3)
	sb.content_margin_left = 14
	sb.content_margin_right = 14
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	return sb


func _build() -> void:
	var bg := ColorRect.new()
	bg.color = BG
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	var th := Theme.new()
	th.set_stylebox("normal", "Button", _box(Color(0.20, 0.15, 0.08), GOLD.darkened(0.35)))
	th.set_stylebox("hover", "Button", _box(Color(0.28, 0.20, 0.09), GOLD))
	th.set_stylebox("pressed", "Button", _box(Color(0.15, 0.11, 0.06), GOLD))
	th.set_stylebox("focus", "Button", _box(Color(0, 0, 0, 0), GOLD.lightened(0.2), 2))
	th.set_stylebox("disabled", "Button", _box(Color(0.13, 0.11, 0.08), Color(0.28, 0.24, 0.16)))
	th.set_color("font_color", "Button", TEXT)
	th.set_color("font_hover_color", "Button", Color.WHITE)
	th.set_color("font_disabled_color", "Button", Color(0.45, 0.41, 0.33))
	th.set_stylebox("background", "ProgressBar", _box(Color(0.04, 0.03, 0.02), GOLD.darkened(0.45)))
	th.set_stylebox("fill", "ProgressBar", _box(GOLD, GOLD))
	th.set_color("font_color", "ProgressBar", TEXT)
	th.set_color("font_outline_color", "ProgressBar", Color(0, 0, 0, 0.8))
	th.set_constant("outline_size", "ProgressBar", 3)
	_panel = PanelContainer.new()
	_panel.theme = th
	_panel.add_theme_stylebox_override("panel", _box(PANEL, GOLD, 2))
	_panel.custom_minimum_size.x = PANEL_W
	add_child(_panel)
	# Re-centre whenever the content changes height (rows shown/hidden per state);
	# deferred so the container has finished its own layout first.
	_panel.minimum_size_changed.connect(func(): _fit.call_deferred())
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	_panel.add_child(v)

	v.add_child(_label("Set up Populous: The Beginning", 26, Color(0.96, 0.82, 0.38)))
	v.add_child(_label("This game does not contain the original game's files. It builds its "
		+ "data from your own copy (the GOG or Steam release, version 1.02), once, on this computer. "
		+ "Nothing is uploaded.", 15, MUTED))
	v.add_child(HSeparator.new())
	v.add_child(_label("1.  Find your copy of the game", 18, TEXT))
	_status = _label("", 15, TEXT)
	v.add_child(_status)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	v.add_child(row)
	_browse = _button("Browse for the game folder...")
	_browse.pressed.connect(_on_browse)
	row.add_child(_browse)
	_installer = _button("Browse for the GOG installer...")
	_installer.pressed.connect(_on_browse_installer)
	row.add_child(_installer)
	_installer_ok = Model.installer_supported(
		Model.converter_command("", "", _converter_override()))
	var installer_ok := _installer_ok
	_installer.disabled = not installer_ok
	_installer_note = _label(("No Windows PC? Choose the GOG offline installer "
		+ "(its name starts with setup_populous_the_beginning) instead; it is unpacked during conversion.")
		if installer_ok else ("The installer route needs innoextract, which this build does "
		+ "not include. Install the game with GOG first, then choose its folder."), 13, MUTED)
	v.add_child(_installer_note)
	_sep2 = HSeparator.new()
	v.add_child(_sep2)
	_heading2 = _label("2.  Convert", 18, TEXT)
	v.add_child(_heading2)
	_step2 = VBoxContainer.new()
	_step2.add_theme_constant_override("separation", 8)
	v.add_child(_step2)
	_step_label = _label("", 15, TEXT)
	_step2.add_child(_step_label)
	_bar = ProgressBar.new()
	_bar.custom_minimum_size = Vector2(0, 24)
	_bar.min_value = 0
	_bar.max_value = 1
	_step2.add_child(_bar)
	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 10)
	_step2.add_child(row2)
	_convert = _button("Convert")
	_convert.pressed.connect(_start_convert)
	row2.add_child(_convert)
	_cancel = _button("Cancel")
	_cancel.pressed.connect(_on_cancel)
	row2.add_child(_cancel)
	_continue = _button("Continue")
	_continue.pressed.connect(_on_continue)
	row2.add_child(_continue)
	_back = _button("Back")
	_back.pressed.connect(_on_back)
	row2.add_child(_back)
	v.add_child(HSeparator.new())
	var row3 := HBoxContainer.new()
	v.add_child(row3)
	_quit = _button("Quit")
	_quit.pressed.connect(func(): get_tree().quit())
	row3.add_child(_quit)
	var note := _label(DISCLAIMER, 12, MUTED)
	note.name = "Disclaimer"
	v.add_child(note)
	_refresh()
	_fit.call_deferred()


func _fit() -> void:
	if _panel == null:
		return
	var vp := get_viewport_rect().size
	var s := minf(vp.y / 720.0, vp.x / (PANEL_W + 40.0))
	s = clampf(s, 0.4, 3.0)
	_panel.reset_size()
	_panel.scale = Vector2(s, s)
	var sz := _panel.size * s
	_panel.position = ((vp - sz) * 0.5).floor()


# ---- state --------------------------------------------------------------------

func _set_state(s: State) -> void:
	state = s
	_refresh()


func _refresh() -> void:
	_status.text = message
	_status.add_theme_color_override("font_color", BAD if message_bad else \
		(GOOD if state == State.READY or state == State.DONE else TEXT))
	var converting := state == State.CONVERTING
	_browse.disabled = converting or state == State.DONE
	_installer.disabled = not _installer_ok or converting or state == State.DONE
	_heading2.visible = state != State.FIND
	_step2.visible = _heading2.visible
	_convert.visible = state == State.READY
	_cancel.visible = converting
	_continue.visible = state == State.DONE
	_back.visible = state == State.FAILED
	_bar.visible = state == State.CONVERTING or state == State.DONE
	match state:
		State.FIND:
			_heading2.visible = false
			_step2.visible = false
			_step_label.text = ""
		State.READY:
			_step_label.text = "Ready. Converting takes a few minutes and about 400 MB of disk space." \
				+ (" Unpacking the installer needs about 700 MB more while it runs."
				if game_dir.get_extension().to_lower() == "exe" else "")
		State.DONE:
			_step_label.text = "Finished: %d files converted. Press Continue to start the game." % _file_count \
				+ ("\n" + _left_out if _left_out != "" else "")
		State.FAILED:
			_step_label.text = fail_text
			_step_label.add_theme_color_override("font_color", BAD)
	if state != State.FAILED:
		_step_label.add_theme_color_override("font_color", TEXT)
	if state == State.FIND and not message_bad:
		_heading2.visible = false
		_step2.visible = false
	_sep2.visible = _heading2.visible
	_fit.call_deferred()


func _auto_detect() -> void:
	var f := Model.find_game()
	if f.is_empty():
		message = "The game was not found automatically. Choose the folder it is installed in "
		message += "(the one that contains data, levels and objects)."
		message_bad = false
		_set_state(State.FIND)
		return
	_choose_dir(String(f["dir"]), true)


# A folder chosen or detected: verify it, and move to READY or say why not.
func _choose_dir(dir: String, auto := false) -> void:
	dir = dir.replace("\\", "/").trim_suffix("/")
	var r := Model.check_game_dir(dir)
	if r["ok"]:
		game_dir = dir
		game_uw = r["uw"]
		message = "%s %s\nVerified: version 1.02%s." % [
			"Found it automatically:" if auto else "Using:", dir,
			" (Undiscovered Worlds present)" if game_uw else ""]
		message_bad = false
		_set_state(State.READY)
	else:
		game_dir = ""
		message = String(r["error"]) + "\n" + dir
		message_bad = true
		_set_state(State.FIND)


# The GOG offline installer chosen: the converter unpacks and verifies it.
func _choose_installer(path: String) -> void:
	path = path.replace("\\", "/")
	var r := Model.check_installer(path)
	if r["ok"]:
		game_dir = path
		game_uw = false
		message = ("Using the installer: %s\nIt is unpacked and checked when you press Convert.") % path
		message_bad = false
		_set_state(State.READY)
	else:
		game_dir = ""
		message = String(r["error"]) + "\n" + path
		message_bad = true
		_set_state(State.FIND)


# ---- browsing -----------------------------------------------------------------

func _on_browse_installer() -> void:
	var start := OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
	if Model.use_native_dialog(OS.get_name(),
			DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE)):
		DisplayServer.file_dialog_show("Choose the GOG installer", start, "", false,
			DisplayServer.FILE_DIALOG_MODE_OPEN_FILE, PackedStringArray(["*.exe ; GOG installer"]),
			func(ok: bool, paths: PackedStringArray, _f: int):
				if ok and not paths.is_empty():
					_choose_installer.call_deferred(paths[0]))
		return
	var d := FileDialog.new()
	d.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	d.access = FileDialog.ACCESS_FILESYSTEM
	d.filters = PackedStringArray(["*.exe ; GOG installer"])
	d.title = "Choose the GOG installer"
	d.size = Vector2i(720, 460)
	d.file_selected.connect(func(p: String): _choose_installer(p))
	d.close_requested.connect(d.queue_free)
	add_child(d)
	d.current_dir = start
	d.popup_centered()


func _on_browse() -> void:
	var start := game_dir if game_dir != "" else (OS.get_environment("USERPROFILE") \
		if OS.get_name() == "Windows" else OS.get_environment("HOME"))
	if Model.use_native_dialog(OS.get_name(),
			DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE)):
		DisplayServer.file_dialog_show("Choose the Populous: The Beginning folder", start, "",
			false, DisplayServer.FILE_DIALOG_MODE_OPEN_DIR, PackedStringArray(),
			func(ok: bool, paths: PackedStringArray, _f: int):
				if ok and not paths.is_empty():
					_choose_dir.call_deferred(paths[0]))
		return
	if _dialog == null:
		_dialog = FileDialog.new()
		_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_dialog.show_hidden_files = OS.get_name() == "Linux"       # ~/.wine
		_dialog.title = "Choose the Populous: The Beginning folder"
		_dialog.size = Vector2i(720, 460)
		_dialog.dir_selected.connect(func(d: String): _choose_dir(d))
		add_child(_dialog)
	_dialog.current_dir = start
	_dialog.popup_centered()


# ---- converting ---------------------------------------------------------------

func _converter_override() -> String:
	var a := LaunchArgs.user_args()
	for i in range(a.size() - 1):
		if a[i] == "--converter":
			return String(a[i + 1])
	return ""


func _start_convert() -> void:
	if game_dir == "" or state == State.CONVERTING:
		return
	var out_dir := ProjectSettings.globalize_path(data_dir)
	DirAccess.make_dir_recursive_absolute(data_dir)
	get_node("/root/DataMount").remove_data_files(data_dir)
	var cmd := Model.converter_command(game_dir, out_dir, _converter_override())
	if cmd.is_empty():
		_fail("The converter was not found. It should be in a \"converter\" folder next to the "
			+ "game. Re-download the game, or ask the person who sent it to you.")
		return
	var r := OS.execute_with_pipe(String(cmd["exe"]), cmd["args"] as PackedStringArray)
	if r.is_empty():
		_fail("The converter could not be started (%s)." % cmd["exe"])
		return
	print("SETUP converter: %s %s" % [cmd["exe"], " ".join(cmd["args"])])
	_pid = int(r["pid"])
	_saw_done = false
	_saw_error = ""
	_file_count = 0
	_lines.clear()
	_err_lines.clear()
	_readers_alive = 2
	_threads.append(_reader(r["stdio"], _lines))
	_threads.append(_reader(r["stderr"], _err_lines))
	_bar.value = 0
	_step_label.text = "Starting the converter..."
	_set_state(State.CONVERTING)
	_step_label.text = "Starting the converter..."


# One thread per pipe: FileAccess.get_line() blocks, so it must not run on the
# main thread. Own Threads, never the WorkerThreadPool (CLAUDE.md).
func _reader(pipe: FileAccess, sink: Array) -> Thread:
	var t := Thread.new()
	t.start(func():
		while pipe != null and pipe.is_open():
			var line := pipe.get_line()
			if line == "" and pipe.get_error() != OK:
				break
			_mutex.lock()
			sink.append(line)
			_mutex.unlock()
		_mutex.lock()
		_readers_alive -= 1
		_mutex.unlock())
	return t


func _process(_dt: float) -> void:
	if state != State.CONVERTING:
		return
	_mutex.lock()
	var got := _lines.duplicate()
	_lines.clear()
	var alive := _readers_alive
	_mutex.unlock()
	for line in got:
		var p := Model.parse_line(String(line))
		match p["kind"]:
			"progress":
				_bar.max_value = float(p["n"])
				_bar.value = float(p["i"])
				if int(p["i"]) >= 1:
					_child_pid = -1     # unpacking is over; never kill a reused pid
				_step_label.text = ("Unpacking the installer (a minute or two)..." if int(p["i"]) == 0
					else "Step %d of %d: %s" % [p["i"], p["n"], p["name"]])
			"done":
				_saw_done = true
			"error":
				_saw_error = String(p["message"])
			"log":
				var text := String(p["text"])
				if text.begins_with("CHILD ") and text.substr(6).is_valid_int():
					_child_pid = text.substr(6).to_int()   # innoextract, unpacking
				print("SETUP | ", text)
	if alive <= 0 and _pid >= 0 and not OS.is_process_running(_pid):
		_converter_finished()


func _converter_finished() -> void:
	var code := OS.get_process_exit_code(_pid)
	_pid = -1
	_child_pid = -1
	for t in _threads:
		(t as Thread).wait_to_finish()
	_threads.clear()
	_mutex.lock()
	var errs := _err_lines.duplicate()
	_mutex.unlock()
	var dm := get_node("/root/DataMount")
	if _saw_error != "":
		_fail("The converter stopped: " + _saw_error)
	elif code != 0 or not _saw_done:
		var tail := "\n".join(errs.slice(maxi(0, errs.size() - 4)))
		_fail("The converter failed (exit code %d)%s" % [code, ("\n" + tail) if tail != "" else ""])
	elif not Model.have_valid_data(data_dir):
		_fail("The converter finished, but its output is missing or was not made for this "
			+ "version of the game. Please report this.")
	else:
		var made := Model.read_manifest(data_dir.path_join(Model.MANIFEST_NAME))
		_file_count = int(made.get("file_count", 0))
		_left_out = Model.left_out_note(made)
		_bar.value = _bar.max_value
		message = "Verified: version 1.02, converted."
		message_bad = false
		_set_state(State.DONE)
		if "--setup-auto-continue" in LaunchArgs.user_args():
			_on_continue.call_deferred()   # harness: carry on to the front end
		return
	dm.remove_data_files(data_dir)


func _fail(text: String) -> void:
	fail_text = text
	message_bad = true
	message = "Conversion did not complete."
	print("SETUP failed: ", text)
	_set_state(State.FAILED)


func _kill_converter() -> void:
	if _pid >= 0 and OS.is_process_running(_pid):
		OS.kill(_pid)
		if _child_pid > 0:
			OS.kill(_child_pid)     # not ours to reap: no is_process_running on it
		# A killed converter cannot delete its work folders; let the processes
		# let go of them (Windows refuses to delete open files), then sweep.
		OS.delay_msec(300)
		get_node("/root/DataMount").remove_temp_dirs(data_dir)
	_child_pid = -1


func _on_cancel() -> void:
	_kill_converter()
	_pid = -1
	for t in _threads:
		(t as Thread).wait_to_finish()
	_threads.clear()
	get_node("/root/DataMount").remove_data_files(data_dir)
	message_bad = false
	_set_state(State.READY)


func _on_back() -> void:
	message = "Using: " + game_dir
	message_bad = false
	_set_state(State.READY if game_dir != "" else State.FIND)


func _on_continue() -> void:
	finished.emit()
