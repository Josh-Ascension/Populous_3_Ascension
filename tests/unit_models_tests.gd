extends RefCounted
#
# ASCENSION 3D PEOPLE (render/UnitModels.gd, docs/ascension/units.md):
#  (1) the look key exists, defaults right and is a Faithful look key with a
#      Models row;
#  (2) the state-to-clip table covers what it claims, names real clips, and
#      the renderer's lookup tables give clip_entry's answer for every bank;
#  (3) a 3D brave's pose follows the SAME counter the sprite steps - the
#      stepper pass (UnitSprite.draw_tick), driven in Main's per-frame order:
#      step_all -> _replace_walkers -> _unit_models_frame - so the model
#      changes pose on exactly the turn the sprite does, and holds when the
#      sprite holds;
#  (4) facing is the sim's heading in 3D (the drawn angle; the glide's step);
#  (5) switching off restores every sprite and leaves no nodes behind.

const UnitModels = preload("res://render/UnitModels.gd")
const UnitSprite = preload("res://render/UnitSprite.gd")
const UnitAnimation = preload("res://render/UnitAnimation.gd")
const TurnClock = preload("res://sim/TurnClock.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const SettingsScript = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")


func run(t) -> void:
	print("\n[ascension 3D people: unit_model]")
	# (1) the key.
	var s = SettingsScript.new()
	t.eq(s.unit_model, "meshy", "unit_model's own (Ascension) default is meshy")
	t.eq(SettingsScript.LOOK_FAITHFUL.get("unit_model", "?"), "original",
		"LOOK_FAITHFUL draws people as the original sprites")
	t.check("unit_model" in SettingsScript.look_keys(), "unit_model is a look key (the toggle flips it)")
	s.set_look("faithful")
	t.eq(s.unit_model, "original", "the Faithful look sets it to original")
	s.set_look("ascension")
	t.eq(s.unit_model, "meshy", "...and flipping back restores meshy")
	var row := {}
	for r in LookRows.ROWS:
		if String(r["key"]) == "unit_model":
			row = r
	t.eq(String(row.get("group", "")), "Models", "a LookRows row in the Models group")
	t.eq(Array(row.get("choices", [])), ["meshy", "original"], "...with both choices")
	var ssrc := FileAccess.get_file_as_string("res://Settings.gd")
	t.check(ssrc.contains("\"unit_model\": unit_model ="), "--gfx unit_model= is parsed")
	t.check(ssrc.contains("cfg.set_value(\"graphics\", \"unit_model\", unit_model)"), "...and persisted")

	if not FileAccess.file_exists(UnitModels.DIR + "brave.json") \
			or not FileAccess.file_exists("res://gamedata/animations.json"):
		t.skipped += 1
		print("  SKIP: no baked brave or no animations")
		return

	# (2) the table.
	var info: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.DIR + "brave.json"))
	var tbl: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.DIR + "brave_clips.json"))
	var anims: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/animations.json"))
	var clips: Dictionary = info["clips"]
	var bank_names: Dictionary = anims["bank_names"]
	var bad := []
	for b in tbl["banks"]:
		var e: Dictionary = tbl["banks"][b]
		if not clips.has(String(e["clip"])):
			bad.append("bank %s -> missing clip %s" % [b, e["clip"]])
		if not (String(e["anim"]) in Array(bank_names.get(str(b), []))):
			bad.append("bank %s is not %s" % [b, e["anim"]])
	for o in tbl["overrides"]:
		if not clips.has(String(o["clip"])):
			bad.append("override -> missing clip %s" % o["clip"])
	for b in tbl["sprite_fallback"]["banks"]:
		if tbl["banks"].has(str(b)):
			bad.append("bank %d is both mapped and a fallback" % b)
	t.eq(bad, [], "every mapped bank names its real anim and a baked clip")
	# The pilot's commonest states: stand, run, pray, work (chop / hammer), sit,
	# carry, plus drowning by state.
	for b in [6, 5, 8, 11, 18, 9]:
		t.check(tbl["banks"].has(str(b)), "bank %d (%s) has a clip" % [b, String(bank_names[str(b)][0])])
	t.eq(String(UnitModels.clip_entry(tbl, {"hammering": true}, 11).get("clip", "")), "hammer",
		"a builder's WORK bank plays the hammer")
	t.eq(String(UnitModels.clip_entry(tbl, {}, 11).get("clip", "")), "chop", "...anyone else's the chop")
	t.eq(String(UnitModels.clip_entry(tbl, {"state": 2}, 6).get("clip", "")), "drown",
		"a drowning man (STATE_SINK) thrashes (Meshy text-to-motion drown), whatever his bank")
	t.check(UnitModels.clip_entry(tbl, {}, 98).is_empty(), "an unmapped bank (the shaman's ELECTRIC) falls back to the sprite")
	# The Mixamo / Meshy-motion banks (docs/ascension/units.md "Mixamo and motion clips").
	var fight := {13: "punch", 14: "flinch", 15: "push", 16: "pushed", 17: "throw", 12: "jump", 25: "kick",
		48: "", 49: "", 50: "", 51: "paddle", 97: "electric", 38: "", 39: "", 89: "scratch", 8: "pray"}
	var fight_bad := []
	for b in fight:
		var ce: Dictionary = UnitModels.clip_entry(tbl, {}, int(b))
		if ce.is_empty() or not clips.has(String(ce.get("clip", ""))):
			fight_bad.append([b, "no baked clip"])
		elif String(fight[b]) != "" and String(ce["clip"]) != String(fight[b]):
			fight_bad.append([b, ce["clip"]])
	t.eq(fight_bad, [], "the brave's fight, cheer, paddle, electric, fall and scratch banks all play a baked clip")
	t.check(clips.has("spirit") and clips.has("look") and clips.has("idle3") and clips.has("idle7"),
		"the spirit, look-round and two idle variety clips are baked")
	t.eq(String(UnitModels.clip_entry(tbl, {"stand": {"sub": 7}}, 6).get("clip", "")), "look",
		"a standing person in the look-round beat (sub 7) plays the look clip")
	t.eq(String(UnitModels.clip_entry(tbl, {"stand": {"sub": 5}}, 6).get("clip", "")), "idle7",
		"...and in the plain stand (sub 5) the quiet idle, which faces the way he stands")
	# CAN'T GET THERE (Main._cgt_stand): JUMP frame 1 held is a man with both arms
	# up, so the model holds the cheer's top pose - standing, not off the ground -
	# on every unit the players own; a real jump keeps the jump clip.
	for un in ["brave", "warrior", "firewarrior", "preacher", "spy"]:
		var cum = UnitModels.new()
		if not cum.load_unit(un):
			cum.free()
			t.skipped += 1
			continue
		var csp = cum._lookup({"cgt_pose": true, "state": 33}, 12)
		t.eq(String((csp[6] as Dictionary).get("clip", "")), "cheer", "%s: cannot reach = the cheer's pose" % un)
		t.eq(String((cum._lookup({}, 12)[6] as Dictionary).get("clip", "")), "jump", "%s: a real jump still jumps" % un)
		t.check(String((cum._lookup({"cgt_pose": true, "state": 33}, 6)[6] as Dictionary).get("clip", "")) == "idle7",
			"%s: a computer player's, held on STAND, just stands" % un)
		var held := _row_span(cum, int(csp[0]) + int(float(csp[4]) * float(csp[1]) + 0.01))
		var rest := _row_span(cum, int(csp[0]))
		t.check(absf(held.x - rest.x) < 0.03, "%s: his feet are on the ground (%.3f against %.3f standing)" % [un, held.x, rest.x])
		t.check(held.y > rest.y + 0.1, "%s: his hands are over his head (%.2f against %.2f)" % [un, held.y, rest.y])
		cum.free()
	t.eq(String(UnitModels.clip_entry(tbl, {"batk": {"a8": 37}, "batk_pos": true}, 11).get("clip", "")), "push_out",
		"pulling people out of a building (BuildingAttack A8_PULL) plays the push-out clip, not the hammer")
	t.eq(String(UnitModels.clip_entry(tbl, {"batk": {"a8": 1}, "batk_pos": true}, 11).get("clip", "")), "hammer",
		"...any other step of an attack on a building still hammers")
	var vv: Array = tbl["banks"]["6"].get("variety", [])
	var vv_ok := vv.size() >= 2
	for v in vv:
		vv_ok = vv_ok and clips.has(String(v["clip"]))
	t.check(vv_ok, "the STAND bank lists baked idle variety clips (Ascension-only, cosmetic RNG)")
	# Every baked clip's rows lie inside the texture and do not overlap.
	var used := {}
	var rows_ok := true
	for c in clips:
		for r in range(int(clips[c]["row"]), int(clips[c]["row"]) + int(clips[c]["frames"])):
			if used.has(r) or r >= int(info["vat_height"]):
				rows_ok = false
			used[r] = true
	t.check(rows_ok, "clip rows are disjoint and inside the VAT")

	var um = UnitModels.new()
	t.check(um.load_unit("brave"), "the baked brave loads (mesh, VAT, albedo)")
	if not um.loaded:
		um.free()
		return
	t.eq(um.mm.mesh.get_surface_count(), 1, "one surface, one draw per unit type")
	# The lookup tables answer what clip_entry answers, bank by bank.
	var lut_bad := []
	for b in range(0, 128):
		for u in [{}, {"hammering": true}, {"batk_pos": true}, {"state": 2}, {"fthrown": true}, {"cgt_pose": true}]:
			var e: Dictionary = UnitModels.clip_entry(tbl, u, b)
			var sp = um._lookup(u, b)
			var want := String(e.get("clip", "")) if not e.is_empty() and clips.has(String(e.get("clip", ""))) else ""
			var got := "" if sp == null else String((sp[6] as Dictionary).get("clip", ""))
			if want != got:
				lut_bad.append([b, u, want, got])
	t.eq(lut_bad, [], "the per-frame lookup tables agree with clip_entry")

	# (3) the pose follows the sprite's own counter. A brave starts his PRAY
	# (bank 8) the way a think writes it (UnitSprite.restart_pose, inside the
	# turn), then each drawn frame runs MAIN'S ORDER: the stepper pass
	# (step_all -> draw_tick, gated by the turn) and then the model update.
	var anim = UnitAnimation.new()
	anim.load_animations()
	var us = UnitSprite.new()
	us._anim = anim
	us.bank = 6
	us.height = 0.5
	var p := {"node": us, "subtype": 2, "kind": "brave", "owner": 1, "gx": 10, "gy": 10,
		"t": 1.0}
	us.restart_pose(8, false)
	var pray: Dictionary = clips["pray"]
	var pe: Dictionary = tbl["banks"]["8"]
	var follow_bad := []
	var last_frame := -1
	var last_row := -1
	for turn in range(14):
		us.draw_tick(true)                 # the pass that carries this turn
		um.update([p], 0.0)                # then the models, frac 0 at the turn
		var f: int = us.current_frame()
		var ph := UnitModels.warp(pe, float(f) / 6.0)
		var want := UnitModels.clip_rows(pray, ph)
		var got := Vector3(um._buf[12], um._buf[13], um._buf[14])
		if (got - want).length() > 1e-4:
			follow_bad.append([turn, f, want, got])
		var row_now := int(got.x)
		if (f != last_frame) != (row_now != last_row):
			follow_bad.append(["pose changed without the frame (or vice versa)", turn, f, row_now])
		last_frame = f
		last_row = row_now
		# A pass with no turn behind it moves neither.
		us.draw_tick(false)
		um.update([p], 0.0)
		if us.current_frame() != f or int(um._buf[12]) != row_now:
			follow_bad.append(["moved on an ungated pass", turn])
	t.eq(follow_bad, [], "the 3D pray pose is the sprite's frame, turn for turn")
	# The worship pause holds frame 0 (freeze_first): the model holds the bow.
	us.freeze_first()
	um.update([p], 0.7)
	t.eq(Vector3(um._buf[12], um._buf[13], um._buf[14]), UnitModels.clip_rows(pray, 0.0),
		"a held sprite holds the model (no between-turn blend)")

	# THE CALM PRAY (Settings.pray_motion "calm", UnitModels.calm_pray_phase).
	var calm = pe.get("calm")
	t.check(calm is Dictionary and int(calm.get("rise", 0)) > 0 and int(calm.get("fall", 0)) > 0,
		"the PRAY entry carries the calm pray's rise and fall turns")
	if calm is Dictionary:
		var cp := func(h: bool, g: float, el: float, rem: float) -> float:
			return UnitModels.calm_pray_phase(pe, h, g, el, rem)
		var up_bad := []
		for i in range(31):
			var g := 2.0 + 3.0 * float(i) / 30.0 * 0.999
			if absf(cp.call(false, g, 0.0, 0.0) - UnitModels.warp(pe, g / 6.0)) > 1e-4:
				up_bad.append(g)
		t.eq(up_bad, [], "calm: arms up over frames 2..4 exactly where the turn-for-turn pose has them")
		t.check(absf(cp.call(true, 0.0, 5.0, 0.0) - cp.call(false, 0.0, 0.0, 0.0)) < 1e-5,
			"calm: the rise is continuous from the bow's last instant into frame 0")
		t.check(absf(cp.call(false, 6.0, 0.0, 0.0) - cp.call(true, 0.0, 0.0, 9.0)) < 1e-5,
			"calm: the lowering is continuous from frame 5 into the bow")
		t.eq(cp.call(true, 0.0, 6.0, 9.0), 0.0, "calm: mid-bow he is bowed (clip phase 0)")
		var rise_ok := true
		var prev := -1.0
		for i in range(41):                # from rise+... turns before the gesture to frame 2
			var x := -float(calm["rise"]) - 1.0 + float(i) * (float(calm["rise"]) + 3.0) / 40.0
			var v: float = cp.call(true, 0.0, 9.0, -x) if x < 0.0 else cp.call(false, x, 0.0, 0.0)
			rise_ok = rise_ok and v >= prev - 1e-6
			prev = v
		t.check(rise_ok and absf(prev - UnitModels.warp(pe, 2.0 / 6.0)) < 1e-4, "calm: the rise climbs steadily to the arms-up pose at frame 2")
		# Live, through update(): a worshipper bowing (Worship sub 3) with turns left.
		var um2 = UnitModels.new()
		um2.load_unit("brave")
		um2.calm_pray_on = true
		var us2 = UnitSprite.new()
		us2._anim = anim
		us2.bank = 6
		us2.height = 0.5
		var p2 := {"node": us2, "subtype": 2, "kind": "brave", "owner": 1, "gx": 10, "gy": 10, "t": 1.0}
		us2.restart_pose(8, false)
		var live_bad := []
		for turn in range(6):
			us2.draw_tick(true)
			um2.update([p2], 0.0)
			var f2: int = us2.current_frame()
			if f2 >= 2 and f2 <= 4:
				var w2 := UnitModels.clip_rows(pray, UnitModels.warp(pe, float(f2) / 6.0))
				if (Vector3(um2._buf[12], um2._buf[13], um2._buf[14]) - w2).length() > 1e-4:
					live_bad.append([turn, f2])
		t.eq(live_bad, [], "calm, live: frames 2..4 draw the same arms-up pose as turn for turn")
		us2.restart_pose(8, false)
		us2.freeze_first()
		p2["worship"] = {"sub": 3, "pause": 9}
		um2.update([p2], 0.0)
		t.eq(Vector3(um2._buf[12], um2._buf[13], um2._buf[14]),
			UnitModels.clip_rows(pray, cp.call(true, 0.0, 0.0, 9.0)),
			"calm, live: the bow's first instant is still lowering from the gesture, not snapped to the bow")
		# the stepper wraps 5 -> 0 a pass before the hold freezes it: still lowering
		var us3 = UnitSprite.new()
		us3._anim = anim
		us3.bank = 6
		us3.height = 0.5
		var p3 := {"node": us3, "subtype": 2, "kind": "brave", "owner": 1, "gx": 11, "gy": 10, "t": 1.0}
		us3.restart_pose(8, false)
		var um3 = UnitModels.new()
		um3.load_unit("brave")
		um3.calm_pray_on = true
		for k in range(6):
			us3.draw_tick(true)
			um3.update([p3], 0.0)
		t.eq(us3.current_frame(), 0, "(the sprite has wrapped to frame 0, not frozen)")
		t.check(not us3.frozen, "(...not yet frozen)")
		t.eq(Vector3(um3._buf[12], um3._buf[13], um3._buf[14]),
			UnitModels.clip_rows(pray, cp.call(true, 0.0, 0.0, 99.0)),
			"calm, live: the wrap to frame 0, before the sim's bow state, keeps lowering (no flash of the rise)")
		p3["worship"] = {"sub": 3, "pause": 0}       # the turn it sampled frame 5, pause not yet set
		um3.update([p3], 0.0)
		t.eq(Vector3(um3._buf[12], um3._buf[13], um3._buf[14]),
			UnitModels.clip_rows(pray, cp.call(true, 0.0, 0.0, 1.0)),
			"calm, live: ...and once the sim is in its bow state")
		um3.free()
		# late in the bow (lowering done) with one turn left: already rising
		um2.update([p2], 0.0)
		um2._st.values()[0][UnitModels.S_CALM_T0] = um2._clock - 5.0
		p2["worship"] = {"sub": 3, "pause": 1}
		um2.update([p2], 0.0)

		t.eq(Vector3(um2._buf[12], um2._buf[13], um2._buf[14]),
			UnitModels.clip_rows(pray, cp.call(true, 0.0, 5.0, 1.0)),
			"calm, live: in the bow's last turn he is already rising")
		um2.calm_pray_on = false
		um2.update([p2], 0.0)
		t.eq(Vector3(um2._buf[12], um2._buf[13], um2._buf[14]), UnitModels.clip_rows(pray, 0.0),
			"turn for turn (calm off, live): the bow holds the bow")
		um2.free()
	var st_c = SettingsScript.new()
	t.eq(st_c.pray_motion, "calm", "pray_motion defaults to the calm pray")
	t.check("pray_motion" in SettingsScript.look_keys(), "pray_motion is a look key")
	t.eq(SettingsScript.LOOK_FAITHFUL["pray_motion"], "turn", "LOOK_FAITHFUL plays the pray turn for turn")
	t.check(LookRows.row_for("pray_motion").is_empty() and LookRows.desc_for("pray_motion") == "",
		"...with no Ascension-page row: on whenever the look is Ascension (rule 5)")
	# Between turns a playing sprite blends toward its next frame.
	us.unfreeze()
	us.draw_tick(true)
	um.update([p], 0.5)
	var f1: int = us.current_frame()
	t.eq(Vector3(um._buf[12], um._buf[13], um._buf[14]),
		UnitModels.clip_rows(pray, UnitModels.warp(pe, (float(f1) + 0.5) / 6.0)),
		"mid-turn, the pose is half-way to the next frame")
	t.eq(int(um._buf[15]), 1, "the instance carries the owner's tribe")
	# The STAND clip spans 17 plays of the 6-frame bank (its base clip, idle7): the
	# loop counter rides on the sprite's own wrap, so every pose of it is reached.
	us.set_bank(6)
	um.update([p], 0.0)
	var idle: Dictionary = clips["idle7"]
	var seen_rows := {}
	for _i in range(6 * int(tbl["banks"]["6"]["cycles"])):
		us.draw_tick(true)
		um.update([p], 0.0)
		seen_rows[int(um._buf[12]) - int(idle["row"])] = true
	t.check(seen_rows.size() == int(idle["frames"]) and seen_rows.has(0) and seen_rows.has(int(idle["frames"]) - 1), "the idle clip advances across sprite cycles (%d rows)" % seen_rows.size())
	t.eq(int(um._st[us.get_instance_id()][UnitModels.S_LOOPS]), int(tbl["banks"]["6"]["cycles"]), "...counting the sprite's wraps")

	# (3b) FIREBALL FLINCH (OURS, Settings.fireball_flinch): a hit person's model
	# plays the flinch bank's clip once over the pose he is in, then returns to it.
	var fk = SettingsScript.new()
	t.eq(fk.fireball_flinch, "ascension", "fireball_flinch defaults to Ascension")
	t.check("fireball_flinch" in SettingsScript.look_keys(), "fireball_flinch is a look key")
	t.eq(SettingsScript.LOOK_FAITHFUL["fireball_flinch"], "original", "LOOK_FAITHFUL: no flinch")
	fk.apply_preset("faithful")
	t.eq(fk.fireball_flinch, "original", "the faithful preset turns the flinch off")
	fk.set_look("ascension")
	t.eq(fk.fireball_flinch, "ascension", "...and flipping back restores it")
	var frow := {}
	for r in LookRows.ROWS:
		if String(r["key"]) == "fireball_flinch":
			frow = r
	t.eq(String(frow.get("group", "")), "Effects", "an Effects row for the flinch (moved from Models 2026-11-21)")
	t.eq(Array(frow.get("choices", [])), ["ascension", "original"], "...Ascension / Original")
	us.set_bank(6)
	um.update([p], 0.0)
	var fl: Dictionary = clips["flinch"]
	var rows_before := int(um._buf[12])
	t.check(rows_before < int(fl["row"]) or rows_before >= int(fl["row"]) + int(fl["frames"]),
		"before the hit he is not on a flinch row")
	t.check(um.start_flinch(p), "a hit on a person drawn as a model starts the flinch")
	var seen_fl := {}
	for k in range(5):
		um.update([p], 0.0)
		var rr := int(um._buf[12])
		seen_fl[rr] = true
		t.check(rr >= int(fl["row"]) and rr < int(fl["row"]) + int(fl["frames"]),
			"flinch step %d draws a row of the flinch clip (%d)" % [k, rr])
		um._flinch[us.get_instance_id()][0] -= 0.25
	t.check(seen_fl.size() > 1, "the flinch advances through the clip (%d rows)" % seen_fl.size())
	um._flinch[us.get_instance_id()][0] -= 10.0
	um.update([p], 0.0)
	t.check(not um._flinch.has(us.get_instance_id()), "it ends by itself")
	t.check(int(um._buf[12]) < int(fl["row"]) or int(um._buf[12]) >= int(fl["row"]) + int(fl["frames"]),
		"...and he is back on his own pose")
	t.check(not um.start_flinch({"node": us, "subtype": 3, "kind": "warrior"}),
		"a person this renderer does not own does nothing here")
	t.check(not um.start_flinch({}), "no node: nothing")
	var fmsrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(fmsrc.contains("_fireball_flinch_cell(") and fmsrc.contains("_fireball_flinch_person("),
		"Main hooks the fireball landing and the Blast hurt events")
	var sim_touch := []
	for f in DirAccess.get_files_at("res://sim"):
		if f.ends_with(".gd") and FileAccess.get_file_as_string("res://sim/" + f).contains("start_flinch"):
			sim_touch.append(f)
	t.eq(sim_touch, [], "no sim file knows about the visual flinch")

	# (4) facing. A free-positioned person faces his DRAWN angle: the engine's
	# x += sin a, y += cos a, i.e. world (sin a, 0, -cos a) = the model's +Z.
	var face_bad := []
	for a in [0, 256, 512, 1024, 1536, 1800]:
		var q := {"node": us, "subtype": 2, "kind": "brave", "px": 0, "py": 0, "drawn": a,
			"facing": 7}
		um.update([q], 0.0)
		var fwd: Vector3 = Vector3(um._buf[2], um._buf[6], um._buf[10]) / (us.height * UnitModels.SCREEN_MATCH)
		var r := float(a) * PI / 1024.0
		if (fwd - Vector3(sin(r), 0.0, -cos(r))).length() > 1e-4:
			face_bad.append([a, fwd])
		var right: Vector3 = Vector3(um._buf[0], um._buf[4], um._buf[8]) / (us.height * UnitModels.SCREEN_MATCH)
		if (right - Vector3.UP.cross(fwd)).length() > 1e-4:
			face_bad.append(["not a rotation", a])
	t.eq(face_bad, [], "a free-positioned brave's model +Z is his drawn angle")
	# A cell walker faces his glide's step, across the seam the short way.
	var w := {"node": us, "subtype": 2, "kind": "brave", "gx": 127, "gy": 5, "tx": 0, "ty": 5, "t": 0.5}
	um.update([w], 0.0)
	t.eq(Vector3(um._buf[2], um._buf[6], um._buf[10]) / (us.height * UnitModels.SCREEN_MATCH), Vector3(1, 0, 0),
		"a glide from x 127 to x 0 faces +x (east), not across the planet")
	w["t"] = 1.0
	um.update([w], 0.0)
	t.eq(Vector3(um._buf[2], um._buf[6], um._buf[10]) / (us.height * UnitModels.SCREEN_MATCH), Vector3(1, 0, 0),
		"...and keeps that heading once he has stopped")

	# (5) live off: every hidden sprite gets its art back, nothing is drawn,
	# and no node is left behind (the renderer owns exactly one child).
	var host := Node3D.new()
	host.add_child(um)
	var people := []
	for i in range(5):
		var sp = UnitSprite.new()
		sp._anim = anim
		sp.bank = 5
		sp.height = 0.5
		host.add_child(sp)
		people.append({"node": sp, "subtype": 2, "kind": "brave", "gx": i, "gy": 0, "t": 1.0})
	people.append({"node": us, "subtype": 3, "kind": "brave", "gx": 9, "gy": 0, "t": 1.0})
	var nodes_before := host.get_child_count()
	um.update(people, 0.0)
	var hidden := 0
	for q in people:
		if (q["node"] as UnitSprite).art_hidden:
			hidden += 1
	t.eq(hidden, 5, "on: the five braves' art is hidden (the warrior keeps his sprite)")
	t.eq(int(um.drawn), 5, "...and five models are drawn")
	um.release()
	hidden = 0
	for q in people:
		if (q["node"] as UnitSprite).art_hidden:
			hidden += 1
	t.eq(hidden, 0, "off: every sprite has its art back")
	t.eq(um.mm.visible_instance_count, 0, "...nothing is drawn")
	t.eq(host.get_child_count(), nodes_before, "...and no node was added or left behind")
	t.eq(um.get_child_count(), 3,
		"the renderer owns three MultiMeshInstance3Ds (bodies, own ghosts, carried wood), however many people")
	t.eq(um.log_mm.visible_instance_count, 0, "...and draws no wood once off")
	host.free()
	if is_instance_valid(us):
		us.free()

	# Wired: Main runs the models after the stepper pass and the walkers'
	# placement, every drawn frame, and releases them when the key is off.
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	var i_step := msrc.find("UnitSpriteScene.step_all(get_tree(), _draw_steps, DrawClock.turned)")
	var i_walk := msrc.find("\t_replace_walkers()\n\t_fp_t = _fprof(\"replace_walkers\", _fp_t)")
	var i_mod := msrc.find("\t_unit_models_frame()\n\t_fp_t = _fprof(\"unit_models\", _fp_t)")
	t.check(i_step >= 0 and i_walk > i_step and i_mod > i_walk,
		"Main's frame order: stepper pass, walkers, then the models")
	t.check(msrc.contains("str(settings.unit_model) == \"meshy\"")
		and msrc.contains("for r in unit_model_renderers():\n\t\t\tr.release()"),
		"the key is read live and off releases every renderer's sprites")
	run_shaman(t)
	run_hit_banks(t)
	run_phase_monotonic(t)
	run_stride_sync(t)


