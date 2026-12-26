extends RefCounted
#
# THE PROJECTION. Builds a sphere mesh from the flat toroidal grid.
#
# This is the ONLY place that knows the world is drawn round. Grid x maps to
# longitude (wraps seamlessly, matching the sim's x wrap); grid y maps to
# latitude (pinches at the poles — see docs/rendering.md for why we accept
# that distortion for now).
#
# Normals are SMOOTH — central-differenced at each cell corner and bilerped
# across the cell (corner_normal) — and still explicitly forced outward, so
# lighting stays correct regardless of triangle winding and the "is the globe
# lit inside-out?" question stays settled. They used to be per-FACE, which was
# the whole of the grazing-angle "shelf" artefact: the terrain shader derives
# its steepness from the normal, so one value per triangle plated every slope
# with hard-edged rock (docs/history/BLOCKERS.md 2026-08-18).

const PopWorld = preload("res://sim/World.gd")

const RADIUS := 20.0          # sphere radius at sea level, world units
const HEIGHT_SCALE := 3.0     # world units added at max altitude (1024 raw)

# --- THE FLAT WORLD ----------------------------------------------------------
#
# The original never rendered a sphere. Its world is FLAT with SQUARE cells,
# wrapped toroidally, and the famous curvature is a per-view drawing trick:
# y_drop = dist^2 * K >> 32 in engine units, K per zoom view from VCONFIG0
# (gamedata/camera.json: 46000 default, 58800 zoomed in, 0 zoomed out and
# overhead). The literal sphere this project drew first forces ~2:1 cell
# anisotropy — 128 cells wrap the equator but 128 cells also span pole to
# pole — which rendered the reincarnation ring oval and made north-south
# scrolling cover twice the cells of east-west. `flat` selects the original's
# model; the sphere stays reachable (--gfx world=globe) as the future space
# view and as the A/B reference this decode was checked against.
#
# Units and scale, chosen so the engine's ratios survive exactly:
#   1 cell = 1.0 world unit (square).
#   Projector space has 256 units to a cell horizontally and altitude is fed
#   RAW (0..1024) in the same units, so full altitude 1024 = 4.0 cells:
#   FLAT_HEIGHT_WU = 4.0.
#   The drop formula in world units: the projector computes
#   ((2*x_view)^2 + (2*z_view)^2) * K >> 32 — it DOUBLES the coordinates
#   before squaring — so drop_wu = d_wu^2 * K/2^22, i.e. Main.CURVE_K_DIV
#   = 4194304. The by-the-book reading without the doubling gives 2^24 and
#   renders a nearly flat horizon; an earlier fit to footage said 2^21 and
#   over-curved. Both were guesses; the doubling is in the instructions
#   (D3DPopTB.exe 0x46de00, popTB.exe 0x46ea30). curve_k below already
#   carries the division (Main sets it from camera.json).
#
# Toroidal wrap is handled by REBASING: every world position is expressed in
# the representative interval [origin - 64, origin + 64) around the camera
# focus, so the seam is always on the far side of the world and never visible.
# `origin` is the focus in grid cells, wrapped to [0, SIZE); when it crosses
# the 0/128 boundary every world position (camera included) jumps by exactly
# one world width in the same frame — a rigid translation the viewer cannot
# see. Consequence: a node placed with cell_pos is only valid for the origin
# it was computed against; Main repositions standing things whenever the
# camera moves (it must anyway — the curvature drop is focus-relative).
#
# Axes: grid x -> world +X (east), grid y -> world -Z (north), altitude -> +Y.
# A camera looking along -Z with +Y up therefore has east on screen-right and
# north up-screen, matching the minimap — the mirrored-globe lesson, checked
# by construction this time.
static var flat := false             # Main sets this from Settings.world
static var origin := Vector2(64.0, 64.0)   # rebase focus, grid cells, wrapped
static var curve_k := 0.0            # wu of drop per wu^2 of distance (K/CURVE_K_DIV)

# The drop frame. Decoded 2026-08-02 from D3DPopTB.exe 0x46de00 (cross-
# witnessed popTB.exe 0x46ea30): the engine measures the drop in the ROTATED
# view frame, not in world space. After RotY(yaw)*RotX(pitch) about the
# sea-level focus, y_view -= K*(4*(x_view^2+z_view^2))>>32, where x_view has
# no altitude term and z_view = cos(pitch)*along - sin(pitch)*altitude — and
# the drop is subtracted along VIEW-UP, not world-up. Main refreshes these
# with the camera each frame; the identity defaults reduce flat_drop to the
# old isotropic behaviour for harness paths that never set them.
static var curve_fwd := Vector2(0.0, 1.0)  # horizontal look dir, GRID axes
static var curve_sinp := 0.0               # sin/cos of the look-down pitch
static var curve_cosp := 1.0

# The engine draws terrain only inside a per-view region around the focus,
# rotated with the camera: the default view a trapezoid (wider and longer
# ahead than behind), other views a circle. Tiles simply STOP at the border —
# that projected edge, dropped by the curvature, IS the planet's rim, with
# the sky backdrop behind it. During a zoom transition the engine rebuilds
# its span table every ease step, so the border GROWS smoothly — we blend
# the signed distance of the eased-from and target shapes by the same ease
# t (snapping instead made the rim teleport mid-zoom; feedback: 'the edges go
# crazy'). Region off (the default) keeps every verification path seeing
# the whole world. Shape dicts: {quad:true, zn, zf, hn, hf} (trapezoid,
# cells along/across the look) or {quad:false, r} (circle radius, cells).
static var region_on := false
static var region_a := {}                  # eased-from shape ({} = none)
static var region_b := {}                  # target shape
static var region_t := 1.0                 # ease progress a -> b


# Drop of a point at grid delta (dgx, dgy) from the focus, altitude alt (wu).
static func flat_drop(dgx: float, dgy: float, alt: float) -> float:
	if curve_k <= 0.0:
		return 0.0
	var rx := dgx * curve_fwd.y - dgy * curve_fwd.x
	var along := dgx * curve_fwd.x + dgy * curve_fwd.y
	var zv := curve_cosp * along - curve_sinp * alt
	return curve_k * (rx * rx + zv * zv)


# The engine's VIEW DEPTH of a point, in its own units: 256 a cell (x/y halved
# from the 512-unit world before the rotation, 0x46f143 / 0x46f187) and raw
# altitude on z (altitude 1024 = 4 cells, the same ratio), so a depth is
# cos(pitch) * along * 256 - sin(pitch) * altitude about the sea-level pivot:
# the z row of the vertex / sprite transform 0x46de00 / 0x46dbe0, which the
# curvature drop (subtracted along view-up) leaves alone. `along` is the grid
# offset from the focus along the look direction, in cells. Floored; the
# engine's row is 14-bit fixed point (`>> 14`), so this can differ from it by
# rounding only. Read-only: audio/Ambience.gd's census and the painter-depth
# twins (render/PainterDepth.gd) use it; nothing in the sim does.
static func view_depth_units(along: float, alt: int, cosp: float, sinp: float) -> int:
	return int(floor(cosp * along * 256.0 - sinp * float(alt)))


# --- The MODEL drop, CPU twin of model.gdshader / model_ascension.gdshader ---
#
# The model shaders move each world vertex P to P - (drop(P) - drop(A)) * u,
# A = the mesh's own origin (MODEL_MATRIX[3], already dropped by the CPU), u =
# view-up. These are that arithmetic on the CPU, uniform for uniform as Main
# pushes it (ModelLoader.set_curve_frame: focus (origin.x, -origin.y), right_w
# (f.y, f.x), fwd_w (f.x, -f.y)), so a pick can test what was DRAWN.
static func model_drop_at(w: Vector3) -> float:
	if curve_k <= 0.0:
		return 0.0
	var dx := w.x - origin.x
	var dz := w.z + origin.y
	var xv := dx * curve_fwd.y + dz * curve_fwd.x
	var zv := curve_cosp * (dx * curve_fwd.x - dz * curve_fwd.y) - curve_sinp * w.y
	return curve_k * (xv * xv + zv * zv)


static func model_up_view() -> Vector3:
	return Vector3(curve_sinp * curve_fwd.x, curve_cosp, -curve_sinp * curve_fwd.y)


# Where the shader draws world vertex `p` of a mesh whose origin is `anchor`.
static func model_drawn(p: Vector3, anchor: Vector3) -> Vector3:
	if not flat or curve_k <= 0.0:
		return p
	return p - (model_drop_at(p) - model_drop_at(anchor)) * model_up_view()


# THE PICK RAY IN THE UNDROPPED FRAME. A drawn point q comes from the world
# point P = q + (drop(q) - drop(A)) * u — exactly, because the drop moves
# points along u and is invariant along u (model.gdshader's idempotence note).
# So the drawn camera ray o + t*d is, in the frame the model's triangles are
# stored in, the curve P(t) = o + t*d + (drop(t) - drop(A)) * u, drop(t) a
# quadratic in t. Returns its tangent line at t0 for drop(A) = 0 as
# [origin, dir] with dir NOT normalised: a point origin + s*dir corresponds to
# the drawn ray's parameter s (distance from o when d is unit). The caller
# shifts origin by -drop(A) * u per mesh. The tangent's error is
# k * |d_view|^2 * (s - t0)^2 along u, so re-linearise at a hit to make it
# exact there. Off the flat world, or with no curvature, it is the ray itself.
static func model_pick_ray(o: Vector3, d: Vector3, t0: float) -> Array:
	if not flat or curve_k <= 0.0:
		return [o, d]
	var u := model_up_view()
	var q := o + d * t0
	# d(drop)/dt along the ray: drop = k (xv^2 + zv^2), xv/zv linear in t.
	var dx := q.x - origin.x
	var dz := q.z + origin.y
	var xv := dx * curve_fwd.y + dz * curve_fwd.x
	var zv := curve_cosp * (dx * curve_fwd.x - dz * curve_fwd.y) - curve_sinp * q.y
	var xv1 := d.x * curve_fwd.y + d.z * curve_fwd.x
	var zv1 := curve_cosp * (d.x * curve_fwd.x - d.z * curve_fwd.y) - curve_sinp * d.y
	var drop := curve_k * (xv * xv + zv * zv)
	var ddrop := 2.0 * curve_k * (xv * xv1 + zv * zv1)
	var dir := d + u * ddrop
	var p0 := q + u * drop
	return [p0 - dir * t0, dir]


# Signed distance (cells, negative inside) from a region shape's border.
# The trapezoid form is approximate near corners — fine for a blend weight.
static func _region_sd(s: Dictionary, rx: float, along: float) -> float:
	if not bool(s.get("quad", false)):
		return sqrt(rx * rx + along * along) - float(s.get("r", 25.0))
	var zn: float = s.zn
	var zf: float = s.zf
	var hw: float = lerpf(s.hn, s.hf, clampf((along - zn) / (zf - zn), 0.0, 1.0))
	return maxf(maxf(zn - along, along - zf), absf(rx) - hw)


# Whether a grid delta from the focus is inside the drawn region.
static func region_contains(dgx: float, dgy: float) -> bool:
	if not region_on or region_b.is_empty():
		return true
	var rx := dgx * curve_fwd.y - dgy * curve_fwd.x
	var along := dgx * curve_fwd.x + dgy * curve_fwd.y
	var sd := _region_sd(region_b, rx, along)
	if region_t < 1.0 and not region_a.is_empty():
		sd = lerpf(_region_sd(region_a, rx, along), sd, region_t)
	return sd <= 0.0

const FLAT_HEIGHT_WU := 4.0          # 1024 raw altitude = 4.0 cells

# THE CORNER FRAME (docs/rendering.md, "Where a cell is drawn"). The engine
# draws cell c's altitude at the CORNER c * 512 and a thing standing in cell c
# at its CENTRE c * 512 + 256, i.e. in the middle of the quad c..c+1. Our
# things use grid g = (P - 256) / 512 (a cell centre is the integer g = c), so
# the terrain's altitude point c is drawn at grid c - CELL_SHIFT: the chunk
# instances sit CELL_SHIFT toward -x and -y (Main._sync_chunk_instances,
# GroundScatter.sync_ring), the mesh builders stay in their own local frame, and
# every height sampled for a thing goes through `alt_bilinear`, which reads the
# altitude field at g + CELL_SHIFT. Flat world only; the sphere keeps its own
# frame (its cells were never squares).
const CELL_SHIFT := 0.5


# CELL_SHIFT where it applies (the flat world), 0 on the sphere: how far the
# terrain's own integer grid points sit toward -x/-y of the thing frame.
static func terrain_shift() -> float:
	return CELL_SHIFT if flat else 0.0

# 1024 raw altitude in world units under the ACTIVE projection.
static func height_wu() -> float:
	return FLAT_HEIGHT_WU if flat else HEIGHT_SCALE


# Shortest signed delta a -> b on the wrapping axis, fractional. The float
# sibling of PopWorld.wrap_delta, used by the rebase.
static func wrap_deltaf(a: float, b: float) -> float:
	var n := float(PopWorld.SIZE)
	return fposmod(b - a + n * 0.5, n) - n * 0.5


# Fractional grid -> flat world position, rebased about `origin`, with the
# engine's curvature drop applied. `h` is the height in world units.
static func flat_pos(fx: float, fy: float, h: float) -> Vector3:
	var dx := wrap_deltaf(origin.x, fx)
	var dy := wrap_deltaf(origin.y, fy)
	# The drop moves the point along VIEW-UP (= cosp*world-up + sinp*forward,
	# leaning ahead when the camera looks down), matching the engine's
	# y_view subtraction. World z = -grid y throughout.
	var drop := flat_drop(dx, dy, h)
	return Vector3(
		origin.x + dx - drop * curve_sinp * curve_fwd.x,
		h - drop * curve_cosp,
		-(origin.y + dy) + drop * curve_sinp * curve_fwd.y)


# The local up at a surface point. The engine's curvature is a pure y-drop —
# billboards and buildings stay vertical on the curved ground — so flat up is
# UP everywhere; only the sphere bends it.
static func surf_up(p: Vector3) -> Vector3:
	return Vector3.UP if flat else p.normalized()


# The eastward (increasing grid x) tangent at a cell.
static func east_at(gx: float) -> Vector3:
	if flat:
		return Vector3(1.0, 0.0, 0.0)
	return east_for(gx / float(PopWorld.SIZE) * TAU)


