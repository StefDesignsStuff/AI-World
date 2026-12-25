extends SceneTree
## Physics steps per second (the project setting; tests time themselves by it).
var HZ := float(Engine.physics_ticks_per_second)
## Headless checks for the sandbox physics. Run from the repo root:
##   godot --headless --fixed-fps 60 -s res://physics/test/physics_tests.gd
## Exit code 0 = all passed. Each test builds a tiny scene, runs simulated time and
## checks that the physics did the right thing on its own (no scripted outcomes).

var _root: Node3D
var _world: PhysicsSandboxWorld
var _failures: Array = []
var _passes := 0
var _only := ""
## Tests whose name ends in "_far" run 23.9 km from the world origin (the surface
## of the 150 km planet), where positions snap to ~2 mm steps.
const FAR_ORIGIN := Vector3(16900.0, 16900.0, 0.0)
var _origin := Vector3.ZERO
## Tests ending in "_on_planet" run on the surface of today's 1560 m planet.
const PLANET_ORIGIN := Vector3(900.0, 1200.0, 600.0)


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			_only = a.substr(7)
		if a.begins_with("--hz="):
			HZ = float(a.substr(5))
	# These tests count steps, so the rate is held (project rate or --hz=N).
	Engine.physics_ticks_per_second = int(HZ)
	SandboxPhysics.fixed_step_rate = int(HZ)
	_run_all.call_deferred()


func _run_all() -> void:
	var tests := [
		"test_materials", "test_friction_fire", "test_friction_fire_far", "test_gentle_rub_no_fire", "test_gentle_rub_no_fire_far",
		"test_fire_spreads_wet_resists", "test_rope_hangs_stone", "test_weak_rope_tears",
		"test_wrap_lock_holds_bundle", "test_lod_dormant", "test_hand_strength",
		"test_throw", "test_fast_stone_hits_thin_stick", "test_knapping", "test_dry_stick_snaps", "test_sapling_springs_back",
		"test_sticky_attach", "test_sapling_stands", "test_branch_springs_back", "test_thick_branch_snaps_first",
		"test_leaves_shake_off", "test_pluck_leaf", "test_vine_pulled_down", "test_plant_spawner", "test_vine_rests_on_planet",
		"test_loose_vine_rests_far", "test_stone_holds_on_gentle_slope",
		"test_clay_soft_wet_hard_dry", "test_press_clay_into_bowl", "test_clay_fires_in_fire",
		"test_bowl_holds_water", "test_meat_cooks_then_chars", "test_raw_meat_stays_raw",
	]
	for t in tests:
		if _only != "" and not (t in _only.split(",")):
			continue
		_origin = FAR_ORIGIN if t.ends_with("_far") else (PLANET_ORIGIN if t.ends_with("_on_planet") else Vector3.ZERO)
		_setup_scene()
		print("--- ", t)
		await call(t)
		_teardown()
	print("\n%d checks passed, %d failed" % [_passes, _failures.size()])
	for f in _failures:
		print("  FAIL: ", f)
	quit(1 if _failures.size() > 0 else 0)


# ---------------------------------------------------------------- helpers

func _setup_scene() -> void:
	SandboxPhysics.reset_registries()
	SandboxPhysics.use_flat_gravity(root.get_world_3d())
	_root = Node3D.new()
	root.add_child(_root)
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400, 1, 400)
	cs.shape = box
	ground.add_child(cs)
	ground.position = _origin + Vector3(0, -0.5, 0)
	ground.collision_layer = 1
	_root.add_child(ground)
	_world = PhysicsSandboxWorld.new()
	_world.lod.focus_override = [_origin]
	_root.add_child(_world)


func _teardown() -> void:
	_root.queue_free()
	await process_frame
	await process_frame


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func seconds(s: float) -> void:
	await frames(int(s * HZ))


func check(cond: bool, what: String) -> void:
	if cond:
		_passes += 1
		print("  ok   ", what)
	else:
		_failures.append(what)
		print("  FAIL ", what)


func spawn(kind: String, at: Vector3) -> Node3D:
	return _world.spawn(kind, at, _root)


func obj(mat_name: String, shape: SandboxObject.Shape, size: Vector3, at: Vector3) -> SandboxObject:
	var o := SandboxObject.create(mat_name, shape, size)
	_root.add_child(o)
	o.global_position = at
	return o


func make_hand(at: Vector3) -> Hand:
	var h := Hand.new()
	_root.add_child(h)
	h.global_position = at
	return h


# ---------------------------------------------------------------- tests

func test_materials() -> void:
	var stick: SandboxObject = spawn("stick", Vector3(0, 0.1, 0))
	var stone: SandboxObject = spawn("stone", Vector3(1, 0.1, 0))
	check(stick.mass > 0.3 and stick.mass < 0.45, "dry stick weighs ~0.37 kg (got %.3f)" % stick.mass)
	check(stone.mass > stick.mass * 3.0, "stone is much heavier than a stick (%.2f kg)" % stone.mass)
	check(SandboxPhysics.material("flint").hardness > SandboxPhysics.material("wood_dry").hardness, "flint is harder than wood")
	await frames(2)


## Fire plough: press a stick hard into a board and rub fast. Nothing says "fire",
## it's just friction heat beating the ignition temperature.
func test_friction_fire() -> void:
	var result := await _rub(0.12, 3.0, 0.15, 60.0)
	check(result[0], "hard fast rubbing lights a fire (hotspot peak %.0f C after %.1f s)" % [result[1], result[2]])


