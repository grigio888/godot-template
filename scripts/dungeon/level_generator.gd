extends RefCounted
## Seeded multi-level dungeon generator (plain data only, see level_layout.gd).
##
## Rooms grow as a tree from the entrance (dungeon_graph.gd: a long main walk,
## then branches, then loops). Each new room is placed off the one it grows from
## at a distance set by both rooms' sizes: flat neighbours leave a short gap for
## a winding corridor, a level change leaves the run a ramp needs. Every piece is checked against all others before it
## is kept, so unconnected spaces always have solid rock between them.
##
## Streams: "layout3", "waves3", "loot3"; retries use "#attempt" sub-seeds.

const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")
const Layout := preload("res://scripts/dungeon/level_layout.gd")
const Graph := preload("res://scripts/dungeon/dungeon_graph.gd")

const OUTLINE_POINTS := 20
const PATH_STEP_M := 1.0
## Vertical floor difference under which two overlapping pieces would collide:
## ceiling up to 6.4 m plus rock.
const STACK_CLEAR_M := 6.6
## Pieces sharing a room may run together this far past its radius.
const JOIN_M := 3.0
## Smallest angle between two corridors leaving one room.
const DOOR_ANGLE := deg_to_rad(45.0)
const MIN_BEND_RADIUS_M := 3.0
## Hard limit for any part of a ramp floor.
const RAMP_LIMIT_DEG := 30.0
## Smallest sideways swing from the straight line.
const MIN_WIND_M := 1.5
## Room left around the walking path when measuring it (half width minus this).
const HUG_MARGIN_M := 0.5
const HASH_M := 8.0
const HASH_MARGIN_M := 1.0
const HOLE_RADIUS_M := 1.5
const MEMBER_SPACING_M := 1.0
const WALL_MARGIN_M := 1.5
## Default share of the layout estimate that the navmesh walk comes to (agents
## cut corners in chambers and doorways); a dungeon type sets its own.
const NAVMESH_FACTOR := 0.96


## Returns {"layout": Layout or null, "error": String}. p_first_attempt skips
## attempts whose built map was rejected (see level_build.gd).
static func generate(p_seed: int, p_type: Resource, p_difficulty: float, p_first_attempt := 0) -> Dictionary:
	var config: Resource = load("res://resources/movement_config.tres")
	var params: Dictionary = p_type.params(p_difficulty, config.walk_speed_mps)
	params["levels"] = p_type.level_count(p_difficulty)
	params["rooms"] = roundi(lerpf(p_type.chamber_room_count.x, p_type.chamber_room_count.y, params["difficulty"]))
	params["navmesh_factor"] = p_type.navmesh_factor
	var reasons := {}
	for attempt in range(p_first_attempt, p_type.max_attempts):
		var layout := Layout.new()
		layout.seed_value = p_seed
		layout.type_id = p_type.id
		layout.attempt = attempt
		layout.params = params.duplicate()
		layout.level_count = params["levels"]
		layout.level_height_m = p_type.level_height_m
		var suffix := "" if attempt == 0 else "#%d" % attempt
		var rng := RngStreams.make(p_seed, "layout3" + suffix)
		var reason := Graph.build(layout, p_type, rng, _level_ops(layout, p_type))
		if reason.is_empty():
			layout.params["groups"] = group_total(layout, p_type)
			reason = _place_population(layout, p_type, RngStreams.make(p_seed, "waves3" + suffix))
		if reason.is_empty():
			_place_remains(layout, p_type, RngStreams.make(p_seed, "loot3" + suffix))
			return {"layout": layout, "error": ""}
		reasons[reason] = reasons.get(reason, 0) + 1
	return {"layout": null, "error": "level generation failed: seed=%d difficulty=%.3f type=%s after %d attempts %s"
			% [p_seed, params["difficulty"], p_type.id, p_type.max_attempts, reasons]}


# --- shapes -----------------------------------------------------------------

## Irregular star-shaped chamber floor, counter-clockwise in XZ.
static func chamber_outline(p_center: Vector2, p_radius: float, p_rng: RandomNumberGenerator) -> PackedVector2Array:
	var waves: Array = []
	for harmonic: int in [2, 3, 5]:
		waves.append([harmonic, p_rng.randf_range(0.04, 0.11), p_rng.randf() * TAU])
	var points := PackedVector2Array()
	for i in OUTLINE_POINTS:
		var angle := TAU * i / OUTLINE_POINTS
		var scale := 1.0 + p_rng.randf_range(-0.05, 0.05)
		for wave: Array in waves:
			scale += wave[1] * sin(angle * wave[0] + wave[2])
		points.append(p_center + Vector2.from_angle(angle) * p_radius * scale)
	return points


static func make_room(p_id: int, p_level: int, p_cell: Vector2i, p_center: Vector2, p_radius: float,
		p_level_height: float, p_rng: RandomNumberGenerator) -> Dictionary:
	var outline := chamber_outline(p_center, p_radius, p_rng)
	var rect := Rect2(outline[0], Vector2.ZERO)
	var farthest := 0.0
	for point in outline:
		rect = rect.expand(point)
		farthest = maxf(farthest, point.distance_to(p_center))
	return {"id": p_id, "level": p_level, "cell": p_cell, "center": p_center, "floor_y": p_level * p_level_height,
			"outline": outline, "radius": farthest, "rect": rect, "degree": 0, "pocket": false}


