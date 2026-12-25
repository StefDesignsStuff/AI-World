extends SceneTree
## Physics steps per second (the project setting; tests time themselves by it).
var HZ := float(Engine.physics_ticks_per_second)
## Headless check of body heat, falls and hurt limbs (body/body_condition.gd, sky/climate.gd).
## Run:  godot --headless --fixed-fps 60 --script res://tests/condition_test.gd

var main: Node3D
var b: AgentBody
var ok := true


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func secs(s: float) -> void:
	for _i in int(s * HZ):
		await physics_frame


## Longitude 0, some latitude (degrees), height above the sea (m).
func place(lat: float, high := 5.0) -> Vector3:
	return Vector3(cos(deg_to_rad(lat)), sin(deg_to_rad(lat)), 0.0) * (Planet.radius + high)


## Body temperature after hours of one place, starting at 37.
func after(hours: float, pos: Vector3, under := 0.0, soaked := false) -> BodyCondition:
	var c := BodyCondition.new()
	for i in int(hours * HZ):
		if soaked:
			c.wetness = 1.0
		c.pass_time(60.0, pos, under, 0.0)
	return c


func _run() -> void:
	# Calm and dry: these checks set their own wind and rain.
	Tuning.num("weather", "enabled", 0)   # makes sure the file is loaded
	Tuning._cfg.set_value("weather", "enabled", 0)
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()
	b = main.body
	await secs(2.0)
	test_air()
	test_heat()
	await test_wet_skin()
	await test_falls()
	await test_limbs()
	await test_switches()
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)


func test_air() -> void:
	var sky: SkySystem = main.sky
	sky.speed = 0.0
	var eq := place(0.0)
	sky.set_time_of_day(eq, 0.6)
	var day := Climate.air_temp_at(eq)
	sky.set_time_of_day(eq, 0.1)
	var night := Climate.air_temp_at(eq)
	check(day > night + 5.0, "equator: afternoon %.0f C, night %.0f C" % [day, night])
	check(Climate.air_temp_at(place(85.0)) < night - 10.0, "poles are colder (%.0f C)" % Climate.air_temp_at(place(85.0)))
	check(Climate.air_temp_at(place(35.0, 200.0)) < 0.0, "snowy peaks freeze at night (%.0f C)" % Climate.air_temp_at(place(35.0, 200.0)))
	var dc: Vector3 = main.planet._desert_centre * (Planet.radius + 5.0)
	sky.set_time_of_day(dc, 0.6)
	var dd := Climate.air_temp_at(dc)
	sky.set_time_of_day(dc, 0.1)
	var dn := Climate.air_temp_at(dc)
	check(dd > 35.0 and dn < 14.0, "desert: day %.0f C, night %.0f C" % [dd, dn])
	check(is_equal_approx(SandboxPhysics.ambient_temp_at(dc), dn), "loose things feel the same air")


func test_heat() -> void:
	var sky: SkySystem = main.sky
	var eq := place(0.0)
	var peak := place(35.0, 200.0)
	sky.set_time_of_day(eq, 0.1)   # night
	var warm := after(4.0, eq)
	check(warm.temperature > 36.0, "tropical night, dry: %.1f C, no problem" % warm.temperature)
	var wet := after(4.0, eq, 0.0, true)
	check(wet.temperature < warm.temperature - 0.2, "same night, soaked: %.1f C" % wet.temperature)
	var cold := after(4.0, peak)
	check(cold.temperature < 35.5 and cold.hand_power(0) < 0.9, "night on a snowy peak: %.1f C, hands %.0f%%" % [cold.temperature, cold.hand_power(0) * 100.0])
	var sea := after(1.0, place(85.0, -1.0), 1.0)
	check(sea.temperature < 35.5, "an hour in the polar sea: %.1f C" % sea.temperature)
	var bath := after(1.0, place(0.0, -1.0), 1.0)
	check(bath.temperature > 36.0, "an hour in the tropical sea: %.1f C" % bath.temperature)
	Climate.wind_provider = func(_p: Vector3) -> Vector3: return Vector3(12, 0, 0)
	var windy := after(4.0, peak)
	check(windy.temperature < cold.temperature - 0.2, "with a 12 m/s wind: %.1f C" % windy.temperature)
	Climate.wind_provider = Callable()
	Climate.rain_provider = func(_p: Vector3) -> float: return 10.0
	check(after(0.1, eq).wetness > 0.9, "rain soaks the skin")
	Climate.rain_provider = Callable()
	# One big step (skipped sleep) gives the same as many small ones.
	var jump := BodyCondition.new()
	jump.pass_time(4.0 * 3600.0, peak, 0.0, 0.0)
	check(absf(jump.temperature - cold.temperature) < 0.1, "skipping 4 h gives the same body heat")
	# A fire helps.
	var log_: SandboxObject = main.physics_world.spawn("log", peak, null, peak.normalized())
	log_.freeze = true
	log_.ignite()
	Climate._fires_frame = -1000000
	var cosy := after(4.0, peak + Vector3(0, 0, 1.0))
	check(cosy.temperature > cold.temperature + 0.4, "same peak next to a burning log: %.1f C" % cosy.temperature)
	log_.free()
	Climate._fires_frame = -1000000


