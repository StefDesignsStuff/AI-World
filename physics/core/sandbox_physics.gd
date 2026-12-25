class_name SandboxPhysics
extends RefCounted
## Shared, world-independent entry point for the sandbox physics.
##
## Everything here is static, so no autoload is needed. The planet / weather code
## plugs in by setting the providers below (for example point gravity toward the
## planet centre). Defaults work on a flat test scene.

const TUNING_PATH := "res://physics/tuning/physics_tuning.json"

## Callable(pos: Vector3) -> Vector3. Gravity acceleration at a point.
static var gravity_provider: Callable = Callable()
## Callable(pos: Vector3) -> float. Air temperature in degrees C at a point.
static var ambient_temp_provider: Callable = Callable()
## Callable(pos: Vector3) -> float. 0 = dry air, 1 = under water. Rain can return in-between.
static var wetness_provider: Callable = Callable()
## > 0: physics steps per second are held at this (tests). 0 = StepRate picks.
static var fixed_step_rate := 0
## Callable(pos: Vector3) -> Vector3. Wind in m/s.
static var wind_provider: Callable = Callable()

static var _tuning: Dictionary = {}
static var _materials: Dictionary = {}

## Live registries. Objects and flex bodies add/remove themselves.
static var objects: Array = []
static var flex_bodies: Array = []
## Sticky bonds made by Hand.attach() (resin, mud). Same force-limited weld as a rope wrap.
static var bonds: Array = []


static func tuning() -> Dictionary:
	if _tuning.is_empty():
		reload_tuning()
	return _tuning


## Reads the tuning file again (handy while balancing).
static func reload_tuning(path: String = TUNING_PATH) -> void:
	var text := FileAccess.get_file_as_string(path)
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("SandboxPhysics: could not parse tuning file %s" % path)
		parsed = {}
	_tuning = parsed
	_materials.clear()
	var mats: Dictionary = _tuning.get("materials", {})
	for mat_name in mats.keys():
		_materials[mat_name] = SandboxMaterial.from_dict(mat_name, mats[mat_name])


## Shortcut: SandboxPhysics.t("heat", "tick_interval")
static func t(section: String, key: String, fallback = 0.0):
	var sec: Dictionary = tuning().get(section, {})
	return sec.get(key, fallback)


static func material(mat_name: String) -> SandboxMaterial:
	tuning()
	if not _materials.has(mat_name):
		push_warning("SandboxPhysics: unknown material '%s', using stone" % mat_name)
		return _materials.get("stone")
	return _materials[mat_name]


static func material_names() -> Array:
	tuning()
	return _materials.keys()


static func gravity_at(pos: Vector3) -> Vector3:
	if gravity_provider.is_valid():
		return gravity_provider.call(pos)
	var g: float = ProjectSettings.get_setting("physics/3d/default_gravity", 9.8)
	var dir: Vector3 = ProjectSettings.get_setting("physics/3d/default_gravity_vector", Vector3.DOWN)
	return dir * g


static func ambient_temp_at(pos: Vector3) -> float:
	if ambient_temp_provider.is_valid():
		return ambient_temp_provider.call(pos)
	return float(t("world", "ambient_temp", 15.0))


static func wetness_at(pos: Vector3) -> float:
	if wetness_provider.is_valid():
		return wetness_provider.call(pos)
	return 0.0


static func wind_at(pos: Vector3) -> Vector3:
	if wind_provider.is_valid():
		return wind_provider.call(pos)
	return Vector3.ZERO


## Nodes in this group count as "someone is here": detail physics runs near them.
const FOCUS_GROUP := &"physics_focus"


## Flat test scenes (playground, tests, benchmark): the project turns world gravity
## off because the planet makes its own (point gravity to the centre). A flat scene
## calls this to get ordinary straight-down gravity back, for rigid bodies (the
## physics space) and for ropes / hands (gravity_provider).
static func use_flat_gravity(world: World3D, g: float = 9.81) -> void:
	PhysicsServer3D.area_set_param(world.space, PhysicsServer3D.AREA_PARAM_GRAVITY, g)
	PhysicsServer3D.area_set_param(world.space, PhysicsServer3D.AREA_PARAM_GRAVITY_VECTOR, Vector3.DOWN)
	gravity_provider = func(_p: Vector3) -> Vector3: return Vector3.DOWN * g


static func reset_registries() -> void:
	objects.clear()
	flex_bodies.clear()
	bonds.clear()
