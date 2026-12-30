extends Node3D
#
# THE ASCENSION LOOK OF A BURNING BUILDING (OURS). Settings.building_fire_vfx:
#   "flames"  the fire as a mass of noise-drawn flame tongues
#             (fire_tongue.gdshader) standing on the building's own surface,
#             which CLIMB from the base to the roof as the fire grows, embers
#             rising off it, and the fire's light on the walls (an overlay,
#             fire_wall.gdshader) and on the ground round it (fire_glow).
#   "blaze"   flames (calmer: see BLAZE_*), plus a thin smoke column and charring
#             that creeps up the walls, with glowing cracks while it burns.
# "original" draws nothing here: the decoded obj012 fire panels show.
#
# RENDER ONLY. Main._light_building plants the decoded flames
# (render/BuildingFire.gd: SHAPES attach slots 6..11, 135 turns, grow over ~10,
# shrink over the last 28) exactly as before and hands them to track(). Their
# course, sound, dynamic light, shade source and end mark (the smoke column the
# engine drops 4 turns before a flame dies) all run unchanged; this only hides
# their panels while the look is on and reads how big they are:
#   * INTENSITY = the mean of the flames' `_cur / _target` (BuildingFire.intensity);
#   * CLIMB = how far up the walls the fire has reached: intensity times a ramp
#     over the first CLIMB_TURNS of the burn (OURS: the engine's flames do not
#     climb, they stand at the fire points; the tongues on the walls are ours);
#   * the fire goes on over the rubble when the building is torn down (48 turns
#     into the burn) or drops to a damage stage: the tongues are re-seated on
#     whatever the building's mesh now is, or on the ground at the fire points
#     once there is no building, until the last flame dies.
#
# One node for every burn, made by Main and driven by update(delta, main) each
# frame while anything burns (is_idle() otherwise). Each burn's pieces sit in a
# HOLDER that copies the building's stand_cell, so Main's flat anchor refresh
# seats and region-culls it with the building (and keeps doing so after the
# building is gone); the ground glow is a FireKit ground mesh, dropped by its
# shader like Firestorm's.

const FireKit = preload("res://render/vfx/FireKit.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")

const ORIGINAL := "original"
const FLAMES := "flames"
const BLAZE := "blaze"

const TURN_S := 1.0 / 12.0           # TurnClock.PERIOD_S
const CLIMB_TURNS := 40.0            # the fire reaches the roof ~3.3 s in (OURS)
const CHAR_TURNS := 70.0             # ...and has charred what it will by ~6 s
const SURFACE_TONGUES := 56
# "blaze" is the calmer of the two (OURS, tuned by eye against the original's
# fire, which burns INSIDE the hut): fewer, smaller tongues, held to the decoded
# fire points' neighbourhood (not spread over the yard's fence), warm orange
# with only a tiny hot core (fire_tongue `calm`), and a thin light smoke.
const BLAZE_TONGUES := 22
const BLAZE_SIZE := 0.7
const BLAZE_REACH := 0.9             # tongue acceptance: exp(-d^2 / reach) round a fire point
const BLAZE_SMOKE := 12
const BLAZE_SMOKE_COLOUR := Color(0.2, 0.19, 0.18, 0.42)
const RUBBLE_PER_POINT := 3
# When the building falls, or loses a stage, its fires do not go out: each rides
# the piece it stood on down to the ground (BuildingCollapse; with no fall made,
# it sinks to the ground) and burns lower there, while the wreck's own take hold.
const RIDE_REACH := 0.9              # a fire this near a falling piece goes with it
const DROP_S := 1.2
const LOW_S := 5.5                   # a fallen fire is down to LOW of its height by now
const LOW := 0.4
const TAKE_S := 1.6                  # a new fire takes this long to grow
const FADE_S := 1.2                  # ...and one the wreck has no place for, to die
const MAX_BODIES := 28
const LINGER_S := 4.5                # smoke and char outlive the last flame

var variant := ORIGINAL
var _smoke_sim := false
var _time := 0.0
var _burns: Array = []
var _tongue_mat: ShaderMaterial = null
var _quad: QuadMesh = null
var _terrain_mat: Material = null
var _world: PopWorld = null
var _falls = null                    # Main's live BuildingCollapse nodes


const SimFire = preload("res://render/vfx/SimFire.gd")
const SimSmoke = preload("res://render/vfx/SimSmoke.gd")
const NARROW := 0.3               # a fire needs the building to go on this far to one side
const SIM_BODIES := 6             # simulated fires on one building's walls


# The Blaze's course (calmer fire, smoke, charring): the 3D fire shares it.
func blazing() -> bool:
	return variant == BLAZE or SimFire.is_sim(variant)


func is_idle() -> bool:
	return _burns.is_empty()


