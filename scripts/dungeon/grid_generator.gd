extends RefCounted
## Seeded grid layout: the same room graph (dungeon_graph.gd), difficulty
## values and population as level_generator.gd, on a layout of its own.
## Everything sits on a cell grid (the dungeon type's cell_m): rectangular rooms
## of room_cells cells a side, straight corridors two cells wide along X or Z,
## and straight stairs between levels. Doors in facing walls never line up, and
## pillars stand in the larger rooms, so no corridor looks straight through a
## room.
##
## Plain data in level_layout.gd form, plus:
##   rooms:     cells: Rect2i (grid cells), size = radius of the circle with the
##              same floor area (within the chamber radius limits)
##   corridors: cells: Rect2i, dir: 0..3 from a to b (DIRS)
##   ledges:    cells: Rect2i (the opening: 2x2 cells, or 1x1 where no more
##              fits), gap: DIRS index of the side of the railing with the way
##              through
##   obstacles: the pillars
## Streams: "grid_layout", "grid_waves", "grid_loot".

const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")
const Layout := preload("res://scripts/dungeon/level_layout.gd")
const Graph := preload("res://scripts/dungeon/dungeon_graph.gd")
const Generator := preload("res://scripts/dungeon/level_generator.gd")

## +X, +Z, -X, -Z in (X, Z).
const DIRS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]
const CORRIDOR_CELLS_WIDE := 2
const PILLAR_RADIUS_M := 0.45
const PATH_STEP_M := 1.0
## A loop by stairs may be this many cells longer than a plain flight.
const LOOP_STAIR_EXTRA_CELLS := 5


## Same contract as level_generator.generate().
static func generate(p_seed: int, p_type: Resource, p_difficulty: float, p_first_attempt := 0) -> Dictionary:
	var config: Resource = load("res://resources/movement_config.tres")
	var params: Dictionary = p_type.params(p_difficulty, config.walk_speed_mps)
	params["levels"] = p_type.level_count(p_difficulty)
	params["rooms"] = maxi(p_type.chamber_room_min,
			roundi(lerpf(p_type.chamber_room_count.x, p_type.chamber_room_count.y, params["difficulty"])))
	params["navmesh_factor"] = p_type.navmesh_factor
	params["cell_m"] = p_type.cell_m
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
		var rng := RngStreams.make(p_seed, "grid_layout" + suffix)
		var reason := Graph.build(layout, p_type, rng, _ops(layout, p_type))
		if reason.is_empty():
			layout.params["groups"] = Generator.group_total(layout, p_type)
			reason = Generator._place_population(layout, p_type, RngStreams.make(p_seed, "grid_waves" + suffix))
		if reason.is_empty():
			Generator._place_remains(layout, p_type, RngStreams.make(p_seed, "grid_loot" + suffix))
			return {"layout": layout, "error": ""}
		reasons[reason] = reasons.get(reason, 0) + 1
	return {"layout": null, "error": "grid generation failed: seed=%d difficulty=%.3f type=%s after %d attempts %s"
			% [p_seed, params["difficulty"], p_type.id, p_type.max_attempts, reasons]}


static func _ops(p_layout: Layout, p_type: Resource) -> Dictionary:
	# cells: Vector3i(x, z, level) -> piece key; doors: room id -> [dir, lane].
	var state := {"cells": {}, "doors": {}, "heading": {}}
	return {
		"start": _start_room.bind(p_layout, p_type, state),
		"store_start": func() -> void: _store_room(state, p_layout.rooms[0]),
		"grow": func(from: int, rng: RandomNumberGenerator, max_added: float, max_dist: float) -> bool:
			return _grow(p_layout, p_type, state, from, rng, max_added, max_dist),
		"loop_candidates": _loop_candidates.bind(p_layout, p_type),
		"loop_corridor": func(a: int, b: int, rng: RandomNumberGenerator) -> Dictionary:
			return _loop_corridor(p_layout, p_type, state, a, b, rng),
		"keep_corridor": func(corridor: Dictionary) -> void: _store_corridor(p_layout, state, corridor),
		"walk": Generator.walk_distances.bind(p_layout),
		"crossings": crossings.bind(p_layout),
		"place_ledges": func(rng: RandomNumberGenerator) -> void:
			_place_ledges(p_layout, p_type, rng)
			_place_pillars(p_layout, p_type),
	}


# --- rooms and corridors ----------------------------------------------------

