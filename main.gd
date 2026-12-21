extends Node3D
## The planet. Loads the saved world (res://world/planet.world) or, if there is
## none yet, generates one from the seed. Builds the camera and the HUD.
##
##   Tab .. edit mode (sculpt, paint biomes, plant, rivers - see world_editor.gd)
##   Ctrl+S save the world (this is THE planet the agents will live on)
##   R .... new random planet (not saved until you press Ctrl+S)
##   B .... drop a test boulder where you look (checks gravity + ground)
##   H .... hide / show the HUD
##   F9 ... run the PC benchmark (physics objects + bigger planets)

var planet: Planet
var camera: OverviewCamera
var hud: Label
var boulders: Array[RigidBody3D] = []
var _boulder_mesh: ArrayMesh
var _boulder_shape: Shape3D
var _boulder_material: StandardMaterial3D
var _boulder_physics: PhysicsMaterial
var benchmark: Benchmark
var editor: WorldEditor
var _note := ""        # short message shown in the HUD (e.g. "Saved")
var _note_until := 0


func _ready() -> void:
	_build_environment()
	planet = Planet.new()
	planet.name = "Planet"
	add_child(planet)
	camera = OverviewCamera.new()
	camera.name = "OverviewCamera"
	camera.planet = planet
	add_child(camera)
	camera.make_current()
	_build_hud()
	editor = WorldEditor.new()
	editor.name = "WorldEditor"
	add_child(editor)
	editor.setup(self)
	hud.text = "Loading planet..."
	# Let one frame draw so the window isn't frozen black while generating.
	await get_tree().process_frame
	await get_tree().process_frame
	await load_or_generate()


## Loads the saved world if there is one (and tuning.cfg allows it),
## otherwise generates from the seed in tuning.cfg.
func load_or_generate(path := Planet.WORLD_PATH) -> void:
	_clear_boulders()
	var ok := false
	if Tuning.integer("world", "use_saved_world", 1) == 1:
		ok = await planet.load_world(path)
	if not ok:
		await planet.generate(Tuning.integer("world", "seed", 20261221))
	_after_planet_built()


func regenerate(p_seed: int) -> void:
	_clear_boulders()
	await planet.generate(p_seed)
	_after_planet_built()


func _clear_boulders() -> void:
	for b in boulders:
		if is_instance_valid(b):
			b.queue_free()
	boulders.clear()


func _after_planet_built() -> void:
	var p_seed := planet.seed_used
	camera.look_at_dir(Vector3(0.3, 0.5, 0.8), Planet.radius * 2.2)
	_boulder_mesh = PlanetProps.boulder(p_seed + 7)
	_boulder_shape = _boulder_mesh.create_convex_shape(true, false)
	_boulder_material = StandardMaterial3D.new()
	_boulder_material.vertex_color_use_as_albedo = true
	_boulder_material.vertex_color_is_srgb = true
	_boulder_material.roughness = 0.95
	_boulder_physics = PhysicsMaterial.new()
	_boulder_physics.friction = Tuning.num("debug", "boulder_friction", 0.9)
	_boulder_physics.rough = true
	_boulder_physics.bounce = 0.05
	_update_hud()


func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.02, 0.03, 0.07)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.62, 0.75)
	env.ambient_light_energy = 0.4
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.light_energy = 1.1
	sun.light_color = Color(1.0, 0.96, 0.88)
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 400.0
	sun.transform = Transform3D(Basis(), Vector3.ZERO).looking_at(Vector3(-0.5, -0.35, -0.8), Vector3.UP)
	add_child(sun)


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	hud = Label.new()
	hud.position = Vector2(12, 10)
	hud.add_theme_color_override("font_color", Color(1, 1, 1))
	hud.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	hud.add_theme_constant_override("shadow_offset_x", 1)
	hud.add_theme_constant_override("shadow_offset_y", 1)
	layer.add_child(hud)


func show_note(text: String, seconds := 3.0) -> void:
	_note = text
	_note_until = Time.get_ticks_msec() + int(seconds * 1000.0)
	_update_hud()


