extends SceneTree
## Headless smoke test for scenes/level_root.tscn (multi-level dungeon): sealing,
## clearances, navigation, markers, stubs, rocks, camera, ledge drops,
## containment and a scripted walk of the objective route. A scene whose builder
## is grid_builder.gd gets the grid checks.
## Run: godot --headless --fixed-fps 60 --path . --script res://tests/level_smoke.gd
## Optional: -- --seed=N --difficulty=F --scene=NAME (a file in the scenes folder,
## without .tscn)

var scene_path := "res://scenes/level_root.tscn"
var grid := false
const Generator := preload("res://scripts/dungeon/level_generator.gd")
const GridGenerator := preload("res://scripts/dungeon/grid_generator.gd")
const GridBuilder := preload("res://scripts/dungeon/grid_builder.gd")
const Rocks := preload("res://scripts/dungeon/rock_dressing.gd")

var passed := 0
var failed := 0
var level: Node3D
var player: CharacterBody3D
var space: PhysicsDirectSpaceState3D
var layout: RefCounted
var builder: Node3D


func _initialize() -> void:
	var args := {"seed": 1, "difficulty": 0.5}
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=")
		if parts[0] == "scene":
			scene_path = "res://scenes/%s.tscn" % parts[1]
		else:
			args[parts[0]] = float(parts[1])
	await process_frame
	level = load(scene_path).instantiate()
	level.seed = int(args["seed"])
	level.difficulty = args["difficulty"]
	root.add_child(level)
	player = level.get_node("Player")
	grid = level.builder != null and level.builder.get_script() == GridBuilder
	await _synced()
	if await _run() != true:
		_check(false, "test run did not finish (runtime error?)")
	print("Results: %d passed, %d failed" % [passed, failed])
	level.queue_free()
	await process_frame
	await process_frame
	quit(1 if failed > 0 else 0)


func _check(p_ok: bool, p_label: String) -> void:
	if p_ok:
		passed += 1
		print("  ok   " + p_label)
	else:
		failed += 1
		printerr("  FAIL " + p_label)


func _synced() -> void:
	layout = level.layout
	builder = level.builder
	space = level.get_world_3d().direct_space_state
	var map: RID = level.get_world_3d().navigation_map
	for frame in 600:
		await physics_frame
		var there := NavigationServer3D.map_get_iteration_id(map) > 0
		for room: int in [layout.entrance_id, layout.objective_id]:
			var at: Vector3 = layout.room_position(room)
			there = there and NavigationServer3D.map_get_closest_point(map, at).distance_to(at) < 1.0
		if there:
			break
	for i in 20:
		await physics_frame


