class_name OverviewCamera
extends Camera3D
## Free camera that floats around the planet, from orbit down to the ground.
##
##   Mouse wheel ........ zoom in / out
##   Left drag .......... drag the planet around
##   Right drag ......... turn and tilt
##   W A S D / arrows ... move over the surface (Shift = faster)
##   Q / E .............. turn left / right
##   Page Up / Down ..... tilt

var planet: Planet
var sky: SkySystem

var _orient := Basis()          # y = "up" at the point we look at, -z = heading
var _distance := 3000.0         # metres from the ground point we look at
var _tilt_offset := 0.0         # extra tilt the user added (radians)
var _ground_r := 1200.0         # radius of the ground under the focus point
var _min_d := 3.0
var _max_d := 60000.0
var _speed := 1.2
var _zoom_step := 1.15
var _sens := 0.004


func _ready() -> void:
	_min_d = Tuning.num("camera", "min_distance_m", 3.0)
	_speed = Tuning.num("camera", "move_speed", 1.2)
	_zoom_step = Tuning.num("camera", "zoom_step", 1.15)
	_sens = Tuning.num("camera", "mouse_sensitivity", 0.004)
	fit_planet()
	_distance = clampf(Planet.radius * 2.2, _min_d, _max_d)
	near = 0.1


## Adjusts the limits to the planet's size. Call it after a planet is built.
func fit_planet() -> void:
	_ground_r = Planet.radius
	_max_d = Planet.radius * Tuning.num("camera", "max_distance_planet_radii", 40.0)


## Point the camera at a direction from the planet centre, at a distance.
func look_at_dir(dir: Vector3, dist: float) -> void:
	var up := dir.normalized()
	var side := up.cross(Vector3.UP if absf(up.y) < 0.9 else Vector3.RIGHT).normalized()
	_orient = Basis(side, up, side.cross(up))
	_distance = clampf(dist, _min_d, _max_d)


func focus_point() -> Vector3:
	return _orient.y * _ground_r


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_distance = maxf(_min_d, _distance / _zoom_step)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_distance = minf(_max_d, _distance * _zoom_step)
	elif event is InputEventMouseMotion:
		if event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			# Grab-and-drag: move proportional to how far away we are.
			var k := (_distance + 2.0) / get_viewport().get_visible_rect().size.y * 1.6
			_move(-event.relative.y * k, -event.relative.x * k)
		elif event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
			_orient = _orient.rotated(_orient.y, -event.relative.x * _sens).orthonormalized()
			_tilt_offset = clampf(_tilt_offset + event.relative.y * _sens, -1.2, 1.2)


## Move the focus point over the surface by metres (forward, right).
func _move(fwd_m: float, right_m: float) -> void:
	var r := maxf(_ground_r, 1.0)
	if fwd_m != 0.0:
		_orient = _orient.rotated(_orient.x, -fwd_m / r)
	if right_m != 0.0:
		_orient = _orient.rotated(_orient.z, -right_m / r)
	_orient = _orient.orthonormalized()


func _process(delta: float) -> void:
	var f := Input.get_axis(&"ui_down", &"ui_up")
	var s := Input.get_axis(&"ui_left", &"ui_right")
	if Input.is_physical_key_pressed(KEY_W): f += 1.0
	if Input.is_physical_key_pressed(KEY_S): f -= 1.0
	if Input.is_physical_key_pressed(KEY_D): s += 1.0
	if Input.is_physical_key_pressed(KEY_A): s -= 1.0
	var turn := 0.0
	if Input.is_physical_key_pressed(KEY_Q): turn += 1.0
	if Input.is_physical_key_pressed(KEY_E): turn -= 1.0
	if Input.is_physical_key_pressed(KEY_PAGEUP): _tilt_offset -= delta
	if Input.is_physical_key_pressed(KEY_PAGEDOWN): _tilt_offset += delta
	_tilt_offset = clampf(_tilt_offset, -1.2, 1.2)
	var fast := 3.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 1.0
	var mps := (_distance + 5.0) * _speed * fast
	_move(f * mps * delta, s * mps * delta)
	# Close by, the camera turns with the ground. From far away it hangs still
	# between the stars, so you see the planet spin.
	if sky:
		var free := smoothstep(0.8, 1.6, _distance / Planet.radius)
		_orient = _orient.rotated(Vector3.UP, -sky.spin_step * free).orthonormalized()
	if turn != 0.0:
		_orient = _orient.rotated(_orient.y, turn * 1.5 * delta).orthonormalized()
	_update_transform()


func _physics_process(_delta: float) -> void:
	# Keep the focus point glued to the ground (or the water surface).
	if planet and planet.is_inside_tree():
		var p := planet.surface_point(_orient.y)
		_ground_r = lerpf(_ground_r, p.length(), 0.3)


func _update_transform() -> void:
	# See far from orbit and close on the ground, but never both at once: a huge
	# far / near ratio makes the picture flicker.
	near = clampf(_distance * 0.01, 0.1, Planet.radius * 0.1)
	far = maxf(40000.0, Planet.radius * 2.0)
	if _distance > Planet.radius * 0.3:
		far = maxf(far, _distance + (sky.view_range() if sky else Planet.radius * 2.0))
	var up := _orient.y
	var fwd := -_orient.z
	# Far away: look straight down. Close up: look towards the horizon.
	var t := clampf(log(_distance / _min_d) / log(Planet.radius * 10.0 / _min_d), 0.0, 1.0)
	var pitch := lerpf(deg_to_rad(12.0), deg_to_rad(89.0), smoothstep(0.15, 0.8, t))
	pitch = clampf(pitch + _tilt_offset, deg_to_rad(3.0), deg_to_rad(89.5))
	var target := up * _ground_r
	var pos := target + (-fwd * cos(pitch) + up * sin(pitch)) * _distance
	# Never go under the ground.
	if pos.length() < _ground_r + 1.5:
		pos = pos.normalized() * (_ground_r + 1.5)
	global_transform = Transform3D(Basis(), pos).looking_at(target, fwd if pitch > deg_to_rad(80.0) else up)
