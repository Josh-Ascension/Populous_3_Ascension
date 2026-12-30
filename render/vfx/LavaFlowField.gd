extends RefCounted
#
# THE "flow" VOLCANO LAVA (OURS; Settings.volcano_vfx = "flow", driven by
# render/vfx/VolcanoVfx.gd, drawn by render/vfx/lava_flow.gdshader).
#
# RENDER ONLY. The sim decides where lava is: the fire agent's spread
# (docs/engine/decodes/volcano_quake_fire.md §3) writes the per-cell burn byte,
# and a cell is molten while that byte is in the fire half (> 128). This field
# reads the byte and the altitudes once per GAME TURN and writes neither.
#
# Once per turn it uploads two small textures over a (2*box+2)^2 region round
# the vent (one texel per grid cell, the cell's value at its grid corner, so
# filtering is bilinear across the cell as the terrain's own burn rows are):
#   heat_tex  R  this turn's heat, (burn - 128) / 127, 0 where burn <= 128
#             G  the previous turn's heat (the front is interpolated from it)
#             B  "has burned": 255 while hot, then skin_at — the cooled basalt
#                skin left behind, on the sim's turn clock
#             A  how FRESH the lava is: 255 as it arrives (and ahead of it, so the
#                front is bright to its edge), yellow; 128 once it has cooled to
#                orange; 0 once a crust has closed over it. A channel ages more
#                slowly than its banks
#   flow_tex  RG the downhill vector, 0.5-biased, in GRID units (x, y): the
#                direction is the sim's own rule (Spells.downhill_dir — the
#                lowest of the 3x3, the engine's tie order; FUN_0044df40's
#                `+0x0e >> 4`), its length the speed from the drop to that
#                neighbour (0 in a pit: the lava pools)
#             B  the speed alone (the slope)
#             A  the CHANNEL: how much of the flow drains through this cell
#                (each burning cell hands what it carries to its downhill
#                neighbour), eased over turns. Where the melt shows
#   run_tex   RGBAF, how the surface art lies at each corner: the angle it is
#                turned to last turn and this one, and how far it has slid by
#                each. The angle is the downhill direction averaged over the
#                neighbours and eased, so a cell whose lowest neighbour flips
#                does not spin the lava on it
#   alt_tex   R32F the ground height (wu) at each corner: the flow raises and
#                lowers the ground every turn, and the vertex shader follows it
# The mesh is ONE fixed grid over the region (SUB steps per cell), built once;
# the vertex shader lifts it onto alt_tex and the fragment shader discards
# whatever nothing has lit. No per-cell node, no per-turn mesh rebuild.
#
# THE FRONT. The shader draws heat = min(mix(prev, cur, frac), cur), frac the
# drawn-frame fraction of the turn: an advancing cell grows from its old heat to
# the new one over the turn, and the result is never above THIS turn's value
# anywhere (bilinear interpolation is linear, so the min of two bilinears is
# below the bilinear of cur). Where every corner's cur is 0 nothing molten is
# drawn. front_heat() below is the same expression, for the tests.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")
const FireKit = preload("res://render/vfx/FireKit.gd")
const Spells = preload("res://sim/Spells.gd")

const BURN_FIRE := 128            # the burn byte's fire half (cliff0 rows 32..63)
const SUB := 2                    # mesh sub-steps per cell edge
const SUB_HIGH := 4               # ...in the High quality look
const LIFT := 0.03                # wu above the ground
# OURS: the cooled skin left where lava stood, once the sim's fire there is out. Its
# last embers die over (255 - SKIN_COLD) turns, it lies as black rock until SKIN_HOLD
# (90 s at the engine's 12 turns/s), then wears away at one step every SKIN_WEAR
# turns (~38 s). Under the sea it goes SEA_WEAR times faster. The cooling before that
# (darkening, crusting, slowing) is the burn byte's own decay.
const SKIN_COLD := 153            # lava_flow.gdshader shows a whole skin from here up
const SKIN_HOLD := 1080
const SKIN_WEAR := 3
const SEA_WEAR := 12
# OURS: the slope that runs at full speed (wu of drop per wu along the step).
const FULL_SLOPE := 0.5
# OURS: cells the surface slides a turn, still and at full speed; how much of the
# new direction and of the new channel a turn takes on; the cells upstream that
# make a full channel.
const SLIDE_MIN := 0.006
const SLIDE := 0.10
const TURN_EASE := 0.4
const CHANNEL_EASE := 0.2
const CHANNEL_FULL := 14.0
# OURS: turns new lava takes to go from yellow to orange, turns the crust then takes
# to close over it, and how many times longer both are in a full channel.
const YELLOW_TURNS := 14.0
const CRUST_TURNS := 24.0
const CHANNEL_OPEN := 1.4

