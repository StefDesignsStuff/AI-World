class_name AgentBody
extends CharacterBody3D
## The body every agent will get, and the human test player uses it too.
##
## Whoever controls it (keyboard now, possession later, a brain in step 3) only
## fills `controls` (a BodyControls). The body does the rest:
##   - walks, runs, kneels, jumps and swims on the round planet (gravity always
##     points to the planet centre, "up" changes as you walk around it),
##   - moves two physics Hands (physics/interaction/hand.gd) at a limited speed
##     and never further than arm length, so everything is physically reachable,
##   - turns the generic triggers into hand actions: grab, drop, throw, press,
##     push, hit (punch or swing), attach and eat.
## It also reports touch (what each body part feels), which later becomes the
## touch part of the brain's senses.

signal event(text: String)                    ## things worth showing in a log
signal ate(kcal: float, material_name: String)
## Germs swallowed with a bite (raw meat has them, cooking kills them). For the
## body's sickness later; nothing uses it yet.
signal ate_germs(amount: float)
signal tasted(good: bool)                     ## every bite: food, or something that isn't
signal hurt(part: String, pain: float)

const BODY_LAYER := 4        ## physics layer 3 (bit value 4): bodies
const FIRST_PERSON_HIDE_LAYER := 2  ## render layer 2: head, hidden in the eyes view
const PARTS := ["head", "torso", "left_hand", "right_hand", "feet"]

var controls := BodyControls.new()
var condition := BodyCondition.new()   ## body heat, wet skin, hurt limbs
var hands: Array = []        ## [left Hand, right Hand]
var left: Hand
var right: Hand

# Body numbers. Genes set these later; for now they come from tuning.cfg [body].
var height := 1.7
var walk_speed := 1.5
var run_speed := 5.0
var jump_speed := 4.0
var swim_speed := 1.0
var arm_length := 0.7
var hand_speed := 6.0
var strength := 350.0
var crouch_drop := 0.65
var cloth_color := Color(0.32, 0.42, 0.55)   ## set before the body enters the world

# State.
var heading := Vector3.FORWARD     ## facing direction, flat on the ground
var pitch := 0.0                   ## eyes up (+) / down (-), radians
var in_water := false
var planet: Planet                 ## knows where the water is (sea, lakes and rivers)
var _water_face := -1
var crouching := false
var kcal_eaten := 0.0
var germs_eaten := 0.0
var gut := {}                      ## eaten and not out yet: {"day", "fruit_kg"} (PlantLife empties it)
var walk_phase := 0.0
var pain := {"head": 0.0, "torso": 0.0, "left_hand": 0.0, "right_hand": 0.0, "feet": 0.0}

var _hand_local: Array = [BodyControls.REST[0], BodyControls.REST[1]]  ## eye space, smoothed
var _action: Array = [{}, {}]      ## running hand motion per hand (punch / swing / eat)
var _excepted: Array = []          ## objects we don't collide with (held, or just let go)
var _stance := 0.0                 ## 0 standing .. 1 kneeling (smoothed)
var _capsule: CapsuleShape3D
var step_height := 0.3
var _shape: CollisionShape3D
var _hurt_cool := [0.0, 0.0]
var _condition_wait := 0.0
var _air := 15.0                ## air temperature around the body, asked together with its condition

## A sleeper that has settled costs almost nothing: its body pauses and only looks up every
## REST_CHECK seconds (still on the ground? getting cold, wet or hurt?). Any order to move
## wakes it at once.
const REST_CHECK := 0.5
var resting := false
static var draw_bodies := true  ## off when there is no screen, see no_screen() in main.gd
var _rested := 0.0              ## seconds paused since the last look
var _settled := 0.0             ## seconds it has been lying still

# Visual parts.
var _vis: Node3D
var _torso: MeshInstance3D
var _head: Node3D
var _legs: Array = []
var _arms: Array = []
var _hand_meshes: Array = []