## A winding line from p_a to p_b, leaving each end at its own angle.
static func winding_line(p_a: Vector2, p_b: Vector2, p_rng: RandomNumberGenerator) -> PackedVector2Array:
	var span := p_a.distance_to(p_b)
	var direction := (p_b - p_a).angle()
	var side := 1.0 if p_rng.randf() < 0.5 else -1.0
	# Same turn at both ends gives an S, opposite turns a bow.
	var other := side if p_rng.randf() < 0.65 else -side
	var from_angle := direction + side * p_rng.randf_range(0.5, 1.1)
	var to_angle := direction + PI + other * p_rng.randf_range(0.5, 1.1)
	var handle := span * p_rng.randf_range(0.35, 0.45)
	var c1 := p_a + Vector2.from_angle(from_angle) * handle
	var c2 := p_b + Vector2.from_angle(to_angle) * handle
	var points := PackedVector2Array()
	for i in 65:
		points.append(p_a.bezier_interpolate(c1, c2, p_b, i / 64.0))
	return resample(points, PATH_STEP_M)


static func resample(p_points: PackedVector2Array, p_step: float) -> PackedVector2Array:
	var total := 0.0
	for i in range(1, p_points.size()):
		total += p_points[i - 1].distance_to(p_points[i])
	var count := maxi(1, roundi(total / p_step))
	var result := PackedVector2Array([p_points[0]])
	var segment := 1
	var walked := 0.0
	for n in range(1, count):
		var target := total * n / count
		while segment < p_points.size() - 1 and walked + p_points[segment - 1].distance_to(p_points[segment]) < target:
			walked += p_points[segment - 1].distance_to(p_points[segment])
			segment += 1
		var length := p_points[segment - 1].distance_to(p_points[segment])
		result.append(p_points[segment - 1].lerp(p_points[segment], (target - walked) / length))
	result.append(p_points[-1])
	return result


## Sharpest bend, as the radius of the circle through points 3 m apart.
static func bend_radius(p_line: PackedVector2Array) -> float:
	var best := INF
	for i in range(3, p_line.size() - 3):
		best = minf(best, _circle_radius(p_line[i - 3], p_line[i], p_line[i + 3]))
	return best


static func _circle_radius(p_a: Vector2, p_b: Vector2, p_c: Vector2) -> float:
	var area := absf((p_b - p_a).cross(p_c - p_a))
	if area <= 0.001:
		return INF
	return p_a.distance_to(p_b) * p_b.distance_to(p_c) * p_a.distance_to(p_c) / (2.0 * area)


static func wind_amplitude(p_line: PackedVector2Array) -> float:
	var best := 0.0
	var a := p_line[0]
	var along := (p_line[-1] - a).normalized()
	for point in p_line:
		best = maxf(best, absf((point - a).cross(along)))
	return best


## Corridor between two rooms: flat stubs clear of both chambers and, between
## them, a ramp of even slope. Returns {} if the centre line would exceed
## p_max_slope, or the inner edge of a bend RAMP_LIMIT_DEG.
static func make_corridor(p_a: Dictionary, p_b: Dictionary, p_line: PackedVector2Array, p_width: float,
		p_max_slope_deg: float, p_loop: bool, p_measure := true) -> Dictionary:
	var rise: float = p_b["floor_y"] - p_a["floor_y"]
	var along := PackedFloat32Array([0.0])
	for i in range(1, p_line.size()):
		along.append(along[-1] + p_line[i - 1].distance_to(p_line[i]))
	var from := 0.0
	var to := along[-1]
	var slope := 0.0
	if rise != 0.0:
		var clear_a: float = p_a["radius"] + p_width * 0.5
		var clear_b: float = p_b["radius"] + p_width * 0.5
		for i in p_line.size():
			if p_line[i].distance_to(p_a["center"]) <= clear_a:
				from = maxf(from, along[i])
		for i in range(p_line.size() - 1, -1, -1):
			if p_line[i].distance_to(p_b["center"]) <= clear_b:
				to = minf(to, along[i])
		if to - from <= 0.0:
			return {}
		slope = rad_to_deg(atan(absf(rise) / (to - from)))
		# On the inside of a bend the same rise happens over a shorter arc.
		var steepest := slope
		for i in range(3, p_line.size() - 3):
			if along[i + 3] < from or along[i - 3] > to:
				continue
			var radius := _circle_radius(p_line[i - 3], p_line[i], p_line[i + 3])
			var share := 1.0 - p_width * 0.5 / radius
			steepest = maxf(steepest, 90.0 if share <= 0.0 else rad_to_deg(atan(tan(deg_to_rad(slope)) / share)))
		if slope > p_max_slope_deg or steepest > RAMP_LIMIT_DEG:
			return {}
	var path := PackedVector3Array()
	for i in p_line.size():
		var t := 0.0 if rise == 0.0 else clampf((along[i] - from) / (to - from), 0.0, 1.0)
		path.append(Vector3(p_line[i].x, p_a["floor_y"] + rise * t, p_line[i].y))
	var door_a := 0
	while door_a < p_line.size() - 1 and Geometry2D.is_point_in_polygon(p_line[door_a], p_a["outline"]):
		door_a += 1
	var door_b := p_line.size() - 1
	while door_b > 0 and Geometry2D.is_point_in_polygon(p_line[door_b], p_b["outline"]):
		door_b -= 1
	if door_b <= door_a:
		return {}
	return {"a": p_a["id"], "b": p_b["id"], "path": path, "width": p_width, "ramp": rise != 0.0,
			"loop": p_loop, "slope_deg": slope, "length": taut_length(path.slice(door_a, door_b + 1), p_width) if p_measure else 0.0,
			"door_a": path[door_a], "door_b": path[door_b]}


