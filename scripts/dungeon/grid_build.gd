extends RefCounted
## Builds a whole grid level, the grid counterpart of level_build.gd: generate,
## build the greybox, check the navmesh, dress it with markers and stubs, and
## let the visual kit (if any) add the art.

const Generator := preload("res://scripts/dungeon/grid_generator.gd")
const Builder := preload("res://scripts/dungeon/grid_builder.gd")
const Layout := preload("res://scripts/dungeon/level_layout.gd")
const LevelBuild := preload("res://scripts/dungeon/level_build.gd")
const Dressing := preload("res://scripts/dungeon/markers.gd")

const MAX_BUILDS := 6


## Same contract as level_build.create(). p_visual_kit: a visual_kit.gd script,
## or null for the greybox.
static func create(p_parent: Node, p_seed: int, p_type: Resource, p_difficulty: float,
		p_on_stage := Callable(), p_visual_kit: Script = null) -> Dictionary:
	var rejected: Array[String] = []
	var first := 0
	for build in MAX_BUILDS:
		var result := Generator.generate(p_seed, p_type, p_difficulty, first)
		var layout: Layout = result["layout"]
		if layout == null:
			return {"layout": null, "builder": null, "error": result["error"], "rejected": rejected}
		_stage(p_on_stage, "layout")
		var builder := Builder.new()
		builder.name = "Dungeon"
		builder.on_stage = p_on_stage
		p_parent.add_child(builder)
		builder.build(layout)
		var t := Time.get_ticks_usec()
		var reason := _check(layout, builder, p_type)
		builder.timings["verify"] = (Time.get_ticks_usec() - t) / 1000.0
		_stage(p_on_stage, "verify")
		if reason.is_empty():
			t = Time.get_ticks_usec()
			Dressing.add(builder, layout, Callable(builder, "ground_at"))
			builder.timings["markers_stubs"] = (Time.get_ticks_usec() - t) / 1000.0
			_stage(p_on_stage, "markers_stubs")
			if p_visual_kit:
				p_visual_kit.new().apply(builder, layout)
			return {"layout": layout, "builder": builder, "error": "", "rejected": rejected}
		rejected.append("attempt %d: %s" % [layout.attempt, reason])
		push_warning("[grid] seed %d difficulty %.2f: built map rejected, %s" % [p_seed, p_difficulty, rejected[-1]])
		p_parent.remove_child(builder)
		builder.free()
		first = layout.attempt + 1
	return {"layout": null, "builder": null, "rejected": rejected,
			"error": "grid build failed: seed=%d difficulty=%.3f: %d built maps rejected %s" % [p_seed, p_difficulty, MAX_BUILDS, rejected]}


static func _stage(p_on_stage: Callable, p_name: String) -> void:
	if p_on_stage.is_valid():
		p_on_stage.call(p_name)


## "" if the built map keeps the rules; makes the room with the longest walk on
## the navmesh the objective.
static func _check(p_layout: Layout, p_builder: Builder, p_type: Resource) -> String:
	var walks := LevelBuild.navmesh_walks(p_layout, p_builder.nav_region.navigation_mesh)
	if walks.has(-1.0):
		return "room %d is not on the navmesh" % walks.find(-1.0)
	var longest: float = walks.max()
	var target: float = p_layout.params["path_target_m"]
	if absf(longest - target) > target * p_type.path_tolerance:
		return "navmesh walk %.1f m against a target of %.0f m" % [longest, target]
	p_layout.set_objective(walks.find(longest), longest)
	return ""
