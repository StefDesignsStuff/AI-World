extends Node3D
## The planet. Loads the saved world (res://world/planet.world) or, if there is
## none yet, generates one from the seed. Then puts you in the test body (step 2).
##
##   Enter  go into the body / leave it for the overview camera
##   Tab .. edit mode, overview only (sculpt, paint biomes, plant, rivers - see world_editor.gd)
##   Ctrl+S save the world (this is THE planet the agents will live on)
##   R .... new random planet, overview only (not saved until you press Ctrl+S)
##   N .... put the body on a new spot of land
##   B .... drop a test boulder where you look (checks gravity + ground)
##   H .... hide / show the HUD
##   , . / . sky time slower / faster / normal, O orbit lines (see sky/sky_system.gd)
##   J .... try the weather: real / clear / rain / storm / fog (see sky/weather.gd)
##   U .... puffy 3D clouds from space on / off (see sky/weather_view.gd)
##   I .... bring the AI to life / watch it / back to the planet (see body/ai_life.gd)
##   F4 ... run the PC benchmark (physics objects + bigger planets)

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
var sky: SkySystem
var weather: Weather
var weather_view: WeatherView
var _note := ""        # short message shown in the HUD (e.g. "Saved")
var _note_until := 0
var physics_world: PhysicsSandboxWorld
var body: AgentBody
var player: HumanPlayer
var player_hud: PlayerHud
var in_body := false
var _spot_rng := RandomNumberGenerator.new()
var _watch_timer := 0.0
var detail: DetailScatter
var berries: BerryBushes
var life: PlantLife
var dot_view: DotView
var dot_view_body_eyes: AgentSenses    # your own body's
var ai: AiLife                 # the one AI living here, null = nobody yet
var ai_panel: AiPanel
var ai_camera: FollowCamera
var watching := false          # looking at the AI


func _ready() -> void:
	planet = Planet.new()
	planet.name = "Planet"
	add_child(planet)
	detail = DetailScatter.new()
	detail.name = "GroundDetail"
	detail.source = planet
	add_child(detail)
	physics_world = PhysicsSandboxWorld.new()
	physics_world.name = "SandboxPhysics"
	add_child(physics_world)
	SandboxPhysics.gravity_provider = SkySystem.gravity_at
	sky = SkySystem.new()
	sky.planet = planet
	add_child(sky)
	weather = Weather.new()
	weather.sky = sky
	weather.planet = planet
	weather.physics_world = physics_world
	add_child(weather)
	weather_view = WeatherView.new()
	weather_view.weather = weather
	weather_view.sky = sky
	weather_view.planet = planet
	add_child(weather_view)
	berries = BerryBushes.new()
	berries.name = "BerryBushes"
	berries.source = planet
	berries.world = physics_world
	berries.sky = sky
	add_child(berries)
	life = PlantLife.new()
	life.name = "PlantLife"
	life.planet = planet
	life.world = physics_world
	life.sky = sky
	life.berries = berries
	planet.life = life
	add_child(life)
	weather.lightning.connect(life.struck)
	dot_view = DotView.new()
	dot_view.name = "DotView"
	add_child(dot_view)
	camera = OverviewCamera.new()
	camera.name = "OverviewCamera"
	camera.planet = planet
	camera.sky = sky
	add_child(camera)
	camera.make_current()
	Climate.start(planet, sky)
	camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	player = HumanPlayer.new()
	player.name = "HumanPlayer"
	player.world = physics_world
	add_child(player)
	player_hud = PlayerHud.new()
	player_hud.player = player
	player_hud.visible = false
	add_child(player_hud)
	player.message.connect(player_hud.log_event)
	ai_camera = FollowCamera.new()
	ai_camera.name = "AiCamera"
	ai_camera.planet = planet
	add_child(ai_camera)
	ai_panel = AiPanel.new()
	ai_panel.visible = false
	add_child(ai_panel)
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
	detail.clear()
	berries.clear()
	life.clear()
	var ok := false
	if Tuning.integer("world", "use_saved_world", 1) == 1:
		ok = await planet.load_world(path)
	if not ok:
		await planet.generate(Tuning.integer("world", "seed", 20261221))
	_after_planet_built()
	if planet.old_world_file:
		show_note("Your saved world is from the old planet generator, so this is a new Hestia planet. Ctrl+S replaces the old file.", 12.0)


