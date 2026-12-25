extends SceneTree
## Physics steps per second (the project setting; tests time themselves by it).
var HZ := float(Engine.physics_ticks_per_second)


## Length of the step just taken (the step rate can change while running).
func _dt() -> float:
	return 1.0 / float(Engine.physics_ticks_per_second)


## Waits this much game time, whatever the step rate.
func game_seconds(s: float) -> void:
	var t := 0.0
	while t < s:
		await physics_frame
		t += _dt()
## Every kind of item against every other kind, the ground (flat box and
## terrain-style triangle mesh), a tree trunk, a hand and a vine. Looks for the
## five classic physics bugs:
##   tunnels  - goes through something it should hit
##   jitters  - shakes while it should lie still
##   sinks    - rests inside the thing it lies on
##   sticks   - hangs in the air / will not settle
##   explodes - gets flung away much faster than it arrived
## Run from the repo root:
##   godot --headless --fixed-fps 60 -s res://physics/test/collision_matrix.gd
## Prints one line per problem found and a summary table. Exit code 0 = none.
## --only=rest,stack,throw,hand,vine,slope runs some parts. --far runs 23.9 km out.

const RIGID := [
	"stick", "green_stick", "log", "stone", "flint", "grass_bundle",
	"leaf", "resin", "mud", "bone", "board", "berry", "clay", "meat",
]
const FAR_ORIGIN := Vector3(16900.0, 16900.0, 0.0)

var _root: Node3D
var _world: PhysicsSandboxWorld
var _origin := Vector3.ZERO
var _problems: Array = []
var _cases := 0
var _only := ""
var _rng := RandomNumberGenerator.new()
var _query := PhysicsShapeQueryParameters3D.new()
## Worst numbers seen, per kind: [max sink m, max jitter m, max speed m/s]
var _worst: Dictionary = {}


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			_only = a.substr(7)
		if a == "--far":
			_origin = FAR_ORIGIN
		if a.begins_with("--hz="):
			HZ = float(a.substr(5))
		if a == "--adaptive":
			HZ = 0.0
	# Steps per second: held at the project rate (or --hz=N); --adaptive lets
	# StepRate pick it as in the game.
	if HZ > 0.0:
		Engine.physics_ticks_per_second = int(HZ)
		SandboxPhysics.fixed_step_rate = int(HZ)
	_rng.seed = 7
	_run.call_deferred()


func _part(p: String) -> bool:
	return _only == "" or p in _only.split(",")


func _run() -> void:
	var t0 := Time.get_ticks_msec()
	if _part("rest"):
		await _test_rest(false)
		await _test_rest(true)
	if _part("stack"):
		await _test_stack()
	if _part("throw"):
		await _test_throw()
	if _part("hand"):
		await _test_hand()
	if _part("vine"):
		await _test_vine()
	if _part("slope"):
		await _test_slope()
	print("\nworst per kind (sink cm / jitter mm / top speed m/s):")
	for k in RIGID:
		if _worst.has(k):
			var w: Array = _worst[k]
			print("  %-13s %5.2f  %5.1f  %5.1f" % [k, w[0] * 100.0, w[1] * 1000.0, w[2]])
	print("\n%d cases, %d problems (%.0f s)" % [_cases, _problems.size(), (Time.get_ticks_msec() - t0) / 1000.0])
	for p in _problems:
		print("  PROBLEM: ", p)
	quit(1 if _problems.size() > 0 else 0)


# ---------------------------------------------------------------- scene

func _setup(trimesh: bool = false) -> void:
	SandboxPhysics.reset_registries()
	SandboxPhysics.use_flat_gravity(root.get_world_3d())
	_root = Node3D.new()
	root.add_child(_root)
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	if trimesh:
		# Like the planet terrain: a one-sided triangle soup, the easiest
		# thing to fall through.
		var s := ConcavePolygonShape3D.new()
		var f := PackedVector3Array()
		var e := 50.0
		for i in 10:
			for j in 10:
				var x0 := -e + i * 10.0
				var z0 := -e + j * 10.0
				f.append_array([Vector3(x0, 0, z0), Vector3(x0 + 10, 0, z0), Vector3(x0, 0, z0 + 10)])
				f.append_array([Vector3(x0 + 10, 0, z0), Vector3(x0 + 10, 0, z0 + 10), Vector3(x0, 0, z0 + 10)])
		s.set_faces(f)
		cs.shape = s
		ground.position = _origin
	else:
		var box := BoxShape3D.new()
		box.size = Vector3(100, 1, 100)
		cs.shape = box
		ground.position = _origin + Vector3(0, -0.5, 0)
	ground.add_child(cs)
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


