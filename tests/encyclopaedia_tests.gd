extends RefCounted
#
# The Encyclopaedia (ui/Encyclopaedia.gd, docs/formats/encyclopaedia.md).
# Bodies here; run_tests.gd's test_encyclopaedia hands itself in as `t`.
#
# Four oracle fixtures (tools/oracle_cases.py, D3DPopTB.exe run in Unicorn):
#   enc_window   FUN_0045e730's rect, 400 cases
#   enc_panes    FUN_0045d8c0's pane layout, 400 cases
#   enc_scroll   FUN_0045dcb0's offset / thumb / range, 600 cases
#   enc_history  the topic history's four routines, 250 random sessions
#   enc_picture  FUN_0045ddf0's model view records + the tree roll, 600 cases
#   enc_model_project  FUN_00472da0's vertex projection, 60 shapes x 24 vertices
# plus the converted tables (gamedata/encyclopaedia/encyclopaedia.json), the
# markup layout, the query mapping and the wiring.

const Enc = preload("res://ui/Encyclopaedia.gd")
const ModelPane = preload("res://ui/EncyclopaediaModels.gd")
const ModelIds = preload("res://render/ModelIds.gd")


func run(t) -> void:
	print("\n[encyclopaedia]")
	_window(t)
	_panes(t)
	_scroll(t)
	_history(t)
	_tables(t)
	_markup(t)
	_query(t)
	_wiring(t)
	_picture_views(t)
	_model_projection(t)
	_model_mapping(t)
	_pane_camera(t)


func _fixture(name: String) -> Dictionary:
	var p := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(p):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(p))
	return d if d is Dictionary else {}


# JSON numbers arrive as floats; compare as the ints the engine wrote.
static func _ints(v):
	if v is Array:
		var out := []
		for x in v:
			out.append(_ints(x))
		return out
	return int(v)


func _skip(t, name: String) -> void:
	t.skipped += 1
	print("  (skip: no gamedata/oracle/%s.json)" % name)


func _window(t) -> void:
	var d := _fixture("enc_window")
	if d.is_empty():
		_skip(t, "enc_window")
		return
	var bad := 0
	var first := ""
	for c in d["cases"]:
		var r := Enc.window_rect(int(c[0]), int(c[1]), int(c[2]))
		var want: Array = c[3]
		var ok := int(r["x0"]) == int(want[0]) and int(r["y0"]) == int(want[1]) \
			and int(r["x1"]) == int(want[2]) and int(r["y1"]) == int(want[3]) \
			and int(r["picture_gap"]) == int(c[4])
		if not ok:
			bad += 1
			if first == "":
				first = "%s -> %s" % [str(c), str(r)]
	t.check(bad == 0, "enc_window: %d/%d cases match FUN_0045e730 %s" % [
		d["cases"].size() - bad, d["cases"].size(), first])
	var r640 := Enc.window_rect(640, 480, 100)
	t.check(int(r640["x0"]) == 138 and int(r640["y0"]) == 38 and int(r640["w"]) == 464,
		"enc_window: 640x480 window is (138,38) 464x404")


func _panes(t) -> void:
	var d := _fixture("enc_panes")
	if d.is_empty():
		_skip(t, "enc_panes")
		return
	var bad := 0
	var first := ""
	for c in d["cases"]:
		var q: Array = c[0]
		var sz: Array = c[1]
		var p := Enc.panes(int(q[0]), int(q[1]), int(q[2]), int(q[3]), int(sz[0]), int(sz[1]), int(sz[2]))
		var got := []
		for k in ["menu_in", "picture_in", "text_in"]:
			var r: Rect2i = p[k]
			got.append([r.position.x, r.position.y, r.size.x, r.size.y])
		var bar := [int(p["bar_x"]), int(p["bar_y"]), int(p["bar_w"]), int(p["track"])]
		var frames := []
		for k in [["menu", "menu_tiles"], ["picture", "picture_tiles"], ["text", "text_tiles"]]:
			var r: Rect2i = p[k[0]]
			var tl: Vector2i = p[k[1]]
			frames.append([r.position.x, r.position.y, tl.x, tl.y])
			frames.append([r.position.x, r.position.y, tl.x, tl.y])
		var ok := str(got) == str(_ints(c[2])) and str(bar) == str(_ints(c[3])) and str(frames) == str(_ints(c[4]))
		if not ok:
			bad += 1
			if first == "":
				first = "%s -> %s %s %s" % [str(c), str(got), str(bar), str(frames)]
	t.check(bad == 0, "enc_panes: %d/%d cases match FUN_0045d8c0 %s" % [
		d["cases"].size() - bad, d["cases"].size(), first])


