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
const OCEAN_LEVEL := 6
const RIVER_SHARE := 0.2         # rivers are drawn this far into the ground triangles beside them, or nobody would see them
const MAX_PROPS := 160000
const SMALL_PROP_M := 2.5        # over the limit, props lower than this (ferns, bushes, moss) are thinned first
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
var _grow := 1.0                 # how much bigger than life the plants are drawn
var _fine := PackedByteArray()   # 1 = this exported face is split into the planet's own finer faces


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

	_split_river_faces(p, faces, pos, shift, stretch)
	_add_ground_and_lakes(p, faces, pos, shift, stretch)
	_add_ocean(p)
	# The real planet grows its props only near the camera: take a fair sample.
	var every := maxi(1, int(p.estimate_prop_total() / (3.0 * MAX_PROPS)))
	_sample_props(p, every)
	var kept := _add_props(p, faces, pos, shift, every)
	p._clear_props_data()
	_gltf.scenes[0].extras = _facts(p, top, stretch, kept)
	return _write(path)


## Where every exported corner is, sea level = 1.
func _positions(p: Planet, faces: PackedInt32Array, stretch: float) -> PackedVector3Array:
	var count := 0
	for i in faces:
		count = maxi(count, i + 1)
	var pos := PackedVector3Array()
	pos.resize(count)
	for i in count:
		pos[i] = p._verts[i] * (1.0 + p._vert_elev[i] * stretch / Planet.radius)
	return pos


## Rivers and shores are narrower than an exported face, which would turn them into
## puddles. So faces that are partly fresh water keep the planet's own detail.
## Only when the planet is one step finer than the export; adds the extra corners to pos.
func _split_river_faces(p: Planet, faces: PackedInt32Array, pos: PackedVector3Array, shift: int, stretch: float) -> void:
	_fine.resize(faces.size() / 3)
	if shift != 2:
		return
	for f in _fine.size():
		var level := p._face_wlevel[f * 4]
		var fresh := false
		var mixed := false
		for k in range(f * 4, f * 4 + 4):
			fresh = fresh or p._face_wkind[k] == 2
			mixed = mixed or p._face_wlevel[k] != level or p.is_river_face(k)
		_fine[f] = 1 if fresh and mixed else 0
	pos.resize(p._verts.size())
	for i in range(p._vert_elev.size()):
		pos[i] = p._verts[i] * (1.0 + p._vert_elev[i] * stretch / Planet.radius)
	# Next to an unsplit face, the extra corner lies on that face's edge, so there is no gap.
	for f in _fine.size():
		if _fine[f] == 0:
			for k in 3:
				# The middle child's corners are the middles of the sides ab, bc, ca.
				pos[p._faces[f * 12 + 9 + k]] = (pos[faces[f * 3 + k]] + pos[faces[f * 3 + (k + 1) % 3]]) * 0.5


# ---------------------------------------------------------------- ground and water

func _add_ground_and_lakes(p: Planet, faces: PackedInt32Array, pos: PackedVector3Array, shift: int, stretch: float) -> void:
	var snow_h := p._snow_line
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var lakes := PackedVector3Array()
	for f in faces.size() / 3:
		var first := f << shift
		var end := (f + 1) << shift
		if _fine[f] == 1:
			for k in range(first, end):
				_add_face(p, p._faces, k, k, k + 1, pos, stretch, snow_h, verts, cols, lakes)
				if p.is_river_face(k):
					_add_river(p, k, pos, lakes)
		else:
			_add_face(p, faces, f, first, end, pos, stretch, snow_h, verts, cols, lakes)
	_add_node("Ground", _add_mesh("Ground", _position_accessor(verts), _color_accessor(cols), -1, _add_material("Ground", Color.WHITE)))
	if not lakes.is_empty():
		_add_node("Lakes", _add_mesh("Lakes", _position_accessor(lakes), -1, -1, _add_material("Lakes", Planet.FRESH_COLOR)))