# Whether the WORLD ITSELF hides p from an eye at `eye` — the sphere's far
# side. A flat world hides nothing (curvature only drops geometry; distant
# things fade at the horizon rather than going behind the planet).
static func occluded_by_world(eye: Vector3, p: Vector3) -> bool:
	if flat:
		return false
	return sphere_occluded(eye, p)


# --- Flat-world occlusion: does the DRAWN GROUND hide a model? ---------------
#
# `occluded_by_world` above answers for the sphere only and says "a flat world
# hides nothing" — true of the planet, false of the ground: a hill, or the
# curved sea past the horizon (drop = dist^2 * K), stands between the eye and
# a model and the picker used to look straight through it (2026-10-15:
# "I am able to select [the Vault] through the terrain" — the hover rim, help
# tip and click all landed on a building the terrain was covering). The engine
# picks what it DREW, so a hidden model must not answer. This marches the
# eye->point segment through the drawn height field (the same `_drawn_ground_at`
# the terrain pick uses, so the curvature drop is exact) and reports whether
# the ground is above the segment anywhere before the target.
#
# `top_h` is the model's height in world units. A model is hidden only if its
# base AND its top are both covered: the engine tests drawn pixels, so a tower
# whose foot is behind a ridge but whose crown shows is still pickable.
const OCC_STEP_WU := 0.4
const OCC_END_MARGIN_WU := 1.0   # the target's own ground must not hide it
const OCC_EPS_WU := 0.02


static func flat_occluded(w: PopWorld, eye: Vector3, p: Vector3,
		top_h: float = 0.0) -> bool:
	if not flat or w == null:
		return false
	if not _flat_ray_blocked(w, eye, p):
		return false
	if top_h <= 0.0:
		return true
	return _flat_ray_blocked(w, eye, p + Vector3.UP * top_h)


static func _flat_ray_blocked(w: PopWorld, eye: Vector3, q: Vector3) -> bool:
	var d := q - eye
	var dist := d.length()
	if dist < 1e-4:
		return false
	var dir := d / dist
	# The drawn ground never rises above PICK_TOP_WU, so a ray still above it
	# cannot be blocked — start where it first dips under.
	var t := 0.0
	if eye.y > PICK_TOP_WU:
		if dir.y >= -1e-6:
			return false
		t = (eye.y - PICK_TOP_WU) / -dir.y
	var t_end := dist - OCC_END_MARGIN_WU
	var top := drawn_top_wu(w)
	while t < t_end:
		var q2 := eye + dir * t
		# Above the highest ground anywhere: the sample cannot be under it, so
		# its (expensive) drawn-ground lookup would answer "clear" — skip it.
		if q2.y >= top - OCC_EPS_WU:
			t += OCC_STEP_WU
			continue
		if q2.y < _drawn_ground_y(w, q2) - OCC_EPS_WU:
			return true
		t += OCC_STEP_WU
	return false


# World position -> fractional grid cell (both axes wrapped into [0, SIZE)).
static func world_to_grid_f(p: Vector3) -> Vector2:
	var n := float(PopWorld.SIZE)
	if flat:
		return Vector2(fposmod(p.x, n), fposmod(-p.z, n))
	return sphere_grid_of(p)


# --- The SPHERE, callable while the game stays flat --------------------------
#
# The planet-overview (globe) view draws the whole world as the legacy sphere
# while the running game keeps `flat` true. These are the sphere branches of
# cell_pos / cell_pos_f / world_to_grid_f / occluded_by_world as their own
# functions, so the space view can use them without touching the mode flag —
# and so the formulas still exist exactly once (the branches above delegate
# here). All of them speak SPHERE-LOCAL coordinates: centre at the origin,
# radius RADIUS — a caller drawing the sphere elsewhere offsets outside.

# Fractional grid -> direction on the unit sphere. x spans longitude over SIZE
# cells (wraps), y spans latitude over SIZE-1 (poles at the ends) — the same
# parameterisation the sphere mesh is built with, via dir_for.
static func sphere_dir(fx: float, fy: float) -> Vector3:
	var lon := fx / float(PopWorld.SIZE) * TAU
	var lat := -PI * 0.5 + fy / float(PopWorld.SIZE - 1) * PI
	return dir_for(lon, lat)


static func sphere_pos(w: PopWorld, x: int, y: int) -> Vector3:
	return sphere_dir(float(PopWorld.wrapc(x)), float(PopWorld.wrapc(y))) \
		* (RADIUS + float(w.get_alt(x, y)) / float(PopWorld.MAX_ALT) * HEIGHT_SCALE)


static func sphere_pos_f(w: PopWorld, fx: float, fy: float) -> Vector3:
	return sphere_dir(fx, fy) \
		* (RADIUS + alt_bilinear_raw(w, fx, fy) / float(PopWorld.MAX_ALT) * HEIGHT_SCALE)


# Sphere-local position -> fractional grid cell; inverse of sphere_dir (x
# wrapped, y clamped to the pole rows exactly as the sphere mesh is).
static func sphere_grid_of(p: Vector3) -> Vector2:
	var n := float(PopWorld.SIZE)
	var d := p.normalized()
	var lat := lat_of(d)
	var lon := fposmod(lon_of(d), TAU)
	return Vector2(fposmod(lon / TAU * n, n),
		clampf((lat + PI * 0.5) / PI * (n - 1.0), 0.0, n - 1.0))


static func sphere_occluded(eye: Vector3, p: Vector3) -> bool:
	var eye_len := maxf(eye.length(), 0.001)
	return p.normalized().dot(eye / eye_len) <= RADIUS / eye_len


# The whole planet as the sphere mesh, whatever the active projection: the
# build path branches on the `flat` static (down in _mesh_vert/_emit), so flip
# it for the synchronous build and restore. Single-threaded and re-entrant-safe
# by construction — nothing else runs mid-call.
static func build_sphere(w: PopWorld) -> ArrayMesh:
	var was := flat
	flat = false
	var mesh := build_region(w, 0, 0, PopWorld.SIZE, PopWorld.SIZE - 1)
	flat = was
	return mesh


# Screen pixel -> world ray, through the SAME projection the RENDERER uses.
# Returns [origin, direction]; direction is unit length.
#
# Camera3D.project_ray_origin/project_ray_normal IGNORE `frustum_offset`
# (measured on Godot 4.6.3: they rebuild a frustum that is symmetric about the
# frame centre from `size` and the viewport aspect). `unproject_position` and
# the rasteriser do not. Our ground camera carries a real offset — VCONFIG's
# vertical `centre_frac` plus a horizontal shift that slides the world right to
# clear the side panel (Main._update_camera_flat) — so the naive rays are wrong
# by a fixed screen translation. Deriving it: with near-plane extents
# +/-size*aspect/2 horizontally and +/-size/2 vertically, both displaced by
# `offset`, the true projection puts a point at
#     x_screen = x_naive - offset.x * vh / size
#     y_screen = y_naive + offset.y * vh / size
# so with offset.x = -size * (panel/2) / vh the rendered world sits panel/2 px
# to the RIGHT of where project_ray_* thinks it is. Measured at 1280x720 with
# the 200 px panel: the debug HUD's pivot cross lands at x 739.5 against a
# frame centre of 639.5 — exactly +100 px, no residual.
#
# Rather than patch Godot's rays with that translation, build ours from the
# projection's own numbers. Projection::set_frustum (which Camera3D calls with
# flip_fov false, so `size` is the VERTICAL extent) puts the near-plane window
# at x in offset.x + [-size*aspect/2, +size*aspect/2] and
#    y in offset.y + [-size/2, +size/2], aspect = vw/vh.
#
# PERSPECTIVE and ORTHOGONAL cameras have no frustum offset at all — the legacy
# globe (--gfx world=globe) and the planet overview both run PERSPECTIVE — so
# they keep Godot's own rays, which are correct there.
static func camera_ray(cam: Camera3D, screen_pos: Vector2) -> Array:
	if cam == null:
		return [Vector3.ZERO, Vector3.FORWARD]
	if cam.projection != Camera3D.PROJECTION_FRUSTUM:
		return [cam.project_ray_origin(screen_pos),
			cam.project_ray_normal(screen_pos)]
	# The projection reads the viewport through get_visible_rect(), so we must
	# too — not get_camera_rect_size(), which is what project_ray_* uses.
	var vp := cam.get_viewport()
	var vs := vp.get_visible_rect().size if vp != null else Vector2.ONE
	var local := frustum_ray_local(screen_pos, vs, cam.size, cam.near,
		cam.frustum_offset)
	# get_camera_transform(), not global_transform: it is what the projection
	# composes with, and it folds in h_offset/v_offset.
	var xf := cam.get_camera_transform()
	return [shake_free_origin(xf), (xf.basis * local).normalized()]


# The camera impulse layer (render/CameraImpulse.gd) shakes the DRAWN view
# through h_offset/v_offset; a pick must answer for the camera the sim aimed,
# so its shake is taken back out of the camera's origin here.
static func shake_free_origin(xf: Transform3D) -> Vector3:
	return xf.origin - xf.basis.x * impulse_offset.x - xf.basis.y * impulse_offset.y


# The translation (camera-plane world units) the camera impulse is drawing now.
static var impulse_offset := Vector2.ZERO


# The camera-LOCAL ray direction for a screen pixel under a frustum projection
# (unit length, -Z forward). Split out of camera_ray so the maths can be tested
# with no node and no viewport, against Godot's own
# Projection.create_frustum_aspect — see run_tests.gd:test_pick_ray_maths.
static func frustum_ray_local(screen_pos: Vector2, viewport_size: Vector2,
		size: float, near: float, offset: Vector2) -> Vector3:
	var vw := maxf(viewport_size.x, 1.0)
	var vh := maxf(viewport_size.y, 1.0)
	var he_y := size * 0.5
	var he_x := he_y * (vw / vh)
	return Vector3(
		(screen_pos.x / vw * 2.0 - 1.0) * he_x + offset.x,
		(1.0 - screen_pos.y / vh * 2.0) * he_y + offset.y,
		-near).normalized()


# Ray -> the flat world's curved SEA surface, under the engine's true drop
# (view-frame radial, subtracted along view-up — see flat_drop). A sea point
# at (right dr, along da) from the focus lands, in the camera's own frame,
# at c = (dr, da*sinp - k*(dr^2 + (da*cosp)^2), da*cosp) — so the surface is
# the quadric  c2 = c3*tanp - k*(c1^2 + c3^2), still a closed-form quadratic
# along the ray. Altitude is ignored exactly as the sphere picker ignores it.
# Returns the UNDROPPED sea-level point (grid-true — the dropped point is
# shifted toward the camera and would mis-round the cell) or null.
static func pick_flat_ground(ro: Vector3, rd: Vector3):
	var f3 := Vector3(origin.x, 0.0, -origin.y)
	if curve_k <= 0.0 or curve_cosp < 1e-4:
		# No curvature (or straight-down overhead, where k is 0 anyway):
		# plain plane y = 0.
		if absf(rd.y) < 1e-12:
			return null
		var tp := -ro.y / rd.y
		return null if tp <= 0.0 else ro + rd * tp
	var right_w := Vector3(curve_fwd.y, 0.0, curve_fwd.x)
	var fwd_w := Vector3(curve_fwd.x, 0.0, -curve_fwd.y)
	var up_view := Vector3.UP * curve_cosp + fwd_w * curve_sinp
	var tanp := curve_sinp / curve_cosp
	var co := ro - f3
	var c1o := co.dot(right_w)
	var c2o := co.dot(up_view)
	var c3o := co.dot(fwd_w * curve_cosp - Vector3.UP * curve_sinp)
	var c1d := rd.dot(right_w)
	var c2d := rd.dot(up_view)
	var c3d := rd.dot(fwd_w * curve_cosp - Vector3.UP * curve_sinp)
	var qa := curve_k * (c1d * c1d + c3d * c3d)
	var qb := 2.0 * curve_k * (c1o * c1d + c3o * c3d) + c2d - c3d * tanp
	var qc := curve_k * (c1o * c1o + c3o * c3o) + c2o - c3o * tanp
	var t := -1.0
	if absf(qa) < 1e-12:
		if absf(qb) > 1e-12:
			t = -qc / qb
	else:
		var disc := qb * qb - 4.0 * qa * qc
		if disc >= 0.0:
			var sq := sqrt(disc)
			var t0 := (-qb - sq) / (2.0 * qa)
			var t1 := (-qb + sq) / (2.0 * qa)
			t = minf(t0, t1)
			if t <= 0.0:
				t = maxf(t0, t1)
	if t <= 0.0:
		return null
	# Recover the undropped grid point from the hit's view-frame coords.
	var dr := c1o + t * c1d
	var da := (c3o + t * c3d) / curve_cosp
	return f3 + right_w * dr + fwd_w * da


# THE CELL UNDER THE POINTER ON THE DRAWN GROUND. The engine picks by drawing:
# its renderer has a mouse-pick pass that sets up a +-0x78-pixel window about
# the pointer (`0x0046e79e`, reading 0x00984580/0x00984584) and finds what is
# drawn there — so a hill answers for the pixels it covers. `pick_flat_ground`
# above is the sea-level quadric and ignores altitude, which on a hill lands
# the pick several cells BEYOND it (alt 1024 is 4 wu; at a 25 degree look-down
# that is ~9 cells). This marches the ray down through the height band the
# terrain can occupy and stops at the first point under the drawn surface
# (heights bilinear, the curvature drop applied exactly as `flat_pos` draws),
# refined by bisection. Returns a fractional grid point, or the sea pick when
# the ray meets no land.
const PICK_TOP_WU := 8.5              # alt clamps at 2*MAX_ALT = 8 wu
const PICK_STEP_WU := 0.2


# A ONE-ENTRY MEMO: the action cursor, the popup's rest counter and the hover
# all ask for the cell under the same pointer in the same frame, and a still
# camera with a still pointer asks the same question frame after frame. The
# answer is a pure function of the ray, the projection's statics and the
# altitudes, so all of them are the key — the altitudes by copy-on-write
# snapshot, which any writer (set_alt or a raw `alt[i] =`) breaks.
static var _pick_key := []
static var _pick_val = null
static var _pick_snap := PackedInt32Array()


static func pick_flat_terrain(w: PopWorld, ro: Vector3, rd: Vector3):
	var key := [ro, rd, flat, origin, curve_k, curve_fwd, curve_sinp, curve_cosp]
	if w == null:
		return _pick_flat_terrain(w, ro, rd)
	if key == _pick_key and w.alt == _pick_snap:
		return _pick_val
	var v = _pick_flat_terrain(w, ro, rd)
	_pick_key = key
	_pick_val = v
	_pick_snap = w.alt.duplicate()
	return v


