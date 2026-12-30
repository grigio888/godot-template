extends RefCounted
## Sealing sweep for a built multi-level dungeon: rays from walkable positions on
## every level must only ever meet the front of a surface. The level's colliders
## and its rendered meshes are swept separately, on private physics layers, so
## rocks and markers can neither hide a gap nor cause a false hit.
##
## A helper for level_build_test.gd, not a test to run on its own.
## Usage: var copies := LevelSeal.add_copies(builder), wait two physics frames,
## LevelSeal.sweep(...), then free the copies.

const COLLIDER_LAYER := 1 << 20
const RENDERED_LAYER := 1 << 21
const HOLDERS: Array[String] = ["Floor", "Ceiling", "Shafts", "Walls"]
## Rays aimed at each ledge rim.
const RIM_RAYS := 1500


static func add_copies(p_builder: Node3D) -> Node3D:
	var root := Node3D.new()
	root.name = "SealCopies"
	p_builder.add_child(root)
	for holder: String in HOLDERS:
		for body in p_builder.get_node(holder).get_children():
			# A grid body may be seen only (stair steps) or walked on only (the ramp).
			if body.has_node("Collider"):
				var collider := (body.get_node("Collider") as CollisionShape3D).shape as ConcavePolygonShape3D
				_copy(root, collider.get_faces(), COLLIDER_LAYER, holder)
			if body.has_node("Mesh"):
				_copy(root, (body.get_node("Mesh") as MeshInstance3D).mesh.get_faces(), RENDERED_LAYER, holder)
	return root


static func _copy(p_root: Node3D, p_faces: PackedVector3Array, p_layer: int, p_holder: String) -> void:
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(p_faces)
	shape.backface_collision = true
	var body := StaticBody3D.new()
	body.collision_layer = p_layer
	body.collision_mask = 0
	body.set_meta("holder", p_holder)
	var instance := CollisionShape3D.new()
	instance.shape = shape
	body.add_child(instance)
	p_root.add_child(body)


## {"rays", "back", "escaped", "levels", "first": description of the first bad ray}
## p_max_lift: highest ray origin over the floor.
static func sweep(p_builder: Node3D, p_layout: RefCounted, p_seed: int, p_random_rays: int,
		p_max_lift := 4.0) -> Dictionary:
	var space := p_builder.get_world_3d().direct_space_state
	var rng := RandomNumberGenerator.new()
	rng.seed = p_seed
	# Walkable triangles of the navmesh, grouped by level.
	var mesh: NavigationMesh = p_builder.nav_region.navigation_mesh
	var vertices := mesh.get_vertices()
	var levels := {}
	for i in mesh.get_polygon_count():
		var polygon := mesh.get_polygon(i)
		for n in range(1, polygon.size() - 1):
			var triangle: Array[Vector3] = [vertices[polygon[0]], vertices[polygon[n]], vertices[polygon[n + 1]]]
			var level := roundi((triangle[0].y + triangle[1].y + triangle[2].y) / 3.0 / p_layout.level_height_m)
			if not levels.has(level):
				levels[level] = []
			(levels[level] as Array).append(triangle)

	var rays: Array = []
	var keys := levels.keys()
	keys.sort()
	for k in p_random_rays:
		var triangles: Array = levels[keys[k % keys.size()]]
		var origin := _walkable(triangles[rng.randi_range(0, triangles.size() - 1)], rng, p_max_lift)
		var lift := rng.randf_range(-0.2, 0.2) if k % 2 == 0 else rng.randf_range(-1.5, 1.5)
		var yaw := rng.randf() * TAU
		rays.append([origin, Vector3(cos(yaw), lift, sin(yaw)).normalized()])

	# Aimed at the seams of every ledge opening, from the floors around it.
	for index in p_layout.ledges.size():
		var ledge: Dictionary = p_layout.ledges[index]
		var hole: PackedVector2Array = p_builder.openings[index]
		var centre := Vector2.ZERO
		for point in hole:
			centre += point / hole.size()
		var near: Array = []
		for room: int in [ledge["upper"], ledge["lower"]]:
			var height: float = p_layout.rooms[room]["floor_y"]
			for triangles: Array in levels.values():
				for triangle: Array in triangles:
					var at: Vector3 = triangle[0]
					if absf(at.y - height) < 1.0 and Vector2(at.x, at.z).distance_to(centre) < 9.0:
						near.append(triangle)
		if near.is_empty():
			continue
		var top: float = p_layout.rooms[ledge["upper"]]["floor_y"]
		for k in RIM_RAYS:
			var edge := rng.randi_range(0, hole.size() - 1)
			var rim := hole[edge].lerp(hole[(edge + 1) % hole.size()], rng.randf())
			var origin := _walkable(near[rng.randi_range(0, near.size() - 1)], rng, p_max_lift)
			var target := Vector3(rim.x, top + rng.randf_range(-0.25, 0.25), rim.y)
			rays.append([origin, origin.direction_to(target)])

	var result := {"rays": 0, "back": 0, "escaped": 0, "levels": keys.size(), "first": ""}
	for ray: Array in rays:
		for layer: int in [COLLIDER_LAYER, RENDERED_LAYER]:
			result["rays"] += 1
			var origin: Vector3 = ray[0]
			var query := PhysicsRayQueryParameters3D.create(origin, origin + ray[1] * 400.0, layer)
			query.hit_back_faces = true
			var any := space.intersect_ray(query)
			var what := ""
			if any.is_empty():
				result["escaped"] += 1
				what = "left the level"
			else:
				query.hit_back_faces = false
				var front := space.intersect_ray(query)
				if front.is_empty() or (front["position"] as Vector3).distance_to(any["position"]) > 0.02:
					result["back"] += 1
					what = "back of %s at %s" % [(any["collider"] as Node).get_meta("holder"), any["position"]]
			if not what.is_empty() and (result["first"] as String).is_empty():
				result["first"] = "%s ray from %s: %s" % ["collider" if layer == COLLIDER_LAYER else "rendered", origin, what]
	return result


static func _walkable(p_triangle: Array, p_rng: RandomNumberGenerator, p_max_lift: float) -> Vector3:
	var u := p_rng.randf()
	var v := p_rng.randf()
	if u + v > 1.0:
		u = 1.0 - u
		v = 1.0 - v
	var at: Vector3 = p_triangle[0] + (p_triangle[1] - p_triangle[0]) * u + (p_triangle[2] - p_triangle[0]) * v
	return at + Vector3.UP * p_rng.randf_range(0.3, p_max_lift)
