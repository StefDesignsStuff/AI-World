extends SceneTree
## Checks floods: rivers and lakes spill over low land, end without a wall of water,
## and drain away again; bodies float in, and eyes see, the same water you see.
## Run:  godot --headless --fixed-fps 60 --script res://tests/flood_test.gd

const DRY := 1
const STORM := 3

var ok := true
var main: Node3D
var b: AgentBody
var pl: Planet
var w: Weather
var rng := RandomNumberGenerator.new()


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	Tuning.num("weather", "floods", 0)
	Tuning._cfg.set_value("weather", "floods", 1)
	Tuning._cfg.set_value("weather", "lightning", 0)
	rng.seed = 11
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	main.physics_world.spawn_plants = false
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()
	b = main.body
	pl = main.planet
	w = main.weather
	w.set_process(false)
	await frames(10)
	var bank := _rivers()
	_lakes()
	if bank != Vector3.INF:
		await _in_the_water(bank)
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


func _depth(weather: int, at: Vector3) -> float:
	w.try_weather(weather)
	return pl.water_at(at)["depth"]


func _random_spot(fi: int) -> Vector3:
	var u := rng.randf()
	var v := rng.randf()
	if u + v > 1.0:
		u = 1.0 - u
		v = 1.0 - v
	return _spot(fi, Vector3(1.0 - u - v, u, v))


func _spot(fi: int, at: Vector3) -> Vector3:
	return pl.surface_point((pl._verts[pl._faces[fi * 3]] * at.x + pl._verts[pl._faces[fi * 3 + 1]] * at.y
			+ pl._verts[pl._faces[fi * 3 + 2]] * at.z).normalized(), false)


## Returns a flooded river bank, deep enough to wade in and dry in dry weather.
func _rivers() -> Vector3:
	var rivers := PackedInt32Array()
	for fi in pl._face_wkind.size():
		if pl.is_river_face(fi) and pl._face_wlevel[fi] > 3.0:
			rivers.append(fi)
	var land := 0
	var flooded := 0
	var wall := 0.0
	var bank := Vector3.INF
	for i in 3000:
		var fi := rivers[rng.randi() % rivers.size()]
		var at := _random_spot(fi)
		var far := pl.river_near(fi, at.normalized()).x
		if far < 12.0:
			continue
		var dry := _depth(DRY, at)
		var wet := _depth(STORM, at)
		if dry < 0.0:
			land += 1
			flooded += int(wet > 0.05)
			if bank == Vector3.INF and far < 30.0 and wet > 0.7 and wet < 1.0:
				bank = at
		if far > pl._macro_edge * 0.7:
			wall = maxf(wall, wet - maxf(dry, 0.0) if wet > 0.0 else 0.0)
	var part := 100.0 * flooded / land
	check(part > 8.0 and part < 50.0, "a flood covers %.0f %% of the land beside rivers" % part)
	check(wall < 0.3, "no wall of flood water at the far edge (%.2f m)" % wall)
	check(bank != Vector3.INF, "found a flooded bank")
	return bank


func _lakes() -> void:
	var shore := pl._lake_shore.keys()
	var dry_wet := 0
	var flooded := 0
	var n := 0
	for i in mini(shore.size() * 8, 1500):
		var fi: int = shore[rng.randi() % shore.size()]
		var at := _random_spot(fi)
		n += 1
		dry_wet += int(_depth(DRY, at) > 0.0)
		flooded += int(_depth(STORM, at) > 0.0)
	check(shore.size() > 0 and flooded > dry_wet, "lakes: %d shore faces, %d of %d spots flood, %d wet when dry" % [shore.size(), flooded, n, dry_wet])


