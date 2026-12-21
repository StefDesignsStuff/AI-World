class_name PlanetProps
extends RefCounted
## Low-poly meshes for the things scattered on the planet.
## Built in code (no asset files), flat shaded with vertex colour gradients.
## Each mesh stands on its local origin with +Y as up.
##
## Trees are made of "blades": thin folded leaves that droop from the trunk,
## dark at the root and bright at the tip. Every tree has a "near" version and a
## cheap "far" version that is swapped in at a distance.

const BARK := Color(0.30, 0.20, 0.14)
const BARK_DARK := Color(0.18, 0.13, 0.10)
const STONE := Color(0.50, 0.49, 0.47)
const BERRY := Color(0.70, 0.10, 0.22)

# [root colour, tip colour] per foliage type
const PINE_LEAF := [Color(0.05, 0.22, 0.20), Color(0.30, 0.62, 0.36)]
const TREE_LEAF := [Color(0.10, 0.30, 0.10), Color(0.62, 0.80, 0.22)]
const JUNGLE_LEAF := [Color(0.03, 0.22, 0.08), Color(0.35, 0.75, 0.18)]
const BUSH_LEAF := [Color(0.08, 0.30, 0.10), Color(0.45, 0.72, 0.25)]
const CACTUS := [Color(0.20, 0.40, 0.22), Color(0.42, 0.62, 0.32)]


static func build_all(p_seed: int) -> Dictionary:
	return {
		"tree": broadleaf_tree(), "tree_far": broadleaf_tree_far(),
		"pine": pine_tree(), "pine_far": pine_tree_far(),
		"jungle": jungle_tree(), "jungle_far": jungle_tree_far(),
		"bush": bush(),
		"rock": rock(p_seed),
		"cactus": cactus(),
	}


static func _begin() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


## Triangle with one colour per corner (gives the gradient). Faces away from `inside`.
static func _tri3(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3,
		ca: Color, cb: Color, cc: Color, inside: Vector3) -> void:
	var n := (b - a).cross(c - a)
	if n.dot((a + b + c) / 3.0 - inside) < 0.0:
		var t := b; b = c; c = t
		var tc := cb; cb = cc; cc = tc
		n = -n
	n = n.normalized()
	st.set_normal(n)
	st.set_color(ca); st.add_vertex(a)
	st.set_color(cc); st.add_vertex(c)
	st.set_color(cb); st.add_vertex(b)


## A ring of `seg` points at height y.
static func _ring(r: float, y: float, seg: int, twist := 0.0) -> Array:
	var pts := []
	for i in seg:
		var a := TAU * float(i) / seg + twist
		pts.append(Vector3(cos(a) * r, y, sin(a) * r))
	return pts


## Frustum between two rings (r1 at y1, r2 at y2). r2 = 0 makes a cone.
static func _frustum(st: SurfaceTool, r1: float, y1: float, r2: float, y2: float,
		seg: int, c1: Color, c2: Color) -> void:
	var bot := _ring(r1, y1, seg)
	var top := _ring(r2, y2, seg, PI / seg)
	var axis := Vector3(0, (y1 + y2) * 0.5, 0)
	for i in seg:
		var j := (i + 1) % seg
		if r2 <= 0.001:
			_tri3(st, bot[i], bot[j], Vector3(0, y2, 0), c1, c1, c2, axis)
		else:
			_tri3(st, bot[i], bot[j], top[i], c1, c1, c2, axis)
			_tri3(st, bot[j], top[j], top[i], c1, c2, c2, axis)


## A thin branch from `from` to `to`, added into `st`.
static func _branch(st: SurfaceTool, from: Vector3, to: Vector3, r: float) -> void:
	var b := _begin()
	var d := to - from
	_frustum(b, r, 0.0, r * 0.6, d.length(), 4, BARK, BARK)
	st.append_from(b.commit(), 0, Transform3D(Basis(Quaternion(Vector3.UP, d.normalized())), from))


