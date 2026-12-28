class_name PropStreamer
extends Node3D
## Trees, rocks and plants only exist near the camera and the agents. A 150 km
## planet would hold tens of millions of trees, so nothing is stored: the props
## of a macro face are grown from a hash of the face and the world seed, the
## same every time, whenever someone comes near. Hand edits (props removed or
## added with the editor) are kept per face in Planet._prop_edits and saved.
##
## - near (< near_m from the camera): every prop with its detailed model
## - far (< far_m): only trees, a thinned-out set with the cheap models
## - solid (< collision_m from agents / loose objects): trunk and rock colliders

const MOST_PLACED := 2000   # faces whose props are kept worked out
const MOST_GROWN := 4000    # faces whose props are remembered (twice as many far ones)
const TILE_SHIFT := 2   # 4 macro faces per prop tile (~200 m on the 150 km planet)

var planet: Planet
var near_m := 350.0
var far_m := 1000.0
var collision_m := 60.0
var far_keep := 6         # far away only every Nth tree is drawn (bigger)
var detail_m := 150.0     # trees use their detailed model closer than this
var small_m := 200.0      # bushes, ferns, rocks... are hidden beyond this
var _budget_ms := 4

var _cache := {}          # macro face -> [types: PackedByteArray, data: PackedFloat32Array]
var _placed := {}         # macro face -> [its _cache entry, tree scale, what props_near tells about each prop]
var _far_cache := {}      # macro face -> same, the thinned far trees
var _tiles := {}          # tile -> [state (1 far, 2 near), nodes: Array, season look]
var _kept_look := {}      # (tile, state) -> season look of the plants kept for it
var _want := {}           # tile -> wanted state
var _look := {}           # tile -> season look its plants should have now
var _col_faces := {}      # macro face -> true while its props are solid
var _col_tiles := {}      # tile -> StaticBody3D
var _timer := 0.0
var _cam_last := Vector3.INF

## Props drawn right now (near + far), for the HUD and tests.
var prop_count := 0


func setup(p: Planet) -> void:
	planet = p
	near_m = Tuning.num("props", "near_distance_m", 350.0)
	far_m = Tuning.num("props", "far_distance_m", 1000.0)
	collision_m = Tuning.num("props", "collision_distance_m", 60.0)
	far_keep = maxi(1, Tuning.integer("props", "far_keep_every", 6))
	detail_m = Tuning.num("props", "tree_detail_distance_m", 150.0)
	small_m = Tuning.num("props", "small_prop_view_distance_m", 200.0)
	_budget_ms = Tuning.integer("props", "build_ms_per_frame", 4)


func _physics_process(_delta: float) -> void:
	if planet == null or planet.building or planet._faces.is_empty():
		return
	update_collision()


func _process(delta: float) -> void:
	if planet == null or planet.building or planet._faces.is_empty():
		return
	_timer -= delta
	if planet.terrain.camera_jumped(_cam_last):
		_timer = 0.0
	if _timer <= 0.0:
		_timer = 0.3
		update_now()
	_work(_budget_ms)


## Works out which tiles should show props, and which props must be solid.
func update_now(force := false) -> void:
	var lod: TerrainLOD = planet.terrain
	if lod == null:
		return
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam:
		var cp := cam.global_position
		var alt := cp.length() - planet.radius
		if force or _cam_last == Vector3.INF or cp.distance_to(_cam_last) > maxf(3.0, alt * 0.05):
			_cam_last = cp
			var want := {}
			if alt < far_m:
				for fd in lod._faces_near(cp, far_m):
					var t: int = fd[0] >> TILE_SHIFT
					var st := 2 if fd[1] < near_m else 1
					want[t] = maxi(want.get(t, 0), st)
			_want = want
	# Season looks (a new season swaps the plant models of the tiles it reaches).
	_look.clear()
	for t in _want:
		_look[t] = _tile_look(t)
	update_collision()
	# hide tiles nobody wants any more
	for t in _tiles.keys():
		if not _want.has(t):
			_put_away(t)
	# forget generated props far from everyone, the oldest first
	if _cache.size() > MOST_GROWN:
		for fi: int in _cache.keys():
			if not _want.has(fi >> TILE_SHIFT) and not _col_faces.has(fi):
				_cache.erase(fi)
				if _cache.size() <= MOST_GROWN * 3 / 4:
					break
	if _far_cache.size() > MOST_GROWN * 2:
		for fi: int in _far_cache.keys():
			if not _want.has(fi >> TILE_SHIFT):
				_far_cache.erase(fi)
				if _far_cache.size() <= MOST_GROWN * 3 / 2:
					break


