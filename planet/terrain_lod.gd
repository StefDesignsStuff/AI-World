class_name TerrainLOD
extends Node3D
## Draws the planet's ground in pieces, so a 150 km planet (or a 1000 km one)
## fits in memory:
## - Far away: "root" chunks made of the coarse macro faces (~100 m triangles
##   on the 150 km planet). Every root exists all the time.
## - Near the camera: macro faces are swapped for finer triangles (down to a
##   few metres), more the closer they are. Grouped into tiles of 16 macro faces.
## - Collision is only built under things that move: agents (group
##   "detail_watchers"), loose objects (group "ground_watchers" and the
##   sandbox physics objects). Everything else needs no ground to stand on.
## Pieces at different detail meet with short "skirts" hanging down, so no
## cracks show. All heights come from Planet.fine_height(), the same function
## that answers Planet.ground_height().

const TILE_SHIFT := 4         # 16 macro faces per tile

var planet: Planet
var material: Material
var water_material: Material
var root_shift := 10          # macro face >> root_shift = root chunk

var _roots := {}              # root -> MeshInstance3D (coarse ground)
var _water := {}              # root -> MeshInstance3D
var _far_rivers := {}         # root -> MeshInstance3D (thin far river water; not for eyes)
var _level := {}              # macro face -> fine level built now (>= 1)
var _ref_verts := {}          # macro vertex -> number of refined faces around it
var _tiles := {}              # tile -> MeshInstance3D (fine ground)
var _col := {}                # macro face -> true while it has collision
var _col_tiles := {}          # tile -> StaticBody3D
var _dirty_roots := {}
var _dirty_tiles := {}
var _timer := 0.0
var _cam_last := Vector3.INF
var _cam_want := {}
var _ground_mat: PhysicsMaterial
var _k := 0.02                # fine triangle size per metre of distance
var _max_level := 5
var _max_dist := 2500.0
var _col_r := 40.0
var _budget_ms := 6

## Counters for tests and the HUD.
var fine_faces := 0
var collision_faces := 0


func setup(p: Planet) -> void:
	planet = p
	root_shift = 2 * maxi(p._subdiv - 3, 0)
	_k = Tuning.num("fine", "triangle_size_per_metre", 0.02)
	_max_dist = Tuning.num("fine", "max_distance_m", 2500.0)
	_col_r = Tuning.num("fine", "collision_radius_m", 40.0)
	_budget_ms = Tuning.integer("fine", "build_ms_per_frame", 6)
	# Finest level: triangles no smaller than smallest_triangle_m.
	_max_level = p.fine_max_level()
	_ground_mat = PhysicsMaterial.new()
	_ground_mat.friction = Tuning.num("world", "ground_friction", 0.9)
	_ground_mat.rough = true


func root_count() -> int:
	return (planet._faces.size() / 3) >> root_shift


## Builds every coarse chunk and all water. Coroutine (pauses between chunks).
func build_all() -> void:
	var n := root_count()
	for r in n:
		if Time.get_ticks_msec() - planet._last_yield > 40:
			await planet._pause(r, n)
		_build_root(r)
		_build_water(r)


## Ground or water changed on these macro faces (editing): rebuild them.
func refresh_faces(faces: PackedInt32Array) -> void:
	var vs := PackedInt32Array()
	for fi in faces:
		for k in 3:
			vs.append(planet._faces[fi * 3 + k])
	planet._invalidate_fine(vs)
	var roots := {}
	var tiles := {}
	for fi in faces_touched_by(faces):
		_sense_cache.erase(fi)
		_river_cache.erase(fi)
		roots[fi >> root_shift] = true
		tiles[fi >> TILE_SHIFT] = true
		planet.kept.drop(Vector3i(KeptPlaces.GROUND, fi, 0))
		for lv in range(1, _max_level + 1):
			planet.kept.drop(Vector3i(KeptPlaces.FACE, fi, lv))
	for r in roots:
		planet.kept.drop(Vector3i(KeptPlaces.ROOT, r, 0))
		_build_root(r)
		_build_water(r)
	for t in tiles:
		# The whole tile: its middle, which every kept face hangs from, moved too.
		for fi in range(t << TILE_SHIFT, (t + 1) << TILE_SHIFT):
			for lv in range(1, _max_level + 1):
				planet.kept.drop(Vector3i(KeptPlaces.FACE, fi, lv))
		_build_tile(t)
		if _col_tiles.has(t):
			_build_col_tile(t)


