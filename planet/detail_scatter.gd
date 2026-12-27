class_name DetailScatter
extends Node3D
## Small ground detail (grass tufts, flowers, pebbles, small ferns, moss) that
## only exists near the camera and the agents. Nothing is saved: each cell is
## filled the same way every time from a hash of its id + the world seed, and
## thrown away again when nobody is near. No collision.
##
## It needs a "source" with two functions (Planet has them; the future
## chunk-LOD terrain will offer the same two):
##   detail_cells_near(pos: Vector3, r: float) -> PackedInt32Array
##   detail_cell_data(cell: int) -> {"tris": PackedVector3Array, "biome": PackedByteArray, "wet": PackedByteArray}
## ("wet": 1 = under water, 2 = beach sand.)
## Watchers: the current camera plus every node in the "detail_watchers" group
## (agent bodies add themselves).

var source: Object
var world_seed := 0
var radius_m := 120.0

var _meshes := {}
var _cells := {}          # cell -> Array[MultiMeshInstance3D]
var _todo: Array = []     # cells waiting to be filled (one per frame)
var _timer := 0.0
var _mat: StandardMaterial3D

## Per biome: [detail name, instances per m2, tint]. Index = Planet.Biome.
var _rules := {}
var _cam_last := Vector3.ZERO


func _ready() -> void:
	radius_m = Tuning.num("detail", "radius_m", 120.0)
	_meshes = PlanetProps.detail_meshes()
	_mat = StandardMaterial3D.new()
	_mat.vertex_color_use_as_albedo = true
	_mat.vertex_color_is_srgb = true
	_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_mat.roughness = 0.95
	var k := Tuning.num("detail", "density", 1.0)
	var B := Planet.Biome
	var green := Color(1, 1, 1)
	var dry := Color(1.25, 1.1, 0.6)
	var cold := Color(0.85, 0.95, 0.9)
	_rules = {
		B.GRASS: [["tuft", 0.7 * k, green], ["flower", 0.03 * k, Color(1.0, 0.9, 0.3)]],
		B.MEADOW: [["tuft", 0.9 * k, green], ["flower", 0.12 * k, Color(0.7, 0.5, 1.0)],
				["flower", 0.06 * k, Color(1.0, 1.0, 0.95)], ["pebble", 0.04 * k, green]],
		B.PLAINS: [["tuft", 1.0 * k, green], ["flower", 0.05 * k, Color(1.0, 0.9, 0.3)],
				["flower", 0.03 * k, Color(1.0, 1.0, 0.95)]],
		B.ICE: [["tuft", 0.45 * k, cold], ["moss_s", 0.35 * k, Color(0.9, 1.0, 0.8)],
				["pebble", 0.08 * k, green]],
		B.JUNGLE: [["fern_s", 0.35 * k, Color(0.8, 0.9, 0.8)], ["tuft", 0.1 * k, Color(0.7, 0.8, 0.7)]],
		B.FOREST: [["fern_s", 0.12 * k, green], ["tuft", 0.25 * k, cold], ["moss_s", 0.08 * k, green]],
		B.COLD_FOREST: [["moss_s", 0.35 * k, Color(0.85, 0.95, 0.75)], ["moss_s", 0.08 * k, Color(1.4, 1.4, 1.1)],
				["fern_s", 0.04 * k, green], ["pebble", 0.03 * k, green]],
		B.ROCK: [["pebble", 0.15 * k, green]],
		B.VOLCANO: [["pebble", 0.25 * k, Color(0.35, 0.3, 0.32)]],
		B.DESERT: [["pebble", 0.04 * k, Color(1.2, 1.0, 0.8)]],
		B.CACTUS: [["tuft", 0.15 * k, dry], ["pebble", 0.05 * k, green]],
		B.FUNGI: [["moss_s", 0.3 * k, Color(1.6, 0.55, 2.4)], ["tuft", 0.1 * k, Color(1.4, 0.6, 2.0)]],
	}
	if source and source.has_signal("detail_cells_changed"):
		source.detail_cells_changed.connect(_on_cells_changed)


## Throw everything away (new planet / loaded world).
func clear() -> void:
	for c in _cells:
		for n in _cells[c]:
			n.queue_free()
	_cells.clear()
	_todo.clear()


## Kept grass of a cell we left, or new grass.
func _show(cell: int) -> Array:
	var kept: KeptPlaces = source.get("kept")
	var nodes: Variant = kept.take(Vector3i(KeptPlaces.GRASS, cell, 0)) if kept else null
	if nodes == null:
		return _fill(cell)
	for n: Node3D in nodes:
		n.visible = true
	return nodes