func _ready() -> void:
	add_to_group("detail_watchers")   # small ground plants grow in around agents
	height = Tuning.num("body", "height_m", height)
	walk_speed = Tuning.num("body", "walk_speed", walk_speed)
	run_speed = Tuning.num("body", "run_speed", run_speed)
	jump_speed = Tuning.num("body", "jump_speed", jump_speed)
	swim_speed = Tuning.num("body", "swim_speed", swim_speed)
	arm_length = Tuning.num("body", "arm_length_m", arm_length)
	hand_speed = Tuning.num("body", "hand_speed", hand_speed)
	strength = Tuning.num("body", "strength_n", strength)
	crouch_drop = Tuning.num("body", "crouch_drop_m", crouch_drop)

	collision_layer = BODY_LAYER
	collision_mask = Planet.TERRAIN_LAYER | Planet.OBJECT_LAYER
	motion_mode = CharacterBody3D.MOTION_MODE_GROUNDED
	floor_max_angle = deg_to_rad(50.0)
	floor_snap_length = 0.35
	floor_stop_on_slope = true
	floor_block_on_wall = true
	# Loose items are not moving platforms: stepping off a log that rolls
	# under the foot must not hand the body the log's spin as a jump.
	platform_on_leave = CharacterBody3D.PLATFORM_ON_LEAVE_DO_NOTHING
	platform_floor_layers = Planet.TERRAIN_LAYER
	safe_margin = 0.02
	step_height = Tuning.num("body", "step_height", step_height)
	_shape = CollisionShape3D.new()
	_capsule = CapsuleShape3D.new()
	_capsule.radius = 0.24
	_capsule.height = height
	_shape.shape = _capsule
	_shape.position.y = height * 0.5
	add_child(_shape)
	add_to_group(SandboxPhysics.FOCUS_GROUP)

	for i in 2:
		var h := Hand.new()
		h.name = "LeftHand" if i == 0 else "RightHand"
		h.strength = strength
		h.reach = 0.6   # grip lets go if the held point is dragged > 1.5x this away
		add_child(h)
		h.top_level = true
		h.set_ignore([get_rid()])
		h.grabbed.connect(_on_grabbed)
		h.released.connect(_on_released)
		hands.append(h)
	left = hands[0]
	right = hands[1]
	_build_visual()
	_place_hands()


## Put the body on the ground at `point`, facing `facing` (any direction; it is
## flattened onto the ground). Use this instead of setting global_position.
func place_at(point: Vector3, facing := Vector3.ZERO) -> void:
	var up := Planet.up_at(point)
	global_position = point + up * 0.05
	var f := facing if facing != Vector3.ZERO else up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD)
	heading = (f - up * f.dot(up)).normalized()
	velocity = Vector3.ZERO
	resting = false
	_settled = 0.0
	_orient(up)
	_place_hands()
	reset_physics_interpolation()
	for h in hands:
		h.reset_physics_interpolation()


# ---------------------------------------------------------------- geometry helpers

func up_dir() -> Vector3:
	return Planet.up_at(global_position)


## How far the upper body bends forward (radians). Looking down bends you over,
## which is how you reach the ground (together with kneeling).
func lean() -> float:
	return clampf(-pitch - 0.15, 0.0, 1.0)


func _hip_local() -> Vector3:
	return Vector3(0, height * 0.47 - crouch_drop * _stance, 0)


func _torso_up_local() -> Vector3:
	var l := lean()
	return Vector3(0, cos(l), -sin(l))


## Eyes, in body space.
func eye_local() -> Vector3:
	return _hip_local() + _torso_up_local() * (height * 0.46)


func eye_height() -> float:
	return eye_local().y


## Eye transform: where the eyes are and where they look (-z).
func eye_transform() -> Transform3D:
	var b := global_basis * Basis(Vector3.RIGHT, pitch)
	return Transform3D(b, global_transform * eye_local())


func eye_forward() -> Vector3:
	return -eye_transform().basis.z


func shoulder(i: int) -> Vector3:
	var x := -0.2 if i == 0 else 0.2
	return global_transform * (_hip_local() + Vector3(x, 0, 0) + _torso_up_local() * (height * 0.34))


func mouth_position() -> Vector3:
	return eye_transform() * Vector3(0, -0.09, -0.1)


