class_name LidarEyes
extends RefCounted
## A lidar view: many tiny dots, each knowing only how far away it landed and which
## colour is there. The agent aims the whole pattern and squeezes or spreads it: wide
## covers everything in front of it, tight puts every dot on one berry.
##
## Every dot has a fixed place in the pattern (dot 7 always looks to the same side of
## the aim), so a brain can learn what each one means. The pattern is a little denser
## in the middle. The first N dots cover the whole view evenly for any N, so worse
## eyes simply get fewer dots.

const DOT_DIM := 4        ## distance (0..1, 1 = nothing), r, g, b
const GAZE_DIM := 3       ## aim_side, aim_up, focus: what the brain is told about its eyes
const GROUPS := 24        ## dots are looked up in little neighbouring groups (speed only)
const BERRY_RADIUS := 0.045
const SPARSE := 0.1       ## radians; dots further apart than this test a whole vine first (speed only)
const STEP := 0.5         ## how far one full push moves the aim, in pattern sizes
const RELAX := 0.5        ## how strongly a wide gaze returns to straight ahead

var senses: AgentSenses:      ## (weak: the senses own these eyes)
	get: return _senses.get_ref()
var aim_side := 0.0       ## radians right of straight ahead
var aim_up := 0.0         ## radians above the gaze
var focus := 0.0          ## 0 = widest, 1 = tightest

## The last look, for the dot view: where each dot landed (INF = nothing) and its colour.
var points := PackedVector3Array()
var colors := PackedColorArray()

static var _pattern := PackedVector2Array()
static var _groups: Array = []   ## PackedInt32Array of dots per group

var _senses: WeakRef
var _max_side: float
var _max_up: float
var _max_down: float
var _wide: float
var _wide_up: float
var _tight: float


func _init(p_senses: AgentSenses) -> void:
	_senses = weakref(p_senses)
	_max_side = deg_to_rad(Tuning.num("senses", "aim_side_deg", 70.0))
	_max_up = deg_to_rad(Tuning.num("senses", "aim_up_deg", 50.0))
	_max_down = deg_to_rad(Tuning.num("senses", "aim_down_deg", 60.0))
	_wide = deg_to_rad(Tuning.num("senses", "fov_deg", 160.0)) * 0.5
	_wide_up = deg_to_rad(Tuning.num("senses", "look_up_down_deg", 50.0))
	_tight = deg_to_rad(Tuning.num("senses", "tightest_focus_deg", 6.0)) * 0.5


## Half the width and half the height of the pattern right now (radians).
func half_size() -> Vector2:
	var w := _wide * pow(_tight / _wide, focus)
	return Vector2(w, w * lerpf(_wide_up / _wide, 1.0, focus))


## Move the eyes (all values -1..1). A full step is half the pattern's size, so a tight
## focus moves in small steps and doesn't lose what it looks at. A wide, relaxed gaze
## sinks back to straight ahead by itself; a tight one hardly does. Without that, a
## newborn's eyes drift into a corner and it stares at the sky all day.
func steer(side: float, up: float, squeeze: float) -> void:
	var h := half_size()
	aim_side = clampf(aim_side + h.x * (side * STEP - RELAX * aim_side / _wide), -_max_side, _max_side)
	aim_up = clampf(aim_up + h.y * (up * STEP - RELAX * aim_up / _wide_up), -_max_down, _max_up)
	focus = clampf(focus + squeeze * Tuning.num("senses", "focus_per_tick", 0.35), 0.0, 1.0)


## What the brain is told about where its eyes point, each about -1..1 (focus 0..1).
func gaze() -> PackedFloat32Array:
	return PackedFloat32Array([aim_side / _max_side, aim_up / (_max_up if aim_up > 0.0 else _max_down), focus])


## Point the eyes at a place in the world (tests and tools; a brain has to steer).
func aim_at(at: Vector3, p_focus: float) -> void:
	var l := senses.body.eye_transform().affine_inverse() * at
	aim_side = clampf(atan2(l.x, -l.z), -_max_side, _max_side)
	aim_up = clampf(atan2(l.y, Vector2(l.x, l.z).length()), -_max_down, _max_up)
	focus = clampf(p_focus, 0.0, 1.0)


