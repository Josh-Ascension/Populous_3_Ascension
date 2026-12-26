# The firewarrior — the scan, the range test, the pick, the volley and the fireball.
#
# D3DPopTB.exe throughout. The range test, the search, the picker and the
# building shot are docs/engine/decodes/firewarrior.md; the volley and the
# fireball are docs/engine/combat.md section 12 as that doc corrects it.
#
#   SCAN      FUN_004d4690 -> FUN_0051e9a0 (for a firewarrior ONLY when his
#             reload `+0xb2` is 0): radius FUN_0051ff60 rounded down to even
#             (Combat.scan_radius), then the SEARCH FUN_0051f470
#             (TargetPick.fw_search) — the brave's row-by-row first hit with the
#             range test applied to every candidate. A hit makes command 0x15.
#   PICK      the command's sub-state 0, FUN_0051d0b0 (TargetPick.fw_gather +
#             pick_fw below): nobody within 0x480 units but the nearest person;
#             else by class — angel, shaman, firewarrior, balloon, boat, foot,
#             building — preferring a target no other firewarrior has claimed.
#   RANGE     FUN_0051f990 (in_range): a SQUARE of half-width r*256 + 0x38 round
#             him, then a 16-step ray that must stay 0x8c above the ground.
#   VOLLEY    sub-state 0x2c: stop, face the target, play the shoot animation
#             (action row 15, SUPER_FIST_ATTACK) and fire TWO shots, FUN_0051fbf0 —
#             thing type 8 subtype 6, one from each hand 0x60 units either side
#             of his facing. ONLY THE SECOND lands (`+0x7c = 1`, 0x4bbe92); the
#             first flies and is deleted without a sound. The reload `+0xb2`
#             is SW_FIRE_RATE (25; compiled 36) or SW_FIRE_RATE_TOWER from a
#             tower, shifted right by BLOODLUST_SW_BLAST_X (3) under Bloodlust
#             (0x51fc8b). Then sub-state 0x28: wait for the shot to land OR six
#             turns, whichever comes FIRST, and the command ENDS — every volley
#             is a fresh choice of target.
#   FLIGHT    FUN_004bbf30, from the turn loop's second list (0x4ec904):
#             0x200 = 512 units a turn, homing on the target's current
#             position (+ his height + 0x10), never below the ground, a smoke
#             puff (effect 7/3) dropped each turn. It lands when within 0x408
#             on every axis and closer than one step (0x4bc06a..0x4bc0b2).
#   LANDING   FUN_00514410. Every ENEMY person in the landing cell takes 100
#             (x BLOODLUST_DAMAGE_X for a Bloodlusted shot) — FUN_00416d70
#             skips the shooter's own tribe, allies and the unowned. If the
#             target itself is there it takes, on top, SW_BLAST_DAMAGE
#             (100; compiled 400 — 400 from a tower) times its type's
#             SW_BLAST_DAMAGE_<t> (person_type +0x28, 8.8): 256 for everyone
#             but the WARRIOR (12, about 5%) and the angel (25). Sound 0xb2.
#   A BUILDING (sub-state 11): the fireball homes on the building's FRONT
#             point and lands on its ANCHOR cell, adding SW_BLAST_DAMAGE (100;
#             400 from a tower; x3 under Bloodlust) to its damage accumulator
#             through FUN_00409200 — the Blast's route — and the Blast's bend
#             mark. No stage changes directly (Buildings._damage_turn).
#
# DEPARTURES, named:
#   * The command's sub-states run in ONE turn here: the pick, the fresh-pick
#     range check and the entry to 0x2c (the first volley) happen on the turn
#     the scan hits. The engine spreads them over its sub-state loop
#     (0x51a2a0 sub-state 0 -> 10/11 -> 0x2c); the order is the engine's, the
#     turns between them are not traced.
#   * The every-4th-turn re-pick over his own cell (0x51a801) is built:
#     _auto_repick. A firewarrior ABOARD a vehicle scans and picks (flagB,
#     p4 bit 0, the angels/shamans/firewarriors-only picker; the airship
#     class is never filled — no vehicle gives it). A PASSENGER's clicked
#     attack (0x13 / 0x1c) runs FUN_0051a2a0's clicked arm aboard too; its
#     walk FUN_004e9d80 is only a route request: a seated passenger stays put
#     and keeps his seat, and a DRIVER's destination steers the vehicle
#     (firewarrior.md 6.5a; Main's combat.walk_pt). (The plan arm
#     FUN_004baab0 is TargetPick.plan_ok, oracle plan_arm; a plan pick, kind 4,
#     runs sub-states 4/5 in sim/AttackStates.gd; the aim override `+0x12 & 8`
#     is the click walk's "door" answer, Combat.command_gate; game mode `& 2`
#     (range 19) is Armageddon's bit, `mode2` below, kept by Main.) FUN_004f1d00, the computer player's "my
#     building is shot" notification (sent: `ai.fire_alert`). The building
#     shot's height `b[+0x1c]` is Atlantis's stored z (Buildings z_off,
#     building_z), 0 for every building the sim holds outside that ride.
#   * KNOCKBACK and RETURN FIRE (combat.md §13, 2026-10-20) are modelled below:
#     the landing's second pass throws everyone it hurt (impulse 0x40, vz +=
#     0x6e; a living warrior or preacher, and a living vehicle rider, get vz =
#     0x24 instead and stay put), and a loaded firewarrior it struck while in
#     a state that can act (FUN_00520610) is marked to fire back; on LANDING
#     from the throw (FUN_004e9160, Tornado's settle hook) he faces the
#     shooter, fires a full volley and stands through the animation (state 36,
#     FUN_004df220, `rf_think` — oracle `return_fire`). Departures: a victim
#     whose return fire fails the landing test stays in the idle state
#     Tornado.launch gave him (the engine leaves him in the state he was thrown
#     in and skips the reset); the engine's "re-think bit" overlap (anyone with
#     the bit set this turn is thrown too) is built - `rethink`, SETTLED in
#     combat.md 22.8. The readers of the flags the shot leaves are DECODED
#     (combat.md 23.1, 23.2) and built: +0x14 & 8 is write-only on a person
#     (its one reader is the vehicle knock), V[+0xa0]'s one reader is the dip
#     (Vehicles.rock), and +0x77 & 2 is `keep_facing` for the re-seat.
#   * FUN_004f1d00 (the computer player's "under fire" latch) is stored, not
#     consumed here: GameAISim.fire_alert. Its consumer, the brain tail at
#     0x461bcc (combat.md 22.7, oracles fire_spot / fire_cover / fw_near: task
#     0x18 is the GUARD job and the alert posts four firewarriors beside the
#     impact), is built in sim/GameAISim.gd as `fire_consume`.

