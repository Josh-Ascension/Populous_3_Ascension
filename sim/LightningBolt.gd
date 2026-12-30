extends RefCounted
#
# THE FORKED BOLT — decoded from D3DPopTB.exe, 2026-08-07.
#
# Lightning's visible strike is not a sprite. It is a POLYLINE the engine
# regenerates from scratch every game turn, and every one of its points is
# arithmetic we can read off the binary. This file is that arithmetic, in
# engine units, with no rendering in it — the same split as SpellShot.gd, so
# the headless suite can pin the shape without a window.
#
# --- THE CHAIN, ADDRESS BY ADDRESS -------------------------------------------
#
# Lightning is spell id 3; its record at `0x5a80d0 + 62*3` carries exactly ONE
# effect id in `+0x28..+0x2c` — byte `0x11` = 17, the rest zero (read off the
# image, not sampled). So the spell's state 2 (`0x4c1ea0`) raises a single
# type-7 subtype-17 effect at the frozen target, and everything below hangs
# off that one thing.
#
#   0x00511ef0  SUBTYPE 17's CREATE (create dispatcher `0x509c10`, jump table
#               `0x50a59c` indexed by subtype-1, entry 16). It samples the
#               terrain under itself (`FUN_0044e940`), writes that into its own
#               z `[+0x41]`, then a 16-bit add of 0x400 to +0x41 — THE APEX IS
#               1024 UNITS (four cells of height) ABOVE THE GROUND IT STANDS ON.
#               It then copies its whole 6-byte position into `[+0x57]`, so at
#               birth the two points are identical, and sets model
#               `[+0x2c] = 0x12` = 18.
#               THAT `[+0x57]` IS A DEFAULT AND IT DOES NOT SURVIVE — see "THE
#               APEX IS NOT ABOVE THE FOOT" below; the spell overwrites it one
#               instruction after the create returns.
#
#   0x00511f70  MODEL 18's PER-TURN. Spawns the white flash (subtype 0x20,
#               anim 41, sprite base 0x551), spawns the GENERATOR (subtype
#               0x1e) at its own position and copies its `[+0x57]` into the
#               generator's `[+0x57]`, damages the people in the struck cell,
#               and then destroys ITSELF (`0x4edcf0` at `0x5121a1`, which every
#               path funnels into). So model 18 lives exactly one turn and
#               there is exactly one generator.
#
#   0x00509e97  SUBTYPE 0x1e's CREATE (table entry 29). Raises sound event
#               0xa2 = 162, clears the turn counter `[+0x6c]`, stores the
#               GLOBAL RNG SEED on the thing (a copy of the global at 0x89d178 ->
#               into +0x72) and sets the byte at +0x76 to 9 — the POINT COUNT.
#
#   0x00511ae0  THE GENERATOR, and the whole reason this file exists. Runs
#               once a game turn (per-turn dispatcher `0x50a750`, model table
#               `0x50afd4`). Builds the 9 points into the thing's own array at
#               `[+0x78]`, then spawns each of the 8 SEGMENTS as its own
#               type-7 subtype-42 effect carrying the segment vector. At
#               `0x511ecc` it destroys itself once its turn counter reaches 3.
#
#   0x00511a60  SUBTYPE 42's CREATE (table entry 41): model `[+0x2c] = 0x27`,
#               `[+0x6c] = 1`.
#   0x0050aabf  MODEL 0x27's PER-TURN: decrement `[+0x6c]`, and at zero call
#               `0x4ef180` — destroy. A SEGMENT LIVES EXACTLY ONE TURN.
#
# That last pair is the mechanism behind the look: the segments are thrown away
# and rebuilt every turn, so the bolt is re-randomised continuously rather than
# animated. Three turns of that is the whole strike (measured in the 1080p
# let's play: the bolt is present for frames 56..71 of a 60 fps capture,
# i.e. 0.27 s, with the shape restated roughly every second frame).
#
# --- THE APEX IS NOT ABOVE THE FOOT, AND THAT IS THE WHOLE SHAPE -------------
#
# Decoded 2026-08-08. The playtester, from play: "Lightning plays an animation, but the
# area that it spreads over is very concentrated, looks more like a single
# strike." It was, and this is why.
#
# Read on its own, subtype 17's create makes `[+0x3d]` and `[+0x57]` the same
# point, so `dx`/`dy` at 0x511c8c are zero, `dist` at 0x511cf1 is zero, `hstep`
# is zero and every point of the strand sits in one vertical column jittered by
# at most 0xc8 = 200 units — about a third of a cell. That reading also makes
# the bearing (0x511cd5), the distance (0x511cf1), the step (0x511d00) and the
# slide (0x511dd2) DEAD CODE, which is the tell that it is wrong.
#
# The spell overwrites `[+0x57]`. State 2's effect loop (`0x4c1ea0`) is:
#
#   0x4c1f66  the spawn position comes from `[spell+0x6c]`...
#   0x4c1f96  ...and the foot from `[spell+0x57]`
#   0x4c1fb6  create the type-7 effect at the spawn position
#   0x4c1fc2  `thing[+0x57] = that foot`   <- AFTER the create, so the create's
#                                             own copy is thrown away
#
# and `create_shot` (0x4c21e0) had already loaded that pair, for spell id 3
# alone (a compare of the spell id with 3 @0x4c22c8 — sim/SpellShot.gd has that tail instruction by
# instruction):
#
#   `[spell+0x57]` = the ORIGINAL target                    (0x4c2360)
#   `[spell+0x6c]` = the target lifted 0x400 and slid 0x600
#                    units back toward the CASTER           (0x4c2396)
#
# So the bolt hangs from a point 1536 units — THREE CELLS — back toward the
# shaman and 1024 units (four cells of height) up, and slants down onto the
# struck cell. `hstep` is 1536/8 = 192 units per point, the strand is spread
# over three cells of ground instead of none, and the taper fans it out at the
# cloud end and pulls it onto the target at the foot. The same slid point is
# where the SHOT stopped (0x4c2382 writes it back over the caller's
# destination), which is why `SpellShot.lightning_aim` already computes it —
# and why the flash sprite, spawned at the effect thing's OWN position, hangs
# up there in the sky rather than on the ground.
#
# --- THE FLASH IS THE CLOUD --------------------------------------------------
#
# The playtester, same report: "it's also missing the cloud at the top that the lightning
# comes out of." Model 18's per-turn spawns effect subtype 32 at `[esi+0x3d]`
# (a pointer to +0x3d taken @0x511f83) — the effect thing's OWN position, i.e. the
# apex, 0x400 above the ground under it. Subtype 32's create (`0x509ed3`) is
# three instructions long (`or dword [esi+0xc], 0x4000; ret`): it does not move
# the thing, so the sprite stays where model 18 put it. The per-turn then
# dresses it with sprite base 0x551 = 1361, anim 41, model 0x24 = 36 and a
# lifetime of 8 turns (0x511f9d..0x511fe0).
#
# render/EffectSprites.gd already has 1361..1368 (80x42, eight frames) and
# docs/history/PROGRESS.md already describes them as "amorphous white PUFFS, not a bolt".
# Both readings are right and they are the same thing: it is a CLOUD, and it
# belongs four cells of height up at the apex. Drawing it on the ground at the
# struck cell — which is what we did — turns the cloud into a ground flash and
# leaves the bolt with nothing to come out of.
#
# --- THE POINTS, INSTRUCTION BY INSTRUCTION ----------------------------------
#
# With `n = byte [thing+0x76]` (9), `apex = [thing+0x3d]`, `foot = [thing+0x57]`
# and `ground = FUN_0044e940(apex.x, apex.y)` (0x511c60):
#
#   0x511c77  zstep = 0x400 / (n - 1)                  ; 1024/8 = 128
#   0x511c8c  dx = foot.x - apex.x, dy = foot.y - apex.y, both wrapped signed
#             by the usual signed wrap (compare with 0x8000, subtract 0x10000; 0x511cb5/0x511cc3)
#   0x511cd5  angle = FUN_00586074(dx, -dy) & 0x7ff    ; the bearing apex->foot
#   0x511cf1  dist  = FUN_004503f0(apex, foot)         ; horizontal distance —
#             0x4503f0 reads only word[0] and word[2] of each point and wraps
#             both with the usual wrap (compare with 0x8000, else 0x10000 - v), so it is the 2D
#             torus distance and NOT the 3D one at 0x450520 that `arrived`
#             uses. With the decoded apex that is 1536 units.
#   0x511d00  hstep = dist / (n - 1)
#   0x511d33  [esp+0x38] = -(0xc8 * zstep)             ; the taper's numerator
#
#   per point i = 0 .. n-1:
#     0x511d37  r_i  = (acc >> 10, truncated toward zero) + 0xc8
#               with acc starting at 0 and `acc += -(0xc8 * zstep)` each pass
#               (0x511e06), so r_i = 0xc8 - (0xc8 * zstep * i >> 10), which for
#               zstep = 0x400/(n-1) is exactly 0xc8 * (1 - i/(n-1)):
#               200, 175, 150, 125, 100, 75, 50, 25, 0.
#     0x511d57  a_i  = rng() & 0x7ff                   ; a fresh random bearing
#     0x511db9  pt[i] = apex.xy
#     0x511dd2  FUN_004e6a70(&pt[i], angle, i * hstep) ; slide along the bearing
#     0x511df8  pt[i].x += (cos_table[a_i] * r_i) >> 16
#     0x511e12  pt[i].y += (sin_table[a_i] * r_i) >> 16
#     0x511e28  pt[i].z  = ground + 0x400 - i * zstep
#
#   0x511e58  pt[0] = the thing's own position, VERBATIM — the jitter on the
#             first point is thrown away, so the strand starts on the exact
#             apex, which is also why the seed stored at `[+0x72]` cannot
#             affect the drawn shape (see SEED_IS_INERT below).
#
# So the bolt is PINNED AT BOTH ENDS — pt[0] on the apex, pt[n-1] on the foot
# because r_{n-1} is exactly zero and the slide has covered the whole distance
# (less the remainder of the integer `hstep = dist idiv (n-1)` and the floor of
# the table step: a few units, never more than n-1 along the bearing)
# — and wanders in between, widest just under the apex. The taper is written in
# terms of `zstep` rather than `n`, which is what makes it land on exactly zero
# at the last point for any point count.
#
# --- THE RNG -----------------------------------------------------------------
#
# Inlined at `0x511d7b` as a chain of address-arithmetic multiplies (`9377 = 0x24a1`) and the same
# generator sim/AIScript.gd already carries:
#
#     seed = ror32(seed * 0x24a1 + 0x24df, 13)
#
# Point 0 runs it on the copy of `[thing+0x72]` held in EDI and never writes it
# back (0x511d57..0x511d77); points 1.. run it on the global at `0x89d178` and
# do (0x511d96 / 0x511daa). Since point 0's jitter is overwritten, the stored
# seed is INERT — an important negative result, because "a thing carrying a
# seed" is what made this look like a deterministic per-strike shape when it is
# in fact re-rolled from the global stream every turn.
#
# The angles index two 2048-entry 16.16 tables, `0x5ddde8` (sine) and
# `0x5de5e8` (the same table a quarter turn on, i.e. cosine) — the pair
# SpellShot.gd already names (EnginePhysics.sin16/cos16, the tables exact).
# `>> 16` is an arithmetic shift, so it floors, as GDScript's `>>` does.