func _in_the_water(bank: Vector3) -> void:
	w.try_weather(DRY)
	b.place_at(bank)
	await frames(60)
	# (fine river water is only built near the camera)
	main.camera.set_process(false)
	var cam := Camera3D.new()
	main.add_child(cam)
	cam.global_position = bank + Planet.up_at(bank) * 5.0
	cam.make_current()
	pl.terrain._max_dist = 400.0
	pl.terrain.finish_now()
	check(not b.in_water and pl.water_at(b.global_position)["depth"] < 0.0, "dry weather: the bank is dry land")
	# The water you see (moved the way water.gdshader moves it) against the water you feel.
	w.try_weather(STORM)
	var off := 0
	var tested := 0
	for t in pl.terrain._tiles:
		for c in pl.terrain._tiles[t].get_children():
			var arr: Array = (c as MeshInstance3D).mesh.surface_get_arrays(0)
			var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
			for k in range(0, v.size() - 2, 21):
				var mid := Vector3.ZERO
				for j in 3:
					mid += Planet.risen(v[k + j], uv[k + j].x)
				mid /= 3.0
				var feel := pl.water_at(mid)
				if feel["depth"] > -100.0:
					tested += 1
					off += int(absf(feel["depth"]) > 0.3)
	# (where two river bends are equally near, their water meets in a small step)
	check(tested > 50 and off < tested * 0.02, "the water you see is the water you feel (%d of %d spots off by over 0.3 m)" % [off, tested])
	await frames(120)
	var deep: float = pl.water_at(b.global_position)["depth"]
	check(deep > 0.3 and pl.water_at(b.global_position)["fresh"], "storm: %.2f m of fresh water where the body stands" % deep)
	# Eyes, looking down in front.
	var eye: Vector3 = b.eye_transform().origin
	var up := Planet.up_at(eye)
	var ahead := (-b.global_basis.z - up * 1.5).normalized()
	var senses := AgentSenses.new(b, pl)
	senses._find_near_props(eye, 20.0)
	var seen := senses._cast_water(eye, ahead, 20.0)
	check(not seen.is_empty(), "eyes see the flood")
	if not seen.is_empty():
		var hit: Vector3 = eye + ahead * float(seen["distance"])
		check(absf(pl.water_at(hit)["depth"]) < 0.25, "and see it where it is (%.2f m off)" % absf(pl.water_at(hit)["depth"]))
	b.pitch = -0.5
	var dots := _wet_dots(senses)
	check(dots.x > 200 and dots.y < dots.x / 20, "the dots land on the flood (%d on the water, %d under it)" % [dots.x, dots.y])
	# A river that keeps rising must not make a look slow.
	var slowest := 0.0
	var usual := 0.0
	for i in 20:
		w._high = 0.1 + i * 0.075
		var t0 := Time.get_ticks_usec()
		senses.eyes.look(1000, 15.0)
		var ms := (Time.get_ticks_usec() - t0) / 1000.0
		slowest = maxf(slowest, ms)
		usual += ms / 20.0
	print("      one look while the river rises: %.1f ms, slowest %.1f ms" % [usual, slowest])
	check(usual < 8.0, "looking stays quick while a river rises")
	w._high = Weather.highest_rise()
	w.try_weather(DRY)
	await frames(60)
	check(not b.in_water and pl.water_at(b.global_position)["depth"] < 0.0, "the water drains away again")
	check(senses._cast_water(eye, ahead, 1.8).is_empty(), "and eyes see dry land")
	b.pitch = -0.5
	var dry_dots := _wet_dots(senses)
	check(dry_dots.x < dots.x / 4 and dry_dots.y < 20, "the dots land on the ground again (%d on water, %d under it)" % [dry_dots.x, dry_dots.y])


## One look with 1,000 dots: [on the water, more than a hand deep under it].
func _wet_dots(senses: AgentSenses) -> Vector2i:
	senses.eyes.look(1000, 15.0)
	var n := Vector2i.ZERO
	for i in 1000:
		var p := senses.eyes.point(i)
		if p == Vector3.INF:
			continue
		var deep: float = pl.water_at(p)["depth"]
		if deep > 0.25:
			n.y += 1
		elif deep > -0.1:
			n.x += 1
	return n
