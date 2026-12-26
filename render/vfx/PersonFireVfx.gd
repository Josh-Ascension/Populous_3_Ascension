extends Node3D
#
# THE ASCENSION LOOK OF A BURNING PERSON (OURS). Settings.person_fire_vfx:
#   "blaze"   flame tongues ON the body (fire_tongue.gdshader, the burning
#             building's), which go where he goes - thrown through the air,
#             running, falling - with a trail of embers streaming off him and
#             a trail of dark smoke behind him.
#   "volume"  the same with one small 3D simulated fire on him (SimFire.gd) in
#             place of the tongues. Ascension's since beta 10.
# "original" draws nothing here: Main drops the decoded puff sprite runs.
#
# THE ORIGINAL'S MECHANISM, read not changed. There is no burning state: a
# person's `blast_timer` (+0xa4; Blast's shockwave sets 16..31, the stun 0x18,
# an area death rewrites it to 4 every turn) counts down once a turn, and while
# it is above zero `People._puff_turn` raises a "puff" event (a smoke puff run)
# with a flame puff too while it is above PUFF_FLAME_ABOVE (8). Main's puff
# handler hands the person to add() instead of dropping the runs while this
# look is on; from then on the timer drives everything here:
#   * flames   full above PUFF_FLAME_ABOVE + 4, fading to nothing at 8, as the
#              original's flame puffs stop;
#   * smoke    for as long as the timer runs, as the smoke puffs do.
# The original's runs are HELD where they were made, so they trail behind a
# thrown brave; here the tongues ride on him and the particles (world space)
# make the trail.
#
# Positions are the person's DRAWN point (his sprite node, which the 3D Meshy
# brave also stands on: render/UnitModels.gd), so it works for both. One
# MultiMesh, one ember system and one smoke system for every burning person:
# the particles emit from a small points texture of the burning people, rewritten
# each frame. Nothing runs while nobody burns (is_idle()).

const FireKit = preload("res://render/vfx/FireKit.gd")
const SimFire = preload("res://render/vfx/SimFire.gd")

const ORIGINAL := "original"
const BLAZE := "blaze"
const BODY_FIRE := 1.35              # wu: the 3D flame's height on a person

const PUFF_FLAME_ABOVE := 8          # People.PUFF_FLAME_ABOVE
const TONGUES := 5                   # per person
const MAX_PEOPLE := 64
const BODY := 0.42                   # wu: where on him the fire sits (feet -> chest)
const FADE_S := 0.35
const LINGER_S := 1.8                # the trail's particles finish before the systems go

var variant := ORIGINAL
var _time := 0.0
var _on: Array = []                  # [{p, fade, seed}]
var _mmi: MultiMeshInstance3D = null
var _mat: ShaderMaterial = null
var _emb: GPUParticles3D = null
var _smk: GPUParticles3D = null
var _emb_img: Image = null
var _emb_tex: ImageTexture = null
var _smk_img: Image = null
var _smk_tex: ImageTexture = null
var _seed_n := 0
var _idle_t := 0.0
var _shown_last := 0


func is_idle() -> bool:
	return _on.is_empty() and _mmi == null


# A person's puff turn. Identity, not content: a person's Dictionary changes
# every tick, so it must never be a Dictionary key (CLAUDE.md).
func add(p: Dictionary) -> void:
	for e in _on:
		if is_same(e["p"], p):
			e["fade"] = 1.0
			return
	if _on.size() >= MAX_PEOPLE:
		return
	_seed_n += 1
	_on.append({"p": p, "fade": 1.0, "seed": float(_seed_n) * 13.37})


