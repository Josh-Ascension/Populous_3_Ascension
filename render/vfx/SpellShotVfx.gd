extends Node3D
#
# THE ASCENSION LOOK OF THE SPELL SHOT (OURS). Settings.spell_shot_vfx:
#   "original" — the decoded sparks (effect subtype 4, sprites 322..325), drawn
#                by Main._spawn_bolt_spark; this file takes no part.
#   "ribbon"   — the same trail points drawn as one glowing rope: a white-hot
#                head that sweeps smoothly along the path, cooling and thinning
#                behind it, a launch flash at the muzzle and a flash at the
#                arrival.
#   "motes"    — "ribbon" shedding glowing motes from the head as it flies, and
#                a spray of sparks at the arrival.
#   "weave"    — a literal glowing rope: three strands twisted round a fainter
#                core, unwinding from the head, with the arrival sparks.
#   "sparkle"  — the ORIGINAL's chain of sparks, finer: one small glint per
#                decoded trail point (a hot core, a four-point star, a soft
#                halo), twinkling, each a little different, dimming over the
#                decoded spark life; a pixel-thin faint thread through them and
#                a small bright head. No rope. An option for the spell shot, and
#                what the reincarnation rite's stone shots draw under
#                rite_vfx=ascension (Settings.rite_rope).
#   "plume"    — the default: the Meteor's tapering trail made small,
#                in the spell's colour, drawn as a volume (spell_plume.gdshader)
#                with motes' own launch, head and arrival.
#
# Every spell but Blast throws this bolt (SpellShot.SUBTYPE_BOLT), and so does
# the reincarnation rite's stone tracer. Each spell gets its own colour
# (tint_for): fire orange, Lightning electric blue, Swamp green, the land spells
# earthy, the rite pale gold.
#
# RENDER ONLY. The flight, its speed, the six-turn lead, the jitter RNG draws and
# the impact turn are the sim's (sim/SpellShot.gd, Main._spell_shot_turn) and are
# untouched: Main hands this the same 20 trail points a turn it would have made
# sparks of, already in world space, plus the drawn head position each frame.
#
# Cost: one MeshInstance3D per shot, rebuilt once a game turn (<= ~140 points),
# a billboard head, and for "motes" one GPUParticles3D. Per frame only uniforms
# and two positions move. Nothing casts a shadow.

const SpellShot = preload("res://sim/SpellShot.gd")

const ORIGINAL := "original"
const RIBBON := "ribbon"
const MOTES := "motes"
const WEAVE := "weave"
# The reincarnation rite's own cord (Settings.rite_vfx; Main picks it for the
# rite's stone shots, it is not a spell_shot_vfx choice): three strands of pale
# gold wound round a bright core, motes shed along it, and it HOLDS for
# RITE_HOLD_S after the shot lands, so the cords to the last few stones hang
# between the shaman and the ring while those stones come up.
const RITE := "rite"
const RITE_HOLD_S := 0.6
# The original's spark chain, improved (see the header). The rite's shots use
# it by default; the cord above stays for A/B (--gfx rite_rope=cord).
const SPARKLE := "sparkle"
const SPARKLE_SHADER := "res://render/vfx/spell_sparkle.gdshader"
const THREAD_SHADER := "res://render/vfx/spell_thread.gdshader"
# Glint half extent (wu, the halo's edge; the hot core is about a sixth of it)
# and the size factor of each of four variants, as the original cycles four
# spark sprites (322..325). OURS, chosen.
const SPARKLE_SIZE := 0.13
const SPARKLE_VARIANTS := [1.0, 0.72, 1.25, 0.85]
const SPARKLE_HEAD := 2.0             # the head glint's size factor
const PLUME := "plume"
const PLUME_SHADER := "res://render/vfx/spell_plume.gdshader"
const PLUME_WIDE := 0.19              # half width behind the head, wu. OURS, chosen.
const PLUME_REACH := 6.5              # head to tip, wu. OURS, chosen.
const GLOW_SHADER := "res://render/vfx/spell_glow.gdshader"    # the plume's head and landing
const PLUME_BENDS := 16               # spell_plume.gdshader's bend[]
const CloudVolume = preload("res://render/CloudVolume.gd")
const RITE_ROPES := {"sparkle": SPARKLE, "cord": RITE}
# PROTOTYPES on top of "sparkle" for the SPELL shot (Settings.sparkle_plus; the
# rite's chain never takes them). Each value turns on one, "all" every one:
#   "glow"       the cores written in HDR so the environment glow blooms them, a
#                soft dark underlay so a pale glint reads over pale ground, a
#                brighter thread, a larger floor size, and a soft fade where a
#                glint meets the ground or a wall (depth texture)
#   "light"      the head carries a small light over the ground (VfxLights) and
#                the arrival flashes it
#   "character"  every trail point also sheds one small glint that moves by the
#                spell's family, in the vertex shader (SHED): embers rise,
#                insects buzz, drips fall, Lightning crackles
#   "burst"      a landing per spell: a ring of glints on the ground and a
#                spray of star sparks thrown the family's way
const PLUS_CHOICES := ["off", "glow", "light", "character", "burst", "all"]
const RING_SHADER := "res://render/vfx/spell_ring.gdshader"
const VfxLights = preload("res://render/VfxLights.gd")
# The shed glints, per tint family: [life (x the chain's), spread (wu), buzz
# (wu), drift (wu/s), size (x the chain glint), crackle]. OURS, chosen.
const SHED := {
	"default": [2.2, 0.32, 0.0, Vector3(0.0, 0.7, 0.0), 0.8, 0.0],
	"fire": [2.6, 0.40, 0.04, Vector3(0.0, 1.8, 0.0), 0.85, 0.0],
	"blood": [2.4, 0.36, 0.0, Vector3(0.0, -1.1, 0.0), 0.85, 0.0],
	"lightning": [1.3, 0.70, 0.0, Vector3.ZERO, 0.8, 1.0],
	"swamp": [2.6, 0.26, 0.0, Vector3(0.0, -1.5, 0.0), 0.8, 0.0],
	"earth": [2.0, 0.36, 0.0, Vector3(0.0, -2.2, 0.0), 0.75, 0.0],
	"air": [2.6, 0.30, 0.20, Vector3(0.6, 0.4, 0.0), 0.75, 0.0],
	"swarm": [3.4, 0.30, 0.38, Vector3.ZERO, 0.7, 0.0],
}
# The landing spray, per family: [count, speed min, speed max (wu/s), gravity
# (wu/s2), life (s), up bias 0..1 (1 = a cone straight up)]. OURS, chosen.
const BURST := {
	"default": [22, 0.8, 2.4, Vector3(0.0, 0.6, 0.0), 0.9, 0.3],
	"fire": [30, 1.2, 3.6, Vector3(0.0, 1.2, 0.0), 1.1, 0.6],
	"blood": [26, 1.5, 4.0, Vector3(0.0, -6.0, 0.0), 0.8, 0.5],
	"lightning": [26, 5.0, 9.0, Vector3.ZERO, 0.3, 0.0],
	"swamp": [24, 1.5, 3.5, Vector3(0.0, -9.0, 0.0), 0.8, 0.8],
	"earth": [26, 2.0, 4.5, Vector3(0.0, -10.0, 0.0), 0.8, 0.8],
	"air": [22, 1.5, 3.0, Vector3(0.0, 0.3, 0.0), 0.9, 0.0],
	"swarm": [30, 0.6, 1.6, Vector3.ZERO, 1.3, 0.0],
}
const ROPE_SHADER := "res://render/vfx/spell_rope.gdshader"
const FLASH_SHADER := "res://render/lightning_flash.gdshader"

