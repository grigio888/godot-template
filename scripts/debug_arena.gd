extends Node3D
## Greybox debug arena root.
##
## Responsibilities:
## - Terrain contract: Player.gd and Enemy.gd read `get_parent().terrain`
##   (Player.gd then reads `.ocean_enabled` off the terrain object itself,
##   null-guarded), so this script exposes an untyped `terrain` (null here: no
##   Terrain3D in the arena). Player and Enemy must stay DIRECT children of this
##   root for those reads to resolve.
## - Hotkeys: 1/2/3 spawn archetype stubs at the Spawns markers, 4 despawns
##   them all, K steps every spawned creature model to the next animation clip,
##   L toggles the player torch, N emits a noise pulse at the player position,
##   B switches between the bright (default) and dark environment, F8 quits.
## - Places the demo Enemy at Spawns/SpawnA at runtime and sets its chase speed
##   from resources/movement_config.tres (demo/src/Enemy.gd stays read-only;
##   MOVE_SPEED is an @export var assigned here, not edited).
## - Bakes the WHOLE arena (floor, walls, pillars, ramp) navigation mesh at
##   runtime (API pattern from demo/src/RuntimeNavigationBaker.gd) into
##   Arena/FloorNav.
## - Connects every Area3D under Triggers and logs each stimulus event with
##   timestamp + position to stdout and the overlay event log, using the
##   unified taxonomy light:torch / light:lantern / sound:noise /
##   trigger:<area-name> (see _taxonomy_label).

const STUB_SCRIPT := preload("res://scripts/stub_enemy.gd")
const CreatureVisual := preload("res://scripts/creature_visual.gd")
## The K key's cycle order.
const CLIP_ORDER: Array[StringName] = CreatureVisual.CLIPS
const MAX_LOG_ENTRIES := 30

# Archetype definitions. An archetype with a "model_scale" shows an animated
# creature model (origin at its feet); the others are greybox boxes. Box colours
# are deliberately NOT red (the real Enemy owns red).
const ARCHETYPES := {
	"archetype_a": {"model_scale": 0.7, "sense": "sound"},
	"archetype_b": {"color": Color(0.95, 0.75, 0.2), "size": Vector3(0.7, 0.7, 1.3), "sense": "sound + light"},
	"archetype_c": {"model_scale": 1.0, "sense": "light"},
}
const STUB_MARKERS := {
	"archetype_a": "SpawnA",
	"archetype_b": "SpawnB",
	"archetype_c": "SpawnC",
}

# Terrain contract, untyped on purpose. Player.gd guards with
# `get_parent().terrain and get_parent().terrain.ocean_enabled`; null
# short-circuits safely.
var terrain = null

## In-process script-error counter. Every push_error branch below increments
## it; the smoke test asserts it is still 0 after exercising every code path.
## push_warning is deliberately NOT counted: the "unknown archetype" warning is
## an expected, exercised rejection path. The second half of the "no script
## errors" assertion is a grep of the runner's stdout/stderr, see the header of
## tests/debug_arena_smoke.gd.
var script_errors := 0

var event_log: Array[String] = []

## Position of the K key in CLIP_ORDER. Kept here because attack and stagger
## fall back to idle on their own.
var _clip_index := 0
## Archetype -> box mesh, shared by every stub of that archetype.
var _box_meshes := {}

## Environment of the dark state.
@export var dark_environment: Environment

## False = bright (procedural sky + sun), true = dark.
var dark := false

# The bright state is whatever $Environment (demo/components/Environment.tscn)
# ships with; captured here so toggling back restores it exactly.
@onready var world_environment: WorldEnvironment = $Environment/WorldEnvironment
@onready var sun: DirectionalLight3D = $Environment/DirectionalLight3D
@onready var bright_environment: Environment = world_environment.environment
@onready var bright_camera_attributes: CameraAttributes = world_environment.camera_attributes
@onready var player: CharacterBody3D = $Player
@onready var torch: OmniLight3D = $Player/torch
@onready var enemy: CharacterBody3D = $Enemy
## Runtime load (same pattern as debug_player.gd), not a preload const.
@onready var movement_config: MovementConfig = load("res://resources/movement_config.tres") as MovementConfig
@onready var stubs_root: Node3D = $Stubs
@onready var arena: Node3D = $Arena
@onready var floor_nav: NavigationRegion3D = $Arena/FloorNav


