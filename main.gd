extends Node3D
## Step 1: the tiny planet. Builds the world, the camera and the HUD.
##
##   R .... new random planet (the HUD shows its seed, copy it into tuning.cfg)
##   B .... drop a test boulder where you look (checks gravity + ground)
##   H .... hide / show the HUD

var planet: Planet
var camera: OverviewCamera
var hud: Label
var boulders: Array[RigidBody3D] = []
var _boulder_mesh: ArrayMesh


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
	hud.text = "Generating planet..."
	# Let one frame draw so the window isn't frozen black while generating.
	await get_tree().process_frame
	await get_tree().process_frame
	regenerate(Tuning.integer("world", "seed", 20261221))


func regenerate(p_seed: int) -> void:
	for b in boulders:
		b.queue_free()
	boulders.clear()
	planet.generate(p_seed)
	camera.look_at_dir(Vector3(0.3, 0.5, 0.8), Planet.radius * 2.2)
	_boulder_mesh = PlanetProps.rock(p_seed + 7)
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


func _update_hud() -> void:
	var lines := PackedStringArray()
	lines.append("AI World - step 1: tiny planet")
	lines.append("Seed %d   radius %.0f m   (%.1f km around)   built in %.1f s   %d props" % [
			planet.seed_used, Planet.radius, TAU * Planet.radius / 1000.0,
			planet.generation_ms / 1000.0, planet.prop_count])
	var water := planet.biome_share[Planet.Biome.OCEAN] + planet.biome_share[Planet.Biome.FRESH_WATER]
	var land := 1.0 - water
	lines.append("Water %.0f%% (fresh %.0f%% of it)   Land %.0f%%" % [
			water * 100.0, planet.biome_share[Planet.Biome.FRESH_WATER] / maxf(water, 0.001) * 100.0, land * 100.0])
	var mtn := planet.biome_share[Planet.Biome.COLD_FOREST] + planet.biome_share[Planet.Biome.ROCK]
	var ext := planet.biome_share[Planet.Biome.ICE] + planet.biome_share[Planet.Biome.DESERT]
	lines.append("Of the land: forest %.0f%%  mountains %.0f%% (rock %.0f%% of them)  grass %.0f%%  poles+deserts %.0f%%" % [
			planet.biome_share[Planet.Biome.FOREST] / land * 100.0, mtn / land * 100.0,
			planet.biome_share[Planet.Biome.ROCK] / maxf(mtn, 0.001) * 100.0,
			planet.biome_share[Planet.Biome.GRASS] / land * 100.0, ext / land * 100.0])
	lines.append("")
	lines.append("Wheel zoom | Left drag move | Right drag turn+tilt | WASD move (Shift fast) | Q/E turn")
	lines.append("R new random planet | B drop test boulder | H hide this text")
	hud.text = "\n".join(lines)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.physical_keycode:
			KEY_R:
				hud.text = "Generating planet..."
				await get_tree().process_frame
				await get_tree().process_frame
				regenerate(randi())
			KEY_B:
				drop_boulder()
			KEY_H:
				hud.visible = not hud.visible


## Drops a rolling boulder 25 m above the ground point the camera looks at.
func drop_boulder(at_dir := Vector3.ZERO) -> RigidBody3D:
	var dir := at_dir if at_dir != Vector3.ZERO else camera.focus_point()
	var ground := planet.surface_point(dir)
	var body := RigidBody3D.new()
	var r := randf_range(0.8, 1.6)
	var cs := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = r
	cs.shape = sphere
	body.add_child(cs)
	var mi := MeshInstance3D.new()
	mi.mesh = _boulder_mesh
	mi.material_override = StandardMaterial3D.new()
	mi.material_override.vertex_color_use_as_albedo = true
	mi.material_override.vertex_color_is_srgb = true
	mi.scale = Vector3.ONE * r
	mi.position = Vector3(0, -0.4 * r, 0)
	body.add_child(mi)
	body.mass = 500.0 * r * r * r
	body.collision_layer = Planet.OBJECT_LAYER
	body.collision_mask = Planet.TERRAIN_LAYER | Planet.OBJECT_LAYER
	add_child(body)
	body.global_position = ground + Planet.up_at(ground) * 25.0
	boulders.append(body)
	var max_b := Tuning.integer("debug", "max_test_boulders", 40)
	while boulders.size() > max_b:
		boulders.pop_front().queue_free()
	return body
