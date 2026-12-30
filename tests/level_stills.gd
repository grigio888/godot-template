extends SceneTree
## Stills of scenes/level_root.tscn from fixed cameras, plus frame cost at each.
## Needs a window.
## Run: godot --path . --display-driver x11 --disable-vsync --script res://tests/level_stills.gd
## Optional: -- --seed=N --difficulty=F --out=DIR (default: level_stills in the user data dir)
## --scene=NAME (a scene file name in the scenes folder, without .tscn)

var level: Node3D
var layout: RefCounted
var builder: Node3D
var player: CharacterBody3D
var rig: Node3D
var arm: SpringArm3D
var out := OS.get_user_data_dir().path_join("level_stills")
var scene := "res://scenes/level_root.tscn"


func _initialize() -> void:
	var seed_value := 10
	var difficulty := 1.0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--out="):
			out = arg.get_slice("=", 1)
		elif arg.begins_with("--seed="):
			seed_value = int(arg.get_slice("=", 1))
		elif arg.begins_with("--difficulty="):
			difficulty = float(arg.get_slice("=", 1))
		elif arg.begins_with("--scene="):
			scene = "res://scenes/%s.tscn" % arg.get_slice("=", 1)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out))
	await process_frame
	DisplayServer.window_set_size(Vector2i(1280, 720))
	root.size = Vector2i(1280, 720)
	level = load(scene).instantiate()
	level.seed = seed_value
	level.difficulty = difficulty
	var started := Time.get_ticks_msec()
	root.add_child(level)
	print("load %d ms" % (Time.get_ticks_msec() - started))
	await process_frame
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	layout = level.layout
	builder = level.builder
	player = level.get_node("Player")
	rig = player.get_node("CameraManager")
	arm = rig.get_node("Arm")
	rig.set_process_input(false)
	player.set_physics_process(false)
	level.get_node("HUD").visible = false
	var viewport := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(viewport, true)

	# --- as played: torch, game camera -----------------------------------
	var start: Vector3 = layout.room_position(layout.entrance_id)
	var ramp: PackedVector3Array = _ramp()
	await _play("01_entrance", start, _toward(layout.entrance_id), -0.2)
	await _play("02_objective", layout.room_position(layout.objective_id) + Vector3(2.5, 0, 0), Vector2(-1, 0), -0.15)
	if not ramp.is_empty():
		var low := ramp if ramp[0].y < ramp[-1].y else _reversed(ramp)
		var i := _first_sloped(low)
		await _play("03_ramp_bottom", low[maxi(i - 3, 0)], _flat(low[mini(i + 6, low.size() - 1)] - low[maxi(i - 3, 0)]), -0.1)
		await _play("04_ramp_middle", low[low.size() / 2], _flat(low[mini(low.size() / 2 + 6, low.size() - 1)] - low[low.size() / 2]), -0.2)
		var high := _reversed(low)
		i = _first_sloped(high)
		await _play("05_ramp_top", high[maxi(i - 3, 0)], _flat(high[mini(i + 6, high.size() - 1)] - high[maxi(i - 3, 0)]), -0.35)
	var flat_path: PackedVector3Array = _corridor()
	var third := flat_path.size() / 3
	await _play("06_corridor", flat_path[third], _flat(flat_path[mini(third + 5, flat_path.size() - 1)] - flat_path[third]), -0.15)
	await _play("07_look_up", layout.room_position(layout.objective_id), Vector2(0, -1), 0.5)

	# --- inspection: an extra lamp, free camera ---------------------------
	var camera := Camera3D.new()
	camera.fov = 80.0
	root.add_child(camera)
	camera.make_current()
	player.visible = false
	var lamp := OmniLight3D.new()
	lamp.omni_range = 30.0
	lamp.light_energy = 2.5
	lamp.omni_attenuation = 0.7
	camera.add_child(lamp)
	var env: Environment = level.get_node("WorldEnvironment").environment
	env.ambient_light_energy = 0.35
	var room: Dictionary = layout.rooms[layout.objective_id]
	var centre: Vector3 = layout.room_position(layout.objective_id)
	await _shot(camera, "08_chamber_wall_ceiling", centre + Vector3(0, 2.0, 0), centre + Vector3(room["radius"], 3.6, 1.0))
	await _shot(camera, "09_chamber_wide", centre + Vector3(-3.0, 3.4, -3.0), centre + Vector3(4.0, 1.5, 4.0))
	if not layout.ledges.is_empty():
		var ledge: Dictionary = layout.ledges[0]
		var hole: PackedVector2Array = ledge["hole"] if ledge.has("hole") else builder.openings[0]
		var pit := Vector2.ZERO
		for p in hole:
			pit += p / hole.size()
		var upper: Dictionary = layout.rooms[ledge["upper"]]
		var lower: Dictionary = layout.rooms[ledge["lower"]]
		var away := ((upper["center"] as Vector2) - pit).normalized()
		if away == Vector2.ZERO:
			away = Vector2(1, 0)
		var above := pit + away * 4.0
		await _shot(camera, "10_ledge_from_above", Vector3(above.x, upper["floor_y"] + 3.0, above.y),
				Vector3(pit.x, upper["floor_y"] - 1.0, pit.y))
		var below := pit + ((lower["center"] as Vector2) - pit).limit_length(4.0)
		await _shot(camera, "11_ledge_from_below", Vector3(below.x, lower["floor_y"] + 1.7, below.y),
				Vector3(pit.x, upper["floor_y"] - 1.0, pit.y))

	# Plan cutaway: ceiling and overhead rocks hidden.
	lamp.visible = false
	# Hidden meshes keep their occluders, which would cull what is under them.
	root.use_occlusion_culling = false
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(-1.1, 0.6, 0)
	sun.light_energy = 1.2
	root.add_child(sun)
	env.background_color = Color(0.12, 0.02, 0.16)
	builder.get_node("Ceiling").visible = false
	for path: String in ["Rocks/Roof", "Rocks/Cornice"]:
		if builder.has_node(path):
			builder.get_node(path).visible = false
	var bounds := Rect2(layout.rooms[0]["rect"])
	for r: Dictionary in layout.rooms:
		bounds = bounds.merge(r["rect"])
	var mid := bounds.get_center()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = maxf(bounds.size.y, bounds.size.x / 1.777) + 12.0
	camera.far = 600.0
	await _shot(camera, "12_plan_cutaway", Vector3(mid.x, 150, mid.y + 0.1), Vector3(mid.x, 0, mid.y))
	quit()