## An edit of these faces also bends the ground of their neighbours, two faces far
## (a corner's slope comes from the corners around it). All of them, with the edited ones.
func faces_touched_by(faces: PackedInt32Array) -> PackedInt32Array:
	var out := {}
	for fi in faces:
		out[fi] = true
	for ring in 2:
		for fi: int in out.keys():
			for k in 3:
				var v := planet._faces[fi * 3 + k]
				for j in range(planet._v_face_start[v], planet._v_face_start[v + 1]):
					out[planet._v_faces[j]] = true
	return PackedInt32Array(out.keys())


func _physics_process(_delta: float) -> void:
	if planet == null or planet.building or planet._faces.is_empty():
		return
	update_collision()


func _process(delta: float) -> void:
	if planet == null or planet.building or planet._faces.is_empty():
		return
	_timer -= delta
	if camera_jumped(_cam_last):
		_timer = 0.0
	if _timer <= 0.0:
		_timer = 0.15
		update_now()
	_work(_budget_ms)


## Did the camera go far since `last` (for how high it is)? Then look around right
## away instead of at the next turn, so a place you come back to is there at once.
func camera_jumped(last: Vector3) -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null or last == Vector3.INF:
		return false
	var cp := cam.global_position
	return cp.distance_to(last) > maxf(30.0, (cp.length() - planet.radius) * 0.3)


## Works out which macro faces should be fine and which need collision.
func update_now() -> void:
	var want := _cam_want
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var cp := cam.global_position if cam else Vector3.INF
	var alt := cp.length() - planet.radius if cam else INF
	# Only redo the camera part when it moved a bit (relative to its height).
	if cp == Vector3.INF or _cam_last == Vector3.INF or cp.distance_to(_cam_last) > maxf(1.5, alt * 0.04):
		_cam_last = cp
		want = {}
		if cam and _max_level > 0 and alt < _max_dist:
			for fi_d in _faces_near(cp, _max_dist):
				var fi: int = fi_d[0]
				var lv := _level_for(fi_d[1])
				# a little stickiness so pieces don't flicker at the borders
				var cur: int = _level.get(fi, 0)
				if cur > lv and _level_for(fi_d[1] * 0.87) >= cur:
					lv = cur
				if lv > 0:
					want[fi] = lv
		_cam_want = want
	# diff visuals
	for fi in _level.keys():
		if not want.has(fi):
			_set_level(fi, 0)
	for fi in want:
		if _level.get(fi, 0) != want[fi]:
			_set_level(fi, want[fi])
	update_collision()


var _phys_cache := {}   # watcher id -> [position, faces near it]


## Collision under agents and loose objects. Runs every physics step; a watcher
## is only looked at again when it moved a few metres (or was teleported).
func update_collision() -> void:
	var col := {}
	var seen := {}
	var moved := false
	for pt in _physics_points():
		var id: int = pt[0]
		var p: Vector3 = pt[1]
		seen[id] = true
		var c: Array = _phys_cache.get(id, [])
		if c.is_empty() or (c[0] as Vector3).distance_to(p) > _col_r * 0.25:
			var faces := PackedInt32Array()
			for fi_d in _faces_near(p, _col_r):
				faces.append(fi_d[0])
			c = [p, faces]
			_phys_cache[id] = c
			moved = true
	for id in _phys_cache.keys():
		if not seen.has(id):
			_phys_cache.erase(id)
			moved = true
	if not moved:
		return
	for id in _phys_cache:
		for fi in _phys_cache[id][1]:
			col[fi] = true
	var col_changed := {}
	for fi in _col.keys():
		if not col.has(fi):
			_col.erase(fi)
			col_changed[fi >> TILE_SHIFT] = true
	for fi in col:
		if not _col.has(fi):
			_col[fi] = true
			col_changed[fi >> TILE_SHIFT] = true
	# collision is needed right away (things would fall through otherwise)
	for t in col_changed:
		_build_col_tile(t)
	collision_faces = _col.size()