# A rope nobody has fed for this many turns lost its shot (a cancelled cast):
# let it fade rather than leave a head hanging in the air.
const STALE_TURNS := 3.0

# [core, glow, cooled] per spell name (Main's shot `spell` field).
const TINTS := {
	"default": [Color(1.0, 0.96, 0.85), Color(1.0, 0.78, 0.35), Color(0.85, 0.38, 0.10)],
	"fire": [Color(1.0, 0.92, 0.70), Color(1.0, 0.50, 0.12), Color(0.70, 0.12, 0.02)],
	"lightning": [Color(0.92, 0.96, 1.0), Color(0.38, 0.58, 1.0), Color(0.35, 0.22, 0.85)],
	"swamp": [Color(0.88, 1.0, 0.80), Color(0.35, 0.85, 0.28), Color(0.10, 0.38, 0.10)],
	"earth": [Color(1.0, 0.90, 0.72), Color(0.85, 0.58, 0.28), Color(0.45, 0.26, 0.10)],
	"air": [Color(0.94, 0.98, 1.0), Color(0.62, 0.82, 0.95), Color(0.40, 0.52, 0.62)],
	"swarm": [Color(1.0, 0.98, 0.80), Color(0.88, 0.80, 0.30), Color(0.45, 0.40, 0.10)],
	"spirit": [Color(0.92, 1.0, 1.0), Color(0.50, 0.88, 0.92), Color(0.25, 0.45, 0.60)],
	"blood": [Color(1.0, 0.86, 0.80), Color(1.0, 0.25, 0.18), Color(0.50, 0.03, 0.03)],
	"mind": [Color(1.0, 0.90, 1.0), Color(0.82, 0.42, 1.0), Color(0.40, 0.12, 0.60)],
	"death": [Color(0.95, 0.85, 1.0), Color(0.55, 0.30, 0.85), Color(0.22, 0.05, 0.35)],
	"rite": [Color(1.0, 0.98, 0.90), Color(1.0, 0.88, 0.58), Color(0.80, 0.62, 0.30)],
	# The original spark's own gold (sprites 322..325), for the rite's sparkles.
	"gold": [Color(1.0, 0.93, 0.66), Color(1.0, 0.66, 0.14), Color(0.92, 0.40, 0.06)],
}
const SPELL_FAMILY := {
	"firestorm": "fire", "volcano": "fire", "armageddon": "blood",
	"lightning": "lightning",
	"swamp": "swamp",
	"quake": "earth", "erode": "earth", "flatten": "earth", "landbridge": "earth",
	"tornado": "air", "invis": "air", "shield": "air",
	"swarm": "swarm",
	"ghost": "spirit", "teleport": "spirit", "convert": "rite",
	"bloodlust": "blood", "hypno": "mind", "aod": "death",
	"reinc_stone": "rite",
}

var now := 0.0
var _ropes: Dictionary = {}     # id -> rope state (Dictionary)
var _next_id := 1
var _items: Array = []          # one-off flashes and sprays: {node, mat, t, life, s0, s1}
var _warm_scale := 1.0          # prewarm builds everything sub-pixel
var plus := "off"               # Settings.sparkle_plus, set by Main before each feed


static func plus_has(p: String, feature: String) -> bool:
	return p == "all" or p == feature


static func family_of(spell: String) -> String:
	return SPELL_FAMILY.get(spell, "default")


static func shed_for(spell: String) -> Array:
	return SHED.get(family_of(spell), SHED["default"])


