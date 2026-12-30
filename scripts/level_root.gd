extends Node3D
## Root of a procedural multi-level dungeon. Generates on load from the exported
## inputs; R regenerates with the next seed; F8 quits.
## As the current scene it builds behind a loading screen, a couple of frames
## after _ready; instanced under another node it builds at once.
## Player.gd reads get_parent().terrain, so the player is a direct child and
## this root has a `terrain` that stays null: the level is generated meshes only.
##
## Another dungeon type extends this script and overrides _level_noun(),
## _create_layout(), _make_camera() and _dress_level(). For the grid type that
## is grid_build.create(), lid_camera.gd and room fog.

const LevelBuild := preload("res://scripts/dungeon/level_build.gd")
const Layout := preload("res://scripts/dungeon/level_layout.gd")
const Decals := preload("res://scripts/dungeon/grime_decals.gd")
const Fog := preload("res://scripts/dungeon/room_fog.gd")
const Quality := preload("res://scripts/dungeon/quality_tiers.gd")
const TorchVisuals := preload("res://scripts/dungeon/torch_visuals.gd")
const Occluders := preload("res://scripts/dungeon/occluders.gd")
const LevelCamera := preload("res://scripts/dungeon/level_camera.gd")
const LoadingScreen := preload("res://scripts/loading_screen.gd")

## Frames drawn before the build, so the loading screen is on the window, and
## after it, so the first frame of the new level is rendered behind the screen.
const COVER_FRAMES := 2

@warning_ignore("shadowed_global_identifier")
@export var seed: int = 1
@export_range(0.0, 1.0, 0.05) var difficulty := 0.5
@export var dungeon_type: Resource
## Quality tier: Auto detects it (quality_tiers.gd); the others force a tier.
@export_enum("Auto", "Low", "High") var quality := Quality.TIER_AUTO
## Torch flicker amplitude (fraction of the light energy; 0 = steady).
@export_range(0.0, 0.3, 0.01) var flicker_amplitude := 0.12

var terrain: Object = null
var layout: Layout
## level_builder.gd here; a subclass may build something else.
var builder: Node3D
var last_error := ""
var low_quality := false
var torch_visuals: Node
var level_camera: Node
var loading_screen: LoadingScreen
## True from the request for a new level until it is ready to play.
var loading := false

@onready var player: CharacterBody3D = $Player
@onready var info: Label = $HUD/Info
@onready var world_env: WorldEnvironment = $WorldEnvironment


func _ready() -> void:
	Fog.apply_environment(world_env.environment)
	torch_visuals = TorchVisuals.new()
	torch_visuals.name = "TorchVisuals"
	torch_visuals.flicker_amplitude = flicker_amplitude
	add_child(torch_visuals)
	level_camera = _make_camera()
	level_camera.name = "LevelCamera"
	level_camera.attach(player)
	add_child(level_camera)
	loading_screen = LoadingScreen.new()
	loading_screen.name = "LoadingScreen"
	add_child(loading_screen)
	if get_tree().current_scene == self:
		_load()
	else:
		regenerate()


func _input(p_event: InputEvent) -> void:
	if p_event is InputEventKey and p_event.pressed and not p_event.echo:
		if loading and p_event.keycode != KEY_F8:
			return
		match p_event.keycode:
			KEY_L:
				player.toggle_torch()
			KEY_R:
				seed += 1
				if get_tree().current_scene == self:
					_load()
				else:
					regenerate()
			KEY_F8:
				get_tree().quit()


# --- what another dungeon type overrides ---------------------------------------

func _level_noun() -> String:
	return "dungeon"


func _make_camera() -> Node:
	return LevelCamera.new()


func _create_layout(p_on_stage: Callable) -> Dictionary:
	return LevelBuild.create(self, seed, dungeon_type, difficulty, p_on_stage)


func _dress_level() -> void:
	builder.add_child(Decals.build(seed, builder))
	builder.add_child(Fog.build(layout))


## regenerate() behind the loading screen. The player is out of the tree's
## processing and physics until the level is there.
func _load() -> void:
	loading = true
	player.process_mode = Node.PROCESS_MODE_DISABLED
	var view := get_viewport()
	# Nothing to see in 3D until the level is whole.
	view.disable_3d = true
	loading_screen.open(seed, difficulty, "Loading the %s" % _level_noun())
	for i in COVER_FRAMES:
		await get_tree().process_frame
	regenerate()
	view.disable_3d = false
	# Input sent during the build arrives in these frames and is dropped.
	for i in COVER_FRAMES:
		await get_tree().process_frame
	player.process_mode = Node.PROCESS_MODE_INHERIT
	loading_screen.close()
	loading = false


## Replaces the current level. On failure the error is reported and no level is
## built; the player is parked without gravity.
func regenerate() -> void:
	low_quality = Quality.resolve_low(quality)
	if builder:
		remove_child(builder)
		builder.queue_free()
		builder = null
	var on_stage := loading_screen.advance if loading else Callable()
	var result := _create_layout(on_stage)
	layout = result["layout"]
	builder = result["builder"]
	last_error = result["error"]
	if layout == null:
		push_error(last_error)
		info.text = last_error
		player.gravity_enabled = false
		return
	player.gravity_enabled = true
	_dress_level()
	if loading:
		loading_screen.advance("decals")
	var t := Time.get_ticks_usec()
	builder.add_child(Occluders.build(builder))
	builder.timings["occluders"] = (Time.get_ticks_usec() - t) / 1000.0
	if loading:
		loading_screen.advance("occluders")
	torch_visuals.flicker_amplitude = flicker_amplitude
	torch_visuals.setup(player.get_node("torch"), player.get_node("edge_fill"), seed,
			player.torch_prop.get_node("Flame") if player.get("torch_prop") else null)
	Quality.apply(low_quality, builder, world_env.environment, player.get_node("torch"))
	var start := layout.room_position(layout.entrance_id)
	player.global_position = Vector3(start.x, builder.ground_at(Vector2(start.x, start.z), start.y) + 0.1, start.z)
	player.velocity = Vector3.ZERO
	level_camera.setup(builder)
	if loading:
		loading_screen.advance("done")
	var summary := "seed %d   difficulty %.2f   levels %d   rooms %d   groups %d (%d enemies)   path %.0f m (%.0f s)" % [
			seed, layout.params["difficulty"], layout.level_count, layout.rooms.size(), layout.groups.size(),
			layout.member_count(), layout.path_length_m, layout.path_length_m / player.config.walk_speed_mps]
	info.text = summary + "\nWASD move   Shift sprint   Space jump   LMB attack   L torch   R new %s   F8 quit" % _level_noun()
	print("[%s] %s   attempt %d   build ms %s" % [_level_noun(), summary, layout.attempt + 1, builder.timings])
