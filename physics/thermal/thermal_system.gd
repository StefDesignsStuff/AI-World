class_name ThermalSystem
extends RefCounted
## Heat, drying and fire for every SandboxObject and FlexBody.
##
## Nothing here says "rubbing sticks makes fire". Rubbing turns into heat at the
## contact (SandboxObject._integrate_forces), heat flows between touching things and
## into the air, and anything whose temperature passes its ignition temperature
## catches fire. Flames heat what's around them, so fire spreads by itself.

var _near_accum := 0.0
var _far_accum := 0.0
const CALM_BELOW_C := 45.0   ## nothing cooks, dries out fast or burns skin below this
var _waited := {}            ## calm thing -> [seconds since its last tick, how wet it was]
var _calm_time := 0.0        ## seconds of heat worked out so far
var _rope_done := {}         ## rope or plant -> _calm_time of its last tick
var _hot_ropes := {}         ## those that burn or are hot
var _turn := 0
var _fires: Array = []       ## [place, size] of everything hot, this tick


func step(delta: float) -> void:
	var tick: float = SandboxPhysics.t("heat", "tick_interval", 0.1)
	var far_tick: float = SandboxPhysics.t("heat", "dormant_tick_interval", 2.0)
	_near_accum += delta
	_far_accum += delta
	var do_near := _near_accum >= tick
	var do_far := _far_accum >= far_tick
	if not do_near and not do_far:
		return
	var near_dt := _near_accum
	var far_dt := _far_accum
	if do_near:
		_near_accum = 0.0
	if do_far:
		_far_accum = 0.0

	_find_fires()
	var active: Array = []
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.is_queued_for_deletion():
			continue
		if o.dormant:
			if do_far:
				active.append([o, far_dt])
		elif do_near:
			var before: Array = _waited.get(o, [0.0, o.wetness])
			var due: float = near_dt + before[0]
			# (Its wetness changed meanwhile = somebody dipped it in water.)
			if due < _patience(o, far_tick) and o.wetness == before[1] and _is_calm(o):
				_waited[o] = [due, o.wetness]
				continue
			_waited.erase(o)
			active.append([o, due])
	if _waited.size() > 2 * (SandboxPhysics.objects.size() + SandboxPhysics.flex_bodies.size()) + 50:
		_waited.clear()   # full of things that are gone
	if _rope_done.size() > 2 * SandboxPhysics.flex_bodies.size() + 50:
		_rope_done.clear()

	_conduct_contacts(active)
	_radiate_flames(active)
	for pair in active:
		_tick_object(pair[0], pair[1])
	_tick_flex(near_dt if do_near else 0.0, far_dt if do_far else 0.0, far_tick)


## Nothing much is happening to its heat: it is not hot (a cool berry on warm ground is calm too:
## with hundreds of those lying around the heat was a third of all the work), nobody holds or rubs
## it, and there is no fire near. Such things are looked at as rarely as far away ones, with
## all the time that went by, so they still dry, get rained on and follow the weather.
func _is_calm(o: SandboxObject) -> bool:
	return not o.burning and o.hands_holding == 0 and o.shape_kind != SandboxObject.Shape.BOWL and o.pending_friction_heat == 0.0 \
			and o.temperature < CALM_BELOW_C and o.hotspot_temp < CALM_BELOW_C \
			and not _fire_near(o.global_position, o.max_dimension())


## Not everything on the same tick: that would make one slow step every two seconds.
func _patience(thing: Object, longest: float) -> float:
	return longest * (0.6 + 0.4 * fposmod(thing.get_instance_id() * 0.618034, 1.0))


func _find_fires() -> void:
	_fires.clear()
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and (o.burning or o.touch_temperature() > CALM_BELOW_C):
			_fires.append([o.global_position, o.max_dimension()])


## Is anything hot near enough to matter soon? (Twice as far as flames warm things.)
func _fire_near(at: Vector3, size: float) -> bool:
	if _fires.is_empty():
		return false
	var reach: float = 2.0 * SandboxPhysics.t("heat", "flame_radiation_radius", 1.2) + size
	for f in _fires:
		if at.distance_to(f[0]) < reach + f[1]:
			return true
	return false