## Builds everything that is waiting, without a time limit (tests, pictures).
func finish_now() -> void:
	_cam_last = Vector3.INF
	update_now()
	_work(1000000)


func _set_level(fi: int, lv: int) -> void:
	var old: int = _level.get(fi, 0)
	if old > 0:
		planet.kept.touch(Vector3i(KeptPlaces.FACE, fi, old))   # left just now
	if (old > 0) != (lv > 0):
		var d := 1 if lv > 0 else -1
		for k in 3:
			var v := planet._faces[fi * 3 + k]
			var n: int = _ref_verts.get(v, 0) + d
			if n <= 0:
				_ref_verts.erase(v)
			else:
				_ref_verts[v] = n
			# roots touching this corner may need skirts now
			for j in range(planet._v_face_start[v], planet._v_face_start[v + 1]):
				_dirty_roots[planet._v_faces[j] >> root_shift] = true
	if lv > 0:
		_level[fi] = lv
	else:
		_level.erase(fi)
	_dirty_tiles[fi >> TILE_SHIFT] = true


func _work(budget_ms: int) -> void:
	var t0 := Time.get_ticks_msec()
	# tiles first (fine ground appears), then the roots they cut holes into
	while not _dirty_tiles.is_empty() and Time.get_ticks_msec() - t0 < budget_ms:
		var t: int = _dirty_tiles.keys()[0]
		_dirty_tiles.erase(t)
		_build_tile(t)
	while not _dirty_roots.is_empty() and Time.get_ticks_msec() - t0 < budget_ms:
		var r: int = _dirty_roots.keys()[0]
		_dirty_roots.erase(r)
		_build_root(r)
		_build_far_rivers(r)   # (sea and lakes don't change with the detail)
	fine_faces = _level.size()


func _level_for(dist: float) -> int:
	var tri := maxf(dist, 1.0) * _k   # wanted triangle size here
	var lv := int(floor(log(planet._macro_edge / tri) / log(2.0)))
	return clampi(lv, 0, _max_level)


## Things that need solid ground under them: [[instance id, position], ...].
func _physics_points() -> Array:
	var pts := []
	for n in get_tree().get_nodes_in_group("detail_watchers"):
		if n is Node3D:
			pts.append([n.get_instance_id(), n.global_position])
	for n in get_tree().get_nodes_in_group("ground_watchers"):
		if n is Node3D and is_instance_valid(n):
			pts.append([n.get_instance_id(), n.global_position])
	for o in SandboxPhysics.objects:
		if is_instance_valid(o) and not o.freeze:
			pts.append([o.get_instance_id(), o.global_position])
	return pts


## Macro faces whose centre is within r of p: [[face, distance], ...].
func _faces_near(p: Vector3, r: float) -> Array:
	var out := []
	var dir := p.normalized()
	var start := planet.macro_face_at(dir)
	var seen_v := {}
	var seen_f := {}
	var stack := PackedInt32Array()
	for k in 3:
		var v := planet._faces[start * 3 + k]
		seen_v[v] = true
		stack.append(v)
	var reach := r + planet._macro_edge * 1.2
	while not stack.is_empty():
		var v := stack[stack.size() - 1]
		stack.resize(stack.size() - 1)
		for j in range(planet._v_face_start[v], planet._v_face_start[v + 1]):
			var f := planet._v_faces[j]
			if seen_f.has(f):
				continue
			seen_f[f] = true
			var c := (planet._vpos(planet._faces[f * 3]) + planet._vpos(planet._faces[f * 3 + 1]) + planet._vpos(planet._faces[f * 3 + 2])) / 3.0
			var d := c.distance_to(p)
			if d < r + planet._macro_edge * 0.6:
				out.append([f, d])
		for j in range(planet._v_face_start[v] * 2, planet._v_face_start[v + 1] * 2):
			var nb := planet._v_adj[j]
			if seen_v.has(nb):
				continue
			seen_v[nb] = true
			if planet._vpos(nb).distance_to(p) < reach:
				stack.append(nb)
	return out