static func _pick_flat_terrain(w: PopWorld, ro: Vector3, rd: Vector3):
	var sea = pick_flat_ground(ro, rd)
	var sea_g = null if sea == null else world_to_grid_f(sea as Vector3)
	if w == null or rd.y >= -1e-6:
		return sea_g
	var t := maxf(0.0, (ro.y - PICK_TOP_WU) / -rd.y)
	var t_prev := t
	# The drawn sea is the lowest the ground goes, so past the sea hit (plus a
	# margin for the drop) there is nothing left to meet.
	var t_end := 300.0
	if sea != null:
		t_end = (sea as Vector3 - ro).length() + 8.0
	var top := drawn_top_wu(w)
	while t <= t_end:
		var p := ro + rd * t
		# Above the highest ground anywhere the sample cannot be under the
		# drawn surface: skip its lookup (same verdict, no work).
		if p.y > top or p.y > _drawn_ground_y(w, p):
			t_prev = t
			t += PICK_STEP_WU
			continue
		var lo := t_prev
		var hi := t
		for k in range(14):
			var mid := 0.5 * (lo + hi)
			var q := ro + rd * mid
			if q.y <= _drawn_ground_y(w, q):
				hi = mid
			else:
				lo = mid
		return _drawn_ground_at(w, ro + rd * hi)[0]
	return sea_g


# For a world point p, the grid point whose DRAWN position lies under it, and
# that drawn height: [grid Vector2, drawn y, raw alt]. The drop moves a drawn
# point along view-up (a little horizontally too), so the grid point is found
# by two fixed-point corrections from the undropped guess.
static func _drawn_ground_at(w: PopWorld, p: Vector3) -> Array:
	var g := world_to_grid_f(p)
	var drawn := Vector3.ZERO
	var a := 0.0
	for k in range(3):
		a = alt_bilinear(w, g.x, g.y)
		drawn = flat_pos(g.x, g.y, a / float(PopWorld.MAX_ALT) * FLAT_HEIGHT_WU)
		var dx := wrap_deltaf(drawn.x, p.x)
		var dgy := -wrap_deltaf(-drawn.z, -p.z)
		g = Vector2(fposmod(g.x + dx, float(PopWorld.SIZE)),
			fposmod(g.y - dgy, float(PopWorld.SIZE)))
	return [g, drawn.y, a]

# `_drawn_ground_at(w, p)[1]` without the GDScript call overhead — the pick
# and occlusion marches ask it a few hundred times per ray, and at ~13 us a
# sample one pick cost ~2 ms a frame. EXACTLY the same arithmetic: every
# intermediate that the reference stores in a Vector2/Vector3 (float32) is
# stored in one here too, so the answer matches to the bit
# (test_drawn_ground_fast holds it to the reference).
static func _drawn_ground_y(w: PopWorld, p: Vector3) -> float:
	if not flat:
		return float(_drawn_ground_at(w, p)[1])
	var alt := w.alt
	var n := float(PopWorld.SIZE)
	var half := n * 0.5
	var m := PopWorld.SIZE - 1
	var ox := origin.x
	var oy := origin.y
	var fwx := curve_fwd.x
	var fwy := curve_fwd.y
	var k := curve_k
	var sp := curve_sinp
	var cp := curve_cosp
	var g := Vector2(fposmod(p.x, n), fposmod(-p.z, n))
	var drawn := Vector3.ZERO
	for _i in range(3):
		var fx := g.x
		var fy := g.y
		var sx := fx + CELL_SHIFT          # the altitude field's own frame (alt_bilinear)
		var sy := fy + CELL_SHIFT
		var x0 := int(floor(sx))
		var y0 := int(floor(sy))
		var tx := sx - float(x0)
		var ty := sy - float(y0)
		var r0 := (y0 & m) * PopWorld.SIZE
		var r1 := ((y0 + 1) & m) * PopWorld.SIZE
		var a00 := float(alt[r0 + (x0 & m)])
		var a10 := float(alt[r0 + ((x0 + 1) & m)])
		var a01 := float(alt[r1 + (x0 & m)])
		var a11 := float(alt[r1 + ((x0 + 1) & m)])
		var a := lerpf(lerpf(a00, a10, tx), lerpf(a01, a11, tx), ty)
		var h := a / float(PopWorld.MAX_ALT) * FLAT_HEIGHT_WU
		var dx := fposmod(fx - ox + half, n) - half
		var dy := fposmod(fy - oy + half, n) - half
		var drop := 0.0
		if k > 0.0:
			var rx := dx * fwy - dy * fwx
			var along := dx * fwx + dy * fwy
			var zv := cp * along - sp * h
			drop = k * (rx * rx + zv * zv)
		drawn = Vector3(ox + dx - drop * sp * fwx, h - drop * cp, -(oy + dy) + drop * sp * fwy)
		var ddx := fposmod(p.x - drawn.x + half, n) - half
		var dgy := -(fposmod(-p.z - -drawn.z + half, n) - half)
		g = Vector2(fposmod(g.x + ddx, n), fposmod(g.y - dgy, n))
	return drawn.y


# THE REFERENCE MARCHES — pick_flat_terrain and _flat_ray_blocked exactly as
# they were before the fast sample and the height-bound skip. Nothing in the
# game calls these; test_perf_fastpaths holds the fast paths to them ray for
# ray, so change the look here first and let the test say where they part.
static func pick_flat_terrain_reference(w: PopWorld, ro: Vector3, rd: Vector3):
	var sea = pick_flat_ground(ro, rd)
	var sea_g = null if sea == null else world_to_grid_f(sea as Vector3)
	if w == null or rd.y >= -1e-6:
		return sea_g
	var t := maxf(0.0, (ro.y - PICK_TOP_WU) / -rd.y)
	var t_prev := t
	var t_end := 300.0
	if sea != null:
		t_end = (sea as Vector3 - ro).length() + 8.0
	while t <= t_end:
		var p := ro + rd * t
		var r := _drawn_ground_at(w, p)
		if p.y <= float(r[1]):
			var lo := t_prev
			var hi := t
			for k in range(14):
				var mid := 0.5 * (lo + hi)
				var r2 := _drawn_ground_at(w, ro + rd * mid)
				if (ro + rd * mid).y <= float(r2[1]):
					hi = mid
				else:
					lo = mid
			return _drawn_ground_at(w, ro + rd * hi)[0]
		t_prev = t
		t += PICK_STEP_WU
	return sea_g


static func flat_ray_blocked_reference(w: PopWorld, eye: Vector3, q: Vector3) -> bool:
	var d := q - eye
	var dist := d.length()
	if dist < 1e-4:
		return false
	var dir := d / dist
	var t := 0.0
	if eye.y > PICK_TOP_WU:
		if dir.y >= -1e-6:
			return false
		t = (eye.y - PICK_TOP_WU) / -dir.y
	var t_end := dist - OCC_END_MARGIN_WU
	while t < t_end:
		var r := _drawn_ground_at(w, eye + dir * t)
		if (eye + dir * t).y < float(r[1]) - OCC_EPS_WU:
			return true
		t += OCC_STEP_WU
	return false


static func flat_ray_blocked(w: PopWorld, eye: Vector3, q: Vector3) -> bool:
	return _flat_ray_blocked(w, eye, q)


# An upper bound on the drawn ground's height anywhere (wu): the highest
# altitude in the world, since the curvature drop only ever LOWERS a point
# (drop >= 0 along view-up, whose y part cos(pitch) is >= 0). Cached against a
# copy-on-write snapshot of the altitude array, so ANY writer — set_alt or a
# test poking `alt[i]` — invalidates it (comparison is a pointer check while
# they still share a buffer, a memcmp otherwise). PICK_TOP_WU when the bound
# could not hold (a negative cos(pitch)).
static var _top_snap := PackedInt32Array()
static var _top_alt := 0


static func drawn_top_wu(w: PopWorld) -> float:
	if curve_cosp < 0.0:
		return PICK_TOP_WU
	var alt := w.alt
	if alt.size() != _top_snap.size() or alt != _top_snap:
		var mx := 0
		for v in alt:
			if v > mx:
				mx = v
		_top_alt = mx
		_top_snap = alt.duplicate()
	return float(_top_alt) / float(PopWorld.MAX_ALT) * FLAT_HEIGHT_WU


# Terrain palette matched to the playthrough video (world 1): tan dirt
# dominates, olive grass mottles gentler ground, pale sand shores, grey rock
# peaks. Water is the video's deep teal-blue.
const C_WATER  := Color(0.09, 0.26, 0.38)
const C_SAND   := Color(0.58, 0.50, 0.34)
const C_DIRT   := Color(0.50, 0.39, 0.25)
const C_DIRT2  := Color(0.42, 0.32, 0.20)
const C_GRASS  := Color(0.31, 0.44, 0.18)
const C_GRASS2 := Color(0.24, 0.37, 0.15)
const C_ROCK   := Color(0.46, 0.42, 0.36)

# --- The game's OWN ground colour, from bigf0 -------------------------------
#
# The constants above were matched to the playthrough video by eye. bigf0 is
# where the original actually gets ground colour: an authored 1152x256 texture
# sampled as [altitude + 140][light], decoded 2026-07-29
# (docs/formats/landscape.md). tools/convert_bigfade.py bakes the flat-lit
# column (U=64, what the engine uses for level ground) into a 1x1024 ramp,
# one texel per Populous altitude — so a lookup here replaces the hand-tuned
# ramp with the artists' own.
#
# Lighting stays Godot's: U is the original's 8-bit shading axis, and we have
# a real renderer. Faithful mode is about the COLOUR being theirs.
const RAMP_PATH := "res://gamedata/landscape/bigramp_%s.png"

static var _ramp: PackedColorArray = PackedColorArray()
static var _ramp_theme := ""


# Load the flat-lit altitude ramp for a theme. Returns false (and leaves the
# hand-tuned constants in charge) when the asset has not been converted.
static func load_ramp(theme := "0") -> bool:
	if _ramp_theme == theme and not _ramp.is_empty():
		return true
	var path := RAMP_PATH % theme
	if not FileAccess.file_exists(path):
		return false
	# gamedata/ is outside Godot's import pipeline — see CLAUDE.md.
	var img := Image.load_from_file(path)
	if img == null or img.get_height() < 2:
		return false
	var out := PackedColorArray()
	out.resize(img.get_height())
	for i in range(img.get_height()):
		out[i] = img.get_pixel(0, i)
	_ramp = out
	_ramp_theme = theme
	return true


static func has_ramp() -> bool:
	return not _ramp.is_empty()


static func clear_ramp() -> void:
	_ramp = PackedColorArray()
	_ramp_theme = ""


static func ramp_color(a: int) -> Color:
	var i := clampi(a, 0, _ramp.size() - 1)
	return _ramp[i]


# --- The original's per-cell LIGHT, bigf0's U column -------------------------
#
# Read out of D3DPopTB.exe (0x4be230, with loop-inlined twins at 0x4bdd40 and
# 0x4be0b0). This is the engine's whole terrain shading model:
#
#     gx  = A(x+1, y) - A(x, y)          raw Populous altitudes, forward diffs
#     gy  = A(x, y+1) - A(x, y)
#     num = SunZ + SunX*gx + SunY*gy     = 147 * (1 + gx + gy), sun is (147,147,147)
#     L   = clamp(trunc(num / 350) + ((cell+0xE & 0xF) + 8) * 16, 0, 255)
#
# The low nibble of cell+0xE is an OBJECT SHADOW amount, 0 on empty ground — so
# ordinary terrain has base 128. That single number is why our ground was pale:
# we sampled U=64, twice as bright as the engine's flat ground.
#
# TWO THINGS TO GET RIGHT, both load-bearing:
#
#  * `trunc` is x86 `idiv` — toward ZERO, not floor. GDScript's int/int also
#    truncates toward zero, but that is exactly the kind of assumption that
#    rots, so test_cell_light pins it. Floor division is off by one on every
#    downhill cell.
#  * The differences are on the SIMULATION grid (128x128 integers) and wrap.
#    They are not the subdivided render normal, and the divisor 350 sets the
#    contrast; approximating this from a smoothed normal loses both.
const SUN_XYZ := 147      # 0x401090 writes 0x93 to the three sun components
const LIGHT_DIV := 350    # 0x15e at 0x4be2ca
const LIGHT_FLAT := 128   # ((0 + 8) << 4): empty ground, no object shadow


static func cell_light_at(w: PopWorld, x: int, y: int) -> int:
	var a := w.get_alt(x, y)
	var gx := w.get_alt(x + 1, y) - a
	var gy := w.get_alt(x, y + 1) - a
	# One multiply because the sun's three components are equal.
	@warning_ignore("integer_division")
	var q := (SUN_XYZ * (1 + gx + gy)) / LIGHT_DIV
	# + the object-shadow nibble (cell+0xE & 0xF, World.light_bias): 16 per point.
	return clampi(q + LIGHT_FLAT + w.get_light_bias(x, y) * 16, 0, 255)