## Can hand `i` reach this world point (from its shoulder)?
func can_reach(i: int, point: Vector3) -> bool:
	return shoulder(i).distance_to(point) <= arm_length + 0.05


## Is hand `i` where it was told to go (or as close as the arm allows)?
func hand_at_target(i: int) -> bool:
	var goal := _clamped_local(i, _target_eye(i))
	return (_hand_local[i] as Vector3).distance_to(goal) < 0.03


func hand_world(i: int) -> Vector3:
	return hands[i].global_position


## World point -> eye space (for setting hand targets from a world point).
func to_eye_space(world_point: Vector3) -> Vector3:
	return eye_transform().affine_inverse() * world_point


## Hips, facing where the body faces. Doesn't tilt when the eyes look up or down.
func hip_transform() -> Transform3D:
	return Transform3D(global_basis, global_transform * _hip_local())


## Where hand `i` is told to be, in eye space (whichever way it was told).
func _target_eye(i: int) -> Vector3:
	var t: Vector3 = controls.hand_target[i]
	return to_eye_space(hip_transform() * t) if controls.hands_from_hips else t


## What hand `i` could grab right where it is (the same reach as Hand.grab).
func thing_at_hand(i: int) -> Node3D:
	return _thing_at_hand(hands[i], 0.15)


# ---------------------------------------------------------------- per tick

func _physics_process(delta: float) -> void:
	if delta <= 0.0:
		return
	if resting and controls.lie_down and not controls.wants_to_move():
		_rested += delta
		if _rested < REST_CHECK:
			return
	else:
		resting = false
	var slept := _rested
	_rested = 0.0
	_condition_wait += slept
	var c := controls
	var up := up_dir()
	up_direction = up
	# Keep facing flat on the ground as "up" changes while walking around the planet.
	heading = heading - up * heading.dot(up)
	if heading.length() < 0.01:
		heading = up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD)
	heading = heading.normalized().rotated(up, -c.turn)
	pitch = clampf(pitch + c.look, -1.45, 1.45)
	_orient(up)

	for h: Hand in hands:
		h.forget_gone()
	_update_stance(delta)
	_move_body(delta, up)
	_push_things_we_walk_into()
	_update_hands(delta)
	_do_actions(delta)
	_feel(delta + slept)
	_update_exceptions()
	_update_visual(delta)
	_settle(delta)
	c.clear_triggers()


## Lying still for half a second, on dry ground, hands where they should be: pause.
func _settle(delta: float) -> void:
	if controls.lie_down and not controls.wants_to_move() and is_on_floor() and not in_water \
			and velocity.length() < 0.05 and _stance >= 1.0 and _action[0].is_empty() and _action[1].is_empty() \
			and (resting or (hand_at_target(0) and hand_at_target(1))):
		_settled += delta
	else:
		_settled = 0.0
	resting = _settled >= 0.5


func _orient(up: Vector3) -> void:
	var back := -heading
	var right_v := up.cross(back).normalized()
	global_basis = Basis(right_v, up, back).orthonormalized()


func _update_stance(delta: float) -> void:
	var want := 1.0 if controls.crouch and not in_water else 0.0
	if want < _stance:
		# Only stand up if there is room above the head.
		var q := PhysicsShapeQueryParameters3D.new()
		var cap := CapsuleShape3D.new()
		cap.radius = 0.2
		cap.height = height
		q.shape = cap
		q.transform = Transform3D(global_basis, global_transform * Vector3(0, height * 0.5 + 0.05, 0))
		q.collision_mask = Planet.TERRAIN_LAYER
		if not get_world_3d().direct_space_state.intersect_shape(q, 1).is_empty():
			want = _stance
	_stance = move_toward(_stance, want, delta * 3.0)
	crouching = _stance > 0.5
	var h := height - crouch_drop * _stance
	_capsule.height = maxf(h, _capsule.radius * 2.0 + 0.05)
	_shape.position.y = _capsule.height * 0.5


