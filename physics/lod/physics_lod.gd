class_name PhysicsLOD
extends RefCounted
## Detail only near agents. Any node in the "physics_focus" group (agents, the
## player, a possessed body) keeps physics awake around it. Everything else
## sleeps: rigid bodies are frozen once they are slow, ropes stop simulating,
## and heat/fire tick slowly (forest fires still spread, just coarsely).

var _accum := 0.0
var focus_override: Array = []   ## optional list of Vector3 for tests / headless runs


func step(delta: float, tree: SceneTree) -> void:
	_accum += delta
	var interval: float = SandboxPhysics.t("lod", "check_interval", 0.5)
	if _accum < interval:
		return
	_accum = 0.0
	var focus: Array = focus_override.duplicate()
	if tree:
		for n in tree.get_nodes_in_group(SandboxPhysics.FOCUS_GROUP):
			if n is Node3D:
				focus.append(n.global_position)
	var r: float = SandboxPhysics.t("lod", "detail_radius", 40.0)
	var margin: float = SandboxPhysics.t("lod", "wake_margin", 5.0)
	var freeze_speed: float = SandboxPhysics.t("lod", "dormant_freeze_speed", 0.25)
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o):
			continue
		var d := _nearest(focus, o.global_position)
		if o.dormant:
			if d < r:
				o.set_dormant(false)
		elif d > r + margin:
			# Don't freeze things mid-flight; wait until they settle.
			if o.linear_velocity.length() < freeze_speed or o.sleeping:
				o.set_dormant(true)
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb):
			continue
		var d2 := _nearest(focus, fb.center())
		if fb.dormant and d2 < r:
			fb.set_dormant(false)
		elif not fb.dormant and d2 > r + margin:
			fb.set_dormant(true)


func _nearest(focus: Array, p: Vector3) -> float:
	var best := INF
	for f in focus:
		best = min(best, p.distance_to(f))
	return best