# --- THE VERTEX SHADE, and the sea's wave ------------------------------------
#
# Every terrain vertex the engine builds carries a SHADE LEVEL alongside its
# height, and that level indexes `fade0`: the drawn pixel is
# FADE[shade][texel]. Row 32 of fade0 is the exact identity in every theme, so
# a shade of 32 draws the albedo at 1.0x — which is what ordinary land gets.
# THE TERRAIN HAS NO RUNTIME DIRECTIONAL LIGHT; its sun is already baked into
# the colour by cell_light_at above.
#
# Decoded from popTB.exe's terrain vertex builder FUN_0046dc10 (both of its
# loops) and cross-witnessed instruction-for-instruction in D3DPopTB.exe at
# 0x46cd31 (land) / 0x46cd4e (water) and again at 0x46ce9x / 0x46cf0x:
#
#   land   shade = (word[cell + 8] >> 10) + 0x20
#   water  idx   = 16 * ((cy << 8) | cx)          ; watdisp as a FLAT array
#          T     = [0x89d188] & 0xff              ; the game-TURN counter
#          a     = watdisp[(idx + 257*T)       & 0xffff]
#          b     = watdisp[(idx - 257*T + 0x4c) & 0xffff]
#          s     = a + b
#          height = s >> 3                        ; RAW altitude units, 1..62
#          shade  = clamp((s >> 4) + 0x10, 1, 0x20)
#
# `word[cell + 8]` is a dynamic-light accumulator (point lights, spells), and
# it is 0 on ordinary ground — so LAND_SHADE = 32 = identity and unlit land is
# what almost every cell draws. The word's TOP SIX BITS are the accumulator and
# it saturates at 31 (`cmp ah, 0x7c` at 0x401627), so the land branch spans
# fade0 rows 32..63, i.e. 1.0x..3.86x. `sim/DynamicLights.gd` is the writer —
# decoded 2026-08-18 from the light module at 0x401040..0x401783 — and
# `light_image` below hands the field to the shader as a 128x128 texture, the
# same way `relief_image` hands it cliff0's row. With no light in range the
# texture is zero everywhere and the branch collapses to 32 exactly as before.
#
# Three details that decide the look and were each read out of the binary
# rather than guessed:
#
#  * THE UPPER CLAMP IS 0x20 IN THE 3D BUILD (0x46cdec: `cmp [esi+0x14], 0x20`)
#    and 0x3f in the software renderer. The unclamped value spans 16..47, so
#    this is not a formality: popTB lets the crests reach 1.98x, D3DPopTB caps
#    them at 1.0x, and the sea only ever DARKENS. We render the 3D game.
#  * 257*T scrolls one array step in each of watdisp's axes per turn, and the
#    two copies scroll opposite ways, so the field beats against itself.
#  * The counter is incremented once per GAME TURN (D3D 0x89d188; popTB's twin
#    0x885720 is bumped in the turn function 0x4aeac0 and zeroed by the level
#    init at 0x4521b0), NOT once per frame. Main drives it off the fixed
#    timestep at the engine's ~12 Hz turn rate, like the reincarnation
#    sequence does.
#
# WHICH vertices take the water branch (decoded 2026-08-02, the "ripples climb
# the beach" fix): the builder calls a predicate (D3D 0x46cfc0, popTB 0x46e040)
# on the vertex's own cell. It reads the cell's coast-TYPE nibble
# (cell+0xC & 0xf) through a 14-byte-stride property table at 0x5aa328 (popTB
# 0x5a3038): flags bit0 -> land, (flags & 0x3c) == 0 -> water, else byte +13
# bit7 decides. The nibble is written in the terrain-update pass FUN_0044df40
# (the same one that writes relief at 0x44e26e) via a 16-byte table at
# 0x5aa318 (popTB 0x5a3028, byte-identical) indexed by which of the quad's
# four corner cells — (x,y),(x,y+1),(x+1,y+1),(x+1,y) — have relief
# (cell+0xA) == 0, i.e. are OPEN SEA (3x3 max altitude == 0). Walking all 16
# corner masks through both tables collapses the whole machine to one rule:
#
#   a vertex waves  <=>  its own cell's relief == 0  <=>  OPEN SEA
#
# SHORE water (altitude 0 but land within the 3x3) takes the LAND branch:
# height = its real altitude (0) and shade = the identity 32. The wave —
# height AND ripple shade — always ends one full cell before the beach, on
# the open-sea -> shore quad ring. This is the same three-way class UV2.y
# already carries (cell_class_at below), so the shader's `wet` is simply
# "class == 0", ramped across that one quad by the attribute interpolation.
#
# The terrain's own distance attenuation, which would be subtracted from this
# level at 0x46eb48 before the triangle is emitted, ships as BSS zeros in both
# builds (D3DPopTB 0x89ce41/0x89ce45 sit past .data's raw size), so nothing
# fades terrain with distance. Models have their own, live, fade.
const LAND_SHADE := 32          # (word[cell+8] >> 10) + 0x20 with no point lights; sent to terrain.gdshader as land_shade
const FADE_IDENTITY := 32       # fade0's identity row
const WAVE_CELL_STEP := 16      # array steps per cell, `lea ebp, [eax*8]` on 2*i
const WAVE_FIELD := 65536       # watdisp.dat is 0x10000 bytes, addressed flat
const WAVE_SCROLL := 257        # 0x101: one step in each axis per turn
const WAVE_PHASE := 76          # 0x4c, the second copy's fixed offset
const WAVE_HEIGHT_SHIFT := 3    # height = s >> 3, raw altitude units
const WAVE_SHADE_SHIFT := 4     # shade  = (s >> 4) + 16
const WAVE_SHADE_BIAS := 16     # 0x10
const WAVE_SHADE_MIN := 1       # 0x46cde0
const WAVE_SHADE_MAX := 32      # 0x20 at 0x46cdec — the 3D build's cap
# THE WAVE'S RATE (DECODED 2026-10-20, docs/formats/water.md "The wave's rate").
# The wave counter is the GAME TURN. The main loop (0x4a5590) sets
# ms_per_turn = 1000 / byte[0x89d161] with an integer idiv (12 -> 83) and runs
# (byte[0x895dac] + 1) turns per 83 ms deadline, so the turn rate is
# 1000/83 = 12.048 per second at game speed 0 and (speed + 1) times that at
# higher speeds. (Not 12.0: that was 0.4% slow, and ignored the speed setting.)
const GAME_MS_PER_TURN := 83        # 1000 / 12, integer divide, 0x4a5590
const WAVE_TURN_HZ := 1000.0 / float(GAME_MS_PER_TURN)    # at game speed 0
const GAME_SPEED_MAX := 4           # the speed byte is clamped 0..4 (ai-computer-player.md 1.1)
# Game speed, byte [0x895dac]. Its default is the options table's own row
# (address 0x00895dac, see default_game_speed), 0.
static var game_speed := 0


# Game turns per second at a given game speed.
static func game_turn_hz(speed: int) -> float:
	return float(clampi(speed, 0, GAME_SPEED_MAX) + 1) * WAVE_TURN_HZ


# Seconds per game turn at the CURRENT game speed. Every clock that rides the
# engine's turn at the sea's rate (the wave, the dynamic lights, building
# smoke) takes its step from here.
static func game_turn_s() -> float:
	return 1.0 / game_turn_hz(game_speed)


# The compiled default of byte [0x895dac] from frontend.json's options table.
static func default_game_speed(path: String = "res://gamedata/frontend.json") -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return 0
	var j = JSON.parse_string(f.get_as_text())
	if not (j is Dictionary):
		return 0
	for row in j.get("defaults", []):
		if String(row.get("address", "")).to_lower() == "0x00895dac":
			return clampi(int(row.get("value", 0)), 0, GAME_SPEED_MAX)
	return 0


# `s = a + b` for one cell, given watdisp as a flat 65,536-byte array.
# `turn` is the engine's counter; only its low byte matters.
static func wave_sum_at(field: PackedByteArray, x: int, y: int, turn: int) -> int:
	if field.size() < WAVE_FIELD:
		return 0
	var idx := WAVE_CELL_STEP * (((y & 127) << 8) | (x & 127))
	var t := (turn & 0xff) * WAVE_SCROLL
	var a := field[(idx + t) & (WAVE_FIELD - 1)]
	var b := field[(idx - t + WAVE_PHASE) & (WAVE_FIELD - 1)]
	return a + b


# The sea surface's height for that sum, in RAW Populous altitude units.
static func wave_height(s: int) -> int:
	return s >> WAVE_HEIGHT_SHIFT


# ...and its fade0 row.
static func wave_shade(s: int) -> int:
	return clampi((s >> WAVE_SHADE_SHIFT) + WAVE_SHADE_BIAS,
		WAVE_SHADE_MIN, WAVE_SHADE_MAX)


# The engine's per-vertex wave predicate (see the section comment above for
# the decode): a vertex is displaced and shaded by the wave iff its own cell
# is OPEN SEA — relief 0, the 3x3 neighbourhood all at altitude 0. Shore
# water takes the land branch and stays flat at the identity shade. This is
# what the shader's `wet` term evaluates via UV2.y; tests call it here so the
# rule has one authoritative statement.
static func wave_wets_cell(w: PopWorld, x: int, y: int) -> bool:
	return cell_class_at(w, x, y) == 0.0


# fade0's brightness for a shade level: row 32 is the identity and the measured
# curve is 2^((level - 32) / 16) (docs/formats/landscape.md), which is what
# render/model.gdshader uses for models. The multiply lands on 8-bit PALETTE
# values, i.e. in gamma space — a consumer working in linear light has to raise
# this to 2.2, exactly as the model shader does.
static func fade_multiplier(shade: int) -> float:
	return pow(2.0, float(shade - FADE_IDENTITY) / 16.0)


# --- The original's per-cell RELIEF, cliff0's row ----------------------------
#
# The engine's third ground stage remaps bigf0's palette index through
# cliff0[(cell+0xA) >> 2][index] (docs/formats/landscape.md). `cell+0xA` is one
# byte with TWO TENANTS and the byte itself is simulation state, so it lives in
# `sim/World.gd` — `local_relief` is the terrain's tenant (0x44e26e), `burn` is
# the fire system's (128..255, written by Volcano's lava loop at 0x50e8c5 under
# the engine's `[cell+0xd] = 0x80` hand-over flag), and `relief_byte` is the
# hand-over rule: a cell the fire owns is one the terrain may not write.
#
# This file keeps the NAMES because cliff0's row is a rendering concern and the
# shader's axes are checked against them; the arithmetic has exactly one home.
const RELIEF_SHIFT := PopWorld.RELIEF_SHIFT   # (max - min) >> 3   0x44e253
const RELIEF_MIN := PopWorld.RELIEF_MIN       # ...clamped up to 1 0x44e260
const RELIEF_MAX := PopWorld.RELIEF_MAX       # ...and down to 127 0x44e256
const CLIFF_SHIFT := 2      # relief >> 2 selects the row 0x4bec98 (>>18 of 16.16)


static func cell_relief_at(w: PopWorld, x: int, y: int) -> int:
	return w.relief_byte(x, y)


# The cliff0 ROW the terrain shader's `cliff_row()` draws at fraction (u, v) of
# a cell whose corners A (x,y), B (x+1,y), C (x+1,y+1), D (x,y+1) hold
# cell+0xA: relief_tex's hardware bilinear (texel x at UV = x, see the shader),
# then `>> 2`. This is per VERTEX, never per cell: D3DPopTB's tile builder seeds
# a 16.16 accumulator with each corner's byte and bilerps it across the 16x16
# texels (0x4be8f1..0x4bec98), so a burnt building's stain (0x7f, row 31, at
# every footprint point) ramps to its neighbours' row across one tile. Held to
# the exe at u = i/16, v = j/16 by gamedata/oracle/scorch_tile.json
# (test_scorch_stain); docs/engine/decodes/scorch_stain.md.
static func cliff_row_at(a: int, b: int, c: int, d: int, u: float, v: float) -> int:
	var r: float = lerpf(lerpf(float(a), float(b), u), lerpf(float(d), float(c), u), v)
	return int(floor(r / float(1 << CLIFF_SHIFT)))


# The whole relief field as a 128x128 R8 image — one texel per SIM CELL, which
# is what makes the shader's bilinear sampling the engine's own corner bilerp.
static func relief_image(w: PopWorld) -> Image:
	var n: int = PopWorld.SIZE
	var buf := PackedByteArray()
	buf.resize(n * n)
	for y in range(n):
		var row := y * n
		for x in range(n):
			buf[row + x] = cell_relief_at(w, x, y)
	return Image.create_from_data(n, n, false, Image.FORMAT_R8, buf)


# The dynamic-light field as a 128x128 R8 image, one texel per SIM CELL — the
# land branch's `(word[cell+8] >> 10)`, 0..31, stored raw so the shader reads it
# back as `r * 255`. Same convention as `relief_image`, so the shader's bilinear
# fetch at (cell + 0.5)/128 lands exactly on the cell's value at a corner and
# interpolates between corners, which is the engine's own Gouraud step.
static func light_image(w: PopWorld) -> Image:
	var n: int = PopWorld.SIZE
	var buf := PackedByteArray()
	buf.resize(n * n)
	if w.dyn_light.size() == PopWorld.CELLS:
		for y in range(n):
			var row := y * n
			for x in range(n):
				buf[row + x] = w.dyn_light[row + x]
	return Image.create_from_data(n, n, false, Image.FORMAT_R8, buf)


# The fog field for terrain.gdshader's fog_tex: 32 on an explored cell, 0 on an
# unexplored one (the per-corner value FUN_004c0ec0 builds; visibility.md
# §4.1). An all-explored world is simply 32 everywhere.
static func fog_image(w: PopWorld) -> Image:
	var buf := PackedByteArray()
	buf.resize(PopWorld.CELLS)
	for i in range(PopWorld.CELLS):
		buf[i] = FOG_EXPLORED if w.explored[i] != 0 else 0
	return Image.create_from_data(PopWorld.SIZE, PopWorld.SIZE, false,
		Image.FORMAT_R8, buf)


const FOG_EXPLORED := 32


# Push newly explored cells (World.take_fog_revealed) into the fog image.
static func fog_image_cells(img: Image, cells: PackedInt32Array) -> void:
	for i in cells:
		@warning_ignore("integer_division")
		img.set_pixel(i % PopWorld.SIZE, i / PopWorld.SIZE,
			Color8(FOG_EXPLORED, 0, 0, 255))


# Rewrite the whole light field into an existing image. A light moves every
# turn and its patch is only 7x7, but the pool is 50 lights and the undo/redo
# pass has already touched every cell any of them covers, so there is no region
# to be clever about — 16,384 byte writes is cheaper than tracking them.
static func update_light_image(w: PopWorld, img: Image) -> void:
	if img == null or w.dyn_light.size() != PopWorld.CELLS:
		return
	var n: int = PopWorld.SIZE
	img.set_data(n, n, false, Image.FORMAT_R8, w.dyn_light)


# Repaint only the cells an edit could have moved. A full field is 16,384 cells
# x 9 samples and a sculpt happens on every mouse drag, so this is the same
# split the chunk meshes make — and the same one the engine makes, which
# recomputes cell+0xA for the 3x3 around each altitude it writes (0x44df40).
#
# ONE RING WIDER THAN THE EDIT, because relief reads its neighbours: moving cell
# (x, y) changes the relief of everything within a Chebyshev distance of 1 from
# it. Getting that off by one leaves a stale rim of relief around every sculpt,
# which is invisible on gentle ground and shows as a hard colour step on steep
# ground — so it is checked against a full rebuild in test_cell_relief.
#
# BOTH axes wrap. The first version clamped y instead, on the reasoning that the
# terrain mesh only spans rows 0..126 and the globe pinches at the poles — and
# that is true of the MESH and irrelevant here. `World.deform` wraps in y, so an
# edit near row 1 really does move altitudes at row 126, and `relief_image`
# recomputes every row with wrapping. The test that compares this against a full
# rebuild found the disagreement immediately: 28 stale cells per polar sculpt.
# Rule 1 again — the simulation is a torus, and wrapping is never optional.
static func update_relief_region(w: PopWorld, img: Image,
		gx: int, gy: int, radius: int) -> void:
	if img == null:
		return
	var r := radius + 1
	for dy in range(-r, r + 1):
		var wy := PopWorld.wrapc(gy + dy)
		for dx in range(-r, r + 1):
			var wx := PopWorld.wrapc(gx + dx)
			img.set_pixel(wx, wy, Color8(cell_relief_at(w, wx, wy), 0, 0, 255))


