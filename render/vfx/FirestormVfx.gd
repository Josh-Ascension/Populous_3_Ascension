extends Node3D
#
# THE ASCENSION LOOK OF FIRESTORM (OURS). Settings.firestorm_vfx:
#   "meteors"  every meteor a white-hot head with a streak, embers and a smoke
#              wisp; every landing a flash, sparks, thrown embers, a smoke puff,
#              a short heat light and a charred scorch with dying embers.
#   "inferno"  meteors, plus the storm itself: a flickering heat glow over the
#              six-cell carpet, smoke columns rising off it, drifting embers and
#              heat shimmer over the burning ground.
#   "skyfire"  inferno, plus a smoke pall that darkens the frame and a red glow
#              thrown up under it round the storm.
# "original" draws nothing here: Main keeps the decoded fireball sprite.
#
# ONE node for all storms, made by Main and driven by update(delta, main) every
# frame. RENDER ONLY: it reads spells.active (the "firestorm" effects and their
# "meteor" shots), the world's altitudes and Main's own draw helpers, and writes
# none of them. The meteors' paths, the landing turn, the flame (Main's decoded
# BuildingFire, which still draws in every look), the stunning shockwave and the
# building ignition are all the sim's. Timing is the sim's: a meteor's head is
# where Main would draw it (prev -> pos lerped over the turn), its impact fires
# the frame its shot leaves `spells.active`, and the storm's glow follows the
# effect's own life (FIRESTORM_DURATION turns, Spells.firestorm_duration).
#
# Sizes in world units (1 wu = 1 cell; altitude 1024 = 4 wu). The carpet is the
# sim's: meteors land within FIRESTORM_HALF (three cells) of the centre on each
# axis, so the area pieces span a 6x6-cell square.

const FireKit = preload("res://render/vfx/FireKit.gd")
const SimSmoke = preload("res://render/vfx/SimSmoke.gd")
const BlastVfx = preload("res://render/BlastVfx.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")
const VfxLights = preload("res://render/VfxLights.gd")
const CameraImpulse = preload("res://render/CameraImpulse.gd")
const GroundScar = preload("res://render/GroundScar.gd")
const VfxKit = preload("res://render/VfxKit.gd")
const GradeDirector = preload("res://render/GradeDirector.gd")

const ORIGINAL := "original"
const METEORS := "meteors"
const INFERNO := "inferno"
const SKYFIRE := "skyfire"

# The pall as a grade (see _tick_sky): what amount 1.0 of the old rectangle did.
const PALL_BRIGHT := -0.34
const PALL_SAT := -0.28
const PALL_CONTRAST := 0.06
const AREA_HALF := 3.0           # cells: Spells.FIRESTORM_HALF / 512
const RAMP_IN_TURNS := 24.0      # the glow builds over the first meteors
const RAMP_OUT_TURNS := 36.0     # ...and dies over the last ones
const TURN_S := 1.0 / 12.0       # TurnClock.PERIOD_S
const AREA_LINGER := 4.0         # s the smoke and glow outlive the effect
const AREA_GLOW_R := AREA_HALF + 3.2   # the glow mesh: room for the warped carpet's corners

# THE SKY'S SHARE (Ascension "skyfire" only): the sky dome darkens and takes a dull
# ember tint while a storm burns, on top of the pall's frame grade. Deliberately
# small: the Meteor's peak beat takes MeteorVfx.DIM_BRIGHT (-0.45) off the whole
# frame, the Firestorm's sky takes SKY_DIM at its cap, and the pall's exposure
# change is PALL_BRIGHT * 0.9 (-0.31).
const SKY_DIM := 0.17            # fraction of the sky's colour removed at the cap
const SKY_TINT := 0.20           # mix toward SKY_EMBER at the cap
const SKY_EMBER := Color(0.55, 0.26, 0.14)   # dull red-orange, gamma space
const SKY_IN_S := 1.5            # eases in over this...
const SKY_OUT_S := 3.0           # ...and out over this
var variant := ORIGINAL
var detail := false              # Settings.firestorm_detail: lit depth-faded smoke + landing crowns
var _time := 0.0
var _meteors := {}               # meteor id -> {node, dest, core, halo, streak, emb, smk, fall0}
var _impacts: Array = []         # live landing pieces
var _areas := {}                 # "cx,cy" -> area dict
var _sky_layer: CanvasLayer = null
var _sky_mat: ShaderMaterial = null
var _terrain_mat: Material = null
var _sky_k := 0.0                # eased 0..1 sky share; never above 1 however many storms burn


