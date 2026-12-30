extends "res://render/BlastVfx.gd"
#
# THE LOOK OF SHOCKWAVE (OURS; the Ascension custom spell, sim/ShockwaveSpell.gd).
#
# RENDER ONLY. The sim decides who is pushed and when (the slam turn); this reads
# that record and draws over it. One node per cast, built on the slam turn and
# advanced by Main (Main._shock_fx). Everything is a handful of draw calls:
#
#   * a RING rolling out along the ground to the push radius (BlastVfx's
#     blast_ring, seated on the terrain, in dust tan),
#   * the CRACKS and flash where the staff hits (shockwave_crack.gdshader, one
#     horizontal quad at her feet),
#   * the DUST that rolls out ahead of the wave and the DEBRIS the strike kicks
#     up (shockwave_dust.gdshader, one MultiMesh each, positions in the vertex
#     shader, so the cloud's front IS the push radius at the ring's own timing),
#   * a small warm flash star at the point of impact.
#
# Her wind-up lift (LIFT_HEIGHT) is applied by Main through the lift path shared
# with Sacrifice (Main._sac_set_lift). The screen shake and the sound are Main's.

const ShockwaveSpell = preload("res://sim/ShockwaveSpell.gd")

# --- OUR LOOK CONSTANTS (wu: 1 wu = 1 cell) -------------------------------------
const LIFT_HEIGHT := 0.55       # how high she rises in the wind-up: about a third of a body (Sacrifice 1.1)
const LIFT_BOB := 0.03          # her hover's bob, amplitude
const RING_S := 0.6             # the ground ring's run to the push radius
const RUN_S := 0.6              # the dust front's run to it (the ring's own ease)
const DUST_S := 1.7            # the dust's life
const DUST_PUFFS := 64          # in total, the heading fan below
const DUST_SIZE := 1.5          # a puff's base size, wu
const DEBRIS := 48              # chunks
const DEBRIS_S := 1.6
const DEBRIS_SIZE := 0.085
const CRACK_S := 1.4            # the cracks' life
const CRACK_QUAD := 4.6         # the crack quad's side, wu
const CRACK_LIFT := 0.12        # it sits this far above the ground
const FLASH_S := 0.28
const FLASH_SIZE := 3.4
const FLASH_AMOUNT := 1.1
const END_S := 2.2              # the whole effect is gone by this long after the slam

const COL_RING := Color(0.78, 0.60, 0.36)

var _ground := Vector3.ZERO     # the node's world position (her feet's ground)
var _slam_at := -1.0
var _radius := 5.5
var _crack: MeshInstance3D = null
var _crack_mat: ShaderMaterial = null
var _dust: MultiMeshInstance3D = null
var _dust_mat: ShaderMaterial = null
var _debris: MultiMeshInstance3D = null
var _debris_mat: ShaderMaterial = null
var _flash: MeshInstance3D = null
var _flash_mat: ShaderMaterial = null


static func make() -> Node3D:
	return new()


# FIRST-USE COST (BlastVfx.prewarm's reason): a new pipeline compiles on its first
# draw and until then Godot skips the object. Main calls this once per
# Ascension-rules level: the whole effect is built far down the view axis where it
# is sub-pixel, drawn for a few frames and freed.
static func prewarm_shockwave(parent: Node, at: Vector3) -> void:
	var n: Node3D = new()
	n.set("warm_at", at)
	parent.add_child(n)
	n.call("slam", null, at, 1.0, 0.0, 0.0)
	hush_particles(n)
	var tm := parent.get_tree().create_timer(0.7)
	tm.timeout.connect(func():
		if is_instance_valid(n):
			n.queue_free())


