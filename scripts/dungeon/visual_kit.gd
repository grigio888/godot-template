extends RefCounted
## Base of a visual kit: the hook where level art goes in. Extend it, override
## dress(), and pass the script to grid_build.create().
##
## Rules:
##   - Visual only. Collision, navmesh and layout come from the greybox
##     (grid_builder.gd) and stay: add no colliders (strip the -colonly and
##     -convcolonly nodes of the kit GLBs) and no lights.
##   - Draw repeated pieces with MultiMeshInstance3D, one per piece and per
##     chunk (occlusion and culling work per instance).
##   - Seed any choice (variant, dressing) from layout.seed_value with
##     rng_streams.gd, so a seed looks the same every time.
##   - Add everything under `builder`; it is freed with the dungeon.
##
## builder.kit_slots: {piece, transform, level}. The transform places the piece
## with these pivots (SW corner of the footprint, room face toward -Z):
##   floor_flag, wall                   one per cell / cell edge
##   wall_doorway                       one per corridor mouth, room side
##   room_vault {size, rise, open}      one per room: a cross vault over the
##                                      whole room, springing at its corners
##                                      (origin: the -X -Z corner at the spring);
##                                      "open" lists the cells left out under
##                                      balconies.
##   vault_barrel                       one per corridor cross-section, origin at
##                                      the spring (under stairs it must follow
##                                      the slope: the piece has none)
##   pillar_round {height}              origin at the column centre; "height"
##                                      reaches the vault
##   stair_flight {rise, run, width}    SW corner of the low end, rising to -Z
##   ledge_balcony_{1,2}(_gap)          floor piece one or two cells wide, one
##                                      cell deep, outside one side of an
##                                      opening, its -Z edge on the opening; it
##                                      lies on floor cells already slotted
## Variants (slit, niche, cracked) are the kit's choice on top of the base name.
## Markers (entrance, objective) are in builder.get_node("Markers").

## True hides the greybox meshes once dress() has run.
var replaces_greybox := true


func apply(p_builder: Node3D, p_layout: RefCounted) -> void:
	var greybox: Array = []
	for holder: String in ["Floor", "Walls", "Ceiling", "Shafts"]:
		greybox.append_array(p_builder.get_node(holder).find_children("Mesh", "MeshInstance3D", true, false))
	dress(p_builder, p_layout)
	if replaces_greybox:
		for mesh: MeshInstance3D in greybox:
			mesh.visible = false


## Override: add the art under p_builder.
func dress(_builder: Node3D, _layout: RefCounted) -> void:
	replaces_greybox = false
