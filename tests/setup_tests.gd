extends RefCounted
#
# The tester build's game side (docs/release/README.md 3.1, 3.2): the first-run
# setup rules (ui/SetupModel.gd), DataMount's mount, the tester launch-argument
# filter, the build id, and the guards that keep a build free of paths a mounted
# pack cannot serve.

const Model = preload("res://ui/SetupModel.gd")
const LaunchArgs = preload("res://LaunchArgs.gd")
const BuildInfo = preload("res://BuildInfo.gd")

const ROOT := "user://setup_test"


func run(t) -> void:
	_constants(t)
	_manifest(t)
	_game_dir(t)
	_folder_dialog(t)
	_lines_and_commands(t)
	_mount(t)
	_launch_args(t)
	_build_info(t)
	_autoload_order(t)
	_no_unpackable_paths(t)
	_cleanup()


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _cleanup() -> void:
	var stack := [ROOT]
	var dirs := []
	while not stack.is_empty():
		var d: String = stack.pop_back()
		dirs.append(d)
		for sd in DirAccess.get_directories_at(d):
			stack.append(d.path_join(sd))
		for f in DirAccess.get_files_at(d):
			DirAccess.remove_absolute(d.path_join(f))
	dirs.reverse()
	for d in dirs:
		DirAccess.remove_absolute(d)


func _constants(t) -> void:
	t.eq(Model.EXE_SHA256, "815ba8a550f571c38b602cf3386f65aab942667a4a2d9c7096b3660deac2eacd",
		"setup: the GOG 1.02 D3DPopTB.exe hash is the one the plan names")
	t.eq(Model.CONSTANT_SHA256, "e905e513c798171d5540082565b8addc9f54e5851006b56e8d1976687ba42f24",
		"setup: the GOG 1.02 constant.dat hash is the one the plan names")
	t.eq(Model.CONVERTER_VERSION, 1, "setup: the converter contract's version is 1")


# A patched program is judged by the tables the converter reads, not as a whole.
# Offsets: 1.02's .text and .data load at 0x401000 / 0x598000.
func _exe_tables(t, exe: PackedByteArray) -> void:
	var want: String = Model.EXE_TABLES_SHA256
	t.eq(Model.exe_tables_sha256(exe), want, "exe tables: retail 1.02 has the expected hash")
	var text := _file_offset(exe, 0x4b13c3)
	var flag := _file_offset(exe, 0x5d54d8)
	var p := exe.duplicate()
	p[text] = 0x60                       # the D3D fix's first byte
	p[_file_offset(exe, 0x4a59e0)] = 0x64    # the 1.01 program's CD check
	p[flag] = 0
	t.eq(Model.exe_tables_sha256(p), want, "exe tables: a patch to code the converter never reads is fine")
	for va in [0x5a7228, 0x5aa5f0, 0x40b1de]:   # buildings, constant bindings, a hut's model id
		p = exe.duplicate()
		p[_file_offset(exe, va)] ^= 1
		t.check(Model.exe_tables_sha256(p) != want, "exe tables: one changed byte at 0x%x is refused" % va)
	t.eq(Model.exe_tables_sha256(exe.slice(0, 5000)).length() == 64 \
		and Model.exe_tables_sha256(exe.slice(0, 5000)) == want, false, "exe tables: a cut-off file is refused")
	t.eq(Model.exe_tables_sha256("not a program".to_utf8_buffer()), "", "exe tables: not a program at all")


func _file_offset(exe: PackedByteArray, va: int) -> int:
	var pe := int(exe.decode_u32(0x3c))
	var first := pe + 24 + int(exe.decode_u16(pe + 20))
	for i in range(int(exe.decode_u16(pe + 6))):
		var at: int = va - 0x400000 - int(exe.decode_u32(first + 40 * i + 12))
		if at >= 0 and at < int(exe.decode_u32(first + 40 * i + 16)):
			return int(exe.decode_u32(first + 40 * i + 20)) + at
	return -1


