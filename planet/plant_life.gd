class_name PlantLife
extends Node3D
## Living plants: seeds that sprout and grow, soil that gets tired, and gaps that
## grow back in stages.
##
## The planet's own plants are worked out from a hash and never stored (PropStreamer).
## This only remembers what is different from that:
## - new plants: berry seeds that fell, were dropped or came out in poop, and whatever
##   is growing back in a gap
## - gaps: planet plants that died (Planet._gaps). When the young tree in a gap is fully
##   grown, the planet's own tree comes back and nothing has to be remembered any more
## - soil that is more tired or richer than usual, in squares of 4 m
##
## Everything runs on the sky clock, a few plants per second, so 100 agents cost next to
## nothing. Numbers: tuning.cfg [life].

## A plant that is not (yet) one of the planet's own.
class Plant extends RefCounted:
	var type := "bush"        ## Planet.PROP_TYPES
	var species := ""         ## Blender plant, "" = built-in model
	var xf: Transform3D       ## fully grown
	var tint := Color.WHITE
	var face := -1            ## the piece of land it stands on
	var gap := -1             ## >= 0: grows back planet plant number `gap` of that face
	var wait := 0.0           ## days before it comes up
	var growth := 0.0         ## 0 seed .. 1 fully grown
	var grow_days := 8.0      ## in good soil and weather
	var life_days := 0.0      ## it dies at this age (0 = never)
	var age := 0.0            ## days since it came up, or since it was grown up:
	var from_grown := false   ## a slow grower in a cold place still gets its years with berries
	var last := 0.0           ## sky day of its last look
	var id := 0
	var shown := -1           ## growth step that `entry` was made for
	var entry := {}           ## what Planet.props_near tells about it

const STEPS := 16             ## a growing plant changes its size this many times
const SQUARE := 16.0          ## plants are looked up in squares of this (m)
const SOIL_SQUARE := 4.0
const FIRST_ID := 1 << 48     ## prop numbers of new plants, far above the planet's own
const TREES := ["tree", "pine", "jungle", "emergent", "spruce", "birch"]
const FRUIT := "berry"

## How well seeds do per kind of land (1 = best). Not listed = nothing grows.
const FERTILE := {
	Planet.Biome.JUNGLE: 1.0, Planet.Biome.FOREST: 1.0, Planet.Biome.PLAINS: 0.9,
	Planet.Biome.MEADOW: 0.7, Planet.Biome.GRASS: 0.6, Planet.Biome.FUNGI: 0.6,
	Planet.Biome.COLD_FOREST: 0.5, Planet.Biome.CACTUS: 0.35, Planet.Biome.ICE: 0.25,
	Planet.Biome.DESERT: 0.03, Planet.Biome.ROCK: 0.03, Planet.Biome.VOLCANO: 0.1,
}

static var now: PlantLife = null   ## the running one, if any

var planet: Planet
var world: PhysicsSandboxWorld
var sky: SkySystem
var berries: BerryBushes
var draw := true              ## off without a screen
var version := 0              ## goes up whenever plants come, go or change size
var plants: Array[Plant] = []

var _squares := {}            ## Vector3i -> Array of the plants in it
var _soil := {}               ## Vector3i -> [how good, 1 = as usual here; sky day of that]
var _rotting: Array = []      ## [SandboxObject, day it is soil again, soil it gives, seeds in it]
var _known := {}              ## instance ids of things in _rotting
var _next := 0                ## plant to look at next
var _next_id := FIRST_ID
var _timer := 0.0
var _slow := 0.0
var _last_day := 0.0
var _rng := RandomNumberGenerator.new()
var _nodes: Array = []
var _drawn := -1              ## version of the pictures
var _drawn_from := Vector3.INF
var _drawn_look := ""
var _draw_wait := 0.0


static func _t(key: String, default: float) -> float:
	return Tuning.num("life", key, default)


static func on(key: String) -> bool:
	return Tuning.integer("life", key, 1) == 1


func _enter_tree() -> void:
	now = self


func _exit_tree() -> void:
	if now == self:
		now = null


func today() -> float:
	return sky.time_days if sky else 0.0


## Forget everything (new planet).
func clear() -> void:
	plants.clear()
	_squares.clear()
	_soil.clear()
	_rotting.clear()
	_known.clear()
	_next = 0
	_last_day = today()
	_rng.seed = hash(planet.seed_used if planet else 0)
	version += 1


