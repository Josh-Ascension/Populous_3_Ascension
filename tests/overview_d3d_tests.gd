extends RefCounted
#
# The D3D build's in-game planet overview (docs/engine/decodes/overview_d3d.md)
# held to D3DPopTB.exe: the blended projection 0x42dae0 + the flat-map callbacks
# 0x41d1e0 / 0x41d260 (ov_d3d_project.json), the drag / inertia update 0x42d240
# (ov_d3d_drag.json), the zoom-out ease 0x41d410 + 0x41d680
# (ov_d3d_zoom_out.json); and the toggle machine (render/StartCamera.gd's
# begin_enter / begin_leave / begin_jump) frame by frame. run_tests.gd's
# test_overview_d3d hands itself in as `t`.

const PO = preload("res://render/PlanetOverview.gd")
const SC = preload("res://render/StartCamera.gd")
const St = preload("res://Settings.gd")
const LR = preload("res://ui/LookRows.gd")
const KT = preload("res://sim/KeyTable.gd")


func run(t) -> void:
	print("\n[D3D overview: 0x42dae0 / 0x41d1e0 / 0x41d260 / 0x42d240 / 0x41d410 against the exe]")
	_project(t)
	_drag(t)
	_zoom_out(t)
	_toggle_machine(t)
	_jump_machine(t)
	_look_key(t)
	_flat_scale(t)
	_marks(t)
	_tower_occupant(t)


func _project(t) -> void:
	var doc: Dictionary = t._oracle("ov_d3d_project")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var w := int(c[0])
		var h := int(c[1])
		var pw := int(c[2])
		var dwx := int(c[5]) - int(c[3])
		var dwy := int(c[6]) - int(c[4])
		var p: Vector2i = PO.d3d_project(dwx, dwy, w, h, pw, int(c[7]), float(c[8]))
		if [p.x, p.y] != [int(c[9]), int(c[10])]:
			bad.append([c.slice(0, 9), [int(c[9]), int(c[10])], [p.x, p.y]])
	t._oracle_verdict("ov_d3d_project", doc, bad)
	# The two callbacks' scales, read straight: 21 px a cell out, 18 in.
	t.eq(PO.d3d_project(512 * 10, 0, 640, 480, 0, 256, 21.0).x - 320, 210,
		"D3D overview: 0x41d1e0 maps ten cells to 210 px at full zoom")
	t.eq(PO.d3d_project(0, 512 * 10, 640, 480, 0, 256, 18.0).y, 240 - 180,
		"D3D overview: 0x41d260 maps ten cells north to 180 px UP at full zoom")


func _drag(t) -> void:
	var doc: Dictionary = t._oracle("ov_d3d_drag")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var r := int(c[0])
		var f := Vector2i(int(c[1]), int(c[2]))
		var vmax := int(c[4])
		var v := Vector2i(int(c[11]), int(c[12]))
		var nf: Vector2i
		var nv: Vector2i
		if int(c[3]) != 0:
			nf = PO.drag_focus(Vector2i(int(c[7]), int(c[8])), Vector2i(int(c[5]), int(c[6])),
				Vector2i(int(c[9]), int(c[10])), r)
			nv = PO.clamp_vel(nf - f, vmax)
		else:
			nf = f + v
			nv = v
		var eng := [int(c[13]), int(c[14]), int(c[15]), int(c[16])]
		if [nf.x, nf.y, nv.x, nv.y] != eng:
			bad.append([c.slice(0, 13), eng, [nf.x, nf.y, nv.x, nv.y]])
	t._oracle_verdict("ov_d3d_drag", doc, bad)


func _zoom_out(t) -> void:
	var doc: Dictionary = t._oracle("ov_d3d_zoom_out")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var ez: Array = []
		for z in c[1]:
			ez.append(int(z))
		var ours: Array = SC.zoom_out_values(int(c[0]))
		if ours != ez:
			bad.append([c[0], ez, ours])
	t._oracle_verdict("ov_d3d_zoom_out", doc, bad)


