extends Node3D
## Playable test scene for the sandbox physics (open physics_playground.tscn, press F6).
## A simple first-person body with two hands. It uses the same Hand actions the
## agents will get (grab, drop, throw, push, hit, attach). The debug keys marked
## [debug] are test helpers only, not powers that exist in the simulation.

const HELP := """WASD move · Space jump · Mouse look · Esc free mouse
LMB / RMB  grab or drop with left / right hand
Q / E  throw left / right · F (hold) press held things down
Alt + mouse  move left hand · Ctrl + mouse  move right hand · Wheel  hands closer/further
H  punch · P (hold) push · G  press-to-stick (only sticky stuff holds)
1-0  spawn: stick, green stick, log, stone, flint, grass, resin, vine, sapling, bone
[debug] R (hold) rub left hand back and forth · K (hold) circle left hand around right hand
[debug] T  set fire · Y  soak with water · F1  hide this help"""

const SPAWN_KEYS := {
	KEY_1: "stick", KEY_2: "green_stick", KEY_3: "log", KEY_4: "stone", KEY_5: "flint",
	KEY_6: "grass_bundle", KEY_7: "resin", KEY_8: "vine", KEY_9: "sapling", KEY_0: "bone",
}

var world: PhysicsSandboxWorld
var body: CharacterBody3D
var head: Node3D
var cam: Camera3D
var left: Hand
var right: Hand
var left_offset := Vector3(-0.25, -0.25, -0.6)
var right_offset := Vector3(0.25, -0.25, -0.6)
var help_label: Label
var info_label: Label
var log_label: Label
var _log: Array = []
var _t := 0.0
var _k_angle := 0.0


func _ready() -> void:
	SandboxPhysics.reset_registries()
	SandboxPhysics.use_flat_gravity(get_world_3d())
	_build_environment()
	world = PhysicsSandboxWorld.new()
	add_child(world)
	_build_player()
	_build_hud()
	_lay_out_items()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


# ---------------------------------------------------------------- scene

func _build_environment() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	sky.sky_material = ProceduralSkyMaterial.new()
	e.sky = sky
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	e.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	e.glow_enabled = true
	e.glow_intensity = 0.4
	env.environment = e
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(deg_to_rad(-50), deg_to_rad(30), 0)
	sun.shadow_enabled = true
	add_child(sun)
	var ground := StaticBody3D.new()
	ground.collision_layer = 1
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(120, 1, 120)
	cs.shape = box
	ground.add_child(cs)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = box.size
	mi.mesh = bm
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.22, 0.36, 0.18)
	mi.material_override = gm
	ground.add_child(mi)
	ground.position.y = -0.5
	add_child(ground)
	# A low table so things are easy to reach.
	var table := StaticBody3D.new()
	var tcs := CollisionShape3D.new()
	var tbox := BoxShape3D.new()
	tbox.size = Vector3(3, 0.8, 1.2)
	tcs.shape = tbox
	table.add_child(tcs)
	var tmi := MeshInstance3D.new()
	var tm := BoxMesh.new()
	tm.size = tbox.size
	tmi.mesh = tm
	var tmat := StandardMaterial3D.new()
	tmat.albedo_color = Color(0.45, 0.42, 0.38)
	tmi.material_override = tmat
	table.add_child(tmi)
	table.position = Vector3(0, 0.4, -2.5)
	add_child(table)


