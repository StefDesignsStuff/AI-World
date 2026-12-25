extends SceneTree
## Checks real berries (see, pick, eat, grow back) and river water (you get wet and float).
## Run:  godot --headless --fixed-fps 60 --script res://tests/food_water_test.gd

var ok := true
var main: Node3D
var b: AgentBody
var pl: Planet


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	main.physics_world.spawn_plants = false   # branches and vines aren't tested here
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()
	b = main.body
	pl = main.planet
	await frames(30)
	if not OS.get_cmdline_user_args().has("--rivers"):
		await _berries()
	await _rivers()
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


func _berries() -> void:
	var bb: BerryBushes = main.berries
	var near := pl.props_near(b.global_position, 400.0, ["bush"])
	near.sort_custom(func(p, q): return p["xf"].origin.distance_to(b.global_position) < q["xf"].origin.distance_to(b.global_position))
	check(not near.is_empty(), "%d berry bushes within 400 m, nearest %.0f m away" % [near.size(), near[0]["xf"].origin.distance_to(b.global_position)])
	var at: Vector3 = near[0]["xf"].origin
	var up := Planet.up_at(at)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	b.place_at(pl.surface_point((at + side * 6.0).normalized()), -side)
	await frames(90)
	var seen := bb.bunches_near(at, 1.5)
	var solid := SandboxPhysics.objects.filter(func(o): return o.freeze and o.global_position.distance_to(at) < 1.5)
	check(seen.size() == 4 and solid.is_empty(), "from 6 m: %d bunches, %d of them real objects yet" % [seen.size(), solid.size()])
	# Walk up and reach with the real hand.
	b.place_at(pl.surface_point((at + side * 0.75).normalized()), -side)
	b.controls.look = -0.8
	await frames(90)
	var hanging := SandboxPhysics.objects.filter(func(o): return o.freeze and o.global_position.distance_to(at) < 1.5)
	check(hanging.size() == 4, "up close: %d real bunches hang on the bush" % hanging.size())
	var target: SandboxObject = null
	for o in hanging:
		if b.can_reach(1, o.global_position) and (target == null or b.shoulder(1).distance_to(o.global_position) < b.shoulder(1).distance_to(target.global_position)):
			target = o
	if target == null:   # small bush: kneel
		b.controls.crouch = true
		await frames(60)
		for o in hanging:
			if b.can_reach(1, o.global_position):
				target = o
	check(target != null, "a hand can reach a bunch (%s)" % ("kneeling" if b.controls.crouch else "standing"))
	if target == null:
		return
	for i in 30:
		b.controls.hand_target[1] = b.to_eye_space(target.global_position)
		await physics_frame
	b.controls.grab[1] = true
	await frames(5)
	check(b.right.held_object == target and not target.freeze, "grabbing pulls it off")
	b.controls.crouch = false
	b.controls.hand_target[1] = BodyControls.REST[1]
	await frames(60)
	check(is_instance_valid(target) and target.global_position.distance_to(b.right.global_position) < 0.2, "it comes along in the hand")
	check(bb.bunches_near(at, 1.5).size() == 3, "3 bunches left on the bush")
	var bites := 0
	while is_instance_valid(target) and b.right.held_object == target and bites < 40:
		b.controls.eat[1] = true
		bites += 1
		await frames(60)
	check(b.kcal_eaten > 180.0, "eaten in %d bites: %.0f kcal" % [bites, b.kcal_eaten])
	main.sky.time_days += 1.0
	await frames(70)
	check(bb.bunches_near(at, 1.5).size() == 3, "a day later the spot is still empty")
	main.sky.time_days += 1.1
	await frames(70)
	check(bb.bunches_near(at, 1.5).size() == 4, "two days later the bunch has grown back")
	b.controls.reset()
	b.controls.crouch = false


func _rivers() -> void:
	b.pitch = 0.0   # looking down puts the face in the water
	# The quick face lookup agrees with the faces themselves.
	var right := 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for i in 500:
		var fi := rng.randi_range(0, pl._faces.size() / 3 - 1)
		var c := (pl._verts[pl._faces[fi * 3]] * 0.5 + pl._verts[pl._faces[fi * 3 + 1]] * 0.3 + pl._verts[pl._faces[fi * 3 + 2]] * 0.2).normalized()
		right += int(pl.face_at(c) == fi and pl.face_at(c, fi) == fi)
	check(right == 500, "finds the right ground triangle (%d of 500)" % right)
	# Deep river spots well above the sea.
	var floated := 0
	var tried := 0
	var out := 0
	var note := ""
	for fi in range(0, pl._face_wkind.size(), 37):
		if pl._face_wkind[fi] != 2 or pl._face_wlevel[fi] < 5.0:
			continue
		# On the river's centre line (rivers run in a narrow channel inside the face).
		var rv := -1
		for k in 3:
			if pl._vriv[pl._faces[fi * 3 + k]] == 1:
				rv = pl._faces[fi * 3 + k]
		if rv < 0:
			continue
		var mid := pl.surface_point(pl._verts[rv], false)
		if pl.water_at(mid, fi)["depth"] < 1.2:   # deeper than a body can stand in
			continue
		tried += 1
		b.place_at(pl.surface_point(mid.normalized(), false))
		await frames(240)
		var d: float = pl.water_at(b.global_position)["depth"]
		var eyes: float = b.eye_transform().origin.length() - b.global_position.length()
		# Floating, or standing in the shallow edge of the channel: head out either way.
		if (b.in_water or (b.is_on_floor() and d < 1.0)) and d < eyes:
			floated += 1
		else:
			note += " [in_water %s, feet %.2f m under]" % [b.in_water, d]
		# Swim for land: some way out has to exist.
		var start := b.global_position
		for k in 8:
			b.controls.turn = TAU / 8.0
			b.controls.move = Vector2(0, 1)
			b.controls.run = true
			await frames(300)
			if not b.in_water and b.is_on_floor():
				out += 1
				break
			b.global_position = start
		if b.in_water:
			note += " [stuck in river at face %d]" % fi
		b.controls.reset()
		if tried >= 8:
			break
	check(tried > 0 and floated == tried, "rivers: the body floats (or stands) with its head out in %d of %d%s" % [floated, tried, note])
	check(out == tried, "rivers: it can swim or wade out of %d of %d" % [out, tried])
