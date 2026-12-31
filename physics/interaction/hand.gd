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


## What it held may have ceased to be: burnt up, or eaten out of the other hand.
func forget_gone() -> void:
	if not is_instance_valid(held_object):
		held_object = null
	if not is_instance_valid(held_flex):
		held_flex = null
		held_index = -1


func is_holding() -> bool:
	return held_object != null or held_flex != null


func held() -> Node3D:
	return held_object if held_object else held_flex


const WARM_SPOT := 42.0     ## C, below what hurts (45)


## What the hand feels: temperature of whatever it holds (C).
func felt_temperature() -> float:
	if held_object and is_instance_valid(held_object):
		if held_object.burning:
			return held_object.touch_temperature()
		# The spot that is rubbed is not where the hand holds it: it gets warm, but doesn't burn.
		return maxf(held_object.temperature, minf(held_object.hotspot_temp, WARM_SPOT))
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
	for o in SandboxPhysics.things_near(p, best_d):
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
		var d2: float = fb.world(i).distance_to(p) - fb.radius
		if d2 < best_d:
			best_d = d2
			best = fb
			best_i = i
	# A leaf on a branch, closer than anything else: pluck it.
	var leaf_fb: FlexBody = null
	var leaf_k := -1
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb) or fb.dormant or fb.leaves == null:
			continue
		var k: int = fb.leaves.nearest(p, best_d)
		if k >= 0:
			best_d = fb.leaves.world_transform(k).origin.distance_to(p)
			leaf_fb = fb
			leaf_k = k
	if leaf_fb != null:
		var leaf: SandboxObject = leaf_fb.leaves.detach(leaf_k)
		return leaf != null and grab_object(leaf, leaf.global_position)
	if best is SandboxObject:
		return grab_object(best, p)
	if best is FlexBody:
		return grab_flex(best, best_i)
	return false


func grab_object(o: SandboxObject, at_point: Vector3) -> bool:
	if is_holding() or o == null:
		return false
	held_object = o
	o.hands_holding += 1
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
	fb.pin(index, self, fb.world(index))
	grabbed.emit(self, fb)
	return true


## Drop whatever is held.
func release() -> void:
	var what := held()
	if held_flex and is_instance_valid(held_flex) and held_flex.is_pinned_to(held_index, self):
		held_flex.unpin(held_index)
	if held_object and is_instance_valid(held_object):
		held_object.hands_holding = maxi(0, held_object.hands_holding - 1)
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
		held_object.pressed_frame = Engine.get_physics_frames()   # step_rate.gd: rubbing


## Push a thing at a point (one physics frame). Call every frame while pushing.
func push(target: Node3D, at_point: Vector3, direction: Vector3, effort: float = 1.0) -> bool:
	if at_point.distance_to(global_position) > reach:
		return false
	var frac: float = SandboxPhysics.t("hands", "push_force_fraction", 1.0)
	var f := direction.normalized() * strength * frac * clampf(effort, 0.0, 1.0)
	if target is RigidBody3D and not target.freeze:
		target.apply_force(f, at_point - target.global_position)
		target.sleeping = false
		if target is SandboxObject:
			# A thumb pressing into wet clay dents it.
			var thumb: float = SandboxPhysics.t("hands", "thumb_width", 0.022)
			ClayForm.press(target, at_point, direction, f.length(), thumb, get_physics_process_delta_time())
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
	# A jump (first step, or the hand was placed somewhere new) isn't a swing:
	# its huge "speed" flung the held stick at the strength limit, and at 30
	# steps a second that kick is twice as big.
	if (global_position - _last_pos).length_squared() > 1.0:
		linear_velocity = Vector3.ZERO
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