func spawn(kind: String, at: Vector3) -> Node3D:
	return _world.spawn(kind, _origin + at, _root)


func _random_basis() -> Basis:
	return Basis.from_euler(Vector3(_rng.randf_range(-PI, PI), _rng.randf_range(-PI, PI), _rng.randf_range(-PI, PI)))


func _problem(what: String) -> void:
	_problems.append(what)
	print("  PROBLEM ", what)


func _note(kind: String, sink: float, jitter: float, speed: float) -> void:
	var w: Array = _worst.get(kind, [0.0, 0.0, 0.0])
	_worst[kind] = [maxf(w[0], sink), maxf(w[1], jitter), maxf(w[2], speed)]


## How deep o sits inside anything else (m), from the engine's own shape test.
func _sink(o: SandboxObject, only: Object = null) -> float:
	var cs := o.get_child(0) as CollisionShape3D
	_query.shape = cs.shape
	_query.transform = o.global_transform
	_query.exclude = [o.get_rid()]
	_query.collision_mask = 3
	_query.margin = 0.0
	var pts := o.get_world_3d().direct_space_state.collide_shape(_query, 32)
	var deepest := 0.0
	var i := 0
	while i + 1 < pts.size():
		var d: float = pts[i].distance_to(pts[i + 1])
		if only == null or _is_inside(pts[i + 1], only):
			deepest = maxf(deepest, d)
		i += 2
	return deepest


func _is_inside(p: Vector3, o: Object) -> bool:
	if o is SandboxObject:
		var q: Vector3 = (o as SandboxObject).global_transform.affine_inverse() * p
		var hs: Vector3 = (o as SandboxObject).size * 0.5 + Vector3.ONE * 0.01
		return absf(q.x) <= hs.x and absf(q.y) <= hs.y and absf(q.z) <= hs.z
	return true


## Watches objects for `secs`, returns per object [top speed, jitter, end speed].
## Jitter = how far it wandered back and forth in the last half second minus how
## far it really got (rolling away is fine, shaking on the spot is not).
func _watch(objs: Array, secs: float) -> Array:
	var top: Array = []
	var path: Array = []
	var start: Array = []
	var last: Array = []
	for o in objs:
		top.append(0.0)
		path.append(0.0)
		start.append(Vector3.ZERO)
		last.append(o.global_position if is_instance_valid(o) else Vector3.ZERO)
	var t := 0.0
	var window := false
	while t < secs:
		await physics_frame
		t += _dt()
		var open_now := not window and t >= secs - 0.5
		if open_now:
			window = true
		for k in objs.size():
			var o = objs[k]
			if not is_instance_valid(o):
				continue
			top[k] = maxf(top[k], o.linear_velocity.length())
			if open_now:
				start[k] = o.global_position
				path[k] = 0.0
			path[k] += o.global_position.distance_to(last[k])
			last[k] = o.global_position
	var out: Array = []
	for k in objs.size():
		var o = objs[k]
		if not is_instance_valid(o):
			out.append([0.0, 0.0, 0.0])
			continue
		var jitter: float = path[k] - o.global_position.distance_to(start[k])
		out.append([top[k], jitter, o.linear_velocity.length()])
	return out


# ---------------------------------------------------------------- tests

## Each item dropped on flat ground and on triangle terrain must come to rest
## on top: not inside, not shaking, not hovering.
func _test_rest(trimesh: bool) -> void:
	var gname := "triangle terrain" if trimesh else "flat ground"
	print("--- rest on ", gname)
	_setup(trimesh)
	var objs: Array = []
	var x := -12.0
	for k in RIGID:
		for rep in 2:
			var o: SandboxObject = spawn(k, Vector3(x, 0.4, rep * 3.0))
			o.global_basis = _random_basis()
			objs.append(o)
		x += 2.0
	await game_seconds(2.5)
	var res := await _watch(objs, 1.5)
	for i in objs.size():
		_cases += 1
		var o = objs[i]
		var k: String = RIGID[i / 2]
		if not is_instance_valid(o):
			_problem("%s vanished while resting on the %s" % [k, gname])
			continue
		var r: Array = res[i]
		var sink: float = _sink(o)
		var below: bool = o.global_position.y - _origin.y < -0.02
		_note(k, sink, r[1], r[0])
		if below:
			_problem("%s fell through the %s" % [k, gname])
		elif sink > 0.012:
			_problem("%s sinks %.1f cm into the %s" % [k, sink * 100.0, gname])
		if r[1] > 0.003:
			_problem("%s jitters on the %s (%.1f mm)" % [k, gname, r[1] * 1000.0])
		if r[2] > 0.05 and not o.sleeping:
			_problem("%s does not settle on the %s (%.2f m/s after 4 s)" % [k, gname, r[2]])
	await _teardown()


