extends SceneTree
## Checks that the agent senses match the real world (eyes, touch, drinking).
## Run:  godot --headless --fixed-fps 60 --script res://tests/senses_test.gd

var ok := true


func _initialize() -> void:
	seed(25)   # the same spots every run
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

	await _lidar(b, pl, senses)
	await _smell(main, b, pl, senses)
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


## The dots land where the world really is, and focusing puts many on a berry.
func _lidar(b: AgentBody, pl: Planet, senses: AgentSenses) -> void:
	const N := 1000
	var block := senses.read(24, 15.0, N)
	check(block.size() == 264 + N * 4 + 4 + 40 + 8 + 5 + 6, "sensor block has %d numbers" % block.size())
	var eyes := senses.eyes
	var space := b.get_world_3d().direct_space_state

	# Dots on the bare ground agree with the physics ground.
	b.pitch = -0.4
	eyes.look(N, 15.0)
	var from := eyes.last_eye.origin
	var behind := 0
	var seen := 0
	for i in N:
		var p := eyes.point(i)
		if p == Vector3.INF:
			continue
		var q := PhysicsRayQueryParameters3D.create(from, from + (p - from) * 1.2, Planet.TERRAIN_LAYER)
		var r := space.intersect_ray(q)
		if not r.is_empty() and not str(r["collider"].name).begins_with("Prop"):
			var gap := from.distance_to(p) - from.distance_to(r["position"])
			seen += int(absf(gap) < 0.05)
			behind += int(gap > 0.05)
	check(seen > 100 and behind <= seen / 100, "%d dots lie on the solid ground, %d behind it" % [seen, behind])

	# Same answer as the slow way, for ground, plants and water together.
	var same := 0
	var tried := 0
	for i in range(0, N, 7):
		var dir := (eyes.last_eye.basis * eyes.direction(i)).normalized()
		var best := senses._cast_fine_ground(from, dir, 15.0)
		best = senses._nearer(best, senses._cast_water(from, dir, 15.0))
		best = senses._nearer(best, senses._cast_props(from, dir, 15.0, senses._near_props))
		var slow: float = best.get("distance", 15.0)
		tried += 1
		same += int(absf(slow - eyes.dots[i * 4] * 15.0) < 0.02)
	check(same >= tried * 0.95, "fast and slow eyes agree on %d of %d dots" % [same, tried])

	# The corner of the eye: fast and slow version agree too.
	same = 0
	var slow_view := senses.see(24, 15.0)
	for i in 24:
		var h: Dictionary = slow_view[i]
		var o := i * AgentSenses.RAY_DIM
		if h.is_empty():
			same += int(block[o] == 0.0 and block[o + 1] == 1.0)
		else:
			same += int(absf(h["distance"] / 15.0 - eyes.slices[o + 1]) < 0.02 and absf(h["height"] - eyes.slices[o + 10]) < 0.05
					and absf(h["size"] - eyes.slices[o + 5]) < 0.02)
	check(same >= 21, "fast and slow slices agree on %d of 24" % same)

	# Looks at the berries of a few bushes 4 m away, without and with focus.
	var red := SandboxPhysics.material("berry").color
	var on_berry := func() -> int:
		eyes.look(N, 15.0)
		var n := 0
		for i in N:
			n += int(eyes.dots[i * 4] < 1.0 and eyes.color(i).is_equal_approx(red))
		return n
	var wide_hits := 0
	var focus_hits := 0
	var bushes := 0
	for bush in pl.props_near(b.global_position, 300.0, ["bush"]):
		if bushes == 8:
			break
		var at: Vector3 = bush["xf"].origin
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
		if best == Vector3.INF or not space.intersect_ray(PhysicsRayQueryParameters3D.create(eye, best, Planet.TERRAIN_LAYER)).is_empty():
			continue
		bushes += 1
		eyes.aim_at(best, 0.0, 1.0)
		wide_hits += on_berry.call()
		eyes.aim_at(best, 1.0, 0.0)
		focus_hits += on_berry.call()
	check(bushes > 3 and focus_hits > 40 * bushes and focus_hits > 5 * wide_hits,
			"%d bushes 4 m away: %d dots on berries unfocused, %d focused" % [bushes, wide_hits, focus_hits])
	var kept := 0
	for i in N:
		kept += int(not eyes.is_lent(i))
	check(absi(kept - N / 5) < 10, "fully focused, %d of %d dots still cover the wide view" % [kept, N])

	# Steering: small steps when tight, never past the limits.
	eyes.aim_side = 0.0
	eyes.steer(1.0, 0.0, 0.0, 0.0)
	check(eyes.aim_side < 0.06, "a tight focus moves in small steps (%.1f degrees)" % rad_to_deg(eyes.aim_side))
	for k in 50:
		eyes.steer(0.0, 0.0, -1.0, 1.0)
	check(absf(eyes.aim_side) < 0.01, "a relaxed gaze comes back to straight ahead")
	for k in 200:
		eyes.steer(1.0, 1.0, -1.0, 1.0)
	var g := eyes.gaze()
	check(g[0] <= 1.0 and g[1] <= 1.0 and g[0] > 0.8 and g[2] == 0.0 and g[3] == 1.0, "the eyes stop at their limits")


