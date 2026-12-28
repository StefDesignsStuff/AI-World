class_name ObjectFactory
extends RefCounted
## Ready-made items for the "spawn items" god power and for world generation.
## These are just sizes + materials. Nothing here is a tool: tools only exist
## when agents physically put pieces together.

const KINDS := [
	"stick", "green_stick", "log", "stone", "flint", "grass_bundle",
	"leaf", "resin", "mud", "bone", "vine", "sapling", "board", "berry", "berry_bunch",
	"branch", "clay", "meat", "dung",
]


## Returns an un-parented node. FlexBodies are built in world space at `at`.
static func make(kind: String, at: Vector3 = Vector3.ZERO, up: Vector3 = Vector3.UP) -> Node3D:
	match kind:
		"stick":
			return SandboxObject.create("wood_dry", SandboxObject.Shape.CYLINDER, Vector3(0.035, 0.7, 0.035))
		"green_stick":
			return SandboxObject.create("wood_green", SandboxObject.Shape.CYLINDER, Vector3(0.03, 0.8, 0.03))
		"log":
			return SandboxObject.create("wood_dry", SandboxObject.Shape.CYLINDER, Vector3(0.22, 1.2, 0.22))
		"stone":
			return SandboxObject.create("stone", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.12)
		"flint":
			return SandboxObject.create("flint", SandboxObject.Shape.BOX, Vector3(0.12, 0.05, 0.08))
		"grass_bundle":
			return SandboxObject.create("dry_grass", SandboxObject.Shape.BOX, Vector3(0.18, 0.06, 0.12))
		"leaf":
			# Real leaves are ~0.3 mm thick. This one is 8 mm so the engine can't
			# push its middle through the one-sided terrain (it lets things sink
			# up to penetration_slop = 3 mm), and its material is light so it
			# still weighs a real leaf's ~4 g.
			return SandboxObject.create("leaf", SandboxObject.Shape.BOX, Vector3(0.12, 0.008, 0.07))
		"resin":
			return SandboxObject.create("resin", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.04)
		"clay":
			# A fist-sized lump of wet clay, as dug from a riverbank.
			var c := SandboxObject.create("clay_wet", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.12)
			c.wetness = 0.6
			return c
		"meat":
			var m := SandboxObject.create("meat", SandboxObject.Shape.BOX, Vector3(0.14, 0.04, 0.09))
			m.wetness = 0.7   # its own water
			return m
		"mud":
			return SandboxObject.create("mud", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.1)
		"dung":
			return SandboxObject.create("dung", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.07)
		"bone":
			return SandboxObject.create("bone", SandboxObject.Shape.CYLINDER, Vector3(0.03, 0.35, 0.03))
		"board":
			# Flat dry board, the bottom half of a fire plough.
			return SandboxObject.create("wood_dry", SandboxObject.Shape.BOX, Vector3(0.6, 0.04, 0.15))
		"berry":
			return SandboxObject.create("berry", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.025)
		"berry_bunch":
			# Like a bunch of grapes: ~0.4 kg, ~200 kcal, eaten in bites.
			var bunch := SandboxObject.create("berry", SandboxObject.Shape.SPHERE, Vector3.ONE * 0.09)
			bunch.set_look(PlanetProps.berry_bunch())
			return bunch
		"vine":
			var side := up.cross(Vector3.FORWARD if absf(up.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT).normalized()
			return FlexBody.create("vine", at - side * 0.9, at + side * 0.9, 0.012, 50)
		"branch":
			# A broken-off leafy twig lying around: thin green wood with leaves.
			var side2 := up.cross(Vector3.FORWARD if absf(up.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT).normalized()
			var br := FlexBody.create("wood_green", at - side2 * 0.45, at + side2 * 0.45, 0.015, 9, 0.85)
			FlexLeaves.grow(br, 8)
			return br
		"sapling":
			# Rooted green wood: bends a lot, springs back, snaps if bent too far.
			var fb := FlexBody.create("wood_green", at, at + up * 1.6, 0.03, 16, 0.85)
			fb.pin(0)
			fb.pin(1)
			fb.set_rest_shape(SandboxPhysics.t("plants", "sapling_root_pull", 0.25), SandboxPhysics.t("plants", "sapling_tip_pull", 0.01))
			return fb
	push_warning("ObjectFactory: unknown kind '%s'" % kind)
	return null