func test_wet_skin() -> void:
	var c := b.condition
	c.reset()
	c.wetness = 1.0
	main.sky.set_time_of_day(b.global_position, 0.5)
	c.pass_time(1800.0, b.global_position, 0.0, 0.0)
	check(c.wetness < 0.05, "skin dries within half an hour by day")
	c.reset()
	var sea := Vector3.ZERO
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for _i in 400:
		var d := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.5, 0.5), rng.randf_range(-1, 1)).normalized()
		if (main.planet.surface_point(d, false) as Vector3).length() < Planet.radius - 8.0:
			sea = d * Planet.radius
			break
	b.place_at(sea)
	await secs(4.0)
	check(b.condition.wetness > 0.5, "swimming makes you wet (%.0f%%)" % (b.condition.wetness * 100.0))
	main.move_body_to_new_spot()
	await secs(1.0)


func drop_from(high: float) -> void:
	main.move_body_to_new_spot()
	main._clear_sandbox()
	await secs(0.5)
	b.condition.reset()
	b.condition.take_damage()
	b.place_at(b.global_position + b.up_dir() * high, b.heading)
	await secs(3.0)


func test_falls() -> void:
	main.move_body_to_new_spot()
	await secs(0.5)
	b.controls.jump = true
	b.controls.move = Vector2(0, 1)
	b.controls.run = true
	await secs(4.0)
	b.controls.reset()
	check(maxf(b.injury("left_leg"), b.injury("right_leg")) == 0.0, "running and jumping doesn't injure")
	await drop_from(1.2)
	check(maxf(b.injury("left_leg"), b.injury("right_leg")) == 0.0, "a 1.2 m drop is fine")
	await drop_from(4.0)
	var leg := maxf(b.injury("left_leg"), b.injury("right_leg"))
	check(leg > 0.2 and leg < 0.9, "a 4 m drop sprains a leg (%.0f%%)" % (leg * 100.0))
	check(b.touch()["feet"][3] > 0.05, "and the feet keep hurting (pain %.2f)" % b.touch()["feet"][3])
	check(not b.condition.take_damage().has("brain"), "but the organs are fine")
	await drop_from(14.0)
	var harm := b.condition.take_damage()
	check(b.injury("left_leg") > 0.9 and b.injury("head") > 0.5, "a 14 m drop breaks the legs and hurts the head")
	check(harm.get("brain", 0.0) >= 1.0, "and would kill an agent (brain harm %.2f)" % harm.get("brain", 0.0))
	check(b.condition.take_damage().is_empty(), "harm is reported once")


func walk_speed_now() -> float:
	b.controls.move = Vector2(0, 1)
	await secs(1.0)
	var v := b.velocity.length()
	b.controls.reset()
	await secs(0.5)
	return v


func test_limbs() -> void:
	main.move_body_to_new_spot()
	await secs(0.5)
	var fit: float = await walk_speed_now()
	b.condition.injure("left_leg", 0.8)
	var lame: float = await walk_speed_now()
	check(lame < fit * 0.75, "a bad leg limps: %.2f instead of %.2f m/s" % [lame, fit])
	b.condition.injure("right_arm", 0.8)
	await secs(1.0)
	check(b.right.strength < b.left.strength * 0.6, "a hurt arm is weaker (%.0f vs %.0f N)" % [b.right.strength, b.left.strength])
	b.condition.pass_time(30.0 * 43200.0, b.global_position, 0.0, 0.0)
	check(b.injury("left_leg") == 0.0, "healed after 30 days")


func test_switches() -> void:
	Tuning._cfg.set_value("realism", "cold_and_wet", 0)
	Tuning._cfg.set_value("realism", "falls_hurt", 0)
	Tuning._cfg.set_value("realism", "hurt_limbs_slow", 0)
	var c := BodyCondition.new()
	check(c.hit_ground(30.0, true, false).is_empty(), "falls switched off: no harm")
	c.injure("left_leg", 1.0)
	check(c.leg_power() == 1.0, "limbs switched off: no limping")
	c.pass_time(36000.0, place(85.0, 200.0), 1.0, 0.0)
	check(c.temperature == 37.0 and c.wetness == 0.0, "cold switched off: stays 37 C and dry")
	Tuning.reload()
