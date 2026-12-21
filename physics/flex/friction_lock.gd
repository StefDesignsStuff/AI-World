class_name FrictionLock
extends RefCounted
## A rope wrap that has gripped (capstan friction).
##
## While locked, the wrapped particles ride along with the main body (cheap: no
## simulation), and every other body inside the wrap is held to the main body by a
## force-limited weld. If a hit or a pull needs more force than the friction can
## give, the wrap slips and the lock lets go. More turns, rougher materials and
## rope crossings (tucked ends) all raise the hold force. No recipes: a stone only
## stays on a stick because the wrap physically holds it.

var flex: FlexBody
var ref: SandboxObject
var members: Array = []            ## SandboxObjects inside the wrap (ref included)
var indices := PackedInt32Array()  ## rope particles that are part of the wrap
var turns: float = 0.0
var hold_force: float = 0.0        ## N the wrap can take before slipping
var slip_frames: int = 0
var max_load_seen: float = 0.0
var _rel: Dictionary = {}          ## instance_id -> Transform3D relative to ref


func capture() -> void:
	_rel.clear()
	for m in members:
		if m == ref:
			continue
		_rel[m.get_instance_id()] = ref.global_transform.affine_inverse() * m.global_transform


func is_valid() -> bool:
	if not is_instance_valid(ref) or not ref.is_inside_tree():
		return false
	for m in members:
		if not is_instance_valid(m) or not m.is_inside_tree():
			return false
	return true


func is_bundle() -> bool:
	return members.size() > 1


## Rope segments right outside the wrap (where an outside pull arrives).
func boundary_segments(particle_count: int) -> Array:
	var out: Array = []
	if indices.is_empty():
		return out
	var first := indices[0]
	var last := indices[indices.size() - 1]
	if first - 1 >= 0:
		out.append(first - 1)
	if last < particle_count - 1:
		out.append(last)
	return out


## Holds the bundle together. Returns false when the wrap slips.
func apply_weld(dt: float) -> bool:
	if not is_bundle():
		return true
	var beta: float = SandboxPhysics.t("knot", "weld_stiffness", 0.35)
	var max_slip: int = int(SandboxPhysics.t("knot", "slip_frames", 6))
	var over := false
	for m in members:
		if m == ref:
			continue
		var key: int = m.get_instance_id()
		if not _rel.has(key):
			continue
		var target: Transform3D = ref.global_transform * _rel[key]
		var inv_a: float = 0.0 if ref.freeze else 1.0 / ref.mass
		var inv_b: float = 0.0 if m.freeze else 1.0 / m.mass
		if inv_a + inv_b <= 0.0:
			continue
		# Linear part. Effective mass includes the lever arm on ref, otherwise a
		# long stick gets over-corrected and the weld explodes.
		var r: Vector3 = m.global_position - ref.global_position
		var v_ref_at: Vector3 = ref.linear_velocity + ref.angular_velocity.cross(r)
		var v_rel: Vector3 = m.linear_velocity - v_ref_at
		var pos_err: Vector3 = target.origin - m.global_position
		var ia_t: Basis = _inv_inertia(ref)
		var sk := _skew(r)
		var rot_term: Basis = sk * ia_t * sk
		var kmat := Basis(
			Vector3(inv_a + inv_b, 0, 0) - rot_term.x,
			Vector3(0, inv_a + inv_b, 0) - rot_term.y,
			Vector3(0, 0, inv_a + inv_b) - rot_term.z)
		var dv: Vector3 = (pos_err * beta / dt - v_rel) * 0.8
		var j: Vector3 = kmat.inverse() * dv if absf(kmat.determinant()) > 1e-12 else dv / (inv_a + inv_b)
		var limit := hold_force * dt
		var need := j.length()
		max_load_seen = max(max_load_seen, need / dt)
		if need > limit:
			j = j * (limit / need)
			over = true
		# Angular part.
		var q: Quaternion = (target.basis * m.global_transform.basis.inverse()).get_rotation_quaternion()
		var ang: float = q.get_angle()
		if ang > PI:
			ang -= TAU
		var rot_err: Vector3 = q.get_axis() * ang if absf(ang) > 1e-5 else Vector3.ZERO
		var w_rel: Vector3 = m.angular_velocity - ref.angular_velocity
		var ia: Basis = _inv_inertia(m)
		var ib: Basis = _inv_inertia(ref)
		var inv_i := Basis(ia.x + ib.x, ia.y + ib.y, ia.z + ib.z)
		var l := Vector3.ZERO
		if absf(inv_i.determinant()) > 1e-12:
			l = inv_i.inverse() * (rot_err * beta / dt - w_rel) * 0.8
		var lever: float = max(m.max_dimension(), 0.05) * 0.5
		var tlimit := hold_force * lever * dt
		if l.length() > tlimit:
			l = l * (tlimit / l.length())
			over = true
		if (j.length() > 1e-6 or l.length() > 1e-6):
			m.sleeping = false
			ref.sleeping = false
		if inv_b > 0.0:
			m.apply_central_impulse(j)
			m.apply_torque_impulse(l)
		if inv_a > 0.0:
			ref.apply_impulse(-j, r)
			ref.apply_torque_impulse(-l)
	if over:
		slip_frames += 1
		return slip_frames <= max_slip
	slip_frames = max(0, slip_frames - 1)
	return true


static func _skew(v: Vector3) -> Basis:
	return Basis(Vector3(0, v.z, -v.y), Vector3(-v.z, 0, v.x), Vector3(v.y, -v.x, 0))


## Total mass and members of every bundle this object is part of (for hands).
static func bundle_of(o: SandboxObject) -> Array:
	var out: Array = [o]
	var all: Array = SandboxPhysics.bonds.duplicate()
	for fb in SandboxPhysics.flex_bodies:
		if is_instance_valid(fb):
			all.append_array(fb.locks)
	var grew := true
	while grew:
		grew = false
		for l in all:
			if not l.is_bundle():
				continue
			var hit := false
			for m in l.members:
				if out.has(m):
					hit = true
					break
			if hit:
				for m in l.members:
					if is_instance_valid(m) and not out.has(m):
						out.append(m)
						grew = true
	return out


static func _inv_inertia(b: RigidBody3D) -> Basis:
	if b.freeze:
		return Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	var st := PhysicsServer3D.body_get_direct_state(b.get_rid())
	if st == null:
		return Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	return st.inverse_inertia_tensor
