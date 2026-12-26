class_name BodyControls
extends RefCounted
## Everything a body can be told to do in one physics tick.
##
## The keyboard player, a possessing human and (later) a brain all fill in this
## same object, so possession is just "the keyboard writes here instead of the
## brain". Nothing in here is a shortcut: there is no "light fire" or "tie knot".
## Triggers (jump, grab, drop, throw, hit, attach, eat) are used once and cleared
## by the body. Everything else is held until changed.

## Rest pose of the hands, in eye space (x right, y up, -z forward), metres.
const REST := [Vector3(-0.2, -0.42, -0.42), Vector3(0.2, -0.42, -0.42)]

var move := Vector2.ZERO        ## x = strafe right, y = forward, each -1..1
var run := false
var crouch := false             ## kneel down (reach the ground)
var lie_down := false           ## lying still to sleep: the body may pause (AgentBody.resting)
var turn := 0.0                 ## radians to turn right this tick (used up)
var look := 0.0                 ## radians to tilt the eyes up this tick (used up)
var jump := false               ## trigger
var swim_up := false            ## held: kick upwards in water

## Where each hand should be, in eye space. [0] = left, [1] = right.
## The body moves the hands there at a limited speed and never past arm length.
var hand_target: Array = [REST[0], REST[1]]
## false (brains): hand_target is in eye space, so the hands go where the eyes go.
## true (human player): hand_target is measured from the hips (AgentBody.hip_transform),
## so looking up and down leaves the hands alone, and `wrist` turns each hand.
var hands_from_hips := false
var wrist: Array = [Basis(), Basis()]

var grab := [false, false]      ## trigger: close the hand on whatever it touches
var drop := [false, false]      ## trigger: open the hand
var throw := [0.0, 0.0]         ## trigger: throw what the hand holds, effort 0..1
var throw_dir := Vector3.ZERO   ## world direction; zero = where the eyes look
var press := [0.0, 0.0]         ## held: press the held thing down, effort 0..1
var push := [0.0, 0.0]          ## held: push whatever the hand touches, forward, effort 0..1
var hit := [0.0, 0.0]           ## trigger: punch (empty hand) or swing (holding), effort 0..1
var attach := false             ## trigger: press held things together (sticky stuff holds)
var eat := [false, false]       ## trigger: bring the held thing to the mouth and bite


## Is it told to do anything a lying body couldn't do with its eyes shut?
func wants_to_move() -> bool:
	if move != Vector2.ZERO or jump or swim_up or attach or turn != 0.0 or look != 0.0:
		return true
	for i in 2:
		if grab[i] or drop[i] or eat[i] or throw[i] > 0.0 or hit[i] > 0.0 or press[i] > 0.0 or push[i] > 0.0:
			return true
	return false


func clear_triggers() -> void:
	jump = false
	attach = false
	turn = 0.0
	look = 0.0
	for i in 2:
		grab[i] = false
		drop[i] = false
		throw[i] = 0.0
		hit[i] = 0.0
		eat[i] = false


## Stop everything (body left alone, e.g. when nobody controls it).
func reset() -> void:
	clear_triggers()
	move = Vector2.ZERO
	run = false
	lie_down = false
	swim_up = false
	throw_dir = Vector3.ZERO
	for i in 2:
		press[i] = 0.0
		push[i] = 0.0
