extends RefCounted
## The room graph shared by every dungeon type: a spanning tree grown from the
## entrance (a long main walk, then branches), then loops, with the rules on
## walk length, level use, crossings and dead ends. Where rooms go and what a
## corridor looks like is the dungeon type's business, passed in as p_ops:
##
##   start(rng) -> Dictionary            the entrance room (not yet appended)
##   store_start()                       called once it is rooms[0]
##   grow(from, rng, max_added, max_dist) -> bool
##                                       appends one room and its corridor
##   loop_candidates() -> Array[Vector2i] room pairs that might take a loop
##   loop_corridor(a, b, rng) -> Dictionary   {} if none fits
##   keep_corridor(corridor)             a loop was accepted
##   walk() -> Dictionary                {"room_dist", "routes"}
##   crossings() -> int                  floors passing over one another
##   place_ledges(rng)

const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")
## The walk must land this close to the target (the rule is path_tolerance, 10%;
## the margin absorbs the spread of the navmesh path around the estimate).
const AIM_TOLERANCE := 0.06


## "" on success, otherwise the reason the attempt is thrown away.
static func build(p_layout: RefCounted, p_type: Resource, p_rng: RandomNumberGenerator, p_ops: Dictionary) -> String:
	var room_total: int = p_layout.params["rooms"]
	var levels: int = p_layout.level_count
	var target: float = p_layout.params["path_target_m"]
	var lo := target * (1.0 - AIM_TOLERANCE)
	var hi := target * (1.0 + AIM_TOLERANCE)

	var first: Dictionary = p_ops["start"].call(p_rng)
	p_layout.rooms.append(first)
	p_layout.entrance_id = 0
	p_ops["store_start"].call()

	# Main walk: extend the far end until the walk is long enough.
	var end := 0
	var end_dist := 0.0
	while end_dist < lo:
		if p_layout.rooms.size() >= room_total - 1:
			return "walk_too_short"
		if not p_ops["grow"].call(end, p_rng, hi - end_dist, INF):
			return "walk_blocked"
		end = p_layout.rooms.size() - 1
		end_dist = p_ops["walk"].call()["room_dist"][end]
		if end_dist > hi:
			return "walk_overshot"

	# Branches: never longer than the main walk. Empty levels are filled first.
	var tries := 0
	var dist: Array = p_ops["walk"].call()["room_dist"]
	while p_layout.rooms.size() < room_total:
		tries += 1
		if tries > room_total * 8:
			return "no_branch_space"
		if dist.size() != p_layout.rooms.size():
			dist = p_ops["walk"].call()["room_dist"]
		var from := p_rng.randi_range(0, p_layout.rooms.size() - 1)
		if from == end:
			continue
		p_ops["grow"].call(from, p_rng, end_dist - dist[from] - 1.0, end_dist - 1.0)

	# Loops: only kept while the farthest room stays inside tolerance.
	var candidates: Array = p_ops["loop_candidates"].call()
	RngStreams.shuffle(candidates, p_rng)
	var wanted := maxi(1, roundi(room_total * p_type.loop_ratio))
	var added := 0
	for edge: Vector2i in candidates:
		if added >= wanted:
			break
		var corridor: Dictionary = p_ops["loop_corridor"].call(edge.x, edge.y, p_rng)
		if corridor.is_empty():
			continue
		p_layout.corridors.append(corridor)
		var shortest: float = p_ops["walk"].call()["room_dist"].max()
		if shortest < lo:
			p_layout.corridors.pop_back()
			continue
		p_ops["keep_corridor"].call(corridor)
		added += 1
	if added == 0:
		return "no_loop"

	for corridor: Dictionary in p_layout.corridors:
		p_layout.rooms[corridor["a"]]["degree"] += 1
		p_layout.rooms[corridor["b"]]["degree"] += 1

	var walk: Dictionary = p_ops["walk"].call()
	dist = walk["room_dist"]
	var farthest: float = dist.max()
	if farthest < lo or farthest > hi:
		return "path_length"
	p_layout.objective_id = dist.find(farthest)
	p_layout.path_length_m = farthest
	p_layout.main_route.assign(walk["routes"][p_layout.objective_id])

	var per_level := PackedInt32Array()
	per_level.resize(levels)
	for room: Dictionary in p_layout.rooms:
		per_level[room["level"]] += 1
	for count in per_level:
		if count < 2:
			return "level_unused"
	if levels > 1 and p_ops["crossings"].call() == 0:
		return "no_crossing"

	var pockets := 0
	for room: Dictionary in p_layout.rooms:
		room["pocket"] = room["degree"] == 1 and room["id"] != p_layout.entrance_id and room["id"] != p_layout.objective_id
		pockets += int(room["pocket"])
	if pockets == 0:
		return "no_side_pocket"
	p_layout.roof_noise_seed = p_rng.randi() & 0x7fffffff
	p_ops["place_ledges"].call(p_rng)
	return ""