func _manifest(t) -> void:
	var good := {"converter_version": 1, "exe_sha256": Model.EXE_SHA256,
		"constant_sha256": Model.CONSTANT_SHA256, "file_count": 6813}
	t.eq(Model.manifest_problem(good), "", "manifest: the contract's own manifest is accepted")
	# JSON hands integers back as floats.
	var f := good.duplicate()
	f["converter_version"] = 1.0
	t.eq(Model.manifest_problem(f), "", "manifest: a JSON float version 1.0 is version 1")
	var up := good.duplicate()
	up["converter_version"] = 2
	t.check(Model.manifest_problem(up) != "", "manifest: another converter version is stale")
	t.eq(Model.manifest_problem(up, 2), "", "manifest: ...and fine when the build expects it")
	var ex := good.duplicate()
	ex["exe_sha256"] = "00".repeat(32)
	t.check(Model.manifest_problem(ex) != "", "manifest: data from another exe is refused")
	var patched := good.duplicate()
	patched["exe_sha256"] = "00".repeat(32)
	patched["exe_tables_sha256"] = Model.EXE_TABLES_SHA256
	t.eq(Model.manifest_problem(patched), "", "manifest: data from a patched copy with 1.02's tables is accepted")
	patched["exe_tables_sha256"] = "00".repeat(32)
	t.check(Model.manifest_problem(patched) != "", "manifest: ...and refused with other tables")
	var up_case := good.duplicate()
	up_case["exe_sha256"] = String(Model.EXE_SHA256).to_upper()
	t.eq(Model.manifest_problem(up_case), "", "manifest: hash case does not matter")
	var cn := good.duplicate()
	cn["constant_sha256"] = ""
	t.check(Model.manifest_problem(cn) != "", "manifest: a missing constant hash is refused")
	var zero := good.duplicate()
	zero["file_count"] = 0
	t.check(Model.manifest_problem(zero) != "", "manifest: zero files is refused")
	var nov := good.duplicate()
	nov.erase("converter_version")
	t.check(Model.manifest_problem(nov) != "", "manifest: no version is refused")
	t.check(Model.manifest_problem({}) != "", "manifest: an empty manifest is refused")
	# A copy whose expansion could not be converted: usable, and Setup says so.
	var part := good.duplicate()
	part["uw_left_out"] = "Undiscovered Worlds front end: x"
	t.eq(Model.manifest_problem(part), "", "manifest: data without the expansion is usable")
	t.check(Model.left_out_note(part).begins_with("Undiscovered Worlds was left out"), "manifest: ...and Setup says it was left out")
	t.eq(Model.left_out_note(good), "", "manifest: a whole conversion adds no note")
	# On disk: both files, both valid.
	var d := ROOT + "/data1"
	_write(d + "/" + Model.MANIFEST_NAME, JSON.stringify(good))
	t.check(not Model.have_valid_data(d), "data: a manifest without its zip is not data")
	_write(d + "/" + Model.ZIP_NAME, "PK")
	t.check(Model.have_valid_data(d), "data: zip + matching manifest is data")
	t.check(not Model.have_valid_data(d, 9), "data: ...unless the build's version moved")
	_write(d + "/" + Model.MANIFEST_NAME, "{not json")
	t.check(not Model.have_valid_data(d), "data: an unreadable manifest is not data")


