class_name AgentSenses
extends RefCounted
## The eyes, ears and skin of one body, in exactly the layout the brain reads
## (ai/aiworld/interface.py: slices, lidar dots, where the dots point, sounds, touch,
## smell, wind and rain, hurt limbs).
## Raw signals only: the brain never gets names, positions or biomes.
##
## Eyes, part 1 (this file): the corner of the eye, a hint where to look. Part 2 is the
## lidar in lidar_eyes.gd, which the agent aims itself.
##
## Part 1 is a fan of slices that turns and tilts with the eyes. Every slice is about
## 9 degrees wide and reaches from well above to well below the gaze, and reports the
## one thing that stands out most in it: the nearest object, berry bunch, rope, body or
## plant that isn't hidden behind something; else water; else the ground. So a small
## thing on the ground can't slip through between two rays, and the brain still gets
## only one entry per slice.

const MAX_RAYS := 24
const RAY_DIM := 11       ## hit, distance, r, g, b, size, kin, mark a, b, c, height
const SOUND_DIM := 5 * 4

var body: AgentBody
var planet: Planet
var eyes: LidarEyes
var nose: Smell

var berries: BerryBushes  ## berries still hanging on bushes (null = none)

static var _tri := {}             ## Mesh -> {"tm": TriangleMesh, "col": PackedColorArray, "mid": Vector3, "r": float}
var _near_faces := PackedInt32Array()   ## macro faces of ground within sight
var _near_water_meshes: Array = []
var _near_props: Array = []   ## [centre, radius, inverse transform, transform, type, tint, lidar notes, mesh]
var place: Place = null       ## where those came from
var eyes_shut := false        ## asleep: ears, skin and nose go on, the eyes see nothing
var _near_at := Vector3.INF
var _near_reach := 0.0


func _init(p_body: AgentBody, p_planet: Planet) -> void:
	body = p_body
	planet = p_planet
	eyes = LidarEyes.new(self)
	nose = Smell.new(body, planet)
	_places.clear()   # maybe a new world


## The whole sensor block for this moment.
func read(n_rays: int, sight: float, n_dots := 0) -> PackedFloat32Array:
	eyes.n_slices = mini(n_rays, MAX_RAYS)
	if eyes_shut:
		eyes.shut(n_dots)
		return block()
	eyes.look(n_dots, sight)
	if not LidarEyes.works():
		eyes.slices = _slow_slices(n_rays, sight)
	return block()


