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


## Folder for Blender models. A file named like a prop (pine.glb, tree.glb,
## jungle.glb, bush.glb, rock.glb, cactus.glb, plus *_far.glb for the cheap
## far-away versions) replaces the built-in model. See models/README.md.
const MODEL_DIR := "res://models/"


## All prop meshes. Values are Mesh. Names listed in `own_materials` came from
## Blender files and keep their own materials.
static func build_all(p_seed: int) -> Dictionary:
	var built := _built_in(p_seed)
	var own := []
	for pname in built.keys():
		var m := load_blender_model(pname)
		if m:
			built[pname] = m
			own.append(pname)
	built["own_materials"] = own
	return built


## Loads res://models/<name>.glb (or .gltf / .blend) and merges all its meshes
## into one Mesh, keeping their materials. Returns null if there is no file.
static func load_blender_model(pname: String) -> Mesh:
	for ext in ["glb", "gltf", "blend"]:
		var path := "%s%s.%s" % [MODEL_DIR, pname, ext]
		if not ResourceLoader.exists(path):
			continue
		var scene := load(path) as PackedScene
		if scene == null:
			push_warning("Could not load %s" % path)
			continue
		var root := scene.instantiate()
		var out := ArrayMesh.new()
		_collect_meshes(root, Transform3D.IDENTITY, out)
		root.free()
		if out.get_surface_count() > 0:
			print("Using Blender model ", path)
			return out
	return null


static func _collect_meshes(node: Node, xf: Transform3D, out: ArrayMesh) -> void:
	var here := xf
	if node is Node3D:
		here = xf * (node as Node3D).transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh:
		var mi := node as MeshInstance3D
		for s in mi.mesh.get_surface_count():
			var st := SurfaceTool.new()
			st.append_from(mi.mesh, s, here)
			st.commit(out)
			var mat := mi.get_active_material(s)
			if mat:
				out.surface_set_material(out.get_surface_count() - 1, mat)
	for c in node.get_children():
		_collect_meshes(c, here, out)


static func _built_in(p_seed: int) -> Dictionary:
	return {
		"tree": broadleaf_tree(), "tree_far": broadleaf_tree_far(),
		"pine": pine_tree(), "pine_far": pine_tree_far(),
		"jungle": jungle_tree(), "jungle_far": jungle_tree_far(),
		"bush": bush(),
		"rock": rock(p_seed),
		"cactus": cactus(),
		"fungus": fungus(), "fungus_far": fungus_far(),
		"coral": coral(),
		"kelp": kelp(),
		"emergent": emergent_tree(), "emergent_far": emergent_tree_far(),
		"fern": fern(),
		"log": fallen_log(),
		"spruce": spruce_tree(), "spruce_far": spruce_tree_far(),
		"birch": birch_tree(), "birch_far": birch_tree_far(),
		"moss": moss_mound(),
		"obsidian": obsidian(),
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

## Conifer: thin trunk with whorls of real branches; each branch carries a few
## drooping leaf blades along its length. Branches get shorter towards the top.
static func pine_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 101
	var st := _begin()
	var h := 7.0
	_frustum(st, 0.16, 0.0, 0.04, h, 6, BARK_DARK, BARK)
	var whorls := 7
	for w in whorls:
		var k := float(w) / (whorls - 1)
		var y := lerpf(1.6, h - 0.7, k)
		var length := lerpf(1.9, 0.5, k)
		var count := 5 if w < whorls - 2 else 4
		var twist := rng.randf() * TAU
		for b in count:
			var a := twist + TAU * b / count + rng.randf_range(-0.2, 0.2)
			var dir := Vector3(cos(a), 0, sin(a))
			var root := Vector3(0, y, 0)
			var tip := root + dir * length - Vector3.UP * length * 0.3
			_branch(st, root, tip, 0.045)
			for j in 3:
				var t := 0.4 + 0.3 * j
				var at := root.lerp(tip, t)
				var side := dir.rotated(Vector3.UP, (j - 1) * 0.5)
				_blade(st, at, side, length * 0.55, length * 0.28, 0.5, 0.05, PINE_LEAF, rng)
	# leader tuft
	for i in 4:
		var a := TAU * i / 4.0
		_blade(st, Vector3(0, h - 0.3, 0), Vector3(cos(a), 0, sin(a)), 0.5, 0.25, -0.6, 0.6, PINE_LEAF, rng)
	return st.commit()


static func pine_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.16, 0.0, 0.06, 2.0, 4, BARK_DARK, BARK)
	_frustum(st, 1.7, 1.4, 0.0, 7.2, 6, PINE_LEAF[0], PINE_LEAF[1])
	return st.commit()