static func make_room(p_id: int, p_level: int, p_cells: Rect2i, p_cell_m: float, p_level_height: float) -> Dictionary:
	var rect := Rect2(Vector2(p_cells.position) * p_cell_m, Vector2(p_cells.size) * p_cell_m)
	var outline := PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y), rect.end,
			Vector2(rect.position.x, rect.end.y)])
	return {"id": p_id, "level": p_level, "cell": p_cells.position, "cells": p_cells, "center": rect.get_center(),
			"floor_y": p_level * p_level_height, "outline": outline, "radius": rect.size.length() * 0.5,
			"size": sqrt(rect.get_area() / PI), "rect": rect, "degree": 0, "pocket": false}


## A room's sides in cells: each within room_cells, and together such that the
## circle of the same floor area has a radius within the chamber limits (with
## the default 4..8 cells of 2.3 m, 7x7 and larger are too big).
static func _size(p_type: Resource, p_rng: RandomNumberGenerator) -> Vector2i:
	var cells: Vector2i = p_type.room_cells
	var sizes: Array[Vector2i] = []
	var weights := PackedFloat32Array()
	for x in range(cells.x, cells.y + 1):
		for y in range(cells.x, cells.y + 1):
			var radius := sqrt(x * y / PI) * float(p_type.cell_m)
			if radius >= p_type.chamber_radius_min_m and radius <= p_type.chamber_radius_max_m:
				sizes.append(Vector2i(x, y))
				weights.append(_side_weight(p_type, x) * _side_weight(p_type, y))
	return sizes[p_rng.rand_weighted(weights)]


## Chance of a side of p_side cells, small sides favoured by chamber_radius_bias.
static func _side_weight(p_type: Resource, p_side: int) -> float:
	var cells: Vector2i = p_type.room_cells
	var count: float = cells.y - cells.x + 1.0
	var power: float = 1.0 / p_type.chamber_radius_bias
	return pow((p_side - cells.x + 1) / count, power) - pow((p_side - cells.x) / count, power)


## The grid cells a corridor leaving p_room takes: p_lane is its first cell
## across (absolute), p_length its cells along.
static func corridor_cells(p_room: Rect2i, p_dir: int, p_lane: int, p_length: int) -> Rect2i:
	match p_dir:
		0:
			return Rect2i(p_room.end.x, p_lane, p_length, CORRIDOR_CELLS_WIDE)
		1:
			return Rect2i(p_lane, p_room.end.y, CORRIDOR_CELLS_WIDE, p_length)
		2:
			return Rect2i(p_room.position.x - p_length, p_lane, p_length, CORRIDOR_CELLS_WIDE)
	return Rect2i(p_lane, p_room.position.y - p_length, CORRIDOR_CELLS_WIDE, p_length)


## The corridor record from p_a, which it leaves in p_dir, to p_b.
static func make_corridor(p_type: Resource, p_a: Dictionary, p_b: Dictionary, p_dir: int, p_cells: Rect2i,
		p_loop: bool) -> Dictionary:
	var cell: float = p_type.cell_m
	var along := Vector2(DIRS[p_dir])
	var length_cells := p_cells.size.x if p_dir % 2 == 0 else p_cells.size.y
	var run := length_cells * cell
	var across := (p_cells.position.y if p_dir % 2 == 0 else p_cells.position.x) * cell + cell
	var start_along: float
	match p_dir:
		0:
			start_along = p_cells.position.x * cell
		1:
			start_along = p_cells.position.y * cell
		2:
			start_along = p_cells.end.x * cell
		3:
			start_along = p_cells.end.y * cell
	var start := Vector2(start_along, across) if p_dir % 2 == 0 else Vector2(across, start_along)
	var rise: float = p_b["floor_y"] - p_a["floor_y"]
	# A flight takes stair_run_cells; what is left over is shared by the landings.
	var flight: float = p_type.stair_run_cells * cell
	var low: float = floorf((length_cells - p_type.stair_run_cells) * 0.5) * cell
	var steps := maxi(1, ceili(run / PATH_STEP_M))
	var marks: Array = []
	for i in steps + 1:
		marks.append(run * i / steps)
	if rise != 0.0:
		# Where the flight starts and ends, in place of any step mark there.
		marks = marks.filter(func(s: float) -> bool: return absf(s - low) > 0.05 and absf(s - low - flight) > 0.05)
		marks.append_array([low, low + flight])
		marks.sort()
	var path := PackedVector3Array()
	for s: float in marks:
		var y: float = p_a["floor_y"] + (0.0 if rise == 0.0 else rise * clampf((s - low) / flight, 0.0, 1.0))
		var at := start + along * s
		path.append(Vector3(at.x, y, at.y))
	var length := 0.0
	for i in range(1, path.size()):
		length += path[i - 1].distance_to(path[i])
	return {"a": p_a["id"], "b": p_b["id"], "path": path, "width": CORRIDOR_CELLS_WIDE * cell, "ramp": rise != 0.0,
			"loop": p_loop, "slope_deg": rad_to_deg(atan(absf(rise) / flight)) if rise != 0.0 else 0.0,
			"length": length, "door_a": path[0], "door_b": path[-1], "cells": p_cells, "dir": p_dir}


