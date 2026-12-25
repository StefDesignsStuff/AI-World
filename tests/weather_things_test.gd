extends SceneTree
## Rain, wind and lightning on real loose things, on the real planet (~1 min).
## Run:  godot --headless --fixed-fps 60 --script res://tests/weather_things_test.gd

var ok := true


func _initialize() -> void:
	_run.call_deferred()


func _check(good: bool, what: String) -> void:
	print(("PASS  " if good else "FAIL  ") + what)
	ok = ok and good


func _steps(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	Tuning.num("world", "seed", 0)
	for kv in [["world", "use_saved_world", 0], ["world", "subdivisions", 7], ["player", "starter_items", 0],
			["weather", "lightning", 1], ["weather", "floods", 1]]:
		Tuning._cfg.set_value(kv[0], kv[1], kv[2])
	var main: Node3D = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.body == null:
		await process_frame
	await _steps(5)
	var w: Weather = main.weather
	var world: PhysicsSandboxWorld = main.physics_world
	var at: Vector3 = main.body.global_position
	var up := Planet.up_at(at)
	var side := up.cross(Vector3.UP).normalized()
	var ground := func(off: Vector3) -> Vector3: return main.planet.surface_point((at + off).normalized(), false)

	# Rain puts out a fire and soaks wood.
	w.try_weather(1)
	var stick := world.spawn("stick", ground.call(side * 1.5) + up * 0.1, null, up) as SandboxObject
	await _steps(120)
	_check(stick.wetness < 0.05, "clear sky: the stick stays dry")
	stick.hotspot_temp = 900.0
	await _steps(30)
	var lit := stick.burning
	w.try_weather(3)
	var secs := 0
	while stick.burning and secs < 120:
		await _steps(60)
		secs += 1
	_check(lit and is_instance_valid(stick) and not stick.burning, "a storm puts out a burning stick after %d s" % secs)
	_check(stick.wetness > 0.3, "and soaks it (%.2f)" % stick.wetness)

	# Under a roof it stays dry.
	var roof_at: Vector3 = ground.call(side * 4.0) + up * 2.0
	var roof := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = BoxShape3D.new()
	cs.shape.size = Vector3(3, 0.2, 3)
	roof.add_child(cs)
	main.add_child(roof)
	roof.global_position = roof_at
	roof.collision_layer = Planet.TERRAIN_LAYER
	await _steps(3)
	var space := main.get_world_3d().direct_space_state
	_check(Weather.rain_on(roof_at - up * 1.0, space) == 0.0 and Weather.rain_on(roof_at + up * 1.0, space) > 10.0,
			"rain stops at a roof")

	# Wind: carries a falling light thing, hardly a stone; a stone on the ground stays put.
	var drift := {}
	for kind in ["grass_bundle", "stone"]:
		var o := world.spawn(kind, at + up * 12.0 + side * 8.0, null, up) as SandboxObject
		var from := o.global_position
		await _steps(80)
		var d := o.global_position - from
		drift[kind] = (d - up * d.dot(up)).length()
	_check(drift["grass_bundle"] > 1.0 and drift["stone"] < drift["grass_bundle"] * 0.35,
			"storm wind blows falling grass %.1f m aside, a stone %.2f m" % [drift["grass_bundle"], drift["stone"]])
	# On a flat slab, so the lie of the land can't hold it or roll it away.
	var slab := StaticBody3D.new()
	var slab_shape := CollisionShape3D.new()
	slab_shape.shape = BoxShape3D.new()
	slab_shape.shape.size = Vector3(20, 0.5, 20)
	slab.add_child(slab_shape)
	slab.collision_layer = Planet.TERRAIN_LAYER
	main.add_child(slab)
	var blow := Weather.wind_at(at).normalized()
	slab.global_transform = Transform3D(Basis(blow, up, blow.cross(up)), at + up * 15.0)
	await _steps(3)
	var rest := world.spawn("stone", at + up * 15.35, null, up) as SandboxObject
	await _steps(60)
	var lay := rest.global_position
	await _steps(120)
	_check(rest.global_position.distance_to(lay) < 0.05, "a stone on flat ground stays put in a storm")
	rest.linear_velocity = blow * 0.6
	rest.angular_velocity = up.cross(blow) * 10.0
	await _steps(240)
	_check(rest.linear_velocity.length() < 0.05 and rest.global_position.distance_to(lay) < 1.5,
			"and stops again after a nudge (%.2f m)" % rest.global_position.distance_to(lay))
	rest.queue_free()
	slab.queue_free()

	# Rivers: what you wade in rises with the rain.
	var p: Planet = main.planet
	for fi in p._face_wlevel.size():
		if p._face_wkind[fi] == 2 and p._face_wlevel[fi] > 5.0:
			# In the middle of the river (floods thin out towards the far edge of the face).
			var c := Vector3.ZERO
			for k in 3:
				if p._vriv[p._faces[fi * 3 + k]] == 1:
					c = p._verts[p._faces[fi * 3 + k]] * Planet.radius
			w.try_weather(1)
			var dry: float = p.water_at(c)["depth"]
			w.try_weather(3)
			var high: float = p.water_at(c)["depth"]
			_check(high > dry + 1.0, "river %.1f m higher after a storm" % (high - dry))
			break

	# Lightning: hits a tree near people, drops burning branches, lights dry things.
	w.try_weather(1)
	await _steps(5)
	var hits := []
	w.lightning.connect(func(pos, tree): hits.append([pos, tree]))
	var dry_grass := world.spawn("grass_bundle", ground.call(side * 6.0) + up * 0.1, null, up) as SandboxObject
	await _steps(60)
	w.strike([dry_grass.global_position, false])
	await _steps(20)
	_check(not is_instance_valid(dry_grass) or dry_grass.burning, "lightning lights dry grass")
	var before := SandboxPhysics.objects.size()
	w.strike([ground.call(side * 20.0) + up * 9.0, true])
	await _steps(30)
	var burning := 0
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and o.burning:
			burning += 1
	_check(hits.size() == 2 and SandboxPhysics.objects.size() >= before + 3 and burning >= 3, "a struck tree drops burning branches")
	w.try_weather(3)
	hits.clear()
	for i in 1200:   # 100 minutes of storm in 5 s slots
		main.sky.time_days += 5.0 / main.sky.day_seconds
		w._make_lightning()
	_check(hits.size() > 10 and hits.size() < 150, "%d strikes near you in a 100 minute storm" % hits.size())
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
