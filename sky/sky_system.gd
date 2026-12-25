class_name SkySystem
extends Node3D
## The star, the two moons, the spinning planet, and the forces they make.
##
## HOW THE SPIN WORKS: physics keeps the planet still and moves the sky around it.
## Standing on a spinning ball looks exactly the same, and ropes, stacks and
## walking stay stable. So all positions here are in the "planet frame"
## (it turns with the ground). The far overview camera turns the other way, so
## from orbit you see the planet itself spin in front of fixed stars.
##
## Orbits are Kepler ellipses computed straight from the clock: any speed and any
## number of years gives the same exact result, and one number (time_days) saves it.
##
##   , / . ... slower / faster sky time        / ... normal speed
##   O ....... show / hide the orbit lines (seen from far away)
##
## All numbers are in tuning.cfg, [sky].

const SPEEDS := [0.0, 1.0, 60.0, 600.0, 6000.0]
const SEASONS := ["spring", "summer", "autumn", "winter"]

## One orbiting moon.
class Moon:
	var name := ""
	var distance := 0.0      # average, in metres (semi-major axis)
	var size := 0.0          # radius (m)
	var period := 1.0        # days per orbit
	var mass := 0.0          # share of the planet's mass
	var ecc := 0.0           # 0 = circle
	var start := 0.0         # where on the orbit it starts (radians)
	var plane := Basis()     # tilt of the orbit, ecliptic frame
	var pos := Vector3.ZERO  # now, planet frame
	var node: MeshInstance3D

	## Position on the orbit in the frame of the stars, before the axis tilt.
	func orbit_point(ecc_anomaly: float) -> Vector3:
		return plane * Vector3(distance * (cos(ecc_anomaly) - ecc), 0.0,
				-distance * sqrt(1.0 - ecc * ecc) * sin(ecc_anomaly))

	func at_time(days: float) -> Vector3:
		var m := fposmod(TAU * days / period + start, TAU)
		var e := m
		for _i in 6:  # Newton's method on Kepler's equation
			e -= (e - ecc * sin(e) - m) / (1.0 - ecc * cos(e))
		return orbit_point(e)

# --- shared with physics and water ---
## Now: xyz = direction to the body (planet frame), w = its high tide (m).
static var tides: Array[Vector4] = []
## Now: direction to the star, and its half width in the sky (radians).
static var star_now := Vector3.RIGHT
static var star_half_width := 0.014
## Now: xyz = where each moon is (planet frame), w = its radius (m). For eclipses.
static var moon_balls: Array[Vector4] = []

## Sky clock in planet days since the start.
var time_days := 0.0
var speed := 1.0
var day_seconds := 43200.0
var year_days := 100.0
var axis_tilt := 0.0

var moons: Array[Moon] = []
var star_dir := Vector3.RIGHT  # planet frame
var spin_step := 0.0           # how much the planet turned last frame (radians)
var label: Label
var planet: Planet

var _spin := 0.0
var _star: MeshInstance3D
var _star_size := 0.0          # half its width in the sky (radians)
var _sun_light: DirectionalLight3D
var _moon_light: DirectionalLight3D
var _env: Environment
var _sky_mat: ShaderMaterial
var _moon_mat: ShaderMaterial
var _orbits: Node3D
var _show_orbits := true
static var _eclipses_on := true


func _init() -> void:
	name = "Sky"
	process_priority = 10  # after the cameras moved
	# Moved every drawn frame, not every physics tick.
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	day_seconds = maxf(_t("day_hours", 12.0) * 3600.0, 1.0)
	year_days = maxf(_t("year_days", 100.0), 1.0)
	axis_tilt = deg_to_rad(_t("axis_tilt_deg", 10.0))
	time_days = _t("start_day", 0.0)
	speed = _t("speed", 1.0)
	_star_size = deg_to_rad(_t("star_size_deg", 1.6)) * 0.5
	star_half_width = _star_size
	_eclipses_on = Tuning.integer("sky", "eclipses", 1) == 1


func _ready() -> void:
	_build_environment()
	_build_star()
	_build_label()
	fit_planet()


static func _t(key: String, default: float) -> float:
	return Tuning.num("sky", key, default)


# ---------------------------------------------------------------- the numbers

