class_name PhysicsSandboxWorld
extends Node3D
## Drop one of these into any scene (test scene or the planet) to run the sandbox
## physics: ropes, heat and fire, friction locks and detail-near-agents LOD.
## Spawned objects and ropes can live anywhere in the tree.

@export var lod_enabled := true

var thermal := ThermalSystem.new()
var flex := FlexSystem.new()
var lod := PhysicsLOD.new()


func _ready() -> void:
	process_physics_priority = -10   # run before bodies read their contacts


func _physics_process(delta: float) -> void:
	if lod_enabled:
		lod.step(delta, get_tree())
	flex.step(delta, get_world_3d().direct_space_state)
	_step_bonds(delta)
	thermal.step(delta)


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
	return n
