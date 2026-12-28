class_name Tuning
extends RefCounted
## Reads res://tuning.cfg, the single file that holds every number of the sim.
## Usage: Tuning.num("world", "radius_m", 1200.0)

const PATH := "res://tuning.cfg"
static var _cfg: ConfigFile


static func _load() -> void:
	_cfg = ConfigFile.new()
	var err := _cfg.load(PATH)
	if err != OK:
		push_error("Could not read %s (error %d). Using built-in defaults." % [PATH, err])


static func num(section: String, key: String, default: float) -> float:
	if _cfg == null:
		_load()
	return float(_cfg.get_value(section, key, default))


static func integer(section: String, key: String, default: int) -> int:
	if _cfg == null:
		_load()
	return int(_cfg.get_value(section, key, default))


static func reload() -> void:
	_load()


static func get_list(section: String, key: String, default: Array) -> Array:
	if _cfg == null:
		_load()
	var v = _cfg.get_value(section, key, default)
	return v if v is Array else default


static func text(section: String, key: String, default: String) -> String:
	if _cfg == null:
		_load()
	return str(_cfg.get_value(section, key, default))
