class_name HumanPlayer
extends Node3D
## Keyboard + mouse control of an AgentBody: the human test player.
##
## It only writes into body.controls (the same BodyControls a brain will fill), so
## these exact controls become possession later. A few "helper motions" (rub, wind)
## are just hand paths a human can't easily draw with a mouse; they still go
## through the normal hand targets, with the same speed and arm-length limits.
## Spawning items is the god power and does not go through the body.

signal message(text: String)

const SPAWN_KEYS := {
	KEY_1: "stick", KEY_2: "green_stick", KEY_3: "log", KEY_4: "stone", KEY_5: "flint",
	KEY_6: "grass_bundle", KEY_7: "resin", KEY_8: "vine", KEY_9: "sapling", KEY_0: "board",
	KEY_MINUS: "berry", KEY_EQUAL: "bone",
}
const LONG_THINGS := ["stick", "green_stick", "log", "bone"]
const CLICK_PX := 10.0        ## mouse moved less than this ...
const CLICK_S := 0.35         ## ... and let go this fast = a click, not moving the hand
const WHEEL_PX := 20.0        ## one wheel notch counts as this much mouse movement

var body: AgentBody
var world: PhysicsSandboxWorld
var cam: Camera3D
var active := true            ## false = body left alone (overview camera is on)
var first_person := false

var aim_point := Vector3.INF   ## what the crosshair is on (world), INF = nothing
var aim_thing: Node3D = null   ## object or rope under the crosshair
var aim_dir := Vector3.FORWARD

var _sens := 0.0025
var _hand_sens := 0.002
var _cam_dist := 3.0
var _charge := [-1.0, -1.0]    ## throw charge start time (s), -1 = not charging
var _pending_grab := [-1.0, -1.0]
var _carry := [false, false]   ## hand is easing back to the carry pose
var _carry_low := [0.0, 0.0]   ## height to hold a thing at while still kneeling
var _hand_user: Array = [Vector3.ZERO, Vector3.ZERO]  ## hand targets the user set, from the hips
var _wrist: Array = [Basis(), Basis()]                ## how the user turned each hand
var _placed := [false, false]  ## the user put this hand somewhere: leave it there
var _down := [false, false]    ## that hand's mouse button is held
var _down_t := [0.0, 0.0]
var _dragged := [0.0, 0.0]     ## mouse pixels moved since the button went down
var _t := 0.0
var _wind_angle := 0.0
var _crouch := false


func _ready() -> void:
	process_physics_priority = -5     # fill controls before the body runs
	_sens = Tuning.num("player", "mouse_sensitivity", _sens)
	_hand_sens = Tuning.num("player", "hand_mouse_sensitivity", _hand_sens)
	_cam_dist = Tuning.num("player", "camera_distance_m", _cam_dist)
	cam = Camera3D.new()
	cam.name = "PlayerCamera"
	cam.fov = 70.0
	cam.near = 0.05
	cam.far = 40000.0
	cam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	add_child(cam)
	cam.top_level = true


func attach_body(b: AgentBody) -> void:
	body = b
	for i in 2:
		_rest_hand(i)
		_charge[i] = -1.0
		_down[i] = false


