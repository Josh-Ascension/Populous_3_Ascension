extends RefCounted
#
# THE 3D DEATH CLIPS (OURS; render/vfx/DeathClips.gd, tools/blender/new_unit_clips.sh
# DEATHCLIPS, Settings.death_clips, docs/ascension/units.md "Death clips").
# run_tests.gd's test_death_clips hands itself in as `t`.
#
# Held: every clip is baked for every unit with a body to fall, as a one-shot that
# starts standing and ends lying ON the ground; every pool the picker can name
# resolves on every unit; the cause mapping reads only fields the sim keeps; the
# "random" pick is a pure function of the person's id (and never the sim's RNG);
# the corpse reaches the renderer with the picked clip, and Faithful is unchanged.

const Person = preload("res://sim/Person.gd")
const Souls = preload("res://sim/Souls.gd")
const PopWorld = preload("res://sim/World.gd")
const DeathClips = preload("res://render/vfx/DeathClips.gd")
const SpiritVfx = preload("res://render/vfx/SpiritVfx.gd")
const UnitModels = preload("res://render/UnitModels.gd")
const UnitSprite = preload("res://render/UnitSprite.gd")
const UnitAnimation = preload("res://render/UnitAnimation.gd")
const People = preload("res://sim/People.gd")
const PersonSpells = preload("res://sim/PersonSpells.gd")
const Settings = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")

const CLIPS := ["die_back_thrown", "die_back_stagger", "die_knees_side", "die_twist_face",
	"die_crumple", "die_lightning", "die_fire", "die_melee", "die_blast", "die_swarm"]
const UNITS := ["brave", "warrior", "firewarrior", "preacher", "spy"]


func run(t) -> void:
	print("\n[death clips]")
	_pools(t)
	_cause(t)
	_pick(t)
	_baked(t)
	_corpse(t)
	_look(t)


func _all_clips() -> Dictionary:
	var d := {}
	for c in CLIPS:
		d[c] = true
	d["death"] = true
	return d


func _pools(t) -> void:
	var names := {}
	for c in DeathClips.GENERIC:
		names[c] = true
	for k in DeathClips.BY_CAUSE:
		for c in DeathClips.BY_CAUSE[k]:
			names[c] = true
	var all := _all_clips()
	for c in names:
		t.check(all.has(c), "pool clip %s is a baked clip name" % c)
	for c in CLIPS:
		t.check(names.has(c), "%s is reachable from some pool" % c)
	t.check(DeathClips.GENERIC.has("death"), "the older forward fall stays in the generic pool")
	t.eq(DeathClips.GENERIC.size(), 6, "the generic pool is the five new falls and the old one")
	t.eq(DeathClips.pool_for("zapped"), ["die_lightning"], "lightning: its clip")
	t.eq(DeathClips.pool_for("burned"), ["die_fire"], "fire: its clip")
	t.eq(DeathClips.pool_for("blast"), ["die_blast"], "Blast: its clip")
	t.eq(DeathClips.pool_for("swarm"), ["die_swarm"], "the swarm: its clip")
	t.check(DeathClips.pool_for("hit").has("die_melee"), "a fight death can take the head blow")
	t.eq(DeathClips.pool_for(""), DeathClips.GENERIC, "no known cause: the generic pool")
	t.eq(DeathClips.pool_for("nonsense"), DeathClips.GENERIC, "...so does an unknown one")


