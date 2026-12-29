class_name PlayerHud
extends CanvasLayer
## On-screen text while you are inside the body: controls, what you look at,
## what your hands feel, and a log of things that happened (fire, knots, eating).

const HELP := """BODY CONTROLS (F1 hides this)
WASD walk · Shift run · Space jump / swim up · C kneel (to reach the ground)
Mouse look · Wheel camera distance · V eyes view / 3rd person · Enter leave body (overview)
HANDS: hold LMB = mouse moves your left hand, hold RMB = right hand, both = both
   while holding:  wheel = further / nearer · Shift + mouse / wheel = turn the hand
   the hand stays where you leave it · Z hands back to rest
Click LMB / RMB  grab what the hand touches or what's under the +, click again = drop
Q / E  hold to wind up, let go to throw  (left / right)
X  punch (empty hand) or swing what you hold · P (hold) push · G press together (sticky)
T  eat what you hold · F (hold) press held things down
R (hold) rub held thing back and forth · K (hold) wind left hand around right hand
1 stick  2 green stick  3 log  4 stone  5 flint  6 dry grass  7 resin  8 vine  9 sapling
0 board  - berry  = bone        (spawn = god power)
N new spot on the planet, healed · B drop boulder · [debug] F6 set fire, F7 soak · Esc free mouse
F2 see what an AI sees (dots in the world, only dots, off) · ] focus more  [ focus less
I the AI: bring it to life, or watch it
, / . sky time slower / faster · / normal speed"""

var player: HumanPlayer
var help_label: Label
var info_label: Label
var log_label: Label
var cross: Label
var _log: Array = []
var _start := 0


func _ready() -> void:
	_start = Time.get_ticks_msec()
	help_label = _label(Vector2(12, 10), Color(1, 1, 1))
	help_label.text = HELP
	info_label = _label(Vector2(12, 250), Color(0.85, 0.95, 1.0))
	log_label = _label(Vector2(12, 420), Color(1, 0.85, 0.4))
	cross = Label.new()
	cross.text = "+"
	cross.add_theme_font_size_override("font_size", 22)
	cross.set_anchors_preset(Control.PRESET_CENTER)
	cross.add_theme_color_override("font_shadow_color", Color.BLACK)
	add_child(cross)


func _label(pos: Vector2, col: Color) -> Label:
	var l := Label.new()
	l.position = pos
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.85))
	l.add_theme_constant_override("shadow_offset_x", 1)
	l.add_theme_constant_override("shadow_offset_y", 1)
	add_child(l)
	return l


func log_event(text: String) -> void:
	var secs := (Time.get_ticks_msec() - _start) / 1000
	_log.push_front("%d:%02d  %s" % [secs / 60, secs % 60, text])
	if _log.size() > 9:
		_log.pop_back()
	log_label.text = "\n".join(_log)


## Hooks the event log up to a physics object (fire, breaking).
func watch(o: SandboxObject) -> void:
	if o.ignited.is_connected(_on_ignited):
		return
	o.ignited.connect(_on_ignited)
	o.broke.connect(_on_broke)
	o.burnt_out.connect(func(x): log_event("%s burnt out" % x.mat.name.replace("_", " ")))


func watch_flex(fb: FlexBody) -> void:
	if fb.locked.is_connected(_on_locked):
		return
	fb.locked.connect(_on_locked)
	fb.unlocked.connect(func(_f, _l): log_event("Rope wrap slipped / came loose"))
	fb.torn.connect(func(_f, piece):
		log_event("Rope / branch broke")
		if piece is FlexBody:
			watch_flex(piece))


func _on_ignited(x: SandboxObject) -> void:
	log_event("FIRE! %s caught fire" % x.mat.name.replace("_", " "))


func _on_broke(x: SandboxObject, pieces: Array) -> void:
	log_event("%s broke into %d pieces" % [x.mat.name.replace("_", " "), pieces.size()])
	for p in pieces:
		if p is SandboxObject:
			watch(p)


func _on_locked(_f: FlexBody, l: FrictionLock) -> void:
	log_event("KNOT! Rope wrap locked by friction (%.1f turns, holds %d N)" % [l.turns, l.hold_force])


func _process(_delta: float) -> void:
	if player == null or player.body == null:
		return
	var b := player.body
	var lines: Array = []
	var t := player.aim_thing
	if t is SandboxObject and is_instance_valid(t):
		var o: SandboxObject = t
		var reach := "in reach" if b.can_reach(1, player.aim_point) or b.can_reach(0, player.aim_point) else "too far"
		lines.append("Looking at: %s (%.2f kg, %s)  %s" % [o.mat.name.replace("_", " "), o.mass, reach, "BURNING" if o.burning else ""])
		lines.append("   temp %.0f C   rub spot %.0f C   wet %.0f%%   whole %.0f%%   sharp %.2f" % [
				o.temperature, o.hotspot_temp, o.wetness * 100.0, o.integrity * 100.0, o.sharpness])
	elif t is FlexBody and is_instance_valid(t):
		lines.append("Looking at: %s rope (%.1f m, %d knots)" % [t.mat.name, t.total_length(), t.locks.size()])
		lines.append("")
	elif player.aim_point != Vector3.INF:
		lines.append("Looking at: ground (%.1f m away)" % player.aim_point.distance_to(b.eye_transform().origin))
		lines.append("")
	else:
		lines.append("Looking at: sky")
		lines.append("")
	var tc := b.touch()
	for i in 2:
		var part: String = AgentBody.PARTS[2 + i]
		var f: Array = tc[part]
		var hurt := "   OUCH (pain %.0f%%)" % (f[3] * 100.0) if f[3] > 0.1 else ""
		var doing := "   << MOVING" if player.moving_hand(i) else ""
		if not b.hands[i].is_holding():
			var near := b.thing_at_hand(i)
			if near:
				doing = "   touches %s%s" % [_thing_name(near), doing]
		lines.append("%s hand: %s   feels %.0f C%s%s" % ["Left" if i == 0 else "Right", _held_name(b.hands[i]), f[2], hurt, doing])
	var state := "swimming" if b.in_water else ("kneeling" if b.crouching else ("on the ground" if b.is_on_floor() else "in the air"))
	var height := b.global_position.length() - Planet.radius
	lines.append("Body: %s   %.1f m above sea   speed %.1f m/s   eaten %.0f kcal" % [state, height, b.velocity.length(), b.kcal_eaten])
	lines.append("Health: " + b.condition.describe())
	var locks := 0
	for fb in SandboxPhysics.flex_bodies:
		if is_instance_valid(fb):
			locks += fb.locks.size()
	lines.append("World: %d objects, %d ropes, %d knots, %d glue bonds   FPS %d" % [
			SandboxPhysics.objects.size(), SandboxPhysics.flex_bodies.size(), locks, SandboxPhysics.bonds.size(), Engine.get_frames_per_second()])
	info_label.text = "\n".join(lines)
	info_label.position.y = help_label.position.y + (help_label.size.y + 10.0 if help_label.visible else 0.0)
	log_label.position.y = info_label.position.y + info_label.size.y + 10.0


func _held_name(h: Hand) -> String:
	var w := h.held()
	return "empty" if w == null else _thing_name(w)


func _thing_name(w: Node3D) -> String:
	if w is SandboxObject:
		return w.mat.name.replace("_", " ")
	if w is FlexBody:
		return "%s rope" % w.mat.name
	return w.name
