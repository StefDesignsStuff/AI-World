class_name BerryBushes
extends Node3D
## Real food on the berry bushes. Every bush carries a few bunches of berries (like
## grapes): you can see them, pull them off, eat them, and they grow back.
##
## Only bushes near agents (or the camera) are looked after. From a few metres away a
## bunch is just a picture; when a hand could get to it, it becomes a real physics
## object hanging on the bush. Picked bunches are normal loose things from then on,
## until they rot. A picked spot stays empty until a new bunch has grown.
##
## Needs `source.props_near(pos, r, types)` (Planet). Numbers: tuning.cfg [food].

## Where the bunches hang on the bush model (metres, before the bush's own scale).
const SPOTS := [Vector3(0.36, 0.66, 0.15), Vector3(-0.15, 0.74, 0.36),
		Vector3(-0.36, 0.62, -0.15), Vector3(0.15, 0.70, -0.36)]
const KIND := "berry_bunch"
const YOUNG_COLOR := Color(0.55, 0.68, 0.25)   ## berries that are not ripe yet

var source: Object                  ## the planet
var world: PhysicsSandboxWorld
var sky: SkySystem                  ## its clock decides when berries are back

var _bushes := {}                   ## key -> {"at": Vector3, "spots": Array[Vector3]}, near watchers
const SQUARE := 16.0
var _squares := {}                 ## square of land (SQUARE wide) -> keys of the bushes in it
var _found_by := {}                ## watcher id -> bushes it found at its last search
var draw := true                   ## off without a screen
var _picked := {}                   ## key -> [day each spot is ripe again]
var _grow_days := {}                ## same, how many days that takes in all
var _plants := -1                   ## PlantLife.version at the last search
var _young_wait := 0.0
var _live := {}                     ## [key, spot] -> SandboxObject still hanging
var _loose: Array = []              ## [picked SandboxObject, day it rots]
var _prop_count := -1
var _seen_from := {}                ## watcher id -> where it was at the last search
var _pictures: MultiMeshInstance3D
var _slow := 0.0
var _fast := 0.0
var _redraw := false


func _ready() -> void:
	_pictures = MultiMeshInstance3D.new()
	_pictures.name = "Bunches"
	_pictures.multimesh = MultiMesh.new()
	_pictures.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_pictures.multimesh.use_colors = true
	_pictures.multimesh.mesh = _uncoloured(PlanetProps.berry_bunch())
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.vertex_color_is_srgb = true
	m.roughness = 0.6
	_pictures.material_override = m
	add_child(_pictures)


## The same shape without its own colours (the pictures bring theirs).
static func _uncoloured(mesh: Mesh) -> ArrayMesh:
	var a := mesh.surface_get_arrays(0)
	a[Mesh.ARRAY_COLOR] = null
	var out := ArrayMesh.new()
	out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	return out


## Forget everything (new planet). All bushes are full again.
func clear() -> void:
	for o in _live.values():
		if is_instance_valid(o):
			o.queue_free()
	_bushes.clear()
	_squares.clear()
	_found_by.clear()
	_picked.clear()
	_grow_days.clear()
	_live.clear()
	_loose.clear()
	_seen_from.clear()
	_redraw = true