func _run() -> bool:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	print("  info seed %d, difficulty %.2f: %d levels, %d rooms, %d ledges" % [layout.seed_value,
			layout.params["difficulty"], layout.level_count, layout.rooms.size(), layout.ledges.size()])
	_check(layout != null and builder != null and level.last_error.is_empty(), "level generated")
	_check(level.terrain == null and level.find_children("*", "Terrain3D", true, false).is_empty(), "no Terrain3D in the level")
	_check(player.get_parent() == level, "player is a direct child")
	_check(builder.open_loops == 0, "wall outlines all close")
	_check((GridGenerator.clearance_violations(layout) if grid
			else Generator.clearance_violations(layout, 1.5)) == 0, "unconnected pieces keep rock between them")
	var torch: OmniLight3D = player.get_node("torch")
	_check(is_equal_approx(torch.omni_range, 9.0), "torch range 9 m")

	# Points to stand on: floor triangles the capsule fits over (ramps included).
	var floor_faces: PackedVector3Array = builder.faces["floor"] + builder.faces.get("ramp", PackedVector3Array())
	var points: Array[Vector3] = []
	var ramp_points: Array[Vector3] = []
	var steepest := 0.0
	for t in range(0, floor_faces.size(), 3):
		var c := (floor_faces[t] + floor_faces[t + 1] + floor_faces[t + 2]) / 3.0
		if not _standable(c):
			continue
		var n := (floor_faces[t + 1] - floor_faces[t]).cross(floor_faces[t + 2] - floor_faces[t]).normalized()
		var slope := rad_to_deg(acos(clampf(absf(n.y), 0.0, 1.0)))
		steepest = maxf(steepest, slope)
		points.append(c)
		if slope > 10.0:
			ramp_points.append(c)
	# Grid floors are whole cells: far fewer triangles than the rock floor.
	_check(points.size() > (500 if grid else 1000), "%d standable floor points, %d on ramps" % [points.size(), ramp_points.size()])
	_check(steepest <= 30.0, "steepest standable floor triangle %.1f deg" % steepest)

	# Sealed: from inside, every ray meets the front of a surface.
	var escaped := 0
	var backs := 0
	const RAYS := 30000
	for k in RAYS:
		var origin := points[rng.randi_range(0, points.size() - 1)] + Vector3.UP * rng.randf_range(0.3, 4.0)
		var lift := rng.randf_range(-0.2, 0.2) if k % 2 == 0 else rng.randf_range(-1.5, 1.5)
		var yaw := rng.randf() * TAU
		var to := origin + Vector3(cos(yaw), lift, sin(yaw)).normalized() * 400.0
		var any := _ray(origin, to, true)
		if any.is_empty():
			escaped += 1
			if escaped <= 5:
				print("    escaped from %s to %s" % [origin, to])
			continue
		var front := _ray(origin, to, false)
		if front.is_empty() or (front["position"] as Vector3).distance_to(any["position"]) > 0.02:
			backs += 1
			if backs <= 5:
				print("    back face at %s from %s" % [any["position"], origin])
	_check(escaped == 0, "no holes: %d of %d rays left the level" % [escaped, RAYS])
	_check(backs == 0, "no surface seen from behind: %d of %d rays" % [backs, RAYS])

	var lowest := INF
	for k in 4000:
		var p := points[rng.randi_range(0, points.size() - 1)]
		var up := _ray(p + Vector3.UP * 0.2, p + Vector3.UP * 60.0, true)
		lowest = minf(lowest, up["position"].y - p.y if not up.is_empty() else -1.0)
	_check(lowest >= 4.4, "ceiling at least 4.4 m over the floor (min %.2f)" % lowest)

	var narrowest := INF
	var where := Vector3.ZERO
	for corridor: Dictionary in layout.corridors:
		var path: PackedVector3Array = corridor["path"]
		for i in range(1, path.size() - 1):
			var along := path[i + 1] - path[i - 1]
			var side := Vector3(-along.z, 0.0, along.x).normalized()
			for h: float in [0.6, 1.0, 1.7, 2.0]:
				var centre := path[i] + Vector3.UP * h
				var width := 0.0
				for way: float in [-1.0, 1.0]:
					var hit := _ray(centre, centre + side * way * 60.0, true)
					width += centre.distance_to(hit["position"]) if not hit.is_empty() else 60.0
				if width < narrowest:
					narrowest = width
					where = centre
	_check(narrowest >= 3.499, "corridor clear width >= 3.5 m (min %.2f at %s)" % [narrowest, where])

	_check_dressing()
	if not grid:
		_check_rocks()

	# Navigation.
	var mesh: NavigationMesh = builder.nav_region.navigation_mesh
	var map: RID = level.get_world_3d().navigation_map
	_check(mesh.get_polygon_count() > 0, "navmesh baked (%d polygons)" % mesh.get_polygon_count())
	var grounded := 0
	for v: Vector3 in mesh.get_vertices():
		if _ray(v + Vector3.UP * 0.3, v + Vector3.DOWN * 1.0, true).is_empty():
			grounded += 1
	_check(grounded == 0, "every navmesh vertex has floor under it (%d without)" % grounded)
	var start: Vector3 = layout.room_position(layout.entrance_id)
	var goal: Vector3 = layout.room_position(layout.objective_id)
	var unreachable := 0
	var longest := 0.0
	for room in layout.rooms.size():
		var to: Vector3 = layout.room_position(room)
		var path := NavigationServer3D.map_get_path(map, start, to, true)
		if path.is_empty() or path[-1].distance_to(to) > 1.0:
			unreachable += 1
		longest = maxf(longest, _length(path))
	_check(unreachable == 0, "all %d rooms on the navmesh from the entrance (%d not)" % [layout.rooms.size(), unreachable])
	var out := NavigationServer3D.map_get_path(map, start, goal, true)
	var back := NavigationServer3D.map_get_path(map, goal, start, true)
	_check(not out.is_empty() and out[-1].distance_to(goal) < 1.0, "path entrance -> objective")
	_check(not back.is_empty() and back[-1].distance_to(start) < 1.0, "path objective -> extraction")
	var target: float = layout.params["path_target_m"]
	_check(absf(_length(out) - target) <= target * 0.1, "navmesh walk %.1f m vs target %.0f m" % [_length(out), target])
	_check(_length(out) >= longest - 0.5, "objective is the longest walk (%.1f of %.1f m)" % [_length(out), longest])

	# Scripted walk of the route with real key input.
	var frames := await _walk(out)
	var seconds := frames / float(Engine.physics_ticks_per_second)
	_check(player.global_position.distance_to(goal) < 2.0, "player walked to the objective, ends at %s" % player.global_position)
	_check(absf(seconds - layout.params["objective_time_s"]) <= layout.params["objective_time_s"] * 0.1,
			"walk time %.1f s vs curve %.1f s" % [seconds, layout.params["objective_time_s"]])
	await _walk(back)
	_check(player.global_position.distance_to(start) < 2.0, "player walked back to the extraction")

	await _check_drops()
	await _check_camera(points, ramp_points, rng)
	await _check_containment(rng)

	# Same inputs, same level.
	var old: String = layout.serialize()
	var old_walls := _geometry()
	var old_rocks := _rock_signature()
	var usec := Time.get_ticks_usec()
	level.regenerate()
	print("  info rebuild %.0f ms: %s" % [(Time.get_ticks_usec() - usec) / 1000.0, level.builder.timings])
	await _synced()
	_check(layout.serialize() == old and _geometry() == old_walls and _rock_signature() == old_rocks,
			"same seed: identical layout, walls and rocks")
	_key(KEY_R, true)
	_key(KEY_R, false)
	await _synced()
	_check(layout.serialize() != old and level.last_error.is_empty(), "R builds a new level")
	var at: Vector3 = layout.room_position(layout.entrance_id)
	_check(player.global_position.distance_to(at) < 0.5, "player stands at the new entrance (%s)" % player.global_position)
	return true