func _scroll(t) -> void:
	var d := _fixture("enc_scroll")
	if d.is_empty():
		_skip(t, "enc_scroll")
		return
	var bad := 0
	var first := ""
	for c in d["cases"]:
		var i: Array = c[0]
		var lines := int(i[0])
		var vis := int(i[1])
		var track := int(i[2])
		var pos := int(i[3])
		var rng := int(i[4])
		if int(i[6]) != 0:          # a new string: re-laid out, pos/range reset first
			pos = 0
			rng = 0
		var off := Enc.scroll_offset(lines, vis, pos, rng)
		var tr := Enc.thumb_and_range(lines, vis, track, int(i[5]))
		var got := [off, int(tr[0]), int(tr[1]), pos, lines]
		if str(got) != str(_ints(c[1])):
			bad += 1
			if first == "":
				first = "%s -> %s" % [str(c), str(got)]
	t.check(bad == 0, "enc_scroll: %d/%d cases match FUN_0045dcb0 %s" % [
		d["cases"].size() - bad, d["cases"].size(), first])
	# The two edges the fixture's domain must contain (the floor and "no bar").
	t.check(Enc.thumb_and_range(240, 240, 372, 22) == [0, 0], "enc_scroll: text that fits has no thumb")
	t.check(Enc.thumb_and_range(100000, 300, 300, 22)[0] == 22, "enc_scroll: the thumb never drops below the arrows")


func _history(t) -> void:
	var d := _fixture("enc_history")
	if d.is_empty():
		_skip(t, "enc_history")
		return
	var bad := 0
	var ops_n := 0
	var first := ""
	for c in d["cases"]:
		var cap := int(c[0])
		var h := {"arr": [], "pos": 0, "top": 0}
		for op in c[1]:
			ops_n += 1
			var r := 0
			match String(op[0]):
				"push", "home":
					Enc.hist_push(h, int(op[1]), cap)
				"back":
					Enc.hist_store(h, int(op[1]), cap)
					r = Enc.hist_back(h)
				"forward":
					r = Enc.hist_forward(h)
			var arr: Array = (h["arr"] as Array).slice(0, cap)   # the hidden overrun slot excluded
			while arr.size() < cap:
				arr.append(0)                 # a stack nothing has written to yet
			var got := [r, int(h["pos"]), int(h["top"]), arr]
			var want := [int(op[2]), int(op[3]), int(op[4]), _ints(op[5])]
			if str(got) != str(want):
				bad += 1
				if first == "":
					first = "%s -> %s" % [str(op), str(got)]
				break
	t.check(bad == 0, "enc_history: %d sessions (%d ops) match FUN_00425140/180/1c0/1e0 %s" % [
		d["cases"].size(), ops_n, first])


func _tables(t) -> void:
	var p := "res://gamedata/encyclopaedia/encyclopaedia.json"
	t.check(FileAccess.file_exists(p), "encyclopaedia.json is converted")
	if not FileAccess.file_exists(p):
		return
	var d: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(p))
	t.check(int(d["topics"]["start"]) == 984 and int(d["topics"]["menu"]) == 983,
		"tables: start topic 984, menu 983")
	t.check(int(d["topics"]["unavailable_link"]) + 983 == 1057, "tables: a refused link opens 1057")
	var q: Dictionary = d["query"]
	t.check(int(q["person"][7]) == 1023 and int(q["person"][2]) == 1024 and int(q["person"][1]) == 992,
		"tables: shaman 1023, brave 1024, wild 992")
	t.check(int(q["building"][1]) == 996 and int(q["building"][18]) == 990 and int(q["building"][17]) == 1004,
		"tables: hut 996, vault 990, guard post 1004")
	var pic: Dictionary = d["pictures"]
	t.check(int(pic["1006"]["kind"]) == 4 and int(pic["1006"]["id"]) == 2, "tables: Blast's picture is spell tile 2")
	t.check(int(pic["1023"]["kind"]) == 0 and int(pic["1023"]["bank"]) >= 0, "tables: the Shaman's picture is an animation")
	t.check(not pic.has("1051"), "tables: the Query Button entry has no picture")
	var links := {}
	for l in d["links"]:
		links[int(l["link"])] = l
	t.check(links.has(42) and String(links[42]["kind"]) == "building" and int(links[42]["arg"]) == 7,
		"tables: the Warrior link needs the warrior hut (building 7)")
	t.check(links.has(59) and String(links[59]["kind"]) == "spell" and int(links[59]["arg"]) == 19,
		"tables: the Magical Shield link needs spell 19")
	t.check(not links.has(63), "tables: The Control Panel link is never refused")
	t.check((d["inline"] as Array).size() == 21 and int(d["inline"][0]) == 1598, "tables: 21 inline images, <i 0> = hfx 1598")
	for sid in [1450, 1462, 439, 447, 451, 455]:
		t.check(FileAccess.file_exists("res://gamedata/encyclopaedia/hfx_%d.png" % sid),
			"tables: sprite hfx %d exported" % sid)


