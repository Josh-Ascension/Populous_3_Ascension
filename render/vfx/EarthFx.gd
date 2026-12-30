extends "res://render/BlastVfx.gd"
#
# THE ASCENSION LOOK OF THE EARTH SPELLS (OURS) — the shared base. One node per
# live sim effect (Earthquake, Erosion, Flatten, Land Bridge: sim/Spells.gd; Swamp:
# sim/PersonSpells.gd). render/vfx/EarthVfx.gd makes them, hands each the effect's
# dictionary, and calls turn_update() once per GAME TURN and on_frame() when the
# camera frame moves. Nothing runs per drawn frame: shaders animate on TIME and
# particles on the GPU.
#
# RENDER ONLY. The effect dictionary is READ, never written; every altitude, rift,
# dust turn and swallow is the sim's.
#
# Two kinds of piece:
#   * PINS — billboards and particle emitters standing at a grid point plus a
#     lift. Their world position is GlobeMesh.cell_pos_f (curvature drop included)
#     re-taken whenever the camera frame moves or the ground under them moves.
#   * GROUND PATCHES — a grid mesh on the cell corners at the terrain's altitudes,
#     drawn with render/vfx/earth_ground.gdshader, which does the curvature drop
#     per vertex. Rebuilt (cheap: one vertex per corner) on turns the ground moved.
#
# The root node stays at the world origin; every child carries its own position.

const SimSmoke = preload("res://render/vfx/SimSmoke.gd")
const GROUND_SHADER := "res://render/vfx/earth_ground.gdshader"
const TURN_S := 1.0 / 12.0           # one game turn (Main.REINC_TURN_S)
const CURVE_KEYS := ["curve_k", "curve_focus", "curve_right_w", "curve_fwd_w",
		"curve_sinp", "curve_cosp"]

static var _ground_shader: Shader = null

var world: PopWorld = null
var eff: Dictionary = {}             # the sim's effect (read only)
var ax := 0.0                        # anchor grid point (the cast cell)
var ay := 0.0
var ended := false                   # the sim effect is gone; fading out
var tail := 0.0                      # seconds since it ended
var tail_len := 2.0                  # how long the fade-out lasts
var prewarm_at := Vector3.INF        # prewarm build: everything at this point
var _pins: Array = []                # {node, fx, fy, lift}
var _patches: Array = []             # {mi, mat, x0, y0, x1, y1}
var _emitters: Array = []            # GPUParticles3D to stop when the effect ends


static func ground_shader() -> Shader:
	if _ground_shader == null:
		_ground_shader = load(GROUND_SHADER)
	return _ground_shader


func setup(w: PopWorld, e: Dictionary, v: String) -> void:
	world = w
	eff = e
	variant = v
	ax = float(int(e.get("cx", 0)))
	ay = float(int(e.get("cy", 0)))
	_rng.seed = int(ax) * 131 + int(ay) * 7 + 3
	_build()
	reseat()


# Subclasses: make the pieces.
func _build() -> void:
	pass


# Subclasses: one game turn. Return false when the node is finished.
func turn_update() -> bool:
	return _tail_step()


# The sim effect has gone: stop emitting and fade the patches over tail_len.
func end() -> void:
	if ended:
		return
	ended = true
	for g in _patches:
		var f = (g["mat"] as ShaderMaterial).get_shader_parameter("fade")
		g["fade"] = float(f) if f != null else 1.0
	for p in _emitters:
		if is_instance_valid(p):
			(p as GPUParticles3D).emitting = false


func _tail_step() -> bool:
	if not ended:
		return true
	tail += TURN_S
	var f := clampf(1.0 - tail / tail_len, 0.0, 1.0)
	for g in _patches:
		_set_fade(g, f)
	return tail < tail_len + 1.5          # particles already in the air finish


func _set_fade(g: Dictionary, f: float) -> void:
	(g["mat"] as ShaderMaterial).set_shader_parameter("fade", f * float(g.get("fade", 1.0)))


# --- pins --------------------------------------------------------------------

func pin(node: Node3D, fx: float, fy: float, lift: float) -> Node3D:
	if node.get_parent() == null:
		add_child(node)
	_pins.append({"node": node, "fx": fx, "fy": fy, "lift": lift})
	return node


func emitter(p: GPUParticles3D, fx: float, fy: float, lift: float) -> GPUParticles3D:
	pin(p, fx, fy, lift)
	p.visibility_aabb = AABB(Vector3(-16, -8, -16), Vector3(32, 24, 32))
	_emitters.append(p)
	return p


# BlastVfx's particle node, with two changes for ground-hugging effects: the
# colour ramps here are written as sRGB (as the art is), and soft quads fade
# where they meet the ground instead of cutting a hard line through it.
func _particles(amount: int, life: float, one_shot: bool, pm: ParticleProcessMaterial,
		size: float, hard: bool, additive: bool, tint_ramp := true) -> GPUParticles3D:
	var p := super(amount, life, one_shot, pm, size, hard, additive, tint_ramp)
	var m: StandardMaterial3D = (p.draw_pass_1 as QuadMesh).material
	m.vertex_color_is_srgb = true
	if not hard:
		m.proximity_fade_enabled = true
		m.proximity_fade_distance = minf(size * 0.5, 0.6)
	return p


