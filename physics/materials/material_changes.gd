class_name MaterialChanges
extends RefCounted
## Things that turn into other things with water and heat. Nothing is labelled
## for the agents: they only notice that a lump got soft in the river, hard by
## the fire, or that meat held over the flames tastes better and makes them
## sick less often (and that left too long it turns to black crumbs).
##
## Each material's "changes" entry in physics_tuning.json can have:
##   "when_wet":  {"to": "clay_wet", "above": 0.25}   soaks soft
##   "when_dry":  {"to": "clay",     "below": 0.12}   dries hard
##   "bake":      {"to": "clay_fired", "above": 400, "per": 100, "dose": 60}
##                 seconds x (temperature - above) / per it must collect
##   "cook":      {"above": 55, "per": 45, "dose": 30, "kcal_bonus": 0.3}
##                 same dose idea; done = germs gone, more energy
##   "char":      {"to": "charcoal", "above": 150, "per": 50, "dose": 25}
##                 cooked too long once the water is gone


static func tick(o: SandboxObject, dt: float) -> void:
	var ch: Dictionary = o.mat.changes
	if ch.is_empty():
		return
	var t := o.temperature
	if ch.has("cook"):
		var c: Dictionary = ch["cook"]
		o.cook_dose += _dose(t, c, dt)
	if ch.has("char"):
		var c: Dictionary = ch["char"]
		o.char_dose += _dose(t, c, dt)
		if o.char_dose >= float(c.get("dose", 25.0)):
			o.change_material(String(c["to"]))
			return
	if ch.has("bake") and o.wetness < 0.05:
		var c: Dictionary = ch["bake"]
		o.bake_dose += _dose(t, c, dt)
		if o.bake_dose >= float(c.get("dose", 60.0)):
			o.change_material(String(c["to"]))
			return
	if ch.has("when_wet"):
		var c: Dictionary = ch["when_wet"]
		if o.wetness > float(c.get("above", 0.25)):
			o.change_material(String(c["to"]))
			return
	if ch.has("when_dry"):
		var c: Dictionary = ch["when_dry"]
		if o.wetness < float(c.get("below", 0.12)):
			o.change_material(String(c["to"]))
			return


static func _dose(t: float, c: Dictionary, dt: float) -> float:
	var above: float = c.get("above", 100.0)
	if t <= above:
		return 0.0
	return dt * (t - above) / maxf(float(c.get("per", 50.0)), 1.0)


## 0 = raw, 1 = cooked through.
static func cooked(o: SandboxObject) -> float:
	var ch: Dictionary = o.mat.changes
	if not ch.has("cook"):
		return 0.0
	return clampf(o.cook_dose / float(ch["cook"].get("dose", 30.0)), 0.0, 1.0)


## Energy a body gets from eating 1 kg of it now.
static func kcal_per_kg(o: SandboxObject) -> float:
	var ch: Dictionary = o.mat.changes
	var bonus: float = ch["cook"].get("kcal_bonus", 0.0) if ch.has("cook") else 0.0
	return o.mat.food_kcal_per_kg * (1.0 + bonus * cooked(o))


## Germs left in it now (0..1).
static func germs(o: SandboxObject) -> float:
	return o.mat.germs * (1.0 - cooked(o))