static func burst_for(spell: String) -> Array:
	return BURST.get(family_of(spell), BURST["default"])


# The plus prototypes apply to a SPELL's sparkle shot only: the rite's chain
# stays exactly as it is.
static func plus_for(v: String, spell: String, p: String) -> String:
	if v != SPARKLE or spell == "reinc_stone" or not (p in PLUS_CHOICES):
		return "off"
	return p


# A shader with SPARKLE_PLUS defined (the plain one compiles none of the plus
# paths), built once per file.
static var _plus_shaders: Dictionary = {}


static func plus_shader(path: String) -> Shader:
	if _plus_shaders.has(path):
		return _plus_shaders[path]
	var src: String = (load(path) as Shader).code
	var nl := src.find("\n")
	var sh := Shader.new()
	sh.code = src.substr(0, nl + 1) + "#define SPARKLE_PLUS\n" + src.substr(nl + 1)
	_plus_shaders[path] = sh
	return sh


static func tint_for(spell: String) -> Array:
	return TINTS[SPELL_FAMILY.get(spell, "default")]


static func uses_rope(v: String) -> bool:
	return v == RIBBON or v == MOTES or v == WEAVE or v == RITE or v == SPARKLE \
			or v == PLUME


# What the rite's stone shots draw under rite_vfx=ascension (Settings.rite_rope).
static func rite_variant(rite_rope: String) -> String:
	return RITE_ROPES.get(rite_rope, SPARKLE)


func live_count() -> int:
	return _ropes.size() + _items.size()


# One game turn's trail for shot `s`: `pts` are the decoded trail points in
# world space, in flight order (the 20 sub-steps). Their births are spread
# across the coming turn at the rate the drawn head moves (SpellShot.lerp_point:
# sub-step i is i/20 of the way through the turn), so the rope's front keeps
# pace with the head. On the arrival turn they are born at once, so the rope
# never trails the impact. `life_s` is the decoded spark life in seconds.
func feed(s: Dictionary, v: String, pts: Array, life_s: float, turn_s: float,
		arrived: bool) -> void:
	if pts.is_empty() and not arrived:
		return
	var r = _ropes.get(int(s.get("rope_fx", -1)))
	if r != null and String(r.variant) != v:
		release(s)
		r = null
	if r == null:
		if pts.is_empty():
			return
		r = _new_rope(String(s.get("spell", "")), v,
				maxf(life_s, RITE_HOLD_S) if v == RITE else life_s, turn_s)
		s["rope_fx"] = int(r.id)
		if v == SPARKLE:
			_flash(pts[0], r.tint, 0.2, 0.25, 0.8, 0.6)
		else:
			_flash(pts[0], r.tint, 0.25, 0.4, 1.6, 0.8, v == PLUME)
	var t0: float = float(r.t0)
	for i in range(pts.size()):
		var p: Vector3 = pts[i]
		var birth := now - t0
		if not arrived:
			birth += float(i) / float(SpellShot.BOLT_SUBSTEPS) * turn_s
		var arcs: Array = r.pts
		var arc := 0.0
		if not arcs.is_empty():
			arc = float(arcs.back()[2]) + p.distance_to(arcs.back()[0])
		# [point, birth, arc, glint seed, glint size]: the last two are fixed
		# per point (a cosmetic sequence, not the game RNG), so a glint keeps
		# its look across the per-turn rebuilds.
		var n: int = int(r.laid)
		r.laid = n + 1
		arcs.append([p, birth, arc, fposmod(float(n) * 0.6180339 + 0.13, 1.0),
				float(SPARKLE_VARIANTS[n % SPARKLE_VARIANTS.size()])])
	r.last_feed = now
	_rebuild(r)
	if arrived:
		var end: Vector3 = (r.pts.back()[0]) if not r.pts.is_empty() else Vector3.ZERO
		place_head(s, end)
		_impact(r, end)
		release(s)


# The drawn head, every frame (Main._place_spell_shot, SpellShot.head_point).
func place_head(s: Dictionary, at: Vector3) -> void:
	var r = _ropes.get(int(s.get("rope_fx", -1)))
	if r == null or bool(r.released):
		return
	if r.glints != null:
		# "sparkle": the head is the brightest glint, the MultiMesh's last
		# instance, moved here once a frame.
		r.head_at = at
		r.head_on = true
		_write_head(r)
		if bool(r.light):
			var g := VfxLights.grid_of(at)
			r.lid = VfxLights.track(int(r.lid), g.x, g.y, r.tint[1], 2.5, 0.5, 0.05, 1.0, 0.25)
		return
	var h: MeshInstance3D = r.head
	h.position = at + (Vector3.UP * 0.35 if String(r.variant) == RITE else Vector3.ZERO)
	h.visible = true
	if String(r.variant) == PLUME:
		_plume_head(r, at)
	if r.motes != null:
		(r.motes as GPUParticles3D).position = at
		(r.motes as GPUParticles3D).emitting = true


# The shot has gone (arrived, cancelled, or the look changed under it): the
# rope stops growing and fades out over its points' remaining life.
func release(s: Dictionary) -> void:
	var id := int(s.get("rope_fx", -1))
	s.erase("rope_fx")
	var r = _ropes.get(id)
	if r == null or bool(r.released):
		return
	r.released = true
	r.release_at = now
	VfxLights.kill(int(r.lid))
	if r.motes != null:
		(r.motes as GPUParticles3D).emitting = false
	if r.glints != null:
		_write_head(r)


