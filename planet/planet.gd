class_name Planet
extends Node3D
## The planet: a low-poly sphere generated once from a seed, then saved to
## res://world/planet.world and loaded from there, so it can be hand-edited
## (see world_editor.gd). Builds terrain, water, rivers, collision, point
## gravity and props. All the numbers come from res://tuning.cfg.

enum Biome { OCEAN, FRESH_WATER, FOREST, COLD_FOREST, ROCK, GRASS, DESERT, ICE, JUNGLE }

const BIOME_NAMES := ["Ocean (salty)", "Lakes (fresh)", "Forest", "Cold forest",
		"Rock", "Grass + bushes", "Desert", "Frozen pole", "Jungle"]

const GROUND_COLORS := [
	Color(0.55, 0.52, 0.40),  # ocean floor
	Color(0.45, 0.50, 0.38),  # lake floor
	Color(0.27, 0.52, 0.22),  # forest
	Color(0.22, 0.38, 0.30),  # cold forest
	Color(0.52, 0.50, 0.50),  # rock
	Color(0.52, 0.70, 0.30),  # grass
	Color(0.88, 0.74, 0.45),  # desert
	Color(0.93, 0.96, 1.00),  # ice
	Color(0.16, 0.40, 0.12),  # jungle
]
const OCEAN_COLOR := Color(0.09, 0.28, 0.55, 0.93)
const FRESH_COLOR := Color(0.18, 0.52, 0.62, 0.9)

## Physics layer bit of the ground. Loose objects (boulders...) use layer 2.
const TERRAIN_LAYER := 1
const OBJECT_LAYER := 2

## Gravity, shared with anything that needs it (physics ropes etc.).
static var radius := 1200.0
static var surface_gravity := 9.81

signal finished_building

## True while generate() is still working. progress_text says how far it is.
var building := false
var progress_text := ""
var _phase := ""
var _last_yield := 0

## Results of the last generation, for the HUD and tests.
var seed_used := 0
var biome_share := PackedFloat32Array()  # share of the whole surface per Biome (now)
var climate_share := PackedFloat32Array()  # same, right after generation, before rivers
var generation_ms := 0
var prop_count := 0

var _verts := PackedVector3Array()   # unit-sphere vertex directions
var _faces := PackedInt32Array()     # 3 indices per face
var _vert_elev := PackedFloat32Array()  # vertex height above sea level (m)
var _face_biome := PackedByteArray()
var _face_temp := PackedFloat32Array()  # climate: ~1 hot equator, ~0 cold poles
var _props_material: StandardMaterial3D
var _subdiv := 7
var _fresh_score := PackedFloat32Array()  # per face, higher = more likely fresh
var _fresh_thr := INF
var _material: StandardMaterial3D

# --- saved world data (everything else is rebuilt from it) ---
const NO_WATER := -1.0e9
var _face_wlevel := PackedFloat32Array()  # water surface height (m) or NO_WATER
var _face_wkind := PackedByteArray()      # 0 none, 1 salty, 2 fresh
# Props: one entry per object. type index into PROP_TYPES, face, and
# 8 floats each: u, v, yaw, lean, scale, tint r, g, b.
const PROP_TYPES := ["tree", "pine", "jungle", "bush", "rock", "cactus"]
var _prop_type := PackedByteArray()
var _prop_face := PackedInt32Array()
var _prop_data := PackedFloat32Array()
var dirty := false         # edited since the last save
var from_file := false     # loaded from the saved world file
var river_share := 0.0     # share of the surface that is river

# --- derived, rebuilt on load ---
var _v_adj_start := PackedInt32Array()  # vertex -> neighbour vertices (CSR)
var _v_adj := PackedInt32Array()
var _v_face_start := PackedInt32Array() # vertex -> faces (CSR)
var _v_faces := PackedInt32Array()
var _chunk_shift := 10       # face >> shift = terrain chunk
var _prop_chunk_shift := 8   # face >> shift = prop chunk
var _terrain_nodes := {}     # chunk -> [MeshInstance3D, StaticBody3D, MeshInstance3D water]
var _prop_nodes := {}        # prop chunk -> Array[MultiMeshInstance3D]
var _meshes := {}
var _collider_info := {}     # prop type -> {"kind": "cyl"/"box", ...} measured from its mesh
var _collider_shapes := {}   # "type:scale" -> Shape3D (shared between props)
var _water_material: ShaderMaterial
var _tide_reach := PackedByteArray()  # 1 = dry face that high tide can flood
var _max_tide := 0.0
var _terrain_holder: Node3D
var _prop_holder: Node3D

const WORLD_PATH := "res://world/planet.world"


## Gravity vector at a world position (planet centre is the origin).
## Inverse-square outside the surface, shrinking linearly inside it.
static func gravity_at(pos: Vector3) -> Vector3:
	var r := pos.length()
	if r < 0.001:
		return Vector3.ZERO
	var strength: float
	if r >= radius:
		strength = surface_gravity * (radius * radius) / (r * r)
	else:
		strength = surface_gravity * r / radius
	return -pos / r * strength


## "Up" at a world position: straight away from the planet centre.
static func up_at(pos: Vector3) -> Vector3:
	return pos.normalized() if pos.length() > 0.001 else Vector3.UP


## Builds the planet. radius_override / subdiv_override (> 0) are used by the
## benchmark to try bigger planets without editing tuning.cfg.
func generate(p_seed: int, radius_override := -1.0, subdiv_override := -1) -> void:
	var t0 := Time.get_ticks_msec()
	seed_used = p_seed
	generation_ms = 0
	building = true
	_last_yield = Time.get_ticks_msec()
	for c in get_children():
		c.queue_free()

	radius = Tuning.num("world", "radius_m", 1200.0)
	surface_gravity = Tuning.num("world", "surface_gravity", 9.81)
	_subdiv = clampi(Tuning.integer("world", "subdivisions", 7), 2, 9)
	if radius_override > 0.0:
		radius = radius_override
	if subdiv_override > 0:
		_subdiv = subdiv_override

	_setup_materials()

	_phase = "Making the sphere"
	await _build_icosphere(_subdiv)
	_phase = "Linking neighbours"
	await _build_adjacency()
	_phase = "Shaping land, water and climate"
	await _classify_and_shape(p_seed)
	_phase = "Carving rivers"
	river_share = 0.0
	_rules_cache.clear()
	await _carve_rivers(p_seed)
	_phase = "Planting trees and rocks"
	_clear_props_data()
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed + 99
	var nf := _faces.size() / 3
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		_scatter_on_face(fi, rng, 1.0)
	from_file = false
	dirty = true
	await _build_visuals()
	generation_ms = maxi(Time.get_ticks_msec() - t0, 1)
	finished_building.emit()


func _setup_materials() -> void:
	_material = StandardMaterial3D.new()
	_material.vertex_color_use_as_albedo = true
	_material.vertex_color_is_srgb = true
	_material.roughness = 0.95
	# Leaves are single thin sheets, so draw both sides.
	_props_material = _material.duplicate()
	_props_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_water_material = ShaderMaterial.new()
	_water_material.shader = load("res://planet/water.gdshader")
	_water_material.set_shader_parameter("planet_radius", radius)


