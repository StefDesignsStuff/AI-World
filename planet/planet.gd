class_name Planet
extends Node3D
## The planet: a low-poly sphere generated once from a seed, then saved to
## res://world/planet.world and loaded from there, so it can be hand-edited
## (see world_editor.gd). Builds terrain, water, rivers, collision, point
## gravity and props. All the numbers come from res://tuning.cfg.

## ICE is the cool ice-free tundra of Hestia's poles (kept as ICE so old ids stay).
enum Biome { OCEAN, FRESH_WATER, FOREST, COLD_FOREST, ROCK, GRASS, DESERT, ICE, JUNGLE, CACTUS, FUNGI, MEADOW, VOLCANO, PLAINS }

const BIOME_NAMES := ["Sea (salty)", "Lakes (fresh)", "Temperate forest", "Mountain forest",
		"Rock", "Coast + grass", "Desert", "Tundra", "Rainforest", "Cactus forest", "Fungi plateau",
		"Alpine meadow", "Volcano", "Plains"]

## Heat ladder (Stef): biomes that touch may differ by at most [climate]
## max_heat_step. -1 = water (no heat).
const BIOME_HEAT := [-1, -1, 2, 1, 1, 3, 4, 0, 3, 4, 2, 1, 2, 2]
## What a too-hot face becomes when it touches something too cold.
const STEP_DOWN := [0, 1, 2, 3, 4, 2, 5, 7, 2, 5, 10, 11, 3, 13]

const GROUND_COLORS := [
	Color(0.62, 0.59, 0.44),  # ocean floor
	Color(0.52, 0.56, 0.42),  # lake floor
	Color(0.24, 0.54, 0.26),  # temperate forest
	Color(0.28, 0.40, 0.26),  # cold forest (taiga: moss + needles)
	Color(0.58, 0.56, 0.56),  # rock
	Color(0.40, 0.62, 0.26),  # coast grass
	Color(0.90, 0.68, 0.40),  # desert
	Color(0.48, 0.56, 0.33),  # tundra (Iceland-style moss grassland)
	Color(0.14, 0.46, 0.22),  # rainforest (deep rich emerald)
	Color(0.62, 0.54, 0.30),  # cactus forest (dry orange scrub)
	Color(0.40, 0.26, 0.64),  # fungi plateau (rich purple, never mountain grey)
	Color(0.46, 0.62, 0.30),  # alpine meadow
	Color(0.30, 0.20, 0.18),  # volcano (basalt + red ash)
	Color(0.44, 0.60, 0.27),  # plains (open grassland between forests)
]
## Rich volcanic soil around the volcano: ground darkens towards this.
const RICH_SOIL := Color(0.22, 0.28, 0.12)
const SNOW_COLOR := Color(0.94, 0.96, 1.00)
const SAND_COLOR := Color(0.90, 0.84, 0.60)
const OCEAN_COLOR := Color(0.04, 0.30, 0.56, 0.93)     # deep sea (red < 0.13 = salty, see water.gdshader)
const SHALLOW_COLOR := Color(0.06, 0.52, 0.56, 0.9)    # shallow sea: deep teal to emerald
const FRESH_COLOR := Color(0.22, 0.60, 0.66, 0.9)

## Physics layer bit of the ground. Loose objects (boulders...) use layer 2.
const TERRAIN_LAYER := 1
const OBJECT_LAYER := 2

## Gravity, shared with anything that needs it (physics ropes etc.).
static var radius := 1200.0
static var surface_gravity := 9.81

signal finished_building
## Ground changed under these detail cells (brush edits): DetailScatter redoes them.
signal detail_cells_changed(cells: Array)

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
## Props drawn right now (they only exist near the camera).
var prop_count: int:
	get:
		return props.prop_count if props else 0

var _verts := PackedVector3Array()   # unit-sphere vertex directions
var _faces := PackedInt32Array()     # 3 indices per face
var _vert_elev := PackedFloat32Array()  # vertex height above sea level (m)
var _face_biome := PackedByteArray()
var _face_temp := PackedFloat32Array()  # climate: ~1 hot equator, ~0 cold poles
var _face_island := PackedInt32Array()  # land face -> island id, -1 = water
var _desert_centre := Vector3.ZERO
var _mount_centre := Vector3.ZERO       # the big mountain continent (Stef)
var _volcano_dir := Vector3.ZERO        # the one volcano (Stef), ZERO = none
var volcano_radius_m := 130.0
var _vmajor := PackedFloat32Array()     # per vertex: 1 on the spine of its great range
var island_count := 0
var peak_rivers := 0       # rivers that start on the great mountain range
var heat_fixes := 0
var _props_material: StandardMaterial3D
var _subdiv := 7
var _fresh_score := PackedFloat32Array()  # per face, higher = more likely fresh
var _fresh_thr := INF
var _material: StandardMaterial3D

# --- saved world data (everything else is rebuilt from it) ---
const NO_WATER := -1.0e9
var _face_wlevel := PackedFloat32Array()  # water surface height (m) or NO_WATER
var _face_wkind := PackedByteArray()      # 0 none, 1 salty, 2 fresh
var _face_bank := PackedByteArray()       # river faces: the land biome around them (255 = not a river face)
var _vriv := PackedByteArray()            # 1 = a river runs through this vertex (its centre line)
var _vcarve := PackedFloat32Array()       # how deep the river bed was cut at this vertex (m)
var _riv_w := 6.0                         # half width of a river channel (m)
var _riv_bank := 5.0                      # width of its banks (m)
var _face_oasis := PackedByteArray()      # oasis faces: which corner is the pool's middle + 1 (0 = no oasis)
var _glow_material: ShaderMaterial
const SHEET_DIP := 0.6                  # far flood sheets wait this far under the ground
var _vnorm := PackedVector3Array()      # smooth ground normal per vertex (far ground)
var _riv_water := 1.875                   # water depth over the bed on a river's centre line (m)
# Props: one entry per object. type index into PROP_TYPES, face, and
# 8 floats each: u, v, yaw, lean, scale, tint r, g, b.
## Order matters: saved worlds store the index. Trees first (index <= 2), new types at the end.
const PROP_TYPES := ["tree", "pine", "jungle", "bush", "rock", "cactus", "fungus", "coral", "kelp",
		"emergent", "fern", "log", "spruce", "birch", "moss", "obsidian"]
## Which Blender plants (models/plants, PlantModels) stand in for a prop type,
## with how common each is. Types not listed keep their built-in model.
const SPECIES := {
	"tree": [["oak", 3], ["maple", 3], ["poplar", 2], ["ancient", 1], ["blossom", 1], ["willow", 1], ["crooked", 1]],
	"pine": [["pine", 4], ["fir", 3], ["larch", 2], ["young_pine", 2], ["stone_pine", 1]],
	"spruce": [["spruce", 1]],
	"birch": [["birch", 1]],
	"jungle": [["umbrella", 3], ["cluster", 3], ["palm", 2], ["banana", 2], ["coconut_palm", 1], ["fat_palm", 1], ["mangrove", 1]],
	"emergent": [["giant", 1]],
	"fern": [["fern", 1]],
	"bush": [["berry_bush", 1]],   # (its leaf clumps sit under the berry spots, see BerryBushes)
}
const OASIS_PALMS := [["palm", 4], ["coconut_palm", 3], ["fat_palm", 2], ["banana", 1]]
## What gets sparse towards the edge of a forest.
const EDGE_THINNED := ["tree", "pine", "jungle", "emergent", "fern", "log", "spruce", "birch", "cactus", "fungus"]
const RIVER_ONLY := ["mangrove"]   # stilt roots: only on river banks
const GROVE_SHARE := 0.55      # this share of the trees follows the groves, the rest is mixed everywhere
const GROVE_CONTRAST := 5.0    # higher = purer groves with narrower blends between them
const MOST_GROVE_MIXES := 20000
const PLANTS := [0, 1, 2, 3, 5, 6, 8, 9, 10, 12, 13, 14]   # get the dark Hestia tint + per-island colours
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
var terrain: TerrainLOD      # the ground, built in pieces near the camera
var props: PropStreamer      # trees and rocks, grown near the camera and agents
var kept: KeptPlaces           # pictures of places everybody has left
var _vforest_edge := PackedByteArray()   # per vertex: 1 = a forest ends here, 255 = not looked at yet
var _vforest_depth := PackedByteArray()  # per vertex: rings into the forest (0 = at its edge), 255 = not yet
var _prop_edits := {}        # macro face -> {"removed": PackedInt32Array, "add_t", "add_d"}
var _gaps := {}              # macro face -> PackedInt32Array: plants that died and are growing back (PlantLife)
var life: PlantLife           # new plants, tired soil
var saved_life := {}          # PlantLife's part of the loaded world file
var _meshes := {}
var _collider_info := {}     # prop type (or plant name) -> {"kind": "cyl"/"box", ...} measured from its mesh
var _use_plants := -1        # Blender plants on (1) / off (0); -1 = not read yet
var _collider_shapes := {}   # "type:scale" -> Shape3D (shared between props)
var _water_material: ShaderMaterial
var _tide_reach := PackedByteArray()  # 1 = dry face that high tide can flood
var _max_tide := 0.0
var _lake_shore := {}   # dry face beside a lake above the sea -> lake level (m); a flood reaches it

const WORLD_PATH := "res://world/planet.world"
## Bumped when the generator changes what a world means (2 = Hestia biomes).
## Older files are not loaded: the game generates a new planet instead.
const WORLD_VERSION := 4   # 4: 150 km, props grown per face + saved edits
var old_world_file := false   # a saved world exists but is from an older version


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
	var levels := clampi(Tuning.integer("world", "subdivisions", 7), 2, 9)
	if radius_override > 0.0:
		radius = radius_override
	if subdiv_override > 0:
		levels = subdiv_override

	_setup_materials()

	_phase = "Making the sphere"
	await _build_icosphere(levels)
	_phase = "Linking neighbours"
	await _build_adjacency()
	_reset_river_data()   # nothing of the last planet may leak into this one
	_prop_edits = {}
	_gaps = {}
	saved_life = {}
	_phase = "Shaping land, water and climate"
	await _classify_and_shape(p_seed)
	_phase = "Carving rivers"
	river_share = 0.0
	_rules_cache.clear()
	await _carve_rivers(p_seed)
	_place_oases()
	_clear_props_data()
	_prop_edits = {}
	_gaps = {}
	saved_life = {}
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


## Builds every node (terrain, water, gravity, prop streaming) from the data.
func _build_visuals() -> void:
	for c in get_children():
		c.queue_free()
	if kept:
		kept.clear()
	kept = KeptPlaces.new()
	_meshes = PlanetProps.build_all(seed_used)
	_use_plants = -1
	_collider_info.clear()
	_collider_shapes.clear()
	_setup_fine()
	_build_gravity()
	_find_tide_reach()
	_phase = "Building the ground"
	terrain = TerrainLOD.new()
	terrain.name = "Terrain"
	terrain.material = _material
	terrain.water_material = _water_material
	terrain.setup(self)
	add_child(terrain)
	await terrain.build_all()
	props = PropStreamer.new()
	props.name = "Props"
	props.setup(self)
	add_child(props)
	_add_glow()
	_measure_shares()
	progress_text = ""
	building = false


