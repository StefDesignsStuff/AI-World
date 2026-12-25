extends SceneTree
## Checks every Blender plant: godot --headless --path . --script tests/plant_models_test.gd

var _bad := 0


func _initialize() -> void:
	var all := PlantModels.names()
	_check(all.size() >= 30, "%d plants found" % all.size())
	for n: String in all:
		var bush: bool = PlantModels.info()[n]["type"] == "bush"
		for look: String in PlantModels.LOOKS:
			var near := PlantModels.mesh(n, look)
			var far := PlantModels.mesh(n, look, true)
			if near == null or (far == null) != bush:
				_check(false, "%s %s is missing" % [n, look])
				continue
			_check_mesh(near, "%s %s" % [n, look], 100 if bush else 400)
			if far:
				_check_mesh(far, "%s %s far" % [n, look], 30)
	print("PLANT MODELS: %s" % ("all good" if _bad == 0 else "%d problems" % _bad))
	quit(1 if _bad else 0)


func _check_mesh(m: Mesh, what: String, most: int) -> void:
	var a := m.surface_get_arrays(0)
	var verts: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var index: Variant = a[Mesh.ARRAY_INDEX]
	var tris: int = (index.size() if index else verts.size()) / 3
	_check(m.get_surface_count() == 1, what + ": one surface")
	_check(tris > 0 and tris <= most, "%s: %d triangles, the limit is %d" % [what, tris, most])
	var box := m.get_aabb()
	_check(box.position.y > -0.2 and box.position.y < 0.12, "%s: stands on the ground (%.2f)" % [what, box.position.y])
	var cols: PackedColorArray = a[Mesh.ARRAY_COLOR]
	_check(cols.size() == verts.size(), what + ": has colours")


func _check(ok: bool, what: String) -> void:
	if not ok:
		_bad += 1
		print("FAIL ", what)