static func alt_to_world_height(a: int) -> float:
	return float(a) / float(PopWorld.MAX_ALT) * height_wu()


# THE GRID -> SPHERE CONVENTION, in one place so nothing can disagree with it.
#
# Note the NEGATED z. Without it the world renders MIRRORED: at lon 0 a surface
# point is +X and east (increasing longitude, increasing grid x) is +Z, so a
# camera looking down at it with north (+Y) up has screen-right
# = forward x up = (-X) x (+Y) = -Z, and east comes out on the LEFT. Every map
# was a mirror image of the original's, which nothing caught for months because
# no check in this project had ever compared left against right with the real
# game. Feedback, 2026-07-30, shown the starting island: "so everything looks like
# it needs mirroring, flipping to the other side."
#
# The minimap was always right — it draws the grid directly (col = x,
# row = 127 - y) — so a mirrored globe also disagreed with our own minimap.
static func dir_for(lon: float, lat: float) -> Vector3:
	return Vector3(cos(lat) * cos(lon), sin(lat), -cos(lat) * sin(lon))


# ...and its inverse. Keep them together: they are one decision.
static func lon_of(dir: Vector3) -> float:
	return atan2(-dir.z, dir.x)


# The eastward tangent at a longitude: d(dir_for)/d(lon), normalised. It belongs
# HERE, beside dir_for, because it is the same decision — and because a copy of
# it living in Main is exactly how the projection went half-changed once: the
# mirror fix updated one copy of this formula and missed a line-wrapped second
# one in _pan_focus, which then fed the NEW inverse with an OLD basis. Panning
# negated the longitude every frame and the camera flipped back and forth.
static func east_for(lon: float) -> Vector3:
	return Vector3(-sin(lon), 0.0, -cos(lon))


static func lat_of(dir: Vector3) -> float:
	return asin(clampf(dir.y, -1.0, 1.0))


# Cell -> world position under the ACTIVE projection (flat or sphere).
static func cell_pos(w: PopWorld, x: int, y: int) -> Vector3:
	if flat:
		var wx := float(PopWorld.wrapc(x))
		var wy := float(PopWorld.wrapc(y))
		return flat_pos(wx, wy, alt_bilinear(w, wx, wy) / float(PopWorld.MAX_ALT) * FLAT_HEIGHT_WU)
	return sphere_pos(w, x, y)


# Bilinear altitude of the DRAWN GROUND under a thing at the fractional grid
# coordinate (fx, fy) — the same interpolation the terrain quads render with, so
# anything seated with it sits ON the drawn surface. In the flat world the
# terrain is drawn CELL_SHIFT toward -x/-y of the grid the things use (see
# CELL_SHIFT), so the altitude field is read at (fx + CELL_SHIFT, fy +
# CELL_SHIFT): a thing at a cell's centre stands at the mean of that quad's four
# corners, as the engine's ground sampler (FUN_0044e940) gives. get_alt wraps
# for itself on both axes.
static func alt_bilinear(w: PopWorld, fx: float, fy: float) -> float:
	if flat:
		return alt_bilinear_raw(w, fx + CELL_SHIFT, fy + CELL_SHIFT)
	return alt_bilinear_raw(w, fx, fy)


# The altitude field interpolated at a coordinate of its OWN frame (altitude
# point c at the integer c): what the terrain mesh builders emit, and the
# sphere's height.
static func alt_bilinear_raw(w: PopWorld, fx: float, fy: float) -> float:
	var x0 := int(floor(fx))
	var y0 := int(floor(fy))
	var tx := fx - float(x0)
	var ty := fy - float(y0)
	var a00 := float(w.get_alt(x0, y0))
	var a10 := float(w.get_alt(x0 + 1, y0))
	var a01 := float(w.get_alt(x0, y0 + 1))
	var a11 := float(w.get_alt(x0 + 1, y0 + 1))
	return lerp(lerp(a00, a10, tx), lerp(a01, a11, tx), ty)


# Position at a fractional grid coordinate, with bilinear altitude. Used by
# the build-placement outline so it hugs the ground across cell boundaries.
static func cell_pos_f(w: PopWorld, fx: float, fy: float) -> Vector3:
	if flat:
		return flat_pos(fx, fy,
			alt_bilinear(w, fx, fy) / float(PopWorld.MAX_ALT) * FLAT_HEIGHT_WU)
	return sphere_pos_f(w, fx, fy)


# --- THE CAMERA-MOVE SWEEP ---------------------------------------------------
#
# Main._refresh_flat_anchor re-places every standing node — each person, tree,
# building and stone — whenever the flat camera moves, and on a scroll that is
# EVERY FRAME: the curvature drop is measured from the focus, so it moves with
# it. Through cell_pos_f/cell_pos + region_contains that was ~28 script calls
# per node (each get_alt alone is three), 9 ms a frame on a 400-person level
# before a pixel was drawn (2026-10-12, --perf-report anchor_ms_per_call).
#
# These are the SAME arithmetic, in the same order and the same precision,
# inlined over a snapshot of the statics taken once per sweep: sweep_begin()
# reads origin, the drop frame and the region shapes (dictionaries!) once,
# and each node then costs two calls. Flat world only — the sphere never
# sweeps. test_flat_sweep_fast_path holds sweep_pos_f/sweep_pos_cell/sweep_vis
# equal to cell_pos_f/cell_pos/region_contains, exactly, across random
# origins, frames, regions and ease states. Call sweep_begin() after the
# statics change and before the first sweep_* call; nothing else may write
# them in between.
static var _sw_ox := 0.0
static var _sw_oy := 0.0
static var _sw_k := 0.0
static var _sw_fx := 0.0
static var _sw_fy := 1.0
static var _sw_sinp := 0.0
static var _sw_cosp := 1.0
static var _sw_region := false        # region_on and a target shape exists
static var _sw_ease := false          # region_t < 1 and an eased-from shape
static var _sw_t := 1.0
# Shape b (target) and a (eased-from): quad flag, then zn, zf, hn, hf / r.
static var _sw_bq := false
static var _sw_b0 := 0.0
static var _sw_b1 := 0.0
static var _sw_b2 := 0.0
static var _sw_b3 := 0.0
static var _sw_aq := false
static var _sw_a0 := 0.0
static var _sw_a1 := 0.0
static var _sw_a2 := 0.0
static var _sw_a3 := 0.0


static func sweep_begin() -> void:
	_sw_ox = origin.x
	_sw_oy = origin.y
	_sw_k = curve_k
	_sw_fx = curve_fwd.x
	_sw_fy = curve_fwd.y
	_sw_sinp = curve_sinp
	_sw_cosp = curve_cosp
	_sw_region = region_on and not region_b.is_empty()
	_sw_t = region_t
	_sw_ease = region_t < 1.0 and not region_a.is_empty()
	_sw_bq = bool(region_b.get("quad", false))
	if _sw_bq:
		_sw_b0 = region_b.zn
		_sw_b1 = region_b.zf
		_sw_b2 = region_b.hn
		_sw_b3 = region_b.hf
	else:
		_sw_b0 = float(region_b.get("r", 25.0))
	_sw_aq = bool(region_a.get("quad", false))
	if _sw_aq:
		_sw_a0 = region_a.zn
		_sw_a1 = region_a.zf
		_sw_a2 = region_a.hn
		_sw_a3 = region_a.hf
	else:
		_sw_a0 = float(region_a.get("r", 25.0))


# flat_pos over the snapshot.
static func _sweep_flat(fx: float, fy: float, h: float) -> Vector3:
	var dx := fposmod(fx - _sw_ox + 64.0, 128.0) - 64.0
	var dy := fposmod(fy - _sw_oy + 64.0, 128.0) - 64.0
	var drop := 0.0
	if _sw_k > 0.0:
		var rx := dx * _sw_fy - dy * _sw_fx
		var along := dx * _sw_fx + dy * _sw_fy
		var zv := _sw_cosp * along - _sw_sinp * h
		drop = _sw_k * (rx * rx + zv * zv)
	return Vector3(
		_sw_ox + dx - drop * _sw_sinp * _sw_fx,
		h - drop * _sw_cosp,
		-(_sw_oy + dy) + drop * _sw_sinp * _sw_fy)


# cell_pos_f (flat): bilinear altitude, then flat_pos. `alt` is the world's
# own PackedInt32Array; `& 127` is PopWorld.wrapc for its 128-cell axes.
static func sweep_pos_f(alt: PackedInt32Array, fx: float, fy: float) -> Vector3:
	var sx := fx + CELL_SHIFT              # alt_bilinear's frame
	var sy := fy + CELL_SHIFT
	var x0 := int(floor(sx))
	var y0 := int(floor(sy))
	var tx := sx - float(x0)
	var ty := sy - float(y0)
	var r0 := (y0 & 127) << 7
	var r1 := ((y0 + 1) & 127) << 7
	var c0 := x0 & 127
	var c1 := (x0 + 1) & 127
	var a00 := float(alt[r0 | c0])
	var a10 := float(alt[r0 | c1])
	var a01 := float(alt[r1 | c0])
	var a11 := float(alt[r1 | c1])
	var a: float = lerp(lerp(a00, a10, tx), lerp(a01, a11, tx), ty)
	return _sweep_flat(fx, fy, a / float(PopWorld.MAX_ALT) * FLAT_HEIGHT_WU)


# cell_pos (flat): the quad-centre height of the cell, flat_pos at its grid point.
static func sweep_pos_cell(alt: PackedInt32Array, x: int, y: int) -> Vector3:
	return sweep_pos_f(alt, float(x & 127), float(y & 127))


# The World, while its fog is on and things on unexplored cells must hide.
static var sweep_fog = null


# region_contains(wrap_deltaf(origin.x, cx), wrap_deltaf(origin.y, cy)).
static func sweep_vis(cx: float, cy: float) -> bool:
	# FOG: a thing standing on an unexplored cell is not drawn at all
	# (FUN_0046d070 0x46d0f8; visibility.md §4.2). `sweep_fog` is the World
	# while its fog is on, else null — it costs one compare otherwise.
	if sweep_fog != null and sweep_fog.explored[
			(posmod(floori(cy), 128) << 7) | posmod(floori(cx), 128)] == 0:
		return false
	if not _sw_region:
		return true
	var dgx := fposmod(cx - _sw_ox + 64.0, 128.0) - 64.0
	var dgy := fposmod(cy - _sw_oy + 64.0, 128.0) - 64.0
	var rx := dgx * _sw_fy - dgy * _sw_fx
	var along := dgx * _sw_fx + dgy * _sw_fy
	var sd: float
	if _sw_bq:
		var hw := lerpf(_sw_b2, _sw_b3, clampf((along - _sw_b0) / (_sw_b1 - _sw_b0), 0.0, 1.0))
		sd = maxf(maxf(_sw_b0 - along, along - _sw_b1), absf(rx) - hw)
	else:
		sd = sqrt(rx * rx + along * along) - _sw_b0
	if _sw_ease:
		var sa: float
		if _sw_aq:
			var hwa := lerpf(_sw_a2, _sw_a3, clampf((along - _sw_a0) / (_sw_a1 - _sw_a0), 0.0, 1.0))
			sa = maxf(maxf(_sw_a0 - along, along - _sw_a1), absf(rx) - hwa)
		else:
			sa = sqrt(rx * rx + along * along) - _sw_a0
		sd = lerpf(sa, sd, _sw_t)
	return sd <= 0.0


# THE SKY'S FOG LEVEL (visibility.md 4.2.1, 0x4a2ee5): the engine counts the
# explored cells the terrain walker DREW this frame (`[0x87ca50]`, FUN_0046d070)
# and sets `k = n * 16 / 50` (16 once n > 50) - the sky ramp is then scaled by
# k / 16. This is that count over OUR drawn region (the sweep's own region test,
# the cells `sweep_vis` lets through), stopped at `cap` (50 is all that matters),
# scanning only the box the region can reach round the rebase origin. Call after
# `sweep_begin()`.
static func explored_in_view(w, cap: int = 50) -> int:
	var half := 40
	if _sw_region:
		var ext := _sw_b0
		if _sw_bq:
			ext = sqrt(_sw_b1 * _sw_b1 + maxf(_sw_b2, _sw_b3) * maxf(_sw_b2, _sw_b3))
		if _sw_ease:
			var ea := _sw_a0
			if _sw_aq:
				ea = sqrt(_sw_a1 * _sw_a1 + maxf(_sw_a2, _sw_a3) * maxf(_sw_a2, _sw_a3))
			ext = maxf(ext, ea)
		half = mini(int(ceil(ext)) + 2, 64)
	var ox := int(floor(_sw_ox))
	var oy := int(floor(_sw_oy))
	var n := 0
	for dy in range(-half, half + 1):
		var gy := posmod(oy + dy, 128)
		var row := gy << 7
		for dx in range(-half, half + 1):
			var gx := posmod(ox + dx, 128)
			if w.explored[row | gx] == 0:
				continue
			if _sw_region and not sweep_vis(float(gx) + 0.5, float(gy) + 0.5):
				continue
			n += 1
			if n >= cap:
				return cap
	return n


# k = min(16, n * 16 / 50), integer (0x4a2ee5..0x4a2f2e).
static func sky_fog_k(n: int) -> int:
	return 16 if n > 50 else n * 16 / 50