func regenerate(p_seed: int) -> void:
	_clear_boulders()
	detail.clear()
	berries.clear()
	life.clear()
	await planet.generate(p_seed)
	_after_planet_built()


func _clear_boulders() -> void:
	stop_ai()
	_clear_sandbox()
	if body:
		body.queue_free()
		body = null
	for b in boulders:
		if is_instance_valid(b):
			b.queue_free()
	boulders.clear()


func _after_planet_built() -> void:
	var p_seed := planet.seed_used
	detail.clear()
	berries.clear()
	life.clear()
	detail.world_seed = p_seed
	sky.fit_planet()
	camera.fit_planet()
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
	_spawn_body(p_seed)
	# Start in the morning, wherever the body landed.
	sky.set_time_of_day(body.global_position, Tuning.num("sky", "start_time_of_day", 0.35))
	weather.fit_planet(p_seed)
	weather_view.fit_planet()
	life.restore(planet.saved_life)   # (last: the clock is set now)
	planet.saved_life = {}


# ---------------------------------------------------------------- the body (step 2)

func _clear_sandbox() -> void:
	for o in SandboxPhysics.objects.duplicate():
		if is_instance_valid(o):
			o.queue_free()
	for fb in SandboxPhysics.flex_bodies.duplicate():
		if is_instance_valid(fb):
			fb.queue_free()
	if physics_world.plants:
		physics_world.plants.forget_all()
	SandboxPhysics.reset_registries()


func _spawn_body(p_seed: int) -> void:
	_spot_rng.seed = p_seed
	body = AgentBody.new()
	body.name = "PlayerBody"
	body.planet = planet
	var senses := AgentSenses.new(body, planet)
	senses.berries = berries
	dot_view.clear()
	dot_view_body_eyes = senses
	dot_view.show_eyes_of(senses)
	add_child(body)
	body.event.connect(player_hud.log_event)
	body.hurt.connect(func(part, p): player_hud.log_event("Ouch! %s hurts (%d%%)" % [part.replace("_", " "), int(p * 100.0)]))
	player.attach_body(body)
	move_body_to_new_spot()
	if Tuning.integer("player", "start_in_body", 1) == 1:
		enter_body()


## Finds a flat, dry, not-too-high spot of land and puts the body there.
func move_body_to_new_spot() -> void:
	var best := Vector3.ZERO
	var best_score := -INF
	for attempt in 600:
		var dir := Vector3(_spot_rng.randf_range(-1, 1), _spot_rng.randf_range(-0.6, 0.6), _spot_rng.randf_range(-1, 1)).normalized()
		var p := planet.surface_point(dir, false)
		var h := p.length() - Planet.radius
		if h < 2.5 * Planet._height_k() or h > 30.0 * Planet._height_k() or planet.is_in_desert(p):
			continue
		# Flat: the ground 3 m around is about as high.
		var up := Planet.up_at(p)
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
		var fwd := side.cross(up)
		var bump := 0.0
		for off in [side, -side, fwd, -fwd]:
			var q := planet.surface_point((p + off * 3.0).normalized(), false)
			bump = maxf(bump, absf(q.length() - p.length()))
		var score := -bump - absf(h - 8.0 * Planet._height_k()) * 0.05 / Planet._height_k()
		if score > best_score and _spot_is_clear(p) and _has_trees_near(p):
			best_score = score
			best = p
		# flat enough that a dropped stick does not roll away (~3 degrees)
		if bump < 0.15 and attempt > 40 and best != Vector3.ZERO:
			break
	if best == Vector3.ZERO:
		best = planet.surface_point(Vector3(0.3, 0.5, 0.8), true)
	var up2 := Planet.up_at(best)
	body.condition.reset()   # a new spot is a fresh start, also for broken legs
	body.place_at(best, up2.cross(Vector3.UP if absf(up2.y) < 0.9 else Vector3.RIGHT))
	if Tuning.integer("player", "starter_items", 1) == 1:
		_lay_out_starter_items()