## A drooping folded leaf blade from `root`, pointing along `dir` (horizontal),
## `length` long, `width` wide, tip dropping by `droop` x length.
static func _blade(st: SurfaceTool, root: Vector3, dir: Vector3, length: float,
		width: float, droop: float, lift: float, cols: Array, rng: RandomNumberGenerator) -> void:
	dir = dir.normalized()
	var side := dir.cross(Vector3.UP).normalized()
	var shade := rng.randf_range(0.85, 1.12)
	var c_root: Color = cols[0] * shade
	var c_tip: Color = cols[1] * shade
	c_root.a = 1.0
	c_tip.a = 1.0
	var c_mid := c_root.lerp(c_tip, 0.55)
	var mid := root + dir * length * 0.45 + Vector3.UP * length * lift
	var tip := root + dir * length - Vector3.UP * length * droop
	var ml := mid + side * width * 0.5 - Vector3.UP * width * 0.12
	var mr := mid - side * width * 0.5 - Vector3.UP * width * 0.12
	var ridge := mid + Vector3.UP * width * 0.12
	var below := mid - Vector3.UP * width  # only used to make faces point up
	_tri3(st, root, ml, ridge, c_root, c_mid, c_mid, below)
	_tri3(st, root, ridge, mr, c_root, c_mid, c_mid, below)
	_tri3(st, ml, tip, ridge, c_mid, c_tip, c_mid, below)
	_tri3(st, ridge, tip, mr, c_mid, c_tip, c_mid, below)


## A lumpy low-poly ball: subdivided icosahedron pushed in and out by smooth noise.
static func _lump(st: SurfaceTool, center: Vector3, size: Vector3, col: Color,
		p_seed: int, levels: int, jitter: float) -> void:
	var ico := Planet.icosphere(levels)
	var v: PackedVector3Array = ico[0]
	var f: PackedInt32Array = ico[1]
	var noise := FastNoiseLite.new()
	noise.seed = p_seed
	noise.frequency = 0.9
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed
	for i in v.size():
		var d := v[i]
		v[i] = center + d * (1.0 + jitter * noise.get_noise_3dv(d * 1.7)) * size
	for i in range(0, f.size(), 3):
		var shade := col * rng.randf_range(0.92, 1.06)
		shade.a = 1.0
		_tri3(st, v[f[i]], v[f[i + 1]], v[f[i + 2]], shade, shade, shade, center)


# ------------------------------------------------------------------- trees

## Tall thin conifer with tiers of drooping blades that get shorter upwards.
static func pine_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 101
	var st := _begin()
	var h := 10.0
	_frustum(st, 0.2, 0.0, 0.05, h, 6, BARK_DARK, BARK)
	var tiers := 8
	for t in tiers:
		var k := float(t) / (tiers - 1)
		var y := lerpf(2.4, h - 0.6, k)
		var length := lerpf(2.8, 0.7, k)
		var count := 7 if t < tiers - 2 else 5
		var twist := rng.randf() * TAU
		for b in count:
			var a := twist + TAU * b / count
			_blade(st, Vector3(0, y, 0), Vector3(cos(a), 0, sin(a)), length, length * 0.42, 0.55, 0.05, PINE_LEAF, rng)
	_frustum(st, 0.25, h - 0.7, 0.0, h + 0.6, 5, PINE_LEAF[0], PINE_LEAF[1])
	return st.commit()


static func pine_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.2, 0.0, 0.08, 3.0, 4, BARK_DARK, BARK)
	_frustum(st, 2.6, 2.0, 0.0, 10.6, 6, PINE_LEAF[0], PINE_LEAF[1])
	return st.commit()


## Slim leafy tree: thin trunk, two side branches, three clumps of blades
## arranged like layered umbrellas (upper ring points up-out, lower droops).
static func broadleaf_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 202
	var st := _begin()
	var h := 6.5
	_frustum(st, 0.22, 0.0, 0.08, h, 6, BARK_DARK, BARK)
	var clumps := [[Vector3(0, h, 0), 1.0], [Vector3(1.1, h - 1.5, 0.4), 0.75], [Vector3(-0.9, h - 2.4, -0.6), 0.65]]
	for cl in clumps:
		var c: Vector3 = cl[0]
		var s: float = cl[1]
		if c.x != 0.0:
			_branch(st, Vector3(0, c.y - 1.0, 0), c, 0.08)
		for ring in 2:
			var count := 6 if ring == 0 else 8
			var twist := rng.randf() * TAU
			for i in count:
				var a := twist + TAU * i / count
				var dir := Vector3(cos(a), 0, sin(a))
				if ring == 0:
					_blade(st, c + Vector3(0, 0.3, 0) * s, dir, 1.7 * s, 1.1 * s, 0.25, 0.35, TREE_LEAF, rng)
				else:
					_blade(st, c - Vector3(0, 0.2, 0) * s, dir, 2.4 * s, 1.2 * s, 0.6, 0.15, TREE_LEAF, rng)
	return st.commit()