func _game_dir(t) -> void:
	var base := ProjectSettings.globalize_path(ROOT + "/game")
	t.check(not Model.check_game_dir(base + "/nope")["ok"], "game: a missing folder is refused")
	t.check(String(Model.check_game_dir(base + "/nope")["error"]).contains("does not exist"),
		"game: ...and says so")
	DirAccess.make_dir_recursive_absolute(base + "/data")
	var r := Model.check_game_dir(base)
	t.check(not r["ok"] and String(r["error"]).contains("levels/") and String(r["error"]).contains("objects/"),
		"game: a folder without levels/ and objects/ names what is missing")
	DirAccess.make_dir_recursive_absolute(base + "/levels")
	DirAccess.make_dir_recursive_absolute(base + "/objects")
	r = Model.check_game_dir(base)
	t.check(not r["ok"] and String(r["error"]).contains("D3DPopTB.exe"), "game: no exe is refused")
	_write(base + "/D3DPopTB.exe", "not the real exe")
	_write(base + "/levels/constant.dat", "constants")
	r = Model.check_game_dir(base)
	t.check(not r["ok"] and String(r["error"]).contains("1.02"), "game: a different exe is refused, naming 1.02")
	t.check(String(r["error"]).contains("Browse for the GOG installer")
		and String(r["error"]).contains("don't need to reinstall"),
		"game: ...and offers the installer route instead of a reinstall")
	# The packed European 1.01 program: named, not called an unknown patch.
	var pk := PackedByteArray()
	pk.resize(0x200)
	pk.encode_u16(0, 0x5a4d)
	pk.encode_u32(0x3c, 0x80)
	pk.encode_u32(0x80, 0x4550)
	pk.encode_u16(0x86, 2)
	pk.encode_u16(0x94, 0xe0)
	t.check(not Model.exe_is_packed(pk), "game: an ordinary program is not packed")
	var nm := ".petite".to_ascii_buffer()
	for i in range(nm.size()):
		pk[0x80 + 24 + 0xe0 + 40 + i] = nm[i]
	t.check(Model.exe_is_packed(pk), "game: a .petite section means packed")
	t.check(not Model.exe_is_packed(pk.slice(0, 0x1a0)), "game: ...and a cut-off file is not misread")
	var ef := FileAccess.open(base + "/D3DPopTB.exe", FileAccess.WRITE)
	ef.store_buffer(pk)
	ef.close()
	var rp := Model.check_game_dir(base)
	t.check(not rp["ok"] and String(rp["error"]).contains("European 1.01")
		and String(rp["error"]).contains("Browse for the GOG installer"),
		"game: the packed European 1.01 copy is explained")
	_write(base + "/D3DPopTB.exe", "not the real exe")
	# The GOG installer route: a cheap check here, the converter does the rest.
	t.check(not Model.check_installer(base + "/nope.exe")["ok"], "installer: a missing file is refused")
	t.check(String(Model.check_installer(base + "/levels/constant.dat")["error"]).contains("setup_populous"),
		"installer: a non-.exe is refused, naming the installer's file name")
	var ri := Model.check_installer(base + "/D3DPopTB.exe")
	t.check(not ri["ok"] and String(ri["error"]).contains("too small"), "installer: a small .exe is refused as not the installer")
	t.check(Model.INSTALLER_MIN_BYTES < 394 * 1024 * 1024, "installer: the size floor is below the real 1.02 installer")
	t.check(not Model.installer_supported({}), "installer: no converter, no installer route")
	t.check(Model.installer_supported({"exe": "python3", "args": []}), "installer: a dev run's script converter offers it")
	t.check(not Model.installer_supported({"exe": base + "/convert_all", "args": []}),
		"installer: a frozen converter without converter/innoextract/ does not")
	var tool := "innoextract.exe" if OS.has_feature("windows") else "innoextract"
	DirAccess.make_dir_recursive_absolute(base + "/innoextract")
	_write(base + "/innoextract/" + tool, "x")
	t.check(Model.installer_supported({"exe": base + "/convert_all", "args": []}),
		"installer: ...and with it, does")
	var real_inst := ProjectSettings.globalize_path("res://oldgamefiles/setup_populous_the_beginning_1.02_d3dfix_(76526).exe")
	if FileAccess.file_exists(real_inst):
		t.check(Model.check_installer(real_inst)["ok"], "installer: the real GOG 1.02 installer passes the check")
		# A killed converter's work folders are swept with the data files.
	for d in ["convert_tmp/gamedata/sub", "installer_tmp/data"]:
		DirAccess.make_dir_recursive_absolute(base + "/" + d)
	_write(base + "/installer_tmp/data/x.dat", "x")
	_write(base + "/convert_tmp/gamedata/sub/y.png", "y")
	load("res://DataMount.gd").remove_data_files(base)
	t.check(not DirAccess.dir_exists_absolute(base + "/installer_tmp")
		and not DirAccess.dir_exists_absolute(base + "/convert_tmp"),
		"cleanup: remove_data_files also sweeps convert_tmp/ and installer_tmp/")
	# A modified copy (a community patch) is recorded in the log, never on screen.
	var DM = load("res://DataMount.gd")
	t.eq(DM.modified_note({"converter_version": 1}), "", "modified copy: an untouched 1.02 conversion logs nothing")
	t.check(DM.modified_note({"modified": {"changed_count": 69, "added_count": 1043, "missing_count": 0,
		"changed": ["data/al0-0.dat", "data/hspr0-0.dat"]}}).begins_with("DATA_MODIFIED_COPY 69 changed, 1043 added, 0 missing"),
		"modified copy: the manifest's record becomes one DATA_MODIFIED_COPY log line")
	var code := FileAccess.get_sha256(base + "/D3DPopTB.exe").substr(0, 16) + "-16"
	t.check(String(r["error"]).contains(code) and String(r["error"]).contains(Model.ISSUES_URL),
		"game: ...with the exe's code (hash prefix and size) and where to report it")
	# Pass the files' own hashes as the expectation: the folder is accepted.
	var eh := FileAccess.get_sha256(base + "/D3DPopTB.exe")
	var ch := FileAccess.get_sha256(base + "/levels/constant.dat")
	r = Model.check_game_dir(base, eh, ch)
	t.check(r["ok"], "game: exe and constant.dat that match the expectation are accepted")
	t.check(not r["uw"], "game: no UW exe, no UW")
	_write(base + "/D3DPopTBUW.exe", "uw")
	t.check(Model.check_game_dir(base, eh, ch)["uw"], "game: D3DPopTBUW.exe present is reported")
	r = Model.check_game_dir(base, eh, "ab".repeat(32))
	t.check(not r["ok"] and String(r["error"]).contains("constant.dat"), "game: a wrong constant.dat is refused")
	r = Model.check_game_dir(base, "cd".repeat(32), ch)
	t.check(not r["ok"], "game: the exe hash is checked against the expectation, not just present")
	# The real thing, when this checkout has the extracted game.
	var real := ProjectSettings.globalize_path("res://oldgamefiles/extracted")
	if DirAccess.dir_exists_absolute(real) and FileAccess.file_exists(real + "/D3DPopTB.exe"):
		t.check(Model.check_game_dir(real)["ok"], "game: the retail GOG 1.02 folder passes (real hashes)")
		_exe_tables(t, FileAccess.get_file_as_bytes(real + "/D3DPopTB.exe"))
	else:
		t.skipped += 1
		print("  skip: the retail folder is not in this checkout")
	t.eq(Model.find_game([base + "/nope", base]).get("dir", ""), "", "find: a candidate that fails the hash is not found")
	# Linux: Wine, Lutris, Heroic and an unpacked folder, under a made-up home.
	var home := base + "/linux_home"
	var want: Array = []
	for d in ["/Populous unpacked", "/Games/Heroic/Populous The Beginning",
			"/.wine/drive_c/GOG Games/Populous - The Beginning",
			"/Games/populous-lutris/drive_c/GOG Games/Populous - The Beginning"]:
		DirAccess.make_dir_recursive_absolute(home + d)
		want.append(home + d)
	DirAccess.make_dir_recursive_absolute(home + "/Games/Heroic/Another Game")
	var got := Model.linux_dirs(home)
	for w in want:
		t.check(got.has(w), "find: Linux looks in %s" % String(w).trim_prefix(home))
	t.check(not got.has(home + "/Games/Heroic/Another Game"), "find: ...and not in other games")
	t.eq(Model.linux_dirs(home + "/nope"), [], "find: an empty home finds nothing")

	# Steam: libraryfolders.vdf lists every library; the game is
	# steamapps/common/Populous 3 in one of them (Windows paths escaped).
	var vdf := '"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"C:\\\\Program Files (x86)\\\\Steam"\n' \
		+ '\t\t"label"\t\t""\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"D:\\\\SteamLibrary"\n\t}\n}\n'
	t.eq(Model.parse_library_paths(vdf), ["C:/Program Files (x86)/Steam", "D:/SteamLibrary"],
		"steam: every library path, with / separators")
	t.eq(Model.parse_reg_value("    SteamPath    REG_SZ    c:/program files (x86)/steam\n", "SteamPath"),
		"c:/program files (x86)/steam", "steam: SteamPath out of reg query")
	var sroot := base + "/steam_root"
	var slib := base + "/steam_lib2"
	DirAccess.make_dir_recursive_absolute(sroot + "/steamapps")
	DirAccess.make_dir_recursive_absolute(slib + "/steamapps/common/" + Model.STEAM_FOLDER)
	DirAccess.make_dir_recursive_absolute(slib + "/steamapps/common/Another Game")
	var fv := FileAccess.open(sroot + "/steamapps/libraryfolders.vdf", FileAccess.WRITE)
	fv.store_string('"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n}\n' % [sroot, slib])
	fv.close()
	t.eq(Model.steam_dirs([sroot]), [slib + "/steamapps/common/" + Model.STEAM_FOLDER],
		"steam: the game is found in a second library the vdf lists")
	t.eq(Model.steam_dirs([base + "/no_steam"]), [], "steam: no Steam, nothing found")
	t.check(Model.linux_steam_roots(home).has(home + "/.steam/steam"), "steam: Linux tries ~/.steam/steam")
	t.check(Model.linux_steam_roots(home).has(home + "/.var/app/com.valvesoftware.Steam/.local/share/Steam"),
		"steam: and the Flatpak")