# --- occupancy --------------------------------------------------------------

## True if p_cells and the ring of one cell round them are empty on every level
## in p_levels, but for the pieces in p_allowed.
static func _free(p_state: Dictionary, p_cells: Rect2i, p_levels: Array, p_allowed: Array) -> bool:
	var grown := p_cells.grow(1)
	for level: int in p_levels:
		for z in range(grown.position.y, grown.end.y):
			for x in range(grown.position.x, grown.end.x):
				var owner: Variant = p_state["cells"].get(Vector3i(x, z, level))
				if owner != null and not p_allowed.has(owner):
					return false
	return true


static func _take(p_state: Dictionary, p_cells: Rect2i, p_levels: Array, p_key: String) -> void:
	for level: int in p_levels:
		for z in range(p_cells.position.y, p_cells.end.y):
			for x in range(p_cells.position.x, p_cells.end.x):
				p_state["cells"][Vector3i(x, z, level)] = p_key


static func _store_room(p_state: Dictionary, p_room: Dictionary) -> void:
	_take(p_state, p_room["cells"], [p_room["level"]], "r%d" % p_room["id"])


## A stair takes its cells on both of the levels it joins.
static func _levels_of(p_layout: Layout, p_a: int, p_b: int) -> Array:
	var a: int = p_layout.rooms[p_a]["level"]
	var b: int = p_layout.rooms[p_b]["level"]
	return [a] if a == b else [a, b]


static func _store_corridor(p_layout: Layout, p_state: Dictionary, p_corridor: Dictionary) -> void:
	_take(p_state, p_corridor["cells"], _levels_of(p_layout, p_corridor["a"], p_corridor["b"]),
			"c%d-%d" % [p_corridor["a"], p_corridor["b"]])
	var dir: int = p_corridor["dir"]
	var cells: Rect2i = p_corridor["cells"]
	var lane := cells.position.y if dir % 2 == 0 else cells.position.x
	for end: Array in [[p_corridor["a"], dir], [p_corridor["b"], (dir + 2) % 4]]:
		if not p_state["doors"].has(end[0]):
			p_state["doors"][end[0]] = []
		(p_state["doors"][end[0]] as Array).append([end[1], lane])


## False if a door on p_dir at p_lane would face a door across the room.
static func _door_offset(p_state: Dictionary, p_room: int, p_dir: int, p_lane: int) -> bool:
	for door: Array in p_state["doors"].get(p_room, []):
		if door[0] == (p_dir + 2) % 4 and absi(door[1] - p_lane) < CORRIDOR_CELLS_WIDE:
			return false
	return true


# --- growth -----------------------------------------------------------------

static func _footprint_cells(p_layout: Layout, p_type: Resource) -> int:
	return floori(p_layout.params["footprint_m"] / p_type.cell_m)


static func _start_room(p_rng: RandomNumberGenerator, p_layout: Layout, p_type: Resource, p_state: Dictionary) -> Dictionary:
	var footprint := _footprint_cells(p_layout, p_type)
	var size := _size(p_type, p_rng)
	var level := p_rng.randi_range(0, p_layout.level_count - 1)
	# Against one edge, growing away from it.
	var side := p_rng.randi_range(0, 3)
	var along := p_rng.randi_range(0, footprint - maxi(size.x, size.y))
	var at: Vector2i = [Vector2i(0, along), Vector2i(along, 0),
			Vector2i(footprint - size.x, along), Vector2i(along, footprint - size.y)][side]
	p_state["heading"][0] = side
	return make_room(0, level, Rect2i(at, size), p_type.cell_m, p_layout.level_height_m)


