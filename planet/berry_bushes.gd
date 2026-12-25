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

var source: Object                  ## the planet
var world: PhysicsSandboxWorld
var sky: SkySystem                  ## its clock decides when berries are back

var _bushes := {}                   ## key -> {"at": Vector3, "spots": Array[Vector3]}, near watchers
var _picked := {}                   ## key -> [day each spot is ripe again]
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
	_pictures.multimesh.mesh = PlanetProps.berry_bunch()
	var m := StandardMaterial3D.new()
	m.albedo_color = SandboxPhysics.material("berry").color
	m.roughness = 0.6
	_pictures.material_override = m
	add_child(_pictures)


## Forget everything (new planet). All bushes are full again.
func clear() -> void:
	for o in _live.values():
		if is_instance_valid(o):
			o.queue_free()
	_bushes.clear()
	_picked.clear()
	_live.clear()
	_loose.clear()
	_seen_from.clear()
	_redraw = true


## Bunches hanging within r metres of a point (world positions), for the agents' eyes.
func bunches_near(at: Vector3, r: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	for key in _bushes:
		var b: Dictionary = _bushes[key]
		if (b["at"] as Vector3).distance_to(at) > r + 2.0:
			continue
		for k in SPOTS.size():
			if is_ripe(key, k) and (b["spots"][k] as Vector3).distance_to(at) <= r:
				out.append(b["spots"][k])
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
			_picked[key][id[1]] = sky.time_days + Tuning.num("food", "berry_regrow_days", 2.0)
			_loose.append([o, sky.time_days + Tuning.num("food", "berry_rot_days", 1.0)])


func _rot() -> void:
	for e in _loose.duplicate():
		if not is_instance_valid(e[0]):
			_loose.erase(e)
		elif sky.time_days >= e[1] and e[0].hands_holding == 0:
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
	var moved: bool = _seen_from.size() != eyes.size() or source.prop_count != _prop_count   # or bushes were planted
	_prop_count = source.prop_count
	for n in eyes:
		if not _seen_from.has(n.get_instance_id()) or (_seen_from[n.get_instance_id()] as Vector3).distance_to(n.global_position) > 5.0:
			moved = true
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
	if not moved:
		return
	_seen_from.clear()
	var found := {}
	for n in eyes:
		var at: Vector3 = n.global_position
		_seen_from[n.get_instance_id()] = at
		if n is Camera3D and at.length() > Planet.radius + 400.0:
			continue   # looking at the whole planet
		for p in source.props_near(at, r + 5.0, ["bush"]):
			var xf: Transform3D = p["xf"]
			# Named by where it stands: prop numbers change when the world is edited.
			var key := Vector3i((xf.origin * 20.0).round())
			if found.has(key):
				continue
			found[key] = _bushes.get(key, {"at": xf.origin, "spots": SPOTS.map(func(s): return xf * s)})
	for id in _live.keys():
		if not found.has(id[0]):
			_unhang(id)
	_bushes = found
	_redraw = true


## Bunches within reach soon become real objects; the rest go back to being pictures.
func _hang_real_ones() -> void:
	var r := Tuning.num("food", "berry_real_distance_m", 3.5)
	var agents := _agents()
	for key in _bushes:
		var b: Dictionary = _bushes[key]
		var near := false
		for n in agents:
			if (n.global_position as Vector3).distance_to(b["at"]) < r:
				near = true
				break
		for k in SPOTS.size():
			var id := [key, k]
			if near and is_ripe(key, k) and not _live.has(id):
				_hang(id, b["spots"][k])
			elif not near and _live.has(id):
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
	var at := PackedVector3Array()
	for key in _bushes:
		for k in SPOTS.size():
			if is_ripe(key, k) and not _live.has([key, k]):
				at.append(_bushes[key]["spots"][k])
	var mm := _pictures.multimesh
	mm.instance_count = at.size()
	if at.is_empty():
		return
	_pictures.global_position = at[0]
	_pictures.reset_physics_interpolation()
	for i in at.size():
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, at[i] - at[0]))