# The eased toggle at 40 fps (n = 30) with F = 6: state 11 on the first frame,
# the overview opens on frame n with the zoom-out at 0x100 and the 21 px
# callback, reaches 0 F frames later; a leave flattens over F + 1 frames with
# the 18 px callback, then 3D at the overhead view eases back over n frames
# with the bearing back at the saved one.
func _toggle_machine(t) -> void:
	var n := SC.ease_frames(40)
	var m = SC.new()
	m.zoom_frames = 6
	m.begin_enter(Vector2i(70 * 512, 50 * 512), 0x100, 1)
	var open_frame := -1
	var zooms: Array = []
	var px_out: Array = []
	for f in range(1, 80):
		m.step(n)
		if m.overview:
			if open_frame < 0:
				open_frame = f
			zooms.append(m.zoom)
			px_out.append(m.flat_px())
			if m.zoom == 0 and zooms.size() > 1:
				break
	t.eq(open_frame, n, "D3D overview: the toggle opens the overview on frame n (state 12 at ease 1)")
	t.eq(zooms, SC.zoom_out_values(6), "D3D overview: the opening frames run 0x41d410's zoom-out")
	t.check(px_out.all(func(v): return v == 21), "D3D overview: the zoom-out holds the 21 px callback")
	t.eq(m.bearing, 0, "D3D overview: the bearing has turned to north")
	t.check(m.ease_t == 1.0 and m.ease_to_overhead, "D3D overview: the 3D ease reached the overhead view")
	t.check(not m.done(), "D3D overview: the machine stays live while the overview is up")
	# ...and back.
	t.check(m.begin_leave(), "D3D overview: 0x41d450 accepts a leave when no zoom runs")
	t.check(not m.begin_leave(), "D3D overview: a second leave mid-zoom is refused ([0x5fe420])")
	var zin: Array = []
	var px_in: Array = []
	var first_3d := -1
	var eased := -1
	var f2 := 0
	while not m.done() and f2 < 200:
		f2 += 1
		m.step(n)
		if m.overview:
			zin.append(m.zoom)
			px_in.append(m.flat_px())
		elif first_3d < 0:
			first_3d = f2
		if first_3d > 0 and eased < 0 and m.ease_t == 1.0:
			eased = f2
	t.eq(zin, SC.zoom_in_values(0, 6), "D3D overview: the leave flattens on 0x41d450's values")
	t.check(px_in.all(func(v): return v == 18), "D3D overview: the leave holds the 18 px callback")
	t.eq(first_3d, 8, "D3D overview: 3D on the frame after the F + 1 zoom frames (got %d)" % first_3d)
	t.eq(m.bearing, 0x100, "D3D overview: the bearing eases back to the saved one")
	t.eq(m.saved_view, 1, "D3D overview: the view comes back to the one saved by state 11")
	t.eq(eased, 6 + n, "D3D overview: the 3D ease lands n - 1 frames after the cut (0x417510 lands at left 2)")
	t.eq(f2, 9 + n, "D3D overview: states 15 and 16 close the change two frames later")


# The right click (0x41d2e0 from the overview): spin n frames, the zoom-in
# half way, 3D at the end, the focus within n units of the target.
func _jump_machine(t) -> void:
	var n := SC.ease_frames(40)
	var m = SC.new()
	m.zoom_frames = 6
	var f0 := Vector2i(70 * 512, 50 * 512)
	m.adopt_overview(f0, 1, 0x200)
	m.begin_jump(((80 * 512) >> 8) & 0xff, ((40 * 512) >> 8) & 0xff, n)
	t.eq(m.zoom_frames, 15, "D3D overview: a jump latches [0x5fe428] = max(n/2, 6)")
	var zoom_start := -1
	var last_overview := -1
	for f in range(1, 120):
		m.step(n)
		if zoom_start < 0 and m.zoom > 0:
			zoom_start = f
		if m.overview:
			last_overview = f
		if m.done():
			break
	t.eq(zoom_start, n / 2 + 1, "D3D overview: the jump's zoom-in starts half way (frame n/2 + 1)")
	t.eq(last_overview, n, "D3D overview: the jump's last overview frame is n (spin n, zoom F + 1 from n/2)")
	var dx := absi(((m.globe.x - 80 * 512 + 0x8000) & 0xffff) - 0x8000)
	var dy := absi(((m.globe.y - 40 * 512 + 0x8000) & 0xffff) - 0x8000)
	t.check(dx <= n and dy <= n, "D3D overview: the jump lands within n units of the clicked cell (%d, %d)" % [dx, dy])
	t.eq(m.bearing, 0x200, "D3D overview: after a jump the bearing returns to the saved one")


