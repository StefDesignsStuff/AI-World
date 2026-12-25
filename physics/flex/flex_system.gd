class_name FlexSystem
extends RefCounted
## Steps every awake FlexBody together, so ropes can collide with each other
## (needed for wraps crossing over themselves, which is what makes knots hold).

var _query: PhysicsShapeQueryParameters3D
var last_active := 0   ## ropes/plants simulated in the last step (for the benchmark)
var last_in_hand := 0  ## of those, ropes a hand is holding (tying: step_rate.gd goes to 60)


func _init() -> void:
	_query = PhysicsShapeQueryParameters3D.new()
	_query.shape = SphereShape3D.new()
	_query.collide_with_areas = false
	_query.collide_with_bodies = true


const REST_CELL := 4.0
const REST_MARGIN := 2.0   ## m around a resting rope's box: covers a thing's size and one step of travel
var _rest_grid := {}       ## cell -> resting ropes whose box (plus margin) reaches into it
var _rest_grid_age := 99.0
var _rest_grid_n := -1


func _build_rest_grid(awake_list: Array) -> void:
	_rest_grid.clear()
	_rest_grid_age = 0.0
	_rest_grid_n = -1
	var n_resting := 0
	for fb in awake_list:
		if not fb.resting:
			continue
		n_resting += 1
		var box: AABB = fb.aabb().grow(REST_MARGIN)
		var c0 := Vector3i(floori(box.position.x / REST_CELL), floori(box.position.y / REST_CELL), floori(box.position.z / REST_CELL))
		var e := box.end
		var c1 := Vector3i(floori(e.x / REST_CELL), floori(e.y / REST_CELL), floori(e.z / REST_CELL))
		for x in range(c0.x, c1.x + 1):
			for y in range(c0.y, c1.y + 1):
				for z in range(c0.z, c1.z + 1):
					var k := Vector3i(x, y, z)
					if not _rest_grid.has(k):
						_rest_grid[k] = []
					_rest_grid[k].append(fb)
	_rest_grid_n = awake_list.size() * 100000 + n_resting


func step(dt: float, space: PhysicsDirectSpaceState3D) -> void:
	var awake_list: Array = []
	for fb in SandboxPhysics.flex_bodies:
		if is_instance_valid(fb) and fb.is_inside_tree() and not fb.dormant and not fb.is_queued_for_deletion():
			awake_list.append(fb)
	last_active = 0
	last_in_hand = 0
	if awake_list.is_empty():
		return
	# Substeps are counted per 1/60 s, so a rope moves the same at any world
	# step rate (physics/core/step_rate.gd keeps the world at 30 most of the time).
	var base_sub: int = maxi(1, int(SandboxPhysics.t("flex", "substeps", 2)))
	var per_60 := maxi(1, roundi(dt * 60.0))
	var substeps: int = base_sub * per_60
	var iterations: int = int(SandboxPhysics.t("flex", "iterations", 8))
	var self_coll: bool = SandboxPhysics.t("flex", "self_collision", true)
	_query.collision_mask = int(SandboxPhysics.t("world", "static_collision_mask", 1))
	var h := dt / substeps
	var body_h := dt / float(base_sub)

	# Resting ropes first: one that lies still, with no moving pin and nothing
	# moving near it, is skipped before any lists are built. Resting ropes sit in
	# a grid (rebuilt every rest_grid_s or when ropes come and go), and each
	# moving thing looks up only its own cell, so hundreds of vines on trees
	# cost next to nothing while things move elsewhere.
	_rest_grid_age += dt
	var n_resting := 0
	for fb in awake_list:
		if fb.resting:
			n_resting += 1
	if _rest_grid_age >= float(SandboxPhysics.t("flex", "rest_grid_s", 0.5)) or _rest_grid_n != awake_list.size() * 100000 + n_resting:
		_build_rest_grid(awake_list)
	var near_mover := {}
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.dormant or o.sleeping or o.is_queued_for_deletion():
			continue
		var ov: Vector3 = o.linear_velocity
		if ov.length_squared() <= 0.0025:
			continue
		var gp: Vector3 = o.global_position
		var key := Vector3i(floori(gp.x / REST_CELL), floori(gp.y / REST_CELL), floori(gp.z / REST_CELL))
		if not _rest_grid.has(key):
			continue
		var reach: float = o.max_dimension() * 0.87 + 0.05 + ov.length() * dt
		for fb in _rest_grid[key]:
			if not near_mover.has(fb) and is_instance_valid(fb) and fb.aabb().grow(reach).has_point(gp):
				near_mover[fb] = true
	var waking: Array = []
	for fb in awake_list:
		if fb.resting and not near_mover.has(fb) and not fb.has_moving_pins():
			continue
		waking.append(fb)
	if waking.is_empty():
		return

	# Broadphase: grid of awake objects, then each rope asks its cells.
	var cell := 2.0
	var grid := {}
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.dormant or o.is_queued_for_deletion():
			continue
		var c := Vector3i(floori(o.global_position.x / cell), floori(o.global_position.y / cell), floori(o.global_position.z / cell))
		if not grid.has(c):
			grid[c] = []
		grid[c].append(o)
	var candidates := {}
	var active: Array = []
	for fb in waking:
		var box: AABB = fb.aabb().grow(0.6)
		var list: Array = []
		var c0 := Vector3i(floori(box.position.x / cell), floori(box.position.y / cell), floori(box.position.z / cell))
		var e := box.end
		var c1 := Vector3i(floori(e.x / cell), floori(e.y / cell), floori(e.z / cell))
		var moving_near := false
		for x in range(c0.x, c1.x + 1):
			for y in range(c0.y, c1.y + 1):
				for z in range(c0.z, c1.z + 1):
					var k := Vector3i(x, y, z)
					if not grid.has(k):
						continue
					for o in grid[k]:
						if box.grow(o.max_dimension() * 0.6).has_point(o.global_position):
							list.append(o)
							# Only something moving that could actually reach the rope
							# wakes it (a grass bundle rolling half a metre away kept
							# a 20 ms vine awake).
							if not o.sleeping and o.linear_velocity.length_squared() > 0.0025 \
									and fb.aabb().grow(o.max_dimension() * 0.87 + 0.05 + o.linear_velocity.length() * dt).has_point(o.global_position):
								moving_near = true
		candidates[fb] = list
		# Ropes lying still sleep until something moves near them or a hand pulls.
		if fb.resting and not moving_near and not fb.has_moving_pins():
			continue
		fb.resting = false
		fb._aabb_frame = -1
		active.append(fb)
	last_active = active.size()
	for fb in active:
		if fb.held_by_hand():
			last_in_hand += 1
	if active.is_empty():
		return
	# Only ropes that touch each other (or wrap onto themselves) need rope-rope contacts.
	var flex_contact: Array = []
	if self_coll:
		for fb in active:
			if fb.wants_flex_contacts(active):
				flex_contact.append(fb)

	for s in substeps:
		var last_sub := s == substeps - 1
		for fb in active:
			fb.body_h = body_h
			fb.begin_substep(h, float(s + 1) / substeps)
		for it in iterations:
			var last := it == iterations - 1
			for fb in active:
				fb.solve_constraints(h)
				fb.collide_objects(candidates[fb], h, last and last_sub)
				fb.collide_segments(candidates[fb])
			if not flex_contact.is_empty() and (it == iterations / 2 or last):
				_solve_flex_contacts(flex_contact)
		# Ground check once per 1/60 s, as at 60 steps a second (only once per
		# world step let the rope sink through the ground between checks).
		if last_sub or (s + 1) % base_sub == 0:
			for fb in active:
				fb.collide_static(space, _query, h)

	for fb in active:
		fb.apply_lock_welds(dt)
		fb.end_step(dt)