## Builds every node (terrain chunks, water, collision, props) from the data.
func _build_visuals() -> void:
	for c in get_children():
		c.queue_free()
	_terrain_nodes.clear()
	_prop_nodes.clear()
	_chunk_shift = 2 * maxi(_subdiv - 2, 0)        # 320 terrain chunks
	_prop_chunk_shift = 2 * maxi(_subdiv - 3, 0)   # 1280 prop chunks
	_meshes = PlanetProps.build_all(seed_used)
	_collider_info.clear()
	_collider_shapes.clear()
	_terrain_holder = Node3D.new()
	_terrain_holder.name = "Terrain"
	add_child(_terrain_holder)
	_prop_holder = Node3D.new()
	_prop_holder.name = "Props"
	add_child(_prop_holder)
	_build_gravity()
	_find_tide_reach()
	_phase = "Building the ground"
	var n_chunks := (_faces.size() / 3) >> _chunk_shift
	for ch in n_chunks:
		if Time.get_ticks_msec() - _last_yield > 40:
			await _pause(ch, n_chunks)
		_rebuild_terrain_chunk(ch)
	_phase = "Placing trees and rocks"
	var by_chunk := _props_by_chunk()
	var i := 0
	for ch in by_chunk:
		i += 1
		if Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, by_chunk.size())
		_rebuild_prop_chunk(ch, by_chunk[ch])
	_measure_shares()
	progress_text = ""
	building = false


## Called inside long loops. Every ~40 ms it lets one frame draw, so the game
## never freezes while a planet is built (and the HUD can show progress).
func _pause(done: int, total: int) -> void:
	progress_text = "%s... %d%%" % [_phase, int(100.0 * done / maxf(total, 1))]
	await get_tree().process_frame
	_last_yield = Time.get_ticks_msec()


# ---------------------------------------------------------------- sphere

func _build_icosphere(levels: int) -> void:
	var r := icosphere(0)
	var v: PackedVector3Array = r[0]
	var f: PackedInt32Array = r[1]
	for _l in levels:
		var cache := {}
		var nf := PackedInt32Array()
		nf.resize(f.size() * 4)
		for i in range(0, f.size(), 3):
			if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
				await _pause(_l * f.size() + i, levels * f.size())
			var a := f[i]
			var b := f[i + 1]
			var c := f[i + 2]
			var mids := PackedInt32Array([0, 0, 0])
			var pairs := [[a, b], [b, c], [c, a]]
			for k in 3:
				var p: int = pairs[k][0]
				var q: int = pairs[k][1]
				var key := (mini(p, q) << 32) | maxi(p, q)
				if cache.has(key):
					mids[k] = cache[key]
				else:
					v.append(((v[p] + v[q]) * 0.5).normalized())
					mids[k] = v.size() - 1
					cache[key] = mids[k]
			var o := i * 4
			nf[o] = a; nf[o + 1] = mids[0]; nf[o + 2] = mids[2]
			nf[o + 3] = b; nf[o + 4] = mids[1]; nf[o + 5] = mids[0]
			nf[o + 6] = c; nf[o + 7] = mids[2]; nf[o + 8] = mids[1]
			nf[o + 9] = mids[0]; nf[o + 10] = mids[1]; nf[o + 11] = mids[2]
		f = nf
	_verts = v
	_faces = f


## Unit icosphere: [PackedVector3Array verts, PackedInt32Array faces].
## Children of face i are faces 4i..4i+3, so the top-level face of any
## face is i >> (2 * levels). Used to group props into chunks.
static func icosphere(levels: int) -> Array:
	var t := (1.0 + sqrt(5.0)) / 2.0
	var v := PackedVector3Array([
		Vector3(-1, t, 0), Vector3(1, t, 0), Vector3(-1, -t, 0), Vector3(1, -t, 0),
		Vector3(0, -1, t), Vector3(0, 1, t), Vector3(0, -1, -t), Vector3(0, 1, -t),
		Vector3(t, 0, -1), Vector3(t, 0, 1), Vector3(-t, 0, -1), Vector3(-t, 0, 1)])
	for i in v.size():
		v[i] = v[i].normalized()
	var f := PackedInt32Array([
		0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
		1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
		3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
		4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1])
	for _l in levels:
		var cache := {}
		var nf := PackedInt32Array()
		nf.resize(f.size() * 4)
		for i in range(0, f.size(), 3):
			var a := f[i]
			var b := f[i + 1]
			var c := f[i + 2]
			var mids := PackedInt32Array([0, 0, 0])
			var pairs := [[a, b], [b, c], [c, a]]
			for k in 3:
				var p: int = pairs[k][0]
				var q: int = pairs[k][1]
				var key := (mini(p, q) << 32) | maxi(p, q)
				if cache.has(key):
					mids[k] = cache[key]
				else:
					v.append(((v[p] + v[q]) * 0.5).normalized())
					mids[k] = v.size() - 1
					cache[key] = mids[k]
			var ab := mids[0]
			var bc := mids[1]
			var ca := mids[2]
			var o := i * 4
			nf[o] = a; nf[o + 1] = ab; nf[o + 2] = ca
			nf[o + 3] = b; nf[o + 4] = bc; nf[o + 5] = ab
			nf[o + 6] = c; nf[o + 7] = ca; nf[o + 8] = bc
			nf[o + 9] = ab; nf[o + 10] = bc; nf[o + 11] = ca
		f = nf
	return [v, f]


# ---------------------------------------------------------------- biomes

func _make_noise(p_seed: int, freq: float, octaves: int, ridged := false) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.seed = p_seed
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = freq
	n.fractal_type = FastNoiseLite.FRACTAL_RIDGED if ridged else FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = octaves
	return n