const PopWorld = preload("res://sim/World.gd")
const SpellShot = preload("res://sim/SpellShot.gd")

# --- decoded constants, each with the instruction that sets it ---------------

# A byte store of 9 to +0x76 @0x509ead. Points, so n-1 = 8 segments.
const POINTS := 9

# A 16-bit add of 0x400 to +0x41 @0x511f18. The apex above the struck ground.
# Same 1024 as SpellShot.LIGHTNING_LIFT_UNITS, which is not a coincidence: the
# shot is aimed at the point the bolt then falls from.
const LIFT_UNITS := 0x400

# an add of 0xc8 @0x511d47 — the jitter radius at the apex end, in engine
# units (200 of 512 per cell, so a little over a third of a cell).
const JITTER_UNITS := 0xc8

# A 16-bit compare of +0x6c with 3 @0x511ecc: the generator regenerates on turns
# 1, 2 and 3 and then destroys itself.
const TURNS := 3

# The RNG's own numbers (0x511d7b..0x511d9f), shared with sim/AIScript.gd.
const RNG_MUL := 0x24a1
const RNG_ADD := 0x24df
const RNG_ROT := 13

# The angle tables are 2048 steps round the circle (`and 0x7ff` @0x511db3).
const ANGLE_STEPS := 2048

# Point 0's jitter is overwritten by the exact apex at 0x511e58, and its angle
# is the only consumer of the seed stored at `[thing+0x72]`, so that seed never
# reaches the screen. Kept as a named fact because it is the kind of thing a
# later reader will otherwise "fix".
const SEED_IS_INERT := true


