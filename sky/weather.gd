class_name Weather
extends Node
## Wind, clouds, rain, wet ground, river levels, fog and thunderstorms.
##
## HOW IT WORKS: the whole planet is covered by one coarse map (72 x 36 patches),
## whatever its size. Every 15 minutes of sky time each patch gets new weather:
##   - Slowly drifting, ever-changing patches of damp air (noise). Wind blows in belts
##     like on Earth and swirls around the damp patches.
##   - Rainforests make the air damper, the desert dries it. Air pushed up a mountain
##     rains out, so the far side stays drier.
##   - Damp air makes clouds, very damp air rains. Rain soaks the ground and fills
##     rivers; the water moves on downhill, so a river far away rises later.
##   - Sun and wind dry the ground. Damp, calm nights make fog, the morning sun
##     burns it off. The dampest places get thunderstorms.
## There is no air or fluid simulation, so it costs next to nothing, also in
## fast-forward. The weather follows from the sky clock and the planet's seed: the same
## day always has the same weather, so nothing needs saving.
##
## Anyone can ask (static, safe when there is no weather: calm, dry and clear):
##   Weather.wind_at(pos), rain_at(pos), rain_on(pos, space), ground_wet_at(pos),
##   cloud_at(pos), fog_at(pos), sight_share_at(pos), sun_at(pos), river_rise_at(pos, level)
##
##   J ... try the weather: real / clear / rain / storm / fog
##
## Numbers and an on/off switch for each part: tuning.cfg, [weather].

signal lightning(pos: Vector3, hit_tree: bool)

const W := 72
const H := 36
const STEPS_PER_DAY := 48        # one step = 15 minutes of a 12 hour day
const SPIN_UP_DAYS := 4          # older rain than this no longer matters
const MAX_WIND := 24.0           # m/s, before gusts
const TRY := ["real", "clear", "rain", "storm", "fog"]

static var now: Weather = null   ## the running weather, if any

var sky: SkySystem
var planet: Planet
var physics_world: PhysicsSandboxWorld

# --- the map, two moments that lookups blend between ---
# air: r cloud 0..1, g rain mm/h, b ground wetness 0..1, a river rise (m)
# more: r fog 0..1, g thunderstorm 0..1
var _air: Array[PackedColorArray] = [PackedColorArray(), PackedColorArray()]
var _more: Array[PackedColorArray] = [PackedColorArray(), PackedColorArray()]
var _wind: Array[PackedVector3Array] = [PackedVector3Array(), PackedVector3Array()]
var _step := -1000000            # which step moment 0 is; moment 1 is the next one
var _blend := 0.0
var _water := PackedFloat32Array()   # rain on its way to the sea (mm over the patch)
var _usual := PackedFloat32Array()   # the same on an average day
var maps_changed := 0            # counts up when the map changes (for the picture)

# --- the step being worked out, a few rows per frame ---
var _row := 0
var _damp := PackedFloat32Array()
var _new_air := PackedColorArray()
var _new_more := PackedColorArray()
var _new_wind := PackedVector3Array()
var _new_water := PackedFloat32Array()

# --- what the planet is like below each patch ---
var _dir := PackedVector3Array()
var _east := PackedVector3Array()
var _north := PackedVector3Array()
var _land_damp := PackedFloat32Array()
var _slope := PackedVector2Array()   # uphill (east, north), 1 = steep on the planet's scale
var _down := PackedInt32Array()      # the patch its water runs to, -1 = the sea

var _noise_a := FastNoiseLite.new()
var _noise_b := FastNoiseLite.new()
var _tried := 0
var _tile_slots := {}
var _bolt_count := 0

var on := true
var _wind_on := true
var _rain_on := true
var _rivers_on := true
var _fog_on := false
var _lightning_on := false
var _floods_on := false
var _wind_speed := 5.0
var _max_rain := 40.0
var _dampness := 0.0
var _low := 0.4
var _high := 0.5


