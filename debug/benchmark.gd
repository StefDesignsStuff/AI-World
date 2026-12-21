class_name Benchmark
extends Node
## Press F9 in game. Measures what this PC can handle, then shows the results
## on screen, copies them to the clipboard and saves them to
## user://benchmark.txt (on Linux: ~/.local/share/godot/app_userdata/AI World/).
##
## Part 1, physics: drops more and more boulders at once and measures FPS and
##   how long each physics step takes while they tumble.
## Part 2, planet size: builds bigger planets (4x and 16x more triangles) and
##   measures build time and FPS from orbit and from the ground.

signal finished(report: String)

var running := false
var report := ""
var _main: Node
var _label: Label
var _layer: CanvasLayer
var _bodies: Array[RigidBody3D] = []


func run(main: Node) -> void:
	running = true
	_main = main
	_layer = CanvasLayer.new()
	_layer.layer = 10
	add_child(_layer)
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0, 0.6)
	bg.position = Vector2(8, 200)
	bg.size = Vector2(760, 560)
	_layer.add_child(bg)
	_label = Label.new()
	_label.position = Vector2(20, 210)
	_layer.add_child(_label)

	var vsync := DisplayServer.window_get_vsync_mode()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0

	var lines := PackedStringArray()
	lines.append("AI World benchmark  (Godot %s)" % Engine.get_version_info().string)
	lines.append("CPU: %s (%d threads)   GPU: %s" % [OS.get_processor_name(), OS.get_processor_count(),
			RenderingServer.get_video_adapter_name()])
	lines.append("RAM: %.0f GB   OS: %s   Window: %s" % [OS.get_memory_info().get("physical", 0) / 1.0e9,
			OS.get_distribution_name() if OS.get_distribution_name() != "" else OS.get_name(),
			str(get_viewport().get_visible_rect().size)])
	lines.append("")
	lines.append("PHYSICS (boulders tumbling at the same time)")
	lines.append("  boulders |   FPS | physics ms avg | physics ms worst")
	_show(lines, "starting...")

	var planet: Planet = _main.planet
	var spot := _find_flat_land(planet)
	var counts: Array = Tuning.get_list("benchmark", "boulder_counts", [100, 250, 500, 1000, 2000, 4000])
	for n in counts:
		_clear_bodies()
		await get_tree().physics_frame
		_main.camera.look_at_dir(spot, 40.0 + sqrt(float(n)) * 4.0)
		_show(lines, "dropping %d boulders..." % n)
		var spread := 6.0 + sqrt(float(n)) * 2.2
		var up := spot.normalized()
		var side := up.cross(Vector3.UP if absf(up.y) < 0.9 else Vector3.RIGHT).normalized()
		var fwd := side.cross(up)
		for i in n:
			var a := randf() * TAU
			var d := sqrt(randf()) * spread
			var p := spot * Planet.radius + (side * cos(a) + fwd * sin(a)) * d
			_bodies.append(_main.drop_boulder(p, randf_range(4.0, 30.0), false))
		await _wait(1.5)
		var m := await _measure(3.0)
		lines.append("  %8d | %5.0f | %14.2f | %16.2f" % [n, m.fps, m.phys_avg, m.phys_max])
		_show(lines, "")
		if m.fps < 20.0:
			lines.append("  (stopped: below 20 FPS)")
			break
	_clear_bodies()

	lines.append("")
	lines.append("PLANET SIZE (build time and FPS, orbit view / ground view)")
	lines.append("  radius  | triangles | props   | build s | FPS orbit | FPS ground")
	var sizes: Array = Tuning.get_list("benchmark", "planet_sizes", [[1200, 7], [2400, 8], [4800, 9]])
	for cfg in sizes:
		var r := float(cfg[0])
		var sub := int(cfg[1])
		_show(lines, "building a %.0f m planet (%d triangles)... this can take a while" % [r, 20 * int(pow(4, sub))])
		await _wait(0.2)
		planet.generate(planet.seed_used, r, sub)
		await _wait(1.0)
		_main.camera.look_at_dir(Vector3(0.3, 0.5, 0.8), r * 2.2)
		await _wait(1.0)
		var orbit := await _measure(2.0)
		var g := _find_flat_land(planet)
		_main.camera.look_at_dir(g, 25.0)
		await _wait(1.0)
		var ground := await _measure(2.0)
		lines.append("  %6.0f  | %9d | %7d | %7.1f | %9.0f | %10.0f" % [r, 20 * int(pow(4, sub)),
				planet.prop_count, planet.generation_ms / 1000.0, orbit.fps, ground.fps])
		_show(lines, "")

	# Put the normal planet back.
	_show(lines, "restoring your planet...")
	await _wait(0.2)
	_main.regenerate(planet.seed_used)
	DisplayServer.window_set_vsync_mode(vsync)

	lines.append("")
	lines.append("Copied to clipboard and saved to user://benchmark.txt. Press F9 again to close.")
	report = "\n".join(lines)
	_show(lines, "")
	DisplayServer.clipboard_set(report)
	var f := FileAccess.open("user://benchmark.txt", FileAccess.WRITE)
	if f:
		f.store_string(report)
		f.close()
	print(report)
	print("Saved to ", ProjectSettings.globalize_path("user://benchmark.txt"))
	running = false
	finished.emit(report)


func _unhandled_input(event: InputEvent) -> void:
	if not running and event is InputEventKey and event.pressed and event.physical_keycode == KEY_F9:
		get_viewport().set_input_as_handled()
		queue_free()


func _show(lines: PackedStringArray, status: String) -> void:
	_label.text = "\n".join(lines) + ("\n\n> " + status if status != "" else "")


func _wait(seconds: float) -> void:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < end:
		await get_tree().process_frame


func _measure(seconds: float) -> Dictionary:
	var t0 := Time.get_ticks_usec()
	var frames := 0
	var phys_sum := 0.0
	var phys_max := 0.0
	while Time.get_ticks_usec() - t0 < int(seconds * 1.0e6):
		await get_tree().process_frame
		frames += 1
		var ph := Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
		phys_sum += ph
		phys_max = maxf(phys_max, ph)
	var dt := (Time.get_ticks_usec() - t0) / 1.0e6
	return {"fps": frames / dt, "phys_avg": phys_sum / maxf(frames, 1), "phys_max": phys_max}


func _clear_bodies() -> void:
	for b in _bodies:
		if is_instance_valid(b):
			b.queue_free()
	_bodies.clear()


## A direction from the centre that points at flat, dry land.
func _find_flat_land(planet: Planet) -> Vector3:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for i in 5000:
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.5, 0.5), rng.randf_range(-1, 1)).normalized()
		var h := planet.surface_point(d, false).length() - Planet.radius
		if h > 2.0 and h < 12.0:
			return d
	return Vector3.UP