# A building has caught fire: `flames` are its BuildingFire nodes. Called in
# every look (so a live flip mid-burn finds the burn).
func track(building: Node3D, flames: Array, age := 0.0) -> void:
	if building == null or not is_instance_valid(building) or flames.is_empty():
		return
	var parent := building.get_parent()
	if parent == null:
		return
	var holder := Node3D.new()
	holder.name = "BurnVfx"
	for k in [&"stand_cell", &"seat_off", &"stand_lift"]:
		if building.has_meta(k):
			holder.set_meta(k, building.get_meta(k))
	holder.set_meta(&"fx_holder", true)
	parent.add_child(holder)
	holder.transform = building.transform
	var b := {
		"bid": building.get_instance_id(), "holder": holder, "flames": flames.duplicate(),
		"age": age, "dead_t": 0.0, "mesh_key": null, "anchors": [], "height": 1.5,
		"radius": 1.0, "built": false, "seed": float(building.get_instance_id() % 997),
		"spots_local": [], "intensity": 0.0, "climb": 0.0, "char": 0.0,
		"overlays": [], "bodies": [],
	}
	_burns.append(b)


func update(delta: float, main) -> void:
	var v := String(main.settings.building_fire_vfx) if main.settings != null else ORIGINAL
	if v != variant or SimSmoke.on != _smoke_sim:
		_smoke_sim = SimSmoke.on
		for b in _burns:
			_teardown(b)
		variant = v
	_time += delta
	_terrain_mat = main.terrain_mat
	_falls = main.get("_collapses")
	_world = main.world
	for b in _burns.duplicate():
		_tick_burn(b, delta)


func _tick_burn(b: Dictionary, delta: float) -> void:
	var holder: Node3D = b["holder"]
	if not is_instance_valid(holder):
		_drop(b)
		return
	var flames: Array = b["flames"]
	var sum := 0.0
	var n := 0
	for f in flames.duplicate():
		if not is_instance_valid(f):
			flames.erase(f)
			continue
		sum += float(f.intensity())
		n += 1
	var inten := sum / float(n) if n > 0 else 0.0
	b["age"] = float(b["age"]) + delta
	if n == 0:
		b["dead_t"] = float(b["dead_t"]) + delta
		if variant == ORIGINAL or float(b["dead_t"]) >= LINGER_S:
			_drop(b)
			return
	b["intensity"] = inten
	if variant == ORIGINAL:
		return
	for f in flames:
		f.set_model_visible(false)
	var building = instance_from_id(int(b["bid"]))
	if building != null and not (is_instance_valid(building) and building is Node3D):
		building = null
	# Re-seat the tongues when the building's mesh changes (a damage stage, a
	# live model swap) or the building goes.
	var key = _mesh_key(building)
	if not bool(b["built"]) or key != b["mesh_key"]:
		_seat(b, building, key)
	var turns := float(b["age"]) / TURN_S
	var climb := inten * smoothstep(0.0, 1.0, turns / CLIMB_TURNS) * 1.12
	if building == null:
		climb = 2.0                     # rubble: every ground tongue burns
	b["climb"] = climb
	var charv := 0.0
	if blazing():
		charv = clampf(turns / CHAR_TURNS, 0.0, 0.85)
		if n == 0:
			charv *= 1.0 - clampf(float(b["dead_t"]) / LINGER_S, 0.0, 1.0)
	b["char"] = charv
	if SimFire.is_sim(variant):
		_move_bodies(b, delta, climb)
	_drive(b, building, inten, climb, charv)


func _mesh_key(building) -> Variant:
	if building == null:
		return null
	for c in (building as Node3D).get_children():
		if c is MeshInstance3D and (c as MeshInstance3D).mesh != null:
			return (c as MeshInstance3D).mesh.get_rid()
	return null


# --- building the pieces -------------------------------------------------------

