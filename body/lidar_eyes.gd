class_name LidarEyes
extends RefCounted
## A lidar view: about a thousand tiny dots, each knowing only how far away it landed and
## which colour is there. Unfocused, they cover everything in front of the agent. To focus,
## the agent borrows some of them, picked from all over the view, and packs them where it
## wants to look. The others stay put, so it still sees the whole scene, just thinner.
##
## Every dot has a fixed place in the wide view, a fixed place in the focus, and a fixed
## turn in the borrowing order. So the choice looks random but dot 7 always means the
## same thing to a brain, and "how much is borrowed" tells it which dots are where.
##
## The shooting itself is done by native/lidar_core.c. gather() must run on the main
## thread; shoot() only reads, so many eyes can shoot at once on different threads.

const DOT_DIM := 4        ## distance (0..1, 1 = nothing), r, g, b
const GAZE_DIM := 4       ## aim_side, aim_up, borrowed, focus_size: what the brain is told about its eyes
const STEP := 0.5         ## how far one full push moves the aim, in focus sizes
const RELAX := 0.5        ## how strongly a wide focus returns to straight ahead
const BERRY_RADIUS := 0.045
const SLICES_LEN := 24 * 11

var senses: AgentSenses:      ## (weak: the senses own these eyes)
	get: return _senses.get_ref()
var aim_side := 0.0       ## radians right of straight ahead
var aim_up := 0.0         ## radians above the gaze
var borrowed := 0.0       ## 0 = all dots in the wide view .. 1 = as many as allowed in the focus
var focus_size := 1.0     ## 0 = tightest focus, 1 = widest

## The last look: DOT_DIM numbers per dot.
var dots := PackedFloat32Array()
## The corner of the eye: the same numbers AgentSenses.see() gives, 11 for each of 24 slices.
var slices := PackedFloat32Array()
var n_slices := 24
var last_eye := Transform3D()
var last_how := PackedFloat32Array()   ## the `how` of LidarCore.look
var last_sight := 15.0        ## how far it could see on a clear day (m)
var last_clear := 1.0         ## share of that left by fog and rain

static var _ids := {}             ## plant Mesh -> id
static var _ground := {}          ## macro face -> [id, what TerrainLOD.sense_face gave]
static var _water := {}           ## water Mesh -> ids of its pieces, see _water_ids()
static var _emptied := 0          ## how often _ground was thrown away
static var _core_ok := -1
static var _smell_ok := -1

var _senses: WeakRef
var _max_side: float
var _max_up: float
var _max_down: float
var _wide: float
var _wide_up: float
var _tight: float
var _loose: float
var _most: float
var _meshes := PackedFloat32Array()
var _lines := PackedFloat32Array()


func _init(p_senses: AgentSenses) -> void:
	_senses = weakref(p_senses)
	_max_side = deg_to_rad(Tuning.num("senses", "aim_side_deg", 70.0))
	_max_up = deg_to_rad(Tuning.num("senses", "aim_up_deg", 50.0))
	_max_down = deg_to_rad(Tuning.num("senses", "aim_down_deg", 60.0))
	_wide = deg_to_rad(Tuning.num("senses", "fov_deg", 160.0)) * 0.5
	_wide_up = deg_to_rad(Tuning.num("senses", "look_up_down_deg", 50.0))
	_tight = deg_to_rad(Tuning.num("senses", "focus_smallest_deg", 6.0)) * 0.5
	_loose = deg_to_rad(Tuning.num("senses", "focus_biggest_deg", 60.0)) * 0.5
	_most = Tuning.num("senses", "most_borrowed", 0.8)
	if _core_ok < 0:
		_core_ok = 1 if ClassDB.class_exists("LidarCore") else 0
		if _core_ok == 0:
			push_warning("The fast eyes (native/) are missing for this kind of PC: AIs won't see any lidar dots.")