func _build_player() -> void:
	body = CharacterBody3D.new()
	body.collision_layer = 4
	body.collision_mask = 3
	var cs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.7
	cs.shape = cap
	cs.position.y = 0.85
	body.add_child(cs)
	body.position = Vector3(0, 0.1, 0)
	body.add_to_group(SandboxPhysics.FOCUS_GROUP)
	add_child(body)
	head = Node3D.new()
	head.position.y = 1.6
	body.add_child(head)
	cam = Camera3D.new()
	cam.fov = 75
	head.add_child(cam)
	left = Hand.new()
	right = Hand.new()
	add_child(left)
	add_child(right)
	_update_hands(0.0)


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	help_label = Label.new()
	help_label.text = HELP
	help_label.position = Vector2(12, 10)
	help_label.add_theme_color_override("font_shadow_color", Color.BLACK)
	layer.add_child(help_label)
	info_label = Label.new()
	info_label.position = Vector2(12, 230)
	info_label.add_theme_color_override("font_shadow_color", Color.BLACK)
	layer.add_child(info_label)
	log_label = Label.new()
	log_label.position = Vector2(12, 370)
	log_label.add_theme_color_override("font_color", Color(1, 0.85, 0.4))
	log_label.add_theme_color_override("font_shadow_color", Color.BLACK)
	layer.add_child(log_label)
	var cross := Label.new()
	cross.text = "+"
	cross.set_anchors_preset(Control.PRESET_CENTER)
	layer.add_child(cross)


func _lay_out_items() -> void:
	var top := 0.82
	# Fire plough station: a dry board, sticks, tinder.
	_place(SandboxObject.create("wood_dry", SandboxObject.Shape.BOX, Vector3(0.6, 0.04, 0.15)), Vector3(-1.0, top + 0.02, -2.5))
	for i in 3:
		_place(ObjectFactory.make("stick"), Vector3(-0.6 + i * 0.08, top + 0.03, -2.2), Vector3(PI / 2, 0, 0))
	_place(ObjectFactory.make("grass_bundle"), Vector3(-1.4, top + 0.04, -2.6))
	_place(ObjectFactory.make("grass_bundle"), Vector3(-1.4, top + 0.1, -2.4))
	# Tool station: flint, hammer stones, a stick, vines, resin.
	_place(ObjectFactory.make("flint"), Vector3(0.3, top + 0.03, -2.5))
	_place(ObjectFactory.make("stone"), Vector3(0.55, top + 0.07, -2.6))
	_place(ObjectFactory.make("stone"), Vector3(0.7, top + 0.07, -2.3))
	_place(ObjectFactory.make("green_stick"), Vector3(0.1, top + 0.03, -2.2), Vector3(0, 0, PI / 2))
	_place(ObjectFactory.make("resin"), Vector3(1.0, top + 0.03, -2.5))
	_place(ObjectFactory.make("bone"), Vector3(1.2, top + 0.03, -2.3), Vector3(0, 0, PI / 2))
	for i in 2:
		var v := ObjectFactory.make("vine", Vector3(0.4 + i * 0.3, top + 0.05, -2.85))
		add_child(v)
	# Saplings to bend, logs to drag, a big boulder to fail lifting.
	for i in 3:
		add_child(ObjectFactory.make("sapling", Vector3(3.0 + i * 0.7, 0.0, -1.0)))
	_place(ObjectFactory.make("log"), Vector3(-3, 0.12, 0), Vector3(0, 0, PI / 2))
	_place(SandboxObject.create("stone", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.6), Vector3(-3, 0.3, 2))
	# A small campfire pile.
	for i in 5:
		var a := TAU * i / 5.0
		_place(ObjectFactory.make("stick"), Vector3(2.5 + cos(a) * 0.15, 0.1 + i * 0.03, 2.0 + sin(a) * 0.15), Vector3(0.6, a, 0))
	_place(ObjectFactory.make("grass_bundle"), Vector3(2.5, 0.04, 2.0))
	for o in SandboxPhysics.objects:
		_watch(o)
	for fb in SandboxPhysics.flex_bodies:
		fb.locked.connect(func(_f, l): _event("Rope wrap locked by friction (%.1f turns, holds %d N)" % [l.turns, l.hold_force]))
		fb.unlocked.connect(func(_f, _l): _event("Rope wrap slipped / came loose"))
		fb.torn.connect(func(_f, _p): _event("Rope / branch broke"))


func _place(n: Node3D, at: Vector3, rot := Vector3.ZERO) -> void:
	add_child(n)
	n.global_position = at
	n.rotation = rot


