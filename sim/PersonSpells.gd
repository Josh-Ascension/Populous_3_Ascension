extends RefCounted
#
# THE TWO SPELLS THAT ACT ON PEOPLE — Convert Wild and Swamp.
#
# Decoded 2026-08-04 from D3DPopTB.exe. These two were chosen out of the
# eleven inert ones because they are the pair whose people-system needs are
# smallest AND together they exercise both halves of the new substrate:
#
#   * CONVERT WILD is pure OWNERSHIP. Its handler is 60 lines, it needs no
#     health, no combat and no orders, and the campaign supplies 6315 targets
#     (every level has wild men; level 3 has 44, level 6 has 172).
#   * SWAMP is pure DEATH. sim/Spells.gd's footer already noted it "never
#     moves an altitude; it is a trap, not a land spell", so it was the one
#     people-spell whose shape was already understood; and it is the only one
#     that kills without needing damage numbers, combat or projectiles.
#
# Everything else on that list waits on movement physics, an order queue, or a
# shot dispatcher — see the table at the foot of sim/People.gd.
#
# Both run on the engine's ~12 Hz GAME TURN, like sim/Spells.gd. Main owns the
# accumulator.
#
# And like every other spell, `cast()` below runs at the shot's IMPACT, not at
# the click: Convert and Swamp carry shot subtype 1 at spell-record `+0x27`
# (sim/SpellShot.gd's SHOT_SUBTYPE), so a six-turn lead and a travelling bolt
# come first. `owner` is the caster's tribe frozen at the cast, because a swamp
# credits its kills to whoever cast it.