## Soft blue glow around the planet, seen from space.
func _add_glow() -> void:
	if not Tuning.num("look", "space_glow", 1):
		return
	var sm := SphereMesh.new()
	var r := radius * Tuning.num("look", "space_glow_size", 1.04)
	sm.radius = r
	sm.height = r * 2.0
	sm.radial_segments = 96
	sm.rings = 48
	_glow_material = ShaderMaterial.new()
	_glow_material.shader = load("res://planet/glow.gdshader")
	_glow_material.set_shader_parameter("planet_radius", radius)
	_glow_material.set_shader_parameter("shell_radius", r)
	_glow_material.set_shader_parameter("strength", Tuning.num("look", "space_glow_strength", 0.7))
	var mi := MeshInstance3D.new()
	mi.name = "Glow"
	mi.mesh = sm
	mi.material_override = _glow_material
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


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
	# All three change together: building takes many frames, and code that looks up a
	# face in between must never see the new depth with the old faces.
	_verts = v
	_faces = f
	_subdiv = levels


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
	# --- noise fields -------------------------------------------------------
	# Hestia is an archipelago: many mid-size continents and lots of islands in
	# long arcs, instead of a few huge continents with dry middles.
	var continent := _make_noise(p_seed, Tuning.num("terrain", "continent_frequency", 2.4), 5)
	var arc_n := _make_noise(p_seed + 11, Tuning.num("terrain", "island_arc_frequency", 1.4), 2)
	var islet := _make_noise(p_seed + 12, Tuning.num("terrain", "islet_frequency", 9.0), 2)
	var range_n := _make_noise(p_seed + 13, Tuning.num("terrain", "mountain_range_frequency", 1.7), 2)
	var warp := _make_noise(p_seed + 14, 1.2, 2)
	var ridge := _make_noise(p_seed + 1, Tuning.num("terrain", "mountain_frequency", 5.0), 3, true)
	var detail := _make_noise(p_seed + 2, Tuning.num("terrain", "detail_frequency", 9.0), 3)
	var freshn := _make_noise(p_seed + 4, Tuning.num("terrain", "fresh_water_frequency", 2.2), 3)
	var tnoise := _make_noise(p_seed + 5, Tuning.num("climate", "temperature_noise_frequency", 2.0), 3)
	var plateau_n := _make_noise(p_seed + 6, Tuning.num("terrain", "plateau_frequency", 5.0), 2)
	var dune := _make_noise(p_seed + 7, 30.0, 1)
	var coast_n := _make_noise(p_seed + 8, 3.0, 3)    # wobbly desert-continent coast
	var dry_n := _make_noise(p_seed + 9, 4.0, 2)      # wobbly edge of the desert itself
	var detail_k := Tuning.num("terrain", "detail_strength", 0.06)
	var arc_k := Tuning.num("terrain", "island_arc_strength", 0.55)
	var range_k := Tuning.num("terrain", "mountain_range_strength", 0.6)
	var range_w := Tuning.num("terrain", "mountain_range_width", 0.16)

	# The one desert continent (Stef: one continent with a desert, about the
	# size of Australia). Centre in the hot dry belt, 15-28 degrees from the equator.
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed + 21
	var dlat := deg_to_rad(rng.randf_range(15.0, 28.0)) * (1.0 if rng.randf() < 0.5 else -1.0)
	var dlon := rng.randf() * TAU
	_desert_centre = Vector3(cos(dlat) * cos(dlon), sin(dlat), cos(dlat) * sin(dlon))
	var cont_ang := deg_to_rad(Tuning.num("desert", "continent_radius_deg", 21.0))
	var keep_out := deg_to_rad(Tuning.num("desert", "no_mountains_within_deg", 9.0))
	var has_desert := Tuning.num("surface", "desert_share_of_land", 0.04) > 0.0

	# The mountain continent (Stef): a big continent with one great mountain
	# range along its spine. Snow on top, rivers start there and run to the sea.
	# Mid latitudes, far from the desert continent.
	var has_mount := Tuning.integer("mountain_continent", "enabled", 1) == 1
	var m_ang := deg_to_rad(Tuning.num("mountain_continent", "radius_deg", 22.0))
	var m_width := deg_to_rad(Tuning.num("mountain_continent", "range_width_deg", 3.0))
	var m_len := Tuning.num("mountain_continent", "range_length", 0.85)
	var m_k := Tuning.num("mountain_continent", "range_height", 0.9)
	for _try in 50:
		var mlat := deg_to_rad(rng.randf_range(28.0, 42.0)) * (1.0 if rng.randf() < 0.5 else -1.0)
		var mlon := rng.randf() * TAU
		_mount_centre = Vector3(cos(mlat) * cos(mlon), sin(mlat), cos(mlat) * sin(mlon))
		if _mount_centre.angle_to(_desert_centre) > deg_to_rad(85.0):
			break
	# The range runs along a great circle through the centre, in a random direction.
	var east := Vector3.UP.cross(_mount_centre).normalized()
	var north := _mount_centre.cross(east)
	var ra := rng.randf() * PI
	var along_dir := (east * cos(ra) + north * sin(ra)).normalized()
	var m_bend := rng.randf() * TAU
	var range_normal := _mount_centre.cross(along_dir).normalized()
	_vmajor = PackedFloat32Array(); _vmajor.resize(_verts.size())

	# --- raw height per vertex --------------------------------------------------
	var nv := _verts.size()
	var vraw := PackedFloat32Array(); vraw.resize(nv)
	var vdome := PackedFloat32Array(); vdome.resize(nv)   # 1 inside the desert continent
	var vrange := PackedFloat32Array(); vrange.resize(nv)  # mountain range uplift 0..1
	for i in nv:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, nv)
		var p := _verts[i]
		var q := p + 0.35 * Vector3(warp.get_noise_3dv(p), warp.get_noise_3dv(p + Vector3(5, 1, 3)), warp.get_noise_3dv(p - Vector3(2, 7, 4)))
		var c := continent.get_noise_3dv(p)
		# Island arcs: thin bands along the zero lines of a slow noise, broken
		# into beads by a fast one.
		var band := 1.0 - absf(arc_n.get_noise_3dv(q))
		var arcs := pow(clampf((band - 0.86) / 0.14, 0.0, 1.0), 2.0) * clampf(0.55 + islet.get_noise_3dv(p) * 1.4, 0.0, 1.0)
		var r := c + arc_k * arcs + detail_k * detail.get_noise_3dv(p)
		# Desert continent: a solid round-ish landmass with a wobbly coast.
		var ang := p.angle_to(_desert_centre) * (1.0 + 0.55 * coast_n.get_noise_3dv(p))
		var dome := 0.0
		if has_desert:
			dome = 1.0 - smoothstep(cont_ang * 0.75, cont_ang * 1.05, ang)
			r = lerpf(r, maxf(r, 0.45), dome)
		vdome[i] = dome
		var major := 0.0
		if has_mount:
			var mang := p.angle_to(_mount_centre) * (1.0 + 0.45 * coast_n.get_noise_3dv(p + Vector3(9, 4, 2)))
			var mdome := 1.0 - smoothstep(m_ang * 0.75, m_ang * 1.05, mang)
			r = lerpf(r, maxf(r, 0.4), mdome)
			# Distance from the spine (wobbly) and how far along it we are.
			# The spine bends (one big S-curve plus wobble), gets wider and
			# narrower, and rises into separate peaks with lower passes between.
			var along := atan2(p.dot(along_dir), p.dot(_mount_centre))
			var t := along / maxf(m_ang * m_len, 0.001)
			var off := asin(clampf(p.dot(range_normal), -1.0, 1.0)) \
					+ m_ang * 0.22 * sin(t * 2.6 + m_bend) + m_width * 1.6 * warp.get_noise_3dv(p * 3.0)
			var w := m_width * (0.75 + 0.5 * (coast_n.get_noise_3dv(p * 1.5) * 0.5 + 0.5))
			major = (1.0 - smoothstep(0.0, w, absf(off))) * (1.0 - smoothstep(0.65, 1.0, absf(t)))
			var m2 := ridge.get_noise_3dv(p) * 0.5 + 0.5
			var peaks := clampf(0.35 + 0.9 * (plateau_n.get_noise_3dv(p * 2.5) * 0.5 + 0.5), 0.35, 1.0)
			r += m_k * pow(major, 1.3) * peaks * (0.75 + 0.25 * m2)
		_vmajor[i] = major
		# Mountain ranges: long thin uplift lines, only on land, never on the
		# desert continent (deserts must not touch mountains).
		var rb := 1.0 - absf(range_n.get_noise_3dv(q))
		var u := smoothstep(1.0 - range_w, 1.0, rb)
		var landness := smoothstep(-0.05, 0.2, c)
		var far_from_desert := smoothstep(cont_ang + keep_out * 0.6, cont_ang + keep_out, ang) if has_desert else 1.0
		var m := ridge.get_noise_3dv(p) * 0.5 + 0.5
		var up := maxf(u * landness * far_from_desert, major)
		vrange[i] = up
		r += range_k * up * (0.55 + 0.45 * m)
		vraw[i] = r

	# --- per-face values (all shares are by area) ---------------------------------
	var nf := _faces.size() / 3
	var raw := PackedFloat32Array(); raw.resize(nf)
	var area := PackedFloat32Array(); area.resize(nf)
	var lat := PackedFloat32Array(); lat.resize(nf)
	var fnoise := PackedFloat32Array(); fnoise.resize(nf)
	var tn := PackedFloat32Array(); tn.resize(nf)
	var dome_f := PackedFloat32Array(); dome_f.resize(nf)
	var plat := PackedFloat32Array(); plat.resize(nf)
	var rng_f := PackedFloat32Array(); rng_f.resize(nf)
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
		fnoise[fi] = freshn.get_noise_3dv(cen)
		tn[fi] = tnoise.get_noise_3dv(cen)
		dome_f[fi] = (vdome[ia] + vdome[ib] + vdome[ic]) / 3.0
		plat[fi] = plateau_n.get_noise_3dv(cen)
		rng_f[fi] = (vrange[ia] + vrange[ib] + vrange[ic]) / 3.0

	_face_biome = PackedByteArray(); _face_biome.resize(nf)
	_face_biome.fill(255)  # 255 = not decided yet
	var free := PackedByteArray(); free.resize(nf); free.fill(1)
	var water_share := Tuning.num("surface", "water_share", 0.6)
	var land_area := total_area * (1.0 - water_share)
	var water_area := total_area * water_share

	# 1. Water = the lowest part of the surface (shallow seas, see heights).
	var neg := PackedFloat32Array(); neg.resize(nf)
	for fi in nf:
		neg[fi] = -raw[fi]
	var sea_thr := -await _assign_top(neg, free, area, water_area, Biome.OCEAN)
	var raw_min := INF
	var raw_max := -INF
	for fi in nf:
		raw_min = minf(raw_min, raw[fi])
		raw_max = maxf(raw_max, raw[fi])

	# 2. Fresh water: shallow water that the fresh-water noise likes, best when
	#    it is surrounded by land (lakes, lagoons). The rest is salty sea.
	var vland := PackedByteArray(); vland.resize(nv)
	for fi in nf:
		if _face_biome[fi] != Biome.OCEAN:
			for k in 3:
				vland[_faces[fi * 3 + k]] = 1
	var land_ring := await _rings_from(vland, 6)   # vertex distance (edges) to land
	var water_mask := PackedByteArray(); water_mask.resize(nf)
	var fresh_score := PackedFloat32Array(); fresh_score.resize(nf)
	for fi in nf:
		water_mask[fi] = 1 if _face_biome[fi] == Biome.OCEAN else 0
		var depth := clampf((sea_thr - raw[fi]) / maxf(sea_thr - raw_min, 0.0001), 0.0, 1.0)
		var near_land := 1.0 - float(mini(land_ring[_faces[fi * 3]], 6)) / 6.0
		fresh_score[fi] = fnoise[fi] * 0.5 + near_land - 2.0 * depth
	var fresh_thr := await _assign_top(fresh_score, water_mask, area,
			water_area * Tuning.num("surface", "fresh_share_of_water", 0.06), Biome.FRESH_WATER)

	# Climate: Hestia is warm (poles cool but ice-free), colder up high.
	var lat_k := Tuning.num("climate", "latitude_cooling", 0.75)
	var alt_k := Tuning.num("climate", "altitude_cooling", 0.6)
	var noise_k := Tuning.num("climate", "temperature_noise", 0.12)
	var warm := Tuning.num("climate", "warmth", 0.1)
	_face_temp = PackedFloat32Array(); _face_temp.resize(nf)
	var cold := PackedFloat32Array(); cold.resize(nf)
	for fi in nf:
		var alt := clampf((raw[fi] - sea_thr) / maxf(raw_max - sea_thr, 0.0001), 0.0, 1.0)
		_face_temp[fi] = warm + 1.0 - lat_k * pow(lat[fi], 1.3) - alt_k * alt + noise_k * tn[fi]
		# Poles are picked by latitude only, so high peaks stay mountains.
		cold[fi] = lat_k * pow(lat[fi], 1.3) - noise_k * tn[fi]

	# 3. The desert: the dry middle of the desert continent.
	var desert_area := land_area * Tuning.num("surface", "desert_share_of_land", 0.04)
	if has_desert and desert_area > 0.0:
		var dscore := PackedFloat32Array(); dscore.resize(nf)
		var dmask := PackedByteArray(); dmask.resize(nf)
		for fi in nf:
			if free[fi] == 1 and dome_f[fi] > 0.5:
				dmask[fi] = 1
				var cen := _verts[_faces[fi * 3]]
				dscore[fi] = -cen.angle_to(_desert_centre) * (1.0 + 0.6 * dry_n.get_noise_3dv(cen))
		await _assign_top(dscore, dmask, area, desert_area, Biome.DESERT)
		for fi in nf:
			if _face_biome[fi] == Biome.DESERT:
				free[fi] = 0

	# 4. Cool ice-free poles: the coldest land. Coldest part = tundra, rest = temperate forest.
	var pole_area := land_area * Tuning.num("surface", "pole_share_of_land", 0.07)
	var pole_mask := PackedByteArray(); pole_mask.resize(nf)
	var before := _face_biome.duplicate()
	await _assign_top(cold, free, area, pole_area, Biome.FOREST)
	for fi in nf:
		pole_mask[fi] = 1 if (_face_biome[fi] == Biome.FOREST and before[fi] != Biome.FOREST) else 0
	await _assign_top(cold, pole_mask, area, pole_area * Tuning.num("surface", "tundra_share_of_poles", 0.4), Biome.ICE)

	# 5. Mountains: along the range lines (not lone lumps). Pieces of range too
	#    small to count as a range are dropped and the area goes to the next
	#    best range faces, which grows the real ranges instead.
	var mtn_area := land_area * Tuning.num("surface", "mountain_share_of_land", 0.15)
	var mscore := PackedFloat32Array(); mscore.resize(nf)
	for fi in nf:
		mscore[fi] = rng_f[fi] + 0.15 * clampf((raw[fi] - sea_thr) / maxf(raw_max - sea_thr, 0.0001), 0.0, 1.0)
	var min_piece := Tuning.num("terrain", "min_range_piece_of_mountains", 0.01)
	var have := 0.0
	var mfree := free.duplicate()   # dropped pieces are never picked again
	for _round in 4:
		await _assign_top(mscore, mfree, area, mtn_area - have, Biome.COLD_FOREST)
		var dropped := _drop_small_pieces(Biome.COLD_FOREST, area, mtn_area * min_piece)
		for fi in dropped:
			_face_biome[fi] = 255
		have = 0.0
		for fi in nf:
			if _face_biome[fi] == Biome.COLD_FOREST:
				have += area[fi]
		if have >= mtn_area * 0.97:
			break
	for fi in nf:
		if _face_biome[fi] == Biome.COLD_FOREST:
			free[fi] = 0
	# Height threshold of mountain ground (used for heights below).
	var mtn_thr := INF
	for fi in nf:
		if _face_biome[fi] == Biome.COLD_FOREST:
			mtn_thr = minf(mtn_thr, raw[fi])
	var land_raw := PackedFloat32Array()
	for fi in nf:
		if _face_biome[fi] == Biome.COLD_FOREST:
			land_raw.append(raw[fi])
	land_raw.sort()
	if land_raw.size() > 0:
		mtn_thr = land_raw[int(land_raw.size() * 0.15)]
	var mtn_mask := PackedByteArray(); mtn_mask.resize(nf)
	for fi in nf:
		mtn_mask[fi] = 1 if _face_biome[fi] == Biome.COLD_FOREST else 0
	var rock_thr := await _assign_top(raw, mtn_mask, area, mtn_area * Tuning.num("surface", "mountain_rock_share", 0.25), Biome.ROCK)

	# 6. High plateaus with fungi forests: blobs of fairly high land.
	var fungi_area := land_area * Tuning.num("surface", "fungi_share_of_land", 0.08)
	var pscore := PackedFloat32Array(); pscore.resize(nf)
	for fi in nf:
		pscore[fi] = plat[fi]
	await _assign_top(pscore, free, area, fungi_area, Biome.FUNGI)

	# 7. Cactus forest islands: whole small and mid islands that have no
	#    mountains, poles or plateaus on them (hot and dry, see the heat ladder).
	_label_islands()
	var isl_area := {}
	var isl_free := {}
	var isl_temp := {}
	for fi in nf:
		var id := _face_island[fi]
		if id < 0:
			continue
		isl_area[id] = isl_area.get(id, 0.0) + area[fi]
		isl_temp[id] = isl_temp.get(id, 0.0) + _face_temp[fi] * area[fi]
		if free[fi] == 1:
			isl_free[id] = isl_free.get(id, 0.0) + area[fi]
	var cactus_target := land_area * Tuning.num("surface", "cactus_share_of_land", 0.08)
	var ids := isl_area.keys()
	var irng := RandomNumberGenerator.new()
	irng.seed = p_seed + 31
	for k in range(ids.size() - 1, 0, -1):   # shuffle (same seed = same picks)
		var j := irng.randi_range(0, k)
		var t = ids[k]; ids[k] = ids[j]; ids[j] = t
	var cactus_ids := {}
	var got := 0.0
	# First only islands that are fully free and small; then, if that is not
	# enough, bigger and partly claimed ones (only their free part turns cactus).
	for pass_i in 3:
		var need_free: float = [0.85, 0.6, 0.4][pass_i]
		var max_size: float = [0.03, 0.06, 0.1][pass_i]
		for id in ids:
			if got >= cactus_target:
				break
			if cactus_ids.has(id) or isl_temp[id] / isl_area[id] <= 0.5:
				continue
			var fa: float = isl_free.get(id, 0.0)
			if fa > need_free * isl_area[id] and isl_area[id] < land_area * max_size and got + fa < cactus_target * 1.15:
				cactus_ids[id] = true
				got += fa
	for fi in nf:
		if free[fi] == 1 and cactus_ids.has(_face_island[fi]):
			_face_biome[fi] = Biome.CACTUS
			free[fi] = 0

	# 8. Coasts and grassy flats: the land closest to the sea.
	var vwater := PackedByteArray(); vwater.resize(nv)
	for fi in nf:
		if _face_biome[fi] == Biome.OCEAN or _face_biome[fi] == Biome.FRESH_WATER:
			for k in 3:
				vwater[_faces[fi * 3 + k]] = 1
	var sea_ring := await _rings_from(vwater, 30)
	var cscore := PackedFloat32Array(); cscore.resize(nf)
	for fi in nf:
		var rr := mini(sea_ring[_faces[fi * 3]], mini(sea_ring[_faces[fi * 3 + 1]], sea_ring[_faces[fi * 3 + 2]]))
		cscore[fi] = -float(rr) + 1.5 * tn[fi] - 2.0 * clampf((raw[fi] - sea_thr) / maxf(mtn_thr - sea_thr, 0.0001), 0.0, 1.0)
	await _assign_top(cscore, free, area, land_area * Tuning.num("surface", "coast_share_of_land", 0.15), Biome.GRASS)

	# 9. Everything left is dense tropical rainforest.
	for fi in nf:
		if free[fi] == 1:
			_face_biome[fi] = Biome.JUNGLE
			free[fi] = 0

	# 9b. One volcano (Stef): a cone standing in rainforest, well inland,
	# far from the desert and the great range.
	_place_volcano(p_seed, sea_ring)

	# 10. Heat ladder: neighbours may differ by at most `max_heat_step`.
	await _apply_heat_ladder()

	climate_share = PackedFloat32Array(); climate_share.resize(BIOME_NAMES.size())
	for fi in nf:
		climate_share[_face_biome[fi]] += area[fi] / total_area

	# --- heights in metres per vertex. Sea level = 0. -------------------------
	var low_h := Tuning.num("terrain", "lowland_height_m", 12.0) * _height_k()
	var mtn_h := Tuning.num("terrain", "mountain_height_m", 120.0) * _height_k()
	var depth_m := Tuning.num("terrain", "ocean_depth_m", 25.0) * _height_k()
	var peak_h := Tuning.num("terrain", "peak_extra_height_m", 90.0) * _height_k()
	var plateau_h := Tuning.num("terrain", "plateau_height_m", 26.0) * _height_k()
	var desert_h := Tuning.num("desert", "height_m", 3.0) * _height_k()
	var dune_h := Tuning.num("desert", "dune_height_m", 0.6) * _height_k()
	var shelf_k := Tuning.num("terrain", "shelf_shape", 1.8)
	var ramp := Tuning.integer("terrain", "mountain_ramp_rings", 10)
	var foot := Tuning.integer("terrain", "foothill_rings", 8)
	var alp := _make_noise(p_seed + 15, Tuning.num("terrain", "alpine_ridge_frequency", 16.0), 3, true)
	var hills := _make_noise(p_seed + 16, 12.0, 2)
	var alp_k := Tuning.num("terrain", "alpine_ridge_strength", 0.45)
	# Share of each vertex's faces per kind, so edges blend smoothly.
	var vfm := PackedFloat32Array(); vfm.resize(nv)
	var vfr := PackedFloat32Array(); vfr.resize(nv)
	var vfd := PackedFloat32Array(); vfd.resize(nv)
	var vfp := PackedFloat32Array(); vfp.resize(nv)
	var vft := PackedFloat32Array(); vft.resize(nv)
	var mark_out := PackedByteArray(); mark_out.resize(nv)
	var mark_in := PackedByteArray(); mark_in.resize(nv)
	for i in nv:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, nv)
		var n := 0.0
		for j in range(_v_face_start[i], _v_face_start[i + 1]):
			var b := int(_face_biome[_v_faces[j]])
			n += 1.0
			if b == Biome.COLD_FOREST or b == Biome.ROCK: vfm[i] += 1.0
			if b == Biome.ROCK: vfr[i] += 1.0
			elif b == Biome.DESERT: vfd[i] += 1.0
			elif b == Biome.FUNGI: vfp[i] += 1.0
			elif b == Biome.ICE: vft[i] += 1.0
		vfm[i] /= n; vfr[i] /= n; vfd[i] /= n; vfp[i] /= n; vft[i] /= n
		mark_out[i] = 1 if vfm[i] < 0.5 else 0
		mark_in[i] = 1 if vfm[i] > 0.0 else 0
	# Mountains rise in stages: height grows with the distance from the
	# mountain edge (foothills -> slopes -> peaks) instead of one cliff.
	var in_ring := await _rings_from(mark_out, ramp)
	var out_ring := await _rings_from(mark_in, foot)
	_vert_elev = PackedFloat32Array(); _vert_elev.resize(nv)
	for i in nv:
		if (i & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(i, nv)
		var r := vraw[i]
		var pv := _verts[i]
		var e: float
		if r < sea_thr:
			# Shallow seas: most of the sea floor is a sunlit shelf.
			e = -depth_m * pow((sea_thr - r) / maxf(sea_thr - raw_min, 0.0001), shelf_k)
		else:
			e = low_h * clampf((r - sea_thr) / maxf(mtn_thr - sea_thr, 0.0001), 0.0, 1.0)
			# Foothills: rolling hills just outside the mountains.
			if out_ring[i] < 255 and out_ring[i] > 0:
				var f := 1.0 - float(out_ring[i]) / float(foot + 1)
				e += low_h * 0.7 * f * (0.6 + 0.4 * hills.get_noise_3dv(pv))
			var w := smoothstep(0.0, float(ramp), float(mini(in_ring[i], ramp))) if vfm[i] > 0.0 else 0.0
			if w > 0.0:
				var em := low_h + mtn_h * pow(clampf((r - mtn_thr) / maxf(raw_max - mtn_thr, 0.0001), 0.0, 1.0), 0.8)
				if vfr[i] > 0.0 and r > rock_thr:
					em += peak_h * vfr[i] * pow(clampf((r - rock_thr) / maxf(raw_max - rock_thr, 0.0001), 0.0, 1.0), 0.9)
				# Alpine ridges and V-valleys on the slopes.
				em *= 1.0 + alp_k * (alp.get_noise_3dv(pv) * 0.5 - 0.1) * w
				e = lerpf(e, em, w)
			# Iceland-style rolling tundra.
			e += vft[i] * 3.0 * (hills.get_noise_3dv(pv * 0.7) * 0.5 + 0.5)
			# Flat-topped plateaus (the scree pass below softens their edges).
			e = lerpf(e, low_h + plateau_h + 1.5 * detail.get_noise_3dv(pv), smoothstep(0.0, 0.7, vfp[i]))
			# Big flat desert with low dunes.
			e = lerpf(e, desert_h + dune_h * dune.get_noise_3dv(pv), smoothstep(0.0, 0.8, vfd[i]))
		_vert_elev[i] = e
	_raise_volcano()
	# Scree: wherever a slope is steeper than the rest angle, loose rock slides
	# down to the neighbour. Gives talus slopes under cliffs instead of walls.
	await _scree_pass()
	# Mountain zones by height (Alps): forest -> treeline -> alpine meadow ->
	# bare rock and scree -> snow (snow is coloured, see _face_color).
	_mountain_zones()
	# Open plains wherever two kinds of forest would touch.
	await _make_plains()
	climate_share = PackedFloat32Array(); climate_share.resize(BIOME_NAMES.size())
	for fi in nf:
		climate_share[_face_biome[fi]] += area[fi] / total_area
	_fresh_thr = fresh_thr
	_fresh_score = fresh_score
	# Water per face: seas/lakes and the drowned edges of coast faces sit at 0 m.
	_face_wlevel = PackedFloat32Array(); _face_wlevel.resize(nf); _face_wlevel.fill(NO_WATER)
	_face_wkind = PackedByteArray(); _face_wkind.resize(nf)
	for fi in nf:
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


func _scree_pass() -> void:
	var nv := _verts.size()
	var edge := (_verts[_faces[0]] * radius).distance_to(_verts[_faces[1]] * radius)
	var max_drop := tan(deg_to_rad(Tuning.num("terrain", "scree_angle_deg", 38.0))) * edge
	# A few spots keep real cliffs (steeper rest angle): cliffs now and then.
	var cliff_drop := tan(deg_to_rad(Tuning.num("terrain", "cliff_angle_deg", 58.0))) * edge
	var cliff_n := _make_noise(seed_used + 17, 9.0, 2)
	var cliff_thr := Tuning.num("terrain", "cliff_noise_above", 0.45)
	var is_cliff := PackedByteArray(); is_cliff.resize(nv)
	for v in nv:
		if _vert_elev[v] > 15.0 and cliff_n.get_noise_3dv(_verts[v]) > cliff_thr:
			is_cliff[v] = 1
	# Work list: only vertices whose neighbourhood changed get looked at again.
	var work := PackedInt32Array()
	for v in nv:
		if _vert_elev[v] > 1.0:
			work.append(v)
	var queued := PackedByteArray(); queued.resize(nv)
	var passes := Tuning.integer("terrain", "scree_passes", 60)
	for it in passes:
		var next := PackedInt32Array()
		for k in work.size():
			if (k & 8191) == 0 and Time.get_ticks_msec() - _last_yield > 40:
				await _pause(it, passes)
			var v := work[k]
			queued[v] = 0
			var ev := _vert_elev[v]
			var low := -1
			var low_e := ev
			for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2):
				var nb := _v_adj[j]
				if _vert_elev[nb] < low_e:
					low_e = _vert_elev[nb]
					low = nb
			var d := ev - low_e
			var lim := cliff_drop if is_cliff[v] == 1 else max_drop
			if low < 0 or d <= lim:
				continue
			var move := (d - lim) * 0.5
			_vert_elev[v] -= move
			if low_e + move > 0.5:   # don't build land out of the sea
				_vert_elev[low] += move * 0.9
			for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2):
				var nb := _v_adj[j]
				if queued[nb] == 0 and _vert_elev[nb] > 1.0:
					queued[nb] = 1
					next.append(nb)
			if queued[v] == 0:
				queued[v] = 1
				next.append(v)
		work = next
		if work.is_empty():
			break