func _move_body(delta: float, up: Vector3) -> void:
	var c := controls
	var depth := _water_depth()
	in_water = depth > height * 0.55
	_update_condition(delta, depth)
	var v := velocity
	var v_up := up * v.dot(up)
	var v_flat := v - v_up
	var right_v := heading.cross(up)
	var wish := (heading * c.move.y + right_v * c.move.x).limit_length(1.0)
	var speed := run_speed if c.run else walk_speed
	if crouching:
		speed = walk_speed * 0.5
	speed *= condition.leg_power()
	var g := SkySystem.gravity_at(global_position)
	if in_water:
		speed = swim_speed * (1.6 if c.run else 1.0) * condition.swim_power()
		v_flat = v_flat.move_toward(wish * speed, 3.0 * delta)
		# Float: buoyancy grows as more of the body is under water.
		var under := clampf((depth - height * 0.45) / (height * 0.5), 0.0, 1.5)
		v_up += g * delta + up * g.length() * 1.2 * under * delta
		if c.swim_up:
			v_up += up * 7.0 * delta
		v_up *= maxf(0.0, 1.0 - 2.5 * delta)   # water drag
	elif is_on_floor():
		v_flat = v_flat.move_toward(wish * speed, 25.0 * delta)
		if c.jump and not crouching:
			v_up = up * jump_speed * condition.jump_power()
		else:
			v_up += g * delta
	else:
		v_flat = v_flat.move_toward(wish * speed, 3.0 * delta)
		v_up += g * delta
	velocity = v_flat + v_up
	var before := velocity
	move_and_slide()
	_feel_impact(before, up)
	if is_on_floor() and is_on_wall() and wish.length() > 0.3 and not in_water:
		_step_over(wish.normalized(), up)
	var flat_speed := (velocity - up * velocity.dot(up)).length()
	walk_phase += flat_speed * delta * 3.2


## How far the feet are under water right now (m, negative = above it).
func _water_depth() -> float:
	if planet == null:
		return Planet.radius + SkySystem.tide_at(global_position) - global_position.length()
	var w := planet.water_at(global_position, _water_face)
	_water_face = w["face"]
	return w["depth"]


## Something knee-high in the way (a log, a stone, a ledge): lift the foot over
## it if there is room above and beyond, the way people step over things.
func _step_over(dir: Vector3, up: Vector3) -> void:
	var lift := up * step_height
	var t := global_transform
	if test_move(t, lift):
		return
	var over := t.translated(lift)
	if test_move(over, dir * 0.12):
		return
	global_position += lift + dir * 0.12
	apply_floor_snap()


## A kinematic body does not shove loose things by itself; do it by hand so
## walking into a stick or a log moves it instead of standing on it forever.
func _push_things_we_walk_into() -> void:
	for i in get_slide_collision_count():
		var col := get_slide_collision(i)
		var o := col.get_collider()
		if o is RigidBody3D and not o.freeze and not _excepted.has(o):
			var n := col.get_normal()
			var up := up_dir()
			var flat := -(n - up * n.dot(up))
			if flat.length() < 0.1:
				continue
			o.sleeping = false
			var f := minf(strength * 0.5, 60.0 * o.mass)
			o.apply_force(flat.normalized() * f, col.get_position() - o.global_position)


# ---------------------------------------------------------------- hands

## Clamp an eye-space target to what the arm can reach from its shoulder.
func _clamped_local(i: int, local: Vector3) -> Vector3:
	var et := eye_transform()
	var world := et * local
	var sh := shoulder(i)
	var d := world - sh
	if d.length() > arm_length:
		world = sh + d.normalized() * arm_length
	return et.affine_inverse() * world


func _update_hands(delta: float) -> void:
	for i in 2:
		var goal := _target_eye(i)
		var speed := hand_speed
		var a: Dictionary = _action[i]
		if not a.is_empty():
			a["t"] += delta
			goal = _action_goal(i, a)
			speed = a.get("speed", hand_speed)
		goal = _clamped_local(i, goal)
		_hand_local[i] = (_hand_local[i] as Vector3).move_toward(goal, speed * condition.hand_power(i) * delta)
	_place_hands()


func _place_hands() -> void:
	if hands.is_empty():
		return
	var et := eye_transform()
	for i in 2:
		var h: Hand = hands[i]
		h.global_position = et * (_hand_local[i] as Vector3)
		h.global_basis = global_basis * (controls.wrist[i] as Basis) if controls.hands_from_hips else et.basis


