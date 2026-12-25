class_name FlexBody
extends Node3D
## A rope, vine or thin bendy piece of wood, simulated as a chain of particles
## (Verlet integration + distance constraints).
##
## - Low bend stiffness = rope/vine, high bend stiffness = green sapling or thin stick.
## - Particles collide with SandboxObjects (analytic shapes), the static world
##   (physics queries) and other flex bodies (spatial hash, done by FlexSystem).
## - Pulls on rigid bodies it is tied to, both ways.
## - Tears when pulled harder than the material can take; snaps when bent past its limit.
## - Friction lock: when a settled wrap goes around things enough turns, the wrap
##   locks (capstan effect) and holds the bundle together. See FrictionLock.

signal torn(body: FlexBody, new_piece: FlexBody)
signal locked(body: FlexBody, lock: FrictionLock)
signal unlocked(body: FlexBody, lock: FrictionLock)
signal leaf_dropped(body: FlexBody, leaf: SandboxObject)
signal pulled_loose(body: FlexBody, index: int)   ## a pin with a hold force gave way (vine pulled off a tree)

var mat: SandboxMaterial
var radius: float = 0.01
var segment_length: float = 0.05
var bend_stiffness: float = 0.0     ## 0..1
var dormant: bool = false

## Bit positions, RELATIVE TO `origin` (world = origin + pos[i]; use world()).
## 24 km from the planet centre a float only steps every 2 mm, and one step of
## gravity is under 1 mm, so in world coordinates it was rounded away: loose
## vines floated and buzzed and never rested. Near zero there's room to spare.
var origin := Vector3.ZERO
var pos := PackedVector3Array()
var prev := PackedVector3Array()
var inv_mass := PackedFloat32Array()   ## 0 = pinned
var particle_mass: float = 0.01

## Per particle: SandboxObject touched recently (or null) and time left in memory.
var contact_body: Array = []
var contact_timer := PackedFloat32Array()
var self_contact_timer := PackedFloat32Array()

## index -> {"node": Node3D or null, "local": Vector3, "world": Vector3}
var pins: Dictionary = {}
## index -> measured pull force on that pin last step (N). Hands read this.
var pin_force: Dictionary = {}

var locks: Array = []                  ## FrictionLock

# thermal
var temperature: float = 15.0
var burning: bool = false
var burn_progress: float = 0.0

var segment_force := PackedFloat32Array()   ## rope tension per segment last step (N)
var cord_tension: Array = []                  ## [pin_a, pin_b, tension N] per tight section

var _bend_rest: float = 0.0
var _body_impulses: Dictionary = {}    ## instance_id -> [body, impulse, point_sum, count]
var _multimesh: MultiMeshInstance3D
var _lock_cooldown: float = 0.0
## World step / base substeps: pushes on rigid bodies are sized to the world
## step, so they don't overshoot when the rope takes more substeps at 30.
var body_h: float = 1.0 / 120.0
var _pin_from := {}   ## pinned index -> world target at the end of the last world step
var _lock_check_accum: float = 0.0
var _render_mat: StandardMaterial3D
var _splitting := false
var resting := false            ## asleep: lying still, skipped until disturbed
var _still_frames := 0
var _frame_start := PackedVector3Array()
var leaves: FlexLeaves = null          ## leaves on a branch (pictures until they come off)
var rest_pose := PackedVector3Array()   ## rooted plants: where each bit sits when left alone
var rest_pull := PackedFloat32Array()   ## how hard each bit is pulled back there (per iteration)
var _spawn_checks := 30          ## steps left of full under-the-ground checks
var _check_cursor := 0
var _aabb_cache := AABB()
var _aabb_frame := -1
var _last_h: float = 1.0 / 120.0


## Build a straight chain from a to b. Bend stiffness defaults to (1 - flexibility).
static func create(material_name: String, a: Vector3, b: Vector3, thickness: float, segments: int = -1, stiffness: float = -1.0) -> FlexBody:
	var fb := FlexBody.new()
	fb.setup(material_name, a, b, thickness, segments, stiffness)
	return fb


## Build a chain through given points (e.g. a rope already wrapped around something).
static func create_from_points(material_name: String, points: PackedVector3Array, thickness: float, stiffness: float = -1.0) -> FlexBody:
	var fb := FlexBody.new()
	fb.setup(material_name, points[0], points[points.size() - 1], thickness, points.size() - 1, stiffness)
	var total := 0.0
	for i in points.size() - 1:
		total += points[i].distance_to(points[i + 1])
	fb.segment_length = total / (points.size() - 1)
	fb._bend_rest = fb.segment_length * 2.0
	fb.particle_mass = max(0.0005, fb.mat.density * PI * fb.radius * fb.radius * fb.segment_length)
	for i in points.size():
		fb.pos[i] = points[i] - fb.origin
		fb.prev[i] = fb.pos[i]
		fb.inv_mass[i] = 1.0 / fb.particle_mass
	return fb


func setup(material_name: String, a: Vector3, b: Vector3, thickness: float, segments: int = -1, stiffness: float = -1.0) -> void:
	mat = SandboxPhysics.material(material_name)
	radius = thickness * 0.5
	var length := a.distance_to(b)
	if segments <= 0:
		segments = clampi(int(round(length / max(thickness * 2.5, 0.02))), 2, 120)
	segment_length = length / segments
	bend_stiffness = stiffness if stiffness >= 0.0 else clampf(1.0 - mat.flexibility, 0.0, 1.0)
	_bend_rest = segment_length * 2.0
	particle_mass = max(0.0005, mat.density * PI * radius * radius * segment_length)
	pos.resize(segments + 1)
	prev.resize(segments + 1)
	inv_mass.resize(segments + 1)
	contact_timer.resize(segments + 1)
	self_contact_timer.resize(segments + 1)
	segment_force.resize(segments)
	contact_body.resize(segments + 1)
	origin = a
	for i in segments + 1:
		var p := (b - a) * (float(i) / segments)
		pos[i] = p
		prev[i] = p
		inv_mass[i] = 1.0 / particle_mass
		contact_timer[i] = 0.0
		self_contact_timer[i] = 0.0
		contact_body[i] = null
	name = "%s_flex" % mat.name


