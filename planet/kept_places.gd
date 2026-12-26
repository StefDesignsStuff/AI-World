class_name KeptPlaces
extends RefCounted
## Keeps the pictures of places everybody has left, so coming back doesn't build them
## again: shaped ground, grown plants, grass. Only pictures: a kept place has no
## collision, so it costs memory but no physics.
## When it is full, what was left or used longest ago goes first.
## A piece is kept under a Vector3i: (kind, which one, variant).

enum { FACE, GROUND, ROOT, PLANTS, GRASS }

var limit := 0          # bytes; 0 = keep nothing
var used := 0
var _things := {}       # key -> [thing, bytes], oldest first

## For tests and the HUD.
var found := 0
var missed := 0


func _init() -> void:
	limit = int(Tuning.num("kept", "memory_mb", 5120.0) * 1048576.0)


## Looks at a kept thing (it stays kept, and counts as just used). null = not kept.
func peek(key: Vector3i) -> Variant:
	var e: Array = _things.get(key, [])
	if e.is_empty():
		missed += 1
		return null
	found += 1
	_things.erase(key)
	_things[key] = e
	return e[0]


## Is it kept? (Doesn't count as using it.)
func has(key: Vector3i) -> bool:
	return _things.has(key)


## Takes a thing out, to use it again. null = not kept.
func take(key: Vector3i) -> Variant:
	var e: Array = _things.get(key, [])
	if e.is_empty():
		missed += 1
		return null
	found += 1
	_things.erase(key)
	used -= e[1]
	return e[0]


## Keeps a thing: data, or an Array of nodes (they get hidden).
func keep(key: Vector3i, thing: Variant, bytes: int) -> void:
	drop(key)
	bytes += 256
	if _is_nodes(key):
		for n: Node3D in thing:
			n.visible = false
	_things[key] = [thing, bytes]
	used += bytes
	while used > limit and not _things.is_empty():
		for oldest: Vector3i in _things:
			drop(oldest)
			break


## Marks a thing as just used (its place is being left now).
func touch(key: Vector3i) -> void:
	if _things.has(key):
		var e: Array = _things[key]
		_things.erase(key)
		_things[key] = e


## Forgets a thing that is no longer right (edited ground, another season).
func drop(key: Vector3i) -> void:
	if not _things.has(key):
		return
	var e: Array = _things[key]
	_things.erase(key)
	used -= e[1]
	if _is_nodes(key):
		for n in e[0]:
			if is_instance_valid(n):
				n.queue_free()


func clear() -> void:
	for key: Vector3i in _things.keys():
		drop(key)


static func _is_nodes(key: Vector3i) -> bool:
	return key.x == PLANTS or key.x == GRASS


## How much memory these packed arrays take. Godot rounds each one up to a power of two.
static func bytes_of_arrays(arrays: Array) -> int:
	var b := 0
	for a: Variant in arrays:
		var one := 0
		match typeof(a):
			TYPE_PACKED_VECTOR3_ARRAY: one = 12
			TYPE_PACKED_COLOR_ARRAY: one = 16
			TYPE_PACKED_VECTOR2_ARRAY: one = 8
			_: continue
		if a.size() > 0:
			b += nearest_po2(a.size() * one + 16)
	return b


## About how much memory these plant/grass pictures take (measured with a real
## renderer: ~13 KB for each, plus every plant's place and colour).
static func bytes_of(nodes: Array) -> int:
	var b := 0
	for n: MultiMeshInstance3D in nodes:
		b += 13000 + n.multimesh.instance_count * 64
	return b