## The corner of the eye without the plug-in in native/: slower, but not blind.
func _slow_slices(n_rays: int, sight: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(MAX_RAYS * RAY_DIM)
	for i in MAX_RAYS:
		out[i * RAY_DIM + 1] = 1.0
	var seen := see(n_rays, sight * eyes.last_clear)
	for i in seen.size():
		var h: Dictionary = seen[i]
		if h.is_empty():
			continue
		var c: Color = h["color"]
		var o := i * RAY_DIM
		var numbers := [1.0, h["distance"] / sight, c.r, c.g, c.b, h["size"], h["kin"]]
		for k in numbers.size():
			out[o + k] = numbers[k]
		out[o + 10] = h["height"]
	return out


## The sensor block for the look the eyes did last. (With many agents: gather() all eyes,
## shoot() them on several threads, then ask for the blocks.)
func block() -> PackedFloat32Array:
	var out := eyes.slices.duplicate()
	out.append_array(eyes.dots)
	out.append_array(eyes.gaze())
	# Sounds: nothing in the world makes any yet, so the ears stay at zero.
	var t := out.size() + SOUND_DIM
	out.resize(t + 5 * 4)
	var scale_c := Tuning.num("senses", "temperature_scale_c", 40.0)
	body.mouth_wet = mouth_at_water()
	var felt := body.touch()
	for part in AgentBody.PARTS:
		var f: Array = felt[part]
		out[t] = f[0]
		out[t + 1] = f[1]
		out[t + 2] = f[2] / scale_c
		out[t + 3] = f[3]
		t += 4
	nose.berries = berries
	out.append_array(nose.sniff(body.mouth_position()))
	out.append_array(_air())
	for part in BodyCondition.PARTS:
		out.append(body.injury(part))
	return out


## Wind and rain on the skin: where the wind comes from (to the right, ahead; both fade out
## when it is calm), how strong it is, rain, and how wet the skin is.
func _air() -> PackedFloat32Array:
	var at := body.eye_transform().origin
	var wind := Climate.wind_at(at)
	var speed := wind.length()
	var from := -wind / maxf(speed, 1.0)
	return PackedFloat32Array([from.dot(body.global_basis.x), from.dot(-body.global_basis.z),
			clampf(speed / Tuning.num("senses", "strong_wind_m_s", 15.0), 0.0, 1.0),
			clampf(Weather.rain_on(at, body.get_world_3d().direct_space_state) / Tuning.num("weather", "max_rain_mm_h", 40.0), 0.0, 1.0),
			body.condition.wetness])


## The slices the slow way, with names, for the debug view and tests (the brain gets the
## fast version from native/lidar_core.c). One Dictionary per slice, left to right.
## Empty = nothing within sight, otherwise distance (m), color, size (0..1), kin, height
## (-1 = far below the gaze, 0 = level with it, 1 = far above) and `what`.
func see(n_rays: int, sight: float) -> Array:
	var eye := body.eye_transform()
	var n := mini(n_rays, MAX_RAYS)
	var fov := deg_to_rad(Tuning.num("senses", "fov_deg", 160.0))
	var tall := deg_to_rad(Tuning.num("senses", "look_up_down_deg", 50.0))
	_find_near_props(eye.origin, sight)
	var things := _things_per_slice(eye, sight, n, fov, tall)
	var plants := _plants_per_slice(eye, sight, n, fov)
	var tilts := [0.0, deg_to_rad(-15.0), deg_to_rad(-35.0)]
	var space := body.get_world_3d().direct_space_state
	var out: Array = []
	for i in n:
		var angle := -fov * 0.5 + fov * (i + 0.5) / n
		var best := {}
		var water := {}
		var ground := {}
		for tilt in tilts:
			var dir: Vector3 = (eye.basis * (Basis(Vector3.UP, -angle) * (Basis(Vector3.RIGHT, tilt) * Vector3.FORWARD))).normalized()
			var g := _cast_fine_ground(eye.origin, dir, sight)
			var w := _cast_water(eye.origin, dir, sight if g.is_empty() else float(g["distance"]))
			var reach: float = sight if g.is_empty() else float(g["distance"])
			if not w.is_empty():
				reach = w["distance"]
				if water.is_empty() or w["distance"] < water["distance"]:
					water = w
					water["height"] = clampf(tilt / tall, -1.0, 1.0)
			elif ground.is_empty() and not g.is_empty():
				ground = g
				ground["height"] = clampf(tilt / tall, -1.0, 1.0)
			var p := _cast_props(eye.origin, dir, reach, plants[i])
			if not p.is_empty():
				p["height"] = clampf(tilt / tall, -1.0, 1.0)
				best = _nearer(best, p)
		for t in things[i]:   # nearest first
			if not best.is_empty() and best["distance"] <= t["distance"]:
				# A plant is nearer somewhere in this slice; the thing still shows
				# if nothing grows right in the line to it (dense undergrowth).
				var to: Vector3 = t["at"] - eye.origin
				if not _cast_props(eye.origin, to.normalized(), to.length() - 0.05, plants[i]).is_empty():
					continue
			var q := PhysicsRayQueryParameters3D.create(eye.origin, t["at"], Planet.TERRAIN_LAYER)
			var r := space.intersect_ray(q)
			if r.is_empty() or eye.origin.distance_to(r["position"]) > t["distance"] - 0.12:
				best = t
				break
		if best.is_empty():
			best = water if not water.is_empty() else ground
		out.append(best)
	return out


## Loose things, hanging berries, ropes and other bodies, sorted into the slices.
func _things_per_slice(eye: Transform3D, sight: float, n: int, fov: float, tall: float) -> Array:
	var out: Array = []
	for i in n:
		out.append([])
	var inv := eye.affine_inverse()
	var add := func(at: Vector3, col: Color, size: float, kin: float, what: String) -> void:
		var d := at.distance_to(eye.origin)
		if d > sight or d < 0.05:
			return
		var l := inv * at
		var side := atan2(l.x, -l.z)
		var high := atan2(l.y, Vector2(l.x, l.z).length())
		if absf(side) >= fov * 0.5 or absf(high) > tall:
			return
		out[int((side + fov * 0.5) / fov * n)].append({"at": at, "distance": d, "color": col,
				"size": size, "kin": kin, "height": high / tall, "what": what})
	for o in SandboxPhysics.objects:
		if not is_instance_valid(o) or o.global_position.distance_to(eye.origin) > sight:
			continue
		# Not what is in my own hands (touch tells me that), and hanging berries come below.
		if o == body.left.held_object or o == body.right.held_object or o.collision_layer == 0:
			continue
		add.call(o.global_position, Color(1.0, 0.55, 0.1) if o.burning else o._render_mat.albedo_color,
				size_of(o.max_dimension()), 0.0, str(o.mat.name) + (" (burning)" if o.burning else ""))
	if berries:
		var berry := SandboxPhysics.material("berry").color
		for at in berries.bunches_near(eye.origin, sight):
			add.call(at, berry, size_of(0.09), 0.0, "berries")
		for e in berries.young_near(eye.origin, sight):
			add.call(e[0], BerryBushes.YOUNG_COLOR, size_of(0.09 * e[1]), 0.0, "young berries")
	for fb in SandboxPhysics.flex_bodies:
		if not is_instance_valid(fb) or fb.pos.is_empty() or fb.center().distance_to(eye.origin) > sight:
			continue
		if fb == body.left.held_flex or fb == body.right.held_flex:
			continue
		add.call(fb.world(fb.nearest_particle(eye.origin)), SandboxPhysics.material(fb.mat.name).color,
				size_of(fb.total_length()), 0.0, str(fb.mat.name) + " rope")
	for a in body.get_tree().get_nodes_in_group("detail_watchers"):
		if a is AgentBody and a != body:
			add.call(a.global_position + a.up_dir() * a.height * 0.6, Color(0.32, 0.42, 0.55), size_of(a.height), 1.0, "agent")
	for list in out:
		list.sort_custom(func(p, q): return p["distance"] < q["distance"])
	return out


## Which plants and rocks could be in which slice (so rays test only those).
func _plants_per_slice(eye: Transform3D, sight: float, n: int, fov: float) -> Array:
	var out: Array = []
	for i in n:
		out.append([])
	var inv := eye.affine_inverse()
	for p in _near_props:
		var r: float = p[1]
		var d := (p[0] as Vector3).distance_to(eye.origin)
		if d > sight + r:
			continue
		var from := 0
		var to := n - 1
		# The slices tilt with the eyes, so sideways angles only hold near the gaze:
		# keep a margin, and take every slice for things close by or right above.
		var flat: Vector3 = inv.basis * ((p[0] as Vector3) - eye.origin)
		if d > r * 1.5 and Vector2(flat.x, flat.z).length() > r * 1.2:
			var side := atan2(flat.x, -flat.z)
			var half := asin(minf(r / Vector2(flat.x, flat.z).length(), 1.0)) + 0.05
			from = maxi(0, floori((side - half + fov * 0.5) / fov * n))
			to = mini(n - 1, floori((side + half + fov * 0.5) / fov * n))
		for i in range(from, to + 1):
			out[i].append(p)
	return out


## Can it drink right now?
func mouth_at_water() -> bool:
	return fresh_water_above(body.mouth_position()) > -Tuning.num("senses", "drink_reach_m", 0.25)


## Feeling your own body (OWN_FEATURES in ai/aiworld/interface.py). The two tastes are
## added by BrainLink, which knows what was bitten.
func own() -> Array:
	return [body.pitch / 1.45, 1.0 if body.crouching else 0.0]


## Fresh water at a point: how far its surface is above the point (m, negative =
## below), or -INF if there is no fresh water there.
func fresh_water_above(point: Vector3) -> float:
	var up := Planet.up_at(point)
	var w := planet.water_at(point)
	if not w["fresh"] or absf(w["depth"]) > 5.0:
		return -INF
	_find_near_props(point, _near_reach if _near_reach > 0.0 else 15.0)
	var g := _cast_fine_ground(point + up * 5.0, -up, 10.0)
	if not g.is_empty() and 5.0 - g["distance"] > w["depth"]:
		return -INF   # the bank is higher than the water here
	return w["depth"]


func _nearer(a: Dictionary, b: Dictionary) -> Dictionary:
	if a.is_empty() or (not b.is_empty() and b["distance"] < a["distance"]):
		return b
	return a


static func size_of(metres: float) -> float:
	return clampf(sqrt(metres / 10.0), 0.0, 1.0)


# ---------------------------------------------------------------- ground and water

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
				"radius": (r["position"] as Vector3).length()}
	return best


