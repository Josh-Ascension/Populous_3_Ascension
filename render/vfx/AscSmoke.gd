extends RefCounted
#
# OURS: THE ASCENSION SMOKES. Draw-only; the simulation never sees any of it.
#
#   * CHIMNEY smoke (Settings.chimney_smoke = "ascension", drawn by
#     render/BuildingSmoke.gd): billows of simulated smoke out of an occupied
#     hut's chimney. One static mesh of PUFFS quads shared by every hut, one
#     shared ShaderMaterial (asc_chimney_smoke.gdshader animates every puff on
#     the GPU), and per hut only two INSTANCE uniforms - its density and seed.
#     So a smoking hut costs one draw and no per-frame script, however many
#     huts the level holds.
#   * RUIN smoke (Settings.ruin_smoke = "ascension", drawn by
#     render/SmokeColumnView.gd): the dark billowing column over a burnt-out
#     building or a spent flame - the SAME billow the Blaze burning-building
#     look draws (FireKit.billow on fire_smoke.gdshader with BuildingFireVfx's
#     colour, drift and size), so the fire's own smoke and the ruin's read as
#     one continuous fire. Its strength follows the sim entry's scale and life.

const FireKit = preload("res://render/vfx/FireKit.gd")
const SimSmoke = preload("res://render/vfx/SimSmoke.gd")
const BuildingFireVfx = preload("res://render/vfx/BuildingFireVfx.gd")

const PUFFS := 16
const CHIMNEY_SHADER := "res://render/vfx/asc_chimney_smoke.gdshader"
# The plume moves its vertices on the GPU: cover how far it can rise and drift
# (life 6.5 s x rise 0.55 ~ 3.6 up, the wind ~2.4 across, puffs ~1 wide).
const CHIMNEY_AABB := AABB(Vector3(-3.5, -0.5, -3.5), Vector3(7.0, 6.0, 7.0))

static var _mesh: ArrayMesh = null
static var _mat: ShaderMaterial = null


# A hut's smoke strength from its headcount: none when empty (the faithful
# trigger, 0x40c599), a thin wisp for one, a steady trail for a full house.
static func chimney_density(occupants: int, capacity: int) -> float:
	if occupants <= 0:
		return 0.0
	if capacity <= 0:
		return 1.0
	return clampf(0.3 + 0.7 * float(occupants) / float(capacity), 0.3, 1.0)


# PUFFS camera-facing quads, corner in VERTEX.xy, phase/seeds in COLOR (the
# shader's header has the layout). Puff k's phase is k / PUFFS, and its rank
# (COLOR.a) is the same number, so a density d draws the puffs whose phase is
# below d: a contiguous run of puffs followed by a gap - intermittent smoke for
# a part-filled hut, a steady trail at d = 1.
static func chimney_mesh() -> ArrayMesh:
	if _mesh != null:
		return _mesh
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var col := PackedColorArray()
	var idx := PackedInt32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 90210
	for k in range(PUFFS):
		var ph := float(k) / float(PUFFS)
		var c := Color(ph, rng.randf(), rng.randf(), ph)
		var base := v.size()
		for corner in [Vector2(-0.5, -0.5), Vector2(0.5, -0.5), Vector2(0.5, 0.5), Vector2(-0.5, 0.5)]:
			v.append(Vector3(corner.x, corner.y, 0.0))
			uv.append(Vector2(corner.x + 0.5, 0.5 - corner.y))
			col.append(c)
		idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_COLOR] = col
	arr[Mesh.ARRAY_INDEX] = idx
	_mesh = ArrayMesh.new()
	_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return _mesh


static func chimney_material() -> ShaderMaterial:
	if _mat != null:
		return _mat
	_mat = ShaderMaterial.new()
	_mat.shader = load(CHIMNEY_SHADER)
	_mat.set_shader_parameter("sheet", SimSmoke._burst_sheet())
	return _mat


# One hut's plume node: the shared mesh and material, its own instance uniforms.
static func make_chimney(seed: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = chimney_mesh()
	mi.material_override = chimney_material()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = CHIMNEY_AABB
	mi.set_instance_shader_parameter(&"seed", seed)
	mi.set_instance_shader_parameter(&"density", 0.0)
	return mi


# --- the ruin --------------------------------------------------------------------

# How hard a ruin column smokes, 0..1, from the sim entry: its scale (grows to
# 1:1 over its first 15 turns and shrinks to nothing over its last 16 -
# sim/SmokeColumn.gd) times a slow thinning over its life (`life0` is the life
# the entry had when this view first saw it), so a long-burning ruin smoulders
# down rather than cutting off.
static func ruin_strength(scale_frac: float, life: int, life0: int) -> float:
	if life <= 0 or scale_frac <= 0.0:
		return 0.0
	var lf := clampf(float(life) / float(maxi(life0, 1)), 0.0, 1.0)
	return clampf(scale_frac, 0.0, 1.0) * (0.5 + 0.5 * lf)


# The Blaze's smoke billow, parented to `parent`: BuildingFireVfx's puff count,
# lifetime, size, rise and wind drift exactly, so the column carries on where
# the burning building's smoke left off. Two changes, both because nothing is
# burning any more: it is drawn by fire_smoke_soft (the darker, depth-faded
# sibling shader the Ascension Firestorm uses, so it reads as a heavy ruin
# column rather than pale haze and melts into the ground it rises from) a
# little more opaque, and the fire's orange under-light is down to a smoulder.
const RUIN_COLOUR := Color(0.07, 0.065, 0.06, 0.85)   # near-black soot (2026-11-20: darker, denser)
const RUIN_WARM := 0.12
const RUIN_PUFFS := 28          # the Blaze billow has 12; a ruin column reads denser


# The same column from the smoke simulation (Settings.fire_smoke = "volume").
static func make_ruin_column(parent: Node3D) -> MeshInstance3D:
	return SimSmoke.make(parent, {"height": 4.6, "r0": 0.75, "r1": 1.7, "solid": 11.0, "warm": 0.05,
		"c_smoke": Color(0.33, 0.31, 0.30), "c_shade": Color(0.07, 0.065, 0.065)})


static func make_ruin(parent: Node3D) -> GPUParticles3D:
	var sk := FireKit.billow(parent, RUIN_PUFFS, 6.0,
			FireKit.smoke_pm(Vector3(0.5, 0.15, 0.5), 1.4, 12.0,
				RUIN_COLOUR, Vector3(0.3, 0.08, -0.18)), 2.1, RUIN_WARM, "fire_smoke_soft")
	sk.position = Vector3(0, 0.4, 0)      # the Blaze's rubble height
	return sk