func _ready() -> void:
	top_level = true
	global_transform = Transform3D(Basis.IDENTITY, origin)
	if not SandboxPhysics.flex_bodies.has(self):
		SandboxPhysics.flex_bodies.append(self)
	temperature = SandboxPhysics.ambient_temp_at(center())
	_build_render()


func _exit_tree() -> void:
	SandboxPhysics.flex_bodies.erase(self)


func count() -> int:
	return pos.size()


## Where bit i is in the world.
func world(i: int) -> Vector3:
	return origin + pos[i]


func center() -> Vector3:
	if pos.is_empty():
		return origin
	return origin + (pos[0] + pos[pos.size() - 1] + pos[pos.size() / 2]) / 3.0


## Moves `origin` to the middle of the rope when the rope has wandered off it,
## so the numbers stay small. Nothing moves in the world.
func _rebase() -> void:
	if pos.is_empty():
		return
	var c := (pos[0] + pos[pos.size() - 1] + pos[pos.size() / 2]) / 3.0
	if c.length_squared() < 400.0:
		return
	origin += c
	for i in pos.size():
		pos[i] -= c
		prev[i] -= c
	for i in rest_pose.size():
		rest_pose[i] -= c
	for i in _frame_start.size():
		_frame_start[i] -= c
	for i in _rest_ref.size():
		_rest_ref[i] -= c
	if is_inside_tree():
		global_transform = Transform3D(Basis.IDENTITY, origin)


func aabb() -> AABB:
	# A resting rope doesn't move: reuse the box (hundreds of sleeping plants
	# near agents are asked for it every frame).
	if resting and _aabb_frame >= 0:
		return _aabb_cache
	var box := AABB(pos[0], Vector3.ZERO)
	for p in pos:
		box = box.expand(p)
	box.position += origin
	_aabb_cache = box.grow(radius)
	_aabb_frame = 0 if resting else -1
	return _aabb_cache


func distance_to_point(p: Vector3) -> float:
	p -= origin
	var best := INF
	for i in range(0, pos.size(), 2):
		best = min(best, pos[i].distance_to(p))
	return best


func nearest_particle(p: Vector3) -> int:
	p -= origin
	var best := INF
	var idx := -1
	for i in pos.size():
		var d := pos[i].distance_squared_to(p)
		if d < best:
			best = d
			idx = i
	return idx


func total_length() -> float:
	return segment_length * (pos.size() - 1)


# ---------------------------------------------------------------- pins

## Pin particle i. node = null pins it to a fixed world point.
## A SandboxObject node couples both ways; any other Node3D (a hand) is kinematic.
## The loose ends past the first and last pin just hang. A chain of 80 bits
## solved only by sharing corrections converged so slowly that a 2.4 m vine
## hanging from a branch stretched by 30 cm, and then a hand holding its end
## "felt" a huge fake pull. Here each bit is simply kept within one segment of
## the one before it, counting out from the pin (no stretching, only that).
func _hang_tails(n: int) -> void:
	if pins.is_empty():
		return
	# Only ropes hanging from something fixed (a branch): one held in a hand
	# is being worked (wound, tied) and keeps the softer old behaviour.
	var first := n
	var last := -1
	for k in pins.keys():
		var nd = pins[k]["node"]
		if nd != null and not (nd is StaticBody3D):
			return
		first = mini(first, k)
		last = maxi(last, k)
	# Only the freely hanging part: stop at the first bit that touches
	# something, or a rope wound round a stick would be pulled through it.
	var limit := segment_length * 1.002
	for i in range(last, n - 1):
		if contact_timer[i + 1] > 0.0 or self_contact_timer[i + 1] > 0.0:
			break
		var d := pos[i + 1] - pos[i]
		var l := d.length()
		if l > limit and inv_mass[i + 1] > 0.0:
			# Move prev along too: the clamp must not turn into speed (it did,
			# and hanging vines shook forever where the gravity is tilted).
			var fix := pos[i] + d * (limit / l) - pos[i + 1]
			pos[i + 1] += fix
			prev[i + 1] += fix
	for i in range(first, 0, -1):
		if contact_timer[i - 1] > 0.0 or self_contact_timer[i - 1] > 0.0:
			break
		var d := pos[i - 1] - pos[i]
		var l := d.length()
		if l > limit and inv_mass[i - 1] > 0.0:
			var fix := pos[i] + d * (limit / l) - pos[i - 1]
			pos[i - 1] += fix
			prev[i - 1] += fix


## Makes the current shape the one it springs back to. `root` and `tip` are
## the pull back per solver pass at the first and last bit (0..1); in between
## it falls off with the square of the distance from the root.
func set_rest_shape(root: float, tip: float) -> void:
	rest_pose = pos.duplicate()
	rest_pull.resize(pos.size())
	var n := pos.size()
	for i in n:
		var t: float = float(i) / maxf(n - 1, 1)
		rest_pull[i] = lerpf(root, tip, 1.0 - (1.0 - t) * (1.0 - t))