## Moon 1's distance and period come from tuning.cfg; moon 2's period follows
## from Kepler's third law (further out = slower), like in a real system.
static func _read_moons() -> Array[Moon]:
	var out: Array[Moon] = []
	var r := Planet.radius
	for i in 2:
		var k := "moon%d_" % (i + 1)
		var m := Moon.new()
		m.name = "Moon%d" % (i + 1)
		m.distance = r * _t(k + "distance", [14.0, 22.0][i])
		m.size = r * _t(k + "size", [0.2, 0.11][i])
		m.mass = _t(k + "mass", [0.012, 0.004][i])
		m.ecc = clampf(_t(k + "eccentricity", 0.05), 0.0, 0.8)
		m.start = deg_to_rad(_t(k + "start_deg", [60.0, 200.0][i]))
		m.plane = Basis(Vector3.UP, i * 2.0) * Basis(Vector3.RIGHT, deg_to_rad(_t(k + "tilt_deg", [5.0, 12.0][i])))
		m.period = maxf(_t("moon1_period_days", 8.0), 0.01)
		if i > 0:
			m.period *= pow(m.distance / out[0].distance, 1.5)
		out.append(m)
	return out


## Average high tide per body (m): moon 1, moon 2, star. Tide force goes with
## mass / distance^3, and by Kepler that equals mass share / period^2 (for the
## star: 1 / year^2). The whole set is then scaled so moon 1 gives tide_height_m,
## because on a planet this small true tides are under a hundredth of a millimetre.
static func _tide_heights(p_moons: Array[Moon]) -> PackedFloat32Array:
	var one := p_moons[0].mass / pow(p_moons[0].period, 2.0)
	var k := _t("tide_height_m", 0.6) / maxf(one, 1.0e-12)
	var out := PackedFloat32Array()
	for m in p_moons:
		out.append(k * m.mass / pow(m.period, 2.0))
	out.append(k / pow(maxf(_t("year_days", 100.0), 1.0), 2.0))
	return out


## The highest the sea can ever get (everything lined up, moons at their closest).
static func max_tide() -> float:
	var ms := _read_moons()
	var h := _tide_heights(ms)
	return h[0] / pow(1.0 - ms[0].ecc, 3.0) + h[1] / pow(1.0 - ms[1].ecc, 3.0) + h[2]


# ---------------------------------------------------------------- forces

## Height of the sea above its average level at a position (metres).
static func tide_at(pos: Vector3) -> float:
	var n := pos.normalized()
	var h := 0.0
	for t in tides:
		var c := n.dot(Vector3(t.x, t.y, t.z))
		h += t.w * (1.5 * c * c - 0.5)
	return h


## Pull of the moons and the star at a position (m/s^2). Only the difference with
## the pull on the planet itself counts, because they all fall together. It is
## exactly the force that holds the sea up at tide_at().
static func pull_at(pos: Vector3) -> Vector3:
	var a := Vector3.ZERO
	for t in tides:
		var d := Vector3(t.x, t.y, t.z)
		a += (3.0 * pos.dot(d) * d - pos) * t.w
	return a * Planet.surface_gravity / (Planet.radius * Planet.radius)


## Everything that pulls on a thing: planet + moons + star.
static func gravity_at(pos: Vector3) -> Vector3:
	return Planet.gravity_at(pos) + pull_at(pos)


# ---------------------------------------------------------------- eclipses

## Share of the star's disc that the moons cover, seen from a position (0..1). The
## moons are close, so an eclipse is a spot of shadow that crosses only part of the planet.
static func eclipse_at(pos: Vector3) -> float:
	if not _eclipses_on:
		return 0.0
	var covered := 0.0
	for m in moon_balls:
		var to := Vector3(m.x, m.y, m.z) - pos
		if to.dot(star_now) > 0.0:
			covered += _overlap(star_half_width, asin(clampf(m.w / to.length(), 0.0, 1.0)), to.angle_to(star_now))
	return minf(covered, 1.0)


## How much of a disc with radius a is behind a disc with radius b, d apart.
static func _overlap(a: float, b: float, d: float) -> float:
	if d >= a + b:
		return 0.0
	if d <= absf(a - b):
		return 1.0 if b >= a else b * b / (a * a)
	var x := acos(clampf((d * d + a * a - b * b) / (2.0 * d * a), -1.0, 1.0))
	var y := acos(clampf((d * d + b * b - a * a) / (2.0 * d * b), -1.0, 1.0))
	return (a * a * (x - sin(x) * cos(x)) + b * b * (y - sin(y) * cos(y))) / (PI * a * a)


