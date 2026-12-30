extends Node3D
## Turns a DungeonLayout into 3D: Terrain3D floor and walls, vaulted roof,
## navmesh, markers and placeholder enemy stubs. Add it to the tree, then
## call build().

const Layout := preload("res://scripts/dungeon/dungeon_layout.gd")
const Raster := preload("res://scripts/dungeon/terrain_raster.gd")
const Roof := preload("res://scripts/dungeon/vault_roof.gd")
const Walls := preload("res://scripts/dungeon/deformed_walls.gd")
const STUB_SCRIPT := preload("res://scripts/stub_enemy.gd")
const ROCK_ALBEDO := preload("res://demo/assets/textures/rock023_alb_ht.png")
const ROCK_NORMAL := preload("res://demo/assets/textures/rock023_nrm_rgh.png")
## Shared world-space rock surface for walls, roof and rock formations.
const TERRAIN_SHADER := preload("res://assets/materials/terrain.gdshader")
const ROCK_MATERIAL := preload("res://assets/materials/rock.tres")

const STUB_DEFS := {
	"archetype_a": {"color": Color(0.6, 0.25, 0.75), "size": Vector3(0.9, 0.6, 0.9), "sense": "sound"},
	"archetype_b": {"color": Color(0.95, 0.75, 0.2), "size": Vector3(0.7, 0.7, 1.3), "sense": "sound + light"},
	"archetype_c": {"color": Color(0.3, 0.5, 0.95), "size": Vector3(0.8, 1.6, 0.8), "sense": "light"},
}

var terrain: Terrain3D
var raster: Raster
var roof: Dictionary = {}
var walls: Walls
var nav_region: NavigationRegion3D
## Milliseconds per build stage.
var timings := {}

var _stub_meshes := {}
var _marker_meshes := {}


func build(p_layout: Layout, p_type: Resource, p_camera: Camera3D) -> void:
	var t := Time.get_ticks_usec()
	raster = Raster.build(p_layout, p_type)
	t = _time("raster", t)
	_build_terrain(p_type, p_camera)
	t = _time("terrain", t)
	roof = Roof.build(p_layout, p_type, raster)
	_build_roof(p_type)
	t = _time("roof", t)
	walls = Walls.build(p_layout, raster, roof)
	_build_walls()
	t = _time("walls", t)
	_bake_navigation()
	t = _time("navmesh", t)
	_build_markers(p_layout)
	_build_stubs(p_layout)
	t = _time("markers_stubs", t)


func _time(p_stage: String, p_since: int) -> int:
	var now := Time.get_ticks_usec()
	timings[p_stage] = (now - p_since) / 1000.0
	return now


# --- terrain ----------------------------------------------------------------

func _build_terrain(p_type: Resource, p_camera: Camera3D) -> void:
	terrain = Terrain3D.new()
	terrain.name = "Terrain3D"
	terrain.free_editor_textures = false
	terrain.vertex_spacing = raster.spacing
	add_child(terrain)
	# Must be set once the node is in the tree (ignored before in 1.1.0).
	terrain.region_size = p_type.region_size
	terrain.set_camera(p_camera)
	terrain.material.world_background = Terrain3DMaterial.NONE
	terrain.material.auto_shader_enabled = false

	var asset := Terrain3DTextureAsset.new()
	asset.name = "rock"
	asset.albedo_texture = ROCK_ALBEDO
	asset.normal_texture = ROCK_NORMAL
	asset.albedo_color = Color(0.55, 0.52, 0.5)
	asset.uv_scale = 0.25
	terrain.assets.set_texture_asset(0, asset)
	# Same world-space rock as the rock formations (see terrain.gdshader).
	# Assigned after the texture: with no texture Terrain3D injects its debug
	# checker into the override, which does not compile there.
	terrain.material.shader_override = TERRAIN_SHADER
	terrain.material.shader_override_enabled = true

	var image := Image.create_from_data(raster.count, raster.count, false, Image.FORMAT_RF, raster.heights.to_byte_array())
	terrain.data.import_images([image, null, null], Vector3(raster.origin.x, 0.0, raster.origin.y), 0.0, 1.0)
	# Full collision: every region has floor collision, however far the camera
	# is (the default is camera-following dynamic). Set after the node is in the
	# tree and the data exists, otherwise 1.1.0 ignores it.
	var t := Time.get_ticks_usec()
	terrain.collision_mode = Terrain3DCollision.FULL_GAME
	terrain.collision.build()
	_time("full_collision", t)