func _watch(o: SandboxObject) -> void:
	o.ignited.connect(func(x): _event("%s caught fire" % x.mat.name))
	o.broke.connect(func(x, pieces):
		_event("%s broke into %d pieces" % [x.mat.name, pieces.size()])
		for p in pieces:
			_watch(p))
	o.burnt_out.connect(func(x): _event("%s burnt out" % x.mat.name))


func _event(text: String) -> void:
	_log.push_front("%.0fs  %s" % [_t, text])
	if _log.size() > 8:
		_log.pop_back()
	log_label.text = "\n".join(_log)


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var d: Vector2 = event.relative * 0.002
		if Input.is_key_pressed(KEY_ALT):
			left_offset += Vector3(d.x, -d.y, 0)
		elif Input.is_key_pressed(KEY_CTRL):
			right_offset += Vector3(d.x, -d.y, 0)
		else:
			body.rotate_y(-d.x)
			head.rotation.x = clampf(head.rotation.x - d.y, -1.45, 1.45)
	elif event is InputEventMouseButton and event.pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			return
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				_toggle_grab(left, true)
			MOUSE_BUTTON_RIGHT:
				_toggle_grab(right, false)
			MOUSE_BUTTON_WHEEL_UP:
				left_offset.z = max(left_offset.z - 0.05, -1.1)
				right_offset.z = max(right_offset.z - 0.05, -1.1)
			MOUSE_BUTTON_WHEEL_DOWN:
				left_offset.z = min(left_offset.z + 0.05, -0.3)
				right_offset.z = min(right_offset.z + 0.05, -0.3)
	elif event is InputEventKey and event.pressed and not event.echo:
		var hit := _aim()
		match event.keycode:
			KEY_ESCAPE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			KEY_F1:
				help_label.visible = not help_label.visible
			KEY_Q:
				left.throw(-cam.global_transform.basis.z + Vector3(0, 0.2, 0), 1.0)
			KEY_E:
				right.throw(-cam.global_transform.basis.z + Vector3(0, 0.2, 0), 1.0)
			KEY_G:
				var ok := right.attach() or left.attach()
				_event("Stuck together" if ok else "Pressed together, but nothing sticky holds them")
			KEY_H:
				if hit.has("collider") and hit["collider"] is SandboxObject:
					var j := right.hit(hit["collider"], hit["position"], -cam.global_transform.basis.z, 1.0)
					_event("Punch: %.1f N*s" % j)
			KEY_T:
				var o := _object_at(hit)
				if o:
					o.ignite()
			KEY_Y:
				var o2 := _object_at(hit)
				if o2:
					o2.wetness = 1.0
					if o2.burning:
						o2.extinguish()
			_:
				if SPAWN_KEYS.has(event.keycode):
					var at: Vector3 = hit.get("position", cam.global_position - cam.global_transform.basis.z * 2.0) + Vector3(0, 0.3, 0)
					var n := world.spawn(SPAWN_KEYS[event.keycode], at, self)
					if n is SandboxObject:
						_watch(n)


func _toggle_grab(hand: Hand, is_left: bool) -> void:
	if hand.is_holding():
		hand.release()
		return
	var hit := _aim()
	if not hit.has("position"):
		return
	var p: Vector3 = hit["position"]
	if p.distance_to(cam.global_position) > 2.2:
		return
	# Reach out: the hand goes to the spot under the crosshair.
	var local := cam.global_transform.affine_inverse() * p
	if is_left:
		left_offset = local
	else:
		right_offset = local
	_update_hands(0.0)
	hand.reach = 2.5
	if not hand.grab(p):
		# Nothing close: reset the hand.
		if is_left:
			left_offset = Vector3(-0.25, -0.25, -0.6)
		else:
			right_offset = Vector3(0.25, -0.25, -0.6)


func _aim() -> Dictionary:
	var from := cam.global_position
	var to := from - cam.global_transform.basis.z * 6.0
	var q := PhysicsRayQueryParameters3D.create(from, to, 3)
	return get_world_3d().direct_space_state.intersect_ray(q)


