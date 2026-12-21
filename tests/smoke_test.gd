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
	var want := {
		"forest": [s[Planet.Biome.FOREST], Tuning.num("surface", "forest_share_of_land", 0.23)],
		"mountains": [mtn, Tuning.num("surface", "mountain_share_of_land", 0.3)],
		"jungle": [s[Planet.Biome.JUNGLE], Tuning.num("surface", "jungle_share_of_land", 0.12)],
		"desert": [s[Planet.Biome.DESERT], Tuning.num("surface", "desert_share_of_land", 0.07)],
		"poles": [s[Planet.Biome.ICE], Tuning.num("surface", "pole_share_of_land", 0.05)],
	}
	var rest := 1.0
	for k in want:
		rest -= want[k][1]
	want["grass"] = [s[Planet.Biome.GRASS], rest]
	for k in want:
		var got: float = want[k][0] / land
		ok = _check(absf(got - want[k][1]) < 0.01, "%s %.3f of land ~ %.2f" % [k, got, want[k][1]]) and ok
	ok = _check(absf(s[Planet.Biome.ROCK] / mtn - 0.25) < 0.01, "rock %.3f of mountains ~ 0.25" % (s[Planet.Biome.ROCK] / mtn)) and ok
	# Climate: jungle and desert must be warmer on average than poles and pine mountains.
	var t_hot: float = p.mean_temperature([Planet.Biome.JUNGLE, Planet.Biome.DESERT])
	var t_temperate: float = p.mean_temperature([Planet.Biome.FOREST, Planet.Biome.GRASS])
	var t_cold: float = p.mean_temperature([Planet.Biome.ICE])
	ok = _check(t_hot > t_temperate and t_temperate > t_cold,
			"climate bands hot %.2f > temperate %.2f > cold %.2f" % [t_hot, t_temperate, t_cold]) and ok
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
