extends Node3D
#
# THE ASCENSION LOOK OF VOLCANO (OURS). Settings.volcano_vfx:
#   "lava"      the burning cells drawn as flowing, glowing lava under a cooling
#               crust (render/vfx/fire_lava.gdshader), a heat light on the cone
#               and a glowing crater; before the cone, the ground over the vent
#               glows as the magma comes up.
#   "eruption"  lava, plus the ash plume and steam from the crater, a lava
#               fountain while the plug fills, glowing smoky trails on the
#               fireballs and rock bombs, dust shaken off the slopes during the
#               rumble, and heat shimmer over the crater.
#   "inferno"   eruption, plus an ash pall over the frame lit red from below by
#               the crater (the "heat glow at night").
#   "flow"      eruption, with the lava drawn as a LIQUID instead: a surface over
#               the burning cells, flow-map advected down the sim's own downhill
#               directions, its front creeping over each turn toward (never past)
#               the sim's burn, crusting as the burn decays
#               (render/vfx/LavaFlowField.gd, lava_flow.gdshader).
# "original" draws nothing here.
#
# ONE node for every volcano, made by Main and driven by update(delta, main).
# RENDER ONLY. It reads spells.active (the "volcano" effect's turn count, the
# phase clock of everything below), the world's altitudes and burn bytes, and
# the positions Main already gives its fireball sprites and rock holders
# (_fireball_nodes, _rock_nodes) — and writes none of them. The cone, the lava
# plug and its burn bytes, the fire agent's spread, the rocks, the fireballs, the
# splats and the eruption sweep are all the sim's, at the sim's turns:
#   elapsed   0..80   the rumble (shake only in the sim)
#   elapsed  81..139  the cone rises (phase 1..59)
#   phase   25..50    rocks thrown;  phase 35..59 fireballs
#   phase   30..      the plug fills and the cells burn (lava);  40.. splats
#   elapsed 160       the effect ends; the burn cools on the fire agent's clock
# The lava field is drawn wherever the burn byte is in the fire half (>= 128),
# so it spreads, cools and goes out exactly as the sim's fire does.

const FireKit = preload("res://render/vfx/FireKit.gd")
const SimSmoke = preload("res://render/vfx/SimSmoke.gd")
const BlastVfx = preload("res://render/BlastVfx.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")
const VfxLights = preload("res://render/VfxLights.gd")
const CameraImpulse = preload("res://render/CameraImpulse.gd")
const GroundScar = preload("res://render/GroundScar.gd")
const GradeDirector = preload("res://render/GradeDirector.gd")
const LavaFlowField = preload("res://render/vfx/LavaFlowField.gd")
const VfxKit = preload("res://render/VfxKit.gd")

const ORIGINAL := "original"
const LAVA := "lava"
const ERUPTION := "eruption"
const INFERNO := "inferno"
const FLOW := "flow"
const FLOW_BOX := 16             # the flow field's half-width in cells

const CONE_FIRST := 81           # Spells.VOLCANO_FIRST
const CONE_LAST := 140           # Spells.VOLCANO_LAST
const LAVA_FROM := 110           # elapsed at phase 30 (Spells.VOLCANO_LAVA_FROM)
const TURNS := 160               # Spells.VOLCANO_TURNS
const BOX := 14                  # cells either side scanned for burning ground
const SUB := 3                   # lava mesh sub-steps per cell edge
const LIFT := 0.035              # wu the lava sits above the ground
const BURN_FIRE := 128           # the burn byte's fire half
const COLD_FADE_S := 25.0        # s the cooled basalt skin lingers once all is out (OURS)

var variant := ORIGINAL
var sim := false                 # Settings.fire_smoke = "volume": simulated ash, bursts and bombs on fire
var _bursts: Array = []          # [node, material, age, life, from size, to size]
var _time := 0.0
var _vols := {}                  # Vector2i(cx, cy) -> volcano dict
var _trails := {}                # "f<id>" / "r<id>" -> trail dict
var _sky_layer: CanvasLayer = null
var _sky_mat: ShaderMaterial = null
var _terrain_mat: Material = null
var _last_turn := -1
var _frac := 0.0
var high := false                # Settings.quality = "high": the flow's lit surface
var rays := false                # ...under traced sun shadows


# Nothing erupting, flying or lit: Main skips update() while this holds and
# no spell is active (no per-frame work when idle).
func is_idle() -> bool:
	return _vols.is_empty() and _bursts.is_empty() and _trails.is_empty() and _sky_layer == null


