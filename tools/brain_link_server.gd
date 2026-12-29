extends SceneTree
## Runs the real world without graphics and lets a brain in another program live in
## the body, as fast as the PC can: the world waits while the brain thinks.
## The talking is in body/ai_life.gd, the Python side in ai/aiworld/godot_link.py.
## Run:  godot --headless --fixed-fps 60 --script res://tools/brain_link_server.gd
## Options after `--`:  --port=8765 --spot=0 (which landing spot)
##   --home (start between berry bushes and fresh water, like the AI in the game)
##   --bare (no starter pile)
##   --tribe (many AIs in one program, ai/scripts/live_tribe.py; they pick their own home)
##   --no-plants (no grabbable branches and vines: much faster in forests)

var main: Node3D
var spot := 0
var port := 8765
var plants := true
var home := false
var tribe := false


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--port="):
			port = int(a.substr(7))
		elif a.begins_with("--spot="):
			spot = int(a.substr(7))
		elif a == "--home":
			home = true
		elif a == "--tribe":
			tribe = true
		elif a == "--no-plants":
			plants = false
		elif a == "--bare":
			Tuning._load()
			Tuning._cfg.set_value("player", "starter_items", 0)
	_run.call_deferred()


func _run() -> void:
	main = load("res://main.tscn").instantiate()
	root.add_child(main)
	main.physics_world.spawn_plants = plants
	while main.body == null or main.planet.building:
		await process_frame
	main.leave_body()   # the keyboard stops writing controls
	main.no_screen()
	for i in spot:
		main._clear_sandbox()
		await process_frame
		if not home:
			main.move_body_to_new_spot()
	if home:
		main.body.place_at(main.find_home(spot))
	for i in 60:
		await physics_frame
	var life: AiLife = AiTribe.new() if tribe else AiLife.new()
	life.wait_for_brain = true
	if not life.listen(main, port):
		printerr("Port %d is taken" % port)
		quit(1)
		return
	if tribe:
		life.spare_body = main.body
	else:
		life.live_in(main.body)
	print("READY on port %d" % port)
	root.add_child(life)