func _classify_and_shape(p_seed: int) -> void:
	var continent := _make_noise(p_seed, Tuning.num("terrain", "continent_frequency", 1.1), 5)
	var ridge := _make_noise(p_seed + 1, Tuning.num("terrain", "mountain_frequency", 2.4), 4, true)
	var detail := _make_noise(p_seed + 2, Tuning.num("terrain", "detail_frequency", 9.0), 3)
	var moist := _make_noise(p_seed + 3, Tuning.num("terrain", "moisture_frequency", 1.6), 4)
	var freshn := _make_noise(p_seed + 4, Tuning.num("terrain", "fresh_water_frequency", 2.2), 3)
	# Same continents but only the big shapes: high here = "inside a landmass".
	var big_land := _make_noise(p_seed, Tuning.num("terrain", "continent_frequency", 1.1), 1)
	var tnoise := _make_noise(p_seed + 5, Tuning.num("climate", "temperature_noise_frequency", 2.0), 3)
	var detail_k := Tuning.num("terrain", "detail_strength", 0.06)

	# Raw height per vertex: continents, plus ridged mountain ranges on land.
	var nv := _verts.size()
	var vraw := PackedFloat32Array()
	vraw.resize(nv)
	for i in nv:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, nv)
		var p := _verts[i]
		var c := continent.get_noise_3dv(p)
		var m := ridge.get_noise_3dv(p) * 0.5 + 0.5
		vraw[i] = c + 0.9 * maxf(c + 0.1, 0.0) * m * m + detail_k * detail.get_noise_3dv(p)

	# Per-face values. Every share below is measured by area.
	var nf := _faces.size() / 3
	var raw := PackedFloat32Array(); raw.resize(nf)
	var area := PackedFloat32Array(); area.resize(nf)
	var lat := PackedFloat32Array(); lat.resize(nf)
	var wet := PackedFloat32Array(); wet.resize(nf)
	var fnoise := PackedFloat32Array(); fnoise.resize(nf)
	var tn := PackedFloat32Array(); tn.resize(nf)
	var total_area := 0.0
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		var ia := _faces[fi * 3]
		var ib := _faces[fi * 3 + 1]
		var ic := _faces[fi * 3 + 2]
		var a := _verts[ia]
		var b := _verts[ib]
		var c := _verts[ic]
		var cen := (a + b + c) / 3.0
		raw[fi] = (vraw[ia] + vraw[ib] + vraw[ic]) / 3.0
		area[fi] = (b - a).cross(c - a).length() * 0.5
		total_area += area[fi]
		lat[fi] = absf(cen.normalized().y)
		wet[fi] = moist.get_noise_3dv(cen)
		fnoise[fi] = big_land.get_noise_3dv(cen) + 0.35 * freshn.get_noise_3dv(cen)
		tn[fi] = tnoise.get_noise_3dv(cen)

	_face_biome = PackedByteArray(); _face_biome.resize(nf)
	_face_biome.fill(255)  # 255 = not decided yet
	var free := PackedByteArray(); free.resize(nf); free.fill(1)

	var water_share := Tuning.num("surface", "water_share", 0.45)
	var land_area := total_area * (1.0 - water_share)
	var water_area := total_area * water_share

	# 1. Water = the lowest 60% of the surface.
	var neg_raw := PackedFloat32Array(); neg_raw.resize(nf)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		neg_raw[fi] = -raw[fi]
	var sea_thr := -await _assign_top(neg_raw, free, area, water_area, Biome.OCEAN)
	var raw_min := INF
	var raw_max := -INF
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		raw_min = minf(raw_min, raw[fi])
		raw_max = maxf(raw_max, raw[fi])

	# 2. Fresh water: water sitting inside the big landmasses (lakes, inland
	#    seas) and shallow, rather than open deep ocean.
	var water_mask := PackedByteArray(); water_mask.resize(nf)
	var fresh_score := PackedFloat32Array(); fresh_score.resize(nf)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		water_mask[fi] = 1 if _face_biome[fi] == Biome.OCEAN else 0
		var depth := clampf((sea_thr - raw[fi]) / maxf(sea_thr - raw_min, 0.0001), 0.0, 1.0)
		fresh_score[fi] = fnoise[fi] - 0.25 * depth
	var fresh_thr := await _assign_top(fresh_score, water_mask, area,
			water_area * Tuning.num("surface", "fresh_share_of_water", 0.25), Biome.FRESH_WATER)

	# Everything left in `free` is land now.
	# Climate: hot at the equator, cold at the poles, colder the higher you go,
	# with some noise so the bands are not perfect stripes.
	var lat_k := Tuning.num("climate", "latitude_cooling", 0.95)
	var alt_k := Tuning.num("climate", "altitude_cooling", 0.6)
	var noise_k := Tuning.num("climate", "temperature_noise", 0.15)
	_face_temp = PackedFloat32Array(); _face_temp.resize(nf)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		var alt := clampf((raw[fi] - sea_thr) / maxf(raw_max - sea_thr, 0.0001), 0.0, 1.0)
		_face_temp[fi] = 1.0 - lat_k * pow(lat[fi], 1.3) - alt_k * alt + noise_k * tn[fi]
	var cold := PackedFloat32Array(); cold.resize(nf)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		cold[fi] = -_face_temp[fi]

	# 3. Frozen poles: the coldest land.
	await _assign_top(cold, free, area, land_area * Tuning.num("surface", "pole_share_of_land", 0.05), Biome.ICE)

	# 4. Mountains: the highest remaining land. Top part is bare rock.
	var mtn_area := land_area * Tuning.num("surface", "mountain_share_of_land", 0.3)
	var mtn_thr := await _assign_top(raw, free, area, mtn_area, Biome.COLD_FOREST)
	var mtn_mask := PackedByteArray(); mtn_mask.resize(nf)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		mtn_mask[fi] = 1 if _face_biome[fi] == Biome.COLD_FOREST else 0
	var rock_thr := await _assign_top(raw, mtn_mask, area, mtn_area * Tuning.num("surface", "mountain_rock_share", 0.25), Biome.ROCK)

	# 5. Hot band: the warmest remaining land. Wet part = jungle, dry part = desert.
	var jungle_area := land_area * Tuning.num("surface", "jungle_share_of_land", 0.12)
	var desert_area := land_area * Tuning.num("surface", "desert_share_of_land", 0.07)
	var hot_mask := PackedByteArray(); hot_mask.resize(nf)
	var before := _face_biome.duplicate()
	await _assign_top(_face_temp, free, area, jungle_area + desert_area, Biome.DESERT)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		hot_mask[fi] = 1 if (_face_biome[fi] == Biome.DESERT and before[fi] != Biome.DESERT) else 0
	await _assign_top(wet, hot_mask, area, jungle_area, Biome.JUNGLE)

	# 6. Temperate band: the wettest is forest, the rest is grass with bushes.
	await _assign_top(wet, free, area, land_area * Tuning.num("surface", "forest_share_of_land", 0.23), Biome.FOREST)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		if free[fi] == 1:
			_face_biome[fi] = Biome.GRASS
			free[fi] = 0

	# Measure the real shares (shown in the HUD, checked by the test).
	climate_share = PackedFloat32Array(); climate_share.resize(BIOME_NAMES.size())
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		climate_share[_face_biome[fi]] += area[fi] / total_area

	# Heights in metres per vertex. Sea level = 0.
	var low_h := Tuning.num("terrain", "lowland_height_m", 14.0)
	var mtn_h := Tuning.num("terrain", "mountain_height_m", 120.0)
	var depth_m := Tuning.num("terrain", "ocean_depth_m", 55.0)
	# Bare rock peaks shoot up well above the forested slopes (tree line).
	var peak_h := Tuning.num("terrain", "peak_extra_height_m", 90.0)
	_vert_elev = PackedFloat32Array(); _vert_elev.resize(nv)
	for i in nv:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, nv)
		var r := vraw[i]
		var e: float
		if r < sea_thr:
			e = -depth_m * pow((sea_thr - r) / maxf(sea_thr - raw_min, 0.0001), 0.7)
		elif r < mtn_thr:
			e = low_h * (r - sea_thr) / maxf(mtn_thr - sea_thr, 0.0001)
		else:
			e = low_h + mtn_h * pow(clampf((r - mtn_thr) / maxf(raw_max - mtn_thr, 0.0001), 0.0, 1.0), 0.8)
			if r > rock_thr:
				e += peak_h * pow(clampf((r - rock_thr) / maxf(raw_max - rock_thr, 0.0001), 0.0, 1.0), 0.9)
		_vert_elev[i] = e
	_fresh_thr = fresh_thr
	_fresh_score = fresh_score
	# Water per face: oceans/lakes and the drowned edges of coast faces sit at 0 m.
	_face_wlevel = PackedFloat32Array(); _face_wlevel.resize(nf); _face_wlevel.fill(NO_WATER)
	_face_wkind = PackedByteArray(); _face_wkind.resize(nf)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		var ia := _faces[fi * 3]
		var ib := _faces[fi * 3 + 1]
		var ic := _faces[fi * 3 + 2]
		if minf(_vert_elev[ia], minf(_vert_elev[ib], _vert_elev[ic])) < 0.0:
			_face_wlevel[fi] = 0.0
			var fresh := fresh_score[fi] >= fresh_thr
			if _face_biome[fi] == Biome.OCEAN:
				fresh = false
			elif _face_biome[fi] == Biome.FRESH_WATER:
				fresh = true
			_face_wkind[fi] = 2 if fresh else 1