func _place_volcano(p_seed: int, sea_ring: PackedByteArray) -> void:
	_volcano_dir = Vector3.ZERO
	if Tuning.integer("volcano", "enabled", 1) != 1:
		return
	volcano_radius_m = Tuning.num("volcano", "radius_m", 130.0) * _size_k()
	var nf := _faces.size() / 3
	var edge := (_verts[_faces[0]] * radius).distance_to(_verts[_faces[1]] * radius)
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed + 77
	var need := int(volcano_radius_m / edge) + 2
	while need >= 6 and _volcano_dir == Vector3.ZERO:
		var cands := PackedInt32Array()
		for fi in range(0, nf, 7):
			if _face_biome[fi] != Biome.JUNGLE:
				continue
			var v := _faces[fi * 3]
			if sea_ring[v] < mini(need, 30):
				continue
			var d := _verts[v]
			if d.angle_to(_desert_centre) < deg_to_rad(40.0) or (_mount_centre != Vector3.ZERO and d.angle_to(_mount_centre) < deg_to_rad(30.0)):
				continue
			cands.append(v)
		if not cands.is_empty():
			_volcano_dir = _verts[cands[rng.randi() % cands.size()]]
		need -= 3
	if _volcano_dir == Vector3.ZERO:
		return
	var cone := volcano_radius_m / radius   # angular radius
	for fi in nf:
		var c := (_verts[_faces[fi * 3]] + _verts[_faces[fi * 3 + 1]] + _verts[_faces[fi * 3 + 2]]).normalized()
		if c.angle_to(_volcano_dir) < cone * 0.55 and _face_biome[fi] != Biome.OCEAN and _face_biome[fi] != Biome.FRESH_WATER:
			_face_biome[fi] = Biome.VOLCANO


## Builds the cone: concave slopes (steeper near the top), a crater, and
## lava ribs running down. Runs before the scree pass, which settles it.
func _raise_volcano() -> void:
	if _volcano_dir == Vector3.ZERO:
		return
	var h := Tuning.num("volcano", "height_m", 95.0) * _height_k()
	var crater := Tuning.num("volcano", "crater_share", 0.16)
	var crater_d := Tuning.num("volcano", "crater_depth_m", 14.0) * _height_k()
	var ribs := _make_noise(seed_used + 78, 40.0, 2, true)
	var cone := volcano_radius_m / radius
	for v in _verts.size():
		var a := _verts[v].angle_to(_volcano_dir)
		if a >= cone:
			continue
		var d := a / cone
		var add: float
		if d < crater:
			add = h * pow(1.0 - crater, 1.6) - crater_d * (1.0 - pow(d / crater, 2.0))
		else:
			add = h * pow(1.0 - d, 1.6) * (1.0 + 0.07 * ribs.get_noise_3dv(_verts[v]))
		_vert_elev[v] = maxf(_vert_elev[v], 0.0) + add * smoothstep(1.0, 0.85, d)


## How much of the rich volcanic soil this direction is on (1 near the cone, 0 far).
func volcanic_soil(dir: Vector3) -> float:
	if _volcano_dir == Vector3.ZERO:
		return 0.0
	var d := dir.normalized().angle_to(_volcano_dir) / (volcano_radius_m / radius)
	return 1.0 - smoothstep(0.6, Tuning.num("volcano", "rich_soil_radii", 2.5), d)


## Re-labels mountain faces by their height like the Alps: taiga forest low
## down, alpine meadow above the treeline, bare rock + scree on top (snow on
## the highest rock, see _face_color). Steep forest slopes are rock (cliffs).
func _mountain_zones() -> void:
	var nf := _faces.size() / 3
	var steep_rock := cos(deg_to_rad(Tuning.num("terrain", "bare_rock_slope_deg", 42.0)))
	var hs := PackedFloat32Array()
	var ids := PackedInt32Array()
	var flat := PackedFloat32Array()
	for fi in nf:
		var b := _face_biome[fi]
		if b != Biome.COLD_FOREST and b != Biome.ROCK:
			continue
		var pa := _vpos(_faces[fi * 3])
		var pb := _vpos(_faces[fi * 3 + 1])
		var pc := _vpos(_faces[fi * 3 + 2])
		var cen := (pa + pb + pc) / 3.0
		ids.append(fi)
		hs.append(cen.length() - radius + 4.0 * sin(fi * 1.618))   # ragged zone edges
		flat.append(absf((pb - pa).cross(pc - pa).normalized().dot(cen.normalized())))
	if ids.is_empty():
		return
	var sorted := hs.duplicate()
	sorted.sort()
	var forest_q := Tuning.num("terrain", "mountain_forest_share", 0.6)
	var meadow_q := Tuning.num("terrain", "alpine_meadow_share", 0.15)
	var tree_l := sorted[int(forest_q * (sorted.size() - 1))]
	var rock_l := sorted[int(minf(forest_q + meadow_q, 1.0) * (sorted.size() - 1))]
	for k in ids.size():
		var fi := ids[k]
		var h := hs[k]
		if h < tree_l:
			_face_biome[fi] = Biome.COLD_FOREST if (flat[k] > steep_rock or h < tree_l * 0.4) else Biome.ROCK
		elif h < rock_l:
			_face_biome[fi] = Biome.MEADOW if flat[k] > steep_rock else Biome.ROCK
		else:
			_face_biome[fi] = Biome.ROCK


## Which kind of forest grows on a face: 0 = none (open land), -1 = says nothing
## (water, bare rock patches). Where two kinds meet, the higher number makes room
## for the plains, so mountains keep their size and rainforest gives most.
func _forest_kind(fi: int) -> int:
	var b := int(_face_biome[fi])
	if is_river_face(fi):
		b = _face_bank[fi]
	match b:
		Biome.OCEAN, Biome.FRESH_WATER, Biome.ROCK:
			return -1
		Biome.COLD_FOREST:
			return 1
		Biome.FOREST:   # the cold ones are taiga, just like the mountain forest
			return 1 if _face_temp[fi] < Tuning.num("climate", "pine_forest_below_temperature", 0.3) else 2
		Biome.FUNGI:
			return 3
		Biome.CACTUS:
			return 4
		Biome.JUNGLE:
			return 5
	return 0