## Holding works on velocities, not springs: each step the held thing gets the
## push it needs to reach the hand's pose in a few steps (`hold_response_steps`),
## capped by `strength`. This can't overshoot or start shaking, whatever the
## object weighs, so a light stick is held as firmly as a heavy one and rubbing
## really drags the tip across the board. (Spring grips either flopped or shook
## themselves loose, and were very sensitive to tiny position errors far from
## the world origin.)
func _hold_object(delta: float) -> void:
	var o := held_object
	var grab_world := o.global_transform * _grab_local
	if grab_world.distance_to(global_position) > reach * 1.5:
		release()
		return
	var steps: float = SandboxPhysics.t("hands", "hold_response_steps", 4.0)
	# Steps are counted at 60 a second, so the grip is as quick at 30 (a grip
	# that took 4 world steps lagged twice as far behind a rubbing hand there).
	var tau: float = maxf(steps / 60.0, delta)
	# Things tied/glued to what we hold count too (holding an axe = stick + head).
	var bundle := FrictionLock.bundle_of(o)
	var m := 0.0
	var extra_i := 0.0
	for b in bundle:
		m += b.mass
		if b != o:
			extra_i += b.mass * b.global_position.distance_squared_to(o.global_position)
	var target_basis := global_transform.basis * _rel_basis
	# Where the centre should be so the grip point sits in the hand.
	var target_centre := global_position - target_basis * _grab_local
	var dv := (target_centre - o.global_position) / tau + linear_velocity - o.linear_velocity
	# Pressing: the hand gives way along the press, so it doesn't pull back
	# against its own push (the thing it presses on does the stopping).
	# Only a little: past press_give metres the hand pulls back (a stick that
	# slipped off the board's edge must not stay jammed in the ground).
	if _press != Vector3.ZERO:
		var pd := _press.normalized()
		var give: float = SandboxPhysics.t("hands", "press_give", 0.03)
		var along := dv.dot(pd)
		if along < 0.0 and (o.global_position - target_centre).dot(pd) < give:
			dv -= pd * along
	var j := dv * m
	for b in bundle:
		j -= SandboxPhysics.gravity_at(b.global_position) * b.mass * delta
	j += _press * delta
	_press = Vector3.ZERO
	var jmax := strength * delta
	if j.length() > jmax:
		j = j * (jmax / j.length())
	# A tied or glued bundle moves as one: each piece gets its share of the push
	# (the ties only have to hold the pieces' relative pose, plus any hits).
	for b in bundle:
		b.sleeping = false
		b.apply_central_impulse(j * (b.mass / m))
	# Keep the grip orientation.
	var q := (target_basis * o.global_transform.basis.inverse()).get_rotation_quaternion()
	var ang := q.get_angle()
	if ang > PI:
		ang -= TAU
	var err := q.get_axis() * ang if absf(ang) > 1e-5 else Vector3.ZERO
	var st := PhysicsServer3D.body_get_direct_state(o.get_rid())
	if st == null:
		return
	var inv_i: Basis = st.inverse_inertia_tensor
	if absf(inv_i.determinant()) <= 1e-12:
		return
	var inertia := inv_i.inverse()
	inertia = Basis(inertia.x + Vector3(extra_i, 0, 0), inertia.y + Vector3(0, extra_i, 0), inertia.z + Vector3(0, 0, extra_i))
	var turn_steps: float = SandboxPhysics.t("hands", "turn_response_steps", 4.0)
	var dw: Vector3 = err / maxf(turn_steps / 60.0, 1.0 * delta) - o.angular_velocity
	var lmax: float = strength * max(o.max_dimension(), 0.1) * 0.5 * delta
	# Twist about a stick's own long axis is held by the fingers on their own.
	# Sharing one torque limit with tilting let a fire stick pressed on a board
	# get spun up by the rub to ~30 turns a second in the hand (it rolled on its
	# rim instead of sliding, and the fire never lit at some spots).
	var axis := o.long_axis_global() if o.shape_kind == SandboxObject.Shape.CYLINDER else Vector3.ZERO
	var dw_twist := axis * dw.dot(axis)
	var dw_tilt := dw - dw_twist
	var l := inertia * dw_tilt
	if l.length() > lmax:
		dw_tilt *= lmax / l.length()
	var lt := inertia * dw_twist
	if lt.length() > lmax:
		dw_twist *= lmax / lt.length()
	dw = dw_tilt + dw_twist
	if bundle.size() == 1:
		o.apply_torque_impulse(inertia * dw)
		return
	# Turn the whole bundle as one rigid thing about the held piece.
	for b in bundle:
		var bst := PhysicsServer3D.body_get_direct_state(b.get_rid())
		if bst == null:
			continue
		var bi: Basis = bst.inverse_inertia_tensor
		if absf(bi.determinant()) > 1e-12:
			b.apply_torque_impulse(bi.inverse() * dw)
		if b != o:
			b.apply_central_impulse(dw.cross(b.global_position - o.global_position) * b.mass)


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
