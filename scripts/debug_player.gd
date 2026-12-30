extends "res://demo/src/Player.gd"
## Debug arena and level player controller.
##
## Replaces the demo Player's hardcoded locomotion with values from the
## shared config (resources/movement_config.tres, scripts/movement_config.gd):
## walk/sprint speeds, gravity and the jump launch speed all come from the
## config — nothing movement-related is hardcoded here.
##
## Why _physics_process/_input are reimplemented instead of calling super():
##  1. get_camera_relative_input() MUTATES velocity inline (jump boost,
##     flight, speed adjusters), so it cannot be reused as a pure reader;
##  2. _input zeroes velocity.y when Q/E/SPACE are RELEASED, which would
##     cancel a jump mid-air.
## Both are reimplemented cleanly below; super()._input() is NEVER called.
##
## Preserved from the base: Q/E debug flight, the KP_ADD/KP_SUBTRACT +
## mouse-wheel speed adjusters (retargeted to a speed_scale multiplier so
## the config stays the source of truth), the V/G/C toggles and the ocean
## terrain clamp parity.
##
## Visual contract: the white capsule mesh ($Body) is hidden and a model is
## shown as $Model instead. First person hides/shows every one of the model's
## mesh nodes, see _sync_first_person_visual. The base's `first_person` setter
## cannot be shadowed (GDScript forbids redeclaring parent members) and re-shows
## $Body when leaving first person, so the sync re-hides it.

const SCALE_MIN := 0.1
const SCALE_MAX := 10.0
## Adjuster step sizes mirror the base class deltas (±0.5 per physics frame
## for KP_ADD/KEY_EQUAL/KP_SUBTRACT/KEY_MINUS, ±5 per wheel notch); they
## scale the config speeds instead of replacing them.
const KEY_ADJ_STEP := 0.5
const WHEEL_ADJ_STEP := 5.0
## Point of the head the camera distance is measured to, above the feet.
const HEAD_M := 2.25
## Width of the materials' distance-fade range: so wide that the distance of a
## pixel makes no difference, and the whole character dithers by one amount.
const DITHER_RANGE_M := 10000.0

@export_group("Camera fade")
## Camera-to-head distance (m) at which the character starts to fade.
@export var fade_start_m := 1.6
## Distance (m) at and below which it is at its faintest.
@export var fade_end_m := 0.6
## Opacity at fade_end_m and closer (1 = opaque, 0 = invisible).
@export_range(0.0, 1.0, 0.05) var fade_min_opacity := 0.15
## How fast the opacity follows the distance (per second), so that a camera
## that jumps in or out does not make the character pop.
@export var fade_rate := 12.0
@export_group("")

## Speed multiplier applied on top of the config walk/sprint speeds (the
## KP_ADD/KP_SUBTRACT/wheel adjuster target, like the base's MOVE_SPEED).
var speed_scale := 1.0

@onready var config: MovementConfig = load("res://resources/movement_config.tres") as MovementConfig
@onready var camera: Camera3D = %Camera3D
@onready var model_root: Node3D = $Model
## Every mesh node under the model instance.
var model_meshes: Array[MeshInstance3D] = []
## The meshes faded near the camera.
var fade_meshes: Array[MeshInstance3D] = []
var opacity := 1.0
## Own copies of the faded meshes' materials, with the dithered fade on.
var _fade_materials: Array[BaseMaterial3D] = []
## Per faded mesh, a shadow-only twin: dithering would thin the shadow too.
## Kept outside $Model, which holds only the meshes that are drawn.
var _shadow_casters: Array[MeshInstance3D] = []

func _ready() -> void:
	model_meshes = _collect_meshes(model_root)
	fade_meshes = model_meshes
	_sync_first_person_visual()
	# After whatever moves the camera (level_camera.gd runs at 100).
	process_priority = 101


func _process(p_delta: float) -> void:
	var target := opacity_at(camera.global_position.distance_to(global_position + Vector3.UP * HEAD_M))
	opacity = lerpf(opacity, target, 1.0 - exp(-fade_rate * p_delta))
	if absf(opacity - target) < 0.005:
		opacity = target
	_apply_opacity()


func _apply_opacity() -> void:
	if _shadow_casters.is_empty():
		_setup_fade()
	# The material draws the share smoothstep(min, max, distance) of the pixels;
	# this is the inverse smoothstep, to place the range so that it is `opacity`.
	var at := 0.5 - sin(asin(1.0 - 2.0 * opacity) / 3.0)
	for material in _fade_materials:
		material.distance_fade_min_distance = -at * DITHER_RANGE_M
		material.distance_fade_max_distance = (1.0 - at) * DITHER_RANGE_M
	var faded := opacity < 1.0
	for i in fade_meshes.size():
		fade_meshes[i].cast_shadow = (GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if faded
				else GeometryInstance3D.SHADOW_CASTING_SETTING_ON)
		var caster := _shadow_casters[i]
		caster.visible = faded and fade_meshes[i].is_visible_in_tree()
		if caster.visible:
			caster.global_transform = fade_meshes[i].global_transform