# Nothing in flight, burning or lit: Main skips update() while this holds and
# no spell is active (no per-frame work when idle).
func is_idle() -> bool:
	return _meteors.is_empty() and _impacts.is_empty() and _areas.is_empty() \
		and _sky_layer == null and _sky_k <= 0.0


# One frame. `main` is Main: settings, spells, world, camera, terrain_mat,
# turn_clock and _shot_world_pos are read, never written.
func update(delta: float, main) -> void:
	var v := String(main.settings.firestorm_vfx) if main.settings != null else ORIGINAL
	var dt: bool = main.settings != null and str(main.settings.firestorm_detail) == "on"
	if v != variant or dt != detail:
		clear()               # nodes are rebuilt (live) in the new detail
		variant = v
		detail = dt
	if variant == ORIGINAL:
		_tick_sky_dome(main, 100.0)    # the Faithful look: the dome snaps back at once
		return
	_time += delta
	_terrain_mat = main.terrain_mat
	var spells = main.spells
	var w: PopWorld = main.world
	if spells == null or w == null:
		return
	var a: float = main.turn_clock.frac()
	var live := {}
	var storms := {}
	for e in spells.active:
		var kind := String(e.get("spell", ""))
		# A LANDED meteor (parked on the landing point for its last turn, the
		# landing already raised) is over for this look.
		if kind == "meteor" and not bool(e.get("done", false)) \
				and not bool(e.get("landed", false)):
			live[int(e["id"])] = true
			_meteor_frame(main, e, a)
		elif kind == "firestorm" and variant != METEORS and not bool(e.get("done", false)):
			storms["%d,%d" % [int(e["cx"]), int(e["cy"])]] = e
	for id in _meteors.keys():
		if not live.has(id):
			_land(main, w, _meteors[id])
			_meteors.erase(id)
	_tick_impacts(delta)
	if variant != METEORS:
		_tick_areas(delta, main, w, storms)
	_tick_sky(main)
	_tick_sky_dome(main, delta)


# The eased sky share one frame on: toward `target` (0..1) at the in / out rate.
static func sky_ease(cur: float, target: float, dt: float) -> float:
	if target > cur:
		return minf(target, cur + dt / SKY_IN_S)
	return maxf(target, cur - dt / SKY_OUT_S)


# The target share: the strongest storm's envelope, capped (storms never stack),
# and zero outside the Ascension "skyfire" look.
static func sky_target(look: String, best_env: float) -> float:
	if look != SKYFIRE:
		return 0.0
	return clampf(best_env, 0.0, 1.0)


func _tick_sky_dome(main, delta: float) -> void:
	var best := 0.0
	for ar in _areas.values():
		best = maxf(best, float(ar["env"]))
	var k := sky_ease(_sky_k, sky_target(variant, best), delta)
	if k == _sky_k:
		return
	_sky_k = k
	var m = main.get("sky_material")
	if not (m is ShaderMaterial):
		return
	m.set_shader_parameter("ember", Vector4(SKY_EMBER.r, SKY_EMBER.g, SKY_EMBER.b, SKY_TINT * k))
	m.set_shader_parameter("ember_dim", SKY_DIM * k)


func clear() -> void:
	for m in _meteors.values():
		VfxLights.kill(int(m.get("lid", -1)))
		if m.has("trail_node") and is_instance_valid(m["trail_node"]):
			(m["trail_node"] as Node).queue_free()
		if is_instance_valid(m["node"]):
			(m["node"] as Node).queue_free()
	_meteors.clear()
	for im in _impacts:
		if is_instance_valid(im["node"]):
			(im["node"] as Node).queue_free()
	_impacts.clear()
	for ar in _areas.values():
		VfxLights.kill(int(ar.get("lid", -1)))
		if is_instance_valid(ar["node"]):
			(ar["node"] as Node).queue_free()
	_areas.clear()
	if _sky_layer != null and is_instance_valid(_sky_layer):
		_sky_layer.queue_free()
	_sky_layer = null
	_sky_mat = null


# --- the meteor in flight ------------------------------------------------------