func _seat(b: Dictionary, building, key) -> void:
	var holder: Node3D = b["holder"]
	b["mesh_key"] = key
	# Holder, building and flames share one parent, so parent-relative
	# transforms are enough (and need no scene tree).
	var inv := holder.transform.affine_inverse()
	# The decoded fire points, in the holder's frame (the flames stand at them).
	var spots: Array = []
	for f in b["flames"]:
		if is_instance_valid(f):
			# On the building's base plane, as Main plants them (the flame
			# nodes are not re-dropped by the anchor refresh; the holder is).
			var sp := inv * (f as Node3D).position
			spots.append(Vector3(sp.x, 0.0, sp.z))
	if not spots.is_empty():
		b["spots_local"] = spots
	var rng := RandomNumberGenerator.new()
	rng.seed = int(b["seed"]) * 7919 + (1 if building == null else 0)
	var anchors: Array = []          # [pos, height fraction, size]
	var height := float(b["height"])
	b["faces"] = PackedVector3Array()
	if building != null:
		var faces := PackedVector3Array()
		for c in (building as Node3D).get_children():
			if c is MeshInstance3D and (c as MeshInstance3D).mesh != null and (c as MeshInstance3D).visible:
				var mi := c as MeshInstance3D
				var xf := inv * (building as Node3D).transform * mi.transform
				var fs: PackedVector3Array = mi.mesh.get_faces()
				for i in range(fs.size()):
					fs[i] = xf * fs[i]
				faces.append_array(fs)
		if SimFire.is_sim(variant):
			b["faces"] = faces
		anchors = _surface_anchors(faces, rng, b["spots_local"], blazing())
		var top := 0.0
		var rad := 0.6
		for a in anchors:
			top = maxf(top, (a[0] as Vector3).y)
			rad = maxf(rad, Vector2((a[0] as Vector3).x, (a[0] as Vector3).z).length())
		if top > 0.2:
			height = top
		b["radius"] = rad
		for a in anchors:
			a[1] = clampf((a[0] as Vector3).y / height, 0.0, 1.0)
	b["height"] = height
	if not b.has("stood"):
		b["stood"] = height              # the soot is measured on the whole building
	# The decoded fire points always carry the biggest tongues, from the start.
	var tsz := clampf(height * 0.5, 0.6, 1.8) * (BLAZE_SIZE if blazing() else 1.0)
	for s in b["spots_local"]:
		var base: Vector3 = s
		var per := (1 if blazing() else 2) if building != null else RUBBLE_PER_POINT
		for k in range(per):
			var off := Vector3(rng.randf_range(-0.35, 0.35), 0.0, rng.randf_range(-0.35, 0.35))
			# Over the rubble the fire is low: a bed of flames, not a building's.
			var k_sz := rng.randf_range(0.9, 1.25) if building != null \
				else rng.randf_range(0.4, 0.62)
			anchors.append([base + off, 0.0, tsz * k_sz])
	for a in anchors:
		if a[2] == null or float(a[2]) <= 0.0:
			a[2] = tsz * rng.randf_range(0.7, 1.15)
	b["anchors"] = anchors
	if not bool(b["built"]):
		_build(b)
	_fill_multimesh(b, rng)
	_apply_overlay(b, building)


# Points on the building's surface, by area (sampled from up to 600 triangles
# so a dense Meshy model costs what a decoded one does), each nudged out along
# its face normal so the tongue stands in front of the wall, not inside it.
func _surface_anchors(faces: PackedVector3Array, rng: RandomNumberGenerator,
		spots: Array, calm := false) -> Array:
	var out: Array = []
	var tris := faces.size() / 3
	if tris == 0:
		return out
	var pick: Array = []
	var cum: Array = []
	var total := 0.0
	var take := mini(tris, 600)
	for k in range(take):
		var t := k if tris <= 600 else rng.randi_range(0, tris - 1)
		var a := faces[t * 3]
		var bb := faces[t * 3 + 1]
		var c := faces[t * 3 + 2]
		var area := (bb - a).cross(c - a).length() * 0.5
		if area <= 1e-6 or a.y < -0.05 and bb.y < -0.05 and c.y < -0.05:
			continue
		total += area
		pick.append(t)
		cum.append(total)
	if pick.is_empty():
		return out
	var tries := 0
	var want := BLAZE_TONGUES if calm else SURFACE_TONGUES
	while out.size() < want and tries < want * 12:
		tries += 1
		var r := rng.randf() * total
		var lo := 0
		var hi := cum.size() - 1
		while lo < hi:
			var mid := (lo + hi) / 2
			if float(cum[mid]) < r:
				lo = mid + 1
			else:
				hi = mid
		var t: int = pick[lo]
		var a := faces[t * 3]
		var bb := faces[t * 3 + 1]
		var c := faces[t * 3 + 2]
		var u := rng.randf()
		var w := rng.randf()
		if u + w > 1.0:
			u = 1.0 - u
			w = 1.0 - w
		var p := a + (bb - a) * u + (c - a) * w
		var nrm := (bb - a).cross(c - a).normalized()
		if Vector2(nrm.x, nrm.z).dot(Vector2(p.x, p.z)) < 0.0:
			nrm = -nrm
		# The fire is where the engine lit it: a point far from every decoded
		# fire point (a fence post, an outlying wall) is mostly passed over.
		var dmin := 1e9
		for sp in spots:
			dmin = minf(dmin, Vector2(p.x - (sp as Vector3).x, p.z - (sp as Vector3).z).length_squared())
		if calm:
			# Held to the building's own body: the distance that counts is the
			# one to its centre, not to a fire point out in the yard.
			dmin = Vector2(p.x, p.z).length_squared() * 0.55
		if not spots.is_empty() and rng.randf() > exp(-dmin / (BLAZE_REACH if calm else 1.6)):
			continue
		p += nrm * 0.07
		p.y = maxf(p.y, 0.0)
		out.append([p, 0.0, 0.0])
	return out