func tick(dt: float) -> void:
	if _ropes.is_empty() and _items.is_empty():
		return
	var t_in := Time.get_ticks_usec() if not _stress.is_empty() else 0
	_tick(dt)
	if not _stress.is_empty():
		_prof_usec += Time.get_ticks_usec() - t_in


func _tick(dt: float) -> void:
	now += dt
	var dead: Array = []
	for id in _ropes:
		var r: Dictionary = _ropes[id]
		var rel := now - float(r.t0)
		(r.mat as ShaderMaterial).set_shader_parameter("now", rel)
		if String(r.variant) == PLUME and bool(r.released):
			(r.mat as ShaderMaterial).set_shader_parameter("after", now - float(r.release_at))
			(r.mesh as MeshInstance3D).visible = now - float(r.release_at) < float(r.life)
		if r.glint_mat != null:
			(r.glint_mat as ShaderMaterial).set_shader_parameter("now", rel)
		if not bool(r.released) and now - float(r.last_feed) > STALE_TURNS * float(r.turn_s):
			r.released = true
			r.release_at = now
			if r.motes != null:
				(r.motes as GPUParticles3D).emitting = false
			if r.glints != null:
				_write_head(r)
		var h: MeshInstance3D = r.head
		var hm: ShaderMaterial = r.head_mat
		var hk := 1.0
		if bool(r.released):
			hk = clampf(1.0 - (now - float(r.release_at)) / 0.15, 0.0, 1.0)
		hm.set_shader_parameter("intensity", 1.1 * hk * (0.85 + 0.15 * sin(now * 37.0)))
		h.visible = h.visible and hk > 0.0
		var last_birth: float = float(r.pts.back()[1]) if not r.pts.is_empty() else 0.0
		var tail_done: bool = rel > last_birth + float(r.keep)
		var motes_done: bool = r.motes == null or now - float(r.release_at) > 1.0
		if bool(r.released) and tail_done and motes_done and hk <= 0.0:
			dead.append(id)
	for id in dead:
		(_ropes[id].node as Node).queue_free()
		_ropes.erase(id)
	var keep: Array = []
	for it in _items:
		it.t += dt
		var k: float = float(it.t) / float(it.life)
		if k >= 1.0:
			(it.node as Node).queue_free()
			continue
		if it.mat != null:
			(it.mat as ShaderMaterial).set_shader_parameter("age", k)
			(it.node as Node3D).scale = Vector3.ONE * lerpf(float(it.s0), float(it.s1), sqrt(k)) \
					* float(it.get("w", 1.0))
		keep.append(it)
	_items = keep


# First-use cost (as BlastVfx.prewarm): fly a three-point rope of variant `v`
# far down the view axis, sub-pixel, and land it at once, so its shaders and
# particle pipelines compile now rather than as a stall on the first cast.
func prewarm(v: String, at: Vector3, right: Vector3) -> void:
	if not uses_rope(v):
		return
	var s := {"spell": "warm"}
	_warm_scale = 0.001
	feed(s, v, [at, at + right * 0.01, at + right * 0.02], 0.2, 0.083, false)
	place_head(s, at)
	feed(s, v, [at + right * 0.03], 0.2, 0.083, true)
	_warm_scale = 1.0


# Harness bench (Main --rope-stress N): N synthetic shots of look `v` flying in
# a fan round `centre` for ever, each a five-turn flight of 20 points a turn
# like a real cast, cycling the spell families. Draw cost only; no sim.
const STRESS_SPELLS := ["lightning", "firestorm", "swamp", "swarm", "convert", "landbridge"]
var _stress: Array = []
var _stress_t := 0.0
# The bench's own clock: script time spent in this node (feeds, heads, tick),
# printed as ROPE_PROF every 120 turns. Wall microseconds, script side only.
var _prof_usec := 0
var _prof_frames := 0
var _prof_turns := 0


func stress(dt: float, n: int, v: String, centre: Vector3, turn_s: float, life_turns := 7) -> void:
	if not uses_rope(v):
		return
	var t_in := Time.get_ticks_usec()
	_prof_frames += 1
	while _stress.size() < n:
		var i := _stress.size()
		_stress.append({"s": {"spell": STRESS_SPELLS[i % STRESS_SPELLS.size()]},
			"turn": i % 6, "ang": float(i) * 2.39996})
	_stress_t += dt
	for e in _stress:
		var a: float = e.ang
		var from := centre + Vector3(cos(a), 0.0, sin(a)) * 1.0
		var to := centre + Vector3(cos(a), 0.0, sin(a)) * 8.0
		if _stress_t >= turn_s:
			var t: int = e.turn
			if t < 5:
				var pts: Array = []
				for k in range(SpellShot.BOLT_SUBSTEPS):
					var f := (float(t) + float(k + 1) / float(SpellShot.BOLT_SUBSTEPS)) / 5.0
					pts.append(from.lerp(to, f) + Vector3.UP * (sin(f * PI) * 1.2
							+ 0.05 * sin(float(k) * 12.9898 + float(t))))
				feed(e.s, v, pts, float(life_turns) * turn_s, turn_s, t == 4)
			e.turn = (t + 1) % 9
		elif int(e.turn) >= 1 and int(e.turn) <= 4:
			var f2 := (float(int(e.turn) - 1) + _stress_t / turn_s) / 5.0
			place_head(e.s, from.lerp(to, f2) + Vector3.UP * sin(f2 * PI) * 1.2)
	if _stress_t >= turn_s:
		_stress_t = 0.0
		_prof_turns += 1
	_prof_usec += Time.get_ticks_usec() - t_in
	if _prof_turns >= 120:
		print("ROPE_PROF n=%d look=%s plus=%s script_us_per_frame=%.1f live=%d frames=%d" % [
			n, v, plus, float(_prof_usec) / float(maxi(_prof_frames, 1)), live_count(), _prof_frames])
		_prof_usec = 0
		_prof_frames = 0
		_prof_turns = 0


