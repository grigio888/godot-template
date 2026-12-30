extends SceneTree
## Headless tests for the plain-data dungeon generator and roof geometry.
## Run: godot --headless --path . --script res://tests/dungeon_generator_test.gd
## Optional: -- --seeds=N (seeds per difficulty, default 200; roof on 10).

const Generator := preload("res://scripts/dungeon/dungeon_generator.gd")
const Layout := preload("res://scripts/dungeon/dungeon_layout.gd")
const Raster := preload("res://scripts/dungeon/terrain_raster.gd")
const Roof := preload("res://scripts/dungeon/vault_roof.gd")
const DIFFICULTIES: Array[float] = [0.0, 0.25, 0.5, 0.75, 1.0]
## Expected rooms / groups / grid / footprint / path target per difficulty.
const EXPECTED := [[10, 8, 4, 100, 150], [14, 11, 5, 120, 187.5], [17, 13, 6, 140, 225], [21, 16, 7, 160, 262.5], [24, 18, 8, 180, 300]]

var passed := 0
var failed := 0
var _shown := 0
var type: Resource


func _initialize() -> void:
	type = load("res://resources/dungeon/example_dungeon.tres")
	var seeds := 200
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--seeds="):
			seeds = int(arg.get_slice("=", 1))
	for t: String in ["test_params", "test_failure_is_explicit"]:
		if call(t) != true:
			_check(false, "%s did not finish" % t)
	for i in DIFFICULTIES.size():
		if _test_difficulty(i, seeds) != true:
			_check(false, "difficulty %.2f did not finish" % DIFFICULTIES[i])
		if _test_roof(DIFFICULTIES[i], mini(seeds, 10)) != true:
			_check(false, "roof %.2f did not finish" % DIFFICULTIES[i])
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


func test_params() -> bool:
	_check(type.params(-3.0, 5.0)["difficulty"] == 0.0, "difficulty clamps low")
	_check(type.params(7.0, 5.0)["difficulty"] == 1.0, "difficulty clamps high")
	var mid: Dictionary = type.params(0.5, 5.0)
	_check(mid["overwhelm_time_s"] == 90.0 and mid["minor_wave_size"] == 3 and mid["escape_burst"] == 25, "midpoint curve")
	for d in DIFFICULTIES:
		var p: Dictionary = type.params(d, 5.0)
		_check(p["cap_exploring"] == 40 and p["cap_escaping"] == 80, "caps fixed at d=%.2f" % d)
	return true


func test_failure_is_explicit() -> bool:
	var impossible: Resource = type.duplicate()
	impossible.objective_time_s = Vector2(400, 400)
	impossible.max_attempts = 5
	var result: Dictionary = Generator.generate(1, impossible, 0.0)
	_check(result["layout"] == null and "failed" in result["error"], "impossible input fails explicitly")
	return true


