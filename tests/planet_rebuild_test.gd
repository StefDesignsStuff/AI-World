extends SceneTree
## Checks that asking the planet for ground and water while it is being rebuilt at
## another size, regenerated or loaded gives a safe answer. (F4 used to crash here:
## the mesh depth was already the new one while the faces were still the old ones.)
## Run:  godot --headless --fixed-fps 60 --script res://tests/planet_rebuild_test.gd
## GDScript goes on after such an error, so a failed look-up shows as a wrong answer.

var ok := true
var pl: Planet
var asked := 0
var wrong := 0


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


## Every frame of the build: ask like the camera, the weather and a body do.
func _ask() -> void:
	if not pl.building:
		return
	for d: Vector3 in [Vector3(0.3, 0.5, 0.8), Vector3.DOWN, Vector3(-0.7, 0.1, -0.2)]:
		asked += 1
		var p = pl.surface_point(d)
		var w = pl.water_at(d.normalized() * Planet.radius)
		if p == null or not p.is_finite() or absf(p.length() - Planet.radius) > 50.0 or w == null or not w.has("depth"):
			wrong += 1
		# The faces and the depth must always fit together.
		if pl._faces.size() != 60 * int(pow(4, pl._subdiv)):
			wrong += 1


func _done(what: String) -> void:
	check(asked > 0 and wrong == 0, "%s: %d questions, %d wrong" % [what, asked, wrong])
	var land := pl.surface_point(Vector3(0.3, 0.5, 0.8))
	check(land.is_finite() and pl.water_at(land).has("depth"), "%s: the finished planet answers" % what)
	asked = 0
	wrong = 0


func _run() -> void:
	pl = Planet.new()
	root.add_child(pl)
	await pl.generate(5, 1500.0, 5)
	process_frame.connect(_ask)
	await pl.generate(5, 3000.0, 6)
	_done("bigger planet")
	await pl.generate(6, 3000.0, 6)
	_done("new planet of the same size")
	const FILE := "user://rebuild_test.world"
	check(pl.save_world(FILE) == OK, "saved")
	await pl.generate(5, 1500.0, 5)
	_done("smaller planet")
	check(await pl.load_world(FILE), "loaded")
	_done("a save of another size")
	DirAccess.remove_absolute(FILE)
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
