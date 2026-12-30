extends RefCounted
#
# Shared pieces for the Ascension FIRE spell looks (OURS): render/vfx/FirestormVfx.gd
# and render/vfx/VolcanoVfx.gd. Render only: nothing here reads or writes the
# simulation beyond the grid's altitude and burn bytes, which it only READS.
#
# GROUND MESHES. A long-lived mark on the ground (a lava field, a heat glow, a
# scorch) cannot be seated once with GlobeMesh.flat_pos the way Blast's ring is,
# because the curvature drop depends on where the camera is and these live for
# seconds. They are built UNDROPPED (flat world position, true height) and the
# shader drops each vertex with the terrain's own uniforms, copied each frame by
# copy_curve() — the same arrangement as render/ground_scatter.gdshader.

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const BlastVfx = preload("res://render/BlastVfx.gd")
const VfxKit = preload("res://render/VfxKit.gd")

const DIR := "res://render/vfx/"
const CURVE_UNIFORMS := ["curve_k", "curve_focus", "curve_right_w", "curve_fwd_w",
	"curve_sinp", "curve_cosp"]

static var _shaders := {}
static var _surfaces := {}
static var _tex := {}


static func shader(name: String) -> Shader:
	if _shaders.has(name):
		return _shaders[name]
	var sh := Shader.new()
	sh.code = FileAccess.get_file_as_string(DIR + name + ".gdshader")
	_shaders[name] = sh
	return sh


# The High quality look's lit version of one of the lava shaders (LAVA_HIGH), with
# the traced shadows' light() when `traced` (LAVA_RAYS).
static func lit_shader(name: String, traced: bool) -> Shader:
	var key := name + (":rays" if traced else ":high")
	if not _shaders.has(key):
		var sh := Shader.new()
		sh.code = shader(name).code.replace("shader_type spatial;",
			"shader_type spatial;\n#define LAVA_HIGH" + ("\n#define LAVA_RAYS" if traced else ""))
		_shaders[key] = sh
	return _shaders[key]


# One of the packed surface pictures in ascension_data/vfx, with its mipmaps.
static func surface(name: String) -> ImageTexture:
	if not _surfaces.has(name):
		var img := Image.load_from_file("res://ascension_data/vfx/%s.png" % name)
		img.generate_mipmaps()
		_surfaces[name] = ImageTexture.create_from_image(img)
	return _surfaces[name]


static func material(name: String) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader(name)
	if name == "fire_haze":
		m.render_priority = -100     # first among transparents (fire_haze header)
	return m


# The terrain's curvature frame onto one of our ground materials.
static func copy_curve(src: Material, dst: ShaderMaterial) -> void:
	if not (src is ShaderMaterial) or dst == null:
		return
	for u in CURVE_UNIFORMS:
		var v = (src as ShaderMaterial).get_shader_parameter(u)
		if v != null:
			dst.set_shader_parameter(u, v)
	_curved[dst.get_instance_id()] = weakref(dst)


# Every material copy_curve has served, by instance id.
static var _curved := {}


# The camera has moved SINCE the looks ticked: give their ground materials the frame
# the terrain now has. Main ticks the fire looks before it reads the camera keys, so
# without this they were drawn one frame behind the ground: scrolling back sank the
# near half of a flat sheet (cooled lava) under it, and brought it back on stopping.
static func recurve(src: Material) -> void:
	for id in _curved.keys():
		var m: ShaderMaterial = (_curved[id] as WeakRef).get_ref()
		if m == null:
			_curved.erase(id)
			continue
		for u in CURVE_UNIFORMS:
			var v = (src as ShaderMaterial).get_shader_parameter(u)
			if v != null:
				m.set_shader_parameter(u, v)


# Fractional grid + height (wu) -> the UNDROPPED flat world point, rebased about
# the same origin GlobeMesh.flat_pos uses.
static func flat_raw(fx: float, fy: float, h: float) -> Vector3:
	var dx := GlobeMesh.wrap_deltaf(GlobeMesh.origin.x, fx)
	var dy := GlobeMesh.wrap_deltaf(GlobeMesh.origin.y, fy)
	return Vector3(GlobeMesh.origin.x + dx, h, -(GlobeMesh.origin.y + dy))