var cx := 0
var cy := 0
var box := 16
var n := 34
var cur := PackedByteArray()
var prev := PackedByteArray()
var mem := PackedByteArray()
var flow := PackedByteArray()      # n*n*4 RGBA8
var heat_tex: ImageTexture = null
var flow_tex: ImageTexture = null
var run_tex: ImageTexture = null
var alt_tex: ImageTexture = null    # R32F: ground height in wu at each corner
var high := false                  # the High quality look (set_high)
var rays := false
var mat: ShaderMaterial = null
var mi: MeshInstance3D = null
var hot := 0.0                     # sum of heats this turn
var any_mem := false
var _hb := PackedByteArray()        # heat_tex's bytes
var _alt_wu := PackedFloat32Array()
var _run := PackedFloat32Array()    # n*n*4, run_tex's floats
var _head := PackedVector2Array()   # the eased direction, world xz
var _chan := PackedFloat32Array()   # the eased channel, 0..1
var _down := PackedInt32Array()     # the cell each one drains into, -1 = none
var _age := PackedInt32Array()      # turns each cell has been hot
var _out := PackedInt32Array()      # turns since each cell's fire went out
var _still := 0                     # turns in a row with nothing hot
var _turns := 0
static var _made := 0
static var _live: Array[WeakRef] = []


func _init(parent: Node3D, vx: int, vy: int, half := 16) -> void:
	cx = vx
	cy = vy
	box = half
	n = 2 * box + 2
	cur.resize(n * n)
	prev.resize(n * n)
	mem.resize(n * n)
	flow.resize(n * n * 4)
	_hb.resize(n * n * 4)
	_alt_wu.resize(n * n)
	_run.resize(n * n * 4)
	_head.resize(n * n)
	_chan.resize(n * n)
	_down.resize(n * n)
	_age.resize(n * n)
	_out.resize(n * n)
	for k in range(n * n):
		flow[4 * k] = 128
		flow[4 * k + 1] = 128
		_hb[4 * k + 3] = 255
	mat = FireKit.material("lava_flow")
	mat.set_shader_parameter("n_cells", float(n))
	# Newer lava is always drawn over older, and both under smoke and flames. Left to
	# the distance sort, a black field took over a molten one as the camera turned.
	mat.render_priority = -40 + _made % 32
	_made += 1
	_live.append(weakref(self))
	_upload()
	mat.set_shader_parameter("heat_tex", heat_tex)
	mat.set_shader_parameter("flow_tex", flow_tex)
	mat.set_shader_parameter("alt_tex", alt_tex)
	mat.set_shader_parameter("run_tex", run_tex)
	mat.set_shader_parameter("crust_tex", FireKit.surface("lava_crust"))
	mat.set_shader_parameter("lift", LIFT)
	if parent != null:
		mi = MeshInstance3D.new()
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# The shader drops every vertex with the curvature (and lifts it by the
		# heat), so the culler's undropped AABB must be widened (CLAUDE.md).
		mi.extra_cull_margin = 80.0
		parent.add_child(mi)


