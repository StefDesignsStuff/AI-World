class_name StepRate
extends RefCounted
## Physics steps per second that follow what is going on (Stef, 25 Dec: "30 is the
## middle ground, more when something needs it, less when nothing does").
##
## The engine steps the whole world at one rate (Jolt can't step one body or
## one area faster), so the world stays at 30 and only rare, short events lift
## it. Things that need more all the time do it inside our own code instead:
## ropes and vines take substeps per 1/60 s (flex_system.gd), and hand grips
## work in seconds, not steps (hand.gd).
##   fast   (90): only with fast_uses_sweep off. Otherwise a thing faster than
##               fast_speed (a hard throw, a stone sliding down a hill) gets the
##               engine's swept collision on itself, so it can't skip through a
##               thin stick or the ground, and the world stays at 30
##   high   (60): a hand holds a moving rope (tying: knots by hand were flaky
##               at 30), a hand presses a held thing onto something (rubbing for fire:
##               at 30 the stick pivots on its tip instead of sliding), something
##               just fell onto another loose thing and is settling (settle_s
##               after it last moved faster than land_speed; at 30 it sinks 2-4
##               cm in), or a dropped boulder falls
##   normal (30): anything else awake, or an agent walking
##   low    (20): everything near the agents is asleep
## A higher rate is kept for hold_s after the last need, so it doesn't flicker.
## Numbers in physics_tuning.json "step_rate". Off: the project setting (60) stays.

var current := 0          ## the rate in use now (0 = not set yet)
var reason := ""          ## why (for the debug overlay and tests)
var _hold := {}           ## rate -> seconds left at least at that rate
var _base_ticks := 0
var _clock := 0.0         ## game seconds
var _swept := {}          ## id -> object with the engine's swept (continuous) collision on
var _moved_at := {}       ## object id -> _clock when it last moved
var _need := ""           ## what last asked for more than the low rate


func step(delta: float, flex_active: int, tree: SceneTree = null, flex_in_hand := 0) -> void:
	if _base_ticks == 0:
		_base_ticks = Engine.physics_ticks_per_second
	var cfg: Dictionary = SandboxPhysics.tuning().get("step_rate", {})
	if bool(cfg.get("fast_uses_sweep", true)):
		_sweep_fast(float(cfg.get("fast_speed", 10.0)))
	if SandboxPhysics.fixed_step_rate > 0:
		_apply(SandboxPhysics.fixed_step_rate, "fixed")
		return
	if not bool(cfg.get("enabled", true)):
		_apply(_base_ticks, "off")
		return
	var low := int(cfg.get("low", 20))
	var normal := int(cfg.get("normal", 30))
	var high := int(cfg.get("high", 60))
	var fast := int(cfg.get("fast", 90))
	var fast_speed: float = cfg.get("fast_speed", 10.0)
	var moving_speed: float = cfg.get("moving_speed", 0.1)
	var land_speed: float = cfg.get("land_speed", 0.5)
	var hold_s: float = cfg.get("hold_s", 1.0)
	var settle_s: float = cfg.get("settle_s", 2.0)
	_clock += delta
	if _moved_at.size() > 4096:
		_moved_at.clear()

	var want := low
	var why := "all asleep"
	if flex_in_hand > 0:
		want = high
		why = "hand tying or pulling a rope"
	elif flex_active > 0:
		want = normal
		why = "rope or plant moving"
	var fast2 := fast_speed * fast_speed
	var land2 := land_speed * land_speed
	var fast_ccd: bool = cfg.get("fast_uses_sweep", true)
	var frame := Engine.get_physics_frames()
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.freeze or o.dormant or o.sleeping:
			continue
		var v2: float = o.linear_velocity.length_squared()
		if v2 > fast2:
			if fast_ccd:
				if want < normal:
					want = normal
					why = "%s flying fast (swept)" % o.mat.name
				continue
			want = fast
			why = "%s flying fast" % o.mat.name
			break
		if v2 > land2:
			_moved_at[o.get_instance_id()] = _clock
		if want >= high:
			continue
		# (Not fruit and meat: rubbing those lights nothing, and people drag their food along a lot.)
		if o.hands_holding > 0 and frame - o.pressed_frame <= 2 and not o.touching.is_empty() and o.mat.food_kcal_per_kg <= 0.0:
			want = high
			why = "hand rubbing %s" % o.mat.name
		elif _clock - float(_moved_at.get(o.get_instance_id(), -99.0)) < settle_s and _on_awake_thing(o):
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
			if a is CharacterBody3D and a.velocity.length_squared() > moving_speed * moving_speed:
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
				if v2b > land2:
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


## Per thing: a body faster than fast_speed gets the engine's swept collision,
## so it can't skip through a thin stick or the ground between steps, and the
## rest of the world stays at its rate (a flint sliding down a hill held the
## whole world at 90 for seconds). Off again once it is under half that speed.
func _sweep_fast(fast_speed: float) -> void:
	var on2 := fast_speed * fast_speed
	for id in _swept.keys():
		var so: Object = _swept[id]
		if not is_instance_valid(so) or (so as RigidBody3D).linear_velocity.length_squared() < on2 * 0.25:
			if is_instance_valid(so):
				so.continuous_cd = false
			_swept.erase(id)
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and not o.sleeping and not o.continuous_cd and o.linear_velocity.length_squared() > on2:
			o.continuous_cd = true
			_swept[o.get_instance_id()] = o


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