const Person = preload("res://sim/Person.gd")
const Alliances = preload("res://sim/Alliances.gd")
const Angel = preload("res://sim/Angel.gd")
const PopWorld = preload("res://sim/World.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")
const Combat = preload("res://sim/Combat.gd")
const Idle = preload("res://sim/Idle.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const Messages = preload("res://sim/Messages.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const AttackCommand = preload("res://sim/AttackCommand.gd")

const SHOT_SPEED := 0x200
const ARRIVE_WINDOW := 0x408
const HAND_OFFSET := 0x60
const SPLASH := 0x64                     # 100, `push 0x64` at 0x514507
const WAIT_TURNS := 6                    # action 0x28, 0x51b9a4 — at MOST six
const ACTION_SHOOT := 15                 # `push 0xf` at 0x51b980 / 0x51ba1f
const ACT_SHOOT := 0x2c                  # sub-state 0x2c, the shoot animation
const ACT_WAIT := 0x28                   # sub-state 0x28, the wait for the shot
const ACT_RELOAD := 0x2d                 # sub-state 0x2d, picked while still reloading
const RELOAD_WAIT := 0x20                # 0x51bb6f: `mov word [esi+0x70], 0x20`
const GIVE_UP_WINDOW := 0x238            # FUN_00520300 0x5203c3: |goal - pos| < 0x238 per axis, unwrapped
const SOUND_REVEAL := 0x35               # FUN_004da170: the shooter is seen
const SOUND_FIRE := 0xa1                 # each shot's init (0x4bbee8)

# FUN_0051f990 / FUN_00520170
const RANGE_BASE := 11                   # person_type[6][+0x14], [0x5a71a4]
const RANGE_MODE2 := 0x13                # `mov esi, 0x13` at 0x51fa00
const RANGE_TOWER := 4                   # `add esi, 4` after FUN_0040a3f0(p, 4)
const RANGE_WIDE := 2                    # `add esi, 2` — return fire only
const RANGE_PAD := 0x38                  # `add ebp, 0x38` at 0x51fa70
const LOS_CLEARANCE := 0x8c              # `add ecx, 0x8c` at 0x51fbbe
const LOS_STEP := 0x180                  # `mov ebp, 0x180` at 0x51fafc
const LOS_MAX_STEPS := 16                # `cmp [esp+0x14], 0x10` at 0x51fb2c

# The knockback and return fire (combat.md §13).
const STATE_RETURN_FIRE := 36            # 0x24, FUN_004df220
const KNOCK_SPEED := 0x40                # `push 0x40` before FUN_004e93f0 (0x514921)
const KNOCK_UP := 0x6e                   # vz += 110 (0x514935)
const GUARDED_UP := 0x24                 # vz = 36 (0x51493f)
const CMD_FLAG_ACTS := 0x400000          # command-table flags that let state 10 fire back
const STATE_FLAG1_RETURNS := 8           # 0x5a6f7a + 5*state, bit 8
const F0C_SPEED_FRESH := 0x40000000      # the "fresh sub-state" bit
const F0C_TURN := 0x80
const F0C_TURNED_ROUND := 0x8000
const F0C_AIRBORNE := 0x80000
const F10_AIRSHIP_RIDER := 0x2000000
const F10_AIRBORNE := 0x400
const RF_ROW_SHOOT := 15                 # *_SUPER_FIST_ATTACK
const RF_ROW_AIR := 12
const RF_ROW_LAND := 2

var people = null
var world = null
var combat = null
# `[0x89d17c] & 2`, the Armageddon mode bit: the firewarrior's reach is a flat
# 19 half-cells instead of the altitude-scaled radius (0x51f993, 0x5200f0,
# 0x5201ce — armageddon.md §5.3). Main keeps it in step with sim/Armageddon.gd.
var mode2 := false
var constants = null
var shots: Array = []
var events: Array = []
# Filled by Main: (angel person, shooter) -> the angel's retaliation.
var angel_hit: Callable = Callable()
# sim/Angel.gd `knock(p, vx, vy, vz)`: a landing threw an angel (its own physics).
var angel_knock: Callable = Callable()
var vehicles = null                      # sim/Vehicles.gd: a fireball hurts a vehicle (5.2)
var tornado = null                       # sim/Tornado.gd: the thrown-person flight (the knockback)
var ai = null                            # sim/GameAISim.gd: the "under fire" latch (§18)
var _cmd_flags: Dictionary = {}          # command type -> table flags dword
var _next_id := 1
var _fire_rate := 25
var _blast := 100
const SHAMAN_IN_VEHICLE := 128               # SW_BLAST_DAMAGE_SH_IN_V%: a binding row, no constant.dat line
var _blast_tower := 400                  # SW_BLAST_DAMAGE_TOWER, [0x5aa478]
var _bl_shift := 3
var _bl_x := 3
var _mult := {}                          # subtype -> person_type +0x28 (8.8)
var _shoot_len := 1
# ALT_BAND_n_SUPER_INCR as the engine holds them (the loader stores a percentage
# as (pct << 8) / 100, 0x49c45a): the radius's altitude bands.
var _band_8_8: Array = []
var _range_base := RANGE_BASE


func _init(people_ = null, world_ = null, combat_ = null, constants_ = null) -> void:
	people = people_
	world = world_
	combat = combat_
	constants = constants_
	if constants != null:
		_fire_rate = constants.geti("SW_FIRE_RATE", _fire_rate)
		_blast = constants.geti("SW_BLAST_DAMAGE", _blast)
		_blast_tower = constants.geti("SW_BLAST_DAMAGE_TOWER", _blast_tower)
		_bl_shift = constants.geti("BLOODLUST_SW_BLAST_X", _bl_shift)
		_bl_x = constants.geti("BLOODLUST_DAMAGE_X", _bl_x)
	var dflt := [80, 90, 100, 110, 120, 130, 140, 150]
	for b in range(8):
		var pct: int = int(dflt[b])
		var v := (pct << 8) / 100
		if constants != null:
			# The loader's stored 8.8 (flag-1 row), read rather than recomputed.
			var aname := "ALT_BAND_%d_SUPER_INCR" % b
			v = constants.runtime(aname, (constants.geti(aname, pct) << 8) / 100)
		_band_8_8.append(v)
	var f := FileAccess.open("res://gamedata/building_types.json", FileAccess.READ)
	if f != null:
		var d = JSON.parse_string(f.get_as_text())
		for k in d.get("persons", {}):
			var raw := String(d["persons"][k].get("raw", "")).hex_decode()
			if raw.size() >= 0x2a:
				_mult[int(k)] = raw.decode_u16(0x28)
			if int(k) == Person.M_PERSON_SUPER_WARRIOR and raw.size() > 0x14:
				_range_base = raw[0x14]
	if combat != null:
		combat.firewarriors = self
		_shoot_len = maxi(1, combat.anim_len(Person.M_PERSON_SUPER_WARRIOR, ACTION_SHOOT))


func begin_turn() -> void:
	events.clear()


# =============================================================================
# THE RANGE TEST — FUN_0051f990, FUN_00520170. Held to the exe by test_engine_oracle
# (fw_range, fw_tower_range).
# =============================================================================

# The firewarrior's radius in half-cells (0x51f993..0x51fa09): game mode & 2
# gives 19; otherwise ALT_BAND_SUPER[clamp(z / 128, 0, 7)] * person_type[+0x14]
# / 256, +4 on a guard tower, forced odd. `band_8_8` is the table in 8.8.
static func range_radius(z: int, on_tower: bool, mode2: bool, band_8_8: Array,
		base := RANGE_BASE) -> int:
	if mode2:
		return RANGE_MODE2
	z = Phys.s16(z)
	# `cdq ; and edx, 0x7f ; add ; sar 7` — a signed divide by 128.
	var band := clampi((z + (0x7f if z < 0 else 0)) >> 7, 0, 7)
	var r: int = (int(band_8_8[band]) * base) >> 8
	if on_tower:
		r += RANGE_TOWER
	return r | 1


# FUN_0051f990(p, target, wide): can the shooter at (sx, sy, sz) hit the target
# at (tx, ty, tz)? `aim` (ax, ay) is the point the BOX is measured to — the
# target's own position for a person, a building's FRONT point (FUN_00404420), a
# plan's point (FUN_004ba130), or the shooter's own destination `+0x4f` when his
# `+0x12 & 8` is set — while the ray and its length go to the target's own
# position. `ground` is Callable(x, y) -> altitude (FUN_0044e940).
static func in_range(sx: int, sy: int, sz: int, ax: int, ay: int,
		tx: int, ty: int, tz: int, on_tower: bool, wide: bool, mode2: bool,
		ground: Callable, band_8_8: Array, base := RANGE_BASE) -> bool:
	var r := range_radius(sz, on_tower, mode2, band_8_8, base)
	if wide:
		r += RANGE_WIDE
	# `shl 9 ; cdq ; sub ; sar 1`, then `+ 0x38`.
	var half := ((r << 9) >> 1) + RANGE_PAD
	# Plain signed words: NO torus wrap (so the box fails across the seam).
	if absi(Phys.fx(ax) - Phys.fx(sx)) >= half \
			or absi(Phys.fy(ay) - Phys.fy(sy)) >= half:
		return false
	var d := SpellRange.distance(sx, sy, tx, ty)
	var ang := Phys.atan_engine(Phys.s16(tx - sx), -Phys.s16(ty - sy)) & 0x7ff
	var steps := clampi(d / LOS_STEP, 1, LOS_MAX_STEPS)
	var step := d / steps
	var dz := (Phys.s16(tz) - Phys.s16(sz)) / steps       # idiv: truncates toward 0
	var v := Phys.move(0, 0, ang, step)
	var vx := Phys.s16(v.x)
	var vy := Phys.s16(v.y)
	var x := sx & 0xffff
	var y := sy & 0xffff
	var z := Phys.s16(sz)
	for _i in range(steps):
		x = (x + vx) & 0xffff
		y = (y + vy) & 0xffff
		z = Phys.s16(z + dz)
		if z + LOS_CLEARANCE < Phys.s16(int(ground.call(x, y))):
			return false
	return true


# FUN_00520170(p, t): the tower occupant's "attack that thing" (0x1c) range —
# the same radius without `wide`, and a CIRCLE of that many half-cells in the
# 2-per-cell map bytes (FUN_00450590), torus-wrapped, no line of sight.
# TowerOccupant.stays_inside's `in_range` argument is this.
static func tower_in_range(sx: int, sy: int, z: int, tx: int, ty: int,
		on_tower: bool, mode2: bool, band_8_8: Array, base := RANGE_BASE) -> bool:
	var r := range_radius(z, on_tower, mode2, band_8_8, base)
	var a := ((sx >> 8) & 0xfe) | (((sy >> 8) & 0xfe) << 8)
	var b := ((tx >> 8) & 0xfe) | (((ty >> 8) & 0xfe) << 8)
	return Messages.map_dist2(a, b) <= r * r


# =============================================================================
# THE PICKER'S CHOICE — FUN_0051d0b0 0x51d5ed..0x51dc7b. Held to the exe by
# test_engine_oracle (fw_pick, with TargetPick.fw_gather).
# =============================================================================

# `cands` in gather order, each {view, is_building, is_plan, dist, sub, vehicle,
# airship, claimed200000}; returns an index into it, or -1. Sorted stably by
# distance; the first PERSON within 0x480 wins outright (buildings are stepped
# over, no claim test); else per-class lists — 1 angel, 2 shaman, 3 firewarrior,
# 4 airship passenger, 5 boat passenger, 6 on foot, 7 building, 8 plan — pass 0
# takes the first entry WITHOUT the firewarrior claim bit in class order, pass 1
# the first of the first non-empty class. `airborne_only` (p4 bit 0, a
# firewarrior aboard a vehicle) empties classes 4..8.
#
# The same routine serves the ANGEL (FUN_004dac20), with two differences read
# off the chooser: the first pass skips the bit FUN_0051fe40 sets for the
# chooser's type (`typerec[+0] & 0x40` at 0x51d8b1: the firewarrior's 0x386f
# has it -> 0x200000, the angel's 0x1110 has not -> 0x100000, `angel`).
# The shaman class's clear at 0x51d804 (`[esp+0x15] == 0`) is dead code: the
# flag is set to 1 at 0x51d109 before any test, and the angel's
# `cmd[1] & 8` (its `+0x7c` >= 2, 0x4dac3b) only writes 1 over it again
# (0x51d17c) — held by oracle angel_pick, whose role-0 angels take shamans.
static func pick_fw(cands: Array, airborne_only := false, angel := false) -> int:
	return TargetPick.pick_cat(cands, airborne_only, angel)


# The kind FUN_0051d0b0 answers for a pick: 3 a building, 4 a plan, else 2.
static func kind_of(c: Dictionary) -> int:
	if bool(c["is_plan"]):
		return 4
	return 3 if bool(c["is_building"]) else 2


# =============================================================================
# THE LIVE SIDE: range and sight over this sim's dictionaries
# =============================================================================

func _bld():
	return combat.buildings if combat != null else null


func _upos(q: Dictionary) -> Vector2i:
	return Vector2i(int(q.get("px", int(q["gx"]) * 512 + 256)) & 0xffff,
		int(q.get("py", int(q["gy"]) * 512 + 256)) & 0xffff)


# The altitude under an engine point (FUN_0044e940); 0 with no world.
func _ground_u(x: int, y: int) -> int:
	return Phys.ground_at(world, x, y) if world != null else 0


# A person's `+0x41`: the ground under him, plus the tower's marker height for
# its occupant; a flier's own z where this sim keeps one (target_z).
func person_z(q: Dictionary) -> int:
	var u := _upos(q)
	var st := int(q.get("state", 0))
	# A passenger's +0x41 is his SEAT (Vehicles.reseat writes pz).
	if q.has("pz") and (int(q["subtype"]) == Person.M_PERSON_ANGEL or st == 0x18
			or st == 40 or bool(q.get("thrown", false)) or int(q.get("held", 0)) != 0):
		return int(q["pz"])
	return _ground_u(u.x, u.y) + int(q.get("tower_h", 0))


# The building's ANCHOR in engine units (its `+0x3d/+0x3f`).
func building_anchor(b: Dictionary) -> Vector2i:
	return Vector2i((int(b["gx"]) * 512 + 256) & 0xffff, (int(b["gy"]) * 512 + 256) & 0xffff)


# FUN_00404420: the building's FRONT point (SHAPES +4/+5), engine units. Falls
# back to the anchor with no footprint data.
func building_front(b: Dictionary) -> Vector2i:
	var bl = _bld()
	if bl != null:
		var fp = bl.door_point(b, "front_grid")
		if fp != null:
			return Vector2i(int(floor((fp as Vector2).x * 512.0)) & 0xffff,
				int(floor((fp as Vector2).y * 512.0)) & 0xffff)
	return building_anchor(b)


# FUN_0051f990(p, target, 0) over live things. A building is aimed at by its
# FRONT point for the box and its anchor (at the ground there) for the ray.
func in_range_live(p: Dictionary, t: Dictionary, wide := false) -> bool:
	var s := _upos(p)
	var sz := person_z(p)
	var ground := func(x: int, y: int) -> int: return _ground_u(x, y)
	if t.has("health"):
		var u := _upos(t)
		return in_range(s.x, s.y, sz, u.x, u.y, u.x, u.y, person_z(t),
			on_tower(p), wide, mode2, ground, _band_8_8, _range_base)
	var a := building_anchor(t)
	var f := building_front(t)
	return in_range(s.x, s.y, sz, f.x, f.y, a.x, a.y, _ground_u(a.x, a.y),
		on_tower(p), wide, mode2, ground, _band_8_8, _range_base)


# =============================================================================
# THE THINK
# =============================================================================

# 0x51fc64: on a guard tower (FUN_0040a3f0(shooter, 4)) the reload is
# SW_FIRE_RATE_TOWER — whose binding no constant.dat line reaches, so the
# compiled 36 (sim/TowerOccupant.gd).
func reload_for(p: Dictionary) -> int:
	var r := TowerOccupant.fire_rate(on_tower(p), _fire_rate, constants)
	if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		r = r >> _bl_shift
	return r


# Standing on a guard tower: `FUN_0040a3f0(person, 4)`, the building on his
# cell. Only a tower OCCUPANT can be there (Main puts him on the marker).
static func on_tower(p) -> bool:
	return p != null and int(p.get("tower", 0)) != 0


# The landing's "from a tower" test (0x51461d direct hit, 0x514755 building
# arm): FUN_0040a3f0(shooter, 4) — the building on the SHOOTER's cell, read
# through the cell's MARKER flag (`cell[+1] & 2`, 0x40a42e) and `cell[+8] &
# 0x3ff`, if its subtype is 4. No `+0x0c & 0x800000` test: it asks where he
# IS, not whether he is inside. So a firewarrior up a guard tower shoots for
# SW_BLAST_DAMAGE_TOWER (400), and a balloon's firewarrior shoots for the
# ground's SW_BLAST_DAMAGE (100) — unless the balloon happens to hang over a
# guard tower's marker cell, where he too gets 400. DECODED 2026-11-06.
func shoots_from_tower(shooter) -> bool:
	if shooter == null or bool(shooter.get("dead", false)):
		return false
	var bs = _bld()
	if bs == null:
		return on_tower(shooter)
	var u := _upos(shooter)
	var bid: int = bs.marker_building_on_cell((u.x >> 9) & 127, (u.y >> 9) & 127)
	if bid < 0:
		return false
	var b = bs.get_building(bid)
	return b != null and int(b.get("subtype", 0)) == TowerOccupant.BUILDING_TOWER


# The direct-hit damage, 0x51463a..0x514687 (vehicles.md 12.3, held to
# gamedata/oracle/fireball_direct.json): `(mult * blast) / 256`, SIGNED
# (truncating toward zero). `blast` is SW_BLAST_DAMAGE_TOWER when the SHOOTER
# stands on a tower at the moment the shot lands (0x51461d tests shot[+0x88],
# the shooter), else SW_BLAST_DAMAGE. A SHAMAN aboard a vehicle takes instead
# `max_health * SW_BLAST_DAMAGE_SH_IN_V% (128: half)` / 256, tower ignored; the
# Bloodlust multiplier comes after the divide either way.
func direct_damage(target_subtype: int, bloodlust := false, from_tower := false,
		aboard := false, max_health := 0) -> int:
	var prod: int
	if target_subtype == Person.M_PERSON_MEDICINE_MAN and aboard:
		prod = max_health * SHAMAN_IN_VEHICLE
	else:
		prod = int(_mult.get(target_subtype, 256)) * (_blast_tower if from_tower else _blast)
	var dmg := prod >> 8 if prod >= 0 else -((-prod) >> 8)
	if bloodlust:
		dmg *= _bl_x
	return dmg


func splash_damage(bloodlust := false) -> int:
	return _bl_x * 100 if bloodlust else SPLASH


# The damage a landing adds to a BUILDING's accumulator (0x51473f..0x5147c9):
# SW_BLAST_DAMAGE, SW_BLAST_DAMAGE_TOWER from a tower, times
# BLOODLUST_DAMAGE_X under Bloodlust.
func building_damage(bloodlust := false, from_tower := false) -> int:
	var dmg := _blast_tower if from_tower else _blast
	return dmg * _bl_x if bloodlust else dmg


func _alive(t) -> bool:
	return t != null and not bool(t.get("dead", false)) and int(t.get("health", 1)) > 0


# FUN_004d42a0, the top of every person think (0x4d42b1..0x4d42da): the reload
# falls one a turn, and its LAST step waits for a turn where `+0x2e & 3 == 0`
# — the same turns his scan is due — so a reload always ends on a scan turn.
func reload_step(p: Dictionary) -> void:
	var b2 := int(p.get("reload", 0))
	if b2 == 0:
		return
	if b2 == 1:
		if (int(p.get("phase", 0)) & 3) == 0:
			b2 = 0
	else:
		b2 -= 1
	p["reload"] = b2


func _shot_live(sh) -> bool:
	if sh == null:
		return false
	for s in shots:
		if is_same(s, sh):
			return true
	return false


# The command ends: IDLE again, the next scan decides afresh.
func _end_command(p: Dictionary) -> void:
	p["fw_act"] = 0
	p.erase("fw_auto")
	p["fw_target"] = null
	p["fw_bldg"] = -1
	p["fw_shot"] = null
	p["fanim"] = ""
	# A clicked attack outlives the volley: FUN_0051a2a0's end (0x51bd08) puts
	# him back in sub-state 0 with the fresh bit, and for 0x1c the wrapper
	# FUN_0051fce0 carries on while the target lives (0x51fe12: a firewarrior
	# returns 0). His own scan's 0x15 ends here.
	var click = p.get("fw_click")
	if click != null and _alive(click):
		p["fw_target"] = click
		if p.has("fw_acmd"):
			_restart(p["fw_acmd"])


# Sub-state 0 again, fresh (`+0x2d = 0; +0x0c |= 0x40000000`, 0x51bd08).
static func _restart(cmd: Dictionary) -> void:
	cmd["first"] = true
	cmd["picked"] = false
	cmd.erase("s12")


# A clicked attack whose kind-1 melee join found no melee (Combat._engage):
# back to sub-state 0 on the same target.
func restart_clicked(p: Dictionary, t: Dictionary) -> void:
	if not _alive(t):
		return
	var cmd: Dictionary = Combat.clicked_command()
	p["fw_acmd"] = cmd
	p["fw_click"] = t
	p["fw_target"] = t


# The firewarrior's think, called from Combat's scan loop in list order.
# `latch`: FUN_004d4690's head saw `+0x14 & 0x800` (set by a state change out
# of 10 or 25, People.set_state) and cleared it; the scan is then due whatever
# the per-type clock says (0x4d46a7..0x4d46c5, combat.md §29 fix 13).
func person_turn(p: Dictionary, latch := false) -> void:
	reload_step(p)
	if int(p["owner"]) == Person.OWNER_NONE:
		return
	# ABOARD a boat or an airship (+0x9f): the scan gate lets a FIREWARRIOR
	# passenger scan (FUN_004d44e0 `if (+0x9f && sub != 6) return 0`), and his
	# 0x15 picks with p4 = fw && auto && +0x9f (0x51a35e), which keeps only
	# angels, shamans and firewarriors (firewarrior.md 4, `p4 & 1`). He walks
	# nowhere: FUN_00520300 gives up an out-of-range target aboard anything but
	# an airship. A passenger with no live vehicle record runs nothing.
	var aboard := int(p.get("held", 0)) != 0
	if aboard and (vehicles == null or vehicles.get_vehicle(int(p["held"])) == null):
		return
	if int(p.get("fight", 0)) != 0:
		return
	# Sub-states 4/5 on a picked plan run in sim/AttackStates.gd (Combat's
	# states.turn), not here.
	var atk = p.get("atk")
	if atk != null and (int(atk["sub"]) == 4 or int(atk["sub"]) == 5):
		return
	var s := int(p["state"])
	if s == Person.STATE_DEATH or s == Person.STATE_SINK or s == Person.STATE_AREA_DEATH:
		return
	# Every person think (0x4d32fe..0x4d3338, after the physics): a pending
	# return shot whose shooter is gone is cancelled.
	if p.has("rf_pending") and not _shooter_live(p["rf_pending"]):
		p.erase("rf_pending")
	# Under the thrown physics (+0x0c & 0x80000) he flies; control returns on
	# landing (_landed).
	if bool(p.get("thrown", false)):
		return
	if p.has("rf"):
		_rf_turn(p)
		return
	# FUN_0051fce0's head, every call of a clicked attack (0x51fd0f..0x51fd1c):
	# the named thing gone, dead or no longer an enemy ends the command, mid-
	# volley too (a shot already in flight flies on by itself).
	var clk = p.get("fw_click")
	if clk != null and p.has("fw_acmd") and not (_alive(clk) and combat.is_target(p, clk)):
		p["fw_click"] = null
		p.erase("fw_acmd")
		if int(p.get("fw_act", 0)) == ACT_RELOAD or int(p.get("fw_act", 0)) == ACT_WAIT \
				or int(p.get("fw_act", 0)) == ACT_SHOOT:
			_end_command(p)
		p["fw_target"] = null
		events.append({"kind": "attack_done", "person": p})
	if _auto_repick(p):
		return
	var act := int(p.get("fw_act", 0))
	if act == ACT_SHOOT:
		# The shoot animation, then the wait for the shot to land.
		p["fw_t"] = int(p["fw_t"]) - 1
		if int(p["fw_t"]) <= 0:
			p["fw_act"] = ACT_WAIT
			p["fw_t"] = WAIT_TURNS
		return
	if act == ACT_WAIT:
		# 0x51b9e8..0x51b9f4: the command ends when the shot is gone OR six
		# turns have passed — whichever is first (combat.md 12 said "at least").
		p["fw_t"] = int(p["fw_t"]) - 1
		if _shot_live(p.get("fw_shot")) and int(p["fw_t"]) > 0:
			return
		_end_command(p)
		if p.has("fw_acmd") and p.get("fw_click") != null:
			return             # the clicked command's fresh sub-state 0 is NEXT turn's call
	if act == ACT_RELOAD:
		# 0x2d (0x51bb67..0x51bb95): `+0x70 = 0x20` on entry, counted down every
		# call including the entry's; ends at <= 0, or as soon as he is loaded.
		p["fw_t"] = int(p["fw_t"]) - 1
		if int(p["fw_t"]) > 0 and int(p.get("reload", 0)) != 0:
			return
		_end_command(p)
		if p.has("fw_acmd") and p.get("fw_click") != null:
			return
	# ABOARD, a clicked attack (0x13 / 0x1c) runs FUN_0051a2a0's clicked arm as
	# ashore (flagB in FUN_0051e9a0): the pick, the range test from his seat,
	# the volley. Its walk FUN_004e9d80 is only a route request — a seated
	# passenger stays put, a driver's goal steers the vehicle (Main's walk_pt,
	# firewarrior.md 6.5a) — and 0x13 / 0x1c carry the keep-seat flag
	# 0x100000, so the order does not put him down. With none, his own scan.
	if aboard and p.get("attack") == null \
			and not (p.has("fw_acmd") and p.get("fw_click") != null):
		_idle_turn(p, latch)
		return
	# A DIRECTED attack (the player's click on an enemy, Main._order_selection;
	# command 0x15/0x1c) reaches the same handler as his own scan's hit,
	# FUN_0051a2a0, whose head tests `[+0x2b] == 6` (0x51a311) and sends a
	# firewarrior down the shooting arm (sub-states 10/11), never the duel: "he
	# never melees". Left in `attack`, Combat._approach_all walked him onto the
	# target's cell and started a duel with fists. His scan could never have
	# chosen it (usually outside his square), so the clicked person is taken
	# as the target and KEPT across volleys; out of range he walks closer, in
	# range with a reload to run he waits (sub-state 0x2d). The clicked command
	# 0x1c runs sub-state 0 itself (_clicked_fw_turn, firewarrior.md 6.5): the
	# click walk FUN_0051c110, the pick on the fresh turn and one turn in four,
	# the chase, the gate at his own radius, the named thing; and after every
	# volley (or a failed range test, or the 0x2d wait) back to sub-state 0.
	var directed = p.get("attack")
	if directed != null and p.has("acmd") and bool(p["acmd"].get("fw_melee", false)):
		return                 # sub-state 1: Combat walks him into the target's melee
	if directed != null:
		p["attack"] = null
		p.erase("acmd")
		if _alive(directed) and combat.is_target(p, directed):
			p["fw_target"] = directed
			p["fw_click"] = directed
			p["fw_acmd"] = Combat.clicked_command()
			p["fw_act"] = 0
			events.append({"kind": "attack", "person": p, "target": directed})
	var click = p.get("fw_click")
	if click != null and p.has("fw_acmd"):
		_clicked_fw_turn(p, click)
		return
	var t = p.get("fw_target")
	if t != null:
		if not _alive(t) or not combat.is_target(p, t):
			p["fw_target"] = null
			p["fw_click"] = null
		elif not in_range_live(p, t):
			# Sub-state 10's fresh range test (0x51b87b, firewarrior.md 6.4a):
			# out of range the command is FINISHED (0x51bd08) - he never
			# chases a target he picked; the next pick (the guard order's
			# square, or his own scan) decides afresh, range-tested.
			p["fw_target"] = null
			return
		elif int(p.get("reload", 0)) == 0:
			_volley(p, t)
			return
		else:
			return
	_idle_turn(p, latch)


# 0x51a7f7..0x51a8d7 for HIS OWN SCAN'S 0x15 (combat.md 15): when the
# sub-state is past the pick (10/11 and the volley's 0x2c/0x28/0x2d — not 0, 7
# or 12) and `(+0x2e & 3) == 0`, a fresh `{0x15, own half-cell & 0xfefe,
# rx = ry = 0, flags 0}` goes through FUN_0051c3c0 with p4 0: the firewarrior
# picker over HIS OWN CELL only, every candidate range-tested, no building
# (flags 0, not 0x13). A hit OVERWRITES the target `+0x89` and the sub-state
# (10, fresh) and runs FUN_00520300, and the dispatch that follows runs
# sub-state 10's fresh turn on it at once — cutting a shoot animation or the
# wait for the last shot short: in range and loaded he fires again (0x2c),
# loaded or not the 0x2d reload wait, out of range the command ends. A clicked
# 0x1c and a guard order never re-pick this way. True = it took the turn.
func _auto_repick(p: Dictionary) -> bool:
	if not bool(p.get("fw_auto", false)) or p.get("fw_click") != null:
		return false
	var act := int(p.get("fw_act", 0))
	if act != ACT_SHOOT and act != ACT_WAIT and act != ACT_RELOAD:
		return false
	if (int(p.get("phase", 0)) & 3) != 0:
		return false
	var me: Dictionary = combat.view_person(p)
	var sc = combat.live_scene(p, func(v: Dictionary) -> bool:
		return in_range_live(p, v["ref"]))
	var cands := TargetPick.fw_gather(me, 0, false, sc)   # centred on his own position's cell
	var i := pick_fw(cands, false)
	if i < 0:
		return false
	var c: Dictionary = cands[i]
	var v: Dictionary = c["view"]
	TargetPick.claim_fw(v)
	combat.store_claim(v)
	var ref: Dictionary = v["ref"]
	if bool(c["is_building"]) or bool(c["is_plan"]):
		return false                       # flags 0: the building arm is shut
	p["fw_bldg"] = -1
	p["fw_target"] = ref
	p["fw_shot"] = null
	events.append({"kind": "attack", "person": p, "target": ref})
	# FUN_00520300, then sub-state 10's fresh turn in the same call.
	var u := _upos(p)
	var tv := _upos(ref)
	face_to(p, Phys.bearing(Phys.s16(tv.x - u.x), Phys.s16(tv.y - u.y)))   # 0x520377
	if not in_range_live(p, ref):
		_end_command(p)
		return true
	events.append({"kind": "halt", "person": p})
	if int(p.get("reload", 0)) == 0:
		_volley(p, ref)
		return true
	p["fw_act"] = ACT_RELOAD
	p["fw_t"] = RELOAD_WAIT - 1
	return true


# A FIREWARRIOR'S PICK INSIDE AN ATTACK MACHINE (combat.md 32, DECODED):
# FUN_0051c3c0 sends subtype 6 to FUN_0051d0b0 for every command but 0x1c
# (0x51c3dc..0x51c3ec), so the re-picks of a machine he runs (the plan walk of
# sub-states 4/5, sim/AttackStates.gd: its sub-state 0 and its every-fourth-
# turn own-cell re-pick 0x51a801) are HIS picker's, range-tested in the
# gather, claimed with his bit (FUN_0051fe40). Returns {kind, view} as
# Combat.unit_pick does (kind 2 a person, 3 a building, 4 a plan).
func machine_pick(p: Dictionary, cmd: Dictionary, centre: Vector2i, p4 := false) -> Dictionary:
	var me: Dictionary = combat.view_person(p)
	var sc = combat.live_scene(p, func(v: Dictionary) -> bool:
		return in_range_live(p, v["ref"]))
	var bpass := int(cmd["type"]) == 0x13 or (int(cmd.get("flags", 0)) & 2) != 0
	var cands := TargetPick.fw_gather(me, int(cmd["rx"]), bpass, sc, centre)
	var i := pick_fw(cands, p4)
	if i < 0:
		return {"kind": 0, "view": null}
	var c: Dictionary = cands[i]
	var v: Dictionary = c["view"]
	TargetPick.claim_fw(v)
	return {"kind": kind_of(c), "view": v}


# ...and what that pick becomes: SUB[2] = 10 and SUB[3] = 11 for a firewarrior
# (0x51a62d..0x51a64d), never 2 or 3 — so he never closes in, never walks to
# a door and never makes a duel (no mode-2 duel from sub-state 6). FUN_00520300
# faces the target, then sub-state 10/11's fresh turn runs in the same call:
# out of range drops the command (0x51b87b); loaded fires (0x2c), else waits
# out the reload (0x2d). His command is then his own scan's 0x15, ended by the
# volley like any other (`fw_auto`). The machine has already been ended.
func take_machine_pick(p: Dictionary, ref: Dictionary, building: bool) -> void:
	p["fw_auto"] = true
	p["fw_shot"] = null
	var u := _upos(p)
	var tv: Vector2i
	if building:
		p["fw_bldg"] = int(ref["id"])
		p["fw_target"] = null
		tv = building_anchor(_bld().get_building(int(ref["id"])))
		events.append({"kind": "attack_building", "person": p, "building": int(ref["id"])})
	else:
		p["fw_bldg"] = -1
		p["fw_target"] = ref
		tv = _upos(ref)
		events.append({"kind": "attack", "person": p, "target": ref})
	face_to(p, Phys.bearing(Phys.s16(tv.x - u.x), Phys.s16(tv.y - u.y)))   # 0x520377
	if not in_range_live(p, ref):
		_end_command(p)
		return
	events.append({"kind": "halt", "person": p})
	if int(p.get("reload", 0)) == 0:
		if building:
			_volley(p, null, int(ref["id"]))
		else:
			_volley(p, ref)
		return
	p["fw_act"] = ACT_RELOAD
	p["fw_t"] = RELOAD_WAIT - 1


# THE CLICKED ATTACK 0x1c, sub-state 0 to the volley (firewarrior.md 6.5):
# FUN_0051a2a0 run for a firewarrior with `clicked` set, under FUN_0051fce0.
#   fresh call: FUN_0051c110's walk (the target's point, or his building's
#     door), and — the gate still shut — one speed roll (0x51a3f5..);
#   the pick on the fresh call and when `+0x2e & 3 == 0`: the chase
#     FUN_0051bf10 (1 ends, 2 waits in sub-state 12), then the gate
#     FUN_00438af0 at HIS radius, then FUN_0051c3c0's 0x1c arm: the named
#     person (kind 2) — or his melee if he is in one (kind 1, sub-state 1,
#     the join: handed to Combat);
#   kind 2: FUN_00520300 (face; in range: stop; out of range: give up within
#     0x238 of the walk goal or aboard a boat, else a speed roll) and sub-state
#     10's fresh turn in the same call (out of range: finished; loaded: 0x2c,
#     the volley; else 0x2d, the reload wait);
#   finished, or at the end of 0x28 / 0x2d: sub-state 0 fresh again
#     (0x51bd08) and, the target alive, FUN_0051fce0 keeps the command
#     (0x51fe12: a firewarrior's always does).
func _clicked_fw_turn(p: Dictionary, t: Dictionary) -> void:
	var cmd: Dictionary = p["fw_acmd"]
	if cmd.has("s12"):
		combat._sub12_turn(p, t, cmd)
		return
	var fresh := bool(cmd.get("first", true))
	var opened: bool = combat._clicked_turn(p, t, cmd, "fw_acmd")
	if not p.has("fw_acmd"):
		# The chase gave up (FUN_0051bf10 answered 1).
		p["fw_click"] = null
		p["fw_target"] = null
		return
	if fresh and not opened and not cmd.has("s12") \
			and not combat.command_gate(p, cmd, t):
		_roll_speed(p)                     # 0x51a3f5: the gate shut, a walking speed
	if not opened:
		return
	# FUN_0051c3c0, the 0x1c arm (0x51c41d..0x51c4ab): in a melee -> kind 1.
	var f = combat.fight_of(t)
	if f != null and String(f["kind"]) == "melee":
		cmd["fw_melee"] = true
		cmd["picked"] = true
		p["acmd"] = cmd
		p["attack"] = t
		p.erase("fw_acmd")
		p["fw_click"] = null
		p["fw_target"] = null
		return
	p["fw_target"] = t
	# FUN_00520300: face him, then the range test.
	var u := _upos(p)
	var tv := _upos(t)
	face_to(p, Phys.bearing(Phys.s16(tv.x - u.x), Phys.s16(tv.y - u.y)))   # 0x520377
	if not in_range_live(p, t):
		var goal: Vector2i = cmd.get("goal", u)
		var near_goal := absi(Phys.fx(goal.x) - Phys.fx(u.x)) < GIVE_UP_WINDOW \
			and absi(Phys.fy(goal.y) - Phys.fy(u.y)) < GIVE_UP_WINDOW
		var on_boat := int(p.get("held", 0)) != 0 and not _aboard_airship(p)
		if not near_goal and not on_boat:
			_roll_speed(p)                 # FUN_004d4f40 (0x520441)
		# Either answer, and sub-state 10's own fresh test, finish the call:
		# sub-state 0 again next turn, with a fresh walk.
		_restart(cmd)
		return
	events.append({"kind": "halt", "person": p})
	if int(p.get("reload", 0)) == 0:
		_volley(p, t)
		return
	# 0x2d (0x51b892 `mov al, 0x2d`): its entry runs in this same call, and its
	# count-down with it.
	p["fw_act"] = ACT_RELOAD
	p["fw_t"] = RELOAD_WAIT - 1


# FUN_00520300's face (0x520377..0x5203a0) and the volley's: the bearing goes
# to +0x5d (`facing`), to the steer heading +0x57 when he steers by heading
# (`+0x0c & 0x80`, ours `panic_dir`), and to the DRAWN angle +0x26 (`drawn`,
# +0x400 under the drawn flip `+0x0c & 0x8000`). Main draws a person's sprite
# from `drawn`, so writing `facing` alone left a firewarrior drawn along his
# last walk while he shot the other way.
static func face_to(p: Dictionary, a: int) -> void:
	a &= 0x7ff
	var f := int(p.get("flags", 0))
	if (f & Person.FLAG_STEER_HEADING) != 0:
		p["panic_dir"] = a
	p["facing"] = a
	p["drawn"] = (a + 0x400) & 0x7ff if (f & 0x8000) != 0 else a


# The walking-speed roll of FUN_004d4f40 / the sub-state-0 entry: one draw of
# the game RNG (People.roll_entry_speed: MC+4 + rand % max(MC+4 >> 2, 1)).
func _roll_speed(p: Dictionary) -> void:
	if people != null and people.has_method("roll_entry_speed"):
		p["speed"] = int(people.roll_entry_speed(p))


# THE FIREWARRIOR'S WHOLE TURN IN HIS OWN THINK (Main's order,
# Combat.fights_first; combat.md §29 fix 14 for the ordinary scanner). The
# scan hit only queues the 0x15 with the re-think bit; the top of his NEXT
# think consumes the bit and enters state 10 (FUN_004d42a0
# 0x4d42f0..0x4d434f), whose enter FUN_00432260 rolls his walking speed for a
# person holding a command (0x4322bc..0x432302, the draw at 0x4322eb), and
# the executor runs FUN_0051a2a0 in that think: the pick, sub-state 10's fresh
# turn, the volley. Every later step of the command (0x2c, 0x28, 0x2d) and its
# end also fall in his think, so IDLE (which runs after it, Main._person_think)
# takes him the same turn the command ends (10 -> 17 -> 19, its two enter
# draws). fight_whole `fw_brave` turns 1-8.
# Returns true when it ran his turn; an idle firewarrior's scan is the think's
# EPILOGUE (FUN_004d4690), after IDLE, so it stays in Combat._scan_all.
func own_think(p: Dictionary) -> bool:
	if not commanded(p):
		return false
	if p.has("fw_cmd") and int(p.get("fight", 0)) == 0:
		if people != null and people.get("idle") != null and p.has("stand"):
			people.idle.release(p)
		_roll_speed(p)
	person_turn(p, false)
	return true


# A queued 0x15, or a command of his still running (the volley, the shot's
# wait, the reload wait, a clicked or directed attack).
func commanded(p: Dictionary) -> bool:
	return p.has("fw_cmd") or int(p.get("fw_act", 0)) != 0 \
		or p.get("fw_target") != null or int(p.get("fw_bldg", -1)) >= 0 \
		or p.get("fw_click") != null or p.has("fw_acmd") or p.get("attack") != null \
		or p.has("rf")


# The epilogue scan alone, for a firewarrior whose command ended in this
# think (the latch from 10 -> 17 makes it due at once, 0x4d46b3..0x4d46c5).
func epilogue_scan(p: Dictionary, latch: bool) -> void:
	if commanded(p) or bool(p.get("thrown", false)) or int(p.get("fight", 0)) != 0 \
			or int(p["owner"]) == Person.OWNER_NONE:
		return
	_idle_turn(p, latch)


# His own 0x15 (queued last turn) or, idle, the scan.
func _idle_turn(p: Dictionary, latch := false) -> void:
	# THE COMMAND THE LAST SCAN MADE (firewarrior.md §6.4a). The scan hit's
	# 0x15 waits in the special slot with his re-think bit set; the top of his
	# NEXT think consumes the bit and enters his default state 10 (FUN_004d42a0
	# 0x4d42f0..0x4d434f), whose executor runs FUN_0051a2a0: sub-state 0 picks
	# AFRESH over the command's square (FUN_0051d0b0), and in that same call
	# sub-state 10/11's fresh turn tests the range, stops, faces and — loaded —
	# enters 0x2c, whose entry fires. So the volley is one turn after the scan,
	# against whoever the pick finds then.
	if p.has("fw_cmd"):
		var fc: Dictionary = p["fw_cmd"]
		p.erase("fw_cmd")
		_command_turn(p, int(fc["r"]), bool(fc["bpass"]))
		return
	# IDLE. The epilogue scan runs for a firewarrior only when his reload is 0
	# (FUN_004d4690), on the per-type clock.
	if int(p.get("reload", 0)) != 0 or not (latch or combat.scan_due(p)):
		return
	# ...and only through the scan gate FUN_004d44e0 (combat.md 22.3), which
	# refuses anyone whose current command is 0xb: a GUARDING firewarrior never
	# scans; his order picks for him (guard_pick, over the order's square).
	if not combat.scan_gate(combat._gate_view(p)):
		return
	# Armageddon switches that scan off for everyone (`[0x895da4] & 0x2000000`,
	# FUN_004d4690 @0x4d46d8) — the firewarrior's own is inside it; the charged
	# fight through their guard order (FUN_0051d0b0 pick, combat.md §21.8).
	if combat.arma_on() and combat.arma.scan_off:
		return
	var mode := 2 if bool(p.get("ordered", false)) else 1
	var r: int = combat.scan_radius(p, mode)
	if r <= 0:
		return
	r = (r >> 1) << 1                      # FUN_0051e9a0: rounded DOWN to even
	var me: Dictionary = combat.view_person(p)
	var sc = combat.live_scene(p, func(v: Dictionary) -> bool:
		return in_range_live(p, v["ref"]))
	# flagA: his state has flag 8 and he is aboard nothing (FUN_0051e5e0).
	var hit := TargetPick.fw_search(me, r, combat.scan_flag_a(p), false, sc)
	if int(hit["kind"]) == 0:
		return
	# Command 0x15, flags 0x20 (0x22 for a building), run from his next think.
	p["fw_cmd"] = {"r": r, "bpass": int(hit["kind"]) == 3}
	p["rethink"] = true          # FUN_0051e9a0 `or [esi+0xc], 0x10` (0x51ea8d)


# FUN_0051a2a0 for the scan's 0x15, its first call: sub-state 0's pick over the
# square (centred on him; an auto-attacking firewarrior does not walk), then
# sub-state 10 / 11's fresh turn and 0x2c's entry, all in one call (0x51a5e5
# -> 0x51a654 -> the dispatch 0x51a91a -> 0x51b861 -> 0x51ba08).
func _command_turn(p: Dictionary, r: int, bpass: bool) -> void:
	var me: Dictionary = combat.view_person(p)
	var sc = combat.live_scene(p, func(v: Dictionary) -> bool:
		return in_range_live(p, v["ref"]))
	var cands := TargetPick.fw_gather(me, r, bpass, sc)
	# p4 (0x51a35e): an auto attack by a passenger keeps classes 1..3 only.
	var i := pick_fw(cands, int(p.get("held", 0)) != 0)
	if i < 0:
		return
	var c: Dictionary = cands[i]
	var v: Dictionary = c["view"]
	TargetPick.claim_fw(v)
	combat.store_claim(v)
	var ref: Dictionary = v["ref"]
	# A PLAN (kind 4): SUB[4] = 4 for a firewarrior too (0x51a654: only kinds
	# 2 and 3 become 10 / 11), so he walks onto it and stands there 18 turns,
	# which deletes it — the ordinary attacker's sub-states 4/5
	# (sim/AttackStates.gd, combat.md 21.3). No range test: 0x51b87b is
	# sub-state 10's.
	if bool(c["is_plan"]):
		if combat.states != null:
			var pcmd := {"type": 0x15, "flags": 0x22 if bpass else 0x20,
				"hx": (int(p["gx"]) * 2) & 0xfe, "hy": (int(p["gy"]) * 2) & 0xfe,
				"rx": r, "ry": r, "first": false, "auto": true}
			combat.states.begin_plan(p, pcmd, v)
		return
	# The fresh-pick range check (0x51b87b) — passed already, twice.
	if not in_range_live(p, ref):
		return
	p["fw_auto"] = true                    # his own scan's 0x15 is running (0x51a2a0 `auto`)
	if bool(c["is_building"]):
		p["fw_bldg"] = int(ref["id"])
		events.append({"kind": "attack_building", "person": p, "building": int(ref["id"])})
		_volley(p, null, int(ref["id"]))
	else:
		p["fw_target"] = ref
		events.append({"kind": "attack", "person": p, "target": ref})
		_volley(p, ref)


# A guard order's sub-state 0 for a firewarrior (FUN_0051a2a0 -> FUN_0051d0b0,
# combat.md 21.2): the pick over the ORDER's square — centre the order cell
# `cmd[+6]`, `rx` half-cells (7x7 at the forced 6), no buildings (`bpass` =
# `cmd == 0x13 || flags & 2`, both false for 0xb), every candidate range-tested.
# A hit becomes his target and his own think shoots it (reload, volley, the
# wait); the order's attack is done once that volley is over. False = no hit.
func guard_pick(p: Dictionary, cmd: Dictionary) -> bool:
	var centre := Vector2i((int(cmd["hx"]) & 0xfe) >> 1, (int(cmd["hy"]) & 0xfe) >> 1)
	var bpass := int(cmd["type"]) == 0x13 or (int(cmd["flags"]) & 2) != 0
	var me: Dictionary = combat.view_person(p)
	var sc = combat.live_scene(p, func(v: Dictionary) -> bool:
		return in_range_live(p, v["ref"]))
	var cands := TargetPick.fw_gather(me, int(cmd["rx"]), bpass, sc, centre)
	var i := pick_fw(cands, false)
	if i < 0:
		return false
	var c: Dictionary = cands[i]
	var v: Dictionary = c["view"]
	TargetPick.claim_fw(v)
	combat.store_claim(v)
	var ref: Dictionary = v["ref"]
	# A PLAN (kind 4, reachable here when `bpass`): SUB[4] = 4 for a
	# firewarrior as on his own scan (0x51a654, see `person_turn`), the plan
	# walk of sim/AttackStates.gd. Taken as a person target it reached
	# Combat.is_target with a plan's dictionary and raised (level 2025 soak).
	if bool(c["is_plan"]):
		if combat.states != null:
			combat.states.begin_plan(p, cmd, v)
		return true
	if bool(c["is_building"]):
		p["fw_bldg"] = int(ref["id"])
		events.append({"kind": "attack_building", "person": p, "building": int(ref["id"])})
		_volley(p, null, int(ref["id"]))
		return true
	p["fw_target"] = ref
	events.append({"kind": "attack", "person": p, "target": ref})
	return true


# Sub-state 0x2c's entry (0x51ba6f..0x51bb0f) and FUN_0051fbf0. `t` is the
# person shot at, or null with `bldg` the building's id.
func _volley(p: Dictionary, t, bldg := -1) -> void:
	p["fw_act"] = ACT_SHOOT
	# `+0x70` = the animation's length, and the SAME call's tail counts it down
	# once (0x51bb49..0x51bb5a): the shoot lasts L - 1 more turns, and with
	# L = 1 he is in 0x28 at once (its entry runs next turn).
	p["fw_t"] = _shoot_len - 1
	if int(p["fw_t"]) <= 0:
		p["fw_act"] = ACT_WAIT
		p["fw_t"] = WAIT_TURNS
	p["fanim"] = "shoot"
	var u := _upos(p)
	var aim: Vector2i
	if bldg >= 0:
		var b = _bld().get_building(bldg)
		aim = building_anchor(b)
	else:
		aim = _upos(t)
	# The reload stagger: every OTHER firewarrior of his tribe on his own cell,
	# in list order, has its reload cut by k = 0, 1, 2, ... — a byte subtract.
	var k := 0
	if people != null:
		for q in people.at_cell(int(p["gx"]), int(p["gy"])):
			if is_same(q, p) or bool(q.get("dead", false)):
				continue
			if int(q["subtype"]) != Person.M_PERSON_SUPER_WARRIOR \
					or int(q["owner"]) != int(p["owner"]):
				continue
			q["reload"] = (int(q.get("reload", 0)) - k) & 0xff
			k += 1
	# FUN_004da170: an invisible shooter is revealed — the bit cleared, sound
	# 0x35. Firing gives him away.
	if Person.reveal(p):
		events.append({"kind": "sound", "person": p, "event": SOUND_REVEAL})
	# The engine's atan (0x586074 through FUN_00520300's 0x520377), not a
	# float atan2: they differ by one unit on ordinary deltas (fw_brave turn 2).
	var face := Phys.bearing(Phys.s16(aim.x - u.x), Phys.s16(aim.y - u.y))
	face_to(p, face)
	# 0x4bbcf0's tail: the shot starts at the shooter's z plus his height
	# above the ground, +0x1c — the tower's marker for an occupant — + 0x10.
	var gz := _ground(int(p["gx"]), int(p["gy"])) + int(p.get("tower_h", 0))
	if int(p.get("held", 0)) != 0:
		gz = person_z(p)                      # a passenger fires from his seat
	for i in range(2):
		# 0x4bbe26: the side is facing - 0x200 for the first, + 0x200 for the
		# second — and ONLY the second is marked `+0x7c = 1` and lands.
		var side := (face + (-0x200 if i == 0 else 0x200)) & 0x7ff
		var o := _offset(side, HAND_OFFSET)
		var sh := {"id": _next_id, "x": (u.x + o.x) & 0xffff, "y": (u.y + o.y) & 0xffff,
			"z": gz + TowerOccupant.SHOT_LIFT, "owner": int(p["owner"]), "shooter": p, "target": t,
			"bldg": bldg, "lands": i == 1,
			"bloodlust": (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0}
		_next_id += 1
		sh["born"] = int(combat._turn_no) if combat != null else -1
		shots.append(sh)
		events.append({"kind": "shot", "shot": sh})
		if i == 1:
			p["fw_shot"] = sh                # `+0x72`: FUN_0051fbf0 returns the LAST id
	p["reload"] = reload_for(p)
	_rock_vehicle(p)
	events.append({"kind": "sound", "person": p, "event": SOUND_FIRE})


const SpellShot = preload("res://sim/SpellShot.gd")


# FUN_0051fbf0(shooter, 0, &pt) — the same pair of shots with NO target, as the
# victory celebration's flourish fires them (FUN_004e0af0 sub-state 2,
# 0x4e17b7). FUN_004bbcf0 copies the point into the shot's destination
# (+0x76..+0x7a) and marks the SECOND `+0x7c = 2`; FUN_004bbf30 flies both at
# 0x200 a turn like any other, and on arrival the marked one takes the mode-2
# branch (0x4bc4c9): sound 0xb2 and the shot is deleted — FUN_00514410, the
# landing that hurts people, is only on the mode-1 branch. The unmarked one is
# deleted without a sound. So these never damage anyone, and pop ONCE. The
# reload `+0xb2` is set as for a volley (0x51fc8d), and sound 0xa1 is raised by
# each shot's init (0x4bbee8).
func point_shot(p: Dictionary, pt: Vector3i) -> void:
	var u := _upos(p)
	var face := int(p.get("facing", 0)) & 0x7ff
	var gz := _ground(int(p["gx"]), int(p["gy"])) + int(p.get("tower_h", 0))
	for i in range(2):
		var side := (face + (-0x200 if i == 0 else 0x200)) & 0x7ff
		var o := _offset(side, HAND_OFFSET)
		var sh := {"id": _next_id, "x": (u.x + o.x) & 0xffff, "y": (u.y + o.y) & 0xffff,
			"z": gz + TowerOccupant.SHOT_LIFT, "owner": int(p["owner"]), "shooter": p, "target": null,
			"tx": pt.x & 0xffff, "ty": pt.y & 0xffff, "tz": pt.z, "point": true,
			"lands": i == 1, "bldg": -1, "bloodlust": false}
		_next_id += 1
		sh["born"] = int(combat._turn_no) if combat != null else -1
		shots.append(sh)
		events.append({"kind": "shot", "shot": sh})
		events.append({"kind": "sound", "person": p, "event": SOUND_FIRE})
	p["reload"] = reload_for(p)
	_rock_vehicle(p)


# 0x51fcb8 (vehicles.md 13.7): a volley fired from a boat or airship (the
# shooter's `+0x9f`) writes the dip, `V[+0xa0] = 1`, when any shot was made.
func _rock_vehicle(p: Dictionary) -> void:
	if vehicles != null and int(p.get("held", 0)) != 0:
		vehicles.rock(int(p["held"]))


func _ground(gx: int, gy: int) -> int:
	# Altitude to engine height units, the conversion the spell shots use.
	return SpellShot.alt_to_units(int(world.get_alt(gx, gy))) if world != null else 0


# The height a shot homes on, before its +0x10: the target's own z (0x4bc023
# copies x, y AND z from +0x3d, then 0x4bc035 adds its height +0x1c, 0 here).
# This sim keeps a free z only for people off the ground — an angel, someone in
# a whirlwind (0x18) or carried by an angel (40), anyone thrown — and everyone
# else stands on the ground, which is what their z would read.
func target_z(t: Dictionary) -> int:
	var st := int(t.get("state", 0))
	if t.has("pz") and (int(t["subtype"]) == Person.M_PERSON_ANGEL or st == 0x18
			or st == 40 or bool(t.get("thrown", false))):
		return int(t["pz"])
	return _ground(int(t["gx"]), int(t["gy"]))


# A building target's height: the ground at the point + `b[+0x1c]` + 0x10
# (0x4bbfe7..0x4bc035 and 0x4bc482..0x4bc4a4). `+0x1c` is the thing's draw-height
# offset: 0 for every building except one being raised by ATLANTIS_INVOKE, which
# stores the snapshot's z there (`0x4792d7` / `0x47931d`) until the ride clear
# (`0x4f15c5`) zeroes it - `Buildings.set_stored_z` / `clear_stored_z`.
func building_z(b, x: int, y: int) -> int:
	var off := int(b.get("z_off", 0)) if b != null else 0
	return _ground_u(x, y) + off + 0x10


# The flight, FUN_004bbf30, for every shot.
func shots_turn() -> void:
	for sh in shots.duplicate():
		# The shot flies from the turn loop's second-think list [0x890360]
		# (0x4ec8cb), a side list the census rebuilds at the END of the turn
		# (FUN_004ecac0, turn_order.md §2 step 12): a shot made in this turn's
		# main pass is not on it yet and first flies next turn (fight_whole
		# `fw_brave`: fired turn 2, flies turns 3..7). Main's order only
		# (`fights_first`); the staged tests keep their own.
		if combat != null and bool(combat.fights_first) \
				and int(sh.get("born", -1)) == int(combat._turn_no):
			continue
		var t = sh["target"]
		var bid := int(sh.get("bldg", -1))
		if bid >= 0:
			# A type-2 target: the destination is recomputed each turn as the
			# FRONT point, z = the ground there + b[+0x1c] (building_z) + 0x10
			# (0x4bbfe7..0x4bc035).
			var b = _bld().get_building(bid) if _bld() != null else null
			if b == null:
				_remove(sh)
				continue
			var f := building_front(b)
			sh["tx"] = f.x
			sh["ty"] = f.y
			sh["tz"] = building_z(b, f.x, f.y)
		elif _alive(t):
			sh["tx"] = int(t.get("px", int(t["gx"]) * 512 + 256))
			sh["ty"] = int(t.get("py", int(t["gy"]) * 512 + 256))
			sh["tz"] = target_z(t) + 0x10
		elif not sh.has("tx"):
			_remove(sh)
			continue
		var dx := _wrap16(int(sh["tx"]) - int(sh["x"]))
		var dy := _wrap16(int(sh["ty"]) - int(sh["y"]))
		var dz := int(sh["tz"]) - int(sh["z"])
		var arrive := false
		var step := SHOT_SPEED
		if absi(dx) < ARRIVE_WINDOW and absi(dy) < ARRIVE_WINDOW \
				and absi(dz) < ARRIVE_WINDOW:
			var dist := int(sqrt(float(dx * dx + dy * dy + dz * dz)))
			if dist < SHOT_SPEED:
				arrive = true
				step = dist
		var len := sqrt(float(dx * dx + dy * dy + dz * dz))
		if len > 0.0:
			sh["x"] = (int(sh["x"]) + int(round(dx * step / len))) & 0xffff
			sh["y"] = (int(sh["y"]) + int(round(dy * step / len))) & 0xffff
			sh["z"] = int(sh["z"]) + int(round(dz * step / len))
		var gz := _ground((int(sh["x"]) >> 9) & 127, (int(sh["y"]) >> 9) & 127)
		if int(sh["z"]) < gz:
			sh["z"] = gz
		if arrive:
			if bid >= 0:
				# 0x4bc482..0x4bc4a4: the shot is moved to the building's
				# anchor (x, y, z) with z += b[+0x1c] + 0x10 — it lands in the
				# ANCHOR cell, not at the front.
				var a := building_anchor(_bld().get_building(bid))
				sh["x"] = a.x
				sh["y"] = a.y
				sh["z"] = building_z(_bld().get_building(bid), a.x, a.y)
			# Only the shot marked `+0x7c` does anything on arrival; the other
			# is deleted without a sound (0x4bc46f).
			if bool(sh.get("lands", true)):
				_land(sh)
			_remove(sh)


func _remove(sh: Dictionary) -> void:
	var i := -1
	for k in range(shots.size()):
		if is_same(shots[k], sh):
			i = k
	if i >= 0:
		shots.remove_at(i)
	events.append({"kind": "shot_gone", "shot": sh})


func _has_marked(marked: Array, q: Dictionary) -> bool:
	for m in marked:
		if is_same(m, q):
			return true
	return false


# FUN_00514410.
func _land(sh: Dictionary) -> void:
	var gx := (int(sh["x"]) >> 9) & 127
	var gy := (int(sh["y"]) >> 9) & 127
	if bool(sh.get("point", false)):
		# 0x4bc4c9: a mode-2 shot only pops (sound 0xb2), hitting nobody.
		events.append({"kind": "explode", "shot": sh, "gx": gx, "gy": gy,
			"hit": false})
		return
	var owner := int(sh["owner"])
	var bl := bool(sh["bloodlust"])
	var hit_target := false
	# The first pass sets `+0x0c |= 0x10` on every person it hurts (0x514543,
	# the re-think bit borrowed as "hit by this landing"): the second pass
	# (below) throws those and every other carrier of the bit.
	var marked: Array = []
	for q in people.on_map_at(gx, gy):
		if bool(q.get("dead", false)):
			continue
		var qo := int(q["owner"])
		# FUN_00416d70(person, shot) at 0x5144b1: friend, ally or unowned —
		# the row is the SHOOTER's tribe (decodes/alliances.md §4 row 4).
		if qo == owner or qo == Person.OWNER_NONE or owner == Person.OWNER_NONE \
				or Alliances.allied(owner, qo):
			continue
		people.damage(q, splash_damage(bl), owner)
		marked.append(q)
		_alert(q, sh)                    # 0x51453b: FUN_004f1d00 for a computer's victim
		# 0x514547..0x514579: a victim this landing KILLED credits the live
		# shooter (`things[shot+0x88]`) with 0x004f3190(shooter, victim) — the
		# computer player's attack-party damage tally (GameAISim.credit_kill).
		if int(q["health"]) <= 0 and ai != null and _shooter_live(sh["shooter"]):
			ai.credit_kill(sh["shooter"], q)
		if is_same(q, sh["target"]):
			hit_target = true
	# 0x51458a: a vehicle on the landing cell takes 100 at once through
	# FUN_00466f00 (refused for the shooter's own tribe, and by the cheat) -
	# a FLAT 100 even for a Bloodlusted shot (vehicles.md 12.3).
	if vehicles != null:
		for V in vehicles.at_cell(gx, gy):
			vehicles.damage(V, owner, vehicles.FIREBALL_DAMAGE)
	var t = sh["target"]
	var bid := int(sh.get("bldg", -1))
	var bldg = null
	if bid >= 0 and _bld() != null:
		bldg = _bld().get_building(bid)
	# 0x5145ee, after the cell sweep and whether or not the target was hit:
	# FUN_00431ea0(shooter, his tribe, the target's, 3) — a firewarrior BATTLE
	# ALERT at the SHOOTER's position — when both `things[shot+0x8a]` (the
	# target) and `things[shot+0x88]` (the shooter) still resolve. A thing
	# freed here is `dead` (People.remove); a building leaves Buildings.items.
	var shooter0 = sh["shooter"]
	var target_owner := -1
	var target_there := false
	if t != null and not bool(t.get("dead", false)):
		target_there = true
		target_owner = int(t["owner"])
	elif bldg != null:
		target_there = true
		target_owner = int(bldg["owner"])
	if target_there and shooter0 != null and not bool(shooter0.get("dead", false)):
		var su := _upos(shooter0)
		events.append(Combat.battle_alert(su.x, su.y,
			int(shooter0["owner"]), target_owner, Combat.SUB_FIREWARRIOR))
	# 0x51473f..0x5147c9, the building arm: the landing cell must still hold the
	# building (`cell[+8] & 0x3ff == id`). SW_BLAST_DAMAGE (the tower's from a
	# tower), x BLOODLUST_DAMAGE_X, into the damage accumulator through
	# FUN_00409200 — Blast's route — and the Blast's bend mark, set only if
	# unset (Buildings.mark_bend). The computer player's notification (0x4f1d00,
	# GameAISim.fire_alert) is sent below.
	var hit_building := false
	if bldg != null and _bld() != null and int(_bld().building_on_cell(gx, gy)) == bid:
		var shooter_alive: bool = shooter0 != null and not bool(shooter0.get("dead", false))
		var from_tower := shooter_alive and shoots_from_tower(shooter0)
		_bld().blast_hit(bid, building_damage(bl, from_tower),
			owner)
		_bld().mark_bend(bid, Vector2i(gx, gy))
		hit_building = true
		# 0x514797: FUN_004f1d00 for a struck building of a computer player — but
		# NOT for one shot from a guard tower (0x514755..0x514764 jumps past it).
		if ai != null and not from_tower \
				and bool(ai.computer_players.get(int(bldg["owner"]), false)):
			ai.fire_alert(int(bldg["owner"]), false, building_anchor(bldg),
				Vector2i(int(sh["x"]), int(sh["y"])))
	if hit_target and _alive(t):
		var held := int(t.get("held", 0))
		people.damage(t, direct_damage(int(t["subtype"]), bl,
			shoots_from_tower(sh["shooter"]), held != 0, int(t.get("max_health", 0))), owner)
		# 0x514697: ANY person target the direct hit killed is thrown out of
		# his vehicle (FUN_00466c80(T, 1); a no-op on foot).
		if int(t["health"]) <= 0 and held != 0 and vehicles != null:
			vehicles.throw_out(t)
		# 0x5146ea: an angel struck by the shot turns on the shooter
		# (FUN_004de570, sim/Angel.gd `retaliate`).
		var shooter = sh["shooter"]
		if int(t["subtype"]) == Person.M_PERSON_ANGEL and shooter != null \
				and angel_hit.is_valid():
			angel_hit.call(t, shooter)
		_alert(t, sh)                    # 0x5146ce: the struck target again
		# 0x5146e3: a struck FIREWARRIOR turns on his shooter (FUN_00520610).
		if int(t["subtype"]) == Person.M_PERSON_SUPER_WARRIOR and _shooter_live(shooter):
			arm_return_fire(t, shooter)
		# 0x5146f8..0x514732: a target the direct hit KILLED (health word
		# +0x6e <= 0) credits the live shooter through 0x004f3190 — the
		# fireball's SECOND kill-credit site, beside the splash's 0x514579.
		if int(t["health"]) <= 0 and ai != null and _shooter_live(shooter):
			ai.credit_kill(shooter, t)
	# The second pass (0x5147cd..0x514963) tests and clears +0x0c & 0x10 on every
	# thing in the cell and throws whoever has it - the bit the first pass set on
	# the hurt, but ALSO the re-think bit anyone carries (a scan hit, a group
	# order) when the shot lands (combat.md 22.8, SETTLED): an own or allied
	# person who spotted an enemy this turn is thrown with the victims.
	for q in people.on_map_at(gx, gy):
		if bool(q.get("rethink", false)) and not bool(q.get("dead", false)) \
				and not _has_marked(marked, q):
			marked.append(q)
	for q in marked:
		q.erase("rethink")
		if not bool(q.get("dead", false)):
			_knock(q, sh)
	events.append({"kind": "explode", "shot": sh, "gx": gx, "gy": gy,
		"hit": hit_target or hit_building, "building": bid if hit_building else -1})


# =============================================================================
# KNOCKBACK, RETURN FIRE, THE UNDER-FIRE LATCH — combat.md §13, §18
# =============================================================================

func _shooter_live(sh) -> bool:
	return sh != null and not bool(sh.get("dead", false))


# FUN_004f1d00 for a hurt person whose owner is a computer player.
func _alert(q: Dictionary, sh: Dictionary) -> void:
	if ai == null or not bool(ai.computer_players.get(int(q["owner"]), false)):
		return
	ai.fire_alert(int(q["owner"]), int(q["subtype"]) == Person.M_PERSON_MEDICINE_MAN,
		_upos(q), Vector2i(int(sh["x"]), int(sh["y"])))


# 0x5147cd..0x514963 for ONE person the landing hurt (the mark already cleared).
func _knock(q: Dictionary, sh: Dictionary) -> void:
	var knock := true
	var st := int(q["subtype"])
	var alive := int(q["health"]) > 0
	# `person_type[+0x2d] & 2` is on exactly the warrior and the preacher.
	if (st == Person.M_PERSON_WARRIOR or st == Person.M_PERSON_RELIGIOUS) and alive:
		knock = false
	var aboard := int(q.get("held", 0))
	if aboard != 0:
		# V[+0xa0] = 1 (0x514848); its one reader is the dip (vehicles.md 13.7).
		if vehicles != null:
			var V = vehicles.get_vehicle(aboard)
			if V != null:
				V["jolted"] = true
				vehicles.rock(aboard)
		if alive:
			knock = false
	if not knock:
		q["vz"] = GUARDED_UP                      # a STORE; no airborne flag (0x51493f)
		return
	# +0x0c |= 0x2000 | 0x80000, +0x14 |= 8 (write-only on a person, combat.md
	# 23.1): thrown, moved once by
	# the physics' pre-step on his next turn.
	var u := _upos(q)
	var shooter = sh["shooter"]
	var from := Vector2i(int(sh["x"]), int(sh["y"]))
	if shooter != null:
		# The raw slot, not validated: a shooter killed this very turn still
		# stands where he fell.
		from = _upos(shooter)
	var ang := Phys.bearing(Phys.s16(u.x - from.x), Phys.s16(u.y - from.y))   # AWAY from him
	if st == Person.M_PERSON_ANGEL:
		# The pass has no subtype test: an ANGEL is knocked too — the same
		# bits and impulse — but its own physics flies it (+0xc & 0x4000 turns
		# the generic one off), never the thrown-person flight, whose settle
		# re-seats px / py / pz (sim/Angel.gd `knock`, knockback_recovery.md 7).
		var av := Phys.impulse(world, u.x, u.y, KNOCK_SPEED, ang) if world != null else Vector2i.ZERO
		if angel_knock.is_valid():
			angel_knock.call(q, av.x, av.y, KNOCK_UP)
		events.append({"kind": "knock", "person": q, "angel": true})
		return
	if Angel.moves_itself(q):
		# A victim in an angel's claw (state 40): the engine sets his bits and
		# adds the impulse, but nothing flies him until the throw (+0xc & 0x4000
		# while carried); the claw keeps re-seating him. DEPARTURE, named: ours
		# drops the impulse the throw would have added to.
		return
	if not q.has("px"):
		q["px"] = u.x
		q["py"] = u.y
	if not bool(q.get("thrown", false)) or not q.has("pz"):
		q["pz"] = _ground_u(u.x, u.y)
	var v := Phys.impulse(world, u.x, u.y, KNOCK_SPEED, ang) if world != null else Vector2i.ZERO
	q["vx"] = int(q.get("vx", 0)) + v.x
	q["vy"] = int(q.get("vy", 0)) + v.y
	q["vz"] = int(q.get("vz", 0)) + KNOCK_UP
	q["prestep"] = true
	if tornado != null:
		tornado.launch(q, int(sh["owner"]))
	events.append({"kind": "knock", "person": q})


func command_flags(ctype: int) -> int:
	if _cmd_flags.is_empty():
		var f := FileAccess.open("res://gamedata/commands.json", FileAccess.READ)
		if f != null:
			var d = JSON.parse_string(f.get_as_text())
			for c in d.get("commands", []):
				_cmd_flags[int(c["type"])] = int(c.get("flags", 0))
		_cmd_flags[-1] = 0
	return int(_cmd_flags.get(ctype, 0))


# FUN_00520610's condition (combat.md §13.2), pure: alive, in a state whose flag
# byte 1 has 8 (10, 17, 18, 19, 43), state 10 only while its command's table
# flags have 0x400000, and loaded.
static func return_fire_ok(hp: int, state: int, cmd_flags: int, reload: int) -> bool:
	if hp <= 0:
		return false
	if state < 0 or state >= Person.STATE_FLAGS1.size() \
			or (int(Person.STATE_FLAGS1[state]) & STATE_FLAG1_RETURNS) == 0:
		return false
	if state == 10 and (cmd_flags & CMD_FLAG_ACTS) == 0:
		return false
	return reload == 0


# FUN_00520610(target, shooter): mark `+0x14 |= 0x10000` and `+0x72 = shooter`.
func arm_return_fire(t: Dictionary, shooter: Dictionary) -> bool:
	var st := Idle.engine_state(t)
	var cmd_flags := command_flags(Person.command_type(t)) if st == 10 else 0
	if not return_fire_ok(int(t["health"]), st, cmd_flags, int(t.get("reload", 0))):
		return false
	t["rf_pending"] = shooter
	return true


# FUN_004e9160's tail, called by Tornado when a thrown person regains control.
# Returns true when he now stands in state 36.
func landed(p: Dictionary) -> bool:
	var kept := bool(p.get("rf_keep", false))
	p.erase("rf_keep")
	if not p.has("rf_pending"):
		# The bit was cleared in flight (a dead shooter, 0x4d32fe): the ordinary
		# landing tail runs, back to the type's default state (0x4e92c3..0x4e9338)
		# — the reset Tornado.launch held back for him.
		if kept and people != null and int(p["state"]) != Person.idle_state(int(p["subtype"])) \
				and int(p["state"]) != Person.STATE_STUNNED:
			people.set_state(p, Person.idle_state(int(p["subtype"])))
		return false
	var sh = p["rf_pending"]
	p.erase("rf_pending")
	# The WIDE range test (+2 half-cells), loaded, the shooter alive. Anything
	# else RETURNS (0x4e9385 / 0x4e9395 / 0x4e93a2 / 0x4e93a8 `je 0x4e93e4`):
	# no state change, and the default-state reset of the landing tail is
	# SKIPPED, so he stays in the state he was thrown in.
	if not _shooter_live(sh) or int(p.get("reload", 0)) != 0 or not in_range_live(p, sh, true):
		return false
	var spd := 0
	if people != null:
		# FUN_004d2740 (state 36's flags dword is 0x1140, without 0x200):
		# `mc[+4] + rand % max(1, mc[+4] >> 2)`, doubled under Bloodlust — one
		# game-RNG draw. The sub-state 1 think overwrites it with 0.
		var mc := int(Combat.SPEED.get(int(p["subtype"]), 32))
		spd = mc + int(people.rand()) % maxi(1, mc >> 2)
		if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
			spd *= 2
	var e := {"sub": 0, "subtype": int(p["subtype"]), "f0c": 0,
		"f10": F10_AIRSHIP_RIDER if _aboard_airship(p) else 0,
		"veh": int(p.get("held", 0)), "a3a": 0, "a33": 0, "spd": spd, "t70": 0,
		"a57": 0, "a5d": 0, "a26": 0, "a37": 0, "a39": 0, "a77": 0, "shooter": sh}
	p["rf"] = e
	p["rf_from"] = int(p["state"])                # +0x7d
	if people != null:
		people.set_state(p, STATE_RETURN_FIRE)
	return true


func _aboard_airship(p: Dictionary) -> bool:
	if vehicles == null or int(p.get("held", 0)) == 0:
		return false
	var V = vehicles.get_vehicle(int(p["held"]))
	return V != null and int(V.get("sub", 0)) == 2


# FUN_004df220 — person state 36, one think (combat.md §13.4, held to the exe by
# the `return_fire` oracle). `e` carries the engine's fields by name and is
# mutated: sub (+0x2d), subtype (+0x2b), x / y (+0x3d / +0x3f), f0c, f10, veh
# (+0x9f), a3a, a33, spd (+0x5f), t70 (+0x70, a signed 16-bit), a57 / a5d / a26
# (the steer and facing words), a37, a39, a77. `shooter` is null, or {x, y}
# when `things[+0x72]` is live. `anim_of(row, subtype)` is the action table
# word FUN_004d4040 is handed; `step_of(a3a)` the signed byte at
# `0x5a6afb + 11 * a3a`; `frames_of(a33)` VSTART[+0x33].frames. Returns {ret
# (the next state, 0 = stay), anim (-1 = none), volley}.
static func rf_think(e: Dictionary, shooter: Variant, mode2: bool, anim_of: Callable,
		step_of: Callable, frames_of: Callable) -> Dictionary:
	var out := {"ret": 0, "anim": -1, "volley": false}
	var done: int = 0x27 if (mode2 and int(e["subtype"]) == Person.M_PERSON_MEDICINE_MAN) \
		else Person.idle_state(int(e["subtype"]))
	if shooter == null:
		out["ret"] = done
		return out
	match int(e["sub"]):
		0:
			e["a77"] = (int(e["a77"]) | 2) & 0xff
			e["f0c"] = int(e["f0c"]) | F0C_TURN
			var a := Phys.bearing(Phys.s16(int(shooter["x"]) - int(e["x"])),
				Phys.s16(int(shooter["y"]) - int(e["y"])))
			if (int(e["f0c"]) & F0C_TURN) != 0:
				e["a57"] = a
			e["a5d"] = a
			e["a26"] = ((a + 0x400) & 0x7ff) if (int(e["f0c"]) & F0C_TURNED_ROUND) != 0 else a
			e["sub"] = 1
			e["f0c"] = int(e["f0c"]) | F0C_SPEED_FRESH
		1:
			var row := RF_ROW_SHOOT
			if (int(e["f0c"]) & F0C_AIRBORNE) != 0:
				row = RF_ROW_AIR
				if (int(e["f10"]) & F10_AIRBORNE) == 0:
					row = RF_ROW_LAND
					e["f0c"] = int(e["f0c"]) & ~F0C_TURNED_ROUND
			out["anim"] = int(anim_of.call(row, int(e["subtype"])))
			e["a37"] = 1
			e["a39"] = 0
			e["t70"] = Phys.s16((int(step_of.call(int(e["a3a"]))) + 1)
				* int(frames_of.call(int(e["a33"]))))
			if int(e["veh"]) != 0 and (int(e["f10"]) & F10_AIRSHIP_RIDER) != 0:
				e["spd"] = int(e["spd"]) / 2         # cdq / sub / sar: toward zero
			else:
				e["spd"] = 0
			out["volley"] = true
			e["sub"] = 2
			e["f0c"] = int(e["f0c"]) | F0C_SPEED_FRESH
		2:
			e["t70"] = Phys.s16(int(e["t70"]) - 1)
			if int(e["t70"]) <= 0:
				out["ret"] = done
	return out


# State 36 for a live person: map him onto the engine's fields, think, apply.
func _rf_turn(p: Dictionary) -> void:
	var e: Dictionary = p["rf"]
	var sh = e["shooter"]
	var u := _upos(p)
	e["x"] = u.x
	e["y"] = u.y
	var live: Variant = null
	if _shooter_live(sh):
		var su := _upos(sh)
		live = {"x": su.x, "y": su.y}
	var rows: Array = combat._rows if combat != null else []
	var anim_of := func(row: int, sub: int) -> int:
		if row < rows.size() and sub - 1 < (rows[row] as Array).size() \
				and rows[row][sub - 1] != null:
			return int(rows[row][sub - 1])
		return -1
	# +0x70 = (anim length byte + 1) * frames: the sim already holds the product
	# as `_shoot_len` (Combat.anim_len), so the callbacks hand it back whole.
	var step_of := func(_k: int) -> int: return _shoot_len - 1
	var frames_of := func(_k: int) -> int: return 1
	var was := int(e["sub"])
	var res := rf_think(e, live, false, anim_of, step_of, frames_of)
	if was == 0 and live != null:
		face_to(p, Phys.bearing(Phys.s16(int(live["x"]) - u.x), Phys.s16(int(live["y"]) - u.y)))
		# `+0x77 |= 2` (0x4df27b): the re-seat leaves his facing alone until his
		# next state change (combat.md 23.2; People.set_state clears it).
		p["keep_facing"] = true
	if bool(res["volley"]):
		_volley(p, sh)
		events.append({"kind": "return_fire", "person": p, "shooter": sh})
		# _volley armed the ordinary shoot/wait machine; state 36 counts its own
		# animation (+0x70), so disarm it. The shot and the reload stay.
		p["fw_act"] = 0
		p["fanim"] = "shoot"
	if int(res["ret"]) != 0:
		p.erase("rf")
		p.erase("rf_from")
		p["fanim"] = ""
		if people != null:
			people.set_state(p, int(res["ret"]))


static func _wrap16(d: int) -> int:
	d = d & 0xffff
	return d - 0x10000 if d >= 0x8000 else d


static func _bearing(dx: int, dy: int) -> int:
	if dx == 0 and dy == 0:
		return 0
	return int(round(atan2(float(dx), float(dy)) * 1024.0 / PI)) & 0x7ff


static func _offset(angle: int, dist: int) -> Vector2i:
	var a := float(angle & 0x7ff) * PI / 1024.0
	return Vector2i(int(round(sin(a) * dist)), int(round(cos(a) * dist)))