func update(delta: float, main) -> void:
	var v := String(main.settings.volcano_vfx) if main.settings != null else ORIGINAL
	if v != variant or SimSmoke.on != sim:
		clear()
		variant = v
		sim = SimSmoke.on
	if variant == ORIGINAL:
		return
	_time += delta
	high = String(main.settings.quality) == "high" and GlobeMesh.flat
	rays = high and main.get("_sun_rays") != null
	for vol in _vols.values():
		if vol.has("field"):
			vol["field"].set_high(high, rays)
	_terrain_mat = main.terrain_mat
	var spells = main.spells
	var w: PopWorld = main.world
	if spells == null or w == null:
		return
	var turn := int(main.turn_clock.game_turns)
	var new_turn := turn != _last_turn
	_last_turn = turn
	var frac: float = main.turn_clock.frac()
	_frac = frac
	var seen := {}
	for e in spells.active:
		if String(e.get("spell", "")) != "volcano" or bool(e.get("done", false)):
			continue
		var key := Vector2i(int(e["cx"]), int(e["cy"]))
		seen[key] = true
		var vol = _vols.get(key)
		if vol == null:
			vol = _make_volcano(key)
			_vols[key] = vol
		vol["elapsed"] = float(int(e["turn"])) + frac
		vol["live"] = true
	for key in _vols.keys():
		var vol: Dictionary = _vols[key]
		if not seen.has(key):
			vol["live"] = false
			vol["elapsed"] = float(vol["elapsed"]) + delta * 12.0
		if new_turn:
			_scan_lava(vol, w)
			_scan_flow_lights(vol, w)
		# Freed once the fire is out and the cooled crust has faded.
		if not bool(vol["live"]) and float(vol["hot"]) <= 0.0 \
				and float(vol["elapsed"]) > TURNS + 90.0 and float(vol.get("cold", 0.0)) <= 0.0:
			VfxLights.kill(int(vol.get("lid", -1)))
			for fid in vol.get("flid", []):
				VfxLights.kill(int(fid))
			VfxKit.recycle(vol["node"])
			_vols.erase(key)
			continue
		_apply(vol, w, delta)
	if variant != LAVA:
		_tick_trails(delta, main)
	_tick_bursts(delta)
	_tick_sky(main)


func clear() -> void:
	for vol in _vols.values():
		VfxLights.kill(int(vol.get("lid", -1)))
		for fid in vol.get("flid", []):
			VfxLights.kill(int(fid))
		if is_instance_valid(vol["node"]):
			(vol["node"] as Node).queue_free()
	_vols.clear()
	for t in _trails.values():
		VfxLights.kill(int(t.get("lid", -1)))
		if is_instance_valid(t["node"]):
			(t["node"] as Node).queue_free()
	_trails.clear()
	for b in _bursts:
		if is_instance_valid(b[0]):
			(b[0] as Node).queue_free()
	_bursts.clear()
	if _sky_layer != null and is_instance_valid(_sky_layer):
		_sky_layer.queue_free()
	_sky_layer = null
	_sky_mat = null
	_last_turn = -1


# --- one volcano ---------------------------------------------------------------

