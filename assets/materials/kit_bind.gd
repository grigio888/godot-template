extends Node
## Binds an imported modular kit piece to shared shader materials by name.
##
## Attach to the root of an instanced kit piece (or call bind_piece() on it).
## For every surface it reads the imported StandardMaterial3D (named by its
## glTF material, e.g. "stone_wall") and:
##   - picks the slot resource "<name>.tres" in slot_dir as the base,
##   - duplicates it, so each surface gets its own ShaderMaterial instance,
##   - copies the piece's own albedo into "kit_albedo_tex" and its baked AO
##     (occlusion on UV2) into "ao_tex",
##   - sets "masks_enabled" from the export (true only for pieces that carry
##     COLOR_0 masks).
## Shader and slot resources are shared; only the per-piece textures are per
## instance. Surfaces with no matching slot keep their imported material.

## Directory of the slot materials, e.g. a res:// folder ending in "/". Empty
## binds nothing.
@export_dir var slot_dir := ""
@export var masks_enabled := false


func _ready() -> void:
	bind_piece(self)


func bind_piece(root: Node) -> void:
	if slot_dir.is_empty():
		return
	for mi in _mesh_instances(root):
		var mesh := (mi as MeshInstance3D).mesh
		if mesh == null:
			continue
		for s in mesh.get_surface_count():
			var src: Material = mesh.surface_get_material(s)
			if src == null:
				continue
			var slot_path := slot_dir.path_join(src.resource_name + ".tres")
			if not ResourceLoader.exists(slot_path):
				continue
			var base := load(slot_path) as ShaderMaterial
			if base == null:
				continue  # not a shader slot
			var mat := base.duplicate() as ShaderMaterial
			var std := src as StandardMaterial3D
			if std != null:
				mat.set_shader_parameter("kit_albedo_tex", std.albedo_texture)
				mat.set_shader_parameter("ao_tex", std.ao_texture)
			mat.set_shader_parameter("masks_enabled", masks_enabled)
			(mi as MeshInstance3D).set_surface_override_material(s, mat)


func _mesh_instances(n: Node) -> Array:
	var out: Array = []
	if n is MeshInstance3D:
		out.append(n)
	for c in n.get_children():
		out.append_array(_mesh_instances(c))
	return out