## How deep a moon is in the planet's shadow (0..1): a lunar eclipse.
func _moon_in_shadow(m: Moon) -> float:
	if not _eclipses_on or m.pos.dot(star_dir) > 0.0:
		return 0.0
	var off := (m.pos - star_dir * m.pos.dot(star_dir)).length()
	return 1.0 - smoothstep(Planet.radius - m.size, Planet.radius + m.size, off)


func _physics_process(_delta: float) -> void:
	# Loose objects get the planet's pull from its gravity area; add the sky's.
	for o in SandboxPhysics.objects:
		# Only things that are moving. The pull is about a ten-millionth of the
		# planet's, and pushing on a resting stone every step kept it from ever
		# falling asleep.
		if is_instance_valid(o) and not o.freeze and not o.sleeping and o.linear_velocity.length_squared() > 0.0025:
			o.apply_central_force(pull_at(o.global_position) * o.mass)


# ---------------------------------------------------------------- the clock

func _process(delta: float) -> void:
	time_days += delta * speed / day_seconds
	update_sky()


## Puts everything where it belongs at time_days.
func update_sky() -> void:
	var before := _spin
	_spin = _spin_at(time_days)
	spin_step = wrapf(_spin - before, -PI, PI)
	var to_planet := Basis(Vector3.UP, -_spin) * Basis(Vector3.RIGHT, axis_tilt)
	star_dir = star_dir_at(time_days)
	star_now = star_dir
	moon_balls.clear()
	var h := _tide_heights(moons)
	tides.clear()
	for i in moons.size():
		var m := moons[i]
		m.pos = to_planet * m.at_time(time_days)
		var d := m.pos.normalized()
		moon_balls.append(Vector4(m.pos.x, m.pos.y, m.pos.z, m.size))
		tides.append(Vector4(d.x, d.y, d.z, h[i] * pow(m.distance / m.pos.length(), 3.0)))
	tides.append(Vector4(star_dir.x, star_dir.y, star_dir.z, h[2]))
	if is_inside_tree() and _star:
		_draw_sky(to_planet)


## How far the planet has turned. One extra turn per year, so noon to noon is
## exactly one day.
func _spin_at(days: float) -> float:
	return TAU * fposmod(days * (1.0 + 1.0 / year_days), 1.0)


## Direction to the star (planet frame) at any moment.
func star_dir_at(days: float) -> Vector3:
	var season := TAU * fposmod(days / year_days, 1.0)
	return Basis(Vector3.UP, -_spin_at(days)) * Basis(Vector3.RIGHT, axis_tilt) * Vector3(cos(season), 0.0, -sin(season))


## Time of day at a position: 0 = midnight, 0.5 = noon.
func day_fraction_at(pos: Vector3) -> float:
	var here := atan2(-pos.z, pos.x)
	var star := atan2(-star_dir.z, star_dir.x)
	return fposmod(0.5 + (here - star) / TAU, 1.0)


## Moves the clock forward until it is this time of day at a position.
func set_time_of_day(pos: Vector3, fraction: float) -> void:
	time_days += fposmod(fraction - day_fraction_at(pos), 1.0)
	update_sky()


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.physical_keycode:
		KEY_PERIOD:
			for s in SPEEDS:
				if s > speed:
					speed = s
					break
		KEY_COMMA:
			for i in range(SPEEDS.size() - 1, -1, -1):
				if SPEEDS[i] < speed:
					speed = SPEEDS[i]
					break
		KEY_SLASH:
			speed = 1.0
		KEY_O:
			_show_orbits = not _show_orbits


# ---------------------------------------------------------------- the picture

func _build_environment() -> void:
	_sky_mat = ShaderMaterial.new()
	_sky_mat.shader = load("res://sky/sky.gdshader")
	var sky := Sky.new()
	sky.sky_material = _sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_32
	_env = Environment.new()
	_env.background_mode = Environment.BG_SKY
	_env.sky = sky
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	_env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var we := WorldEnvironment.new()
	we.environment = _env
	add_child(we)

	_sun_light = DirectionalLight3D.new()
	_sun_light.name = "Sun"
	_sun_light.light_color = Color(1.0, 0.88, 0.72)  # orange dwarf
	_sun_light.shadow_enabled = true
	_sun_light.directional_shadow_max_distance = 400.0
	add_child(_sun_light)
	_moon_light = DirectionalLight3D.new()
	_moon_light.name = "MoonLight"
	_moon_light.light_color = Color(0.65, 0.75, 1.0)
	_moon_light.light_specular = 0.2
	add_child(_moon_light)