func _make_volcano(key: Vector2i) -> Dictionary:
	var node := Node3D.new()
	add_child(node)
	var vol := {"node": node, "cx": key.x, "cy": key.y, "elapsed": 0.0, "live": true,
		"hot": 0.0, "sig": -1, "emit": {}}
	# The lava field: one mesh, rebuilt when the burning ground changes.
	if variant == FLOW:
		var f = LavaFlowField.new(node, key.x, key.y, FLOW_BOX)
		f.set_high(high, rays)
		vol["field"] = f
		vol["lava"] = f.mat
		vol["lava_mi"] = f.mi
	else:
		var lm := FireKit.material("fire_lava")
		var lmi := MeshInstance3D.new()
		lmi.material_override = lm
		lmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		lmi.extra_cull_margin = 80.0
		node.add_child(lmi)
		vol["lava"] = lm
		vol["lava_mi"] = lmi
	# Heat light over the cone: a ground glow, rebuilt as the cone grows.
	var gm := FireKit.material("fire_glow")
	gm.set_shader_parameter("radius", 4.5)
	gm.set_shader_parameter("inner", 0.1)
	gm.set_shader_parameter("c_glow", Color(1.0, 0.30, 0.06))
	var gmi := MeshInstance3D.new()
	gmi.material_override = gm
	gmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	gmi.extra_cull_margin = 80.0
	node.add_child(gmi)
	vol["glow"] = gm
	vol["glow_mi"] = gmi
	vol["glow_built"] = -1000.0
	# The crater's glow: a soft fire billboard sitting in the vent.
	var cm := BlastVfx._material("blast_fire", false)
	cm.set_shader_parameter("intensity", 0.0)
	cm.set_shader_parameter("rise", 0.8)
	cm.set_shader_parameter("seed", 4.0)
	cm.set_shader_parameter("c_hot", Color(1.0, 0.8, 0.4))
	cm.set_shader_parameter("c_mid", Color(1.0, 0.35, 0.05))
	vol["crater"] = cm
	vol["crater_mi"] = FireKit.billboard(node, cm, 3.0)
	if variant == LAVA:
		return vol
	# Heat shimmer over the crater.
	var hz := FireKit.material("fire_haze")
	vol["haze"] = hz
	vol["haze_mi"] = FireKit.billboard(node, hz, 6.0)
	# The ash plume: big dark puffs rising high and leaning downwind.
	var em: Dictionary = vol["emit"]
	if sim:
		vol["column"] = SimSmoke.make(node, {"height": 11.0, "r0": 1.6, "r1": 4.4, "solid": 13.0, "lean": 0.34,
			"c_smoke": Color(0.40, 0.36, 0.34), "c_shade": Color(0.085, 0.075, 0.08), "warm": 0.5})
	else:
		em["ash"] = FireKit.particles(node, 70, 7.0,
			FireKit.smoke_pm(Vector3(0.5, 0.2, 0.5), 3.2, 14.0,
				Color(0.20, 0.17, 0.16, 0.8), Vector3(0.45, -0.05, -0.25)),
			2.6, "smoke", false, 1.0, VfxKit.ATMOSPHERE)
	# Steam: paler, lower, quicker.
	em["steam"] = FireKit.particles(node, 30, 3.0,
			FireKit.smoke_pm(Vector3(0.6, 0.1, 0.6), 1.4, 30.0,
				Color(0.78, 0.75, 0.72, 0.45), Vector3(0.3, 0.2, -0.1)),
			1.4, "smoke", false, 1.0, VfxKit.ATMOSPHERE)
	# The fountain: molten spray thrown up out of the plug and falling back.
	var fp := FireKit.ember_pm(0.35, 3.5, 7.5, 22.0, 9.5, Color(1.0, 0.92, 0.6))
	em["fountain"] = FireKit.particles(node, 90, 1.3, fp, 0.2, "dot", true, 2.4, VfxKit.BODY)
	# The rumble: dust shaken off round the vent before the cone.
	var dp := FireKit.smoke_pm(Vector3(3.5, 0.05, 3.5), 0.5, 60.0,
			Color(0.55, 0.47, 0.38, 0.45), Vector3(0.15, 0.05, 0))
	em["dust"] = FireKit.particles(node, 36, 2.4, dp, 1.1, "smoke", false, 1.0, VfxKit.ATMOSPHERE)
	for p in em.values():
		(p as GPUParticles3D).emitting = false
	return vol


# The burning ground in the box round the vent: a signature to tell when it
# moved, and the heat total. Rebuilds the lava mesh when anything changed.
# `mem` remembers every corner that has burned, so the field it leaves keeps a
# skin of cooled basalt (fading on cold_fade) after the sim's fire is out.
func _scan_lava(vol: Dictionary, w: PopWorld) -> void:
	if vol.has("field"):
		var f = vol["field"]
		vol["hot"] = f.update_turn(w)
		vol["cold"] = 1.0 if bool(f.any_mem) else 0.0
		return
	var cx := int(vol["cx"])
	var cy := int(vol["cy"])
	var n := 2 * BOX + 2
	if not vol.has("mem"):
		var mm := PackedByteArray()
		mm.resize(n * n)
		vol["mem"] = mm
	var mem: PackedByteArray = vol["mem"]
	var alts := PackedInt32Array()
	var heats := PackedFloat32Array()
	alts.resize(n * n)
	heats.resize(n * n)
	var sig := 0
	var hot := 0.0
	var any_mem := false
	for j in range(n):
		for i in range(n):
			var k := j * n + i
			var b := w.get_burn(cx - BOX + i, cy - BOX + j)
			var h := clampf(float(b - BURN_FIRE) / 127.0, 0.0, 1.0) if b > BURN_FIRE else 0.0
			heats[k] = h
			hot += h
			if b > BURN_FIRE:
				mem[k] = 1
				sig = (sig * 31 + b * 7 + i * 131 + j) & 0x3fffffff
			if mem[k] != 0:
				any_mem = true
				var a := w.get_alt(cx - BOX + i, cy - BOX + j)
				alts[k] = a
				sig = (sig * 17 + a + k) & 0x3fffffff
	vol["mem"] = mem
	vol["hot"] = hot
	var moved := (GlobeMesh.origin - (vol.get("origin", GlobeMesh.origin) as Vector2)).length() > 24.0
	if sig == int(vol["sig"]) and not moved:
		return
	vol["sig"] = sig
	vol["origin"] = GlobeMesh.origin
	if not any_mem:
		(vol["lava_mi"] as MeshInstance3D).mesh = null
		return
	# Altitudes for every corner a drawn quad touches.
	for j in range(n):
		for i in range(n):
			if mem[j * n + i] == 0:
				alts[j * n + i] = w.get_alt(cx - BOX + i, cy - BOX + j)
	(vol["lava_mi"] as MeshInstance3D).mesh = _lava_mesh(cx, cy, n, alts, heats, mem)


