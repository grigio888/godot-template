extends SceneTree
## Camera pose sweep for scenes/level_root.tscn over several seeds and
## difficulties: from standable floor points (half of them hugging a wall), at
## random yaw and pitch, the camera must not be behind a visible surface, and its
## near plane must not cut one.
## Where the camera ends up within 1 m of the head, the character must be faded.
## "Visible" is its own trimesh copy of the floor, ceiling, shafts, walls and
## every LOD0 rock, independent of what the camera itself collides with.
## Run: godot --headless --fixed-fps 60 --path . --script res://tests/level_camera_test.gd
## Optional: -- --poses=N (per map, default 3000) --scene=NAME

var scene_path := "res://scenes/level_root.tscn"
const Rocks := preload("res://scripts/dungeon/rock_dressing.gd")
## [seed, difficulty]
const MAPS := [[1, 0.5], [3, 1.0], [7, 0.0], [26, 0.5], [14, 0.75]]
const SHELL_LAYER := 1 << 20
const ROCK_LAYER := 1 << 21
const ASPECT := 16.0 / 9.0
## Camera distance to the head under which the character must be faded.
const CLOSE_M := 1.0
## Frames for the eased opacity to arrive.
const FADE_FRAMES := 40
## Heights above the feet on the 2.5 m player.
const HEAD_M := 2.25
const CHEST_M := 1.75

var space: PhysicsDirectSpaceState3D
var level: Node3D
var player: CharacterBody3D


func _initialize() -> void:
	await process_frame
	var poses := 3000
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--poses="):
			poses = int(arg.get_slice("=", 1))
		elif arg.begins_with("--scene="):
			scene_path = "res://scenes/%s.tscn" % arg.get_slice("=", 1)
	var total := {"poses": 0, "through": 0, "behind": 0, "near": 0, "outside": 0, "close": 0, "unfaded": 0, "hidden": 0}
	var arms: Array[float] = []
	var to_head: Array[float] = []
	var solve_usec: Array[float] = []
	var walk_usec: Array[float] = []
	var walked := {"poses": 0, "through": 0, "behind": 0, "near": 0, "outside": 0, "close": 0, "unfaded": 0, "hidden": 0}
	for map: Array in MAPS:
		level = load(scene_path).instantiate()
		level.seed = map[0]
		level.difficulty = map[1]
		root.add_child(level)
		player = level.get_node("Player")
		if level.layout == null:
			printerr("  FAIL seed %d did not build" % map[0])
			quit(1)
			return
		# The player is posed by hand.
		player.set_physics_process(false)
		var copies := _copies(level.builder)
		for i in 5:
			await physics_frame
		space = level.get_world_3d().direct_space_state
		var found := await _sweep(map[0], poses, arms, to_head, solve_usec)
		print("  seed %2d difficulty %.2f: %s" % [map[0], map[1], found])
		for key: String in found:
			total[key] += found[key]
		if level.has_node("LevelCamera"):
			await _walk(walked, walk_usec)
		copies.free()
		level.queue_free()
		await process_frame
		await process_frame

	arms.sort()
	to_head.sort()
	solve_usec.sort()
	print("  total %s" % total)
	print("  arm length m (pivot to camera): %s" % _spread(arms))
	print("  camera to head m: %s" % _spread(to_head))
	if not solve_usec.is_empty():
		print("  solve usec: %s" % _spread(solve_usec))
	walk_usec.sort()
	print("  walking %s" % walked)
	if not walk_usec.is_empty():
		print("  walking solve usec: %s, p99 %.0f" % [_spread(walk_usec), walk_usec[int(walk_usec.size() * 0.99)]])
	var n: int = total["poses"]
	var failed := 0
	for check: Array in [
			[walked["poses"] > 0 and walked["through"] + walked["behind"] + walked["near"] + walked["outside"] == 0,
					"walking %d frames: %d through, %d behind, %d near-plane, %d outside" % [walked["poses"],
					walked["through"], walked["behind"], walked["near"], walked["outside"]]],
			[total["through"] == 0, "arm passes through a visible surface: %d of %d" % [total["through"], n]],
			[total["behind"] == 0, "behind a visible surface: %d of %d" % [total["behind"], n]],
			[total["near"] == 0, "near plane cuts a visible surface: %d of %d" % [total["near"], n]],
			[total["outside"] == 0, "outside the level shell: %d of %d" % [total["outside"], n]],
			[total["unfaded"] == 0, "character not faded per the curve: %d of %d poses within %.0f m of the head (%d of all poses)" % [
					total["unfaded"], total["close"], CLOSE_M, n]],
			[total["hidden"] <= n / 100, "head and chest both hidden by rock: %d of %d (limit 1%%)" % [total["hidden"], n]]]:
		if check[0]:
			print("  ok   " + check[1])
		else:
			failed += 1
			printerr("  FAIL " + check[1])
	quit(1 if failed > 0 else 0)


