extends "res://scripts/dungeon/dungeon_layout.gd"
## Plain-data layout of a multi-level dungeon. Coordinates are metres; Vector2 is
## (world X, world Z) and heights are world Y. Level n has its flat floor at
## n * level_height_m.
##
## rooms:     {id, level, cell, center: Vector2, floor_y, outline:
##            PackedVector2Array (counter-clockwise in XZ), radius (farthest
##            outline point), size (radius of the circle with the same
##            area), rect, degree, pocket}
## corridors: {a, b, path: PackedVector3Array (room centre to room centre, about
##            1 m steps), width, ramp, loop, slope_deg, length (taut walking
##            metres, door to door), door_a: Vector3, door_b: Vector3}
## ledges:    {upper, lower (room ids), hole: PackedVector2Array} - an opening in
##            the upper floor over the lower room; the player may drop through.
## groups, wave_spawns and remains also carry "level".

var level_count := 1
var level_height_m := 8.0
var ledges: Array[Dictionary] = []
## {pos: Vector2, level, radius}: solid things standing on a floor (the grid
## layout's pillars). Nothing spawns inside one.
var obstacles: Array[Dictionary] = []


## Set from the built navmesh: the objective is the room with the longest walk,
## path_length_m that walk. main_route follows the layout graph.
func set_objective(p_id: int, p_length: float) -> void:
	path_length_m = p_length
	if p_id == objective_id:
		return
	objective_id = p_id
	var walk: Dictionary = load("res://scripts/dungeon/level_generator.gd").walk_distances(self)
	main_route.assign(walk["routes"][p_id])
	for room in rooms:
		room["pocket"] = room["degree"] == 1 and room["id"] != entrance_id and room["id"] != objective_id


func room_position(p_id: int) -> Vector3:
	var room := rooms[p_id]
	var at: Vector2 = room["center"]
	return Vector3(at.x, room["floor_y"], at.y)


## Never inside the entrance room (on its own level).
func is_spawn_allowed_on(p_pos: Vector2, p_level: int) -> bool:
	var entrance := rooms[entrance_id]
	return p_level != entrance["level"] or not Geometry2D.is_point_in_polygon(p_pos, entrance["outline"])


func to_dict() -> Dictionary:
	var data := super()
	data["level_count"] = level_count
	data["level_height_m"] = level_height_m
	data["ledges"] = ledges
	data["obstacles"] = obstacles
	return data