## taut_length() of the part of a corridor's path between its doors.
static func corridor_length(p_corridor: Dictionary) -> float:
	var path: PackedVector3Array = p_corridor["path"]
	return taut_length(path.slice(path.find(p_corridor["door_a"]), path.rfind(p_corridor["door_b"]) + 1), p_corridor["width"])


## Length of the path a walker takes: the centre line pulled tight inside the
## corridor, measured in 3D.
static func taut_length(p_path: PackedVector3Array, p_width: float) -> float:
	var hug := p_width * 0.5 - HUG_MARGIN_M
	var points := p_path.duplicate()
	for iteration in 60:
		for i in range(1, points.size() - 1):
			var want := (points[i - 1] + points[i + 1]) * 0.5
			var offset := Vector2(want.x - p_path[i].x, want.z - p_path[i].z).limit_length(hug)
			points[i] = Vector3(p_path[i].x + offset.x, p_path[i].y, p_path[i].z + offset.y)
	var total := 0.0
	for i in range(1, points.size()):
		total += points[i - 1].distance_to(points[i])
	return total


## Direction in which a corridor leaves the room.
static func exit_angle(p_room: Dictionary, p_corridor: Dictionary) -> float:
	var path: PackedVector3Array = p_corridor["path"]
	var center: Vector2 = p_room["center"]
	var reach: float = p_room["radius"] + 2.0
	for n in path.size():
		var v := path[n if p_corridor["a"] == p_room["id"] else path.size() - 1 - n]
		if Vector2(v.x, v.z).distance_to(center) >= reach:
			return (Vector2(v.x, v.z) - center).angle()
	return (Vector2(path[-1].x, path[-1].z) - center).angle()


# --- walking distance -------------------------------------------------------

## Shortest walk along floors (never dropping) from the entrance centre to every
## room centre. Returns {"room_dist": Array[float], "routes": Array}.
static func walk_distances(p_layout: Layout) -> Dictionary:
	var links: Array = []   # node -> Array of [node, metres]
	var owner_room: Array[int] = []
	var position: Array[Vector3] = []
	var members: Array = []
	for room in p_layout.rooms:
		members.append([owner_room.size()])
		position.append(p_layout.room_position(room["id"]))
		owner_room.append(room["id"])
		links.append([])
	for corridor in p_layout.corridors:
		var ends: Array[int] = []
		for key: String in ["a", "b"]:
			var id := owner_room.size()
			ends.append(id)
			owner_room.append(corridor[key])
			position.append(corridor["door_" + key])
			links.append([])
			members[corridor[key]].append(id)
		links[ends[0]].append([ends[1], corridor["length"]])
		links[ends[1]].append([ends[0], corridor["length"]])
	# Across a chamber the walk is a straight line.
	for group: Array in members:
		for i: int in group:
			for j: int in group:
				if i != j:
					links[i].append([j, position[i].distance_to(position[j])])

	var best := PackedFloat64Array()
	best.resize(links.size())
	best.fill(INF)
	var came := PackedInt32Array()
	came.resize(links.size())
	came.fill(-1)
	var done := PackedByteArray()
	done.resize(links.size())
	best[p_layout.entrance_id] = 0.0
	while true:
		var at := -1
		for i in links.size():
			if done[i] == 0 and best[i] < INF and (at < 0 or best[i] < best[at]):
				at = i
		if at < 0:
			break
		done[at] = 1
		for link: Array in links[at]:
			if best[at] + link[1] < best[link[0]]:
				best[link[0]] = best[at] + link[1]
				came[link[0]] = at

	var room_dist: Array[float] = []
	var factor: float = p_layout.params.get("navmesh_factor", NAVMESH_FACTOR)
	var routes: Array = []
	for room in p_layout.rooms.size():
		room_dist.append(best[room] * factor)
		var route: Array[int] = []
		var node := room
		while node >= 0:
			if route.is_empty() or route[0] != owner_room[node]:
				route.push_front(owner_room[node])
			node = came[node]
		routes.append(route)
	return {"room_dist": room_dist, "routes": routes}


# --- clearance --------------------------------------------------------------