## Short hand motions the body plays by itself for one trigger (like a reflex arc
## of a learned movement): a punch, a swing with a held thing, food to the mouth.
func _action_goal(i: int, a: Dictionary) -> Vector3:
	var side := -0.18 if i == 0 else 0.18
	match a["kind"]:
		"punch":
			# Fist straight out to the front and back.
			var k := sin(clampf(a["t"] / 0.3, 0.0, 1.0) * PI)
			return (BodyControls.REST[i] as Vector3).lerp(Vector3(side * 0.4, -0.15, -1.0), k)
		"swing":
			# Wind up over the shoulder, then chop down to the front.
			if a["t"] < 0.2:
				return Vector3(side * 1.4, 0.15, -0.15)
			return Vector3(side * 0.3, -0.55, -0.65)
		"eat":
			return to_eye_space(mouth_position()) + Vector3(0, -0.02, -0.06)
	return _target_eye(i)


func _do_actions(delta: float) -> void:
	var c := controls
	for i in 2:
		var h: Hand = hands[i]
		if c.drop[i]:
			h.release()
		if c.grab[i] and not h.is_holding():
			if not h.grab():
				event.emit("%s hand closes on nothing" % _hand_name(i))
		if c.throw[i] > 0.0 and h.is_holding():
			var dir := c.throw_dir if c.throw_dir != Vector3.ZERO else eye_forward() + up_dir() * 0.15
			event.emit("Thrown (%d%% effort)" % int(c.throw[i] * 100.0))
			h.throw(dir, c.throw[i])
		if c.press[i] > 0.0 and h.is_holding():
			h.push_held(-up_dir(), c.press[i])
		if c.push[i] > 0.0:
			var t := _thing_at_hand(h, 0.12)
			if t:
				h.push(t, h.global_position, eye_forward(), c.push[i])
		if c.hit[i] > 0.0 and _action[i].is_empty():
			if h.is_holding():
				_action[i] = {"kind": "swing", "t": 0.0, "speed": hand_speed * 2.5}
			else:
				_action[i] = {"kind": "punch", "t": 0.0, "speed": hand_speed * 1.5, "effort": c.hit[i], "done": false}
		if c.eat[i] and _action[i].is_empty() and h.held_object:
			_action[i] = {"kind": "eat", "t": 0.0, "speed": hand_speed}
		_run_action(i, delta)
	if c.attach:
		if right.attach() or left.attach():
			event.emit("Pressed together and it stuck")
		else:
			event.emit("Pressed together, but nothing sticky holds them")


func _run_action(i: int, _delta: float) -> void:
	var a: Dictionary = _action[i]
	if a.is_empty():
		return
	var h: Hand = hands[i]
	match a["kind"]:
		"punch":
			if not a["done"]:
				var t := _thing_at_hand(h, 0.08)
				if t is SandboxObject:
					var j := h.hit(t, h.global_position, eye_forward(), a["effort"])
					a["done"] = true
					event.emit("Punched %s (%.1f N*s)" % [t.mat.name, j])
					# Punching hard things hurts the knuckles.
					var p := clampf(j * t.mat.hardness / 60.0, 0.0, 1.0)
					if p > 0.05:
						_add_pain(PARTS[2 + i], p)
					if p > 0.4:
						condition.injure(BodyCondition.PARTS[2 + i], p * 0.15)
			if a["t"] > 0.3:
				_action[i] = {}
		"swing":
			if a["t"] > 0.45:
				_action[i] = {}
		"eat":
			var o := h.held_object
			if o == null or not is_instance_valid(o):
				_action[i] = {}
			elif h.global_position.distance_to(mouth_position()) < 0.15 or a["t"] > 0.8:
				_bite(i, o)
				_action[i] = {}