# EVERY BANK A HIT OR FIGHTING PERSON CAN ENTER has a clip or a deliberate sprite fallback, for the
# five person types that have a model (brave 2, warrior 3, preacher 4, spy 5, firewarrior 6) - and a
# shoved fighter (sim `fthrown`) plays the shove reaction on ANY bank, not the engine's one frame of
# PUSHED pinned for two turns and then STAND while the physics slides him ("they didn't seem to play
# an animation when hit, then briefly floated forwards", a preacher in a duel).
# Rows of gamedata/animations.json "actions": a person's own bank for each action he can be in.
const HIT_ROWS := ["stand", "move", "roll", "jump", "fight", "flinch", "push", "pushed", "thrown",
	"sit", "kick", "lay", "fall", "rise", "electrocuted"]
const HIT_UNITS := {"brave": 2, "warrior": 3, "preacher": 4, "spy": 5, "firewarrior": 6}


func run_hit_banks(t) -> void:
	if not FileAccess.file_exists("res://gamedata/animations.json"):
		t.skipped += 1
		return
	var anims: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/animations.json"))
	var rows: Array = anims["actions"]["rows"]
	var labels: Array = anims["actions"]["row_labels"]
	for unit in HIT_UNITS:
		var tp: String = UnitModels.DIR + unit + "_clips.json"
		if not FileAccess.file_exists(tp):
			t.skipped += 1
			continue
		var tbl: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(tp))
		var info: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.DIR + unit + ".json"))
		var fallback: Array = tbl["sprite_fallback"]["banks"]
		var sub: int = HIT_UNITS[unit]
		var gaps := []
		for nm in HIT_ROWS:
			var ri := labels.find(nm)
			if ri < 0 or sub - 1 >= (rows[ri] as Array).size() or rows[ri][sub - 1] == null:
				continue
			var a = anims["anims"].get(str(int(rows[ri][sub - 1])), null)
			if a == null:
				continue
			var bank := int(a["bank"])
			var mapped: bool = tbl["banks"].has(str(bank)) and info["clips"].has(String(tbl["banks"][str(bank)]["clip"]))
			if not mapped and not (bank in fallback):
				gaps.append("%s: bank %d has neither a clip nor a deliberate fallback" % [nm, bank])
		t.eq(gaps, [], "%s: every hit / fight bank has a clip or a fallback" % unit)
		# the knock: first override, on any bank, only while the flag holds
		var ov: Array = tbl["overrides"]
		t.check(ov.size() > 0 and String(ov[0].get("flag", "")) == "fthrown" and ov[0].has("over")
			and info["clips"].has(String(ov[0]["clip"])), "%s: the knock override leads the table" % unit)
		var kb := []
		for b in [6, 5, 16, 14, 13, 25, 8]:
			if String(UnitModels.clip_entry(tbl, {"fthrown": true}, b).get("clip", "")) != "pushed":
				kb.append(b)
			if String(UnitModels.clip_entry(tbl, {"fthrown": false}, b).get("clip", "")) == "pushed" and b != 16:
				kb.append(-b)
		t.eq(kb, [], "%s: a knocked fighter plays PUSHED on every bank, a standing one does not" % unit)
	# the renderer on a real model: a knocked brave shows PUSHED rows and keeps his heading even
	# though the physics turns his drawn angle to his own motion; once he is on his feet it follows
	var um2 = UnitModels.new()
	if um2.load_unit("brave"):
		var info2: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.DIR + "brave.json"))
		var pc: Dictionary = info2["clips"]["pushed"]
		var an2 = UnitAnimation.new()
		an2.load_animations()
		var us2 = UnitSprite.new()
		us2._anim = an2
		us2.bank = 6
		us2.height = 0.5
		var pk := {"node": us2, "subtype": 2, "kind": "brave", "owner": 1, "gx": 10, "gy": 10, "t": 1.0,
			"px": 5000, "py": 5000, "drawn": 1973, "facing": 1973, "fthrown": true}
		um2.update([pk], 0.0)
		var h0: Vector2 = um2._st[us2.get_instance_id()][UnitModels.S_HEAD]
		var r0 := int(um2._buf[12])
		t.check(r0 >= int(pc["row"]) and r0 < int(pc["row"]) + int(pc["frames"]),
			"a knocked fighter's model shows the shove-reaction rows on the stand bank (row %d)" % r0)
		pk["drawn"] = 842                   # the physics turns him to face his own motion
		pk["facing"] = 842
		um2.update([pk], 0.0)
		t.eq(um2._st[us2.get_instance_id()][UnitModels.S_HEAD], h0, "...keeping the heading he was shoved with")
		pk["fthrown"] = false
		um2.update([pk], 0.0)
		var r1 := int(um2._buf[12])
		t.check(r1 < int(pc["row"]) or r1 >= int(pc["row"]) + int(pc["frames"]),
			"...and leaves the clip the moment the flight ends (row %d)" % r1)
		var h1: Vector2 = um2._st[us2.get_instance_id()][UnitModels.S_HEAD]
		t.check(h1.distance_to(h0) > 0.5, "...then follows the drawn angle again")
		um2.release()
		us2.free()
	um2.free()
	# the renderer: phase eases 0 -> phase_to over `over` seconds and the heading is held
	var src := FileAccess.get_file_as_string("res://render/UnitModels.gd")
	t.check(src.contains("ko_ph") and src.contains("ko_hold") and src.contains("_lut_any"),
		"UnitModels wires the knock (phase over the slide, heading held, any-bank flag lookup)")