## `hold` > 0: the pin lets go when the rope pulls on it harder than that (N),
## like a vine torn down from the branch it grows on.
func pin(i: int, node: Node3D = null, world_point: Vector3 = Vector3.INF, hold: float = 0.0) -> void:
	if i < 0 or i >= pos.size():
		return
	wake()
	var wp := world(i) if world_point == Vector3.INF else world_point
	var local := wp
	if node != null:
		local = node.global_transform.affine_inverse() * wp
	pins[i] = {"node": node, "local": local, "world": wp, "hold": hold}
	inv_mass[i] = 0.0
	pos[i] = wp - origin
	prev[i] = pos[i]


func _let_go(i: int) -> void:
	if pins.has(i) and pins[i].get("hold", 0.0) > 0.0:
		unpin(i)
		pulled_loose.emit(self, i)


func unpin(i: int) -> void:
	wake()
	_pin_from.erase(i)
	if pins.has(i):
		pins.erase(i)
		pin_force.erase(i)
		inv_mass[i] = 1.0 / particle_mass


func is_pinned_to(i: int, node: Node3D) -> bool:
	return pins.has(i) and pins[i]["node"] == node


func _pin_target(pin_data: Dictionary) -> Vector3:
	var node = pin_data["node"]
	if node == null:
		return pin_data["world"]
	if not is_instance_valid(node):
		return pin_data["world"]
	return node.global_transform * pin_data["local"]


func _pin_dynamic_body(i: int) -> SandboxObject:
	if not pins.has(i):
		return null
	var node = pins[i]["node"]
	if node is SandboxObject and is_instance_valid(node) and not node.freeze:
		return node
	return null


# ---------------------------------------------------------------- simulation (called by FlexSystem)

## True when a hand or moving body holds one of our pins (keeps the rope awake).
## A hand (not a rigid body) holds one of the bits: someone is tying or pulling it.
func held_by_hand() -> bool:
	for i in pins.keys():
		var node = pins[i]["node"]
		if node != null and is_instance_valid(node) and not (node is RigidBody3D):
			return true
	return false


func has_moving_pins() -> bool:
	for i in pins.keys():
		var node = pins[i]["node"]
		if node == null or not is_instance_valid(node):
			continue
		if node is RigidBody3D:
			if not node.sleeping and node.linear_velocity.length_squared() > 0.0004:
				return true
		else:
			return true   # hands etc.
	return false


## Rope-rope contacts are needed when wrapped (touching things) or near another rope.
func wants_flex_contacts(others: Array) -> bool:
	for i in contact_timer.size():
		if contact_timer[i] > 0.0:
			return true
	var box := aabb()
	for o in others:
		if o != self and box.intersects(o.aabb()):
			return true
	return false


## Built already at rest (a plant in its grown shape): skip settling.
func start_asleep() -> void:
	resting = true
	_still_frames = 31
	_spawn_checks = 0
	for i in pos.size():
		prev[i] = pos[i]


func wake() -> void:
	resting = false
	_aabb_frame = -1
	_still_frames = 0


## frac: how far through the world step this substep ends (0..1]. Pinned bits
## (a hand holding the rope) move there smoothly instead of jumping the whole
## world step in the first substep, which at 30 steps a second pulled the rope
## through the stick it was wound on.
func begin_substep(h: float, frac := 1.0) -> void:
	_last_h = h
	if _frame_start.size() != pos.size() or _frame_start.is_empty():
		_frame_start = pos.duplicate()
	var damping: float = SandboxPhysics.t("flex", "damping", 0.995)
	var max_speed: float = SandboxPhysics.t("flex", "max_speed", 25.0)
	var g := SandboxPhysics.gravity_at(center())
	var gh2 := g * h * h
	var dead: Array = []
	for i in pins.keys():
		var nd = pins[i]["node"]
		if nd != null and not is_instance_valid(nd):
			dead.append(i)
	for i in dead:
		unpin(i)
	for i in pos.size():
		if inv_mass[i] == 0.0:
			var target := pos[i]
			if pins.has(i):
				var now := _pin_target(pins[i])
				var from: Vector3 = _pin_from.get(i, now)
				if from.distance_squared_to(now) > 0.25:
					from = now   # teleported or newly pinned
				target = from.lerp(now, frac) - origin
				if frac >= 0.999:
					_pin_from[i] = now
			prev[i] = pos[i]
			pos[i] = target
			continue
		var v := (pos[i] - prev[i]) * damping
		# Nothing real in a rope moves faster than this; past it the solver is
		# blowing up (a bit caught between two colliders), so don't let it fling.
		var vmax := max_speed * h
		if v.length_squared() > vmax * vmax:
			v = v.normalized() * vmax
		prev[i] = pos[i]
		pos[i] += v + gh2


func solve_constraints(h: float) -> void:
	var n := pos.size()
	for i in n - 1:
		var j := i + 1
		var wi := inv_mass[i]
		var wj := inv_mass[j]
		var ws := wi + wj
		if ws <= 0.0:
			continue
		var d := pos[j] - pos[i]
		var len := d.length()
		if len < 1e-7:
			continue
		var corr := d * ((len - segment_length) / len)
		pos[i] += corr * (wi / ws)
		pos[j] -= corr * (wj / ws)
	if bend_stiffness > 0.001:
		# Straightness, the symmetric way (triangle bending): each middle bit is
		# pulled toward the centre of itself and its two neighbours, and the
		# neighbours toward it, weighted by mass. The old one-sided "continue
		# the line" rule made a sagging sapling zig-zag by 50 degrees per joint
		# until it snapped by itself.
		var k := minf(bend_stiffness * float(SandboxPhysics.t("flex", "bend_gain", 1.0)), 1.0)
		for i in range(1, n - 1):
			var a := i - 1
			var b := i + 1
			var wa := inv_mass[a]
			var wi := inv_mass[i]
			var wb := inv_mass[b]
			var W := wa + 2.0 * wi + wb
			if W <= 0.0:
				continue
			var d := (pos[i] - (pos[a] + pos[i] + pos[b]) / 3.0) * k
			pos[a] += d * (2.0 * wa / W)
			pos[b] += d * (2.0 * wb / W)
			pos[i] -= d * (4.0 * wi / W)
	_hang_tails(n)
	if rest_pull.size() == n:
		# Rooted plants: wood remembers its shape. Stiff near the root, soft at
		# the tip, so a pulled branch bends along its length and springs back.
		for i in n:
			if inv_mass[i] > 0.0 and rest_pull[i] > 0.0:
				pos[i] += (rest_pose[i] - pos[i]) * rest_pull[i]