func _meteor_frame(main, e: Dictionary, a: float) -> void:
	var id := int(e["id"])
	var p0: Vector3i = e["prev"]
	var p1: Vector3i = e["pos"]
	var p := Vector3(p0).lerp(Vector3(p1), a)
	# Main._tick_meteor_nodes' own point: the meteor is in the ENGINE frame.
	var wp: Vector3 = main._shot_world_pos(Vector3i(int(p.x) - 256, int(p.y) - 256, int(p.z)))
	var m = _meteors.get(id)
	if m == null:
		m = _make_meteor(id)
		_meteors[id] = m
		m["top_e"] = p
	# Where it came in, asked for again each frame: the world moves with the camera.
	var te: Vector3 = m["top_e"]
	m["top"] = main._shot_world_pos(Vector3i(int(te.x) - 256, int(te.y) - 256, int(te.z)))
	m["dest"] = e["dest"]
	# OURS: every meteor in the air is a moving light over the ground it
	# crosses (the field keeps the strongest at the camera, so twenty cost eight).
	var mg := Vector2((p.x - 256.0) / 512.0, (p.y - 256.0) / 512.0)
	if int(m.get("lid", -1)) < 0 and not m.has("lid_made"):
		m["lid_made"] = true
		m["lid"] = VfxLights.add(mg.x, mg.y, Color(1.0, 0.58, 0.22), 4.0, 0.8, 0.12,
			0.0, -1.0, clampf(wp.y, 0.8, 8.0), 0.3)
	else:
		VfxLights.move(int(m.get("lid", -1)), mg.x, mg.y)
	var node: Node3D = m["node"]
	node.position = wp
	(m["emb"] as GPUParticles3D).position = wp
	if m.has("trail"):
		var top: Vector3 = m["top"]
		var back := (top - wp).normalized() if top.distance_to(wp) > 0.05 else Vector3.UP
		(m["head"] as ShaderMaterial).set_shader_parameter("time_s", _time)
		(m["head"] as ShaderMaterial).set_shader_parameter("back", back)
		var tm: ShaderMaterial = m["trail"]
		tm.set_shader_parameter("p_head", wp)
		tm.set_shader_parameter("p_top", top)
		tm.set_shader_parameter("speed", maxf(1.0, Vector3(p1 - p0).length() / 256.0 / TURN_S))
		return
	(m["smk"] as GPUParticles3D).position = wp + Vector3(0, 0.1, 0)
	# The streak grows out of the sky as the head falls, so it never pokes
	# above where the meteor started.
	var fallen := maxf(0.0, (m["top"] as Vector3).y - wp.y)
	var sm: ShaderMaterial = m["streak"]
	sm.set_shader_parameter("len", clampf(fallen + 0.35, 0.35, 2.6))
	sm.set_shader_parameter("time_s", _time)
	(m["core"] as ShaderMaterial).set_shader_parameter("time_s", _time)
	(m["halo"] as ShaderMaterial).set_shader_parameter("time_s", _time * 0.7)


func _make_meteor(id: int) -> Dictionary:
	var node := Node3D.new()
	add_child(node)
	if SimSmoke.on:
		# One quad for the rock in its flames, one for everything it leaves behind.
		var h := SimSmoke.rock(node, float(id % 13) * 1.7, 1.9)
		var t := FireKit.material("meteor_trail")
		t.set_shader_parameter("seed", float(id % 17) * 2.3)
		var ti := FireKit.billboard(self, t, 1.0)
		ti.sorting_offset = -1.0
		return {"node": node, "head": h, "trail": t, "trail_node": ti,
			"emb": FireKit.particles(self, 26, 0.7, FireKit.ember_pm(0.12, 0.2, 1.1, 180.0, -0.4),
				0.1, "dot", true, 1.6, VfxKit.SECONDARY)}
	var cm := BlastVfx._material("blast_fire", false)
	cm.set_shader_parameter("intensity", 2.2)
	cm.set_shader_parameter("rise", 2.4)
	cm.set_shader_parameter("seed", float(id % 7))
	cm.set_shader_parameter("c_hot", Color(1.0, 0.97, 0.85))
	FireKit.billboard(node, cm, 0.62)
	var hm := BlastVfx._material("blast_fire", false)
	hm.set_shader_parameter("intensity", 0.45)
	hm.set_shader_parameter("seed", 3.0 + float(id % 5))
	hm.set_shader_parameter("c_hot", Color(1.0, 0.6, 0.2))
	FireKit.billboard(node, hm, 1.7)
	var sm := FireKit.material("fire_streak")
	sm.set_shader_parameter("width", 0.5)
	sm.set_shader_parameter("intensity", 1.7)
	sm.set_shader_parameter("seed", float(id % 11))
	FireKit.billboard(node, sm, 1.0)
	var emb := FireKit.particles(self, 40, 0.7, FireKit.ember_pm(0.12, 0.2, 1.1, 180.0, -0.4),
			0.13, "dot", true, 1.6, VfxKit.SECONDARY)
	var smk := FireKit.billow(self, 10, 1.4,
			FireKit.smoke_pm(Vector3(0.08, 0.08, 0.08), 0.35, 40.0,
				Color(0.22, 0.17, 0.15, 0.6), Vector3(0.1, 0.25, 0)),
			0.8, 0.6, "fire_smoke", VfxKit.ATMOSPHERE)
	return {"node": node, "core": cm, "halo": hm, "streak": sm, "emb": emb, "smk": smk}