## Does the plug-in know the nose too? (It does since the eyes and the nose share it.)
static func can_smell() -> bool:
	if _smell_ok < 0:
		_smell_ok = 1 if ClassDB.class_exists("LidarCore") and ClassDB.class_has_method("LidarCore", "smell") else 0
	return _smell_ok == 1


## Is the fast plug-in there? Without it there are no dots.
static func works() -> bool:
	return _core_ok == 1


## Half the width of the focus (radians).
func focus_radius() -> float:
	return _tight * pow(_loose / _tight, focus_size)


## Move the eyes (all values -1..1). A full step of the aim is half the size of the focus,
## so a tight focus moves in small steps and doesn't lose what it looks at. A wide one
## sinks back to straight ahead by itself, a tight one hardly does. Without that a
## newborn's eyes drift into a corner and it stares at the sky all day.
func steer(side: float, up: float, borrow: float, size: float) -> void:
	var r := focus_radius()
	aim_side = clampf(aim_side + r * (side * STEP - RELAX * aim_side / _wide), -_max_side, _max_side)
	aim_up = clampf(aim_up + r * (up * STEP - RELAX * aim_up / _wide_up), -_max_down, _max_up)
	var speed := Tuning.num("senses", "focus_per_tick", 0.35)
	borrowed = clampf(borrowed + borrow * speed, 0.0, 1.0)
	focus_size = clampf(focus_size + size * speed, 0.0, 1.0)


## What the brain is told about its eyes: aim about -1..1, the other two 0..1.
func gaze() -> PackedFloat32Array:
	return PackedFloat32Array([aim_side / _max_side, aim_up / (_max_up if aim_up > 0.0 else _max_down), borrowed, focus_size])


## Point the focus at a place in the world (tests and tools; a brain has to steer).
func aim_at(at: Vector3, p_borrowed: float, p_size: float) -> void:
	var l := senses.body.eye_transform().affine_inverse() * at
	aim_side = clampf(atan2(l.x, -l.z), -_max_side, _max_side)
	aim_up = clampf(atan2(l.y, Vector2(l.x, l.z).length()), -_max_down, _max_up)
	borrowed = p_borrowed
	focus_size = p_size


## One look: DOT_DIM numbers per dot.
func look(n: int, sight: float) -> PackedFloat32Array:
	gather(n, sight)
	shoot()
	return dots


## Eyelids down: every dot and slice says "nothing there".
func shut(n: int) -> void:
	dots.resize(n * DOT_DIM)
	dots.fill(0.0)
	for i in n:
		dots[i * DOT_DIM] = 1.0
	slices.resize(SLICES_LEN)
	slices.fill(0.0)
	for i in range(1, SLICES_LEN, AgentSenses.RAY_DIM):
		slices[i] = 1.0


## Step 1 of a look: note where the eye is and what is around it.
func gather(n: int, sight: float) -> void:
	var s := senses
	last_eye = s.body.eye_transform()
	last_sight = sight
	last_clear = Weather.sight_share_at(last_eye.origin)
	last_how = PackedFloat32Array([n, sight * last_clear, _wide, _wide_up, aim_side, aim_up, borrowed * _most, focus_radius()])
	if _core_ok == 0:
		return
	var from := last_eye.origin
	s._find_near_props(from, sight)
	if s.place.emptied != _emptied:
		_collect_still(s)
	var still := s.place.still
	var sea_at := s.place.sea_at
	var river_at := s.place.river_at
	if not sea_at.is_empty():
		var lift := Planet.up_at(from) * SkySystem.tide_at(from)
		for k in sea_at:
			still[k + 10] = lift.x
			still[k + 11] = lift.y
			still[k + 12] = lift.z
	if not river_at.is_empty():
		var up := Planet.up_at(from)
		var rise := Weather.river_rise_at(from, 100.0)   # the full rise; low water has its own share
		for k in river_at:
			var lift: Vector3 = up * (rise * float(river_at[k]) if rise > 0.0 else rise)
			still[k + 10] = lift.x
			still[k + 11] = lift.y
			still[k + 12] = lift.z
	_meshes = still.duplicate()
	_lines.clear()
	_collect_moving(s, from, sight)