func _folder_dialog(t) -> void:
	# The macOS system panel never reports the choice (SetupModel.use_native_dialog).
	t.check(not Model.use_native_dialog("macOS", true), "macOS browses with Godot's own dialog")
	t.check(Model.use_native_dialog("Windows", true), "Windows browses with the system dialog")
	t.check(not Model.use_native_dialog("Linux", true), "Linux browses with Godot's own dialog")
	t.check(not Model.use_native_dialog("Windows", false), "no system dialog: Godot's own")
	t.check(FileAccess.get_file_as_string("res://ui/SetupScreen.gd").contains(
		"if Model.use_native_dialog(OS.get_name(),"), "Browse asks use_native_dialog")


func _lines_and_commands(t) -> void:
	t.eq(Model.parse_reg_path("\nHKEY_LOCAL_MACHINE\\SOFTWARE\\WOW6432Node\\GOG.com\\Games\\1207659027\n"
		+ "    path    REG_SZ    C:\\GOG Games\\Populous - The Beginning\n\n"),
		"C:\\GOG Games\\Populous - The Beginning", "registry: the path value, spaces kept")
	t.eq(Model.parse_reg_path("ERROR: The system was unable to find the specified registry key"), "",
		"registry: an error is no path")
	t.eq(Model.parse_line("PROGRESS 3/41 building types"),
		{"kind": "progress", "i": 3, "n": 41, "name": "building types"}, "line: PROGRESS i/n name")
	t.eq(Model.parse_line("PROGRESS 4/10")["name"], "", "line: PROGRESS without a name")
	t.eq(Model.parse_line("DONE\r")["kind"], "done", "line: DONE")
	t.eq(Model.parse_line("ERROR the exe is wrong"), {"kind": "error", "message": "the exe is wrong"}, "line: ERROR msg")
	t.eq(Model.parse_line("PROGRESS x/y z")["kind"], "log", "line: a malformed PROGRESS is just log text")
	t.eq(Model.parse_line("PROGRESS 1/0 z")["kind"], "log", "line: n = 0 is not a step count")
	t.eq(Model.parse_line("== spell table ==")["kind"], "log", "line: anything else is log text")
	var c := Model.converter_command("/g", "/o", "/x/stub.py")
	t.check(String(c["exe"]).begins_with("python") and c["args"][0] == "/x/stub.py", "converter: a .py override runs under python")
	t.eq(Array(c["args"]).slice(1), ["--player", "--src", "/g", "--out", "/o"], "converter: the contract's arguments")
	c = Model.converter_command("/g", "/o", "/x/convert_all")
	t.eq(c["exe"], "/x/convert_all", "converter: a binary override runs as is")