# --- the landing ---------------------------------------------------------------

func _land(main, w: PopWorld, m: Dictionary) -> void:
	var node: Node3D = m["node"]
	var at: Vector3 = node.position
	if m.has("dest"):
		var d: Vector3i = m["dest"]
		at = main._shot_world_pos(Vector3i(d.x - 256, d.y - 256, d.z))
	if is_instance_valid(node):
		node.queue_free()
	# The trail emitters stop and live out their particles.
	if m.has("trail"):
		(m["trail"] as ShaderMaterial).set_shader_parameter("p_head", at)
		_impacts.append({"node": m["trail_node"], "age": 0.0, "life": 2.2, "items": [], "trail": m["trail"]})
	for k in ["emb", "smk"]:
		if not m.has(k):
			continue
		var p: GPUParticles3D = m[k]
		p.emitting = false
		_impacts.append({"node": p, "age": 0.0, "life": p.lifetime + 0.1, "items": []})
	var fx := 0.0
	var fy := 0.0
	var land := true
	if m.has("dest"):
		var d2: Vector3i = m["dest"]
		fx = float(d2.x - 256) / 512.0
		fy = float(d2.y - 256) / 512.0
		land = w.is_land((d2.x >> 9) & 127, (d2.y >> 9) & 127)
	VfxLights.kill(int(m.get("lid", -1)))
	if m.has("dest"):
		# OURS: a strong warm flash at the landing, and a small kick capped so a
		# whole storm's landings never sum to an earthquake.
		VfxLights.add(fx, fy, Color(1.0, 0.62, 0.26), 5.5, 1.8, 0.02, 0.05, 0.55, 1.0, 0.3)
		CameraImpulse.kick_at(0.12, fx, fy, 0.4)
		# OURS (ground_scars): every landing chars the ground it hit; embers cool.
		if land:
			GroundScar.patch(fx, fy, 1.7 + 0.8 * fposmod(fx * 7.3 + fy * 3.1, 1.0), 0.55, 0.9,
				fx * 3.7 + fy * 1.9)
	_impacts.append(_make_impact(w, at, fx, fy, land, m.has("dest")))
	if land and m.has("dest"):
		_heat_spot(fx, fy)