# THE TRIBAL SHAMANS (subtype 7): four Meshy models, one per tribe, each holding
# her tribe's staff and drawn only for her own OWNER (0 blue, 1 red, 2 yellow,
# 3 green; ascension_data/units/shaman_<tribe>_clips.json,
# docs/ascension/units.md "The tribal shamans").
const SHAMAN_TRIBES := ["blue", "red", "yellow", "green"]


# A clip's lowest point without the staff in her hand, body heights: the held staff is the
# mesh's top-right atlas corner (tools/blender/prep_shaman_staff.py) and is no floor.
func _figure_low(unit: String, raw: PackedByteArray, vw: int, clip: Dictionary) -> float:
	var b := FileAccess.get_file_as_bytes(UnitModels.DIR + unit + "_mesh.bin")
	var nv := b.decode_u32(0)
	var uv := 8 + nv * 12
	var ids := uv + nv * 8
	var cols := {}
	for i in range(nv):
		if b.decode_float(uv + i * 8) < 0.751 or b.decode_float(uv + i * 8 + 4) > 0.249:
			cols[int(b.decode_float(ids + i * 4))] = true
	var low := INF
	for k in range(int(clip["frames"])):
		var row := (int(clip["row"]) + k) * vw * 8
		for col: int in cols:
			low = minf(low, raw.decode_half(row + col * 8 + 2))
	return low


