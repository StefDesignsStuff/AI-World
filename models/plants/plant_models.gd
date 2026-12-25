class_name PlantModels
extends RefCounted
## The Blender trees and bushes, one mesh per plant, season and distance.
##
##   PlantModels.mesh("oak", "autumn")         the near model
##   PlantModels.mesh("oak", "autumn", true)   the far model (null for bushes)
##
## All looks of a plant share the same trunk, so changing the season only means
## giving a MultiMesh another mesh. The meshes have one surface, sRGB vertex
## colours and no material: they expect the planet's double-sided props material.
## The models come from tools/blender/build_plants.py.

const DIR := "res://models/plants/"
const LOOKS := ["spring", "summer", "autumn", "winter", "snow"]

static var _info := {}
static var _meshes := {}     # plant name -> {"summer": Mesh, "summer_far": Mesh, ...}


## Every plant: name -> {"type": "leafy" / "pine" / "jungle" / "bush", "height_m", "triangles"}.
static func info() -> Dictionary:
	if _info.is_empty():
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(DIR + "plants.json"))
		if data is Dictionary:
			_info = data
		else:
			push_error("Could not read %splants.json" % DIR)
	return _info


## Names of the plants of one type, or all of them.
static func names(type := "") -> Array:
	return info().keys().filter(func(n: String) -> bool: return type == "" or info()[n]["type"] == type)


## The mesh of a plant in a season. Jungle plants have no snow look and give their winter one.
static func mesh(species: String, look := "summer", far := false) -> Mesh:
	if not _meshes.has(species):
		_meshes[species] = _load(species)
	var set_of: Dictionary = _meshes[species]
	var end := "_far" if far else ""
	if look == "snow" and not set_of.has("snow"):
		look = "winter"
	return set_of.get(look + end)


static func _load(species: String) -> Dictionary:
	var out := {}
	if not info().has(species):
		push_error("There is no plant called '%s'" % species)
		return out
	var path := "%s%s/%s.glb" % [DIR, info()[species]["type"], species]
	var scene := load(path) as PackedScene
	if scene == null:
		push_error("Could not load %s" % path)
		return out
	var root := scene.instantiate()
	for node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		out[String(node.name).trim_prefix(species + "_")] = _game_mesh(node.mesh)
	root.free()
	return out


## glTF stores linear colours, the game's props material wants sRGB.
static func _game_mesh(from: Mesh) -> ArrayMesh:
	var a := from.surface_get_arrays(0)
	var cols: PackedColorArray = a[Mesh.ARRAY_COLOR]
	for i in cols.size():
		cols[i] = cols[i].linear_to_srgb()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	for part in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_INDEX]:
		arrays[part] = a[part]
	arrays[Mesh.ARRAY_COLOR] = cols
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m
