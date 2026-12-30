extends Node
## Third-person camera collision for multi-level dungeons. It takes over the
## player's SpringArm3D, which cannot do this alone: its sphere starts at head
## height, often already touching a wall or rock, and a cast ignores whatever it
## starts inside of; and it only meets the wall's recessed collider, not the rock
## tiers and formations the player sees.
##
## Every rendered frame the probe sphere is swept from inside the player's
## capsule up to the arm pivot, then out along the arm, so the camera is always
## reached from the player's side of every surface. The camera keeps the yaw and
## pitch the player asked for: where something is in the way, only the arm gets
## shorter (the character fades when that brings the camera close).
##
## It collides on its own physics layer with the visible wall mesh and the rocks
## (floor, ceiling and shafts are already exact on layer 1). Those colliders are
## built only around the player, so loading a level costs nothing extra. Player
## collision and the navmesh are not involved.

const Rocks := preload("res://scripts/dungeon/rock_dressing.gd")

const CAMERA_LAYER := 1 << 9
## The arm's sphere was 0.5 m with a 0.25 m near plane. The near plane's corners
## lie 0.19 m from the camera at 16:9 and 0.25 m at 32:9.
const NEAR_M := 0.1
const PROBE_M := 0.3
## The sweep along the arm is this much thinner than the sweep up to the pivot,
## so it never starts touching a surface, which would make the cast ignore it.
const PROBE_STEP_M := 0.02
## Start of the sweep above the feet: inside the capsule, at chest height.
const ANCHOR_M := 1.7
## A cast against a triangle mesh tests everything in the motion's bounding box,
## so long sweeps are cut into pieces.
const SEGMENT_M := 1.5
const BACK_OFF_M := 0.1
## Easing back out (rate per second). Pulling in is instant.
const RELEASE_RATE := 4.0
## Colliders are built at once within NEED_M of the player (the arm reaches
## about 7 m) and one cell a frame within WANT_M.
const NEED_M := 9.0
const WANT_M := 16.0
const ROCK_CELL_M := 6.0

## Where the arm sweep started this frame (the arm pivot, unless it was blocked).
var pivot := Vector3.ZERO

var _player: CharacterBody3D
var _arm: SpringArm3D
var _camera: Camera3D
var _probe := SphereShape3D.new()
var _colliders: Node3D
## The recessed wall colliders: behind the visible wall, so of no use here.
var _wall_proxies: Array[RID] = []
## Vector2i cell -> Array of builder items still to be turned into colliders.
var _rock_cells := {}
var _wall_chunks: Array = []
var _hulls := {}
var _length := 0.0
var _last_position := Vector3.INF


## Takes over the camera of p_player. Call setup() after each new level.
func attach(p_player: CharacterBody3D) -> void:
	_player = p_player
	_arm = p_player.get_node("CameraManager/Arm")
	_camera = _arm.get_node("Camera3D")
	_arm.set_physics_process_internal(false)
	_camera.near = NEAR_M
	# After the player has moved.
	process_priority = 100


func setup(p_builder: Node3D) -> void:
	_colliders = Node3D.new()
	_colliders.name = "CameraColliders"
	p_builder.add_child(_colliders)
	_wall_proxies.assign(p_builder.get_node("Walls").get_children().map(
			func(body: CollisionObject3D) -> RID: return body.get_rid()))
	_wall_chunks = p_builder.walls.chunks.duplicate()
	_rock_cells = {}
	for item: Dictionary in p_builder.get_node("Rocks").get_meta("items"):
		var origin: Vector3 = (item["transform"] as Transform3D).origin
		var cell := Vector2i(floori(origin.x / ROCK_CELL_M), floori(origin.z / ROCK_CELL_M))
		if not _rock_cells.has(cell):
			_rock_cells[cell] = []
		(_rock_cells[cell] as Array).append(item)
	if _hulls.is_empty():
		var meshes := Rocks._load_meshes()
		for key: String in ["bulge", "ledge", "buttress", "rubble", "roof"]:
			_hulls[key] = Rocks._support_points(meshes[key + "_LOD0"])
	_last_position = Vector3.INF


func _process(p_delta: float) -> void:
	solve(p_delta)


## Places the camera. p_delta 0 applies the result with no easing.
func solve(p_delta: float) -> void:
	if not is_instance_valid(_colliders) or not _player.is_inside_tree():
		return
	var feet := _player.global_position
	# A teleport (spawn, new level) cuts instead of easing.
	var cut := p_delta <= 0.0 or feet.distance_squared_to(_last_position) > 4.0
	_last_position = feet
	_stream(feet)

	var space := _camera.get_world_3d().direct_space_state
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = _probe
	query.margin = 0.0
	query.collision_mask = _arm.collision_mask | CAMERA_LAYER
	query.exclude = _wall_proxies + [_player.get_rid()]

	var anchor := _free_point(space, query, feet + Vector3.UP * ANCHOR_M)
	pivot = _sweep(space, query, anchor, _arm.global_position, PROBE_M)

	var arm_basis := _arm.global_transform.basis.orthonormalized()
	var direction := arm_basis * Vector3.BACK
	var reach := _sweep(space, query, pivot, pivot + direction * _arm.spring_length,
			PROBE_M - PROBE_STEP_M).distance_to(pivot)
	_length = reach if cut or reach < _length else lerpf(_length, reach, 1.0 - exp(-RELEASE_RATE * p_delta))
	_camera.global_transform = Transform3D(arm_basis, pivot + direction * _length)