# OURS (vfx_lights): where the lava has run to. The burning ground beyond the
# crater, split into four quadrants about the vent; the two hottest become flow
# lights (one per tongue, capped at two so the crater and the bombs keep their
# share of the field's eight). Read at the sim's turns, 15x15 samples of the burn.
func _scan_flow_lights(vol: Dictionary, w: PopWorld) -> void:
	if int(vol.get("lid", -1)) < 0:
		vol["fl"] = []
		return
	var cx := int(vol["cx"])
	var cy := int(vol["cy"])
	var sum := [0.0, 0.0, 0.0, 0.0]
	var sx := [0.0, 0.0, 0.0, 0.0]
	var sy := [0.0, 0.0, 0.0, 0.0]
	for j in range(-BOX, BOX + 1, 2):
		for i in range(-BOX, BOX + 1, 2):
			if i * i + j * j < 7:
				continue
			var b := w.get_burn(cx + i, cy + j)
			if b <= BURN_FIRE:
				continue
			var h := clampf(float(b - BURN_FIRE) / 127.0, 0.0, 1.0)
			var q := (1 if i >= 0 else 0) + (2 if j >= 0 else 0)
			sum[q] += h
			sx[q] += h * float(i)
			sy[q] += h * float(j)
	var order := [0, 1, 2, 3]
	order.sort_custom(func(a, b): return sum[a] > sum[b])
	var out: Array = []
	for k in range(2):
		var q: int = order[k]
		if sum[q] >= 1.5:
			out.append([float(cx) + sx[q] / sum[q], float(cy) + sy[q] / sum[q],
				clampf(sum[q] / 8.0, 0.0, 1.0)])
	vol["fl"] = out


func _lava_mesh(cx: int, cy: int, n: int, alts: PackedInt32Array,
		heats: PackedFloat32Array, mem: PackedByteArray) -> ArrayMesh:
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	var hs := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	for j in range(n - 1):
		for i in range(n - 1):
			var k00 := j * n + i
			var k10 := k00 + 1
			var k01 := k00 + n
			var k11 := k01 + 1
			if mem[k00] + mem[k10] + mem[k01] + mem[k11] == 0:
				continue
			var h00 := heats[k00]
			var h10 := heats[k10]
			var h01 := heats[k01]
			var h11 := heats[k11]
			var m00 := float(mem[k00])
			var m10 := float(mem[k10])
			var m01 := float(mem[k01])
			var m11 := float(mem[k11])
			var a00 := float(alts[k00])
			var a10 := float(alts[k10])
			var a01 := float(alts[k01])
			var a11 := float(alts[k11])
			var base := verts.size()
			for sy in range(SUB + 1):
				var ty := float(sy) / float(SUB)
				for sx in range(SUB + 1):
					var tx := float(sx) / float(SUB)
					var alt := lerpf(lerpf(a00, a10, tx), lerpf(a01, a11, tx), ty)
					var ht := lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), ty)
					var mt := lerpf(lerpf(m00, m10, tx), lerpf(m01, m11, tx), ty)
					var fx := float(cx - BOX + i) + tx
					var fy := float(cy - BOX + j) + ty
					verts.append(FireKit.flat_raw_cell(fx, fy, alt * hs + LIFT))
					# Fade both out over the box's outer cells, so a fire that
					# spreads past the scan never ends on a straight line.
					var ex := minf(minf(float(i) + tx, float(n - 1 - i) - tx),
							minf(float(j) + ty, float(n - 1 - j) - ty))
					var edge := clampf(ex / 3.0, 0.0, 1.0)
					cols.append(Color(ht * edge, mt * edge, 0.0, 1.0))
			for sy in range(SUB):
				for sx in range(SUB):
					var a := base + sy * (SUB + 1) + sx
					var b := a + 1
					var c := a + SUB + 1
					var d := c + 1
					idx.append_array(PackedInt32Array([a, c, b, b, c, d]))
	if verts.is_empty():
		return null
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