func _add_body_impulse(body: SandboxObject, impulse: Vector3, at: Vector3) -> void:
	var id := body.get_instance_id()
	if not _body_impulses.has(id):
		_body_impulses[id] = [body, Vector3.ZERO, Vector3.ZERO, 0]
	var e: Array = _body_impulses[id]
	e[1] += impulse
	e[2] += at
	e[3] += 1


func collide_objects(candidates: Array, h: float, push_bodies: bool) -> void:
	var memory: float = SandboxPhysics.t("flex", "contact_memory", 0.15)
	# Cheap reject first: the full shape test per bit per thing per pass was
	# most of the cost of an awake vine next to the starter pile (~10 ms).
	var centres := PackedVector3Array()
	var reach2 := PackedFloat32Array()
	var near: Array = []
	var box := aabb()
	for o in candidates:
		var r: float = o.max_dimension() * 0.87 + radius + 0.01
		if not box.grow(r).has_point(o.global_position):
			continue
		near.append(o)
		centres.append(o.global_position - origin)
		reach2.append(r * r)
	if near.is_empty():
		return
	for i in pos.size():
		if inv_mass[i] == 0.0:
			continue
		for k in near.size():
			if pos[i].distance_squared_to(centres[k]) > reach2[k]:
				continue
			var o: SandboxObject = near[k]
			var hit := _penetration(pos[i], o)
			if hit.is_empty():
				continue
			var n: Vector3 = hit[0]
			var depth: float = hit[1]
			var wp := inv_mass[i]
			var wb: float = 0.0 if o.freeze else 1.0 / max(o.mass, 0.001)
			var ws := wp + wb
			pos[i] += n * depth * (wp / ws)
			if wb > 0.0 and push_bodies:
				_add_body_impulse(o, -n * depth / (ws * body_h), world(i))
			# Coulomb friction against the surface (this is what makes wraps grip).
			var surf_v: Vector3 = o.linear_velocity + o.angular_velocity.cross(pos[i] - (o.global_position - origin))
			var rel := (pos[i] - prev[i]) - surf_v * h
			var tang := rel - n * rel.dot(n)
			var tl := tang.length()
			if tl > 1e-7:
				var mu := sqrt(mat.friction * o.mat.friction)
				var cut: float = min(tl, mu * depth * 2.0)
				pos[i] -= tang * (cut / tl)
				if wb > 0.0 and push_bodies:
					_add_body_impulse(o, tang * (cut / tl) * particle_mass / body_h, world(i))
			contact_body[i] = o
			contact_timer[i] = memory


## Segment vs stick: particles alone let a rope segment straddle a thin stick (the
## gap between two particles is wider than the stick), so a rope pulled by a hand
## slides right through it. This pushes whole segments out of long round things
## (sticks, bones, logs), which is what lets a wrap build up turn by turn.
func collide_segments(candidates: Array) -> void:
	var memory: float = SandboxPhysics.t("flex", "contact_memory", 0.15)
	var n := pos.size()
	for o in candidates:
		if not is_instance_valid(o) or o.shape_kind != SandboxObject.Shape.CYLINDER:
			continue
		var axis: Vector3 = o.long_axis_global()
		var half: float = o.size.y * 0.5
		var c: Vector3 = o.global_position - origin
		var a0 := c - axis * half
		var a1 := c + axis * half
		var reach: float = o.size.x * 0.5 + radius
		var near := reach + segment_length
		for i in n - 1:
			var j := i + 1
			var wi := inv_mass[i]
			var wj := inv_mass[j]
			if wi + wj <= 0.0:
				continue
			var p := pos[i]
			var q := pos[j]
			# Cheap reject: segment midpoint far from the stick's axis line.
			var m := (p + q) * 0.5 - c
			if (m - axis * m.dot(axis)).length() > near or absf(m.dot(axis)) > half + near:
				continue
			var cl := Geometry3D.get_closest_points_between_segments(p, q, a0, a1)
			var d: Vector3 = cl[0] - cl[1]
			var dist := d.length()
			if dist >= reach or dist < 1e-7:
				continue
			var pq := q - p
			var l2 := pq.length_squared()
			var t := clampf((cl[0] - p).dot(pq) / l2, 0.0, 1.0) if l2 > 1e-12 else 0.0
			if t < 0.02 or t > 0.98:
				continue   # an end point touches: the particle test handles that
			var nrm := d / dist
			var depth := reach - dist
			var lam := depth / (wi * (1.0 - t) * (1.0 - t) + wj * t * t)
			pos[i] += nrm * (wi * (1.0 - t) * lam)
			pos[j] += nrm * (wj * t * lam)
			contact_body[i] = o
			contact_body[j] = o
			contact_timer[i] = memory
			contact_timer[j] = memory


