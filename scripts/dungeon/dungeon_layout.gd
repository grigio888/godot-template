extends RefCounted
## Plain-data dungeon layout. No nodes. Coordinates are metres on the XZ
## plane (Vector2.x = world X, Vector2.y = world Z); floor is world Y = 0.
## The footprint spans [0, footprint] on both axes.

var seed_value := 0
var type_id := ""
var attempt := 0
var params := {}
var roof_noise_seed := 0

## {id, cell, rect: Rect2, center, degree, pocket}
var rooms: Array[Dictionary] = []
## {a, b, from, to, portal_a, portal_b, width, loop}
var corridors: Array[Dictionary] = []
var entrance_id := 0
var objective_id := -1
## Room ids along the shortest walk, entrance first, objective last.
var main_route: Array[int] = []
var path_length_m := 0.0
## {anchor, room (-1 in a corridor), kind, archetype, size, members: Array[Vector2]}
var groups: Array[Dictionary] = []
## {pos, room}
var wave_spawns: Array[Dictionary] = []
## {pos, room, where: "route" | "pocket" | "side"}
var remains: Array[Dictionary] = []


func player_start() -> Vector2:
	return rooms[entrance_id]["center"]


## The entrance room is also the extraction room.
func extraction_rect() -> Rect2:
	return rooms[entrance_id]["rect"]


func objective_position() -> Vector2:
	return rooms[objective_id]["center"]


## Hard spawn rule for the wave director: never inside the entrance room.
func is_spawn_allowed(p_pos: Vector2) -> bool:
	return not extraction_rect().grow(0.01).has_point(p_pos)


func member_count() -> int:
	var total := 0
	for group in groups:
		total += (group["members"] as Array).size()
	return total


func to_dict() -> Dictionary:
	return {
		"seed": seed_value, "type": type_id, "attempt": attempt, "params": params,
		"roof_noise_seed": roof_noise_seed, "rooms": rooms, "corridors": corridors,
		"entrance": entrance_id, "objective": objective_id, "main_route": main_route,
		"path_length_m": path_length_m, "groups": groups,
		"wave_spawns": wave_spawns, "remains": remains,
	}


func serialize() -> String:
	return var_to_str(to_dict())
