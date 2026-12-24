class_name BodyCondition
extends RefCounted
## The slow side of one body: its temperature, how wet the skin is, and hurt limbs.
##
## Nothing here says "go home when it is cold". The body only gets colder, stiffer and
## sore; whoever lives in it has to find out what helps (fire, sun, dry skin, no cliffs).
##
## What it does to the body: AgentBody asks leg_power(), hand_power() and jump_power().
## What a brain can feel: AgentBody.touch(), plus the plain values below.
## Death is not decided here: take_damage() reports harm per organ and the AI core
## (ai/aiworld/body.py) decides. The human test player only gets hurt.
##
## Numbers: tuning.cfg, [realism] for the on/off switches and [body_condition].

## Same names as INJURY_PARTS in ai/aiworld/interface.py.
const PARTS := ["head", "torso", "left_arm", "right_arm", "left_leg", "right_leg"]
const NORMAL_TEMP := 37.0
const SKIN_TEMP := 33.0     ## bare skin; anything colder pulls heat out of it

var temperature := NORMAL_TEMP   ## inside the body (deg C)
var felt_temp := 20.0            ## what the skin feels: air or water, wind, wet, sun, fire
var wetness := 0.0               ## skin, 0 dry .. 1 soaked
var insulation := 0.5            ## 0 none .. 1 perfect. Body fat (a gene) sets this later
var injury := {"head": 0.0, "torso": 0.0, "left_arm": 0.0, "right_arm": 0.0, "left_leg": 0.0, "right_leg": 0.0}  ## 0 fine .. 1 useless

var temp_on := true
var falls_on := true
var limbs_on := true

var _damage := {}                ## organ -> health lost since take_damage()


func _init() -> void:
	temp_on = Tuning.integer("realism", "cold_and_wet", 1) == 1
	falls_on = Tuning.integer("realism", "falls_hurt", 1) == 1
	limbs_on = Tuning.integer("realism", "hurt_limbs_slow", 1) == 1
	insulation = _t("insulation", insulation)


static func _t(key: String, default: float) -> float:
	return Tuning.num("body_condition", key, default)


## A fresh, healthy, dry body.
func reset() -> void:
	temperature = NORMAL_TEMP
	wetness = 0.0
	_damage.clear()
	for p in PARTS:
		injury[p] = 0.0


## Let `dt` seconds pass. `under` = share of the body that is under water, `effort` =
## 0 resting .. 1 sprinting. Works for big steps too (skipping a night).
func pass_time(dt: float, pos: Vector3, under: float, effort: float) -> void:
	_heal(dt, effort)
	if not temp_on:
		felt_temp = SandboxPhysics.ambient_temp_at(pos)
		return
	var air := SandboxPhysics.ambient_temp_at(pos)
	var wind := Climate.wind_at(pos).length()
	var fire := Climate.fire_warmth_at(pos)
	_get_wet_or_dry(dt, air + fire, wind, Climate.rain_at(pos), under)
	# Wind and wet skin carry heat off faster, water does it much faster.
	var in_air := _chilled(air, 1.0 + _t("wet_chill", 0.6) * wetness + _t("wind_chill", 0.035) * wind * (1.0 + wetness))
	in_air += _t("sun_warmth_c", 5.0) * Climate.sun_at(pos) + fire
	var in_water := _chilled(Climate.water_temp_at(pos), _t("water_chill", 2.2))
	felt_temp = lerpf(in_air, in_water, under)
	var target := NORMAL_TEMP + (felt_temp - _t("comfort_c", 24.0)) * _t("pull", 0.12) * (1.0 - insulation)
	target += _t("effort_warmth_c", 1.5) * effort
	var rate := (1.0 + 3.0 * under) / _t("cooling_seconds", 500.0)
	temperature += (target - temperature) * (1.0 - exp(-dt * rate))


func _chilled(outside: float, factor: float) -> float:
	if outside >= SKIN_TEMP:
		return outside - 6.0 * wetness   # hot air: wet skin cools you, which is nice
	return SKIN_TEMP - (SKIN_TEMP - outside) * factor


func _get_wet_or_dry(dt: float, warmth: float, wind: float, rain: float, under: float) -> void:
	var soak := clampf(under, 0.0, 1.0)
	if soak > wetness:
		wetness = move_toward(wetness, soak, dt)
	elif rain > 0.0:
		# 10 mm/h (real rain) soaks you in about three minutes.
		wetness = minf(1.0, wetness + rain / 10.0 * dt / _t("rain_soak_seconds", 180.0))
	else:
		var speed := clampf((warmth + 5.0) / 25.0, 0.1, 3.0) * (1.0 + wind / 3.0)
		wetness = maxf(soak, wetness - dt * speed / _t("dry_seconds", 900.0))


func _heal(dt: float, effort: float) -> void:
	var day := Tuning.num("sky", "day_hours", 12.0) * 3600.0
	var step := dt / maxf(_t("heal_days", 15.0) * day, 1.0) * lerpf(1.5, 0.5, clampf(effort, 0.0, 1.0))
	for p in PARTS:
		injury[p] = maxf(0.0, injury[p] - step)