## (Re)builds the moons for the planet's current size. Call it after a planet is
## built or loaded: moon sizes and distances are counted in planet radii.
func fit_planet() -> void:
	for m in moons:
		m.node.queue_free()
	if _orbits:
		_orbits.queue_free()
	moons = _read_moons()
	_build_moons()
	update_sky()


## Farthest point of the moon orbits from anywhere on the planet, with some room (m).
func view_range() -> float:
	var out := 0.0
	for m in moons:
		out = maxf(out, m.distance * (1.0 + m.ecc) + m.size)
	return (out + Planet.radius) * 1.15


func _build_star() -> void:
	_star = MeshInstance3D.new()
	_star.name = "Star"
	var ball := SphereMesh.new()
	ball.radius = 1.0
	ball.height = 2.0
	var glow := StandardMaterial3D.new()
	glow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glow.albedo_color = Color(1.0, 0.72, 0.38)
	glow.emission_enabled = true
	glow.emission = Color(1.0, 0.55, 0.2)
	glow.emission_energy_multiplier = 1.5
	ball.material = glow
	_star.mesh = ball
	_star.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_star)


func _build_moons() -> void:
	_moon_mat = ShaderMaterial.new()
	_moon_mat.shader = load("res://sky/moon.gdshader")
	var tints := [Color(0.62, 0.60, 0.57), Color(0.60, 0.46, 0.38)]
	_orbits = Node3D.new()
	_orbits.name = "Orbits"
	add_child(_orbits)
	for i in moons.size():
		var m := moons[i]
		m.node = MeshInstance3D.new()
		m.node.name = m.name
		m.node.mesh = _moon_mesh(i + 1, tints[i])
		m.node.material_override = _moon_mat
		m.node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(m.node)
		_orbits.add_child(_orbit_line(m, tints[i]))


## A plain low-poly ball with a few dents and dark patches. Radius 1.
func _moon_mesh(p_seed: int, tint: Color) -> ArrayMesh:
	var ico := Planet.icosphere(3)
	var noise := FastNoiseLite.new()
	noise.seed = p_seed
	noise.frequency = 1.3
	var verts: PackedVector3Array = ico[0]
	for i in verts.size():
		verts[i] *= 1.0 + 0.06 * noise.get_noise_3dv(verts[i])
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var f: PackedInt32Array = ico[1]
	for i in range(0, f.size(), 3):
		var a := verts[f[i]]
		var b := verts[f[i + 1]]
		var c := verts[f[i + 2]]
		var n := (b - a).cross(c - a).normalized()
		var corners := [a, c, b]  # Godot draws the clockwise side
		if n.dot(a) < 0.0:
			n = -n
			corners = [a, b, c]
		var shade := 0.85 + 0.5 * noise.get_noise_3dv((a + b + c) * 0.6)
		st.set_color((tint * shade).srgb_to_linear())
		st.set_normal(n)
		for v in corners:
			st.add_vertex(v)
	return st.commit()


func _orbit_line(m: Moon, tint: Color) -> MeshInstance3D:
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	for i in 257:
		im.surface_add_vertex(m.orbit_point(TAU * i / 256.0))
	im.surface_end()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(tint.lightened(0.3), 0.5)
	var mi := MeshInstance3D.new()
	mi.mesh = im
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _build_label() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	label = Label.new()
	label.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 12)
	label.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	label.add_theme_color_override("font_color", Color(1.0, 0.92, 0.8))
	label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.85))
	layer.add_child(label)