## Analytic shape test for a bit at p (relative to origin): returns [normal,
## depth], or [] if not touching.
func _penetration(p: Vector3, o: SandboxObject) -> Array:
	var xf := o.global_transform
	xf.origin -= origin
	var q := xf.affine_inverse() * p
	var r := radius
	var n_local := Vector3.ZERO
	var depth := 0.0
	match o.shape_kind:
		SandboxObject.Shape.SPHERE:
			var R := o.size.x * 0.5
			var d := q.length()
			if d >= R + r:
				return []
			n_local = q / d if d > 1e-6 else Vector3.UP
			depth = R + r - d
		SandboxObject.Shape.CYLINDER:
			var R2 := o.size.x * 0.5
			var H := o.size.y * 0.5
			if absf(q.y) >= H + r:
				return []
			var radial := Vector3(q.x, 0.0, q.z)
			var rl := radial.length()
			if rl >= R2 + r:
				return []
			var pen_r := R2 + r - rl
			var pen_c := H + r - absf(q.y)
			if pen_r < pen_c:
				n_local = radial / rl if rl > 1e-6 else Vector3.RIGHT
				depth = pen_r
			else:
				n_local = Vector3(0.0, signf(q.y) if q.y != 0.0 else 1.0, 0.0)
				depth = pen_c
		_:
			var hs := o.size * 0.5 + Vector3.ONE * r
			if absf(q.x) >= hs.x or absf(q.y) >= hs.y or absf(q.z) >= hs.z:
				return []
			var pen := hs - q.abs()
			if pen.x <= pen.y and pen.x <= pen.z:
				n_local = Vector3(signf(q.x) if q.x != 0.0 else 1.0, 0, 0)
				depth = pen.x
			elif pen.y <= pen.z:
				n_local = Vector3(0, signf(q.y) if q.y != 0.0 else 1.0, 0)
				depth = pen.y
			else:
				n_local = Vector3(0, 0, signf(q.z) if q.z != 0.0 else 1.0)
				depth = pen.z
	return [(xf.basis * n_local).normalized(), depth]


## Only the terrain's triangle mesh can be seen from one side only. A ray from
## inside a tree's convex trunk or canopy shape doesn't see it either, but that
## bit is not under the ground: lifting it onto the canopy made hanging vines
## jump metres and never rest.
static func _is_one_sided(hit: Dictionary) -> bool:
	var col := hit["collider"] as CollisionObject3D
	if col == null:
		return false
	var owner_id := col.shape_find_owner(int(hit["shape"]))
	return col.shape_owner_get_shape(owner_id, 0) is ConcavePolygonShape3D


func collide_static(space: PhysicsDirectSpaceState3D, query: PhysicsShapeQueryParameters3D, h: float) -> void:
	var sphere := query.shape as SphereShape3D
	sphere.radius = radius
	var up := -SandboxPhysics.gravity_at(center()).normalized()
	if up == Vector3.ZERO:
		up = Vector3.UP
	# Terrain is a one-sided triangle mesh: once a bit's centre slips under it
	# the sphere test no longer sees it and the rope falls out of the world.
	# So: sweep every moving bit from where it was at the start of the frame,
	# and look down from above for bits that are already under the surface
	# (all of them for a while after spawning, when a rope laid across a slope
	# starts half inside the hill; then a few per frame).
	var dig: float = SandboxPhysics.t("flex", "under_ground_check", 0.12)
	var check_all := _spawn_checks > 0
	if check_all:
		_spawn_checks -= 1
	_check_cursor = (_check_cursor + 1) % 4
	var have_start := _frame_start.size() == pos.size()
	for i in pos.size():
		if inv_mass[i] == 0.0:
			continue
		var from: Vector3 = _frame_start[i] if have_start else prev[i]
		var step := pos[i] - from
		# Only the centre's own path: a ray stretched past it caught the ground a
		# bit lying on it was sliding along and made it twitch.
		if step.length() > radius * 0.5:
			var rq := PhysicsRayQueryParameters3D.create(origin + from, world(i), query.collision_mask)
			var rh := space.intersect_ray(rq)
			if not rh.is_empty():
				pos[i] = (rh["position"] as Vector3) - origin + rh["normal"] * radius
		if check_all or i % 4 == _check_cursor:
			# Look down onto the bit from above. Landing on an upward face that
			# the bit can't see from below (the terrain is one-sided) means it
			# is under the ground. Under a branch or a rock the bit sees its
			# underside, so a rope hanging from a tree stays where it is.
			var reach := 1.0 if check_all else dig
			var dq := PhysicsRayQueryParameters3D.create(world(i) + up * reach, world(i), query.collision_mask)
			var dh := space.intersect_ray(dq)
			if not dh.is_empty() and (dh["normal"] as Vector3).dot(up) > 0.3 and _is_one_sided(dh):
				var uq := PhysicsRayQueryParameters3D.create(world(i), dh["position"], query.collision_mask)
				if space.intersect_ray(uq).is_empty():
					pos[i] = (dh["position"] as Vector3) - origin + dh["normal"] * radius
					prev[i] = pos[i]
		query.transform = Transform3D(Basis.IDENTITY, world(i))
		var info := space.get_rest_info(query)
		if info.is_empty():
			continue
		var n: Vector3 = info["normal"]
		var cp: Vector3 = (info["point"] as Vector3) - origin
		var depth := radius - (pos[i] - cp).dot(n)
		if depth <= 0.0:
			continue
		pos[i] += n * depth
		var rel := pos[i] - prev[i]
		var tang := rel - n * rel.dot(n)
		var tl := tang.length()
		if tl > 1e-7:
			var cut: float = min(tl, mat.friction * depth * 2.0)
			pos[i] -= tang * (cut / tl)


