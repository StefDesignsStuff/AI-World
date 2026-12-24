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
	var want_w := Tuning.num("surface", "water_share", 0.6)
	var want_f := Tuning.num("surface", "fresh_share_of_water", 0.06)
	ok = _check(absf(water - want_w) < 0.01, "water %.3f ~ %.2f" % [water, want_w]) and ok
	ok = _check(absf(s[Planet.Biome.FRESH_WATER] / water - want_f) < 0.01, "fresh %.3f of water ~ %.2f" % [s[Planet.Biome.FRESH_WATER] / water, want_f]) and ok
	ok = _check(p.river_share > 0.002, "rivers carved (%.2f%% of the surface)" % (p.river_share * 100.0)) and ok
	# Bare rock peaks must stand well above the forested mountain slopes.
	var h_rock := p.mean_height([Planet.Biome.ROCK])
	var h_pine := p.mean_height([Planet.Biome.COLD_FOREST])
	ok = _check(h_rock > h_pine + 30.0, "rock peaks %.0f m above sea vs pine slopes %.0f m" % [h_rock, h_pine]) and ok
	# Land shares (Hestia). The heat ladder moves a few faces, so allow 2%.
	var B := Planet.Biome
	var want := {
		"mountains": [mtn, Tuning.num("surface", "mountain_share_of_land", 0.15)],
		"coast": [s[B.GRASS], Tuning.num("surface", "coast_share_of_land", 0.15)],
		"fungi plateaus": [s[B.FUNGI], Tuning.num("surface", "fungi_share_of_land", 0.08)],
		"poles": [s[B.FOREST] + s[B.ICE], Tuning.num("surface", "pole_share_of_land", 0.07)],
		"desert": [s[B.DESERT], Tuning.num("surface", "desert_share_of_land", 0.04)],
	}
	var rest := 1.0 - Tuning.num("surface", "cactus_share_of_land", 0.08)
	for k in want:
		rest -= want[k][1]
	want["rainforest"] = [s[B.JUNGLE], rest]
	for k in want:
		var got: float = want[k][0] / land
		ok = _check(absf(got - want[k][1]) < 0.02, "%s %.3f of land ~ %.2f" % [k, got, want[k][1]]) and ok
	var cac: float = s[B.CACTUS] / land
	var want_c := Tuning.num("surface", "cactus_share_of_land", 0.08)
	ok = _check(absf(cac - want_c) < 0.03, "cactus islands %.3f of land ~ %.2f (whole islands)" % [cac, want_c]) and ok
	ok = _check(absf(s[B.ROCK] / mtn - 0.25) < 0.02, "rock %.3f of mountains ~ 0.25" % (s[B.ROCK] / mtn)) and ok
	# Archipelago: lots of separate landmasses.
	ok = _check(p.island_count >= 40, "archipelago: %d islands and continents" % p.island_count) and ok
	# Mountains come in ranges: few pieces, none tiny.
	var mp := _pieces(p, [B.COLD_FOREST, B.ROCK])
	ok = _check(mp[0] <= 80 and mp[1] <= mp[0] / 5, "mountains in %d ranges, %d tiny pieces" % [mp[0], mp[1]]) and ok
	# One desert, never touching mountains, poles or tundra; flat.
	var dp := _pieces(p, [B.DESERT])
	ok = _check(dp[0] - dp[1] == 1, "one desert (%d pieces, %d tiny)" % [dp[0], dp[1]]) and ok
	var touch := _contacts(p, [B.DESERT, B.CACTUS], [B.COLD_FOREST, B.ROCK, B.ICE])
	ok = _check(touch == 0, "deserts / cactus never touch mountains or tundra (%d contacts)" % touch) and ok
	var h_desert := p.mean_height([B.DESERT])
	ok = _check(h_desert > 1.0 and h_desert < 6.0, "desert is low and flat (%.1f m)" % h_desert) and ok
	ok = _check(p.mean_height([B.FUNGI]) > h_desert + 15.0, "fungi on high plateaus (%.0f m)" % p.mean_height([B.FUNGI])) and ok
	# The mountain continent: its great range holds the highest point, rivers start there.
	var top_v := 0
	for v in p._vert_elev.size():
		if p._vert_elev[v] > p._vert_elev[top_v]:
			top_v = v
	var top_ang := rad_to_deg(p._verts[top_v].angle_to(p._mount_centre))
	ok = _check(top_ang < Tuning.num("mountain_continent", "radius_deg", 22.0),
			"highest peak (%.0f m) is on the mountain continent (%.0f deg from its centre)" % [p._vert_elev[top_v], top_ang]) and ok
	ok = _check(p.peak_rivers >= 8, "%d rivers start on the great range" % p.peak_rivers) and ok
	# Climate: rainforest/desert warmer than the poles.
	var t_hot: float = p.mean_temperature([B.JUNGLE, B.DESERT])
	var t_cold: float = p.mean_temperature([B.ICE, B.FOREST])
	ok = _check(t_hot > t_cold + 0.3, "climate: hot %.2f > poles %.2f" % [t_hot, t_cold]) and ok
	var n_coral := 0
	var n_kelp := 0
	for t in p._prop_type:
		if Planet.PROP_TYPES[t] == "coral": n_coral += 1
		elif Planet.PROP_TYPES[t] == "kelp": n_kelp += 1
	ok = _check(n_coral > 500 and n_kelp > 300, "shallow seas have coral (%d) and kelp (%d)" % [n_coral, n_kelp]) and ok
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
	var want_g := Tuning.num("world", "surface_gravity", 11.77)
	ok = _check(g.is_equal_approx(Vector3(0, -want_g, 0)), "gravity_at surface = %s (want %.2f)" % [g, want_g]) and ok
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


## [pieces, tiny pieces (< 0.5% of the group)] of faces in `group`, joined by shared vertices.
func _pieces(p: Planet, group: Array) -> Array:
	var nf: int = p._faces.size() / 3
	var seen := PackedByteArray(); seen.resize(nf)
	var sizes := []
	var total := 0
	var stack := PackedInt32Array()
	for f0 in nf:
		if seen[f0] == 1 or not group.has(int(p._face_biome[f0])):
			continue
		seen[f0] = 1
		stack.append(f0)
		var n := 0
		while not stack.is_empty():
			var f := stack[stack.size() - 1]
			stack.resize(stack.size() - 1)
			n += 1
			for k in 3:
				var v: int = p._faces[f * 3 + k]
				for j in range(p._v_face_start[v], p._v_face_start[v + 1]):
					var g: int = p._v_faces[j]
					if seen[g] == 0 and group.has(int(p._face_biome[g])):
						seen[g] = 1
						stack.append(g)
		sizes.append(n)
		total += n
	var tiny := 0
	for n in sizes:
		if n < total * 0.005:
			tiny += 1
	return [sizes.size(), tiny]


## Vertices where a face of group a meets a face of group b.
func _contacts(p: Planet, ga: Array, gb: Array) -> int:
	var n := 0
	for v in p._verts.size():
		var ha := false
		var hb := false
		for j in range(p._v_face_start[v], p._v_face_start[v + 1]):
			var b := int(p._face_biome[p._v_faces[j]])
			if ga.has(b): ha = true
			if gb.has(b): hb = true
		if ha and hb: n += 1
	return n
