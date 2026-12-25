class_name WeatherView
extends Node3D
## The picture of the weather: clouds, rain, fog, wet ground, lightning flashes, and
## the glow of the sea and the fungi at night. Looks only: nothing here changes the
## simulation, and without a screen (headless fast-forward) it does nothing at all.
## The weather itself is in weather.gd.

var weather: Weather
var sky: SkySystem
var planet: Planet

static var _glow_overlay: ShaderMaterial

var _cloud_mat: ShaderMaterial
var _clouds: MeshInstance3D
var _puffy: MeshInstance3D            # 3D clouds, only seen from far away
var _puffy_mats: Array[ShaderMaterial] = []
var _puffy_on := true
var _carried := Vector3.ZERO
var _rain: GPUParticles3D
var _rain_mat: ParticleProcessMaterial
var _flash_light: OmniLight3D
var _bolt: MeshInstance3D
var _bolt_mat: StandardMaterial3D
var _flash := 0.0
var _tex: Array[ImageTexture] = [null, null]
var _tex_step := -1
var _drift := Vector3.ZERO
var _sea_glow := 1.0
var _fungi_glow := 1.0
var _cloud_height := 420.0
var _soaked := 0.0
var _last_pos := {}            # watcher id -> where it was, to see who stirs the sea


func _init() -> void:
	name = "WeatherView"
	process_priority = 11   # after the sky set its lights and fog
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_sea_glow = Tuning.num("weather", "sea_glow", 1.0)
	_fungi_glow = Tuning.num("weather", "fungi_glow", 1.0)
	_cloud_height = Tuning.num("weather", "cloud_height_m", 420.0)


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		set_process(false)
		return
	_build_clouds()
	_build_puffy()
	_build_rain()
	_build_lightning()
	weather.lightning.connect(_show_bolt)


## Glow material for plants that shine at night, or null. The planet puts it over
## the meshes of those plants.
static func overlay_for(prop: String) -> Material:
	if not ["fungus", "fungus_far", "coral"].has(prop):
		return null
	if _glow_overlay == null:
		_glow_overlay = ShaderMaterial.new()
		_glow_overlay.shader = load("res://sky/glow_overlay.gdshader")
	return _glow_overlay


## Call after a planet is built or loaded.
func fit_planet() -> void:
	if _clouds:
		# Not too high above a tiny test planet.
		_cloud_height = minf(Tuning.num("weather", "cloud_height_m", 420.0), Planet.radius * 0.16)
		_clouds.scale = Vector3.ONE * (Planet.radius + _cloud_height)
		_clouds.visible = weather.on
	if _puffy:
		_fit_puffy()
	_last_pos.clear()


func _build_clouds() -> void:
	_cloud_mat = ShaderMaterial.new()
	_cloud_mat.shader = load("res://sky/clouds.gdshader")
	_cloud_mat.render_priority = 2   # after the water
	_cloud_mat.set_shader_parameter("puff_size", Tuning.num("weather", "cloud_puff_m", 220.0))
	var ico := Planet.icosphere(5)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = ico[0]
	arrays[Mesh.ARRAY_INDEX] = ico[1]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_clouds = MeshInstance3D.new()
	_clouds.name = "Clouds"
	_clouds.mesh = mesh
	_clouds.material_override = _cloud_mat
	_clouds.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_clouds)
	fit_planet()


## The puffy clouds and their shadows: two balls with few corners, one draw each. The
## shaders push the corners into shape, so nothing is computed here.
func _build_puffy() -> void:
	_puffy_on = Tuning.integer("weather", "puffy_clouds", 1) == 1
	_puffy = _puffy_ball("PuffyClouds", "res://sky/puffy_clouds.gdshader", 111)
	var shade := _puffy_ball("Shadows", "res://sky/puffy_shadows.gdshader", 63)
	shade.material_override.render_priority = 1
	_puffy.add_child(shade)
	add_child(_puffy)
	_fit_puffy()


func _puffy_ball(called: String, shader: String, cuts: int) -> MeshInstance3D:
	var m := ShaderMaterial.new()
	m.shader = load(shader)
	_puffy_mats.append(m)
	var box := BoxMesh.new()
	box.size = Vector3.ONE * 2.0
	box.subdivide_width = cuts
	box.subdivide_height = cuts
	box.subdivide_depth = cuts
	var mi := MeshInstance3D.new()
	mi.name = called
	mi.mesh = box
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _fit_puffy() -> void:
	# A share of the planet, so they look the same on any size.
	var lump := Planet.radius * Tuning.num("weather", "puffy_size", 0.06)
	var far := Planet.radius * 1.2
	for n: MeshInstance3D in [_puffy, _puffy.get_child(0)]:
		n.custom_aabb = AABB(Vector3.ONE * -far, Vector3.ONE * far * 2.0)
	for m in _puffy_mats:
		m.set_shader_parameter("planet_radius", Planet.radius)
		m.set_shader_parameter("lump_size", lump)
		m.set_shader_parameter("base_height", Planet.radius * 0.006)
		m.set_shader_parameter("tallness", Tuning.num("weather", "puffy_height", 0.6))