## Two kinds of forest never touch (Stef): a strip of open plains lies between
## them, with a wavy width. Faces edited by hand (their plants) are left alone.
func _make_plains() -> void:
	var widest := Tuning.num("plains", "max_width_m", 500.0)
	if widest <= 0.0:
		return
	var nv := _verts.size()
	var nf := _faces.size() / 3
	var edge := (_verts[_faces[0]] * radius).distance_to(_verts[_faces[1]] * radius)
	var lo := Tuning.num("plains", "min_width_m", 200.0) / edge
	var hi := maxf(widest / edge, lo)
	var kinds := PackedByteArray(); kinds.resize(nf)
	for fi in nf:
		if (fi & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(fi, nf)
		var b := int(_face_bank[fi]) if is_river_face(fi) else int(_face_biome[fi])
		# the whole mountain counts here, also its meadows and rock
		kinds[fi] = 1 if b == Biome.ROCK or b == Biome.MEADOW else maxi(_forest_kind(fi), 0)
	# The kinds that make room at each vertex where kinds meet, as bits (all but
	# the lowest one there).
	var givers := PackedByteArray(); givers.resize(nv)
	for v in nv:
		if (v & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
			await _pause(v, nv)
		var here := 0
		for j in range(_v_face_start[v], _v_face_start[v + 1]):
			here |= 1 << kinds[_v_faces[j]]
		here &= ~1   # open land
		givers[v] = here & (here - 1)
	var wave := _make_noise(seed_used + 41, radius / 900.0, 2)
	for kind in range(2, 6):
		var mark := PackedByteArray(); mark.resize(nv)
		for v in nv:
			mark[v] = (givers[v] >> kind) & 1
		var rings := await _rings_from(mark, ceili(hi) + 1)
		for fi in nf:
			if kinds[fi] != kind or _prop_edits.has(fi):
				continue
			var a := _faces[fi * 3]
			var b := _faces[fi * 3 + 1]
			var c := _faces[fi * 3 + 2]
			var away := (rings[a] + rings[b] + rings[c]) / 3.0
			if away > hi:
				continue
			var n := clampf(wave.get_noise_3dv((_verts[a] + _verts[b] + _verts[c]) / 3.0) * 1.2 + 0.5, 0.0, 1.0)
			if away <= lerpf(lo, hi, n):
				if is_river_face(fi):
					_face_bank[fi] = Biome.PLAINS
				else:
					_face_biome[fi] = Biome.PLAINS


## Does a forest end at this vertex (open land or another forest beside it)?
func _is_forest_edge(v: int) -> bool:
	if _vforest_edge[v] == 255:
		var first := -1
		_vforest_edge[v] = 0
		for j in range(_v_face_start[v], _v_face_start[v + 1]):
			var k := _forest_kind(_v_faces[j])
			if k < 0:
				continue
			if first >= 0 and k != first:
				_vforest_edge[v] = 1
				break
			first = k
	return _vforest_edge[v] == 1


func _forest_fade_rings() -> int:
	return clampi(roundi(Tuning.num("plains", "forest_fade_m", 300.0) / maxf(_macro_edge, 1.0)), 0, 8)


## How far into the forest a vertex lies: 0 at the edge .. 1 = full forest.
func _forest_depth(v: int) -> float:
	var most := _forest_fade_rings()
	if most == 0:
		return 1.0
	if _vforest_edge.size() != _verts.size():
		_vforest_edge.resize(_verts.size())
		_vforest_edge.fill(255)
		_vforest_depth.resize(_verts.size())
		_vforest_depth.fill(255)
	if _vforest_depth[v] == 255:
		_vforest_depth[v] = _count_forest_rings(v, most)
	return float(_vforest_depth[v]) / most


func _count_forest_rings(v: int, most: int) -> int:
	if _is_forest_edge(v):
		return 0
	var seen := {v: true}
	var front := PackedInt32Array([v])
	for ring in range(1, most):
		var nxt := PackedInt32Array()
		for u in front:
			for j in range(_v_face_start[u] * 2, _v_face_start[u + 1] * 2):
				var nb := _v_adj[j]
				if seen.has(nb):
					continue
				if _is_forest_edge(nb):
					return ring
				seen[nb] = true
				nxt.append(nb)
		front = nxt
	return most


## After land types changed on `faces`: finds the forest edges around them again
## and returns the other faces whose trees get thicker or thinner by it.
func _update_forest_edges(faces: PackedInt32Array) -> PackedInt32Array:
	if _vforest_edge.size() != _verts.size():
		return PackedInt32Array()
	var seen := {}
	var front := PackedInt32Array()
	for fi in faces:
		for k in 3:
			var v := _faces[fi * 3 + k]
			if not seen.has(v):
				seen[v] = true
				front.append(v)
	for v in front:
		_vforest_edge[v] = 255
	for _ring in _forest_fade_rings():
		var nxt := PackedInt32Array()
		for u in front:
			for j in range(_v_face_start[u] * 2, _v_face_start[u + 1] * 2):
				var nb := _v_adj[j]
				if not seen.has(nb):
					seen[nb] = true
					nxt.append(nb)
		front = nxt
	var out := {}
	for v: int in seen:
		var old := _vforest_depth[v]
		if old == 255:
			continue   # nobody has looked at the trees here yet
		_vforest_depth[v] = 255
		_forest_depth(v)
		if _vforest_depth[v] != old:
			for j in range(_v_face_start[v], _v_face_start[v + 1]):
				out[_v_faces[j]] = true
	return PackedInt32Array(out.keys())


## Vertex distance (in edges, capped at max_rings) to the nearest marked vertex.
func _rings_from(mark: PackedByteArray, max_rings: int) -> PackedByteArray:
	var nv := _verts.size()
	var out := PackedByteArray(); out.resize(nv); out.fill(255)
	var front := PackedInt32Array()
	for v in nv:
		if mark[v] == 1:
			out[v] = 0
			front.append(v)
	for ring in range(1, max_rings + 1):
		if Time.get_ticks_msec() - _last_yield > 40:
			await _pause(ring, max_rings)
		var nxt := PackedInt32Array()
		for v in front:
			for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2):
				var nb := _v_adj[j]
				if out[nb] == 255:
					out[nb] = ring
					nxt.append(nb)
		front = nxt
	return out


## Finds connected pieces of `biome` smaller than `min_area` and returns their faces.
func _drop_small_pieces(biome: int, area: PackedFloat32Array, min_area: float) -> PackedInt32Array:
	var nf := _faces.size() / 3
	var seen := PackedByteArray(); seen.resize(nf)
	var out := PackedInt32Array()
	var stack := PackedInt32Array()
	for f0 in nf:
		if seen[f0] == 1 or _face_biome[f0] != biome:
			continue
		var piece := PackedInt32Array()
		var a := 0.0
		seen[f0] = 1
		stack.append(f0)
		while not stack.is_empty():
			var f := stack[stack.size() - 1]
			stack.resize(stack.size() - 1)
			piece.append(f)
			a += area[f]
			for k in 3:
				var v := _faces[f * 3 + k]
				for j in range(_v_face_start[v], _v_face_start[v + 1]):
					var g := _v_faces[j]
					if seen[g] == 0 and _face_biome[g] == biome:
						seen[g] = 1
						stack.append(g)
		if a < min_area:
			out.append_array(piece)
	return out


## Connected land faces (sharing a vertex) get the same island id; water = -1.
func _label_islands() -> void:
	var nf := _faces.size() / 3
	_face_island = PackedInt32Array(); _face_island.resize(nf); _face_island.fill(-1)
	var next_id := 0
	var stack := PackedInt32Array()
	for f0 in nf:
		var b0 := _face_biome[f0]
		if _face_island[f0] != -1 or b0 == Biome.OCEAN or b0 == Biome.FRESH_WATER:
			continue
		_face_island[f0] = next_id
		stack.append(f0)
		while not stack.is_empty():
			var f := stack[stack.size() - 1]
			stack.resize(stack.size() - 1)
			for k in 3:
				var v := _faces[f * 3 + k]
				for j in range(_v_face_start[v], _v_face_start[v + 1]):
					var g := _v_faces[j]
					var bg := _face_biome[g]
					if _face_island[g] == -1 and bg != Biome.OCEAN and bg != Biome.FRESH_WATER:
						_face_island[g] = next_id
						stack.append(g)
		next_id += 1
	island_count = next_id


## Biomes that touch may differ by at most max_heat_step on the heat ladder
## (e.g. desert never right next to mountains). Offending hot faces step down
## to an in-between biome.
func _apply_heat_ladder() -> void:
	var step := Tuning.integer("climate", "max_heat_step", 2)
	var nv := _verts.size()
	heat_fixes = 0
	for _pass in 4:
		var changed := 0
		for v in nv:
			if (v & 4095) == 0 and Time.get_ticks_msec() - _last_yield > 40:
				await _pause(v, nv)
			var lo := 99
			for j in range(_v_face_start[v], _v_face_start[v + 1]):
				var h: int = BIOME_HEAT[_face_biome[_v_faces[j]]]
				if h >= 0:
					lo = mini(lo, h)
			if lo == 99:
				continue
			for j in range(_v_face_start[v], _v_face_start[v + 1]):
				var f := _v_faces[j]
				var b := int(_face_biome[f])
				var h: int = BIOME_HEAT[b]
				if h > lo + step:
					_face_biome[f] = STEP_DOWN[b]
					changed += 1
		heat_fixes += changed
		if changed == 0:
			break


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


static func _arrays_mesh(verts: PackedVector3Array, norms: PackedVector3Array, cols: PackedColorArray,
		uvs := PackedVector2Array()) -> ArrayMesh:
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_COLOR] = cols
	if not uvs.is_empty():
		arr[Mesh.ARRAY_TEX_UV] = uvs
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
	# Pull on everything that moves. Not the terrain layer: the ground and the
	# ~100k solid trees/rocks never move, and tracking them all as overlaps
	# overflows Jolt's pair cache (then nothing falls at all).
	area.collision_mask = 0xFFFFFFFF & ~TERRAIN_LAYER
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
	var depth := Tuning.num("rivers", "depth_m", 2.5)   # real rivers stay a few m deep, whatever the planet size
	var min_src := Tuning.num("rivers", "source_min_height_m", 18.0) * _height_k()
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed + 7
	var nv := _verts.size()
	var is_river := PackedByteArray(); is_river.resize(nv)
	var wlev := PackedFloat32Array(); wlev.resize(nv)
	_reset_river_data()
	# First the great range's rivers: from just below the snowy peaks, down to
	# the sea. Later ones join earlier ones, so they grow into river systems.
	var peak_count := Tuning.integer("mountain_continent", "rivers", 16)
	var sources := []
	if _vmajor.size() == nv:
		var cand := PackedInt32Array()
		for v in nv:
			if _vmajor[v] > 0.35 and _vert_elev[v] > min_src * 3.0:
				cand.append(v)
		var spacing := deg_to_rad(Tuning.num("mountain_continent", "river_spacing_deg", 1.2))
		var ptries := 0
		while sources.size() < peak_count and ptries < 4000 and cand.size() > 0:
			ptries += 1
			var v := cand[rng.randi() % cand.size()]
			var dv := _verts[v]
			var ok := true
			for s0 in sources:
				if _verts[s0].angle_to(dv) < spacing:
					ok = false
					break
			if ok:
				sources.append(v)
	peak_rivers = 0
	for src in sources:
		if Time.get_ticks_msec() - _last_yield > 40:
			await _pause(peak_rivers, peak_count)
		if is_river[src] == 0 and _carve_one_river(src, depth * 1.3, is_river, wlev, 10):
			peak_rivers += 1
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
		if b0 == Biome.ROCK or b0 == Biome.DESERT or b0 == Biome.CACTUS:
			continue
		if _carve_one_river(src, depth, is_river, wlev, 6):
			made += 1
	_apply_river_faces(is_river, wlev)


## Traces one river from vertex `src`. Returns false if it got nowhere.
func _carve_one_river(src: int, depth: float, is_river: PackedByteArray,
		wlev: PackedFloat32Array, min_len: int) -> bool:
	# "Fill the lowest spot first" search: the water always spills over the
	# lowest point of the basin it is in, so it finds a way out of pits and
	# high valleys. Stops at the sea or at another river (which it joins).
	var parent := {src: -1}
	var heap_e := PackedFloat32Array([_vert_elev[src]])
	var heap_v := PackedInt32Array([src])
	var reached := false
	var end_v := -1
	var expanded := 0
	while heap_v.size() > 0 and expanded < 80000:
		var cur := _heap_pop(heap_e, heap_v)
		expanded += 1
		if cur != src and (_vert_elev[cur] < 0.0 or is_river[cur] == 1):
			reached = true
			end_v = cur
			break
		for j in range(_v_face_start[cur] * 2, _v_face_start[cur + 1] * 2):
			var nb := _v_adj[j]
			if parent.has(nb):
				continue
			parent[nb] = cur
			_heap_push(heap_e, heap_v, _vert_elev[nb], nb)
	var path := PackedInt32Array()
	if reached:
		var v := end_v
		while v != -1:
			path.append(v)
			v = parent[v]
		path.reverse()
	if not reached or path.size() < min_len:
		return false
	var prev_bed := INF
	for k in path.size() - 1:  # the last vertex is the sea or another river
		var v := path[k]
		var b := minf(_vert_elev[v] - depth, prev_bed - 0.05)
		prev_bed = b
		if _vcarve.size() == _verts.size():
			_vcarve[v] = maxf(_vcarve[v], _vert_elev[v] - b)
		_vert_elev[v] = b
		wlev[v] = b + depth * 0.75
		is_river[v] = 1
	return true


static func _heap_push(he: PackedFloat32Array, hv: PackedInt32Array, e: float, v: int) -> void:
	he.append(e)
	hv.append(v)
	var i := he.size() - 1
	while i > 0:
		var p := (i - 1) >> 1
		if he[p] <= he[i]:
			break
		var te := he[p]; he[p] = he[i]; he[i] = te
		var tv := hv[p]; hv[p] = hv[i]; hv[i] = tv
		i = p


static func _heap_pop(he: PackedFloat32Array, hv: PackedInt32Array) -> int:
	var top := hv[0]
	var last := he.size() - 1
	he[0] = he[last]; hv[0] = hv[last]
	he.resize(last); hv.resize(last)
	var i := 0
	while true:
		var l := i * 2 + 1
		var r := l + 1
		var m := i
		if l < last and he[l] < he[m]: m = l
		if r < last and he[r] < he[m]: m = r
		if m == i:
			break
		var te := he[m]; he[m] = he[i]; he[i] = te
		var tv := hv[m]; hv[m] = hv[i]; hv[i] = tv
		i = m
	return top


func _apply_river_faces(is_river: PackedByteArray, wlev: PackedFloat32Array) -> void:
	var nf := _faces.size() / 3
	var n_river := 0
	if _face_bank.size() != nf or _vriv.size() != _verts.size():
		_reset_river_data()
	for v in is_river.size():
		if is_river[v] == 1:
			_vriv[v] = 1
	for fi in nf:
		# The lowest river spot of the face: a flat water plane any higher would
		# spill over the banks on steep stretches.
		var lvl := INF
		for k in 3:
			var v := _faces[fi * 3 + k]
			if is_river[v] == 1:
				lvl = minf(lvl, wlev[v])
		if lvl == INF:
			continue
		lvl = maxf(lvl, 0.0)
		if _face_wlevel[fi] == NO_WATER or _face_wlevel[fi] < lvl:
			if _face_wlevel[fi] == NO_WATER:
				n_river += 1
			_face_wlevel[fi] = lvl
			_face_wkind[fi] = 2
			if _face_biome[fi] != Biome.OCEAN and _face_biome[fi] != Biome.FRESH_WATER:
				_face_bank[fi] = _face_biome[fi]   # the river cuts a channel through this land
				_face_biome[fi] = Biome.FRESH_WATER
	river_share += float(n_river) / nf


func _reset_river_data() -> void:
	_vforest_edge = PackedByteArray()
	_vforest_depth = PackedByteArray()
	_face_oasis = PackedByteArray(); _face_oasis.resize(_faces.size() / 3)
	_face_bank = PackedByteArray(); _face_bank.resize(_faces.size() / 3); _face_bank.fill(255)
	_vriv = PackedByteArray(); _vriv.resize(_verts.size())
	_vcarve = PackedFloat32Array(); _vcarve.resize(_verts.size())


## A face a river runs through: water only in a narrow channel, land around it.
func is_river_face(fi: int) -> bool:
	return fi < _face_bank.size() and _face_bank[fi] != 255 and _face_biome[fi] == Biome.FRESH_WATER


## 0 inside a river channel, 1 on dry land beside it (smooth over the banks).
## x = unit direction of a point in face fi.
func river_t(fi: int, x: Vector3, bank := -1.0) -> float:
	return smoothstep(_riv_w, _riv_w + (_riv_bank if bank < 0.0 else bank), river_near(fi, x).x)


## Height (m above sea) of a river's water at a point of river face fi: it runs
## downhill along the centre line instead of lying flat over the face.
func river_level(fi: int, x: Vector3) -> float:
	return river_near(fi, x).y + _riv_water


## How much of a flood gets this far (m) from the middle of a river: all of it on the
## low land near the banks, nothing at the edge of the river's faces, so the water
## slopes away into the ground instead of ending in a wall.
func flood_share(distance: float) -> float:
	return 1.0 - smoothstep(_macro_edge * 0.35, _macro_edge * 0.7, distance)


## Distance (m) from a point of face fi to the nearest river centre line, and the
## river bed height (m) at that nearest spot.
func river_near(fi: int, x: Vector3) -> Vector2:
	var p := x * radius
	var best := INF
	var bed := 0.0
	for k in 3:
		var v := _faces[fi * 3 + k]
		if _vriv[v] == 0:
			continue
		var a := _verts[v] * radius
		var dv := p.distance_to(a)
		if dv < best:
			best = dv
			bed = _vert_elev[v]
		for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2):
			var nb := _v_adj[j]
			if _vriv[nb] == 1:
				var bb := _verts[nb] * radius
				var ab := bb - a
				var q := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 0.0001), 0.0, 1.0)
				var d := p.distance_to(a + ab * q)
				if d < best:
					best = d
					bed = lerpf(_vert_elev[v], _vert_elev[nb], q)
	return Vector2(best, bed)


# ---------------------------------------------------------------- terrain chunks

# ---------------------------------------------------------------- oases

## Digs a few small fresh-water pools in the dry middle of the desert. Each pool is
## one lowered vertex; the faces around it hold still water (a lake above the sea),
## and get palms and green ground near the water (see oasis_green). Picked from the
## seed, on untouched flat desert only, so a world saved earlier can get them too.
func _place_oases() -> void:
	_face_oasis = PackedByteArray(); _face_oasis.resize(_faces.size() / 3)
	var count := Tuning.integer("oasis", "count", 8)
	if count <= 0 or _desert_centre == Vector3.ZERO:
		return
	var reach := cos(deg_to_rad(Tuning.num("desert", "continent_radius_deg", 21.0)))
	var spots := PackedInt32Array()
	for v in _verts.size():
		if _verts[v].dot(_desert_centre) > reach and _oasis_fits(v):
			spots.append(v)
	if spots.is_empty():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(seed_used * 31 + 77)
	var edge := (_verts[_faces[0]] * radius).distance_to(_verts[_faces[1]] * radius)
	var drop := Tuning.num("oasis", "basin_m", 6.0) * edge / 103.0
	var made := PackedInt32Array()
	for _n in count:
		# The best of some random spots: the one farthest from the other oases.
		var best := -1
		var best_gap := edge * 8.0
		for _try in 16:
			var v := spots[rng.randi() % spots.size()]
			var gap := INF
			for o in made:
				gap = minf(gap, _verts[v].distance_to(_verts[o]) * radius)
			if gap > best_gap:
				best_gap = gap
				best = v
		if best < 0:
			break
		made.append(best)
		_dig_oasis(best, drop, rng)


## Is everything within two faces of this vertex dry, flat, untouched desert?
func _oasis_fits(v: int) -> bool:
	var lo := INF
	var hi := -INF
	for j in range(_v_face_start[v], _v_face_start[v + 1]):
		for k in 3:
			var ring := _faces[_v_faces[j] * 3 + k]
			for q in range(_v_face_start[ring], _v_face_start[ring + 1]):
				var f := _v_faces[q]
				if _face_biome[f] != Biome.DESERT or _face_wlevel[f] != NO_WATER or _prop_edits.has(f):
					return false
			lo = minf(lo, _vert_elev[ring])
			hi = maxf(hi, _vert_elev[ring])
	return lo > 9.0 and hi - lo < 5.0   # (well above any tide)