# --- building ---------------------------------------------------------------

func _new_rope(spell: String, v: String, life_s: float, turn_s: float) -> Dictionary:
	var tint: Array = tint_for(spell)
	var node := Node3D.new()
	add_child(node)
	var mi := MeshInstance3D.new()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The shader moves vertices off their points (width, helix, writhe), and
	# the terrain's curvature drop is already in the points: a generous margin.
	mi.extra_cull_margin = 8.0
	if v == SPARKLE and spell == "reinc_stone":
		tint = TINTS["gold"]
	var pl := plus_for(v, spell, plus)
	var shed: Array = shed_for(spell) if plus_has(pl, "character") else []
	var mat := ShaderMaterial.new()
	if pl != "off":
		mat.shader = plus_shader(THREAD_SHADER)
		if plus_has(pl, "glow"):
			mat.set_shader_parameter("intensity", 0.42)
		if not shed.is_empty():
			mat.set_shader_parameter("crackle", 0.07 * float(shed[5]) * _warm_scale)
	else:
		mat.shader = load(PLUME_SHADER if v == PLUME
				else (THREAD_SHADER if v == SPARKLE else ROPE_SHADER))
	mat.set_shader_parameter("life", life_s)
	mat.set_shader_parameter("c_core", tint[0])
	mat.set_shader_parameter("c_glow", tint[1])
	mat.set_shader_parameter("c_old", tint[2])
	mat.set_shader_parameter("now", 0.0)
	if v == WEAVE:
		mat.set_shader_parameter("width", 0.07)
		mat.set_shader_parameter("intensity", 0.6)
		mat.set_shader_parameter("writhe", 0.0)
	if v == RITE:
		mat.set_shader_parameter("width", 0.085)
		mat.set_shader_parameter("strand_w", 0.05)
		mat.set_shader_parameter("strand_r", 0.09)
		mat.set_shader_parameter("twist", 5.0)
		mat.set_shader_parameter("spin", 9.0)
		mat.set_shader_parameter("writhe", 0.02)
		mat.set_shader_parameter("intensity", 0.8)
		mat.set_shader_parameter("hold", 1.0)
	if v == PLUME:
		var noise := CloudVolume.textures()
		if not noise.is_empty():
			mat.set_shader_parameter("noise_tex", noise[1])
		mat.set_shader_parameter("r_wide", PLUME_WIDE * _warm_scale)
		mat.set_shader_parameter("reach", PLUME_REACH)
		mat.set_shader_parameter("speed", SpellShot.units_to_cell_f(SpellShot.BOLT_TOTAL_UNITS) / turn_s)
		mi.visible = false            # until the head is placed
		mi.ignore_occlusion_culling = true
	elif _warm_scale < 1.0:
		for k in ["width", "strand_w", "strand_r", "writhe", "min_px"]:
			mat.set_shader_parameter(k, 0.0001)
	mi.material_override = mat
	node.add_child(mi)
	# "sparkle": the glints, one MultiMesh instance per trail point.
	var glints: MultiMeshInstance3D = null
	var glint_mat: ShaderMaterial = null
	if v == SPARKLE:
		glint_mat = ShaderMaterial.new()
		glint_mat.shader = plus_shader(SPARKLE_SHADER) if pl != "off" else load(SPARKLE_SHADER)
		if plus_has(pl, "glow"):
			glint_mat.set_shader_parameter("hdr", 2.6)
			glint_mat.set_shader_parameter("soft", 1.0)
			glint_mat.set_shader_parameter("shade", 0.5)
			glint_mat.set_shader_parameter("min_px", 3.2)
		if not shed.is_empty():
			glint_mat.set_shader_parameter("shed_life", float(shed[0]))
			glint_mat.set_shader_parameter("shed_spread", float(shed[1]) * _warm_scale)
			glint_mat.set_shader_parameter("shed_buzz", float(shed[2]) * _warm_scale)
			glint_mat.set_shader_parameter("shed_drift", (shed[3] as Vector3) * _warm_scale)
			glint_mat.set_shader_parameter("crackle", float(shed[5]))
		glint_mat.set_shader_parameter("life", life_s)
		glint_mat.set_shader_parameter("size", SPARKLE_SIZE * _warm_scale)
		glint_mat.set_shader_parameter("c_core", tint[0])
		glint_mat.set_shader_parameter("c_glow", tint[1])
		glint_mat.set_shader_parameter("c_old", tint[2])
		glint_mat.set_shader_parameter("now", 0.0)
		if _warm_scale < 1.0:
			glint_mat.set_shader_parameter("min_px", 0.0001)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		var gq := QuadMesh.new()
		gq.size = Vector2.ONE
		mm.mesh = gq
		glints = MultiMeshInstance3D.new()
		glints.multimesh = mm
		glints.material_override = glint_mat
		glints.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		glints.extra_cull_margin = 8.0
		node.add_child(glints)
	# The head: a hot point of light riding the drawn head position.
	var hm := ShaderMaterial.new()
	hm.shader = load(GLOW_SHADER if v == PLUME else FLASH_SHADER)
	hm.set_shader_parameter("c_hot", tint[0])
	hm.set_shader_parameter("c_rim", tint[1])
	hm.set_shader_parameter("rays", 0.35)
	hm.set_shader_parameter("age", 0.0)
	hm.set_shader_parameter("intensity", 1.1)
	hm.set_shader_parameter("rays", 0.6 if v == SPARKLE else 0.35)
	var head := _billboard(hm, 0.55 if v == SPARKLE else (0.7 if v == PLUME else 1.3))
	head.visible = false
	node.add_child(head)
	var motes: GPUParticles3D = null
	if v == MOTES or v == RITE:
		motes = _motes(tint)
		node.add_child(motes)
	var r := {"id": _next_id, "variant": v, "tint": tint, "node": node, "mesh": mi,
		"mat": mat, "head": head, "head_mat": hm, "motes": motes, "pts": [],
		"glints": glints, "glint_mat": glint_mat, "laid": 0,
		"head_at": Vector3.ZERO, "head_on": false,
		"spell": spell, "plus": pl, "shed": shed, "lid": -1,
		"light": plus_has(pl, "light") and _warm_scale >= 1.0,
		"burst": plus_has(pl, "burst"),
		# How long a trail point is kept: the shed glints outlive the chain's.
		"keep": life_s * (float(shed[0]) if not shed.is_empty() else 1.0),
		"t0": now, "life": life_s, "turn_s": turn_s, "last_feed": now,
		"released": false, "release_at": now}
	_ropes[_next_id] = r
	_next_id += 1
	return r