func _object_at(hit: Dictionary) -> SandboxObject:
	if hit.has("collider") and hit["collider"] is SandboxObject:
		return hit["collider"]
	return null


# ---------------------------------------------------------------- per frame

func _physics_process(delta: float) -> void:
	_t += delta
	var dir := Vector3.ZERO
	var basis := body.global_transform.basis
	if Input.is_key_pressed(KEY_W):
		dir -= basis.z
	if Input.is_key_pressed(KEY_S):
		dir += basis.z
	if Input.is_key_pressed(KEY_A):
		dir -= basis.x
	if Input.is_key_pressed(KEY_D):
		dir += basis.x
	dir.y = 0
	var speed := 3.0
	body.velocity.x = dir.normalized().x * speed
	body.velocity.z = dir.normalized().z * speed
	if body.is_on_floor():
		if Input.is_key_pressed(KEY_SPACE):
			body.velocity.y = 4.0
	else:
		body.velocity.y -= 9.8 * delta
	body.move_and_slide()
	_update_hands(delta)
	if Input.is_key_pressed(KEY_F):
		left.push_held(-cam.global_transform.basis.y, 0.3)
		right.push_held(-cam.global_transform.basis.y, 0.3)
	if Input.is_key_pressed(KEY_P):
		var hit := _aim()
		if hit.has("collider") and hit["collider"] is RigidBody3D:
			right.global_position = hit["position"]
			right.push(hit["collider"], hit["position"], -cam.global_transform.basis.z, 1.0)


func _update_hands(delta: float) -> void:
	var lo := left_offset
	if Input.is_key_pressed(KEY_R):
		lo += Vector3(sin(_t * TAU * 3.0) * 0.12, 0, 0)
	if Input.is_key_pressed(KEY_K):
		# Circle the left hand around the right hand's grip (to wind a rope).
		_k_angle += delta * 5.0
		lo = right_offset + Vector3(cos(_k_angle) * 0.07, sin(_k_angle) * 0.07, -0.0) + Vector3(sin(_k_angle * 0.2) * 0.05, 0, 0)
	left.global_position = cam.global_transform * lo
	right.global_position = cam.global_transform * right_offset
	left.global_basis = cam.global_basis
	right.global_basis = cam.global_basis


func _process(_delta: float) -> void:
	var hit := _aim()
	var lines: Array = []
	var o := _object_at(hit)
	if o:
		lines.append("Looking at: %s (%s)  %.2f kg" % [o.mat.name, SandboxObject.Shape.keys()[o.shape_kind].to_lower(), o.mass])
		lines.append("  temp %.0f C  hotspot %.0f C  wet %.0f%%  %s" % [o.temperature, o.hotspot_temp, o.wetness * 100.0, "BURNING" if o.burning else ""])
		lines.append("  integrity %.0f%%  sharpness %.2f  hardness %.1f" % [o.integrity * 100.0, o.sharpness, o.mat.hardness])
	else:
		lines.append("Looking at: nothing")
	lines.append("Left hand: %s (feels %.0f C)" % [_held_name(left), left.felt_temperature()])
	lines.append("Right hand: %s (feels %.0f C)" % [_held_name(right), right.felt_temperature()])
	var locks := 0
	for fb in SandboxPhysics.flex_bodies:
		if is_instance_valid(fb):
			locks += fb.locks.size()
	lines.append("Rope locks: %d   Glue bonds: %d   Objects: %d   FPS %d" % [locks, SandboxPhysics.bonds.size(), SandboxPhysics.objects.size(), Engine.get_frames_per_second()])
	info_label.text = "\n".join(lines)


func _held_name(h: Hand) -> String:
	var w := h.held()
	if w == null:
		return "empty"
	if w is SandboxObject:
		return w.mat.name
	if w is FlexBody:
		return "%s rope" % w.mat.name
	return w.name