## Discs covering a piece: a room is one, a corridor one per path point outside
## its rooms' discs.
static func _discs(p_room_or_corridor: Dictionary, p_rooms: Array) -> Array:
	var discs: Array = []
	if p_room_or_corridor.has("outline"):
		var at: Vector2 = p_room_or_corridor["center"]
		discs.append({"at": at, "y": p_room_or_corridor["floor_y"], "r": p_room_or_corridor["radius"], "rooms": [p_room_or_corridor["id"]]})
	else:
		var ids := [p_room_or_corridor["a"], p_room_or_corridor["b"]]
		var half: float = p_room_or_corridor["width"] * 0.5
		for point: Vector3 in p_room_or_corridor["path"]:
			# Wholly inside one of its own rooms: that room's disc stands for it.
			var covered := false
			for id: int in ids:
				var room: Dictionary = p_rooms[id]
				covered = covered or (point.y == room["floor_y"]
						and Vector2(point.x, point.z).distance_to(room["center"]) + half <= room["radius"])
			if covered:
				continue
			discs.append({"at": Vector2(point.x, point.z), "y": point.y, "r": p_room_or_corridor["width"] * 0.5, "rooms": ids})
	return discs


## True if the two discs may both exist. Pieces that share a room may join near
## it; a corridor passes freely into its own rooms.
static func _compatible(p_a: Dictionary, p_b: Dictionary, p_rooms: Array, p_gap: float) -> bool:
	var apart: float = (p_a["at"] as Vector2).distance_to(p_b["at"])
	if apart >= p_a["r"] + p_b["r"] + p_gap or absf(p_a["y"] - p_b["y"]) >= STACK_CLEAR_M:
		return true
	var ra: Array = p_a["rooms"]
	var rb: Array = p_b["rooms"]
	for id: int in ra:
		if not rb.has(id):
			continue
		if ra.size() == 1 or rb.size() == 1:
			return true
		var room: Dictionary = p_rooms[id]
		var reach: float = room["radius"] + JOIN_M
		if (p_a["at"] as Vector2).distance_to(room["center"]) < reach or (p_b["at"] as Vector2).distance_to(room["center"]) < reach:
			return true
	return false


## The hash cells a disc reaches, with p_margin round it. Every disc is stored in
## all of them, so two that come within their margins share a cell, whatever
## their sizes.
static func _cells(p_disc: Dictionary, p_margin: float) -> Rect2i:
	var at: Vector2 = p_disc["at"]
	var reach_m: float = p_disc["r"] + p_margin
	var from := Vector2i(((at - Vector2.ONE * reach_m) / HASH_M).floor())
	return Rect2i(from, Vector2i(((at + Vector2.ONE * reach_m) / HASH_M).floor()) - from + Vector2i.ONE)


static func _fits(p_hash: Dictionary, p_discs: Array, p_rooms: Array, p_gap: float) -> bool:
	for disc: Dictionary in p_discs:
		var cells := _cells(disc, p_gap * 0.5)
		for y in range(cells.position.y, cells.end.y):
			for x in range(cells.position.x, cells.end.x):
				for other: Dictionary in p_hash.get(Vector2i(x, y), []):
					# Most pairs are far apart: decide those without a call.
					if (disc["at"] as Vector2).distance_to(other["at"]) >= disc["r"] + other["r"] + p_gap:
						continue
					if not _compatible(disc, other, p_rooms, p_gap):
						return false
	return true


static func _store(p_hash: Dictionary, p_discs: Array) -> void:
	for disc: Dictionary in p_discs:
		# Half of any gap asked for later: no dungeon type keeps more than
		# HASH_MARGIN_M * 2 between pieces.
		var cells := _cells(disc, HASH_MARGIN_M)
		for y in range(cells.position.y, cells.end.y):
			for x in range(cells.position.x, cells.end.x):
				var cell := Vector2i(x, y)
				if not p_hash.has(cell):
					p_hash[cell] = []
				(p_hash[cell] as Array).append(disc)


## Every clearance rule over a finished layout: pairs of discs that break it.
static func clearance_violations(p_layout: Layout, p_gap: float) -> int:
	var hash := {}
	var bad := 0
	for piece: Dictionary in p_layout.rooms + p_layout.corridors:
		var discs := _discs(piece, p_layout.rooms)
		if not _fits(hash, discs, p_layout.rooms, p_gap):
			bad += 1
		_store(hash, discs)
	return bad


## Places where one floor passes over another (discs overlap in XZ, a level or
## more apart).
static func crossings(p_layout: Layout) -> int:
	var hash := {}
	var found := 0
	for piece: Dictionary in p_layout.rooms + p_layout.corridors:
		var discs := _discs(piece, p_layout.rooms)
		var hit := false
		for disc: Dictionary in discs:
			var cells := _cells(disc, 0.0)
			for y in range(cells.position.y, cells.end.y):
				for x in range(cells.position.x, cells.end.x):
					for other: Dictionary in hash.get(Vector2i(x, y), []):
						hit = hit or (absf(disc["y"] - other["y"]) >= STACK_CLEAR_M
								and (disc["at"] as Vector2).distance_to(other["at"]) < disc["r"] + other["r"] - 1.0)
		found += int(hit)
		_store(hash, discs)
	return found


# --- placement --------------------------------------------------------------

