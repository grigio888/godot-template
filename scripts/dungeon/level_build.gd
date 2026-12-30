extends RefCounted
## Builds a whole level: generate a layout, mesh it, check the real navmesh, and
## dress it. A map whose built geometry breaks a rule is thrown away and the
## next generator attempt of the same seed is built, so the result stays a
## function of (seed, type, difficulty).

const Generator := preload("res://scripts/dungeon/level_generator.gd")
const Layout := preload("res://scripts/dungeon/level_layout.gd")
const Builder := preload("res://scripts/dungeon/level_builder.gd")
const Dressing := preload("res://scripts/dungeon/markers.gd")
const Rocks := preload("res://scripts/dungeon/rock_dressing.gd")

const MAX_BUILDS := 6

## Place rocks on a second thread while the colliders and navmesh are built.
## The result is the same either way.
static var threaded := true


## Adds the level ("Dungeon") to p_parent. Returns {"layout", "builder", "error",
## "rejected": Array[String]}; on error nothing is left in the tree.
## p_on_stage, if given, is called with the stage name as each stage ends.
static func create(p_parent: Node, p_seed: int, p_type: Resource, p_difficulty: float,
		p_on_stage := Callable()) -> Dictionary:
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
		var meshes := Rocks._load_meshes()
		var thread := Thread.new()
		# Rubble keeps clear of the objective room, which _check may still move.
		var objective := layout.objective_id
		var start := Callable()
		if threaded:
			start = func() -> void: thread.start(Rocks.place.bind(layout, builder, meshes))
		builder.build(layout, start)
		var waited := Time.get_ticks_usec()
		var placed: Array = thread.wait_to_finish() if thread.is_started() else []
		builder.timings["rocks_wait"] = (Time.get_ticks_usec() - waited) / 1000.0
		_stage(p_on_stage, "rocks_wait")
		var t := Time.get_ticks_usec()
		var reason := _check(layout, builder, p_type)
		builder.timings["verify"] = (Time.get_ticks_usec() - t) / 1000.0
		_stage(p_on_stage, "verify")
		if reason.is_empty():
			t = Time.get_ticks_usec()
			Dressing.add(builder, layout, Callable(builder, "ground_at"))
			builder.timings["markers_stubs"] = (Time.get_ticks_usec() - t) / 1000.0
			_stage(p_on_stage, "markers_stubs")
			t = Time.get_ticks_usec()
			if placed.is_empty() or layout.objective_id != objective:
				placed = Rocks.place(layout, builder, meshes)
			builder.add_child(Rocks.assemble(placed, meshes))
			builder.timings["rocks"] = (Time.get_ticks_usec() - t) / 1000.0
			_stage(p_on_stage, "rocks")
			return {"layout": layout, "builder": builder, "error": "", "rejected": rejected}
		rejected.append("attempt %d: %s" % [layout.attempt, reason])
		push_warning("[level] seed %d difficulty %.2f: built map rejected, %s" % [p_seed, p_difficulty, rejected[-1]])
		p_parent.remove_child(builder)
		builder.free()
		first = layout.attempt + 1
	return {"layout": null, "builder": null, "rejected": rejected,
			"error": "level build failed: seed=%d difficulty=%.3f: %d built maps rejected %s" % [p_seed, p_difficulty, MAX_BUILDS, rejected]}


static func _stage(p_on_stage: Callable, p_name: String) -> void:
	if p_on_stage.is_valid():
		p_on_stage.call(p_name)


## Walking distances on the baked navmesh from the entrance to every room centre
## (-1 if unreachable), on a private navigation map so the answer is immediate.
static func navmesh_walks(p_layout: Layout, p_mesh: NavigationMesh) -> Array[float]:
	var map := NavigationServer3D.map_create()
	NavigationServer3D.map_set_use_async_iterations(map, false)
	NavigationServer3D.map_set_active(map, true)
	var region := NavigationServer3D.region_create()
	NavigationServer3D.region_set_use_async_iterations(region, false)
	NavigationServer3D.region_set_map(region, map)
	NavigationServer3D.region_set_navigation_mesh(region, p_mesh)
	NavigationServer3D.map_force_update(map)
	var walks: Array[float] = []
	var from := p_layout.room_position(p_layout.entrance_id)
	for room in p_layout.rooms.size():
		var goal := p_layout.room_position(room)
		var path := NavigationServer3D.map_get_path(map, from, goal, true)
		var length := 0.0
		for i in range(1, path.size()):
			length += path[i - 1].distance_to(path[i])
		var reached := not path.is_empty() and path[-1].distance_to(goal) < 1.0
		walks.append(length if reached else -1.0)
	NavigationServer3D.free_rid(region)
	NavigationServer3D.free_rid(map)
	return walks


## "" if the built map keeps the rules. Makes the room with the longest walk on
## the navmesh the objective (the layout's estimate can be off by under a metre
## between two near-equal rooms).
static func _check(p_layout: Layout, p_builder: Builder, p_type: Resource) -> String:
	if p_builder.open_loops > 0:
		return "%d wall outlines do not close" % p_builder.open_loops
	var walks := navmesh_walks(p_layout, p_builder.nav_region.navigation_mesh)
	if walks.has(-1.0):
		return "room %d is not on the navmesh" % walks.find(-1.0)
	var longest: float = walks.max()
	var target: float = p_layout.params["path_target_m"]
	if absf(longest - target) > target * p_type.path_tolerance:
		return "navmesh walk %.1f m against a target of %.0f m" % [longest, target]
	p_layout.set_objective(walks.find(longest), longest)
	return ""