## Leafy tree: short trunk that forks into four branches, each forking again,
## with a clump of leaf blades at every branch tip.
static func broadleaf_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 202
	var st := _begin()
	var fork := Vector3(0, 2.3, 0)
	_frustum(st, 0.2, 0.0, 0.11, fork.y + 0.2, 6, BARK_DARK, BARK)
	var tips := []
	for i in 4:
		var a := TAU * i / 4.0 + rng.randf_range(-0.3, 0.3)
		var out := Vector3(cos(a), 0, sin(a))
		var mid := fork + out * 1.0 + Vector3.UP * 1.2
		_branch(st, fork, mid, 0.09)
		# each branch forks into two twigs
		for j in 2:
			var b := a + (j - 0.5) * 0.9
			var out2 := Vector3(cos(b), 0, sin(b))
			var tip := mid + out2 * 0.8 + Vector3.UP * rng.randf_range(0.6, 1.1)
			_branch(st, mid, tip, 0.05)
			tips.append(tip)
	tips.append(fork + Vector3.UP * 3.0)
	_branch(st, fork, tips[-1], 0.07)
	for tip in tips:
		var twist := rng.randf() * TAU
		for i in 6:
			var a := twist + TAU * i / 6.0
			var dir := Vector3(cos(a), 0, sin(a))
			_blade(st, tip + Vector3(0, 0.15, 0), dir, 1.0, 0.7, 0.35, 0.3, TREE_LEAF, rng)
			_blade(st, tip - Vector3(0, 0.1, 0), dir.rotated(Vector3.UP, 0.5), 1.2, 0.7, 0.75, 0.1, TREE_LEAF, rng)
	return st.commit()


static func broadleaf_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.2, 0.0, 0.08, 3.0, 4, BARK_DARK, BARK)
	_frustum(st, 2.2, 2.6, 1.0, 5.6, 6, TREE_LEAF[0], TREE_LEAF[1])
	return st.commit()


## Jungle giant: tall trunk, two side branches with leaf crowns, and a big
## crown of long drooping fronds on top.
static func jungle_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 303
	var st := _begin()
	var h := 9.0
	_frustum(st, 0.28, 0.0, 0.1, h, 7, BARK_DARK, BARK)
	var top := Vector3(0, h, 0)
	for i in 9:
		var a := TAU * i / 9.0 + rng.randf() * 0.3
		_blade(st, top, Vector3(cos(a), 0, sin(a)), 3.0, 1.1, 0.7, 0.25, JUNGLE_LEAF, rng)
	for i in 6:
		var a := TAU * i / 6.0 + 0.5
		_blade(st, top + Vector3(0, 0.3, 0), Vector3(cos(a), 0, sin(a)), 1.8, 0.8, 0.2, 0.45, JUNGLE_LEAF, rng)
	for side in 2:
		var a := side * PI + 0.4
		var from := Vector3(0, h * (0.5 + 0.15 * side), 0)
		var tip := from + Vector3(cos(a), 0, sin(a)) * 1.6 + Vector3.UP * 1.0
		_branch(st, from, tip, 0.09)
		for i in 6:
			var b := TAU * i / 6.0
			_blade(st, tip, Vector3(cos(b), 0, sin(b)), 1.6, 0.8, 0.65, 0.2, JUNGLE_LEAF, rng)
	return st.commit()


static func jungle_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.28, 0.0, 0.1, 8.0, 4, BARK_DARK, BARK)
	_frustum(st, 2.6, 7.4, 0.5, 9.4, 6, JUNGLE_LEAF[0], JUNGLE_LEAF[1])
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
	# No berries here: BerryBushes hangs real ones on it that can be picked.
	return st.commit()


## A bunch of berries, about 9 cm across, centred on its origin.
static func berry_bunch() -> ArrayMesh:
	var st := _begin()
	for i in 7:
		var a := TAU * i / 3.0
		var y := 0.024 - 0.012 * i
		_lump(st, Vector3(cos(a) * 0.022, y, sin(a) * 0.022), Vector3.ONE * 0.022, BERRY, i, 0, 0.1)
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


# ------------------------------------------------------------- Hestia extras
# Light vertex colours: the per-instance colour (set by the planet) gives the hue.

const STEM := [Color(0.80, 0.78, 0.70), Color(0.95, 0.93, 0.85)]
const CAP := [Color(0.55, 0.55, 0.55), Color(1.0, 1.0, 1.0)]
const GILLS := Color(0.45, 0.40, 0.38)