static func _level_ops(p_layout: Layout, p_type: Resource) -> Dictionary:
	# heading: the direction each room was grown in, which growth tends to keep.
	var state := {"hash": {}, "angles": {}, "heading": {}}
	return {
		"start": _start_room.bind(p_layout, p_type, state),
		"store_start": func() -> void: _store(state["hash"], _discs(p_layout.rooms[0], p_layout.rooms)),
		"grow": func(from: int, rng: RandomNumberGenerator, max_added: float, max_dist: float) -> bool:
			return _grow(p_layout, p_type, state, from, rng, max_added, max_dist),
		"loop_candidates": _loop_candidates.bind(p_layout, p_type),
		"loop_corridor": func(a: int, b: int, rng: RandomNumberGenerator) -> Dictionary:
			return _try_corridor(p_layout, p_type, state, p_layout.rooms[a], p_layout.rooms[b], rng, true),
		"keep_corridor": func(corridor: Dictionary) -> void: _keep_corridor(p_layout, state, corridor),
		"walk": walk_distances.bind(p_layout),
		"crossings": crossings.bind(p_layout),
		"place_ledges": func(rng: RandomNumberGenerator) -> void: _place_ledges(p_layout, rng),
	}


## A chamber round the origin. Its radius (drawn towards the small end) is that
## of the circle with the same floor area ("size"); "radius" stays the farthest
## outline point.
static func _new_room(p_layout: Layout, p_type: Resource, p_level: int, p_rng: RandomNumberGenerator) -> Dictionary:
	var size := lerpf(p_type.chamber_radius_min_m, p_type.chamber_radius_max_m,
			pow(p_rng.randf(), p_type.chamber_radius_bias))
	var room := make_room(p_layout.rooms.size(), p_level, Vector2i.ZERO, Vector2.ZERO, size,
			p_layout.level_height_m, p_rng)
	var outline: PackedVector2Array = room["outline"]
	var area := 0.0
	for i in outline.size():
		area += outline[i].cross(outline[(i + 1) % outline.size()])
	var scale := size / sqrt(absf(area) * 0.5 / PI)
	for i in outline.size():
		outline[i] *= scale
	room["outline"] = outline
	room["radius"] *= scale
	room["rect"] = Rect2((room["rect"] as Rect2).position * scale, (room["rect"] as Rect2).size * scale)
	room["size"] = size
	return room


static func _move_room(p_room: Dictionary, p_center: Vector2, p_cell_size: float) -> void:
	var outline: PackedVector2Array = p_room["outline"]
	for i in outline.size():
		outline[i] += p_center
	p_room["outline"] = outline
	p_room["center"] = p_center
	p_room["cell"] = Vector2i((p_center / p_cell_size).floor())
	p_room["rect"] = Rect2((p_room["rect"] as Rect2).position + p_center, (p_room["rect"] as Rect2).size)


## Distance from a room's centre to its wall in a direction.
static func reach(p_room: Dictionary, p_angle: float) -> float:
	var center: Vector2 = p_room["center"]
	var far: Vector2 = center + Vector2.from_angle(p_angle) * (float(p_room["radius"]) + 1.0)
	var outline: PackedVector2Array = p_room["outline"]
	for i in outline.size():
		var hit: Variant = Geometry2D.segment_intersects_segment(center, far, outline[i], outline[(i + 1) % outline.size()])
		if hit != null:
			return center.distance_to(hit)
	return p_room["radius"]


static func _start_room(p_rng: RandomNumberGenerator, p_layout: Layout, p_type: Resource, p_state: Dictionary) -> Dictionary:
	var room := _new_room(p_layout, p_type, p_rng.randi_range(0, p_layout.level_count - 1), p_rng)
	var footprint: float = p_layout.params["footprint_m"]
	var inset: float = room["radius"] + 1.0
	var along := p_rng.randf_range(inset, footprint - inset)
	var side := p_rng.randi_range(0, 3)
	var center: Vector2 = [Vector2(along, inset), Vector2(footprint - inset, along),
			Vector2(along, footprint - inset), Vector2(inset, along)][side]
	_move_room(room, center, p_type.cell_size_m)
	p_state["heading"][0] = (Vector2.ONE * footprint * 0.5 - center).angle()
	return room


## Pairs close enough (flat) or far enough (one level apart) for a corridor.
static func _loop_candidates(p_layout: Layout, p_type: Resource) -> Array:
	var joined := {}
	for c in p_layout.corridors:
		joined[Vector2i(mini(c["a"], c["b"]), maxi(c["a"], c["b"]))] = true
	var run := p_layout.level_height_m / tan(deg_to_rad(p_type.ramp_max_slope_deg))
	var candidates: Array = []
	for i in p_layout.rooms.size():
		for j in range(i + 1, p_layout.rooms.size()):
			if joined.has(Vector2i(i, j)):
				continue
			var a: Dictionary = p_layout.rooms[i]
			var b: Dictionary = p_layout.rooms[j]
			var apart: float = (a["center"] as Vector2).distance_to(b["center"])
			var climb: int = absi(b["level"] - a["level"])
			if climb == 0:
				var angle := ((b["center"] as Vector2) - (a["center"] as Vector2)).angle()
				var gap := apart - reach(a, angle) - reach(b, angle + PI)
				if gap >= p_type.rock_gap_m and gap <= p_type.flat_gap_m.y + p_type.loop_extra_gap_m:
					candidates.append(Vector2i(i, j))
			elif climb == 1:
				var least: float = a["radius"] + b["radius"] + p_type.chamber_corridor_width_m + run
				if apart >= least - 3.0 and apart <= least + run * 0.5:
					candidates.append(Vector2i(i, j))
	return candidates