func test_friction_fire_far() -> void:
	var result := await _rub(0.12, 3.0, 0.15, 60.0)
	check(result[0], "23.9 km from the origin: hard rubbing still lights a fire (peak %.0f C after %.1f s)" % [result[1], result[2]])


func test_gentle_rub_no_fire_far() -> void:
	var result := await _rub(0.05, 1.0, 0.03, 30.0)
	check(not result[0], "23.9 km from the origin: gentle rubbing still makes no fire (peak %.0f C)" % result[1])


func test_gentle_rub_no_fire() -> void:
	var result := await _rub(0.05, 1.0, 0.03, 30.0)
	check(not result[0], "gentle slow rubbing does not light a fire (hotspot peak %.0f C)" % result[1])


func _rub(amplitude: float, hz: float, press: float, max_time: float) -> Array:
	var board := obj("wood_dry", SandboxObject.Shape.BOX, Vector3(0.6, 0.04, 0.15), _origin + Vector3(0, 0.02, 0))
	var stick: SandboxObject = spawn("stick", _origin + Vector3(0, 0.04 + 0.35, 0))
	var hand := make_hand(_origin + Vector3(0, 0.04 + 0.6, 0))
	# The other hand holds the board still (an agent would kneel on it).
	var hold := make_hand(board.global_position + Vector3(0.25, 0.02, 0))
	hold.grab_object(board, hold.global_position)
	hand.grab_object(stick, _origin + Vector3(0, 0.04 + 0.6, 0))
	var t := 0.0
	var lit := false
	var peak := 0.0
	var top_y := 0.04 + 0.6
	while t < max_time:
		hand.global_position = _origin + Vector3(sin(t * TAU * hz) * amplitude, top_y, 0)
		hand.push_held(Vector3.DOWN, press)
		hold.push_held(Vector3.DOWN, 0.1)
		await physics_frame
		t += 1.0 / HZ
		if not is_instance_valid(stick) or not is_instance_valid(board):
			break
		peak = max(peak, max(stick.hotspot_temp, board.hotspot_temp))
		if stick.burning or board.burning:
			lit = true
			break
	return [lit, peak, t]


func test_fire_spreads_wet_resists() -> void:
	var grass: SandboxObject = spawn("grass_bundle", Vector3(0, 0.05, 0))
	# Sticks lying on the ground right next to the grass (along Z so they don't roll).
	var dry: SandboxObject = obj("wood_dry", SandboxObject.Shape.CYLINDER, Vector3(0.03, 0.4, 0.03), Vector3(0.11, 0.015, 0))
	dry.rotation = Vector3(PI / 2, 0, 0)
	var wet: SandboxObject = obj("wood_dry", SandboxObject.Shape.CYLINDER, Vector3(0.03, 0.4, 0.03), Vector3(-0.11, 0.015, 0))
	wet.rotation = Vector3(PI / 2, 0, 0)
	wet.wetness = 1.0
	await frames(5)
	grass.ignite()
	check(grass.burning, "dry grass can be lit")
	var dry_lit := false
	var wet_lit := false
	for i in int(HZ) * 20:
		await physics_frame
		if is_instance_valid(dry) and dry.burning:
			dry_lit = true
		if is_instance_valid(wet) and wet.burning:
			wet_lit = true
	check(dry_lit, "fire spreads from burning grass to a dry stick next to it")
	check(not wet_lit, "a soaked stick next to it does not catch in the same time")
	check(not is_instance_valid(grass) or grass.mass < grass.initial_mass, "burning uses up the grass")


func test_rope_hangs_stone() -> void:
	var top := Vector3(0, 3.0, 0)
	var vine := FlexBody.create("vine", top, top + Vector3(0, -1.5, 0), 0.012, 30)
	_root.add_child(vine)
	vine.pin(0)
	var stone := obj("stone", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.13, top + Vector3(0, -1.5 - 0.065, 0))
	vine.pin(vine.count() - 1, stone, top + Vector3(0, -1.5, 0))
	await seconds(3.0)
	var y := stone.global_position.y
	check(y > 1.2 and y < 1.6, "vine holds a %.1f kg stone at the right height (y=%.2f)" % [stone.mass, y])
	check(vine.total_length() > 1.4, "vine did not tear")
	var t: float = vine.pin_force.get(0, 0.0)
	check(t > stone.mass * 9.8 * 0.6 and t < stone.mass * 9.8 * 1.6, "rope tension ~ stone weight (%.1f N vs %.1f N)" % [t, stone.mass * 9.8])


func test_weak_rope_tears() -> void:
	var top := Vector3(0, 3.0, 0)
	var rope := FlexBody.create("dry_grass", top, top + Vector3(0, -1.0, 0), 0.01, 20)
	_root.add_child(rope)
	rope.pin(0)
	var heavy := obj("stone", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.25, top + Vector3(0, -1.125, 0))
	rope.pin(rope.count() - 1, heavy, top + Vector3(0, -1.0, 0))
	var torn := [false]
	var heavy_mass := heavy.mass
	rope.torn.connect(func(_a, _b): torn[0] = true)
	await seconds(2.0)
	check(torn[0], "a grass rope tears under a %.0f kg stone" % heavy_mass)
	# (It may even have cracked when it landed.)
	check(not is_instance_valid(heavy) or heavy.global_position.y < 0.5, "the stone fell after the rope tore")


