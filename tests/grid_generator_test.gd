extends SceneTree
## Headless tests for the plain-data grid generator. The grid type is the
## example dungeon type with the two overrides in _initialize().
## Run: godot --headless --path . --script res://tests/grid_generator_test.gd
## Optional: -- --seeds=N (seeds per difficulty, default 40) --first=S
## Prints a digest per difficulty; compare two runs to check determinism across
## processes.

const Generator := preload("res://scripts/dungeon/grid_generator.gd")
const Shared := preload("res://scripts/dungeon/level_generator.gd")
const Layout := preload("res://scripts/dungeon/level_layout.gd")
const DIFFICULTIES: Array[float] = [0.0, 0.25, 0.5, 0.75, 1.0]
## Expected rooms / path target / levels.
const EXPECTED := [[18, 150, 1], [19, 187.5, 2], [23, 225, 3], [26, 262.5, 4], [30, 300, 4]]
const FLAT_MEDIAN_M := 5.0

var passed := 0
var failed := 0
var _shown := 0
var grid: Resource


func _initialize() -> void:
	grid = load("res://resources/dungeon/example_dungeon.tres").duplicate()
	# A grid map keeps a floor of rooms, and its navmesh walk runs closer to
	# the layout estimate than a chamber map's.
	grid.chamber_room_min = 18
	grid.navmesh_factor = 0.96
	var seeds := 40
	var first := 1
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seeds="):
			seeds = int(arg.get_slice("=", 1))
		elif arg.begins_with("--first="):
			first = int(arg.get_slice("=", 1))
	if test_failure_is_explicit() != true:
		_check(false, "setup tests did not finish")
	for i in DIFFICULTIES.size():
		if _test_difficulty(i, first, seeds) != true:
			_check(false, "difficulty %.2f did not finish" % DIFFICULTIES[i])
	print("Results: %d passed, %d failed" % [passed, failed])
	quit(1 if failed > 0 else 0)


func _check(p_ok: bool, p_label: String) -> void:
	if p_ok:
		passed += 1
	else:
		failed += 1
		_shown += 1
		if _shown <= 20:
			printerr("FAIL " + p_label)


func test_failure_is_explicit() -> bool:
	var impossible: Resource = grid.duplicate()
	impossible.objective_time_s = Vector2(900, 900)
	impossible.max_attempts = 3
	var result: Dictionary = Generator.generate(1, impossible, 0.0)
	_check(result["layout"] == null and "failed" in result["error"], "impossible input fails explicitly")
	return true


