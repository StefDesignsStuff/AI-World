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

## Callable(pos: Vector3) -> Vector3: wind in m/s, pointing where the air goes. Empty =
## the weather's wind if there is weather, else calm air.
static var wind_provider := Callable()
static var _weather: Script
static var _looked_for_weather := false

## Everything loose that smells, shared by all noses: [thing, scents].
static var _things: Array = []
static var _listed_at := -1000000

var body: Node3D           ## its own smell doesn't count
var planet: Planet
var berries: BerryBushes   ## berries still on bushes (null = none)

var _water: Array = []     ## [point, scents], water around the last place
var _water_from := Vector3.INF


func _init(p_body: Node3D, p_planet: Planet) -> void:
	body = p_body
	planet = p_planet


static func wind_at(pos: Vector3) -> Vector3:
	if wind_provider.is_valid():
		return wind_provider.call(pos)
	if not _looked_for_weather:
		_looked_for_weather = true
		if ResourceLoader.exists("res://sky/weather.gd"):
			_weather = load("res://sky/weather.gd")
	return _weather.call("wind_at", pos) if _weather else Vector3.ZERO


## The 8 scents at this point, each 0 (nothing) to 1 (overwhelming).
func sniff(nose: Vector3) -> PackedFloat32Array:
	var wind := wind_at(nose)
	var air := PackedFloat32Array()
	air.resize(SCENTS.size())
	_list_things()
	var hanging := {}
	if berries:
		var fruit := _scents_of("berry_bunch")
		for at in berries.bunches_near(nose, Tuning.num("smell", "berries_reach_m", 45.0)):
			_add(air, fruit, carried(at, nose, wind))
		for o in berries._live.values():   # hanging ones that are real objects: counted just now
			hanging[o] = true
	for t in _things:
		if not is_instance_valid(t[0]) or hanging.has(t[0]):
			continue
		_add(air, t[1], carried(_where(t[0]), nose, wind))
	for other in body.get_tree().get_nodes_in_group(SandboxPhysics.FOCUS_GROUP):
		if other is AgentBody and other != body:
			_add(air, _scents_of("agent"), carried(other.global_position, nose, wind))
	_look_for_water(nose)
	for w in _water:
		_add(air, w[1], carried(w[0], nose, wind))
	# Noses work in steps of "ten times more", like ears: a faint trail is noticed and a
	# strong one doesn't drown everything.
	var faint := Tuning.num("smell", "faintest", 0.01)
	var full := log(1.0 + Tuning.num("smell", "strongest", 10.0) / faint)
	for i in air.size():
		air[i] = clampf(log(1.0 + air[i] / faint) / full, 0.0, 1.0)
	return air


## Share of a scent that gets from `from` to `nose`.
static func carried(from: Vector3, nose: Vector3, wind: Vector3) -> float:
	var way := nose - from
	var r := maxf(way.length(), 0.3)
	var speed := wind.length()
	var mixing := Tuning.num("smell", "mixing", 1.0) + Tuning.num("smell", "mixing_per_wind", 0.15) * speed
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
		return thing.pos[thing.pos.size() / 2] if thing.pos.size() > 0 else thing.global_position
	return thing.global_position


## Loose things that smell. Most things in the world are stones and dead wood, so this
## short list is what keeps many noses cheap.
static func _list_things() -> void:
	var now := Engine.get_physics_frames()
	if now - _listed_at < REFRESH_FRAMES and now >= _listed_at:
		return
	_listed_at = now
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
	var up := Planet.up_at(nose)
	var side := up.cross(Vector3.RIGHT if absf(up.x) < 0.9 else Vector3.UP).normalized()
	for ring: float in WATER_RINGS:
		for k in WATER_SIDES:
			var ground := planet.surface_point((nose + side.rotated(up, TAU * k / WATER_SIDES) * ring).normalized(), false)
			var w := planet.water_at(ground)
			if w["depth"] <= 0.0:
				continue
			var scents: Array = []
			# Each point stands for the patch of water around it, bigger further out.
			for s in _scents_of("fresh_water" if w["fresh"] else "sea"):
				scents.append(float(s) * ring * ring / 100.0)
			_water.append([ground + up * maxf(0.0, w["depth"]), scents])
