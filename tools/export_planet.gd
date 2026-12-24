extends SceneTree
## Writes your planet to export/planet.glb, for the phone viewer (tools/planet_viewer).
##   godot --headless --script res://tools/export_planet.gd
## Uses the saved world (Ctrl+S in the game). No saved world = the planet from the seed.
## Another output file:  ... --script res://tools/export_planet.gd -- /some/where.glb

func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var path := args[0] if args.size() > 0 else "res://export/planet.glb"
	if path.begins_with("res://"):
		# .gdignore keeps Godot from importing the model back into the game.
		var dir := ProjectSettings.globalize_path(path.get_base_dir())
		DirAccess.make_dir_recursive_absolute(dir)
		FileAccess.open(dir.path_join(".gdignore"), FileAccess.WRITE)
		path = ProjectSettings.globalize_path(path)
	var planet := Planet.new()
	root.add_child(planet)
	var ok := false
	if Tuning.integer("world", "use_saved_world", 1) == 1:
		ok = await planet.load_world()
	if not ok:
		print("No saved world, building the planet from the seed...")
		await planet.generate(Tuning.integer("world", "seed", 20261221))
	var err := PlanetExport.save_glb(planet, path)
	if err == OK:
		print("Saved %s (%.1f MB), %s" % [path, FileAccess.get_file_as_bytes(path).size() / 1048576.0,
				"your saved world" if ok else "seed %d" % planet.seed_used])
	else:
		push_error("Could not write %s (error %d)" % [path, err])
	planet.free()
	quit(0 if err == OK else 1)
