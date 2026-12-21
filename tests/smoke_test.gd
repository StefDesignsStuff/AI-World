extends SceneTree
## Headless check that the planet builds and behaves.
## Run:  godot --headless --fixed-fps 60 --script res://tests/smoke_test.gd

func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> bool:
	print(("PASS  " if ok else "FAIL  ") + what)
	return ok


func _run() -> void:
	var main: Node3D = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.planet == null or main.planet.generation_ms == 0:
		await process_frame
	var p: Planet = main.planet
	var s := p.biome_share
	var water := s[Planet.Biome.OCEAN] + s[Planet.Biome.FRESH_WATER]
	var land := 1.0 - water
	var mtn := s[Planet.Biome.COLD_FOREST] + s[Planet.Biome.ROCK]
	print("generated in %d ms, %d props" % [p.generation_ms, p.prop_count])
	var ok := true
	ok = _check(absf(water - 0.60) < 0.01, "water %.3f ~ 0.60" % water) and ok
	ok = _check(absf(s[Planet.Biome.FRESH_WATER] / water - 0.30) < 0.01, "fresh %.3f of water ~ 0.30" % (s[Planet.Biome.FRESH_WATER] / water)) and ok
	ok = _check(absf(s[Planet.Biome.FOREST] / land - 0.30) < 0.01, "forest %.3f of land ~ 0.30" % (s[Planet.Biome.FOREST] / land)) and ok
	ok = _check(absf(mtn / land - 0.30) < 0.01, "mountains %.3f of land ~ 0.30" % (mtn / land)) and ok
	ok = _check(absf(s[Planet.Biome.ROCK] / mtn - 0.25) < 0.01, "rock %.3f of mountains ~ 0.25" % (s[Planet.Biome.ROCK] / mtn)) and ok
	ok = _check(absf(s[Planet.Biome.GRASS] / land - 0.30) < 0.01, "grass %.3f of land ~ 0.30" % (s[Planet.Biome.GRASS] / land)) and ok
	ok = _check(absf((s[Planet.Biome.ICE] + s[Planet.Biome.DESERT]) / land - 0.10) < 0.01, "poles+deserts ~ 0.10 of land") and ok
	ok = _check(p.prop_count > 1000, "props scattered (%d)" % p.prop_count) and ok

	# Gravity: drop boulders at a few spots (incl. the south pole side), they must land.
	var dirs := [Vector3(0.3, 0.5, 0.8), Vector3(-1, 0.1, 0.2), Vector3(0.2, -0.9, 0.1)]
	var bodies := []
	for d in dirs:
		await physics_frame
		bodies.append(main.drop_boulder(d))
	var start_h := []
	for b in bodies:
		start_h.append(b.global_position.length())
	for _i in 60 * 8:
		await physics_frame
	for i in bodies.size():
		var b: RigidBody3D = bodies[i]
		var ground := p.surface_point(b.global_position, false).length()
		var h: float = b.global_position.length() - ground
		ok = _check(h < 4.0 and h > -1.0 and b.global_position.length() < start_h[i] - 15.0,
				"boulder %d fell and rests on the ground or seabed (%.2f m above it)" % [i, h]) and ok
	var g := Planet.gravity_at(Vector3(0, Planet.radius, 0))
	ok = _check(g.is_equal_approx(Vector3(0, -9.81, 0)), "gravity_at surface = %s" % g) and ok
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