func _make_impact(w: PopWorld, at: Vector3, fx: float, fy: float, land: bool,
		seat: bool) -> Dictionary:
	var node := Node3D.new()
	add_child(node)
	var items: Array = []
	var seedf := fmod(fx * 7.3 + fy * 3.1, 17.0)
	# 1. The flash: white-hot, gone in a fifth of a second.
	var fm := BlastVfx._material("blast_fire", false)
	fm.set_shader_parameter("intensity", 1.3 if SimSmoke.on and land else 2.4)
	fm.set_shader_parameter("c_mid", Color(1.0, 0.85, 0.5))
	fm.set_shader_parameter("seed", seedf)
	items.append(_it(FireKit.billboard(node, fm, 1.0), fm, 0.2, 0.9, 2.4, 0.35, 0.45))
	# 2. The fireball: a real simulated explosion that turns to smoke and drifts off
	# (Settings.fire_smoke = "volume"), else a short swell of animated fire.
	var sim := SimSmoke.on and land
	if sim:
		var xm := SimSmoke.burst_material(seedf * 3.7 + fx)
		items.append(_it(FireKit.billboard(node, xm, 1.0), xm, 2.0, 2.6, 4.2, 0.05, 0.25))
	else:
		_old_fireball(node, items, seedf)
	# 2b. (firestorm_detail) The crown: a low flaring cone of fire on the ground
	# for ~0.35 s, a mesh with an erosion threshold rather than a sprite.
	if detail and seat and GlobeMesh.flat and not sim:
		var cwm := FireKit.material("fire_crown")
		cwm.set_shader_parameter("seed", seedf + 5.0)
		items.append(_it(FireKit.crown(node, cwm), cwm, 0.36, 0.7, 1.6, 0.3, 0.3))
	# 3. Sparks thrown out, cooling as they fall.
	var sp := FireKit.particles(node, 30, 0.75,
			FireKit.ember_pm(0.12, 2.0, 5.5, 70.0, 9.0), 0.11, "dot", true, 2.0, VfxKit.BODY)
	sp.one_shot = true
	sp.explosiveness = 1.0
	sp.position = at + Vector3(0, 0.15, 0)
	# 4. Embers that hang in the hot air a while.
	var em := FireKit.particles(node, 14, 1.8,
			FireKit.ember_pm(0.3, 0.4, 1.6, 60.0, -0.3), 0.09, "dot", true, 1.6, VfxKit.SECONDARY)
	em.one_shot = true
	em.explosiveness = 0.6
	em.position = at + Vector3(0, 0.2, 0)
	# 5. The smoke puff it knocks up (steam over water); the simulated one has its own.
	var col := Color(0.24, 0.20, 0.18, 0.7) if land else Color(0.85, 0.86, 0.88, 0.6)
	var sk: GPUParticles3D = null if sim else FireKit.billow(node, 5, 2.6,
			FireKit.smoke_pm(Vector3(0.25, 0.1, 0.25), 0.9, 25.0, col), 1.4,
			1.0 if land else 0.0, "fire_smoke_soft" if detail else "fire_smoke", VfxKit.ATMOSPHERE)
	if sk != null:
		sk.one_shot = true
		sk.explosiveness = 0.7
		sk.position = at + Vector3(0, 0.2, 0)
	var life := 2.8
	# 6. On land: a heat light on the ground and a charred scorch with embers.
	# With the scar field on (ground_scars) the landing's char and embers live
	# there, for minutes, instead of in a 7-second private disc.
	if seat and land and GlobeMesh.flat:
		var gm := FireKit.material("fire_glow")
		gm.set_shader_parameter("radius", 1.5)
		gm.set_shader_parameter("mesh_r", 2.6)
		gm.set_shader_parameter("inner", 0.05)
		gm.set_shader_parameter("seed", seedf)
		var gmi := FireKit.ground_node(node, FireKit.ground_disc(w, fx, fy, 2.6, 0.04, 8, 28), gm)
		items.append({"node": gmi, "mat": gm, "life": 1.3, "glow": 2.2})
		if GroundScar.shared == null:
			var scm := FireKit.material("fire_scorch")
			scm.set_shader_parameter("radius", 0.85)
			scm.set_shader_parameter("seed", seedf)
			var smi := FireKit.ground_node(node, FireKit.ground_disc(w, fx, fy, 1.2, 0.03, 7, 28), scm)
			smi.sorting_offset = -1.0
			items.append({"node": smi, "mat": scm, "life": 7.0, "scorch": true})
			life = 7.0
		else:
			life = 2.8
	for p in ([sp, em] if sim else [sp, em, sk]):
		(p as GPUParticles3D).emitting = true
	node.set_meta("at", at)
	for it in items:
		if not it.has("glow") and not it.has("scorch"):
			(it["node"] as Node3D).position = at
	var d := {"node": node, "age": 0.0, "life": life, "items": items}
	_apply_impact(d)
	return d


static func _old_fireball(node: Node3D, items: Array, seedf: float) -> void:
	var bm := BlastVfx._material("blast_fire", false)
	bm.set_shader_parameter("intensity", 1.2)
	bm.set_shader_parameter("seed", seedf + 2.0)
	bm.set_shader_parameter("rise", 1.4)
	items.append({"node": FireKit.billboard(node, bm, 1.0), "mat": bm, "life": 0.6,
		"s0": 0.7, "s1": 1.5, "l0": 0.35, "l1": 0.9})


func _it(node: Node3D, mat: ShaderMaterial, life: float, s0: float, s1: float,
		l0: float, l1: float) -> Dictionary:
	return {"node": node, "mat": mat, "life": life, "s0": s0, "s1": s1, "l0": l0, "l1": l1}


func _tick_impacts(delta: float) -> void:
	var keep: Array = []
	for d in _impacts:
		d["age"] = float(d["age"]) + delta
		if not is_instance_valid(d["node"]) or float(d["age"]) >= float(d["life"]):
			if is_instance_valid(d["node"]):
				VfxKit.recycle(d["node"])          # pooled with vfx_kit, else freed as before
			continue
		_apply_impact(d)
		keep.append(d)
	_impacts = keep