func _apply(vol: Dictionary, w: PopWorld, delta: float) -> void:
	var el := float(vol["elapsed"])
	var cx := int(vol["cx"])
	var cy := int(vol["cy"])
	var vent := GlobeMesh.cell_pos(w, cx, cy)
	vol["vent"] = vent
	var live := bool(vol["live"])
	# Envelopes, all on the sim's turn count.
	var magma := clampf((el - 50.0) / 31.0, 0.0, 1.0) * (1.0 - clampf((el - CONE_FIRST) / 20.0, 0.0, 1.0))
	var rise := clampf((el - CONE_FIRST) / 25.0, 0.0, 1.0)
	var molten := clampf((el - LAVA_FROM + 8.0) / 20.0, 0.0, 1.0)
	var fade_out := 1.0 - clampf((el - TURNS) / 60.0, 0.0, 1.0)
	var hot := clampf(float(vol["hot"]) / 9.0, 0.0, 1.0)
	# Lava field.
	if _terrain_mat != null:
		FireKit.copy_curve(_terrain_mat, vol["glow"])
	if vol.has("field"):
		vol["field"].set_frame(_frac, _terrain_mat)
	else:
		var lm: ShaderMaterial = vol["lava"]
		if _terrain_mat != null:
			FireKit.copy_curve(_terrain_mat, lm)
		lm.set_shader_parameter("time_s", _time)
		lm.set_shader_parameter("centre", Vector2(vent.x, vent.z))
		lm.set_shader_parameter("glow", 1.0)
		# The cooled crust holds while anything still burns, then fades out.
		var cold := 1.0 if float(vol["hot"]) > 0.0 else maxf(0.0, float(vol.get("cold", 0.0)) - delta / COLD_FADE_S)
		vol["cold"] = cold
		lm.set_shader_parameter("cold_fade", cold)
	# Heat light on the cone: before the cone the magma's glow on the vent, then
	# the lava's on the slopes. Rebuilt every few turns while the ground moves.
	var gi := maxf(magma * 0.7, maxf(molten * fade_out, hot * 0.6) * 0.9)
	var gmi: MeshInstance3D = vol["glow_mi"]
	if gi > 0.01 and GlobeMesh.flat:
		var moving := el >= CONE_FIRST - 1 and el <= CONE_LAST + 1
		if gmi.mesh == null or (moving and el - float(vol["glow_built"]) >= 3.0) \
				or (GlobeMesh.origin - (vol.get("glow_origin", GlobeMesh.origin) as Vector2)).length() > 24.0:
			gmi.mesh = FireKit.ground_disc(w, float(cx), float(cy), 4.5, 0.05, 10, 32)
			vol["glow_built"] = el
			vol["glow_origin"] = GlobeMesh.origin
	gmi.visible = gi > 0.01
	# OURS: the crater and the flows light the cone, the ground and any hut near
	# (one light at the vent, radius growing with the lava; a rumble of camera
	# trauma through the eruption's peak, a heavier one as the cone rises).
	var heat := maxf(gi * 1.1, ci_for_light(magma, molten, fade_out))
	if heat > 0.02:
		if int(vol.get("lid", -1)) < 0:
			vol["lid"] = VfxLights.add(float(cx), float(cy), Color(1.0, 0.42, 0.12), 8.0,
				0.1, 0.8, 0.0, -1.0, 2.5, 0.35)
		# A GLOW AT THE VENT, not a wash: the light multiplies the surface colour by
		# (1 + lit), so a peak above ~1.2 over a radius wider than the cone painted
		# the whole cone one flat red and buried the per-bomb and per-flow lights.
		VfxLights.peak(int(vol["lid"]), 0.2 + (0.6 if vol.has("field") else 1.0) * heat)
		VfxLights.set_radius_of(int(vol["lid"]), 5.0 + 3.0 * clampf(molten + rise, 0.0, 1.0))
	elif int(vol.get("lid", -1)) >= 0:
		VfxLights.kill(int(vol["lid"]))
		vol["lid"] = -1
	# ...and the tongues of lava running down it (two tracked lights, below).
	var fl: Array = vol.get("fl", [])
	var fids: Array = vol.get("flid", [-1, -1])
	for k in range(2):
		if k < fl.size() and heat > 0.02:
			var f: Array = fl[k]
			fids[k] = VfxLights.track(int(fids[k]), float(f[0]), float(f[1]),
				Color(1.0, 0.34, 0.08), 3.6, (0.3 + 0.7 * float(f[2])) * minf(heat + 0.3, 1.0),
				0.5, 0.8, 0.3)
		elif int(fids[k]) >= 0:
			VfxLights.kill(int(fids[k]))
			fids[k] = -1
	vol["flid"] = fids
	if live and el >= LAVA_FROM - 2.0 and el < CONE_LAST + 12.0:
		CameraImpulse.kick_at(2.0 * delta, float(cx), float(cy), 0.3)
	# OURS (ground_scars): the vent's surroundings blacken while it erupts.
	if heat > 0.3:
		vol["scar_t"] = float(vol.get("scar_t", 0.0)) + delta
		if float(vol["scar_t"]) >= 0.8:
			vol["scar_t"] = 0.0
			GroundScar.mark(float(cx), float(cy), 5.5, 0.07, 0.0)
	if live and el >= CONE_FIRST and not bool(vol.get("kicked", false)):
		vol["kicked"] = true
		CameraImpulse.kick_at(0.55, float(cx), float(cy))
	var gm: ShaderMaterial = vol["glow"]
	# Over the flow it is a hint: the lava is bright enough, and at full strength
	# the glow painted the whole cone pink and its pale rim white.
	gm.set_shader_parameter("intensity", gi * (0.25 if vol.has("field") else 1.1))
	gm.set_shader_parameter("time_s", _time)
	# The crater glow.
	var cm: ShaderMaterial = vol["crater"]
	var ci := maxf(magma * 0.4, molten * fade_out * 1.3)
	cm.set_shader_parameter("intensity", ci)
	cm.set_shader_parameter("time_s", _time)
	var cmi: Node3D = vol["crater_mi"]
	cmi.visible = ci > 0.01 and not vol.has("column")
	cmi.position = vent + Vector3(0, 0.5, 0)
	cmi.scale = Vector3.ONE * lerpf(1.6, 3.0, molten)
	vol["sky"] = maxf(rise, molten) * fade_out if live or el < TURNS + 60.0 else 0.0
	if variant == LAVA:
		return
	var hz: ShaderMaterial = vol["haze"]
	hz.set_shader_parameter("strength", maxf(magma * 0.5, maxf(rise * 0.6, molten) * fade_out))
	hz.set_shader_parameter("time_s", _time)
	(vol["haze_mi"] as Node3D).position = vent + Vector3(0, 2.2, 0)
	var em: Dictionary = vol["emit"]
	_emit(em["dust"], live and el >= 20.0 and el < CONE_FIRST + 10.0, vent + Vector3(0, 0.1, 0))
	_emit(em["steam"], live and el >= 40.0 and el < TURNS, vent + Vector3(0, 0.3, 0))
	# The plume rises from above the vent, so the sim's lava splats below it
	# stay readable.
	if vol.has("column"):
		var col: MeshInstance3D = vol["column"]
		col.position = vent + Vector3(0, 0.1, 0)
		SimSmoke.drive(col, _time, 1.0 if el >= CONE_FIRST + 4.0 and el < TURNS + 45.0 else 0.0,
			(el - CONE_FIRST - 4.0) / 12.0, (el - TURNS) / 12.0)
		# The plug keeps blowing itself apart: a burst every half second or so.
		if live and el >= LAVA_FROM - 12.0 and el < CONE_LAST + 16.0 and _time >= float(vol.get("next", 0.0)):
			var n := int(vol.get("blown", 0))
			vol["blown"] = n + 1
			vol["next"] = _time + 0.38 + 0.4 * fposmod(float(n) * 0.618, 1.0)
			var a := float(n) * 2.4
			_burst(vent + Vector3(cos(a) * 0.55, 0.0, sin(a) * 0.55), float(n) * 1.7 + float(cx),
				2.1, 2.6 + 1.4 * fposmod(float(n) * 0.37, 1.0))
	else:
		_emit(em["ash"], live and el >= CONE_FIRST + 4.0, vent + Vector3(0, 1.3, 0))
	_emit(em["fountain"], live and el >= LAVA_FROM - 2.0 and el < CONE_LAST + 12.0,
			vent + Vector3(0, 0.2, 0))
	# The plume thins once the eruption is over.
	if em.has("ash"):
		(em["ash"] as GPUParticles3D).amount_ratio = 1.0 if el < CONE_LAST else 0.5