func _test_difficulty(p_index: int, p_first: int, p_seeds: int) -> bool:
	var d := DIFFICULTIES[p_index]
	var expected: Array = EXPECTED[p_index]
	var target: float = expected[1]
	var levels: int = expected[2]
	var cell: float = grid.cell_m
	var digests := {}
	var total := ""
	var flat: Array[float] = []
	var sizes: Array[float] = []
	var ledged := 0
	var ledge_count := 0
	var pillars := 0
	var steepest := 0.0
	for s in range(p_first, p_first + p_seeds):
		var tag := "d=%.2f seed=%d" % [d, s]
		var result: Dictionary = Generator.generate(s, grid, d)
		var layout: Layout = result["layout"]
		if layout == null:
			_check(false, tag + " " + result["error"])
			continue
		var text := layout.serialize()
		_check(text == (Generator.generate(s, grid, d)["layout"] as Layout).serialize(), tag + " deterministic")
		var digest := text.sha256_text()
		digests[digest] = true
		total += digest

		_check(layout.rooms.size() == expected[0], tag + " room count")
		_check(layout.groups.size() == Shared.group_total(layout, grid), tag + " group count follows the floor area")
		_check(layout.level_count == levels, tag + " level count")
		var used := {}
		var rooms_ok := true
		for room in layout.rooms:
			used[room["level"]] = true
			var cells: Rect2i = room["cells"]
			sizes.append(room["size"])
			rooms_ok = rooms_ok and room["floor_y"] == room["level"] * 8.0 and room["outline"].size() == 4 \
					and cells.size.x >= 4 and cells.size.x <= 8 and cells.size.y >= 4 and cells.size.y <= 8 \
					and room["rect"] == Rect2(Vector2(cells.position) * cell, Vector2(cells.size) * cell) \
					and is_equal_approx(room["size"], sqrt((room["rect"] as Rect2).get_area() / PI)) \
					and room["size"] >= grid.chamber_radius_min_m and room["size"] <= grid.chamber_radius_max_m
		_check(used.size() == levels, tag + " every level used")
		_check(rooms_ok, tag + " rectangular rooms of 4..8 cells, radius 5-9 m, on their level")

		var straight := true
		var ends_ok := true
		var doors := {}
		for c in layout.corridors:
			var path: PackedVector3Array = c["path"]
			var along := Vector2(Generator.DIRS[c["dir"]])
			var a: Dictionary = layout.rooms[c["a"]]
			var b: Dictionary = layout.rooms[c["b"]]
			for i in range(1, path.size()):
				var step := Vector2(path[i].x - path[i - 1].x, path[i].z - path[i - 1].z)
				straight = straight and absf(step.cross(along)) < 0.001 and step.dot(along) > 0.0
				steepest = maxf(steepest, rad_to_deg(atan2(absf(path[i].y - path[i - 1].y), step.length())))
			ends_ok = ends_ok and is_equal_approx(path[0].y, a["floor_y"]) and is_equal_approx(path[-1].y, b["floor_y"]) \
					and absi(a["level"] - b["level"]) == int(c["ramp"]) \
					and absf(Shared.inside_by(Vector2(path[0].x, path[0].z), a["outline"])) < 0.001 \
					and absf(Shared.inside_by(Vector2(path[-1].x, path[-1].z), b["outline"])) < 0.001
			if not c["ramp"]:
				flat.append(c["length"])
			var cells: Rect2i = c["cells"]
			var lane := cells.position.y if c["dir"] % 2 == 0 else cells.position.x
			for end: Array in [[c["a"], c["dir"]], [c["b"], (int(c["dir"]) + 2) % 4]]:
				if not doors.has(end[0]):
					doors[end[0]] = []
				(doors[end[0]] as Array).append([end[1], lane])
		_check(straight, tag + " corridors straight along X or Z")
		_check(ends_ok, tag + " corridors end on their rooms' walls and floors; stairs join adjacent levels")
		var facing := 0
		for room: int in doors:
			for one: Array in doors[room]:
				for two: Array in doors[room]:
					facing += int(one[0] == (two[0] + 2) % 4 and absi(one[1] - two[1]) < 2)
		_check(facing == 0, tag + " no doors face each other across a room")
		_check(Generator.clearance_violations(layout) == 0, tag + " stone between unconnected spaces")
		_check((Generator.crossings(layout) > 0) or levels == 1, tag + " floors pass over each other")

		var dist: Array = Shared.walk_distances(layout)["room_dist"]
		_check(dist.max() < INF, tag + " every room walkable from the entrance")
		_check(is_equal_approx(dist[layout.objective_id], dist.max()), tag + " objective is the longest walk")
		_check(absf(layout.path_length_m - target) <= target * 0.1, tag + " path length %.1f" % layout.path_length_m)
		_check(layout.main_route[0] == layout.entrance_id and layout.main_route[-1] == layout.objective_id, tag + " route ends")

		var start := layout.player_start()
		var spawns: Array = []
		var groups_ok := true
		for group in layout.groups:
			groups_ok = groups_ok and group["size"] >= 3 and group["size"] <= 6 and group["members"].size() == group["size"] \
					and grid.archetypes.has(group["archetype"])
			spawns.append([group["anchor"], group["level"]])
			for m: Vector2 in group["members"]:
				spawns.append([m, group["level"]])
		for w in layout.wave_spawns:
			spawns.append([w["pos"], w["level"]])
		var clear := true
		var in_pillar := 0
		for spawn: Array in spawns:
			clear = clear and layout.is_spawn_allowed_on(spawn[0], spawn[1]) and (spawn[0] as Vector2).distance_to(start) > 25.0
		for spawn: Array in spawns + layout.remains.map(func(r: Dictionary) -> Array: return [r["pos"], r["level"]]):
			for o in layout.obstacles:
				in_pillar += int(o["level"] == spawn[1] and (spawn[0] as Vector2).distance_to(o["pos"]) < o["radius"] + 0.4)
		_check(clear, tag + " spawn exclusion")
		_check(groups_ok, tag + " group sizes 3-6 of the listed archetypes")
		_check(in_pillar == 0, tag + " no spawn or remains in a pillar")
		_check(not layout.wave_spawns.is_empty() and not layout.remains.is_empty(), tag + " waves and remains placed")
		pillars += layout.obstacles.size()

		var pockets := 0
		for room in layout.rooms:
			pockets += int(room["pocket"])
		_check(layout.corridors.size() >= layout.rooms.size() and pockets >= 1, tag + " loops and dead ends")

		var ledges_ok := true
		for ledge in layout.ledges:
			var upper: Dictionary = layout.rooms[ledge["upper"]]
			var lower: Dictionary = layout.rooms[ledge["lower"]]
			ledges_ok = ledges_ok and upper["level"] == lower["level"] + 1 and ledge["gap"] >= 0 and ledge["gap"] < 4 \
					and (upper["cells"] as Rect2i).grow(-1).encloses(ledge["cells"]) \
					and (lower["cells"] as Rect2i).grow(-1).encloses(ledge["cells"])
		_check(ledges_ok, tag + " balconies open over the room below")
		ledged += int(not layout.ledges.is_empty())
		ledge_count += layout.ledges.size()

	_check(digests.size() == p_seeds, "d=%.2f seeds give distinct layouts (%d/%d)" % [d, digests.size(), p_seeds])
	flat.sort()
	sizes.sort()
	var median := flat[flat.size() / 2]
	_check(absf(median - FLAT_MEDIAN_M) <= 1.0, "d=%.2f flat corridor median %.2f m" % [d, median])
	_check(steepest <= 30.0, "d=%.2f stairs <= 30 deg (%.1f)" % [d, steepest])
	print("d=%.2f levels %d: %d seeds, flat corridor m %.1f / %.1f / %.1f, room size m %.1f / %.1f / %.1f, steepest %.1f deg, pillars %.1f per map, balconies %.1f per map (%d/%d maps), digest %s"
			% [d, levels, p_seeds, flat[0], median, flat[-1], sizes[0], sizes[sizes.size() / 2], sizes[-1], steepest,
			pillars / float(p_seeds), ledge_count / float(p_seeds), ledged, p_seeds, total.sha256_text().left(12)])
	return true