func run_shaman(t) -> void:
	print("\n[ascension 3D people: the four tribal shamans]")
	if not FileAccess.file_exists("res://gamedata/animations.json"):
		t.skipped += 1
		print("  SKIP: no animations")
		return
	for tr in SHAMAN_TRIBES:
		if not FileAccess.file_exists(UnitModels.DIR + "shaman_%s.json" % tr):
			t.skipped += 1
			print("  SKIP: no baked shaman_%s" % tr)
			return
	var anims: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/animations.json"))
	var bank_names: Dictionary = anims["bank_names"]
	var want := {53: "stand", 57: "punch", 61: "fly", 65: "cast", 69: "kick", 73: "knocked",
		77: "walk", 85: "die", 93: "pray"}
	var ums := []
	for owner in range(4):
		var tr: String = SHAMAN_TRIBES[owner]
		var unit := "shaman_" + tr
		var info: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.DIR + unit + ".json"))
		var tbl: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.DIR + unit + "_clips.json"))
		var clips: Dictionary = info["clips"]
		t.eq(Array(tbl["subtypes"]), [7.0], "%s: the table is person subtype 7" % unit)
		t.eq(Array(tbl["owners"]), [float(owner)], "%s: the table owns only owner %d" % [unit, owner])
		# Her idle is one still pose (hand on hip, +idle in bake_unit_vat.py): she breathes and
		# taps the staff, but nothing strays far from the first row, and her feet stay put.
		var st: Dictionary = clips["stand"]
		var vw := int(info["vat_width"])
		var raw := FileAccess.get_file_as_bytes(UnitModels.DIR + unit + "_vat.bin")
		var r0 := int(st["row"])
		var far := 0.0
		var foot := 0.0
		var tap := 0.0
		for col in range(vw):
			var o := (r0 * vw + col) * 8
			var p0 := Vector3(raw.decode_half(o), raw.decode_half(o + 2), raw.decode_half(o + 4))
			for k in range(1, int(st["frames"])):
				o = ((r0 + k) * vw + col) * 8
				var d := Vector3(raw.decode_half(o), raw.decode_half(o + 2), raw.decode_half(o + 4)) - p0
				far = maxf(far, d.length())
				if p0.y < 0.03 and absf(d.y) < 0.001:
					foot = maxf(foot, d.length())
				elif p0.y < 0.03:
					tap = maxf(tap, d.y)
		t.check(far > 0.015 and far < 0.08, "%s stand: a still pose that breathes (%.3f)" % [unit, far])
		t.check(foot < 0.004, "%s stand: her feet stay put (%.4f)" % [unit, foot])
		t.check(tap > 0.02 and tap < 0.04, "%s stand: the staff's foot lifts and taps (%.3f)" % [unit, tap])
		# The FIGURE stands on the floor, not the staff she holds (its texels are the atlas's corner).
		for clip in ["stand", "walk", "run"]:
			var low := _figure_low(unit, raw, vw, clips[clip])
			t.check(absf(low) < 0.012, "%s %s: she is on the ground (%.3f)" % [unit, clip, low])
		# (kneeling, the headdress may dip under it in the bow; she never hangs above it)
		var kneel := _figure_low(unit, raw, vw, clips["pray"])
		t.check(kneel < 0.012 and kneel > -0.20, "%s pray: she kneels on the ground (%.3f)" % [unit, kneel])
		# Every mapped bank: a baked clip, and the bank is the anim it says - the
		# per-tribe banks are base + tribe, so the name is checked on the base.
		var bad := []
		for b in tbl["banks"]:
			var e: Dictionary = tbl["banks"][b]
			if not clips.has(String(e["clip"])):
				bad.append("bank %s -> missing clip %s" % [b, e["clip"]])
			var base := int(b) - (int(b) - 53) % 4 if int(b) >= 53 and int(b) != 98 else int(b)
			var names: Array = Array(bank_names.get(str(base), []))
			# Banks of OUR animations (an Ascension custom spell's stages) have no
			# engine name to match; they still need the baked clip checked above.
			if String(e["anim"]).ends_with("(ours)"):
				continue
			for nm in String(e["anim"]).split(" / "):
				if not (nm in names):
					bad.append("bank %s (base %d) is not %s" % [b, base, nm])
		for b in tbl["sprite_fallback"]["banks"]:
			if tbl["banks"].has(str(b)):
				bad.append("bank %d is both mapped and a fallback" % b)
		for o in tbl["overrides"]:
			if not clips.has(String(o["clip"])):
				bad.append("override -> missing clip %s" % o["clip"])
		t.eq(bad, [], "%s: every mapped bank names its real anim and a baked clip" % unit)
		var map_bad := []
		for base in want:
			for tribe in range(4):
				var got := String(UnitModels.clip_entry(tbl, {}, int(base) + tribe).get("clip", ""))
				if got != want[base]:
					map_bad.append([int(base) + tribe, got])
		if String(UnitModels.clip_entry(tbl, {}, 98).get("clip", "")) != "electric":
			map_bad.append([98, "should be electric"])
		for b in [81, 44, 45]:
			if not UnitModels.clip_entry(tbl, {}, b).is_empty():
				map_bad.append([b, "should be the sprite"])
		t.eq(map_bad, [], "%s: stand/punch/fly/cast/kick/roll/run/fall/pray banks play their clips; electric plays the electrocution; stuck, lay, rise do not" % unit)
		t.check(clips.has("cast") and bool(clips["cast"]["loop"]) == false and bool(clips["die"]["loop"]) == false,
			"%s: bakes the cast clip, and cast and die are one-shots" % unit)
		t.check(int(info["triangles"]) > 5000, "%s: the staff is in the baked mesh (%d tris, bodies alone 4.7k)" % [unit, int(info["triangles"])])
		var um = UnitModels.new()
		t.check(um.load_unit(unit), "%s loads (mesh, VAT, albedo)" % unit)
		t.check(um.subtypes.size() == 1 and um.subtypes.has(7) and um.kinds.has("shaman")
			and um.owners.size() == 1 and um.owners.has(owner),
			"%s owns subtype 7, kind shaman, and only owner %d" % [unit, owner])
		for other in range(4):
			var pd := {"subtype": 7, "kind": "shaman", "owner": other}
			t.eq(um.owns(pd), other == owner, "%s %s owner %d's shaman" % [unit, "draws" if other == owner else "does not draw", other])
		t.check(not um.owns({"subtype": 2, "kind": "brave", "owner": owner}), "%s does not draw a brave" % unit)
		t.eq(um.mm.mesh.get_surface_count() if um.loaded else 0, 1, "%s: one surface, one draw" % unit)
		# no tribe mask: her own colours are never recoloured
		var img := Image.load_from_file(UnitModels.path_of(unit + "_albedo.png"))
		var n := img.get_width()
		var masked := 0
		for y in range(0, n, 16):
			for x in range(0, n, 16):
				if img.get_pixel(x, y).a > 0.01:
					masked += 1
		t.eq(masked, 0, "%s: no tribe mask (painted in her own colours)" % unit)
		ums.append(um)

	var anim = UnitAnimation.new()
	anim.load_animations()
	var host := Node3D.new()
	for um in ums:
		host.add_child(um)
	var bm = UnitModels.new()
	bm.load_unit("brave")
	host.add_child(bm)
	# One shaman of every tribe and a brave: each tribe's renderer draws exactly its own.
	var people := []
	var sprites := []
	for owner in range(4):
		var sh = UnitSprite.new()
		sh._anim = anim
		sh.bank = 53 + owner
		sh.height = 0.575
		host.add_child(sh)
		sprites.append(sh)
		people.append({"node": sh, "subtype": 7, "kind": "shaman", "owner": owner, "gx": 3 + owner, "gy": 3,
			"t": 1.0, "pface": 512})
	var br = UnitSprite.new()
	br._anim = anim
	br.bank = 6
	br.height = 0.5
	host.add_child(br)
	var p_br := {"node": br, "subtype": 2, "kind": "brave", "owner": 0, "gx": 4, "gy": 3, "t": 1.0}
	people.append(p_br)
	for r in ums + [bm]:
		r.update(people, 0.0)
	var drawn := []
	for um in ums:
		drawn.append(int(um.drawn))
	t.eq(drawn, [1, 1, 1, 1], "each tribe's renderer draws exactly one shaman (her own)")
	t.eq(int(bm.drawn), 1, "...and the brave's draws the brave, no shaman")
	var allhidden: bool = br.art_hidden
	for sh in sprites:
		allhidden = allhidden and sh.art_hidden
	t.check(allhidden, "all four shaman sprites and the brave's are hidden behind their models")
	for owner in range(4):
		t.eq(int(ums[owner]._buf[15]), owner, "%s's instance carries owner %d" % [SHAMAN_TRIBES[owner], owner])
	# The carried wood wears the ground pile's colour, not Meshy's orange.
	if bm.log_mat_meshy != null:
		t.eq(bm.log_mat_meshy.get_shader_parameter("tint"), UnitModels.WOOD_TINT, "the bundle has the pile's tint")
		t.eq(float(bm.log_mat_meshy.get_shader_parameter("saturation")), UnitModels.WOOD_SATURATION, "...and its saturation")
	# The painted shadow goes exactly while the model casts a real one: it is
	# mirrored with the pose, so it fell against the sun for half the facings.
	br._atlas = preload("res://render/SpriteAtlas.gd").new()
	br._atlas.load_atlas()
	var painted := func() -> int:
		br.set_bank(6)
		br._applied = -1
		br._apply()
		var n := 0
		for q in br._pool:
			n += 1 if q.visible else 0
		return n
	bm.mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	bm.update(people, 0.0)
	t.eq(painted.call(), 1, "no sun shadow: the painted one alone still draws")
	bm.mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	bm.update(people, 0.0)
	t.eq(painted.call(), 0, "a casting model's painted shadow is hidden")
	bm.mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	bm.update(people, 0.0)
	t.eq(painted.call(), 1, "...and comes back live when the casting stops")
	var um = ums[1]                               # red: the flows below
	var sh = sprites[1]
	var p_sh: Dictionary = people[1]
	var clips: Dictionary = um.clips
	t.eq(um.heading_key, "pface", "she faces her pface (+0x26)")
	var fwd: Vector3 = Vector3(um._buf[2], um._buf[6], um._buf[10]) / (sh.height * um.screen_match)
	t.check((fwd - Vector3(1, 0, 0)).length() < 1e-4, "pface 512 faces her east (%s)" % fwd)
	t.eq(Vector3(um._buf[12], um._buf[13], um._buf[14]).x >= float(clips["stand"]["row"])
		and um._buf[12] < float(clips["stand"]["row"]) + float(clips["stand"]["frames"]), true,
		"standing plays the stand rows")
	# The cast pose: bank 65 + tribe.
	sh.set_bank(66)
	um.update([p_sh], 0.0)
	var cr := int(clips["cast"]["row"])
	t.check(int(um._buf[12]) >= cr and int(um._buf[12]) < cr + int(clips["cast"]["frames"]),
		"the cast bank plays the cast rows")
	# An unmapped bank (stuck) is her sprite for those frames.
	sh.set_bank(82)
	um.update([p_sh], 0.0)
	t.check(not sh.art_hidden and int(um.drawn) == 0, "the stuck bank gives her the sprite back")
	# Drowning plays drown whatever bank she holds.
	sh.set_bank(54)
	p_sh["state"] = 2
	um.update([p_sh], 0.0)
	var swr := int(clips["drown"]["row"])
	t.check(sh.art_hidden and int(um._buf[12]) >= swr and int(um._buf[12]) < swr + int(clips["drown"]["frames"]),
		"a drowning shaman plays drown")
	p_sh.erase("state")
	# Death: the soul hand-over gives the art back at once, from every renderer.
	um.update([p_sh], 0.0)
	t.check(sh.art_hidden, "...and standing again hides it")
	for r in ums + [bm]:
		r.forget(sh)
	t.check(not sh.art_hidden and not um._hidden.has(sh.get_instance_id()),
		"forget() (the death hand-over) gives her sprite back")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("for r in unit_model_renderers():\n\t\t\tr.forget(s[\"node\"])"),
		"Main._person_died hands the corpse over from every renderer (unless death_vfx's spirit takes it)")
	t.check(msrc.contains("const SHAMAN_UNITS := [\"shaman_blue\", \"shaman_red\", \"shaman_yellow\", \"shaman_green\"]")
		and msrc.contains("\"shaman_blue\", \"shaman_red\", \"shaman_yellow\", \"shaman_green\"]\nvar extra_unit_models")
		and not msrc.contains("shaman_models"),
		"Main makes the four shaman renderers beside the trained units' (no single shaman renderer is left)")
	t.check(msrc.contains("for r in unit_model_renderers():\n\t\t\tif r.owns(u):"),
		"--unit-model-log finds each person's renderer by UnitModels.owns (every renderer, every owner)")
	# The trained units and the wild man: each baked unit loads, owns exactly its
	# own subtype (never the brave's 2), and every clip its table names is baked.
	var own := {"warrior": [3, "brave", "slash"], "firewarrior": [6, "brave", "throw"],
		"preacher": [4, "brave", "slash"], "spy": [5, "brave", "sabotage"],
		"wildman": [1, "wild", "run"]}
	for un in own:
		var wm = UnitModels.new()
		var ok: bool = wm.load_unit(un)
		var named_ok := true
		if ok:
			for b in wm.table.get("banks", {}).values():
				named_ok = named_ok and wm.clips.has(String(b["clip"]))
		t.check(ok and wm.subtypes.has(int(own[un][0])) and wm.subtypes.size() == 1
			and not wm.subtypes.has(2) and wm.kinds.has(String(own[un][1]))
			and wm.clips.has(String(own[un][2])) and named_ok,
			"the baked %s loads, owns subtype %d and kind %s, and bakes every clip its table names"
				% [un, int(own[un][0]), own[un][1]])
		wm.free()
	t.check(msrc.contains("extra_unit_models[u] = _make_unit_models(u)")
		and msrc.contains("const EXTRA_UNIT_MODELS := [\"warrior\", \"firewarrior\", \"preacher\", \"spy\", \"wildman\","),
		"Main makes a renderer for every trained unit and the wild man beside the brave's")
	# A person the sim never headed faces the way her sprite's compass bank
	# does: bank direction 0 is toward the viewer, 2 to the screen's right.
	var cb := Basis.from_euler(Vector3(-0.35, 0.0, 0.0))     # looks -Z, tilted down
	t.check((UnitModels.sprite_heading(0, cb) - Vector2(0, -1)).length() < 1e-4,
		"sprite direction 0 faces the viewer (grid -y here)")
	t.check((UnitModels.sprite_heading(2, cb) - Vector2(1, 0)).length() < 1e-4,
		"...direction 2 faces screen right")
	var p_new := {"node": sh, "subtype": 7, "kind": "shaman", "owner": 1, "gx": 3, "gy": 3, "t": 1.0}
	um._st.clear()
	um.cam_basis = cb
	um.has_cam = true
	sh.direction = 0
	sh.set_bank(54)
	um.update([p_new], 0.0)
	var f0: Vector3 = Vector3(um._buf[2], um._buf[6], um._buf[10]) / (sh.height * um.screen_match)
	t.check((f0 - Vector3(0, 0, 1)).length() < 1e-4, "...and so does her model with no sim heading (%s)" % f0)
	# Live off (the Faithful look): her sprite back, nothing drawn.
	um.update([p_sh], 0.0)
	um.release()
	t.check(not sh.art_hidden and um.mm.visible_instance_count == 0, "off: her sprite is back, no model drawn")
	host.free()