# The cause comes from People.death_cause and the state he left for DEATH.
func _cause(t) -> void:
	var st := Person.STATE_STUNNED
	t.eq(DeathClips.cause_of({}), "", "no cause recorded: generic")
	t.eq(DeathClips.cause_of({"death_cause": "zapped", "prev_state": Person.STATE_ZAPPED}), "zapped", "zapped")
	t.eq(DeathClips.cause_of({"death_cause": "burned", "prev_state": Person.STATE_AREA_DEATH}), "burned", "burned")
	t.eq(DeathClips.cause_of({"death_cause": "hit", "prev_state": 0}), "hit", "hit")
	t.eq(DeathClips.cause_of({"death_cause": "health", "prev_state": st, "stun_flight": true}), "blast",
		"stunned and thrown (Shockwave's stun_flight): Blast")
	t.eq(DeathClips.cause_of({"death_cause": "hit", "prev_state": st, "stun_flight": true}), "blast",
		"...whoever is credited with the kill")
	t.eq(DeathClips.cause_of({"death_cause": "hit", "prev_state": st}), "swarm",
		"stunned and not thrown (the swarm's sting): the swarm")
	for c in ["lost", "swamped", "state", "taken", "health"]:
		t.eq(DeathClips.cause_of({"death_cause": c, "prev_state": 0}), "", "%s: generic" % c)
	t.eq(DeathClips.cause_of({"death_cause": "drowned", "prev_state": st}), "", "drowning has no body clip here")
	# through the real sim: how each real death leaves the dictionary the picker reads
	var ppl = People.new()
	var made := {}
	var b1: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 70, 70)       # the swarm's sting
	var sw = PersonSpells.new()
	for i in range(14):                                                    # a brave has ~1100 health, a sting is 100
		sw._sting({"owner": 0}, b1, ppl)
	made["swarm"] = b1
	var b2: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 72, 70)       # struck by lightning
	ppl.set_state(b2, Person.STATE_ZAPPED)
	made["zapped"] = b2
	var b3: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 74, 70)       # Blast: stunned, thrown, hurt
	ppl.set_state(b3, Person.STATE_STUNNED)
	b3["stun_flight"] = true
	ppl.damage(b3, 5000, 0)
	made["blast"] = b3
	var b4: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 76, 70)       # a fight
	ppl.damage(b4, 5000, 0)
	made["hit"] = b4
	var b5: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 78, 70)       # burning
	ppl.enter_area_death(b5)
	b5["health"] = 0
	made["burned"] = b5
	var died := {}
	var sim_w := PopWorld.new()
	for i in range(sim_w.alt.size()):
		sim_w.alt[i] = 200
	for turn in range(80):
		for ev in ppl.turn(sim_w):
			if String(ev["kind"]) == "death":
				for k in made:
					if made[k] == ev["person"]:
						died[k] = DeathClips.cause_of(ev["person"])
	for k in made:
		t.eq(died.get(k, "(no death)"), k, "a real %s death reaches the picker as \"%s\"" % [k, k])
	# a real People._die sets the key the picker reads, and the state values are the sim's
	var src := FileAccess.get_file_as_string("res://sim/People.gd")
	t.check(src.contains("p[\"death_cause\"] = death_cause(p, killer)"), "People._die records death_cause before the event")
	var pv := FileAccess.get_file_as_string("res://sim/Shockwave.gd")
	t.check(pv.contains("p[\"stun_flight\"] = true"), "Shockwave marks a thrown, stunned man (stun_flight)")
	# draw only: the picker writes nothing
	var code := FileAccess.get_file_as_string("res://render/vfx/DeathClips.gd")
	t.check(not code.contains("randi(") and not code.contains("randf(") and not code.contains("RandomNumber")
		and not code.contains(".rand(") and not code.contains("seed"), "DeathClips never touches an RNG")
	t.check(not code.contains("p[\""), "DeathClips never writes a person key")


func _pick(t) -> void:
	var clips := _all_clips()
	# a pure function of (cause, id, clips)
	var a := []
	var b := []
	for id in range(400):
		a.append(DeathClips.pick("", id, clips))
	for id in range(400):
		b.append(DeathClips.pick("", id, clips))
	t.eq(a, b, "the same id always picks the same clip")
	var seen := {}
	for c in a:
		seen[c] = int(seen.get(c, 0)) + 1
	t.eq(seen.size(), DeathClips.GENERIC.size(), "400 ids reach every generic clip")
	for c in seen:
		t.check(int(seen[c]) > 40 and int(seen[c]) < 100, "%s: %d of 400 (an even spread)" % [c, int(seen[c])])
	# consecutive spawns do not walk the pool in order
	var in_step := 0
	for id in range(60):
		var i0: int = DeathClips.GENERIC.find(DeathClips.pick("", id, clips))
		var i1: int = DeathClips.GENERIC.find(DeathClips.pick("", id + 1, clips))
		if i1 == (i0 + 1) % DeathClips.GENERIC.size():
			in_step += 1
	t.check(in_step < 25, "consecutive ids do not cycle the pool (%d of 60 in step)" % in_step)
	t.eq(DeathClips.pick("zapped", 7, clips), "die_lightning", "lightning always plays the lightning clip")
	t.eq(DeathClips.pick("swarm", 123, clips), "die_swarm", "the swarm always plays its clip")
	var hit := {}
	for id in range(200):
		hit[DeathClips.pick("hit", id, clips)] = true
	t.check(hit.size() >= 3 and hit.has("die_melee"), "a fight death varies: %s" % str(hit.keys()))
	# a unit without the cause's clip falls back to the generic pool, then to the table's own
	var only_old := {"death": true}
	t.eq(DeathClips.pick("zapped", 9, only_old), "death", "a unit with no lightning clip plays a generic fall")
	t.eq(DeathClips.pick("", 9, {}), "", "a unit with no death clips at all: \"\" (the table's own clip plays)")
	t.eq(DeathClips.id_of({"thing": 41}), 41, "the id is the sim's spawn serial")
	t.eq(DeathClips.id_of({}), -1, "...absent: -1")


