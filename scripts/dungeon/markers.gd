extends RefCounted
## Markers (entrance, objective, groups, wave spawns, remains) and placeholder
## enemy stubs, each at the height of its level.

const Layout := preload("res://scripts/dungeon/level_layout.gd")
const STUB_SCRIPT := preload("res://scripts/stub_enemy.gd")

const STUB_DEFS := {
	"archetype_a": {"color": Color(0.6, 0.25, 0.75), "size": Vector3(0.9, 0.6, 0.9), "sense": "sound"},
	"archetype_b": {"color": Color(0.95, 0.75, 0.2), "size": Vector3(0.7, 0.7, 1.3), "sense": "sound + light"},
	"archetype_c": {"color": Color(0.3, 0.5, 0.95), "size": Vector3(0.8, 1.6, 0.8), "sense": "light"},
}
const MARKER_COLORS := {"entrance": Color(0.2, 0.9, 0.4), "objective": Color(1.0, 0.75, 0.1),
		"group": Color(0.9, 0.2, 0.15), "wave": Color(0.9, 0.35, 0.8), "remains": Color(0.75, 0.72, 0.65)}


## Adds "Markers" and "Stubs" children to p_parent. p_ground(Vector2, floor) gives
## the walking surface (the builder's ground_at); without it markers sit at the
## flat floor height.
static func add(p_parent: Node3D, p_layout: Layout, p_ground := Callable()) -> void:
	var height := p_layout.level_height_m
	var markers := Node3D.new()
	markers.name = "Markers"
	p_parent.add_child(markers)
	var meshes := {}
	var entrance := p_layout.rooms[p_layout.entrance_id]
	var start := p_layout.room_position(p_layout.entrance_id)
	_marker(markers, meshes, "Entrance", _at(Vector2(start.x, start.z), start.y, p_ground), "entrance",
			{"extraction": entrance["outline"]})
	var goal := p_layout.room_position(p_layout.objective_id)
	_marker(markers, meshes, "Objective", _at(Vector2(goal.x, goal.z), goal.y, p_ground), "objective", {})
	for i in p_layout.groups.size():
		var group: Dictionary = p_layout.groups[i]
		_marker(markers, meshes, "Group%d" % i, _at(group["anchor"], group["level"] * height, p_ground), "group",
				{"size": group["size"], "archetype": group["archetype"]})
	for i in p_layout.wave_spawns.size():
		var spawn: Dictionary = p_layout.wave_spawns[i]
		_marker(markers, meshes, "WaveSpawn%d" % i, _at(spawn["pos"], spawn["level"] * height, p_ground), "wave", {})
	for i in p_layout.remains.size():
		var remain: Dictionary = p_layout.remains[i]
		_marker(markers, meshes, "Remains%d" % i, _at(remain["pos"], remain["level"] * height, p_ground), "remains",
				{"where": remain["where"]})
	_stubs(p_parent, p_layout, p_ground)


## World position on the walking surface of the floor at p_height.
static func _at(p_pos: Vector2, p_height: float, p_ground := Callable()) -> Vector3:
	var y := p_height
	if p_ground.is_valid():
		y = p_ground.call(p_pos, p_height)
	return Vector3(p_pos.x, y, p_pos.y)


static func _marker(p_parent: Node3D, p_meshes: Dictionary, p_name: String, p_position: Vector3,
		p_kind: String, p_meta: Dictionary) -> void:
	var marker := Marker3D.new()
	marker.name = p_name
	marker.position = p_position
	marker.add_to_group("marker_" + p_kind)
	for key: String in p_meta:
		marker.set_meta(key, p_meta[key])
	if not p_meshes.has(p_kind):
		p_meshes[p_kind] = _marker_mesh(p_kind)
	var visual := MeshInstance3D.new()
	visual.mesh = p_meshes[p_kind]
	visual.position.y = (visual.mesh as PrimitiveMesh).get_aabb().size.y * 0.5 + 0.02
	visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	marker.add_child(visual)
	if p_kind == "entrance" or p_kind == "objective":
		var light := OmniLight3D.new()
		light.light_color = MARKER_COLORS[p_kind]
		light.light_energy = 0.5
		light.omni_range = 7.0
		# Only the carried torch lights the fog (room_fog.gd).
		light.light_volumetric_fog_energy = 0.0
		light.position.y = 2.0
		marker.add_child(light)
	p_parent.add_child(marker)


static func _marker_mesh(p_kind: String) -> PrimitiveMesh:
	var material := StandardMaterial3D.new()
	material.albedo_color = MARKER_COLORS[p_kind]
	material.emission_enabled = true
	material.emission = MARKER_COLORS[p_kind]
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
static func _stubs(p_parent: Node3D, p_layout: Layout, p_ground := Callable()) -> void:
	var root := Node3D.new()
	root.name = "Stubs"
	p_parent.add_child(root)
	var meshes := {}
	for group in p_layout.groups:
		var archetype: String = group["archetype"]
		var def: Dictionary = STUB_DEFS.get(archetype, STUB_DEFS["archetype_c"])
		if not meshes.has(archetype):
			var material := StandardMaterial3D.new()
			material.albedo_color = def["color"]
			var box := BoxMesh.new()
			box.size = def["size"]
			box.material = material
			meshes[archetype] = box
		for member: Vector2 in group["members"]:
			var stub := Node3D.new()
			stub.set_script(STUB_SCRIPT)
			stub.archetype = archetype
			stub.sense_hint = def["sense"]
			stub.position = _at(member, group["level"] * p_layout.level_height_m, p_ground)
			stub.position.y += def["size"].y * 0.5
			var mesh := MeshInstance3D.new()
			mesh.mesh = meshes[archetype]
			stub.add_child(mesh)
			root.add_child(stub, true)