# --- roof -------------------------------------------------------------------

func _build_roof(p_type: Resource) -> void:
	# The roof is overhead, so the near-camera dither fade of the rock material is off.
	var material: ShaderMaterial = ROCK_MATERIAL.duplicate()
	material.set_shader_parameter("fade_end", 0.0)

	var holder := Node3D.new()
	holder.name = "Roof"
	add_child(holder)
	for chunk: Dictionary in roof["chunks"]:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = chunk["vertices"]
		arrays[Mesh.ARRAY_NORMAL] = chunk["normals"]
		arrays[Mesh.ARRAY_INDEX] = chunk["indices"]
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

		var body := StaticBody3D.new()
		body.name = "Chunk%d" % holder.get_child_count()
		body.collision_layer = 1
		body.collision_mask = 0
		var instance := MeshInstance3D.new()
		instance.name = "Mesh"
		instance.mesh = mesh
		instance.material_override = material
		# Nothing lit sits above the roof, so it never needs to cast shadows.
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		body.add_child(instance)
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(mesh.get_faces())
		shape.backface_collision = true
		var collider := CollisionShape3D.new()
		collider.shape = shape
		body.add_child(collider)
		holder.add_child(body)


# --- walls ------------------------------------------------------------------

## The deformed walls in front of the terrain: rendered, collided with and fed
## to the navmesh bake.
func _build_walls() -> void:
	# No near-camera dither: the camera collides with the wall, and a dithered
	# wall would show the flat terrain behind it.
	var material: ShaderMaterial = ROCK_MATERIAL.duplicate()
	material.set_shader_parameter("fade_end", 0.0)
	var holder := Node3D.new()
	holder.name = "Walls"
	add_child(holder)
	for chunk: Dictionary in walls.chunks:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = chunk["vertices"]
		arrays[Mesh.ARRAY_NORMAL] = chunk["normals"]
		arrays[Mesh.ARRAY_INDEX] = chunk["indices"]
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

		var body := StaticBody3D.new()
		body.name = "Chunk%d" % holder.get_child_count()
		body.collision_layer = 1
		body.collision_mask = 0
		var instance := MeshInstance3D.new()
		instance.name = "Mesh"
		instance.mesh = mesh
		instance.material_override = material
		body.add_child(instance)
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(mesh.get_faces())
		shape.backface_collision = true
		var collider := CollisionShape3D.new()
		collider.shape = shape
		body.add_child(collider)
		holder.add_child(body)


# --- navigation -------------------------------------------------------------

## Source geometry is the terrain and the deformed walls (the roof is never
## parsed), limited in height so rock tops cannot become walkable islands.
func _bake_navigation() -> void:
	var template := NavigationMesh.new()
	template.agent_height = 2.0
	template.agent_radius = 0.5
	template.agent_max_slope = 30.0
	var extent := raster.count * raster.spacing
	var aabb := AABB(Vector3(raster.origin.x, -0.5, raster.origin.y), Vector3(extent, 2.5, extent))
	template.filter_baking_aabb = aabb
	var source := NavigationMeshSourceGeometryData3D.new()
	source.add_faces(terrain.generate_nav_mesh_source_geometry(aabb, false), Transform3D.IDENTITY)
	for body in get_node("Walls").get_children():
		source.add_faces((body.get_node("Mesh") as MeshInstance3D).mesh.get_faces(), Transform3D.IDENTITY)
	NavigationServer3D.bake_from_source_geometry_data(template, source)
	nav_region = NavigationRegion3D.new()
	nav_region.name = "Navigation"
	nav_region.use_edge_connections = false
	nav_region.navigation_mesh = template
	add_child(nav_region)


# --- markers and stubs ------------------------------------------------------

