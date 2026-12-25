extends SceneTree
## Checks that the agent senses match the real world (eyes, touch, drinking).
## Run:  godot --headless --fixed-fps 60 --script res://tests/senses_test.gd

var ok := true


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func _run() -> void:
	var main: Node3D = load("res://main.tscn").instantiate()
	root.add_child(main)
	main.physics_world.spawn_plants = false   # branches and vines aren't tested here
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()
	var b: AgentBody = main.body
	var pl: Planet = main.planet
	var senses := AgentSenses.new(b, pl)
	senses.berries = main.berries
	for i in 60:
		await physics_frame

	# Ground: same distance as the physics ground.
	b.controls.look = -0.7
	for i in 5:
		await physics_frame
	var eye := b.eye_transform()
	var space := b.get_world_3d().direct_space_state
	senses._find_near_props(eye.origin, 40.0)
	var worst := 0.0
	var seen := 0
	for i in 40:
		var dir := (eye.basis * Vector3(randf_range(-1, 1), randf_range(-0.6, 0.1), -1)).normalized()
		var g: Dictionary = senses._cast_fine_ground(eye.origin, dir, 40.0)
		var q := PhysicsRayQueryParameters3D.create(eye.origin, eye.origin + dir * 40.0, Planet.TERRAIN_LAYER)
		var r := space.intersect_ray(q)
		if g.is_empty() or r.is_empty() or str(r["collider"].name).begins_with("Prop"):
			continue
		seen += 1
		worst = maxf(worst, absf(eye.origin.distance_to(r["position"]) - g["distance"]))
	check(seen > 10 and worst < 0.05, "%d ground rays match the solid ground (worst %.3f m off)" % [seen, worst])

	# A loose stone straight ahead.
	var st: SandboxObject = main.physics_world.spawn("stone", eye.origin - eye.basis.z * 1.0, null, b.up_dir())
	st.freeze = true
	await physics_frame
	await physics_frame
	eye = b.eye_transform()
	var mid: Dictionary = senses.see(17, 15.0)[8]
	check(mid.get("what", "") == "stone" and absf(mid["distance"] - 1.0) < 0.05 and absf(mid["height"]) < 0.05,
			"a stone in front is seen at %.2f m" % mid.get("distance", -1.0))
	st.queue_free()

	# A tree and a bush: every plant type that is around can be seen.
	for t in [["trunk", ["tree", "pine", "jungle", "spruce", "birch", "emergent"]], ["bush", ["bush"]]]:
		var bd := INF
		var pos := Vector3.ZERO
		for e in pl.props_near(b.global_position, 1500.0, t[1]):
			var d: float = e.xf.origin.distance_to(b.global_position)
			if d < bd:
				bd = d
				pos = e.xf.origin
		if bd == INF:
			check(false, "a %s within 1.5 km" % t[0])
			continue
		var up := Planet.up_at(pos)
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
		senses._find_near_props(pos, 15.0)
		var c := senses._cast_props(pos + side * 3.0 + up * 0.3, -side, 15.0, senses._near_props)
		check(not c.is_empty() and c["distance"] < 3.2, "%s seen from 3 m at %.2f m, colour %s" % [t[0], c.get("distance", -1.0), c.get("color")])

	# Small things on the ground are not missed, whichever way they lie.
	main._clear_sandbox()
	for i in 60:
		await physics_frame
	b.controls.look = -0.35 - b.pitch
	await physics_frame
	await physics_frame
	var found := 0
	var lit := 0
	eye = b.eye_transform()
	for i in 60:
		var fwd := b.heading.rotated(b.up_dir(), randf_range(-1.2, 1.2))
		var at := pl.surface_point((b.global_position + fwd * randf_range(1.0, 5.0)).normalized(), false) + b.up_dir() * 0.05
		var clear := PhysicsRayQueryParameters3D.create(eye.origin, at, Planet.TERRAIN_LAYER)
		if not space.intersect_ray(clear).is_empty() or absf(asin((eye.affine_inverse() * at).normalized().y)) > 0.8:
			continue
		# Plants you can walk through (ferns, logs in the rainforest) hide it too.
		senses._find_near_props(eye.origin, 15.0)
		var leaf := senses._cast_props(eye.origin, (at - eye.origin).normalized(), eye.origin.distance_to(at), senses._near_props)
		if not leaf.is_empty():
			continue
		lit += 1
		var pebble: SandboxObject = main.physics_world.spawn("berry", at, null, b.up_dir())
		pebble.freeze = true
		await physics_frame
		for r in senses.see(18, 15.0):
			if str(r.get("what", "")) == "berry":
				found += 1
				break
		pebble.free()
	check(lit > 15 and found >= lit * 0.8, "a single 2.5 cm berry on the ground within 5 m: noticed %d of %d times" % [found, lit])
	senses.see(20, 15.0)
	var t0 := Time.get_ticks_usec()
	for i in 40:
		senses.see(20, 15.0)
	print("      one look costs %.2f ms" % ((Time.get_ticks_usec() - t0) / 40000.0))

	# Water: fresh can be drunk, the sea can't.
	for kind in [2, 1]:
		var n := 0
		var right := 0
		for fi in range(0, pl._face_wkind.size(), 997):
			if pl._face_wkind[fi] != kind:
				continue
			var p := (pl._vpos(pl._faces[fi * 3]) + pl._vpos(pl._faces[fi * 3 + 1]) + pl._vpos(pl._faces[fi * 3 + 2])) / 3.0
			if pl.is_river_face(fi):
				# rivers run in a narrow channel: take a spot on the centre line
				for k in 3:
					if pl._vriv[pl._faces[fi * 3 + k]] == 1:
						p = pl.surface_point(pl._verts[pl._faces[fi * 3 + k]], false)
			var wl: float = Planet.radius + pl._face_wlevel[fi]
			if pl.is_river_face(fi):
				wl = Planet.radius + pl.river_level(fi, p.normalized())   # rivers slope
			if wl - p.length() < 0.3:
				continue
			n += 1
			var a: float = senses.fresh_water_above(p.normalized() * (wl + 0.1))
			if (kind == 2) == (a > -1.0):
				right += 1
			if n >= 25:
				break
		check(n > 5 and right == n, "%s water: %d of %d spots right" % ["fresh" if kind == 2 else "salt", right, n])

	var block := senses.read(24, 15.0)
	check(block.size() == AgentSenses.DIM, "sensor block has %d numbers" % block.size())
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
