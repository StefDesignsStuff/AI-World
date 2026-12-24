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
		for e in pl.props_near(b.global_position, 300.0, t[1]):
			var d: float = e.xf.origin.distance_to(b.global_position)
			if d < bd:
				bd = d
				pos = e.xf.origin
		if bd == INF:
			check(false, "a %s within 300 m" % t[0])
			continue
		var up := Planet.up_at(pos)
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
		senses._find_near_props(pos, 15.0)
		var c := senses._cast_props(pos + side * 3.0 + up * 0.5, -side, 15.0, senses._near_props)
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
			var wl: float = Planet.radius + pl._face_wlevel[fi]
			if wl - p.length() < 0.3:
				continue
			n += 1
			var a: float = senses.fresh_water_above(p.normalized() * (wl + 0.1))
			if (kind == 2) == (a > -1.0):
				right += 1
			if n >= 25:
				break
		check(n > 5 and right == n, "%s water: %d of %d spots right" % ["fresh" if kind == 2 else "salt", right, n])

	await _lidar(b, pl, senses)
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


## The dots land where the world really is, and a tight focus finds a berry.
func _lidar(b: AgentBody, pl: Planet, senses: AgentSenses) -> void:
	var block := senses.read(24, 15.0, 168)
	check(block.size() == 979, "sensor block has %d numbers (WORLD_DIM in interface.py says 979)" % block.size())
	var eyes := senses.eyes
	var space := b.get_world_3d().direct_space_state

	# Dots on the bare ground agree with the physics ground.
	var from := b.eye_transform().origin
	eyes.aim_at(b.global_position + b.heading * 3.0, 0.3)
	eyes.look(168, 15.0)
	var worst := 0.0
	var seen := 0
	for p in eyes.points:
		if p == Vector3.INF:
			continue
		var q := PhysicsRayQueryParameters3D.create(from, from + (p - from) * 1.2, Planet.TERRAIN_LAYER)
		var r := space.intersect_ray(q)
		if not r.is_empty() and not str(r["collider"].name).begins_with("Prop"):
			if absf(from.distance_to(r["position"]) - from.distance_to(p)) < 0.05:
				seen += 1
			elif from.distance_to(p) > from.distance_to(r["position"]):
				worst = maxf(worst, from.distance_to(p) - from.distance_to(r["position"]))
	check(seen > 20 and worst < 0.05, "%d dots lie on the solid ground, none behind it (%.3f m)" % [seen, worst])

	# Wide and tight looks at the berries of a few bushes 4 m away.
	var red := SandboxPhysics.material("berry").color
	var wide_hits := 0
	var tight_hits := 0
	var tried := 0
	for i in pl._prop_type.size():
		if tried == 8 or pl._prop_type[i] != 3:
			continue
		var at := pl._prop_position(i)
		var up := Planet.up_at(at)
		var side := up.cross(Vector3.RIGHT).normalized()
		var spot := pl.surface_point((at - side * 4.0).normalized(), false)
		if pl.water_at(spot)["depth"] > -0.2:
			continue
		b.place_at(spot, side)
		b.pitch = 0.0
		for k in 40:
			await physics_frame
		var eye := b.eye_transform().origin
		var best := Vector3.INF
		for bunch in senses.berries.bunches_near(eye, 7.0):
			if bunch.distance_to(at) < 2.0 and bunch.distance_to(eye) < best.distance_to(eye):
				best = bunch
		if best == Vector3.INF:
			continue
		var sight_line := PhysicsRayQueryParameters3D.create(eye, best, Planet.TERRAIN_LAYER)
		if not space.intersect_ray(sight_line).is_empty():
			continue
		tried += 1
		eyes.aim_at(best, 0.0)
		eyes.look(168, 15.0)
		wide_hits += eyes.colors.count(red)
		eyes.focus = 1.0
		eyes.look(168, 15.0)
		tight_hits += eyes.colors.count(red)
	check(tried > 3 and tight_hits > 5 * tried and tight_hits > 5 * wide_hits,
			"%d bushes 4 m away: %d dots on berries when wide, %d when focused" % [tried, wide_hits, tight_hits])

	# Steering: small steps when tight, never past the limits.
	eyes.aim_side = 0.0
	eyes.steer(1.0, 0.0, 0.0)
	check(eyes.aim_side < 0.06, "a tight focus moves in small steps (%.1f degrees)" % rad_to_deg(eyes.aim_side))
	for k in 50:
		eyes.steer(0.0, 0.0, -1.0)
	check(absf(eyes.aim_side) < 0.01, "a relaxed wide gaze comes back to straight ahead")
	for k in 200:
		eyes.steer(1.0, 1.0, -1.0)
	var g := eyes.gaze()
	check(is_equal_approx(g[0], 1.0) and is_equal_approx(g[1], 1.0) and g[2] == 0.0, "the eyes stop at their limits")