func _rebuild(r: Dictionary) -> void:
	var pts: Array = r.pts
	var rel := now - float(r.t0)
	# Drop points that have already run their life.
	while String(r.variant) != PLUME and pts.size() > 2 and rel - float(pts[1][1]) > float(r.keep):
		pts.pop_front()
	var n := pts.size()
	var mi: MeshInstance3D = r.mesh
	if r.glints != null:
		_rebuild_glints(r)
	if n < 2:
		mi.mesh = null
		return
	if String(r.variant) == PLUME:
		_rebuild_plume(r)
		return
	var strands := [-1.0]
	if String(r.variant) == WEAVE or String(r.variant) == RITE:
		strands = [-1.0, 0.0, 1.0, 2.0]
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	var tans := PackedVector3Array()
	tans.resize(n)
	for i in range(n):
		var a: Vector3 = pts[maxi(i - 1, 0)][0]
		var b: Vector3 = pts[mini(i + 1, n - 1)][0]
		var t := b - a
		tans[i] = t.normalized() if t.length_squared() > 1e-10 else Vector3.RIGHT
	for st in strands:
		var base := verts.size()
		for i in range(n):
			var p: Vector3 = pts[i][0]
			for side in [-1.0, 1.0]:
				verts.append(p)
				norms.append(tans[i])
				uvs.append(Vector2(side, float(pts[i][2])))
				uv2s.append(Vector2(float(pts[i][1]), st))
		for i in range(n - 1):
			var a := base + i * 2
			idx.append_array(PackedInt32Array([a, a + 1, a + 2, a + 1, a + 3, a + 2]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mi.mesh = mesh


# How far above the shot's own path its trail is drawn, wu. The engine stands a
# spark's sprite on its point (bottom-centre, docs/formats/hspr.md "The anchor";
# the spark is anim 1, class 1), so its middle is half a sprite above the path.
# These looks are centred on the line they are given, so the line goes up by that
# much. A rite's stone shots (reinc_stone) keep the look they were chosen with.
static func path_lift(spell: String, sprite_h_px: float, wu_per_px: float) -> float:
	return 0.0 if spell == "reinc_stone" else 0.5 * sprite_h_px * wu_per_px


# "plume": the chord of the points laid so far, and how far the path leaves it
# at PLUME_BENDS even steps. Each step averages the points around it, so the
# decoded jitter does not kink the trail. Once a game turn.
static func plume_path(pts: Array) -> Dictionary:
	var a: Vector3 = pts[0][0]
	var chord: Vector3 = (pts.back()[0] as Vector3) - a
	var length := chord.length()
	var dir := chord / length if length > 1e-5 else Vector3.RIGHT
	var sum: Array = []
	var got: Array = []
	for i in range(PLUME_BENDS):
		sum.append(Vector3.ZERO)
		got.append(0.0)
	for e in pts:
		var rel: Vector3 = (e[0] as Vector3) - a
		var x := rel.dot(dir)
		var f := clampf(x / maxf(length, 1e-5), 0.0, 1.0) * float(PLUME_BENDS - 1)
		var off := rel - dir * x
		var i := mini(int(f), PLUME_BENDS - 2)
		sum[i] += off * (1.0 - (f - i))
		got[i] += 1.0 - (f - i)
		sum[i + 1] += off * (f - i)
		got[i + 1] += f - i
	var bend := PackedVector3Array()
	var bulge := 0.0
	for i in range(PLUME_BENDS):
		var b: Vector3 = sum[i] / got[i] if got[i] > 1e-3 \
				else (bend[i - 1] if i > 0 else Vector3.ZERO)
		bend.append(b)
		bulge = maxf(bulge, b.length())
	return {"start": a, "dir": dir, "length": length, "bend": bend, "bulge": bulge}


func _rebuild_plume(r: Dictionary) -> void:
	var path := plume_path(r.pts)
	r.path = path
	var mat: ShaderMaterial = r.mat
	mat.set_shader_parameter("p_start", path.start)
	mat.set_shader_parameter("dir", path.dir)
	mat.set_shader_parameter("bend", path.bend)
	mat.set_shader_parameter("bend_len", path.length)
	mat.set_shader_parameter("bulge", path.bulge)
	var mi: MeshInstance3D = r.mesh
	if not (mi.mesh is BoxMesh):
		mi.mesh = BoxMesh.new()
	# The shader works in world space; the node only carries the bounds.
	mi.custom_aabb = AABB(path.start, Vector3.ZERO) \
			.expand(r.pts.back()[0]).grow(2.0 + float(path.bulge))


# Every drawn frame in flight: how far along the chord the head has come.
func _plume_head(r: Dictionary, at: Vector3) -> void:
	if not r.has("path"):
		return
	var path: Dictionary = r.path
	(r.mat as ShaderMaterial).set_shader_parameter("flown",
			maxf((at - (path.start as Vector3)).dot(path.dir), 0.0))
	(r.mesh as MeshInstance3D).visible = true



# "sparkle": one glint per live trail point (<= 140 for a spell's seven-turn
# spark life, 80 for the rite's four), written once a game turn.
func _rebuild_glints(r: Dictionary) -> void:
	var pts: Array = r.pts
	var mm: MultiMesh = (r.glints as MultiMeshInstance3D).multimesh
	var n := pts.size()
	var shed: Array = r.shed
	mm.instance_count = n * (1 if shed.is_empty() else 2) + 1
	for i in range(n):
		var xf := Transform3D(Basis.IDENTITY, pts[i][0])
		mm.set_instance_transform(i, xf)
		mm.set_instance_custom_data(i, glint_custom(pts[i]))
		if not shed.is_empty():
			mm.set_instance_transform(n + i, xf)
			mm.set_instance_custom_data(n + i, shed_custom(pts[i], float(shed[4])))
	_write_head(r)


# A trail point's INSTANCE_CUSTOM (spell_sparkle.gdshader): birth, seed, size.
static func glint_custom(e: Array) -> Color:
	return Color(float(e[1]), float(e[3]), float(e[4]), 0.0)


# A trail point's SHED glint (sparkle_plus "character"): the same birth, its
# own seed, a smaller size, w = 2 (moved by the vertex shader).
static func shed_custom(e: Array, size_k: float) -> Color:
	return Color(float(e[1]), fposmod(float(e[3]) * 7.31 + 0.37, 1.0),
			float(e[4]) * size_k, 2.0)


# The head's INSTANCE_CUSTOM: nothing until it has been placed; pinned newborn
# (w = 1) in flight; once the shot has gone, an ordinary glint already half way
# through its life, so it dims out with the chain.
static func head_custom(r: Dictionary) -> Color:
	if not bool(r.head_on):
		return Color(0.0, 0.0, 0.0, 0.0)
	if bool(r.released):
		return Color(float(r.release_at) - float(r.t0) - 0.5 * float(r.life), 0.5,
				SPARKLE_HEAD, 0.0)
	return Color(0.0, 0.5, SPARKLE_HEAD, 1.0)


# The sparkle head: the MultiMesh's last instance (head_custom).
func _write_head(r: Dictionary) -> void:
	var mm: MultiMesh = (r.glints as MultiMeshInstance3D).multimesh
	var i := mm.instance_count - 1
	if i < 0:
		return
	mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, r.head_at))
	mm.set_instance_custom_data(i, head_custom(r))


