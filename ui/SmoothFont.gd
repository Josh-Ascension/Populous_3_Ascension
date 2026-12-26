extends Node
# OURS (look key `smooth_text`): the original's bitmap lettering, redrawn at
# three or four times its size so it stays sharp on a modern window.
#
# The original's fonts are 10 to 30 pixels tall and were drawn 1:1 on a 640x480
# screen. Enlarged two to four times they turn into blocks. This keeps every
# letter's own shape, width, colours and drop shadow and only redraws its edge:
# each strip is split into the letters' FACE and their SHADOW, each part's
# outline is enlarged with Scale2x (which follows diagonals instead of stepping
# along them), softened, and cut sharp again. The metrics do not move, since the
# result stands in for the strip at the strip's own size (BitmapFont).
#
# Nothing here ships: the strips are the player's own converted fonts, so the
# work is done on the player's machine, once, and kept in user://text_cache/.
# The original strip is drawn until its smooth one is ready.
#
# One thread of our own, never a WorkerThreadPool task (ui/RecordingWriter.gd
# says why). This node sits under the tree's root, so it outlives a level
# reload and joins the thread when the game quits.

const CACHE_DIR := "user://text_cache"
const VERSION := 1          # a change to the drawing below makes new files
# The two-tone fonts' shadow colours, face colour left out: every other font is
# split by brightness.
const SHADOWS := [0x000000, 0x1b170f, 0xbf6f17, 0x874b27, 0x238b4f, 0x0f472b, 0x7f0707, 0x3f0707]

var _thread: Thread = null
var _mutex := Mutex.new()
var _sem := Semaphore.new()
var _queue: Array = []      # [font, Image]
var _quit := false


# Ask for `font`'s smooth strip: font.smooth_ready(Image) comes back on the
# main thread.
func ask(font: RefCounted, img: Image) -> void:
	_mutex.lock()
	_queue.append([font, img])
	_mutex.unlock()
	if _thread == null:
		_thread = Thread.new()
		_thread.start(_loop, Thread.PRIORITY_LOW)
	_sem.post()


func _exit_tree() -> void:
	_mutex.lock()
	_quit = true
	_queue.clear()
	_mutex.unlock()
	if _thread != null:
		_sem.post()
		_thread.wait_to_finish()
		_thread = null


func _loop() -> void:
	while true:
		_sem.wait()
		_mutex.lock()
		var stop := _quit
		var job: Array = [] if _queue.is_empty() else _queue.pop_front()
		_mutex.unlock()
		if stop:
			return
		if job.is_empty():
			continue
		var out := cached(job[1])
		if out != null:
			job[0].call_deferred("smooth_ready", out)


static func cached(img: Image) -> Image:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_MD5)
	ctx.update(img.get_data())
	var path := "%s/%s_%dx%d_v%d.png" % [CACHE_DIR, ctx.finish().hex_encode(),
		img.get_width(), img.get_height(), VERSION]
	var out: Image = null
	if FileAccess.file_exists(path):
		out = Image.load_from_file(path)
	if out == null or out.is_empty():
		out = smooth(img)
		DirAccess.make_dir_recursive_absolute(CACHE_DIR)
		# whole or not at all: a quit half way must not leave a broken file
		if out.save_png(path + ".part.png") == OK:
			DirAccess.rename_absolute(path + ".part.png", path)
	out.convert(Image.FORMAT_RGBA8)
	out.generate_mipmaps()
	return out


# How many times larger the smooth strip is: small lettering is enlarged most.
static func scale_for(height: int) -> int:
	return 4 if height <= 15 else 3


static func smooth(src: Image) -> Image:
	var img := src.duplicate() as Image
	img.clear_mipmaps()
	img.convert(Image.FORMAT_RGBA8)
	var w := img.get_width()
	var h := img.get_height()
	var k := scale_for(h)
	var data := img.get_data()
	var masks := split(data)
	var on: PackedByteArray = masks[0]
	var face: PackedByteArray = masks[1]
	var under := on.duplicate()          # what the shadow's own colour is read from
	var any := false
	for i in range(w * h):
		if face[i] != 0:
			under[i] = 0
		elif on[i] != 0:
			any = true
	var out := _layer(data, on, under if any else on, w, h, k)
	if any:
		out.blend_rect(_layer(data, face, face, w, h, k), Rect2i(0, 0, w * k, h * k), Vector2i.ZERO)
	return out