## Gives `biome` to the eligible faces with the highest score until their
## area reaches `target`. Uses a histogram so it stays fast on 300k faces.
## Returns the score threshold that was used.
func _assign_top(score: PackedFloat32Array, eligible: PackedByteArray,
		area: PackedFloat32Array, target: float, biome: int) -> float:
	var lo := INF
	var hi := -INF
	var n := score.size()
	for i in n:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, n)
		if eligible[i] == 1:
			lo = minf(lo, score[i])
			hi = maxf(hi, score[i])
	if lo == INF or target <= 0.0:
		return INF
	const BINS := 16384
	var hist := PackedFloat32Array(); hist.resize(BINS)
	var span := maxf(hi - lo, 1e-9)
	for i in n:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, n)
		if eligible[i] == 1:
			var bin := mini(int((score[i] - lo) / span * BINS), BINS - 1)
			hist[bin] += area[i]
	var acc := 0.0
	var cut := 0
	for b in range(BINS - 1, -1, -1):
		acc += hist[b]
		if acc >= target:
			cut = b
			break
	var thr := lo + span * float(cut) / BINS
	for i in n:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, n)
		if eligible[i] == 1 and mini(int((score[i] - lo) / span * BINS), BINS - 1) >= cut:
			_face_biome[i] = biome
			eligible[i] = 0
	return thr


# ---------------------------------------------------------------- meshes

func _vpos(i: int) -> Vector3:
	return _verts[i] * (radius + _vert_elev[i])


## Adds a triangle so it faces away from `inside` (Godot front faces are clockwise).
static func add_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, inside: Vector3, col: Color) -> void:
	var n := (b - a).cross(c - a)
	if n.dot((a + b + c) / 3.0 - inside) < 0.0:
		n = -n
		var tmp := b
		b = c
		c = tmp
	n = n.normalized()
	st.set_color(col)
	st.set_normal(n)
	st.add_vertex(a)
	st.add_vertex(c)
	st.add_vertex(b)


## Writes one outward-facing flat triangle at index `o` (Godot front faces are clockwise).
static func _put_tri(verts: PackedVector3Array, norms: PackedVector3Array, cols: PackedColorArray,
		o: int, a: Vector3, b: Vector3, c: Vector3, col: Color) -> void:
	var n := (b - a).cross(c - a)
	if n.dot(a + b + c) < 0.0:
		n = -n
		var t := b; b = c; c = t
	n = n.normalized()
	verts[o] = a; verts[o + 1] = c; verts[o + 2] = b
	norms[o] = n; norms[o + 1] = n; norms[o + 2] = n
	cols[o] = col; cols[o + 1] = col; cols[o + 2] = col


static func _arrays_mesh(verts: PackedVector3Array, norms: PackedVector3Array, cols: PackedColorArray) -> ArrayMesh:
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_COLOR] = cols
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


func _build_gravity() -> void:
	var area := Area3D.new()
	area.name = "Gravity"
	area.gravity_space_override = Area3D.SPACE_OVERRIDE_REPLACE
	area.gravity_point = true
	area.gravity_point_center = Vector3.ZERO
	area.gravity_point_unit_distance = radius
	area.gravity = surface_gravity
	area.collision_layer = 0
	area.collision_mask = 0xFFFFFFFF  # pull on everything
	var cs := CollisionShape3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = radius * 4.0
	cs.shape = sphere
	area.add_child(cs)
	add_child(area)


# ---------------------------------------------------------------- neighbours

## Builds vertex -> faces and vertex -> neighbour lookups (needed for rivers
## and editing).
func _build_adjacency() -> void:
	var nv := _verts.size()
	var nf := _faces.size() / 3
	var deg := PackedInt32Array(); deg.resize(nv)
	for i in _faces.size():
		deg[_faces[i]] += 1
	_v_face_start = PackedInt32Array(); _v_face_start.resize(nv + 1)
	var acc := 0
	for v in nv:
		_v_face_start[v] = acc
		acc += deg[v]
	_v_face_start[nv] = acc
	_v_faces = PackedInt32Array(); _v_faces.resize(acc)
	_v_adj = PackedInt32Array(); _v_adj.resize(acc * 2)
	var fill := PackedInt32Array(); fill.resize(nv)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		for k in 3:
			var v := _faces[fi * 3 + k]
			var slot := _v_face_start[v] + fill[v]
			_v_faces[slot] = fi
			_v_adj[slot * 2] = _faces[fi * 3 + (k + 1) % 3]
			_v_adj[slot * 2 + 1] = _faces[fi * 3 + (k + 2) % 3]
			fill[v] += 1


# ---------------------------------------------------------------- rivers

## Rivers start high on mountain slopes and run downhill to the sea (or into
## another river). Where the ground goes up again they cut a canyon; where the
## river bed drops steeply the flat water steps look like small waterfalls.
func _carve_rivers(p_seed: int) -> void:
	var count := Tuning.integer("rivers", "count", 40)
	var depth := Tuning.num("rivers", "depth_m", 2.5)
	var min_src := Tuning.num("rivers", "source_min_height_m", 18.0)
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed + 7
	var nv := _verts.size()
	var is_river := PackedByteArray(); is_river.resize(nv)
	var wlev := PackedFloat32Array(); wlev.resize(nv)
	var made := 0
	var tries := 0
	while made < count and tries < count * 300:
		tries += 1
		if Time.get_ticks_msec() - _last_yield > 40:
			await _pause(made, count)
		var src := rng.randi() % nv
		if _vert_elev[src] < min_src or is_river[src] == 1:
			continue
		var b0 := int(_face_biome[_v_faces[_v_face_start[src]]])
		if b0 == Biome.ROCK or b0 == Biome.ICE or b0 == Biome.DESERT:
			continue
		if _carve_one_river(src, depth, is_river, wlev, 6):
			made += 1
	_apply_river_faces(is_river, wlev)


## Traces one river from vertex `src`. Returns false if it got nowhere.
func _carve_one_river(src: int, depth: float, is_river: PackedByteArray,
		wlev: PackedFloat32Array, min_len: int) -> bool:
	var path := PackedInt32Array([src])
	var visited := {src: true}
	var cur := src
	var reached := false
	for _step in 4000:
		var best := -1
		var best_e := INF
		for j in range(_v_face_start[cur] * 2, _v_face_start[cur + 1] * 2):
			var nb := _v_adj[j]
			if visited.has(nb):
				continue
			if _vert_elev[nb] < best_e:
				best_e = _vert_elev[nb]
				best = nb
		if best == -1:
			break
		cur = best
		visited[cur] = true
		path.append(cur)
		if _vert_elev[cur] < 0.0 or is_river[cur] == 1:
			reached = true
			break
	if not reached or path.size() < min_len:
		return false
	var prev_bed := INF
	for k in path.size() - 1:  # the last vertex is the sea or another river
		var v := path[k]
		var b := minf(_vert_elev[v] - depth, prev_bed - 0.05)
		prev_bed = b
		_vert_elev[v] = b
		wlev[v] = b + depth * 0.75
		is_river[v] = 1
	return true


