class_name ClayForm
extends RefCounted
## Wet clay you can shape, and the bowls you shape from it.
##
## Press into a lump of wet clay with something narrow (a thumb, a stick's end,
## a pebble) hard enough and it dents. Keep pressing from the same side and the
## dent becomes a bowl that opens towards where you pressed from. Pressing
## with something broad (the ground, a board) does nothing: the pressure is
## too low. Nobody tells the agents any of this.
##
## A bowl holds water: dip it, opening up, and it fills; tip it and it spills.
## An unbaked bowl soaks up its own water, goes soft and slumps back into a lump
## in about a minute. One baked in a fire (see MaterialChanges) holds water.

const WALL_FRAC := 0.12     ## wall and base thickness / outer diameter
const HEIGHT_FRAC := 0.5    ## height / outer diameter
const WALLS := 8


static func wall(size: Vector3) -> float:
	return size.x * WALL_FRAC


static func bowl_clay_volume(size: Vector3) -> float:
	var r := size.x * 0.5
	return PI * r * r * size.y - inner_volume(size)


## Water it can hold standing upright (m^3).
static func inner_volume(size: Vector3) -> float:
	var t := wall(size)
	var ri := size.x * 0.5 - t
	return PI * ri * ri * maxf(0.0, size.y - t)


## Outer diameter of a bowl that uses up `clay_volume` of clay.
static func diameter_for(clay_volume: float) -> float:
	var unit := bowl_clay_volume(Vector3(1.0, HEIGHT_FRAC, 1.0))
	return pow(clay_volume / unit, 1.0 / 3.0)


## Collision: a base disc and a ring of wall slabs (convex pieces, cheap).
static func build_bowl(o: SandboxObject) -> void:
	for p in _pieces(o.size):
		var cs := CollisionShape3D.new()
		cs.shape = p[0]
		cs.transform = p[1]
		o.add_child(cs)


static func bowl_mesh(size: Vector3) -> Mesh:
	var st := SurfaceTool.new()
	for p in _pieces(size):
		var m: PrimitiveMesh
		if p[0] is CylinderShape3D:
			var c := CylinderMesh.new()
			c.top_radius = p[0].radius
			c.bottom_radius = p[0].radius
			c.height = p[0].height
			c.radial_segments = WALLS
			c.rings = 1
			m = c
		else:
			var b := BoxMesh.new()
			b.size = p[0].size
			m = b
		st.append_from(m, 0, p[1])
	return st.commit()


static func _pieces(size: Vector3) -> Array:
	var out: Array = []
	var r := size.x * 0.5
	var h := size.y
	var t := wall(size)
	var base := CylinderShape3D.new()
	base.radius = r
	base.height = t
	out.append([base, Transform3D(Basis(), Vector3(0, -h * 0.5 + t * 0.5, 0))])
	var wall_h := h - t
	var wall_len := 2.0 * r * tan(PI / WALLS) * 1.08
	for k in WALLS:
		var a := TAU * k / WALLS
		var b := BoxShape3D.new()
		b.size = Vector3(wall_len, wall_h, t)
		var dir := Vector3(sin(a), 0, cos(a))
		var basis := Basis(Vector3.UP, a)
		out.append([b, Transform3D(basis, dir * (r - t * 0.5) + Vector3(0, t * 0.5, 0))])
	return out


## Pressing something into it. `width` is how broad the pressing tip is (m).
static func press(o: SandboxObject, at_point: Vector3, direction: Vector3, force: float, width: float, dt: float) -> void:
	if o.shape_kind != SandboxObject.Shape.SPHERE or not o.mat.changes.has("shape"):
		return
	var c: Dictionary = o.mat.changes["shape"]
	var w := clampf(width, 0.01, o.size.x)
	var pressure := force / (PI * w * w * 0.25)
	var yield_p: float = float(c.get("yield_kpa", 15.0)) * 1000.0
	if pressure <= yield_p:
		return
	o.hollow += float(c.get("rate", 0.08)) * minf(pressure / yield_p - 1.0, 3.0) * dt
	# The opening faces the side the presses came from.
	var from := (at_point - o.global_position)
	if from.length() < 1e-4:
		from = -direction
	o.press_dir_local += o.global_transform.basis.inverse() * from.normalized()
	if o.hollow >= 1.0 and not o.has_meta("reshaping"):
		o.set_meta("reshaping", true)
		_make_bowl.call_deferred(o)


## Every physics step while awake: things pressed into a shapeable lump.
static func step(o: SandboxObject, state: PhysicsDirectBodyState3D, pairs: Dictionary, dt: float) -> void:
	if o.shape_kind == SandboxObject.Shape.SPHERE:
		_presses_from_contacts(o, state, pairs, dt)


## From the heat tick (runs while the bowl sleeps too): water in bowls.
static func tick(o: SandboxObject, dt: float) -> void:
	if o.shape_kind == SandboxObject.Shape.BOWL:
		_water(o, o.global_transform, dt)


static func _presses_from_contacts(o: SandboxObject, state: PhysicsDirectBodyState3D, pairs: Dictionary, dt: float) -> void:
	var origin := state.transform.origin
	for id in pairs:
		var e: Array = pairs[id]
		var other: Object = e[0]
		# Only narrow things dent it: a stick's end, a stone, a bone.
		if not other is SandboxObject:
			continue
		var so := other as SandboxObject
		if so.max_dimension() > o.size.x * 4.0 and so.min_dimension() > o.size.x * 0.5:
			continue   # something big and broad (a log, a boulder): it just squashes the lump around
		var width := so.min_dimension()
		if so.max_dimension() >= o.size.x * 1.5 and so.shape_kind == SandboxObject.Shape.BOX:
			continue   # flat face of a board or a slab
		var cp: Vector3 = e[3] / float(e[4])
		if (cp - origin).length() > o.max_dimension() * 2.0 + 0.5:
			cp = origin + cp
		var force := o._pair_force(id)
		press(o, cp, origin - cp, force, width, dt)