func _build_markers(p_layout: Layout) -> void:
	var root := Node3D.new()
	root.name = "Markers"
	add_child(root)
	_marker(root, "Entrance", p_layout.player_start(), "entrance", {"extraction": p_layout.extraction_rect()})
	_marker(root, "Objective", p_layout.objective_position(), "objective", {})
	for i in p_layout.groups.size():
		var group: Dictionary = p_layout.groups[i]
		_marker(root, "Group%d" % i, group["anchor"], "group", {"size": group["size"], "archetype": group["archetype"]})
	for i in p_layout.wave_spawns.size():
		_marker(root, "WaveSpawn%d" % i, p_layout.wave_spawns[i]["pos"], "wave", {})
	for i in p_layout.remains.size():
		_marker(root, "Remains%d" % i, p_layout.remains[i]["pos"], "remains", {"where": p_layout.remains[i]["where"]})


func _marker(p_parent: Node3D, p_name: String, p_pos: Vector2, p_kind: String, p_meta: Dictionary) -> void:
	var marker := Marker3D.new()
	marker.name = p_name
	marker.position = Vector3(p_pos.x, 0.0, p_pos.y)
	marker.add_to_group("marker_" + p_kind)
	for key: String in p_meta:
		marker.set_meta(key, p_meta[key])
	if not _marker_meshes.has(p_kind):
		_marker_meshes[p_kind] = _marker_mesh(p_kind)
	var visual := MeshInstance3D.new()
	visual.mesh = _marker_meshes[p_kind]
	visual.position.y = (visual.mesh as PrimitiveMesh).get_aabb().size.y * 0.5 + 0.02
	visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	marker.add_child(visual)
	if p_kind == "entrance" or p_kind == "objective":
		var light := OmniLight3D.new()
		light.light_color = (visual.mesh as PrimitiveMesh).material.albedo_color
		light.light_energy = 0.5
		light.omni_range = 7.0
		light.position.y = 2.0
		marker.add_child(light)
	p_parent.add_child(marker)


func _marker_mesh(p_kind: String) -> PrimitiveMesh:
	var color: Color = {"entrance": Color(0.2, 0.9, 0.4), "objective": Color(1.0, 0.75, 0.1),
			"group": Color(0.9, 0.2, 0.15), "wave": Color(0.9, 0.35, 0.8), "remains": Color(0.75, 0.72, 0.65)}[p_kind]
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.emission_enabled = true
	material.emission = color
	material.emission_energy_multiplier = 1.5 if p_kind in ["entrance", "objective"] else 0.4
	var mesh: PrimitiveMesh
	match p_kind:
		"entrance":
			# A flat ring: the player starts here and must not be hidden.
			var ring := TorusMesh.new()
			ring.inner_radius = 1.1
			ring.outer_radius = 1.3
			mesh = ring
		"objective":
			var cylinder := CylinderMesh.new()
			cylinder.top_radius = 0.25
			cylinder.bottom_radius = 0.6
			cylinder.height = 2.0
			mesh = cylinder
		"group":
			var disc := CylinderMesh.new()
			disc.top_radius = 0.35
			disc.bottom_radius = 0.35
			disc.height = 0.05
			mesh = disc
		"wave":
			var sphere := SphereMesh.new()
			sphere.radius = 0.15
			sphere.height = 0.3
			mesh = sphere
		_:
			var box := BoxMesh.new()
			box.size = Vector3(0.6, 0.25, 1.6)
			mesh = box
	mesh.material = material
	return mesh


## One placeholder per group member, sharing mesh and material per archetype.
func _build_stubs(p_layout: Layout) -> void:
	var root := Node3D.new()
	root.name = "Stubs"
	add_child(root)
	for group in p_layout.groups:
		var archetype: String = group["archetype"]
		var def: Dictionary = STUB_DEFS.get(archetype, STUB_DEFS["archetype_c"])
		if not _stub_meshes.has(archetype):
			var material := StandardMaterial3D.new()
			material.albedo_color = def["color"]
			var box := BoxMesh.new()
			box.size = def["size"]
			box.material = material
			_stub_meshes[archetype] = box
		for member: Vector2 in group["members"]:
			var stub := Node3D.new()
			stub.set_script(STUB_SCRIPT)
			stub.archetype = archetype
			stub.sense_hint = def["sense"]
			stub.position = Vector3(member.x, def["size"].y * 0.5, member.y)
			var mesh := MeshInstance3D.new()
			mesh.mesh = _stub_meshes[archetype]
			stub.add_child(mesh)
			root.add_child(stub, true)