# The lowest and highest vertex of one baked row, model units.
func _row_span(um, r: int) -> Vector2:
	var w: int = um._pimg.get_width()
	var d: PackedByteArray = um._pimg.get_data()
	var lo := 9.0
	var hi := -9.0
	for c in range(w):
		var y := d.decode_half((r * w + c) * 8 + 2)
		lo = minf(lo, y)
		hi = maxf(hi, y)
	return Vector2(lo, hi)


# THE IN-BETWEEN ONLY MOVES FORWARD (UnitModels.step_age). The real turn
# scheduler (TurnClock) and the real drawn-frame clock (DrawClock, 40 passes a
# second) driven in Main's per-frame order - the frame's turns (note_turn
# each), the stepper pass (draw_tick, gated by the turn), then the models with
# turn_clock.frac() - over Godot frames at 60 fps and at jittered rates. A turn
# can land on a frame with no pass, so the old blend (sprite frame + frac)
# stepped BACK there and then twice forward: the "blur"/"bounce" on idle,
# praying and walking people. The drawn VAT position (row + t, unwrapped over
# the loop) must never decrease, while the old blend in the same drive must
# (so the drive really reaches the hazard).
func run_phase_monotonic(t) -> void:
	var um = UnitModels.new()
	if not um.load_unit("brave"):
		um.free()
		t.skipped += 1
		return
	var anim = UnitAnimation.new()
	anim.load_animations()
	for bank in [6, 8, 5]:                       # stand (idle), pray, run
		for mode in ["60fps", "jitter"]:
			var rng := RandomNumberGenerator.new()
			rng.seed = 7 + bank
			DrawClock.reset()
			var tc := TurnClock.new()
			tc.start_level()
			var us = UnitSprite.new()
			us._anim = anim
			us.bank = bank
			us.height = 0.5
			var p := {"node": us, "subtype": 2, "kind": "brave", "owner": 0, "gx": 10, "gy": 10, "t": 1.0}
			var sp = um._lookup(p, bank)
			var row0: int = sp[0]
			var nrows: int = sp[1]
			var back := 0
			var old_back := 0
			var prev_x := -1.0
			var prev_u := -1.0
			var loops := 0
			var prev_f := 0
			var worst := 0.0
			for _fr in range(1200):
				var dt := 1.0 / 60.0 if mode == "60fps" else rng.randf_range(1.0 / 144.0, 1.0 / 35.0)
				for _i in range(tc.frame(dt)):
					tc.begin_input()
					tc.advance_game(0)
					DrawClock.note_turn()
				if DrawClock.advance(dt) > 0:
					us.draw_tick(DrawClock.turned)
				var frac: float = tc.frac()
				um.update([p], frac)
				var i := 0
				var x: float = float(int(um._buf[i + 12]) - row0) + float(um._buf[i + 14])
				if prev_x >= 0.0:
					var d := x - prev_x
					if d < -0.5 * float(nrows):
						d += float(nrows)             # the loop's own wrap
					if d < -1e-4:
						back += 1
						worst = minf(worst, d)
				prev_x = x
				var f: int = us.current_frame()
				if f < prev_f:
					loops += 1
				prev_f = f
				var u := float(loops * us.frame_total() + f) + frac
				if prev_u >= 0.0 and u < prev_u - 1e-4:
					old_back += 1
				prev_u = u
			t.eq(back, 0, "bank %d at %s: the model's pose never steps back (worst %.3f rows)" % [bank, mode, worst])
			t.check(old_back > 0, "...where frame + frac would have (%d times)" % old_back)
			us.free()
	# A FIREWARRIOR holds every frame for two turns (UnitSprite.profession_step 1),
	# so his in-between must fill both: timed over one turn, he moved for a turn and
	# stood still for the next. Counted on the same real clocks: drawn frames, after
	# the first loop, on which the pose did not move at all (none), and the largest
	# move in one of them (a sixtieth of a second is under an eighth of a turn).
	var fw = UnitModels.new()
	if fw.load_unit("firewarrior"):
		for bank in [6, 7, 8]:                   # stand, the fist attack, pray
			DrawClock.reset()
			var tc := TurnClock.new()
			tc.start_level()
			var us = UnitSprite.new()
			us._anim = anim
			us.bank = bank
			us.height = 0.5
			us.profession_step = 1
			var p := {"node": us, "subtype": 6, "kind": "brave", "owner": 0, "gx": 10, "gy": 10, "t": 1.0}
			var still := 0
			var back := 0
			var seen := 0
			var last_u := -1.0
			var loops := 0
			var prev_f := 0
			for fr in range(900):
				for _i in range(tc.frame(1.0 / 60.0)):
					tc.begin_input()
					tc.advance_game(0)
					DrawClock.note_turn()
				if DrawClock.advance(1.0 / 60.0) > 0:
					us.draw_tick(DrawClock.turned)
				fw.update([p], tc.frac())
				var f: int = us.current_frame()
				if f < prev_f:
					loops += 1
				prev_f = f
				var pos := float(loops * us.frame_total() + f) + float(fw._st[us.get_instance_id()][UnitModels.S_AGE])
				if fr >= 60:
					seen += 1
					if pos < last_u - 1e-4:
						back += 1
					elif pos < last_u + 1e-4:
						still += 1
				last_u = pos
			t.eq(back, 0, "firewarrior bank %d: the pose never steps back" % bank)
			# a step that waits a drawn frame for its pass holds the pose for that one frame
			t.check(still * 20 < seen, "firewarrior bank %d: he keeps moving through both turns of a frame (still on %d of %d drawn frames)" % [bank, still, seen])
			us.free()
	else:
		t.skipped += 1
	fw.free()
	# A held frame keeps the share it was drawn at - a freeze mid-interval no
	# longer drops the pose back to the frame's key.
	var st := [6, 2, 0, Vector2.ZERO, -1, Vector3.ZERO, 0, 6, false, -1, 0, 0, 0.0, 0.0]
	var a0: float = UnitModels.step_age(st, true, false, true, 10.0, 0.0)
	var a1: float = UnitModels.step_age(st, false, false, true, 10.6, 0.6)
	var a2: float = UnitModels.step_age(st, false, true, true, 11.0, 0.0)
	var a3: float = UnitModels.step_age(st, false, true, true, 13.0, 0.0)
	t.eq([a0, snappedf(a1, 0.001), snappedf(a2, 0.001), snappedf(a3, 0.001)], [0.0, 0.6, 0.6, 0.6],
		"a frozen sprite holds the in-between share it had")
	t.eq(UnitModels.step_age(st, true, true, true, 13.0, 0.4), 0.0,
		"...and a frame set while frozen stands exactly on it")
	t.eq(snappedf(UnitModels.step_age(st, false, false, true, 15.0, 0.0), 0.001), 1.0,
		"a late step holds on the next frame's key (never past it)")
	DrawClock.reset()
	um.free()