## Stone-on-stick binding. The wrap is laid around both pieces (as if someone wound
## it), then the rope settles. The lock must come from the physics check.
func test_wrap_lock_holds_bundle() -> void:
	var stick := obj("wood_dry", SandboxObject.Shape.CYLINDER, Vector3(0.035, 0.7, 0.035), Vector3(0, 0.0175, 0))
	stick.rotation = Vector3(0, 0, PI / 2)   # lying along X
	var flint := obj("flint", SandboxObject.Shape.BOX, Vector3(0.12, 0.03, 0.04), Vector3(0.25, 0.0175, 0.0375))
	await frames(int(10 * HZ / 60.0))
	var pts := PackedVector3Array()
	var center := Vector3(0.25, 0.0175, 0.019)
	var turns := 3.0
	var n := 72
	var ry := 0.026
	var rz := 0.042
	for i in n + 1:
		var a := float(i) / n * TAU * turns
		pts.append(center + Vector3(-0.04 + 0.08 * float(i) / n, sin(a) * ry, cos(a) * rz))
	# Free tails on both ends.
	var tail_a := PackedVector3Array()
	for k in range(6, 0, -1):
		tail_a.append(pts[0] + Vector3(0, 0.03 * k, 0))
	var all_pts := tail_a + pts
	for k in range(1, 7):
		all_pts.append(pts[pts.size() - 1] + Vector3(0, 0.03 * k, 0))
	var vine := FlexBody.create_from_points("vine", all_pts, 0.008)
	_root.add_child(vine)
	# Pull the wrap snug (stands in for an agent tugging the ends).
	var loose := vine.segment_length
	for i in 40:
		vine.segment_length = lerp(loose, loose * 0.8, float(i) / 40.0)
		await physics_frame
	await seconds(1.5)
	check(vine.locks.size() > 0, "the wrap locked by friction (%d locks)" % vine.locks.size())
	var bundle := false
	var hold := 0.0
	for l in vine.locks:
		if l.is_bundle():
			bundle = true
			hold = l.hold_force
	check(bundle, "the lock holds stick and flint together (hold %.0f N)" % hold)
	# Lift the stick by its far end: the flint should come with it.
	var grip := stick.global_position + Vector3(-0.3, 0, 0)
	var hand := make_hand(grip)
	hand.grab_object(stick, grip)
	for i in 120:
		hand.global_position = grip + Vector3(0, 0.6 * float(i) / 120.0, 0)
		await physics_frame
	await seconds(1.0)
	check(flint.global_position.y > 0.3, "flint lifted with the stick (flint y=%.2f)" % flint.global_position.y)
	var dist := flint.global_position.distance_to(stick.global_position)
	check(dist < 0.4, "flint stayed on the stick (%.2f m from stick centre)" % dist)


func test_lod_dormant() -> void:
	var near: SandboxObject = spawn("stone", Vector3(2, 0.1, 0))
	var far: SandboxObject = spawn("stone", Vector3(150, 0.1, 0))
	var far_rope: FlexBody = ObjectFactory.make("vine", Vector3(150, 1, 5))
	_root.add_child(far_rope)
	await seconds(2.0)
	check(not near.dormant, "objects near an agent stay awake")
	check(far.dormant and far.freeze, "objects far from every agent go dormant (frozen)")
	check(far_rope.dormant, "far ropes stop simulating")
	_world.lod.focus_override = [Vector3(150, 0, 0)]
	await seconds(1.0)
	check(not far.dormant, "they wake up when an agent comes close")


func test_hand_strength() -> void:
	var stick: SandboxObject = spawn("stick", Vector3(0, 0.02, 0))
	stick.rotation = Vector3(0, 0, PI / 2)
	var boulder := obj("stone", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.6, Vector3(2, 0.3, 0))
	await frames(int(10 * HZ / 60.0))
	var h1 := make_hand(Vector3(0, 0.02, 0))
	var h2 := make_hand(Vector3(2, 0.6, 0))
	h1.grab()
	h2.grab_object(boulder, Vector3(2, 0.6, 0))
	check(h1.held_object == stick, "hand grabs the nearest thing")
	for i in 90:
		h1.global_position = Vector3(0, 0.02 + 1.0 * i / 90.0, 0)
		h2.global_position = Vector3(2, 0.6 + 1.0 * i / 90.0, 0)
		await physics_frame
	await seconds(0.5)
	check(stick.global_position.y > 0.8, "a stick is easy to lift (y=%.2f)" % stick.global_position.y)
	check(boulder.global_position.y < 0.45, "a %.0f kg boulder is too heavy to lift (y=%.2f)" % [boulder.mass, boulder.global_position.y])


func test_throw() -> void:
	var stone: SandboxObject = spawn("stone", Vector3(0, 1.5, 0))
	var h := make_hand(Vector3(0, 1.5, 0))
	h.grab()
	await frames(int(10 * HZ / 60.0))
	h.throw(Vector3(1, 0.3, 0), 1.0)
	await frames(3)
	check(stone.linear_velocity.length() > 4.0, "a thrown stone flies (%.1f m/s)" % stone.linear_velocity.length())
	check(not h.is_holding(), "throwing lets go")


## A stone thrown hard at a thin stick hits it at any step rate, though at 30
## steps a second it moves 1.3 m a step (the world no longer goes to 90 for fast
## things; they get the engine's swept collision instead, step_rate.gd).
func test_fast_stone_hits_thin_stick() -> void:
	var stick := obj("wood_dry", SandboxObject.Shape.CYLINDER, Vector3(0.01, 1.0, 0.01), Vector3(1.5, 0.5, 0))
	stick.freeze = true
	var stone := obj("stone", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.04, Vector3(0, 0.5, 0))
	stone.gravity_scale = 0.0
	await frames(2)
	stone.linear_velocity = Vector3(40, 0, 0)
	await seconds(0.4)
	check(is_instance_valid(stone) and stone.global_position.x < 1.5, "a stone thrown at 40 m/s hits a 1 cm stick at %d steps/s (x %.2f m)" % [int(HZ), stone.global_position.x if is_instance_valid(stone) else -1.0])