func _billboard(mat: ShaderMaterial, size: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2.ONE
	mi.mesh = q
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.scale = Vector3.ONE * size * _warm_scale
	mi.extra_cull_margin = 40.0
	return mi


# A one-off flash: the launch at the muzzle, the arrival at the end.
func _flash(at: Vector3, tint: Array, life: float, s0: float, s1: float, k: float,
		soft := false) -> void:
	var m := ShaderMaterial.new()
	m.shader = load(GLOW_SHADER if soft else FLASH_SHADER)
	if soft:
		m.set_shader_parameter("ground", 1.0)
	m.set_shader_parameter("c_hot", tint[0])
	m.set_shader_parameter("c_rim", tint[1])
	m.set_shader_parameter("rays", 0.5)
	m.set_shader_parameter("intensity", k)
	m.set_shader_parameter("age", 0.0)
	var b := _billboard(m, s0)
	b.position = at
	add_child(b)
	_items.append({"node": b, "mat": m, "t": 0.0, "life": life, "s0": s0, "s1": s1,
		"w": _warm_scale})


func _impact(r: Dictionary, at: Vector3) -> void:
	var tint: Array = r.tint
	if String(r.variant) == RITE:
		at += Vector3.UP * 0.4          # clear of the ground: the flash is a billboard
	if bool(r.light):
		var g := VfxLights.grid_of(at)
		VfxLights.kill(int(r.lid))
		VfxLights.add(g.x, g.y, tint[1], 3.5, 0.9, 0.02, 0.03, 0.4)
	if bool(r.burst):
		_burst(r, at)
		return
	if String(r.variant) == SPARKLE:
		# A glint, not a blast: a small flash and a few sparks let go.
		_flash(at, tint, 0.3, 0.4, 1.4, 1.0)
	else:
		_flash(at, tint, 0.38, 0.8, 3.2, 1.5, String(r.variant) == PLUME)
	if String(r.variant) == RIBBON:
		return
	var count := 10 if String(r.variant) == SPARKLE else 28
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.08
	pm.direction = Vector3(0, 1, 0)
	# The plume's sparks all leap up off the land; half of a round spray is under it.
	pm.spread = 75.0 if String(r.variant) == PLUME else 180.0
	pm.initial_velocity_min = 1.5
	pm.initial_velocity_max = 4.5
	pm.gravity = Vector3(0, -6.0, 0)
	pm.damping_min = 0.5
	pm.damping_max = 1.5
	pm.scale_min = 0.5
	pm.scale_max = 1.0
	pm.color_ramp = _ramp([tint[0], tint[1], Color(tint[2], 0.0)], [0.0, 0.3, 1.0])
	var p := _particles(count, 0.7, pm, 0.06 if count < 28 else 0.09)
	p.one_shot = true
	p.explosiveness = 1.0
	p.position = at
	p.emitting = true
	add_child(p)
	_items.append({"node": p, "mat": null, "t": 0.0, "life": 0.9, "s0": 1.0, "s1": 1.0})


# sparkle_plus "burst": the landing. A flash, a ring of glints spreading over
# the ground, and star sparks thrown the spell family's way.
func _burst(r: Dictionary, at: Vector3) -> void:
	var tint: Array = r.tint
	var b: Array = burst_for(String(r.spell))
	_flash(at, tint, 0.34, 0.5, 2.0, 1.2)
	var rm := ShaderMaterial.new()
	rm.shader = load(RING_SHADER)
	rm.set_shader_parameter("c_core", tint[0])
	rm.set_shader_parameter("c_glow", tint[1])
	rm.set_shader_parameter("age", 0.0)
	var ring := _billboard(rm, 0.5)
	ring.rotation = Vector3(-PI * 0.5, 0.0, 0.0)
	ring.position = at + Vector3.UP * 0.12
	add_child(ring)
	_items.append({"node": ring, "mat": rm, "t": 0.0, "life": 0.5, "s0": 0.5, "s1": 3.4,
		"w": _warm_scale})
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.1
	pm.direction = Vector3(0, 1, 0)
	pm.spread = lerpf(180.0, 35.0, float(b[5]))
	pm.initial_velocity_min = float(b[1])
	pm.initial_velocity_max = float(b[2])
	pm.gravity = b[3]
	pm.damping_min = 0.6
	pm.damping_max = 1.6
	pm.scale_min = 0.5
	pm.scale_max = 1.1
	if family_of(String(r.spell)) == "swarm":
		pm.turbulence_enabled = true
		pm.turbulence_noise_strength = 2.5
		pm.turbulence_noise_scale = 1.5
	pm.color_ramp = _ramp([tint[0], tint[1], Color(tint[2], 0.0)], [0.0, 0.35, 1.0])
	var p := _particles(int(b[0]), float(b[4]), pm, 0.16, _star())
	p.one_shot = true
	p.explosiveness = 1.0
	p.position = at + Vector3.UP * 0.1
	p.emitting = true
	add_child(p)
	_items.append({"node": p, "mat": null, "t": 0.0, "life": float(b[4]) + 0.3,
		"s0": 1.0, "s1": 1.0})


func _motes(tint: Array) -> GPUParticles3D:
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.12
	pm.direction = Vector3(0, 1, 0)
	pm.spread = 180.0
	pm.initial_velocity_min = 0.15
	pm.initial_velocity_max = 0.7
	pm.gravity = Vector3(0, 0.25, 0)
	pm.damping_min = 0.4
	pm.damping_max = 0.9
	pm.scale_min = 0.45
	pm.scale_max = 1.0
	pm.color_ramp = _ramp([Color(tint[0], 1.0), Color(tint[1], 0.9), Color(tint[2], 0.0)],
			[0.0, 0.35, 1.0])
	var p := _particles(90, 1.0, pm, 0.11)
	p.emitting = false
	return p


func _particles(amount: int, life: float, pm: ParticleProcessMaterial, size: float,
		tex: Texture2D = null) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.local_coords = false
	p.use_fixed_seed = true
	p.seed = 4242
	p.visibility_aabb = AABB(Vector3(-12, -12, -12), Vector3(24, 24, 24))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(size, size) * _warm_scale
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = tex if tex != null else _dot()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.disable_fog = true
	q.material = m
	p.draw_pass_1 = q
	return p


static var _dot_tex: GradientTexture2D = null


static func _dot() -> GradientTexture2D:
	if _dot_tex != null:
		return _dot_tex
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.3, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.5), Color(1, 1, 1, 0)])
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(1.0, 0.5)
	t.width = 32
	t.height = 32
	_dot_tex = t
	return t