func update(delta: float, main) -> void:
	var v := String(main.settings.person_fire_vfx) if main.settings != null else ORIGINAL
	if v != variant:
		_free_nodes()           # rebuilt for the new look; the burning list stays
		variant = v
	if variant == ORIGINAL:
		_on.clear()
		return
	_time += delta
	if _on.is_empty():
		# Let the last embers and smoke finish before the systems go.
		if _mmi != null:
			for i in range(_shown_last):
				_mmi.multimesh.set_instance_custom_data(i, Color(0, 0, 0, 0))
			_shown_last = 0
			for ps in [_emb, _smk]:
				if ps != null:
					(ps as GPUParticles3D).emitting = false
			_idle_t += delta
			if _idle_t >= LINGER_S:
				_free_nodes()
		return
	_idle_t = 0.0
	if _mmi == null:
		_build()
	var emb_pts := PackedVector3Array()
	var smk_pts := PackedVector3Array()
	var mm := _mmi.multimesh
	var shown := 0
	for e in _on.duplicate():
		var p: Dictionary = e["p"]
		var node = p.get("node")
		var timer := int(p.get("blast_timer", 0))
		var alive: bool = node != null and is_instance_valid(node) and (node as Node3D).visible
		if timer <= 0 or not alive:
			e["fade"] = float(e["fade"]) - delta / FADE_S
			if float(e["fade"]) <= 0.0 or not alive:
				_on.erase(e)
				continue
		var at: Vector3 = (node as Node3D).global_position if (node as Node3D).is_inside_tree() \
			else (node as Node3D).position
		# His motion, smoothed: the flames sweep back from it.
		var vel: Vector3 = e.get("vel", Vector3.ZERO)
		if e.has("last") and delta > 0.0:
			var inst: Vector3 = (at - (e["last"] as Vector3)) / delta
			if inst.length() < 60.0:          # a reseat, not a flight
				vel = vel.lerp(inst, clampf(delta * 10.0, 0.0, 1.0))
		e["last"] = at
		e["vel"] = vel
		var axis := (Vector3.UP * 1.6 - vel * 0.22).normalized()
		if axis.y < 0.15:
			axis = (axis + Vector3.UP * 0.4).normalized()
		var flame := clampf(float(timer - PUFF_FLAME_ABOVE) / 4.0, 0.0, 1.0) * float(e["fade"])
		var s := float(e["seed"])
		if flame > 0.01 and SimFire.is_sim(variant):
			var hh := BODY_FIRE * (0.7 + 0.3 * flame)
			var right := axis.cross(Vector3(sin(s), 0.0, cos(s))).normalized()
			mm.set_instance_transform(shown, Transform3D(Basis(right * hh * SimFire.WIDE * 0.8,
				axis * hh * SimFire.TALL, right.cross(axis) * hh * SimFire.WIDE * 0.8), at))
			mm.set_instance_custom_data(shown, Color(s, 0.0, 0.0, flame))
			shown += 1
			emb_pts.append(at + Vector3(0, BODY * 0.8, 0))
		elif flame > 0.01:
			for k in range(TONGUES):
				if shown >= mm.instance_count:
					break
				var a := s + float(k) * 2.39996
				var r := 0.07 + 0.06 * float(k % 2)
				var off := Vector3(cos(a) * r, BODY * (0.1 + 0.28 * float(k)), sin(a) * r)
				var sz := (0.52 - 0.05 * float(k)) * (0.75 + 0.25 * flame)
				var side := axis.cross(Vector3.FORWARD if absf(axis.z) < 0.9 else Vector3.RIGHT).normalized()
				mm.set_instance_transform(shown, Transform3D(
					Basis(side * sz * 0.95, axis * sz, axis.cross(side)), at + off))
				mm.set_instance_custom_data(shown, Color(s + float(k) * 5.1, 0.0, 0.0, flame))
				shown += 1
			emb_pts.append(at + Vector3(0, BODY * 0.8, 0))
		smk_pts.append(at + Vector3(0, BODY * 1.2, 0))
	# Slots no longer used collapse to nothing (strength 0: the shader discards).
	for i in range(shown, _shown_last):
		mm.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ZERO), Vector3.ZERO))
		mm.set_instance_custom_data(i, Color(0, 0, 0, 0))
	_shown_last = shown
	# The batch's bounds: the burning people's, padded by a tongue (the shader
	# builds the quads, so the mesh's own bounds mean nothing).
	if not smk_pts.is_empty():
		var bb := AABB(smk_pts[0], Vector3.ZERO)
		for q in smk_pts:
			bb = bb.expand(q)
		_mmi.custom_aabb = bb.grow(1.5)
	_mat.set_shader_parameter("time_s", _time)
	_feed(_emb, emb_pts, true)
	_feed(_smk, smk_pts, false)


