class_name PlantSpawner
extends Node
## Puts touchable physics plants on the planet's trees, but only near agents.
## The planet keeps drawing every tree as a static picture with a trunk
## collider; when an agent comes within `spawn_radius` of a tree, this adds the
## parts an agent could grab there: low leafy branches, hanging vines, and a
## few saplings around it. When everyone has left (`despawn_radius`), untouched
## parts are removed again. Same tree = same plants every time (seeded by the
## tree's index), so nothing pops around.
##
## Needs a source with props_near(pos, r, types) -> [{type, xf, index}]
## (Planet, PR 13). Agents are found in the "detail_watchers" and
## "physics_focus" groups. Numbers are in physics_tuning.json under "plant_spawner".

var world: PhysicsSandboxWorld
var source: Object
var _live: Dictionary = {}      ## prop index -> {parts: [FlexBody], at: Vector3}
var _timer := 0.0

## What grows on which tree: branches [count, height range m, length m, thickness m, leaves],
## vines [count, top as a fraction of tree height, length m], saplings around it.
const RECIPES := {
	"jungle":   {"branches": [2, 1.5, 2.4, 1.2, 0.022, 10], "vines": [3, 0.55, 3.0], "saplings": 1, "height": 9.0, "trunk": 0.25},
	"emergent": {"branches": [2, 1.6, 2.4, 1.4, 0.03, 12], "vines": [4, 0.3, 4.0], "saplings": 1, "height": 18.0, "trunk": 0.5},
	"tree":     {"branches": [3, 1.5, 2.3, 1.0, 0.02, 10], "vines": [0, 0.0, 0.0], "saplings": 1, "height": 7.0, "trunk": 0.2},
	"birch":    {"branches": [2, 1.6, 2.3, 0.9, 0.016, 10], "vines": [0, 0.0, 0.0], "saplings": 0, "height": 8.0, "trunk": 0.15},
	"spruce":   {"branches": [3, 1.2, 2.2, 0.9, 0.018, 0], "vines": [0, 0.0, 0.0], "saplings": 1, "height": 9.0, "trunk": 0.2},
	"pine":     {"branches": [2, 1.4, 2.2, 0.9, 0.018, 0], "vines": [0, 0.0, 0.0], "saplings": 1, "height": 9.0, "trunk": 0.2},
}


func _physics_process(delta: float) -> void:
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = float(SandboxPhysics.t("plant_spawner", "check_every_s", 1.0))
	if source == null or not is_instance_valid(source) or world == null:
		return
	if source.get("building"):
		return
	var watchers: Array = []
	for g in ["detail_watchers", "physics_focus"]:
		for n in get_tree().get_nodes_in_group(g):
			if n is Node3D and not watchers.has(n):
				watchers.append(n)
	update_near(watchers.map(func(n): return (n as Node3D).global_position))


## One pass: spawn around these points, clean up where nobody is.
func update_near(points: Array) -> void:
	var r_in: float = SandboxPhysics.t("plant_spawner", "spawn_radius", 25.0)
	var r_out: float = SandboxPhysics.t("plant_spawner", "despawn_radius", 40.0)
	var cap: int = int(SandboxPhysics.t("plant_spawner", "max_trees", 80))
	var types: Array = RECIPES.keys()
	for p in points:
		for prop in source.props_near(p, r_in, types):
			var idx: int = prop["index"]
			if _live.has(idx) or _live.size() >= cap:
				continue
			_live[idx] = {"parts": _grow(prop), "at": (prop["xf"] as Transform3D).origin}
	for idx in _live.keys():
		var e: Dictionary = _live[idx]
		var near := false
		for p in points:
			if (p as Vector3).distance_to(e["at"]) < r_out:
				near = true
				break
		if not near:
			_remove(idx)


func live_count() -> int:
	return _live.size()


func parts_of(prop_index: int) -> Array:
	return _live.get(prop_index, {}).get("parts", [])


func _grow(prop: Dictionary) -> Array:
	var recipe: Dictionary = RECIPES[prop["type"]]
	var xf: Transform3D = prop["xf"]
	var scale := xf.basis.get_scale().y
	var base := xf.origin
	var up := -SandboxPhysics.gravity_at(base).normalized()
	if up == Vector3.ZERO:
		up = xf.basis.y.normalized()
	var rng := RandomNumberGenerator.new()
	rng.seed = int(prop["index"]) * 7919 + 17
	var side := up.cross(Vector3.RIGHT if absf(up.dot(Vector3.RIGHT)) < 0.9 else Vector3.FORWARD).normalized()
	var trunk: float = recipe["trunk"] * scale
	var parts: Array = []
	var br: Array = recipe["branches"]
	for k in int(br[0]):
		var dir := side.rotated(up, rng.randf() * TAU)
		var h := rng.randf_range(br[1], br[2])
		var start := base + up * h + dir * trunk
		# Slightly upward, like real side branches; droops under its own weight.
		parts.append(world.grow_branch(start, (dir + up * 0.25).normalized(), br[3] * rng.randf_range(0.8, 1.2), br[4], int(br[5]), self))
	var vn: Array = recipe["vines"]
	for k in int(vn[0]):
		var dir := side.rotated(up, rng.randf() * TAU)
		var top_h: float = recipe["height"] * scale * vn[1]
		var top := base + up * top_h + dir * (trunk + rng.randf_range(0.4, 1.5))
		# Long enough to reach down to where a standing agent can grab it.
		var length := minf(vn[2], top_h - 1.2)
		if length > 1.0:
			parts.append(world.hang_vine(top, length, self))
	for k in int(recipe["saplings"]):
		var dir := side.rotated(up, rng.randf() * TAU)
		var at := base + dir * rng.randf_range(1.5, 4.0)
		if source.has_method("surface_point"):
			at = source.surface_point(at.normalized(), false)
		parts.append(world.plant_sapling(at - up * 0.05, up, rng.randf_range(1.2, 2.0), self))
	return parts


## Removes a tree's plants. Parts an agent has pulled off, broken off or is
## holding stay in the world as normal loose things.
func _remove(idx: int) -> void:
	for fb in _live[idx]["parts"]:
		if not is_instance_valid(fb):
			continue
		if _taken(fb):
			continue
		fb.queue_free()
	_live.erase(idx)


func _taken(fb: FlexBody) -> bool:
	if fb.has_moving_pins():
		return true
	if fb.rest_pull.size() == fb.pos.size():
		return false   # still a rooted plant
	# A hanging vine still hangs if its top is pinned.
	return not fb.pins.has(0)