func _init() -> void:
	name = "Weather"
	process_priority = 5   # before the sky draws itself
	on = _sw("enabled", 1)
	_wind_on = on and _sw("wind", 1)
	_rain_on = on and _sw("rain", 1)
	_rivers_on = _rain_on and _sw("rivers", 1)
	_fog_on = on and _sw("fog", 0)
	_lightning_on = _rain_on and _sw("lightning", 0)
	_floods_on = _rivers_on and _sw("floods", 0)
	_wind_speed = _t("wind_speed", 5.0)
	_max_rain = _t("max_rain_mm_h", 40.0)
	_dampness = _t("dampness", 0.0)
	_low = _t("river_low_m", 0.4)
	_high = highest_rise()
	for n: FastNoiseLite in [_noise_a, _noise_b]:
		n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n.fractal_octaves = 2
		n.frequency = 1.0
	_build_patches()


static func _sw(key: String, default: int) -> bool:
	return Tuning.integer("weather", key, default) == 1


static func _t(key: String, default: float) -> float:
	return Tuning.num("weather", key, default)


func _enter_tree() -> void:
	if not on:
		return   # switched off: everyone gets calm, dry and clear
	now = self
	SandboxPhysics.wetness_provider = _wetness_for_things
	SandboxPhysics.wind_provider = Weather.wind_at
	_tell_climate(Weather.wind_at, Weather.rain_at, Weather.sun_at)


func _exit_tree() -> void:
	if now == self:
		now = null
		SandboxPhysics.wetness_provider = Callable()
		SandboxPhysics.wind_provider = Callable()
		_tell_climate(Callable(), Callable(), Callable())


## The air temperature (sky/climate.gd) and the bodies' cold and wet use these.
static func _tell_climate(wind: Callable, rain: Callable, sun: Callable) -> void:
	if ResourceLoader.exists("res://sky/climate.gd"):
		var c: Object = load("res://sky/climate.gd")
		c.set("wind_provider", wind)
		c.set("rain_provider", rain)
		c.set("sun_provider", sun)


# ================================================================ asking

## Wind (m/s), flat along the ground, pointing where the air goes. Gusts included.
static func wind_at(pos: Vector3) -> Vector3:
	return now._wind_here(pos) if now else Vector3.ZERO


## Rain falling from the sky here (mm per hour, 0 to about 40).
static func rain_at(pos: Vector3) -> float:
	return now._read(now._air, pos).g if now else 0.0


## Same, but 0 with something solid overhead (a rock, a roof, a cave).
static func rain_on(pos: Vector3, space: PhysicsDirectSpaceState3D) -> float:
	var r := rain_at(pos)
	if r < 0.05 or space == null:
		return r
	var up := Planet.up_at(pos)
	var q := PhysicsRayQueryParameters3D.create(pos + up * 0.05, pos + up * 40.0,
			Planet.TERRAIN_LAYER | Planet.OBJECT_LAYER)
	return r if space.intersect_ray(q).is_empty() else 0.0


## How wet the ground is, 0 (bone dry) to 1 (puddles).
static func ground_wet_at(pos: Vector3) -> float:
	return now._read(now._air, pos).b if now else 0.0


static func cloud_at(pos: Vector3) -> float:
	return now._read(now._air, pos).r if now else 0.0


static func fog_at(pos: Vector3) -> float:
	return now._read(now._more, pos).r if now else 0.0


static func storm_at(pos: Vector3) -> float:
	return now._read(now._more, pos).g if now else 0.0


## How much of a clear day's eyesight is left (1 = all of it). Fog and heavy rain.
static func sight_share_at(pos: Vector3) -> float:
	if now == null:
		return 1.0
	return clampf(1.0 - 0.75 * fog_at(pos) - 0.3 * rain_at(pos) / now._max_rain, 0.15, 1.0)


## How much of the star's light gets through the clouds and past the moons (0..1),
## whatever the time of day.
static func clear_share_at(pos: Vector3) -> float:
	return (1.0 - 0.7 * cloud_at(pos)) * (1.0 - SkySystem.eclipse_at(pos))


## Starlight reaching the ground: 0 at night, 1 on a clear day.
static func sun_at(pos: Vector3) -> float:
	return clampf(SkySystem.star_now.dot(Planet.up_at(pos)) * 1.5, 0.0, 1.0) * clear_share_at(pos)