func _bite(i: int, o: SandboxObject) -> void:
	if h_dist_to_mouth(i) > 0.25:
		event.emit("Can't get it to the mouth")
		return
	if o.food_kcal_per_kg() <= 0.0 or o.burning:
		event.emit("Bit the %s. Not food." % o.mat.name)
		tasted.emit(false)
		return
	var bite_kg := Tuning.num("body", "bite_kg", 0.03)
	var eaten := minf(bite_kg, o.mass)
	var kcal := eaten * o.food_kcal_per_kg()
	kcal_eaten += kcal
	ate.emit(kcal, o.mat.name)
	tasted.emit(true)
	if PlantLife.now:
		if gut.is_empty():
			gut = {"day": PlantLife.now.today(), "fruit_kg": 0.0}
		if o.mat.name == PlantLife.FRUIT:
			gut["fruit_kg"] += eaten
	if o.food_germs() > 0.0:
		germs_eaten += eaten * o.food_germs()
		ate_germs.emit(eaten * o.food_germs())
	event.emit("Ate %s (%.0f kcal)" % [o.mat.name, kcal])
	if o.mass - eaten < 0.002:
		for h: Hand in hands:    # both may hold it
			if h.held_object == o:
				h.release()
		o.queue_free()
	else:
		o.mass -= eaten


func h_dist_to_mouth(i: int) -> float:
	return (hands[i] as Hand).global_position.distance_to(mouth_position())


## The closest loose thing (object or rope) touching the hand, or null.
func _thing_at_hand(h: Hand, within: float) -> Node3D:
	var p := h.global_position
	var best: Node3D = null
	var best_d := within
	for o in SandboxPhysics.things_near(p, within):
		if not is_instance_valid(o) or o == h.held_object or o.dormant:
			continue
		if o.global_position.distance_to(p) > o.max_dimension() + within + 0.1:
			continue
		var d := h._distance_to_object(o, p)
		if d < best_d:
			best_d = d
			best = o
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb) or fb.dormant:
			continue
		var k: int = fb.nearest_particle(p)
		if k >= 0 and fb.world(k).distance_to(p) - fb.radius < best_d:
			best_d = fb.world(k).distance_to(p) - fb.radius
			best = fb
	return best


func _hand_name(i: int) -> String:
	return "Left" if i == 0 else "Right"


# ---------------------------------------------------------------- held things never hit their own body

func _on_grabbed(_h: Hand, what: Node3D) -> void:
	if what is SandboxObject:
		for b in FrictionLock.bundle_of(what):
			if not _excepted.has(b):
				add_collision_exception_with(b)
				_excepted.append(b)


func _on_released(_h: Hand, _what: Node3D) -> void:
	pass   # exceptions are dropped in _update_exceptions once the thing is clear of us


func _update_exceptions() -> void:
	if Engine.get_physics_frames() % 6 != 0:
		return
	var held: Array = []
	for h in hands:
		if h.held_object and is_instance_valid(h.held_object):
			held.append_array(FrictionLock.bundle_of(h.held_object))
	var up := up_dir()
	for o in _excepted.duplicate():
		if not is_instance_valid(o):
			_excepted.erase(o)
			continue
		if held.has(o):
			continue
		var rel: Vector3 = o.global_position - global_position
		var flat := rel - up * rel.dot(up)
		var along := rel.dot(up)
		var clear: bool = flat.length() > _capsule.radius + o.max_dimension() * 0.5 + 0.1 or along > height + 0.3 or along < -0.3
		if clear:
			remove_collision_exception_with(o)
			_excepted.erase(o)


# ---------------------------------------------------------------- body heat, falls, hurt limbs

## How hurt a part is: 0 fine .. 1 useless. Names: BodyCondition.PARTS.
func injury(part: String) -> float:
	return condition.injury[part]


## Body heat, wetness and healing change slowly, so twice a second is enough.
func _update_condition(delta: float, depth: float) -> void:
	_condition_wait += delta
	if _condition_wait < 0.5:
		return
	var effort := clampf(velocity.length() / maxf(run_speed, 0.1), 0.0, 1.0)
	var tall := maxf(_capsule.height, 0.1)
	condition.pass_time(_condition_wait, global_position, clampf(depth / tall, 0.0, 1.0), effort)
	_condition_wait = 0.0
	_air = SandboxPhysics.ambient_temp_at(global_position)
	for i in 2:
		hands[i].strength = strength * condition.hand_power(i)