func _check_dressing() -> void:
	var height: float = layout.level_height_m
	var stubs: Node = builder.get_node("Stubs")
	_check(stubs.get_child_count() == layout.member_count(), "stub count %d == members" % layout.member_count())
	var shared := {}
	var floating := 0
	var in_wall := 0
	var near := INF
	var start: Vector2 = layout.player_start()
	var entrance: Dictionary = layout.rooms[layout.entrance_id]
	var inside_entrance := 0
	for stub: Node3D in stubs.get_children():
		var mesh: MeshInstance3D = stub.get_child(0)
		shared[mesh.mesh] = true
		var foot := stub.position - Vector3.UP * (mesh.mesh as BoxMesh).size.y * 0.5
		var hit := _ray(foot + Vector3.UP * 0.3, foot + Vector3.DOWN * 0.3, false)
		if hit.is_empty() or absf(hit["position"].y - foot.y) > 0.05:
			floating += 1
		if builder.front_distance(foot + Vector3.UP, foot.y) < 0.4:
			in_wall += 1
	_check(shared.size() <= 3, "stubs share meshes (%d)" % shared.size())
	_check(floating == 0 and in_wall == 0, "stubs stand on their floor, clear of walls (%d floating, %d in a wall)" % [floating, in_wall])
	for group: Dictionary in layout.groups:
		for member: Vector2 in group["members"]:
			near = minf(near, member.distance_to(start))
			if group["level"] == entrance["level"] and Geometry2D.is_point_in_polygon(member, entrance["outline"]):
				inside_entrance += 1
	for spawn: Dictionary in layout.wave_spawns:
		near = minf(near, (spawn["pos"] as Vector2).distance_to(start))
		if spawn["level"] == entrance["level"] and Geometry2D.is_point_in_polygon(spawn["pos"], entrance["outline"]):
			inside_entrance += 1
	_check(near >= 25.0 and inside_entrance == 0, "no spawn in the entrance room or within 25 m (closest %.2f m)" % near)

	var markers: Node = builder.get_node("Markers")
	var expected: int = 2 + layout.groups.size() + layout.wave_spawns.size() + layout.remains.size()
	_check(markers.get_child_count() == expected, "%d markers" % expected)
	var off := 0
	var levels := {}
	for marker: Marker3D in markers.get_children():
		var at := marker.position
		levels[roundi(at.y / height)] = true
		var hit := _ray(at + Vector3.UP * 0.3, at + Vector3.DOWN * 0.3, false)
		if hit.is_empty() or absf(hit["position"].y - at.y) > 0.05 or builder.front_distance(at + Vector3.UP, at.y) < 0.4:
			off += 1
			print("    marker %s at %s" % [marker.name, at])
	_check(off == 0, "every marker on its floor, clear of walls (%d levels)" % levels.size())