## Smash flint with a big stone: it should split, and the pieces get sharp.
func test_knapping() -> void:
	var flint := obj("flint", SandboxObject.Shape.BOX, Vector3(0.14, 0.1, 0.12), Vector3(0, 0.05, 0))
	var pieces := []
	flint.broke.connect(func(_o, p): pieces.append_array(p))
	await frames(int(10 * HZ / 60.0))
	# Hammerstone strikes, like an agent smashing down hard.
	for attempt in 10:
		if not pieces.is_empty() or not is_instance_valid(flint):
			break
		var rock := obj("stone", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.12, flint.global_position + Vector3(0, 1.2, 0))
		rock.linear_velocity = Vector3(0, -11, 0)
		await seconds(1.0)
		rock.queue_free()
		await frames(2)
	check(pieces.size() == 2, "hard hits split the flint into 2 pieces")
	if pieces.size() == 2:
		check(pieces[0].sharpness > 0.3, "broken flint has sharp edges (sharpness %.2f)" % pieces[0].sharpness)


func test_dry_stick_snaps() -> void:
	var base := Vector3(0, 0.0, 0)
	var stick := FlexBody.create("wood_dry", base, base + Vector3(0, 1.0, 0), 0.02, 10)
	_root.add_child(stick)
	stick.pin(0)
	stick.pin(1)
	var snapped := [false]
	stick.torn.connect(func(_a, _b): snapped[0] = true)
	var h := make_hand(stick.world(stick.count() - 1))
	h.grab_flex(stick, stick.count() - 1)
	var start := h.global_position
	for i in 120:
		h.global_position = start + Vector3(0.9 * i / 120.0, -0.7 * i / 120.0, 0)
		await physics_frame
		if snapped[0]:
			break
	check(snapped[0], "a dry stick snaps when bent hard")


func test_sapling_springs_back() -> void:
	var sap: FlexBody = ObjectFactory.make("sapling", Vector3.ZERO)
	_root.add_child(sap)
	await seconds(0.5)
	var tip := sap.count() - 1
	var rest_tip: Vector3 = sap.world(tip)
	var h := make_hand(rest_tip)
	h.grab_flex(sap, tip)
	for i in 90:
		# Down as well as sideways: wood does not stretch, so the tip moves on
		# the curve a bent 1.6 m stick really makes (0.8 m over, ~0.3 m down;
		# pulling it lower than that curls it until it kinks and snaps).
		h.global_position = rest_tip + Vector3(0.8 * i / 90.0, -0.3 * pow(i / 90.0, 2.0), 0)
		await physics_frame
	var whole := sap.count() - 1 == tip
	check(whole, "green sapling bends without snapping")
	if not whole:
		return
	var bent: Vector3 = sap.world(tip)
	h.release()
	await seconds(2.0)
	check(bent.x > 0.5, "it really bent (tip moved %.2f m)" % bent.x)
	check(absf(sap.world(tip).x) < 0.25, "it springs back when let go (tip x=%.2f)" % sap.world(tip).x)


func test_sticky_attach() -> void:
	var slab := Vector3(0.15, 0.04, 0.15)
	var a := obj("stone", SandboxObject.Shape.BOX, slab, Vector3(0, 0.02, 0))
	var resin := obj("resin", SandboxObject.Shape.BOX, Vector3(0.06, 0.015, 0.06), Vector3(0, 0.05, 0))
	var b := obj("stone", SandboxObject.Shape.BOX, slab, Vector3(0, 0.08, 0))
	var plain := obj("stone", SandboxObject.Shape.BOX, slab, Vector3(1, 0.02, 0))
	var plain2 := obj("stone", SandboxObject.Shape.BOX, slab, Vector3(1, 0.06, 0))
	await seconds(0.5)
	var h := make_hand(b.global_position + Vector3(0, 0.05, 0))
	h.grab_object(b, h.global_position)
	var h2 := make_hand(plain2.global_position + Vector3(0, 0.05, 0))
	h2.grab_object(plain2, h2.global_position)
	for i in 15:
		h.push_held(Vector3.DOWN, 0.1)
		h2.push_held(Vector3.DOWN, 0.1)
		await physics_frame
	check(h.attach(), "pressing stone onto resin on a stone sticks them")
	check(not h2.attach(), "two plain stones don't stick")
	var start := h.global_position
	for i in int(HZ):
		h.global_position = start + Vector3(0, 0.5 * i / HZ, 0)
		await physics_frame
	await seconds(0.5)
	check(a.global_position.y > 0.25, "the glued stone comes along (y=%.2f)" % a.global_position.y)
	check(plain.global_position.y < 0.1, "the plain one stays put")


# ---------------------------------------------------------------- plants