func _mount(t) -> void:
	# A real zip in the contract's shape (stored, entries "gamedata/...") mounted
	# with load_resource_pack: reads, directory listings and PNG loads all work.
	var zp := ProjectSettings.globalize_path(ROOT + "/mount/" + Model.ZIP_NAME)
	DirAccess.make_dir_recursive_absolute(zp.get_base_dir())
	var z := ZIPPacker.new()
	t.eq(z.open(zp), OK, "mount: the test zip opens")
	z.start_file("gamedata/setup_test_pack/hello.txt")
	z.write_file("hello".to_utf8_buffer())
	z.close_file()
	var img := Image.create(4, 3, false, Image.FORMAT_RGBA8)
	img.fill(Color(1, 0, 0))
	z.start_file("gamedata/setup_test_pack/sub/dot.png")
	z.write_file(img.save_png_to_buffer())
	z.close_file()
	z.close()
	var dm = preload("res://DataMount.gd").new()
	t.check(dm.mount(ROOT + "/mount"), "mount: load_resource_pack accepts a user:// zip")
	t.eq(FileAccess.get_file_as_string("res://gamedata/setup_test_pack/hello.txt"), "hello",
		"mount: a packed file reads at res://gamedata/...")
	t.check("hello.txt" in DirAccess.get_files_at("res://gamedata/setup_test_pack"),
		"mount: DirAccess lists packed files")
	t.check("sub" in DirAccess.get_directories_at("res://gamedata/setup_test_pack"),
		"mount: DirAccess lists packed folders")
	var back := Image.load_from_file("res://gamedata/setup_test_pack/sub/dot.png")
	t.check(back != null and back.get_width() == 4 and back.get_height() == 3,
		"mount: Image.load_from_file reads a packed PNG by its res:// path (no globalize_path)")
	# remove_data_files / rerun
	_write(ROOT + "/mount/" + Model.MANIFEST_NAME, "{}")
	dm.data_dir = ROOT + "/mount"
	dm.rerun_conversion()
	t.check(not FileAccess.file_exists(ROOT + "/mount/" + Model.ZIP_NAME)
		and not FileAccess.file_exists(ROOT + "/mount/" + Model.MANIFEST_NAME),
		"mount: Re-run conversion deletes both files")
	t.check(DataMountScript_unpacked(), "mount: a dev checkout (gamedata unpacked) needs no setup")
	dm.free()