# `flat_raw` for a vertex in the TERRAIN's own frame (a per-cell field whose
# integer grid point c is the altitude point c): the terrain is drawn
# GlobeMesh.CELL_SHIFT toward -x/-y of the thing frame, so the field goes there
# with it. Thing-frame callers (ground_h, ground_disc) keep flat_raw.
static func flat_raw_cell(fx: float, fy: float, h: float) -> Vector3:
	return flat_raw(fx - GlobeMesh.CELL_SHIFT, fy - GlobeMesh.CELL_SHIFT, h)


static func ground_h(w: PopWorld, fx: float, fy: float) -> float:
	return GlobeMesh.alt_bilinear(w, fx, fy) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu()


# A disc of radius `r` cells around (cx, cy), every vertex on the ground plus
# `lift`, undropped. UV = the vertex's offset from the centre in cells.
static func ground_disc(w: PopWorld, cx: float, cy: float, r: float, lift: float,
		rings := 10, segs := 32) -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	verts.append(flat_raw(cx, cy, ground_h(w, cx, cy) + lift))
	uvs.append(Vector2.ZERO)
	for ri in range(1, rings + 1):
		var rad := r * float(ri) / float(rings)
		for si in range(segs):
			var a := TAU * float(si) / float(segs)
			var fx := cx + cos(a) * rad
			var fy := cy + sin(a) * rad
			verts.append(flat_raw(fx, fy, ground_h(w, fx, fy) + lift))
			uvs.append(Vector2(cos(a), sin(a)) * rad)
	for si in range(segs):
		idx.append_array(PackedInt32Array([0, 1 + si, 1 + (si + 1) % segs]))
	for ri in range(rings - 1):
		for si in range(segs):
			var a0 := 1 + ri * segs + si
			var b0 := 1 + ri * segs + (si + 1) % segs
			var a1 := a0 + segs
			var b1 := b0 + segs
			idx.append_array(PackedInt32Array([a0, a1, b0, b0, a1, b1]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


static func ground_node(parent: Node, mesh: Mesh, mat: ShaderMaterial) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The shader drops the vertices (CLAUDE.md: vertex displacement vs culling).
	mi.extra_cull_margin = 80.0
	parent.add_child(mi)
	return mi


# A soft, lumpy smoke puff (64x64, white, alpha = fbm-eaten radial falloff),
# made once. Tinted per particle by the colour ramp.
static func smoke_tex() -> ImageTexture:
	if _tex.has("smoke"):
		return _tex["smoke"]
	var n := FastNoiseLite.new()
	n.seed = 7
	n.frequency = 0.09
	n.fractal_octaves = 4
	var img := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	for y in range(64):
		for x in range(64):
			var px := (float(x) - 31.5) / 31.5
			var py := (float(y) - 31.5) / 31.5
			var r := sqrt(px * px + py * py)
			var v := n.get_noise_2d(float(x), float(y)) * 0.5 + 0.5
			var a := clampf(1.0 - (r + (v - 0.5) * 0.7), 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			var shade := 0.75 + 0.25 * v
			img.set_pixel(x, y, Color(shade, shade, shade, a))
	var t := ImageTexture.create_from_image(img)
	_tex["smoke"] = t
	return t


# A spark: a tight hot core with a faint halo, so a spark reads as a point of
# light rather than a soft ball whatever its quad size.
static func spark_tex() -> GradientTexture2D:
	if _tex.has("spark"):
		return _tex["spark"]
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.12, 0.35, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.85),
			Color(1, 1, 1, 0.12), Color(1, 1, 1, 0)])
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(1.0, 0.5)
	t.width = 32
	t.height = 32
	_tex["spark"] = t
	return t


static func ramp(cols: Array, offs: Array) -> GradientTexture1D:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array(offs)
	g.colors = PackedColorArray(cols)
	var t := GradientTexture1D.new()
	t.gradient = g
	return t


static func curve_tex(points: Array) -> CurveTexture:
	var c := Curve.new()
	for p in points:
		c.add_point(p)
	var t := CurveTexture.new()
	t.curve = c
	return t


