extends SceneTree
## Headless smoke test for scenes/debug_arena.tscn.
##
## Run:  godot --headless --path . --script res://tests/debug_arena_smoke.gd
##
## The exit code only reflects quit() calls, so this runner counts its own
## failures and quits 1 if any check failed, 0 otherwise. Assertions cover:
## scene load without script errors, required node paths (including the
## Player/Model glb instance), the terrain contract (Player/Enemy as direct
## children of the root), the Enemy's runtime placement at Spawns/SpawnA
## and its config-driven MOVE_SPEED, the movement config resource values, the
## debug Player's script override + hidden capsule mesh + first_person visual
## contract, spawn/despawn, the archetype creature models (idle loop, K clip
## cycling alone and mixed), the near mesh shadow toggle of a creature visual
## with a far model, torch toggle, noise pulse, Area3D stimulus signal
## wiring (via a spy callable and a manual body_entered emit), the arena-wide
## runtime navigation bake, the enemy's pathfinding toward the player and the
## B hotkey's bright/dark environment switch.
##
## Dual "no script errors" assertion (review item M2):
##  1. In-process: the level's `script_errors` counter (incremented by every
##     push_error branch) must be 0, and the EXPECTED_CHECKS guard below
##     catches silent early exits that would skip checks.
##  2. External: grep the runner output for script errors —
##       godot --headless --path . --script res://tests/debug_arena_smoke.gd \
##         2>&1 | grep -E "ERROR|SCRIPT ERROR"
##     must print nothing. Case-SENSITIVE on purpose: Godot always emits its
##     engine error lines in uppercase ("ERROR:", "SCRIPT ERROR:"), while a
##     case-insensitive grep would false-positive on this runner's own
##     lowercase check label "level raised no script errors".
##     Expected non-error stdout lines: the intentional timestamped
##     [stimulus]/[stub] prints and the "Unknown archetype: dragon" WARNING
##     from the rejection test.

const SCENE_PATH := "res://scenes/debug_arena.tscn"
## Exact number of _check() calls this runner must execute (review item M2,
## second assertion): guards against a silent early exit — e.g. a failed
## load returning before all checks — that would otherwise report PASS with
## fewer checks than intended.
const CreatureVisual := preload("res://scripts/creature_visual.gd")
const EXPECTED_CHECKS := 175

var failures := 0
var checks := 0


func _init() -> void:
	# The tree needs at least one frame before physics settles; node loading
	# itself is fine, but the level's _ready defers its nav bake by a physics
	# frame, so checks run after frames have passed.
	await process_frame
	await _run_checks()
	if failures == 0:
		print("SMOKE PASS (%d checks)" % checks)
		quit(0)
	else:
		printerr("SMOKE FAIL (%d of %d checks failed)" % [failures, checks])
		quit(1)


func _check(condition: bool, label: String) -> void:
	checks += 1
	if condition:
		print("  ok   %s" % label)
	else:
		failures += 1
		printerr("  FAIL %s" % label)


