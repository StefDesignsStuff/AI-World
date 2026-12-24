class_name SandboxMaterial
extends RefCounted
## Physical properties of a material. Values come from physics_tuning.json.
## Agents never see these names; they only feel the results (weight, heat, breaking).

var name: String = ""
var color: Color = Color.GRAY
var density: float = 1000.0          ## kg per cubic metre
var hardness: float = 1.0            ## 0..10, harder scratches softer
var friction: float = 0.5            ## Coulomb friction coefficient
var flexibility: float = 0.0         ## 0 = rigid, 1 = floppy rope
var max_bend_deg: float = 0.0        ## (old) bend angle per joint before a flexible piece snaps; unused
var max_strain: float = 0.0          ## how far the outside of a bent piece may stretch before it snaps (0.02 = 2 %)
var tensile_strength: float = 0.0    ## N of pull before a rope / stick tears
var toughness: float = 1.0           ## impulse (N*s) a piece can take before getting damaged
var brittleness: float = 0.0         ## 0..1, how sharp the edges are when it breaks
var flammability: float = 0.0        ## 0 = never burns, 1 = burns very easily
var ignition_temp: float = 99999.0   ## C
var burn_temp: float = 0.0           ## C flame temperature
var burn_rate: float = 0.0           ## fraction of mass burnt per second
var specific_heat: float = 1000.0    ## J / (kg K)
var absorbency: float = 0.0          ## 0..1, how quickly it soaks water
var stickiness: float = 0.0          ## 0..1, sticks to things pressed against it
var food_kcal_per_kg: float = 0.0    ## 0 = not food. Bodies digest this much energy per kg eaten
var germs: float = 0.0               ## 0..1, chance-ish of a sick stomach when eaten raw. Cooking kills them
var drying_speed: float = 1.0        ## how fast its water dries out compared to wood (meat holds water)
## How heat and water turn it into something else (clay -> wet clay, raw ->
## cooked -> charcoal). See MaterialChanges and the "changes" entries in the json.
var changes: Dictionary = {}


static func from_dict(mat_name: String, d: Dictionary) -> SandboxMaterial:
	var m := SandboxMaterial.new()
	m.name = mat_name
	var c: Array = d.get("color", [0.5, 0.5, 0.5])
	m.color = Color(c[0], c[1], c[2])
	m.density = d.get("density", m.density)
	m.hardness = d.get("hardness", m.hardness)
	m.friction = d.get("friction", m.friction)
	m.flexibility = d.get("flexibility", m.flexibility)
	m.max_bend_deg = d.get("max_bend_deg", m.max_bend_deg)
	m.max_strain = d.get("max_strain", m.max_strain)
	m.tensile_strength = d.get("tensile_strength", m.tensile_strength)
	m.toughness = d.get("toughness", m.toughness)
	m.brittleness = d.get("brittleness", m.brittleness)
	m.flammability = d.get("flammability", m.flammability)
	m.ignition_temp = d.get("ignition_temp", m.ignition_temp)
	m.burn_temp = d.get("burn_temp", m.burn_temp)
	m.burn_rate = d.get("burn_rate", m.burn_rate)
	m.specific_heat = d.get("specific_heat", m.specific_heat)
	m.absorbency = d.get("absorbency", m.absorbency)
	m.stickiness = d.get("stickiness", m.stickiness)
	m.food_kcal_per_kg = d.get("food_kcal_per_kg", m.food_kcal_per_kg)
	m.germs = d.get("germs", m.germs)
	m.drying_speed = d.get("drying_speed", m.drying_speed)
	m.changes = d.get("changes", {})
	return m


func can_burn() -> bool:
	return flammability > 0.0 and burn_rate > 0.0