# The engine's RNG, one step. `ror` on a 32-bit register; GDScript ints are 64
# bit, so mask before rotating or the high bits leak back in.
static func rng_next(seed: int) -> int:
	var v := (seed * RNG_MUL + RNG_ADD) & 0xffffffff
	return ((v >> RNG_ROT) | (v << (32 - RNG_ROT))) & 0xffffffff


# The jitter radius at point `i`, exactly as 0x511d37 accumulates it: an
# accumulator stepped by `-(0xc8 * zstep)` and shifted right 10 with the
# `cdq; and edx,0x3ff; add; sar` idiom, which truncates TOWARD ZERO.
static func jitter_radius(i: int, n: int) -> int:
	var zstep := LIFT_UNITS / (n - 1)
	var acc := -(JITTER_UNITS * zstep) * i
	# truncate toward zero, the engine's rounding, then + 0xc8
	var q := -((-acc) >> 10) if acc < 0 else (acc >> 10)
	return q + JITTER_UNITS


# The z of point `i`: `ground + 0x400 - i * zstep` (0x511e16..0x511e28).
static func point_z(ground_z: int, i: int, n: int) -> int:
	return ground_z + LIFT_UNITS - i * (LIFT_UNITS / (n - 1))


# THE POLYLINE. `apex` and `foot` are engine points (x, y, z); the ramp of
# points 1.. is built from `ground_z` and the decoded lift, point 0 is `apex`
# verbatim and the foot's z is never read.
# `seed` is the GAME rng [0x89d178] going in; the state going out is returned
# alongside, and the caller writes it back: every think costs the game stream
# n - 1 draws (points 1.., 0x511d7b..0x511daa). Point 0's draw is on a local
# copy of the thing's +0x72 (0x511d57..0x511d77), never written back and then
# overwritten with the apex, so it is not taken at all here.
# Integer arithmetic throughout, held whole to the exe by the `bolt_polyline`
# oracle (FUN_00511ae0 run in Unicorn).
#
# Returns {"points": Array[Vector3i], "seed": int}.
# `rand`, when valid, is the live game stream (People.rand) and is drawn instead
# of stepping `seed`, so the draws reach --rng-trace like every other.
static func polyline(apex: Vector3i, foot: Vector3i, ground_z: int,
		seed: int, n: int = POINTS, rand := Callable()) -> Dictionary:
	const Phys = preload("res://sim/EnginePhysics.gd")
	const SR = preload("res://sim/SpellRange.gd")
	var pts: Array[Vector3i] = []
	if n < 2:
		return {"points": pts, "seed": seed}
	# 0x511c79: zstep = 0x400 idiv (n-1).
	var zstep := LIFT_UNITS / (n - 1)
	# 0x511c8c..0x511cd5: the bearing of the s16-folded delta apex -> +0x57,
	# FUN_00586074(dx, -dy) & 0x7ff.
	var ang := Phys.bearing(Phys.s16(foot.x - apex.x), Phys.s16(foot.y - apex.y)) & 0x7ff
	# 0x511cf1..0x511d00: FUN_004503f0 (torus distance) idiv (n-1).
	var hstep := SR.distance(apex.x, apex.y, foot.x, foot.y) / (n - 1)
	var s := seed
	for i in range(n):
		var r := jitter_radius(i, n)
		var a := 0
		if i > 0:
			s = int(rand.call()) if rand.is_valid() else rng_next(s)   # 0x511d7b..0x511daa
			a = s & (ANGLE_STEPS - 1)
		# 0x511db9..0x511dd2: the apex slid i*hstep (a word) along the bearing,
		# FUN_004e6a70: x += (SIN16[ang] * w) sar 16, y += (COS16[ang] * w) sar 16,
		# skipped when the word is 0.
		var w := Phys.s16(i * hstep)
		var px := apex.x
		var py := apex.y
		if w != 0:
			px += (Phys.sin16(ang) * w) >> 16
			py += (Phys.cos16(ang) * w) >> 16
		# 0x511dd7..0x511e12: the jitter, COS16 on x and SIN16 on y, `sar 16`.
		px += (Phys.cos16(a) * r) >> 16
		py += (Phys.sin16(a) * r) >> 16
		# 0x511e16..0x511e28: z = ground - i*zstep + 0x400, a word.
		pts.append(Vector3i(px & 0xffff, py & 0xffff, point_z(ground_z, i, n)))
	# 0x511e58: the first point is replaced by the thing's own position, so the
	# strand always starts on the exact apex - its z too, which for the spell's
	# generator is ground + 0x400 and for a level template's clone (row S8,
	# z 0 from the object loader, 0x484efd) is sea level.
	pts[0] = apex
	return {"points": pts, "seed": s}


