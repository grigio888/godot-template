extends RefCounted
## Runtime occluders for a multi-level dungeon. They are the triangles of the
## rendered floor, walls, ceiling and ledge shafts, unchanged: an occluder can
## then never stand in front of the surface the camera sees, and ledge openings
## and doorways stay open because the meshes are already open there.
## Rocks, markers and stubs are not occluders (they are only ever culled).
## Visual only: no collision, no navmesh input.


## Returns an "Occluders" node. The caller adds it under p_builder.
## p_builder: level_builder.gd or grid_builder.gd.
static func build(p_builder: Node3D) -> Node3D:
	var root := Node3D.new()
	root.name = "Occluders"
	for kind: String in p_builder.faces:
		# Stair ramps and wall guards are not seen; only grid levels have them.
		if kind == "ramp" or kind == "guard":
			continue
		var faces: PackedVector3Array = p_builder.faces[kind]
		var indices := PackedInt32Array()
		indices.resize(faces.size())
		for i in faces.size():
			indices[i] = i
		_add(root, kind.capitalize(), faces, indices)
	var vertices := PackedVector3Array()
	var indices := PackedInt32Array()
	for chunk: Dictionary in p_builder.walls.chunks:
		var first := vertices.size()
		vertices.append_array(chunk["vertices"])
		for index: int in chunk["indices"]:
			indices.append(first + index)
	_add(root, "Walls", vertices, indices)
	return root


static func _add(p_root: Node3D, p_name: String, p_vertices: PackedVector3Array, p_indices: PackedInt32Array) -> void:
	if p_indices.is_empty():
		return
	var occluder := ArrayOccluder3D.new()
	occluder.set_arrays(p_vertices, p_indices)
	var instance := OccluderInstance3D.new()
	instance.name = p_name
	instance.occluder = occluder
	p_root.add_child(instance)