## Falls and hard bumps: what counts is the speed straight into whatever we hit.
func _feel_impact(before: Vector3, up: Vector3) -> void:
	var worst := 0.0
	var on_feet := true
	for i in get_slide_collision_count():
		var n := get_slide_collision(i).get_normal()
		var speed := -before.dot(n)
		if speed > worst:
			worst = speed
			on_feet = n.dot(up) > 0.5
	var harm := condition.hit_ground(worst, on_feet, crouching)
	if harm.is_empty():
		return
	event.emit("Hit %s at %.0f m/s" % ["the ground" if on_feet else "something", worst])
	for part in harm:
		_add_pain("feet" if part.ends_with("_leg") else part, 0.3 + harm[part])


# ---------------------------------------------------------------- touch

func _feel(delta: float) -> void:
	for part in pain.keys():
		var use := 0.0
		if part == "feet":
			use = clampf(velocity.length() / maxf(walk_speed, 0.1), 0.0, 1.0) if is_on_floor() else 0.0
		elif part == "left_hand" or part == "right_hand":
			use = 1.0 if hands[PARTS.find(part) - 2].is_holding() else 0.0
		pain[part] = maxf(condition.soreness(part, use), pain[part] - delta * 0.25)
	for i in 2:
		_hurt_cool[i] = maxf(0.0, _hurt_cool[i] - delta)
		var t: float = hands[i].felt_temperature() if hands[i].is_holding() else _air
		if t > 45.0:
			_add_pain(PARTS[2 + i], clampf((t - 45.0) / 40.0, 0.0, 1.0) * delta * 3.0, i)
		# Burns last. Uses the whole thing's heat: a glowing tip far from the hand doesn't burn it.
		var o: SandboxObject = hands[i].held_object
		if o and is_instance_valid(o) and o.temperature > 60.0:
			condition.injure(BodyCondition.PARTS[2 + i], clampf((o.temperature - 60.0) / 200.0, 0.0, 1.0) * delta * 0.3)


func _add_pain(part: String, amount: float, hand_i := -1) -> void:
	pain[part] = clampf(pain[part] + amount, 0.0, 1.0)
	if hand_i >= 0 and _hurt_cool[hand_i] > 0.0:
		return
	if hand_i >= 0:
		_hurt_cool[hand_i] = 1.0
	hurt.emit(part, pain[part])


## Set by AgentSenses: the mouth is at fresh water.
var mouth_wet := false


## What each body part feels right now: [contact, pressure, temperature C, pain 0..1]
## per part, same order as ai/aiworld/interface.py BODY_PARTS / TOUCH_FEATURES.
func touch() -> Dictionary:
	var out := {}
	var air := condition.felt_temp   # skin feels wind, wet, sun and fire, not just the air
	var g := Planet.gravity_at(global_position).length()
	out["head"] = [1.0 if mouth_wet else 0.0, 0.0, air, pain["head"]]
	out["torso"] = [1.0 if get_slide_collision_count() > 0 and not is_on_floor() else 0.0, 0.0, air, pain["torso"]]
	for i in 2:
		var h: Hand = hands[i]
		# Touching something it could close on counts as contact, so a grab that misses feels different.
		var contact := 1.0 if h.is_holding() or (not resting and thing_at_hand(i) != null) else 0.0
		var pressure := 0.0
		if h.held_object and is_instance_valid(h.held_object):
			pressure = clampf(h.held_object.mass * g / maxf(strength, 1.0), 0.0, 1.0)
		out[PARTS[2 + i]] = [contact, pressure, h.felt_temperature() if h.is_holding() else air, pain[PARTS[2 + i]]]
	out["feet"] = [1.0 if is_on_floor() else 0.0, 1.0 if is_on_floor() else 0.0, air, pain["feet"]]
	return out


# ---------------------------------------------------------------- looks (low-poly, built in code)

