class_name Climate
extends RefCounted
## How warm the air and the water are at a point on the planet, right now.
##
## Worked out from the place and the clock alone (latitude, height above the sea,
## season, time of day, the desert), so it fits any planet size and costs almost nothing.
## start() plugs it into the sandbox physics, so loose things cool down at night too.
##
## Wind, rain and clouds come from the weather. Until weather exists (or when it is
## switched off) the three providers are empty: calm, dry and a clear sky.
##
## All numbers are in tuning.cfg, [air].

## Callable(pos: Vector3) -> Vector3. Wind at a point (m/s).
static var wind_provider: Callable = Callable()
## Callable(pos: Vector3) -> float. Rain falling on a point (mm per hour).
static var rain_provider: Callable = Callable()
## Callable(pos: Vector3) -> float. Starlight reaching a point, 0..1 (night, clouds, eclipses).
static var sun_provider: Callable = Callable()

static var _planet: Planet
static var _sky: SkySystem
static var _fires: Array = []
static var _fires_frame := -1000000


static func start(planet: Planet, sky: SkySystem) -> void:
	_planet = planet
	_sky = sky
	if Tuning.integer("realism", "cold_and_wet", 1) == 1:
		SandboxPhysics.ambient_temp_provider = air_temp_at


static func _t(key: String, default: float) -> float:
	return Tuning.num("air", key, default)


static func wind_at(pos: Vector3) -> Vector3:
	return wind_provider.call(pos) if wind_provider.is_valid() else Vector3.ZERO


static func rain_at(pos: Vector3) -> float:
	return rain_provider.call(pos) if rain_provider.is_valid() else 0.0


static func sun_at(pos: Vector3) -> float:
	return sun_provider.call(pos) if sun_provider.is_valid() else _clear_sun(pos)


## Starlight with no clouds: 0 at night, 1 with the star high in the sky.
static func _clear_sun(pos: Vector3) -> float:
	if not is_instance_valid(_sky):
		return 0.0
	return clampf(pos.normalized().dot(_sky.star_dir) * 1.5, 0.0, 1.0)


## Average over a day at sea level (deg C): latitude and season.
static func _sea_level_mean(up: Vector3) -> float:
	var lat := asin(clampf(up.y, -1.0, 1.0)) / (PI * 0.5)   # -1 south pole .. 1 north pole
	var mean := lerpf(_t("equator_c", 28.0), _t("pole_c", 8.0), pow(absf(lat), 1.3))
	var tilt := sin(_sky.axis_tilt)
	if tilt > 0.001:
		mean += _t("season_swing_c", 7.0) * lat * clampf(_sky.star_dir.y / tilt, -1.0, 1.0)
	return mean


## Air temperature (deg C).
static func air_temp_at(pos: Vector3) -> float:
	if not is_instance_valid(_sky):
		return float(SandboxPhysics.t("world", "ambient_temp", 15.0))
	var up := pos.normalized()
	var peak := Tuning.num("terrain", "mountain_height_m", 120.0) + Tuning.num("terrain", "peak_extra_height_m", 90.0)
	var high := maxf(0.0, pos.length() - Planet.radius) / maxf(peak, 1.0)
	var temp := _sea_level_mean(up) - _t("peak_colder_c", 32.0) * high
	# Warmest a while after noon, coldest just before the morning. Dry desert air
	# can't hold on to the heat, so days are hotter and nights much colder there.
	var swing := lerpf(_t("day_swing_c", 4.0), _t("desert_day_swing_c", 14.0), _desert(up))
	temp += swing * cos(TAU * (_sky.day_fraction_at(pos) - 0.6))
	if sun_provider.is_valid():
		temp -= _t("shade_colder_c", 4.0) * maxf(0.0, _clear_sun(pos) - sun_at(pos))
	return temp


## 1 in the middle of the desert continent, 0 at its coast and everywhere else.
static func _desert(up: Vector3) -> float:
	if not is_instance_valid(_planet) or _planet._desert_centre == Vector3.ZERO:
		return 0.0
	if Tuning.num("surface", "desert_share_of_land", 0.04) <= 0.0:
		return 0.0
	var reach := deg_to_rad(Tuning.num("desert", "continent_radius_deg", 21.0))
	return 1.0 - smoothstep(reach * 0.5, reach, up.angle_to(_planet._desert_centre))


## Sea, lake and river temperature: follows the season, not the time of day.
static func water_temp_at(pos: Vector3) -> float:
	if not is_instance_valid(_sky):
		return float(SandboxPhysics.t("world", "ambient_temp", 15.0))
	return maxf(1.0, _sea_level_mean(pos.normalized()) - _t("water_colder_c", 2.0))


## Extra warmth (deg C) from flames near a point.
static func fire_warmth_at(pos: Vector3) -> float:
	# One shared list of burning things, so many bodies don't each search everything.
	var now := Engine.get_physics_frames()
	if now - _fires_frame > 15 or now < _fires_frame:
		_fires_frame = now
		_fires = SandboxPhysics.objects.filter(func(o): return is_instance_valid(o) and o.burning)
	var reach := _t("fire_reach_m", 4.0)
	var sum := 0.0
	for o in _fires:
		if not is_instance_valid(o) or not o.burning:
			continue
		var d: float = o.global_position.distance_to(pos)
		if d < reach:
			sum += pow(1.0 - d / reach, 2.0) * clampf(pow(o.mass, 1.0 / 3.0), 0.1, 2.0)
	return minf(sum * _t("fire_warmth_c", 30.0), _t("fire_warmth_max_c", 25.0))
