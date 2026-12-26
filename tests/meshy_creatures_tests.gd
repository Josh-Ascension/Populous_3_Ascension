extends RefCounted
#
# The Meshy FLYING CREATURES (OURS; Settings.creature_model "meshy",
# render/AscensionModels.gd creature_mesh, tools/blender/fit_meshy_creatures.py):
# the Angel of Death's cruise (obj107) and dive (obj100) bodies and the eagle
# (obj007), each a morph mesh with ONE SHAPE PER ORIGINAL KEYFRAME, named and
# ordered as the original's, so Main's MorphAnimator beats it on the
# original's steps and clock.

const ML = preload("res://render/ModelLoader.gd")
const AM = preload("res://render/AscensionModels.gd")
const St = preload("res://Settings.gd")
const LR = preload("res://ui/LookRows.gd")
const MorphAnim = preload("res://render/MorphAnimator.gd")


# Every vertex of `mesh` in keyframe `k` (-1 = the base): base + RELATIVE delta.
func _pose(mesh: ArrayMesh, k: int) -> PackedVector3Array:
	var out := PackedVector3Array()
	for si in range(mesh.get_surface_count()):
		var vs: PackedVector3Array = mesh.surface_get_arrays(si)[Mesh.ARRAY_VERTEX]
		if k >= 0:
			var d: PackedVector3Array = (mesh.surface_get_blend_shape_arrays(si)[k] as Array)[Mesh.ARRAY_VERTEX]
			for i in range(vs.size()):
				vs[i] += d[i]
		out.append_array(vs)
	return out


# The +z-most and -z-most points near the midline (|x| < half_w): the snout
# and the tail tip of a creature flying along +z.
func _ends(vs: PackedVector3Array, half_w: float) -> Array:
	var front := Vector3(0, 0, -INF)
	var back := Vector3(0, 0, INF)
	for v in vs:
		if absf(v.x) < half_w:
			if v.z > front.z:
				front = v
			if v.z < back.z:
				back = v
	return [front, back]


# The serpent's GIRTH, read off the dive's base pose (obj100), whose tail
# stands straight up above everything else: the top 30% of the model's height
# is tail alone. Cut into six slices along y; per slice the mean distance of
# its vertices from the slice's centroid in x/z. Returns the six radii as a
# fraction of the model's height (fit_meshy_creatures.py GIRTH_*).
func _tail_radii(vs: PackedVector3Array) -> Array:
	var ylo := INF
	var yhi := -INF
	for v in vs:
		ylo = minf(ylo, v.y)
		yhi = maxf(yhi, v.y)
	var y0 := yhi - 0.3 * (yhi - ylo)
	var bins: Array = []
	for i in range(6):
		bins.append([])
	for v in vs:
		if v.y > y0:
			bins[clampi(int((v.y - y0) / (yhi - y0) * 6.0), 0, 5)].append(v)
	var out: Array = []
	for bv in bins:
		var c := Vector2.ZERO
		for v in bv:
			c += Vector2(v.x, v.z)
		c /= float(maxi(bv.size(), 1))
		var r := 0.0
		for v in bv:
			r += Vector2(v.x, v.z).distance_to(c)
		out.append(r / float(maxi(bv.size(), 1)) / (yhi - ylo))
	return out


