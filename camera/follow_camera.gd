class_name FollowCamera
extends Camera3D
## Hangs behind a body and goes where it goes. Mouse wheel zooms, dragging turns around it.

var target: AgentBody
var planet: Planet
var _distance := 4.5
var _side := 0.5          ## radians around the body, 0 = right behind it
var _high := 0.45         ## radians above it
var _behind := Vector3.ZERO    ## where "behind" is; follows the body slowly, newborns spin a lot


func _ready() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	near = 0.1
	far = 40000.0
	set_process_unhandled_input(false)


func follow(b: AgentBody) -> void:
	target = b
	_behind = -b.heading
	set_process_unhandled_input(true)
	_process(0.0)
	reset_physics_interpolation()
	make_current()


func let_go() -> void:
	target = null
	set_process_unhandled_input(false)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_distance = maxf(1.2, _distance / 1.15)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_distance = minf(60.0, _distance * 1.15)
	elif event is InputEventMouseMotion and event.button_mask & (MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_RIGHT):
		_side -= event.relative.x * 0.006
		_high = clampf(_high + event.relative.y * 0.005, -0.1, 1.5)


func _process(delta: float) -> void:
	if not is_instance_valid(target):
		return
	var at := target.get_global_transform_interpolated().origin if target.is_inside_tree() else target.global_position
	var up := Planet.up_at(at)
	_behind = _behind.lerp(-target.heading, 1.0 - exp(-0.7 * delta))
	_behind -= up * _behind.dot(up)
	if _behind.length() < 0.05:
		_behind = up.cross(target.heading)
	_behind = _behind.normalized()
	var look := at + up * target.height * 0.55
	var out := _behind.rotated(up, _side)
	var pos := look + (out * cos(_high) + up * sin(_high)) * _distance
	if planet:
		var ground := planet.surface_point(pos.normalized(), false).length() + 0.3
		if pos.length() < ground:
			pos = pos.normalized() * ground
	global_transform = Transform3D(Basis(), pos).looking_at(look, up)
