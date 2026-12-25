extends SceneTree
## Physics steps per second (the project setting; tests time themselves by it).
var HZ := float(Engine.physics_ticks_per_second)
## Headless check of the body / human test player on the real planet.
## Drives the body through BodyControls (exactly what the keyboard or a brain does).
## Run:  godot --headless --fixed-fps 60 --script res://tests/player_test.gd
## One test:  ... -- --only=fire

var main: Node3D
var b: AgentBody
var ok := true
var only := ""


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
		if a.begins_with("--hz="):
			SandboxPhysics.fixed_step_rate = int(a.substr(5))
			Engine.physics_ticks_per_second = SandboxPhysics.fixed_step_rate
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func frames(n: int) -> void:
	for _i in n:
		await physics_frame


func secs(s: float) -> void:
	var t := 0.0
	while t < s:
		await physics_frame
		t += 1.0 / float(Engine.physics_ticks_per_second)


func ground_gap() -> float:
	var g: Vector3 = main.planet.surface_point(b.global_position.normalized(), false)
	return b.global_position.length() - g.length()


func _run() -> void:
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()   # stop the keyboard from writing controls; the test drives the body
	b = main.body
	await secs(2.0)
	for t in ["stand", "walk", "tree", "pile", "treehit", "grab", "eat", "fire", "knot", "underground", "swim"]:
		if only == "" or only == t:
			await call("test_" + t)
			b.controls.reset()
			b.controls.crouch = false
			b.controls.hand_target = [BodyControls.REST[0], BodyControls.REST[1]]
			for h in b.hands:
				h.release()
			await secs(1.0)
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


func test_stand() -> void:
	check(b.is_on_floor(), "body stands on the ground after spawning")
	check(absf(ground_gap()) < 0.3, "feet on the ground (gap %.2f m)" % ground_gap())
	var up := b.up_dir()
	check(b.global_basis.y.dot(up) > 0.99, "body stands upright on the round planet")


func test_walk() -> void:
	var start := b.global_position
	b.controls.move = Vector2(0, 1)
	await secs(3.0)
	b.controls.move = Vector2.ZERO
	var d := b.global_position.distance_to(start)
	check(d > 3.0, "walked forward %.1f m in 3 s" % d)
	await secs(0.5)
	check(b.is_on_floor() and absf(ground_gap()) < 0.4, "still on the ground after walking (gap %.2f)" % ground_gap())
	var h0 := b.heading
	b.controls.turn = PI / 2.0
	await frames(1)
	check(absf(b.heading.dot(h0)) < 0.05, "turned 90 degrees")
	b.controls.jump = true
	var r0 := b.global_position.length()
	await secs(0.25)
	check(b.global_position.length() - r0 > 0.3, "jumped (%.2f m up)" % (b.global_position.length() - r0))
	await secs(1.5)
	check(b.is_on_floor(), "landed again")


## Walk straight at a tree: the trunk stops you.
func test_tree() -> void:
	var pl: Planet = main.planet
	var best := {}
	var best_d := INF
	for e in pl.props_near(b.global_position, 120.0, ["tree", "pine", "jungle", "spruce", "birch"]):
		var d: float = e.xf.origin.distance_to(b.global_position)
		if d < best_d:
			best_d = d
			best = e
	check(not best.is_empty(), "found a tree (%.0f m away)" % best_d)
	if best.is_empty():
		return
	var trunk: Vector3 = best.xf.origin
	var info: Dictionary = pl._collider_for(Planet.PROP_TYPES.find(best.type))
	print("      trunk radius %.2f m, collision height %.1f m" % [info["r"], info["h"]])
	var up := Planet.up_at(trunk)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	var start: Vector3 = pl.surface_point((trunk + side * 3.0).normalized(), false)
	b.place_at(start, trunk - start)
	await secs(0.5)
	b.controls.move = Vector2(0, 1)
	await secs(3.0)
	b.controls.move = Vector2.ZERO
	var rel := b.global_position - trunk
	var flat := (rel - up * rel.dot(up)).length()
	check(flat > info["r"] + 0.15, "walking into a tree stops at the trunk (%.2f m from its centre)" % flat)
	main.move_body_to_new_spot()
	await secs(1.0)


