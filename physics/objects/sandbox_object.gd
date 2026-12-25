class_name SandboxObject
extends RigidBody3D
## A rigid piece of stuff (stick, stone, log, grass bundle...) made of one material.
##
## It gets mass from material density and size, heats up from friction, can burn,
## gets damaged and splits when hit hard, and wears sharper when ground on harder
## things. Build one with SandboxObject.create() or ObjectFactory.

signal ignited(obj: SandboxObject)
signal extinguished(obj: SandboxObject)
signal burnt_out(obj: SandboxObject)
signal broke(obj: SandboxObject, pieces: Array)

signal changed_material(obj: SandboxObject, from_name: String)

enum Shape { BOX, CYLINDER, SPHERE, BOWL }

var mat: SandboxMaterial
var shape_kind: Shape = Shape.BOX
## BOX: full extents. CYLINDER: x = diameter, y = length. SPHERE: x = diameter.
## BOWL: x = z = outer diameter, y = height; opening along local +Y.
var size: Vector3 = Vector3.ONE * 0.1

# --- state the world can change ---
var temperature: float = 15.0      ## bulk temperature, C
var hotspot_temp: float = 15.0     ## temperature of the rubbing spot, C
var wetness: float = 0.0           ## 0..1
var _wind := Vector3.ZERO          ## wind here, looked up twice a second
var burning: bool = false
var integrity: float = 1.0         ## 0 = breaks apart
var sharpness: float = 0.0         ## 0..1, grows with grinding and brittle breaks
var initial_mass: float = 1.0
var dormant: bool = false
# --- heat and water changing what it is (see MaterialChanges) ---
var cook_dose: float = 0.0         ## heat collected above cooking temperature
var char_dose: float = 0.0         ## heat collected above charring temperature
var bake_dose: float = 0.0         ## heat collected above firing temperature (clay)
# --- clay shaping and holding water (see ClayForm) ---
var hollow: float = 0.0            ## 0..1, how far a lump of wet clay has been pressed into a bowl
var press_dir_local := Vector3.ZERO  ## where the presses came from, summed
var water_kg: float = 0.0          ## water held inside a bowl