func _apply_impact(d: Dictionary) -> void:
	var age := float(d["age"])
	if d.has("trail"):
		(d["trail"] as ShaderMaterial).set_shader_parameter("after", age)
	var node = d["node"]
	var at: Vector3 = (node as Node).get_meta("at", Vector3.ZERO) if node is Node3D else Vector3.ZERO
	for it in d["items"]:
		var n: Node3D = it["node"]
		var mat: ShaderMaterial = it["mat"]
		var t := clampf(age / float(it["life"]), 0.0, 1.0)
		n.visible = age < float(it["life"])
		if not n.visible:
			continue
		if _terrain_mat != null and (it.has("glow") or it.has("scorch")):
			FireKit.copy_curve(_terrain_mat, mat)
		if it.has("glow"):
			mat.set_shader_parameter("intensity", float(it["glow"]) * (1.0 - t) * (1.0 - t))
			mat.set_shader_parameter("time_s", _time)
			continue
		if it.has("scorch"):
			mat.set_shader_parameter("age", t)
			mat.set_shader_parameter("time_s", _time)
			continue
		var e := 1.0 - pow(1.0 - t, 2.0)
		n.scale = Vector3.ONE * lerpf(float(it["s0"]), float(it["s1"]), e)
		n.position = at + Vector3(0, lerpf(float(it["l0"]), float(it["l1"]), e), 0)
		mat.set_shader_parameter("age", t)
		mat.set_shader_parameter("time_s", age)


# --- the storm (inferno / skyfire) -------------------------------------------------

# The heat field under the storm is shaped by where the meteors actually land:
# every landing on land becomes a spot (offset in cells from its storm's
# centre, born now) in the nearest storm's list, newest SPOTS_MAX kept. The
# glow shader sums them as soft lumps over a warped carpet (fire_glow header).
const SPOTS_MAX := 16
const SPOT_HOT_S := 0.35         # a spot flares up this fast...
const SPOT_COOL_S := 3.5         # ...and cools to its ember bed over this
const SPOT_BED := 0.38           # what a landed spot keeps while the storm lasts


func _heat_spot(fx: float, fy: float) -> void:
	var best = null
	var bd := 1e9
	for ar in _areas.values():
		var dx := GlobeMesh.wrap_deltaf(float(ar["cx"]), fx)
		var dy := GlobeMesh.wrap_deltaf(float(ar["cy"]), fy)
		var d := dx * dx + dy * dy
		if d < bd:
			bd = d
			best = [ar, dx, dy]
	if best == null or bd > 36.0:
		return
	var spots: Array = best[0]["spots"]
	spots.append(Vector3(best[1], best[2], _time))
	if spots.size() > SPOTS_MAX:
		spots.pop_front()


func _spot_uniform(ar: Dictionary) -> PackedVector4Array:
	var out := PackedVector4Array()
	out.resize(SPOTS_MAX)
	var spots: Array = ar["spots"]
	for i in range(spots.size()):
		var s: Vector3 = spots[i]
		var age := _time - s.z
		var flare := clampf(age / SPOT_HOT_S, 0.0, 1.0)
		var cool := clampf((age - SPOT_HOT_S) / SPOT_COOL_S, 0.0, 1.0)
		var heat := flare * lerpf(1.0, SPOT_BED, cool)
		# Each spot spreads a little as it burns, and has its own size.
		var rad := (0.9 + 0.35 * fposmod(s.x * 3.7 + s.y * 5.3, 1.0)) * (1.0 + 0.35 * cool)
		out[i] = Vector4(s.x, s.y, heat, rad)
	return out


func _tick_areas(delta: float, main, w: PopWorld, storms: Dictionary) -> void:
	var dur := float(main.spells.firestorm_duration) if main.spells.get("firestorm_duration") != null else 220.0
	for key in storms:
		var e: Dictionary = storms[key]
		var ar = _areas.get(key)
		if ar == null:
			ar = _make_area(w, int(e["cx"]), int(e["cy"]))
			_areas[key] = ar
		var elapsed := dur - float(int(e["life"]))
		var left := float(int(e["life"]))
		ar["env"] = clampf(elapsed / RAMP_IN_TURNS, 0.0, 1.0) * clampf(left / RAMP_OUT_TURNS, 0.0, 1.0)
		ar["gone"] = 0.0
	for key in _areas.keys():
		var ar: Dictionary = _areas[key]
		if not storms.has(key):
			ar["gone"] = float(ar.get("gone", 0.0)) + delta
			ar["env"] = maxf(0.0, float(ar["env"]) - delta / 1.5)
			for p in ar["emit"]:
				(p as GPUParticles3D).emitting = false
			VfxLights.kill(int(ar.get("lid", -1)))
			if float(ar["gone"]) > AREA_LINGER:
				(ar["node"] as Node).queue_free()
				_areas.erase(key)
				continue
		_apply_area(ar, w)


