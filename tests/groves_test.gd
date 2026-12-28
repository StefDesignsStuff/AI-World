extends SceneTree
## Checks that kinds of trees fade into each other inside a forest: no line where
## the favourite tree suddenly changes, but still groves of different trees.
## Run:  godot --headless --script res://tests/groves_test.gd

const SAMPLES := 1600   # trees per face: enough that luck moves the share by only ~1%

var ok := true
var pl: Planet


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


## Share of umbrella trees (the yellow ones) among the jungle trees of a face.
func umbrellas(fi: int, ti: int) -> float:
	var data := PackedFloat32Array()
	for k in SAMPLES:
		var u := fposmod(k * 0.7548777, 1.0)
		var v := fposmod(k * 0.5698403, 1.0)
		if u + v > 1.0:
			u = 1.0 - u
			v = 1.0 - v
		data.append_array(PackedFloat32Array([u, v, 0, 0, 1, 1, 1, 1]))
	var n := 0
	for k in SAMPLES:
		n += 1 if pl.prop_species(fi, k, ti, data) == "umbrella" else 0
	return float(n) / SAMPLES


func _run() -> void:
	pl = Planet.new()
	root.add_child(pl)
	# A small ball with map triangles about as wide as on the real planet (~100 m).
	await pl.generate(Tuning.integer("world", "seed", 1), 6000.0, 6)
	var ti := Planet.PROP_TYPES.find("jungle")
	var share := {}
	var get_share := func(fi: int) -> float:
		if not share.has(fi):
			share[fi] = umbrellas(fi, ti)
		return share[fi]
	var worst := 0.0
	var low := 1.0
	var high := 0.0
	var sum := 0.0
	var n := 0
	# Every rainforest face looked at against the faces it shares an edge with.
	for fi in range(0, pl._face_biome.size(), 7):
		if pl._face_biome[fi] != Planet.Biome.JUNGLE or pl.is_river_face(fi) or pl._face_oasis[fi] > 0:
			continue
		var a: float = get_share.call(fi)
		low = minf(low, a); high = maxf(high, a); sum += a; n += 1
		var v := pl._faces[fi * 3]
		for j in range(pl._v_face_start[v], pl._v_face_start[v + 1]):
			var g := pl._v_faces[j]
			var shared := 0
			for q in 3:
				shared += 1 if pl._faces.slice(fi * 3, fi * 3 + 3).has(pl._faces[g * 3 + q]) else 0
			if shared == 2 and pl._face_biome[g] == Planet.Biome.JUNGLE and not pl.is_river_face(g):
				worst = maxf(worst, absf(a - get_share.call(g)))
	print("%d faces, umbrella trees %.0f%% to %.0f%%, %.0f%% on average, biggest jump %.0f%%" % [n, low * 100, high * 100, sum / n * 100, worst * 100])
	check(worst < 0.25, "no sudden change of trees between neighbouring faces")
	check(high - low > 0.35, "there are still groves")
	check(absf(sum / n - 0.25) < 0.08, "umbrella trees are as common as they should be")
	var data: PackedFloat32Array = pl._grow_face_props(0, false)[1]
	if data.size() >= 8:
		check(pl.prop_species(0, 0, ti, data) == pl.prop_species(0, 0, ti, data), "the same tree every time")
	print("ALL PASSED" if ok else "SOMETHING FAILED")
	quit(0 if ok else 1)