## How far along from p_from to p_to the probe gets. The ray goes first: it is
## cheap, shortens the cast, and cast_motion alone can miss a triangle mesh
## altogether. For the same reason the end point is checked, backing off until
## it is clear.
func _sweep(p_space: PhysicsDirectSpaceState3D, p_query: PhysicsShapeQueryParameters3D,
		p_from: Vector3, p_to: Vector3, p_radius: float) -> Vector3:
	_probe.radius = p_radius
	var end := _ray_end(p_space, p_query, p_from, p_to, p_radius)
	var pieces := maxi(1, ceili(p_from.distance_to(end) / SEGMENT_M))
	var step := (end - p_from) / pieces
	var at := p_from
	for i in pieces:
		p_query.transform = Transform3D(Basis.IDENTITY, at)
		p_query.motion = step
		var safe := p_space.cast_motion(p_query)[0]
		at += step * safe
		if safe < 1.0:
			break
	p_query.motion = Vector3.ZERO
	while at != p_from:
		p_query.transform = Transform3D(Basis.IDENTITY, at)
		if p_space.intersect_shape(p_query, 1).is_empty():
			break
		at = at.move_toward(p_from, BACK_OFF_M)
	return at


## p_to, or p_radius short of the first surface the ray to it meets.
func _ray_end(p_space: PhysicsDirectSpaceState3D, p_query: PhysicsShapeQueryParameters3D,
		p_from: Vector3, p_to: Vector3, p_radius: float) -> Vector3:
	var ray := PhysicsRayQueryParameters3D.create(p_from, p_to, p_query.collision_mask, p_query.exclude)
	ray.hit_back_faces = true
	var hit := p_space.intersect_ray(ray)
	if hit.is_empty():
		return p_to
	return p_from.move_toward(hit["position"], maxf(0.0, p_from.distance_to(hit["position"]) - p_radius))


## p_at, pushed out of anything it touches: rocks have no player collision, so
## the capsule can stand slightly inside one.
func _free_point(p_space: PhysicsDirectSpaceState3D, p_query: PhysicsShapeQueryParameters3D,
		p_at: Vector3) -> Vector3:
	_probe.radius = PROBE_M + PROBE_STEP_M
	var at := p_at
	for i in 4:
		p_query.transform = Transform3D(Basis.IDENTITY, at)
		var touching := p_space.collide_shape(p_query, 8)
		if touching.is_empty():
			break
		# Pairs of (point on the probe, point on the obstacle).
		var push := Vector3.ZERO
		for n in range(0, touching.size(), 2):
			var out := touching[n + 1] - touching[n]
			if out.length() > push.length():
				push = out
		at += push + push.normalized() * 0.01
	return at


# --- colliders --------------------------------------------------------------

func _stream(p_at: Vector3) -> void:
	var at := Vector2(p_at.x, p_at.z)
	var spare := 1
	for i in range(_wall_chunks.size() - 1, -1, -1):
		var chunk: Dictionary = _wall_chunks[i]
		if not chunk.has("bounds"):
			var vertices: PackedVector3Array = chunk["vertices"]
			var bounds := Rect2(Vector2(vertices[0].x, vertices[0].z), Vector2.ZERO)
			for v in vertices:
				bounds = bounds.expand(Vector2(v.x, v.z))
			chunk["bounds"] = bounds
		var away := _distance_to(chunk["bounds"], at)
		if away <= NEED_M or (away <= WANT_M and spare > 0):
			spare -= int(away > NEED_M)
			_add_wall(chunk)
			_wall_chunks.remove_at(i)
	for cell: Vector2i in _rock_cells.keys():
		var away := _distance_to(Rect2(Vector2(cell) * ROCK_CELL_M, Vector2.ONE * ROCK_CELL_M), at)
		if away <= NEED_M or (away <= WANT_M and spare > 0):
			spare -= int(away > NEED_M)
			_add_rocks(_rock_cells[cell])
			_rock_cells.erase(cell)


static func _distance_to(p_rect: Rect2, p_at: Vector2) -> float:
	return p_at.distance_to(p_at.clamp(p_rect.position, p_rect.end))


func _add_wall(p_chunk: Dictionary) -> void:
	var vertices: PackedVector3Array = p_chunk["vertices"]
	var faces := PackedVector3Array()
	for index: int in p_chunk["indices"]:
		faces.append(vertices[index])
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(faces)
	_add_body([shape])


## Each rock as the convex hull of its outermost points. The points are moved
## into world space: physics cannot scale a shape unevenly.
func _add_rocks(p_items: Array) -> void:
	var shapes: Array = []
	for item: Dictionary in p_items:
		var shape := ConvexPolygonShape3D.new()
		shape.points = (item["transform"] as Transform3D) * (_hulls[item["mesh"]] as PackedVector3Array)
		shapes.append(shape)
	_add_body(shapes)


func _add_body(p_shapes: Array) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = CAMERA_LAYER
	body.collision_mask = 0
	for shape: Shape3D in p_shapes:
		var collider := CollisionShape3D.new()
		collider.shape = shape
		body.add_child(collider)
	_colliders.add_child(body)