## Rocks keep the protrusion limits against the surface of their own floor.
func _check_rocks() -> void:
	var rocks: Node = builder.get_node("Rocks")
	var meshes := Rocks._load_meshes()
	var full := {}
	var worst_low := 0.0
	var worst_high := 0.0
	var worst_rubble := 0.0
	var worst_roof := 0.0
	var reach_in := -INF
	var lip := 0.0
	var collar := 0.0
	var counts := {}
	for item: Dictionary in rocks.get_meta("items"):
		var key: String = item["mesh"]
		counts[item["group"]] = counts.get(item["group"], 0) + 1
		if not full.has(key):
			full[key] = Rocks._unique_vertices(meshes[key + "_LOD0"])
		var floor_y: float = item["floor"]
		for p: Vector3 in (item["transform"] as Transform3D) * (full[key] as PackedVector3Array):
			if item["group"] == "Rim":
				# Visual only, so it must stay a low lip or a short collar and
				# never reach into the hole the player drops through.
				var at := Vector2(p.x, p.z)
				reach_in = maxf(reach_in, Generator.inside_by(at, layout.ledges[item["ledge"]]["hole"]))
				if item["top"]:
					lip = maxf(lip, p.y - builder.ground_at(at, floor_y))
				else:
					collar = maxf(collar, builder.ceiling_at(at, floor_y) - p.y)
			elif item["group"] == "Roof":
				var roof: float = builder.ceiling_near(Vector2(p.x, p.z), floor_y)
				if not is_nan(roof):
					worst_roof = maxf(worst_roof, roof - p.y)
			elif p.y > floor_y:
				var depth: float = builder.front_distance(p, floor_y)
				if item["group"] == "Rubble":
					worst_rubble = maxf(worst_rubble, depth)
				elif p.y - floor_y < Rocks.HIGH_FROM_Y:
					worst_low = maxf(worst_low, depth)
				else:
					worst_high = maxf(worst_high, depth)
	print("  info rocks %s" % counts)
	_check(worst_low <= Rocks.PROTRUDE_LOW_M + 0.011 and worst_high <= Rocks.PROTRUDE_HIGH_M + 0.011,
			"wall rocks stick out %.3f m low, %.3f m high" % [worst_low, worst_high])
	_check(worst_rubble <= Rocks.PROTRUDE_RUBBLE_M + 0.011, "rubble sticks out %.3f m" % worst_rubble)
	# Seated on the support vertices only, so allow a little between them.
	_check(worst_roof <= Rocks.DROP_ROOF_M + 0.1, "roof rocks hang %.3f m" % worst_roof)
	_check(layout.ledges.is_empty() or (reach_in <= Rocks.RIM_OVERHANG_M and lip <= Rocks.RIM_HEIGHT_M + 0.05
			and collar <= Rocks.DROP_ROOF_M + 0.1),
			"ledge rim: %.3f m into the hole, %.3f m above the floor, %.3f m below the ceiling" % [reach_in, lip, collar])


func _rock_signature() -> int:
	var signature: Array = []
	for item: Dictionary in builder.get_node("Rocks").get_meta("items"):
		signature.append(item["transform"])
	return hash(signature)