# Heat flowing between hotspots of touching objects (embers lighting tinder).
func _conduct_contacts(active: Array) -> void:
	var rate: float = SandboxPhysics.t("heat", "contact_conduction_rate", 0.8)
	var in_flame: float = SandboxPhysics.t("heat", "in_flame_power", 2000.0)
	var done := {}
	for pair in active:
		var a: SandboxObject = pair[0]
		var dt: float = pair[1]
		for id in a.touching.keys():
			var b = a.touching[id]
			if not is_instance_valid(b) or not (b is SandboxObject):
				continue
			var key := Vector2i(min(a.get_instance_id(), id), max(a.get_instance_id(), id))
			if done.has(key):
				continue
			done[key] = true
			var ta := a.touch_temperature()
			var tb: float = b.touch_temperature()
			var k := clampf(rate * dt, 0.0, 0.5)
			var flow := (ta - tb) * k
			# Burning things stay at flame temperature; they just give heat away.
			if not a.burning:
				a.hotspot_temp -= flow * 0.5
			if not b.burning:
				b.hotspot_temp += flow * 0.5
			# Sitting in the flames heats right through (meat cooks, a pot bakes),
			# far more than the glow felt from a step away.
			if b.burning != a.burning:
				var cold: SandboxObject = b if a.burning else a
				var hot: SandboxObject = a if a.burning else b
				var flame := clampf(pow(hot.mass, 1.0 / 3.0), 0.05, 2.0) * hot.mat.flammability
				cold.temperature += in_flame * flame * dt / cold.heat_capacity()


# Flames warm everything nearby (falls off with distance).
func _radiate_flames(active: Array) -> void:
	var radius: float = SandboxPhysics.t("heat", "flame_radiation_radius", 1.2)
	var power: float = SandboxPhysics.t("heat", "flame_radiation_power", 900.0)
	var surface_frac: float = SandboxPhysics.t("heat", "flame_surface_fraction", 0.1)
	var in_flame: float = SandboxPhysics.t("heat", "in_flame_power", 2000.0)
	var cap_h: float = SandboxPhysics.t("heat", "hotspot_heat_capacity", 0.4)
	var burners: Array = []
	for pair in active:
		if pair[0].burning:
			burners.append(pair)
	if burners.is_empty():
		return
	var grid := {}
	for pair in active:
		var cell := _cell(pair[0].global_position, radius)
		if not grid.has(cell):
			grid[cell] = []
		grid[cell].append(pair)
	for bp in burners:
		var b: SandboxObject = bp[0]
		var flame_size := clampf(pow(b.mass, 1.0 / 3.0), 0.05, 2.0) * b.mat.flammability
		var bc := _cell(b.global_position, radius)
		for dx in [-1, 0, 1]:
			for dy in [-1, 0, 1]:
				for dz in [-1, 0, 1]:
					var cell := bc + Vector3i(dx, dy, dz)
					if not grid.has(cell):
						continue
					for op in grid[cell]:
						var o: SandboxObject = op[0]
						if o == b:
							continue
						var d := o.global_position.distance_to(b.global_position)
						var reach := radius + b.max_dimension() * 0.5
						if d >= reach:
							continue
						var falloff := pow(1.0 - d / reach, 2.0)
						var energy: float = power * flame_size * falloff * op[1]
						# Right in the flames (within a hand's breadth of the burning
						# thing) it heats through, touching or not: a pot nestled
						# among burning sticks, meat on the embers.
						if d < b.max_dimension() * 0.5 + o.max_dimension() * 0.5 + 0.05:
							energy += in_flame * flame_size * op[1] * 0.5
						o.temperature += energy / o.heat_capacity()
						# A little goes into the surface so small tinder lights first.
						o.hotspot_temp += energy * surface_frac / cap_h


