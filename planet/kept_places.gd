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
	limit = int(Tuning.num("kept", "memory_mb", 1024.0) * 1048576.0)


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


## About how much memory these plant/grass pictures take.
static func bytes_of(nodes: Array) -> int:
	var b := 0
	for n: MultiMeshInstance3D in nodes:
		b += 2048 + n.multimesh.instance_count * 64
	return b
