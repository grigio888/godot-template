extends SceneTree
## Pitch sweeps of the level camera with the player against walls, judged frame
## by frame: the view must stay at the pitch asked for (only the arm may get
## shorter), and the camera must not jump about. Measured before the fix on the
## same sweeps (51120 frames), when the camera swung to other pitches: view
## pitch changed > 5 deg in one frame 3760 times, camera moved > 0.5 m in one
## frame 1177 times (2.3%), p99 1.80 m. The limits catch that coming back; they
## do not say that it feels right.
## Run: godot --headless --fixed-fps 60 --path . --script res://tests/level_camera_sweep_test.gd
## Optional: -- --scene=NAME (a scene file name in the scenes folder, without .tscn)

const MAPS := [[1, 0.5], [3, 1.0], [7, 0.0], [26, 0.5], [14, 0.75]]
const STEP := deg_to_rad(1.5)
## Limits: view pitch off the one asked for (deg), share of frames with a
## camera move over BIG_M, and the 99th percentile of the move per frame (m).
const PITCH_LIMIT := 0.5
const BIG_M := 0.5
const BIG_SHARE := 0.005
const P99_M := 0.35


func _initialize() -> void:
	await process_frame
	var jumps: Array[float] = []
	var off: Array[float] = []
	var close := 0
	var scene := "res://scenes/level_root.tscn"
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--scene="):
			scene = "res://scenes/%s.tscn" % arg.get_slice("=", 1)
	for map: Array in MAPS:
		var level: Node3D = load(scene).instantiate()
		level.seed = map[0]
		level.difficulty = map[1]
		root.add_child(level)
		var player: CharacterBody3D = level.get_node("Player")
		var solver: Node = level.get_node("LevelCamera")
		solver.set_process(false)
		player.set_physics_process(false)
		player.set_process(false)
		var rig: Node3D = player.get_node("CameraManager")
		var arm: SpringArm3D = rig.get_node("Arm")
		var camera: Camera3D = player.camera
		for i in 5:
			await physics_frame
		var rng := RandomNumberGenerator.new()
		rng.seed = int(map[0]) * 101
		var points := _points(level)
		for n in 16:
			var way := Vector3.RIGHT.rotated(Vector3.UP, rng.randf() * TAU)
			player.global_position = points[rng.randi_range(0, points.size() - 1)] + Vector3.UP * 0.02
			await physics_frame
			player.move_and_collide(Vector3.UP * 0.3)
			for i in 20:
				if player.move_and_collide(way * 0.5):
					break
			player.move_and_collide(Vector3.DOWN * 0.8)
			for yaw_off: float in [0.0, -0.7, 0.7]:
				rig.rotation.y = atan2(way.x, way.z) + yaw_off
				arm.rotation.x = deg_to_rad(-89.9)
				solver.solve(0.0)
				await physics_frame
				solver.solve(0.0)
				var last := camera.global_position
				var pitch := deg_to_rad(-89.9)
				var step := STEP
				while true:
					pitch += step
					if pitch > deg_to_rad(70.0):
						step = -STEP
						pitch = deg_to_rad(70.0)
					if pitch < deg_to_rad(-89.9):
						break
					arm.rotation.x = pitch
					solver.solve(1.0 / 60.0)
					var at := camera.global_position
					var view := asin(clampf(-camera.global_basis.z.y, -1.0, 1.0))
					jumps.append(at.distance_to(last))
					off.append(rad_to_deg(absf(view - pitch)))
					close += int(at.distance_to(player.global_position + Vector3.UP * player.HEAD_M) < 1.6)
					last = at
		level.queue_free()
		await process_frame
		await process_frame
	jumps.sort()
	off.sort()
	var frames := jumps.size()
	var big := jumps.filter(func(v: float) -> bool: return v > BIG_M).size()
	var p99 := jumps[int(frames * 0.99)]
	var failed := 0
	for check: Array in [
			[close > frames / 10, "the sweeps meet walls: camera within 1.6 m of the head in %d of %d frames" % [close, frames]],
			[off[-1] <= PITCH_LIMIT, "view stays at the pitch asked for: worst %.3f deg (limit %.1f)" % [off[-1], PITCH_LIMIT]],
			[big <= frames * BIG_SHARE, "camera moves over %.1f m in a frame: %d of %d (%.2f%%, limit %.1f%%, before 2.3%%)" % [
					BIG_M, big, frames, 100.0 * big / frames, 100.0 * BIG_SHARE]],
			[p99 <= P99_M, "camera move per frame p99 %.3f m (limit %.2f, before 1.80), max %.2f" % [p99, P99_M, jumps[-1]]]]:
		if check[0]:
			print("  ok   " + check[1])
		else:
			failed += 1
			printerr("  FAIL " + check[1])
	quit(1 if failed > 0 else 0)


func _points(p_level: Node3D) -> Array[Vector3]:
	var builder: Node3D = p_level.builder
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