## Walks into every ledge opening from the sides of its upper room.
func _check_drops() -> void:
	var rig: Node3D = player.get_node("CameraManager")
	var tried := 0
	var landed := 0
	for ledge: Dictionary in layout.ledges:
		var hole: PackedVector2Array = ledge["hole"]
		var pit := Vector2.ZERO
		for p in hole:
			pit += p / hole.size()
		var upper: Dictionary = layout.rooms[ledge["upper"]]
		var lower: Dictionary = layout.rooms[ledge["lower"]]
		for n in (1 if grid else 4):
			var from := pit + Vector2.from_angle(n * TAU / 4.0 + 0.4) * 3.0
			if grid:
				# The railing has one way through: walk in by it.
				var cells: Rect2i = ledge["cells"]
				var gap := Vector2(GridGenerator.DIRS[ledge["gap"]])
				from = pit + gap * (cells.size.x * 0.5 * layout.params["cell_m"] + 1.2)
			if not _standable(Vector3(from.x, upper["floor_y"], from.y)) or Generator.inside_by(from, hole) > -0.6:
				continue
			tried += 1
			player.global_position = Vector3(from.x, upper["floor_y"] + 0.1, from.y)
			player.velocity = Vector3.ZERO
			for i in 5:
				await physics_frame
			var dir := pit - from
			rig.rotation.y = atan2(-dir.x, -dir.y)
			_key(KEY_W, true)
			var frame := 0
			while player.global_position.y > upper["floor_y"] - 1.0 and frame < 120:
				await physics_frame
				frame += 1
			_key(KEY_W, false)
			for i in 120:
				await physics_frame
			var at := player.global_position
			if absf(at.y - lower["floor_y"]) < 0.2 and player.is_on_floor():
				landed += 1
			else:
				print("    drop from %s ended at %s" % [from, at])
	_check(landed == tried, "ledge drops land on the lower floor: %d/%d approaches, %d ledges" % [landed, tried, layout.ledges.size()])


## Camera near-plane sphere never overlaps the level, and the arm never passes
## through it, at many places (ramps included) and angles.
func _check_camera(p_points: Array[Vector3], p_ramps: Array[Vector3], p_rng: RandomNumberGenerator) -> void:
	var rig: Node3D = player.get_node("CameraManager")
	var arm: SpringArm3D = rig.get_node("Arm")
	var camera: Camera3D = arm.get_node("Camera3D")
	var near_plane := SphereShape3D.new()
	near_plane.radius = 0.26
	var overlap := PhysicsShapeQueryParameters3D.new()
	overlap.shape = near_plane
	overlap.collision_mask = 1
	var triangles := {} if grid else _rock_triangles()
	# Control: the probe must see rocks, or "0 poses" below would mean nothing.
	var seen := 0
	var items: Array = builder.get_node("Rocks").get_meta("items")
	for n in range(0, items.size(), maxi(1, items.size() / 20)):
		var centre: Vector3 = (items[n]["transform"] as Transform3D).origin
		if _segment_hits(triangles, centre, centre + Vector3.UP * 3.0):
			seen += 1
	if not grid:
		_check(seen >= 18, "rock probe detects rocks it is fired out of (%d of %d)" % [seen, ceili(items.size() / float(items.size() / 20))])
	var bad := {"floor": 0, "ramp": 0}
	var in_rock := {"floor": 0, "ramp": 0}
	var total := {"floor": 0, "ramp": 0}
	var anywhere := 0
	for k in 900:
		var kind := "ramp" if k % 3 == 0 and not p_ramps.is_empty() else "floor"
		var list := p_ramps if kind == "ramp" else p_points
		var p := list[p_rng.randi_range(0, list.size() - 1)]
		player.global_position = p + Vector3.UP * 0.1
		player.velocity = Vector3.ZERO
		rig.rotation.y = p_rng.randf() * TAU
		# Both pitch extremes of CameraManager, then random ones.
		var pitch: float = [deg_to_rad(-89.9), deg_to_rad(70.0), p_rng.randf_range(deg_to_rad(-89.9), deg_to_rad(70.0)),
				p_rng.randf_range(-0.6, 0.3)][p_rng.randi() % 4]
		arm.rotation.x = pitch
		for i in 3:
			await physics_frame
		total[kind] += 1
		var from := arm.global_position
		var cam := camera.global_position
		overlap.transform = Transform3D(Basis.IDENTITY, cam)
		var blocked := _ray(from, cam, true)
		var up := _ray(cam, cam + Vector3.UP * 60.0, true)
		var up_front := _ray(cam, cam + Vector3.UP * 60.0, false)
		var outside: bool = up.is_empty() or up_front.is_empty() or up_front["position"].distance_to(up["position"]) > 0.02
		if not blocked.is_empty() or outside or not space.intersect_shape(overlap, 1).is_empty():
			bad[kind] += 1
			if bad[kind] <= 4:
				print("    camera %s at %s pivot %s pitch %.0f blocked %s outside %s" % [kind, cam, from,
						rad_to_deg(pitch), blocked.get("position"), outside])
		if _segment_hits(triangles, cam, from.lerp(cam, 0.5)):
			anywhere += 1
		if _segment_hits(triangles, cam, from.lerp(cam, 0.85)):
			in_rock[kind] += 1
	_check(bad["floor"] == 0 and bad["ramp"] == 0, "camera clear of floor, walls and ceiling: clipping in %d/%d floor and %d/%d ramp poses"
			% [bad["floor"], total["floor"], bad["ramp"], total["ramp"]])
	# Rocks have no collision, so the camera can graze one; measured, small.
	var grazed: int = in_rock["floor"] + in_rock["ramp"]
	print("  info rock anywhere in the outer half of the arm: %d of 900 poses" % anywhere)
	_check(grazed <= 45, "rock within the last 15%% of the arm in %d of 900 poses" % grazed)