func _cast_water(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	if _near_water_meshes.is_empty():
		return {}
	# Sea level water moves with the tide (in the shader), rivers above it don't.
	var tide := SkySystem.tide_at(from)
	var sea := _cast_water_meshes(from - Planet.up_at(from) * tide, dir, sight)
	if not sea.is_empty() and absf(sea["radius"] - Planet.radius) > 0.05:
		sea = {}
	# Rivers and lakes rise and fall with the rain instead.
	var up := Planet.up_at(from)
	var rise := Weather.river_rise_at(from, maxf(from.length() - Planet.radius, 0.0))
	var high := _cast_water_meshes(from - up * rise, dir, sight)
	if not high.is_empty() and absf(high["radius"] - Planet.radius) <= 0.05:
		high = {}
	if rise > 0.0 and not high.is_empty():
		# Floods thin out away from the river: is there really water here?
		var spot: Vector3 = from + dir * float(high["distance"])
		if absf(planet.water_at(spot)["depth"]) > 0.4:
			high = _cast_water_meshes(from, dir, sight)
			if not high.is_empty() and absf(high["radius"] - Planet.radius) <= 0.05:
				high = {}
	return _nearer(sea, high)


## The water surfaces of the planet.
func _cast_water_meshes(from: Vector3, dir: Vector3, sight: float) -> Dictionary:
	var best := {}
	for mesh: Mesh in _near_water_meshes:
		if not mesh.get_aabb().intersects_segment(from, from + dir * sight):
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
				"radius": (r["position"] as Vector3).length()}
	return best


