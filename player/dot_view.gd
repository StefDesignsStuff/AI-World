class_name DotView
extends Node3D
## Shows what a pair of lidar eyes sees: every dot as a tiny point where it landed, in
## the colour it saw (dark colours are brightened a bit, or you'd stare at black on black).
## Old dots stay for a while, so looking around slowly paints the world.
## Modes: off, dots in the world, only dots (the world goes dark).

enum { OFF, IN_WORLD, ONLY_DOTS }

const DOT_RENDER_LAYER := 1 << 9
const SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, fog_disabled;
uniform float near_px = 9.0;
void vertex() {
	// Tiny, but closer dots are a little bigger.
	POINT_SIZE = clamp(near_px / max(length((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz), 0.1), 1.6, 5.0);
}
void fragment() { ALBEDO = pow(COLOR.rgb, vec3(2.2)); }
"""

var eyes: LidarEyes              ## whose dots to show
var _senses: AgentSenses         ## keeps them alive
var mode := OFF
var n_dots := 1000
var sight := 15.0
var stay_s := 15.0

var _looks: Array = []           ## [MeshInstance3D, age]
var _wait := 0.0
var _material := ShaderMaterial.new()
var _dark := Environment.new()
var _camera: Camera3D            ## the camera that was made dark, and what it showed before
var _camera_mask := 0
var _camera_env: Environment


func _ready() -> void:
	process_priority = 100   # after the player camera, which sets its own mask every frame
	_material.shader = Shader.new()
	_material.shader.code = SHADER
	_dark.background_mode = Environment.BG_COLOR
	_dark.background_color = Color.BLACK
	n_dots = Tuning.integer("senses", "dot_view_dots", n_dots)
	stay_s = Tuning.num("senses", "dot_view_stay_s", stay_s)
	sight = Tuning.num("senses", "sight_m", sight)


func _exit_tree() -> void:
	_lights_on()


func next_mode() -> String:
	mode = (mode + 1) % 3
	if mode == OFF:
		clear()
	return ["Dot view off", "Dot view: the AI's lidar dots in the world", "Dot view: only the dots"][mode]


func show_eyes_of(senses: AgentSenses) -> void:
	_senses = senses
	eyes = senses.eyes


func clear() -> void:
	for l in _looks:
		l[0].queue_free()
	_looks.clear()


func _process(delta: float) -> void:
	for l in _looks:
		l[1] += delta
	while not _looks.is_empty() and _looks[0][1] > stay_s:
		_looks.pop_front()[0].queue_free()
	var cam := get_viewport().get_camera_3d()
	if mode != ONLY_DOTS or cam != _camera:
		_lights_on()
	if mode == ONLY_DOTS and cam and _camera == null:
		_camera = cam
		_camera_mask = cam.cull_mask
		_camera_env = cam.environment
		cam.environment = _dark
	if _camera:
		_camera.cull_mask = DOT_RENDER_LAYER


func _physics_process(delta: float) -> void:
	_wait -= delta
	if mode == OFF or eyes == null or _wait > 0.0:
		return
	if not is_instance_valid(_senses.body):
		eyes = null
		return
	_wait = 0.5   # as often as a brain looks
	eyes.look(n_dots, sight)
	show_look()


## Your own keys for the focus: more = borrow more dots and pack them tighter.
func focus_more(more: bool) -> void:
	var step := 0.25 if more else -0.25
	eyes.borrowed = clampf(eyes.borrowed + step, 0.0, 1.0)
	eyes.focus_size = 1.0 - eyes.borrowed


## Adds the last look of these eyes to the picture.
func show_look() -> void:
	var at := eyes.last_eye.origin
	var v := PackedVector3Array()
	var c := PackedColorArray()
	for i in eyes.dots.size() / LidarEyes.DOT_DIM:
		var p := eyes.point(i)
		if p != Vector3.INF:
			v.append(p - at)
			var col := eyes.color(i)
			var strongest := maxf(maxf(col.r, col.g), maxf(col.b, 0.05))
			c.append(col * maxf(1.0, 0.75 / strongest))
	if v.is_empty():
		return
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_COLOR] = c
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, a)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = _material
	mi.layers = DOT_RENDER_LAYER
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	add_child(mi)
	mi.global_position = at
	_looks.append([mi, 0.0])


func _lights_on() -> void:
	if is_instance_valid(_camera):
		_camera.cull_mask = _camera_mask
		_camera.environment = _camera_env
	_camera = null