var _rest_ref := PackedVector3Array()

func end_step(dt: float) -> void:
	_solve_cords(dt)
	_rebase()
	# Sleep check: barely moved for a while -> rest.
	# "Barely" can't be finer than the position grid: 150 km out a float only
	# steps every ~3 mm, so a vine lying still buzzes by a step or two and the old
	# fixed 1 mm test never let it rest (4 FPS with two loose vines). Jitter
	# stays put, real motion adds up, so also check the drift from where the
	# still spell began.
	var tol := maxf(0.001, 2.0 * origin.length() * 1.2e-7)
	var tol2 := tol * tol
	var moved := 0.0
	if _frame_start.size() == pos.size():
		for i in pos.size():
			moved = max(moved, pos[i].distance_squared_to(_frame_start[i]))
	_frame_start = PackedVector3Array()
	if moved < tol2 and cord_tension.is_empty() and not has_moving_pins():
		if _still_frames == 0 or _rest_ref.size() != pos.size():
			_rest_ref = pos.duplicate()
		var drift := 0.0
		for i in pos.size():
			drift = max(drift, pos[i].distance_squared_to(_rest_ref[i]))
		if drift > 4.0 * tol2:
			_still_frames = 0
		else:
			_still_frames += 1
		if _still_frames > 30:
			resting = true
			for i in pos.size():
				prev[i] = pos[i]
	else:
		_still_frames = 0
	for e in _body_impulses.values():
		var body: SandboxObject = e[0]
		if not is_instance_valid(body) or body.freeze:
			continue
		var at: Vector3 = e[2] / max(e[3], 1)
		if e[1].length() > 1e-5:
			body.sleeping = false
		body.apply_impulse(e[1], at - body.global_position)
	_body_impulses.clear()
	for i in contact_timer.size():
		if contact_timer[i] > 0.0:
			contact_timer[i] -= dt
			if contact_timer[i] <= 0.0:
				contact_body[i] = null
		if self_contact_timer[i] > 0.0:
			self_contact_timer[i] -= dt
	_lock_cooldown = max(0.0, _lock_cooldown - dt)
	_check_breaks()
	if leaves:
		leaves.step(dt)
	_lock_check_accum += dt
	if _lock_check_accum >= float(SandboxPhysics.t("knot", "check_interval", 0.2)):
		_lock_check_accum = 0.0
		_update_locks()
	_update_render()


## Rope tension between pins. Between two pins the rope acts like a cord with
## slack: once the path is longer than the rope, an impulse pulls both ends in.
## This is what lets a light rope drag a heavy log without stretching like gum.
func _solve_cords(dt: float) -> void:
	for i in segment_force.size():
		segment_force[i] = 0.0
	pin_force.clear()
	cord_tension.clear()
	if pins.size() < 2:
		return
	var keys: Array = pins.keys()
	keys.sort()
	var beta: float = SandboxPhysics.t("flex", "cord_stiffness", 0.3)
	var axial: float = SandboxPhysics.t("flex", "axial_stiffness", 20000.0)
	for k in keys.size() - 1:
		var a: int = keys[k]
		var b: int = keys[k + 1]
		var na = pins[a]["node"]
		var nb = pins[b]["node"]
		if na != null and na == nb:
			continue
		var path := 0.0
		for s in range(a, b):
			path += pos[s].distance_to(pos[s + 1])
		var rest := float(b - a) * segment_length
		var stretch := path - rest
		if stretch <= 0.0:
			continue
		var da := (pos[a + 1] - pos[a]).normalized()
		var db := (pos[b - 1] - pos[b]).normalized()
		var va := _pin_velocity(a)
		var vb := _pin_velocity(b)
		var ia := _pin_inv_mass(a)
		var ib := _pin_inv_mass(b)
		var tension := 0.0
		if ia + ib <= 0.0:
			# Both ends held still. The particle chain always stretches a
			# little under its own weight (a 2 m vine by ~5 cm); that is not
			# tension, or a vine hanging from a branch would tear itself down.
			var slack: float = rest * float(SandboxPhysics.t("flex", "cord_slack", 0.04))
			tension = maxf(0.0, stretch - slack) / max(rest, 1e-4) * axial
		else:
			var rate := -va.dot(da) - vb.dot(db)
			var lam: float = max(0.0, (rate + beta * stretch / dt) / (ia + ib))
			tension = lam / dt
			if ia > 0.0:
				_add_body_impulse(na, da * lam, world(a))
			if ib > 0.0:
				_add_body_impulse(nb, db * lam, world(b))
		if tension <= 0.0:
			continue   # not pulling: lets a rooted branch fall asleep
		cord_tension.append([a, b, tension])
		pin_force[a] = max(pin_force.get(a, 0.0), tension)
		pin_force[b] = max(pin_force.get(b, 0.0), tension)
		for e in [a, b]:
			var hold: float = pins[e].get("hold", 0.0)
			if hold > 0.0 and tension > hold:
				_let_go.call_deferred(e)
		for s in range(a, b):
			segment_force[s] = max(segment_force[s], tension)


func _pin_velocity(i: int) -> Vector3:
	var node = pins[i]["node"]
	if node == null or not is_instance_valid(node):
		return Vector3.ZERO
	if node is RigidBody3D:
		return node.linear_velocity + node.angular_velocity.cross(pos[i] - (node.global_position - origin))
	var v = node.get("linear_velocity")
	return v if v is Vector3 else Vector3.ZERO


