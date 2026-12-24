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
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()
	var b: AgentBody = main.body
	var pl: Planet = main.planet
	var senses := AgentSenses.new(b, pl)
	for i in 60:
		await physics_frame

	# Ground: same distance as the physics ground.
	b.controls.look = -0.7
	for i in 5:
		await physics_frame
	var eye := b.eye_transform()
	var space := b.get_world_3d().direct_space_state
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
	var h := senses.cast(eye.origin, -eye.basis.z, 15.0)
	check(h.get("what", "") == "stone" and absf(h["distance"] - 0.94) < 0.05, "a stone in front is seen at %.2f m" % h.get("distance", -1.0))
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
		var c := senses._cast_props(pos + side * 3.0 + up * 0.5, -side, 15.0)
		check(not c.is_empty() and c["distance"] < 3.2, "%s seen from 3 m at %.2f m, colour %s" % [t[0], c.get("distance", -1.0), c.get("color")])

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
			var a := senses.fresh_water_above(p.normalized() * (wl + 0.1))
			if (kind == 2) == (a > -1.0):
				right += 1
			if n >= 25:
				break
		check(n > 5 and right == n, "%s water: %d of %d spots right" % ["fresh" if kind == 2 else "salt", right, n])

	var block := senses.read(24, 15.0)
	check(block.size() == AgentSenses.DIM, "sensor block has %d numbers" % block.size())
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
