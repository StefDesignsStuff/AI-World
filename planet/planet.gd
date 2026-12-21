class_name Planet
extends Node3D
## The planet: a low-poly sphere generated from a seed.
## Builds the terrain mesh, water, collision, point gravity and scattered props.
## All the numbers come from res://tuning.cfg.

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
var biome_share := PackedFloat32Array()  # share of the whole surface per Biome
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

	_material = StandardMaterial3D.new()
	_material.vertex_color_use_as_albedo = true
	_material.vertex_color_is_srgb = true
	_material.roughness = 0.95
	# Leaves are single thin sheets, so draw both sides.
	_props_material = _material.duplicate()
	_props_material.cull_mode = BaseMaterial3D.CULL_DISABLED

	_phase = "Making the sphere"
	await _build_icosphere(_subdiv)
	_phase = "Shaping land, water and climate"
	await _classify_and_shape(p_seed)
	_phase = "Building the ground mesh"
	await _build_terrain_mesh(p_seed)
	_phase = "Filling the water"
	await _build_water_mesh()
	_build_gravity()
	_phase = "Planting trees and rocks"
	await _scatter_props(p_seed)
	progress_text = ""
	building = false
	generation_ms = maxi(Time.get_ticks_msec() - t0, 1)
	finished_building.emit()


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

	var water_share := Tuning.num("surface", "water_share", 0.6)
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
			water_area * Tuning.num("surface", "fresh_share_of_water", 0.3), Biome.FRESH_WATER)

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
	await _assign_top(raw, mtn_mask, area, mtn_area * Tuning.num("surface", "mountain_rock_share", 0.25), Biome.ROCK)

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
	biome_share = PackedFloat32Array(); biome_share.resize(BIOME_NAMES.size())
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		biome_share[_face_biome[fi]] += area[fi] / total_area

	# Heights in metres per vertex. Sea level = 0.
	var low_h := Tuning.num("terrain", "lowland_height_m", 14.0)
	var mtn_h := Tuning.num("terrain", "mountain_height_m", 120.0)
	var depth_m := Tuning.num("terrain", "ocean_depth_m", 55.0)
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
		_vert_elev[i] = e
	_fresh_thr = fresh_thr
	_fresh_score = fresh_score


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