# ------------------------------------------------------------ coarse roots

func _build_root(r: int) -> void:
	if _roots.has(r) and is_instance_valid(_roots[r]):
		_roots[r].queue_free()
	_roots.erase(r)
	var f0 := r << root_shift
	var f1 := (r + 1) << root_shift
	var full := _root_ground(r)
	var verts: PackedVector3Array = full[0]
	var norms: PackedVector3Array = full[1]
	var cols: PackedColorArray = full[2]
	if not _level.is_empty():
		# Leave out the faces that are drawn finer.
		verts = PackedVector3Array()
		norms = PackedVector3Array()
		cols = PackedColorArray()
		var skirts := PackedInt32Array()   # face, edge, face, edge, ...
		var from := f0
		for fi in range(f0, f1 + 1):
			if fi < f1 and not _level.has(fi):
				for k in 3:
					if _ref_verts.has(planet._faces[fi * 3 + k]) and _ref_verts.has(planet._faces[fi * 3 + (k + 1) % 3]):
						skirts.append(fi)
						skirts.append(k)
				continue
			if fi > from:
				verts.append_array((full[0] as PackedVector3Array).slice((from - f0) * 3, (fi - f0) * 3))
				norms.append_array((full[1] as PackedVector3Array).slice((from - f0) * 3, (fi - f0) * 3))
				cols.append_array((full[2] as PackedColorArray).slice((from - f0) * 3, (fi - f0) * 3))
			from = fi + 1
		if verts.is_empty():
			return
		var depth := planet._macro_edge * 0.08 + 2.0 * Planet._height_k()
		for q in range(0, skirts.size(), 2):
			var fi := skirts[q]
			var ps := [planet._vpos(planet._faces[fi * 3]), planet._vpos(planet._faces[fi * 3 + 1]), planet._vpos(planet._faces[fi * 3 + 2])]
			var k := skirts[q + 1]
			_add_skirt(verts, norms, cols, ps[k], ps[(k + 1) % 3], (ps[0] + ps[1] + ps[2]) / 3.0, depth,
					planet._face_color(fi, ps[0], ps[1], ps[2], planet._snow_line))
	var mi := MeshInstance3D.new()
	mi.name = "Root_%d" % r
	mi.mesh = Planet._arrays_mesh(verts, norms, cols)
	mi.material_override = material
	add_child(mi)
	_roots[r] = mi


## The coarse ground of a whole root chunk: [corners, normals, colours].
func _root_ground(r: int) -> Array:
	var key := Vector3i(KeptPlaces.ROOT, r, 0)
	var known: Variant = planet.kept.peek(key)
	if known != null:
		return known
	var f0 := r << root_shift
	var f1 := (r + 1) << root_shift
	var snow_h := planet._snow_line
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var size := (f1 - f0) * 3
	verts.resize(size); norms.resize(size); cols.resize(size)
	var o := 0
	for fi in range(f0, f1):
		var ia := planet._faces[fi * 3]
		var ib := planet._faces[fi * 3 + 1]
		var ic := planet._faces[fi * 3 + 2]
		var a := planet._vpos(ia)
		var b := planet._vpos(ib)
		var c := planet._vpos(ic)
		Planet._put_tri(verts, norms, cols, o, a, b, c, Color.WHITE)
		# Colours blend smoothly between biomes across the coarse triangles,
		# the same way the fine ground does, so far land isn't a patchwork.
		for q in 3:
			var vp := verts[o + q]
			var w := Vector3(1, 0, 0) if vp == a else (Vector3(0, 1, 0) if vp == b else Vector3(0, 0, 1))
			# smooth shading far away (the near ground keeps its low-poly facets),
			# and slope darkening from the same smooth normal
			var vn: Vector3 = planet._vnorm[ia if w.x > 0.5 else (ib if w.y > 0.5 else ic)]
			norms[o + q] = vn
			cols[o + q] = _corner_color(fi, w, vp, 1.0 - absf(vn.dot(vp.normalized())), snow_h)
		o += 3
	var out := [verts, norms, cols]
	if not _level.is_empty():   # only near the camera is it needed again and again
		planet.kept.keep(key, out, KeptPlaces.bytes_of_arrays(out))
	return out


