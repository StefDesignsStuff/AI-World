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
	Tuning._cfg.set_value("player", "start_in_body", 0)
	var main: Node3D = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.planet == null or main.planet.generation_ms == 0:
		await process_frame
	var p: Planet = main.planet
	var hk := Planet._height_k()   # heights are scaled with the planet size
	var s := p.climate_share  # shares before rivers were carved
	var water := s[Planet.Biome.OCEAN] + s[Planet.Biome.FRESH_WATER]
	var land := 1.0 - water
	var mtn := s[Planet.Biome.COLD_FOREST] + s[Planet.Biome.ROCK] + s[Planet.Biome.MEADOW]
	print("generated in %d ms" % p.generation_ms)
	var ok := true
	var want_w := Tuning.num("surface", "water_share", 0.6)
	var want_f := Tuning.num("surface", "fresh_share_of_water", 0.06)
	ok = _check(absf(water - want_w) < 0.01, "water %.3f ~ %.2f" % [water, want_w]) and ok
	ok = _check(absf(s[Planet.Biome.FRESH_WATER] / water - want_f) < 0.01, "fresh %.3f of water ~ %.2f" % [s[Planet.Biome.FRESH_WATER] / water, want_f]) and ok
	ok = _check(p.river_share > 0.002, "rivers carved (%.2f%% of the surface)" % (p.river_share * 100.0)) and ok
	# Bare rock peaks must stand well above the forested mountain slopes.
	var h_rock := p.mean_height([Planet.Biome.ROCK])
	var h_pine := p.mean_height([Planet.Biome.COLD_FOREST])
	var h_meadow := p.mean_height([Planet.Biome.MEADOW])
	ok = _check(h_rock > h_meadow + 10.0 * hk and h_meadow > h_pine + 10.0 * hk,
			"Alps zones: taiga %.0f m < alpine meadow %.0f m < rock %.0f m" % [h_pine, h_meadow, h_rock]) and ok
	# No summit-to-base walls: almost no land edge steeper than 60 degrees.
	var st := _steep_edges(p, 60.0)
	ok = _check(st[0] < 0.002 * st[1], "slopes: %d of %d land edges steeper than 60 deg" % [st[0], st[1]]) and ok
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
	# The plains between forests are cut out of the forests, mostly the rainforest.
	var green := (s[B.JUNGLE] + s[B.PLAINS]) / land
	ok = _check(green > rest - 0.02 and green < rest + 0.04,
			"rainforest + plains %.3f of land ~ %.2f and a little from the other forests" % [green, rest]) and ok
	ok = _check(s[B.PLAINS] / land > 0.05 and s[B.PLAINS] / land < 0.18, "plains %.3f of land" % (s[B.PLAINS] / land)) and ok
	for k in want:
		var got: float = want[k][0] / land
		ok = _check(absf(got - want[k][1]) < 0.02, "%s %.3f of land ~ %.2f" % [k, got, want[k][1]]) and ok
	var cac: float = s[B.CACTUS] / land
	var want_c := Tuning.num("surface", "cactus_share_of_land", 0.08)
	ok = _check(absf(cac - want_c) < 0.03, "cactus islands %.3f of land ~ %.2f (whole islands)" % [cac, want_c]) and ok
	var rk: float = s[B.ROCK] / mtn
	ok = _check(rk > 0.12 and rk < 0.55, "bare rock %.2f of mountains (zones by height)" % rk) and ok
	ok = _check(s[B.MEADOW] / mtn > 0.05, "alpine meadows %.2f of mountains" % (s[B.MEADOW] / mtn)) and ok
	# Archipelago: lots of separate landmasses.
	ok = _check(p.island_count >= 40, "archipelago: %d islands and continents" % p.island_count) and ok
	# Mountains come in ranges: few pieces, none tiny.
	var mp := _pieces(p, [B.COLD_FOREST, B.ROCK, B.MEADOW])
	# (rivers cut a few small bits off the ranges)
	ok = _check(mp[0] <= 80 and mp[1] <= mp[0] / 3, "mountains in %d ranges, %d tiny pieces" % [mp[0], mp[1]]) and ok
	# One desert, never touching mountains, poles or tundra; flat.
	var dp := _pieces(p, [B.DESERT])
	ok = _check(dp[0] - dp[1] == 1, "one desert (%d pieces, %d tiny)" % [dp[0], dp[1]]) and ok
	var touch := _contacts(p, [B.DESERT, B.CACTUS], [B.COLD_FOREST, B.ROCK, B.MEADOW, B.ICE])
	ok = _check(touch == 0, "deserts / cactus never touch mountains or tundra (%d contacts)" % touch) and ok
	var h_desert := p.mean_height([B.DESERT])
	ok = _check(h_desert > 1.0 * hk and h_desert < 6.0 * hk, "desert is low and flat (%.1f m)" % h_desert) and ok
	ok = _check(p.mean_height([B.FUNGI]) > h_desert + 15.0 * hk, "fungi on high plateaus (%.0f m)" % p.mean_height([B.FUNGI])) and ok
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
	# Props are grown per face on demand: sample every 97th face of the planet.
	var n_coral := 0
	var n_kelp := 0
	var n_tree := 0
	for fi in range(0, p._face_biome.size(), 97):
		var fp: Array = p.props.face_props(fi)
		for t in (fp[0] as PackedByteArray):
			var nm: String = Planet.PROP_TYPES[t]
			if nm == "coral": n_coral += 1
			elif nm == "kelp": n_kelp += 1
			elif nm == "jungle" or nm == "spruce" or nm == "tree": n_tree += 1
	ok = _check(n_coral > 100 and n_kelp > 50, "shallow seas have coral (%d) and kelp (%d) (1 in 97 faces)" % [n_coral, n_kelp]) and ok
	var again: Array = p._grow_face_props(9700, false)
	var first: Array = p.props.face_props(9700)
	ok = _check(again[1] == first[1], "props grow the same every time (face 9700: %d)" % (again[0] as PackedByteArray).size()) and ok
	# One volcano (Stef) with a cone, rich soil and obsidian patches.
	ok = _check(p._volcano_dir != Vector3.ZERO, "one volcano placed") and ok
	if p._volcano_dir != Vector3.ZERO:
		var top := p.surface_point(p._volcano_dir, false).length() - p.radius
		var vtop := 0.0
		var foot := p.surface_point(p._volcano_dir.rotated(p._volcano_dir.cross(Vector3.UP).normalized(), p.volcano_radius_m * 1.3 / p.radius), false).length() - p.radius
		for v in p._vert_elev.size():
			if p._verts[v].angle_to(p._volcano_dir) < p.volcano_radius_m / p.radius:
				vtop = maxf(vtop, p._vert_elev[v])
		var obs := p.props_near(p._volcano_dir * (p.radius + vtop), p.volcano_radius_m, ["obsidian"]).size()
		ok = _check(vtop - foot > 50.0 * hk and vtop - top > 3.0 * hk, "volcano cone %.0f m over its foot (%.0f m), crater %.0f m deep" % [vtop - foot, foot, vtop - top]) and ok
		ok = _check(obs > 20, "obsidian patches on the volcano (%d)" % obs) and ok
	# Small ground detail appears near a watcher on land and goes when it leaves.
	var watcher := Node3D.new()
	watcher.add_to_group("detail_watchers")
	main.add_child(watcher)
	var land_dir := Vector3.ZERO
	for fi in range(0, p._face_biome.size(), 97):
		if p._face_biome[fi] == Planet.Biome.MEADOW or p._face_biome[fi] == Planet.Biome.GRASS:
			land_dir = p._verts[p._faces[fi * 3]]
			break
	var others := []
	for n in main.get_tree().get_nodes_in_group("detail_watchers"):
		if n != watcher:
			n.remove_from_group("detail_watchers")
			others.append(n)
	watcher.global_position = p.surface_point(land_dir, false) + land_dir * 1.7
	var cam_pos: Vector3 = main.camera.global_position
	main.camera.global_position = land_dir * p.radius * 3.0
	var t0 := Time.get_ticks_msec()
	main.detail.fill_all_now()
	var fill_ms := Time.get_ticks_msec() - t0
	var near_n: int = main.detail.instance_count()
	print("detail: %d cells filled in %d ms" % [main.detail._cells.size(), fill_ms])
	watcher.global_position = land_dir * p.radius * 3.0
	main.detail.fill_all_now()
	var far_n: int = main.detail.instance_count()
	main.camera.global_position = cam_pos
	watcher.queue_free()
	for n in others:
		n.add_to_group("detail_watchers")
	var pn := p.props_near(p.surface_point(land_dir, false), 100.0)
	ok = _check(pn.size() > 0 and pn[0].has("xf"), "props_near finds %d props within 100 m" % pn.size()) and ok
	# Props near the camera (and only there).
	main.camera.look_at_dir(land_dir, 30.0)
	await process_frame
	p.props.finish_now()
	ok = _check(p.prop_count > 1000, "props grown near the camera (%d)" % p.prop_count) and ok
	ok = _check(near_n > 2000 and far_n == 0, "ground detail near watchers only (%d near, %d far away)" % [near_n, far_n]) and ok

	# Terrain in pieces: fine ground only near the camera, collision only near
	# agents / loose objects, and the collision matches ground_height().
	main.camera.look_at_dir(land_dir, 20.0)
	await process_frame
	p.terrain.finish_now()
	var fine_near: int = p.terrain.fine_faces
	main.camera.look_at_dir(land_dir, p.radius * 2.0)
	await process_frame
	p.terrain.finish_now()
	var fine_far: int = p.terrain.fine_faces
	ok = _check(fine_near > 50 and fine_far == 0, "fine ground near the camera only (%d faces close, %d from orbit)" % [fine_near, fine_far]) and ok
	var total_faces: int = p._faces.size() / 3
	ok = _check(p.terrain.collision_faces > 0 and p.terrain.collision_faces < total_faces / 1000,
			"collision only near agents and objects (%d of %d faces)" % [p.terrain.collision_faces, total_faces]) and ok
	if main.body:
		var bp: Vector3 = main.body.global_position
		var q := PhysicsRayQueryParameters3D.create(bp + bp.normalized() * 30.0, bp - bp.normalized() * 30.0, Planet.TERRAIN_LAYER)
		q.exclude = [main.body.get_rid()]
		await physics_frame
		var hit: Dictionary = main.get_world_3d().direct_space_state.intersect_ray(q)
		var gh := p.ground_height(bp)
		var hh: float = (hit.position.length() - p.radius) if hit else -9999.0
		ok = _check(hit and absf(hh - gh) < 0.6, "collision under the body matches the fine ground (%.2f vs %.2f m)" % [hh, gh]) and ok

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
	var near_spot := p.surface_point(land_dir, false)
	var props_before := p.props_near(near_spot, 150.0).size()
	var err := p.save_world("user://smoke_test.world")
	ok = _check(err == OK, "world saved") and ok
	var loaded: bool = await p.load_world("user://smoke_test.world")
	await physics_frame
	await physics_frame
	var after_load := p.surface_point(dirs[2], false).length()
	var props_after := p.props_near(near_spot, 150.0).size()
	ok = _check(loaded and props_after == props_before and absf(after_load - after) < 0.01,
			"world loaded back identical (%d props near the spot, height %.2f vs %.2f)" % [props_after, after_load, after]) and ok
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


## [edges steeper than max_deg, all land edges] (each edge counted from both ends).
func _steep_edges(p: Planet, max_deg: float) -> Array:
	var edge := (p._verts[p._faces[0]] * p.radius).distance_to(p._verts[p._faces[1]] * p.radius)
	var lim := tan(deg_to_rad(max_deg)) * edge
	var steep := 0
	var total := 0
	for v in p._vert_elev.size():
		var e := p._vert_elev[v]
		if e < 0.5:
			continue
		for j in range(p._v_face_start[v] * 2, p._v_face_start[v + 1] * 2):
			var nb := p._v_adj[j]
			if p._vert_elev[nb] < 0.5:
				continue
			total += 1
			if absf(e - p._vert_elev[nb]) > lim:
				steep += 1
	return [steep, total]