func _apply_river_faces(is_river: PackedByteArray, wlev: PackedFloat32Array) -> void:
	var nf := _faces.size() / 3
	var n_river := 0
	for fi in nf:
		var sum := 0.0
		var n := 0
		for k in 3:
			var v := _faces[fi * 3 + k]
			if is_river[v] == 1:
				sum += wlev[v]
				n += 1
		if n == 0:
			continue
		var lvl := maxf(sum / n, 0.0)
		if _face_wlevel[fi] == NO_WATER or _face_wlevel[fi] < lvl:
			if _face_wlevel[fi] == NO_WATER:
				n_river += 1
			_face_wlevel[fi] = lvl
			_face_wkind[fi] = 2
			if _face_biome[fi] != Biome.OCEAN:
				_face_biome[fi] = Biome.FRESH_WATER
	river_share += float(n_river) / nf


# ---------------------------------------------------------------- terrain chunks

func _face_color(fi: int, a: Vector3, b: Vector3, c: Vector3, snow_h: float) -> Color:
	var fb := int(_face_biome[fi])
	var col: Color = GROUND_COLORS[fb]
	# Darker steep slopes, snow on the highest rock, tiny fixed random shade.
	var up := ((a + b + c) / 3.0).normalized()
	var steep := 1.0 - absf((b - a).cross(c - a).normalized().dot(up))
	col = col.darkened(clampf(steep * 0.6, 0.0, 0.35))
	var h := ((a + b + c) / 3.0).length() - radius
	if fb == Biome.ROCK and h > snow_h:
		col = GROUND_COLORS[Biome.ICE]
	if fb == Biome.GRASS or fb == Biome.FOREST:
		var t := _face_temp[fi]
		if t < 0.45:
			col = col.lerp(Color(0.42, 0.52, 0.40), clampf((0.45 - t) * 1.6, 0.0, 0.6))
		elif t > 0.75:
			col = col.lerp(Color(0.70, 0.68, 0.30), clampf((t - 0.75) * 1.6, 0.0, 0.5))
	var shade := 0.95 + 0.1 * fposmod(sin(fi * 12.9898) * 43758.5453, 1.0)
	col = col * shade
	col.a = 1.0
	return col


## (Re)builds the ground mesh, collision and water of one terrain chunk.
func _rebuild_terrain_chunk(ch: int) -> void:
	if _terrain_nodes.has(ch):
		for n in _terrain_nodes[ch]:
			if is_instance_valid(n):
				n.queue_free()
	var f0 := ch << _chunk_shift
	var f1 := (ch + 1) << _chunk_shift
	var count := f1 - f0
	var snow_h := Tuning.num("terrain", "lowland_height_m", 14.0) + Tuning.num("terrain", "mountain_height_m", 120.0) * 0.55
	var verts := PackedVector3Array(); verts.resize(count * 3)
	var norms := PackedVector3Array(); norms.resize(count * 3)
	var cols := PackedColorArray(); cols.resize(count * 3)
	var wv := PackedVector3Array(); wv.resize(count * 3)
	var wn := PackedVector3Array(); wn.resize(count * 3)
	var wc := PackedColorArray(); wc.resize(count * 3)
	var wused := 0
	for fi in range(f0, f1):
		var ia := _faces[fi * 3]
		var ib := _faces[fi * 3 + 1]
		var ic := _faces[fi * 3 + 2]
		var a := _vpos(ia)
		var b := _vpos(ib)
		var c := _vpos(ic)
		_put_tri(verts, norms, cols, (fi - f0) * 3, a, b, c, _face_color(fi, a, b, c, snow_h))
		var wl := _face_wlevel[fi]
		if wl == NO_WATER and _tide_reach[fi] == 1:
			wl = 0.0  # hidden under the beach until the tide lifts it
		if wl != NO_WATER:
			var r := radius + wl
			_put_tri(wv, wn, wc, wused, _verts[ia] * r, _verts[ib] * r, _verts[ic] * r,
					FRESH_COLOR if _face_wkind[fi] == 2 else OCEAN_COLOR)
			wused += 3
	var nodes := []
	var mi := MeshInstance3D.new()
	mi.name = "Ground_%d" % ch
	mi.mesh = _arrays_mesh(verts, norms, cols)
	mi.material_override = _material
	_terrain_holder.add_child(mi)
	nodes.append(mi)

	var body := StaticBody3D.new()
	body.name = "Collision_%d" % ch
	body.collision_layer = TERRAIN_LAYER
	body.collision_mask = 0
	var ground_mat := PhysicsMaterial.new()
	ground_mat.friction = Tuning.num("world", "ground_friction", 0.9)
	ground_mat.rough = true
	body.physics_material_override = ground_mat
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(verts)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	_terrain_holder.add_child(body)
	nodes.append(body)

	if wused > 0:
		wv.resize(wused); wn.resize(wused); wc.resize(wused)
		var w := MeshInstance3D.new()
		w.name = "Water_%d" % ch
		w.mesh = _arrays_mesh(wv, wn, wc)
		w.material_override = _water_material
		w.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_terrain_holder.add_child(w)
		nodes.append(w)
	_terrain_nodes[ch] = nodes


## Called by the sky every frame: where the moons and the star pull the sea.
func set_tide(tides: Array[Vector4]) -> void:
	if _water_material:
		_water_material.set_shader_parameter("tide", tides)


## Finds the beaches: dry faces low enough for the highest tide AND connected to
## the sea. They get a water triangle too, so the sea can come in over them.
func _find_tide_reach() -> void:
	_max_tide = SkySystem.max_tide()
	_tide_reach = PackedByteArray()
	_tide_reach.resize(_face_wlevel.size())
	var todo := PackedInt32Array()
	for fi in _face_wlevel.size():
		if _face_wlevel[fi] == 0.0:
			todo.append(fi)
	while not todo.is_empty():
		var fi := todo[todo.size() - 1]
		todo.remove_at(todo.size() - 1)
		for k in 3:
			var v := _faces[fi * 3 + k]
			if _vert_elev[v] >= _max_tide:
				continue  # the sea can't pass this corner
			for j in range(_v_face_start[v], _v_face_start[v + 1]):
				var other := _v_faces[j]
				if _tide_reach[other] == 0 and _face_wlevel[other] == NO_WATER:
					_tide_reach[other] = 1
					todo.append(other)


## Same check for just the faces that were edited.
func _update_tide_reach(faces: PackedInt32Array) -> void:
	for fi in faces:
		var wet := false
		if _face_wlevel[fi] == NO_WATER:
			for k in 3:
				var v := _faces[fi * 3 + k]
				if _vert_elev[v] < _max_tide:
					for j in range(_v_face_start[v], _v_face_start[v + 1]):
						var other := _v_faces[j]
						if other != fi and (_face_wlevel[other] == 0.0 or _tide_reach[other] == 1):
							wet = true
		_tide_reach[fi] = 1 if wet else 0


# ---------------------------------------------------------------- props