func _dig_oasis(v: int, drop: float, rng: RandomNumberGenerator) -> void:
	var base := _vert_elev[v]
	var level := base - drop * rng.randf_range(0.58, 0.75)   # how full = how big the pool is
	_vert_elev[v] = base - drop
	for j in range(_v_face_start[v], _v_face_start[v + 1]):
		var f := _v_faces[j]
		_face_wlevel[f] = level
		_face_wkind[f] = 2
		for k in 3:
			var c := _faces[f * 3 + k]
			if c == v:
				_face_oasis[f] = k + 1
			else:
				# The rim always stands clear of the water.
				_vert_elev[c] = clampf(_vert_elev[c], base - drop * 0.12, base + drop * 0.3)


## How much of an oasis point is green: 1 at the water, 0 out in the sand.
## `h` = ground height there (m above sea).
func oasis_green(fi: int, h: float) -> float:
	if _face_oasis[fi] == 0:
		return 0.0
	return 1.0 - smoothstep(1.3, 3.0, h - _face_wlevel[fi])


## Oasis plants: palms, ferns and berry bushes, thickest at the water.
func _scatter_oasis(fi: int, rng: RandomNumberGenerator, mult: float, trees_only: bool) -> void:
	var a := _verts[_faces[fi * 3]]
	var b := _verts[_faces[fi * 3 + 1]]
	var c := _verts[_faces[fi * 3 + 2]]
	var area_m2 := (b - a).cross(c - a).length() * 0.5 * radius * radius
	var dark := Tuning.num("props", "foliage_darkness", 0.9)
	for rule in [["jungle", Tuning.num("oasis", "palms", 1.0)], ["fern", Tuning.num("oasis", "ferns", 1.2)],
			["bush", Tuning.num("oasis", "bushes", 0.5)]]:
		var pname: String = rule[0]
		if trees_only and pname != "jungle":
			continue
		var t := PROP_TYPES.find(pname)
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
			var w := Vector3(1.0 - u - v, u, v)
			var h := fine_height(fi, w, (a * w.x + b * w.y + c * w.z).normalized())
			if h < _face_wlevel[fi] + 0.3 or rng.randf() > oasis_green(fi, h):
				continue   # in the pool, or out in the sand
			var sc := rng.randf_range(0.7, 1.2) * (1.15 if trees_only else 1.0)
			_prop_type.append(t)
			_prop_face.append(fi)
			_prop_data.append_array(PackedFloat32Array([u, v, rng.randf() * TAU, rng.randf_range(-0.06, 0.06), sc,
					rng.randf_range(0.9, 1.1) * dark, rng.randf_range(0.92, 1.08) * dark, rng.randf_range(0.85, 1.05) * dark]))


func _face_color(fi: int, a: Vector3, b: Vector3, c: Vector3, snow_h: float) -> Color:
	var fb := int(_face_biome[fi])
	var col := _face_base_color(fi)
	# Darker steep slopes, snow on the highest rock, tiny fixed random shade.
	var up := ((a + b + c) / 3.0).normalized()
	var steep := 1.0 - absf((b - a).cross(c - a).normalized().dot(up))
	col = col.darkened(clampf(steep * 0.6, 0.0, 0.35))
	var h := ((a + b + c) / 3.0).length() - radius
	if (fb == Biome.ROCK) and h > snow_h:
		col = SNOW_COLOR
	var shade := 0.95 + 0.1 * fposmod(sin(fi * 12.9898) * 43758.5453, 1.0)
	col = col * shade
	col.a = 1.0
	return col


## Ground colour of a face from its biome, climate and height (no shading).
func _face_base_color(fi: int) -> Color:
	var fb := int(_face_biome[fi])
	if is_river_face(fi):
		fb = _face_bank[fi]   # land colour; the channel itself is darkened in fine_color
	var col: Color = GROUND_COLORS[fb]
	var h := (_vert_elev[_faces[fi * 3]] + _vert_elev[_faces[fi * 3 + 1]] + _vert_elev[_faces[fi * 3 + 2]]) / 3.0
	if fb == Biome.GRASS and h < 0.8 * _height_k():
		col = SAND_COLOR   # beaches
	elif fb == Biome.GRASS or fb == Biome.FOREST:
		var t := _face_temp[fi]
		if t < 0.45:
			col = col.lerp(Color(0.42, 0.52, 0.40), clampf((0.45 - t) * 1.6, 0.0, 0.6))
		elif t > 0.85:
			col = col.lerp(Color(0.62, 0.62, 0.30), clampf((t - 0.85) * 1.6, 0.0, 0.4))
	if _volcano_dir != Vector3.ZERO and fb != Biome.VOLCANO and fb != Biome.OCEAN:
		var c := (_verts[_faces[fi * 3]] + _verts[_faces[fi * 3 + 1]] + _verts[_faces[fi * 3 + 2]])
		var rich := volcanic_soil(c)
		if rich > 0.0:
			col = col.lerp(RICH_SOIL, rich * 0.6)
	col.a = 1.0
	return col


## Water triangles of macro faces f0..f1 (seas, lakes, rivers, and the beaches and
## lake shores that tide and rain can flood), or null if there is none.
## UV.x = how little a corner rises with the rain (0 = all the way).
func _water_mesh(f0: int, f1: int, fine: Dictionary = {}) -> ArrayMesh:
	var wv := PackedVector3Array()
	var wn := PackedVector3Array()
	var wc := PackedColorArray()
	var wu := PackedVector2Array()
	var wused := 0
	for fi in range(f0, f1):
		var wl := _face_wlevel[fi]
		if wl == NO_WATER and _tide_reach[fi] == 1:
			wl = 0.0  # hidden under the beach until the tide lifts it
		if wl == NO_WATER and _lake_shore.has(fi):
			# Hidden under the shore until rain lifts the lake.
			var lake: float = _lake_shore[fi]
			var p := [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
			wv.resize(wused + 3); wn.resize(wused + 3); wc.resize(wused + 3); wu.resize(wused + 3)
			for k in 3:
				var v := _faces[fi * 3 + k]
				p[k] = _verts[v] * (radius + lake - (0.0 if _on_lake(v, lake) else SHORE_DIP))
			_put_tri(wv, wn, wc, wused, p[0], p[1], p[2], FRESH_COLOR)
			for k in 3:
				wu[wused + k].x = clampf((radius + lake - wv[wused + k].length()) / SHORE_DIP, 0.0, 1.0)
			wused += 3
			continue
		if wl == NO_WATER or is_river_face(fi):
			continue   # (rivers get thin water of their own: see _far_river_mesh and TerrainLOD)
		var r := radius + wl
		wv.resize(wused + 3); wn.resize(wused + 3); wc.resize(wused + 3); wu.resize(wused + 3)
		_put_tri(wv, wn, wc, wused, _verts[_faces[fi * 3]] * r, _verts[_faces[fi * 3 + 1]] * r,
				_verts[_faces[fi * 3 + 2]] * r, FRESH_COLOR if _face_wkind[fi] == 2 else OCEAN_COLOR)
		if _face_wkind[fi] != 2:
			# Shallow sea is bright turquoise, deep sea blue (per corner, so it blends).
			for j in 3:
				var v := _faces[fi * 3 + j]
				for q in 3:
					if wv[wused + q] == _verts[v] * r:
						wc[wused + q] = _sea_color(wl - _vert_elev[v])
		wused += 3
	if wused == 0:
		return null
	return _arrays_mesh(wv, wn, wc, wu)


## River water seen from far away, for faces f0..f1 that have no fine tile: a thin
## ribbon along each river (as wide as the real channel, not a whole 100 m face),
## plus a sheet hidden just under the ground that a flood lifts up near the river.
func _far_river_mesh(f0: int, f1: int, fine: Dictionary = {}) -> ArrayMesh:
	var wv := PackedVector3Array()
	var wn := PackedVector3Array()
	var wc := PackedColorArray()
	var wu := PackedVector2Array()
	var half := _riv_w
	for fi in range(f0, f1):
		if fine.has(fi) or not is_river_face(fi) or _face_wlevel[fi] == NO_WATER:
			continue
		# Flood sheet: SHEET_DIP under the ground, rising only near the river.
		var p := [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]
		var share := [0.0, 0.0, 0.0]
		for k in 3:
			var v := _faces[fi * 3 + k]
			p[k] = _verts[v] * (radius + _vert_elev[v] - SHEET_DIP)
			share[k] = flood_share(river_near(fi, _verts[v]).x)
		var o := wv.size()
		wv.resize(o + 3); wn.resize(o + 3); wc.resize(o + 3)
		_put_tri(wv, wn, wc, o, p[0], p[1], p[2], FRESH_COLOR)
		for j in 3:   # (_put_tri may have swapped corners)
			wu.append(Vector2(1.0 - share[p.find(wv[o + j])], 0.0))
		# Ribbons along the river edges this face owns (each edge is drawn once).
		for k in 3:
			var a := _faces[fi * 3 + k]
			var b := _faces[fi * 3 + (k + 1) % 3]
			if _vriv[a] == 0 or _vriv[b] == 0 or _edge_owner(a, b) != fi:
				continue
			var up := (_verts[a] + _verts[b]).normalized()
			var pa := _verts[a] * (radius + maxf(_vert_elev[a] + _riv_water, 0.0))
			var pb := _verts[b] * (radius + maxf(_vert_elev[b] + _riv_water, 0.0))
			var along := (pb - pa).normalized()
			var side := along.cross(up).normalized() * half
			pa -= along * half   # a little longer, so bends have no gaps
			pb += along * half
			var q := [pa - side, pa + side, pb + side, pb - side]
			for tri in [[0, 1, 2], [0, 2, 3]]:
				o = wv.size()
				wv.resize(o + 3); wn.resize(o + 3); wc.resize(o + 3)
				_put_tri(wv, wn, wc, o, q[tri[0]], q[tri[1]], q[tri[2]], FRESH_COLOR)
				wu.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	if wv.is_empty():
		return null
	return _arrays_mesh(wv, wn, wc, wu)


## The lower-numbered of the two faces that share edge a-b.
func _edge_owner(a: int, b: int) -> int:
	var best := 1 << 30
	for j in range(_v_face_start[a], _v_face_start[a + 1]):
		var f := _v_faces[j]
		if _faces[f * 3] == b or _faces[f * 3 + 1] == b or _faces[f * 3 + 2] == b:
			best = mini(best, f)
	return best


## Sea colour over water `depth` m deep.
func _sea_color(depth: float) -> Color:
	var k := _height_k()
	return SHALLOW_COLOR.lerp(OCEAN_COLOR, smoothstep(1.0 * k, Tuning.num("surface", "deep_sea_m", 7.0) * k, depth))


## Called by the sky every frame: where the moons and the star pull the sea.
func set_tide(tides: Array[Vector4]) -> void:
	if _water_material:
		_water_material.set_shader_parameter("tide", tides)
	if _glow_material and not tides.is_empty():
		var st := tides[tides.size() - 1]   # the last one is the star
		_glow_material.set_shader_parameter("star_dir", Vector3(st.x, st.y, st.z))


## Finds the beaches: dry faces low enough for the highest tide AND connected to
## the sea. They get a water triangle too, so the sea can come in over them.
func _find_tide_reach() -> void:
	_max_tide = SkySystem.max_tide()
	_tide_reach = PackedByteArray()
	_tide_reach.resize(_face_wlevel.size())
	var todo := PackedInt32Array()
	_lake_shore.clear()
	for fi in _face_wlevel.size():
		if _face_wlevel[fi] == 0.0:
			todo.append(fi)
		elif _is_lake(fi):
			_mark_shore(fi)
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
	for fi in faces:
		_lake_shore.erase(fi)
		for k in 3:
			var v := _faces[fi * 3 + k]
			for j in range(_v_face_start[v], _v_face_start[v + 1]):
				if _is_lake(_v_faces[j]):
					_mark_shore(_v_faces[j])


const SHORE_DIP := 2.5   # how far (m) hidden shore water slopes down, away from the lake

## Flat water above the sea that is not a river.
func _is_lake(fi: int) -> bool:
	return _face_wlevel[fi] != NO_WATER and _face_wlevel[fi] > 0.05 and not is_river_face(fi)


## Is this corner on the edge of a lake that stands at this height?
func _on_lake(v: int, level: float) -> bool:
	for j in range(_v_face_start[v], _v_face_start[v + 1]):
		if _is_lake(_v_faces[j]) and absf(_face_wlevel[_v_faces[j]] - level) < 0.01:
			return true
	return false


## The dry faces around a lake face: a flood can lift the lake over them.
func _mark_shore(lake: int) -> void:
	for k in 3:
		var v := _faces[lake * 3 + k]
		for j in range(_v_face_start[v], _v_face_start[v + 1]):
			var f := _v_faces[j]
			if _face_wlevel[f] == NO_WATER and _tide_reach[f] == 0:
				_lake_shore[f] = maxf(_lake_shore.get(f, 0.0), _face_wlevel[lake])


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
		# Taiga: narrow dark spruce, some pine, pale birch patches, mossy rocks.
		Biome.COLD_FOREST: [["spruce", Tuning.num("props", "taiga_spruces", 1.6), true],
				["pine", Tuning.num("props", "mountain_pines", 0.2), true],
				["birch", Tuning.num("props", "taiga_birches", 0.15), true],
				["moss", Tuning.num("props", "taiga_moss", 0.1), false],
				["rock", Tuning.num("props", "mountain_rocks", 0.04), false]],
		Biome.MEADOW: [["moss", Tuning.num("props", "meadow_moss", 0.12), false],
				["bush", Tuning.num("props", "meadow_bushes", 0.04), true],
				["rock", Tuning.num("props", "meadow_rocks", 0.07), false]],
		# Open grassland between forests: no trees at all, only grass (see
		# DetailScatter), a few berry bushes and stones.
		Biome.PLAINS: [["bush", Tuning.num("props", "plains_bushes", 0.06), true],
				["rock", Tuning.num("props", "plains_rocks", 0.02), false]],
		Biome.ROCK: [["rock", Tuning.num("props", "rock_rocks", 0.3), false]],
		Biome.GRASS: [["bush", Tuning.num("props", "coast_bushes", 0.25), true],
				["jungle", Tuning.num("props", "coast_palms", 0.02), true],
				["rock", Tuning.num("props", "coast_rocks", 0.02), false]],
		# Iceland-style: treeless rolling moss and grass, scattered rocks.
		Biome.ICE: [["moss", Tuning.num("props", "tundra_moss", 0.5), false],
				["bush", Tuning.num("props", "tundra_bushes", 0.04), true],
				["rock", Tuning.num("props", "tundra_rocks", 0.08), false]],
		Biome.DESERT: [["cactus", Tuning.num("props", "desert_cacti", 0.03), true],
				["rock", Tuning.num("props", "desert_rocks", 0.04), false]],
		# Amazon layers: emergent giants > canopy > understorey > ferns + logs.
		Biome.JUNGLE: [["emergent", Tuning.num("props", "rainforest_giants", 0.08), true],
				["jungle", Tuning.num("props", "rainforest_trees", 1.5), true],
				["fern", Tuning.num("props", "rainforest_ferns", 0.8), false],
				["log", Tuning.num("props", "rainforest_logs", 0.03), true],
				["tree", Tuning.num("props", "rainforest_small_trees", 0.3), true],
				["bush", Tuning.num("props", "rainforest_bushes", 0.5), true]],
		Biome.CACTUS: [["cactus", Tuning.num("props", "cactus_forest_cacti", 1.0), true],
				["bush", Tuning.num("props", "cactus_forest_bushes", 0.3), true],
				["rock", Tuning.num("props", "cactus_forest_rocks", 0.03), false]],
		Biome.FUNGI: [["fungus", Tuning.num("props", "fungi_giants", 0.45), true],
				["bush", Tuning.num("props", "fungi_bushes", 0.1), true]],
		# The volcano: bare basalt and ash with patches of black obsidian glass.
		Biome.VOLCANO: [["obsidian", Tuning.num("volcano", "obsidian", 0.8), false],
				["rock", Tuning.num("volcano", "rocks", 0.12), false]],
		# Shallow seas: corals in the sunny shallows, kelp a bit deeper.
		Biome.OCEAN: [["coral", Tuning.num("props", "corals", 0.12), false],
				["kelp", Tuning.num("props", "kelp", 0.1), false]],
	}
	return _rules_cache


