extends SceneTree
## Rough cost check. Run from the repo root:
##   godot --headless --fixed-fps 60 -s res://physics/test/physics_benchmark.gd
## Spawns lots of objects and ropes, some near the "agent" and most far away,
## and prints how long the sandbox physics takes per frame.

const NEAR_OBJECTS := 300
const FAR_OBJECTS := 3000
const ROPES := 20


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	SandboxPhysics.use_flat_gravity(root.get_world_3d())
	var scene := Node3D.new()
	root.add_child(scene)
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1000, 1, 1000)
	cs.shape = box
	ground.add_child(cs)
	ground.position.y = -0.5
	scene.add_child(ground)
	var world := PhysicsSandboxWorld.new()
	world.lod.focus_override = [Vector3.ZERO]
	scene.add_child(world)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var kinds := ["stick", "stone", "flint", "grass_bundle", "log", "bone"]
	for i in NEAR_OBJECTS:
		world.spawn(kinds[i % kinds.size()], Vector3(rng.randf_range(-20, 20), rng.randf_range(0.2, 2.0), rng.randf_range(-20, 20)), scene)
	for i in FAR_OBJECTS:
		var a := rng.randf() * TAU
		var d := rng.randf_range(80, 450)
		world.spawn(kinds[i % kinds.size()], Vector3(cos(a) * d, rng.randf_range(0.2, 1.0), sin(a) * d), scene)
	for i in ROPES:
		world.spawn("vine", Vector3(rng.randf_range(-10, 10), 1.5, rng.randf_range(-10, 10)), scene)
	# A few fires near the agent.
	var lit := 0
	for o in SandboxPhysics.objects:
		if o.mat.name == "dry_grass" and o.global_position.length() < 20 and lit < 5:
			o.ignite()
			lit += 1
	print("objects: %d, ropes: %d, fires: %d" % [SandboxPhysics.objects.size(), SandboxPhysics.flex_bodies.size(), lit])
	for i in 120:
		await physics_frame
	var frames := 300
	var t0 := Time.get_ticks_usec()
	for i in frames:
		await physics_frame
	var per := float(Time.get_ticks_usec() - t0) / frames / 1000.0
	# Worst case: every rope being handled at once (none resting).
	var t1 := Time.get_ticks_usec()
	for i in frames:
		for fb in SandboxPhysics.flex_bodies:
			fb.wake()
		await physics_frame
	var per_busy := float(Time.get_ticks_usec() - t1) / frames / 1000.0
	var dormant := 0
	for o in SandboxPhysics.objects:
		if o.dormant:
			dormant += 1
	print("dormant objects: %d / %d" % [dormant, SandboxPhysics.objects.size()])
	print("average frame (engine physics + sandbox): %.2f ms  (budget at 60 fps: 16.7 ms)" % per)
	print("same with all %d ropes awake: %.2f ms" % [SandboxPhysics.flex_bodies.size(), per_busy])
	quit()