## Adds one room joined to p_from whose walk grows by at most p_max_added and
## ends no farther than p_max_dist. Emptier levels are tried first, and now and
## then (stack_bias) places over or under another room, where a balcony may open.
static func _grow(p_layout: Layout, p_type: Resource, p_state: Dictionary, p_from: int,
		p_rng: RandomNumberGenerator, p_max_added: float, p_max_dist: float) -> bool:
	var from: Dictionary = p_layout.rooms[p_from]
	var from_cells: Rect2i = from["cells"]
	var footprint := Rect2i(Vector2i.ZERO, Vector2i.ONE * _footprint_cells(p_layout, p_type))
	var options: Array = []
	for step: int in Graph.level_steps(p_layout, p_from, p_type.grow_tries, p_rng):
		var size := _size(p_type, p_rng)
		var turn := p_rng.randf()
		var dir: int = (p_state["heading"][p_from] + (0 if turn < 0.4 else (1 if turn < 0.65 else (3 if turn < 0.9 else 2)))) % 4
		var length: int = p_type.corridor_cells[p_rng.randi_range(0, p_type.corridor_cells.size() - 1)] if step == 0 \
				else p_type.stair_run_cells + 2 * p_type.stair_landing_cells
		var along := dir % 2   # 0: the corridor runs in X, 1: in Z.
		var across := 1 - along
		var lane: int = from_cells.position[across] + p_rng.randi_range(0, from_cells.size[across] - CORRIDOR_CELLS_WIDE)
		var cells := corridor_cells(from_cells, dir, lane, length)
		var at := Vector2i.ZERO
		at[along] = cells.end[along] if dir < 2 else cells.position[along] - size[along]
		at[across] = lane - p_rng.randi_range(0, size[across] - CORRIDOR_CELLS_WIDE)
		var room_cells := Rect2i(at, size)
		if footprint.encloses(room_cells) and _door_offset(p_state, p_from, dir, lane):
			options.append([from["level"] + step, dir, cells, room_cells])
	if p_layout.level_count > 1 and p_rng.randf() < p_type.stack_bias:
		var stacked: Array = []
		var rest: Array = []
		for option: Array in options:
			(stacked if _stacks(p_layout, option[0], option[3]) else rest).append(option)
		options = stacked + rest
	for option: Array in options:
		var level: int = option[0]
		var dir: int = option[1]
		var cells: Rect2i = option[2]
		var room_cells: Rect2i = option[3]
		var levels: Array = [level] if level == from["level"] else [from["level"], level]
		if not _free(p_state, room_cells, [level], []) or not _free(p_state, cells, levels, ["r%d" % p_from]):
			continue
		var room := make_room(p_layout.rooms.size(), level, room_cells, p_type.cell_m, p_layout.level_height_m)
		p_layout.rooms.append(room)
		p_layout.corridors.append(make_corridor(p_type, from, room, dir, cells, false))
		var dists: Array = Generator.walk_distances(p_layout)["room_dist"]
		var dist: float = dists[room["id"]]
		if dist - dists[p_from] <= p_max_added and dist <= p_max_dist:
			p_state["heading"][room["id"]] = dir
			_store_room(p_state, room)
			_store_corridor(p_layout, p_state, p_layout.corridors[-1])
			return true
		p_layout.corridors.pop_back()
		p_layout.rooms.pop_back()
	return false


## True if the insides of the room and of one a level up or down share a cell,
## as a balcony needs.
static func _stacks(p_layout: Layout, p_level: int, p_cells: Rect2i) -> bool:
	for other in p_layout.rooms:
		if absi(other["level"] - p_level) == 1:
			var shared: Rect2i = p_cells.grow(-1).intersection((other["cells"] as Rect2i).grow(-1))
			if shared.size.x >= 1 and shared.size.y >= 1:
				return true
	return false


## [dir from a to b, corridor cells along] if the two rooms face each other
## across a gap a corridor can span, else [].
static func _facing(p_type: Resource, p_a: Dictionary, p_b: Dictionary) -> Array:
	var climb: int = absi(p_b["level"] - p_a["level"])
	if climb > 1:
		return []
	var a: Rect2i = p_a["cells"]
	var b: Rect2i = p_b["cells"]
	var flight: int = p_type.stair_run_cells + 2 * p_type.stair_landing_cells
	var least: int = 2 if climb == 0 else flight
	var most: int = p_type.loop_cells_max if climb == 0 else flight + LOOP_STAIR_EXTRA_CELLS
	for along in 2:
		var across := 1 - along
		if mini(a.end[across], b.end[across]) - maxi(a.position[across], b.position[across]) < CORRIDOR_CELLS_WIDE:
			continue
		var forward: int = b.position[along] - a.end[along]
		var back: int = a.position[along] - b.end[along]
		if forward >= least and forward <= most:
			return [along, forward]
		if back >= least and back <= most:
			return [along + 2, back]
	return []