# --- filled during physics, read by thermal / flex / hands ---
var pending_friction_heat: float = 0.0   ## joules waiting for the thermal tick
var friction_heat_total: float = 0.0     ## all rubbing heat ever made here (J), for tests/debug
var _v_hist: Array = [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
var _w_hist: Array = [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
var _v_idx := 0
var _pair_hist: Dictionary = {}          ## other id -> [f0, f1, f2] pressing force (N), last 3 steps
var touching: Dictionary = {}            ## instance_id -> Node currently in contact
var last_max_impulse: float = 0.0
var pressed_frame := -100   ## last physics frame a hand pressed this held thing on something
var prev_velocity := Vector3.ZERO        ## velocity at the previous physics step
var _older_velocity := Vector3.ZERO
var _vel_frame := -1
const _air_angular_damp := 0.1

var _mesh_instance: MeshInstance3D
var _render_mat: StandardMaterial3D
var _flame: Node3D
var _breaking: bool = false
var _has_light := false
static var _flame_lights := 0


static func create(material_name: String, kind: Shape, obj_size: Vector3) -> SandboxObject:
	var o := SandboxObject.new()
	o.setup(material_name, kind, obj_size)
	return o


func setup(material_name: String, kind: Shape, obj_size: Vector3) -> void:
	mat = SandboxPhysics.material(material_name)
	shape_kind = kind
	size = obj_size
	name = "%s_%s" % [mat.name, Shape.keys()[kind].to_lower()]
	_build_collision_and_mesh()
	mass = max(0.001, volume() * mat.density)
	initial_mass = mass
	var pm := PhysicsMaterial.new()
	pm.friction = mat.friction
	pm.bounce = 0.05 if mat.hardness > 3.0 else 0.0
	physics_material_override = pm
	contact_monitor = true
	# A flat board on the bumpy triangle ground touches it at many points;
	# with 6 slots those used them all up, so the board never felt a stick
	# rubbing on it (no heat on its side: fire failed at some spots).
	max_contacts_reported = 16 if shape_kind == Shape.BOX else 6
	# Jolt only sweeps when something moves more than a part of its size in one
	# step, so this costs nothing for things lying still. Without it a stone
	# thrown hard went through tree trunks and the ground.
	continuous_cd = true
	collision_layer = int(SandboxPhysics.t("world", "object_collision_layer", 2))
	collision_mask = 3
	can_sleep = true
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp = _air_angular_damp


func _ready() -> void:
	if not SandboxPhysics.objects.has(self):
		SandboxPhysics.objects.append(self)
	temperature = SandboxPhysics.ambient_temp_at(global_position)
	hotspot_temp = temperature


func _exit_tree() -> void:
	SandboxPhysics.objects.erase(self)
	_drop_flame()


func volume() -> float:
	match shape_kind:
		Shape.CYLINDER:
			return PI * pow(size.x * 0.5, 2) * size.y
		Shape.SPHERE:
			return 4.0 / 3.0 * PI * pow(size.x * 0.5, 3)
		Shape.BOWL:
			return ClayForm.bowl_clay_volume(size)
		_:
			return size.x * size.y * size.z


## Outside surface (m^2): what heat leaks out through.
func surface_area() -> float:
	match shape_kind:
		Shape.CYLINDER:
			var r := size.x * 0.5
			return TAU * r * size.y + TAU * r * r
		Shape.SPHERE:
			return PI * size.x * size.x
		Shape.BOWL:
			var r := size.x * 0.5
			return 2.0 * (TAU * r * size.y + PI * r * r)
		_:
			return 2.0 * (size.x * size.y + size.y * size.z + size.x * size.z)


func min_dimension() -> float:
	match shape_kind:
		Shape.CYLINDER:
			return min(size.x, size.y)
		Shape.SPHERE:
			return size.x
		Shape.BOWL:
			return ClayForm.wall(size)
		_:
			return min(size.x, min(size.y, size.z))


func max_dimension() -> float:
	match shape_kind:
		Shape.CYLINDER:
			return max(size.x, size.y)
		Shape.SPHERE:
			return size.x
		_:
			return max(size.x, max(size.y, size.z))


## Local axis along the longest side. Ropes wrap around this.
func long_axis_local() -> Vector3:
	match shape_kind:
		Shape.CYLINDER:
			return Vector3.UP if size.y >= size.x else Vector3.RIGHT
		Shape.SPHERE:
			return Vector3.UP
		_:
			if size.x >= size.y and size.x >= size.z:
				return Vector3.RIGHT
			if size.y >= size.z:
				return Vector3.UP
			return Vector3.BACK


func long_axis_global() -> Vector3:
	return (global_transform.basis * long_axis_local()).normalized()


## Approximate radius of the cross-section around the long axis.
func cross_radius() -> float:
	match shape_kind:
		Shape.CYLINDER, Shape.SPHERE:
			return size.x * 0.5
		_:
			var a := long_axis_local()
			var dims := size - a.abs() * size
			var vals := [dims.x, dims.y, dims.z]
			vals.sort()
			return vals[2] * 0.5


func _build_collision_and_mesh() -> void:
	var cs := CollisionShape3D.new()
	var mesh: PrimitiveMesh
	match shape_kind:
		Shape.CYLINDER:
			var s := CylinderShape3D.new()
			s.radius = size.x * 0.5
			s.height = size.y
			cs.shape = s
			var m := CylinderMesh.new()
			m.top_radius = size.x * 0.5
			m.bottom_radius = size.x * 0.5
			m.height = size.y
			m.radial_segments = 6
			m.rings = 1
			mesh = m
		Shape.SPHERE:
			var s := SphereShape3D.new()
			s.radius = size.x * 0.5
			cs.shape = s
			var m := SphereMesh.new()
			m.radius = size.x * 0.5
			m.height = size.x
			m.radial_segments = 7
			m.rings = 4
			mesh = m
		Shape.BOWL:
			mesh = null
			cs = null
			ClayForm.build_bowl(self)
		_:
			var s := BoxShape3D.new()
			s.size = size
			cs.shape = s
			var m := BoxMesh.new()
			m.size = size
			mesh = m
	if cs:
		add_child(cs)
	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.mesh = mesh if mesh else ClayForm.bowl_mesh(size)
	_render_mat = StandardMaterial3D.new()
	_render_mat.albedo_color = mat.color
	_render_mat.roughness = 0.9
	_mesh_instance.material_override = _render_mat
	add_child(_mesh_instance)


## A nicer picture than the plain box / cylinder / ball. The physics shape stays.
func set_look(mesh: Mesh) -> void:
	_mesh_instance.mesh = mesh


# ---------------------------------------------------------------- physics

func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	var was_touching := touching
	touching = {}
	var _frame := Engine.get_physics_frames()
	last_max_impulse = 0.0
	var dt := state.step
	if dt <= 0.0:
		return
	var heat_fraction: float = SandboxPhysics.t("heat", "friction_heat_fraction", 0.9)
	var min_slip: float = SandboxPhysics.t("heat", "min_slip_speed", 0.05)
	var origin := state.transform.origin
	# Gather contacts per touching body first. Friction heat is worked out per pair
	# from smoothed body velocities and the pair's total pressing force, not per
	# contact point: far from the world origin (a 150 km planet) positions snap to
	# millimetre steps, contacts flicker and velocities buzz, and per-point
	# "force x slip" turned that buzz into fake heat (or lost real heat).
	var pairs := {}
	for i in state.get_contact_count():
		var other := state.get_contact_collider_object(i)
		if other == null:
			continue
		var id := other.get_instance_id()
		touching[id] = other
		var impulse: Vector3 = state.get_contact_impulse(i)
		var n: Vector3 = state.get_contact_local_normal(i)
		last_max_impulse = max(last_max_impulse, impulse.length())
		if not pairs.has(id):
			pairs[id] = [other, 0.0, Vector3.ZERO, Vector3.ZERO, 0]
		var e: Array = pairs[id]
		e[1] += absf(impulse.dot(n)) if absf(impulse.dot(n)) > 1e-9 else impulse.length()
		e[2] += n
		e[3] += state.get_contact_local_position(i)
		e[4] += 1
	_age_pair_forces(pairs, dt)
	_unsquash_from_ground(state)
	_thin_on_ground(state, pairs)
	if mat.changes.has("shape"):
		ClayForm.step(self, state, pairs, dt)
	var v_self := _avg_velocity()
	var w_self := _avg_angular()
	for id in pairs.keys():
		var e: Array = pairs[id]
		var other: Object = e[0]
		var other_mat := _material_of(other)
		var n: Vector3 = (e[2] as Vector3).normalized()
		var cp: Vector3 = e[3] / float(e[4])
		var r: Vector3 = cp - origin
		if r.length() > max_dimension() * 2.0 + 0.5:
			r = cp   # engine gave a body-relative point
		var normal_force: float = _pair_force(id) 
		var v_other := Vector3.ZERO
		var w_other := Vector3.ZERO
		var other_origin := cp
		if other is SandboxObject:
			v_other = other._avg_velocity()
			w_other = other._avg_angular()
			other_origin = other.global_position
		elif other is RigidBody3D:
			v_other = other.linear_velocity
			w_other = other.angular_velocity
			other_origin = other.global_position
		var world_cp := origin + r
		var rel: Vector3 = (v_self + w_self.cross(r)) - (v_other + w_other.cross(world_cp - other_origin))
		var slip := (rel - n * rel.dot(n)).length()
		if slip > min_slip and normal_force > 0.0:
			var mu := sqrt(mat.friction * other_mat.friction)
			# Half the rubbing heat goes into each side of the contact.
			var q := mu * normal_force * slip * dt * heat_fraction * 0.5
			pending_friction_heat += q
			friction_heat_total += q
			if other_mat.hardness > mat.hardness:
				_abrade(normal_force * slip * dt * (other_mat.hardness - mat.hardness))
		var imp_len: float = e[1]
		# New contacts: estimate the hit from closing speed too (the engine's
		# impulse report is split over contact points and frames).
		# "New" means not touching for the last few steps: far from the origin
		# contacts flicker for a single step, and that is not a fresh hit.
		var hist: Array = _pair_hist.get(id, [0.0, 0.0, 0.0])
		var recent: bool = was_touching.has(id) or hist[0] > 0.0 or hist[1] > 0.0
		if not recent:
			# Closing speed from velocities averaged over the last 3 steps: far from
			# the origin single steps spike to ~10 m/s while nothing really moves.
			var other_prev := Vector3.ZERO
			if other is SandboxObject:
				other_prev = other._avg_velocity()
			elif other is RigidBody3D:
				other_prev = other.linear_velocity
			var vn := absf((v_self - other_prev).dot(n))
			# Slow touches aren't hits (a pressed stick chattering on a board).
			if vn < float(SandboxPhysics.t("impact", "min_hit_speed", 1.5)):
				vn = 0.0
				imp_len = 0.0
			var other_mass := 0.0
			if other is RigidBody3D and not other.freeze:
				other_mass = other.mass
			var m_eff: float = mass if other_mass <= 0.0 else mass * other_mass / (mass + other_mass)
			# Lying on something solid (an anvil): the hit isn't softened by us moving away.
			if other_mass > 0.0 and _is_supported(was_touching):
				m_eff = other_mass
			imp_len = max(imp_len, m_eff * vn)
			last_max_impulse = max(last_max_impulse, imp_len)
		else:
			# Ongoing contact: only a real closing speed counts as a hit. The
			# engine's impulse alone spikes 3-4x while something is just pressed
			# (worse far from the origin), which used to wear sticks out by rubbing.
			var other_v := Vector3.ZERO
			if other is SandboxObject:
				other_v = other._avg_velocity()
			elif other is RigidBody3D:
				other_v = other.linear_velocity
			var closing := absf((v_self - other_v).dot(n))
			if closing < float(SandboxPhysics.t("impact", "min_hit_speed", 1.5)):
				imp_len = 0.0
		_check_impact(imp_len, other, other_mat)
	_rolling_resistance(state, pairs, dt)
	_air_drag(state, dt)
	_push_velocity(state.linear_velocity, state.angular_velocity)
	_older_velocity = prev_velocity
	prev_velocity = state.linear_velocity
	_vel_frame = _frame


## Real things squash a little where they touch, so rolling and rocking cost
## energy. The engine has no such loss: stones rolled forever on flat ground and
## a stick on a stone see-sawed for ages. While touching something, spin is
## damped (the engine does it, so things still fall asleep normally).
var _braked_frames := 0

func _rolling_resistance(state: PhysicsDirectBodyState3D, pairs: Dictionary, dt: float) -> void:
	var want: float = SandboxPhysics.t("contact", "rolling_damping", 2.0) if not pairs.is_empty() else _air_angular_damp
	# A foot or leg shoving it: let it roll away (a log under a foot rolls).
	var pushed := false
	for id in pairs:
		if instance_from_id(id) is CharacterBody3D:
			want = minf(want, SandboxPhysics.t("contact", "rolling_damping_pushed", 0.3))
			pushed = true
			break
	if want != angular_damp:
		angular_damp = want
	# The damping above brakes in proportion to spin, which hardly touches a
	# thin round stick: its spin is fast but it has almost no inertia, so it
	# kept rolling for metres down a 2 degree slope. Real rolling resistance is
	# a steady brake (squashing the soil and bark), so a round thing on a
	# gentler slope than about crr stops. Only while it is rolling, so it can
	# still fall asleep once stopped.
	if pairs.is_empty() or pushed or shape_kind == Shape.BOX or shape_kind == Shape.BOWL or hands_holding > 0:
		return
	var w := state.angular_velocity
	var spin := w.length()
	if spin < 0.05:
		return
	var crr: float = SandboxPhysics.t("contact", "rolling_resistance", 0.05)
	var r := minf(size.x, size.z) * 0.5 if shape_kind == Shape.CYLINDER else size.x * 0.5
	var g := SandboxPhysics.gravity_at(state.transform.origin).length()
	var dw := crr * g / maxf(r, 0.005) * dt
	if spin <= dw:
		state.angular_velocity = Vector3.ZERO
		# Rolling and sliding are tied together by friction; stop the roll's
		# share of the motion too, or it just slides on.
		var v := state.linear_velocity
		if v.length() < spin * r * 1.5:
			state.linear_velocity = Vector3.ZERO
			# Held still by the brake for half a second: it is resting. Writing
			# zero speeds every step restarts the engine's own sleep timer, so
			# a stone on a gentle slope never fell asleep. Put it to sleep here.
			_braked_frames += 1
			if _braked_frames > int(SandboxPhysics.t("contact", "brake_sleep_frames", 30)):
				state.sleeping = true
				_braked_frames = 0
		else:
			_braked_frames = 0
	else:
		_braked_frames = 0
		state.angular_velocity = w * (1.0 - dw / spin)
		# Brake the roll itself too, not only the spin: braking spin alone was
		# undone each step by ground friction spinning it back up from the
		# forward speed, so a stone crept down a 2 degree slope for ever.
		var up := -SandboxPhysics.gravity_at(state.transform.origin).normalized()
		var v := state.linear_velocity
		var flat := v - up * v.dot(up)
		var fl := flat.length()
		# Only round stones really rolling along on one thing: on sticks and
		# logs (which have their own tuning) it made them jitter on stones.
		if shape_kind == Shape.SPHERE and fl > 0.005 and fl > 0.6 * spin * r and pairs.size() == 1:
			state.linear_velocity = v - flat * (minf(dw * r, fl) / fl)


## Air pushes back on big light things (a leaf flutters down, a stone doesn't).
## Uses the area facing the wind; never more than makes it move with the air.
func _air_drag(state: PhysicsDirectBodyState3D, dt: float) -> void:
	if SandboxPhysics.wind_provider.is_valid() and (Engine.get_physics_frames() + get_instance_id()) % 30 == 0:
		_wind = SandboxPhysics.wind_at(state.transform.origin)
	var moving := state.linear_velocity.length_squared() > 0.09
	# Right above the ground the air hardly moves: at the height of a lying stone
	# there is about a third of the wind that a face feels.
	var wind := _wind if touching.is_empty() else _wind * float(SandboxPhysics.t("air", "wind_on_the_ground", 0.3))
	var v := state.linear_velocity - wind
	var sp := v.length()
	if sp < 0.3:
		return
	var local := state.transform.basis.inverse() * (v / sp)
	var area: float
	match shape_kind:
		Shape.SPHERE:
			area = PI * size.x * size.x * 0.25
		Shape.CYLINDER:
			area = absf(local.y) * PI * size.x * size.x * 0.25 + sqrt(maxf(0.0, 1.0 - local.y * local.y)) * size.x * size.y
		_:
			area = absf(local.x) * size.y * size.z + absf(local.y) * size.x * size.z + absf(local.z) * size.x * size.y
	var k: float = 0.5 * float(SandboxPhysics.t("air", "density", 1.8)) * float(SandboxPhysics.t("air", "drag", 1.0)) * area
	var push := k * sp * sp / maxf(mass, 1e-4)
	# Wind too weak to drag a resting thing along must not touch it, or it never sleeps.
	if not moving and push < mat.friction * state.total_gravity.length():
		return
	state.linear_velocity -= v / sp * minf(push * dt, sp)


func _push_velocity(v: Vector3, w: Vector3) -> void:
	_v_hist[_v_idx] = v
	_w_hist[_v_idx] = w
	_v_idx = (_v_idx + 1) % 3


## Average over the last 3 steps. Jitter flips sign every step and cancels out;
## real rubbing (a few strokes per second) passes almost untouched.
func _avg_velocity() -> Vector3:
	return (_v_hist[0] + _v_hist[1] + _v_hist[2]) / 3.0


func _avg_angular() -> Vector3:
	return (_w_hist[0] + _w_hist[1] + _w_hist[2]) / 3.0


func _age_pair_forces(pairs: Dictionary, dt: float) -> void:
	for id in _pair_hist.keys():
		var h: Array = _pair_hist[id]
		h.push_back((pairs[id][1] / dt) if pairs.has(id) else 0.0)
		h.pop_front()
		if h[0] == 0.0 and h[1] == 0.0 and h[2] == 0.0:
			_pair_hist.erase(id)
	for id in pairs.keys():
		if not _pair_hist.has(id):
			_pair_hist[id] = [0.0, 0.0, pairs[id][1] / dt]


func _pair_force(id: int) -> float:
	var h: Array = _pair_hist.get(id, [0.0, 0.0, 0.0])
	return (h[0] + h[1] + h[2]) / 3.0


func _is_supported(contacts: Dictionary) -> bool:
	for c in contacts.values():
		if not is_instance_valid(c):
			continue
		if c is StaticBody3D or (c is RigidBody3D and c.freeze):
			return true
	return false


## Velocity before the latest collision step, whether or not this body already
## ran its own update this frame.
func velocity_before(frame: int) -> Vector3:
	return _older_velocity if _vel_frame == frame else prev_velocity


func _material_of(other: Object) -> SandboxMaterial:
	if other is SandboxObject:
		return other.mat
	if other.has_method("get_sandbox_material"):
		return other.get_sandbox_material()
	return SandboxPhysics.material("stone")


func _abrade(work: float) -> void:
	var rate: float = SandboxPhysics.t("abrasion", "rate", 0.00004)
	var max_sharp: float = SandboxPhysics.t("abrasion", "max_sharpness", 1.0)
	sharpness = min(max_sharp, sharpness + work * rate)


## Contact impulses aren't reported equally on both sides (the engine splits them
## over contact points, and a stone pinned on an anvil feels the hammer's full
## momentum). So both sides report, each report can damage both bodies, and per
## pair per frame only the strongest report counts.
func _check_impact(impulse: float, other: Object, other_mat: SandboxMaterial) -> void:
	var other_sharp := 0.0
	if other is SandboxObject:
		other_sharp = other.sharpness
		other.take_impact(get_instance_id(), impulse, mat, sharpness)
	take_impact(other.get_instance_id(), impulse, other_mat, other_sharp)


var _hit_frame := -1
var _hits := {}


func take_impact(from_id: int, impulse: float, other_mat: SandboxMaterial, other_sharp: float) -> void:
	var frame := Engine.get_physics_frames()
	if frame != _hit_frame:
		_hit_frame = frame
		_hits.clear()
	var already: float = _hits.get(from_id, 0.0)
	if impulse <= already:
		return
	_hits[from_id] = impulse
	var dmg := _impact_damage(impulse, other_mat, other_sharp) - _impact_damage(already, other_mat, other_sharp)
	# Lying on the ground, a tough or bendy thing can't bend round the hit, so
	# it squashes instead of snapping (a log dropped on a board or a leaf). Brittle
	# things still crack on an anvil: that is how knapping works.
	if mat.brittleness < 0.35 and _is_supported(touching):
		dmg *= float(SandboxPhysics.t("impact", "supported_damage_factor", 0.15))
	apply_damage(dmg)


func _impact_damage(impulse: float, other_mat: SandboxMaterial, other_sharp: float) -> float:
	var min_imp: float = SandboxPhysics.t("impact", "min_impulse", 1.5)
	var threshold: float = max(min_imp, mat.toughness * pow(max(mass, 0.01), 0.33))
	threshold = maxf(threshold, mass * float(SandboxPhysics.t("impact", "safe_drop_speed", 3.5)))
	if impulse <= threshold:
		return 0.0
	var hardness_factor := clampf((other_mat.hardness + 0.5) / (mat.hardness + 0.5), 0.3, 3.0)
	var dmg := (impulse - threshold) * float(SandboxPhysics.t("impact", "damage_per_impulse", 0.08))
	return dmg * hardness_factor * (1.0 + 2.0 * other_sharp) / max(mat.toughness, 0.1)


func apply_damage(amount: float) -> void:
	if amount <= 0.0 or _breaking:
		return
	integrity -= amount
	if integrity <= 0.0:
		_breaking = true
		break_apart.call_deferred()


## Splits into two halves along the long side. Brittle materials get sharp edges.
func break_apart() -> void:
	if not is_inside_tree():
		return
	var min_piece: float = SandboxPhysics.t("impact", "min_piece_size", 0.03)
	var piece_size := size
	var axis := long_axis_local()
	match shape_kind:
		Shape.SPHERE:
			piece_size = size * pow(0.5, 1.0 / 3.0)
		Shape.CYLINDER:
			if axis == Vector3.UP:
				piece_size.y *= 0.5
			else:
				piece_size.x *= 0.5
		_:
			piece_size = size - axis * size * 0.5
	var piece_kind := shape_kind
	if shape_kind == Shape.BOWL:
		# A pot breaks into curved-ish shards; flat boxes will do.
		piece_kind = Shape.BOX
		piece_size = Vector3(size.x * 0.5, size.y * 0.7, ClayForm.wall(size))
		axis = Vector3.RIGHT
		water_kg = 0.0
	var pieces: Array = []
	var piece_min: float = piece_size.x if piece_kind != Shape.BOX else min(piece_size.x, min(piece_size.y, piece_size.z))
	if piece_min >= min_piece:
		var sharp_gain: float = mat.brittleness * float(SandboxPhysics.t("impact", "sharp_bonus_on_break", 0.5))
		# Pieces must not start inside each other: overlapping halves were shot
		# apart by the engine at hundreds of m/s.
		var gap: float = 0.003
		var offset := global_transform.basis * (axis * (max_dimension() * 0.25 + gap))
		if shape_kind == Shape.SPHERE:
			offset = global_transform.basis * Vector3(piece_size.x * 0.5 + gap, 0, 0)
		for side in [-1.0, 1.0]:
			var p := SandboxObject.create(mat.name, piece_kind, piece_size)
			get_parent().add_child(p)
			p.global_transform = Transform3D(global_transform.basis, global_position + offset * side)
			p.temperature = temperature
			p.hotspot_temp = hotspot_temp
			p.wetness = wetness
			p.sharpness = min(1.0, sharpness + sharp_gain)
			p.linear_velocity = linear_velocity + offset.normalized() * side * 0.5
			p.angular_velocity = angular_velocity
			if burning:
				p.ignite()
			pieces.append(p)
	broke.emit(self, pieces)
	queue_free()


# ---------------------------------------------------------------- heat & fire

func heat_capacity() -> float:
	return max(mass * mat.specific_heat, 1.0)


func ignite() -> void:
	if burning or not mat.can_burn():
		return
	if wetness > float(SandboxPhysics.t("heat", "wet_blocks_burning_above", 0.35)):
		return
	burning = true
	temperature = max(temperature, mat.ignition_temp)
	hotspot_temp = max(hotspot_temp, mat.burn_temp)
	_show_flame(true)
	ignited.emit(self)


func extinguish() -> void:
	if not burning:
		return
	burning = false
	_show_flame(false)
	extinguished.emit(self)


## Fuel ran out. Leaves a little ash behind.
func burn_out() -> void:
	burning = false
	burnt_out.emit(self)
	var ash_name: String = SandboxPhysics.t("fire", "ash_material", "ash")
	var ash_size := Vector3.ONE * clampf(max_dimension() * 0.2, 0.02, 0.15)
	ash_size.y *= 0.3
	if is_inside_tree() and get_parent():
		var ash := SandboxObject.create(ash_name, Shape.BOX, ash_size)
		get_parent().add_child(ash)
		ash.global_position = global_position
		ash.temperature = temperature
		ash.hotspot_temp = hotspot_temp
	queue_free()


## What touch would feel: the hotter of bulk and rubbing spot.
func touch_temperature() -> float:
	return max(temperature, hotspot_temp)


func update_visual_state() -> void:
	var glow_start: float = SandboxPhysics.t("heat", "glow_start_temp", 250.0)
	var hot := touch_temperature()
	var own := mass - water_kg
	var col := mat.color.lerp(Color(0.12, 0.08, 0.05), clampf(1.0 - own / max(initial_mass, 0.0001), 0.0, 0.9))
	# Cooking browns it.
	if mat.changes.has("cook"):
		col = col.lerp(Color(0.45, 0.25, 0.12), MaterialChanges.cooked(self) * 0.8)
	col = col.darkened(wetness * 0.3)
	_render_mat.albedo_color = col
	if hot > glow_start:
		var k := clampf((hot - glow_start) / 600.0, 0.0, 1.0)
		_render_mat.emission_enabled = true
		_render_mat.emission = Color(1.0, 0.3 + 0.4 * k, 0.05)
		_render_mat.emission_energy_multiplier = k * 3.0
	else:
		_render_mat.emission_enabled = false
	var s := pow(clampf(own / max(initial_mass, 0.0001), 0.15, 1.0), 1.0 / 3.0)
	_mesh_instance.scale = Vector3.ONE * s
	if _flame:
		var f := 0.8 + 0.4 * sin(Time.get_ticks_msec() * 0.02 + get_instance_id())
		_flame.scale = Vector3.ONE * f * clampf(pow(mass, 1.0 / 3.0) * 1.2 * mat.flammability + 0.2, 0.3, 3.0)


func _show_flame(on: bool) -> void:
	if on and _flame == null:
		_flame = Node3D.new()
		_flame.name = "Flame"
		var cone := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.0
		cm.bottom_radius = 0.07
		cm.height = 0.3
		cm.radial_segments = 5
		cm.rings = 1
		cone.mesh = cm
		cone.position.y = 0.15
		var fm := StandardMaterial3D.new()
		fm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		fm.albedo_color = Color(1.0, 0.55, 0.1, 0.8)
		fm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		fm.emission_enabled = true
		fm.emission = Color(1.0, 0.5, 0.1)
		cone.material_override = fm
		_flame.add_child(cone)
		# Lights are expensive: only the first few fires get one.
		if _flame_lights < int(SandboxPhysics.t("fire", "visual_max_lights", 12)):
			var light := OmniLight3D.new()
			light.light_color = Color(1.0, 0.6, 0.25)
			light.light_energy = 1.0
			light.omni_range = 3.0
			light.position.y = 0.2
			_flame.add_child(light)
			_flame_lights += 1
			_has_light = true
		# Flame points "up" away from gravity, not along the object.
		_flame.top_level = true
		add_child(_flame)
	elif not on and _flame != null:
		_drop_flame()


func _drop_flame() -> void:
	if _has_light:
		_flame_lights = max(0, _flame_lights - 1)
		_has_light = false
	if _flame:
		_flame.queue_free()
		_flame = null


func _process(_delta: float) -> void:
	if _flame:
		var up := -SandboxPhysics.gravity_at(global_position).normalized()
		if up == Vector3.ZERO:
			up = Vector3.UP
		_flame.global_transform = Transform3D(Basis(Quaternion(Vector3.UP, up)), global_position)


## Moves a freshly spawned thing up until it doesn't stick into the ground or
## anything else. Spawned half inside a slope, the engine shoved it out at speed:
## items jumped up by themselves and the hit could break them.
## Something much heavier rolling over a small thing (a log over a resin ball,
## a body standing on it, which counts as endlessly heavy) can squash it halfway
## into the ground, and the one-sided terrain can't push back from there, so it
## would drop out of the world. While (and shortly after) that happens, check it
## hasn't ended up under the ground and put it back on top.
var _stood_on_frames := 0
## How many hands hold it now (set by Hand).
var hands_holding := 0

## Thin flat things (a board lying flat, 4 cm) slowly sank into the triangle
## ground of the 150 km planet: 24 km out, positions only step every 2 mm and the
## engine's contact push-out loses a little each step, until the middle passed
## under the one-sided surface and the board fell out of the world. A cheap
## look straight down every few steps lifts it back onto the surface.
func _thin_on_ground(state: PhysicsDirectBodyState3D, pairs: Dictionary) -> void:
	if pairs.is_empty() or shape_kind == Shape.BOWL or hands_holding > 0:
		return
	if min_dimension() >= float(SandboxPhysics.t("contact", "thin_check_below", 0.06)):
		return
	if (Engine.get_physics_frames() + get_instance_id()) % 4 != 0:
		return
	var o := state.transform.origin
	var g := SandboxPhysics.gravity_at(o)
	var up := -g.normalized() if g.length() > 0.01 else Vector3.UP
	var b := state.transform.basis.orthonormalized()
	var half: float
	match shape_kind:
		Shape.SPHERE:
			half = size.x * 0.5
		Shape.CYLINDER:
			var c := absf(b.y.dot(up))
			half = 0.5 * (c * size.y + sqrt(maxf(0.0, 1.0 - c * c)) * size.x)
		_:
			half = 0.5 * (absf(b.x.dot(up)) * size.x + absf(b.y.dot(up)) * size.y + absf(b.z.dot(up)) * size.z)
	var q := PhysicsRayQueryParameters3D.create(o + up * 0.5, o - up * (half + 0.01), 1)
	q.exclude = [get_rid()]
	var hit := state.get_space_state().intersect_ray(q)
	if hit.is_empty() or (hit["normal"] as Vector3).dot(up) < 0.5 or not FlexBody._is_one_sided(hit):
		return
	var height := (o - (hit["position"] as Vector3)).dot(up)
	if height >= half * 0.5:
		return
	var t := state.transform
	t.origin += up * (half + 0.002 - height)
	state.transform = t
	var v := state.linear_velocity
	if v.dot(up) < 0.0:
		state.linear_velocity = v - up * v.dot(up)


func _unsquash_from_ground(state: PhysicsDirectBodyState3D) -> void:
	for id in touching:
		var other: Object = touching[id]
		if other is CharacterBody3D or (other is RigidBody3D and (other as RigidBody3D).mass > mass * 3.0):
			_stood_on_frames = 30
			break
	if _stood_on_frames <= 0:
		return
	_stood_on_frames -= 1
	var o := state.transform.origin
	var g := SandboxPhysics.gravity_at(o)
	var up := -g.normalized() if g.length() > 0.01 else Vector3.UP
	var q := PhysicsRayQueryParameters3D.create(o + up * 1.0, o, 1)
	var hit := state.get_space_state().intersect_ray(q)
	if hit.is_empty() or (hit["normal"] as Vector3).dot(up) < 0.3:
		return
	var col: Object = hit["collider"]
	if not col is CollisionObject3D:
		return
	var owner_id: int = (col as CollisionObject3D).shape_find_owner(int(hit["shape"]))
	var shp: Shape3D = (col as CollisionObject3D).shape_owner_get_shape(owner_id, 0)
	if not shp is ConcavePolygonShape3D:
		return   # under a log or a rock, not under the ground
	var t := state.transform
	t.origin = (hit["position"] as Vector3) + up * (max_dimension() * 0.5 + 0.005)
	state.transform = t
	var v := state.linear_velocity
	if v.dot(up) < 0.0:
		state.linear_velocity = v - up * v.dot(up)


func lift_clear(up: Vector3 = Vector3.UP, max_lift: float = 1.5) -> void:
	if not is_inside_tree():
		return
	var space := get_world_3d().direct_space_state
	var q := PhysicsShapeQueryParameters3D.new()
	var cs: CollisionShape3D = null
	for c in get_children():
		if c is CollisionShape3D and not c.is_queued_for_deletion():
			cs = c
			break
	if cs == null:
		return
	q.shape = cs.shape
	q.exclude = [get_rid()]
	q.collision_mask = collision_mask
	q.margin = 0.0
	var lifted := 0.0
	while lifted <= max_lift:
		q.transform = global_transform
		var pts := space.collide_shape(q, 8)
		var deepest := 0.0
		var i := 0
		while i + 1 < pts.size():
			deepest = maxf(deepest, (pts[i] as Vector3).distance_to(pts[i + 1]))
			i += 2
		if deepest < 0.003:
			break
		var dz := maxf(deepest, 0.01)
		global_position += up * dz
		lifted += dz
	if lifted > 0.0:
		reset_physics_interpolation()
		linear_velocity = Vector3.ZERO
		angular_velocity = Vector3.ZERO


# ---------------------------------------------------------------- LOD

func set_dormant(on: bool) -> void:
	if on == dormant:
		return
	dormant = on
	if on:
		freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		freeze = true
	else:
		freeze = false
		sleeping = false


## Turns into another material in place (wet clay drying hard, meat to charcoal).
## Keeps its mass, shape, temperature and doses; only what it is made of changes.
func change_material(new_name: String) -> void:
	var old := mat.name
	var m := SandboxPhysics.material(new_name)
	if m == null or m == mat:
		return
	mat = m
	name = "%s_%s" % [mat.name, Shape.keys()[shape_kind].to_lower()]
	var pm := PhysicsMaterial.new()
	pm.friction = mat.friction
	pm.bounce = 0.05 if mat.hardness > 3.0 else 0.0
	physics_material_override = pm
	if burning and not mat.can_burn():
		extinguish()
	if _render_mat:
		_render_mat.albedo_color = mat.color
	changed_material.emit(self, old)


## Energy a body gets from 1 kg of this right now (cooked meat gives more).
func food_kcal_per_kg() -> float:
	return MaterialChanges.kcal_per_kg(self)


## 0..1: how much of a sick stomach this carries (raw meat high, cooked none).
func food_germs() -> float:
	return MaterialChanges.germs(self)
