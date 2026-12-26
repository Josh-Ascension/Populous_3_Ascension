extends RefCounted
# OURS: the main menu's edition switch and the ESC menu's Debug menu link (ui/TitleExtras.gd).
const TitleExtras = preload("res://ui/TitleExtras.gd")


func run(t) -> void:
	t.eq(TitleExtras.answer(0, "ascension"), "faithful", "Faithful picks Faithful")
	t.eq(TitleExtras.answer(1, "faithful"), "ascension", "Ascension picks Ascension")
	t.eq(TitleExtras.answer(0, "faithful"), "", "the edition being played does nothing")
	t.eq(TitleExtras.answer(1, "ascension"), "", "...either one")
	t.eq(TitleExtras.answer(2, "faithful"), "debug", "the link opens the Debug menu")
	t.eq(TitleExtras.answer(-1, "faithful"), "", "a click beside them does nothing")
	t.check(TitleExtras.wanted(PackedStringArray([])), "a player's run has them")
	t.check(not TitleExtras.wanted(PackedStringArray(["--shot", "x.png"])),
		"a harness shot of the title stays the original's")
	t.check(TitleExtras.wanted(PackedStringArray(["--shot", "x.png", "--title-extras"])),
		"...unless asked")
	# Clicked where they are drawn.
	var ex = TitleExtras.new()
	ex.edition = "faithful"
	t.root.add_child(ex)
	var got: Array = []
	ex.edition_picked.connect(func(e): got.append(e))
	ex.debug_asked.connect(func(): got.append("debug"))
	t.eq(ex.shown(), [0, 1], "the main menu has the two editions and no Debug menu link")
	for i in ex.shown():
		var ev := InputEventMouseButton.new()
		ev.button_index = MOUSE_BUTTON_LEFT
		ev.pressed = true
		ev.position = (ex._boxes[i] as Rect2).get_center()
		t.eq(ex.hit(ev.position), i, "control %d is where it is drawn" % i)
		ex._gui_input(ev)
	t.eq(got, ["ascension"], "clicks: only the other edition answers")
	ex.free()
	# In game (the Faithful ESC menu's corner): the Debug menu link alone.
	var lk = TitleExtras.new()
	lk.in_game = true
	t.root.add_child(lk)
	lk.debug_asked.connect(func(): got.append("debug"))
	t.eq(lk.shown(), [TitleExtras.DEBUG], "in game: the link alone")
	var ck := InputEventMouseButton.new()
	ck.button_index = MOUSE_BUTTON_LEFT
	ck.pressed = true
	ck.position = (lk._boxes[TitleExtras.DEBUG] as Rect2).get_center()
	lk._gui_input(ck)
	t.eq(got, ["ascension", "debug"], "...and it opens the Debug menu")
	lk.free()