func _build_terrain_mesh(p_seed: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed
	var snow_h := Tuning.num("terrain", "lowland_height_m", 14.0) + Tuning.num("terrain", "mountain_height_m", 120.0) * 0.55
	var nf := _faces.size() / 3
	# Raw arrays instead of SurfaceTool: much faster and lighter on big planets.
	var verts := PackedVector3Array(); verts.resize(nf * 3)
	var norms := PackedVector3Array(); norms.resize(nf * 3)
	var cols := PackedColorArray(); cols.resize(nf * 3)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		var a := _vpos(_faces[fi * 3])
		var b := _vpos(_faces[fi * 3 + 1])
		var c := _vpos(_faces[fi * 3 + 2])
		var col: Color = GROUND_COLORS[_face_biome[fi]]
		# Snow caps on the highest rock, darker steep slopes, tiny random shade.
		var up := ((a + b + c) / 3.0).normalized()
		var steep := 1.0 - absf((b - a).cross(c - a).normalized().dot(up))
		col = col.darkened(clampf(steep * 0.6, 0.0, 0.35))
		var h := ((a + b + c) / 3.0).length() - radius
		if _face_biome[fi] == Biome.ROCK and h > snow_h:
			col = GROUND_COLORS[Biome.ICE]
		# Climate tint: grass and forest go bluish-dull when cold, yellowish when hot.
		var fb := _face_biome[fi]
		if fb == Biome.GRASS or fb == Biome.FOREST:
			var t := _face_temp[fi]
			if t < 0.45:
				col = col.lerp(Color(0.42, 0.52, 0.40), clampf((0.45 - t) * 1.6, 0.0, 0.6))
			elif t > 0.75:
				col = col.lerp(Color(0.70, 0.68, 0.30), clampf((t - 0.75) * 1.6, 0.0, 0.5))
		col = col * rng.randf_range(0.95, 1.05)
		col.a = 1.0
		_put_tri(verts, norms, cols, fi * 3, a, b, c, col)
	var mi := MeshInstance3D.new()
	mi.name = "Terrain"
	mi.mesh = _arrays_mesh(verts, norms, cols)
	mi.material_override = _material
	add_child(mi)

	var body := StaticBody3D.new()
	body.name = "TerrainCollision"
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
	add_child(body)


func _build_water_mesh() -> void:
	var fresh_thr := _fresh_thr
	var nf := _faces.size() / 3
	var verts := PackedVector3Array(); verts.resize(nf * 3)
	var norms := PackedVector3Array(); norms.resize(nf * 3)
	var cols := PackedColorArray(); cols.resize(nf * 3)
	var used := 0
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		var ia := _faces[fi * 3]
		var ib := _faces[fi * 3 + 1]
		var ic := _faces[fi * 3 + 2]
		if minf(_vert_elev[ia], minf(_vert_elev[ib], _vert_elev[ic])) >= 0.0:
			continue
		var col := FRESH_COLOR if _fresh_score[fi] >= fresh_thr else OCEAN_COLOR
		if _face_biome[fi] == Biome.OCEAN:
			col = OCEAN_COLOR
		elif _face_biome[fi] == Biome.FRESH_WATER:
			col = FRESH_COLOR
		_put_tri(verts, norms, cols, used, _verts[ia] * radius, _verts[ib] * radius, _verts[ic] * radius, col)
		used += 3
	verts.resize(used)
	norms.resize(used)
	cols.resize(used)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.roughness = 0.3
	mat.metallic_specular = 0.35
	var mi := MeshInstance3D.new()
	mi.name = "Water"
	if used > 0:
		mi.mesh = _arrays_mesh(verts, norms, cols)
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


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


# ---------------------------------------------------------------- props

func _scatter_props(p_seed: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed + 99
	var meshes := PlanetProps.build_all(p_seed)
	# biome -> list of [prop name, density per 100 m2, upright-only]
	var rules := {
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
	# Forests in the cold part of the temperate band grow pines instead.
	var boreal_temp := Tuning.num("climate", "pine_forest_below_temperature", 0.25)
	var chunk_shift := 2 * (_subdiv - 1)  # 80 chunks, for frustum culling
	var buckets := {}  # "name:chunk" -> Array[Transform3D]
	var nf := _faces.size() / 3
	prop_count = 0
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		var b := int(_face_biome[fi])
		if not rules.has(b):
			continue
		var pa := _vpos(_faces[fi * 3])
		var pb := _vpos(_faces[fi * 3 + 1])
		var pc := _vpos(_faces[fi * 3 + 2])
		var cross := (pb - pa).cross(pc - pa)
		var area_m2 := cross.length() * 0.5
		var flatness := absf(cross.normalized().dot(((pa + pb + pc) / 3.0).normalized()))
		for rule in rules[b]:
			if rule[2] and flatness < 0.8:
				continue
			var pname: String = rule[0]
			if b == Biome.FOREST and pname == "tree" and _face_temp[fi] < boreal_temp:
				pname = "pine"
			var expected: float = area_m2 * rule[1] / 100.0
			var count := int(expected)
			if rng.randf() < expected - count:
				count += 1
			for _k in count:
				var u := rng.randf()
				var v := rng.randf()
				if u + v > 1.0:
					u = 1.0 - u
					v = 1.0 - v
				var pos := pa + (pb - pa) * u + (pc - pa) * v
				if pos.length() < radius + 0.3:
					continue  # never under water
				var up := pos.normalized()
				var side := up.cross(Vector3.UP if absf(up.y) < 0.9 else Vector3.RIGHT).normalized()
				var fwd := side.cross(up)
				var basis := Basis(side, up, fwd).rotated(up, rng.randf() * TAU)
				# Slight lean so forests don't look like soldiers.
				basis = basis.rotated(side, rng.randf_range(-0.06, 0.06))
				var s := rng.randf_range(0.7, 1.35)
				var key := "%s:%d" % [pname, fi >> chunk_shift]
				if not buckets.has(key):
					buckets[key] = []
				var tint := Color(rng.randf_range(0.85, 1.1), rng.randf_range(0.88, 1.08), rng.randf_range(0.85, 1.05))
				buckets[key].append([Transform3D(basis.scaled_local(Vector3(s, s, s)), pos - up * 0.15), tint])
				prop_count += 1

	var small_dist := Tuning.num("props", "small_prop_view_distance_m", 900.0)
	var swap := Tuning.num("props", "tree_detail_distance_m", 300.0)
	var holder := Node3D.new()
	holder.name = "Props"
	add_child(holder)
	for key in buckets:
		var pname: String = key.split(":")[0]
		var list: Array = buckets[key]
		var variants := [[pname, 0.0, 0.0]]
		if meshes.has(pname + "_far"):
			# Detailed tree up close, cheap tree further away.
			variants = [[pname, 0.0, swap], [pname + "_far", swap, 0.0]]
		elif pname == "bush" or pname == "rock":
			variants = [[pname, 0.0, small_dist]]
		for var_info in variants:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.mesh = meshes[var_info[0]]
			mm.instance_count = list.size()
			for i in list.size():
				mm.set_instance_transform(i, list[i][0])
				mm.set_instance_color(i, list[i][1])
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "%s_%s" % [var_info[0], key.split(":")[1]]
			mmi.multimesh = mm
			mmi.material_override = _props_material
			mmi.visibility_range_begin = var_info[1]
			mmi.visibility_range_end = var_info[2]
			if var_info[1] > 0.0:
				mmi.visibility_range_begin_margin = 20.0
			holder.add_child(mmi)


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


## The ground point right under a direction (found with a ray, so it matches
## the mesh). With on_water, points under the sea are lifted to the water surface.
func surface_point(dir: Vector3, on_water := true) -> Vector3:
	var space := get_world_3d().direct_space_state
	var from := dir.normalized() * (radius + 1000.0)
	var q := PhysicsRayQueryParameters3D.create(from, Vector3.ZERO, TERRAIN_LAYER)
	var hit := space.intersect_ray(q)
	var p: Vector3 = hit.position if hit else dir.normalized() * radius
	if on_water and p.length() < radius:
		p = dir.normalized() * radius  # stand on the water surface
	return p