## Every item dropped onto every item. 144 pairs, 6 at a time.
func _test_stack() -> void:
	print("--- every item dropped on every item")
	var pairs: Array = []
	for a in RIGID:
		for b in RIGID:
			pairs.append([a, b])
	var batch := 12
	var i := 0
	while i < pairs.size():
		_setup()
		var lot: Array = []
		for j in range(i, mini(i + batch, pairs.size())):
			var p: Array = pairs[j]
			var at := Vector3((j - i) * 2.5 - 14.0, 0.0, 0.0)
			var under: SandboxObject = spawn(p[1], at + Vector3(0, 0.4, 0))
			# Lying down the way it would fall (a log on its side, not on end).
			under.global_basis = _random_basis()
			lot.append([p[0], p[1], under, null])
		await game_seconds(2.5)   # the bottom one settles
		for e in lot:
			if not is_instance_valid(e[2]):
				print("  (%s broke while lying on the ground)" % e[1])
				continue
			var under: SandboxObject = e[2]
			var top_y := under.global_position.y + under.max_dimension() * 0.5
			var o: SandboxObject = spawn(e[0], Vector3.ZERO)
			o.global_position = Vector3(under.global_position.x + _rng.randf_range(-0.02, 0.02), top_y + 0.35, under.global_position.z)
			o.global_basis = _random_basis()
			e[3] = o
		var objs: Array = []
		for e in lot:
			objs.append(e[3])
			objs.append(e[2])
		var res := await _watch(objs, 4.0)
		for n in lot.size():
			_cases += 1
			var e: Array = lot[n]
			if not is_instance_valid(e[3]) or not is_instance_valid(e[2]):
				print("  (%s dropped on %s: %s broke)" % [e[0], e[1], "the bottom one" if not is_instance_valid(e[2]) else "the top one"])
				continue
			var top: SandboxObject = e[3]
			var under: SandboxObject = e[2]
			var rt: Array = res[n * 2]
			var ru: Array = res[n * 2 + 1]
			var sink := _sink(top, under)
			_note(e[0], sink, rt[1], rt[0])
			var what := "%s dropped on %s" % [e[0], e[1]]
			# Falling 0.35 m gives ~2.6 m/s. Much faster = flung by the solver.
			if rt[0] > 7.0 or ru[0] > 7.0:
				_problem("%s: explodes (%.1f / %.1f m/s)" % [what, rt[0], ru[0]])
			if sink > 0.015:
				_problem("%s: sinks in %.1f cm" % [what, sink * 100.0])
			if top.global_position.y < under.global_position.y - 0.05 and _overlaps_xz(top, under):
				_problem("%s: went through it" % what)
			# A log that slid off another log may still be rolling slowly.
			if maxf(rt[2], ru[2]) > 0.5:
				_problem("%s: still moving after 4 s (%.2f / %.2f m/s)" % [what, rt[2], ru[2]])
			elif (rt[1] > 0.003 and rt[2] < 0.05) or (ru[1] > 0.003 and ru[2] < 0.05):
				# Shaking on the spot (a thing rolling away on a curve is fine).
				_problem("%s: jitters (%.1f / %.1f mm)" % [what, rt[1] * 1000.0, ru[1] * 1000.0])
		await _teardown()
		i += batch


func _overlaps_xz(a: SandboxObject, b: SandboxObject) -> bool:
	var d := a.global_position - b.global_position
	d.y = 0.0
	return d.length() < b.cross_radius() * 0.8