func _tick_object(o: SandboxObject, dt: float) -> void:
	var cap_h: float = SandboxPhysics.t("heat", "hotspot_heat_capacity", 0.6)
	var h_to_bulk: float = SandboxPhysics.t("heat", "hotspot_to_bulk_rate", 0.35)
	var h_to_air: float = SandboxPhysics.t("heat", "hotspot_to_air_rate", 0.15)
	var b_to_air: float = SandboxPhysics.t("heat", "bulk_to_air_rate", 0.02)
	var wet_block: float = SandboxPhysics.t("heat", "wet_blocks_burning_above", 0.35)
	var dry_rate: float = SandboxPhysics.t("heat", "drying_rate_per_degree", 0.0008)
	var pos := o.global_position
	var amb := SandboxPhysics.ambient_temp_at(pos)

	# Rubbing heat lands in the hotspot. Not in fruit and meat: they are wet, soft and slippery,
	# they squash instead of heating up. (Berries dragged over the ground got hot enough to
	# burn the hand that held them.)
	if o.mat.food_kcal_per_kg <= 0.0:
		o.hotspot_temp += o.pending_friction_heat / cap_h
	o.pending_friction_heat = 0.0

	# Hotspot leaks into the bulk and the air.
	var f := (o.hotspot_temp - o.temperature) * clampf(h_to_bulk * dt, 0.0, 1.0)
	o.hotspot_temp -= f
	o.temperature += f * cap_h / o.heat_capacity()
	o.hotspot_temp += (amb - o.hotspot_temp) * clampf(h_to_air * dt, 0.0, 1.0)
	# Heat leaves through the surface: a chunky lump or a pot near a fire keeps
	# its heat for many minutes, a thin twig cools in seconds.
	var h_air: float = SandboxPhysics.t("heat", "bulk_to_air_w_per_m2k", 25.0)
	var rate := minf(b_to_air, h_air * o.surface_area() / o.heat_capacity())
	o.temperature += (amb - o.temperature) * clampf(rate * dt, 0.0, 1.0)

	# Water: soak up from the world, dry out with heat. Wet things stay near 100 C.
	var env_wet := SandboxPhysics.wetness_at(pos)
	if env_wet > o.wetness:
		o.wetness = min(env_wet, o.wetness + (env_wet - o.wetness) * o.mat.absorbency * dt * 2.0)
	elif o.wetness > 0.0:
		var heat_excess: float = max(0.0, o.touch_temperature() - amb) + 5.0
		o.wetness = max(0.0, o.wetness - dry_rate * heat_excess * dt * (0.5 + o.mat.absorbency) * o.mat.drying_speed)
		if o.wetness > 0.05:
			o.temperature = min(o.temperature, 100.0)
			o.hotspot_temp = min(o.hotspot_temp, 100.0)

	# Nothing here gets hotter than a wood fire's hottest spot; without a cap,
	# rubbing a burning stick kept stacking heat into thousands of degrees.
	var max_t: float = SandboxPhysics.t("heat", "max_temp", 1100.0)
	o.hotspot_temp = min(o.hotspot_temp, max_t)
	o.temperature = min(o.temperature, max_t)

	if o.burning:
		if o.wetness > wet_block:
			o.extinguish()
		else:
			o.hotspot_temp = max(o.hotspot_temp, o.mat.burn_temp)
			o.temperature += (o.mat.burn_temp - o.temperature) * clampf(0.3 * dt, 0.0, 1.0)
			var burnt := o.mass * o.mat.burn_rate * dt
			o.mass = max(0.001, o.mass - burnt)
			var min_left: float = SandboxPhysics.t("fire", "min_mass_left", 0.002)
			if o.mass < max(min_left, o.initial_mass * 0.05):
				o.burn_out()
				return
	elif o.mat.can_burn() and o.touch_temperature() >= o.mat.ignition_temp and o.wetness <= wet_block:
		o.ignite()

	# Clay softening, drying and firing; meat cooking and charring.
	MaterialChanges.tick(o, dt)
	ClayForm.tick(o, dt)

	if not o.dormant:
		o.update_visual_state()


func _tick_flex(near_dt: float, far_dt: float, far_tick: float) -> void:
	var radius: float = SandboxPhysics.t("heat", "flame_radiation_radius", 1.2)
	var burners: Array = []
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and o.burning:
			burners.append(o)
	# With nothing hot around there is no hurry: each step looks at a slice of the ropes and
	# plants, plus those that are hot themselves, so all have had their turn every far_tick.
	var all := SandboxPhysics.flex_bodies
	_calm_time += near_dt
	if _fires.is_empty() and near_dt > 0.0 and far_dt <= 0.0:
		var share := clampf(near_dt / far_tick, 0.0, 1.0)
		var some: Array = _hot_ropes.keys()
		for i in ceili(all.size() * share):
			_turn = (_turn + 1) % all.size()
			some.append(all[_turn])
		all = some
	for fb in all:
		if not is_instance_valid(fb):
			_hot_ropes.erase(fb)
			continue
		var dt := far_dt if fb.dormant else near_dt
		if dt <= 0.0:
			continue
		if not fb.dormant:
			dt = _calm_time - float(_rope_done.get(fb, _calm_time - near_dt))
			var hot: bool = fb.burning or fb.temperature >= CALM_BELOW_C
			if hot:
				_hot_ropes[fb] = true
			else:
				_hot_ropes.erase(fb)
				if dt <= 0.0 or (dt < _patience(fb, far_tick) and (_fires.is_empty() or not _fire_near(fb.center(), fb.aabb().size.length() * 0.5))):
					if not _rope_done.has(fb):
						_rope_done[fb] = _calm_time - near_dt
					continue
			_rope_done[fb] = _calm_time
		var amb := SandboxPhysics.ambient_temp_at(fb.center())
		var heat := 0.0
		for b in burners:
			if fb.distance_to_point(b.global_position) < radius * 0.5 + b.max_dimension() * 0.5:
				heat += b.mat.burn_temp
		fb.thermal_tick(dt, amb, heat)


func _cell(p: Vector3, size: float) -> Vector3i:
	return Vector3i(floori(p.x / size), floori(p.y / size), floori(p.z / size))