## A sapling planted a little crooked, in Hestia's 1.2x gravity, stays up and
## doesn't snap under its own weight (it used to lose its top).
func test_sapling_stands() -> void:
	SandboxPhysics.use_flat_gravity(root.get_world_3d(), 11.77)
	var up := Vector3(sin(deg_to_rad(8.0)), cos(deg_to_rad(8.0)), 0)
	var sap := _world.plant_sapling(Vector3(0, -0.05, 0), up, 1.6, _root)
	var snapped := [false]
	sap.torn.connect(func(_a, _b): snapped[0] = true)
	await seconds(4.0)
	var tip: Vector3 = sap.world(sap.count() - 1)
	check(not snapped[0], "a crooked sapling doesn't snap under its own weight")
	check(tip.y > 1.4, "it stays standing (tip %.2f m up)" % tip.y)


func _pull(fb: FlexBody, idx: int, by: Vector3, secs: float) -> Hand:
	var h := make_hand(fb.world(idx))
	h.grab_flex(fb, idx)
	var start := h.global_position
	var n := int(secs * HZ)
	for i in n:
		h.global_position = start + by * float(i + 1) / n
		await physics_frame
	return h


## Swings bit `idx` round bit 1 (the last fixed one) by `deg` about `axis`, the
## way a hand pulling a branch down has to move: wood doesn't stretch.
func _swing(fb: FlexBody, idx: int, deg: float, axis: Vector3, secs: float, strength: float = 350.0) -> Hand:
	var h := make_hand(fb.world(idx))
	h.strength = strength
	h.grab_flex(fb, idx)
	var pivot: Vector3 = fb.world(1)
	var r: Vector3 = fb.world(idx) - pivot
	var n := int(secs * HZ)
	for i in n:
		h.global_position = pivot + r.rotated(axis, deg_to_rad(deg) * float(i + 1) / n)
		await physics_frame
	return h


func test_branch_springs_back() -> void:
	var br := _world.grow_branch(Vector3(0, 1.8, 0), Vector3.RIGHT, 1.2, 0.02, 0, _root)
	await seconds(1.0)
	var tip := br.count() - 1
	var rest: Vector3 = br.world(tip)
	var snapped := [false]
	br.torn.connect(func(_a, _b): snapped[0] = true)
	var h := await _swing(br, tip, -18.0, Vector3.BACK, 1.0)
	var bent: Vector3 = br.world(tip)
	h.release()
	await seconds(3.0)
	check(not snapped[0], "a thin branch pulled down 35 cm doesn't snap")
	check(bent.distance_to(rest) > 0.25, "it bends (tip moved %.2f m)" % bent.distance_to(rest))
	check(br.world(tip).distance_to(rest) < 0.08, "it springs back (%.2f m from where it grew)" % br.world(tip).distance_to(rest))


func _swing_two(a: FlexBody, b: FlexBody, deg: float) -> void:
	var hs: Array = []
	var piv: Array = []
	var rs: Array = []
	for fb in [a, b]:
		var h := make_hand(fb.world(fb.count() - 1))
		h.strength = 1000.0
		h.grab_flex(fb, fb.count() - 1)
		hs.append(h)
		piv.append(fb.world(1))
		rs.append(fb.world(fb.count() - 1) - fb.world(1))
	for i in int(HZ):
		for k in 2:
			hs[k].global_position = piv[k] + (rs[k] as Vector3).rotated(Vector3.BACK, deg_to_rad(deg) * (i + 1) / HZ)
		await physics_frame


## Same bend, thick and thin: the thick one snaps, the twig just bends.
func test_thick_branch_snaps_first() -> void:
	var thin := _world.grow_branch(Vector3(0, 1.8, 0), Vector3.RIGHT, 1.0, 0.012, 0, _root)
	var thick := _world.grow_branch(Vector3(0, 1.8, 2), Vector3.RIGHT, 1.0, 0.05, 0, _root)
	var snap := {thin: false, thick: false}
	thin.torn.connect(func(_a, _b): snap[thin] = true)
	thick.torn.connect(func(_a, _b): snap[thick] = true)
	await seconds(0.5)
	await _swing_two(thin, thick, -35.0)
	await frames(3)
	check(snap[thick], "a thick branch bent hard snaps")
	check(not snap[thin], "a thin twig bent just as far doesn't")


func test_leaves_shake_off() -> void:
	var br := _world.grow_branch(Vector3(0, 2.0, 0), Vector3.RIGHT, 1.2, 0.02, 12, _root)
	var dropped: Array = []
	br.leaf_dropped.connect(func(_b, leaf): dropped.append(leaf))
	await seconds(1.0)
	check(dropped.is_empty(), "leaves stay on a still branch")
	var tip := br.count() - 1
	var h := make_hand(br.world(tip))
	h.grab_flex(br, tip)
	var start := h.global_position
	for i in 120:
		h.global_position = start + Vector3(0, sin(i / HZ * TAU * 4.0) * 0.25, 0)
		await physics_frame
	h.release()
	check(dropped.size() >= 3, "shaking the branch knocks leaves off (%d of 12)" % dropped.size())
	# A loose leaf drifts down much slower than a stone.
	var leaf: SandboxObject = ObjectFactory.make("leaf")
	_root.add_child(leaf)
	leaf.global_position = Vector3(5, 3.0, 0)
	var stone: SandboxObject = spawn("stone", Vector3(6, 3.0, 0))
	var t_leaf := -1.0
	var t_stone := -1.0
	for i in int(HZ) * 10:
		await physics_frame
		if t_stone < 0.0 and stone.global_position.y < 0.2:
			t_stone = i / HZ
		if t_leaf < 0.0 and leaf.global_position.y < 0.2:
			t_leaf = i / HZ
	if t_leaf < 0.0:
		t_leaf = 10.0
	check(t_leaf > t_stone * 2.0, "a leaf floats down slower than a stone (%.1f s vs %.1f s)" % [t_leaf, t_stone])