func _feed(ps: GPUParticles3D, pts: PackedVector3Array, emb: bool) -> void:
	if ps == null:
		return
	if pts.is_empty():
		ps.emitting = false
		return
	var img: Image = _emb_img if emb else _smk_img
	var tex: ImageTexture = _emb_tex if emb else _smk_tex
	var n := mini(pts.size(), MAX_PEOPLE)
	for i in range(MAX_PEOPLE):
		var q := pts[i % n]
		img.set_pixel(i, 0, Color(q.x, q.y, q.z, 1.0))
	tex.update(img)
	var pm := ps.process_material as ParticleProcessMaterial
	pm.emission_point_count = MAX_PEOPLE
	ps.amount_ratio = clampf(float(n) / 6.0, 0.2, 1.0)
	ps.emitting = true


func _points(ps: GPUParticles3D) -> Array:
	var img := Image.create(MAX_PEOPLE, 1, false, Image.FORMAT_RGBF)
	var tex := ImageTexture.create_from_image(img)
	var pm := ps.process_material as ParticleProcessMaterial
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_POINTS
	pm.emission_point_texture = tex
	pm.emission_point_count = MAX_PEOPLE
	return [img, tex]


func _build() -> void:
	var sim := SimFire.is_sim(variant)
	_mat = SimFire.material() if sim else FireKit.material("fire_tongue")
	_mat.set_shader_parameter("climb", 2.0)
	_mat.set_shader_parameter("intensity", 1.0)
	_mat.set_shader_parameter("hdr", 1.7)
	if sim:
		_mat.set_shader_parameter("density", 34.0)
		_mat.set_shader_parameter("heat", 1.15)
		_mat.set_shader_parameter("steps", 20)
		_mat.set_shader_parameter("soft", 0.08)
		_mat.set_shader_parameter("upright", 0.25)    # a thrown man's flames still sweep back
	else:
		_mat.set_shader_parameter("wind", Vector2.ZERO)
	var q := QuadMesh.new()
	q.size = Vector2.ONE
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = SimFire.mesh() if sim else q
	mm.instance_count = MAX_PEOPLE * (1 if sim else TONGUES)
	_shown_last = mm.instance_count
	_mmi = MultiMeshInstance3D.new()
	_mmi.multimesh = mm
	_mmi.material_override = _mat
	_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mmi)
	_emb = FireKit.particles(self, 120, 1.0,
			FireKit.ember_pm(0.15, 0.4, 1.4, 60.0, -0.3, Color(1.0, 0.68, 0.3)), 0.09, "dot",
			true, 2.0)
	_emb.visibility_aabb = AABB(Vector3(-1e4, -1e3, -1e4), Vector3(2e4, 2e3, 2e4))
	var e := _points(_emb)
	_emb_img = e[0]
	_emb_tex = e[1]
	# Smoke trail behind every burning person.
	_smk = FireKit.billow(self, 80, 1.8,
			FireKit.smoke_pm(Vector3.ZERO, 0.4, 25.0, Color(0.30, 0.28, 0.26, 0.6),
				Vector3(0.15, 0.25, -0.1)), 0.75, 1.0)
	_smk.visibility_aabb = AABB(Vector3(-1e4, -1e3, -1e4), Vector3(2e4, 2e3, 2e4))
	var s := _points(_smk)
	_smk_img = s[0]
	_smk_tex = s[1]


func _free_nodes() -> void:
	for n in [_mmi, _emb, _smk]:
		if n != null and is_instance_valid(n):
			(n as Node).queue_free()
	_mmi = null
	_emb = null
	_smk = null
	_mat = null


func clear() -> void:
	_on.clear()
	_free_nodes()


func burning_count() -> int:
	return _on.size()
