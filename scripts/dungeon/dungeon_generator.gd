extends RefCounted
## Deterministic seeded room-graph generator (plain data only).
##
## Streams: "layout" (graph, room geometry, objective tie-break, roof noise),
## "waves" (groups and spawn points), "loot" (loot remains). A failed
## attempt retries with sub-seeds derived from (seed, stream#attempt).
## Nothing here depends on a particular dungeon type.

const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")
const Layout := preload("res://scripts/dungeon/dungeon_layout.gd")
const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
const MEMBER_SPACING_M := 1.0
## Clearance between a spawned position and the nearest wall.
const WALL_MARGIN_M := 1.5


## Returns {"layout": Layout or null, "error": String}.
static func generate(p_seed: int, p_type: Resource, p_difficulty: float) -> Dictionary:
	var config: Resource = load("res://resources/movement_config.tres")
	var params: Dictionary = p_type.params(p_difficulty, config.walk_speed_mps)
	var reasons := {}
	for attempt in p_type.max_attempts:
		var layout := Layout.new()
		layout.seed_value = p_seed
		layout.type_id = p_type.id
		layout.attempt = attempt
		layout.params = params
		var suffix := "" if attempt == 0 else "#%d" % attempt
		var reason := _build_graph(layout, p_type, RngStreams.make(p_seed, "layout" + suffix))
		if reason.is_empty():
			reason = _place_population(layout, p_type, RngStreams.make(p_seed, "waves" + suffix))
		if reason.is_empty():
			_place_remains(layout, p_type, RngStreams.make(p_seed, "loot" + suffix))
			return {"layout": layout, "error": ""}
		reasons[reason] = reasons.get(reason, 0) + 1
	return {"layout": null, "error": "dungeon generation failed: seed=%d difficulty=%.3f type=%s after %d attempts %s"
			% [p_seed, params["difficulty"], p_type.id, p_type.max_attempts, reasons]}


# --- graph -----------------------------------------------------------------

static func _build_graph(p_layout: Layout, p_type: Resource, p_rng: RandomNumberGenerator) -> String:
	var grid: int = p_layout.params["grid"]
	var room_total: int = p_layout.params["rooms"]
	var target: float = p_layout.params["path_target_m"]
	var lo: float = target * (1.0 - p_type.path_tolerance)
	var hi: float = target * (1.0 + p_type.path_tolerance)
	var geometry := _cell_geometry(p_layout.params["footprint_m"], grid, p_type, p_rng)

	var border: Array[Vector2i] = []
	for y in grid:
		for x in grid:
			if x == 0 or y == 0 or x == grid - 1 or y == grid - 1:
				border.append(Vector2i(x, y))
	var start: Vector2i = border[p_rng.randi_range(0, border.size() - 1)]

	# Hop count of the main path: a straight hop is one cell; turns cut corners.
	var min_hops := maxi(1, ceili(lo / p_type.cell_size_m))
	var max_hops := mini(room_total - 2, floori(hi / (p_type.cell_size_m * 0.75)))
	if max_hops < min_hops:
		return "no_feasible_hop_count"
	var hops := p_rng.randi_range(min_hops, max_hops)

	var cells: Array[Vector2i] = [start]
	var budget := [2000]
	if not _walk(cells, hops, grid, p_rng, budget):
		return "walk_failed"
	var edges: Array[Vector2i] = []
	var depth := {}
	var index := {}
	for i in cells.size():
		index[cells[i]] = i
		depth[i] = i
		if i > 0:
			edges.append(Vector2i(i - 1, i))

	# Branches: grow the tree, never deeper than the main path's end.
	while cells.size() < room_total:
		var options: Array = []
		for i in cells.size():
			if depth[i] + 1 >= hops:
				continue
			for dir in DIRS:
				var next: Vector2i = cells[i] + dir
				if next.x >= 0 and next.y >= 0 and next.x < grid and next.y < grid and not index.has(next):
					options.append([i, next])
		if options.is_empty():
			return "no_branch_space"
		var pick: Array = options[p_rng.randi_range(0, options.size() - 1)]
		var id := cells.size()
		index[pick[1]] = id
		cells.append(pick[1])
		depth[id] = depth[pick[0]] + 1
		edges.append(Vector2i(pick[0], id))

	p_layout.rooms.clear()
	for i in cells.size():
		var rect: Rect2 = geometry[cells[i]]
		p_layout.rooms.append({"id": i, "cell": cells[i], "rect": rect, "center": rect.get_center(), "degree": 0, "pocket": false})
	p_layout.entrance_id = 0
	for edge in edges:
		p_layout.corridors.append(_corridor(p_layout.rooms, edge.x, edge.y, p_type.corridor_width_m, false))

	# Loops: only kept while the farthest room stays inside tolerance.
	var candidates: Array = []
	for i in cells.size():
		for dir in [Vector2i(1, 0), Vector2i(0, 1)]:
			var j: int = index.get(cells[i] + dir, -1)
			if j >= 0 and not edges.has(Vector2i(i, j)) and not edges.has(Vector2i(j, i)):
				candidates.append(Vector2i(i, j))
	RngStreams.shuffle(candidates, p_rng)
	var wanted := maxi(1, roundi(room_total * p_type.loop_ratio))
	var added := 0
	for edge: Vector2i in candidates:
		if added >= wanted:
			break
		p_layout.corridors.append(_corridor(p_layout.rooms, edge.x, edge.y, p_type.corridor_width_m, true))
		var farthest: float = walk_distances(p_layout)["room_dist"].max()
		if farthest < lo or farthest > hi:
			p_layout.corridors.pop_back()
		else:
			added += 1
	if added == 0:
		return "no_loop"

	for corridor in p_layout.corridors:
		p_layout.rooms[corridor["a"]]["degree"] += 1
		p_layout.rooms[corridor["b"]]["degree"] += 1

	var walk := walk_distances(p_layout)
	var dist: Array = walk["room_dist"]
	var farthest: float = dist.max()
	if farthest < lo or farthest > hi:
		return "path_length"
	var ties: Array[int] = []
	for i in dist.size():
		if farthest - dist[i] < 0.001:
			ties.append(i)
	p_layout.objective_id = ties[p_rng.randi_range(0, ties.size() - 1)]
	p_layout.path_length_m = farthest
	p_layout.main_route.assign(walk["routes"][p_layout.objective_id])

	var pockets := 0
	for room in p_layout.rooms:
		room["pocket"] = room["degree"] == 1 and room["id"] != p_layout.entrance_id and room["id"] != p_layout.objective_id
		pockets += int(room["pocket"])
	if pockets == 0:
		return "no_side_pocket"
	p_layout.roof_noise_seed = p_rng.randi() & 0x7fffffff
	return ""