## Giant plateau fungus: a thick pale stem, a wide sagging cap with gills under
## it, and a couple of shelf fungi on the stem.
static func fungus() -> ArrayMesh:
	var st := _begin()
	var h := 6.5
	_frustum(st, 0.55, 0.0, 0.35, h * 0.55, 7, STEM[0], STEM[1])
	_frustum(st, 0.35, h * 0.55, 0.28, h, 7, STEM[1], STEM[1])
	# cap: underside (gills) cone up into the stem, top dome in two steps
	_frustum(st, 3.2, h - 0.5, 0.3, h + 0.05, 10, GILLS, GILLS)
	_frustum(st, 3.2, h - 0.5, 2.3, h + 0.6, 10, CAP[0], CAP[1])
	_frustum(st, 2.3, h + 0.6, 0.0, h + 1.2, 10, CAP[1], CAP[1])
	for k in 2:
		var shelf := _begin()
		_frustum(shelf, 0.7, 0.0, 0.0, 0.25, 6, CAP[0], CAP[1])
		var a := k * 2.4
		st.append_from(shelf.commit(), 0, Transform3D(Basis(), Vector3(cos(a) * 0.4, 1.6 + k * 1.1, sin(a) * 0.4)))
	return st.commit()


static func fungus_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.5, 0.0, 0.3, 6.5, 4, STEM[0], STEM[1])
	_frustum(st, 3.2, 6.0, 0.0, 7.7, 6, CAP[0], CAP[1])
	return st.commit()


## Branching coral clump (~1 m): short upward fingers with round tips.
static func coral() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 707
	var st := _begin()
	var base := Color(0.75, 0.75, 0.75)
	var tip := Color(1.0, 1.0, 1.0)
	_lump(st, Vector3(0, 0.15, 0), Vector3(0.5, 0.25, 0.45), base, 9, 0, 0.3)
	for i in 7:
		var a := TAU * i / 7.0 + rng.randf() * 0.5
		var lean := Vector3(cos(a), 0, sin(a)) * rng.randf_range(0.2, 0.6)
		var from := Vector3(cos(a) * 0.2, 0.2, sin(a) * 0.2)
		var to := from + (Vector3.UP + lean).normalized() * rng.randf_range(0.5, 0.95)
		var b := _begin()
		var d := to - from
		_frustum(b, 0.09, 0.0, 0.06, d.length(), 5, base, tip)
		st.append_from(b.commit(), 0, Transform3D(Basis(Quaternion(Vector3.UP, d.normalized())), from))
		_lump(st, to, Vector3.ONE * 0.1, tip, i, 0, 0.1)
	return st.commit()


## Kelp: a few tall wavy ribbons, 4 m (scaled to the water depth).
static func kelp() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 808
	var st := _begin()
	var c0 := Color(0.22, 0.25, 0.10)
	var c1 := Color(0.45, 0.50, 0.18)
	for k in 4:
		var a := TAU * k / 4.0 + rng.randf()
		var x0 := Vector3(cos(a), 0, sin(a)) * 0.25
		var side := Vector3(-sin(a), 0, cos(a)) * 0.14
		var prev := x0
		for seg in 6:
			var y := (seg + 1) * 0.68
			var sway := Vector3(cos(a), 0, sin(a)) * sin(seg * 1.3 + k) * 0.25
			var p := x0 + sway + Vector3(0, y, 0)
			var cl := c0.lerp(c1, float(seg) / 6.0)
			var cn := c0.lerp(c1, float(seg + 1) / 6.0)
			_tri3(st, prev - side, prev + side, p + side, cl, cl, cn, prev + Vector3(cos(a), 0, sin(a)))
			_tri3(st, prev - side, p + side, p - side, cl, cn, cn, prev + Vector3(cos(a), 0, sin(a)))
			prev = p
	return st.commit()


# ------------------------------------------------- realistic landscapes
# Reference (feel only): Amazon layers (emergent giants over a closed canopy,
# understorey, ferns, lianas, fallen logs), taiga (narrow dark spruce, pale
# birch, moss and lichen), Iceland (treeless mossy hummocks and rocks).