## Player at a floor point facing p_dir, seen by the game camera.
func _play(p_name: String, p_at: Vector3, p_dir: Vector2, p_pitch: float) -> void:
	player.global_position = p_at + Vector3.UP * 0.05
	var model: Node3D = player.get_node("Model")
	model.rotation.y = atan2(p_dir.x, p_dir.y)
	rig.rotation.y = atan2(-p_dir.x, -p_dir.y)
	arm.rotation.x = p_pitch
	await _capture(p_name)


func _shot(p_camera: Camera3D, p_name: String, p_eye: Vector3, p_target: Vector3) -> void:
	var up := Vector3.FORWARD if absf((p_target - p_eye).normalized().y) > 0.99 else Vector3.UP
	p_camera.look_at_from_position(p_eye, p_target, up)
	await _capture(p_name)


func _capture(p_name: String) -> void:
	# Let the arm settle and the shadow atlas fill.
	for i in 6:
		await physics_frame
	for i in 30:
		await process_frame
	var viewport := root.get_viewport_rid()
	var gpu: Array[float] = []
	var cpu: Array[float] = []
	var wall: Array[float] = []
	var last := Time.get_ticks_usec()
	for i in 120:
		await process_frame
		var now := Time.get_ticks_usec()
		wall.append((now - last) / 1000.0)
		last = now
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(viewport))
		cpu.append(RenderingServer.viewport_get_measured_render_time_cpu(viewport) + RenderingServer.get_frame_setup_time_cpu())
	gpu.sort()
	cpu.sort()
	wall.sort()
	var draws := RenderingServer.viewport_get_render_info(viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE,
			RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	var shadow_draws := RenderingServer.viewport_get_render_info(viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW,
			RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	var primitives := RenderingServer.viewport_get_render_info(viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE,
			RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(out.path_join(p_name + ".png"))
	print("%s gpu %.2f ms, render cpu %.2f ms, frame p50 %.2f p99 %.2f ms, draws %d + %d shadow, primitives %d, video mem %.0f MB"
			% [p_name, gpu[60], cpu[60], wall[60], wall[118], draws, shadow_draws, primitives,
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED) / 1048576.0])


func _toward(p_room: int) -> Vector2:
	for corridor: Dictionary in layout.corridors:
		if corridor["a"] == p_room:
			return _flat(corridor["door_a"] - layout.room_position(p_room))
		if corridor["b"] == p_room:
			return _flat(corridor["door_b"] - layout.room_position(p_room))
	return Vector2(0, -1)


func _ramp() -> PackedVector3Array:
	for corridor: Dictionary in layout.corridors:
		if corridor["ramp"]:
			return corridor["path"]
	return PackedVector3Array()


func _corridor() -> PackedVector3Array:
	var best := PackedVector3Array()
	for corridor: Dictionary in layout.corridors:
		if not corridor["ramp"] and corridor["path"].size() > best.size():
			best = corridor["path"]
	return best


func _reversed(p_path: PackedVector3Array) -> PackedVector3Array:
	var copy := p_path.duplicate()
	copy.reverse()
	return copy


func _first_sloped(p_path: PackedVector3Array) -> int:
	for i in p_path.size() - 1:
		if absf(p_path[i + 1].y - p_path[i].y) > 0.1:
			return i
	return 0


func _flat(p_v: Vector3) -> Vector2:
	return Vector2(p_v.x, p_v.z).normalized()
