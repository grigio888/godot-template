extends "res://scripts/debug_player.gd"
## Animated player: shows a rigged model, turns it toward the movement direction
## and handles the sword swing and the hand-held torch. Locomotion itself is
## inherited unchanged from scripts/debug_player.gd.
##
## The model is model_scene, added as $Model unless the scene already has one.
## Clip and bone names are exports. Torch and attack animations are optional: a
## clip the model lacks is skipped, so the torch then switches at once and the
## swing does nothing. The sword and torch are primitive meshes attached to the
## socket bones; a missing bone means no prop.
##
## AnimationTree (built in _build_tree):
##   move (state machine: idle/walk/run/jump/jump_again/fall/land)
##   -> torch (left-arm Blend2: light / hold / extinguish; only with torch clips)
##   -> attack (upper-body OneShot; only with an attack clip) -> output
##
## Input overlap rule: the torch layer owns the left arm and the attack layer
## owns spine and right arm, so L and left click may overlap freely. Within a
## layer, a new request is ignored until the running action has finished.
## Visual only: the sword does no hit detection.

## Emitted when the torch light actually turns on or off.
signal torch_light_changed(is_on: bool)

enum TorchState { LIT, LIGHTING, UNLIT, EXTINGUISHING }

const MOVE_EPSILON := 0.2
## Render layer (1-20) of the model and its props. The hand-held torch skips it
## when casting shadows; every other light treats it as before.
const CHARACTER_RENDER_LAYER := 20

# Tuning proposals (seconds).
const BLEND_LOCOMOTION := 0.15
const BLEND_AIR := 0.1
const BLEND_LAND := 0.06
const ARM_FADE := 0.15
const ATTACK_FADE_IN := 0.08
const ATTACK_FADE_OUT := 0.15
## Off the floor this long (without a jump) before the fall clip starts.
const FALL_DELAY := 0.1
## While moving, landing gives way to walk/run after this long.
const LAND_MOVING_TIME := 0.08
const TORCH_PROP_SHOW_AT := 0.35
const TORCH_LIGHT_ON_AT := 0.7
const TORCH_LIGHT_OFF_AT := 0.4
const TORCH_PROP_HIDE_AT := 0.8

## Flame position above the torch's handle centre (prop units).
const FLAME_HEIGHT := 0.27
## Wall pull-back of the torch light (tuning proposals): the clearance kept in
## front of a wall (m; the light's size is 0.1) and how fast it moves in and
## back out (m/s). Rays to either side of the flame start the pull early, so it
## eases in before a rock edge arrives. A wall on the flame's own ray applies at
## once, so the light is never behind it.
const LIGHT_WALL_CLEARANCE := 0.15
const LIGHT_PULL_IN_SPEED := 2.0
const LIGHT_RELEASE_SPEED := 0.6
const LIGHT_FAN_STEP := deg_to_rad(7.5)
const LIGHT_FAN_SIDE_RAYS := 4

@export_group("Model")
@export var model_scene: PackedScene = preload("res://assets/models/player.glb")
## Uniform scale of the model: the default model is 60.446 units tall and the
## player is 2.5 m.
@export var model_scale := 0.0413593
## Yaw that turns the model to face -Z (the default model faces +Z).
@export var model_yaw_deg := 180.0
## Puts the model's soles at the origin and its body on the capsule axis.
@export var model_offset := Vector3(0.0, 0.0175945, 0.0801432)
## State -> animation name in the model.
@export var clips: Dictionary = {
	&"idle": &"idle",
	&"walk": &"walk",
	&"run": &"run",
	&"jump": &"jump",
	&"fall": &"fall",
	&"land": &"land",
	&"attack": &"attack_right",
	&"torch_hold": &"torch_hold_left",
	&"torch_light": &"torch_light",
	&"torch_extinguish": &"torch_extinguish",
}
## Clip authoring speeds (m/s): playback scale = speed / authored speed.
@export var walk_clip_speed := 5.0
@export var run_clip_speed := 9.4
@export_group("Bones")
## The default model has a socket bone at each grip.
@export var torch_bone := "TorchSocket.L"
@export var sword_bone := "WeaponSocket.R"
## Bones driven by the torch layer and by the attack layer.
@export var torch_arm_bones: PackedStringArray = ["UpperArm.L", "LowerArm.L", "Hand.L", "TorchSocket.L"]
@export var attack_bones: PackedStringArray = [
	"Spine", "Chest", "UpperArm.R", "LowerArm.R", "Hand.R", "WeaponSocket.R"]