## Kneel, reach to a stick on the ground, grab it, carry it, throw it.
func test_grab() -> void:
	b.controls.crouch = true
	b.controls.look = -0.9   # look down at it
	await secs(1.0)
	check(b.crouching, "kneeling")
	var up := b.up_dir()
	var spot: Vector3 = main.planet.surface_point((b.global_position + b.heading * 0.65).normalized(), false)
	var stick: SandboxObject = main.physics_world.spawn("stick", spot + up * 0.05, null, up)
	# Lying across in front of us.
	stick.global_basis = Basis(b.heading, b.heading.cross(up).normalized(), -up).orthonormalized()
	await secs(1.0)
	var target := stick.global_position
	var inv := b.global_transform.affine_inverse()
	print("      stick local %s  spawned at %s  shoulder local %s  stance %.2f" % [inv * target, inv * (spot + up * 0.05), inv * b.shoulder(1), b._stance])
	check(b.can_reach(1, target), "a stick on the ground is in reach when kneeling (shoulder %.2f m away, pitch %.2f)" % [b.shoulder(1).distance_to(target), b.pitch])
	b.controls.hand_target[1] = b.to_eye_space(target)
	await secs(0.5)
	b.controls.grab[1] = true
	await frames(2)
	check(b.right.held_object == stick, "right hand grabbed the stick")
	b.controls.crouch = false
	b.controls.look = 0.9
	b.controls.hand_target[1] = BodyControls.REST[1]
	await secs(1.0)
	var lifted := stick.global_position.length() - spot.length()
	print("      still held: %s, stick %.2f m from hand" % [b.right.held_object == stick, stick.global_position.distance_to(b.right.global_position)])
	check(lifted > 0.6, "lifted the stick off the ground (%.2f m up)" % lifted)
	b.controls.move = Vector2(0, 1)
	await secs(2.0)
	b.controls.move = Vector2.ZERO
	check(b.right.held_object == stick and stick.global_position.distance_to(b.right.global_position) < 0.5, "carried it while walking")
	b.controls.throw[1] = 1.0
	await frames(1)
	check(not b.right.is_holding(), "let go when throwing")
	await secs(1.0)
	var away := stick.global_position.distance_to(b.global_position)
	check(away > 3.0, "the throw sent it %.1f m away" % away)


func test_eat() -> void:
	var up := b.up_dir()
	var berry: SandboxObject = main.physics_world.spawn("berry", b.left.global_position, null, up)
	await frames(1)
	b.controls.grab[0] = true
	await frames(2)
	check(b.left.held_object == berry, "left hand grabbed a berry")
	var before := b.kcal_eaten
	b.controls.eat[0] = true
	await secs(1.2)
	check(b.kcal_eaten > before, "ate the berry (+%.1f kcal)" % (b.kcal_eaten - before))
	check(not is_instance_valid(berry) or berry.is_queued_for_deletion(), "the berry is gone")
	var stone: SandboxObject = main.physics_world.spawn("stone", b.left.global_position, null, up)
	await frames(1)
	b.controls.grab[0] = true
	await frames(2)
	var k := b.kcal_eaten
	b.controls.eat[0] = true
	await secs(1.2)
	check(b.kcal_eaten == k and is_instance_valid(stone), "biting a stone gives nothing and the stone stays")