func _build(b: Dictionary) -> void:
	b["built"] = true
	var holder: Node3D = b["holder"]
	if _tongue_mat == null:
		_tongue_mat = FireKit.material("fire_tongue")
		_quad = QuadMesh.new()
		_quad.size = Vector2.ONE
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = SimFire.mesh() if SimFire.is_sim(variant) else _quad
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	var mat := SimFire.material() if SimFire.is_sim(variant) \
		else _tongue_mat.duplicate() as ShaderMaterial
	mat.set_shader_parameter("time_s", _time)
	mmi.material_override = mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The shader builds the quad (CLAUDE.md: vertex displacement vs culling).
	mmi.extra_cull_margin = 6.0
	holder.add_child(mmi)
	b["mmi"] = mmi
	b["tmat"] = mat
	mat.set_shader_parameter("calm", 1.0 if blazing() else 0.0)
	# Embers lifting off the whole building.
	var emb := FireKit.particles(holder, 40, 1.5,
			FireKit.ember_pm(0.6, 0.5, 1.5, 25.0, -0.3, Color(1.0, 0.72, 0.32)), 0.06, "dot",
			true, 1.4)
	(emb.process_material as ParticleProcessMaterial).emission_shape = \
			ParticleProcessMaterial.EMISSION_SHAPE_BOX
	b["emb"] = emb
	# Heat light on the ground round it.
	if _world != null and GlobeMesh.flat:
		var g := GlobeMesh.world_to_grid_f(holder.global_position if holder.is_inside_tree()
			else holder.position)
		var r := float(b["radius"]) + 2.4
		var gm := FireKit.material("fire_glow")
		gm.set_shader_parameter("radius", 1.4)
		gm.set_shader_parameter("mesh_r", r)
		gm.set_shader_parameter("seed", float(b["seed"]))
		gm.set_shader_parameter("embers", 0.6)
		gm.set_shader_parameter("intensity", 0.0)
		var gmi := FireKit.ground_node(self, FireKit.ground_disc(_world, g.x, g.y, r, 0.05, 9, 30), gm)
		b["glow"] = gmi
		b["gmat"] = gm
		b["gcentre"] = g
	# The wall overlay (light; char under "blaze").
	var wm := FireKit.material("fire_wall")
	wm.render_priority = -1             # under the flames, whichever is nearer
	b["wmat"] = wm
	if blazing() and SimSmoke.on:
		b["column"] = SimSmoke.make(holder, {"height": 4.4, "r0": 0.62, "r1": 1.6, "solid": 9.0,
			"c_smoke": Color(0.62, 0.59, 0.56), "c_shade": Color(0.19, 0.175, 0.17)})
	elif blazing():
		var sk := FireKit.billow(holder, BLAZE_SMOKE, 5.0,
				FireKit.smoke_pm(Vector3(0.45, 0.15, 0.45), 1.25, 12.0,
					BLAZE_SMOKE_COLOUR, Vector3(0.3, 0.08, -0.18)), 1.6, 0.3)
		b["smoke"] = sk
		b["smat"] = (sk.draw_pass_1 as QuadMesh).material


# How high the building stands over the ground, on a grid of FLOOR_CELL squares:
# {x0, z0, w, d, y}. Kept per mesh `key`: every building of a kind shares one.
const FLOOR_CELL := 0.1
static var _floors := {}


static func _floors_of(faces: PackedVector3Array, key = null) -> Dictionary:
	if key != null and _floors.has(key):
		return _floors[key]
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for p in faces:
		lo = lo.min(Vector2(p.x, p.z))
		hi = hi.max(Vector2(p.x, p.z))
	var w := int((hi.x - lo.x) / FLOOR_CELL) + 1
	var d := int((hi.y - lo.y) / FLOOR_CELL) + 1
	var ys := PackedFloat32Array()
	ys.resize(w * d)
	for t in range(0, faces.size() - 2, 3):
		var a := (faces[t] - Vector3(lo.x, 0.0, lo.y)) / Vector3(FLOOR_CELL, 1.0, FLOOR_CELL)
		var b := (faces[t + 1] - Vector3(lo.x, 0.0, lo.y)) / Vector3(FLOOR_CELL, 1.0, FLOOR_CELL)
		var c := (faces[t + 2] - Vector3(lo.x, 0.0, lo.y)) / Vector3(FLOOR_CELL, 1.0, FLOOR_CELL)
		var m := (a + b + c) / 3.0
		var at := int(m.z) * w + int(m.x)
		ys[at] = maxf(ys[at], m.y)
		var x0 := ceili(minf(a.x, minf(b.x, c.x)) - 0.5)
		var x1 := floori(maxf(a.x, maxf(b.x, c.x)) - 0.5)
		var z0 := ceili(minf(a.z, minf(b.z, c.z)) - 0.5)
		var z1 := floori(maxf(a.z, maxf(b.z, c.z)) - 0.5)
		if x1 < x0 or z1 < z0:
			continue
		var den := (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z)
		if absf(den) < 1e-9:
			continue
		for z in range(z0, z1 + 1):
			for x in range(x0, x1 + 1):
				var u := ((b.z - c.z) * (x + 0.5 - c.x) + (c.x - b.x) * (z + 0.5 - c.z)) / den
				var v := ((c.z - a.z) * (x + 0.5 - c.x) + (a.x - c.x) * (z + 0.5 - c.z)) / den
				if u >= 0.0 and v >= 0.0 and u + v <= 1.0:
					at = z * w + x
					ys[at] = maxf(ys[at], u * a.y + v * b.y + (1.0 - u - v) * c.y)
	var out := {"lo": lo, "w": w, "d": d, "y": ys}
	if key != null:
		_floors[key] = out
	return out