# The 8 segments the generator hands out, as {from, to} pairs — one type-7
# subtype-42 thing each in the engine (0x511e8f), each carrying `to - from` in
# its `[+0x49]/[+0x4b]/[+0x4d]` velocity slots (0x511e9b..0x511eba).
static func segments(points: Array) -> Array:
	var out: Array = []
	for i in range(points.size() - 1):
		out.append({"from": points[i], "to": points[i + 1]})
	return out


# =============================================================================
# THE RASTERISER, FOUND — and the two fitted constants it retires
# =============================================================================
#
# This file used to say the subtype-42 draw path "could not be found" and hung
# two fitted constants off that gap: a strand multiplier of 8 and a stroke
# colour sampled off the capture. Both are now decoded, and the search that
# found them is worth writing down because the earlier one looked exhaustive.
#
# The draw is NOT reached by a call on the model byte. Every thing in a drawn
# cell goes through `0x0046ec93`, which reads a DRAW-DESCRIPTOR index from
# `[thing+0x3a]`, looks up an 11-byte record at `0x005a6af8 + 11*idx`, and
# dispatches its first byte through one of two jump tables (`0x0046f03c` for
# the near pass, `0x0046f008` for the far one). Subtype 42's create passes
# `0x23` to `FUN_004ee700` (0x511aae), which is what lands in `[+0x3a]`, and
# descriptor 0x23 is `12 00 00 00 00 00 00 f0 00 02 00` — draw mode 0x12 = 18,
# whose slot is `0x0046efc2` -> `FUN_0046fc30`.
#
#   0x46fc30  builds ONE display-list command, 15 bytes, opcode 0x13, linked
#             into the depth bucket array at `0x0075d50c`:
#               +6/+8   the thing's own position `[+0x3d]`, projected
#               +0xa/+0xc  that position PLUS `[+0x49]/[+0x4d]/[+0x4b]` —
#                          the segment vector the generator stored — projected
#                          (0x46fd44 / 0x46fd78 / 0x46fdbd)
#   0x4673b0  the display-list executor: a bounds check against 0x1f and an indexed jump through the table at 0x46c1c4
#             on the opcode byte, so op 0x13 goes to
#   0x46b0f5  which pushes the four coordinates, `0xc8ffffff`, `3`, a flag
#             pointer and `0x42` into `FUN_00516500` — ONE straight line —
#             and then `FUN_00475350(x1, y1, 0x80, 0x64)` for a blob at the
#             segment's first end.
#
# So a segment is exactly one line. There is no multiplier: `[+0x30] = 0xa`
# (0x511aa7) is read by nothing on this path, and "ten, suspiciously close to
# the strand count" was a coincidence. STRANDS is therefore ONE, which is what
# every other step of the chain already said — one effect id in the spell
# record, one model-18 thing that destroys itself after a single turn
# (`0x4edcf0` at 0x5121a1), one generator, one polyline of 8 segments a turn.
#
# WHY THE "EIGHT TO TEN STRANDS" READING SURVIVED SO LONG, and this is the
# lesson: every measurement behind it was taken against a VERTICAL bolt. With
# apex == foot the taper collapses into a 200-unit-wide column, which cannot
# look like the capture no matter how many strands you draw, so the shortfall
# was absorbed into a strand count and then into a whole second algorithm. The
# band-profile numbers that motivated the swap (0.180 / 0.353 / 0.463 / 0.441 /
# 0.393, narrowest at the apex) are not evidence against the taper, because the
# taper's own geometry was wrong when they were compared against it: a bolt
# slanting three cells has its horizontal extent set mostly by the SLANT, and
# the five bands no longer map onto the nine points the way they did. THE
# COMPARISON IS VOID, not failed. Redo it against the slanted taper before
# concluding anything about the shape again.
#
# `0x004bba20` — shot model 5's homing random walk — is therefore NOT what we
# draw any more. It stays in this file, tested, because it is a correct decode
# of a real generator that spawns the same subtype-42 segments (0x4bbc6c) and
# is the obvious thing to try if the taper is ever falsified again. But nothing
# connects it to spell 3 (Lightning's record throws shot subtype 1, not 5), so
# drawing it was always a departure, and it was chosen on a measurement that
# has now lost its premise.
#
# THE FOOT SCATTER stays deleted. This file briefly carried a fitted
# `FOOT_SCATTER_UNITS = 0x80`; the strand's foot is pinned by 0x511e28's
# `r_8 = 0` and there is nothing left to fit.