## Bunches hanging within r metres of a point (world positions), for the agents' eyes.
func bunches_near(at: Vector3, r: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	for key in _bushes_near(at, r + 2.0):
		var b: Dictionary = _bushes[key]
		for k in SPOTS.size():
			if is_ripe(key, k) and (b["spots"][k] as Vector3).distance_to(at) <= r:
				out.append(b["spots"][k])
	return out


## Bunches still growing within r metres: [place, size 0.3 .. 0.9 of a ripe one]. Small and
## green, not to be picked yet.
func young_near(at: Vector3, r: float) -> Array:
	var out := []
	if not _picked.is_empty():
		for key in _bushes_near(at, r + 2.0):
			_young_on(key, out)
	return out.filter(func(e): return (e[0] as Vector3).distance_to(at) <= r)


func _young_on(key: Vector3i, out: Array) -> void:
	if not _picked.has(key):
		return
	for k in SPOTS.size():
		var left: float = _picked[key][k] - sky.time_days
		if left > 0.0:
			var share := 1.0 - left / maxf(_grow_days[key][k], 0.001)
			if share > 0.35:   # (before that: bare, then too small to see)
				out.append([_bushes[key]["spots"][k], snappedf(lerpf(0.3, 0.9, (share - 0.35) / 0.65), 0.1)])


## The bushes (their keys) within r of a point. Looks only in the squares around it.
func _bushes_near(at: Vector3, r: float) -> Array:
	var out := []
	var a := ((at - Vector3.ONE * r) / SQUARE).floor()
	var b := ((at + Vector3.ONE * r) / SQUARE).floor()
	for x in range(int(a.x), int(b.x) + 1):
		for y in range(int(a.y), int(b.y) + 1):
			for z in range(int(a.z), int(b.z) + 1):
				for key in _squares.get(Vector3i(x, y, z), []):
					if (_bushes[key]["at"] as Vector3).distance_to(at) <= r:
						out.append(key)
	return out


## Every ripe bunch near anyone (world positions).
func all_bunches() -> PackedVector3Array:
	var out := PackedVector3Array()
	for key in _bushes:
		for k in SPOTS.size():
			if is_ripe(key, k):
				out.append(_bushes[key]["spots"][k])
	return out


func is_ripe(key: Vector3i, spot: int) -> bool:
	return not _picked.has(key) or sky.time_days >= _picked[key][spot]


func _physics_process(delta: float) -> void:
	if source == null or world == null or sky == null or source.building:
		return
	_check_picked()
	_fast -= delta
	_slow -= delta
	if _slow <= 0.0:
		_slow = 1.0
		_find_bushes()
		_rot()
	if _fast <= 0.0:
		_fast = 0.15
		_hang_real_ones()
	if _redraw:
		_redraw = false
		_draw_pictures()


# ---------------------------------------------------------------- picking

## A hand has closed on a hanging bunch: it comes off the bush.
func _check_picked() -> void:
	for id in _live.keys():
		var o: SandboxObject = _live[id] if is_instance_valid(_live[id]) else null
		if o == null or o.is_queued_for_deletion():
			_live.erase(id)
			_redraw = true
		elif o.hands_holding > 0:
			_live.erase(id)
			o.collision_layer = Planet.OBJECT_LAYER
			o.collision_mask = Planet.TERRAIN_LAYER | Planet.OBJECT_LAYER
			o.freeze = false
			var key: Vector3i = id[0]
			if not _picked.has(key):
				var none := []
				none.resize(SPOTS.size())
				none.fill(-INF)
				_picked[key] = none
				_grow_days[key] = none.duplicate()
			var days := Tuning.num("food", "berry_regrow_days", 2.0)
			if PlantLife.now:
				days /= PlantLife.now.harvest(o.global_position)   # slower on tired soil
			_picked[key][id[1]] = sky.time_days + days
			_grow_days[key][id[1]] = days
			_loose.append([o, sky.time_days + Tuning.num("food", "berry_rot_days", 1.0)])


func _rot() -> void:
	for e in _loose.duplicate():
		if not is_instance_valid(e[0]):
			_loose.erase(e)
		elif sky.time_days >= e[1] and e[0].hands_holding == 0:
			if PlantLife.now:
				PlantLife.now.fruit_rotted(e[0].global_position)
			e[0].queue_free()
			_loose.erase(e)


# ---------------------------------------------------------------- near agents

func _agents() -> Array:
	return get_tree().get_nodes_in_group("detail_watchers").filter(func(n): return n is Node3D)


func _find_bushes() -> void:
	var r := Tuning.num("food", "berry_view_distance_m", 45.0)
	var eyes := _agents()
	var cam := get_viewport().get_camera_3d()
	if cam:
		eyes.append(cam)
	if source.prop_count != _prop_count:   # bushes were planted
		_prop_count = source.prop_count
		_seen_from.clear()
	if PlantLife.now and PlantLife.now.version != _plants:   # a bush grew up or died
		_plants = PlantLife.now.version
		_seen_from.clear()
	var moved: bool = _seen_from.size() != eyes.size()
	for n in eyes:
		if not _seen_from.has(n.get_instance_id()) or (_seen_from[n.get_instance_id()] as Vector3).distance_to(n.global_position) > 5.0:
			moved = true
			_seen_from.erase(n.get_instance_id())   # only those that moved search again
	# Berries that ripened since the last look appear without anyone moving.
	for key in _picked.keys():
		var waiting := false
		for d in _picked[key]:
			if d > sky.time_days:
				waiting = true
			elif d > -INF:
				_redraw = true
		if not waiting:
			_picked.erase(key)
			_grow_days.erase(key)
		elif _bushes.has(key) and _young_wait <= 0.0:
			_redraw = true   # the young ones swell
	_young_wait = 20.0 if _young_wait <= 0.0 else _young_wait - 1.0
	if not moved:
		return
	var found := {}
	var found_by := {}
	var seen_from := {}
	for n in eyes:
		var id: int = n.get_instance_id()
		var mine := {}
		found_by[id] = mine
		if _seen_from.has(id):
			seen_from[id] = _seen_from[id]
			mine.merge(_found_by[id])
			found.merge(mine)
			continue
		var at: Vector3 = n.global_position
		seen_from[id] = at
		if n is Camera3D and at.length() > Planet.radius + 400.0:
			continue   # looking at the whole planet
		for p in source.props_near(at, r + 5.0, ["bush"]):
			if p.get("growth", 1.0) < 1.0:
				continue   # too young for berries
			var xf: Transform3D = p["xf"]
			# Named by where it stands: prop numbers change when the world is edited.
			var key := Vector3i((xf.origin * 20.0).round())
			if not found.has(key):
				found[key] = _bushes[key] if _bushes.has(key) else {"at": xf.origin, "spots": SPOTS.map(func(s): return xf * s)}
			mine[key] = found[key]
	for id in _live.keys():
		if not found.has(id[0]):
			_unhang(id)
	_bushes = found
	_seen_from = seen_from
	_found_by = found_by
	_squares.clear()
	for key in _bushes:
		var c := Vector3i(((_bushes[key]["at"] as Vector3) / SQUARE).floor())
		if not _squares.has(c):
			_squares[c] = []
		_squares[c].append(key)
	_redraw = true


## Bunches within reach soon become real objects; the rest go back to being pictures.
func _hang_real_ones() -> void:
	var r := Tuning.num("food", "berry_real_distance_m", 3.5)
	var near := {}
	for n in _agents():
		for key in _bushes_near(n.global_position, r):
			near[key] = true
	for key in near:
		for k in SPOTS.size():
			if is_ripe(key, k) and not _live.has([key, k]):
				_hang([key, k], _bushes[key]["spots"][k])
	for id in _live.keys():
		if not near.has(id[0]):
			_unhang(id)


func _hang(id: Array, at: Vector3) -> void:
	var o := ObjectFactory.make(KIND) as SandboxObject
	o.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	o.freeze = true
	o.collision_layer = 0   # you push through a bush, berries included
	o.collision_mask = 0
	world.add_child(o)
	o.global_position = at
	o.reset_physics_interpolation()
	_live[id] = o
	_redraw = true


func _unhang(id: Array) -> void:
	if is_instance_valid(_live[id]):
		_live[id].queue_free()
	_live.erase(id)
	_redraw = true


func _draw_pictures() -> void:
	if not draw:
		return
	var at := PackedVector3Array()
	var young := []
	for key in _bushes:
		_young_on(key, young)
		for k in SPOTS.size():
			if is_ripe(key, k) and not _live.has([key, k]):
				at.append(_bushes[key]["spots"][k])
	var mm := _pictures.multimesh
	mm.instance_count = at.size() + young.size()
	if mm.instance_count == 0:
		return
	var first: Vector3 = young[0][0] if at.is_empty() else at[0]
	_pictures.global_position = first
	_pictures.reset_physics_interpolation()
	for i in at.size():
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, at[i] - first))
		mm.set_instance_color(i, SandboxPhysics.material("berry").color)
	for i in young.size():
		var size: float = young[i][1]
		mm.set_instance_transform(at.size() + i, Transform3D(Basis.from_scale(Vector3.ONE * size), young[i][0] - first))
		mm.set_instance_color(at.size() + i, YOUNG_COLOR)
