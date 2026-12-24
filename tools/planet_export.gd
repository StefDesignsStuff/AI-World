class_name PlanetExport
extends RefCounted
## Turns the whole planet into ONE small 3D model (.glb) you can open on a phone
## (tools/planet_viewer), in Blender, or in any other 3D viewer.
##
## The size of the file does not depend on the size of the planet: the ground is
## always cut down to at most GROUND_LEVEL, and only MAX_PROPS trees/rocks are kept.
## Everything is scaled so that sea level = 1.
##
## Everything it needs from the planet is read in this file, through the planet's
## saved-world data, so if the terrain changes shape this is the only file to fix.

const GROUND_LEVEL := 7          # 7 = 328k triangles before the deep sea floor is dropped
const OCEAN_LEVEL := 5
const MAX_PROPS := 120000
const SEE_THROUGH_DEPTH_M := 1.0 # deeper sea floor is hidden by the water, so it is left out
const MIN_RELIEF := 0.05         # on huge planets mountains are stretched to at least 5% of the radius
const MAX_PROP_SCALE := 10.0

# glTF numbers
const BYTE := 5120
const SHORT := 5122
const USHORT := 5123
const UINT := 5125
const FLOAT := 5126

var _bin := PackedByteArray()
var _gltf := {}


## Writes the planet to `path`. Works for a generated, loaded or hand-edited planet.
static func save_glb(planet: Planet, path: String) -> Error:
	return PlanetExport.new()._save(planet, path)


func _save(p: Planet, path: String) -> Error:
	_gltf = {
		"asset": {"version": "2.0", "generator": "AI World planet export"},
		"extensionsUsed": ["KHR_mesh_quantization", "EXT_mesh_gpu_instancing"],
		"extensionsRequired": ["KHR_mesh_quantization"],
		"scene": 0, "scenes": [{"nodes": []}], "nodes": [], "meshes": [],
		"materials": [], "accessors": [], "bufferViews": [],
	}
	var level := mini(GROUND_LEVEL, p._subdiv)
	var shift := 2 * (p._subdiv - level)  # fine face >> shift = exported face
	# The planet's vertices are made level by level, so a coarser sphere uses the
	# first vertices of the finer one, and its faces are the parents of the finer faces.
	var faces: PackedInt32Array = Planet.icosphere(level)[1]
	var top := 0.0
	for h in p._vert_elev:
		top = maxf(top, h)
	var stretch := maxf(1.0, MIN_RELIEF * Planet.radius / maxf(top, 1.0))
	var pos := _positions(p, faces, stretch)

	_add_ground_and_lakes(p, faces, pos, shift, stretch)
	_add_ocean()
	var kept := _add_props(p, faces, pos, shift)
	_gltf.scenes[0].extras = _facts(p, top, stretch, kept)
	return _write(path)


func _positions(p: Planet, faces: PackedInt32Array, stretch: float) -> PackedVector3Array:
	var count := 0
	for i in faces:
		count = maxi(count, i + 1)
	var pos := PackedVector3Array()
	pos.resize(count)
	for i in count:
		pos[i] = p._verts[i] * (1.0 + p._vert_elev[i] * stretch / Planet.radius)
	return pos


# ---------------------------------------------------------------- ground and water

func _add_ground_and_lakes(p: Planet, faces: PackedInt32Array, pos: PackedVector3Array, shift: int, stretch: float) -> void:
	var snow_h := Tuning.num("terrain", "lowland_height_m", 14.0) + Tuning.num("terrain", "mountain_height_m", 120.0) * 0.55
	var kids := 1 << shift
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var lakes := PackedVector3Array()
	for f in faces.size() / 3:
		var ids := [faces[f * 3], faces[f * 3 + 1], faces[f * 3 + 2]]
		var fresh := 0
		var wet := 0
		var level_sum := 0.0
		for k in range(f << shift, (f + 1) << shift):
			if p._face_wlevel[k] != Planet.NO_WATER:
				wet += 1
				if p._face_wkind[k] == 2 or p._face_wlevel[k] != 0.0:
					fresh += 1
					level_sum += p._face_wlevel[k]
		if fresh > 0:
			# A hair above the sea, so lagoons at sea level don't flicker through it.
			var r := 1.0 + level_sum / fresh * stretch / Planet.radius + 0.0001
			_append_tri(lakes, p._verts[ids[0]] * r, p._verts[ids[1]] * r, p._verts[ids[2]] * r)
		elif wet == kids and maxf(p._vert_elev[ids[0]], maxf(p._vert_elev[ids[1]], p._vert_elev[ids[2]])) < -SEE_THROUGH_DEPTH_M:
			continue
		var c := Color(0, 0, 0)
		for k in range(f << shift, (f + 1) << shift):
			c += p._face_color(k, p._vpos(p._faces[k * 3]), p._vpos(p._faces[k * 3 + 1]), p._vpos(p._faces[k * 3 + 2]), snow_h)
		c = (c / kids).srgb_to_linear()
		_append_tri(verts, pos[ids[0]], pos[ids[1]], pos[ids[2]])
		for _i in 3:
			cols.append(c)
	_add_node("Ground", _add_mesh("Ground", _position_accessor(verts), _color_accessor(cols), -1, _add_material("Ground", Color.WHITE)))
	if not lakes.is_empty():
		_add_node("Lakes", _add_mesh("Lakes", _position_accessor(lakes), -1, -1, _add_material("Lakes", Planet.FRESH_COLOR)))