func _clear_props_data() -> void:
	_prop_type = PackedByteArray()
	_prop_face = PackedInt32Array()
	_prop_data = PackedFloat32Array()


## Adds props to one face following its biome's rules (`mult` scales density).
func _scatter_on_face(fi: int, rng: RandomNumberGenerator, mult: float, trees_only := false) -> void:
	if _face_oasis[fi] > 0:
		_scatter_oasis(fi, rng, mult, trees_only)
		return
	var b := int(_face_biome[fi])
	var river := is_river_face(fi)
	if river:
		b = _face_bank[fi]   # plants grow on the banks, not in the channel
	var under_water := _face_wlevel[fi] != NO_WATER and not river
	if under_water and b != Biome.OCEAN:
		return
	var rules := _rules()
	if not rules.has(b):
		return
	var pa := _vpos(_faces[fi * 3])
	var pb := _vpos(_faces[fi * 3 + 1])
	var pc := _vpos(_faces[fi * 3 + 2])
	var depth := 0.0
	if under_water:
		depth = _face_wlevel[fi] - (((pa + pb + pc) / 3.0).length() - radius)
	var cross := (pb - pa).cross(pc - pa)
	var area_m2 := cross.length() * 0.5
	var flatness := absf(cross.normalized().dot(((pa + pb + pc) / 3.0).normalized()))
	var boreal_temp := Tuning.num("climate", "pine_forest_below_temperature", 0.3)
	var dark := Tuning.num("props", "foliage_darkness", 0.9)
	var isl := _island_look(fi)
	for rule in rules[b]:
		if rule[2] and flatness < 0.8:
			continue
		var pname: String = rule[0]
		if trees_only and not _meshes.has(pname + "_far") and pname != "tree":
			continue
		if pname == "coral" and (depth < 0.8 or depth > 7.0):
			continue
		if pname == "kelp" and (depth < 3.0 or depth > 22.0):
			continue
		if b == Biome.FOREST and pname == "tree" and _face_temp[fi] < boreal_temp:
			# Cold forest = taiga: spruce, with pale birch in patches.
			var cen := (pa + pb + pc) / 3.0 * 0.02
			pname = "birch" if sin(cen.x) * sin(cen.y * 1.3) * sin(cen.z * 0.8) > 0.35 else "spruce"
		var t := PROP_TYPES.find(pname)
		var dens: float = rule[1]
		if pname == "obsidian":
			var cp := (pa + pb + pc) * 0.04
			if sin(cp.x) * sin(cp.y * 1.2) * sin(cp.z * 0.9) < 0.1:
				continue   # obsidian lies in patches
		elif rule[2] and _volcano_dir != Vector3.ZERO:
			dens *= 1.0 + Tuning.num("volcano", "rich_soil_extra_plants", 0.6) * volcanic_soil(pa)
		var expected: float = area_m2 * dens * mult / 100.0
		var n := int(expected)
		if rng.randf() < expected - n:
			n += 1
		for _k in n:
			var u := rng.randf()
			var v := rng.randf()
			if u + v > 1.0:
				u = 1.0 - u
				v = 1.0 - v
			var sc := rng.randf_range(0.7, 1.3)
			var col := Color(rng.randf_range(0.85, 1.1), rng.randf_range(0.88, 1.08), rng.randf_range(0.85, 1.05))
			if river:
				var x := (pa * (1.0 - u - v) + pb * u + pc * v).normalized()
				if river_t(fi, x) < 0.95:
					continue
			if pname == "kelp":
				sc = clampf(depth * rng.randf_range(0.55, 0.9) / 4.0, 0.4, 3.0)  # stays under the surface
			elif pname == "coral":
				col = CORAL_COLORS[rng.randi() % CORAL_COLORS.size()] * rng.randf_range(0.85, 1.1)
			elif pname == "fungus":
				col = FUNGUS_COLORS[(isl[3] + rng.randi() % 2) % FUNGUS_COLORS.size()] * rng.randf_range(0.85, 1.1)
				sc = rng.randf_range(0.45, 1.35)
			if PLANTS.has(t) and pname != "fungus" and pname != "birch":
				col = Color(col.r * isl[0] * dark, col.g * isl[1] * dark, col.b * isl[2] * dark)
			if t <= 2 or pname == "cactus":
				sc *= isl[4]
			if trees_only:
				sc *= 1.15   # the few far trees stand in for many
			_prop_type.append(t)
			_prop_face.append(fi)
			_prop_data.append_array(PackedFloat32Array([u, v, rng.randf() * TAU,
					rng.randf_range(-0.06, 0.06) * isl[5], sc, col.r, col.g, col.b]))


const CORAL_COLORS := [Color(0.95, 0.45, 0.55), Color(1.0, 0.62, 0.30), Color(0.70, 0.45, 0.85),
		Color(0.95, 0.85, 0.40), Color(0.40, 0.80, 0.75)]
const FUNGUS_COLORS := [Color(0.66, 0.34, 0.90), Color(0.80, 0.40, 0.82), Color(0.50, 0.30, 0.86),
		Color(0.92, 0.42, 0.38)]   # purples, and now and then an orange-red one


## Every island gets its own look (Hestia: each island its own strange trees):
## [r, g, b tint, fungus colour index, plant size, lean]. Same island = same look.
func _island_look(fi: int) -> Array:
	if _face_island.size() != _face_biome.size():
		_label_islands()
	var id := _face_island[fi]
	if id < 0:
		return [1.0, 1.0, 1.0, 0, 1.0, 1.0]
	var h := hash(id * 7919 + seed_used)
	var k := Tuning.num("props", "island_variety", 1.0)
	var f := func(shift: int) -> float: return float((h >> shift) & 255) / 255.0
	return [1.0 + k * (f.call(0) - 0.5) * 0.35, 1.0 + k * (f.call(8) - 0.5) * 0.2,
			1.0 + k * (f.call(16) - 0.5) * 0.45, (h >> 24) & 3,
			1.0 + k * (f.call(4) - 0.5) * 0.5, 1.0 + k * f.call(12) * 2.5]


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


## Props near a point (trees, rocks, ferns...), grown on demand. For code that
## adds life near agents (e.g. physics vines on jungle trees).
## Each entry: {"type": "jungle", "xf": Transform3D (planet space), "index": id}.
## `types` = only these prop names (empty = all).
func props_near(pos: Vector3, r: float, types: Array = []) -> Array:
	if building or props == null:
		return []
	var out := props.props_near(pos, r, types)
	if life and not life.plants.is_empty():
		out.append_array(life.near(pos, r, types))
	return out


## Grows the props of one macro face from its hash (the same every time), then
## applies the hand edits. far = only trees, thinned out, for the far view.
## `thinned` = false: before the forest edge thins the trees out (removed props are
## remembered by their place in that full list).
func _grow_face_props(fi: int, far: bool, thinned := true) -> Array:
	var keep_t := _prop_type
	var keep_f := _prop_face
	var keep_d := _prop_data
	_prop_type = PackedByteArray()
	_prop_face = PackedInt32Array()
	_prop_data = PackedFloat32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(fi * 7919 + seed_used * 104729 + (13 if far else 0))
	var thin := float(maxi(1, Tuning.integer("props", "far_keep_every", 6)))
	_scatter_on_face(fi, rng, 1.0 / thin if far else 1.0, far)
	var types := _prop_type
	var data := _prop_data
	_prop_type = keep_t
	_prop_face = keep_f
	_prop_data = keep_d
	var e: Dictionary = {} if far else _prop_edits.get(fi, {})
	var gone: PackedInt32Array = e.get("removed", PackedInt32Array())
	if thinned:
		gone = gone + _thin_forest_edge(fi, types, data)
	if not gone.is_empty():
		var out := {}
		for k in gone:
			out[k] = true
		var t2 := PackedByteArray()
		var d2 := PackedFloat32Array()
		for k in types.size():
			if not out.has(k):
				t2.append(types[k])
				d2.append_array(data.slice(k * 8, k * 8 + 8))
		types = t2
		data = d2
	if not e.is_empty():
		types.append_array(e.get("add_t", PackedByteArray()))
		data.append_array(e.get("add_d", PackedFloat32Array()))
	# Plants that died keep their number (the species of the others follow from it), with size 0.
	if thinned and not far and _gaps.has(fi):
		for k in _gaps[fi]:
			if k < types.size():
				data[k * 8 + 4] = 0.0
	return [types, data]


## Forests stop gradually: near their edge fewer and fewer trees stand, in loose
## clumps, and the last ones are smaller. Returns which props of the face are left
## out and shrinks the others in `data`. Bushes (food) and stones stay.
func _thin_forest_edge(fi: int, types: PackedByteArray, data: PackedFloat32Array) -> PackedInt32Array:
	var gone := PackedInt32Array()
	if types.is_empty() or _face_oasis[fi] > 0 or _forest_kind(fi) <= 0:
		return gone
	var ia := _faces[fi * 3]
	var ib := _faces[fi * 3 + 1]
	var ic := _faces[fi * 3 + 2]
	var da := _forest_depth(ia)
	var db := _forest_depth(ib)
	var dc := _forest_depth(ic)
	if minf(da, minf(db, dc)) >= 1.0:
		return gone
	for k in types.size():
		if not EDGE_THINNED.has(PROP_TYPES[types[k]]):
			continue
		var u := data[k * 8]
		var v := data[k * 8 + 1]
		var deep := da * (1.0 - u - v) + db * u + dc * v
		var x := (_verts[ia] * (1.0 - u - v) + _verts[ib] * u + _verts[ic] * v).normalized() * radius
		var chance := deep + _dn.get_noise_3dv(x) * 2.0 * deep * (1.0 - deep)
		if float(hash(fi * 4096 + k + seed_used * 13) & 1023) / 1024.0 >= chance:
			gone.append(k)
		else:
			data[k * 8 + 4] *= lerpf(0.6, 1.0, smoothstep(0.0, 0.6, deep))
	return gone


## For tools that want "all the props" (the phone export): fills the old flat
## prop lists with the props of every `every`-th macro face (edits included).
func sample_props(every: int) -> void:
	_clear_props_data()
	for fi in range(0, _faces.size() / 3, maxi(1, every)):
		var fp := _grow_face_props(fi, false)
		var tp: PackedByteArray = fp[0]
		for k in tp.size():
			_prop_type.append(tp[k])
			_prop_face.append(fi)
		_prop_data.append_array(fp[1])


## Roughly how many props the whole planet grows (from a sample of faces).
func estimate_prop_total() -> int:
	var nf := _faces.size() / 3
	var step := maxi(1, nf / 2000)
	var n := 0
	var faces := 0
	for fi in range(0, nf, step):
		n += (_grow_face_props(fi, false)[0] as PackedByteArray).size()
		faces += 1
	return int(float(n) / maxi(faces, 1) * nf)


## Where prop k of a face's prop list stands (on the fine ground).
func _face_prop_xf(fi: int, data: PackedFloat32Array, k: int, ti: int, tree_scale: float) -> Transform3D:
	var u := data[k * 8]
	var v := data[k * 8 + 1]
	var w := Vector3(1.0 - u - v, u, v)
	var d := (_verts[_faces[fi * 3]] * w.x + _verts[_faces[fi * 3 + 1]] * w.y + _verts[_faces[fi * 3 + 2]] * w.z).normalized()
	var pos := d * (radius + fine_height(fi, w, d))
	var side := d.cross(Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT).normalized()
	var basis := Basis(side, d, side.cross(d)).rotated(d, data[k * 8 + 2])
	basis = basis.rotated(side, data[k * 8 + 3])  # slight lean
	var s := data[k * 8 + 4]
	if ti <= 2 or ti == 9 or ti == 12 or ti == 13:  # trees
		s *= tree_scale
	return Transform3D(basis.scaled_local(Vector3(s, s, s)), pos - d * 0.15)


## Collision shape for a prop: [Shape3D, Transform3D in planet space] or [].
## Trunks and cacti are cylinders, rocks and logs boxes, bushes and ferns none.
func _prop_shape(ti: int, xf: Transform3D, species := "") -> Array:
	var info := _collider_for(ti, species)
	if info.is_empty():
		return []
	var b := xf.basis.orthonormalized()
	var q := snappedf(xf.basis.get_scale().x, 0.05)
	var key := "%d:%s:%.2f" % [ti, species, q]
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
	return [shape, Transform3D(b, centre)]


func _collider_for(t: int, species := "") -> Dictionary:
	var ckey: Variant = species if species != "" else t
	if _collider_info.has(ckey):
		return _collider_info[ckey]
	var pname: String = PROP_TYPES[t]
	var info := {}
	var mesh: Mesh = _meshes.get(pname) if species == "" else PlantModels.mesh(species, "summer")
	if mesh and not ["bush", "coral", "kelp", "fern", "moss"].has(pname):
		var verts := PackedVector3Array()
		for si in mesh.get_surface_count():
			verts.append_array(mesh.surface_get_arrays(si)[Mesh.ARRAY_VERTEX])
		var aabb := mesh.get_aabb()
		if pname == "rock" or pname == "log" or pname == "obsidian":
			info = {"kind": "box", "size": aabb.size * 0.85, "centre": aabb.get_center()}
		else:
			# Trunk: widest point of the mesh in the bottom metre.
			var r := 0.0
			for v in verts:
				if v.y < 1.0:
					r = maxf(r, Vector2(v.x, v.z).length())
			info = {"kind": "cyl", "r": clampf(r, 0.06, 0.6), "h": clampf(aabb.end.y, 1.0, 4.0)}
	_collider_info[ckey] = info
	return info


# ------------------------------------------------------------- Blender plants

func _plants_on() -> bool:
	if _use_plants < 0:
		_use_plants = 1 if Tuning.integer("props", "blender_plants", 1) == 1 and not PlantModels.info().is_empty() else 0
	return _use_plants == 1


## The Blender plant standing for prop k of face fi (type ti, `data` = the face's
## prop list), or "" for the built-in model. The same every time: picked from a
## hash. Plants of one kind grow in groves that fade into each other: each corner
## of a face has its own mix of plants, and a prop follows a near corner more often.
func prop_species(fi: int, k: int, ti: int, data: PackedFloat32Array) -> String:
	if not _plants_on():
		return ""
	var oasis: bool = _face_oasis[fi] > 0 and PROP_TYPES[ti] == "jungle"
	var list: Array = OASIS_PALMS if oasis else SPECIES.get(PROP_TYPES[ti], [])
	if list.is_empty():
		return ""
	if list.size() == 1:
		return list[0][0]
	var h := hash(fi * 4096 + k + seed_used * 7)
	var at := float(h & 1023) / 1024.0
	var u := data[k * 8]
	var corner := 1 if at < u else (2 if at < u + data[k * 8 + 1] else 0)
	var mix := _grove_mix(_faces[fi * 3 + corner], ti, list, oasis)
	var river := is_river_face(fi)
	var total := 0.0
	for i in list.size():
		if river or not RIVER_ONLY.has(list[i][0]):
			total += mix[i]
	var r := float((h >> 10) & 0xFFFF) / 65536.0 * total
	for i in list.size():
		if not river and RIVER_ONLY.has(list[i][0]):
			continue
		r -= mix[i]
		if r < 0.0:
			return list[i][0]
	return list[0][0]


## How common each plant of `list` is around a vertex: partly the same everywhere,
## partly set by the groves (smooth noise, one per plant, so there are no borders).
func _grove_mix(v: int, ti: int, list: Array, oasis: bool) -> PackedFloat32Array:
	var key := (v * PROP_TYPES.size() + ti) * 2 + int(oasis)
	if _grove_cache.has(key):
		return _grove_cache[key]
	if _grove_cache.size() >= MOST_GROVE_MIXES:
		_grove_cache.clear()
	var x := _verts[v].normalized() * radius
	var common := 0.0
	var liked := 0.0
	var mix := PackedFloat32Array()
	for i in list.size():
		# (every plant looks at its own far-off part of the same noise)
		var n := _grove_noise.get_noise_3dv(x + Vector3(1.0, 0.37, -0.71) * 100000.0 * (ti * 8 + i + 1))
		mix.append(float(list[i][1]) * exp(GROVE_CONTRAST * n))
		common += float(list[i][1])
		liked += mix[i]
	for i in list.size():
		mix[i] = lerpf(float(list[i][1]) / common, mix[i] / liked, GROVE_SHARE)
	_grove_cache[key] = mix
	return mix


