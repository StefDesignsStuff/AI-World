class_name Benchmark
extends Node
## Press F4 in game to start, Esc to cancel, F4 again to close the results.
## (Not F9: that is the Godot editor's own Suspend shortcut. It also works from
## inside the running game, so F9 used to start the benchmark AND freeze physics.)
## Measures what this PC can handle. Results show on screen (with live
## progress), print to the Godot Output panel line by line, are copied to the
## clipboard and saved to user://benchmark.txt
## (on Linux: ~/.local/share/godot/app_userdata/AI World/).
##
## Part 1, physics: drops more and more boulders at once. They are kept awake
##   (no sleeping), so this is the worst case: everything moving at once.
## Part 2, your planet: FPS from orbit, on open land and in the rainforest, in clear
##   weather and in a storm. Nothing is rebuilt for this.
## Part 3 (off): builds other planet sizes ([benchmark] planet_sizes in tuning.cfg).

signal finished(report: String)

var running := false
var report := ""
var _cancel := false
var _main: Node
var _label: Label
var _status := ""
var _stage_start := 0
var _bodies: Array[RigidBody3D] = []
var _lines := PackedStringArray()

# Physics sampling: a stopwatch from the start of a frame's first physics step to
# the end of its last one. Not Performance.TIME_PHYSICS_PROCESS: that is the
# WORST step of the last second, so one hiccup looked like the average.
var _sampling := false
var _frame_start := 0
var _frame_steps := 0
var _phys_samples := 0
var _phys_sum := 0.0
var _phys_max := 0.0


func cancel() -> void:
	_cancel = true