func _look_key(t) -> void:
	t.check("overview_build" in St.look_keys(), "overview_build is a look key")
	t.eq(St.LOOK_FAITHFUL["overview_build"], "d3d",
		"faithful's overview is D3DPopTB's (the reference build)")
	var s = St.new()
	t.eq(s.overview_build, "d3d", "the default overview is D3DPopTB's")
	t.check(s.set_look("faithful") and s.overview_build == "d3d",
		"the faithful look keeps the D3D overview")
	t.check(LR.ROWS.all(func(r): return String(r["key"]) != "overview_build"),
		"the globe view's build is not a menu choice")
	# A settings file from when it was one: every place a saved Software could sit.
	for preset in ["ascension", "faithful"]:
		var old := ConfigFile.new()
		old.set_value("graphics", "overview_build", "poptb")
		old.set_value("look", "preset", preset)
		for part in ["values", "snapshot", "custom"]:
			old.set_value("look", part, {"overview_build": "poptb"})
		var o = St.new()
		o.load_look(old)
		t.eq(o.overview_build, "d3d", "an old %s file's Software globe reads as Direct3D" % preset)
		t.check(o.look_snapshot.get("overview_build", "d3d") == "d3d"
			and o.look_custom.get("overview_build", "d3d") == "d3d",
			"...and a look flip cannot bring it back")
	var g = St.new()
	g._apply_gfx_kv("overview_build", "poptb")
	t.eq(g.overview_build, "poptb", "--gfx still reaches the software build's globe")
	t.check(KT.is_overview_ease_key(KEY_ENTER, false, false, false)
		and not KT.is_overview_ease_key(KEY_ENTER, true, false, false),
		"plain Enter is event 0x15 (the eased toggle); Shift+Enter is not")
	t.check(not KT.is_overview_chord(KEY_ENTER, false, false, false),
		"plain Enter is not the instant toggle 0xc5")
	var shader := FileAccess.get_file_as_string("res://render/planet_shade.gdshader")
	t.check("d3d_shade" in shader and "8192.0" in shader and "352.0" in shader
		and "200.0" in shader, "the globe shader carries D3D's c = S >> 13 / (c - 0x160)^2 / 200")