func _make_area(w: PopWorld, cx: int, cy: int) -> Dictionary:
	var node := Node3D.new()
	add_child(node)
	var fx := float(cx)
	var fy := float(cy)
	var gm := FireKit.material("fire_glow")
	gm.set_shader_parameter("radius", AREA_GLOW_R)
	gm.set_shader_parameter("carpet_half", AREA_HALF)
	gm.set_shader_parameter("seed", fposmod(fx * 0.37 + fy * 0.71, 13.0))
	gm.set_shader_parameter("c_glow", Color(1.0, 0.36, 0.08))
	var gmi := FireKit.ground_node(node, FireKit.ground_disc(w, fx, fy, AREA_GLOW_R, 0.06, 14, 40), gm)
	var hz := FireKit.material("fire_haze")
	var hzi := FireKit.billboard(node, hz, 7.0)
	# Smoke: a few big billowing masses rising off the carpet, swelling and
	# leaning with the wind, lit orange underneath while low and greying and
	# thinning as they climb (fire_smoke.gdshader draws each one from noise).
	var spm := FireKit.smoke_pm(Vector3(AREA_HALF * 0.75, 0.15, AREA_HALF * 0.75), 1.1, 10.0,
			Color(0.13, 0.11, 0.10, 0.78), Vector3(0.32, 0.12, -0.18))
	spm.scale_curve = FireKit.curve_tex([Vector2(0, 0.4), Vector2(0.35, 0.8), Vector2(1, 1.7)])
	spm.angular_velocity_min = -8.0
	spm.angular_velocity_max = 8.0
	# (firestorm_detail) fewer, darker billows, premultiplied and depth-faded,
	# lit orange from below; the classic look is 18 mid-grey ones.
	var smk: GPUParticles3D = FireKit.billow(node, 11, 7.0, spm, 4.2, 1.1, "fire_smoke_soft",
			VfxKit.ATMOSPHERE) \
		if detail else FireKit.billow(node, 18, 7.0, spm, 3.4, 1.0, "fire_smoke", VfxKit.ATMOSPHERE)
	# Embers drifting up off the burning ground.
	var emb := FireKit.particles(node, 50, 2.6,
			FireKit.ember_pm(AREA_HALF * 0.9, 0.4, 1.7, 35.0, -0.25), 0.08, "dot", true, 1.8,
			VfxKit.SECONDARY)
	(emb.process_material as ParticleProcessMaterial).emission_shape = \
			ParticleProcessMaterial.EMISSION_SHAPE_BOX
	(emb.process_material as ParticleProcessMaterial).emission_box_extents = \
			Vector3(AREA_HALF, 0.2, AREA_HALF)
	smk.emitting = true
	emb.emitting = true
	# OURS: the burning carpet is a low flickering light for the storm's life.
	var carpet := VfxLights.add(fx, fy, Color(1.0, 0.45, 0.14), AREA_HALF + 4.5, 0.01,
		0.5, 0.0, -1.0, 1.0, 0.4)
	return {"lid": carpet, "node": node, "cx": fx, "cy": fy, "glow": gm, "glow_mi": gmi,
		"haze": hz, "haze_mi": hzi, "emit": [smk, emb], "env": 0.0,
		"origin": GlobeMesh.origin, "gone": 0.0, "spots": []}