@export_group("Props")
## Rotation of each prop in its socket bone's space. A prop has its grip at the
## origin and points along +Y. In the idle pose the default holds the blade
## forward-down; in the torch pose the torch is upright, tipped 10 deg forward.
@export var sword_rotation := Quaternion(0.604907, 0.110683, 0.487782, 0.619601)
@export var torch_rotation := Quaternion(0.551974, 0.353009, -0.474949, 0.58748)
## Model units per prop unit.
@export var prop_scale := 35.4
@export_group("")

var torch_state := TorchState.LIT
var tree: AnimationTree
var sword_prop: Node3D
var torch_prop: Node3D
## Yaw of the model, 0 = facing -Z.
var facing_yaw := 0.0
## How far (m) the torch light is currently held back from the flame.
var light_pullback := 0.0

var _flame: Marker3D
var _animations: AnimationPlayer
var _skeleton: Skeleton3D
var _model_base: Transform3D
var _torch_time := 0.0
var _arm_weight := 1.0
var _attack_time_left := 0.0
var _air_time := 0.0
var _land_time := 0.0
var _jump_requested := false
## Logical locomotion state (what was last requested from the state machine).
var _move_state := &"idle"

@onready var torch_light: OmniLight3D = $torch


## Runs before the @onready variables are read, so $Model exists for them.
func _enter_tree() -> void:
	if has_node("Model") or model_scene == null:
		return
	var model := model_scene.instantiate() as Node3D
	model.name = "Model"
	model.transform = Transform3D(Basis(Vector3.UP, deg_to_rad(model_yaw_deg))
			.scaled(Vector3.ONE * model_scale), model_offset)
	add_child(model)


func _ready() -> void:
	super()
	_model_base = model_root.transform
	_animations = model_root.find_child("AnimationPlayer", true, false) as AnimationPlayer
	_skeleton = model_root.find_child("Skeleton3D", true, false) as Skeleton3D
	sword_prop = _attach_prop(_sword_mesh(), sword_bone, sword_rotation)
	torch_prop = _attach_prop(_torch_mesh(), torch_bone, torch_rotation)
	if torch_prop:
		# The light keeps its scene settings; only its position follows the
		# flame (see _place_torch_light).
		_flame = Marker3D.new()
		_flame.name = "Flame"
		_flame.position = Vector3(0, FLAME_HEIGHT, 0)
		torch_prop.add_child(_flame)
	# The body and both props; the flame effects hang from the light, not here.
	fade_meshes = _collect_meshes(model_root)
	for mesh in fade_meshes:
		mesh.layers = 1 << (CHARACTER_RENDER_LAYER - 1)
	torch_light.shadow_caster_mask &= ~(1 << (CHARACTER_RENDER_LAYER - 1))
	_build_tree()


func _physics_process(p_delta: float) -> void:
	super(p_delta)
	_update_facing(p_delta)
	_update_locomotion(p_delta)
	_update_torch(p_delta)
	_place_torch_light(p_delta)
	_attack_time_left = maxf(_attack_time_left - p_delta, 0.0)


func _input(p_event: InputEvent) -> void:
	# Third person only: V never reaches the first_person toggle.
	if p_event is InputEventKey and p_event.keycode == KEY_V:
		return
	super(p_event)
	if p_event is InputEventKey and p_event.pressed and not p_event.echo and p_event.keycode == KEY_SPACE:
		_jump_requested = true
	elif p_event is InputEventMouseButton and p_event.pressed and p_event.button_index == MOUSE_BUTTON_LEFT:
		attack()


## Swings the sword. Ignored while a swing is already playing, or without an
## attack clip.
func attack() -> void:
	if _attack_time_left > 0.0 or not has_clip(&"attack"):
		return
	_attack_time_left = _animations.get_animation(clips[&"attack"]).length
	tree.set("parameters/attack/request", AnimationNodeOneShot.ONE_SHOT_REQUEST_FIRE)


## Puts the torch away or takes it out. Ignored while either is still playing.
func toggle_torch() -> void:
	match torch_state:
		TorchState.LIT:
			if not _has_torch_clips():
				_switch_torch(false)
				return
			torch_state = TorchState.EXTINGUISHING
			_arm_playback().start(&"extinguish")
		TorchState.UNLIT:
			if not _has_torch_clips():
				_switch_torch(true)
				return
			torch_state = TorchState.LIGHTING
			_arm_playback().start(&"light")
		_:
			return
	_torch_time = 0.0


