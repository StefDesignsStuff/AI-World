extends SceneTree
## Headless check that the planet builds and behaves.
## Run:  godot --headless --fixed-fps 60 --script res://tests/smoke_test.gd

func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, what: String) -> bool:
	print(("PASS  " if ok else "FAIL  ") + what)
	return ok


func _run() -> void:
	# Always test a freshly generated planet, never the saved world file.
	Tuning.num("world", "seed", 0)
	Tuning._cfg.set_value("world", "use_saved_world", 0)
	var main: Node3D = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.planet == null or main.planet.generation_ms == 0:
		await process_frame
	var p: Planet = main.planet
	var s := p.climate_share  # shares before rivers were carved
	var water := s[Planet.Biome.OCEAN] + s[Planet.Biome.FRESH_WATER]
	var land := 1.0 - water
	var mtn := s[Planet.Biome.COLD_FOREST] + s[Planet.Biome.ROCK]
	print("generated in %d ms, %d props" % [p.generation_ms, p.prop_count])
	var ok := true
	var want_w := Tuning.num("surface", "water_share", 0.45)
	var want_f := Tuning.num("surface", "fresh_share_of_water", 0.25)
	ok = _check(absf(water - want_w) < 0.01, "water %.3f ~ %.2f" % [water, want_w]) and ok
	ok = _check(absf(s[Planet.Biome.FRESH_WATER] / water - want_f) < 0.01, "fresh %.3f of water ~ %.2f" % [s[Planet.Biome.FRESH_WATER] / water, want_f]) and ok
	ok = _check(p.river_share > 0.003, "rivers carved (%.2f%% of the surface)" % (p.river_share * 100.0)) and ok
	# Bare rock peaks must stand well above the forested mountain slopes.
	var h_rock := p.mean_height([Planet.Biome.ROCK])
	var h_pine := p.mean_height([Planet.Biome.COLD_FOREST])
	ok = _check(h_rock > h_pine + 30.0, "rock peaks %.0f m above sea vs pine slopes %.0f m" % [h_rock, h_pine]) and ok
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
	# Editing: raise the ground at a land spot.
	var spot := p.surface_point(dirs[2], false)
	var before := spot.length()
	p.edit_height(spot, 20.0, 5.0, "raise")
	await physics_frame
	await physics_frame
	var after := p.surface_point(dirs[2], false).length()
	ok = _check(after > before + 3.0, "raise brush lifted the ground %.1f m" % (after - before)) and ok
	# Save + load round trip.
	var props_before := p.prop_count
	var err := p.save_world("user://smoke_test.world")
	ok = _check(err == OK, "world saved") and ok
	var loaded: bool = await p.load_world("user://smoke_test.world")
	await physics_frame
	await physics_frame
	var after_load := p.surface_point(dirs[2], false).length()
	ok = _check(loaded and p.prop_count == props_before and absf(after_load - after) < 0.01,
			"world loaded back identical (%d props, height %.2f vs %.2f)" % [p.prop_count, after_load, after]) and ok
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://smoke_test.world"))
	var g := Planet.gravity_at(Vector3(0, Planet.radius, 0))
	ok = _check(g.is_equal_approx(Vector3(0, -9.81, 0)), "gravity_at surface = %s" % g) and ok
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