func _pin_inv_mass(i: int) -> float:
	var body := _pin_dynamic_body(i)
	return 1.0 / max(body.mass, 0.001) if body != null else 0.0


# ---------------------------------------------------------------- breaking

func _check_breaks() -> void:
	if _splitting:
		return
	if mat.tensile_strength > 0.0:
		for c in cord_tension:
			if c[2] > mat.tensile_strength and c[1] - c[0] >= 2:
				_splitting = true
				split_at.call_deferred((c[0] + c[1]) / 2)
				return
	if mat.flexibility < 0.9 and mat.max_strain > 0.0:
		# Wood snaps when its outside surface stretches too much: strain =
		# thickness / bend radius. So a thin twig bends a lot before it breaks
		# and a thick branch hardly at all, like the real thing. Bend radius per
		# joint ~ segment length / joint angle.
		var limit := mat.max_strain * segment_length / maxf(radius, 1e-4)
		for i in range(1, pos.size() - 1):
			var a := pos[i] - pos[i - 1]
			var b := pos[i + 1] - pos[i]
			if a.length() < 1e-6 or b.length() < 1e-6:
				continue
			if a.angle_to(b) > limit:
				_splitting = true
				split_at.call_deferred(i)
				return


## Cuts the chain between particle i and i+1. The second half becomes a new FlexBody.
func split_at(i: int) -> void:
	_splitting = false
	if not is_inside_tree() or i < 0 or i >= pos.size() - 1:
		return
	for l in locks.duplicate():
		_release_lock(l)
	var tail_count := pos.size() - (i + 1)
	var piece: FlexBody = null
	if tail_count >= 2:
		piece = FlexBody.new()
		piece.mat = mat
		piece.radius = radius
		piece.segment_length = segment_length
		piece.bend_stiffness = bend_stiffness
		piece._bend_rest = _bend_rest
		piece.particle_mass = particle_mass
		piece.temperature = temperature
		piece.origin = origin
		piece.pos = pos.slice(i + 1)
		piece.prev = prev.slice(i + 1)
		piece.inv_mass = inv_mass.slice(i + 1)
		piece.contact_timer = contact_timer.slice(i + 1)
		piece.self_contact_timer = self_contact_timer.slice(i + 1)
		piece.contact_body = contact_body.slice(i + 1)
		piece.segment_force.resize(tail_count - 1)
		for k in pins.keys():
			if k > i:
				piece.pins[k - (i + 1)] = pins[k]
		if rest_pull.size() == pos.size():
			piece.rest_pose = rest_pose.slice(i + 1)
			piece.rest_pull = rest_pull.slice(i + 1)
		if leaves:
			leaves.split(i, piece)
		piece.name = name + "_piece"
		get_parent().add_child(piece)
	var keep := i + 1
	for k in pins.keys():
		if k >= keep:
			pins.erase(k)
	if leaves and piece == null:
		leaves.split(i, null)
	if rest_pull.size() == pos.size():
		rest_pose.resize(keep)
		rest_pull.resize(keep)
	pos.resize(keep)
	prev.resize(keep)
	inv_mass.resize(keep)
	contact_timer.resize(keep)
	self_contact_timer.resize(keep)
	contact_body.resize(keep)
	segment_force.resize(max(keep - 1, 0))
	torn.emit(self, piece)
	if pos.size() < 2:
		queue_free()


# ---------------------------------------------------------------- friction lock

func _contact_flag(i: int) -> bool:
	return contact_body[i] != null or self_contact_timer[i] > 0.0


func _update_locks() -> void:
	# Existing locks: check slipping on single-body locks (tension at the boundary).
	for l in locks.duplicate():
		if not l.is_valid():
			_release_lock(l)
			continue
		var load := 0.0
		for bi in l.boundary_segments(pos.size()):
			load = max(load, segment_force[bi])
		if load > l.hold_force:
			l.slip_frames += 1
			if l.slip_frames > int(SandboxPhysics.t("knot", "slip_frames", 6)):
				_release_lock(l)
		else:
			l.slip_frames = 0
	if _lock_cooldown > 0.0:
		return
	for run in _contact_runs():
		_try_lock(run)


## Stretches of rope touching things. Short gaps are allowed: a wrap around two
## pieces has bits of rope spanning the air between them.
func _contact_runs() -> Array:
	var max_gap: int = int(SandboxPhysics.t("knot", "max_gap_particles", 6))
	var runs: Array = []
	var cur: Array = []
	var gap: Array = []
	for i in pos.size():
		var usable := not _is_locked_index(i) and not pins.has(i)
		if usable and _contact_flag(i):
			if not cur.is_empty():
				cur.append_array(gap)
			gap.clear()
			cur.append(i)
		elif usable and not cur.is_empty() and gap.size() < max_gap:
			gap.append(i)
		else:
			if cur.size() >= 4:
				runs.append(cur)
			cur = []
			gap.clear()
	if cur.size() >= 4:
		runs.append(cur)
	return runs


func _is_locked_index(i: int) -> bool:
	for l in locks:
		if l.indices.has(i):
			return true
	return false


