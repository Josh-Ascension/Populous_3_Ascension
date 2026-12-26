extends "res://sim/AISim.gd"
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
# The seam between the computer-player script VM and THIS game.
#
# `sim/AISim.gd` is the inert default that answers 0 and drops commands;
# `sim/AIMockSim.gd` is the test double. This is the real one: it answers a
# running script's questions from the live world and records what it asks for.
#
# WHAT IS HONEST HERE, and it matters more than the code:
#
# * `internal()` answers ONLY the symbols this game actually models — tribe
#   population, mana, building counts. Everything else returns 0, which is the
#   engine's own default arm for its one hole, and is not a claim that the
#   answer is zero.
# * `command()` is a LOG with SEVEN exceptions. All 168 live DO commands are
#   decoded down to their operands; nearly every one the shipped scripts USE is
#   now decoded down to its meaning too (the by-use table is
#   docs/engine/decodes/ai_worship_residue.md §10 — open: ZOOM_TO, TURN_PANEL_ON);
#   the ones without a handler here are recorded and answered 0 — which is the same
#   answer an unimplemented command has always given, and lands in the script's
#   `$n` for its next `IF` to read.
#   Five are QUERIES this seam answers: COUNT_PEOPLE_IN_MARKER,
#   GET_HEIGHT_AT_POS, GET_SPELLS_CAST, GET_NUM_ONE_OFF_SPELLS and NAV_CHECK.
#   Two are not queries at all and store nothing in the script:
#   PARTIAL_BUILDING_COUNT (a one-shot flag) and PUT_PERSON_IN_DT (the one
#   ACTION command implemented — it allocates a task). Each carries its handler
#   address and what about it is still inferred.
#   TWO OF THE SIX ARE TRUTHFULLY ZERO TODAY and that is a finding, not a gap:
#   level 1's script asks GET_SPELLS_CAST about ITSELF, and a computer player
#   that casts nothing has cast nothing; and every campaign header ships zero
#   one-off spell charges. A query that is correctly 0 is not the same thing as
#   a query nobody answered, and only the decode can tell them apart.
#
# Running the scripts with a truthful seam is worth doing before the commands
# are implemented: it exercises the VM against real numbers rather than a mock,
# it surfaces `faults` on real data, and the command log says exactly which
# commands this campaign leans on, in order, with their arguments — which is
# the input to deciding what to implement next.

const PopPerson = preload("res://sim/Person.gd")
const PopPhys = preload("res://sim/EnginePhysics.gd")
const PopMover = preload("res://sim/PersonMover.gd")
const _SaveState = preload("res://sim/SaveState.gd")
const Alliances = preload("res://sim/Alliances.gd")
const PopWorld = preload("res://sim/World.gd")
const RouteProbe = preload("res://sim/RouteProbe.gd")
const PopSpy = preload("res://sim/Spy.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const PopIdle = preload("res://sim/Idle.gd")
const PopCensus = preload("res://sim/Census.gd")
const PopCGT = preload("res://sim/CantGetThere.gd")
const AIVehicleTasks = preload("res://sim/AIVehicleTasks.gd")
const PopBuildingTypes = preload("res://sim/BuildingTypes.gd")
const PopTower = preload("res://sim/TowerOccupant.gd")
const AIScriptTok = preload("res://sim/AIScript.gd")

# Filled by Main. `people`/`buildings` are the sim modules; `mana` is the
# player's own 0..1 pool, scaled the way the panel reads it.
var people = null
var buildings = null
var mana_of: Callable = Callable()
# sim/GameConstants.gd — constant.dat, the same table the spells cast from, so
# the AI is quoted the price the player pays.
var constants = null

# What the scripts asked for, most-used first when dumped. token -> count.
var command_counts: Dictionary = {}
var commands_seen := 0
# Every internal symbol a script actually read, so the unanswered ones are
# visible rather than silently zero. symbol -> count.
var internal_counts: Dictionary = {}
# ...and the last ANSWER each got, keyed `player << 16 | symbol`. A count says
# a symbol was asked; only the value says what the script was told, and the
# difference is the whole question for a symbol that starts at 0 and moves.
# Without this, "we now answer the kill counts" and "we still answer 0" are
# indistinguishable in a log, which cost the previous session a bespoke probe.
var internal_values: Dictionary = {}
var log_commands := false


# --- The low table, 0..9 ------------------------------------------------------
#
# The VM has ALREADY applied the engine's two per-player biases before calling
# us (index 1 -> 1 + player + 1, index 6 -> 6 + player), so what arrives is
# resolved: 2..5 are BLUE/RED/YELLOW/GREEN people counts and 6..9 the kill
# counts. Tribe order is the engine's own, and blue is player 0 — the same
# order `SpriteIds.TRIBE_NAMES` uses.
const LOW_PEOPLE_BASE := 2

# --- INT_MY_NUM_KILLED_BY_HUMAN, symbols 6..9 ---------------------------------
#
# 837 reads across 25 levels in a 2,000-turn census — the second-biggest
# unanswered symbol in the campaign, and the pair to 1180 below.
#
# The low table is a descriptor array of `{ void *addr; ULONG kind; }` at
# `0x005ae490` and these four entries read, dumped from the file:
#
#   [6] addr 0x00000000  kind 99      <- the +player BIAS marker, not data
#   [7] addr 0x009608ac  kind  2
#   [8] addr 0x009608ae  kind  2
#   [9] addr 0x009608b0  kind  2
#
# Kind 2 is a zero-extended 16-bit load from [addr] (0x48f9cf), an UNSIGNED 16-bit
# read, and the three addresses are consecutive u16 — the tail of the global
# four-entry array at `0x009608aa` that `FUN_004a3960` bumps when the killer
# is the local player (`sim/People.gd`'s KILL MATRIX header). So symbol `6+p`
# is `killed_by_human[p]`: how many of tribe p's people the HUMAN has killed.
#
# AND SYMBOL 6 IS A HOLE, which is behaviour rather than an omission here. The
# bias lands a BLUE computer player on entry 6, whose kind is 99; EvalField
# bounds-checks the kind with an unsigned compare against 5 (above jumps to 0x48fa08) (0x48f9a7) and 99 fails
# it, so the read falls to the default arm and returns the zero set up beforehand, from
# the top of the function. A blue computer player therefore reads 0 here no
# matter what the array holds, and no matter WHICH tribe the human is. Nothing
# in the array is unreachable by accident: `killed_by_human[0]` is written and
# never readable through this table.
const LOW_KILLS_BASE := 6

# --- INT_*_KILLED_BY_ME (1176..1179) and INT_MY_NUM_KILLED_BY_* (1180..1183) --
#
# THE SAME ARRAY, READ FROM BOTH ENDS, and that is decoded rather than assumed:
# the two EvalField arms compute the identical base address with the roles of
# `player` and `symbol` swapped.
#
#   1176..1179  arm 0x0048f57c:
#       ecx = 3173 * player                        (the address arithmetic at 0x48f589..96)
#       return (u16) word[ecx + symbol*2 + 0x89d2b7]
#     0x89d2b7 + 2*1176 = 0x89dbe7, so this is
#       kills[player][symbol - 1176]
#
#   1180..1183  arm 0x0048f5a8:
#       esi = 3173 * symbol                        (the address arithmetic at 0x48f5ac..c0)
#       return (u16) word[esi + player*2 + 0x50ba5b]
#     0x50ba5b + 3173*1180 = 0x89dbe7 — THE SAME BASE — so this is
#       kills[symbol - 1180][player]
#
# i.e. `kills[killer][victim]`, a 4x4 of u16 at player record +0xa1f, written
# in exactly one place (`sim/People.gd:note_kill`). "X killed by me" and "mine
# killed by X" are one table transposed, not two tallies that could disagree.
#
# WHAT THE CAMPAIGN DOES WITH IT: 28 static sites in 24 levels read 1180, and
# almost all of them are the same couplet —
#     IF ( INT_MY_NUM_PEOPLE < 8 && INT_MY_NUM_KILLED_BY_BLUE > 5 )
#         DO GIVE_UP_AND_SULK ON        (or DO DEFEND_SHAMEN INT_MY_NUM_PEOPLE)
# so the symbol is the second half of a LOSING-POSITION test. Answering it
# truthfully cannot fire those commands on its own; the population clause has
# to be losing too.
const KILLS_BY_ME_BASE := 1176
const MY_KILLED_BY_BASE := 1180

# 1048 is INT_MY_MANA. 1049..1065 are the seventeen spell costs. 1066..1145 are
# building counts, per tribe, 16 apiece; 1146..1175 person counts, per tribe, 6
# apiece.
const INT_MY_MANA := 1048

# --- The spell costs, 1049..1065 ----------------------------------------------
#
# THE CENSUS ASKED FOR THESE LOUDER THAN ANYTHING ELSE. Run the whole campaign
# for 500 turns and `M_SPELL_*_COST` is four of the five most-read symbols —
# 3,036 reads of the 3,522 we were answering with zero. They are the questions
# a script asks before deciding whether it can afford to do anything, so a zero
# here does not lose a number, it sends every one of those decisions down the
# wrong arm.
#
# MAPPED BY NAME, NOT BY INDEX. The obvious reading is `symbol = 1048 +
# spell_id`, and it even holds for the first few — but the script language's
# enumeration and the engine's spell-record ids are two id spaces, and this
# project has already shipped a decoder that read the wrong one of a pair
# (morph0's two halves). Every entry below pairs the SYMBOL'S OWN NAME from
# tools/symbols.json with the constant.dat name for the same spell, so the
# mapping is checkable by eye and cannot silently slide by one.
#
# Two are unmapped and stay zero: BURN (1049) and WRATH_OF_GOD (1065) have no
# cost entry in constant.dat at all — not an oversight here, an absence there.
const SPELL_COST_CONSTANT := {
	1050: "SPELL_BLAST",        # INT_M_SPELL_BLAST_COST
	1051: "SPELL_BOLT",         # LIGHTNING — the engine calls it the bolt
	1052: "SPELL_WWIND",        # TORNADO — whirlwind
	1053: "SPELL_PLAGUE",       # SWARM — the insect plague
	1054: "SPELL_INVIS",        # INVISIBILITY
	1055: "SPELL_HYPNO",        # HYPNOTISM
	1056: "SPELL_FIREST",       # FIRESTORM
	1057: "SPELL_GARMY",        # GHOST_ARMY
	1058: "SPELL_EROSION",      # EROSION
	1059: "SPELL_SWAMP",        # SWAMP
	1060: "SPELL_LBRIDGE",      # LAND_BRIDGE
	1061: "SPELL_AOD",          # ANGEL_OF_DEATH
	1062: "SPELL_QUAKE",        # EARTHQUAKE
	1063: "SPELL_FLATTEN",      # FLATTEN
	1064: "SPELL_VOLCANO",      # VOLCANO
	1242: "SPELL_SHIELD",       # INT_M_SPELL_SHIELD_COST (0x48f93b reads spell 19's value)
}
# --- INT_CP_FREE_ENTRIES (1236) — how many ORDERS the player can still take on
#
# THE SEAM ANSWERED THIS BACKWARDS, and it was the single biggest thing standing
# between the campaign's scripts and their own commands: 174 comparison sites
# across 26 levels read it, and falling through to 0 is the engine's answer for
# a player whose order queue is COMPLETELY FULL. Every "have I room for another
# job?" in the campaign was therefore answered "no".
#
# Decoded, and re-disassembled here rather than taken on trust:
#
#   0x0048f7e4   edi = 0xa - 0x00462750(player)
#   0x00462750   edx = player + 0x74 ; ecx = 10
#                loop: if byte[edx] & 1: eax++
#                      edx += 0x52 ; ecx-- ; repeat while ecx != 0
#
# so: TEN task slots per computer player at `player+0x74`, stride 0x52, bit 0 =
# in use, and the symbol is `10 - (slots in use)`.
#
# There IS a task queue now — `tasks` below — and it is the ONE the engine
# counts: `PUT_PERSON_IN_DT` allocates a slot with `0x00462730`/`0x00462790` and
# frees it again when the order is out, so this symbol moves off 10 for as long
# as a computer player has a drum-tower job in flight.
#
# HOW FAR OFF IT STILL IS, as a number rather than a shrug: FOURTEEN script
# commands allocate a task slot (`TASK_TYPE_FOR_COMMAND` below, decoded from the
# allocator's own calling sites), and this seam implements the executor for exactly
# one of them. `unmodelled_task_allocs` counts every allocation the campaign
# asked for and did not get, so the size of the lie is measured rather than
# asserted. The engine's own AI brain allocates too — `0x004617c8` and
# `0x004619dd` are inlined copies of the same free-slot scan inside the
# computer player's think — so even a complete command set would not close it.
#
# The caveat, recorded rather than smoothed over: 3 of the 174 sites want the
# count LOW (`< 9` twice, `< 4` once — a script checking that it is BUSY), and a
# number that rarely leaves 10 makes those three all but permanently false. It
# trades a 171-site always-false class for a 3-site one.
const INT_CP_FREE_ENTRIES := 1236
const CP_TASK_SLOTS := 10

const BUILDINGS_BASE := 1066
const BUILDINGS_PER_TRIBE := 16
# Slot 0 of the count array is INT_M_BUILDING_SMALL_HUT and a small hut's thing
# subtype is 1 — see the two data arguments in `_buildings_of`.
const BUILDING_SUBTYPE_BASE := 1
const PEOPLE_BASE := 1146
const PEOPLE_PER_TRIBE := 6
const SYM_M_PERSON_SPY := 1149        # INT_M_PERSON_SPY (PEOPLE_BASE + 3)


var trace_symbols: Array = []          # --ai-sym (verification only)


func internal(player: int, symbol: int) -> int:
	internal_counts[symbol] = int(internal_counts.get(symbol, 0)) + 1
	var v := _internal(player, symbol)
	var key := (player << 16) | symbol
	# --ai-log: a vehicle count's answer, whenever it changes (the boat gates'
	# only witness; harness backlog H2 of the level-20 audit).
	# INT_M_PERSON_SPY (1149) too: cpscr043's spy-raid rung (`$18 == 2`) needs
	# BOAT > 3 and SPY > 3 on the same read, and nothing else shows the second.
	if log_commands and ((symbol >= AIVehicleTasks.SYM_M_VEHICLE_BOAT \
			and symbol <= AIVehicleTasks.SYM_G_VEHICLE_AIRSHIP) or symbol == SYM_M_PERSON_SPY) \
			and int(internal_values.get(key, -1)) != v:
		print("AI_VSYM p=%d %d=%d" % [player, symbol, v])
	elif trace_symbols.has(symbol) and int(internal_values.get(key, -1)) != v:
		# --ai-sym a,b,...: any listed INTERNAL symbol's answer when it changes.
		print("AI_SYM p=%d %d=%d turn=%d" % [player, symbol, v, _trace_turn])
	internal_values[key] = v
	return v


# What a symbol was last answered, or `miss` if that player never read it.
func last_internal(player: int, symbol: int, miss := -1) -> int:
	return int(internal_values.get((player << 16) | symbol, miss))


func _internal(player: int, symbol: int) -> int:
	if symbol >= LOW_PEOPLE_BASE and symbol < LOW_PEOPLE_BASE + 4:
		return _people_of_tribe(_acting_tribe_swap(symbol - LOW_PEOPLE_BASE))
	if symbol >= LOW_KILLS_BASE and symbol < LOW_KILLS_BASE + 4:
		# Descriptor entry 6 is the bias marker, kind 99, which fails
		# EvalField's unsigned compare against 5 — a BLUE computer player reads 0.
		if symbol == LOW_KILLS_BASE or people == null:
			return 0
		return int(people.kills_by_human(symbol - LOW_KILLS_BASE))
	if symbol >= KILLS_BY_ME_BASE and symbol < KILLS_BY_ME_BASE + 4:
		return int(people.kills_by(player, symbol - KILLS_BY_ME_BASE)) \
			if people != null else 0
	if symbol >= MY_KILLED_BY_BASE and symbol < MY_KILLED_BY_BASE + 4:
		return int(people.kills_by(symbol - MY_KILLED_BY_BASE, player)) \
			if people != null else 0
	if symbol == INT_MY_MANA:
		if mana_of.is_null():
			return 0
		# BOTH SIDES OF THE COMPARISON MUST BE IN THE ENGINE'S UNITS. Ours is a
		# 0..1 fraction; the costs below are 10,000..800,000 out of a
		# MAX_MANA of 1,000,000. Scaling this to 0..100, as it was, left every
		# `IF MY_MANA > SPELL_X_COST` comparing a two-digit number against a
		# six-digit one — always false, so a script could never afford
		# anything. The full pool is the engine's own constant, so the
		# conversion has no free parameter.
		return int(round(float(mana_of.call(player)) * float(_max_mana())))
	if SPELL_COST_CONSTANT.has(symbol):
		return _constant(String(SPELL_COST_CONSTANT[symbol]))
	if symbol == INT_CP_FREE_ENTRIES:
		return CP_TASK_SLOTS - outstanding_tasks(player)
	if symbol >= PEOPLE_BASE and symbol < PEOPLE_BASE + 5 * PEOPLE_PER_TRIBE:
		var idx := symbol - PEOPLE_BASE
		return _people_of_subtype(player, idx / PEOPLE_PER_TRIBE,
			idx % PEOPLE_PER_TRIBE)
	if symbol >= BUILDINGS_BASE \
			and symbol < BUILDINGS_BASE + 5 * BUILDINGS_PER_TRIBE:
		# The PARTIAL flag is consumed HERE, by whichever building count is
		# read next — see CMD_PARTIAL_BUILDING_COUNT.
		var partial: bool = bool(_partial_next.get(player, false))
		if partial:
			_partial_next[player] = false
		var bidx := symbol - BUILDINGS_BASE
		return _buildings_of(player, bidx / BUILDINGS_PER_TRIBE,
			bidx % BUILDINGS_PER_TRIBE, partial)
	# 1226..1235, the vehicle counts (docs/engine/decodes/ai_vehicles.md 2):
	# INT_M_VEHICLE_BOAT is the boats ready to claim (0x4f2340), the rest census
	# words.
	if symbol >= AIVehicleTasks.SYM_M_VEHICLE_BOAT \
			and symbol <= AIVehicleTasks.SYM_G_VEHICLE_AIRSHIP:
		return AIVehicleTasks.vehicle_symbol(self, player, symbol)
	return 0


# How many of the player's ten task slots are occupied — `0x00462750` verbatim,
# counting the slots at `player+0x74` (stride 0x52) whose bit 0 is set.
func outstanding_tasks(player: int) -> int:
	var slots: Array = tasks.get(player, [])
	var n := 0
	for t in slots:
		if t != null:
			n += 1
	return n


# `geti` takes the name WITHOUT the `P3CONST_` prefix — passing it with is a
# silent fallback-to-default, which docs/history/PROGRESS.md records costing a session when
# every hut capacity came back 0.
func _constant(name: String, fallback := 0) -> int:
	return int(constants.geti(name, fallback)) if constants != null else fallback


# INT_MY_MANA's answer (`player+0x94d`) without counting a script read.
func mana_units(player: int) -> int:
	if mana_of.is_null():
		return 0
	return int(round(float(mana_of.call(player)) * float(_max_mana())))


func _max_mana() -> int:
	return _constant("MAX_MANA", 1000000)


# The per-tribe blocks are indexed M/B/R/Y/G — "mine" first, then the four
# tribes — so block 0 is the asking player and 1..4 are blue..green.
func _tribe_of_block(player: int, block: int) -> int:
	return player if block == 0 else _acting_tribe_swap(block - 1)


func _people_of_tribe(tribe: int) -> int:
	# `People.count(owner, subtype)` is the sim's own tally — walking a list
	# here would be a second source of truth for the same number.
	return int(people.count(tribe)) if people != null else 0


func _people_of_subtype(player: int, block: int, sub_index: int) -> int:
	if people == null:
		return 0
	# The six per-tribe slots run brave..firewarrior in M_PERSON order, which
	# is subtype 2..7 — NOT the panel's row order (that is 2/3/6/4/5, decoded
	# in docs/formats/panel-layout.md and a different table entirely).
	var subtype := PopPerson.M_PERSON_BRAVE + sub_index
	return int(people.count(_tribe_of_block(player, block), subtype))


func _buildings_of(player: int, block: int, kind: int,
		partial := false) -> int:
	if buildings == null:
		return 0
	var tribe := _tribe_of_block(player, block)
	if tribe < 0 or tribe > 3:
		return 0
	# THE SLOT INDEX AND THE THING SUBTYPE ARE ONE APART: EvalField's arms read
	# `word[player + edx*2 + 0x32b]` with `edx = symbol - 1066`, so slot 0 is
	# INT_M_BUILDING_SMALL_HUT and a small hut's `[thing+0x2b]` is 1
	# (`BUILDING_SUBTYPE_BASE`). Pinned two ways when it was found - a
	# bijection between the slots any script reads and the subtypes any
	# computer player owns, and cpscr057/levl2079 deciding the DRUM_TOWER slot
	# alone - and confirmed from the census writer FUN_004ecac0 (B-AIW1).
	var sub := kind + BUILDING_SUBTYPE_BASE
	if sub < 0 or sub >= CENSUS_SUBTYPES:
		return 0
	# The two arrays are the engine's census (`census_of`): `count` is state 2
	# only (`P+0xb7d`), `all` is every state (`P+0xbaf`, PARTIAL_BUILDING_COUNT's
	# arm). Armed (Main, the census harness) it is the PREVIOUS turn's snapshot;
	# unarmed it is computed on the spot, which is what a snapshot taken this
	# instant would hold.
	var c: Dictionary = _census if census_armed else census_of(_live_things())
	return int(c["all" if partial else "count"][tribe][sub])


# --- THE BUILDING CENSUS (FUN_004ecac0 building arm 0x4ecf28, B-AIW1) ---------
# DECODED 2026-10-21 (ai_worship_residue.md section 1, oracle
# aiw_building_census, 400 cases). Per owner, 20 words each: `count` = buildings
# of that subtype in state 2 (normal), `all` = in ANY state (shells,
# collapsing, burning, sinking, riding included). Subtype 0x12 (the Vault) and
# 0x13 are in neither; plans are never counted. Rebuilt once per game turn
# AFTER the AI update, so a script reads last turn's numbers; the level build
# runs it once more after the object loader (`0x42b403`), so turn 0 is not empty.
const CENSUS_SUBTYPES := 20
const CENSUS_VAULT := 0x12
const CENSUS_PRISON := 0x13
const CENSUS_NORMAL_STATE := 2

var census_armed := false
var _census: Dictionary = {}


# WHICH PLAYERS THINK AT ALL — the computer-player driver FUN_00461560
# (DECODED 2026-10-23). It walks every slot below the player count [0x96eabf]
# and, per slot p:
#   0x0046158d  if 0x419480(p) != 0: next                — slot OUT OF PLAY
#   0x00461599  if player[+0x941] & 0x40: next            — GIVE_UP_AND_SULK
#   0x004615ae  if [0x89dde7 + p*...] != 1: 0x4f6c20 (territory only)
#   0x004615b8  0x4615f0 — the whole per-player AI update: the bucket
#               drain, the SCRIPT (0x0046167f -> 0x48c6b0), the task step ...
# FUN_00419480(p) is `+0xc20 == 0 || +0x949 > 0x60`, the same predicate that
# hides a tribe's panel gem: a slot the level placed nothing for starts at
# +0x949 = 0x61 (the object loader, 0x48513c — Victory.mark_absent), so ITS
# SCRIPT NEVER RUNS. Level 3 names cpscr012 for both red and yellow but places
# only yellow; running red's copy too posted every tutorial message twice
# ("Erode" totem message 70 at the same turn from players 1 and 2). A tribe
# beaten in play stops thinking once its marker ramps past 0x60.
# A SULKING player (`+0x941 & 0x40`, GIVE_UP_AND_SULK ON) is skipped too: its
# charge was given once, as command 0x1c, which follows the target by itself.
static func player_thinks(slot_active: bool, mark: int, sulks := false) -> bool:
	return slot_active and mark <= 0x60 and not sulks


# `things`: [[subtype, state, owner], ...] -> {"count": [4][20], "all": [4][20],
# "total": [4]}.
static func census_of(things: Array) -> Dictionary:
	var count: Array = []
	var every: Array = []
	var total: Array = []
	for _p in range(4):
		var a: Array = []
		var b: Array = []
		a.resize(CENSUS_SUBTYPES)
		b.resize(CENSUS_SUBTYPES)
		a.fill(0)
		b.fill(0)
		count.append(a)
		every.append(b)
		total.append(0)
	for t in things:
		var sub := int(t[0])
		var o := int(t[2])
		if sub == CENSUS_VAULT or sub == CENSUS_PRISON:
			continue
		if o < 0 or o > 3 or sub < 0 or sub >= CENSUS_SUBTYPES:
			continue
		if int(t[1]) == CENSUS_NORMAL_STATE:
			count[o][sub] += 1
		every[o][sub] += 1
		total[o] += 1
	return {"count": count, "all": every, "total": total}


func _live_things() -> Array:
	var out: Array = []
	if buildings == null:
		return out
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		var st := int(b.get("state", 0))
		if st == PopBuildings.STATE_GONE:
			continue
		out.append([int(b.get("subtype", 0)), st, int(b.get("owner", -1))])
	return out


# The census step. Call it once per game turn after the AI update.
func building_census() -> void:
	census_armed = true
	_census = census_of(_live_things())
	_census["vehicles"] = vehicle_census_of(_live_vehicles())


# --- THE VEHICLE CENSUS (FUN_004ecac0 vehicle arm 0x4ecfc9) -------------------
# DECODED (decodes/ai_vehicles.md section 2, oracle vehicle_census). The same
# census pass that counts buildings zeroes every player's five words
# `+0xba5..+0xbae` (`0x4ecc83..0x4ecc94`, inside the per-player clear loop
# that starts at `0x4ecb82`) and then adds one per live vehicle, by subtype, to
# the player named by the vehicle's census owner `V[+0xa1]` (an increment of the word
# at [ecx + eax*2 + 0xba5], at `0x4ecfeb`). The census is step 12 of the world
# turn `FUN_004ec6f0`, and the computer players' pass `FUN_00461510` runs
# before the next world turn (`0x4a59a3` then `0x4a59ad`), so every script
# symbol and task gate reads the counts the last census left: a vehicle made
# or re-owned in between is counted from the following turn. No other
# instruction writes the words. `rows`: [[census_owner, subtype], ...] ->
# [4][5] words.
const VEHICLE_CENSUS_KINDS := 5

static func vehicle_census_of(rows: Array) -> Array:
	var out: Array = []
	for _p in range(4):
		var a: Array = []
		a.resize(VEHICLE_CENSUS_KINDS)
		a.fill(0)
		out.append(a)
	for r in rows:
		var o := int(r[0])
		var sub := int(r[1])
		# An owner outside 0..3 would index past the player array in the
		# engine (no bound at 0x4ecfcb); every vehicle here is created owned.
		if o < 0 or o > 3 or sub < 0 or sub >= VEHICLE_CENSUS_KINDS:
			continue
		out[o][sub] += 1
	return out


func _live_vehicles() -> Array:
	var out: Array = []
	if vehicles == null:
		return out
	for id in vehicles.items:
		var V: Dictionary = vehicles.items[id]
		if bool(V.get("dead", false)):
			continue
		out.append([int(V.get("census_owner", V.get("owner", -1))), int(V.get("sub", 0))])
	return out


# `word player[+0xba5 + 2*sub]`: the last census's count (computed on the spot
# when no census has been armed, e.g. a test seam).
func vehicle_census_word(player: int, sub: int) -> int:
	if player < 0 or player > 3 or sub < 0 or sub >= VEHICLE_CENSUS_KINDS:
		return 0
	var v: Array = _census.get("vehicles", []) if census_armed else []
	if v.is_empty():
		v = vehicle_census_of(_live_vehicles())
	return int(v[player][sub])


# Arm the snapshot with an empty census (a test seam). In play the level build
# runs a census before the first AI update (`0x42b403`), so Main arms it with
# `building_census()` instead.
func census_arm_empty() -> void:
	census_armed = true
	_census = census_of([])
	_census["vehicles"] = vehicle_census_of([])


const PopBuildings = preload("res://sim/Buildings.gd")


func _under_construction(b: Dictionary) -> bool:
	# The engine's state 1 (the shell). NOT the 0x2000000 bit, which is the
	# sinking Vault and a rider (spell-damage.md 5).
	return int(b.get("state", 0)) == PopBuildings.STATE_UNDER_CONSTRUCTION


# --- COUNT_PEOPLE_IN_MARKER (token 1068) --------------------------------------
#
# The first command this seam actually ANSWERS rather than logs, because the
# census measured it as the biggest single lever left on the campaign: 458
# executions across 32 levels, and the study that found it put it upstream of
# `ATTACK` in more levels than anything else.
#
# Decoded at `0x004f54f0`, re-disassembled here rather than taken from the
# report, because the report's pseudocode left the loop's units ambiguous and
# that ambiguity is a factor of FOUR in the area searched:
#
#   bp   = word [marker*2 + 0x89b7a5]        the marker, x = lo byte, y = hi
#   x0   = (byte) x - 2*radius               BYTE arithmetic, so it wraps
#   y0   = (byte) y - 2*radius               toroidally for free
#   loop 2r+1 rows x 2r+1 cols, cursor += 2 per step   <- +2 HALF-CELLS = 1 cell
#     cell = 0x8a03e4 + 16*((X&0xfe)>>1) + 2048*((Y&0xfe)>>1)
#     walk word[cell+6] through the thing table, next = word[o+0x20]
#     count if byte[o+0x2a] == 1 (a PERSON) and (int8)byte[o+0x2f] == who
#
# So: a (2r+1) x (2r+1) square of WHOLE CELLS centred on the marker's cell,
# radius in cells — which is exactly `People.in_box`, the same block Convert
# and Swamp scan.
#
# NO TYPE FILTER AND NO LIVENESS FILTER. The inner loop tests only the thing's
# type byte and its owner; it never looks at the flags dword that sibling loops
# in the same module use. So the shaman counts, and every specialist counts.
#
# `who` comes off the handler at 0x00492680: token 0x422 (COUNT_WILD) -> -1,
# tokens 0x45e..0x461 -> 0..3 (blue..green), anything else evaluated as an
# ordinary field — the engine's own fallback, which our operand decode already
# records for this command.
const CMD_COUNT_PEOPLE_IN_MARKER := 1068
const WHO_WILD_TOKEN := 1058          # 0x422
const WHO_TRIBE_BASE := AIScriptTok.T_BLUE    # 0x45e, blue
const WHO_TRIBE_TOP := AIScriptTok.T_GREEN    # 0x461, green

# Set by Main from the level header; the census sets its own.
var markers: Array = []


func _who_of(arg) -> int:
	var v := int(arg.get("value", arg.get("raw", 0)))
	if v == WHO_WILD_TOKEN:
		return -1
	if v >= WHO_TRIBE_BASE and v <= WHO_TRIBE_TOP:
		return v - WHO_TRIBE_BASE
	return v


func count_people_in_marker(args: Array) -> int:
	if people == null or args.size() < 3 or markers.is_empty():
		return 0
	var id := int(args[1].get("value", 0))
	if id < 0 or id >= markers.size():
		return 0
	var m: Vector2i = markers[id]
	var r := int(args[2].get("value", 0))
	if r < 0:
		return 0
	var who := _who_of(args[0])
	var n := 0
	for p in people.in_box(m.x, m.y, r):
		if int(p.get("owner", -1)) == who:
			n += 1
	return n


# --- GET_HEIGHT_AT_POS (token 1085) -------------------------------------------
#
# THE MOST-RUN COMMAND IN REAL PLAY AFTER GET_SPELLS_CAST: level 1's computer
# player issues it 222 times in 1,200 turns. "Position" is a MARKER ID, not a
# packed coordinate — the handler evaluates its first operand and uses the
# result to index the same 256-entry marker table `COUNT_PEOPLE_IN_MARKER`
# reads.
#
# Decoded at `0x00492920`, the whole handler:
#
#   eax = EvalField(operand 0)                 ; the marker id
#   ax  = word [eax*2 + 0x89b7a5]              ; the marker, x = lo, y = hi
#   eax = ((x & 0xfe) * 2) | ((y & 0xfe) << 8) ; = 4*(16*cx + 2048*cy)
#   edi = sign-extended word at [eax*4 + 0x8a03e8]  ; cell + 4
#   UserVars[dest] = edi
#
# `0x8a03e4` is the 16-byte-per-cell world array and `+4` is its int16
# ALTITUDE — the level file's altitude block is copied straight there
# (docs/formats/level-dat.md, block `0x0000`), and `0x00404017` reads the same
# field at the four corners of a cell to build the terrain quad. So the units
# are RAW POPULOUS ALTITUDE, exactly `World.get_alt`: sea level 0, campaign
# range 0..1024. No scaling, no world-space height, no conversion.
#
# WHAT THE CAMPAIGN ASKS IT. cpscr010 (level 1's script) reads markers 35..40,
# sums them, and only if the sum is `> 0` does it read markers 25..29 and
# consider `REMOVE_HEAD_AT_POS`. Those eleven markers are two rows of adjacent
# cells — (1..6, 117) and (1..5, 4) in the level file — and every one of them
# is altitude 0 in the shipped level. They are the straits: the script is
# asking "has anyone bridged to me yet?", and the honest answer at level start
# is 0. So this query is CORRECTLY zero on a fresh level 1 and becomes non-zero
# the moment the player raises land there — which is the behaviour that was
# missing, not the number.
#
# The engine does NOT bounds-check the marker id (`word [eax*2 + 0x89b7a5]`
# with whatever EvalField returned), so an id past 255 reads whatever follows
# the table. We answer 0 instead, as `count_people_in_marker` does.
const CMD_GET_HEIGHT_AT_POS := 1085

# --- PRAY_AT_HEAD (token 1096, task 26) and GET_HEAD_TRIGGER_COUNT (1131) -----
#
# docs/engine/decodes/worship.md §1.3. `PRAY_AT_HEAD count marker` (handler
# 0x48d1bf -> FUN_004e66e0): the first free task slot (none: nothing at all), type
# 26 with `a` = count (T+0x32), `b` = marker (T+0x36), and the six INT_ATTR_AWAY_*
# bytes copied into the task (T+0x48..+0x4d) — so a later SET of them does not
# reach a task already running. No other gate: every call is a new task.
#
# The executor FUN_004cf4c0 (jump table 0x4cf930, worship.md §1.3a):
#   0  T+0 (gathered) = 0, class cursor T+0x12 = 0, T+4 = marker; state = 2.
#      Head = FUN_004f34a0 (first 5/9 in the 3x3 round the marker), refused
#      unless active (FUN_004f3590): either -> 6. c = FUN_004f3560 (already sent
#      to this head); quotas = AWAY_* * T+0x32 / 100 (idiv), the shaman's 0/1;
#      c >= T+0x32 -> 6. Else T+0x32 -= c, c comes off the quotas in
#      PRAY_REDUCE_ORDER, then the attention lock FUN_004f5c80(.., 3).
#   2  the lock again -> 3 when granted.
#   3  the class cursor advances past every zero quota; the first class with a
#      quota is gathered (FUN_004f8490, mode 1, flags 0x40, nearest the marker)
#      and parked — ONE such class a turn. The shaman step (cursor 6) takes her
#      unless FUN_004f2430 says she is busy (`+0xaf`, ai_claim) and counts her even
#      when she is locked; reaching cursor 7 the same turn runs the top-up (any
#      subtype, flags 0) to T+0x32 - gathered. Nobody gathered -> 0 (the lock is
#      kept); else -> 4.
#   4  -> 5 (FUN_004f5d10).
#   5  head again; if found: command 0x1b on it (0x4cf8a4), release the lock,
#      dispatch, restore. rem = T+0x32 - gathered: rem != 0 -> T+0x32 = rem,
#      state 0 and FUN_004f6840 (the task goes ROUND AGAIN); else -> 6.
#   6  FUN_004f6840, free the slot.
# State 1 does nothing. Note the round-again arithmetic: the next state 0 takes
# the people sent in this round off the REDUCED count a second time (they are
# both "already sent" and already subtracted), which is the engine's own sum.
#
# `GET_HEAD_TRIGGER_COUNT x y $v` (0x491c30 -> FUN_004f2900) answers the
# trigger's remaining uses (+0x6b) at BYTE coordinates — two to a cell.
const CMD_PRAY_AT_HEAD := 1096
const CMD_GET_HEAD_TRIGGER_COUNT := 1131
const TASK_TYPE_PRAY := 26
var head_at: Callable = Callable()        # (cell) -> head slot, -1 if none / inactive
var head_uses: Callable = Callable()      # (cell) -> remaining uses, 0 if no trigger
var worship_order: Callable = Callable()  # (player, people, head slot) -> int sent
var pray_orders := 0                      # rounds that reached the 0x1b order


# FUN_004e66e0. Returns "task<slot>" or "no-slot".
func pray_at_head(player: int, count: int, marker: int) -> String:
	var away: Array = []
	for a in [ATTR_AWAY_BRAVE, ATTR_AWAY_WARRIOR, ATTR_AWAY_RELIGIOUS, ATTR_AWAY_SPY,
			ATTR_AWAY_FIREWARRIOR, ATTR_AWAY_SHAMAN]:
		away.append(attrib_of(player, a) & 0xff)
	var slot := allocate_task(player, TASK_TYPE_PRAY,
		{"count": count, "marker": marker, "away": away, "party": [], "got": 0, "cursor": 0})
	if slot < 0:
		return "no-slot"
	return "task%d" % slot


# The six classes in the executor's step order (table 0x4cf94c): brave, warrior,
# firewarrior, religious, spy, shaman.
const PRAY_CLASS_ORDER := [2, 3, 6, 4, 5, 7]
# The order the already-sent count comes OFF the quotas (0x4cf5e0..0x4cf665):
# shaman, brave, spy, religious, firewarrior, warrior.
const PRAY_REDUCE_ORDER := [7, 2, 5, 4, 6, 3]


# FUN_004f3560(player, head): people of the tribe already sent to this head
# (a worshipper whose command targets it).
func pray_sent(player: int, hs: int) -> int:
	var n := 0
	if people == null:
		return 0
	for p in people.list:
		if int(p.get("owner", -1)) == player and p.has("worship") \
				and int((p["worship"] as Dictionary).get("head", -1)) == hs \
				and not bool(p.get("dead", false)):
			n += 1
	return n


# State 0's quota block (0x4cf549..0x4cf665). `away` = the six AWAY_* bytes in
# the allocator's order (brave, warrior, religious, spy, firewarrior, shaman).
# Returns {} when `sent >= n` (-> state 6), else {"n": n - sent, "quota": {..}}.
static func pray_quota_core(away: Array, n: int, sent: int) -> Dictionary:
	var quota := {
		2: int(away[0]) * n / 100, 3: int(away[1]) * n / 100,
		4: int(away[2]) * n / 100, 5: int(away[3]) * n / 100,
		6: int(away[4]) * n / 100, 7: 1 if int(away[5]) != 0 else 0}
	if sent >= n:
		return {}
	var rem := sent
	for st in PRAY_REDUCE_ORDER:
		var take := mini(int(quota[st]), rem)
		quota[st] = int(quota[st]) - take
		rem -= take
	return {"n": n - sent, "quota": quota}


func _pray_head(t: Dictionary) -> int:
	var c := _marker_cell(int(t["marker"]))
	if c.x < 0 or not head_at.is_valid():
		return -1
	return int(head_at.call(c))


# The people the gather must pass by: anyone already worshipping (state 10 on
# command 0x1b, no flag 8), the dead, and this task's own parked party.
func _pray_pool(t: Dictionary) -> Array:
	var pool: Array = []
	for p in people.list:
		if p.has("worship") or bool(p.get("dead", false)):
			pool.append(p)
	for p in t["party"]:
		if not (p in pool):
			pool.append(p)
	return pool


func _pray_gather(player: int, t: Dictionary, subtype: int, want: int, skip_tower: bool) -> void:
	var pool := _pray_pool(t)
	var shamans: Array = []
	if subtype < 0:
		for p in people.list:              # the gather never takes the shaman
			if int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN and not (p in pool):
				shamans.append(p)
				pool.append(p)
	var cell: Vector2i = t["_cell"] if t.has("_cell") else _marker_cell(int(t["marker"]))
	var got := _collect_people(player, subtype, want, pool, cell, skip_tower)
	t["got"] = int(t["got"]) + got.size()
	(t["party"] as Array).append_array(got)


# State 3, one turn (0x4cf67d..0x4cf85e).
func _pray_class_step(player: int, t: Dictionary) -> void:
	var quota: Dictionary = t["quota"]
	while int(t["cursor"]) < 7:
		t["cursor"] = int(t["cursor"]) + 1
		var k := int(t["cursor"]) - 1
		if k > 5:
			break
		var st: int = PRAY_CLASS_ORDER[k]
		if st == PopPerson.M_PERSON_MEDICINE_MAN:
			if int(quota[7]) != 0:
				var her := _shaman_of(player)
				# 0x4cf706: skipped when 0x004f2430 says she is claimed (`+0xaf`).
				if not her.is_empty() and not (her in t["party"]) and not her.has("worship") \
						and int(her.get("ai_claim", 0)) == 0:
					t["got"] = int(t["got"]) + 1        # counted even when locked (0x4cf74d)
					if (int(her.get("flags", 0)) & PopPerson.FLAG_LOCKED) == 0:
						(t["party"] as Array).append(her)
			continue
		if int(quota[st]) > 0:
			_pray_gather(player, t, st, int(quota[st]), true)
			break
	if int(t["cursor"]) != 7:
		return
	var rest := int(t["count"]) - int(t["got"])
	if rest > 0:
		_pray_gather(player, t, -1, rest, false)
	if int(t["got"]) == 0:
		t["state"] = 0                     # 0x4cf85f: round again, lock kept
	else:
		t["state"] = 4


func _tick_pray(player: int, slot: int, t: Dictionary) -> void:
	match int(t["state"]):
		0:
			t["got"] = 0
			t["cursor"] = 0
			t["party"] = []
			t["state"] = 2
			var hs := _pray_head(t)
			if hs < 0:
				t["state"] = 6             # no head, or not active (0x4f34a0 / 0x4f3590)
				return
			var q := pray_quota_core(t["away"], int(t["count"]), pray_sent(player, hs))
			if q.is_empty():
				t["state"] = 6             # `count` already on their way
				return
			t["count"] = int(q["n"])
			t["quota"] = q["quota"]
			if attention_take(player, slot, t):
				t["state"] = 3
		2:
			if attention_take(player, slot, t):
				t["state"] = 3
		3:
			_pray_class_step(player, t)
		4:
			t["state"] = 5
		5:
			var hs := _pray_head(t)
			if hs >= 0:
				var party: Array = t["party"]
				var n := int(worship_order.call(player, party, hs)) if worship_order.is_valid() else 0
				pray_orders += 1
				if log_commands:
					print("AI_PRAY_ORDER p=%d head=%d party=%d sent=%d" % [player, hs, party.size(), n])
				attention_release(player, slot)
				t["party"] = []            # dispatched and restored (0x4359b0, 0x418ce0)
			var rem := int(t["count"]) - int(t["got"])
			if rem != 0:
				t["count"] = rem
				t["state"] = 0
				_pray_restore(player, slot, t)   # FUN_004f6840
			else:
				t["state"] = 6
		6:
			_pray_restore(player, slot, t)
			free_task(player, slot)
		_:
			pass                           # state 1: nothing


# FUN_004f6840 for this task: the parked people go back (none are left after a
# dispatch) and the lock is let go.
func _pray_restore(player: int, slot: int, t: Dictionary) -> void:
	var party: Array = t.get("party", [])
	if not party.is_empty() and release_party.is_valid():
		release_party.call(player, party)
	t["party"] = []
	attention_release(player, slot)


# The whole of one round at once, for the quota tests: state 0's quotas, every
# class step, the top-up. Returns {"done", "party"} without ordering anyone.
func pray_party(player: int, count: int, hs: int, marker_cell: Vector2i) -> Dictionary:
	var out := {"done": false, "party": []}
	if people == null or count <= 0:
		return out
	var away: Array = []
	for a in [ATTR_AWAY_BRAVE, ATTR_AWAY_WARRIOR, ATTR_AWAY_RELIGIOUS, ATTR_AWAY_SPY,
			ATTR_AWAY_FIREWARRIOR, ATTR_AWAY_SHAMAN]:
		away.append(attrib_of(player, a) & 0xff)
	var q := pray_quota_core(away, count, pray_sent(player, hs))
	if q.is_empty():
		out["done"] = true
		return out
	var t := {"count": int(q["n"]), "quota": q["quota"], "party": [], "got": 0, "cursor": 0,
		"marker": -1, "_cell": marker_cell}
	while int(t["cursor"]) < 7:
		_pray_class_step(player, t)
	out["party"] = t["party"]
	return out


func head_trigger_count(args: Array) -> int:
	if args.size() < 2 or not head_uses.is_valid():
		return 0
	var c := Vector2i(PopWorld.wrapc((int(args[0].get("value", 0)) >> 1) + cell_shift.x),
		PopWorld.wrapc((int(args[1].get("value", 0)) >> 1) + cell_shift.y))
	return int(head_uses.call(c))

# Set by Main and the census: the live `sim/World.gd`.
var world = null


func height_at_pos(args: Array) -> int:
	if world == null or args.is_empty() or markers.is_empty():
		return 0
	var id := int(args[0].get("value", 0))
	if id < 0 or id >= markers.size():
		return 0
	var m: Vector2i = markers[id]
	return int(world.get_alt(m.x, m.y))


# --- GET_SPELLS_CAST (token 1076) ---------------------------------------------
#
# THE MOST-EXECUTED COMMAND OF ALL — 601 of level 1's 1,067 logged commands in
# 1,200 turns, because cpscr010 asks it under `EVERY 2`.
#
# It is a per-player, per-spell counter of spells CAST: `byte [3173*who +
# 0xc26 + spell]`, decoded at `0x00492847` and written by the spell-thing
# constructor at `0x004c18a6`. The full trace, and the three searches it took
# to find the writer, are in `AISim.note_spell_cast`.
#
#   who    operand 0. Tokens 0x45e..0x461 -> 0..3, anything else evaluated as
#          an ordinary field (`0x004927ac`). There is NO wild arm here, unlike
#          COUNT_PEOPLE_IN_MARKER.
#   spell  operand 1, evaluated. INT_EROSION and friends are the language's
#          pure constants and resolve to M_SPELL ids (10, 12, 15, ...).
#
# WHAT LEVEL 1 ASKS, and why answering it moves nothing there: cpscr010 asks
# `GET_SPELLS_CAST RED INT_BLAST`, and RED is the computer player ITSELF. A
# computer player that casts nothing has cast nothing, so 0 was already the
# engine's answer and this implementation reproduces it rather than changing
# it. The 601 executions are not 601 wrong answers. Where it does bite is the
# other 20 sites in the campaign that ask about BLUE — the human — and those
# now count real casts, because every spell in this game goes through
# `Main._queue_spell_shot`, which is our `0x004c14c0`.
const CMD_GET_SPELLS_CAST := 1076


func spells_cast_query(args: Array) -> int:
	if args.size() < 2:
		return 0
	return spell_cast_count(_tribe_of(args[0]),
		int(args[1].get("value", 0)))


# --- GET_NUM_ONE_OFF_SPELLS (token 1077) --------------------------------------
#
# How many one-off charges of one spell one player holds — the low nibble of
# the per-player availability record's byte `+20 + M_SPELL id`, which for
# player 0 is level-header byte `+20 + id` (see LevelHeader.OFF_SPELL_CHARGES).
#
#   0x00492860   who = operand 0 (0x45e..0x461 -> 0..3, else evaluated)
#                spell = EvalField(operand 1)
#                eax = 0x004c2b40(who, spell) ; UserVars[dest] = eax
#   0x004c2b40   return byte[0x96071e + 56*who + spell] & 0xf
#
# THE BRIEF'S PREMISE WAS WRONG AND IT IS WORTH SAYING: this is not the header's
# `AVAILABILITY_ONCE` mask at +0x0c. That mask is BUILDINGS. These are per-SPELL
# charge counts in a different field of the same record.
#
# WE ONLY HAVE PLAYER 0's RECORD. The engine fills players 1..3 from
# `0x0089b9f9 + 0x90*k` (copied at `0x00485f15`) — DECODED 2026-10-21
# (ai_worship_residue.md §2, oracle aiw_cpatr_load): that is computer player
# k+1's CPATR file, +0x50..+0x87, so its charge for spell s is
# `cpatr[+0x64 + s] & 0xf` — ZERO in all 76 shipped files. `who != 0` answering
# 0 is therefore the engine's turn-1 answer; per-player charges are brief
# B-AIW2. 12 of the 13 shipped calling sites ask for player 0.
#
# EVERY CAMPAIGN HEADER IS ZERO IN THIS FIELD, so the answer on turn 1 is 0.
# Charges are granted during play by GIVE_ONE_SHOT, Vaults and Stone Heads
# (`FUN_004c2cd0`, SpellCharges.add_charge), and `one_off_count` adds those.
const CMD_GET_NUM_ONE_OFF_SPELLS := 1077

# THE ONE-OFF CHARGE BYTES, PER PLAYER (B-AIW2; ai_worship_residue.md section 2,
# oracle aiw_cpatr_load): `SpellsAvailableOnce[32]` lives in each player's 56-byte
# availability record. Player 0's starts from the level header (bytes +20..+41),
# computer player k+1's from its CPATR's `+0x64 + s` (`FUN_00485e60` copies
# CPATR +0x50..+0x87; all 76 shipped files are zero there); every read is
# `& 0xf`. Every later grant (`FUN_004c2cd0` -> SpellCharges.add_charge: the
# script's GIVE_ONE_SHOT, a Vault or head grant to the WORSHIPPING tribe) is
# added on top of the start bytes.
#
# THE ENGINE HAS ONE NIBBLE, so a start byte is spent like any charge: the cast
# `0x004f4de0` reads `0x004c2b40` (the nibble) and writes it back one lower
# through `0x004c2b60` (`0x4f4e8a..0x4f4eb1`), and the human's cast does the
# same. So once SpellCharges is attached the start bytes are SEEDED into its
# counter (`SpellCharges.set_start`) and `one_off_count` reads that counter
# alone; the separate start array is only the answer while no SpellCharges
# exists (the VM tests).
# Index = M_SPELL id.
var one_off: Dictionary = {}          # tribe -> PackedByteArray(32+)
var _seeded: Dictionary = {}          # tribe -> true once its start bytes moved


func _seed_start_charges(tribe: int) -> void:
	if charges_mod == null:
		return
	var arr: PackedByteArray = one_off.get(tribe, PackedByteArray())
	for s in range(1, mini(arr.size(), 22)):
		var n := int(arr[s]) & 0x0f
		if n != 0:
			charges_mod.set_start(tribe, s, n)
	_seeded[tribe] = true


# Player 0's start bytes (kept as the property Main and the tests assign).
var spell_charges: PackedByteArray:
	get:
		return one_off.get(0, PackedByteArray())
	set(v):
		if _SaveState.pouring:
			return                 # one_off and _seeded are restored as saved
		one_off[0] = v
		_seed_start_charges(0)


# A computer player's start bytes from its CPATR record (56 bytes = +0x50..+0x87;
# the one-off bytes are record +0x14.. = file +0x64..+0x83).
func set_one_off_from_record(tribe: int, record: PackedByteArray) -> void:
	var b := PackedByteArray()
	if record.size() >= 0x14 + 32:
		b = record.slice(0x14, 0x14 + 32)
	one_off[tribe] = b
	_seed_start_charges(tribe)


# THE WHOLE START RECORD (WP06-01, DECODED: `FUN_00485e60` 0x485f0b..0x485f35).
# For computer player k+1 (k = 0 .. [0x89b799]-2) it copies 0xe dwords from
# `0x89b9f9 + 0x90*k` - the CPATR file read by `FUN_00485660` into
# `0x89b9a9 + 0x90*k`, at its +0x50 - to `0x960742 + 0x38*k`, which is
# `0x96070a + 56*(k+1)`, the player's own availability record. The campaign
# start's header copy (`0x42ca12`, 0xe dwords to `0x96070a`) covers player 0
# ONLY, so a computer player keeps its CPATR record: +0 the PERMANENT spell mask
# that `0x004c29a0` tests (`[ebp + 0x96070a] & 1<<s`, 0x4c2a03), and +4 / +8 /
# +0xc the permanent / level / once building masks `0x00408dd0` tests
# (0x408deb / 0x408df5 / 0x408dfd). Shipped CPATRs carry spells here (Blast in
# all of them), so a computer player OWNS its CPATR spells from turn 1.
func set_start_record(tribe: int, record: PackedByteArray) -> void:
	set_one_off_from_record(tribe, record)
	if record.size() < 0x10:
		return
	script_spell_mask[tribe] = record.decode_u32(0)
	script_building_masks[tribe] = [record.decode_u32(4), record.decode_u32(8),
			record.decode_u32(0xc)]


func one_off_count(tribe: int, spell: int) -> int:
	var n := 0
	var arr: PackedByteArray = one_off.get(tribe, PackedByteArray())
	if spell >= 0 and spell < arr.size() and not _seeded.has(tribe):
		n = int(arr[spell]) & 0x0f
	# The LOW nibble is the charges (`0x004c2b40`), which every grant raises
	# through `FUN_004c2cd0` (SpellCharges.add_charge): GIVE_ONE_SHOT, a Vault
	# or head grant, the human's mana income. The HIGH nibble (single-shot
	# marks, `add_single`) is a different counter and is not read here.
	if charges_mod != null and spell > 0:
		n += int(charges_mod.charges(tribe, spell))
	return mini(n, 15)


func one_off_clear(tribe: int, spell: int) -> void:
	var arr: PackedByteArray = one_off.get(tribe, PackedByteArray())
	if spell >= 0 and spell < arr.size():
		arr[spell] = 0
		one_off[tribe] = arr
	# `0x004c2c60` zeroes the ONE byte (both nibbles) and the owned bit, so the
	# counter the start bytes were seeded into goes too, whoever granted it.
	if charges_mod != null:
		charges_mod.clear_spell(tribe, spell)


func num_one_off_spells(args: Array) -> int:
	if args.size() < 2:
		return 0
	return one_off_count(_tribe_of(args[0]), int(args[1].get("value", 0)))


# --- PARTIAL_BUILDING_COUNT (token 1136) --------------------------------------
#
# NOT A QUERY AND NOT A COUNT. It takes no operands, writes no `$n` — it is not
# one of the 28 tokens whose handler stores to `UserVars` — and the name reads
# as a getter only because the community symbol table named it that way.
#
#   0x0048d6a9   or dword [player + 0x596], 0x10000
#
# That is the whole handler: it sets one bit of the player-record flags dword,
# the same dword `ONLY_STAND_AT_MARKERS` (0x800) and `SET_BUCKET_USAGE`
# (0x40000) live in. The bit is read by EvalField's BUILDING-COUNT arms, of
# which there are five — one per M/B/R/Y/G block — all identical
# (`0x0048f410`, `0x0048f44a`, `0x0048f484`, `0x0048f4be`, `0x0048f4f8`):
#
#   ecx = [player + 0x596]
#   if (ecx & 0x10000) { ecx &= ~0x10000 ; [player+0x596] = ecx
#                        return (int16) word [player + edx*2 + 0x35d] }
#   else               { return (int16) word [player + edx*2 + 0x32b] }
#
# So it is a ONE-SHOT MODIFIER on the NEXT `INT_M_BUILDING_*` read, which
# switches it from the per-player count array at `+0x32b` to a parallel one at
# `+0x35d` and clears itself. Two arrays of 25 u16 (0x35d - 0x32b = 0x32).
# cpscr010 uses it exactly that way: `DO PARTIAL_BUILDING_COUNT` and then
# `IF (INT_M_BUILDING_SMALL_HUT > 0)`.
#
# DECODED 2026-10-21 (ai_worship_residue.md §1, oracle aiw_building_census):
# `edx` holds the WHOLE symbol, so `+0x32b` is P + 0xb7d + 2*subtype and
# `+0x35d` is P + 0xbaf + 2*subtype, both rebuilt every turn by the census
# FUN_004ecac0: +0xb7d counts the owner's buildings in state 2 ONLY,
# +0xbaf counts them in ANY state (shells, burning, sinking, ...), subtypes
# 0x12/0x13 in neither. The earlier displacement search could not find a
# writer for `+0x32b` because nothing writes `+0x32b`.
#
# Here (until brief B-AIW1) "partial" still means only a shell (state 1,
# `Buildings.STATE_UNDER_CONSTRUCTION`): the second array counts it, the first
# does not — the engine's first array also drops states 3..6. The one-shot FLAG
# is on the engine's own schedule.
const CMD_PARTIAL_BUILDING_COUNT := 1136

# player -> the flag, consumed by the next building-count read.
var _partial_next: Dictionary = {}


# --- NAV_CHECK (token 1122) ---------------------------------------------------
#
# "Can I get at that tribe over land." 92 static sites in 11 levels, and it is
# UPSTREAM OF `ATTACK` in every one of them: the campaign's attack idiom is
#
#     SET $18 512
#     EVERY 64 { IF ($17 < $16) { SET $19 $18 ; SET $17 $16 } }   ; arm
#     IF ($19 > 0) { DECREMENT $19 1
#         IF ($19 == 0) {
#             DO NAV_CHECK BLUE ATTACK_BUILDING INT_NO_SPECIFIC_BUILDING 0 $6
#             IF ($6 == 1) { DO ATTACK ... ; INCREMENT $16 1 } } }
#
# and `$16` advances only inside the `ATTACK` arm, so an answer that is never 1
# leaves `$17 == $16` and the countdown is never re-armed. A false NAV_CHECK
# does not delay a level's attacks, it ENDS them. That is why this is answered
# with real connectivity rather than a constant.
#
# DECODED, D3DPopTB.exe. Jump table `0x0048e770` entry 94 = `0x0048d496`, a
# thunk into the worker `0x00491db0`, read instruction by instruction:
#
#   op0  TRIBE. a token range test, 0x45e..0x461, -> the record
#        `3173*(token) + 0x53b0b2`, which for token 0x45e is exactly the player
#        record base 0x0089d1c8, i.e. BLUE = player 0. Anything outside that
#        range goes through EvalField and indexes the same array — the same
#        fallback `_tribe_of` already implements.
#   op1  MODE. `0x42e/0x42f/0x430` -> 0/1/2 = ATTACK_MARKER / ATTACK_BUILDING /
#        ATTACK_PERSON (0x00491e43).
#   op2  EvalField'd. In mode 1 a building model id; in mode 0 a MARKER ID.
#   op3  EvalField'd. Non-zero LATCHES the chosen target into the player record
#        (`0x00492009`: byte +0x5b0 = 1, word +0x5aa = the target's position,
#        word +0x5ac = the target thing's id) — and `0x00492068` clears +0x5b0
#        again unless the final answer is 1. 88 of the 92 shipped sites pass 0.
#   op4  the destination variable (QUERY_DEST[1122] = 4).
#
#   TARGET, mode 1 (0x00491f09):
#       if (op2 != 0x4c7) t = 0x004f5240(enemy, op2)   first building of that model
#       if (!t)           t = 0x004f6100(enemy)        a random building, skipping
#                                                     model 0xa (RECONVERSION)
#       if (!t)           t = 0x004f6180(enemy)        a random person
#       if (!t)           RESULT = -1
#   TARGET, mode 2 (0x00491f47): `0x004f25a0(enemy)` = `[enemy+0x89d]`, then the
#       same two fallbacks. No shipped script uses this mode.
#   TARGET, mode 0: ebp stays null, so `0x00491fd1` reads the marker table
#       `word [op2*2 + 0x0089b7a5]` — a position, and the result is never -1.
#
#   THEN: from = `0x004f6020(me)`, to = the target cell, and
#   RESULT = `0x004f2c70(me, from, to)` -> 1 if a route exists, 0 if not.
#   `UserVars[dest] = RESULT` at 0x0049207c.
#
# SO THE RETURN CONVENTION IS THREE-VALUED: **1 a route exists, 0 no route,
# -1 that tribe has nothing to attack at all.** Only 1 is a go; the scripts all
# test `== 1`.
#
# A DECODED BULLFROG BUG, REPRODUCED. `INT_NO_SPECIFIC_BUILDING` is internal
# symbol 1223 = 0x4c7, and EvalField's arm for it (`0x0048f73b`) is
# a zeroing of eax and a return — it evaluates to **0**. The guard compares the EVALUATED
# operand against 0x4c7, the symbol's own INDEX, so the "no specific building"
# escape never fires and the engine looks for model **0** — `M_BUILDING_TEPEE`,
# a real building. Traced end to end rather than assumed: cpscr033's operand is
# Fields[135] = {type 2 INTERNAL_VAL, value 1223}, the handler EvalFields it
# (0x00491e90), and the same mistake appears at exactly one other site in the
# image (`0x004e607f`, the ATTACK task executor) and nowhere else — a byte
# search for the immediate 0x4c7 across the whole binary returns those two.
# Net effect is nearly the intent, because a tribe with no tepee falls through
# to "any building", but it is NOT the same: a tribe that owns a tepee is
# navigated to by its tepee.
const CMD_NAV_CHECK := 1122
const NAV_ATTACK_MARKER := 1070       # 0x42e -> mode 0
const NAV_ATTACK_BUILDING := 1071     # 0x42f -> mode 1
const NAV_ATTACK_PERSON := 1072       # 0x430 -> mode 2
const NAV_NO_SPECIFIC_BUILDING := 1223  # the `cmp ..., 0x4c7` the engine gets wrong
const NAV_SKIP_MODEL := 10            # a byte compare of +0x2b with 0xa in 0x004f6100
const NAV_NO_TARGET := -1             # a store of 0xffffffff to a local at 0x00491f74

const PopAINav = preload("res://sim/AINav.gd")

# The land-connectivity oracle. Owned here because the seam is what asks; the
# module itself knows nothing about the AI.
var nav = PopAINav.new()

# The `op3` latch, `player -> {"cell": Vector2i, "thing": int}`. Implemented
# because it is the second of this routine's two effects and a half-implemented
# routine is a wrong one — but NOTHING HERE READS IT, exactly like the grief
# timer in `sim/People.gd`. The engine's consumers are the attack-task
# allocators that read player record +0x5aa/+0x5ac; this project has no task
# queue. The debt is the consumer, not the decode.
var nav_target: Dictionary = {}


func nav_check(player: int, args: Array) -> int:
	if args.size() < 4 or world == null:
		return 0
	var enemy := _tribe_of(args[0])
	var mode := int(args[1].get("value", args[1].get("raw", 0)))
	var what := int(args[2].get("value", 0))
	var latch := int(args[3].get("value", 0)) != 0
	var to := Vector2i(-1, -1)
	var thing := -1
	if mode == NAV_ATTACK_MARKER:
		if what < 0 or what >= markers.size():
			return 0
		to = markers[what]
	else:
		var t: Dictionary = _nav_target(enemy, mode, what)
		if t.is_empty():
			_nav_log(player, enemy, mode, Vector2i(-1, -1), Vector2i(-1, -1), NAV_NO_TARGET)
			return NAV_NO_TARGET
		to = t["cell"]
		thing = int(t["thing"])
	# `0x00492009` (the UN-nudged target), and `0x00492068` takes it back
	# again if the answer is not 1.
	if latch:
		nav_target[player] = {"cell": to, "thing": thing}
	# 0x004f6020: the latch, else the shaman's level-file cell (B-AIW3).
	var from := _base_cell(player)
	if from.x < 0:
		return 0
	# 0x0049203b: the destination nudge FUN_004f5d30, every mode.
	var tw := PopAINav.nudge(PopAINav.word_of(to), _nav_blocked, spiral_off)
	var r := nav_query(player, PopAINav.word_of(from), tw)
	if latch and r != 1:
		nav_target.erase(player)
	_nav_log(player, enemy, mode, from, PopAINav.cell_of_word(tw), r)
	return r


# `FUN_004f2c70(player, from, to)`: the free person, then a real route plan
# (AINav.route_query; docs/engine/decodes/nav_check.md). `nav_route` is Main's
# — it owns the planner, the people and the buildings. Without it (unit tests,
# the mock seam) the answer falls back to land connectivity, the superset the
# engine's planner can only narrow.
var nav_route: Callable = Callable()     # (player, from_word, to_word) -> -1/0/1


func nav_query(player: int, from_w: int, to_w: int) -> int:
	if not nav_route.is_null():
		return int(nav_route.call(player, from_w, to_w))
	var a := PopAINav.cell_of_word(from_w)
	var b := PopAINav.cell_of_word(to_w)
	return 1 if nav.reachable(world, a.x, a.y, b.x, b.y) else 0


# FUN_00518200(centre, 0) != 0 on the marker cells (the obstruction bit).
func _nav_blocked(c: Vector2i) -> bool:
	var mk := func(x: int, y: int) -> int:
		return buildings.marker_building_on_cell(x, y) if buildings != null else -1
	return PopAINav.stand_code(world, mk, c) != 0


# `--nav-log`: one AI_NAV line per NAV_CHECK (audit hook H-AI).
var nav_log := "--nav-log" in LaunchArgs.user_args()
var turn_for_log := -1


func _nav_log(player: int, enemy: int, mode: int, from: Vector2i, to: Vector2i, r: int) -> void:
	if nav_log:
		print("AI_NAV turn=%d p=%d target_tribe=%d mode=%d from=(%d,%d) to=(%d,%d) -> %d"
			% [turn_for_log, player, enemy, mode, from.x, from.y, to.x, to.y, r])


# The three-step target chain of `0x00491f09` / `0x00491f47`. Returns {} for
# the engine's "nothing to attack", which is what makes the answer -1.
func _nav_target(enemy: int, mode: int, what: int) -> Dictionary:
	if mode == NAV_ATTACK_BUILDING and what != NAV_NO_SPECIFIC_BUILDING:
		var b := _nav_first_building(enemy, what)
		if not b.is_empty():
			return b
	elif mode == NAV_ATTACK_PERSON:
		# `0x004f25a0` is one instruction - `[enemy + 0x89d]`: the tribe's
		# SHAMAN (the census stores subtype 7 there, 0x4ece08 -
		# ai_worship_residue.md section 9; B-AIW7). No shipped script uses this
		# mode. No shaman falls through to the same two fallbacks as any miss.
		var sh := _shaman_of(enemy)
		if not sh.is_empty():
			return {"cell": Vector2i(int(sh["gx"]), int(sh["gy"])), "thing": -1,
				"subtype": PopPerson.M_PERSON_MEDICINE_MAN, "ref": sh}
	var rb := _nav_random_building(enemy)
	if not rb.is_empty():
		return rb
	return _nav_random_person(enemy)


func _nav_first_building(owner: int, model: int) -> Dictionary:
	for b in player_buildings(owner):
		if int(b.get("subtype", -1)) == model:
			return {"cell": Vector2i(int(b["gx"]), int(b["gy"])), "thing": int(b["id"])}
	return {}


# `0x004f6100`: draw `seed % count` off the SHARED stream, walk the player's
# building list that many links, and keep the last candidate that is not model
# 0xa — so the answer is the LAST non-0xa entry among the first `r+1`, not the
# `r`th. The emptiness test comes FIRST (a self-test of the count, zero exits, at 0x004f6111,
# before the LCG at 0x004f6115), so a tribe with no buildings does not disturb
# the shared stream; the draw does happen when the walk finds only model 0xa.
func _nav_random_building(owner: int) -> Dictionary:
	var pool := _nav_pool_buildings(owner)
	if pool.is_empty():
		return {}
	var r: int = int(rng_next()) % pool.size()
	var pick := -1
	for i in range(pool.size()):
		if i > r:
			break
		if int(pool[i]["subtype"]) != NAV_SKIP_MODEL:
			pick = i
	if pick < 0:
		return {}
	return {"cell": Vector2i(int(pool[pick]["gx"]), int(pool[pick]["gy"])),
		"thing": int(pool[pick]["id"])}


# `0x004f6180`: the same draw over the person list, with no type filter.
func _nav_random_person(owner: int) -> Dictionary:
	if people == null:
		return {}
	var pool: Array = []
	for p in people.list:
		if int(p.get("owner", -1)) == owner:
			pool.append(p)
	if pool.is_empty():
		return {}
	var r: int = int(rng_next()) % pool.size()
	var p2: Dictionary = pool[mini(r, pool.size() - 1)]
	# `subtype` is not part of `0x004f6180`'s answer — the engine re-reads the
	# thing record every turn through `word[task+0x32]` and asks it directly
	# (a byte compare of +0x2b with 7 at 0x004cbb38). This sim has no thing table, so
	# the answer travels with the target instead.
	return {"cell": Vector2i(int(p2["gx"]), int(p2["gy"])), "thing": -1,
		"subtype": int(p2.get("subtype", 0)), "ref": p2}


func _nav_first_person(owner: int) -> Dictionary:
	if people == null:
		return {}
	for p in people.list:
		if int(p.get("owner", -1)) == owner:
			return {"cell": Vector2i(int(p["gx"]), int(p["gy"])), "thing": -1,
				"subtype": int(p.get("subtype", 0)), "ref": p}
	return {}


func _nav_pool_buildings(owner: int) -> Array:
	return player_buildings(owner)


# `player+0x885`, the per-player building list (next `+8`), as every AI walker
# reads it: rebuilt each turn by the census FUN_004ecac0, which walks the live
# list [0x890324] (newest first) and pushes each building at its owner's head
# (0x4ecf57/0x4ecf5a) — so it runs OLDEST FIRST, by creation (`born`,
# Buildings.register). Subtypes 0x12 (the Vault) and 0x13 are never linked
# (compares against 0x12 and 0x13, each skipping on equal, at 0x4ecf2d..0x4ecf35).
const LIST_SKIP_VAULT := 0x12
const LIST_SKIP_13 := 0x13


func player_buildings(owner: int) -> Array:
	var pool: Array = []
	if buildings == null:
		return pool
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != owner:
			continue
		var sub := int(b.get("subtype", 0))
		if sub == LIST_SKIP_VAULT or sub == LIST_SKIP_13:
			continue
		pool.append(b)
	pool.sort_custom(func(x: Dictionary, y: Dictionary) -> bool:
		return int(x.get("born", 0)) < int(y.get("born", 0)))
	return pool


# WHERE THE ASKING PLAYER MEASURES FROM — `0x004f6020(me)`, which is
#
#     if (byte [me + 0x5b4]) return word [me + 0x36a] ; else word [me + 0x5a2]
#
# DECODED (R.6; re-checked 2026-10-21, ai_worship_residue.md §3, oracle
# aiw_base_point): +0x5a2's one writer is the ABSOLUTE store
# `[ecx + esi*4 + 0x89d76a]` at 0x485b9a (FUN_00485b00, the level-object
# fixup) — the owner's level-file SHAMAN cell as x/y half-cell bytes; the
# displacement search below could not see it. +0x36a/+0x5b4 is the CONSTRUCT
# base move (0x004c6fd0). That getter is `_base_cell` (the latch, else
# `_home_5a2`); nav_check asks `_base_cell(player)` (B-AIW3, built). This
# function survives only as `_home_5a2`'s fallback when no shaman cell is known.
# The old searches, kept: `popdisp.py 0x5a2` returned 8 reads in the four
# copies of the getter; `popdisp.py 0x36a` returned 12 with one store.
#
# The stand-in is the player's own first PERSON, then its first building. A
# person is chosen first on merit, not to move a number: a person always stands
# on a land cell, whereas a building's origin cell is only guaranteed to be in
# its footprint — and what this function has to name is a cell on the asking
# player's own landmass.
func _nav_base_cell(player: int) -> Vector2i:
	var p := _nav_first_person(player)
	if not p.is_empty():
		return p["cell"]
	var b := _nav_pool_buildings(player)
	if not b.is_empty():
		return Vector2i(int(b[0]["gx"]), int(b[0]["gy"]))
	return Vector2i(-1, -1)


# --- PUT_PERSON_IN_DT (token 1097) — the first ACTION command implemented -----
#
# Every command before this one was a QUERY: the seam answered a number and the
# script branched on it. This one changes the world, and a human watching the
# game can see it happen — a computer player's firewarrior walks across the map
# and goes into a drum tower.
#
# THE CHAIN, decoded from D3DPopTB.exe (ImageBase 0x400000):
#
#   dispatcher 0x0048cc60, jump table 0x0048e770 entry (1097 - 0x404 = 69)
#     = 0x0048d22b, a five-instruction thunk into the worker 0x004925e0
#   0x004925e0  three EvalField operands, then 0x004e67b0(player, a, b, c)
#   0x004e67b0  slot = 0x00462730(player)          ; first FREE task slot, or -1
#               if (slot == -1) return             ; 0x004e67c9 — do nothing
#               dt  = 0x004f33d0(player, b | c<<8) ; find MY drum tower there
#               if (!dt) return                    ; 0x004e67f3
#               walk dt's six occupant slots at +0x86:
#                 if occupant subtype == a  -> return   ; 0x004e6838
#                 if occupant subtype == 7  -> return   ; 0x004e683d (the shaman)
#               0x00462790(player, slot, TYPE 7, dt index, a, 0, 0)
#
# So the command's whole job is to ALLOCATE A TASK. What the task then does is
# the executor `0x004c8910` (task dispatch table `0x00462568` entry 7), a state
# machine on slot `+0x78` that this project reproduces in `_tick_put_in_dt`
# below.
#
# OPERANDS: `PUT_PERSON_IN_DT INT_FIREWARRIOR 64 204`
#   0  the M_PERSON subtype to send  (the corpus uses only 4 RELIGIOUS and
#      6 SUPER_WARRIOR — "firewarrior" is the game's name for subtype 6)
#   1  x, in HALF-CELLS — the same byte units the marker table uses
#   2  y, likewise
#
# THE BUILDING SEARCH, `0x004f33d0`: start at the half-cell pair MINUS (2,2),
# then step +2 three times on each axis — a 3x3 block of WHOLE CELLS centred on
# `byte >> 1`, done in byte arithmetic so it wraps toroidally. Inside each cell
# it walks the thing list for `owner == me && type == 2 (building) &&
# subtype == 4 && [+0x2c] != 1`.
#
# SUBTYPE 4 IS THE DRUM TOWER, and that is four independent readings agreeing
# rather than the command's name:
#   * the AI's own building-count array runs SMALL_HUT, MEDIUM_HUT, LARGE_HUT,
#     DRUM_TOWER, ... (symbols 1066..1081), so DRUM_TOWER is index 3 — one less
#     than every thing-record subtype this project has confirmed;
#   * `M_BUILDING_LIBRARY` is 0x12 in the engine's own compare of +0x2b with 0x12
#     (Main's MODEL_VAULT note), which places the Multiverse DLL's name list one
#     step later than its own printed order — and under that shift DRUM_TOWER
#     lands on 4;
#   * `LevelObjects` already names 1 = basic hut, 3 = upgraded hut, 7 = warrior
#     hut, 18 = Vault, all of which fit the same shift and none the raw list;
#   * and the strongest, because the level file never states it: cpscr019's
#     three operand pairs (64,204), (52,198), (60,198) resolve to cells
#     (32,102), (26,99), (30,99), and levl2018 ships a RED subtype-4 building
#     on each of those three cells exactly. 21 of them on the map, and the
#     script names three of the 21 by coordinate.
#
# A drum tower's capacity is 1 (`smoke.json` subtype 4, the type record's
# `+0x20`), which is why "is one of this subtype already in?" and "is it full?"
# are the same question there.
const CMD_PUT_PERSON_IN_DT := 1097
const DT_BUILDING_SUBTYPE := 4        # a byte compare of +0x2b with 4 at 0x004f3454
const DT_SEARCH_SPAN := 3             # the constant 3 loaded into a register and a local
# (0x004f3454 also tests the thing TYPE, a byte compare of +0x2a with 2,
# building; every record in `buildings.items` is one, so no code repeats it.)
const DT_BUSY_STATE := 1              # a byte compare of +0x2c with 1, not-equal means FOUND
const M_PERSON_MEDICINE_MAN := 7      # a compare with 7, equal returns, at 0x004e683a
# stores of 6 to +4 and 4 to +8 at 0x004c8995 — the two subtypes the task
# wants when operand 0 evaluates to zero. No shipped script does that (all 175
# statements pass INT_RELIGIOUS or INT_FIREWARRIOR), so this arm is decoded and
# untested against data.
const DT_DEFAULT_WANT_A := 6
const DT_DEFAULT_WANT_B := 4
const TASK_TYPE_PUT_IN_DT := 7        # `push 7` at 0x004e6865

# THE SCRIPT'S COORDINATES ARE LEVEL-FILE COORDINATES, and `World.recenter_shift`
# moves the whole map on load. `Main` already shifts the marker table for exactly
# this reason; a script's own literal half-cell pairs need the same treatment, or
# the drum-tower search looks 60-odd cells from where cpscr019 meant and finds
# nothing at all. (It found nothing at all — that is how this line got written.)
# Zero in a test or a census that builds its own world in the game frame.
var cell_shift: Vector2i = Vector2i.ZERO

# The last PUT_PERSON_IN_DT outcome, for the `--ai-log` line.
var _last_dt_outcome := ""

# --- WHAT `player + 0xc22` IS, and therefore what the turn gate's phase is ----
#
# It is the player's OWN TRIBE INDEX, 0..3 — the index into every per-computer-
# player table in the game. The previous session left the dispatcher's turn gate
# LABELLED rather than implemented because this byte was undecoded and picking a
# phase would have been fitting a constant (rule 7). It is decoded now, so the
# gate is implemented in `tick_tasks` below and the phase has no free parameter:
# it is the player number this seam is already handed.
#
# WHICH SEARCHES WERE RUN, because CLAUDE.md asks:
#   `popdisp.py 0xc22` (a byte search for the little-endian displacement, then
#   re-disassembly from several backward offsets) finds **218 distinct access
#   sites and ZERO writers** — every one is a byte load from [reg+0xc22],
#   a sign-extended byte load from [reg+0xc22], or a byte compare of it with a register. The field is
#   filled in BULK, exactly the shape this file's own notes warn about, and the
#   writer is NOT located. Its meaning is pinned from consumers instead, five
#   ways that cannot all be coincidence:
#
#   1. `0x004c29b3`: a shift left of 1 by the field — a tribe BITMASK.
#      Only a small index can be shifted by.
#   2. `0x0047a573`: a byte compare of +0xc22 with [0x0089c6f0] — the UI's
#      "is this record the LOCAL player".
#   3. Every arithmetic use is `[v*48 + 0x009607ea]`, and `0x00485e80` zero-fills
#      exactly `0x30` dwords = 192 bytes = **4 records of 48** there. 48 is
#      `cpatr###.dat`'s `Attribs[48]`, which `sim/AIScript.gd` already models
#      per player; 4 is the tribe count.
#   4. `0x00461dfd` (the computer-player init) writes `attribs[v][43] = 12`, and
#      index 43 is `SPELL_DELAY`. A default spell delay, by name.
#   5. THE ONE NO FILE STATES: the ATTACK task copies `attribs[11,12,13,16,17,19]`
#      into six consecutive task bytes, and its executor spends those six on
#      person subtypes **2,3,4,5,6,7 in that order** — AWAY_BRAVE→BRAVE,
#      AWAY_WARRIOR→WARRIOR, AWAY_RELIGIOUS→RELIGIOUS, AWAY_SPY→SPY,
#      AWAY_FIREWARRIOR→SUPER_WARRIOR, AWAY_SHAMAN→MEDICINE_MAN. Six for six,
#      with DEFENSE_RAD_INCR, MAX_DEFENSIVE_ACTIONS and ATTACK_PERCENTAGE
#      correctly skipped. An index base one out breaks all six.
#
# The attribute indices below are the ones this file needs; the names are
# `tools/dump_ai_scripts.py`'s ATTR_NAMES, which come from the original
# compiler's reserved-word table.
const ATTR_AWAY_BRAVE := 11           # -> M_PERSON_BRAVE 2
const ATTR_AWAY_WARRIOR := 12         # -> M_PERSON_WARRIOR 3
const ATTR_AWAY_RELIGIOUS := 13       # -> M_PERSON_RELIGIOUS 4
const ATTR_AWAY_SPY := 16             # -> M_PERSON_SPY 5
const ATTR_AWAY_FIREWARRIOR := 17     # -> M_PERSON_SUPER_WARRIOR 6
const ATTR_AWAY_SHAMAN := 19          # -> M_PERSON_MEDICINE_MAN 7
const ATTR_EMPTY_AT_WAYPOINT := 26    # `0x00960804`, read then ZEROED
const ATTR_RETREAT_VALUE := 28        # `0x00960806`
const ATTR_BASE_UNDER_ATTACK_RETREAT := 29   # `0x00960807`
const ATTR_MAX_ATTACKS := 25          # `0x00960803`, the ATTACK quota
const ATTR_DONT_USE_BOATS := 22       # `0x00960800`, read then ZEROED
const ATTR_GROUP_OPTION := 34         # `0x0096080c`
const ATTR_DONT_GROUP_AT_DT := 42     # `0x00960814`, read then ZEROED
# The six AWAY_* attributes in the order the ATTACK worker copies them, paired
# with the person subtype each one buys. This IS the decode of item 5 above.
const ATTACK_AWAY_CLASSES := [
	[ATTR_AWAY_BRAVE, 2], [ATTR_AWAY_WARRIOR, 3], [ATTR_AWAY_RELIGIOUS, 4],
	[ATTR_AWAY_SPY, 5], [ATTR_AWAY_FIREWARRIOR, 6], [ATTR_AWAY_SHAMAN, 7],
]

# --- `STATE_*` IS THE TASK-TYPE ENABLE MASK, AND ITS BIT *IS* THE TASK TYPE ---
#
# `sim/AISim.gd` has carried `state_flags` and `AIScript.STATE_TOGGLES` since the
# VM was written: `DO STATE_<X> ON|OFF` sets or clears bit `X - 1028` of a
# per-player mask, straight out of `0x0048cc94` —
#
#   ecx = token - 0x404                ; ecx = token - 1028
#   token == 0x3fe  -> player[+0x59a] |= 1 << ecx
#   token == 0x3ff  -> player[+0x59a] &= ~(1 << ecx)
#
# **and until this session nothing in the project read it** — the same shape as
# the drone stems and `bigfade_open_sea_row`, a correct decode with no consumer.
# `can_allocate` below is its first, because `0x004627f0` refuses to allocate a
# task of type T unless bit T of `player+0x59a` is set.
#
# THE BIT NUMBER AND THE TASK TYPE ARE THE SAME NUMBER. Neither the symbol table
# nor the dispatch table says so, and it lands seven times out of seven against
# types this project had already decoded from the immediate argument pushed at the allocator's own
# calling sites:
#
#   type 0  STATE_CONSTRUCT_BUILDING    <- BUILD_DRUM_TOWER / BUILD_AT
#   type 4  STATE_SEND_GHOSTS           <- SEND_GHOST_PEOPLE
#   type 6  STATE_TRAIN_PEOPLE          <- TRAIN_PEOPLE_NOW
#   type 7  STATE_POPULATE_DRUM_TOWER   <- PUT_PERSON_IN_DT
#   type 11 STATE_PREACH                <- PREACH_AT_MARKER
#   type 14 STATE_SPELL_OFFENSIVE       <- SPELL_ATTACK
#   type 20 STATE_AUTO_ATTACK           <- ATTACK          (this session)
#
# ...and it names the FIVE DEAD EXECUTOR ENTRIES this project already
# reproduces. Types 10, 12, 21, 22 and 23 are STATE_SPELL_DEFENCE,
# STATE_BUILD_WALLS, STATE_SHAMAN_DEFEND, STATE_FLATTEN_BASE and
# STATE_BUILD_OUTER_DEFENCES — cut TASKS, not a decode hole. (The
# STATE_SPELL_DEFENCE COMMAND is live: it drives FUN_0045ff30, the shaman's
# tower — `shaman_defence_turn` below, docs/engine/guard-tower.md §7.2.) Two of the five
# have a second, independent tell: token 1038 (STATE_SPELL_DEFENCE, bit 10) has
# its own three-operand handler `0x0048ccef` and is NOT in this family at all,
# and token 1049 (STATE_SHAMAN_DEFEND, bit 21) is one of the tokens the VM sends
# to its default arm. Three tables agree about which features were removed.
#
# The types past 23 (24 GUARD, 25 SEND_ALL, 26 PRAY, 27 PATROL, 28 DEFEND_SHAMEN)
# have no STATE_ token and therefore no bit that could ever be set — and their
# allocation sites are exactly the ones that do NOT call the gate. Consistent,
# rather than a hole; `can_allocate` is only asked about types that ask.

# --- THE ALLOCATION GATE, `0x004627f0(player, type, arg)` --------------------
#
# Twenty-four relative-call sites (`popcalls.py`; `popxref.py` finds none, which
# means nothing). Two guards in series:
#
#   0x00462802   if !(player[+0x59a] & (1 << type)): return 0
#   0x0046281b   jump through [type*4 + 0x00462c4c]         ; 21 per-type arms
#
# The per-type arms are quotas. Two are decoded here:
#
#   type 0x14 (ATTACK), 0x00462c17:
#       bl = attribs[MAX_ATTACKS] ; eax = 0x00462d40(player, 0x14)
#       return bl > eax           ; 0x00462d40 counts slots in use whose
#                                 ; type byte (+0x85) equals the argument
#   type 1, 0x0046284d: refuse once two slots already carry type 1.
#
# `SET INT_ATTR_MAX_ATTACKS 2` is the second statement of cpscr033, right after
# `DO STATE_AUTO_ATTACK ON` — the two halves of this gate, named, in the order
# the gate reads them. The other nineteen arms are NOT decoded and are allowed
# through; each is a `cmp` against another attribute or another slot census, and
# the honest failure mode of letting them pass is that this seam allocates where
# the engine would have refused, which `unmodelled_task_allocs` already measures
# from the other side.
const TASK_TYPE_ATTACK := 20          # the argument 0x14 at 0x004e61cc
const TASK_QUOTA_TYPE_1 := 2          # a signed compare with 2, at-or-above refuses, at 0x0046286c


# `0x004627f0`. True when a task of this type may be allocated.
func can_allocate(player: int, type: int) -> bool:
	# 0x00462802 — the STATE_ mask, `state_flags` from AISim.
	if not get_state(player, type):
		return false
	# ALL TWENTY-ONE ARMS, decoded 2026-10-03 (table 0x00462c4c). Most are
	# "one at a time"; four also want more than four slots left free
	# (`10 - busy > 4`), so a busy player stops starting chores.
	var n := tasks_of_type(player, type)
	match type:
		0:
			# 0x00462822: `0x004f67b0` (free people — waiting, in no task, not
			# the shaman) against `0x004f5d20`, which just returns 2.
			return _free_people_count(player) >= CONSTRUCT_BUILDERS
		1:
			return n < TASK_QUOTA_TYPE_1
		2, 4, 7, 9, 14, 17, 18, 19:
			return n < 1
		3, 5, 16:
			return n < 1 and _free_slot_count(player) > 4
		6:
			return true                          # 0x00462992
		8:
			# MAX_DEFENSIVE_ACTIONS, `0x009607f9`.
			return n < attrib_of(player, ATTR_MAX_DEFENSIVE_ACTIONS)
		11:
			# One preaching job, preachers to do it (`word[player+0xa2f]`).
			return n < 1 and _count_subtype(player, PopPerson.M_PERSON_RELIGIOUS) > 0 \
				and _free_slot_count(player) > 4
		13:
			# MAX_SPY_ATTACKS (`0x00960801`) and a spy (`+0xa31`).
			return n < attrib_of(player, ATTR_MAX_SPY_ATTACKS) \
				and _count_subtype(player, PopPerson.M_PERSON_SPY) > 0
		15:
			# Firewarriors (`+0xa33`) or warriors (`+0xa2d`) to defend with.
			return n < 1 and (_count_subtype(player, PopPerson.M_PERSON_SUPER_WARRIOR) > 0
				or _count_subtype(player, PopPerson.M_PERSON_WARRIOR) > 0) \
				and _free_slot_count(player) > 4
		TASK_TYPE_ATTACK:
			# a signed compare, at-or-below refuses — strictly greater, so MAX_ATTACKS 0
			# forbids attacking outright and 2 allows two in flight.
			return attrib_of(player, ATTR_MAX_ATTACKS) > n
	# 10 (SPELL_DEFENCE), 12 (BUILD_WALLS) and everything past 0x14 land on
	# the refusal at 0x00462c42: those jobs are never started through here.
	return false


const ATTR_MAX_DEFENSIVE_ACTIONS := 15   # 0x009607f9
const ATTR_MAX_SPY_ATTACKS := 23         # 0x00960801


func _free_slot_count(player: int) -> int:
	return CP_TASK_SLOTS - _busy_slots(player)


# `word[player + 0xa27 + 2*subtype]`, the tribe's head count by type.
func _count_subtype(player: int, subtype: int) -> int:
	var n := 0
	if people != null:
		for p in people.list:
			if int(p.get("owner", -1)) == player and int(p.get("subtype", 0)) == subtype \
					and not bool(p.get("dead", false)):
				n += 1
	return n


# `0x004f67b0`: people in a waiting state (flag 8 of 0x5a6f79 — here, jobless),
# in no task (`+0xaf == 0`) and not the shaman.
func _free_people_count(player: int) -> int:
	var n := 0
	if people == null:
		return 0
	for p in people.list:
		if int(p.get("owner", -1)) != player or not _is_jobless(p):
			continue
		if _in_any_party(player, p):
			continue
		n += 1
	return n


# `0x004f2440(p, slot + 1)`: a task that takes a man OVERWRITES his single
# claim word (`+0xaf`), so the task that held him no longer sees him as a member
# (`0x004f2460` compares it with its own slot + 1). The finder (`person_find`,
# flag-2 / `+0x14 & 1` "AI-ordered" availability, 0x4f6720) may hand over a man
# who already sits in another task's party; our party lists are the claim, so
# the previous holder's list loses him here. Without this a patrol's preacher
# stayed in an ATTACK party as well and walked off to preach while the attack's
# muster waited out its 1,800 turns on him (level 19, `--attack-trace`).
func take_claim(player: int, own: Dictionary, p: Dictionary) -> void:
	take_claim_party(player, own.get("party", null), p)


# The same for a caller that holds only the party array it is filling (the
# ATTACK / GUARD gather, `_collect_people`).
func take_claim_party(player: int, own_party, p: Dictionary) -> void:
	for t in tasks.get(player, []):
		if t == null:
			continue
		var party = t.get("party", null)
		if party is Array and not is_same(party, own_party) and _has_ref(party, p):
			for i in range((party as Array).size() - 1, -1, -1):
				if is_same(party[i], p):
					(party as Array).remove_at(i)       # by identity: == on a dict is by content
			claims_taken += 1
			if log_commands:
				print("AI_CLAIM_TAKEN p=%d thing=%d from task type %d" % [player,
					int(p.get("thing", -1)), int(t.get("type", -1))])


var claims_taken := 0


# His claim word (`+0xaf`) is non-zero: a guard group or a task's party holds him.
func person_claimed(p: Dictionary) -> bool:
	if int(p.get("ai_claim", 0)) != 0:
		return true
	var o := int(p.get("owner", -1))
	return o >= 0 and tasks.has(o) and _in_any_party(o, p)


func _in_any_party(player: int, p: Dictionary) -> bool:
	for t in tasks.get(player, []):
		if t != null and _has_ref(t.get("party", []), p):
			return true
	return false


# `0x009607ea + 48 * player + index` — the computer player's own attribute
# array, reached through the script this seam was handed rather than through a
# global, which is the same thing one indirection later.
func attrib_of(player: int, index: int) -> int:
	var s = script_for(player)
	return int(s.attrib(index)) if s != null else 0


func set_attrib_of(player: int, index: int, value: int) -> void:
	var s = script_for(player)
	if s != null:
		s.set_attrib(index, value)


# `0x00462d40(player, type)` — slots in use whose type byte matches.
func tasks_of_type(player: int, type: int) -> int:
	var n := 0
	for t in tasks.get(player, []):
		if t != null and int(t.get("type", -1)) == type:
			n += 1
	return n


# --- THE TEN TASK SLOTS: WHERE AN AI ORDER LIVES, AND WHO ENDS IT ------------
#
# One slot is 82 bytes at `player + 0x74 + 0x52*slot`. Every routine that
# touches one addresses it from a different base, and the three bases agreeing
# is what pins the layout — this is not a guess about a struct:
#
#   allocator   0x004627a1  esi = player + 0x52*slot      (fields at +0x68..)
#   dispatcher  0x00462402  edx = 0x52*slot, tests [edx + player + 0x74]
#   executors   0x004c8931  esi = player + 0x52*slot + 0x36   (fields at +0x32..)
#   0x004f6862  recovers the slot INDEX as `(task - player - 0x36) / 0x52`
#
# So the executor's `+0x3e` and the allocator's `+0x74` are one dword, and the
# executor's `+0x42` and the allocator's `+0x78` are one word. Six routines
# read it that way (0x004c6db9, 0x004c5d09, 0x004c7388, 0x004ca338 are four more
# `lea ... + 0x36`).
#
#   +0x74  dword  FLAGS. bit 0 = in use. bit 1 = see TASK_FLAG_ABORT.
#   +0x85  byte   TYPE, the dispatcher's jump-table index
#   +0x68/+0x6c/+0x70  the three allocator arguments
#   +0x78  word   the executor's own state
#
# ALLOCATION, `0x00462790`:
#   the flags word at +0x74 gets bit 1 set, then bit 2 cleared (mask 0xfffffffd),
#   then the type byte, the three arguments, a 16-bit store to +0x78 (the
#   state, always 0 from the callers), then the per-type reset `0x00462ca0`.
#
# THE FREE PATH, which was the open question when this session started, and it
# is `0x00462770`:
#
#   the word at task+0x3e is ANDed with 0xfffffffe (clearing bit 0), then stored,
#   then ANDed with 0xfffffffd (clearing bit 1) and stored again
#
# i.e. clear bit 0 (and bit 1) of the flags dword, addressed through the
# EXECUTOR's base — which is why searching for a store at `+0x74` finds nothing.
# It has ZERO absolute references (`popxref.py`) and FORTY-THREE relative-call
# sites (`popcalls.py`), the exact shape CLAUDE.md warns about; naming which
# search was run is the difference between "no callers" and "not this way".
#
# AND EVERY ONE OF THE 43 IS INSIDE A TASK EXECUTOR. The dispatcher's table at
# `0x00462568` has 29 entries, 24 of which name an executor; mapping each free
# site to the executor whose address range contains it accounts for 43 of 43,
# and every one of the 24 executors owns at least one. So:
#
#   A TASK SLOT IS FREED ONLY BY THE EXECUTOR OF ITS OWN TYPE, ON ITS OWN TURN.
#
# There is no death handler, no cancel, no level teardown that reaches in. That
# answers "release when its subject dies" as a decode rather than a policy: the
# executor re-reads its subject every turn (`word[task+0x32]` into the thing
# table `0x00890390`, then a byte test of thing+0xc against 1 for a freed record and
# a byte compare of thing+0x2a with 0 for a recycled one) and frees ITSELF when the
# subject has gone — 0x004c8927..0x004c8951 for type 7, and the same shape at
# 0x004ca33c for type 18.
#
# THE FIVE DEAD TYPES follow from the same table: entries 10, 12, 21, 22 and 23
# point at `0x00462548`, which is the dispatcher's TAIL and not an executor. A
# task of one of those types is therefore never stepped and never freed — it
# holds its slot for the rest of the level. Reproduced below rather than
# smoothed over, because it is the engine's own behaviour and it is what an
# unmodelled type must look like here too.
# (A slot is 0x52 = 82 bytes: address arithmetic multiplying by 9 twice plus edx. This sim
# holds slots as an Array, so no code needs the stride.)
const TASK_FLAG_IN_USE := 1           # `or eax, 1` / `and eax, 0xfffffffe`
# BIT 1 IS SET EVERY TURN by the task validator `0x00461f90` (R.1,
# docs/formats/ai-computer-player.md "Decoded: the rest of the computer
# player"): the store is `or [esi], 2` through a register holding
# `player+0x74+0x52*slot`, so a byte search for displacement 0x3e/0x74 was
# structurally blind to it (the same shape as the relative-call lesson). Fourteen
# executors open with a byte test of +0x3e against 2, nonzero frees the task (0x004c5fbc,
# 0x004c7a7b, 0x004c81bb, 0x004c84d5, 0x004c8957, 0x004c8ca1, 0x004c902c,
# 0x004c9388, 0x004c95af, 0x004c9972, 0x004c9c37, 0x004ca385, 0x004caadb,
# 0x004ccb5b); both the allocator and the free routine clear it. Here the flag
# is `t["abort"]`, set by `validate_tasks`, honoured centrally in
# `_tick_tasks_core` (`ABORT_TESTERS`).
const TASK_FLAG_ABORT := 2
const TASK_TYPE_MAX := 0x1c           # an unsigned compare against 0x1c, above skips, at 0x00462444
# Table `0x00462568`, read out of the file: entry -> the executor it calls, or 0
# for the five that point at the dispatcher's tail instead.
const TASK_EXECUTOR_VA := [
	0x4c6da0, 0x4c7a60, 0x4c7370, 0x4c81a0, 0x4ccb40, 0x4c8070, 0x4c8490,
	0x4c8910, 0x4c5f70, 0x4c5cf0, 0, 0x4c8c50, 0, 0x4c9340, 0x4c9580,
	0x4c8fe0, 0x4c9920, 0x4c9bf0, 0x4ca320, 0x4caac0, 0x4cb400, 0, 0, 0,
	0x4cedd0, 0x4cf2e0, 0x4cf4c0, 0x4cf970, 0x4d04c0,
]

# --- WHICH SCRIPT COMMANDS TAKE A SLOT ---------------------------------------
#
# `0x00462790` has 32 relative-call sites. Walking each one back through the
# dispatcher's jump table `0x0048e770` — handler, thunk, worker — names the
# fourteen commands that allocate, and the `push imm8` two arguments before the
# call names the TYPE each asks for. The other eighteen sites are the computer
# player's own brain (0x004617c8/0x004619dd) and tasks spawning sub-tasks
# (0x004c5dee, 0x004c5ebe, 0x004c5eef, 0x004c66f6), neither of which a script
# can reach.
#
# Two examples read in full, because a call-graph walk can cross a shared
# helper and attribute a call to the wrong command:
#   1097 PUT_PERSON_IN_DT  0x0048d22b -> 0x004925e0 -> 0x004e67b0, the argument 7
#   1092 MARKER_ENTRIES    0x0048d0e2 -> 0x00490440 -> 0x004e6550, the argument 0x18
#     — and 0x004e6550 is unmistakable: take a slot (0x004e655c), abort on -1,
#       allocate type 0x18, then copy four marker records out of
#       `player + idx*8 + 0x476` into the task. MARKER_ENTRIES is not a query;
#       it is how a script sets up a GUARD job.
#
# CORRECTION, 2026-08-18: THERE ARE FIFTEEN, NOT FOURTEEN, and the fifteenth is
# `ATTACK` — the one command in this list the campaign leans on hardest (334
# static statements in 44 levels). It was missed because the previous session's
# call-graph walk was reported as "32 calling sites"; `popcalls.py 0x00462790`
# returns **33**, and the extra one is `0x004e61cc`, the argument 0x14, inside the
# ATTACK worker `0x004e5fd0`. Reached from token 1059 and from nothing else — a
# BFS from the site's enclosing function up through the call graph to the
# dispatcher's jump table names exactly one token for it.
#
# The same walk shows the previous list was under-counting in the other
# direction too: `0x004e5530` (BUILD_DRUM_TOWER) allocates SIX different types
# (0, 1, 5, 2, 3, 6) (`0x004e5b60`, the brain's pre-step, allocates type 9
# ONLY — corrected 2026-10-20), so "one command, one type" is not the shape. Only the types a command's FIRST
# allocation site pushes are listed here, because that is the one this seam can
# attribute; the rest are conditional arms inside those two workers.
#
# ONLY 1097 AND 1059 HAVE AN EXECUTOR HERE. The rest are listed so the shortfall
# can be counted rather than described — see `unmodelled_task_allocs`.
const TASK_TYPE_FOR_COMMAND := {
	1059: 20,    # ATTACK                    0x004e61cc argument 0x14
	1064: 14,    # SPELL_ATTACK              0x004f6a76 argument 0xe
	1074: 11,    # PREACH_AT_MARKER          0x004f4599 argument 0xb
	1075: 4,     # SEND_GHOST_PEOPLE         0x004f4506 argument 4
	1082: 0,     # BUILD_DRUM_TOWER          0x004e556b argument 0
	1083: 24,    # GUARD_AT_MARKER           0x004e649b argument 0x18
	1084: 24,    # GUARD_BETWEEN_MARKERS     0x004e649b argument 0x18
	1086: 25,    # SEND_ALL_PEOPLE_TO_MARKER 0x004e6462 argument 0x19
	1092: 24,    # MARKER_ENTRIES            0x004e657b argument 0x18
	1095: 6,     # TRAIN_PEOPLE_NOW          0x004e66be argument 6
	1096: 26,    # PRAY_AT_HEAD              0x004e670c argument 0x1a
	1097: 7,     # PUT_PERSON_IN_DT          0x004e6869 argument 7
	1101: 27,    # VEHICLE_PATROL            0x004e68a5 argument 0x1b
	1102: 28,    # DEFEND_SHAMEN             0x004e692e argument 0x1c
	1107: 0,     # BUILD_AT                  0x004e551e argument 0
}

# player -> Array[CP_TASK_SLOTS] of task Dictionaries or null. The engine's ten
# slots at `player+0x74`, stride 0x52.
var tasks: Dictionary = {}
# player -> the round-robin cursor `byte [player+0x5b5]`.
var task_cursor: Dictionary = {}
# token -> how many times a script asked for a task this seam cannot run. The
# honest size of the gap between our INT_CP_FREE_ENTRIES and the engine's.
var unmodelled_task_allocs: Dictionary = {}
# ...and how many slots were actually taken. NOT the same as executions of the
# one command we run: a PUT_PERSON_IN_DT that finds no tower, or finds one
# already holding the right person, returns before 0x00462790 and takes
# nothing. The census world has no drum tower at all, so the two numbers differ
# by the whole 226 there — which is exactly the distinction this counter
# exists to keep visible.
var task_allocs_taken := 0

# --- THE TWO HOOKS BACK INTO THE GAME ----------------------------------------
#
# The seam decides WHO and WHERE; only these two move anything. Main installs
# them; a census or a test can leave them unset and still exercise every
# decision above, which is the point of keeping them this narrow.
#
#   order_into_building(player, subtype, building_id) -> bool
#       0x004c8a35 + 0x00435730: pick one of the player's own free people of
#       that subtype and issue the ordinary "house this selection in that
#       building" order — the SAME command a human click issues.
#   eject_from_building(building_id, person) -> void
#       0x00407490 by way of 0x004c89f7: put an evicted occupant back on the
#       map beside the building.
#   order_party_to(player, persons, gx, gy) -> int
#       0x004cb85e: `0x00435730(player, 3, 0, pos)` — command 3, "move the
#       selection to this position", on the same command ring command 8 above
#       goes through and the same one a human's drag-select-and-click uses.
#   release_party(player, persons) -> void
#       0x004f6840 by way of the attack task's last state: the party stops being
#       an attack party and goes back to whatever it was doing.
var order_into_building: Callable = Callable()
# (player, person: Dictionary, building_id) -> bool: command 8 for the very
# person the finder returned. Preferred over `order_into_building`, which
# re-picks by subtype and is kept for callers (and tests) that predate it.
var order_person_into: Callable = Callable()
var eject_from_building: Callable = Callable()
var order_party_to: Callable = Callable()
var release_party: Callable = Callable()
# --- the vehicle modules' world (sim/AIVehicleTasks.gd) ---
var vehicles = null                      # sim/Vehicles.gd
# (player, person, vehicle_id) -> bool: command 0x16, "get in that vehicle".
var order_board: Callable = Callable()
# (player, person, cell) -> void: command 0x17, "get out" (toward the cell).
var order_disembark: Callable = Callable()
# (person, cell) -> {"cells", "flags", "failed"}: the vehicle-aware route a
# rider would take there (task 19's `0x4f3a70(D, base)`), Main's _plan_route_ex.
var vehicle_route: Callable = Callable()
# (person, from_cell, cell) -> the same, planned from a given cell (task 17's
# `0x4ea920(driver, ferry cell, lost cell, 0)`).
var vehicle_route_from: Callable = Callable()
var _btypes = null
var _veh_cool_turn := -1


func building_types():
	if _btypes == null:
		_btypes = PopBuildingTypes.new()
		_btypes.load_file()
	return _btypes


# `0x00462730`: the first slot whose bit 0 is clear, or -1. Note the LOOP ORDER
# — it takes the lowest free index, not the one after the cursor, so a job that
# ends leaves a hole the next job drops straight back into.
func _free_task_slot(player: int) -> int:
	if not tasks.has(player):
		var row: Array = []
		row.resize(CP_TASK_SLOTS)
		tasks[player] = row
	var slots: Array = tasks[player]
	for i in range(CP_TASK_SLOTS):
		if slots[i] == null:
			return i
	return -1                    # returns 0xffffffff at 0x00462747


# `0x00462790`. Takes a slot, marks it in use, stamps the TYPE the dispatcher
# will route on, and zeroes the state. Returns the slot, or -1 when the ten are
# full — which is the caller's cue to do nothing at all, because every one of
# the fourteen allocating commands tests the slot BEFORE it looks at anything
# else in the world (0x462730 is called and a result of -1 returns).
func allocate_task(player: int, type: int, fields := {}) -> int:
	var slot := _free_task_slot(player)
	if slot < 0:
		return -1
	var t: Dictionary = {"type": type, "state": 0}
	for k in fields:
		t[k] = fields[k]
	tasks[player][slot] = t
	task_allocs_taken += 1
	return slot


# `0x00462770`, the ONE routine in the image that clears bit 0 — and it is
# reached only from the 24 task executors, never from a death, a cancel or a
# teardown. Every free in this file goes through here for that reason.
func free_task(player: int, slot: int) -> void:
	if attention.has(player) and int(attention[player]) == slot:
		_lock_note(player, slot, "leak")     # freed still holding: no release ran
	var slots: Array = tasks.get(player, [])
	if slot >= 0 and slot < slots.size():
		slots[slot] = null


# --- THE PER-TURN TASK VALIDATOR, `0x00461f90` (R.1) -------------------------
#
# Called first thing in the computer player's turn (before the script). Marks
# `t["abort"]` — the engine's task bit 1 — on a busy slot whose subject has
# gone, or clears the found intruder (DEFEND_BASE) / the target (ATTACK) in
# place. The rule table is `AICores.validate_core`, held to the exe's own
# routine; this builds its words from the sim's task dictionaries.
#
# An UNSET subject word in a sim task reads LIVE here: the engine fills the
# word at allocation, and a task this sim has not yet given a subject is not
# evidence that one has died. A subject the sim does hold and that has gone is
# dead — a removed person (`dead`), a building missing from the table or
# flagged destroyed.
const AICoresScript = preload("res://sim/AICores.gd")
# The executors whose prologue tests bit 1 and ends the task
# (a byte test of +0x3e against 2, nonzero frees the task: 0x4c5fbc, 0x4c7a7b, 0x4c81bb,
# 0x4c84d5, 0x4c8957, 0x4c8ca1, 0x4c902c, 0x4c9388, 0x4c95af, 0x4c9972,
# 0x4c9c37, 0x4ca385, 0x4caadb, 0x4ccb5b).
const ABORT_TESTERS := [1, 3, 4, 6, 7, 8, 0xb, 0xd, 0xe, 0xf, 0x10, 0x11, 0x12, 0x13]
var validator_abandons := 0
var validator_ended := 0


func _person_alive(p) -> bool:
	return p is Dictionary and not bool((p as Dictionary).get("dead", false))


func _building_alive(id: int) -> bool:
	if buildings == null:
		return true
	var b = buildings.get_building(id)
	return b != null and (int(b.get("flags", 0)) & PopBuildings.FLAG_DESTROYED) == 0


# A thing reference as the sim holds it -> true (live), false (gone), null
# (nothing recorded yet).
func _ref_alive(ref):
	if ref == null:
		return null
	if ref is int:
		return _building_alive(int(ref))
	if ref is Dictionary:
		var d: Dictionary = ref
		if d.is_empty():
			return null
		if d.has("occupants") and d.has("id"):         # a building record
			return _building_alive(int(d["id"]))
		return not bool(d.get("dead", false))
	return null


# The six words the validator reads, [T+0, T+6, T+0xa, T+0x16, T+0x18, T+0x32],
# as true / false / null from this sim's task.
func _task_words(player: int, t: Dictionary) -> Array:
	var w: Array = [null, null, null, null, null, null]
	match int(t.get("type", -1)):
		AICoresScript.T_HOUSE:
			w[1] = _ref_alive(t.get("person", null))
			if t.has("home"):
				w[5] = _building_alive(int(t["home"]))
		AICoresScript.T_TRAIN, AICoresScript.T_POPULATE, AICoresScript.T_BUILD_VEHICLE:
			if t.has("building"):
				w[5] = _building_alive(int(t["building"]))
		AICoresScript.T_DEFEND:
			w[5] = _ref_alive(t.get("target_ref", null))
		AICoresScript.T_DEFEND_BASE:
			w[2] = _ref_alive(t.get("found_ref", null))
		AICoresScript.T_PREACH:
			w[5] = _ref_alive(t.get("preacher", null))
		AICoresScript.T_SABOTAGE:
			if t.has("building"):
				w[0] = _building_alive(int(t["building"]))
			w[5] = _ref_alive(t.get("spy", null))
		AICoresScript.T_FW_DEFEND:
			w[5] = _ref_alive(t.get("target_ref", null))
		AICoresScript.T_ATTACK:
			w[5] = _ref_alive(t.get("target_ref", null))
	return w


func validate_tasks(player: int) -> void:
	var slots: Array = tasks.get(player, [])
	if slots.is_empty():
		return
	var kinds := {1: "live", 2: "freed"}
	var rows: Array = []
	var any := false
	for t in slots:
		if t == null:
			rows.append([0, 0, 0, 0, 0, 0, 0, 0, 0])
			continue
		any = true
		var words := _task_words(player, t)
		var idx: Array = []
		for v in words:
			idx.append(2 if v == false else 1)
		rows.append([_flag_busy_abort(t), int(t.get("type", -1)), int(t.get("state", 0)),
			idx[0], idx[1], idx[2], idx[3], idx[4], idx[5]])
	if not any:
		return
	var out: Array = AICoresScript.validate_core(not _shaman_of(player).is_empty(), kinds, rows)
	for i in range(slots.size()):
		var t = slots[i]
		if t == null:
			continue
		var o: Array = out[i]
		var type := int(t.get("type", -1))
		if (int(o[0]) & AICoresScript.FLAG_ABANDON) != 0 and not bool(t.get("abort", false)):
			t["abort"] = true
			validator_abandons += 1
		if type == AICoresScript.T_DEFEND_BASE and int(rows[i][5]) != 0 and int(o[1]) == 0:
			t["found_ref"] = null              # T+0xa zeroed
		if type == AICoresScript.T_ATTACK and int(rows[i][8]) != 0 and int(o[2]) == 0:
			t["target_ref"] = null             # T+0x32 zeroed


func _flag_busy_abort(t: Dictionary) -> int:
	return TASK_FLAG_IN_USE | (TASK_FLAG_ABORT if bool(t.get("abort", false)) else 0)


# An abandoned task's prologue exit (a not-equal jump to free): the executor's own end —
# drop the attention lock if this slot holds it, release the party, free.
func _task_abandon(player: int, slot: int, t: Dictionary) -> void:
	attention_release(player, slot)
	var party = t.get("party", null)
	if party is Array and not (party as Array).is_empty() and release_party.is_valid():
		release_party.call(player, party)
	free_task(player, slot)


# =============================================================================
# THE SHAMAN'S OWN SPELLS (R.2), BLAST INTO THE SEA (R.3)
# =============================================================================
#
# `FUN_004d0860` and `FUN_004c6a20`, run from `tick_tasks` after the slot step
# (the order of `0x004615f0`: sea Blast first; the shaman's own spells only if
# it cast nothing). Every rule is `AICores` (held to the exe's own routines);
# this file builds their inputs from the live game and applies the casts.
#
# SET_SPELL_ENTRY (1108) fills 8 records per player; TARGET_* (1123..1128) set
# the three `+0x596` flag bits; TARGET_PLAYER_DT_AND_S (1162) the target tribe
# (`+0x5ba`, default 0). The "my shaman was hit" latch 0x1000 is `shaman_hit`
# (set by `fire_alert`). The scan cursor/limit/slots are `+0x52e/+0x530/+0x532`.
#
# NOT KNOWN, and named: the computer players' STARTING spell set (a per-player
# level table the header does not carry), so `_spell_avail` answers "owned" only
# for spells a script granted, and a one-off charge answers 3 — the preacher
# response and TARGET_BLUE_* Lightning (which want availability) therefore fire
# only then; the SET_SPELL_ENTRY and self-defence casts need none, as in the exe.
const CMD_SET_SPELL_ENTRY := 1108
const CMD_TARGET_FIREWARRIORS := 1123
const CMD_TARGET_PLAYER_DT_AND_S := 1162
var spell_entries: Dictionary = {}     # player -> Array[8] of {spell, margin, w, op4, op5, castable}
var target_flags: Dictionary = {}      # player -> +0x596 & 0xe000
var target_tribe: Dictionary = {}      # player -> +0x5ba
var scan_state: Dictionary = {}        # player -> {cursor, limit, b53a, slots}
# sim/SpellCharges.gd (Main). Assigning it hands every start byte already
# known to it (`_seed_start_charges`), so from then on the ONE counter holds
# the nibble the engine has.
var charges_mod = null:
	set(v):
		charges_mod = v
		if _SaveState.pouring:
			return                 # a load: _seeded and the counters are the saved ones
		_seeded = {}
		for tribe in one_off:
			_seed_start_charges(int(tribe))
var self_casts: Dictionary = {}        # spell name -> casts
var sea_casts := 0
var last_sea_cast_turn := -1


func _entries_of(player: int) -> Array:
	if not spell_entries.has(player):
		var row: Array = []
		for _i in range(8):
			row.append({"spell": 0, "margin": 0, "w": 0, "op4": 0, "op5": 0, "castable": 0})
		spell_entries[player] = row
	return spell_entries[player]


func _scan_of(player: int) -> Dictionary:
	if not scan_state.has(player):
		scan_state[player] = {"cursor": 0, "limit": 0, "b53a": 0, "slots": [0, 0, 0, 0]}
	return scan_state[player]


# SET_SPELL_ENTRY idx spell margin w op4 op5 (`0x004902e0`, writes
# 0x4903fe..0x490427). The index is unchecked in the exe; out of range is dropped.
func set_spell_entry(player: int, args: Array) -> void:
	if args.size() < 6:
		return
	var idx := _arg_value(args, 0)
	if idx < 0 or idx >= 8:
		return
	var e: Dictionary = _entries_of(player)[idx]
	e["spell"] = _arg_value(args, 1) & 0xff
	e["margin"] = _arg_value(args, 2)
	e["w"] = _arg_value(args, 3) & 0xffff
	e["op4"] = _arg_value(args, 4) & 0xff
	e["op5"] = _arg_value(args, 5) & 0xff


func set_target_flag(player: int, token: int) -> void:
	# setters 0x4f2a60/0x4f2a70 (0x2000), 0x4f2a80/0x4f2a90 (0x4000), 0x4f2aa0/0x4f2ab0 (0x8000)
	var bit: int = [0x2000, 0x4000, 0x8000][(token - CMD_TARGET_FIREWARRIORS) / 2]
	if (token - CMD_TARGET_FIREWARRIORS) % 2 == 0:
		target_flags[player] = int(target_flags.get(player, 0)) | bit
	else:
		target_flags[player] = int(target_flags.get(player, 0)) & ~bit


func _spell_costs_table() -> Array:
	var out: Array = []
	for id in range(256):
		if OVERRUN_SPELL_RECORD.has(id):
			out.append(int(OVERRUN_SPELL_RECORD[id][0]))
			continue
		var c := _spell_cost_of(id) if id < 34 else -1
		out.append(c if c >= 0 else 999999)
	return out


# THE TWO SPELL IDS PAST THE TABLE THAT A SHIPPED SCRIPT REACHES. The marker
# overrun (set_marker_entry above) writes marker ids 37 (cpscr020) and 52
# (cpscr032) into spell entry 0's id byte, and every reader then indexes the
# 22-record M_SPELL table (`0x5a80d0`, stride 0x3e) past its end, into static
# data: `[0x5a80d4 + 0x3e*id]` is the cost `0x4d1450` adds and
# `[0x5a80ee + 0x3e*id]` the base range `0x4c2e30` scales. Read out of the
# image with constant.dat applied (oracle `ai_overrun_spells`): 37's "cost"
# lands in the tribe-colour table and is hugely negative, so the entry is
# always affordable, and its base range is negative, so `0x4c2e00`'s
# truncating `>> 9` gives a non-zero low byte at most altitudes; 52's range
# is too short to survive the `>> 9` at any altitude. No other id >= 22 can
# reach an entry (SET_SPELL_ENTRY's scripts all name real spells), so the rest
# of the extended cost row is a never-affordable filler.
const OVERRUN_SPELL_RECORD := {
	37: [-186776358, -4194256],    # [cost +4, base range +0x1e]
	52: [256, 137],
}


# The base range `0x4c2e30` scales for spell `id`: the runtime record's +0x1e.
func _spell_base_range(id: int) -> int:
	if OVERRUN_SPELL_RECORD.has(id):
		return int(OVERRUN_SPELL_RECORD[id][1])
	if not AI_SPELL_NAMES.has(id) or not spell_range.is_valid():
		return 0
	return int(spell_range.call(AI_SPELL_NAMES[id]))


func _mana_raw(player: int) -> int:
	if not mana_of.is_valid():
		return 0
	return int(float(mana_of.call(player)) * float(_max_mana()))


# `0x004c29a0(spell, player)`, the spell availability code, as a pure function
# of what it reads (oracle `avail_codes`, test_oracle_avail_codes):
#
#   if ([0x89d17c] & 0x20)                         ; multiplayer land-shaping phase
#       return (spell[+0x2e] && nibble) ? 3 : 0
#   if (!owned && !nibble)               return 0  ; owned = record +0 bit `spell`
#   if (nibble)                          return 3  ; byte[0x96071e + 56p + s] & 15
#   if (byte[0x89db05 + 0xc65*p] & 8)    return 3  ; a flag no shipped code sets
#   return 1
#
# It NEVER returns 2 (a compare-with-1 carry trick at 0x4c2a32 runs only with
# the owned bit set, so it always yields 1). The "2" I_HAVE_ONE_SHOT accepts is
# the building query's AVAILABILITY_LEVEL (`avail_code_building`).
static func avail_code_spell(owned: bool, nibble: int, free_flag: bool,
		mode20 := false, mode_cap := 0) -> int:
	if mode20:
		return 3 if mode_cap != 0 and (nibble & 15) != 0 else 0
	if not owned and (nibble & 15) == 0:
		return 0
	if (nibble & 15) != 0:
		return 3
	if free_flag:
		return 3
	return 1


# `0x00408dd0(id, player)` over record +4 PERMANENT (mask bit 0), +8 LEVEL
# (bit 1) and +12 ONCE (bit 2): 3 once, else 1 permanent, else 2 level, else 0.
static func avail_code_building(masks: int) -> int:
	if (masks & 4) != 0:
		return 3
	if (masks & 1) != 0:
		return 1
	if (masks & 2) != 0:
		return 2
	return 0


# `0x004c29a0`: 3 = a one-off charge in hand, 1 = owned, 0 = neither. The charge
# nibble is `one_off_count` (the start byte plus every charge granted since).
# The free flag (`player+0xc65 & 8`) has no SET writer in the exe (popwrites.py
# 0x89db05 --bit=0x8: the only register-sourced OR carries 0x8000) and the
# land-shaping phase never runs in single player, so both are false here.
func _spell_avail(player: int, sp: int) -> int:
	var owned := (int(script_spell_mask.get(player, 0)) >> sp) & 1 == 1
	if charges_mod != null and charges_mod.owns_spell(player, sp):
		owned = true
	return avail_code_spell(owned, one_off_count(player, sp), false)


# I_HAVE_ONE_SHOT kind id dest (token 1098, `0x00492500`): UserVars[dest] = 1
# iff the availability code is 2 or 3, else 0. Kind SPELL_TYPE (1099) asks
# `0x004c29a0`, BUILDING_TYPE (1100) `0x00408dd0`; any other word leaves the
# selector uninitialised in the exe — here it answers 0. For a spell that means
# "holds a one-off charge", the only state the AI scripts gate their one-off
# Tornado / Wrath / Firestorm / Volcano / Angel casts on.
const CMD_I_HAVE_ONE_SHOT := 1098
const T_SPELL_TYPE := 1099
const T_BUILDING_TYPE := 1100


func i_have_one_shot(player: int, args: Array) -> int:
	if args.size() < 2:
		return 0
	var kind := int(args[0].get("raw", args[0].get("value", 0)))
	var id := _arg_value(args, 1)
	var code := 0
	if kind == T_SPELL_TYPE:
		if id < 0 or id >= 32:
			return 0
		code = _spell_avail(player, id)
	elif kind == T_BUILDING_TYPE:
		if id < 0 or id >= 32:
			return 0
		var masks := 1 if _building_available(player, id) else 0
		if script_building_masks.has(player):
			# `0x00408dd0` reads the three masks separately: +4 permanent (bit 0
			# here), +8 level (bit 1), +0xc once (bit 2).
			var bm: Array = script_building_masks[player]
			masks = 1 if id in ALWAYS_AVAILABLE else 0
			for k in range(3):
				if (int(bm[k]) >> id) & 1 == 1:
					masks |= 1 << k
		if charges_mod != null:
			if (int(charges_mod.owned_buildings.get(player, 0)) >> id) & 1 == 1:
				masks |= 1
			if (int(charges_mod.once_buildings.get(player, 0)) >> id) & 1 == 1:
				masks |= 4
		code = avail_code_building(masks)
	else:
		return 0
	return 1 if code == 2 or code == 3 else 0


static func _word_cell(w: int) -> Vector2i:
	return Vector2i((w & 0xff) >> 1, ((w >> 8) & 0xff) >> 1)


# `0x004f2f50`: the shots still queued in the ATTACK task she is claimed by.
func _reserved_mana(player: int, sh: Dictionary, costs: Array) -> int:
	for t in tasks.get(player, []):
		if t != null and int(t.get("type", -1)) == TASK_TYPE_ATTACK \
				and _has_ref(t.get("party", []), sh):
			return AICoresScript.reserved_core(TASK_TYPE_ATTACK, true, t.get("spells", []), costs)
	return 0


# The cast every self-initiated spell goes through: `0x004f4de0` pays and
# checks no availability. `why` is logged.
func _self_cast(player: int, sp: int, w: int, why: String) -> bool:
	var name: String = AI_SPELL_NAMES.get(sp, "")
	if name == "" or not cast_spell.is_valid():
		return false
	var at := _word_cell(w)
	var ok := bool(cast_spell.call(player, name, at.x, at.y))
	if ok:
		spell_cooldown[player] = attrib_of(player, ATTR_SPELL_DELAY)
		self_casts[name] = int(self_casts.get(name, 0)) + 1
		attack_casts[name] = int(attack_casts.get(name, 0)) + 1
		if log_commands:
			print("AI_SELF_CAST p=%d spell=%s at=(%d,%d) why=%s" % [player, name, at.x, at.y, why])
	return ok


func _aim_word(player: int, sp: int, w: int) -> int:
	var a := spell_aim(player, sp, _word_cell(w))
	if a.x < 0:
		return -1
	return AICoresScript.cell_word(a.x, a.y)


# FUN_004f4030 (r 4): [warriors+shamans, firewarriors, preachers, total] and the
# kill-credit worth of the enemy round a cell.
func _enemy_counts(player: int, c: Vector2i) -> Dictionary:
	var cnt := [0, 0, 0, 0]
	var worth := 0
	if people != null:
		for p in people.in_box(c.x, c.y, 4):
			if not _enemy_person(player, p):
				continue
			var st := int(p.get("subtype", 0))
			match st:
				3, 7: cnt[0] += 1
				6: cnt[1] += 1
				4: cnt[2] += 1
			cnt[3] += 1
			if st >= 0 and st < ATTACK_KILL_VALUE.size():
				worth += int(ATTACK_KILL_VALUE[st])
	return {"counts": cnt, "worth": worth}


# --- R.4: PEOPLE MOVED BETWEEN HUTS, FUN_004c6760 ----------------------------
var hut_moves := 0


func hut_shuffle(player: int, game_turn: int) -> void:
	if buildings == null or ((player + game_turn + 3) & 0x3f) != 0:
		return
	var rows: Array = []
	var refs: Dictionary = {}                  # fake idx -> person
	var bref: Dictionary = {}                  # building id -> record
	var caps: Array = []
	var work: Array = []
	for sub in range(20):
		caps.append(buildings.types.capacity(sub) if sub < 17 else 0)
		work.append(buildings.types.upgrade_work(sub) if sub < 17 else 0)
	var next_idx := 1000
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != player:
			continue
		var occs: Array = []
		for p in b["lodgers"]:
			if p is Dictionary and not bool(p.get("dead", false)):
				refs[next_idx] = p
				occs.append([next_idx, int(p.get("subtype", 0)), 0, "live"])
				next_idx += 1
			else:
				occs.append([0, 0, 0, "zero"])
		while occs.size() < 6:
			occs.append([0, 0, 0, "zero"])
		bref[int(id)] = b
		rows.append([int(id), int(b.get("subtype", 0)),
			2 if int(b.get("state", 0)) == 2 else 1,
			int(b.get("upgrade", 0)), int(b.get("occupants", 0)), occs.slice(0, 6)])
	for m in AICoresScript.hut_shuffle_core(player, game_turn, rows, caps, work):
		var p: Dictionary = refs.get(int(m[0]), {})
		if p.is_empty():
			continue
		for rid in bref:
			if buildings.eject_person(int(rid), p):
				if eject_from_building.is_valid():
					eject_from_building.call(int(rid), p)
				break
		p["ai_ordered"] = true                 # +0x14 |= 1
		if order_person_into.is_valid():
			order_person_into.call(player, p, int(m[1]))
		hut_moves += 1
		if log_commands:
			print("AI_HUT_SHUFFLE p=%d person=%d -> building %d" % [player, int(p.get("subtype", 0)), int(m[1])])


# Steps 7 and 11 of FUN_004615f0 back to back, for the unit tests that drive
# the shaman alone. The per-turn update (`player_turn`) runs the hut shuffle and
# the territory pass BETWEEN them, as the engine does.
func shaman_own_turn(player: int, game_turn: int) -> void:
	if not sea_blast_turn(player, game_turn):
		own_spells_turn(player, game_turn)


# Step 7, `0x004c6a20` (R.3). Its answer is kept by the caller: a cast this turn
# skips `0x004d0860` (a self-test of esi, nonzero jumps to 0x4617c6).
func sea_blast_turn(player: int, game_turn: int) -> bool:
	var sh := _shaman_of(player)
	var costs := _spell_costs_table()
	var mana := _mana_raw(player)
	var sx := 0
	var sy := 0
	if not sh.is_empty():
		sx = (int(sh["gx"]) * 2) & 0xff
		sy = (int(sh["gy"]) * 2) & 0xff
	var can := func() -> bool: return _shaman_can_cast(player, sh)
	var bucket := func(sp: int) -> bool: return may_cast_spell(player, sp)
	# --- R.3: Blast into the sea ---
	if not sh.is_empty() and world != null:
		var reserved := _reserved_mana(player, sh, costs)
		var did := AICoresScript.sea_blast_core(player, game_turn, true, sx, sy,
			func() -> bool: return AICoresScript.sea_gate_core(
				_population(player), mana, reserved, int(costs[AICoresScript.SP_BLAST])),
			can, bucket,
			func(cx: int, cy: int) -> int: return int(PopWorld.CLASS_FLAGS[world.terrain_class(cx, cy) & 15]),
			func(cx: int, cy: int) -> int: return _cell_score(player, Vector2i(cx, cy)),
			func(i: int) -> Vector2i: return spiral_off(i),
			func(sp: int, w: int) -> void:
				if _self_cast(player, sp, w, "sea"):
					sea_casts += 1
					last_sea_cast_turn = game_turn,
			own_spell_dbg.get_or_add(player, {}) if mana_log_every > 0 else {})
		return did
	return false


# HARNESS `--ai-mana-log N`: every N game turns, per computer player, one
# AI_MANA line — pool, cooldown, bucket use, casts so far by source and the
# step-11 funnel counters AICores.shaman_spells_core fills (how often the shaman
# had anything to look at, saw an enemy, reached the entry cast).
var mana_log_every := 0
var own_spell_dbg: Dictionary = {}


func mana_log_line(player: int, game_turn: int) -> String:
	var used := 0
	for s in range(22):
		used += bucket_used_of(player, s)
	return "AI_MANA p=%d turn=%d mana=%d cooldown=%d bucket_used=%d tasks=%s self_casts=%s funnel=%s" % [
		player, game_turn, _mana_raw(player), int(spell_cooldown.get(player, 0)), used,
		str(task_summary(player)), str(self_casts), str(own_spell_dbg.get(player, {}))]


# Step 11, `0x004d0860` (R.2), only when step 7 cast nothing.
func own_spells_turn(player: int, game_turn: int) -> void:
	var sh := _shaman_of(player)
	var costs := _spell_costs_table()
	var mana := _mana_raw(player)
	var sx := 0
	var sy := 0
	if not sh.is_empty():
		sx = (int(sh["gx"]) * 2) & 0xff
		sy = (int(sh["gy"]) * 2) & 0xff
	var can := func() -> bool: return _shaman_can_cast(player, sh)
	var bucket := func(sp: int) -> bool: return may_cast_spell(player, sp)
	# --- R.2 ---
	var st := _scan_of(player)
	var entries := _entries_of(player)
	var a_blast := attrib_of(player, ATTR_SHAMEN_BLAST)
	var flags := int(target_flags.get(player, 0))
	if bool(shaman_hit.get(player, false)):
		flags |= AICoresScript.FLAG_SHAMAN_HIT
	var reserved2 := _reserved_mana(player, sh, costs) if not sh.is_empty() else 0
	var c := {
		"tribe": player, "target": int(target_tribe.get(player, 0)), "turn": game_turn,
		"A": a_blast, "flags": flags, "mana": mana, "has_shaman": not sh.is_empty(),
		"sx": sx, "sy": sy, "sstate": int(sh.get("state", 0)) if not sh.is_empty() else 0,
		"costs": costs, "st": st, "entries": entries, "reserved": reserved2,
		"can": can, "bucket": bucket,
		"in_range": func(sp: int, w: int) -> bool:
			return _spell_in_range(sh, _word_cell(w), sp),
		"aim": func(sp: int, w: int) -> int: return _aim_word(player, sp, w),
		"avail": func(sp: int) -> int: return _spell_avail(player, sp),
		"allied": func(tr: int) -> bool: return Alliances.allied(player, tr),   # 0x4f6800
		# `0x004c2e00(sh, spell)`: FUN_004c2e30's altitude-banded range (and
		# the tower bonus), then the truncating `>> 9`.
		"range_cells": func(sp: int) -> int:
			return _her_range_cells(sh, _spell_base_range(sp)),
		"cast": func(sp: int, w: int) -> void: _self_cast(player, sp, w, "own"),
		"entry_cast": func() -> void: _entry_cast(player, sh, costs),
		"spiral": func(i: int) -> Vector2i: return spiral_off(i),
		"disguised": func(p: Dictionary) -> bool: return PopSpy.appears(p, player),
		"people_at": func(cx: int, cy: int) -> Array:
			var out: Array = []
			if people != null:
				for p in people.at_cell(cx, cy):
					if bool(p.get("dead", false)) or int(p.get("owner", -1)) < 0 \
							or int(p.get("owner", -1)) > 3:
						continue
					out.append({"type": 1, "sub": int(p.get("subtype", 0)),
						"owner": int(p["owner"]),
						"f11": 0x10 if (int(p.get("invisible_turns", 0)) > 0
							or (int(p.get("flags2", 0)) & PopPerson.FLAG2_INVISIBLE) != 0) else 0,
						"f76": 0x40 if bool(p.get("preach_hit", false)) else 0,
						"ref": p})
			return out,
		"enemy_shaman": func(tr: int) -> Dictionary:
			var es := _shaman_of(tr)
			if es.is_empty():
				return {}
			var dying := (int(es.get("flags", 0)) & PopPerson.FLAG_DYING) != 0 \
				or int(es.get("state", 0)) == PopPerson.STATE_DEATH
			return {"fc": 0x80000 if dying else 0, "f11": 0,
				"pos": AICoresScript.cell_word(int(es["gx"]), int(es["gy"]))},
		"target_buildings": func(tr: int) -> Array:
			var out: Array = []
			if buildings != null:
				for id in buildings.items:
					var b: Dictionary = buildings.items[id]
					if int(b.get("owner", -1)) != tr or int(b.get("subtype", 0)) != 4:
						continue
					var occ: Array = buildings.occupant_subtypes(int(id))
					out.append({"sub": 4,
						"state": 2 if int(b.get("state", 0)) == 2 else 1,
						"occ": int(b.get("occupants", 0)),
						"first": int(occ[0]) if not occ.is_empty() else -1,
						"pos": AICoresScript.cell_word(int(b["gx"]), int(b["gy"]))})
			return out,
	}
	if mana_log_every > 0:
		c["dbg"] = own_spell_dbg.get_or_add(player, {})
	var fl := AICoresScript.shaman_spells_core(c)
	if (fl & AICoresScript.FLAG_SHAMAN_HIT) == 0:
		shaman_hit[player] = false


# FUN_004d11b0.
func _entry_cast(player: int, sh: Dictionary, _costs: Array) -> void:
	var st := _scan_of(player)
	var rows: Array = []
	for e in _entries_of(player):
		rows.append([int(e["spell"]), int(e["castable"]), int(e["op4"]), int(e["op5"])])
	AICoresScript.entry_cast_core(player, st["slots"], rows, PopWorld.CLASS_FLAGS,
		func(w: int) -> Dictionary:
			var c := _word_cell(w)
			var ec := _enemy_counts(player, c)
			return {"own": in_territory(player, c),
				"cls": world.terrain_class(c.x, c.y) if world != null else 0,
				"worth": int(ec["worth"]), "counts": ec["counts"]},
		func(sp: int) -> bool: return may_cast_spell(player, sp),
		func(sp: int, w: int) -> bool: return _spell_in_range(sh, _word_cell(w), sp),
		func(sp: int, w: int) -> int: return _aim_word(player, sp, w),
		func(sp: int, w: int) -> void: _self_cast(player, sp, w, "entry"))


# Is this type one the dispatcher would route? an unsigned compare against 0x1c, above skips, plus the five
# table entries that point at the tail instead of an executor.
static func task_type_is_live(type: int) -> bool:
	if type < 0 or type > TASK_TYPE_MAX:
		return false
	return TASK_EXECUTOR_VA[type] != 0


# `0x004f33d0`. Returns the building dict with its id folded in, or {} for the
# engine's zeroing of eax — the empty Dictionary rather than null, because
# GDScript cannot infer a type through a null-returning branch and `:=` on the
# result is a PARSE error that kills the whole script (CLAUDE.md).
func _drum_tower_near(player: int, hx: int, hy: int) -> Dictionary:
	if buildings == null:
		return {}
	# The cursor starts two HALF-cells back on each axis and steps two at a
	# time, so in whole cells it is (cx-1, cy-1) .. (cx+1, cy+1).
	var cx: int = PopWorld.wrapc(((hx & 0xfe) >> 1) + cell_shift.x)
	var cy: int = PopWorld.wrapc(((hy & 0xfe) >> 1) + cell_shift.y)
	var half := (DT_SEARCH_SPAN - 1) / 2
	for row in range(DT_SEARCH_SPAN):
		for col in range(DT_SEARCH_SPAN):
			var gx := PopWorld.wrapc(cx - half + col)
			var gy := PopWorld.wrapc(cy - half + row)
			for id in buildings.items:
				var b: Dictionary = buildings.items[id]
				if int(b.get("owner", -1)) != player:
					continue
				if int(b.get("subtype", 0)) != DT_BUILDING_SUBTYPE:
					continue
				# a byte compare of +0x2c with 1, not-equal means FOUND — the ONE state the
				# engine refuses. Reproduced as written; this sim never puts a
				# building in that state, so in practice the construction flag
				# below is what does the work.
				if int(b.get("state", 0)) == DT_BUSY_STATE:
					continue
				if int(b.get("flags", 0)) & PopBuildings.FLAG_DESTROYED:
					continue
				# The engine matches on the cell the thing is LINKED to, which
				# is its anchor; the footprint is what a player clicks. Anchor,
				# to keep the 3x3 the same 3x3.
				if int(b.get("gx", -1)) != gx or int(b.get("gy", -1)) != gy:
					continue
				var out := b.duplicate()
				out["id"] = id
				return out
	return {}


# Returns WHY, not a number — the command stores nothing in the script, so a
# plain log line cannot tell "no tower there" from "already has one" from
# "queue full", and those are three different states of the world. Same lesson
# as the kill matrix's `internal_values`: a decision with no witness is
# indistinguishable from a decision that never ran.
func put_person_in_dt(player: int, args: Array) -> String:
	if args.size() < 3 or buildings == null:
		return "no-buildings"
	# 0x004e67bc: no free slot and the command evaporates. This is the other
	# half of INT_CP_FREE_ENTRIES — the scripts ask whether they have room for
	# a job before issuing one, and now the answer can be no.
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	var subtype := int(args[0].get("value", 0))
	# loads of the bytes at [esp+0x20] and [esp+0x24] — the two operands are taken as
	# BYTES and packed into one word before the search reads them.
	var hx := int(args[1].get("value", 0)) & 0xff
	var hy := int(args[2].get("value", 0)) & 0xff
	var dt := _drum_tower_near(player, hx, hy)
	if dt.is_empty():
		return "no-tower@(%d,%d)" % [PopWorld.wrapc(((hx & 0xfe) >> 1)
			+ cell_shift.x), PopWorld.wrapc(((hy & 0xfe) >> 1) + cell_shift.y)]
	var bid := int(dt["id"])
	if buildings.holds_subtype_or_shaman(bid, subtype):
		return "occupied"
	# `0x00462790(player, slot, 7, dt index, subtype, 0, 0)`. The slot number is
	# the one 0x004e67bc already took, above — the engine calls the scanner once
	# and passes its answer in, so a command that gets a slot and then bails
	# (no tower, occupied) leaves the slot FREE, which is why the two refusals
	# above return before this line.
	slot = allocate_task(player, TASK_TYPE_PUT_IN_DT, {
		"building": bid, "subtype": subtype, "want_a": 0, "want_b": 0,
	})
	return "task%d@(%d,%d)" % [slot, int(dt["gx"]), int(dt["gy"])]


# --- STATE_SPELL_DEFENCE (token 1038) and the shaman's tower — FUN_0045ff30 ---
#
# docs/engine/guard-tower.md §7. The computer player sends its OWN SHAMAN up
# one of its guard towers. Nothing in the script names a tower; what the
# script says is `DO STATE_SPELL_DEFENCE x y ON` (40 shipped scripts), and the
# handler `0x00492c30` (dispatcher arm 0x0048ccef — its own arm, not the 22
# flag commands') does:
#
#   x = EvalField(op0) ; y = EvalField(op1)      ; half-cell bytes, as markers
#   ON (0x3fe) -> +0x59a |= 0x400   OFF (0x3ff) -> +0x59a &= ~0x400   ; state bit 10
#   if (+0x59a & 0x400) { +0x596 |= 0x100 ; +0x46e = x | y << 8 }
#   else                  +0x596 &= ~0x100
#
# Then EVERY TURN the computer player's update FUN_004615f0 calls FUN_0045ff30
# (0x46178b, after the task step / brain), a state machine in `+0x474`:
#
#   run = (+0x596 & 0x100) && shaman (+0x89d) && !(not available && state != 0)
#         && no task of type 2 (SHAMAN_GET_WILDS) in flight
#   available = FUN_004f25b0: her state has flag 8 and she is in no task (+0xaf)
#   if (!run || (char)game_turn == 0) state = 0         ; one turn in 256: reset
#   0 -> 1
#   1 -> 2: centre = +0x46e, spiral index 0, one cell a turn, nine of them
#   2  FUN_00460270: the next cell of the spiral (index 0 the centre, then
#      FUN_0049c890(centre, i-1, rot 1)), and on it HER TRIBE's guard tower
#      (type 2, subtype 4, owner, `+0x2c != 1`) whose DOOR she can reach
#      (FUN_004ea920, the route probe). Found -> if it is full and its first
#      occupant is not her, FUN_00407490(tower, 0) puts him out; then, if her
#      state has flag 8, FUN_0043b180 — command 8, into the tower -> 3 (else
#      -> 0). Spiral exhausted (index past 9) -> 4. Two unreachable towers in
#      one call also end the call.
#   3  inside a building (`+0x0e & 0x80`) -> 7; her command failed
#      (FUN_004f39f0) -> 0
#   4 -> 5, index 0
#   5  FUN_00460420: the spiral again for ANY cell she can reach -> 6
#      (exhausted -> 0)
#   6  within 0x400 units (two cells) of that cell's centre on both axes -> 7;
#      else command 3 to it (FUN_0043b2a0) — every turn — and a refusal -> 0
#   7  done (it re-arms the searches' parameters, which nothing then reads)
#
# She stands on the tower in state 21 like any occupant, so the spell-range
# bonus (x4/3, `spell_range` 0x4c2e30) is hers while she is up there. And the
# 256-turn reset re-runs the search, which finds her already in her tower and
# goes straight back to 7.
#
# Ours, named: the route probe is AINav's land connectivity (as everywhere in
# this file); FUN_004f39f0 ("her command failed": state 0x21 with sub-state 3,
# or 2 with `+0xa8 > 4`) is read as "her walk ended without her getting in";
# the walk of state 6 is ordered once per target, not re-issued every turn.
const CMD_STATE_SPELL_DEFENCE := 1038
const SD_SPIRAL_MAX := 9              # +0x462 = 9 at state 1 (0x0045ffda)
const SD_PER_TURN := 1                # +0x468 = 1
const SD_NEAR := 0x400                # a signed compare with 0x400, at-or-above fails, at 0x00460173
const SD_TASK_TYPE_GET_WILDS := 2     # FUN_00462d40(player, 2)
var spell_defence: Dictionary = {}    # player -> {on, centre}   (+0x596 & 0x100, +0x46e)
var sd: Dictionary = {}               # player -> the machine (+0x474 and friends)
# (player, shaman, building id) -> bool: FUN_0043b180, command 8 into a building.
var order_shaman_into: Callable = Callable()


func set_spell_defence(player: int, args: Array) -> void:
	if args.size() < 3:
		return
	var w := int(args[2].get("raw", 0))
	if w == T_ON:
		set_state(player, 10, true)
	elif w == T_OFF:
		set_state(player, 10, false)
	if get_state(player, 10):
		var hx := int(args[0].get("value", 0)) & 0xff
		var hy := int(args[1].get("value", 0)) & 0xff
		spell_defence[player] = {"on": true, "hx": hx, "hy": hy,
			"centre": Vector2i(PopWorld.wrapc(((hx & 0xfe) >> 1) + cell_shift.x),
				PopWorld.wrapc(((hy & 0xfe) >> 1) + cell_shift.y))}
	else:
		spell_defence.erase(player)


# FUN_004f25b0 for a shaman of ours: her state's flag 8 and no task. An unordered
# shaman of ours stands in her type's idle state, which is the engine's 17/19;
# up a tower she is in 21. Both have the flag.
#
# "No task" is `+0xaf == 0` (0x4f25c3, guard_gather.md), the claim an attack's
# gather puts on every member — ours is membership of an attack party
# (`_in_any_party`, as is_shaman_available_for_attack reads it). Without it the
# machine took a shaman who had just reached her attack's waypoint, standing
# idle, and walked her home to her tower; the attack's Land Bridge step then
# found her out of range and dropped the spell (level 6: Matak's shaman
# "approaches the shore ... turns around and returns" every attack).
func _sd_available(sh: Dictionary, player := -1) -> bool:
	if sh.is_empty() or bool(sh.get("dead", false)) or bool(sh.get("drafted", false)):
		return false
	if int(sh.get("ai_claim", 0)) != 0:
		return false
	if player >= 0 and _in_any_party(player, sh):
		return false
	if sh.has("tower"):
		return true
	if int(sh.get("fight", 0)) != 0 or int(sh.get("held", 0)) != 0:
		return false
	if bool(sh.get("ordered", false)) or int(sh.get("to_hut", 0)) != 0:
		return false
	# The level-start rite (person order 18): state 10 with a command in the
	# engine, which lacks the AVAILABLE flag, for the whole rite - ours keeps
	# her in its idle state with no order once the walk to the site is over
	# (Main marks the span `in_rite`). Level 3's yellow shaman was ordered off
	# her site mid-rite (exe_lockstep.md, level 3 turn 17).
	if bool(sh.get("in_rite", false)):
		return false
	return int(sh.get("state", -1)) == PopPerson.idle_state(PopPerson.M_PERSON_MEDICINE_MAN)


func _sd_cell(m: Dictionary, idx: int) -> Vector2i:
	var c: Vector2i = m["centre"]
	if idx == 0:
		return c
	var o := spiral_rot(idx - 1, 1)
	return Vector2i(PopWorld.wrapc(c.x + o.x), PopWorld.wrapc(c.y + o.y))


func shaman_defence_turn(player: int, game_turn: int) -> void:
	var was := int(sd.get(player, {}).get("state", 0))
	_shaman_defence_step(player, game_turn)
	if log_commands and int(sd[player]["state"]) != was and int(sd[player]["state"]) > 1:
		print("AI_SD p=%d state %d -> %d tower=%d spot=%s turn=%d" % [player, was,
			int(sd[player]["state"]), int(sd[player]["tower"]), str(sd[player]["spot"]),
			game_turn])


func _shaman_defence_step(player: int, game_turn: int) -> void:
	if not sd.has(player):
		sd[player] = {"state": 0, "idx": 0, "max": SD_SPIRAL_MAX, "per": SD_PER_TURN,
			"centre": Vector2i.ZERO, "spot": Vector2i(-1, -1), "tower": -1}
	var m: Dictionary = sd[player]
	var on: Dictionary = spell_defence.get(player, {})
	var sh := _shaman_of(player)
	var run := not on.is_empty() and not sh.is_empty()
	if run and not _sd_available(sh, player) and int(m["state"]) != 0:
		run = false
	if run:
		run = tasks_of_type(player, SD_TASK_TYPE_GET_WILDS) == 0
	if not run or (game_turn & 0xff) == 0:
		m["state"] = 0
		return
	match int(m["state"]):
		0:
			m["state"] = 1
		1:
			m["state"] = 2
			m["idx"] = 0
			m["per"] = SD_PER_TURN
			m["max"] = SD_SPIRAL_MAX
			m["centre"] = on["centre"]
		2:
			var r := _sd_find_tower(player, m, sh)
			if r == 0x14:
				var bid := int(m["tower"])
				var b = buildings.get_building(bid)
				m["state"] = 3
				if b != null and int(b.get("occupants", 0)) >= buildings.capacity_of(b):
					var lod: Array = b.get("lodgers", [])
					if not lod.is_empty() and is_same(lod[0], sh):
						return
					var out = buildings.pull_first(bid)
					if out != null and eject_from_building.is_valid():
						eject_from_building.call(bid, out)
				if _sd_available(sh, player) and order_shaman_into.is_valid() \
						and bool(order_shaman_into.call(player, sh, bid)):
					if log_commands:
						print("AI_SD_TOWER p=%d tower=%d" % [player, bid])
					return
				m["state"] = 0
			elif r == 2:
				m["state"] = 4
		3:
			if sh.has("tower"):
				m["state"] = 7
			elif PopCGT.is_lost(sh):
				# 0x004f39f0 -- her command failed (state 0x21, lost): reset
				# her own machine (`player+0x474 = 0`), not the person.
				m["state"] = 0
			elif int(sh.get("to_hut", 0)) == 0 and not bool(sh.get("ordered", false)):
				m["state"] = 0
		4:
			m["state"] = 5
			m["idx"] = 0
		5:
			var r2 := _sd_find_spot(player, m, sh)
			if r2 == 0x16:
				m["state"] = 6
				m["walk"] = Vector2i(-1, -1)
			elif r2 == 2:
				m["state"] = 0
		6:
			var spot: Vector2i = m["spot"]
			var cx := spot.x * 512 + 256
			var cy := spot.y * 512 + 256
			var px := int(sh.get("px", int(sh["gx"]) * 512 + 256))
			var py := int(sh.get("py", int(sh["gy"]) * 512 + 256))
			if _wrap_abs(px - cx) < SD_NEAR and _wrap_abs(py - cy) < SD_NEAR:
				m["state"] = 7
				return
			if m.get("walk", Vector2i(-1, -1)) != spot:
				m["walk"] = spot
				if not order_party_to.is_valid() \
						or int(order_party_to.call(player, [sh], spot.x, spot.y)) <= 0:
					m["state"] = 0
		7:
			m["per"] = 9                     # 0x004601ff..0x00460211, read by nothing
			m["max"] = 0x51


static func _wrap_abs(d: int) -> int:
	var v := absi(d) & 0xffff
	return 0x10000 - v if v > 0x7fff else v


# FUN_00460270(player, shaman, 3, 4, &spot, &tower). One spiral cell a call
# (`+0x468`), at most two unreachable towers.
func _sd_find_tower(player: int, m: Dictionary, sh: Dictionary) -> int:
	if int(m["max"]) < int(m["idx"]):
		return 2
	var fails := 0
	for k in range(int(m["per"])):
		if fails > 1:
			return 0x15
		var c := _sd_cell(m, int(m["idx"]))
		m["idx"] = int(m["idx"]) + 1
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			if int(b.get("gx", -1)) != c.x or int(b.get("gy", -1)) != c.y:
				continue
			if int(b.get("subtype", 0)) != DT_BUILDING_SUBTYPE or int(b.get("owner", -1)) != player:
				continue
			if int(b.get("state", 0)) == DT_BUSY_STATE \
					or _under_construction(b):
				continue
			m["tower"] = int(id)
			var door: Vector2i = buildings.door_cell(b)
			if door.x >= 0 and (world == null or nav.reachable(world, int(sh["gx"]),
					int(sh["gy"]), door.x, door.y)):
				m["spot"] = door
				return 0x14
			fails += 1
			break
	return 0x15


# FUN_00460420(player, shaman, 3): the same spiral, for any cell she can reach.
func _sd_find_spot(player: int, m: Dictionary, sh: Dictionary) -> int:
	if int(m["max"]) < int(m["idx"]):
		return 2
	var fails := 0
	for k in range(int(m["per"])):
		if fails > 1:
			return 0x17
		var c := _sd_cell(m, int(m["idx"]))
		m["idx"] = int(m["idx"]) + 1
		if world == null or nav.reachable(world, int(sh["gx"]), int(sh["gy"]), c.x, c.y):
			m["spot"] = c
			return 0x16
		fails += 1
	return 0x17


# --- ATTACK (token 1059) — the command the whole campaign is built around -----
#
# 334 static statements in 44 levels, more than any other task-allocating
# command, and until this session it did nothing at all: `NAV_CHECK` had been
# taught to answer honestly, `ATTACK` fired three times on level 2025, and the
# order evaporated because nothing consumed it. This is what consumes it.
#
# THE CHAIN, read instruction by instruction out of D3DPopTB.exe:
#
#   jump table 0x0048e770 entry (1059 - 0x404 = 31) = 0x0048cd07, a thunk into
#   the operand reader 0x0048fc50, which EvalFields thirteen operands and calls
#
#   0x004e5fd0(me, enemy, op1, MODE, op3, op4, op5, op6, op7, op8, op9,
#              op10, op11, op12)
#
#     0x004e5fe1  if (!0x004627f0(me, 0x14, 0))   -> 0x0048c650(me,.,1) ; return 0
#     0x004e5ff2  slot = 0x00462730(me)           ; first free slot
#                 if (slot == -1)                 -> 0x0048c650(me,.,2) ; return 0
#     0x004e6005  if (byte[me+0x5b0]) {           ; THE NAV_CHECK LATCH
#                     thing = word[me+0x5ac] ; pos = word[me+0x5aa]
#                     byte[me+0x5b0] = 0 }        ; consumed, once
#                 else switch (MODE) { ...the same target chain NAV_CHECK uses... }
#     0x004e61cc  0x00462790(me, slot, 0x14, thing, op1, op4, 0)
#
# **`0x00492009`'s latch finally has a reader.** `sim/GameAISim.gd` has carried
# `nav_target` with the comment "NOTHING HERE READS IT ... the engine's consumers
# are the attack-task allocators that read player record +0x5aa/+0x5ac; this
# project has no task queue. The debt is the consumer, not the decode." This is
# that consumer, at exactly those two offsets, and it clears the flag byte the
# way `0x00492068` does on the other side.
#
# THE OPERANDS, from cpscr033's shipped statement
# `DO ATTACK BLUE $29 ATTACK_BUILDING INT_NO_SPECIFIC_BUILDING $1 $8 $10 $12
#  ATTACK_NORMAL 0 -1 -1 -1`:
#
#   0  the tribe to attack          (0x45e..0x461 -> 0..3, else EvalField)
#   1  HOW MANY PEOPLE to send      -> task +0x36; every AWAY_* is a PERCENT of it
#   2  MODE   0x42e/0x42f/0x430     -> 0/1/2, the same three NAV_CHECK takes
#   3  building model, or a marker id in mode 0
#   4  -> task +0x3a               the damage budget (cmp at 0x004cc23b)
#   5..7  -> task +0x1f/+0x20/+0x21 the three march spells (0x004f4f40 refuses
#                                      0, 6 Invisibility and 0x13 Shield)
#   8  0x436/0x437/0x438 -> 0/1/2   -> task +0x26, and +0x29 = {1: 1, 2: 3}
#   9  -> task +0x27                written, read by no ATTACK-side routine
#                                      (0x4cb400 / 0x4cceb0 / 0x4d1bb0 / 0x4f2f50)
#   10 a WAYPOINT MARKER ID, or -1  -> task +0x0e as the marker's own word,
#                                      0xffff when the operand is -1
#   11 -> task +0x2f                a marker id, -1 none (0x004cb958, 0x004cc896)
#   12 -> task +0x30                written, read by none of those four
#
# ...plus a snapshot of SEVEN attributes taken at allocation time, three of
# which are ONE-SHOT and are zeroed as they are read (0x004e63bc, 0x004e63ed):
# EMPTY_AT_WAYPOINT, DONT_USE_BOATS and DONT_GROUP_AT_DT. A script arms them
# just before the ATTACK and the next attack starts clean.
const CMD_ATTACK := 1059
const ATTACK_MODE_MARKER := 0         # a compare against 0x42e
const ATTACK_MODE_BUILDING := 1       # a compare against 0x42f
const ATTACK_MODE_PERSON := 2         # a compare against 0x430
const ATTACK_NO_WAYPOINT := 0xffff    # a 16-bit store of 0xffff to +0x44
# ORs of 1 and 2 into the byte at +0x67 — the two one-shot attribute flags folded into
# the task's own byte at +0x31.
const ATTACK_FLAG_DONT_USE_BOATS := 1
const T_ATTACK_BY_BOAT := 1079        # op8, `ATTACK_BY_BOAT`
const T_ATTACK_BY_BALLOON := 1080     # op8, `ATTACK_BY_BALLOON`
const ATTACK_FLAG_DONT_GROUP_AT_DT := 2

# The last ATTACK outcome, for the `--ai-log` line — same reason the drum tower
# has one. "refused by the gate", "no free slot" and "nothing to attack" are
# three different states of the world and the script stores none of them.
var _last_attack_outcome := ""
# ...and a tally of them, because a census prints no log. An ATTACK that takes
# no slot and an ATTACK that never ran are the same number of task allocations
# and completely different findings; this is the only thing that separates them.
var attack_outcomes: Dictionary = {}


# `0x004e5fd0`. Returns WHY, like `put_person_in_dt`.
func attack(player: int, args: Array) -> String:
	if args.size() < 13:
		return "short-args"
	# 0x004e5fe1 — the STATE_AUTO_ATTACK bit and the MAX_ATTACKS quota, BEFORE
	# anything else is looked at. A script that never says `DO STATE_AUTO_ATTACK
	# ON` cannot attack however many times it issues the command.
	if not can_allocate(player, TASK_TYPE_ATTACK):
		return "gate"
	# 0x004e5ff2 — and the free slot is taken before the target search, so a
	# command that finds no target leaves the slot free.
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	var count := int(args[1].get("value", 0))
	var mode := int(args[2].get("value", args[2].get("raw", 0)))
	# `_nav_target` switches on the RAW constants (1071/1072); the engine's
	# 0x4e6040 switch happens to see the mapped value, and the raw one is the
	# one that reaches the shaman (attack_states.md section 8.3).
	var raw_mode := mode
	if mode == NAV_ATTACK_MARKER:
		mode = ATTACK_MODE_MARKER
	elif mode == NAV_ATTACK_BUILDING:
		mode = ATTACK_MODE_BUILDING
	elif mode == NAV_ATTACK_PERSON:
		mode = ATTACK_MODE_PERSON
	var what := int(args[3].get("value", 0))
	var to := Vector2i(-1, -1)
	var thing := 0
	var shaman := false
	var target_ref = null
	var via := "target"
	# 0x004e6005 — the latch first, and it wins over the mode switch entirely.
	if nav_target.has(player):
		var lat: Dictionary = nav_target[player]
		to = lat["cell"]
		thing = int(lat["thing"])
		nav_target.erase(player)              # a byte store of 0 to +0x5b0
		via = "latch"
	elif mode == ATTACK_MODE_MARKER:
		if what < 0 or what >= markers.size():
			return "no-marker"
		to = markers[what]
	else:
		var t: Dictionary = _nav_target(_tribe_of(args[0]), raw_mode, what)
		if t.is_empty():
			if log_commands:
				# Both fallbacks came back empty: the enemy has no building
				# (bar model 0xa) and no person at all.
				print("AI_ATTACK_NO_TARGET p=%d enemy=%d buildings=%d people=%d" % [
					player, _tribe_of(args[0]), _nav_pool_buildings(_tribe_of(args[0])).size(),
					_people_of_tribe(_tribe_of(args[0]))])
			return "no-target"               # 0x004e60c7 / 0x004e612b
		to = t["cell"]
		thing = int(t["thing"])
		# byte compares of +0x2a with 1 and +0x2b with 7 at 0x004cbb32 — the
		# executor asks this of the thing record every turn. NOT known down the
		# LATCH path, where NAV_CHECK stored only a position and an id, so that
		# path answers "not the shaman" and is labelled as doing so.
		shaman = int(t.get("subtype", 0)) == M_PERSON_MEDICINE_MAN
		target_ref = t.get("ref", null)
	# `word[esi+0x44]`: operand 10 is a marker ID, not a position, and -1 means
	# "no waypoint" rather than "marker -1".
	var wp := int(args[10].get("value", -1))
	var waypoint := Vector2i(-1, -1)
	if wp >= 0 and wp < markers.size():
		waypoint = markers[wp]
	var away := PackedInt32Array()
	for pair in ATTACK_AWAY_CLASSES:
		away.append(attrib_of(player, int(pair[0])))
	var retreat := attrib_of(player, ATTR_RETREAT_VALUE)
	var base_retreat := attrib_of(player, ATTR_BASE_UNDER_ATTACK_RETREAT)
	var group_option := attrib_of(player, ATTR_GROUP_OPTION)
	# THE THREE ONE-SHOTS, read and cleared in the same breath (0x004e63bc,
	# 0x004e63ed, and 0x004e634a for EMPTY_AT_WAYPOINT).
	var empty_at_waypoint := attrib_of(player, ATTR_EMPTY_AT_WAYPOINT)
	var flags := 0
	if attrib_of(player, ATTR_DONT_USE_BOATS) != 0:
		flags |= ATTACK_FLAG_DONT_USE_BOATS
	if attrib_of(player, ATTR_DONT_GROUP_AT_DT) != 0:
		flags |= ATTACK_FLAG_DONT_GROUP_AT_DT
	set_attrib_of(player, ATTR_EMPTY_AT_WAYPOINT, 0)
	set_attrib_of(player, ATTR_DONT_USE_BOATS, 0)
	set_attrib_of(player, ATTR_DONT_GROUP_AT_DT, 0)
	# op8 ATTACK_NORMAL/BY_BOAT/BY_BALLOON (1078..1080) -> task +0x26 = 0/1/2
	# (0x4e6291), +0x29 the vehicle subtype 1 / 3 (0x4e62cc / 0x4e62d2); op9 raw
	# -> +0x27, keep a driver (0x4e62da). A person-mode attack on a shaman who is
	# inside a vehicle goes by boat whatever op8 said (0x4e6296..0x4e62b7).
	# docs/engine/decodes/ai_vehicles.md 3.1.
	var by_vehicle := 0
	var op8 := int(args[8].get("value", args[8].get("raw", 0)))
	if op8 == T_ATTACK_BY_BOAT:
		by_vehicle = 1
	elif op8 == T_ATTACK_BY_BALLOON:
		by_vehicle = 2
	if mode == ATTACK_MODE_PERSON and shaman and target_ref is Dictionary \
			and int((target_ref as Dictionary).get("veh", 0)) != 0:
		by_vehicle = 1
	slot = allocate_task(player, TASK_TYPE_ATTACK, {
		"by_vehicle": by_vehicle, "vkind": 3 if by_vehicle == 2 else 1,
		"keep_driver": int(args[9].get("value", 0)) if by_vehicle != 0 else 0,
		"target": to, "thing": thing, "count": count, "mode": mode,
		"what": what, "waypoint": waypoint, "away": away,
		"retreat": retreat, "base_retreat": base_retreat,
		"group_option": group_option, "empty_at_waypoint": empty_at_waypoint,
		"flags": flags, "class": 0, "gathered": 0, "party": [],
		"target_shaman": shaman,
		# THE OPERANDS THE MARCH AND THE FIGHT READ (0x004e6260..0x004e6329):
		# op4 the damage budget (+0x3a), op5..7 the three spells (+0x1f..
		# +0x21), op0's tribe (+0x1e), op11/op12 (+0x2f/+0x30), the original
		# target (+0x1a, the wander's centre) and SET_ATTACK_VARIABLE's
		# variable (+0x18, `player+0x5a8`), written 0 on the spot.
		"damage_budget": int(args[4].get("value", 0)),
		"spells": [_spell_operand(args[5]), _spell_operand(args[6]),
			_spell_operand(args[7])],
		"target_tribe": _tribe_of(args[0]),
		"target_ref": target_ref,
		"what8": what & 0xff,
		"marker1": int(args[11].get("value", -1)),
		"op12": int(args[12].get("value", -1)),
		"orig_target": to, "regroup": Vector2i(-1, -1),
		"damage": 0, "timer": 0, "steps": 0, "wander": 0, "delay": 0,
		"resume": 0, "var": int(attack_variable.get(player, -1)),
	})
	_write_attack_var(player, int(attack_variable.get(player, -1)), 0)
	return "task%d@(%d,%d)/%s" % [slot, to.x, to.y, via]


# --- The type-0x14 executor, `0x004cb400` ------------------------------------
#
# 5,948 bytes and a TWENTY-FOUR state machine (`word[task+0x42]`, table
# `0x004ccac4`) — by a wide margin the largest task executor in the game, and
# the whole of a computer player's assault: muster, march, waypoint, retreat,
# regroup, disband. SIX of its states are decoded and implemented here and the
# other eighteen are NOT; what that costs is stated at the bottom rather than
# hidden, because an executor that silently stops halfway is exactly the kind of
# thing this project's notes exist to prevent.
#
#   0  0x004cb55e  zero the counters (+0, +8, +0xc, +0x25) ; state = 2 ; FALL
#                  THROUGH into state 2's arm in the same call (the arm at
#                  0x004cb57b is literally the next instruction, and it is also
#                  table entry 2) — the same structural fall-through type 7 has.
#   2  0x004cb57b  0x004f5c80(player, task, 3) — the per-player attention lock.
#   3  0x004cb592  THE GATHER. `class = ++byte[task+0x25]`; for class 1..6,
#                  `want = attribs[AWAY_k] * op1 / 100` clamped to 100. A class
#                  whose want is 0 falls straight through to the next one in the
#                  SAME call; a class with work collects up to `want` people of
#                  its subtype (0x004f8490) and RETURNS, so a party is assembled
#                  one non-empty class per turn. After class 6, top up to op1
#                  with any subtype at all. Nothing gathered -> verdict 4, state 0x17.
#   4  0x004cb847  0x004f5d10(player, task, 5) — a pure one-turn step.
#   5  0x004cb85e  `0x00435730(player, 3, 0, 0x004f6020(player))` — command 3,
#                  "move the selection to this position", pushed on the player's
#                  own command ring: the SAME ring PUT_PERSON_IN_DT's command 8
#                  goes through, and the same one a human's click uses. The
#                  position is the player's OWN BASE — the party musters at home
#                  before it marches. state = 6, resume-state +0x44 = 0x12.
#   22 0x004cca4a  THE DELAY: `--byte[task+0x2e]`; at zero, `state = word[+0x44]`.
#   23 0x004cca6b  release the party (0x004f6840), then `0x00462770` — the free.
#
# AND THE ONE THAT PROVES THE ATTRIBUTE DECODE: state 3 ends
# a byte test of task+0x31 against 2 (nonzero: state = 7), i.e. **DONT_GROUP_AT_DT skips
# the muster**, which is what an attribute of that name has to mean and which
# neither file says. Same byte, same bit, set from attribute 42 by the worker
# above.
#
# WHAT IS NOT DECODED, and what it costs: states 6..21 are the march itself.
# A party therefore musters at its own base and stops there, holding its slot —
# which is what the engine does when a muster never completes, and which
# MAX_ATTACKS then bounds. It is NOT given an invented timeout: this file
# already records that inventing a lifetime is the one change that would make
# INT_CP_FREE_ENTRIES lie in the other direction.
const ATTACK_STATE_GATHER := 3
const ATTACK_STATE_MARCH := 6         # the first state this seam does not run
const ATTACK_STATE_SKIP_MUSTER := 7   # a 16-bit store of 7 to +0x42 at 0x004cb813
const ATTACK_STATE_ASSAULT := 0xf     # a 16-bit store of 0xf to +0x42 at 0x004cbacd
const ATTACK_STATE_DONE := 0x17       # 23 — the free
const ATTACK_CLASSES := 5             # percentage classes (k=0..4); the shaman is k=5
const ATTACK_SHAMAN_CLASS := 5        # engine k=6 (0x4cb658): boolean step
const ATTACK_PARTY_MAX := 100         # a signed compare with 0x64, less continues, at 0x004cb6b3


func _tick_attack(player: int, slot: int, t: Dictionary) -> void:
	if attack_trace:
		var prev := int(t.get("state", 0))
		_tick_attack_inner(player, slot, t)
		_attack_trace_line(player, slot, t, prev)
		return
	_tick_attack_inner(player, slot, t)


# --attack-trace (harness logging, E5): one ATTACK_TRACE line per transition
# and a status line every ATTACK_TRACE_EVERY steps while a state holds, with
# the party, the shaman, the spells and the condition the state is waiting on.
var attack_trace := false
var _trace_turn := -1
const ATTACK_TRACE_EVERY := 64
const ATTACK_STATE_NAMES := {
	0: "init", 2: "lock", 3: "gather", 4: "pre-muster", 5: "muster",
	6: "wait-party", 7: "after-muster", 8: "waypoint", 9: "choose-march",
	0xa: "march", 0xb: "lock-regroup", 0xc: "regroup", 0xd: "own-spells",
	0xe: "lock-assault", 0xf: "assault", 0x10: "fight", 0x11: "hunt-shaman",
	0x12: "post-muster", 0x13: "huddle", 0x14: "huddle-done",
	0x15: "marker-spell", 0x16: "delay", 0x17: "done",
}


func _attack_trace_line(player: int, slot: int, t: Dictionary, prev: int) -> void:
	var st := int(t.get("state", 0))
	var changed := st != prev
	if not changed and (int(t.get("steps", 0)) % ATTACK_TRACE_EVERY) != 0:
		return
	var party_s := []
	for p in t.get("party", []):
		if p is Dictionary:
			party_s.append("%d:s%d/st%d@(%d,%d)%s%s%s" % [int(p.get("id", -1)),
				int(p.get("subtype", 0)), int(p.get("state", 0)),
				int(p.get("gx", -1)), int(p.get("gy", -1)),
				" ord" if bool(p.get("ordered", false)) else "",
				" fight" if int(p.get("fight", 0)) != 0 else "",
				" dead" if bool(p.get("dead", false)) else ""])
	var sh := _shaman_of(player)
	var sh_s := "none"
	if not sh.is_empty():
		var mana := -1.0
		if mana_of.is_valid():
			mana = float(mana_of.call(player)) * float(_max_mana())
		sh_s = "%d st%d@(%d,%d) mana=%d cool=%d cancast=%s claim=%s goal=%s" % [
			int(sh.get("id", -1)), int(sh.get("state", 0)),
			int(sh.get("gx", -1)), int(sh.get("gy", -1)), int(mana),
			int(spell_cooldown.get(player, 0)),
			str(_shaman_can_cast(player, sh)), str(sh.get("ai_claim", 0)),
			str(sh.get("ai_goal", "-"))]
	var why := ""
	var names: Dictionary = AIVehicleTasks.VATTACK_STATE_NAMES \
		if int(t.get("by_vehicle", 0)) != 0 else ATTACK_STATE_NAMES
	if int(t.get("by_vehicle", 0)) != 0:
		var vs: Array = []
		for V in AIVehicleTasks.vehicle_list(self):
			if int(V.get("ai_claim", 0)) == slot + 1:
				vs.append("#%d@(%d,%d)n%d" % [int(V["id"]), int(V["x"]) >> 9, int(V["y"]) >> 9,
					int(V["count"])])
		why = "vkind=%d keep=%d need=%d vsize=%d timer=%d boats=[%s]" % [int(t.get("vkind", 0)),
			int(t.get("keep_driver", 0)), int(t.get("need", 0)), int(t.get("vsize", 0)),
			int(t.get("timer", 0)), ", ".join(vs)]
	match st if int(t.get("by_vehicle", 0)) == 0 else -1:
		ATTACK_STATE_MARCH:
			var still := 0
			var n := 0
			var held: Array = []
			for p in _attack_members(player, t):
				n += 1
				if _member_muster_still(p):
					still += 1
				elif held.size() < 4:
					var mv := muster_view(p)         # why he holds the wait: state / speed
					var claims := ""
					for i in range((tasks.get(player, []) as Array).size()):
						var ot = tasks[player][i]
						if ot != null and _has_ref(ot.get("party", []), p):
							claims += "%d:%d," % [i, int(ot.get("type", -1))]
					held.append("#%d s%d/st%d/spd%d%s@(%d,%d) in[%s] goal=%s" % [int(p.get("thing", -1)),
						int(p.get("subtype", 0)), mv.x, mv.y, " ord" if bool(p.get("ordered", false)) else "",
						int(p["gx"]), int(p["gy"]), claims + "ai_claim=%d to_hut=%d tower=%d yard=%s flags=%x" % [int(p.get("ai_claim", 0)),
							int(p.get("to_hut", 0)), int(p.get("tower", 0)), str(p.has("yard")),
							int(p.get("flags", 0))],
						str(p.get("ai_goal", "-"))
						+ " tx=(%d,%d) path=%d rp=%s sub=%d" % [int(p.get("tx", -1)), int(p.get("ty", -1)),
						(p.get("path", []) as Array).size(), str(p.get("route_pending", false)),
						int(p.get("state_sub", -1))]])
			why = "still=%d/%d timer=%d/%d resume=%d held=%s" % [still, n,
				int(t.get("timer", 0)), ATTACK_TIMEOUT, int(t.get("resume", 0)), str(held)]
		0x15:
			var id := _ground_spell(t)
			var at := _marker1_cell(t)
			why = "ground=%s at=%s afford=%s inrange=%s steps&7=%d" % [
				AI_SPELL_NAMES.get(id, str(id)), str(at),
				str(_spell_affordable(player, id)) if id != 0 else "-",
				str(_spell_in_range(sh, at, id)) if id != 0 and not sh.is_empty() and at.x >= 0 else "-",
				int(t.get("steps", 0)) & 7]
		ATTACK_STATE_SKIP_MUSTER, 2, 0xb, 0xe:
			why = "lock=%s" % str(attention.get(player, "free"))
		0x16:
			why = "delay=%d resume=%d" % [int(t.get("delay", 0)), int(t.get("resume", 0))]
	print("ATTACK_TRACE turn=%d p=%d slot=%d %s %d(%s)->%d(%s) steps=%d target=%s wp=%s marker1=%d spells=%s gathered=%d/%d party=[%s] shaman={%s} %s" % [
		_trace_turn, player, slot, "T" if changed else "-", prev,
		names.get(prev, "?"), st, names.get(st, "?"),
		int(t.get("steps", 0)), str(t.get("target", "-")), str(t.get("waypoint", "-")),
		int(t.get("marker1", -1)), str(t.get("spells", [])),
		int(t.get("gathered", 0)), int(t.get("count", 0)), ", ".join(party_s), sh_s, why])


func _tick_attack_inner(player: int, slot: int, t: Dictionary) -> void:
	# a byte compare of +0x26 with 0 guarding a call to 0x4cceb0, at 0x004cb426, before anything
	# else: a boat or balloon attack is a different executor entirely.
	if int(t.get("by_vehicle", 0)) != 0:
		AIVehicleTasks.tick_vehicle_attack(self, player, slot, t)
		return
	# an increment of the dword at +8, at 0x004cb54b — every step, before the dispatch.
	# The "every fourth / eighth step" gates below (a byte test of +8 against 3)
	# count these, not game turns.
	t["steps"] = int(t.get("steps", 0)) + 1
	_drop_lost_members(player, t)             # 0x004cbccd / 0x004d175a / 0x004d2230
	if int(t.get("state", 0)) > 5:
		_attack_escort(player, t)             # 0x004cb473..0x004cb546
	match int(t.get("state", 0)):
		0:
			t["class"] = 0
			t["gathered"] = 0
			t["party"] = []
			t["state"] = 2
			_tick_attack_inner(player, slot, t)     # the fall-through, 0x004cb57b
		2:
			# `0x004f5c80`: the attention lock (see attention_take). An ATTACK
			# takes it whenever it is free, and waits while another task —
			# another attack, or a SPELL_ATTACK mid-selection — holds it. The
			# same gate guards states 7, 0xb and 0xe; the releases follow the
			# engine's `0x004f6440` sites at states 5, 8, 9, 0xc and 0xf.
			if attention_take(player, slot, t):
				t["state"] = ATTACK_STATE_GATHER
		ATTACK_STATE_GATHER:
			_attack_gather(player, t)
		4:
			t["state"] = 5
		5:
			_attack_muster(player, t)
			attention_release(player, slot)            # 0x004cb877
		ATTACK_STATE_MARCH:
			_attack_wait(player, t, ATTACK_STATE_DONE, true)     # 0x004d14f0
		ATTACK_STATE_SKIP_MUSTER:
			# 0x004cb8fe..0x004cb979: every exit from state 7 is a lock grant
			# that sets the next state only when it succeeds.
			# The marker-spell branch sets 0x15 directly, WITHOUT the lock
			# (0x4cb95e); only the branches to 8, 9 and 0xf go through 0x4f5c80 (the state setter).
			if t.get("waypoint", Vector2i(-1, -1)).x < 0 and _ground_spell(t) != 0 \
					and _marker1_cell(t).x >= 0:
				_attack_after_muster(t)
			elif attention_take(player, slot, t):
				_attack_after_muster(t)
		8:
			# 0x004cb98c: re-select the party and send it to the WAYPOINT,
			# then wait for it in state 6 with 7 as the resume.
			_attack_move(player, t, Vector2i(t.get("waypoint",
				Vector2i(-1, -1))), "waypoint")
			t["timer"] = 0
			t["waypoint"] = Vector2i(-1, -1)
			t["resume"] = ATTACK_STATE_SKIP_MUSTER
			t["state"] = ATTACK_STATE_MARCH
			attention_release(player, slot)            # 0x004cba02
		9:
			_attack_choose_assault(player, t)
			attention_release(player, slot)            # 0x004cbb97
		0xa:
			_attack_march_watch(player, t)
		0xb:
			if attention_take(player, slot, t):        # 0x004cbff1
				t["state"] = 0xc
		0xc:
			_attack_regroup(player, t)
			attention_release(player, slot)            # 0x004cc061
		0xd:
			_attack_own_spells(player, t)      # 0x004d1bb0
		0xe:
			if attention_take(player, slot, t):        # 0x004cc0c1
				t["state"] = ATTACK_STATE_ASSAULT
		ATTACK_STATE_ASSAULT:
			_attack_assault(player, t)
			attention_release(player, slot)            # 0x004cc0f9
		0x10:
			_attack_fight(player, t)
		0x11:
			_attack_hunt_shaman(player, t)
		0x12:
			# 0x004cc73f — after the muster: a party with an Invisibility or a
			# Shield to cast on itself gets it first.
			t["state"] = 0x13 if _own_party_spell(t) != 0 \
				else ATTACK_STATE_SKIP_MUSTER
		0x13:
			_attack_huddle(player, t)          # 0x004d1910
		0x14:
			t["state"] = 0xd                   # 0x004cc7c0
			t["resume"] = ATTACK_STATE_SKIP_MUSTER
		0x15:
			_attack_marker_spell(player, t)
		0x16:
			# 0x004cca4a, THE DELAY: `--byte[task+0x2e]`; at zero, resume.
			t["delay"] = int(t.get("delay", 0)) - 1
			if int(t["delay"]) <= 0:
				t["state"] = int(t.get("resume", ATTACK_STATE_DONE))
		ATTACK_STATE_DONE:
			# 0x004cca6b: release, then "finished" (5) into the script's
			# attack variable unless something already wrote a verdict there.
			if not release_party.is_null():
				release_party.call(player, t.get("party", []))
			# 0x004f6840 takes the lock to release the party and drops it.
			if attention_take(player, slot, t):
				attention_release(player, slot)
			if _read_attack_var(player, int(t.get("var", -1))) == 0:
				_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_DONE)
			if log_commands:
				print("AI_ATTACK_END p=%d damage=%d steps=%d" % [player,
					int(t.get("damage", 0)), int(t.get("steps", 0))])
			free_task(player, slot)
		_:
			pass


# State 3. One non-empty class per turn, then the top-up.
# docs/engine/decodes/attack_gather.md: classes k = 0..4 are percentages of the
# head count; class 5 (AWAY_SHAMAN) is a BOOLEAN step that never ends the call,
# so it always shares a step with the top-up. Oracle `ai_attack_gather`.
# Test seam: when on, each ask of the shared gather is appended as
# [subtype, want, got] (the oracle fixture's per-call record).
var gather_trace_on := false
var gather_trace: Array = []


func _attack_gather(player: int, t: Dictionary) -> void:
	if not attack_gather_classes(player, t, int(t.get("count", 0))):
		return
	var next_state := 4
	if int(t["gathered"]) <= 0:
		# 0x004cb824: (0x48c650 called with arguments 4, word[task+0x18], player)
		# — the verdict NOBODY GATHERED goes into the script's attack
		# variable BEFORE state 0x17, whose own write of 5 (0x004cca91) only
		# fills a variable still at 0. A script reading it sees 4, not 5.
		_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_NO_MEMBERS)
		next_state = ATTACK_STATE_DONE
	elif (int(t.get("flags", 0)) & ATTACK_FLAG_DONT_GROUP_AT_DT) != 0:
		next_state = ATTACK_STATE_SKIP_MUSTER # 0x004cb809
	# THE PARTY IS THE ONLY WITNESS THIS DECISION HAS. `order_party_to` fires
	# once and only when somebody moved, so "gathered nobody" and "the executor
	# never ran" look identical in a log without this — the same lesson the kill
	# matrix's `internal_values` and the drum tower's outcome string record.
	if log_commands:
		print("AI_ATTACK_PARTY p=%d want=%d gathered=%d away=%s -> state %d"
			% [player, int(t.get("count", 0)), int(t["gathered"]), str(Array(t["away"])),
				next_state])
	t["state"] = next_state


# The class loop and the top-up, shared with the boat attack's state 4
# (0x4cd545, which sizes it by task +0x14 instead of +0x36). Returns true on
# the step that ran the top-up, i.e. when the gather is over.
# `no_veh`: the vehicle attack's state 4 under DONT_USE_BOATS (task +0x31 & 1)
# also sets each gathered person's `P[+0x14] |= 0x2000` (0x4cd668 / 0x4cd713 /
# 0x4cd7c6), the bit that turns the route probe's vehicle use off for him
# (RouteProbe.set_no_vehicles). The foot attack (0x4cb400) never sets it.
func attack_gather_classes(player: int, t: Dictionary, want_total: int,
		no_veh := false) -> bool:
	while int(t["class"]) < ATTACK_CLASSES + 2:    # the engine byte runs to 7
		var k := int(t["class"])
		t["class"] = k + 1
		var away: PackedInt32Array = t["away"]
		if k == ATTACK_SHAMAN_CLASS:
			# 0x004cb658: `AWAY_SHAMAN` is compared with zero and never
			# multiplied. She counts as ONE (also when locked, 0x4cb674), is
			# only parked/joined when unlocked, and the loop falls on into k=7
			# and the top-up in this same call.
			if int(away[k]) != 0:
				var her := _shaman_of(player)
				if not her.is_empty() and int(her.get("ai_claim", 0)) == 0 \
						and not _in_any_party(player, her):
					t["gathered"] = int(t["gathered"]) + 1
					if no_veh:
						RouteProbe.set_no_vehicles(her)   # 0x4cd668
					her.erase(SPY_FIGHT_SEEN)
					her.erase(PREACH_SEEN)
					if (int(her.get("flags", 0)) & PopPerson.FLAG_LOCKED) == 0:
						(t["party"] as Array).append(her)
						park_person(her)              # 0x4cb717 / 0x4cd72f
			continue
		if k >= ATTACK_CLASSES:
			continue                              # k = 7: no entry in the switch
		# a multiply by +0x36 then a signed divide by 0x64 — a signed divide by 100,
		# truncating, so 40% of 2 people is 0 and not 1.
		var want: int = int(away[k]) * want_total / 100
		if want > ATTACK_PARTY_MAX:
			want = ATTACK_PARTY_MAX
		if want <= 0:
			continue                          # 0x004cb6ab -> the next class
		var got: Array = _collect_people(player,
			int(ATTACK_AWAY_CLASSES[k][1]), want, t["party"])
		for q in got:
			if no_veh:
				RouteProbe.set_no_vehicles(q)     # 0x4cd713
			park_person(q)                    # 0x4cb697 / 0x4cd684
		t["gathered"] = int(t["gathered"]) + got.size()
		if gather_trace_on:
			gather_trace.append([int(ATTACK_AWAY_CLASSES[k][1]), want, got.size()])
		return false                          # one class per turn
	# a byte compare of +0x25 with 7 — every class has had its turn, so top up to the
	# operand's own total with anyone (-1 pushed three times at 0x004cb755).
	var short := want_total - int(t["gathered"])
	if short > 0:
		var got: Array = _collect_people(player, -1, short, t["party"])
		for q in got:
			if no_veh:
				RouteProbe.set_no_vehicles(q)         # 0x4cd7c6
			park_person(q)                        # 0x4cb798 / 0x4cd7e2
		t["gathered"] = int(t["gathered"]) + got.size()
		if gather_trace_on:
			gather_trace.append([-1, short, got.size()])
	return true


# `0x004f8490(p, s1, s2, bldg, 1, pos, flags, want, buf)`: the player's OWN
# people of the subtype that are not already spoken for, NEAREST-FIRST by
# `0x004f8390`'s sorted insertion (oracle `ai_gather_insert`) — all 14 callers
# pass mode 1, so list order never decides anything but ties (a later candidate
# goes AFTER an equal-distance earlier one: it needs `d < buf[j]`).
#
# The engine visits candidates CLASS-MAJOR: its outer loop sweeps the seven
# pick classes 0..6 (`word[person+0x76] & 0x7000 >> 12`, formats/unit-selection.md
# §1, sim/PickClass.gd) and the inner one the player's list, so with the strict
# `<` insertion a class only breaks distance ties (WP06-22: the visit order is
# class, then list position).
# `pos` defaults to the player's base (the attack gather reads `p+0x911/913`);
# the other callers' pos argument is not individually confirmed here — see
# docs/formats/ai-computer-player.md "Corrections this makes".
# FUN_004f3200: is this person manning a DRUM TOWER? `+0xe & 0x80` (our
# FLAG_IN_BUILDING, +0x0c & 0x800000) and the thing on his cell is a building of
# subtype 4. The sweep helper's flag 0x40 rejects exactly these.
func manning_drum_tower(p: Dictionary) -> bool:
	if (int(p.get("flags", 0)) & PopTower.FLAG_IN_BUILDING) == 0 or buildings == null:
		return false
	var id: int = buildings.building_on_cell(int(p.get("gx", -1)), int(p.get("gy", -1)))
	if id < 0:
		return false
	var b = buildings.get_building(id)
	return b != null and int(b.get("subtype", 0)) == DT_BUILDING_SUBTYPE


# `(word[p+0x76] & 0x7000) >> 12`: FUN_004f42c0's pick class; 6 until written
# (class 7 is never written, so it can never be swept).
static func pick_class_of(p: Dictionary) -> int:
	return clampi(int(p.get("pick_class", 6)), 0, 7)


func _collect_people(player: int, subtype: int, want: int, party: Array,
		pos_cell := Vector2i(-1, -1), skip_tower := false, flags := -1) -> Array:
	var out: Array = []
	if people == null or want <= 0:
		return out
	if want > 100:
		want = 100
	if pos_cell.x < 0:
		pos_cell = _base_cell(player)
	var cands: Array = []
	var buf: Array = []
	var pos := gather_pos_word(pos_cell)
	for p in people.list:
		if int(p.get("owner", -1)) != player:
			continue
		if subtype >= 0 and int(p.get("subtype", 0)) != subtype:
			continue
		if p in party:
			continue
		if bool(p.get(PopPerson.RESERVED_TRAIN, false)):
			continue                        # `+0x76 & 0x804` (0x4f7f19 ..)
		# "Not already spoken for" (the doc above): a brave on a live building
		# plan's crew is on a command-6 job, so `0x004f25b0` (JOBLESS: state
		# flags bit 8 and `+0xaf` clear) refuses him and the sweep passes him
		# by. Without this the first guard/attack party took the crew's one
		# wood hauler off to a marker 30 cells away with his load in his
		# hands: the plan's only BUILD worker slot stayed "taken" by a man
		# who never came back, so level 4's first building sat at wood 0 for
		# the whole game (the enemy "doing nothing").
		if bool(p.get("dead", false)) or _on_live_plan(p):
			continue
		if int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN:
			continue                        # a byte compare of +0x2b with 7 at 0x4f8676
		if skip_tower and manning_drum_tower(p):
			continue                        # flags 0x40: never off his tower (0x4f85bb)
		if flags >= 0:
			# A caller whose flags are wired: the engine's own candidate and
			# available tests (`_pf_pass`, held to oracle ai_gather).
			if not _gather_available(player, p, subtype, flags):
				continue
		elif int(p.get("ai_claim", 0)) != 0 and not _ai_order_bit(p):
			# +0xaf != 0 is never 0x4f25b0-free; for the callers still on this
			# path (ATTACK 7, DEFEND 0x47 ...) a group-99 guard is available
			# only through flag 1/4 or the AI-order bit, none of which an
			# ONLY_STAND guard carries once he is posted (the decode doc, 3).
			continue
		cands.append(p)
	# Class-major visit order (0x4f854b's class loop round the list walk).
	var order: Array = []
	for c in range(7):
		for i in range(cands.size()):
			if pick_class_of(cands[i]) == c:
				order.append(i)
	for i in order:
		var cp: Dictionary = cands[i]
		gather_insert(buf, int(cp["gx"]) * 512, int(cp["gy"]) * 512, i, pos, want)
	for e in buf:
		if out.size() >= want:
			break
		var q: Dictionary = cands[int(e[1])]
		take_claim_party(player, party, q)  # 0x4f2440(q, slot + 1) overwrites his claim
		party.append(q)
		q.erase(SPY_FIGHT_SEEN)             # `and [p+0x10], ~0x40` (0x004cb67e)
		q.erase(PREACH_SEEN)                # ...the same bit is the preacher's latch
		out.append(q)
	return out


# The finder's row for the gather, with one change: a hut LODGER (state 0x15,
# flag 8 in the engine) counts as free, as he did on this gather's legacy path,
# rather than as `_pf_row`'s busy (see its "does NOT model" note). A drum
# tower's crew stays busy.
func _gather_available(player: int, p: Dictionary, subtype: int, flags: int) -> bool:
	var row := _pf_row(player, p)
	if _in_trainer(p):
		row[1] = 10                            # mode 3 entrant: command 8 current
		row[10] = [PopPerson.CMD_ENTER, 0, 0]
	elif int(row[1]) == 10 and (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) != 0 \
			and not manning_drum_tower(p) and PopPerson.command_type(p) == PopPerson.CMD_NONE:
		var q := p.duplicate()
		q["flags"] = int(p.get("flags", 0)) & ~PopBuildings.FLAG_IN_BUILDING
		if not _pf_busy(q):
			row[1] = 0x15
	if manning_drum_tower(p) and (flags & 0x40) != 0:
		return false                        # 0x4f3200
	var none := func(_s: int): return false
	return _pf_pass(row, flags, subtype, subtype, -1, [], none, none, _pf_rec(player))


# `+0x14 & 1` as `_pf_row` reads it: set only while an AI-issued hut walk runs.
static func _ai_order_bit(p: Dictionary) -> bool:
	return bool(p.get("ai_ordered", false)) and int(p.get("to_hut", 0)) != 0


# The half-cell word the engine passes as `pos`: low byte = x, high byte = y,
# each `cell * 2` (`(P >> 8) & 0xfe` of a position word; sub-cell bits drop).
static func gather_pos_word(cell: Vector2i) -> int:
	return ((cell.x * 2) & 0xfe) | (((cell.y * 2) & 0xfe) << 8)


# `0x004f8390`'s distance: wrapped Manhattan in half-cells, `wrap(v) = v > 0x80
# ? 0x100 - v : v`; `pos` bytes are NOT masked (the fixture's `what`).
static func gather_dist(x: int, y: int, pos: int) -> int:
	var dx := absi(((x >> 8) & 0xfe) - (pos & 0xff))
	var dy := absi(((y >> 8) & 0xfe) - ((pos >> 8) & 0xff))
	if dx > 0x80:
		dx = 0x100 - dx
	if dy > 0x80:
		dy = 0x100 - dy
	return dx + dy


# `0x004f8390`: insert person (x, y, idx) into the sorted run `buf` (entries
# [dist, idx]) at the first slot j < want whose dist is greater; entries j..n-1
# shift up one (n clamps to 99 when the run is 100 long, so the last falls off).
# Returns 1 when inserted, 0 when nothing in the first `want` slots is farther.
static func gather_insert(buf: Array, x: int, y: int, idx: int, pos: int,
		want: int) -> int:
	var d := gather_dist(x, y, pos)
	var n := buf.size()
	var j := 0
	while j < want:
		if j >= n or d < int((buf[j] as Array)[0]):
			break
		j += 1
	if j >= want:
		return 0
	var nn := mini(n, 99)
	if j < n:
		if buf.size() <= nn:
			buf.append(buf[nn - 1] if nn > 0 else [0xffff, 0xffff])
		var k := nn - 1
		while k >= j:
			buf[k + 1] = buf[k]
			k -= 1
		buf[j] = [d, idx]
	else:
		buf.append([d, idx])
	return 1


func _on_live_plan(p: Dictionary) -> bool:
	return int(p.get("plan", -1)) >= 0 and construction != null \
		and construction.get_plan(int(p["plan"])) != null


# State 5. The muster: command 3 to the player's own base, then wait for the
# party there (state 6) and resume at 0x12, the own-party spells.
#   0x4cb85e: `0x435730(player, 3, 0, base)`, release `0x4f6440`, dispatch
#   `0x4359b0(player, -1, -1, -1)` to everyone PARKED, un-park `0x418ce0`.
func _attack_muster(player: int, t: Dictionary) -> void:
	var base := _base_cell(player)
	var sel := parked_selection(player)
	if base.x >= 0 and order_party_to.is_valid() and not sel.is_empty():
		for p in sel:
			p["ai_goal"] = base
		order_party_to.call(player, sel, base.x, base.y, "muster")   # `0x004f6020`
	unpark_all(player)
	t["state"] = ATTACK_STATE_MARCH
	t["resume"] = 0x12                     # a 16-bit store of 0x12 to +0x44
	t["timer"] = 0                         # a dword store of 0 to +4


# State 7, `0x004cb8e8` — where the party goes once it is assembled.
#
#   if (word[task+0x0e] == 0xffff)          ; NO WAYPOINT
#       -> 0x004cb948: if the FIRST spell is a ground spell (0x004f5050: id in
#          2..0x11) and op11 names a marker (`byte[task+0x2f] != 0xff`), cast
#          it there first — state 0x15, resume 7. Otherwise the throttle -> 9.
#   else switch (GROUP_OPTION):  3 -> state 0xf, 1 -> state 9, else -> state 8.
func _attack_after_muster(t: Dictionary) -> void:
	var wp: Vector2i = t.get("waypoint", Vector2i(-1, -1))
	if wp.x < 0:
		if _ground_spell(t) != 0 and _marker1_cell(t).x >= 0:
			t["state"] = 0x15
			t["resume"] = ATTACK_STATE_SKIP_MUSTER
			return
		t["state"] = 9
		return
	match int(t.get("group_option", 0)):
		3:
			t["state"] = ATTACK_STATE_ASSAULT
		1:
			t["state"] = 9
		_:
			t["state"] = 8


# State 9, `0x004cba2f` — the plain march, or the grouped assault.
#
#   GROUP_OPTION 0 or 1  -> 0x004cbade, the plain march below
#   otherwise            -> the target must be the enemy SHAMAN for the special
#                           command 0x1c (state 0x11); anything else goes to the
#                           grouped assault, state 0xf.
#
# Both arms re-select the whole party first (`0x004f2460` asks each of the
# player's people "are you mine for this attack"), which this seam does not
# model — it never dropped the selection, because it has none.
func _attack_choose_assault(player: int, t: Dictionary) -> void:
	var opt := int(t.get("group_option", 0))
	var shaman := bool(t.get("target_shaman", false))
	if opt != 0 and opt != 1:
		# 0x004cba42. Not the shaman -> 0x004cbacd.
		if shaman:
			_attack_chase_shaman(player, t)
		else:
			t["state"] = ATTACK_STATE_ASSAULT
		return
	if shaman:
		_attack_chase_shaman(player, t)
		return
	# 0x004cbb58: the waypoint is visited ONCE (`word[task+0x0e] = 0xffff`
	# straight after the order) and then the target itself.
	var wp: Vector2i = t.get("waypoint", Vector2i(-1, -1))
	if wp.x >= 0:
		_attack_move(player, t, wp, "waypoint")
		t["waypoint"] = Vector2i(-1, -1)
	_attack_move(player, t, Vector2i(t.get("target", Vector2i(-1, -1))),
		"march")
	t["timer"] = 0                     # a dword store of 0 to +4 at 0x004cbb85
	t["state"] = 0xa                   # 0x004cbb8c


# Command 0x1c on the enemy shaman (0x004cbab4 / 0x004cbb48): the party
# follows HER rather than a cell. This sim has no follow command, so the party
# is walked to where she stands now and state 0x11 re-aims it every step.
func _attack_chase_shaman(player: int, t: Dictionary) -> void:
	var ref = t.get("target_ref", null)
	if ref is Dictionary and not bool(ref.get("dead", false)):
		t["target"] = Vector2i(int(ref["gx"]), int(ref["gy"]))
	_attack_move(player, t, Vector2i(t.get("target", Vector2i(-1, -1))),
		"chase")
	t["state"] = 0x11


# State 0xf, `0x004cc0d4` -> `0x004ce0a0(player, slot+1, target, tribe, type)`
# (DECODED, read instruction by instruction): the party is parked in person
# state 0xe (`+0x7d` = the old state, `+0x2c = 0xe`, 0x4ce0ee..0x4ce102; with
# `type` set, a vehicle passenger `0x4f3b00` or a `+0xe & 0x10` person is
# skipped) and then FOUR rings are pushed and handed out (`0x435730` push,
# `0x4359b0` dispatch to the parked people of the named subtypes, `0x41b180`
# un-park), each opened by command 3 to the waypoint when `T+0xe != 0xffff`
# and GROUP_OPTION `T+0x2d` is 1 or 3:
#
#   subtypes 2, 3, 6   {0x13, 0x808, target}       attack area, radius 8
#   subtype 5 (spies)  {0x10, tribe, 0} {0x13, 0x808, target}
#   subtype 4          {0x11, 0, target}           preach there
#   subtype 7          {3, 0, target}              the shaman walks
#
# The dispatch retires each person's queue and special slot first, so each
# class's ring replaces whatever it was doing (`_ai_order_ring`).
const ASSAULT_RADIUS := 8              # the argument 0x808 at 0x004ce179 / 0x004ce1df


func _attack_assault(player: int, t: Dictionary) -> void:
	var target: Vector2i = t.get("target", Vector2i(-1, -1))
	var wp: Vector2i = t.get("waypoint", Vector2i(-1, -1))
	if not (wp.x >= 0 and int(t.get("group_option", 0)) in [1, 3]):
		wp = Vector2i(-1, -1)
	if target.x >= 0 and order_ring.is_valid():
		var members := _attack_members(player, t)
		var soldiers: Array = []
		var spies: Array = []
		var preachers: Array = []
		var shamans: Array = []
		for p in members:
			p["ai_goal"] = target
			match int(p.get("subtype", 0)):
				PopPerson.M_PERSON_BRAVE, PopPerson.M_PERSON_WARRIOR, \
						PopPerson.M_PERSON_SUPER_WARRIOR:
					soldiers.append(p)
				PopPerson.M_PERSON_SPY: spies.append(p)
				PopPerson.M_PERSON_RELIGIOUS: preachers.append(p)
				PopPerson.M_PERSON_MEDICINE_MAN: shamans.append(p)
		var area := attack_area_cmd(target, ASSAULT_RADIUS)
		# Commands 3 and 0x11 in a ring store (byte << 8) + 0x80 per axis (the
		# push's arm taken when bit 1 of al is set, oracle ai_attack_area_cmd): a quarter cell in.
		var cc := PersonCommands.command_point(target)
		order_ring.call(player, soldiers, wp, [area])
		order_ring.call(player, spies, wp, [PersonCommands.new_command(
			PersonCommands.CMD_DISGUISE, {"tribe": int(t.get("target_tribe", -1))}), area])
		order_ring.call(player, preachers, wp, [PersonCommands.new_command(
			PersonCommands.CMD_PREACH, {"x": cc.x, "y": cc.y})])
		order_ring.call(player, shamans, wp, [PersonCommands.new_command(
			PersonCommands.CMD_MOVE, {"x": cc.x, "y": cc.y})])
	elif target.x >= 0:
		_attack_move(player, t, target, "assault")
	t["state"] = 0x10                  # 0x004cc101


# The record `0x0043b540` builds, and the assault's ring push of `0x13`: attack
# area at the cell's even half-cell bytes, square radius r on both axes.
static func attack_area_cmd(cell: Vector2i, r: int) -> Dictionary:
	return PersonCommands.new_command(PersonCommands.CMD_ATTACK_AREA, {"flags": 0,
		"hx": (cell.x * 2) & 0xfe, "hy": (cell.y * 2) & 0xfe, "rx": r, "ry": r})


# (player, persons, cell, r) -> int: command 0x13 by `0x0043b540`; and
# (player, persons, waypoint, cmds) -> int: a command ring (`0x004359b0`).
var order_attack_area: Callable = Callable()
var order_ring: Callable = Callable()
const AREA_RADIUS := 4                 # 0x0043b540's record: rx = ry = 4


# 0x0043b540 to one member, with the walk as the fallback when no Main is wired.
func _attack_area_one(player: int, p: Dictionary, cell: Vector2i, why: String) -> void:
	if cell.x < 0:
		return
	if order_attack_area.is_valid():
		p["ai_goal"] = cell
		order_attack_area.call(player, [p], cell, AREA_RADIUS)
		return
	_attack_move_one(player, p, cell, why)


# THE ESCORT RULE, `0x004cb473..0x004cb546` (DECODED, WP06-07), run in the
# prologue of every step once the state word is past 5: walk the player's list
# for the FIRST member of this task (`0x4f2460(p, slot+1)`: `+0xaf == slot+1`)
# in person state 0x17 — being preached to (Preaching.STATE_LISTEN) — and, if
# one is found, walk the list again for the LAST member preacher (sub 4) and
# the LAST member shaman (sub 7); the preacher if any, else the shaman, is
# given command 0x13 (`0x43b540`, attack area) at the listener's cell (the
# half-cell bytes rounded even) and `+0x14 |= 2`. So a party under a sermon
# sends its own preacher, or failing that its shaman, to break it up
# (`_attack_area_one`); `+0x14 & 2` has no reader in this sim.
func _attack_escort(player: int, t: Dictionary) -> void:
	var party = t.get("party", null)
	if not (party is Array) or (party as Array).is_empty() or people == null:
		return
	# The player's list in its own order. A dead person is off the engine's
	# list (+0x881), so he is no row here.
	var rows: Array = []
	var who: Array = []
	for p in people.list:
		if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
			continue
		rows.append([1 if _has_ref(party, p) else 0, int(p.get("state", 0)),
			int(p.get("subtype", 0))])
		who.append(p)
	var pick := escort_pick(rows, int(t.get("state", 0)))
	if int(pick[1]) < 0:
		return
	escorts += 1
	_attack_area_one(player, who[int(pick[1])], _cell_of(who[int(pick[0])]), "escort")


# The rule itself over the list (oracle ai_escort): rows are [member, person
# state, subtype] in list order; returns [listener, escort] row indices, -1
# where none. an unsigned 16-bit compare of +0x42 with 5 (at-or-below) gates it on the task state.
static func escort_pick(rows: Array, task_state: int) -> Array:
	if (task_state & 0xffff) <= 5:
		return [-1, -1]
	var listener := -1
	for i in range(rows.size()):
		if int(rows[i][0]) != 0 and int(rows[i][1]) == STATE_LISTENING:
			listener = i
			break
	if listener < 0:
		return [-1, -1]
	var preacher := -1
	var shaman := -1
	for i in range(rows.size()):
		if int(rows[i][0]) == 0:
			continue
		match int(rows[i][2]):
			PopPerson.M_PERSON_RELIGIOUS: preacher = i
			PopPerson.M_PERSON_MEDICINE_MAN: shaman = i
	return [listener, preacher if preacher >= 0 else shaman]


var escorts := 0
const STATE_LISTENING := 0x17           # Preaching.STATE_LISTEN, being preached to


func _attack_move(player: int, t: Dictionary, cell: Vector2i, why: String) -> void:
	if cell.x < 0 or order_party_to.is_null():
		return
	var members := _attack_members(player, t)
	for p in members:
		p["ai_goal"] = cell
	order_party_to.call(player, members, cell.x, cell.y, why)


func _attack_move_one(player: int, p: Dictionary, cell: Vector2i, why: String) -> void:
	if cell.x < 0 or order_party_to.is_null():
		return
	# Already sent there: walking it, or the walk has ended — arrived, or
	# given up short (the engine's person state 0x21, which `0x004f39f0`
	# resets and the fight's flag-8 test never re-sends). Re-issuing the same
	# goal would only re-plan the same route, every step.
	var prev = p.get("ai_goal", null)
	if prev is Vector2i and prev == cell:
		return
	p["ai_goal"] = cell
	order_party_to.call(player, [p], cell.x, cell.y, why)


# =============================================================================
# THE MARCH, THE FIGHT AND THE SHAMAN'S SPELLS — states 6, 0xa..0x15
# =============================================================================
#
# Decoded 2026-10-03 from the executor `0x004cb400` and the five workers it
# hands whole states to: `0x004d14f0` (6, wait for the party), `0x004ce0a0`
# (0xf), `0x004ce2c0` (0x10, the fight), `0x004d1910` (0x13, huddle for a
# party spell) and `0x004d1bb0` (0xd, cast it). The spell side runs through
# five small helpers, all read:
#
#   0x004f4f60  the next castable spell of the three: skips 0, 6 (Invisibility)
#               and 0x13 (Shield) — those are the party's own, cast in 0xd —
#               and, when the tribe is in one-off-charge mode, any it holds no
#               charge of
#   0x004f5020  the first Invisibility or Shield among the three
#   0x004f5050  the FIRST spell only, if it is a ground spell (id 2..0x11)
#   0x004f4ff0  zero the slot holding that spell — EVERY SPELL IS CAST ONCE:
#               the three operands are a list of shots, not a repertoire, which
#               is why scripts write `INT_SHIELD INT_SHIELD INT_TORNADO`
#   0x004f4680  per-spell AIM (table 0x004f4cf4, spells 1..0x13), below
#
# and three gates that every cast passes: the price (`0x004c29a0 != 3`, i.e.
# no one-off charge, and the spell table's cost above the player's mana — then
# the spell is DROPPED, not deferred), `0x004c2d80` (the shaman can cast: not
# already casting or dying, and the computer player's cooldown `player+0x5bd`
# — set from SPELL_DELAY by every cast and counted down one a turn at
# `0x004615fb` — is zero), and RANGE (`0x004f3040`: distance² in cells within
# `(SP_W_RANGE/512)² + 2`, the range through `0x004c2e00` -> FUN_004c2e30, so
# the ALT_BAND_n_SPELL_INCR altitude scale at `0x005aa538` applies: 256 in the
# COMPILED table, 204..384 (80%..150%) after constant.dat; Main's
# cast_in_range uses SpellRange for it). A cast goes through `0x004f4de0`, the primitive every AI job
# shares (Main's `_ai_cast`).
#
# * "Idle" — the engine sends a party member at the enemy when its state's
#   flag byte has bit 8 (`0x5a6f79[state*5] & 8`; states 1, 0xd, 0x11, 0x12,
#   0x13, 0x15, 0x1e). `_member_idle` reads that flag off the member's engine
#   state (Census.engine_state), see there.
# * "Fighting" — the engine's `state 0x19 / 0x1d or +0xe & 8`; here, an open
#   Combat fight (which is all three).
#
# THE ORDERS (DECODED): the assault (0x004ce0a0) hands each class its ring —
# 0x13 radius 8 to braves, warriors and firewarriors, 0x10 then 0x13 to spies,
# 0x11 to preachers, 3 to the shaman (`_attack_assault`); the fight's soldier
# arm 0x004ce392 and firewarrior arm 0x004ce7fd give an idle member 0x13 radius
# 4 (`0x0043b540`) at the first enemy person in sight (the firewarrior takes a
# preacher first), else at the first building's front point; the preacher arm
# 0x004ce43d gives 0x11 (D1, `_attack_preacher_turn`), the spy arm 0x004ce5f7
# sabotages (`_attack_spy_turn`), and the hunt (state 0x11) gives 0x1c.
# Command 0x13 runs as FUN_0051a2a0's sub-states (sim/AttackStates.gd, a queued
# machine).
# WHAT IS APPROXIMATED, named:
# * The prologue's escort rule (a member in person state 0x17, being preached
#   to, pulls the party's preacher, or else its shaman, to it — 0x004cb4bc) is
#   `_attack_escort`.
# * Kill credit (`0x004f3190`, the damage that op4 budgets) comes from the
#   melee exchange (0x4a3a8a/0x4a3aab) and the firewarrior fireball's landing
#   (0x00514579, sim/FireWarriors.gd `_land`) — that calling site is the fireball,
#   FUN_00514410, not a spell.
# * Boat and balloon attacks (`task+0x26 != 0`) are a different executor,
#   `0x004cceb0`: AIVehicleTasks.tick_vehicle_attack (docs/engine/decodes/
#   ai_vehicles.md 3).

const ATTACK_TIMEOUT := 0x708          # 1800 turns, a dword compare of +4 with 0x708
const ATTACK_FIGHT_TIMEOUT := 0x709    # a fighting member forces the timeout
const ATTACK_SCAN_MAX := 10            # the argument 0xa to 0x004f5950
const ATTACK_SCAN_RINGS := 7           # the argument 7 — 224 spiral cells
const ATTACK_WANDER_MAX := 0x20        # a byte compare of +0x2e with 0x20
const ATTACK_WANDER_SPAN := 0x20       # (al & 0x3f) - 0x20: -32..31 BYTES
const ATTACK_SHAMAN_NEAR := 2          # 0x004f2fc0(.., 5): 5 bytes = 2.5 cells
const ATTACK_MARKER_DELAY := 0x20      # a byte store of 0x20 to +0x2e (0x004cca35)
const ATTR_FIGHT_STOP_DISTANCE := 39   # 0x00960811; 0 means 20 (0x004cbbfa)
const ATTR_SPELL_DELAY := 43           # set into `player+0x5bd` by 0x004f4de0
const ATTACK_FIGHT_STOP_DEFAULT := 20
# `0x005a707e[subtype*50]`: what killing one of each is worth to an attack's
# damage tally (0x004f3190). Wild men and angels count nothing.
const ATTACK_KILL_VALUE := [0, 0, 1, 2, 2, 2, 3, 5, 0]
# What the executor writes into SET_ATTACK_VARIABLE's variable (0x0048c650).
const ATTACK_VAR_ARRIVED := 7          # 0x004cbe64: everyone stood still
const ATTACK_VAR_DONE := 5             # 0x004cca91: freed with no verdict
const ATTACK_VAR_NO_MEMBERS := 4       # 0x004cb824: the gather found nobody
const ATTACK_VAR_NO_PARTY := 0x33      # the party is gone
const ATTACK_VAR_HOME := 0x34          # turned for home

# The wander step (0x004cc1bb..0x004cc232): two draws off the shared stream,
# each `(r & 0x3f) - 0x20` ADDED AS A BYTE to the original target's half-cell
# x / y byte (+0x1a), stored as the new target +0x10. A half-cell byte is
# cell*2, so the new cell is `orig + ((d) >> 1)` — an arithmetic shift, FLOOR:
# a draw of -1 moves one cell west, not zero — and the byte add wraps the torus.
static func wander_target(o: Vector2i, r1: int, r2: int) -> Vector2i:
	var dx := (r1 & (2 * ATTACK_WANDER_SPAN - 1)) - ATTACK_WANDER_SPAN
	var dy := (r2 & (2 * ATTACK_WANDER_SPAN - 1)) - ATTACK_WANDER_SPAN
	return Vector2i((((o.x * 2 + dx) & 0xff) >> 1), (((o.y * 2 + dy) & 0xff) >> 1))


# The VM's spell ids (AIScript.INTERNAL_CONST) by this sim's spell names. The
# four this sim has no spell for answer -1 from `spell_cost`, and a shot of one
# is dropped like a shot the tribe cannot afford.
const AI_SPELL_NAMES := {
	1: "burn", 2: "blast", 3: "lightning", 4: "tornado", 5: "swarm",
	6: "invis", 7: "hypno", 8: "firestorm", 9: "ghost", 10: "erode",
	11: "swamp", 12: "landbridge", 13: "aod", 14: "quake", 15: "flatten",
	16: "volcano", 17: "convert", 18: "armageddon", 19: "shield",
	20: "bloodlust", 21: "teleport",
}
const AI_SPELL_INVIS := 6
const AI_SPELL_SHIELD := 19

# Filled by Main: what a spell costs and how far it reaches, from the SAME
# constant.dat rows the player's own casts read.
var spell_cost: Callable = Callable()     # (name) -> int, -1 = no such spell
var spell_range: Callable = Callable()    # (name) -> int, engine units
# (shaman, cell, base) -> bool: FUN_004c24f0's own range test — the base
# scaled by the caster's altitude band, measured in world units from her exact
# position (Main._in_cast_range, sim/SpellRange.gd). When set it replaces the
# cell-squared approximation below.
var cast_in_range: Callable = Callable()
# Filled by Main: `0x0048c650` / `0x0048c680`, the script's user variables.
var user_var_write: Callable = Callable() # (player, index, value)
var user_var_read: Callable = Callable()  # (player, index) -> int
# `player + 0x5bd`, the computer player's casting cooldown, in turns.
var spell_cooldown: Dictionary = {}
# What the shamans did, for the census and the log.
var attack_casts: Dictionary = {}         # spell name -> casts


func _spell_operand(arg) -> int:
	if not (arg is Dictionary):
		return 0
	var v := int(arg.get("value", 0))
	return v if v > 0 and v <= 21 else 0


func _write_attack_var(player: int, index: int, value: int) -> void:
	if index >= 0 and user_var_write.is_valid():
		user_var_write.call(player, index, value)


func _read_attack_var(player: int, index: int) -> int:
	if index >= 0 and user_var_read.is_valid():
		return int(user_var_read.call(player, index))
	return 0


# `0x004f2460(person, slot+1)` over the player's people: still ours and still
# alive. A member converted, hypnotised away or killed simply stops answering.
func _attack_members(player: int, t: Dictionary) -> Array:
	var out: Array = []
	# A boat attack's reserved drivers (`P[+0x7f] & 1`) are skipped by its
	# assault (0x4ce0dc) and handled apart by the fight monitor (0x4ce347):
	# they stay with their boats (docs/engine/decodes/ai_vehicles.md 3.2).
	var skip_rsv := int(t.get("by_vehicle", 0)) != 0
	for p in t.get("party", []):
		if p is Dictionary and not bool(p.get("dead", false)) \
				and int(p.get("owner", -1)) == player \
				and not (skip_rsv and bool(p.get(AIVehicleTasks.RESERVED_DRIVER, false))):
			out.append(p)
	return out


# The attack executor's "idle" test is the person-state table's flag 8
# (`0x5a6f79[5*state] & 8`): states 1, 0xd, 0x11, 0x12, 0x13, 0x15 (indoors)
# and 0x1e. It reads the member's ENGINE state (Census.engine_state: the stand
# record's 1 / 0x11 / 0x13, indoors 0x15), so a man under conversion (0x17),
# in can't-get-there (0x21), stunned or thrown is NOT idle, as in the engine.
# Two cases have no engine state of their own: a fight (state 0x19, never
# flag 8) and a member at work on an enemy building (sim/BuildingAttack.gd, a
# command of his own, state 10). And our state 10 with no command, no walk
# and no stand record yet is the executor's no-command tail, which the engine
# leaves at once for the standing search's state 1 (Idle: sub -1).
func _member_idle(p: Dictionary) -> bool:
	if int(p.get("fight", 0)) != 0 or p.has("batk"):
		return false
	var s := PopCensus.engine_state(p)
	if s == PopPerson.STATE_IDLE:
		if bool(p.get("ordered", false)) or bool(p.get("route_pending", false)) \
				or PersonCommands.has_command(p):
			return false
		s = 1
	return s >= 0 and s < PopPerson.STATE_FLAGS.size() \
		and (int(PopPerson.STATE_FLAGS[s]) & PopPerson.STATEFLAG_AVAILABLE) != 0


# "Fighting": state 0x19 / 0x1d or `+0xe & 8` (the duel / melee link). Ours is
# one open Combat fight, which is all three.
func _member_fighting(p: Dictionary) -> bool:
	return int(p.get("fight", 0)) != 0


# --- The state-6 wait's "still" test, `0x004d14f0` 0x4d187x..0x4d18b0 ---------
#
# docs/engine/decodes/attack_states.md section 3. Per member (the order is the
# routine's own):
#     if P.state is not a "lost walk" (0x4f39f0, dropped before the wait runs,
#        `_drop_lost_members`):
#         still = flags(P.state) & 8       ; byte 0x5a6f79 + 5*state: the idle
#                 or P.state in (0x19, 0x1d) ;   family 1 0xd 0x11 0x12 0x13,
#                 or preaching (0x4df0e0)  ;     0x15 indoors, 0x1e
#     if word [P+0x5f] != 0: still = false
# `[P+0x5f]` is the person's WALKING SPEED (people.md, group_walk.md section 3:
# `pace`; idle_movement.md section 1.1: rolled on entering 1/17/19 and zeroed
# only on arrival at the slot, 0x4d2f81), NOT "a command queued" as the first
# reading of the routine had it: a queued command shows through the state
# (10 = the executor, flag 4) and the speed. Fixed 2026-11-01.
#
# Our people never leave state 10; the engine's idle states live in the stand
# record (Census.engine_state) and its +0x5f in `stand.speed` (-1 while the
# walk to the slot or the wait for one goes on, 0 once he has settled).
const MUSTER_FIGHT_STATES := [0x19, 0x1d]


# The engine's verdict on one member from the four inputs it reads.
static func muster_still(state: int, fighting: bool, preaching: bool, speed: int) -> bool:
	var flag8 := state >= 0 and state < PopPerson.STATE_FLAGS.size() \
		and (int(PopPerson.STATE_FLAGS[state]) & PopPerson.STATEFLAG_AVAILABLE) != 0
	if not (flag8 or fighting or MUSTER_FIGHT_STATES.has(state) or preaching):
		return false
	return speed == 0


# (engine state, +0x5f != 0 ? 1 : 0) of one of OUR people.
func muster_view(p: Dictionary) -> Vector2i:
	var moving := bool(p.get("ordered", false)) or bool(p.get("route_pending", false))
	if int(p.get("fight", 0)) != 0:
		return Vector2i(0x19, 1 if moving else 0)
	if p.has("batk"):
		return Vector2i(int(p.get("state", 0x0a)), 1)      # a command of his own
	var s: int = PopCensus.engine_state(p)
	var speed := 1 if moving else 0
	var st = p.get("stand", null)
	if st is Dictionary:
		speed = 0 if int((st as Dictionary).get("speed", -1)) == 0 and not moving else 1
	elif int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN \
			and s == PopPerson.STATE_IDLE and not moving \
			and int(p.get("held", 0)) == 0 and not PersonCommands.has_command(p):
		# FUN_004d6f90: the one type with type[+0x2d] & 4 never takes a slot;
		# she stays in state 0x11 at speed 0 (Idle.eligible, idle_movement.md 1.1).
		s = 0x11
	return Vector2i(s, speed)


func _member_muster_still(p: Dictionary) -> bool:
	var v := muster_view(p)
	return muster_still(v.x, int(p.get("fight", 0)) != 0, _engine_preaching(p), v.y)


func _cell_of(p: Dictionary) -> Vector2i:
	return Vector2i(int(p["gx"]), int(p["gy"]))


# `0x0049c720`: squared distance in CELLS (`(dx_bytes >> 1)²`), toroidal.
static func cell_dist2(a: Vector2i, b: Vector2i) -> int:
	var dx: int = absi(PopWorld.wrap_delta(a.x, b.x))
	var dy: int = absi(PopWorld.wrap_delta(a.y, b.y))
	return dx * dx + dy * dy


# The 0x004615fb countdown. Called once per player per game turn.
func tick_cooldown(player: int) -> void:
	var c := int(spell_cooldown.get(player, 0))
	if c > 0:
		spell_cooldown[player] = c - 1


# `0x004c2d80` for a computer player: the shaman exists, is not mid-cast or
# dying, and the cooldown has run out.
func _shaman_can_cast(player: int, sh: Dictionary) -> bool:
	if sh.is_empty() or bool(sh.get("dead", false)):
		return false
	var st := int(sh.get("state", 0))
	if st == PopPerson.STATE_CAST or st == PopPerson.STATE_DEATH:
		return false
	return int(spell_cooldown.get(player, 0)) == 0


func _spell_cost_of(id: int) -> int:
	if not AI_SPELL_NAMES.has(id) or not spell_cost.is_valid():
		return -1
	return int(spell_cost.call(AI_SPELL_NAMES[id]))


# The price gate every arm repeats: no one-off charge (this campaign ships
# none) and cost above the pool -> drop the shot. A spell this sim cannot cast
# at all is dropped the same way.
func _spell_affordable(player: int, id: int) -> bool:
	var cost := _spell_cost_of(id)
	if cost < 0:
		return false
	if not mana_of.is_valid():
		return false
	return float(mana_of.call(player)) * float(_max_mana()) >= float(cost)


# `0x004f3040`: in range when dist² <= range² + 2, range = SP_W_RANGE / 512.
func _spell_in_range(sh: Dictionary, at: Vector2i, id: int) -> bool:
	if not AI_SPELL_NAMES.has(id) or not spell_range.is_valid():
		return false
	if cast_in_range.is_valid():
		return bool(cast_in_range.call(sh, at, int(spell_range.call(AI_SPELL_NAMES[id]))))
	var r: int = int(spell_range.call(AI_SPELL_NAMES[id])) / 512
	return cell_dist2(_cell_of(sh), at) <= r * r + 2


# `0x004f4f60` — the next of the three that is an offensive shot.
func _next_spell(t: Dictionary, player := -1) -> int:
	for id in t.get("spells", []):
		if int(id) != 0 and int(id) != AI_SPELL_INVIS and int(id) != AI_SPELL_SHIELD:
			# `0x004f4f60` also skips an operand whose bucket is full (the
			# gate 0x004f2100's test), when the player's bucket usage is on.
			if player >= 0 and not may_cast_spell(player, int(id)):
				continue
			return int(id)
	return 0


# `0x004f5020` — the first Invisibility or Shield.
func _own_party_spell(t: Dictionary) -> int:
	for id in t.get("spells", []):
		if int(id) == AI_SPELL_INVIS or int(id) == AI_SPELL_SHIELD:
			return int(id)
	return 0


# `0x004f5050` — the FIRST operand only, if it is a ground spell.
func _ground_spell(t: Dictionary) -> int:
	var sp: Array = t.get("spells", [])
	if sp.is_empty():
		return 0
	var id := int(sp[0])
	return id if id >= 2 and id <= 0x11 else 0


# `0x004f4ff0` — zero the first slot holding that spell.
func _drop_spell(t: Dictionary, id: int) -> void:
	var sp: Array = t.get("spells", [])
	for i in range(sp.size()):
		if int(sp[i]) == id:
			sp[i] = 0
			return


func _marker1_cell(t: Dictionary) -> Vector2i:
	var m := int(t.get("marker1", -1))
	if m < 0 or m >= markers.size():
		return Vector2i(-1, -1)
	return markers[m]


# Cast through the shared primitive and bank the shot. Returns whether the
# world accepted it.
func _attack_cast(player: int, t: Dictionary, id: int, at: Vector2i) -> bool:
	var name: String = AI_SPELL_NAMES.get(id, "")
	var ok := false
	if cast_spell.is_valid() and name != "":
		ok = bool(cast_spell.call(player, name, at.x, at.y))
	if ok:
		spell_cooldown[player] = attrib_of(player, ATTR_SPELL_DELAY)
		attack_casts[name] = int(attack_casts.get(name, 0)) + 1
	if log_commands:
		print("AI_ATTACK_CAST p=%d %s at (%d,%d) ok=%s" % [player, name,
			at.x, at.y, str(ok)])
	return ok


# --- WHO IS AN ENEMY, `0x004f5950`'s filter ---------------------------------
#
# A person counts when it is not ours or an ally's (`0x9608b6[me] & 1<<owner`,
# sim/Alliances.gd), is owned at all (owner 0xff skipped), is not a wild man or
# an angel, not dying, and not invisible to us (0x004de7b0). A building counts
# when it is neither ours nor an ally's.
func _enemy_person(player: int, p: Dictionary) -> bool:
	var o := int(p.get("owner", -1))
	if o < 0 or o == player or o >= 4 or bool(p.get("dead", false)):
		return false
	if Alliances.allied(player, o):
		return false
	var st := int(p.get("subtype", 0))
	if st == PopPerson.M_PERSON_WILD or st == PopPerson.M_PERSON_ANGEL:
		return false
	if int(p.get("state", 0)) == PopPerson.STATE_DEATH:
		return false
	if int(p.get("invisible_turns", 0)) > 0:
		return false
	# 0x004f5950: a spy passing for OUR tribe is not an enemy to it (spy.md 3);
	# the aim-cell score (0x004f45c0) therefore counts him -1 like any other
	# owned non-enemy.
	if PopSpy.appears(p, player):
		return false
	return true


func _enemy_building(player: int, b: Dictionary) -> bool:
	var o := int(b.get("owner", -1))
	return o >= 0 and o < 4 and o != player and not Alliances.allied(player, o)


# `0x004f5950(player, pos, buildings, persons, 10, 7)`: up to ten enemy
# buildings and ten enemy persons, nearest first — the centre cell, then the
# spiral `0x0049c890` (oracle ai_enemy_scan, `enemy_scan_core`). A person being
# PREACHED TO (state 0x17) is not an enemy here (`0x4f59da`): once an attack's
# preachers hold every enemy round the target in their sermon, the scan sees
# nothing, the fight wanders, and after 0x20 wanders the party goes home.
# `_enemy_person` is shared with 0x004f4030 / 0x004f45c0, which do not make
# the 0x17 test, so it is applied here. The walk reads each cell's THING LIST
# (a sign-extended word load from [cell*4 + 0x8a03ea], cell +6, at 0x4f5b11; type 1 a
# person, 2 a building), and a building is linked into one list only, its
# seat's (FUN_00403d50 -> FUN_004ee580; Buildings.thing_cell) — the
# footprint stamp is the cell's separate building-index word, which this walk
# never reads. So a building is met on its seat cell alone.
func _enemy_scan(player: int, at: Vector2i) -> Dictionary:
	var bcells := building_seat_cells()
	var r: Array = enemy_scan_core(at, ATTACK_SCAN_MAX, ATTACK_SCAN_RINGS,
		func(c: Vector2i) -> Array:
			var rows: Array = []
			if people != null:
				for p in people.at_cell(c.x, c.y):
					rows.append([1, _enemy_person(player, p)
						and scan_state_ok(int(p.get("state", 0))), p])
			if bcells.has(c):
				var b: Dictionary = bcells[c]
				rows.append([2, _enemy_building(player, b), b])
			return rows)
	return {"buildings": r[0], "persons": r[1]}


# The walk itself: `rows_at(cell)` lists the cell's things in list order as
# [type, counts, ref]. Cells: the centre, then spiral entries 0 .. 4r(r+1) - 2
# (the value 4*ring - 1 formed at 0x4f5ac4 with a signed less-than loop test — 223 for ring 7, one short
# of the ring's 224). Up to `maxn` of each kind; a ref already listed is not
# listed again (a building met on a second footprint cell); the walk stops
# once both lists are full (0x4f5c45..0x4f5c57).
static func enemy_scan_core(at: Vector2i, maxn: int, rings: int, rows_at: Callable) -> Array:
	var bl: Array = []
	var pl: Array = []
	var n := scan_spiral_cells(rings)
	for i in range(-1, n):
		var c := at
		if i >= 0:
			var o := spiral_off(i)
			c = Vector2i(PopWorld.wrapc(at.x + o.x), PopWorld.wrapc(at.y + o.y))
		for row in rows_at.call(c):
			if not bool(row[1]):
				continue
			var lst: Array = pl if int(row[0]) == 1 else (bl if int(row[0]) == 2 else [])
			if lst.size() < maxn and not _has_ref_any(lst, row[2]):
				lst.append(row[2])
		if bl.size() >= maxn and pl.size() >= maxn:
			break
	return [bl, pl]


# a byte compare of +0x2c with 0x17, equal skips (0x4f59da): the scan's one person test
# beyond `_enemy_person`'s.
static func scan_state_ok(state: int) -> bool:
	return state != STATE_LISTENING


static func scan_spiral_cells(rings: int) -> int:
	return 4 * rings * (rings + 1) - 1


static func _has_ref_any(arr: Array, v) -> bool:
	for x in arr:
		if typeof(x) == typeof(v) and is_same(x, v):
			return true
	return false


func _has_ref(arr: Array, d: Dictionary) -> bool:
	for x in arr:
		if is_same(x, d):
			return true
	return false


# cell -> building, from the footprints (the engine's `cell[+1] & 2`). Built
# once per turn: nothing the AI does mid-turn moves a building.
var _bcells_cache := {}
var _bcells_turn := -1
var _turn_serial := 0


# Seat cell -> building: the cells whose thing list holds a building.
func building_seat_cells() -> Dictionary:
	var out := {}
	if buildings == null:
		return out
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		# (A stand-in Buildings with no SHAPES: the seat is the anchor.)
		var seat: Vector2i = buildings.thing_cell(b) if buildings.has_method("thing_cell") \
			else Vector2i(int(b["gx"]), int(b["gy"]))
		out[seat] = b
	return out


func _building_cells() -> Dictionary:
	if _bcells_turn == _turn_serial:
		return _bcells_cache
	var out := {}
	_bcells_cache = out
	_bcells_turn = _turn_serial
	if buildings == null:
		return out
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		for c in b.get("cells", []):
			out[c] = b
	return out


# The person tally `0x004f4680` scores a cell with: +1 per enemy person, -1 per
# any other owned person standing there (ours included), owner 0xff ignored.
func _cell_score(player: int, c: Vector2i) -> int:
	var n := 0
	if people == null:
		return 0
	for p in people.at_cell(c.x, c.y):
		var o := int(p.get("owner", -1))
		if o < 0 or o >= 4:
			continue
		n += 1 if _enemy_person(player, p) else -1
	return n


# --- `0x004f4680(player, spell, pos, &out, target)` — WHERE TO AIM ----------
#
# Table `0x004f4cf4`, by spell:
#   Burn, Swarm, Invisibility, Erosion, Land Bridge, Earthquake, Flatten,
#   Volcano, Shield            -> the position as given
#   Blast, Hypnotism           -> the best-scoring cell of the position and the
#                                 48 around it (rings 1..3); none above 0 -> no
#   Lightning, Tornado,        -> the enemy shaman if that is the target; else
#   Firestorm                     the first cell, centre then 224 spiral cells,
#                                 holding a FINISHED enemy building or more
#                                 than five net enemy people
#   Ghost Army, Swamp, Angel   -> the position, unless a building stands on it:
#                                 then the first of the 24 cells round it that
#                                 has none; all 24 built on -> no
#   Convert, Armageddon        -> never (the attack does not cast them)
func spell_aim(player: int, id: int, at: Vector2i, target_is_shaman := false) -> Vector2i:
	var none := Vector2i(-1, -1)
	match id:
		1, 5, 6, 10, 12, 14, 15, 16, 19:
			return at
		2, 7:
			var best := _cell_score(player, at)
			var pick := at
			for i in range(48):
				var o := spiral_off(i)
				var c := Vector2i(PopWorld.wrapc(at.x + o.x), PopWorld.wrapc(at.y + o.y))
				var sc := _cell_score(player, c)
				if sc > best:
					best = sc
					pick = c
			return pick if best > 0 else none
		3, 4, 8:
			if target_is_shaman:
				return at
			var bcells := _building_cells()
			for i in range(-1, 0xe0):
				var c := at
				if i >= 0:
					var o := spiral_off(i)
					c = Vector2i(PopWorld.wrapc(at.x + o.x), PopWorld.wrapc(at.y + o.y))
				if bcells.has(c):
					var b: Dictionary = bcells[c]
					if _enemy_building(player, b) \
							and int(b.get("state", 0)) == Buildings_STATE_NORMAL:
						return c
				if _cell_score(player, c) > 5:
					return c
			return none
		9, 11, 13:
			var bcells2 := _building_cells()
			if not bcells2.has(at):
				return at
			for i in range(24):
				var o := spiral_off(i)
				var c := Vector2i(PopWorld.wrapc(at.x + o.x), PopWorld.wrapc(at.y + o.y))
				if not bcells2.has(c):
					return c
			return none
	return none
const Buildings_STATE_NORMAL := 2


# The shaman's turn — the block three states share, with three differences:
#
#   mode    where              step gate  aim out of her reach   out of shots
#   march   0x004d15e9 (6)     every 4th  cast anyway            all 3 spent
#   fight   0x004ce946 (0x10)  every 4th  re-aim the attack     no offensive
#   hunt    0x004cc553 (0x11)  every 8th  cast anyway            no offensive
#
# Each: take the next offensive shot; unaffordable -> drop it; with the
# cooldown run out, measure range from where the fight is (march/fight: her
# own cell if she is fighting, else the attack's target; hunt: the hunted
# shaman), aim (`0x004f4680`), cast, drop. Out of shots she walks home.
func _shaman_turn(player: int, t: Dictionary, sh: Dictionary, mode: String) -> bool:
	if not attack_trace:
		return _shaman_turn_core(player, t, sh, mode)
	_shot_why = ""
	var spells_before := str(t.get("spells", []))
	var target_before := str(t.get("target", "-"))
	var r := _shaman_turn_core(player, t, sh, mode)
	var mana := -1.0
	if mana_of.is_valid():
		mana = float(mana_of.call(player)) * float(_max_mana())
	print("ATTACK_SHOT turn=%d p=%d mode=%s steps=%d sh=st%d@(%d,%d)%s%s spells=%s target=%s mana=%d cool=%d cancast=%s -> %s cast=%s target'=%s" % [
		_trace_turn, player, mode, int(t.get("steps", 0)), int(sh.get("state", 0)),
		int(sh.get("gx", -1)), int(sh.get("gy", -1)),
		" ord" if bool(sh.get("ordered", false)) else "",
		" fight" if _member_fighting(sh) else "",
		spells_before, target_before, int(mana), int(spell_cooldown.get(player, 0)),
		str(_shaman_can_cast(player, sh)), _shot_why, str(r), str(t.get("target", "-"))])
	return r


# --attack-trace: why the last _shaman_turn_core stopped (one word + numbers).
var _shot_why := ""


# --attack-trace: every building whose anchor or footprint lies within ring 7
# of `at` (the aim's search box), as id:owner/state@anchor[cells], plus the
# best net enemy-person count of any one cell there — what spell_aim saw.
func _trace_buildings_near(player: int, at: Vector2i) -> String:
	var out := []
	if buildings != null:
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			var a := Vector2i(int(b.get("gx", -99)), int(b.get("gy", -99)))
			var near := maxi(absi(PopWorld.wrap_delta(a.x, at.x)),
				absi(PopWorld.wrap_delta(a.y, at.y))) <= 7
			var cells: Array = b.get("cells", [])
			for c in cells:
				if c is Vector2i and maxi(absi(PopWorld.wrap_delta(c.x, at.x)),
						absi(PopWorld.wrap_delta(c.y, at.y))) <= 7:
					near = true
			if near:
				out.append("%s:o%d/s%d@(%d,%d)[%d cells]" % [str(id), int(b.get("owner", -1)),
					int(b.get("state", -1)), a.x, a.y, cells.size()])
	var best := -99
	for i in range(-1, 0xe0):
		var c := at
		if i >= 0:
			var o := spiral_off(i)
			c = Vector2i(PopWorld.wrapc(at.x + o.x), PopWorld.wrapc(at.y + o.y))
		best = maxi(best, _cell_score(player, c))
	return "[%s] best_cell=%d" % [", ".join(out), best]


func _shaman_turn_core(player: int, t: Dictionary, sh: Dictionary, mode: String) -> bool:
	var id := _next_spell(t, player)
	if id == 0:
		var spent := true
		if mode == "march":
			for x in t.get("spells", []):
				if int(x) != 0:
					spent = false
		if spent:
			if mode != "march":
				_leave_party(player, t, sh)       # claim 0 (0x4f2440(S, 0))
			_attack_move_one(player, sh, _base_cell(player), "shaman-home")
		_shot_why = "no-offensive spent=%s" % str(spent)
		return false
	if not _spell_affordable(player, id):
		_drop_spell(t, id)
		_shot_why = "unaffordable id=%d" % id
		return false
	var mask := 7 if mode == "hunt" else 3
	if not _shaman_can_cast(player, sh) or (int(t.get("steps", 0)) & mask) != 0:
		_shot_why = "gate cancast=%s steps&mask=%d" % [str(_shaman_can_cast(player, sh)), int(t.get("steps", 0)) & mask]
		return false
	var from := Vector2i(t["target"])
	if mode != "hunt" and _member_fighting(sh):
		from = _cell_of(sh)
	if not _spell_in_range(sh, from, id):
		_shot_why = "out-of-range id=%d from=%s d2=%d" % [id, str(from), cell_dist2(_cell_of(sh), from)]
		return false
	if not may_cast_spell(player, id):             # the bucket gate 0x004f2100
		_shot_why = "bucket-full id=%d" % id
		return false
	# The aim's thing argument: the HUNTED shaman in the hunt, 0 in the fight
	# and the march (0x4cc616 vs 0x4cea18; attack_states.md section 8).
	var aim := spell_aim(player, id, from, mode == "hunt")
	if aim.x < 0:
		_shot_why = "no-aim id=%d from=%s shaman_target=%s near=%s" % [id, str(from),
			str(t.get("target_shaman", false)), _trace_buildings_near(player, from)]
		return false
	if mode == "fight" and not _spell_in_range(sh, aim, id):
		t["target"] = aim                # 0x004cea63: aim further, cast later
		_shot_why = "aim-out-of-range id=%d aim=%s" % [id, str(aim)]
		return false
	var ok := _attack_cast(player, t, id, aim)
	_shot_why = "cast id=%d aim=%s ok=%s" % [id, str(aim), str(ok)]
	_drop_spell(t, id)
	return true


# --- State 6, `0x004d14f0(player, task, slot, .., none_state, cast)` ---------
#
# WAIT FOR THE PARTY. The timer counts turns (it gains the number of busy
# slots each step, which is how often this slot comes round). A member in a
# fight forces it past the limit. The shaman casts on the way — but only when
# op11 names a marker (a byte compare of +0x2f with 0xff). Everyone standing still,
# or 1800 turns, resumes; nobody left writes 0x33 and ends the attack.
func _attack_wait(player: int, t: Dictionary, none_state: int, cast: bool) -> void:
	t["timer"] = int(t.get("timer", 0)) + _busy_slots(player)
	var members := _attack_members(player, t)
	if members.is_empty():
		_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_NO_PARTY)
		t["state"] = none_state
		return
	var all_still := true
	for p in members:
		if _member_fighting(p):
			t["timer"] = ATTACK_FIGHT_TIMEOUT
		if cast and int(t.get("marker1", -1)) >= 0 \
				and int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN:
			_shaman_turn(player, t, p, "march")
		if not _member_muster_still(p):
			all_still = false
	if all_still or int(t["timer"]) > ATTACK_TIMEOUT:
		t["state"] = int(t.get("resume", ATTACK_STATE_DONE))


func _busy_slots(player: int) -> int:
	var n := 0
	for s in tasks.get(player, []):
		if s != null:
			n += 1
	return n


# --- State 0xa, `0x004cbbc4` — THE MARCH TO THE TARGET -----------------------
#
# Every fourth step the first member looks round (`0x004f5950` + `0x004f2e40`:
# an enemy of the target's subtype in sight re-aims the attack at it). A member
# that starts a fight sends the party straight into the assault (0xf). When a
# member comes within FIGHT_STOP_DISTANCE of the target, the party halts there
# (`+0x12`) to regroup -> 0xb. Everyone standing still with nobody near writes
# 7 and gives up; 1800 turns also regroups.
func _attack_march_watch(player: int, t: Dictionary) -> void:
	t["timer"] = int(t.get("timer", 0)) + _busy_slots(player)
	var r := attrib_of(player, ATTR_FIGHT_STOP_DISTANCE)
	if r == 0:
		r = ATTACK_FIGHT_STOP_DEFAULT
	var r2 := r * r
	var members := _attack_members(player, t)
	if members.is_empty():
		_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_NO_PARTY)
		t["state"] = ATTACK_STATE_DONE
		return
	var first := true
	var all_still := true
	var any_still := false
	var near := false
	for p in members:
		if first and (int(t["steps"]) & 3) == 0:
			_retarget_from_scan(player, t, _enemy_scan(player, _cell_of(p)))
		first = false
		if _member_fighting(p):
			t["state"] = ATTACK_STATE_ASSAULT            # 0x004cbf8e
			return
		var close := cell_dist2(Vector2i(t["target"]), _cell_of(p)) <= r2
		# 0x004f39f0: a member whose walk has given up (person state 0x21)
		# is reset where it stands and counts as stuck. Here: standing still
		# short of the target.
		if _member_idle(p) and not close:
			any_still = true
			continue
		all_still = false
		if close:
			t["regroup"] = _cell_of(p)                   # `[ebx+0x12]`
			near = true
			break
	if near:
		for q in members:
			# 0x004cbeb4..: everyone stops where they stand (state 0x13).
			_attack_move_one(player, q, _cell_of(q), "halt")
		t["state"] = 0xb
		return
	if all_still:
		_write_attack_var(player, int(t.get("var", -1)),
			ATTACK_VAR_ARRIVED if any_still else ATTACK_VAR_NO_PARTY)
		t["state"] = ATTACK_STATE_DONE
		return
	if int(t["timer"]) > ATTACK_TIMEOUT:
		t["state"] = 0xb


# `0x004f2e40(task, persons)`: the first enemy in sight that is a PREACHER at
# work, or of the subtype the attack was told to hunt (`byte[task+0x23]`, op3),
# becomes the new target position.
func _retarget_from_scan(_player: int, t: Dictionary, scan: Dictionary) -> void:
	for p in scan["persons"]:
		var st := int(p.get("subtype", 0))
		if st == PopPerson.M_PERSON_RELIGIOUS and int(p.get("state", 0)) == PopPerson.STATE_CONVERTED:
			t["target"] = _cell_of(p)
			return
		if st == int(t.get("what8", -1)):
			t["target"] = _cell_of(p)
			return


# State 0xc, `0x004cc004` — regroup where the march halted, wait (6), then the
# assault (resume 0xe -> 0xf).
func _attack_regroup(player: int, t: Dictionary) -> void:
	_attack_move(player, t, Vector2i(t.get("regroup", Vector2i(-1, -1))), "regroup")
	t["timer"] = 0
	t["state"] = ATTACK_STATE_MARCH
	t["resume"] = 0xe


# The shaman's arm of the fight loop (`0x4ce8c0..0x4ceabd`): walk back to the
# target when standing more than 2 cells off it, then the shot.
func _fight_shaman_arm(player: int, t: Dictionary, p: Dictionary) -> void:
	if _member_idle(p) and maxi(absi(PopWorld.wrap_delta(int(p["gx"]),
			Vector2i(t["target"]).x)), absi(PopWorld.wrap_delta(int(p["gy"]),
			Vector2i(t["target"]).y))) > ATTACK_SHAMAN_NEAR:
		_attack_move_one(player, p, Vector2i(t["target"]), "shaman-close")
	_shaman_turn(player, t, p, "fight")


# Claim 0 (`0x4f2440(S, 0)`): the member leaves the party.
func _leave_party(player: int, t: Dictionary, p: Dictionary) -> void:
	var party = t.get("party", null)
	if party is Array and _has_ref(party, p):
		(party as Array).erase(p)
		RouteProbe.clear_no_vehicles(p)           # claim 0 clears +0x14 & 0x2000
		if release_party.is_valid():
			release_party.call(player, [p])


# --- State 0x10, `0x004cc112` + `0x004ce2c0` — THE FIGHT ---------------------
#
# Look round the target (ten buildings, ten people, ring 7). Then each member:
# a soldier with nothing to do goes for the nearest enemy person, else the
# nearest enemy building; the shaman, if she has wandered more than 2.5 cells
# from the target, walks back to it, then takes her shot (aiming further out
# when the best aim is beyond her reach — `[ebx+0x10] = aim`).
# After the members: nobody left -> 0x33, done. Nothing in sight -> wander
# the target up to 16 cells off the ORIGINAL one, at most 32 times. Then go
# home (0x34) when the damage budget is spent, the wandering is used up, the
# party has fallen under RETREAT_VALUE percent of what was sent, or the base is
# under attack and BASE_UNDER_ATTACK_RETREAT is set.
func _attack_fight(player: int, t: Dictionary, vehicle := false) -> void:
	var scan := _enemy_scan(player, Vector2i(t["target"]))
	var members := _attack_members(player, t)
	var alive := 0
	if (int(t["steps"]) & 3) == 0 and not members.is_empty():
		_retarget_from_scan(player, t, scan)
	# D1: the preachers' spots handed out THIS step (a stack list in the engine:
	# a fresh ten slots per call of 0x004ce2c0).
	var used: Array = []
	used.resize(PREACH_USED_SLOTS)
	for p in members:
		alive += 1
		var st := int(p.get("subtype", 0))
		if st == PopPerson.M_PERSON_RELIGIOUS:
			_attack_preacher_turn(player, t, p, scan, used)         # 0x004ce43d
			continue
		if st == PopPerson.M_PERSON_MEDICINE_MAN:
			_fight_shaman_arm(player, t, p)
			continue
		if st == PopPerson.M_PERSON_SPY:
			_attack_spy_turn(player, t, p, scan)
			continue
		if not _member_idle(p):
			continue
		var goal := _soldier_goal(scan, st == PopPerson.M_PERSON_SUPER_WARRIOR)
		if goal.x >= 0:
			_attack_area_one(player, p, goal, "engage")          # 0x43b540
	if vehicle:
		_vattack_fight_tail(player, t, scan, alive)
		return
	if alive == 0:
		_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_NO_PARTY)
		t["state"] = ATTACK_STATE_DONE
		return
	if (scan["persons"] as Array).is_empty() and (scan["buildings"] as Array).is_empty():
		var o: Vector2i = t.get("orig_target", t["target"])
		var r1 := int(rng_next())
		t["target"] = wander_target(o, r1, int(rng_next()))
		t["wander"] = int(t.get("wander", 0)) + 1
	var budget := int(t.get("damage_budget", 0))
	var sent := int(t.get("count", 0))
	var keep: int = int(t.get("retreat", 0)) * sent / 100
	var stay: bool = budget > int(t.get("damage", 0)) \
			and int(t.get("wander", 0)) <= ATTACK_WANDER_MAX and keep <= alive
	if stay and not (int(t.get("base_retreat", 0)) > 0 and base_under_attack(player)):
		return
	_attack_go_home(player, t, members)


# The boat attack's state 0x11 after the fight monitor, 0x4cde05..0x4cdf89
# (AIV.vattack_fight_step, oracle vattack_fight). Members gone -> 0x33; nothing
# in sight -> the wander, a box of (r % 28) - 14 half-cells round the ORIGINAL
# target (0x4cde4a..0x4cded5); then home on a spent budget, a wander past
# 0x20, members below RETREAT_VALUE% of the party, or the base under attack
# with BASE_UNDER_ATTACK_RETREAT set: every claimed person (reserved drivers
# too) gets command 3 to the base, 0x34, and the task ends at once — there is
# no walk-home wait, unlike the foot attack.
func _vattack_fight_tail(player: int, t: Dictionary, scan: Dictionary, alive: int) -> void:
	var seen := not ((scan["persons"] as Array).is_empty() and (scan["buildings"] as Array).is_empty())
	var bret := int(t.get("base_retreat", 0))
	var v: Array = AIV_.vattack_fight_step(alive, seen, int(t.get("wander", 0)),
		int(t.get("damage", 0)), int(t.get("damage_budget", 0)), int(t.get("retreat", 0)),
		int(t.get("count", 0)), bret, bret > 0 and base_under_attack(player))
	if int(v[0]) == ATTACK_VAR_NO_PARTY:
		_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_NO_PARTY)
		t["state"] = AIVehicleTasks.VATTACK_END
		return
	if bool(v[2]):
		var o: Vector2i = t.get("orig_target", t["target"])
		var r1 := int(rng_next())
		t["target"] = AIV_.vattack_wander(o, r1, int(rng_next()))
	t["wander"] = int(v[1])
	if int(v[0]) != ATTACK_VAR_HOME:
		return
	var home := _base_cell(player)
	for p in t.get("party", []):
		if p is Dictionary and not bool(p.get("dead", false)):
			_attack_move_one(player, p, home, "home")
	_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_HOME)
	t["state"] = AIVehicleTasks.VATTACK_END


# The soldiers' arm (`0x004ce392`) and the firewarriors' (`0x004ce7fd`, D2) pick
# their goal the same way: the first enemy person in sight, else the first enemy
# building - and a building is aimed at by its FRONT point (`0x00404420`, SHAPES
# +4/+5), never its anchor. The firewarrior takes an enemy PREACHER first
# (`0x004f2c10(persons, 4)`: the first live slot whose `+0x2b` is 4).
func _soldier_goal(scan: Dictionary, firewarrior: bool) -> Vector2i:
	var persons: Array = scan["persons"]
	if not persons.is_empty():
		var tgt: Dictionary = persons[0]
		if firewarrior:
			var pr := _first_of_subtype(persons, PopPerson.M_PERSON_RELIGIOUS)
			if not pr.is_empty():
				tgt = pr
		return _cell_of(tgt)
	var buildings_in_sight: Array = scan["buildings"]
	if not buildings_in_sight.is_empty():
		return building_front_cell(buildings_in_sight[0])
	return Vector2i(-1, -1)


# `0x004f2c10(list, m)`: the first slot holding a live thing of subtype m.
static func _first_of_subtype(list: Array, m: int) -> Dictionary:
	for q in list:
		if q is Dictionary and not bool(q.get("dead", false)) and int(q.get("subtype", 0)) == m:
			return q
	return {}


# `0x00404420`'s cell: the building's FRONT point, `(x >> 8) & 0xfe` of it, i.e.
# the cell holding SHAPES +4/+5. A building with no footprint data falls back to
# its anchor (the thing's own position).
func building_front_cell(b: Dictionary) -> Vector2i:
	var fp = buildings.door_point(b, "front_grid") if buildings != null else null
	if fp == null:
		return Vector2i(int(b["gx"]), int(b["gy"]))
	return Vector2i(PopWorld.wrapc(int(floor((fp as Vector2).x))),
		PopWorld.wrapc(int(floor((fp as Vector2).y))))


# --- The fight's PREACHER arm, `0x004ce43d` of `0x004ce2c0` (D1) ---------------
#
# An attacking preacher does not walk at the enemy: he takes a free cell on or
# next to the target (`0x004f5770`, below) that no other preacher of his took
# this step and none of his tribe already works, and PREACHES there - command
# 0x11, `0x0043b790`. The latch is `person+0x10 & 0x40` (cleared by the
# gather). Every 64 turns, staggered by thing index, a preacher whose sermon
# has caught nobody (`+0x76 & 0x40` clear) moves it next to the nearest enemy
# person, else the nearest enemy building (by its own position, not its front
# point). One still on the soldiers' attack-area order (0x13) is turned into a
# preacher next to the nearest enemy person.
const PREACH_USED_SLOTS := 10            # `list[10]` filled with -1 (0x004ce2c3)
const PREACH_SPOT_RING := 24             # a compare with 0x18 at 0x004f591f: the 5x5 minus the centre
const PREACH_SEEN := "pr_seen"           # person +0x10 & 0x40 (the latch the gather clears)
const PREACH_RESITE_MASK := 0x3f         # a test of al against 0x3f at 0x004ce4ed

# (player, person, cell: Vector2i) -> void: command 0x11 at the cell (0x0043b790),
# Main's `_ai_order_preach`. (person) -> bool: FUN_004df0e0.
var order_preach: Callable = Callable()
var person_preaching: Callable = Callable()
# --preach-debug: (line: String) -> void, one line per preacher per fight step.
var preach_trace: Callable = Callable()


func _engine_preaching(q: Dictionary) -> bool:
	if person_preaching.is_valid():
		return bool(person_preaching.call(q))
	return int(q.get("preach", 0)) != 0


# `FUN_00518200(centre(c), 0)` (GuardPost.stand_code, Vehicles.standable): 1 a
# building's footprint on the cell (flag 0x200), 2 the level's NO_ENTRY fence
# (flag 0x4), 4 a terrain class that is not solid land (mode 0, `& 1`), 3 one of
# the cell's half-cell bits clear in the passability mask — mask A outside a
# search, the 384 relief over the cell's four corners — else 0. Every AI caller
# asks it of a cell CENTRE, so the four half-cell bits are the cell's own.
func stand_code(c: Vector2i) -> int:
	if world == null:
		return 4
	if _building_cells().has(c):
		return 1
	if world.no_entry_at(c.x, c.y):
		return 2
	if (int(world.terrain_class_flags(c.x, c.y)) & PopWorld.CLASS_SOLID) == 0:
		return 4
	var a0: int = world.get_alt(c.x, c.y)
	var lo := a0
	var hi := a0
	for d in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
		var a: int = world.get_alt(c.x + d.x, c.y + d.y)
		lo = mini(lo, a)
		hi = maxi(hi, a)
	return 3 if hi - lo > STAND_RELIEF_MAX else 0
const STAND_RELIEF_MAX := 384          # mask A, the planner's loose limit (vehicles.md 14.3)


func _stand_blocked(c: Vector2i) -> bool:
	return stand_code(c) != 0


# `0x004f5680(player, cell, 0)`: one of the tribe's people standing on the cell
# is preaching.
func cell_preached(player: int, c: Vector2i) -> bool:
	if people == null:
		return false
	for q in people.at_cell(c.x, c.y):
		if int(q.get("owner", -1)) == player and not bool(q.get("dead", false)) \
				and _engine_preaching(q):
			return true
	return false


# `0x004f5770(player, &cell, list[10])`, pure. `used` is the ten-slot list (null
# for the engine's -1); `blocked(c)` is `0x00518200 != 0`, `preached(c)` is
# `0x004f5680 != 0`. Returns [ok, cell]: the cell stands for `*cell` afterwards.
#   * the cell itself, when fit AND not already in the list (recorded in the first
#     free slot; a full list still answers yes, unrecorded);
#   * else the first of the 24 cells round it (`0x0049c890`, rot 0) that is fit and
#     not in the list - written to `*cell` whether or not the list had room.
static func preach_spot_core(cell: Vector2i, used: Array, blocked: Callable,
		preached: Callable) -> Array:
	if not bool(blocked.call(cell)) and not bool(preached.call(cell)):
		if not used.has(cell):
			var k := used.find(null)
			if k >= 0:
				used[k] = cell
			return [true, cell]
	for k in range(PREACH_SPOT_RING):
		var o := spiral_off(k)
		var c := Vector2i(PopWorld.wrapc(cell.x + o.x), PopWorld.wrapc(cell.y + o.y))
		if bool(blocked.call(c)) or bool(preached.call(c)) or used.has(c):
			continue
		var slot := used.find(null)
		if slot >= 0:
			used[slot] = c
		return [true, c]
	return [false, cell]


func pick_preach_spot(player: int, cell: Vector2i, used: Array) -> Array:
	return preach_spot_core(cell, used,
		func(c: Vector2i) -> bool: return _stand_blocked(c),
		func(c: Vector2i) -> bool: return cell_preached(player, c))


func _preach_order_at(player: int, p: Dictionary, cell: Vector2i, used: Array) -> void:
	var r := pick_preach_spot(player, cell, used)
	if not bool(r[0]):
		return
	var spot: Vector2i = r[1]
	# The seam answers false when Main could not hand the command over (he is
	# indoors, unadopted...); a void stand-in (the tests') counts as delivered.
	var given := true
	if order_preach.is_valid():
		given = order_preach.call(player, p, spot) != false
	p["ai_goal"] = spot
	if log_commands:
		print("AI_ATTACK_PREACH p=%d thing=%d at (%d,%d) target (%d,%d)%s" % [player,
			int(p.get("thing", -1)), spot.x, spot.y, cell.x, cell.y,
			"" if given else " NOT-GIVEN"])


func _attack_preacher_turn(player: int, t: Dictionary, p: Dictionary, scan: Dictionary,
		used: Array) -> void:
	var tgt := Vector2i(t["target"])
	if preach_trace.is_valid():
		var h: Dictionary = PersonCommands.head(p)
		preach_trace.call("p=%d thing=%d at=(%d,%d) tgt=(%d,%d) steps=%d seen=%s preaching=%s idle=%s ordered=%s fight=%d state=%d preach=%d hit=%s head=%s/%s/%s tower=%d hut=%d pcmd=%d persons=%d" % [
			player, int(p.get("thing", -1)), int(p["gx"]), int(p["gy"]), tgt.x, tgt.y,
			int(t.get("steps", 0)), str(p.get(PREACH_SEEN, false)), str(_engine_preaching(p)),
			str(_member_idle(p)), str(p.get("ordered", false)), int(p.get("fight", 0)),
			int(p.get("state", -1)), int(p.get("preach", 0)), str(p.get("preach_hit", false)),
			str(h.get("type", -1)), str(h.get("sub", -1)), str(h.get("age", -1)),
			int(p.get("tower", 0)), int(p.get("to_hut", 0)), int(p.get("preach_cmd", 0)),
			(scan["persons"] as Array).size()])
	if not bool(p.get(PREACH_SEEN, false)):
		_preach_order_at(player, p, tgt, used)
		p[PREACH_SEEN] = true
	elif not _engine_preaching(p) and _member_idle(p):
		p["flags3"] = int(p.get("flags3", 0)) & ~2          # `and [p+0x14], ~2`
		_preach_order_at(player, p, tgt, used)
	var persons: Array = scan["persons"]
	if _engine_preaching(p):
		if bool(p.get("preach_hit", false)):               # `+0x76 & 0x40`
			return
		if ((int(p.get("thing", 0)) & 0xffff) + int(t.get("steps", 0))) & PREACH_RESITE_MASK:
			return
		var at := Vector2i(-1, -1)
		if not persons.is_empty():
			at = _cell_of(persons[0])
		elif not (scan["buildings"] as Array).is_empty():
			var b: Dictionary = scan["buildings"][0]
			at = Vector2i(int(b["gx"]), int(b["gy"]))
		if at.x >= 0:
			_preach_order_at(player, p, at, used)
	elif on_attack_area_order(p) and (int(p.get("flags3", 0)) & 2) == 0 \
			and not persons.is_empty():
		_preach_order_at(player, p, _cell_of(persons[0]), used)


# `0x004f62c0(person, 0x13)`: in the command executor (state 10 or 0x21) with
# 0x13, ATTACK AREA, as the CURRENT command - the special slot `+0x9b` when it
# holds one, else the queue's `+0x8b[+0xa6]`. Ours: the special slot's 0x13 is
# `atk_scan` (sim/AttackStates.gd); no queued command here is a 0x13. NOT any
# walk: a preacher walking his own command 0x11 is "preaching" (0x004df0e0)
# from the turn after it, and on the turn it was handed over his state is
# still the old one, so neither test passes for him.
const CMD_ATTACK_AREA := 0x13

static func on_attack_area_order(p: Dictionary) -> bool:
	if p.has("atk_scan"):
		return true
	return int(PersonCommands.head(p).get("type", -1)) == CMD_ATTACK_AREA


# --- The fight's SPY arm, `0x004ce5f7` of `0x004ce2c0` (decoded 2026-10-20) ---
#
# Per spy member, once per executor step (docs/formats/ai-computer-player.md,
# "the ATTACK party's spies sabotage"):
#
#   f = SPY_CHECK_FREQUENCY
#   if f != 0 and (steps & (4f - 1)) == 0, not fighting, and he no longer
#      looks like the attacked tribe: disguise him again
#   first fight step (`+0x10 & 0x40` clear; the gather clears it):
#       target is a BUILDING: not burning -> SABOTAGE it, else the first
#           not-burning of the ten round it (none: no order)
#       otherwise, with a building in sight and him idle: the first not-burning
#   later, when idle:
#       no building in sight -> walk home and LEAVE the party
#       else SABOTAGE the first not-burning one
#
# `4f - 1` is a MASK, not a period. A zero slot in the engine's list is skipped
# and only slot 0 tests "nothing in sight"; this sim's scan list has no holes,
# so "empty" is the same test. A computer spy rolls no discovery (PersonCommands).
const ATTR_SPY_CHECK_FREQUENCY := 27   # byte 0x960805 + 48*tribe
const SPY_FIGHT_SEEN := "sab_seen"     # person +0x10 & 0x40

# (person, tribe) -> void: queue command 0x10 behind the walk (state 0xf).
var order_spy_disguise: Callable = Callable()
# (person, tribe) -> void: 0x004de760 at once (the fight's re-disguise).
var spy_disguise_now: Callable = Callable()
# (person, building) -> void: `0x0043b8e0` — command 0xf REPLACES his queue.
var order_spy_sabotage: Callable = Callable()


func _spy_idle(p: Dictionary) -> bool:
	return _member_idle(p) and not PersonCommands.has_command(p)


func _building_burning(b: Dictionary) -> bool:
	return int(b.get("state", 0)) == 4          # building state 4: burning


# The target thing as a building, or {} (a person, a marker, a vanished thing).
func _attack_target_building(t: Dictionary) -> Dictionary:
	if buildings == null or t.get("target_ref", null) is Dictionary \
			or bool(t.get("target_shaman", false)):
		return {}
	var id := int(t.get("thing", 0))
	if id <= 0 or not buildings.items.has(id):
		return {}
	return buildings.items[id]


func _first_unburnt(list: Array) -> Dictionary:
	for b in list:
		if not _building_burning(b):
			return b
	return {}


func _attack_spy_turn(player: int, t: Dictionary, p: Dictionary, scan: Dictionary) -> void:
	var tribe := int(t.get("target_tribe", -1))
	var f := attrib_of(player, ATTR_SPY_CHECK_FREQUENCY)
	if f != 0 and (int(t["steps"]) & (4 * f - 1)) == 0 and int(p.get("fight", 0)) == 0 \
			and tribe >= 0 and PopSpy.looks_as(p) != tribe and spy_disguise_now.is_valid():
		spy_disguise_now.call(p, tribe)
	var list: Array = scan["buildings"]
	if not bool(p.get(SPY_FIGHT_SEEN, false)):
		var tb := _attack_target_building(t)
		var pick := {}
		if not tb.is_empty():
			pick = tb if not _building_burning(tb) else _first_unburnt(list)
		elif not list.is_empty() and _spy_idle(p):
			pick = _first_unburnt(list)
		if not pick.is_empty():
			_spy_sabotage(player, p, pick)
		p[SPY_FIGHT_SEEN] = true
	elif _spy_idle(p):
		if list.is_empty():
			# `command 3 to the base, then 0x004f2440(spy, 0)`: out of the party.
			_attack_move_one(player, p, _base_cell(player), "spy-home")
			(t["party"] as Array).erase(p)
			RouteProbe.clear_no_vehicles(p)
		else:
			var pick := _first_unburnt(list)
			if not pick.is_empty():
				_spy_sabotage(player, p, pick)


func _spy_sabotage(player: int, p: Dictionary, b: Dictionary) -> void:
	if order_spy_sabotage.is_valid():
		order_spy_sabotage.call(p, b)
	if log_commands:
		print("AI_SPY_SABOTAGE p=%d building=%d" % [player, int(b.get("id", -1))])


func _attack_go_home(player: int, t: Dictionary, members: Array) -> void:
	var home := _base_cell(player)
	for p in members:
		_attack_move_one(player, p, home, "home")
	_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_HOME)
	if log_commands:
		print("AI_ATTACK_HOME p=%d damage=%d/%d wander=%d alive=%d" % [player,
			int(t.get("damage", 0)), int(t.get("damage_budget", 0)),
			int(t.get("wander", 0)), members.size()])
	t["timer"] = 0
	t["state"] = ATTACK_STATE_MARCH
	t["resume"] = ATTACK_STATE_DONE


# `player+0x596 & 4`, "my base is being attacked" — written by DEFEND_BASE
# (`base_under_attack`, below).


# --- State 0x11, `0x004cc308` — HUNTING THE ENEMY SHAMAN ---------------------
#
# The target thing is the shaman. While she stands (`+0x9f == 0`), every member
# chases her — our shaman casting at her, the rest walking at her cell. Once
# she is down (reincarnating), the attack re-aims at a random building of her
# tribe (0x004f6100), else a random person (0x004f6180) — none -> done — and
# drops back into the fight, state 0x10. When every member is waiting and she
# is still up, the hunt goes on next step; with no target at all, home.
func _attack_hunt_shaman(player: int, t: Dictionary) -> void:
	var ref = t.get("target_ref", null)
	var members := _attack_members(player, t)
	if not (ref is Dictionary):
		_attack_all_home(player, t, members)            # 0x004cc6ae
		return
	if bool(ref.get("dead", false)) or int(ref.get("state", 0)) == PopPerson.STATE_DEATH \
			or int(ref.get("owner", -1)) != int(t.get("target_tribe", -1)):
		# `+0x9f != 0`: she is down. A new target of her tribe, or the end.
		var tribe := int(t.get("target_tribe", -1))
		var nt := _nav_random_building(tribe)
		if nt.is_empty():
			nt = _nav_random_person(tribe)
		if nt.is_empty():
			t["state"] = ATTACK_STATE_DONE                # 0x004cc436
			return
		t["target"] = nt["cell"]
		t["orig_target"] = nt["cell"]
		t["target_ref"] = nt.get("ref", null)
		t["target_shaman"] = false
		t["state"] = 0x10
		for p in members:
			_attack_move_one(player, p, Vector2i(t["target"]), "retarget")
		return
	t["target"] = Vector2i(int(ref["gx"]), int(ref["gy"]))
	var all_waiting := true
	for p in members:
		if int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN:
			_shaman_turn(player, t, p, "hunt")
		else:
			_hunt_order(player, p, ref)
		if not _member_idle(p) or is_same(p.get("attack", null), ref):
			all_waiting = false
	if all_waiting:
		_attack_all_home(player, t, members)


# `0x004cc447..0x004cc68e`, one non-shaman member of the shaman hunt (WP06-24).
# Skipped while he is in the melee (0x19) or the duel (0x1d). Hunted shaman
# INDOORS (`+0xe & 0x80`): command 0x13 attack-area at her cell (`0x43b540`, the
# building she is in), unless already on it. Otherwise command 0x1c ATTACK_THING
# on her (`0x43b670`) unless his command is type 4 (`0x4f62c0(p, 4)`,
# 0x4cc509) or he is being preached to, state 0x17 (`0x4f25e0`: `+0x2c !=
# 0x17`, called at 0x4cc52d). The engine re-issues every step; 0x1c is
# idempotent, so ours skips a member already chasing her (the re-issue would
# only restart the approach).
func _hunt_order(player: int, p: Dictionary, ref: Dictionary) -> void:
	if _member_fighting(p):
		return
	if (int(ref.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) != 0 and buildings != null:
		var bid: int = buildings.building_on_cell(int(ref["gx"]), int(ref["gy"]))
		if bid >= 0 and order_attack_building.is_valid():
			var bt = p.get("batk", null)
			if bt is Dictionary and int(bt.get("id", -1)) == bid and int(bt.get("cmd", 0)) == 0x13:
				return
			# 0x4cc4d6..0x4cc4fc: the record's cell is the hunted shaman's own
			# position (+0x3d / +0x3f high bytes, `and 0xfe`), not the building's.
			order_attack_building.call(player, [p], bid, hunted_cell(ref))
			hunt_orders += 1
			return
	if is_same(p.get("attack", null), ref) or PopPerson.command_type(p) == 4:
		return
	if not hunt_reorder_ok(int(p.get("state", 0))):
		return                                  # 0x4f25e0: a listener is left alone
	if order_attack_person.is_valid():
		order_attack_person.call(player, [p], ref)
		hunt_orders += 1
	else:
		if _member_idle(p):
			_attack_move_one(player, p, Vector2i(int(ref["gx"]), int(ref["gy"])), "hunt")


var order_attack_building: Callable = Callable()   # (player, persons, building id, cell) -> int: command 0x13


# The cell 0x4cc4d6..0x4cc4f2 packs into the hunt's 0x13 record: the hunted
# shaman's position (+0x3d, +0x3f) >> 9, her engine point when she has one.
static func hunted_cell(ref: Dictionary) -> Vector2i:
	if ref.has("px") and ref.has("py"):
		return Vector2i((int(ref["px"]) >> 9) & 127, (int(ref["py"]) >> 9) & 127)
	return Vector2i(int(ref.get("gx", 0)), int(ref.get("gy", 0)))


# FUN_004f25e0: (state - 0x17) compared with 1 and turned into 0 or 1 by a subtract-with-borrow - 1 unless the
# person is in state 0x17 (listening to a preacher).
static func hunt_reorder_ok(state: int) -> bool:
	return state != STATE_LISTENING
var hunt_orders := 0


# 0x004cc6ae: everyone walks home, 0x34, and the attack ends there and then.
func _attack_all_home(player: int, t: Dictionary, members: Array) -> void:
	var home := _base_cell(player)
	for p in members:
		_attack_move_one(player, p, home, "home")
	_write_attack_var(player, int(t.get("var", -1)), ATTACK_VAR_HOME)
	t["state"] = ATTACK_STATE_DONE


# --- States 0x13 / 0xd — THE PARTY'S OWN SPELLS ------------------------------
#
# `0x004d1910` gathers the party into tight knots (its 2x2-cell blocks; the
# smaller knots walk to the bigger, so one Shield or Invisibility covers the
# most heads), waits for it (6), then 0x14 -> 0xd. `0x004d1bb0`: the shaman
# casts each Invisibility / Shield in turn at the best knot (`0x004f5070`) —
# unaffordable ones are dropped — and when none is left, the march resumes
# after a 32-step delay. Without a shaman, straight on.
func _attack_huddle(player: int, t: Dictionary) -> void:
	var members := _attack_members(player, t)
	var knots := {}
	for p in members:
		var k := Vector2i(int(p["gx"]) >> 1, int(p["gy"]) >> 1)
		if not knots.has(k):
			knots[k] = []
		knots[k].append(p)
	var best := Vector2i(-1, -1)
	var best_n := 0
	for k in knots:
		if (knots[k] as Array).size() > best_n:
			best_n = (knots[k] as Array).size()
			best = k
	if best.x >= 0:
		var to := Vector2i(best.x * 2, best.y * 2)
		for k in knots:
			if k != best:
				for p in knots[k]:
					_attack_move_one(player, p, to, "huddle")
		t["huddle"] = to
	t["timer"] = 0
	t["state"] = ATTACK_STATE_MARCH
	t["resume"] = 0x14


func _attack_own_spells(player: int, t: Dictionary) -> void:
	var sh := _shaman_of(player)
	if sh.is_empty():
		t["state"] = int(t.get("resume", ATTACK_STATE_SKIP_MUSTER))
		return
	while true:
		var id := _own_party_spell(t)
		if id == 0:
			t["delay"] = ATTACK_MARKER_DELAY
			t["state"] = 0x16
			return
		if not _shaman_can_cast(player, sh) or (int(t["steps"]) & 7) != 0:
			return
		if not _spell_affordable(player, id):
			_drop_spell(t, id)
			continue
		var at: Vector2i = t.get("huddle", _cell_of(sh))
		_attack_cast(player, t, id, at)
		_drop_spell(t, id)
		return


# --- State 0x15, `0x004cc7d7` — A SPELL ON A MARKER --------------------------
#
# The first operand, cast at op11's marker before the march: this is how a
# script builds its Land Bridge (`INT_LAND_BRIDGE ... 81 82`). One look every
# eighth step; unaffordable -> dropped; out of range -> the shaman goes on
# waiting (nothing walks her there — the march has not started). When the shot
# is gone: if what is left is still affordable the attack waits 32 steps and
# resumes; otherwise the shaman is sent home first.
func _attack_marker_spell(player: int, t: Dictionary) -> void:
	var sh := _shaman_of(player)
	if sh.is_empty():
		t["state"] = int(t.get("resume", ATTACK_STATE_SKIP_MUSTER))
		return
	# The loop at 0x004cc7d7: one look per call unless the first operand is
	# unaffordable (drop it and look again, same step). A cast or a refused
	# gate ends the step; OUT OF RANGE ends it too, but a STANDING shaman
	# (person-state flag 8, our `_member_idle`) gives the shot up and falls
	# through to the cheapest-shot check, while a WALKING one just waits
	# (docs/engine/decodes/attack_states.md section 5; held to
	# gamedata/oracle/ai_attack_marker_spell.json).
	while _ground_spell(t) != 0:
		var id := _ground_spell(t)
		if not _shaman_can_cast(player, sh) or (int(t["steps"]) & 7) != 0:
			return
		if not _spell_affordable(player, id):
			_drop_spell(t, id)
			continue
		var at := _marker1_cell(t)
		if at.x >= 0 and _spell_in_range(sh, at, id):
			if may_cast_spell(player, id):         # the bucket gate 0x4f2100
				_attack_cast(player, t, id, at)
			_drop_spell(t, id)
			return                                 # [esp+0x3c] = 1: the step ends
		if not _member_idle(sh):
			return                                 # walking: look again next time
		_drop_spell(t, id)                         # 0x4cc905: standing, out of range
		break
	# 0x004cc94b: the cheapest offensive shot left, against the pool.
	var cheapest := 0x7fffffff
	var any := false
	for x in t.get("spells", []):
		var sid := int(x)
		if sid == 0 or sid == AI_SPELL_INVIS or sid == AI_SPELL_SHIELD:
			continue
		any = true
		var c := _spell_cost_of(sid)
		if c >= 0:
			cheapest = mini(cheapest, c)
	var pool := 0.0
	if mana_of.is_valid():
		pool = float(mana_of.call(player)) * float(_max_mana())
	if not any or pool < float(cheapest):
		# Command 3 home and claim 0 (`0x4f2440(S, 0)`): she leaves the party,
		# so the march that follows goes on without her.
		_leave_party(player, t, sh)
		_attack_move_one(player, sh, _base_cell(player), "shaman-home")
	t["delay"] = ATTACK_MARKER_DELAY
	t["state"] = 0x16


# =============================================================================
# BASE DEFENCE — the brain's pre-step, DEFEND_BASE (type 9) and DEFEND (type 8)
# =============================================================================
#
# Decoded 2026-10-03.
#
# TERRITORY. Every cell carries one bit per tribe, `cell[+0xf] & (0x10 << t)`:
# "this is tribe t's base". `0x004f6c20` re-stamps it for each player every
# 128 turns (`(t*8 + turn + 0x11) & 0x7f == 0`) by laying a disc round each of
# its buildings (`0x004f6cc0`) over SOLID cells only; `0x00403860` clears a
# building's disc when it goes. The disc is a half-width table, radius 11 for
# a human (table 0x5d56d8) and `player+0x5be` for a computer player — the
# script's SET_DEFENCE_RADIUS (token 1196, `0x0048e275`), default 11
# (`0x00461da5`); radii 5, 7 and 9 have tables of their own
# (0x5d56b4/0x5d56bc/0x5d56c8), anything else uses the 11 table at 11. Rows run
# top -> centre with table[0..r-1] and then centre+1 -> bottom with
# table[r-1..1]: 2r-1 rows, the top one narrower than the bottom — the
# engine's own asymmetry, kept.
#
# THE PRE-STEP `0x004e5b60`, before the modules: if the type-9 gate passes
# (STATE_DEFEND_BASE on and none running), allocate DEFEND_BASE (its position
# and radius arguments — the base marker or the base — are never read by the
# executor, so they are not kept).
#
# DEFEND_BASE `0x004c5cf0`: 0 resets the "intruder this scan" bit (+0x596 &8)
# and scans with `0x004f8e10`, one enemy TRIBE per step — first every enemy
# tribe's people, then their buildings — for a thing standing on one of OUR
# territory cells that no DEFEND task already covers (`0x004f3f20`: a type-8
# task aimed within 5 cells, d² <= 25). The first hit is kept. 3: an intruder
# -> "base under attack" (`+0x596 |= 4`, only if MAX_DEFENSIVE_ACTIONS is
# non-zero) and, if the type-8 gate passes, a DEFEND task at it, sized by
# `0x004f4030`, freed again at once if that saw no enemy people; no intruder
# -> "under attack" is cleared. 5: free.
#
# DEFEND `0x004c5f70` (8 states):
#   0  target = the intruder's cell; -> 2
#   2  SHAMEN_BLAST: with the pool above Blast's cost + 50000 and the shaman
#      free, in range and charged, she Blasts the intruder first. -> 3
#   3  gather, one non-empty class a step: braves (0), warriors, firewarriors,
#      preachers, up to `0x004f4030`'s numbers; a round that leaves some
#      unmet tops up firewarriors, then warriors, with the shortfall and goes
#      round once more. Anyone -> 4; nobody -> 7.
#   4  one step; 5 the whole party at the intruder (command 0x13); -> 6
#   6  the fight: look round the target (10 + 10, ring 7); the first member to
#      start fighting re-centres the job on himself; idle members go for the
#      nearest enemy person, else building. Nobody left, or nothing in sight
#      -> everyone walks home -> 7.
#   7  free.
#
# `0x004f4030(player, task, pos, 4, 1)`: enemy people in the 9x9 cells round
# the intruder, by kind — braves+spies, warriors+shaman, firewarriors,
# preachers — and the defenders it asks for:
#     warriors     = (braves/4 + warriors) * 133 / 100
#     firewarriors = firewarriors * 133 / 100
#     preachers    = (firewarriors + warriors) / 4 + preachers * 133 / 100
#     braves       = 0
#
# All of it is built: the attention lock (`attention_take`, state 2); the
# disguised-spy sighting (`0x004de7b0` -> `0x004f8e10` -> `0x004f35b0`,
# `_spy_sighting_roll`); `0x004f4030`'s preacher auto-training (`0x004e6640`,
# in `_defend_count`); the USE_PREACHER_FOR_DEFENCE patrol jobs (PREACH /
# FIREWARRIOR_DEFEND, `_start_patrol`, R.5); and state 5's dispatch with its
# sea check `0x004f5d30` (`_defend_dispatch`).

const TASK_TYPE_DEFEND := 8
const CMD_SET_DEFENCE_RADIUS := 1196
const TASK_TYPE_DEFEND_BASE := 9
const ATTR_SHAMEN_BLAST := 32
const DEFEND_COVER_D2 := 25            # a signed compare with 0x19, at-or-below continues, at 0x004f3f71
const DEFEND_COUNT_R := 4              # the argument 4 at 0x004c5e00
const DEFEND_BLAST_MARGIN := 50000     # an add of 0xc350 at 0x004c6037
const TERRITORY_PERIOD := 0x80
const TERRITORY_PHASE := 0x11
const TERRITORY_DEFAULT := 11
const TERRITORY_DISCS := {
	5: [2, 3, 4, 4, 4],
	7: [3, 4, 5, 6, 6, 6, 6],
	9: [3, 5, 6, 7, 7, 8, 8, 8, 8],
	11: [5, 6, 8, 8, 9, 10, 10, 10, 10, 10, 10],
}

var territory := PackedByteArray()       # cell -> bits 4..7, one per tribe
var defence_radius: Dictionary = {}      # player -> `player+0x5be`
var computer_players: Dictionary = {}    # player -> true (`+0xc1f == 1`)
var base_attacked: Dictionary = {}       # player -> `+0x596 & 4`
var _terr_seen: Dictionary = {}          # building id -> [cell, owner, r]
var defend_outcomes: Dictionary = {}


# FUN_004f1d00(player, victim, shot) — the computer player's "under fire" alert
# (combat.md §18), called by the fireball's landing for every victim of a
# computer player. `shaman_hit` is `player+0x596 & 0x1000`; the latch is
# `& 0x80000` with its two cells (`+0x5bf` the victim's half-cell & 0xfefe,
# `+0x5c1` the shot's), set only while unlatched AND the victim stands on this
# player's own territory (`cell[+0xf] & (1 << (+0xc22 + 4))`; +0xc22 is
# the player's tribe index — decoded, see "WHAT `player + 0xc22` IS" above).
#
# STORED ONLY. Its consumer is the tail of the per-turn brain FUN_004615f0
# (0x461bcc..0x461d1d): a type-0x18 task at the shot's cell, via helpers
# (FUN_004f3fa0, FUN_004f5400, FUN_004f1bb0) that are not read.
# The consumer (task type 0x18) is `fire_consume` below, built 2026-10-21.
var shaman_hit: Dictionary = {}          # player -> `+0x596 & 0x1000`
var fire_latch: Dictionary = {}          # player -> {victim, shot}: half-cell words


func fire_alert(player: int, victim_is_shaman: bool, victim_pos: Vector2i,
		shot_pos: Vector2i) -> void:
	if victim_is_shaman:
		shaman_hit[player] = true
	if fire_latch.has(player):
		return
	var cell := Vector2i((victim_pos.x >> 9) & 127, (victim_pos.y >> 9) & 127)
	if not in_territory(player, cell):
		return
	fire_latch[player] = {
		"victim": Vector2i((victim_pos.x >> 8) & 0xfe, (victim_pos.y >> 8) & 0xfe),
		"shot": Vector2i((shot_pos.x >> 8) & 0xfe, (shot_pos.y >> 8) & 0xfe)}


# =============================================================================
# THE UNDER-FIRE ALERT'S CONSUMER -- the tail of FUN_004615f0 (0x461bcc..0x461d24),
# combat.md 22.7; helpers `fire_cover` / `fw_near` / `fire_spot` pure, held to
# gamedata/oracle fire_cover / fw_near / fire_spot.
# =============================================================================

const FIRE_COVER_D2 := 26              # `FUN_0049c720 < 26` (~5 cells), 0x4f3fa0
const FIRE_NEAR_R := 4                 # `FUN_004f5400(.., 4)`: the 9x9 round the victim
const FIRE_NEAR_MAX := 5               # `>= 5` own firewarriors there: no job
const FIRE_SPOT_N := 5                 # `FUN_004f1bb0(&spot, 5, shot)`: rings 1..4
const FIRE_GUARD_FIREWARRIORS := 4     # `R+0x20 = 4`
var fire_jobs := 0


# `0x4f3fa0`: slots = [[flag byte, type byte, cell word]]; any busy (bit 0) DEFEND
# (type 8) whose cell is within 26 of `cell` (half-cell words, low byte x).
static func fire_cover_core(cell: int, slots: Array) -> int:
	for sl in slots:
		if (int(sl[0]) & 1) != 0 and int(sl[1]) == 8:
			var w: int = int(sl[2])
			if PopIdle.cell_dist2_bytes(w & 0xff, (w >> 8) & 0xff, cell & 0xff,
					(cell >> 8) & 0xff) < FIRE_COVER_D2:
				return 1
	return 0


# `0x4f5400(player, tribe, cell, r)`: type-1 things of `tribe`, subtype 6, on the
# (2r+1)^2 cells round the half-cell word's cell. `people` = [{x, y, sub, owner,
# type}] in cells.
static func fw_near_core(cell: int, r: int, tribe: int, people: Array) -> int:
	var cx: int = (cell & 0xff) >> 1
	var cy: int = ((cell >> 8) & 0xff) >> 1
	var n := 0
	for q in people:
		if int(q["type"]) != 1 or int(q["owner"]) != tribe or int(q["sub"]) != 6:
			continue
		var dx: int = absi(((int(q["x"]) - cx + 64) & 127) - 64)
		var dy: int = absi(((int(q["y"]) - cy + 64) & 127) - 64)
		if dx <= r and dy <= r:
			n += 1
	return n


# `0x4f1bb0(&cell, n, target)`: spiral steps 0..(n-1)*n*4-1 round the start's
# cell (rings 1..n-1, so the start's own cell is never a candidate); keep the
# walkable one nearest `target` (strictly less, so the first wins a tie). With no
# candidate it writes 0xffff and STILL returns 1. `blocked(cx, cy)` -> bool is
# `FUN_00518200(centre, 0) != 0`. Returns the written word.
static func fire_spot_core(start: int, n: int, target: int, blocked: Callable) -> int:
	var cx: int = (start & 0xff) >> 1
	var cy: int = ((start >> 8) & 0xff) >> 1
	var best := 0x4277dc9
	var out := 0xffff
	for k in range((n - 1) * n * 4):
		var o: Vector2i = spiral_off(k)
		var x: int = (cx + o.x) & 127
		var y: int = (cy + o.y) & 127
		if bool(blocked.call(x, y)):
			continue
		var w: int = ((x * 2) & 0xfe) | (((y * 2) & 0xfe) << 8)
		var d: int = PopIdle.cell_dist2_bytes(w & 0xff, (w >> 8) & 0xff, target & 0xff,
			(target >> 8) & 0xff)
		if d < best:
			best = d
			out = w
	return out


static func _word(v: Vector2i) -> int:
	return (v.x & 0xff) | ((v.y & 0xff) << 8)


# The consumer, once per player per game turn.
func fire_consume(player: int) -> void:
	if not fire_latch.has(player):
		return
	_pt(0x4f3fa0)
	var lat: Dictionary = fire_latch[player]
	var victim := _word(lat["victim"])
	var shot := _word(lat["shot"])
	var slots: Array = []
	for t in tasks.get(player, []):
		if t == null:
			slots.append([0, 0, 0])
		else:
			var tc = t.get("target", Vector2i(0, 0))
			var cw := 0
			if tc is Vector2i:
				cw = ((tc.x * 2) & 0xfe) | (((tc.y * 2) & 0xfe) << 8)
			slots.append([1, int(t.get("type", -1)), cw])
	if fire_cover_core(victim, slots) != 0:
		return                                  # a DEFEND covers it: latch KEPT
	if tasks_of_type(player, TASK_TYPE_GUARD) > 0:
		fire_latch.erase(player)                # one guard job at a time
		return
	var around: Array = []
	if people != null:
		for q in people.list:
			if bool(q.get("dead", false)):
				continue
			around.append({"x": int(q["gx"]), "y": int(q["gy"]), "sub": int(q.get("subtype", 0)),
				"owner": int(q.get("owner", -1)), "type": 1})
	if fw_near_core(victim, FIRE_NEAR_R, player, around) >= FIRE_NEAR_MAX:
		fire_latch.erase(player)
		return
	var spot := fire_spot_core(victim, FIRE_SPOT_N, shot, func(cx: int, cy: int) -> bool:
		return _stand_blocked(Vector2i(cx, cy)))
	var k := _free_task_slot(player)
	if k < 0:
		return                                  # latch kept
	fire_latch.erase(player)
	var es: Array = [{"a": 0, "b": -1, "counts": [0, 0, FIRE_GUARD_FIREWARRIORS, 0]}]
	for _i in range(3):
		es.append({"a": -1, "b": -1, "counts": [0, 0, 0, 0]})
	fire_jobs += 1
	# R+0 = the spot word (never -1; 0xffff when no cell qualified -- the post
	# goes to half-cell (0xff, 0xff)).
	var sp := Vector2i(spot & 0xff, (spot >> 8) & 0xff)
	allocate_task_at(player, k, TASK_TYPE_GUARD, {"entries": es, "entry": 0,
		"stand": false, "party": [], "gathered": 0, "class": 0, "with_ghosts": 0,
		"spot": sp})
	if log_commands:
		print("AI_FIRE_ALERT p=%d victim=(%d,%d) shot=(%d,%d) post=(%d,%d)"
			% [player, lat["victim"].x, lat["victim"].y, lat["shot"].x, lat["shot"].y, sp.x, sp.y])


func _territory_ready() -> void:
	if territory.size() != PopWorld.CELLS:
		territory.resize(PopWorld.CELLS)


func in_territory(tribe: int, c: Vector2i) -> bool:
	_territory_ready()
	return (territory[PopWorld.wrapc(c.y) * PopWorld.SIZE + PopWorld.wrapc(c.x)]
		& (0x10 << tribe)) != 0


func _territory_radius(tribe: int) -> int:
	if computer_players.has(tribe):
		return int(defence_radius.get(tribe, TERRITORY_DEFAULT))
	return TERRITORY_DEFAULT


# `0x004f6cc0(building, r, clear)`: the cells of the disc, in the engine's
# order, round centre `c` (the cell of the building's POSITION +0x3d/+0x3f,
# `territory_centre`). Held with the class test and the bit by the
# `territory_disc` oracle (test_engine_oracle).
static func disc_cells(c: Vector2i, r: int) -> Array:
	if not TERRITORY_DISCS.has(r):
		r = TERRITORY_DEFAULT
	var tab: Array = TERRITORY_DISCS[r]
	var rows: Array = []
	for k in range(r):
		rows.append(int(tab[k]))
	for k in range(r - 1, 0, -1):
		rows.append(int(tab[k]))
	var out: Array = []
	var y := c.y + 1 - r
	for hw in rows:
		for x in range(c.x - hw, c.x + hw + 1):
			out.append(Vector2i(PopWorld.wrapc(x), PopWorld.wrapc(y)))
		y += 1
	return out


func stamp_disc(c: Vector2i, tribe: int, r: int, clear: bool) -> void:
	_territory_ready()
	var bit := 0x10 << tribe
	for cc in disc_cells(c, r):
		if world != null and not world.is_walkable(cc.x, cc.y):
			continue                         # a byte test of [0x5aa328 + ..] against 1
		var i: int = cc.y * PopWorld.SIZE + cc.x
		if clear:
			territory[i] = territory[i] & ~bit
		else:
			territory[i] = territory[i] | bit


# The disc's centre (DECODED, `0x004f6d10..0x004f6d29`, oracle
# `territory_disc`): `word [building+0x3d] >> 8 & 0xfe` and the same of
# `+0x3f` — the cell of the building's POSITION, which the seat
# (`FUN_00403d50`, Buildings.seat_units) moves off the anchor corner
# `+0x7a/+0x7c` toward the model's draw origin, by up to a cell or two. It
# moves every computer player's territory: DEFEND_BASE's intruder scan, the
# guard and preach spots, and `0x4f3b20`'s "home" (docs/engine/decodes/
# ai_vehicles.md 7.2). A building with no seat record keeps its anchor cell.
func territory_centre(b: Dictionary) -> Vector2i:
	var gx := int(b["gx"])
	var gy := int(b["gy"])
	if buildings != null and buildings.has_method("seat_units") \
			and buildings.has_seat(String(b.get("model", ""))):
		var s: Vector2i = buildings.seat_units(String(b["model"]), int(b.get("angle", 0)), gx, gy)
		return Vector2i((s.x >> 9) & 127, (s.y >> 9) & 127)
	return Vector2i(gx, gy)


# `0x004f6c20` for one tribe, plus `0x00403860` for buildings that have gone.
# Called once per tribe per game turn.
func territory_turn(tribe: int, game_turn: int) -> void:
	if buildings == null:
		return
	_territory_ready()
	# The clears first: a building gone since last turn takes its disc.
	for id in _terr_seen.keys():
		var rec: Array = _terr_seen[id]
		if int(rec[1]) != tribe:
			continue
		if not buildings.items.has(id):
			stamp_disc(rec[0], tribe, int(rec[2]), true)
			_terr_seen.erase(id)
	if ((tribe * 8 + game_turn + TERRITORY_PHASE) & (TERRITORY_PERIOD - 1)) != 0:
		return
	var r := _territory_radius(tribe)
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != tribe:
			continue
		var c := territory_centre(b)
		stamp_disc(c, tribe, r, false)
		_terr_seen[id] = [c, tribe, r]


func base_under_attack(player: int) -> bool:
	return bool(base_attacked.get(player, false))


# 0x004e5b60, the pre-step, as a pure function of the fields it reads (held to
# the exe by test_oracle_brain_prestep over `gamedata/oracle/brain_prestep.json`).
# `flags596` is `player+0x596` (bit 4 = SET_BASE_MARKER issued), `marker_pos` the
# word at marker `+0x5b7`, `radius_5b8` SET_BASE_RADIUS, `latch_5b4` the "base
# has moved" latch, `v36c`/`v36a` its radius and cell, `v5a2` the base word.
# Returns [returned, [slot, type, radius, pos, 0, 0]] ([] when the gate refuses).
static func prestep_core(gate: bool, flags596: int, marker_pos: int,
		radius_5b8: int, latch_5b4: int, v36c: int, v36a: int, v5a2: int,
		slot: int) -> Array:
	if not gate:
		return [0, []]
	var pos := 0
	var radius := 0
	if (flags596 & 0x10) != 0:
		pos = marker_pos & 0xffff
		radius = radius_5b8 & 0xff
	else:
		pos = (v36a if (latch_5b4 & 0xff) != 0 else v5a2) & 0xffff
		radius = 7 if (latch_5b4 & 0xff) == 0 else ((v36c & 0xff) if (v36c & 0xff) != 0 else 1)
	return [1, [slot, TASK_TYPE_DEFEND_BASE, radius, pos, 0, 0]]


func _brain_defend_base(player: int, slot: int) -> bool:
	if not can_allocate(player, TASK_TYPE_DEFEND_BASE):
		return false
	# SET_BASE_MARKER / SET_BASE_RADIUS (`+0x596 & 0x10`, `+0x5b7`, `+0x5b8`),
	# the "base moved" latch, `+0x36a` and `+0x36c` (R.6) all feed the
	# arguments. DEFEND_BASE never reads them (its state 0 copies them and
	# nothing looks again); they are kept on the task for the record.
	var latched := base_latch.has(player)
	var f596 := 0x10 if base_marker.has(player) else 0
	var mpos := gather_pos_word(_marker_cell(int(base_marker[player]))) \
		if base_marker.has(player) else 0
	var r: Array = prestep_core(true, f596, mpos, int(base_radius.get(player, 0)),
		1 if latched else 0,
		int(base_r36c.get(player, 0)),
		gather_pos_word(base_latch[player]) if latched else 0,
		gather_pos_word(_home_5a2(player)), slot)
	var a: Array = r[1]
	allocate_task_at(player, slot, TASK_TYPE_DEFEND_BASE,
		{"tribe_i": 0, "kind": 0, "radius": int(a[2]), "pos": int(a[3])})
	return true


func allocate_task_at(player: int, slot: int, type: int, fields := {}) -> void:
	var t: Dictionary = {"type": type, "state": 0}
	for k in fields:
		t[k] = fields[k]
	if not tasks.has(player):
		var row: Array = []
		row.resize(CP_TASK_SLOTS)
		tasks[player] = row
	tasks[player][slot] = t
	task_allocs_taken += 1


# `0x004f3f20`: a DEFEND task already aimed within 5 cells of this thing.
func _covered_by_defence(player: int, c: Vector2i) -> bool:
	for t in tasks.get(player, []):
		if t != null and int(t.get("type", -1)) == TASK_TYPE_DEFEND:
			if cell_dist2(Vector2i(t.get("target", Vector2i(-999, -999))), c) <= DEFEND_COVER_D2:
				return true
	return false


# `0x004f8e10` — one enemy tribe's list per call. 0xd/0xc a person/building
# found, 0xf go on, 2 the scan is over.
func _defend_scan(player: int, t: Dictionary) -> int:
	while true:
		if int(t["kind"]) > 1:
			return 2
		var tribe := int(t["tribe_i"])
		var looked := false
		# 0x4f8e64: the own tribe and an ally (0x4f6800) are skipped.
		if tribe != player and not Alliances.allied(player, tribe):
			looked = true
			if int(t["kind"]) == 0 and people != null:
				for p in people.list:
					if int(p.get("owner", -1)) != tribe or bool(p.get("dead", false)):
						continue
					var c := _cell_of(p)
					if not in_territory(player, c):
						continue
					if PopSpy.appears(p, player):
						# 0x004f8e10 -> 0x004de7b0: a spy who passes for OUR
						# tribe is SKIPPED as a target and rolls the sighting
						# instead (docs/engine/decodes/spy.md 3).
						_spy_sighting_roll(player, p, c)
						continue
					if int(p.get("invisible_turns", 0)) > 0:
						continue
					if _covered_by_defence(player, c):
						continue
					t["found"] = c
					t["found_ref"] = p
					t["tribe_i"] = tribe + 1
					_defend_scan_wrap(t)
					return 0xd
			elif int(t["kind"]) == 1 and buildings != null:
				for id in buildings.items:
					var b: Dictionary = buildings.items[id]
					if int(b.get("owner", -1)) != tribe:
						continue
					var bc := Vector2i(int(b["gx"]), int(b["gy"]))
					if not in_territory(player, bc) or _covered_by_defence(player, bc):
						continue
					t["found"] = bc
					t["found_ref"] = b
					t["tribe_i"] = tribe + 1
					_defend_scan_wrap(t)
					return 0xc
		t["tribe_i"] = tribe + 1
		var wrapped := _defend_scan_wrap(t)
		if looked or wrapped:
			return 0xf if int(t["kind"]) <= 1 else 2
	return 2


# The spy sighting roll (`0x004f8e10`, sole caller of `0x004f35b0` at
# 0x004f8fad), once per DEFEND_BASE visit to that spy, on the shared RNG:
#     if rand % 100 < attr[SPY_DISCOVER_CHANCE]              ; byte 0x960812 + 48p
#        or attr[ENEMY_SPY_MAX_STAND] < spy[+0x87]           ; byte 0x960802 + 48p
#            0x004f35b0(player, spy cell, 1)  -> 3x3 unmask sweep
# The `rand` is drawn FIRST and always (C evaluates the left operand), so the
# stream advances whether or not the boredom clause would have decided.
# `+0x87` is the idle boredom counter, `stand.bored` (sim/Idle.gd).
const ATTR_SPY_DISCOVER_CHANCE := 40
const ATTR_ENEMY_SPY_MAX_STAND := 24
var spy_sightings := 0


func _spy_sighting_roll(player: int, spy: Dictionary, c: Vector2i) -> bool:
	var roll := int(rng_next()) % 100
	var bored := int((spy.get("stand", {}) as Dictionary).get("bored", 0))
	if roll < attrib_of(player, ATTR_SPY_DISCOVER_CHANCE) \
			or attrib_of(player, ATTR_ENEMY_SPY_MAX_STAND) < bored:
		spy_sightings += 1
		PopSpy.sighting_sweep(player, c.x, c.y, 1,
			func(x: int, y: int): return people.at_cell(x, y),
			func(a: int, b: int) -> bool: return Alliances.allied(a, b),   # 0x4f365e
			PopPerson.FLAG2_INVISIBLE)
		return true
	return false


func _defend_scan_wrap(t: Dictionary) -> bool:
	if int(t["tribe_i"]) >= 4:                # `[0x96eac0]`, the tribe count
		t["tribe_i"] = 0
		t["kind"] = int(t["kind"]) + 1
		return true
	return false


# The AI's spy parts (docs/engine/decodes/spy.md 3, built 2026-10-21):
#  * DEFEND_BASE's per-enemy sweep SKIPS a person with Spy.appears(p, me) and
#    rolls the sighting instead (`_spy_sighting_roll` above);
#  * the ten-nearest-enemies filter (`_enemy_person`, 0x4f5950), the per-spell
#    aim (`spell_aim`, 0x4f4680) and the aim cell score (`_cell_score`,
#    0x4f45c0) treat such a spy as not an enemy (score -1);
#  * GIVE_UP_AND_SULK ON (op 1221, 0x48e6cb -> 0x41ca10) unmasks every spy of
#    the player (`give_up_and_sulk`, which also does 0x41ca10's vehicle exits,
#    angel-health and hypnosis rolls and the shaman-soul destruction).
func _tick_defend_base(player: int, slot: int, t: Dictionary) -> void:
	match int(t.get("state", 0)):
		0:
			t["state"] = 2
			t["hit"] = false
			_tick_defend_base(player, slot, t)
		2:
			var r := _defend_scan(player, t)
			if r == 2:
				t["state"] = 3
			elif r == 0xc or r == 0xd:
				t["hit"] = true
				t["state"] = 3
		3:
			if bool(t.get("hit", false)):
				if attrib_of(player, ATTR_MAX_DEFENSIVE_ACTIONS) != 0:
					base_attacked[player] = true
				var s2 := _free_task_slot(player)
				if s2 >= 0 and can_allocate(player, TASK_TYPE_DEFEND):
					var c: Vector2i = t["found"]
					allocate_task_at(player, s2, TASK_TYPE_DEFEND, {
						"target": c, "target_ref": t.get("found_ref", null),
						"party": [], "gathered": 0, "class": 0, "first": true,
						"retry": true})
					var d: Dictionary = tasks[player][s2]
					_defend_count(player, d, c)
					if int(d["enemies"]) == 0:
						free_task(player, s2)
						defend_outcomes["no-enemy"] = int(defend_outcomes.get("no-enemy", 0)) + 1
					elif log_commands:
						print("AI_DEFEND p=%d intruder at (%d,%d) want w=%d fw=%d pr=%d"
							% [player, c.x, c.y, int(d["want_warrior"]),
								int(d["want_fw"]), int(d["want_preacher"])])
			else:
				base_attacked[player] = false
				_start_patrol(player)              # R.5: a clean sweep sends out a patrol
			t["state"] = 5
		_:
			free_task(player, slot)


const ATTR_DONT_AUTO_TRAIN_PREACHERS := 46
const BUILDING_TEMPLE := 5
var auto_trained_preachers := 0


# `0x004f4030(player, task, pos, 4, 1)`.
func _defend_count(player: int, d: Dictionary, c: Vector2i) -> void:
	var nb := 0
	var nw := 0
	var nf := 0
	var np := 0
	var total := 0
	if people != null:
		for p in people.in_box(c.x, c.y, DEFEND_COUNT_R):
			var o := int(p.get("owner", -1))
			if o < 0 or o >= 4 or o == player or bool(p.get("dead", false)):
				continue
			if Alliances.allied(player, o):      # 0x4f4107
				continue
			# `+0x11 & 0x10` (invisible) is skipped (0x4f4119); the class jump
			# table 0x4f42a0 maps 2 brave and 5 spy -> +0x12, 3 warrior and
			# 7 shaman -> +0x14, 4 preacher -> +0x18, 6 firewarrior -> +0x16,
			# and ANY other subtype still counts into the total +0x22 (`ja
			# 0x4f4149`).
			if int(p.get("invisible_turns", 0)) > 0 \
					or (int(p.get("flags2", 0)) & PopPerson.FLAG2_INVISIBLE) != 0:
				continue
			match int(p.get("subtype", 0)):
				2, 5: nb += 1
				3, 7: nw += 1
				4: np += 1
				6: nf += 1
			total += 1
	# DONT_AUTO_TRAIN_PREACHERS (attribute 46) and the preacher top-up, DECODED
	# (WP06-03, `0x004f41a0..0x004f4229`, only when the last argument is 1 and
	# preachers were counted): with no preachers of our own (`player+0xa2f`) the
	# firewarrior count `+0x16` GAINS the preacher count (an add of cx to +0x16,
	# the preacher count `+0x18` itself is left as it is), or with no
	# firewarriors either (`+0xa33`) the TOTAL `+0x22` is zeroed. Then, unless
	# attribute 46 (`byte [0x960818 + 48*tribe]`) is set, if theirs > ours:
	# n = max(0, theirs - ours - 0x4f2ac0(player, 5, -1)) * 2, capped by
	# max(0, braves (`+0xa2b`) - 10), and n > 0 trains n preachers now
	# (`0x004e6640(player, n, 4)`).
	if np > 0:
		var own_pr := _count_subtype(player, PopPerson.M_PERSON_RELIGIOUS)
		var own_fw := _count_subtype(player, PopPerson.M_PERSON_SUPER_WARRIOR)
		var theirs := np
		if own_pr == 0:
			if own_fw > 0:
				nf += np
			else:
				total = 0
		if theirs > own_pr and attrib_of(player, ATTR_DONT_AUTO_TRAIN_PREACHERS) == 0:
			var short := maxi(0, theirs - own_pr - _walking_to_train(player, BUILDING_TEMPLE, -1)) * 2
			var braves := maxi(0, _count_subtype(player, PopPerson.M_PERSON_BRAVE) - 10)
			var want := mini(braves, short)
			if want > 0:
				train_people_now(player, [{"value": want, "raw": want, "kind": "value"},
					{"value": PopPerson.M_PERSON_RELIGIOUS, "raw": PopPerson.M_PERSON_RELIGIOUS,
					"kind": "value"}])
				auto_trained_preachers += want
	d["enemies"] = total
	d["want_brave"] = 0
	d["want_warrior"] = ((nb >> 2) + nw) * 133 / 100
	d["want_fw"] = nf * 133 / 100
	d["want_preacher"] = ((nf + nw) >> 2) + np * 133 / 100


const DEFEND_CLASSES := [
	["want_brave", PopPerson.M_PERSON_BRAVE],
	["want_warrior", PopPerson.M_PERSON_WARRIOR],
	["want_fw", PopPerson.M_PERSON_SUPER_WARRIOR],
	["want_preacher", PopPerson.M_PERSON_RELIGIOUS],
]


# docs/engine/decodes/cant_get_there.md 5.2: a computer player's DEFEND and ATTACK
# executors drop a party member who is LOST (`0x004f39f0`: state 0x21 and sub 3, or
# sub 2 with a8 > 4): `0x004f2440(p, 0)` releases him from the task, `0x00436ca0`
# clears his queue, `0x004e9b40` and his default state -- with no command he
# stands jobless where he is. The party list is the claim here.
func _drop_lost_members(player: int, t: Dictionary) -> void:
	var party = t.get("party", null)
	if not (party is Array) or (party as Array).is_empty():
		return
	for p in (party as Array).duplicate():
		if p is Dictionary and PopCGT.is_lost(p):
			(party as Array).erase(p)
			RouteProbe.clear_no_vehicles(p)       # 0x4f2440(p, 0)
			if release_party.is_valid():
				release_party.call(player, [p])
			PersonCommands.clear(p)
			p["ordered"] = false
			p.erase("ai_goal")
			AIVehicleTasks.reset_lost_person(self, p)
			lost_dropped += 1


var lost_dropped := 0


func _tick_defend(player: int, slot: int, t: Dictionary) -> void:
	_drop_lost_members(player, t)             # 0x004c6446
	var st := int(t.get("state", 0))
	if st < 3:
		var ref = t.get("target_ref", null)
		if ref is Dictionary and (bool(ref.get("dead", false))
				or (ref.has("id") and buildings != null
					and buildings.get_building(int(ref["id"])) == null)):
			t["state"] = 7
			st = 7
	match st:
		0:
			t["state"] = 2
			_tick_defend(player, slot, t)
		2:
			# 0x4c5ffc: `0x004f63a0` — the setup runs only once the attention
			# lock is held; refused, the job waits in state 2.
			if not attention_take(player, slot, t):
				return
			t["gathered"] = 0
			_defend_blast(player, t)
			t["class"] = 0
			t["state"] = 3
		3:
			_defend_gather(player, t)
			if int(t["state"]) == 7:
				attention_release(player, slot)          # 0x4c6272: nobody gathered
		4:
			t["state"] = 5
		5:
			_defend_dispatch(player, t, Vector2i(t["target"]))
			attention_release(player, slot)              # 0x4c6320
			t["state"] = 6
		6:
			_defend_fight(player, t)
		_:
			defend_outcomes["done"] = int(defend_outcomes.get("done", 0)) + 1
			_task_end(player, slot)                      # 0x4c661f: 0x004f6840 + free


# DEFEND_BASE state 5 (0x004c62a0..0x004c634d). `FUN_004f5d30` on a copy of
# the target word T+0x10 — true when its cell is standable (FUN_00518200(pos,
# 0) == 0) or one of the 24 spiral cells round it is (0x49c890(w, k, 0)) —
# decides the PREACHERS: a command-3 ring to the ORIGINAL target word
# (0x435730(p, 3, 0, T+0x10); the nudged copy only answers the test),
# dispatched to the parked subtype 4 (0x4359b0(p, 4, -1, -1)) and those
# un-parked (0x41b180(p, 0xe, 4, -1, -1)). Then every one still parked gets
# the 0x13 ring, radius 8 on both axes (0x435730(p, 0x13, 0x808, T+0x10),
# 0x4359b0(p, -1, -1, -1)); the lock goes and all are un-parked (0x418ce0).
# So on a sea target the preachers attack with the rest.
func _defend_dispatch(player: int, t: Dictionary, target: Vector2i) -> void:
	if target.x < 0:
		return
	var members := _attack_members(player, t)
	for p in members:
		p["ai_goal"] = target
	if not order_ring.is_valid():
		_attack_move(player, t, target, "defend")
		return
	var rest: Array = []
	var preachers: Array = []
	for p in members:
		if int(p.get("subtype", 0)) == PopPerson.M_PERSON_RELIGIOUS:
			preachers.append(p)
		else:
			rest.append(p)
	if defend_sea_ok(target):
		var cc := PersonCommands.command_point(target)
		order_ring.call(player, preachers, Vector2i(-1, -1), [PersonCommands.new_command(
			PersonCommands.CMD_MOVE, {"x": cc.x, "y": cc.y})])
	else:
		rest.append_array(preachers)
	order_ring.call(player, rest, Vector2i(-1, -1), [attack_area_cmd(target, ASSAULT_RADIUS)])


# `FUN_004f5d30`'s answer (0x4f5d30..0x4f5e48): the cell standable, else the
# first of the 24 spiral cells round it that is; none -> false.
func defend_sea_ok(c: Vector2i) -> bool:
	if stand_code(c) == 0:
		return true
	for k in range(24):
		var o := spiral_off(k)
		if stand_code(Vector2i(PopWorld.wrapc(c.x + o.x), PopWorld.wrapc(c.y + o.y))) == 0:
			return true
	return false


# 0x004c601e..0x004c6094
func _defend_blast(player: int, t: Dictionary) -> void:
	if attrib_of(player, ATTR_SHAMEN_BLAST) == 0:
		return
	var cost := _spell_cost_of(2)
	if cost < 0 or not mana_of.is_valid():
		return
	if float(mana_of.call(player)) * float(_max_mana()) <= float(cost + DEFEND_BLAST_MARGIN):
		return
	var sh := _shaman_of(player)
	if not _shaman_can_cast(player, sh):
		return
	var at: Vector2i = t["target"]
	if not _spell_in_range(sh, at, 2):
		return
	_attack_cast(player, t, 2, at)


# 0x004c60a9: one non-empty class a step, then the top-up round.
func _defend_gather(player: int, t: Dictionary) -> void:
	while int(t["class"]) < DEFEND_CLASSES.size():
		var k := int(t["class"])
		t["class"] = k + 1
		var key: String = DEFEND_CLASSES[k][0]
		var want := mini(int(t.get(key, 0)), ATTACK_PARTY_MAX)
		if want <= 0:
			continue
		var got: Array = _collect_people(player, int(DEFEND_CLASSES[k][1]), want, t["party"])
		t["gathered"] = int(t["gathered"]) + got.size()
		# 0x004c61b2: braves, warriors and preachers count down what they
		# got; the FIREWARRIOR arm ADDS it (0x004c61da) — the engine's own
		# sign, kept.
		if key == "want_fw":
			t[key] = int(t[key]) + got.size()
		else:
			t[key] = int(t[key]) - got.size()
		return
	# 0x004c61e3: every class has had its step.
	if bool(t.get("retry", false)):
		var left := int(t["want_brave"]) + int(t["want_warrior"]) \
			+ int(t["want_fw"]) + int(t["want_preacher"])
		if left != 0:
			t["class"] = 0
			t["want_brave"] = 0
			t["want_preacher"] = 0
			if int(t["want_fw"]) == 0:
				t["want_fw"] = left
				return
			if int(t["want_warrior"]) == 0:
				t["want_warrior"] = left
				return
		t["retry"] = false
	if int(t["gathered"]) > 0:
		t["state"] = 4
	else:
		t["state"] = 7


# 0x004c635e
func _defend_fight(player: int, t: Dictionary) -> void:
	var scan := _enemy_scan(player, Vector2i(t["target"]))
	var members := _attack_members(player, t)
	if members.is_empty():
		t["state"] = 7
		return
	for p in members:
		if bool(t.get("first", true)) and _member_fighting(p):
			t["first"] = false
			t["target"] = _cell_of(p)
			for q in members:
				_attack_move_one(player, q, Vector2i(t["target"]), "rally")
		if not _member_idle(p):
			continue
		var goal := Vector2i(-1, -1)
		if not (scan["persons"] as Array).is_empty():
			goal = _cell_of(scan["persons"][0])
		elif not (scan["buildings"] as Array).is_empty():
			var b: Dictionary = scan["buildings"][0]
			goal = Vector2i(int(b["gx"]), int(b["gy"]))
		if goal.x >= 0:
			_attack_move_one(player, p, goal, "engage")
	if (scan["persons"] as Array).is_empty() and (scan["buildings"] as Array).is_empty():
		var home := _base_cell(player)
		for p in members:
			_attack_move_one(player, p, home, "home")
		t["state"] = 7


# --- BUILD_DRUM_TOWER (1082), BUILD_AT (1107), TRAIN_PEOPLE_NOW (1095) ------
#
# Three script commands that feed executors this seam already runs.
#
# BUILD_DRUM_TOWER x y -> `0x004e5530(player, x, y)` and BUILD_AT x y type ->
# `0x004e54e0`: take a free slot (NO gate — neither calls `0x004627f0`) and
# allocate CONSTRUCT with the building (4 for the tower), the operands as a
# POSITION — x and y are the two bytes of a position word, half-cells, in
# level-file coordinates — and arg3 = 1. CONSTRUCT's state 0 makes that
# position the spiral's origin; arg3 = 1 also stops a drum tower being moved
# to the base marker (`0x004c6ec4`).
#
# TRAIN_PEOPLE_NOW n type -> `0x004e6640(player, n, type)`: a free slot, someone
# to send (free people `0x004f67b0` + people on a building order `0x004f6730`
# non-zero), the type's training hut (warrior 3 -> 7, preacher 4 -> 5, spy 5 ->
# 6, firewarrior 6 -> 8, table 0x004e66cc), the tribe's first FINISHED one of
# those (`0x004f36d0`), and TRAIN with n as its count.
const CMD_BUILD_DRUM_TOWER := 1082
const CMD_BUILD_AT := 1107
const CMD_TRAIN_PEOPLE_NOW := 1095
const TRAIN_NOW_HUT := {3: 7, 4: 5, 5: 6, 6: 8}
var _last_build_outcome := ""


func build_at_cmd(player: int, args: Array, building: int) -> String:
	var need := 2 if building >= 0 else 3
	if args.size() < need:
		return "short-args"
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	var hx := int(args[0].get("value", 0))
	var hy := int(args[1].get("value", 0))
	if building < 0:
		building = int(args[2].get("value", 0))
	var c := Vector2i(PopWorld.wrapc(((hx & 0xfe) >> 1) + cell_shift.x),
		PopWorld.wrapc(((hy & 0xfe) >> 1) + cell_shift.y))
	allocate_task_at(player, slot, TASK_TYPE_CONSTRUCT, {"building": building,
		"pos": c, "arg3": 1})
	if log_commands:
		print("AI_BUILD_AT p=%d building=%d at (%d,%d) slot=%d" % [player, building, c.x, c.y, slot])
	return "task%d" % slot


func train_people_now(player: int, args: Array) -> String:
	if args.size() < 2:
		return "short-args"
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	if _free_people_count(player) + _building_order_count(player) == 0:
		return "nobody"
	var n := int(args[0].get("value", 0))
	var ptype := int(args[1].get("value", 0))
	if not TRAIN_NOW_HUT.has(ptype):
		return "no-hut-type"
	var b := _finished_building_of(player, int(TRAIN_NOW_HUT[ptype]))
	if b.is_empty():
		return "no-hut"
	allocate_task_at(player, slot, TASK_TYPE_TRAIN, {"building": int(b["id"]),
		"want_arg": n})
	return "task%d" % slot


# `0x004f6730`: people standing by on a building order (command 6) — here, on
# a construction crew.
func _building_order_count(player: int) -> int:
	var n := 0
	if people == null or construction == null:
		return 0
	for p in people.list:
		if int(p.get("owner", -1)) == player and int(p.get("plan", -1)) >= 0 \
				and construction.get_plan(int(p["plan"])) != null:
			n += 1
	return n


# --- GUARD (type 0x18) — MARKER_ENTRIES' job, `0x004cedd0` -------------------
#
# Decoded 2026-10-03. MARKER_ENTRIES (`0x00490440` -> `0x004e6550`) takes a
# free slot — no gate — and fills a type-0x18 job with up to four entries, each
# two markers and four head counts (braves, warriors, firewarriors,
# preachers), copied out of the SET_MARKER_ENTRY table; byte +0x2a is the
# one-shot ONLY_STAND_AT_MARKERS flag (token 1117, `+0x596 & 0x800`, cleared by
# the handler afterwards). The executor then works the entries ONE AT A TIME:
#
#   0  people already posted there (`0x004f3880`: our people whose current
#      order targets marker A's or B's cell) are taken off the counts —
#      braves first, then warriors, firewarriors, preachers; enough already
#      -> 6. Else state 2 and on into it: the attention lock
#      `0x004f5c80(player, task, 3)` (0x4ceef6) -> 3, else wait in 2.
#   3  gather one non-empty class a step, nearest marker A first
#      (`0x004f8490(p, s, s, -1, 1, A, 0x40, count)` -- 0x40 is FLAGS, not a
#      radius: drum-tower crews are refused and only the FREE or the
#      AI-ordered are taken, so a guard already posted elsewhere stays put);
#      with ONLY_STAND they are put in group 99 (`+0xaf = 0x63`), which no
#      gather ever counts as free. Anyone -> 4; nobody -> 6.
#      docs/engine/decodes/guard_gather.md.
#   4  one step -> 5
#   5  ONLY_STAND: into the building on marker A if there is one (command 8),
#      else to the marker (command 3). Otherwise: with a marker B, patrol
#      between the two (command 0xb, area 0x606, to A then B); with none, walk
#      to marker A and hold there (command 3, preachers also 0xb). Drop the
#      lock -> 6
#   6  release (0x004f6840, which drops the lock if it is still held); the
#      next entry with a marker A -> 0; none left -> free.
#
# The guard-area order's walkable test 0x43d960 (`& 0x604`, NO_ENTRY included)
# is GuardOrder.walkable_43d960, wired by Main (`_guard_walkable`).
# The patrol is real: state 5 hands the party to `order_guard`
# (Main._ai_order_guard -> sim/GuardOrder.gd), which queues 0xb at A then B.
# Only ONLY_STAND without a building, or a bare seam with no game, falls back
# to walking to A and holding. (Group 99 and the gather's flags: guard_gather.md.)
#
# GUARD_AT_MARKER <m> <c1..c4> <mode> (token 1083) and GUARD_BETWEEN_MARKERS
# <a> <b> <c1..c4> <mode> (1084) are the same job built straight from the
# operands (arm 0x004929c0 with 1 / 2 markers, worker 0x004e6470): one entry
# {a, b or -1, the four class counts each clamped 0..100}, the other three
# entries 0xffff, and the allocator's first argument = the mode word —
# GUARD_NORMAL (0x43f) -> 0, GUARD_WITH_GHOSTS (0x440) -> 1, anything else
# the EVALUATED value of the third count (a load of the local at [esp+0x10] at 0x00492afd --
# the local that count was stored in; it is not an uninitialised local, as this
# comment used to say). `guard_mode_word` below returns it. The flag is stored
# and not read by this seam's executor until GuardOrder lands.

const TASK_TYPE_GUARD := 0x18
# The gather flags state 3 passes (the argument 0x40 at 0x4cf010): drum-tower crews
# excluded, and none of 1/2/4 - so only the free or the AI-ordered are taken.
const GUARD_GATHER_FLAGS := 0x40
# `0x4f2440(person, 0x63)` at 0x4cf06d: an ONLY_STAND guard's +0xaf. No task
# slot is 99 (slots are 1..10), so nothing releases him but
# CLEAR_STANDING_PEOPLE (1116, `0x4f2520(player, 0x63)` at 0x48d463).
const GUARD_GROUP := 0x63
const CMD_CLEAR_STANDING_PEOPLE := 1116
const CMD_ONLY_STAND_AT_MARKERS := 1117
const CMD_GUARD_AT_MARKER := 1083
const CMD_GUARD_BETWEEN_MARKERS := 1084
const T_GUARD_NORMAL := 0x43f
const T_GUARD_WITH_GHOSTS := 0x440
const GUARD_CLASSES := [PopPerson.M_PERSON_BRAVE, PopPerson.M_PERSON_WARRIOR,
	PopPerson.M_PERSON_SUPER_WARRIOR, PopPerson.M_PERSON_RELIGIOUS]
var _only_stand: Dictionary = {}
var _last_guard_outcome := ""
var guard_watch := false              # Main --guard-watch: print AI_GUARD postings
var guard_outcomes: Dictionary = {}


func start_guard(player: int, entries: Array, ghosts := 0, spot = null) -> String:
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"                      # 0x004e6569
	var es: Array = []
	for e in entries:
		es.append({"a": int(e["a"]), "b": int(e["b"]),
			"counts": (e["counts"] as Array).duplicate()})
	var fields := {"entries": es, "entry": 0,
		"stand": bool(_only_stand.get(player, false)), "party": [],
		"gathered": 0, "class": 0, "with_ghosts": ghosts}
	if spot is Vector2i:
		fields["spot"] = spot
	allocate_task_at(player, slot, TASK_TYPE_GUARD, fields)
	return "task%d" % slot


# `0x004e6470` via the arm `0x004929c0`: GUARD_AT_MARKER (one marker) and
# GUARD_BETWEEN_MARKERS (two), the counts clamped to 0..100 one by one.
func guard_at_markers(player: int, args: Array, between: bool) -> String:
	var need := 7 if between else 6
	if args.size() < need:
		return "bad-args"
	var i := 0
	var a := _arg_value(args, i)
	i += 1
	var b := -1
	if between:
		b = _arg_value(args, i)
		i += 1
	var counts: Array = []
	for k in range(4):
		counts.append(clampi(_arg_value(args, i + k), 0, 100))
	var ghosts := 1 if guard_mode_word(args, i + 4, i + 2) == 1 else 0
	var es: Array = [{"a": a, "b": b, "counts": counts}]
	for _k in range(3):
		es.append({"a": -1, "b": -1, "counts": [0, 0, 0, 0]})
	return start_guard(player, es, ghosts)


# The mode word the allocator receives (0x00492afd): GUARD_NORMAL -> 0,
# GUARD_WITH_GHOSTS -> 1, anything else -> the third count's evaluated value
# (UNclamped: the clamp is applied to the copy stored in the task).
func guard_mode_word(args: Array, mode_i: int, third_count_i: int) -> int:
	var w := int(args[mode_i].get("raw", args[mode_i].get("value", 0)))
	if w == T_GUARD_NORMAL:
		return 0
	if w == T_GUARD_WITH_GHOSTS:
		return 1
	return _arg_value(args, third_count_i)


func _marker_cell(id: int) -> Vector2i:
	if id < 0 or id >= markers.size():
		return Vector2i(-1, -1)
	return markers[id]


# `0x004f3880`: our people whose current order points at either marker.
func _count_on_post(player: int, a: Vector2i, b: Vector2i) -> int:
	var n := 0
	if people == null:
		return 0
	for p in people.list:
		if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
			continue
		var goal = p.get("ai_goal", null)
		if not (goal is Vector2i):
			if p.has("ox"):
				goal = Vector2i(int(p["ox"]), int(p["oy"]))
			else:
				continue
		if goal == a or (b.x >= 0 and goal == b):
			n += 1
	return n


func _tick_guard(player: int, slot: int, t: Dictionary) -> void:
	var entries: Array = t["entries"]
	var e: Dictionary = entries[int(t["entry"])]
	var a := _marker_cell(int(e["a"]))
	var b := _marker_cell(int(e["b"]))
	# The under-fire alert's job carries an explicit cell (`R+0`, never -1): the
	# executor's state 5 uses it in place of marker A (combat.md 22.7). Marker A
	# is id 0, a placeholder that still decides state 0's discount and state 3's
	# nearest-first ranking, so `a` is marker 0's cell — whatever the level's
	# table holds there. The table is the header's 256 two-byte records
	# (`0x0089b7a5`, LevelHeader.OFF_MARKERS), always present, so marker 0
	# always has a cell (an unset one is the zero bytes, cell (0, 0)); there is
	# no fallback to the spot in the engine and none here.
	var spot := Vector2i(-1, -1)
	if t.has("spot"):
		var sw: Vector2i = t["spot"]
		spot = Vector2i((sw.x >> 1) & 127, (sw.y >> 1) & 127)
	var counts: Array = e["counts"]
	match int(t.get("state", 0)):
		0:
			t["gathered"] = 0
			t["class"] = 0
			t["party"] = []
			var here := _count_on_post(player, a, b)
			var want := 0
			for c in counts:
				want += int(c)
			if a.x < 0 or want <= here:
				t["state"] = 6
				return
			for k in range(4):                 # 0x004cee8a..0x004ceef0
				var take := mini(here, int(counts[k]))
				counts[k] = int(counts[k]) - take
				here -= take
			# State 0 set the state word to 2 at its top and runs on into
			# state 2's arm (0x4ceef2) in the same step.
			t["state"] = 2
			if attention_take(player, slot, t):          # 0x004f5c80(.., 3)
				t["state"] = 3
		2:
			if attention_take(player, slot, t):          # 0x4ceef6
				t["state"] = 3
		3:
			if int(t.get("with_ghosts", 0)) == 1:
				# GUARD_WITH_GHOSTS (0x4cef12: a dword compare of +0x32 with 1, combat.md
				# 21.4): in ONE step take the player's existing Ghost Army ghosts,
				# of ANY class, from anywhere on the map, until the gathered count
				# reaches the SUM of the four counts; then straight to 4.
				var sum := 0
				for c in counts:
					sum += int(c)
				for q in people.list:
					if int(t["gathered"]) >= sum:
						break
					if int(q.get("owner", -1)) != player or bool(q.get("dead", false)):
						continue
					if (int(q.get("flags2", 0)) & PopPerson.FLAG2_GHOST) == 0:
						continue
					if not _ghost_waiting(q):
						continue
					# The count goes up even for a ghost another job already holds
					# (`0x4cef68` is before the `+0x0e & 0x10` test at `0x4cef6c`);
					# only an unmarked one is taken into the party (and parked).
					t["gathered"] = int(t["gathered"]) + 1
					if not _in_any_party(player, q):
						(t["party"] as Array).append(q)
				t["state"] = 4
				return
			while int(t["class"]) < GUARD_CLASSES.size():
				var k := int(t["class"])
				t["class"] = k + 1
				var want := mini(int(counts[k]), ATTACK_PARTY_MAX)
				if want <= 0:
					continue
				# `0x4cf00a..0x4cf01a`: 0x4f8490(p, s, s, -1, 1, marker A, 0x40,
				# count): only the FREE (a flag-8 state and +0xaf == 0) or the
				# AI-ordered, never a drum tower's crew. So a guard already
				# posted elsewhere (on his 0xb/0x19 order, or in group 99) stays
				# where he is (docs/engine/decodes/guard_gather.md).
				var got: Array = _collect_people(player, int(GUARD_CLASSES[k]),
					want, t["party"], a, false, GUARD_GATHER_FLAGS)
				t["gathered"] = int(t["gathered"]) + got.size()
				for q in got:
					# `0x4cf042..0x4cf05b`: unless locked, parked in state 0xe
					# for the dispatch (step 5 un-parks the player, 0x4cf239);
					# a locked one jumps to the group test (a not-equal jump to 0x4cf064).
					park_person(q)
					if bool(t.get("stand", false)):
						q["ai_claim"] = GUARD_GROUP     # `0x4cf064..0x4cf06d`
				return
			t["state"] = 4 if int(t["gathered"]) > 0 else 6
		4:
			t["state"] = 5
		5:
			var to := spot if spot.x >= 0 else a
			var bid := _building_at_cell(a) if bool(t.get("stand", false)) else -1
			if bid >= 0 and order_persons_into.is_valid():
				order_persons_into.call(player, _attack_members(player, t), bid)
			elif bool(t.get("stand", false)) or order_guard.is_null():
				# ONLY_STAND_AT_MARKERS without a building (command 3 to the marker),
				# or no game to take the order (a bare seam): the old walk-and-hold.
				_attack_move(player, t, to, "guard")
			else:
				# `0x4cf0c5..`: with a marker B, 0xb at A then 0xb at B (queue slots
				# 0 and 1); with B == -1 (or the alert's explicit cell), command 3 to
				# the cell for the PREACHERS only (ring 1 dispatched to subtype 4,
				# 0x4cf163..0x4cf189), then a lone 0xb at the cell for the rest
				# (ring 2, 0x4cf19a..) (combat.md 21.6 / 22.2; corrected 2026-11-14).
				var members := _attack_members(player, t)
				for q in members:
					q["ai_goal"] = to
				order_guard.call(player, members, to, b, b.x < 0)
			# Every arm ends `0x4359b0` (the ring dispatch) then `0x418ce0(player,
			# 0xe)`: the player's parked people back to their own state, now
			# holding the commands just handed out (0x4cf130 / 0x4cf1b4 / ..).
			unpark_all(player)
			guard_outcomes["posted"] = int(guard_outcomes.get("posted", 0)) + 1
			if log_commands or guard_watch:
				var who: Array = []
				for q in _attack_members(player, t):
					who.append("%d/s%d" % [int(q.get("thing", 0)), int(q.get("subtype", 0))])
				print("AI_GUARD p=%d entry=%d marker=%d (%d,%d) party=%d stand=%s %s"
					% [player, int(t["entry"]), int(e["a"]), to.x, to.y,
						_attack_members(player, t).size(), str(bool(t.get("stand", false))),
						" ".join(PackedStringArray(who))])
			attention_release(player, slot)              # 0x4cf13a / 0x4cf1be / 0x4cf23e
			t["state"] = 6
		_:
			# 0x004cf254: release (0x004f6840 drops the lock if this slot holds
			# it), then the next entry or the free.
			attention_release(player, slot)
			var nxt := int(t["entry"]) + 1
			if nxt < entries.size() and int(entries[nxt]["a"]) != -1:
				t["entry"] = nxt
				t["state"] = 0
			else:
				free_task(player, slot)


# A Ghost Army ghost the guard job counts: a state whose flag byte has bit 8
# (`0x5a6f79[state*5] & 8`, FUN_004cedd0 state 3), and - this sim has no
# command-completion states - not walking an order, not fighting, not aboard.
func _ghost_waiting(q: Dictionary) -> bool:
	if int(q.get("held", 0)) != 0 or int(q.get("fight", 0)) != 0:
		return false
	if bool(q.get("ordered", false)) or int(q.get("to_hut", 0)) != 0:
		return false
	# The sim's own idle state (10) stands for the engine's waiting states: this
	# sim has no command-completion states to rest in.
	var st := int(q.get("state", 0))
	return _pf_idle_state(st) or st == PopPerson.idle_state(int(q.get("subtype", 0)))


# (player, persons, cell_a, cell_b, walk_first) -> int. Main: 0xb orders for the
# GUARD job (sim/GuardOrder.gd). `cell_b.x < 0` means no second marker, and then
# `walk_first` queues command 3 ahead of the guard order (preachers only walk).
var order_guard: Callable = Callable()


func _building_at_cell(c: Vector2i) -> int:
	if buildings == null or c.x < 0:
		return -1
	var bc := _building_cells()
	if bc.has(c):
		return int(bc[c]["id"])
	return -1


# --- PREACH (type 0xb) — PREACH_AT_MARKER's job, `0x004c8c50` --------------
#
# Decoded 2026-10-03. PREACH_AT_MARKER m (`0x004f4520`, 47 uses): the marker's
# spot; refused if a preacher of ours is already working it (`0x004f5680`: one
# of our people busy on that cell, or one of our preachers with a current
# order aimed at it); a free preacher (`0x004f7dc0(player, 4, 4, -1, 1, pos,
# 0x47)` — the last operand is a FLAG mask, not a radius); a free slot; the
# type-0xb gate (one at a time, preachers on hand, more than four slots
# free). The job starts at state 4 with mode 0:
#
#   4  the attention lock; the preacher is held (state 0xe) -> 5
#   5  one step -> 6
#   6  mode 0: command 0x13 (area 0x202) then command 0x11, PREACH, on the
#      spot; mode 1 (DEFEND_BASE's preacher defence): command 0x11 alone -> 7
#   7  release, free
#   (the preacher dead or gone, outside states 2 and 3 -> release, free)
#
# Here both commands are one walk to the spot; on arrival the preacher's own
# think (`sim/Preaching.gd`) preaches at whoever comes in range, which is
# what command 0x11 hands it. States 2/3 are DEFEND_BASE's
# USE_PREACHER_FOR_DEFENCE path (R.5, `_patrol_spot`). Both pick their
# preacher with the finder `0x004f7dc0` (docs/engine/decodes/
# free_person_finder.md): PREACH_AT_MARKER with flags 0x47 at 0x4f4555, state
# 3 with `T+0x3a == 0 ? 0x47 : 0x44` at 0x4c8ec4 — and the patrol allocates
# with `T+0x3a = 1` (0x4c5eb4 `push 1`), so the patrol's preacher is found
# with 0x44 (no flag 1 or 2: not a reserved man, not one on a guard/preach
# order).
const TASK_TYPE_PREACH := 0xb
const PREACH_MARKER_FIND_FLAGS := 0x47   # 0x4f4549 the argument 0x47
const PREACH_PATROL_FIND_FLAGS := 0x44   # 0x4c8ec4..0x4c8ecd with T+0x3a = 1
const CMD_PREACH_AT_MARKER := 1074


func preach_at_marker(player: int, m: int) -> String:
	var pos := _marker_cell(m)
	if pos.x < 0:
		return "no-marker"
	if _preach_covered(player, pos):
		return "covered"                      # 0x004f4544
	# 0x4f4555: `0x4f7dc0(player, 4, 4, -1, 1, marker, 0x47)` — the first free
	# preacher within 9 cells of the marker, else the nearest.
	var pr := person_find(player, PopPerson.M_PERSON_RELIGIOUS,
		PopPerson.M_PERSON_RELIGIOUS, -1, 1, pos, PREACH_MARKER_FIND_FLAGS)
	if pr.is_empty():
		return "no-preacher"                  # 0x004f4561
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	if not can_allocate(player, TASK_TYPE_PREACH):
		return "gate"
	allocate_task_at(player, slot, TASK_TYPE_PREACH, {"state": 4, "mode": 0,
		"pos": pos, "preacher": pr, "party": [pr]})
	return "task%d" % slot


# `0x004f5680(player, pos, 1)`.
func _preach_covered(player: int, pos: Vector2i) -> bool:
	if people == null:
		return false
	for p in people.at_cell(pos.x, pos.y):
		if int(p.get("owner", -1)) == player and bool(p.get("ordered", false)):
			return true
	for p in people.list:
		if int(p.get("owner", -1)) != player \
				or int(p.get("subtype", 0)) != PopPerson.M_PERSON_RELIGIOUS:
			continue
		var g = p.get("ai_goal", null)
		if g is Vector2i and g == pos and not bool(p.get("dead", false)):
			return true
	return false


func _tick_preach(player: int, slot: int, t: Dictionary) -> void:
	var st := int(t.get("state", 0))
	if st != 2 and st != 3:
		var pr = t.get("preacher", null)
		if not (pr is Dictionary) or bool(pr.get("dead", false)) \
				or int(pr.get("owner", -1)) != player:
			_task_end(player, slot)          # 0x004c8ca7: 0x004f6840 + free
			return
	match st:
		0:
			t["state"] = 4
			_tick_preach(player, slot, t)
		2:
			# DEFEND_BASE's patrol job (R.5): pick the random spot.
			_patrol_spot(player, t, TASK_TYPE_PREACH)
		3:
			# 0x4c8ede: `0x4f7dc0(player, 4, 4, -1, 1, T+0x36, T+0x3a == 0 ?
			# 0x47 : 0x44)`. Only the patrol reaches state 3 (PREACH_AT_MARKER
			# starts in 4 with its preacher), and it set T+0x3a = 1.
			var fl := PREACH_PATROL_FIND_FLAGS if bool(t.get("patrol", false)) \
				else PREACH_MARKER_FIND_FLAGS
			var who := person_find(player, 4, 4, -1, 1, Vector2i(t["pos"]), fl)
			if who.is_empty():
				t["state"] = 7
			else:
				t["preacher"] = who
				t["party"] = [who]
				t["state"] = 4
				take_claim(player, t, who)
		4:
			# 0x4c8ce3: `0x004f63a0` for every PREACH job, the script's
			# PREACH_AT_MARKER as much as the patrol.
			if not attention_take(player, slot, t):
				return
			t["state"] = 5
		5:
			t["state"] = 6
		6:
			_attack_move(player, t, Vector2i(t["pos"]), "preach")
			attention_release(player, slot)              # 0x4c8f6a
			if log_commands:
				print("AI_PREACH p=%d at (%d,%d)" % [player, t["pos"].x, t["pos"].y])
			t["state"] = 7
		_:
			attention_release(player, slot)
			free_task(player, slot)


# --- DEFEND_BASE's two patrol jobs, R.5 (docs/formats/ai-computer-player.md) ---
#
# `0x4c5cf0` state 3 on a CLEAN sweep starts one when USE_PREACHER_FOR_DEFENCE
# is set: a coin (bit 0 of one shared-RNG word) picks FIREWARRIOR_DEFEND (0xf)
# or PREACH (0xb), through the allocation gate. Both begin in state 2, the
# random spot (`AICores.defend_spot_core`, held to `ai_defend_spot`).
const ATTR_USE_PREACHER_FOR_DEFENCE := 31
const ATTR_DEFENSE_RAD_INCR := 14
const TASK_TYPE_FW_DEFEND := 0xf
var patrol_jobs := {"preach": 0, "fw": 0}
var base_r36c: Dictionary = {}           # player -> byte `+0x36c`, the base radius


func _start_patrol(player: int) -> void:
	if attrib_of(player, ATTR_USE_PREACHER_FOR_DEFENCE) == 0:
		return
	var slot := _free_task_slot(player)
	if slot < 0:
		return
	var coin := int(rng_next()) & 1
	var ty := TASK_TYPE_FW_DEFEND if coin == 0 else TASK_TYPE_PREACH
	if not can_allocate(player, ty):
		return
	allocate_task_at(player, slot, ty, {"state": 2, "patrol": true, "party": []})
	patrol_jobs["fw" if coin == 0 else "preach"] += 1
	if log_commands:
		print("AI_PATROL p=%d job=%s" % [player, "firewarrior" if coin == 0 else "preach"])


func _patrol_spot(player: int, t: Dictionary, kind: int) -> void:
	var home := gather_pos_word(_base_cell(player))
	var r: Array = AICoresScript.defend_spot_core(kind, int(base_r36c.get(player, 0)),
		attrib_of(player, ATTR_DEFENSE_RAD_INCR), home, rng_seed,
		func(cx: int, cy: int) -> int: return stand_code(Vector2i(cx, cy)),
		func(cx: int, cy: int) -> bool: return in_territory(player, Vector2i(cx, cy)),
		func(i: int) -> Vector2i: return spiral_off(i))
	rng_seed = int(r[3])
	t["state"] = int(r[0])
	if int(r[0]) != 2:
		t["spot"] = int(r[1])
		t["pos"] = _word_cell(int(r[1]))


# `0x004df1c0`: a person on a guard order — his current command (queue head)
# is unfinished and a GUARD (0xb) or 0x19.
static func on_guard_order(p: Dictionary) -> bool:
	var h: Dictionary = PersonCommands.head(p)
	return not h.is_empty() and (int(h.get("type", -1)) == 0xb or int(h.get("type", -1)) == 0x19)


# FIREWARRIOR_DEFEND, `0x4c8fe0`.
func _tick_fw_defend(player: int, slot: int, t: Dictionary) -> void:
	match int(t.get("state", 0)):
		0:
			t["state"] = 2
		2:
			_patrol_spot(player, t, TASK_TYPE_FW_DEFEND)
		4:
			if attention_take(player, slot, t):
				t["state"] = 3
		3:
			var n := (_count_subtype(player, PopPerson.M_PERSON_WARRIOR)
				+ _count_subtype(player, PopPerson.M_PERSON_SUPER_WARRIOR)) >> 1
			var m := 0
			if people != null:
				for p in people.list:
					var st := int(p.get("subtype", 0))
					if int(p.get("owner", -1)) == player and not bool(p.get("dead", false)) \
							and (st == PopPerson.M_PERSON_WARRIOR or st == PopPerson.M_PERSON_SUPER_WARRIOR) \
							and on_guard_order(p):
						m += 1
			if n <= m:
				t["state"] = 7
				return
			var who := person_find(player, 6, 3, -1, 1, Vector2i(t["pos"]), 0x44)
			if who.is_empty():
				t["state"] = 7
			else:
				t["target_ref"] = who
				t["party"] = [who]
				t["state"] = 5
				take_claim(player, t, who)
		5:
			t["state"] = 6
		6:
			var who6 = t.get("target_ref", null)
			if who6 is Dictionary and order_guard.is_valid():
				order_guard.call(player, [who6], Vector2i(t["pos"]), Vector2i(-1, -1), false)
				who6["ai_goal"] = Vector2i(t["pos"])
			attention_release(player, slot)
			t["party"] = []
			t["state"] = 7
			if log_commands:
				print("AI_FW_GUARD p=%d at (%d,%d)" % [player, t["pos"].x, t["pos"].y])
		_:
			attention_release(player, slot)
			free_task(player, slot)


# --- DEFEND_SHAMEN (type 0x1c, `0x004d04c0`) and the shaman's escort --------
#
# Decoded 2026-10-03. DEFEND_SHAMEN n (`0x004e68e0`, 36 uses): none running,
# a free slot, a shaman — no gate — and a type-0x1c job for n people, with the
# five AWAY_* attributes copied in (brave, warrior, preacher, spy,
# firewarrior). The executor:
#
#   0  want per class = AWAY_k * n / 100 (signed, truncating). People already
#      escorting her (`0x004f3350`: ours on command 0x1e) are taken off n,
#      and off the classes in the order brave, spy, preacher, firewarrior,
#      warrior; enough already -> 6. Else state 2 and on into it: the
#      attention lock `0x004f5c80(player, task, 3)` -> 3, else wait in 2
#   3  gather one non-empty class a step round the BASE (`0x004f6020`):
#      braves, warriors, firewarriors, preachers, spies; after the last, top
#      up to n with anyone. Anyone -> 4; nobody -> 6.
#   4  one step -> 5
#   5  the shaman still there: COMMAND 0x1e on her for the party, drop the
#      lock -> 6
#   6  release (0x004f6840), free
#
# SEND_SHAMEN_DEFENDERS_HOME (`0x004f3280`, 22 uses): everyone on command
# 0x1e walks to the base (the base marker if set, `+0x36a`, else `+0x5a2`).
#
# Command 0x1e is "follow that thing" (PersonCommands._follow). It is minted
# at exactly two sites in the exe (every call to 0x435730 or 0x438730
# with 0x1e among its arguments, searched 2026-11-22): the human G-key
# packet `0x443bef` and state 5 here, `0x4d07ca`. So the computer player gives
# it ONCE, to the party it holds, and never again: when it ends (she dies,
# vanishes or boards a vehicle) the man is simply no longer an escort.
# "Escorting her" is a property of the man's CURRENT command, not a flag:
# `0x004f3350` (the count) and `0x004f3280` (send home) both walk the tribe's
# people and take those in state 0xa or 0x21 whose current command record (the
# override `+0x9b`, else queue slot `+0xa6`) has type 0x1e and not `rec[1] & 1`
# (`_on_follow`). Without the live command seam (`order_follow` unset, unit
# tests of the bare sim) the `escort` flag and `escort_turn`'s walk stand in.
const TASK_TYPE_DEFEND_SHAMEN := 0x1c
const TASK_TYPE_SEND_ALL := 0x19
const CMD_DEFEND_SHAMEN := 1102
const CMD_SEND_SHAMEN_DEFENDERS_HOME := 1103
const CMD_SEND_ALL_PEOPLE_TO_MARKER := 1086
const ESCORT_SLACK := 2
# The class order of the gather (0x004d0641..0x004d0675) and the attribute
# behind each want.
const SHAMEN_CLASSES := [
	[PopPerson.M_PERSON_BRAVE, ATTR_AWAY_BRAVE],
	[PopPerson.M_PERSON_WARRIOR, ATTR_AWAY_WARRIOR],
	[PopPerson.M_PERSON_SUPER_WARRIOR, ATTR_AWAY_FIREWARRIOR],
	[PopPerson.M_PERSON_RELIGIOUS, ATTR_AWAY_RELIGIOUS],
	[PopPerson.M_PERSON_SPY, ATTR_AWAY_SPY],
]
# ...and the order 0x004d0583 takes the already-posted off them.
const SHAMEN_DISCOUNT := [0, 4, 3, 2, 1]


func defend_shamen(player: int, n: int) -> String:
	if tasks_of_type(player, TASK_TYPE_DEFEND_SHAMEN) >= 1:
		return "running"
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	if _shaman_of(player).is_empty():
		return "no-shaman"
	allocate_task_at(player, slot, TASK_TYPE_DEFEND_SHAMEN, {"n": n,
		"party": [], "gathered": 0, "class": 0})
	return "task%d" % slot


func escort_count(player: int) -> int:
	var c := 0
	if people == null:
		return 0
	for p in people.list:
		if int(p.get("owner", -1)) == player and _is_escort(p) \
				and not bool(p.get("dead", false)):
			c += 1
	return c


# `0x004f3350`'s test (and `0x004f3280`'s): the man's current command is a
# follow. Our queue's head is the engine's current record. With no live
# command seam the stand-in flag answers.
func _on_follow(p: Dictionary) -> bool:
	var q = p.get("cmds", [])
	return q is Array and not (q as Array).is_empty() \
		and int((q as Array)[0].get("type", -1)) == CMD_FOLLOW_TYPE


func _is_escort(p: Dictionary) -> bool:
	if order_follow.is_valid():
		return _on_follow(p)
	return bool(p.get("escort", false))


# The real command 0x1e (PersonCommands._follow): (player, person, shaman) ->
# void. Main queues it with the shaman's thing id. Unset (a bare seam), the
# escort-flag stand-in below keeps re-aiming a walk.
var order_follow: Callable = Callable()
# CALL_TO_ARMS: (player) -> void, Main's `drum_alarm.sound(player)` (0x40bce0).
var sound_alarm: Callable = Callable()
const CMD_FOLLOW_TYPE := 0x1e


func _following(p: Dictionary, sh: Dictionary) -> bool:
	for c in p.get("cmds", []):
		if int(c.get("type", -1)) == CMD_FOLLOW_TYPE and int(c.get("target", 0)) == int(sh.get("thing", -1)):
			return true
	return false


func escort_turn(player: int) -> void:
	if people == null:
		return
	if order_follow.is_valid():
		# Command 0x1e is issued ONCE, by DEFEND_SHAMEN's state 5, and the
		# handler re-aims every think itself (_follow). Nothing re-issues it:
		# the old per-turn re-issue here put a follow back on every escort
		# whose order had ENDED, among them firewarriors aboard her boat, whose
		# queue never runs afloat, so the never-started follow made him the
		# boat's driver (FUN_00466760 promotes whoever holds an order) and held
		# a boat attack's wait at sea (0x4cdb97) for its full 0x708.
		return
	if order_party_to.is_null():
		return
	var sh := _shaman_of(player)
	if sh.is_empty():
		return
	var at := _cell_of(sh)
	for p in people.list:
		if int(p.get("owner", -1)) != player or not bool(p.get("escort", false)):
			continue
		if bool(p.get("dead", false)) or _member_fighting(p):
			continue
		var g = p.get("ai_goal", null)
		if g is Vector2i and maxi(absi(PopWorld.wrap_delta(g.x, at.x)),
				absi(PopWorld.wrap_delta(g.y, at.y))) <= ESCORT_SLACK:
			continue
		p["ai_goal"] = at
		order_party_to.call(player, [p], at.x, at.y, "escort")


func send_shamen_defenders_home(player: int) -> void:
	if people == null:
		return
	var home := _base_cell(player)
	for p in people.list:
		if int(p.get("owner", -1)) == player and _is_escort(p) \
				and not bool(p.get("dead", false)):
			p["escort"] = false
			if order_follow.is_valid():
				# 0x43b2a0: command 3 to the base replaces the follow.
				PersonCommands.clear(p)
				p.erase("fol_cmd")
			_attack_move_one(player, p, home, "escort-home")


func _tick_defend_shamen(player: int, slot: int, t: Dictionary) -> void:
	match int(t.get("state", 0)):
		0:
			t["gathered"] = 0
			t["class"] = 0
			var n := int(t["n"])
			var wants: Array = []
			for c in SHAMEN_CLASSES:
				wants.append(attrib_of(player, int(c[1])) * n / 100)
			var have := escort_count(player)
			if have >= n:
				t["state"] = 6
				return
			t["n"] = n - have
			for k in SHAMEN_DISCOUNT:
				var take := mini(have, int(wants[k]))
				wants[k] = int(wants[k]) - take
				have -= take
			t["wants"] = wants
			# 0x4d04f1 set the state word to 2; the arm runs on into state 2's
			# attention lock `0x004f5c80(player, task, 3)` (0x4d05fa).
			t["state"] = 2
			if attention_take(player, slot, t):
				t["state"] = 3
		2:
			if attention_take(player, slot, t):
				t["state"] = 3
		3:
			var wants: Array = t["wants"]
			while int(t["class"]) < SHAMEN_CLASSES.size():
				var k := int(t["class"])
				t["class"] = k + 1
				var want := int(wants[k])
				if want <= 0:
					continue
				var got: Array = _collect_people(player, int(SHAMEN_CLASSES[k][0]),
					want, t["party"])
				t["gathered"] = int(t["gathered"]) + got.size()
				return
			# 0x004d06f7: the top-up with anyone, shaman excluded.
			var short := int(t["n"]) - int(t["gathered"])
			if short > 0:
				var got2: Array = _collect_people(player, -1, short, t["party"])
				for q in got2.duplicate():
					if int(q.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN:
						got2.erase(q)
						(t["party"] as Array).erase(q)
				t["gathered"] = int(t["gathered"]) + got2.size()
			t["state"] = 4 if int(t["gathered"]) > 0 else 6
		4:
			t["state"] = 5
		5:
			var sh := _shaman_of(player)
			if not sh.is_empty():
				# 0x4d07ca: `0x435730(player, 0x1e, her, 0)`, the follow for
				# every man the job holds, once.
				for p in _attack_members(player, t):
					p["escort"] = true
					p.erase("ai_goal")
					if order_follow.is_valid() and not _member_fighting(p) \
							and not _following(p, sh):
						order_follow.call(player, p, sh)
				escort_turn(player)
				if log_commands:
					print("AI_DEFEND_SHAMEN p=%d escort=%d" % [player, escort_count(player)])
				attention_release(player, slot)          # 0x4d07d8
			t["state"] = 6
		_:
			_task_end(player, slot)                      # 0x4d0816: 0x004f6840 + free


# --- SEND_ALL_PEOPLE_TO_MARKER (type 0x19, `0x004cf2e0`) ---------------------
#
# Decoded 2026-10-03. The command (`0x004e6440`, 15 uses) takes a free slot —
# no gate. The job: 0 -> 2 and the attention lock -> 3: EVERY person of the tribe
# not locked (`+0xc & 0x100000`) is put on hold; 4 one step; 5 the first of
# 23 spiral cells round the marker that is not blocked (`0x00518200(pos, 0)`
# — here, walkable) gets them all with command 3, else they are released;
# 6 free. People inside buildings are not in the person list a building
# holds, so they stay put.
func send_all_to_marker(player: int, m: int) -> String:
	if _marker_cell(m).x < 0:
		return "no-marker"
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	allocate_task_at(player, slot, TASK_TYPE_SEND_ALL, {"marker": m, "party": []})
	return "task%d" % slot


func _tick_send_all(player: int, slot: int, t: Dictionary) -> void:
	match int(t.get("state", 0)):
		0, 2:
			# 0x4cf30d: state word 2, then the attention lock
			# `0x004f5c80(player, task, 3)` (0x4cf317); state 2 retries it.
			t["state"] = 2
			if attention_take(player, slot, t):
				t["state"] = 3
		3:
			var all: Array = []
			if people != null:
				for p in people.list:
					if int(p.get("owner", -1)) == player and not bool(p.get("dead", false)) \
							and (int(p.get("flags", 0)) & PopPerson.FLAG_LOCKED) == 0 \
							and int(p.get("held", 0)) == 0:
						all.append(p)
			t["party"] = all
			t["state"] = 4
		4:
			t["state"] = 5
		5:
			var c := _marker_cell(int(t["marker"]))
			var to := Vector2i(-1, -1)
			for i in range(23):
				var o := spiral_off(i)
				var cc := Vector2i(PopWorld.wrapc(c.x + o.x), PopWorld.wrapc(c.y + o.y))
				if not _stand_blocked(cc):          # 0x00518200(pos, 0) == 0
					to = cc
					break
			if to.x >= 0:
				_attack_move(player, t, to, "all-to-marker")
			attention_release(player, slot)              # 0x4cf428 / 0x4cf45a
			t["state"] = 6
		_:
			_task_end(player, slot)                      # 0x4cf47b: 0x004f6840 + free



# --- THE ATTENTION LOCK: `dword[player+0x596] & 2`, holder `byte[player+0x5b3]`
#
# Decoded 2026-10-04. A computer player builds ONE selection at a time: the
# routine that takes it (`0x004f63a0`, and its state-setting twin `0x004f5c80`,
# 29 calling sites across the executors) records the asking task's slot in
# `player+0x5b3` and sets the bit; `0x004f6440` (47 sites) drops it, but only
# for the slot that holds it, and `0x004f6840` — the "release the party" every
# finishing task calls — takes it, puts back everyone the task parked in state
# 0xe, and drops it again. So a task holds it from "start selecting" to "the
# command is issued", typically two or three turns.
#
#   held:  granted iff the holder is this slot.
#   free:  an ATTACK task (type 0x14) takes it outright; any other first asks
#          `0x004f2290`, which refuses while another busy ATTACK task sits in
#          one of the states where IT is waiting for the lock — 2, 7, 0xb or
#          0xe when the asker's `task+0x26` byte is 0, else 3 or 0xf. So
#          everything yields to an attack that is about to select.
#
# Every executor that calls `0x004f5c80` / `0x004f63a0` in the engine takes it
# here at the same state, and drops it (`0x004f6440`) where the engine does:
# CONSTRUCT 0, FETCH_WOOD 1, GET_WILDS 2, HOUSE 3, BRING_BACK 5, TRAIN 6,
# PUT_IN_DT 7, DEFEND 8, PREACH 0xb, FW_DEFEND 0xf, SABOTAGE 0xd, SPELL_ATTACK
# 0xe, the vehicle tasks 0x10..0x13, ATTACK 0x14, GUARD 0x18, SEND_ALL 0x19,
# PRAY 0x1a, VEHICLE_PATROL 0x1b and DEFEND_SHAMEN 0x1c (the 29 calling sites of
# 0x004f5c80 and the four of 0x004f63a0, mapped through the dispatch table
# 0x00462568). `_task_end` stands for `0x004f6840`'s lock half. `+0x26` is
# never written by any task this seam allocates, so it is read as 0.
var attention := {}                      # player -> slot holding the lock


func _attention_yields(player: int, slot: int, t: Dictionary) -> bool:   # 0x004f2290
	var b26 := int(t.get("b26", 0))
	var ts: Array = tasks.get(player, [])
	for i in range(ts.size()):
		var o = ts[i]
		if o == null or i == slot or int(o.get("type", -1)) != TASK_TYPE_ATTACK:
			continue
		var st := int(o.get("state", 0))
		if b26 == 0:
			if st == 2 or st == 7 or st == 0xb or st == 0xe:   # table 0x004f2324
				return true
		elif st == 3 or st == 0xf:
			return true
	return false


func attention_take(player: int, slot: int, t: Dictionary) -> bool:     # 0x004f63a0
	if attention.has(player):
		return int(attention[player]) == slot
	if int(t.get("type", -1)) != TASK_TYPE_ATTACK and _attention_yields(player, slot, t):
		return false
	attention[player] = slot
	lock_since[player] = [_trace_turn, int(t.get("type", -1)), int(t.get("state", -1))]
	return true


func attention_release(player: int, slot: int) -> void:                # 0x004f6440
	if attention.has(player) and int(attention[player]) == slot:
		attention.erase(player)
		_lock_note(player, slot, "release")


# PERSON STATE 0xe, "parked" (docs/engine/decodes/ai_vehicles.md 3.5, DECODED).
# A task parks a person by writing state 0xe (a byte store of 0xe to P+0x2c — 43
# stores, all in the task handlers); the state's entry sets `P+0x7a |= 0x81`
# (0x4d2b78) and leaving 0xe clears 0x80 again (`FUN_00445750(P, 0, 0)` from
# the enter routine's prologue, 0x4d276a). The ring dispatch `0x4359b0` hands
# its commands to every person of the player with that bit, filtered only by
# subtype — not by which task parked him. `AI_PARK` is that bit for a computer
# player's people. Every park site skips a person with `+0xe & 0x10`
# (FLAG_LOCKED). Who sets it here: the attack gather (ATTACK state 3, the boat
# attack's state 4), VEHICLE_PATROL state 8; the other tasks' park spans are
# their party lists, which the per-site audit (3.5) proves is the same set at
# every dispatch they make.
const AI_PARK := "ai_park"


func park_person(p: Dictionary) -> void:
	if (int(p.get("flags", 0)) & PopPerson.FLAG_LOCKED) != 0:
		return                                       # a test of P+0xe against 0x10, nonzero returns
	p[AI_PARK] = true
	# A man in AREA DEATH (state 31: burning, or thrown by an Angel of Death)
	# has no lock, so he is parked like anyone (angel_of_death.md "State 40's
	# enter"): state 0xe replaces 31, whose think (FUN_004d9080, the re-aim
	# draw every 8 turns and the timer) stops. This sim otherwise keeps a
	# parked man's state; 31 is the one whose own think would go on drawing.
	# (People.set_state runs the same enter prologue: the slot release and the
	# roll below, so they are not made twice.)
	var entered := false
	if people != null and int(p.get("state", 0)) == PopPerson.STATE_AREA_DEATH:
		people.set_state(p, PARK_STATE)
		entered = true
	# Every park site is `+0x7d = +0x2c ; FUN_004ed6f0 (leave) ; +0x2c = 0xe ;
	# FUN_004ed640 (enter)` (0x4cb688..0x4cb69c, 0x4cf048..0x4cf05b,
	# 0x4d02f9..0x4d030d), and the enter is FUN_004d2740: state 0xe's stflags
	# lack 0x200, so it rolls `+0x5f` — one game-RNG draw per park, a re-park
	# included (rng_parity.md §3.2: level 1's red guard, turn 1) — and its
	# prologue gives up a standing slot (0x4d284f).
	if people != null and not entered:
		if people.idle != null and p.has("stand") \
				and PopPerson.state_releases_slot(PARK_STATE, int(p.get("subtype", 0))):
			people.idle.release(p, true)
		if people.entry_speed_applies(int(p.get("subtype", 0)), PARK_STATE):
			people.roll_entry_speed(p)
	# State 0xe's own enter case (0x4d2b50..0x4d2b86): `+0x5f = 0` AFTER the
	# prologue's roll (the draw is made, its value never used), `+0x7a |=
	# 0x81`, `+0x0c |= 0x1000000`, and FUN_004eec80: face the owner's camera.
	p["speed"] = 0
	face_viewer(p)


# FUN_004eec80, "face the viewer": +0x57 = the bearing from the person to a
# point 0x4000 units from his OWNER's camera focus (player +0x24/+0x26) along
# the camera bearing + 0x400 (player +0x32), and `+0x0c |= 0x80 | 0x1000` -
# his mover then turns him that way, 256 a turn. (Under the display bits
# [0x89c661] & 8 / [0x98f746] & 0x10 it writes only the drawn angle; neither is
# set in play.) An unowned person keeps his drawn angle. `camera_of` is
# (owner) -> [x, y, bearing] in our frame; unset, nothing turns.
var camera_of: Callable = Callable()


func face_viewer(p: Dictionary) -> void:
	if not camera_of.is_valid() or not p.has("px") or not p.has("py"):
		return
	var o := int(p.get("owner", -1))
	var want := int(p.get("drawn", p.get("facing", 0))) & 0x7ff
	if o >= 0:
		var cam: Array = camera_of.call(o)
		if cam.is_empty():
			return
		var pt: Vector2i = PopPhys.move(int(cam[0]), int(cam[1]),
			(int(cam[2]) + 0x400) & 0x7ff, 0x4000)
		want = PopPhys.bearing(PopPhys.s16(pt.x - int(p["px"])),
			PopPhys.s16(pt.y - int(p["py"]))) & 0x7ff
	p["panic_dir"] = want
	p["flags"] = int(p.get("flags", 0)) | PopPerson.FLAG_STEER_HEADING | 0x1000


# State 0xe's think (0x4d360e), with the mover that runs before every state
# (0x4d32d6): a parked man stands (speed 0), turns toward +0x57, and every 16
# of his turns (a byte test of +0x2e against 0xf) faces the viewer again. (Its pose
# player FUN_004d6b10 draws on the VISUAL rng only.)
func park_think(p: Dictionary) -> void:
	if not bool(p.get(AI_PARK, false)) or not p.has("px") or not p.has("py"):
		return
	var f := int(p.get("flags", 0))
	if (f & (0x4000 | 0x80000)) != 0:                     # held / under physics
		return
	if not p.has("facing"):
		p["facing"] = 0
	if not p.has("panic_dir"):
		p["panic_dir"] = int(p["facing"])
	PopMover.steer(p)
	if (int(p.get("phase", 0)) & 0xf) == 0:
		face_viewer(p)


const PARK_STATE := 0xe


# `0x4359b0`'s selection: the player's people with the bit, subtype s1/s2/s3 or
# any (`-1` in s1, 0x435ab1). In list order.
func parked_selection(player: int, s1: int = -1, s2: int = -1, s3: int = -1) -> Array:
	var out: Array = []
	if people == null:
		return out
	for p in people.list:
		if int(p.get("owner", -1)) != player or not bool(p.get(AI_PARK, false)):
			continue
		if bool(p.get("dead", false)):
			continue
		var s := int(p.get("subtype", 0))
		if s1 == -1 or s == s1 or s == s2 or s == s3:
			out.append(p)
	return out


# `0x418ce0(player, 0xe)`: every person of the player in state 0xe goes back to
# his own state (and `0x41b180(player, 0xe, s1, s2, s3)`, its subtype-filtered
# twin). The state reset itself has no counterpart: this sim never moved the
# person into a stand state when he was parked.
func unpark_all(player: int, s1: int = -1, s2: int = -1, s3: int = -1) -> void:
	for p in parked_selection(player, s1, s2, s3):
		p.erase(AI_PARK)
		_unpark_state(p)
		# ...through FUN_004ed640 into his default state (0x418d54): state
		# 10's enter FUN_00432260 rolls a walking speed when he holds a command
		# (queue head or +0x9b, 0x43226c..0x4322f9) and draws nothing when he
		# does not (0x432285). Measured: level 1's red guard, turn 4.
		# (An Angel's thrown victim holds his order until he lands,
		# `flight_order`, Main._order_unit; it is his queue head here.)
		if people != null and (PopPerson.command_type(p) != PopPerson.CMD_NONE \
				or p.has("flight_order")):
			p["speed"] = people.roll_entry_speed(p)


# 0x418d4b..0x418d58: the un-park's state change to the type's default
# (byte [0x5a7064 + 50*subtype]). Only a man park_person moved into state 0xe
# (from area death) has a state to change here.
func _unpark_state(p: Dictionary) -> void:
	if people != null and int(p.get("state", 0)) == PARK_STATE:
		people.set_state(p, PopPerson.idle_state(int(p.get("subtype", 0))))


# FUN_004f65e0(player) (and 0x4f6840's inline copy, 0x4f68d6..): for every
# person of the player in state 0xe, the command queue is CLEARED
# (FUN_00436ca0), 0x4e9b40, and, unless his state is locked (`+0x0e & 0x10`,
# our 0x100000), `+0x7d = +0x2c` and his type's default state (byte
# [0x5a7064 + 50*subtype]: 10 for every people type) through FUN_004ed640 ->
# FUN_004d2740. State 10's flags carry 0x200 (no generic enter roll) and its
# enter FUN_00432260 rolls only for a held command, which was just cleared:
# nothing is drawn. A locked man keeps state 0xe (still parked), queue empty.
func unpark_clear(player: int) -> void:
	for p in parked_selection(player):
		PersonCommands.clear(p)
		if (int(p.get("flags", 0)) & 0x100000) != 0:
			continue
		p.erase(AI_PARK)
		p.erase("flight_order")            # the queue cleared (FUN_00436ca0)
		_unpark_state(p)


# `0x4f6840(player, task)`: take the lock as `0x4f63a0` does; ONLY IF GRANTED,
# un-park everyone of the player in state 0xe and let the lock go. With another
# slot holding it, nothing at all happens (0x4f68c2).
func lock_unpark(player: int, slot: int, t) -> void:
	if t == null or not attention_take(player, slot, t):
		return
	unpark_clear(player)                     # 0x4f68d6..: 0x4f65e0's loop inlined
	attention_release(player, slot)


# DIAGNOSTIC (not engine state): how long each attention-lock hold lasts, per
# player. `lock_holds[player]` = {"n", "max", "max_type", "leaks"}; with
# `log_commands` a hold of LOCK_LONG turns or more prints AI_LOCK_HOLD, and a
# slot freed while it still holds the lock prints AI_LOCK_LEAK.
const LOCK_LONG := 64
var lock_since: Dictionary = {}           # player -> [turn taken, type, state]
var lock_holds: Dictionary = {}


func _lock_note(player: int, slot: int, why: String) -> void:
	var since: Array = lock_since.get(player, [-1, -1, -1])
	lock_since.erase(player)
	var d := (_trace_turn - int(since[0])) if int(since[0]) >= 0 and _trace_turn >= 0 else -1
	var h: Dictionary = lock_holds.get(player, {"n": 0, "max": 0, "max_type": -1, "leaks": 0})
	h["n"] = int(h["n"]) + 1
	if d > int(h["max"]):
		h["max"] = d
		h["max_type"] = int(since[1])
	if why == "leak":
		h["leaks"] = int(h["leaks"]) + 1
	lock_holds[player] = h
	if log_commands and (why == "leak" or d >= LOCK_LONG):
		print("AI_LOCK_%s p=%d slot=%d type=%d took_state=%d turns=%d" % [
			"LEAK" if why == "leak" else "HOLD", player, slot, int(since[1]),
			int(since[2]), d])


# --- SPELL_ATTACK (type 0xe, `0x004c9580`) -----------------------------------
#
# Decoded 2026-10-04. `SPELL_ATTACK <spell> <marker> <marker>` (token 1064,
# arm 0x00492b40, three evaluated operands) calls the worker `0x004f6a10`:
#
#   refuse unless the spell is affordable (0x004c29a0 == 3, a charge, or the
#     spell table's cost <= player+0x94d)
#   refuse if a type-0xe task already exists (0x00462d40 >= 1) — ONE at a time
#   slot = 0x00462730 (first free); allocate type 0xe with (spell, m1, m2)
#
# The executor, every step: no shaman -> free the slot; spell no longer
# affordable -> state 7. Then on `task+0x42`:
#
#   0  in range (0x004f3040) and the bucket allows (0x004f2100): CAST at the
#      marker now (0x004f4de0) -> 7. Else, if the shaman is in no task
#      (`+0xaf == 0`, 0x004f2430): claim her (0x004f2440(sh, slot+1)) -> 2;
#      else -> 7.
#   2  the attention lock (0x004f5c80) -> 3
#   3  park the shaman in state 0xe (saving the old one in +0x7d);
#      `player+0x5b1 = 0x14` -> 4
#   4  one step -> 5
#   5  command 3 "move the selection" to the marker (0x00435730), release the
#      lock (0x004f6440), drop the selection (0x004359b0), restore every
#      state-0xe person (0x00418ce0) -> 6
#   6  if she can cast (0x004c2d80): idle and NOT on the marker's cell -> walk
#      her there (0x0043b2a0) and wait; otherwise in range and bucket ok ->
#      CAST, send her home (0x004f6020), unclaim -> 7
#   7  release the party (0x004f6840), free the slot, unclaim her
#
# So she casts the moment she is within range — while still walking — and only
# a shaman who has STOPPED short is re-sent.
#
# The park is `park_person` (state 0xe: one entry roll, her slot given up) and
# the restores `unpark_all` (0x418ce0) / `lock_unpark` (0x4f6840).
# `player+0x5b1 = 0x14` is INFERRED write-only: twenty writers, all byte stores
# of 0x14 to [reg+0x5b1], and no read in a linear sweep of .text — none by
# displacement, none at player 0's absolute 0x885d11, no wider read covering it.
const TASK_TYPE_SPELL_ATTACK := 0xe
const CMD_SPELL_ATTACK := 1064
const SPELL_ATTACK_DONE := 7


func spell_attack(player: int, spell_id: int, m1: int, m2: int) -> String:   # 0x004f6a10
	if not _spell_affordable(player, spell_id):
		return "cant-afford"
	if tasks_of_type(player, TASK_TYPE_SPELL_ATTACK) >= 1:
		return "busy"
	var slot := _free_task_slot(player)
	if slot < 0:
		return "no-slot"
	allocate_task_at(player, slot, TASK_TYPE_SPELL_ATTACK,
		{"spell": spell_id, "marker": m1, "marker2": m2, "party": []})
	return "task%d" % slot


func _spell_attack_ready(player: int, sh: Dictionary, at: Vector2i, id: int) -> bool:
	return at.x >= 0 and _spell_in_range(sh, at, id) and may_cast_spell(player, id)


func _tick_spell_attack(player: int, slot: int, t: Dictionary) -> void:
	var was := int(t.get("state", 0))
	_spell_attack_step(player, slot, t)
	if log_commands and int(t.get("state", 0)) != was:
		var sh := _shaman_of(player)
		print("AI_SPELL_ATTACK_STEP p=%d slot=%d %d -> %d shaman=%s" % [player,
			slot, was, int(t.get("state", 0)),
			str(_cell_of(sh)) if not sh.is_empty() else "none"])


func _spell_attack_step(player: int, slot: int, t: Dictionary) -> void:
	var sh := _shaman_of(player)
	if sh.is_empty():
		free_task(player, slot)                    # 0x004c98e8
		return
	var id := int(t.get("spell", 0))
	if not _spell_affordable(player, id):
		t["state"] = SPELL_ATTACK_DONE             # a 16-bit store of 7 to +0x42
	var at := _marker_cell(int(t.get("marker", -1)))
	match int(t.get("state", 0)):
		0:
			if _spell_attack_ready(player, sh, at, id):
				_attack_cast(player, t, id, at)
				t["state"] = SPELL_ATTACK_DONE
			elif not _in_any_party(player, sh):
				t["party"] = [sh]
				t["state"] = 2
			else:
				t["state"] = SPELL_ATTACK_DONE
		2:
			if attention_take(player, slot, t):
				t["state"] = 3
		3:
			park_person(sh)                          # state 0xe, +0x7d = the old state
			t["state"] = 4                           # (`player+0x5b1 = 0x14`: no reader, see above)
		4:
			t["state"] = 5
		5:
			if at.x >= 0:
				sh.erase("ai_goal")
				_attack_move_one(player, sh, at, "spell-attack")
			attention_release(player, slot)
			unpark_all(player)                       # 0x418ce0(player, 0xe): holding the move
			t["state"] = 6
		6:
			if log_commands and (int(t.get("steps", 0)) & 15) == 0:
				print("AI_SPELL_ATTACK_WAIT p=%d shaman=%s idle=%s can_cast=%s state=%d" % [
					player, str(_cell_of(sh)), str(_member_idle(sh)),
					str(_shaman_can_cast(player, sh)), int(sh.get("state", -1))])
			t["steps"] = int(t.get("steps", 0)) + 1
			if not _shaman_can_cast(player, sh):
				return
			if _member_idle(sh) and at.x >= 0 and _cell_of(sh) != at:
				sh.erase("ai_goal")
				_attack_move_one(player, sh, at, "spell-attack")
				return
			if _spell_attack_ready(player, sh, at, id):
				_attack_cast(player, t, id, at)
				_attack_move_one(player, sh, _base_cell(player), "shaman-home")
				t["party"] = []
				t["state"] = SPELL_ATTACK_DONE
		SPELL_ATTACK_DONE:
			lock_unpark(player, slot, t)                 # 0x004f6840: unparks (queues cleared) if the lock is granted
			t["party"] = []
			free_task(player, slot)
		_:
			pass

# COUNT_PREACH_DAMAGE (attribute 41, 0x4d8766..0x4d87b5): when the PREACHER's
# tribe is a computer player and the attribute is set, the convert's worth (the
# kill-credit table: brave 1, warrior/preacher/spy 2, firewarrior 3, shaman 5) is
# added to the damage tally of the task the preacher is claimed by. The engine's
# 0x4f2560 does not range-check the claim and writes into the previous record
# when he is in no task — a Bullfrog bug; here, no task, no credit.
const ATTR_COUNT_PREACH_DAMAGE := 41
var preach_credits := 0


func credit_conversion(preacher: Dictionary, victim: Dictionary) -> void:
	var owner := int(preacher.get("owner", -1))
	if not tasks.has(owner) or attrib_of(owner, ATTR_COUNT_PREACH_DAMAGE) == 0:
		return
	var st := int(victim.get("subtype", 0))
	if st < 0 or st >= ATTACK_KILL_VALUE.size():
		return
	for t in tasks[owner]:
		if t != null and _has_ref(t.get("party", []), preacher):
			t["damage"] = int(t.get("damage", 0)) + int(ATTACK_KILL_VALUE[st])
			preach_credits += 1
			return


# DAMAGE TO A BUILDING (FUN_004092a0 at 0x40942c..0x40947c, WP06-23): each load
# of wood a building loses walks every player; for a computer player the FIRST of
# his people who is claimed by a task AND is attacking this building
# (FUN_0040ba20, `person_attacks_building`) adds 1 to that task's damage, then
# the walk moves to the next player. (0x4f2560 would also hit a claim in no
# task; here, no task, no credit.)
var building_credits := 0


func credit_building_load(b: Dictionary) -> void:
	if people == null:
		return
	var done := {}
	for q in people.list:
		var o := int(q.get("owner", -1))
		if done.has(o) or not tasks.has(o) or bool(q.get("dead", false)):
			continue
		if not person_attacks_building(q, b):
			continue
		for t in tasks[o]:
			if t != null and _has_ref(t.get("party", []), q):
				t["damage"] = int(t.get("damage", 0)) + 1
				building_credits += 1
				if log_commands:
					print("AI_BUILD_CREDIT p=%d building=%d damage=%d/%d" % [o,
						int(b.get("id", -1)), int(t["damage"]), int(t.get("damage_budget", 0))])
				done[o] = true
				break


# FUN_0040ba20(P, b): `b[+0x9c] & 0x10` (attacked), P in the command executor
# running 0x13/0x15/0x1c on this building at sub-state 3 in one of the work
# phases 0x17/0x1f/0x25/0x2e/0x35 (ours: BuildingAttack's "batk", not paused).
static func person_attacks_building(q: Dictionary, b: Dictionary) -> bool:
	if not bool(b.get("attacked", false)) or not q.has("batk"):
		return false
	var t: Dictionary = q["batk"]
	return int(t.get("id", -1)) == int(b.get("id", -2)) and not bool(t.get("paused", false)) \
		and int(t.get("cmd", 0)) in [0x13, 0x15, 0x1c] \
		and int(t.get("a8", 0)) in [0x17, 0x1f, 0x25, 0x2e, 0x35]


# `0x004f3190(killer, victim)` (oracle ai_kill_credit): a kill by a person of a
# computer player who is claimed by a task adds the victim's worth
# (`0x5a707e[50*subtype]`) to dword +0x00 of the task his claim byte names.
# Two quirks, both DECODED: the claim is range-checked by a signed compare with 0xa (at-or-above refuses), so
# a member of slot 9 (claim 10) earns NOTHING; and the task's TYPE is never
# read, so the worth lands in any task's +0x00 (an ATTACK's tally; for a ferry,
# task 17, its search-origin word — unmodelled here, `damage` has no reader
# outside the attacks). The callers are the melee (0x4a3a8a / 0x4a3aab) and
# the fireball (0x514579 splash, 0x514732 direct hit).
func credit_kill(killer: Dictionary, victim: Dictionary) -> void:
	var owner := int(killer.get("owner", -1))
	if not tasks.has(owner):
		return
	var st := int(victim.get("subtype", 0))
	if st < 0 or st >= ATTACK_KILL_VALUE.size():
		return
	var arr: Array = tasks[owner]
	for i in range(arr.size()):
		var t = arr[i]
		if t == null or not _has_ref(t.get("party", []), killer):
			continue
		if kill_credit_slot(true, 1, i + 1) == i:
			t["damage"] = int(t.get("damage", 0)) + int(ATTACK_KILL_VALUE[st])
		return


# 0x4f31aa..0x4f31c8: which slot a kill credits, -1 for none. `computer` is the
# owner record's byte +0xc1f == 1, `killer_type` the thing type, `claim` +0xaf.
static func kill_credit_slot(computer: bool, killer_type: int, claim: int) -> int:
	if not computer or killer_type != 1:
		return -1
	if claim <= 0 or claim >= 0xa:
		return -1
	return claim - 1


# --- The per-turn task step, `0x004623e0` ------------------------------------
#
# ONE SLOT PER PLAYER PER TURN, and the ten slots ROUND-ROBIN. This project read
# it the other way for a session — "the cursor stops on the first busy slot, so
# a task holds the player's attention until it frees itself, and the ten slots
# are a queue rather than ten parallel workers" — and that is wrong by one
# instruction. The search half is right: `byte [player+0x5b5]` only advances
# over slots whose bit 0 is CLEAR and stops on the first busy one. But every
# dispatch arm ends with a jump to 0x462545, and `0x00462545` drops 8 bytes of stack, falling
# straight into `0x00462548`:
#
#   00462548  byte[player+0x5b5] += 1
#   00462556  if byte[player+0x5b5] == 0xa: byte[player+0x5b5] = 0
#
# — the TAIL, which advances the cursor PAST the slot it just ran. (The
# all-slots-free exit a compare of the free count with 0xa jumping to 0x462548 lands on the same tail, so an
# idle player's cursor drifts one slot per turn as well.) So ten busy slots are
# ten workers each stepped once every ten turns, not a queue.
#
# AND THE DISPATCHER HAS NO "DOES THIS PLAYER OWN A TASK" GUARD, which this
# function used to imply by returning early for a player with no slot row: its
# only caller is `0x00461782`, inside the per-player AI update, and nothing
# between the two looks at the task array. So the engine's cursor is already
# `(turns elapsed)` mod 10 by the time a player's FIRST job is allocated —
# level 2018's red player does not issue its first PUT_PERSON_IN_DT until turn
# 259 — and starting that job from a cursor of 0 is a phase this project
# invented. Fixed below; the round-robin ladder the test asserts is unaffected,
# because there the allocation precedes every tick.
#
# THE CALL IS CONDITIONAL, 62 TURNS IN 64 — and this session can finally say so
# in code rather than in a comment. `0x00461684` builds
# `eax = (int8) byte[player+0xc22] + dword[0x89d188]` (the player byte plus the
# game turn), then
#
#   00461697  if (eax + 0xd) & 0x3f == 0 -> one turn in 64 takes the
#   0046169a  (otherwise jump to 0x461775)             base-marker branch instead
#   00461777  if (eax + 1) & 0x3f == 0 -> one more calls 0x004625e0
#   00461779  (otherwise jump to 0x461782)             instead of the dispatcher
#
# so with `t = (player + GameTurn) mod 64`, the dispatcher is SKIPPED at
# `t == 51` (the base-marker branch) and at `t == 63` (which runs the computer
# player's own job-starting brain `0x004625e0` instead), and runs on the other
# 62. The previous session left this LABELLED because `+0xc22` was undecoded and
# picking a phase would have been fitting a constant. It is decoded now — see
# the `player + 0xc22` header above — and the phase turns out to have no free
# parameter at all: it is the player index this function is already given.
const TASK_GATE_PERIOD := 64          # a test against 0x3f
const TASK_GATE_BASE_MARKER := 0xd    # the value eax + 0xd formed at 0x00461694
const TASK_GATE_OWN_BRAIN := 1        # an increment at 0x00461775


# Is `0x004623e0` reached this turn for this player? `(int8) byte[player+0xc22]`
# is the player's own tribe index, so the phase is the player number.
static func task_step_due(player: int, game_turn: int) -> bool:
	var t := player + game_turn
	if ((t + TASK_GATE_BASE_MARKER) % TASK_GATE_PERIOD) == 0:
		return false                  # 0x0046169a -> the base-marker branch
	if ((t + TASK_GATE_OWN_BRAIN) % TASK_GATE_PERIOD) == 0:
		return false                  # 0x00461779 -> 0x004625e0, its own brain
	return true
#
# THE TELL WE HAD AND DID NOT USE: with ONE task the two readings are
# indistinguishable — the cursor comes back round to the same slot either way —
# and the only turn ladder anyone had written was for one task. The numbers
# separate immediately at two: under the round-robin the second job's walk is
# ordered on turn 3, while its slot 0 neighbour is still mid-flight; under the
# queue reading nothing happens to it until turn 7. Transcribing the dispatcher
# and the type-7 state table into a throwaway simulator gives the closed form
# `order turn = n + i`, `free turn = 5n + i` for `n` jobs queued together, which
# is what the test asserts.
#
# The type-7 state machine itself (table 0x004c8c28, the attention lock in
# state 2, the find in 3 and the command in 5) is written out over
# `_tick_put_in_dt`.
#
# `game_turn` is `dword[0x0089d188]`. A caller with no turn to hand — a unit test
# exercising the round robin on its own — passes -1 and every turn is stepped;
# that is a test affordance and is named as one rather than being the default
# dressed up as a decode.
# For --tick-prof: each busy slot as "type:state".
func task_summary(player: int) -> Array:
	var out: Array = []
	for t in tasks.get(player, []):
		if t != null:
			out.append("%d:%d" % [int(t.get("type", -1)), int(t.get("state", -1))])
	return out


# --- THE PER-PLAYER UPDATE, FUN_004615f0, IN THE ENGINE'S ORDER (R.1) ----------
#
# Main's driver (`FUN_00461560`) calls this for a computer player's slot, in slot
# order, and `territory_turn` alone for any other slot. `run_script` is the
# player's script VM turn (step 4, `0x0046167f -> 0x0048c6b0`); the script runs
# AFTER the cooldown, the bucket drain and the validator and BEFORE the task
# step, so it reads this turn's state and its new tasks can be stepped this turn.
# Every step is in the engine's order; oracle `ai_player_turn_order` holds the
# sequence (each step appends the engine callee it stands for to `pt_trace` when
# a test has set it to an Array).
var pt_trace = null                    # Array while a test records; else null
var pt_force_sea := -1                 # test seam: 0/1 forces step 7's answer


func _pt(va: int) -> void:
	if pt_trace != null:
		pt_trace.append(va)


func player_turn(player: int, game_turn: int, run_script := Callable()) -> void:
	_player_turn(player, game_turn, run_script, true)


func _player_turn(player: int, game_turn: int, run_script: Callable, full: bool) -> void:
	_trace_turn = game_turn
	_acting = player
	tick_cooldown(player)                              # 1  0x004615fb
	_pt(0x4f20d0)
	if full:
		bucket_drain(player)                           # 2  0x0046160e..0x00461653
	_pt(0x461f90)
	validate_tasks(player)                             # 3  0x00461656
	_pt(0x48c6b0)
	if run_script.is_valid():
		run_script.call()                              # 4  0x0046167f
	_base_ratchet(player, game_turn)                   # 5a 0x00461684 (its own phase test)
	_tick_tasks_core(player, game_turn, false)         # 5b/5c brain or one slot
	_vehicle_cool(game_turn)
	_pt(0x45ff30)
	if full:
		shaman_defence_turn(player, game_turn)         # 6  0x0046178b
	_pt(0x4c6a20)
	var sea := sea_blast_turn(player, game_turn)       # 7  0x00461794
	if pt_force_sea >= 0:
		sea = pt_force_sea != 0
	_pt(0x4c6760)
	hut_shuffle(player, game_turn)                     # 8  0x0046179f
	_pt(0x4f6c20)
	if full:
		territory_turn(player, game_turn)              # 9  0x004617a8
	_pt(0x4c6680)                                      # 10 0x004617b1: DEAD (R.1), not modelled
	if not sea:
		_pt(0x4d0860)
		own_spells_turn(player, game_turn)             # 11 0x004617be
	if ((2 * player + game_turn - AIVehicleTasks.LOST_PHASE) & 0xf) == 0:
		_pt(0x4f39f0)
		AIVehicleTasks.inline_lost_people(self, player)    # 12 0x004617de
	if ((2 * player + game_turn + AIVehicleTasks.FAR_PHASE) & 0xf) == 0:
		_pt(0x4627f0)
		AIVehicleTasks.inline_far_vehicle(self, player)    # 13 0x004619ac
	if ((2 * player + game_turn + BOAT_HOUSE_PHASE) & 0xff) == 0:
		_pt(0x4f6fd0)
		useless_boat_house(player)                     # 14 0x00461aea
	fire_consume(player)                               # 15 0x00461bcc
	# Not part of FUN_004615f0: the person tick's MARVELLOUS_HOUSE_DEATH check
	# (0x4d3cc8) has no slot of its own here; it ran beside the AI tail before
	# and still does.
	_marvellous_turn(player)


# The vehicles' 255-turn ferry cool-down (`V+0xa3`, decremented by the vehicle
# think 0x4637af): once per GAME turn, whichever player runs first.
func _vehicle_cool(game_turn: int) -> void:
	if game_turn == _veh_cool_turn:
		return
	_veh_cool_turn = game_turn
	if vehicles != null:
		for V in AIVehicleTasks.vehicle_list(self):
			if int(V.get("ai_cool", 0)) > 0:
				V["ai_cool"] = int(V["ai_cool"]) - 1


# The update without the bucket drain, the script, spell defence or the
# territory pass, for unit tests that drive task slots and the shaman alone.
# Same order as `player_turn` for everything it does run. Main runs
# `player_turn`. A turn of -1 is a test affordance: every call steps a slot and
# nothing phased runs.
func tick_tasks(player: int, game_turn := -1) -> void:
	if game_turn < 0:
		_trace_turn = game_turn
		_tick_tasks_core(player, game_turn)
		return
	_player_turn(player, game_turn, Callable(), false)


# --- The useless boat house, FUN_004615f0 0x461aea..0x461bba ---------------------
#
# Once in 256 turns, at phase `2*tribe + turn + 0x11`: the tribe's FIRST boat
# house (building subtype 13 ONLY - not 14) has its dock start taken three cells
# out along its facing (0 +y, 1 +x, 2 -y, 3 -x, in half-cell bytes: 6), and
# `0x4f6fd0(dock, 100)` counts the open sea reachable from it
# (AIV.sea_count, oracle b_sea_count). Under 100 - which includes -1, "no water
# at all" - the boat house is useless: attribute 44 (INT_ATTR_DONT_DELETE_USELESS_
# BOAT_HOUSE, which works OPPOSITE to its name: NON-zero dismantles) sends it to
# `0x40a0c0(hut, 1)`, and attribute 45 (BOAT_HOUSE_BROKEN) is set either way.
const BOAT_HOUSE_PHASE := 0x11
const ATTR_DONT_DELETE_BOAT_HOUSE := 44          # 0x960816
const ATTR_BOAT_HOUSE_BROKEN := 45               # 0x960817
const SEA_COUNT_CAP := 100
const AIV_ := preload("res://sim/AIVehicles.gd")


func useless_boat_house(player: int) -> bool:
	if buildings == null or world == null:
		return false
	var bh: Dictionary = {}
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) == player and int(b.get("subtype", 0)) == 13:
			bh = b
			break
	if bh.is_empty():
		return false
	var x := (int(bh["gx"]) * 2) & 0xfe
	var y := (int(bh["gy"]) * 2) & 0xfe
	var angle := int(bh.get("angle", 0))
	var facing := (angle + (0x1ff if angle < 0 else 0)) >> 9            # signed /512
	match facing:
		0: y = (y + 6) & 0xff
		1: x = (x + 6) & 0xff
		2: y = (y - 6) & 0xff
		3: x = (x - 6) & 0xff
	var w = world
	var n: int = AIV_.sea_count(x, y, SEA_COUNT_CAP,
		func(cx: int, cy: int) -> bool:
			return (int(w.terrain_class_flags(cx & 127, cy & 127)) & 2) != 0)
	if n >= SEA_COUNT_CAP:
		return false
	if attrib_of(player, ATTR_DONT_DELETE_BOAT_HOUSE) != 0:
		buildings.set_dismantle(int(bh["id"]), true)
	set_attrib_of(player, ATTR_BOAT_HOUSE_BROKEN, 1)
	return true


func _tick_tasks_core(player: int, game_turn := -1, pre := true) -> void:
	_log_turn = game_turn
	if pre:
		# 0x004615fb: the casting cooldown runs down every turn, before the gate.
		tick_cooldown(player)
		validate_tasks(player)                # 0x00461f90 (R.1), before the script and the step
	escort_turn(player)
	_turn_serial += 1
	# 0x0046169a: on the base-marker phase NEITHER the brain nor the step runs
	# (the ratchet's branch jumps straight to 0x0046178a).
	if game_turn >= 0 and ((player + game_turn + TASK_GATE_BASE_MARKER)
			% TASK_GATE_PERIOD) == 0:
		return
	# 0x00461779: on its own phase the update calls the computer player's
	# BRAIN instead of stepping a slot.
	if game_turn >= 0 and ((player + game_turn + TASK_GATE_OWN_BRAIN)
			% TASK_GATE_PERIOD) == 0:
		_pt(0x4625e0)
		brain(player)
		return
	if game_turn >= 0 and not task_step_due(player, game_turn):
		return
	_pt(0x4623e0)
	# No task-count guard in the engine, so no early return here: a player who
	# has never allocated still walks its ten (empty) slots and still leaves the
	# tail with its cursor one further on.
	if not tasks.has(player):
		var row: Array = []
		row.resize(CP_TASK_SLOTS)
		tasks[player] = row
	var slots: Array = tasks[player]
	var cursor := int(task_cursor.get(player, 0))
	var looked := 0
	while looked < CP_TASK_SLOTS and slots[cursor] == null:
		# The engine stores the cursor INSIDE the scan loop (0x0046240b), so a
		# player whose slots are all free still leaves it where the sweep ended.
		cursor = (cursor + 1) % CP_TASK_SLOTS
		looked += 1
	task_cursor[player] = cursor
	# 0x00462548, the tail: the cursor moves on whether or not anything ran.
	var next_cursor := (cursor + 1) % CP_TASK_SLOTS
	if looked >= CP_TASK_SLOTS or slots[cursor] == null:
		task_cursor[player] = next_cursor
		return
	var t: Dictionary = slots[cursor]
	task_cursor[player] = next_cursor
	# an unsigned compare against 0x1c (above jumps to 0x462548) plus the five table entries that point at the
	# tail: an unroutable type is skipped and — because 0x00462770 is only ever
	# called from an executor — never freed. Its slot is gone for the level.
	var type := int(t.get("type", -1))
	if not task_type_is_live(type):
		return
	if bool(t.get("abort", false)) and ABORT_TESTERS.has(type):
		validator_ended += 1
		_task_abandon(player, cursor, t)         # the prologue's test of +0x3e against 2 (nonzero frees the task)
		return
	match type:
		TASK_TYPE_PUT_IN_DT:
			_tick_put_in_dt(player, cursor, t)
		TASK_TYPE_BRING_BACK:
			_tick_bring_back(player, cursor, t)
		TASK_TYPE_ATTACK:
			_tick_attack(player, cursor, t)
		TASK_TYPE_CONSTRUCT:
			_tick_construct(player, cursor, t)
		TASK_TYPE_TRAIN:
			_tick_train(player, cursor, t)
		TASK_TYPE_HOUSE:
			_tick_house(player, cursor, t)
		TASK_TYPE_GET_WILDS:
			_tick_get_wilds(player, cursor, t)
		TASK_TYPE_FETCH_WOOD:
			_tick_fetch_wood(player, cursor, t)
		TASK_TYPE_SABOTAGE:
			_tick_sabotage(player, cursor, t)
		TASK_TYPE_DEFEND_BASE:
			_tick_defend_base(player, cursor, t)
		TASK_TYPE_DEFEND:
			_tick_defend(player, cursor, t)
		TASK_TYPE_GUARD:
			_tick_guard(player, cursor, t)
		TASK_TYPE_PREACH:
			_tick_preach(player, cursor, t)
		TASK_TYPE_FW_DEFEND:
			_tick_fw_defend(player, cursor, t)
		TASK_TYPE_DEFEND_SHAMEN:
			_tick_defend_shamen(player, cursor, t)
		TASK_TYPE_SEND_ALL:
			_tick_send_all(player, cursor, t)
		TASK_TYPE_SPELL_ATTACK:
			_tick_spell_attack(player, cursor, t)
		16:
			AIVehicleTasks.tick_build(self, player, cursor, t)
		17:
			AIVehicleTasks.tick_fetch_lost(self, player, cursor, t)
		18:
			AIVehicleTasks.tick_lost_vehicle(self, player, cursor, t)
		19:
			AIVehicleTasks.tick_far_vehicle(self, player, cursor, t)
		27:   # VEHICLE_PATROL (AIVehicleTasks.TASK_VEHICLE_PATROL)
			AIVehicleTasks.tick_vehicle_patrol(self, player, cursor, t)
		TASK_TYPE_PRAY:
			_tick_pray(player, cursor, t)
		_:
			# A live engine type with no executor here: 4 SEND_GHOSTS (0 shipped
			# uses) — ai_worship_residue.md §4.
			# The slot stays taken, which is honest: we cannot say when it ends.
			pass


# =============================================================================
# THE COMPUTER PLAYER'S OWN BRAIN — FUN_004625e0, one turn in 64
# =============================================================================
#
# Everything above runs because a SCRIPT asked for it. This is what a computer
# player decides on its own. On its phase of the 64-turn gate (0x00461779) the
# update calls 0x004625e0 instead of stepping a slot:
#
#   slot = the first free task slot ; none -> return
#   0x004e5b60(player, slot)            ; type 9 (DEFEND_BASE) ONLY — see
#                                       ; `prestep_core` (the "eight types" of
#                                       ; an earlier reading were the seven
#                                       ; module functions that follow it)
#   for each of the twelve MODULES at player+0x36e (stride 0x14), in order:
#       r = module.fn(player, slot) ; module.calls++
#       if r: break                     ; one job started per brain turn
#   then one bubble pass per GROUP over `calls` (+0x37e is the group length),
#   so within a group the least-tried module goes first next time.
#
# The modules are copied at init (0x00461d9c) from the table at 0x0059d878:
#
#   #  fn         group  allocates                 here
#   0  0x4e5580   1      0  CONSTRUCT_BUILDING     YES
#   1  0x4e5900   10     2  SHAMAN_GET_WILDS       YES
#   2  0x4e59a0   10     6  TRAIN_PEOPLE           YES
#   3  0x4e5ca0   10     16 BUILD_VEHICLE          YES (AIVehicleTasks)
#   4  0x4e5950   10     3  HOUSE_A_PERSON         YES
#   5  0x4e5ee0   10     17 FETCH_LOST_PEOPLE      YES (AIVehicleTasks)
#   6  0x4e5f30   10     18 FETCH_LOST_VEHICLE     YES (AIVehicleTasks)
#   7  0x4e5f80   10     19 FETCH_FAR_VEHICLE      YES (AIVehicleTasks)
#   8  0x4e5c40   10     13 SABOTAGE               YES
#   9  0x4e5bf0   10     7  POPULATE_DRUM_TOWER    YES
#   10 0x4e5810   10     1  FETCH_WOOD             YES
#   11 0x4e58b0   1      5  BRING_NEW_PEOPLE_BACK  YES
#
# A module this file does not run answers 0 — it starts nothing — and still has
# its `calls` counted, so the rotation over the ten in the middle group is the
# engine's even while most of them are silent.
const TASK_TYPE_CONSTRUCT := 0
const BRAIN_MODULES := [
	["construct", 1], ["shaman_get_wilds", 10], ["train_people", 10],
	["build_vehicle", 10], ["house_a_person", 10], ["fetch_lost_people", 10],
	["fetch_lost_vehicle", 10], ["fetch_far_vehicle", 10], ["sabotage", 10],
	["populate_drum_tower", 10], ["fetch_wood", 10], ["bring_people_back", 1],
]
var _brain_mods: Dictionary = {}       # player -> Array of {key, group, calls}
var brain_runs := 0
var brain_starts: Dictionary = {}      # module key -> jobs started


func _brain_modules(player: int) -> Array:
	if not _brain_mods.has(player):
		var arr: Array = []
		for m in BRAIN_MODULES:
			arr.append({"key": m[0], "group": m[1], "calls": 0})
		_brain_mods[player] = arr
	return _brain_mods[player]


# The game turn of the current task/brain step, for log lines only.
var _log_turn := 0


func brain(player: int) -> void:
	brain_runs += 1
	var slot := _free_task_slot(player)
	if slot < 0:
		return
	# 0x00462614: the pre-step `0x004e5b60` — a DEFEND_BASE scan if the gate
	# allows one — and, if it took the slot, the modules get the next one.
	if _brain_defend_base(player, slot):
		brain_starts["defend_base"] = int(brain_starts.get("defend_base", 0)) + 1
		slot = _free_task_slot(player)
		if slot < 0:
			return
	var mods := _brain_modules(player)
	for m in mods:
		var started := _brain_module(player, slot, String(m["key"]))
		m["calls"] = int(m["calls"]) + 1
		if started:
			if log_commands:
				print("AI_BRAIN_START p=%d %s" % [player, String(m["key"])])
			brain_starts[m["key"]] = int(brain_starts.get(m["key"], 0)) + 1
			break
	# 0x0046266c..0x00462718: one pass of adjacent swaps inside each group.
	var i := 0
	while i < mods.size():
		var g := int(mods[i]["group"])
		for j in range(i, i + g - 1):
			if j + 1 < mods.size() and int(mods[j + 1]["calls"]) < int(mods[j]["calls"]):
				var tmp = mods[j]
				mods[j] = mods[j + 1]
				mods[j + 1] = tmp
		i += maxi(1, g)


var brain_skip: Array = []             # verification only (--ai-skip-modules)


func _brain_module(player: int, slot: int, key: String) -> bool:
	if key in brain_skip:
		return false
	match key:
		"construct":
			return _brain_construct(player, slot)
		"train_people":
			return _brain_train(player, slot)
		"house_a_person":
			return _brain_house(player, slot)
		"shaman_get_wilds":
			return _brain_get_wilds(player, slot)
		"bring_people_back":
			return _brain_bring_back(player, slot)
		"populate_drum_tower":
			return _brain_populate_dt(player, slot)
		"fetch_wood":
			return _brain_fetch_wood(player, slot)
		"sabotage":
			return _brain_sabotage(player, slot)
		"build_vehicle":
			return AIVehicleTasks.module_build(self, player, slot)
		"fetch_lost_people":
			# Module 5 (0x004e5ee0, task 0x11): person state 0x21 now exists
			# (sim/CantGetThere.gd), so "lost" is real. P.4.
			return AIVehicleTasks.module_lost_people(self, player, slot)
		"fetch_lost_vehicle":
			return AIVehicleTasks.module_lost_vehicle(self, player, slot)
		"fetch_far_vehicle":
			return AIVehicleTasks.module_far_vehicle(self, player, slot)
	return false


# =============================================================================
# MODULE 8, SABOTAGE — `0x004e5c40`, and task type 0xd `0x004c9340`
# =============================================================================
#
# Unreachable in the shipped campaign (no script says STATE_SABOTAGE ON; the
# ATTACK party's spies are what sabotage — `_attack_spy_turn`), built so custom
# scripts and the brain's rotation are honest. Decoded 2026-10-20:
#
#   if !gate(13): return 0             ; STATE_SABOTAGE, < MAX_SPY_ATTACKS, a spy
#   enemy = 0x004f6040(player)   ; 0 -> return 0
#   bldg  = 0x004f6100(enemy)    ; 0 -> return 0
#   alloc(player, slot, 0xd, bldg.thing, 1, 0, 0)
#
# The two pickers are pure and held to `gamedata/oracle/sab_enemy_pick.json` /
# `sab_building_pick.json` (3000 cases each) over the already-drawn RNG word.
#
# THE TASK (7 states, one per step, `T+0x42`):
#   every step but 0: the building gone, or it has become OURS → release, free
#   0  → 3, falling into 3's code the same step
#   3  the attention lock (`0x004f5c80`): granted → 2, else wait
#   2  gather ONE spy (`0x004f7dc0(player, 5, 5, -1, 0, 0, 7)`): none → 6;
#      found → 4 (and `player+0x5b1 = 0x14`); parked in state 0xe
#   4  one step → 5
#   5  the orders, in the command ring: (1) 0x10 disguise as the building's
#      owner, (2) 9 to its door, (3) 0xf sabotage at its front point, (4) 3
#      home; release the lock, drop the selection → 6
#   6  release the party, free the slot
const TASK_TYPE_SABOTAGE := 13
const SAB_SPY := 5                       # 0x4c9406 `push 5 ; push 5`
const SAB_FIND_FLAGS := 7                # 0x4c93fe `push 7`

# (player, spy, building, home cell) -> bool: queue the four orders (Main).
var order_spy_job: Callable = Callable()
var sab_outcomes: Dictionary = {}


# `0x004f6040`, pure. `rand_word` is the drawn RNG word, `n` the tribes in the
# level (the pick is `rand % (n - 1)`), `asker` the asking player's index and
# `c22` its tribe byte (`+0xc22`, 0xff = allied with everyone), `masks` the
# alliance bytes (`0x9608b6[tribe]`, bit b = allied with b). Walks tribes
# 0..r, r = `rand % (n-1)`, and keeps the LAST that is not the asker and not
# allied; -1 for none. The countdown is stepped for the asker's own record too.
static func sab_enemy_core(n: int, asker: int, c22: int, masks: Array,
		rand_word: int) -> int:
	var r: int = rand_word % (n - 1)
	var pick := -1
	for b in range(r + 1):
		if b == asker:
			continue
		var allied := c22 == 0xff or c22 == b or ((int(masks[c22 & 3]) >> b) & 1) != 0
		if not allied:
			pick = b
	return pick


# `0x004f6100`, pure: `count` is the tribe's building count (`+0x925`), the
# list is its buildings' subtypes in order. count == 0 returns -1 and the caller
# must NOT have drawn (the emptiness test precedes the draw); otherwise
# `rand % count`, then the LAST non-wall (subtype != 10) among the first r+1.
static func sab_building_core(subtypes: Array, count: int, rand_word: int) -> int:
	if count <= 0:
		return -1
	var r: int = rand_word % count
	var pick := -1
	for i in range(subtypes.size()):
		if i > r:
			break
		if int(subtypes[i]) != 10:
			pick = i
	return pick


func _tribes_in_level() -> int:
	# `byte [0x96eabf]`. Not carried by this seam; the highest owner seen.
	var hi := 1
	if buildings != null:
		for id in buildings.items:
			hi = maxi(hi, int(buildings.items[id].get("owner", 0)))
	if people != null:
		for p in people.list:
			hi = maxi(hi, int(p.get("owner", 0)) if int(p.get("owner", 0)) < 4 else 0)
	return clampi(hi + 1, 2, 4)


func _brain_sabotage(player: int, slot: int) -> bool:
	if not can_allocate(player, TASK_TYPE_SABOTAGE):
		return false
	var n := _tribes_in_level()
	var enemy := sab_enemy_core(n, player, player, Alliances.masks, int(rng_next()))
	if enemy < 0:
		return false
	var list: Array = _nav_pool_buildings(enemy)
	if list.is_empty():
		return false                       # no draw: the emptiness test is first
	var subs: Array = []
	for b in list:
		subs.append(int(b["subtype"]))
	var idx := sab_building_core(subs, list.size(), int(rng_next()))
	if idx < 0:
		return false
	allocate_task_at(player, slot, TASK_TYPE_SABOTAGE,
		{"building": int(list[idx]["id"]), "spy": {}})
	return true


func _sab_end(player: int, slot: int, why: String) -> void:
	sab_outcomes[why] = int(sab_outcomes.get(why, 0)) + 1
	if attention.has(player) and int(attention[player]) == slot:
		attention_release(player, slot)
	free_task(player, slot)


func _tick_sabotage(player: int, slot: int, t: Dictionary) -> void:
	var st := int(t["state"])
	if st != 0:
		var b = buildings.get_building(int(t["building"])) if buildings != null else null
		if b == null or (int(b.get("flags", 0)) & PopBuildings.FLAG_DESTROYED) != 0 \
				or int(b.get("owner", -1)) == player:
			_sab_end(player, slot, "target-lost")
			return
	if st == 0:
		t["state"] = 3
		st = 3                              # falls into state 3's code
	match st:
		3:
			if attention_take(player, slot, t):
				t["state"] = 2
		2:
			# 0x4c940b: `0x4f7dc0(player, 5, 5, -1, 0, 0, 7)` — MODE 0, the
			# first available spy in class order then list order; flags 7 also
			# offer one on a guard/patrol order, on command 6 or reserved.
			var spy := person_find(player, SAB_SPY, SAB_SPY, -1, 0, Vector2i.ZERO,
				SAB_FIND_FLAGS)
			if spy.is_empty():
				t["state"] = 6
				return
			t["spy"] = spy
			t["state"] = 4
			take_claim(player, t, spy)          # parked (state 0xe, 0x4c942c), as DT's
		4:
			t["state"] = 5
		5:
			var b2 = buildings.get_building(int(t["building"]))
			var ok := false
			if order_spy_job.is_valid():
				ok = bool(order_spy_job.call(player, t["spy"], b2, _base_cell(player)))
			if log_commands:
				print("AI_SABOTAGE p=%d building=%d ordered=%s" % [player,
					int(t["building"]), str(ok)])
			attention_release(player, slot)
			t["state"] = 6
		6:
			_sab_end(player, slot, "done" if not (t["spy"] as Dictionary).is_empty() else "no-spy")
		_:
			_sab_end(player, slot, "done")


# =============================================================================
# FETCH_WOOD — module 10 `0x004e5810` and task type 1 `0x004c7a60`
# =============================================================================
#
# Decoded 2026-10-20 (docs/formats/ai-computer-player.md "FETCH_WOOD"). Two
# things allocate a type-1 task:
#
#   * module 10, only while EXTRA_WOOD_COLLECTION is ON (`player+0x596 &
#     0x20000`; cpscr028 alone): origin = SET_WOOD_COLLECTION_RADII's point or
#     the base, window start `4d(d-1)`, end `4c(c+1) - 4d(d-1) - 1` — a COUNT
#     used as an index, the engine's own arithmetic, kept;
#   * the construction task's state 8 (`0x004c7221`), 37 scripts: every look at
#     a site whose building stage has not moved adds the busy-slot count to a
#     counter, and past 200 it resets and starts a type-1 task AT THE SITE with
#     the window (0x30, 0x3fff).
#
# The task (table 0x004c8040):
#   0  copy origin / window, state 2 and FALL THROUGH into it
#   2  the search, 40 cells a turn along the spiral from the origin, over LAND:
#      a jobless person of ours CARRYING wood → 4 (next 5); a wood source (a
#      tree or a pile — row flag 4, and FETCH_WOOD's scenery arm takes piles
#      too) on a cell `0x00518200(pos, 1)` passes → 4 (next 7); window used
#      up → 3
#   3  release the party (0x004f6840) and free
#   4  the attention lock `0x004f5c80(player, task, task+0x44)` → next
#   5  the carrier still live → park him, 6 (next 9); else → 3
#   6  the one-turn step (0x004f5d10) → next
#   7  gather TWO braves, two looks a turn: free ones nearest the origin
#      (`0x004f7dc0(player, 2, 2, -1, 1, pos, 0x20)`, route-checked by
#      `0x004f3a20`), else the site's own plan's crew beyond its second. A look
#      opening with two moves on (6, next 8); an empty look moves on with what
#      it has, or drops the lock and ends with none.
#   8  per brave: command 7 at the source, command 3 to the destination, command
#      9 there; drop the lock → 3.   9  as 8 without the source, for the carrier.
#
# The destination is the task's origin (the site) — a building's door when one
# stands there, else the plan's point; `task[+0xc]` (→ the base) has no setter
# found, so it is never set.
const TASK_TYPE_FETCH_WOOD := 1
const WOOD_SEARCH_PER_TURN := 40       # state 0's "40 cells a turn"
const WOOD_PEOPLE := 2                 # state 7 gathers two
const WOOD_GATHER_LOOKS := 2           # ...two looks a turn
const WOOD_STAGE_COUNTER := 200        # `cmp ..., 200 ; jle` — past this it fires
const WOOD_SITE_START := 0x30          # the construction spawn's window
const WOOD_SITE_END := 0x3fff

var wood_piles = null                  # sim/WoodPiles.gd
# (player, person, source {kind,...} or {} for a carrier, dest cell) -> bool:
# queue commands 7, 3, 9 on him (Main).
var order_fetch_wood: Callable = Callable()
var extra_wood: Dictionary = {}        # player -> {on, origin, d, c}


# DO EXTRA_WOOD_COLLECTION ON|OFF (1165, `0x0048dc83`) and DO
# SET_WOOD_COLLECTION_RADII d c x y (1166). The operand order of the radii is
# AMBIGUOUS in the notes: inner d, outer c, then the origin as half-cell bytes
# is the reading (cpscr028 writes `5 40 0 0`, i.e. origin = the base).
func set_wood_collection(player: int, token: int, args: Array) -> void:
	var cfg: Dictionary = extra_wood.get(player, {"on": false,
		"origin": Vector2i(-1, -1), "d": 0, "c": 0})
	if token == CMD_EXTRA_WOOD_COLLECTION:
		if args.size() > 0:
			var w := int(args[0].get("raw", 0))
			if w == T_ON:
				cfg["on"] = true
			elif w == T_OFF:
				cfg["on"] = false
	elif args.size() >= 2:
		cfg["d"] = int(args[0].get("value", 0))
		cfg["c"] = int(args[1].get("value", 0))
		cfg["origin"] = Vector2i(-1, -1)
		if args.size() >= 4:
			var ox := int(args[2].get("value", 0)) & 0xff
			var oy := int(args[3].get("value", 0)) & 0xff
			if ox != 0 or oy != 0:
				cfg["origin"] = Vector2i(PopWorld.wrapc(((ox & 0xfe) >> 1) + cell_shift.x),
					PopWorld.wrapc(((oy & 0xfe) >> 1) + cell_shift.y))
	extra_wood[player] = cfg


const CMD_EXTRA_WOOD_COLLECTION := 1165
const CMD_SET_WOOD_COLLECTION_RADII := 1166


# Module 10, `0x004e5810`.
func _brain_fetch_wood(player: int, slot: int) -> bool:
	var cfg: Dictionary = extra_wood.get(player, {})
	if not bool(cfg.get("on", false)):
		return false
	if not can_allocate(player, TASK_TYPE_FETCH_WOOD):
		return false
	var origin: Vector2i = cfg.get("origin", Vector2i(-1, -1))
	if origin.x < 0:
		origin = _base_cell(player)
	var d := int(cfg.get("d", 0))
	var c := int(cfg.get("c", 0))
	var start := 4 * d * (d - 1)
	var end := 4 * c * (c + 1) - start - 1
	allocate_task_at(player, slot, TASK_TYPE_FETCH_WOOD, {"origin": origin,
		"start": start, "end": end, "idx": start, "people": [], "via": "module"})
	return true


# The construction task's state-8 look, `0x004f6320(player, task)`: add the
# busy-slot count to `task+6`; past 200, zero it and, with a slot free and
# STATE_FETCH_WOOD allowing, spawn a wood fetch at the site. Which looks reach
# it (every look at a plan; at a building only while its stage stands still)
# is `construct_watch`'s.
func _construct_wood_look(player: int, t: Dictionary) -> void:
	t["wood_count"] = int(t.get("wood_count", 0)) + _busy_slots(player)
	if int(t["wood_count"]) <= WOOD_STAGE_COUNTER:
		return
	t["wood_count"] = 0
	var slot := _free_task_slot(player)
	if slot < 0 or not can_allocate(player, TASK_TYPE_FETCH_WOOD):
		return
	var site: Vector2i = t.get("site", Vector2i(-1, -1))
	if site.x < 0:
		return
	allocate_task_at(player, slot, TASK_TYPE_FETCH_WOOD, {"origin": site,
		"start": WOOD_SITE_START, "end": WOOD_SITE_END, "idx": WOOD_SITE_START,
		"people": [], "via": "site", "plan": int(t.get("plan", -1))})
	wood_spawned += 1
	if log_commands:
		print("AI_WOOD_SPAWN p=%d site=(%d,%d)" % [player, site.x, site.y])


var wood_spawned := 0


# A wood source on a cell: a pile first, else a tree (PersonCommands' order).
func _wood_source_at(c: Vector2i) -> Dictionary:
	if wood_piles != null:
		for id in wood_piles.at_cell(c):
			if wood_piles.wood_of(int(id)) > 0:
				return {"kind": "pile", "id": int(id)}
	if construction != null and construction.tree_wood(c.x, c.y) > 0:
		return {"kind": "tree", "cell": c}
	return {}


func _wood_carrier_at(player: int, c: Vector2i) -> Dictionary:
	if people == null:
		return {}
	for p in people.at_cell(c.x, c.y):
		if int(p.get("owner", -1)) == player and int(p.get("carrying", 0)) > 0 \
				and _is_jobless(p) and not PersonCommands.has_command(p):
			return p
	return {}


func _wood_end(player: int, slot: int, t: Dictionary, why: String, drop: bool) -> void:
	wood_outcomes[why] = int(wood_outcomes.get(why, 0)) + 1
	if log_commands:
		print("AI_WOOD_END p=%d why=%s" % [player, why])
	if drop:
		attention_release(player, slot)          # 0x004f6440
	t["state"] = 3                                # freed on the next step (0x4c7afd)


var wood_outcomes: Dictionary = {}


func _tick_fetch_wood(player: int, slot: int, t: Dictionary) -> void:
	match int(t["state"]):
		0:
			# 0x4c7ab2: copy the origin and window, state = 2, and run on into
			# the search (table 0x004c8040[2] = 0x4c7ad0) in the same step.
			t["idx"] = int(t["start"])
			t["state"] = 2
			_tick_fetch_wood(player, slot, t)
		2:
			var o: Vector2i = t["origin"]
			var looked := 0
			while looked < WOOD_SEARCH_PER_TURN:
				if int(t["idx"]) > int(t["end"]):
					_wood_end(player, slot, t, "exhausted", false)   # 0x4f89d0 == 2 -> 3
					return
				var off := spiral_off(int(t["idx"]))
				t["idx"] = int(t["idx"]) + 1
				looked += 1
				var c := Vector2i(PopWorld.wrapc(o.x + off.x), PopWorld.wrapc(o.y + off.y))
				if world != null and not world.is_land(c.x, c.y):
					continue
				var carrier := _wood_carrier_at(player, c)
				if not carrier.is_empty():
					t["people"] = [carrier]
					t["source_cell"] = c            # task+0 (0x4f8aa7)
					t["next"] = 5                   # 0x4c802c: -> 4, then 5
					t["state"] = 4
					return
				var src := _wood_source_at(c)
				# `FUN_00518200(&thing+0x3d, 1) == 0` (0x4f8ac6): a source the
				# stand test refuses is skipped and the spiral moves on.
				if not src.is_empty() and not _wood_source_standable(c):
					src = {}
				if not src.is_empty():
					t["source"] = src
					# task+0 (0x4f8b1a): the CELL the search saw it on, not the
					# thing. State 8 orders command 7 at the cell whether or
					# not the pile is still there (fetch_wood_stall.md 1.1).
					t["source_cell"] = c
					t["next"] = 7                   # 0x4c8014: count 0, -> 4, then 7
					t["state"] = 4
					return
		3:
			_task_end(player, slot)                      # 0x4c7afd: 0x004f6840 + free
		4:
			# 0x4c7b18: the attention lock `0x004f5c80(player, task, task+0x44)`.
			if attention_take(player, slot, t):
				t["state"] = int(t.get("next", 7))
		5:
			# 0x4c7b31: the carrier (task+6) still a live thing -> park him, the
			# one-turn step to 9 (state 6, +0x44 = 9); else -> 3.
			var cr: Array = t["people"]
			if cr.is_empty() or bool((cr[0] as Dictionary).get("dead", false)):
				t["state"] = 3
			else:
				t["next"] = 9
				t["state"] = 6
		6:
			t["state"] = int(t.get("next", 8))           # 0x004f5d10
		7:
			# 0x4c7bbf: two looks a turn. A look that opens with two in hand
			# moves on (6, then 8); a look that finds nobody moves on with what
			# it has, or drops the lock and ends with none; two looks that leave
			# the count at zero drop the lock and end (0x4c7dcd).
			var got: Array = t["people"]
			var o2: Vector2i = t["origin"]
			var scell: Vector2i = t.get("source_cell", o2)
			for _look in range(WOOD_GATHER_LOOKS):
				if int(t["state"]) != 7:
					break
				if got.size() >= WOOD_PEOPLE:          # 0x4c7c14: count >= 2
					t["next"] = 8
					t["state"] = 6
					continue
				# 0x4c7c43: `0x4f7dc0(player, 2, 2, -1, 1, task+0x32, 0x20)` —
				# a brave of class 0, 1 or 6 (0x20 skips the indoor classes
				# 2..5), the first within 9 cells of the origin, else the
				# nearest. The braves already taken are parked (state 0xe).
				var b: Dictionary = person_find(player, PopPerson.M_PERSON_BRAVE,
					PopPerson.M_PERSON_BRAVE, -1, 1, o2, WOOD_FIND_FLAGS, got)
				if not b.is_empty():
					# 0x4f3a20: can he get to the source cell? A brave who
					# cannot is NOT taken - and, the finder having no memory,
					# is the one the next look returns again.
					if _wood_route_ok(b, scell):
						got.append(b)
					continue
				# Else the site's crew, only when it numbers more than two:
				# the first live member from slot 0 who passes the route check.
				var plan = construction.get_plan(int(t.get("plan", -1))) \
					if construction != null and int(t.get("plan", -1)) >= 0 else null
				var taken := false
				if plan != null:
					var crew: Array = plan["crew"]
					if crew.size() > 2:
						for q in crew:
							if q is Dictionary and not (q in got) \
									and not bool(q.get("dead", false)) \
									and _wood_route_ok(q, scell):
								got.append(q)
								taken = true
								break
				if taken:
					continue
				# 0x4c7d8c: nobody at all on this look.
				if not got.is_empty():
					t["next"] = 8
					t["state"] = 6
				else:
					_wood_end(player, slot, t, "nobody", true)   # 0x4c7db0
			if int(t["state"]) == 7 and got.is_empty():
				_wood_end(player, slot, t, "nobody", true)       # 0x4c7dd9
		8, 9:
			var src2: Dictionary = (t.get("source", {}) as Dictionary).duplicate() \
				if int(t["state"]) == 8 else {}
			if not src2.is_empty():
				src2["cell"] = t.get("source_cell", Vector2i(-1, -1))
			var sent := 0
			for p in t["people"]:
				if order_fetch_wood.is_valid() and bool(order_fetch_wood.call(
						player, p, src2, Vector2i(t["origin"]))):
					sent += 1
			wood_sent += sent
			if log_commands:
				print("AI_WOOD_SEND p=%d sent=%d state=%d source=%s" % [player,
					sent, int(t["state"]), str(src2)])
			# 0x4c7ed3 / 0x4c7fd6: drop the lock after the commands -> 3.
			_wood_end(player, slot, t, "sent" if sent > 0 else "refused", true)
		_:
			_task_end(player, slot)


var wood_sent := 0
const WOOD_FIND_FLAGS := 0x20            # 0x4c7c34 the argument 0x20


# FETCH_WOOD state 8's destination word (0x4c7e00..0x4c7eaf, oracle
# `wood_dest`; docs/engine/decodes/fetch_wood_stall.md 1.3). `origin` is the
# task's word task+0x32 (x half-cell byte low, y high); `kind` the type of the
# thing on its cell (cell word +8 & 0x3ff; 0 = none); `door` the point the
# helper for that thing returns - FUN_004044b0 (a building's door) for type 2,
# FUN_004b9fc0 (a plan's door) for any other. Each byte is `(coord >> 8) &
# 0xfe`. Commands 3 and 9 are pushed at the result.
static func wood_dest_word(origin: int, kind: int, door: Vector2i) -> int:
	if kind == 0:
		return origin
	return (((door.x & 0xffff) >> 8) & 0xfe) | ((((door.y & 0xffff) >> 8) & 0xfe) << 8)

# `0x004f3a20(person, &cell)` (Main wires the planner): can he be routed to the
# source cell? Unset -> yes.
var wood_route: Callable = Callable()


func _wood_route_ok(p: Dictionary, cell: Vector2i) -> bool:
	if not wood_route.is_valid():
		return true
	if bool(wood_route.call(p, cell)):
		return true
	# Failure clears "my last plan failed" (+0x10 bit 0x10000000).
	p["flags2"] = int(p.get("flags2", 0)) & ~0x10000000
	return false


# FUN_00518200(point, 1) == 0 at the cell's centre (Vehicles.standable).
var wood_standable: Callable = Callable()


func _wood_source_standable(c: Vector2i) -> bool:
	if not wood_standable.is_valid():
		return true
	return bool(wood_standable.call(c))


# --- CASTING: FUN_004f4de0(player, spell, pos) ------------------------------
#
# How every computer-player job casts. No walking and no range test: it takes
# the player's shaman (`player+0x89d`; none -> nothing), snaps the target to its
# cell centre, pays — a one-off charge if the spell is held that way
# (0x004c29a0 == 3, 0x004c2b40/0x004c2b60), else the spell table's cost word,
# which constant.dat patches — and creates the spell thing (type 0xb) at the
# target, which is what poses the shaman and throws the shot six turns later.
# Then `player+0x5bd = attribs[SPELL_DELAY]`, the cooldown. The CALLERS check
# range and mana first. Main's `_ai_cast` is the same constructor the human's
# click reaches.
var cast_spell: Callable = Callable()   # (player, spell name, gx, gy) -> bool


func _shaman_of(player: int) -> Dictionary:
	if people == null:
		return {}
	for p in people.list:
		if int(p.get("owner", -1)) == player \
				and int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN \
				and not bool(p.get("dead", false)) \
				and (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) == 0:
			return p
	return {}


# --- MODULE 1, SHAMAN_GET_WILDS — FUN_004e5900 -------------------------------
#
#   if (wild men exist — 0x004f65d0 is `[0x89bc76] >= 1`) and gate(type 2):
#       allocate type 2
#
# --- ITS TASK, FUN_004c7370 -------------------------------------------------
#
#   0  from the base, 0x004f87f0: the world's wild men are tallied in an 8x8
#      grid of 16x16-cell SECTORS (0x8e03e4); take the sector holding the most
#      whose centre is within EXPANSION half-cells of the base — the straight
#      distance, isqrt(dx² + dy²) with each axis folded across the torus
#      (0x4f8867..0x4f88da) — ties to the nearer, and aim at the CENTROID of
#      its wild men. Found -> 2 (a 600-turn budget); none -> 3.
#      (An earlier reading compared the x delta alone: the delta is stored at
#      [esp+0x14] at 0x4f8894, but the isqrt's result is written to
#      [esp+0x18] at 0x4f88c5 with one argument still pushed, i.e. to the SAME
#      slot, so both later tests read the distance.)
#   2  the target moved off bad ground (0x004f5d30; none -> 3). The player
#      owns a boat or an airship (0x004f6af0 kinds 3 and 1: vehicles 3+4 and
#      1+2) -> 4 with no route test; else the shaman can walk there
#      (0x004f3a70) -> 4, else -> 3
#   3  release the party (0x004f6840: drops the lock if held), free
#   4  the attention lock `0x004f5c80(player, task, 5)` -> 5, else wait
#   5  the shaman free (0x004f25b0: state flag 8, `+0xaf == 0`): on hold -> 6;
#      else -> 3
#   6  a one-turn step -> 7
#   7  COMMAND 3: the shaman walks to the target; drop the lock (0x4c757e),
#      clock (`task+8`) = 0 -> 8
#   8  every step: `best` = wild men within three cells of the target
#      (0x004f79d0(pos, 3)); the clock gains the BUSY-SLOT count (0x00462750,
#      an add of ax to +8), and past 600 (a compare with 0x258, at-or-below continues) she is
#      STOPPED (queue cleared 0x00436ca0, 0x004e9b40, her idle state, aimed at
#      her own cell) unless she is aboard a vehicle -> 3. Else re-aim at
#      whichever of the four points 3 cells off the target (+x, -x, +y, -y
#      cumulatively: +6, -12, (+6, +6), -12 half-cell bytes) holds MORE wild
#      men, with no ground test. Then:
#        * she is MOVING (her state has no flag 8) and best <= 3: count the
#          wild men within three cells of HER (0x4f79d0(her pos, 3)); FIVE or
#          more (a signed compare with 4, at-or-below fails), she can cast (0x004c2d80), the mana pool
#          holds SPELL_CONVERT_WILD (`[0x5a84f2]`, patched by constant.dat) and
#          the bucket allows (0x004f2100(sh, 0x11)) -> CONVERT at the target
#          (0x004f4de0), command 3 to her own position (0x0043b2a0) -> 3.
#          Otherwise wait.
#        * else best == 0: stop her as above -> 3.
#        * else: her range `0x004c2e00(sh, 0x11)` (FUN_004c2e30's altitude-
#          scaled range >> 9, in cells), and if she can cast, the pool holds
#          the cost, range² >= the squared cell distance to the target
#          (0x0049c720) and the bucket allows -> CONVERT, command 3 to her own
#          position -> 3. Otherwise wait.
#   (every step, first) no shaman, or a shaman some task has claimed
#      (0x004f2430: `+0xaf != 0`) -> 3, run in the same step.
const TASK_TYPE_GET_WILDS := 2
const WILDS_SECTOR := 16
const WILDS_BUDGET := 0x258              # a 16-bit compare of +8 with 0x258
const ATTR_EXPANSION := 0


func _brain_get_wilds(player: int, slot: int) -> bool:
	if people == null or int(people.wild_count) < 1:    # [0x89bc76]
		return false
	if not can_allocate(player, TASK_TYPE_GET_WILDS):
		return false
	var s := allocate_task(player, TASK_TYPE_GET_WILDS, {})
	if log_commands:
		print("AI_BRAIN_WILDS p=%d slot=%d" % [player, s])
	return s >= 0


func _wild_count(at: Vector2i, r: int) -> int:
	var n := 0
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			for q in people.at_cell(at.x + dx, at.y + dy):
				if int(q.get("subtype", 0)) == PopPerson.M_PERSON_WILD:
					n += 1
	return n


# 0x004f87f0(player, &pos, 0, EXPANSION)
func _wild_sector_target(from: Vector2i, expansion: int) -> Vector2i:
	# The tally 0x8e03e4 is the count of wild men per sector (ours: counted
	# here, from the same list), and the list is the wild men's positions.
	var counts: Array = []
	counts.resize(64)
	counts.fill(0)
	var wilds: Array = []
	for q in people.list:
		if int(q.get("subtype", 0)) != PopPerson.M_PERSON_WILD or bool(q.get("dead", false)):
			continue
		var x := int(q.get("px", int(q["gx"]) * 512 + 256)) & 0xffff
		var y := int(q.get("py", int(q["gy"]) * 512 + 256)) & 0xffff
		var k := ((x >> 13) & 7) + ((y >> 10) & 0x38)
		counts[k] = mini(255, int(counts[k]) + 1)
		wilds.append(Vector2i(x, y))
	var r := wild_sector_pick(counts, wilds, (from.x * 2) & 0xfe, (from.y * 2) & 0xfe, expansion)
	if int(r[0]) == 0:
		return Vector2i(-1, -1)
	return Vector2i(int(r[1]) >> 1, int(r[2]) >> 1)


# FUN_004f87f0(player, &pos, 0, EXPANSION), whole; held to
# gamedata/oracle/wild_sector.json by test_engine_oracle. `counts` the 64-byte
# tally, `wilds` the wild-man list's positions (engine units), `bx`/`by` the
# base in half-cell bytes. Returns [found, x byte, y byte]: the sector with the
# most wild men whose centre ((k << 5) + 0x10 per axis) is within `expansion`
# of the base by isqrt of the folded squared delta, ties to the nearer, and the
# centroid of the listed wild men in it, `((pos >> 8) & 0xfe)` summed and
# divided. A sector the tally names with nobody listed in it answers 0.
static func wild_sector_pick(counts: Array, wilds: Array, bx: int, by: int, expansion: int) -> Array:
	var best := -1
	var best_n := 0
	var best_d := 100000                                  # the constant 0x186a0 loaded
	for k in range(64):
		var n := int(counts[k])
		if n == 0 or n < best_n:
			continue
		var dx := absi(bx - (((k & 7) << 5) + 0x10))
		if dx > 0x80:
			dx = 0x100 - dx
		var dy := absi(by - (((k >> 3) << 5) + 0x10))
		if dy > 0x80:
			dy = 0x100 - dy
		var d := PopWorld.isqrt(dx * dx + dy * dy)        # FUN_00586000
		if expansion < d:
			continue
		if n > best_n or (n == best_n and d < best_d):
			best = k
			best_n = n
			best_d = d
	if best < 0:
		return [0, 0, 0]
	var sx := 0
	var sy := 0
	var m := 0
	for w in wilds:
		var x: int = (w as Vector2i).x
		var y: int = (w as Vector2i).y
		if ((x >> 13) & 7) + ((y >> 10) & 0x38) == best:
			sx += (x >> 8) & 0xfe
			sy += (y >> 8) & 0xfe
			m += 1
	if m == 0:
		return [0, 0, 0]
	return [1, (sx / m) & 0xff, (sy / m) & 0xff]


func _wilds_end(player: int, slot: int, t: Dictionary, why: String) -> void:
	if log_commands:
		print("AI_WILDS_END p=%d state=%d why=%s pos=%s" % [player, int(t["state"]), why, str(t.get("pos"))])
	wilds_outcomes[why] = int(wilds_outcomes.get(why, 0)) + 1
	t["state"] = 3                            # freed on the task's next step


var wilds_outcomes: Dictionary = {}
# (shaman, base units) -> her casting range in engine units, FUN_004c2e30
# (Main._cast_range: the altitude band and the guard-tower bonus). Unset ->
# the base.
var cast_range_of: Callable = Callable()


# `0x004c2e00(sh, spell)`: her range >> 9, cells.
func _her_range_cells(sh: Dictionary, base: int) -> int:
	var r := base
	if cast_range_of.is_valid():
		r = int(cast_range_of.call(sh, base))
	# the sign-biased shift idiom for a divide by 512 (0x4c2e13): a signed
	# divide, toward zero — it matters for the overrun's negative range.
	return r / 512


# The stop GET_WILDS gives her when it gives up (0x4c75dd..0x4c770d, and again
# at 0x4c7867): unless she is aboard a vehicle, her queue is cleared
# (0x00436ca0), 0x004e9b40 and her idle state (unless her state is locked,
# `+0x0e & 0x10`), and her walk target is her own cell's centre.
func _wilds_stop(sh: Dictionary) -> void:
	if sh.has("veh") and int(sh.get("veh", -1)) >= 0:
		return                                  # aboard (+0x9f -> V, V+0x7a == her id)
	PersonCommands.clear(sh)
	sh["ordered"] = false
	sh.erase("ai_goal")
	sh["path"] = []
	sh["tx"] = int(sh["gx"])
	sh["ty"] = int(sh["gy"])
	if (int(sh.get("flags", 0)) & 0x100000) == 0:   # +0x0e & 0x10, the state lock
		var idle := PopPerson.idle_state(int(sh.get("subtype", PopPerson.M_PERSON_MEDICINE_MAN)))
		if people != null and people.has_method("set_state"):
			people.set_state(sh, idle)
		else:
			sh["state"] = idle
		sh["state_sub"] = 0


# State flag 8 (0x5a6f79[5*state] & 8) of her ENGINE state. Our people stay
# in state 10; `muster_view` is the engine state they stand for (a fight 0x19,
# a stand record's 1 / 0x11 / 0x13, the shaman's slotless 0x11), and an order
# being walked or a fight is not flag 8.
func _wilds_flag8(sh: Dictionary) -> bool:
	if bool(sh.get("ordered", false)) or int(sh.get("fight", 0)) != 0:
		return false
	var st := muster_view(sh).x
	return st >= 0 and st < PopPerson.STATE_FLAGS.size() \
		and (int(PopPerson.STATE_FLAGS[st]) & PopPerson.STATEFLAG_AVAILABLE) != 0


# `0x004f25b0`: state flag 8 and no claim (`+0xaf == 0`).
func _wilds_free(sh: Dictionary) -> bool:
	return _wilds_flag8(sh) and int(sh.get("ai_claim", 0)) == 0


func _wilds_cast(player: int, sh: Dictionary) -> bool:
	if not _shaman_can_cast(player, sh):                 # 0x004c2d80
		return false
	var cost := _constant("SPELL_CONVERT_WILD", 10000)   # [0x5a84f2]
	if mana_of.is_valid() and float(mana_of.call(player)) * float(_max_mana()) < float(cost):
		return false
	return true


func _wilds_fire(player: int, slot: int, t: Dictionary, sh: Dictionary, tgt: Vector2i, best: int) -> void:
	if cast_spell.is_valid() and bool(cast_spell.call(player, "convert", tgt.x, tgt.y)):
		spell_cooldown[player] = attrib_of(player, ATTR_SPELL_DELAY)   # 0x004f4f24
		if log_commands:
			print("AI_CAST_CONVERT p=%d at (%d,%d) wild=%d" % [player, tgt.x, tgt.y, best])
	# 0x0043b2a0(sh, &sh+0x3d): command 3 to where she stands.
	if order_party_to.is_valid():
		order_party_to.call(player, [sh], int(sh["gx"]), int(sh["gy"]))
	_wilds_end(player, slot, t, "cast")


const WILDS_NEAR_HER := 4                 # a signed compare with 4, at-or-below fails, at 0x4c77fa
const WILDS_BEST_NEAR := 3                # a signed compare with 3, greater fails, at 0x4c77c3
const SPELL_ID_CONVERT := 0x11


func _tick_get_wilds(player: int, slot: int, t: Dictionary) -> void:
	var sh := _shaman_of(player)
	# 0x4c738c..0x4c73a7: no shaman, or one a task holds -> 3, this step.
	if sh.is_empty() or person_claimed(sh):
		if log_commands:
			print("AI_WILDS_END p=%d state=%d why=%s" % [player, int(t["state"]),
				"no-shaman" if sh.is_empty() else "claimed"])
		_task_end(player, slot)
		return
	match int(t["state"]):
		0:
			# CONVERT_AT_MARKER (0x4c73df..0x4c73f7): one shot, aim there instead
			# of searching sectors.
			var c := _wild_sector_target(_base_cell(player), attrib_of(player, ATTR_EXPANSION))
			if convert_marker.has(player):
				c = convert_marker[player]
				convert_marker.erase(player)
			if c.x < 0:
				_wilds_end(player, slot, t, "no-sector")
				return
			t["pos"] = c
			t["timer"] = 0
			t["state"] = 2
		2:
			# 0x004f5d30: a target on bad ground (0x00518200 — water here) is
			# moved to the first of the 24 spiral cells round it that is
			# not; none of them -> give up.
			var c2: Vector2i = t["pos"]
			if world != null and not world.is_land(c2.x, c2.y):
				var moved := false
				for k in range(24):
					var o := spiral_rot(k, 0)
					var cc := Vector2i(PopWorld.wrapc(c2.x + o.x), PopWorld.wrapc(c2.y + o.y))
					if world.is_land(cc.x, cc.y):
						c2 = cc
						moved = true
						break
				if not moved:
					_wilds_end(player, slot, t, "sea")
					return
				t["pos"] = c2
			# 0x4c7474..0x4c748b: a player with a boat or an airship skips the
			# route test.
			var fam: Array = AIVehicleTasks.family_vehicles(self, player)
			var craft := int(fam[0]) + int(fam[1]) + int(fam[2]) + int(fam[3])
			if craft == 0 and world != null \
					and not nav.reachable(world, int(sh["gx"]), int(sh["gy"]), c2.x, c2.y):
				_wilds_end(player, slot, t, "unreachable")
				return
			t["state"] = 4
		3:
			_task_end(player, slot)                      # 0x4c74d6
		4:
			if attention_take(player, slot, t):          # 0x004f5c80(.., 5)
				t["state"] = 5
		5:
			if _wilds_free(sh):
				t["state"] = 6
			else:
				if log_commands:
					print("AI_WILDS_SHAMAN ordered=%s fight=%d state=%d idle=%d" % [str(sh.get("ordered", false)),
						int(sh.get("fight", 0)), int(sh.get("state", 0)),
						PopPerson.idle_state(PopPerson.M_PERSON_MEDICINE_MAN)])
				_wilds_end(player, slot, t, "shaman-busy")
		6:
			t["state"] = 7
		7:
			var c3: Vector2i = t["pos"]
			if order_party_to.is_valid():
				order_party_to.call(player, [sh], c3.x, c3.y)
			attention_release(player, slot)              # 0x4c757e
			t["timer"] = 0
			t["state"] = 8
		8:
			var at: Vector2i = t["pos"]
			var best := _wild_count(at, 3)                  # 0x4f79d0(pos, 3)
			t["timer"] = int(t["timer"]) + _busy_slots(player)   # 0x00462750
			if int(t["timer"]) > WILDS_BUDGET:
				_wilds_stop(sh)
				_wilds_end(player, slot, t, "budget")
				return
			for o in [Vector2i(3, 0), Vector2i(-6, 0), Vector2i(3, 3), Vector2i(0, -6)]:
				at = Vector2i(PopWorld.wrapc(at.x + o.x), PopWorld.wrapc(at.y + o.y))
				var n := _wild_count(at, 3)
				if n > best:
					best = n
					t["pos"] = at
			var tgt: Vector2i = t["pos"]
			var her := Vector2i(int(sh["gx"]), int(sh["gy"]))
			var still := _wilds_flag8(sh)
			if log_commands and int(t["timer"]) % 100 == 1:
				print("AI_WILDS_WALK p=%d shaman=(%d,%d) target=(%d,%d) wild=%d still=%s"
					% [player, her.x, her.y, tgt.x, tgt.y, best, str(still)])
			if not still and best <= WILDS_BEST_NEAR:
				# 0x4c77cc: on the way, five or more wild men round HER will do.
				if _wild_count(her, 3) > WILDS_NEAR_HER and _wilds_cast(player, sh) \
						and may_cast_spell(player, SPELL_ID_CONVERT):
					_wilds_fire(player, slot, t, sh, tgt, best)
				return
			if best == 0:
				_wilds_stop(sh)                         # 0x4c7867
				_wilds_end(player, slot, t, "no-wild")
				return
			# 0x4c79a1: the range test.
			var d2 := cell_dist2(tgt, her)
			var r := _her_range_cells(sh, _constant("SP_W_RANGE_CONVERT_WILD", 8192))
			if _wilds_cast(player, sh) and r * r >= d2 \
					and may_cast_spell(player, SPELL_ID_CONVERT):
				_wilds_fire(player, slot, t, sh, tgt, best)
		_:
			_task_end(player, slot)


# --- MODULE 4, HOUSE_A_PERSON — FUN_004e5950 ---------------------------------
#
#   gate(type 3) ; p = 0x004f8cb0(player) ; p ? allocate type 3 with p
#
# 0x004f8cb0 walks his people twice. FIRST: one who is not a ghost, (when
# `[0x89d17c] & 0x10`, a brave), not busy (0x004f7720), JOBLESS (0x004f25b0:
# state flags bit 8 and +0xaf clear), not indoors, +0x76 bit 0x800 clear and
# not the shaman — the first such is the one to house. SECOND, only if there is
# nobody outside: someone indoors in a dwelling (not a guard tower) that is a
# large hut or holds him alone — to move him somewhere fuller (PASS 2 below,
# `house_pass2`). The 0x800 bit of +0x76 - DECODED 2026-10-21
# (ai_worship_residue.md section 7): "reserved
# for training", set on people the TRAIN (6) / BUILD_VEHICLE (16) tasks gather
# and on a person walking into a trainer, cleared by every state entry
# (People.RESERVED_TRAIN); pass 1 below honours it.
const TASK_TYPE_HOUSE := 3


func _brain_house(player: int, slot: int) -> bool:
	if not can_allocate(player, TASK_TYPE_HOUSE):
		return false
	var braves_only := (game_flags & 0x10) != 0      # DONT_HOUSE_SPECIALISTS
	for p in people.list:
		if int(p.get("owner", -1)) != player or not _is_jobless(p):
			continue
		if bool(p.get(PopPerson.RESERVED_TRAIN, false)):
			continue                                    # +0x76 & 0x800 (0x4f8d02)
		if braves_only and int(p.get("subtype", 0)) != PopPerson.M_PERSON_BRAVE:
			continue
		if buildings != null and buildings.is_lodger(p):
			continue
		var s := allocate_task(player, TASK_TYPE_HOUSE, {"person": p})
		if log_commands:
			print("AI_BRAIN_HOUSE p=%d %s at (%d,%d) slot=%d"
				% [player, PopPerson.type_name(int(p["subtype"])), int(p["gx"]),
					int(p["gy"]), s])
		return s >= 0
	# PASS 2 (0x4f8cb0, R.8): nobody outdoors — the first person (same brave rule)
	# who is INDOORS in a dwelling (typerec+0x48 & 0x20, not a drum tower) that
	# is a LARGE HUT or holds exactly one occupant, to be rehoused in a fuller
	# small hut by the executor's ladder.
	if buildings == null:
		return false
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != player:           # no state test (0x4f8d42..0x4f8dd4)
			continue
		var sub := int(b.get("subtype", 0))
		if sub == 4 or _bed_value(buildings.types, sub) == 0:
			continue
		if sub != 3 and int(b.get("occupants", 0)) != 1:
			continue
		for q in b["lodgers"]:
			if not (q is Dictionary) or bool(q.get("dead", false)):
				continue
			if braves_only and int(q.get("subtype", 0)) != PopPerson.M_PERSON_BRAVE:
				continue
			if int(q.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN:
				continue
			var s2 := allocate_task(player, TASK_TYPE_HOUSE, {"person": q, "indoors": int(id)})
			house_pass2 += 1
			if log_commands:
				print("AI_BRAIN_HOUSE2 p=%d %s from building %d slot=%d"
					% [player, PopPerson.type_name(int(q["subtype"])), int(id), s2])
			return s2 >= 0
	return false


var house_pass2 := 0


# --- THE HOUSE_A_PERSON EXECUTOR — FUN_004c81a0 -----------------------------
#
#   0  the person gone -> 3. Otherwise look for a dwelling (0x004f8b30) from
#      where he stands: none -> 3; found and he is already in it -> 3; found
#      -> 4. (Anything else: look again next turn.)
#   3  release the party (0x004f6840: drops the attention lock if this slot
#      holds it), free
#   4  the attention lock `0x004f5c80(player, task, 5)` (0x4c82f8): granted ->
#      5, else wait here
#   5  still free (0x004f25b0) and not +0x77 & 8: on hold (state 0x0e) -> 6;
#      else -> 3
#   6  a one-turn step -> 7
#   7  the dwelling still his and finished: COMMAND 8 into it, drop the lock
#      (0x4c841f) -> 3; else drop the lock (0x4c8451) -> 3
#
# Every exit goes through state 3, so the slot is freed on the task's NEXT
# step, not in the step that decided to end.
#
# 0x004f8b30, the dwelling: among his FINISHED dwellings (typerec+0x48 bit
# 0x20) that are not guard towers and have a bed free, it prefers, in order,
# one within ten cells (squared cell distance 100, 0x0049c720) that is not a
# large hut and has EXACTLY one bed left; then the nearest that is not a large
# hut; then the last within ten cells not a large hut; then the last at all.
const HOUSE_NEAR2 := 0x64


func _tick_house(player: int, slot: int, t: Dictionary) -> void:
	var p: Dictionary = t["person"]
	match int(t["state"]):
		0:
			if bool(p.get("dead", false)):
				t["state"] = 3
				return
			var home := _find_dwelling(player, Vector2i(int(p["gx"]), int(p["gy"])))
			if home.is_empty():
				t["state"] = 3
				return
			if t.has("indoors") and int(home["id"]) == int(t["indoors"]):
				t["state"] = 3                  # found, and he is already in it
				return
			t["home"] = int(home["id"])
			t["state"] = 4
		4:
			if attention_take(player, slot, t):          # 0x004f5c80(.., 5)
				t["state"] = 5
		5:
			if not bool(p.get("dead", false)) and _is_jobless(p):
				# 0x4c8343..0x4c835d: unless locked, ON HOLD - parked in state
				# 0xe through the enter (one speed roll, park_person) - and on
				# to 6 either way (rng_parity.md §3.4, level 1 turn 68).
				park_person(p)
				t["state"] = 6
			else:
				t["state"] = 3
		6:
			t["state"] = 7
		7:
			var sent := false
			var b = buildings.get_building(int(t["home"])) if buildings != null else null
			if b != null and int(b.get("owner", -1)) == player \
					and int(b.get("state", 2)) != PopBuildings.STATE_UNDER_CONSTRUCTION \
					and order_persons_into.is_valid():         # 0x4c83ea: state != 1
				sent = true
				if t.has("indoors") and buildings.eject_person(int(t["indoors"]), p) \
						and eject_from_building.is_valid():
					eject_from_building.call(int(t["indoors"]), p)
				var n := int(order_persons_into.call(player, [p], int(b["id"])))
				if log_commands:
					print("AI_HOUSE_SEND p=%d building=%d sent=%d" % [player, int(b["id"]), n])
			attention_release(player, slot)              # 0x4c841f / 0x4c8451
			# Both arms restore the player's parked people: the send through
			# 0x4359b0 + 0x418ce0 (0x4c842e..0x4c8439, holding the new command 8,
			# so state 10's enter rolls), the refusal through 0x4f65e0, which
			# clears each queue first (unpark_clear: nothing is drawn).
			if sent:
				unpark_all(player)
			else:
				unpark_clear(player)
			t["state"] = 3
		_:
			_task_end(player, slot)                      # 3: 0x004f6840 + free


func _find_dwelling(player: int, at: Vector2i) -> Dictionary:
	if buildings == null:
		return {}
	var nearest := {}
	var nearest_d := 0x7fffffff
	var one_left := {}
	var near_any := {}
	var last_any := {}
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != player or int(b.get("state", 0)) != PopBuildings.STATE_NORMAL:
			continue                                    # 0x4f8b63: state == 2
		var st := int(b.get("subtype", 0))
		if st == 4 or _bed_value(buildings.types, st) == 0:
			continue
		var cap: int = buildings.types.capacity(st)
		var occ := int(b.get("occupants", 0))
		if cap <= occ:
			continue
		last_any = b
		var dx := PopWorld.wrap_delta(at.x, int(b["gx"]))
		var dy := PopWorld.wrap_delta(at.y, int(b["gy"]))
		var d := dx * dx + dy * dy
		if d <= nearest_d and st != 3:
			nearest = b
			nearest_d = d
		if d > HOUSE_NEAR2 or st == 3:
			continue
		near_any = b
		if cap - occ == 1:
			one_left = b
	for pick in [one_left, nearest, near_any, last_any]:
		if not (pick as Dictionary).is_empty():
			return pick
	return {}


# --- MODULE 2, TRAIN_PEOPLE — FUN_004e59a0 -----------------------------------
#
#   gate(type 6)
#   for (building B, attr A, person P) in words 0x5d5508 / 0x5d5500 / 0x5d5510:
#       (5 TEMPLE, PREF_RELIGIOUS_PEOPLE 6, PREACHER 4)
#       (6 SPY HUT, PREF_SPY_PEOPLE 5, SPY 5)
#       (7 WARRIOR HUT, PREF_WARRIOR_PEOPLE 7, WARRIOR 3)
#       (8 FIREWARRIOR HUT, PREF_FIREWARRIOR_PEOPLE 8, FIREWARRIOR 6)
#     eligible when B is available, `attribs[A] * population / 100` is more than
#     the P he has (so PREF_*_PEOPLE is a PERCENTAGE of the tribe), he has a B,
#     and one of his B is finished (0x004f36d0: state == 2, its id)
#   pick one eligible at random (rand % n)
#   go only if the building's capacity (typerec+0x20) is at most the people he
#   could send: 0x004f67b0, his people in a state whose flags byte has bit 8
#   (the jobless states — 17 above all), plus 0x004f6730, his people in state
#   0xa / 0x21 whose current command is an unfinished command 6 (a building
#   order — a construction crew; `_building_order_count`)
#   allocate type 6 with that building
#
# `population` is `player+0x91d`, the per-turn tally that skips ghosts
# (0x004ecda4). "Jobless" is 0x004f25b0's state flag 8 (1, 13, 17, 18, 19, 21,
# 30) read through this sim's state model: an own person in his idle state with
# no current command (Person.command_type: no queue head, no crew command 6, no
# walk, no hut order), not fighting, not aboard, not a ghost — the engine's
# 17/19 at rest and 0x15 indoors — and never the shaman (0x004f67b0).
const TASK_TYPE_TRAIN := 6
const TRAIN_TABLE := [[5, 6, 4], [6, 5, 5], [7, 7, 3], [8, 8, 6]]
const ATTR_MAX_TRAIN_AT_ONCE := 33
var order_persons_into: Callable = Callable()   # (player, persons, building id) -> int


# 0x004f36d0: the first building on the player's list (+0x885, next +8) of
# this subtype whose state is exactly 2 (a byte compare of +0x2c with 2, equal accepts, at
# 0x4f36f6) — its index, else 0. No plan test: a finished trainer whose plan
# is still standing clear (the crew's job 9) is already "finished" here
# (ai_build_order.md §4.1; oracle `ai_finished_bldg`).
func _finished_building_of(player: int, subtype: int) -> Dictionary:
	var pool := player_buildings(player)
	var rows: Array = []
	for b in pool:
		rows.append([int(b.get("subtype", 0)), int(b.get("state", PopBuildings.STATE_NORMAL))])
	var k := finished_pick_core(rows, subtype)
	return pool[k] if k >= 0 else {}


# The arithmetic of 0x004f36d0 over [[subtype, state], ...] in list order:
# the first row of `subtype` in state 2, else -1.
static func finished_pick_core(rows: Array, subtype: int) -> int:
	for i in range(rows.size()):
		if int(rows[i][0]) == subtype and int(rows[i][1]) == 2:
			return i
	return -1


func _population(player: int) -> int:
	var n := 0
	if people == null:
		return 0
	for p in people.list:
		if int(p.get("owner", -1)) == player and not bool(p.get("dead", false)) \
				and (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) == 0:
			n += 1
	return n


func _jobless(player: int) -> int:
	var n := 0
	for p in people.list:
		if int(p.get("owner", -1)) == player and _is_jobless(p):
			n += 1
	return n


# --ai-log witness: the first term of `_is_jobless` that refuses `p`.
func jobless_why(p: Dictionary) -> String:
	if bool(p.get("dead", false)): return "dead"
	if int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN: return "shaman"
	if (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) != 0: return "ghost"
	if int(p.get("ai_claim", 0)) != 0: return "claim%d" % int(p.get("ai_claim", 0))
	if int(p.get("held", 0)) != 0: return "held"
	if int(p.get("fight", 0)) != 0: return "fight"
	if p.has("yard"): return "yard"
	if bool(p.get("ordered", false)): return "ordered:c%d" % PopPerson.command_type(p)
	if int(p.get("to_hut", 0)) != 0: return "to_hut"
	if int(p.get("plan", -1)) >= 0 and construction != null \
			and construction.get_plan(int(p["plan"])) != null:
		return "plan"
	if int(p.get("plan", -1)) < 0 and PopPerson.command_type(p) != PopPerson.CMD_NONE:
		return "cmd%d" % PopPerson.command_type(p)
	if _in_trainer(p): return "trainee"
	if int(p.get("state", 0)) != PopPerson.idle_state(int(p.get("subtype", 0))):
		return "state%d" % int(p.get("state", 0))
	return "FREE"


func _is_jobless(p: Dictionary) -> bool:
	if bool(p.get("dead", false)) or int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN:
		return false
	if (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) != 0:
		return false
	if int(p.get("ai_claim", 0)) != 0:
		return false                   # 0x4f25c3: +0xaf (group 99: an ONLY_STAND guard)
	if int(p.get("held", 0)) != 0 or int(p.get("fight", 0)) != 0:
		return false
	if p.has("yard"):
		return false                   # working a vehicle yard: command 8, state 10
	if bool(p.get("ordered", false)) or int(p.get("to_hut", 0)) != 0:
		return false
	if int(p.get("plan", -1)) >= 0 and construction != null \
			and construction.get_plan(int(p["plan"])) != null:
		return false
	if int(p.get("plan", -1)) < 0 and PopPerson.command_type(p) != PopPerson.CMD_NONE:
		return false                   # state 10 running a command (guard 0xb, preach ...)
	if _in_trainer(p):
		return false                   # a trainee: state 10, command 8 (0x4d8220)
	# State flag 8: his idle state, or 0x15 indoors. A hut lodger keeps his
	# idle state in this sim, but a TOWER occupant is in 0x15 itself
	# (TowerOccupant.STATE_IN_BUILDING), and 0x5a6f79[5*0x15] = 8, so
	# 0x004f67b0 counts him once his job has let him go (+0xaf == 0).
	var st := int(p.get("state", 0))
	return st == PopPerson.idle_state(int(p.get("subtype", 0))) \
		or st == PopTower.STATE_IN_BUILDING


# `0x004e59a0` as a pure function of its inputs, so the oracle
# (`gamedata/oracle/ai_train_module.json`, the routine run in Unicorn) can hold
# it. Per row k of TRAIN_TABLE (building B, attribute A, person P):
#   avail[k]     0x408dd0(B, tribe)               (0x4e59ee)
#   attrs[k]     attribs[A]                       (byte 0x9607ea + 0x30 tribe + A)
#   have[k]      the tribe's count of P           (word player+0xa27 + 2P)
#   bcount[k]    the tribe's count of B           (word player+0xb7d + 2B, > 0)
#   finished[k]  0x4f36d0(player, B) != 0         (a finished B: state == 2)
# eligible = avail && attrs * pop / 100 > have (signed idiv, `jle` refuses
# equality) && bcount > 0 && finished. None -> 0 with NO draw. Otherwise one
# draw of the game RNG (`*0x24a1 + 0x24df ; ror 13`, 0x4e5a87..0x4e5ab8), the
# (r % n)-th eligible row (unsigned div); then `caps[k] <= jobless + crew`
# (0x4e5ae1..0x4e5b15: 0x4f67b0 + 0x4f6730, capacity byte typerec+0x20 at
# 0x5a7248 + 0x4c B), else 0; then allocate type 6 on 0x4f36d0's building.
static func train_module_core(gate: int, avail: Array, attrs: Array, pop: int,
		have: Array, bcount: Array, finished: Array, jobless: int, crew: int,
		caps: Array, seed: int) -> Dictionary:
	var out := {"ret": 0, "pick": -1, "seed_after": seed}
	if gate == 0:
		return out
	var ok: Array = []
	for k in range(4):
		var e := int(avail[k]) != 0
		if e:
			var share: int = int(attrs[k]) * pop
			share = int(share / 100) if share >= 0 else -int(-share / 100)
			e = share > int(have[k])
		if e:
			e = int(bcount[k]) > 0 and int(finished[k]) != 0
		if e:
			ok.append(k)
	if ok.is_empty():
		return out
	var s := (seed * 0x24a1 + 0x24df) & 0xffffffff
	s = ((s >> 13) | (s << 19)) & 0xffffffff
	out["seed_after"] = s
	var k: int = int(ok[s % ok.size()])
	out["pick"] = k
	if int(caps[k]) > jobless + crew:
		return out
	out["ret"] = 1
	return out


func _brain_train(player: int, slot: int) -> bool:
	if not can_allocate(player, TASK_TYPE_TRAIN) or people == null:
		return false                               # the gate (no draw)
	var pop := _population(player)
	var avail: Array = []
	var attrs: Array = []
	var have: Array = []
	var bcount: Array = []
	var fin: Array = []
	var caps: Array = []
	for row in TRAIN_TABLE:
		var b_type := int(row[0])
		avail.append(1 if _building_available(player, b_type) else 0)
		attrs.append(attrib_of(player, int(row[1])))
		have.append(people.count(player, int(row[2])))
		bcount.append(count_of_type(player, b_type))
		fin.append(0 if _finished_building_of(player, b_type).is_empty() else 1)
		caps.append(buildings.types.capacity(b_type) if buildings != null else 0)
	var jobless := _jobless(player)
	var crew := _building_order_count(player)      # 0x4f6730: command 6, a crew
	var r := train_module_core(1,
		avail, attrs, pop, have, bcount, fin, jobless, crew, caps, rng_seed)
	rng_seed = int(r["seed_after"])
	if int(r["ret"]) == 0:
		if log_commands and int(r["pick"]) >= 0:
			print("AI_BRAIN_TRAIN_REFUSED p=%d subtype=%d cap=%d jobless=%d crew=%d"
				% [player, int(TRAIN_TABLE[int(r["pick"])][0]), int(caps[int(r["pick"])]), jobless, crew])
		return false
	var b := _finished_building_of(player, int(TRAIN_TABLE[int(r["pick"])][0]))
	var s := allocate_task(player, TASK_TYPE_TRAIN, {"building": int(b["id"]), "want_arg": 0})
	if log_commands:
		print("AI_BRAIN_TRAIN p=%d building=%d (%s) slot=%d turn=%d"
			% [player, int(b["id"]), buildings.types.name_of(int(TRAIN_TABLE[int(r["pick"])][0])), s, _log_turn])
	return s >= 0


# --- THE TRAIN_PEOPLE EXECUTOR — FUN_004c8490, state word +0x78 --------------
#
#   (the building gone -> release, free)
#   0  -> 2, and on into 2's arm
#   2  by the building's subtype pick (P, A): temple (4, 6), spy hut (5, 5),
#      warrior hut (3, 7), firewarrior hut (6, 8). want = the allocation's own
#      count, or if 0: attribs[A] * population / 100 - his P - those already
#      on their way to train (0x004f2ac0), floored at 0, capped at
#      MAX_TRAIN_AT_ONCE. Throw out every occupant who is not a brave, and if
#      the building is full, the last one too. want ? -> 3 : -> 8
#   3  the attention lock `0x004f5c80(player, task, 4)` -> 4, else wait
#   4  gather up to want (at most 100) braves near the building (0x004f8490),
#      put them on hold; still short -> stay; got some -> 5; got none and
#      none before -> drop the lock, 8
#   5  a one-turn step -> 6
#   6  still his and finished: COMMAND 8, "go into that building", for the
#      gathered braves, drop the lock -> 7; otherwise drop it -> 8
#   7  wait until the building is full or 300 turns have passed -> 8
#   8  release and free
const TRAIN_WAIT := 0x12c


func _tick_train(player: int, slot: int, t: Dictionary) -> void:
	var b = buildings.get_building(int(t["building"])) if buildings != null else null
	if b == null:
		_task_end(player, slot)                  # 0x4c88b8: 0x004f6840 + free
		return
	match int(t["state"]):
		0, 2:
			var p_sub := 0
			var attr := 0
			for row in TRAIN_TABLE:
				if int(row[0]) == int(b["subtype"]):
					p_sub = int(row[2])
					attr = int(row[1])
			var want := int(t.get("want_arg", 0))
			if want == 0 and p_sub > 0:
				want = attrib_of(player, attr) * _population(player) / 100 \
						- people.count(player, p_sub) \
						- _walking_to_train(player, int(b["subtype"]), slot)
				want = clampi(want, 0, attrib_of(player, ATTR_MAX_TRAIN_AT_ONCE))
			t["want"] = want
			t["got"] = 0
			t["party"] = []
			t["state"] = 3 if want != 0 else 8
			if log_commands:
				print("AI_TRAIN_WANT p=%d slot=%d building=%d subtype=%d want=%d arg=%d pop=%d have=%d walking=%d" % [
					player, slot, int(b["id"]), int(b["subtype"]), want, int(t.get("want_arg", 0)),
					_population(player), people.count(player, p_sub) if p_sub > 0 else -1,
					_walking_to_train(player, int(b["subtype"]), slot)])
		3:
			if attention_take(player, slot, t):          # 0x004f5c80(.., 4) at 0x4c8517
				t["state"] = 4
		4:
			# 0x4c8527..0x4c8574: `0x4f8490(p, 2, 2, b+0x24, 1, b's cell, 6,
			# want, buf)` — the shared gather, braves only, NEAREST THE
			# BUILDING, flags 6 (2: a guard/patrol, or a preach/wander inside the
			# base radius, is free; 4: a construction crew's command 6 is free),
			# and nobody standing inside this building. A hut LODGER is free
			# (state 0x15 has flag 8), so the trainees come out of the huts.
			var got := _train_gather(player, b, mini(int(t["want"]), 100))
			for p in got:
				p[PopPerson.RESERVED_TRAIN] = true       # `or byte [ebx+0x77], 8` (0x4c85ce)
			(t["party"] as Array).append_array(got)
			t["got"] = int(t["got"]) + got.size()
			t["want"] = int(t["want"]) - got.size()
			if got.is_empty():
				if log_commands and int(t["got"]) == 0:
					var why := {}
					for q in people.list:
						if int(q.get("owner", -1)) != player or int(q.get("subtype", 0)) != PopPerson.M_PERSON_BRAVE:
							continue
						var k := "ok"
						if bool(q.get("dead", false)): k = "dead"
						elif (int(q.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) != 0: k = "inside"
						elif int(q.get("ai_claim", 0)) != 0: k = "claim"
						elif q.has("yard"): k = "yard"
						elif int(q.get("plan", -1)) >= 0: k = "plan"
						elif bool(q.get("ordered", false)) or int(q.get("to_hut", 0)) != 0: k = "ordered"
						elif bool(q.get(PopPerson.RESERVED_TRAIN, false)): k = "rsv"
						elif PopPerson.command_type(q) != PopPerson.CMD_NONE: k = "cmd%d" % PopPerson.command_type(q)
						elif int(q.get("state", 0)) != PopPerson.idle_state(2): k = "st%d" % int(q.get("state", 0))
						why[k] = int(why.get(k, 0)) + 1
					print("AI_TRAIN_NOBODY p=%d slot=%d building=%d braves=%s" % [
						player, slot, int(b["id"]), str(why)])
				if int(t["got"]) > 0:
					t["state"] = 5
				else:
					attention_release(player, slot)      # 0x4c861f
					t["state"] = 8
			elif int(t["want"]) <= 0:
				t["state"] = 5
		5:
			t["state"] = 6
		6:
			# 0x4c8652..0x4c865d: still his, and not in state 1
			if int(b.get("owner", -1)) == player \
					and int(b.get("state", 2)) != PopBuildings.STATE_UNDER_CONSTRUCTION:
				var n2 := 0
				if order_persons_into.is_valid():
					n2 = int(order_persons_into.call(player, t["party"], int(b["id"])))
				if log_commands:
					print("AI_TRAIN_SEND p=%d building=%d sent=%d turn=%d" % [player, int(b["id"]), n2, _log_turn])
				attention_release(player, slot)          # 0x4c8677
				t["waited"] = 0
				t["state"] = 7
			else:
				attention_release(player, slot)          # 0x4c86b0
				t["state"] = 8
		7:
			# 0x462750's result added to the dword at +0xc, at 0x004c86d0: the clock gains
			# the number of BUSY slots, not 1 — this slot is stepped once per
			# round of the busy ones, so 300 is TURNS (decodes/train_wait_clock.md).
			t["waited"] = int(t["waited"]) + _busy_slots(player)
			if int(b.get("occupants", 0)) >= buildings.capacity_of(b) \
					or int(t["waited"]) > TRAIN_WAIT:
				t["state"] = 8
		_:
			_train_party_restored(t)
			_task_end(player, slot)                  # 0x4c8715: 0x004f6840 + free


# The TRAIN executor parks every brave it gathers in state 0xe and marks him
# `+0x76 |= 0x800` (0x4c85b2..0x4c85ce); the parked are restored to their own
# state afterwards (0x418ce0 / 0x4f65e0), and that state entry's prologue
# clears the mark (0x4d282a). Ours never parks them, so the clear is done here
# for the party the task did not send on (a sent man's command start cleared
# it, and command 8's first step into the trainer set it again: Main).
func _train_party_restored(t: Dictionary) -> void:
	for p in t.get("party", []):
		if p is Dictionary and int((p as Dictionary).get("to_hut", 0)) == 0:
			(p as Dictionary).erase(PopPerson.RESERVED_TRAIN)

# TRAIN state 4's gather, `0x004f8490(player, 2, 2, bldg, 1, pos, 6, want,
# buf)` (call at 0x4c856f): `bldg` is the trainer's thing index `word[b+0x24]`,
# `pos` its cell (`b+0x3d/+0x3f >> 8 & 0xfe`), flags 6. The candidate and
# available tests are `_gather_available`'s (the finder's own, oracle
# ai_gather; a hut lodger is free), `bldg` drops anyone standing inside the
# trainer itself (`+0xe & 0x80` and the cell's building, 0x4f861f..0x4f8670),
# and the order is class-major, nearest-first (0x4f8390). Nobody is claimed:
# the task marks them `+0x76 |= 0x800` and nothing else.
func _train_gather(player: int, b: Dictionary, want: int) -> Array:
	var out: Array = []
	if people == null or want <= 0:
		return out
	var bid := int(b["id"])
	var cands: Array = []
	for p in people.list:
		if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
			continue
		if int(p.get("subtype", 0)) != PopPerson.M_PERSON_BRAVE:
			continue
		if (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) != 0 and buildings != null \
				and buildings.building_on_cell(int(p.get("gx", -1)), int(p.get("gy", -1))) == bid:
			continue
		if not _gather_available(player, p, PopPerson.M_PERSON_BRAVE, 6):
			continue
		cands.append(p)
	var buf: Array = []
	var pos := gather_pos_word(Vector2i(int(b["gx"]), int(b["gy"])))
	for c in range(7):
		for i in range(cands.size()):
			if pick_class_of(cands[i]) == c:
				var cp: Dictionary = cands[i]
				gather_insert(buf, int(cp["gx"]) * 512, int(cp["gy"]) * 512, i, pos, want)
	for e in buf:
		if out.size() >= want:
			break
		var q: Dictionary = cands[int(e[1])]
		q["ai_ordered"] = false                    # `+0x14 &= ~1` on the chosen (0x4f87d5)
		out.append(q)
	return out


# `0x004f2ac0(player, bsub, exclude_slot)` — DECODED (WP06-03): people already
# committed to training at a building of subtype `bsub`, counted two ways and
# summed. (a) Every TRAIN task (type byte `T+0x4f` == 6, slot flag `T+0x3e` bit 0
# live) other than `exclude_slot`, whose building `T+0x32` is live and of
# subtype `bsub`, adds by its state word `T+0x42` (jump table 0x4f2bec):
# 0 and 2 add 5, 3 and 4 add `T+8` (the braves still WANTED), 5 and 6 add
# `T+4` (the braves GOT), 1, 7 and 8 add 0. (b) Every one of the player's people
# (list `player+0x881`) in state 0xa or 0x21 whose current command (`+0x9b`, else
# the queue head `+0x8b + 2*[+0xa6]`) is command 8 "go into a building", not yet
# flagged done (`rec[+1] & 1`), with a live target `+0x72` of subtype `bsub`,
# adds 1. Here (b) is a person walking to a hut of that subtype (`to_hut`).
# Callers: TRAIN state 2 (exclude = its own slot, 0x4c87b3) and the DEFEND
# count's preacher top-up (bsub 5 the temple, exclude -1, 0x4f41f8).
const TRAIN_WALK_BY_STATE := [5, 0, 5, -8, -8, -4, -4, 0, 0]   # -8 = T+8 want, -4 = T+4 got


func _walking_to_train(player: int, bsub: int, exclude_slot: int) -> int:
	var n := 0
	var arr: Array = tasks.get(player, [])
	for i in range(arr.size()):
		var t = arr[i]
		if t == null or i == exclude_slot or int(t.get("type", -1)) != TASK_TYPE_TRAIN:
			continue
		var b = buildings.get_building(int(t.get("building", -1))) if buildings != null else null
		if b == null or bool(b.get("dead", false)) or int(b.get("subtype", -1)) != bsub:
			continue
		var st := int(t.get("state", 0))
		if st < 0 or st >= TRAIN_WALK_BY_STATE.size():
			continue
		var k: int = TRAIN_WALK_BY_STATE[st]
		if k == -8:
			n += int(t.get("want", 0))
		elif k == -4:
			n += int(t.get("got", 0))
		else:
			n += k
	if people != null:
		for p in people.list:
			if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
				continue
			var hid := int(p.get("to_hut", 0))
			if hid == 0:
				continue
			var hb = buildings.get_building(hid) if buildings != null else null
			if hb != null and int(hb.get("subtype", -1)) == bsub:
				n += 1
	return n


# --- MODULE 0, CONSTRUCT_BUILDING — FUN_004e5580 ----------------------------
#
#   if (attribs[MAX_BUILDINGS_ON_GO] <= slots of type 0) return 0
#   if !(player+0x596 & 0x400) { ...a drum tower at the base... }   (below)
#   for (type, attr) in (7 WARRIOR, PREF_WARRIOR_TRAINS 3), (6 SPY, 1),
#                       (5 TEMPLE, PREF_RELIGIOUS_TRAINS 2), (8 FIREWARRIOR, 4):
#       if available(type) and attribs[attr] > count(type): build type
#   boat huts 0xd/0xe:    attribs[PREF_BOAT_HUTS 35] > count(0xd)    -> 0xd
#   balloon huts 0xf/0x10: attribs[PREF_BALLOON_HUTS 36] > count(0xf) -> 0xf
#   if attribs[HOUSE_PERCENTAGE 10] and housing(player) < it: a SMALL HUT
#
# The two tables are words at 0x005d54e8 (types, -1 terminated) and 0x005d54f8
# (attribute indices) — read out of the image. `count(type)` is 0x004f6480: the
# player's buildings of that subtype, plus his plans of it, plus type-0 slots
# for it that have not yet placed (state < 3). `housing` is 0x004f6520: the sum
# of typerec+0x20 (capacity) over his finished buildings whose typerec+0x48 has
# bit 0x20, plus his plans of such. So HOUSE_PERCENTAGE is a number of BEDS
# wanted, not a percentage, whatever the community name says.
const CONSTRUCT_TRAIN_ORDER := [[7, 3], [6, 1], [5, 2], [8, 4]]
const ATTR_MAX_BUILDINGS_ON_GO := 9
const ATTR_HOUSE_PERCENTAGE := 10
const ATTR_RANDOM_BUILD_SIDE := 30
const ATTR_PREF_BOAT_HUTS := 35
const ATTR_PREF_BALLOON_HUTS := 36
const BUILDING_HUT := 1
const ALWAYS_AVAILABLE := [17]         # the Guard Post, 0x42caae
var construction = null                # sim/Construction.gd, set by Main
var site_trace := -1                   # --site-trace T: SITE_TRY lines for building type T
var site_trace_player := 2             # ...of this player only (tools/exe_site_log.py --player)
var place_why: Callable = Callable()   # (player, subtype, gx, gy, angle) -> refusal bits
var base_cell_of: Callable = Callable()
var can_place: Callable = Callable()   # (player, subtype, gx, gy, angle) -> bool
var place_plan: Callable = Callable()  # (player, subtype, gx, gy, angle) -> plan id
var join_plan: Callable = Callable()   # (plan id, persons) -> int joined


func _building_available(player: int, subtype: int) -> bool:
	if subtype in ALWAYS_AVAILABLE:
		return true
	var sc = script_for(player)
	if sc == null:
		return false
	return (int(sc.buildings_available) >> subtype) & 1 == 1


# THE BASE (R.6). `+0x5a2` is the shaman's level-file position (the writer
# 0x485b9a, Main's shaman_home); once a CONSTRUCT task with arg3 == 0 places its
# first plan the base MOVES onto it (`+0x5b4 = 1`, `+0x36a` = the plan's cell,
# `+0x36c = 0`) — for any building type, normally the main drum tower.
var base_latch: Dictionary = {}          # player -> Vector2i (+0x36a) while +0x5b4 is set
var main_dt_delay: Dictionary = {}       # player -> true: DELAY_MAIN_DRUM_TOWER (+0x596 & 0x400)
var dt_pos: Dictionary = {}              # player -> Vector2i: SET_DRUM_TOWER_POS (+0x596 & 0x20, +0x5a4)
var base_moves := 0


func _base_cell(player: int) -> Vector2i:
	if base_latch.has(player):
		return base_latch[player]
	return _home_5a2(player)


# `0x00461694`..`0x0046176d`: every 64 turns at phase (tribe + turn + 0xd) & 0x3f
# (a sign-extended load of +0xc22, plus [0x89d188], plus 0xd — the
# tribe is in the phase, as in the brain's; oracle ai_player_turn_order), and only
# while the base has moved: +0x36c = max(+0x36c, isqrt(D) / 2 + DEFENSE_RAD_INCR),
# D the largest squared torus distance (half-cell units, each axis wrapped at
# 256) from +0x36a to any of the player's buildings.
func _base_ratchet(player: int, game_turn: int) -> void:
	if not base_latch.has(player) \
			or ((player + game_turn + TASK_GATE_BASE_MARKER) & 0x3f) != 0:
		return
	_pt(0x586000)
	if buildings == null:
		return
	var c: Vector2i = base_latch[player]
	var best := 0
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != player:
			continue
		var dx := PopWorld.wrap_delta(c.x, int(b["gx"])) * 2
		var dy := PopWorld.wrap_delta(c.y, int(b["gy"])) * 2
		best = maxi(best, dx * dx + dy * dy)
	var want := int(sqrt(float(best))) / 2 + attrib_of(player, ATTR_DEFENSE_RAD_INCR)
	base_r36c[player] = maxi(int(base_r36c.get(player, 0)), want) & 0xff


func _home_5a2(player: int) -> Vector2i:
	if base_cell_of.is_valid():
		var c: Vector2i = base_cell_of.call(player)
		if c.x >= 0:
			return c
	return _nav_base_cell(player)


# 0x004f6480
func count_of_type(player: int, subtype: int) -> int:
	var n := 0
	if buildings != null:
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			if int(b.get("owner", -1)) == player and int(b.get("subtype", 0)) == subtype:
				n += 1
	if construction != null:
		for id in construction.plans:
			var p: Dictionary = construction.plans[id]
			if int(p["owner"]) == player and int(p["subtype"]) == subtype \
					and int(p.get("building", -1)) < 0:
				n += 1
	for t in tasks.get(player, []):
		if t != null and int(t.get("type", -1)) == TASK_TYPE_CONSTRUCT \
				and int(t.get("building", -1)) == subtype and int(t.get("state", 0)) < 3:
			n += 1
	return n


# 0x004f6520 — the beds the tribe has or has ordered (ai_build_order.md §3).
# Two passes, DECODED:
#   * the player's building list (+0x885, next +8): every building NOT in
#     state 1 (a byte compare of +0x2c with 1, equal skips, at 0x4f653e) adds typerec[+0x20]
#     when typerec[+0x48] has bit 0x20 (a dwelling);
#   * the global thing list ([0x890324], next +4): EVERY type-9 plan of the
#     player's tribe (`+0x2f == player+0xc22`) adds the beds of the type it
#     builds (`+0x9e`) — in either plan state, with or without its building.
# So a hut under construction counts once (its plan), and a finished hut whose
# plan has not yet been deleted (the crew's stand-clear) counts TWICE.
func housing_of(player: int) -> int:
	var types = buildings.types if buildings != null else null
	if types == null:
		return 0
	var bld: Array = []
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != player:
			continue
		var st := int(b.get("state", PopBuildings.STATE_NORMAL))
		if st == PopBuildings.STATE_GONE:
			continue
		bld.append([int(b.get("subtype", 0)), st])
	var pl: Array = []
	if construction != null:
		for id in construction.plans:
			var p: Dictionary = construction.plans[id]
			if int(p["owner"]) == player:
				pl.append(int(p["subtype"]))
	var beds: Array = []
	for sub in range(CENSUS_SUBTYPES + 1):
		beds.append(_bed_value(types, sub))
	return housing_core(bld, pl, beds)


# The arithmetic of 0x004f6520. `bld`: [[subtype, state], ...] for the
# player's buildings; `plans`: the build type (+0x9e) of each of the tribe's
# plans; `beds[sub]`: typerec[+0x20] for a dwelling type, else 0.
static func housing_core(bld: Array, plans: Array, beds: Array) -> int:
	var n := 0
	for r in bld:
		var sub := int(r[0])
		if int(r[1]) != 1 and sub >= 0 and sub < beds.size():
			n += int(beds[sub])
	for sub in plans:
		if int(sub) >= 0 and int(sub) < beds.size():
			n += int(beds[int(sub)])
	return n


# typerec+0x20 when typerec+0x48 has bit 0x20, else 0.
static func _bed_value(types, subtype: int) -> int:
	var r: Dictionary = types.rec(subtype)
	var raw := String(r.get("raw", ""))
	if raw.length() < 0x4a * 2:
		return 0
	var flags := raw.substr(0x48 * 2, 2).hex_to_int()
	if (flags & 0x20) == 0:
		return 0
	return raw.substr(0x20 * 2, 2).hex_to_int()


func _brain_construct(player: int, slot: int) -> bool:
	if attrib_of(player, ATTR_MAX_BUILDINGS_ON_GO) <= tasks_of_type(player, TASK_TYPE_CONSTRUCT):
		return false
	var base := _base_cell(player)
	if base.x < 0:
		return false
	# Module 0's first rule (0x4e55c0..0x4e565a), skipped only while
	# DELAY_MAIN_DRUM_TOWER holds (+0x596 & 0x400): BY DEFAULT a computer player's
	# first job is a drum tower at its base — no drum tower and none planned or in
	# a CONSTRUCT slot (0x4f6480), or, while the base has not moved and no busy
	# type-0 slot is building one, again (0x4f5e80).
	if not main_dt_delay.has(player):
		var dt_busy := false
		for t in tasks.get(player, []):
			if t != null and int(t.get("type", -1)) == TASK_TYPE_CONSTRUCT \
					and int(t.get("building", -1)) == 4:
				dt_busy = true
		if count_of_type(player, 4) == 0 or (not base_latch.has(player) and not dt_busy):
			if _alloc_construct(player, slot, 4, base):
				return true
	for pair in CONSTRUCT_TRAIN_ORDER:
		var ty := int(pair[0])
		if _building_available(player, ty) \
				and attrib_of(player, int(pair[1])) > count_of_type(player, ty):
			if _alloc_construct(player, slot, ty, base):
				return true
	if (_building_available(player, 0xd) or _building_available(player, 0xe)) \
			and attrib_of(player, ATTR_PREF_BOAT_HUTS) > count_of_type(player, 0xd):
		if _alloc_construct(player, slot, 0xd, base):
			return true
	if (_building_available(player, 0xf) or _building_available(player, 0x10)) \
			and attrib_of(player, ATTR_PREF_BALLOON_HUTS) > count_of_type(player, 0xf):
		if _alloc_construct(player, slot, 0xf, base):
			return true
	var beds := attrib_of(player, ATTR_HOUSE_PERCENTAGE)
	if beds != 0 and housing_of(player) < beds and _building_available(player, BUILDING_HUT):
		return _alloc_construct(player, slot, BUILDING_HUT, base)
	return false


# 0x004f5e80 / 0x004f5ed0: the gate for type 0, then the slot.
func _alloc_construct(player: int, slot: int, subtype: int, base: Vector2i) -> bool:
	if not can_allocate(player, TASK_TYPE_CONSTRUCT):
		return false
	if _free_task_slot(player) != slot:
		return false
	var s := allocate_task(player, TASK_TYPE_CONSTRUCT, {"building": subtype,
		"pos": base, "arg3": 0})
	if log_commands:
		print("AI_BRAIN_CONSTRUCT p=%d subtype=%d base=(%d,%d) slot=%d"
			% [player, subtype, base.x, base.y, s])
	return s >= 0


# --- THE CONSTRUCT_BUILDING EXECUTOR — FUN_004c6da0, state word +0x78 --------
#
#   0  state 2; take the type and the position from the allocation; the spiral
#      ROTATION is `rand & 3` when RANDOM_BUILD_SIDE is set and 1 when it is
#      not; a budget of 2000 spiral steps (0xdac for a boat house), 40 tries a
#      turn (10), a random orientation (0 for a boat house) — and then,
#      falling through, the first search
#   2  the SITE SEARCH, FUN_004f7aa0 — 1: found and placed -> 4; 2: the budget
#      is spent or nobody can walk -> 9; 0: try again next turn
#   3  the base move (0x004c6f33..0x004c6fd0), done at the placement in
#      `_construct_place` (AI_BASE_MOVE) -> 4
#   4  the attention lock (0x004f5c80(player, task, 5)) -> 5, else wait
#   5  gather 0x004f5d20 = 2 braves (0x004f8490) and put them on hold
#      (person state 0x0e); nobody -> 9; else -> 6. Always TWO, a regather
#      too: the count is the constant, not 2 less the crew.
#   6  a one-turn step -> 7
#   7  no plan on the cell -> release the waiters, 9; else COMMAND 6, "build
#      that shape", for the gathered braves (0x435730), drop the lock
#      (0x004f6440), +0xd = +8 = +6 = 0 -> 8. A gathered hut lodger is put
#      out of his hut by command 6's start (Main._ai_join_plan).
#   8  the watch, `construct_watch` (oracle construct_watch): the building
#      stands -> 9; the site is empty or another tribe's -> 9; a crew short
#      of 2 for a 17th look -> 4, to gather two more. NO CLOCK.
#   9  release the party and FREE THE SLOT (0x00462770)
const CONSTRUCT_BUDGET := 0x7d0
const CONSTRUCT_BUDGET_BOAT := 0xdac
const CONSTRUCT_TRIES := 0x28
const CONSTRUCT_TRIES_BOAT := 0xa
const CONSTRUCT_SUCCESS_CAP := 5      # a compare with 5 at 0x004f7b6a
const CONSTRUCT_BUILDERS := 2         # 0x004f5d20 just returns 2
const CONSTRUCT_REGATHER := 0xf       # an unsigned compare with 0xf, at-or-below skips, at 0x004c726a
var construct_outcomes: Dictionary = {}
# Wall usec / call counts per phase of the site search, for Main's --tick-prof.
var prof := {}


func _tick_construct(player: int, slot: int, t: Dictionary) -> void:
	match int(t["state"]):
		0:
			var boat := int(t["building"]) == 0xd or int(t["building"]) == 0xe
			t["side"] = (rng_next() & 3) if attrib_of(player, ATTR_RANDOM_BUILD_SIDE) != 0 else 1
			t["budget"] = CONSTRUCT_BUDGET_BOAT if boat else CONSTRUCT_BUDGET
			t["tries"] = CONSTRUCT_TRIES_BOAT if boat else CONSTRUCT_TRIES
			t["orient"] = 0 if boat else (rng_next() & 3)
			t["dock_test"] = boat                # `task+0xf` (0x004c6f2a / 0x004c6e96)
			# SET_DRUM_TOWER_POS (0x4c6ec4..0x4c6ede): a drum tower with
			# arg3 == 0 starts its spiral there instead of at the base.
			if int(t["building"]) == 4 and int(t.get("arg3", 0)) == 0 and dt_pos.has(player):
				t["pos"] = dt_pos[player]
			t["idx"] = 0
			t["crew"] = []
			t["state"] = 2
			_construct_search(player, slot, t)
		2:
			_construct_search(player, slot, t)
		3:
			t["state"] = 4
		4:
			# 0x4c6fe9: the attention lock `0x004f5c80(player, task, 5)` - granted
			# -> 5, else wait here (it yields to an ATTACK about to select).
			if attention_take(player, slot, t):
				t["state"] = 5
		5:
			var got := _gather_builders(player, t)
			if got.is_empty():
				if log_commands:
					print("AI_CONSTRUCT_NOBODY p=%d %s" % [player, _builder_census(player)])
				_construct_end(player, slot, t, "no-builders")
				return
			# 0x4c7048..0x4c7062: each taken man not already parked goes into
			# state 0xe (`+0x7d` = his old state; park_person skips +0xe & 0x10).
			for q in got:
				if not bool(q.get(AI_PARK, false)):
					park_person(q)
			(t["crew"] as Array).append_array(got)
			t["state"] = 6
		6:
			t["state"] = 7
		7:
			if construction == null or construction.get_plan(int(t.get("plan", -1))) == null:
				unpark_clear(player)                     # 0x4c70e5 / 0x4c7131: FUN_004f65e0, the parked restored
				_construct_end(player, slot, t, "no-plan")
				return
			var n := 0
			if join_plan.is_valid():
				n = int(join_plan.call(int(t["plan"]), t["crew"]))
			attention_release(player, slot)          # 0x4c715e: 0x004f6440
			unpark_all(player)                       # 0x4c7178: FUN_00418ce0(player, 0xe)
			# 0x4c717d..0x4c718e: state 8, +0xd = 0, +8 = 0, +6 = 0.
			t["looks"] = 0
			t["wood_stage"] = 0
			t["wood_count"] = 0
			t["state"] = 8
			if log_commands:
				print("AI_CONSTRUCT_CREW p=%d plan=%d joined=%d" % [player, int(t["plan"]), n])
		8:
			var plan = construction.get_plan(int(t.get("plan", -1))) if construction != null else null
			# What the site cell's word +8 holds, in our records: the plan (no
			# shell yet), the building it is growing (state 1), or - the plan
			# gone - a finished building of ours on the site, or nothing.
			var kind := WATCH_NONE
			var bstate := 0
			var stage := 0
			var crew := 0
			if plan != null:
				crew = (plan["crew"] as Array).size()
				if int(plan.get("building", -1)) >= 0:
					kind = WATCH_BUILDING
					bstate = 1
					stage = maxi(0, int(plan.get("stage", 0)))
				else:
					kind = WATCH_PLAN
			elif _plan_building_stands(t):
				kind = WATCH_BUILDING
				bstate = 2
			var own: bool = plan == null or int(plan.get("owner", player)) == player
			var r := construct_watch(kind, own, bstate, stage, crew,
				int(t.get("wood_stage", 0)), int(t.get("wood_count", 0)),
				int(t.get("looks", 0)), int(t.get("tc", 0)))
			t["wood_stage"] = int(r["t8"])
			t["wood_count"] = int(r["t6"])
			t["looks"] = int(r["td"])
			t["tc"] = int(r["tc"])
			if bool(r["look"]):
				_construct_wood_look(player, t)
			match int(r["state"]):
				9:
					_construct_end(player, slot, t, "built" if bool(r["built"]) else "lost")
					return
				4:
					# 0x4c726e: back to the throttle and a fresh gather of
					# 0x4f5d20 = 2 MORE braves (state 5 asks for 2 whatever the
					# crew holds), who are the ones state 7 then joins.
					t["crew"] = []
					t["state"] = 4
		_:
			_construct_end(player, slot, t, "done")


# STATE 8, THE WATCH - 0x4c719c..0x4c72a1, held case for case to the exe by
# the `construct_watch` oracle (docs/engine/decodes/ai_construction_watch.md).
# T = the thing in the site cell's word +8:
#   none, or not the player's tribe            -> 9, +0xb = 0
#   a building (type 2) not in state 1         -> 9, +0xb = 1 (built)
#   a building in state 1: its stage +0x78 against task+8 - changed: store
#     it and zero the wood counter +6; unchanged: the wood look. T = its plan.
#   a plan (type 9): the wood look, every look
#   crew T[+0x9a] >= 0x4f5d20 (= 2): nothing. Short: +0xd > 15 -> state 4 with
#     +0xc = crew; else +0xd += 1 (not reset when the crew is whole again).
# There is no clock: a site whose crew stays whole holds its slot until the
# building stands, the plan is abandoned (no crew for ~6,400 turns,
# construction.md 3.7) or the site changes hands.
const WATCH_NONE := 0
const WATCH_PLAN := 9
const WATCH_BUILDING := 2


static func construct_watch(kind: int, own: bool, bstate: int, stage: int, crew: int,
		t8: int, t6: int, td: int, tc: int) -> Dictionary:
	var r := {"state": 8, "built": false, "t8": t8, "t6": t6, "td": td, "tc": tc,
		"look": false}
	if kind == WATCH_NONE or not own:
		r["state"] = 9
		return r
	if kind == WATCH_BUILDING:
		if bstate != 1:
			r["state"] = 9
			r["built"] = true
			return r
		if (stage & 0xff) != (t8 & 0xff):
			r["t8"] = stage & 0xff
			r["t6"] = 0
		else:
			r["look"] = true
	else:
		r["look"] = true
	if crew >= CONSTRUCT_BUILDERS:
		return r
	if (td & 0xff) > CONSTRUCT_REGATHER:
		r["state"] = 4
		r["tc"] = crew
	else:
		r["td"] = (td + 1) & 0xff
	return r


func _plan_building_stands(t: Dictionary) -> bool:
	if buildings == null:
		return false
	var c: Vector2i = t.get("site", Vector2i(-1, -1))
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b["gx"]) == c.x and int(b["gy"]) == c.y \
				and int(b.get("subtype", 0)) == int(t["building"]):
			return true
	return false


func _construct_end(player: int, slot: int, t: Dictionary, why: String) -> void:
	attention_release(player, slot)          # state 9's 0x004f6840 drops the lock
	construct_outcomes[why] = int(construct_outcomes.get(why, 0)) + 1
	if log_commands:
		print("AI_CONSTRUCT_END p=%d subtype=%d why=%s" % [player, int(t["building"]), why])
	free_task(player, slot)


# One search step reads the placement tables ~40 times and changes none of them
# until it places a plan (it returns right after), so the placement probe may
# keep per-step answers (PlacementLive.begin_batch). Both are unset in the tests.
var search_begin: Callable = Callable()
var search_end: Callable = Callable()


func _construct_search(player: int, slot: int, t: Dictionary) -> void:
	if search_begin.is_valid():
		search_begin.call()
	var _t0 := Time.get_ticks_usec()
	_construct_search_body(player, slot, t)
	prof["cs.total"] = int(prof.get("cs.total", 0)) + Time.get_ticks_usec() - _t0
	if search_end.is_valid():
		search_end.call()


# FUN_004f7aa0, the incremental site search.
func _construct_search_body(player: int, slot: int, t: Dictionary) -> void:
	if int(t["budget"]) < int(t["idx"]):
		_construct_end(player, slot, t, "no-site")
		return
	var walker := _first_free_person(player)
	if walker.is_empty():
		_construct_end(player, slot, t, "nobody")
		return
	var base := _base_cell(player)
	var origin: Vector2i = t["pos"]
	var placeable := 0
	# The boat-house path (`0x004f7c78`, building 0xd / 0xe) is its own loop: at
	# every spiral cell it tries ALL FOUR facings (`esi` 0..3 into 0x004b9a20),
	# and the task's orientation byte is not read. With `task+0xf` set (the
	# boat-house allocation, 0x004c6f2a) each facing that fits must also pass
	# the DOCK TEST before the cell counts (D3, `dock_ok`).
	var boat := bool(t.get("dock_test", false))
	for i in range(int(t["tries"])):
		if placeable >= CONSTRUCT_SUCCESS_CAP:
			break
		var o := spiral_rot(int(t["idx"]), int(t["side"]))
		t["idx"] = int(t["idx"]) + 1
		var c := Vector2i(PopWorld.wrapc(origin.x + o.x), PopWorld.wrapc(origin.y + o.y))
		var facings: Array = [0, 1, 2, 3] if boat else [int(t["orient"])]
		for facing in facings:
			# 0x004f3dc0: player+0x5b2 limits the side of the base (BUILD
			# direction); 0 — the default, and all this sim models — is any side.
			var _t0 := Time.get_ticks_usec()
			var _ok: bool = can_place.is_valid() and bool(can_place.call(player,
					int(t["building"]), c.x, c.y, int(facing) << 9))
			prof["cs.can_place"] = int(prof.get("cs.can_place", 0)) + Time.get_ticks_usec() - _t0
			prof["n.can_place"] = int(prof.get("n.can_place", 0)) + 1
			var _tr: bool = site_trace == int(t["building"]) and player == site_trace_player
			if _tr and not _ok:
				_site_tr(player, t, c, int(facing), origin, 0, "-", "")
			if not _ok:
				continue
			if boat and not dock_ok(player, int(t["building"]), c, int(facing)):
				if _tr:
					_site_tr(player, t, c, int(facing), origin, 1, "-", " dock=0")
				continue                       # 0x004f7d02 (a jump to 0x4f7d85 when not equal): the next facing
			placeable += 1
			# 0x004ea920: can a person of ours walk from the base to it?
			_t0 = Time.get_ticks_usec()
			var _reach: bool = world == null or nav.reachable(world, base.x, base.y, c.x, c.y)
			prof["cs.reach"] = int(prof.get("cs.reach", 0)) + Time.get_ticks_usec() - _t0
			if _tr:
				_site_tr(player, t, c, int(facing), origin, 1, "1" if _reach else "0",
					(" dock=1" if bool(t.get("dock_test", false)) else " dock=-") if boat else "")
			if not _reach:
				break                          # 0x004f7d91: on to the next cell
			if _construct_place(player, t, c, int(facing)):
				return
			break


# --site-trace: one SITE_TRY line, the format tools/exe_site_log.py prints.
func _site_tr(player: int, t: Dictionary, c: Vector2i, facing: int, origin: Vector2i,
		place: int, reach: String, extra: String) -> void:
	var why := 0
	if place == 0 and place_why.is_valid():
		why = int(place_why.call(player, int(t["building"]), c.x, c.y, facing << 9))
	print("SITE_TRY turn=%d idx=%d cell=(%d,%d) facing=%d origin=(%d,%d) rot=%d side=1 place=%d why=0x%x reach=%s%s" % [
		_log_turn, int(t["idx"]) - 1, c.x, c.y, facing, origin.x, origin.y, int(t["side"]),
		place, why, reach, extra])


# The tail of a successful site test (0x004f7c46 / 0x004f7d55): place the plan.
# False when the world refuses it (the search goes on to the next cell).
func _construct_place(player: int, t: Dictionary, c: Vector2i, facing: int) -> bool:
	var pid := -1
	if place_plan.is_valid():
		pid = int(place_plan.call(player, int(t["building"]), c.x, c.y, facing << 9))
	if pid < 0:
		return false
	t["plan"] = pid
	t["site"] = c
	t["pos"] = c
	t["orient"] = facing                   # the facing that fitted (boat houses try all four)
	# State 3 (0x4c6f33..0x4c6fd0), run at the placement: a task with
	# arg3 == 0 (`[task+0x3a]`) while the latch `player[+0x5b4]` is clear
	# MOVES THE BASE — no building-type test. The new base is NOT the site
	# cell: the routine takes the thing `cell[+8]` names on the task's cell
	# (the plan just placed), asks FUN_004b9fc0 for its DOOR POINT (0x4c6f97)
	# and stores that point's cell, `(x >> 8) & 0xfe, (y >> 8) & 0xfe` as a
	# position word, at `player[+0x36a]` (0x4c6fa4..0x4c6fd0); `+0x36c = 0`,
	# `+0x5b4 = 1`. No thing on the cell, no move. For level 7's first drum
	# tower the door is one cell off the site, and every later site search
	# spirals out from there (ai_build_order.md 4.9). (The engine spends a
	# step in state 3; the move itself is all it does, so it is done here.)
	if int(t.get("arg3", 0)) == 0 and not base_latch.has(player):
		var pl = construction.get_plan(pid) if construction != null else null
		if pl != null:
			var nb: Vector2i = construction.door_cell(pl)
			base_latch[player] = nb
			base_r36c[player] = 0
			base_moves += 1
			if log_commands:
				print("AI_BASE_MOVE p=%d to (%d,%d) by subtype %d (site (%d,%d))" % [player, nb.x, nb.y,
					int(t["building"]), c.x, c.y])
	t["state"] = 4
	if log_commands:
		print("AI_CONSTRUCT_SITE p=%d subtype=%d at (%d,%d) after %d steps plan=%d"
			% [player, int(t["building"]), c.x, c.y, int(t["idx"]), pid])
	return true


# --- The boat house's DOCK TEST, FUN_004f6b50 (D3) ------------------------------
#
# `FUN_004c6da0` state 0 sets `task+0xf = 1` for building 0xd / 0xe only
# (0x004c6f2a; 0 for everything else, 0x004c6e96). The site search then asks
# `FUN_004f6b50(cell, facing, type)` after the placement test: find the SHAPES
# record's LAUNCH cell (footprint flag 0x10, `launch_offsets`); none -> reject;
# `0x004f6fd0(launch, 100)` (AIV.sea_count, the same count the useless-boat-house
# check uses) under 100 -> reject. The computer player never sites a boat house
# whose launch cell does not reach 100 cells of open sea.
var launch_offsets_of: Callable = Callable()     # (player, subtype, gx, gy, angle) -> Array


# The verdict, pure: accept (true) or reject. `sea_count(x, y)` is
# `0x004f6fd0(dock, 100)` for the dock's half-cell bytes; the launch is the first
# `launch_offsets` entry (the first footprint entry with flag 0x10).
static func dock_accept_core(anchor: Vector2i, launch: Array, sea_count: Callable) -> bool:
	if launch.is_empty():
		return false
	var o = launch[0]
	var lx := PopWorld.wrapc(anchor.x + int(o[0]))
	var ly := PopWorld.wrapc(anchor.y + int(o[1]))
	return int(sea_count.call((lx * 2) & 0xfe, (ly * 2) & 0xfe)) >= SEA_COUNT_CAP


func dock_ok(player: int, subtype: int, c: Vector2i, facing: int) -> bool:
	if not launch_offsets_of.is_valid() or world == null:
		return true                            # nothing to judge with (a bare rig)
	var launch: Array = launch_offsets_of.call(player, subtype, c.x, c.y, facing << 9)
	var w = world
	var water := func(cx: int, cy: int) -> bool:
		return (int(w.terrain_class_flags(cx & 127, cy & 127)) & 2) != 0
	return dock_accept_core(c, launch, func(x: int, y: int) -> int:
		return AIV_.sea_count(x, y, SEA_COUNT_CAP, water))


func _first_free_person(player: int) -> Dictionary:
	if people == null:
		return {}
	for p in people.list:
		if int(p.get("owner", -1)) == player and not bool(p.get("dead", false)) \
				and int(p.get("held", 0)) == 0:
			return p
	return {}


# CONSTRUCT state 5 (0x4c6ffd): `0x004f8490(player, 2, 2, -1, 1, site, 0,
# FUN_004f5d20() = 2, buf)` — the shared gather with FLAGS 0 and no building
# to exclude: braves whose state carries flag 8 with `+0xaf == 0`, or under an
# AI-issued order (`+0x14 & 1`), swept class by class and inserted NEAREST the
# site first (`0x4f8390`) — the same candidate tests as TRAIN's gather
# (`_train_gather`, flags 6) and the oracle-held `gather_core`. The count is
# the constant 2 whatever the crew already holds (ai_construction_watch.md
# §2-3); the crew is capped later, by the plan's BLDG_MAX_BUILD.
func _gather_builders(player: int, t: Dictionary) -> Array:
	var out: Array = []
	if people == null:
		return out
	var want := CONSTRUCT_BUILDERS
	var site: Vector2i = t.get("site", t.get("pos", Vector2i(-1, -1)))
	if site.x < 0:
		site = _base_cell(player)
	var pos := gather_pos_word(site)
	var cands: Array = []
	for p in people.list:
		if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
			continue
		if int(p.get("subtype", 0)) != PopPerson.M_PERSON_BRAVE:
			continue
		if not _gather_available(player, p, PopPerson.M_PERSON_BRAVE, 0):
			continue
		cands.append(p)
	var buf: Array = []
	for c in range(7):
		for i in range(cands.size()):
			if pick_class_of(cands[i]) == c:
				var cp: Dictionary = cands[i]
				gather_insert(buf, int(cp["gx"]) * 512, int(cp["gy"]) * 512, i, pos, want)
	for e in buf:
		if out.size() >= want:
			break
		var q: Dictionary = cands[int(e[1])]
		q["ai_ordered"] = false                    # `+0x14 &= ~1` on the chosen (0x4f87d5)
		out.append(q)
	return out


func _builder_census(player: int) -> String:
	var c := {}
	for p in people.list:
		if int(p.get("owner", -1)) != player or int(p.get("subtype", 0)) != PopPerson.M_PERSON_BRAVE:
			continue
		var why := "free"
		if bool(p.get("dead", false)): why = "dead"
		elif (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) != 0: why = "ghost"
		elif int(p.get("held", 0)) != 0: why = "held"
		elif int(p.get("fight", 0)) != 0: why = "fight"
		elif int(p.get("plan", -1)) >= 0 and construction != null \
				and construction.get_plan(int(p["plan"])) != null: why = "crew"
		elif bool(p.get("ordered", false)): why = "ordered"
		c[why] = int(c.get(why, 0)) + 1
	return str(c)


# The unrotated spiral, precomputed: the attack's scans walk 224 cells a step
# and `spiral_rot` is linear in n.
static var _spiral0: Array = []


static func spiral_off(n: int) -> Vector2i:
	if _spiral0.is_empty():
		for i in range(4 * 8 * 9):
			_spiral0.append(spiral_rot(i, 0))
	if n < _spiral0.size():
		return _spiral0[n]
	return spiral_rot(n, 0)


# FUN_0049c890(origin, n, rot) with its rotation: rot 1 is (dy, -dx), 2 is
# (-dx, -dy), 3 is (-dy, dx).
static func spiral_rot(n: int, rot: int) -> Vector2i:
	var r := 1
	while 4 * r * (r + 1) <= n:
		r += 1
	var i := n - 4 * r * (r - 1)
	# The walk round ring r, in closed form: right along the top, down the
	# right side, left along the bottom, up the left side (i < 8r).
	var dx := -r
	var dy := r
	if i <= 2 * r:
		dx = -r + i
	elif i <= 4 * r:
		dx = r
		dy = r - (i - 2 * r)
	elif i <= 6 * r:
		dx = r - (i - 4 * r)
		dy = -r
	else:
		dy = -r + (i - 6 * r)
	match rot & 3:
		1: return Vector2i(dy, -dx)
		2: return Vector2i(-dx, -dy)
		3: return Vector2i(-dy, dx)
	return Vector2i(dx, dy)


# Typerec[4]'s capacity as the executor reads it: `byte [0x005a7378]`, a
# CONSTANT whatever building the task holds (0x004c8977), and 1 in the shipped
# table. State 0 therefore looks at occupant slot 0 only.
const DT_CAPACITY := 1


# `0x004f6840` then the free `0x462770`: the task ends; if it can take (or
# holds) the attention lock it un-parks everyone in state 0xe and lets go.
func _task_end(player: int, slot: int) -> void:
	var ts: Array = tasks.get(player, [])
	lock_unpark(player, slot, ts[slot] if slot >= 0 and slot < ts.size() else null)
	attention_release(player, slot)
	free_task(player, slot)


# `0x004c8a6a`: `0x004f7dc0(player, want_a, want_b, 0, 1, tower cell, 0x4a)`.
# EXCLUDE IS 0, not -1 (docs P.3's correction): "no building is excluded" in this
# sim, where nobody stands on a building cell. MODE 1: the first within 9 cells
# of the tower in list order, else the nearest. No `to_hut` exclusion -- the
# engine does not exclude a walker, it RE-FINDS him through `+0x14 & 1`
# (`ai_ordered`) and re-issues the same command 8 (P.3.1). Never the shaman
# (the finder's own compare of +0x2b with 7). Returns the person, or {}.
const DT_FIND_FLAGS := 0x4a


func _dt_find_person(player: int, want_a: int, want_b: int, tower: Vector2i) -> Dictionary:
	return person_find(player, want_a, want_b, 0, 1, tower, DT_FIND_FLAGS)


# =============================================================================
# THE FREE-PERSON FINDER, FUN_004f7dc0  (docs/formats/ai-computer-player.md P.5)
# =============================================================================
#
# `0x004f7dc0(player, sa, sb, exclude, mode, pos, flags)` as a pure function,
# held to gamedata/oracle/person_find.json case for case (test_oracle_person_find;
# 8,000 cases, the exe's own routine run in Unicorn). Seven priority classes
# (`+0x76 & 0x7000) >> 12`) are swept in order; a CANDIDATE passes the tests in
# the order below; it is AVAILABLE if idle (flag 8 of its state, +0xaf == 0), or
# flag 2 and (a guard/preach order, or an 0x11/0x1f/0x20 order inside the
# base radius unless flag 0x10), or flag 4 and it is on command 6, or flag 1
# and +0x76 & 0x804, or `+0x14 & 1` (an AI-issued order that has not finished --
# P.3.1: this is what stops POPULATE_DRUM_TOWER sending a second walker).
# Mode 0 returns the first available; mode 1 the first within 0x12 bytes on both
# axes of `pos`, else the nearest by summed byte distance over ALL classes
# (strict `<`, so ties keep the earlier class / list position). The chosen
# person has `+0x14 & 1` cleared.
#
# `rec` = [latch, base x byte, base y byte, radius]; `things` = [[idx, sub, occ]]
# (the buildings people may stand on); `people` = the fixture rows
#   [sub, state, class, w76 & 0x804, +0x11, +0x14, +0xaf, x byte, y byte,
#    thing index on his cell when +0xe & 0x80 (else -1),
#    cmd [id | -1, done(+1 & 1), via +0x9b], vehicle [none|self|idle|busy|nodrv]]
# Returns {"pick": index or -1, "after": [+0x14 & 1 per person]}.
# `yard_of(sub)` -> typerec +0x48 & 0x40, `cap_of(sub)` -> typerec +0x20,
# `drum_tower` the building subtype 4 (`0x4f3200`). Everything is a parameter.
const PF_DRUM_TOWER := 4


static func _pf_idle_state(st: int) -> bool:
	# `0x5a6f79[state * 5] & 8` -- Person.STATE_FLAGS, the same table Combat reads.
	return st >= 0 and st < PopPerson.STATE_FLAGS.size() \
		and (int(PopPerson.STATE_FLAGS[st]) & PopPerson.STATEFLAG_AVAILABLE) != 0


static func _pf_command(row: Array) -> Array:
	# The current command record, read ONLY in states 10 and 0x21
	# (0x4f62c0 / 0x4df1c0 / 0x4df0e0): [id, done] or [] when none.
	var st := int(row[1])
	if st != 10 and st != 0x21:
		return []
	var c: Array = row[10]
	if int(c[0]) < 0:
		return []
	return [int(c[0]), int(c[1])]


static func _pf_cmd_is(row: Array, id: int) -> bool:
	# 0x4f62c0(p, id): record found, its +1 & 1 clear, its type == id.
	var c := _pf_command(row)
	return not c.is_empty() and (int(c[1]) & 1) == 0 and int(c[0]) == id


static func _pf_riding(row: Array) -> bool:
	# 0x4f7720: the vehicle is live; he is its seat-0 thing and a BRAVE, or its
	# seat-0 thing is live and NOT in a flag-8 state (the parked test has no effect).
	var veh: String = String((row[11] as Array)[0])
	match veh:
		"none":
			return false
		"self":
			if int(row[0]) == 2:
				return true
			return not _pf_idle_state(int(row[1]))      # the seat-0 thing is himself
		"idle":
			return false          # driver in state 13 (flag 8)
		"busy":
			return true           # driver in state 10
	return false                  # "nodrv": no seat-0 thing


# The finder's CANDIDATE and AVAILABLE tests for one fixture row, shared
# word for word by the GATHER FUN_004f8490 (the same callees in the same order,
# 0x4f85bb..0x4f8764; held to gamedata/oracle/ai_gather.json). `rec` as
# person_find_core's; `near_ok` = !(flags & 0x10).
static func _pf_pass(r: Array, flags: int, sa: int, sb: int, exclude: int,
		things: Array, yard_of: Callable, cap_of: Callable, rec: Array) -> bool:
	var near_ok := (flags & 0x10) == 0
	var base_x := int(rec[1])
	var base_y := int(rec[2])
	var radius := int(rec[3])
	var on := int(r[9])
	var thing_sub := -1
	for t in things:
		if int(t[0]) == on and on > 0:
			thing_sub = int(t[1])
	# CANDIDATE, in the exe's order
	if (flags & 0x40) != 0 and on >= 0 and thing_sub == PF_DRUM_TOWER:
		return false                                     # 0x4f3200
	if (int(r[4]) & 8) != 0:
		return false
	if _pf_riding(r):
		return false                                     # 0x4f7720
	if (flags & 1) == 0 and int(r[3]) != 0:
		return false
	if sa != -1 and int(r[0]) != sa and int(r[0]) != sb:
		return false
	if exclude != -1 and on >= 0 and on == exclude:
		return false
	if int(r[0]) == 7:
		return false
	if on >= 0 and thing_sub >= 0 and yard_of.call(thing_sub):
		# 0x4f61f0: a full yard (cap <= (s8) +0xa6)
		var occ := 0
		for t in things:
			if int(t[0]) == on:
				occ = int(t[2])
		if occ >= int(cap_of.call(thing_sub)):
			return false
	if (flags & 4) == 0 and _pf_cmd_is(r, 6):
		return false
	# AVAILABLE
	var avail := false
	if _pf_idle_state(int(r[1])) and int(r[6]) == 0:
		avail = true                                 # 0x4f25b0
	if not avail and (flags & 2) != 0:
		var cm := _pf_command(r)
		if not cm.is_empty() and (int(cm[1]) & 1) == 0:
			var id := int(cm[0])
			if id == 0xb or id == 0x19:
				avail = true                         # 0x4f39d0
			elif (id == 0x11 or id == 0x1f or id == 0x20) \
					and int(r[6]) == 0 and near_ok:
				# 0x4f55d0: inside the base radius (0x49c720, cells squared)
				if radius * radius >= PopIdle.cell_dist2_bytes(base_x, base_y,
						int(r[7]) & 0xfe, int(r[8]) & 0xfe):
					avail = true
	if not avail and (flags & 4) != 0 and _pf_cmd_is(r, 6):
		avail = true
	if not avail and (flags & 1) != 0 and int(r[3]) != 0:
		avail = true
	if not avail and (int(r[5]) & 1) != 0:
		avail = true                                 # 0x4f6720
	return avail


static func person_find_core(rec: Array, mode: int, flags: int, sa: int, sb: int,
		exclude: int, pos_x: int, pos_y: int, things: Array, people: Array,
		yard_of: Callable, cap_of: Callable) -> Dictionary:
	var after: Array = []
	for r in people:
		after.append(int(r[5]) & 1)
	var best := -1
	var bestd := 0x10000
	for c in range(7):
		if (flags & 0x20) != 0 and c >= 2 and c <= 5:
			continue
		if (flags & 8) != 0 and c == 5:
			continue
		for i in range(people.size()):
			var r: Array = people[i]
			if int(r[2]) != c:
				continue
			if not _pf_pass(r, flags, sa, sb, exclude, things, yard_of, cap_of, rec):
				continue
			if mode == 0:
				after[i] = 0
				return {"pick": i, "after": after}
			var dx2 := absi((int(r[7]) & 0xfe) - pos_x)
			if dx2 > 0x80:
				dx2 = 0x100 - dx2
			var dy2 := absi((int(r[8]) & 0xfe) - pos_y)
			if dy2 > 0x80:
				dy2 = 0x100 - dy2
			if dx2 <= 0x12 and dy2 <= 0x12:
				after[i] = 0
				return {"pick": i, "after": after}
			if dx2 + dy2 < bestd:
				best = i
				bestd = dx2 + dy2
	if mode == 1 and best >= 0:
		after[best] = 0
		return {"pick": best, "after": after}
	return {"pick": -1, "after": after}


# `0x004f8490(player, s1, s2, bldg, 1, pos, flags, want, buf)`, the GATHER, as a
# pure function over the same fixture rows, held to gamedata/oracle/ai_gather.json
# (test_oracle_ai_gather). Classes 0..6 are swept as the finder's (0x20 skips
# 2..5, 8 skips 5); every row that passes `_pf_pass` goes through
# `gather_insert` (0x4f8390), and the count n grows only when it inserts
# (an increment at 0x4f8795). Returns {"ret": min(want, n), "picks": the person
# indices of the first `ret` entries, "after": +0x14 & 1 per person, cleared on
# the picks (0x4f87d5)}. want is clamped 0..100 first (0x4f84ba..0x4f84cd).
static func gather_core(rec: Array, flags: int, sa: int, sb: int, exclude: int,
		pos_x: int, pos_y: int, want: int, things: Array, people: Array,
		yard_of: Callable, cap_of: Callable) -> Dictionary:
	want = clampi(want, 0, 100)
	var after: Array = []
	for r in people:
		after.append(int(r[5]) & 1)
	var buf: Array = []
	var n := 0
	var pos := (pos_x & 0xff) | ((pos_y & 0xff) << 8)
	for c in range(7):
		if (flags & 0x20) != 0 and c >= 2 and c <= 5:
			continue
		if (flags & 8) != 0 and c == 5:
			continue
		for i in range(people.size()):
			var r: Array = people[i]
			if int(r[2]) != c:
				continue
			if not _pf_pass(r, flags, sa, sb, exclude, things, yard_of, cap_of, rec):
				continue
			n += gather_insert(buf, int(r[7]) << 8, int(r[8]) << 8, i, pos, want)
	var got := mini(want, n)
	var picks: Array = []
	for j in range(got):
		var i := int((buf[j] as Array)[1])
		picks.append(i)
		after[i] = 0
	return {"ret": got, "picks": picks, "after": after}


# --- the finder over THIS sim's people ----------------------------------------
#
# The adaptor builds the fixture's rows from the live people:
#   class (+0x76 >> 12)       the PICK CLASS `p["pick_class"]` (sim/PickClass.gd,
#                             FUN_004f42c0, refreshed one tribe a turn by Main);
#                             6 for a person it has not reached yet
#   +0x76 & 0x804             0x800 from RESERVED_TRAIN
#   +0x11 & 8                 the GHOST bit (excluded as a candidate)
#   the current command       `Person.command_type`: the queue head, a crew's
#                             command 6 (`plan`), a walk's 3 ... in state 10, so
#                             flag 2 (guard 0xb / patrol 0x19 / preach 0x11, 0x1f,
#                             0x20 within the base radius) and flag 4 (command 6)
#                             read what the person is actually doing
#   rec                       [+0x5b4, the base word's bytes, byte +0x36c]: the
#                             CONSTRUCT base latch's cell, else +0x5a2 (0x4f55d0)
# `_pf_row` alone (the gather's callers) leaves the building field -1 and a
# lodger busy; `_pf_live_row` (the finder, `person_find`) fills both — see
# docs/engine/decodes/free_person_finder.md section 6. Vehicles and yards read
# "none" / busy in both (named there).
func _pf_row(player: int, p: Dictionary) -> Array:
	var sub := int(p.get("subtype", 0))
	var st := int(p.get("state", 0))
	var ai := bool(p.get("ai_ordered", false)) and int(p.get("to_hut", 0)) != 0
	var cmd := PopPerson.command_type(p)
	if st == PopPerson.idle_state(sub):
		# This sim keeps an unordered person in the creation state (10, the
		# command executor) and carries "busy" in flags; the engine has him in
		# 17/19 (flag 8) when idle and in 10 only while a command runs.
		st = 10 if (_pf_busy(p) or cmd != PopPerson.CMD_NONE) else 17
	if bool(p.get("ai_ordered", false)) and not ai:
		p["ai_ordered"] = false                    # his command finished (0x432a65)
	var ghost := 8 if (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) != 0 else 0
	return [sub, st, pick_class_of(p), 0x800 if bool(p.get(PopPerson.RESERVED_TRAIN, false)) else 0,
		ghost, 1 if ai else 0,
		int(p.get("ai_claim", 0)) if int(p.get("ai_claim", 0)) != 0
			else (1 if _in_any_party(player, p) else 0),
		(int(p.get("gx", 0)) & 127) << 1, (int(p.get("gy", 0)) & 127) << 1,
		-1, [cmd if cmd != PopPerson.CMD_NONE else -1, 0, 0], ["none"]]


# The finder's row for a live person, with the two fields `_pf_row` leaves out:
#   +0xe & 0x80 and the thing on his cell -> row[9]: the building on his cell
#     (`Buildings.building_on_cell`) while FLAG_IN_BUILDING is set, 0 when the
#     cell has none, else -1; `things[id] = [id, subtype, occupants]` collects
#     the buildings so the drum-tower (flag 0x40), `exclude` and full-yard
#     tests run on the real building.
#   a HUT LODGER (state 0x15, flag 8 — 0x4f25b0 offers him): state 0x15 when
#     he has no command and nothing else holds him, as `_gather_available`.
#     A drum-tower occupant stays busy (state 10), as in the gather.
#   `parked` (people the caller already holds in state 0xe this turn): state
#     0xe, which carries no flag 8 and is neither 10 nor 0x21.
func _pf_live_row(player: int, p: Dictionary, things: Dictionary,
		parked: Array) -> Array:
	var row := _pf_row(player, p)
	for q in parked:
		if is_same(q, p):
			row[1] = 0xe
			return row
	if (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) == 0 or buildings == null:
		return row
	var bid: int = buildings.building_on_cell(int(p.get("gx", 0)), int(p.get("gy", 0)))
	var b = buildings.get_building(bid) if bid >= 0 else null
	var sub := -1
	row[9] = 0
	if b != null:
		sub = int(b.get("subtype", 0))
		row[9] = bid
		if not things.has(bid):
			things[bid] = [bid, sub, int(b.get("occupants", 0))]
	if b != null and buildings.types.trains_units(sub):
		row[1] = 10                            # mode 3: command 8 still current
		row[10] = [PopPerson.CMD_ENTER, 0, 0]
		return row
	if int(row[1]) == 10 and sub != DT_BUILDING_SUBTYPE \
			and PopPerson.command_type(p) == PopPerson.CMD_NONE \
			and not _pf_busy(p, true):
		row[1] = 0x15
	return row


# `rec` for 0x4f55d0: [latch +0x5b4, base x byte, base y byte, byte +0x36c].
func _pf_rec(player: int) -> Array:
	var latched := base_latch.has(player)
	var c: Vector2i = base_latch[player] if latched else _home_5a2(player)
	return [1 if latched else 0, (c.x & 127) << 1, (c.y & 127) << 1,
		int(base_r36c.get(player, 0)) & 0xff]


# A person INSIDE A TRAINER (temple, spy / warrior / firewarrior hut) is never
# free. The engine's entry `FUN_00407150` hands a trainer's (and a yard's)
# entrant to `0x004d80e0` in mode 3 (`typerec+0x48 & 0x40 -> 3`, else `& 1`
# -> 3, else 0; 0x4071f1..0x407206), and mode 3 (`0x004d8220`) only sets
# "inside" (`+0xc |= 0x800000`): no state entry, no `0x436ca0` queue clear. So
# the trainee stays in state 10 with command 8 ("go into that building")
# current until the trainer puts him out — no flag 8 (not jobless), and no
# gather or finder offers him. Only a DWELLING's entrant (mode 0, `0x004d80fd`)
# clears his queue and becomes a lodger the gathers can take. This sim ends
# command 8 at the door, so the trainer itself is the witness.
func _in_trainer(p: Dictionary) -> bool:
	if buildings == null or (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) == 0:
		return false
	var bid: int = buildings.building_on_cell(int(p.get("gx", 0)), int(p.get("gy", 0)))
	var b = buildings.get_building(bid) if bid >= 0 else null
	return b != null and buildings.types.trains_units(int(b.get("subtype", 0)))


func _pf_busy(p: Dictionary, ignore_indoors := false) -> bool:
	# A vehicle-yard LODGER is running command 8 (sub-states 10/11, FUN_004da5b0,
	# vehicles.md 2.2): state 10 with a command record that is neither 0xb nor
	# 0x19, so the finder (flags 0x20, no flag 2) never offers him. He stays on
	# the map, so none of the flags below mark him; the yard's own key does.
	if p.has("yard"):
		return true
	if (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) != 0:
		return true
	if int(p.get("held", 0)) != 0 or int(p.get("fight", 0)) != 0:
		return true
	if int(p.get("to_hut", 0)) != 0 or bool(p.get("ordered", false)):
		return true
	if not ignore_indoors and int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING:
		return true
	if int(p.get("plan", -1)) >= 0 and construction != null \
			and construction.get_plan(int(p["plan"])) != null:
		return true
	return false


# `0x004f7dc0(player, sa, sb, exclude, mode, pos, flags)` over the player's
# people (docs/engine/decodes/free_person_finder.md). `pos` is a CELL (the
# engine's byte pair is 2 per cell). `parked`: people the caller already holds
# in state 0xe (FETCH_WOOD's two looks). Returns the person Dictionary, or {}
# for none. The pick's `ai_ordered` bit is cleared.
func person_find(player: int, sa: int, sb: int, exclude: int, mode: int,
		pos: Vector2i, flags: int, parked: Array = []) -> Dictionary:
	if people == null:
		return {}
	var rows: Array = []
	var refs: Array = []
	var things := {}
	for p in people.list:
		if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
			continue
		rows.append(_pf_live_row(player, p, things, parked))
		refs.append(p)
	var bt = buildings.types if buildings != null else null
	var r := person_find_core(_pf_rec(player), mode, flags, sa, sb, exclude,
		(pos.x & 127) << 1, (pos.y & 127) << 1, things.values(), rows,
		func(s: int) -> bool: return bt != null and bt.is_vehicle_yard(s),
		func(s: int) -> int: return bt.capacity(s) if bt != null else 0)
	var k := int(r["pick"])
	if k < 0:
		return {}
	(refs[k] as Dictionary)["ai_ordered"] = false
	return refs[k]


func _dt_eject_unwanted(t: Dictionary, bid: int) -> void:
	for p in buildings.eject_others(bid, int(t["want_a"]), int(t["want_b"])):
		if not eject_from_building.is_null():
			eject_from_building.call(bid, p)


# `0x004c8910`, corrected against the 2026-10-20 re-read (docs/formats/
# ai-computer-player.md, P.3):
#   top  tower gone, or task bit 1 -> end (lock released)
#   0    examine occupant slot 0 only: wanted or the shaman -> 7; else eject;
#        state = 2 and FALL THROUGH
#   2    the attention lock (0x004f5c80) -> 3 when granted
#   3    find a person; none -> release the lock, 7; else hold him -> 4
#   4    -> 5
#   5    tower no longer ours, or state 1 -> release, abandon, 7. Else order
#        (command 8), release the lock, -> 6, and eject unwanted occupants
#        AGAIN
#   6    -> 7
#   7    end (0x004f6840 + free)
func _tick_put_in_dt(player: int, slot: int, t: Dictionary) -> void:
	var bid := int(t["building"])
	var b = buildings.get_building(bid) if buildings != null else null
	if b == null:           # (the validator, `validate_tasks`, sets task bit 1 first; this is the same exit)
		# `0x004c8927`..`0x004c8951`: the subject is re-read from the thing table
		# every turn, and a record that has been freed or recycled sends the
		# executor to 0x004c8c0a, which ends the task.
		_task_end(player, slot)
		return
	match int(t["state"]):
		0:
			var want := int(t["subtype"])
			t["want_a"] = want if want != 0 else DT_DEFAULT_WANT_A
			t["want_b"] = want if want != 0 else DT_DEFAULT_WANT_B
			var occ: Array = buildings.occupant_subtypes(bid)
			for i in range(mini(DT_CAPACITY, occ.size())):
				var s := int(occ[i])
				if s == t["want_a"] or s == t["want_b"] or s == M_PERSON_MEDICINE_MAN:
					t["state"] = 7          # 0x004c8a27 — already satisfied
					return
			_dt_eject_unwanted(t, bid)
			# State 0's arm sets the state word to 2 and runs on into state 2
			# (0x004c8a13, table 0x004c8c28[2]) in the same call.
			t["state"] = 2
			_tick_put_in_dt(player, slot, t)
		2:
			if attention_take(player, slot, t):
				t["state"] = 3
		3:
			var tower := Vector2i(int(b.get("gx", 0)), int(b.get("gy", 0)))
			var who := _dt_find_person(player, int(t["want_a"]), int(t["want_b"]), tower)
			var found := int(who.get("subtype", -1)) if not who.is_empty() else -1
			if log_commands:
				print("AI_DT_FIND p=%d tower=%d found_subtype=%d" % [player, bid, found])
			if found < 0:
				attention_release(player, slot)
				t["state"] = 7
			else:
				t["pick"] = found
				t["pick_ref"] = who
				t["state"] = 4
				take_claim(player, t, who)
		4:
			t["state"] = 5
		5:
			if int(b.get("owner", -1)) != player \
					or int(b.get("state", 0)) == DT_BUSY_STATE:
				attention_release(player, slot)
				t["state"] = 7
				return
			var who5 = t.get("pick_ref", null)
			if who5 is Dictionary and not (who5 as Dictionary).is_empty():
				# 0x004c8b1a: the AI-order bit goes on the parked person just
				# before the dispatch; it keeps him available to the next
				# finder pass until his command finishes (P.3.1).
				(who5 as Dictionary)["ai_ordered"] = true
			if order_person_into.is_valid() and who5 is Dictionary:
				order_person_into.call(player, who5, bid)
			elif not order_into_building.is_null():
				order_into_building.call(player, int(t.get("pick", t["want_a"])), bid)
			attention_release(player, slot)
			t["state"] = 6
			_dt_eject_unwanted(t, bid)
		6:
			t["state"] = 7
		_:
			_task_end(player, slot)


# --- MODULE 9, POPULATE_DRUM_TOWER — 0x004e5bf0 (docs P.3) --------------------
#
# gate(7) -> 0x004f5f70 picks a tower -> alloc type 7 with the tower and operand
# 0, i.e. PUT_PERSON_IN_DT's task wanting (firewarrior, preacher).
#
# `0x004f5f70` as a pure function, held to gamedata/oracle/dt_pick.json.
# `buildings`: entries {sub, state, occ (signed byte), occupants: [subtype of
# each LIVE occupant in slots 0..cap-1, -1 for an empty/dead slot]}; returns the
# index of the pick or -1. `firewarriors` is player+0xa33 (signed word).
static func dt_pick_core(firewarriors: int, buildings: Array, cap := 1) -> int:
	for i in range(buildings.size()):
		var b: Dictionary = buildings[i]
		if int(b["sub"]) != DT_BUILDING_SUBTYPE or int(b["state"]) == DT_BUSY_STATE:
			continue
		if int(b["occ"]) < cap:
			return i
		if firewarriors <= 0:
			continue
		var occs: Array = b["occupants"]
		for k in range(mini(cap, occs.size())):
			var s := int(occs[k])
			if s >= 0 and s != PopPerson.M_PERSON_SUPER_WARRIOR:
				return i
	return -1


# The real world's version: the player's buildings as `player+0x885` holds them,
# oldest first (`player_buildings`). Returns the building id, or -1.
func _dt_pick(player: int) -> int:
	if buildings == null:
		return -1
	var rows: Array = []
	var ids: Array = []
	for b in player_buildings(player):
		var id := int(b["id"])
		var sub := int(b.get("subtype", 0))
		var st := int(b.get("state", 0))
		if sub == DT_BUILDING_SUBTYPE and (_under_construction(b)
				or (int(b.get("flags", 0)) & PopBuildings.FLAG_DESTROYED) != 0):
			st = DT_BUSY_STATE      # not a candidate (the engine's state 1)
		var occs: Array = []
		for s in buildings.occupant_subtypes(int(id)):
			occs.append(int(s))
		rows.append({"sub": sub, "state": st, "occ": int(b.get("occupants", 0)),
			"occupants": occs})
		ids.append(int(id))
	var k := dt_pick_core(_count_subtype(player, PopPerson.M_PERSON_SUPER_WARRIOR),
		rows, DT_CAPACITY)
	return -1 if k < 0 else int(ids[k])


func _brain_populate_dt(player: int, slot: int) -> bool:
	if not can_allocate(player, TASK_TYPE_PUT_IN_DT):    # STATE bit 7, one at a time
		return false
	var bid := _dt_pick(player)
	if bid < 0:
		return false
	allocate_task_at(player, slot, TASK_TYPE_PUT_IN_DT, {
		"building": bid, "subtype": 0, "want_a": 0, "want_b": 0})
	if log_commands:
		print("AI_POPULATE_DT p=%d tower=%d" % [player, bid])
	return true


# --- MODULE 11, BRING_NEW_PEOPLE_BACK — 0x004e58b0, task type 5 (docs P.2) -----
#
# Every own person carrying the CONVERT flag (+0x10 & 0x40000: Convert Wild,
# a sermon) is walked to the base point with command 3, all at once. The flag
# is cleared on EVERY convert, "leave alone" ones included.
#
# The engine parks the party in person state 0xe; this sim has no such state, so
# `t.party` stands in. The park sets the SELECTED bit and leaving 0xe clears it
# (FUN_004d2740 0x4d2756 -> FUN_00445750(p, 0, 0), docs P.1), so the dispatch
# reaches exactly the people parked now — this task's party, under the lock.
const TASK_TYPE_BRING_BACK := 5


func _brain_bring_back(player: int, slot: int) -> bool:
	if not can_allocate(player, TASK_TYPE_BRING_BACK):  # STATE bit 5, none busy, >4 free
		return false
	if people == null:
		return false
	var any := false
	for p in people.list:
		if int(p.get("owner", -1)) == player and not bool(p.get("dead", false)) \
				and (int(p.get("flags2", 0)) & PopPerson.FLAG2_CONVERT) != 0:
			any = true
			break
	if not any:
		return false
	allocate_task_at(player, slot, TASK_TYPE_BRING_BACK, {"party": []})
	if log_commands:
		print("AI_BRING_BACK_ALLOC p=%d slot=%d" % [player, slot])
	return true


# `0x004c8070`: 0 -> 2 (falls through) ; 2 lock -> 3 ; 3 collect and clear ->
# 4 ; 4 -> 5 ; 5 order, release -> 6 ; 6 end.
func _tick_bring_back(player: int, slot: int, t: Dictionary) -> void:
	var st := int(t["state"])
	if st == 0:
		t["state"] = 2
		st = 2
	match st:
		2:
			if attention_take(player, slot, t):
				t["state"] = 3
		3:
			var party: Array = []
			for p in people.list:
				if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
					continue
				if (int(p.get("flags2", 0)) & PopPerson.FLAG2_CONVERT) == 0:
					continue
				p["flags2"] = int(p["flags2"]) & ~PopPerson.FLAG2_CONVERT
				if (int(p.get("flags", 0)) & PopPerson.FLAG_LOCKED) == 0:
					party.append(p)
			t["party"] = party
			if log_commands:
				print("AI_BRING_BACK p=%d converts=%d" % [player, party.size()])
			t["state"] = 4
		4:
			t["state"] = 5
		5:
			_attack_move(player, t, _base_cell(player), "bring-back")   # command 3
			attention_release(player, slot)
			t["state"] = 6
		6:
			_task_end(player, slot)
		_:
			pass                                  # state 1: nothing


# --- The four commands that write per-player TABLES ---------------------------
#
# None of them is a query — no handler among them stores to `UserVars`, and
# none is in `AIScript.QUERY_DEST` — so all four answer 0 to the script and are
# worth having only for what they leave in the player record. The state itself
# and the whole decode live in `sim/AISim.gd`; this is the seam that routes to
# it.
#
#   1091 SET_MARKER_ENTRY           0x0048d0ca -> 0x0048ff60
#   1092 MARKER_ENTRIES             0x0048d0e2 -> 0x00490440 -> 0x004e6550
#   1172 SET_BUCKET_USAGE           0x0048ddae -> 0x004f20e0 / 0x004f20f0
#   1173 SET_BUCKET_COUNT_FOR_SPELL 0x0048ddf6
const CMD_SET_MARKER_ENTRY := 1091
const CMD_MARKER_ENTRIES := 1092
const CMD_SET_BUCKET_USAGE := 1172
const CMD_SET_BUCKET_COUNT_FOR_SPELL := 1173
const T_ON := 1022                    # a compare with 0x3fe at 0x0048ddbe
const T_OFF := 1023


func _arg_value(args: Array, i: int) -> int:
	if i < 0 or i >= args.size():
		return 0
	return int(args[i].get("value", args[i].get("raw", 0)))


# `DO SET_MARKER_ENTRY <index> <markerA> <markerB> <c0> <c1> <c2> <c3>`. The
# operand order is read off the handler, not off the community compiler's
# name: `0x0048ff97` puts the FIRST evaluated operand in ebp, which is the one
# address arithmetic edi + ebp*8 indexes with, and the six stores at 0x00490106 take
# operands 1..6 in order.
func set_marker_entry_cmd(player: int, args: Array) -> void:
	if args.size() < 7:
		return
	set_marker_entry(player, _arg_value(args, 0),
		_arg_value(args, 1), _arg_value(args, 2),
		[_arg_value(args, 3), _arg_value(args, 4),
			_arg_value(args, 5), _arg_value(args, 6)])


# --- THE OVERRUN, FAITHFUL RULES (AISim's MARKER_ENTRY_SLOTS header) ----------
#
# The engine's marker array is ten records at `player+0x476`; SET_MARKER_ENTRY
# (`0x00490106`) and MARKER_ENTRIES (`0x004e65c4`) both address
# `+0x476 + 8*index` with no bounds check, and the very next field is
# SET_SPELL_ENTRY's table at `+0x4c6` (8 records of 12 bytes: margin dword +0,
# w word +4, spell +8, castable +9, op4 +0xa, op5 +0xb). So index 10 IS spell
# entry 0's bytes 0..7 and index 11 IS entry 0's bytes 8..11 plus entry 1's
# bytes 0..1, byte for byte, in both directions:
#
#   index 10: a = margin b0, b = margin b1, counts = margin b2, b3, w lo, w hi
#   index 11: a = SPELL, b = CASTABLE, counts = op4, op5, entry 1 margin b0, b1
#
# Under the Faithful rules the two are views on the spell entries, so the four
# shipped scripts that write index 11 (cpscr020/022/032; cpscr017 writes only
# index 10) hand their shaman a spell entry whose spell id is the marker id —
# 11 (Swamp, level 11's green), 37 and 52 (level 18's yellow and green) — with
# a margin of `markerA | 0xff00` and op4 = op5 = 0. What each does is decoded
# in docs/formats/ai-computer-player.md "The marker overrun"; and because
# `0x004d1450` rewrites byte +9 every pass, MARKER_ENTRIES reads index 11's
# second marker back as the castable byte, not the -1 the script stored.
# Under the Ascension rules the twelve separate slots stand (the departure the
# AISim header describes). Indices 12+ are written by no shipped script and
# stay dropped either way.
func set_marker_entry(player: int, index: int, a: int, b: int,
		counts: Array) -> void:
	if ascension_rules or (index != 10 and index != 11):
		super.set_marker_entry(player, index, a, b, counts)
		return
	var c: Array = [0, 0, 0, 0]
	for i in range(4):
		c[i] = _clamp_count(int(counts[i]) if i < counts.size() else 0)
	var rows := _entries_of(player)
	var e0: Dictionary = rows[0]
	if index == 10:
		e0["margin"] = _s32((a & 0xff) | ((b & 0xff) << 8) | (int(c[0]) << 16)
			| (int(c[1]) << 24))
		e0["w"] = int(c[2]) | (int(c[3]) << 8)
	else:
		e0["spell"] = a & 0xff
		e0["castable"] = b & 0xff
		e0["op4"] = int(c[0])
		e0["op5"] = int(c[1])
		var e1: Dictionary = rows[1]
		e1["margin"] = _s32((int(e1["margin"]) & ~0xffff) | int(c[2]) | (int(c[3]) << 8))


func marker_entry(player: int, index: int) -> Dictionary:
	if ascension_rules or (index != 10 and index != 11):
		return super.marker_entry(player, index)
	var rows := _entries_of(player)
	var e0: Dictionary = rows[0]
	if index == 10:
		var m := int(e0["margin"]) & 0xffffffff
		var w := int(e0["w"]) & 0xffff
		return {"a": _as_int8(m), "b": _as_int8(m >> 8),
			"counts": [(m >> 16) & 0xff, (m >> 24) & 0xff, w & 0xff, w >> 8]}
	var m1 := int(rows[1]["margin"]) & 0xffff
	return {"a": _as_int8(int(e0["spell"])), "b": _as_int8(int(e0["castable"])),
		"counts": [int(e0["op4"]) & 0xff, int(e0["op5"]) & 0xff, m1 & 0xff, m1 >> 8]}


static func _s32(v: int) -> int:
	v &= 0xffffffff
	return v - 0x100000000 if v >= 0x80000000 else v


# `DO MARKER_ENTRIES <e0> <e1> <e2> <e3>` — four entry ids, `-1` for an unused
# slot. `0x004e65b8` is the copy loop, and it is the READ side of the same
# unchecked index arithmetic `SET_MARKER_ENTRY` writes with:
#
#     word[ecx] = 0xffff                                   ; the -1 default
#     edi = the id ; if (edi == -1) skip                    0x004e65bf
#     word[ecx]   = (int16)(int8) byte[player + edi*8 + 0x476]     ; markerA
#     word[ecx+8] = (int16)(int8) byte[player + edi*8 + 0x477]     ; markerB
#     byte[task + 0x4e/0x52/0x56/0x5a] = byte[.. +0x478..0x47b]    ; the counts
#
# THE TASK. The engine takes a type-0x18 slot first (`0x004e655c` /
# `0x004e657b`) and aborts if none is free; the four resolved records then
# fill it. That is `start_guard` (the GUARD executor, `_tick_guard`), so the
# slot is real and INT_CP_FREE_ENTRIES sees it. The operands are EVALUATED
# (0x48f350 is called inside the handler's operand loop at 0x0049047b;
# `tools/ai_opcodes.json` records them as `decoded: eval`, which AIScript
# honours); `_marker_entry_ids` still refuses words that arrive unevaluated
# rather than read a pool index as an entry id. `marker_entries_payload` takes
# plain ids and is what the tests drive, because the read side is where
# indices 10 and 11 have to round-trip for the twelve-entry departure to be
# free.
func _marker_entry_ids(args: Array) -> Array:
	var ids: Array = []
	for i in range(4):
		if i >= args.size():
			return []
		if String(args[i].get("kind", "raw")) != "value":
			return []                 # unevaluated — see (b) above
		ids.append(int(args[i].get("value", 0)))
	return ids


func marker_entries_payload(player: int, ids: Array) -> Array:
	var out: Array = []
	for i in range(4):
		var id: int = int(ids[i]) if i < ids.size() else -1
		# a compare with -1, equal, at 0x004e65bf — the slot keeps its 0xffff default.
		if id == -1:
			out.append({"a": -1, "b": -1, "counts": [0, 0, 0, 0]})
			continue
		var e := marker_entry(player, id)
		if e.is_empty():
			# Past OUR twelve. The engine would read whatever follows the
			# array; we do not fabricate a record for it.
			out.append({"a": -1, "b": -1, "counts": [0, 0, 0, 0]})
			continue
		out.append({"a": int(e["a"]), "b": int(e["b"]),
			"counts": (e["counts"] as Array).duplicate()})
	marker_entries_last[player] = out
	return out


# Operand 0 of the two spell queries: a tribe token, or an ordinary field the
# engine evaluates instead (`0x004927ac`, `0x0049287c` — the identical prologue
# twice). No COUNT_WILD arm, which is why this is not `_who_of`.
func _tribe_of(arg) -> int:
	var v := int(arg.get("value", arg.get("raw", 0)))
	if v >= WHO_TRIBE_BASE and v <= WHO_TRIBE_TOP:
		v -= WHO_TRIBE_BASE
	return _acting_tribe_swap(v)


# HARNESS (`--autoplay-player`): a script written for computer player k names
# the human as BLUE (tribe 0) and itself as k's colour. Run on slot 0 it must
# see the roles swapped, or `ATTACK BLUE` is an attack on itself. tribe_swap =
# {slot: other_tribe}: for that slot's script, tribe 0 reads as `other_tribe`
# and `other_tribe` as 0. Empty in every real game.
var tribe_swap: Dictionary = {}
var _acting := -1


func _acting_tribe_swap(t: int) -> int:
	if tribe_swap.is_empty() or not tribe_swap.has(_acting):
		return t
	var o := int(tribe_swap[_acting])
	if _people_of_tribe(o) == 0:
		# That enemy is gone: the next living tribe takes its place, so the
		# proxy keeps hunting until the level has no one left.
		for c in range(1, 4):
			if c != _acting and _people_of_tribe(c) > 0:
				o = c
				break
	if t == 0:
		return o
	if t == o:
		return 0
	return t


# The message commands (CREATE_MSG_*, SET_MSG_*, CLEAR_ALL_MSG, the msg ids,
# AUTO_MESSAGES, OPEN_DIALOG, DISABLE/ENABLE_USER_INPUTS) are the GAME's, not
# the computer player's — they post to the human's message column. Main hands
# them to sim/Messages.gd through this; docs/engine/messages.md.
# (player, token, args) -> int, the value GET_MSG_ID stores.
var message_command: Callable = Callable()
const MESSAGE_TOKENS := [1111, 1112, 1113, 1114, 1143, 1174, 1175, 1176, 1177, 1178, 1179,
	1180, 1181, 1182, 1183, 1184, 1185, 1186, 1187, 1189, 1217, 1218, 1219,
	1220, 1222]

# ZOOM_TO (1111, 0x48d35c) and TURN_PANEL_ON (1143, 0x48d7c7) belong to the
# human's screen, like the messages (docs/engine/decodes/ai_worship_residue.md
# 10.1, DECODED 2026-10-22, oracles d1_zoom_to / d1_panel_on). Main runs them
# through `message_command`; the operand arithmetic lives here, held to the
# fixtures by test_d2g_queue.
const CMD_ZOOM_TO := 1111
const CMD_TURN_PANEL_ON := 1143
const PANEL_TAB_IDS := {0: 0x27, 1: 0x26, 2: 0x28}        # buildings, spells, people
const PANEL_TAB_NAMES := {0: "buildings", 1: "spells", 2: "people"}


# FUN_004901e0: ZOOM_TO x y angle. The point is built from the LOW BYTES of x and
# y - the centre of the cell at byte coordinates (x, y), engine units - and
# FUN_00417ca0(&pt, (s16) angle, 0) starts the eased camera flight (fly = 0)
# UNLESS AUTO_MESSAGES is OFF ([0x89c669] & 0x1000000). Returns [] when skipped,
# else [x, y, angle word, fly]; a negative angle (0xffff) keeps the bearing.
static func zoom_to_cut(x: int, y: int, angle: int, auto_messages_off: bool) -> Array:
	if auto_messages_off:
		return []
	return [(((x & 0xff) & 0xfe) + 1) << 8, (((y & 0xff) & 0xfe) + 1) << 8,
		angle & 0xffff, 0]


# FUN_00492d20: TURN_PANEL_ON n over the in-game UI element list `[[id, state],
# ...]` in link order. n 0/1/2 sets `state` ONE-HOT on the three tab elements
# 0x27 (buildings) / 0x26 (spells) / 0x28 (people) - 1 on the n-th, 0 on the
# others, every other element untouched - then PRESSES that tab; any other n
# does nothing. Not gated on AUTO_MESSAGES. Returns {"states": [...], "pressed": ""}.
static func panel_on(n: int, list: Array) -> Dictionary:
	var states: Array = []
	for e in list:
		states.append(int(e[1]))
	if not PANEL_TAB_IDS.has(n):
		return {"states": states, "pressed": ""}
	var target: int = PANEL_TAB_IDS[n]
	for i in range(list.size()):
		var id := int(list[i][0])
		if id == 0x26 or id == 0x27 or id == 0x28:
			states[i] = 1 if id == target else 0
	return {"states": states, "pressed": String(PANEL_TAB_NAMES[n])}



# =============================================================================
# THE ABSORBED RUNNER SLOTS  (docs/formats/ai-scripts.md, "the decoded slots")
# =============================================================================
#
# GIVE_PLAYER_SPELL (1144, 0x004916f0) / REMOVE_PLAYER_THING (1163, 0x00491570)
#   op0 `player`: tribe token BLUE..GREEN (else EvalField); op1 `symbol`:
#   EvalField gives the id, but the ARM is chosen by `switch (Fields[w].Value)`
#   -- the symbol's own index, not the value it evaluates to. So a `$n` that
#   holds a spell id does nothing; a CONSTANT field whose Value happens to be
#   0x4a0..0x4de would match (the Type is not tested).
#     spell arm    symbols 0x4a0..0x4b0, 0x4db..0x4de (1184..1200, 1243..1246)
#                  give 0x004c2c40: set bit id of dword[0x96070a + 0x38p]
#                  remove 0x004c2c60: clear it AND zero the one-off charge byte
#     building arm symbols 0x4b7..0x4be, 0x4c2, 0x4c4 (1207..1214, 1218, 1220)
#                  give 0x00408e30: set bit id of +0x96070e
#                  remove 0x00408e50: clear it, and clear +0x960712 / +0x960716
#                  (the LEVEL and ONCE masks) too
#   Shipped uses: `0 INT_LIGHTNING`, `0 INT_BLAST` -- tribe 0 is the HUMAN, so
#   `player_thing_changed` is the hook Main uses to move the real panel masks.
const CMD_GIVE_PLAYER_SPELL := 1144
const CMD_REMOVE_PLAYER_THING := 1163
const CMD_FLASH_BUTTON := 1142
const CMD_GIVE_UP_AND_SULK := 1221
const CMD_CLEAR_GUARDING_FROM := 1093
const CMD_IS_BUILDING_NEAR := 1106
const CMD_IS_SHAMAN_AVAILABLE_FOR_ATTACK := 1135
const CMD_GET_NUM_PEOPLE_CONVERTED := 1167
const CMD_GET_NUM_PEOPLE_BEING_PREACHED := 1168
const CMD_COUNT_ANGELS := 1192
const CMD_IS_SHAMAN_IN_AREA := 1194
const CMD_CHECK_IF_PERSON_PREACHED_TO := 1191
const CMD_HAS_BLUE_KILLED_A_GHOST := 1129

const THING_SPELL_RANGES := [[1184, 1200], [1243, 1246]]
const THING_BUILDING_RANGES := [[1207, 1214], [1218, 1218], [1220, 1220]]

# player -> bit mask of spell ids given/removed by script (bit = spell id).
var script_spell_mask: Dictionary = {}
# player -> [permanent, level, once] building masks as the script left them.
var script_building_masks: Dictionary = {}
# (player, is_spell, id, give) -> void. Main wires tribe 0 to the panel.
var player_thing_changed: Callable = Callable()


func thing_arm(symbol: int) -> String:
	for r in THING_SPELL_RANGES:
		if symbol >= int(r[0]) and symbol <= int(r[1]):
			return "spell"
	for r in THING_BUILDING_RANGES:
		if symbol >= int(r[0]) and symbol <= int(r[1]):
			return "building"
	return ""


func give_or_remove_thing(player: int, args: Array, give: bool) -> String:
	if args.size() < 2:
		return "short-args"
	var who := _tribe_of(args[0])
	var sym := int(args[1].get("symbol", -1))
	var id := int(args[1].get("value", 0))
	var arm := thing_arm(sym)
	if arm == "" or who < 0 or who > 3 or id < 0 or id > 31:
		return "no-arm"
	if arm == "spell":
		var m := int(script_spell_mask.get(who, 0))
		if give:
			m |= 1 << id
		else:
			m &= ~(1 << id)
			one_off_clear(who, id)               # the one-off charge byte
		script_spell_mask[who] = m
	else:
		var bm: Array = script_building_masks.get(who, [0, 0, 0])
		var sc = script_for(who)
		if give:
			bm[0] = int(bm[0]) | (1 << id)
			if sc != null:
				sc.buildings_available |= 1 << id
		else:
			for k in range(3):
				bm[k] = int(bm[k]) & ~(1 << id)
			if sc != null:
				sc.buildings_available &= ~(1 << id)
		script_building_masks[who] = bm
	if player_thing_changed.is_valid():
		player_thing_changed.call(who, arm == "spell", id, give)
	return "%s-%s" % ["give" if give else "remove", arm]


# GIVE_UP_AND_SULK ON|OFF (1221, 0x0048e6a1). ON: `+0x941 |= 0x40`, then
# `0x0041ca10` (R.7, DECODED whole, WP06-20). Over the player's own list
# (`+0x881`, next `+8`, the successor read first), per person in turn:
#   0x41ca2f  not the shaman and on a vehicle (`+0x9f`): 0x466c80(p, 1), the
#             forced exit (Vehicles.throw_out);
#   0x41ca4d  an ANGEL (sub 8): health `+0x6e` = (rand() & 0x3f) + 0x20;
#   0x41ca91  HYPNOTISED (`+0x11 & 0x40` = +0x10 & 0x4000): the way-back
#             countdown `+0xac` = (rand() & 0x3f) + 8;
#   0x41cad3  a GHOST (`+0x11 & 8`): destroyed (0x4ef180);
#   0x41cae2  a SPY: unmasked (0x4de7f0).
# Then 0x41cafb: every thing on the live list [0x890324] owned by the tribe
# that is type 10 subtype 0xc with `+0x75 == 7` — a dead SHAMAN's soul — is
# destroyed, so she does not come back. Then `0x0041cc20`, THE CHARGE: every live person of the tribe is ordered onto the
# local player's shaman (command 0x1c, attack person) — or, if she is dead, to his
# first building / person / reincarnation site. OFF only clears the flag. The
# flag is read by: the population check (`Buildings.sulking` -> no breeding),
# Convert Wild (`PersonSpells.sulking` -> fizzles), a lost person's drain threshold
# (`CantGetThere.sulking` -> 0x20) and a listener's conversion (`Preaching.sulking`
# -> immediate, no timer, no roll, no cap) — and the computer-player driver
# (0x461599), which skips the sulking player's whole update from then on.
var sulking: Dictionary = {}
var sulk_charges := 0
var destroy_person: Callable = Callable()      # (person) -> void: FUN_004ef180
var destroy_shaman_souls: Callable = Callable()   # (tribe) -> int: 0x41cafb's loop


func give_up_and_sulk(player: int, args: Array) -> int:
	if args.is_empty():
		return 0
	var w := int(args[0].get("raw", 0))
	if w == T_ON:
		sulking[player] = true
		var n := 0
		if people != null:
			for p in people.list.duplicate():
				if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
					continue
				var sub := int(p.get("subtype", 0))
				if sub != PopPerson.M_PERSON_MEDICINE_MAN and int(p.get("held", 0)) != 0 \
						and vehicles != null:
					vehicles.throw_out(p)            # 0x41ca45: 0x466c80(p, 1)
				if sub == PopPerson.M_PERSON_ANGEL:
					p["health"] = (int(people.rand()) & 0x3f) + 0x20      # 0x41ca85
				var f2 := int(p.get("flags2", 0))
				if (f2 & PopPerson.FLAG2_HYPNOTISED) != 0:
					p["hypno_turns"] = (int(people.rand()) & 0x3f) + 8   # 0x41cac9
				if (f2 & PopPerson.FLAG2_GHOST) != 0:
					_destroy(p)                      # 0x41cada
				if sub == PopSpy.SPY:
					PopSpy.unmask(p)                 # 0x41cae9
					n += 1
		if destroy_shaman_souls.is_valid():
			destroy_shaman_souls.call(player)        # 0x41cafb..0x41cb2b
		_sulk_charge(player)
		return n
	if w == T_OFF:
		sulking.erase(player)
	return 0


func _destroy(p: Dictionary) -> void:
	if buildings != null and (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) != 0:
		for id in buildings.items:
			if buildings.eject_person(int(id), p):
				break
	if destroy_person.is_valid():
		destroy_person.call(p)
	elif people != null:
		people.remove(p)


# `0x0041cc20`, THE CHARGE (ai-computer-player.md R.7). One shared command: if
# the LOCAL player's shaman lives, command 0x1c (attack thing) on her, and
# `+0x941 |= 0x80`; else `+0x941 &= ~0x80` and command 3 (walk) to his first
# building's door, else his first person's cell, else his reincarnation site
# `+0x911` — nothing at all when his reincarnation is off (`+0x93f & 1`). Every
# live person of the sulking tribe whose state's flags1 byte (`0x5a6f7a +
# 5*state`) lacks 0x20 gets `+0xc |= 0x10`, his queue cleared and that command.
# Command 0x1c FOLLOWS her by itself (the chase FUN_0051bf10), and the sulking
# player never thinks again (0x461599), so the charge is given exactly once.
const SULK_STATE_SKIP := 0x20          # (0x5a6f7a + 5*state) & 0x20
var order_attack_person: Callable = Callable()   # (player, persons, target) -> int: command 0x1c
var sulk_targets_shaman: Dictionary = {}         # player -> +0x941 & 0x80


static func sulk_takes(p: Dictionary) -> bool:
	var s := PopIdle.engine_state(p)
	if s >= 0 and s < PopPerson.STATE_FLAGS1.size() \
			and (int(PopPerson.STATE_FLAGS1[s]) & SULK_STATE_SKIP) != 0:
		return false
	return true


func _sulk_charge(player: int) -> void:
	if people == null:
		return
	var human := _shaman_of(0)
	var target := Vector2i(-1, -1)
	if human.is_empty():
		sulk_targets_shaman.erase(player)            # +0x941 &= ~0x80
		var b := _nav_pool_buildings(0)
		if not b.is_empty():
			target = buildings.door_cell(b[0]) if buildings != null and buildings.has_method("door_cell") \
				else Vector2i(int(b[0]["gx"]), int(b[0]["gy"]))
		else:
			var fp := _nav_first_person(0)
			if not fp.is_empty():
				target = fp["cell"]
			elif not reincarnation_off(0) and base_cell_of.is_valid():
				target = base_cell_of.call(0)
		if target.x < 0:
			return
	else:
		sulk_targets_shaman[player] = true           # +0x941 |= 0x80
	var party: Array = []
	for p in people.list:
		if int(p.get("owner", -1)) == player and not bool(p.get("dead", false)) \
				and (int(p.get("flags2", 0)) & PopPerson.FLAG2_GHOST) == 0 \
				and sulk_takes(p) \
				and (buildings == null or (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) == 0):
			PersonCommands.clear(p)
			party.append(p)
	if party.is_empty():
		return
	if not human.is_empty():
		if order_attack_person.is_valid():
			order_attack_person.call(player, party, human)
		sulk_charges += 1
	elif order_party_to.is_valid():
		for p in party:
			p["ai_goal"] = target
		order_party_to.call(player, party, target.x, target.y, "sulk")
		sulk_charges += 1


# --- the small level commands (R.7 / R.10a) ------------------------------------
const CMD_COUNT_GUARD_FIRES := 1130
var trigger_fire: Callable = Callable()        # (cell) -> bool: FUN_004fbf40, +0x6d |= 2
var mana_give: Callable = Callable()           # (tribe, n): player+0x955 += n
var guard_marker_cells: Callable = Callable()  # () -> Array[Vector2i]: GuardOrder markers
var auto_messages_off: Callable = Callable()   # () -> bool: [0x89c66c] & 1
var convert_marker: Dictionary = {}            # player -> cell (CONVERT_AT_MARKER, one shot)
var build_side: Dictionary = {}                # player -> +0x5b2 (SET_BUILDING_DIRECTION)
var marvellous: Dictionary = {}                # player -> true (+0x941 & 2)
var game_flags := 0                            # [0x89d17c]: 4 auto-build, 8 auto-house, 0x40 push, 0x10 braves only
var call_to_arms_asked := 0
var marvellous_kills := 0
var team_killed := 0
var wilds_fixed := 0


func _set_game_flag(args: Array, bit: int, on_clears: bool) -> void:
	if args.is_empty():
		return
	var w := int(args[0].get("raw", 0))
	var on := w == T_ON
	if w != T_ON and w != T_OFF:
		return
	if on_clears:
		game_flags = (game_flags & ~bit) if on else (game_flags | bit)
	else:
		game_flags = (game_flags | bit) if on else (game_flags & ~bit)


# The (2r+1)^2 block of CELLS round a half-cell script point.
func _area_cells(args: Array) -> Array:
	var out: Array = []
	if args.size() < 3:
		return out
	var cx := PopWorld.wrapc(((_arg_value(args, 0) & 0xfe) >> 1) + cell_shift.x)
	var cy := PopWorld.wrapc(((_arg_value(args, 1) & 0xfe) >> 1) + cell_shift.y)
	var r := maxi(0, _arg_value(args, 2))
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			out.append(Vector2i(PopWorld.wrapc(cx + dx), PopWorld.wrapc(cy + dy)))
	return out


# KILL_TEAM_IN_AREA x y r (0x490a10 -> 0x4f1e00): destroy EVERY person, any
# owner, in the block (FUN_004ef180).
func kill_team_in_area(args: Array) -> int:
	if people == null:
		return 0
	var n := 0
	var seen := {}
	for c in _area_cells(args):
		if seen.has(c):
			continue
		seen[c] = true
		for p in people.at_cell(c.x, c.y).duplicate():
			if not bool(p.get("dead", false)):
				_destroy(p)
				n += 1
	team_killed += n
	return n


# FIX_WILD_IN_AREA x y r (0x491350 -> 0x4f1fe0): every wild man in the block
# gets `+0x7f |= 2` = FIXED (a hut birth never takes him; Convert Wild makes
# him a brave that is not a "new person").
func fix_wild_in_area(args: Array) -> int:
	if people == null:
		return 0
	var n := 0
	var seen := {}
	for c in _area_cells(args):
		if seen.has(c):
			continue
		seen[c] = true
		for p in people.at_cell(c.x, c.y):
			if int(p.get("subtype", 0)) == PopPerson.M_PERSON_WILD:
				p["fixed"] = true
				n += 1
	wilds_fixed += n
	return n


# MOVE_SHAMAN_TO_MARKER m (0x48d5d5 -> 0x4f2890(&player0, m)): unless
# AUTO_MESSAGES is OFF, walk PLAYER 0's shaman (the human's) to the marker.
func move_shaman_to_marker(args: Array) -> void:
	if auto_messages_off.is_valid() and bool(auto_messages_off.call()):
		return
	var m := _marker_cell(_arg_value(args, 0))
	var sh := _shaman_of(0)
	if m.x < 0 or sh.is_empty() or order_party_to.is_null():
		return
	order_party_to.call(0, [sh], m.x, m.y, "move-shaman")


# COUNT_GUARD_FIRES x y r (0x4f2980): the type-10 things (GuardOrder markers) in
# the block.
func count_guard_fires(args: Array) -> int:
	if not guard_marker_cells.is_valid():
		return 0
	var cells := {}
	for c in _area_cells(args):
		cells[c] = true
	var n := 0
	for mc in guard_marker_cells.call():
		if cells.has(mc):
			n += 1
	return n


# MARVELLOUS_HOUSE_DEATH (+0x941 & 2), the person tick 0x4d3cc8: a person of the
# tribe who is INSIDE a building and was converted by a PREACHER (`+0x14 &
# 0x1000000`) is destroyed outright.
func _marvellous_turn(player: int) -> void:
	if not marvellous.has(player) or people == null:
		return
	for p in people.list.duplicate():
		if int(p.get("owner", -1)) == player and bool(p.get("preached", false)) \
				and (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) != 0 \
				and not bool(p.get("dead", false)):
			marvellous_kills += 1
			_destroy(p)


# FLASH_BUTTON id ON|OFF (1142, 0x00491810). The id maps through
# `word[0x5ae448 + 2*id]`: ids 0..8 -> 2..10, 9..16 -> 34..41, 17..35 ->
# 13..31. For 0x10 < id < 0x24 the mapped value is a SPELL: 13..33 -> 1..21
# with 28/29 swapped (-> 17/16). ON writes the element to ONE global byte
# (0x68c6c9), OFF writes 0xff -- one flashing button at a time. A word that is
# neither ON nor OFF uses an uninitialised local (here: no change).
# `flash_button` is -1 (off) or {"id", "mapped", "spell"}.
var flash_button = -1


static func flash_map(id: int) -> int:
	if id >= 0 and id <= 8:
		return id + 2
	if id >= 9 and id <= 16:
		return id - 9 + 34
	if id >= 17 and id <= 35:
		return id - 17 + 13
	return 0


static func flash_spell(id: int) -> int:
	if id <= 0x10 or id >= 0x24:
		return -1
	var m := flash_map(id)
	if m == 28:
		return 17
	if m == 29:
		return 16
	return m - 12


func flash_button_cmd(args: Array) -> void:
	if args.size() < 2:
		return
	var w := int(args[1].get("raw", 0))
	if w == T_ON:
		var id := int(args[0].get("value", 0))
		flash_button = {"id": id, "mapped": flash_map(id), "spell": flash_spell(id)}
	elif w == T_OFF:
		flash_button = -1


# CLEAR_GUARDING_FROM e0..e3 (1093, 0x00492090): for each entry id (-1 skips)
# resolve its two marker cells and re-order every person of the tribe whose
# current order targets marker A's cell (or B's) back to the player's home
# point (0x004f6020). The matching is DECODED; "re-ordered by 0x0043b2a0" is
# inferred from that routine's role. The `0x004df1c0` per-person test is not
# modelled (any live person of the tribe is eligible).
var last_cleared_guarding: Array = []


func clear_guarding_from(player: int, ids: Array) -> int:
	last_cleared_guarding = []
	if people == null:
		return 0
	var cells: Array = []
	for id in ids:
		if int(id) == -1:
			continue
		var e := marker_entry(player, int(id))
		if e.is_empty():
			continue
		cells.append([_marker_cell(int(e["a"])), _marker_cell(int(e["b"]))])
	if cells.is_empty():
		return 0
	var home := _base_cell(player)
	var moved: Array = []
	for pair in cells:
		var a: Vector2i = pair[0]
		var b: Vector2i = pair[1]
		for p in people.list:
			if int(p.get("owner", -1)) != player or bool(p.get("dead", false)) \
					or moved.has(p):
				continue
			var goal = p.get("ai_goal", null)
			if not (goal is Vector2i):
				if p.has("ox"):
					goal = Vector2i(int(p["ox"]), int(p["oy"]))
				else:
					continue
			if (a.x >= 0 and goal == a) or (b.x >= 0 and goal == b):
				moved.append(p)
	if not moved.is_empty():
		for p in moved:
			p.erase("ai_goal")
		if order_party_to.is_valid():
			order_party_to.call(player, moved, home.x, home.y)
	last_cleared_guarding = moved
	return moved.size()


# CLEAR_STANDING_PEOPLE (1116, no operands; jump-table entry 88 -> 0x48d453):
# `0x4f2520(player, 0x63)` - every one of the player's people in group 99 gets
# +0xaf = 0 (`0x4f253e`; the `+0x14 & 0x2000` clear beside it is
# RouteProbe.clear_no_vehicles; `+0x7f & 1` has no counterpart here). Nothing else is done to them: they stay where they
# stand, free for the next gather. No shipped script uses it.
func clear_standing_people(player: int) -> int:
	var n := 0
	if people == null:
		return 0
	for p in people.list:
		if int(p.get("owner", -1)) == player and int(p.get("ai_claim", 0)) == GUARD_GROUP:
			p["ai_claim"] = 0
			RouteProbe.clear_no_vehicles(p)
			n += 1
	return n


# --- the cheap queries ---------------------------------------------------------

# 1106 IS_BUILDING_NEAR model x y tribe r -> (dx+dy)/2 to the first BUILT
# building of that model of the tribe with wrapped |dx|,|dy| <= 2r, else 0
# (0x004f30a0). x,y and the building position are in the engine's 2-per-cell
# units (the doc's `2r`); a building exactly on the point therefore reads 0.
func is_building_near(args: Array) -> int:
	if buildings == null or args.size() < 5:
		return 0
	var model := int(args[0].get("value", 0))
	var x := int(args[1].get("value", 0))
	var y := int(args[2].get("value", 0))
	var tribe := _tribe_of(args[3])
	var r := int(args[4].get("value", 0))
	for id in buildings.items:
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != tribe or int(b.get("subtype", 0)) != model:
			continue
		if _under_construction(b):
			continue
		var dx := absi(PopWorld.wrap_delta(int(b["gx"]) * 2, x))
		var dy := absi(PopWorld.wrap_delta(int(b["gy"]) * 2, y))
		if dx <= 2 * r and dy <= 2 * r:
			return (dx + dy) / 2
	return 0


# 1194 IS_SHAMAN_IN_AREA tribe marker r -> 1 iff the tribe's shaman stands in
# the (2r+1)^2 square round the marker (0x004f5300).
func is_shaman_in_area(args: Array) -> int:
	if people == null or args.size() < 3:
		return 0
	var tribe := _tribe_of(args[0])
	var id := int(args[1].get("value", 0))
	var r := int(args[2].get("value", 0))
	if id < 0 or id >= markers.size() or r < 0:
		return 0
	var m: Vector2i = markers[id]
	for p in people.in_box(m.x, m.y, r):
		if int(p.get("owner", -1)) == tribe \
				and int(p.get("subtype", 0)) == PopPerson.M_PERSON_MEDICINE_MAN:
			return 1
	return 0


# 1135 IS_SHAMAN_AVAILABLE_FOR_ATTACK tribe -> 1 iff the tribe's shaman exists,
# is in no task (`+0xaf == 0`) and no live ATTACK (type 0x14) task slot has
# `AWAY_SHAMAN` (`+0x4d`) != 0 (0x004f2840, docs/engine/decodes/attack_gather.md
# 3; oracle `ai_shaman_available`). `away[5]` is that snapshot byte.
func is_shaman_available_for_attack(args: Array) -> int:
	if args.is_empty():
		return 0
	var who := _tribe_of(args[0])
	var sh := _shaman_of(who)
	if sh.is_empty() or int(sh.get("ai_claim", 0)) != 0 or _in_any_party(who, sh):
		return 0
	for t in tasks.get(who, []):
		if t != null and int(t.get("type", -1)) == TASK_TYPE_ATTACK \
				and int((t["away"] as PackedInt32Array)[ATTACK_SHAMAN_CLASS]) != 0:
			return 0
	return 1


# 1167 GET_NUM_PEOPLE_CONVERTED tribe: word player+0xa1d, the tally of people
# the tribe has converted. Main calls note_converted from Preaching's event.
var converted_by: Dictionary = {}


func note_converted(tribe: int) -> void:
	converted_by[tribe] = int(converted_by.get(tribe, 0)) + 1


# 1168: that tribe's people in state 0x17 (Preaching.STATE_LISTEN).
func count_being_preached(args: Array) -> int:
	if people == null or args.is_empty():
		return 0
	var who := _tribe_of(args[0])
	var n := 0
	for p in people.list:
		if int(p.get("owner", -1)) == who and int(p.get("state", -1)) == 0x17 \
				and not bool(p.get("dead", false)):
			n += 1
	return n


# 1192 COUNT_ANGELS tribe: `word player+0xa37` = the per-subtype person count
# array `+0xa27[8]`, i.e. the tribe's people of subtype 8 (the angel).
func count_angels(args: Array) -> int:
	if people == null or args.is_empty():
		return 0
	return _count_subtype(_tribe_of(args[0]), PopPerson.M_PERSON_ANGEL)


# 1191 CHECK_IF_PERSON_PREACHED_TO writes op0 = blue+0x93d >> 31 and, only when
# that is non-zero, op1/op2 = bytes 0x98cecc/0x98cecd. We have none of the
# three (the tutorial's "person preached to" latch): op0 answers 0, so the
# extras are never read; query_extra exists so the runner's write path is real.
var preached_to_extra: Array = [0, 0]

# The BLUE player record's flags dword (`blue+0x93d`): bit 9 "killed a ghost"
# (1129 reads `& 0x200`, so it answers 0 OR 512 -- never normalised to 1), bits
# 10..13 the tutorial's encyclopaedia / shaman-icon / house-info latches
# (1145/1149/1150/1157), bit 31 the preached-to latch (1191 op 0). Bits 11/12
# are set by the shaman portrait's clicks (Main) and cleared by 1147/1148; bit
# 31 by the preaching path; 10 and 13 by nothing here yet.
var blue_flags := 0
# `+0x93d & 0x200` of player 0: set by 0x4f2a50, whose one caller is the
# melee enter 0x5184e0 destroying a ghost (People.set_state / Main).
const BLUE_GHOST_KILLED := 0x200


func query_extra(_player: int, token: int, k: int) -> int:
	if token == CMD_CHECK_IF_PERSON_PREACHED_TO and k >= 1 and k <= 2:
		return int(preached_to_extra[k - 1])
	return 0



# FLYBY_* tokens 1205..1215 are the GAME's level camera script (sim/Flyby.gd),
# handed to Main's `_flyby_command(player, token, values)`.
const FLYBY_FIRST := 1205
const FLYBY_LAST := 1215
var flyby_command: Callable = Callable()


# --- REINCARNATION ON/OFF, the base marker, the prison and tutorial queries ---
#
# SET_REINCARNATION ON|OFF (1164, `0x0048dc26`): ON (`0x3fe`) clears the
# running player's `+0x93d & 0x10000`; OFF (`0x3ff`) sets it and calls
# `FUN_0044ff80(player + 0x911, -1, 0)`, which clears the site's no-build disc;
# any other word does nothing. SET_NO_BLUE_REINC (1193, `0x0048e1ea`) does the
# OFF half for PLAYER 0, whoever runs it. The bit is read by the person-death
# handler (`FUN_004d5cf0` at `0x4d5d31`: a dying SHAMAN of a tribe with the bit
# set leaves NO soul, so nothing reincarnates her; everything else in the death
# — hints, mana, stats — still runs), by the "your shaman died" hint
# (`0x4d5ec7`: lang00 593 only while player 0's bit is CLEAR), the sulk
# charge's last fallback (`0x41cd37`: the reincarnation site `+0x911` only while
# the bit is clear — `_sulk_charge`'s `reincarnation_off(0)`), the elimination
# cleanup (`0x41b8e7`: with the bit clear, effect 77 DELETE_RS_PILLARS and the
# site's disc dismantled - Main._cleanup_eliminated) and the reincarnation-site
# order 18 (`FUN_00433a10` sub 0, `0x433bd2`: arrived at the site with the bit
# SET, the order ends through its exit 0x434046 and the rite never starts -
# Main._reinc_turn / _reinc_abort). armageddon.md §12.4.
# Level start clears it (`0x42b46b`), so it is set only by these commands.
# docs/engine/decodes/armageddon.md §12.4, prison.md §2.
const CMD_SET_REINCARNATION := 1164
# VEHICLE_PATROL people m1 m2 m3 m4 kind (1101): sim/AIVehicleTasks.gd, task 27.
const CMD_VEHICLE_PATROL := 1101
# (player, driver, cells: Array) -> void: command 3 to each cell, queued in order
# (0x435730 x4 then the dispatch 0x4359b0) — the patrol's last step.
var order_patrol: Callable = Callable()
# What each patrol did, for the soak: "leak", "no-vehicles", "sent:N".
var vehicle_patrol_log: Array = []
const CMD_SET_NO_BLUE_REINC := 1193
var reinc_off: Dictionary = {}           # tribe -> true: player+0x93d & 0x10000
# (tribe) -> void: FUN_0044ff80(site, -1, 0), the site's disc cleared.
var dismantle_site: Callable = Callable()


func reincarnation_off(tribe: int) -> bool:
	return bool(reinc_off.get(tribe, false))


func _reinc_set_off(tribe: int) -> void:
	reinc_off[tribe] = true
	if dismantle_site.is_valid():
		dismantle_site.call(tribe)


func set_reincarnation(player: int, args: Array) -> void:
	if args.is_empty():
		return
	var w := int(args[0].get("raw", 0))
	if w == T_ON:
		reinc_off.erase(player)
	elif w == T_OFF:
		_reinc_set_off(player)


# SET_BASE_MARKER m (1066, `0x0048cd86` -> `0x004f52d0`): `+0x596 |= 0x10`,
# `byte +0x5b7 = m`. SET_BASE_RADIUS r (1067, `0x0048cdc7` -> `0x004f52f0`):
# `byte +0x5b8 = r`. RESET_BASE_MARKER (1065, `0x0048cd45` -> `0x004f52c0`, and
# the computer-player init `0x00461dac`) clears the flag. The ONLY reader is the
# brain's pre-step `0x004e5b60` (`0x004f52b0` has one caller, `0x4e5b77`; the
# two bytes are read at `0x4e5b87` / `0x4e5b8d` and nowhere else), which hands
# them to the DEFEND_BASE allocation as its position and radius — arguments
# DEFEND_BASE's executor copies and never reads again (ai-computer-player.md,
# "the brain's pre-step"). So the commands change the task's recorded
# `pos`/`radius` and nothing a player can see.
const CMD_RESET_BASE_MARKER := 1065
const CMD_SET_BASE_MARKER := 1066
const CMD_SET_BASE_RADIUS := 1067
var base_marker: Dictionary = {}         # player -> marker id (+0x596 & 0x10 set, +0x5b7)
var base_radius: Dictionary = {}         # player -> +0x5b8 (zeroed at load)


# IS_PRISON_ON_LEVEL dest (1223, `0x00499960`): `[0x8922e8] != 0`, the census's
# last prison (prison.md §1). The tutorial's queries (ai-scripts.md):
# IS_PLAYER_IN_WORLD_VIEW (1139) `word[0x89c6c1] == 2`, the zoomed-out view;
# COUNT_BLUE_SHAPES (1155, `0x004f2720`) player 0's plans (type 9) with no shell
# (`+0x92 == 0`); COUNT_BLUE_IN_HOUSES (1156, `0x004f2670`) player 0's people
# inside (`+0x0c & 0x800000`) a building whose typerec `+0x48` has 0x20 and is
# not a drum tower (4); COUNT_BLUE_WITH_BUILD_COMMAND (1160, `0x004f25f0`) player
# 0's people in state 10 / 0x21 whose current order is an unfinished command 6 —
# here a member of a live plan's crew (`_building_order_count`): the crew IS this sim's command 6 record (`Person.command_type` reports 6 for it), as the
# free-person finder already uses); DESELECT_ALL_BLUE_PEOPLE (1141, `0x004f27a9`)
# clears the selected bit of every person in player 0's list.
const CMD_IS_PLAYER_IN_WORLD_VIEW := 1139
const CMD_DESELECT_ALL_BLUE_PEOPLE := 1141
# The shaman-portrait click latches, BLUE's +0x93d bits 11 / 12: set by the
# portrait's left / right click (Main._on_portrait_clicked / _on_portrait_zoom,
# 0x4a0fb1 / 0x4a103b), read by 1149 / 1150, cleared by these one-liners
# (docs/engine/decodes/cycling_zoom.md section 5).
const CMD_CLEAR_SHAMAN_LEFT_CLICK := 1147
const CMD_CLEAR_SHAMAN_RIGHT_CLICK := 1148
const CMD_COUNT_BLUE_SHAPES := 1155
const CMD_COUNT_BLUE_IN_HOUSES := 1156
const CMD_COUNT_BLUE_WITH_BUILD_COMMAND := 1160
const CMD_IS_PRISON_ON_LEVEL := 1223
var in_world_view: Callable = Callable()       # () -> bool, the overview is up
var deselect_blue: Callable = Callable()       # () -> void


func count_blue_shapes() -> int:
	var n := 0
	if construction == null:
		return 0
	for id in construction.plans:
		var pl: Dictionary = construction.plans[id]
		if int(pl.get("owner", -1)) == 0 and int(pl.get("building", -1)) < 0:
			n += 1
	return n


func count_blue_in_houses() -> int:
	var n := 0
	if people == null or buildings == null:
		return 0
	var types = buildings.types
	for p in people.list:
		if int(p.get("owner", -1)) != 0 or bool(p.get("dead", false)):
			continue
		if (int(p.get("flags", 0)) & PopBuildings.FLAG_IN_BUILDING) == 0:
			continue
		var id: int = buildings.building_on_cell(int(p["gx"]), int(p["gy"]))
		if id < 0 or not buildings.items.has(id):
			continue
		var sub := int(buildings.items[id].get("subtype", 0))
		if sub != 4 and types != null and _typerec_flags48(types, sub) & 0x20 != 0:
			n += 1
	return n


static func _typerec_flags48(types, subtype: int) -> int:
	var r: Dictionary = types.rec(subtype)
	var raw := String(r.get("raw", ""))
	if raw.length() < 0x4a * 2:
		return 0
	return raw.substr(0x48 * 2, 2).hex_to_int()


# --- B-AIW4 / B-AIW8: the level triggers, REMOVE_HEAD_AT_POS, DELETE_SMOKE_STUFF,
# the script timer (docs/engine/decodes/ai_worship_residue.md sections 5 and 10).
const CMD_TRIGGER_LEVEL_LOST := 1169     # 0x48dd13 -> FUN_0049a1f0: LOCAL +0x93d |= 0x20000
const CMD_TRIGGER_LEVEL_WON := 1170      # 0x48dd2b -> FUN_0049a1c0: LOCAL +0x93d |= 0x40000
const CMD_REMOVE_HEAD_AT_POS := 1171     # 0x48dd43 -> FUN_004f2160
const CMD_DELETE_SMOKE_STUFF := 1199     # 0x48e2c9 -> 0x490ba0 -> FUN_004f1ed0
const CMD_SET_TIMER_GOING := 1200        # 0x48e2e1
const CMD_REMOVE_TIMER := 1201           # 0x48e32e
const CMD_HAS_TIMER_REACHED_ZERO := 1202 # 0x48e357
# The effect subtypes FUN_004f1ed0 deletes (table 0x4f1fcc): building smoke,
# a smoke plume, FIRESTORM_SMOKE, SWAMP_MIST.
const SMOKE_STUFF := [0x42, 0x4b, 0x4f, 0x55]
const TIMER_TPS := 12                    # byte [0x89d161]: the timer's n is SECONDS

# Callable(won: bool): the script's verdict lands on the LOCAL player's flags
# (Victory.flags bit 4 / bit 2), whichever computer player ran the command.
var level_trigger: Callable = Callable()
# Callable(cell: Vector2i) -> int: delete the first worship TRIGGER on the cell.
var remove_head: Callable = Callable()
# Callable(cells: Array, subtypes: Array) -> int: delete those effects.
var delete_smoke: Callable = Callable()

# The script timer's record (`[0x96a85c]` count, `[0x96a864]` step, `[0x96a860]`
# flags: bit 0 running, bit 1 shown). NO DISPLAY is built (the owner of the
# display decides when it shows). The level start (DECODED, 0x42c9e6..0x42c9f5,
# ebx = 0 from 0x42c8f2) calls `FUN_004a5d20(0, 0)` — count 0, step 0, flags 3
# — and at once `FUN_004a5eb0` (flags &= ~1) and `FUN_004a5ee0` (flags &= ~2),
# so every level starts with the record zeroed and UNARMED, and
# HAS_TIMER_REACHED_ZERO (`FUN_004a5ec0`: flags & 1 and count == 0) answers 0
# until a script's SET_TIMER_GOING arms it.
var script_timer := {"count": 0, "step": 0, "flags": 0}
var level_triggers_seen := {"won": 0, "lost": 0}


func trigger_level(won: bool) -> void:
	level_triggers_seen["won" if won else "lost"] += 1
	if level_trigger.is_valid():
		level_trigger.call(won)


# FORCE_TOOLTIP x y kind duration (1195, handler 0x00490c40) — DECODED (WP06-11).
# Four evaluated operands: x and y are the low and high byte of a cell word
# (the two bytes stored to [esp+0x10] and [esp+0x11]), kind 0 -> mode 1 and 1 -> mode 2
# (0x490cd8..0x490cf0; any other value passes through as the mode), and the
# call is `FUN_0044d7f0(mode, word, duration)`: the tooltip bar's mode 6, held
# for `duration` drawn frames and anchored to the thing — mode 1 the first stone
# head (thing 5/9) on that cell, mode 2 the building on it, named by
# `FUN_004f0f90` (the same channel as the flyby's TOOLTIP event, flyby.md §6.2).
# A cell with no head / no building shows nothing. No shipped script uses it.
const CMD_FORCE_TOOLTIP := 1195
var force_tooltip: Callable = Callable()   # (mode, word, frames) -> void


func force_tooltip_cmd(args: Array) -> int:
	if args.size() < 4:
		return 0
	var kind := _arg_value(args, 2)
	var mode := 1 if kind == 0 else (2 if kind == 1 else kind)
	var x := (_arg_value(args, 0) & 0xfe) + 2 * cell_shift.x
	var y := (_arg_value(args, 1) & 0xfe) + 2 * cell_shift.y
	var word := (x & 0xff) | ((y & 0xff) << 8)
	if force_tooltip.is_valid():
		force_tooltip.call(mode, word, _arg_value(args, 3))
	return mode


# SET_SPECIAL_NO_BLDG_PANEL ON|OFF (1188, handler 0x0048e13d) — DECODED
# (WP06-12). ON (1022) calls `0x0049a130`, `or [player(L)+0x93d], 0x200000`, OFF
# (1023) `0x0049a160`, the AND; any other word does nothing. L is the LOCAL
# player `[0x89c6f0]`, not the script's own. The bit's one reader `0x0049a190`
# gates the Buildings tab (SidePanel.build_tab_allowed). No shipped script uses it.
const CMD_SET_SPECIAL_NO_BLDG_PANEL := 1188
var no_bldg_panel := false
var no_bldg_panel_changed: Callable = Callable()   # (on: bool) -> void


func set_special_no_bldg_panel(args: Array) -> void:
	if args.is_empty():
		return
	var w := int(args[0].get("raw", args[0].get("value", 0)))
	if w == T_ON:
		no_bldg_panel = true
	elif w == T_OFF:
		no_bldg_panel = false
	else:
		return
	if no_bldg_panel_changed.is_valid():
		no_bldg_panel_changed.call(no_bldg_panel)


# FUN_004f2160: the cell is the byte-coordinate (x, y) -> ((v & 0xfe) >> 1).
func remove_head_at_pos(args: Array) -> int:
	if args.size() < 2 or not remove_head.is_valid():
		return 0
	var c := Vector2i(
		PopWorld.wrapc(((_arg_value(args, 0) & 0xfe) >> 1) + cell_shift.x),
		PopWorld.wrapc(((_arg_value(args, 1) & 0xfe) >> 1) + cell_shift.y))
	return int(remove_head.call(c))


# FUN_004f1ed0 over the (2r+1)^2 cells round (x, y).
func delete_smoke_stuff(args: Array) -> int:
	if args.size() < 3 or not delete_smoke.is_valid():
		return 0
	return int(delete_smoke.call(_area_cells(args), SMOKE_STUFF))


func timer_set_going(seconds: int) -> void:
	script_timer = {"count": seconds * TIMER_TPS, "step": 1, "flags": 3}


func timer_remove() -> void:
	script_timer = {"count": 0, "step": 0, "flags": 0}


func timer_reached_zero() -> bool:
	return (int(script_timer["flags"]) & 1) != 0 and int(script_timer["count"]) == 0


# FUN_004a5d40: once a game turn after the AI update.
func timer_turn() -> void:
	if (int(script_timer["flags"]) & 1) != 0 and int(script_timer["count"]) > 0:
		script_timer["count"] = maxi(int(script_timer["count"]) - int(script_timer["step"]), 0)


# token -> times `command` reached its default arm (see docs/ai-audit.md).
var unhandled_cmds: Dictionary = {}


func command(player: int, token: int, name: String, args: Array) -> int:
	commands_seen += 1
	if token >= FLYBY_FIRST and token <= FLYBY_LAST and flyby_command.is_valid():
		command_counts[token] = int(command_counts.get(token, 0)) + 1
		var fvals: Array = []
		for a in args:
			fvals.append(int(a.get("value", a.get("raw", 0))))
		flyby_command.call(player, token, fvals)
		if log_commands:
			print("AI_DO p=%d %s -> flyby" % [player, name])
		return 0
	if MESSAGE_TOKENS.has(token) and message_command.is_valid():
		command_counts[token] = int(command_counts.get(token, 0)) + 1
		var mv := int(message_command.call(player, token, args))
		if log_commands:
			print("AI_DO p=%d %s -> msg %d" % [player, name, mv])
		return mv
	command_counts[token] = int(command_counts.get(token, 0)) + 1
	# THE HONEST SIZE OF THE INT_CP_FREE_ENTRIES GAP. Thirteen of the FIFTEEN
	# task-allocating commands have no executor here, so they take no slot and
	# the symbol reads high. Counting them turns "a lower bound" into a number a
	# census can print and a test can assert. Counted BEFORE the dispatch below,
	# because a command that would have allocated does so before it does
	# anything else.
	if TASK_TYPE_FOR_COMMAND.has(token) and token != CMD_PUT_PERSON_IN_DT \
			and token != CMD_ATTACK and token != CMD_BUILD_DRUM_TOWER \
			and token != CMD_BUILD_AT and token != CMD_TRAIN_PEOPLE_NOW \
			and token != CMD_MARKER_ENTRIES and token != CMD_PREACH_AT_MARKER \
			and token != CMD_DEFEND_SHAMEN and token != CMD_SEND_ALL_PEOPLE_TO_MARKER \
			and token != CMD_SPELL_ATTACK and token != CMD_GUARD_AT_MARKER \
			and token != CMD_GUARD_BETWEEN_MARKERS and token != CMD_PRAY_AT_HEAD:
		unmodelled_task_allocs[token] = \
			int(unmodelled_task_allocs.get(token, 0)) + 1
	var answered := true
	var n := 0
	match token:
		CMD_COUNT_PEOPLE_IN_MARKER:
			n = count_people_in_marker(args)
		CMD_GET_HEIGHT_AT_POS:
			n = height_at_pos(args)
		CMD_GET_HEAD_TRIGGER_COUNT:
			n = head_trigger_count(args)
		CMD_PRAY_AT_HEAD:
			_last_guard_outcome = pray_at_head(player, _arg_value(args, 0),
				_arg_value(args, 1))
			if log_commands:
				print("AI_PRAY p=%d count=%d marker=%d -> %s" % [player,
					_arg_value(args, 0), _arg_value(args, 1), _last_guard_outcome])
			answered = false
		CMD_GET_SPELLS_CAST:
			n = spells_cast_query(args)
		CMD_GET_NUM_ONE_OFF_SPELLS:
			n = num_one_off_spells(args)
		CMD_I_HAVE_ONE_SHOT:
			n = i_have_one_shot(player, args)
		CMD_SET_REINCARNATION:
			set_reincarnation(player, args)
			answered = false
		CMD_VEHICLE_PATROL:
			_last_guard_outcome = AIVehicleTasks.patrol_cmd(self, player, args)
			if log_commands:
				print("AI_VPATROL_CMD p=%d %s -> %s" % [player,
					str(args.map(func(x): return x.get("value", x.get("raw", "?")))),
					_last_guard_outcome])
			answered = false
		CMD_SET_NO_BLUE_REINC:
			_reinc_set_off(0)
			answered = false
		CMD_SET_BASE_MARKER:
			base_marker[player] = _arg_value(args, 0) & 0xff
			answered = false
		CMD_SET_BASE_RADIUS:
			base_radius[player] = _arg_value(args, 0) & 0xff
			answered = false
		CMD_RESET_BASE_MARKER:
			base_marker.erase(player)
			answered = false
		CMD_IS_PRISON_ON_LEVEL:
			n = 1 if buildings != null and buildings.prison_exists() else 0
		CMD_IS_PLAYER_IN_WORLD_VIEW:
			n = 1 if in_world_view.is_valid() and bool(in_world_view.call()) else 0
		CMD_DESELECT_ALL_BLUE_PEOPLE:
			if deselect_blue.is_valid():
				deselect_blue.call()
			answered = false
		CMD_CLEAR_SHAMAN_LEFT_CLICK:
			blue_flags &= ~0x800        # 0x0048d8d6, dispatcher case 0x77
			answered = false
		CMD_CLEAR_SHAMAN_RIGHT_CLICK:
			blue_flags &= ~0x1000       # 0x0048d8f3, dispatcher case 0x78
			answered = false
		CMD_COUNT_BLUE_SHAPES:
			n = count_blue_shapes()
		CMD_COUNT_BLUE_IN_HOUSES:
			n = count_blue_in_houses()
		CMD_COUNT_BLUE_WITH_BUILD_COMMAND:
			n = _building_order_count(0)
		CMD_NAV_CHECK:
			n = nav_check(player, args)
		CMD_PARTIAL_BUILDING_COUNT:
			# Not a query: it returns nothing and the VM stores nothing.
			_partial_next[player] = true
			answered = false
		CMD_BUILD_DRUM_TOWER:
			_last_build_outcome = build_at_cmd(player, args, 4)
			answered = false
		CMD_BUILD_AT:
			_last_build_outcome = build_at_cmd(player, args, -1)
			answered = false
		CMD_TRAIN_PEOPLE_NOW:
			_last_build_outcome = train_people_now(player, args)
			answered = false
		CMD_EXTRA_WOOD_COLLECTION, CMD_SET_WOOD_COLLECTION_RADII:
			set_wood_collection(player, token, args)
			answered = false
		CMD_SET_DEFENCE_RADIUS:
			# 0x0048e248: `player+0x5be = EvalField(op0)`, the territory
			# disc radius DEFEND_BASE watches. Stores nothing in the script.
			if args.size() > 0:
				defence_radius[player] = int(args[0].get("value", TERRITORY_DEFAULT))
			answered = false
		CMD_PUT_PERSON_IN_DT:
			# Not a query either — 0x004925e0 stores nothing to UserVars, and
			# 1097 is correctly absent from AIScript.QUERY_DEST. It allocates a
			# task; the log keeps its operands and adds the outcome.
			_last_dt_outcome = put_person_in_dt(player, args)
			answered = false
		CMD_SET_MARKER_ENTRY:
			set_marker_entry_cmd(player, args)
			answered = false
		CMD_STATE_SPELL_DEFENCE:
			set_spell_defence(player, args)
			if log_commands:
				print("AI_SPELL_DEFENCE p=%d on=%s centre=%s" % [player,
					str(spell_defence.has(player)),
					str(spell_defence.get(player, {}).get("centre", "-"))])
			answered = false
		CMD_MARKER_ENTRIES:
			var ids := _marker_entry_ids(args)
			if not ids.is_empty():
				_last_guard_outcome = start_guard(player,
					marker_entries_payload(player, ids))
			# `and dword [esi+0x596], ~0x800` at 0x004904bb: the one-shot
			# ONLY_STAND_AT_MARKERS flag is spent whether or not a job began.
			_only_stand.erase(player)
			answered = false
		CMD_GUARD_AT_MARKER, CMD_GUARD_BETWEEN_MARKERS:
			_last_guard_outcome = guard_at_markers(player, args,
				token == CMD_GUARD_BETWEEN_MARKERS)
			if log_commands:
				print("AI_GUARD_CMD p=%d %s %s -> %s" % [player, name,
					str(args.map(func(x): return x.get("value", x.get("raw", "?")))),
					_last_guard_outcome])
			answered = false
		CMD_PREACH_AT_MARKER:
			_last_guard_outcome = preach_at_marker(player,
				int(args[0].get("value", -1)) if args.size() > 0 else -1)
			answered = false
		CMD_DEFEND_SHAMEN:
			_last_guard_outcome = defend_shamen(player,
				int(args[0].get("value", 0)) if args.size() > 0 else 0)
			answered = false
		CMD_SEND_SHAMEN_DEFENDERS_HOME:
			send_shamen_defenders_home(player)
			answered = false
		CMD_SEND_ALL_PEOPLE_TO_MARKER:
			_last_guard_outcome = send_all_to_marker(player,
				int(args[0].get("value", -1)) if args.size() > 0 else -1)
			answered = false
		CMD_SPELL_ATTACK:
			var sa_spell := _spell_operand(args[0]) if args.size() > 0 else 0
			var sa_m := int(args[1].get("value", -1)) if args.size() > 1 else -1
			_last_guard_outcome = spell_attack(player, sa_spell, sa_m,
				int(args[2].get("value", -1)) if args.size() > 2 else -1)
			if log_commands:
				print("AI_SPELL_ATTACK p=%d spell=%d marker=%d %s -> %s" % [player,
					sa_spell, sa_m, str(_marker_cell(sa_m)), _last_guard_outcome])
			answered = false
		CMD_SET_SPELL_ENTRY:
			set_spell_entry(player, args)
			answered = false
		CMD_TRIGGER_LEVEL_LOST, CMD_TRIGGER_LEVEL_WON:
			trigger_level(token == CMD_TRIGGER_LEVEL_WON)
			answered = false
		CMD_REMOVE_HEAD_AT_POS:
			remove_head_at_pos(args)
			answered = false
		CMD_FORCE_TOOLTIP:
			force_tooltip_cmd(args)
			answered = false
		CMD_SET_SPECIAL_NO_BLDG_PANEL:
			set_special_no_bldg_panel(args)
			answered = false
		CMD_DELETE_SMOKE_STUFF:
			delete_smoke_stuff(args)
			answered = false
		CMD_SET_TIMER_GOING:
			timer_set_going(_arg_value(args, 0))
			answered = false
		CMD_REMOVE_TIMER:
			timer_remove()
			answered = false
		CMD_HAS_TIMER_REACHED_ZERO:
			n = 1 if timer_reached_zero() else 0
		1115:
			# GIVE_ONE_SHOT spell tribe (0x490150 -> 0x4c2cd0(spell, tribe, 1)):
			# +1 one-off charge, capped at the spell's charge max.
			if args.size() >= 2 and charges_mod != null:
				charges_mod.add_charge(_tribe_of(args[1]), _spell_operand(args[0]))
			answered = false
		1151:
			# TRIGGER_THING marker (0x48d983 -> 0x4fbf40): the first trigger on
			# the marker's cell gets an EXTERNAL FIRE.
			var tc := _marker_cell(_arg_value(args, 0))
			if tc.x >= 0 and trigger_fire.is_valid():
				trigger_fire.call(tc)
			answered = false
		1138:
			# GIVE_MANA_TO_PLAYER tribe n (0x4919e0 -> 0x41a4f0): player+0x955 += n,
			# the delta accumulator — lands on the next mana tick.
			if args.size() >= 2 and mana_give.is_valid():
				mana_give.call(_tribe_of(args[0]), _arg_value(args, 1))
			answered = false
		1073:
			# CONVERT_AT_MARKER m (0x4f44b0): +0x596 |= 0x40, +0x5a6 = the marker.
			var cm := _marker_cell(_arg_value(args, 0))
			if cm.x >= 0:
				convert_marker[player] = cm
			answered = false
		1094:
			build_side[player] = _arg_value(args, 0)       # +0x5b2 = v
			answered = false
		1216:
			kill_team_in_area(args)
			answered = false
		1190:
			fix_wild_in_area(args)
			answered = false
		1197:
			marvellous[player] = true                      # +0x941 |= 2
			answered = false
		1198:
			# CALL_TO_ARMS (0x48e2a3 -> 0x40bce0): the drum-tower alarm 0x40bd20 on
			# every building of the tribe: sim/DrumAlarm.gd (combat.md 22.12).
			call_to_arms_asked += 1
			if sound_alarm.is_valid():
				sound_alarm.call(player)
			answered = false
		1132:
			move_shaman_to_marker(args)
			answered = false
		1140:
			_set_game_flag(args, 4, true)                  # SET_AUTO_BUILD: ON clears 4
			answered = false
		1159:
			_set_game_flag(args, 8, true)                  # SET_AUTO_HOUSE: ON clears 8
			answered = false
		1204:
			_set_game_flag(args, 0x40, true)               # TURN_PUSH: ON clears 0x40
			answered = false
		1161:
			_set_game_flag(args, 0x10, false)              # DONT_HOUSE_SPECIALISTS: ON sets 0x10
			answered = false
		CMD_COUNT_GUARD_FIRES:
			n = count_guard_fires(args)
		1109:
			main_dt_delay[player] = true             # DELAY_MAIN_DRUM_TOWER: +0x596 |= 0x400
			answered = false
		1110:
			main_dt_delay.erase(player)              # BUILD_MAIN_DRUM_TOWER: &= ~0x400
			answered = false
		1069:
			# SET_DRUM_TOWER_POS x y (0x4f5280): +0x596 |= 0x20, +0x5a4 = (x, y) bytes.
			if args.size() >= 2:
				dt_pos[player] = Vector2i(
					PopWorld.wrapc(((_arg_value(args, 0) & 0xfe) >> 1) + cell_shift.x),
					PopWorld.wrapc(((_arg_value(args, 1) & 0xfe) >> 1) + cell_shift.y))
			answered = false
		1123, 1124, 1125, 1126, 1127, 1128:
			set_target_flag(player, token)
			answered = false
		CMD_TARGET_PLAYER_DT_AND_S:
			target_tribe[player] = _tribe_of(args[0]) if args.size() > 0 else 0
			answered = false
		CMD_ONLY_STAND_AT_MARKERS:
			_only_stand[player] = true          # `or [edi+0x596], 0x800`
			answered = false
		CMD_GIVE_PLAYER_SPELL, CMD_REMOVE_PLAYER_THING:
			_last_guard_outcome = give_or_remove_thing(player, args,
				token == CMD_GIVE_PLAYER_SPELL)
			answered = false
		CMD_FLASH_BUTTON:
			flash_button_cmd(args)
			answered = false
		CMD_GIVE_UP_AND_SULK:
			give_up_and_sulk(player, args)
			answered = false
		CMD_CLEAR_STANDING_PEOPLE:
			clear_standing_people(player)
		CMD_CLEAR_GUARDING_FROM:
			var cg_ids: Array = []
			for k in range(mini(4, args.size())):
				cg_ids.append(_arg_value(args, k))
			clear_guarding_from(player, cg_ids)
			answered = false
		CMD_IS_BUILDING_NEAR:
			n = is_building_near(args)
		CMD_IS_SHAMAN_IN_AREA:
			n = is_shaman_in_area(args)
		CMD_IS_SHAMAN_AVAILABLE_FOR_ATTACK:
			n = is_shaman_available_for_attack(args)
		CMD_GET_NUM_PEOPLE_CONVERTED:
			n = int(converted_by.get(_tribe_of(args[0]), 0)) if args.size() > 0 else 0
		CMD_GET_NUM_PEOPLE_BEING_PREACHED:
			n = count_being_preached(args)
		CMD_COUNT_ANGELS:
			n = count_angels(args)
		CMD_HAS_BLUE_KILLED_A_GHOST:
			n = blue_flags & 0x200
		1145:
			n = (blue_flags >> 10) & 1
		1149:
			n = (blue_flags >> 11) & 1
		1150:
			n = (blue_flags >> 12) & 1
		1157:
			n = (blue_flags >> 13) & 1
		CMD_CHECK_IF_PERSON_PREACHED_TO:
			n = (blue_flags >> 31) & 1
		CMD_SET_BUCKET_USAGE:
			# `0x0048ddae`: the raw operand word is compared against the ON and
			# OFF tokens, and anything else leaves the bit alone.
			var w := int(args[0].get("raw", 0)) if args.size() > 0 else 0
			if w == T_ON:
				set_bucket_usage(player, true)
			elif w == T_OFF:
				set_bucket_usage(player, false)
			answered = false
		CMD_SET_BUCKET_COUNT_FOR_SPELL:
			set_bucket_count(player, _arg_value(args, 0), _arg_value(args, 1))
			answered = false
		CMD_ATTACK:
			# Likewise: 0x0048fc50 stores nothing, and 1059 is absent from
			# QUERY_DEST. It allocates the type-0x14 task.
			_last_attack_outcome = attack(player, args)
			var kind := _last_attack_outcome.split("@")[0].split("/")[0]
			if kind.begins_with("task"):
				kind = "task"
			attack_outcomes[kind] = int(attack_outcomes.get(kind, 0)) + 1
			answered = false
		_:
			# No arm above: the command is accepted and does nothing here
			# (docs/ai-audit.md). Counted so a soak can say WHICH, because an
			# ignored command and an executed one print the same AI_DO line.
			# STATE_* toggles and SET_ATTACK_VARIABLE act in AIScript before
			# this call, so they land here too; the audit tool separates them.
			unhandled_cmds[token] = int(unhandled_cmds.get(token, 0)) + 1
			answered = false
	if answered:
		if log_commands:
			print("AI_DO p=%d %s -> %d" % [player, name, n])
		return n
	if log_commands:
		var vals := PackedStringArray()
		for a in args:
			vals.append(str(a.get("value", a.get("raw", 0))))
		var tail := ""
		if token == CMD_PUT_PERSON_IN_DT:
			tail = " -> " + _last_dt_outcome
		elif token == CMD_ATTACK:
			tail = " -> " + _last_attack_outcome
		print("AI_DO p=%d %s(%s)%s" % [player, name, ", ".join(vals), tail])
	return 0


# The command log, most-used first — the input to deciding what to implement.
func summary(limit := 8) -> String:
	var rows: Array = []
	for token in command_counts:
		rows.append([int(command_counts[token]), int(token)])
	rows.sort_custom(func(a, b): return a[0] > b[0])
	var out := PackedStringArray()
	for i in range(mini(limit, rows.size())):
		var AIScript = load("res://sim/AIScript.gd")
		out.append("%s x%d" % [AIScript.command_name(rows[i][1]), rows[i][0]])
	return ", ".join(out)