func _draw_sky(to_planet: Basis) -> void:
	var cam := get_viewport().get_camera_3d()
	var eye := cam.global_position if cam else Vector3.UP * Planet.radius * 3.0
	var far := cam.far if cam else 40000.0
	var up := Planet.up_at(eye)
	var alt := eye.length() - Planet.radius
	var air := 1.0 - smoothstep(0.05, 0.7, alt / Planet.radius)
	var sun_el := star_dir.dot(up)

	# The star is so far away that only its direction and width matter: draw it
	# just inside the camera's view limit, behind the moons.
	var star_d := far * 0.95
	_star.global_transform = Transform3D(Basis().scaled(Vector3.ONE * star_d * tan(_star_size)), eye + star_dir * star_d)
	for m in moons:
		# Like our Moon, the same side always faces the planet.
		var b := Basis.looking_at(-m.pos, Vector3.UP).scaled(Vector3.ONE * m.size)
		# Moons beyond the camera's view limit are drawn nearer and just as much
		# smaller. Looks identical, and works for any planet size.
		var d := eye.distance_to(m.pos)
		var shown := minf(d, far * (0.85 + 0.08 * d / (d + Planet.radius * 20.0)))
		m.node.set_instance_shader_parameter("in_shadow", _moon_in_shadow(m))
		m.node.global_transform = Transform3D(b.scaled(Vector3.ONE * (shown / d)), eye + (m.pos - eye) * (shown / d))
	_orbits.basis = to_planet
	_orbits.visible = _show_orbits and alt > Planet.radius

	# On the ground the light must die when the star sets: shadows only reach
	# 400 m, so without this the star would shine straight through the planet.
	var day := smoothstep(-0.08, 0.1, sun_el)
	_sun_light.basis = _facing(-star_dir)
	# Clouds and eclipses dim the light where the camera is, not the view from space.
	var eclipse := eclipse_at(eye) * air
	var cloud := Weather.cloud_at(eye) * air
	_sun_light.light_energy = 1.15 * lerpf(1.0, day, air) * (1.0 - 0.75 * cloud) * (1.0 - 0.985 * eclipse)
	_sun_light.visible = _sun_light.light_energy > 0.001
	var bright: Moon = moons[0]
	var moon_dir := bright.pos.normalized()
	var full := 0.5 - 0.5 * moon_dir.dot(star_dir)  # 1 = full moon
	_moon_light.basis = _facing(-moon_dir)
	_moon_light.light_energy = 0.16 * full * smoothstep(-0.05, 0.15, moon_dir.dot(up)) * air * (1.0 - day) \
			* (1.0 - 0.7 * cloud) * (1.0 - 0.95 * _moon_in_shadow(bright))
	_moon_light.visible = _moon_light.light_energy > 0.001
	var lit := day * (1.0 - 0.85 * eclipse)   # an eclipse is a short dusk
	_env.ambient_light_color = Color(0.30, 0.38, 0.62).lerp(Color(0.55, 0.62, 0.75), lit * air)
	_env.ambient_light_energy = lerpf(0.12, lerpf(0.13, 0.4, lit), air) * (1.0 - 0.25 * cloud)

	for mat in [_sky_mat, _moon_mat]:
		mat.set_shader_parameter("sun_dir", star_dir)
		mat.set_shader_parameter("up_dir", up)
		mat.set_shader_parameter("air", air)
		mat.set_shader_parameter("eclipse", eclipse)
		mat.set_shader_parameter("overcast", cloud)
	_sky_mat.set_shader_parameter("to_space", to_planet.inverse())
	if planet:
		planet.set_tide(tides)
	if label.visible:
		label.text = _status(eye)


func _facing(dir: Vector3) -> Basis:
	return Basis.looking_at(dir, Vector3.UP if absf(dir.y) < 0.99 else Vector3.RIGHT)


func _status(eye: Vector3) -> String:
	var minutes := int(day_fraction_at(eye) * day_seconds / 60.0)
	var season: String = SEASONS[int(fposmod(time_days / year_days, 1.0) * 4.0) % 4]
	var pace := "paused" if speed == 0.0 else "x%d" % int(speed)
	var dark := eclipse_at(eye) if star_dir.dot(Planet.up_at(eye)) > 0.0 else 0.0
	var extra := "\nECLIPSE: %d%% of the star is covered" % int(dark * 100.0) if dark > 0.01 else ""
	if Weather.now and Weather.now.on:
		extra += "\n" + Weather.now.describe(eye)
	return "Day %d, %s in the north\nLocal time %d:%02d of %d:00\nTide here %+.2f m\nSky speed %s   ( , slower  . faster  / normal )" % [
			int(time_days) + 1, season, minutes / 60, minutes % 60, int(day_seconds / 3600.0), tide_at(eye), pace] + extra