func _corner_color(fi: int, w: Vector3, p: Vector3, steep: float, snow_h: float) -> Color:
	# (no river bed colour: smeared over 100 m triangles it made rivers look fat)
	var col := planet.fine_color(fi, w, false)
	if p.length() - Planet.radius > snow_h and planet.fine_rock(fi, w) > 0.45:
		col = Planet.SNOW_COLOR
	col = col.darkened(clampf(steep * 0.7, 0.0, 0.4))
	col.a = 1.0
	return col


## A strip hanging down from edge p-q, facing away from `inside`.
static func _add_skirt(verts: PackedVector3Array, norms: PackedVector3Array, cols: PackedColorArray,
		p: Vector3, q: Vector3, inside: Vector3, depth: float, col: Color) -> void:
	var pd := p - p.normalized() * depth
	var qd := q - q.normalized() * depth
	var n := (q - p).cross(pd - p).normalized()
	var mid := (p + q) * 0.5
	if n.dot(mid - inside) < 0.0:
		n = -n
		var t := p; p = q; q = t
		t = pd; pd = qd; qd = t
	var c := col.darkened(0.3)
	# Godot front faces are clockwise as seen along -n
	for tri in [[p, pd, q], [q, pd, qd]]:
		verts.append(tri[0]); verts.append(tri[1]); verts.append(tri[2])
		for _i in 3:
			norms.append(n)
			cols.append(c)


func _build_far_rivers(r: int) -> void:
	if _far_rivers.has(r) and is_instance_valid(_far_rivers[r]):
		_far_rivers[r].queue_free()
	_far_rivers.erase(r)
	var fr := planet._far_river_mesh(r << root_shift, (r + 1) << root_shift, _level)
	if fr != null:
		var rmi := MeshInstance3D.new()
		rmi.name = "Rivers_%d" % r
		rmi.mesh = fr
		rmi.material_override = water_material
		rmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(rmi)
		_far_rivers[r] = rmi


func _build_water(r: int) -> void:
	_build_far_rivers(r)
	if _water.has(r) and is_instance_valid(_water[r]):
		_water[r].queue_free()
	_water.erase(r)
	var w := planet._water_mesh(r << root_shift, (r + 1) << root_shift, _level)
	if w == null:
		return
	var mi := MeshInstance3D.new()
	mi.name = "Water_%d" % r
	mi.mesh = w
	mi.material_override = water_material
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	_water[r] = mi


# ------------------------------------------------------------ fine tiles

## Fine triangles of one macro face at `lv`: [verts (planet space), colours per triangle].
func fine_face(fi: int, lv: int) -> Array:
	var ia := planet._faces[fi * 3]
	var ib := planet._faces[fi * 3 + 1]
	var ic := planet._faces[fi * 3 + 2]
	var A := planet._verts[ia]
	var B := planet._verts[ib]
	var C := planet._verts[ic]
	var n := 1 << lv
	var R := Planet.radius
	# grid points (i along a->b, j along a->c), row by row
	var pts := PackedVector3Array()
	var ws := PackedVector3Array()
	var row_start := PackedInt32Array()
	for j in n + 1:
		row_start.append(pts.size())
		for i in n + 1 - j:
			var w := Vector3(float(n - i - j) / n, float(i) / n, float(j) / n)
			var d := (A * w.x + B * w.y + C * w.z).normalized()
			pts.append(d * (R + planet.fine_height(fi, w, d)))
			ws.append(w)
	var tris := PackedVector3Array()
	var tw := PackedVector3Array()   # barycentric centre of each triangle
	for j in n:
		for i in n - j:
			var p00 := row_start[j] + i
			var p10 := p00 + 1
			var p01 := row_start[j + 1] + i
			tris.append(pts[p00]); tris.append(pts[p10]); tris.append(pts[p01])
			tw.append((ws[p00] + ws[p10] + ws[p01]) / 3.0)
			if i + j + 2 <= n:
				var p11 := p01 + 1
				tris.append(pts[p10]); tris.append(pts[p11]); tris.append(pts[p01])
				tw.append((ws[p10] + ws[p11] + ws[p01]) / 3.0)
	return [tris, tw]


