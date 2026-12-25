class_name Smell
extends RefCounted
## The nose of one body: how strongly each of 8 kinds of scent reaches it right now.
## The brain gets 8 bare numbers. It is never told what they belong to or where they
## come from: it has to walk, notice whether a scent gets stronger, and feel the wind.
##
## Scents spread through the air and drift with the wind. In calm air you smell a thing
## equally well from all sides. In wind the scent trails off downwind in a long plume and
## hardly gets upwind at all. This is the standard formula for something that leaks into
## moving air and mixes with it, so there is no air simulation and it costs next to nothing.
##
## Numbers and which thing smells of what: tuning.cfg, [smell] and [smell_of].

const SCENTS := ["fruit", "green", "smoke", "damp", "salt", "flesh", "resin", "body"]   ## scent_a .. scent_h, names only for us
const WATER_RINGS := [3.0, 8.0, 20.0, 45.0]   ## metres around the nose where it "asks" for water
const WATER_SIDES := 10
const REFRESH_FRAMES := 30                     ## loose things are listed again this often

## Everything loose that smells, shared by all noses: [thing, scents].
static var _things: Array = []
static var _listed_at := -1000000

## The same for the C code in native/ (12 numbers each: place, reach, 8 scents), with the
## berries and the agents. Shared by all noses and made again twice per game second: scents
## don't change faster than that, and making it is slow with hundreds of things around.
static var _rows := PackedFloat32Array()
static var _rows_at := -1
static var _rows_for: Array = []
static var _rows_berries: BerryBushes = null
static var _row_of := {}                       ## agent -> its row

var body: Node3D           ## its own smell doesn't count
var planet: Planet
var berries: BerryBushes   ## berries still on bushes (null = none)

var _water: Array = []     ## [point, scents], water around the last place
var _water_from := Vector3.INF
var _water_rows := PackedFloat32Array()


func _init(p_body: Node3D, p_planet: Planet) -> void:
	body = p_body
	planet = p_planet


## The 8 scents at this point, each 0 (nothing) to 1 (overwhelming).
func sniff(nose: Vector3) -> PackedFloat32Array:
	if not LidarEyes.can_smell():
		return slow_sniff(nose)
	var wind := Climate.wind_at(nose)
	var faint := Tuning.num("smell", "faintest", 0.01)
	_list_things()
	_make_rows(body.get_tree())
	_look_for_water(nose)
	return ClassDB.class_call_static("LidarCore", "smell", PackedFloat32Array([nose.x, nose.y, nose.z, wind.x, wind.y, wind.z,
			Tuning.num("smell", "mixing", 1.0) + Tuning.num("smell", "mixing_per_wind", 0.15) * wind.length(),
			faint, log(1.0 + Tuning.num("smell", "strongest", 10.0) / faint), _row_of.get(body, -1)]), _rows, _water_rows)


func _make_rows(tree: SceneTree) -> void:
	var now := Engine.get_physics_frames()
	if _rows_at >= 0 and now >= _rows_at and now - _rows_at < Engine.physics_ticks_per_second / 2 and is_same(_rows_for, _things) and _rows_berries == berries:
		return
	_rows_at = now
	_rows_for = _things
	_rows_berries = berries
	_rows.clear()
	_row_of.clear()
	for other in tree.get_nodes_in_group(SandboxPhysics.FOCUS_GROUP):
		if other is AgentBody:
			_row_of[other] = _rows.size() / 12
			_add_row(_rows, other.global_position, 0.0, _scents_of("agent"))
	var hanging := {}
	if berries:
		for at in berries.all_bunches():
			_add_row(_rows, at, Tuning.num("smell", "berries_reach_m", 45.0), _scents_of("berry_bunch"))
		for o in berries._live.values():
			hanging[o] = true
	for t in _things:
		if is_instance_valid(t[0]) and not hanging.has(t[0]):
			_add_row(_rows, _where(t[0]), 0.0, t[1])


static func _add_row(rows: PackedFloat32Array, at: Vector3, reach: float, scents: Array) -> void:
	rows.append_array(PackedFloat32Array([at.x, at.y, at.z, reach]))
	for i in SCENTS.size():
		rows.append(float(scents[i]) if i < scents.size() else 0.0)


