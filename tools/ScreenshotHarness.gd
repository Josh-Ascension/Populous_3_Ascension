extends Node
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# Screenshot harness — the verification loop.
#
# Registered as an autoload so it works with whatever scene is running. Reads
# user args passed after `--` on the Godot command line:
#
#   godot --path <proj> -- --shot out.png [--frames 30] [--quit-after]
#
# Waits for the scene to settle, waits for an actual draw, grabs the root
# viewport and writes a PNG, then quits.
#
# --ticks N waits for N PHYSICS ticks instead of N rendered frames. Render
# framerate varies run to run (vsync, window state), so "--frames 300" lands
# at a different sim moment every time; the sim clock is fixed at 20 Hz, so a
# tick count is the only way to screenshot a specific moment of a running
# SEQUENCE (the reincarnation site was the first customer).
#
# NOTE: --headless uses Godot's dummy rendering driver and produces a blank
# image. Run WINDOWED for real screenshots. See tools/screenshot.sh.

const DEFAULT_FRAMES := 30

# --- IN-RUN SHADER A/B (--ab-shader <file.gdshader>) -------------------------
#
# Two separate runs cannot be compared on a shared machine: on 2026-10-05 a
# second game instance took between 29% and 47% of the GPU from one run to the
# next, which moved every pass of ours by the same factor and buried a 20 ms
# effect. So the comparison is made INSIDE one run instead. The terrain
# material's shader is swapped between its own (A) and the given file (B) in
# alternating blocks of --ab-block frames; the first --ab-skip frames after
# each swap are dropped (the GPU still has the other side's frames in flight),
# and so are the first AB_WARM_BLOCKS blocks (pipeline compilation — Godot
# draws through an ubershader until the specialised pipeline is ready).
# Whatever else is loading the GPU then loads both sides alike.
#
# At the capture moment time is FROZEN and the same frame is drawn twice,
# once per shader: the normal shot is A, and `<shot>.b.png` is B, so a pixel
# diff of the two isolates the shader with nothing else moving. (Models that
# animate per DRAWN frame — the Vault's fire panels, the stone heads — still
# differ, and lit surfaces pick up SSAO jitter; diff a shader against a copy
# of itself first to see what zero looks like.) Needs --ticks.
const AB_WARM_BLOCKS := 4
var _ab_shader: Shader = null
var _ab_base: Shader = null
var _ab_mat: ShaderMaterial = null
var _ab_block := 16
var _ab_skip := 4
var _ab_frame := 0
var _ab_times := []   # one [side, [dt...]] per settled block


func _ready() -> void:
	var args := LaunchArgs.user_args()
	var path := ""
	var frames := DEFAULT_FRAMES
	var ticks := 0
	for i in range(args.size()):
		if args[i] == "--shot" and i + 1 < args.size():
			path = args[i + 1]
		elif args[i] == "--frames" and i + 1 < args.size():
			frames = int(args[i + 1])
		elif args[i] == "--ticks" and i + 1 < args.size():
			ticks = int(args[i + 1])
		elif args[i] == "--shot-burst" and i + 1 < args.size():
			_burst = int(args[i + 1])
		elif args[i] == "--sim-ticks" and i + 1 < args.size():
			# Capture when MAIN's own sim clock (sim_ticks, the number every
			# SHOT_/BLAST_ log line prints) reaches N, not the engine's physics
			# frame count: those differ by however many frames the level took to
			# load, which moved a 7-tick Blast flight by several ticks per run.
			_sim_ticks_wait = int(args[i + 1])
		elif args[i] == "--ab-shader" and i + 1 < args.size():
			_ab_shader = Shader.new()
			_ab_shader.code = FileAccess.get_file_as_string(args[i + 1])
		elif args[i] == "--ab-block" and i + 1 < args.size():
			_ab_block = maxi(2, int(args[i + 1]))
		elif args[i] == "--ab-skip" and i + 1 < args.size():
			_ab_skip = int(args[i + 1])
		elif args[i] == "--shot-next" and i + 1 < args.size():
			# --shot-next N: also save the N drawn frames right after the main
			# shot (<path>.next1.png ...), for frame-to-frame motion checks such
			# as the walkers' interpolation between game turns.
			_shot_next = maxi(0, int(args[i + 1]))
		elif args[i] == "--walker-trace" and i + 1 < args.size():
			# --walker-trace N: after the main shot, print the screen point of
			# the first few walkers Main drew (Main._walkers_drawn) on each of
			# the next N drawn frames, with the game turn - no image readback,
			# so the frames come at the game's own rate (interpolation checks).
			_walker_trace = maxi(0, int(args[i + 1]))
		elif args[i] == "--also-shot" and i + 1 < args.size():
			# --also-shot TICK:/abs/path.png (repeatable, needs --ticks): save
			# an extra image when MAIN's sim clock (sim_ticks) passes TICK, on the way to
			# the main shot — several moments of one run in one launch.
			var sp := args[i + 1].split(":", true, 1)
			if sp.size() == 2:
				_also.append([int(sp[0]), sp[1]])
	if path == "":
		return  # normal interactive run — do nothing
	# Ask the renderer to time itself so the PERF line below can split CPU
	# from GPU — fps alone cannot say WHICH side a slow frame lives on.
	RenderingServer.viewport_set_measure_render_time(
		get_viewport().get_viewport_rid(), true)
	_capture(path, frames, ticks)