func _try_lock(run: Array) -> void:
	var counts := {}
	var bodies := {}
	var crossings := 0
	for i in run:
		var b = contact_body[i]
		if b != null and is_instance_valid(b):
			var id: int = b.get_instance_id()
			counts[id] = counts.get(id, 0) + 1
			bodies[id] = b
		if self_contact_timer[i] > 0.0:
			crossings += 1
	if bodies.is_empty():
		return
	var ref: SandboxObject = null
	var best := -1
	for id in counts.keys():
		if counts[id] > best:
			best = counts[id]
			ref = bodies[id]
	var members: Array = []
	for id in counts.keys():
		if counts[id] >= 2:
			members.append(bodies[id])
	if members.is_empty():
		return
	# Wrap angle around the bundle's long axis.
	var axis := ref.long_axis_global()
	var mid := Vector3.ZERO
	for m in members:
		mid += m.global_position - origin
	mid /= members.size()
	var b1 := axis.cross(Vector3.UP if absf(axis.dot(Vector3.UP)) < 0.9 else Vector3.RIGHT).normalized()
	var b2 := axis.cross(b1)
	var total := 0.0
	var last := NAN
	var rel_speed := 0.0
	for i in run:
		var v := pos[i] - mid
		var ang := atan2(v.dot(b2), v.dot(b1))
		if not is_nan(last):
			total += wrapf(ang - last, -PI, PI)
		last = ang
		var surf_v := ref.linear_velocity + ref.angular_velocity.cross(pos[i] - (ref.global_position - origin))
		rel_speed += ((pos[i] - prev[i]) / _last_h - surf_v).length()
	rel_speed /= run.size()
	var turns := absf(total) / TAU
	var need: float = SandboxPhysics.t("knot", "min_wrap_turns_bundle" if members.size() > 1 else "min_wrap_turns_single", 1.5)
	if turns < need:
		return
	if rel_speed > float(SandboxPhysics.t("knot", "settle_speed", 0.6)):
		return
	var mu := sqrt(mat.friction * ref.mat.friction)
	var base: float = SandboxPhysics.t("knot", "base_hold_force", 25.0)
	var capstan: float = SandboxPhysics.t("knot", "capstan_scale", 0.3)
	var hold := base * exp(mu * absf(total) * capstan)
	hold *= 1.0 + float(SandboxPhysics.t("knot", "crossing_bonus", 0.35)) * min(crossings, 6)
	hold = min(hold, float(SandboxPhysics.t("knot", "max_hold_force", 4000.0)))
	if mat.tensile_strength > 0.0:
		hold = min(hold, mat.tensile_strength * 2.0)
	var l := FrictionLock.new()
	l.flex = self
	l.ref = ref
	l.members = members
	l.indices = PackedInt32Array(run)
	l.turns = turns
	l.hold_force = hold
	l.capture()
	for i in run:
		pin(i, ref)
	locks.append(l)
	locked.emit(self, l)


func _release_lock(l: FrictionLock) -> void:
	for i in l.indices:
		if i < pos.size() and pins.has(i) and pins[i]["node"] == l.ref:
			unpin(i)
	locks.erase(l)
	_lock_cooldown = 1.0
	unlocked.emit(self, l)


## Pulling at a knotted spot loosens it (untying).
func loosen_at(i: int) -> void:
	for l in locks.duplicate():
		if l.indices.has(i):
			_release_lock(l)


func apply_lock_welds(dt: float) -> void:
	for l in locks.duplicate():
		if not l.is_valid():
			_release_lock(l)
			continue
		if not l.apply_weld(dt):
			_release_lock(l)


# ---------------------------------------------------------------- thermal

func thermal_tick(dt: float, ambient: float, flame_heat: float) -> void:
	if flame_heat > 0.0:
		temperature += (flame_heat - temperature) * clampf(0.4 * dt, 0.0, 1.0)
	temperature += (ambient - temperature) * clampf(0.05 * dt, 0.0, 1.0)
	if not burning and mat.can_burn() and temperature >= mat.ignition_temp:
		burning = true
	if burning:
		burn_progress += mat.burn_rate * dt * 5.0
		if burn_progress >= 1.0:
			# Burnt through in the middle: falls apart.
			if pos.size() > 3:
				split_at(pos.size() / 2)
				burn_progress = 0.6
			else:
				queue_free()
	if _render_mat:
		var c := mat.color.lerp(Color(0.1, 0.07, 0.05), clampf(burn_progress, 0.0, 0.9))
		_render_mat.albedo_color = c
		_render_mat.emission_enabled = burning
		if burning:
			_render_mat.emission = Color(1.0, 0.45, 0.1)
			_render_mat.emission_energy_multiplier = 1.5


# ---------------------------------------------------------------- LOD / render

func set_dormant(on: bool) -> void:
	dormant = on
	if on:
		for i in pos.size():
			prev[i] = pos[i]


func _build_render() -> void:
	_multimesh = MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var cyl := CylinderMesh.new()
	cyl.top_radius = 1.0
	cyl.bottom_radius = 1.0
	cyl.height = 1.0
	cyl.radial_segments = 5
	cyl.rings = 1
	mm.mesh = cyl
	mm.instance_count = max(pos.size() - 1, 0)
	_multimesh.multimesh = mm
	_render_mat = StandardMaterial3D.new()
	_render_mat.albedo_color = mat.color
	_render_mat.roughness = 0.95
	_multimesh.material_override = _render_mat
	add_child(_multimesh)
	if leaves:
		leaves.build_render(self)
	_update_render()


func _update_render() -> void:
	if leaves:
		leaves.update_render()
	if _multimesh == null:
		return
	var mm := _multimesh.multimesh
	var segs := pos.size() - 1
	if mm.instance_count != segs:
		mm.instance_count = max(segs, 0)
	for i in segs:
		var a := pos[i]
		var b := pos[i + 1]
		var d := b - a
		var l := d.length()
		var y := d / l if l > 1e-6 else Vector3.UP
		var x := y.cross(Vector3.FORWARD if absf(y.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT).normalized()
		var z := x.cross(y)
		var basis := Basis(x * radius * 1.15, y * (l + radius), z * radius * 1.15)
		mm.set_instance_transform(i, Transform3D(basis, (a + b) * 0.5))
