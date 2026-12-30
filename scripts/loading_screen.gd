extends CanvasLayer
## Loading screen for a level. The level is built on the main thread, so no frame
## runs on its own while it builds: advance() is called after each build stage
## and repaints the window itself.

## Share of the build done when each stage ends (measured, roughly).
const DONE_AFTER := {
	"layout": 0.08, "spans": 0.2, "walls": 0.38, "floor_ceiling": 0.5, "bodies": 0.56,
	"navmesh": 0.68, "rocks_wait": 0.78, "verify": 0.8, "markers_stubs": 0.82,
	"rocks": 0.9, "decals": 0.93, "occluders": 0.97, "done": 1.0,
}
## Stages that end closer together than this share one repaint.
const REPAINT_MSEC := 60
const BAR_SIZE := Vector2(360, 4)
const BACKGROUND := Color(0.018, 0.015, 0.013)
const EMBER := Color(1.0, 0.55, 0.22)
const TEXT := Color(0.78, 0.72, 0.64)

## Repaints made by advance() since the last open().
var repaints := 0
## Fraction shown by the bar.
var progress := 0.0

var _title: Label
var _details: Label
var _fill: Polygon2D
var _ember: Polygon2D
var _painted_at := 0


func _init() -> void:
	layer = 100
	visible = false
	var back := ColorRect.new()
	back.color = BACKGROUND
	add_child(back)
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var centre := CenterContainer.new()
	back.add_child(centre)
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 18)
	centre.add_child(column)

	var holder := Control.new()
	holder.custom_minimum_size = Vector2(BAR_SIZE.x, 14)
	column.add_child(holder)
	# The moving parts are Polygon2D: a Node2D transform reaches the renderer at
	# once, while a Control's waits for an idle frame that never comes during
	# the build.
	_ember = _quad(Vector2(-5, -5), Vector2(10, 10))
	_ember.position = Vector2(BAR_SIZE.x * 0.5, 7)
	holder.add_child(_ember)

	_title = _label(column, "", 30, TEXT)
	_details = _label(column, "", 16, TEXT.darkened(0.3))

	var bar := Control.new()
	bar.custom_minimum_size = BAR_SIZE
	column.add_child(bar)
	var track := ColorRect.new()
	track.color = Color(0.13, 0.11, 0.1)
	track.size = BAR_SIZE
	bar.add_child(track)
	_fill = _quad(Vector2.ZERO, BAR_SIZE)
	bar.add_child(_fill)


## Shows the screen, empty. It is painted by the next frame.
func open(p_seed: int, p_difficulty: float, p_title := "Loading level") -> void:
	_title.text = p_title
	_details.text = "seed %d   difficulty %.2f" % [p_seed, p_difficulty]
	progress = 0.0
	repaints = 0
	_painted_at = 0
	_show_progress()
	visible = true


func close() -> void:
	visible = false


## Called when a build stage ends.
func advance(p_stage: String) -> void:
	# A rejected map is rebuilt: the bar holds rather than going back.
	progress = maxf(progress, DONE_AFTER.get(p_stage, progress))
	var now := Time.get_ticks_msec()
	if now - _painted_at < REPAINT_MSEC and p_stage != "done":
		return
	_painted_at = now
	repaints += 1
	_show_progress()
	# Answer the window manager, so a long build is not reported as hung.
	DisplayServer.process_events()
	RenderingServer.force_draw()


func _show_progress() -> void:
	_fill.scale = Vector2(progress, 1.0)
	# The ember turns and flickers with every repaint.
	_ember.rotation = PI * 0.25 + repaints * 0.35
	_ember.modulate.a = 1.0 if repaints % 2 == 0 else 0.65


func _quad(p_at: Vector2, p_size: Vector2) -> Polygon2D:
	var quad := Polygon2D.new()
	quad.color = EMBER
	quad.polygon = PackedVector2Array([p_at, p_at + Vector2(p_size.x, 0), p_at + p_size,
			p_at + Vector2(0, p_size.y)])
	return quad


func _label(p_parent: Control, p_text: String, p_size: int, p_colour: Color) -> Label:
	var label := Label.new()
	label.text = p_text
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", p_size)
	label.add_theme_color_override("font_color", p_colour)
	p_parent.add_child(label)
	return label