var _sim_ticks_wait := 0
var _shot_next := 0
var _walker_trace := 0
var _burst := 0   # --shot-burst N: N more PNGs, one per DRAWN frame, right after the shot (<path>_bNN.png)
var _also: Array = []   # [[tick, path], ...] from --also-shot


func _main_sim_ticks() -> int:
	var m := get_tree().current_scene
	return int(m.get("sim_ticks")) if m != null and m.get("sim_ticks") != null else 1 << 30


# `--ticks N` and `--sim-ticks N` both mean "wait on a clock", not "wait N
# frames". `--sim-ticks` ALONE used to fall through to the `--frames` wait (the
# branch keyed on `ticks` only), so a rolling-demo shot asked for at sim tick
# 150, 450 or 750 was taken after the same 40 frames - demo turn 9 - every time.
static func waits_on_clock(ticks: int, sim_ticks_wait: int) -> bool:
	return ticks > 0 or sim_ticks_wait > 0


func _capture(path: String, frames: int, ticks := 0) -> void:
	# Per-frame WALL-CLOCK times over the wait, for the PERF line: a single
	# sampled frame lies when the cost is SPIKY (a chunk rebuild lands on one
	# frame in five), and the TIME_PROCESS monitor measured a different
	# quantity than the frame counter implied — the usec clock is the ground
	# truth. Report avg and max over the second half of the wait (the first
	# half is startup noise).
	var times: Array[float] = []
	var tks: Array[int] = []
	var t_prev := Time.get_ticks_usec()
	if waits_on_clock(ticks, _sim_ticks_wait):
		# Sim-clock wait: capture at a fixed 20 Hz physics tick, so a shot of
		# a running sequence lands at the same sim moment every run.
		#
		# The wait yields on process_frame rather than physics_frame so the
		# PERF line below still gets one wall-clock sample per DRAWN frame.
		# Both signals fire every frame the tree runs, and the loop's exit
		# condition is the physics clock either way, so the captured sim
		# moment is unchanged — but a `--ticks` run can now report timings.
		# That matters because `--frames` couples the two things a perf A/B
		# must keep apart: a faster build renders its N frames sooner and so
		# captures an EARLIER, differently-loaded sim moment. Waiting on the
		# 20 Hz clock pins the scene and lets the frame rate float, which is
		# the only way the before/after numbers describe the same picture.
		while Engine.get_physics_frames() < ticks \
				or (_sim_ticks_wait > 0 and _main_sim_ticks() < _sim_ticks_wait):
			await get_tree().process_frame
			var now := Time.get_ticks_usec()
			times.append(float(now - t_prev) / 1e6)
			if _ab_shader != null:
				_ab_step(float(now - t_prev) / 1e6)

			tks.append(Engine.get_physics_frames())
			t_prev = now
			for e in _also.duplicate():
				if _main_sim_ticks() >= int(e[0]):
					_also.erase(e)
					var im := get_viewport().get_texture().get_image()
					if im != null and im.save_png(String(e[1])) == OK:
						print("SCREENSHOT_SAVED: ", e[1], " sim_tick=", _main_sim_ticks())
	else:
		# Let the scene build its terrain / run a few sim ticks first.
		for _i in range(maxi(1, frames)):
			await get_tree().process_frame
			var now := Time.get_ticks_usec()
			times.append(float(now - t_prev) / 1e6)
			tks.append(Engine.get_physics_frames())
			t_prev = now
	var bf := LaunchArgs.user_args().find("--bench-frozen")
	if bf >= 0:
		# DRAW-cost bench: freeze the sim (no physics ticks, zero deltas) at the
		# tick reached, let 20 frames settle, then time N frames of pure
		# rendering by the wall clock. Used by docs/ascension/README.md "Budgets".
		var nb := int(LaunchArgs.user_args()[bf + 1])
		Engine.time_scale = 0.0
		for _i in range(20):
			await get_tree().process_frame
		var bt: Array[float] = []
		var tp := Time.get_ticks_usec()
		for _i in range(nb):
			await get_tree().process_frame
			var tn := Time.get_ticks_usec()
			bt.append(float(tn - tp) / 1000.0)
			tp = tn
		bt.sort()
		var bsum := 0.0
		for v in bt:
			bsum += v
		print("BENCH_FROZEN n=%d med_ms=%.2f avg_ms=%.2f min_ms=%.2f p90_ms=%.2f max_ms=%.2f vram_mb=%.0f tex_mb=%.0f buf_mb=%.0f static_mb=%.0f prims=%d draws=%d" % [
			nb, bt[nb / 2], bsum / nb, bt[0], bt[int(nb * 0.9)], bt[nb - 1],
			Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED) / 1048576.0,
			Performance.get_monitor(Performance.RENDER_BUFFER_MEM_USED) / 1048576.0,
			Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
			int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
			int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))])
	var bc := LaunchArgs.user_args().find("--bench-cycle")
	if bc >= 0:
		await _bench_cycle(LaunchArgs.user_args()[bc + 1])
	if OS.get_environment("POP_SHOT_FRAMEDUMP") != "":
		# Per-frame wall ms @ physics tick, whole wait (first half is load).
		var parts: PackedStringArray = []
		for i in range(times.size()):
			parts.append("%.1f@%d" % [times[i] * 1000.0, tks[i]])
		print("FRAME_DUMP ", ",".join(parts))
	times = times.slice(times.size() / 2)
	if _ab_mat != null:
		_ab_report()
		# Freeze the scene so both shaders draw the SAME frame: no physics
		# ticks, and every delta-driven animation (the sea's turn included)
		# sees zero. NOT SceneTree.paused — that stalled this coroutine's own
		# process_frame awaits and hung the run.
		Engine.time_scale = 0.0
		_ab_mat.shader = _ab_base
		for _i in range(10):
			await get_tree().process_frame
	# Then wait for a real draw so the viewport texture is populated. On macOS
	# an OCCLUDED window stops drawing altogether (Godot's main loop draws only
	# while the DisplayServer says a window can), so frame_post_draw may never
	# come and the run sat until godot_window.sh's ceiling — seen 2026-10-22
	# on --help-at shots. Wait up to 3 s, then draw one frame by hand.
	var drew := [false]
	var on_draw := func() -> void: drew[0] = true
	RenderingServer.frame_post_draw.connect(on_draw, CONNECT_ONE_SHOT)
	var t_wait := Time.get_ticks_msec()
	while not drew[0] and Time.get_ticks_msec() - t_wait < 3000:
		await get_tree().process_frame
	if not drew[0]:
		RenderingServer.frame_post_draw.disconnect(on_draw)
		print("SHOT_NOTE: the window drew nothing for 3 s (occluded?) - forcing a draw")
		RenderingServer.force_draw(true)

	# One greppable perf line per shot, taken at the same moment as the
	# image. render_cpu is the render thread's share of the frame; render_gpu
	# is measured on the GPU itself — the split says which side to optimise.
	var rid := get_viewport().get_viewport_rid()
	var avg_ms := 0.0
	var max_ms := 0.0
	for t in times:
		avg_ms += t
		max_ms = maxf(max_ms, t)
	avg_ms = avg_ms / times.size() * 1000.0 if not times.is_empty() else 0.0
	# MIN and MEDIAN as well as the mean: on a shared machine another process
	# can only ever ADD time to a frame, so the minimum is the statistic least
	# polluted by contention, and the median shrugs off the odd spike that
	# drags a mean around. An A/B between two builds should agree on all three
	# before it is believed.
	var sorted := times.duplicate()
	sorted.sort()
	var min_ms: float = sorted[0] * 1000.0 if not sorted.is_empty() else 0.0
	var med_ms: float = sorted[sorted.size() / 2] * 1000.0 if not sorted.is_empty() else 0.0
	print("PERF: fps=%d frame_avg_ms=%.2f frame_med_ms=%.2f frame_min_ms=%.2f frame_max_ms=%.2f render_cpu_ms=%.2f render_gpu_ms=%.2f "
		% [Engine.get_frames_per_second(), avg_ms, med_ms, min_ms, max_ms * 1000.0,
			RenderingServer.viewport_get_measured_render_time_cpu(rid),
			RenderingServer.viewport_get_measured_render_time_gpu(rid)]
		+ "draw_calls=%d prims=%d vram_mb=%.0f" % [
			int(Performance.get_monitor(
				Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
			int(Performance.get_monitor(
				Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
			Performance.get_monitor(
				Performance.RENDER_VIDEO_MEM_USED) / 1048576.0])

	# Where the harness creatures (--creature-row) landed on screen, for a
	# contact sheet cropped from this frame (Main.creature_shot_px).
	var scene := get_tree().current_scene
	if scene != null and scene.has_method("creature_shot_px"):
		scene.creature_shot_px()

	var tex := get_viewport().get_texture()
	if tex == null:
		printerr("SCREENSHOT_FAILED: no viewport texture")
		get_tree().quit(1)
		return
	var img := tex.get_image()
	if img == null:
		printerr("SCREENSHOT_FAILED: no image")
		get_tree().quit(1)
		return

	var err := img.save_png(path)
	if err != OK:
		printerr("SCREENSHOT_FAILED: save_png err=", err, " path=", path)
		get_tree().quit(1)
		return

	# Report basic stats so a caller can sanity-check without opening the file.
	print("SCREENSHOT_SAVED: ", path, " ", img.get_width(), "x", img.get_height())
	# --shot-burst: consecutive drawn frames (stride-sync contact strips)
	for bi in range(_burst):
		await get_tree().process_frame
		var bim := get_viewport().get_texture().get_image()
		if bim != null:
			bim.save_png(path.get_basename() + "_b%02d.png" % (bi + 1))

	var tp := Time.get_ticks_usec()
	for k in range(_walker_trace):
		await get_tree().process_frame
		var now_t := Time.get_ticks_usec()
		var cam := get_viewport().get_camera_3d()
		var ws = scene.get("_walkers_drawn") if scene != null else null
		var tcw = scene.get("turn_clock") if scene != null else null
		var parts: PackedStringArray = []
		# With --uid-watch, trace exactly the watched people (any number);
		# otherwise the first four drawn.
		var watch = scene.get("_uid_watch") if scene != null else null
		var pick: Array = []
		if ws is Array:
			if watch is Dictionary and not (watch as Dictionary).is_empty():
				for u in (ws as Array):
					if (watch as Dictionary).has(int((u as Dictionary).get("thing", -1))):
						pick.append(u)
			else:
				pick = (ws as Array).slice(0, 4)
		if cam != null and ws is Array:
			for u in pick:
				var n = (u as Dictionary).get("node")
				if n != null and is_instance_valid(n) and n is Node3D:
					var sp := cam.unproject_position((n as Node3D).global_position)
					parts.append("%d:(%.2f,%.2f)" % [int((u as Dictionary).get("thing", -1)), sp.x, sp.y])
		print("WALKER_TRACE frame=%d dt_ms=%.1f turn=%d %s" % [k, float(now_t - tp) / 1000.0,
			int(tcw.game_turns) if tcw != null else -1, " ".join(parts)])
		tp = now_t
	for k in range(_shot_next):
		await RenderingServer.frame_post_draw
		var img_n := get_viewport().get_texture().get_image()
		var path_n := "%s.next%d.png" % [path.get_basename(), k + 1]
		if img_n == null or img_n.save_png(path_n) != OK:
			printerr("SCREENSHOT_FAILED: could not write ", path_n)
			get_tree().quit(1)
			return
		var tcn = scene.get("turn_clock") if scene != null else null
		print("SCREENSHOT_SAVED: ", path_n, " sim_tick=", _main_sim_ticks(),
			" game_turn=", int(tcn.game_turns) if tcn != null else -1)
	# The same frozen frame through shader B, for a pixel diff against A.
	if _ab_mat != null:
		_ab_mat.shader = _ab_shader
		for _i in range(10):
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img_b := get_viewport().get_texture().get_image()
		var path_b := path.get_basename() + ".b.png"
		if img_b == null or img_b.save_png(path_b) != OK:
			printerr("SCREENSHOT_FAILED: could not write the A/B shot ", path_b)
			get_tree().quit(1)
			return
		print("SCREENSHOT_SAVED: ", path_b, " (shader B, same frame)")
	get_tree().quit(0)


# One frame of the in-run A/B: swap at block boundaries, keep the settled
# samples. `dt` is the wall time of the frame that just finished.
func _ab_step(dt: float) -> void:
	if _ab_mat == null:
		var scene := get_tree().current_scene
		var m = scene.get("terrain_mat") if scene != null else null
		if not (m is ShaderMaterial):
			return   # still loading: no terrain material yet
		_ab_mat = m
		_ab_base = _ab_mat.shader
		_ab_frame = 0
	var block := _ab_frame / _ab_block
	var phase := _ab_frame % _ab_block
	var side := block % 2
	if phase == 0:
		_ab_mat.shader = _ab_shader if side == 1 else _ab_base
		if block >= AB_WARM_BLOCKS:
			_ab_times.append([side, []])
	elif phase >= _ab_skip and block >= AB_WARM_BLOCKS:
		_ab_times[-1][1].append(dt)
	_ab_frame += 1


static func _median(a: Array) -> float:
	if a.is_empty():
		return 0.0
	var s := a.duplicate()
	s.sort()
	return float(s[s.size() / 2])


# Two estimates that should agree before either is believed: the plain
# medians of every settled A and B frame, and the median PAIRED difference —
# each B block against the mean of the A blocks either side of it, which
# cancels load that drifts slowly over the run.
func _ab_report() -> void:
	var all_t := [[], []]
	var block_med := []
	for blk in _ab_times:
		all_t[blk[0]].append_array(blk[1])
		block_med.append([blk[0], _median(blk[1])])
	var diffs := []
	for i in range(1, block_med.size() - 1):
		if block_med[i][0] == 1 and block_med[i - 1][0] == 0 and block_med[i + 1][0] == 0:
			diffs.append(block_med[i][1]
				- 0.5 * (block_med[i - 1][1] + block_med[i + 1][1]))
	var a_med := _median(all_t[0]) * 1000.0
	var b_med := _median(all_t[1]) * 1000.0
	print("PERF_AB: a_med_ms=%.2f b_med_ms=%.2f b_minus_a_paired_ms=%.2f b_over_a=%.3f n_a=%d n_b=%d pairs=%d"
		% [a_med, b_med, _median(diffs) * 1000.0,
			b_med / a_med if a_med > 0.0 else 0.0,
			all_t[0].size(), all_t[1].size(), diffs.size()])


# `--bench-cycle "name:k=v,k=v;name:k=v;..."` (with --bench-frozen): an IN-RUN
# A/B for a machine whose GPU other processes share. The sim is frozen at the
# tick reached; the variants (look keys through Main._set_look_key, plus
# `resolution_scale=` and `rec=1` for one grabbed frame per drawn frame) are
# applied round-robin, 6 settle frames then 14 timed frames each, 6 rounds, so
# contention that comes and goes lands on every variant alike. Prints the
# median of per-round medians and the minimum frame per variant (contention
# only ever ADDS time, so the minimum is the least polluted statistic).
# Variant "base" (empty) is the settings the run started with; after every
# variant the keys it moved are put back.
func _bench_cycle(spec: String) -> void:
	var scene := get_tree().current_scene
	# Float above the other windows: an occluded macOS window is not drawn at all.
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_ALWAYS_ON_TOP, true)
	var variants: Array = []
	for part in spec.split(";", false):
		var bits := part.split(":", true, 1)
		var kv := {}
		if bits.size() > 1 and bits[1] != "":
			for pair in bits[1].split(",", false):
				var q := pair.split("=", true, 1)
				kv[q[0]] = q[1]
		variants.append([bits[0], kv])
	var base := {}
	var res := {}
	var skipped := {}
	for v in variants:
		res[v[0]] = []
		for k in v[1]:
			if not base.has(k):
				base[k] = {"fill_light": "true", "shadow_q": "2", "shadow_pass": "true"}[k] if k in ["fill_light", "shadow_q", "shadow_pass"] else "false" if k == "ssao_pass" else ("1" if k == "sky_defs" else str(scene.settings.get(k)))
	for round_i in range(int(OS.get_environment("POP_CYCLE_ROUNDS")) if OS.get_environment("POP_CYCLE_ROUNDS") != "" else 6):
		for v in variants:
			for k in base:
				_bench_set(scene, k, base[k])
			for k in v[1]:
				_bench_set(scene, k, v[1][k])
			# POP_CYCLE_FORCE draws without running _process, where a look that is
			# swapped by its own node (the fires) takes the new key up.
			for _i in range(3):
				await get_tree().process_frame
			for _i in range(6):
				await _cycle_frame()
			var ts: Array[float] = []
			var tp := Time.get_ticks_usec()
			var drawn0 := Engine.get_frames_drawn()
			for _i in range(14):
				if v[1].has("rec"):
					scene.get_viewport().get_texture().get_image()
				await _cycle_frame()
				var tn := Time.get_ticks_usec()
				ts.append(float(tn - tp) / 1000.0)
				tp = tn
			ts.sort()
			# An OCCLUDED macOS window stops drawing and the loop spins at the
			# display rate (6.9 ms): not a measurement. Keep only blocks in which
			# every frame was really drawn.
			if OS.get_environment("POP_CYCLE_DEBUG") != "":
				print("CYC_BLOCK %s drawn=%d ms=%.1f" % [v[0], Engine.get_frames_drawn() - drawn0, ts[ts.size() / 2]])
			if OS.get_environment("POP_CYCLE_FORCE") == "" and Engine.get_frames_drawn() - drawn0 < 14:
				skipped[v[0]] = int(skipped.get(v[0], 0)) + 1
				continue
			res[v[0]].append(ts)
			if round_i == 0 and OS.get_environment("POP_CYCLE_DIR") != "":
				scene.get_viewport().get_texture().get_image().save_jpg(
					"%s/%s.jpg" % [OS.get_environment("POP_CYCLE_DIR"), v[0]], 0.8)
	for v in variants:
		var meds: Array[float] = []
		var mn := 1e9
		var all: Array[float] = []
		for ts in res[v[0]]:
			meds.append(ts[ts.size() / 2])
			mn = minf(mn, ts[0])
			all.append_array(ts)
		if meds.is_empty():
			print("BENCH_CYCLE %s NO DRAWN BLOCKS (skipped %d)" % [v[0], int(skipped.get(v[0], 0))])
			continue
		meds.sort()
		all.sort()
		print("BENCH_CYCLE %s skipped=%d med_ms=%.2f min_ms=%.2f best_round_med=%.2f p10_ms=%.2f" % [
			v[0], int(skipped.get(v[0], 0)), meds[meds.size() / 2], mn, meds[0], all[all.size() / 10]])


# One frame of a cycle block. POP_CYCLE_FORCE=1 draws with force_draw instead of
# waiting for the loop's own draw: a macOS window covered by another app
# (a full-screen editor) is not drawn at all, and the loop then spins at 6.9 ms
# timing nothing. force_draw renders regardless; the readback below (a 1x1
# texture fetch) makes the CPU wait for the GPU to finish the frame.
func _cycle_frame() -> void:
	if OS.get_environment("POP_CYCLE_FORCE") != "":
		RenderingServer.force_draw(false)
		var im := get_viewport().get_texture().get_image()
		im = null
		return
	await get_tree().process_frame


func _bench_set(scene: Node, k: String, val: String) -> void:
	if k == "rec":
		return
	if k == "ssao_pass":
		scene.ssao_has_receivers = val == "true"
		scene._rebuild_environment()
	elif k == "fill_light":
		scene.fill_light.visible = val == "true"
	elif k == "shadow_pass":
		if scene.ground_shadow_pass != (val == "true"):
			scene.ground_shadow_pass = val == "true"
			scene._apply_shadows()
	elif k == "shadow_q":
		# RenderingServer.ShadowQuality: 0 hard ... 2 soft low (the default)
		RenderingServer.directional_soft_shadow_filter_set_quality(int(val))
	elif k == "sky_defs":
		# the sky shader with / without its build-time #defines
		scene.sky_defs_mode = val
		scene._rebuild_environment()
	elif k == "scale_mode":
		scene.get_viewport().scaling_3d_mode = int(val)    # 0 bilinear, 1 FSR, 2 FSR2
	elif k == "resolution_scale":
		scene.settings.resolution_scale = float(val)
		scene.get_viewport().scaling_3d_scale = float(val)
	else:
		scene._set_look_key(k, val)