## The finest ground of a face, for feet and eyes: fine_face(), kept. (Don't change it.)
func finest_ground(fi: int) -> Array:
	var key := Vector3i(KeptPlaces.GROUND, fi, 0)
	var known: Variant = planet.kept.peek(key)
	if known != null:
		return known
	var ff := fine_face(fi, _max_level)
	planet.kept.keep(key, ff, KeptPlaces.bytes_of_arrays(ff))
	return ff


var _river_cache := {}   # macro face -> river water Mesh (or null) for eyes far from the camera
var _sense_cache := {}   # macro face -> {"tm", "col", "box"} for eyes (agent senses)


## The finest ground of one macro face as a ray-testable mesh, with a colour per
## triangle. Agents look at this, so what they see is what they stand on.
func sense_face(fi: int) -> Dictionary:
	if _sense_cache.has(fi):
		return _sense_cache[fi]
	if _sense_cache.size() > 600:
		_sense_cache.clear()
	var ff := finest_ground(fi)
	var tris: PackedVector3Array = ff[0]
	var tw: PackedVector3Array = ff[1]
	var cols := PackedColorArray()
	cols.resize(tw.size())
	var box := AABB(tris[0], Vector3.ZERO)
	for k in tw.size():
		cols[k] = _fine_color(fi, tw[k], tris[k * 3], tris[k * 3 + 1], tris[k * 3 + 2], k)
		box = box.expand(tris[k * 3]).expand(tris[k * 3 + 1]).expand(tris[k * 3 + 2])
	var tm := TriangleMesh.new()
	tm.create_from_faces(tris)
	var e := {"tm": tm, "col": cols, "box": box}
	_sense_cache[fi] = e
	return e


## Water surfaces (one mesh per root, plus the river water of fine tiles), for eyes.
func water_meshes() -> Array:
	var out := []
	for r in _water:
		if is_instance_valid(_water[r]):
			out.append(_water[r].mesh)
	for t in _tiles:
		if is_instance_valid(_tiles[t]):
			for c in _tiles[t].get_children():
				if c is MeshInstance3D:
					out.append(c.mesh)   # already in planet space
	return out




func _fine_color(fi: int, w: Vector3, a: Vector3, b: Vector3, c: Vector3, k: int) -> Color:
	var col := planet.fine_color(fi, w)
	var cen := (a + b + c) / 3.0
	var up := cen.normalized()
	var steep := 1.0 - absf((b - a).cross(c - a).normalized().dot(up))
	var h := cen.length() - Planet.radius
	if h > planet._snow_line and planet.fine_rock(fi, w) > 0.45:
		col = Planet.SNOW_COLOR
	col = col.darkened(clampf(steep * 0.7, 0.0, 0.4))
	col *= 0.95 + 0.1 * fposmod(sin(float(fi * 131 + k) * 12.9898) * 43758.5453, 1.0)
	col.a = 1.0
	return col