## Step 2: shoot the dots gathered for. Safe on any thread.
func shoot() -> void:
	if _core_ok == 0:
		dots.resize(int(last_how[0]) * DOT_DIM)
		dots.fill(0.0)
		for i in int(last_how[0]):
			dots[i * DOT_DIM] = 1.0
		slices.resize(SLICES_LEN)
		slices.fill(0.0)
		return
	dots = ClassDB.class_call_static("LidarCore", "look", last_eye, last_how, _meshes, _lines)
	slices = ClassDB.class_call_static("LidarCore", "glance", last_eye,
			PackedFloat32Array([n_slices, last_how[1], _wide * 2.0, _wide_up]), _meshes, _lines)
	# Fog and rain hide what is far. They must not make near things look further away.
	if last_clear < 1.0:
		for i in range(0, dots.size(), DOT_DIM):
			if dots[i] < 1.0:
				dots[i] *= last_clear
		for i in range(0, slices.size(), AgentSenses.RAY_DIM):
			if slices[i] > 0.0:
				slices[i + 1] *= last_clear


## Where dot i of the last look points, relative to the eye. Same formula as
## native/lidar_core.c and dot_places() in ai/aiworld/interface.py.
func direction(i: int) -> Vector3:
	var side: float
	var up: float
	if is_lent(i):
		var r := last_how[7] * pow(_shaken(i, 0.8191725133961645, 12.9898), 0.55)
		var turn := TAU * _shaken(i, 0.6710436067037893, 78.233)
		side = last_how[4] + r * cos(turn)
		up = last_how[5] + r * sin(turn)
	else:
		var r := pow(_shaken(i, 0.7548776662466927, 39.425), 0.55)
		var turn := TAU * _shaken(i, 0.5698402909980532, 93.989)
		side = last_how[2] * r * cos(turn)
		up = last_how[3] * r * sin(turn)
	up = clampf(up, -1.55, 1.55)
	return Vector3(sin(side) * cos(up), sin(up), -cos(side) * cos(up))


static func _shaken(i: int, step: float, shake: float) -> float:
	return fposmod(0.5 + i * step + 0.08 * fposmod(sin((i + 1) * shake) * 43758.5453, 1.0), 1.0)


## Is dot i in the focus right now?
func is_lent(i: int) -> bool:
	return fposmod(0.5 + i * 0.5497004779019703, 1.0) < last_how[6]


## Where dot i landed in the world (INF = nothing within sight).
func point(i: int) -> Vector3:
	var d := dots[i * DOT_DIM]
	return last_eye * (direction(i) * d * last_sight) if d < 1.0 else Vector3.INF


func color(i: int) -> Color:
	return Color(dots[i * DOT_DIM + 1], dots[i * DOT_DIM + 2], dots[i * DOT_DIM + 3])


# ---------------------------------------------------------------- what is around

## As `Kind` in native/lidar_core.c.
enum { GROUND, WATER, PLANT, BUSH, LOOSE }
const RISE_BANDS := 5


static func _add(list: PackedFloat32Array, id: int, xf: Transform3D, tint: Color, kind: int, size: float) -> void:
	var b := xf.basis
	list.append_array(PackedFloat32Array([id, b.x.x, b.x.y, b.x.z, b.y.x, b.y.y, b.y.z, b.z.x, b.z.y, b.z.z,
			xf.origin.x, xf.origin.y, xf.origin.z, tint.r, tint.g, tint.b, kind, size]))