# What a fire at `c` would stand on: of the heights there and at four points `r`
# round it, the one that `n` of the five reach, so a pole does not count.
static func _floor_at(fl: Dictionary, c: Vector3, r: float, n: int) -> float:
	var hs := []
	for o in [Vector2.ZERO, Vector2(r, 0), Vector2(-r, 0), Vector2(0, r), Vector2(0, -r)]:
		var g: Vector2 = ((Vector2(c.x, c.z) + o - fl["lo"]) / FLOOR_CELL).floor()
		hs.append(fl["y"][int(g.y) * int(fl["w"]) + int(g.x)] if g.x >= 0.0 and g.y >= 0.0 \
				and g.x < fl["w"] and g.y < fl["d"] else 0.0)
	hs.sort()
	return hs[5 - n]


# A few big fires that run together instead of many small tongues: one the size
# of the building itself, rising through its roof, a ring of smaller ones round
# its walls and a low one at every decoded fire point. The BODY is found from the
# mesh's high points, so a yard's fence does not count as the building.
static func _sim_bodies(faces: PackedVector3Array, spots: Array, height: float,
		rng: RandomNumberGenerator, key = null) -> Array:
	var out: Array = []
	var pts: Array = []
	var top := 0.0
	for i in range(0, faces.size(), maxi(1, faces.size() / 1500)):
		pts.append(faces[i])
		top = maxf(top, faces[i].y)
	var high := pts.filter(func(p): return p.y > top * 0.45)
	if top > 0.2 and not high.is_empty():
		var c := Vector3.ZERO
		for p in high:
			c += p
		c /= float(high.size())
		var ds: Array = high.map(func(p): return Vector2(p.x - c.x, p.z - c.z).length())
		ds.sort()
		var r := maxf(0.3, float(ds[int(ds.size() * 0.85)]))
		# [foot, height fraction it lights at, flame height, width factor]
		var h := top * 1.05
		var fl := _floors_of(faces, key)
		# In the roof if there is one there; in an open yard, or once the roof has
		# gone, on what is left below: never in the air between the walls.
		out.append([Vector3(c.x, minf(top * 0.66, _floor_at(fl, c, r * 0.35, 3)), c.z), 0.6, h, clampf(r * 1.9 / h, 0.7, 2.2)])
		# The rest stand ON the building: the high points furthest from the fires
		# already there, so they spread over the roof and the upper walls.
		var body := high.filter(func(p): return Vector2(p.x - c.x, p.z - c.z).length() <= r * 1.1)
		for k in range(SIM_BODIES - 1):
			var best := c
			var far := -1.0
			for p in body:
				var near := 1e9
				for o in out:
					near = minf(near, (p as Vector3).distance_to(o[0]))
				if near > far:
					far = near
					best = p
			out.append([Vector3(best.x, minf(best.y - top * 0.1, _floor_at(fl, best, NARROW, 2)), best.z),
				clampf(best.y / top, 0.0, 1.0) * 0.8,
				top * rng.randf_range(0.38, 0.65), rng.randf_range(0.8, 1.15)])
	for s in spots:
		out.append([s, 0.0, height * (0.38 if top > 0.2 else 0.3) * rng.randf_range(0.8, 1.2), 1.3])
	return out