func _run_checks() -> void:
	var packed: PackedScene = load(SCENE_PATH)
	_check(packed != null, "scene loads: %s" % SCENE_PATH)
	if packed == null:
		return
	var level := packed.instantiate()
	_check(level != null, "scene instantiates")
	if level == null:
		return
	root.add_child(level)
	# --- Enemy runtime placement (debug_arena.gd _ready) ---
	# Asserted at the exact synchronous moment _ready runs, BEFORE any physics
	# frame elapses: add_child(level) dispatches _ready synchronously (root is
	# the in-tree Window) and no frame can pass while this coroutine runs
	# synchronously, so the enemy is still exactly at the marker (full 3D offset
	# 0.0000, tolerance kept strict at < 0.01). The timing is load-bearing:
	# Enemy.gd applies its own gravity (velocity.y -= 40*delta; the terrain snap
	# is inert here since root.terrain is null) and its capsule bottom sits 0.5 m
	# above the origin, so it free-falls onto the floor; and once the navmesh
	# syncs (observed within ~2 frames) the config chase speed moves it toward
	# the player. Both are expected physics validated by the later reach check,
	# so placement is asserted at the moment it happens. SpawnC is
	# deliberately avoided as the marker: it lies inside the Entrance
	# Area3D and would fire a stimulus on spawn.
	var enemy := level.get_node("Enemy") as CharacterBody3D
	var spawn_a: Node3D = level.get_node("Spawns/SpawnA")
	var enemy_offset := enemy.global_position.distance_to(spawn_a.global_position)
	_check(enemy_offset < 0.01, "Enemy placed at Spawns/SpawnA at runtime (offset %.4f)" % enemy_offset)
	_check(enemy.MOVE_SPEED == level.movement_config.enemy_chase_speed_mps, "Enemy MOVE_SPEED set from movement config (%.1f m/s)" % enemy.MOVE_SPEED)

	# Let _ready run, the physics_frame defer complete and the nav bake finish.
	await physics_frame
	await process_frame
	await physics_frame

	# --- required node paths ---
	var required_paths := [
		"Player", "Enemy", "Player/torch", "Player/Model",
		"Arena/Floor", "Arena/FloorNav",
		"Arena/WallNorth", "Arena/WallSouth", "Arena/WallWest", "Arena/WallEast",
		"Arena/Pillar1", "Arena/Pillar2", "Arena/Pillar3", "Arena/Ramp",
		"Spawns/SpawnA", "Spawns/SpawnB", "Spawns/SpawnC",
		"Triggers/Entrance", "Triggers/LanternTrigger",
		"Triggers/LanternTrigger/LanternLight",
		"Stubs", "Overlay/Label",
	]
	for path in required_paths:
		_check(level.get_node_or_null(NodePath(path)) != null, "node path exists: %s" % path)

	# --- terrain contract (Player.gd / Enemy.gd read get_parent().terrain) ---
	_check(level.terrain == null, "root.terrain is null (contract)")
	_check(level.get_node("Player").get_parent() == level, "Player is a direct child of the root")
	_check(level.get_node("Enemy").get_parent() == level, "Enemy is a direct child of the root")

	# --- Enemy target wiring (debug_arena.tscn node_paths; enemy declared
	# above in the placement block) ---
	_check(enemy.get("target") == level.get_node("Player"), "Enemy.target points at Player")

	# --- movement config resource (resources/movement_config.tres) ---
	var config: MovementConfig = level.movement_config
	_check(config != null, "movement config loads from resources/movement_config.tres")
	if config != null:
		_check(config.walk_speed_mps == 5.0, "config walk_speed_mps == 5.0")
		_check(config.sprint_speed_mps == 10.0, "config sprint_speed_mps == 10.0")
		_check(config.gravity_mps2 == 20.0, "config gravity_mps2 == 20.0")
		_check(config.jump_apex_height_m == 2.0, "config jump_apex_height_m == 2.0")
		_check(config.slow_chase_speed_mps == 6.0, "config slow_chase_speed_mps == 6.0")
		_check(config.enemy_chase_speed_mps == 7.0, "config enemy_chase_speed_mps == 7.0")
		_check(config.fast_chase_speed_mps == 8.0, "config fast_chase_speed_mps == 8.0")
		_check(abs(config.jump_launch_speed() - sqrt(2.0 * config.gravity_mps2 * config.jump_apex_height_m)) < 1e-9, "config jump_launch_speed() == sqrt(2*g*apex) ~= 8.944 m/s (%.9f)" % config.jump_launch_speed())

	# --- debug Player wiring: script override, glb model, hidden capsule ---
	var player_script: Script = level.get_node("Player").get_script()
	_check(player_script != null and player_script.resource_path == "res://scripts/debug_player_animated.gd", "Player script overridden to scripts/debug_player_animated.gd")
	var player_body := level.get_node("Player") as CharacterBody3D
	var body_mesh: MeshInstance3D = level.get_node("Player/Body")
	_check(body_mesh.visible == false, "Player capsule mesh ($Body) hidden — glb model replaces it")
	_check(level.get_node("Player/CollisionShapeBody") != null and level.get_node("Player/CollisionShapeRay") != null, "Player collision shapes intact (CollisionShapeBody + CollisionShapeRay)")
	var model := level.get_node("Player/Model") as Node3D
	var model_meshes := model.find_children("*", "MeshInstance3D", true, false)
	var model_scene: PackedScene = player_body.get("model_scene")
	_check(model.scene_file_path == model_scene.resource_path, "Player/Model is the model_scene export (%s)" % model.scene_file_path)
	# The body hangs from the skeleton; the sword and torch props from bones.
	var body_models := model_meshes.filter(func(mesh: MeshInstance3D) -> bool: return mesh.get_parent() is Skeleton3D)
	var sword := player_body.get("sword_prop") as Node3D
	var prop_torch := player_body.get("torch_prop") as Node3D
	_check(body_models.size() == 1 and sword != null and prop_torch != null and model_meshes.size() == 1 + sword.find_children("*", "MeshInstance3D", false, false).size() + prop_torch.find_children("*", "MeshInstance3D", false, false).size(),
			"Player/Model meshes: body, sword, torch (%d)" % model_meshes.size())
	# Body mesh AABB in the Player's local space (props excluded).
	var to_player := player_body.global_transform.affine_inverse()
	var body_model := body_models[0] as MeshInstance3D
	var bounds: AABB = (to_player * body_model.global_transform) * body_model.get_aabb()
	_check(absf(bounds.size.y - 2.5) < 0.01 and absf(bounds.position.y) < 0.01 and absf(bounds.get_center().x) < 0.01 and absf(bounds.get_center().z) < 0.01, "Player/Model is 2.5 m tall, feet at y=0, XZ centred (%s)" % bounds)
	# Third person only: V does nothing, the capsule stays hidden.
	var v_press := InputEventKey.new()
	v_press.keycode = KEY_V
	v_press.pressed = true
	player_body.call("_input", v_press)
	await physics_frame
	await physics_frame
	_check(player_body.get("first_person") == false, "V does not enter first person")
	_check(_count_visible(model_meshes) == model_meshes.size(), "all %d model meshes stay visible after V" % model_meshes.size())
	_check(body_mesh.visible == false, "$Body stays hidden")

	# --- torch defaults ON, toggle flips and back ---
	var torch: OmniLight3D = level.get_node("Player/torch")
	_check(torch.visible == true, "torch defaults to ON")
	await _check_animation(level, player_body as CharacterBody3D, torch)

	# --- noise pulse logs an event ---
	var log_size_before: int = level.event_log.size()
	level.noise_pulse()
	_check(level.event_log.size() > log_size_before, "noise_pulse appends a log entry")

	# --- spawn / despawn ---
	level.spawn_stub("archetype_a")
	level.spawn_stub("archetype_b")
	level.spawn_stub("archetype_c")
	_check(level.stubs_root.get_child_count() == 3, "1/2/3 spawn three stubs total")
	# --- overlay content (review items M1, n6, m3). The overlay refreshes on
	# a 0.25 s _process interval and the headless runner finishes before the
	# first tick fires — force the refresh here (call(): _refresh is not
	# declared on the static CanvasLayer type). Three stubs are alive at this
	# point, so the n6 count must reflect the live children, not a hardcoded
	# number.
	var overlay: CanvasLayer = level.get_node("Overlay")
	overlay.call("_refresh")
	var overlay_label := overlay.get_node("Label") as Label
	var overlay_text: String = overlay_label.text
	_check(overlay_text.contains("WASD move"), "overlay lists player movement keys (M1)")
	_check(overlay_text.contains("K next creature clip"), "overlay lists the creature clip key")
	_check(overlay_text.contains("demo 1 + stubs 3 = 4"), "overlay counts enemies dynamically (n6: 1 demo + 3 live stubs)")
	_check(overlay_text.contains("newest"), "overlay event-log header shows the window state (m3)")
	level.spawn_stub("dragon")
	_check(level.stubs_root.get_child_count() == 3, "unknown archetype is rejected, not spawned")
	level.despawn_stubs()
	await process_frame # queue_free is deferred
	_check(level.stubs_root.get_child_count() == 0, "despawn_stubs removes every stub")

	# --- Area3D stimulus wiring (spy + manual emit) ---
	var entrance: Area3D = level.get_node("Triggers/Entrance")
	_check(entrance.has_signal("stimulus"), "Entrance exposes the stimulus signal")
	_check(entrance.get_signal_connection_list("body_entered").size() > 0, "Entrance self-connects body_entered")
	_check(entrance.get_signal_connection_list("body_exited").size() > 0, "Entrance self-connects body_exited")
	var spy_body := Node3D.new()
	spy_body.name = "SpyBody"
	root.add_child(spy_body)
	spy_body.global_position = Vector3(1, 2, 3)
	log_size_before = level.event_log.size()
	entrance.body_entered.emit(spy_body)
	_check(level.event_log.size() > log_size_before, "manual body_entered emits a logged stimulus")
	var fired: Array = []
	entrance.stimulus.connect(func(t: String, p: String, _b: Node3D) -> void: fired.append([t, p]))
	entrance.body_exited.emit(spy_body)
	_check(fired.size() == 1 and fired[0] == ["entrance", "exited"], "stimulus spy receives entered/exited + event type")
	spy_body.queue_free()

	var lantern: Area3D = level.get_node("Triggers/LanternTrigger")
	_check(lantern.get("event_type") == "lantern", "LanternTrigger event_type exported var set")
	_check(lantern.get_signal_connection_list("body_entered").size() > 0, "LanternTrigger self-connects body_entered")

	# --- runtime navigation bake (arena-wide, review item M3) ---
	var nav_mesh: NavigationMesh = level.floor_nav.navigation_mesh
	_check(nav_mesh != null, "FloorNav.navigation_mesh baked at runtime")
	if nav_mesh != null:
		_check(nav_mesh.get_polygon_count() > 0, "baked mesh has polygons (%d)" % nav_mesh.get_polygon_count())
	_check(level.floor_nav.use_edge_connections == false, "FloorNav use_edge_connections disabled (M3 region pathfinding)")

	# --- pathfinding: the baked navmesh actually supports navigation ---
	# enemy/player_body were declared in the Enemy/Player wiring blocks above.
	var agent: NavigationAgent3D = level.get_node("Enemy/NavigationAgent3D")
	var region_map: RID = level.floor_nav.get_navigation_map()
	var agent_map: RID = agent.get_navigation_map()
	_check(agent_map.is_valid(), "enemy agent navigation map is valid")
	_check(region_map == agent_map, "agent map is the FloorNav region map")
	_check(NavigationServer3D.map_get_regions(agent_map).size() > 0, "agent map contains at least one region")

	# The region's polygons reach the map a few frames AFTER the mesh is
	# assigned: until the sync completes, map_get_closest_point returns the
	# (0,0,0) sentinel for every query (verified empirically — garbage at the
	# opening wait, exact mesh points ~30 frames later; the old 0..2 Y
	# tolerance used to pass on that garbage). Poll an open-floor location
	# until the map reports data, so every query below runs against a synced
	# map. 120 frames is a generous timeout; the sync was observed by ~33.
	var sync_query := Vector3(5, 0, 5)
	var closest := NavigationServer3D.map_get_closest_point(agent_map, sync_query)
	var sync_frames := 0
	while closest.y < 0.4 and sync_frames < 120:
		await physics_frame
		sync_frames += 1
		closest = NavigationServer3D.map_get_closest_point(agent_map, sync_query)
	_check(closest.y >= 0.4, "navigation map synced the arena mesh (%d physics frames of wait)" % sync_frames)
	# Y root cause (review item m2): parse_source_geometry_data bakes geometry
	# in the PARSED NODE's local frame and lifts surfaces by agent_radius
	# (0.5). The arena root has an identity transform and the floor top is
	# y=0, so floor polygons land at exactly y=0.5 — the old floor-only bake
	# parsed $Arena/Floor (local top +0.5), which is why the mesh used to sit
	# at y=1.0. The synced map returns the mesh values verbatim.
	_check(abs(closest.x - sync_query.x) <= 0.1 and abs(closest.z - sync_query.z) <= 0.1, "closest point keeps the query XZ (%s)" % closest)
	_check(abs(closest.y - 0.5) <= 0.1, "closest point Y = floor top + agent_radius = 0.50 (%.2f)" % closest.y)

	# The player's location is reachable on the navmesh and the agent produces a
	# usable path. The player settles a few mm below the floor top, and a target
	# that sits below the navmesh plane can report unreachable, so we project the
	# player's position onto the navmesh surface first — the principled "where on
	# the navmesh is the player?" question — before asking about reachability.
	var player_target := NavigationServer3D.map_get_closest_point(agent_map, player_body.global_position)
	agent.set_target_position(player_target)
	await physics_frame
	await physics_frame
	_check(agent.is_target_reachable(), "player target is reachable on the navmesh")
	_check(agent.get_next_path_position().is_finite(), "agent produces a finite next path position")

	# End-to-end (review item M3): with the arena-wide bake and edge
	# connections disabled, the enemy routes AROUND the pillars and REACHES
	# the player. Threshold: the agent's own path_desired_distance (2.0) —
	# "reached the target" by the engine's definition. The loop runs 240
	# physics frames (~4 s): the debug arena overrides the demo default
	# (50 m/s) with the config's 7 m/s enemy chase speed, and the ~15.6 m
	# SpawnA -> Player distance needs ~2.2 s of movement — 240 frames
	# leave ample margin. The old 60-frame loop only worked at the demo's
	# faster default speed.
	var start_dist := enemy.global_position.distance_to(player_body.global_position)
	for i in range(240):
		await physics_frame
	var end_dist := enemy.global_position.distance_to(player_body.global_position)
	_check(end_dist <= 2.0, "enemy reaches the player (dist %.2f -> %.2f, within path tolerance 2.0)" % [start_dist, end_dist])

	# Runs after the reach check: its seconds of clip playback would otherwise
	# let the enemy arrive before that check starts measuring.
	await _check_creature(level, KEY_1, "archetype_a", "SpawnA")
	await _check_creature(level, KEY_3, "archetype_c", "SpawnC")
	await _check_mixed(level)
	await _check_far_switch(level)

	# --- B hotkey: bright (default) <-> dark environment ---
	_check_environment(level, false, "default")
	for cycle in 2:
		_press_key(level, KEY_B)
		_check_environment(level, true, "cycle %d" % cycle)
		_press_key(level, KEY_B)
		_check_environment(level, false, "cycle %d" % cycle)
	_press_key(level, KEY_B, true)
	_check(level.dark == false, "B key echo is ignored")
	_check(torch.visible == true, "environment toggling leaves the torch alone")
	# Stay dark for the teardown: the detached sun must be freed with the level.
	_press_key(level, KEY_B)
	var sun: Node = level.sun

	# --- dual "no script errors" assertion (review item M2) ---
	_check(level.script_errors == 0, "level raised no script errors (script_errors=%d)" % level.script_errors)

	# Tear the level down so its navigation/physics RIDs are released before
	# quit(); detaching alone would leak them at exit.
	root.remove_child(level)
	level.free()
	await process_frame
	_check(not is_instance_valid(sun), "detached sun is freed with the level")

	# Check-count guard (M2): every intended check must have run. Compared
	# outside _check() so the guard itself doesn't inflate the count.
	if checks != EXPECTED_CHECKS:
		failures += 1
		printerr("  FAIL check count %d != expected %d (silent early exit?)" % [checks, EXPECTED_CHECKS])


