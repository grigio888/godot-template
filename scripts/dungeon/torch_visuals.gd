extends Node
## Carried-torch look: seeded flicker of the torch light, a fixed pool of flame,
## smoke and ember emitters under the torch light, the torch's lit-fog energy
## and the edge_fill silhouette aid (volumetric fog 0).
##
## One value drives all of it: emission_scale. 1 is lit, values between 0 and 1
## are dimmed (energy, lit fog and particle count all scale down proportionally,
## never to zero while the torch is on). When the torch is out, the light is
## hidden, which hides its children: the emitters stop drawing at once, so no
## tails outlive the light.
##
## The emitters are created once in setup() and never instantiated during play.

const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")

const STREAM := "torch_flicker"
## Lit fog energy of the torch (a weak halo, no shafts).
const LIT_FOG_ENERGY := 0.2

## Flicker amplitude as a fraction of the light energy (0 = steady). This is the
## accessibility setting: lower it to reduce the variation.
@export_range(0.0, 0.3, 0.01) var flicker_amplitude := 0.12
## 1 = lit. Dimmed states set a value between 0 and 1 (not used by the game yet).
@export_range(0.0, 1.0, 0.01) var emission_scale := 1.0

var torch: OmniLight3D
var edge_fill: OmniLight3D
## The torch head. The light is pulled back from walls (player script), so the
## emitters follow this instead of the light; null keeps them on the light.
var flame_anchor: Node3D
var _base_energy := 0.0
var _noise := FastNoiseLite.new()
var _time := 0.0
var _was_lit := false
var _emitters: Array[GPUParticles3D] = []


## Binds to the torch and edge_fill lights and (re)seeds the flicker. The base energy
## is read once, from the scene, so re-running setup never compounds the flicker.
func setup(p_torch: OmniLight3D, p_edge_fill: OmniLight3D, p_seed: int, p_flame_anchor: Node3D = null) -> void:
	torch = p_torch
	flame_anchor = p_flame_anchor
	edge_fill = p_edge_fill
	if _base_energy <= 0.0:
		_base_energy = torch.light_energy
	_noise.seed = int(RngStreams.derive(p_seed, STREAM) & 0x7fffffff)
	_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_noise.frequency = 1.0
	_time = 0.0
	torch.light_volumetric_fog_energy = LIT_FOG_ENERGY * emission_scale
	edge_fill.light_volumetric_fog_energy = 0.0
	if _emitters.is_empty():
		_build_pool()
	_was_lit = torch.visible
	for emitter in _emitters:
		emitter.emitting = _was_lit
		emitter.amount_ratio = clampf(emission_scale, 0.0, 1.0)


func _process(p_delta: float) -> void:
	if torch == null:
		return
	var lit := torch.visible
	if lit != _was_lit:
		_was_lit = lit
		for emitter in _emitters:
			emitter.emitting = lit
			if lit:
				emitter.restart()
	if not lit:
		return
	_time += p_delta
	var wobble := _noise.get_noise_1d(_time * 4.0) * 0.7 + _noise.get_noise_1d(_time * 13.0 + 50.0) * 0.3
	torch.light_energy = _base_energy * emission_scale * (1.0 + flicker_amplitude * wobble)
	torch.light_volumetric_fog_energy = LIT_FOG_ENERGY * emission_scale
	for emitter in _emitters:
		emitter.amount_ratio = clampf(emission_scale, 0.0, 1.0)
		if flame_anchor:
			emitter.global_position = flame_anchor.global_position


# --- pool -------------------------------------------------------------------

func _build_pool() -> void:
	var flame := ParticleProcessMaterial.new()
	flame.direction = Vector3.UP
	flame.spread = 14.0
	flame.initial_velocity_min = 0.15
	flame.initial_velocity_max = 0.45
	flame.gravity = Vector3(0.0, 1.2, 0.0)
	flame.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	flame.emission_sphere_radius = 0.03
	flame.scale_min = 0.6
	flame.scale_max = 1.0
	flame.lifetime_randomness = 0.35
	flame.turbulence_enabled = true
	flame.turbulence_noise_strength = 0.8
	flame.turbulence_noise_scale = 3.0
	flame.color_ramp = _ramp([Color(1.0, 0.9, 0.5, 1.0), Color(1.0, 0.5, 0.15, 0.85), Color(0.35, 0.1, 0.05, 0.0)],
			[0.0, 0.45, 1.0])
	_emitters.append(_emitter("Flame", 14, 0.5, flame, 0.16, true))

	var smoke := ParticleProcessMaterial.new()
	smoke.direction = Vector3.UP
	smoke.spread = 10.0
	smoke.initial_velocity_min = 0.1
	smoke.initial_velocity_max = 0.25
	smoke.gravity = Vector3(0.0, 0.25, 0.0)
	smoke.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	smoke.emission_sphere_radius = 0.05
	smoke.scale_min = 1.2
	smoke.scale_max = 2.2
	smoke.color_ramp = _ramp([Color(0.12, 0.11, 0.1, 0.2), Color(0.1, 0.1, 0.1, 0.0)], [0.0, 1.0])
	_emitters.append(_emitter("Smoke", 6, 1.2, smoke, 0.2, false))

	var ember := ParticleProcessMaterial.new()
	ember.direction = Vector3.UP
	ember.spread = 40.0
	ember.initial_velocity_min = 0.4
	ember.initial_velocity_max = 0.9
	ember.gravity = Vector3(0.0, -0.8, 0.0)
	ember.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	ember.emission_sphere_radius = 0.04
	ember.scale_min = 0.4
	ember.scale_max = 0.7
	ember.color_ramp = _ramp([Color(1.0, 0.65, 0.25, 1.0), Color(0.8, 0.3, 0.1, 0.0)], [0.0, 1.0])
	_emitters.append(_emitter("Embers", 5, 0.9, ember, 0.03, true))

	for emitter in _emitters:
		torch.add_child(emitter)


func _emitter(p_name: String, p_amount: int, p_lifetime: float, p_process: ParticleProcessMaterial,
		p_size: float, p_additive: bool) -> GPUParticles3D:
	var particles := GPUParticles3D.new()
	particles.name = p_name
	particles.amount = p_amount
	particles.lifetime = p_lifetime
	particles.local_coords = true
	particles.process_material = p_process
	var material := StandardMaterial3D.new()
	material.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.vertex_color_use_as_albedo = true
	# Without these the particles draw as hard squares and ignore scale_min/max.
	material.albedo_texture = _soft_dot()
	material.billboard_keep_scale = true
	material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if p_additive else BaseMaterial3D.BLEND_MODE_MIX
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE * p_size
	quad.material = material
	particles.draw_pass_1 = quad
	return particles


static func _soft_dot() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.colors = PackedColorArray([Color.WHITE, Color(1.0, 1.0, 1.0, 0.0)])
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(1.0, 0.5)
	texture.width = 32
	texture.height = 32
	return texture


static func _ramp(p_colors: Array[Color], p_offsets: Array[float]) -> GradientTexture1D:
	var gradient := Gradient.new()
	gradient.colors = PackedColorArray(p_colors)
	gradient.offsets = PackedFloat32Array(p_offsets)
	var texture := GradientTexture1D.new()
	texture.gradient = gradient
	return texture