func ci_for_light(magma: float, molten: float, fade_out: float) -> float:
	return maxf(magma * 0.4, molten * fade_out * 1.3)


func _emit(p: GPUParticles3D, on: bool, at: Vector3) -> void:
	p.position = at
	if p.emitting != on:
		p.emitting = on


# --- simulated bursts ------------------------------------------------------------

func _burst(at: Vector3, seed: float, life: float, size: float) -> void:
	var m := SimSmoke.burst_material(seed)
	var n := FireKit.billboard(self, m, size * 0.65)
	n.position = at
	_bursts.append([n, m, 0.0, life, size * 0.65, size])


func _tick_bursts(delta: float) -> void:
	var keep: Array = []
	for b in _bursts:
		b[2] = float(b[2]) + delta
		var t := float(b[2]) / float(b[3])
		if t >= 1.0:
			(b[0] as Node).queue_free()
			continue
		(b[1] as ShaderMaterial).set_shader_parameter("age", t)
		(b[0] as Node3D).scale = Vector3.ONE * lerpf(float(b[4]), float(b[5]), 1.0 - (1.0 - t) * (1.0 - t))
		keep.append(b)
	_bursts = keep


# Main asks before it draws a fireball's own sprites (its puffs and its landing).
func owns_bombs() -> bool:
	return sim and variant != ORIGINAL and variant != LAVA