func _on_cells_changed(cells: Array) -> void:
	var kept: KeptPlaces = source.get("kept")
	for c in cells:
		if kept:
			kept.drop(Vector3i(KeptPlaces.GRASS, c, 0))
		if _cells.has(c):
			for n in _cells[c]:
				n.queue_free()
			_cells.erase(c)


func _watch_points() -> Array:
	var pts := []
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam:
		pts.append(cam.global_position)
	for n in get_tree().get_nodes_in_group("detail_watchers"):
		if n is Node3D:
			pts.append(n.global_position)
	return pts


func _process(delta: float) -> void:
	if source == null:
		return
	if not _todo.is_empty():
		var c: int = _todo.pop_front()
		if not _cells.has(c):
			_cells[c] = _show(c)
	_timer -= delta
	var cam := get_viewport().get_camera_3d()
	if cam and cam.global_position.distance_to(_cam_last) > radius_m * 0.25:
		_timer = 0.0   # moved a lot: look right away
	if _timer > 0.0:
		return
	_timer = 0.4
	_cam_last = cam.global_position if cam else Vector3.ZERO
	update_now()


## Works out which cells are wanted now. Cells far from everyone are hidden and kept.
func update_now() -> void:
	var kept: KeptPlaces = source.get("kept")
	var want := {}
	for p in _watch_points():
		for c in source.detail_cells_near(p, radius_m):
			want[c] = true
	for c in _cells.keys():
		if not want.has(c):
			var nodes: Array = _cells[c]
			_cells.erase(c)
			if kept and not source.get("building"):
				kept.keep(Vector3i(KeptPlaces.GRASS, c, 0), nodes, KeptPlaces.bytes_of(nodes))
			else:
				for n in nodes:
					n.queue_free()
	for c in want:
		if _cells.has(c):
			continue
		if kept and kept.has(Vector3i(KeptPlaces.GRASS, c, 0)):
			_cells[c] = _show(c)   # been here before: it only has to be shown
		elif not _todo.has(c):
			_todo.append(c)


## Fills every wanted cell right away (tests, screenshots).
func fill_all_now() -> void:
	update_now()
	while not _todo.is_empty():
		var c: int = _todo.pop_front()
		if not _cells.has(c):
			_cells[c] = _show(c)


func instance_count() -> int:
	var n := 0
	for c in _cells:
		for mmi in _cells[c]:
			n += (mmi as MultiMeshInstance3D).multimesh.instance_count
	return n


func _fill(cell: int) -> Array:
	var d: Dictionary = source.detail_cell_data(cell)
	var tris: PackedVector3Array = d.tris
	var bio: PackedByteArray = d.biome
	var wet: PackedByteArray = d.wet
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(cell * 92821 + world_seed * 31 + 7)
	var xf_by := {}    # detail name -> Array of [Transform3D, Color]
	var centre := Vector3.ZERO
	for k in bio.size():
		centre += tris[k * 3]
	centre /= maxf(bio.size(), 1.0)
	for k in bio.size():
		var rules: Array = _rules.get(int(bio[k]), [])
		if rules.is_empty() or wet[k] == 1:
			continue
		var a := tris[k * 3]
		var b := tris[k * 3 + 1]
		var c := tris[k * 3 + 2]
		var cross := (b - a).cross(c - a)
		var area := cross.length() * 0.5
		var up := ((a + b + c) / 3.0).normalized()
		var flat := absf(cross.normalized().dot(up))
		var beach := wet[k] == 2   # sand: pebbles only
		for r in rules:
			var nm: String = r[0]
			if nm != "pebble" and flat < 0.7:
				continue
			if beach and nm != "pebble":
				continue
			var expected: float = area * r[1]
			var n := int(expected)
			if rng.randf() < expected - n:
				n += 1
			if not xf_by.has(nm):
				xf_by[nm] = []
			for _i in n:
				var u := rng.randf()
				var v := rng.randf()
				if u + v > 1.0:
					u = 1.0 - u
					v = 1.0 - v
				var p := a + (b - a) * u + (c - a) * v
				var basis := Basis(Quaternion(Vector3.UP, up)) * Basis(Vector3.UP, rng.randf() * TAU)
				basis = basis.scaled(Vector3.ONE * rng.randf_range(0.7, 1.4))
				var col: Color = r[2] * rng.randf_range(0.85, 1.1)
				xf_by[nm].append([Transform3D(basis, p - centre), col])
	var out := []
	for nm in xf_by:
		var list: Array = xf_by[nm]
		if list.is_empty():
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = _meshes[nm]
		mm.instance_count = list.size()
		for i in list.size():
			mm.set_instance_transform(i, list[i][0])
			var col: Color = list[i][1]
			col.a = 1.0
			mm.set_instance_color(i, col)
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.material_override = _mat
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.position = centre
		add_child(mmi)
		out.append(mmi)
	return out