# Every unit's bake: present, one-shot, 12 rows, standing at the start and lying
# on the ground at the end (the lowest vertex of the first and last row).
func _baked(t) -> void:
	for u in UNITS:
		var path := "res://ascension_data/units/%s.json" % u
		var d: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
		t.check(not d.is_empty(), "%s: the unit json loads" % u)
		if d.is_empty():
			continue
		var clips: Dictionary = d["clips"]
		var w := int(d["vat_width"])
		var h := int(d["vat_height"])
		var f := FileAccess.open("res://ascension_data/units/%s_vat.bin" % u, FileAccess.READ)
		t.check(clips.has("death"), "%s keeps the older death clip" % u)
		var names := CLIPS.duplicate()
		for c in names:
			t.check(clips.has(c), "%s has %s" % [u, c])
			if not clips.has(c):
				continue
			var e: Dictionary = clips[c]
			t.check(not bool(e["loop"]) and int(e["frames"]) == 12, "%s %s: a 12-row one-shot" % [u, c])
			t.check(int(e["row"]) + int(e["frames"]) <= h, "%s %s: its rows are inside the VAT" % [u, c])
			t.check(String(e["src"]).contains("@"), "%s %s: a sub-range of the take (%s)" % [u, c, String(e["src"])])
			if f == null:
				continue
			var lo0 := _row_min_y(f, w, int(e["row"]))
			var lo1 := _row_min_y(f, w, int(e["row"]) + int(e["frames"]) - 1)
			t.check(absf(lo0) < 0.07, "%s %s: standing on the ground at the start (lowest y %.3f)" % [u, c, lo0])
			t.check(absf(lo1) < 0.07, "%s %s: lying on the ground at the end (lowest y %.3f)" % [u, c, lo1])
		# earlier clips are where they were: the deaths come after everything but the signature
		# moves (docs/ascension/units.md), which were appended after the deaths in their turn
		var signature := ["fire_blast", "book_out", "sermon_read", "sermon_one", "sermon_two", "sword_thrust"]
		var last_old := 0
		var deaths_end := 0
		for c in CLIPS:
			if clips.has(c):
				deaths_end = maxi(deaths_end, int(clips[c]["row"]) + int(clips[c]["frames"]))
		for k in clips:
			if k in signature:
				t.check(int(clips[k]["row"]) >= deaths_end, "%s: %s sits after the deaths" % [u, k])
			elif not CLIPS.has(k):
				last_old = maxi(last_old, int(clips[k]["row"]) + int(clips[k]["frames"]))
		var first_new := 1 << 30
		for c in CLIPS:
			if clips.has(c):
				first_new = mini(first_new, int(clips[c]["row"]))
		t.eq(first_new, last_old, "%s: the death clips are appended after every earlier row" % u)


# y (Godot up) of the lowest vertex in one VAT position row (RGBA half floats).
func _row_min_y(f: FileAccess, w: int, row: int) -> float:
	f.seek(row * w * 8)
	var bytes := f.get_buffer(w * 8)
	var lo := 1e9
	for i in range(w):
		var y := _half(bytes.decode_u16(i * 8 + 2))
		lo = minf(lo, y)
	return lo


static func _half(h: int) -> float:
	var s := -1.0 if (h & 0x8000) != 0 else 1.0
	var e := (h >> 10) & 0x1f
	var m := h & 0x3ff
	if e == 0:
		return s * pow(2.0, -14.0) * (float(m) / 1024.0)
	if e == 31:
		return s * 65504.0
	return s * pow(2.0, float(e) - 15.0) * (1.0 + float(m) / 1024.0)


