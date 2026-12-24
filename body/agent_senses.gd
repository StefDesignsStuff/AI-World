class_name AgentSenses
extends RefCounted
## The eyes, ears and skin of one body, in exactly the layout the brain reads
## (ai/aiworld/interface.py: vision rays, then sounds, then touch).
## Raw signals only: the brain never gets names, positions or biomes.
##
## Vision is a flat fan of rays that turns and tilts with the eyes. Every ray stops
## at the first thing you could see there: ground, water, plants (their real mesh,
## also the ones you can walk through), loose objects, ropes and other bodies.

const MAX_RAYS := 24
const RAY_DIM := 10       ## hit, distance, r, g, b, size, kin, mark a, b, c
const SOUND_DIM := 5 * 4
const DIM := MAX_RAYS * RAY_DIM + SOUND_DIM + 5 * 4

var body: AgentBody
var planet: Planet

var _tri := {}            ## Mesh -> {"tm": TriangleMesh, "col": PackedColorArray, "r": float}
var _near_faces := PackedInt32Array()   ## macro faces of ground within sight
var _near_props: Array = []   ## [centre, radius, inverse transform, transform, type, tint]
var _near_at := Vector3.INF
var _near_reach := 0.0


func _init(p_body: AgentBody, p_planet: Planet) -> void:
	body = p_body
	planet = p_planet