## Season look of the plants at a direction: spring / summer / autumn / winter /
## snow. North and south have opposite seasons; near the equator it is always
## summer; winter in cold places (poles, mountains) is snowy.
func plant_look(dir: Vector3) -> String:
	var sky: SkySystem = Climate._sky
	if not is_instance_valid(sky) or Tuning.integer("props", "plant_seasons", 1) != 1:
		return "summer"
	var up := dir.normalized()
	var lat := asin(clampf(up.y, -1.0, 1.0)) / (PI * 0.5)
	if absf(lat) < Tuning.num("props", "seasonless_latitude", 0.15):
		return "summer"
	var i := int(fposmod(sky.time_days / sky.year_days, 1.0) * 4.0) % 4
	if lat < 0.0:
		i = (i + 2) % 4
	var look: String = SkySystem.SEASONS[i]
	if look == "winter":
		var h := maxf(0.0, dir.length() - radius) if dir.length() > radius * 0.5 else 0.0
		# (colder going up: about 20 C colder at the snow line)
		if Climate._sea_level_mean(up) - 20.0 * h / maxf(_snow_line, 1.0) < Tuning.num("props", "snow_below_c", 4.0):
			look = "snow"
	return look


## Name in _meshes of a plant's model in a look (loaded the first time), or "" if
## there is none (bushes have no far model).
func plant_mesh_key(species: String, look: String, far: bool) -> String:
	var key := "plant:%s:%s%s" % [species, look, "_far" if far else ""]
	if _meshes.has(key):
		return key if _meshes[key] != null else ""
	var m := PlantModels.mesh(species, look, far)
	_meshes[key] = m
	return key if m != null else ""


## The near model of a prop as props_near describes it, in today's look.
func prop_mesh(e: Dictionary) -> Mesh:
	var sp: String = e.get("species", "")
	if sp != "":
		var key := plant_mesh_key(sp, plant_look((e.xf as Transform3D).origin), false)
		if key != "":
			return _meshes[key]
	return _meshes[e.type]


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
		"version": WORLD_VERSION, "seed": seed_used, "radius": radius, "subdiv": _subdiv,
		"gravity": surface_gravity,
		"elev": _vert_elev, "biome": _face_biome, "temp": _face_temp,
		"wlevel": _face_wlevel, "wkind": _face_wkind,
		"bank": _face_bank, "vriv": _vriv, "vcarve": _vcarve, "oasis": _face_oasis, "plains": true,
		"prop_edits": _prop_edits, "gaps": _gaps, "life": life.to_save() if life else saved_life,
		"climate_share": climate_share, "river_share": river_share,
		"desert_centre": _desert_centre, "mount_centre": _mount_centre,
		"volcano_dir": _volcano_dir, "volcano_radius": volcano_radius_m,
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
	if not (d is Dictionary) or d.get("version", 0) != WORLD_VERSION:
		push_warning("World file %s is from an older planet generator, generating instead." % path)
		old_world_file = true
		return false
	var t0 := Time.get_ticks_msec()
	building = true
	generation_ms = 0
	_last_yield = Time.get_ticks_msec()
	seed_used = d.seed
	radius = d.radius
	surface_gravity = d.get("gravity", 9.81)
	_setup_materials()
	_phase = "Loading the saved world"
	await _build_icosphere(d.subdiv)
	await _build_adjacency()
	_vert_elev = d.elev
	_face_biome = d.biome
	_face_temp = d.temp
	_face_wlevel = d.wlevel
	_face_wkind = d.wkind
	_reset_river_data()
	if d.has("bank"):
		_face_bank = d.bank
		_vriv = d.vriv
		_vcarve = d.vcarve
	_clear_props_data()
	_prop_edits = d.get("prop_edits", {})
	_gaps = d.get("gaps", {})
	saved_life = d.get("life", {})
	climate_share = d.get("climate_share", PackedFloat32Array())
	river_share = d.get("river_share", 0.0)
	_desert_centre = d.get("desert_centre", Vector3.ZERO)
	if d.has("oasis"):
		_face_oasis = d.oasis
	else:
		_place_oases()   # saved before there were oases: they fit into the same world
	if not d.has("plains"):
		await _make_plains()   # saved before there were plains: the same strips
	_mount_centre = d.get("mount_centre", Vector3.ZERO)
	_volcano_dir = d.get("volcano_dir", Vector3.ZERO)
	volcano_radius_m = d.get("volcano_radius", 130.0)
	_vmajor = PackedFloat32Array()
	_face_island = PackedInt32Array()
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
	radius_m = maxf(radius_m, _macro_edge * 1.2)   # always catch some corners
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
	for fi in changed:
		_prop_edits.erase(fi)   # props grow again from the new biome
	_after_edit(changed, true, true)


## Plants extra props (by biome rules) or removes all props near `center`.
func edit_props(center: Vector3, radius_m: float, add: bool) -> void:
	var near := _verts_near(center, radius_m)
	var faces := _faces_of_verts(near[0])
	var tree_scale := Tuning.num("props", "tree_scale", 1.0)
	for fi in faces:
		var e: Dictionary = _prop_edits.get(fi, {})
		if add:
			var keep_t := _prop_type
			var keep_d := _prop_data
			_prop_type = PackedByteArray()
			_prop_data = PackedFloat32Array()
			var rng := RandomNumberGenerator.new()
			rng.randomize()
			_scatter_on_face(fi, rng, 0.5)
			var at: PackedByteArray = e.get("add_t", PackedByteArray())
			var ad: PackedFloat32Array = e.get("add_d", PackedFloat32Array())
			at.append_array(_prop_type)
			ad.append_array(_prop_data)
			e["add_t"] = at
			e["add_d"] = ad
			_prop_type = keep_t
			_prop_data = keep_d
		else:
			# grown props: remember which ones are gone; added ones: drop them
			var saved: Dictionary = _prop_edits.get(fi, {})
			_prop_edits.erase(fi)
			var raw := _grow_face_props(fi, false, false)
			_prop_edits[fi] = saved
			var rt: PackedByteArray = raw[0]
			var rd: PackedFloat32Array = raw[1]
			var removed: PackedInt32Array = e.get("removed", PackedInt32Array())
			for k in rt.size():
				if not removed.has(k) and _face_prop_xf(fi, rd, k, rt[k], tree_scale).origin.distance_to(center) < radius_m:
					removed.append(k)
			e["removed"] = removed
			var at: PackedByteArray = e.get("add_t", PackedByteArray())
			var ad: PackedFloat32Array = e.get("add_d", PackedFloat32Array())
			var nt := PackedByteArray()
			var nd := PackedFloat32Array()
			for k in at.size():
				if _face_prop_xf(fi, ad, k, at[k], tree_scale).origin.distance_to(center) >= radius_m:
					nt.append(at[k])
					nd.append_array(ad.slice(k * 8, k * 8 + 8))
			e["add_t"] = nt
			e["add_d"] = nd
		_prop_edits[fi] = e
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


## Removes every prop on these faces (now under water, river carved...).
func _remove_props_on_faces(faces: PackedInt32Array) -> void:
	for fi in faces:
		_prop_edits.erase(fi)
		var raw := _grow_face_props(fi, false, false)
		var all := PackedInt32Array()
		for k in (raw[0] as PackedByteArray).size():
			all.append(k)
		_prop_edits[fi] = {"removed": all}


## After any edit: fix water on the touched faces, drop props that are now
## under water, rebuild the touched chunks.
func _after_edit(faces: PackedInt32Array, fix_water := true, new_land := false) -> void:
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
					new_land = true
		if not drowned.is_empty():
			_remove_props_on_faces(drowned)
	_update_tide_reach(faces)
	if terrain:
		terrain.refresh_faces(faces)
	if life:
		life.land_changed(faces)
	if props:
		var regrow := faces.duplicate()
		if new_land:
			regrow.append_array(_update_forest_edges(faces))
		props.refresh_faces(regrow)
	_measure_shares()
	dirty = true
	var cells := {}
	var sh := _detail_shift()
	for fi in terrain.faces_touched_by(faces) if terrain else faces:
		cells[fi >> sh] = true
	detail_cells_changed.emit(cells.keys())


# ----------------------------------------- detail source (for DetailScatter)
# DetailScatter only uses these two calls. A "cell" is a group of macro faces
# about 100 m across (one face on the 150 km planet).

func _detail_shift() -> int:
	var k := int(round(log(100.0 / maxf(_macro_edge, 1.0)) / log(2.0)))
	return 2 * clampi(k, 0, _subdiv)


## Cells whose ground may lie within r metres of pos.
func detail_cells_near(pos: Vector3, r: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	if building or terrain == null or _faces.is_empty():
		return out
	if pos.length() - radius > r + 50.0:
		return out
	var seen := {}
	var sh := _detail_shift()
	for fd in terrain._faces_near(pos, r):
		var c: int = fd[0] >> sh
		if not seen.has(c):
			seen[c] = true
			out.append(c)
	return out


## Fine ground triangles of one cell: {"tris": 3 corners per triangle (planet
## space), "biome": per triangle, "wet": 1 = under water, 2 = beach}.
func detail_cell_data(cell: int) -> Dictionary:
	var tris := PackedVector3Array()
	var bio := PackedByteArray()
	var wet := PackedByteArray()
	var lv := terrain._max_level
	var beach := 0.8 * _height_k()
	var sh := _detail_shift()
	for fi in range(cell << sh, (cell + 1) << sh):
		var ff: Array = terrain.fine_face(fi, lv)
		var ft: PackedVector3Array = ff[0]
		tris.append_array(ft)
		var b := _face_biome[fi]
		var wf := 0
		if _face_wlevel[fi] != NO_WATER:
			wf = 1
		for k in ft.size() / 3:
			bio.append(b)
			var wk := wf
			if wk == 1:
				var cen := (ft[k * 3] + ft[k * 3 + 1] + ft[k * 3 + 2]) / 3.0
				var h := cen.length() - radius
				var wl := river_level(fi, cen.normalized()) if is_river_face(fi) else _face_wlevel[fi]
				if h > wl + 0.05:
					wk = 0   # fine ground poking out of the water: the shore
					if oasis_green(fi, h) > 0.4:
						bio[bio.size() - 1] = Biome.GRASS
			if wk == 0 and b == Biome.GRASS and (ft[k * 3]).length() - radius < beach:
				wk = 2
			wet.append(wk)
	return {"tris": tris, "biome": bio, "wet": wet}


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


## True inside the desert continent's dry middle (agents shouldn't start there).
func is_in_desert(pos: Vector3) -> bool:
	if _desert_centre == Vector3.ZERO or Tuning.num("surface", "desert_share_of_land", 0.04) <= 0.0:
		return false
	return pos.normalized().angle_to(_desert_centre) < deg_to_rad(Tuning.num("desert", "continent_radius_deg", 21.0))


## The face under a direction. Children of face i are 4i..4i+3 (see icosphere), so
## this walks down from the 20 big ones. `hint` = the face from last time (quick).
func face_at(dir: Vector3, hint := -1) -> int:
	if _faces.is_empty():
		return -1
	if hint >= 0 and hint * 3 + 2 < _faces.size():
		var ha := _verts[_faces[hint * 3]]
		var hb := _verts[_faces[hint * 3 + 1]]
		var hc := _verts[_faces[hint * 3 + 2]]
		var turn := signf(ha.cross(hb).dot(hc))
		if ha.cross(hb).dot(dir) * turn >= 0.0 and hb.cross(hc).dot(dir) * turn >= 0.0 and hc.cross(ha).dot(dir) * turn >= 0.0:
			return hint
	if _base.is_empty():
		_base = icosphere(0)
	var v: PackedVector3Array = _base[0]
	var f: PackedInt32Array = _base[1]
	var fi := 0
	var best := -INF
	for i in 20:
		var d := (v[f[i * 3]] + v[f[i * 3 + 1]] + v[f[i * 3 + 2]]).dot(dir)
		if d > best:
			best = d
			fi = i
	var a := v[f[fi * 3]]
	var b := v[f[fi * 3 + 1]]
	var c := v[f[fi * 3 + 2]]
	var n := _faces.size() / 60
	while n > 1:
		n /= 4
		var ab := ((a + b) * 0.5).normalized()
		var bc := ((b + c) * 0.5).normalized()
		var ca := ((c + a) * 0.5).normalized()
		fi *= 4
		if _same_side(ab, ca, a, dir):
			b = ab; c = ca
		elif _same_side(bc, ab, b, dir):
			fi += 1; a = b; b = bc; c = ab
		elif _same_side(ca, bc, c, dir):
			fi += 2; a = c; b = ca; c = bc
		else:
			fi += 3; a = ab; b = bc; c = ca
	return fi


var _base := []


static func _same_side(p: Vector3, q: Vector3, corner: Vector3, dir: Vector3) -> bool:
	var n := p.cross(q)
	return n.dot(corner) * n.dot(dir) > 0.0


## Water at a place: {"depth": how far the surface is above pos (m, negative = below),
## "fresh": can you drink it, "face": pass back as `hint`}. Sea (with tide), lakes,
## rivers and the land they flood alike. No water there = depth -INF.
func water_at(pos: Vector3, hint := -1) -> Dictionary:
	if building:
		return {"depth": -INF, "fresh": false, "face": -1}
	var fi := face_at(pos.normalized(), hint)
	if fi < 0:
		return {"depth": -INF, "fresh": false, "face": -1}
	var level := _face_wlevel[fi]
	if level == NO_WATER and _tide_reach[fi] == 0:
		if _lake_shore.has(fi):
			return {"depth": radius + _shore_level(fi, pos) - pos.length(), "fresh": true, "face": fi}
		return {"depth": -INF, "fresh": false, "face": fi}
	if is_river_face(fi):
		var near := river_near(fi, pos.normalized())
		level = near.y + _riv_water
		var rise := Weather.river_rise_at(pos, level)   # rain
		level += rise * flood_share(near.x) if rise > 0.0 else rise
		if level < _max_tide:
			level = maxf(level, SkySystem.tide_at(pos))   # river mouths
	elif level <= 0.0:
		level = SkySystem.tide_at(pos)
	else:
		level += Weather.river_rise_at(pos, level)
	return {"depth": radius + level - pos.length(), "fresh": _face_wkind[fi] == 2, "face": fi}


## Where the rain has moved a corner of river or lake water right now: the same sum as
## water.gdshader. `less` is the corner's UV.x.
static func risen(corner: Vector3, less: float) -> Vector3:
	var rise := Weather.river_rise_at(corner, corner.length() - radius)
	return corner + corner.normalized() * (rise * (1.0 - less) if rise > 0.0 else rise)


## Height (m) of a lake's water over the shore face fi: it slopes away from the lake.
func _shore_level(fi: int, pos: Vector3) -> float:
	var lake: float = _lake_shore[fi]
	var w := macro_bary(fi, pos.normalized())
	var share := 0.0
	for k in 3:
		if _on_lake(_faces[fi * 3 + k], lake):
			share += w[k]
	var rise := Weather.river_rise_at(pos, lake)
	return lake - SHORE_DIP * (1.0 - share) + (rise * share if rise > 0.0 else rise)


## The ground point right under a direction (on the fine ground, the same one
## the collision is built from). With on_water, points under the sea are lifted
## to the water surface.
func surface_point(dir: Vector3, on_water := true) -> Vector3:
	var d := dir.normalized()
	var p := d * (radius + ground_height(d))
	var sea := radius + SkySystem.tide_at(d)
	if on_water and p.length() < sea:
		p = d * sea  # stand on the water surface
	return p

## All terrain heights in tuning.cfg are multiplied by this ([terrain] height_scale),
## so a bigger planet gets taller mountains without retuning every number.
static func _height_k() -> float:
	return Tuning.num("terrain", "height_scale", 1.0)


## Sizes in metres made for the 9.8 km planet grow with this ([world] size_scale).
static func _size_k() -> float:
	return Tuning.num("world", "size_scale", 1.0)


# ================================================================ fine ground
# The planet data (biomes, heights, water) lives on the coarse icosphere
# ("macro" faces, ~100 m across on the 150 km planet). Up close the ground is
# made finer on the fly: inside each macro face the height is a smooth curved
# surface through its three corners plus small bumps. The same function makes
# the meshes, the collision and answers ground_height(), so they all agree.

var _vfine_ok := PackedByteArray()    # vertex -> 1 when the arrays below are filled
var _vgrad := PackedVector3Array()    # vertex -> ground slope (m per m)
var _vrough := PackedFloat32Array()   # vertex -> bump height (m)
var _vrock := PackedFloat32Array()    # vertex -> share of rock around it
var _vcol := PackedColorArray()       # vertex -> ground colour (average of its faces)
var _dn: FastNoiseLite                # rolling bumps
var _dr: FastNoiseLite                # sharp rock ridges
var _grove_noise: FastNoiseLite       # where which kind of tree is common
var _grove_cache := {}                # vertex + prop type -> share of each plant there
var _phong := 0.55
var _snow_line := 92.0
var _macro_edge := 7.0                # length of a macro edge (m)

## How bumpy each biome's ground is up close (m), before [fine] bump_scale.
const BIOME_ROUGH := [0.3, 0.2, 1.4, 2.6, 4.5, 0.8, 0.7, 1.4, 1.4, 1.0, 1.0, 2.0, 3.0, 0.8]


func _setup_fine() -> void:
	var nv := _verts.size()
	_vfine_ok = PackedByteArray(); _vfine_ok.resize(nv)
	_vgrad = PackedVector3Array(); _vgrad.resize(nv)
	_vrough = PackedFloat32Array(); _vrough.resize(nv)
	_vrock = PackedFloat32Array(); _vrock.resize(nv)
	_vcol = PackedColorArray(); _vcol.resize(nv)
	_grove_cache.clear()
	_grove_noise = FastNoiseLite.new()
	_grove_noise.seed = seed_used + 911
	_grove_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_grove_noise.fractal_type = FastNoiseLite.FRACTAL_NONE
	_grove_noise.frequency = 1.0 / maxf(Tuning.num("props", "grove_size_m", 1400.0), 1.0)
	_dn = FastNoiseLite.new()
	_dn.seed = seed_used + 501
	_dn.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_dn.frequency = 1.0 / Tuning.num("fine", "bump_size_m", 30.0)
	_dn.fractal_octaves = 3
	_dr = FastNoiseLite.new()
	_dr.seed = seed_used + 502
	_dr.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_dr.frequency = 1.0 / Tuning.num("fine", "ridge_size_m", 90.0)
	_dr.fractal_type = FastNoiseLite.FRACTAL_RIDGED
	_dr.fractal_octaves = 3
	_phong = Tuning.num("fine", "curve", 0.55)
	if _vriv.size() != nv:
		_reset_river_data()
	_macro_edge = (_verts[_faces[0]] * radius).distance_to(_verts[_faces[1]] * radius)
	_riv_w = minf(Tuning.num("rivers", "half_width_m", 6.0), _macro_edge * 0.15)
	_riv_bank = minf(Tuning.num("rivers", "bank_m", 5.0), _macro_edge * 0.15)
	_riv_water = Tuning.num("rivers", "depth_m", 2.5) * 0.75
	_snow_line = Tuning.num("terrain", "snow_line_m", 92.0) * _height_k()
	_macro_edge = (_verts[_faces[0]] * radius).distance_to(_verts[_faces[1]] * radius)
	# Colour and rockiness of every vertex up front (cheap, one pass over the
	# faces): the far ground blends with them too.
	var cnt := PackedFloat32Array(); cnt.resize(nv)
	for fi in _faces.size() / 3:
		var col := _face_base_color(fi)
		var b := int(_face_biome[fi])
		var rk := 1.0 if b == Biome.ROCK or b == Biome.VOLCANO else 0.0
		for k in 3:
			var v := _faces[fi * 3 + k]
			_vcol[v] += col
			_vrock[v] += rk
			cnt[v] += 1.0
	for v in nv:
		var c := maxf(cnt[v], 1.0)
		_vcol[v] = _vcol[v] / c
		_vrock[v] = _vrock[v] / c
	# Smooth normals, so the far ground (100 m triangles) doesn't look like blocks.
	_vnorm = PackedVector3Array(); _vnorm.resize(nv)
	for fi in _faces.size() / 3:
		var fn := _face_normal_w(fi)
		for k in 3:
			_vnorm[_faces[fi * 3 + k]] += fn
	for v in nv:
		_vnorm[v] = _vnorm[v].normalized() if _vnorm[v] != Vector3.ZERO else _verts[v]


## Outward normal of face fi, as long as twice its area (for area-weighted sums).
func _face_normal_w(fi: int) -> Vector3:
	var a := _vpos(_faces[fi * 3])
	var b := _vpos(_faces[fi * 3 + 1])
	var c := _vpos(_faces[fi * 3 + 2])
	var n := (b - a).cross(c - a)
	return -n if n.dot(a + b + c) < 0.0 else n


func _vertex_normal(v: int) -> void:
	var n := Vector3.ZERO
	for j in range(_v_face_start[v], _v_face_start[v + 1]):
		n += _face_normal_w(_v_faces[j])
	_vnorm[v] = n.normalized() if n != Vector3.ZERO else _verts[v]


## Forget the fine data of these vertices and their neighbours (after edits).
func _invalidate_fine(vs: PackedInt32Array) -> void:
	if _vfine_ok.size() != _verts.size():
		return
	for v in vs:
		_vfine_ok[v] = 0
		for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2):
			_vfine_ok[_v_adj[j]] = 0
	for v in vs:
		_fine_vertex(v)
		_vertex_normal(v)
		for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2):
			_fine_vertex(_v_adj[j])
			_vertex_normal(_v_adj[j])