const LIANA := [Color(0.16, 0.20, 0.08), Color(0.28, 0.36, 0.12)]
const FERN_LEAF := [Color(0.05, 0.20, 0.07), Color(0.25, 0.55, 0.18)]
const SPRUCE_LEAF := [Color(0.03, 0.16, 0.12), Color(0.16, 0.38, 0.26)]
const BIRCH_BARK := [Color(0.82, 0.80, 0.74), Color(0.93, 0.92, 0.88)]
const BIRCH_LEAF := [Color(0.25, 0.45, 0.12), Color(0.62, 0.78, 0.28)]
const MOSS := [Color(0.20, 0.34, 0.12), Color(0.42, 0.58, 0.22)]


## A hanging liana: a thin twisting strip from `top` down `length` metres.
static func _liana(st: SurfaceTool, top: Vector3, length: float, rng: RandomNumberGenerator) -> void:
	var prev := top
	var side := Vector3(rng.randf_range(-1, 1), 0, rng.randf_range(-1, 1)).normalized() * 0.05
	var segs := int(length / 0.9) + 1
	for k in segs:
		var p := top + Vector3(sin(k * 0.9) * 0.15, -length * float(k + 1) / segs, cos(k * 0.7) * 0.15)
		var c0: Color = LIANA[0].lerp(LIANA[1], float(k) / segs)
		var c1: Color = LIANA[0].lerp(LIANA[1], float(k + 1) / segs)
		var out := prev + Vector3(side.z, 0, -side.x) * 4.0
		_tri3(st, prev - side, prev + side, p + side, c0, c0, c1, out)
		_tri3(st, prev - side, p + side, p - side, c0, c1, c1, out)
		prev = p


## Rainforest emergent giant (~19 m): buttress roots, long bare trunk, a wide
## flat umbrella crown standing above the canopy, lianas hanging from it.
static func emergent_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 909
	var st := _begin()
	var h := 18.0
	_frustum(st, 0.55, 0.0, 0.3, h * 0.6, 8, BARK_DARK, BARK)
	_frustum(st, 0.3, h * 0.6, 0.15, h, 7, BARK, BARK)
	# buttress roots: thin fins
	for i in 5:
		var a := TAU * i / 5.0 + 0.3
		var d := Vector3(cos(a), 0, sin(a))
		var o := Vector3(-d.z, 0, d.x) * 2.0
		_tri3(st, d * 0.3, d * 1.8, d * 0.3 + Vector3(0, 2.2, 0), BARK_DARK, BARK_DARK, BARK, o)
		_tri3(st, d * 0.3, d * 0.3 + Vector3(0, 2.2, 0), d * 1.8, BARK_DARK, BARK, BARK_DARK, -o)
	# crown: a few thick branches, each with a flat spray of blades
	for i in 6:
		var a := TAU * i / 6.0 + rng.randf() * 0.4
		var from := Vector3(0, h * rng.randf_range(0.82, 0.95), 0)
		var tip := from + Vector3(cos(a), 0, sin(a)) * rng.randf_range(2.5, 4.0) + Vector3.UP * rng.randf_range(0.8, 1.6)
		_branch(st, from, tip, 0.14)
		for k in 7:
			var b := TAU * k / 7.0
			_blade(st, tip, Vector3(cos(b), 0, sin(b)), 2.4, 1.2, 0.25, 0.2, JUNGLE_LEAF, rng)
		if i % 2 == 0:
			_liana(st, tip - Vector3(0, 0.3, 0), rng.randf_range(6.0, 11.0), rng)
	return st.commit()


static func emergent_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.5, 0.0, 0.2, 17.0, 4, BARK_DARK, BARK)
	_frustum(st, 5.5, 16.0, 3.0, 19.5, 7, JUNGLE_LEAF[0], JUNGLE_LEAF[1])
	return st.commit()


## Big understorey fern: a rosette of long arching fronds.
static func fern() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 515
	var st := _begin()
	for i in 8:
		var a := TAU * i / 8.0 + rng.randf() * 0.3
		var d := Vector3(cos(a), 0, sin(a))
		var root := Vector3(0, 0.1, 0)
		var mid := root + d * 0.55 + Vector3.UP * 0.75
		var tip := root + d * 1.3 + Vector3.UP * 0.35
		var side := d.cross(Vector3.UP).normalized() * 0.16
		var c0: Color = FERN_LEAF[0] * rng.randf_range(0.9, 1.1)
		var c1: Color = FERN_LEAF[1] * rng.randf_range(0.9, 1.1)
		c0.a = 1.0; c1.a = 1.0
		var below := Vector3(0, -1, 0)
		_tri3(st, root, mid + side, mid - side, c0, c1, c1, below)
		_tri3(st, mid - side, mid + side, tip, c1, c1, c1, below)
	return st.commit()