## Ground, water and plants. Redone after walking a few metres.
func _collect_still(s: AgentSenses) -> void:
	var still := PackedFloat32Array()
	var sea_at := PackedInt32Array()
	var river_at := {}      # where in still -> share of the river's rise
	if _ground.size() > 4000:   # walked a long way: start afresh
		for g in _ground.values():
			ClassDB.class_call_static("LidarCore", "free_mesh", g[0])
		_ground.clear()
		_emptied += 1
	if _water.size() > 300:   # river water comes in small pieces that are made anew all the time
		for mesh in _water:
			for id in _water[mesh]:
				if id >= 0:
					ClassDB.class_call_static("LidarCore", "free_mesh", id)
			AgentSenses._tri.erase(mesh)
		_water.clear()
		_emptied += 1
	for fi in s._near_faces:
		var sf: Dictionary = s.planet.terrain.sense_face(fi)
		var g: Array = _ground.get(fi, [])
		if g.is_empty() or not is_same(g[1], sf["col"]):   # new, or the ground was edited
			if not g.is_empty():
				ClassDB.class_call_static("LidarCore", "free_mesh", g[0])
			g = [ClassDB.class_call_static("LidarCore", "add_mesh", (sf["tm"] as TriangleMesh).get_faces(), sf["col"]), sf["col"]]
			_ground[fi] = g
		_add(still, g[0], Transform3D.IDENTITY, Color.WHITE, GROUND, 1.0)
	for mesh: Mesh in s._near_water_meshes:
		var w := _water_ids(s, mesh)
		if w[0] >= 0:
			sea_at.append(still.size())
			_add(still, w[0], Transform3D.IDENTITY, Color.WHITE, WATER, 1.0)
		for k in range(1, w.size()):
			if w[k] >= 0:
				river_at[still.size()] = float(k - 1) / RISE_BANDS
				_add(still, w[k], Transform3D.IDENTITY, Color.WHITE, WATER, 1.0)
	for p in s._near_props:
		if p[6] == null:
			var mesh: Mesh = p[7] if p.size() > 7 else s.planet._meshes[p[4]]
			p[6] = PackedFloat32Array()
			_add(p[6], _plant_id(s, mesh), p[3], p[5], BUSH if p[4] == "bush" else PLANT,
					AgentSenses.size_of(mesh.get_aabb().get_longest_axis_size() * (p[3] as Transform3D).basis.get_scale().x))
		still.append_array(p[6])
	s.place.still = still
	s.place.sea_at = sea_at
	s.place.river_at = river_at
	s.place.emptied = _emptied


## Loose things, other agents, ropes and vines, sorted into squares of land (SQUARE wide) and
## listed again LISTS_PER_S times per game second for all eyes together: square -> [[thing, how
## far it sticks out, its numbers for LidarCore, where it was then], ...]. Whoever looks takes
## the list as "who could be near" and checks where the thing is right now, so nothing is seen
## in an old place. LEEWAY = how far things may have come since (m).
const SQUARE := 16.0
const LISTS_PER_S := 4
const LEEWAY := 3.0
static var _things := {}
static var _ropes := {}
static var _agents: Array = []
static var _biggest := 0.0     ## the thing and the rope that stick out furthest (m)
static var _longest := 0.0
static var _listed_at := -1
static var _listed_count := -1