var _phys_cache := {}   # watcher id -> [position, faces near it]


## Solid trunks and rocks around agents and loose objects (every physics step,
## a watcher is only looked at again when it moved a few metres).
func update_collision() -> void:
	var lod: TerrainLOD = planet.terrain
	if lod == null:
		return
	var seen := {}
	var moved := false
	for pt in lod._physics_points():
		var id: int = pt[0]
		var p: Vector3 = pt[1]
		seen[id] = true
		var c: Array = _phys_cache.get(id, [])
		if c.is_empty() or (c[0] as Vector3).distance_to(p) > collision_m * 0.25:
			var faces := PackedInt32Array()
			for fd in lod._faces_near(p, collision_m):
				faces.append(fd[0])
			_phys_cache[id] = [p, faces]
			moved = true
	for id in _phys_cache.keys():
		if not seen.has(id):
			_phys_cache.erase(id)
			moved = true
	if not moved:
		return
	var col := {}
	for id in _phys_cache:
		for fi in _phys_cache[id][1]:
			col[fi] = true
	var changed := {}
	for fi in _col_faces.keys():
		if not col.has(fi):
			_col_faces.erase(fi)
			changed[fi >> TILE_SHIFT] = true
	for fi in col:
		if not _col_faces.has(fi):
			_col_faces[fi] = true
			changed[fi >> TILE_SHIFT] = true
	for t in changed:
		_build_col_tile(t)


## Builds every wanted tile right away (tests, pictures).
func finish_now() -> void:
	update_now(true)
	_work(1000000)


func _work(budget_ms: int) -> void:
	var t0 := Time.get_ticks_msec()
	# nearest first: near tiles before far ones
	for pass_state in [2, 1]:
		for t in _want:
			if Time.get_ticks_msec() - t0 > budget_ms:
				_count()
				return
			var st: int = _want[t]
			if st != pass_state:
				continue
			if _tiles.has(t) and _tiles[t][0] == st and _tiles[t][2] == _look.get(t, "summer"):
				continue
			_show_tile(t, st)
	_count()


func _count() -> void:
	var n := 0
	for t in _tiles:
		for node in _tiles[t][1]:
			if node is MultiMeshInstance3D and node.visibility_range_begin == 0.0:
				n += node.multimesh.instance_count
	prop_count = n


## Props of one macro face: [types, data] (8 floats each, see Planet).
func face_props(fi: int) -> Array:
	if _cache.has(fi):
		return _cache[fi]
	var r := planet._grow_face_props(fi, false)
	_cache[fi] = r
	return r


func _face_far(fi: int) -> Array:
	if _far_cache.has(fi):
		return _far_cache[fi]
	var r := planet._grow_face_props(fi, true)
	_far_cache[fi] = r
	return r


## Something changed on these faces (editing): grow their props again.
func refresh_faces(faces: PackedInt32Array) -> void:
	var tiles := {}
	for fi in planet.terrain.faces_touched_by(faces):   # (their ground moved too)
		_cache.erase(fi)
		_placed.erase(fi)
		_far_cache.erase(fi)
		tiles[fi >> TILE_SHIFT] = true
	for t in tiles:
		for st in [1, 2]:
			planet.kept.drop(Vector3i(KeptPlaces.PLANTS, t, st))
		if _tiles.has(t):
			var st: int = _tiles[t][0]
			_free_tile(t)
			_build_tile(t, st)
		if _col_tiles.has(t):
			_build_col_tile(t)


## A plant of this face died or came back (the ground stays as it is).
func refresh_props(fi: int) -> void:
	_cache.erase(fi)
	_placed.erase(fi)
	var t := fi >> TILE_SHIFT
	planet.kept.drop(Vector3i(KeptPlaces.PLANTS, t, 2))
	if _tiles.has(t) and _tiles[t][0] == 2:
		_build_tile(t, 2)
	if _col_tiles.has(t):
		_build_col_tile(t)


func _tile_look(t: int) -> String:
	var fi := t << TILE_SHIFT
	return planet.plant_look(planet._vpos(planet._faces[fi * 3]))