## Fire plough by hand: kneel, hold a stick upright on a dry board, press and rub.
func test_fire() -> void:
	# Start on flat ground: the fine 150 km ground has slopes everywhere.
	main.move_body_to_new_spot()
	await secs(1.0)
	Weather.now.try_weather(Weather.TRY.find("clear"))   # damp wood doesn't light, and it may rain here
	await clear_loose_items()
	b.controls.crouch = true
	await secs(1.0)
	var up := b.up_dir()
	var side := b.heading.cross(up).normalized()
	var spot: Vector3 = main.planet.surface_point((b.global_position + b.heading * 0.45).normalized(), false)
	var board: SandboxObject = main.physics_world.spawn("board", spot + up * 0.04, null, up)
	board.global_basis = Basis(side, up, side.cross(up)).orthonormalized()
	await secs(1.5)
	var top := board.global_position + up * 0.02
	# The left hand holds the board down at one end. A loose board slides
	# away under a firm rub, like a real one would.
	b.controls.hand_target[0] = b.to_eye_space(top - side * 0.22)
	await secs(0.6)
	b.controls.grab[0] = true
	await frames(2)
	b.controls.grab[0] = false
	check(b.left.held_object == board, "left hand holds the board down")
	var grip := top + up * 0.62
	b.controls.hand_target[1] = b.to_eye_space(grip)
	await secs(0.6)
	check(b.hand_at_target(1), "hand reaches above the board")
	var stick: SandboxObject = main.physics_world.spawn("stick", top + up * 0.36, null, up)
	stick.global_basis = Basis(side, up, side.cross(up)).orthonormalized()
	await frames(1)
	b.controls.grab[1] = true
	await frames(2)
	check(b.right.held_object == stick, "holding the stick upright on the board")
	var base := b.to_eye_space(grip)
	var t := 0.0
	var peak := 0.0
	var lit := false
	while t < 70.0:
		# Same motion as holding R + F in game: fast sideways rubbing, pressing down.
		b.controls.hand_target[1] = base + Vector3(sin(t * TAU * 3.0) * 0.12, 0, 0)
		b.controls.press[1] = 0.15
		b.controls.press[0] = 0.15
		await physics_frame
		t += 1.0 / float(Engine.physics_ticks_per_second)
		if not is_instance_valid(stick) or not is_instance_valid(board):
			break
		peak = maxf(peak, maxf(stick.hotspot_temp, board.hotspot_temp))
		if stick.burning or board.burning:
			lit = true
			break
	check(lit, "rubbing by hand lit a fire (rub spot peak %.0f C after %.0f s)" % [peak, t])
	var felt: float = b.right.felt_temperature()
	print("      right hand feels %.0f C" % felt)


## Tie a vine around a held stick by hand (same motion as holding K).
func test_knot() -> void:
	var up := b.up_dir()
	var p: HumanPlayer = main.player
	# Right hand in front of the chest, holding a stick that points to the left.
	b.controls.hand_target[1] = Vector3(0.12, -0.3, -0.38)
	b.controls.hand_target[0] = Vector3(-0.15, -0.3, -0.38)
	await secs(0.6)
	var grip := b.right.global_position
	var fwd := b.eye_forward()
	fwd = (fwd - up * fwd.dot(up)).normalized()
	var dir := (fwd - fwd.cross(up).normalized() * 1.5).normalized()
	var stick: SandboxObject = main.physics_world.spawn("green_stick", grip + dir * 0.38, null, up)
	var side := dir.cross(up).normalized()
	stick.global_basis = Basis(side, dir, side.cross(dir)).orthonormalized()
	await frames(1)
	b.controls.grab[1] = true
	await frames(2)
	check(b.right.held_object == stick, "holding a green stick")
	var a: Vector3 = b.left.global_position
	var vine := FlexBody.create("vine", a, a - up * 1.4, 0.012, 80)
	main.physics_world.add_child(vine)
	await frames(1)
	b.controls.grab[0] = true
	await frames(2)
	check(b.left.held_flex == vine, "left hand holds the vine end")
	var ang := 0.0
	var t := 0.0
	while t < 8.0 and vine.locks.is_empty():
		ang += 3.5 / float(Engine.physics_ticks_per_second)
		b.controls.hand_target[0] = p.wind_target(ang)
		await physics_frame
		t += 1.0 / float(Engine.physics_ticks_per_second)
	var nc := 0
	for i in vine.count():
		if vine.contact_body[i] == stick:
			nc += 1
	print("      after winding: %d rope bits touch the stick" % nc)
	b.controls.hand_target[0] = b.to_eye_space(b.left.global_position)
	await secs(1.0)
	# Tug the end to snug it, then let go.
	b.controls.hand_target[0] = BodyControls.REST[0] + Vector3(-0.2, 0, 0)
	await secs(1.0)
	b.controls.drop[0] = true
	await secs(1.5)
	print("      knot after %.1f s of winding: %d locks" % [t, vine.locks.size()])
	check(vine.locks.size() > 0, "winding a vine by hand made a friction knot, and it stays after letting go")
	b.controls.drop[1] = true