# STRIDE SYNC (Settings.stride_sync, UnitModels.stride_phase / measure_stride):
# the key and its Faithful value, the measured sweeps, the distance-driven phase,
# no backward steps, and the fall back to the sprite's timing when he stands.
func run_stride_sync(t) -> void:
	var St = SettingsScript
	t.check("stride_sync" in St.look_keys(), "stride_sync is a look key")
	t.eq(St.LOOK_FAITHFUL.get("stride_sync", "?"), "off", "stride_sync: the Faithful value is off")
	var row: Dictionary = LookRows.row_for("stride_sync")
	t.check(row.is_empty(), "stride_sync has no row (always on in Ascension since 2026-11-19)")
	t.check(FileAccess.get_file_as_string("res://Settings.gd").contains('"stride_sync": stride_sync ='), "--gfx stride_sync=... is parsed")
	var s0 = St.new()
	t.eq(s0.stride_sync, "on", "stride_sync defaults on in Ascension")
	s0.set_look("faithful")
	t.eq(s0.stride_sync, "off", "...the Faithful look turns it off")
	s0.set_look("ascension")
	t.eq(s0.stride_sync, "on", "...and back")
	t.check(FileAccess.get_file_as_string("res://Main.gd").contains("r.stride_on = settings != null and String(settings.stride_sync)"), "Main hands the live key to every renderer")

	# stride_phase, on its own: a state row and a stream of per-frame distances.
	var h := 0.5
	var stride := 2.0
	var st := [5, 0, 0, Vector2.ZERO, -1, Vector3.ZERO, 0, 6, false, -1, 0, 0, 0.0, 0.0, -1.0, Vector2(NAN, 0), 0, -2, -1, -1.0]
	var dm := 0.05
	var p0: float = UnitModels.stride_phase(st, 0.3, dm, h, stride)
	t.eq(snappedf(p0, 1e-6), snappedf(0.3 + dm / (stride * h), 1e-6), "the first moving frame starts from the sprite's phase (no pop) and steps by the ground covered")
	var ph := p0
	var back := 0
	var worst_err := 0.0
	for _i in range(200):
		var q: float = UnitModels.stride_phase(st, 0.9, dm, h, stride)
		var d := q - ph
		if d < -0.5:
			d += 1.0
		if d < 0.0:
			back += 1
		worst_err = maxf(worst_err, absf(d - dm / (stride * h)))
		ph = q
	t.check(worst_err < 1e-5, "each frame advances by distance / (stride * height) (worst error %.6f)" % worst_err)
	t.eq(back, 0, "moving: the phase never steps back over 200 frames")
	# standing: the sprite's rate over the offset the walk left - a pose that carries on, never a step back
	var ph_s := 0.5
	var out_prev: float = UnitModels.stride_phase(st, ph_s, dm, h, stride)
	var still_back := 0
	for _i in range(40):
		ph_s = fposmod(ph_s + 0.01, 1.0)
		var qs: float = UnitModels.stride_phase(st, ph_s, 0.0, h, stride)
		var ds := qs - out_prev
		if ds < -0.5:
			ds += 1.0
		if absf(ds - 0.01) > 1e-5:
			still_back += 1
		out_prev = qs
	t.eq(still_back, 0, "standing after a walk: the pose advances by exactly the sprite's rate (no jump, no step back)")
	var tele_in: float = UnitModels.stride_phase(st, 0.1, 3.6 * h, h, stride)
	t.check(absf(tele_in - fposmod(0.1 + float(st[UnitModels.S_OFF]), 1.0)) < 1e-6, "a jump of more than 3.5 body heights in a frame (a teleport) takes the sprite's rate, not a stride")
	var stc := [5, 0, 0, Vector2.ZERO, -1, Vector3.ZERO, 0, 6, false, -1, 0, 0, 0.0, 0.0, 0.2, Vector2(NAN, 0), 0.0, -2, -1, -1.0]
	t.eq(snappedf(UnitModels.stride_phase(stc, 0.0, 2.0 * h, h, 0.25), 1e-6), snappedf(0.2 + UnitModels.STRIDE_MAX_STEP, 1e-6), "a step of more than STRIDE_MAX_STEP of a cycle is capped (it would alias into running backwards)")
	var st0 := [5, 0, 0, Vector2.ZERO, -1, Vector3.ZERO, 0, 6, false, -1, 0, 0, 0.0, 0.0, -1.0, Vector2(NAN, 0), 0.0, -2, -1, -1.0]
	t.eq(UnitModels.stride_phase(st0, 0.2, -1.0, h, stride), 0.2, "no previous position, never moved: exactly the sprite's phase")
	t.eq(UnitModels.stride_phase(st0, 0.33, 0.0, h, stride), 0.33, "standing, never moved: exactly the sprite's phase")

	# measure_stride reads the VAT: the baked run and walk cycles are strides, a stand is not.
	var um = UnitModels.new()
	if not um.load_unit("brave"):
		um.free()
		t.skipped += 1
		return
	var cr: Dictionary = um.clips["carry_run"]
	var rn: Dictionary = um.clips["run"]
	var sw_cr: float = UnitModels.measure_stride(um._pimg, int(cr["row"]), int(cr["frames"]))
	var sw_rn: float = UnitModels.measure_stride(um._pimg, int(rn["row"]), int(rn["frames"]))
	# carry_run is the v4 Meshy walk (2026-11-18): two real strides a cycle, like
	# the run, where the old in-place jog swept only 0.2-0.4.
	t.check(sw_cr > 1.5 and sw_cr < 2.2, "brave carry_run: the planted foot sweeps %.3f body heights a cycle (hips travel %.3f)" % [sw_cr, float(cr["travel"])])
	t.check(sw_rn > 1.5 and sw_rn < 2.2, "brave run: %.3f body heights a cycle (its `travel` is only the removed root motion, %.3f)" % [sw_rn, float(rn["travel"])])
	var sd: Dictionary = um.clips["stand"]
	t.eq(UnitModels.measure_stride(um._pimg, int(sd["row"]), int(sd["frames"])), 0.0, "a stand is not a stride clip")
	t.check(um._stride[int(rn["row"])] < 0.0 and um._stride[int(cr["row"])] < 0.0 and um._stride[int(sd["row"])] == 0.0, "locomotion clips are measured lazily; others never")

	# The real thing: bank 5 (run) and bank 9 (carry_run) through update(), a person
	# walking 3 cells a second (the sim's laden pace) on the real clocks, at 60 fps.
	var anim = UnitAnimation.new()
	anim.load_animations()
	for bank in [5, 9]:
		for on in [true, false]:
			DrawClock.reset()
			var tc := TurnClock.new()
			tc.start_level()
			var us = UnitSprite.new()
			us._anim = anim
			us.bank = bank
			us.height = 0.58
			var p := {"node": us, "subtype": 2, "kind": "brave", "owner": 0, "gx": 10, "gy": 10, "t": 1.0}
			var u2 := UnitModels.new()
			u2.load_unit("brave")
			u2.stride_on = on
			u2.audit_on = true
			var x := 5.0
			var back2 := 0
			var prev := -1.0
			var cn := "carry_run" if bank == 9 else "run"
			var rowc: int = int((u2.clips[cn] as Dictionary)["row"])
			var nrows: int = int((u2.clips[cn] as Dictionary)["frames"])
			for fr in range(600):
				var dt := 1.0 / 60.0
				for _i in range(tc.frame(dt)):
					tc.begin_input()
					tc.advance_game(0)
					DrawClock.note_turn()
				if DrawClock.advance(dt) > 0:
					us.draw_tick(DrawClock.turned)
				x = wrapf(x + 3.0 * dt, 0.0, 128.0)
				us.position = Vector3(x, 0.0, 20.0)
				u2.update([p], tc.frac())
				var xr: float = float(int(u2._buf[12]) - rowc) + float(u2._buf[14])
				if prev >= 0.0:
					var d := xr - prev
					if d < -0.5 * float(nrows):
						d += float(nrows)
					if d < -1e-4:
						back2 += 1
				prev = xr
			var au: Array = u2.stride_audit.get("brave:" + cn, [0.0, 1.0, 0, 0, 0.0])
			var slide: float = float(au[0]) / maxf(1e-9, float(au[1]))
			if on:
				t.check(absf(slide - 1.0) < 0.05, "bank %d, stride_sync on: the planted foot slides %.3fx the ground speed (target 1.0)" % [bank, slide])
				t.eq(back2, 0, "bank %d, stride_sync on: the pose never steps back while he walks" % bank)
			else:
				t.check(absf(slide - 1.0) > 0.25, "bank %d, stride_sync off: the sprite's timing slides %.3fx (the hazard the key removes)" % [bank, slide])
			us.free()
			u2.free()
	# Standing: the sprite's timing, identical with the key on and off.
	var rows_by := []
	for on in [true, false]:
		DrawClock.reset()
		var tc2 := TurnClock.new()
		tc2.start_level()
		var us2 = UnitSprite.new()
		us2._anim = anim
		us2.bank = 5
		us2.height = 0.58
		us2.position = Vector3(30.0, 0.0, 20.0)
		var p2 := {"node": us2, "subtype": 2, "kind": "brave", "owner": 0, "gx": 10, "gy": 10, "t": 1.0}
		var u3 := UnitModels.new()
		u3.load_unit("brave")
		u3.stride_on = on
		var acc := []
		for _fr in range(240):
			for _i in range(tc2.frame(1.0 / 60.0)):
				tc2.begin_input()
				tc2.advance_game(0)
				DrawClock.note_turn()
			if DrawClock.advance(1.0 / 60.0) > 0:
				us2.draw_tick(DrawClock.turned)
			u3.update([p2], tc2.frac())
			acc.append([u3._buf[12], u3._buf[13], snappedf(u3._buf[14], 1e-5)])
		rows_by.append(acc)
		us2.free()
		u3.free()
	t.check(rows_by[0] == rows_by[1], "standing still: stride_sync on draws exactly the sprite's timing")
	DrawClock.reset()
	um.free()