# The engine draws ONE polyline per turn — see the rasteriser note above. The
# constant survives (and `strike` still takes a count) because a multiplier is
# the first thing anyone will reach for again, and it should be one edit with a
# name on it rather than a rewrite.
const STRANDS := 1

# DECODED from `0x0046b142`: the line is pushed as the ARGB literal
# `0xc8ffffff` — pure white at alpha 200/255 — with `3` as the next argument,
# which is log2 of the drawn QUAD's width: 8 px across in raw screen pixels
# (FUN_00516500 shifts the perpendicular by it). The last two arguments are
# DECODED too (docs/engine/decodes/lightning_forks.md 3): texture `0x992ff0`, a
# procedural 32x32 glow sampled across u 0.2..0.8, and bucket `0x42` = alpha
# test + MODULATEALPHA, so only texels with alpha x 200/255 > 127/255 survive —
# about the middle half of the 8 px, which is why the capture's bright core is
# 2-3 px. The Faithful look draws exactly that (render/LightningForks.gd, the
# same quad path as the forks, fed from Main._draw_bolts); STROKE_PX below only
# sizes the Ascension ribbons. The capture's own mean over the stroke, (202, 206,
# 233), is what white at 78% alpha OVER A BLUE SKY looks like, so the fitted
# lilac this file used to carry was the blend, not the ink.
#
# The falloff across the stroke: the engine's quad is one colour (the glow
# texture and the alpha test shape it, see above), and the Faithful look draws
# it as that textured quad (Settings.lightning_stroke = "flat",
# LightningForks.segments_as_quads). The Ascension look's
# "soft" stroke (OURS, ui/LookRows.gd "Lightning stroke") spreads the same white
# over a soft rim so a 1998 3-pixel line does not alias into a dotted stair at
# 1080p. `CORE_FRACTION` is that look's fraction of the half-width held at full
# alpha — 0.45, because the rim fades to alpha 0, and 18% of a 3 px stroke at
# 78% alpha is not a bolt. A rendering choice with no byte behind it, kept off
# the Faithful path; the colour above has one.
const CORE_COLOUR := Color(1.0, 1.0, 1.0, 200.0 / 255.0)
const EDGE_COLOUR := Color(1.0, 1.0, 1.0, 0.0)
const CORE_FRACTION := 0.45
# `push 3` @0x46b13c, and the capture's median core is 2 px at 1080p.
const STROKE_PX := 3.0