func _add_ocean() -> void:
	var ball := Planet.icosphere(OCEAN_LEVEL)
	var tris: PackedInt32Array = ball[1]
	var idx := PackedByteArray()
	idx.resize(tris.size() * 4)
	for i in tris.size():
		idx.encode_u32(i * 4, tris[i])
	var normals: PackedVector3Array = ball[0]
	var index := _add_accessor(idx, UINT, "SCALAR", tris.size())
	var normal := _add_accessor(normals.to_byte_array(), FLOAT, "VEC3", normals.size())
	var mesh := _add_mesh("Ocean", _position_accessor(normals), -1, index, _add_material("Ocean", Planet.OCEAN_COLOR))
	_gltf.meshes[mesh].primitives[0].attributes["NORMAL"] = normal
	_add_node("Ocean", mesh)


## glTF front faces are counter-clockwise seen from outside.
static func _append_tri(out: PackedVector3Array, a: Vector3, b: Vector3, c: Vector3) -> void:
	out.append(a)
	if (b - a).cross(c - a).dot(a + b + c) < 0.0:
		out.append(c)
		out.append(b)
	else:
		out.append(b)
		out.append(c)


# ---------------------------------------------------------------- trees, rocks...

## One instanced node per prop type per region (80 regions), in random order, so a
## viewer can draw only the first part of a far-away region. Returns how many were kept.
func _add_props(p: Planet, faces: PackedInt32Array, pos: PackedVector3Array, shift: int) -> int:
	var order := PackedInt32Array()
	for i in p._prop_type.size():
		if p._face_wlevel[p._prop_face[i]] == Planet.NO_WATER:  # corals and kelp can't be seen through the water
			order.append(i)
	var total := order.size()
	if total == 0:
		return 0
	var rng := RandomNumberGenerator.new()
	rng.seed = p.seed_used
	for i in range(total - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t := order[i]; order[i] = order[j]; order[j] = t
	order.resize(mini(total, MAX_PROPS))
	# Fewer trees than the real planet has: make each one bigger to keep the forests full.
	var grow := minf(sqrt(float(total) / order.size()), MAX_PROP_SCALE)

	var groups := {}
	var region_shift := 2 * (p._subdiv - 1)
	for i in order:
		var key := Vector2i(p._prop_type[i], p._prop_face[i] >> region_shift)
		if not groups.has(key):
			groups[key] = PackedInt32Array()
		groups[key].append(i)

	var tree_scale := Tuning.num("props", "tree_scale", 1.0)
	var mat := _add_material("Props", Color.WHITE)
	_gltf.materials[mat]["doubleSided"] = true
	var mesh_of := {}
	for key: Vector2i in groups:
		var pname: String = Planet.PROP_TYPES[key.x]
		if not mesh_of.has(pname):
			mesh_of[pname] = _add_prop_mesh(pname, p._meshes.get(pname + "_far", p._meshes[pname]), mat)
		var list: PackedInt32Array = groups[key]
		var n := list.size()
		var where := PackedVector3Array()
		var size := PackedVector3Array()
		var turn := PackedByteArray(); turn.resize(n * 4)
		var tint := PackedByteArray(); tint.resize(n * 6)
		for k in n:
			var i := list[k]
			var xf := p._prop_transform(i, tree_scale)
			# Stand on the exported ground, which is coarser than the real one.
			var dir := xf.origin.normalized()
			var f := p._prop_face[i] >> shift
			var a := pos[faces[f * 3]]
			var normal := (pos[faces[f * 3 + 1]] - a).cross(pos[faces[f * 3 + 2]] - a)
			where.append(dir * (normal.dot(a) / normal.dot(dir)))
			size.append(xf.basis.get_scale() * grow / Planet.radius)
			var q := xf.basis.get_rotation_quaternion()
			var parts := [q.x, q.y, q.z, q.w]
			for c in 4:
				turn.encode_s8(k * 4 + c, roundi(parts[c] * 127.0))
			var col := Color(p._prop_data[i * 8 + 5], p._prop_data[i * 8 + 6], p._prop_data[i * 8 + 7]).srgb_to_linear()
			for c in 3:
				tint.encode_u16(k * 6 + c * 2, clampi(roundi(col[c] * 65535.0), 0, 65535))
		var node := _add_node("%s_%d" % [pname, key.y], mesh_of[pname])
		_gltf.nodes[node]["extensions"] = {"EXT_mesh_gpu_instancing": {"attributes": {
			"TRANSLATION": _add_accessor(where.to_byte_array(), FLOAT, "VEC3", n),
			"SCALE": _add_accessor(size.to_byte_array(), FLOAT, "VEC3", n),
			"ROTATION": _add_accessor(turn, BYTE, "VEC4", n, true),
			"_COLOR_0": _add_accessor(tint, USHORT, "VEC3", n, true),
		}}}
	return order.size()


func _add_prop_mesh(pname: String, mesh: Mesh, plain: int) -> int:
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	for s in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(s)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var c := PackedColorArray()
		if arr[Mesh.ARRAY_COLOR] != null:
			c = arr[Mesh.ARRAY_COLOR]
		# Blender models bring their own material colour instead of vertex colours.
		var own := Color.WHITE
		var m := mesh.surface_get_material(s) as BaseMaterial3D
		if m:
			own = m.albedo_color
		var index := PackedInt32Array()
		if arr[Mesh.ARRAY_INDEX] != null:
			index = arr[Mesh.ARRAY_INDEX]
		if index.is_empty():
			index = PackedInt32Array(range(v.size()))
		for i in range(0, index.size(), 3):
			for k in [0, 2, 1]:  # Godot winds clockwise, glTF counter-clockwise
				var at: int = index[i + k]
				verts.append(v[at])
				cols.append((own * (c[at] if c.size() > 0 else Color.WHITE)).srgb_to_linear())
	var low := verts[0]
	var high := verts[0]
	for v in verts:
		low = low.min(v)
		high = high.max(v)
	var position := _add_accessor(verts.to_byte_array(), FLOAT, "VEC3", verts.size())
	_gltf.accessors[position]["min"] = _list(low)
	_gltf.accessors[position]["max"] = _list(high)
	return _add_mesh(pname, position, _color_accessor(cols), -1, plain)


# ---------------------------------------------------------------- facts for the viewer

func _facts(p: Planet, top: float, stretch: float, kept: int) -> Dictionary:
	var shares := {}
	for b in Planet.BIOME_NAMES.size():
		if b < p.biome_share.size() and p.biome_share[b] > 0.0:
			shares[Planet.BIOME_NAMES[b]] = snappedf(p.biome_share[b], 0.0001)
	return {
		"seed": p.seed_used, "saved_world": p.from_file and not p.dirty,
		"exported": Time.get_date_string_from_system(),
		"radius_m": Planet.radius, "highest_m": snappedf(top, 0.1),
		"height_stretch": stretch, "props_kept": kept,
		"surface_shares": shares, "places": _places(p),
	}


## The highest peak, and the spot where each kind of land is most itself.
func _places(p: Planet) -> Array:
	var peak := 0
	for i in p._vert_elev.size():
		if p._vert_elev[i] > p._vert_elev[peak]:
			peak = i
	var out := [{"name": "Highest peak", "dir": _list(p._verts[peak])}]
	var shift := 2 * maxi(p._subdiv - 2, 0)  # 320 areas
	var best := {}  # biome -> [face count, direction]
	for area in p._face_biome.size() >> shift:
		var count := {}
		var sum := {}
		for f in range(area << shift, (area + 1) << shift):
			var b := int(p._face_biome[f])
			count[b] = count.get(b, 0) + 1
			sum[b] = sum.get(b, Vector3.ZERO) + p._verts[p._faces[f * 3]]
		for b in count:
			if b > Planet.Biome.FRESH_WATER and count[b] > best.get(b, [0])[0]:
				best[b] = [count[b], sum[b].normalized()]
	for b in Planet.BIOME_NAMES.size():
		if best.has(b):
			out.append({"name": Planet.BIOME_NAMES[b], "dir": _list(best[b][1])})
	return out


# ---------------------------------------------------------------- .glb writing

static func _list(v: Vector3) -> Array:
	return [v.x, v.y, v.z]


## Positions as 16-bit numbers from -1 to 1. The nodes scale them back up (see _add_node).
const POSITION_RANGE := 1.5

func _position_accessor(verts: PackedVector3Array) -> int:
	var bytes := PackedByteArray()
	bytes.resize(verts.size() * 8)
	var low := [32767, 32767, 32767]
	var high := [-32767, -32767, -32767]
	for i in verts.size():
		for c in 3:
			var n := clampi(roundi(verts[i][c] / POSITION_RANGE * 32767.0), -32767, 32767)
			bytes.encode_s16(i * 8 + c * 2, n)
			low[c] = mini(low[c], n)
			high[c] = maxi(high[c], n)
	var id := _add_accessor(bytes, SHORT, "VEC3", verts.size(), true, 8)
	_gltf.accessors[id]["min"] = low
	_gltf.accessors[id]["max"] = high
	return id


## glTF colours are linear, which needs 16 bits to keep dark greens smooth.
func _color_accessor(cols: PackedColorArray) -> int:
	var bytes := PackedByteArray()
	bytes.resize(cols.size() * 8)
	for i in cols.size():
		for c in 3:
			bytes.encode_u16(i * 8 + c * 2, clampi(roundi(cols[i][c] * 65535.0), 0, 65535))
	return _add_accessor(bytes, USHORT, "VEC3", cols.size(), true, 8)


func _add_accessor(bytes: PackedByteArray, type: int, shape: String, count: int, normalized := false, stride := 0) -> int:
	while _bin.size() % 4 != 0:
		_bin.append(0)
	var view := {"buffer": 0, "byteOffset": _bin.size(), "byteLength": bytes.size()}
	if stride > 0:
		view["byteStride"] = stride
	_bin.append_array(bytes)
	_gltf.bufferViews.append(view)
	var acc := {"bufferView": _gltf.bufferViews.size() - 1, "componentType": type, "count": count, "type": shape}
	if normalized:
		acc["normalized"] = true
	_gltf.accessors.append(acc)
	return _gltf.accessors.size() - 1


func _add_material(mname: String, srgb: Color) -> int:
	var c := srgb.srgb_to_linear()
	var m := {"name": mname, "pbrMetallicRoughness": {
		"baseColorFactor": [c.r, c.g, c.b, srgb.a], "metallicFactor": 0.0,
		"roughnessFactor": 0.35 if srgb.a < 1.0 else 0.95}}
	if srgb.a < 1.0:
		m["alphaMode"] = "BLEND"
	_gltf.materials.append(m)
	return _gltf.materials.size() - 1


func _add_mesh(mname: String, position: int, color: int, index: int, material: int) -> int:
	var prim := {"attributes": {"POSITION": position}, "material": material}
	if color >= 0:
		prim.attributes["COLOR_0"] = color
	if index >= 0:
		prim["indices"] = index
	_gltf.meshes.append({"name": mname, "primitives": [prim]})
	return _gltf.meshes.size() - 1


func _add_node(nname: String, mesh: int) -> int:
	var node := {"name": nname, "mesh": mesh}
	var position: int = _gltf.meshes[mesh].primitives[0].attributes.POSITION
	if _gltf.accessors[position].componentType == SHORT:
		node["scale"] = [POSITION_RANGE, POSITION_RANGE, POSITION_RANGE]
	_gltf.nodes.append(node)
	_gltf.scenes[0].nodes.append(_gltf.nodes.size() - 1)
	return _gltf.nodes.size() - 1


func _write(path: String) -> Error:
	while _bin.size() % 4 != 0:
		_bin.append(0)
	_gltf["buffers"] = [{"byteLength": _bin.size()}]
	var json := JSON.stringify(_gltf, "", true, true).to_utf8_buffer()
	while json.size() % 4 != 0:
		json.append(0x20)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	for n in [0x46546C67, 2, 12 + 8 + json.size() + 8 + _bin.size(), json.size(), 0x4E4F534A]:
		f.store_32(n)
	f.store_buffer(json)
	f.store_32(_bin.size())
	f.store_32(0x004E4942)
	f.store_buffer(_bin)
	var err := f.get_error()
	f.close()
	return err