# A GPU particle system. `tex`: "dot" (soft additive spark), "hard" (crisp chip)
# or "smoke" (the puff above). `hdr` scales the vertex colour so additive sparks
# can exceed white and bloom. Fixed seed: the look of a cast is repeatable.
static func particles(parent: Node, amount: int, life: float, pm: ParticleProcessMaterial,
		size: float, tex: String, additive: bool, hdr := 1.0, cls := -1) -> GPUParticles3D:
	var key := ""
	if VfxKit.enabled:
		# The kit (vfx_kit): a system of this exact signature comes back from the pool.
		key = "p|%d|%.3f|%.3f|%s|%d|%.2f" % [amount, life, size, tex, 1 if additive else 0, hdr]
		var pooled := VfxKit.take(key)
		if pooled != null:
			pooled.process_material = pm
			parent.add_child(pooled)
			pooled.emitting = true
			pooled.restart()
			VfxKit.register(pooled, cls, float(amount) * size * size)
			return pooled
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.local_coords = false
	p.use_fixed_seed = true
	p.seed = 4321
	p.visibility_aabb = AABB(Vector3(-16, -16, -16), Vector3(32, 40, 32))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.process_material = pm
	if VfxKit.enabled:
		# one quad mesh + material per (size, texture, blend, hdr), shared by every system
		p.draw_pass_1 = VfxKit.shared_quad("pq|%.3f|%s|%d|%.2f" % [size, tex, 1 if additive else 0, hdr],
			func() -> QuadMesh: return _particle_quad(size, tex, additive, hdr))
	else:
		p.draw_pass_1 = _particle_quad(size, tex, additive, hdr)
	parent.add_child(p)
	if VfxKit.enabled:
		p.set_meta(&"kit_key", key)
		VfxKit.made()
		VfxKit.register(p, cls, float(amount) * size * size)
	return p


static func _particle_quad(size: float, tex: String, additive: bool, hdr: float) -> QuadMesh:
	var q := QuadMesh.new()
	q.size = Vector2(size, size)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	if tex == "smoke":
		m.albedo_texture = smoke_tex()
	elif tex == "dot":
		m.albedo_texture = spark_tex()
	else:
		m.albedo_texture = BlastVfx._dot(tex == "hard")
	m.albedo_color = Color(hdr, hdr, hdr, 1.0)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	m.disable_fog = true
	q.material = m
	return q


# BILLOWING SMOKE (Ascension Firestorm): a few LARGE particles drawn by
# fire_smoke.gdshader, which makes every puff's shape, roll, warm underside and
# greying from noise — so there is no shared stamp and no hard edge. The
# process material is smoke_pm's; `warm` is how hard the fire lights it from
# below. Returns the system; its material is at draw_pass_1.material.
static func billow(parent: Node, amount: int, life: float, pm: ParticleProcessMaterial,
		size: float, warm := 1.0, shader_name := "fire_smoke", cls := -1) -> GPUParticles3D:
	var key := ""
	if VfxKit.enabled:
		key = "b|%d|%.3f|%.3f|%s|%.2f" % [amount, life, size, shader_name, warm]
		var pooled := VfxKit.take(key)
		if pooled != null:
			pooled.process_material = pm
			parent.add_child(pooled)
			pooled.emitting = true
			pooled.restart()
			VfxKit.register(pooled, cls, float(amount) * size * size)
			return pooled
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.local_coords = false
	p.use_fixed_seed = true
	p.seed = 4321
	p.visibility_aabb = AABB(Vector3(-20, -16, -20), Vector3(40, 48, 40))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Oldest drawn first is wrong for smoke rising out of a fire: sort by depth.
	p.draw_order = GPUParticles3D.DRAW_ORDER_VIEW_DEPTH
	p.process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(size, size)
	var m := material(shader_name)
	m.set_shader_parameter("warm", warm)
	q.material = m
	p.draw_pass_1 = q
	parent.add_child(p)
	if VfxKit.enabled:
		p.set_meta(&"kit_key", key)
		VfxKit.made()
		VfxKit.register(p, cls, float(amount) * size * size)
	return p


# The Firestorm landing's CROWN (fire_crown.gdshader): a low open cone, flaring
# up, seated on the ground by the caller. Unit-ish size (radius 0.45 -> 1.0,
# height 0.8); the caller scales it.
static func crown(parent: Node, mat: ShaderMaterial) -> MeshInstance3D:
	var c := CylinderMesh.new()
	c.top_radius = 1.0
	c.bottom_radius = 0.45
	c.height = 0.8
	c.radial_segments = 20
	c.rings = 4
	c.cap_top = false
	c.cap_bottom = false
	var mi := MeshInstance3D.new()
	mi.mesh = c
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	parent.add_child(mi)
	return mi


