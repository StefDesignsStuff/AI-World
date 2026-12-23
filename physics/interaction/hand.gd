class_name Hand
extends Node3D
## One hand of a body (agent, human test player or possessed agent).
##
## The owner just moves this node around (where the hand should be). Holding works
## through a spring that is capped by `strength`, so heavy things drag, rubbing two
## held sticks really rubs, and a hard yank can pull a rope out of your grip.
## Generic actions only: grab, release (drop), throw, push, hit, attach.

signal grabbed(hand: Hand, what: Node3D)
signal released(hand: Hand, what: Node3D)

@export var strength: float = 350.0   ## N, set from the agent's muscle genes
@export var reach: float = 1.2        ## m from the hand node

var held_object: SandboxObject = null
var held_flex: FlexBody = null
var held_index: int = -1

var linear_velocity := Vector3.ZERO   ## read by ropes held in this hand
var _last_pos := Vector3.ZERO
var _grab_local := Vector3.ZERO       ## grab point on the object (object space)
var _rel_basis := Basis.IDENTITY      ## object orientation relative to the hand
var _ignore: Array = []               ## RIDs to exclude from ray picks (own body)
var _press := Vector3.ZERO            ## extra push on the held thing this frame


func _ready() -> void:
	_last_pos = global_position
	if strength <= 0.0:
		strength = SandboxPhysics.t("hands", "default_strength", 350.0)


## Bodies the hand must ignore when picking (its own body).
func set_ignore(rids: Array) -> void:
	_ignore = rids


func is_holding() -> bool:
	return held_object != null or held_flex != null


func held() -> Node3D:
	return held_object if held_object else held_flex


## What the hand feels: temperature of whatever it holds (C).
func felt_temperature() -> float:
	if held_object and is_instance_valid(held_object):
		return held_object.touch_temperature()
	if held_flex and is_instance_valid(held_flex):
		return held_flex.temperature
	return SandboxPhysics.ambient_temp_at(global_position)


# ---------------------------------------------------------------- actions

## Grab the nearest thing within reach of the hand (or of `point` if given).
func grab(point: Vector3 = Vector3.INF) -> bool:
	if is_holding():
		return false
	var p := global_position if point == Vector3.INF else point
	if p.distance_to(global_position) > reach:
		return false
	var best_d := 0.15
	var best: Node3D = null
	var best_i := -1
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.dormant:
			continue
		var d := _distance_to_object(o, p)
		if d < best_d:
			best_d = d
			best = o
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb) or fb.dormant:
			continue
		var i: int = fb.nearest_particle(p)
		if i < 0:
			continue
		var d2: float = fb.pos[i].distance_to(p) - fb.radius
		if d2 < best_d:
			best_d = d2
			best = fb
			best_i = i
	if best is SandboxObject:
		return grab_object(best, p)
	if best is FlexBody:
		return grab_flex(best, best_i)
	return false


func grab_object(o: SandboxObject, at_point: Vector3) -> bool:
	if is_holding() or o == null:
		return false
	held_object = o
	_grab_local = o.global_transform.affine_inverse() * _closest_surface_point(o, at_point)
	_rel_basis = global_transform.basis.inverse() * o.global_transform.basis
	o.sleeping = false
	grabbed.emit(self, o)
	return true


func grab_flex(fb: FlexBody, index: int) -> bool:
	if is_holding() or fb == null or index < 0:
		return false
	fb.loosen_at(index)   # picking at a knot loosens it
	if fb.pins.has(index):
		return false
	held_flex = fb
	held_index = index
	fb.pin(index, self, fb.pos[index])
	grabbed.emit(self, fb)
	return true


## Drop whatever is held.
func release() -> void:
	var what := held()
	if held_flex and is_instance_valid(held_flex) and held_flex.is_pinned_to(held_index, self):
		held_flex.unpin(held_index)
	held_object = null
	held_flex = null
	held_index = -1
	if what:
		released.emit(self, what)


## Throw the held thing. effort 0..1. Strength decides how fast it can go.
func throw(direction: Vector3, effort: float = 1.0) -> void:
	var o := held_object
	var fb := held_flex
	var idx := held_index
	release()
	var per: float = SandboxPhysics.t("hands", "throw_impulse_per_strength", 0.03)
	var impulse := direction.normalized() * strength * per * clampf(effort, 0.0, 1.0)
	if o and is_instance_valid(o):
		var max_dv := 30.0
		if impulse.length() / o.mass > max_dv:
			impulse = impulse.normalized() * max_dv * o.mass
		o.apply_central_impulse(impulse)
	elif fb and is_instance_valid(fb) and idx >= 0:
		# Verlet: velocity lives in (pos - prev), so shift prev back.
		var vel: Vector3 = impulse / max(fb.particle_mass * fb.count(), 0.01)
		vel = vel.limit_length(30.0)
		var h := get_physics_process_delta_time() / float(SandboxPhysics.t("flex", "substeps", 2))
		fb.wake()
		for i in fb.count():
			fb.prev[i] -= vel * h