static func _make_bowl(o: SandboxObject) -> void:
	if not is_instance_valid(o):
		return
	o.remove_meta("reshaping")
	var clay_v := o.volume()
	var d := diameter_for(clay_v)
	var open_local := o.press_dir_local.normalized() if o.press_dir_local.length() > 1e-3 else Vector3.UP
	var open_global := (o.global_transform.basis * open_local).normalized()
	_reshape(o, SandboxObject.Shape.BOWL, Vector3(d, d * HEIGHT_FRAC, d), open_global)
	o.hollow = 0.0
	o.press_dir_local = Vector3.ZERO


## A soaked unbaked bowl slumps back into a lump.
static func _make_lump(o: SandboxObject) -> void:
	if not is_instance_valid(o):
		return
	o.remove_meta("reshaping")
	var v := o.volume()
	var d := pow(v * 6.0 / PI, 1.0 / 3.0)
	o.mass = maxf(0.001, o.mass - o.water_kg)
	o.water_kg = 0.0
	_show_water(o, 0.0)
	_reshape(o, SandboxObject.Shape.SPHERE, Vector3.ONE * d, o.global_transform.basis.y)


static func _reshape(o: SandboxObject, kind: SandboxObject.Shape, new_size: Vector3, up_global: Vector3) -> void:
	for c in o.get_children():
		if c is CollisionShape3D or c == o._mesh_instance:
			o.remove_child(c)
			c.queue_free()
	o.shape_kind = kind
	o.size = new_size
	o.name = "%s_%s" % [o.mat.name, SandboxObject.Shape.keys()[kind].to_lower()]
	o._build_collision_and_mesh()
	# Turn it so local +Y (the opening) points where the presses came from.
	var y := up_global.normalized()
	var x := y.cross(Vector3.FORWARD if absf(y.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT).normalized()
	var z := x.cross(y)
	o.global_transform = Transform3D(Basis(x, y, z), o.global_position)
	o.lift_clear.call_deferred(-SandboxPhysics.gravity_at(o.global_position).normalized())
	o.sleeping = false


static func _water(o: SandboxObject, xf: Transform3D, dt: float) -> void:
	var g := SandboxPhysics.gravity_at(xf.origin)
	var up := -g.normalized() if g.length() > 0.01 else Vector3.UP
	var open := xf.basis.y.normalized()
	var upright := open.dot(up)
	# Tipped over, less stays in; on its side nothing does.
	var full := inner_volume(o.size) * 1000.0
	var keeps := full * clampf((upright - 0.25) / 0.6, 0.0, 1.0)
	var water := o.water_kg
	var rim := xf.origin + open * o.size.y * 0.5
	if SandboxPhysics.wetness_at(rim) >= 0.9 and upright > 0.3:
		water = move_toward(water, keeps, 0.8 * dt)   # dipped: fills
	if water > keeps:
		water = move_toward(water, keeps, 1.5 * dt)   # spills over the rim
	if not is_equal_approx(water, o.water_kg):
		o.mass = maxf(0.001, o.mass + water - o.water_kg)
		o.water_kg = water
		o.sleeping = false
		_show_water(o, water / maxf(full, 1e-6))
	# Unbaked clay drinks its own water and goes soft.
	if o.water_kg > 0.0 and o.mat.absorbency > 0.05:
		var soak: float = SandboxPhysics.t("clay", "soak_rate", 0.02)
		o.wetness = minf(1.0, o.wetness + o.mat.absorbency * soak * dt)
	if o.mat.changes.has("shape"):
		var slump: float = float(o.mat.changes["shape"].get("slumps_above_wetness", 0.8))
		if o.wetness > slump and not o.has_meta("reshaping"):
			o.set_meta("reshaping", true)
			_make_lump.call_deferred(o)


## Pours water into a bowl (as much as fits upright). Returns how much went in.
static func pour(o: SandboxObject, kg: float) -> float:
	if o.shape_kind != SandboxObject.Shape.BOWL:
		return 0.0
	var room := maxf(0.0, inner_volume(o.size) * 1000.0 - o.water_kg)
	var add := minf(kg, room)
	o.water_kg += add
	o.mass += add
	_show_water(o, o.water_kg / maxf(inner_volume(o.size) * 1000.0, 1e-6))
	return add


static func _show_water(o: SandboxObject, frac: float) -> void:
	var w: MeshInstance3D = o.get_node_or_null("Water")
	if frac <= 0.01:
		if w:
			w.queue_free()
		return
	if w == null:
		w = MeshInstance3D.new()
		w.name = "Water"
		var m := CylinderMesh.new()
		m.radial_segments = WALLS
		m.rings = 1
		w.mesh = m
		var sm := StandardMaterial3D.new()
		sm.albedo_color = Color(0.2, 0.4, 0.6, 0.75)
		sm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		w.material_override = sm
		o.add_child(w)
	var t := wall(o.size)
	var depth := (o.size.y - t) * clampf(frac, 0.0, 1.0)
	var cm := w.mesh as CylinderMesh
	cm.top_radius = o.size.x * 0.5 - t
	cm.bottom_radius = cm.top_radius
	cm.height = maxf(depth, 0.002)
	w.position = Vector3(0, -o.size.y * 0.5 + t + depth * 0.5, 0)
