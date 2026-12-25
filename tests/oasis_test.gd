extends SceneTree
## Checks the desert oases: fresh water you can walk to and drink, palms around it,
## and that worlds saved before there were oases get the same ones without a rebuild.
## Run:  godot --headless --script res://tests/oasis_test.gd

var ok := true


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


## Middle vertex of every oasis.
func pools(pl: Planet) -> PackedInt32Array:
	var out := PackedInt32Array()
	for fi in pl._face_oasis.size():
		if pl._face_oasis[fi] > 0:
			var v := pl._faces[fi * 3 + pl._face_oasis[fi] - 1]
			if not out.has(v):
				out.append(v)
	return out


func _run() -> void:
	var pl := Planet.new()
	root.add_child(pl)
	await pl.generate(Tuning.integer("world", "seed", 1), 6000.0, 6)
	var mids := pools(pl)
	check(mids.size() >= 3, "%d oases" % mids.size())
	var wet := 0
	var desert := 0
	var easy := 0
	var green := 0
	var smallest := INF
	var largest := 0.0
	for v in mids:
		var up := pl._verts[v]
		var w := pl.water_at(pl.surface_point(up))
		wet += 1 if w.fresh and w.depth > 0.8 else 0
		desert += 1 if pl.is_in_desert(up) else 0
		# Walk from the rim to the middle: how steep, and where does the water start?
		var side := up.cross(Vector3.UP).normalized()
		var steepest := 0.0
		var shore := 0.0
		var last := pl.surface_point(up)
		for m in range(2, int(pl._macro_edge * 0.8), 2):
			var p := pl.surface_point((up * Planet.radius + side * m).normalized())
			steepest = maxf(steepest, absf(p.length() - last.length()) / 2.0)
			if pl.water_at(p).depth > 0.0:
				shore = m
			last = p
		easy += 1 if steepest < 0.6 else 0
		smallest = minf(smallest, shore)
		largest = maxf(largest, shore)
		var palms := 0
		var drowned := 0
		for j in range(pl._v_face_start[v], pl._v_face_start[v + 1]):
			var fi := pl._v_faces[j]
			var grown := pl._grow_face_props(fi, false)
			for k in grown[0].size():
				if grown[0][k] == Planet.PROP_TYPES.find("jungle"):
					palms += 1
					if pl.water_at(pl._face_prop_xf(fi, grown[1], k, 2, 1.0).origin).depth > 0.0:
						drowned += 1
		green += 1 if palms >= 10 and drowned == 0 else 0
		print("  pool: %.1f m deep, shore at %d m, steepest %.2f, %d palms" % [w.depth, shore, steepest, palms])
	check(wet == mids.size(), "every pool holds fresh water")
	check(desert == mids.size(), "all in the desert")
	check(easy == mids.size(), "no steep banks")
	check(smallest >= 6.0 and largest < pl._macro_edge * 0.75, "the water stays inside its hollow (%d-%d m)" % [smallest, largest])
	check(green == mids.size(), "palms on dry ground around every pool")

	# A save from before the oases.
	const FILE := "user://oasis_test.world"
	pl.save_world(FILE)
	check(await pl.load_world(FILE) and pools(pl) == mids, "saved and loaded: the same oases")
	var want := pl._vert_elev.duplicate()
	Tuning._cfg.set_value("oasis", "count", 0)
	await pl.generate(pl.seed_used, 6000.0, 6)
	check(pools(pl).is_empty(), "count=0: none")
	Tuning._cfg.set_value("oasis", "count", 8)
	pl.save_world(FILE)
	var f := FileAccess.open_compressed(FILE, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	var d: Dictionary = f.get_var()
	f.close()
	d.erase("oasis")
	f = FileAccess.open_compressed(FILE, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	f.store_var(d)
	f.close()
	check(await pl.load_world(FILE) and pools(pl) == mids and pl._vert_elev == want, "an older save gets the same oases")
	print("OASIS TEST ", "PASSED" if ok else "FAILED")
	quit(0 if ok else 1)