# A billboard quad with a spatial shader (blast_fire and friends).
static func billboard(parent: Node, mat: ShaderMaterial, size: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2.ONE
	mi.mesh = q
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.scale = Vector3.ONE * size
	mi.extra_cull_margin = 40.0
	parent.add_child(mi)
	return mi


# Smoke rising from a point or an area: soft dark puffs that swell and drift.
static func smoke_pm(box: Vector3, rise: float, spread: float, col: Color,
		drift := Vector3(0.25, 0, -0.15)) -> ParticleProcessMaterial:
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = box
	pm.direction = Vector3(0, 1, 0)
	pm.spread = spread
	pm.initial_velocity_min = rise * 0.6
	pm.initial_velocity_max = rise
	pm.gravity = drift
	pm.damping_min = 0.15
	pm.damping_max = 0.35
	pm.angle_min = -180.0
	pm.angle_max = 180.0
	pm.angular_velocity_min = -20.0
	pm.angular_velocity_max = 20.0
	pm.scale_min = 0.7
	pm.scale_max = 1.2
	pm.scale_curve = curve_tex([Vector2(0, 0.35), Vector2(0.4, 0.85), Vector2(1, 1.6)])
	var c0 := col
	c0.a = 0.0
	var c1 := col
	var c2 := col.lightened(0.15)
	c2.a = 0.0
	pm.color_ramp = ramp([c0, c1, c1.lerp(c2, 0.5), c2], [0.0, 0.12, 0.6, 1.0])
	return pm


# Sparks / embers: hot points that cool from yellow-white to deep red.
static func ember_pm(radius: float, vmin: float, vmax: float, spread: float,
		grav: float, hot := Color(1.0, 0.9, 0.55)) -> ParticleProcessMaterial:
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = radius
	pm.direction = Vector3(0, 1, 0)
	pm.spread = spread
	pm.initial_velocity_min = vmin
	pm.initial_velocity_max = vmax
	pm.gravity = Vector3(0, -grav, 0)
	pm.damping_min = 0.2
	pm.damping_max = 0.8
	pm.scale_min = 0.4
	pm.scale_max = 1.0
	pm.scale_curve = curve_tex([Vector2(0, 1), Vector2(1, 0.15)])
	pm.color_ramp = ramp([hot, Color(1.0, 0.5, 0.1, 0.95), Color(0.55, 0.08, 0.02, 0.0)],
			[0.0, 0.4, 1.0])
	return pm


# THE SKY OVERLAY ("skyfire" / volcano "inferno"): one premultiplied screen rect
# over the 3D view (CanvasLayer 1, under the panel) that darkens the frame with
# smoke and adds a red under-glow round a screen point. `amount` 0 hides it.
static func make_sky(parent: Node) -> Array:
	var cl := CanvasLayer.new()
	cl.layer = 1
	parent.add_child(cl)
	var rect := ColorRect.new()
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	var m := material("fire_sky")
	m.set_shader_parameter("amount", 0.0)
	rect.material = m
	cl.add_child(rect)
	return [cl, m]


# Prewarm the sky overlay's pipeline: one faint frame-wide draw for half a second.
static func prewarm_sky(parent: Node) -> void:
	var s := make_sky(parent)
	(s[1] as ShaderMaterial).set_shader_parameter("amount", 0.001)
	var tm := parent.get_tree().create_timer(0.5)
	var cl: Node = s[0]
	tm.timeout.connect(func():
		if is_instance_valid(cl):
			cl.queue_free())


static func aim_sky(m: ShaderMaterial, cam: Camera3D, at: Vector3, amount: float,
		radius: float) -> void:
	if m == null or cam == null or not cam.is_inside_tree():
		return
	var vp := cam.get_viewport().get_visible_rect().size
	var c := Vector2(0.5, 0.6)
	if not cam.is_position_behind(at):
		c = cam.unproject_position(at) / vp
	m.set_shader_parameter("centre", c)
	m.set_shader_parameter("aspect", vp.x / maxf(vp.y, 1.0))
	m.set_shader_parameter("amount", amount)
	m.set_shader_parameter("radius", radius)