# [every drawn pixel, the letters' faces], 255 or 0 a pixel. A strip that is
# all shadow colours, or has no dark part of its own, is all face.
static func split(data: PackedByteArray) -> Array:
	var n := data.size() / 4
	var on := PackedByteArray()
	on.resize(n)
	var face := PackedByteArray()
	face.resize(n)
	var hist := PackedInt32Array()
	hist.resize(256)
	var drawn := 0
	var dark := 0
	for i in range(n):
		var p := i * 4
		if data[p + 3] == 0:
			continue
		on[i] = 255
		drawn += 1
		if ((data[p] << 16) | (data[p + 1] << 8) | data[p + 2]) in SHADOWS:
			dark += 1
		else:
			face[i] = 255
		hist[maxi(data[p], maxi(data[p + 1], data[p + 2]))] += 1
	if drawn == 0 or dark > drawn * 0.8:
		return [on, on.duplicate()]
	if dark > 0:
		return [on, face]
	var t := _dark_below(hist, drawn)
	for i in range(n):
		if on[i] != 0:
			var p := i * 4
			face[i] = 255 if maxi(data[p], maxi(data[p + 1], data[p + 2])) > t else 0
	return [on, face]


# The brightness that best parts a strip into dark and bright (Otsu), or -1
# when the dark half is not really dark.
static func _dark_below(hist: PackedInt32Array, total: int) -> int:
	var sum := 0.0
	for v in range(256):
		sum += float(v) * hist[v]
	var best := -1
	var best_score := 0.0
	var n0 := 0
	var s0 := 0.0
	var lo := 0.0
	var hi := 1.0
	for v in range(255):
		n0 += hist[v]
		s0 += float(v) * hist[v]
		if hist[v] == 0 or n0 == total:
			continue
		var m0 := s0 / n0
		var m1 := (sum - s0) / (total - n0)
		var score := float(n0) * float(total - n0) * (m0 - m1) * (m0 - m1)
		if score > best_score:
			best_score = score
			best = v
			lo = m0
			hi = m1
	return best if lo < 0.5 * hi else -1


# One part of the lettering at `k` times its size: `shape`'s outline, wearing
# the colours the strip has under `from`.
static func _layer(data: PackedByteArray, shape: PackedByteArray, from: PackedByteArray,
		w: int, h: int, k: int) -> Image:
	var big := scale2x(scale2x(shape, w, h), w * 2, h * 2)
	var edge := Image.create_from_data(w * 4, h * 4, false, Image.FORMAT_L8, big)
	edge.resize(w * 2, h * 2, Image.INTERPOLATE_BILINEAR)
	edge.resize(w * k, h * k, Image.INTERPOLATE_CUBIC)
	edge.adjust_bcs(1.0, 2.6, 1.0)
	edge.convert(Image.FORMAT_L8)
	var a := edge.get_data()
	var col := _colours(data, from, w, h)
	col.resize(w * k, h * k, Image.INTERPOLATE_BILINEAR)
	col.convert(Image.FORMAT_RGBA8)
	var px := col.get_data()
	for i in range(a.size()):
		px[i * 4 + 3] = a[i]
	return Image.create_from_data(w * k, h * k, false, Image.FORMAT_RGBA8, px)


# The strip's colours under `from`, evened along each row (the art dithers its
# shading sideways) and spread past the outline, so an edge never blends
# towards black.
static func _colours(data: PackedByteArray, from: PackedByteArray, w: int, h: int) -> Image:
	var out := PackedByteArray()
	out.resize(w * h * 4)
	for y in range(h):
		for x in range(w):
			var i := y * w + x
			if from[i] == 0:
				continue
			var r := 0
			var g := 0
			var b := 0
			var n := 0
			for d in range(-2, 3):
				var u := x + d
				if u < 0 or u >= w or from[i + d] == 0:
					continue
				var m := 3 - absi(d)
				var p := (i + d) * 4
				r += data[p] * m
				g += data[p + 1] * m
				b += data[p + 2] * m
				n += m
			var q := i * 4
			out[q] = r / n
			out[q + 1] = g / n
			out[q + 2] = b / n
			out[q + 3] = 255
	var img := Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, out)
	img.fix_alpha_edges()
	img.convert(Image.FORMAT_RGB8)
	return img


# Scale2x on a mask: each pixel becomes four, and a corner takes its two
# neighbours' value where they agree and the opposite pair does not.
static func scale2x(m: PackedByteArray, w: int, h: int) -> PackedByteArray:
	var out := PackedByteArray()
	out.resize(w * h * 4)
	for y in range(h):
		var up := -w if y > 0 else 0
		var down := w if y < h - 1 else 0
		for x in range(w):
			var i := y * w + x
			var p := m[i]
			var a := m[i + up]
			var d := m[i + down]
			var c := m[i - 1] if x > 0 else p
			var b := m[i + 1] if x < w - 1 else p
			if p == 0 and a == 0 and d == 0 and b == 0 and c == 0:
				continue
			var o := y * w * 4 + x * 2
			out[o] = a if c == a and c != d and a != b else p
			out[o + 1] = b if a == b and a != c and b != d else p
			out[o + w * 2] = c if d == c and d != b and c != a else p
			out[o + w * 2 + 1] = d if b == d and b != a and d != c else p
	return out