## A place to be born: flat dry land with berry bushes around and fresh water a short walk
## away, not cold. Nothing is put there, it only looks for one. `n` = the n-th such place.
func find_home(n := 0) -> Vector3:
	var rng := RandomNumberGenerator.new()
	rng.seed = planet.seed_used + 1000 + n
	var best := Vector3.ZERO
	var best_score := -INF
	var looked_at := 0
	var fresh := PackedInt32Array()
	for fi in planet._face_wkind.size():
		if planet._face_wkind[fi] == 2 and planet._face_wlevel[fi] > 2.0:
			fresh.append(fi)
	while looked_at < 60 and not fresh.is_empty():
		looked_at += 1
		var fi := fresh[rng.randi() % fresh.size()]
		var a := rng.randf()
		var b := rng.randf() * (1.0 - a)
		var around := (planet._verts[planet._faces[fi * 3]] * a + planet._verts[planet._faces[fi * 3 + 1]] * b
				+ planet._verts[planet._faces[fi * 3 + 2]] * (1.0 - a - b)).normalized()
		var mid := planet.surface_point(around, false)
		if planet.is_in_desert(mid) or Climate.air_temp_at(mid) < 20.0:
			continue
		var bushes := planet.props_near(mid, 70.0, ["bush"])
		if bushes.size() < 6:
			continue
		var up := Planet.up_at(mid)
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
		for k in 40:
			var p := planet.surface_point((mid + side.rotated(up, rng.randf() * TAU) * rng.randf_range(5.0, 55.0)).normalized(), false)
			if planet.water_at(p)["depth"] > -0.4 or not _spot_is_clear(p):
				continue
			var water := INF
			for ring in [6.0, 12.0, 18.0, 25.0, 35.0]:
				for t in 12:
					var q := planet.surface_point((p + side.rotated(up, t * TAU / 12.0) * ring).normalized(), false)
					var w := planet.water_at(q)
					if w["fresh"] and w["depth"] > 0.1:
						water = ring
						break
				if water < INF:
					break
			var food := 0.0
			for e in bushes:
				var d: float = (e.xf.origin as Vector3).distance_to(p)
				food += clampf(1.5 - d / 20.0, 0.0, 1.0)
			var bump := 0.0
			for t in 4:
				var q := planet.surface_point((p + side.rotated(up, t * TAU / 4.0) * 5.0).normalized(), false)
				bump = maxf(bump, absf(q.length() - p.length()))
			var score := minf(food, 6.0) - minf(water, 60.0) / 12.0 - bump * 1.5
			if score > best_score:
				best_score = score
				best = p
	if best == Vector3.ZERO:
		best = body.global_position
	return best


## Places for a whole tribe to be born, around the n-th home: next to every eighth berry bush or
## so, walking outwards. Closer together they'd have eaten everything within the hour.
func find_homes(n: int, count: int) -> Array:
	var home := find_home(n)
	var each := Tuning.integer("ai", "bushes_each", 8)
	var bushes := []
	for r: float in [80.0, 160.0, 320.0, 640.0]:
		bushes = planet.props_near(home, r, ["bush"])
		if bushes.size() >= count * each:
			break
	bushes.sort_custom(func(a, b): return a.xf.origin.distance_squared_to(home) < b.xf.origin.distance_squared_to(home))
	var rng := RandomNumberGenerator.new()
	rng.seed = planet.seed_used + 5000 + n
	var out: Array = []
	for i in bushes.size():
		if out.size() >= count:
			break
		if i % each != 0 and bushes.size() - i > (count - out.size()) * each:
			continue
		var at: Vector3 = bushes[i].xf.origin
		var up := Planet.up_at(at)
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
		for k in 8:
			var p := planet.surface_point((at + side.rotated(up, rng.randf() * TAU) * rng.randf_range(1.5, 5.0)).normalized(), false)
			if planet.water_at(p)["depth"] < -0.4 and _spot_is_clear(p) \
					and out.all(func(q): return q.distance_to(p) > 1.5):
				out.append(p)
				break
	if out.is_empty():
		out.append(home)
	return out