# ---------------------------------------------------------------- soil

static func _soil_key(pos: Vector3) -> Vector3i:
	return Vector3i((pos / SOIL_SQUARE).floor())


## How good the soil is compared to normal for this place: 1 = normal, 0 = worn out,
## up to 1.5 with dung and ash. Left alone it slowly goes back to 1.
func soil_at(pos: Vector3) -> float:
	return _soil_now(_soil.get(_soil_key(pos), []))


func _soil_now(e: Array) -> float:
	if e.is_empty():
		return 1.0
	return move_toward(e[0], 1.0, maxf(0.0, today() - e[1]) * _t("soil_rest_per_day", 0.05))


func change_soil(pos: Vector3, by: float) -> void:
	if on("tired_soil"):
		_soil[_soil_key(pos)] = [clampf(soil_at(pos) + by, 0.0, 1.5), today()]


## Berries were picked here: how many times faster (or slower) than usual new ones grow,
## and the soil gives something away.
func harvest(pos: Vector3) -> float:
	if not on("tired_soil"):
		return 1.0
	# A little tiredness doesn't show yet.
	var speed := clampf(soil_at(pos) / 0.8, 0.15, 1.0) + maxf(0.0, soil_at(pos) - 1.0)
	change_soil(pos, -_t("soil_per_bunch", 0.06))
	return speed


## How well plants do on this land, 0 .. about 1.5, without the tiredness.
func fertility(pos: Vector3, face := -1) -> float:
	var fi := face if face >= 0 else planet.face_at(pos.normalized())
	if fi < 0:
		return 0.0
	var biome := int(planet._face_bank[fi]) if planet.is_river_face(fi) else int(planet._face_biome[fi])
	var good: float = FERTILE.get(biome, 0.0)
	if planet._face_oasis[fi] > 0:
		good = maxf(good, planet.oasis_green(fi, pos.length() - planet.radius))
	return good * (1.0 + 0.5 * planet.volcanic_soil(pos))


## Growing speed right now: soil, water and warmth.
func growing(p: Plant) -> float:
	var at := p.xf.origin
	var good := 1.0 if p.gap >= 0 else fertility(at, p.face)   # (what stood here before can grow here)
	var warm := smoothstep(0.0, 10.0, Climate.air_temp_at(at))
	var wet := lerpf(0.5, 1.0, smoothstep(0.0, 0.4, Weather.ground_wet_at(at)))
	return good * clampf(soil_at(at), 0.1, 1.5) * warm * wet


# ---------------------------------------------------------------- seeds

## Seeds lie on the ground here. Each has a small chance; how many came up is returned.
func sow(at: Vector3, seeds: int, luck := 1.0) -> int:
	if not on("seeds") or planet == null or planet.building:
		return 0
	var up := Planet.up_at(at)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	var came_up := 0
	for i in seeds:
		var chance := _t("sprout_chance", 0.3) * luck * minf(1.0, fertility(at)) * minf(1.0, soil_at(at))
		if _rng.randf() >= chance:
			continue
		var spot := at + side.rotated(up, _rng.randf() * TAU) * _rng.randf_range(0.0, 0.6)
		came_up += int(plant_bush(spot) != null)
	return came_up


## A berry bush starts as a seed here. null = no room, under water or on bare rock.
func plant_bush(at: Vector3) -> Plant:
	if plants.size() >= int(_t("most_plants", 4000)):
		return null
	var ground := planet.surface_point(at.normalized(), false)
	var water := planet.water_at(ground)
	if water["depth"] > 0.0 or fertility(ground, water["face"]) <= 0.0:
		return null
	var room := _t("bush_room_m", 1.2)
	var close := 0
	for e in planet.props_near(ground, 4.0, ["bush"]):
		if (e.xf as Transform3D).origin.distance_to(ground) < room:
			return null
		close += 1
	if close >= int(_t("most_bushes_within_4m", 3)):
		return null
	var p := Plant.new()
	p.species = "berry_bush" if planet._plants_on() else ""
	p.xf = _standing(ground, _rng.randf() * TAU, _rng.randf_range(0.8, 1.2))
	var dark := Tuning.num("props", "foliage_darkness", 0.9)
	p.tint = Color(_rng.randf_range(0.85, 1.1), _rng.randf_range(0.88, 1.08), _rng.randf_range(0.85, 1.05)) * dark
	p.face = water["face"]
	p.wait = _t("seed_days", 1.0)
	p.grow_days = _t("bush_days", 8.0)
	p.life_days = _t("bush_life_days", 60.0) * _rng.randf_range(0.7, 1.3)
	p.from_grown = true
	_add(p)
	return p