# The High quality look's lit surface, and its finer mesh. Live: only the shader
# and the mesh change, the lava stays where it is.
func set_high(on: bool, traced: bool) -> void:
	if on == high and traced == rays:
		return
	high = on
	rays = traced
	mat.shader = FireKit.lit_shader("lava_flow", traced) if on else FireKit.shader("lava_flow")
	if mi != null and mi.mesh != null:
		mi.mesh = _build_mesh()


# The drawn heat at a point: never above this turn's, growing from last turn's.
static func front_heat(p: float, c: float, f: float) -> float:
	return minf(lerpf(p, c, clampf(f, 0.0, 1.0)), c)


# The cooled skin's strength `out` turns after the fire there went out, 255..0.
static func skin_at(out: int) -> int:
	@warning_ignore("integer_division")
	var worn := maxi(out - SKIN_HOLD, 0) / SKIN_WEAR
	return maxi(maxi(255 - out, SKIN_COLD) - worn, 0)


static func heat_of(burn: int) -> int:
	return clampi(int(round(float(burn - BURN_FIRE) * 255.0 / 127.0)), 0, 255) if burn > BURN_FIRE else 0


# One game turn: read the sim, refill the textures. Returns the summed heat
# (0 when nothing burns). Reads the world's arrays directly (wrapped row and
# column indices precomputed): this runs every turn while a volcano is live.
func update_turn(w: PopWorld) -> float:
	_turns += 1
	var x0 := cx - box
	var y0 := cy - box
	var m := n + 2
	var A: PackedInt32Array = w.alt
	var B: PackedByteArray = w.burn
	var cols := PackedInt32Array()
	cols.resize(m)
	var rows := PackedInt32Array()
	rows.resize(m)
	for i in range(m):
		cols[i] = PopWorld.wrapc(x0 - 1 + i)
		rows[i] = PopWorld.wrapc(y0 - 1 + i) * PopWorld.SIZE
	# Altitudes with a one-cell ring, for the 3x3 downhill rule at the edge.
	var alts := PackedInt32Array()
	alts.resize(m * m)
	for j in range(m):
		var r := rows[j]
		for i in range(m):
			alts[j * m + i] = A[r + cols[i]]
	var hs := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	var offs := PackedInt32Array()
	for o in Spells.DOWNHILL_OFFSETS:
		offs.append((o as Vector2i).y * m + (o as Vector2i).x)
	# Nothing has been hot for two turns: the crust lies still. Only its wear and the
	# ground under it are kept up.
	var asleep := _still >= 2
	hot = 0.0
	any_mem = false
	for j in range(n):
		var r := rows[j + 1]
		for i in range(n):
			var k := j * n + i
			var c := (j + 1) * m + i + 1
			_alt_wu[k] = float(alts[c]) * hs
			prev[k] = cur[k]
			var b := int(B[r + cols[i + 1]])
			var h := heat_of(b)
			cur[k] = h
			hot += float(h) / 255.0
			if h > 0:
				if mem[k] < 240:
					_age[k] = 0          # new lava over an old crust
				mem[k] = 255
				_age[k] += 1
				_out[k] = 0
			elif mem[k] > 0:
				_out[k] += 1
				if alts[c] <= 0:
					_out[k] = maxi(_out[k], SKIN_HOLD) + SEA_WEAR - 1
				mem[k] = skin_at(_out[k])
			_hb[4 * k] = h
			_hb[4 * k + 1] = prev[k]
			_hb[4 * k + 2] = mem[k]
			_down[k] = -1
			if mem[k] == 0:
				flow[4 * k] = 128
				flow[4 * k + 1] = 128
				flow[4 * k + 2] = 0
				continue
			any_mem = true
			if asleep and h == 0:
				continue
			# The sim's downhill rule on the altitudes as they stand now: the
			# lowest of the 3x3, the cell itself first, strict <.
			var best := 0x401
			var dir := 0
			for d in range(9):
				var a := alts[c + offs[d]]
				if a < best:
					best = a
					dir = d
			var vx := 0.0
			var vy := 0.0
			var spd := 0.0
			if dir != 0:
				var o2: Vector2i = Spells.DOWNHILL_OFFSETS[dir]
				var dist := 1.0 if dir <= 4 else 1.41421356
				var slope := float(alts[c] - best) / 256.0 / dist
				spd = clampf(sqrt(maxf(slope, 0.0) / FULL_SLOPE), 0.0, 1.0)
				vx = float(o2.x) / dist * spd
				vy = float(o2.y) / dist * spd
				var ti := i + o2.x
				var tj := j + o2.y
				if ti >= 0 and ti < n and tj >= 0 and tj < n:
					_down[k] = tj * n + ti
			flow[4 * k] = clampi(int(round(127.5 + vx * 127.0)), 0, 255)
			flow[4 * k + 1] = clampi(int(round(127.5 + vy * 127.0)), 0, 255)
			flow[4 * k + 2] = int(round(spd * 255.0))
	_still = _still + 1 if hot <= 0.0 else 0
	if not asleep or hot > 0.0:
		_close_holes()
		_channels()
		_crust_over()
		_lay_surface()
		if _still >= 2:
			for k in range(n * n):       # the art stops where it is
				_run[4 * k] = _run[4 * k + 1]
				_run[4 * k + 2] = _run[4 * k + 3]
	_upload()
	if mi != null:
		mi.visible = any_mem
		if mi.mesh == null:
			mi.mesh = _build_mesh()
		seat()
	return hot