func _ready() -> void:
	# Connect every stimulus trigger under Triggers. Loop var stays untyped so
	# the script signal is accessed dynamically.
	for child in $Triggers.get_children():
		if child is Area3D and child.has_signal("stimulus"):
			child.stimulus.connect(_on_stimulus)
	player.torch_light_changed.connect(_on_torch_light_changed)
	# Demo Enemy wiring BEFORE the nav-bake defer below. SpawnC is avoided: it
	# lies inside the entrance Area3D and would fire its stimulus on spawn.
	var enemy_marker := get_node_or_null("Spawns/SpawnA") as Marker3D
	if enemy_marker == null:
		script_errors += 1
		push_error("Missing spawn marker: Spawns/SpawnA")
	else:
		enemy.global_position = enemy_marker.global_position
		enemy.MOVE_SPEED = movement_config.enemy_chase_speed_mps
		_log_event("enemy", "place", "at SpawnA, chase speed %.1f m/s" % enemy.MOVE_SPEED)
	_log_event("arena", "ready", "debug arena initialised (terrain=%s)" % str(terrain))
	# Collision shapes need a physics frame to sync before they can be parsed
	# as navigation source geometry (same defer pattern as RuntimeNavigationBaker).
	await get_tree().physics_frame
	_bake_navigation()


func _input(p_event: InputEvent) -> void:
	if p_event is InputEventKey and p_event.pressed and not p_event.echo:
		match p_event.keycode:
			KEY_1:
				spawn_stub("archetype_a")
			KEY_2:
				spawn_stub("archetype_b")
			KEY_3:
				spawn_stub("archetype_c")
			KEY_4:
				despawn_stubs()
			KEY_K:
				cycle_clip()
			KEY_L:
				toggle_torch()
			KEY_N:
				noise_pulse()
			KEY_B:
				toggle_environment()
			KEY_F8:
				get_tree().quit()


## Spawns one archetype stub at its Spawns marker. Print-only, no AI.
func spawn_stub(archetype: String) -> void:
	if not ARCHETYPES.has(archetype):
		push_warning("Unknown archetype: %s" % archetype)
		return
	var marker_name: String = STUB_MARKERS[archetype]
	var marker := get_node_or_null("Spawns/" + marker_name) as Marker3D
	if marker == null:
		script_errors += 1
		push_error("Missing spawn marker: Spawns/" + marker_name)
		return
	var def: Dictionary = ARCHETYPES[archetype]
	# Untyped so the stub script's exported vars are set dynamically.
	var stub = Node3D.new()
	stub.name = "Stub_" + archetype.capitalize().replace(" ", "")
	stub.set_script(STUB_SCRIPT)
	stub.archetype = archetype
	stub.sense_hint = def["sense"]
	var floor_offset := 0.0
	if def.has("model_scale"):
		var visual := CreatureVisual.new()
		visual.scale = Vector3.ONE * def["model_scale"]
		stub.add_child(visual)
	else:
		var mesh_instance := MeshInstance3D.new()
		mesh_instance.mesh = _box_mesh(archetype)
		stub.add_child(mesh_instance)
		# Sit the box on the floor: raise it by half its height.
		floor_offset = def["size"].y * 0.5
	# Stubs lives at the origin (identity transform), so the local position equals
	# the intended global one; setting local `position` avoids the not-in-tree
	# global_position error and lets the stub's _ready log the correct spot.
	stub.position = marker.global_position + Vector3(0, floor_offset, 0)
	stubs_root.add_child(stub, true)
	_log_event("stub", "spawn", "%s at %s" % [archetype, stub.global_position])


func _box_mesh(archetype: String) -> BoxMesh:
	if not _box_meshes.has(archetype):
		var box := BoxMesh.new()
		box.size = ARCHETYPES[archetype]["size"]
		var material := StandardMaterial3D.new()
		material.albedo_color = ARCHETYPES[archetype]["color"]
		box.material = material
		_box_meshes[archetype] = box
	return _box_meshes[archetype]


## Removes every spawned stub. queue_free is deferred, so count/log first.
func despawn_stubs() -> void:
	var count := stubs_root.get_child_count()
	for stub in stubs_root.get_children():
		if stub.has_method("despawn_log"):
			stub.despawn_log()
		stub.queue_free()
	_clip_index = 0
	_log_event("stub", "despawn", "%d stub(s) removed" % count)


## Plays the next clip on every spawned creature model, wrapping after death.
func cycle_clip() -> void:
	var models: Array[Node] = []
	for stub in stubs_root.get_children():
		if stub.is_queued_for_deletion():
			continue
		for child in stub.get_children():
			if child.has_method("play_clip"):
				models.append(child)
	if models.is_empty():
		return
	_clip_index = (_clip_index + 1) % CLIP_ORDER.size()
	var clip := CLIP_ORDER[_clip_index]
	for model in models:
		model.play_clip(clip)
	_log_event("creature", "clip", "%s on %d creature model(s)" % [clip, models.size()])