# A soft particle cloud: dust, mist, smoke (alpha blended, slow).
func cloud(amount: int, life: float, pm: ParticleProcessMaterial, size: float) -> GPUParticles3D:
	var p := _particles(amount, life, false, pm, size, false, false)
	p.explosiveness = 0.0
	return p


# A process material for the common case.
static func pmat(shape: int, extents: Vector3, dir: Vector3, spread: float,
		v0: float, v1: float, grav: Vector3, s0: float, s1: float) -> ParticleProcessMaterial:
	var m := ParticleProcessMaterial.new()
	m.emission_shape = shape
	if shape == ParticleProcessMaterial.EMISSION_SHAPE_BOX:
		m.emission_box_extents = extents
	elif shape == ParticleProcessMaterial.EMISSION_SHAPE_SPHERE:
		m.emission_sphere_radius = extents.x
	m.direction = dir
	m.spread = spread
	m.initial_velocity_min = v0
	m.initial_velocity_max = v1
	m.gravity = grav
	m.scale_min = s0
	m.scale_max = s1
	return m


static func grow_curve(a: float, b: float) -> CurveTexture:
	var c := Curve.new()
	c.add_point(Vector2(0, a))
	c.add_point(Vector2(1, b))
	var t := CurveTexture.new()
	t.curve = c
	return t


func reseat() -> void:
	if world == null:
		return
	for d in _pins:
		var nv = d["node"]          # untyped: a typed assign of a freed node is itself the error
		if not is_instance_valid(nv):
			continue
		var n: Node3D = nv
		if prewarm_at != Vector3.INF:
			n.position = prewarm_at
			continue
		n.position = GlobeMesh.cell_pos_f(world, float(d["fx"]), float(d["fy"])) \
				+ Vector3.UP * float(d["lift"])
	for g in _patches:
		var mi: MeshInstance3D = g["mi"]
		if prewarm_at != Vector3.INF:
			mi.position = prewarm_at
			mi.scale = Vector3.ONE * 0.01
		elif GlobeMesh.flat:
			# The patch's verts are altitude points (integer offsets), so it
			# rides in the terrain's frame, CELL_SHIFT behind the thing grid.
			mi.position = GlobeMesh.flat_pos(ax - GlobeMesh.CELL_SHIFT,
				ay - GlobeMesh.CELL_SHIFT, 0.0)


func on_frame(src: ShaderMaterial) -> void:
	if src != null:
		for g in _patches:
			var m: ShaderMaterial = g["mat"]
			for k in CURVE_KEYS:
				var v = src.get_shader_parameter(k)
				if v != null:
					m.set_shader_parameter(k, v)
	reseat()


# --- ground patches -------------------------------------------------------------

# Which grid a patch's UV (the shader's offset from the anchor, in cells) counts
# in. A patch's verts are ALTITUDE POINTS, drawn CELL_SHIFT behind the grid that
# people and pins stand on. An effect that reshapes the ground (quake, erosion,
# flatten, bridge) moves altitude points, so its pattern stays on them: false. One
# centred on a cell things stand in (the rite's ring, the swamp's pool) sets this
# before ground_patch, or its ground half lands half a cell off its own lights.
#
# Such a patch also lies ON the ground: things stand in the middle of it, and the
# shader's default pull toward the eye (0.30 cells, for a whole-cell mesh over a
# terrain drawn in half cells) painted it over the foot of a rising stone. It is
# built on the terrain's own half cells instead (_half_cells), and SEAT_PULL only
# breaks the tie with the ground it matches.
var on_thing_grid := false
const SEAT_PULL := 0.03


# A patch over the grid points [x0..x1] x [y0..y1], offsets from the anchor.
func ground_patch(kind: int, x0: int, y0: int, x1: int, y1: int) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = ground_shader()
	mat.set_shader_parameter("kind", kind)
	if on_thing_grid:
		mat.set_shader_parameter("depth_pull", SEAT_PULL)
	mat.set_shader_parameter("seed", float(int(ax) * 3 + int(ay) * 5 % 17))
	var mi := MeshInstance3D.new()
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	add_child(mi)
	var g := {"mi": mi, "mat": mat, "x0": x0, "y0": y0, "x1": x1, "y1": y1}
	_patches.append(g)
	if not GlobeMesh.flat:
		mi.visible = false
		return mat
	_mesh_patch(g)
	return mat


func rebuild_patches() -> void:
	if not GlobeMesh.flat or prewarm_at != Vector3.INF:
		return
	for g in _patches:
		_mesh_patch(g)