var _rules_cache := {}

## biome -> list of [prop type, density per 100 m2, upright-only]
func _rules() -> Dictionary:
	if not _rules_cache.is_empty():
		return _rules_cache
	_rules_cache = {
		Biome.FOREST: [["tree", Tuning.num("props", "forest_trees", 0.9), true],
				["bush", Tuning.num("props", "forest_bushes", 0.3), true],
				["rock", Tuning.num("props", "forest_rocks", 0.02), false]],
		Biome.COLD_FOREST: [["pine", Tuning.num("props", "cold_forest_pines", 0.8), true],
				["rock", Tuning.num("props", "cold_forest_rocks", 0.04), false]],
		Biome.ROCK: [["rock", Tuning.num("props", "rock_rocks", 0.3), false]],
		Biome.GRASS: [["bush", Tuning.num("props", "grass_bushes", 0.22), true],
				["tree", Tuning.num("props", "grass_trees", 0.03), true],
				["rock", Tuning.num("props", "grass_rocks", 0.02), false]],
		Biome.DESERT: [["cactus", Tuning.num("props", "desert_cacti", 0.04), true],
				["rock", Tuning.num("props", "desert_rocks", 0.05), false]],
		Biome.JUNGLE: [["jungle", Tuning.num("props", "jungle_trees", 1.1), true],
				["tree", Tuning.num("props", "jungle_small_trees", 0.3), true],
				["bush", Tuning.num("props", "jungle_bushes", 0.6), true]],
	}
	return _rules_cache


func _clear_props_data() -> void:
	_prop_type = PackedByteArray()
	_prop_face = PackedInt32Array()
	_prop_data = PackedFloat32Array()


## Adds props to one face following its biome's rules (`mult` scales density).
func _scatter_on_face(fi: int, rng: RandomNumberGenerator, mult: float) -> void:
	if _face_wlevel[fi] != NO_WATER:
		return
	var b := int(_face_biome[fi])
	var rules := _rules()
	if not rules.has(b):
		return
	var pa := _vpos(_faces[fi * 3])
	var pb := _vpos(_faces[fi * 3 + 1])
	var pc := _vpos(_faces[fi * 3 + 2])
	var cross := (pb - pa).cross(pc - pa)
	var area_m2 := cross.length() * 0.5
	var flatness := absf(cross.normalized().dot(((pa + pb + pc) / 3.0).normalized()))
	var boreal_temp := Tuning.num("climate", "pine_forest_below_temperature", 0.25)
	for rule in rules[b]:
		if rule[2] and flatness < 0.8:
			continue
		var pname: String = rule[0]
		if b == Biome.FOREST and pname == "tree" and _face_temp[fi] < boreal_temp:
			pname = "pine"
		var expected: float = area_m2 * rule[1] * mult / 100.0
		var n := int(expected)
		if rng.randf() < expected - n:
			n += 1
		for _k in n:
			var u := rng.randf()
			var v := rng.randf()
			if u + v > 1.0:
				u = 1.0 - u
				v = 1.0 - v
			_prop_type.append(PROP_TYPES.find(pname))
			_prop_face.append(fi)
			_prop_data.append_array(PackedFloat32Array([u, v, rng.randf() * TAU,
					rng.randf_range(-0.06, 0.06), rng.randf_range(0.7, 1.3),
					rng.randf_range(0.85, 1.1), rng.randf_range(0.88, 1.08), rng.randf_range(0.85, 1.05)]))


func _prop_position(i: int) -> Vector3:
	var fi := _prop_face[i]
	var pa := _vpos(_faces[fi * 3])
	var pb := _vpos(_faces[fi * 3 + 1])
	var pc := _vpos(_faces[fi * 3 + 2])
	return pa + (pb - pa) * _prop_data[i * 8] + (pc - pa) * _prop_data[i * 8 + 1]


func _prop_transform(i: int, tree_scale: float) -> Transform3D:
	var pos := _prop_position(i)
	var up := pos.normalized()
	var side := up.cross(Vector3.UP if absf(up.y) < 0.9 else Vector3.RIGHT).normalized()
	var basis := Basis(side, up, side.cross(up)).rotated(up, _prop_data[i * 8 + 2])
	basis = basis.rotated(side, _prop_data[i * 8 + 3])  # slight lean
	var s := _prop_data[i * 8 + 4]
	if _prop_type[i] <= 2:  # trees
		s *= tree_scale
	return Transform3D(basis.scaled_local(Vector3(s, s, s)), pos - up * 0.15)


func _props_by_chunk() -> Dictionary:
	var out := {}
	for i in _prop_type.size():
		var ch := _prop_face[i] >> _prop_chunk_shift
		if not out.has(ch):
			out[ch] = PackedInt32Array()
		out[ch].append(i)
	prop_count = _prop_type.size()
	return out


## (Re)builds the MultiMeshes of one prop chunk. Trees get a detailed model up
## close and a cheap one further away; the switch happens per chunk (~150 m).
func _rebuild_prop_chunk(ch: int, idx: PackedInt32Array) -> void:
	if _prop_nodes.has(ch):
		for n in _prop_nodes[ch]:
			if is_instance_valid(n):
				n.queue_free()
	_prop_nodes.erase(ch)
	if idx.is_empty():
		return
	var tree_scale := Tuning.num("props", "tree_scale", 1.0)
	var small_dist := Tuning.num("props", "small_prop_view_distance_m", 700.0)
	var swap := Tuning.num("props", "tree_detail_distance_m", 400.0)
	var own: Array = _meshes.get("own_materials", [])
	# chunk centre, so visibility distances are measured from the right place
	var centre := Vector3.ZERO
	for i in idx:
		centre += _prop_position(i)
	centre /= idx.size()
	var by_type := {}
	for i in idx:
		var t := int(_prop_type[i])
		if not by_type.has(t):
			by_type[t] = []
		by_type[t].append(i)
	var nodes := []
	var origin := Transform3D(Basis(), centre)
	var inv := origin.affine_inverse()
	for t in by_type:
		var pname: String = PROP_TYPES[t]
		var list: Array = by_type[t]
		var variants := [[pname, 0.0, 0.0]]
		if _meshes.has(pname + "_far"):
			variants = [[pname, 0.0, swap], [pname + "_far", swap, 0.0]]
		elif pname == "bush" or pname == "rock":
			variants = [[pname, 0.0, small_dist]]
		for vi in variants:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.mesh = _meshes[vi[0]]
			mm.instance_count = list.size()
			for k in list.size():
				var i: int = list[k]
				mm.set_instance_transform(k, inv * _prop_transform(i, tree_scale))
				mm.set_instance_color(k, Color(_prop_data[i * 8 + 5], _prop_data[i * 8 + 6], _prop_data[i * 8 + 7]))
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "%s_%d" % [vi[0], ch]
			mmi.multimesh = mm
			mmi.transform = origin
			if not own.has(vi[0]):
				mmi.material_override = _props_material
			mmi.visibility_range_begin = vi[1]
			mmi.visibility_range_end = vi[2]
			if vi[1] > 0.0:
				mmi.visibility_range_begin_margin = 30.0
			if vi[2] > 0.0:
				mmi.visibility_range_end_margin = 30.0
			_prop_holder.add_child(mmi)
			nodes.append(mmi)
	var body := _prop_collision(ch, idx, tree_scale)
	if body:
		nodes.append(body)
	_prop_nodes[ch] = nodes


