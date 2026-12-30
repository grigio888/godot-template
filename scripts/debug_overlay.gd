extends CanvasLayer
## Debug overlay for the greybox arena.
##
## Shows FPS, player position/velocity, enemy counts (demo enemy + spawned
## stubs), the keybind help and an event log pulled from the debug arena
## root. Refreshes on a fixed interval instead of every frame.
##
## Event-log windowing: the Label shows only the newest LOG_LINES entries, and
## the arena root trims older ones at MAX_LOG_ENTRIES (scripts/debug_arena.gd).
## This is an explicitly windowed log, not a ScrollContainer, so the scene stays
## editor-saveable.

const REFRESH_INTERVAL := 0.25
## Newest-N window for the event log; the header line shows the window state so
## the truncation is visible at runtime.
const LOG_LINES := 12
## The demo enemy script, used to count demo enemies.
const ENEMY_SCRIPT := preload("res://demo/src/Enemy.gd")

@onready var label: Label = $Label
@onready var level = get_parent()

var _refresh_timer := 0.0


func _process(p_delta: float) -> void:
	_refresh_timer += p_delta
	if _refresh_timer < REFRESH_INTERVAL:
		return
	_refresh_timer = 0.0
	_refresh()


func _refresh() -> void:
	if level == null:
		return
	var fps: float = Performance.get_monitor(Performance.TIME_FPS)
	var stub_count: int = level.stubs_root.get_child_count()
	# Every direct child of the arena running the demo Enemy script counts.
	var demo_enemies := 0
	for child in level.get_children():
		if child.get_script() == ENEMY_SCRIPT:
			demo_enemies += 1
	var lines: Array[String] = []
	lines.append("FPS: %.0f" % fps)
	lines.append("Player pos: %s" % level.player.global_position)
	lines.append("Player vel: %s" % level.player.velocity)
	lines.append("Enemies: demo %d + stubs %d = %d" % [demo_enemies, stub_count, demo_enemies + stub_count])
	lines.append("--- keys ---")
	# Player movement keys, from scripts/debug_player_animated.gd.
	lines.append("WASD move (camera-relative)   Shift sprint x2")
	lines.append("E/Space up   Q down   +/- or wheel adjust speed")
	lines.append("LMB swing sword   G gravity   C collision")
	lines.append("1/2/3 spawn archetype A/B/C   4 despawn all")
	lines.append("K next creature clip (idle/walk/run/attack/stagger/death)")
	lines.append("L torch   N noise pulse   B bright/dark   F8 quit")
	var log: Array = level.event_log
	# Windowed log: newest LOG_LINES of the MAX_LOG_ENTRIES held.
	lines.append("--- events (newest %d of %d held) ---" % [mini(log.size(), LOG_LINES), log.size()])
	for i in range(maxi(0, log.size() - LOG_LINES), log.size()):
		lines.append(str(log[i]))
	var text := ""
	for line in lines:
		text += line + "\n"
	label.text = text