func _triangles(mesh: Mesh) -> Dictionary:
	if not _tri.has(mesh):
		var cols := PackedColorArray()
		var r := 0.0
		var mid := mesh.get_aabb().get_center()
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
				r = maxf(r, p.distance_to(mid))
		_tri[mesh] = {"tm": mesh.generate_triangle_mesh(), "col": cols, "mid": mid, "r": r}
	return _tri[mesh]


# ---------------------------------------------------------------- plants and rocks

## What stands still around one patch of land (PATCH wide): ground, water, plants and rocks.
## Finding it is slow, so everyone who looks from the same patch shares it for a while.
class Place:
	var at := Vector3.INF
	var found_at := 0
	var faces := PackedInt32Array()
	var water: Array = []
	var props: Array = []      ## [centre, radius, inverse transform, transform, type, tint, its numbers for LidarCore]
	# The same as LidarCore wants it. Filled in by LidarEyes.
	var still := PackedFloat32Array()
	var sea_at := PackedInt32Array()
	var river_at := {}
	var emptied := -1


const PATCH := 4.0
const KEEP_FRAMES := 1200      ## then look again: the ground or the plants may have been changed
const MOST_PLACES := 600
static var _places := {}


## The plants and ground close enough to matter for eyes at this point.
func _find_near_props(at: Vector3, sight: float) -> void:
	var reach := ceilf(sight / 5.0) * 5.0      # eyes that are almost equally good can share
	var c := (at / PATCH).floor()
	var key := Vector4i(int(c.x), int(c.y), int(c.z), int(reach))
	var now := Engine.get_physics_frames()
	place = _places.get(key)
	if place == null or now - place.found_at > KEEP_FRAMES:
		if _places.size() >= MOST_PLACES:
			for k in _places.keys():
				if now - (_places[k] as Place).found_at > KEEP_FRAMES:
					_places.erase(k)
			if _places.size() >= MOST_PLACES:
				_places.clear()
		place = _find_place((c + Vector3.ONE * 0.5) * PATCH, reach)
		place.found_at = now
		_places[key] = place
	_near_at = place.at
	_near_reach = sight
	_near_faces = place.faces
	_near_water_meshes = place.water
	_near_props = place.props


func _find_place(at: Vector3, sight: float) -> Place:
	var out := Place.new()
	out.at = at
	if planet.terrain:
		for fd in planet.terrain._faces_near(at, sight + 9.0):
			out.faces.append(fd[0])
		var box := AABB(at, Vector3.ZERO).grow(sight + 9.0)
		for mesh: Mesh in planet.terrain.water_meshes():
			if mesh.get_aabb().intersects(box):
				out.water.append(mesh)
		# Rivers away from the camera have no fine tile: build their water here.
		for fi in out.faces:
			if planet.is_river_face(fi) and not planet.terrain._level.has(fi):
				var rm: Mesh = planet.terrain.sense_river(fi)
				if rm != null:
					out.water.append(rm)
	for e in planet.props_near(at, sight + 20.0):
		if not e.has("for_eyes"):   # kept with the prop: neighbouring patches need it too
			var mesh: Mesh = e.get("mesh", planet._meshes[e.type])   # (Blender plants: today's season)
			var xf: Transform3D = e.xf
			var r: float = _triangles(mesh)["r"] * xf.basis.get_scale().x
			e["for_eyes"] = [xf * (_triangles(mesh)["mid"] as Vector3), r, xf.affine_inverse(), xf, e.type, e.tint, null, mesh]
		out.props.append(e["for_eyes"])
	return out


func _cast_props(from: Vector3, dir: Vector3, sight: float, among: Array) -> Dictionary:
	var best := {}
	for p in among:
		var to: Vector3 = p[0] - from
		var along := to.dot(dir)
		if along < -p[1] or along > sight + p[1] or (to - dir * along).length() > p[1]:
			continue
		var pname: String = p[4]
		var mesh: Mesh = p[7] if p.size() > 7 else planet._meshes[pname]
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