## The whole sensor block for this moment.
func read(n_rays: int, sight: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(DIM)
	var rays := see(n_rays, sight)
	for i in rays.size():
		var h: Dictionary = rays[i]
		var o := i * RAY_DIM
		out[o + 1] = 1.0
		if h.is_empty():
			continue
		out[o] = 1.0
		out[o + 1] = h["distance"] / sight
		out[o + 2] = h["color"].r
		out[o + 3] = h["color"].g
		out[o + 4] = h["color"].b
		out[o + 5] = h["size"]
		out[o + 6] = h["kin"]
	# Sounds: nothing in the world makes any yet, so the ears stay at zero.
	var t := MAX_RAYS * RAY_DIM + SOUND_DIM
	var scale_c := Tuning.num("senses", "temperature_scale_c", 40.0)
	var felt := body.touch()
	for part in AgentBody.PARTS:
		var f: Array = felt[part]
		out[t] = f[0]
		out[t + 1] = f[1]
		out[t + 2] = f[2] / scale_c
		out[t + 3] = f[3]
		t += 4
	return out


## One Dictionary per ray, left to right. Empty = nothing within sight, otherwise
## distance (m), color, size (0..1), kin, and `what` (for the debug view only).
func see(n_rays: int, sight: float) -> Array:
	var eye := body.eye_transform()
	var fov := deg_to_rad(Tuning.num("senses", "fov_deg", 160.0))
	_find_near_props(eye.origin, sight)
	var out: Array = []
	for i in mini(n_rays, MAX_RAYS):
		var angle := -fov * 0.5 + fov * (i + 0.5) / n_rays
		var dir := eye.basis * (Basis(Vector3.UP, -angle) * Vector3.FORWARD)
		out.append(cast(eye.origin, dir.normalized(), sight))
	return out


## The first visible thing along one ray.
func cast(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	var hit := {}
	hit = _nearer(hit, _cast_ground(from, dir, sight))
	hit = _nearer(hit, _cast_props(from, dir, sight))
	hit = _nearer(hit, _cast_loose(from, dir, sight))
	hit = _nearer(hit, _cast_ropes(from, dir, sight))
	return hit


## Fresh water at a point: how far its surface is above the point (m, negative =
## below), or -INF if there is no fresh water there.
func fresh_water_above(point: Vector3) -> float:
	var up := Planet.up_at(point)
	var from := point + up * 5.0
	var w := _cast_water(from, -up, 10.0)
	if w.is_empty() or not w["fresh"]:
		return -INF
	var g: Dictionary = _cast_fine_ground(from, -up, 10.0)
	if not g.is_empty() and g["distance"] < w["distance"]:
		return -INF
	return 5.0 - w["distance"]


func _nearer(a: Dictionary, b: Dictionary) -> Dictionary:
	if a.is_empty() or (not b.is_empty() and b["distance"] < a["distance"]):
		return b
	return a


static func size_of(metres: float) -> float:
	return clampf(sqrt(metres / 10.0), 0.0, 1.0)


# ---------------------------------------------------------------- ground and water

func _cast_ground(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	return _nearer(_cast_fine_ground(from, dir, sight), _cast_water(from, dir, sight))


## The ground as it really is up close (the same fine triangles you stand on).
func _cast_fine_ground(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	var lod: TerrainLOD = planet.terrain
	if lod == null:
		return {}
	var faces := _near_faces
	if from.distance_to(_near_at) > 4.0 or faces.is_empty():
		faces = PackedInt32Array()
		for fd in lod._faces_near(from, sight + 5.0):
			faces.append(fd[0])
	var best := {}
	var seg := AABB(from, Vector3.ZERO).expand(from + dir * sight)
	for fi in faces:
		var sf := lod.sense_face(fi)
		if not (sf["box"] as AABB).intersects(seg):
			continue
		var r: Dictionary = (sf["tm"] as TriangleMesh).intersect_ray(from, dir)
		if r.is_empty():
			continue
		var d := from.distance_to(r["position"])
		if d > sight or (not best.is_empty() and d >= best["distance"]):
			continue
		best = {"distance": d, "color": (sf["col"] as PackedColorArray)[int(r["face_index"])],
				"size": 1.0, "kin": 0.0, "what": "ground",
				"radius": (r["position"] as Vector3).length(), "fresh": false}
	return best


func _cast_water(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	# Sea level water moves with the tide (in the shader), rivers above it don't.
	var tide := SkySystem.tide_at(from)
	var sea := _cast_water_meshes(from - Planet.up_at(from) * tide, dir, sight)
	if not sea.is_empty() and absf(sea["radius"] - Planet.radius) > 0.05:
		sea = {}
	var high := _cast_water_meshes(from, dir, sight)
	if not high.is_empty() and absf(high["radius"] - Planet.radius) <= 0.05:
		high = {}
	return _nearer(sea, high)


## The water surfaces of the planet.
func _cast_water_meshes(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	var best := {}
	var box := AABB(from, Vector3.ZERO).grow(sight + 3.0)
	if planet.terrain == null:
		return best
	for mesh: Mesh in planet.terrain.water_meshes():
		if not mesh.get_aabb().intersects(box):
			continue
		var t := _triangles(mesh)
		var r: Dictionary = t["tm"].intersect_ray(from, dir)
		if r.is_empty():
			continue
		var d := from.distance_to(r["position"])
		if d > sight or (not best.is_empty() and d >= best["distance"]):
			continue
		var c: Color = t["col"][int(r["face_index"]) * 3]
		best = {"distance": d, "color": c, "size": 1.0, "kin": 0.0,
				"what": "water",
				"radius": (r["position"] as Vector3).length(),
				"fresh": _is_fresh(c)}
	return best


## Mesh colours are stored with 8 bits per channel, so compare loosely.
func _is_fresh(c: Color) -> bool:
	return absf(c.r - Planet.FRESH_COLOR.r) + absf(c.g - Planet.FRESH_COLOR.g) < 0.03


func _triangles(mesh: Mesh) -> Dictionary:
	if not _tri.has(mesh):
		var cols := PackedColorArray()
		var r := 0.0
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var c: PackedColorArray = a[Mesh.ARRAY_COLOR] if a[Mesh.ARRAY_COLOR] != null else PackedColorArray()
			if c.is_empty():
				c.resize(v.size())
				c.fill(Color.GRAY)
			if a[Mesh.ARRAY_INDEX] != null:
				for k in a[Mesh.ARRAY_INDEX]:
					cols.append(c[k])
			else:
				cols.append_array(c)
			for p in v:
				r = maxf(r, p.length())
		_tri[mesh] = {"tm": mesh.generate_triangle_mesh(), "col": cols, "r": r}
	return _tri[mesh]


# ---------------------------------------------------------------- plants and rocks

## Collects the plants and ground close enough to matter. Redone after walking a few metres.
func _find_near_props(at: Vector3, sight: float) -> void:
	if _near_reach == sight and at.distance_to(_near_at) < 4.0:
		return
	_near_at = at
	_near_reach = sight
	_near_props.clear()
	_near_faces = PackedInt32Array()
	if planet.terrain:
		for fd in planet.terrain._faces_near(at, sight + 9.0):
			_near_faces.append(fd[0])
	for e in planet.props_near(at, sight + 20.0):
		var type := Planet.PROP_TYPES.find(e.type)
		var mesh: Mesh = planet._meshes[e.type]
		var xf: Transform3D = e.xf
		var r: float = _triangles(mesh)["r"] * xf.basis.get_scale().x
		_near_props.append([xf.origin, r, xf.affine_inverse(), xf, type, e.tint])


func _cast_props(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	var best := {}
	for p in _near_props:
		var to: Vector3 = p[0] - from
		var along := to.dot(dir)
		if along < -p[1] or along > sight + p[1] or (to - dir * along).length() > p[1]:
			continue
		var pname: String = Planet.PROP_TYPES[p[4]]
		var mesh: Mesh = planet._meshes[pname]
		var t := _triangles(mesh)
		var inv: Transform3D = p[2]
		var r: Dictionary = t["tm"].intersect_ray(inv * from, (inv.basis * dir).normalized())
		if r.is_empty():
			continue
		var d := from.distance_to((p[3] as Transform3D) * (r["position"] as Vector3))
		if d > sight or (not best.is_empty() and d >= best["distance"]):
			continue
		var c: Color = t["col"][int(r["face_index"]) * 3]
		best = {"distance": d, "color": c * p[5], "kin": 0.0, "what": pname,
				"size": size_of(mesh.get_aabb().get_longest_axis_size() * (p[3] as Transform3D).basis.get_scale().x)}
	return best


# ---------------------------------------------------------------- loose things

func _cast_loose(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, from + dir * sight,
			Planet.OBJECT_LAYER | AgentBody.BODY_LAYER, [body.get_rid()])
	var r := body.get_world_3d().direct_space_state.intersect_ray(q)
	if r.is_empty():
		return {}
	var o: Object = r["collider"]
	var out := {"distance": from.distance_to(r["position"]), "color": Color.GRAY, "size": 0.3, "kin": 0.0, "what": "object"}
	if o is AgentBody:
		out["kin"] = 1.0
		out["size"] = size_of(o.height)
		out["color"] = Color(0.32, 0.42, 0.55)
		out["what"] = "agent"
	elif o is SandboxObject:
		out["size"] = size_of(o.max_dimension())
		out["color"] = Color(1.0, 0.55, 0.1) if o.burning else o._render_mat.albedo_color
		out["what"] = str(o.mat.name) + (" (burning)" if o.burning else "")
	return out


## Ropes have no physics shape, so test their beads.
func _cast_ropes(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	var best := {}
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb) or fb.pos.is_empty() or fb.center().distance_to(from) > sight + 5.0:
			continue
		for p in fb.pos:
			var along: float = (p - from).dot(dir)
			if along <= 0.0 or along > sight or (not best.is_empty() and along >= best["distance"]):
				continue
			if (from + dir * along).distance_to(p) <= maxf(fb.radius, 0.01):
				best = {"distance": along, "color": SandboxPhysics.material(fb.mat.name).color,
						"size": size_of(fb.total_length()), "kin": 0.0, "what": str(fb.mat.name) + " rope"}
	return best
