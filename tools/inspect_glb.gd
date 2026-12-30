extends SceneTree
## Prints a GLB's animations, bones and mesh stats headlessly. Changes nothing.
## usage: godot --headless --path . --script res://tools/inspect_glb.gd -- --glb=<glb res:// path>


func _initialize() -> void:
	var path := ""
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--glb="):
			path = argument.trim_prefix("--glb=")
	var packed: PackedScene = load(path) as PackedScene if path != "" else null
	if packed == null:
		printerr("usage: -- --glb=<glb res:// path> (not loadable: '%s')" % path)
		quit(1)
		return
	var model: Node = packed.instantiate()
	for player: AnimationPlayer in _find_all(model, "AnimationPlayer"):
		for animation_name in player.get_animation_list():
			var animation: Animation = player.get_animation(animation_name)
			print("ANIM ", animation_name, " len=", snappedf(animation.length, 0.001),
					" loop_mode=", animation.loop_mode, " tracks=", animation.get_track_count())
	for skeleton: Skeleton3D in _find_all(model, "Skeleton3D"):
		var bones: Array[String] = []
		for i in skeleton.get_bone_count():
			bones.append(skeleton.get_bone_name(i))
		print("BONES ", skeleton.get_bone_count(), " ", bones)
	var meshes := _find_all(model, "MeshInstance3D")
	print("MESH_INSTANCES ", meshes.size())
	for instance: MeshInstance3D in meshes:
		var mesh: Mesh = instance.mesh
		print("MESH ", instance.name, " surfaces=", mesh.get_surface_count(), " aabb=", instance.get_aabb())
		for surface in mesh.get_surface_count():
			_print_surface(mesh, surface)
		var material := instance.get_active_material(0)
		if material is BaseMaterial3D:
			print("MAT cull_mode=", material.cull_mode, " (0 = back-face culling, single-sided)")
	model.free()
	quit()


func _print_surface(p_mesh: Mesh, p_surface: int) -> void:
	var arrays := p_mesh.surface_get_arrays(p_surface)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var weights: Variant = arrays[Mesh.ARRAY_WEIGHTS]
	var max_influences := 0
	if weights:
		@warning_ignore("integer_division")
		var per_vertex: int = weights.size() / vertices.size()
		for v in vertices.size():
			var used := 0
			for k in per_vertex:
				if weights[v * per_vertex + k] > 0.0001:
					used += 1
			max_influences = maxi(max_influences, used)
	@warning_ignore("integer_division")
	print("SURF ", p_surface, " verts=", vertices.size(), " tris=", indices.size() / 3,
			" uv0=", arrays[Mesh.ARRAY_TEX_UV] != null, " max_influences=", max_influences)


func _find_all(p_node: Node, p_class: String) -> Array:
	var found: Array = []
	if p_node.is_class(p_class):
		found.append(p_node)
	for child in p_node.get_children():
		found += _find_all(child, p_class)
	return found