func _mesh_patch(g: Dictionary) -> void:
	var x0: int = g["x0"]
	var y0: int = g["y0"]
	var x1: int = g["x1"]
	var y1: int = g["y1"]
	var sh := GlobeMesh.terrain_shift() if on_thing_grid else 0.0
	var nx := x1 - x0 + 1
	var ny := y1 - y0 + 1
	var hw := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	var alt: PackedInt32Array = world.alt
	var cx := int(ax)
	var cy := int(ay)
	var a := PackedInt32Array()
	a.resize((nx + 2) * (ny + 2))
	for j in range(ny + 2):
		var gy := PopWorld.wrapc(cy + y0 - 1 + j)
		for i in range(nx + 2):
			a[j * (nx + 2) + i] = alt[PopWorld.wrapc(cx + x0 - 1 + i) + gy * PopWorld.SIZE]
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var cols := PackedColorArray()
	verts.resize(nx * ny)
	uvs.resize(nx * ny)
	uv2.resize(nx * ny)
	cols.resize(nx * ny)
	for j in range(ny):
		for i in range(nx):
			var k := (j + 1) * (nx + 2) + (i + 1)
			var h := float(a[k])
			var dx := x0 + i
			var dy := y0 + j
			var vi := j * nx + i
			verts[vi] = Vector3(float(dx), h * hw, -float(dy))
			uvs[vi] = Vector2(float(dx) - sh, float(dy) - sh)
			# Downhill, alt units / cell / 1024 (central difference).
			uv2[vi] = Vector2(float(a[k - 1] - a[k + 1]), float(a[k - nx - 2] - a[k + nx + 2])) \
					/ 2048.0
			cols[vi] = Color(1, 1, 1, 1.0 if h > 0.0 else 0.0)
	if on_thing_grid:
		verts = _half_cells(verts, nx, ny)
		uvs = _half_cells(uvs, nx, ny)
		uv2 = _half_cells(uv2, nx, ny)
		cols = _half_cells(cols, nx, ny)
		nx = nx * 2 - 1
		ny = ny * 2 - 1
	var idx := PackedInt32Array()
	for j in range(ny - 1):
		for i in range(nx - 1):
			var p := j * nx + i
			idx.append_array(PackedInt32Array([p, p + 1, p + nx, p + 1, p + nx + 1, p + nx]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	(g["mi"] as MeshInstance3D).mesh = mesh


# A per-vertex array of an nx x ny grid, bilinear at every half cell: the points
# the terrain mesh is drawn on (GlobeMesh.SUBDIV 2, same diagonal).
static func _half_cells(src, nx: int, ny: int):
	var out = src.duplicate()
	var fx := nx * 2 - 1
	out.resize(fx * (ny * 2 - 1))
	for j in range(ny * 2 - 1):
		var r0 := (j >> 1) * nx
		var r1 := ((j + 1) >> 1) * nx
		for i in range(fx):
			var c0 := i >> 1
			var c1 := (i + 1) >> 1
			out[j * fx + i] = (src[r0 + c0] + src[r0 + c1] + src[r1 + c0] + src[r1 + c1]) * 0.25
	return out


# --- shared earth pieces ----------------------------------------------------------

const SOIL := Color(0.40, 0.29, 0.18)
const DUST := Color(0.70, 0.61, 0.48)


# Rolling ground dust over a box of `ext` cells half-size: soft, slow, rising a little.
func dust_cloud(amount: int, ext: Vector2, life: float, size: float, alpha: float,
		col := DUST) -> GPUParticles3D:
	var m := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX, Vector3(ext.x, 0.15, ext.y),
			Vector3(0, 1, 0), 70.0, 0.15, 0.6, Vector3(0, 0.12, 0), 0.7, 1.3)
	m.damping_min = 0.5
	m.damping_max = 1.0
	m.scale_curve = grow_curve(0.45, 1.35)
	var sim := SimSmoke.on
	m.color_ramp = _ramp([Color(col, 0.0), Color(col, minf(alpha * (1.5 if sim else 1.0), 0.7)),
			Color(col.lightened(0.1), 0.0)], [0.0, 0.25, 1.0])
	if sim:                        # fewer, bigger, each a simulated billow
		return dust(maxi(4, amount * 2 / 5), life, m, size * 3.0)
	return cloud(amount, life, m, size)


# The simulated kind (SimSmoke.dust), a child of this effect like every cloud here.
func dust(amount: int, life: float, pm: ParticleProcessMaterial, size: float) -> GPUParticles3D:
	return SimSmoke.dust(self, amount, life, pm, size)


# Soil crumbs and pebbles: small hard dots thrown up and falling back (the
# ground hides them as they drop through it).
func crumbs(amount: int, ext: Vector2, life: float, v0: float, v1: float,
		size := 0.07) -> GPUParticles3D:
	var m := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX, Vector3(ext.x, 0.05, ext.y),
			Vector3(0, 1, 0), 35.0, v0, v1, Vector3(0, -9.0, 0), 0.6, 1.4)
	m.color_ramp = _ramp([SOIL.lightened(0.15), SOIL, SOIL.darkened(0.35), Color(0.33, 0.31, 0.28)],
			[0.0, 0.4, 0.7, 1.0])
	var p := _particles(amount, life, false, m, size, true, false)
	p.explosiveness = 0.0
	return p
