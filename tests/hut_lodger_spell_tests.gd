extends RefCounted
#
# SPELLS AND THE PEOPLE INSIDE A HUT (play report, mission 2, betas 6 and 7:
# "I kill the enemy shaman and destroy building and the mission doesn't end").
#
# FUN_004d80e0 mode 0 takes a man who enters a hut out of his cell's thing list
# (guard-tower.md 2.2), so a scan of the cell never meets him. Ours kept him in
# the cell index, and a Tornado over the hut took him: out of the hut's slots,
# with nothing drawn, alive for ever, so his tribe was never eliminated.
#
# Real code throughout: People, Buildings, Tornado, Victory.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Tornado = preload("res://sim/Tornado.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Constants = preload("res://sim/GameConstants.gd")

const HUT := 1


func run(t) -> void:
	print("\n[spells and the people inside a hut: off the map]")
	var c = Constants.new()
	if not c.load_file():
		print("  (skip: no gamedata/constants.json)")
		return
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 300
	var ppl = People.new(c)
	var bl = Buildings.new(c)
	bl.register(7, "obj145", 60, 60, 0, HUT, 3)
	bl.set_capacity(7, 5)
	var inside: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 60, 60)
	var outside: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 60, 60)
	bl.enter(7, 3, inside)
	t.check(bl.is_lodger(inside), "control: one brave is in the hut")
	t.eq(ppl.at_cell(60, 60).size(), 2, "control: the cell index still holds both")
	t.check(People.off_map(inside) and not People.off_map(outside),
		"the lodger is off the map, the man at the door is not")
	var on: Array = ppl.on_map_at(60, 60)
	t.check(on.size() == 1 and is_same(on[0], outside), "a cell scan meets only the man outside")

	# The two who carry the inside bit and stay linked.
	var tower_man: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 3, 62, 60)
	tower_man["flags"] = int(tower_man["flags"]) | Person.FLAG_IN_BUILDING
	t.check(People.off_map(tower_man), "control: the inside bit alone hides him")
	tower_man["tower"] = 1
	t.check(not People.off_map(tower_man), "a guard tower's man stays on the map")
	tower_man.erase("tower")
	tower_man["yard"] = 9
	t.check(not People.off_map(tower_man), "a yard's worker stays on the map")
	ppl.remove(tower_man)

	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	tor.buildings = bl
	tor._scan({"id": 1, "owner": 0, "x": 60 * 512 + 256, "y": 60 * 512 + 256}, Vector2i(60, 60))
	t.eq(int(outside["state"]), Tornado.STATE_WHIRLWIND, "the funnel takes the man outside")
	t.check(int(inside["state"]) != Tornado.STATE_WHIRLWIND and not tor.victims.has(inside),
		"...and never the one in the hut")
	t.check(bl.is_lodger(inside) and int(bl.items[7]["occupants"]) == 1, "...who keeps his bed")
	t.eq(ppl.erupt(60, 60, 0, 1, 0) if int(outside["flags"]) & Person.FLAG_DIE == 0 else 0, 1,
		"an eruption counts only the man outside")
	t.eq(int(inside["flags"]) & Person.FLAG_DIE, 0, "...and leaves the lodger to his hut's fate")

	# The hut itself knocked to nothing: everyone inside is put out
	# (FUN_00403860, 0x4038a6), before the record goes.
	var hits := 0
	while bl.items.has(7) and int(bl.items[7]["state"]) != Buildings.STATE_GONE and hits < 50:
		bl.tornado_hit(7, 0)
		hits += 1
	var put_out: Array = []
	var order: Array = []
	for e in bl.turn(w):
		order.append(String(e["kind"]))
		if String(e["kind"]) == "eject":
			put_out.append_array(e["people"])
	t.check(not bl.items.has(7), "control: the funnel's hits destroyed the hut")
	t.check(put_out.size() == 1 and is_same(put_out[0], inside), "its lodger is put out")
	t.check(order.find("eject") >= 0 and order.find("eject") < order.find("destroyed"),
		"...before the building is reported destroyed")
	t.check(not bl.is_lodger(inside) and not People.off_map(inside), "...and is on the map again")
