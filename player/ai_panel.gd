class_name AiPanel
extends CanvasLayer
## What the AI you are watching feels and does: needs as bars, its strongest feelings,
## and how much it finds to eat (that is where you see it learning).

const BARS := [["full", "Food", Color(0.85, 0.35, 0.3)], ["water", "Water", Color(0.3, 0.6, 0.95)],
		["fat", "Fat", Color(0.9, 0.75, 0.35)], ["rested", "Rested", Color(0.65, 0.5, 0.9)],
		["health", "Health", Color(0.4, 0.8, 0.45)]]
const HELP := "Wheel zoom · drag to look around · F2 see through its eyes\nI back to the planet · Enter into your own body"
const WORDS := {"food": "yummy", "drink": "refreshed", "hunger": "hungry", "thirst": "thirsty", "pain": "in pain",
		"cold": "cold", "heat": "too hot", "rest": "comfy", "exhaustion": "exhausted", "curiosity": "curious",
		"boredom": "bored", "loneliness": "lonely", "sleep_deprivation": "short of sleep"}

var life: AiLife
var _title: Label
var _text: Label
var _log: Label
var _help: Label
var _bars := {}
var _news: Array = []


func _ready() -> void:
	var box := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.07, 0.1, 0.72)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(14)
	box.add_theme_stylebox_override("panel", style)
	box.position = Vector2(12, 12)     # (the sky and weather text is top right)
	box.custom_minimum_size.x = 330
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(box)
	var list := VBoxContainer.new()
	list.add_theme_constant_override("separation", 5)
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(list)
	_title = _label(list, 20)
	for b in BARS:
		var row := HBoxContainer.new()
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		list.add_child(row)
		var word := _label(row, 14)
		word.text = b[1]
		word.custom_minimum_size.x = 62
		var bar := ProgressBar.new()
		bar.max_value = 1.0
		bar.step = 0.001
		bar.show_percentage = false
		bar.custom_minimum_size = Vector2(0, 12)
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		for part in [["fill", b[2]], ["background", Color(1, 1, 1, 0.12)]]:
			var s := StyleBoxFlat.new()
			s.bg_color = part[1]
			s.set_corner_radius_all(4)
			bar.add_theme_stylebox_override(part[0], s)
		row.add_child(bar)
		_bars[b[0]] = bar
	_text = _label(list, 14)
	_log = _label(list, 13)
	_log.add_theme_color_override("font_color", Color(1, 0.85, 0.4))
	var help := _label(list, 12)
	_help = help
	help.add_theme_color_override("font_color", Color(1, 1, 1, 0.6))


func _label(parent: Node, size: int) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if parent is VBoxContainer else TextServer.AUTOWRAP_OFF
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(l)
	return l


func _age(hours: float) -> String:
	return "%d min" % int(hours * 60.0) if hours < 1.0 else "%.1f hours" % hours


func add_news(text: String) -> void:
	_news.push_front(text)
	_news.resize(mini(_news.size(), 5))
	_log.text = "\n".join(_news)


func _process(_delta: float) -> void:
	if not visible or not is_instance_valid(life):
		return
	var s := life.show
	_help.text = HELP + ("\nLeft and right arrow: watch another one" if life is AiTribe else "")
	if not s.has("full"):
		_title.text = "Waking up the brain..." if not life.ended else "No brain"
		return
	_title.text = "%s (%s), %s old" % [s["name"], s["sex"], _age(s["hours"])]
	for key in _bars:
		_bars[key].value = 1.0 - float(s["tired"]) if key == "rested" else float(s[key])
	var lines := []
	if s.has("dead"):
		lines.append("Died: %s. Press I for a new life." % s["dead"])
	else:
		lines.append("Doing: " + (", ".join(PackedStringArray(s["doing"])) if not s["doing"].is_empty() else "standing around"))
		var feels := PackedStringArray()
		for f in s["feels"]:
			# Social feelings in one word; the sign says whether it is a nice one.
			feels.append(WORDS.get(f[0], str(f[0]).replace("_", " ")))
		lines.append("Feels: " + (", ".join(feels) if not feels.is_empty() else "nothing special"))
	lines.append("Body %.1f °C" % s["temp"])
	lines.append("Eaten %.0f kcal: %.0f this hour%s" % [s["kcal"], s["kcal_hour"],
			", %.0f the hour before" % s["kcal_before"] if float(s["kcal_before"]) >= 0.0 else ""])
	if s.has("alive"):
		lines.append("Alive: %d · born here: %d · died: %d" % [s["alive"], s["births"], s["deaths"]])
	lines.append("Drank %d gulps · learned from %d moments" % [s["gulps"], s["lessons"]])
	_text.text = "\n".join(PackedStringArray(lines))