# ---------------------------------------------------------------- prop collision

## One static body per prop chunk: tree trunks and cacti are cylinders, rocks are
## boxes, bushes have none (you push through them). Sizes are measured from the
## meshes, so Blender models get matching collision automatically.
## Terrain layer, so bodies, loose objects and ropes all bump into them.
func _prop_collision(ch: int, idx: PackedInt32Array, tree_scale: float) -> StaticBody3D:
	if Tuning.integer("props", "collision", 1) != 1:
		return null
	var body := StaticBody3D.new()
	body.name = "PropCollision_%d" % ch
	body.collision_layer = TERRAIN_LAYER
	body.collision_mask = 0
	var pm := PhysicsMaterial.new()
	pm.friction = 0.8
	body.physics_material_override = pm
	var n := 0
	for i in idx:
		var t := int(_prop_type[i])
		var info := _collider_for(t)
		if info.is_empty():
			continue
		var xf := _prop_transform(i, tree_scale)
		var b := xf.basis.orthonormalized()
		var q := snappedf(xf.basis.get_scale().x, 0.05)
		var key := "%d:%.2f" % [t, q]
		var shape: Shape3D = _collider_shapes.get(key)
		var centre: Vector3
		if info["kind"] == "cyl":
			if shape == null:
				var cyl := CylinderShape3D.new()
				cyl.radius = info["r"] * q
				cyl.height = info["h"] * q
				shape = cyl
			centre = xf.origin + b.y * (info["h"] * q * 0.5)
		else:
			if shape == null:
				var box := BoxShape3D.new()
				box.size = info["size"] * q
				shape = box
			centre = xf.origin + b * (info["centre"] * q)
		_collider_shapes[key] = shape
		# One shape owner per prop (no extra nodes, so 50k props stay cheap).
		var so := body.create_shape_owner(body)
		body.shape_owner_add_shape(so, shape)
		body.shape_owner_set_transform(so, Transform3D(b, centre))
		n += 1
	if n == 0:
		body.free()
		return null
	_prop_holder.add_child(body)
	return body


func _collider_for(t: int) -> Dictionary:
	if _collider_info.has(t):
		return _collider_info[t]
	var pname: String = PROP_TYPES[t]
	var info := {}
	var mesh: Mesh = _meshes.get(pname)
	if mesh and pname != "bush":
		var verts := PackedVector3Array()
		for si in mesh.get_surface_count():
			verts.append_array(mesh.surface_get_arrays(si)[Mesh.ARRAY_VERTEX])
		var aabb := mesh.get_aabb()
		if pname == "rock":
			info = {"kind": "box", "size": aabb.size * 0.85, "centre": aabb.get_center()}
		else:
			# Trunk: widest point of the mesh in the bottom metre.
			var r := 0.0
			for v in verts:
				if v.y < 1.0:
					r = maxf(r, Vector2(v.x, v.z).length())
			info = {"kind": "cyl", "r": clampf(r, 0.06, 0.6), "h": clampf(aabb.end.y, 1.0, 4.0)}
	_collider_info[t] = info
	return info


func _measure_shares() -> void:
	var nf := _faces.size() / 3
	biome_share = PackedFloat32Array(); biome_share.resize(BIOME_NAMES.size())
	for fi in nf:
		biome_share[_face_biome[fi]] += 1.0 / nf
	if climate_share.is_empty():
		climate_share = biome_share.duplicate()


# ---------------------------------------------------------------- save / load

## Saves the whole world (heights, biomes, water, every prop) to one file.
## Inside the project folder, so it can be committed to git.
func save_world(path := WORLD_PATH) -> Error:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var f := FileAccess.open_compressed(path, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return FileAccess.get_open_error()
	f.store_var({
		"version": 1, "seed": seed_used, "radius": radius, "subdiv": _subdiv,
		"gravity": surface_gravity,
		"elev": _vert_elev, "biome": _face_biome, "temp": _face_temp,
		"wlevel": _face_wlevel, "wkind": _face_wkind,
		"ptype": _prop_type, "pface": _prop_face, "pdata": _prop_data,
		"climate_share": climate_share, "river_share": river_share,
	})
	f.close()
	dirty = false
	from_file = true
	return OK


## Loads a saved world. Returns false if there is no (valid) file.
func load_world(path := WORLD_PATH) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return false
	var d = f.get_var()
	f.close()
	if not (d is Dictionary) or d.get("version", 0) != 1:
		push_warning("World file %s is not readable, generating instead." % path)
		return false
	var t0 := Time.get_ticks_msec()
	building = true
	generation_ms = 0
	_last_yield = Time.get_ticks_msec()
	seed_used = d.seed
	radius = d.radius
	surface_gravity = d.get("gravity", 9.81)
	_subdiv = d.subdiv
	_setup_materials()
	_phase = "Loading the saved world"
	await _build_icosphere(_subdiv)
	await _build_adjacency()
	_vert_elev = d.elev
	_face_biome = d.biome
	_face_temp = d.temp
	_face_wlevel = d.wlevel
	_face_wkind = d.wkind
	_prop_type = d.ptype
	_prop_face = d.pface
	_prop_data = d.pdata
	climate_share = d.get("climate_share", PackedFloat32Array())
	river_share = d.get("river_share", 0.0)
	if _vert_elev.size() != _verts.size() or _face_biome.size() != _faces.size() / 3:
		push_warning("World file %s does not match its own size, generating instead." % path)
		building = false
		return false
	await _build_visuals()
	from_file = true
	dirty = false
	generation_ms = maxi(Time.get_ticks_msec() - t0, 1)
	finished_building.emit()
	return true


# ---------------------------------------------------------------- editing

## Vertices within `radius_m` of `center` (on the sphere) with a 0..1 falloff.
func _verts_near(center: Vector3, radius_m: float) -> Array:
	var dir := center.normalized()
	var max_angle := radius_m / radius
	var cos_r := cos(max_angle)
	var ids := PackedInt32Array()
	var w := PackedFloat32Array()
	for v in _verts.size():
		var d := _verts[v].dot(dir)
		if d < cos_r:
			continue
		var t := 1.0 - acos(clampf(d, -1.0, 1.0)) / max_angle
		ids.append(v)
		w.append(t * t * (3.0 - 2.0 * t))
	return [ids, w]


func _faces_of_verts(ids: PackedInt32Array) -> PackedInt32Array:
	var seen := {}
	for v in ids:
		for j in range(_v_face_start[v], _v_face_start[v + 1]):
			seen[_v_faces[j]] = true
	return PackedInt32Array(seen.keys())


## Height brush. mode: "raise" / "lower" (by amount m at the centre),
## "flatten" (towards the height at the centre), "smooth".
func edit_height(center: Vector3, radius_m: float, amount: float, mode: String) -> void:
	var near := _verts_near(center, radius_m)
	var ids: PackedInt32Array = near[0]
	var w: PackedFloat32Array = near[1]
	if ids.is_empty():
		return
	var target := center.length() - radius
	var new_e := PackedFloat32Array(); new_e.resize(ids.size())
	for k in ids.size():
		var v := ids[k]
		var e := _vert_elev[v]
		match mode:
			"raise":
				e += amount * w[k]
			"lower":
				e -= amount * w[k]
			"flatten":
				e = lerpf(e, target, clampf(w[k] * 0.5, 0.0, 1.0))
			"smooth":
				var sum := 0.0
				var n := 0
				for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2):
					sum += _vert_elev[_v_adj[j]]
					n += 1
				e = lerpf(e, sum / maxf(n, 1), clampf(w[k] * 0.6, 0.0, 1.0))
		new_e[k] = e
	for k in ids.size():
		_vert_elev[ids[k]] = new_e[k]
	_after_edit(_faces_of_verts(ids))