func set_active(on: bool) -> void:
	active = on
	_down = [false, false]
	if body:
		var c := body.controls
		c.reset()
		for i in 2:
			# Take over / hand over the hands where they are. Brains use eye space.
			var at := body.hand_world(i)
			if on:
				_hand_user[i] = body.hip_transform().affine_inverse() * at
				_pending_grab[i] = -1.0
			else:
				c.hand_target[i] = body.to_eye_space(at)
		c.hands_from_hips = on
	if on:
		cam.make_current()
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	if not active or body == null:
		return
	var c := body.controls
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var d: Vector2 = event.relative
		if not _mouse_to_hands(Vector3(d.x, -d.y, 0), Input.is_physical_key_pressed(KEY_SHIFT)):
			c.turn += d.x * _sens
			c.look -= d.y * _sens
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and not event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_hand_button(0, false)
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			_hand_button(1, false)
	elif event is InputEventMouseButton:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			return
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				_hand_button(0, true)
			MOUSE_BUTTON_RIGHT:
				_hand_button(1, true)
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				var dz := -1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0
				if not _mouse_to_hands(Vector3(0, 0, dz * WHEEL_PX), Input.is_physical_key_pressed(KEY_SHIFT)):
					_cam_dist = clampf(_cam_dist * (0.88 if dz < 0.0 else 1.12), 1.2, 12.0)
		get_viewport().set_input_as_handled()
	elif event is InputEventKey:
		var k: int = event.physical_keycode
		if event.pressed and not event.echo:
			match k:
				KEY_ESCAPE:
					Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
					_down = [false, false]
				KEY_V:
					first_person = not first_person
				KEY_C:
					_crouch = not _crouch
				KEY_SPACE:
					c.jump = true
				KEY_Q:
					_charge[0] = _t
				KEY_E:
					_charge[1] = _t
				KEY_X:
					# Punch / swing with the right hand (left if only the left holds something).
					var i := 0 if left_only_holding() else 1
					c.hit[i] = 1.0
				KEY_G:
					c.attach = true
				KEY_T:
					var j := 1 if body.right.held_object else 0
					if body.hands[j].held_object:
						c.eat[j] = true
					else:
						message.emit("Nothing in your hands to eat")
				KEY_Z:
					# Hands back to rest.
					_rest_hand(0)
					_rest_hand(1)
				KEY_F6:
					var o := aim_thing as SandboxObject
					if o:
						o.ignite()
						message.emit("[debug] set %s on fire" % o.mat.name)
				KEY_F7:
					var o2 := aim_thing as SandboxObject
					if o2:
						o2.wetness = 1.0
						if o2.burning:
							o2.extinguish()
						message.emit("[debug] soaked %s" % o2.mat.name)
				_:
					if SPAWN_KEYS.has(k):
						spawn_item(SPAWN_KEYS[k])
					else:
						return
			get_viewport().set_input_as_handled()
		elif not event.pressed:
			if k == KEY_Q or k == KEY_E:
				var i := 0 if k == KEY_Q else 1
				if _charge[i] >= 0.0:
					var effort := clampf((_t - _charge[i]) / Tuning.num("player", "throw_charge_s", 0.8), 0.15, 1.0)
					c.throw[i] = effort
					c.throw_dir = aim_dir + body.up_dir() * 0.15
					_charge[i] = -1.0
					_rest_hand(i)


func left_only_holding() -> bool:
	return body.left.is_holding() and not body.right.is_holding()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_down = [false, false]   # we would never hear the button being let go


## Is the mouse moving this hand right now (instead of the view)?
func moving_hand(i: int) -> bool:
	return _down[i] or (active and Input.is_key_pressed(KEY_ALT if i == 0 else KEY_CTRL))


## World point -> measured from the hips (how _hand_user is stored).
func _from_hips(point: Vector3) -> Vector3:
	return body.hip_transform().affine_inverse() * point


## Relaxed pose: the same spot as BodyControls.REST when looking straight ahead.
func _rest_pose(i: int) -> Vector3:
	return (BodyControls.REST[i] as Vector3) + Vector3(0, body.height * 0.46, 0)


func _rest_hand(i: int) -> void:
	_hand_user[i] = _rest_pose(i)
	_wrist[i] = Basis()
	_placed[i] = false
	_carry[i] = false
	_pending_grab[i] = -1.0


## Mouse button of hand `i`. Holding it = the mouse moves that hand.
## A short click without moving = grab / let go.
func _hand_button(i: int, pressed: bool) -> void:
	if pressed:
		_down[i] = true
		_down_t[i] = _t
		_dragged[i] = 0.0
	elif _down[i]:
		_down[i] = false
		if _dragged[i] < CLICK_PX and _t - _down_t[i] < CLICK_S:
			_grab_or_drop(i)


## Sends mouse movement (pixels; z = wheel) to the hands being moved.
## Returns false if no hand is, so the view should move instead.
func _mouse_to_hands(d: Vector3, twist: bool) -> bool:
	var any := false
	for i in 2:
		if not moving_hand(i):
			continue
		any = true
		_dragged[i] += d.length()
		if _down[i] and _dragged[i] < CLICK_PX:
			continue   # a click with a slightly shaky hand
		if twist:
			_turn_wrist(i, d)
		else:
			_nudge_hand(i, d * _hand_sens)
	return any


## Move a hand by `d` metres as seen on screen (right, up, towards you).
func _nudge_hand(i: int, d: Vector3) -> void:
	var v: Vector3 = _hand_user[i]
	if not _placed[i]:
		v = _from_hips(body.hand_world(i))   # start from where the hand is
	v += Basis(Vector3.RIGHT, body.pitch) * d
	# Not through your own chest, and not further than the arm goes (else the
	# mouse has to come all the way back before the hand moves again).
	v.z = minf(v.z, -0.12 if absf(v.x) < 0.3 else 0.3)
	var sh := _from_hips(body.shoulder(i))
	v = sh + (v - sh).limit_length(body.arm_length)
	_hand_user[i] = v
	_placed[i] = true
	_carry[i] = false
	_pending_grab[i] = -1.0