func _standing(ground: Vector3, yaw: float, size: float) -> Transform3D:
	var d := ground.normalized()
	var side := d.cross(Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT).normalized()
	return Transform3D(Basis(side, d, side.cross(d)).rotated(d, yaw).scaled_local(Vector3.ONE * size), ground - d * 0.15)


func _add(p: Plant) -> void:
	p.id = _next_id
	_next_id += 1
	p.last = today()
	plants.append(p)
	var c := Vector3i((p.xf.origin / SQUARE).floor())
	if not _squares.has(c):
		_squares[c] = []
	_squares[c].append(p)
	version += 1


func _drop(p: Plant) -> void:
	plants.erase(p)
	var c := Vector3i((p.xf.origin / SQUARE).floor())
	if _squares.has(c):
		_squares[c].erase(p)
		if _squares[c].is_empty():
			_squares.erase(c)
	version += 1


# ---------------------------------------------------------------- gaps

## One of the planet's own plants (an answer of props_near) dies. What stood there
## grows back in stages: ferns or moss first, then a berry bush, then the young tree.
func fell(e: Dictionary) -> bool:
	var index: int = e.index
	if index >= FIRST_ID:   # one of ours
		for p in plants:
			if p.id == index:
				_drop(p)
				return true
		return false
	var fi := index / 4096
	var k := index % 4096
	var gone: PackedInt32Array = planet._gaps.get(fi, PackedInt32Array())
	if gone.has(k) or plants.size() >= int(_t("most_plants", 4000)):
		return false
	gone.append(k)
	planet._gaps[fi] = gone
	planet.props.refresh_props(fi)
	var tree := TREES.has(e.type)
	var back := Plant.new()
	back.type = e.type
	back.species = e.species
	back.xf = e.xf
	back.tint = e.tint
	back.face = fi
	back.gap = k
	back.wait = _t("tree_wait_days", 12.0) if tree else 2.0
	back.grow_days = _t("tree_days", 60.0) if tree else _t("bush_days", 8.0)
	_add(back)
	if tree:
		var at: Vector3 = e.xf.origin
		var up := Planet.up_at(at)
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
		var cold: bool = e.type == "pine" or e.type == "spruce" or e.type == "birch"
		for i in 3:
			var ground := planet.surface_point((at + side.rotated(up, TAU * (i / 3.0) + _rng.randf()) * _rng.randf_range(0.6, 1.8)).normalized(), false)
			var first := Plant.new()
			first.type = "moss" if cold else "fern"
			first.species = "" if cold or not planet._plants_on() else "fern"
			first.xf = _standing(ground, _rng.randf() * TAU, _rng.randf_range(0.7, 1.1))
			first.tint = back.tint
			first.face = planet.face_at(ground.normalized(), fi)
			first.wait = 1.0 + i
			first.grow_days = 4.0
			first.life_days = back.wait + back.grow_days * 0.5
			_add(first)
		var bush := plant_bush(at + side * 1.4)
		if bush:
			bush.wait = _t("tree_wait_days", 12.0) * 0.5
			bush.from_grown = false
			bush.life_days = back.wait + back.grow_days * 0.7   # until the tree takes its light
	return true


## The land was changed by hand: gaps there are forgotten (its plants are counted anew),
## young plants move with the ground or drown.
func land_changed(faces: PackedInt32Array) -> void:
	if plants.is_empty() and planet._gaps.is_empty():
		return
	var touched := {}
	for fi in faces:
		touched[fi] = true
		planet._gaps.erase(fi)
	for p: Plant in plants.duplicate():
		if not touched.has(p.face):
			continue
		var d := p.xf.origin.normalized()
		var ground := planet.surface_point(d, false)
		if p.gap >= 0 or planet.water_at(ground)["depth"] > 0.0:
			_drop(p)
		else:
			p.xf.origin = ground - d * 0.15   # (straight up or down: near enough the same square)
			p.shown = -1
	version += 1