## How much higher (+) or lower (-) than normal a river is here (m). `level` = the
## height of its water above the sea; near the sea the change fades out.
static func river_rise_at(pos: Vector3, level: float) -> float:
	if now == null or level <= 0.0:
		return 0.0
	return now._read(now._air, pos).a * smoothstep(0.0, 1.5, level)


## The most a river can ever rise (m), with the switches as they are in tuning.cfg.
static func highest_rise() -> float:
	if not (_sw("enabled", 1) and _sw("rain", 1) and _sw("rivers", 1)):
		return 0.0
	return _t("flood_high_m", 1.6) if _sw("floods", 0) else _t("river_high_m", 0.5)


## The two map positions around a point, with weights: [column, row, fx, fy].
static func map_uv(dir: Vector3) -> Vector2:
	return Vector2(atan2(-dir.z, dir.x) / TAU, acos(clampf(dir.y, -1.0, 1.0)) / PI)


## The map at a point, blended in space and time. The water shader does the same sum,
## so the river you see is the river you wade through.
func _read(map: Array[PackedColorArray], pos: Vector3) -> Color:
	if _step < 0 or pos == Vector3.ZERO:
		return Color(0, 0, 0, 0)
	if _tried > 0:
		return _forced(map == _air)
	var uv := map_uv(pos.normalized())
	var x := fposmod(uv.x, 1.0) * W - 0.5
	var y := clampf(uv.y * H - 0.5, 0.0, H - 1.0)
	var x0 := floori(x)
	var y0 := mini(int(y), H - 2)
	var fx := x - x0
	var fy := y - y0
	x0 = posmod(x0, W)
	var x1 := (x0 + 1) % W
	var a := y0 * W
	var b := a + W
	var m0 := map[0]
	var m1 := map[1]
	return m0[a + x0].lerp(m0[a + x1], fx).lerp(m0[b + x0].lerp(m0[b + x1], fx), fy).lerp(
			m1[a + x0].lerp(m1[a + x1], fx).lerp(m1[b + x0].lerp(m1[b + x1], fx), fy), _blend)


func _wind_here(pos: Vector3) -> Vector3:
	if _step < 0 or not _wind_on or pos == Vector3.ZERO:
		return Vector3.ZERO
	var up := pos.normalized()
	var uv := map_uv(up)
	var x := fposmod(uv.x, 1.0) * W - 0.5
	var y := clampf(uv.y * H - 0.5, 0.0, H - 1.0)
	var x0 := floori(x)
	var y0 := mini(int(y), H - 2)
	var fx := x - x0
	var fy := y - y0
	x0 = posmod(x0, W)
	var x1 := (x0 + 1) % W
	var a := y0 * W
	var b := a + W
	var m0 := _wind[0]
	var m1 := _wind[1]
	var v := m0[a + x0].lerp(m0[a + x1], fx).lerp(m0[b + x0].lerp(m0[b + x1], fx), fy).lerp(
			m1[a + x0].lerp(m1[a + x1], fx).lerp(m1[b + x0].lerp(m1[b + x1], fx), fy), _blend)
	if _tried == 1 or _tried == 4:
		v *= 0.3
	elif _tried == 3:
		v = v.normalized() * _wind_speed * 3.0
	# Gusts: waves of stronger air that travel with the wind.
	var s := sky.time_days * sky.day_seconds if sky else 0.0
	var ph := pos.dot(v) / maxf(v.length(), 0.1) * 0.05
	var gust := 0.28 * sin(ph - s * 0.35) + 0.17 * sin(ph * 2.7 - s * 0.93 + pos.y * 0.03)
	v *= 1.0 + gust
	return v - up * v.dot(up)


## What the J key shows instead of the real weather.
func _forced(air: bool) -> Color:
	match _tried:
		1: return Color(0.05, 0.0, 0.0, -_low * 0.5) if air else Color(0, 0, 0, 0)
		2: return Color(0.9, 8.0, 0.7, minf(0.3, _high)) if air else Color(0, 0, 0, 0)
		3: return Color(1.0, _max_rain, 1.0, _high) if air else Color(0, 1.0, 0, 0)
		_: return Color(0.5, 0.0, 0.4, 0.0) if air else Color(1.0, 0, 0, 0)