# [core colour, rim colour, fraction of the half-width at the core colour].
# Faithful (soft = false): one colour over the whole stroke, the engine's flat
# hard line. Ascension's soft stroke fades the rim to alpha 0.
static func stroke_profile(soft: bool) -> Array:
	if soft:
		return [CORE_COLOUR, EDGE_COLOUR, CORE_FRACTION]
	return [CORE_COLOUR, CORE_COLOUR, 1.0]


# =============================================================================
# THE SECOND GENERATOR — `0x004bba20`, kept but NO LONGER DRAWN
# =============================================================================
#
# RETRACTED 2026-08-08, see "THE RASTERISER, FOUND" above. This section used to
# argue that the taper is a correct account of `0x00511ae0` but not what
# reaches the screen, on the strength of a five-band horizontal-extent profile
# of the capture (0.180 / 0.353 / 0.463 / 0.441 / 0.393, narrowest at the apex)
# against the taper's monotonic fall. The measurement was carefully made and
# its instrument was validated on synthetic input, and it is still VOID,
# because it was compared against a bolt whose apex sat directly above its
# foot — a geometry the decode now says never existed. A strand slanting three
# cells has a horizontal extent dominated by the slant, so the bands no longer
# mean what they meant when the two profiles were put side by side.
#
# The walk stays because it is a correct decode of a real generator that emits
# the same type-7 subtype-42 segments (`0x4bbc6c`), and because if the slanted
# taper is ever falsified against footage it is the first thing to try. It is
# not what `strike` calls.
#
#   0x4bba32  on phase 0 the walk starts at the shot's start point `[+0x70]`
#   0x4bba88  the delta to the destination `[+0x76]/[+0x78]/[+0x7a]`, wrapped
#   0x4bbb01  yaw   = atan2(dx, -dy)                        & 0x7ff
#   0x4bbb13  pitch = atan2(max(|dx|,|dy|), -2dz)           & 0x7ff
#   0x4bbb50  yaw   += (rng & 0xff) - 0x80
#   0x4bbb8c  pitch += (rng & 0xff) - 0x80   ; +-128 of 2048 = +-22.5 degrees
#   0x4bbbae  step  = dist3(pos, dest) / (substeps - i)     ; RE-HOMED each step
#   0x4bbbdc  FUN_004e6ac0(&pt, yaw, pitch, step)
#   0x4bbbfe  the ground clamp: if pt.z < ground + 0x100, lift it to
#             ground + 0x100 + (rng & 0xff)
#   0x4bba7f  on the LAST step (substeps - i == 1) the point is replaced by the
#             destination exactly (0x4bbc4c), so the walk is PINNED AT BOTH ENDS
#
# Pinned at both ends with a fresh +-22.5 degrees every step is a narrow start,
# a mid-bulge and a partial pull-in at the finish.
#
# WHY IT IS NOT LIGHTNING'S: Lightning's record throws shot subtype 1 from a
# shaman (`+0x27`, sim/SpellShot.gd has the whole column), and subtype 1 is
# model 1, whose per-turn is `0x4baf00` — the straight 20-spark chain we draw
# flying UP to the cloud. Model 5 is `0x4bacf7`/`0x4bad64`, and NO spell record
# in the table throws subtype 5. Nothing connects spell 3 to this walk; that
# gap was open when the walk was made the default and it never closed.