# ---------------------------------------------------------------- what others see

## Like Planet.props_near, for the plants kept here.
func near(pos: Vector3, r: float, types: Array = []) -> Array:
	var out := []
	if plants.is_empty():
		return out
	var a := Vector3i(((pos - Vector3.ONE * r) / SQUARE).floor())
	var b := Vector3i(((pos + Vector3.ONE * r) / SQUARE).floor())
	var size := b - a + Vector3i.ONE
	if size.x * size.y * size.z > _squares.size():   # fewer squares with plants than squares to look in
		for c: Vector3i in _squares:
			if c.x >= a.x and c.y >= a.y and c.z >= a.z and c.x <= b.x and c.y <= b.y and c.z <= b.z:
				_near_in(c, pos, r, types, out)
		return out
	for x in range(a.x, b.x + 1):
		for y in range(a.y, b.y + 1):
			for z in range(a.z, b.z + 1):
				_near_in(Vector3i(x, y, z), pos, r, types, out)
	return out


func _near_in(c: Vector3i, pos: Vector3, r: float, types: Array, out: Array) -> void:
	for p: Plant in _squares.get(c, []):
		if p.growth > 0.0 and (types.is_empty() or types.has(p.type)) and p.xf.origin.distance_to(pos) <= r:
			out.append(_entry(p))


static func _step_of(p: Plant) -> int:
	return clampi(int(p.growth * STEPS), 1, STEPS)


func _entry(p: Plant) -> Dictionary:
	var look := planet.plant_look(p.xf.origin)
	if p.shown != _step_of(p) or p.entry.get("look", "") != look:
		p.shown = _step_of(p)
		var share := lerpf(0.12, 1.0, float(p.shown) / STEPS)
		var up := p.xf.origin.normalized()
		# A small plant must not disappear in the 15 cm that big ones are sunk into the ground.
		var xf := Transform3D(p.xf.basis.scaled_local(Vector3.ONE * share), p.xf.origin + up * 0.15 * (1.0 - share))
		p.entry = {"type": p.type, "xf": xf, "index": p.id, "tint": p.tint, "species": p.species,
				"growth": float(p.shown) / STEPS, "look": look}
		p.entry["mesh"] = planet.prop_mesh(p.entry)
	return p.entry


# ---------------------------------------------------------------- time passes

func _physics_process(delta: float) -> void:
	if planet == null or sky == null or planet.building or planet._faces.is_empty():
		return
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = 1.0
	var days := maxf(0.0, today() - _last_day)
	_last_day = today()
	_grow_some()
	_digest()
	_rot()
	_slow -= 1.0
	if _slow <= 0.0:
		_slow = 5.0
		_find_ash_and_fire()
		_forget_rested_soil()
	_wild_seeds(days)
	_old_trees(days)


## A share of the plants every second, so all of them get a look twice a minute.
func _grow_some() -> void:
	for i in ceili(plants.size() / 30.0):
		if plants.is_empty():
			return
		_next = _next % plants.size()
		var p := plants[_next]
		_next += 1
		grow(p)


## Lets the time since the last look pass for one plant.
func grow(p: Plant) -> void:
	var dt := maxf(0.0, today() - p.last)
	p.last = today()
	if p.wait > 0.0:
		p.wait -= dt
		if p.wait > 0.0:
			return
		dt = -p.wait
		p.wait = 0.0
	var step := _step_of(p) if p.growth > 0.0 else 0
	if p.growth >= 1.0 or not p.from_grown:
		p.age += dt
	p.growth = clampf(p.growth + dt * growing(p) / maxf(p.grow_days, 0.01), 0.001, 1.0)
	if p.growth >= 1.0 and p.gap >= 0:
		_drop(p)
		_close_gap(p)
	elif p.life_days > 0.0 and p.age > p.life_days:
		_drop(p)
		change_soil(p.xf.origin, 0.1)
	elif _step_of(p) != step:
		version += 1


func _close_gap(p: Plant) -> void:
	var left := PackedInt32Array()
	for k in planet._gaps.get(p.face, PackedInt32Array()):
		if k != p.gap:
			left.append(k)
	if left.is_empty():
		planet._gaps.erase(p.face)
	else:
		planet._gaps[p.face] = left
	planet.props.refresh_props(p.face)