static func _loop_candidates(p_layout: Layout, p_type: Resource) -> Array:
	var joined := {}
	for c in p_layout.corridors:
		joined[Vector2i(mini(c["a"], c["b"]), maxi(c["a"], c["b"]))] = true
	var candidates: Array = []
	for i in p_layout.rooms.size():
		for j in range(i + 1, p_layout.rooms.size()):
			if not joined.has(Vector2i(i, j)) and not _facing(p_type, p_layout.rooms[i], p_layout.rooms[j]).is_empty():
				candidates.append(Vector2i(i, j))
	return candidates


static func _loop_corridor(p_layout: Layout, p_type: Resource, p_state: Dictionary, p_a: int, p_b: int,
		p_rng: RandomNumberGenerator) -> Dictionary:
	var a: Dictionary = p_layout.rooms[p_a]
	var b: Dictionary = p_layout.rooms[p_b]
	var facing := _facing(p_type, a, b)
	var dir: int = facing[0]
	var across := 1 - dir % 2
	var lanes: Array = range(maxi(a["cells"].position[across], b["cells"].position[across]),
			mini(a["cells"].end[across], b["cells"].end[across]) - CORRIDOR_CELLS_WIDE + 1)
	RngStreams.shuffle(lanes, p_rng)
	for lane: int in lanes:
		var cells := corridor_cells(a["cells"], dir, lane, facing[1])
		if _door_offset(p_state, p_a, dir, lane) and _door_offset(p_state, p_b, (dir + 2) % 4, lane) \
				and _free(p_state, cells, _levels_of(p_layout, p_a, p_b), ["r%d" % p_a, "r%d" % p_b]):
			return make_corridor(p_type, a, b, dir, cells, true)
	return {}


# --- rules over a finished layout -------------------------------------------

## Vector3i(x, z, level) -> Array of piece keys ("r<id>" or "c<index>").
static func _occupancy(p_layout: Layout) -> Dictionary:
	var owners := {}
	var pieces: Array = []
	for room in p_layout.rooms:
		pieces.append(["r%d" % room["id"], room["cells"], [room["level"]]])
	for i in p_layout.corridors.size():
		var c: Dictionary = p_layout.corridors[i]
		pieces.append(["c%d" % i, c["cells"], _levels_of(p_layout, c["a"], c["b"])])
	for piece: Array in pieces:
		var cells: Rect2i = piece[1]
		for level: int in piece[2]:
			for z in range(cells.position.y, cells.end.y):
				for x in range(cells.position.x, cells.end.x):
					var key := Vector3i(x, z, level)
					if not owners.has(key):
						owners[key] = []
					(owners[key] as Array).append(piece[0])
	return owners


## Cells where two unconnected pieces overlap or touch on one level (stone must
## stand between them). A corridor touches its own two rooms only.
static func clearance_violations(p_layout: Layout) -> int:
	var joined := {}
	for i in p_layout.corridors.size():
		for end: String in ["a", "b"]:
			joined["r%d c%d" % [p_layout.corridors[i][end], i]] = true
	var owners := _occupancy(p_layout)
	var bad := 0
	for key: Vector3i in owners:
		for dz in range(-1, 2):
			for dx in range(-1, 2):
				for mine: String in owners[key]:
					for other: String in owners.get(key + Vector3i(dx, dz, 0), []):
						if mine < other or (mine == other and (dx != 0 or dz != 0)):
							continue
						if mine != other and not joined.has("%s %s" % [other, mine]) and not joined.has("%s %s" % [mine, other]):
							bad += 1
	return bad


## Plan cells with floors of different pieces on different levels.
static func crossings(p_layout: Layout) -> int:
	var owners := _occupancy(p_layout)
	var plan := {}
	for key: Vector3i in owners:
		var at := Vector2i(key.x, key.y)
		if not plan.has(at):
			plan[at] = {}
		for piece: String in owners[key]:
			plan[at][piece] = true
	var found := 0
	for at: Vector2i in plan:
		found += int((plan[at] as Dictionary).size() > 1)
	return found


