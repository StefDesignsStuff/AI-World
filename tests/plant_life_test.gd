extends SceneTree
## Checks living plants: seeds (dropped, pooped), growing up to a bush with berries, tired
## soil, gaps that grow back, saving, and what 100 times more plants cost.
## Run:  godot --headless --fixed-fps 60 --script res://tests/plant_life_test.gd

var ok := true
var main: Node3D
var b: AgentBody
var pl: Planet
var life: PlantLife


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func frames(n: int) -> void:
	for i in n:
		await physics_frame


## Lets days pass for the plants only.
func days(n: float, step := 0.25) -> void:
	for i in int(n / step):
		main.sky.time_days += step
		for p in life.plants.duplicate():
			life.grow(p)


## A free spot for a bush near the body.
func free_spot() -> Vector3:
	var up := b.up_dir()
	for i in 400:
		var at := pl.surface_point((b.global_position + b.heading.rotated(up, i * 2.4) * (4.0 + i * i * 0.01)).normalized(), false)
		if pl.props_near(at, 4.5, ["bush"]).is_empty() and pl.water_at(at)["depth"] <= 0.0 and life.fertility(at) > 0.5:
			return at
	return Vector3.ZERO


func _run() -> void:
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	main.physics_world.spawn_plants = false
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()
	b = main.body
	pl = main.planet
	life = main.life
	life.set_physics_process(false)   # only what the test asks for
	await frames(60)
	_go_to_rainforest()
	await frames(60)
	await _seeds()
	await _poop()
	_soil()
	_gaps()
	await _save()
	_cost()
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


## Warm and wet, where plants grow best.
func _go_to_rainforest() -> void:
	for fi in range(0, pl._face_biome.size(), 97):
		var at := pl._vpos(pl._faces[fi * 3])
		if pl._face_biome[fi] == Planet.Biome.JUNGLE and absf(at.normalized().y) < 0.3 and pl._forest_depth(pl._faces[fi * 3]) >= 1.0:
			b.place_at(pl.surface_point(at.normalized()), b.heading)
			return


func _seeds() -> void:
	var at := free_spot()
	check(at != Vector3.ZERO, "found a free spot (land here: %s)" % Planet.BIOME_NAMES[pl._face_biome[pl.face_at(at.normalized())]])
	var up := Planet.up_at(at)
	b.place_at(pl.surface_point((at + b.heading * 2.0).normalized()), -b.heading)
	var p := life.plant_bush(at)
	check(p != null and pl.props_near(at, 1.0, ["bush"]).is_empty(), "a seed in the ground can't be seen")
	days(3.0)
	var young := pl.props_near(at, 1.0, ["bush"])
	check(young.size() == 1 and young[0].growth < 1.0, "after 3 days a young bush of %.0f%%" % (young[0].growth * 100.0 if young.size() else 0.0))
	check(young.size() == 1 and young[0].xf.basis.get_scale().x < p.xf.basis.get_scale().x * 0.8, "it is smaller than a grown one")
	await frames(80)
	check(main.berries.bunches_near(at, 1.5).is_empty(), "no berries on it yet")
	check(life.plant_bush(at + b.heading * 0.5) == null, "no room for another one right beside it")
	var t := 3.0
	while p.growth < 1.0 and t < 60.0:
		days(1.0)
		t += 1.0
	check(t < 30.0, "grown up after %.0f days" % t)
	await frames(80)
	check(main.berries.bunches_near(at, 1.5).size() == 4, "now it carries %d bunches" % main.berries.bunches_near(at, 1.5).size())
	var sea := -1
	for fi in range(0, pl._face_biome.size(), 101):
		if pl._face_biome[fi] == Planet.Biome.OCEAN:
			sea = fi
			break
	check(life.plant_bush(pl._vpos(pl._faces[sea * 3])) == null, "nothing sprouts in the sea")
	days(130.0, 1.0)
	check(not life.plants.has(p), "an old bush dies")
	# Dropped berries: many bunches, spread out by hand.
	var n := 0
	for i in 200:
		var spot := pl.surface_point((at + b.heading.rotated(up, i * 2.4) * (3.0 + i * 0.25)).normalized(), false)
		var before := life.plants.size()
		life.fruit_rotted(spot)
		n += life.plants.size() - before
	check(n > 5 and n < 400, "200 rotten bunches around here made %d new bushes" % n)
	life.clear()


func _poop() -> void:
	b.place_at(free_spot(), b.heading)
	await frames(60)
	b.gut = {"day": life.today(), "fruit_kg": 0.4}
	life._digest()
	check(not b.gut.is_empty(), "eaten berries stay inside for a while")
	main.sky.time_days += 0.6
	life._digest()
	var dung := SandboxPhysics.objects.filter(func(o): return o.mat.name == "dung")
	check(b.gut.is_empty() and dung.size() == 1 and life._rotting[-1][3] == 4, "half a day later: poop with %d seeds in it" % life._rotting[-1][3])
	await frames(60)
	var at: Vector3 = dung[0].global_position
	check(at.distance_to(b.global_position) < 1.5, "it lies behind the body")
	main.sky.time_days += 2.0
	life._rot()
	await frames(3)
	check(not is_instance_valid(dung[0]) and life.soil_at(at) > 1.2, "it rots and the soil gets better (%.2f)" % life.soil_at(at))
	life.clear()


