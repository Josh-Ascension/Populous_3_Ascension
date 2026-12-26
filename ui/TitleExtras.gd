extends Control
#
# OURS: small controls in the bottom-right corner, clear of the original's menus.
#
#   The front end's main menu:
#     Faithful   Ascension      the edition being played is lit; click the other
#   The in-game ESC menu, Faithful edition (`in_game`; ui/PauseMenu.gd. In
#   Ascension the same entry is an item of that menu):
#     Debug menu                the menu Ctrl+` opens
#
# The original has neither. They are an overlay beside the 640x480 frame's menu
# (like the build id under them), so the menu itself stays the original's.
# Changing edition here goes through Settings.choose_edition and a fresh front
# end, as the launch chooser's answer does: never a live flip (CLAUDE.md rule 5).

const BitmapFont = preload("res://ui/BitmapFont.gd")

signal edition_picked(edition: String)
signal debug_asked

const FONT_DIR := "res://gamedata/fe_fonts/"
const FONT := 3
const EDITIONS := ["faithful", "ascension"]
const LABELS := ["Faithful", "Ascension", "Debug menu"]
const DEBUG := 2
const LIT := Color(1.0, 0.86, 0.42)
const PAD := 6.0            # design px round the block
const GAP := 14.0           # between the two edition names

var edition := "faithful"
var in_game := false        # the ESC menu's link instead of the edition switch
var bottom := 24.0          # window px kept clear below, for the build id
var _hover := -1
var _boxes: Array = [Rect2(), Rect2(), Rect2()]


# A harness run is compared against the original, so it shows them only when asked.
static func wanted(args: PackedStringArray) -> bool:
	return "--shot" not in args or "--title-extras" in args


# What a click on control `i` does while `current` is being played: the edition
# to change to, "debug", or "" for nothing.
static func answer(i: int, current: String) -> String:
	if i == DEBUG:
		return "debug"
	if i < 0 or i > 2 or EDITIONS[i] == current:
		return ""
	return EDITIONS[i]


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_PASS    # the title still sees the pointer move
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	mouse_exited.connect(_set_hover.bind(-1))
	get_viewport().size_changed.connect(_place)
	_place()
	# Harness: `--title-extras-click N` clicks control N once, through the real input path.
	var ua := OS.get_cmdline_user_args()
	var i := ua.find("--title-extras-click")
	if i >= 0 and i + 1 < ua.size():
		_drive(int(ua[i + 1]))


func _drive(i: int) -> void:
	for _k in range(20):
		await get_tree().process_frame
	for down in [true, false]:
		if not is_inside_tree():
			return                 # the press switched edition: a new menu is up
		var ev := InputEventMouseButton.new()
		ev.button_index = MOUSE_BUTTON_LEFT
		ev.pressed = down
		ev.position = get_viewport().get_screen_transform() \
			* (global_position + (_boxes[i] as Rect2).get_center())
		ev.global_position = ev.position
		Input.parse_input_event(ev)
		await get_tree().process_frame


func _place() -> void:
	var f = BitmapFont.load_font(FONT_DIR, FONT, "fe")
	if f == null:
		return
	var vs := get_viewport_rect().size
	var s := minf(vs.x / 640.0, vs.y / 480.0)     # TitleScreen._fit's frame
	var px := maxf(1.0, s * 0.8)
	var w: Array = LABELS.map(func(t): return f.measure(t).x * px)
	var lh: float = f.line_height * px
	var pad := PAD * px
	size = Vector2((w[2] if in_game else w[0] + GAP * px + w[1]) + pad * 2.0, lh * 1.1 + pad * 2.0)
	var corner := (vs + Vector2(640.0, 480.0) * s) * 0.5
	position = (corner - size - Vector2(8.0 * s, maxf(bottom, 8.0 * s))).floor()
	var right := size.x - pad
	_boxes = [Rect2(), Rect2(), Rect2(right - w[2], pad, w[2], lh)] if in_game else \
		[Rect2(right - w[1] - GAP * px - w[0], pad, w[0], lh),
		Rect2(right - w[1], pad, w[1], lh), Rect2()]
	queue_redraw()


func _draw() -> void:
	var f = BitmapFont.load_font(FONT_DIR, FONT, "fe")
	if f == null:
		return
	var px: float = (_boxes[DEBUG if in_game else 0] as Rect2).size.y / f.line_height
	draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.45))
	for i in shown():
		var on: bool = i < 2 and EDITIONS[i] == edition
		var c := LIT if on else Color(1, 1, 1, 1.0 if i == _hover else 0.8)
		var b: Rect2 = _boxes[i]
		f.draw(self, b.position, LABELS[i], px, c)
		if on:
			draw_rect(Rect2(b.position.x, b.end.y, b.size.x, maxf(1.0, px)), LIT)


func shown() -> Array:
	return [DEBUG] if in_game else [0, 1]


func hit(p: Vector2) -> int:
	for i in shown():
		if (_boxes[i] as Rect2).grow(3.0).has_point(p):
			return i
	return -1


func _set_hover(i: int) -> void:
	if i != _hover:
		_hover = i
		queue_redraw()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_set_hover(hit(event.position))
	elif event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var a := answer(hit(event.position), edition)
		if a == "debug":
			debug_asked.emit()
		elif a != "":
			edition_picked.emit(a)
		accept_event()