# A cell the fire skipped with lava on nearly every side (5 of its 8) gets the
# cooled skin: crust that never opened, rather than a square of bare hillside. It
# is never hot, so no lava shows where the sim has none.
func _close_holes() -> void:
	for j in range(1, n - 1):
		for i in range(1, n - 1):
			var k := j * n + i
			if mem[k] >= 200:
				continue
			var hot8 := 0
			for d in [-n - 1, -n, -n + 1, -1, 1, n - 1, n, n + 1]:
				hot8 += 1 if cur[k + d] > 0 else 0
			if hot8 >= 5:
				mem[k] = mini(mem[k] + 25, 200)
				_out[k] = 255 - mem[k]
				_hb[4 * k + 2] = mem[k]


# What each burning cell carries: itself and all that drains into it, highest
# ground first. The square root of it, so a side stream still shows.
func _channels() -> void:
	var order: Array[int] = []
	for k in range(n * n):
		if cur[k] > 0:
			order.append(k)
	order.sort_custom(func(a: int, b: int) -> bool: return _alt_wu[a] > _alt_wu[b])
	var load := PackedFloat32Array()
	load.resize(n * n)
	for k in order:
		load[k] += 1.0
		var d := _down[k]
		if d >= 0 and cur[d] > 0:
			load[d] += load[k]
	for k in range(n * n):
		if mem[k] == 0:
			_chan[k] = 0.0
			flow[4 * k + 3] = 0
			continue
		_chan[k] = lerpf(_chan[k], sqrt(minf(load[k] / CHANNEL_FULL, 1.0)), CHANNEL_EASE)
		flow[4 * k + 3] = int(round(_chan[k] * 255.0))


# How fresh the lava is at an age (turns) in a channel (0..1): 1 new and yellow,
# 0.5 orange, 0 crusted.
static func fresh_at(age: float, chan: float) -> float:
	var slow := lerpf(1.0, CHANNEL_OPEN, chan)
	return 1.0 - 0.5 * smoothstep(0.2 * YELLOW_TURNS * slow, YELLOW_TURNS * slow, age) \
		- 0.5 * smoothstep(YELLOW_TURNS * slow, (YELLOW_TURNS + CRUST_TURNS) * slow, age)


func _crust_over() -> void:
	for k in range(n * n):
		if cur[k] == 0 and mem[k] == 0:
			_age[k] = 0
		_hb[4 * k + 3] = int(round(255.0 * fresh_at(float(_age[k]), _chan[k])))