## Smell: stronger when closer, carried by the wind, fresh water and sea smell different.
func _smell(main: Node3D, b: AgentBody, pl: Planet, senses: AgentSenses) -> void:
	var up := b.up_dir()
	var side := up.cross(Vector3.RIGHT).normalized()
	var at := b.global_position + up * 1.5
	var nose := senses.nose
	var real_wind := Climate.wind_provider
	Climate.wind_provider = func(_p: Vector3) -> Vector3: return Vector3.ZERO
	var smoke := func(away: float) -> float:
		Smell._listed_at = -1000000
		return nose.sniff(at + side * away)[2]
	var before: float = smoke.call(5.0)
	var fire: SandboxObject = main.physics_world.spawn("stick", at, null, up)
	fire.freeze = true
	fire.burning = true
	var near: float = smoke.call(5.0)
	var far: float = smoke.call(40.0)
	check(near > far and far > before + 0.05, "a fire smells stronger from close (%.2f at 5 m, %.2f at 40 m, %.2f without)" % [near, far, before])
	Climate.wind_provider = func(_p: Vector3) -> Vector3: return side * 5.0
	var down: float = smoke.call(40.0)
	var upwind: float = smoke.call(-40.0)
	check(down > 0.1 and upwind < before + 0.01, "in wind its smoke is smelled 40 m downwind (%.2f) but not upwind (%.2f)" % [down, upwind])
	fire.burning = false
	fire.queue_free()
	Climate.wind_provider = func(_p: Vector3) -> Vector3: return Vector3.ZERO

	# The skin feels that wind, and a hurt leg reaches the brain.
	Climate.wind_provider = func(_p: Vector3) -> Vector3: return b.global_basis.z * 7.5
	b.condition.injury["left_leg"] = 0.4
	var end := senses.block()
	end = end.slice(end.size() - 11)
	check(absf(end[0]) < 0.01 and end[1] > 0.99 and absf(end[2] - 0.5) < 0.01 and absf(end[9] - 0.4) < 0.01,
			"the skin feels wind from ahead, and which leg hurts")
	b.condition.reset()
	Climate.wind_provider = func(_p: Vector3) -> Vector3: return Vector3.ZERO

	# At a berry bush.
	for bush in pl.props_near(b.global_position, 300.0, ["bush"]):
		var spot: Vector3 = bush["xf"].origin
		b.place_at(pl.surface_point((spot + side * 1.5).normalized(), false), side)
		for k in 40:
			await physics_frame
		var here := nose.sniff(b.mouth_position())
		if senses.berries.bunches_near(spot, 2.0).is_empty():
			continue
		check(here[0] > 0.2, "berries on a bush can be smelled next to it (%.2f)" % here[0])
		break

	# The nose in native/ does the same sums as the readable one, with wind and without.
	var worst := 0.0
	var strongest := 0.0
	for wind in [0.0, 1.5, 6.0]:
		Climate.wind_provider = func(_p: Vector3) -> Vector3: return side * wind
		for away in [0.1, 2.0, 15.0, 44.0]:
			var p: Vector3 = b.mouth_position() + side * away
			var fast := nose.sniff(p)
			var slow := nose.slow_sniff(p)
			for i in fast.size():
				worst = maxf(worst, absf(fast[i] - slow[i]))
				strongest = maxf(strongest, slow[i])
	check(LidarEyes.can_smell() and worst < 0.002 and strongest > 0.2, "the fast nose smells the same as the readable one (at most %.4f apart)" % worst)
	Climate.wind_provider = func(_p: Vector3) -> Vector3: return Vector3.ZERO

	# Asleep: the eyes see nothing, the rest goes on.
	b.pain["torso"] = 0.6
	var open_eyes := senses.read(24, 15.0, 1000)
	senses.eyes_shut = true
	var shut_eyes := senses.read(24, 15.0, 1000)
	senses.eyes_shut = false
	var eyes_len := AgentSenses.MAX_RAYS * AgentSenses.RAY_DIM + 1000 * LidarEyes.DOT_DIM
	var seen := 0
	for i in range(0, eyes_len, 1):
		var one := (i % AgentSenses.RAY_DIM == 1) if i < AgentSenses.MAX_RAYS * AgentSenses.RAY_DIM else ((i - AgentSenses.MAX_RAYS * AgentSenses.RAY_DIM) % LidarEyes.DOT_DIM == 0)
		seen += int(shut_eyes[i] != (1.0 if one else 0.0))
	check(seen == 0 and shut_eyes.size() == open_eyes.size() and shut_eyes.slice(eyes_len) == open_eyes.slice(eyes_len),
			"with the eyes shut nothing is seen, but pain, touch and smell still come through")
	b.pain["torso"] = 0.0

	# Two that stand together share what stands around them.
	var neighbour := AgentSenses.new(b, pl)
	senses.eyes.gather(1000, 15.0)
	neighbour.eyes.gather(1000, 14.0)
	check(is_same(senses.place, neighbour.place), "agents on the same patch of land look it up only once")

	# Fresh water against the sea: same nose, different scents.
	var found := {}
	for k in 4000:
		var dir := Vector3(randfn(0, 1), randfn(0, 1), randfn(0, 1)).normalized()
		var w := pl.water_at(pl.surface_point(dir, false))
		if w["depth"] > 0.5 and not found.has(w["fresh"]):
			found[w["fresh"]] = nose.sniff(dir * (Planet.radius + 3.0) if not w["fresh"] else pl.surface_point(dir, false) + dir * (float(w["depth"]) + 1.0))
			if found.size() == 2:
				break
	check(found.size() == 2 and found[true][3] > 0.2 and found[true][3] > found[true][4] and found[false][4] > 0.2 and found[false][4] > found[false][3],
			"rivers and lakes smell most of damp earth, the sea most of salt")
	# A loose vine: seen by the dots, by the slices, and smelled.
	b.pitch = -0.5
	await physics_frame
	var eye := b.eye_transform()
	var vine: FlexBody = main.physics_world.spawn("vine", eye.origin - eye.basis.z * 0.9, null, b.up_dir())
	await physics_frame
	Smell._listed_at = -1000000
	var mid := vine.world(vine.pos.size() / 2)
	senses.eyes.aim_at(mid, 1.0, 0.0)
	senses.eyes.look(1000, 15.0)
	var on_vine := 0
	for i in 1000:
		var p := senses.eyes.point(i)
		if p != Vector3.INF:
			for k in vine.pos.size() - 1:
				if Geometry3D.get_closest_point_to_segment(p, vine.world(k), vine.world(k + 1)).distance_to(p) < vine.radius + 0.01:
					on_vine += 1
					break
	var green := nose.sniff(mid + b.up_dir() * 0.2)
	Smell._things = Smell._things.filter(func(t: Array) -> bool: return t[0] != vine)
	var plain := nose.sniff(mid + b.up_dir() * 0.2)
	check(on_vine > 10 and green[1] > plain[1] + 0.02, "a vine up close is seen (%d dots) and smelled (%.2f, %.2f without)" % [on_vine, green[1], plain[1]])
	# Ropes move their points in place: the next look must see the new shape, not the last one.
	senses.eyes.gather(200, 15.0)
	var old_shape := senses.eyes._lines.duplicate()
	for k in vine.pos.size():
		vine.pos[k] += b.up_dir() * 0.3
	senses.eyes.gather(200, 15.0)
	check(not old_shape.is_empty() and senses.eyes._lines != old_shape, "a vine that moved is seen in its new place")
	vine.queue_free()

	# Fog hides what is far, and near things stay at their real distance.
	senses.eyes.aim_at(b.global_position + b.heading * 3.0, 0.8, 1.0)
	Weather.now.try_weather(Weather.TRY.find("clear"))
	await process_frame
	await process_frame
	senses.eyes.look(1000, 15.0)
	var clear := senses.eyes.dots.duplicate()
	Weather.now.try_weather(Weather.TRY.find("fog"))
	await process_frame
	await process_frame
	senses.eyes.look(1000, 15.0)
	var share := Weather.sight_share_at(b.eye_transform().origin)
	var fog := senses.eyes.dots
	var same := 0
	var wrong := 0
	for i in 1000:
		if clear[i * 4] < share - 0.01:
			same += int(absf(fog[i * 4] - clear[i * 4]) < 0.01)
			wrong += int(absf(fog[i * 4] - clear[i * 4]) >= 0.01)
		elif clear[i * 4] > share + 0.01:
			wrong += int(fog[i * 4] < 1.0)
	check(share < 0.9 and same > 50 and wrong < 5, "in fog it sees %.0f %% as far, near things don't move (%d dots same, %d wrong)" % [share * 100.0, same, wrong])
	Weather.now.try_weather(0)
	var t0 := Time.get_ticks_usec()
	for k in 100:
		nose.sniff(at + side * k * 0.01)
	print("INFO  one sniff: %.2f ms" % ((Time.get_ticks_usec() - t0) / 100000.0))
	Climate.wind_provider = real_wind
