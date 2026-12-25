extends SceneTree
## Headless check that a sleeper's body pauses (AgentBody.resting), still feels the world,
## and wakes at once when it is told to move.
## Run:  godot --headless --fixed-fps 60 --script res://tests/sleep_test.gd

var main: Node3D
var b: AgentBody
var link: BrainLink
var ok := true


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


## Half a second of world per tick, as tools/brain_link_server.gd does it.
func ticks(n: int, wanted := {}) -> void:
	for i in n:
		var a := []
		for name in BrainLink.ACTIONS:
			a.append(wanted.get(name, 0.0))
		link.act(a)
		var left := 0.5
		while left > 0.001:   # count time, not steps: the step rate changes
			var dt := 1.0 / Engine.physics_ticks_per_second
			link.drive(dt, 0.5)
			await physics_frame
			left -= dt


func _run() -> void:
	Tuning.num("weather", "enabled", 0)   # makes sure the file is loaded
	Tuning._cfg.set_value("weather", "enabled", 0)
	Tuning._cfg.set_value("player", "starter_items", 0)
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()
	b = main.body
	link = BrainLink.new(b, AgentSenses.new(b, main.planet))

	await ticks(4)
	check(not b.resting, "a body that just stands there doesn't pause")
	await ticks(6, {"sleep": 1.0})
	check(b.resting, "a sleeper pauses once it lies still")
	var at := b.global_position
	b.pain["torso"] = 0.8
	b.condition.wetness = 0.0
	b.condition.temperature = 33.0
	await ticks(20, {"sleep": 1.0})
	check(b.resting and b.global_position.distance_to(at) < 0.02, "it stays where it is for 10 s (moved %.3f m)" % b.global_position.distance_to(at))
	check(b.pain["torso"] < 0.1, "pain still fades while paused (%.2f left)" % b.pain["torso"])
	check(b.condition.temperature != 33.0, "body heat still changes while paused (%.3f C)" % b.condition.temperature)

	# The same 10 s awake must do the same to the body.
	var awake := BodyCondition.new()
	var asleep := b.condition
	awake.temperature = 36.0
	asleep.temperature = 36.0
	awake.wetness = 1.0
	asleep.wetness = 1.0
	for i in 20:
		awake.pass_time(0.5, b.global_position, 0.0, 0.0)
	await ticks(20, {"sleep": 1.0})
	check(absf(awake.wetness - asleep.wetness) < 0.01 and absf(awake.temperature - asleep.temperature) < 0.02,
			"time runs equally fast for a paused body (wet %.3f and %.3f, %.3f and %.3f C)" % [awake.wetness, asleep.wetness, awake.temperature, asleep.temperature])

	b.global_position += b.up_dir() * 1.0
	await ticks(4, {"sleep": 1.0})
	check(b.global_position.distance_to(at) < 0.1, "it falls when the ground is gone (%.2f m from where it lay)" % b.global_position.distance_to(at))
	await ticks(4, {"sleep": 1.0})
	check(b.resting, "and settles again")

	await ticks(1, {"move": 1.0})
	check(not b.resting, "an order to move wakes the body")
	await ticks(3, {"move": 1.0})
	check(b.global_position.distance_to(at) > 0.8, "and it walks off (%.1f m)" % b.global_position.distance_to(at))
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
