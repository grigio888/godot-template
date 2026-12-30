extends Area3D
## Greybox stimulus trigger (the demo's area-trigger pattern).
##
## Self-connects body_entered/body_exited in _ready and re-emits them as a
## single `stimulus` signal carrying the event type, the phase ("entered" or
## "exited") and the body, so the debug arena can log every event in one
## place. Set `event_type` per instance (e.g. "entrance", "lantern"). The
## debug arena maps these raw payload values to a unified stimulus taxonomy at
## display time ("entrance" -> "trigger:entrance", "lantern" ->
## "light:lantern"; see debug_arena.gd::_taxonomy_label).
##
## This trigger deliberately re-emits EVERY entering/exiting body (stubs, spy
## bodies and the enemy all fire) so the arena can log and exercise the full
## wiring, not just player interactions. Production scenes should filter for
## the player, as the demo's trigger does.

signal stimulus(event_type: String, phase: String, body: Node3D)

@export var event_type: String = "generic"


func _ready() -> void:
	body_entered.connect(_on_body_entered)
	body_exited.connect(_on_body_exited)


func _on_body_entered(body: Node3D) -> void:
	stimulus.emit(event_type, "entered", body)


func _on_body_exited(body: Node3D) -> void:
	stimulus.emit(event_type, "exited", body)