## Push with the held thing (press a stick into a board, lean on a lever).
## Call every frame while pressing. Shares the hand's strength with holding.
func push_held(direction: Vector3, effort: float = 1.0) -> void:
	if held_object:
		_press = direction.normalized() * strength * clampf(effort, 0.0, 1.0)


## Push a thing at a point (one physics frame). Call every frame while pushing.
func push(target: Node3D, at_point: Vector3, direction: Vector3, effort: float = 1.0) -> bool:
	if at_point.distance_to(global_position) > reach:
		return false
	var frac: float = SandboxPhysics.t("hands", "push_force_fraction", 1.0)
	var f := direction.normalized() * strength * frac * clampf(effort, 0.0, 1.0)
	if target is RigidBody3D and not target.freeze:
		target.apply_force(f, at_point - target.global_position)
		target.sleeping = false
		return true
	if target is FlexBody:
		var i: int = target.nearest_particle(at_point)
		if i >= 0 and target.inv_mass[i] > 0.0:
			target.wake()
			var dt := get_physics_process_delta_time()
			target.pos[i] += f * target.inv_mass[i] * dt * dt
			return true
	return false


## Strike with the bare hand. Returns the impulse so the body can feel the pain.
## Hitting with a held object needs no special code: swing the hand fast and the
## collision does the damage.
func hit(target: SandboxObject, at_point: Vector3, direction: Vector3, effort: float = 1.0) -> float:
	if target == null or at_point.distance_to(global_position) > reach:
		return 0.0
	var base: float = SandboxPhysics.t("hands", "bare_hand_hit_impulse", 6.0)
	var j := base * clampf(effort, 0.0, 1.0) * strength / 350.0
	if not target.freeze:
		target.apply_impulse(direction.normalized() * j, at_point - target.global_position)
	# A fist is soft (hardness ~1), so it barely hurts stone but can snap a dry stick.
	var hardness_factor := clampf(1.5 / (target.mat.hardness + 0.5), 0.3, 3.0)
	var threshold: float = max(float(SandboxPhysics.t("impact", "min_impulse", 1.5)), target.mat.toughness * pow(max(target.mass, 0.01), 0.33))
	if j > threshold:
		target.apply_damage((j - threshold) * float(SandboxPhysics.t("impact", "damage_per_impulse", 0.08)) * hardness_factor / max(target.mat.toughness, 0.1))
	target.sleeping = false
	return j


## Press the held thing onto whatever it touches. It only stays stuck if something
## sticky is involved (resin, mud) — otherwise nothing happens. Ropes are tied by
## wrapping them, not by this action.
func attach() -> bool:
	if held_object == null or not is_instance_valid(held_object):
		return false
	var a := held_object
	var members := _sticky_group(a)
	if members.size() < 2:
		return false
	var stick := 0.0
	for m in members:
		stick = max(stick, m.mat.stickiness)
	var bond := FrictionLock.new()
	# The held piece is the reference; the rest hang off it.
	bond.ref = a
	bond.members = members
	bond.hold_force = stick * float(SandboxPhysics.t("hands", "glue_force_per_stickiness", 150.0))
	bond.capture()
	SandboxPhysics.bonds.append(bond)
	return true


## Everything that ends up glued: things touching the held piece where either side
## is sticky, plus whatever the glue itself is touching (stone - resin - stone).
func _sticky_group(a: SandboxObject) -> Array:
	var group: Array = []
	var glue: Array = []
	for other in a.touching.values():
		if not is_instance_valid(other) or not (other is SandboxObject):
			continue
		if a.mat.stickiness > 0.0 or other.mat.stickiness > 0.0:
			group.append(other)
			if other.mat.stickiness > 0.0:
				glue.append(other)
	if a.mat.stickiness > 0.0:
		glue.append(a)
	for g in glue:
		for b in g.touching.values():
			if is_instance_valid(b) and b is SandboxObject and b != a and not group.has(b):
				group.append(b)
	if group.is_empty():
		return []
	group.append(a)
	return group


# ---------------------------------------------------------------- holding physics