## Unified stimulus taxonomy for logs and stdout prints: "light:torch",
## "light:lantern", "sound:noise", "trigger:<area-name>". The scene payload
## stays the raw event_type ("entrance"/"lantern") so the trigger's signal
## contract stays valid; the mapping happens here at display time. The lantern
## is a light fixture, so it joins the torch in the "light:" family; area
## triggers map to "trigger:<event_type>".
func _taxonomy_label(event_type: String) -> String:
	match event_type:
		"lantern":
			return "light:lantern"
		_:
			return "trigger:" + event_type


## Asks the player to take out / put away the torch (starts lit). With torch
## animations the light changes part-way through; the stimulus is logged then.
func toggle_torch() -> void:
	player.toggle_torch()


func _on_torch_light_changed(is_on: bool) -> void:
	var state := "ON" if is_on else "OFF"
	print("[%s] [stimulus] light:torch toggled -> %s | player at %s" % [_timestamp(), state, player.global_position])
	_log_event("light:torch", "toggle", "%s | player at %s" % [state, player.global_position])


## Switches bright <-> dark. One WorldEnvironment swaps its resources; the sun
## leaves the tree in the dark state. Player, torch and lantern are untouched.
func toggle_environment() -> void:
	dark = not dark
	if dark:
		$Environment.remove_child(sun)
		world_environment.environment = dark_environment
		world_environment.camera_attributes = null
	else:
		$Environment.add_child(sun)
		world_environment.environment = bright_environment
		world_environment.camera_attributes = bright_camera_attributes
	_log_event("environment", "toggle", "DARK" if dark else "BRIGHT")


func _notification(p_what: int) -> void:
	# A sun detached by the dark state would leak when the arena is freed.
	if p_what == NOTIFICATION_PREDELETE and is_instance_valid(sun) and sun.get_parent() == null:
		sun.free()


## Emits a noise pulse at the player position (print-only; no audio graph).
func noise_pulse() -> void:
	print("[%s] [stimulus] sound:noise pulse at %s" % [_timestamp(), player.global_position])
	_log_event("sound:noise", "pulse", "at player %s" % player.global_position)


## Logs every stimulus trigger event (taxonomy label, phase, body name, position).
func _on_stimulus(event_type: String, phase: String, body: Node3D) -> void:
	var body_pos := body.global_position
	var label := _taxonomy_label(event_type)
	var entry := "%s %s: body=%s pos=%s" % [label, phase, body.name, body_pos]
	print("[%s] [stimulus] %s" % [_timestamp(), entry])
	_log_event(label, phase, "body=%s pos=%s" % [body.name, body_pos])


## Bakes the WHOLE arena (floor, walls, pillars, ramp) into Arena/FloorNav at
## runtime. Template values mirror demo/CodeGeneratedDemo.tscn (static-physics
## parsing, agent height 2.0, max slope 30 degrees); API mirrors
## demo/src/RuntimeNavigationBaker.gd.
##
## Parsing $Arena instead of just $Arena/Floor carves holes around the pillars
## and puts the ramp faces on the mesh, so the enemy can path AROUND obstacles
## instead of stalling against them. use_edge_connections=false switches the
## agent to region pathfinding, which also avoids a pillar stall (with edge
## connections on the agent stalls at a pillar; with them off it reaches the
## player).
##
## Surface heights: parse_source_geometry_data bakes geometry in the PARSED
## NODE's local frame and lifts each surface by agent_radius (0.5). The arena
## root has an identity transform and the floor top is y=0, so floor polygons
## land at exactly y=0.5.
func _bake_navigation() -> void:
	var template := NavigationMesh.new()
	template.geometry_parsed_geometry_type = 1 # parse static physics shapes
	template.agent_height = 2.0
	template.agent_max_slope = 30.0
	var source := NavigationMeshSourceGeometryData3D.new()
	NavigationServer3D.parse_source_geometry_data(template, source, arena)
	if not source.has_data():
		push_warning("No source geometry under Arena: navigation not baked")
		return
	var mesh := template.duplicate()
	NavigationServer3D.bake_from_source_geometry_data(mesh, source)
	floor_nav.use_edge_connections = false
	floor_nav.navigation_mesh = mesh
	_log_event("nav", "bake", "%d polygons on Arena/FloorNav" % mesh.get_polygon_count())


## HH:MM:SS timestamp shared by the overlay event log and the stdout stimulus
## prints.
func _timestamp() -> String:
	var d := Time.get_datetime_dict_from_system()
	return "%02d:%02d:%02d" % [d["hour"], d["minute"], d["second"]]


## Appends a timestamped entry to the overlay event log and trims it.
func _log_event(event_type: String, phase: String, detail: String) -> void:
	event_log.append("[%s] %s/%s: %s" % [_timestamp(), event_type, phase, detail])
	while event_log.size() > MAX_LOG_ENTRIES:
		event_log.pop_front()