## Berries fall from ripe bushes by themselves now and then, near anyone.
func _wild_seeds(days: float) -> void:
	if days <= 0.0 or berries == null or berries._bushes.is_empty():
		return
	var many := berries._bushes.size() * _t("wild_seeds_per_bush_day", 0.02) * minf(days, 5.0)
	var n := int(many) + int(_rng.randf() < many - int(many))
	var keys := berries._bushes.keys()
	for i in mini(n, 20):
		var key: Vector3i = keys[_rng.randi() % keys.size()]
		if not berries.is_ripe(key, 0):
			continue
		var at: Vector3 = berries._bushes[key]["at"]
		var up := Planet.up_at(at)
		var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
		sow(at + side.rotated(up, _rng.randf() * TAU) * _rng.randf_range(1.3, 4.0), 1)


func _someone() -> Array:
	return get_tree().get_nodes_in_group("detail_watchers").filter(func(n): return n is Node3D)


## Now and then an old tree near somebody comes down and leaves dead wood and a gap.
func _old_trees(days: float) -> void:
	if days <= 0.0 or not on("old_trees_fall"):
		return
	var done := PackedVector3Array()
	for n: Node3D in _someone():
		var here := n.global_position
		if Array(done).any(func(q): return here.distance_to(q) < 60.0):
			continue   # a whole tribe in one place counts once
		done.append(here)
		if _rng.randf() >= _t("old_trees_per_day", 0.1) * minf(days, 5.0):
			continue
		var trees := planet.props_near(n.global_position, 35.0, TREES).filter(func(e): return not e.has("growth"))
		if trees.is_empty():
			continue
		var e: Dictionary = trees[_rng.randi() % trees.size()]
		var at: Vector3 = e.xf.origin
		if _someone().any(func(w): return w.global_position.distance_to(at) < 12.0):
			continue   # not on anyone's head
		if fell(e):
			_leave_wood(at)


func _leave_wood(at: Vector3) -> void:
	if world == null:
		return
	var up := Planet.up_at(at)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.FORWARD).normalized()
	var fwd := side.cross(up)
	for w in [["log", 0.0], ["stick", 0.7], ["stick", -0.7]]:
		var spot := planet.surface_point((at + side * float(w[1])).normalized(), false) + up * 0.25
		var o := world.spawn(w[0], spot, null, up) as SandboxObject
		o.global_basis = Basis(side, fwd, up).orthonormalized()   # lying down
		rots(o, _t("wood_rot_days", 25.0), 0.2 if w[0] == "log" else 0.05)


## Lightning hit a tree here.
func struck(at: Vector3, hit_tree: bool) -> void:
	if not hit_tree:
		return
	var best := {}
	var foot := planet.surface_point(at.normalized(), false)
	for e in planet.props_near(foot, 4.0, TREES):
		if best.is_empty() or e.xf.origin.distance_to(foot) < best.xf.origin.distance_to(foot):
			best = e
	if not best.is_empty() and fell(best):
		change_soil(foot, 0.2)


# ---------------------------------------------------------------- rot, dung, ash

## This thing turns into soil after so many days on the ground.
func rots(o: SandboxObject, days: float, soil: float, seeds := 0) -> void:
	_rotting.append([o, today() + days, soil, seeds])
	_known[o.get_instance_id()] = true


## A bunch of berries lay around until it went bad.
func fruit_rotted(at: Vector3) -> void:
	change_soil(at, 0.03)
	sow(at, 3)


func _rot() -> void:
	for i in range(_rotting.size() - 1, -1, -1):
		var e: Array = _rotting[i]
		var o: SandboxObject = e[0] if is_instance_valid(e[0]) else null
		if o != null and not o.is_queued_for_deletion() and (today() < e[1] or o.hands_holding > 0 or o.burning):
			continue
		_rotting.remove_at(i)
		if o == null or o.is_queued_for_deletion():
			continue   # burnt, eaten or deleted
		_known.erase(o.get_instance_id())
		if planet.water_at(o.global_position)["depth"] <= 0.0:
			change_soil(o.global_position, e[2])
			sow(o.global_position, e[3], 1.5)
		o.queue_free()