func _apply_area(ar: Dictionary, w: PopWorld) -> void:
	var env := float(ar["env"])
	var fx := float(ar["cx"])
	var fy := float(ar["cy"])
	# The ground meshes are undropped absolutes: rebuild after a big rebase.
	if (GlobeMesh.origin - (ar["origin"] as Vector2)).length() > 24.0:
		ar["origin"] = GlobeMesh.origin
		(ar["glow_mi"] as MeshInstance3D).mesh = FireKit.ground_disc(w, fx, fy, AREA_GLOW_R, 0.06, 14, 40)
	VfxLights.peak(int(ar.get("lid", -1)), 0.9 * env)
	var gm: ShaderMaterial = ar["glow"]
	if _terrain_mat != null:
		FireKit.copy_curve(_terrain_mat, gm)
	gm.set_shader_parameter("intensity", 0.8 * env)
	gm.set_shader_parameter("time_s", _time)
	gm.set_shader_parameter("spot_count", (ar["spots"] as Array).size())
	gm.set_shader_parameter("spots", _spot_uniform(ar))
	var ground := GlobeMesh.cell_pos_f(w, fx, fy)
	var hz: ShaderMaterial = ar["haze"]
	hz.set_shader_parameter("strength", 0.9 * env)
	hz.set_shader_parameter("time_s", _time)
	(ar["haze_mi"] as Node3D).position = ground + Vector3(0, 1.6, 0)
	(ar["haze_mi"] as Node3D).visible = env > 0.01
	var smk: GPUParticles3D = ar["emit"][0]
	var emb: GPUParticles3D = ar["emit"][1]
	smk.position = ground + Vector3(0, 0.3, 0)
	((smk.draw_pass_1 as QuadMesh).material as ShaderMaterial).set_shader_parameter("time_s", _time)
	emb.position = ground + Vector3(0, 0.25, 0)
	ar["ground"] = ground


func _tick_sky(main) -> void:
	if variant != SKYFIRE:
		return
	var best := 0.0
	var at := Vector3.ZERO
	for ar in _areas.values():
		if float(ar["env"]) > best and ar.has("ground"):
			best = float(ar["env"])
			at = ar["ground"]
	if best <= 0.0:
		if _sky_layer != null and is_instance_valid(_sky_layer):
			_sky_layer.queue_free()
		_sky_layer = null
		_sky_mat = null
		return
	if GradeDirector.uses_exposure():
		# OURS (spell_flash = exposure): the smoke pall is a held grade through
		# the director (exposure sinks, colour drains a little), not a screen
		# rectangle; the hot cores keep their bloom and the carpet's light does
		# the red under-glow. The rectangle is gone while this holds.
		if _sky_layer != null and is_instance_valid(_sky_layer):
			_sky_layer.queue_free()
		_sky_layer = null
		_sky_mat = null
		GradeDirector.request_grade(get_instance_id(), PALL_BRIGHT * best * 0.9,
			PALL_SAT * best * 0.9, PALL_CONTRAST * best * 0.9, 1.0)
		return
	if _sky_layer == null:
		var s := FireKit.make_sky(self)
		_sky_layer = s[0]
		_sky_mat = s[1]
	FireKit.aim_sky(_sky_mat, main.camera, at, best * 0.9, 0.32)


# FIRST-USE COST: draw one of everything far down the view axis for a moment, so
# the pipelines compile at level start rather than on the first cast.
func prewarm(at: Vector3, w: PopWorld) -> void:
	if variant == ORIGINAL:
		return
	if variant == SKYFIRE:
		FireKit.prewarm_sky(self)
	var m := _make_meteor(0)
	(m["node"] as Node3D).position = at
	for k in ["emb", "smk"]:
		if m.has(k):
			(m[k] as GPUParticles3D).position = at
	if m.has("trail"):
		(m["trail"] as ShaderMaterial).set_shader_parameter("p_head", at)
		(m["trail"] as ShaderMaterial).set_shader_parameter("p_top", at + Vector3(0, 0.1, 0))
		_impacts.append({"node": m["trail_node"], "age": 0.0, "life": 0.5, "items": []})
	var d := _make_impact(w, at, 0.0, 0.0, false, false)
	if SimSmoke.on:
		FireKit.billboard(d["node"], SimSmoke.burst_material(0.0), 0.01).position = at
	for k in ["fire_glow", "fire_scorch", "fire_haze"]:
		var q := FireKit.billboard(d["node"], FireKit.material(k), 0.01)
		q.position = at
	if detail:
		var cwm := FireKit.material("fire_crown")
		var cr := FireKit.crown(d["node"], cwm)
		cr.position = at
		cr.scale = Vector3.ONE * 0.01
	var bw := FireKit.billow(d["node"], 1, 0.4,
			FireKit.smoke_pm(Vector3.ONE * 0.01, 0.1, 0.0, Color(0.1, 0.1, 0.1, 0.01)), 0.01)
	bw.position = at
	bw.emitting = true
	_impacts.append(d)
	_impacts.append({"node": m["node"], "age": 0.0, "life": 0.5, "items": []})
	for k in ["emb", "smk"]:
		if m.has(k):
			_impacts.append({"node": m[k], "age": 0.0, "life": 0.5, "items": []})