## The same without the plug-in in native/, and the readable version of its sums.
func slow_sniff(nose: Vector3) -> PackedFloat32Array:
	var wind := Climate.wind_at(nose)
	var mixing := Tuning.num("smell", "mixing", 1.0) + Tuning.num("smell", "mixing_per_wind", 0.15) * wind.length()
	var air := PackedFloat32Array()
	air.resize(SCENTS.size())
	_list_things()
	var hanging := {}
	if berries:
		var fruit := _scents_of("berry_bunch")
		for at in berries.bunches_near(nose, Tuning.num("smell", "berries_reach_m", 45.0)):
			_add(air, fruit, carried(at, nose, wind, mixing))
		for o in berries._live.values():   # hanging ones that are real objects: counted just now
			hanging[o] = true
	for t in _things:
		if not is_instance_valid(t[0]) or hanging.has(t[0]):
			continue
		_add(air, t[1], carried(_where(t[0]), nose, wind, mixing))
	for other in body.get_tree().get_nodes_in_group(SandboxPhysics.FOCUS_GROUP):
		if other is AgentBody and other != body:
			_add(air, _scents_of("agent"), carried(other.global_position, nose, wind, mixing))
	_look_for_water(nose)
	for w in _water:
		_add(air, w[1], carried(w[0], nose, wind, mixing))
	# Noses work in steps of "ten times more", like ears: a faint trail is noticed and a
	# strong one doesn't drown everything.
	var faint := Tuning.num("smell", "faintest", 0.01)
	var full := log(1.0 + Tuning.num("smell", "strongest", 10.0) / faint)
	for i in air.size():
		air[i] = clampf(log(1.0 + air[i] / faint) / full, 0.0, 1.0)
	return air


## Share of a scent that gets from `from` to `nose`. `mixing` = how fast it spreads into the air.
static func carried(from: Vector3, nose: Vector3, wind: Vector3, mixing: float) -> float:
	var way := nose - from
	var r := maxf(way.length(), 0.3)
	var speed := wind.length()
	var share := 1.0 / (4.0 * PI * mixing * r)
	if speed > 0.01:
		share *= exp(-(r - way.dot(wind) / speed) * speed / (2.0 * mixing))
	return share


static func _scents_of(what: String) -> Array:
	return Tuning.get_list("smell_of", what, [])


static func _add(air: PackedFloat32Array, scents: Array, share: float) -> void:
	for i in mini(scents.size(), air.size()):
		air[i] += float(scents[i]) * share


static func _where(thing: Node3D) -> Vector3:
	if thing is FlexBody:
		return thing.world(thing.pos.size() / 2) if thing.pos.size() > 0 else thing.origin
	return thing.global_position


## Loose things that smell. Most things in the world are stones and dead wood, so this
## short list is what keeps many noses cheap.
static func _list_things() -> void:
	var now := Engine.get_physics_frames()
	if now - _listed_at < REFRESH_FRAMES and now >= _listed_at:
		return
	_listed_at = now
	_rows_at = -1
	_things.clear()
	for o in SandboxPhysics.objects + SandboxPhysics.flex_bodies:
		if not is_instance_valid(o) or o.mat == null:
			continue
		var scents := _scents_of("fire" if o.burning else String(o.mat.name))
		if not scents.is_empty():
			_things.append([o, scents])


## Water smells too: damp earth at fresh water, salt at the sea. Asked again only after
## walking a bit, because water stays where it is.
func _look_for_water(nose: Vector3) -> void:
	if planet == null or nose.distance_to(_water_from) < 2.0:
		return
	_water_from = nose
	_water.clear()
	_water_rows.clear()
	var up := Planet.up_at(nose)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.UP).normalized()
	for ring: float in WATER_RINGS:
		for k in WATER_SIDES:
			var there := nose + side.rotated(up, TAU * k / WATER_SIDES) * ring
			if planet.water_at(there)["depth"] == -INF:
				continue   # no water anywhere near that spot: spares the slow look at the fine ground
			var ground := planet.surface_point(there.normalized(), false)
			var w := planet.water_at(ground)
			if w["depth"] <= 0.0:
				continue
			var scents: Array = []
			# Each point stands for the patch of water around it, bigger further out.
			for s in _scents_of("fresh_water" if w["fresh"] else "sea"):
				scents.append(float(s) * ring * ring / 100.0)
			_water.append([ground + up * maxf(0.0, w["depth"]), scents])
			_add_row(_water_rows, _water[-1][0], 0.0, scents)