# Through the brave's real renderer: a varied death hands the body its picked
# clip (and the renderer plays THAT clip's last row), a "single" death the table's.
func _corpse(t) -> void:
	var um = UnitModels.new()
	if not um.load_unit("brave"):
		um.free()
		return
	var anim = UnitAnimation.new()
	anim.load_animations()
	for case in [["zapped", "die_lightning"], ["swarm", "die_swarm"], ["burned", "die_fire"], ["", ""]]:
		var so := Souls.new()
		var fx: Node3D = SpiritVfx.new()
		fx.mode = "spirit"
		fx.varied = true
		var prev: int = int({"zapped": Person.STATE_ZAPPED, "swarm": Person.STATE_STUNNED,
			"burned": Person.STATE_AREA_DEATH, "": 0}[case[0]])
		var p := {"subtype": Person.M_PERSON_BRAVE, "kind": "brave", "owner": 1, "thing": 77,
			"gx": 20, "gy": 21, "fx": 20.0, "fy": 21.0, "drawn": 0, "prev_state": prev,
			"death_cause": {"zapped": "zapped", "swarm": "hit", "burned": "burned", "": "health"}[case[0]]}
		var s: Dictionary = so.on_death(p, false)
		var n = _sprite(anim)
		s["node"] = n
		t.check(fx.adopt(s, p, [um], false), "%s: adopted" % case[0])
		var pick := String(s["asc"]["pick"])
		if case[1] != "":
			t.eq(pick, case[1], "%s death picks %s" % [case[0], case[1]])
		else:
			t.check(DeathClips.GENERIC.has(pick), "an unexplained death picks a generic fall (%s)" % pick)
		var w := PopWorld.new()
		for i in range(w.alt.size()):
			w.alt[i] = 200
		for turn in range(5):
			so.turn(Callable(), Callable())
		var feed: Array = fx.frame(so.list, w, 0.0, [um], [])
		t.eq(feed.size(), 1, "%s: the body is fed" % case[0])
		if feed.size() == 1:
			t.eq(String(feed[0].get("model_clip", "")), pick, "%s: the pseudo-unit names the clip" % case[0])
			um.update(feed, 0.0)
			var e: Dictionary = um.clips[pick]
			t.eq(int(um._buf[12]), int(e["row"]) + int(e["frames"]) - 1, "%s: the renderer holds %s's last row" % [case[0], pick])
		# the live key: "single" takes the clip off the body at once
		fx.varied = false
		feed = fx.frame(so.list, w, 0.0, [um], [])
		t.check(feed.size() == 1 and not feed[0].has("model_clip"), "%s: death_clips=single drops the pick live" % case[0])
		um.update(feed, 0.0)
		var d: Dictionary = um.clips["death"]
		t.eq(int(um._buf[12]), int(d["row"]) + int(d["frames"]) - 1, "...and the older death clip plays")
		um.forget(n)
		n.free()
		fx.free()
	um.free()
	# the forced clip (harness) wins over the pick
	var fx2: Node3D = SpiritVfx.new()
	t.eq(fx2.forced_clip, "", "no clip is forced by default")
	fx2.free()


func _sprite(anim) -> Node3D:
	var us = UnitSprite.new()
	us._anim = anim
	us.bank = 6
	us.height = 0.5
	return us


# The look key: Ascension varied, Faithful (and the faithful preset) the one fall,
# a row on the Effects page, parsed from --gfx, handed to SpiritVfx live.
func _look(t) -> void:
	var k := "death_clips"
	var s = Settings.new()
	t.eq(s.get(k), "varied", "death_clips: varied is the Ascension default")
	t.check(k in Settings.look_keys(), "death_clips is a look key")
	s.apply_preset("faithful")
	t.eq(s.get(k), "single", "the faithful preset plays the one fall")
	s.set_look("ascension")
	t.eq(s.get(k), "varied", "flipping back restores the Ascension value")
	var row: Dictionary = LookRows.row_for(k)
	t.check(not row.is_empty() and row["group"] == "Effects", "death_clips has a row on the Effects page")
	t.check(FileAccess.get_file_as_string("res://Settings.gd").contains('"death_clips": death_clips ='),
		"--gfx death_clips=... is parsed")
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains('spirit_vfx.varied = _summon_v("death_clips") != "single"'),
		"Main hands the live key to SpiritVfx")
	# Faithful keeps the original's sprites: the look "original" never adopts a body at all
	t.eq(Settings.LOOK_FAITHFUL.get("death_vfx", "?"), "original", "Faithful: the soul's own sprites fall (death_vfx original)")
	t.check(not SpiritVfx.uses("original"), "...so no clip is ever picked under Faithful")