## A corridor that winds, bends gently, fits and leaves both rooms clear of
## their other doors; {} if none of a few curves does.
static func _try_corridor(p_layout: Layout, p_type: Resource, p_state: Dictionary, p_a: Dictionary, p_b: Dictionary,
		p_rng: RandomNumberGenerator, p_loop: bool) -> Dictionary:
	for attempt in 6:
		var line := winding_line(p_a["center"], p_b["center"], p_rng)
		if wind_amplitude(line) < MIN_WIND_M or bend_radius(line) < MIN_BEND_RADIUS_M:
			continue
		var corridor := make_corridor(p_a, p_b, line, p_type.chamber_corridor_width_m, p_type.ramp_max_slope_deg,
				p_loop, false)
		if corridor.is_empty():
			continue
		var clear := true
		for room: Dictionary in [p_a, p_b]:
			var angle := exit_angle(room, corridor)
			for other: float in p_state["angles"].get(room["id"], []):
				clear = clear and absf(angle_difference(angle, other)) >= DOOR_ANGLE
		if clear and _fits(p_state["hash"], _discs(corridor, p_layout.rooms), p_layout.rooms, p_type.rock_gap_m):
			corridor["length"] = corridor_length(corridor)
			return corridor
	return {}


static func _keep_corridor(p_layout: Layout, p_state: Dictionary, p_corridor: Dictionary) -> void:
	_store(p_state["hash"], _discs(p_corridor, p_layout.rooms))
	for id: int in [p_corridor["a"], p_corridor["b"]]:
		if not p_state["angles"].has(id):
			p_state["angles"][id] = []
		(p_state["angles"][id] as Array).append(exit_angle(p_layout.rooms[id], p_corridor))


## Adds one room joined to p_from whose walk grows by at most p_max_added and
## ends no farther than p_max_dist. Emptier levels are tried first, and now and
## then (stack_bias) places over or under another room, where a ledge may open.
static func _grow(p_layout: Layout, p_type: Resource, p_state: Dictionary, p_from: int,
		p_rng: RandomNumberGenerator, p_max_added: float, p_max_dist: float) -> bool:
	var from: Dictionary = p_layout.rooms[p_from]
	var footprint: float = p_layout.params["footprint_m"]
	var run := p_layout.level_height_m / tan(deg_to_rad(p_type.ramp_max_slope_deg))
	var options: Array = []
	for step: int in Graph.level_steps(p_layout, p_from, p_type.grow_tries, p_rng):
		var room := _new_room(p_layout, p_type, from["level"] + step, p_rng)
		var angle: float = p_state["heading"][p_from] + p_rng.randf_range(-p_type.grow_turn_rad, p_type.grow_turn_rad)
		var apart: float
		if step == 0:
			apart = reach(from, angle) + reach(room, angle + PI) + p_rng.randf_range(p_type.flat_gap_m.x, p_type.flat_gap_m.y)
		else:
			# The ramp runs between the two rooms' farthest points.
			apart = from["radius"] + room["radius"] + p_type.chamber_corridor_width_m + run * p_rng.randf_range(1.0, 1.2)
		# Cheap bound first: the walk is at least the straight line.
		if apart > p_max_added:
			continue
		var center: Vector2 = from["center"] + Vector2.from_angle(angle) * apart
		var margin: float = room["radius"]
		if center.x < margin or center.y < margin or center.x > footprint - margin or center.y > footprint - margin:
			continue
		options.append([room, angle, center])
	if p_layout.level_count > 1 and p_rng.randf() < p_type.stack_bias:
		var stacked: Array = []
		var rest: Array = []
		for option: Array in options:
			(stacked if _stacks(p_layout, option[0], option[2]) else rest).append(option)
		options = stacked + rest
	for option: Array in options:
		var room: Dictionary = option[0]
		_move_room(room, option[2], p_type.cell_size_m)
		var discs := _discs(room, p_layout.rooms)
		p_layout.rooms.append(room)
		if _fits(p_state["hash"], discs, p_layout.rooms, p_type.rock_gap_m):
			var corridor := _try_corridor(p_layout, p_type, p_state, from, room, p_rng, false)
			# The corridor must also miss the new room's neighbourhood rules
			# against itself, which _fits handles once the room is stored.
			if not corridor.is_empty():
				p_layout.corridors.append(corridor)
				var dists: Array = walk_distances(p_layout)["room_dist"]
				var dist: float = dists[room["id"]]
				if dist - dists[p_from] <= p_max_added and dist <= p_max_dist:
					p_state["heading"][room["id"]] = option[1]
					_store(p_state["hash"], discs)
					_keep_corridor(p_layout, p_state, corridor)
					return true
				p_layout.corridors.pop_back()
		p_layout.rooms.pop_back()
	return false


## True if p_room, moved to p_center, would lie over or under another room
## closely enough for a ledge between them.
static func _stacks(p_layout: Layout, p_room: Dictionary, p_center: Vector2) -> bool:
	for other in p_layout.rooms:
		if absi(other["level"] - p_room["level"]) == 1 \
				and p_center.distance_to(other["center"]) <= other["radius"] + p_room["radius"] - 6.5:
			return true
	return false