# a mask of 0xff then a subtract of 0x80 (0x4bbb50, 0x4bbb8c) — the per-step
# angular deviation, in the engine's 2048-step circle, applied to yaw AND
# pitch independently.
const WALK_DEVIATION := 0x80

# an address-arithmetic add of 0x100 (0x4bbbfe): a walking bolt never comes within 0x100
# units of the ground until it arrives.
const WALK_GROUND_CLEARANCE := 0x100

# a 16-bit store of 9 to +0x6a @0x4bacfd — shot subtype 5's create. NINE, the
# same count `0x00509ead` gives the taper generator at `[+0x76]`. The two
# generators were decoded independently and neither borrows from the other, so
# a lightning strand is nine points whichever draws it. That matters because
# the substep count was the last free parameter in the walk, and it turns out
# not to be free: it is a byte in both.
const WALK_POINTS := 9

# --- THE AMPLITUDE GAP, AND WHERE IT WENT ------------------------------------
#
# At its decoded parameters the walk used to render a band profile of
# 0.052 / 0.081 / 0.115 / 0.122 / 0.078 against the capture's
# 0.180 / 0.353 / 0.463 / 0.441 / 0.393 — about 3.5x short — and this file
# recorded that residual as evidence of a missing mechanism rather than
# widening `WALK_DEVIATION` to close it. That discipline was right and the
# missing mechanism has now been found, but it was not in either generator:
# the bolt's two ends are 1536 units apart, and BOTH profiles were measured
# with them on top of each other. A three-cell run is a factor-of-several
# change to any horizontal-extent statistic, which is exactly the size of the
# shortfall. Do not read that as proof — the bands need re-measuring against
# the slanted taper before anything is claimed — but the gap has a candidate
# now, and it is not a constant anyone has to fit.


