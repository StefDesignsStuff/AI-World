extends SceneTree
## Headless check of the weather, rivers and eclipses. Without a planet it takes a few
## seconds; PLANET=1 in front of the command also builds the real planet (~1 min).
## RADIUS=23873 tries another planet size.
## Run:  godot --headless --script res://tests/weather_test.gd

var ok := true
var sky: SkySystem
var w: Weather


func _initialize() -> void:
	_run.call_deferred()


func _check(good: bool, what: String) -> void:
	print(("PASS  " if good else "FAIL  ") + what)
	ok = ok and good


func _go(days: float) -> void:
	sky.time_days = days
	sky.update_sky()
	w._catch_up()


func _run() -> void:
	for k in ["fog", "lightning", "floods"]:
		Tuning.num("weather", k, 0)
		Tuning._cfg.set_value("weather", k, 1)
	Planet.surface_gravity = Tuning.num("world", "surface_gravity", 9.81)
	var planet: Planet = null
	if OS.has_environment("PLANET"):
		planet = Planet.new()
		root.add_child(planet)
		await planet.generate(Tuning.integer("world", "seed", 1))
	Planet.radius = float(OS.get_environment("RADIUS")) if OS.has_environment("RADIUS") else Tuning.num("world", "radius_m", 1200.0)
	var spot := Vector3(0.6, 0.2, -0.7).normalized() * Planet.radius
	_check(Weather.wind_at(spot) == Vector3.ZERO and Weather.rain_at(spot) == 0.0 and Weather.sight_share_at(spot) == 1.0,
			"no weather running = calm, dry, clear")
	sky = SkySystem.new()
	root.add_child(sky)
	sky.set_process(false)
	w = Weather.new()
	w.sky = sky
	w.planet = planet
	root.add_child(w)
	w.set_process(false)
	if ResourceLoader.exists("res://sky/climate.gd"):
		var c: Object = load("res://sky/climate.gd")
		_check((c.get("wind_provider") as Callable).is_valid() and (c.get("sun_provider") as Callable).is_valid(),
				"the climate hears about wind and sun")
	_go(10.0)
	var t0 := Time.get_ticks_usec()
	w.fit_planet(1234)
	print("first weather after loading: %.0f ms" % ((Time.get_ticks_usec() - t0) / 1000.0))

	# A few days everywhere.
	var spots := PackedVector3Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for i in 400:
		spots.append(Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized() * Planet.radius)
	var n := 0
	var sums := {"cloud": 0.0, "rainy": 0.0, "heavy": 0.0, "storm": 0.0, "wind": 0.0, "wet": 0.0, "fog": 0.0, "rise": 0.0, "flood": 0.0}
	var most_wind := 0.0
	var most_rain := 0.0
	var rise_lo := INF
	var rise_hi := -INF
	var flat := true
	t0 = Time.get_ticks_usec()
	var ask := 0
	for h in 20 * 24:
		_go(10.0 + h / 24.0)
		var t1 := Time.get_ticks_usec()
		for p in spots:
			var wind := Weather.wind_at(p)
			var rain := Weather.rain_at(p)
			var rise := Weather.river_rise_at(p, 10.0)
			flat = flat and absf(wind.dot(p.normalized())) < 0.01
			most_wind = maxf(most_wind, wind.length())
			most_rain = maxf(most_rain, rain)
			rise_lo = minf(rise_lo, rise)
			rise_hi = maxf(rise_hi, rise)
			sums["cloud"] += Weather.cloud_at(p)
			sums["rainy"] += 1.0 if rain > 0.3 else 0.0
			sums["heavy"] += 1.0 if rain > 10.0 else 0.0
			sums["storm"] += 1.0 if Weather.storm_at(p) > 0.5 else 0.0
			sums["wind"] += wind.length()
			sums["wet"] += Weather.ground_wet_at(p)
			sums["fog"] += 1.0 if Weather.fog_at(p) > 0.4 else 0.0
			sums["rise"] += rise
			sums["flood"] += 1.0 if rise > 0.6 else 0.0
			n += 1
		ask += Time.get_ticks_usec() - t1
	var total := Time.get_ticks_usec() - t0
	var line := ""
	for k in sums:
		sums[k] /= n
		line += "%s %.3f  " % [k, sums[k]]
	print("averages: " + line)
	print("20 days of weather: %.0f ms (%.1f ms per 15 minutes), one question: %.1f us" % [
			(total - ask) / 1000.0, (total - ask) / 1000.0 / (20 * 48), ask / float(n * 8)])
	_check(sums["rainy"] > 0.08 and sums["rainy"] < 0.4, "it rains %.0f%% of the time" % (sums["rainy"] * 100.0))
	_check(sums["storm"] > 0.002 and sums["storm"] < 0.08, "thunderstorm %.1f%% of the time" % (sums["storm"] * 100.0))
	_check(sums["fog"] > 0.005 and sums["fog"] < 0.15, "fog %.1f%% of the time" % (sums["fog"] * 100.0))
	_check(sums["wind"] > 2.0 and sums["wind"] < 8.0 and most_wind < 35.0, "wind %.1f m/s on average, %.0f at most" % [sums["wind"], most_wind])
	_check(flat, "wind blows along the ground")
	_check(most_rain <= w._max_rain + 0.01, "heaviest rain %.0f mm/h" % most_rain)
	_check(rise_lo < -0.2 and rise_hi > 0.6 and rise_hi <= w._high, "rivers go from %.2f to %+.2f m" % [rise_lo, rise_hi])

	# Smooth in time and space: no jumps when the map moves on a step.
	var jump := 0.0
	var before := []
	for i in 600:
		_go(31.0 + i / 9600.0)
		for j in 40:
			var c := w._read(w._air, spots[j])
			if i > 0:
				jump = maxf(jump, absf(c.r - before[j]))
				before[j] = c.r
			else:
				before.append(c.r)
	_check(jump < 0.02, "clouds change smoothly (biggest step %.4f)" % jump)
	var a := w._read(w._air, Vector3(-1, 0.2, 0.0001))
	var b := w._read(w._air, Vector3(-1, 0.2, -0.0001))
	_check(absf(a.r - b.r) < 0.001, "no seam at the back of the map")

	# The same day has the same weather, however you got there.
	_go(40.3)
	var one := []
	for p in spots:
		one.append(w._read(w._air, p))
	_go(300.0)
	_go(40.3)
	var off := 0.0
	for i in spots.size():
		var c := w._read(w._air, spots[i])
		off = maxf(off, maxf(absf(c.r - one[i].r), maxf(absf(c.b - one[i].b), absf(c.a - one[i].a))))
	_check(off < 0.06, "same day, same weather after jumping around (off by %.3f)" % off)

	# Rain makes wet ground, and wet ground dries.
	var wet_rain := 0.0
	var wet_dry := 0.0
	var nr := 0
	var nd := 0
	for c in w._air[1]:
		if c.g > 5.0:
			wet_rain += c.b
			nr += 1
		elif c.r < 0.2:
			wet_dry += c.b
			nd += 1
	_check(nr > 0 and nd > 0 and wet_rain / nr > wet_dry / nd + 0.3, "ground %.0f%% wet under rain, %.0f%% under a clear sky" % [
			wet_rain / maxi(nr, 1) * 100.0, wet_dry / maxi(nd, 1) * 100.0])
	if planet:
		_check_places(planet)

	# Eclipses: find some, check the light really goes.
	var found := 0
	var deepest := 0.0
	var in_view := false
	var last := false
	for i in 100 * 96:
		sky.time_days = i / 96.0
		sky.update_sky()
		# The place where the star stands highest, moved to under each moon's shadow.
		var here := false
		for m in SkySystem.moon_balls:
			var c := Vector3(m.x, m.y, m.z)
			var side := c - sky.star_dir * c.dot(sky.star_dir)
			if c.dot(sky.star_dir) > 0.0 and side.length() < Planet.radius:
				var p := side + sky.star_dir * sqrt(Planet.radius * Planet.radius - side.length_squared())
				var e := SkySystem.eclipse_at(p)
				if e > deepest:
					deepest = e
				here = here or e > 0.5
				if e > 0.9 and SkySystem.eclipse_at(-p) == 0.0:
					in_view = true
		if here and not last:
			found += 1
		last = here
	_check(found >= 2 and in_view, "%d eclipses in a year, up to %.0f%% dark, only in part of the planet" % [found, deepest * 100.0])
	_check(absf(SkySystem._overlap(1.0, 1.0, 0.0) - 1.0) < 0.001 and SkySystem._overlap(1.0, 1.0, 2.0) == 0.0
			and absf(SkySystem._overlap(1.0, 1.0, 0.8079) - 0.5) < 0.01, "eclipse sum is right")
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


## The desert must be dry and the rainforest wet.
func _check_places(planet: Planet) -> void:
	var rain := {}
	var count := {}
	var patch := {}
	for fi in range(0, planet._face_biome.size(), 211):
		patch[fi] = w._patch_of(planet._verts[planet._faces[fi * 3]])
	for h in 20 * 12:
		_go(50.0 + h / 12.0)
		for fi in patch:
			var b := int(planet._face_biome[fi])
			rain[b] = rain.get(b, 0.0) + w._air[0][patch[fi]].g
			count[b] = count.get(b, 0) + 1
	var line := "rain per day (mm):"
	for b in rain:
		rain[b] = rain[b] / count[b] * 12.0
		line += "  %s %.1f" % [Planet.BIOME_NAMES[b], rain[b]]
	print(line)
	_check(rain[Planet.Biome.DESERT] < rain[Planet.Biome.JUNGLE] * 0.2, "the desert gets under a fifth of the rainforest's rain")
