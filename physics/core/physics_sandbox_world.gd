class_name PhysicsSandboxWorld
extends Node3D
## Drop one of these into any scene (test scene or the planet) to run the sandbox
## physics: ropes, heat and fire, friction locks and detail-near-agents LOD.
## Spawned objects and ropes can live anywhere in the tree.

@export var lod_enabled := true

var thermal := ThermalSystem.new()
var flex := FlexSystem.new()
var lod := PhysicsLOD.new()
var rate := StepRate.new()   ## physics steps per second, picked from what is going on
var plants: PlantSpawner = null   ## touchable plants on trees near agents (made if a planet is found)
@export var spawn_plants := true


func _ready() -> void:
	process_physics_priority = -10   # run before bodies read their contacts
	_find_plant_source.call_deferred()


## Next to a planet that can list its trees (props_near), start the plant
## spawner. Nothing to wire up in main.gd.
func _find_plant_source() -> void:
	if not spawn_plants or plants != null or get_parent() == null:
		return
	for n in get_parent().get_children():
		if n.has_method("props_near"):
			plants = PlantSpawner.new()
			plants.name = "Plants"
			plants.world = self
			plants.source = n
			add_child(plants)
			return


func _physics_process(delta: float) -> void:
	if lod_enabled:
		lod.step(delta, get_tree())
	flex.step(delta, get_world_3d().direct_space_state)
	_step_bonds(delta)
	thermal.step(delta)
	_catch_fallen(delta)
	rate.step(delta, flex.last_active, get_tree(), flex.last_in_hand)


var _ground: Node = null      ## a sibling with surface_point(dir, on_water) (the planet)
var _ground_looked := false
var _catch_age := 0.0
var fallen_caught := 0        ## things put back on top of the ground so far


## Safety net: a small stone now and then drops through the ground (seen in the
## 100-agent test: 1 to 3 of 400 things, falling for ever at 33 m/s, which also
## held the world at 90 steps a second). Anything more than catch_depth under
## the ground goes back on top, still. Fast movers are checked every step, the
## rest every catch_every_s.
func _catch_fallen(delta: float) -> void:
	if not _ground_looked:
		_ground_looked = true
		if get_parent() != null:
			for n in get_parent().get_children():
				if n.has_method("surface_point"):
					_ground = n
					break
	if _ground == null or not is_instance_valid(_ground):
		return
	_catch_age += delta
	var all := _catch_age >= float(SandboxPhysics.t("world", "catch_every_s", 1.0))
	if all:
		_catch_age = 0.0
	var depth: float = SandboxPhysics.t("world", "catch_depth", 1.0)
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.freeze or o.sleeping or o.dormant:
			continue
		if not all and o.linear_velocity.length_squared() < 4.0:
			continue
		var p: Vector3 = o.global_position
		var g: Vector3 = _ground.surface_point(p.normalized(), false)
		if p.length() < g.length() - depth - o.max_dimension():
			var up := g.normalized()
			o.global_position = g + up * (o.max_dimension() * 0.5 + 0.05)
			o.linear_velocity = Vector3.ZERO
			o.angular_velocity = Vector3.ZERO
			fallen_caught += 1


func _step_bonds(delta: float) -> void:
	for b in SandboxPhysics.bonds.duplicate():
		if not b.is_valid() or not b.apply_weld(delta):
			SandboxPhysics.bonds.erase(b)


## God power: spawn items. Returns the new object or rope.
## `up` is "up" at that spot (on the planet: Planet.up_at(at)), so vines lie flat
## and saplings grow straight up.
func spawn(kind: String, at: Vector3, parent: Node = null, up: Vector3 = Vector3.UP) -> Node3D:
	var n := ObjectFactory.make(kind, at, up)
	if n == null:
		return null
	(parent if parent else self).add_child(n)
	if not (n is FlexBody):
		n.global_position = at
		# After the caller has turned it the way it wants (end of this frame).
		(n as SandboxObject).lift_clear.call_deferred(up)
	return n


# ---------------------------------------------------------------- plants
# For the planet: bendy plant parts that agents can pull, shake, break and
# take. They sleep (cost nothing) until something touches them, and far from
# agents the LOD puts them to sleep for good.

## A living branch growing out of `base` along `dir` (it droops a little). It
## bends when pulled or leaned on, springs back, snaps if bent too far, and
## sheds leaves when shaken. `holder` = the tree's node, if it can move.
func grow_branch(base: Vector3, dir: Vector3, length: float = 1.2, thickness: float = 0.02,
		leaf_count: int = 10, parent: Node = null, holder: Node3D = null) -> FlexBody:
	var up := -SandboxPhysics.gravity_at(base).normalized()
	var d := dir.normalized()
	var segs := clampi(int(round(length / 0.1)), 4, 24)
	var pts := PackedVector3Array()
	for i in segs + 1:
		var t := float(i) / segs
		# Grown shape: straight out, the far end hanging a little lower.
		pts.append(base + d * length * t - up * length * 0.12 * t * t)
	var fb := FlexBody.create_from_points("wood_green", pts, thickness, 0.85)
	fb.pin(0, holder)
	fb.pin(1, holder)
	fb.set_rest_shape(SandboxPhysics.t("plants", "branch_root_pull", 0.03), SandboxPhysics.t("plants", "branch_tip_pull", 0.001))
	if leaf_count > 0:
		FlexLeaves.grow(fb, leaf_count)
	(parent if parent else self).add_child(fb)
	return fb


## A vine hanging down from `top` (a branch). Pulling it hard enough
## (plants.vine_hold_force) tears it down, which is how agents get vines.
func hang_vine(top: Vector3, length: float = 2.5, parent: Node = null, holder: Node3D = null) -> FlexBody:
	var down := SandboxPhysics.gravity_at(top).normalized()
	# Coarser than a vine for tying (8 cm bits instead of 3 cm): a forest has
	# dozens of these hanging, and a hundred bits each cost too much.
	var fb := FlexBody.create("vine", top, top + down * length, 0.012, clampi(int(length / 0.08), 6, 50))
	fb.pin(0, holder, Vector3.INF, SandboxPhysics.t("plants", "vine_hold_force", 600.0))
	(parent if parent else self).add_child(fb)
	return fb


## A young tree: rooted at `at`, `height` tall.
func plant_sapling(at: Vector3, up: Vector3 = Vector3.UP, height: float = 1.6, parent: Node = null) -> FlexBody:
	var fb := FlexBody.create("wood_green", at, at + up * height, 0.03, clampi(int(height / 0.1), 4, 30), 0.85)
	fb.pin(0)
	fb.pin(1)
	fb.set_rest_shape(SandboxPhysics.t("plants", "sapling_root_pull", 0.02), SandboxPhysics.t("plants", "sapling_tip_pull", 0.001))
	(parent if parent else self).add_child(fb)
	return fb
