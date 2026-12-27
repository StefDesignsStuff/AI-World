extends SceneTree
## Checks the open plains between forests and that forests thin out towards their
## edge, also after painting land and in worlds saved before there were plains.
## Run:  godot --headless --script res://tests/plains_test.gd

const PATH := "user://plains_test.world"
const TREES := ["tree", "pine", "jungle", "emergent", "spruce", "birch", "cactus", "fungus"]

var ok := true
var pl: Planet


func _initialize() -> void:
	_run.call_deferred()


func check(cond: bool, what: String) -> void:
	print(("PASS  " if cond else "FAIL  ") + what)
	ok = ok and cond


func trees_on(fi: int) -> int:
	var n := 0
	for t in (pl._grow_face_props(fi, false)[0] as PackedByteArray):
		n += 1 if TREES.has(Planet.PROP_TYPES[t]) else 0
	return n


## Vertices where two kinds of forest touch.
func contacts() -> int:
	var n := 0
	for v in pl._verts.size():
		var first := 0
		for j in range(pl._v_face_start[v], pl._v_face_start[v + 1]):
			var k := pl._forest_kind(pl._v_faces[j])
			if k > 0 and first > 0 and k != first:
				n += 1
				break
			if k > 0:
				first = k
	return n


func _run() -> void:
	pl = Planet.new()
	root.add_child(pl)
	await pl.generate(Tuning.integer("world", "seed", 1), 6000.0, 6)
	check(contacts() == 0, "two kinds of forest never touch (%d places)" % contacts())
	var plains := PackedInt32Array()
	var by_ring := {}   # rainforest: depth of the whole face -> [trees, faces]
	var deep_face := -1
	for fi in pl._face_biome.size():
		var b := int(pl._face_biome[fi])
		if b == Planet.Biome.PLAINS:
			plains.append(fi)
		elif b == Planet.Biome.JUNGLE and pl._face_wlevel[fi] == Planet.NO_WATER:
			var d := 0.0
			for k in 3:
				d += pl._forest_depth(pl._faces[fi * 3 + k]) / 3.0
			var step := int(d * 2.99)
			var e: Array = by_ring.get(step, [0, 0])
			if e[1] < 80:
				by_ring[step] = [e[0] + trees_on(fi), e[1] + 1]
			if d >= 1.0 and deep_face < 0:
				deep_face = fi
	check(plains.size() > 100, "%d faces of plains" % plains.size())
	var n := 0
	for i in mini(plains.size(), 300):
		n += trees_on(plains[i])
	check(n == 0, "no trees on the plains (%d)" % n)
	var line := PackedFloat32Array()
	for step in 3:
		line.append(by_ring[step][0] / float(maxi(by_ring[step][1], 1)))
	check(line[0] < line[1] * 0.6 and line[1] < line[2] * 0.95,
			"trees per face from the edge into the rainforest: %.0f, %.0f, %.0f" % [line[0], line[1], line[2]])

	# Paint plains into deep forest: the trees around it get thinner, the painted
	# ones go, and hand-removed trees stay gone.
	check(deep_face >= 0, "found deep rainforest")
	var at := pl.surface_point(pl._verts[pl._faces[deep_face * 3]], false)
	var before := trees_on(deep_face)
	pl.edit_props(at, 60.0, false)
	var cut := trees_on(deep_face)
	var gone: PackedInt32Array = pl._prop_edits[deep_face].removed.duplicate()
	check(cut < before * 0.9, "trees removed by hand (%d -> %d)" % [before, cut])
	var far_v := -1   # two edges away, so deep_face itself is not painted
	var ring := {}
	for j in range(pl._v_face_start[pl._faces[deep_face * 3]] * 2, pl._v_face_start[pl._faces[deep_face * 3] + 1] * 2):
		ring[pl._v_adj[j]] = true
	for u: int in ring:
		for j in range(pl._v_face_start[u] * 2, pl._v_face_start[u + 1] * 2):
			var w := pl._v_adj[j]
			var mine := pl._faces.slice(deep_face * 3, deep_face * 3 + 3)
			if not ring.has(w) and not mine.has(w):
				far_v = w
	pl.paint_biome(pl.surface_point(pl._verts[far_v], false), 20.0, Planet.Biome.PLAINS)
	check(trees_on(pl._v_faces[pl._v_face_start[far_v]]) == 0, "painted plains have no trees")
	check(pl._forest_depth(pl._faces[deep_face * 3]) < 1.0, "the forest beside painted plains knows its new edge")
	check(pl._prop_edits[deep_face].removed == gone and trees_on(deep_face) <= cut, "trees removed by hand stay gone")
	var cached := PackedByteArray(pl._vforest_depth)
	var edge_ok := true
	pl._vforest_edge.fill(255)
	pl._vforest_depth.fill(255)
	for v in cached.size():
		if cached[v] != 255:
			pl._forest_depth(v)
			edge_ok = edge_ok and pl._vforest_depth[v] == cached[v]
	check(edge_ok, "forest edges after painting are the same as worked out fresh")

	# A world from before the plains gets them on load; a new one is left as saved.
	pl.save_world(PATH)
	var saved := pl._face_biome.duplicate()
	await pl.load_world(PATH)
	check(pl._face_biome == saved, "a saved world comes back the same")
	var f := FileAccess.open_compressed(PATH, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	var d: Dictionary = f.get_var()
	f.close()
	d.erase("plains")
	for fi in d.biome.size():
		if d.biome[fi] == Planet.Biome.PLAINS:
			d.biome[fi] = Planet.Biome.JUNGLE
		if d.bank[fi] == Planet.Biome.PLAINS:
			d.bank[fi] = Planet.Biome.JUNGLE
	d.prop_edits = {}
	f = FileAccess.open_compressed(PATH, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	f.store_var(d)
	f.close()
	await pl.load_world(PATH)
	check(pl._face_biome.count(Planet.Biome.PLAINS) > 100 and contacts() == 0, "an older saved world gets its plains")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	print("PLAINS TEST ", "PASSED" if ok else "FAILED")
	quit(0 if ok else 1)