## Fallen mossy log (4 m) lying on the forest floor.
static func fallen_log() -> ArrayMesh:
	var st := _begin()
	var lg := _begin()
	_frustum(lg, 0.32, 0.0, 0.26, 4.0, 7, BARK_DARK, BARK)
	st.append_from(lg.commit(), 0, Transform3D(Basis(Vector3.BACK, PI / 2.0), Vector3(2.0, 0.3, 0)))
	for k in 4:
		_lump(st, Vector3(-1.4 + k * 0.9, 0.58, 0.05 * k), Vector3(0.35, 0.12, 0.25), MOSS[1] * 0.8, 600 + k, 0, 0.2)
	return st.commit()


## Taiga spruce: narrow, tall and dark, short drooping branches all the way up.
static func spruce_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 121
	var st := _begin()
	var h := 9.5
	_frustum(st, 0.17, 0.0, 0.03, h, 6, BARK_DARK, BARK)
	var whorls := 11
	for w in whorls:
		var k := float(w) / (whorls - 1)
		var y := lerpf(0.9, h - 0.5, k)
		var length := lerpf(1.7, 0.35, pow(k, 0.8))
		var twist := rng.randf() * TAU
		for b in 6:
			var a := twist + TAU * b / 6.0
			_blade(st, Vector3(0, y, 0), Vector3(cos(a), 0, sin(a)), length, length * 0.62, 0.55, 0.0, SPRUCE_LEAF, rng)
	for i in 3:
		var a := TAU * i / 3.0
		_blade(st, Vector3(0, h - 0.2, 0), Vector3(cos(a), 0, sin(a)), 0.35, 0.2, -0.8, 0.7, SPRUCE_LEAF, rng)
	return st.commit()


static func spruce_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 1.7, 0.8, 0.0, 9.8, 5, SPRUCE_LEAF[0], SPRUCE_LEAF[1])
	return st.commit()


## Birch: thin pale trunk with dark marks, light airy leaf clumps.
static func birch_tree() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 131
	var st := _begin()
	var h := 7.5
	_frustum(st, 0.12, 0.0, 0.05, h, 6, BIRCH_BARK[0], BIRCH_BARK[1])
	for m in 5:   # dark bark marks
		var y := 0.8 + m * 1.2
		_lump(st, Vector3(0.1 * cos(m * 2.0), y, 0.1 * sin(m * 2.0)), Vector3(0.05, 0.08, 0.05), BARK_DARK, 140 + m, 0, 0.1)
	for i in 5:
		var a := TAU * i / 5.0 + rng.randf() * 0.4
		var from := Vector3(0, rng.randf_range(3.5, 6.0), 0)
		var tip := from + Vector3(cos(a), 0, sin(a)) * rng.randf_range(0.8, 1.4) + Vector3.UP * 0.9
		_branch(st, from, tip, 0.035)
		for k in 6:
			var b := TAU * k / 6.0
			_blade(st, tip, Vector3(cos(b), 0, sin(b)), 0.8, 0.45, 0.5, 0.2, BIRCH_LEAF, rng)
	return st.commit()


static func birch_tree_far() -> ArrayMesh:
	var st := _begin()
	_frustum(st, 0.1, 0.0, 0.05, 7.0, 4, BIRCH_BARK[0], BIRCH_BARK[1])
	_frustum(st, 1.4, 4.0, 0.3, 8.2, 5, BIRCH_LEAF[0], BIRCH_LEAF[1])
	return st.commit()


## Iceland-style moss hummock: a low soft lump.
static func moss_mound() -> ArrayMesh:
	var st := _begin()
	_lump(st, Vector3(0, 0.05, 0), Vector3(0.9, 0.3, 0.75), MOSS[0].lerp(MOSS[1], 0.5), 77, 1, 0.35)
	return st.commit()


## Obsidian: a cluster of sharp black volcanic glass shards (~60 cm).
static func obsidian() -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 404
	var st := _begin()
	var dark := Color(0.04, 0.03, 0.06)
	var shine := Color(0.30, 0.26, 0.42)
	for i in 6:
		var a := TAU * i / 6.0 + rng.randf() * 0.5
		var base := Vector3(cos(a), 0, sin(a)) * rng.randf_range(0.0, 0.25)
		var tip := base + Vector3(cos(a) * 0.15, rng.randf_range(0.25, 0.6), sin(a) * 0.15)
		var r := rng.randf_range(0.06, 0.12)
		var p1 := base + Vector3(r, 0, 0).rotated(Vector3.UP, a)
		var p2 := base + Vector3(-r * 0.5, 0, r * 0.9).rotated(Vector3.UP, a)
		var p3 := base + Vector3(-r * 0.5, 0, -r * 0.9).rotated(Vector3.UP, a)
		var mid := (p1 + p2 + p3) / 3.0 + Vector3(0, 0.05, 0)
		_tri3(st, p1, p2, tip, dark, dark, shine, mid)
		_tri3(st, p2, p3, tip, dark, dark, shine, mid)
		_tri3(st, p3, p1, tip, dark, dark, shine, mid)
	return st.commit()