## Turn a hand (and what it holds): mouse sideways / up = swivel / tip, wheel = roll.
func _turn_wrist(i: int, d: Vector3) -> void:
	var r := d * _sens * 2.0
	var view := Basis(Vector3.RIGHT, body.pitch)
	var turn := Basis(Vector3.UP, r.x) * Basis(Vector3.RIGHT, r.y) * Basis(view.z, r.z)
	_wrist[i] = (turn * (_wrist[i] as Basis)).orthonormalized()


func _grab_or_drop(i: int) -> void:
	var h: Hand = body.hands[i]
	if h.is_holding():
		body.controls.drop[i] = true
		if not _placed[i]:
			_rest_hand(i)
		return
	if _placed[i] and body.thing_at_hand(i):
		# You already put the hand on something: close it right there.
		body.controls.grab[i] = true
		return
	if aim_point == Vector3.INF:
		message.emit("Nothing under the crosshair")
		return
	if not body.can_reach(i, aim_point):
		message.emit("Too far to reach (kneel with C to reach the ground)")
		return
	# Reach out to the spot under the crosshair, then close the hand there.
	_hand_user[i] = _from_hips(aim_point)
	_pending_grab[i] = _t
	_placed[i] = false
	_carry[i] = false


# ---------------------------------------------------------------- per tick

func _physics_process(delta: float) -> void:
	_t += delta
	if body == null:
		return
	_update_aim()
	if not active:
		return
	var c := body.controls
	var mv := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		mv.y += 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		mv.y -= 1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		mv.x += 1.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		mv.x -= 1.0
	c.move = mv
	c.run = Input.is_physical_key_pressed(KEY_SHIFT) and not (moving_hand(0) or moving_hand(1))
	c.swim_up = Input.is_physical_key_pressed(KEY_SPACE)
	c.crouch = _crouch
	var press := 0.3 if Input.is_physical_key_pressed(KEY_F) else 0.0
	var push := 1.0 if Input.is_physical_key_pressed(KEY_P) else 0.0
	for i in 2:
		c.press[i] = press
		c.push[i] = push if i == 1 else 0.0
	if push > 0.0 and aim_point != Vector3.INF and body.can_reach(1, aim_point) and not body.right.is_holding():
		_hand_user[1] = _from_hips(aim_point)
	_update_grabs()
	_apply_hand_targets(delta)


func _update_grabs() -> void:
	var c := body.controls
	for i in 2:
		if _pending_grab[i] < 0.0:
			continue
		var h: Hand = body.hands[i]
		if h.is_holding():
			_pending_grab[i] = -1.0
			_carry[i] = true
			_carry_low[i] = (_hand_user[i] as Vector3).y + 0.05
			continue
		var waited: float = _t - _pending_grab[i]
		if body.hand_at_target(i) or waited > 0.6:
			if waited > 0.75:
				# Tried and missed.
				_rest_hand(i)
			elif not c.grab[i]:
				c.grab[i] = true


## Final hand targets: what the user set, plus helper motions (rub, wind).
func _apply_hand_targets(delta: float) -> void:
	var c := body.controls
	c.hands_from_hips = true
	for i in 2:
		if _carry[i]:
			# After a grab: still kneeling = keep it where you took it (just lifted
			# a bit), standing = bring it in front of the chest.
			var cur: Vector3 = _hand_user[i]
			var to := _rest_pose(i)
			if body.crouching:
				to = Vector3(cur.x, maxf(cur.y, _carry_low[i]), cur.z)
			_hand_user[i] = cur.move_toward(to, delta * 1.5)
			if not body.crouching and cur.distance_to(to) < 0.01:
				_carry[i] = false
		c.hand_target[i] = _hand_user[i]
		c.wrist[i] = _wrist[i]
	if Input.is_physical_key_pressed(KEY_R):
		# Rub: hands that hold something go fast back and forth sideways (fire plough).
		# With both hands full the left one holds still (it keeps the board down).
		var off := Vector3(sin(_t * TAU * 3.0) * 0.12, 0, 0)
		for i in 2:
			if body.hands[i].is_holding() and (i == 1 or not body.right.is_holding()):
				c.hand_target[i] = (_hand_user[i] as Vector3) + off
	if Input.is_physical_key_pressed(KEY_K):
		# Wind: left hand circles around the right hand (wrap a vine around a stick).
		_wind_angle += delta * 5.0
		c.hand_target[0] = _from_hips(body.eye_transform() * wind_target(_wind_angle))


