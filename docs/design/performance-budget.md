# Performance Budget

**Version:** 0.1 · **Updated:** YYYY-MM-DD · [GDD](GDD.md) · [Visual direction](visual-direction.md)

Every number in this document is an `[ASSUMPTION]`: a starting target that has not been measured on target hardware. Targets, budgets and caps change only when a measurement or a recorded decision says so. Replace each `<value>` before using a row as a gate.

## Targets

| Target | Resolution | Frame time | Renderer | Role |
|---|---|---|---|---|
| `<min target>` | `[ASSUMPTION] <value>` | `[ASSUMPTION] <value>` ms | Forward Plus | Pass/fail gate |
| `<higher tier>` | `[ASSUMPTION] <value>` | `[ASSUMPTION] <value>` ms | Forward Plus | Same ceilings; extra speed is quality headroom |

- A higher-tier pass never waives a minimum-target failure.
- **Peak load:** `[ASSUMPTION] <value>` awake enemies. This is one shared cap on all platforms, with no density tier.
- Pre-placed dormant groups are not simulated and do not count toward the cap.

## Accounting rule

- CPU and GPU are budgeted in separate columns and are **never added together**. Each must fit the frame time on its own.
- Pool figures are medians over `[ASSUMPTION] <value>` seconds.
- At peak load on the minimum target, with vsync off and under sustained load, wall-clock p99 must be within `[ASSUMPTION] <value>` ms.

## Frame pools

All tiers use the same pool ceilings.

### GPU

| Pool | Budget |
|---|---|
| Opaque geometry + depth prepass + lighting (incl. skinned enemies) | `[ASSUMPTION] <value>` ms |
| Shadow maps | `[ASSUMPTION] <value>` ms |
| Volumetric fog + god rays | `[ASSUMPTION] <value>` ms |
| Particles/VFX | `[ASSUMPTION] <value>` ms |
| Other selective effects | `[ASSUMPTION] <value>` ms |
| GPU skinning compute | `[ASSUMPTION] <value>` ms |
| Tonemap/UI/composite | `[ASSUMPTION] <value>` ms |
| Planned | `[ASSUMPTION] <value>` ms |
| Reserve | `[ASSUMPTION] <value>` ms |
| **Total** | `[ASSUMPTION] <value>` ms |