func _test_difficulty(p_index: int, p_seeds: int) -> bool:
	var d := DIFFICULTIES[p_index]
	var expected: Array = EXPECTED[p_index]
	var attempts: Array[int] = []
	var lengths: Array[float] = []
	var digests := {}
	var errors := 0
	var min_start := INF
	var started := Time.get_ticks_msec()
	var slowest := 0
	for s in p_seeds:
		var tag := "d=%.2f seed=%d" % [d, s]
		var before := Time.get_ticks_msec()
		var result: Dictionary = Generator.generate(s, type, d)
		slowest = maxi(slowest, Time.get_ticks_msec() - before)
		var layout: Layout = result["layout"]
		if layout == null:
			errors += 1
			_check(false, tag + " " + result["error"])
			continue
		var text := layout.serialize()
		_check(text == (Generator.generate(s, type, d)["layout"] as Layout).serialize(), tag + " deterministic")
		digests[text.sha256_text()] = true
		attempts.append(layout.attempt + 1)
		lengths.append(layout.path_length_m / expected[4])
		_check(layout.rooms.size() == expected[0], tag + " room count")
		_check(layout.groups.size() == expected[1], tag + " group count")
		_check(layout.params["grid"] == expected[2] and is_equal_approx(layout.params["footprint_m"], expected[3]), tag + " grid/footprint")

		var adjacent := true
		var reached := {layout.entrance_id: true}
		var frontier: Array = [layout.entrance_id]
		while not frontier.is_empty():
			var id: int = frontier.pop_back()
			for c in layout.corridors:
				for pair in [[c["a"], c["b"]], [c["b"], c["a"]]]:
					if pair[0] == id and not reached.has(pair[1]):
						reached[pair[1]] = true
						frontier.append(pair[1])
		for c in layout.corridors:
			var delta: Vector2i = layout.rooms[c["a"]]["cell"] - layout.rooms[c["b"]]["cell"]
			adjacent = adjacent and absi(delta.x) + absi(delta.y) == 1
		_check(reached.size() == layout.rooms.size(), tag + " all reachable")
		_check(adjacent, tag + " orthogonal edges only")

		var footprint := Rect2(Vector2.ZERO, Vector2.ONE * expected[3])
		var rooms_ok := true
		for a in layout.rooms:
			var r: Rect2 = a["rect"]
			rooms_ok = rooms_ok and footprint.encloses(r) and r.size.x >= 13 and r.size.x <= 17 and r.size.y >= 13 and r.size.y <= 17
			for b in layout.rooms:
				if a["id"] < b["id"]:
					rooms_ok = rooms_ok and not r.grow(1.0).intersects(b["rect"])
		_check(rooms_ok, tag + " room size, bounds, no overlap")

		var loops := layout.corridors.size() - (layout.rooms.size() - 1)
		var pockets := 0
		for room in layout.rooms:
			pockets += int(room["pocket"])
		_check(loops >= 1, tag + " has loops")
		_check(pockets >= 1, tag + " has dead ends")

		var dist: Array = Generator.walk_distances(layout)["room_dist"]
		_check(is_equal_approx(dist[layout.objective_id], dist.max()), tag + " objective farthest")
		_check(absf(layout.path_length_m - expected[4]) <= expected[4] * 0.1 + 0.001, tag + " path length %.1f" % layout.path_length_m)
		_check(layout.main_route[0] == layout.entrance_id and layout.main_route[-1] == layout.objective_id, tag + " route ends")

		var entrance := layout.extraction_rect()
		var start := layout.player_start()
		var spawn_ok := true
		var sizes_ok := true
		var on_floor := true
		for group in layout.groups:
			var points: Array = [group["anchor"]]
			points.append_array(group["members"])
			sizes_ok = sizes_ok and group["size"] >= 3 and group["size"] <= 6 and group["members"].size() == group["size"]
			for p: Vector2 in points:
				spawn_ok = spawn_ok and not entrance.has_point(p) and p.distance_to(start) > 25.0
				min_start = minf(min_start, p.distance_to(start))
				on_floor = on_floor and _on_floor(layout, p)
		for w in layout.wave_spawns:
			spawn_ok = spawn_ok and not entrance.has_point(w["pos"])
			on_floor = on_floor and _on_floor(layout, w["pos"])
		_check(spawn_ok, tag + " spawn exclusion")
		_check(sizes_ok, tag + " group sizes 3-6")
		_check(on_floor, tag + " spawns on floor")
		_check(not layout.wave_spawns.is_empty(), tag + " has wave spawns")
		var where := {}
		for r in layout.remains:
			where[r["where"]] = true
		_check(where.has("pocket") and (where.has("route") or layout.main_route.size() <= 2), tag + " remains on route and pockets")

	_check(digests.size() == p_seeds, "d=%.2f seeds give distinct layouts (%d/%d)" % [d, digests.size(), p_seeds])
	attempts.sort()
	lengths.sort()
	print("d=%.2f: %d seeds, %d errors, attempts median %d max %d, path/target %.3f..%.3f, min spawn-start %.2f m, %.1f ms/generation (slowest %d ms)"
			% [d, p_seeds, errors, attempts[attempts.size() / 2], attempts[-1], lengths[0], lengths[-1], min_start,
			(Time.get_ticks_msec() - started) / float(p_seeds * 2), slowest])
	return true