func _fill_multimesh(b: Dictionary, rng: RandomNumberGenerator) -> void:
	var mmi: MultiMeshInstance3D = b.get("mmi")
	if mmi == null:
		return
	var anchors: Array = b["anchors"]
	var mm := mmi.multimesh
	if not SimFire.is_sim(variant):
		mm.instance_count = anchors.size()
	else:
		_hand_over(b, _sim_bodies(b["faces"], b["spots_local"], float(b["height"]), rng,
			b["mesh_key"]), rng)
	for i in range(0 if SimFire.is_sim(variant) else anchors.size()):
		var a: Array = anchors[i]
		var sz := float(a[2])
		var xf := Transform3D(Basis.from_scale(Vector3(sz * 0.85, sz * (0.8 if blazing() else 1.0), 1.0)), a[0])
		mm.set_instance_transform(i, xf)
		mm.set_instance_custom_data(i, Color(rng.randf() * 40.0, float(a[1]), 0.0,
			rng.randf_range(0.7, 1.0)))
	var h := float(b["height"])
	var r := float(b["radius"])
	var emb: GPUParticles3D = b.get("emb")
	if emb != null:
		var pm := emb.process_material as ParticleProcessMaterial
		pm.emission_box_extents = Vector3(r * 0.8, h * 0.4, r * 0.8)
		emb.position = Vector3(0, h * 0.45, 0)
	var sk: GPUParticles3D = b.get("smoke")
	var col: MeshInstance3D = b.get("column")
	if col != null:
		b["smoke_y"] = h * 0.85 if b["mesh_key"] != null else 0.15
		if (b["bodies"] as Array).all(func(f): return f["old"] < 0.0):
			col.position = Vector3(0, b["smoke_y"], 0)     # the first time: nothing to sink from
	if sk != null:
		# From the top of what is burning: the roof, or the rubble.
		sk.position = Vector3(0, h * 0.75 if b["mesh_key"] != null else 0.4, 0)


# New places for the fires (`fresh`, _sim_bodies') because the building changed:
# those already burning are let go of, to fall with it or die down.
func _hand_over(b: Dictionary, fresh: Array, rng: RandomNumberGenerator) -> void:
	var bodies: Array = b["bodies"]
	var first := bodies.is_empty()
	for f in bodies:
		if f["old"] >= 0.0:
			continue
		f["old"] = 0.0
		f["str"] = float(f["str"]) * smoothstep(float(f["lit"]) - 0.02, float(f["lit"]) + 0.14,
			float(b["climb"])) * _grown(f)
		f["lit"] = -1.0
		f["from"] = f["foot"]
		var near := RIDE_REACH
		for c in _falls if _falls != null else []:
			if is_instance_valid(c) and int(c.of) == int(b["bid"]):
				var hit: Array = c.nearest_piece(f["foot"])
				if float(hit[1]) < near:
					near = hit[1]
					f["on"] = c
					f["piece"] = hit[0]
	for a in fresh:
		bodies.append({"foot": a[0], "lit": float(a[1]), "h": float(a[2]), "w": float(a[3]),
			"yaw": rng.randf() * TAU, "phase": rng.randf() * 40.0, "str": rng.randf_range(0.85, 1.0),
			"born": 99.0 if first else 0.0, "old": -1.0, "from": a[0], "on": null, "piece": -1})
	while bodies.size() > MAX_BODIES:
		bodies.pop_front()


static func _grown(f: Dictionary) -> float:
	return smoothstep(0.0, TAKE_S, float(f["born"]))


# Every frame: carry the fires that fell, and set them all on the MultiMesh.
func _move_bodies(b: Dictionary, delta: float, climb: float) -> void:
	var mmi = b.get("mmi")
	if mmi == null:
		return
	var stands: bool = b["mesh_key"] != null
	var bodies: Array = b["bodies"]
	var lights: Array = []
	for f in bodies.duplicate():
		f["born"] = float(f["born"]) + delta
		var k := _grown(f) * float(f["str"])
		var size := 1.0
		if f["old"] >= 0.0:
			f["old"] = float(f["old"]) + delta
			var t: float = f["old"]
			var rides: bool = int(f["piece"]) >= 0
			if rides and is_instance_valid(f["on"]):
				f["foot"] = f["on"].point_on(int(f["piece"]), f["from"],
					lerpf(1.0, 0.05, smoothstep(0.2, 1.2, t)))
				f["foot"].y = maxf(f["foot"].y, 0.0)
			elif not rides:
				var d := clampf(t / DROP_S, 0.0, 1.0)
				f["foot"].y = (f["from"] as Vector3).y * (1.0 - d * d)
			size = lerpf(1.0, LOW, smoothstep(0.4, LOW_S, t))
			if stands:        # the fire goes on up there: these only see it over
				k *= 1.0 - smoothstep(0.0, LOW_S * 0.8 if rides else FADE_S, t)
			if k <= 0.01:
				bodies.erase(f)
				continue
		f["k"] = k
		f["size"] = float(f["h"]) * size
	var mm: MultiMesh = mmi.multimesh
	if mm.instance_count != bodies.size():
		mm.instance_count = bodies.size()
	for i in range(bodies.size()):
		var f: Dictionary = bodies[i]
		SimFire.place(mm, i, f["foot"], f["size"], f["w"], f["yaw"],
			Color(f["phase"], f["lit"], 0.0, f["k"]))
		var on := smoothstep(float(f["lit"]) - 0.02, float(f["lit"]) + 0.14, climb) * float(f["k"])
		var r := float(f["size"]) * 0.62 * sqrt(clampf(on, 0.0, 1.0))
		if r > 0.05:
			var at: Vector3 = f["foot"]
			lights.append(Vector4(at.x, at.y + float(f["size"]) * 0.2, at.z, r))
	lights.sort_custom(func(p, q): return p.w > q.w)
	b["lights"] = lights.slice(0, 8)
	var col = b.get("column")
	if col != null:
		col.position.y = lerpf(col.position.y, float(b["smoke_y"]), 1.0 - exp(-delta * 1.6))