## Randomised self-avoiding walk with backtracking, bounded by r_budget[0].
static func _walk(r_cells: Array[Vector2i], p_hops: int, p_grid: int, p_rng: RandomNumberGenerator, r_budget: Array) -> bool:
	if r_cells.size() == p_hops + 1:
		return true
	var dirs := DIRS.duplicate()
	RngStreams.shuffle(dirs, p_rng)
	for dir: Vector2i in dirs:
		var next: Vector2i = r_cells[-1] + dir
		if next.x < 0 or next.y < 0 or next.x >= p_grid or next.y >= p_grid or r_cells.has(next):
			continue
		r_budget[0] -= 1
		if r_budget[0] < 0:
			return false
		r_cells.append(next)
		if _walk(r_cells, p_hops, p_grid, p_rng, r_budget):
			return true
		r_cells.pop_back()
	return false


## A room rectangle for every grid cell (integer metre edges).
static func _cell_geometry(p_footprint: float, p_grid: int, p_type: Resource, p_rng: RandomNumberGenerator) -> Dictionary:
	var margin: float = (p_footprint - p_grid * p_type.cell_size_m) * 0.5
	var result := {}
	for y in p_grid:
		for x in p_grid:
			var size := Vector2(
					p_rng.randi_range(p_type.room_size_min_m, p_type.room_size_max_m),
					p_rng.randi_range(p_type.room_size_min_m, p_type.room_size_max_m))
			var jitter := Vector2(
					p_rng.randi_range(-p_type.room_jitter_m, p_type.room_jitter_m),
					p_rng.randi_range(-p_type.room_jitter_m, p_type.room_jitter_m))
			var center: Vector2 = Vector2(x + 0.5, y + 0.5) * p_type.cell_size_m + Vector2(margin, margin) + jitter
			result[Vector2i(x, y)] = Rect2((center - size * 0.5).round(), size)
	return result