## On the first frame, once every mesh and prop is in place. The fade stays on
## while solid (it discards nothing then), so no shader is compiled mid-game.
func _setup_fade() -> void:
	var casters := Node3D.new()
	casters.name = "ShadowCasters"
	add_child(casters)
	for mesh in fade_meshes:
		var caster := MeshInstance3D.new()
		caster.mesh = mesh.mesh
		caster.skin = mesh.skin
		caster.layers = mesh.layers
		caster.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		casters.add_child(caster)
		if mesh.skin:
			caster.skeleton = caster.get_path_to(mesh.get_node(mesh.skeleton))
		_shadow_casters.append(caster)
		for surface in mesh.mesh.get_surface_count():
			var source := mesh.get_active_material(surface)
			if not source is BaseMaterial3D:
				continue
			var material := source.duplicate() as BaseMaterial3D
			material.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
			mesh.set_surface_override_material(surface, material)
			_fade_materials.append(material)


## Opacity for a camera p_distance m from the head: a smoothstep from
## fade_min_opacity at fade_end_m up to 1 at fade_start_m.
func opacity_at(p_distance: float) -> float:
	return lerpf(fade_min_opacity, 1.0, smoothstep(fade_end_m, fade_start_m, p_distance))


func _physics_process(p_delta: float) -> void:
	var direction: Vector3 = _camera_relative_input()
	var target_speed: float = config.sprint_speed_mps if Input.is_key_pressed(KEY_SHIFT) else config.walk_speed_mps
	var h_veloc: Vector2 = Vector2(direction.x, direction.z).normalized() * target_speed * speed_scale
	velocity.x = h_veloc.x
	velocity.z = h_veloc.y
	# Debug flight (Q/E) overrides gravity while held — an elif chain so the
	# two never fight each other (the base applied both every frame).
	if Input.is_key_pressed(KEY_Q):
		velocity.y = -config.sprint_speed_mps
	elif Input.is_key_pressed(KEY_E):
		velocity.y = config.sprint_speed_mps
	elif gravity_enabled:
		velocity.y -= config.gravity_mps2 * p_delta
	# Speed adjusters: scale the config speeds, clamped like the base's
	# MOVE_SPEED adjuster but on the multiplier, so the config stays truth.
	if Input.is_key_pressed(KEY_KP_ADD) or Input.is_key_pressed(KEY_EQUAL):
		speed_scale = clampf(speed_scale + KEY_ADJ_STEP, SCALE_MIN, SCALE_MAX)
	elif Input.is_key_pressed(KEY_KP_SUBTRACT) or Input.is_key_pressed(KEY_MINUS):
		speed_scale = clampf(speed_scale - KEY_ADJ_STEP, SCALE_MIN, SCALE_MAX)
	move_and_slide()
	# Ocean walk parity with the base (terrain is null in the debug arena;
	# the guard short-circuits exactly like the base's).
	if get_parent().terrain and get_parent().terrain.ocean_enabled:
		position.y = max(3, position.y)
	_sync_first_person_visual()


## Side-effect-free camera-relative input (the base's equivalent mutates
## velocity inline and cannot be reused as a reader).
func _camera_relative_input() -> Vector3:
	var input_dir := Vector3.ZERO
	if Input.is_key_pressed(KEY_A): # Left
		input_dir -= camera.global_transform.basis.x
	if Input.is_key_pressed(KEY_D): # Right
		input_dir += camera.global_transform.basis.x
	if Input.is_key_pressed(KEY_W): # Forward
		input_dir -= camera.global_transform.basis.z
	if Input.is_key_pressed(KEY_S): # Backward
		input_dir += camera.global_transform.basis.z
	return input_dir


func _input(p_event: InputEvent) -> void:
	if p_event is InputEventMouseButton and p_event.pressed:
		if p_event.button_index == MOUSE_BUTTON_WHEEL_UP:
			speed_scale = clampf(speed_scale + WHEEL_ADJ_STEP, SCALE_MIN, SCALE_MAX)
		elif p_event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			speed_scale = clampf(speed_scale - WHEEL_ADJ_STEP, SCALE_MIN, SCALE_MAX)
	elif p_event is InputEventKey and p_event.pressed and not p_event.echo:
		match p_event.keycode:
			KEY_SPACE:
				# Jump fires ONCE on the press edge: the config's launch speed
				# (apex = v0^2 / 2g), never a held repeat like the base's
				# per-frame boost.
				velocity.y = config.jump_launch_speed()
			KEY_V:
				first_person = !first_person
				_sync_first_person_visual()
			KEY_G:
				gravity_enabled = !gravity_enabled
			KEY_C:
				collision_enabled = !collision_enabled
	# Deliberately NO release handling: the base zeroes velocity.y when
	# Q/E/SPACE are released, cancelling a jump mid-air. Release does nothing.


## Keeps the debug visual contract no matter HOW first_person flips (the V
## key, a direct property write, the inspector): the capsule mesh $Body stays
## hidden (the model replaces it) and the model meshes follow the base's
## rule: visible in third person, hidden in first person. The base setter
## re-shows $Body when leaving first person, so this re-hides it.
func _sync_first_person_visual() -> void:
	$Body.visible = false
	for mesh in model_meshes:
		if mesh.visible == first_person:
			mesh.visible = not first_person


## Collects every MeshInstance3D under `node` (the model's mesh nodes).
func _collect_meshes(node: Node) -> Array[MeshInstance3D]:
	var meshes: Array[MeshInstance3D] = []
	if node is MeshInstance3D:
		meshes.append(node as MeshInstance3D)
	for child in node.get_children():
		meshes.append_array(_collect_meshes(child))
	return meshes