## No trunk or rock right around a spawn spot, nor in the way straight ahead
## (the way the body will face), so you can always walk off.
func _spot_is_clear(p: Vector3) -> bool:
	var up := Planet.up_at(p)
	var fwd := up.cross(Vector3.UP if absf(up.y) < 0.9 else Vector3.RIGHT).normalized()   # as place_at below
	for e in planet.props_near(p + fwd * 3.0, 5.0):
		if planet._collider_for(Planet.PROP_TYPES.find(e.type)).is_empty():
			continue   # ferns, bushes... you walk through them
		var rel: Vector3 = e.xf.origin - p
		var ahead := rel.dot(fwd)
		var aside := (rel - fwd * ahead - up * rel.dot(up)).length()
		if rel.length() < 2.5 or (ahead > 0.0 and ahead < 7.0 and aside < 1.2):
			return false
	return true


## Wood and leaves within a short walk (not in the middle of the open plains).
func _has_trees_near(p: Vector3) -> bool:
	return not planet.props_near(p, 60.0, ["tree", "pine", "jungle", "spruce", "birch"]).is_empty()


## A little pile of stuff in front of you: fire-plough board, sticks, dry grass,
## flint, stones, a green stick, vines, berries and a sapling. Plain materials only.
func _lay_out_starter_items() -> void:
	var up := body.up_dir()
	var fwd := body.heading
	var side := fwd.cross(up).normalized()
	var at := func(f: float, s: float, lift := 0.2) -> Vector3:
		var p: Vector3 = body.global_position + fwd * f + side * s
		return planet.surface_point(p.normalized(), false) + Planet.up_at(p) * lift
	var flat := Basis(side, up, side.cross(up)).orthonormalized()
	var lying := Basis(side, fwd, up).orthonormalized()
	var items := [
		["board", 1.4, -0.6, flat], ["stick", 1.3, 0.1, lying], ["stick", 1.3, 0.25, lying],
		["grass_bundle", 1.6, -1.1, flat], ["grass_bundle", 1.8, -1.1, flat],
		["flint", 1.5, 0.7, flat], ["stone", 1.7, 0.9, flat], ["stone", 1.4, 1.0, flat],
		["green_stick", 2.0, 0.5, lying], ["resin", 1.9, 1.2, flat],
		["berry", 1.2, -1.5, flat], ["berry", 1.25, -1.6, flat], ["berry", 1.15, -1.7, flat],
	]
	for it in items:
		var n := physics_world.spawn(it[0], at.call(it[1], it[2]), null, up)
		if n:
			n.global_basis = it[3]
	for k in 2:
		physics_world.spawn("vine", at.call(2.3, -0.3 + k * 0.5, 0.1), null, up)
	physics_world.spawn("sapling", at.call(2.6, -1.4, -0.05), null, up)


func enter_body() -> void:
	if body == null:
		return
	if editor and editor.active:
		editor.active = false
		editor._ring.visible = false
	stop_watching()
	in_body = true
	player.set_active(true)
	player_hud.visible = true
	hud.visible = false


## For runs without a screen (tools/brain_link_server.gd): stop making pictures and text
## nobody sees. What the AIs see, smell and bump into doesn't come from these.
func no_screen() -> void:
	AgentBody.draw_bodies = false
	berries.draw = false
	life.draw = false
	for n: Node in [detail, player_hud, weather_view, dot_view, player, planet.props]:
		n.set_process(false)
	for n: Node in [player, dot_view]:
		n.set_physics_process(false)
	hud.visible = false


# ---------------------------------------------------------------- the AIs (step 3)