# The slam. `world` for the ring's seating; (fx, fy) HER fractional grid point
# ((px - 256) / 512, the engine point in cell units); `radius` the push radius in
# cells (== wu). The node is placed at her ground and the pieces hang off it.
func slam(world: PopWorld, at: Vector3, radius: float, fx: float, fy: float) -> void:
	_slam_at = age
	_radius = radius
	var warm := warm_at != Vector3.INF
	_ground = at if warm or world == null else GlobeMesh.cell_pos_f(world, fx, fy)
	position = _ground
	if not warm:
		# OURS: a warm flash at her feet over the push radius, and a heavy kick.
		VfxLights.add(fx, fy, Color(1.0, 0.72, 0.38), radius + 2.5, 2.2, 0.03, 0.1, 0.8,
			1.2, 0.2)
		CameraImpulse.kick_at(0.6, fx, fy)
	total = END_S + 0.05
	_rng.seed = 0x5b0c4 + int(fx * 13.0) + int(fy * 7.0)
	# the ring, in dust tan
	_add_ring_f(world, fx, fy, radius, false, RING_S)
	if not _items.is_empty():
		var it: Dictionary = _items[-1]
		(it["mat"] as ShaderMaterial).set_shader_parameter("c_ring", COL_RING)
	_add_refract(world, fx, fy, radius, RING_S + 0.1, 1.3)
	# the cracks and the ground flash: one horizontal quad
	var cq := QuadMesh.new()
	cq.size = Vector2(CRACK_QUAD, CRACK_QUAD)
	cq.orientation = PlaneMesh.FACE_Y
	_crack_mat = _material("shockwave_crack", false)
	_crack = MeshInstance3D.new()
	_crack.mesh = cq
	_crack.material_override = _crack_mat
	_crack.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_crack.extra_cull_margin = 40.0
	_crack.position = Vector3(0, CRACK_LIFT, 0)
	add_child(_crack)
	# the warm flash star at the strike
	_flash_mat = _material("sacrifice_glow", false)
	_flash_mat.set_shader_parameter("rays", 10.0)
	_flash_mat.set_shader_parameter("amount", FLASH_AMOUNT)
	_flash_mat.set_shader_parameter("core", 1.0)
	_flash_mat.set_shader_parameter("col", Color(1.0, 0.72, 0.30))
	_flash_mat.set_shader_parameter("col_ray", Color(1.0, 0.88, 0.55))
	_flash = _billboard(_flash_mat, FLASH_SIZE)
	_flash.position = Vector3(0, 0.45, 0)
	# the dust and the debris
	_dust_mat = _material("shockwave_dust", false)
	_dust_mat.set_shader_parameter("reach", radius)
	_dust_mat.set_shader_parameter("run_s", RUN_S)
	_dust_mat.set_shader_parameter("life_s", DUST_S)
	_dust_mat.set_shader_parameter("size", DUST_SIZE)
	_dust_mat.set_shader_parameter("mode", 0.0)
	_dust = _cloud(world, fx, fy, radius, DUST_PUFFS, _dust_mat, 0.62)
	_debris_mat = _material("shockwave_dust", false)
	_debris_mat.set_shader_parameter("reach", radius)
	_debris_mat.set_shader_parameter("life_s", DEBRIS_S)
	_debris_mat.set_shader_parameter("size", DEBRIS_SIZE)
	_debris_mat.set_shader_parameter("mode", 1.0)
	_debris_mat.set_shader_parameter("col", Color(0.30, 0.22, 0.14))
	_debris = _cloud(world, fx, fy, radius, DEBRIS, _debris_mat, 0.3)
	_apply_items()
	advance(0.0)


# One MultiMesh of quads fanned round the circle. Each carries its heading, two
# jitters and the ground height (local to the node) at `at_frac` of the radius
# along that heading, which the shader keeps for the puff's whole run.
func _cloud(world: PopWorld, fx: float, fy: float, radius: float, n: int,
		mat: ShaderMaterial, at_frac: float) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _quad_mesh()
	mm.instance_count = n
	var warm := warm_at != Vector3.INF or world == null
	for i in range(n):
		var head := TAU * (float(i) + _rng.randf() * 0.8) / float(n)
		var gh := 0.0
		if not warm:
			var gx := fx + cos(head) * radius * at_frac
			var gy := fy + sin(head) * radius * at_frac
			var h := GlobeMesh.alt_bilinear(world, gx, gy) / float(PopWorld.MAX_ALT) \
				* GlobeMesh.height_wu()
			gh = GlobeMesh.flat_pos(gx, gy, h).y - _ground.y
		mm.set_instance_transform(i, Transform3D.IDENTITY)
		mm.set_instance_custom_data(i, Color(head, _rng.randf(), _rng.randf(), gh))
	mm.custom_aabb = AABB(Vector3(-40, -40, -40), Vector3(80, 80, 80))
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 60.0
	add_child(mi)
	return mi


func advance(dt: float) -> bool:
	if not is_instance_valid(self):
		return false
	if _slam_at < 0.0:
		return true
	age += dt
	var t := age - _slam_at
	if t < 0.0:
		t = 0.0
	_apply_items()
	if _crack_mat != null:
		_crack_mat.set_shader_parameter("prog", clampf(t / CRACK_S, 0.0, 1.0))
		_crack.visible = t < CRACK_S
	if _dust_mat != null:
		_dust_mat.set_shader_parameter("t", t)
		_dust.visible = t < DUST_S
		_debris_mat.set_shader_parameter("t", t)
		_debris.visible = t < DEBRIS_S
	if _flash_mat != null:
		var ft := clampf(t / FLASH_S, 0.0, 1.0)
		_flash_mat.set_shader_parameter("amount", FLASH_AMOUNT * (1.0 - ft) * (1.0 - ft))
		_flash_mat.set_shader_parameter("spin", t * 0.8)
		_flash.scale = Vector3.ONE * FLASH_SIZE * (0.5 + 0.9 * sqrt(ft))
		_flash.visible = ft < 1.0
	if t >= END_S:
		queue_free()
		return false
	return true