## Adds face `f` of `faces`, which stands for the planet's own faces first..end-1.
func _add_face(p: Planet, faces: PackedInt32Array, f: int, first: int, end: int, pos: PackedVector3Array,
		stretch: float, snow_h: float, verts: PackedVector3Array, cols: PackedColorArray, lakes: PackedVector3Array) -> void:
	var a := faces[f * 3]
	var b := faces[f * 3 + 1]
	var c := faces[f * 3 + 2]
	var kids := end - first
	var fresh := 0
	var wet := 0
	var level_sum := 0.0
	for k in range(first, end):
		if p._face_wlevel[k] != Planet.NO_WATER:
			wet += 1
			if (p._face_wkind[k] == 2 or p._face_wlevel[k] != 0.0) and not (kids == 1 and p.is_river_face(k)):
				fresh += 1
				level_sum += p._face_wlevel[k]
	if fresh > 0:
		# A hair above the sea, so lagoons at sea level don't flicker through it.
		var r := 1.0 + level_sum / fresh * stretch / Planet.radius + 0.0001
		_append_tri(lakes, p._verts[a] * r, p._verts[b] * r, p._verts[c] * r)
	elif wet == kids and maxf(p._vert_elev[a], maxf(p._vert_elev[b], p._vert_elev[c])) < -SEE_THROUGH_DEPTH_M:
		return
	var col := Color(0, 0, 0)
	for k in range(first, end):
		col += p._face_color(k, p._vpos(p._faces[k * 3]), p._vpos(p._faces[k * 3 + 1]), p._vpos(p._faces[k * 3 + 2]), snow_h)
	col = (col / kids).srgb_to_linear()
	_append_tri(verts, pos[a], pos[b], pos[c])
	for _i in 3:
		cols.append(col)