## One look: DOT_DIM numbers per dot. Also fills `points` and `colors`.
func look(n: int, sight: float) -> PackedFloat32Array:
	_make_pattern(n)
	var out := PackedFloat32Array()
	out.resize(n * DOT_DIM)
	points.resize(n)
	colors.resize(n)
	var senses := self.senses   # (looked up once)
	var eye := senses.body.eye_transform()
	var from := eye.origin
	senses._find_near_props(from, sight)
	var dirs := PackedVector3Array()
	dirs.resize(n)
	var h := half_size()
	for i in n:
		var side := aim_side + _pattern[i].x * h.x
		var up := clampf(aim_up + _pattern[i].y * h.y, -1.55, 1.55)
		dirs[i] = eye.basis * Vector3(sin(side) * cos(up), sin(up), -cos(side) * cos(up))
	# Everything the dots could touch, as [direction, half its angle, the thing]. First
	# only what is inside the whole pattern, then per group of dots.
	var mid := Vector3.ZERO
	for d in dirs:
		mid += d
	mid = mid.normalized()
	var spread := _spread(mid, dirs)
	var plants := []
	for p in senses._near_props:
		_add_if_seen(plants, p[0] - from, p[1], p, mid, spread, sight)
	var things := []
	for t in _things_near(from, sight):
		_add_if_seen(things, t[0] - from, t[1], t, mid, spread, sight)
	var space := senses.body.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.from = from
	q.collision_mask = Planet.OBJECT_LAYER | AgentBody.BODY_LAYER
	q.exclude = _not_these()
	for group in _groups:
		var its_dirs := PackedVector3Array()
		mid = Vector3.ZERO
		for i in group:
			if i < n:
				its_dirs.append(dirs[i])
				mid += dirs[i]
		if its_dirs.is_empty():
			continue
		mid = mid.normalized()
		spread = _spread(mid, its_dirs)
		var its_plants := []
		for c in plants:
			if mid.angle_to(c[0]) < spread + c[1]:
				its_plants.append(c[2])
		var solid := false
		var small := []
		for c in things:
			if mid.angle_to(c[0]) >= spread + c[1]:
				continue
			var t: Array = c[2]
			if t[2] == null:
				solid = true
				continue
			if spread > SPARSE:
				small.append(t)
				continue
			var line: PackedVector3Array = t[2]
			for k in maxi(1, line.size() - 1):
				var e := line[mini(k + 1, line.size() - 1)]
				var to := (line[k] + e) * 0.5 - from
				var half := line[k].distance_to(e) * 0.5 + float(t[3])
				if mid.angle_to(to) < spread + asin(minf(1.0, half / maxf(to.length(), 0.001))):
					small.append([(line[k] + e) * 0.5, half, PackedVector3Array([line[k], e]), t[3], t[4]])
		for i in group:
			if i < n:
				_dot(senses, i, from, dirs[i], sight, its_plants, small, space if solid else null, q, out)
	return out


static func _spread(mid: Vector3, dirs: PackedVector3Array) -> float:
	var out := 0.0
	for d in dirs:
		out = maxf(out, mid.angle_to(d))
	return out


static func _add_if_seen(list: Array, to: Vector3, r: float, what: Array, mid: Vector3, spread: float, sight: float) -> void:
	var d := to.length()
	if d > sight + r:
		return
	var half := PI if d <= r else asin(r / d)
	if mid.angle_to(to) < spread + half:
		list.append([to, half, what])


func _dot(senses: AgentSenses, i: int, from: Vector3, dir: Vector3, sight: float, plants: Array,
		small: Array, space: PhysicsDirectSpaceState3D, q: PhysicsRayQueryParameters3D, out: PackedFloat32Array) -> void:
	var reach := sight
	var col := Color.BLACK
	var g := senses._cast_mesh_nodes(0, from, dir, reach)
	if not g.is_empty():
		reach = g["distance"]
		col = g["color"]
	var w := senses._cast_water(from, dir, reach)
	if not w.is_empty():
		reach = w["distance"]
		col = w["color"]
	if not plants.is_empty():
		var p := senses._cast_props(from, dir, reach, plants)
		if not p.is_empty():
			reach = p["distance"]
			col = p["color"]
	for t in small:   # berries, ropes, vines
		var to: Vector3 = t[0] - from
		var along := to.dot(dir)
		if along < -t[1] or along > reach + t[1] or (to - dir * along).length_squared() > t[1] * t[1]:
			continue
		var line: PackedVector3Array = t[2]
		for k in maxi(1, line.size() - 1):
			var d := _hit_line(from, dir, line[k], line[mini(k + 1, line.size() - 1)], t[3])
			if d < reach:
				reach = d
				col = t[4]
	if space:
		q.to = from + dir * reach
		var r := space.intersect_ray(q)
		if not r.is_empty():
			reach = from.distance_to(r["position"])
			col = _color_of(r["collider"])
	var o := i * DOT_DIM
	out[o] = reach / sight
	if reach < sight:
		out[o + 1] = col.r
		out[o + 2] = col.g
		out[o + 3] = col.b
	points[i] = from + dir * reach if reach < sight else Vector3.INF
	colors[i] = col