## 0..1 for the sandbox physics: soaks loose things and puts out fires.
func _wetness_for_things(pos: Vector3) -> float:
	if planet and planet.has_method("water_at"):
		if planet.water_at(pos)["depth"] > 0.0:
			return 1.0
	var r := rain_at(pos)
	if r < 0.05:
		return 0.0
	return clampf(rain_on(pos, planet.get_world_3d().direct_space_state if planet else null) / 10.0, 0.0, 0.9)


# ================================================================ the patches

func _build_patches() -> void:
	var n := W * H
	_dir.resize(n)
	_east.resize(n)
	_north.resize(n)
	_land_damp.resize(n)
	_slope.resize(n)
	_down.resize(n)
	_down.fill(-1)
	_water.resize(n)
	_usual.resize(n)
	_usual.fill(1.0)
	_damp.resize(n)
	for j in H:
		var th := PI * (j + 0.5) / H
		for i in W:
			var lon := TAU * (i + 0.5) / W
			var d := Vector3(sin(th) * cos(lon), cos(th), -sin(th) * sin(lon))
			_dir[j * W + i] = d
			_east[j * W + i] = Vector3.UP.cross(d).normalized()
			_north[j * W + i] = d.cross(_east[j * W + i])
	for k in 2:
		_air[k].resize(n)
		_more[k].resize(n)
		_wind[k].resize(n)


## Call after a planet is built or loaded. Looks at some of its ground to learn where
## the forests, the desert and the mountains are, then works out today's weather.
func fit_planet(p_seed: int) -> void:
	_noise_a.seed = p_seed + 101
	_noise_b.seed = p_seed + 202
	var h := PackedFloat32Array()
	h.resize(W * H)
	_land_damp.fill(0.0)
	_down.fill(-1)
	if planet:
		_look_at_ground(h)
	_learn_slopes(h)
	_learn_usual_rivers()
	restart()


func _look_at_ground(h: PackedFloat32Array) -> void:
	# How damp each kind of land keeps the air. Index = Planet.Biome.
	var B := Planet.Biome
	var damp := PackedFloat32Array()
	damp.resize(B.size())
	damp[B.JUNGLE] = 0.12
	damp[B.VOLCANO] = 0.08
	damp[B.FUNGI] = 0.06
	damp[B.COLD_FOREST] = 0.04
	damp[B.CACTUS] = -0.16
	damp[B.DESERT] = -0.40
	var count := PackedInt32Array()
	count.resize(W * H)
	var faces := planet._faces.size() / 3
	# About 25 looks per patch are plenty; a step that shares no factor with the way
	# the faces are numbered spreads them evenly.
	var stride := maxi(1, faces / 65000) | 1
	for fi in range(0, faces, stride):
		var v := planet._faces[fi * 3]
		var c := _patch_of(planet._verts[v])
		h[c] += maxf(planet._vert_elev[v], 0.0)
		_land_damp[c] += damp[planet._face_biome[fi]]
		count[c] += 1
	for c in W * H:
		if count[c] > 0:
			h[c] /= count[c]
			_land_damp[c] /= count[c]


func _patch_of(dir: Vector3) -> int:
	var uv := map_uv(dir)
	return mini(int(uv.y * H), H - 1) * W + mini(int(fposmod(uv.x, 1.0) * W), W - 1)


func _learn_slopes(h: PackedFloat32Array) -> void:
	var top := 1.0
	for x in h:
		top = maxf(top, x)
	for j in H:
		for i in W:
			var c := j * W + i
			var e := h[j * W + (i + 1) % W] - h[j * W + (i + W - 1) % W]
			var n := h[maxi(j - 1, 0) * W + i] - h[mini(j + 1, H - 1) * W + i]
			_slope[c] = Vector2(e, n) / top
			if h[c] <= 0.0:
				continue   # all sea
			var low := h[c]
			for nb: int in [j * W + (i + 1) % W, j * W + (i + W - 1) % W,
					maxi(j - 1, 0) * W + i, mini(j + 1, H - 1) * W + i]:
				if h[nb] < low:
					low = h[nb]
					_down[c] = nb