static func _list_around(tree: SceneTree, berries: BerryBushes) -> void:
	var now := Engine.get_physics_frames()
	# New things are seen at once. (Berries that come and go on bushes are not in this list.)
	var count := SandboxPhysics.objects.size() + SandboxPhysics.flex_bodies.size() - (berries._live.size() if berries else 0)
	if _listed_at >= 0 and now >= _listed_at and now - _listed_at < maxi(1, Engine.physics_ticks_per_second / LISTS_PER_S) and count == _listed_count:
		return
	_listed_at = now
	_listed_count = count
	var before := {}         # numbers of things that didn't move are still good
	for old in [_things, _ropes]:
		for c in old:
			for e: Array in old[c]:
				before[e[4]] = e
	_things = {}
	_ropes = {}
	_agents = []
	_biggest = 0.0
	_longest = 0.0
	for o in SandboxPhysics.objects:
		if is_instance_valid(o):
			_biggest = maxf(_biggest, o.max_dimension())
			_put(_things, o.global_position, before.get(o.get_instance_id(), [o, o.max_dimension(), null, null, o.get_instance_id()]))
	for fb in SandboxPhysics.flex_bodies:
		if is_instance_valid(fb) and not fb.pos.is_empty():
			var box: AABB = fb.aabb()
			var e: Array = before.get(fb.get_instance_id(), [fb, 0.0, null, null, fb.get_instance_id()])
			e[1] = box.size.length() * 0.5
			_longest = maxf(_longest, e[1])
			_put(_ropes, box.get_center(), e)
	for a in tree.get_nodes_in_group("detail_watchers"):
		if a is AgentBody:
			_agents.append(a)


static func _put(squares: Dictionary, at: Vector3, e: Array) -> void:
	var c := Vector3i((at / SQUARE).floor())
	if not squares.has(c):
		squares[c] = []
	squares[c].append(e)


## The squares that could hold something within r.
static func _squares_near(at: Vector3, r: float) -> Array:
	var out := []
	var a := ((at - Vector3.ONE * r) / SQUARE).floor()
	var b := ((at + Vector3.ONE * r) / SQUARE).floor()
	for x in range(int(a.x), int(b.x) + 1):
		for y in range(int(a.y), int(b.y) + 1):
			for z in range(int(a.z), int(b.z) + 1):
				var c := Vector3i(x, y, z)
				if _things.has(c) or _ropes.has(c):
					out.append(c)
	return out


## What of that is within sight, plus the other agents and the berries.
func _collect_moving(s: AgentSenses, from: Vector3, sight: float) -> void:
	var b := s.body
	_list_around(b.get_tree(), s.berries)
	for c: Vector3i in _squares_near(from, sight + LEEWAY + _biggest):
		for e: Array in _things.get(c, []):
			if not is_instance_valid(e[0]):
				continue
			var o: SandboxObject = e[0]
			if o.collision_layer == 0 or o == b.left.held_object or o == b.right.held_object \
					or from.distance_to(o.global_position) > sight + o.max_dimension():
				continue
			var mi: MeshInstance3D = o._mesh_instance
			if mi == null or mi.mesh == null:
				continue
			# Same place, same shape and same colour as last time: same numbers.
			var tint: Color = Color(1.0, 0.55, 0.1) if o.burning else o._render_mat.albedo_color
			var now := [mi.global_transform, mi.mesh, tint]
			if e[2] == null or e[3] != now:
				e[3] = now
				e[2] = PackedFloat32Array()
				_add(e[2], _thing_id(mi.mesh), now[0], tint, LOOSE, AgentSenses.size_of(o.max_dimension()))
			_meshes.append_array(e[2])
	for a in _agents:
		if is_instance_valid(a) and a != b and from.distance_to(a.global_position) < sight + 2.0:
			var up: Vector3 = a.up_dir()
			_lines.append_array(_line(PackedVector3Array([a.global_position + up * 0.25, a.global_position + up * (a.height - 0.2)]),
					0.24, Color(0.32, 0.42, 0.55), a.height, 1.0))
	if s.berries:
		var red := SandboxPhysics.material("berry").color
		for at in s.berries.bunches_near(from, sight):
			_lines.append_array(_line(PackedVector3Array([at]), BERRY_RADIUS, red, 0.09))
		for e in s.berries.young_near(from, sight):
			_lines.append_array(_line(PackedVector3Array([e[0]]), BERRY_RADIUS * e[1], BerryBushes.YOUNG_COLOR, 0.09 * e[1]))
	for c: Vector3i in _squares_near(from, sight + LEEWAY + _longest):
		for e: Array in _ropes.get(c, []):
			if not is_instance_valid(e[0]):
				continue
			var fb: FlexBody = e[0]
			if fb.pos.is_empty() or fb == b.left.held_flex or fb == b.right.held_flex:
				continue
			var box: AABB = fb.aabb()
			if box.get_center().distance_to(from) >= sight + box.size.length() * 0.5:
				continue
			if e[2] == null or e[3] != [fb.origin, fb.pos]:
				e[3] = [fb.origin, fb.pos.duplicate()]   # a copy: ropes move their points in place
				e[2] = _line(Transform3D(Basis.IDENTITY, fb.origin) * fb.pos, fb.radius, SandboxPhysics.material(fb.mat.name).color, fb.total_length())
			_lines.append_array(e[2])