## Openings in a floor over a lower chamber, clear of the walking lines. A map
## keeps one of the places found, now and then two or three: as many per map as
## the grid layout had (0.6-0.9 on average with more than one level).
static func _place_ledges(p_layout: Layout, p_rng: RandomNumberGenerator) -> void:
	var found: Array = []
	for upper in p_layout.rooms:
		if upper["id"] == p_layout.entrance_id or upper["id"] == p_layout.objective_id:
			continue
		for lower in p_layout.rooms:
			if lower["level"] != upper["level"] - 1 \
					or (upper["center"] as Vector2).distance_to(lower["center"]) > upper["radius"] + lower["radius"] - 2.0:
				continue
			var hole := _find_hole(p_layout, upper, lower, p_rng)
			if not hole.is_empty():
				found.append({"upper": upper["id"], "lower": lower["id"], "hole": hole})
				break
	RngStreams.shuffle(found, p_rng)
	var draw := p_rng.randf()
	var keep := 3 if draw < 0.05 else (2 if draw < 0.2 else 1)
	for ledge: Dictionary in found.slice(0, keep):
		p_layout.ledges.append(ledge)


static func _find_hole(p_layout: Layout, p_upper: Dictionary, p_lower: Dictionary, p_rng: RandomNumberGenerator) -> PackedVector2Array:
	var center: Vector2 = p_upper["center"]
	for attempt in 400:
		var at := center + Vector2.from_angle(p_rng.randf() * TAU) * p_rng.randf_range(HOLE_RADIUS_M + 1.0, p_upper["radius"])
		if inside_by(at, p_upper["outline"]) < HOLE_RADIUS_M + 1.0 or inside_by(at, p_lower["outline"]) < HOLE_RADIUS_M + 1.0:
			continue
		var clear := true
		for corridor in p_layout.corridors:
			for key: String in ["a", "b"]:
				if corridor[key] == p_upper["id"]:
					var door: Vector3 = corridor["door_" + key]
					var near := Geometry2D.get_closest_point_to_segment(at, center, Vector2(door.x, door.z))
					clear = clear and near.distance_to(at) >= HOLE_RADIUS_M + 1.5
		if not clear:
			continue
		var hole := PackedVector2Array()
		for i in 9:
			hole.append(at + Vector2.from_angle(TAU * i / 9.0) * HOLE_RADIUS_M * p_rng.randf_range(0.85, 1.15))
		return hole
	return PackedVector2Array()


## Distance inside a polygon (negative outside).
static func inside_by(p_at: Vector2, p_polygon: PackedVector2Array) -> float:
	var best := INF
	for i in p_polygon.size():
		best = minf(best, p_at.distance_to(Geometry2D.get_closest_point_to_segment(p_at, p_polygon[i], p_polygon[(i + 1) % p_polygon.size()])))
	return best if Geometry2D.is_point_in_polygon(p_at, p_polygon) else -best


# --- population -------------------------------------------------------------

static func _near_hole(p_layout: Layout, p_pos: Vector2, p_level: int) -> bool:
	for ledge in p_layout.ledges:
		if p_layout.rooms[ledge["upper"]]["level"] == p_level and inside_by(p_pos, ledge["hole"]) > -1.0:
			return true
	return false


## True inside a pillar or the like (grid layouts).
static func _blocked(p_layout: Layout, p_pos: Vector2, p_level: int) -> bool:
	for obstacle: Dictionary in p_layout.obstacles:
		if obstacle["level"] == p_level and p_pos.distance_to(obstacle["pos"]) < obstacle["radius"] + 0.5:
			return true
	return false


## Pre-placed groups for this layout: one per group_area_m2 of room floor
## outside the entrance room.
static func group_total(p_layout: Layout, p_type: Resource) -> int:
	var area := 0.0
	for room: Dictionary in p_layout.rooms:
		if room["id"] == p_layout.entrance_id:
			continue
		var outline: PackedVector2Array = room["outline"]
		var sum := 0.0
		for i in outline.size():
			sum += outline[i].cross(outline[(i + 1) % outline.size()])
		area += absf(sum) * 0.5
	return maxi(1, roundi(area / lerpf(p_type.group_area_m2.x, p_type.group_area_m2.y, p_layout.params["difficulty"])))


static func _spawn_ok(p_layout: Layout, p_type: Resource, p_pos: Vector2, p_level: int) -> bool:
	return p_layout.is_spawn_allowed_on(p_pos, p_level) and not _near_hole(p_layout, p_pos, p_level) \
			and not _blocked(p_layout, p_pos, p_level) \
			and p_pos.distance_to(p_layout.player_start()) > p_type.spawn_exclusion_radius_m + 0.01


## A point on a spot: inside a room away from its walls, or along a corridor.
static func _sample(p_layout: Layout, p_spot: Dictionary, p_rng: RandomNumberGenerator) -> Vector2:
	if p_spot["room"] >= 0:
		var room: Dictionary = p_layout.rooms[p_spot["room"]]
		var rect: Rect2 = room["rect"]
		for attempt in 30:
			var at := Vector2(p_rng.randf_range(rect.position.x, rect.end.x), p_rng.randf_range(rect.position.y, rect.end.y))
			if inside_by(at, room["outline"]) >= WALL_MARGIN_M:
				return at
		return room["center"]
	var path: PackedVector3Array = p_spot["path"]
	var i := p_rng.randi_range(0, path.size() - 2)
	var point := path[i].lerp(path[i + 1], p_rng.randf())
	var side := Vector2(path[i + 1].x - path[i].x, path[i + 1].z - path[i].z).normalized().orthogonal()
	var reach: float = p_spot["width"] * 0.5 - 1.0
	return Vector2(point.x, point.z) + side * p_rng.randf_range(-reach, reach)