func _physics_process(delta: float) -> void:
	if delta <= 0.0:
		return
	linear_velocity = (global_position - _last_pos) / delta
	_last_pos = global_position
	if held_object:
		if not is_instance_valid(held_object) or held_object.is_queued_for_deletion():
			held_object = null
		else:
			_hold_object(delta)
	if held_flex:
		if not is_instance_valid(held_flex) or not held_flex.is_pinned_to(held_index, self):
			held_flex = null
			held_index = -1
		else:
			var slip: float = SandboxPhysics.t("flex", "grip_slip_force", 400.0) * strength / 350.0
			if held_flex.pin_force.get(held_index, 0.0) > slip:
				release()   # yanked out of the hand


func _hold_object(delta: float) -> void:
	var o := held_object
	var k: float = SandboxPhysics.t("hands", "spring", 900.0)
	var c: float = SandboxPhysics.t("hands", "damping", 60.0)
	var ka: float = SandboxPhysics.t("hands", "angular_spring", 40.0)
	var ca: float = SandboxPhysics.t("hands", "angular_damping", 6.0)
	var grab_world := o.global_transform * _grab_local
	if grab_world.distance_to(global_position) > reach * 1.5:
		release()
		return
	var r := grab_world - o.global_position
	# Things tied/glued to what we hold count too (holding an axe = stick + head).
	var bundle := FrictionLock.bundle_of(o)
	var m := 0.0
	var extra_i := 0.0
	for b in bundle:
		m += b.mass
		if b != o:
			extra_i += b.mass * b.global_position.distance_squared_to(o.global_position)
	# Spring scales with mass so light and heavy things feel the same until strength caps it.
	# The spring pulls at the grip point, but the damping acts on the centre of
	# mass. Damping at the grip point too made a stick held by its end wobble
	# faster and faster (the lever arm turns the damping into a kick every step)
	# until it spun at the engine's speed cap and flung any rope off it.
	var f_spring := (global_position - grab_world) * k * m
	var v_point := o.linear_velocity + o.angular_velocity.cross(r)
	var f_damp := -(v_point - linear_velocity) * c * m
	for b in bundle:
		f_damp -= SandboxPhysics.gravity_at(b.global_position) * b.mass
	f_damp += _press
	_press = Vector3.ZERO
	var total := (f_spring + f_damp).length()
	if total > strength:
		f_spring *= strength / total
		f_damp *= strength / total
	o.sleeping = false
	o.apply_force(f_spring, r)
	o.apply_central_force(f_damp)
	# Keep the grip orientation.
	var target_basis := global_transform.basis * _rel_basis
	var q := (target_basis * o.global_transform.basis.inverse()).get_rotation_quaternion()
	var ang := q.get_angle()
	if ang > PI:
		ang -= TAU
	var err := q.get_axis() * ang if absf(ang) > 1e-5 else Vector3.ZERO
	var st := PhysicsServer3D.body_get_direct_state(o.get_rid())
	var torque := Vector3.ZERO
	if st:
		var inv_i: Basis = st.inverse_inertia_tensor
		if absf(inv_i.determinant()) > 1e-12:
			var inertia := inv_i.inverse()
			inertia = Basis(inertia.x + Vector3(extra_i, 0, 0), inertia.y + Vector3(0, extra_i, 0), inertia.z + Vector3(0, 0, extra_i))
			torque = inertia * (err * ka - o.angular_velocity * ca)
	var tmax: float = strength * max(o.max_dimension(), 0.1) * 0.5
	if torque.length() > tmax:
		torque = torque.normalized() * tmax
	o.apply_torque(torque)


func _distance_to_object(o: SandboxObject, p: Vector3) -> float:
	return _closest_surface_point(o, p).distance_to(p)


func _closest_surface_point(o: SandboxObject, p: Vector3) -> Vector3:
	var q := o.global_transform.affine_inverse() * p
	var c := q
	match o.shape_kind:
		SandboxObject.Shape.SPHERE:
			var R := o.size.x * 0.5
			c = q.normalized() * min(q.length(), R) if q.length() > 1e-6 else Vector3.ZERO
		SandboxObject.Shape.CYLINDER:
			var R2 := o.size.x * 0.5
			var radial := Vector3(q.x, 0, q.z)
			if radial.length() > R2:
				radial = radial.normalized() * R2
			c = Vector3(radial.x, clampf(q.y, -o.size.y * 0.5, o.size.y * 0.5), radial.z)
		_:
			var hs := o.size * 0.5
			c = Vector3(clampf(q.x, -hs.x, hs.x), clampf(q.y, -hs.y, hs.y), clampf(q.z, -hs.z, hs.z))
	return o.global_transform * c
