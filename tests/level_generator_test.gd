extends SceneTree
## Headless tests for the plain-data multi-level dungeon generator.
## Run: godot --headless --path . --script res://tests/level_generator_test.gd
## Optional: -- --seeds=N (seeds per difficulty, default 40) --first=S
## Prints a digest per difficulty; compare two runs to check determinism across
## processes.

const Generator := preload("res://scripts/dungeon/level_generator.gd")
const Layout := preload("res://scripts/dungeon/level_layout.gd")
const DIFFICULTIES: Array[float] = [0.0, 0.25, 0.5, 0.75, 1.0]
## Expected rooms / path target / levels.
const EXPECTED := [[15, 150, 1], [19, 187.5, 2], [23, 225, 3], [26, 262.5, 4], [30, 300, 4]]
## Median length of flat corridors, door to door; checked within 1 m.
const FLAT_MEDIAN_M := 5.0

var passed := 0
var failed := 0
var _shown := 0
var type: Resource


func _initialize() -> void:
	type = load("res://resources/dungeon/example_dungeon.tres")
	var seeds := 40
	var first := 0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seeds="):
			seeds = int(arg.get_slice("=", 1))
		elif arg.begins_with("--first="):
			first = int(arg.get_slice("=", 1))
	for t: String in ["test_levels", "test_failure_is_explicit"]:
		if call(t) != true:
			_check(false, "%s did not finish" % t)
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


func test_levels() -> bool:
	for pair: Array in [[0.0, 1], [0.249, 1], [0.25, 2], [0.499, 2], [0.5, 3], [0.749, 3], [0.75, 4], [1.0, 4], [9.0, 4]]:
		_check(type.level_count(pair[0]) == pair[1], "levels at d=%.3f" % pair[0])
	return true