## U: puffy clouds from space on / off, to compare looks and frames per second.
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_U and _puffy:
		_puffy_on = not _puffy_on


func _build_rain() -> void:
	_rain = GPUParticles3D.new()
	_rain.name = "Rain"
	_rain.amount = Tuning.integer("weather", "rain_drops", 5000)
	_rain.lifetime = 1.1
	_rain.local_coords = false
	_rain.emitting = false
	_rain.visibility_aabb = AABB(Vector3.ONE * -40.0, Vector3.ONE * 80.0)
	_rain.transform_align = GPUParticles3D.TRANSFORM_ALIGN_Z_BILLBOARD_Y_TO_VELOCITY
	_rain_mat = ParticleProcessMaterial.new()
	_rain_mat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	_rain_mat.emission_box_extents = Vector3(16, 3, 16)
	_rain_mat.spread = 1.0
	_rain_mat.gravity = Vector3.ZERO
	_rain.process_material = _rain_mat
	var drop := QuadMesh.new()
	drop.size = Vector2(0.012, 0.55)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(0.75, 0.82, 0.95, 0.35)
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	drop.material = m
	_rain.draw_pass_1 = drop
	add_child(_rain)


func _build_lightning() -> void:
	_flash_light = OmniLight3D.new()
	_flash_light.light_color = Color(0.8, 0.86, 1.0)
	_flash_light.omni_range = 900.0
	_flash_light.omni_attenuation = 0.6
	_flash_light.visible = false
	add_child(_flash_light)
	_bolt_mat = StandardMaterial3D.new()
	_bolt_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_bolt_mat.albedo_color = Color(0.9, 0.93, 1.0)
	_bolt_mat.emission_enabled = true
	_bolt_mat.emission = Color(0.7, 0.8, 1.0)
	_bolt_mat.emission_energy_multiplier = 4.0
	_bolt_mat.disable_fog = true
	_bolt_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_bolt = MeshInstance3D.new()
	_bolt.material_override = _bolt_mat
	_bolt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_bolt.visible = false
	add_child(_bolt)