# How a grid-space motion (dgx, dgy) at fractional cell (fx, fy) reads ON
# SCREEN, for picking a billboard sprite's facing: returns (screen right,
# screen up) components. Two exact steps, both this file's conventions:
#
#   grid -> world: the derivative of the cell_pos projection.
#     d(dir_for)/dlon = cos(lat) * east_for(lon) and d(dir_for)/dlat = north,
#     with x spanning TAU over SIZE cells and y spanning PI over SIZE-1 — so an
#     east cell is about twice as wide as a north cell and narrows with
#     latitude. That anisotropy is real: it is what the viewer sees, so it
#     belongs in the facing too.
#   world -> screen: projection onto the camera basis (x = right, y = up). A
#     billboard is drawn in the camera plane, so its correct facing is a
#     property of the VIEW, not of world axes — the same velocity must land in
#     a different compass bank as the camera orbits or rotates.
static func grid_motion_on_screen(fx: float, fy: float, dgx: float, dgy: float,
		cam: Basis) -> Vector2:
	if flat:
		# Square cells: east and north steps are the SAME world length, so
		# grid diagonals are true 45 degrees in the world (the tilt still
		# compresses screen-vertical, which is the view's business).
		var fv := Vector3(dgx, 0.0, -dgy)
		return Vector2(fv.dot(cam.x), fv.dot(cam.y))
	var lon := fx / float(PopWorld.SIZE) * TAU
	var lat := -PI * 0.5 + fy / float(PopWorld.SIZE - 1) * PI
	var up := dir_for(lon, lat)
	var east := east_for(lon)
	var north := up.cross(east).normalized()
	var v := east * (dgx * TAU / float(PopWorld.SIZE) * cos(lat)) \
		+ north * (dgy * PI / float(PopWorld.SIZE - 1))
	return Vector2(v.dot(cam.x), v.dot(cam.y))


static func alt_color(a: int) -> Color:
	return cell_color_at(a, 0, 0)


# Deterministic per-cell hash for terrain mottling.
static func _mottle(x: int, y: int) -> float:
	var h := (x * 374761393 + y * 668265263) ^ 0x5bf03635
	h = (h ^ (h >> 13)) * 1274126177
	return float((h ^ (h >> 16)) & 0xFFFF) / 65535.0

# Smooth value noise over the grid: bilinear blend of hashed lattice points.
# Per-CELL white noise (what this used to be) is the enemy — at grazing angles
# it dithers into the classic stipple pattern old engines used to fake
# transparency, and the eye reads solid ground as see-through.
static func _smooth(x: int, y: int, scale: float) -> float:
	var fx := float(x) / scale
	var fy := float(y) / scale
	var ix := int(floor(fx))
	var iy := int(floor(fy))
	var tx := fx - float(ix)
	var ty := fy - float(iy)
	tx = tx * tx * (3.0 - 2.0 * tx)
	ty = ty * ty * (3.0 - 2.0 * ty)
	var a00 := _mottle(ix, iy)
	var a10 := _mottle(ix + 1, iy)
	var a01 := _mottle(ix, iy + 1)
	var a11 := _mottle(ix + 1, iy + 1)
	return lerp(lerp(a00, a10, tx), lerp(a01, a11, tx), ty)


static func cell_color_at(a: int, x: int, y: int) -> Color:
	if a <= PopWorld.SEA_LEVEL:
		return C_WATER
	# The game's own ramp when it has been converted. Colour comes from
	# altitude alone, exactly as bigf0 does it — the grain is the tile
	# texture's job, and the shader multiplies the two.
	if not _ramp.is_empty():
		return ramp_color(a)
	var t := float(a) / float(PopWorld.MAX_ALT)
	# Two octaves of smooth noise: broad patches with gentle local variation.
	var m := _smooth(x, y, 7.0) * 0.7 + _smooth(x + 53, y + 19, 2.5) * 0.3
	if t < 0.03:
		return C_SAND.lerp(C_DIRT, m * 0.5)
	# Grass-dominant, blending CONTINUOUSLY into dirt rather than switching.
	var g := clampf((m - 0.30) / 0.34, 0.0, 1.0)
	var grass := C_GRASS.lerp(C_GRASS2, _smooth(x + 71, y + 13, 4.0))
	var dirt := C_DIRT.lerp(C_DIRT2, _smooth(x + 11, y + 91, 3.0))
	return dirt.lerp(grass, g)


# Per-vertex material data for the TEXTURED path (render/terrain.gdshader),
# carried in UV2 rather than a second colour array:
#   .x = dirt weight, 0 = the game's grass tile, 1 = its bare-dirt tile
#   .y = land mask, from the integer `alt > 0` test — never a height threshold
#
# Deliberately reuses the same noise as cell_color_at, so the textured and
# vertex-colour paths agree about where grass is and switching between them
# does not move the grassland.
#
# NOTE what actually rides in UV2.y on the mesh: cell_class_at, which is this
# land mask plus one more state (SHORE). cell_mix_at is kept as the DIRT WEIGHT
# producer and its .y as the plain two-state mask.
static func cell_mix_at(a: int, x: int, y: int) -> Vector2:
	if a <= PopWorld.SEA_LEVEL:
		return Vector2(1.0, 0.0)
	var t := float(a) / float(PopWorld.MAX_ALT)
	if t < 0.03:
		return Vector2(1.0, 1.0)      # shoreline is bare ground, as in the video
	var m := _smooth(x, y, 7.0) * 0.7 + _smooth(x + 53, y + 19, 2.5) * 0.3
	return Vector2(1.0 - clampf((m - 0.30) / 0.34, 0.0, 1.0), 1.0)


# THE ENGINE'S THIRD TERRAIN STATE, and why the land mask alone cannot carry it.
#
# D3DPopTB.exe picks a DIFFERENT bigf0 row base for open sea than for anything
# near land. The tile builders at 0x4be8ea (16x16) and 0x4bf8c7 (32x32) both do:
#
#     V = alt + 0x4b                       ; 75, unconditionally
#     if (cell[+0xA] != 0) { V += 0x4b;    ; 150 total
#                            V = min(V, 0x3fe) }   ; 1022, land branch only
#
# and `cell[+0xA]` is written at 0x44e243-0x44e295: it is `clamp((max - min of
# the 3x3 altitude neighbourhood) >> 3, 1, 127)`, and it is set to ZERO exactly
# when that neighbourhood's MAXIMUM is 0 — i.e. when the cell and all eight of
# its neighbours are at sea level. So "+0xA == 0" means OPEN SEA, and the two
# row bases are open sea 75 / everything else 150.
#
# The expansion's separate build D3DPopTBUW.exe carries the same four sites with
# the same three constants at 0x4d15d3 (different addresses, different
# compilation) — so this does not rest on one binary.
#
# Consequences, both of which the old two-state mask could not express:
#   * open sea samples bigf0's WATER band (rows 1..139 — row 75, spread to
#     35..114 by disp0's row term). That band is per-theme, and for theme 'u'
#     (Inferno) it is orange, not blue.
#   * a sea-level cell that merely TOUCHES land samples row 150, the same row as
#     altitude-0 land. That is the original's sandy shore ring, and because V is
#     bilinear across the cell the 75 -> 150 step becomes a one-cell gradient.
#
# Encoded as three levels in one channel so no new vertex attribute is needed:
#   0.0  open sea      (3x3 max altitude == 0)
#   0.25 shore water   (at sea level, but with land within the 3x3)
#   1.0  land          (alt > 0)
# The shader recovers both signals from it exactly:
#   near_land  = clamp(class / SHORE_CLASS, 0, 1)          -> row base
#   land_mask  = (class - SHORE_CLASS) / (1 - SHORE_CLASS) -> the old 0/1 mask
# An open-sea vertex is never adjacent to a land vertex (a land cell puts every
# 3x3 neighbour in SHORE at worst), so the land mask's shoreline crossfade sees
# exactly the same 0 -> 1 sweep it saw when this channel was binary.
const SHORE_CLASS := 0.25


static func cell_class_at(w: PopWorld, x: int, y: int) -> float:
	if w.get_alt(x, y) > PopWorld.SEA_LEVEL:
		return 1.0
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if w.get_alt(x + dx, y + dy) > PopWorld.SEA_LEVEL:
				return SHORE_CLASS
	return 0.0


# The engine's bigf0 row base for a cell, for tests and offline checks.
static func cell_row_base_at(w: PopWorld, x: int, y: int) -> int:
	return OPEN_SEA_ROW if cell_class_at(w, x, y) == 0.0 else LAND_ROW


const OPEN_SEA_ROW := 75    # 0x4b at 0x4be8ea, applied to every cell
const LAND_ROW := 150       # the second 0x4b at 0x4be8fc, relief != 0 only


static func cell_uv2_at(w: PopWorld, x: int, y: int) -> Vector2:
	return Vector2(cell_mix_at(w.get_alt(x, y), x, y).x, cell_class_at(w, x, y))


# Render-side subdivision. The SIMULATION stays 128x128 — this only smooths
# how each cell is drawn, using bilinear height sampling, so slopes read as
# rolling ground instead of hard facets. Purely a projection concern.
const SUBDIV := 2

# Terrain is drawn as a grid of CHUNK x CHUNK cell blocks, each its own mesh,
# so a sculpt rebuilds only the blocks it touched. Rebuilding the whole planet
# cost ~1.3s at SUBDIV=2 — a second-long freeze on every click.
const CHUNK := 16
const CHUNKS := 8          # 8 x 16 = 128 cells


static func build(w: PopWorld) -> ArrayMesh:
	if flat:
		# The full torus: 128 rows, the last quad row sampling row 0's heights
		# through the wrap — the y seam the sphere had to pinch into poles is
		# seamless here, exactly as the x seam always was.
		return build_region(w, 0, 0, PopWorld.SIZE, PopWorld.SIZE)
	return build_region(w, 0, 0, PopWorld.SIZE, PopWorld.SIZE - 1)


# Chunk (cx, cy) of the terrain grid.
#
# FLAT chunks are built in CHUNK-LOCAL coordinates (vertex (0,*,0) at the
# chunk's own cell origin) and positioned by their MeshInstance transform, so
# the same mesh can be drawn at either torus representative when the rebase
# ring straddles the seam. Sphere chunks stay in world space at identity, as
# _pick_cell's ray intersection requires.
static func build_chunk(w: PopWorld, cx: int, cy: int) -> ArrayMesh:
	if flat:
		return build_region(w, cx * CHUNK, cy * CHUNK, CHUNK, CHUNK)
	var y0 := cy * CHUNK
	var y1 := mini(y0 + CHUNK, PopWorld.SIZE - 1)
	return build_region(w, cx * CHUNK, y0, CHUNK, maxi(0, y1 - y0))


static func build_region(w: PopWorld, ox: int, oy: int, n_cols: int, n_rows: int) -> ArrayMesh:
	if flat and fast_flat and FAST_FLAT_EXACT:
		return mesh_from_arrays(build_region_arrays_flat(
			flat_patch(w, ox, oy, n_cols, n_rows), ox, oy, n_cols, n_rows, ox, oy,
			bias_patch(w, ox, oy, n_cols, n_rows)))
	return build_region_reference(w, ox, oy, n_cols, n_rows)


# Rows of cells per BAND — the unit render/ChunkBuilder.gd builds in parallel
# and, for a chunk under repeated edits, the unit it rebuilds: a band whose
# rows no change can reach keeps its cached arrays. Must divide CHUNK.
const BAND_ROWS := 4
const BANDS_PER_CHUNK := 4                    # CHUNK / BAND_ROWS
const ALL_BANDS := (1 << BANDS_PER_CHUNK) - 1


# THE CHUNKS — AND BANDS — AN ALTITUDE CHANGE INVALIDATES, for a list of
# changed cells (flat indices, World.take_changed_cells). Returns a Dictionary
# of Vector2i chunk -> bitmask of the BAND_ROWS-row bands that must rebuild.
#
# Cell (quad) c is drawn from its corners c and c+1, and a corner k reads the
# altitudes k-1..k+1 on each axis — the normal central-differences them, the
# shore class reads the 3x3, the light reads k+1, the colour and position read
# k itself (the far-edge bilinear tap at x+1 carries weight 0). So a change at
# e reaches the cells e-2 .. e+1 on each axis, and nothing else. The old
# region marking in Main._mark_dirty covered e-r-1 .. e+r+1, one cell short on
# the low side: an edit two cells into a chunk left its neighbour's edge normal
# and shore class stale. test_terrain_dirty_cells rebuilds only what this
# returns after random edits and holds the result equal to a full rebuild, at
# band granularity.
#
# A 4-cell span crosses at most one chunk boundary, so each changed cell names
# at most four chunks. The sphere's mesh stops at row SIZE-2 and does not wrap
# in y, so its rows clamp exactly as Main._mark_dirty clamped them (the sphere
# rebuilds whole chunks, so its masks are only ever read as "non-zero").
static func chunks_for_cells(cells: PackedInt32Array) -> Dictionary:
	var out := {}
	var size: int = PopWorld.SIZE
	var c: int = CHUNK
	var last: int = CHUNKS - 1
	for i in cells:
		@warning_ignore("integer_division")
		var y: int = i / size
		var x: int = i - y * size
		@warning_ignore("integer_division")
		var x0: int = posmod(x - 2, size) / c
		@warning_ignore("integer_division")
		var x1: int = posmod(x + 1, size) / c
		for dy in range(-2, 2):
			var r: int
			var cy: int
			if flat:
				r = posmod(y + dy, size)
				@warning_ignore("integer_division")
				cy = r / c
			else:
				r = clampi(y + dy, 0, size - 2)
				@warning_ignore("integer_division")
				cy = mini(r / c, last)
			@warning_ignore("integer_division")
			var bit: int = 1 << mini((r - cy * c) / BAND_ROWS, BANDS_PER_CHUNK - 1)
			var k0 := Vector2i(x0, cy)
			out[k0] = int(out.get(k0, 0)) | bit
			if x1 != x0:
				var k1 := Vector2i(x1, cy)
				out[k1] = int(out.get(k1, 0)) | bit
	return out


# Repaint exactly the relief texels that can have moved: the 3x3 around every
# cell whose ALTITUDE changed (local relief reads the 3x3 — update_relief_region's
# rule, for a scattered list instead of a square), plus every cell whose BURN
# byte changed (relief_byte hands a burning cell to the fire system, and that
# reads the cell alone). Returns how many texels were written.
static func update_relief_cells(w: PopWorld, img: Image, alt_cells: PackedInt32Array,
		burn_cells := PackedInt32Array()) -> int:
	if img == null:
		return 0
	var size: int = PopWorld.SIZE
	var seen := {}
	for i in alt_cells:
		@warning_ignore("integer_division")
		var y: int = i / size
		var x: int = i - y * size
		for dy in range(-1, 2):
			var wy := posmod(y + dy, size)
			for dx in range(-1, 2):
				seen[wy * size + posmod(x + dx, size)] = true
	for i in burn_cells:
		seen[i] = true
	for k in seen:
		@warning_ignore("integer_division")
		var y: int = k / size
		var x: int = k - y * size
		img.set_pixel(x, y, Color8(cell_relief_at(w, x, y), 0, 0, 255))
	return seen.size()