func _sweep(p_seed: int, p_poses: int, r_arms: Array[float], r_head: Array[float],
		r_usec: Array[float]) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed * 7919
	var points := _points()
	var rig: Node3D = player.get_node("CameraManager")
	var arm: SpringArm3D = rig.get_node("Arm")
	var camera: Camera3D = arm.get_node("Camera3D")
	var solver: Node = level.get_node_or_null("LevelCamera")
	var found := {"poses": 0, "through": 0, "behind": 0, "near": 0, "outside": 0, "close": 0, "unfaded": 0, "hidden": 0}
	for k in p_poses:
		var feet: Vector3 = points[rng.randi_range(0, points.size() - 1)]
		player.global_position = feet + Vector3.UP * 0.02
		player.velocity = Vector3.ZERO
		if k % 2 == 1:
			await _press(Vector3.RIGHT.rotated(Vector3.UP, rng.randf() * TAU))
		rig.rotation.y = rng.randf() * TAU
		# Both pitch extremes of CameraManager, then random ones.
		var pitch: float = [deg_to_rad(-89.9), deg_to_rad(70.0),
				rng.randf_range(deg_to_rad(-89.9), deg_to_rad(70.0)), rng.randf_range(-0.6, 0.3)][rng.randi() % 4]
		arm.rotation.x = pitch
		if solver:
			# Twice: once to stream in colliders after the jump, once settled.
			solver.solve(0.0)
			await physics_frame
			var t := Time.get_ticks_usec()
			solver.solve(0.0)
			r_usec.append(float(Time.get_ticks_usec() - t))
		else:
			for i in 3:
				await physics_frame
		_judge(found, solver, r_arms, r_head)
		if camera.global_position.distance_to(player.global_position + Vector3.UP * HEAD_M) < CLOSE_M:
			await _check_fade(found, camera)
	return found


## Lets the game run at this pose, then compares every character mesh with the curve.
func _check_fade(found: Dictionary, camera: Camera3D) -> void:
	for i in FADE_FRAMES:
		await process_frame
	var expected: float = player.opacity_at(camera.global_position.distance_to(player.global_position + Vector3.UP * HEAD_M))
	var meshes := player.get_node("Model").find_children("*", "MeshInstance3D", true, false)
	var faded := expected < 1.0 and meshes.size() >= 3
	for mesh: MeshInstance3D in meshes:
		# The share of pixels the dithered fade draws at this distance.
		var material := mesh.get_active_material(0) as BaseMaterial3D
		var drawn := smoothstep(material.distance_fade_min_distance, material.distance_fade_max_distance, 1.0)
		faded = (faded and material.distance_fade_mode == BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
				and absf(drawn - expected) < 0.02)
	if not faded:
		found["unfaded"] += 1


## The route to the objective at sprint speed while the mouse keeps turning,
## judged every frame: easing, streaming and teleport-free play.
func _walk(found: Dictionary, r_usec: Array[float]) -> void:
	var solver: Node = level.get_node("LevelCamera")
	var rig: Node3D = player.get_node("CameraManager")
	var arm: SpringArm3D = rig.get_node("Arm")
	var layout: RefCounted = level.layout
	var path := NavigationServer3D.map_get_path(level.get_world_3d().navigation_map,
			layout.room_position(layout.entrance_id), layout.room_position(layout.objective_id), true)
	var unused: Array[float] = []
	var at := path[0]
	var next := 1
	var frame := 0
	player.global_position = at
	solver.solve(0.0)
	await physics_frame
	while next < path.size() and frame < 4000:
		at = at.move_toward(path[next], 10.0 / 60.0)
		if at.distance_to(path[next]) < 0.01:
			next += 1
		frame += 1
		player.global_position = at
		rig.rotation.y = frame * 0.05
		arm.rotation.x = -0.4 + 1.1 * sin(frame * 0.031)
		var t := Time.get_ticks_usec()
		solver.solve(1.0 / 60.0)
		r_usec.append(float(Time.get_ticks_usec() - t))
		await physics_frame
		_judge(found, solver, unused, unused)