## Paints a land biome on faces near `center` and regrows matching props.
func paint_biome(center: Vector3, radius_m: float, biome: int) -> void:
	var near := _verts_near(center, radius_m)
	var faces := _faces_of_verts(near[0])
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var changed := PackedInt32Array()
	for fi in faces:
		if _face_wlevel[fi] != NO_WATER or _face_biome[fi] == biome:
			continue
		_face_biome[fi] = biome
		changed.append(fi)
	if changed.is_empty():
		return
	_remove_props_on_faces(changed)
	for fi in changed:
		_scatter_on_face(fi, rng, 1.0)
	_after_edit(changed)


## Plants extra props (by biome rules) or removes all props near `center`.
func edit_props(center: Vector3, radius_m: float, add: bool) -> void:
	var near := _verts_near(center, radius_m)
	var faces := _faces_of_verts(near[0])
	if add:
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for fi in faces:
			_scatter_on_face(fi, rng, 0.5)
	else:
		var keep := PackedByteArray(); keep.resize(_prop_type.size()); keep.fill(1)
		for i in _prop_type.size():
			if _prop_position(i).distance_to(center) < radius_m:
				keep[i] = 0
		_filter_props(keep)
	_after_edit(faces, false)


## Starts a river at `center` and lets it run downhill to the sea.
func add_river(center: Vector3) -> bool:
	var near := _verts_near(center, 30.0)
	var ids: PackedInt32Array = near[0]
	if ids.is_empty():
		return false
	var best := ids[0]
	for v in ids:
		if _verts[v].dot(center.normalized()) > _verts[best].dot(center.normalized()):
			best = v
	var nv := _verts.size()
	var is_river := PackedByteArray(); is_river.resize(nv)
	# existing river vertices count as "reached" so new rivers join them
	for fi in _faces.size() / 3:
		if _face_wkind[fi] == 2 and _face_biome[fi] == Biome.FRESH_WATER and _face_wlevel[fi] > 0.0:
			for k in 3:
				is_river[_faces[fi * 3 + k]] = 1
	is_river[best] = 0
	var wlev := PackedFloat32Array(); wlev.resize(nv)
	var before := is_river.duplicate()
	if not _carve_one_river(best, Tuning.num("rivers", "depth_m", 2.5), is_river, wlev, 2):
		return false
	var only_new := PackedByteArray(); only_new.resize(nv)
	var changed := PackedInt32Array()
	for v in nv:
		if is_river[v] == 1 and before[v] == 0:
			only_new[v] = 1
			changed.append(v)
	_apply_river_faces(only_new, wlev)
	var faces := _faces_of_verts(changed)
	_remove_props_on_faces(faces)
	_after_edit(faces)
	return true


func _remove_props_on_faces(faces: PackedInt32Array) -> void:
	var fs := {}
	for fi in faces:
		fs[fi] = true
	var keep := PackedByteArray(); keep.resize(_prop_type.size()); keep.fill(1)
	for i in _prop_type.size():
		if fs.has(_prop_face[i]):
			keep[i] = 0
	_filter_props(keep)


func _filter_props(keep: PackedByteArray) -> void:
	var t := PackedByteArray()
	var f := PackedInt32Array()
	var d := PackedFloat32Array()
	for i in keep.size():
		if keep[i] == 1:
			t.append(_prop_type[i])
			f.append(_prop_face[i])
			d.append_array(_prop_data.slice(i * 8, i * 8 + 8))
	_prop_type = t
	_prop_face = f
	_prop_data = d


## After any edit: fix water on the touched faces, drop props that are now
## under water, rebuild the touched chunks.
func _after_edit(faces: PackedInt32Array, fix_water := true) -> void:
	if fix_water:
		var drowned := PackedInt32Array()
		for fi in faces:
			var lo := INF
			for k in 3:
				lo = minf(lo, _vert_elev[_faces[fi * 3 + k]])
			if lo < 0.0 and _face_wlevel[fi] == NO_WATER:
				_face_wlevel[fi] = 0.0
				# salty if it touches the ocean, otherwise a fresh pond
				var kind := 2
				for k in 3:
					var v := _faces[fi * 3 + k]
					for j in range(_v_face_start[v], _v_face_start[v + 1]):
						if _face_wkind[_v_faces[j]] == 1:
							kind = 1
				_face_wkind[fi] = kind
				drowned.append(fi)
			elif lo >= 0.0 and _face_wlevel[fi] == 0.0:
				_face_wlevel[fi] = NO_WATER  # raised above the sea: dry land now
				_face_wkind[fi] = 0
				if _face_biome[fi] == Biome.OCEAN or _face_biome[fi] == Biome.FRESH_WATER:
					_face_biome[fi] = Biome.GRASS
		if not drowned.is_empty():
			_remove_props_on_faces(drowned)
	_update_tide_reach(faces)
	var tchunks := {}
	var pchunks := {}
	for fi in faces:
		tchunks[fi >> _chunk_shift] = true
		pchunks[fi >> _prop_chunk_shift] = true
	for ch in tchunks:
		_rebuild_terrain_chunk(ch)
	var by_chunk := _props_by_chunk()
	for ch in pchunks:
		_rebuild_prop_chunk(ch, by_chunk.get(ch, PackedInt32Array()))
	_measure_shares()
	dirty = true




## Average climate temperature over faces of the given biomes (area weighted
## is not needed here: icosphere faces are nearly equal in size).
func mean_temperature(biomes: Array) -> float:
	var sum := 0.0
	var n := 0
	for fi in _face_biome.size():
		if biomes.has(int(_face_biome[fi])):
			sum += _face_temp[fi]
			n += 1
	return sum / maxf(n, 1)


## Average ground height (m above sea level) over faces of the given biomes.
func mean_height(biomes: Array) -> float:
	var sum := 0.0
	var n := 0
	for fi in _face_biome.size():
		if biomes.has(int(_face_biome[fi])):
			for k in 3:
				sum += _vert_elev[_faces[fi * 3 + k]]
			n += 3
	return sum / maxf(n, 1)


## The ground point right under a direction (found with a ray, so it matches
## the mesh). With on_water, points under the sea are lifted to the water surface.
func surface_point(dir: Vector3, on_water := true) -> Vector3:
	var space := get_world_3d().direct_space_state
	var from := dir.normalized() * (radius + 1000.0)
	var q := PhysicsRayQueryParameters3D.create(from, Vector3.ZERO, TERRAIN_LAYER)
	var hit := space.intersect_ray(q)
	var p: Vector3 = hit.position if hit else dir.normalized() * radius
	var sea := radius + SkySystem.tide_at(dir)
	if on_water and p.length() < sea:
		p = dir.normalized() * sea  # stand on the water surface
	return p