# A fixed-width font stand-in so the layout can be checked without art.
class _FM:
	var body_font := 4
	var title_font := 3
	func glyph_w(f: int, c: int) -> int:
		return 10 if f == 3 else 6
	func glyph_h(f: int, c: int) -> int:
		return 19 if f == 3 else 10
	func image_w(n: int) -> int:
		return 104
	func image_h(n: int) -> int:
		return 10


func _markup(t) -> void:
	var toks := Enc.parse("<t>A</t><r><a 63>Go</a><i 5>x<zz>y")
	var tags := []
	for k in toks:
		tags.append(String(k["tag"]) if k.has("tag") else char(int(k["c"])))
	t.check(str(tags) == str(["t", "A", "/t", "r", "a", "G", "o", "/a", "i", "x", "y"]),
		"markup: tags parsed, unknown <zz> skipped (%s)" % str(tags))
	var fm := _FM.new()
	# The Main Menu's first lines: a 19-px title, an empty line, links at 10 px.
	var lay := Enc.layout("<t>Main Menu</t><r><r><a 63>The Control Panel</a><r><a 2>The World</a>", 192, 4, fm)
	var hs := []
	for l in lay["lines"]:
		hs.append(int(l["h"]))
	t.check(str(hs) == str([19, 10, 10, 10]), "markup: title 19, then 10-px lines (%s)" % str(hs))
	t.check(int(lay["height"]) == 19 + 10 + 10 + 10 + 3 * 4, "markup: height sums lines and 4-px gaps")
	var seg: Dictionary = lay["lines"][2]["segs"][0]
	t.check(int(seg["link"]) == 63 and String(seg["text"]) == "The Control Panel", "markup: a link segment carries its id")
	# Word wrap: 6 px glyphs in 60 px = 10 per line, broken after a space.
	var w := Enc.layout("aaaa bbbb cccc", 60, 4, fm)
	var texts := []
	for l in w["lines"]:
		var s := ""
		for sg in l["segs"]:
			s += String(sg.get("text", ""))
		texts.append(s)
	t.check(str(texts) == str(["aaaa bbbb ", "cccc"]), "markup: wraps at the last space (%s)" % str(texts))
	var img := Enc.layout("ab<i 3>", 60, 4, fm)
	t.check((img["lines"] as Array).size() == 2, "markup: an image wider than the rest of the line starts a new one")