## Safety net (physics_sandbox_world.gd _catch_fallen): a stone that ends up
## under the ground comes back on top. And with the world at 30 steps a second,
## a stone thrown hard down at the ground doesn't go through it.
func test_underground() -> void:
	var up := b.up_dir()
	var spot: Vector3 = main.planet.surface_point((b.global_position + b.heading * 2.0).normalized(), false)
	var buried: SandboxObject = main.physics_world.spawn("stone", spot - up * 3.0, null, up)
	await secs(2.5)
	var g: Vector3 = main.planet.surface_point(buried.global_position.normalized(), false)
	var h := buried.global_position.length() - g.length()
	check(h > -0.3 and h < 1.0, "a stone 3 m under the ground comes back on top (%.2f m above it)" % h)
	var thrown: SandboxObject = main.physics_world.spawn("stone", spot + up * 2.0 + b.heading * 0.5, null, up)
	await frames(1)
	thrown.integrity = 1e9   # don't let it shatter: this checks the ground, not the stone
	thrown.linear_velocity = -up * 40.0
	var lowest := 99.0
	var tt := 0.0
	while tt < 1.0:
		await physics_frame
		tt += 1.0 / float(Engine.physics_ticks_per_second)
		var gg: Vector3 = main.planet.surface_point(thrown.global_position.normalized(), false)
		lowest = minf(lowest, thrown.global_position.length() - gg.length())
	var gt: Vector3 = main.planet.surface_point(thrown.global_position.normalized(), false)
	var ht := thrown.global_position.length() - gt.length()
	check(ht > -0.3 and ht < 3.0, "a stone thrown down at 40 m/s at %d steps/s stays on top of the ground (%.2f m, lowest %.2f m)" % [Engine.physics_ticks_per_second, ht, lowest])
	buried.queue_free()
	thrown.queue_free()


func test_swim() -> void:
	# Find the sea and drop the body in it.
	var sea := Vector3.ZERO
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for _i in 400:
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.5, 0.5), rng.randf_range(-1, 1)).normalized()
		var g: Vector3 = main.planet.surface_point(d, false)
		if g.length() < Planet.radius - 8.0:
			sea = d * Planet.radius
			break
	check(sea != Vector3.ZERO, "found deep water")
	b.place_at(sea)
	await secs(6.0)
	var depth := Planet.radius - b.global_position.length()
	check(b.in_water, "body is in the water")
	check(depth < b.height and depth > 0.3, "floats with the head out (feet %.2f m under the surface)" % depth)
	var start := b.global_position
	b.controls.move = Vector2(0, 1)
	await secs(3.0)
	b.controls.move = Vector2.ZERO
	check(b.global_position.distance_to(start) > 1.5, "swam %.1f m" % b.global_position.distance_to(start))
	main.move_body_to_new_spot()
	await secs(1.0)


## Removes the starter pile and leftovers so a test starts on bare ground
## (otherwise the new board can land on a stick from the pile).
func clear_loose_items() -> void:
	for n in main.physics_world.find_children("*", "SandboxObject", true, false):
		n.queue_free()
	await secs(0.2)


## Turns the body to the direction where the ground ahead is flattest, so the
## pile isn't laid down a hillside (where round things just roll away).
func face_flattest_way(reach: float) -> void:
	var up := b.up_dir()
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	var best_dir := b.heading
	var best_bump := INF
	for k in 16:
		var d := side.rotated(up, TAU * k / 16.0)
		var bump := 0.0
		for j in range(1, 11):
			var q: Vector3 = main.planet.surface_point((b.global_position + d * reach * j / 10.0).normalized(), false)
			bump = maxf(bump, absf(q.length() - b.global_position.length()))
		if bump < best_bump:
			best_bump = bump
			best_dir = d
	print("      flattest way ahead: ground within %.2f m over %.0f m" % [best_bump, reach])
	b.place_at(main.planet.surface_point(b.global_position.normalized(), false), best_dir)
	await secs(1.0)


