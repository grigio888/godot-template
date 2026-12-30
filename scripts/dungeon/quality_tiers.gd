extends RefCounted
## Quality tiers for the level look: low (the minimum target in
## docs/design/performance-budget.md) and high. Auto-detection reads the
## SteamDeck=1 environment variable and picks the low tier; the caller may
## force either tier.
##
## Low tier: parallax occlusion off, SSAO off, torch shadow off (the torch
## light and its fog and particles stay on). High tier: all three on.
## Both tiers: occlusion culling (occluders from occluders.gd). No TAA (it
## smears small bright particles and adds first-frame load) and no FSR2 (it
## needs a GPU-bound measurement on the minimum target).

## Override values for the level root export (index 0 = Auto).
const TIER_AUTO := 0
const TIER_LOW := 1
const TIER_HIGH := 2


## True when the low tier applies.
static func resolve_low(p_tier: int) -> bool:
	match p_tier:
		TIER_LOW:
			return true
		TIER_HIGH:
			return false
	return OS.get_environment("SteamDeck") == "1"


## Applies the tier to a level: SSAO on the Environment, torch shadows on the
## torch light, pom_enabled on every shader material under p_builder, and
## occlusion culling on the builder's viewport.
static func apply(p_low: bool, p_builder: Node, p_env: Environment, p_torch: OmniLight3D) -> void:
	p_env.ssao_enabled = not p_low
	if p_torch:
		p_torch.shadow_enabled = not p_low
	if p_builder == null:
		return
	p_builder.get_viewport().use_occlusion_culling = true
	for node: Node in p_builder.find_children("*", "GeometryInstance3D", true, false):
		var material := (node as GeometryInstance3D).material_override
		if material is ShaderMaterial:
			(material as ShaderMaterial).set_shader_parameter("pom_enabled", not p_low)