## Key I: nobody lives here yet (or everybody died) = the brains move in, or go on where they
## were. How many: tuning.cfg [ai] agents. With 1 it is the single AI, which has its own save.
func _ai_key() -> void:
	if ai == null or ai.ended:
		stop_ai()
		ai = AiTribe.new() if Tuning.integer("ai", "agents", 100) > 1 else AiLife.new()
		ai.name = "AiLife"
		ai_panel.life = ai
		ai.news.connect(ai_panel.add_news)
		if not ai.listen(self) or not ai.start_brain():
			ai_panel.add_news("Could not start %s for the brain" % Tuning.text("ai", "python", "python3"))
			ai.ended = true
		add_child(ai)
		watch_ai()
	elif watching:
		leave_body()
	else:
		watch_ai()


func watch_ai() -> void:
	if in_body:
		leave_body()
	watching = true
	ai_panel.visible = true
	hud.visible = false
	camera.set_process(false)
	camera.set_process_unhandled_input(false)


func stop_watching() -> void:
	if not watching:
		return
	watching = false
	ai_panel.visible = false
	ai_camera.let_go()
	camera.set_process(true)
	camera.set_process_unhandled_input(true)
	dot_view.clear()
	if dot_view_body_eyes:
		dot_view.show_eyes_of(dot_view_body_eyes)


## The brain is saved and its body leaves. I brings it back.
func stop_ai() -> void:
	if ai == null:
		return
	if watching:
		leave_body()
	ai.stop()
	ai.queue_free()
	ai = null