## Thrown hard at a tree trunk, a lying board and the triangle ground: nothing
## may come out the other side.
func _test_throw() -> void:
	print("--- fast throws")
	_setup(true)
	# A trunk like the planet's trees (static cylinder, radius 0.2 m).
	var trunk := StaticBody3D.new()
	var tcs := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = 0.2
	cyl.height = 4.0
	tcs.shape = cyl
	trunk.add_child(tcs)
	trunk.position = _origin + Vector3(0, 2.0, -10.0)
	trunk.collision_layer = 1
	_root.add_child(trunk)
	var x := -14.0
	var throws: Array = []
	for k in RIGID:
		if k == "log":
			continue
		# 1: at the trunk, 25 m/s sideways.
		var a: SandboxObject = spawn(k, Vector3(0, 1.0, -12.0))
		a.linear_velocity = Vector3(0, 0, 25.0)
		a.global_basis = _random_basis()
		# 2: straight down at a board lying on the ground, 25 m/s.
		var board: SandboxObject = spawn("board", Vector3(x, 0.03, 4.0))
		var b: SandboxObject = spawn(k, Vector3(x, 1.0, 4.0))
		b.linear_velocity = Vector3(0, -25.0, 0)
		b.global_basis = _random_basis()
		# 3: straight down at the ground, 40 m/s.
		var c: SandboxObject = spawn(k, Vector3(x, 2.0, 8.0))
		c.linear_velocity = Vector3(0, -40.0, 0)
		c.global_basis = _random_basis()
		throws.append([k, a, board, b, c])
		x += 2.5
		# One trunk shot at a time so they don't hit each other.
		await game_seconds(0.666667)
		_cases += 1
		if is_instance_valid(a) and a.global_position.z > _origin.z - 10.0 + 0.25 and absf(a.global_position.x - _origin.x) < 0.25:
			_problem("%s thrown at a tree trunk went through it" % k)
		if is_instance_valid(a):
			a.queue_free()
	await game_seconds(1.0)
	for t in throws:
		_cases += 2
		var k: String = t[0]
		var board = t[2]
		var b = t[3]
		var c = t[4]
		if is_instance_valid(b) and is_instance_valid(board) and b.global_position.y < board.global_position.y - 0.01 and _overlaps_xz(b, board):
			_problem("%s thrown down at a board went through it" % k)
		if is_instance_valid(c) and c.global_position.y - _origin.y < -0.02:
			_problem("%s thrown down at the ground fell through it" % k)
		if is_instance_valid(board) and board.global_position.y - _origin.y < -0.02:
			_problem("a board hit by a %s was knocked through the ground" % k)
	await _teardown()


## A hand swings each item fast through a log lying on the ground.
func _test_hand() -> void:
	print("--- hand swings things through a log")
	for k in RIGID:
		if k == "log" or k == "board":
			continue
		_setup()
		var log_o: SandboxObject = spawn("log", Vector3(0, 0.11, 0))
		log_o.global_basis = Basis(Vector3.RIGHT, PI * 0.5)   # lying along z
		await game_seconds(0.5)
		var o: SandboxObject = spawn(k, Vector3(-0.8, 0.15, 0))
		var h := Hand.new()
		_root.add_child(h)
		h.global_position = o.global_position
		await frames(1)
		h.grab()
		await frames(5)
		var deepest := 0.0
		var top := 0.0
		var lowest_top := INF   # how high it was while crossing the log
		var t := 0.0
		while t < 0.6:
			h.global_position = _origin + Vector3(-0.8 + t * 6.0, 0.15, 0)
			await physics_frame
			t += _dt()
			if not is_instance_valid(o) or not is_instance_valid(log_o):
				break
			deepest = maxf(deepest, _sink(o, log_o))
			top = maxf(top, log_o.linear_velocity.length())
			if absf(o.global_position.x - log_o.global_position.x) < 0.05:
				lowest_top = minf(lowest_top, o.global_position.y + o.min_dimension() * 0.5)
		_cases += 1
		if is_instance_valid(o) and is_instance_valid(log_o):
			_note(k, 0.0, 0.0, top)
			if deepest > 0.03:
				_problem("%s swung by hand cuts %.1f cm into a log" % [k, deepest * 100.0])
			# Crossing the log's line lower than its top = went through, not over.
			if lowest_top < log_o.global_position.y + 0.11 - 0.03:
				_problem("%s swung by hand passed through a log (top %.2f m, log top %.2f m)" % [k, lowest_top - _origin.y, log_o.global_position.y + 0.11 - _origin.y])
			if top > 6.0:
				_problem("a log hit by a hand-swung %s is flung at %.1f m/s" % [k, top])
		await _teardown()


