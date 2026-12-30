# Deferred and revisit later

**Version:** 0.1 · **Updated:** YYYY-MM-DD · [GDD](GDD.md) · [Gameplay](#gameplay-and-scope) · [Player model](#player-model-and-animation) · [Testing](#testing-and-performance) · [Level](#level-construction-and-look)

Things already noticed that are to be revisited or added later. Nothing here is a new decision. Remove a row once it is done or decided, and record decisions in the [GDD](GDD.md#decisions).

## Gameplay and scope
- <What> — why deferred: <reason>; revisit when: <trigger>.

## Player model and animation
- Licence and origin of `assets/models/player.glb` are unverified — why deferred: no licence or source record came with the model; revisit when: before sharing or releasing the project or the model.
- The model has no stagger or death clip; `scripts/creature_visual.gd` uses `land` and `jump` as stand-ins — why deferred: the clips are not authored; revisit when: creatures need real hit and death animation.

## Testing and performance
- <What> — why deferred: <reason>; revisit when: <trigger>.

## Level construction and look
- Known defect: the sealed-level check in `tests/level_build_test.gd` fails at difficulty 0.25, seed 5 (2 back faces at a shaft corner, 0 rays escape) — why deferred: a ray passes exactly through the edge where a ledge floor meets the shaft corner, and welding or tucking the corner did not fix it; revisit when: shaft or ledge geometry changes, or a gap is visible in play.