func _query(t) -> void:
	var e := Enc.new()
	e.load_data()
	if e.data.is_empty():
		t.skipped += 1
		e.free()
		return
	t.check(e.topic_for_person(7) == 1023 and e.topic_for_person(6) == 1026, "query: shaman, firewarrior")
	t.check(e.topic_for_building(5) == 999 and e.topic_for_building(13) == 1002, "query: temple, boat house")
	t.check(e.topic_for_vehicle(1) == 993 and e.topic_for_vehicle(3) == 994, "query: boat, balloon")
	t.check(e.topic_for("water") == 987 and e.topic_for("reincarnation_site") == 988, "query: water, reincarnation site")
	t.check(e.topic_for_panel(Vector2(70, 119), false, 2) == 1051, "query: the \"?\" itself opens 1051")
	t.check(e.topic_for_panel(Vector2(40, 130), false, 2) == 1050, "query: the portrait opens 1050")
	t.check(e.topic_for_panel(Vector2(50, 50), false, 2) == 1047, "query: the minimap opens 1047")
	t.check(e.topic_for_panel(Vector2(50, 195), false, 2) == 1046, "query: the charge bar (entry 0) opens 1046")
	# The page tiles (window 3's templates, origin y 204): the Hut tile at
	# design (3, 207)-(49, 259) carries 1054.
	t.check(e.topic_for_panel(Vector2(20, 300), false, 3) == 1054, "query: a buildings-page tile opens 1054")
	# The spells page: tiles at x 2..33, 34..65, 66..97 from y 204+52; the
	# row gap y 299..299.9 (tiles 256..299 and 300..343) — a point between rows
	# below element 21's band (y < 213) and left of the strip (x < 97) is over
	# NO gadget, so the query keeps the topic (-1).
	t.check(e.topic_for_panel(Vector2(20, 299.5), false, 2) == -1,
		"query: the gap between spell tiles keeps the topic (no gadget there)")
	t.check(e.topic_for_panel(Vector2(20, 210), false, 2) == 1046,
		"query: element 21's band over the page's top answers 1046")
	t.check(e.topic_for_panel(Vector2(10, 230), false, 2) == -1,
		"query: left of the spell page's first tile row keeps the topic")
	t.check(e.topic_for_panel(Vector2(60, 230), false, 2) == 1055, "query: a spell tile opens 1055")
	# The topic change pushes history and resets the scroll.
	e.topic = 984
	e.scroll_pos = 30
	e.set_topic(1051)
	t.check(e.topic == 1051 and e.scroll_pos == 0 and int(e.hist["pos"]) == 1
		and int(e.hist["arr"][0]) == 1, "query: set_topic pushes 984-983 and resets the scroll")
	e.set_topic(-1)
	t.check(e.topic == 1051, "query: -1 (plain land) keeps the topic")
	e.free()


func _wiring(t) -> void:
	var m := FileAccess.get_file_as_string("res://Main.gd")
	t.check(m.contains("panel.help_clicked.connect(_on_help_button)"), "wiring: the \"?\" button enters query mode")
	t.check(m.contains("_help_paused or (messages != null and messages.freezes_sim())"),
		"wiring: the open window pauses the sim")
	t.check(m.contains("mode = OsPointer.MODE_HELP"), "wiring: query mode shows the \"?\" pointer")
	t.check(m.contains("EncyclopaediaScript.new()"), "wiring: Main builds the window")
	var sp := FileAccess.get_file_as_string("res://ui/SidePanel.gd")
	t.check(sp.contains("help_clicked.emit()"), "wiring: SidePanel emits help_clicked")
	# The step list lives in tools/convert_all.py (convert_assets.sh is a wrapper).
	var cv := FileAccess.get_file_as_string("res://tools/convert_all.py")
	t.check(cv.contains("\"convert_encyclopaedia\""), "wiring: convert_all.py runs the converter")
	t.check(m.contains("encyclopaedia.models = models")
		and m.contains("encyclopaedia.objs_world = _objs_world()"),
		"wiring: Main hands the window the models and the level's objects world")
	t.check(m.contains("encyclopaedia.vrand = func() -> int: return people._vrng()"),
		"wiring: the tree roll steps the shared visual RNG")


# The engine's RNG step (seed * 0x24a1 + 0x24df, ror 13) — the roll's input.
static func _vrng_step(v: int) -> int:
	var x: int = (v * 0x24a1 + 0x24df) & 0xffffffff
	return ((x >> 13) | ((x << 19) & 0xffffffff)) & 0xffffffff