func test_pluck_leaf() -> void:
	var br := _world.grow_branch(Vector3(0, 1.8, 0), Vector3.RIGHT, 1.0, 0.02, 6, _root)
	await seconds(0.5)
	var at: Vector3 = br.leaves.world_transform(0).origin
	var h := make_hand(at)
	check(h.grab(), "the hand grabs at a leaf")
	check(h.held_object != null and h.held_object.mat.name == "leaf", "and holds a plucked leaf")
	check(br.leaves.items.size() == 5, "the branch has one leaf fewer (%d)" % br.leaves.items.size())


func test_vine_pulled_down() -> void:
	var v := _world.hang_vine(Vector3(0, 3.0, 0), 2.0, _root)
	var loose := [false]
	v.pulled_loose.connect(func(_b, _i): loose[0] = true)
	await seconds(1.5)
	# Holding on: it holds.
	var h := await _pull(v, v.count() - 1, Vector3.ZERO, 0.5)
	await seconds(0.5)
	check(not loose[0], "a hanging vine holds while you hold on to it")
	# Pull hard downwards: it tears off its branch.
	h.strength = 2000.0
	var start := h.global_position
	for i in int(HZ):
		h.global_position = start + Vector3(0, -0.6 * (i + 1) / HZ, 0)
		await physics_frame
		if loose[0]:
			break
	check(loose[0], "pulling hard tears the vine down")


class FakeForest:
	var trees: Array = []
	var searches := 0
	func props_near(pos: Vector3, r: float, types: Array = []) -> Array:
		searches += 1
		var out := []
		for t in trees:
			if (t["xf"] as Transform3D).origin.distance_to(pos) <= r and (types.is_empty() or types.has(t["type"])):
				out.append(t)
		return out


func test_plant_spawner() -> void:
	var forest := FakeForest.new()
	for i in 4:
		var at := Vector3(8.0 + i * 3.0, 0.0, 0.0) if i < 3 else Vector3(70, 0, 0)
		forest.trees.append({"type": "jungle", "xf": Transform3D(Basis(), at), "index": i})
	var sp := PlantSpawner.new()
	sp.world = _world
	sp.source = forest
	_root.add_child(sp)
	sp.set_physics_process(false)   # the test moves the "agent" by hand
	sp.update_near([Vector3.ZERO])
	check(sp.live_count() == 3, "plants grow on the 3 trees near the agent, not the far one (%d)" % sp.live_count())
	var before := forest.searches
	for i in 10:
		sp.update_near([Vector3(0.1 * i, 0, 0), Vector3(0.5, 0, 0.1 * i)])
	check(forest.searches == before, "agents that stay around don't make it search for trees again")
	forest.trees.append({"type": "jungle", "xf": Transform3D(Basis(), Vector3(0, 0, 12)), "index": 9})
	for i in PlantSpawner.KEEP_CHECKS + 1:
		sp.update_near([Vector3.ZERO])
	check(sp.live_count() == 4, "a newly planted tree is noticed after a while (%d)" % sp.live_count())
	var vines := 0
	var lowest := INF
	for i in 3:
		for fb in sp.parts_of(i):
			if fb.mat.name == "vine":
				vines += 1
	await seconds(2.0)
	for i in 3:
		for fb in sp.parts_of(i):
			if fb.mat.name == "vine":
				lowest = minf(lowest, fb.world(fb.count() - 1).y)
	check(vines >= 6, "jungle trees get hanging vines (%d)" % vines)
	check(lowest < 2.0, "a vine hangs low enough to grab from the ground (end %.1f m up)" % lowest)
	sp.update_near([Vector3(500, 0, 0)])
	await frames(2)
	check(sp.live_count() == 0, "they go away when the agent leaves")


## On the planet gravity points a little sideways and everything is 1.5 km
## from the centre. A hanging vine there used to shake forever (and a forest of
## them took a second per frame). It must hang still and fall asleep.
func test_vine_rests_on_planet() -> void:
	SandboxPhysics.gravity_provider = func(_p): return Vector3(0.3, -1, 0.2).normalized() * 11.77
	var fb: FlexBody = _world.hang_vine(_origin + Vector3(0, 4, 0), 3.0)
	await seconds(4.0)
	var m := 0.0
	for j in fb.pos.size():
		m = maxf(m, fb.pos[j].distance_to(fb.prev[j]))  # both relative
	check(fb.resting, "a vine hanging on the planet falls asleep (still moving %.1f mm a step)" % (m * 1000.0))
	SandboxPhysics.use_flat_gravity(root.get_world_3d())


## 24 km from the centre (the 150 km planet) a float only steps every 2 mm, and
## a rope's gravity per step is under 1 mm: it was rounded away, so a loose vine
## floated and buzzed for ever (4 FPS with the two starter vines). Rope points
## are kept relative to the rope now. It must fall, lie on the ground and sleep.
func test_loose_vine_rests_far() -> void:
	var a := _origin + Vector3(-2.0, 0.3, 0.0)
	var vine := FlexBody.create("vine", a, a + Vector3(4.0, 0.0, 0.0), 0.012, 50)
	_root.add_child(vine)
	await seconds(4.0)
	var top := -INF
	for i in vine.count():
		top = maxf(top, vine.world(i).y - _origin.y)
	check(top < 0.05, "a loose vine far out falls and lies on the ground (highest bit %.3f m up)" % top)
	check(vine.resting, "and falls asleep")