## A strip of water along the river corners of face `k`. The strips of neighbouring
## faces join up, so a river is one unbroken ribbon lying on the ground.
func _add_river(p: Planet, k: int, pos: PackedVector3Array, out: PackedVector3Array) -> void:
	var lift := 1.00006
	var c := [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
	var wet := []
	for i in 3:
		var v := p._faces[k * 3 + i]
		c[i] = pos[v] * lift
		if p._vriv[v] != 0:
			wet.append(i)
	match wet.size():
		1:
			var a: Vector3 = c[wet[0]]
			_append_tri(out, a, a.lerp(c[(wet[0] + 1) % 3], RIVER_SHARE), a.lerp(c[(wet[0] + 2) % 3], RIVER_SHARE))
		2:
			var a: Vector3 = c[wet[0]]
			var b: Vector3 = c[wet[1]]
			var dry: Vector3 = c[3 - wet[0] - wet[1]]
			_append_tri(out, a, b, b.lerp(dry, RIVER_SHARE))
			_append_tri(out, a, b.lerp(dry, RIVER_SHARE), a.lerp(dry, RIVER_SHARE))
		3:
			_append_tri(out, c[0], c[1], c[2])


## The sea, turquoise where it is shallow and blue where it is deep, like in the game.
func _add_ocean(p: Planet) -> void:
	var ball := Planet.icosphere(mini(OCEAN_LEVEL, p._subdiv))
	var tris: PackedInt32Array = ball[1]
	var idx := PackedByteArray()
	idx.resize(tris.size() * 4)
	for i in tris.size():
		idx.encode_u32(i * 4, tris[i])
	var normals: PackedVector3Array = ball[0]
	var cols := PackedColorArray()
	for i in normals.size():
		cols.append(p._sea_color(-p._vert_elev[i]).srgb_to_linear())
	var index := _add_accessor(idx, UINT, "SCALAR", tris.size())
	var normal := _add_accessor(normals.to_byte_array(), FLOAT, "VEC3", normals.size())
	var mesh := _add_mesh("Ocean", _position_accessor(normals), _color_accessor(cols), index,
			_add_material("Ocean", Color(1, 1, 1, Planet.OCEAN_COLOR.a)))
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
func _add_props(p: Planet, faces: PackedInt32Array, pos: PackedVector3Array, shift: int, every := 1) -> int:
	var small := {}
	for t in Planet.PROP_TYPES.size():
		var box: AABB = p._meshes[Planet.PROP_TYPES[t]].get_aabb()
		small[t] = box.size.y < SMALL_PROP_M
	var big_ones := PackedInt32Array()
	var small_ones := {}  # type -> props
	for i in p._prop_type.size():
		if p._face_wlevel[p._prop_face[i]] != Planet.NO_WATER:
			continue  # corals and kelp can't be seen through the water
		var type := int(p._prop_type[i])
		if small[type]:
			if not small_ones.has(type):
				small_ones[type] = PackedInt32Array()
			small_ones[type].append(i)
		else:
			big_ones.append(i)
	if big_ones.is_empty() and small_ones.is_empty():
		return 0
	var rng := RandomNumberGenerator.new()
	rng.seed = p.seed_used
	_shuffle(big_ones, rng)
	# Fewer trees than the real planet has: make each one bigger to keep the forests full.
	_grow = clampf(sqrt(float(big_ones.size()) * every / MAX_PROPS), 1.0, MAX_PROP_SCALE)
	var order := big_ones
	order.resize(mini(order.size(), MAX_PROPS))
	# The room that is left is shared fairly, rarest kind first, so rare things stay.
	var kinds := small_ones.keys()
	kinds.sort_custom(func(a, b): return small_ones[a].size() < small_ones[b].size())
	for k in kinds.size():
		var list: PackedInt32Array = small_ones[kinds[k]]
		_shuffle(list, rng)
		list.resize(mini(list.size(), (MAX_PROPS - order.size()) / (kinds.size() - k)))
		order.append_array(list)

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
			var ground := faces
			if _fine[f] == 1:
				f = p._prop_face[i]
				ground = p._faces
			var a := pos[ground[f * 3]]
			var normal := (pos[ground[f * 3 + 1]] - a).cross(pos[ground[f * 3 + 2]] - a)
			where.append(dir * (normal.dot(a) / normal.dot(dir)))
			size.append(xf.basis.get_scale() * _grow / Planet.radius)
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


## Fills the planet's prop lists with 1 in `every` of all its plants and rocks.
## Whole triangles of plants would look like lonely clumps, so this looks at more triangles,
## takes a few plants from each, and moves every plant to a random triangle of the same kind
## close by. (Triangles next to each other in the list are next to each other on the planet.)
func _sample_props(p: Planet, every: int) -> void:
	p._clear_props_data()
	var rng := RandomNumberGenerator.new()
	rng.seed = p.seed_used + 1
	var step := maxi(1, every / 8)
	var keep := float(step) / every
	var last := p._face_biome.size() - 1
	for home in range(0, last + 1, step):
		if p._face_wlevel[home] != Planet.NO_WATER:
			continue  # corals and kelp can't be seen through the water
		var grown := p._grow_face_props(home, false)
		var types: PackedByteArray = grown[0]
		var data: PackedFloat32Array = grown[1]
		for k in types.size():
			if keep < 1.0 and rng.randf() > keep:
				continue
			var face := home
			var one := data.slice(k * 8, k * 8 + 8)
			for _try in (12 if step > 1 else 0):
				var f := clampi(home + rng.randi_range(-step, step), 0, last)
				if p._face_biome[f] == p._face_biome[home] and p._face_wlevel[f] == Planet.NO_WATER:
					face = f
					var u := rng.randf()
					var v := rng.randf()
					one[0] = u if u + v <= 1.0 else 1.0 - u
					one[1] = v if u + v <= 1.0 else 1.0 - v
					break
			p._prop_type.append(types[k])
			p._prop_face.append(face)
			p._prop_data.append_array(one)


static func _shuffle(list: PackedInt32Array, rng: RandomNumberGenerator) -> void:
	for i in range(list.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t := list[i]; list[i] = list[j]; list[j] = t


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
		"height_stretch": stretch, "props_kept": kept, "prop_stretch": snappedf(_grow, 0.1),
		"surface_shares": shares, "places": _places(p),
	}


## The highest peak, and the spot where each kind of land is most itself.
func _places(p: Planet) -> Array:
	var peak := 0
	for i in p._vert_elev.size():
		if p._vert_elev[i] > p._vert_elev[peak]:
			peak = i
	var out := [{"name": "Highest peak", "dir": _list(p._verts[peak])}]
	var volcano = p.get("_volcano_dir")  # the exact middle of the cone
	if volcano is Vector3 and volcano != Vector3.ZERO:
		out.append({"name": "Volcano", "dir": _list(volcano)})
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
		if best.has(b) and Planet.BIOME_NAMES[b] != "Volcano":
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
