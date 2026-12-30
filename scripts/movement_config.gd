class_name MovementConfig
extends Resource
## Reusable movement tuning for the debug arena and the generators.
##
## Shared by scripts/debug_player.gd (player locomotion) and
## scripts/debug_arena.gd (enemy chase speed) so every movement number lives
## in ONE resource (resources/movement_config.tres) instead of hardcoded
## literals spread across scripts. The base classes demo/src/Player.gd and
## demo/src/Enemy.gd are read-only and keep their own defaults; the debug
## layer overrides them at runtime from this config.
##
## Units: metres/second for speeds, metres/second^2 for gravity, metres for
## the jump apex.

## Horizontal walking speed (m/s).
@export var walk_speed_mps: float = 5.0
## Horizontal sprint speed (m/s), selected with SHIFT.
@export var sprint_speed_mps: float = 10.0
## Downward acceleration (m/s^2) applied every physics frame while airborne.
@export var gravity_mps2: float = 20.0
## Desired jump apex height (m) above the launch point.
@export var jump_apex_height_m: float = 2.0
## Chase speed of a slow enemy archetype (m/s).
@export var slow_chase_speed_mps: float = 6.0
## Default enemy chase speed (m/s); the debug arena's demo Enemy runs at this.
@export var enemy_chase_speed_mps: float = 7.0
## Chase speed of a fast enemy archetype (m/s).
@export var fast_chase_speed_mps: float = 8.0
## How fast the debug player's model turns toward its movement direction
## (exponential smoothing rate, 1/s; higher is snappier).
@export var turn_speed: float = 12.0


## Launch speed (m/s) for a jump whose apex reaches `jump_apex_height_m`
## under `gravity_mps2`. Kinematics: apex = v0^2 / (2 g), so v0 = sqrt(2 g h).
## The 2.0 below is the kinematic constant of that formula, not a tuning
## value; every tuned number comes from the exported fields above.
func jump_launch_speed() -> float:
	return sqrt(2.0 * gravity_mps2 * jump_apex_height_m)