# --- balconies and pillars --------------------------------------------------

## An opening in an upper floor over a lower room (2x2 cells, else 1x1), clear of
## the walls, the middle of the room and the ways from the doors to it.
static func _place_ledges(p_layout: Layout, p_type: Resource, p_rng: RandomNumberGenerator) -> void:
	var cell: float = p_type.cell_m
	for upper in p_layout.rooms:
		if upper["id"] == p_layout.entrance_id or upper["id"] == p_layout.objective_id:
			continue
		var ways: Array = []
		for c in p_layout.corridors:
			for end: String in ["a", "b"]:
				if c[end] == upper["id"]:
					var door: Vector3 = c["door_" + end]
					ways.append(Vector2(door.x, door.z))
		var found := false
		for lower in p_layout.rooms:
			if found or lower["level"] != upper["level"] - 1:
				continue
			var room: Rect2i = (upper["cells"] as Rect2i).grow(-1).intersection((lower["cells"] as Rect2i).grow(-1))
			var spots: Array = []
			for wide: int in [2, 1]:
				var of_size: Array = []
				for z in range(room.position.y, room.end.y - wide + 1):
					for x in range(room.position.x, room.end.x - wide + 1):
						of_size.append(Rect2i(x, z, wide, wide))
				RngStreams.shuffle(of_size, p_rng)
				spots.append_array(of_size)
			for spot: Rect2i in spots:
				var rect := Rect2(Vector2(spot.position) * cell, Vector2(spot.size) * cell)
				if not _clear_of_ways(rect.grow(0.8), upper["center"], ways):
					continue
				var toward: Vector2 = upper["center"] - rect.get_center()
				var gap := (0 if toward.x > 0.0 else 2) if absf(toward.x) > absf(toward.y) else (1 if toward.y > 0.0 else 3)
				p_layout.ledges.append({"upper": upper["id"], "lower": lower["id"], "cells": spot,
						"gap": gap, "hole": PackedVector2Array([rect.position, Vector2(rect.end.x, rect.position.y),
						rect.end, Vector2(rect.position.x, rect.end.y)])})
				found = true
				break


static func _clear_of_ways(p_rect: Rect2, p_center: Vector2, p_doors: Array) -> bool:
	var outline := PackedVector2Array([p_rect.position, Vector2(p_rect.end.x, p_rect.position.y), p_rect.end,
			Vector2(p_rect.position.x, p_rect.end.y)])
	if p_rect.has_point(p_center):
		return false
	for door: Vector2 in p_doors:
		for i in 4:
			if Geometry2D.segment_intersects_segment(door, p_center, outline[i], outline[(i + 1) % 4]) != null:
				return false
	return true


## Up to four pillars, two cells in from the walls of rooms 5 cells and more.
static func _place_pillars(p_layout: Layout, p_type: Resource) -> void:
	var cell: float = p_type.cell_m
	for room in p_layout.rooms:
		var cells: Rect2i = room["cells"]
		if cells.size.x < 5 or cells.size.y < 5:
			continue
		var taken := {}
		for x: int in [2, cells.size.x - 2]:
			for z: int in [2, cells.size.y - 2]:
				var vertex := cells.position + Vector2i(x, z)
				var pos := Vector2(vertex) * cell
				if not taken.has(vertex) and _pillar_ok(p_layout, room, pos):
					taken[vertex] = true
					p_layout.obstacles.append({"pos": pos, "level": room["level"], "radius": PILLAR_RADIUS_M})


## Clear of the room centre (the walk and the markers), the doors and any
## balcony above or below.
static func _pillar_ok(p_layout: Layout, p_room: Dictionary, p_pos: Vector2) -> bool:
	if p_pos.distance_to(p_room["center"]) < 1.5:
		return false
	for c in p_layout.corridors:
		for end: String in ["a", "b"]:
			if c[end] == p_room["id"]:
				var door: Vector3 = c["door_" + end]
				if p_pos.distance_to(Vector2(door.x, door.z)) < 3.0:
					return false
	for ledge in p_layout.ledges:
		if (ledge["upper"] == p_room["id"] or ledge["lower"] == p_room["id"]) \
				and Generator.inside_by(p_pos, ledge["hole"]) > -1.5:
			return false
	return true