func _fine_vertex(v: int) -> void:
	var ev := _vert_elev[v]
	var xv := _verts[v] * radius
	var wet := false
	var rough := 0.0
	var rock := 0.0
	var col := Color(0, 0, 0, 0)
	var n := 0.0
	for j in range(_v_face_start[v], _v_face_start[v + 1]):
		var f := _v_faces[j]
		var b := int(_face_biome[f])
		if _face_wlevel[f] != NO_WATER and _face_wlevel[f] > 0.05 and not is_river_face(f):
			wet = true   # lakes keep a clean bed and shore (rivers: see river_t)
		rough += BIOME_ROUGH[b]
		if b == Biome.ROCK or b == Biome.VOLCANO:
			rock += 1.0
		col += _face_base_color(f)
		n += 1.0
	# Slope from the neighbours (least squares on a roughly even ring).
	# (river beds are left out: the slope is the valley's, the channel is cut later)
	var g := Vector3.ZERO
	var m := 0
	var ev_nat := ev + _vcarve[v] * _vriv[v]
	for j in range(_v_face_start[v] * 2, _v_face_start[v + 1] * 2, 2):
		var nb := _v_adj[j]
		var d := _verts[nb] * radius - xv
		g += d * ((_vert_elev[nb] + _vcarve[nb] * _vriv[nb] - ev_nat) / maxf(d.length_squared(), 0.0001))
		m += 1
	g *= 2.0 / maxf(m, 1)
	var up := _verts[v]
	g -= up * g.dot(up)
	_vgrad[v] = Vector3.ZERO if wet or _vriv[v] == 1 else g
	_vrough[v] = 0.0 if wet else rough / n * Tuning.num("fine", "bump_scale", 1.0)
	_vrock[v] = rock / n
	_vcol[v] = col / n
	_vfine_ok[v] = 1


## Ground height (m above sea) inside macro face fi at barycentric w (a, b, c)
## and unit direction x (normalize(w.x*A + w.y*B + w.z*C)).
func fine_height(fi: int, w: Vector3, x: Vector3) -> float:
	var ia := _faces[fi * 3]
	var ib := _faces[fi * 3 + 1]
	var ic := _faces[fi * 3 + 2]
	if _vfine_ok[ia] == 0: _fine_vertex(ia)
	if _vfine_ok[ib] == 0: _fine_vertex(ib)
	if _vfine_ok[ic] == 0: _fine_vertex(ic)
	var ea := _vert_elev[ia]
	var eb := _vert_elev[ib]
	var ec := _vert_elev[ic]
	var hl := w.x * ea + w.y * eb + w.z * ec
	var xp := x * radius
	var hp := w.x * (ea + _vgrad[ia].dot(xp - _verts[ia] * radius)) \
			+ w.y * (eb + _vgrad[ib].dot(xp - _verts[ib] * radius)) \
			+ w.z * (ec + _vgrad[ic].dot(xp - _verts[ic] * radius))
	var h := lerpf(hl, hp, _phong)
	var amp := w.x * _vrough[ia] + w.y * _vrough[ib] + w.z * _vrough[ic]
	if _face_bank[fi] != 255 and is_river_face(fi):
		# Narrow channel: the banks get back the height the river cut away.
		var lift := w.x * _vcarve[ia] * _vriv[ia] + w.y * _vcarve[ib] * _vriv[ib] + w.z * _vcarve[ic] * _vriv[ic]
		# deep cuts get wider banks, so you can always climb out (about 30 degrees)
		var bank := clampf(lift * 1.7, _riv_bank, _macro_edge * 0.3)
		var near := river_near(fi, x)
		var t := smoothstep(_riv_w, _riv_w + bank, near.x)
		h += t * lift
		amp = maxf(amp, BIOME_ROUGH[_face_bank[fi]] * Tuning.num("fine", "bump_scale", 1.0)) * t
	elif _face_oasis[fi] > 0:
		# A wavy shore instead of a six-sided pool (0 at the rim, so it meets the desert).
		var mid := w[_face_oasis[fi] - 1]
		amp = Tuning.num("oasis", "shore_bumps_m", 1.6) * 4.0 * mid * (1.0 - mid)
	if amp <= 0.0:
		return h
	amp *= smoothstep(0.0, 3.0, hl) * 0.85 + 0.15
	var rock := w.x * _vrock[ia] + w.y * _vrock[ib] + w.z * _vrock[ic]
	var bump := _dn.get_noise_3dv(xp)
	if rock > 0.0:
		bump += rock * 1.6 * (_dr.get_noise_3dv(xp) * 0.5 + 0.1)
	return h + amp * bump


## Ground colour inside a macro face (smooth between biomes), before shading.
func fine_color(fi: int, w: Vector3, channel := true) -> Color:
	var col := _vcol[_faces[fi * 3]] * w.x + _vcol[_faces[fi * 3 + 1]] * w.y + _vcol[_faces[fi * 3 + 2]] * w.z
	if _face_oasis[fi] > 0:
		var green: Color = GROUND_COLORS[Biome.GRASS]
		if not channel:
			return col.lerp(green, w[_face_oasis[fi] - 1])   # far away: only the corners count
		var h := fine_height(fi, w, (_verts[_faces[fi * 3]] * w.x + _verts[_faces[fi * 3 + 1]] * w.y + _verts[_faces[fi * 3 + 2]] * w.z).normalized())
		col = col.lerp(green, oasis_green(fi, h))
		return col.lerp(GROUND_COLORS[Biome.FRESH_WATER], 1.0 - smoothstep(-0.6, 0.15, h - _face_wlevel[fi]))
	if channel and is_river_face(fi):
		var x := (_verts[_faces[fi * 3]] * w.x + _verts[_faces[fi * 3 + 1]] * w.y + _verts[_faces[fi * 3 + 2]] * w.z).normalized()
		col = (GROUND_COLORS[Biome.FRESH_WATER] as Color).lerp(col, river_t(fi, x))
	return col


func fine_rock(fi: int, w: Vector3) -> float:
	return _vrock[_faces[fi * 3]] * w.x + _vrock[_faces[fi * 3 + 1]] * w.y + _vrock[_faces[fi * 3 + 2]] * w.z


## Barycentric position of direction d inside macro face fi (slightly outside
## 0..1 when d is not in the face).
func macro_bary(fi: int, d: Vector3) -> Vector3:
	var a := _verts[_faces[fi * 3]]
	var b := _verts[_faces[fi * 3 + 1]]
	var c := _verts[_faces[fi * 3 + 2]]
	var n := (b - a).cross(c - a)
	var den := d.dot(n)
	if absf(den) < 1e-12:
		return Vector3(1, 0, 0)
	var q := d * (a.dot(n) / den)   # where the ray hits the face's plane
	var nn := n.length_squared()
	var wb := (q - a).cross(c - a).dot(n) / nn
	var wc := (b - a).cross(q - a).dot(n) / nn
	return Vector3(1.0 - wb - wc, wb, wc)


## Corners (vertex ids) of node `id` at icosphere depth `depth` (<= _subdiv).
## Children of a node keep its first corner in child 0, the second in child 1
## and the third in child 2, so corners are first vertices of descendants.
func node_corners(depth: int, id: int) -> PackedInt32Array:
	if depth >= _subdiv:
		return PackedInt32Array([_faces[id * 3], _faces[id * 3 + 1], _faces[id * 3 + 2]])
	var s := 2 * (_subdiv - depth)
	return PackedInt32Array([_faces[(id << s) * 3], _faces[((id * 4 + 1) << (s - 2)) * 3],
			_faces[((id * 4 + 2) << (s - 2)) * 3]])


## Macro face under a direction, found by walking down the icosphere.
func macro_face_at(dir: Vector3) -> int:
	var d := dir.normalized()
	var id := 0
	var best_s := -INF
	for f in 20:
		var cn := node_corners(0, f)
		var s := _inside_score(d, _verts[cn[0]], _verts[cn[1]], _verts[cn[2]])
		if s > best_s:
			best_s = s
			id = f
	for depth in range(1, _subdiv + 1):
		var bi := id * 4
		var bs := -INF
		for k in 4:
			var cn := node_corners(depth, id * 4 + k)
			var s := _inside_score(d, _verts[cn[0]], _verts[cn[1]], _verts[cn[2]])
			if s > bs:
				bs = s
				bi = id * 4 + k
		id = bi
	return id


## > 0 inside the spherical triangle: the smallest distance to its edge planes.
static func _inside_score(d: Vector3, a: Vector3, b: Vector3, c: Vector3) -> float:
	if (b - a).cross(c - a).dot(a) < 0.0:   # edges counter-clockwise seen from outside
		var t := b; b = c; c = t
	return minf(d.dot(a.cross(b).normalized()), minf(d.dot(b.cross(c).normalized()), d.dot(c.cross(a).normalized())))


## Height of the ground (m above sea level) under a direction.
func ground_height(dir: Vector3) -> float:
	# (half built: the arrays don't belong together yet, so it is just a smooth ball)
	if building or _faces.is_empty() or _vfine_ok.size() != _verts.size():
		return 0.0
	var d := dir.normalized()
	var fi := macro_face_at(d)
	return facet_height(fi, macro_bary(fi, d), fine_max_level())


## The finest level the ground is built at (triangles no smaller than
## [fine] smallest_triangle_m). Collision always uses this level.
func fine_max_level() -> int:
	var smallest := Tuning.num("fine", "smallest_triangle_m", 3.0)
	var lv := 0
	while lv < 7 and _macro_edge / pow(2.0, lv + 1) >= smallest * 0.75:
		lv += 1
	return lv


## Height of the flat fine triangle (at level `lv`) under barycentric point w of
## macro face fi: exactly the ground you stand on and collide with, not the
## smooth surface between its corners.
func facet_height(fi: int, w: Vector3, lv: int) -> float:
	var n := 1 << lv
	var gi := w.y * n
	var gj := w.z * n
	var i0 := clampi(floori(gi), 0, n - 1)
	var j0 := clampi(floori(gj), 0, n - 1 - i0)
	var u := gi - i0
	var v := gj - j0
	var A := _verts[_faces[fi * 3]]
	var B := _verts[_faces[fi * 3 + 1]]
	var C := _verts[_faces[fi * 3 + 2]]
	if u + v <= 1.0 or i0 + j0 + 2 > n:
		var h00 := _grid_height(fi, A, B, C, n, i0, j0)
		var h10 := _grid_height(fi, A, B, C, n, i0 + 1, j0)
		var h01 := _grid_height(fi, A, B, C, n, i0, j0 + 1)
		return h00 * (1.0 - u - v) + h10 * u + h01 * v
	var g10 := _grid_height(fi, A, B, C, n, i0 + 1, j0)
	var g11 := _grid_height(fi, A, B, C, n, i0 + 1, j0 + 1)
	var g01 := _grid_height(fi, A, B, C, n, i0, j0 + 1)
	return g10 * (1.0 - v) + g01 * (1.0 - u) + g11 * (u + v - 1.0)


## Same point as TerrainLOD.fine_face's grid point (i, j).
func _grid_height(fi: int, A: Vector3, B: Vector3, C: Vector3, n: int, i: int, j: int) -> float:
	var w := Vector3(float(n - i - j) / n, float(i) / n, float(j) / n)
	return fine_height(fi, w, (A * w.x + B * w.y + C * w.z).normalized())


## Walks a ray against the fine ground (for picking where no collision is
## built). Returns the hit point or Vector3.INF.
func ray_ground(from: Vector3, to: Vector3) -> Vector3:
	var total := from.distance_to(to)
	var dir := (to - from) / maxf(total, 0.001)
	var t := 0.0
	var prev_t := -1.0
	while t < total:
		var p := from + dir * t
		var above := p.length() - radius - ground_height(p)
		if above <= 0.0:
			if prev_t < 0.0:
				return p
			var lo := prev_t
			var hi := t
			for _i in 14:
				var mid := (lo + hi) * 0.5
				var q := from + dir * mid
				if q.length() - radius - ground_height(q) > 0.0:
					lo = mid
				else:
					hi = mid
			return from + dir * hi
		prev_t = t
		t += clampf(above * 0.5, 0.5, 2000.0)
	return Vector3.INF