## What everybody ate comes out again half a day later, seeds included.
func _digest() -> void:
	for n in _someone():
		var b := n as AgentBody
		if b == null or b.gut.is_empty() or today() < b.gut["day"] + _t("digest_days", 0.5):
			continue
		if b.resting or not b.is_on_floor():
			continue   # not lying down, and not in the air
		var seeds := mini(int(roundf(b.gut["fruit_kg"] * _t("seeds_per_kg", 10.0))), 5)
		b.gut = {}
		if not on("poop") or b.in_water or world == null:
			continue
		var up := b.up_dir()
		var at := planet.surface_point((b.global_position - b.heading * 0.45).normalized(), false) + up * 0.05
		rots(world.spawn("dung", at, null, up) as SandboxObject, _t("dung_rot_days", 1.5), _t("dung_soil", 0.3), seeds)
		b.event.emit("Pooped")


## Ash on the ground feeds the soil. Bushes and ferns touching a fire burn down.
func _find_ash_and_fire() -> void:
	var fires := PackedVector3Array()
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o):
			continue
		if o.burning:
			fires.append(o.global_position)
		elif o.mat.name == "ash" and not _known.has(o.get_instance_id()):
			rots(o, _t("ash_days", 1.0), _t("ash_soil", 0.15))
	if not on("fire_clears_plants"):
		return
	for at in fires:
		for e in planet.props_near(at, 0.6, ["bush", "fern", "moss"]):
			if _rng.randf() < 0.3 and fell(e):
				change_soil(at, _t("ash_soil", 0.15))


func _forget_rested_soil() -> void:
	for c in _soil.keys():
		if is_equal_approx(_soil_now(_soil[c]), 1.0):
			_soil.erase(c)


# ---------------------------------------------------------------- pictures

func _process(delta: float) -> void:
	_draw_wait -= delta
	if not draw or _draw_wait > 0.0 or planet == null or planet.building:
		return
	_draw_wait = 1.0
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var at := cam.global_position
	var look := planet.plant_look(at)
	if _drawn == version and _drawn_look == look and _drawn_from.distance_to(at) < 30.0:
		return
	_drawn = version
	_drawn_look = look
	_drawn_from = at
	_draw_plants(at)


func _draw_plants(at: Vector3) -> void:
	for n in _nodes:
		n.queue_free()
	_nodes.clear()
	var by_mesh := {}
	for e in near(at, Tuning.num("props", "small_prop_view_distance_m", 200.0) + 30.0):
		if not by_mesh.has(e.mesh):
			by_mesh[e.mesh] = []
		by_mesh[e.mesh].append(e)
	for mesh: Mesh in by_mesh:
		var list: Array = by_mesh[mesh]
		var middle: Vector3 = list[0].xf.origin
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = mesh
		mm.instance_count = list.size()
		for i in list.size():
			var xf: Transform3D = list[i].xf
			mm.set_instance_transform(i, Transform3D(xf.basis, xf.origin - middle))
			mm.set_instance_color(i, list[i].tint)
		var node := MultiMeshInstance3D.new()
		node.multimesh = mm
		node.material_override = planet._props_material
		node.position = middle
		add_child(node)
		_nodes.append(node)


# ---------------------------------------------------------------- save / load

## Everything to remember, with times counted from now (the clock starts again after loading).
func to_save() -> Dictionary:
	var list := []
	for p in plants:
		list.append([p.type, p.species, p.xf, p.tint, p.face, p.gap, p.wait - (today() - p.last), p.growth, p.grow_days, p.life_days, p.age, p.from_grown])
	var soil := {}
	for c in _soil:
		soil[c] = _soil_now(_soil[c])
	return {"plants": list, "soil": soil}


func restore(d: Dictionary) -> void:
	clear()
	for s in d.get("plants", []):
		var p := Plant.new()
		p.type = s[0]; p.species = s[1]; p.xf = s[2]; p.tint = s[3]; p.face = s[4]; p.gap = s[5]
		p.wait = s[6]; p.growth = s[7]; p.grow_days = s[8]; p.life_days = s[9]; p.age = s[10]; p.from_grown = s[11]
		_add(p)
	for c in d.get("soil", {}):
		_soil[c] = [d["soil"][c], today()]
