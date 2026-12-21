class_name PlanetProps
extends RefCounted
## Low-poly meshes for the things scattered on the planet.
## Built in code (no asset files), flat shaded with vertex colours.
## Each mesh stands on its local origin with +Y as up.

const BARK := Color(0.40, 0.27, 0.17)
const LEAF := Color(0.25, 0.55, 0.20)
const PINE := Color(0.13, 0.36, 0.25)
const BUSH := Color(0.30, 0.52, 0.18)
const BERRY := Color(0.62, 0.12, 0.20)
const STONE := Color(0.50, 0.49, 0.47)
const CACTUS := Color(0.32, 0.55, 0.30)


static func build_all(p_seed: int) -> Dictionary:
	return {
		"tree": broadleaf_tree(),
		"pine": pine_tree(),
		"bush": bush(),
		"rock": rock(p_seed),
		"cactus": cactus(),
	}


static func _begin() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


## A ring of `seg` points at height y.
static func _ring(r: float, y: float, seg: int, twist := 0.0) -> Array:
	var pts := []
	for i in seg:
		var a := TAU * float(i) / seg + twist
		pts.append(Vector3(cos(a) * r, y, sin(a) * r))
	return pts


## Frustum between two rings (r1 at y1, r2 at y2). r2 = 0 makes a cone.
static func _frustum(st: SurfaceTool, r1: float, y1: float, r2: float, y2: float, seg: int, col: Color) -> void:
	var bot := _ring(r1, y1, seg)
	var top := _ring(r2, y2, seg, PI / seg)
	for i in seg:
		var j := (i + 1) % seg
		var axis := Vector3(0, (y1 + y2) * 0.5, 0)
		if r2 <= 0.001:
			Planet.add_tri(st, bot[i], bot[j], Vector3(0, y2, 0), axis, col)
		else:
			Planet.add_tri(st, bot[i], bot[j], top[i], axis, col)
			Planet.add_tri(st, bot[j], top[j], top[i], axis, col)
	# bottom cap
	for i in range(1, seg - 1):
		Planet.add_tri(st, bot[0], bot[i], bot[i + 1], Vector3(0, y1 + 1.0, 0), col.darkened(0.2))
	if r2 > 0.001:
		for i in range(1, seg - 1):
			Planet.add_tri(st, top[0], top[i], top[i + 1], Vector3(0, y2 - 1.0, 0), col)


## A lumpy low-poly ball (icosahedron with jittered corners).
static func _blob(st: SurfaceTool, center: Vector3, size: Vector3, col: Color, rng: RandomNumberGenerator, jitter := 0.18) -> void:
	var t := (1.0 + sqrt(5.0)) / 2.0
	var v := [Vector3(-1, t, 0), Vector3(1, t, 0), Vector3(-1, -t, 0), Vector3(1, -t, 0),
		Vector3(0, -1, t), Vector3(0, 1, t), Vector3(0, -1, -t), Vector3(0, 1, -t),
		Vector3(t, 0, -1), Vector3(t, 0, 1), Vector3(-t, 0, -1), Vector3(-t, 0, 1)]
	var f := [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
		1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
		3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
		4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
	for i in v.size():
		var p: Vector3 = v[i].normalized() * (1.0 + rng.randf_range(-jitter, jitter))
		v[i] = center + p * size
	for i in range(0, f.size(), 3):
		var shade := col * rng.randf_range(0.9, 1.08)
		shade.a = 1.0
		Planet.add_tri(st, v[f[i]], v[f[i + 1]], v[f[i + 2]], center, shade)


static func broadleaf_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var st := _begin()
	_frustum(st, 0.28, 0.0, 0.18, 3.2, 5, BARK)
	_blob(st, Vector3(0, 4.2, 0), Vector3(2.0, 1.8, 2.0), LEAF, rng)
	_blob(st, Vector3(0.7, 3.6, 0.4), Vector3(1.3, 1.1, 1.3), LEAF.lightened(0.05), rng)
	return st.commit()


static func pine_tree() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.22, 0.0, 0.15, 1.6, 5, BARK)
	_frustum(st, 1.9, 1.4, 0.0, 4.4, 7, PINE)
	_frustum(st, 1.5, 3.2, 0.0, 6.0, 7, PINE.lightened(0.04))
	_frustum(st, 1.0, 4.9, 0.0, 7.4, 7, PINE.lightened(0.08))
	return st.commit()


static func bush() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 22
	var st := _begin()
	_blob(st, Vector3(0, 0.45, 0), Vector3(0.9, 0.6, 0.9), BUSH, rng)
	_blob(st, Vector3(0.55, 0.35, 0.2), Vector3(0.55, 0.45, 0.55), BUSH.darkened(0.08), rng)
	# A few berries so you can spot future food bushes.
	for i in 4:
		var a := TAU * i / 4.0 + 0.4
		_blob(st, Vector3(cos(a) * 0.8, 0.55, sin(a) * 0.8), Vector3(0.12, 0.12, 0.12), BERRY, rng, 0.05)
	return st.commit()


static func rock(p_seed: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed + 33
	var st := _begin()
	_blob(st, Vector3(0, 0.4, 0), Vector3(1.1, 0.75, 0.9), STONE, rng, 0.3)
	return st.commit()


static func cactus() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.3, 0.0, 0.25, 2.6, 6, CACTUS)
	_frustum(st, 0.25, 2.6, 0.0, 2.85, 6, CACTUS)
	# one arm
	var arm := _begin()
	_frustum(arm, 0.17, 0.0, 0.14, 0.9, 6, CACTUS)
	var arm_mesh := arm.commit()
	st.append_from(arm_mesh, 0, Transform3D(Basis(), Vector3(0.45, 1.3, 0)))
	var joint := _begin()
	_frustum(joint, 0.15, 0.0, 0.15, 0.5, 6, CACTUS)
	st.append_from(joint.commit(), 0, Transform3D(Basis(Vector3.BACK, -PI / 2.0), Vector3(0.0, 1.3, 0)))
	return st.commit()