## [centre, radius, points of a line, thickness, colour]. Berries are a line of one point;
## null instead of a line means "ask the physics".
func _things_near(from: Vector3, sight: float) -> Array:
	var out := []
	var b := senses.body
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and o.collision_layer != 0 and o != b.left.held_object and o != b.right.held_object:
			var r: float = o.max_dimension() * 0.6
			if from.distance_to(o.global_position) < sight + r:
				out.append([o.global_position, r, null])
	for a in b.get_tree().get_nodes_in_group("detail_watchers"):
		if a is AgentBody and a != b and from.distance_to(a.global_position) < sight + 2.0:
			out.append([a.global_position + a.up_dir() * a.height * 0.5, a.height, null])
	if senses.berries:
		var red := SandboxPhysics.material("berry").color
		for at in senses.berries.bunches_near(from, sight):
			out.append([at, BERRY_RADIUS, PackedVector3Array([at]), BERRY_RADIUS, red])
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb) or fb.pos.is_empty() or fb == b.left.held_flex or fb == b.right.held_flex:
			continue
		var box: AABB = fb.aabb()
		var r: float = box.size.length() * 0.5 + fb.radius
		if box.get_center().distance_to(from) < sight + r:
			out.append([box.get_center(), r, fb.pos, fb.radius, SandboxPhysics.material(fb.mat.name).color])
	return out


func _not_these() -> Array[RID]:
	var b := senses.body
	var out: Array[RID] = [b.get_rid()]
	for o in [b.left.held_object, b.right.held_object]:
		if o:
			out.append(o.get_rid())
	return out


static func _color_of(thing: Object) -> Color:
	if thing is SandboxObject:
		return Color(1.0, 0.55, 0.1) if thing.burning else thing._render_mat.albedo_color
	if thing is AgentBody:
		return Color(0.32, 0.42, 0.55)
	return Color(0.45, 0.43, 0.4)   # a test boulder


## How far along the ray it touches a thick line from a to b (INF = misses).
static func _hit_line(from: Vector3, dir: Vector3, a: Vector3, b: Vector3, thick: float) -> float:
	var ab := b - a
	var ao := a - from
	var s := 0.0
	var len2 := ab.length_squared()
	if len2 > 1e-8:
		var k := ab.dot(dir)
		var bottom := len2 - k * k
		if bottom > 1e-8:
			s = clampf((k * ao.dot(dir) - ab.dot(ao)) / bottom, 0.0, 1.0)
	var near := ao + ab * s
	var along := near.dot(dir)
	var miss2 := near.length_squared() - along * along
	if along <= 0.0 or miss2 > thick * thick:
		return INF
	return along - sqrt(thick * thick - miss2)


## Same formula as `dot_pattern` in ai/aiworld/interface.py.
static func _make_pattern(n: int) -> void:
	if _pattern.size() >= n:
		return
	_pattern.resize(n)
	_groups.clear()
	for k in GROUPS:
		_groups.append(PackedInt32Array())
	for i in n:
		var r := pow(fposmod(0.5 + i * 0.7548776662466927, 1.0), 0.65)
		var turn := fposmod(0.5 + i * 0.5698402909980532, 1.0)
		_pattern[i] = Vector2.from_angle(turn * TAU) * r
		# 8 in the middle, 16 around the edge.
		var k := int(turn * 8.0) if r < 0.6 else 8 + int(turn * 16.0)
		_groups[k].append(i)
