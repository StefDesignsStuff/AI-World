class_name FlexLeaves
extends RefCounted
## Leaves on a bendy branch (a FlexBody). While they stay on, a leaf is only a
## picture that rides on its branch bit, so a tree full of them costs nothing.
## It becomes a real loose "leaf" item when:
##   - the branch is shaken hard (bit moving faster than leaves.shake_speed),
##   - a hand grabs right next to it (plucking),
##   - the branch snaps (leaves on the broken-off piece go with that piece).

var fb: FlexBody
var items: Array = []    ## [bit index, offset at rest (world), branch direction at rest]
var _mm: MultiMeshInstance3D
var _rng := RandomNumberGenerator.new()
const LEAF_SIZE := Vector2(0.12, 0.07)


static func grow(on: FlexBody, count: int, rng_seed: int = 0) -> FlexLeaves:
	var l := FlexLeaves.new()
	l.fb = on
	# Same branch in the same place grows the same leaves (and tests repeat).
	l._rng.seed = rng_seed if rng_seed != 0 else hash(Vector3i((on.world(0) * 100.0).round()))
	var n := on.pos.size()
	for k in count:
		# From a third of the way out to the tip, where real leaves sit.
		var idx := clampi(int(lerpf(n * 0.35, n - 1, l._rng.randf())), 1, n - 1)
		var d := (on.pos[idx] - on.pos[idx - 1]).normalized()
		var side := d.cross(Vector3.UP if absf(d.dot(Vector3.UP)) < 0.9 else Vector3.RIGHT).normalized()
		side = side.rotated(d, l._rng.randf_range(-PI, PI))
		var off := side * (on.radius + LEAF_SIZE.x * 0.5) + d * l._rng.randf_range(-0.02, 0.02)
		l.items.append([idx, off, d])
	on.leaves = l
	return l


func build_render(parent: Node3D) -> void:
	_mm = MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	var q := QuadMesh.new()
	q.size = LEAF_SIZE
	mm.mesh = q
	var m := StandardMaterial3D.new()
	m.albedo_color = SandboxPhysics.material("leaf").color
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.roughness = 0.8
	_mm.material_override = m
	_mm.multimesh = mm
	parent.add_child(_mm)


func update_render() -> void:
	if _mm == null:
		return
	var mm := _mm.multimesh
	if mm.instance_count != items.size():
		mm.instance_count = items.size()
	for k in items.size():
		mm.set_instance_transform(k, local_transform(k))


## Where leaf k is now: it turns with its bit of branch.
func world_transform(k: int) -> Transform3D:
	var xf := local_transform(k)
	xf.origin += fb.origin
	return xf


## The same, relative to the branch's own origin (how it is drawn).
func local_transform(k: int) -> Transform3D:
	var it: Array = items[k]
	var idx: int = it[0]
	var d := (fb.pos[idx] - fb.pos[idx - 1]).normalized()
	var q := Quaternion(it[2], d) if (it[2] as Vector3).dot(d) > -0.999 else Quaternion()
	var off: Vector3 = q * (it[1] as Vector3)
	var x := off.normalized()
	var y := x.cross(d).normalized()
	if y.length() < 0.5:
		y = Vector3.UP
	var z := x.cross(y)
	return Transform3D(Basis(x, y, z), fb.pos[idx] + off)


## Called every physics frame while the branch is awake.
func step(dt: float) -> void:
	if items.is_empty():
		return
	var shake: float = SandboxPhysics.t("plants", "leaf_shake_speed", 2.5)
	var rate: float = SandboxPhysics.t("plants", "leaf_drop_rate", 3.0)
	var h := fb._last_h
	var k := items.size() - 1
	while k >= 0:
		var idx: int = items[k][0]
		var v: float = (fb.pos[idx] - fb.prev[idx]).length() / maxf(h, 1e-4)
		if v > shake and _rng.randf() < rate * dt * (v / shake) * (v / shake):
			detach(k)
		k -= 1


## Turns leaf k into a loose leaf item. Returns it.
func detach(k: int) -> SandboxObject:
	var xf := world_transform(k)
	var idx: int = items[k][0]
	var vel: Vector3 = (fb.pos[idx] - fb.prev[idx]) / maxf(fb._last_h, 1e-4)
	items.remove_at(k)
	if not fb.is_inside_tree() or fb.get_parent() == null:
		return null
	var o := ObjectFactory.make("leaf") as SandboxObject
	fb.get_parent().add_child(o)
	# The leaf item is a flat box lying in its local XZ plane.
	o.global_transform = Transform3D(Basis(xf.basis.x, xf.basis.z, -xf.basis.y).orthonormalized(), xf.origin)
	o.linear_velocity = vel.limit_length(8.0)
	o.temperature = fb.temperature
	fb.leaf_dropped.emit(fb, o)
	return o


## The leaf nearest to `p`, if one is within `within` metres (-1 if none).
func nearest(p: Vector3, within: float) -> int:
	var best := -1
	var best_d := within
	for k in items.size():
		var d := world_transform(k).origin.distance_to(p)
		if d < best_d:
			best_d = d
			best = k
	return best


## The branch broke after bit `i`: leaves further out move to the broken piece.
func split(i: int, piece: FlexBody) -> void:
	var keep: Array = []
	var moved: Array = []
	for it in items:
		if it[0] > i:
			moved.append([it[0] - (i + 1), it[1], it[2]])
		else:
			keep.append(it)
	items = keep
	if piece == null:
		return
	var moved_ok: Array = []
	for it in moved:
		if it[0] >= 1:
			moved_ok.append(it)
	if moved_ok.is_empty():
		return
	var l := FlexLeaves.new()
	l.fb = piece
	l.items = moved_ok
	piece.leaves = l
	if piece._multimesh != null:
		l.build_render(piece)