# One surface from a Mesh.ARRAY_MAX arrays list. Kept apart from the array
# build so the arrays can be produced off the main thread (they touch no
# Object and no RenderingServer) while the mesh itself is made here.
static func mesh_from_arrays(arrays: Array) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	if verts.is_empty():
		return mesh
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


# --- THE FAST FLAT CHUNK BUILD ------------------------------------------------
#
# WHY THIS EXISTS. Every land-moving spell, the sculpt brush and the level-open
# reincarnation flatten rebuild a 16x16 chunk on EVERY tick they move ground,
# and build_region_reference spent ~24-32 ms on one (measured 2026-10-12,
# headless and in-game alike): 4 chunks at the level-open flatten were a ~97 ms
# main-thread stall per tick. The arithmetic was never the cost — GDScript CALL
# OVERHEAD was. The reference evaluates every per-corner value (colour, light,
# shore class, dirt weight) four times per cell, every sub-vertex position four
# times through alt_bilinear, and every attribute bilerp once per TRIANGLE
# corner rather than once per vertex; and each get_alt is three script calls
# (get_alt -> idx -> wrapc x2). About 28,000 get_alt calls per chunk.
#
# THE SAME NUMBERS, BIT FOR BIT. This is not an approximation of the reference
# — it performs the identical float operations on the identical inputs, only
# fewer times, and test_terrain_fast_path holds every one of the five vertex
# arrays equal to build_region_reference's, element by element, across real
# levels, steep cones, both colour paths and the torus seam. What makes the
# sharing legal is a set of exactness arguments, each of which the test would
# catch if it broke:
#   * POSITIONS and UVs are pure functions of the (fx, fy) sub-vertex. With a
#     power-of-two SUBDIV every fx the reference forms — x + sx*step, and
#     (x + sx*step) + step — is exact in a double, so the vertex two
#     neighbouring cells compute for the same point is the same double, and
#     one evaluation per grid point serves every cell that touches it.
#   * PER-CORNER values (colour + light alpha, shore class, dirt weight,
#     smooth normal) are pure functions of the integer corner, given the SAME
#     unwrapped (x, y) the reference passes (the hand-tuned noise path hashes
#     the unwrapped coordinate, so corner 128 is not corner 0). One per corner.
#   * BILERPED attributes are NOT shared across cells. c00.lerp(c10, 1.0) need
#     not equal c10 in float32, and lerping at t = 0 can turn -0.0 into +0.0, so
#     a corner seen from two cells can differ in its last bit. They are shared
#     only WITHIN a cell, where the reference itself evaluates the same (tx, ty)
#     with the same corners: (SUBDIV+1)^2 evaluations per cell instead of
#     6 * SUBDIV^2.
#   * WINDING is still decided per triangle from the positions, as _emit does,
#     so a future projection change cannot silently flip a face.
#
# Flat only. The sphere's _mesh_vert is a radial projection that does not
# reduce to a height lookup, and it is the A/B reference rather than the game,
# so it keeps build_region_reference.
#
# Set false to send every flat chunk through build_region_reference: the A/B
# switch, and how test_terrain_fast_path gets its slow side.
static var fast_flat := true
# The exactness argument above needs every sub-vertex coordinate to be exact in
# a double, which a dyadic step guarantees. Any other SUBDIV falls back.
const FAST_FLAT_EXACT := SUBDIV > 0 and (SUBDIV & (SUBDIV - 1)) == 0


# The altitude window a flat region build reads, copied out of the world once:
# x in [ox-1, ox+n_cols+1], y in [oy-1, oy+n_rows+1], both axes wrapped exactly
# as World.idx wraps them. Row-major, (n_cols + 3) wide. One ring each side
# because the corner normals central-difference and the shore class reads the
# 3x3; the extra column/row on the far side because a corner's light and the
# far edge's bilinear patch read x+1/y+1. Taking a COPY is also what lets the
# array build run on a worker thread while the simulation owns World.
# The same window of the object-shadow nibble (World.light_bias), as bytes, or an
# EMPTY array when the world has none stamped — the fast path then skips the
# lookup and computes exactly what it always did.
static func bias_patch(w: PopWorld, ox: int, oy: int, n_cols: int, n_rows: int) -> PackedByteArray:
	var out := PackedByteArray()
	if w.light_bias.is_empty():
		return out
	var pw := n_cols + 3
	var ph := n_rows + 3
	var size: int = PopWorld.SIZE
	out.resize(pw * ph)
	var k := 0
	for j in range(ph):
		var row: int = posmod(oy - 1 + j, size) * size
		for i in range(pw):
			out[k] = w.light_bias[row + posmod(ox - 1 + i, size)]
			k += 1
	return out


static func flat_patch(w: PopWorld, ox: int, oy: int, n_cols: int, n_rows: int) -> PackedInt32Array:
	var pw := n_cols + 3
	var ph := n_rows + 3
	var size: int = PopWorld.SIZE
	var src: PackedInt32Array = w.alt
	var out := PackedInt32Array()
	out.resize(pw * ph)
	var k := 0
	for j in range(ph):
		var row: int = posmod(oy - 1 + j, size) * size
		for i in range(pw):
			out[k] = src[row + posmod(ox - 1 + i, size)]
			k += 1
	return out


# The five vertex arrays of build_region_reference for a flat region, from an
# altitude window made by flat_patch. Touches no Object, no RenderingServer and
# no mutable static state (only the read-only ramp), so it is safe on a worker.
#
# (pox, poy) is the cell the POSITIONS are local to — the chunk's origin, which
# is (ox, oy) for a whole chunk. A row BAND of a chunk passes its own (ox, oy)
# and the chunk's origin here, so render/ChunkBuilder.gd can build a chunk's
# bands in parallel and append them into exactly the chunk's arrays (the
# reference emits cells row-major, so the bands are contiguous slices).
static func build_region_arrays_flat(pa: PackedInt32Array, ox: int, oy: int,
		n_cols: int, n_rows: int, pox: int, poy: int,
		pb := PackedByteArray()) -> Array:
	var has_bias := pb.size() == pa.size()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	var S: int = SUBDIV
	var n_verts := maxi(n_rows * n_cols * S * S * 6, 0)
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	verts.resize(n_verts)
	norms.resize(n_verts)
	cols.resize(n_verts)
	uvs.resize(n_verts)
	uv2s.resize(n_verts)
	if n_verts == 0:
		arrays[Mesh.ARRAY_VERTEX] = verts
		return arrays

	var pw := n_cols + 3
	var sea: int = PopWorld.SEA_LEVEL
	var step := 1.0 / float(S)
	var up := Vector3.UP

	# --- 1. Per CORNER: what the reference computes as c00/m00/q00 -----------
	# Colour with the engine light in alpha (cell_color_at + cell_light_at),
	# UV2 (cell_mix_at's dirt weight + cell_class_at), and corner_normal's flat
	# closed form — each line the same expression as its reference function.
	var cw := n_cols + 1
	var ch := n_rows + 1
	var ccol := PackedColorArray()
	var cuv2 := PackedVector2Array()
	var cnrm := PackedVector3Array()
	ccol.resize(cw * ch)
	cuv2.resize(cw * ch)
	cnrm.resize(cw * ch)
	var hs := FLAT_HEIGHT_WU / float(PopWorld.MAX_ALT)
	var ci := 0
	for j in range(ch):
		var y := oy + j
		var p := (j + 1) * pw + 1
		for i in range(cw):
			var x := ox + i
			var a := pa[p]
			var c := cell_color_at(a, x, y)
			var gx := pa[p + 1] - a
			var gy := pa[p + pw] - a
			@warning_ignore("integer_division")
			var q := (SUN_XYZ * (1 + gx + gy)) / LIGHT_DIV
			var bias := (pb[p] if has_bias else 0) * 16     # the object-shadow nibble
			c.a = clampi(q + LIGHT_FLAT + bias, 0, 255) / 255.0
			ccol[ci] = c
			var cls := 0.0
			if a > sea:
				cls = 1.0
			elif pa[p - pw - 1] > sea or pa[p - pw] > sea or pa[p - pw + 1] > sea \
					or pa[p - 1] > sea or pa[p + 1] > sea \
					or pa[p + pw - 1] > sea or pa[p + pw] > sea or pa[p + pw + 1] > sea:
				cls = SHORE_CLASS
			cuv2[ci] = Vector2(cell_mix_at(a, x, y).x, cls)
			var dhx := float(pa[p + 1] - pa[p - 1]) * hs
			var dhy := float(pa[p + pw] - pa[p - pw]) * hs
			cnrm[ci] = Vector3(-2.0 * dhx, 4.0, 2.0 * dhy).normalized()
			p += 1
			ci += 1

	# --- 2. Per SUB-VERTEX: _mesh_vert's position and the grid-coordinate UV --
	var gw := n_cols * S + 1
	var gh := n_rows * S + 1
	var gpos := PackedVector3Array()
	var guv := PackedVector2Array()
	gpos.resize(gw * gh)
	guv.resize(gw * gh)
	var fox := float(pox)
	var foy := float(poy)
	var max_alt := float(PopWorld.MAX_ALT)
	var gi := 0
	for v in range(gh):
		@warning_ignore("integer_division")
		var cy: int = v / S
		var fy := float(oy + cy) + float(v - cy * S) * step
		var y0 := int(floor(fy))
		var ty := fy - float(y0)
		var prow := (y0 - oy + 1) * pw - ox + 1
		for u in range(gw):
			@warning_ignore("integer_division")
			var cx: int = u / S
			var fx := float(ox + cx) + float(u - cx * S) * step
			var x0 := int(floor(fx))
			var tx := fx - float(x0)
			var pi := prow + x0
			var a00 := float(pa[pi])
			var a10 := float(pa[pi + 1])
			var a01 := float(pa[pi + pw])
			var a11 := float(pa[pi + pw + 1])
			var h: float = lerp(lerp(a00, a10, tx), lerp(a01, a11, tx), ty) \
				/ max_alt * FLAT_HEIGHT_WU
			gpos[gi] = Vector3(fx - fox, h, -(fy - foy))
			guv[gi] = Vector2(fx, fy)
			gi += 1

	# --- 3. Per CELL: the (S+1)^2 bilerped attributes, then the triangles ----
	var sv := S + 1
	var tv := PackedFloat64Array()
	tv.resize(sv)
	for s in range(sv):
		tv[s] = float(s) * step
	var lcol := PackedColorArray()
	var luv2 := PackedVector2Array()
	var lnrm := PackedVector3Array()
	lcol.resize(sv * sv)
	luv2.resize(sv * sv)
	lnrm.resize(sv * sv)
	var k := 0
	for j in range(n_rows):
		for i in range(n_cols):
			ci = j * cw + i
			var c00 := ccol[ci]
			var c10 := ccol[ci + 1]
			var c01 := ccol[ci + cw]
			var c11 := ccol[ci + cw + 1]
			var m00 := cuv2[ci]
			var m10 := cuv2[ci + 1]
			var m01 := cuv2[ci + cw]
			var m11 := cuv2[ci + cw + 1]
			var q00 := cnrm[ci]
			var q10 := cnrm[ci + 1]
			var q01 := cnrm[ci + cw]
			var q11 := cnrm[ci + cw + 1]
			var li := 0
			for sy in range(sv):
				var ty: float = tv[sy]
				for sx in range(sv):
					var tx: float = tv[sx]
					# _bilerp_col / _bilerp_vec / _bilerp_norm
					var col := c00.lerp(c10, tx).lerp(c01.lerp(c11, tx), ty)
					luv2[li] = m00.lerp(m10, tx).lerp(m01.lerp(m11, tx), ty)
					var nn := q00.lerp(q10, tx).lerp(q01.lerp(q11, tx), ty)
					nn = nn.normalized() if nn.length_squared() > 1e-12 else q00
					# _emit's _shading_normal (outward is +Y on the flat world)
					if nn.length_squared() < 1e-12:
						nn = up
					else:
						var un := nn.normalized()
						nn = un if un.dot(up) > 0.0 else up
					# _emit's _cliff_tint
					var steep := 1.0 - absf(nn.dot(up))
					var cliff := clampf((steep - 0.35) / 0.35, 0.0, 1.0)
					if cliff > 0.0:
						col = col.lerp(C_CLIFF, cliff)
					lcol[li] = col
					lnrm[li] = nn
					li += 1
			var g0 := (j * S) * gw + i * S
			for sy in range(S):
				for sx in range(S):
					var la := sy * sv + sx
					var lb := la + 1
					var lc := la + sv
					var ld := lc + 1
					var ga := g0 + sy * gw + sx
					var gb := ga + 1
					var gc := ga + gw
					var gd := gc + 1
					var pa0 := gpos[ga]
					var pb0 := gpos[gb]
					var pc0 := gpos[gc]
					var pd0 := gpos[gd]
					# Triangle (a, c, b), wound exactly as _emit winds it.
					var g1 := gc
					var l1 := lc
					var g2 := gb
					var l2 := lb
					if (pc0 - pa0).cross(pb0 - pa0).dot(up) > 0.0:
						g1 = gb; l1 = lb; g2 = gc; l2 = lc
					verts[k] = pa0; norms[k] = lnrm[la]; cols[k] = lcol[la]
					uvs[k] = guv[ga]; uv2s[k] = luv2[la]; k += 1
					verts[k] = gpos[g1]; norms[k] = lnrm[l1]; cols[k] = lcol[l1]
					uvs[k] = guv[g1]; uv2s[k] = luv2[l1]; k += 1
					verts[k] = gpos[g2]; norms[k] = lnrm[l2]; cols[k] = lcol[l2]
					uvs[k] = guv[g2]; uv2s[k] = luv2[l2]; k += 1
					# Triangle (b, c, d).
					g1 = gc; l1 = lc; g2 = gd; l2 = ld
					if (pc0 - pb0).cross(pd0 - pb0).dot(up) > 0.0:
						g1 = gd; l1 = ld; g2 = gc; l2 = lc
					verts[k] = pb0; norms[k] = lnrm[lb]; cols[k] = lcol[lb]
					uvs[k] = guv[gb]; uv2s[k] = luv2[lb]; k += 1
					verts[k] = gpos[g1]; norms[k] = lnrm[l1]; cols[k] = lcol[l1]
					uvs[k] = guv[g1]; uv2s[k] = luv2[l1]; k += 1
					verts[k] = gpos[g2]; norms[k] = lnrm[l2]; cols[k] = lcol[l2]
					uvs[k] = guv[g2]; uv2s[k] = luv2[l2]; k += 1
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	return arrays