## Straight axis-aligned corridor on an integer line shared by both rooms.
static func _corridor(p_rooms: Array[Dictionary], p_a: int, p_b: int, p_width: float, p_loop: bool) -> Dictionary:
	var a: Dictionary = p_rooms[p_a]
	var b: Dictionary = p_rooms[p_b]
	var ca: Vector2 = a["center"]
	var cb: Vector2 = b["center"]
	var ra: Rect2 = a["rect"]
	var rb: Rect2 = b["rect"]
	var from: Vector2
	var to: Vector2
	var portal_a: Vector2
	var portal_b: Vector2
	if (a["cell"] as Vector2i).y == (b["cell"] as Vector2i).y:
		var line := roundf((ca.y + cb.y) * 0.5)
		from = Vector2(ca.x, line)
		to = Vector2(cb.x, line)
		var forward := cb.x > ca.x
		portal_a = Vector2(ra.end.x if forward else ra.position.x, line)
		portal_b = Vector2(rb.position.x if forward else rb.end.x, line)
	else:
		var line := roundf((ca.x + cb.x) * 0.5)
		from = Vector2(line, ca.y)
		to = Vector2(line, cb.y)
		var forward := cb.y > ca.y
		portal_a = Vector2(line, ra.end.y if forward else ra.position.y)
		portal_b = Vector2(line, rb.position.y if forward else rb.end.y)
	return {"a": p_a, "b": p_b, "from": from, "to": to, "portal_a": portal_a, "portal_b": portal_b, "width": p_width, "loop": p_loop}


## Shortest walking distance from the entrance centre to every room centre.
## Nodes are room centres and doorways. Each doorway offers its middle and the
## two points an agent hugs when cutting a corner, so the result tracks the
## navmesh path. Rooms and corridor gaps are convex: their nodes connect in
## straight lines.
## Returns {"room_dist": Array[float], "routes": Array of room-id arrays}.
static func walk_distances(p_layout: Layout, p_agent_radius: float = 0.5) -> Dictionary:
	var astar := AStar2D.new()
	var owner_room: Array[int] = []
	var members: Array = []
	for room in p_layout.rooms:
		members.append([owner_room.size()])
		astar.add_point(owner_room.size(), room["center"])
		owner_room.append(room["id"])
	for corridor in p_layout.corridors:
		var side: Vector2 = ((corridor["to"] as Vector2) - (corridor["from"] as Vector2)).normalized().orthogonal()
		var hug: float = corridor["width"] * 0.5 - p_agent_radius
		var ends: Array = [[], []]
		for end in 2:
			var room_id: int = corridor["a" if end == 0 else "b"]
			var portal: Vector2 = corridor["portal_a" if end == 0 else "portal_b"]
			for offset: float in [-hug, 0.0, hug]:
				var id := owner_room.size()
				astar.add_point(id, portal + side * offset)
				owner_room.append(room_id)
				ends[end].append(id)
				members[room_id].append(id)
		for i: int in ends[0]:
			for j: int in ends[1]:
				astar.connect_points(i, j)
	for group: Array in members:
		for i in group.size():
			for j in range(i + 1, group.size()):
				astar.connect_points(group[i], group[j])

	var room_dist: Array[float] = []
	var routes: Array = []
	for i in p_layout.rooms.size():
		var ids := astar.get_id_path(p_layout.entrance_id, i)
		var total := 0.0
		var route: Array[int] = []
		for k in ids.size():
			if k > 0:
				total += astar.get_point_position(ids[k - 1]).distance_to(astar.get_point_position(ids[k]))
			if route.is_empty() or route[-1] != owner_room[ids[k]]:
				route.append(owner_room[ids[k]])
		room_dist.append(total if not ids.is_empty() else INF)
		routes.append(route)
	return {"room_dist": room_dist, "routes": routes}


# --- population ------------------------------------------------------------