func _build_tile(t: int) -> void:
	if _tiles.has(t) and is_instance_valid(_tiles[t]):
		_tiles[t].queue_free()
	_tiles.erase(t)
	var f0 := t << TILE_SHIFT
	var f1 := (t + 1) << TILE_SHIFT
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	# River water stays in planet space: the water shader reads the height above the
	# sea from the vertex (rain makes rivers rise).
	var wv := PackedVector3Array()
	var wn := PackedVector3Array()
	var wc := PackedColorArray()
	var wu := PackedVector2Array()   # x = how little this corner rises with the rain
	var centre := _tile_centre(t)
	for fi in range(f0, f1):
		if not _level.has(fi):
			continue
		var fp := _face_picture(fi, _level[fi], centre)
		verts.append_array(fp[0])
		norms.append_array(fp[1])
		cols.append_array(fp[2])
		wv.append_array(fp[3])
		wn.append_array(fp[4])
		wc.append_array(fp[5])
		wu.append_array(fp[6])
	if verts.is_empty():
		return
	var mi := MeshInstance3D.new()
	mi.name = "Fine_%d" % t
	mi.mesh = Planet._arrays_mesh(verts, norms, cols)
	mi.material_override = material
	mi.position = centre
	add_child(mi)
	_tiles[t] = mi
	# Rivers: water that runs downhill in the channel, near the camera.
	if not wv.is_empty():
		var wmi := MeshInstance3D.new()
		wmi.top_level = true
		wmi.name = "River"
		wmi.mesh = Planet._arrays_mesh(wv, wn, wc, wu)
		wmi.material_override = water_material
		wmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.add_child(wmi)


## Where the picture of a tile hangs: the middle of its macro corners.
func _tile_centre(t: int) -> Vector3:
	var sum := Vector3.ZERO
	var n := 3 << TILE_SHIFT
	for k in n:
		sum += planet._vpos(planet._faces[t * n + k])
	return sum / n


## What is drawn for one fine face at `lv`, with its skirts, around `centre` (of its tile):
## [corners, normals, colours, then its river water: corners, normals, colours, rise,
## and the highest flood that water was made for]. Kept, so coming back is quick.
func _face_picture(fi: int, lv: int, centre: Vector3) -> Array:
	var key := Vector3i(KeptPlaces.FACE, fi, lv)
	var known: Variant = planet.kept.peek(key)
	var river := planet.is_river_face(fi)
	if known != null and (not river or known[7] == Weather.highest_rise()):
		return known
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var ff := fine_face(fi, lv)
	var tris: PackedVector3Array = ff[0]
	var tw: PackedVector3Array = ff[1]
	verts.resize(tris.size()); norms.resize(tris.size()); cols.resize(tris.size())
	for k in tw.size():
		var a := tris[k * 3]
		var b := tris[k * 3 + 1]
		var c := tris[k * 3 + 2]
		Planet._put_tri(verts, norms, cols, k * 3, a, b, c, _fine_color(fi, tw[k], a, b, c, k))
	# skirts on the three macro edges
	var mid := planet._vpos(planet._faces[fi * 3]) + planet._vpos(planet._faces[fi * 3 + 1]) + planet._vpos(planet._faces[fi * 3 + 2])
	mid /= 3.0
	var depth := planet._macro_edge * 0.08 + 2.0 * Planet._height_k()
	for e in _edge_points(tris, 1 << lv):
		for k in e.size() - 1:
			_add_skirt(verts, norms, cols, e[k], e[k + 1], mid, depth, cols[0])
	for v in verts.size():
		verts[v] -= centre
	var wv := PackedVector3Array()
	var wn := PackedVector3Array()
	var wc := PackedColorArray()
	var wu := PackedVector2Array()
	if river:
		_river_water(fi, tris, wv, wn, wc, wu)
	var out := [verts, norms, cols, wv, wn, wc, wu, Weather.highest_rise()]
	planet.kept.keep(key, out, KeptPlaces.bytes_of_arrays(out))
	return out


