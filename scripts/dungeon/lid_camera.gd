extends "res://scripts/dungeon/level_camera.gd"
## The level camera under vaulted ceilings (grid_builder.gd): every surface the
## player sees there is its own collider on layer 1, so there is nothing extra to
## build. The unseen guards above the walls are left out.
##
## The camera also stops at a flat lid just under the spring line. The groin
## vault above it dips and rises with every bay, and a camera sliding along it
## jumps.

## The lid lies this far under the spring line: the probe plus a little.
const LID_DROP_M := 0.35

var _spring_m := 0.0


func setup(p_builder: Node3D) -> void:
	_spring_m = p_builder.wall_height_m
	_colliders = Node3D.new()
	_colliders.name = "CameraColliders"
	p_builder.add_child(_colliders)
	# The base class's exclude list.
	_wall_proxies.assign(p_builder.get_node("Walls").get_children()
			.filter(func(body: Node) -> bool: return body.has_meta("guard"))
			.map(func(body: CollisionObject3D) -> RID: return body.get_rid()))
	_wall_chunks = []
	_rock_cells = {}
	_last_position = Vector3.INF


## Cuts the sweep where it would pass the lid over the player's floor.
func _sweep(p_space: PhysicsDirectSpaceState3D, p_query: PhysicsShapeQueryParameters3D,
		p_from: Vector3, p_to: Vector3, p_radius: float) -> Vector3:
	var lid := _player.global_position.y + _spring_m - LID_DROP_M
	var to := p_to
	if p_to.y > lid and p_from.y < lid:
		to = p_from.lerp(p_to, (lid - p_from.y) / (p_to.y - p_from.y))
	return super(p_space, p_query, p_from, to, p_radius)