func run(main: Node) -> void:
	running = true
	_main = main
	var layer := CanvasLayer.new()
	layer.layer = 10
	add_child(layer)
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0, 0.65)
	bg.position = Vector2(8, 200)
	bg.size = Vector2(800, 600)
	layer.add_child(bg)
	_label = Label.new()
	_label.position = Vector2(20, 210)
	layer.add_child(_label)

	var vsync := DisplayServer.window_get_vsync_mode()
	var max_steps := Engine.max_physics_steps_per_frame
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	# Avoid the "physics spiral": never run more than 2 physics steps per frame.
	# Always 60 steps a second, also if the physics is set to pick its own rate,
	# so today's numbers can be compared with older ones.
	var step_rate: Dictionary = SandboxPhysics.tuning().get("step_rate", {})
	var own_rate: bool = step_rate.get("enabled", false)
	step_rate["enabled"] = false
	await get_tree().physics_frame
	await get_tree().physics_frame
	Engine.max_physics_steps_per_frame = 2

	_add("AI World benchmark  (Godot %s)" % Engine.get_version_info().string)
	_add("CPU: %s (%d threads)   GPU: %s" % [OS.get_processor_name(), OS.get_processor_count(),
			RenderingServer.get_video_adapter_name()])
	_add("RAM: %.0f GB   OS: %s   Window: %s" % [OS.get_memory_info().get("physical", 0) / 1.0e9,
			OS.get_distribution_name() if OS.get_distribution_name() != "" else OS.get_name(),
			str(get_viewport().get_visible_rect().size)])
	_add("")
	_add("PHYSICS (all boulders awake and tumbling, physics runs 60 times per second)")
	_add("  boulders | awake | FPS | physics steps/s | step ms avg | step ms worst")

	var planet: Planet = _main.planet
	# The body, its starter items and the bendy plants near it go away, so the
	# physics rows measure boulders only. A fresh set is made when the planet is
	# put back.
	_main._clear_boulders()
	var spot := _find_flat_land(planet)
	var counts: Array = Tuning.get_list("benchmark", "boulder_counts", [100, 250, 500, 1000, 2000, 4000])
	for n in counts:
		if _cancel:
			break
		_clear_bodies()
		await get_tree().physics_frame
		_main.camera.look_at_dir(spot, 40.0 + sqrt(float(n)) * 4.0)
		_set_status("dropping %d boulders" % n)
		var spread := 6.0 + sqrt(float(n)) * 2.2
		var up := spot.normalized()
		var side := up.cross(Vector3.UP if absf(up.y) < 0.9 else Vector3.RIGHT).normalized()
		var fwd := side.cross(up)
		for i in n:
			var a := randf() * TAU
			var d := sqrt(randf()) * spread
			var p := spot * Planet.radius + (side * cos(a) + fwd * sin(a)) * d
			var b: RigidBody3D = _main.drop_boulder(p, randf_range(4.0, 30.0), false)
			b.can_sleep = false
			_bodies.append(b)
		_set_status("%d boulders falling, measuring" % n)
		await _wait(1.0)
		var m := await _measure(3.0)
		var awake := 0
		for b in _bodies:
			if is_instance_valid(b) and not b.sleeping:
				awake += 1
		_add("  %8d | %5d | %3.0f | %15.0f | %11.2f | %13.2f" % [n, awake, m.fps, m.steps, m.phys_avg, m.phys_max])
		if m.phys_avg > 16.6:
			_add("  (stopped: one physics step takes longer than 1/60 s, physics can't keep up)")
			break
		if m.fps < 20.0:
			_add("  (stopped: below 20 FPS)")
			break
	_clear_bodies()

	if not _cancel:
		await _measure_views(planet, spot)

	var sizes: Array = Tuning.get_list("benchmark", "planet_sizes", [])
	# Keep the current world (including unsaved edits) to put it back afterwards.
	const BACKUP := "user://benchmark_backup.world"
	var was_dirty := planet.dirty
	var was_file := planet.from_file
	var rebuilt := false
	if not _cancel and not sizes.is_empty():
		planet.save_world(BACKUP)
		rebuilt = true
		_add("")
		_add("OTHER PLANET SIZES (build time and FPS, orbit view / ground view)")
		_add("  radius  | km around | triangles | props   | build s | FPS orbit | FPS ground")
	for cfg in sizes:
		if _cancel:
			break
		var r := float(cfg[0])
		var sub := int(cfg[1])
		_set_status("building a %.0f m planet (%d triangles)" % [r, 20 * int(pow(4, sub))])
		await planet.generate(planet.seed_used, r, sub)
		if _cancel:
			break
		_main.camera.look_at_dir(Vector3(0.3, 0.5, 0.8), r * 2.2)
		_set_status("measuring FPS from orbit")
		await _wait(1.0)
		var orbit := await _measure(2.0)
		var g := _find_flat_land(planet)
		_main.camera.look_at_dir(g, 25.0)
		_set_status("measuring FPS on the ground")
		await _wait(1.0)
		var ground := await _measure(2.0)
		_add("  %6.0f  | %9.1f | %9d | %7d | %7.1f | %9.0f | %10.0f" % [r, TAU * r / 1000.0,
				20 * int(pow(4, sub)), planet.prop_count, planet.generation_ms / 1000.0, orbit.fps, ground.fps])

	if _cancel:
		_add("")
		_add("(cancelled)")
	if rebuilt:
		# Put the normal planet back.
		_set_status("putting your planet back")
		if not await planet.load_world(BACKUP):
			await planet.generate(planet.seed_used)
		planet.dirty = was_dirty
		planet.from_file = was_file
	_main._after_planet_built()
	step_rate["enabled"] = own_rate
	DisplayServer.window_set_vsync_mode(vsync)
	Engine.max_physics_steps_per_frame = max_steps

	report = "\n".join(_lines)
	DisplayServer.clipboard_set(report)
	var f := FileAccess.open("user://benchmark.txt", FileAccess.WRITE)
	if f:
		f.store_string(report)
		f.close()
	print("Benchmark saved to ", ProjectSettings.globalize_path("user://benchmark.txt"))
	_add("")
	_add("Copied to clipboard and saved to user://benchmark.txt. Press F4 to close.")
	_set_status("")
	running = false
	finished.emit(report)


## FPS of the planet you play on, with the weather held still for each row.
func _measure_views(planet: Planet, open_land: Vector3) -> void:
	_add("")
	_add("YOUR PLANET (%.0f km around, %d triangles from afar, built in %.1f s)" % [
			TAU * Planet.radius / 1000.0, planet._faces.size() / 3, planet.generation_ms / 1000.0])
	_add("  weather | FPS orbit | FPS open land | FPS rainforest")
	var forest := _find_rainforest(planet)
	var views := [[Vector3(0.3, 0.5, 0.8), Planet.radius * 2.2, "from orbit"],
			[open_land, 25.0, "on open land"], [forest, 25.0, "in the rainforest"]]
	var weather: Weather = _main.weather
	var was: int = weather._tried
	for sort: String in ["clear", "storm"]:
		var row := "  %7s" % sort
		var gaps := [9, 13, 14]
		for i in views.size():
			if _cancel:
				break
			weather.try_weather(Weather.TRY.find(sort))
			_set_status("measuring FPS %s, %s" % [views[i][2], sort])
			_main.camera.look_at_dir(views[i][0], views[i][1])
			await _wait(4.0)   # the ground and plants there still have to load
			var m := await _measure(3.0)
			row += " | %*d" % [gaps[i], roundi(m.fps)]
		if not _cancel:
			_add(row)
	weather.try_weather(was)