# Main asks before it draws a lava blob's own sprite (Main._spell_fx "splat"): the
# flow look throws a small burst there instead. False = Main draws the sprite.
# SPATTERS at once at most; past that a blob is let go, there are plenty.
const SPATTERS := 4


func take_splat(w: PopWorld, fx: float, fy: float) -> bool:
	if variant != FLOW or not sim:
		return false
	var live := 0
	for b in _bursts:
		live += 1 if float(b[5]) < 2.0 else 0
	if live < SPATTERS:
		_burst(GlobeMesh.cell_pos_f(w, fx, fy) + Vector3.UP * 0.1, fx * 1.7 + fy, 0.9, 1.7)
	return true


# A fireball has landed at `at`.
func bomb_landed(at: Vector3, big: bool, seed: float) -> void:
	_burst(at, seed, 1.9, 4.0 if big else 2.8)


# --- trails on the fireballs and rocks -----------------------------------------

func _tick_trails(delta: float, main) -> void:
	var seen := {}
	var fb: Dictionary = main._fireball_nodes
	for id in fb:
		var n = fb[id]
		if n == null or not is_instance_valid(n):
			continue
		var key := "f%d" % int(id)
		seen[key] = true
		(n as Node3D).visible = not sim
		_trail_at(key, (n as Node3D).global_position, true)
	var rk: Dictionary = main._rock_nodes
	for id in rk:
		var n = rk[id]
		if n == null or not is_instance_valid(n):
			continue
		var key := "r%d" % int(id)
		seen[key] = true
		_trail_at(key, (n as Node3D).global_position, false)
	for key in _trails.keys():
		var t: Dictionary = _trails[key]
		if not seen.has(key):
			t["dead"] = float(t.get("dead", 0.0)) + delta
			if int(t.get("lid", -1)) >= 0:
				VfxLights.kill(int(t["lid"]))
				t["lid"] = -1
			for p in t["emit"]:
				(p as GPUParticles3D).emitting = false
			if t.has("halo"):
				(t["halo"] as Node3D).visible = false
			if t.has("path"):
				t["rock"].visible = false
				t["path"].mat.set_shader_parameter("after", float(t["dead"]))
			if not bool(t.get("stamped", false)) and t.has("last"):
				# OURS (ground_scars): a bomb that has landed leaves a spatter mark.
				t["stamped"] = true
				var sg := VfxLights.grid_of(t["last"])
				GroundScar.mark(sg.x, sg.y, 1.5, 0.5, 0.9)
			if float(t["dead"]) > 3.0:
				VfxKit.recycle(t["node"])
				_trails.erase(key)
		else:
			t["still"] = float(t.get("still", 0.0)) + delta if bool(t.get("parked", false)) else 0.0


func _trail_at(key: String, at: Vector3, fire: bool) -> void:
	var t = _trails.get(key)
	if t == null:
		t = _make_trail(fire)
		_trails[key] = t
		t["last"] = at
	var moved := (at - (t["last"] as Vector3)).length()
	t["last"] = at
	# A rock that has landed sits still: its trail stops, the smoke drifts off.
	var flying := moved > 0.002 or fire
	# OURS (vfx_lights): a bomb in flight is a small moving light - a fireball warm
	# and bright, a rock a dull red glow. It lapses with its lease once it lands.
	if flying and VfxLights.shared != null:
		var bg := VfxLights.grid_of(at)
		t["lid"] = VfxLights.track(int(t.get("lid", -1)), bg.x, bg.y,
			Color(1.0, 0.5, 0.16) if fire else Color(1.0, 0.3, 0.08),
			3.0 if fire else 2.0, 1.1 if fire else 0.5, 0.1, 1.2, 0.35 if fire else 0.2)
	elif int(t.get("lid", -1)) >= 0:
		VfxLights.kill(int(t["lid"]))
		t["lid"] = -1
	for p in t["emit"]:
		var gp: GPUParticles3D = p
		gp.position = at
		if gp.emitting != flying:
			gp.emitting = flying
	if t.has("path"):
		var tr: SimSmoke.Trail = t["path"]
		if flying:
			tr.note(at, _time)
		(t["rock"] as Node3D).position = at
		(t["head"] as ShaderMaterial).set_shader_parameter("time_s", _time)
		(t["head"] as ShaderMaterial).set_shader_parameter("back", tr.back())
	if t.has("halo"):
		var h: Node3D = t["halo"]
		h.position = at + Vector3(0, 0.15, 0)
		(t["halo_mat"] as ShaderMaterial).set_shader_parameter("time_s", _time)