# ---------------------------------------------------------------- getting hurt

## The body hit something at `speed` (m/s, straight into it). `on_feet` = landed on the
## legs, `bent` = knees bent. Returns how bad each part got it: {} = no harm done.
func hit_ground(speed: float, on_feet: bool, bent: bool) -> Dictionary:
	if not falls_on:
		return {}
	var safe := _t("safe_landing_speed", 6.5) + (1.0 if bent and on_feet else 0.0)
	var bad := (speed - safe) / maxf(_t("deadly_landing_speed", 17.0) - safe, 0.1)
	if bad <= 0.0:
		return {}
	var out := {}
	if on_feet:
		# Nobody lands perfectly even: one leg, by chance, takes more of it.
		var first := randi() % 2
		out[PARTS[4 + first]] = minf(1.0, 0.1 + bad * 1.5)
		out[PARTS[5 - first]] = minf(1.0, bad * 1.2)
		if bad > 0.35:
			out["torso"] = minf(1.0, bad - 0.2)
	else:
		out["torso"] = minf(1.0, 0.1 + bad)
	if bad > 0.6:
		out["head"] = minf(1.0, (bad - 0.6) * 2.0)
	for p in out:
		injure(p, out[p])
	_harm("bones", 0.6 * bad)
	if bad > 0.5:
		# Past here the insides suffer. At the deadly speed this is all the health there is.
		_harm("brain", (bad - 0.5) * 2.0)
		_harm("heart", (bad - 0.5) * 2.0)
	return out


func injure(part: String, amount: float) -> void:
	injury[part] = clampf(injury[part] + amount, 0.0, 1.0)


func _harm(organ: String, amount: float) -> void:
	_damage[organ] = _damage.get(organ, 0.0) + amount


## Harm since the last call: organ name (as in ai/aiworld/body.py) -> health lost.
func take_damage() -> Dictionary:
	var out := _damage
	_damage = {}
	return out


# ---------------------------------------------------------------- what still works (1 = all of it)

## Cold makes stiff, overheating makes weak.
func _warmth_power(lowest: float) -> float:
	if not temp_on:
		return 1.0
	if temperature < 36.0:
		return lerpf(lowest, 1.0, clampf((temperature - 34.0) / 2.0, 0.0, 1.0))
	return lerpf(1.0, 0.6, clampf((temperature - 39.0) / 2.0, 0.0, 1.0))


func _limb(part: String, loss: float) -> float:
	return 1.0 - loss * injury[part] if limbs_on else 1.0


## How badly the legs work together: you limp at the pace of the worst one.
func _legs(loss: float) -> float:
	if not limbs_on:
		return 1.0
	var a: float = injury["left_leg"]
	var b: float = injury["right_leg"]
	return 1.0 - loss * (0.7 * maxf(a, b) + 0.3 * minf(a, b))


## Walking and running speed.
func leg_power() -> float:
	return _legs(0.8) * _limb("torso", 0.3) * _limb("head", 0.4) * _warmth_power(0.6)


func jump_power() -> float:
	return _legs(1.0) * _limb("torso", 0.3) * _warmth_power(0.7)


## Swimming speed: arms, legs and body together.
func swim_power() -> float:
	return _legs(0.4) * _limb("left_arm", 0.2) * _limb("right_arm", 0.2) * _limb("torso", 0.4) * _warmth_power(0.6)


## Speed and strength of a hand (0 = left, 1 = right). Cold fingers go clumsy first.
func hand_power(i: int) -> float:
	return _limb(PARTS[2 + i], 0.8) * _limb("torso", 0.3) * _warmth_power(0.4)


## Lasting soreness of a part of the skin (AgentBody.PARTS), worse when used. `use` 0..1.
func soreness(part: String, use: float) -> float:
	var hurt := 0.0
	match part:
		"feet": hurt = maxf(injury["left_leg"], injury["right_leg"])
		"left_hand": hurt = injury["left_arm"]
		"right_hand": hurt = injury["right_arm"]
		_: hurt = injury[part]
	var ache := hurt * (0.3 + 0.4 * use)
	# Freezing skin stings.
	var sting := clampf((2.0 - felt_temp) / 40.0, 0.0, 0.4) if temp_on else 0.0
	return maxf(ache, sting)


## One short line for the screen.
func describe() -> String:
	var words: Array = []
	if temp_on:
		var state := "fine"
		if temperature < 35.0:
			state = "FREEZING, this kills"
		elif temperature < 36.0:
			state = "shivering, stiff hands"
		elif temperature > 40.0:
			state = "OVERHEATING, this kills"
		elif temperature > 39.0:
			state = "too hot"
		words.append("%.1f C inside (%s), feels like %.0f C outside, skin %.0f%% wet" % [temperature, state, felt_temp, wetness * 100.0])
	for p in PARTS:
		if injury[p] > 0.02:
			words.append("%s %.0f%% hurt" % [p.replace("_", " "), injury[p] * 100.0])
	return "   ".join(words)