static func broadleaf_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.22, 0.0, 0.08, 5.0, 4, BARK_DARK, BARK)
	_frustum(st, 2.4, 3.6, 0.9, 7.4, 6, TREE_LEAF[0], TREE_LEAF[1])
	return st.commit()


## Jungle giant: tall trunk, a crown of long drooping fronds plus a short upper
## ring, and a lower side crown on a branch.
static func jungle_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 303
	var st := _begin()
	var h := 12.0
	_frustum(st, 0.35, 0.0, 0.14, h, 7, BARK_DARK, BARK)
	var top := Vector3(0, h, 0)
	for i in 9:
		var a := TAU * i / 9.0 + rng.randf() * 0.3
		_blade(st, top, Vector3(cos(a), 0, sin(a)), 4.2, 1.5, 0.7, 0.25, JUNGLE_LEAF, rng)
	for i in 6:
		var a := TAU * i / 6.0 + 0.5
		_blade(st, top + Vector3(0, 0.4, 0), Vector3(cos(a), 0, sin(a)), 2.4, 1.0, 0.2, 0.45, JUNGLE_LEAF, rng)
	var low := Vector3(1.3, h * 0.62, 0.4)
	_branch(st, Vector3(0, h * 0.55, 0), low, 0.12)
	for i in 6:
		var a := TAU * i / 6.0
		_blade(st, low, Vector3(cos(a), 0, sin(a)), 2.6, 1.1, 0.65, 0.2, JUNGLE_LEAF, rng)
	return st.commit()


static func jungle_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.35, 0.0, 0.12, 11.0, 4, BARK_DARK, BARK)
	_frustum(st, 3.6, 10.0, 0.6, 12.6, 6, JUNGLE_LEAF[0], JUNGLE_LEAF[1])
	return st.commit()


## Tuft of upright blades with a few berries (future food).
static func bush() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 404
	var st := _begin()
	for i in 11:
		var a := TAU * i / 11.0 + rng.randf() * 0.4
		var dir := Vector3(cos(a), 0, sin(a))
		_blade(st, dir * rng.randf_range(0.0, 0.25), dir, rng.randf_range(0.6, 0.9), 0.4, -1.1, 0.75, BUSH_LEAF, rng)
	for i in 4:
		var a := TAU * i / 4.0 + 0.4
		_lump(st, Vector3(cos(a) * 0.45, 0.55, sin(a) * 0.45), Vector3.ONE * 0.11, BERRY, i, 0, 0.1)
	return st.commit()


## Scattered rock: 80-face lump.
static func rock(p_seed: int) -> ArrayMesh:
	var st := _begin()
	_lump(st, Vector3(0, 0.35, 0), Vector3(1.1, 0.75, 0.9), STONE, p_seed + 33, 1, 0.35)
	return st.commit()


## Test boulder: 320-face lump around the origin, about 1 m radius (scale it).
static func boulder(p_seed: int) -> ArrayMesh:
	var st := _begin()
	_lump(st, Vector3.ZERO, Vector3(1.0, 0.8, 0.9), STONE, p_seed, 2, 0.3)
	return st.commit()


static func cactus() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.3, 0.0, 0.25, 2.6, 7, CACTUS[0], CACTUS[1])
	_frustum(st, 0.25, 2.6, 0.0, 2.9, 7, CACTUS[1], CACTUS[1])
	var arm := _begin()
	_frustum(arm, 0.17, 0.0, 0.14, 0.9, 6, CACTUS[0], CACTUS[1])
	_frustum(arm, 0.14, 0.9, 0.0, 1.05, 6, CACTUS[1], CACTUS[1])
	st.append_from(arm.commit(), 0, Transform3D(Basis(), Vector3(0.55, 1.3, 0)))
	var joint := _begin()
	_frustum(joint, 0.15, 0.0, 0.15, 0.6, 6, CACTUS[0], CACTUS[0])
	st.append_from(joint.commit(), 0, Transform3D(Basis(Vector3.BACK, -PI / 2.0), Vector3(0.0, 1.3, 0)))
	return st.commit()