## A round stone on a 2.3 degree slope stays put (rolling resistance holds it up
## to about 3.5 degrees) and falls asleep. Braking only its spin let ground
## friction spin it back up from its forward speed, so it crept down for ever,
## and zeroing its speed every step kept it from ever sleeping.
func test_stone_holds_on_gentle_slope() -> void:
	var slab := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var b := BoxShape3D.new()
	b.size = Vector3(20, 1, 20)
	cs.shape = b
	slab.add_child(cs)
	slab.rotation = Vector3(0, 0, deg_to_rad(2.3))
	slab.position = _origin + Vector3(0, 0.5, 0)
	_root.add_child(slab)
	await frames(2)
	var s: SandboxObject = spawn("stone", _origin + Vector3(0, 1.1, 0))
	await seconds(1.0)
	var at := s.global_position
	await seconds(2.0)
	check(s.global_position.distance_to(at) < 0.02, "a stone on a 2.3 degree slope stays put (moved %.2f m in 2 s)" % s.global_position.distance_to(at))
	check(s.sleeping, "and falls asleep")
	var steep := StaticBody3D.new()
	var cs2 := CollisionShape3D.new()
	cs2.shape = b
	steep.add_child(cs2)
	steep.rotation = Vector3(0, 0, deg_to_rad(8.0))
	steep.position = _origin + Vector3(0, 0.5, 25.0)
	_root.add_child(steep)
	await frames(2)
	var s2: SandboxObject = spawn("stone", _origin + Vector3(0, 1.3, 25.0))
	await seconds(2.0)
	check(s2.linear_velocity.length() > 0.2, "but rolls down an 8 degree one (%.2f m/s)" % s2.linear_velocity.length())


# ---------------------------------------------------------------- clay and cooking

## A small campfire: dry sticks in a pile with grass under them, lit.
func _campfire(at: Vector3) -> Array:
	var parts: Array = []
	var grass: SandboxObject = spawn("grass_bundle", at + Vector3(0, 0.04, 0))
	parts.append(grass)
	for k in 6:
		parts.append(_fire_stick(at, TAU * k / 6.0))
	await frames(int(30 * HZ / 60.0))
	for p in parts:
		p.ignite()
	return parts


## A stick lying with its end in the middle of the fire, like spokes of a wheel
## (whatever sits on the middle is in the flames).
func _fire_stick(at: Vector3, a: float) -> SandboxObject:
	var dir := Vector3(cos(a), 0, sin(a))
	var s := obj("wood_dry", SandboxObject.Shape.CYLINDER, Vector3(0.035, 0.5, 0.035), at + dir * 0.27 + Vector3(0, 0.02, 0))
	s.global_basis = Basis(dir.cross(Vector3.UP), dir, Vector3.UP).orthonormalized()
	return s


## Keeps a fire going: whatever burnt away gets a new burning stick (a person
## feeding the fire), so a test can cook for minutes.
func _feed_fire(at: Vector3, fire: Array) -> void:
	for i in fire.size():
		if not is_instance_valid(fire[i]) or not fire[i].burning:
			var s := _fire_stick(at, TAU * i / float(fire.size()))
			s.ignite()
			fire[i] = s


func test_clay_soft_wet_hard_dry() -> void:
	var lump: SandboxObject = spawn("clay", Vector3(0, 0.07, 0))
	await frames(int(10 * HZ / 60.0))
	check(lump.mat.name == "clay_wet", "a fresh lump of clay is wet and soft")
	lump.wetness = 0.05
	await seconds(1.5)
	check(lump.mat.name == "clay", "dried out it turns into hard clay")
	check(lump.mat.hardness > SandboxPhysics.material("clay_wet").hardness * 4.0, "dry clay is much harder")
	lump.wetness = 0.6
	await seconds(1.5)
	check(lump.mat.name == "clay_wet", "wet again it goes soft again")


## A hand pressing down on a lump of wet clay with its thumb makes a bowl that
## opens upwards. Pressing with a broad board does nothing.
func test_press_clay_into_bowl() -> void:
	var lump: SandboxObject = spawn("clay", Vector3(0, 0.07, 0))
	var other: SandboxObject = spawn("clay", Vector3(1, 0.07, 0))
	var board := obj("wood_dry", SandboxObject.Shape.BOX, Vector3(0.3, 0.03, 0.3), Vector3(1, 0.16, 0))
	await frames(int(20 * HZ / 60.0))
	var h := make_hand(Vector3(0, 0.14, 0))
	h.strength = 300.0
	var made := false
	var i := 0
	while i < int(HZ) * 15:
		if lump.shape_kind == SandboxObject.Shape.BOWL:
			made = true
			break
		var top := lump.global_position + Vector3(0, lump.size.x * 0.5, 0)
		h.global_position = top + Vector3(0, 0.01, 0)
		h.push(lump, top, Vector3.DOWN, 0.15)
		board.apply_central_force(Vector3.DOWN * 60.0)
		i += 1
		await physics_frame
	check(made, "pressing a thumb into wet clay makes a bowl (%.0f s)" % (i / HZ))
	await seconds(1.0)
	if made:
		check(lump.global_basis.y.dot(Vector3.UP) > 0.8, "the bowl opens towards where it was pressed from")
		check(lump.size.x > 0.12 and lump.size.x < 0.25, "a fist of clay makes a cup-sized bowl (%.0f cm across, holds %.2f l)" % [lump.size.x * 100.0, ClayForm.inner_volume(lump.size) * 1000.0])
		check(absf(lump.volume() * lump.mat.density - lump.mass) < lump.mass * 0.02, "no clay appears or disappears")
	check(other.shape_kind == SandboxObject.Shape.SPHERE, "a board pressed on clay just squashes it, no bowl")