func _build_visual() -> void:
	_vis = Node3D.new()
	_vis.name = "Visual"
	add_child(_vis)
	var skin := _mat(Color(0.86, 0.66, 0.5))
	var cloth := _mat(cloth_color)
	var dark := _mat(Color(0.08, 0.06, 0.05))

	_torso = MeshInstance3D.new()
	var tm := CapsuleMesh.new()
	tm.radius = 0.17
	tm.height = 0.62
	tm.radial_segments = 6
	tm.rings = 1
	_torso.mesh = tm
	_torso.material_override = cloth
	_vis.add_child(_torso)

	_head = Node3D.new()
	_vis.add_child(_head)
	var head_mesh := MeshInstance3D.new()
	var hm := SphereMesh.new()
	hm.radius = 0.12
	hm.height = 0.26
	hm.radial_segments = 8
	hm.rings = 4
	head_mesh.mesh = hm
	head_mesh.material_override = skin
	head_mesh.layers = FIRST_PERSON_HIDE_LAYER
	_head.add_child(head_mesh)
	for s in [-1.0, 1.0]:
		var eye := MeshInstance3D.new()
		var em := SphereMesh.new()
		em.radius = 0.022
		em.height = 0.044
		em.radial_segments = 5
		em.rings = 2
		eye.mesh = em
		eye.material_override = dark
		eye.position = Vector3(0.045 * s, 0.02, -0.105)
		eye.layers = FIRST_PERSON_HIDE_LAYER
		_head.add_child(eye)

	for s in [-1.0, 1.0]:
		var leg := MeshInstance3D.new()
		var lm := CylinderMesh.new()
		lm.top_radius = 0.075
		lm.bottom_radius = 0.06
		lm.height = 0.8
		lm.radial_segments = 5
		lm.rings = 1
		leg.mesh = lm
		leg.material_override = cloth
		_vis.add_child(leg)
		_legs.append(leg)

	for i in 2:
		var arm := MeshInstance3D.new()
		var am := CylinderMesh.new()
		am.top_radius = 0.045
		am.bottom_radius = 0.04
		am.height = 1.0
		am.radial_segments = 5
		am.rings = 1
		arm.mesh = am
		arm.material_override = skin
		arm.top_level = true
		_vis.add_child(arm)
		_arms.append(arm)
		var hand_mesh := MeshInstance3D.new()
		var hsm := SphereMesh.new()
		hsm.radius = 0.045
		hsm.height = 0.09
		hsm.radial_segments = 6
		hsm.rings = 3
		hand_mesh.mesh = hsm
		hand_mesh.material_override = skin
		hands[i].add_child(hand_mesh)
		_hand_meshes.append(hand_mesh)


func _mat(c: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = 0.9
	return m


func _update_visual(_delta: float) -> void:
	if _vis == null or not draw_bodies:
		return
	var hip := _hip_local()
	var tu := _torso_up_local()
	var lean_b := Basis(Vector3.RIGHT, -lean())
	_torso.transform = Transform3D(lean_b, hip + tu * (height * 0.19))
	_head.transform = Transform3D(Basis(Vector3.RIGHT, pitch * 0.5 - lean() * 0.5) * lean_b, hip + tu * (height * 0.43))
	var hip_y := hip.y
	for k in 2:
		var leg: MeshInstance3D = _legs[k]
		var s := -1.0 if k == 0 else 1.0
		var swing := sin(walk_phase + PI * k) * 0.5 if is_on_floor() and not crouching else 0.0
		var bend := 1.25 * _stance   # kneel: thighs forward
		var b := Basis(Vector3.RIGHT, swing + bend)
		var leg_len := 0.8
		leg.transform = Transform3D(b, Vector3(0.09 * s, hip_y, 0) + b * Vector3(0, -leg_len * 0.5, 0))
	for i in 2:
		var arm: MeshInstance3D = _arms[i]
		var a := shoulder(i)
		var b2: Vector3 = hands[i].global_position
		var d := b2 - a
		var l := maxf(d.length(), 0.05)
		var y := d / l
		var x := y.cross(global_basis.z)
		if x.length() < 0.01:
			x = y.cross(global_basis.x)
		x = x.normalized()
		var z := x.cross(y).normalized()
		arm.global_transform = Transform3D(Basis(x, y, z) * Basis.from_scale(Vector3(1, l, 1)), a + d * 0.5)