# The glint as a texture (a hot core, a four-point star, a soft halo), for the
# burst's sparks: the same mark the chain is made of.
static var _star_tex: ImageTexture = null


static func _star() -> ImageTexture:
	if _star_tex != null:
		return _star_tex
	var n := 32
	var im := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in range(n):
		for x in range(n):
			var px := (float(x) + 0.5) / float(n) * 2.0 - 1.0
			var py := (float(y) + 0.5) / float(n) * 2.0 - 1.0
			var d := sqrt(px * px + py * py)
			var v := exp(-pow(d / 0.19, 2.0)) \
					+ 0.5 * (exp(-absf(px) / 0.26) * exp(-pow(py / 0.06, 2.0))
						+ exp(-absf(py) / 0.26) * exp(-pow(px / 0.06, 2.0))) \
					+ 0.42 * exp(-d * 3.2)
			v = clampf(v * smoothstep(1.0, 0.65, d), 0.0, 1.0)
			im.set_pixel(x, y, Color(1, 1, 1, v))
	_star_tex = ImageTexture.create_from_image(im)
	return _star_tex


static func _ramp(cols: Array, offs: Array) -> GradientTexture1D:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array(offs)
	g.colors = PackedColorArray(cols)
	var t := GradientTexture1D.new()
	t.gradient = g
	return t