func test_failure_is_explicit() -> bool:
	var impossible: Resource = type.duplicate()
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
	var attempts: Array[int] = []
	var lengths: Array[float] = []
	var digests := {}
	var total := ""
	var min_start := INF
	var steepest := 0.0
	var ramps := 0
	var ledged := 0
	var ledge_count := 0
	var crossing_min := 1000000
	var elapsed := 0
	var slowest := 0
	var flat: Array[float] = []
	var sizes_seen: Array[float] = []
	for s in range(p_first, p_first + p_seeds):
		var tag := "d=%.2f seed=%d" % [d, s]
		var before := Time.get_ticks_msec()
		var result: Dictionary = Generator.generate(s, type, d)
		var took := Time.get_ticks_msec() - before
		elapsed += took
		slowest = maxi(slowest, took)
		var layout: Layout = result["layout"]
		if layout == null:
			_check(false, tag + " " + result["error"])
			continue
		var text := layout.serialize()
		_check(text == (Generator.generate(s, type, d)["layout"] as Layout).serialize(), tag + " deterministic")
		var digest := text.sha256_text()
		digests[digest] = true
		total += digest
		attempts.append(layout.attempt + 1)
		lengths.append(layout.path_length_m / target)

		_check(layout.rooms.size() == expected[0], tag + " room count")
		_check(layout.groups.size() == Generator.group_total(layout, type), tag + " group count follows the floor area")
		_check(layout.level_count == levels, tag + " level count")
		var used := {}
		var chambers := true
		for room in layout.rooms:
			used[room["level"]] = true
			var low := INF
			var high := 0.0
			for p: Vector2 in room["outline"]:
				var r := p.distance_to(room["center"])
				low = minf(low, r)
				high = maxf(high, r)
			sizes_seen.append(room["size"])
			chambers = chambers and room["floor_y"] == room["level"] * 8.0 and room["size"] >= 5.0 and room["size"] <= 9.0 \
					and low >= 0.6 * room["size"] and high <= 1.45 * room["size"] \
					and high - low > 0.5 and not Geometry2D.triangulate_polygon(room["outline"]).is_empty()
		_check(used.size() == levels, tag + " every level used")
		_check(chambers, tag + " irregular simple chambers on their level")

		var winding := true
		var wide := true
		var ramps_ok := true
		for c in layout.corridors:
			var path: PackedVector3Array = c["path"]
			var line := PackedVector2Array()
			for p in path:
				line.append(Vector2(p.x, p.z))
			winding = winding and Generator.wind_amplitude(line) >= 1.5 and Generator.bend_radius(line) >= 3.0
			wide = wide and c["width"] - 2.0 * 0.5 >= 3.5
			var a: Dictionary = layout.rooms[c["a"]]
			var b: Dictionary = layout.rooms[c["b"]]
			ramps_ok = ramps_ok and is_equal_approx(path[0].y, a["floor_y"]) and is_equal_approx(path[-1].y, b["floor_y"])
			ramps_ok = ramps_ok and absi(a["level"] - b["level"]) == int(c["ramp"])
			for i in range(1, path.size()):
				var run := line[i - 1].distance_to(line[i])
				var slope := rad_to_deg(atan2(absf(path[i].y - path[i - 1].y), run))
				steepest = maxf(steepest, slope)
			ramps += int(c["ramp"])
			if not c["ramp"]:
				flat.append(c["length"])
		_check(winding, tag + " every corridor winds, no tight bends")
		_check(wide, tag + " clear width >= 3.5 m")
		_check(ramps_ok, tag + " corridor ends on their floors; ramps join adjacent levels")
		_check(Generator.clearance_violations(layout, type.rock_gap_m) == 0, tag + " rock between unconnected spaces")
		var crossed := Generator.crossings(layout)
		crossing_min = mini(crossing_min, crossed)
		_check((crossed > 0) == (levels > 1), tag + " crossings only and always with stacked levels")

		var dist: Array = Generator.walk_distances(layout)["room_dist"]
		var all_finite := true
		for value: float in dist:
			all_finite = all_finite and value < INF
		_check(all_finite, tag + " every room walkable from the entrance")
		_check(is_equal_approx(dist[layout.objective_id], dist.max()), tag + " objective is the longest walk")
		_check(is_equal_approx(layout.path_length_m, dist[layout.objective_id])
				and absf(layout.path_length_m - target) <= target * 0.1, tag + " path length %.1f" % layout.path_length_m)
		_check(layout.main_route[0] == layout.entrance_id and layout.main_route[-1] == layout.objective_id, tag + " route ends")

		var start := layout.player_start()
		var spawns: Array = []
		var sizes := true
		for group in layout.groups:
			sizes = sizes and group["size"] >= 3 and group["size"] <= 6 and group["members"].size() == group["size"]
			spawns.append([group["anchor"], group["level"]])
			for m: Vector2 in group["members"]:
				spawns.append([m, group["level"]])
		for w in layout.wave_spawns:
			spawns.append([w["pos"], w["level"]])
		var clear := true
		var on_floor := true
		for spawn: Array in spawns:
			clear = clear and layout.is_spawn_allowed_on(spawn[0], spawn[1]) and (spawn[0] as Vector2).distance_to(start) > 25.0
			min_start = minf(min_start, (spawn[0] as Vector2).distance_to(start))
			on_floor = on_floor and _on_floor(layout, spawn[0], spawn[1])
		for remain in layout.remains:
			on_floor = on_floor and _on_floor(layout, remain["pos"], remain["level"])
		_check(clear, tag + " spawn exclusion")
		_check(sizes, tag + " group sizes 3-6")
		_check(on_floor, tag + " spawns and remains on their floor, off ledges")
		_check(not layout.wave_spawns.is_empty() and not layout.remains.is_empty(), tag + " waves and remains placed")

		var pockets := 0
		for room in layout.rooms:
			pockets += int(room["pocket"])
		_check(layout.corridors.size() >= layout.rooms.size() and pockets >= 1, tag + " loops and dead ends")

		var ledges_ok := true
		for ledge in layout.ledges:
			var upper: Dictionary = layout.rooms[ledge["upper"]]
			var lower: Dictionary = layout.rooms[ledge["lower"]]
			ledges_ok = ledges_ok and upper["level"] == lower["level"] + 1
			for p: Vector2 in ledge["hole"]:
				ledges_ok = ledges_ok and Geometry2D.is_point_in_polygon(p, upper["outline"]) \
						and Geometry2D.is_point_in_polygon(p, lower["outline"])
		_check(ledges_ok, tag + " ledges open over the room below")
		ledged += int(not layout.ledges.is_empty())
		ledge_count += layout.ledges.size()

	_check(digests.size() == p_seeds, "d=%.2f seeds give distinct layouts (%d/%d)" % [d, digests.size(), p_seeds])
	attempts.sort()
	lengths.sort()
	flat.sort()
	sizes_seen.sort()
	var median := flat[flat.size() / 2]
	_check(absf(median - FLAT_MEDIAN_M) <= 1.0, "d=%.2f flat corridor median %.2f m" % [d, median])
	print("d=%.2f flat corridor m %.1f / %.1f / %.1f (min median max), room size m %.1f / %.1f / %.1f" % [d, flat[0], median,
			flat[-1], sizes_seen[0], sizes_seen[sizes_seen.size() / 2], sizes_seen[-1]])
	print("d=%.2f levels %d: %d seeds, attempts median %d max %d, path/target %.3f..%.3f, min spawn-start %.2f m, ramps %.1f per map, steepest centre line %.1f deg, min crossing pieces %d, ledges %.1f per map (%d/%d maps), mean %d ms, slowest %d ms, digest %s"
			% [d, levels, p_seeds, attempts[attempts.size() / 2], attempts[-1], lengths[0], lengths[-1], min_start,
			ramps / float(p_seeds), steepest, crossing_min, ledge_count / float(p_seeds), ledged, p_seeds, elapsed / p_seeds, slowest, total.sha256_text().left(12)])
	_check(steepest <= 30.0, "d=%.2f ramps <= 30 deg (%.1f)" % [d, steepest])
	return true


func _on_floor(p_layout: Layout, p_pos: Vector2, p_level: int) -> bool:
	for ledge in p_layout.ledges:
		if p_layout.rooms[ledge["upper"]]["level"] == p_level and Geometry2D.is_point_in_polygon(p_pos, ledge["hole"]):
			return false
	for room in p_layout.rooms:
		if room["level"] == p_level and Geometry2D.is_point_in_polygon(p_pos, room["outline"]):
			return true
	for c in p_layout.corridors:
		if c["ramp"] or p_layout.rooms[c["a"]]["level"] != p_level:
			continue
		var path: PackedVector3Array = c["path"]
		for i in path.size() - 1:
			var near := Geometry2D.get_closest_point_to_segment(p_pos, Vector2(path[i].x, path[i].z), Vector2(path[i + 1].x, path[i + 1].z))
			if near.distance_to(p_pos) <= c["width"] * 0.5:
				return true
	return false