static func _line(points: PackedVector3Array, thick: float, col: Color, long_m: float, kin := 0.0) -> PackedFloat32Array:
	var out := PackedFloat32Array([points.size(), thick, col.r, col.g, col.b, AgentSenses.size_of(long_m), kin])
	out.append_array(points.to_byte_array().to_float32_array())
	return out


static func _plant_id(s: AgentSenses, mesh: Mesh) -> int:
	if not _ids.has(mesh):
		var t := s._triangles(mesh)
		var corner_cols: PackedColorArray = t["col"]
		var cols := PackedColorArray()
		cols.resize(corner_cols.size() / 3)
		for i in cols.size():
			cols[i] = corner_cols[i * 3]
		_ids[mesh] = ClassDB.class_call_static("LidarCore", "add_mesh", (t["tm"] as TriangleMesh).get_faces(), cols)
	return _ids[mesh]


## The shape of a loose thing, all white (its own colour is the tint). Forgotten together
## with the mesh, because things break into new pieces all the time.
static func _thing_id(mesh: Mesh) -> int:
	if not mesh.has_meta("lidar"):
		var shape := LooseShape.new()
		var tm := mesh.generate_triangle_mesh()
		if tm:
			var faces := tm.get_faces()
			var white := PackedColorArray()
			white.resize(faces.size() / 3)
			white.fill(Color.WHITE)
			shape.id = ClassDB.class_call_static("LidarCore", "add_mesh", faces, white)
		mesh.set_meta("lidar", shape)
	return (mesh.get_meta("lidar") as LooseShape).id


class LooseShape extends RefCounted:
	var id := -1
	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE and id >= 0:
			ClassDB.class_call_static("LidarCore", "free_mesh", id)


## A water mesh in pieces that each move up and down as a whole, so the water never has
## to be built again: the sea (tide), then rivers and lakes (rain) in bands, from water
## that a flood hardly lifts (far from the river) to water that rises all the way.
static func _water_ids(s: AgentSenses, mesh: Mesh) -> Array:
	if not _water.has(mesh):
		var t := s._triangles(mesh)
		var faces: PackedVector3Array = (t["tm"] as TriangleMesh).get_faces()
		var corner_cols: PackedColorArray = t["col"]
		var less: PackedVector2Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV]
		var part := []
		var cols := []
		for k in RISE_BANDS + 2:
			part.append(PackedVector3Array())
			cols.append(PackedColorArray())
		for i in range(0, faces.size(), 3):
			var level := faces[i].length() - Planet.radius
			var k := 0
			if absf(level) >= 0.05:
				var share := 1.0 - (less[i].x + less[i + 1].x + less[i + 2].x) / 3.0
				k = 1 + roundi(share * smoothstep(0.0, 1.5, level) * RISE_BANDS)
			part[k].append_array(faces.slice(i, i + 3))
			cols[k].append(corner_cols[i])
		var ids := []
		for k in part.size():
			ids.append(-1 if part[k].is_empty() else ClassDB.class_call_static("LidarCore", "add_mesh", part[k], cols[k]))
		_water[mesh] = ids
	return _water[mesh]
