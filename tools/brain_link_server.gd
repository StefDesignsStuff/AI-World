extends SceneTree
## Runs the real world without graphics and lets a brain in another program live in
## the body: one JSON line in (actions), 0.5 s of world, one JSON line out (senses).
## The world waits while the brain thinks. Python side: ai/aiworld/godot_link.py.
## Run:  godot --headless --fixed-fps 60 --script res://tools/brain_link_server.gd
## Options after `--`:  --port=8765 --spot=0 (which landing spot) --bare (no starter pile)
##   --no-plants (no grabbable branches and vines: much faster in forests)

const TICK := 0.5

var main: Node3D
var spot := 0
var port := 8765
var plants := true


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--port="):
			port = int(a.substr(7))
		elif a.begins_with("--spot="):
			spot = int(a.substr(7))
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
		main.move_body_to_new_spot()
	var body: AgentBody = main.body
	var senses := AgentSenses.new(body, main.planet)
	senses.berries = main.berries
	var link := BrainLink.new(body, senses)
	var server := TCPServer.new()
	if server.listen(port, "127.0.0.1") != OK:
		printerr("Port %d is taken" % port)
		quit(1)
		return
	for i in 60:
		await physics_frame
	print("READY on port %d" % port)
	while true:
		var peer: StreamPeerTCP = null
		while peer == null:
			OS.delay_msec(20)
			if server.is_connection_available():
				peer = server.take_connection()
		peer.set_no_delay(true)
		while true:
			var line := _read_line(peer)
			if line == "":
				break
			var msg: Dictionary = JSON.parse_string(line)
			if msg.get("quit", false):
				quit()
				return
			link.act(msg["actions"])
			senses.eyes_shut = msg.get("asleep", false)
			# Count game time, not steps: the physics step rate can change
			# halfway through a tick (physics/core/step_rate.gd).
			var t := 0.0
			while t < TICK - 1e-4:
				var dt := 1.0 / float(Engine.physics_ticks_per_second)
				link.drive(dt, TICK)
				await physics_frame
				t += dt
			# Skipping time (sleeping): the sky moves on, the body lies still.
			# It still gets cold or dries, so go in steps: a night is colder than its first minute.
			var left := float(msg.get("skip_seconds", 0.0))
			while left > 0.0:
				var dt := minf(left, 120.0)
				left -= dt
				main.sky.time_days += dt / main.sky.day_seconds
				body.condition.pass_time(dt, body.global_position, 0.0, 0.0)
			var out := {"senses": Array(senses.read(int(msg["rays"]), float(msg["sight"]), int(msg.get("dots", 0)))),
					"events": link.events(main.sky)}
			if msg.get("debug", false):
				out["debug"] = _debug(senses, int(msg["rays"]), float(msg["sight"]))
			peer.put_data((JSON.stringify(out) + "\n").to_utf8_buffer())


## Reads one line, waiting as long as it takes. "" = the brain hung up.
func _read_line(peer: StreamPeerTCP) -> String:
	var buf := PackedByteArray()
	while true:
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			return ""
		if peer.get_available_bytes() == 0:
			OS.delay_usec(200)
			continue
		var b := peer.get_u8()
		if b == 10:
			return buf.get_string_from_utf8()
		buf.append(b)
	return ""


## The truth behind the senses, for logs and the inspector. Never for the brain.
func _debug(senses: AgentSenses, n_rays: int, sight: float) -> Dictionary:
	var body: AgentBody = main.body
	var p := body.global_position
	var ground: Vector3 = main.planet.surface_point(p.normalized(), false)
	var what := []
	for h in senses.see(n_rays, sight):
		what.append(h.get("what", ""))
	var held := []
	for h in body.hands:
		held.append(str(h.held().mat.name) if h.held() else "")
	return {"pos": [p.x, p.y, p.z], "heading": [body.heading.x, body.heading.y, body.heading.z],
			"pitch": body.pitch, "altitude": p.length() - Planet.radius, "above_ground": p.length() - ground.length(),
			"in_water": body.in_water, "what": what, "held": held, "objects": SandboxPhysics.objects.size(),
			"burning": SandboxPhysics.objects.filter(func(o): return o.burning).size()}