## Particle vs particle between all ropes (and a rope with itself).
func _solve_flex_contacts(active: Array) -> void:
	var cell_size := 0.05
	var grid := {}
	for fb in active:
		cell_size = max(cell_size, fb.radius * 2.5)
	for fb in active:
		for i in fb.pos.size():
			var p: Vector3 = fb.world(i)
			var c := Vector3i(floori(p.x / cell_size), floori(p.y / cell_size), floori(p.z / cell_size))
			if not grid.has(c):
				grid[c] = []
			grid[c].append([fb, i])
	var memory: float = SandboxPhysics.t("flex", "contact_memory", 0.15)
	for c in grid.keys():
		var here: Array = grid[c]
		for dx in [0, 1]:
			for dy in [-1, 0, 1]:
				for dz in [-1, 0, 1]:
					if dx == 0 and (dy < 0 or (dy == 0 and dz < 0)):
						continue
					var nc: Vector3i = c + Vector3i(dx, dy, dz)
					if not grid.has(nc):
						continue
					var there: Array = grid[nc]
					var same: bool = dx == 0 and dy == 0 and dz == 0
					for ai in here.size():
						var start := ai + 1 if same else 0
						for bi in range(start, there.size()):
							_contact(here[ai], there[bi], memory)


func _contact(ea: Array, eb: Array, memory: float) -> void:
	var fa: FlexBody = ea[0]
	var fbb: FlexBody = eb[0]
	var i: int = ea[1]
	var j: int = eb[1]
	if fa == fbb and absi(i - j) <= 2:
		return
	var d: Vector3 = (fbb.origin - fa.origin) + (fbb.pos[j] - fa.pos[i])
	var min_d := fa.radius + fbb.radius
	var l2 := d.length_squared()
	if l2 >= min_d * min_d or l2 < 1e-12:
		return
	var l := sqrt(l2)
	var wa: float = fa.inv_mass[i]
	var wb: float = fbb.inv_mass[j]
	if wa + wb <= 0.0:
		return
	var n := d / l
	var corr := n * (min_d - l)
	fa.pos[i] -= corr * (wa / (wa + wb))
	fbb.pos[j] += corr * (wb / (wa + wb))
	# Rope-on-rope friction: kills relative sliding a bit.
	var mu := sqrt(fa.mat.friction * fbb.mat.friction)
	var va: Vector3 = fa.pos[i] - fa.prev[i]
	var vb: Vector3 = fbb.pos[j] - fbb.prev[j]
	var rel := va - vb
	var tang := rel - n * rel.dot(n)
	var cut := tang * clampf(mu * 0.5, 0.0, 0.5)
	fa.pos[i] -= cut * (wa / (wa + wb))
	fbb.pos[j] += cut * (wb / (wa + wb))
	fa.self_contact_timer[i] = memory
	fbb.self_contact_timer[j] = memory