static func _clear_of(p_pos: Vector2, p_others: Array) -> bool:
	for other: Vector2 in p_others:
		if p_pos.distance_to(other) < MEMBER_SPACING_M:
			return false
	return true


static func _try_group(p_layout: Layout, p_type: Resource, p_spot: Dictionary, p_occupied: Array, p_rng: RandomNumberGenerator) -> Dictionary:
	var size := p_rng.randi_range(p_type.group_size_min, p_type.group_size_max)
	var level: int = p_spot["level"]
	for attempt in 20:
		var anchor := _sample(p_layout, p_spot, p_rng)
		if not _spawn_ok(p_layout, p_type, anchor, level):
			continue
		var members: Array[Vector2] = []
		for tries in 200:
			if members.size() == size:
				break
			var pos := _sample(p_layout, p_spot, p_rng)
			if pos.distance_to(anchor) <= 4.0 and _spawn_ok(p_layout, p_type, pos, level) \
					and _clear_of(pos, members) and _clear_of(pos, p_occupied[level]):
				members.append(pos)
		if members.size() == size:
			var archetype: String = p_type.archetypes[p_rng.randi_range(0, p_type.archetypes.size() - 1)]
			return {"anchor": anchor, "room": p_spot["room"], "level": level, "kind": p_spot["kind"],
					"archetype": archetype, "size": size, "members": members}
	return {}


static func _place_population(p_layout: Layout, p_type: Resource, p_rng: RandomNumberGenerator) -> String:
	var spots: Array = []
	for room in p_layout.rooms:
		if room["id"] != p_layout.entrance_id:
			spots.append({"room": room["id"], "level": room["level"], "kind": "pocket" if room["pocket"] else "room"})
	# Chokepoints: the middle of flat corridors.
	for corridor in p_layout.corridors:
		if corridor["ramp"] or corridor["a"] == p_layout.entrance_id or corridor["b"] == p_layout.entrance_id:
			continue
		var path: PackedVector3Array = corridor["path"]
		var middle := path.size() / 2
		spots.append({"room": -1, "level": p_layout.rooms[corridor["a"]]["level"], "kind": "chokepoint",
				"path": path.slice(maxi(0, middle - 3), mini(path.size(), middle + 4)), "width": corridor["width"]})
	RngStreams.shuffle(spots, p_rng)

	var wanted: int = p_layout.params["groups"]
	var occupied: Array = []
	for level in p_layout.level_count:
		occupied.append([])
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
		occupied[group["level"]].append_array(group["members"])

	for room in p_layout.rooms:
		if room["id"] == p_layout.entrance_id:
			continue
		var outline: PackedVector2Array = room["outline"]
		for i in p_type.wave_spawns_per_room:
			# Against a wall, so waves arrive from the room's edge.
			var edge := p_rng.randi_range(0, outline.size() - 1)
			var on := outline[edge].lerp(outline[(edge + 1) % outline.size()], p_rng.randf())
			var pos := on.move_toward(room["center"], WALL_MARGIN_M)
			# A rectangular (grid) room: a diagonal step from near a corner
			# would end against the side wall.
			if room.has("cells"):
				var inner: Rect2 = (room["rect"] as Rect2).grow(-WALL_MARGIN_M)
				pos = pos.clamp(inner.position, inner.end)
			if _spawn_ok(p_layout, p_type, pos, room["level"]):
				p_layout.wave_spawns.append({"pos": pos, "room": room["id"], "level": room["level"]})
	return ""


static func _place_remains(p_layout: Layout, p_type: Resource, p_rng: RandomNumberGenerator) -> void:
	var queues: Array = [[[], "route"], [[], "pocket"], [[], "side"]]
	for room in p_layout.rooms:
		var id: int = room["id"]
		if id == p_layout.entrance_id:
			continue
		var which := 1 if room["pocket"] else (0 if p_layout.main_route.has(id) else 2)
		queues[which][0].append(id)
	for queue: Array in queues:
		RngStreams.shuffle(queue[0], p_rng)
	var total := maxi(2, roundi(p_layout.rooms.size() * p_type.remains_per_room))
	var left := p_layout.rooms.size() - 1
	var turn := 0
	while p_layout.remains.size() < total and left > 0:
		var queue: Array = queues[turn % queues.size()]
		turn += 1
		if (queue[0] as Array).is_empty():
			continue
		var id: int = (queue[0] as Array).pop_back()
		left -= 1
		var level: int = p_layout.rooms[id]["level"]
		var spot := {"room": id}
		var pos := _sample(p_layout, spot, p_rng)
		for attempt in 20:
			if not _near_hole(p_layout, pos, level) and not _blocked(p_layout, pos, level):
				break
			pos = _sample(p_layout, spot, p_rng)
		p_layout.remains.append({"pos": pos, "room": id, "level": level, "where": queue[1]})