# The flat map's 18 / 21 px a cell are ENGINE-screen pixels, and the engine's
# screen is the resolution mode (ref_h tall); shown on a window, one engine px
# is window_h / ref_h window px, the factor the 3D camera's fov already uses.
# So in WINDOW pixels the flat map must keep its decoded ratio to the overhead
# record 4's f / slant (554.6 / 25.4 = 21.8 px a cell) at any window size —
# the 21 px zoom-out entry meeting the overhead view, the 18 px exit leaving
# into it. (Read as window pixels, a 2880x1544 window drew the exit map at 18
# beside an overhead at 33: a small disc in space, cutting to twice its scale.)
func _flat_scale(t) -> void:
	var doc = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/camera.json"))
	for mode in [0, 1, 2, 3]:
		var rec: Dictionary = doc["modes"][mode][4]
		var ref_h := int(rec["ref_h"])
		var ppc_3d_engine := float(rec["f_px"]) / (float(rec["slant_dist"]) / 256.0)
		for vh in [480.0, 720.0, 1080.0, 1544.0]:
			var k: float = vh / 720.0                    # Main's UI scale
			var logical_h: float = vh / k
			var win_3d: float = ppc_3d_engine * vh / float(ref_h)
			var win_out: float = PO.flat_ppc_for(PO.FLAT_PX_OUT, logical_h, ref_h, k) * k
			var win_in: float = PO.flat_ppc_for(PO.FLAT_PX, logical_h, ref_h, k) * k
			t.check(absf(win_out / win_3d - 21.0 / ppc_3d_engine) < 1e-4
				and absf(win_in / win_3d - 18.0 / ppc_3d_engine) < 1e-4,
				"flat map keeps the engine's ratio to the overhead view (mode %d, window h %d): out %.2f in %.2f 3D %.2f px/cell"
				% [mode, int(vh), win_out, win_in, win_3d])
	# At the mode's own resolution the engine pixel IS a window pixel.
	t.check(absf(PO.flat_ppc_for(18, 720.0, 480, 480.0 / 720.0) * (480.0 / 720.0) - 18.0) < 1e-4,
		"640x480 window, mode 0: 18 window px a cell")
	t.check(absf(PO.flat_ppc_for(18, 720.0, 1024, 1024.0 / 720.0) * (1024.0 / 720.0) - 18.0) < 1e-4,
		"1280x1024 window, mode 3: 18 window px a cell")
	# OURS: Settings.region_fill carries the flat map past its 40-cell disc on a
	# window wider than the original's 4:3 (planet_shade fill_window); off, the
	# decoded disc. Pin the wiring, not just the uniform.
	var sh := FileAccess.get_file_as_string("res://render/planet_shade.gdshader")
	var po := FileAccess.get_file_as_string("res://render/PlanetOverview.gd")
	t.check(sh.contains("uniform bool fill_window = false;") and sh.contains("if (!fill_window || t <= FILL_T0)"),
		"flat map: fill_window defaults off and gates the past-the-rim branch")
	t.check(po.contains("\"fill_window\", _fill_window()") and po.contains("\"region_fill\""),
		"flat map: PlanetOverview feeds fill_window from Settings.region_fill")


# 0x41e5b0 + 0x41f680 (the D3D overview's trees, people and Swarm), run in
# Unicorn with every primitive recording its call: PlanetOverview's records
# (the ones _draw_prims draws) must equal the exe's, case for case.
func _marks(t) -> void:
	var doc: Dictionary = t._oracle("ov_d3d_marks")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var people: Array = []
		for r in c[2]:
			people.append([int(r[0]), int(r[1]), int(r[2]), int(r[3]), bool(r[4]), int(r[5])])
		var got := PO.d3d_list_prims(c[1], people, c[3], int(c[0]))
		var want: Array = []
		for q in c[4]:
			var row: Array = []
			for v in q:
				row.append(int(v))
			want.append(row)
		var g2: Array = []
		for q in got:
			var row: Array = []
			for v in q:
				row.append(int(v))
			g2.append(row)
		if g2 != want:
			bad.append([c.slice(0, 4), want, g2])
	t._oracle_verdict("ov_d3d_marks", doc, bad)
	# The D3D coverage of those records (corners on integers, pixel centres on
	# integers): an 8-px square, its outline inside it.
	t.eq(PO.d3d_rect(10, 20, 18, 28), Rect2(10, 20, 8, 8),
		"D3D overview: rect {x-4..x+4} covers 8 px (0x516a00, integer corners)")
	var fr: Array = PO.d3d_rect_outline(10, 20, 18, 28)
	t.eq(fr[1], Rect2(17, 20, 1, 8), "D3D overview: the frame's right edge is column r-1 (0x5168e0)")


# The tower icon's occupant: the LAST live slot of subtype 2..7 wins, in both
# builds (popTB 0x4289e0, D3D 0x41db4f).
func _tower_occupant(t) -> void:
	t.eq(PO.tower_icon_occupant([3, 0, 6]), 6, "overview tower icon: the last qualifying occupant wins")
	t.eq(PO.tower_icon_occupant([4, 1, 0]), 4, "overview tower icon: subtype 1 / empty slots leave the choice")
	t.eq(PO.tower_icon_occupant([]), 0, "overview tower icon: no occupant")
	# The globe's filter follows Options > Filtering through Settings.nfilt
	# (the per-command rule oracle filter_state holds): state 0 at 0x42e9b3.
	t.eq([PO.globe_bilinear("d3d", 1), PO.globe_bilinear("d3d", 0), PO.globe_bilinear("poptb", 1)],
		[true, false, false], "overview globe: LINEAR under Bilinear, NEAREST under Off, popTB nearest")