# enc_picture: FUN_0045ddf0's view record(s) for every model topic, and the tree
# roll's flag / tree / seed afterwards.
func _picture_views(t) -> void:
	var d := _fixture("enc_picture")
	if d.is_empty():
		_skip(t, "enc_picture")
		return
	var e = Enc.new()
	e.load_data()
	var pics: Dictionary = e.data.get("pictures", {})
	var bad := 0
	var bad_roll := 0
	var first := ""
	var n := 0
	for c in d["cases"]:
		var topic := int(c[0])
		var p: Dictionary = pics.get(str(topic), {})
		var r: Array = _ints(c[1])
		var kind := int(p.get("kind", -1))
		var flag := int(c[3])
		var tree := int(c[4])
		var seed := int(c[5])
		if kind == 5 and flag == 1:
			seed = _vrng_step(seed)
			tree = Enc.tree_roll(seed)
			flag = 0
		if flag != int(c[7]) or tree != int(c[8]) or seed != int(c[9]):
			bad_roll += 1
		var views: Array = Enc.picture_views(kind, int(p.get("id", 0)),
			int(p.get("extra", 0)), int(p.get("scale", 0)),
			Rect2i(r[0], r[1], r[2], r[3]), int(c[2]), tree)
		var got: Array = []
		for v in views:
			got.append([v["scale"], v["yaw"], v["pitch"], 0, v["cx"], v["cy"],
				v["shape"], 0, 0])
		n += 1
		if got != _ints(c[6]):
			bad += 1
			if first == "":
				first = "topic %d: got %s want %s" % [topic, str(got), str(_ints(c[6]))]
	e.free()
	t.check(n == d["cases"].size() and bad == 0,
		"enc_picture: %d/%d view records match FUN_0045ddf0 %s" % [n - bad, n, first])
	t.check(bad_roll == 0, "enc_picture: the tree roll's flag / tree / seed match (%d off)"
		% bad_roll)
	# Two readings worth pinning on their own.
	var ring: Array = Enc.picture_views(6, 0, 0, 0, Rect2i(154, 260, 192, 160), 0, 0)
	t.check(ring.size() == 8 and int(ring[0]["cx"]) == 314 and int(ring[0]["cy"]) == 340
		and int(ring[2]["cx"]) == 250 and int(ring[2]["cy"]) == 393,
		"kind 6: eight pillars on a w/3 x h/3 screen ellipse about the pane centre")
	var a: Array = Enc.picture_views(1, 1, 0, 24, Rect2i(154, 260, 192, 160), 0x41, 0)
	t.check(int(a[0]["yaw"]) == 32 and int(a[0]["cy"]) == 366 and int(a[0]["shape"]) == 107,
		"kinds 1/2/5: yaw (turn & 0x3f) << 5, anchor 2/3 down, the hut is shape 107")


# enc_model_project: our projection (the float form of FUN_00472da0's 14-bit
# matrix) against the engine's own transformed-vertex buffer.
func _model_projection(t) -> void:
	var d := _fixture("enc_model_project")
	if d.is_empty():
		_skip(t, "enc_model_project")
		return
	var n := 0
	var bad := 0
	var worst := 0.0
	for c in d["cases"]:
		var view := {"scale": int(c[1]), "yaw": int(c[2]), "pitch": int(c[3]),
			"cx": int(c[4]), "cy": int(c[5])}
		var rows: Array = ModelPane.view_rows(view["yaw"], view["pitch"])
		for vv in c[6]:
			var raw := Vector3(float(vv[0][0]), float(vv[0][1]), float(vv[0][2]))
			var s: Vector2 = ModelPane.project(raw, view)
			var err := maxf(absf(s.x - float(vv[2])), absf(s.y - float(vv[3])))
			var dx := absf((rows[0] as Vector3).dot(raw) - float(vv[1][0]))
			var dy := absf((rows[1] as Vector3).dot(raw) - float(vv[1][1]))
			var dz := absf((rows[2] as Vector3).dot(raw) - float(vv[1][2]))
			worst = maxf(worst, err)
			n += 1
			# 14-bit sines and per-product truncation: a unit or two of the
			# shape's own coordinates, at most 64/256 px each.
			if err > 0.75 or maxf(dx, maxf(dy, dz)) > 3.0:
				bad += 1
	t.check(n > 1000 and bad == 0,
		"enc_model_project: %d/%d vertices land within 0.75 px of FUN_00472da0 (worst %.3f)"
		% [n - bad, n, worst])