# What the pieces of building `id` look like if it is burning: [how black, how
# hot, its height], or nothing. Main hands it to the building's falls.
func burn_of(id: int) -> Array:
	for b in _burns:
		if int(b["bid"]) == id and bool(b["built"]) and blazing():
			return [b["char"], b["intensity"], b["stood"]]
	return []


func _apply_overlay(b: Dictionary, building) -> void:
	_clear_overlay(b)
	if building == null:
		return
	var wm: ShaderMaterial = b.get("wmat")
	if wm == null:
		return
	var cut: Texture2D = null
	for c in (building as Node3D).get_children():
		if c is MeshInstance3D and (c as MeshInstance3D).material_overlay == null:
			(c as MeshInstance3D).material_overlay = wm
			(b["overlays"] as Array).append(c)
			if cut == null:
				cut = _cut_texture(c as MeshInstance3D)
	wm.set_shader_parameter("use_cut", cut != null)
	wm.set_shader_parameter("cut_tex", cut)
	wm.set_shader_parameter("wall_tex", cut)


# The texture whose alpha cuts the building's keyed faces: the decoded models'
# atlas (model.gdshader `atlas`), or an Ascension model's albedo.
static func _cut_texture(mi: MeshInstance3D) -> Texture2D:
	if mi.mesh == null:
		return null
	for i in range(mi.mesh.get_surface_count()):
		var m := mi.get_active_material(i)
		if m is ShaderMaterial:
			for k in ["atlas", "albedo_tex"]:
				var t = (m as ShaderMaterial).get_shader_parameter(k)
				if t is Texture2D:
					return t
		elif m is BaseMaterial3D and (m as BaseMaterial3D).albedo_texture != null:
			return (m as BaseMaterial3D).albedo_texture
	return null


func _clear_overlay(b: Dictionary) -> void:
	var wm = b.get("wmat")
	for c in b["overlays"]:
		if is_instance_valid(c) and (c as MeshInstance3D).material_overlay == wm:
			(c as MeshInstance3D).material_overlay = null
	(b["overlays"] as Array).clear()


# --- every frame ---------------------------------------------------------------

func _drive(b: Dictionary, building, inten: float, climb: float, charv: float) -> void:
	var holder: Node3D = b["holder"]
	var tm: ShaderMaterial = b["tmat"]
	tm.set_shader_parameter("time_s", _time + float(b["seed"]))
	tm.set_shader_parameter("intensity", inten)
	tm.set_shader_parameter("climb", climb)
	var emb: GPUParticles3D = b["emb"]
	emb.emitting = inten > 0.02
	emb.amount_ratio = clampf(inten, 0.05, 1.0)
	var sk: GPUParticles3D = b.get("smoke")
	if sk != null:
		sk.emitting = inten > 0.02
		sk.amount_ratio = clampf(inten * 1.2, 0.1, 1.0)
		(b["smat"] as ShaderMaterial).set_shader_parameter("time_s", _time)
	var col: MeshInstance3D = b.get("column")
	if col != null:
		var gone := float(b["dead_t"])
		if gone <= 0.0:
			b["smoked"] = maxf(float(b.get("smoked", 0.0)), inten)
		SimSmoke.drive(col, _time + float(b["seed"]), clampf(float(b.get("smoked", 0.0)) * 1.3, 0.0, 1.0),
			float(b["age"]), gone if gone > 0.0 else -1.0)
	var gm: ShaderMaterial = b.get("gmat")
	if gm != null:
		var gmi: MeshInstance3D = b["glow"]
		gmi.visible = holder.visible
		FireKit.copy_curve(_terrain_mat, gm)
		gm.set_shader_parameter("time_s", _time)
		gm.set_shader_parameter("intensity", inten * ((0.24 if building != null else 0.1) if SimFire.is_sim(variant) else 0.6 if blazing() else 1.15))
		var g: Vector2 = b["gcentre"]
		var spots: Array = []
		for f in b["flames"]:
			if is_instance_valid(f) and spots.size() < 16:
				var fg := GlobeMesh.world_to_grid_f((f as Node3D).position)
				spots.append(Vector4(GlobeMesh.wrap_deltaf(g.x, fg.x),
					GlobeMesh.wrap_deltaf(g.y, fg.y), float(f.intensity()), 1.3))
		gm.set_shader_parameter("spot_count", spots.size())
		if not spots.is_empty():
			gm.set_shader_parameter("spots", spots)
	var wm: ShaderMaterial = b["wmat"]
	if building != null:
		for c in b["overlays"]:
			if is_instance_valid(c) and (c as MeshInstance3D).material_overlay == null:
				(c as MeshInstance3D).material_overlay = wm
		if holder.is_inside_tree():
			wm.set_shader_parameter("to_local", holder.global_transform.affine_inverse())
		FireKit.copy_curve(_terrain_mat, wm)
		wm.set_shader_parameter("height", float(b["stood"]))
		wm.set_shader_parameter("intensity", inten)
		wm.set_shader_parameter("climb", minf(climb, 1.0))
		wm.set_shader_parameter("char_amount", charv)
		wm.set_shader_parameter("time_s", _time)
		var sl: Array = b["spots_local"]
		var sp: Array = []
		for s in sl:
			if sp.size() < 8:
				sp.append(Vector4((s as Vector3).x, (s as Vector3).y, (s as Vector3).z,
					0.85 + float(b["radius"]) * 0.15))
		if SimFire.is_sim(variant):      # lit by the fires themselves, where they are
			sp = b["lights"]
			wm.set_shader_parameter("climb", 0.0)
		wm.set_shader_parameter("spot_count", sp.size())
		if not sp.is_empty():
			wm.set_shader_parameter("spots", sp)