## A vine dropped across each item must lie over it, not through it.
func _test_vine() -> void:
	print("--- vine dropped across each item")
	_setup()
	var setups: Array = []
	var x := -14.0
	for k in RIGID:
		var o: SandboxObject = spawn(k, Vector3(x, 0.3, 0))
		setups.append([k, o, null])
		x += 2.5
	await game_seconds(1.5)
	for s in setups:
		if not is_instance_valid(s[1]):
			continue
		var o: SandboxObject = s[1]
		var v: FlexBody = spawn("vine", Vector3(o.global_position.x - _origin.x, o.global_position.y - _origin.y + o.max_dimension() * 0.5 + 0.3, 0.0))
		s[2] = v
	await game_seconds(3)
	for s in setups:
		_cases += 1
		if not is_instance_valid(s[1]) or not is_instance_valid(s[2]):
			print("  (%s or its vine vanished)" % s[0])
			continue
		var o: SandboxObject = s[1]
		var v: FlexBody = s[2]
		var deepest := 0.0
		for p in v.pos:
			var pen := v._penetration(p, o)
			if not pen.is_empty():
				deepest = maxf(deepest, pen[1])
		var under := 0
		for p in Array(v.pos).map(func(q): return q + v.origin):
			if p.y < _origin.y - 0.02:
				under += 1
		if deepest > v.radius + 0.01:
			_problem("vine cuts %.1f cm into a %s" % [deepest * 100.0, s[0]])
		if under > 0:
			_problem("%d vine bits fell through the ground next to a %s" % [under, s[0]])
		var moving := 0.0
		for i in v.pos.size():
			moving = maxf(moving, (v.pos[i] - v.prev[i]).length() / _dt())
		if moving > 0.2 and not v.resting:
			_problem("vine on a %s still twitches (%.2f m/s)" % [s[0], moving])
	await _teardown()


## Like the starter pile on a hillside: every item and two vines spawned
## 0.2 m above the slope under their middle, turned flat the way main.gd does.
## Long things start partly inside the hill. Nothing may jump, break, or fall
## out of the world.
func _test_slope() -> void:
	print("--- starter pile on a 25 degree hillside")
	_setup(false)
	var a := deg_to_rad(25.0)
	var sb := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var shape := ConcavePolygonShape3D.new()
	var f := PackedVector3Array()
	for i in 40:
		var x0 := -10.0 + i * 0.5
		var y0 := tan(a) * x0
		var y1 := tan(a) * (x0 + 0.5)
		f.append_array([Vector3(x0, y0, -20), Vector3(x0 + 0.5, y1, -20), Vector3(x0, y0, 20)])
		f.append_array([Vector3(x0 + 0.5, y1, -20), Vector3(x0 + 0.5, y1, 20), Vector3(x0, y0, 20)])
	shape.set_faces(f)
	cs.shape = shape
	sb.add_child(cs)
	sb.position = _origin + Vector3(0, 2.0, 0)
	sb.collision_layer = 1
	_root.add_child(sb)
	var ground_y := func(p: Vector3) -> float: return _origin.y + 2.0 + tan(a) * (p.x - _origin.x)
	var objs: Array = []
	var broke: Array = []
	var z := -10.0
	for k in RIGID:
		var at := Vector3(0.0, 0.0, z)
		at.y = ground_y.call(_origin + at) - _origin.y + 0.2
		var o: SandboxObject = spawn(k, at)
		o.global_basis = Basis(Vector3.FORWARD, Vector3.UP, Vector3.RIGHT).orthonormalized() if _rng.randf() < 0.5 else Basis.IDENTITY
		o.broke.connect(func(_o, _p): broke.append(k))
		objs.append([k, o])
		z += 1.6
	var vines: Array = []
	for vz in [z, z + 1.0]:
		var at := Vector3(0.0, 0.0, vz)
		at.y = ground_y.call(_origin + at) - _origin.y + 0.1
		vines.append(spawn("vine", at))
	var jumped: Array = []
	var tt := 0.0
	while tt < 4.0:
		await physics_frame
		tt += _dt()
		if tt < 1.0:
			for e in objs:
				var o = e[1]
				if is_instance_valid(o) and o.linear_velocity.y > 2.0 and not jumped.has(e[0]):
					jumped.append(e[0])
	for e in objs:
		_cases += 1
		var o = e[1]
		if not is_instance_valid(o):
			continue
		if o.global_position.y < ground_y.call(o.global_position) - 0.05:
			_problem("%s spawned on a hillside ended up inside the hill" % e[0])
	for k in jumped:
		_problem("%s spawned on a hillside jumped up by itself" % k)
	for k in broke:
		_problem("%s spawned on a hillside broke by itself" % k)
	for v in vines:
		_cases += 1
		var under := 0
		for p in Array(v.pos).map(func(q): return q + v.origin):
			if p.y < ground_y.call(p) - 0.01:
				under += 1
		if under > 0:
			_problem("vine laid on a hillside: %d of %d bits under the ground" % [under, v.pos.size()])
	await _teardown()