## Roof arrays: determinism, clearance, sealed rim; plus corridor clear width.
func _test_roof(p_difficulty: float, p_seeds: int) -> bool:
	var min_clearance := INF
	var max_height := 0.0
	var max_rim_gap := -INF
	for s in p_seeds:
		var tag := "roof d=%.2f seed=%d" % [p_difficulty, s]
		var layout: Layout = Generator.generate(s, type, p_difficulty)["layout"]
		var raster: Raster = Raster.build(layout, type)
		var roof := Roof.build(layout, type, raster)
		var again := Roof.build(layout, type, Raster.build(layout, type))
		var same: bool = roof["chunks"].size() == again["chunks"].size()
		for i in roof["chunks"].size():
			same = same and roof["chunks"][i]["vertices"] == again["chunks"][i]["vertices"] and roof["chunks"][i]["indices"] == again["chunks"][i]["indices"]
		_check(same, tag + " identical vertices")

		# Walkable points: every floor vertex and floor cell centre is covered.
		var heights: PackedFloat32Array = roof["heights"]
		var n := raster.count
		var covered := true
		for j in range(1, n - 1):
			for i in range(1, n - 1):
				if not raster.is_open(i, j):
					continue
				var h := heights[j * n + i]
				covered = covered and not is_nan(h)
				min_clearance = minf(min_clearance, h)
				max_height = maxf(max_height, h)
				if raster.is_open(i + 1, j) and raster.is_open(i, j + 1) and raster.is_open(i + 1, j + 1):
					var centre := (h + heights[j * n + i + 1] + heights[(j + 1) * n + i] + heights[(j + 1) * n + i + 1]) * 0.25
					covered = covered and not is_nan(centre)
					min_clearance = minf(min_clearance, centre)
		_check(covered, tag + " covers all floor")

		# Boundary edges of the whole mesh (chunk seams cancel out).
		var edges := {}
		for chunk: Dictionary in roof["chunks"]:
			var v: PackedVector3Array = chunk["vertices"]
			var idx: PackedInt32Array = chunk["indices"]
			for t in range(0, idx.size(), 3):
				for e in 3:
					var a := v[idx[t + e]]
					var b := v[idx[t + (e + 1) % 3]]
					var key := [a, b] if a < b else [b, a]
					edges[key] = edges.get(key, 0) + 1
		var boundary := 0
		var sealed := true
		for key: Array in edges:
			if edges[key] != 1:
				continue
			boundary += 1
			for f: float in [0.0, 0.25, 0.5, 0.75, 1.0]:
				var p: Vector3 = (key[0] as Vector3).lerp(key[1], f)
				var gap := p.y - _lowest_terrain(raster, Vector2(p.x, p.z))
				max_rim_gap = maxf(max_rim_gap, gap)
				sealed = sealed and gap < 0.0
		_check(boundary > 0 and sealed, tag + " every boundary edge below terrain")

		# Corridors are flat across their full 4 m width.
		var width_ok := true
		for c in layout.corridors:
			var mid: Vector2 = ((c["portal_a"] as Vector2) + c["portal_b"]) * 0.5
			var side := (c["to"] as Vector2 - c["from"] as Vector2).normalized().orthogonal()
			for offset: float in [-2.0, -1.0, 0.0, 1.0, 2.0]:
				var q := (mid + side * offset - raster.origin) / raster.spacing
				width_ok = width_ok and raster.is_open(roundi(q.x), roundi(q.y))
			for offset: float in [-3.0, 3.0]:
				var q := (mid + side * offset - raster.origin) / raster.spacing
				width_ok = width_ok and not raster.is_open(roundi(q.x), roundi(q.y))
		_check(width_ok, tag + " corridor width 4 m")
	_check(min_clearance >= 4.5 - 0.0001, "roof d=%.2f clearance %.3f" % [p_difficulty, min_clearance])
	print("roof d=%.2f: %d seeds, floor clearance %.2f..%.2f m, worst rim-minus-terrain %.2f m" % [p_difficulty, p_seeds, min_clearance, max_height, max_rim_gap])
	return true


## Lower of the two possible triangulations of the terrain cell under p_pos.
func _lowest_terrain(p_raster: Raster, p_pos: Vector2) -> float:
	var q := (p_pos - p_raster.origin) / p_raster.spacing
	var i := mini(floori(q.x), p_raster.count - 2)
	var j := mini(floori(q.y), p_raster.count - 2)
	var f := q - Vector2(i, j)
	var n := p_raster.count
	var a := p_raster.heights[j * n + i]
	var b := p_raster.heights[j * n + i + 1]
	var c := p_raster.heights[(j + 1) * n + i]
	var d := p_raster.heights[(j + 1) * n + i + 1]
	var one := a + (b - a) * f.x + (c - a) * f.y if f.x + f.y <= 1.0 else d + (c - d) * (1.0 - f.x) + (b - d) * (1.0 - f.y)
	var two := a + (b - a) * f.x + (d - b) * f.y if f.x >= f.y else a + (d - c) * f.x + (c - a) * f.y
	return minf(one, two)


func _on_floor(p_layout: Layout, p_pos: Vector2) -> bool:
	for room in p_layout.rooms:
		if (room["rect"] as Rect2).has_point(p_pos):
			return true
	for c in p_layout.corridors:
		if Geometry2D.get_closest_point_to_segment(p_pos, c["from"], c["to"]).distance_to(p_pos) <= c["width"] * 0.5:
			return true
	return false