# Every model topic's shape has a mesh in every shipped objects world — the
# tables never say so, and a misread offset would land on empty slots.
func _model_mapping(t) -> void:
	var e = Enc.new()
	e.load_data()
	var pics: Dictionary = e.data.get("pictures", {})
	var missing: Array = []
	var topics := 0
	var want := {996: 107, 997: 79, 1002: 83, 1003: 87, 1004: 7, 990: 152,
		993: 143, 994: 144, 989: 45, 991: 149, 1070: 8, 988: 30}
	var shapes_ok := true
	for k in pics.keys():
		var topic := int(k)
		var p: Dictionary = pics[k]
		var kind := int(p["kind"])
		if topic > 1070 or kind not in [1, 2, 5, 6]:
			continue
		topics += 1
		var trees := range(6) if kind == 5 and int(p["id"]) == 1 else [0]
		for tr in trees:
			var shape := Enc.picture_shape(kind, int(p["id"]), int(p["extra"]), tr)
			if want.has(topic) and shape != int(want[topic]):
				shapes_ok = false
			for w in [2, 3, 4, 5, 6, 7]:
				if ModelIds.world0_index(shape, w) < 0:
					missing.append("%d/%d@w%d" % [topic, shape, w])
	e.free()
	t.check(topics == 17, "17 entries carry a model picture (kinds 1/2/5/6): %d" % topics)
	t.check(shapes_ok, "the record -> shape mapping (hut 107, tower 79, boat house 83, "
		+ "balloon hut 87, guard post 7, Vault 152, boat 143, balloon 144, head 45, "
		+ "totem 149, obelisk 8, pillar 30)")
	t.check(missing.is_empty(), "every model topic's shape has a mesh in worlds 2-7 %s"
		% str(missing))
	var trees: Array = []
	for tr in range(6):
		trees.append(Enc.picture_shape(5, 1, 0, tr))
	t.check(trees == [13, 14, 15, 16, 17, 18], "kind 5 id 1: the roll picks scenery 1..6 "
		+ "(models 13..18) %s" % str(trees))


# The Godot side: the pane's orthographic camera and instance transform must
# put each mesh vertex where FUN_00472da0 puts the raw one — so the pitch, the
# yaw's sign, the load-time mirror and the anchor are all held to the exe.
func _pane_camera(t) -> void:
	var d := _fixture("enc_model_project")
	var ML = load("res://render/ModelLoader.gd")
	if d.is_empty() or not FileAccess.file_exists(ML.OBJ_PATH):
		_skip(t, "enc_model_project / models")
		return
	var ml = ML.new()
	if not ml.load_models():
		t.check(false, "models load for the pane test")
		return
	var pane = ModelPane.new()
	pane.models = ml
	pane.objs_world = 2
	var n := 0
	var bad := 0
	var worst := 0.0
	var screen := Vector2i(1280, 720)
	for c in d["cases"]:
		var view := {"scale": int(c[1]), "yaw": int(c[2]), "pitch": int(c[3]),
			"cx": int(c[4]), "cy": int(c[5]), "shape": int(c[0])}
		if not pane.present([view], screen, 1):
			continue
		var name: String = pane.model_name(int(c[0]))
		var fr: Array = ml.mesh_frame(name, ModelPane.MESH_SIZE)
		var node: MeshInstance3D = pane.node(0)
		for vv in c[6]:
			var raw := Vector3(float(vv[0][0]), float(vv[0][1]), float(vv[0][2]))
			var m: Vector3 = ML._mirror((raw - (fr[0] as Vector3)) * float(fr[1]))
			# Godot's orthographic KEEP_HEIGHT projection, written out so the
			# check needs no rendering viewport: camera space, then
			# (W/2 + x * ppu, H/2 - y * ppu) with ppu = H / size.
			var cam: Camera3D = pane.camera()
			var cs: Vector3 = cam.transform.affine_inverse() * (node.transform * m)
			var ppu := float(screen.y) / cam.size
			var s := Vector2(screen.x * 0.5 + cs.x * ppu, screen.y * 0.5 - cs.y * ppu)
			if cs.z > -cam.near or cs.z < -cam.far:
				bad += 1                      # outside the depth range: not drawn
			var err := maxf(absf(s.x - float(vv[2])), absf(s.y - float(vv[3])))
			worst = maxf(worst, err)
			n += 1
			if err > 1.0:
				bad += 1
	pane.free()
	t.check(n > 1000 and bad == 0,
		"pane camera: %d/%d mesh vertices project within 1 px of FUN_00472da0 (worst %.3f)"
		% [n - bad, n, worst])