func DataMountScript_unpacked() -> bool:
	return preload("res://DataMount.gd").unpacked_present()


func _launch_args(t) -> void:
	var a := PackedStringArray(["--shot", "a.png", "--edition", "faithful", "--deterministic",
		"--gfx", "look=faithful", "--level", "2001", "--dev", "--open-save", "slot1", "--rolling-demo"])
	t.eq(Array(LaunchArgs.filter_player(a)), ["--edition", "faithful", "--gfx", "look=faithful",
		"--dev", "--open-save", "slot1"], "tester args: only the player's flags pass, in order")
	t.eq(Array(LaunchArgs.filter_player(PackedStringArray(["--shot"]))), [], "tester args: --shot alone is dropped")
	t.eq(Array(LaunchArgs.filter_player(PackedStringArray(["--edition"]))), ["--edition"],
		"tester args: a trailing flag with no value does not overrun")
	if not OS.has_feature("tester"):
		t.eq(Array(LaunchArgs.user_args()), Array(OS.get_cmdline_user_args()),
			"args: without the tester feature the game sees every argument")


func _build_info(t) -> void:
	_write(ROOT + "/bi/build_info.json", '{"id": "abc12345", "date": "2026-11-29"}')
	t.eq(BuildInfo.label(ROOT + "/bi/build_info.json"), "abc12345 2026-11-29", "build id: hash and date")
	t.eq(BuildInfo.label(ROOT + "/bi/none.json"), "dev", "build id: no file reads dev")
	_write(ROOT + "/bi/bad.json", "{oops")
	t.eq(BuildInfo.label(ROOT + "/bi/bad.json"), "dev", "build id: a broken file reads dev")
	t.check(BuildInfo.log_line().begins_with("BUILD "), "build id: the session log's first line")
	var sl := FileAccess.get_file_as_string("res://sim/SessionLog.gd")
	t.check(sl.contains("BuildInfo.gd") and sl.contains("log_line()"),
		"build id: SessionLog writes it first (reachability)")
	var ts := FileAccess.get_file_as_string("res://ui/TitleScreen.gd")
	t.check(ts.contains("_add_build_label()") and ts.contains("BuildInfoScript.label()"),
		"build id: the title screen shows it (reachability)")


func _autoload_order(t) -> void:
	var p := FileAccess.get_file_as_string("res://project.godot")
	var i := p.find('DataMount="*res://DataMount.gd"')
	var j := p.find("ScreenshotHarness=")
	t.check(i > 0 and j > i, "autoload: DataMount is listed before every other autoload")
	var main := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main.contains("await _dm.run_setup()"), "autoload: Main waits for Setup before reading anything")
	t.check(main.find("await _dm.run_setup()") < main.find("EnginePhysics.file_origin"),
		"autoload: ...as the first thing in _ready")