func _update_hud() -> void:
	var lines := PackedStringArray()
	var source := "saved world file" if planet.from_file else "freshly generated, NOT saved (Ctrl+S)"
	if planet.from_file and planet.dirty:
		source = "saved world + unsaved edits (Ctrl+S)"
	lines.append("AI World planet   [%s]" % source)
	lines.append("Seed %d   radius %.0f m   (%.1f km around)   built in %.1f s   %d props" % [
			planet.seed_used, Planet.radius, TAU * Planet.radius / 1000.0,
			planet.generation_ms / 1000.0, planet.prop_count])
	var water := planet.biome_share[Planet.Biome.OCEAN] + planet.biome_share[Planet.Biome.FRESH_WATER]
	var land := 1.0 - water
	lines.append("Water %.0f%% (ocean %.0f%%, lakes + rivers %.0f%%, of which rivers %.1f%%)   Land %.0f%%" % [
			water * 100.0, planet.biome_share[Planet.Biome.OCEAN] * 100.0,
			planet.biome_share[Planet.Biome.FRESH_WATER] * 100.0, planet.river_share * 100.0, land * 100.0])
	var sh := planet.biome_share
	var mtn := sh[Planet.Biome.COLD_FOREST] + sh[Planet.Biome.ROCK]
	lines.append("Land: mountains %.0f%% (rock %.0f%% of them)  forest %.0f%%  grass %.0f%%  jungle %.0f%%  desert %.0f%%  poles %.0f%%" % [
			mtn / land * 100.0, sh[Planet.Biome.ROCK] / maxf(mtn, 0.001) * 100.0,
			sh[Planet.Biome.FOREST] / land * 100.0, sh[Planet.Biome.GRASS] / land * 100.0,
			sh[Planet.Biome.JUNGLE] / land * 100.0, sh[Planet.Biome.DESERT] / land * 100.0,
			sh[Planet.Biome.ICE] / land * 100.0])
	lines.append("")
	lines.append("Wheel zoom | Left drag move | Right drag turn+tilt | WASD move (Shift fast) | Q/E turn")
	lines.append("Tab edit mode | Ctrl+S save world | R new random planet | B boulder | H hide | F9 benchmark")
	if editor and editor.active:
		lines.append("")
		lines.append_array(editor.help_lines())
	if _note != "" and Time.get_ticks_msec() < _note_until:
		lines.append("")
		lines.append(">> " + _note)
	hud.text = "\n".join(lines)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			KEY_R:
				if not planet.building and not _benchmark_busy() and not event.ctrl_pressed:
					await regenerate(randi())
					show_note("New random planet. Press Ctrl+S to keep it (replaces the saved one).", 6.0)
			KEY_S:
				if event.ctrl_pressed and not planet.building:
					var err := planet.save_world()
					show_note("Saved to %s" % Planet.WORLD_PATH if err == OK else "Could not save (error %d)" % err, 4.0)
			KEY_B:
				drop_boulder()
			KEY_H:
				hud.visible = not hud.visible
			KEY_F9:
				# One key: start the benchmark, or close its results when it's done.
				if _benchmark_busy() or planet.building:
					return
				if is_instance_valid(benchmark):
					benchmark.queue_free()
					benchmark = null
				else:
					benchmark = Benchmark.new()
					add_child(benchmark)
					benchmark.run(self)
			KEY_ESCAPE:
				if _benchmark_busy():
					benchmark.cancel()


func _benchmark_busy() -> bool:
	return is_instance_valid(benchmark) and benchmark.running


func _process(_delta: float) -> void:
	# Live progress while a planet is being built.
	if planet and planet.building:
		hud.visible = true
		hud.text = "Building planet (seed %d)\n%s" % [planet.seed_used, planet.progress_text]
	elif _note != "" and Time.get_ticks_msec() >= _note_until:
		_note = ""
		_update_hud()


## Drops a lumpy boulder 25 m above the ground point the camera looks at.
## Its collision is the real lumpy shape (not a ball), so it tumbles and stops.
func drop_boulder(at_dir := Vector3.ZERO, height := 25.0, keep := true) -> RigidBody3D:
	var dir := at_dir if at_dir != Vector3.ZERO else camera.focus_point()
	var ground := planet.surface_point(dir)
	var r := randf_range(0.8, 1.6)
	var body := RigidBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = _boulder_shape
	cs.scale = Vector3.ONE * r
	body.add_child(cs)
	var mi := MeshInstance3D.new()
	mi.mesh = _boulder_mesh
	mi.material_override = _boulder_material
	mi.scale = Vector3.ONE * r
	body.add_child(mi)
	body.mass = 2600.0 * 4.0 / 3.0 * PI * 0.72 * r * r * r  # stone density x volume
	body.physics_material_override = _boulder_physics
	body.angular_damp = Tuning.num("debug", "boulder_angular_damp", 0.8)
	body.collision_layer = Planet.OBJECT_LAYER
	body.collision_mask = Planet.TERRAIN_LAYER | Planet.OBJECT_LAYER
	add_child(body)
	body.global_position = ground + Planet.up_at(ground) * height
	body.global_basis = Basis.from_euler(Vector3(randf() * TAU, randf() * TAU, randf() * TAU))
	if keep:
		boulders.append(body)
		var max_b := Tuning.integer("debug", "max_test_boulders", 40)
		while boulders.size() > max_b:
			boulders.pop_front().queue_free()
	return body