## Lives through 40 days quickly (3-hour steps) to learn how much water each place
## usually has. Rivers are high or low compared with that.
func _learn_usual_rivers() -> void:
	if not _rivers_on:
		return
	_water.fill(0.0)
	_usual.fill(1.0)
	_air[1].fill(Color(0, 0, 0.3, 0))
	var sum := PackedFloat32Array()
	sum.resize(W * H)
	var n := 0
	_row = 0
	for k in range(-4 * STEPS_PER_DAY, 40 * STEPS_PER_DAY, 12):
		while not _work(k, 12):
			pass
		_swap(12)
		if k >= 0:
			n += 1
			for c in W * H:
				sum[c] += _water[c]
	for c in W * H:
		_usual[c] = maxf(sum[c] / n, 0.3)


# ================================================================ the weather itself

func _target() -> float:
	return (sky.time_days if sky else 0.0) * STEPS_PER_DAY


## Forget everything and work out the weather for the clock's time from the days before.
func restart() -> void:
	_step = -1000000
	_catch_up()


func _process(_delta: float) -> void:
	if on:
		_catch_up()
		if _lightning_on:
			_make_lightning()


func _catch_up() -> void:
	if not on:
		return
	var t := _target()
	var k := floori(t)
	if k < _step or k > _step + SPIN_UP_DAYS * STEPS_PER_DAY:
		# Jumped far (or back): start dry a few days earlier and live through them.
		_water.fill(0.0)
		for m in 2:
			_air[m].fill(Color(0, 0, 0.3, 0))
		_step = k - SPIN_UP_DAYS * STEPS_PER_DAY
		_row = 0
	while _step < k:
		# Far behind: hour-long steps. Close: the normal ones.
		var stride := 4 if k - _step > 12 else 1
		if stride > 1:
			_row = 0
		while not _work(_step + 1 + stride, stride):
			pass
		_swap(stride)
	# Work ahead a little every frame, so the next step is ready in time.
	if _row < 2 * H:
		_work(_step + 2, 1)
	_blend = clampf(t - _step, 0.0, 1.0)


func _swap(stride: int) -> void:
	_air[0] = _air[1]
	_more[0] = _more[1]
	_wind[0] = _wind[1]
	_air[1] = _new_air
	_more[1] = _new_more
	_wind[1] = _new_wind
	_water = _new_water
	_step += stride
	_row = 0
	maps_changed += 1


## Two rows of patches. True when the step is finished.
func _work(step: int, stride: int) -> bool:
	if _row == 0:
		_new_air = PackedColorArray()
		_new_air.resize(W * H)
		_new_more = PackedColorArray()
		_new_more.resize(W * H)
		_new_wind = PackedVector3Array()
		_new_wind.resize(W * H)
		_new_water = PackedFloat32Array()
		_new_water.resize(W * H)
	var days := float(step) / STEPS_PER_DAY
	for _i in 2:
		if _row < H:
			_damp_row(_row, days)
		elif _row < 2 * H:
			_weather_row(_row - H, days, float(stride) / STEPS_PER_DAY)
		_row += 1
	return _row >= 2 * H


## Damp air: two noises drifting opposite ways, so patches grow, merge and fade.
func _damp_row(j: int, days: float) -> void:
	var turn_a := Basis(Vector3.UP, -TAU * days / _t("drift_days", 7.0))
	var turn_b := Basis(Vector3.UP, TAU * days / 13.0)
	var off_a := Vector3(0.13, 0.31, -0.07) * days
	var off_b := Vector3(-0.23, 0.11, 0.17) * days + Vector3(40, 0, 0)
	for c in range(j * W, (j + 1) * W):
		var d := _dir[c]
		_damp[c] = _noise_a.get_noise_3dv(turn_a * d * 2.3 + off_a) * 0.65 \
				+ _noise_b.get_noise_3dv(turn_b * d * 3.6 + off_b) * 0.5