## Counts what is wrong with the current camera pose.
func _judge(found: Dictionary, solver: Node, r_arms: Array[float], r_head: Array[float]) -> void:
	var arm: SpringArm3D = player.get_node("CameraManager/Arm")
	var camera: Camera3D = arm.get_node("Camera3D")
	var half_v := tan(deg_to_rad(camera.fov) * 0.5)
	var near := camera.near
	var corners := PackedVector3Array([Vector3.ZERO])
	for x: float in [-1.0, 1.0]:
		for y: float in [-1.0, 1.0]:
			corners.append(Vector3(x * near * half_v * ASPECT, y * near * half_v, -near))
	var pyramid := ConvexPolygonShape3D.new()
	pyramid.points = corners
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = pyramid
	query.margin = 0.0
	query.collision_mask = SHELL_LAYER | ROCK_LAYER
	found["poses"] += 1
	var cam := camera.global_position
	var head := player.global_position + Vector3.UP * HEAD_M
	var chest := player.global_position + Vector3.UP * CHEST_M
	r_arms.append(arm.global_position.distance_to(cam))
	r_head.append(head.distance_to(cam))
	query.transform = camera.global_transform.orthonormalized()
	if not space.intersect_shape(query, 1).is_empty():
		found["near"] += 1
	# Behind: the way from the body to the camera crosses a surface. The way
	# goes over the pivot when the straight line is interrupted.
	var via: Vector3 = solver.pivot if solver else arm.global_position
	if not _clear(chest, via, SHELL_LAYER | ROCK_LAYER) or not _clear(via, cam, SHELL_LAYER | ROCK_LAYER):
		found["through"] += 1
	var straight := _clear(chest, cam, SHELL_LAYER) or _clear(head, cam, SHELL_LAYER)
	if not straight and not (_clear(chest, via, SHELL_LAYER) and _clear(via, cam, SHELL_LAYER)):
		found["behind"] += 1
		if found["behind"] <= 3:
			print("    behind: feet %s cam %s pitch %.0f" % [player.global_position, cam, rad_to_deg(arm.rotation.x)])
	var up := _ray(cam, cam + Vector3.UP * 60.0, SHELL_LAYER, true)
	var front := _ray(cam, cam + Vector3.UP * 60.0, SHELL_LAYER, false)
	if up.is_empty() or front.is_empty() or (front["position"] as Vector3).distance_to(up["position"]) > 0.02:
		found["outside"] += 1
	if head.distance_to(cam) < CLOSE_M:
		found["close"] += 1
	if not _clear(cam, head, SHELL_LAYER | ROCK_LAYER) and not _clear(cam, chest, SHELL_LAYER | ROCK_LAYER):
		found["hidden"] += 1


## Floor points the capsule fits over.
func _points() -> Array[Vector3]:
	var builder: Node3D = level.builder
	var faces: PackedVector3Array = builder.faces["floor"] + builder.faces.get("ramp", PackedVector3Array())
	var found: Array[Vector3] = []
	for t in range(0, faces.size(), 3):
		var c := (faces[t] + faces[t + 1] + faces[t + 2]) / 3.0
		var least := INF
		for y: float in [0.6, 1.0, 1.5, 2.0]:
			least = minf(least, builder.front_distance(c + Vector3.UP * y, c.y))
		if least >= 0.55:
			found.append(c)
	return found


## Drives the capsule up to whatever is within 6 m that way, as walking does,
## and back down onto the floor.
func _press(p_direction: Vector3) -> void:
	await physics_frame
	player.move_and_collide(Vector3.UP * 0.3)
	for i in 12:
		var hit := player.move_and_collide(p_direction * 0.5)
		if hit:
			break
	player.move_and_collide(Vector3.DOWN * 0.8)


func _copies(p_builder: Node3D) -> Node3D:
	var holder := Node3D.new()
	p_builder.add_child(holder)
	for kind: String in p_builder.faces:
		if not p_builder.faces[kind].is_empty():
			_body(holder, p_builder.faces[kind], SHELL_LAYER)
	for chunk: Dictionary in p_builder.walls.chunks:
		var faces := PackedVector3Array()
		for index: int in chunk["indices"]:
			faces.append(chunk["vertices"][index])
		_body(holder, faces, SHELL_LAYER)
	var meshes := Rocks._load_meshes()
	var local := {}
	var cells := {}
	for item: Dictionary in p_builder.get_node("Rocks").get_meta("items"):
		var key: String = item["mesh"]
		if not local.has(key):
			local[key] = (meshes[key + "_LOD0"] as Mesh).get_faces()
		var transform: Transform3D = item["transform"]
		var cell := Vector3i((transform.origin / 12.0).floor())
		if not cells.has(cell):
			cells[cell] = PackedVector3Array()
		var faces: PackedVector3Array = cells[cell]
		faces.append_array(transform * (local[key] as PackedVector3Array))
		cells[cell] = faces
	for faces: PackedVector3Array in cells.values():
		_body(holder, faces, ROCK_LAYER)
	return holder


func _body(p_parent: Node3D, p_faces: PackedVector3Array, p_layer: int) -> void:
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(p_faces)
	var body := StaticBody3D.new()
	body.collision_layer = p_layer
	body.collision_mask = 0
	var collider := CollisionShape3D.new()
	collider.shape = shape
	body.add_child(collider)
	p_parent.add_child(body)


func _ray(p_from: Vector3, p_to: Vector3, p_mask: int, p_back_faces: bool) -> Dictionary:
	var query := PhysicsRayQueryParameters3D.create(p_from, p_to, p_mask)
	query.hit_back_faces = p_back_faces
	return space.intersect_ray(query)


func _clear(p_from: Vector3, p_to: Vector3, p_mask: int) -> bool:
	return _ray(p_from, p_to, p_mask, true).is_empty()


func _spread(p_sorted: Array[float]) -> String:
	var parts: Array[String] = []
	for at: float in [0.0, 0.01, 0.05, 0.25, 0.5, 0.75, 1.0]:
		parts.append("p%d %.2f" % [roundi(at * 100), p_sorted[roundi(at * (p_sorted.size() - 1))]])
	return ", ".join(parts)