# ---------------------------------------------- near-camera detail (tiny)
# Used by DetailScatter only: lots of instances, so a handful of triangles each.

const TUFT := [Color(0.16, 0.30, 0.10), Color(0.50, 0.66, 0.28)]


## A small grass tuft: 5 thin leaning blades, ~35 cm.
static func grass_tuft() -> ArrayMesh:
	var st := _begin()
	for i in 5:
		var a := TAU * i / 5.0 + 0.4 * sin(i * 3.1)
		var d := Vector3(cos(a), 0, sin(a))
		var side := d.cross(Vector3.UP).normalized() * 0.025
		var tip := d * 0.12 + Vector3.UP * (0.28 + 0.08 * sin(i * 1.7))
		_tri3(st, -side, side, tip, TUFT[0], TUFT[0], TUFT[1], tip - d * 0.5 - Vector3.UP)
		_tri3(st, side, -side, tip, TUFT[0], TUFT[0], TUFT[1], tip + d * 0.5 + Vector3.UP * 3.0)
	return st.commit()


## A tiny flower: stem + a 5-petal star (colour comes from the instance).
static func flower() -> ArrayMesh:
	var st := _begin()
	var top := Vector3(0, 0.22, 0)
	var s := Vector3(0.012, 0, 0)
	_tri3(st, -s, s, top, TUFT[0], TUFT[0], TUFT[1], Vector3(0, 0.1, -1))
	var white := Color(1, 1, 1)
	for i in 5:
		var a := TAU * i / 5.0
		var b := a + TAU / 10.0
		var p1 := top + Vector3(cos(a), 0, sin(a)) * 0.06
		var p2 := top + Vector3(cos(b), 0.2, sin(b)) * 0.035
		_tri3(st, top + Vector3(0, 0.01, 0), p1, p2, white, white, white, top - Vector3.UP)
	return st.commit()


## A pebble: a squashed lump, ~15 cm.
static func pebble() -> ArrayMesh:
	var st := _begin()
	_lump(st, Vector3(0, 0.03, 0), Vector3(0.11, 0.06, 0.08), STONE, 5, 0, 0.3)
	return st.commit()


## A small fern for the forest floor, ~40 cm.
static func small_fern() -> ArrayMesh:
	var st := _begin()
	for i in 5:
		var a := TAU * i / 5.0
		var d := Vector3(cos(a), 0, sin(a))
		var side := d.cross(Vector3.UP).normalized() * 0.06
		var mid := d * 0.18 + Vector3.UP * 0.3
		var tip := d * 0.42 + Vector3.UP * 0.12
		var below := Vector3(0, -1, 0)
		_tri3(st, Vector3.ZERO, mid + side, mid - side, FERN_LEAF[0], FERN_LEAF[1], FERN_LEAF[1], below)
		_tri3(st, mid - side, mid + side, tip, FERN_LEAF[1], FERN_LEAF[1], FERN_LEAF[1], below)
	return st.commit()


## A flat moss / lichen patch hugging the ground.
static func moss_patch() -> ArrayMesh:
	var st := _begin()
	var c0: Color = MOSS[0]
	var c1: Color = MOSS[1]
	var n := 7
	for i in n:
		var a := TAU * i / n
		var b := TAU * (i + 1) / n
		var r1 := 0.35 + 0.12 * sin(i * 2.3)
		var r2 := 0.35 + 0.12 * sin((i + 1) * 2.3)
		_tri3(st, Vector3(0, 0.06, 0), Vector3(cos(a) * r1, 0.0, sin(a) * r1),
				Vector3(cos(b) * r2, 0.0, sin(b) * r2), c1, c0, c0, Vector3(0, -1, 0))
	return st.commit()


static func detail_meshes() -> Dictionary:
	return {"tuft": grass_tuft(), "flower": flower(), "pebble": pebble(),
			"fern_s": small_fern(), "moss_s": moss_patch()}
