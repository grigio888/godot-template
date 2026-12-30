extends RefCounted
## Local volumetric fog for multi-level dungeons. The global Environment density
## stays 0. Each room gets one FogVolume (box, room floor up to the lowest
## ceiling), so haze exists only where the level is open. Light reaches the fog
## only from the carried torch (light_volumetric_fog_energy 0.2, set by
## torch_visuals.gd), so the fog is dark when the torch is out. Emission, ambient
## inject and sky affect are 0: the fog cannot lift silhouettes beyond what the
## torch shows. No god rays: the torch is the only shaft-producing light.

const Layout := preload("res://scripts/dungeon/level_layout.gd")

## Box height above the room floor: under the 4.6 m ceiling clearance.
const HEIGHT_M := 4.0
## Haze density per metre (FogMaterial). Low: the fog only shows in torchlight.
const DENSITY := 0.03
const ALBEDO := Color(0.3, 0.32, 0.38)


## Sets the level Environment's volumetric fog to the local-only settings.
static func apply_environment(p_env: Environment) -> void:
	p_env.volumetric_fog_enabled = true
	p_env.volumetric_fog_density = 0.0
	p_env.volumetric_fog_albedo = ALBEDO
	p_env.volumetric_fog_emission = Color(0.0, 0.0, 0.0, 1.0)
	p_env.volumetric_fog_emission_energy = 0.0
	p_env.volumetric_fog_gi_inject = 0.0
	p_env.volumetric_fog_ambient_inject = 0.0
	p_env.volumetric_fog_sky_affect = 0.0
	p_env.volumetric_fog_anisotropy = 0.4
	p_env.volumetric_fog_length = 24.0
	p_env.volumetric_fog_detail_spread = 2.0
	p_env.volumetric_fog_temporal_reprojection_enabled = true
	p_env.volumetric_fog_temporal_reprojection_amount = 0.9


## A "Fog" node with one FogVolume per room. The caller adds it to the tree.
static func build(p_layout: Layout) -> Node3D:
	var root := Node3D.new()
	root.name = "Fog"
	var material := FogMaterial.new()
	material.density = DENSITY
	material.albedo = ALBEDO
	for room: Dictionary in p_layout.rooms:
		var rect: Rect2 = room["rect"]
		var centre := rect.get_center()
		var floor_y: float = room["floor_y"]
		var volume := FogVolume.new()
		volume.name = "Room%d" % root.get_child_count()
		volume.size = Vector3(rect.size.x, HEIGHT_M, rect.size.y)
		volume.position = Vector3(centre.x, floor_y + HEIGHT_M * 0.5, centre.y)
		volume.material = material
		root.add_child(volume)
	return root
