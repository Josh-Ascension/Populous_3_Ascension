extends RefCounted
#
# THE PEOPLE SUBSTRATE — the roster, the per-turn person update, and the two
# systems eleven spells were waiting on: HEALTH and OWNERSHIP.
#
# >>> DOCUMENTED IN docs/engine/people.md <<<
# The turn loop and its order, spawn, damage, regeneration, the die bit, death
# and its bookkeeping, the population counters, the cell index and the blocked-
# spell table were migrated there on 2026-08-18, address for address. The doc
# is the home for them now; this header is kept so the constants have their
# reasons beside them. Note that three topics below are owned by OTHER docs and
# people.md points at them rather than restating: the area notification and
# state 31 by docs/formats/spell-damage.md, the kill matrix by
# docs/formats/ai-computer-player.md.
#
# Decoded 2026-08-04 from D3DPopTB.exe. sim/Person.gd has the record layout
# and the type table; this file is the behaviour. Grid space only, one game
# turn at a time, so tests/run_tests.gd can pin every rule headlessly —
# Main.gd owns nodes and sprites and calls turn() once per game turn (the turn
# scheduler, sim/TurnClock.gd).
#
# WHAT IS IMPLEMENTED, and nothing beyond it:
#   * the turn loop's clock discipline (global vs per-thing counters)
#   * damage, the shield gate, and last-attacker credit   (FUN_004da080)
#   * regeneration, the wounded flag, and death            (FUN_004d43a0)
#   * the death handler's bookkeeping                      (FUN_004d5cf0/4d4b50)
#   * spawn, including the randomised individual max life  (FUN_004d5920)
#   * per-player population counters                       (FUN_004d23d0)
#   * the cell->things index every area spell walks        (cell +6 / thing +0x20)
#   * the AREA NOTIFICATION's person half and the die bit  (FUN_0044f2f0,
#     FUN_004d43a0's tail, state 31's enter and think)
#
# Movement physics (FUN_004e6d00, sim/EnginePhysics.gd), combat (sim/Combat.gd
# and sim/AttackStates.gd), buildings (sim/Buildings.gd), training and the
# behaviour states each have their own module now; this file is the person
# record, its think, spawn and death. Drowning's predicate FUN_004eeff0 is
# `drowns` (World.terrain_class and the shore coverage bitmap). The table at
# the foot of this file records the engine facts the people-spells needed.

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const Alliances = preload("res://sim/Alliances.gd")
const WildO = preload("res://sim/Wild.gd")
const PersonMoverO = preload("res://sim/PersonMover.gd")
const CellObstacle = preload("res://sim/CellObstacle.gd")
const Spy = preload("res://sim/Spy.gd")
const Fog = preload("res://sim/Fog.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const ThingPhase = preload("res://sim/ThingPhase.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const EngineWalk = preload("res://sim/EngineWalk.gd")
const IdleS = preload("res://sim/Idle.gd")
const MoverPassO = preload("res://sim/MoverPass.gd")


# --- The roster --------------------------------------------------------------
#
# One dictionary per person. Main adds its own render-only keys (node, t,
# pause, height...) to the SAME dictionary, so `Main.units` and `People.list`
# hold the same objects and nothing has to be mirrored. This file never reads
# or writes a render key.
var list: Array = []
# The per-type +0x2e creation counter (type 1, the person): each new person
# starts at the counter's value and it advances (ThingPhase, B-AIW6).
var phase_ctr := ThingPhase.new()
# THE THING POOL (sim/ThingPool.gd, audit E5), Main's: when set, every person
# takes its pool record (`pool`, thing +0x24) and +0x2e from it instead of
# phase_ctr. `pool_claim` = [index, t2e] already claimed by the level loader
# (Main._pool_claim) for the next spawn.
var pool = null
var pool_claim: Array = []
var _serial := 1                   # the next spawn's `thing` (see spawn)

# `DAT_0089d188`, bumped once per game turn at the top of FUN_004ec6f0. The
# regen gate is `(turn_count & 7) == 0` — the SAME turn for everybody.
var turn_count: int = 0

# Per-owner population. `FUN_004d23d0 @0x4d2519` increments a total
# (`DAT_0089dae5 + owner*0xc65`) and a per-subtype count
# (`DAT_0089dbef + subtype*2 + owner*0xc65`) for every person that is neither
# WILD nor ANGEL; `FUN_004d4b50 @0x4d4b8b` decrements the same pair.
var pop: Dictionary = {}          # owner -> {"total": int, subtype -> int}

# WILD people are counted globally instead, in `DAT_0089bc76` (0x4d4b7c).
var wild_count: int = 0

# `[0x96aa7e]`, the wild men on the map when the level started (0x42b41d) - the
# "room" side of the soul gate FUN_004da9e0. -1 until Main records it.
var wild_start: int = -1

# =============================================================================
# THE KILL MATRIX  —  FUN_004a3960 @0x4a3960
# =============================================================================
#
# The one routine in the game that records a kill, and it lives here rather
# than on the AI seam because the engine calls it from the DEATH HANDLER, not
# from anything the scripts poll. Two other player-record fields already live
# in this file for the same reason (`pop` at record +0x91d, `wild_count`).
#
# The whole routine, re-disassembled here rather than quoted from a report:
#
#   0x4a3965  cl = victim[+0x2f]                    ; the victim's OWNER
#   0x4a3968  if (cl == 0xff) return                ; a WILD victim: nothing,
#                                                   ; not even the grief timer
#   0x4a396d  if (DAT_0089c6f0 == killer)           ; the LOCAL player
#   0x4a397f      word[0x9608aa + 2*cl]++           ;   killed_by_human[victim]
#   0x4a3987  <3173*killer lea chain>
#   0x4a399a  word[0x89dbe7 + 3173*killer + 2*cl]++ ; kills[killer][victim]
#   0x4a39a2  <3173*victim lea chain>
#   0x4a39b4  byte[0x89ddec + 3173*cl] = 0x28       ; the victim's grief timer
#
# and its ONE caller, `FUN_004d5cf0 @0x4d5fa7` — the state-3 death handler,
# which is itself reached from exactly one site (the think's state switch at
# 0x4d33f6):
#
#   al = victim[+0xb0] ; if (al == 0xff) skip ; FUN_004a3960(al, victim)
#
# WHICH SEARCHES SAY "ONE CALLER", because this project's notes require it:
# `popcalls.py 0x004a3960` (relative call) finds exactly one site, and
# `popxref.py 0x004a3960` (absolute references, i.e. a function-pointer table)
# finds none. Both kinds of "no xrefs" were run.
#
# SO THIS COUNTS PEOPLE AND ONLY PEOPLE. Buildings do not touch it: the only
# call site is inside the person death handler, and `sim/Buildings.gd`'s
# engine counterpart (FUN_0044f2f0 and the shatter/drown path) reaches it
# only through the people it kills, if any. A brief that asked whether
# buildings count is answered NO, by enumeration rather than by search.
#
# THREE RULES FALL OUT, and every one of them is a guard in the instruction
# stream rather than a judgement:
#   * an UNOWNED victim is never counted (0x4a3968) — a wild man drowned by
#     the sea is nobody's kill;
#   * an UNATTRIBUTED death is never counted (the caller's 0xff test) — the
#     killer is `person[+0xb0]`, written by `damage()`/`credit()` and CLEARED
#     when a wounded person heals to full (0x4d4432), so a kill belongs to
#     whoever hit last and the credit expires with the wound;
#   * FRIENDLY FIRE COUNTS. Nothing compares killer against victim owner, so
#     the diagonal `kills[p][p]` is real and a shaman who blasts her own
#     braves fills it in.
const TRIBES := 4

# `word[0x89dbe7 + 3173*killer + 2*victim]`, i.e. the four u16 at player
# record +0xa1f (zeroed at player init through a pointer to +0xa1f plus two dword
# stores, 0x42b742). Flat, killer-major: index `killer * TRIBES + victim`.
var kills: PackedInt32Array = PackedInt32Array()

# `word[0x9608aa + 2*victim]` — a GLOBAL four-entry array bumped only when the
# killer is the local player, cleared with its neighbours at level load
# (0x485e8c). It is a redundant copy of `kills[local_player]` and the engine
# never reconciles them, which is exactly why this file keeps it as its own
# array: agreement between the two is then a PREDICTION a test can fail,
# not an identity the code asserts about itself.
var killed_by_human: PackedInt32Array = PackedInt32Array()

# `DAT_0089c6f0`, the local player's tribe number: the byte `FUN_004a3960`
# compares the killer against, and the same byte the death handler tests to
# decide whose loss gets a sound (0x4d5ea0) and player init tests to mark a
# record type 1 rather than 2 (0x42b68e). Ours is blue, as `Main._set_selected`
# already assumes.
var local_player: int = 0

# `byte[0x89ddec + 3173*victim]` = player record +0xc24, set to 40 whenever one
# of that player's people is killed and stepped down once per game turn
# (0x4ec717: `cl = [eax] ; if (cl) [eax] = cl-1`, striding 0xc65 over the
# players). NOTHING HERE READS IT YET and that is stated rather than hidden —
# the engine's only reader is the gate at 0x49d370 (`if (record[+0xc24] &&
# (DAT_00897981 & 4))`), whose subsystem this project does not have. It is
# implemented because it is the third of this one routine's three effects and
# a half-implemented routine is a wrong one; the debt is the CONSUMER.
const GRIEF_TURNS := 0x28
var grief: PackedInt32Array = PackedInt32Array()

# Things that happened this turn, drained by the caller. Each is a dictionary
# with a "kind": "death" (person, killer), "spawn" (person), "convert"
# (person = the new one, was = the destroyed wild one).
var events: Array = []

# The effective type table: Person.TYPE_TABLE with constant.dat applied.
var types: Array = []

# State 3's `+0x2d` delay (FUN_004d5cf0: `if (+0x2d) { +0x2d--; return; }`).
# DECODED 2026-10-15 as ZERO for every path that only sets the state: the
# person enter FUN_004d2740 clears `+0x2d` unconditionally before its
# switch (a byte store of 0 to +0x2d at 0x4d28f8, which every branch reaches),
# and state 3's own enter FUN_004d5c70 does not write it. So the health
# death (0x4d44bd), the swamp (0x4d38ae) and the zap (0x4d3ad2) all destroy
# on the FIRST state-3 think — one turn after the transition. (This was 3,
# an estimate.) A few engine callers write `+0x2d = 1` after entering state
# 3 (0x477e9f, 0x479748, 0x50e5fb, 0x408814); none is one of ours yet.
const DEATH_TURNS := 0
const STUN_TURNS := 0x40           # the state-26 enter, 0x4d2d97

# --- STATE 31, death by area effect -----------------------------------------
#
# The enter, `FUN_004d8fc0 @0x4d8fc0`:
#     if (person[+0x11] & 8) { FUN_004ef180(person); return }   ; a GHOST is
#                                                               ; destroyed, not
#                                                               ; put in the state
#     FUN_004d4040(person, word[0x5a6f12 + 2*subtype])          ; the animation
#     person[+0x10] |= 0x80
#     person[+0x5f] = 0x6e      ; commanded SPEED 110 — he RUNS
#     person[+0x70] = 0x46      ; the state timer, 70 turns
#     person[+0x0c] |= 0x80 | 0x1000
#     person[+0x57] = rand() & 0x7ff                            ; a random heading
#
# and the think, `FUN_004d9080 @0x4d9080`, every turn:
#     if ((person[+0x2e] & 7) == 0) person[+0x57] = rand() & 0x7ff  ; re-aim
#     person[+0xa4] = 4                                             ; see below
#     if (!(person[+0x10] & 0x10)) FUN_0048a050(person, 0x51, 0)     ; the sound
#     dmg = TYPE[subtype].dword[+0x0c] >> 5                          ; = LIFE/32
#     if (!nodamage_cheat) {
#         if (person[+0x16] & 8) dmg >>= DAT_005aa5b0                ; bloodlust
#         person[+0x6e] -= dmg
#     }
#     if (--person[+0x70] < 0) return TYPE[subtype].idle
#
# `dword[+0x0c]` really is LIFE: bytes +0x0e/+0x0f are zero in all nine type
# records, so the dword read is the u16 life field with clean padding.
#
# Two things worth saying out loud, because both are behaviour, not detail:
# the damage does NOT go through FUN_004da080, so **Magical Shield does not
# save you** (there is no `+0x15 & 0x80` test on this path, compare 0x4da094),
# and the kill credit is not taken here either — it was taken when the BIT was
# set. And the 70-turn timer is longer than the 24-32 turns the damage needs,
# so it is a survival clause that in practice never fires.
#
# BUILT 2026-10-23: the speed and the heading drive the stun's mover
# (`_stun_run`, angle mode), and the enter's animation is the FLEE run; the
# sound 0x51 is asked behind the guard. `person[+0xa4] = 4` (0x4d90ec, every turn) is the
# puff counter `_puff_turn` reads, and it is NOT inert (this comment used to
# say it was): the flame puff is gated on the counter being above 8, but the
# SMOKE puff (effect 7/3) is spawned on EVERY call, so a burning person leaves
# one smoke puff a turn and never the flame — decoded 2026-10-20,
# docs/engine/spells.md "The stun's puffs".
const AREA_DEATH_TURNS := 0x46        # +0x70, 0x4d900a
const AREA_DEATH_SPEED := 0x6e        # +0x5f, 0x4d8ffa — world units per turn
const AREA_DEATH_LIFE_SHIFT := 5      # a shift right by 5 at 0x4d9121
const AREA_DEATH_REAIM_MASK := 7      # a byte test of +0x2e against 7 at 0x4d908c
const AREA_DEATH_PUFFS := 4           # `+0xa4 = 4`, rewritten every turn (0x4d90ec)
const PUFF_FLAME_ABOVE := 8           # an unsigned compare of +0xa4 with 8, at-or-below skips (0x4d9257): the flame puff

# `FUN_0044f2f0`'s two argument bits, spelled out because the notice
# dictionaries sim/Spells.gd raises carry the raw number.
const AREA_GROUND_MOVED := 1
const AREA_KILL := 2

# The engine's RNG, identical to sim/Spells.gd's (`DAT_0089d178`):
#     v = seed*0x24a1 + 0x24df ; seed = ror32(v, 13) ; out = seed
var seed: int = 0x1234abcd
# `[0x89c6dd]`, the campaign level number (1-based) — read by exactly one
# thing here, the health roll's level-12 adjustment. 0 means "not a campaign
# level", which matches no level.
var level_no: int = 0
# `[0x89c668] & 4`, the tutorial flag (GameSpeed.TUTORIAL_LEVELS); set by Main.
var tutorial := false
# `DAT_005aa5b0` (BLOODLUST_HEALTH_X): compiled 1, constant.dat 3.
var bloodlust_shift: int = 1

# Cell index: key = gy*128 + gx -> Array of person dicts. The engine keeps the
# same thing per cell: cell record `+6` is the head and thing `+0x20` the
# link (walked by the Convert scan at 0x512397 and the Swamp at 0x5114fb).
var _cells: Dictionary = {}


func _init(constants = null) -> void:
	types = []
	for i in range(Person.TYPE_TABLE.size()):
		types.append((Person.TYPE_TABLE[i] as Dictionary).duplicate())
	kills.resize(TRIBES * TRIBES)
	killed_by_human.resize(TRIBES)
	grief.resize(TRIBES)
	if constants != null:
		apply_constants(constants)
	_wire_wild()
	mover_pass = MoverPassO.new()
	mover_pass.people = self


# constant.dat wins over the compiled table, by the binding table's own
# name -> field map (sim/Person.gd's header names the addresses). Each field
# takes the value the exe's LOADER leaves there (GameConstants.field): a name
# with no binding row is never patched, so the spy keeps the compiled 100 wood
# even though constant.dat has a WOOD_SPY = 0 line — that line is dead text
# (docs/engine/constants.md). Read through geti, it used to zero the spy's.
func apply_constants(constants) -> void:
	for subtype in Person.CONST_SUFFIX.keys():
		var suffix: String = Person.CONST_SUFFIX[subtype]
		var rec: Dictionary = types[subtype]
		for field in Person.CONST_FIELD.keys():
			var cname: String = "%s_%s" % [Person.CONST_FIELD[field], suffix]
			rec[field] = constants.field(cname, int(rec[field]))
		rec["dt_radius"] = constants.field(
			Person.DT_RADIUS_NAME[subtype], int(rec["dt_radius"]))
	# LIFE_AOD patches the ANGEL record and has no _SHAMEN-style suffix.
	types[Person.M_PERSON_ANGEL]["life"] = constants.field(
		"LIFE_AOD", int(types[Person.M_PERSON_ANGEL]["life"]))
	# `DAT_005aa5b0`, the shift a Bloodlusted VICTIM's damage goes through.
	# The binding table names it BLOODLUST_HEALTH_X and constant.dat sets it
	# to 3 — the compiled 1 never runs. So Bloodlust cuts what reaches you to
	# an EIGHTH, not a half; this read the compiled byte until 2026-10-03.
	bloodlust_shift = constants.field("BLOODLUST_HEALTH_X", bloodlust_shift)


# Returns the WHOLE rotated word, which is also the new seed — every engine
# site reads it back that way (a rotate right by 0xd of the stack copy, then a reload of it,
# e.g. 0x4d59e0). This returned `v >> 13`, the low 19 bits, until the x86
# oracle caught it (2026-10-12): identical under any `& mask` narrower than
# 2^19, different under every `%`, which is how the spawn health roll, the
# Firestorm spread and the combat throws all use it.
func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	if rng_trace_on:
		_trace_draw()
	return seed


# --rng-trace: every draw of the game stream as [turn, call site, value], for
# tools/rng_parity.py to diff against the exe's own draws (docs/engine/
# decodes/rng_parity.md). Logging only; the stack walk costs nothing when off.
var rng_trace_on := false
var rng_trace: Array = []
var trace_who = null              # the person whose pass is running (set by the loops)
var rng_state_turns := 6          # --rng-trace: per-person state lines (PST) through this turn


func _trace_draw() -> void:
	var st := get_stack()
	var site := ""
	for k in range(2, mini(st.size(), int(OS.get_environment("POP_RNG_DEPTH")) if OS.has_environment("POP_RNG_DEPTH") else 6)):
		var fr: Dictionary = st[k]
		site += "%s:%d:%s<" % [String(fr["source"]).get_file().get_basename(),
				int(fr["line"]), fr["function"]]
	if trace_who is Dictionary:
		var w: Dictionary = trace_who
		site = "[1/%d o%d #%d s%d] " % [int(w.get("subtype", 0)), int(w.get("owner", 0)),
				int(w.get("thing", 0)), int(w.get("state", 0))] + site
	rng_trace.append([turn_count, site, seed])


func type_rec(subtype: int) -> Dictionary:
	if subtype < 0 or subtype >= types.size():
		return types[0]
	return types[subtype]


# =============================================================================
# SPAWN  —  FUN_004d5920 @0x4d5920 (common) + FUN_004d23d0 @0x4d23d0 (per type)
# =============================================================================
#
# The part that matters for the substrate:
#
#     iVar7 = TYPE[subtype].life
#     person[+0x6c] = 0
#     if (TYPE[subtype].flags & 8) {
#         iVar7 = rand % (life/4) + (life*3/4)      ; 0x4d59d6
#         person[+0x6c] = iVar7
#     }
#     person[+0x10] |= 0x800000
#     person[+0x6e] = iVar7
#
# So an individual's MAX health is a random 75%..100% of its type's LIFE, and
# it spawns at exactly that — no two braves in a tribe are equally tough.
# Types without the flag (WILD, ANGEL) get max 0 and current = LIFE.
const CREATE_STEER := 0x1000        # PersonMover.F_STEER (+0x0c & 0x1000)


func spawn(subtype: int, owner: int, gx: int, gy: int) -> Dictionary:
	gx = PopWorld.wrapc(gx)
	gy = PopWorld.wrapc(gy)
	var rec := type_rec(subtype)
	var life: int = int(rec["life"])
	var max_health := 0
	var health := life
	# FUN_004d5920 draws the heading `+0x57 = rng & 0x7ff` FIRST, for EVERY
	# subtype, then the health roll (idle_movement.md 8.7.14 (h)). The wild man's
	# own heading draw is in Wild.birth (he has no health roll, so the order is
	# the same); the angel's two headings and speed are not modelled here.
	# (The angel's own draws belong to sim/Angel.gd's create, not here.)
	var heading := 0
	if subtype >= Person.M_PERSON_BRAVE and subtype <= Person.M_PERSON_MEDICINE_MAN:
		heading = rand() & 0x7ff
	if Person.has_health(subtype):
		health = roll_health(life)
		max_health = health
	# FUN_004d23d0's BRAVE arm (0x4d24ed..0x4d2584), after the common create:
	# in a tutorial level ([0x89c668] & 4) a brave of player 0 is rolled AGAIN
	# from TWICE his type's LIFE (the word at 0x5a7070 + 2*type, doubled),
	# the same 75..100% roll (both quarters a signed divide by 4) with no
	# level-12 adjustment — one more game draw. So the tutorial's own braves
	# are about twice as tough as anyone else's.
	if tutorial and subtype == Person.M_PERSON_BRAVE and owner == 0 \
			and Person.has_health(subtype):
		health = tutorial_brave_health(life, rand())
		max_health = health
	var p := {
		"subtype": subtype,          # thing +0x2b
		"owner": owner,              # thing +0x2f
		"state": Person.idle_state(subtype),   # thing +0x2c
		"state_sub": 0,              # thing +0x2d
		"prev_state": 0,             # thing +0x7d
		# thing +0x2e, seeded from the per-type creation counter (FUN_004ed8a0
		# 0x4eda23; sim/ThingPhase.gd) so the 8-turn status wheel is staggered.
		"phase": _create_t2e(subtype),
		# thing +0x24, the THING INDEX — ours is a spawn serial, stable for the
		# person's life. Read where the engine reads `+0x24 & 0xff` as a
		# per-person stagger (the guard tower's computer occupant, 0x4d374e).
		"thing": _serial,
		# thing +0x24 as the engine's pool hands it out (ThingPool; -1 with no
		# pool or a full pool). `thing` stays the unique spawn serial.
		"pool": _last_pool,
		# The global creation serial (sim/ThingOrder.gd): the live list's order.
		"order": ThingOrder.stamp(),
		"health": health,            # thing +0x6e
		"max_health": max_health,    # thing +0x6c
		# thing +0xb0: `0xff` only for an OWNED person (0x4d5b48); an unowned
		# one (the wild man) keeps the allocator's zero (idle_movement.md
		# 8.7.14 (i)) - read to no effect, the kill notes refuse him first.
		"last_hit_by": 0 if (owner == Person.OWNER_NONE or owner == 0xff) \
			else Person.OWNER_NONE,
		# thing +0x0c: FUN_004d5920 drops any route (FUN_004ea460) and sets
		# `0x80 | 0x1000` (0x4d5975), STEER BY HEADING with a steer pending;
		# FUN_004e9b40 sets 0x1000 again and the enter prologue keeps both,
		# so every new person turns toward his random +0x57 until his first
		# point walk (8.7.14 (i), oracle person_create).
		"flags": Person.FLAG_STEER_HEADING | CREATE_STEER,
		"flags2": Person.FLAG2_SPAWNED,     # thing +0x10
		"flags3": 0,                 # thing +0x14
		"shield_turns": 0,           # thing +0xa5
		"invisible_turns": 0,        # thing +0xa3
		"bloodlust_turns": 0,        # thing +0xb1
		"hypno_turns": 0,            # thing +0xac (x8 turns)
		"hypno_owner": Person.OWNER_NONE,   # thing +0xad, the tribe to go back to
		"held": 0,                   # thing +0x9f
		"state_timer": 0,            # thing +0x70
		# thing +0x5f (commanded speed) and thing +0x57. Only state 31 writes
		# either today and nothing reads them — this project has no movement
		# physics — but they are exact engine values, so they go on the record
		# rather than into a comment. See the AREA_DEATH_* block, and note the
		# open question about what +0x57 means on this path.
		"speed": 0,
		"panic_dir": heading,
		"death_timer": 0,
		"dead": false,
		"gx": gx, "gy": gy,
	}
	# FUN_004d23d0's ANGEL arm (0x4d2628..0x4d2638): `+0x10 |= 0x80`, then
	# `&= ~0x800000` — born not selectable, and the state enter never clears
	# the bit for subtype 8.
	if subtype == Person.M_PERSON_ANGEL:
		p["flags2"] = (int(p["flags2"]) | Person.FLAG2_NOT_SELECTABLE) & ~Person.FLAG2_SPAWNED
	_serial += 1
	list.append(p)
	_index_add(p)
	audit_add(owner, "spawn")
	_pop_add(p, 1)
	# FUN_004d23d0 case 1: a wild man is born with an engine position, a random
	# heading, state 8 entered through the common routine, and his two body
	# clocks — the game RNG draws heading, speed, hunger, thirst, in that order
	# (idle_movement.md §8.7.1). Subtypes 2..7 now draw their heading before the
	# health roll above (FUN_004d5920); state 10, their default, rolls no speed
	# (flag 0x200 clear), so nothing else is owed. Only the angel's extra draws
	# (a speed on entering state 28, a second heading) remain unported.
	if subtype == Person.M_PERSON_WILD and wild != null:
		p["px"] = gx * 512 + 256
		p["py"] = gy * 512 + 256
		p["facing"] = 0
		p["drawn"] = 0
		p["hunger"] = 0
		p["thirst"] = 0
		p["busy"] = 0
		p["wild_anim"] = WildO.ANIM_STAND
		wild.birth(p)
	# The level loader's per-record hook (FUN_00485b00, 8.7.14 (f)): EVERY person
	# gets `+0x87 = rng & 0xff` (a game draw, after the create's own); a wild man
	# also leaves/enters state 8 again (the enter's speed draw) and starts in
	# sub 1, STANDING, with the first-turn bit. Set by Main around the level's
	# people; people created in play (huts, conversion) never get it.
	if loading_level and subtype != Person.M_PERSON_ANGEL:
		p["bored0"] = rand() & 0xff
		if subtype == Person.M_PERSON_WILD and wild != null:
			wild.change(p, WildO.S_IDLE)
			p["state_sub"] = 1
			p["flags"] = int(p["flags"]) | WildO.F_FIRST
	events.append({"kind": "spawn", "person": p})
	return p


# A DORMANT TEMPLATE's creation draws (rng_parity.md §2): the loader creates
# the record like any other (FUN_004ed8a0 + FUN_00485b00) and only then flags
# it off the map (0x4850be), so its draws are spent at load though the person
# is never placed. The same draws spawn() makes while loading_level, without
# the person: heading, health, +0x87. (A wild template's would add Wild.birth's
# and the state-8 enter's; no shipped trigger references a wild man.)
func template_draws(subtype: int) -> void:
	if subtype >= Person.M_PERSON_BRAVE and subtype <= Person.M_PERSON_MEDICINE_MAN:
		rand()
	if Person.has_health(subtype):
		rand()
	if subtype != Person.M_PERSON_ANGEL:
		rand()
	if subtype == Person.M_PERSON_WILD:
		push_warning("template_draws: a wild-man template's draws are not modelled")


# The health roll inline in the create, 0x4d59bc..0x4d5a1f:
#     seed = rand()                      ; the whole rotated word
#     health = seed UNSIGNED % (life/4) + (life*3)/4      ; both signed /4
#     if (level == 12) health -= 1       ; a 16-bit compare of [0x89c6dd] with 0xc
# Held case for case to the engine's own execution by test_engine_oracle
# (gamedata/oracle/spawn_health.json). Nothing says WHY level 12 is one hit
# point weaker; it is in the bytes. A life under 4 divides by zero in the
# engine; no shipped type has one, and the guard only keeps us from crashing.
func roll_health(life: int) -> int:
	var r := rand()
	var h: int = r % maxi(1, life / 4) + (life * 3) / 4
	if level_no == 12:
		h -= 1
	return h


# The tutorial brave's second roll (0x4d250f..0x4d2584): `r` is the whole
# rotated RNG word; held to gamedata/oracle/wp02_tutorial_brave.json.
static func tutorial_brave_health(life: int, r: int) -> int:
	var l2 := life * 2
	return int(r % maxi(1, l2 / 4)) + (l2 * 3) / 4


# The engine counts WILD globally and never counts ANGEL at all (0x4d2519,
# `if (subtype != 1 && subtype != 8)`).
func _pop_add(p: Dictionary, sign: int) -> void:
	var st: int = int(p["subtype"])
	if st == Person.M_PERSON_WILD:
		wild_count = maxi(0, wild_count + sign)
		return
	if st == Person.M_PERSON_ANGEL:
		return
	var owner: int = int(p["owner"])
	if owner == Person.OWNER_NONE:
		return
	var e: Dictionary = pop.get(owner, {"total": 0})
	e["total"] = maxi(0, int(e.get("total", 0)) + sign)
	e[st] = maxi(0, int(e.get(st, 0)) + sign)
	pop[owner] = e


# THE CENSUS REBUILD of the same words — `FUN_004ecac0`, world-turn step 12 and
# the level build's `0x42b403` (docs/engine/decodes/ghost_census_gauge.md).
# The census zeroes `+0x91d` (0x4ecbad), the `+0xa27` row (0x4ecc29) and the
# global wild count `[0x89bc76]` (0x4ecb78), then walks the live thing list:
#
#     subtype 1 (wild)          -> increment [0x89bc76]          0x4eced0
#     subtype 8 (angel)         -> its own word, unread by any count here
#     +0x11 & 8 (GHOST ARMY)    -> increment [P+0x9ed], NOTHING ELSE   0x4ecda4/0x4eceb7
#     anyone else               -> increment [P+0x91d] and word [P+0xa27+2*sub]
#                                                    0x4ecdb5 / 0x4ecdd9
#
# So a ghost is OUT of the population (breeding headroom 0x41b271, the sprog
# band, the gauge 0x41b380, the soul gate's +0x91d) from the end of the turn
# that made it. Between censuses the words move person by person: the create
# (0x4d26e2/0x4d26eb) counts EVERY new person, a ghost included, and the death
# path (0x4d4bfc) takes every one off, a ghost included — so a ghost does count
# for the rest of the turn it appears in, and its death briefly reads one low.
# `_pop_add` is that per-person half; this is the rebuild. Returns how far the
# running words were from the rebuild, ghosts aside (a witness for soaks:
# nonzero means some path moved a person without telling `_pop_add`).
var census_drift := 0          # cumulative non-ghost correction, a witness only
var _ghost_owners_last := {}   # owners that had a live ghost at the last rebuild

func census_resync() -> int:
	var fresh := {}
	var wild := 0
	var ghosts := {}
	for q in list:
		if bool(q.get("dead", false)):
			continue
		var st: int = int(q.get("subtype", 0))
		if st == Person.M_PERSON_WILD:
			wild += 1
			continue
		if st == Person.M_PERSON_ANGEL:
			continue
		var owner: int = int(q.get("owner", Person.OWNER_NONE))
		if owner == Person.OWNER_NONE:
			continue
		if (int(q.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
			var g: Dictionary = ghosts.get(owner, {"total": 0})
			g["total"] = int(g["total"]) + 1
			g[st] = int(g.get(st, 0)) + 1
			ghosts[owner] = g
			continue
		var e: Dictionary = fresh.get(owner, {"total": 0})
		e["total"] = int(e["total"]) + 1
		e[st] = int(e.get(st, 0)) + 1
		fresh[owner] = e
	# Drift: how far the running words were from the rebuild, for owners with
	# no ghost now or at the last census (a ghost's create and death move the
	# running words in ways the rebuild then undoes on purpose).
	var drift := 0
	var owners := {}
	for o in pop:
		owners[o] = true
	for o in fresh:
		owners[o] = true
	for o in owners:
		if ghosts.has(o) or _ghost_owners_last.has(o):
			continue
		var cur: Dictionary = pop.get(o, {})
		var f: Dictionary = fresh.get(o, {})
		var keys := {"total": true}
		for k in cur:
			keys[k] = true
		for k in f:
			keys[k] = true
		for k in keys:
			drift += absi(int(cur.get(k, 0)) - int(f.get(k, 0)))
	_ghost_owners_last = ghosts
	drift += absi(wild_count - wild)
	census_drift += drift
	pop = fresh
	wild_count = wild
	return drift


# THE POPULATION TOTAL the breeding cap is compared against — `0x41b271`:
#
#     pop = Σ_{k=2..6} player[+0xa27 + 2k] * person_type[k][+0x1b]
#
# Subtypes 2..6 only, so the SHAMAN IS NOT COUNTED (and `CONV_SHAMEN` is 0 as
# well — the same answer arrived at twice), and neither are wild men, who have
# no owner. `conv` is the runtime CONV_* weight, which constant.dat flattens to
# 1 for all five countable types; the compiled table's 1/3/3/3/6 is what a
# reader of the executable alone would find, and "a warrior counts as three"
# does NOT hold in the shipped game. Written as the weighted sum regardless,
# because the weights are per-install data and a flat head count would break
# silently if one ever differed.
func weighted_population(owner: int) -> int:
	var n := 0
	# BRAVE (2) through SUPER_WARRIOR (6). Named through `Person` rather than
	# as consts here: a preloaded script's constant is not a constant
	# expression in a `const` (CLAUDE.md's class_name/preload note), and
	# writing 2 and 6 as literals would hide which subtypes they are.
	for k in range(Person.M_PERSON_BRAVE, Person.M_PERSON_SUPER_WARRIOR + 1):
		n += count(owner, k) * int(type_rec(k).get("conv", 1))
	return n


# OURS, a log witness only (`--ai-log`'s POP_AUDIT line in Main): per owner,
# how many people each source added and each cause removed since the line was
# last printed. Keys: "birth", "convert", "rite", "preach", "spawn" (every
# spawn, whatever made it), "remove" (every removal), "die_<cause>". Read and
# cleared by Main; nothing in the sim reads it.
var audit := {}


func audit_add(owner: int, key: String, n := 1) -> void:
	var e: Dictionary = audit.get(owner, {})
	e[key] = int(e.get(key, 0)) + n
	audit[owner] = e


func count(owner: int, subtype := -1) -> int:
	if not pop.has(owner):
		return 0
	var e: Dictionary = pop[owner]
	return int(e.get("total", 0)) if subtype < 0 else int(e.get(subtype, 0))


# =============================================================================
# THE CELL INDEX
# =============================================================================

static func cell_key(gx: int, gy: int) -> int:
	return PopWorld.wrapc(gy) * PopWorld.SIZE + PopWorld.wrapc(gx)


func _index_add(p: Dictionary) -> void:
	var k := cell_key(int(p["gx"]), int(p["gy"]))
	var a: Array = _cells.get(k, [])
	a.append(p)
	_cells[k] = a
	p["link"] = ThingOrder.link_stamp()       # the cell list's head-push order (mover.md §6.2)


func _index_remove(p: Dictionary) -> void:
	var k := cell_key(int(p["gx"]), int(p["gy"]))
	if not _cells.has(k):
		return
	var a: Array = _cells[k]
	a.erase(p)
	if a.is_empty():
		_cells.erase(k)


# Call whenever a person's grid cell changes. Main's walker does this at the
# end of every glide; the engine's equivalent is FUN_004ee580's relink.
func move_to(p: Dictionary, gx: int, gy: int) -> void:
	gx = PopWorld.wrapc(gx)
	gy = PopWorld.wrapc(gy)
	if int(p["gx"]) == gx and int(p["gy"]) == gy:
		return
	var old_gx := int(p["gx"])
	var old_gy := int(p["gy"])
	_index_remove(p)
	p["gx"] = gx
	p["gy"] = gy
	_index_add(p)
	_moved.append(gy * PopWorld.SIZE + gx)
	if fog_world != null:
		_fog_step(p, old_gx, old_gy)


# CELLS ENTERED this turn, as grid indices (y * N + x): every relink above
# appends one. A RENDER-side list — the worn-paths field (render/GroundWear.gd)
# is its only reader, through Main once a turn — so nothing in the sim reads
# it, it is not saved, and a run that never drains it only grows an array.
var _moved := PackedInt32Array()


func take_moved_cells() -> PackedInt32Array:
	var out := _moved
	_moved = PackedInt32Array()
	return out


# FOG OF WAR (docs/engine/decodes/visibility.md §3). Set by Main to the World
# on a level with USE_FOG, else null. The engine reveals from FUN_004e6d00 when
# the LOCAL player's person ENTERS A NEW CELL and the look-ahead (FUN_004e69c0)
# finds an unexplored cell among the five ahead of him: mode 2, r = 5. The
# cell change here is move_to, the one place every walker's relink goes
# through, so a teleport that relinks (Swap, an ejection) reveals too — a
# superset of the engine's walk-only trigger, harmless because a person
# arriving by teleport reveals nothing that standing there would not. The
# position and facing are the person's own when he has them (+0x3d/+0x3f,
# +0x5d); a Main walker has neither, so it is the new cell's centre and the
# bearing of the step just taken. People aboard a vessel do not: the vessel
# reveals for its driver (Vehicles.fog_vessel).
var fog_world = null


# A person just CREATED by a conversion (FUN_004d7fd0, a converted wild man) or
# a hypnosis (FUN_0050eb00): the engine runs the same look-ahead + reveal once
# for the new thing, if he is the local player's.
func fog_look(p: Dictionary) -> void:
	if fog_world == null or int(p.get("owner", -1)) != local_player:
		return
	var gx := int(p["gx"])
	var gy := int(p["gy"])
	Fog.on_step(fog_world, gx, gy, gx * 512 + 256, gy * 512 + 256,
		int(p.get("facing", 0)))


func _fog_step(p: Dictionary, old_gx: int, old_gy: int) -> void:
	if int(p.get("owner", -1)) != local_player or bool(p.get("dead", false)):
		return
	# Aboard a boat or airship he is re-seated, not walked: the vessel reveals
	# for its driver (Vehicles.fog_vessel), the passengers reveal nothing.
	if int(p.get("veh", 0)) != 0:
		return
	var gx := int(p["gx"])
	var gy := int(p["gy"])
	# The Angel of Death (FUN_004ddb30, 0x4de205..): no look-ahead — mode 2
	# whenever the angel's OWN cell is unexplored.
	if int(p.get("subtype", 0)) == Person.M_PERSON_ANGEL:
		if fog_world.explored[PopWorld.idx(gx, gy)] == 0:
			fog_world.reveal(2, gx, gy)
		return
	var px: int
	var py: int
	var facing: int
	if p.has("px") and p.has("py"):
		px = int(p["px"])
		py = int(p["py"])
		facing = int(p.get("facing", 0))
	else:
		px = gx * 512 + 256
		py = gy * 512 + 256
		facing = Phys.bearing(PopWorld.wrap_delta(old_gx, gx) * 512,
			PopWorld.wrap_delta(old_gy, gy) * 512)
	Fog.on_step(fog_world, gx, gy, px, py, facing)


# Everybody standing on one cell, wrap-safe.
# Whether tribe `me` treats tribe `them` as an ally — the alliance matrix
# 0x9608b6 (sim/Alliances.gd, docs/engine/decodes/alliances.md). True for the
# same tribe and for anyone unowned, as every engine reader has it.
func allied(me: int, them: int) -> bool:
	return Alliances.allied(me, them)


func at_cell(gx: int, gy: int) -> Array:
	return (_cells.get(cell_key(gx, gy), []) as Array).duplicate()


# OFF THE MAP: inside a building that hides him. FUN_004d80e0 mode 0 takes a
# man who goes into a hut or a training building out of his cell's thing list
# (FUN_004ee4f0, guard-tower.md 2.2), so no scan of a cell ever meets him. Two
# people carry the inside bit (+0x0c & 0x800000) and STAY linked: a guard
# tower's man (moved to the marker) and a vehicle yard's worker (mode 3).
# Our cell index keeps the hidden ones, so an effect that walks the cells must
# leave them out: a Tornado that took one left him alive with nothing drawn,
# impossible to find, and the enemy tribe could never be finished off.
static func off_map(p: Dictionary) -> bool:
	return (int(p.get("flags", 0)) & Person.FLAG_IN_BUILDING) != 0 \
		and not p.has("tower") and not p.has("yard")


# at_cell() as the engine's cell list has it: without the people off the map.
func on_map_at(gx: int, gy: int) -> Array:
	return at_cell(gx, gy).filter(func(p: Dictionary) -> bool: return not off_map(p))


# The cell's OWN list — not a copy — or null when nobody is there. For hot
# read-only scans (Combat.search, the preacher's scan), which walk a
# (2k+1)^2 block of mostly empty cells: at_cell() allocates a fresh [] for an
# empty cell and duplicates an occupied one, and over a crowded turn those
# copies were most of the scan's cost. The caller must not mutate the list or
# move anyone (move_to relinks it) while iterating; at_cell() is the safe form.
func cell_people(gx: int, gy: int):
	return _cells.get(cell_key(gx, gy))


# FUN_004e3300(_, &plan[+0x3d], 4) — called once, by the plan placement
# FUN_004b9190 mode 2 (0x4b93ab), right after the plan is created and its crew
# handed command 6 (0x4ba9b0). It walks the 2r x 2r cells from (cell - r):
# half-cell bytes `(pos >> 8) & 0xfe` minus 2r, stepping 2 (0x4e331d..0x4e3415),
# so cells cx-4 .. cx+3 on each axis for r = 4 (byte arithmetic: the torus
# wraps). Every person (thing type 1, 0x4e33af) on them whose state is
# AVAILABLE (stflags byte 0 & 8 — standing, waiting for a slot, idle) and not
# locked (+0x0c & 0x100000) is put into STAND ASIDE 0x23 through the
# save/leave/enter idiom (0x4e33cb..0x4e33db): he stands 24 turns, then goes
# back to his default state. Any owner. The first argument is never read.
# `skip`: people the caller has just given a command (the crew), whose state
# in the engine is already 10 when the sweep runs. Returns how many.
const SITE_SWEEP_R := 4


func stand_aside_box(cx: int, cy: int, skip: Array = [], r := SITE_SWEEP_R) -> int:
	var n := 0
	for dy in range(-r, r):
		for dx in range(-r, r):
			for p in at_cell(cx + dx, cy + dy):
				if bool(p.get("dead", false)) or skip.has(p):
					continue
				if (int(Person.STATE_FLAGS[clampi(IdleS.engine_state(p), 0, Person.STATE_FLAGS.size() - 1)]) \
						& Person.STATEFLAG_AVAILABLE) == 0:
					continue
				if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
					continue
				set_state(p, Person.STATE_STAND_ASIDE)
				n += 1
	return n


# Everybody in the (2r+1) x (2r+1) cell block centred on (cx, cy) — the shape
# both Convert and Swamp scan.
func in_box(cx: int, cy: int, r: int) -> Array:
	var out: Array = []
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			for p in _cells.get(cell_key(cx + dx, cy + dy), []):
				out.append(p)
	return out


# =============================================================================
# THE AREA NOTIFICATION, PERSON HALF  —  FUN_0044f2f0 @0x44f2f0
# =============================================================================
#
# The engine has exactly ONE area notification and it never kills anybody
# directly: it ORs a bit into everything standing in a square block and lets
# each thing decide on its own next think. Keeping that split is the whole
# point — it is why fire, the Volcano and a sculpt brush all behave the same
# for free, and why `sim/Spells.gd` raises `notices` rather than calling
# across into this file (docs/formats/spell-damage.md).
#
#     mask = 0
#     if (flags & 1) mask |= 4
#     if (flags & 2) mask |= 8
#     for each cell in the (2r+1)^2 block:                   0x44f370
#         for each thing on the cell:                        0x44f3b6
#             thing[+0x0c] |= mask
#             if (flags & 2) {
#                 if (thing[+0x2a] != 1) continue            ; 0x44f3c5 — NOT a
#                                                            ; person: no credit
#                 if (subtype == 7 && thing[+0x2f] == owner)
#                     thing[+0x0c] &= ~8                     ; 0x44f3d6
#                 else
#                     FUN_004da0d0(thing, owner)             ; 0x44f3e0
#             }
#
# NOTE the `thing[+0x2a] != 1` test at 0x44f3c5: `FUN_004da0d0` is called for
# PERSONS ONLY. A building on the same cell still gets the bit, and its
# attacker is recorded separately by `FUN_00408d00` in the quad pass. An
# earlier reading of this function put the credit in an `else` that would have
# covered every thing type; the jump target says otherwise.
#
# `radius` is in CELLS and the block is SQUARE, `(2r+1) x (2r+1)` — not a disc.
# Returns how many people were marked to die, for callers that want to log it.
func notify(flags: int, cx: int, cy: int, radius: int,
		owner := Person.OWNER_NONE) -> int:
	var mask := 0
	if (flags & AREA_GROUND_MOVED) != 0:
		mask |= Person.FLAG_GROUND_MOVED
	if (flags & AREA_KILL) != 0:
		mask |= Person.FLAG_DIE
	if mask == 0:
		return 0
	var marked := 0
	for p in in_box(cx, cy, radius):
		if off_map(p):
			continue                 # not on the cell list this walks
		p["flags"] = int(p["flags"]) | mask
		if (flags & AREA_KILL) == 0:
			continue
		# The caster's own shaman is spared HERE, where the bit is set — not
		# where it is consumed. Everyone else's shaman is fair game.
		if spares(p, owner):
			p["flags"] = int(p["flags"]) & ~Person.FLAG_DIE
			continue
		credit(p, owner)
		marked += 1
	return marked


# `thing[+0x2b] == 7 && thing[+0x2f] == owner`, at 0x44f3cb/0x44f3d1 and again
# at 0x50e5c5 in the Volcano's sweep. The owner comparison is the raw byte in
# both places, so an UNOWNED shaman would match an owner of -1 — there are no
# unowned shamans in any shipped level, and reproducing the comparison the
# engine actually makes is cheaper than reasoning about a case that cannot
# arise.
static func spares(p: Dictionary, owner: int) -> bool:
	return int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN \
		and int(p["owner"]) == owner


# The Volcano's explicit eruption sweep — `FUN_0050e060` at phase 30, 0x50e552.
# NOT a notification: it sets the die bit itself and credits, with the same
# shaman exemption, and its block is a **6x6 offset half a cell** rather than a
# centred 7x7. The engine steps the packed coordinate back by 6 half-cells and
# then takes six single-cell steps, so the block is `cx-3 .. cx+2` by
# `cy-3 .. cy+2` (0x50e563, 0x50e577, 0x50e624).
func erupt(cx: int, cy: int, back: int, span: int,
		owner := Person.OWNER_NONE) -> int:
	var killed := 0
	for j in range(span):
		for i in range(span):
			for p in on_map_at(cx - back + i, cy - back + j):
				if spares(p, owner):
					continue
				p["flags"] = int(p["flags"]) | Person.FLAG_DIE
				credit(p, owner)
				killed += 1
	return killed


# Drain one turn of `sim/Spells.gd`'s `notices` array. Every entry in it is one
# `FUN_0044f2f0` call a live effect made this turn, plus the Volcano's sweep,
# so this is the whole people side of every land spell in one call.
func apply_notices(items: Array) -> int:
	var marked := 0
	for it in items:
		match String(it.get("kind", "")):
			"notify":
				marked += notify(int(it.get("flags", 0)), int(it["cx"]),
					int(it["cy"]), int(it["r"]),
					int(it.get("owner", Person.OWNER_NONE)))
			"erupt":
				marked += erupt(int(it["cx"]), int(it["cy"]),
					int(it.get("back", 3)), int(it.get("span", 6)),
					int(it.get("owner", Person.OWNER_NONE)))
	return marked


# =============================================================================
# DAMAGE  —  FUN_004da080 @0x4da080
# =============================================================================
#
#     if (!nodamage_cheat && (ignore_shield || !(person[+0x15] & 0x80))) {
#         dmg = amount
#         if (person[+0x16] & 8) dmg >>= DAT_005aa5b0        ; 1 by default
#         person[+0x6e] -= dmg
#         if (person[+0x2f] != -1 && attacker != -1) person[+0xb0] = attacker
#     }
#
# `+0x15 bit 0x80` and `+0x16 bit 8` are bytes 1 and 2 of the u32 at +0x14, so
# they are FLAG3_SHIELDED (0x8000) and FLAG3_BLOODLUST (0x80000). Magical
# Shield refuses damage outright; Bloodlust shifts what gets through right by
# `DAT_005aa5b0` — compiled 1, but constant.dat's BLOODLUST_HEALTH_X makes it
# 3 at runtime, so an EIGHTH gets through, not a half. Both are set by spells
# this project does not cast yet, and both are honoured here so that when it
# does, nothing changes.
#
# Credit only sticks to an OWNED victim from a NAMED attacker — a wild man
# killed by the sea has no killer, which is why FUN_004d5cf0 can safely read
# +0xb0 without a guard.
func damage(p: Dictionary, amount: int, attacker := Person.OWNER_NONE,
		ignore_shield := false) -> int:
	# SACRIFICE'S GUARD (OURS, sim/SacrificeSpell.gd): a shaman whose Sacrifice is
	# charging takes nothing from anyone, the shield-ignoring melee and falls
	# included. Central on purpose: every damage path ends here.
	if bool(p.get("sac_guard", false)):
		return 0
	if not ignore_shield and (int(p["flags3"]) & Person.FLAG3_SHIELDED) != 0:
		return 0
	var dmg := amount
	if (int(p["flags3"]) & Person.FLAG3_BLOODLUST) != 0:
		dmg = dmg >> bloodlust_shift
	p["health"] = int(p["health"]) - dmg
	if int(p["owner"]) != Person.OWNER_NONE and attacker != Person.OWNER_NONE:
		p["last_hit_by"] = attacker
	return dmg


# The force-lose branch's first act (FUN_00418e30 0x41905e..): every person on
# the owner's list loses his shield and bloodlust bits (`+0x14 &= ~0x8000`,
# `~0x80000`) and takes his own health as damage through
# `FUN_004da080(t, -1, (s16)t.6e, 1)` (no attacker, shield ignored); the normal
# death path then runs from his think. Returns how many were struck.
func kill_all_of(owner: int) -> int:
	var n := 0
	for p in list.duplicate():
		if int(p.get("owner", Person.OWNER_NONE)) != owner:
			continue
		p["flags3"] = int(p.get("flags3", 0)) \
			& ~(Person.FLAG3_SHIELDED | Person.FLAG3_BLOODLUST)
		p.erase("sac_guard")            # the level is lost: nothing protects her
		damage(p, int(p["health"]), Person.OWNER_NONE, true)
		n += 1
	return n


# FUN_004da0d0 @0x4da0d0 — credit without damage. The Swamp uses it: the
# victim is not hurt, it is swallowed, and the swamp's owner still gets the
# kill.
func credit(p: Dictionary, attacker: int) -> void:
	if int(p["owner"]) != Person.OWNER_NONE and attacker != Person.OWNER_NONE:
		p["last_hit_by"] = attacker


# The state change, with the engine's save-the-old-one (0x4d3a10):
#     person[+0x7d] = person[+0x2c] ; person[+0x2c] = new
# The death cry, FUN_004d5c70 on entering the dying state: 0x0f for the local
# player's shaman, 0x88 (En_Sv_die) for anyone else's, 0x10 for everybody
# else. Queued for Main to play at the person's position.
const SND_DIE_SHAMAN := 0x0f
const SND_DIE_ENEMY_SHAMAN := 0x88
const SND_DIE := 0x10
var sound_events: Array = []
# Callable(person) -> bool, installed by Main: does the sound system hold a
# pending or playing sound for this person (the engine's `+0x10 & 0x10`).
var sound_busy: Callable = Callable()


# FUN_004d2740's selectability bit: cleared on every entry (the angel keeps
# it), set - with a deselect - by the states in Person.NOT_SELECTABLE_STATES
# (0x29 not for the shaman), and without one by SINK / SWAMPED
# (NOT_SELECTABLE_KEEP_SEL). combat.md 22.6. State 0x25 is dead (no entrant,
# combat.md 23.4), so its think's phase-1 clear (0x4df4d0) never runs; the
# celebration's own clear is Celebration.gd's.
# FUN_004e2fe0's walking speed per subtype - the movement-class table's +0x04
# (Combat.SPEED, the same PATCHED bytes - constant.dat's P3CONST_*_SPEED, 17.6;
# copied because Combat needs People).
const SCATTER_WALK := {1: 40, 2: 70, 3: 59, 4: 58, 5: 66, 6: 55, 7: 58}
const SCATTER_TURNS := 12


func _state_selectability(p: Dictionary, s: int) -> void:
	if int(p.get("subtype", 0)) != Person.M_PERSON_ANGEL:
		p["flags2"] = int(p.get("flags2", 0)) & ~Person.FLAG2_NOT_SELECTABLE
	if Person.NOT_SELECTABLE_KEEP_SEL.has(s):
		p["flags2"] = int(p.get("flags2", 0)) | Person.FLAG2_NOT_SELECTABLE
		return
	if not Person.NOT_SELECTABLE_STATES.has(s):
		return
	if s == 0x29 and int(p.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN:
		return
	p["flags2"] = int(p.get("flags2", 0)) | Person.FLAG2_NOT_SELECTABLE
	p["selected"] = false                # FUN_00445750(p, 0, 0)


# The state-enter prologue's walking-speed roll (FUN_004d2740, 0x4d2876..0x4d28e2):
# unless the state's flags1 bit 0x02 is set, `+0x5f = base + rand % max(base >> 2, 1)`
# with base the subtype's movement-class word (`0x5a7b94 + 26*subtype`, the
# patched P3CONST_*_SPEED values, SCATTER_WALK), doubled under `+0x16 & 8`
# (bloodlust). One draw of the shared game RNG per such entry. Subtypes without
# a row here (the angel, whose speed is its own) neither draw nor change.
static func entry_speed_applies(subtype: int, state: int) -> bool:
	return SCATTER_WALK.has(subtype) and not Person.state_keeps_speed(state)


func roll_entry_speed(p: Dictionary) -> int:
	var base: int = int(SCATTER_WALK[int(p["subtype"])])
	var v: int = base + rand() % maxi(base >> 2, 1)
	if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		v *= 2
	return v


# Main._tick_units_people's on-the-point arms: 25 melee, 29 duel, the stun,
# the scatter, the sink, 0x29 the celebration (sim/Celebration.gd STATE).
# Literals: a preloaded script's constant is not a constant expression here.
# 0x1a STATE_STUNNED, 0x2b STATE_SCATTER, 2 STATE_SINK (sim/Person.gd).
const DRAWN_ON_POINT := {0x19: true, 0x1d: true, 0x1a: true, 0x2b: true, 2: true,
	0x29: true, 0x1f: true}


var ghost_melee: Array = []          # ghosts that entered melee, see set_state


func take_ghost_melee() -> Array:
	var out := ghost_melee
	ghost_melee = []
	return out


# FUN_004eee50, from the enter of state 0x23 (0x4d2fa8): the angle from the
# person to a point 0x4000 units from the LOCAL player's camera focus along
# `(bearing - 0xfc00) & 0x7ff` (= bearing + 0x400, 0x4eee91..0x4eee9f). The
# deltas are 16-bit, folded to signed at 0x8000 (0x4eeed7..0x4eeeed), and the
# angle is FUN_00586074(dx, -dy) & 0x7ff. DECODED.
static func face_camera_angle(px: int, py: int, focus: Vector2i, bearing: int) -> int:
	var t := Phys.move(focus.x & 0xffff, focus.y & 0xffff, (bearing - 0xfc00) & 0x7ff, 0x4000)
	var dx := (t.x - px) & 0xffff
	var dy := (t.y - py) & 0xffff
	if dx >= 0x8000:
		dx -= 0x10000
	if dy >= 0x8000:
		dy -= 0x10000
	return Phys.atan_engine(dx, -dy) & 0x7ff


# ...and where it writes (0x4eef03..0x4eef46; held to the exe by the
# face_camera oracle). With neither suppressing flag set: +0x57 only in
# heading mode (+0x0c & 0x80), +0x5d always, and the drawn facing +0x26 = the
# angle, or angle + 0x400 when it is flipped (+0x0c & 0x8000). With either
# flag set ([0x89c661] & 8 a network game, [0x98f746] & 0x10 playback) ONLY
# +0x26 is written, and with the bare angle.
static func face_camera_writes(p: Dictionary, a: int, suppressed: bool) -> void:
	var f := int(p.get("flags", 0))
	if suppressed:
		p["drawn"] = a
		return
	if (f & Person.FLAG_STEER_HEADING) != 0:
		p["panic_dir"] = a
	p["facing"] = a
	p["drawn"] = ((a + 0x400) & 0x7ff) if (f & 0x8000) != 0 else a


func _face_camera(p: Dictionary) -> void:
	if not camera_view.is_valid():
		return
	var cv: Array = camera_view.call()
	if cv.size() < 3:
		return
	# +0x3d/+0x3f; a cell-glide walker has no engine point, so his cell centre.
	var px := int(p.get("px", int(p.get("gx", 0)) * 512 + 256))
	var py := int(p.get("py", int(p.get("gy", 0)) * 512 + 256))
	face_camera_writes(p, face_camera_angle(px, py, cv[0], int(cv[1])), bool(cv[2]))


func set_state(p: Dictionary, s: int) -> void:
	if int(p["state"]) == s:
		return
	if int(p["state"]) == Person.STATE_STUNNED or int(p["state"]) == Person.STATE_SCATTER \
			or int(p["state"]) == Person.STATE_AREA_DEATH:
		_stun_leave_flags(p)
	# THE FIGHT STATES' ENTERS, FUN_00518480 (29, the duel) and FUN_005184e0
	# (25, the melee): `+0x0c |= 0x200 | 0x200000` (0x5184a5..0x5184b6,
	# 0x518524..0x518535) — the mover's arrival clamp and the SNAP, so a
	# fighter's facing jumps to every point the fight steers him at instead of
	# turning toward it at the movement class's rate (combat.md §29: the whole-
	# fight oracle's duel attacker ran due east on his first turn where ours
	# turned 0x100 and ran diagonally). The next state's enter prologue clears
	# both (`and [+0x0c], 0xfcdefddd` at 0x4d27eb); ours clears them on leaving
	# a fight state only, the one place this module sets them.
	# THE SCAN LATCH, 0x4d27bf..0x4d27d5: leaving a state whose second flag
	# byte has bit 0 (`0x5a6f7a + 5*prev & 1`: 10, the command executor, and
	# 25, the melee, among them) sets `+0x14 |= 0x800` — the enemy scan is due
	# at his next think epilogue whatever his +0x2e clock says
	# (Combat._scan_all consumes it; combat.md §29).
	var prev_st := int(p["state"])
	if prev_st != s and prev_st >= 0 and prev_st < Person.STATE_FLAGS1.size() \
			and (int(Person.STATE_FLAGS1[prev_st]) & 1) != 0:
		p["scan_latch"] = true
	var fight_bits := PersonMoverO.F_ARRIVE | PersonMoverO.F_SNAP
	if int(p["state"]) == 25 or int(p["state"]) == 29:
		p["flags"] = int(p.get("flags", 0)) & ~fight_bits
	if s == 25 or s == 29:
		p["flags"] = int(p.get("flags", 0)) | fight_bits
	p["prev_state"] = int(p["state"])
	p["state"] = s
	# The prologue's FUN_004a3940 (0x4d2837..0x4d2840): a state whose flag byte
	# lacks 0x10 clears the fight `+0x9d` (and `+0x89`) on entry — a fighter
	# who dies, or is taken out of a fight by any state change, is off it at
	# once, not at the fight's next collect. The fight creates set `+0x9d`
	# after their state change (duel 29 lacks the bit too).
	if s >= 0 and s < Person.STATE_FLAGS.size() \
			and (int(Person.STATE_FLAGS[s]) & Person.STATEFLAG_KEEPS_FIGHT_TARGET) == 0 \
			and int(p.get("fight", 0)) != 0:
		p["fight"] = 0
		# FightAudit: the fight's own list drops him at its next think (the
		# duel/melee pass of the NEXT turn), so until then a slot naming him
		# is the engine's order, not a ghost.
		p["fight_off_turn"] = turn_count
	# A state Main draws ON the engine point (a duel, a melee, the stun, the
	# scatter, the sink, the celebration) ends any walker draw: the walker's
	# interpolated point would otherwise be read in place of px/py for the whole
	# state (WalkCast.drop_drawn).
	if DRAWN_ON_POINT.has(s):
		WalkCast.drop_drawn(p)
	p.erase("keep_facing")          # the enter prologue's `and [+0x76], 0xf51f` drops +0x77 & 2
	p.erase(Person.RESERVED_TRAIN)         # ...and +0x76 & 0x800 (B-AIW "reserved for training")
	# FUN_004d47d0 from the prologue (0x4d284f): a state whose byte-0 flag 4 is
	# set gives up the standing slot (not the shaman's: type flag 4). The
	# re-form of the cell is skipped only for state 10 with no current command
	# (`(byte)queue[+0xa6] == 0`, 0x4d4814).
	if idle != null and p.has("stand") \
			and Person.state_releases_slot(s, int(p.get("subtype", 0))):
		idle.release(p, s != Person.STATE_IDLE or not (p.get("cmds", []) as Array).is_empty())
	_state_selectability(p, s)
	if entry_speed_applies(int(p.get("subtype", 0)), s):
		p["speed"] = roll_entry_speed(p)
	# A GHOST entering melee (25) never fights: the enter routine 0x5184e0
	# calls 0x4da170 (unhide) and then, on `+0x11 & 8` (FLAG2_GHOST), destroys
	# him (0x4ef180) and sets the LOCAL-0 player's `+0x93d |= 0x200` through
	# 0x4f2a50 - the bit HAS_BLUE_KILLED_A_GHOST (1129, 0x4f2a40) reads. The
	# duel's enter (0x518480, state 29) has no such test. Queued here and
	# drained by Main after the fights tick (removal inside a state change
	# would edit `list` under its iterators).
	if s == 25 and (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		ghost_melee.append(p)
	# Entering melee (25) or a duel (29) unmasks a spy (0x518541 / 0x5184c2,
	# spy.md 3): any fight drops the disguise.
	if (s == 25 or s == 29) and int(p.get("subtype", 0)) == Spy.SPY:
		Spy.unmask(p)
	p["state_sub"] = DEATH_TURNS if s == Person.STATE_DEATH else 0
	if s == Person.STATE_STAND_ASIDE:
		_face_camera(p)                      # 0x4d2fa8
	# A wild man handed back to his idle (a stun running out, the sink saved)
	# goes through the engine's enter routine: fresh sub-state, a walking-speed
	# draw, the first-turn flag.
	if wild != null and s == Person.STATE_WILD_IDLE and int(p["subtype"]) == Person.M_PERSON_WILD \
			and p.has("hunger"):
		wild.enter(p)
	if s == Person.STATE_DEATH:
		var snd := SND_DIE
		if int(p.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN:
			snd = SND_DIE_SHAMAN if int(p.get("owner", -1)) == 0 else SND_DIE_ENEMY_SHAMAN
		sound_events.append({"id": snd, "gx": int(p["gx"]), "gy": int(p["gy"])})
		# The rest of state 3's enter FUN_004d5c70 (0x4d5cb5..0x4d5cd3):
		# `+0x5f = 0`, HEALTH `+0x6e = 0` (an overkill does not leave him
		# negative), `+0x72 = 0`, `+0x0c |= 0x10000 | 0x100000` (dying, and
		# the state locked) — combat.md §29.
		p["speed"] = 0
		p["health"] = 0
		p["flags"] = int(p.get("flags", 0)) | 0x10000 | Person.FLAG_LOCKED
	# State 26's enter, inline at 0x4d2d74: `+0x5f = 0x6e`, `+0x70 = 0x40`, a
	# random heading `+0x57`, and the FLEE animation (`[0x5a6f12 + subtype*2]`
	# — the action table's row 25, 0x5a6d52 + 25*18 - 2). A stunned person
	# does not stand dazed: he RUNS, straight along that heading, for the 64
	# turns (_stun_run). Feedback, 2026-10-12, of people out of a burning hut:
	# "they didn't look like they were on fire and recovered far too quickly".
	# State 0x2b: the enter is the common prologue only (its speed roll is
	# above); the heading, speed, timer and flags are the FIRST THINK's
	# (scatter_think, FUN_004e2fe0 with +0x2d == 0). The point is seeded here
	# so Main draws him on it from the moment he enters. Until that think sets
	# the FLEE row the engine still shows his previous frame; Main's point draw
	# has no "previous walker frame", so he stands for that one turn (an empty
	# fanim draws nothing there).
	if s == Person.STATE_SCATTER:
		if String(p.get("fanim", "")) == "":
			p["fanim"] = "stand"
		if not p.has("px"):
			# Where he is DRAWN (the walker's sub-cell spot), not the cell
			# centre: everyone on the post's cell would otherwise stand inside
			# the fire model for the turn before the run starts.
			var ep: Vector2i = WalkCast.engine_pos(p)
			p["px"] = ep.x
			p["py"] = ep.y
	if s == Person.STATE_STAND_ASIDE:
		# 0x4d2f81: timer 0x18, speed 0, the stand animation -- row 4 with a load
		# on his back (`+0x78` set), else row 0 (FormationWalk._pose's names).
		p["state_timer"] = Person.STAND_ASIDE_TURNS
		p["speed"] = 0
		p["fanim"] = "stand_wood" if int(p.get("carrying", 0)) != 0 else "stand"
		p.erase("anim_frame")
	if s == Person.STATE_STUNNED:
		p["state_timer"] = STUN_TURNS
		p["speed"] = 0x6e
		p["panic_dir"] = rand() & 0x7ff
		_stun_enter_flags(p)
	if s == Person.STATE_SINK:
		_sink_enter(p)
	if s == Person.STATE_ZAPPED:
		# State 0x2c's enter arm (jump table 0x4d3134 entry 0x2b, 0x4d30a0):
		# `+0x5f = 0` and `+0x0c |= 0x100000` - LOCKED for the 18 turns of the
		# zap. The lock is what lets a struck man DIE when something else
		# would change his state first: the burn's eject (0x408b24) and every
		# other `+0x0e & 0x10` test leave a locked state alone. Lightning on a
		# guard tower burns it and strikes its occupant; the burn throws him
		# out 8 turns in, and without the lock our eject stunned him back to
		# life (docs/engine/decodes/lightning_tower.md).
		p["speed"] = 0
		p["flags"] = int(p.get("flags", 0)) | Person.FLAG_LOCKED


# =============================================================================
# THE PER-TURN UPDATE
# =============================================================================
#
# FUN_004ec6f0's loop, then the slice of FUN_004d32b0 whose handlers this
# project has read. The order is the engine's: the health/death check
# (FUN_004d43a0) runs AFTER the state handler, gated on a per-state flags
# table, and the spell-status countdowns run after that.
var _world = null


# =============================================================================
# THE WILD MAN — sim/Wild.gd is his state machine and walker; this is the
# wiring that gives it the roster, the cell index, the trees and the sounds.
# =============================================================================
var wild = null                       # sim/Wild.gd
var idle = null                       # sim/Idle.gd — the standing slots (set_state's release)
# () -> [focus: Vector2i engine units (local player +0x24/+0x26), bearing
# (+0x32, 2048ths), suppressed: bool (a network game, [0x89c661] & 8, or
# playback, [0x98f746] & 0x10)]. Set by Main.
var camera_view: Callable = Callable()
# The shared walking half (sim/PersonMover.gd, FUN_004e6d00): the wild man's,
# the stunned run's, a formation member's and a dancer's. One instance; the
# wild machine owns its configuration (Main sets `wild.buildings` / `no_go`).
var mover = null
# Combat.person_motion: a fighter's mover / thrown flight in his own think slot.
var fight_motion: Callable = Callable()
# The prologue's slide bit and slide for everyone else (sim/MoverPass.gd:
# FUN_004e9050 + FUN_004e6d00's 0x80000 branch, 0x4d32cd / 0x4d32d6).
var mover_pass = null
var prison = null                     # sim/Prison.gd — state 0x2a
var loading_level := false            # true while the level file's people are made
var vseed := 0x2d1b                   # the VISUAL rng [0x89bc72] — OURS, its seed
# Things a wild man can stare at that are not people: stone heads (thing type 5
# subtype 9), by cell; vehicles (type 4, the airship is subtype 3) through the
# two callables Main installs. A busy id is a person's `thing`, or one of these
# ranges (a wild man's +0x72 is a 16-bit thing index; ours is wider).
var construction = null               # sim/Construction.gd — the trees he eats from
var cgt = null                       # sim/CantGetThere.gd (state 0x21)
var arma = null                      # sim/Armageddon.gd (state 0x27)
var heads_at: Callable = Callable()   # (cx, cy) -> bool: a stone head stands there
var vehicles_at: Callable = Callable()    # (cx, cy) -> [{"thing", "tkind": 4, "tsub"}]
var vehicle_pos: Callable = Callable()    # (vehicle id) -> Vector2i engine pos | null
const WILD_TREE_BASE := 0x10000       # + gy*128 + gx
const WILD_HEAD_BASE := 0x20000
const WILD_VEH_BASE := 0x30000
const WILD_PLANT_BASE := 0x40000      # a plant bitten by a wild man (+ gy*128 + gx)
# Extra scenery on a cell beyond Construction's trees and plants, in list order:
# (cx, cy) -> [[5, subtype, +0x88], ...] (stone heads, pillars, portals ...).
# Main installs it; unset, only trees and plants exist.
var scenery_extra_at: Callable = Callable()


# The visual rng: the shared LCG on its own seed, never the sim's.
func _vrng() -> int:
	var v: int = (vseed * 0x24a1 + 0x24df) & 0xffffffff
	vseed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return vseed


func _wire_wild() -> void:
	var w = WildO.new()
	wild = w
	w.people = self
	w.rand = Callable(self, "rand")
	w.vrand = Callable(self, "_vrng")
	# `person[+0x10] & 0x10`: Main installs `sound_busy` (SfxPlayer.has_sound);
	# without it the raw flags2 bit (the old turn-count stand-in) is read.
	# Bound methods, not lambdas: a lambda here captures self and is stored on
	# the Wild this People owns — a cycle RefCounted never frees (2026-11-18).
	w.h_snd_busy = Callable(self, "_wild_snd_busy")
	w.h_sound = Callable(self, "_wild_sound")
	w.h_row = Callable(self, "_wild_row")
	w.h_anim = Callable(self, "_wild_anim")
	w.h_pose = Callable(self, "_wild_pose")
	# FUN_004e9dd0: straight-line steering at a point.
	w.h_steer = Callable(self, "_wild_steer")
	# FUN_004a79f0(tree, -1, -1): the bite he takes out of the tree.
	w.h_wood = Callable(self, "_wild_wood")
	w.h_cell_things = Callable(self, "_wild_things_at")
	w.h_thing_pos = Callable(self, "_wild_thing_pos")
	w.h_cell_class = Callable(self, "_wild_cell_class")
	w.h_tree_at = Callable(self, "wild_food_at")
	w.h_berth_at = Callable(self, "_wild_berth_at")
	w.h_standable = Callable(w, "standable")
	# A slid person got control back (FUN_004e9160): unless locked a WILD man
	# re-enters his idle (Wild's own hook); anyone else is already in the state
	# that was walking him and the slide cleared the flags, so nothing re-enters.
	mover = w.mover


# Everything on one cell that a wild man might meet: stone heads and airships
# first (always stared at), then the people.

# --- Wild's hooks (People._wire_wild binds these; see the cycle note there) ---

# `person[+0x10] & 0x10`: Main installs `sound_busy` (SfxPlayer.has_sound);
# without it the raw flags2 bit (the old turn-count stand-in) is read.
func _wild_snd_busy(p) -> bool:
	if sound_busy.is_valid():
		return bool(sound_busy.call(p))
	return (int(p.get("flags2", 0)) & 0x10) != 0


func _wild_sound(p, id: int) -> void:
	# "person": Main attaches the sound to him while the sample plays.
	sound_events.append({"id": id, "gx": int(p["gx"]), "gy": int(p["gy"]), "person": p})


func _wild_row(p, row: int) -> void:
	var a: int = int(WildO.ROW_ANIM.get(row, 0xffff))
	if a != 0xffff:
		p["wild_anim"] = a


func _wild_anim(p, a: int) -> void:
	if a != 0xffff:
		p["wild_anim"] = a


func _wild_pose(p) -> void:
	p["wild_anim"] = WildO.pose_anim(p)


func _wild_steer(p, x: int, y: int) -> void:
	p["dest"] = Vector2i(x, y)
	p["flags"] = (int(p["flags"]) & ~WildO.F_ANGLE) | WildO.F_STEER


func _wild_wood(p, d: int) -> void:
	var id := int(p["busy"])
	if construction != null and id >= WILD_PLANT_BASE:
		# FUN_004a79f0(plant, -1, -1): 100 -> 99 < 100, deleted, no regrowth.
		var pc := id - WILD_PLANT_BASE
		construction.eat_plant(Vector2i(pc & 127, pc >> 7))
	elif construction != null and id >= WILD_TREE_BASE and id < WILD_HEAD_BASE:
		var c := id - WILD_TREE_BASE
		construction.tree_delta(Vector2i(c & 127, c >> 7), d, -1)


func _wild_cell_class(x: int, y: int) -> int:
	return _world.terrain_class((x >> 9) & 127, (y >> 9) & 127) if _world != null else 0


func _wild_berth_at(cx: int, cy: int) -> Array:
	if _world == null:
		return [0, false]
	var cls: int = _world.terrain_class(cx, cy)
	if (int(PopWorld.CLASS_FLAGS[cls]) & 0x3c) == 0:
		return [cls, false]
	return [cls, _world.dock_flag(cx, cy)]

func _wild_things_at(cx: int, cy: int) -> Array:
	var out: Array = []
	if heads_at.is_valid() and bool(heads_at.call(cx, cy)):
		out.append({"thing": WILD_HEAD_BASE + cy * 128 + cx, "tkind": 5, "tsub": 9})
	# FUN_004d66e0 walks the cell's thing list from its HEAD
	# (`[0x8a03ea + cell*16]`, next `+0x20`, 0x4d67b9..0x4d6841), and every
	# place / relink pushes a thing on that head (FUN_004ee470 / FUN_004ee580,
	# mover.md §6.2): the NEWEST ARRIVAL comes first. `_cells` keeps arrival
	# order oldest first, so the people and vehicles are walked by their link
	# stamp, newest first (exe_lockstep.md L3-1: level 3's turn-8 meet took
	# the oldest man on the cell where the exe takes the newest). A stone head
	# carries no stamp here and stays first - a departure only where a head
	# shares a cell with a person who arrived before it was made.
	var rest: Array = []
	if vehicles_at.is_valid():
		rest.append_array(vehicles_at.call(cx, cy))
	var here = cell_people(cx, cy)
	if here != null:
		for q in here:
			if not bool(q.get("dead", false)):
				rest.append(q)
	rest.sort_custom(func(a, b): return int(a.get("link", 0)) > int(b.get("link", 0)))
	out.append_array(rest)
	return out


# FUN_00404c80, 0x404e5e..0x404e93: after a dwelling BIRTH (a brave made) the
# head of the wild-man list is put into state 3 (death) unless he is in state
# 0x20, FIXED (`+0x7f & 2`, the field `p["fixed"]`, which FIX_WILD_IN_AREA
# sets — the AI half is not here), or LOCKED. Every birth costs the map one
# wild man; a fixed head means nobody is taken. Returns the victim or null.
func hut_birth_takes_wild():
	for q in list:
		if int(q["subtype"]) != Person.M_PERSON_WILD or bool(q.get("dead", false)):
			continue
		# `list` is creation order, the census' link order: the first is the head.
		if int(q["state"]) == 0x20 or bool(q.get("fixed", false)) \
				or (int(q.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
			return null
		set_state(q, Person.STATE_DEATH)
		return q
	return null


# Cell flag 0x2 on a cell: FUN_0044fad0 over the same scenery lists the wild
# man's tree search reads (vehicles.md 13.1).
func cell_obstacle(cx: int, cy: int) -> bool:
	var things: Array = []
	if construction != null:
		for e in construction.scenery_list_at(Vector2i(cx, cy)):
			things.append(e["t"])
	if scenery_extra_at.is_valid():
		for t in scenery_extra_at.call(cx, cy):
			things.append([int(t[0]), int(t[1])])
	return CellObstacle.holds_obstacle(things)


# FUN_004d48e0's per-cell test. Gate: cell flag 0x2 (an OBSTACLE scenery thing
# on the list, FUN_0044fad0 / sim/CellObstacle.gd); then the FIRST food scenery
# (row flag 1: trees 1..6, plants 7/8) in list order. A plant therefore counts
# only on a cell that also holds an obstacle. Returns the busy id, 0 for none.
func wild_food_at(cx: int, cy: int) -> int:
	var things: Array = []
	var kinds: Array = []
	if construction != null:
		for e in construction.scenery_list_at(Vector2i(cx, cy)):
			things.append(e["t"])
			kinds.append(String(e["kind"]))
	if scenery_extra_at.is_valid():
		for t in scenery_extra_at.call(cx, cy):
			things.append([int(t[0]), int(t[1])])
			kinds.append("extra")
	var i: int = CellObstacle.first_food(things)
	if i < 0:
		return 0
	var cell := cy * 128 + cx
	return (WILD_PLANT_BASE if kinds[i] == "plant" else WILD_TREE_BASE) + cell


# Where a busy id stands (engine units), or null when it is gone.
func _wild_thing_pos(id: int) -> Variant:
	if id >= WILD_PLANT_BASE:
		var pc := id - WILD_PLANT_BASE
		if construction != null and construction.plants.has(Vector2i(pc & 127, pc >> 7)):
			return Vector2i((pc & 127) * 512 + 256, (pc >> 7) * 512 + 256)
		return null
	if id >= WILD_VEH_BASE:
		return vehicle_pos.call(id - WILD_VEH_BASE) if vehicle_pos.is_valid() else null
	if id >= WILD_HEAD_BASE:
		var h := id - WILD_HEAD_BASE
		return Vector2i((h & 127) * 512 + 256, (h >> 7) * 512 + 256) \
			if heads_at.is_valid() and bool(heads_at.call(h & 127, h >> 7)) else null
	if id >= WILD_TREE_BASE:
		var c := id - WILD_TREE_BASE
		if construction != null and int(construction.trees.get(Vector2i(c & 127, c >> 7), 0)) > 0:
			return Vector2i((c & 127) * 512 + 256, (c >> 7) * 512 + 256)
		return null
	if id <= 0:
		return null
	for q in list:
		if int(q["thing"]) == id:
			return Vector2i(int(q["px"]), int(q["py"])) \
				if not bool(q.get("dead", false)) and q.has("px") \
				else (Vector2i((int(q["gx"]) << 9) + 256, (int(q["gy"]) << 9) + 256)
					if not bool(q.get("dead", false)) else null)
	return null


# True while the wild machine owns this person: a wild man in one of his own
# states, on the ground, in nobody's hands and in no fight.
func _wild_live(p: Dictionary) -> bool:
	if wild == null or _world == null or int(p["subtype"]) != Person.M_PERSON_WILD:
		return false
	if not p.has("hunger") or bool(p.get("thrown", false)) or int(p.get("held", 0)) != 0 \
			or int(p.get("fight", 0)) != 0 or bool(p.get("dead", false)):
		return false
	return true


func _wild_physics(p: Dictionary) -> void:
	if not _wild_live(p):
		return
	# The attached sound ends (Main sets `snd_end` when the sample starts).
	if (int(p.get("flags2", 0)) & 0x10) != 0 and turn_count >= int(p.get("snd_end", 0)):
		p["flags2"] = int(p["flags2"]) & ~0x10
	if not WILD_STATES.has(int(p["state"])):
		return
	wild.world = _world
	# A landing ("settle", Main) erases a thrown person's px/py; a wild man the
	# wild machine owns again needs one (the second 'px' script error of
	# level 2025: `_wild_physics` read it on every turn after a fireball knock).
	if not p.has("px") or not p.has("py"):
		p["px"] = (int(p["gx"]) << 9) + 256
		p["py"] = (int(p["gy"]) << 9) + 256
	p["opx"] = int(p["px"])
	p["opy"] = int(p["py"])
	wild.physics(p)


const WILD_STATES := [WildO.S_IDLE, WildO.S_EAT_WALK, WildO.S_DRINK_WALK, WildO.S_EAT,
	WildO.S_DRINK, WildO.S_STARE]


# Called with each person's creation serial just before his think (see turn).
var think_hook: Callable = Callable()
# Called with each live person right after his state handler, inside his own
# think (see turn; Main._person_think).
var person_think: Callable = Callable()
# sim/BattleAlarm.gd (Main wires it): FUN_004da2a0, the think epilogue's
# sighting hook (0x4d3b5a), for every OWNED person after the health check.
var battle_alarm = null


func turn(_w = null) -> Array:
	turn_count += 1
	events.clear()
	_world = _w
	# 0x4ec717, the per-player walk that steps the grief timer down by one and
	# stops at zero. It runs at the top of the game turn, before the things.
	for i in range(TRIBES):
		if grief[i] > 0:
			grief[i] = grief[i] - 1
	# A copy, because a death or a conversion mutates `list` - and NEWEST
	# FIRST, the live list's walk order (turn_order.md §1).
	for p in ThingOrder.newest_first(list):
		# The other things on the one live list that are NEWER than this person
		# (a tornado funnel, its victims) have thought by now: `think_hook` is
		# Tornado.run_until, so a person it picks up here is already in state
		# 24 when his turn comes and takes no ordinary think (turn_order.md 8d).
		if think_hook.is_valid():
			think_hook.call(int(p.get("order", 0)))
		trace_who = p
		if bool(p.get("dead", false)):
			continue
		# `if (t[+0x2c] != 0)` — state 0 things are skipped entirely.
		if int(p["state"]) == Person.STATE_NONE:
			continue
		p["phase"] = (int(p["phase"]) + 1) & 0xff
		# The two PULSE bits (`+0x0c & 0x2004`, idle_movement.md 17.2) are set
		# from outside his think and cleared at its foot (0x4d3ce7..0x4d3cf0).
		# `pulse` is what THIS think sees - the sim/Idle.gd gates (state 17 /
		# 19) run after this loop in the same turn and read it here.
		p["pulse"] = int(p["flags"]) & Person.FLAG_PULSES
		# FUN_004eefd0, from the think prologue (0x4d42e8): knocked, ground
		# moved, sliding or `+0x0c & 0x400000` -> FUN_004e9b40: the sidestep
		# (0x800) and foot-escape (0x20000000) bits off, the steer bit 0x1000
		# on, +0x61 and +0x66 zeroed. So a man the land edit has pulsed
		# re-steers on this turn's mover pass whatever his turn's beat (level
		# 3's converts beside the flatten, turn 25).
		if (int(p["flags"]) & 0x482004) != 0:
			p["flags"] = (int(p["flags"]) & ~(0x800 | 0x20000000)) | 0x1000
			if p.has("side_t"):
				p["side_t"] = 0
			if p.has("blocked"):
				p["blocked"] = 0
		# The re-think bit (+0x0c & 0x10) is consumed at the TOP of the person's
		# own think (FUN_004d42a0, 0x4d434f) - except for a LOCKED person
		# (+0xe & 0x10), who carries it until something else clears it.
		if not bool(p.get("locked", false)):
			p.erase("rethink")
		# ...and the mover's re-route request, raised last turn, is served here
		# before he moves again (FUN_004d42a0's tail, B-MV7).
		if mover != null:
			mover.consume_reroute(p)
		# +0x7e, the cheer countdown (0x4d4356..0x4d4365: `if (+0x7e) --+0x7e`,
		# FUN_004d3ea0 at zero, the state's own animation again). Ours keeps a
		# boarding hop in `hop` (Vehicles) and the cheer in `cheer7e`.
		var c7e := int(p.get("cheer7e", 0))
		if c7e > 0:
			if c7e <= 1:
				p.erase("cheer7e")
			else:
				p["cheer7e"] = c7e - 1
		# FUN_0051fed0, the target claim's decay (4d32c4): the bits a picker
		# left on him (TargetPick, firewarrior.md section 4).
		if int(p.get("claim", 0)) != 0:
			TargetPick.decay(p, (int(p["phase"]) & 1) == 1)
		# The slide bit (FUN_004e9050, 0x4d32cd) and the slide (0x4d32d6) for
		# anyone no other mover owns (sim/MoverPass.gd, mover_pass.md).
		if mover_pass != null:
			mover_pass.world = _w
			mover_pass.turn(p)
		# A fighter's person physics, at the top of his think (0x4d32d6):
		# Combat.person_motion (combat.md §29).
		if fight_motion.is_valid():
			fight_motion.call(p)
		_wild_physics(p)
		_state_turn(p)
		# THE REST OF HIS THINK, in this same slot of the walk (rng_parity.md
		# §5): the engine runs ONE think per thing, newest first, and the parts
		# of a person's turn that live outside this module (Idle's states 17
		# and 19, the rite order, ...) are called here by Main's hook rather
		# than in passes of their own after the walk — so two people draw from
		# the game RNG in the engine's order, not grouped by subsystem.
		if person_think.is_valid() and not bool(p.get("dead", false)):
			person_think.call(p)
		# The charge-cry mark `+0x1e` is a 16-turn countdown: the person think
		# FUN_004d32b0 ends every state on one join, `if (+0x1e) +0x1e--`
		# (0x4d3ae1..0x4d3aea; combat.md §15.1).
		var cm: int = int(p.get("charge_mark", 0))
		if cm > 0:
			p["charge_mark"] = cm - 1
		if bool(p.get("dead", false)):
			continue
		_health_turn(p, _w)
		if bool(p.get("dead", false)):
			continue
		# The epilogue's owned-person block (0x4d3b34: owner != 0xff) ends with
		# the battle alarm's sighting hook, before the hypnosis expiry 0x4d92b0.
		if battle_alarm != null and int(p["owner"]) >= 0:
			battle_alarm.spot(p)
		_hypno_turn(p)
		if bool(p.get("dead", false)):
			continue
		Spy.think(p)                    # 0x4d3346: the disguise countdown
		_status_turn(p)
		_puff_turn(p)
		p["flags"] = int(p["flags"]) & ~Person.FLAG_PULSES    # the think's foot
	if cgt != null:
		cgt.end_of_turn()          # the route failure cache ages here (FUN_004ec390)
	if rng_trace_on and turn_count <= rng_state_turns:
		for q in ThingOrder.newest_first(list):
			var st = q.get("stand", null)
			print("PST t=%d #%d %d o%d s%d sub%s pos(%d,%d) cell(%d,%d)" % [turn_count,
				int(q.get("thing", 0)), int(q["subtype"]), int(q["owner"]), int(q["state"]),
				str(st["sub"]) if st is Dictionary else "-", int(q.get("px", -1)),
				int(q.get("py", -1)), int(q["gx"]), int(q["gy"])])
	trace_who = null
	return events


# FUN_004eeff0, the drown predicate, at cell resolution. Its land test
# FUN_0044f980 is finer than a cell — shore classes consult an 8x8 coverage
# bitmap at 0x5aa32e — but at a cell CENTRE (row 3, bit 3) every one of the
# fourteen shore bitmaps reads water and only class 0 reads land, so for a
# person standing on a cell centre the test is exactly World.is_walkable.
# The angel's movement class (19) carries flag 2 and cannot drown.
# `clear_grace`: this is the health check's own test, which clears the
# unload's grace bit when he is on land (drown_verdict); other askers only ask.
func drowns(p: Dictionary, w, clear_grace := false) -> bool:
	if int(p["subtype"]) == Person.M_PERSON_ANGEL or bool(p.get("sac_guard", false)):
		return false
	if int(p.get("held", 0)) != 0:
		return false
	# FUN_004eeff0's two physics guards (unit-state-visuals.md C.1): nobody
	# drowns while UNDER PHYSICS (`+0x0c & 0x80000`, thrown) or while ABOVE
	# THE GROUND (`+0x41 > FUN_0044e940`). Without them a Blast victim began
	# to sink in mid-air and the sink was never drawn — he was still drawn
	# flying — so he just died (2026-10-11: "it died correctly but I
	# didn't see the drowning animation").
	if bool(p.get("thrown", false)):
		return false
	if p.has("pz") and p.has("px") \
			and int(p["pz"]) > Phys.ground_at(w, int(p["px"]), int(p["py"])):
		return false
	# A person with an engine position (a wild man; a follower in a slot) is
	# asked at his POINT: FUN_0044f980 reads the shore class's 8x8 coverage
	# bitmap, so the land half of a berth is land (a wild man the step test lets
	# kneel there must not sink) — at a cell centre this is is_walkable, below.
	var pt: Vector2i
	if p.has("px") and p.has("py"):
		pt = Vector2i(int(p["px"]) & 0xffff, int(p["py"]) & 0xffff)
	elif p.has("sub") and p["sub"] is Vector2:
		# A cell-quantised walker (no engine point) is asked at where he
		# STANDS: the cell centre plus his standing offset `sub` (Main). The
		# engine has only the point; asking the centre drowned a man stopped
		# on the land half of a coast cell (QUEUE 2s2).
		pt = sub_point(p)
	elif w.has_method("terrain_class"):
		pt = Vector2i(int(p["gx"]) * 512 + 256, int(p["gy"]) * 512 + 256)
	else:
		return not w.is_walkable(int(p["gx"]), int(p["gy"]))
	if not w.has_method("terrain_class"):
		return not w.is_walkable((pt.x >> 9) & 127, (pt.y >> 9) & 127)
	var cls: int = w.terrain_class((pt.x >> 9) & 127, (pt.y >> 9) & 127)
	return drown_verdict(p, cls, pt.x, pt.y, clear_grace)


# The tail of FUN_004eeff0 (0x4ef04b..0x4ef0e4) at a point of class `cls`.
# Land: no, and `+0x10 & 0x1000000` (`unload_grace`, set only by the unload
# FUN_004659d0 at 0x465a72) is CLEARED (0x4ef0e4) — when `clear_grace`, i.e.
# when this is the health check's own test. Water: every spawned person has
# `+0x10 & 0x800000` (0x4d5a23; the angel clears it and never gets here), so
# he drowns unless aboard (handled above) or the cell is a COAST class
# (`& 0x3c`, 0x4ef0bc) and he still carries the unload's grace. Oracle
# `drown_test` (test_oracle_drown_test).
static func drown_verdict(p: Dictionary, cls: int, x: int, y: int, clear_grace := false) -> bool:
	if PopWorld.class_land_at(cls, x, y):
		if clear_grace:
			p.erase("unload_grace")
		return false
	if bool(p.get("unload_grace", false)) \
			and (int(PopWorld.CLASS_FLAGS[cls & 15]) & PopWorld.CLASS_COAST) != 0:
		return false
	return true


# The engine point of a cell walker standing at offset `sub` (cells from his
# cell's centre).
static func sub_point(p: Dictionary) -> Vector2i:
	var so: Vector2 = p["sub"]
	return Vector2i((int(round((float(p["gx"]) + so.x) * 512.0)) + 256) & 0xffff,
		(int(round((float(p["gy"]) + so.y) * 512.0)) + 256) & 0xffff)


# STATE 2, SINK — DROWNING. DECODED 2026-10-21 (docs/engine/decodes/
# knockback_recovery.md §3, D3DPopTB.exe).
#
# ENTER (FUN_004d2740 case 2): FUN_004ef100 (+0x10 |= 0x80, speed 0,
# +0x0c |= 0x10002), speed +0x5f = 0, the animation `[0x5a6f24 + 2*subtype]`
# through FUN_004d4040 — wild 1, brave..firewarrior 156..160, shaman 26: the
# action table's row 25, the FLEE run, so a drowning man thrashes rather than
# stands — sound event 0x11 (SND_EVENT_DROWN, FUN_0048a050), a SPLASH
# (effect 7/0x41, whose own create plays W_SPLASH) at his feet, and the LOCK
# +0x0c |= 0x100000. The anim setter FUN_004ee700 raises +0x35 & 0x100, so
# the enter's closing FUN_004d3ea0 (which would pick STAND at speed 0) is
# skipped.
#
# PER TURN (FUN_004d5b60): FUN_004eec80 aims his heading +0x57 (below); then
# `a = FUN_00465580(pos, +0x57)` — the cell class's LANDWARD heading
# (`((dir + 4) & 7) << 8`, World.landward_heading) on a shore class, his
# heading in open sea — and he drifts 0x28 = 40 units at `a + 0x400`, i.e.
# AWAY from the land (FUN_004e6a70 + FUN_004ee580). Then FUN_004ef140(P,
# type+0x06 = -16, type+0x08 = -256): land at his POINT (FUN_0044f980) saves
# him — the default state, the lock cleared; else z += -16, and at -256 he
# dies (state 3). Every subtype's type record holds -16 / -256: 16 turns.
#
# THE AIM, FUN_004eec80 (DECODED, oracle d1_drown_aim; knockback_recovery.md
# §3.1): the open-sea heading points at a spot 0x4000 units from the OWNER's
# camera focus (player +0x24, along bearing +0x32 + 0x400 — toward the viewer,
# so he drifts AWAY from the camera, up the screen). A computer player's view
# record is never written (every writer indexes the local player), so it stays
# zero from the level clear 0x429ff0 — and a save load restores it verbatim
# (the snapshot 0x89d178.. holds the player records), so it is zero there too:
# his drowners aim at (0, 0xc000). An unowned person keeps his drawn facing.
# `view_of(owner)` -> [x, y, z, bearing] is that record; Main wires the local
# player's camera, and unwired every record is the zero one.
#
# A GHOST (+0x10 & 0x800) does not sink: FUN_004ef100, the enter's first call,
# destroys him instead (FUN_004ef180 -> FUN_004d4b50: ghost-die sound 0x22 and
# vanish effect 7/0x20), and the enter's tail still runs on the freed record —
# the drown cry and the splash are requested at his point (0x4d2965..0x4d29a3
# test nothing).
const AIM_REACH := 0x4000
var view_of: Callable = Callable()


# FUN_004eec80 as a pure function, every branch (held to d1_drown_aim case for
# case). `view` = the owner's [x, y, z, bearing]. Returns [+0x57 dword,
# +0x26, +0x0c] after the call; `net` is [0x89c661] & 8, `playback`
# [0x98f746] & 0x10 — in either the camera is not synced, so only the drawn
# facing moves.
static func drown_aim_core(owner: int, x: int, y: int, face26: int, c0c: int,
		c57: int, view: Array, net: bool, playback: bool) -> Array:
	var h := face26
	if owner != Person.OWNER_NONE and owner != 0xff:
		var pt := Phys.move(int(view[0]) & 0xffff, int(view[1]) & 0xffff,
			(int(view[3]) + 0x400) & 0x7ff, AIM_REACH)
		h = Phys.atan_engine(Phys.s16(pt.x - x), -Phys.s16(pt.y - y)) & 0x7ff
	if not net and not playback:
		return [(c57 & ~0xffff) | (h & 0xffff), face26, c0c | 0x1080]
	return [c57, h, c0c]


func drown_aim(p: Dictionary) -> int:
	var o := int(p.get("owner", Person.OWNER_NONE))
	var view: Array = [0, 0, 0, 0]
	if o != Person.OWNER_NONE and view_of.is_valid():
		view = view_of.call(o)
	return int(drown_aim_core(o, int(p["px"]), int(p["py"]), int(p.get("facing", 0)),
		0, 0, view, false, false)[0]) & 0x7ff


const SINK_STEP := -16
const SINK_FLOOR := -256
const SINK_DRIFT := 0x28
const SND_DROWN := 0x11


func _sink_enter(p: Dictionary) -> void:
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		# FUN_004ef100's test of bit 8 of the flag byte (0x4ef107): a ghost is destroyed, and the
		# enter carries on — cry and splash below — on the freed record.
		var killer: int = int(p.get("last_hit_by", Person.OWNER_NONE))
		remove(p)
		events.append({"kind": "death", "person": p, "killer": killer,
			"shaman": false, "ghost": true})
	p["z"] = 0
	p["speed"] = 0
	p["fanim"] = "flee"
	p["flags"] = int(p.get("flags", 0)) | Person.FLAG_LOCKED
	if not p.has("px") or not p.has("py"):
		var sp := sub_point(p) if p.get("sub") is Vector2 \
			else Vector2i((int(p["gx"]) << 9) + 256, (int(p["gy"]) << 9) + 256)
		p["px"] = sp.x
		p["py"] = sp.y
		p["sink_seeded"] = true
	sound_events.append({"id": SND_DROWN, "gx": int(p["gx"]), "gy": int(p["gy"]),
		"person": p})
	events.append({"kind": "sink", "person": p, "x": int(p["px"]), "y": int(p["py"])})


# FUN_00465580, then the 40-unit step's angle (0x4d5b8d..0x4d5ba7).
static func sink_drift_heading(w, x: int, y: int, heading: int) -> int:
	var o: int = -1
	if w != null and w.has_method("orientation"):
		o = int(w.orientation((x >> 9) & 127, (y >> 9) & 127))
	var a := PopWorld.landward_heading(o) if o >= 0 else (heading & 0x7ff)
	return (a + 0x400) & 0x7ff


# FUN_0044f980 at the person's point (the shore class's 8x8 coverage bitmap).
func _sink_on_land(p: Dictionary) -> bool:
	if _world == null:
		return false
	var x := int(p["px"])
	var y := int(p["py"])
	if _world.has_method("terrain_class"):
		return PopWorld.class_land_at(_world.terrain_class((x >> 9) & 127, (y >> 9) & 127), x, y)
	return _world.is_walkable((x >> 9) & 127, (y >> 9) & 127)


func _sink_turn(p: Dictionary) -> void:
	if not p.has("px") or not p.has("py"):
		var sp := sub_point(p) if p.get("sub") is Vector2 \
			else Vector2i((int(p["gx"]) << 9) + 256, (int(p["gy"]) << 9) + 256)
		p["px"] = sp.x
		p["py"] = sp.y
		p["sink_seeded"] = true
	var a := sink_drift_heading(_world, int(p["px"]), int(p["py"]), drown_aim(p))
	var o := Phys.move(int(p["px"]), int(p["py"]), a, SINK_DRIFT)     # FUN_004e6a70
	p["px"] = o.x
	p["py"] = o.y
	move_to(p, (int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)
	if _sink_on_land(p):
		# 0x4d5c2a: the lock cleared, then the default state.
		p["flags"] = int(p.get("flags", 0)) & ~Person.FLAG_LOCKED
		set_state(p, Person.idle_state(int(p["subtype"])))
		p["z"] = 0
		p["fanim"] = ""
		if bool(p.get("sink_seeded", false)):
			p.erase("sink_seeded")
			# ...but not from under the flight driver. A sinking person is
			# LOCKED, so a knock (a fireball's landing: FireWarriors._knock ->
			# Tornado.launch) keeps his sink state and both run; when the drift
			# or the flight carries him onto land this exit fires while
			# Tornado._flight_turn still reads px/py every turn until he settles
			# (L16 hands-off 2026-11-22: 788 'px' errors, docs/audit/
			# winnability-recheck-2026-11.md §7.5). The engine's person always
			# has a position; ours drops it only to hand him back to the cell
			# walker, which the landing (Main._settle_drops_point) does anyway.
			if not bool(p.get("thrown", false)):
				p.erase("px")
				p.erase("py")
		return
	p["z"] = int(p.get("z", 0)) + SINK_STEP
	if int(p["z"]) <= SINK_FLOOR:
		set_state(p, Person.STATE_DEATH)


# The handled slice of the think's 44-way switch on `+0x2c`.
func _state_turn(p: Dictionary) -> void:
	match int(p["state"]):
		Person.STATE_SINK:
			_sink_turn(p)
		Person.STATE_DEATH:
			# case 2 -> FUN_004d5cf0: `if (+0x2d) { +0x2d--; return; }` then
			# the bookkeeping and the destroy.
			if int(p["state_sub"]) > 0:
				p["state_sub"] = int(p["state_sub"]) - 1
				return
			_die(p)
		Person.STATE_STUNNED:
			# case 0x19 -> 0x4d3832: `--+0x70`, and on the sign the person's
			# own default state (FUN_00402e30). The per-turn sound 0x51
			# (SND_EVENT_ONFIRE, 0x4d383f) is asked every turn behind the
			# `+0x10 & 0x10` guard: only while the sound system holds nothing
			# of his (Main installs `sound_busy`; headless sims stay silent).
			if sound_busy.is_valid() and not bool(sound_busy.call(p)):
				sound_events.append({"id": 0x51, "gx": int(p["gx"]), "gy": int(p["gy"]),
					"person": p})
			p["state_timer"] = int(p["state_timer"]) - 1
			_stun_run(p)
			if int(p["state_timer"]) < 0:
				set_state(p, Person.idle_state(int(p["subtype"])))
		Person.STATE_STAND_ASIDE:
			# case 0x23 -> 0x4d39b3: `--+0x70`; while it stays above zero he waits,
			# then bl = his type's default state (0x4d39e7 / 0x4d39fd), which the
			# epilogue (0x4d3ae1..0x4d3b19) applies unless `+0x0e & 0x10` locks him.
			p["state_timer"] = int(p["state_timer"]) - 1
			if int(p["state_timer"]) <= 0 and (int(p["flags"]) & Person.FLAG_LOCKED) == 0:
				p["fanim"] = ""
				set_state(p, Person.idle_state(int(p["subtype"])))
		Person.STATE_SCATTER:
			# case 0x2b -> FUN_004e2fe0 (combat.md 22.11, oracle scatter_turn).
			# The physics runs BEFORE the handler (0x4d32d6); on the first turn
			# it would step along whatever +0x57 the previous state left, which
			# ours does not keep in engine form, so the step starts on turn 2.
			if int(p["state_sub"]) != 0:
				_stun_run(p)
			var first := int(p["state_sub"]) == 0
			var nxt := scatter_think(p, rand)
			if first:
				p["fanim"] = "flee"
				_stun_enter_flags(p)
				if not p.has("px"):
					p["px"] = (int(p["gx"]) << 9) + 256
					p["py"] = (int(p["gy"]) << 9) + 256
			# The epilogue (0x4d3ae1) applies the returned state unless he is
			# locked (`+0x0e & 0x10`).
			if nxt != 0 and (int(p["flags"]) & Person.FLAG_LOCKED) == 0:
				p["fanim"] = ""
				set_state(p, nxt)
		Person.STATE_SWAMPED:
			# case 0x1a -> straight to DEATH, one turn later (0x4d38f4).
			set_state(p, Person.STATE_DEATH)
		Person.STATE_AREA_DEATH:
			# case 0x1f -> FUN_004d9080. See the AREA_DEATH_* header.
			_area_death_turn(p)
		WildO.S_IDLE, WildO.S_EAT_WALK, WildO.S_DRINK_WALK, WildO.S_EAT, \
		WildO.S_DRINK, WildO.S_STARE:
			# Cases 8, 5, 6, 15, 16, 0x22 — a wild man's whole life (sim/Wild.gd).
			if _wild_live(p):
				wild.world = _world
				wild.run(p)
		0x21:
			# case 0x21 -> FUN_004d9650 (sim/CantGetThere.gd): "can't get there".
			# A fight, a boat seat or a dropped order takes him out of it
			# (the engine's fights write their own state; OURS keeps `fight` as a
			# field, so the exit is made here).
			if cgt != null:
				# A crew member's command 6 is an order too: still on the crew
				# (`plan`, until the plan's prune drops him) or held by it
				# (`crew_cmd`, Construction._prune_crew).
				var has_order: bool = bool(p.get("ordered", false)) \
					or p.has("crew_cmd") or int(p.get("plan", -1)) >= 0
				if int(p.get("fight", 0)) != 0 or int(p.get("held", 0)) != 0 \
						or not has_order:
					set_state(p, Person.idle_state(int(p["subtype"])))
				else:
					cgt.now_turn = turn_count
					cgt.think_person(p)
		0x27:
			# case 0x27 -> FUN_004dfcc0 (sim/Armageddon.gd): the arena formation.
			if arma != null:
				arma.think(p)
		0x2a:
			# case 0x2a -> FUN_004e2870 (sim/Prison.gd): the imprisoned shaman.
			if prison != null:
				prison.think(p)
		Person.STATE_ZAPPED:
			# case 0x2c -> 0x4d3a80: `+++0x2d`; at 2 the zap anim (Main draws
			# action row 27 off `zapped`), at 18 the enter's lock off and DEATH.
			p["state_sub"] = int(p["state_sub"]) + 1
			if int(p["state_sub"]) == Person.ZAP_ANIM_AT:
				p["zapped"] = true
			elif int(p["state_sub"]) >= Person.ZAP_DEATH_AT:
				# 0x4d3ab4: the lock its enter set is cleared first, then the
				# test of bit 0x100000 can only fall through to DEATH (state 3).
				p["flags"] = int(p.get("flags", 0)) & ~Person.FLAG_LOCKED
				set_state(p, Person.STATE_DEATH)
		_:
			pass


# FUN_004d9200 @0x4d9200, reached from the think epilogue (0x4d3b83) every turn
# `person[+0xa4]` is nonzero, for a live person whose owner is not 0xff: a
# smoke puff (effect 7/3) EVERY call, plus a flame puff (effect 7/10) while the
# counter is above 8, then `+0xa4 -= 1`. The puffs are render-only things
# (held, cosmetic RNG): the event names the person and whether the flame goes
# too; Main spawns them at his position, 16 units up. A stun's 0x18 is 24 smoke
# + 16 flame; the centre of a Firestorm meteor's wave rerolls it to 16..31.
func _puff_turn(p: Dictionary) -> void:
	var n := int(p.get("blast_timer", 0))
	if n <= 0:
		return
	if int(p.get("owner", Person.OWNER_NONE)) != Person.OWNER_NONE:
		events.append({"kind": "puff", "person": p, "flame": n > PUFF_FLAME_ABOVE})
	p["blast_timer"] = n - 1


# The stunned person's run: the generic mover (sim/PersonMover.gd, FUN_004e6d00,
# oracle `mv_walk`) in ANGLE mode. The enter (0x4d2d74, set_state) set
# `+0x0c |= 0x80`, `+0x5f = 0x6e` and the heading `+0x57`; the facing TURNS to
# it at most 256 a turn, he is pushed along the facing by the slope-scaled
# speed, and a step onto water, a cliff, a footprint or a fence SIDESTEPS
# (mover.md §1.1, §3) instead of stopping for the rest of the stun. Only a
# person with an engine position (px/py) and on the ground runs; one still in
# the air is the physics' (Main's thrown pass).
func _stun_run(p: Dictionary) -> void:
	if _world == null or not p.has("px") or not p.has("py") or bool(p.get("thrown", false)):
		return
	mover.world = _world
	mover.people = self
	p["opx"] = int(p["px"])
	p["opy"] = int(p["py"])
	mover.physics(p)


# The enter's `or dword [ebx], 0x80` (angle mode) and the first steer, with the
# walking counters fresh.
# FUN_004e2fe0, state 0x2b's think, on the fields it reads and writes
# (combat.md 22.11; held case for case to gamedata/oracle/scatter_turn.json):
#   first turn (+0x2d == 0): +0x2d = 1; h = rng(); +0x0c |= 0x200000 (SNAP);
#     +0x70 = 12; FUN_004ea460 (drop the route); +0x0c |= 0x80 | 0x1000;
#     +0x57 = h & 0x7ff; +0x5f = walk + rng() UNSIGNED % max(walk >> 2, 1)
#     (walk = MC[+0x30].word[+4], our SCATTER_WALK), doubled under +0x16 & 8
#   every turn: --+0x70; if it is <= 0 or the physics' SIDESTEP (+0x0c &
#     0x800) is set: return the default state (Person.idle_state: the
#     Armageddon shaman's 0x27 included); else 0, stay.
# The exit's +0x68 / +0x82 writes are scatter_exit_dest's (not stored, see
# the note there). `rand_fn` is the shared game RNG.
static func scatter_think(p: Dictionary, rand_fn: Callable) -> int:
	if int(p.get("state_sub", 0)) == 0:
		p["state_sub"] = 1
		var h: int = int(rand_fn.call())
		p["flags"] = int(p.get("flags", 0)) | PersonMoverO.F_SNAP
		p["state_timer"] = SCATTER_TURNS
		EngineWalk.release_route(p)
		p["flags"] = int(p["flags"]) | PersonMoverO.F_ANGLE | PersonMoverO.F_STEER
		p["panic_dir"] = h & 0x7ff
		var walk: int = int(SCATTER_WALK.get(int(p.get("subtype", 0)), 48))
		p["speed"] = walk + int(rand_fn.call()) % maxi(walk >> 2, 1)
		if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
			p["speed"] = int(p["speed"]) * 2
	p["state_timer"] = int(p["state_timer"]) - 1
	if int(p["state_timer"]) <= 0 or (int(p["flags"]) & PersonMoverO.F_SIDESTEP) != 0:
		return Person.idle_state(int(p["subtype"]))
	return 0


# The exit's destination with no current command (0x4e310d..0x4e318d): his
# point, or the DOOR point of the building whose marker cell he stands on
# (FUN_004044b0), rounded to its cell centre (FUN_00405090); `+0x82 = 0`.
# Not stored by ours: the state-10 tail recomputes +0x68 by the same rule on
# his first idle turn, and the slot was released when he entered 0x2b.
static func scatter_exit_dest(px: int, py: int, door: Variant) -> Vector2i:
	var pt := Vector2i(px, py)
	if door is Vector2i:
		pt = door
	return Vector2i((pt.x & 0xfe00) + 0x100, (pt.y & 0xfe00) + 0x100)


func _stun_enter_flags(p: Dictionary) -> void:
	p["flags"] = int(p["flags"]) | PersonMoverO.F_ANGLE | PersonMoverO.F_STEER
	p["unblocked"] = 0
	p["blocked"] = 0
	p["side_t"] = 0
	if not p.has("facing"):
		p["facing"] = int(p.get("panic_dir", 0))


# Leaving the running states: the mover's modal bits do not outlive them (the
# next state's enter prologue clears them in the engine).
func _stun_leave_flags(p: Dictionary) -> void:
	p["flags"] = int(p["flags"]) & ~(PersonMoverO.F_ANGLE | PersonMoverO.F_STEER \
		| PersonMoverO.F_SIDESTEP | PersonMoverO.F_FOOT_ESCAPE | PersonMoverO.F_SNAP)


# FUN_004d9080 @0x4d9080 — state 31, run about and burn.
func _area_death_turn(p: Dictionary) -> void:
	# 0x4d908c — one turn in eight of THIS person's own counter, a new random
	# heading, which is what makes the victim stagger rather than run straight.
	# The RNG draw happens on exactly those turns, so it stays in step with
	# every other consumer of the shared stream.
	if (int(p["phase"]) & AREA_DEATH_REAIM_MASK) == 0:
		p["panic_dir"] = rand() & 0x7ff
	p["blast_timer"] = AREA_DEATH_PUFFS               # +0xa4 = 4, 0x4d90ec
	# The cry, SND_EVENT_ONFIRE 0x51, behind the has-a-sound guard (as the stun).
	if sound_busy.is_valid() and not bool(sound_busy.call(p)):
		sound_events.append({"id": 0x51, "gx": int(p["gx"]), "gy": int(p["gy"]),
			"person": p})
	# 0x4d9113 — LIFE/32 a turn, subtracted from the health field DIRECTLY.
	# Not through damage(): this path has no shield test (compare 0x4da094),
	# so Magical Shield does not save you, and it takes no credit because the
	# credit was already taken when the die bit was set.
	var dmg: int = int(type_rec(int(p["subtype"]))["life"]) >> AREA_DEATH_LIFE_SHIFT
	if (int(p["flags3"]) & Person.FLAG3_BLOODLUST) != 0:
		dmg = dmg >> bloodlust_shift          # an arithmetic shift right by [0x5aa5b0] at 0x4d9139
	p["health"] = int(p["health"]) - dmg
	# 0x4d913f — and the survival clause, which the damage rate means nobody
	# ever reaches: 70 turns against 24-32 turns of burning.
	p["state_timer"] = int(p["state_timer"]) - 1
	# He RUNS along +0x57 at +0x5f = 110 a turn, the stun's mover (angle mode).
	_stun_run(p)
	if int(p["state_timer"]) < 0:
		set_state(p, Person.idle_state(int(p["subtype"])))


# FUN_004d8fc0 @0x4d8fc0 — the state-31 enter. Returns false when the person
# was destroyed outright instead of entering the state.
func enter_area_death(p: Dictionary) -> bool:
	# 0x4d8fc8 — `person[+0x11] & 8` is `+0x10 & 0x800`, the GHOST ARMY bit,
	# and a ghost is DESTROYED rather than put into the state. Exactly what the
	# Swamp does with one (0x5114b9), and a third independent witness for the
	# naming of that bit in sim/Person.gd.
	if (int(p["flags2"]) & Person.FLAG2_GHOST) != 0:
		var killer: int = int(p["last_hit_by"])
		remove(p)
		events.append({"kind": "death", "person": p, "killer": killer,
			"shaman": int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN,
			"ghost": true})
		return false
	set_state(p, Person.STATE_AREA_DEATH)
	p["state_timer"] = AREA_DEATH_TURNS
	p["speed"] = AREA_DEATH_SPEED
	p["panic_dir"] = rand() & 0x7ff
	# FUN_004d4040(p, word[0x5a6f12 + 2*subtype]): row 25, the FLEE run — the
	# stun's own animation — and `+0x0c |= 0x80 | 0x1000` (angle mode, steer).
	p["fanim"] = "flee"
	_stun_enter_flags(p)
	if not p.has("px"):
		p["px"] = (int(p["gx"]) << 9) + 256
		p["py"] = (int(p["gy"]) << 9) + 256
	return true


# FUN_004d43a0 @0x4d43a0 — health, regeneration, death.
#
#     if (person[+0xc] & 0x80000) return           ; already dying
#     health = person[+0x6e]
#     if (health < 1) { state = 3; return }        ; DEATH
#     if ((TYPE[subtype].flags & 8) && (globalturn & 7) == 0) {
#         if (health < person[+0x6c]) person[+0x6e] = health + TYPE.regen
#         else                        person[+0xb0] = 0xff
#         if (person[+0x6c] >> 2 < person[+0x6e]) person[+0x14] &= ~0x1000
#         else                                    person[+0x14] |=  0x1000
#     }
#     if (person[+0xc] & 8) {                      ; 0x4d4464 — THE DIE BIT
#         person[+0xc] &= ~8
#         if (state == 0x1f)          return       ; already burning
#         if (person[+0xc] & 0x100000) return      ; state change locked
#         person[+0x7d] = state ; person[+0x2c] = 0x1f ; enter
#     }
#
# Both regeneration gates JUMP TO 0x4d4464, they do not return — so a wild man
# (no regen flag) and a person on the wrong turn of the 8-turn wheel still
# consume the bit. Writing them as early returns, which is how this function
# used to read, would have made the die bit fire once in eight turns for a
# brave and never at all for a wild man.
#
# Two things worth saying out loud. Healing to FULL is what clears the last
# attacker, not time — a wounded brave remembers who hit him until he is
# whole. And the wounded flag's threshold is a QUARTER of this individual's
# own max, which is itself randomised at spawn, so the panel's wounded
# marker is not a fixed number of hit points.
func _health_turn(p: Dictionary, w = null) -> void:
	# The think only calls FUN_004d43a0 when the STATE's own flags byte says
	# so (`(&DAT_005a6f79)[state*5] & 1`, 0x4d39ad). Death and swamped are both
	# flagged, which is what stops a dying person being re-killed and a
	# swallowed one healing out of the swamp on the turn he is caught.
	if Person.skips_health_check(int(p["state"])):
		return
	# 0x4d43a7 — the FIRST thing the routine does is the drown test
	# (FUN_004eeff0, docs/formats/unit-state-visuals.md C.1). A person who is
	# not on land goes to state 2, SINK. The lock bit is cleared and then
	# tested (0x4d43b6) — the same can-never-fire idiom as the death path.
	if w != null and int(p["state"]) != Person.STATE_SINK and drowns(p, w, true):
		p["flags"] = int(p["flags"]) & ~Person.FLAG_LOCKED
		set_state(p, Person.STATE_SINK)
		p["z"] = 0
		return
	if (int(p["flags"]) & Person.FLAG_DYING) != 0:
		return
	# The same bit is the THROWN bit (`+0x0c |= 0x2000 | 0x80000`, the fight
	# knocks 0x5189f1 / 0x51982c), which Combat keeps as `fthrown` so the
	# walking mover does not slide him: a knocked fighter neither regenerates
	# nor dies until he lands (combat.md §29, the whole-fight oracle).
	if bool(p.get("fthrown", false)):
		return
	var health: int = int(p["health"])
	if health < 1:
		# 0x4d449d. The engine clears the state LOCK here (`and edi,
		# 0xffefffff`), not the dying bit; the test that follows it can
		# therefore never fire, which is why death outranks a lock.
		p["flags"] = int(p["flags"]) & ~Person.FLAG_LOCKED
		set_state(p, Person.STATE_DEATH)
		return
	# The regeneration block is a nested `if`, NOT an early return — see the
	# header. Everything past it still has to run.
	if Person.has_health(int(p["subtype"])) and (turn_count & 7) == 0:
		var maxh: int = int(p["max_health"])
		if health < maxh:
			# 0x4d443b: NOT clamped — the max only decides whether to add, so
			# a shaman (32 a step) can finish up to 31 over it and stay there
			# (docs/engine/decodes/health_regen.md, oracle health_turn).
			p["health"] = health + int(type_rec(int(p["subtype"]))["regen"])
		else:
			p["last_hit_by"] = Person.OWNER_NONE
		if (maxh >> 2) < int(p["health"]):
			p["flags3"] = int(p["flags3"]) & ~Person.FLAG3_WOUNDED
		else:
			p["flags3"] = int(p["flags3"]) | Person.FLAG3_WOUNDED
	_die_bit(p)


# 0x4d4464 — the tail of FUN_004d43a0, and the ONLY consumer of `+0x0c & 8`
# in the binary. Note that the bit is cleared BEFORE either guard: a locked or
# already-burning person eats the notification rather than banking it.
func _die_bit(p: Dictionary) -> void:
	var flags: int = int(p["flags"])
	if (flags & Person.FLAG_DIE) == 0:
		return
	flags &= ~Person.FLAG_DIE
	p["flags"] = flags
	if bool(p.get("sac_guard", false)):
		return                          # Sacrifice's guard: the fire/area kill bit is eaten
	if int(p["state"]) == Person.STATE_AREA_DEATH:
		return
	if (flags & Person.FLAG_LOCKED) != 0:
		return
	enter_area_death(p)


# The three spell-status countdowns, all at the foot of the person think
# (0x4d3a2b invisibility, 0x4d3a5c shield, 0x4d3a86 bloodlust). Each steps
# once per EIGHT of THIS person's turns and clears its flag at zero — which
# is what P3CONST_*_COUNT_X8 counts.
func _status_turn(p: Dictionary) -> void:
	if (int(p["phase"]) & 7) != 0:
		return
	if int(p["shield_turns"]) > 0:
		p["shield_turns"] = int(p["shield_turns"]) - 1
		if int(p["shield_turns"]) == 0:
			p["flags3"] = int(p["flags3"]) & ~Person.FLAG3_SHIELDED
	if int(p["bloodlust_turns"]) > 0:
		p["bloodlust_turns"] = int(p["bloodlust_turns"]) - 1
		if int(p["bloodlust_turns"]) == 0:
			p["flags3"] = int(p["flags3"]) & ~Person.FLAG3_BLOODLUST
	if int(p["invisible_turns"]) > 0:
		p["invisible_turns"] = int(p["invisible_turns"]) - 1
		if int(p["invisible_turns"]) == 0:
			p["flags2"] = int(p["flags2"]) & ~Person.FLAG2_INVISIBLE
			# Sound 0x35, "Invisoff", at the person (0x4d3c21).
			events.append({"kind": "visible", "person": p})


# FUN_004d92b0, run from the person think (0x4d3b95) before the countdowns: a
# hypnotised man counts +0xac down once per eight of his turns and, at zero,
# is REPLACED by a new person for the tribe at +0xad (health and max health
# carried across). If the home player's record +0x949 is set the flag simply
# clears and he stays where he is. +0x949 is the ELIMINATED marker, any nonzero
# value (victory-and-endgame.md C.1; a compare of [0x89db11 + 0xc65*home] with 0 at 0x4d92da;
# mover.md §4.2, ai_worship_residue.md §9); Main wires `home_gone` to the
# Victory marker (B-AIW7); a bare People defaults to never.
var home_gone: Callable = func(_o: int) -> bool: return false
# 0x4d937c..0x4d93de: when the tribe he returns to is a COMPUTER player (its
# record's `+0xc1f == 1`), the new person is sent by command 3 (0x43b2a0) to
# that player's base point `FUN_004f6020` — the half-cell word `w` made a
# position ((w & 0xfe) << 8, ((w >> 8) & 0xfe) << 8), i.e. the base CELL's
# corner. Main wires it: (home) -> the base cell, or (-1, -1) for a human.
var hypno_ai_home: Callable = func(_o: int) -> Vector2i: return Vector2i(-1, -1)


func _hypno_turn(p: Dictionary) -> void:
	if (int(p["flags2"]) & Person.FLAG2_HYPNOTISED) == 0:
		return
	var home := int(p.get("hypno_owner", Person.OWNER_NONE))
	if home_gone.call(home):
		p["flags2"] = int(p["flags2"]) & ~Person.FLAG2_HYPNOTISED
		p["hypno_turns"] = 0
		return
	if (int(p["phase"]) & 7) != 0:
		return
	p["hypno_turns"] = int(p["hypno_turns"]) - 1
	if int(p["hypno_turns"]) > 0:
		return
	var n: Dictionary = spawn(int(p["subtype"]), home, int(p["gx"]), int(p["gy"]))
	n["health"] = int(p["health"])
	n["max_health"] = int(p["max_health"])
	remove(p)
	var ev := {"kind": "unhypnotised", "was": p, "person": n}
	var to: Vector2i = hypno_ai_home.call(home)
	if to.x >= 0:
		ev["ai_cmd3"] = to                       # 0x43b2a0(new, &base corner)
	events.append(ev)


# =============================================================================
# DEATH  —  FUN_004d5cf0 @0x4d5cf0, then FUN_004d4b50 @0x4d4b50
# =============================================================================
#
# The engine's death does five things this project can honour: a corpse thing
# (type 10 subtype 12), a per-tribe statistic for the loser and one for the
# killer (FUN_0041b550 with counter 6 / 3, or 8 / 5 for a shaman), an AI
# notification (FUN_004a3960), the population decrement, and the destroy.
# This function does the population decrement and the destroy; the event it
# appends carries the killer, and the consumers hang off that event: the corpse
# and soul are sim/Souls.gd, and the hints, statistics and AI notification are
# Main's death handler.
#
# The shaman's death also moves mana between the tribes
# (P3CONST_SHAMEN_DEAD_MANA_%_LOST / _GAIN, FUN_004d5fe0 @0x4d5fe0) and starts
# the reincarnation countdown. Main owns mana, so that is done there
# (`mana_econ.shaman_death`, called from Main's death handler).
func _die(p: Dictionary) -> void:
	var killer: int = int(p["last_hit_by"])
	p["death_cause"] = death_cause(p, killer)
	# 0x4d5fa7 — the AI hook, and the ONLY place in the game a kill is
	# recorded. It sits BEFORE the destroy (FUN_004d4b50 at 0x4d5fbf), which
	# matters: `note_kill` reads the victim's owner off a person that
	# `remove()` is about to take out of the roster.
	note_kill(int(p["owner"]), killer)
	audit_add(int(p["owner"]), "die_" + String(p["death_cause"]))
	remove(p)
	events.append({"kind": "death", "person": p, "killer": killer,
		"shaman": int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN})


# OURS, a log witness only (PERSON_DEATH ... cause=): which path took him to
# state 3, read off the state he left for it (`prev_state`) and his health.
# The engine keeps no cause; this names the arm of FUN_004d43a0 / the state
# think that set state 3, so an unexplained death can be traced to a decode.
#   hit       health < 1 with a killer (+0xb0) - a fight, a shot, a spell
#   lost      health < 1 in state 0x21: the can't-get-there drain, 0x38 health
#             every 8 own turns once +0x70 reaches 0x160 / 0x360 (0x4d96c1,
#             docs/engine/decodes/cant_get_there.md 4.1)
#   drowned   from SINK (state 2)
#   burned    from the area-death run (0x1f)
#   swamped   from the swamp (0x1b)
#   zapped    from the lightning zap (0x2c)
#   taken     a wild man killed at full health: the hut birth's toll
#             (FUN_00404c80, hut_birth_takes_wild)
#   health    health < 1, no killer, any other state (a fall, force-lose,
#             tornado, angel...)
#   state     state 3 set with health left by something not listed above
#   frozen    OURS (Ascension): health < 1 from the Blizzard's cold
static func death_cause(p: Dictionary, killer: int) -> String:
	var prev := int(p.get("prev_state", -1))
	var hp := int(p.get("health", 0))
	if prev == Person.STATE_SINK:
		return "drowned"
	if prev == Person.STATE_AREA_DEATH:
		return "burned"
	if prev == Person.STATE_SWAMPED:
		return "swamped"
	if prev == Person.STATE_ZAPPED:
		return "zapped"
	if hp < 1:
		if String(p.get("death_by", "")) == "frozen":
			return "frozen"            # OURS: the Blizzard's lethal hit (sim/BlizzardSpell.gd)
		if killer != Person.OWNER_NONE and killer >= 0:
			return "hit"
		if prev == 0x21:
			return "lost"
		return "health"
	if int(p.get("subtype", 0)) == Person.M_PERSON_WILD:
		return "taken"
	return "state"


# FUN_004a3960 @0x4a3960, whole. See the KILL MATRIX header for the listing
# and for which searches establish its single caller.
#
# `killer` is the victim's `+0xb0`; the call site refuses 0xff, so an
# unattributed death never reaches here. Both guards are kept because they are
# two separate instructions guarding two different things — the caller's is
# about the KILLER, 0x4a3968's is about the VICTIM.
func note_kill(victim_owner: int, killer: int) -> void:
	if victim_owner < 0 or victim_owner >= TRIBES:
		return                                    # 0x4a3968, compare with 0xff
	if killer < 0 or killer >= TRIBES:
		return                                    # 0x4d5fad, the call site
	if killer == local_player:
		killed_by_human[victim_owner] = \
			(killed_by_human[victim_owner] + 1) & 0xffff
	var i := killer * TRIBES + victim_owner
	kills[i] = (kills[i] + 1) & 0xffff            # an increment of a word, so it WRAPS
	grief[victim_owner] = GRIEF_TURNS


# The two ends the AI script language reads the matrix from. Both are one
# array; `sim/GameAISim.gd` names the symbols and cites the two EvalField arms
# that transpose it.
func kills_by(killer: int, victim_owner: int) -> int:
	if killer < 0 or killer >= TRIBES \
			or victim_owner < 0 or victim_owner >= TRIBES:
		return 0
	return int(kills[killer * TRIBES + victim_owner])


func kills_by_human(victim_owner: int) -> int:
	if victim_owner < 0 or victim_owner >= TRIBES:
		return 0
	return int(killed_by_human[victim_owner])


# Take a person off the board. Equivalent of FUN_004d4b50's tail.
var _last_pool := -1


# The create's pool half (FUN_004ed8a0): the record and the +0x2e it starts at.
func _create_t2e(subtype: int) -> int:
	if pool == null:
		_last_pool = -1
		return phase_ctr.create(1)
	if not pool_claim.is_empty():
		_last_pool = int(pool_claim[0])
		var t := int(pool_claim[1])
		pool_claim = []
		return t
	_last_pool = pool.alloc(1, subtype)
	if _last_pool < 0:
		return pool.peek_ctr(1)
	return pool.last_t2e


func remove(p: Dictionary) -> void:
	if bool(p.get("dead", false)):
		return
	p["dead"] = true
	if pool != null:
		pool.kill(int(p.get("pool", -1)))
	audit_add(int(p.get("owner", -1)), "remove")
	_index_remove(p)
	_pop_add(p, -1)
	list.erase(p)


# =============================================================================
# PEOPLE-SPELL STATUS AND THE ENGINE FACT THAT UNBLOCKED THEM
# =============================================================================
#
# Every people-spell is built now (routing in sim/Spells.gd's footer; modules:
# Hypnotism, Swarm, Ghost Army, Swamp, Convert, Teleport, Invisibility, Shield
# and Bloodlust in sim/PersonSpells.gd, Tornado in sim/Tornado.gd, Angel of
# Death in sim/Angel.gd, Armageddon in sim/Armageddon.gd, Firestorm in
# sim/Spells.gd, Lightning's kills in this file). The command queue Hypnotism
# needed (person +0x9b, +0x8b[+0xa6], 10-byte records at 0x938830; FUN_004f62c0
# reads them and the Vault uses it) is sim/PersonCommands.gd.
#
# On that last one, a correction worth carrying forward: `FUN_004f62c0` is NOT
# a flag test. It is `does this person's CURRENT COMMAND have type N`:
#
#     if (person[+0x2c] != 0x0a && person[+0x2c] != 0x21) return 0
#     cmd = person[+0x9b] ? person[+0x9b]
#                         : person[+0x8b + 2*person[+0xa6]]
#     rec = 0x938830 + 10*cmd
#     return cmd && !(rec[1] & 1) && rec[0] == N
#
# so the Vault's `FUN_004f62c0(person, 0x1d)` means "his current order is
# command 0x1d" — collect a free Discovery (worship.md §6; praying is 0x1b) — and the person must be in state 10 or 0x21 to be
# executing an order at all. render/VaultAnimator.gd's note reads it as part
# of a flag test; the flag half of that predicate is the SEPARATE
# `+0x10 & 0x800` two instructions earlier (0x4faf71).
#   Invisibility     sim/PersonSpells.gd (applicator 0x515e30)  0x509c10-0c
#   Magical Shield, Bloodlust: likewise                         0x509c10-51/-56
#   Lightning, Firestorm, Swarm, Angel of Death, Ghost Army, Tornado,
#   Teleport: built (modules listed above)
#   Armageddon       sim/Armageddon.gd. NOT "everything above at once": it is
#                    a scripted endgame — purge, buildings to people, a raised
#                    arena, a formation and a duel (armageddon.md)  0x477060
#
# The systems those spells needed, in the order they unblocked the most (all
# built; kept as the engine facts they were decoded as):
#   1. the command/order queue (+0x9b, +0x8b, +0xa6, records at 0x938830).
#      Hypnotism, the AI scripts, and the Vault's worship test all read it.
#   2. movement physics (0x4e6d00): velocities +0x49/+0x4b/+0x4d, gravity and
#      speed caps from the movement-class table (0x5a7b90+, stride 0x1a,
#      indexed by person +0x30 which the type table's +0x02 sets). Fall
#      damage is in there too: landing under -199 vertical costs 700
#      (DAT_005aa534) through the ordinary damage call.
#   3. a per-cell terrain CLASS nibble (cell +0x0c & 0xf, table 0x5aa328
#      stride 14). BUILT: World.terrain_class / class_land_at; `drowns`,
#      `_sink_on_land` and the wander's land tests read it, not `alt > 0`.