## Nobody is near: hide the plants of a tile and keep them for next time.
func _put_away(t: int) -> void:
	if not _tiles.has(t):
		return
	var e: Array = _tiles[t]
	_tiles.erase(t)
	planet.kept.keep(Vector3i(KeptPlaces.PLANTS, t, e[0]), e[1], KeptPlaces.bytes_of(e[1]))
	_kept_look[Vector2i(t, e[0])] = e[2]


## Shows a tile's plants: the ones from last time, or new ones (also when the season
## changed since).
func _show_tile(t: int, st: int) -> void:
	_put_away(t)
	var look: String = _look[t] if _look.has(t) else _tile_look(t)
	var key := Vector3i(KeptPlaces.PLANTS, t, st)
	if _kept_look.get(Vector2i(t, st), "") != look:
		planet.kept.drop(key)
	var nodes: Variant = planet.kept.take(key)
	_kept_look.erase(Vector2i(t, st))
	if nodes == null:
		_build_tile(t, st)
		return
	for n: Node3D in nodes:
		n.visible = true
	_tiles[t] = [st, nodes, look]


func _free_tile(t: int) -> void:
	if _tiles.has(t):
		for n in _tiles[t][1]:
			if is_instance_valid(n):
				n.queue_free()
		_tiles.erase(t)


func _build_tile(t: int, st: int) -> void:
	_free_tile(t)
	var tree_scale := Tuning.num("props", "tree_scale", 1.0)
	var by_mesh := {}    # mesh name -> Array of [Transform3D, Color]
	var f0 := t << TILE_SHIFT
	var look: String = _look[t] if _look.has(t) else _tile_look(t)
	for fi in range(f0, f0 + (1 << TILE_SHIFT)):
		var fp: Array = face_props(fi) if st == 2 else _face_far(fi)
		var types: PackedByteArray = fp[0]
		var data: PackedFloat32Array = fp[1]
		for k in types.size():
			if data[k * 8 + 4] <= 0.0:
				continue   # died, growing back (PlantLife)
			var ti := int(types[k])
			var pname: String = Planet.PROP_TYPES[ti]
			var sp := planet.prop_species(fi, k, ti, data)
			if sp != "":
				var key := planet.plant_mesh_key(sp, look, false)
				if key != "":
					pname = key
					planet.plant_mesh_key(sp, look, true)   # (loads the far model, if there is one)
			var has_far: bool = planet._meshes.get(pname + "_far") != null
			if st == 1 and not has_far:
				continue
			var xf := planet._face_prop_xf(fi, data, k, ti, tree_scale)
			var e := [xf, Color(data[k * 8 + 5], data[k * 8 + 6], data[k * 8 + 7])]
			# near tiles: detailed model up close, cheap one further out
			var names := [pname + "_far"] if st == 1 else ([pname, pname + "_far"] if has_far else [pname])
			for mesh_name in names:
				if not by_mesh.has(mesh_name):
					by_mesh[mesh_name] = []
				by_mesh[mesh_name].append(e)
	var nodes := []
	if by_mesh.is_empty():
		_tiles[t] = [st, nodes, look]
		return
	var centre := Vector3.ZERO
	var cnt := 0
	for m in by_mesh:
		for e in by_mesh[m]:
			centre += e[0].origin
			cnt += 1
	centre /= cnt
	var origin := Transform3D(Basis(), centre)
	var inv := origin.affine_inverse()
	var own: Array = planet._meshes.get("own_materials", [])
	for m in by_mesh:
		var list: Array = by_mesh[m]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = planet._meshes[m]
		mm.instance_count = list.size()
		for k in list.size():
			mm.set_instance_transform(k, inv * list[k][0])
			mm.set_instance_color(k, list[k][1])
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "%s_%d" % [m, t]
		mmi.multimesh = mm
		mmi.transform = origin
		if not own.has(m):
			mmi.material_override = planet._props_material
		mmi.material_overlay = WeatherView.overlay_for(m)   # fungi and corals glow at night
		if st == 1:
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif m.ends_with("_far"):
			mmi.visibility_range_begin = detail_m
			mmi.visibility_range_begin_margin = 20.0
		elif planet._meshes.get(m + "_far") != null:
			mmi.visibility_range_end = detail_m
			mmi.visibility_range_end_margin = 20.0
		else:
			mmi.visibility_range_end = small_m
			mmi.visibility_range_end_margin = 20.0
		add_child(mmi)
		nodes.append(mmi)
	_tiles[t] = [st, nodes, look]