## Every LOD0 rock triangle, hashed by 4 m cell.
func _rock_triangles() -> Dictionary:
	var meshes := Rocks._load_meshes()
	var local := {}
	var cells := {}
	for item: Dictionary in builder.get_node("Rocks").get_meta("items"):
		var key: String = item["mesh"]
		if not local.has(key):
			local[key] = (meshes[key + "_LOD0"] as Mesh).get_faces()
		var faces: PackedVector3Array = (item["transform"] as Transform3D) * (local[key] as PackedVector3Array)
		for t in range(0, faces.size(), 3):
			var cell := Vector3i(((faces[t] + faces[t + 1] + faces[t + 2]) / 12.0).floor())
			if not cells.has(cell):
				cells[cell] = []
			(cells[cell] as Array).append([faces[t], faces[t + 1], faces[t + 2]])
	return cells


func _segment_hits(p_cells: Dictionary, p_from: Vector3, p_to: Vector3) -> bool:
	var middle := Vector3i((p_from / 4.0).floor())
	for x in range(-1, 2):
		for y in range(-1, 2):
			for z in range(-1, 2):
				for t: Array in p_cells.get(middle + Vector3i(x, y, z), []):
					if Geometry3D.segment_intersects_triangle(p_from, p_to, t[0], t[1], t[2]) != null:
						return true
	return false