func _process(delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null or sky == null:
		return
	var eye := cam.global_position
	var alt := eye.length() - Planet.radius
	var near_ground := 1.0 - smoothstep(0.05, 0.7, alt / Planet.radius)
	_show_glow(delta)
	# 0 = the flat clouds you see from the ground, 1 = the puffy ones from space.
	var puffy := smoothstep(0.10, 0.28, alt / Planet.radius) if _puffy_on and weather.on else 0.0
	_puffy.visible = puffy > 0.0
	_clouds.visible = weather.on and puffy < 1.0
	if weather.on and alt > Planet.radius * 0.28 and sky.label.visible:
		sky.label.text += "\nPuffy clouds %s (U)   %d FPS" % ["on" if _puffy_on else "off", Engine.get_frames_per_second()]
	_update_maps()
	if not weather.on:
		return
	var wind := Weather.wind_at(eye)
	var rain := Weather.rain_at(eye)
	_draw_clouds(delta, eye, wind, puffy)
	_draw_rain(eye, wind, rain, alt)
	_draw_fog(eye, rain, near_ground)
	_wet_the_ground(eye, near_ground)
	_fade_flash(delta)


# ---------------------------------------------------------------- the map on the graphics card

func _update_maps() -> void:
	var mats: Array[ShaderMaterial] = [_cloud_mat]
	if _puffy.visible:
		mats.append_array(_puffy_mats)
	if planet and planet._water_material:
		mats.append(planet._water_material)
	if _tex_step != weather.maps_changed or _tex[0] == null:
		_tex_step = weather.maps_changed
		for k in 2:
			var img := Image.create_from_data(Weather.W, Weather.H, false, Image.FORMAT_RGBAF,
					weather._air[k].to_byte_array())
			img.convert(Image.FORMAT_RGBAH)
			_tex[k] = ImageTexture.create_from_image(img)
	var trying := weather._tried > 0
	for m in mats:
		m.set_shader_parameter("air_then", _tex[0])
		m.set_shader_parameter("air_next", _tex[1])
		m.set_shader_parameter("air_blend", weather._blend)
		m.set_shader_parameter("air_force", 1.0 if trying else 0.0)
		if trying:
			var f := weather._forced(true)
			m.set_shader_parameter("air_forced", Vector4(f.r, f.g, f.b, f.a))


# ---------------------------------------------------------------- clouds, rain, fog

func _draw_clouds(delta: float, eye: Vector3, wind: Vector3, puffy: float) -> void:
	# Puffs move with the wind up there (faster than near the ground).
	var puff: float = _cloud_mat.get_shader_parameter("puff_size")
	var moved := wind * 2.0 * delta * clampf(sky.speed, 0.0, 60.0)
	_drift -= moved / puff
	_carried -= moved / (Planet.radius * Tuning.num("weather", "puffy_size", 0.06))
	# Half of the ball is behind the planet: skip it (tall clouds peek over the edge).
	var turn := acos(clampf(Planet.radius / eye.length(), 0.0, 1.0)) + 0.42
	for m in _puffy_mats:
		m.set_shader_parameter("eye_dir", eye.normalized())
		m.set_shader_parameter("horizon", cos(minf(turn, PI)))
		m.set_shader_parameter("carried", _carried)
		m.set_shader_parameter("grown", puffy)
		m.set_shader_parameter("sun_dir", sky.star_dir)
	_cloud_mat.set_shader_parameter("drift", _drift)
	_cloud_mat.set_shader_parameter("sun_dir", sky.star_dir)
	_cloud_mat.set_shader_parameter("up_dir", Planet.up_at(eye))
	for p in ["air", "eclipse", "overcast"]:
		_cloud_mat.set_shader_parameter(p, sky._sky_mat.get_shader_parameter(p))
	_cloud_mat.set_shader_parameter("flash", _flash * 0.5)
	_cloud_mat.set_shader_parameter("see_through", (1.0 - 0.95 * Weather.fog_at(eye) * _in_fog(eye)) * (1.0 - puffy))


func _draw_rain(eye: Vector3, wind: Vector3, rain: float, alt: float) -> void:
	var share := clampf(sqrt(rain / weather._max_rain), 0.0, 1.0)
	_rain.emitting = share > 0.03 and alt < _cloud_height
	if not _rain.emitting:
		return
	_rain.amount_ratio = share
	var up := Planet.up_at(eye)
	var fall := -up * 17.0 + wind
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	# Start upwind, so the drops pass the eye.
	_rain.global_transform = Transform3D(Basis(side, up, side.cross(up)), eye - fall * 0.55)
	_rain_mat.direction = (_rain.global_basis.inverse() * fall).normalized()
	_rain_mat.initial_velocity_min = fall.length() * 0.95
	_rain_mat.initial_velocity_max = fall.length() * 1.05
	# Rain is only as bright as the light that falls on it.
	var day := smoothstep(-0.1, 0.2, sky.star_dir.dot(up))
	(_rain.draw_pass_1 as QuadMesh).material.albedo_color = Color(0.72, 0.8, 0.92) * lerpf(0.12, 0.8, day) + Color(0, 0, 0, -0.55)


func _draw_fog(eye: Vector3, rain: float, near_ground: float) -> void:
	var env := sky._env
	var thick := Weather.fog_at(eye) * 0.055 + rain / weather._max_rain * 0.0035
	thick *= near_ground * _in_fog(eye)
	env.fog_enabled = thick > 0.0001
	if not env.fog_enabled:
		return
	var up := Planet.up_at(eye)
	var day := smoothstep(-0.12, 0.25, sky.star_dir.dot(up)) * (1.0 - 0.9 * SkySystem.eclipse_at(eye))
	day *= 1.0 - 0.4 * smoothstep(5.0, 30.0, rain)
	env.fog_density = thick
	env.fog_light_color = Color(0.03, 0.04, 0.06).lerp(Color(0.62, 0.68, 0.74), day)
	env.fog_sky_affect = clampf(Weather.fog_at(eye) * 1.2, 0.0, 1.0)


## Fog and rain haze lie low: 0 when the camera is high above the ground.
func _in_fog(eye: Vector3) -> float:
	return 1.0 - smoothstep(100.0, 250.0, eye.length() - Planet.radius)


## Wet ground is darker and shinier. One setting for all ground, taken where the
## camera is, because you only see that difference close by.
func _wet_the_ground(eye: Vector3, near_ground: float) -> void:
	var wet := Weather.ground_wet_at(eye) * near_ground
	if planet == null or planet._material == null or absf(wet - _soaked) < 0.01:
		return
	_soaked = wet
	var k := 1.0 - 0.32 * wet
	planet._material.albedo_color = Color(k, k, k)
	planet._material.roughness = 0.95 - 0.45 * wet


# ---------------------------------------------------------------- lightning

func _show_bolt(at: Vector3, _tree: bool) -> void:
	var up := Planet.up_at(at)
	var top := at.normalized() * (Planet.radius + _cloud_height)
	if top.length() < at.length() + 50.0:
		top = at + up * 200.0
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	var fwd := side.cross(up)
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := PackedVector3Array()
	var n := 22
	for i in n + 1:
		var t := float(i) / n
		var wild := 22.0 * sin(PI * t)
		pts.append(top.lerp(at, t) + (side * randf_range(-1, 1) + fwd * randf_range(-1, 1)) * wild * 0.6)
	# Far bolts are drawn thicker, or they would be thinner than a pixel.
	var cam := get_viewport().get_camera_3d()
	var wide := maxf(0.7, (cam.global_position.distance_to(at) if cam else 0.0) * 0.005)
	_bolt_piece(im, pts, wide, side, fwd)
	for _k in 4:   # side branches that end in the air
		var from := randi_range(3, n - 6)
		var br := PackedVector3Array([pts[from]])
		var dir := (side * randf_range(-1, 1) + fwd * randf_range(-1, 1) - up * 0.8).normalized()
		for j in 6:
			br.append(br[-1] + dir * 11.0 + (side * randf_range(-1, 1) + fwd * randf_range(-1, 1)) * 5.0)
		_bolt_piece(im, br, wide * 0.45, side, fwd)
	im.surface_end()
	_bolt.mesh = im
	_bolt.visible = true
	_flash_light.global_position = at + up * 40.0
	_flash = 1.0


func _bolt_piece(im: ImmediateMesh, pts: PackedVector3Array, width: float, side: Vector3, fwd: Vector3) -> void:
	for i in pts.size() - 1:
		for s: Vector3 in [side * width * 0.5, fwd * width * 0.5]:
			for v: Vector3 in [pts[i] - s, pts[i] + s, pts[i + 1] + s, pts[i] - s, pts[i + 1] + s, pts[i + 1] - s]:
				im.surface_add_vertex(v)


func _fade_flash(delta: float) -> void:
	if _flash <= 0.0:
		return
	_flash = maxf(0.0, _flash - minf(delta, 0.05) * 2.2)   # seen even at a low frame rate
	# It flickers: real lightning strikes a few times along the same path.
	var flicker := _flash * (0.6 + 0.4 * signf(sin(_flash * 40.0)))
	_flash_light.visible = _flash > 0.0
	_flash_light.light_energy = 9.0 * flicker
	_bolt.visible = _flash > 0.45 and flicker > 0.3
	sky._env.ambient_light_energy += 1.2 * flicker * (1.0 - smoothstep(600.0, 3000.0,
			_flash_light.global_position.distance_to(get_viewport().get_camera_3d().global_position)))


# ---------------------------------------------------------------- glowing sea and fungi

func _show_glow(delta: float) -> void:
	overlay_for("fungus")
	_glow_overlay.set_shader_parameter("star_dir", sky.star_dir)
	_glow_overlay.set_shader_parameter("strength", _fungi_glow)
	if planet == null or planet._water_material == null:
		return
	var m := planet._water_material
	m.set_shader_parameter("star_dir", sky.star_dir)
	m.set_shader_parameter("sea_glow", _sea_glow)
	if _sea_glow <= 0.0 or delta <= 0.0:
		return
	# Whatever moves through the sea lights it up.
	var stirred: Array[Vector4] = []
	var things: Array = get_tree().get_nodes_in_group("detail_watchers")
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and not o.sleeping and not o.freeze:
			things.append(o)
	for n in things:
		if stirred.size() >= 8:
			break
		if not (n is Node3D):
			continue
		var p: Vector3 = n.global_position
		var id: int = n.get_instance_id()
		var speed: float = p.distance_to(_last_pos.get(id, p)) / delta
		_last_pos[id] = p
		if absf(p.length() - Planet.radius - SkySystem.tide_at(p)) < 2.0 and speed > 0.1:
			stirred.append(Vector4(p.x, p.y, p.z, clampf(speed * 0.6, 0.0, 1.5)))
	while stirred.size() < 8:
		stirred.append(Vector4(0, 0, 0, 0))
	if _last_pos.size() > 2000:
		_last_pos.clear()
	m.set_shader_parameter("stirred", stirred)