# THE DEFINITION of a region's mesh: one evaluation per triangle corner, every
# value read straight from World. The sphere builds through it, and the flat
# fast path above is held equal to it element for element by
# test_terrain_fast_path. Change the look HERE first, then make the fast path
# agree — never the other way round.
static func build_region_reference(w: PopWorld, ox: int, oy: int, n_cols: int, n_rows: int) -> ArrayMesh:
	return mesh_from_arrays(build_region_arrays_reference(w, ox, oy, n_cols, n_rows))


static func build_region_arrays_reference(w: PopWorld, ox: int, oy: int,
		n_cols: int, n_rows: int) -> Array:
	# Packed arrays rather than SurfaceTool; see build_chunk for why we also
	# split the work spatially.
	var quads := n_rows * n_cols * SUBDIV * SUBDIV
	var n_verts := quads * 6
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	# UV is GRID COORDINATES in cell units. The terrain shader relies on that:
	# with a repeating 32x32 ground texture, UV in cells lands exactly one tile
	# per cell, which is how the original maps its ground art.
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	verts.resize(n_verts)
	norms.resize(n_verts)
	cols.resize(n_verts)
	uvs.resize(n_verts)
	uv2s.resize(n_verts)

	if quads <= 0:
		var empty := []
		empty.resize(Mesh.ARRAY_MAX)
		empty[Mesh.ARRAY_VERTEX] = PackedVector3Array()
		return empty

	# SMOOTH normals, one per CELL CORNER, computed once and shared by the four
	# cells that meet there — see corner_normal for why the face normal cannot
	# be used. (n_cols+1) x (n_rows+1) entries, so this costs about one extra
	# corner per cell rather than one per triangle.
	var nrm_w := n_cols + 1
	var corner_n := PackedVector3Array()
	corner_n.resize(nrm_w * (n_rows + 1))
	for j in range(n_rows + 1):
		for i in range(nrm_w):
			corner_n[j * nrm_w + i] = corner_normal(w, ox + i, oy + j, ox, oy)

	var step := 1.0 / float(SUBDIV)
	var k := 0
	for y in range(oy, oy + n_rows):
		for x in range(ox, ox + n_cols):
			var c00 := cell_color_at(w.get_alt(x, y), x, y)
			var c10 := cell_color_at(w.get_alt(x + 1, y), x + 1, y)
			var c01 := cell_color_at(w.get_alt(x, y + 1), x, y + 1)
			var c11 := cell_color_at(w.get_alt(x + 1, y + 1), x + 1, y + 1)
			# ALPHA carries the engine's per-cell LIGHT (bigf0's U column), which
			# the terrain shader samples. It rides in the colour array because
			# ARRAY_COLOR is RGBA8 and L is a byte, so it round-trips exactly at
			# the engine's own precision — and _bilerp_col then interpolates it
			# across the quad, which is what the original's span setup does.
			# Nothing reads terrain alpha as opacity: both materials are opaque.
			c00.a = cell_light_at(w, x, y) / 255.0
			c10.a = cell_light_at(w, x + 1, y) / 255.0
			c01.a = cell_light_at(w, x, y + 1) / 255.0
			c11.a = cell_light_at(w, x + 1, y + 1) / 255.0
			var m00 := cell_uv2_at(w, x, y)
			var m10 := cell_uv2_at(w, x + 1, y)
			var m01 := cell_uv2_at(w, x, y + 1)
			var m11 := cell_uv2_at(w, x + 1, y + 1)
			var ni := (y - oy) * nrm_w + (x - ox)
			var q00 := corner_n[ni]
			var q10 := corner_n[ni + 1]
			var q01 := corner_n[ni + nrm_w]
			var q11 := corner_n[ni + nrm_w + 1]
			for sy in range(SUBDIV):
				var fy0 := float(y) + float(sy) * step
				var fy1 := fy0 + step
				var ty0 := float(sy) * step
				var ty1 := ty0 + step
				for sx in range(SUBDIV):
					var fx0 := float(x) + float(sx) * step
					var fx1 := fx0 + step
					var tx0 := float(sx) * step
					var tx1 := tx0 + step
					var a := _mesh_vert(w, fx0, fy0, ox, oy)
					var b := _mesh_vert(w, fx1, fy0, ox, oy)
					var c := _mesh_vert(w, fx0, fy1, ox, oy)
					var d := _mesh_vert(w, fx1, fy1, ox, oy)
					var ca := _bilerp_col(c00, c10, c01, c11, tx0, ty0)
					var cb := _bilerp_col(c00, c10, c01, c11, tx1, ty0)
					var cc := _bilerp_col(c00, c10, c01, c11, tx0, ty1)
					var cd := _bilerp_col(c00, c10, c01, c11, tx1, ty1)
					var ua := Vector2(fx0, fy0)
					var ub := Vector2(fx1, fy0)
					var uc := Vector2(fx0, fy1)
					var ud := Vector2(fx1, fy1)
					var wa := _bilerp_vec(m00, m10, m01, m11, tx0, ty0)
					var wb := _bilerp_vec(m00, m10, m01, m11, tx1, ty0)
					var wc := _bilerp_vec(m00, m10, m01, m11, tx0, ty1)
					var wd := _bilerp_vec(m00, m10, m01, m11, tx1, ty1)
					var na := _bilerp_norm(q00, q10, q01, q11, tx0, ty0)
					var nb := _bilerp_norm(q00, q10, q01, q11, tx1, ty0)
					var nc := _bilerp_norm(q00, q10, q01, q11, tx0, ty1)
					var nd := _bilerp_norm(q00, q10, q01, q11, tx1, ty1)
					k = _emit(verts, norms, cols, uvs, uv2s, k,
							a, c, b, ca, cc, cb, ua, uc, ub, wa, wc, wb,
							na, nc, nb)
					k = _emit(verts, norms, cols, uvs, uv2s, k,
							b, c, d, cb, cc, cd, ub, uc, ud, wb, wc, wd,
							nb, nc, nd)

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	return arrays


# One render vertex. Flat: CHUNK-LOCAL position, height in +Y, grid y toward
# -Z, WITHOUT the curvature drop — that is applied per frame in the terrain
# vertex shader (and could not be baked here: it is focus-relative and the
# focus moves every pan). Sphere: the world-space radial projection.
static func _mesh_vert(w: PopWorld, fx: float, fy: float, ox: int, oy: int) -> Vector3:
	if flat:
		var h := alt_bilinear_raw(w, fx, fy) / float(PopWorld.MAX_ALT) * FLAT_HEIGHT_WU
		return Vector3(fx - float(ox), h, -(fy - float(oy)))
	return cell_pos_f(w, fx, fy)


# THE SMOOTH SURFACE NORMAL at an integer grid corner, central-differenced from
# the height field in whatever space _mesh_vert draws in.
#
# Why this exists rather than a face normal: a triangle's own face normal is
# CONSTANT across the triangle, and the terrain shader keys its steepness on it
# (`steep = 1 - |dot(normal, up)|`, which picks the rock texture and the
# triplanar blend weights). A per-face normal therefore quantises a continuous
# quantity into flat plates, one per triangle — and that is exactly what the
# "layered shelf artefacts at grazing angles" turned out to be (docs/history/BLOCKERS.md,
# opened 2026-08-01, closed 2026-08-18). A grazing view is where it shows,
# because that is where a slope's own plane spreads over the most pixels.
#
# A corner normal is shared by the four cells that meet there, and bilerping it
# across a cell gives a C0-continuous normal field, so nothing downstream can
# facet. Nothing here changes WINDING, which is still decided from the
# positions in _emit.
static func corner_normal(w: PopWorld, x: int, y: int, ox: int, oy: int) -> Vector3:
	if flat:
		# The closed form of the general case below, which on this projection is
		# just a height field: tx = (2, dhx, 0), ty = (0, dhy, -2), so
		# tx x ty = (-2*dhx, 4, 2*dhy). Worth writing out because the general
		# path would resample alt_bilinear sixteen times per corner for a value
		# four get_alt calls already hold — a full 128x128 rebuild runs on
		# every level load. test_terrain_normals checks the two agree.
		var s := FLAT_HEIGHT_WU / float(PopWorld.MAX_ALT)
		var dhx := float(w.get_alt(x + 1, y) - w.get_alt(x - 1, y)) * s
		var dhy := float(w.get_alt(x, y + 1) - w.get_alt(x, y - 1)) * s
		return Vector3(-2.0 * dhx, 4.0, 2.0 * dhy).normalized()
	return corner_normal_generic(w, x, y, ox, oy)


# The definition of corner_normal, written in terms of drawn POSITIONS so it
# holds under either projection. The flat branch above is its closed form; the
# sphere uses this directly. Exposed so a test can compare the two.
static func corner_normal_generic(w: PopWorld, x: int, y: int, ox: int, oy: int) -> Vector3:
	# The sphere's latitude is not periodic — a step past a pole lands on the
	# far side at the same longitude — so clamp and take a one-sided difference
	# on the pole rows. The flat world's y wraps like its x, so it does not.
	var y0 := y - 1
	var y1 := y + 1
	if not flat:
		y0 = maxi(y0, 0)
		y1 = mini(y1, PopWorld.SIZE - 1)
	var p := _mesh_vert(w, float(x), float(y), ox, oy)
	var tx := _mesh_vert(w, float(x + 1), float(y), ox, oy) \
		- _mesh_vert(w, float(x - 1), float(y), ox, oy)
	var ty := _mesh_vert(w, float(x), float(y1), ox, oy) \
		- _mesh_vert(w, float(x), float(y0), ox, oy)
	var outward := Vector3.UP
	if not flat and p.length_squared() > 1e-9:
		outward = p.normalized()
	var n := tx.cross(ty)
	if n.length_squared() < 1e-12:
		return outward
	n = n.normalized()
	return n if n.dot(outward) > 0.0 else -n


# Bilerp of four corner normals, renormalised.
static func _bilerp_norm(n00: Vector3, n10: Vector3, n01: Vector3, n11: Vector3,
		tx: float, ty: float) -> Vector3:
	var n := n00.lerp(n10, tx).lerp(n01.lerp(n11, tx), ty)
	return n.normalized() if n.length_squared() > 1e-12 else n00


# A shading normal that can never point into the ground: heightfield normals
# always face outward, so this only catches degenerate input.
static func _shading_normal(n: Vector3, outward: Vector3) -> Vector3:
	if n.length_squared() < 1e-12:
		return outward
	var u := n.normalized()
	return u if u.dot(outward) > 0.0 else outward


# Write one triangle, correcting winding and keeping every normal outward.
#
# WINDING (not just the normal) decides what CULL_BACK keeps. Godot's front
# face corresponds to the edge cross product pointing INWARD here; with it
# pointing outward, CULL_BACK culled every camera-facing terrain face and you
# saw the far hemisphere's interior, with props floating in front of it.
# Verified against CULL_DISABLED, 2026-07-26; guarded by test_mesh_winding.
#
# Every per-vertex attribute must follow the p1/p2 swap, or the swap silently
# shears the texture and material weights across the triangle — the NORMALS
# included, now that they are per-vertex rather than one face value.
static func _emit(verts: PackedVector3Array, norms: PackedVector3Array,
		cols: PackedColorArray, uvs: PackedVector2Array,
		uv2s: PackedVector2Array, k: int, p0: Vector3, p1: Vector3, p2: Vector3,
		c0: Color, c1: Color, c2: Color, u0: Vector2, u1: Vector2, u2: Vector2,
		w0: Vector2, w1: Vector2, w2: Vector2,
		n0: Vector3, n1: Vector3, n2: Vector3) -> int:
	var centroid := (p0 + p1 + p2) / 3.0
	# The outward direction this triangle must face: radial on the sphere,
	# straight up on the flat world. Winding and normals both key off it.
	var outward := Vector3.UP if flat else centroid.normalized()
	var cross := (p1 - p0).cross(p2 - p0)
	if cross.dot(outward) > 0.0:
		var tp := p1
		p1 = p2
		p2 = tp
		var tc := c1
		c1 = c2
		c2 = tc
		var tu := u1
		u1 = u2
		u2 = tu
		var tw := w1
		w1 = w2
		w2 = tw
		var tn := n1
		n1 = n2
		n2 = tn
		cross = -cross
	n0 = _shading_normal(n0, outward)
	n1 = _shading_normal(n1, outward)
	n2 = _shading_normal(n2, outward)
	# Steep faces blend to cliff-brown; pale colours on near-vertical faces
	# read as translucent haze. PER VERTEX for the same reason the normals are:
	# a per-face steepness plates the ramp path exactly as it plated the
	# textured one.
	c0 = _cliff_tint(c0, n0, outward)
	c1 = _cliff_tint(c1, n1, outward)
	c2 = _cliff_tint(c2, n2, outward)
	verts[k] = p0; norms[k] = n0; cols[k] = c0; uvs[k] = u0; uv2s[k] = w0; k += 1
	verts[k] = p1; norms[k] = n1; cols[k] = c1; uvs[k] = u1; uv2s[k] = w1; k += 1
	verts[k] = p2; norms[k] = n2; cols[k] = c2; uvs[k] = u2; uv2s[k] = w2; k += 1
	return k


static func _cliff_tint(c: Color, n: Vector3, outward: Vector3) -> Color:
	var steep := 1.0 - absf(n.dot(outward))
	var cliff := clampf((steep - 0.35) / 0.35, 0.0, 1.0)
	return c.lerp(C_CLIFF, cliff) if cliff > 0.0 else c


static func _bilerp_col(c00: Color, c10: Color, c01: Color, c11: Color,
		tx: float, ty: float) -> Color:
	return c00.lerp(c10, tx).lerp(c01.lerp(c11, tx), ty)


static func _bilerp_vec(m00: Vector2, m10: Vector2, m01: Vector2, m11: Vector2,
		tx: float, ty: float) -> Vector2:
	return m00.lerp(m10, tx).lerp(m01.lerp(m11, tx), ty)


const C_CLIFF := Color(0.34, 0.27, 0.19)   # solid brown cliff faces, per video