## Animation states, facing, attack and the torch cycle, driven by real input.
## Leaves the player where it started with the torch lit.
func _check_animation(level: Node, player: CharacterBody3D, torch: OmniLight3D) -> void:
	var start := player.global_position
	await _physics_frames(30)
	_check(player.call("locomotion_state") == &"idle", "standing still is idle")
	# Camera looks down -Z at spawn, so W+D is a -Z/+X diagonal.
	_hold(KEY_W, true)
	_hold(KEY_D, true)
	await _physics_frames(30)
	_check(player.call("locomotion_state") == &"walk", "moving is walk")
	var yaw: float = player.get("facing_yaw")
	var heading := atan2(-player.velocity.x, -player.velocity.z)
	_check(yaw < -0.5 and yaw > -1.1 and absf(angle_difference(yaw, heading)) < 0.05, "model faces the W+D movement diagonal (yaw %.2f, heading %.2f)" % [yaw, heading])
	_hold(KEY_SHIFT, true)
	await _physics_frames(10)
	_check(player.call("locomotion_state") == &"run", "Shift is run")
	for key: Key in [KEY_W, KEY_D, KEY_SHIFT]:
		_hold(key, false)
	await _physics_frames(20)
	_check(player.call("locomotion_state") == &"idle", "releasing keys returns to idle")
	_check(absf(angle_difference(player.get("facing_yaw"), yaw)) < 0.05, "facing is kept when stopped")

	_hold(KEY_SPACE, true)
	_hold(KEY_SPACE, false)
	await _physics_frames(5)
	_check(player.call("locomotion_state") == &"jump", "Space plays jump")
	await _physics_frames(30)
	_check(player.call("locomotion_state") == &"fall", "descending plays fall")
	_hold(KEY_SPACE, true)
	_hold(KEY_SPACE, false)
	await _physics_frames(5)
	_check(player.call("locomotion_state") == &"jump", "Space in mid-air jumps again")
	await _physics_frames(30)
	var seen: Array[StringName] = []
	for i in 90:
		await physics_frame
		seen.append(player.call("locomotion_state"))
	_check(seen.has(&"land") and seen.back() == &"idle", "touchdown plays land, then idle")

	var tree := player.get("tree") as AnimationTree
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	player.call("_input", click)
	await _physics_frames(5)
	_check(tree.get("parameters/attack/active"), "left click swings the sword")
	await _physics_frames(70)
	_check(not tree.get("parameters/attack/active"), "the swing ends on its own")

	var prop := player.get("torch_prop") as Node3D
	var skeleton := player.find_child("Skeleton3D", true, false) as Skeleton3D
	var flame := prop.to_global(Vector3(0, 0.27, 0))
	_check(torch.global_position.distance_to(flame) < 0.05, "torch light sits at the flame")
	_check(torch.global_position.distance_to(skeleton.to_global(skeleton.get_bone_global_pose(skeleton.find_bone("Hand.L")).origin)) < 0.6, "torch light is at the left hand")
	level.toggle_torch()
	_check(torch.visible and prop.visible, "putting the torch away is not instant")
	await _physics_frames(36) # 0.6 s
	_check(not torch.visible and prop.visible, "light goes out before the prop")
	level.toggle_torch() # ignored: still extinguishing
	await _physics_frames(36)
	_check(not torch.visible and not prop.visible, "torch is put away (L during the action is ignored)")
	_check(tree.get("parameters/torch/blend_amount") == 0.0, "left arm is free while unlit")
	level.toggle_torch()
	await _physics_frames(30) # 0.5 s
	_check(prop.visible and not torch.visible, "torch comes out before it lights")
	await _physics_frames(40)
	_check(prop.visible and torch.visible, "torch is lit again")
	_check(level.event_log.any(func(line: String) -> bool: return line.contains("light:torch/toggle: OFF")) and level.event_log.any(func(line: String) -> bool: return line.contains("light:torch/toggle: ON")), "light:torch stimulus logged for OFF and ON")
	player.global_position = start
	await _physics_frames(10)


