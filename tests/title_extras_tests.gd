extends RefCounted
# OURS: the main menu's edition switch and Debug menu link (ui/TitleExtras.gd).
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
	for i in range(3):
		var ev := InputEventMouseButton.new()
		ev.button_index = MOUSE_BUTTON_LEFT
		ev.pressed = true
		ev.position = (ex._boxes[i] as Rect2).get_center()
		t.eq(ex.hit(ev.position), i, "control %d is where it is drawn" % i)
		ex._gui_input(ev)
	t.eq(got, ["ascension", "debug"], "clicks: the other edition, then the Debug menu")
	ex.free()
