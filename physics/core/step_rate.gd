class_name StepRate
extends RefCounted
## Physics steps per second that follow what is going on (Stef, 25 Dec: "30 is the
## middle ground, more when something needs it, less when nothing does").
##
## The engine steps the whole world at one rate, so the rate is picked each step
## from what the loose things are doing:
##   fast   (90): something flies faster than fast_speed (a hard throw), so it
##               can't skip through a thin stick between two steps
##   high   (60): a rope or plant is moving, a hand holds something that touches
##               something (rubbing for fire, tying, knapping), or something is
##               falling, landing or rolling (stacks settle and don't sink in)
##   normal (30): something is awake but barely moving
##   low    (20): everything near the agents is asleep
## A higher rate is kept for hold_s after the last need, so it doesn't flicker.
##   (also high: something awake lying on another loose thing, still settling)
## Numbers in physics_tuning.json "step_rate". Off: the project setting (60) stays.

var current := 0          ## the rate in use now (0 = not set yet)
var reason := ""          ## why (for the debug overlay and tests)
var _hold := {}           ## rate -> seconds left at least at that rate
var _base_ticks := 0
var _need := ""           ## what last asked for more than the low rate


func step(delta: float, flex_active: int, tree: SceneTree = null) -> void:
	if _base_ticks == 0:
		_base_ticks = Engine.physics_ticks_per_second
	if SandboxPhysics.fixed_step_rate > 0:
		_apply(SandboxPhysics.fixed_step_rate, "fixed")
		return
	var cfg: Dictionary = SandboxPhysics.tuning().get("step_rate", {})
	if not bool(cfg.get("enabled", true)):
		_apply(_base_ticks, "off")
		return
	var low := int(cfg.get("low", 20))
	var normal := int(cfg.get("normal", 30))
	var high := int(cfg.get("high", 60))
	var fast := int(cfg.get("fast", 90))
	var fast_speed: float = cfg.get("fast_speed", 10.0)
	var moving_speed: float = cfg.get("moving_speed", 0.3)
	var hold_s: float = cfg.get("hold_s", 1.0)

	var want := low
	var why := "all asleep"
	if flex_active > 0:
		want = high
		why = "rope or plant moving"
	var fast2 := fast_speed * fast_speed
	var mov2 := moving_speed * moving_speed
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.freeze or o.dormant or o.sleeping:
			continue
		var v2: float = o.linear_velocity.length_squared()
		if v2 > fast2:
			want = fast
			why = "%s flying fast" % o.mat.name
			break
		if want >= high:
			continue
		if v2 > mov2 or o.angular_velocity.length_squared() > 4.0 * mov2 / maxf(o.max_dimension() * o.max_dimension(), 1e-4):
			want = high
			why = "%s moving" % o.mat.name
		elif o.hands_holding > 0 and not o.touching.is_empty():
			want = high
			why = "hand working %s" % o.mat.name
		elif _on_awake_thing(o):
			# Awake on another loose thing (a stick settling on a log): at 30
			# it rocks there instead of settling.
			want = high
			why = "%s settling on something" % o.mat.name
		elif want < normal:
			want = normal
			why = "%s awake" % o.mat.name
	# Other rigid bodies the world cares about (dropped boulders watch the
	# ground under them): moving ones get the high rate too, or a boulder at
	# 20 steps a second fell through the planet.
	# A walking agent gets at least the normal rate, so a body never walks at 20.
	if want < normal and tree != null:
		for a in tree.get_nodes_in_group(SandboxPhysics.FOCUS_GROUP):
			if a is CharacterBody3D and a.velocity.length_squared() > mov2:
				want = normal
				why = "%s walking" % a.name
				break
	if want < high and tree != null:
		for b in tree.get_nodes_in_group("ground_watchers"):
			if b is RigidBody3D and not b.sleeping and not b.freeze:
				var v2b: float = b.linear_velocity.length_squared()
				if v2b > fast2:
					want = fast
					why = "%s flying fast" % b.name
					break
				if v2b > mov2:
					want = high
					why = "%s moving" % b.name
	# Keep a higher rate for a while after it was last needed.
	for r in _hold.keys():
		_hold[r] -= delta
		if _hold[r] <= 0.0:
			_hold.erase(r)
	if want > low:
		_hold[want] = hold_s
		_need = why
	var held := want
	for r in _hold.keys():
		if r > held:
			held = r
	if held != want:
		why = "still %d for a moment after: %s" % [held, _need]
	_apply(held, why)


func _apply(hz: int, why: String) -> void:
	reason = why
	if hz == current:
		return
	current = hz
	Engine.physics_ticks_per_second = hz
	# Same wall-clock catch-up limit (about 1/8 s) at any rate.
	Engine.max_physics_steps_per_frame = maxi(2, ceili(hz / 7.5))


static func _on_awake_thing(o: SandboxObject) -> bool:
	for id in o.touching:
		var other: Object = o.touching[id]
		if other is SandboxObject and is_instance_valid(other) and not other.freeze:
			return true
	return false