## Current locomotion state name (idle, walk, run, jump, fall or land).
func locomotion_state() -> StringName:
	return &"jump" if _move_state == &"jump_again" else _move_state


## True if the model has the animation mapped to the state p_key.
func has_clip(p_key: StringName) -> bool:
	return _animations.has_animation(clips.get(p_key, p_key))


func _has_torch_clips() -> bool:
	return has_clip(&"torch_hold") and has_clip(&"torch_light") and has_clip(&"torch_extinguish")


## The torch without its animations.
func _switch_torch(p_on: bool) -> void:
	torch_state = TorchState.LIT if p_on else TorchState.UNLIT
	if torch_prop:
		torch_prop.visible = p_on
	_set_light(p_on)


func _update_facing(p_delta: float) -> void:
	var direction := _camera_relative_input()
	if Vector2(direction.x, direction.z).length() > 0.01:
		var target := atan2(-direction.x, -direction.z)
		facing_yaw = lerp_angle(facing_yaw, target, 1.0 - exp(-config.turn_speed * p_delta))
	model_root.transform = Transform3D(Basis(Vector3.UP, facing_yaw), Vector3.ZERO) * _model_base


func _update_locomotion(p_delta: float) -> void:
	var speed := Vector2(velocity.x, velocity.z).length()
	var moving := speed > MOVE_EPSILON
	var grounded := is_on_floor()
	_air_time = 0.0 if grounded else _air_time + p_delta
	var next := _move_state
	var airborne := _move_state in [&"jump", &"jump_again", &"fall"]
	if _jump_requested:
		# Alternate between two identical states so a mid-air jump cross-fades.
		next = &"jump_again" if _move_state == &"jump" else &"jump"
		_jump_requested = false
	elif not grounded:
		if _move_state in [&"jump", &"jump_again"]:
			if velocity.y <= 0.0:
				next = &"fall"
		elif _air_time >= FALL_DELAY:
			next = &"fall"
	else:
		if airborne:
			next = &"land"
			_land_time = 0.0
		elif _move_state == &"land":
			_land_time += p_delta
			var done := _land_time >= _animations.get_animation(_clip_for(&"land")).length
			if done or (moving and _land_time >= LAND_MOVING_TIME):
				next = _ground_state(moving)
		else:
			next = _ground_state(moving)
	if next != _move_state:
		_move_state = next
		(tree.get("parameters/move/playback") as AnimationNodeStateMachinePlayback).travel(next)
	tree.set("parameters/move/walk/scale/scale", speed / walk_clip_speed)
	tree.set("parameters/move/run/scale/scale", speed / run_clip_speed)


func _ground_state(moving: bool) -> StringName:
	if not moving:
		return &"idle"
	return &"run" if Input.is_key_pressed(KEY_SHIFT) else &"walk"


func _update_torch(p_delta: float) -> void:
	if not _has_torch_clips():
		return
	_torch_time += p_delta
	match torch_state:
		TorchState.LIGHTING:
			if _torch_time >= TORCH_PROP_SHOW_AT and torch_prop:
				torch_prop.visible = true
			if _torch_time >= TORCH_LIGHT_ON_AT:
				_set_light(true)
			if _torch_time >= _animations.get_animation(clips[&"torch_light"]).length:
				torch_state = TorchState.LIT
				_arm_playback().travel(&"hold")
		TorchState.EXTINGUISHING:
			if _torch_time >= TORCH_LIGHT_OFF_AT:
				_set_light(false)
			if _torch_time >= TORCH_PROP_HIDE_AT and torch_prop:
				torch_prop.visible = false
			if _torch_time >= _animations.get_animation(clips[&"torch_extinguish"]).length:
				torch_state = TorchState.UNLIT
	_arm_weight = move_toward(_arm_weight, 0.0 if torch_state == TorchState.UNLIT else 1.0, p_delta / ARM_FADE)
	tree.set("parameters/torch/blend_amount", _arm_weight)