## Adds a result line: on screen and in the Output panel right away.
func _add(line: String) -> void:
	_lines.append(line)
	print(line)
	_refresh()


func _set_status(s: String) -> void:
	_status = s
	_stage_start = Time.get_ticks_msec()
	_refresh()


func _process(_delta: float) -> void:
	if running:
		_refresh()


func _refresh() -> void:
	if _label == null:
		return
	var t := "\n".join(_lines)
	if running and _status != "":
		var planet: Planet = _main.planet
		var extra := ("   " + planet.progress_text) if planet.building else ""
		t += "\n\n> %s  (%.0f s)%s\n> FPS now: %d   |   Esc = cancel" % [_status,
				(Time.get_ticks_msec() - _stage_start) / 1000.0, extra, Engine.get_frames_per_second()]
	_label.text = t


func _wait(seconds: float) -> void:
	var end := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < end and not _cancel:
		await get_tree().process_frame
		if _frozen():
			await _until_unfrozen()
			end = Time.get_ticks_msec() + int(seconds * 1000.0)


func _ready() -> void:
	get_tree().physics_frame.connect(_on_physics_step_start)
	get_tree().process_frame.connect(_on_physics_steps_done)


func _on_physics_step_start() -> void:
	if _frame_steps == 0:
		_frame_start = Time.get_ticks_usec()
	_frame_steps += 1


func _on_physics_steps_done() -> void:
	if _frame_steps > 0 and _sampling:
		var ms := (Time.get_ticks_usec() - _frame_start) / 1000.0
		_phys_samples += _frame_steps
		_phys_sum += ms
		_phys_max = maxf(_phys_max, ms / _frame_steps)
	_frame_steps = 0


## True while the Godot editor's Suspend button (F9) holds the game still.
## Frames are still drawn then, but no physics runs, so numbers would be nonsense.
func _frozen() -> bool:
	return not can_process()


func _until_unfrozen() -> void:
	var before := _status
	_set_status("the game is FROZEN by Godot's Suspend button. Press F9 to unfreeze, then this goes on")
	while _frozen():
		await get_tree().process_frame
	_set_status(before)


## Averages over `seconds`. Starts over if the game gets frozen halfway.
func _measure(seconds: float) -> Dictionary:
	while true:
		var m := await _measure_once(seconds)
		if not m.is_empty():
			return m
		await _wait(1.0)  # waits until unfrozen, then lets things move again
	return {}


## Empty if the game was frozen while measuring.
func _measure_once(seconds: float) -> Dictionary:
	_phys_samples = 0
	_phys_sum = 0.0
	_phys_max = 0.0
	_sampling = true
	var t0 := Time.get_ticks_usec()
	var frames := 0
	while Time.get_ticks_usec() - t0 < int(seconds * 1.0e6) and not _cancel:
		await get_tree().process_frame
		if _frozen():
			_sampling = false
			return {}
		frames += 1
	_sampling = false
	var dt := (Time.get_ticks_usec() - t0) / 1.0e6
	return {"fps": frames / dt, "steps": _phys_samples / dt,
			"phys_avg": _phys_sum / maxf(_phys_samples, 1), "phys_max": _phys_max}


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


## A direction from the centre that points at the middle of some rainforest.
func _find_rainforest(planet: Planet) -> Vector3:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for i in 5000:
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized()
		var side := d.cross(Vector3.UP).normalized() * (200.0 / Planet.radius)
		var all := true
		for at: Vector3 in [d, d + side, d - side]:
			all = all and planet._face_biome[planet.macro_face_at(at)] == Planet.Biome.JUNGLE
		if all:
			return d
	return _find_flat_land(planet)