func _build_col_tile(t: int) -> void:
	if _col_tiles.has(t) and is_instance_valid(_col_tiles[t]):
		_col_tiles[t].queue_free()
	_col_tiles.erase(t)
	if Tuning.integer("props", "collision", 1) != 1:
		return
	var tree_scale := Tuning.num("props", "tree_scale", 1.0)
	var body := StaticBody3D.new()
	body.name = "PropCollision_%d" % t
	body.collision_layer = Planet.TERRAIN_LAYER
	body.collision_mask = 0
	var pm := PhysicsMaterial.new()
	pm.friction = 0.8
	body.physics_material_override = pm
	var n := 0
	var f0 := t << TILE_SHIFT
	var centre := Vector3.INF
	for fi in range(f0, f0 + (1 << TILE_SHIFT)):
		if not _col_faces.has(fi):
			continue
		var fp := face_props(fi)
		var types: PackedByteArray = fp[0]
		var data: PackedFloat32Array = fp[1]
		for k in types.size():
			if data[k * 8 + 4] <= 0.0:
				continue   # died, growing back (PlantLife)
			var ti := int(types[k])
			var xf := planet._face_prop_xf(fi, data, k, ti, tree_scale)
			if centre == Vector3.INF:
				centre = xf.origin
			var shp := planet._prop_shape(ti, xf, planet.prop_species(fi, k, ti, data))
			if shp.is_empty():
				continue
			var so := body.create_shape_owner(body)
			body.shape_owner_add_shape(so, shp[0])
			var local: Transform3D = shp[1]
			local.origin -= centre
			body.shape_owner_set_transform(so, local)
			n += 1
	if n == 0:
		body.free()
		return
	body.position = centre
	add_child(body)
	_col_tiles[t] = body


## Props standing within r of pos: [{"type", "xf", "index", "tint", "species", "mesh"}]
## (index = face * 4096 + k; species = the Blender plant or ""; mesh = its model today).
## The answers are shared between everyone who asks: don't change what is in them (the eyes
## keep their own notes about a prop in it, "for_eyes").
func props_near(pos: Vector3, r: float, types: Array = []) -> Array:
	var out := []
	var lod: TerrainLOD = planet.terrain
	if lod == null:
		return out
	var tree_scale := Tuning.num("props", "tree_scale", 1.0)
	for fd in lod._faces_near(pos, r):
		var by_type := _placed_props(fd[0], tree_scale)
		for pname: String in (by_type if types.is_empty() else types):
			for p: Array in by_type.get(pname, []):
				if (p[0] as Vector3).distance_to(pos) <= r:
					out.append(p[1])
	return out


## Where the props of a face stand: type -> [[place, the answer for props_near], ...]. Working
## out where a hundred trees stand takes a while and many agents ask about the same ones.
func _placed_props(fi: int, tree_scale: float) -> Dictionary:
	var fp := face_props(fi)
	var look := planet.plant_look(planet._vpos(planet._faces[fi * 3]))
	if _placed.has(fi) and is_same(_placed[fi][0], fp) and _placed[fi][1] == tree_scale and _placed[fi][3] == look:
		return _placed[fi][2]
	if _placed.size() >= MOST_PLACED:
		_placed.clear()
	var tp: PackedByteArray = fp[0]
	var data: PackedFloat32Array = fp[1]
	var by_type := {}
	for k in tp.size():
		if data[k * 8 + 4] <= 0.0:
			continue
		var pname: String = Planet.PROP_TYPES[tp[k]]
		var xf := planet._face_prop_xf(fi, data, k, int(tp[k]), tree_scale)
		var sp := planet.prop_species(fi, k, int(tp[k]), data)
		var mesh: Mesh = planet._meshes[pname]
		if sp != "":
			var key := planet.plant_mesh_key(sp, look, false)
			if key != "":
				mesh = planet._meshes[key]
		if not by_type.has(pname):
			by_type[pname] = []
		by_type[pname].append([xf.origin, {"type": pname, "xf": xf, "index": fi * 4096 + k,
				"tint": Color(data[k * 8 + 5], data[k * 8 + 6], data[k * 8 + 7]),
				"species": sp, "mesh": mesh}])
	_placed[fi] = [fp, tree_scale, by_type, look]
	return by_type