## Puts the light on the flame, or just short of a wall between the body axis
## and the flame.
func _place_torch_light(p_delta: float) -> void:
	if torch_prop == null:
		return
	# Read the bone itself: the BoneAttachment3D only catches up later in the frame.
	var socket := _skeleton.get_bone_global_pose(_skeleton.find_bone(torch_bone))
	var flame: Vector3 = _skeleton.global_transform * socket * torch_prop.transform * _flame.position
	var axis := Vector3(global_position.x, flame.y, global_position.z)
	var reach := axis.distance_to(flame)
	var direction := axis.direction_to(flame)
	var needed := _wall_intrusion(axis, direction, reach)
	var coming := needed
	for i in range(1, LIGHT_FAN_SIDE_RAYS + 1):
		var weight := 1.0 - i / (LIGHT_FAN_SIDE_RAYS + 1.0)
		for side: float in [-1.0, 1.0]:
			var turned := direction.rotated(Vector3.UP, side * i * LIGHT_FAN_STEP)
			coming = maxf(coming, _wall_intrusion(axis, turned, reach) * weight)
	var speed := LIGHT_PULL_IN_SPEED if coming > light_pullback else LIGHT_RELEASE_SPEED
	light_pullback = maxf(needed, move_toward(light_pullback, coming, speed * p_delta))
	torch_light.global_position = flame - direction * minf(light_pullback, reach)


## How far (m) a point `p_reach` along `p_direction` would have to move back to
## keep the wall clearance; 0 if no wall is that close.
func _wall_intrusion(p_axis: Vector3, p_direction: Vector3, p_reach: float) -> float:
	var end := p_axis + p_direction * (p_reach + LIGHT_WALL_CLEARANCE)
	var query := PhysicsRayQueryParameters3D.create(p_axis, end, collision_mask, [get_rid()])
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return 0.0
	return clampf(p_reach + LIGHT_WALL_CLEARANCE - p_axis.distance_to(hit["position"]), 0.0, p_reach)


func _set_light(is_on: bool) -> void:
	if torch_light.visible == is_on:
		return
	torch_light.visible = is_on
	torch_light_changed.emit(is_on)


func _arm_playback() -> AnimationNodeStateMachinePlayback:
	return tree.get("parameters/arm/playback")


## Null if the model has no such bone.
func _attach_prop(p_prop: Node3D, p_bone: String, p_rotation: Quaternion) -> Node3D:
	if _skeleton.find_bone(p_bone) < 0:
		p_prop.free()
		return null
	var attachment := BoneAttachment3D.new()
	attachment.name = p_bone.replace(".", "_")
	_skeleton.add_child(attachment)
	attachment.bone_name = p_bone
	p_prop.transform = Transform3D(Basis(p_rotation.normalized()).scaled(Vector3.ONE * prop_scale), Vector3.ZERO)
	attachment.add_child(p_prop)
	return p_prop


## Grip at the origin, blade along +Y.
func _sword_mesh() -> Node3D:
	var sword := Node3D.new()
	sword.name = "Sword"
	var steel := _material(Color(0.62, 0.64, 0.68), 0.8, 0.35)
	var leather := _material(Color(0.22, 0.13, 0.08), 0.0, 0.8)
	_part(sword, _box(Vector3(0.035, 0.16, 0.035)), leather, 0.0)
	_part(sword, _box(Vector3(0.17, 0.03, 0.04)), steel, 0.095)
	_part(sword, _box(Vector3(0.045, 0.56, 0.012)), steel, 0.39)
	return sword


## Grip at the origin, head along +Y.
func _torch_mesh() -> Node3D:
	var torch := Node3D.new()
	torch.name = "Torch"
	_part(torch, _cylinder(0.018, 0.4), _material(Color(0.3, 0.19, 0.1), 0.0, 0.9), 0.02)
	_part(torch, _cylinder(0.036, 0.09), _material(Color(0.07, 0.05, 0.04), 0.0, 1.0), 0.22)
	return torch


func _box(p_size: Vector3) -> BoxMesh:
	var mesh := BoxMesh.new()
	mesh.size = p_size
	return mesh


func _cylinder(p_radius: float, p_height: float) -> CylinderMesh:
	var mesh := CylinderMesh.new()
	mesh.top_radius = p_radius
	mesh.bottom_radius = p_radius
	mesh.height = p_height
	mesh.radial_segments = 8
	mesh.rings = 1
	return mesh


func _material(p_colour: Color, p_metallic: float, p_roughness: float) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = p_colour
	material.metallic = p_metallic
	material.roughness = p_roughness
	return material


func _part(p_parent: Node3D, p_mesh: PrimitiveMesh, p_material: Material, p_y: float) -> void:
	var part := MeshInstance3D.new()
	p_mesh.material = p_material
	part.mesh = p_mesh
	part.position.y = p_y
	p_parent.add_child(part)


## The mapped animation of a locomotion state, or idle's if the model lacks it.
func _clip_for(p_state: StringName) -> StringName:
	return clips[p_state] if has_clip(p_state) else clips[&"idle"]