func leave_body() -> void:
	var was_watching := watching
	stop_watching()
	in_body = false
	player.set_active(false)
	player_hud.visible = false
	hud.visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if was_watching and is_instance_valid(ai) and is_instance_valid(ai.body):
		camera.look_at_dir(ai.body.global_position.normalized(), 25.0)
	elif body:
		camera.look_at_dir(body.global_position.normalized(), 25.0)
	camera.make_current()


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
	lines.append("Seed %d   radius %.0f m   (%.1f km around)   built in %.1f s" % [
			planet.seed_used, Planet.radius, TAU * Planet.radius / 1000.0,
			planet.generation_ms / 1000.0])
	var water := planet.biome_share[Planet.Biome.OCEAN] + planet.biome_share[Planet.Biome.FRESH_WATER]
	var land := 1.0 - water
	lines.append("Water %.0f%% (ocean %.0f%%, lakes + rivers %.0f%%, of which rivers %.1f%%)   Land %.0f%%" % [
			water * 100.0, planet.biome_share[Planet.Biome.OCEAN] * 100.0,
			planet.biome_share[Planet.Biome.FRESH_WATER] * 100.0, planet.river_share * 100.0, land * 100.0])
	var sh := planet.biome_share
	var mtn := sh[Planet.Biome.COLD_FOREST] + sh[Planet.Biome.ROCK] + sh[Planet.Biome.MEADOW]
	var pct := func(b: int) -> float: return sh[b] / maxf(land, 0.001) * 100.0
	lines.append("Land: rainforest %.0f%%  plains %.0f%%  mountains %.0f%%  coast %.0f%%  cactus isl. %.0f%%  fungi plateaus %.0f%%  poles %.0f%%  desert %.0f%%   (%d islands)" % [
			pct.call(Planet.Biome.JUNGLE), pct.call(Planet.Biome.PLAINS), mtn / maxf(land, 0.001) * 100.0, pct.call(Planet.Biome.GRASS),
			pct.call(Planet.Biome.CACTUS), pct.call(Planet.Biome.FUNGI),
			pct.call(Planet.Biome.FOREST) + pct.call(Planet.Biome.ICE), pct.call(Planet.Biome.DESERT),
			planet.island_count])
	lines.append("")
	lines.append("Wheel zoom | Left drag move | Right drag turn+tilt | WASD move (Shift fast) | Q/E turn")
	lines.append(", / . sky time slower / faster | / normal speed | O orbit lines (zoom far out to see the moons)")
	lines.append("Enter go into the body | Tab edit mode | Ctrl+S save world | R new random planet | B boulder | I the AI | H hide | F4 benchmark")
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
			KEY_ENTER, KEY_KP_ENTER:
				if planet.building or _benchmark_busy():
					return
				if in_body:
					leave_body()
				else:
					enter_body()
			KEY_R:
				if not in_body and not planet.building and not _benchmark_busy() and not event.ctrl_pressed:
					await regenerate(randi())
					show_note("New random planet. Press Ctrl+S to keep it (replaces the saved one).", 6.0)
			KEY_S:
				# (not during the benchmark: it may be trying out another planet)
				if event.ctrl_pressed and not planet.building and not _benchmark_busy():
					var err := planet.save_world()
					show_note("Saved to %s" % Planet.WORLD_PATH if err == OK else "Could not save (error %d)" % err, 4.0)
			KEY_N:
				if body and not planet.building:
					move_body_to_new_spot()
					player_hud.log_event("Moved to a new spot")
			KEY_B:
				if planet.building or _benchmark_busy():
					return
				if in_body and player.aim_point != Vector3.INF:
					drop_boulder(player.aim_point.normalized(), 12.0)
				else:
					drop_boulder()
			KEY_I:
				if not planet.building and not _benchmark_busy():
					_ai_key()
			KEY_LEFT, KEY_RIGHT:
				if watching and ai is AiTribe:
					ai.watch_next(1 if event.physical_keycode == KEY_RIGHT else -1)
			KEY_TAB:
				if watching:
					leave_body()     # (edit mode needs the planet camera)
			KEY_H:
				if watching:
					ai_panel.visible = not ai_panel.visible
				elif in_body:
					player_hud.visible = not player_hud.visible
				else:
					hud.visible = not hud.visible
				sky.label.visible = ai_panel.visible if watching else (player_hud.visible if in_body else hud.visible)
			KEY_F1:
				player_hud.help_label.visible = not player_hud.help_label.visible
			KEY_F2:   # not F8, that stops the game when run from the Godot editor
				var now := dot_view.next_mode()
				if watching:
					ai_panel.add_news(now)
				elif in_body:
					player_hud.log_event(now + (" (] focus more, [ focus less)" if dot_view.mode != DotView.OFF else ""))
				else:
					show_note(now, 4.0)
			KEY_BRACKETLEFT, KEY_BRACKETRIGHT:
				if dot_view.mode != DotView.OFF and dot_view.eyes and not watching and not editor.active:
					dot_view.focus_more(event.physical_keycode == KEY_BRACKETRIGHT)
			KEY_F4:  # not F9, that freezes the game when run from the Godot editor
				# One key: start the benchmark, or close its results when it's done.
				if _benchmark_busy() or planet.building:
					return
				stop_ai()
				if in_body:
					leave_body()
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


func _process(delta: float) -> void:
	# Its body arrives when the brain program has started: then follow it.
	if watching and ai and ai.born and is_instance_valid(ai.body) and ai_camera.target != ai.body:
		ai_camera.follow(ai.body)
		dot_view.clear()
		dot_view.show_eyes_of(ai.senses)
	# Hook new objects and ropes into the event log (fire, breaking, knots).
	_watch_timer += delta
	if _watch_timer > 0.5 and player_hud:
		_watch_timer = 0.0
		for o in SandboxPhysics.objects:
			if is_instance_valid(o):
				player_hud.watch(o)
		for fb in SandboxPhysics.flex_bodies:
			if is_instance_valid(fb):
				player_hud.watch_flex(fb)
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
	body.add_to_group("ground_watchers")   # the ground under it gets collision
	add_child(body)
	body.global_position = ground + Planet.up_at(ground) * height
	body.global_basis = Basis.from_euler(Vector3(randf() * TAU, randf() * TAU, randf() * TAU))
	if keep:
		boulders.append(body)
		var max_b := Tuning.integer("debug", "max_test_boulders", 40)
		while boulders.size() > max_b:
			boulders.pop_front().queue_free()
	return body