func _weather_row(j: int, days: float, dt: float) -> void:
	var th := PI * (j + 0.5) / H
	var lat := PI * 0.5 - th
	var ring := maxf(sin(th), 0.15)
	# Belts: trade winds blow west near the equator, further out it turns around.
	var belt := -cos(3.0 * lat)
	var to_equator := -signf(lat) * 0.35 * sin(minf(absf(lat) * 3.0, PI))
	var star := sky.star_dir_at(days) if sky else Vector3.RIGHT
	var old_air := _air[1]
	var up_row := maxi(j - 1, 0) * W
	var down_row := mini(j + 1, H - 1) * W
	for i in W:
		var c := j * W + i
		var de := (_damp[j * W + (i + 1) % W] - _damp[j * W + (i + W - 1) % W]) / ring
		var dn := _damp[up_row + i] - _damp[down_row + i]
		# Wind swirls around damp air, the other way round in the south.
		var spin := 4.5 * clampf(lat * 3.0, -1.0, 1.0)
		var e := belt + dn * spin
		var n := to_equator - de * spin
		var lift := clampf((e * _slope[c].x + n * _slope[c].y) * 0.8, -0.2, 0.25)
		var m := _damp[c] + _land_damp[c] + lift + _dampness
		var speed := _wind_speed * (0.7 + 1.6 * smoothstep(0.35, 0.65, m))
		var blow := (_east[c] * e + _north[c] * n) * speed
		var hard := maxf(blow.length(), 0.01)
		_new_wind[c] = blow * (MAX_WIND * tanh(hard / MAX_WIND) / hard)

		var sun := clampf(star.dot(_dir[c]) * 1.5, 0.0, 1.0)
		var cloud := smoothstep(-0.12, 0.38, m)
		# Warm afternoons push the damp air up: more showers and thunder.
		var showers := maxf(0.0, m + 0.06 * sun - 0.27)
		var rain := minf(showers * showers * 120.0 + showers * 1.5, _max_rain) if _rain_on else 0.0
		var storm := smoothstep(0.42, 0.6, m + 0.06 * sun) if _rain_on else 0.0

		# The ground soaks and dries. In days: a downpour wets it in minutes, a sunny
		# breezy day dries it, a cloudy one hardly.
		var wet := old_air[c].b
		var windy := sqrt(e * e + n * n)
		wet += (1.0 - wet) * (1.0 - exp(-rain * dt * 6.0))
		wet *= exp(-dt * (0.25 + 3.0 * sun * (1.0 - 0.8 * cloud) + 0.5 * windy))

		# Rivers: 12 hours x mm/h = mm of rain. Part of it runs off, faster on wet
		# ground, and moves on to the next patch downhill.
		var run := _water[c] + rain * dt * 12.0 * (0.2 + 0.5 * wet)
		var gone := run * (1.0 - exp(-dt * 2.2))
		_new_water[c] += run - gone
		if _down[c] >= 0:
			_new_water[_down[c]] += gone * 0.8
		var rise := 0.0
		if _rivers_on:
			# Compared with what is normal for this place.
			var share := _water[c] / _usual[c]
			rise = -_low * (1.0 - share) if share < 1.0 else _high * (1.0 - exp(0.2 * (1.0 - share)))
		_new_air[c] = Color(cloud, rain, wet, rise)

		var fog := 0.0
		if _fog_on:
			fog = smoothstep(0.25, 0.7, wet * 0.6 + m) * (1.0 - smoothstep(0.7, 1.5, windy)) \
					* (1.0 - smoothstep(-0.1, 0.35, star.dot(_dir[c]))) * (1.0 - smoothstep(1.0, 6.0, rain))
		_new_more[c] = Color(fog, storm, 0, 0)


# ================================================================ lightning

## Strikes only matter where someone can see them, so only the square kilometres
## around the camera and the agents get any. Which second and where they come follows
## from the clock.
func _make_lightning() -> void:
	if planet == null or planet.building or sky == null:
		return
	var slot := floori(sky.time_days * sky.day_seconds / 5.0)
	var tiles := {}
	for p in _watch_points():
		if p.length() < Planet.radius * 1.5:
			tiles[Vector3i((p / 1000.0).round())] = p
	var per_slot := _t("strikes_per_km2_hour", 25.0) * 5.0 / 3600.0
	for tile: Vector3i in tiles:
		if _tile_slots.get(tile, slot) == slot:
			_tile_slots[tile] = slot
			continue
		_tile_slots[tile] = slot
		var rng := RandomNumberGenerator.new()
		rng.seed = hash([tile, slot, _noise_a.seed])
		var near: Vector3 = tiles[tile]
		if rng.randf() < per_slot * storm_at(near):
			strike(_tallest_near(near, rng))
	if _tile_slots.size() > 500:
		_tile_slots.clear()


