class_name AiTribe
extends AiLife
## Many AIs living in the world together (key I, `[ai] agents` in tuning.cfg). One Python
## program (ai/scripts/live_tribe.py) holds all their brains and thinks for everybody at once,
## so one message carries everyone's moves and one brings back everyone's senses.
##
## `body`, `senses` and `show` (from AiLife) belong to the one you are watching.
##
## A message is a line of JSON, then `bytes` bytes of float32: the moves of every agent in
## `ids` one after the other, or the senses in the same order.

const SENSES_END := 4              ## how much BrainLink.own() adds after the senses block
const CORES := 4                   ## the dots are shot on this many threads
const GONE_AFTER := 600.0          ## seconds until a dead body has gone back to the soil

var watched := -1
var people := {}                   ## slot -> {"body", "senses", "link", "block"}
var spare_body: AgentBody          ## somebody may have this one (the headless server's first body)
var _ids: Array = []
var _looked := 0                   ## how many of _ids have looked around this tick
var _dead: Array = []              ## [body, seconds left]
var _homes: Array = []


func _script_name() -> String:
	return "live_tribe.py"


func _program_args() -> Array:
	return ["--agents=%d" % Tuning.integer("ai", "agents", 100), "--threads=%d" % Tuning.integer("ai", "threads", 4)]


func _save_name() -> String:
	return "tribe.pkl"


func stop() -> void:
	super()
	for s in people:
		_leave(people[s]["body"])
	for d in _dead:
		_leave(d[0])
	people.clear()
	_dead.clear()


func _leave(b: AgentBody) -> void:
	if is_instance_valid(b) and b != main.body and not b.is_queued_for_deletion():
		for h: Hand in b.hands:
			h.release()
		b.queue_free()


## Watch somebody else: step 1 = the next one, -1 = the one before.
func watch_next(step: int) -> void:
	var slots := people.keys()
	if slots.is_empty():
		return
	slots.sort()
	var at := slots.find(watched)
	_watch(slots[posmod(at + step, slots.size())])


func _watch(slot: int) -> void:
	watched = slot
	body = people[slot]["body"]
	senses = people[slot]["senses"]
	link = people[slot]["link"]
	show = {"name": people[slot]["name"]}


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
	for s in _ids:
		people[s]["link"].drive(delta, TICK)
	_t += delta
	# In the game a hundred pairs of eyes at one moment would make the picture stutter:
	# they take turns in the second half of the tick.
	if not wait_for_brain:
		_look_up_to(int(_ids.size() * clampf((_t / TICK - 0.4) / 0.5, 0.0, 1.0)))
	for d in _dead.duplicate():
		d[1] -= delta
		if d[1] <= 0.0:
			_leave(d[0])
			_dead.erase(d)


func _begin(msg: Dictionary) -> void:
	_msg = msg
	_looked = 0
	for e: Dictionary in msg.get("deaths", []):
		_one_died(int(e["slot"]), e["cause"])
	for e: Dictionary in msg.get("births", []):
		_one_born(e)
	_ids = msg["ids"].map(func(s): return int(s))
	var moves: PackedFloat32Array = msg["blob"].to_float32_array()
	var each := BrainLink.ACTIONS.size()
	for k in _ids.size():
		var p: Dictionary = people[_ids[k]]
		p["senses"].eyes_shut = bool(msg["asleep"][k])
		p["link"].act(Array(moves.slice(k * each, (k + 1) * each)))
	if msg.has("show") and int(msg["show_slot"]) == watched:
		show = msg["show"]
	_t = 0.0


## The first `n` of this tick's agents have looked around when this is done.
func _look_up_to(n: int) -> void:
	if n <= _looked:
		return
	var open: Array[LidarEyes] = []
	var dots := int(_msg["dots"])
	for k in range(_looked, n):
		var se: AgentSenses = people[_ids[k]]["senses"]
		se.eyes.n_slices = mini(int(_msg["rays"][k]), AgentSenses.MAX_RAYS)
		if se.eyes_shut:
			se.eyes.shut(dots)
		else:
			se.eyes.gather(dots, float(_msg["sight"][k]))
			open.append(se.eyes)
	if open.size() < CORES:
		for e in open:
			e.shoot()
	else:
		var job := WorkerThreadPool.add_group_task(func(j: int) -> void:
			for i in range(j, open.size(), CORES):
				open[i].shoot(), CORES, -1, true)
		WorkerThreadPool.wait_for_group_task_completion(job)
	for k in range(_looked, n):
		var p: Dictionary = people[_ids[k]]
		p["block"] = p["senses"].block()
	_looked = n


func _answer() -> void:
	_look_up_to(_ids.size())
	var all := PackedFloat32Array()
	var events := []
	var places := []
	for s in _ids:
		var p: Dictionary = people[s]
		all.append_array(p["block"])
		all.append_array(PackedFloat32Array(p["link"].own()))
		events.append(p["link"].events(main.sky))
		var at: Vector3 = p["body"].global_position
		places.append([at.x, at.y, at.z])
	var blob := all.to_byte_array()
	_send({"events": events, "pos": places, "watch": watched, "bytes": blob.size()})
	_peer.put_data(blob)


## Everybody moves in: where they were, or spread over the berry bushes of a good first home.
func _hello(who: Dictionary) -> void:
	born = true
	var list: Array = who["people"]
	if who.get("needs_home", false):
		_homes = main.find_homes(int(who.get("home", 0)), list.size())
	for e: Dictionary in list:
		var at: Vector3
		if e.get("pos") is Array:
			at = main.planet.surface_point(Vector3(e["pos"][0], e["pos"][1], e["pos"][2]).normalized(), false)
		else:
			at = _homes[int(e["spot"]) % _homes.size()]
		_give_body(e, at)
	if list.is_empty():
		return
	_watch(int(list[0]["slot"]))
	main.sky.set_time_of_day(body.global_position, float(who["day_fraction"]) if who.has("day_fraction")
			else Tuning.num("sky", "start_time_of_day", 0.35))
	news.emit("%d AIs %s" % [list.size(), "are born" if who.get("needs_home", false) else "wake up where they were"])


func _give_body(e: Dictionary, at: Vector3) -> void:
	var b := spare_body
	spare_body = null
	if b == null:
		b = AgentBody.new()
		b.name = "Ai%d" % int(e["slot"])
		b.planet = main.planet
		b.cloth_color = Color(e["colour"][0], e["colour"][1], e["colour"][2])
		main.add_child(b)
	b.place_at(at)
	var se := AgentSenses.new(b, main.planet)
	se.berries = main.berries
	people[int(e["slot"])] = {"body": b, "senses": se, "link": BrainLink.new(b, se), "name": e["name"]}


func _one_born(e: Dictionary) -> void:
	var mum: AgentBody = people[int(e["mum"])]["body"]
	var at := mum.global_position + mum.heading.cross(mum.up_dir()).normalized() * 0.8
	_give_body(e, main.planet.surface_point(at.normalized(), false))
	news.emit("%s is born, child of %s" % [e["name"], people[int(e["mum"])]["name"]])


func _one_died(slot: int, cause: String) -> void:
	var p: Dictionary = people[slot]
	var b: AgentBody = p["body"]
	news.emit("%s died: %s" % [p["name"], cause])
	b.controls.reset()
	b.controls.lie_down = true
	b.controls.crouch = true
	for h: Hand in b.hands:
		h.release()
	_dead.append([b, GONE_AFTER])
	people.erase(slot)
	if slot == watched:
		if people.is_empty():
			watched = -1
			ended = true
		else:
			watch_next(1)