func _soil() -> void:
	var at := b.global_position
	var first := life.harvest(at)
	for i in 12:
		life.harvest(at)
	var tired := life.harvest(at)
	check(first == 1.0 and tired < 0.4, "after 13 bunches at once, berries grow back at %.0f%% speed" % (tired * 100.0))
	life.change_soil(at, 0.6)
	check(life.harvest(at) > tired * 2.0, "dung and ash help")
	main.sky.time_days += 25.0
	check(is_equal_approx(life.soil_at(at), 1.0), "a rest brings the soil back")
	life._forget_rested_soil()
	check(life._soil.is_empty(), "rested soil is forgotten")


func _gaps() -> void:
	var trees := pl.props_near(b.global_position, 80.0, PlantLife.TREES)
	check(trees.size() > 2, "%d trees around" % trees.size())
	var names := func(): return pl.props_near(b.global_position, 80.0, []).map(func(e): return [e.index, e.species]).filter(func(e): return e[0] < PlantLife.FIRST_ID)
	var before: Array = names.call()
	var e: Dictionary = trees[0]
	var at: Vector3 = e.xf.origin
	var t0 := Time.get_ticks_usec()
	check(life.fell(e), "a tree comes down (%.1f ms)" % ((Time.get_ticks_usec() - t0) / 1000.0))
	var after: Array = names.call()
	before.erase([e.index, e.species])
	check(after == before, "only that tree is gone, the others keep their kind")
	days(8.0)
	var stage1 := pl.props_near(at, 3.0, ["fern", "moss"]).filter(func(x): return x.has("growth"))
	check(not stage1.is_empty() and pl.props_near(at, 0.5, [e.type]).is_empty(), "after 8 days: %d ferns or moss, no tree" % stage1.size())
	days(30.0)
	var young := pl.props_near(at, 0.5, [e.type])
	check(young.size() == 1 and young[0].get("growth", 1.0) < 1.0, "after 38 days: a young tree of %.0f%%" % (young[0].get("growth", 1.0) * 100.0 if young.size() else 0.0))
	days(400.0, 2.0)
	young = pl.props_near(at, 0.5, [e.type])
	check(young.size() == 1 and young[0].index == e.index and pl._gaps.is_empty(), "in the end the old tree stands there again and nothing is left to remember")
	check(life.plants.is_empty(), "the ferns and the bush are gone")


func _save() -> void:
	var at := free_spot()
	var p := life.plant_bush(at)
	days(4.0)
	life.change_soil(at, -0.5)
	var tree: Dictionary = pl.props_near(b.global_position, 80.0, PlantLife.TREES)[0]
	life.fell(tree)
	var n := life.plants.size()
	var growth := p.growth
	var soil := life.soil_at(at)
	var path := "user://plant_life_test.planet"
	check(pl.save_world(path) == OK, "saved")
	await main.load_or_generate(path)
	life = main.life
	b = main.body
	life.set_physics_process(false)
	check(life.plants.size() == n and is_equal_approx(life.plants[0].growth, growth) and absf(life.soil_at(at) - soil) < 0.06,
			"loaded again: %d plants, soil %.2f" % [life.plants.size(), life.soil_at(at)])
	check(pl._gaps.size() == 1, "the gap is still there")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	# The world editor: raising the ground takes the young plants along.
	pl.edit_height(at, 60.0, 3.0, "raise")
	var moved := life.plants.filter(func(q): return q.type == "bush" and q.xf.origin.normalized().distance_to(at.normalized()) * pl.radius < 1.0)
	check(moved.size() == 1 and absf(moved[0].xf.origin.length() + 0.15 - pl.surface_point(at.normalized(), false).length()) < 0.01, "plants move with edited ground")
	life.clear()
	pl._gaps.clear()


func _cost() -> void:
	b.place_at(pl.surface_point(b.global_position.normalized()), b.heading)
	var up := b.up_dir()
	for i in 3000:
		var p := PlantLife.Plant.new()
		p.species = "berry_bush"
		p.xf = life._standing(b.global_position + b.heading.rotated(up, i * 2.4) * sqrt(i) * 4.0, 0.0, 1.0)
		p.face = 0
		p.growth = 0.5
		life._add(p)
	var t0 := Time.get_ticks_usec()
	for i in 20:
		life._timer = 0.0
		main.sky.time_days += 0.0001
		life._physics_process(0.1)
	var tick := (Time.get_ticks_usec() - t0) / 20000.0
	t0 = Time.get_ticks_usec()
	for i in 20:
		life.near(b.global_position, 35.0)
	var look := (Time.get_ticks_usec() - t0) / 20000.0
	check(tick < 20.0, "3000 plants: %.2f ms per second for growing, %.2f ms per look around" % [tick, look])
