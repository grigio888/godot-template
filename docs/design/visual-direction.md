# Visual Direction & Rendering Plan

**Version:** 0.1 · **Updated:** YYYY-MM-DD · [GDD](GDD.md) · [Performance budget](performance-budget.md) · [General roots](#general-roots) · [Technique ledger](#technique-ledger) · [Verification protocol](#verification-protocol) · [Build order](#build-order)

## Summary

Godot 4.7 (Forward Plus on every tier). `<Genre, visual identity and the constraint the effects must fit inside.>` `[ASSUMPTION]` The minimum target is `<min target>`, at the frame time set in the [performance budget](performance-budget.md).

## General roots

Most named rendering and world-building techniques are specialized instances of three reusable ideas. Build these three capabilities once and each new scene type gets most of its look from configuration rather than new one-off code:

| Root | What it means | Specialized instances | How it applies to *any* scene |
|---|---|---|---|
| **Gen — Seeded procedural generation** | Deterministic, rule-driven content from a seed and a small rule set | Ridged fractal terrain, domain warping, hydraulic erosion, procedural foliage, procedural textures / texture splatting, Wave Function Collapse, stepped massing (Layout domain; Gen is the closest root) | Reproducible geometry, layouts and surface masks; iterate by changing rules and seeds instead of hand-placing |
| **Rep — Layered, multi-resolution representation** | Full detail near the camera, cheap representation far away; surfaces composed in layers | Geometry clipmaps, LOD chains, MultiMesh instancing, vertex animation textures (fallback), texture splatting, parallax occlusion mapping / vertex displacement, detail maps, beveling, alpha-scissor cards, animated normals, shader precompilation, object pooling, shared flow field, spatial grid | A single near-to-far detail and material strategy shared by interior walls, outdoor canopies and stonework |
| **Light — Physical light transport & scattering** | Direct light, indirect/environment light, scattering through media, and controlled highlights | Beer's Law transmittance, Rayleigh scattering / aerial perspective, depth fog, image-based lighting, global illumination, ambient occlusion, volumetric fog, god rays, SSS, soft and cascaded shadows, SSR, emissive + bloom, fire/smoke particles | One consistent lighting model per scene type; swapping the `Environment` profile changes the atmosphere without re-lighting every asset |

Shader precompilation, object pooling, shared flow field and spatial grid are runtime techniques that no root describes well. They are listed under **Rep** as the closest one.

**Transferable habit:** replace hand-authored one-offs with seeded rules (Gen), represent them at the right resolution for the camera (Rep), and light them through one consistent transport model (Light). Verify all three with the [verification protocol](#verification-protocol).

## Technique ledger

Statuses: **Adopt** (active plan), **Selective** (only where a surface calls for it), **Defer** (later or under a condition), **Skip** (no payoff for the cost). Domain: **Gen** / **Rep** / **Light** / **Layout**. Names marked UNVERIFIED must be checked against the installed Godot version before implementation; custom algorithms have no built-in node. `Verify` entries use the [verification protocol](#verification-protocol); all ms values are A/B deltas measured by that protocol, and pool limits live in the [performance budget](performance-budget.md).

| Technique | Domain | Status | Godot 4.7 implementation | Owner | Verify (pass/fail) |
|---|---|---|---|---|---|
| Ridged fractal terrain | Gen | Adopt | `FastNoiseLite` + ridged (`1 - abs(noise)`) octaves → generated meshes (interior), `terrain_3d` heightmap (outdoor) or Blender displacement | `modeler-expert` + `procedural-gen` | Same seed reproduces the heightmap bit-for-bit; ridge maxima visible on a fixed transect in a matched still |
| Domain warping (Gen modifier) | Gen | Adopt (modifier) | Offset input coordinates with a second noise vector before evaluating ridged noise, splat masks or smoke; bake warped maps offline; runtime shaders use at most one warp | `modeler-expert` + `procedural-gen` (baked) / `lookdev-artist` (shader) | Same seed reproduces the output; contours differ from the unwarped baseline; runtime warp ≤`[ASSUMPTION] <value>` ms A/B delta |
| Hydraulic erosion | Gen | Selective | Offline droplet erosion pass over the heightmap (Python/GDScript/Blender) → `terrain_3d` | `modeler-expert` + `procedural-gen` | Seed reproducible; channels visible in a heightmap diff; no holes or NaN heights |
| Procedural textures / texture splatting | Gen | Adopt | `uv1_world_triplanar` / spatial shader noise, slope/height/wetness masks, `terrain_3d` splat maps (outdoor) | `lookdev-artist` | ≤`[ASSUMPTION] <value>` ms A/B delta vs a single-texture baseline; no crawling or shimmer in the pan |
| Procedural foliage | Gen | Defer (outdoor) | L-system / recursive branching + seeded `MultiMeshInstance3D` scatter | `modeler-expert` + `procedural-gen` | Same seed → identical count and positions; several variants; ≤1 draw call per variant |
| Wave Function Collapse | Layout | Selective (layout, not rendering) | Constraint/adjacency-rule tile or module solver for room and prop placement; pair with a `level-design` soft-lock check | `game-designer` (rules) + `general` (implementation) | Same seed → identical layout; all adjacency rules satisfied; soft-lock check passes |
| Stepped massing | Layout | Selective | Stacked or staggered tiers on walls, ceilings, pillars and backdrops, shaped at greybox. Keep tiers off the walkable floor and camera-arm space; give a tier stack one flat collision proxy; any walkable level change gets a ramp collider and a re-baked `NavigationRegion3D` (UNVERIFIED) | `game-designer` (rules) + `general` (greybox) + `lookdev-artist` (look) | A/B against a flat wall: tier edges break the silhouette; walking and strafing never snags; no camera pop on a 360° turn |
| PBR materials | Rep | Adopt (baseline) | `ORMMaterial3D` with `orm_texture` (R=AO, G=roughness, B=metallic, linear), or per-channel slots on `StandardMaterial3D` | `modeler-expert` (maps) + `lookdev-artist` (setup) | Dielectrics metallic 0, metals metallic 1; ORM channels read correctly in an A/B toggle; ORM textures non-sRGB |
| Surface imperfections | Rep | Adopt (environment) | `detail_enabled`, `detail_albedo`, `detail_normal`, `detail_mask`, `detail_blend_mode`; ORM breakup; `Decal` for local grime | `modeler-expert` (maps) + `lookdev-artist` (layering) | Detail visible in a grazing-angle still; ≤`[ASSUMPTION] <value>` ms A/B delta |
| Beveling | Rep | Selective (hero assets) | Blender Bevel modifier with weighted normals; baked bevel normal map for repeated props; collapse bevels at LOD1+ | `modeler-expert` + `lookdev-artist` | Thin specular edge highlight vs a hard-edge baseline; bevel triangles gone by LOD1 |
| Instancing | Rep | Adopt | `MultiMeshInstance3D` + per-instance transforms/custom data; static props only, chunked per room or module | `modeler-expert` (setup) + `optimizator` (budget) | N copies render in one draw call per MultiMesh; chunk AABBs within limit |
| Vertex animation texture | Rep | Defer (fallback) | CPU bake of position and normal textures; `ShaderMaterial` on a `MultiMeshInstance3D` per archetype; non-looping clips clamp | `modeler-expert` (bake) + `optimizator` (budget) | A/B vs the skinned far variant on the minimum target: animation time drops; no visible distortion in clip blends |
| Geometry clipmaps | Rep | Defer (long outdoor vistas only) | `terrain_3d` is itself a clipmap terrain; no separate ring system | `optimizator` + `modeler-expert` | No pop in 0.5 s frame-interval checks; triangle count within budget |
| Displacement | Rep | Selective | Vertex-stage displacement on static geometry; parallax occlusion (`heightmap_enabled`) on higher tiers only; none on skinned characters | `modeler-expert` (geometry) + `lookdev-artist` (shader) | Silhouette differs from the flat baseline; no cracks across fixed camera angles at LOD transitions |
| Alpha-cut foliage | Rep | Defer (outdoor) | `TRANSPARENCY_ALPHA_SCISSOR`, `alpha_scissor_threshold`, `alpha_antialiasing_mode` | `modeler-expert` (cards) + `lookdev-artist` (material) | Cutout shadows present; no shimmer in the pan |
| Animated normals | Rep | Selective | Spatial shader `TIME`-offset normal maps on wet surfaces and pools | `lookdev-artist` | Offset changes over 2 s with a stationary camera; ≤`[ASSUMPTION] <value>` ms A/B delta |
| Beer's Law (transport law) | Light | Adopt | Exponential transmittance `T = exp(-σ·d)` behind volumetric and depth fog density, `FogVolume` density and SSS transmittance | `lookdev-artist` | Transmittance through a `FogVolume` falls exponentially with path length in matched stills |
| Volumetric fog | Light | Selective | `Environment.volumetric_fog_*`, local `FogVolume`s, per-light `light_volumetric_fog_energy`; per-tier volume size | `lookdev-artist` | Shaft visible vs fog-off; within the fog pool |
| God rays | Light | Selective (via fog) | Shadow-casting practicals and openings scattering through volumetric fog | `lookdev-artist` | Shafts stay aligned with occluders across fixed camera angles; no discontinuity in the pan |
| Emissive + bloom | Light | Adopt (restrained) | `emission_*` + `Environment.glow_*`; a real light where light must spill | `lookdev-artist` | Glow on/off difference shows bloom only on intended accents |
| Soft shadows | Light | Adopt (per tier) | `shadow_blur`, `shadow_opacity`, `soft_shadow_filter_quality`; omni lights use `light_size` | `lookdev-artist` + `optimizator` (budget) | Visible penumbra in a matched still; shadowed lights and shadow-pass time within budget |
| Cascade shadow maps | Light | Defer (outdoor) | `DirectionalLight3D.directional_shadow_*` with per-tier split count and size | `lookdev-artist` + `optimizator` | No cascade seam pop in the pan; interior scenes have no shadowed `DirectionalLight3D` |
| Particle simulation | Light | Adopt | `GPUParticles3D` + `ParticleProcessMaterial` or `effekseer`; pooled emitters | `lookdev-artist` | No emitter instantiated during play; within the particles pool |
| Rayleigh scattering / aerial perspective | Light | Defer (outdoor) | `Environment.fog_*` + `ProceduralSkyMaterial` | `lookdev-artist` | Distant colour shifts toward `fog_light_color` with depth |
| Image-based lighting | Light | Selective | `Environment.ambient_light_source`, `BG_SKY`, local `ReflectionProbe` | `lookdev-artist` | A/B shows the sky colour contribution in open scenes and none where the sky is unreachable |
| Global illumination | Light | Selective | Baked `LightmapGI` for static areas; SDFGI/VoxelGI or faked bounce lights elsewhere | `lookdev-artist` + `optimizator` | Bounce visible in a matched still; within the other-effects pool |
| Ambient occlusion | Light | Adopt (baked) | ORM R channel (`ao_enabled`, `ao_light_affect`); SSAO optional on higher tiers | `modeler-expert` + `lookdev-artist` | Baked AO darkens crevices in an A/B toggle; screen-space AO within budget |
| Subsurface scattering | Light | Selective | `subsurf_scatter_*`; never on crowd characters | `lookdev-artist` | Enabled only on listed materials; backlit A/B shows transmission |
| Screen-space reflections | Light | Selective (higher tiers) | `Environment.ssr_*`; `ReflectionProbe` as baseline | `lookdev-artist` | No reflection discontinuity in the pan; within the other-effects pool |
| Planar reflection | Light | Skip | Mirrored `SubViewport` + projection shader | — | N/A |
| Volumetric clouds | Light | Skip | Custom sky raymarch / layered cards | — | N/A |
| Occlusion culling | Rep | Adopt | `OccluderInstance3D` per module; `rendering/occlusion_culling/use_occlusion_culling`. Does not cull shadow passes | `optimizator` | Draw calls drop behind a wall; no visible object disappears in the pan |
| Visibility-range HLOD | Rep | Selective | `GeometryInstance3D.visibility_range_*` on props and characters, never walls | `optimizator` | No flicker at range edges; draw calls or triangles drop in A/B |
| Mesh LOD | Rep | Adopt | Import auto LOD; `lod_bias`. Auto LOD does not cut skinning cost, so crowd characters need a skinned far variant | `modeler-expert` + `optimizator` | Far variant is cheaper than near; no visible pop in the pan |
| Light distance fade & shadow-caster masking | Light | Adopt | `Light3D.distance_fade_*`, `Light3D.shadow_caster_mask` (UNVERIFIED) | `optimizator` + `lookdev-artist` | Shadow-pass time drops in A/B; no light pop in the pan |
| Positional shadow atlas | Light | Adopt | `rendering/lights_and_shadows/positional_shadow/atlas_size` per tier | `optimizator` | No acne or flicker; shadow-pass time within budget |
| Impostor LOD | Rep | Defer (long sightlines only) | No built-in node: baked billboard cards; shadows off | `modeler-expert` + `optimizator` | No visible swap in the pan; triangle count drops |
| Decals | Rep | Selective | `Decal` nodes for local stains and grime | `lookdev-artist` | Visible in a matched still; ≤`[ASSUMPTION] <value>` ms A/B delta |
| Light flicker | Light | Selective | Seeded script varying light energy; accessibility setting for amplitude | `lookdev-artist` | Same seed reproduces the sequence; mean energy stays near the base value |
| Anti-aliasing / render scale | Light | Adopt (TAA); Selective (FSR2) | `Viewport.use_taa`, `Viewport.scaling_3d_mode` | `lookdev-artist` + `optimizator` | No ghost trail or added shimmer; FSR2 only with a GPU-bound measurement on record |
| Character rim | Light | Selective | `BaseMaterial3D.rim_enabled`, `rim`, `rim_tint` (lighting-based) | `lookdev-artist` | Character edge separates from the background in a lit still |
| Shader precompilation | Rep | Adopt | Ubershaders and pipeline precompilation; export Shader Baker. Warm every variant behind the loading screen. Effekseer coverage UNVERIFIED | `performance-engineer` | On a release export after warm-up, pipeline compilation counters do not rise on first appearance; no first-use hitch |
| Object pooling | Rep | Adopt | Pre-warmed, scene-owned enemy and emitter pools ([performance budget](performance-budget.md#pooling-and-hot-paths)) | `performance-engineer` (pools) + `general` (reset) | Nothing instantiated during play; a reused instance matches a fresh one; pooled nodes do not process or collide |
| Shared flow field | Rep | Defer | Custom. Trigger: many agents sharing one goal and the [path query budget](performance-budget.md#pathing-and-physics) making them lag. Stacked floors rule out a flat 2D grid | `general` (implementation) + `performance-engineer` (trigger) | Not applicable until the trigger is measured |
| Spatial grid | Rep | Selective | Neighbour queries for separation and grouping ([group behaviour](performance-budget.md#group-behaviour)). First try `NavigationAgent3D.avoidance_enabled` | `general` (implementation) + `performance-engineer` (trigger) | Agents do not stack; no neighbour returned from another floor; AI pool within budget |

## Verification protocol

Every adopted or selective technique is judged against a baseline capture with **the same camera, exposure, time of day, seed and enemy density**:

1. Capture a still, a **slow pan** (`[ASSUMPTION] <duration and speed>`), and the busiest crowd moment (`[ASSUMPTION] <peak enemy count>`) using `game_screenshot` or the project's capture tool. For pan criteria, compare frames at fixed intervals.
2. Record frame time via `game_performance` before and after; check `game_get_errors` for new warnings/errors. For per-effect ms deltas, run a **toggle A/B** (effect enabled vs disabled) at the same camera, exposure, seed and density, taking the median frame time; never compare across different scenes.
3. Inspect a second camera angle and the least capable available target. Check any lighting or visibility rules the project defines on every tier.
4. **Budgets and visual limits:** frame-time, effect-pool and shadow-pass budgets are in the [performance budget](performance-budget.md). Every row's ms criterion and the cumulative budget there must both pass.

## Build order

Aligned with the [GDD milestones](GDD.md#milestones):

0a. **Rendering framework:** PBR/ORM conventions, shared shader and material library, one `Environment` preset resource.
0b. **Layout framework (with the greybox milestone, `game-designer` + `general`):** seeded RNG and layout rules before art is placed on top.
1. **Look pass 1:** `Environment` preset, lighting, occlusion culling, shadow settings, main surface materials, local fog, particles and restrained bloom.
2. **Look pass 2:** triplanar/procedural blending, relief detail, selective SSS, animated normals and reflections on higher tiers.
3. **Later profiles:** procedural foliage, sky lighting and aerial perspective, cascade shadow maps, weather surfaces.
4. **Every pass:** apply the [verification protocol](#verification-protocol). Hand mesh/LOD/instanced-asset/heightmap authoring to `modeler-expert` and culling fixes to `optimizator`.

## Agent ownership

| Agent / skills | Owns |
|---|---|
| `lookdev-artist` | Lighting, `Environment`, PBR material setup, surface detail layering, shaders, shadows, particles/VFX, post-processing, before/after visual and frame-time verification |
| `modeler-expert` (with `procedural-gen`, `create-game-assets`) | Meshes, LOD chains, glTF/GLB import, textures and decals, MultiMesh instancing, terrain heightmaps and erosion passes, procedural foliage geometry |
| `optimizator` (with `performance-optimization`) | Frustum, occlusion and LOD culling; frame-budget diagnosis |
| `performance-engineer` | [Performance budget](performance-budget.md) numbers; runtime rows of the [technique ledger](#technique-ledger) and triggers for flow field and spatial grid |
| `game-designer` + `general` (with `procedural-gen`, `level-design`) | Layout rules and level generation; no art direction |
| `general` (with `game-ai`) | Implementation of enemy reset on reuse, shared flow field and spatial grid; no behaviour design |
| `orchestrator` | Coordination and delegation; never edits |

## Open questions

- Confirm the `[ASSUMPTION]` visual limits in the [performance budget](performance-budget.md).
- Measurements on the minimum target are pending.