# --- teardown ------------------------------------------------------------------

func _teardown(b: Dictionary) -> void:
	_clear_overlay(b)
	for k in ["mmi", "emb", "smoke", "column", "glow"]:
		var n = b.get(k)
		if n != null and is_instance_valid(n):
			(n as Node).queue_free()
		b.erase(k)
	for k in ["tmat", "smat", "gmat", "wmat", "gcentre"]:
		b.erase(k)
	b["built"] = false
	b["mesh_key"] = null
	(b["bodies"] as Array).clear()
	for f in b["flames"]:
		if is_instance_valid(f):
			f.set_model_visible(true)


func _drop(b: Dictionary) -> void:
	_teardown(b)
	var holder = b.get("holder")
	if holder != null and is_instance_valid(holder):
		(holder as Node).queue_free()
	_burns.erase(b)


func clear() -> void:
	for b in _burns.duplicate():
		_drop(b)


# Compile the looks' pipelines (both burn looks: the tongue, the wall overlay,
# the ground glow and the particle variants) with one faint half-second draw in
# front of the camera, so the first burn does not stall on them.
static func prewarm(parent: Node3D, at: Vector3, with_smoke: bool) -> void:
	var node := Node3D.new()
	parent.add_child(node)
	node.position = at
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	var q := QuadMesh.new()
	mm.mesh = q
	mm.instance_count = 1
	mm.set_instance_transform(0, Transform3D(Basis.from_scale(Vector3.ONE * 0.01), Vector3.ZERO))
	mm.set_instance_custom_data(0, Color(0, 0, 0, 0.01))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = FireKit.material("fire_tongue")
	node.add_child(mmi)
	var vm := MultiMesh.new()
	vm.transform_format = MultiMesh.TRANSFORM_3D
	vm.use_custom_data = true
	vm.mesh = SimFire.mesh()
	SimFire.fill(vm, [[Vector3.ZERO, 0.0, 0.01, 1.0]], RandomNumberGenerator.new())
	var vmi := MultiMeshInstance3D.new()
	vmi.multimesh = vm
	vmi.material_override = SimFire.material()
	node.add_child(vmi)
	if with_smoke and SimSmoke.on:
		SimSmoke.make(node, {"height": 0.02, "r0": 0.01, "r1": 0.01})
	var wall := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE * 0.01
	wall.mesh = bm
	wall.material_overlay = FireKit.material("fire_wall")
	node.add_child(wall)
	FireKit.billboard(node, FireKit.material("fire_glow"), 0.01)
	var pms: Array = []
	for pts in [false, true]:
		var emb := FireKit.particles(node, 1, 0.3,
				FireKit.ember_pm(0.01, 0.0, 0.01, 0.0, 0.0), 0.001, "dot", true, 1.0)
		pms.append([emb, pts])
		if with_smoke:
			var sk := FireKit.billow(node, 1, 0.3,
					FireKit.smoke_pm(Vector3.ONE * 0.01, 0.01, 0.0, Color(0, 0, 0, 0.01)), 0.001)
			pms.append([sk, pts])
	for e in pms:
		var ps: GPUParticles3D = e[0]
		var pm := ps.process_material as ParticleProcessMaterial
		if bool(e[1]):
			var img := Image.create(1, 1, false, Image.FORMAT_RGBF)
			pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_POINTS
			pm.emission_point_texture = ImageTexture.create_from_image(img)
			pm.emission_point_count = 1
		else:
			pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
		ps.emitting = true
	var tm := parent.get_tree().create_timer(0.5)
	tm.timeout.connect(func():
		if is_instance_valid(node):
			node.queue_free())


# How many burns are tracked, and whether any of our nodes are alive (tests).
func burn_count() -> int:
	return _burns.size()
