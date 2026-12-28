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
var _around: Dictionary = {}    ## patch of land (CELL wide) -> [trees an agent anywhere in it could be near, checks left]

## Searching the planet for trees is slow, and an agent mostly stays where it is. So the
## search is done once per patch of land and kept while anyone is in that patch.
const CELL := 8.0
const KEEP_CHECKS := 20         ## then it looks again, in case trees were planted or removed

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
	# A few trees per pass, nearest first: arriving in a rainforest must not
	# build 200 plants in one frame. Nothing to look for while the cap is full.
	var per_pass: int = int(SandboxPhysics.t("plant_spawner", "trees_per_pass", 6))
	var todo: Array = []
	if _live.size() < cap:
		var trees_in := _trees_around(points, r_in, types)
		for p in points:
			for prop in trees_in[_cell_of(p)]:
				if prop.has("growth"):
					continue   # a young tree has nothing to grab yet
				var d := (p as Vector3).distance_squared_to((prop["xf"] as Transform3D).origin)
				if d <= r_in * r_in and not _live.has(prop["index"]):
					todo.append([d, prop])
	todo.sort_custom(func(a, b): return a[0] < b[0])
	for t in todo:
		var prop: Dictionary = t[1]
		var idx: int = prop["index"]
		if per_pass <= 0 or _live.size() >= cap:
			break
		if _live.has(idx):
			continue   # two watchers near the same tree
		per_pass -= 1
		var parts := _grow(prop)
		# They grow in their resting shape: start asleep, wake when touched.
		for fb in parts:
			if fb is FlexBody:
				fb.start_asleep()
		_live[idx] = {"parts": parts, "at": (prop["xf"] as Transform3D).origin}
	for idx in _live.keys():
		var e: Dictionary = _live[idx]
		var near := false
		for p in points:
			if (p as Vector3).distance_to(e["at"]) < r_out:
				near = true
				break
		if not near:
			_remove(idx)


func _cell_of(p: Vector3) -> Vector3i:
	return Vector3i((p / CELL).floor())


## For every patch of land with someone in it: all trees within r of any spot in it.
func _trees_around(points: Array, r: float, types: Array) -> Dictionary:
	var found := {}
	var kept := {}
	for p in points:
		var c := _cell_of(p)
		if kept.has(c):
			continue
		if _around.has(c) and _around[c][1] > 0:
			kept[c] = [_around[c][0], _around[c][1] - 1]
		else:
			var middle := (Vector3(c) + Vector3.ONE * 0.5) * CELL
			kept[c] = [source.props_near(middle, r + CELL * 0.87, types), KEEP_CHECKS]
		found[c] = kept[c][0]
	_around = kept   # patches everybody has left are forgotten
	return found


## Call when all plants were deleted from outside (new planet), so the trees
## near agents get theirs again.
func forget_all() -> void:
	_live.clear()
	_around.clear()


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
	# The planet's trunk collider can be fatter than the picture's trunk (roots,
	# buttresses). A branch or vine growing inside it fought its way out every
	# step forever (never slept: a rainforest took ~1 s per frame). So measure
	# where the collider's surface really is.
	trunk = maxf(trunk, _trunk_surface(base, up, side))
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
		# Hang only in clear air: not starting inside another trunk, and ending
		# well above the ground (on a slope the ground under it is higher).
		var clear := _clear_drop(top, -up, length + 0.5)
		if clear < 0.0:
			continue
		length = minf(length, clear - 0.5)
		if length > 1.0:
			parts.append(world.hang_vine(top, length, self))
	for k in int(recipe["saplings"]):
		var dir := side.rotated(up, rng.randf() * TAU)
		var at := base + dir * rng.randf_range(1.5, 4.0)
		if source.has_method("surface_point"):
			at = source.surface_point(at.normalized(), false)
		parts.append(world.plant_sapling(at - up * 0.05, up, rng.randf_range(1.2, 2.0), self))
	return parts


## How far straight down from `from` is free (-1 if it starts inside something).
func _clear_drop(from: Vector3, down: Vector3, reach: float) -> float:
	var space := world.get_world_3d().direct_space_state
	var pq := PhysicsPointQueryParameters3D.new()
	pq.position = from
	pq.collision_mask = 1
	for hit in space.intersect_point(pq, 4):
		var col := hit["collider"] as CollisionObject3D
		if col and not col.shape_owner_get_shape(col.shape_find_owner(int(hit["shape"])), 0) is ConcavePolygonShape3D:
			return -1.0   # inside a trunk (the terrain mesh always "contains" points)
	# A fat test (15 cm around the vine): a vine grazing a neighbour's trunk
	# kept snagging and jerking on it and never slept.
	var sq := PhysicsShapeQueryParameters3D.new()
	var ball := SphereShape3D.new()
	ball.radius = 0.15
	sq.shape = ball
	sq.collision_mask = 1
	sq.transform = Transform3D(Basis(), from)
	sq.motion = down * reach
	var frac := space.cast_motion(sq)
	return reach * frac[0]


## Distance from the trunk's axis to its collider surface (largest of a few
## directions), found with rays from outside towards the axis. 0 if no collider.
func _trunk_surface(base: Vector3, up: Vector3, side: Vector3) -> float:
	if not world.is_inside_tree():
		return 0.0
	var space := world.get_world_3d().direct_space_state
	var best := 0.0
	for h in [0.6, 1.8, 3.0]:
		for k in 4:
			var d := side.rotated(up, TAU * k / 4.0)
			var axis: Vector3 = base + up * float(h)
			var q := PhysicsRayQueryParameters3D.create(axis + d * 2.5, axis, 1)
			var hit := space.intersect_ray(q)
			if hit.is_empty():
				continue
			var r: float = ((hit["position"] as Vector3) - axis).length()
			if r < 2.4:
				best = maxf(best, r)
	return best + 0.05 if best > 0.0 else 0.0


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
