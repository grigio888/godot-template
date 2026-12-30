extends Node3D
## Visual root of a creature: call play_clip() to animate it. One AnimationTree
## drives the near skeleton and, when far_model_scene is set, a far (low-poly)
## skeleton together. Everything is built in _ready() from the two model scenes.

## The states play_clip() accepts.
const CLIPS: Array[StringName] = [&"idle", &"walk", &"run", &"attack", &"stagger", &"death"]
## States that repeat whatever the imported clip says.
const LOOPED: Array[StringName] = [&"idle", &"walk", &"run"]
## States that fall back to idle when their clip ends.
const ONE_SHOTS: Array[StringName] = [&"attack", &"stagger"]
const BLEND_S := 0.15

@export var model_scene: PackedScene = preload("res://assets/models/player.glb")
## Uniform scale of both models: the default model is 60.446 units tall, which
## makes a creature at scale 1 stand 1.7 m.
@export var model_scale := 0.0282567
## Optional low-poly model, shown from far_begin_m on. Its AnimationPlayer
## needs the same clip names as the near model's.
@export var far_model_scene: PackedScene
@export var far_begin_m := 12.0
@export var far_margin_m := 1.0
## State name -> animation name in the models. The default model has no stagger
## or death clip, so "land" and "jump" stand in for them.
@export var clip_names: Dictionary = {
	&"idle": &"idle",
	&"walk": &"walk",
	&"run": &"run",
	&"attack": &"attack_right",
	&"stagger": &"land",
	&"death": &"jump",
}

var _tree: AnimationTree
var _near_meshes: Array[MeshInstance3D] = []
var _far_mesh: MeshInstance3D
var _near_cast_shadows: Array[int] = []
var _near_shown := true


func _ready() -> void:
	var sources := {}
	var near := _add_model(model_scene, "Near", sources)
	for node: Node in near.find_children("*", "MeshInstance3D", true, false):
		_near_meshes.append(node as MeshInstance3D)
		_near_cast_shadows.append((node as MeshInstance3D).cast_shadow)
	if far_model_scene:
		var far := _add_model(far_model_scene, "Far", sources)
		_setup_far(far)
	set_process(_far_mesh != null)
	_build_tree(_merge_clips(sources))


## Omni and spot shadows ignore visibility ranges, so the near mesh would keep
## casting after the far mesh takes over. Follow the renderer's switch: distance
## to the far mesh's AABB centre, with the begin margin as hysteresis.
func _process(_delta: float) -> void:
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	var center := _far_mesh.global_transform * _far_mesh.get_aabb().get_center()
	var threshold := far_begin_m + (far_margin_m if _near_shown else -far_margin_m)
	var shown := camera.global_position.distance_to(center) < threshold
	if shown == _near_shown:
		return
	_near_shown = shown
	for i in _near_meshes.size():
		_near_meshes[i].cast_shadow = (_near_cast_shadows[i] if shown
				else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)


## Play one of CLIPS. attack and stagger restart when called again and fall back
## to idle when done; death holds its last pose.
func play_clip(clip: StringName) -> void:
	if clip not in CLIPS or not _tree:
		push_warning("CreatureVisual: unknown clip '%s'" % clip)
		return
	var playback: AnimationNodeStateMachinePlayback = _tree.get("parameters/playback")
	var current := playback.get_current_node()
	if current == clip:
		if clip in ONE_SHOTS:
			playback.start(clip)
	elif current == &"death" or not playback.is_playing():
		playback.start(clip)
	else:
		playback.travel(clip)


func _add_model(p_scene: PackedScene, p_name: String, p_sources: Dictionary) -> Node3D:
	var model := p_scene.instantiate() as Node3D
	model.name = p_name
	model.scale *= model_scale
	add_child(model)
	p_sources[p_name + "/"] = model.find_child("AnimationPlayer", true, false) as AnimationPlayer
	return model


func _setup_far(p_far: Node3D) -> void:
	for node: Node in p_far.find_children("*", "MeshInstance3D", true, false):
		var mesh := node as MeshInstance3D
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mesh.visibility_range_begin = far_begin_m
		mesh.visibility_range_begin_margin = far_margin_m
		if _far_mesh == null:
			_far_mesh = mesh
	if _far_mesh == null:
		return
	for near_mesh in _near_meshes:
		near_mesh.visibility_parent = near_mesh.get_path_to(_far_mesh)


## Each model only animates its own skeleton, so copy both sets of tracks into
## one library. Built at load time so it follows re-imports of the models.
func _merge_clips(p_sources: Dictionary) -> AnimationLibrary:
	var library := AnimationLibrary.new()
	for clip in CLIPS:
		var merged := Animation.new()
		var found := false
		for prefix: String in p_sources:
			var player: AnimationPlayer = p_sources[prefix]
			var wanted: StringName = clip_names.get(clip, clip)
			if player == null or not player.has_animation(wanted):
				push_warning("CreatureVisual: %s has no animation '%s'" % [prefix, wanted])
				continue
			var source := player.get_animation(wanted)
			found = true
			merged.length = source.length
			merged.loop_mode = Animation.LOOP_LINEAR if clip in LOOPED else source.loop_mode
			for track in source.get_track_count():
				source.copy_track(track, merged)
				var last := merged.get_track_count() - 1
				merged.track_set_path(last, NodePath(prefix + String(merged.track_get_path(last))))
		if found:
			library.add_animation(clip, merged)
	return library


func _build_tree(p_library: AnimationLibrary) -> void:
	var player := AnimationPlayer.new()
	player.name = "AnimationPlayer"
	add_child(player)
	player.add_animation_library(&"", p_library)

	var machine := AnimationNodeStateMachine.new()
	for clip in CLIPS:
		var node := AnimationNodeAnimation.new()
		node.animation = clip
		machine.add_node(clip, node)
	_link(machine, &"Start", &"idle", 0.0, true, false)
	for from in CLIPS:
		if from == &"death":
			continue
		for to in CLIPS:
			if from == to:
				continue
			var falls_back := from in ONE_SHOTS and to == &"idle"
			_link(machine, from, to, BLEND_S, falls_back, falls_back)

	_tree = AnimationTree.new()
	_tree.name = "AnimationTree"
	_tree.tree_root = machine
	add_child(_tree)
	_tree.anim_player = _tree.get_path_to(player)
	_tree.active = true


func _link(p_machine: AnimationNodeStateMachine, p_from: StringName, p_to: StringName,
		p_fade: float, p_auto: bool, p_at_end: bool) -> void:
	var transition := AnimationNodeStateMachineTransition.new()
	transition.xfade_time = p_fade
	if p_auto:
		transition.advance_mode = AnimationNodeStateMachineTransition.ADVANCE_MODE_AUTO
	if p_at_end:
		transition.switch_mode = AnimationNodeStateMachineTransition.SWITCH_MODE_AT_END
	p_machine.add_transition(p_from, p_to, transition)