const Person = preload("res://sim/Person.gd")
const People = preload("res://sim/People.gd")
const PopWorld = preload("res://sim/World.gd")
const Insects = preload("res://sim/Insects.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Spy = preload("res://sim/Spy.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")

# =============================================================================
# CONVERT WILD — spell 17 -> effect 73 -> model 60
#   create FUN_005122e0 @0x5122e0     think FUN_00512350 @0x512350
# =============================================================================
#
# create:
#     effect[+0x2c] = 0x3c                  ; "model" 60 = THINK selector, not art
#     effect[+0x6c] = 0x12                  ; 18 turns
#     if (player[0x89dde7] == 1) [+0x6c] = 0x16     ; 22 turns
#     sound event 0xb4                      ; 180 CONVERT_WILDMAN, "Conv_bg" (Main, at the impact)
#
# think, every turn:
#     if (+0x6c) +0x6c--
#     if (player.people < 200 && (+0x2e & 7) == 0) {
#         r = (player[0x89dde7] == 1) ? 3 : 2
#         for each cell in the (2r+1)^2 block, for each thing on it:
#             if (type == 1 && subtype == 1)             ; a WILD man
#                 track the NEAREST by squared distance
#         if (found) { +0x6c = 0x12 ; FUN_004d7fd0(found, owner, pos) }
#     }
#     if (+0x6c == 0) destroy self
#     else 4x: pos = cell centre ((x & 0xfe00) + 0x100, same for y),
#              FUN_004e6a70(pos, rand & 0x7ff, 0x500)   ; a RING, 2.5 cells
#              s = create(7, 0x3c, owner, pos)          ; effect 60 = SPARKLE
#              s[+0x41] -= 0x18 ; s[+0x6c] = (rand & 3) + 4
#
# THE VISUALS (decoded 2026-10-15, docs/engine/spells.md "Convert Wild — the
# visuals"; drawn by Main._spawn_convert_spark, implemented 2026-10-15): the effect itself is INVISIBLE — the generic effect
# init 0x50bcd0 sets the draw-skip bit `+0x35 & 0x10` and only FUN_004ee700
# clears it, which Convert never calls. "The ring" is those four SPARKLEs a
# turn (1288..1303, white AL0 ramp, looping per drawn frame, 4..7 turns each,
# no motion): ~22 live on a 1280-unit circle round the target cell's centre.
# Two GAME-RNG draws per sparkle, angle first — eight a turn, made by
# convert_sparkles() below. Held by gamedata/oracle/convert_sparkles.json
# (test_engine_oracle). The scan's two other arms — a wild man failing
# FUN_00518200 == 4 pushed into state 8 sub 3 instead of being a candidate,
# and GIVE_UP_AND_SULK (player[+0x941] & 0x40) zeroing the life on a find —
# are `nearest_wild` and `_convert_turn` below, held to the think run whole by
# gamedata/oracle/convert_find.json (test_spells1).
#
# So: at most ONE convert per eight turns, and the effect lives eighteen turns
# past its last success — a spell that keeps working while wild men keep
# wandering into range, and expires quietly when they stop.
#
# The conversion itself, FUN_004d7fd0 @0x4d7fd0, is NOT an owner-byte poke:
#
#     new = FUN_004ed8a0(1, 2, owner, wild.pos)   ; create person, subtype 2
#     FUN_004ed8a0(7, 0x3a, 0xff, wild.pos)       ; the conversion sparkle
#     sound event 5
#     FUN_004d4b50(wild)                          ; destroy the wild man
#
# A wild man does not join your tribe — he is replaced by a BRAVE of it, at
# the same spot. That distinction is load-bearing: it is why the population
# counters work out (WILD is counted globally in DAT_0089bc76, a tribe's
# people in the per-player pair), and why a converted man arrives at full
# brave health rather than keeping his 32.

const CONVERT_LIFE := 18          # +0x6c, 0x12
const CONVERT_LIFE_ALT := 22      # 0x16, for the player class the byte flags
const CONVERT_RADIUS := 2         # cells
const CONVERT_RADIUS_ALT := 3
const CONVERT_SCAN_MASK := 7      # (+0x2e & 7) == 0 — once per 8 turns
const CONVERT_POP_LIMIT := 200    # a compare with 0xc8 at 0x512372
const CONVERT_TO := Person.M_PERSON_BRAVE
# The ring (docs/engine/spells.md "Convert Wild — the visuals"): FUN_00512350's
# tail, 0x51257c..0x512676. Four effect-60 SPARKLEs a turn, 0x500 units
# (2.5 cells) from the target cell's centre, sunk by subtracting 0x18 from +0x41,
# life `(rand & 3) + 4`.
const CONVERT_SPARKLES_PER_TURN := 4
const CONVERT_SPARKLE_DIST := 0x500
const CONVERT_SPARKLE_SINK := 0x18
# Sound event 180, SND_EVENT_CONVERT_WILDMAN (sample Conv_bg), played at the
# cast (create 0x512329: FUN_0048a050(effect, 0xb4, 0)).
const SND_CONVERT_WILD := 0xb4

# =============================================================================
# SWAMP — spell 11 -> effect 18 -> model 19
#   create FUN_00511340 @0x511340     think FUN_00511400 @0x511400
# =============================================================================
#
# create:
#     effect[+0x2c] = 0x13                  ; model 19
#     effect[+0x6c] = 32000                 ; effectively forever
#     effect[+0x72] = rand & 3              ; one of four art variants
#     count this player's live swamps; if more than 29, destroy the one with
#     the SMALLEST +0x6c — i.e. the oldest, since the counter runs down.
#
# think:
#     life = --[+0x6c]
#     if (life <= 0) die
#     sound event 0xaa
#     if ((+0x2e & 3) != 0) return           ; acts once in four turns
#     land = water = 0
#     for the 3x3 cells around itself:
#         if (cell[+0x0A] < 0x80 && !(TERRAIN[cell[+0x0C] & 0xf] & 2)) land++
#         else water++
#         for each person on the cell, not held, not already caught:
#             state = 0x1b (SWAMPED); credit the swamp's owner;
#             if (++[+0x70] >= SWAMP_NUM_PEOPLE) die
#     if (water > land) die
#
# State 0x1b's own handler (person think case 0x1a, 0x4d38f4) does nothing but
# set state 3 — so a swallowed person dies on his next turn, through the
# ordinary death path, with the swamp's owner credited.
#
# TWO NUMBERS ARE THE ENGINE'S DEFAULTS, NOT constant.dat's: SWAMP_NUM_PEOPLE
# (DAT_005aa4d0 = 10) is in the binding table at 0x5aa5f0 but is NOT one of
# the ~254 names constant.dat ships, so the compiled 10 stands; and the 30
# live-swamp cap is a literal (a compare with 0x1d).
const SWAMP_LIFE := 32000
const SWAMP_ACT_MASK := 3         # (+0x2e & 3) == 0 — once per 4 turns
const SWAMP_NUM_PEOPLE := 10      # DAT_005aa4d0, engine default
const SWAMP_MAX_PER_PLAYER := 30  # a compare with 0x1d at 0x5113e0

# THE LAND TEST (DECODED, 0x5114af..0x5114fd; held by gamedata/oracle/
# swamp_land.json). Each of the nine cells, rows of y outer and x inner, is
#
#     if byte[cell+0xa] >= 0x80 (unsigned): water             ; the fire system owns it
#     al = [cell+0xc] & 0xf                         ; the terrain-class nibble
#     if byte[0x5aa328 + 14*al] & 2: water                    ; open water (class 1 only)
#     land++  (else water++)
#
# so a cell is land when it is not burning AND its quad is not open sea. That
# is not `alt > 0`: a sea-level beach cell whose quad touches land counts as
# land (classes 2..15 are coast shapes, none with the water bit), and a land
# cell burning at 0x80 or more counts as water. `cell+0xa` is
# World.relief_byte (relief 0..127 until the fire system takes the cell), the
# nibble World.terrain_class. Once the cap is reached (edi = 1) both loops
# stop and the count no longer matters: the swamp dies either way.
static func swamp_cell_is_land(relief_byte: int, cls: int) -> bool:
	if relief_byte >= 0x80:
		return false
	return (int(PopWorld.CLASS_FLAGS[cls & 15]) & PopWorld.CLASS_WATER) == 0


# The verdict over the 3x3, from the nine (relief_byte, class) pairs: more
# water than land destroys the swamp (0x511610: a signed compare of the water count with the land count; less-or-equal keeps it).
static func swamp_drowns(cells: Array) -> bool:
	var land := 0
	for c in cells:
		if swamp_cell_is_land(int(c[0]), int(c[1])):
			land += 1
	return cells.size() - land > land


# =============================================================================
# INVISIBILITY, MAGICAL SHIELD, BLOODLUST — one applicator, three predicates
#   Invisibility  spell 6  -> effect 13 -> model 14, think 0x50a750 case 0x0d
#   Shield        spell 19 -> effect 82 -> model 68, think case 0x43
#   Bloodlust     spell 20 -> effect 87 -> model 72, think case 0x47
# =============================================================================
#
# None of the three has a lifetime: each effect's FIRST think calls
#
#     n = FUN_00515e30(owner, &pos, NUM_PEOPLE, 3, test, apply)
#
# and destroys itself (0x4edcf0). Shield and Bloodlust snap their position to
# the cell centre at create (FUN_00405090); Invisibility keeps the shot's.
#
# FUN_00515e30 @0x515e30, the applicator:
#   * walk the d x d block of cells centred on the cell of `pos` (d = 3), rows
#     of y outer, x inner, and every thing on each cell; chain the ones
#     `test(owner, thing)` accepts through +0x74, the newest at the head;
#   * measure each one's torus distance to `pos` (FUN_004503f0, an integer
#     sqrt) into +0x87;
#   * n = min(matches, NUM_PEOPLE) times: walking the chain from its head, flag
#     the NEAREST not yet flagged (strictly nearer wins, so on a tie the one met
#     first from the head — the LAST scanned — is taken);
#   * call `apply(owner, thing)` on the flagged ones; return n.
#
# So each spell reaches at most NUM_PEOPLE of the caster's OWN people in the
# 3 x 3 cells round the target — the nearest ones. constant.dat sets all three
# NUM_PEOPLE to 6 (compiled 10) and every COUNT_X8 to 180 (Bloodlust's
# compiled value is 90), i.e. 1440 turns, about two minutes at 12 Hz.
#
#   test  Invisibility 0x50d890: own, not the shaman (subtype 7), not already
#                      invisible (+0x10 & 0x1000)
#         Shield       0x5156b0: own, not an angel (8), shaman (7) or wild man
#                      (1), not a ghost (+0x10 & 0x800), not hypnotised
#                      (+0x10 & 0x4000), not already shielded (+0x14 & 0x8000)
#         Bloodlust    0x515650: the same, with "not already bloodlusted"
#                      (+0x14 & 0x80000) in place of the shield test
#   apply Invisibility 0x50d8c0: +0x10 |= 0x1000, +0xa3 = INVISIBLE_COUNT_X8,
#                      and a DRAW bit by viewer: the local player's own people
#                      are drawn ghosted (+0x36 |= 0x40), everyone else's are
#                      not drawn at all (+0x35 |= 0x10). Sound 0x31 (Invis)
#                      when anyone was reached (0x50a8c1).
#         Shield       0x5156f0: +0x14 |= 0x8000, +0xa5 = SHIELD_COUNT_X8
#         Bloodlust    0x515690: +0x14 |= 0x80000, +0xb1 = BLOODLUST_COUNT_X8
#
# The countdowns live in the person think (sim/People.gd _status_turn).

const STATUS_DIAMETER := 3            # `push 3` at 0x50a8af / 0x50aee9 / 0x50af3b
const SND_INVIS := 0x31               # 49, "Invis", 0x50a8c5
const STATUS_BOOK := {
	"invis": {"num": "INVIS_NUM_PEOPLE", "num_default": 6,
		"count": "INVISIBLE_COUNT_X8", "count_default": 180, "snap": false},
	"shield": {"num": "SHIELD_NUM_PEOPLE", "num_default": 6,
		"count": "SHIELD_COUNT_X8", "count_default": 180, "snap": true},
	"bloodlust": {"num": "BLOODLUST_NUM_PEOPLE", "num_default": 6,
		"count": "BLOODLUST_COUNT_X8", "count_default": 180, "snap": true},
}


# =============================================================================
# HYPNOTISM — spell 7 -> effect 16 -> model 17
#   create FUN_0050e9e0 @0x50e9e0     think FUN_0050ea60 @0x50ea60
# =============================================================================
#
# create: snap to the cell centre, sit on the ground, play the sparkle anim
#   0x2c from sprite base 0x4f0 (1264..1279), +0x6c = 0, model 0x11, sound 0x2a.
# think: +0x6c counts UP; on 5 it runs the same applicator as Shield —
#   FUN_00515e30(owner, pos, HYPNO_NUM_PEOPLE, 3, 0x50eab0, 0x50eb00) — and on
#   16 the effect is destroyed. So the spell lands a third of a second after
#   the bolt, on the nearest six.
#
# test 0x50eab0: a person, not the shaman, an angel or a wild man, not
#   invisible; any OTHER tribe's — or one of the caster's own that is
#   hypnotised with its timer already at zero.
# apply 0x50eb00:
#   * a ghost (+0x10 & 0x800) is simply destroyed;
#   * anyone else's: a NEW person of the same subtype is created for the
#     caster where he stood, marked hypnotised (+0x10 |= 0x4000) with
#     +0xac = HYPNO_COUNT_X8 and +0xad = the tribe to go back to — his own
#     owner, or, if he was already hypnotised by someone else, the tribe HE
#     was taken from, so a man passed between captors still goes home. Health,
#     max health and +0x78 are copied across; the old one is flagged
#     +0x14 |= 0x40 and the applicator destroys it on the way out (0x516010).
#     Replaced, not repainted, like Convert and the preacher's conversion.
#   * one of the caster's own (the zero-timer case): replaced the same way,
#     but NOT re-marked — he is simply the caster's.
#
# THE WAY BACK is in the person think, FUN_004d92b0: once per eight turns
# +0xac steps down, and at zero a new person is made for +0xad and the
# hypnotised one destroyed (a computer player's returnee is sent home by
# command 3, 0x43b2a0, to its base point: People.hypno_ai_home). If the home
# player's record +0x949 is set the
# flag simply clears and he stays — +0x949 is the ELIMINATED marker
# (ai_worship_residue.md §9); the hook is `People.home_gone`, wired by Main (B-AIW7).
#
# constant.dat: HYPNO_NUM_PEOPLE 6 (compiled 10), HYPNO_COUNT_X8 55 (compiled
# 25) — 440 turns, about 37 seconds.
const HYPNO_APPLY_TURN := 5             # a 16-bit compare with 5 at 0x50ea6f
const HYPNO_LIFE := 0x10                # a 16-bit compare of +0x6c with 0x10
const SND_HYPNO := 0x2a                 # 42, 0x50ea50
const HYPNO_SPARKLE_BASE := 0x4f0       # 1264, anim 0x2c (0x50ea18)


# =============================================================================
# TELEPORT — spell 21 -> effect 88 -> model 73, think FUN_00515180 @0x515180
# =============================================================================
#
# create (0x50a53d): snap to the cell centre, model 0x49, +0x6c = 0.
# think: +0x6c counts up, through a jump table at 0x51561c/0x515638:
#   turn 1      create effect 72 at the target (the descending beam: model 59,
#               think 0x514f60 — 5 rings x 7 sparkles of anim 0x2b from sprite
#               1210 orbiting at 0x200, the column dropping 0x100 a turn from
#               0x800 up, effect 69 with sound 0xda when it reaches the ground)
#   turns 2-7   nothing
#   turns 8-12  GO when the target's height +0x41 is at least 0x334, 0x268,
#               0x19c, 0xd0, 0 respectively — higher ground is reached sooner
# GO: the caster's shaman (player +0x89d, `[0x89da65 + owner*0xc65]`; none ->
# the effect just dies) leaves 81 dust puffs (effect 3, sprites 314..317)
# scattered over her own cell — `(cell & 0xfe00) + (rand & 0x1ff)` on each
# axis, nine by nine — is released from any building or vehicle holding her,
# has her orders cleared (0x4d4ee0), takes her idle state, and is put down on
# the target cell's centre (0x4e9dd0 / 0x4ea460). A building on the target cell
# moves the landing to its door (0x4044b0) and a boat or balloon there with room
# for her takes her aboard (0x4657d0) — neither is modelled here.
const TELEPORT_GO := [0x334, 0x268, 0x19c, 0xd0, 0]   # turns 8..12
const TELEPORT_FIRST_GO := 8
const TELEPORT_DUST := 81                              # 9 x 9, 0x515222 / 0x515240


static func teleport_turn_for(alt: int) -> int:
	for i in range(TELEPORT_GO.size()):
		if alt >= int(TELEPORT_GO[i]):
			return TELEPORT_FIRST_GO + i
	return -1                                          # below ground: never


# =============================================================================
# GHOST ARMY — spell 9 -> effect 12 -> model 13
#   create 0x509d01 (model 0xd, +0x6c = 0, sound 0xa8)   think FUN_0050d1a0
# =============================================================================
#
# think, +0x6c counting up:
#   turn 1  81 dust puffs (effect 3) over the target cell, nine by nine.
#   turn 5  WHAT to copy: braves, unless the caster is a human player
#           (`player[+0xc1f] != 1`, 0x50d2db) with people of his own standing
#           in the 3 x 3 cells round the target — then the type of the
#           highest RANK among them (person type +0x1d: brave 1, warrior 2,
#           spy 3, preacher 4, firewarrior 5, shaman 6). HOW MANY, by a jump
#           table at 0x50d870: six braves, three of any specialist, ONE shaman.
#           A player holds at most 60 ghosts (a compare with 0x3c, player +0x9ed): each
#           one over is paid for by the farthest of his ghosts already out —
#           a brave first, then a shaman, then anyone (0x50d689..0x50d77e) —
#           being put into state 3, death. Then each ghost is an ordinary new
#           person for the caster within half a cell of the target with
#           +0x10 |= 0x800; the local player's own get +0x36 |= 0x40, the
#           translucent blit — to anyone else they look real.
#
# A ghost is NOT harmless. The fight exchange (0x4a39c0) and the damage routine
# (0x4da080) never test the bit, so ghosts hit as hard as the real thing and
# take real blows. What the bit does: it gives them the ghost scan (0x51e6f0,
# the brave's shape), makes every area effect DESTROY rather than kill them
# (0x4d8fc8 and the spell handlers that test it after damage — Blast 0x50b5f0,
# Swamp 0x5114b9, Tornado 0x50f6e1), refuses them to Shield, Bloodlust and the
# Vault, and makes their destruction a tribe-coloured sparkle with sound 0x22
# (0x4d4c04) instead of a quiet one.
const GHOST_ACT_TURN := 5               # a 16-bit compare of +0x6c with 5
const GHOST_CAP := 0x3c                 # 60, 0x50d60b
const GHOST_COUNT := {2: 6, 3: 3, 4: 3, 5: 3, 6: 3, 7: 1}   # jump table 0x50d870
# person type +0x1d (0x5a7064 stride 50), read out of the image; the test
# checks it against gamedata/building_types.json's runtime records.
const PERSON_RANK := [0, 0, 1, 2, 4, 3, 5, 6, 0]
const SND_GHOST_ARMY := 0xa8            # 0x509d14
# True for a computer player — the `player[+0xc1f] == 1` byte (0x89dde7) that
# also picks Convert's radius. Main sets it.
var is_computer: Callable = func(_o: int) -> bool: return false


# =============================================================================
# SWARM — spell 5 -> effect 21 -> model 22
#   create FUN_00510020 @0x510020     think FUN_00510120 @0x510120
# =============================================================================
#
# create: model 0x16, 60 insects (+0x72 = 0x3c), life +0x6c = 200 turns, 0xc8
#   above the ground, speed +0x5f = 0x50 a turn, a random heading, a random
#   0..31 wander timer, and its own position kept as HOME (+0x75).
# think (sound 0xa4 looping), a state machine on +0x2d:
#   0  make the insects (0x510d40: effect 0x1b each, within 0x100 of the
#      centre, random velocities), then 1.
#   1  WANDER. More than 0x900000 units² (six cells) from home: a fresh
#      heading back toward it, ±0x40 of noise. Otherwise the timer runs down
#      and at zero picks a new random heading and timer. Every 64 turns
#      (`+0x6c & 0x3f == 0`) it looks for prey: the 167-cell spiral round HOME
#      (0x49c890 — rings 1..6, never the centre) for an enemy BUILDING it has
#      not raided before (ten remembered at +0x79, a full list overwrites a
#      random slot); the first one found becomes the target and the state 2.
#   2  RAID, sub-steps on +0x8d: fly to the door (0x4044b0) until within 0x70
#      on both axes; send the insects in; when all are inside, throw every
#      occupant out (0x407490) — each STUNNED (state 26), ghosts destroyed,
#      spies unmasked, SWARM_PERSON_DAMAGE (100) credited to the caster; wait
#      four turns; send the insects out; back to 1. A target that is gone ends
#      the raid.
#   Every 8 turns (`+0x6c & 7 == 0`), whatever the state: STING the cell under
#   the swarm and spiral slots 0..6 round it — seven of its eight neighbours,
#   (-1, 0) is never reached (a signed compare of the loop counter with 7, at-or-below continues; spiral index counter-1). Every
#   person there who is not indoors, not listening to a preacher (state 0x17),
#   not the caster's and not of a type with +0x2c & 0x100 (the shaman and the
#   angel) is stunned and takes 100; a ghost is destroyed.
#   Movement: along the heading while wandering, toward the target while
#   raiding, still while its insects are in a building; height ground + 0xc8.
#   The insects thin out over the last sixteen turns (the one whose id & 0xf
#   equals the life left is destroyed), and at 0 the swarm is gone.
const SWARM_INSECTS := 0x3c
const SWARM_LIFE := 0xc8
const SWARM_SPEED := 0x50               # units a turn
const SWARM_LEASH2 := 0x900000          # squared units, 0x510181
const SWARM_SEARCH_MASK := 0x3f
const SWARM_SEARCH_CELLS := 0xa7        # 167, 0x510410
const SWARM_STING_MASK := 7
const SWARM_REMEMBER := 10
const SWARM_DOOR := 0x70                # units, 0x5104ca
const SWARM_WAIT := 4                   # 0x510667
const SND_SWARM := 0xa4                 # 0x510133
const SND_STUNNED := 0x51               # the stun state's own, 0x4d383c
const SWARM_IMMUNE := 0x100             # person type +0x2c
var buildings = null
var vehicles = null                     # Teleport's inline dismount (vehicles.md 13.5)
var person_flags2c := {}                # subtype -> person type +0x2c (Main fills it)


# FUN_0049c890(origin, n, 0): the n-th cell of a square spiral, ring by ring
# from ring 1 — ring r holds 8r cells starting at index 4r(r-1), walked from
# its (-r, +r) corner: +x for 2r, -y for 2r, -x for 2r, +y for 2r.
# person type +0x2c, the word the swarm's immunity bit lives in, from the
# runtime records tools/convert_building_types.py writes.
static func load_person_flags2c() -> Dictionary:
	var out := {}
	var f := FileAccess.open("res://gamedata/building_types.json", FileAccess.READ)
	if f == null:
		return out
	var d = JSON.parse_string(f.get_as_text())
	for k in d["persons"]:
		var raw := String(d["persons"][k]["raw"])
		var lo := raw.substr(0x2c * 2, 2).hex_to_int()
		var hi := raw.substr(0x2d * 2, 2).hex_to_int()
		out[int(k)] = lo | (hi << 8)
	return out


static func spiral(n: int) -> Vector2i:
	var r := 1
	while 4 * r * (r + 1) <= n:
		r += 1
	var i := n - 4 * r * (r - 1)
	var dx := -r
	var dy := r
	for b in range(i):
		if b < 2 * r:
			dx += 1
		elif b < 4 * r:
			dy -= 1
		elif b < 6 * r:
			dx -= 1
		elif b < 8 * r:
			dy += 1
	return Vector2i(dx, dy)


# Same shape as sim/Spells.gd's BOOK: `cost`/`range` name constant.dat entries
# (gamedata/constants.json) and the fallbacks are that file's shipped values.
# The spell ids and effect/model chain are sim/Spells.gd's footer table.
const BOOK := {
	"convert": {
		"spell_id": 17, "effect": 73, "model": 60,
		"cost": "SPELL_CONVERT_WILD", "cost_default": 10000,
		"range": "SP_W_RANGE_CONVERT_WILD", "range_default": 8192,
	},
	"swamp": {
		"spell_id": 11, "effect": 18, "model": 19,
		"cost": "SPELL_SWAMP", "cost_default": 100000,
		"range": "SP_W_RANGE_SWAMP", "range_default": 4096,
	},
	"swarm": {
		"spell_id": 5, "effect": 21, "model": 22,
		"cost": "SPELL_PLAGUE", "cost_default": 40000,
		"range": "SP_W_RANGE_PLAGUE", "range_default": 6144,
	},
	"ghost": {
		"spell_id": 9, "effect": 12, "model": 13,
		"cost": "SPELL_GARMY", "cost_default": 18000,
		"range": "SP_W_RANGE_GARMY", "range_default": 4096,
	},
	"invis": {
		"spell_id": 6, "effect": 13, "model": 14,
		"cost": "SPELL_INVIS", "cost_default": 50000,
		"range": "SP_W_RANGE_INVIS", "range_default": 4096,
	},
	"shield": {
		"spell_id": 19, "effect": 82, "model": 68,
		"cost": "SPELL_SHIELD", "cost_default": 60000,
		"range": "SP_W_RANGE_SHIELD", "range_default": 4096,
	},
	"hypno": {
		"spell_id": 7, "effect": 16, "model": 17,
		"cost": "SPELL_HYPNO", "cost_default": 85000,
		"range": "SP_W_RANGE_HYPNO", "range_default": 4096,
	},
	# A guest spell, compiled cost 999999 and range 10240 — constant.dat
	# raises the range to 65536, the whole world.
	"teleport": {
		"spell_id": 21, "effect": 88, "model": 73,
		"cost": "SPELL_TELEPORT", "cost_default": 999999,
		"range": "SP_W_RANGE_TELEPORT", "range_default": 65536,
	},
	# A guest spell: constant.dat has no SPELL_BLOODLUST line, so the cost is
	# the compiled 999999 (0x5a85ac) — it is meant to arrive as a one-off
	# charge, not to be bought.
	"bloodlust": {
		"spell_id": 20, "effect": 87, "model": 72,
		"cost": "SPELL_BLOODLUST", "cost_default": 999999,
		"range": "SP_W_RANGE_BLOODLUST", "range_default": 4096,
	},
}

var constants = null

var active: Array = []
var _swamp_serial := 0             # a swamp's identity for its popup (Main._own_swamp_near)
var events: Array = []

# The engine RNG, shared shape with sim/Spells.gd (DAT_0089d178).
var seed: int = 0x51a3b7c9


# Returns the WHOLE rotated word, which is also the new seed — every engine
# site reads it back that way (a rotate right by 0xd of the stack copy, then a reload of it,
# e.g. 0x4d59e0). This returned `v >> 13`, the low 19 bits, until the x86
# oracle caught it (2026-10-12): identical under any `& mask` narrower than
# 2^19, different under every `%`, which is how the spawn health roll, the
# Firestorm spread and the combat throws all use it.
func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


func is_busy() -> bool:
	return not active.is_empty()


# `alt` is the caster's player class byte the engine reads at 0x89dde7 =
# player 0x89d1c8 + 0xc1f (stride 0xc65, indexed by the effect's owner
# `+0x2f`): 1 = a COMPUTER player, 2 = the human. DECODED — create
# `0x512319` a byte compare of [..+0x89dde7] with 1 -> life 0x16, think `0x5123a1`
# the same test -> radius 3. So a computer's Convert lives 22 turns and scans a
# 7x7 block, the human's 18 turns and 5x5. Main passes `is_computer(owner)`.
func cast(spell: String, gx: int, gy: int, owner: int, alt := false,
		target_alt := 0) -> bool:
	gx = PopWorld.wrapc(gx)
	gy = PopWorld.wrapc(gy)
	if STATUS_BOOK.has(spell):
		# Created now, applied on its first think — the effect never outlives
		# that turn, so the queue entry is a one-shot.
		active.append({"spell": spell, "cx": gx, "cy": gy, "owner": owner,
			"phase": 0, "done": false})
		return true
	match spell:
		"swarm":
			active.append({"spell": "swarm", "cx": gx, "cy": gy,
				"owner": owner, "phase": 0, "x": float(gx), "y": float(gy),
				"life": SWARM_LIFE, "heading": rand() & 0x7ff,
				"timer": rand() & 0x1f, "state": 0, "sub": 0, "target": -1,
				"visited": [], "parked": false, "done": false, "bugs": []})
			return true
		"ghost":
			active.append({"spell": "ghost", "cx": gx, "cy": gy,
				"owner": owner, "phase": 0, "t": 0, "done": false})
			return true
		"teleport":
			# `alt` is the target's height, frozen with the target at the cast.
			active.append({"spell": "teleport", "cx": gx, "cy": gy,
				"owner": owner, "phase": 0, "t": 0, "alt": target_alt,
				"done": false})
			return true
		"hypno":
			active.append({"spell": "hypno", "cx": gx, "cy": gy,
				"owner": owner, "phase": 0, "t": 0, "done": false})
			return true
		"convert":
			active.append({"spell": "convert", "cx": gx, "cy": gy,
				"owner": owner, "phase": (rand() & 7),
				"life": CONVERT_LIFE_ALT if alt else CONVERT_LIFE,
				"radius": CONVERT_RADIUS_ALT if alt else CONVERT_RADIUS,
				"converted": 0, "done": false})
			return true
		"swamp":
			# The per-player cap: 30 live swamps, oldest killed first. "Oldest"
			# is the smallest +0x6c because that counter runs down.
			var mine := active.filter(func(e): return e.spell == "swamp" \
					and int(e.owner) == owner)
			if mine.size() >= SWAMP_MAX_PER_PLAYER:
				var oldest: Dictionary = mine[0]
				for e in mine:
					if int(e["life"]) < int(oldest["life"]):
						oldest = e
				oldest["done"] = true
			# DEPARTURE: the engine's `+0x2e` is the effect type's creation
			# counter (byte[0x96eac1 + 7], FUN_004ed8a0 - ThingPhase), which no
			# game-wide effect counter here can supply yet; rolled from OUR
			# private seed instead (docs/engine/decodes/swamp_visual.md section 5).
			# `variant` is the engine's one game-RNG draw, `+0x72 = rng & 3`.
			_swamp_serial += 1
			active.append({"spell": "swamp", "cx": gx, "cy": gy,
				"owner": owner, "phase": (rand() & 3), "life": SWAMP_LIFE,
				"variant": rand() & 3, "caught": 0, "done": false,
				"sid": _swamp_serial})
			return true
	return false


# Advance every live effect by one game turn. `people` is a sim/People.gd.
# Returns this turn's events (kind "convert" / "swallow" / "expire").
func turn(w, people) -> Array:
	events.clear()
	for e in active:
		e["phase"] = (int(e["phase"]) + 1) & 0xff
		match String(e["spell"]):
			"convert": _convert_turn(e, people, w)
			"swamp": _swamp_turn(w, e, people)
			"invis", "shield", "bloodlust": _status_turn(e, people)
			"hypno": _hypno_turn(e, people)
			"teleport": _teleport_turn(e, people)
			"ghost": _ghost_turn(e, people)
			"swarm": _swarm_turn(w, e, people)
	active = active.filter(func(e): return not bool(e["done"]))
	return events


# --- Convert Wild ------------------------------------------------------------

var sulking: Callable = Callable()      # (owner) -> bool, set by Main


func _convert_turn(e: Dictionary, people, w = null) -> void:
	if int(e["life"]) > 0:
		e["life"] = int(e["life"]) - 1
	var owner: int = int(e["owner"])
	if people.count(owner) < CONVERT_POP_LIMIT \
			and (int(e["phase"]) & CONVERT_SCAN_MASK) == 0:
		var victim := nearest_wild(people, int(e["cx"]), int(e["cy"]),
			int(e["radius"]), w)
		# GIVE_UP_AND_SULK (`player+0x941 & 0x40`, a test of [..+0x89db09] against 0x40
		# at 0x51254a) is tested only once a wild man has been FOUND
		# (0x512530 skips it otherwise): the effect then dies (`+0x6c = 0`,
		# 0x512576) instead of converting him. Until that find a sulker's
		# Convert rings on like anyone's.
		if not victim.is_empty() and sulking.is_valid() and bool(sulking.call(owner)):
			e["life"] = 0
		elif not victim.is_empty():
			e["life"] = CONVERT_LIFE
			e["converted"] = int(e["converted"]) + 1
			var made := convert_wild(people, victim, owner)
			events.append({"kind": "convert", "person": made, "was": victim,
				"gx": int(made["gx"]), "gy": int(made["gy"])})
	if int(e["life"]) <= 0:
		e["done"] = true
		events.append({"kind": "expire", "spell": "convert",
			"gx": int(e["cx"]), "gy": int(e["cy"])})
	else:
		# 0x51257c: a live effect rings itself every turn; a dead one makes
		# nothing (the `+0x6c == 0` early out).
		events.append_array(convert_sparkles(int(e["cx"]) * 512,
			int(e["cy"]) * 512, int(e["owner"])))


# The four sparkles of one live turn, in engine units. TWO game-RNG draws per
# sparkle, ANGLE FIRST, then life — eight draws a turn. Centre = the cell's
# centre ((p & 0xfe00) + 0x100), then FUN_004e6a70's polar step. Held to
# gamedata/oracle/convert_sparkles.json by test_engine_oracle.
func convert_sparkles(x_units: int, y_units: int, owner: int) -> Array:
	var out := []
	var cx := (x_units & 0xfe00) + 0x100
	var cy := (y_units & 0xfe00) + 0x100
	for _i in CONVERT_SPARKLES_PER_TURN:
		var a := rand() & 0x7ff
		var pos := Phys.move(cx, cy, a, CONVERT_SPARKLE_DIST)
		var life := (rand() & 3) + 4
		out.append({"kind": "convert_sparkle", "x": pos.x, "y": pos.y,
			"life": life, "owner": owner})
	return out


# The nearest WILD person inside the (2r+1)^2 cell block, by squared distance.
# (The engine measures in position units — 512 to a cell — from the effect's
# own sub-cell position; we have cell centres, which orders identically for
# every pair that is not exactly tied.)
#
# FUN_00512350's person arm (0x512471..0x5124ec): a wild man whose ground fails
# FUN_00518200(pos, 0) with 4 — a terrain class that is not walkable — is NOT
# a target; he is pushed into state 8 sub 3 (through leave/enter when he was in
# another state) and walks out along the landward bearing. Needs the world.
static func nearest_wild(people, cx: int, cy: int, r: int, w = null) -> Dictionary:
	var best := {}
	var best_d := 1 << 30
	for p in people.in_box(cx, cy, r):
		if int(p["subtype"]) != Person.M_PERSON_WILD:
			continue
		if w != null and people.wild != null and p.has("hunger"):
			people.wild.world = w
			if people.wild.standable(p) == 4:
				people.wild.push_out(p)
				continue
		var dx := PopWorld.wrap_delta(cx, int(p["gx"]))
		var dy := PopWorld.wrap_delta(cy, int(p["gy"]))
		var d := dx * dx + dy * dy
		if d < best_d:
			best_d = d
			best = p
	return best


# FUN_004d7fd0 @0x4d7fd0. Replace, do not repaint.
const CONVERT_SPARKLE := 0x3a        # effect 58, made by every conversion
const CONVERT_SPARKLE_LIFE := 8      # its thinks before it deletes itself (0x4ef498)


static func convert_wild(people, wild: Dictionary, owner: int, src := "convert") -> Dictionary:
	if people.has_method("audit_add"):
		people.audit_add(owner, src)
	var gx: int = int(wild["gx"])
	var gy: int = int(wild["gy"])
	# FUN_004d7fd0's order: the brave's create (0x4d8033), the convert sparkle
	# 7/58 (0x4d805c, eight thinks), then the wild man's delete - the pool
	# records (ThingPool, audit E5) follow it; the people list does not care.
	var made: Dictionary = people.spawn(CONVERT_TO, owner, gx, gy)
	var pool = people.get("pool")
	if pool != null:
		pool.kill_after(pool.alloc(7, CONVERT_SPARKLE), CONVERT_SPARKLE_LIFE)
	people.remove(wild)
	# FUN_004d7fd0 pushes {pos.x, pos.y, wild[+0x26], 0, 0}: the brave is made at
	# the wild man's EXACT POINT with his drawn facing, and his first walk goal
	# is that point's cell centre (idle_movement.md 8.7.14 (g)). `sub` is Main's
	# sub-cell standing offset (cells from the centre), so the node appears where
	# the wild man stood and the idle walk takes him in.
	if wild.has("px") and wild.has("py"):
		var wx: int = int(wild["px"])
		var wy: int = int(wild["py"])
		made["px"] = wx
		made["py"] = wy
		made["sub"] = Vector2(float(wx - gx * 512 - 256) / 512.0,
			float(wy - gy * 512 - 256) / 512.0)
		made["facing"] = int(wild.get("drawn", wild.get("facing", 0)))
		made["drawn"] = made["facing"]
		made["dest"] = Vector2i(gx * 512 + 256, gy * 512 + 256)
	# `or [+0x10], 0x40000` at 0x4d804b — a CONVERT, whom boredom walks home
	# (sim/Idle.gd, idle_movement.md §6). Skipped when the wild man had
	# `+0x7f & 2` (a byte test of +0x7f against 2 at 0x4d8045): ours carries that
	# bit as `fixed`, set by FIX_WILD_IN_AREA (GameAISim.fix_wild_in_area).
	if not bool(wild.get("fixed", false)):
		made["flags2"] = int(made.get("flags2", 0)) | Person.FLAG2_CONVERT
	people.fog_look(made)       # 0x4d807f: the new brave looks ahead (fog levels)
	return made


# --- Swamp -------------------------------------------------------------------

func _swamp_turn(w, e: Dictionary, people) -> void:
	e["life"] = int(e["life"]) - 1
	if int(e["life"]) <= 0:
		e["done"] = true
		return
	if (int(e["phase"]) & SWAMP_ACT_MASK) != 0:
		return
	var cx: int = int(e["cx"])
	var cy: int = int(e["cy"])
	var land := 0
	var water := 0
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if w != null and swamp_cell_is_land(w.relief_byte(cx + dx, cy + dy),
					w.terrain_class(cx + dx, cy + dy)):
				land += 1
			else:
				water += 1
			for p in people.on_map_at(cx + dx, cy + dy):
				if not swallowable(p):
					continue
				# 0x5114b9: a ghost is destroyed where anyone else is caught.
				if (int(p["flags2"]) & Person.FLAG2_GHOST) != 0:
					people.remove(p)
					events.append({"kind": "ghost_gone", "person": p})
					continue
				people.set_state(p, Person.STATE_SWAMPED)
				people.credit(p, int(e["owner"]))
				e["caught"] = int(e["caught"]) + 1
				events.append({"kind": "swallow", "person": p,
					"gx": int(p["gx"]), "gy": int(p["gy"])})
				if int(e["caught"]) >= SWAMP_NUM_PEOPLE:
					e["done"] = true
					return
	if water > land:
		e["done"] = true
		events.append({"kind": "expire", "spell": "swamp", "gx": cx, "gy": cy})


# The engine's guard list at 0x511474, minus the three tests whose fields do
# not exist here yet (thing +0xc bit 2 "airborne", +0x10 bit 0x400 "falling",
# and the movement class's water bit — a boat is not swallowed). What is kept
# is what this project can honestly evaluate: not already caught, not held by
# something else, and not already dying.
static func swallowable(p: Dictionary) -> bool:
	if bool(p.get("dead", false)):
		return false
	if int(p["held"]) != 0:
		return false
	var s: int = int(p["state"])
	return s != Person.STATE_SWAMPED and s != Person.STATE_DEATH


# --- Invisibility, Magical Shield, Bloodlust ---------------------------------

func _geti(name: String, fallback: int) -> int:
	return constants.geti(name, fallback) if constants != null else fallback


func _status_turn(e: Dictionary, people) -> void:
	e["done"] = true
	var spell := String(e["spell"])
	var rec: Dictionary = STATUS_BOOK[spell]
	var owner := int(e["owner"])
	var test: Callable
	match spell:
		"invis": test = invis_ok
		"shield": test = shield_ok
		_: test = bloodlust_ok
	var picked := pick_nearest(people, owner, int(e["cx"]), int(e["cy"]),
		_geti(rec["num"], rec["num_default"]), STATUS_DIAMETER, test)
	var turns := _geti(rec["count"], rec["count_default"])
	for p in picked:
		match spell:
			"invis":
				p["flags2"] = int(p["flags2"]) | Person.FLAG2_INVISIBLE
				p["invisible_turns"] = turns
			"shield":
				p["flags3"] = int(p["flags3"]) | Person.FLAG3_SHIELDED
				p["shield_turns"] = turns
			_:
				p["flags3"] = int(p["flags3"]) | Person.FLAG3_BLOODLUST
				p["bloodlust_turns"] = turns
	# The applicator returns the count it CLAMPED to NUM_PEOPLE, and
	# Invisibility sounds only when that is positive (0x50a8bf).
	events.append({"kind": "status", "spell": spell, "people": picked,
		"gx": int(e["cx"]), "gy": int(e["cy"]), "owner": owner})


# FUN_00515e30. Returns the people `apply` would be called on.
static func pick_nearest(people, owner: int, cx: int, cy: int, n: int, d: int,
		test: Callable) -> Array:
	var half := d / 2
	var chain: Array = []                # scan order; the engine's head is LAST
	for dy in range(d):
		for dx in range(d):
			for p in people.on_map_at(cx - half + dx, cy - half + dy):
				if test.call(owner, p):
					chain.append(p)
	var take := clampi(chain.size(), 0, n)
	var dist: Array = []
	for p in chain:
		var ddx := PopWorld.wrap_delta(cx, int(p["gx"]))
		var ddy := PopWorld.wrap_delta(cy, int(p["gy"]))
		dist.append(ddx * ddx + ddy * ddy)
	var flagged: Array = []
	flagged.resize(chain.size())
	flagged.fill(false)
	for k in range(take):
		var best := -1
		var best_d := 0x0fffffff
		for i in range(chain.size() - 1, -1, -1):  # from the head
			if bool(flagged[i]):
				continue
			if int(dist[i]) < best_d:
				best_d = int(dist[i])
				best = i
		if best >= 0:
			flagged[best] = true
	var out: Array = []
	for i in range(chain.size() - 1, -1, -1):        # apply walks from the head too
		if bool(flagged[i]):
			out.append(chain[i])
	return out


static func _alive_own(owner: int, p: Dictionary) -> bool:
	return not bool(p.get("dead", false)) and int(p["owner"]) == owner


# 0x50d890
static func invis_ok(owner: int, p: Dictionary) -> bool:
	return _alive_own(owner, p) \
		and int(p["subtype"]) != Person.M_PERSON_MEDICINE_MAN \
		and (int(p["flags2"]) & Person.FLAG2_INVISIBLE) == 0


static func _shield_like_ok(owner: int, p: Dictionary) -> bool:
	if not _alive_own(owner, p):
		return false
	var st := int(p["subtype"])
	if st == Person.M_PERSON_ANGEL or st == Person.M_PERSON_MEDICINE_MAN \
			or st == Person.M_PERSON_WILD:
		return false
	return (int(p["flags2"]) & (Person.FLAG2_GHOST | Person.FLAG2_HYPNOTISED)) == 0


# 0x5156b0
static func shield_ok(owner: int, p: Dictionary) -> bool:
	return _shield_like_ok(owner, p) \
		and (int(p["flags3"]) & Person.FLAG3_SHIELDED) == 0


# 0x515650
static func bloodlust_ok(owner: int, p: Dictionary) -> bool:
	return _shield_like_ok(owner, p) \
		and (int(p["flags3"]) & Person.FLAG3_BLOODLUST) == 0


# --- Hypnotism ---------------------------------------------------------------

func _hypno_turn(e: Dictionary, people) -> void:
	e["t"] = int(e["t"]) + 1
	if int(e["t"]) == HYPNO_APPLY_TURN:
		var owner := int(e["owner"])
		var picked := pick_nearest(people, owner, int(e["cx"]), int(e["cy"]),
			_geti("HYPNO_NUM_PEOPLE", 6), STATUS_DIAMETER, hypno_ok)
		var made: Array = []
		for p in picked:
			var n = hypnotise(people, p, owner, _geti("HYPNO_COUNT_X8", 55))
			events.append({"kind": "hypnotised", "was": p, "person": n})
			if n != null:
				made.append(n)
		events.append({"kind": "status", "spell": "hypno", "people": made,
			"gx": int(e["cx"]), "gy": int(e["cy"]), "owner": owner})
	if int(e["t"]) >= HYPNO_LIFE:
		e["done"] = true


# 0x50eab0
static func hypno_ok(owner: int, p: Dictionary) -> bool:
	if bool(p.get("dead", false)):
		return false
	var st := int(p["subtype"])
	if st == Person.M_PERSON_MEDICINE_MAN or st == Person.M_PERSON_ANGEL \
			or st == Person.M_PERSON_WILD:
		return false
	var f2 := int(p["flags2"])
	if (f2 & Person.FLAG2_INVISIBLE) != 0:
		return false
	if int(p["owner"]) != owner:
		return true
	return (f2 & Person.FLAG2_HYPNOTISED) != 0 and int(p.get("hypno_turns", 0)) == 0


# 0x50eb00. Returns the person who now stands there, or null for a ghost.
static func hypnotise(people, p: Dictionary, owner: int, turns: int):
	if (int(p["flags2"]) & Person.FLAG2_GHOST) != 0:
		people.remove(p)
		return null
	var n: Dictionary = people.spawn(int(p["subtype"]), owner, int(p["gx"]),
		int(p["gy"]))
	if int(p["owner"]) != owner:
		n["flags2"] = int(n["flags2"]) | Person.FLAG2_HYPNOTISED
		n["hypno_turns"] = turns
		n["hypno_owner"] = int(p["owner"]) if int(p.get("hypno_turns", 0)) == 0 \
				else int(p.get("hypno_owner", p["owner"]))
	n["health"] = int(p["health"])
	n["max_health"] = int(p["max_health"])
	people.remove(p)
	people.fog_look(n)          # 0x50eb93: the replacement looks ahead (fog levels)
	return n


# --- Teleport ----------------------------------------------------------------
# Think FUN_00515180, decoded in the TELEPORT block above.

func _teleport_turn(e: Dictionary, people) -> void:
	e["t"] = int(e["t"]) + 1
	var t := int(e["t"])
	if t == 1:
		events.append({"kind": "teleport_beam", "gx": int(e["cx"]),
			"gy": int(e["cy"]), "owner": int(e["owner"]),
			"turns": teleport_turn_for(int(e["alt"]))})
	if t < TELEPORT_FIRST_GO:
		return
	if t != teleport_turn_for(int(e["alt"])):
		if t >= TELEPORT_FIRST_GO + TELEPORT_GO.size():
			e["done"] = true
		return
	e["done"] = true
	var sh = null
	for p in people.list:
		if int(p["owner"]) == int(e["owner"]) \
				and int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN \
				and (int(p["flags2"]) & Person.FLAG2_GHOST) == 0 \
				and not bool(p.get("dead", false)):
			sh = p
			break
	if sh == null:
		return
	# The dust: 81 puffs at random points of HER cell, from the engine RNG.
	var dust: Array = []
	for i in range(TELEPORT_DUST):
		dust.append(Vector2(float(int(sh["gx"])) + float(rand() & 0x1ff) / 512.0,
			float(int(sh["gy"])) + float(rand() & 0x1ff) / 512.0))
	var from := Vector2i(int(sh["gx"]), int(sh["gy"]))
	if vehicles != null and int(sh.get("held", 0)) != 0:
		vehicles.teleport_out(sh)
	sh["held"] = 0
	people.set_state(sh, Person.idle_state(int(sh["subtype"])))
	people.move_to(sh, int(e["cx"]), int(e["cy"]))
	# The engine point goes with her (the landing is the cell centre,
	# SHOT_IMPACT's `stop`): a walker's `px/py` left on the departure cell made
	# every later worship/route read start her 30 cells away (levl2079's
	# building section teleports the shaman, then asks her to worship).
	sh["px"] = int(e["cx"]) * 512 + 256
	sh["py"] = int(e["cy"]) * 512 + 256
	events.append({"kind": "teleport", "person": sh, "from": from,
		"gx": int(e["cx"]), "gy": int(e["cy"]), "dust": dust})


# --- Ghost Army --------------------------------------------------------------
# Think FUN_0050d1a0, decoded in the GHOST ARMY block above.

func _ghost_turn(e: Dictionary, people) -> void:
	e["t"] = int(e["t"]) + 1
	var t := int(e["t"])
	var cx := int(e["cx"])
	var cy := int(e["cy"])
	var owner := int(e["owner"])
	if t == 1:
		var dust: Array = []
		for i in range(TELEPORT_DUST):
			dust.append(Vector2(float(cx) + float(rand() & 0x1ff) / 512.0,
				float(cy) + float(rand() & 0x1ff) / 512.0))
		events.append({"kind": "dust", "dust": dust})
	if t != GHOST_ACT_TURN:
		return
	e["done"] = true
	var subtype := ghost_subtype(people, owner, cx, cy,
		bool(is_computer.call(owner)))
	var n := int(GHOST_COUNT.get(subtype, 0))
	# The cap: every ghost over 60 costs one of the farthest already out.
	var mine: Array = []
	for p in people.list:
		if int(p["owner"]) == owner and not bool(p.get("dead", false)) \
				and (int(p["flags2"]) & Person.FLAG2_GHOST) != 0:
			mine.append(p)
	var excess := mine.size() + n - GHOST_CAP
	for k in range(maxi(0, excess)):
		var victim = _farthest_ghost(mine, cx, cy)
		if victim == null:
			break
		people.set_state(victim, Person.STATE_DEATH)
		mine.erase(victim)
	var made: Array = []
	for k in range(n):
		var ox := float((rand() & 0x1ff) - 0x100) / 512.0
		var oy := float((rand() & 0x1ff) - 0x100) / 512.0
		# `(rand & 0x1ff) - 0x100` round the cell centre never leaves the
		# cell, so the ghost is ON the target cell at a sub-cell point.
		var g: Dictionary = people.spawn(subtype, owner, cx, cy)
		g["flags2"] = int(g["flags2"]) | Person.FLAG2_GHOST
		g["sub"] = Vector2(ox, oy)
		made.append(g)
	events.append({"kind": "ghosts", "people": made, "subtype": subtype,
		"gx": cx, "gy": cy, "owner": owner})


# 0x50d2db..0x50d5c3: the type a ghost army copies.
static func ghost_subtype(people, owner: int, cx: int, cy: int,
		computer: bool) -> int:
	if computer:
		return Person.M_PERSON_BRAVE
	var best := 0
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			for p in people.at_cell(cx + dx, cy + dy):
				if int(p["owner"]) != owner or bool(p.get("dead", false)):
					continue
				best = maxi(best, int(PERSON_RANK[clampi(int(p["subtype"]), 0, 8)]))
	if best == 0:
		return Person.M_PERSON_BRAVE
	for st in range(1, PERSON_RANK.size()):
		if int(PERSON_RANK[st]) == best:
			return st
	return Person.M_PERSON_BRAVE


# The farthest live ghost, braves first, then a shaman, then anyone.
static func _farthest_ghost(mine: Array, cx: int, cy: int):
	var best := [null, null, null]
	var far := [-1, -1, -1]
	for p in mine:
		if int(p["state"]) == Person.STATE_DEATH:
			continue
		var st := int(p["subtype"])
		var k := 0 if st == Person.M_PERSON_BRAVE else (1 if st == Person.M_PERSON_MEDICINE_MAN else 2)
		var dx := PopWorld.wrap_delta(cx, int(p["gx"]))
		var dy := PopWorld.wrap_delta(cy, int(p["gy"]))
		var d := dx * dx + dy * dy
		if d > int(far[k]):
			far[k] = d
			best[k] = p
	for k in range(3):
		if best[k] != null:
			return best[k]
	return null


# --- Swarm -------------------------------------------------------------------
# Think FUN_00510120, decoded in the SWARM block above.

func _swarm_turn(w, e: Dictionary, people) -> void:
	var owner := int(e["owner"])
	var hx := int(e["cx"])
	var hy := int(e["cy"])
	if int(e["state"]) == 0:
		# State 0 (0x510d40): make the 60 insects - 960 game draws - then wander.
		# ...and 60 visual draws, one per insect's colour (0x510f04).
		e["bugs"] = Insects.birth(w, Phys.s16(int(float(e["x"]) * 512.0)),
			Phys.s16(int(float(e["y"]) * 512.0)), Callable(self, "rand"),
			Callable(people, "_vrng") if people != null and people.has_method("_vrng") else Callable())
		e["state"] = 1
	elif int(e["state"]) == 1:
		# 0x510181: the leash, in squared position units.
		var dxu := PopWorld.wrap_deltaf(float(hx), float(e["x"])) * 512.0
		var dyu := PopWorld.wrap_deltaf(float(hy), float(e["y"])) * 512.0
		if dxu * dxu + dyu * dyu > float(SWARM_LEASH2):
			e["timer"] = rand() & 0x1f
			var noise: int = rand() & 0x7f
			e["heading"] = (_angle_to(-dxu, -dyu) + noise - 0x40) & 0x7ff
		else:
			var t := int(e["timer"])
			e["timer"] = t - 1
			if t == 0:
				e["timer"] = rand() & 0x1f
				e["heading"] = rand() & 0x7ff
		if (int(e["life"]) & SWARM_SEARCH_MASK) == 0:
			_swarm_search(e)
	elif int(e["state"]) == 2:
		_swarm_raid(e, people)
	if (int(e["life"]) & SWARM_STING_MASK) == 0:
		_swarm_sting(e, people)
	# Movement (0x510a11): still while inside a building.
	if not bool(e["parked"]):
		var a := int(e["heading"])
		if int(e["state"]) == 2 and int(e["sub"]) >= 2 and buildings != null:
			var b = buildings.get_building(int(e["target"]))
			if b != null:
				a = _angle_to(PopWorld.wrap_deltaf(float(e["x"]), float(b["gx"])),
					PopWorld.wrap_deltaf(float(e["y"]), float(b["gy"])))
		var step := float(SWARM_SPEED) / 512.0
		var th := float(a) * TAU / 2048.0
		e["x"] = fposmod(float(e["x"]) + sin(th) * step, float(PopWorld.SIZE))
		e["y"] = fposmod(float(e["y"]) + cos(th) * step, float(PopWorld.SIZE))
	# The swarm steers each insect after its own move (0x510af0..0x510b60), thins
	# the one whose `id & 0xf` equals the life left, then counts the life down.
	var bugs: Array = e["bugs"]
	var sx := Phys.s16(int(float(e["x"]) * 512.0))
	var sy := Phys.s16(int(float(e["y"]) * 512.0))
	for b in bugs:
		Insects.steer(w, b, sx, sy)
	for k in range(bugs.size() - 1, -1, -1):
		if (int(bugs[k]["id"]) & 0xf) == int(e["life"]):
			bugs[k]["gone"] = true             # a tornado carrying it lets go
			bugs.remove_at(k)
	e["life"] = int(e["life"]) - 1
	if int(e["life"]) <= 0:
		for b in bugs:
			b["gone"] = true
		e["bugs"] = []
		e["done"] = true
		events.append({"kind": "swarm_end", "swarm": e})


# The engine's 2048-step angle for a direction, matching the heading's use
# below (x += SIN, y += COS — the trig helper FUN_004e6a70).
static func _angle_to(dx: float, dy: float) -> int:
	return int(round(atan2(dx, dy) * 2048.0 / TAU)) & 0x7ff


func _swarm_search(e: Dictionary) -> void:
	if buildings == null:
		return
	var owner := int(e["owner"])
	for n in range(SWARM_SEARCH_CELLS):
		var o := spiral(n)
		var c := Vector2i(PopWorld.wrapc(int(e["cx"]) + o.x), PopWorld.wrapc(int(e["cy"]) + o.y))
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			if int(b["gx"]) != c.x or int(b["gy"]) != c.y:
				continue
			if int(b["owner"]) == owner:
				continue
			var seen: Array = e["visited"]
			if seen.has(int(id)):
				continue
			if seen.size() < SWARM_REMEMBER:
				seen.append(int(id))
			else:
				seen[rand() % SWARM_REMEMBER] = int(id)
			e["target"] = int(id)
			e["state"] = 2
			e["sub"] = 0
			return


func _swarm_raid(e: Dictionary, people) -> void:
	var b = buildings.get_building(int(e["target"])) if buildings != null else null
	if b == null:
		e["state"] = 1
		e["parked"] = false
		return
	match int(e["sub"]):
		0:
			e["sub"] = 1
		1:
			e["sub"] = 2
		2:
			var t := float(SWARM_DOOR) / 512.0
			if absf(PopWorld.wrap_deltaf(float(e["x"]), float(b["gx"]))) < t \
					and absf(PopWorld.wrap_deltaf(float(e["y"]), float(b["gy"]))) < t:
				e["sub"] = 3
		3:
			# The insects go in: sub 1, +0x53 = the approach point, +0x4f = the door;
			# the swarm stops (+0x0c |= 0x4000).
			var ap := _units_pt(b, "door_grid")
			var dr := _units_pt(b, "front_grid")
			for bug in e["bugs"]:
				bug["sub"] = Insects.SUB_IN
				bug["appr"] = ap
				bug["door"] = dr
			e["parked"] = true
			e["sub"] = 4
		4:
			# Wait until EVERY insect is hidden (+0x35 & 0x10).
			if Insects.all_hidden(e["bugs"]):
				e["sub"] = 5
		5:
			# 0x5105a9: FUN_00407490(b, P) per slot, then the sting. The
			# eject puts each one back WHERE HE WENT IN and turns him to a
			# point one cell out from the door (Buildings.put_back) — he is
			# not moved to the door or to a free cell, which is what made the
			# raided braves pop up beside the hut and jump back. A guard
			# tower's man never left the map (mode 0 moved him to the
			# marker), so he comes down where he stands, as the building
			# attack's pull does.
			var out: Array = buildings.eject_all(int(e["target"]))
			var hurt: Array = []
			var towers: Array = []
			for p in out:
				if p == null or bool(p.get("dead", false)):
					continue
				var on_tower: bool = p.has("tower")
				if on_tower:
					var tx := int(p.get("px", int(p["gx"]) * 512 + 256))
					var ty := int(p.get("py", int(p["gy"]) * 512 + 256))
					TowerOccupant.vacate(p, people)
					p["px"] = tx
					p["py"] = ty
				else:
					buildings.put_back(b, p, people)
				p["ordered"] = false
				hurt.append(p)
				towers.append(on_tower)
			events.append({"kind": "swarm_eject", "building": int(e["target"]),
				"people": hurt, "tower": towers})
			for p in hurt:
				_sting(e, p, people)
			e["sub"] = 6
			e["wait"] = SWARM_WAIT
		6:
			e["wait"] = int(e["wait"]) - 1
			if int(e["wait"]) <= 0:
				e["sub"] = 7
		7:
			# Every insect out: sub 3, its five offset pairs re-rolled (10 draws each).
			for bug in e["bugs"]:
				bug["sub"] = Insects.SUB_OUT
				Insects.reroll_offsets(bug, Callable(self, "rand"))
			e["sub"] = 8
		8:
			# Wait until EVERY insect is shown again.
			if Insects.all_shown(e["bugs"]):
				e["sub"] = 9
		_:
			# 9: velocities re-rolled (3 draws each), the swarm wanders on.
			for bug in e["bugs"]:
				bug["vx"] = rand() & 0x7f
				bug["vy"] = rand() & 0x7f
				bug["vz"] = rand() & 0x7f
			e["state"] = 1
			e["sub"] = 0
			e["parked"] = false


# A building's door / approach point in engine units, as the signed words the
# insects steer by (FUN_004044b0 / FUN_00404420; Buildings.door_point).
func _units_pt(b: Dictionary, which: String) -> Vector2i:
	var p = buildings.door_point(b, which) if buildings != null else null
	if p == null:
		return Vector2i(Phys.s16(int(b["gx"]) * 512 + 256), Phys.s16(int(b["gy"]) * 512 + 256))
	return Vector2i(Phys.s16(int(round((p as Vector2).x * 512.0))),
		Phys.s16(int(round((p as Vector2).y * 512.0))))


func _swarm_sting(e: Dictionary, people) -> void:
	var cx := int(floor(float(e["x"])))
	var cy := int(floor(float(e["y"])))
	for k in range(8):
		var c := Vector2i(cx, cy)
		if k > 0:
			var o := spiral(k - 1)
			c = Vector2i(cx + o.x, cy + o.y)
		for p in people.at_cell(c.x, c.y):
			if bool(p.get("dead", false)):
				continue
			if buildings != null and buildings.is_lodger(p):
				continue
			if int(p["state"]) == 0x17:
				continue
			if int(p["owner"]) == int(e["owner"]):
				continue
			if (int(person_flags2c.get(int(p["subtype"]), 0)) & SWARM_IMMUNE) != 0:
				continue
			_sting(e, p, people)


# One sting (0x51099b..0x5109ea): a ghost is destroyed; anyone else is
# stunned unless locked (+0x0c & 0x100000) and takes SWARM_PERSON_DAMAGE.
#
# A WILD MAN DIES OF ONE STING, in the original too (decoded 2026-10-15 for
# The playtester's "our swarm kills the wildmen instantly"). His life is 32 (type
# record 0x5a7064 + 50 + 0x0c; no binding-table row targets it, and the spawn
# FUN_004d5920 skips the 75..100% roll for a type without flag 8, so +0x6e is
# exactly 32 — popTB.exe's table 0x59fe44 agrees). The sting's 100
# (SWARM_PERSON_DAMAGE, compiled and constant.dat alike; popTB [0x5a3224])
# leaves the signed word +0x6e at -68, FUN_004da080 has no wild-man case,
# and the stun does not protect him: state 26's flags byte 0x5a6f79[26*5] is
# 0x64, bit 0 clear, so the think's tail (0x4d3b21) still calls
# FUN_004d43a0, whose a signed test of dx against 0, at-or-below (0x4d4401) sends him to state 3
# the turn after he is stung. The only gates are the global [0x895da7] & 4
# (the debug word at 0x895da4, which also holds Armageddon's "scan off"
# bit) and [0x89d17c] & 0x80 — neither set in a normal game.
#
# One call of the sting is NOT modelled: FUN_00466c80(P, 1) at 0x510993, which
# forces any victim off a vehicle first (vehicles.md 4.5). The spy's unmask
# (FUN_004de7f0 at 0x51064b and 0x5109d5: `+0xb2 = owner << 6`) is below.
func _sting(e: Dictionary, p: Dictionary, people) -> void:
	if (int(p["flags2"]) & Person.FLAG2_GHOST) != 0:
		people.remove(p)
		events.append({"kind": "ghost_gone", "person": p})
		return
	# The sting and the stun both unmask a spy (0x51064b, 0x5109d5).
	if int(p.get("subtype", 0)) == Spy.SPY:
		Spy.unmask(p)
	if (int(p["flags"]) & Person.FLAG_LOCKED) == 0:
		people.set_state(p, Person.STATE_STUNNED)
	people.damage(p, _geti("SWARM_PERSON_DAMAGE", 100), int(e["owner"]))
	events.append({"kind": "stung", "person": p})