The effect layer (fog and rays, particles, other selective effects) has its own cumulative ceiling, `[ASSUMPTION] <value>` ms. Individual passes do not waive the total ([visual direction: verification protocol](visual-direction.md#verification-protocol)).

### CPU

| Pool | Budget |
|---|---|
| Gameplay + AI + perception + navigation | `[ASSUMPTION] <value>` ms |
| Physics (one step) | `[ASSUMPTION] <value>` ms |
| Animation | `[ASSUMPTION] <value>` ms |
| Render culling + submission (incl. shadows) | `[ASSUMPTION] <value>` ms |
| Audio/particle control/UI/other | `[ASSUMPTION] <value>` ms |
| Planned | `[ASSUMPTION] <value>` ms |
| Reserve | `[ASSUMPTION] <value>` ms |
| **Total** | `[ASSUMPTION] <value>` ms |

## Count ceilings

| Count | `<min target>` | `<higher tier>` |
|---|---|---|
| Shadow-pass draw calls | `[ASSUMPTION] <value>` | `[ASSUMPTION] <value>` |
| Shadowed positional lights | `[ASSUMPTION] <value>` | `[ASSUMPTION] <value>` |

The shadowed-light limit is `lookdev-artist`'s decision. [Visual direction](visual-direction.md) carries the same per-tier split.

## CPU techniques

### Animation LOD

- Advance `AnimationMixer` manually.
- Far rigs update at `[ASSUMPTION] <value>` Hz.
- Lit, on-screen enemies keep animating at a low update rate. Only unlit or unseen enemies freeze.
- **Cost test required:** measure animation and skinning time on the minimum target at peak load, including dormant groups that are on screen. Pass if the animation pool stays within budget.
- At most `[ASSUMPTION] <value>` LOD0 rigs at once.
- Stop the `AnimationPlayer` on hidden variants.

### Time-sliced perception

| Case | Latency |
|---|---|
| Alerts from hits, damage and scripted directives | Immediate (next physics tick) |
| Enemies within `[ASSUMPTION] <value>` m or already aware | `[ASSUMPTION] <value>` s |
| Distant or dormant enemies | `[ASSUMPTION] <value>` s |

- Stimuli are retained between slices.
- Debounce adds no latency.

### Group behaviour

All of it runs inside the gameplay/AI pool; record its measured cost.

- Separation: spatial hash with `[ASSUMPTION] <value>` m cells, max `[ASSUMPTION] <value>` neighbours, `[ASSUMPTION] <value>` Hz.
- Slot assignment: per group at `[ASSUMPTION] <value>` Hz.
- Slot path checks share the per-frame path query budget below.

### Pathing and physics

- Stagger re-pathing: `[ASSUMPTION] <value>` queries per frame.
- Shared flow field (deferred) and spatial grid (selective): triggers are in the [technique ledger](visual-direction.md#technique-ledger).
- Enemy physics diet: `[ASSUMPTION] <value>` collision shapes, no enemy-enemy collision, sleep unaware far enemies.
- A/B `physics/3d/physics_engine = "Jolt Physics"` against `"GodotPhysics3D"`.
- Set `physics/common/max_physics_steps_per_frame = [ASSUMPTION] <value>`.

### Pooling and hot paths

- Pre-warmed, scene-owned enemy and emitter pools. Reset and disable rules: [technique ledger](visual-direction.md#technique-ledger).
- Shader precompilation and warm-up behind the loading screen: [technique ledger](visual-direction.md#technique-ledger).
- Burst spawns are created during their telegraph and released together.
- No `print` in release hot paths.

## Asset budgets

Set by `modeler-expert`.

### Enemies

| Item | Budget |
|---|---|
| LOD0 triangles | `[ASSUMPTION] <value>`, hard cap `[ASSUMPTION] <value>` |
| Auto LOD ratios | `[ASSUMPTION] <value>` |
| Max influences per vertex | `[ASSUMPTION] <value>` |

| Archetype | LOD0 max bones | Far variant triangles | Far variant bones |
|---|---|---|---|
| `<archetype>` | `[ASSUMPTION] <value>` | `[ASSUMPTION] <value>` | `[ASSUMPTION] <value>` |

- The skinned far variant switches in at `[ASSUMPTION] <value>` m from the camera, with `[ASSUMPTION] <value>` m hysteresis.
- The far variant casts no shadows.
- **VAT is a fallback:** keep the skinned far variant; use Vertex Animation Textures only if far animation exceeds `[ASSUMPTION] <value>` ms on the minimum target.
  - `prototypes/vat_bench` compares the two; run it on the target hardware before deciding.
  - Implementation if adopted: positions and normals textures baked on the CPU; a `ShaderMaterial` on one `MultiMeshInstance3D` per archetype; non-looping clips clamp. Adopting it needs an exception to the rule that enemies are not `MultiMesh`.

### Player, props and textures

| Item | Budget |
|---|---|
| Player triangles | `[ASSUMPTION] <value>` |
| Player bones | `[ASSUMPTION] <value>` |
| Player textures | `[ASSUMPTION] <value>` |
| Props | `[ASSUMPTION] <value>` triangles |
| Rubble (via `MultiMesh`) | `[ASSUMPTION] <value>` triangles |
| Hero assets | `[ASSUMPTION] <value>` triangles |
| Texture pool | `[ASSUMPTION] <value>` |

### Character GLB gates

- `[ASSUMPTION] <value>` meshes and surfaces.
- UV0 present, single-sided.
- No `JOINTS_1`.
- No hair or strand geometry.
- Only clips used by the `AnimationTree`.

### Textures and import

- VRAM Compressed, mipmaps on.
- BC7 for albedo and normal; BC1 or BC4 for ORM; ORM kept linear.
- Enable only the compression formats the shipped platforms need.
- Skinned meshes use dynamic GI, never static. Check `meshes/light_baking` in each character's import settings.

## Pipeline

| Technique | Rule |
|---|---|
| Draw-call batching | One shared material per archetype |
| Light baking | Static areas only; moving and carried lights stay `BAKE_DYNAMIC` |
| Emitter pooling | Fixed, scene-owned pools |
| Quantization | Keep mesh compression on |
| Tree shaking | Ship only the addon binaries for the shipped platforms |

Benchmarks must use shared enemy `Mesh` and `Material` resources; a new mesh and material per stub makes draw-call measurements invalid.

## Verification

1. Follow steps 1–3 of the [visual direction verification protocol](visual-direction.md#verification-protocol), using the minimum target above as the least capable target.
2. Record process-time and physics-time monitor deltas against a run with zero enemies.
3. Record p95 and p99 frame time on a release export on the minimum target, vsync off, under sustained load.
4. Record `RENDER_TOTAL_OBJECTS_IN_FRAME`, `RENDER_TOTAL_PRIMITIVES_IN_FRAME`, `RENDER_TOTAL_DRAW_CALLS_IN_FRAME` and shadow-pass draw calls.

### Density gate

The peak awake-enemy count with AI, combat and effects running on the minimum target, p99 within budget. Run it **before tuning the milestone that depends on density** ([GDD milestones](GDD.md#milestones)).

If it fails, reduce fidelity in this order:

1. Animation rate.
2. Perception slicing.
3. Physics.
4. Effects.
5. The shared enemy cap: not below `[ASSUMPTION] <value>` without the user's approval.

## Open questions

- How to handle aspect ratios that differ between tiers.
- The hardware run on the minimum target is pending.
- The Jolt against GodotPhysics3D A/B result.