## Run into walls while walking, jumping or flying: nobody leaves the level.
func _check_containment(p_rng: RandomNumberGenerator) -> void:
	var rig: Node3D = player.get_node("CameraManager")
	var arm: SpringArm3D = rig.get_node("Arm")
	var probes := _wall_probes(p_rng)
	var lowest := 0.0
	var escapes := 0
	const TRIES := 45
	var k := 0
	while k < TRIES:
		var probe: Array = probes[p_rng.randi_range(0, probes.size() - 1)]
		var at: Vector2 = probe[0] + probe[1] * 1.5
		var p := Vector3(at.x, probe[2], at.y)
		var down := _ray(p + Vector3.UP * 1.0, p + Vector3.DOWN * 2.0, false)
		if down.is_empty() or not _standable(down["position"]):
			continue
		var dir: Vector2 = (-(probe[1] as Vector2)).rotated(p_rng.randf_range(-0.7, 0.7))
		player.global_position = down["position"] + Vector3.UP * 0.1
		player.velocity = Vector3.ZERO
		rig.rotation.y = atan2(-dir.x, -dir.y)
		arm.rotation.x = 0.0
		var mode := k % 3   # 0 walk, 1 jump spam, 2 debug flight (E) + sprint
		k += 1
		_key(KEY_W, true)
		if mode == 2:
			_key(KEY_E, true)
			_key(KEY_SHIFT, true)
		for frame in 120:
			if mode == 1 and frame % 12 == 0:
				_key(KEY_SPACE, true)
				_key(KEY_SPACE, false)
			await physics_frame
			lowest = minf(lowest, player.global_position.y)
		_key(KEY_W, false)
		_key(KEY_E, false)
		_key(KEY_SHIFT, false)
		var end := player.global_position + Vector3.UP * 1.2
		var out := false
		for way: Vector3 in [Vector3.UP, Vector3.DOWN]:
			var any := _ray(end, end + way * 60.0, true)
			var front := _ray(end, end + way * 60.0, false)
			out = out or any.is_empty() or front.is_empty() or (any["position"] as Vector3).distance_to(front["position"]) > 0.02
		if out:
			escapes += 1
			print("    escape mode %d at %s from %s" % [mode, end, p])
	_check(escapes == 0 and lowest > -0.6, "player contained in %d/%d runs at walls (lowest feet y %.2f)" % [TRIES - escapes, TRIES, lowest])


## The built surfaces, for comparing two builds.
func _geometry() -> PackedVector3Array:
	return builder.faces["wall"] if grid else builder.walls.vertices


## [point on a wall, direction out of it, floor height] all round the dungeon.
func _wall_probes(p_rng: RandomNumberGenerator) -> Array:
	var probes: Array = []
	if not grid:
		var walls: RefCounted = builder.walls
		for c in walls.base.size():
			probes.append([walls.base[c], walls.normal[c], walls.floor_y[c]])
		return probes
	for room: Dictionary in layout.rooms:
		var rect: Rect2 = room["rect"]
		for k in 40:
			var side := p_rng.randi_range(0, 3)
			var t := p_rng.randf()
			var on: Vector2 = [Vector2(rect.position.x + 0.55, rect.position.y + rect.size.y * t),
					Vector2(rect.end.x - 0.55, rect.position.y + rect.size.y * t),
					Vector2(rect.position.x + rect.size.x * t, rect.position.y + 0.55),
					Vector2(rect.position.x + rect.size.x * t, rect.end.y - 0.55)][side]
			probes.append([on, [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)][side], room["floor_y"]])
	return probes


## The player's capsule fits at this floor point without touching a wall.
func _standable(p_at: Vector3) -> bool:
	for y: float in [0.6, 1.0, 1.5, 2.0]:
		if builder.front_distance(p_at + Vector3.UP * y, p_at.y) < 0.55:
			return false
	return true


## Holds W and steers the camera yaw along the navmesh path. Returns frames.
func _walk(p_path: PackedVector3Array) -> int:
	var rig: Node3D = player.get_node("CameraManager")
	player.get_node("CameraManager/Arm").rotation.x = 0.0
	player.global_position = p_path[0]
	player.velocity = Vector3.ZERO
	var next := 1
	var frames := 0
	_key(KEY_W, true)
	while next < p_path.size() and frames < 60 * 180:
		var delta := p_path[next] - player.global_position
		delta.y = 0.0
		if delta.length() < 0.3:
			next += 1
			continue
		rig.rotation.y = atan2(-delta.x, -delta.z)
		await physics_frame
		frames += 1
	_key(KEY_W, false)
	for i in 20:
		await physics_frame
	return frames


func _key(p_code: Key, p_down: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = p_code
	event.physical_keycode = p_code
	event.pressed = p_down
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func _ray(p_from: Vector3, p_to: Vector3, p_back_faces: bool) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(p_from, p_to, 1)
	query.hit_back_faces = p_back_faces
	return space.intersect_ray(query)


func _length(p_path: PackedVector3Array) -> float:
	var total := 0.0
	for i in range(1, p_path.size()):
		total += p_path[i - 1].distance_to(p_path[i])
	return total