## Left-hand target (eye space) for winding: circles around whatever the right
## hand holds, ~10 cm from the grip, slowly sliding along it so the turns
## sit side by side. With an empty right hand it circles the right hand itself.
func wind_target(angle: float) -> Vector3:
	var grip := body.right.global_position
	var o := body.right.held_object
	var axis := body.eye_transform().basis.z
	var center := grip
	var radius := 0.07
	if o and is_instance_valid(o):
		axis = o.long_axis_global()
		var to_mid := o.global_position - grip
		if to_mid.dot(axis) < 0.0:
			axis = -axis
		# Point on the held thing's axis ~15 cm from the grip (plus a slow slide).
		var foot := o.global_position + axis * (grip - o.global_position).dot(axis)
		center = foot + axis * (0.1 + 0.03 * sin(angle * 0.15))
		radius = o.cross_radius() + 0.025
	var u := axis.cross(body.up_dir())
	if u.length() < 0.1:
		u = axis.cross(body.heading)
	u = u.normalized()
	var v := axis.cross(u).normalized()
	return body.to_eye_space(center + (u * cos(angle) + v * sin(angle)) * radius)


func _update_aim() -> void:
	var from := cam.global_position
	aim_dir = -cam.global_basis.z
	# Start the ray at the body (not behind it at the camera) so we don't pick
	# things between the camera and the player.
	var skip := maxf(0.0, (body.eye_transform().origin - from).dot(aim_dir) - 0.3)
	from += aim_dir * skip
	var to := from + aim_dir * 40.0
	var q := PhysicsRayQueryParameters3D.create(from, to, Planet.TERRAIN_LAYER | Planet.OBJECT_LAYER, [body.get_rid()])
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	aim_point = hit.position if hit else Vector3.INF
	aim_thing = hit.collider if hit and hit.collider is SandboxObject else null
	# Ropes are not physics shapes: pick the nearest rope bit close to the ray.
	var best := 0.07
	var limit := from.distance_to(aim_point) + 0.05 if aim_point != Vector3.INF else 40.0
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb) or fb.dormant:
			continue
		if fb.center().distance_to(from) > 30.0:
			continue
		for k in fb.count():
			var p: Vector3 = fb.world(k)
			var along := (p - from).dot(aim_dir)
			if along < 0.0 or along > limit:
				continue
			var d := (from + aim_dir * along).distance_to(p)
			if d < best:
				best = d
				aim_point = p
				aim_thing = fb


# ---------------------------------------------------------------- camera

func _process(_delta: float) -> void:
	if body == null or not active:
		return
	var bt := body.get_global_transform_interpolated()
	var up := bt.basis.y
	var eye_b := bt.basis * Basis(Vector3.RIGHT, body.pitch)
	var eye := bt * body.eye_local()
	if first_person:
		cam.global_transform = Transform3D(eye_b, eye + eye_b * Vector3(0, 0, -0.08))
		cam.cull_mask = 0xFFFFF & ~AgentBody.FIRST_PERSON_HIDE_LAYER
		return
	cam.cull_mask = 0xFFFFF
	# Over the right shoulder, pulled in if the ground is in the way.
	var pivot := eye + bt.basis.x * 0.4 + up * 0.1
	var want := pivot + eye_b.z * _cam_dist
	var q := PhysicsRayQueryParameters3D.create(pivot, want, Planet.TERRAIN_LAYER)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit:
		want = pivot + (hit.position - pivot) * 0.85
	cam.global_transform = Transform3D(eye_b, want)


# ---------------------------------------------------------------- god power: spawn items

func spawn_item(kind: String) -> Node3D:
	if world == null or body == null:
		return null
	var up := body.up_dir()
	var at: Vector3
	if aim_point != Vector3.INF and aim_point.distance_to(body.global_position) < 5.0:
		at = aim_point
	else:
		at = body.global_position + body.heading * 1.2
	at += Planet.up_at(at) * (0.25 if kind != "sapling" else 0.0)
	if kind == "sapling":
		# Plant it in the ground.
		at = at - Planet.up_at(at) * 0.05
	up = Planet.up_at(at)
	var n := world.spawn(kind, at, null, up)
	if n is SandboxObject:
		var side := body.heading.cross(up).normalized()
		var b := Basis(side, up, side.cross(up)).orthonormalized()
		if LONG_THINGS.has(kind):
			# Lay long things down, pointing away from you.
			b = Basis(side, body.heading, up).orthonormalized()
		n.global_basis = b
	message.emit("Spawned %s" % kind.replace("_", " "))
	return n