func _make_trail(fire: bool) -> Dictionary:
	var node := Node3D.new()
	add_child(node)
	var emit: Array = []
	if sim and fire:
		var rock := Node3D.new()
		node.add_child(rock)
		var sd := fposmod(float(node.get_instance_id() % 997) * 0.37, 17.0)
		emit.append(FireKit.particles(node, 16, 0.6, FireKit.ember_pm(0.08, 0.1, 0.6, 180.0, 1.0),
			0.1, "dot", true, 1.8, VfxKit.SECONDARY))
		return {"node": node, "emit": emit, "rock": rock, "head": SimSmoke.rock(rock, sd, 1.7),
			"path": SimSmoke.Trail.new(node, sd, 1.3)}
	var smk := FireKit.particles(node, 24 if fire else 14, 1.6 if fire else 1.2,
			FireKit.smoke_pm(Vector3(0.05, 0.05, 0.05), 0.25, 60.0,
				Color(0.20, 0.16, 0.15, 0.6) if fire else Color(0.30, 0.27, 0.25, 0.5),
				Vector3(0.1, 0.2, 0)),
			0.6 if fire else 0.45, "smoke", false, 1.0, VfxKit.ATMOSPHERE)
	emit.append(smk)
	var emb := FireKit.particles(node, 30 if fire else 10, 0.6,
			FireKit.ember_pm(0.08, 0.1, 0.6, 180.0, 1.0), 0.12, "dot", true, 1.8, VfxKit.SECONDARY)
	emit.append(emb)
	var d := {"node": node, "emit": emit}
	if fire:
		var hm := BlastVfx._material("blast_fire", false)
		hm.set_shader_parameter("intensity", 0.6)
		hm.set_shader_parameter("seed", 6.0)
		hm.set_shader_parameter("c_hot", Color(1.0, 0.7, 0.3))
		d["halo"] = FireKit.billboard(node, hm, 1.5)
		d["halo_mat"] = hm
	return d


func _tick_sky(main) -> void:
	if variant != INFERNO:
		return
	var best := 0.0
	var at := Vector3.ZERO
	for vol in _vols.values():
		var s := float(vol.get("sky", 0.0))
		if s > best and vol.has("vent"):
			best = s
			at = vol["vent"]
	if best <= 0.0:
		if _sky_layer != null and is_instance_valid(_sky_layer):
			_sky_layer.queue_free()
		_sky_layer = null
		_sky_mat = null
		return
	if GradeDirector.uses_exposure():
		# OURS (spell_flash = exposure): the ash pall is a held grade through the
		# director, not a screen rectangle (see FirestormVfx._tick_sky).
		if _sky_layer != null and is_instance_valid(_sky_layer):
			_sky_layer.queue_free()
		_sky_layer = null
		_sky_mat = null
		GradeDirector.request_grade(get_instance_id(), -0.34 * best, -0.28 * best, 0.06 * best, 1.0)
		return
	if _sky_layer == null:
		var s2 := FireKit.make_sky(self)
		_sky_layer = s2[0]
		_sky_mat = s2[1]
	FireKit.aim_sky(_sky_mat, main.camera, at + Vector3(0, 1.0, 0), best, 0.38)


# FIRST-USE COST: one of every piece far down the view axis for a moment.
func prewarm(at: Vector3) -> void:
	if variant == ORIGINAL:
		return
	if variant == INFERNO:
		FireKit.prewarm_sky(self)
	var vol := _make_volcano(Vector2i.ZERO)
	var node: Node3D = vol["node"]
	for c in node.get_children():
		if c is Node3D:
			(c as Node3D).position = at
	for p in (vol["emit"] as Dictionary).values():
		(p as GPUParticles3D).emitting = true
	var q := FireKit.billboard(node, vol["lava"], 0.01)
	q.position = at
	var q2 := FireKit.billboard(node, vol["glow"], 0.01)
	q2.position = at
	if sim:
		_burst(at, 0.0, 0.4, 0.01)
	var t := _make_trail(true)
	for c in (t["node"] as Node).get_children():
		if c is Node3D:
			(c as Node3D).position = at
	var tm := get_tree().create_timer(0.5)
	tm.timeout.connect(func():
		if is_instance_valid(node):
			node.queue_free()
		if is_instance_valid(t["node"]):
			(t["node"] as Node).queue_free())
