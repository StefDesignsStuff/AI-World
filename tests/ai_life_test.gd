extends SceneTree
## Key I in the game: a brain moves in, lives and learns, is saved, and goes on where it was.
## Run:  godot --headless --script res://tests/ai_life_test.gd
## (Uses its own save: set XDG_DATA_HOME to an empty folder, or your own AI gets a minute older.)

var ok := true


func _initialize() -> void:
	_run.call_deferred()


func check(good: bool, what: String) -> void:
	print(("PASS  " if good else "FAIL  ") + what)
	ok = ok and good


func seconds(s: float, until := Callable()) -> void:
	var end := Time.get_ticks_msec() + int(s * 1000.0)
	while Time.get_ticks_msec() < end and not (until.is_valid() and until.call()):
		await process_frame


func _run() -> void:
	var main: Node3D = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.body == null or main.planet.building:
		await process_frame
	await seconds(1.0)
	Tuning._cfg.set_value("ai", "agents", 1)
	main._ai_key()
	await seconds(30.0, func(): return main.ai.ended or main.ai.show.has("full"))
	check(main.ai.show.has("full"), "the brain starts and moves in %s" % (main.ai.trouble() if main.ai.ended else ""))
	if main.ai.ended:
		quit(1)
		return
	var b: AgentBody = main.ai.body
	check(b != main.body and main.watching and not main.in_body, "it has a body of its own and the camera follows it")
	check(main.berries.source.props_near(b.global_position, 40.0, ["bush"]).size() > 0, "born near berry bushes")
	var start := b.global_position
	await seconds(25.0)
	var name_1: String = main.ai.show["name"]
	var hours: float = main.ai.show["hours"]
	check(b.global_position.distance_to(start) > 0.5, "walked %.1f m in 25 s" % b.global_position.distance_to(start))
	check(hours * 3600.0 > 15.0, "lived %.0f s in 25 s" % (hours * 3600.0))
	check(main.ai.show["lessons"] > 0, "learned from %d moments" % main.ai.show["lessons"])
	main._ai_key()
	check(not main.watching and main.ai != null, "I again: back to the planet, the AI lives on")
	main.enter_body()
	check(main.in_body and not main.watching, "and into your own body")
	main._ai_key()
	check(main.watching and not main.in_body, "I: watching again")
	await seconds(1.0)
	var at := b.global_position
	main.stop_ai()
	await seconds(3.0)
	check(main.ai == null and not is_instance_valid(b), "stopped, its body is gone")
	main._ai_key()
	await seconds(30.0, func(): return main.ai.ended or main.ai.show.has("full"))
	check(main.ai.show.get("name", "") == name_1 and main.ai.show.get("hours", 0.0) >= hours, "the same AI goes on, no younger")
	if main.ai.body:
		check(main.ai.body.global_position.distance_to(at) < 5.0, "where it was (%.1f m off)" % main.ai.body.global_position.distance_to(at))
	main.stop_ai()
	await seconds(1.0)
	await _tribe(main)
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


## Many of them: the same key, one program for all their brains.
func _tribe(main: Node3D) -> void:
	Tuning._cfg.set_value("ai", "agents", 12)
	main._ai_key()
	await seconds(40.0, func(): return main.ai.ended or main.ai.show.has("full"))
	check(main.ai is AiTribe and main.ai.show.get("alive", 0) == 12, "a tribe of 12 moves in %s" % (main.ai.trouble() if main.ai.ended else ""))
	if main.ai.ended:
		return
	var tribe: AiTribe = main.ai
	var from := {}
	for s in tribe.people:
		from[s] = tribe.people[s]["body"].global_position
	await seconds(15.0)
	var walked := tribe.people.keys().filter(func(s): return tribe.people[s]["body"].global_position.distance_to(from[s]) > 0.5).size()
	check(walked >= 8, "%d of 12 walked off by themselves" % walked)
	var first := tribe.body
	tribe.watch_next(1)
	check(tribe.body != first, "arrow key: watching another one")
	await seconds(3.0, func(): return tribe.show.has("full"))
	check(tribe.show.has("full"), "and seeing how it feels")
	var mum: int = tribe.people.keys()[0]
	tribe._one_born({"slot": 90, "name": "Test", "colour": [0.5, 0.5, 0.5], "mum": mum})
	check(tribe.people[90]["body"].global_position.distance_to(tribe.people[mum]["body"].global_position) < 2.0, "a baby arrives next to its mother")
	tribe._watch(90)
	tribe._one_died(90, "test")
	check(not tribe.people.has(90) and tribe.watched != 90, "one that dies is let go, somebody else is watched")
	var bodies := tribe.people.values().map(func(p): return p["body"])
	main.stop_ai()
	await seconds(4.0)
	check(bodies.all(func(b): return not is_instance_valid(b)), "stopped, all bodies are gone")
	main._ai_key()
	await seconds(40.0, func(): return main.ai.ended or main.ai.show.has("full"))
	check(main.ai.show.get("alive", 0) == 12 and main.ai.show.get("hours", 0.0) > 0.003, "the same tribe goes on")
	main.stop_ai()
	await seconds(1.0)
