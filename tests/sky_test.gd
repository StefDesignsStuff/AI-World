extends SceneTree
## Headless check of the star, moons, spin and tides (no planet needed, ~1 s).
## RADIUS=23873 in front of the command tries another planet size.
## Run:  godot --headless --script res://tests/sky_test.gd

var ok := true


func _initialize() -> void:
	_run.call_deferred()


func _check(good: bool, what: String) -> void:
	print(("PASS  " if good else "FAIL  ") + what)
	ok = ok and good


func _at(sky: SkySystem, days: float) -> void:
	sky.time_days = days
	sky.update_sky()


func _run() -> void:
	Planet.radius = float(OS.get_environment("RADIUS")) if OS.has_environment("RADIUS") else Tuning.num("world", "radius_m", 1200.0)
	Planet.surface_gravity = Tuning.num("world", "surface_gravity", 9.81)
	var sky := SkySystem.new()
	root.add_child(sky)
	sky.set_process(false)
	var spot := Vector3(0.6, 0.2, -0.7).normalized() * Planet.radius

	# Day and night: the star rises in the east and comes back after exactly one day.
	_at(sky, 3.0)
	sky.set_time_of_day(spot, 0.5)
	var noon := sky.time_days
	var up := spot.normalized()
	var east := Vector3.UP.cross(up).normalized()
	var high := sky.star_dir.dot(up)
	_check(high > 0.8, "noon: star high in the sky (%.2f)" % high)
	_at(sky, noon + 1.0)
	_check(absf(sky.day_fraction_at(spot) - 0.5) < 0.001, "one day later it is noon again")
	_at(sky, noon + 0.5)
	_check(sky.star_dir.dot(up) < -0.5, "half a day later it is night")
	_at(sky, noon - 0.2)
	_check(sky.star_dir.dot(east) > 0.5, "the star comes up in the east")
	var light := 0
	for i in 1000:
		_at(sky, i / 1000.0)
		if sky.star_dir.dot(Vector3.RIGHT) > 0.0:
			light += 1
	_check(absi(light - 500) < 15, "half the day is light (%.1f%%)" % (light / 10.0))

	# Seasons: the star stands north of the equator in summer, south in winter.
	_at(sky, sky.year_days * 0.25)
	var summer := sky.star_dir.y
	_at(sky, sky.year_days * 0.75)
	_check(absf(summer - sin(sky.axis_tilt)) < 0.001 and absf(sky.star_dir.y + summer) < 0.001, "seasons follow the axis tilt")

	# Orbits: Kepler's laws.
	for m in sky.moons:
		_check(m.at_time(5.0).distance_to(m.at_time(5.0 + m.period)) < m.distance * 0.0001, "%s closes its orbit in %.1f days" % [m.name, m.period])
		var areas := []
		var near := INF
		var far := 0.0
		for i in 200:
			var a := m.at_time(m.period * i / 200.0)
			var b := m.at_time(m.period * (i + 1) / 200.0)
			areas.append(a.cross(b).length())
			near = minf(near, a.length())
			far = maxf(far, a.length())
		_check(areas.max() / areas.min() < 1.001, "%s sweeps equal areas in equal times (faster when closer)" % m.name)
		_check(absf(near / m.distance - (1.0 - m.ecc)) < 0.001 and absf(far / m.distance - (1.0 + m.ecc)) < 0.001,
				"%s orbit is an ellipse, %.1f to %.1f km" % [m.name, near / 1000.0, far / 1000.0])
	var a := sky.moons[0]
	var b := sky.moons[1]
	_check(absf(pow(b.period / a.period, 2.0) / pow(b.distance / a.distance, 3.0) - 1.0) < 0.001, "period^2 ~ distance^3 for both moons")
	_check(a.distance * (1.0 + a.ecc) + a.size < b.distance * (1.0 - b.ecc) - b.size, "the moons can never hit each other")

	# Tides: two highs a day, inside the limit, and the force matches the sea's shape.
	var highs := 0
	var lo := INF
	var hi := -INF
	var hs := []
	var beach := Vector3(1, 0.1, 0.3).normalized() * Planet.radius
	for i in 20000:
		_at(sky, i * 0.005)
		hs.append(SkySystem.tide_at(beach))
		lo = minf(lo, hs[i])
		hi = maxf(hi, hs[i])
	for i in range(1, hs.size() - 1):
		if hs[i] > hs[i - 1] and hs[i] >= hs[i + 1]:
			highs += 1
	_check(highs / 100.0 > 1.6 and highs / 100.0 < 2.1, "about two high tides per day (%.2f)" % (highs / 100.0))
	_check(hi <= SkySystem.max_tide() + 0.001, "sea level goes %.2f .. %+.2f m, limit %+.2f m" % [lo, hi, SkySystem.max_tide()])
	var e := 1.0
	var slope := Vector3.ZERO
	for k in 3:
		var d := Vector3.ZERO
		d[k] = e
		slope[k] = (_pot(spot + d) - _pot(spot - d)) / (2.0 * e)
	var pull := SkySystem.pull_at(spot)
	_check(pull.distance_to(slope) < pull.length() * 0.05, "pull matches the tide's shape (%.4f m/s^2, %.3f%% of gravity)" % [
			pull.length(), pull.length() / Planet.surface_gravity * 100.0])
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


## Tide energy per kg: sea height x gravity, growing with distance squared.
func _pot(p: Vector3) -> float:
	return SkySystem.tide_at(p) * Planet.surface_gravity * p.length_squared() / (Planet.radius * Planet.radius)
