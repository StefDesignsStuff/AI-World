class_name AiLife
extends Node
## One AI living in the world: its body here, its brain in a Python program
## (ai/scripts/live_ai.py), talking over a local socket. Every brain tick:
## one JSON line in (actions), TICK seconds of world, one JSON line out (senses).
##
## In the game the world runs on while the brain thinks (a few milliseconds).
## With `wait_for_brain` (tools/brain_link_server.gd) the world stands still
## until the answer is there, so it can run as fast as the PC allows.
##
## The first line may be a "hello" with who this is and where it was last time.

signal news(text: String)

const TICK := 0.5

var main: Node3D
var body: AgentBody
var senses: AgentSenses
var link: BrainLink
var wait_for_brain := false
var port := 0
var show := {}                 ## what the brain says about itself, for the screen (AiPanel)
var born := false              ## a brain has moved in
var ended := false             ## it died, or its program stopped
var _server := TCPServer.new()
var _peer: StreamPeerTCP
var _buf := PackedByteArray()
var _t := -1.0                 ## seconds into this tick, below 0 = waiting for the brain
var _msg := {}
var _pid := -1
var _log_path := ""


## Listen for a brain. p_port 0 = any free port.
func listen(p_main: Node3D, p_port := 0) -> bool:
	main = p_main
	process_physics_priority = -10    # before the bodies move
	if _server.listen(p_port, "127.0.0.1") != OK:
		return false
	port = _server.get_local_port()
	return true


## Use this body (the headless server does; the game makes one when the brain says hello).
func live_in(p_body: AgentBody) -> void:
	body = p_body
	senses = AgentSenses.new(body, main.planet)
	senses.berries = main.berries
	link = BrainLink.new(body, senses)


## Start the Python program with the brain in it.
func start_brain() -> bool:
	var dir := OS.get_user_data_dir().path_join("ai")
	DirAccess.make_dir_recursive_absolute(dir)
	_log_path = dir.path_join("ai.log")
	var python := Tuning.text("ai", "python", "python3")
	_pid = OS.create_process(python, [ProjectSettings.globalize_path("res://ai/scripts/" + _script_name()),
			"--port=%d" % port, "--save=" + dir.path_join(_save_name()), "--log=" + _log_path,
			"--world=%d" % main.planet.seed_used] + _program_args())
	return _pid > 0


# (AiTribe, many AIs together, has its own program and save.)
func _script_name() -> String:
	return "live_ai.py"


func _program_args() -> Array:
	return []


func _save_name() -> String:
	return "life.pkl"


## Why the brain program stopped, in words for the player.
func trouble() -> String:
	var text := FileAccess.get_file_as_string(_log_path) if FileAccess.file_exists(_log_path) else ""
	if text.contains("No module named 'numpy'"):
		return "The brain needs numpy. In Konsole: sudo apt install python3-numpy gcc"
	return "The brain program stopped. What it said is in %s" % _log_path


func stop() -> void:
	if _peer:
		_peer.disconnect_from_host()   # the program saves the brain and stops
	_peer = null
	_server.stop()
	ended = true
	if is_instance_valid(body) and body != main.body:
		for h: Hand in body.hands:
			h.release()
		body.queue_free()


func _exit_tree() -> void:
	if _peer:
		_peer.disconnect_from_host()


func _physics_process(delta: float) -> void:
	if ended or main == null or main.planet.building:
		return
	if _t >= TICK - 1e-4:
		_answer()
		_t = -1.0
	if _t < 0.0:
		var msg := _next_message()
		if msg.is_empty():
			return
		_begin(msg)
	link.drive(delta, TICK)
	_t += delta


func _begin(msg: Dictionary) -> void:
	_msg = msg
	show = msg.get("show", show)
	senses.eyes_shut = msg.get("asleep", false)
	link.act(msg["actions"])
	_t = 0.0


func _answer() -> void:
	# Skipping time (sleeping): the sky moves on, the body lies still.
	# It still gets cold or dries, so go in steps: a night is colder than its first minute.
	var left := float(_msg.get("skip_seconds", 0.0))
	while left > 0.0:
		var dt := minf(left, 120.0)
		left -= dt
		main.sky.time_days += dt / main.sky.day_seconds
		body.condition.pass_time(dt, body.global_position, 0.0, 0.0)
	var p := body.global_position
	var out := {"senses": Array(senses.read(int(_msg["rays"]), float(_msg["sight"]), int(_msg.get("dots", 0)))),
			"own": link.own(), "events": link.events(main.sky), "pos": [p.x, p.y, p.z]}
	if _msg.get("debug", false):
		out["debug"] = _debug(int(_msg["rays"]), float(_msg["sight"]))
	_send(out)


# ---------------------------------------------------------------- the socket