# One homing-random-walk strand from `apex` to `foot`, `n` points inclusive.
# Transliterates 0x4bba20's inner loop: re-derive the bearing to the
# destination every step, deviate both angles, step `remaining/steps_left`, and
# replace the final point with the destination exactly.
static func walk(apex: Vector3i, foot: Vector3i, ground_z: int, seed: int,
		n: int = WALK_POINTS) -> Dictionary:
	var pts: Array[Vector3i] = [apex]
	var p := apex
	var s := seed
	for i in range(1, n):
		var left := n - i
		if left <= 1:
			break
		var dx := float(SpellShot.delta_u(p.x, foot.x))
		var dy := float(SpellShot.delta_u(p.y, foot.y))
		var dz := float(foot.z - p.z)
		# 0x4bbb01/0x4bbb13: the yaw is a true atan2; the pitch's horizontal
		# reference is the CHEBYSHEV max, and the vertical is DOUBLED — the
		# same pair of quirks SpellShot.advance already carries.
		var yaw := atan2(dx, dy)
		# The engine's pitch reference is the CHEBYSHEV max with the vertical
		# doubled (0x4bbb13). Since the step below advances in true 3D (see
		# the note there), the pitch has to be the true one or the base
		# direction would not point at the target at all.
		var pitch := atan2(sqrt(dx * dx + dy * dy), dz)
		s = rng_next(s)
		yaw += float(int(s & 0xff) - WALK_DEVIATION) * TAU / float(ANGLE_STEPS)
		s = rng_next(s)
		pitch += float(int(s & 0xff) - WALK_DEVIATION) * TAU / float(ANGLE_STEPS)
		# 0x4bbbae: the step is the REMAINING distance over the steps left, so
		# the walk is pulled back on course however far it strayed.
		var step := sqrt(dx * dx + dy * dy + dz * dz) / float(left)
		# ADAPTED, and the one place this is not a transliteration. The engine
		# composes its step through FUN_004e6ac0, which measures speed against
		# sqrt(cheb^2 + 4dz^2) — the vertical is doubled before the angle and
		# halved after (sim/SpellShot.advance carries the same quirk). A
		# steeply falling bolt therefore covers LESS than `step` of real
		# ground per pass, and the engine absorbs that because model 5 runs
		# many sub-steps. We do not know model 5's `[+0x6a]`, and over the nine
		# points the 0x1e chain gives us the shortfall is severe: the strand
		# descends at half rate, never arrives, and the final snap to the
		# target becomes one long straight plunge — which is exactly what the
		# first render of this showed. So the direction below is the deviated
		# unit vector in TRUE 3D. The angles, their deviation, the re-homing
		# and both pinned ends are all still the engine's.
		var sp := sin(pitch)
		var horiz := sp * step
		var nz := p.z + int(round(cos(pitch) * step))
		var nx := p.x + int(round(sin(yaw) * horiz))
		var ny := p.y + int(round(cos(yaw) * horiz))
		# 0x4bbbfe: never closer than 0x100 to the ground before arrival.
		nz = maxi(nz, ground_z + WALK_GROUND_CLEARANCE)
		p = Vector3i(SpellShot.wrap_u(nx), SpellShot.wrap_u(ny), nz)
		pts.append(p)
	# 0x4bbc4c: the last step lands ON the destination.
	pts.append(foot)
	return {"points": pts, "seed": s}


# A whole strike's worth of strands for one turn.
#
# This is `0x00511ae0`'s own polyline, once — `STRANDS` is 1 because the
# rasteriser draws one line per segment and the chain makes one generator (see
# "THE RASTERISER, FOUND"). It used to call `walk` STRANDS = 8 times; both
# halves of that were fitted, and both fits were made against a bolt whose apex
# sat above its foot.
#
# `apex` and `foot` are the two ends the SPELL set: `[spell+0x6c]` (the target
# lifted 0x400 and slid 0x600 back toward the caster) and `[spell+0x57]` (the
# target itself) — `SpellShot.lightning_strike_points` computes the pair.
# Passing the same point twice is not an error, it is the pre-spell default the
# create leaves behind, and it draws the degenerate vertical column.
static func strike(apex: Vector3i, foot: Vector3i, ground_z: int,
		seed: int, strands: int = STRANDS, rand := Callable()) -> Dictionary:
	var out: Array = []
	var s := seed
	for _k in range(strands):
		var pl := polyline(apex, foot, ground_z, s, POINTS, rand)
		s = int(pl.seed)
		out.append(pl.points)
	return {"strands": out, "seed": s}


# OURS (the Hurricane): the strands with their heights stretched so that the top,
# LIFT_UNITS above `ground`, comes to `top` instead. Drawn only; the walk, its
# spread and its draws from the RNG are the decoded ones.
static func stretched(strands: Array, ground: int, top: int) -> Array:
	var k := float(maxi(top - ground, LIFT_UNITS / 4)) / float(LIFT_UNITS)
	var out: Array = []
	for s in strands:
		var pts: Array = []
		for p in s:
			pts.append(Vector3i(p.x, p.y, ground + int(round(float(p.z - ground) * k))))
		out.append(pts)
	return out