func run(t) -> void:
	print("\n[meshy flying creatures]")
	var ml = ML.new()
	if not ml.load_models() or not ml.has_model("obj107") or not ml.has_model("obj007"):
		print("  SKIP - no converted models")
		t.skipped += 1
		return
	var MainScript = load("res://Main.gd")
	# --- the tables agree with Main's own chains and steps
	t.eq(AM.CREATURES["obj107"], MainScript.AOD_CRUISE_FRAMES + MainScript.AOD_TWEEN_FRAMES,
		"obj107's shapes are Main's cruise chain, then its pose-change models")
	t.eq(AM.CREATURES["obj100"], MainScript.AOD_DIVE_FRAMES + MainScript.AOD_TWEEN_FRAMES,
		"obj100's shapes are Main's dive chain, then its pose-change models")
	t.eq(MainScript.CREATURE_STEPS["obj107"], MainScript.AOD_MORPH_STEPS, "the harness beats the cruise on Main's steps")
	t.eq(MainScript.CREATURE_STEPS["obj007"], [2, 2, 2, 7], "the eagle on morph0's 2,2,2,7 (models.md)")
	t.check(MainScript.AOD_CRUISE_MODEL == "obj107" and MainScript.AOD_DIVE_MODEL == "obj100",
		"Main draws obj107 cruising and obj100 diving")

	var am = AM.new()
	# where the original puts its head: the mouth vertex 6 FUN_00470780 reads
	# (obj107/obj100, tests/angel_facing) and the eagle's beak tip (vertex 5)
	var head_vertex := {"obj107": 6, "obj100": 6, "obj007": 5}
	for base in AM.CREATURES:
		var frames: Array = AM.CREATURES[base]
		var ws: float = ml.world_size(base)
		var orig: ArrayMesh = ml.mesh_with_morphs(base, frames, ws)
		t.check(orig != null and orig.get_blend_shape_count() == frames.size(),
			"%s: the original carries %d keyframes" % [base, frames.size()])
		var mz: ArrayMesh = am.creature_mesh(base, orig, 0, "meshy")
		t.check(mz != null, "%s: the Meshy glb builds (%s)" % [base, AM.creature_glb(base, "meshy")])
		if mz == null:
			continue
		# --- the morph count, names and order match the original's
		t.eq(mz.get_blend_shape_count(), orig.get_blend_shape_count(),
			"%s: one Meshy shape per original keyframe" % base)
		var names: Array = []
		for i in range(mz.get_blend_shape_count()):
			names.append(String(mz.get_blend_shape_name(i)))
		t.eq(names, frames, "%s: ...named and ordered as the original's" % base)
		t.eq(mz.blend_shape_mode, Mesh.BLEND_SHAPE_MODE_RELATIVE, "%s: relative shapes, as ModelLoader's" % base)
		t.check(am.creature_mesh(base, orig, 0, "meshy") == mz, "%s: built once, cached" % base)
		# --- the head points forward (+z, the engine's nose) in every pose,
		# and lands near the original's head
		var mouth: Vector3 = ml.model_vertex(base, head_vertex[base])
		var span := 0.0
		for v in _pose(mz, -1):
			span = maxf(span, absf(v.x))
		for k in range(-1, frames.size()):
			var ends: Array = _ends(_pose(mz, k), 0.12 * span)
			var front: Vector3 = ends[0]
			var back: Vector3 = ends[1]
			t.check(front.z > 0.0 and back.z < 0.0 and front.z - back.z > 0.4 * span,
				"%s pose %d: snout forward (z %.2f), tail behind (z %.2f)" % [base, k, front.z, back.z])
		# --- the angel's body and tail were THICKENED before rigging
		# (fit_meshy_creatures.py GIRTH_*). The slender Meshy original
		# measured a mean tail radius of 0.0147 of the dive's height
		# (slices 0.0308 0.0156 0.0115 0.0089 0.0064 0.0141, the last the
		# tip's curl); ours must be clearly thicker and still taper root to
		# tip with no step back up.
		if base == "obj100":
			var rr: Array = _tail_radii(_pose(mz, -1))
			var mean := 0.0
			for r in rr:
				mean += float(r) / rr.size()
			print("  obj100 tail radii / height %s mean %.4f" % [str(rr), mean])
			t.check(mean > 0.0147 * 1.3,
				"obj100: the serpent's tail is thick (mean radius %.4f of the height, >= 1.3x the slender original's 0.0147)" % mean)
			t.check(rr[0] > rr[1] and rr[1] > rr[2] and rr[2] > rr[3] and rr[3] > rr[4],
				"obj100: ...tapering from root to tip with no step (%s)" % str(rr))
		var fz: float = _ends(_pose(mz, -1), 0.12 * span)[0].z
		t.check(mouth.z > 0.0 and fz > 0.0,
			"%s: the snout is on the original's nose side, model +z (mouth vertex z %.0f)" % [base, mouth.z])
		# --- it animates on the original's clock
		var mi := MeshInstance3D.new()
		mi.mesh = mz
		var an = MorphAnim.new()
		t.check(an.setup(mi, MainScript.CREATURE_STEPS[base]), "%s: MorphAnimator accepts the Meshy mesh" % base)
		mi.free()
		# --- drawn from both sides (single-sheet wings)
		for si in range(mz.get_surface_count()):
			var sm := mz.surface_get_material(si) as ShaderMaterial
			t.check(sm != null and sm.shader.code.contains("#define ASC_TWO_SIDED"),
				"%s surface %d: two-sided" % [base, si])

	# --- the angel takes its owner's colour; the eagle has no owner tile
	var o107: ArrayMesh = ml.mesh_with_morphs("obj107", AM.CREATURES["obj107"], ml.world_size("obj107"))
	var a0: ArrayMesh = am.creature_mesh("obj107", o107, 0)
	var a1: ArrayMesh = am.creature_mesh("obj107", o107, 1)
	t.check(a0 != null and a1 != null and a1 != a0, "the angel: one mesh per owner")
	if a0 != null and a1 != null:
		var m0 := a0.surface_get_material(0) as ShaderMaterial
		var m1 := a1.surface_get_material(0) as ShaderMaterial
		t.check(m0.shader.code.contains("#define ASC_TRIBE_PANEL"), "the angel's scales recolour per tribe")
		t.eq(int(m1.get_meta(&"tribe_owner", -1)), 1, "...owner 1 gets red")
		t.check(m1.get_shader_parameter("tribe_bright") != m0.get_shader_parameter("tribe_bright"),
			"...in a different colour from owner 0's")
		t.eq(a1.get_blend_shape_count(), a0.get_blend_shape_count(), "...with the same keyframes")
		t.check(am.creature_mesh("obj107", o107, 1) == a1, "...cached")
	t.check(ml.owner_tinted("obj107") and ml.owner_tinted("obj100"),
		"the original angel IS owner-tinted (OBJS flag 1), so ours is")
	t.check(not ml.owner_tinted("obj007"), "the eagle is not")
	var o007: ArrayMesh = ml.mesh_with_morphs("obj007", AM.CREATURES["obj007"], ml.world_size("obj007"))
	t.check(am.creature_mesh("obj007", o007, 2) == am.creature_mesh("obj007", o007, 0),
		"...so every owner shares one eagle mesh")

	# --- Settings: a LOOK key, default and faithful = original, a Models row
	var s1 = St.new()
	t.eq(s1.creature_model, "meshy", "the Meshy creatures are the Ascension default (2026-11-05)")
	t.check("creature_model" in St.look_keys(), "creature_model is a look key")
	t.eq(St.LOOK_FAITHFUL["creature_model"], "original", "LOOK_FAITHFUL draws the originals")
	s1.set_look_value("creature_model", "meshy")
	t.eq(s1.creature_model, "meshy", "the Meshy creatures can be chosen")
	s1.apply_preset("faithful")
	t.eq(s1.creature_model, "original", "the faithful preset gives the originals")
	s1.set_look("ascension")
	t.eq(s1.creature_model, "meshy", "...and flipping back restores the Meshy creatures")
	var row := {}
	for r in LR.ROWS:
		if String(r["key"]) == "creature_model":
			row = r
	t.eq(String(row.get("group", "")), "Models", "a 'Flying creatures' row in the Models group")
	t.eq(row.get("choices", []), ["meshy", "original"], "...choosing Ascension (Meshy) or Original")

	# --- a summoned angel, built by the game's own code, wears the Meshy bodies
	# (it once asked for nine shapes of a six-shape mesh and stayed original)
	var pm = MainScript.new()
	pm.settings = St.new()
	pm.settings.creature_model = "meshy"
	pm.models = ml
	pm._angel_body_new({"id": 7, "p": {"owner": 2, "x": 0, "y": 0}, "pos": Vector3.ZERO})
	var worn: Dictionary = pm._angel_fx.get(7, {})
	for part in [["cruise", "obj107"], ["dive", "obj100"]]:
		var body: MeshInstance3D = worn.get(part[0], null)
		t.check(body != null and pm.ascension_models != null
			and body.mesh == pm.ascension_models.cached_creature(part[1], 2),
			"a summoned angel's %s body is the Meshy one, in its owner's colours" % part[0])
	# the pose change is one pose in both bodies, so swapping them does not jump
	for k in range(6, 9):
		var a: PackedVector3Array = _pose(pm.ascension_models.cached_creature("obj107", 2), k)
		var b: PackedVector3Array = _pose(pm.ascension_models.cached_creature("obj100", 2), k)
		var off := b[0] - a[0]
		var worst := 0.0
		for i in range(a.size()):
			worst = maxf(worst, (b[i] - a[i] - off).length())
		t.check(a.size() == b.size() and worst < 0.02, "pose-change shape %d: same in both bodies (%.4f)" % [k, worst])
	pm.free()

	# --- the live swap, through Main's own code, in place
	var m = MainScript.new()
	m.settings = St.new()
	m.settings.creature_model = "original"    # start from the originals for the swap
	m.models = ml
	var holder := Node3D.new()
	var mis := {}
	for base in AM.CREATURES:
		var frames: Array = AM.CREATURES[base]
		var ws: float = ml.world_size(base)
		var mi := MeshInstance3D.new()
		mi.mesh = ml.mesh_with_morphs(base, frames, ws, 1)
		holder.add_child(mi)
		m._tag_creature(mi, base, frames, ws, 1)
		mi.set_blend_shape_value(2, 0.75)
		mis[base] = mi
		t.check(mi.mesh == ml.mesh_with_morphs(base, frames, ws, 1),
			"%s: creature_model original draws the original" % base)
	# a harness creature drawn at another size keeps that size as a scale
	var big := MeshInstance3D.new()
	big.mesh = ml.mesh_with_morphs("obj100", AM.CREATURES["obj100"], 3.0)
	holder.add_child(big)
	m._tag_creature(big, "obj100", AM.CREATURES["obj100"], 3.0, 0)
	var nodes_before: int = holder.get_child_count()
	m.settings.creature_model = "meshy"
	t.eq(m._apply_creature_swaps(), 4, "flipping to meshy swaps all four live creatures")
	for base in mis:
		var mi: MeshInstance3D = mis[base]
		t.check(mi.mesh == m.ascension_models.cached_creature(base, 1),
			"%s: ...to the Meshy mesh (owner 1), in the same MeshInstance3D" % base)
		t.check(is_equal_approx(mi.get_blend_shape_value(2), 0.75), "%s: ...keeping its pose" % base)
		t.check(mi.scale.is_equal_approx(Vector3.ONE), "%s: ...at the original's size" % base)
	t.check(is_equal_approx(big.scale.x, 3.0 / ml.world_size("obj100")),
		"a 3-cell harness angel scales the Meshy mesh to 3 cells")
	m.settings.creature_model = "original"
	t.eq(m._apply_creature_swaps(), 4, "flipping back swaps all four again")
	for base in mis:
		var mi: MeshInstance3D = mis[base]
		t.check(mi.mesh == ml.mesh_with_morphs(base, AM.CREATURES[base], ml.world_size(base), 1),
			"%s: ...to the original morph mesh" % base)
		t.check(is_equal_approx(mi.get_blend_shape_value(2), 0.75), "%s: ...still in its pose" % base)
	t.check(big.mesh == ml.mesh_with_morphs("obj100", AM.CREATURES["obj100"], 3.0)
		and big.scale.is_equal_approx(Vector3.ONE), "the harness angel: original mesh, unscaled")
	t.eq(m._apply_creature_swaps(), 0, "a swap with nothing to change changes nothing")
	t.eq(holder.get_child_count(), nodes_before, "live switching leaves no node behind")
	t.eq(m._creature_mis.size(), 4, "...and no stale entry")
	# a freed creature (the angel gone) drops out of the next swap
	var gone: MeshInstance3D = mis["obj007"]
	holder.remove_child(gone)
	gone.free()
	m.settings.creature_model = "meshy"
	t.eq(m._apply_creature_swaps(), 3, "a freed creature is skipped")
	t.eq(m._creature_mis.size(), 3, "...and forgotten")
	holder.free()
	m.free()