## The next order from the brain. {} = nothing yet (or it hung up).
func _next_message() -> Dictionary:
	while true:
		if _peer == null:
			if _server.is_connection_available():
				_peer = _server.take_connection()
				_peer.set_no_delay(true)
				_buf.clear()
			elif wait_for_brain:
				OS.delay_msec(20)
				continue
			else:
				if _pid > 0 and not OS.is_process_running(_pid):
					ended = true
					news.emit(trouble())
				return {}
		var line := _read_line()
		if line != "":
			var msg: Dictionary = JSON.parse_string(line)
			if msg.get("quit", false):
				ended = true
				get_tree().quit()
				return {}
			if msg.has("died"):
				_died(msg)
				return {}
			if msg.has("hello"):
				_hello(msg["hello"])
				continue
			if msg.has("bytes"):
				msg["blob"] = _read_bytes(int(msg["bytes"]))
			return msg
		if _peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_peer = null
			if not wait_for_brain:
				ended = true
				news.emit(trouble())
				return {}
			continue    # wait for the next brain
		if not wait_for_brain:
			return {}
		OS.delay_usec(100)
	return {}


func _read_line() -> String:
	_peer.poll()
	var end := _buf.find(10)
	var n := _peer.get_available_bytes() if _peer.get_status() == StreamPeerTCP.STATUS_CONNECTED else 0
	if end < 0 and n > 0:
		_buf.append_array(_peer.get_data(n)[1])
		end = _buf.find(10)
	if end < 0:
		return ""
	var line := _buf.slice(0, end).get_string_from_utf8()
	_buf = _buf.slice(end + 1)
	return line


## The rest of a message. It was sent together with its first line, so this waits for it.
func _read_bytes(n: int) -> PackedByteArray:
	while _buf.size() < n and _peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		_peer.poll()
		var more := _peer.get_available_bytes()
		if more > 0:
			_buf.append_array(_peer.get_data(more)[1])
		else:
			OS.delay_usec(50)
	var out := _buf.slice(0, n)
	_buf = _buf.slice(n)
	return out


func _send(out: Dictionary) -> void:
	_peer.put_data((JSON.stringify(out) + "\n").to_utf8_buffer())


## A brain moves in: give it a body where it was, or at a good first home.
func _hello(who: Dictionary) -> void:
	born = true
	if body == null:
		var b := AgentBody.new()
		b.name = "AiBody"
		b.planet = main.planet
		var c: Array = who.get("colour", [0.32, 0.42, 0.55])
		b.cloth_color = Color(c[0], c[1], c[2])
		main.add_child(b)
		live_in(b)
	var at: Variant = who.get("pos")
	if at is Array and at.size() == 3:
		body.place_at(main.planet.surface_point(Vector3(at[0], at[1], at[2]).normalized(), false))
	elif who.get("needs_home", false):
		body.place_at(main.find_home(int(who.get("home", 0))))
	# It is born in the morning, and goes on at the time of day when it was saved. (The clock
	# is one for the whole planet, so where you are it may suddenly be evening.)
	var hour: float = Tuning.num("sky", "start_time_of_day", 0.35) if at == null else float(who.get("day_fraction", 0.35))
	if who.has("home"):
		main.sky.set_time_of_day(body.global_position, hour)
	show = {"name": who.get("name", "AI")}
	news.emit("%s %s" % [who.get("name", "AI"), "wakes up where it was" if at is Array else "is born"])


func _died(msg: Dictionary) -> void:
	show = msg.get("show", show)
	show["dead"] = msg["died"]
	ended = true
	body.controls.reset()
	body.controls.lie_down = true
	body.controls.crouch = true
	news.emit("%s died: %s" % [show.get("name", "The AI"), msg["died"]])


## The truth behind the senses, for logs and tests. Never for the brain.
func _debug(n_rays: int, sight: float) -> Dictionary:
	var p := body.global_position
	var ground: Vector3 = main.planet.surface_point(p.normalized(), false)
	var what := []
	for h in senses.see(n_rays, sight):
		what.append(h.get("what", ""))
	var held := []
	for h in body.hands:
		held.append(str(h.held().mat.name) if h.held() else "")
	# The nearest berries: how far from the best hand, and where the eyes have them (right, up, back).
	var berry := []
	var eye := body.eye_transform()
	for at in main.berries.bunches_near(eye.origin, 15.0):
		var d := minf(body.hand_world(0).distance_to(at), body.hand_world(1).distance_to(at))
		if berry.is_empty() or d < berry[0]:
			var l: Vector3 = eye.affine_inverse() * at
			berry = [d, l.x, l.y, l.z]
	return {"berry": berry, "pos": [p.x, p.y, p.z], "heading": [body.heading.x, body.heading.y, body.heading.z],
			"pitch": body.pitch, "altitude": p.length() - Planet.radius, "above_ground": p.length() - ground.length(),
			"in_water": body.in_water, "what": what, "held": held, "objects": SandboxPhysics.objects.size(),
			"burning": SandboxPhysics.objects.filter(func(o): return o.burning).size()}
