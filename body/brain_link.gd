class_name BrainLink
extends RefCounted
## Turns one brain tick into body control, and what happened into brain events.
## `act()` takes the action list of ai/aiworld/interface.py (every value -1..1) and fills
## the same BodyControls the keyboard fills. Call `drive()` every physics frame of the tick.

## Same order as ACTIONS in ai/aiworld/interface.py.
const ACTIONS := ["move", "strafe", "turn", "look", "jump", "swim", "grab", "drop", "push", "throw",
		"eat", "hit", "voice_volume", "voice_pitch", "voice_length", "gesture_a", "gesture_b",
		"attach", "sleep", "mate", "run", "crouch", "press", "hand_side",
		"left_x", "left_y", "left_z", "right_x", "right_y", "right_z", "aim_side", "aim_up", "borrow", "focus_size"]
const TRIGGER := 0.5
const TURN_PER_TICK := 0.6      ## radians at full turn (as in the AI core's test world)
const LOOK_PER_TICK := 0.6
const HAND_RANGE := 0.8         ## metres from the rest pose at full stretch

var body: AgentBody
var senses: AgentSenses
var _a := {}
var _kcal := 0.0
var _hurt := 0.0
var _juice := 0.0               ## water in the fruit it ate, share of a full body
var _taste := [0.0, 0.0]        ## good, bad: the last bite of this tick


func _init(p_body: AgentBody, p_senses: AgentSenses) -> void:
	body = p_body
	senses = p_senses
	body.ate.connect(func(kcal: float, m: String) -> void:
		_kcal += kcal
		if m == PlantLife.FRUIT:
			var kg := kcal / maxf(SandboxPhysics.material(m).food_kcal_per_kg, 1.0)
			_juice += kg * Tuning.num("food", "fruit_water_share", 0.85) / Tuning.num("food", "full_water_kg", 2.5))
	body.tasted.connect(func(good: bool) -> void: _taste = [1.0, 0.0] if good else [0.0, 1.0])
	body.hurt.connect(func(_part: String, p: float) -> void: _hurt = maxf(_hurt, p))


## Start a new brain tick with these actions.
func act(values: Array) -> void:
	for i in ACTIONS.size():
		_a[ACTIONS[i]] = clampf(float(values[i]), -1.0, 1.0) if i < values.size() else 0.0
	var c := body.controls
	var asleep: bool = _a["sleep"] > TRIGGER
	c.move = Vector2.ZERO if asleep else Vector2(_a["strafe"], _a["move"])
	c.run = _a["run"] > TRIGGER
	c.crouch = _a["crouch"] > TRIGGER or asleep
	c.lie_down = asleep
	c.swim_up = _a["swim"] > TRIGGER
	c.jump = _a["jump"] > TRIGGER
	if not asleep:
		senses.eyes.steer(_a["aim_side"], _a["aim_up"], _a["borrow"], _a["focus_size"])
	c.attach = _a["attach"] > TRIGGER
	c.hands_from_hips = false
	c.hand_target = [BodyControls.REST[0] + Vector3(_a["left_x"], _a["left_y"], _a["left_z"]) * HAND_RANGE,
			BodyControls.REST[1] + Vector3(_a["right_x"], _a["right_y"], _a["right_z"]) * HAND_RANGE]
	var h := 0 if _a["hand_side"] < 0.0 else 1
	for i in 2:
		var on := i == h
		c.grab[i] = on and _a["grab"] > TRIGGER
		c.drop[i] = on and _a["drop"] > TRIGGER
		c.throw[i] = _a["throw"] if on and _a["throw"] > TRIGGER else 0.0
		c.hit[i] = _a["hit"] if on and _a["hit"] > TRIGGER else 0.0
		c.push[i] = maxf(0.0, _a["push"]) if on else 0.0
		c.press[i] = maxf(0.0, _a["press"]) if on else 0.0
		c.eat[i] = on and _a["eat"] > TRIGGER


## Every physics frame: spread turning and looking over the whole tick.
func drive(delta: float, tick_seconds: float) -> void:
	var still := body.controls.lie_down   # sleepers don't toss and turn
	body.controls.turn = 0.0 if still else _a["turn"] * TURN_PER_TICK * delta / tick_seconds
	body.controls.look = 0.0 if still else _a["look"] * LOOK_PER_TICK * delta / tick_seconds


## Feeling its own body: head tilt, kneeling, and the taste of the last bite.
func own() -> Array:
	var out := senses.own() + _taste
	_taste = [0.0, 0.0]
	return out


## What the tick did to the body (WorldEvents in the AI core).
func events(sky: SkySystem) -> Dictionary:
	var at := body.global_position
	var drank := 0.0
	if _a.get("eat", 0.0) > TRIGGER:
		if senses.mouth_at_water():
			drank = Tuning.num("senses", "drink_per_tick", 0.1)
	var out := {
		"ate_kcal": _kcal / Tuning.num("senses", "full_stomach_kcal", 800.0),
		"drank": drank + _juice,
		"juice": _juice,
		"hurt": _hurt,
		"ambient_temp": body.condition.felt_temp,
		"body_temp": body.condition.temperature,
		"damage": body.condition.take_damage(),
		"light": clampf(Planet.up_at(at).dot(sky.star_dir) * 3.0 + 0.3, 0.0, 1.0),
		"effort": clampf(body.velocity.length() / body.run_speed, 0.0, 1.0),
		"holding": 1.0 if body.left.is_holding() or body.right.is_holding() else 0.0,
		"day_fraction": sky.day_fraction_at(at),
	}
	_kcal = 0.0
	_juice = 0.0
	_hurt = 0.0
	return out
