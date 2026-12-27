class_name WorldEditor
extends Node3D
## Edit mode for the planet. Press Tab to turn it on or off.
## Hold the LEFT mouse button to use the tool where the mouse points.
## The camera still moves with WASD, right-drag and the mouse wheel.
##
##   1 Raise   2 Lower   3 Flatten   4 Smooth
##   5 Paint biome (C = next biome)
##   6 Plant trees/bushes/rocks (by biome)   7 Remove props
##   8 River: click on a slope, it flows downhill to the sea
##   [ and ] brush size     - and = strength
##   Ctrl+S save (in main.gd)

const TOOLS := ["Raise", "Lower", "Flatten", "Smooth", "Paint biome", "Plant", "Remove props", "River"]
const PAINTABLE := [Planet.Biome.GRASS, Planet.Biome.FOREST, Planet.Biome.COLD_FOREST,
		Planet.Biome.JUNGLE, Planet.Biome.DESERT, Planet.Biome.ROCK, Planet.Biome.ICE,
		Planet.Biome.CACTUS, Planet.Biome.FUNGI, Planet.Biome.MEADOW,
		Planet.Biome.VOLCANO, Planet.Biome.PLAINS]

var active := false
var tool := 0
var brush_m := 25.0
var strength_m := 2.0
var biome_idx := 0
var _main: Node
var _ring: MeshInstance3D
var _next_stroke := 0
var _hit := Vector3.ZERO
var _has_hit := false


func setup(main: Node) -> void:
	_main = main
	brush_m = Tuning.num("editor", "brush_size_m", 25.0)
	strength_m = Tuning.num("editor", "strength_m", 2.0)
	_ring = MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = 1.0
	disc.bottom_radius = 1.0
	disc.height = 0.3
	disc.radial_segments = 32
	_ring.mesh = disc
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.85, 0.2, 0.3)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.no_depth_test = true
	_ring.material_override = mat
	_ring.visible = false
	add_child(_ring)


func help_lines() -> PackedStringArray:
	var l := PackedStringArray()
	var t := "EDIT MODE   tool: %d %s" % [tool + 1, TOOLS[tool]]
	if tool == 4:
		t += " (%s, C = next)" % Planet.BIOME_NAMES[PAINTABLE[biome_idx]]
	l.append(t)
	l.append("Brush %.0f m ([ ])   strength %.1f m (- =)   hold LEFT mouse to use" % [brush_m, strength_m])
	l.append("1 Raise 2 Lower 3 Flatten 4 Smooth 5 Paint 6 Plant 7 Remove 8 River   Tab = leave")
	return l


func _unhandled_input(event: InputEvent) -> void:
	var planet: Planet = _main.planet
	if _main.get("in_body"):
		return   # no editing while you are inside the test body
	if event is InputEventKey and event.pressed and not event.echo:
		if event.physical_keycode == KEY_TAB:
			active = not active
			_ring.visible = active
			_main._update_hud()
			get_viewport().set_input_as_handled()
			return
		if not active:
			return
		var k: int = event.physical_keycode
		if k >= KEY_1 and k <= KEY_8:
			tool = k - KEY_1
		elif k == KEY_C:
			biome_idx = (biome_idx + 1) % PAINTABLE.size()
		elif k == KEY_BRACKETLEFT:
			brush_m = maxf(3.0, brush_m / 1.25)
		elif k == KEY_BRACKETRIGHT:
			brush_m = minf(400.0, brush_m * 1.25)
		elif k == KEY_MINUS:
			strength_m = maxf(0.2, strength_m / 1.5)
		elif k == KEY_EQUAL:
			strength_m = minf(50.0, strength_m * 1.5)
		else:
			return
		_main._update_hud()
		get_viewport().set_input_as_handled()
	elif active and event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		# Left mouse belongs to the editor in edit mode (not camera dragging).
		get_viewport().set_input_as_handled()
		if event.pressed and tool == 7 and _has_hit and not planet.building:
			_main.show_note("River added." if planet.add_river(_hit) else "No river: could not find a way downhill from there.")
	elif active and event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
		get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	if not active:
		return
	var planet: Planet = _main.planet
	if planet.building:
		return
	_update_hit()
	if _has_hit and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and tool != 7:
		if Time.get_ticks_msec() >= _next_stroke:
			_next_stroke = Time.get_ticks_msec() + 120
			_apply(planet)


func _update_hit() -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	var mouse := get_viewport().get_mouse_position()
	var from := cam.project_ray_origin(mouse)
	var to := from + cam.project_ray_normal(mouse) * Planet.radius * 4.0
	# The ground is only solid near agents, so ask the planet's own heights.
	var hit: Vector3 = _main.planet.ray_ground(from, to)
	_has_hit = hit != Vector3.INF
	if _has_hit:
		_hit = hit
		var up := _hit.normalized()
		var side := up.cross(Vector3.UP if absf(up.y) < 0.9 else Vector3.RIGHT).normalized()
		_ring.global_transform = Transform3D(Basis(side, up, side.cross(up)).scaled(Vector3(brush_m, 1.0, brush_m)), _hit)
	_ring.visible = _has_hit


func _apply(planet: Planet) -> void:
	match tool:
		0:
			planet.edit_height(_hit, brush_m, strength_m * 0.5, "raise")
		1:
			planet.edit_height(_hit, brush_m, strength_m * 0.5, "lower")
		2:
			planet.edit_height(_hit, brush_m, 0.0, "flatten")
		3:
			planet.edit_height(_hit, brush_m, 0.0, "smooth")
		4:
			planet.paint_biome(_hit, brush_m, PAINTABLE[biome_idx])
		5:
			planet.edit_props(_hit, brush_m, true)
		6:
			planet.edit_props(_hit, brush_m, false)
	_main._update_hud()