# A mounted pack has no file-system path: runtime code must not call
# globalize_path on a res:// literal, and nothing may name the old Ascension folder.
func _no_unpackable_paths(t) -> void:
	var bad := []
	var stack := ["res://"]
	while not stack.is_empty():
		var at: String = stack.pop_back()
		for sd in DirAccess.get_directories_at(at):
			if not sd.begins_with(".") and not ["tests", "tools", "gamedata", "ascension_data",
					"gamefiles", "oldgamefiles", "docs", "ascension", "site"].has(sd):
				stack.append(at.path_join(sd))
		for f in DirAccess.get_files_at(at):
			if not f.ends_with(".gd"):
				continue
			var src := FileAccess.get_file_as_string(at.path_join(f))
			# Dev-only by construction (guarded by has_feature("template")): the
			# relaunch of a dev run and the converter script's fallback path.
			if src.contains('globalize_path("res://') and not ["EditionPrompt.gd", "SetupModel.gd"].has(f):
				bad.append(at.path_join(f) + ": globalize_path(res://...)")
			if src.contains("gamedata/ascension"):
				bad.append(at.path_join(f) + ": gamedata/ascension")
	t.eq(bad, [], "runtime code: no globalize_path(\"res://...\") and no gamedata/ascension")
	t.check(DirAccess.dir_exists_absolute("res://ascension_data/models"),
		"ascension_data/ exists (the game loads it raw)")
	# Read raw at runtime, so an exported PCK cannot carry it: it is kept from
	# the importer and shipped beside the game as ascension_data.zip, which
	# DataMount mounts first (tools/release/build.sh packs it).
	t.check(FileAccess.file_exists("res://ascension_data/.gdignore"),
		"ascension_data/ is .gdignore'd (no unused imports)")
	var dm := FileAccess.get_file_as_string("res://DataMount.gd")
	var bm := FileAccess.get_file_as_string("res://tools/release/build.sh")
	t.check(dm.contains("static func mount_own_assets") and dm.contains("\tmount_own_assets()"),
		"DataMount mounts ascension_data.zip before anything loads")
	t.check(bm.contains("ascension_data.zip") and bm.contains("ascension_data/"),
		"build.sh packs ascension_data/ into ascension_data.zip")
	# The spell panel's glyphs must be files the CONVERTER writes, or a tester's
	# own conversion shows blank tiles: tools/convert_ui.py exports hfx
	# 354-413 by id as spell_tile_<id>, never by HFX_Defs.h name.
	var SidePanelS = load("res://ui/SidePanel.gd")
	var cui := FileAccess.get_file_as_string("res://tools/convert_ui.py")
	var bad_glyph := []
	for k in SidePanelS.SPELL_GLYPH:
		var g: String = SidePanelS.SPELL_GLYPH[k]
		var id := int(g.trim_prefix("spell_tile_"))
		if not g.begins_with("spell_tile_") or id < 354 or id > 413 \
				or not FileAccess.file_exists("res://gamedata/ui_chrome/%s.png" % g):
			bad_glyph.append(k + "=" + g)
	t.eq(bad_glyph, [], "SPELL_GLYPH names only converter-written spell_tile_<354..413> files")
	t.check(cui.contains("for k in range(354, 414):") and cui.contains("\"spell_tile_%d\" % k"),
		"...which convert_ui.py exports by id")
	# The level variants table: the player converter cannot make it, so the
	# build carries the committed one and Main falls back to it.
	var mg := FileAccess.get_file_as_string("res://Main.gd")
	var ep := FileAccess.get_file_as_string("res://tools/release/export_presets.template.cfg")
	t.check(bm.contains("git show \"$REV\":gamedata/level_variants.json > \"$STAGE/release/level_variants.json\""),
		"build.sh ships the level variants table as release/level_variants.json")
	t.check(bm.contains("cp gamedata/level_variants.json \"$STAGE/release/level_variants.json\""),
		"...or, in a checkout without it committed (the public repo), the local converted one")
	# The route planner's library ships in every build (native/README.md).
	for lib in ["macos.template_release.arm64.dylib", "windows.template_release.x86_64.dll",
			"linux.template_release.x86_64.so"]:
		t.check(bm.contains("libpopulous_native." + lib), "build.sh ships the native route library: " + lib)
	t.check(bm.contains("Contents/Frameworks"), "...in the macOS app's Frameworks folder")
	# innoextract for the GOG-installer route: required by every build.
	t.check(bm.contains("mac needs --innoextract") and bm.contains("no innoextract/innoextract.exe")
		and bm.contains("no executable innoextract/innoextract"),
		"build.sh refuses a build without innoextract, on all three platforms")
	t.check(bm.contains("\"$DEST/converter/innoextract\""), "...and puts the Mac one in converter/innoextract/")
	t.check(ep.count("native/populous_native.gdext.cfg") == 3, "...and every preset packs its config")
	t.check(ep.count("release/level_variants.json") == 3, "...all three export presets include it")
	t.check(mg.contains("vpath = \"res://release/level_variants.json\""),
		"...and Main reads it when the mounted data has none")