func _bowl(mat_name: String, at: Vector3) -> SandboxObject:
	var d := ClayForm.diameter_for(4.0 / 3.0 * PI * pow(0.06, 3))
	return obj(mat_name, SandboxObject.Shape.BOWL, Vector3(d, d * ClayForm.HEIGHT_FRAC, d), at)


## Water: one pond at x > 5 m, 0.3 m deep.
func _pond(pos: Vector3) -> float:
	return 1.0 if pos.x - _origin.x > 5.0 and pos.y - _origin.y < 0.3 else 0.0


func test_bowl_holds_water() -> void:
	SandboxPhysics.wetness_provider = _pond
	var fired := _bowl("clay_fired", Vector3(6, 0.1, 0))
	await seconds(3.0)
	check(fired.water_kg > 0.4, "a bowl sitting in the pond fills (%.2f kg of water)" % fired.water_kg)
	var full := fired.water_kg
	# Lift it out onto dry ground.
	fired.global_position = Vector3(2, 0.1, 0)
	fired.linear_velocity = Vector3.ZERO
	# An unbaked (dried) bowl with the same water poured in.
	var unfired := _bowl("clay", Vector3(2, 0.1, 1))
	await frames(5)
	ClayForm.pour(unfired, full)
	await seconds(5.0)
	check(fired.water_kg > full * 0.95, "carried out, a baked bowl keeps its water (%.2f kg)" % fired.water_kg)
	check(fired.mass > fired.volume() * fired.mat.density + full * 0.9, "the water makes it heavier")
	var slumped := false
	var i := 0
	while i < int(HZ) * 120:
		if not is_instance_valid(unfired) or unfired.shape_kind == SandboxObject.Shape.SPHERE:
			slumped = true
			break
		i += 1
		await physics_frame
	check(slumped, "an unbaked bowl soaks up its water and slumps back into a lump (%.0f s)" % (i / HZ))
	await seconds(3.0)
	check(fired.water_kg > full * 0.9 and fired.shape_kind == SandboxObject.Shape.BOWL, "the baked one still holds it")
	# Tip it over.
	fired.apply_torque_impulse(Vector3(0, 0, 1) * 0.6)
	await seconds(3.0)
	check(fired.water_kg < full * 0.3, "tipped over, it spills (%.2f kg left)" % fired.water_kg)
	SandboxPhysics.wetness_provider = Callable()


func test_clay_fires_in_fire() -> void:
	var at := Vector3(0, 0, 0)
	var fire := await _campfire(at)
	var bowl := _bowl("clay", at + Vector3(0, 0.12, 0))
	var peak := 0.0
	var fired := false
	var i := 0
	while i < int(HZ) * 480:
		if i % int(HZ) == 0:
			_feed_fire(at, fire)
		peak = maxf(peak, bowl.temperature)
		if bowl.mat.name == "clay_fired":
			fired = true
			break
		i += 1
		await physics_frame
	check(fired, "a dry clay bowl in a fire bakes into pottery (%.0f s, hottest %.0f C)" % [i / HZ, peak])
	bowl.wetness = 0.8
	await seconds(1.0)
	check(bowl.mat.name == "clay_fired", "baked pottery doesn't go soft again when wet")


func test_meat_cooks_then_chars() -> void:
	var at := Vector3(0, 0, 0)
	var fire := await _campfire(at)
	var meat: SandboxObject = spawn("meat", at + Vector3(0, 0.12, 0))
	var raw_kcal := meat.food_kcal_per_kg()
	check(meat.food_germs() > 0.9, "raw meat carries germs")
	var cooked_at := -1.0
	var kcal_cooked := 0.0
	var charred := false
	var peak := 0.0
	var i := 0
	while i < int(HZ) * 300:
		if i % int(HZ) == 0:
			_feed_fire(at, fire)
		peak = maxf(peak, meat.temperature)
		if cooked_at < 0.0 and MaterialChanges.cooked(meat) >= 1.0:
			cooked_at = i / HZ
			kcal_cooked = meat.food_kcal_per_kg()
			check(meat.food_germs() < 0.01, "cooked through, the germs are gone (%.0f s, %.0f C)" % [cooked_at, meat.temperature])
			check(meat.temperature <= 101.0, "while it still has its water it stays at 100 C or below")
		if meat.mat.name == "charcoal":
			charred = true
			break
		i += 1
		await physics_frame
	check(cooked_at > 0.0, "meat over a fire cooks (hottest %.0f C)" % peak)
	check(kcal_cooked > raw_kcal * 1.2, "cooked meat gives more energy (%.0f vs %.0f kcal/kg)" % [kcal_cooked, raw_kcal])
	check(charred, "left on the fire long after, it turns to charcoal (%.0f s)" % (i / HZ))
	if charred:
		check(meat.food_kcal_per_kg() == 0.0, "charcoal is not food")
		check(charred and i / HZ > cooked_at + 20.0, "there is a good while between cooked and burnt")


func test_raw_meat_stays_raw() -> void:
	var meat: SandboxObject = spawn("meat", Vector3(0, 0.05, 0))
	await seconds(20.0)
	check(MaterialChanges.cooked(meat) == 0.0 and meat.mat.name == "meat", "meat lying in the air doesn't cook")
	check(meat.wetness > 0.6, "and doesn't dry out within minutes (wetness %.2f)" % meat.wetness)