func _build_tree() -> void:
	# Some importers leave locomotion clips unlooped. In memory only.
	for state: StringName in [&"idle", &"walk", &"run", &"fall"]:
		_animations.get_animation(_clip_for(state)).loop_mode = Animation.LOOP_LINEAR

	var move := AnimationNodeStateMachine.new()
	move.add_node(&"idle", _clip(_clip_for(&"idle")))
	move.add_node(&"walk", _scaled_clip(_clip_for(&"walk")))
	move.add_node(&"run", _scaled_clip(_clip_for(&"run")))
	move.add_node(&"jump", _clip(_clip_for(&"jump")))
	move.add_node(&"jump_again", _clip(_clip_for(&"jump")))
	move.add_node(&"fall", _clip(_clip_for(&"fall")))
	move.add_node(&"land", _clip(_clip_for(&"land")))
	var states: Array[StringName] = [&"idle", &"walk", &"run", &"jump", &"jump_again", &"fall", &"land"]
	for from in states:
		for to in states:
			if from == to:
				continue
			var fade := BLEND_LOCOMOTION
			if to == &"land":
				fade = BLEND_LAND
			elif to in [&"jump", &"jump_again", &"fall"]:
				fade = BLEND_AIR
			_link(move, from, to, fade)
	_link(move, &"Start", &"idle", 0.0)

	var root := AnimationNodeBlendTree.new()
	root.add_node(&"move", move)
	var last := &"move"

	if _has_torch_clips():
		var arm := AnimationNodeStateMachine.new()
		arm.add_node(&"hold", _clip(clips[&"torch_hold"]))
		arm.add_node(&"light", _clip(clips[&"torch_light"]))
		arm.add_node(&"extinguish", _clip(clips[&"torch_extinguish"]))
		_link(arm, &"Start", &"hold", 0.0)
		_link(arm, &"light", &"hold", BLEND_LOCOMOTION)
		var torch_blend := AnimationNodeBlend2.new()
		_filter(torch_blend, torch_arm_bones)
		root.add_node(&"arm", arm)
		root.add_node(&"torch", torch_blend)
		root.connect_node(&"torch", 0, last)
		root.connect_node(&"torch", 1, &"arm")
		last = &"torch"

	if has_clip(&"attack"):
		var shot := AnimationNodeOneShot.new()
		shot.fadein_time = ATTACK_FADE_IN
		shot.fadeout_time = ATTACK_FADE_OUT
		_filter(shot, attack_bones)
		root.add_node(&"swing", _clip(clips[&"attack"]))
		root.add_node(&"attack", shot)
		root.connect_node(&"attack", 0, last)
		root.connect_node(&"attack", 1, &"swing")
		last = &"attack"

	root.connect_node(&"output", 0, last)

	tree = AnimationTree.new()
	tree.name = "AnimationTree"
	tree.tree_root = root
	tree.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_PHYSICS
	# Pose first, so the torch light reads this tick's hand position.
	tree.process_physics_priority = -1
	model_root.add_child(tree)
	tree.anim_player = tree.get_path_to(_animations)
	tree.active = true
	if _has_torch_clips():
		tree.set("parameters/torch/blend_amount", _arm_weight)


func _clip(clip: StringName) -> AnimationNodeAnimation:
	var node := AnimationNodeAnimation.new()
	node.animation = clip
	return node


## A clip behind a TimeScale node named "scale".
func _scaled_clip(clip: StringName) -> AnimationNodeBlendTree:
	var blend := AnimationNodeBlendTree.new()
	blend.add_node(&"clip", _clip(clip))
	blend.add_node(&"scale", AnimationNodeTimeScale.new())
	blend.connect_node(&"scale", 0, &"clip")
	blend.connect_node(&"output", 0, &"scale")
	return blend


func _link(machine: AnimationNodeStateMachine, from: StringName, to: StringName, fade: float) -> void:
	var transition := AnimationNodeStateMachineTransition.new()
	transition.xfade_time = fade
	if from == &"Start":
		transition.advance_mode = AnimationNodeStateMachineTransition.ADVANCE_MODE_AUTO
	machine.add_transition(from, to, transition)


func _filter(node: AnimationNode, bones: PackedStringArray) -> void:
	node.filter_enabled = true
	var skeleton_path := str(_animations.get_node(_animations.root_node).get_path_to(_skeleton))
	for bone in bones:
		if _skeleton.find_bone(bone) >= 0:
			node.set_filter_path(NodePath("%s:%s" % [skeleton_path, bone]), true)
