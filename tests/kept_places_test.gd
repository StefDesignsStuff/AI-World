extends SceneTree
## Places you leave stay in memory. Checks that coming back shows exactly what a fresh
## build shows, that edits and seasons are not missed, that nothing kept is solid, and
## that the memory limit holds.
## Run:  godot --headless --fixed-fps 60 --script res://tests/kept_places_test.gd

var ok := true
var pl: Planet
var cam: Camera3D
var grass: DetailScatter


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


## Puts the camera there and builds everything; returns how long that took (ms).
func go(p: Vector3) -> int:
	cam.position = p + p.normalized() * 2.0
	var t0 := Time.get_ticks_msec()
	pl.terrain.finish_now()
	pl.props.finish_now()
	grass.fill_all_now()
	return Time.get_ticks_msec() - t0


## Everything that is drawn now, as numbers to compare.
func picture() -> Dictionary:
	var out := {}
	for t in pl.terrain._tiles:
		var mi: MeshInstance3D = pl.terrain._tiles[t]
		out["ground %d" % t] = hash([mi.position, mi.mesh.surface_get_arrays(0),
				(mi.get_child(0) as MeshInstance3D).mesh.surface_get_arrays(0) if mi.get_child_count() else []])
	for r in pl.terrain._roots:
		out["root %d" % r] = hash((pl.terrain._roots[r] as MeshInstance3D).mesh.surface_get_arrays(0))
	for t in pl.props._tiles:
		out["plants %d" % t] = _plants(pl.props._tiles[t][1])
	for c in grass._cells:
		out["grass %d" % c] = _plants(grass._cells[c])
	return out


func _plants(nodes: Array) -> int:
	var all := []
	for n: MultiMeshInstance3D in nodes:
		var mm := n.multimesh
		all.append([n.visible, n.transform, mm.mesh.get_instance_id(), mm.instance_count, mm.buffer])
	return hash(all)


func differences(a: Dictionary, b: Dictionary) -> int:
	var n := 0
	for k in a:
		if a[k] != b.get(k):
			n += 1
	return n + absi(a.size() - b.size())


## The same place built from nothing.
func fresh(p: Vector3) -> Dictionary:
	go(-p)
	pl.kept.clear()
	pl.props._cache.clear()
	pl.props._far_cache.clear()
	go(p)
	return picture()


func _run() -> void:
	pl = Planet.new()
	root.add_child(pl)
	await pl.generate(5, 3000.0, 6)
	cam = Camera3D.new()
	root.add_child(cam)
	cam.make_current()
	grass = DetailScatter.new()
	grass.source = pl
	root.add_child(grass)
	for n: Node in [pl, pl.terrain, pl.props, grass]:
		n.set_process(false)   # (the test says when)

	# A river in the forest, so all kinds of pieces are there.
	var face := -1
	for fi in pl._faces.size() / 3:
		if pl.is_river_face(fi) and pl._grow_face_props(fi, false)[0].size() > 5:
			face = fi
			break
	var a := pl.surface_point(pl._verts[pl._faces[face * 3]])
	var first := go(a)
	var before := picture()
	check(before.size() > 50, "there is something to see (%d pieces)" % before.size())
	go(-a)
	var solid := 0
	for e: Array in pl.kept._things.values():
		for n in e[0]:
			if n is Node and (n.visible or not n is MultiMeshInstance3D):
				solid += 1
	check(pl.kept.used > 0 and solid == 0, "left places are kept, hidden and not solid (%d MB)" % (pl.kept.used / 1048576))
	var back := go(a)
	check(differences(before, picture()) == 0, "coming back shows the same place")
	check(back * 2 < first, "coming back is quick (%d ms, first time %d ms)" % [back, first])
	check(differences(fresh(a), picture()) == 0 and differences(before, picture()) == 0, "and it is what a fresh build shows")

	# Edited while nobody was there.
	go(-a)
	pl.edit_height(a, 60.0, 8.0, "raise")
	go(a)
	var edited := picture()
	check(differences(before, edited) > 0, "an edit made while away is there")
	check(differences(fresh(a), edited) == 0, "everything around the edit is right too")
	# (An edit also moves the middle of a tile, which its untouched faces hang from.)
	var off := 0
	for k in 3:
		var c := pl.surface_point(pl._verts[pl._faces[face * 3 + k]])
		go(c)
		go(-c)
		pl.edit_height(c, 60.0, 8.0, "raise")
		go(c)
		var now := picture()
		off += differences(fresh(c), now)
	check(off == 0, "also beside edits at other corners (%d pieces off)" % off)
	go(a)

	# Another season (every quarter of the year, so at least one look is new here).
	var sky := SkySystem.new()
	Climate._sky = sky
	go(-a)
	go(a)
	var looks := {}
	for quarter in 4:
		go(-a)
		sky.time_days = sky.year_days * (quarter + 0.5) / 4.0
		go(a)
		var now := picture()
		looks[hash(now)] = true
		check(differences(fresh(a), now) == 0, "season %d looks right after coming back" % quarter)
	check(looks.size() > 1, "the seasons do look different here (%d looks)" % looks.size())
	Climate._sky = null
	sky.free()

	# The limit.
	go(a)
	go(-a)
	pl.kept.limit = pl.kept.used / 2
	go(a)
	go(-a)
	check(pl.kept.used <= pl.kept.limit, "it never keeps more than the limit")
	pl.kept.limit = 0
	go(a)
	var nothing := pl.kept.used
	go(-a)
	check(nothing == 0 and pl.kept.used == 0, "limit 0 keeps nothing")
	print("ALL PASS" if ok else "SOME CHECKS FAILED")
	quit(0 if ok else 1)