static func _place_population(p_layout: Layout, p_type: Resource, p_rng: RandomNumberGenerator) -> String:
	# Spots: every non-entrance room, side pocket, and corridor chokepoint.
	var spots: Array = []
	for room in p_layout.rooms:
		if room["id"] == p_layout.entrance_id:
			continue
		var area: Rect2 = (room["rect"] as Rect2).grow(-WALL_MARGIN_M)
		spots.append({"area": area, "room": room["id"], "kind": "pocket" if room["pocket"] else "room"})
	for corridor in p_layout.corridors:
		if corridor["a"] == p_layout.entrance_id or corridor["b"] == p_layout.entrance_id:
			continue
		var gap := Rect2(corridor["portal_a"], Vector2.ZERO).expand(corridor["portal_b"])
		var half: float = corridor["width"] * 0.5 - 0.5
		if gap.size.x >= gap.size.y:
			gap = gap.grow_individual(0.0, half, 0.0, half)
		else:
			gap = gap.grow_individual(half, 0.0, half, 0.0)
		spots.append({"area": gap, "room": -1, "kind": "chokepoint"})
	RngStreams.shuffle(spots, p_rng)

	var wanted: int = p_layout.params["groups"]
	var occupied: Array[Vector2] = []
	var stalled := 0
	var cursor := 0
	while p_layout.groups.size() < wanted:
		if stalled >= spots.size():
			return "groups_unplaceable"
		var spot: Dictionary = spots[cursor % spots.size()]
		cursor += 1
		var group := _try_group(p_layout, p_type, spot, occupied, p_rng)
		if group.is_empty():
			stalled += 1
			continue
		stalled = 0
		p_layout.groups.append(group)
		occupied.append_array(group["members"])

	for room in p_layout.rooms:
		if room["id"] == p_layout.entrance_id:
			continue
		var area: Rect2 = (room["rect"] as Rect2).grow(-WALL_MARGIN_M)
		for i in p_type.wave_spawns_per_room:
			# Against a wall, so waves arrive from the room's edge.
			var side := p_rng.randi_range(0, 3)
			var pos := _random_in(area, p_rng)
			if side < 2:
				pos.x = area.position.x if side == 0 else area.end.x
			else:
				pos.y = area.position.y if side == 2 else area.end.y
			if p_layout.is_spawn_allowed(pos):
				p_layout.wave_spawns.append({"pos": pos, "room": room["id"]})
	return ""


static func _spawn_ok(p_layout: Layout, p_type: Resource, p_pos: Vector2) -> bool:
	return p_layout.is_spawn_allowed(p_pos) and p_pos.distance_to(p_layout.player_start()) > p_type.spawn_exclusion_radius_m + 0.01


static func _clear_of(p_pos: Vector2, p_others: Array) -> bool:
	for other: Vector2 in p_others:
		if p_pos.distance_to(other) < MEMBER_SPACING_M:
			return false
	return true


static func _random_in(p_area: Rect2, p_rng: RandomNumberGenerator) -> Vector2:
	return Vector2(p_rng.randf_range(p_area.position.x, p_area.end.x), p_rng.randf_range(p_area.position.y, p_area.end.y))


static func _try_group(p_layout: Layout, p_type: Resource, p_spot: Dictionary, p_occupied: Array[Vector2], p_rng: RandomNumberGenerator) -> Dictionary:
	var size := p_rng.randi_range(p_type.group_size_min, p_type.group_size_max)
	var area: Rect2 = p_spot["area"]
	for attempt in 20:
		var anchor := _random_in(area, p_rng)
		if not _spawn_ok(p_layout, p_type, anchor):
			continue
		var local := Rect2(anchor - Vector2(3, 3), Vector2(6, 6)).intersection(area)
		var members: Array[Vector2] = []
		for tries in 80:
			if members.size() == size:
				break
			var pos := _random_in(local, p_rng)
			if _spawn_ok(p_layout, p_type, pos) and _clear_of(pos, members) and _clear_of(pos, p_occupied):
				members.append(pos)
		if members.size() == size:
			var archetype: String = p_type.archetypes[p_rng.randi_range(0, p_type.archetypes.size() - 1)]
			return {"anchor": anchor, "room": p_spot["room"], "kind": p_spot["kind"], "archetype": archetype, "size": size, "members": members}
	return {}


static func _place_remains(p_layout: Layout, p_type: Resource, p_rng: RandomNumberGenerator) -> void:
	var route: Array = []
	var pockets: Array = []
	var side: Array = []
	for room in p_layout.rooms:
		var id: int = room["id"]
		if id == p_layout.entrance_id:
			continue
		if room["pocket"]:
			pockets.append(id)
		elif p_layout.main_route.has(id):
			route.append(id)
		else:
			side.append(id)
	RngStreams.shuffle(route, p_rng)
	RngStreams.shuffle(pockets, p_rng)
	RngStreams.shuffle(side, p_rng)
	var total := maxi(2, roundi(p_layout.rooms.size() * p_type.remains_per_room))
	# Alternate main route and side pockets so both are always served.
	var queues: Array = [[route, "route"], [pockets, "pocket"], [side, "side"]]
	var turn := 0
	while p_layout.remains.size() < total and (not route.is_empty() or not pockets.is_empty() or not side.is_empty()):
		var queue: Array = queues[turn % queues.size()]
		turn += 1
		if (queue[0] as Array).is_empty():
			continue
		var id: int = (queue[0] as Array).pop_back()
		var area: Rect2 = (p_layout.rooms[id]["rect"] as Rect2).grow(-WALL_MARGIN_M)
		p_layout.remains.append({"pos": _random_in(area, p_rng), "room": id, "where": queue[1]})