# Turn and slide the art at every corner the lava has reached (run_tex).
func _lay_surface() -> void:
	for j in range(n):
		for i in range(n):
			var k := j * n + i
			if mem[k] == 0:
				_head[k] = Vector2.ZERO
				continue
			var want := Vector2.ZERO
			for b in range(maxi(j - 1, 0), mini(j + 2, n)):
				for a in range(maxi(i - 1, 0), mini(i + 2, n)):
					var q := 4 * (b * n + a)
					want += Vector2(float(int(flow[q]) - 128), -float(int(flow[q + 1]) - 128)) \
						* (2.0 if a == i and b == j else 1.0)
			want /= 1270.0
			var fresh := _head[k] == Vector2.ZERO
			var was := _run[4 * k + 1]
			if fresh:
				# Flat ground says nothing: lie away from the vent.
				_head[k] = want if want.length() > 0.02 else Vector2(float(i - box) + 0.01, -float(j - box)) * 0.001
			elif want.length() > 0.02:
				_head[k] = _head[k].lerp(want, TURN_EASE)
			var now := _head[k].angle()
			_run[4 * k] = now if fresh else was
			_run[4 * k + 1] = now if fresh else was + angle_difference(was, now)
			var gone := _run[4 * k + 3]
			_run[4 * k + 2] = gone
			_run[4 * k + 3] = gone + (SLIDE_MIN + SLIDE * float(flow[4 * k + 2]) / 255.0) \
				* smoothstep(0.04, 0.5, float(cur[k]) / 255.0)


func _upload() -> void:
	var hi := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, _hb)
	var fi := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, flow)
	var ri := Image.create_from_data(n, n, false, Image.FORMAT_RGBAF, _run.to_byte_array())
	var ai := Image.create_from_data(n, n, false, Image.FORMAT_RF, _alt_wu.to_byte_array())
	if heat_tex == null:
		heat_tex = ImageTexture.create_from_image(hi)
		flow_tex = ImageTexture.create_from_image(fi)
		run_tex = ImageTexture.create_from_image(ri)
		alt_tex = ImageTexture.create_from_image(ai)
	else:
		heat_tex.update(hi)
		flow_tex.update(fi)
		run_tex.update(ri)
		alt_tex.update(ai)


# Per drawn frame: the turn fraction (the lava's only clock) and the curvature frame.
func set_frame(frac: float, terrain_mat: Material, glow := 1.0) -> void:
	if terrain_mat != null:
		FireKit.copy_curve(terrain_mat, mat)
	seat()
	mat.set_shader_parameter("turn_frac", clampf(frac, 0.0, 1.0))
	mat.set_shader_parameter("glow", glow)


# The camera has moved since the fields' own frame (FireKit.recurve).
static func seat_all() -> void:
	for i in range(_live.size() - 1, -1, -1):
		var f = _live[i].get_ref()
		if f == null:
			_live.remove_at(i)
		else:
			f.seat()


# Stand the mesh where the region is in the drawn world NOW. The world is rebased
# about the camera's focus every frame (GlobeMesh.origin), and jumps by its whole
# width as the focus crosses the grid's edge; a mesh in fixed world coordinates would
# be left behind. Every drawn frame, paused too.
func seat() -> void:
	if mi != null and is_instance_valid(mi):
		mi.position = FireKit.flat_raw_cell(float(cx), float(cy), 0.0)


# One fixed grid over the whole region, about its own middle (seat), built once: its
# heights come from alt_tex in the vertex shader, and the fragment shader discards
# every texel nothing has lit — so no rebuild per turn.
func _build_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	var sub := SUB_HIGH if high else SUB
	var g := (n - 1) * sub + 1
	for j in range(g):
		for i in range(g):
			var fx := float(i) / float(sub)
			var fy := float(j) / float(sub)
			verts.append(Vector3(fx - float(box), 0.0, float(box) - fy))
			uvs.append(Vector2(fx, fy))
	for j in range(g - 1):
		for i in range(g - 1):
			var a := j * g + i
			var b := a + 1
			var c := a + g
			var d := c + 1
			idx.append_array(PackedInt32Array([a, c, b, b, c, d]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return am
