extends SceneTree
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


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			_only = a.substr(7)
	_run_all.call_deferred()


func _run_all() -> void:
	var tests := [
		"test_materials", "test_friction_fire", "test_friction_fire_far", "test_gentle_rub_no_fire", "test_gentle_rub_no_fire_far",
		"test_fire_spreads_wet_resists", "test_rope_hangs_stone", "test_weak_rope_tears",
		"test_wrap_lock_holds_bundle", "test_lod_dormant", "test_hand_strength",
		"test_throw", "test_knapping", "test_dry_stick_snaps", "test_sapling_springs_back",
		"test_sticky_attach",
	]
	for t in tests:
		if _only != "" and not (t in _only.split(",")):
			continue
		_origin = FAR_ORIGIN if t.ends_with("_far") else Vector3.ZERO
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
	await frames(int(s * 60.0))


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
		t += 1.0 / 60.0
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
	for i in 60 * 20:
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
	await frames(10)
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
	await frames(10)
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
	await frames(10)
	h.throw(Vector3(1, 0.3, 0), 1.0)
	await frames(3)
	check(stone.linear_velocity.length() > 4.0, "a thrown stone flies (%.1f m/s)" % stone.linear_velocity.length())
	check(not h.is_holding(), "throwing lets go")


## Smash flint with a big stone: it should split, and the pieces get sharp.
func test_knapping() -> void:
	var flint := obj("flint", SandboxObject.Shape.BOX, Vector3(0.14, 0.1, 0.12), Vector3(0, 0.05, 0))
	var pieces := []
	flint.broke.connect(func(_o, p): pieces.append_array(p))
	await frames(10)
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
	var h := make_hand(stick.pos[stick.count() - 1])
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
	var snapped := [false]
	sap.torn.connect(func(_a, _b): snapped[0] = true)
	await seconds(0.5)
	var tip := sap.count() - 1
	var rest_tip: Vector3 = sap.pos[tip]
	var h := make_hand(rest_tip)
	h.grab_flex(sap, tip)
	for i in 90:
		h.global_position = rest_tip + Vector3(0.8 * i / 90.0, -0.3 * i / 90.0, 0)
		await physics_frame
	var bent: Vector3 = sap.pos[tip]
	h.release()
	await seconds(2.0)
	check(not snapped[0], "green sapling bends without snapping")
	check(bent.x > 0.5, "it really bent (tip moved %.2f m)" % bent.x)
	check(absf(sap.pos[tip].x) < 0.25, "it springs back when let go (tip x=%.2f)" % sap.pos[tip].x)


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
	for i in 60:
		h.global_position = start + Vector3(0, 0.5 * i / 60.0, 0)
		await physics_frame
	await seconds(0.5)
	check(a.global_position.y > 0.25, "the glued stone comes along (y=%.2f)" % a.global_position.y)
	check(plain.global_position.y < 0.1, "the plain one stays put")