func _watch_points() -> Array[Vector3]:
	var out: Array[Vector3] = []
	var cam := get_viewport().get_camera_3d()
	if cam:
		out.append(cam.global_position)
	for n in get_tree().get_nodes_in_group("detail_watchers"):
		if n is Node3D:
			out.append(n.global_position)
	return out


## Lightning takes the highest thing around a random spot within 500 m:
## [where, is it a tree].
func _tallest_near(at: Vector3, rng: RandomNumberGenerator) -> Array:
	var up := Planet.up_at(at)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	var fwd := side.cross(up)
	var a := rng.randf() * TAU
	var mid := at + (side * cos(a) + fwd * sin(a)) * 500.0 * sqrt(rng.randf())
	var best := planet.surface_point(mid.normalized())
	for _i in 6:
		var p := planet.surface_point((mid + side * rng.randf_range(-40, 40) + fwd * rng.randf_range(-40, 40)).normalized())
		if p.length() > best.length():
			best = p
	var tree := false
	var top := best.length() + 2.0
	for p in planet.props_near(best, 25.0, ["tree", "pine", "jungle", "spruce", "birch", "emergent", "fungus"]):
		var xf: Transform3D = p["xf"]
		var tall: float = planet._meshes[p["type"]].get_aabb().end.y
		var tip := xf * Vector3(0, tall, 0)
		if tip.length() > top:
			top = tip.length()
			best = tip
			tree = true
	return [best, tree]


## One bolt. Heats what it hits (dry things catch fire), knocks burning branches off
## a tree, and hurts whoever stands right next to it.
func strike(target: Array) -> void:
	var at: Vector3 = target[0]
	var tree: bool = target[1]
	_bolt_count += 1
	lightning.emit(at, tree)
	var foot := planet.surface_point(at.normalized()) if planet else at
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and minf(o.global_position.distance_to(at), o.global_position.distance_to(foot)) < 2.0:
			o.hotspot_temp = maxf(o.hotspot_temp, 900.0)
	var close := false
	for n in get_tree().get_nodes_in_group("detail_watchers"):
		if not (n is Node3D):
			continue
		var d: float = n.global_position.distance_to(foot)
		close = close or d < 150.0
		if d < 5.0 and n.has_method("_add_pain"):
			n._add_pain("torso", 1.0 - d / 5.0)
	if tree and close and physics_world:
		var up := Planet.up_at(foot)
		for k in 3:
			var off := up.cross(Vector3(sin(k * 2.1 + _bolt_count), 0.3, cos(k * 2.1 + _bolt_count))).normalized()
			var b := physics_world.spawn("stick", foot + off * 0.9 + up * 0.6, null, up) as SandboxObject
			if b:
				b.wetness = 0.0
				b.hotspot_temp = 900.0
				b.temperature = 250.0


# ================================================================ trying it out

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_J:
		try_weather((_tried + 1) % TRY.size())


func try_weather(which: int) -> void:
	_tried = which
	maps_changed += 1


## One line for the text on screen.
func describe(pos: Vector3) -> String:
	if not on:
		return "Weather off"
	var air := _read(_air, pos)
	var sort := "clear"
	if storm_at(pos) > 0.5: sort = "thunderstorm" if _lightning_on else "storm"
	elif air.g > 8.0: sort = "heavy rain"
	elif air.g > 0.3: sort = "rain"
	elif fog_at(pos) > 0.4: sort = "fog"
	elif air.r > 0.75: sort = "overcast"
	elif air.r > 0.3: sort = "some clouds"
	return "Weather: %s%s, wind %.0f m/s, rain %.0f mm/h\nGround %d%% wet, rivers %+.1f m   ( J try weather )" % [
			sort, "" if _tried == 0 else " (trying %s)" % TRY[_tried],
			_wind_here(pos).length(), air.g, int(air.b * 100.0), air.a]
