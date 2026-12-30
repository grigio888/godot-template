extends Node3D
## Print-only archetype stub for the debug arena.
##
## No movement, no perception, no state machine — it exists to verify spawn
## markers, colours and the sense hint of each archetype.
## The debug arena or the level builds the mesh + colour and assigns this script.
##
## DELIBERATE omission: stubs have NO CollisionShape3D. They are visual markers
## only; a collider would put physical bodies inside trigger areas and emit
## stimulus events that muddy the signal the arena is meant to observe. The real
## demo/components/Enemy.tscn owns the navigation capsule.

@export var archetype: String = "unknown"
@export var sense_hint: String = "none"


func _ready() -> void:
	print("[stub] spawned: %s | senses: %s | position: %s" % [archetype, sense_hint, global_position])


func despawn_log() -> void:
	print("[stub] despawned: %s" % archetype)