## Level changes to try from a room, as a weighted shuffle: flat moves are
## commoner and emptier levels pull. p_count options for each of -1, 0, +1.
static func level_steps(p_layout: RefCounted, p_from: int, p_count: int, p_rng: RandomNumberGenerator) -> Array[int]:
	var levels: int = p_layout.level_count
	var per_level := PackedInt32Array()
	per_level.resize(levels)
	for room: Dictionary in p_layout.rooms:
		per_level[room["level"]] += 1
	var options: Array = []
	for step: int in [0, 1, -1]:
		var level: int = p_layout.rooms[p_from]["level"] + step
		if level < 0 or level >= levels:
			continue
		var weight := (1.0 if step == 0 else 0.3) / (1.0 + per_level[level])
		for n in p_count:
			options.append([pow(p_rng.randf(), 1.0 / weight), step])
	options.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var steps: Array[int] = []
	for option: Array in options:
		steps.append(option[1])
	return steps


## Removes the navmesh polygons nobody can reach: everything but the largest
## connected piece. The bake can leave small islands inside thin stone.
static func drop_unreachable(p_mesh: NavigationMesh) -> void:
	var vertices := p_mesh.get_vertices()
	var parent := PackedInt32Array()
	parent.resize(vertices.size())
	for i in vertices.size():
		parent[i] = i
	var polygons: Array[PackedInt32Array] = []
	for p in p_mesh.get_polygon_count():
		var polygon := p_mesh.get_polygon(p)
		polygons.append(polygon)
		for i in range(1, polygon.size()):
			parent[_piece(parent, polygon[i])] = _piece(parent, polygon[0])
	var area := {}
	var largest := -1
	for polygon in polygons:
		var piece := _piece(parent, polygon[0])
		for i in range(2, polygon.size()):
			area[piece] = area.get(piece, 0.0) + (vertices[polygon[i - 1]] - vertices[polygon[0]]) \
					.cross(vertices[polygon[i]] - vertices[polygon[0]]).length() * 0.5
		if largest < 0 or area.get(piece, 0.0) > area.get(largest, 0.0):
			largest = piece
	if area.size() < 2:
		return
	var remap := {}
	var kept_vertices := PackedVector3Array()
	var kept: Array[PackedInt32Array] = []
	for polygon in polygons:
		if _piece(parent, polygon[0]) != largest:
			continue
		for i in polygon.size():
			if not remap.has(polygon[i]):
				remap[polygon[i]] = kept_vertices.size()
				kept_vertices.append(vertices[polygon[i]])
			polygon[i] = remap[polygon[i]]
		kept.append(polygon)
	p_mesh.clear_polygons()
	p_mesh.set_vertices(kept_vertices)
	for polygon in kept:
		p_mesh.add_polygon(polygon)


static func _piece(p_parent: PackedInt32Array, p_at: int) -> int:
	while p_parent[p_at] != p_at:
		p_at = p_parent[p_at]
	return p_at
