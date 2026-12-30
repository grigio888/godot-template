extends SceneTree
## The loading screen of scenes/level_root.tscn, loaded as the current scene (as
## in the game): shown and painted before the build, progressing, input and
## physics held until the level is ready, on first load and on R; and the level
## is the same as one built without the screen.
## Run: godot --headless --fixed-fps 60 --path . --script res://tests/loading_test.gd
## Optional: -- --scene=NAME (a scene file name in the scenes folder, without .tscn)

var scene_path := "res://scenes/level_root.tscn"

var passed := 0
var failed := 0


func _initialize() -> void:
	await process_frame
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--scene="):
			scene_path = "res://scenes/%s.tscn" % arg.get_slice("=", 1)
	change_scene_to_file(scene_path)
	while current_scene == null:
		await process_frame
	var level := current_scene
	await _watch(level, "first load", 1)
	var first: String = level.layout.serialize()
	var walls := _geometry(level)

	_key(KEY_R, true)
	_key(KEY_R, false)
	await _watch(level, "R", 2)
	_check(level.layout.serialize() != first, "R built a different level")

	# Without the screen (not the current scene): built at once in _ready.
	var direct: Node3D = load(scene_path).instantiate()
	level.queue_free()
	await process_frame
	root.add_child(direct)
	_check(not direct.loading and direct.layout != null, "not the current scene: built synchronously in _ready")
	_check(direct.layout.serialize() == first and _geometry(direct) == walls,
			"same seed with and without the loading screen: identical layout and walls")
	direct.queue_free()
	await process_frame
	await process_frame
	print("Results: %d passed, %d failed" % [passed, failed])
	quit(1 if failed > 0 else 0)


func _geometry(p_level: Node) -> PackedVector3Array:
	var builder: Node3D = p_level.builder
	return builder.faces["wall"] if builder.faces.has("wall") else builder.walls.vertices


## Follows one load from before the build to the end.
func _watch(p_level: Node, p_label: String, p_seed: int) -> void:
	var player: CharacterBody3D = p_level.get_node("Player")
	var screen: CanvasLayer = p_level.loading_screen
	var old: Node = p_level.builder
	_check(p_level.loading and screen.visible, p_label + ": screen up")
	_check(p_level.builder == old and p_level.seed == p_seed, p_label + ": nothing built yet")
	_check(player.process_mode == Node.PROCESS_MODE_DISABLED, p_label + ": player disabled")
	var at := player.global_position
	var torch: bool = player.get_node("torch").visible
	# Input during the load must do nothing.
	for key: Key in [KEY_W, KEY_SPACE, KEY_L, KEY_R]:
		_key(key, true)
	var frames := 0
	var still := true
	var built_at := -1
	while p_level.loading and frames < 600:
		await process_frame
		frames += 1
		if built_at < 0 and p_level.builder != old:
			built_at = frames
			at = player.global_position
		still = still and (not p_level.loading or (player.global_position == at and player.velocity == Vector3.ZERO))
	for key: Key in [KEY_W, KEY_SPACE, KEY_L, KEY_R]:
		_key(key, false)
	_check(not p_level.loading and not screen.visible, p_label + ": screen gone when ready")
	_check(built_at >= 2, p_label + ": frames ran before the build (%d)" % built_at)
	_check(screen.repaints >= 4 and screen.progress == 1.0,
			p_label + ": repainted during the build (%d times), bar full" % screen.repaints)
	_check(still and p_level.seed == p_seed and player.get_node("torch").visible == torch, p_label + ": W, Space, L and R ignored while loading")
	_check(player.process_mode == Node.PROCESS_MODE_INHERIT and not root.disable_3d, p_label + ": player and 3D back on")
	for i in 30:
		await physics_frame
	_check(player.is_on_floor(), p_label + ": player stands on the floor afterwards")


func _key(p_code: Key, p_down: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = p_code
	event.physical_keycode = p_code
	event.pressed = p_down
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func _check(p_ok: bool, p_label: String) -> void:
	if p_ok:
		passed += 1
		print("  ok   " + p_label)
	else:
		failed += 1
		printerr("  FAIL " + p_label)