## Walk straight through a row of every kind of item lying on the terrain.
## Nothing may fall into the ground, get flung, or stop or launch the body.
func test_pile() -> void:
	await clear_loose_items()
	await face_flattest_way(5.0)
	var up := b.up_dir()
	var pw: PhysicsSandboxWorld = main.physics_world
	var things: Array = []
	var kinds := ["stick", "green_stick", "log", "stone", "flint", "grass_bundle", "leaf", "resin", "mud", "bone", "board", "berry"]
	for i in kinds.size():
		var at: Vector3 = main.planet.surface_point((b.global_position + b.heading * (1.0 + i * 0.35) + up * 0.3).normalized(), false)
		var o: SandboxObject = pw.spawn(kinds[i], at + up * 0.25, null, up)
		# Lying across the path, the way they'd fall.
		var across := b.heading.cross(up).normalized()
		o.global_basis = Basis(b.heading, across, b.heading.cross(across)).orthonormalized()
		things.append(o)
	await secs(3.0)
	var sunk := []
	for o in things:
		if is_instance_valid(o):
			var g: Vector3 = main.planet.surface_point(o.global_position.normalized(), false)
			if o.global_position.length() < g.length() - 0.05:
				sunk.append(o.name)
	check(sunk.is_empty(), "items dropped on the terrain stay on top %s" % [sunk])
	var start := b.global_position
	var top := 0.0
	var worst_gap := 0.0
	b.controls.move = Vector2(0, 1)
	var tw := 0.0
	while tw < 4.0:   # game seconds, whatever the step rate
		await physics_frame
		tw += 1.0 / float(Engine.physics_ticks_per_second)
		for o in things:
			if is_instance_valid(o):
				top = maxf(top, o.linear_velocity.length())
		worst_gap = maxf(worst_gap, ground_gap())
	b.controls.move = Vector2.ZERO
	var walked := (b.global_position - start).length()
	check(walked > 3.0, "walked through the pile (%.1f m in 4 s)" % walked)
	# Climbing over a log lying across the path lifts the body 0.3 to 0.5 m at a
	# fixed 60 and with the changing step rate alike (measured 25 Dec); a real
	# launch throws it metres up. 0.45 failed now and then at both rates.
	check(worst_gap < 0.6, "the pile doesn't launch the body (highest %.2f m above ground)" % worst_gap)
	check(top < 6.0, "walking doesn't fling things (fastest %.1f m/s)" % top)
	var lost := 0
	for o in things:
		if is_instance_valid(o):
			var g: Vector3 = main.planet.surface_point(o.global_position.normalized(), false)
			if o.global_position.length() < g.length() - 0.05:
				lost += 1
			o.queue_free()
	check(lost == 0, "nothing was trodden into the ground (%d)" % lost)
	main.move_body_to_new_spot()
	await secs(1.0)


## Throw things hard at a real tree trunk: they bounce off, none goes through.
func test_treehit() -> void:
	var pl: Planet = main.planet
	var best := {}
	var best_d := INF
	for e in pl.props_near(b.global_position, 120.0, ["tree", "pine", "jungle", "spruce", "birch"]):
		var d: float = e.xf.origin.distance_to(b.global_position)
		if d < best_d:
			best_d = d
			best = e
	if best.is_empty():
		check(false, "a tree to throw things at")
		return
	var trunk: Vector3 = best.xf.origin
	var info: Dictionary = pl._collider_for(Planet.PROP_TYPES.find(best.type))
	var up := Planet.up_at(trunk)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	var through := []
	for k in ["stone", "flint", "stick", "bone", "berry", "resin", "mud"]:
		var from := trunk + up * 1.0 + side * 2.0
		var o: SandboxObject = main.physics_world.spawn(k, from, null, up)
		o.linear_velocity = -side * 25.0
		await secs(0.5)
		if is_instance_valid(o):
			var rel := o.global_position - trunk
			if rel.dot(side) < -info["r"] - 0.05 and (rel - side * rel.dot(side) - up * rel.dot(up)).length() < info["r"]:
				through.append(k)
			o.queue_free()
	check(through.is_empty(), "things thrown at 25 m/s bounce off a tree trunk %s" % [through])