func _physics_frames(count: int) -> void:
	for i in count:
		await physics_frame


## Presses or releases a key through the real input pipeline.
func _hold(keycode: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.pressed = pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


## The spawn key, K and 4 against one real model. Leaves no stubs behind.
func _check_creature(level: Node, key: Key, archetype: String, marker_name: String) -> void:
	_press_key(level, key)
	_check(level.stubs_root.get_child_count() == 1, "key %s adds one %s stub" % [OS.get_keycode_string(key), archetype])
	var stub: Node3D = level.stubs_root.get_child(0)
	_check(stub.has_method("despawn_log"), "stub has the stub script (despawn_log)")
	_check(stub.get("archetype") == archetype, "stub archetype exported var set")
	var marker := level.get_node("Spawns/" + marker_name) as Node3D
	_check(stub.global_position.distance_to(marker.global_position) < 0.01, "%s stub origin sits on its marker (floor)" % archetype)
	var model: Node3D = stub.get_child(0)
	_check(model.get_script() == CreatureVisual and model.has_method("play_clip"), "%s stub shows a creature visual" % archetype)
	var near_mesh := model.get_node("Near").find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D
	var feet: float = (near_mesh.global_transform * near_mesh.get_aabb()).position.y
	_check(absf(feet - marker.global_position.y) < 0.05, "%s mesh bottom rests on the floor (%.3f)" % [archetype, feet])

	var animations := model.get_node("AnimationPlayer") as AnimationPlayer
	var idle := animations.get_animation(&"idle")
	_check(idle.loop_mode != Animation.LOOP_NONE, "idle clip is a looping clip")
	_check(await _wait_for_clip([model], &"idle"), "a spawned %s plays idle" % archetype)
	await create_timer(idle.length + 0.3).timeout
	_check(await _wait_for_clip([model], &"idle"), "idle still playing after one full length")

	_press_key(level, key)
	var models := [model, level.stubs_root.get_child(1).get_child(0)]
	await _wait_for_clip(models, &"idle")
	for clip: StringName in [&"walk", &"run", &"attack", &"stagger", &"death", &"idle"]:
		_press_key(level, KEY_K)
		_check(await _wait_for_clip(models, clip), "K plays %s on two %ss" % [clip, archetype])
		if clip == &"attack" or clip == &"stagger":
			await create_timer(animations.get_animation(clip).length + 0.3).timeout
			_check(await _wait_for_clip(models, &"idle"), "%s returns to idle on its own" % clip)
		elif clip == &"death":
			await create_timer(animations.get_animation(clip).length + 0.3).timeout
			_check(await _wait_for_clip(models, &"death"), "death holds")

	_press_key(level, KEY_4)
	await process_frame # queue_free is deferred
	_check(level.stubs_root.get_child_count() == 0, "key 4 despawns the %ss" % archetype)
	_press_key(level, key)
	var respawned: Node = level.stubs_root.get_child(0).get_child(0)
	await _wait_for_clip([respawned], &"idle")
	_press_key(level, KEY_K)
	_check(await _wait_for_clip([respawned], &"walk"), "clip cycle restarts after a despawn")
	_press_key(level, KEY_4)
	await process_frame


## The near mesh shadow follows the visibility-range switch of the far model.
## The default creature has no far model, so the near one stands in for it.
func _check_far_switch(level: Node) -> void:
	var model := CreatureVisual.new()
	model.far_model_scene = model.model_scene
	level.add_child(model)
	model.global_position = Vector3(0, 0, 0)
	var near_mesh := model.get_node("Near").find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D
	var far_mesh := model.get_node("Far").find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D
	var previous_camera := root.get_camera_3d()
	var camera := Camera3D.new()
	level.add_child(camera)
	camera.make_current()
	var center := far_mesh.global_transform * far_mesh.get_aabb().get_center()
	# [distance, near mesh casts]: out past 12 + 1 m, back in under 12 - 1 m.
	for step: Array in [[5.0, true], [12.5, true], [13.5, false], [12.5, false], [10.5, true], [16.0, false], [5.0, true]]:
		camera.global_position = center + Vector3(0, 0, step[0])
		await process_frame
		await process_frame
		var casts := near_mesh.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_check(casts == step[1], "camera at %.1f m: near mesh shadow %s" % [step[0], "on" if step[1] else "off"])
	_check(far_mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "far mesh never casts a shadow")
	previous_camera.make_current()
	camera.queue_free()
	model.queue_free()
	await process_frame


## K and 4 with two archetypes alive together. Leaves no stubs behind.
func _check_mixed(level: Node) -> void:
	_press_key(level, KEY_1)
	_press_key(level, KEY_3)
	var models := _stub_models(level)
	await _wait_for_clip(models, &"idle")
	for clip: StringName in [&"walk", &"run", &"attack", &"stagger", &"death", &"idle"]:
		_press_key(level, KEY_K)
		_check(await _wait_for_clip(models, clip), "K plays %s on two archetypes" % clip)
		if clip == &"attack" or clip == &"stagger" or clip == &"death":
			# The two models have their own clip lengths: wait out the longer one.
			var longest := 0.0
			for model: Node in models:
				longest = maxf(longest, (model.get_node("AnimationPlayer") as AnimationPlayer).get_animation(clip).length)
			await create_timer(longest + 0.3).timeout
			var after: StringName = &"death" if clip == &"death" else &"idle"
			_check(await _wait_for_clip(models, after), "both are in %s after %s ends" % [after, clip])
	# Leave the cycle mid-way so the reset below is observable.
	_press_key(level, KEY_K)
	await _wait_for_clip(models, &"walk")
	_press_key(level, KEY_4)
	await process_frame # queue_free is deferred
	_check(level.stubs_root.get_child_count() == 0, "key 4 despawns both archetypes together")
	_press_key(level, KEY_3)
	_press_key(level, KEY_1)
	models = _stub_models(level)
	await _wait_for_clip(models, &"idle")
	_press_key(level, KEY_K)
	_check(await _wait_for_clip(models, &"walk"), "mixed clip cycle restarts after a despawn")
	_press_key(level, KEY_4)
	await process_frame


## The model under each live stub.
func _stub_models(level: Node) -> Array:
	return level.stubs_root.get_children().map(func(stub: Node) -> Node: return stub.get_child(0))


## True once every model's state machine is playing `clip` (1 s timeout).
func _wait_for_clip(models: Array, clip: StringName) -> bool:
	var deadline := Time.get_ticks_msec() + 1000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if models.all(func(model: Node) -> bool:
				var playback: AnimationNodeStateMachinePlayback = model.get_node("AnimationTree").get("parameters/playback")
				return playback.is_playing() and playback.get_current_node() == clip):
			return true
	return false


## Sends a key press through the level's real input handler.
func _press_key(level: Node, keycode: Key, echo := false) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.pressed = true
	event.echo = echo
	level.call("_input", event)


## Three checks per call: WorldEnvironment count, sun, environment settings.
func _check_environment(level: Node, dark: bool, context: String) -> void:
	var label := "%s %s" % [context, "dark" if dark else "bright"]
	var worlds := level.find_children("*", "WorldEnvironment", true, false)
	_check(worlds.size() == 1, "%s: exactly one WorldEnvironment" % label)
	var suns := level.find_children("*", "DirectionalLight3D", true, false)
	_check(suns.size() == (0 if dark else 1) and (dark or suns[0].shadow_enabled), "%s: sun %s" % [label, "absent" if dark else "present with shadows"])
	var world := worlds[0] as WorldEnvironment
	var env := world.environment
	if dark:
		_check(env == level.get("dark_environment") and env.ambient_light_source == Environment.AMBIENT_SOURCE_DISABLED and world.camera_attributes == null, "%s: dark environment, ambient disabled" % label)
	else:
		_check(env.background_mode == Environment.BG_SKY and env.sky != null and env.ambient_light_source == Environment.AMBIENT_SOURCE_SKY and world.camera_attributes != null, "%s: sky background and sky ambient" % label)


## How many of the meshes actually render (own flag and every ancestor's).
func _count_visible(meshes: Array) -> int:
	return meshes.filter(func(mesh: MeshInstance3D) -> bool: return mesh.is_visible_in_tree()).size()