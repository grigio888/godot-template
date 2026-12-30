extends SceneTree
## Layout and load-time measurements for a dungeon type over many seeds.
## Prints flat and ramp corridor lengths (taut, door to door), room radii,
## walk, group density, rejection reasons, generation and build time.
## Run: godot --headless --path . --script res://tests/dungeon_metrics.gd
## Optional: -- --type=NAME (a file in resources/dungeon, without .tres)
## --kind=level|grid --seeds=N (layout only, per difficulty)
## --builds=N (full builds per difficulty) --first=S
## --kind=grid applies the grid overrides of grid_generator_test.gd to the type.

const Generator := preload("res://scripts/dungeon/level_generator.gd")
const DIFFICULTIES: Array[float] = [0.0, 0.25, 0.5, 0.75, 1.0]


func _initialize() -> void:
	await process_frame
	var args := {"type": "example_dungeon", "kind": "level", "seeds": "40", "builds": "4",
			"first": "1"}
	for arg in OS.get_cmdline_user_args():
		var parts := arg.trim_prefix("--").split("=")
		args[parts[0]] = parts[1]
	var type: Resource = load("res://resources/dungeon/%s.tres" % args["type"])
	var generator: Script = load(args.get("generator", "res://scripts/dungeon/level_generator.gd"))
	if args["kind"] == "grid":
		generator = load("res://scripts/dungeon/grid_generator.gd")
		type = type.duplicate()
		type.chamber_room_min = 18
		type.navmesh_factor = 0.96
	var one: Resource = type.duplicate()
	var seeds := int(args["seeds"])
	var first := int(args["first"])
	var all_flat: Array[float] = []
	var all_ramp: Array[float] = []
	var all_radii: Array[float] = []
	var all_reasons := {}
	for d in DIFFICULTIES:
		var flat: Array[float] = []
		var ramp: Array[float] = []
		var radii: Array[float] = []
		var times: Array[float] = []
		var walks: Array[float] = []
		var attempts: Array[float] = []
		var reasons := {}
		var failed := 0
		var rooms := 0
		var groups := 0
		var area := 0.0
		for s in range(first, first + seeds):
			var layout: RefCounted = null
			var started := Time.get_ticks_usec()
			for k in type.max_attempts:
				one.max_attempts = k + 1
				var result: Dictionary = generator.generate(s, one, d, k)
				if result["layout"] != null:
					layout = result["layout"]
					break
				var text: String = result["error"]
				var reason: Variant = str_to_var(text.substr(text.find("{")))
				for key: String in reason:
					reasons[key] = reasons.get(key, 0) + reason[key]
					all_reasons[key] = all_reasons.get(key, 0) + reason[key]
			times.append((Time.get_ticks_usec() - started) / 1000.0)
			if layout == null:
				failed += 1
				continue
			attempts.append(layout.attempt + 1)
			walks.append(layout.path_length_m / layout.params["path_target_m"])
			for c: Dictionary in layout.corridors:
				(ramp if c["ramp"] else flat).append(c["length"])
			rooms += layout.rooms.size()
			groups += layout.groups.size()
			for room: Dictionary in layout.rooms:
				var outline: PackedVector2Array = room["outline"]
				var a := _area(outline)
				area += a
				# Radius of the circle with the same floor area.
				radii.append(sqrt(a / PI))
		all_flat.append_array(flat)
		all_ramp.append_array(ramp)
		all_radii.append_array(radii)
		print("d=%.2f %d seeds (%d failed)  rooms %.1f  groups %.1f  room m2/group %.0f\n  flat %s\n  ramp %s\n  radius %s\n  walk/target %s\n  attempts %s\n  gen ms %s\n  reasons %s"
				% [d, seeds, failed, rooms / float(seeds - failed), groups / float(seeds - failed), area / maxi(groups, 1),
				_spread(flat), _spread(ramp), _spread(radii), _spread(walks), _spread(attempts), _spread(times), reasons])
	print("ALL flat %s\nALL ramp %s\nALL radius %s\nALL reasons %s" % [_spread(all_flat), _spread(all_ramp), _spread(all_radii), all_reasons])

	var builds := int(args["builds"])
	if builds > 0:
		var made_by: Script = load("res://scripts/dungeon/grid_build.gd" if args["kind"] == "grid"
				else "res://scripts/dungeon/level_build.gd")
		for d in DIFFICULTIES:
			var load_ms: Array[float] = []
			var walk_s: Array[float] = []
			var rejected := 0
			for s in range(first, first + builds):
				var started := Time.get_ticks_usec()
				var made: Dictionary = made_by.create(root, s, type, d)
				load_ms.append((Time.get_ticks_usec() - started) / 1000.0)
				rejected += made["rejected"].size()
				if made["layout"] == null:
					print("  FAIL build seed %d d %.2f: %s" % [s, d, made["error"]])
					continue
				walk_s.append(made["layout"].path_length_m / 5.0)
				made["builder"].free()
				await physics_frame
			print("build d=%.2f: %d maps, %d rejected\n  load ms %s\n  navmesh walk s %s" % [d, builds, rejected, _spread(load_ms), _spread(walk_s)])
	quit(0)


func _area(p_outline: PackedVector2Array) -> float:
	var total := 0.0
	for i in p_outline.size():
		total += p_outline[i].cross(p_outline[(i + 1) % p_outline.size()])
	return absf(total) * 0.5


func _spread(p_values: Array[float]) -> String:
	if p_values.is_empty():
		return "-"
	var sorted := p_values.duplicate()
	sorted.sort()
	var parts: Array[String] = ["n %d" % sorted.size()]
	for at: float in [0.0, 0.25, 0.5, 0.75, 1.0]:
		parts.append("p%d %.2f" % [roundi(at * 100), sorted[roundi(at * (sorted.size() - 1))]])
	return ", ".join(parts)