## River water over the fine triangles `tris` of river face fi (planet space): it
## runs downhill in the channel, and waits under the banks for a flood.
func _river_water(fi: int, tris: PackedVector3Array, wv: PackedVector3Array, wn: PackedVector3Array,
		wc: PackedColorArray, wu: PackedVector2Array) -> void:
	var most := Weather.highest_rise()
	for k in tris.size() / 3:
		var q := [tris[k * 3], tris[k * 3 + 1], tris[k * 3 + 2]]
		var under := false
		var lifted := []
		var shares := []
		for p: Vector3 in q:
			var d := p.normalized()
			var near := planet.river_near(fi, d)
			var wl := maxf(near.y + planet._riv_water, 0.0)
			var share := planet.flood_share(near.x) if wl > 0.0 else 1.0   # (the mouth moves with the tide)
			# Also ground that only a flood covers: its water waits below the surface.
			if p.length() < Planet.radius + wl + most * share:
				under = true
			lifted.append(d * (Planet.radius + wl))
			shares.append(1.0 - share)
		if under:
			var o := wv.size()
			wv.resize(o + 3); wn.resize(o + 3); wc.resize(o + 3)
			Planet._put_tri(wv, wn, wc, o, lifted[0], lifted[1], lifted[2], Planet.FRESH_COLOR)
			for j in 3:   # (_put_tri may have swapped corners)
				wu.append(Vector2(shares[lifted.find(wv[o + j])], 0.0))


## River water of one face at the finest level, for eyes of agents far from the
## camera (where no fine tile is built). Planet space; null if the face is dry.
func sense_river(fi: int) -> Mesh:
	if _river_cache.has(fi):
		return _river_cache[fi]
	if _river_cache.size() > 300:
		_river_cache.clear()
	var wv := PackedVector3Array()
	var wn := PackedVector3Array()
	var wc := PackedColorArray()
	var wu := PackedVector2Array()
	if planet.is_river_face(fi) and planet._face_wlevel[fi] != Planet.NO_WATER:
		_river_water(fi, (sense_face(fi)["tm"] as TriangleMesh).get_faces(), wv, wn, wc, wu)
	var m: Mesh = null if wv.is_empty() else Planet._arrays_mesh(wv, wn, wc, wu)
	_river_cache[fi] = m
	return m


## Points along the three outer edges of a fine face, from its triangle list.
## (Recomputed from the grid layout of fine_face: row 0 is edge a->b, the
## first point of each row is edge a->c, the last point of each row is b->c.)
func _edge_points(tris: PackedVector3Array, n: int) -> Array:
	var ab := []
	var ac := []
	var bc := []
	# Walk the triangle list in the order fine_face wrote it.
	var k := 0
	for j in n:
		for i in n - j:
			var p00 := tris[k * 3]
			var p10 := tris[k * 3 + 1]
			var p01 := tris[k * 3 + 2]
			if j == 0:
				if i == 0: ab.append(p00)
				ab.append(p10)
			if i == 0:
				if j == 0: ac.append(p00)
				ac.append(p01)
			if i == n - j - 1:
				if j == 0: bc.append(p10)
				bc.append(p01)
			k += 1
			if i + j + 2 <= n:
				k += 1
	return [ab, ac, bc]


# ------------------------------------------------------------ collision

func _build_col_tile(t: int) -> void:
	if _col_tiles.has(t) and is_instance_valid(_col_tiles[t]):
		_col_tiles[t].queue_free()
	_col_tiles.erase(t)
	var f0 := t << TILE_SHIFT
	var f1 := (t + 1) << TILE_SHIFT
	var faces := PackedVector3Array()
	for fi in range(f0, f1):
		if not _col.has(fi):
			continue
		var tris: PackedVector3Array = finest_ground(fi)[0]
		faces.append_array(tris)
	if faces.is_empty():
		return
	var centre := Vector3.ZERO
	for v in faces.size():
		centre += faces[v]
	centre /= faces.size()
	for v in faces.size():
		faces[v] -= centre
	var body := StaticBody3D.new()
	body.name = "Ground_%d" % t
	body.collision_layer = Planet.TERRAIN_LAYER
	body.collision_mask = 0
	body.physics_material_override = _ground_mat
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(faces)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	body.position = centre
	add_child(body)
	_col_tiles[t] = body
