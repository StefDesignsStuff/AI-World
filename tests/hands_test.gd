extends SceneTree
## Headless check of the player's own hand control (HumanPlayer): each hand moves
## alone, stays put when you look around, turns, grabs in place, and is handed
## back to brains in eye space.
## Run:  godot --headless --fixed-fps 60 --script res://tests/hands_test.gd

var main: Node3D
var b: AgentBody
var p: HumanPlayer
var ok := true


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func secs(s: float) -> void:
	var t := 0.0
	while t < s:
		await physics_frame
		t += 1.0 / float(Engine.physics_ticks_per_second)


func at(i: int) -> Vector3:
	return b.hip_transform().affine_inverse() * b.hand_world(i)


func drag(i: int, d: Vector3, twist := false) -> void:
	p._hand_button(i, true)
	for _k in 20:
		p._mouse_to_hands(d / 20.0, twist)
		await physics_frame
	p._hand_button(i, false)
	await secs(0.4)


func click(i: int) -> void:
	p._hand_button(i, true)
	await physics_frame
	p._hand_button(i, false)


func _run() -> void:
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.body == null or main.planet.building:
		await process_frame
	b = main.body
	p = main.player
	if not p.active:
		p.set_active(true)
	await secs(2.0)

	var l0 := at(0)
	var r0 := at(1)
	check(l0.distance_to(p._rest_pose(0)) < 0.03, "hands start at rest")
	var pitch0 := b.pitch
	await drag(0, Vector3(-60, 150, 0))
	var l1 := at(0)
	check(l1.y - l0.y > 0.2 and l1.x < l0.x - 0.05, "left hand moved up and left (%s)" % (l1 - l0))
	check(at(1).distance_to(r0) < 0.02, "right hand stayed where it was")
	check(absf(b.pitch - pitch0) < 0.001, "the view did not move")
	check(not p._mouse_to_hands(Vector3(50, 0, 0), false), "button let go: the mouse moves the view again")

	b.controls.look = 0.8
	await secs(0.5)
	check(at(0).distance_to(l1) < 0.03 and at(1).distance_to(r0) < 0.03, "looking up leaves both hands in place")
	b.controls.look = -1.2
	await secs(0.5)
	check(at(0).distance_to(l1) < 0.03, "looking down too (%.3f m)" % at(0).distance_to(l1))
	b.controls.look = 0.4
	await secs(0.5)

	await drag(1, Vector3(0, 3000, 0))
	var top := at(1)
	await drag(1, Vector3(0, -50, 0))
	check(top.y - at(1).y > 0.05, "no dead zone after pushing against arm's length")

	# Put the right hand somewhere, a stick appears there, close the hand on it.
	p._rest_hand(1)
	await secs(0.3)
	await drag(1, Vector3(0, 100, -50))
	var stick: SandboxObject = main.physics_world.spawn("stick", b.hand_world(1), null, b.up_dir())
	await physics_frame
	await click(1)
	await secs(0.1)
	check(b.right.held_object == stick, "a click closes the hand on what it touches")
	var held_at := at(1)
	await secs(0.5)
	check(at(1).distance_to(held_at) < 0.03, "and the hand stays there")
	var axis := b.global_basis.inverse() * stick.long_axis_global()
	await drag(1, Vector3(0, 0, 200), true)
	await secs(0.5)
	var axis2 := b.global_basis.inverse() * stick.long_axis_global()
	check(axis.angle_to(axis2) > 0.4, "turning the hand turns the stick (%.0f deg)" % rad_to_deg(axis.angle_to(axis2)))
	await drag(1, Vector3(-40, 0, 0))
	check(b.right.held_object == stick, "moving the hand doesn't drop the stick")
	await click(1)
	await secs(0.3)
	check(not b.right.is_holding(), "a second click drops it")

	# Kneel, look down, click a stick on the ground (reach for the +).
	p._rest_hand(0)
	p._rest_hand(1)
	p._crouch = true
	b.controls.look = -0.9 - b.pitch
	await secs(1.0)
	var spot: Vector3 = main.planet.surface_point((b.global_position + b.heading * 0.65).normalized(), false)
	stick = main.physics_world.spawn("stick", spot + b.up_dir() * 0.05, null, b.up_dir())
	stick.global_basis = Basis(b.heading, b.heading.cross(b.up_dir()).normalized(), -b.up_dir()).orthonormalized()
	await secs(1.0)
	p.set_physics_process(false)   # no real screen here: put the + on the stick ourselves
	p.aim_point = stick.global_position
	p._grab_or_drop(1)
	p.set_physics_process(true)
	await secs(1.0)
	check(b.right.held_object == stick, "reaches down and grabs what's under the +")
	p._crouch = false
	b.controls.look = 0.9
	await secs(2.0)
	check(at(1).distance_to(p._rest_pose(1)) < 0.05, "standing up brings it to the chest (%s)" % at(1))

	# Brains get their eye-space hands back, without a jump.
	await drag(0, Vector3(-60, 150, 0))
	var before := b.hand_world(0)
	main.leave_body()
	await secs(0.3)
	check(not b.controls.hands_from_hips, "after leaving the body, hands follow the eyes again (for brains)")
	check(b.hand_world(0).distance_to(before) < 0.05, "and don't jump (%.3f m)" % b.hand_world(0).distance_to(before))
	var e := b.to_eye_space(b.hand_world(0))
	b.controls.look = 0.5
	await secs(0.5)
	check(b.to_eye_space(b.hand_world(0)).distance_to(e) < 0.02, "a brain's hand keeps its place in view")
	main.enter_body()
	await secs(0.3)
	check(b.controls.hands_from_hips, "going back in works")
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
