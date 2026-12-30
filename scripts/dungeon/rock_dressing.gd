extends RefCounted
## Visual-only rock dressing of a multi-level dungeon: wall formations, wall-foot
## rubble, roof relief and a cornice over the wall-ceiling seam, as chunked
## MultiMeshes. No collision, so layout, walkable area and navmesh
## are untouched. Placement comes from its own RNG stream, so it never shifts
## the layout, waves or loot streams.
##
## The five rock shapes are built here from noise (see SHAPES), so no model
## file is needed. To use authored meshes, return them from _load_meshes() under
## the same "<shape>_LOD0" and "<shape>_LOD1" keys, local +Z pointing out of the
## wall.

const Layout := preload("res://scripts/dungeon/level_layout.gd")
const Builder := preload("res://scripts/dungeon/level_builder.gd")
const Generator := preload("res://scripts/dungeon/level_generator.gd")
const Walls := preload("res://scripts/dungeon/deformed_walls.gd")
const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")
const MATERIAL := preload("res://assets/materials/rock.tres")

const STREAM := "decor_rocks"
const RIM_STREAM := "decor_rim"
## Spacing of the rocks round a ledge opening, on the upper floor and round the
## mouth in the ceiling below.
const RIM_SPACING_M := 0.8
## How far a rim rock may reach in over the opening, and stand above the floor.
const RIM_OVERHANG_M := 0.3
const RIM_HEIGHT_M := 0.25
const CHUNK_M := 16.0
## Chunk distance at which LOD0 hands over to LOD1.
const LOD_SWITCH_M := 24.0
## How far a rock may stick out of the deformed wall surface into the air.
## The camera keeps 0.5 m from the wall and its near plane is 0.25 m; the player
## capsule radius is 0.5 m.
const PROTRUDE_LOW_M := 0.3
const PROTRUDE_HIGH_M := 0.35
## Above the floor.
const HIGH_FROM_Y := 2.6
const CORNICE_SPACING_M := 1.3
const PROTRUDE_RUBBLE_M := 0.35
## Roof rocks: maximum drop below the roof surface (roof clearance is 4.5 m).
const DROP_ROOF_M := 0.4
## Rocks are seated on their support vertices; vertices between them can hang
## this much lower across a ceiling terrace step.
const ROOF_SEAT_MARGIN_M := 0.15
## Instances needing to move further than this into the wall are dropped.
const MAX_PUSH_M := 2.4
## Keep-out radius around doorway centres (the jambs are 2 m from the centre).
const DOOR_CLEAR_FORMATION_M := 2.8
const DOOR_CLEAR_RUBBLE_M := 2.4
const SPOT_CLEAR_M := 1.2

const SUPPORT_DIRECTIONS := 64
## Shape -> [half extents, centre] of its bounds (m).
const SHAPES := {
	"bulge": [Vector3(0.86, 0.86, 0.47), Vector3.ZERO],
	"buttress": [Vector3(0.52, 1.84, 0.54), Vector3.ZERO],
	"ledge": [Vector3(1.17, 0.56, 0.47), Vector3(0.05, 0.17, -0.02)],
	"roof": [Vector3(1.06, 0.55, 1.13), Vector3(-0.16, -0.17, 0.13)],
	"rubble": [Vector3(0.78, 0.17, 0.32), Vector3(0.02, 0.07, 0.03)],
}
## Quads along a cube face edge, per LOD.
const LOD_QUADS: Array[int] = [7, 3]

static var _meshes := {}


## Returns a "Rocks" node with Formations, Rubble, Roof, Cornice and Rim children.
## Its "items" meta lists every instance: {mesh, group, transform, floor}.
static func build(p_layout: Layout, p_builder: Builder) -> Node3D:
	var meshes := _load_meshes()
	return assemble(place(p_layout, p_builder, meshes), meshes)


## Where every rock goes: the items of each group, for assemble(). Creates no
## nodes and only reads the layout and the builder's spans and walls, so it may
## run on a worker thread once the walls exist. (It fills the walls' lookup
## cache: nothing else may query the walls meanwhile.)
static func place(p_layout: Layout, p_builder: Builder, meshes: Dictionary) -> Array:
	var support := {}
	var full := {}
	for key: String in ["bulge", "ledge", "buttress", "rubble", "roof"]:
		support[key] = _support_points(meshes[key + "_LOD0"])
		full[key] = _unique_vertices(meshes[key + "_LOD0"])
	# What is left to check once the support points have passed.
	var rest := {}
	for key: String in full:
		var checked := {}
		for v: Vector3 in support[key]:
			checked[v] = true
		var left := PackedVector3Array()
		for v: Vector3 in full[key]:
			if not checked.has(v):
				left.append(v)
		rest[key] = left

	var rng := RngStreams.make(p_layout.seed_value, STREAM)
	var edges := _wall_edges(p_builder.walls)
	var doors: Array[Vector3] = []
	for corridor in p_layout.corridors:
		doors.append(corridor["door_a"])
		doors.append(corridor["door_b"])
	var spots := _gameplay_spots(p_layout)

	var formations: Array[Dictionary] = []
	_place_walls(formations, edges, doors, p_builder, support, rest, rng)
	var rubble: Array[Dictionary] = []
	_place_rubble(rubble, edges, doors, spots, p_builder, support, rest, rng)
	var roof_rocks: Array[Dictionary] = []
	_place_roof(roof_rocks, p_layout, p_builder, support, full, rng)
	var cornice: Array[Dictionary] = []
	_place_cornice(cornice, edges, p_builder, support, rest, rng)
	var rim: Array[Dictionary] = []
	_place_rim(rim, p_layout, p_builder, full)
	return [["Formations", formations, true], ["Rubble", rubble, false],
			["Roof", roof_rocks, false], ["Cornice", cornice, false], ["Rim", rim, false]]


static func assemble(p_groups: Array, meshes: Dictionary) -> Node3D:
	var root := Node3D.new()
	root.name = "Rocks"
	var items: Array = []
	for group: Array in p_groups:
		root.add_child(_chunked(group[0], group[1], meshes, group[2]))
		for item: Dictionary in group[1]:
			item["group"] = group[0]
			items.append(item)
	root.set_meta("items", items)
	return root


static func _load_meshes() -> Dictionary:
	if _meshes.is_empty():
		var seed_value := 0
		for key: String in SHAPES:
			seed_value += 1
			for lod in LOD_QUADS.size():
				_meshes["%s_LOD%d" % [key, lod]] = _rock_mesh(seed_value, LOD_QUADS[lod],
						SHAPES[key][0], SHAPES[key][1])
	return _meshes


## A lumpy, flat-shaded block: a rounded cube pushed in and out by noise, then
## fitted to the bounds p_half around p_centre.
static func _rock_mesh(p_seed: int, p_quads: int, p_half: Vector3, p_centre: Vector3) -> ArrayMesh:
	var noise := FastNoiseLite.new()
	noise.seed = p_seed
	noise.frequency = 1.0
	noise.fractal_type = FastNoiseLite.FRACTAL_NONE
	# [normal, u, v] of each cube face, u x v = normal.
	const FACES: Array = [
		[Vector3.RIGHT, Vector3.UP, Vector3.BACK], [Vector3.LEFT, Vector3.BACK, Vector3.UP],
		[Vector3.UP, Vector3.BACK, Vector3.RIGHT], [Vector3.DOWN, Vector3.RIGHT, Vector3.BACK],
		[Vector3.BACK, Vector3.RIGHT, Vector3.UP], [Vector3.FORWARD, Vector3.UP, Vector3.RIGHT]]
	var points := PackedVector3Array()
	var low := Vector3.ONE * INF
	var high := Vector3.ONE * -INF
	for face: Array in FACES:
		var grid := PackedVector3Array()
		for j in p_quads + 1:
			for i in p_quads + 1:
				var cube: Vector3 = face[0] + face[1] * (2.0 * i / p_quads - 1.0) + face[2] * (2.0 * j / p_quads - 1.0)
				var direction := cube.normalized()
				var bumps := 0.55 * noise.get_noise_3dv(direction * 1.7) + 0.25 * noise.get_noise_3dv(direction * 4.0)
				var point := direction.lerp(cube, 0.3) * (1.0 + bumps)
				grid.append(point)
				low = low.min(point)
				high = high.max(point)
		for j in p_quads:
			for i in p_quads:
				var k := j * (p_quads + 1) + i
				var up := k + p_quads + 1
				# Clockwise seen from outside.
				points.append_array([grid[k], grid[up], grid[up + 1], grid[k], grid[up + 1], grid[k + 1]])
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.set_smooth_group(-1)
	var middle := (low + high) * 0.5
	var scale := p_half / ((high - low) * 0.5)
	for point in points:
		tool.add_vertex((point - middle) * scale + p_centre)
	tool.generate_normals()
	return tool.commit()


## Extreme vertices in evenly spread directions: enough to bound a rock.
static func _support_points(p_mesh: Mesh) -> PackedVector3Array:
	var vertices: PackedVector3Array = p_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var picked := {}
	for k in SUPPORT_DIRECTIONS:
		var y := 1.0 - 2.0 * (k + 0.5) / SUPPORT_DIRECTIONS
		var yaw := k * 2.39996323
		var dir := Vector3(cos(yaw) * sqrt(1.0 - y * y), y, sin(yaw) * sqrt(1.0 - y * y))
		var best := vertices[0]
		for v in vertices:
			if v.dot(dir) > best.dot(dir):
				best = v
		picked[best] = true
	return PackedVector3Array(picked.keys())


static func _unique_vertices(p_mesh: Mesh) -> PackedVector3Array:
	var seen := {}
	for v: Vector3 in p_mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
		seen[v] = true
	return PackedVector3Array(seen.keys())


# --- surfaces ---------------------------------------------------------------

## One entry per wall column: foot point, floor height, direction into the open
## and the rise of the floor along the wall (for ramps).
static func _wall_edges(p_walls: Walls) -> Array[Dictionary]:
	var edges: Array[Dictionary] = []
	for k in p_walls.base.size():
		var a := p_walls.prev[k]
		var b := p_walls.next[k]
		var along := p_walls.base[b] - p_walls.base[a]
		# Signed along the yawed rock's local x axis.
		var side := Vector2(p_walls.normal[k].y, -p_walls.normal[k].x)
		var run := along.dot(side)
		var slope := atan((p_walls.floor_y[b] - p_walls.floor_y[a]) / run) if absf(run) > 0.1 else 0.0
		edges.append({"at": p_walls.base[k], "floor": p_walls.floor_y[k], "out": p_walls.normal[k], "slope": slope})
	return edges


## [Vector2, floor height] of everything rubble must stay clear of.
static func _gameplay_spots(p_layout: Layout) -> Array:
	var height := p_layout.level_height_m
	var spots: Array = []
	for room: int in [p_layout.entrance_id, p_layout.objective_id]:
		spots.append([p_layout.rooms[room]["center"], p_layout.rooms[room]["floor_y"]])
	for group in p_layout.groups:
		for member: Vector2 in group["members"]:
			spots.append([member, group["level"] * height])
	for list: Array in [p_layout.wave_spawns, p_layout.remains]:
		for entry: Dictionary in list:
			spots.append([entry["pos"], entry["level"] * height])
	return spots


static func _near_door(p_at: Vector2, p_floor: float, p_doors: Array[Vector3], p_radius: float) -> bool:
	var point := Vector3(p_at.x, p_floor, p_at.y)
	for door in p_doors:
		if point.distance_squared_to(door) < p_radius * p_radius:
			return true
	return false


static func _near_spot(p_at: Vector2, p_floor: float, p_spots: Array, p_radius: float) -> bool:
	for spot: Array in p_spots:
		if p_at.distance_squared_to(spot[0]) < p_radius * p_radius and absf(spot[1] - p_floor) < 3.0:
			return true
	return false


# --- placement --------------------------------------------------------------

## Moves a rock along the wall normal until it sticks out no further than
## allowed. Returns {} if it cannot be seated.
static func _seat(p_builder: Builder, p_floor: float, p_points: PackedVector3Array, p_rest: PackedVector3Array,
		p_basis: Basis, p_at: Vector3, p_out: Vector2, p_low: float, p_high: float) -> Dictionary:
	var out := Vector3(p_out.x, 0.0, p_out.y)
	var origin := p_at + out * 1.1
	var pushed := 0.0
	for pass_index in 10:
		var transform := Transform3D(p_basis, origin)
		var worst := _excess(p_builder, p_floor, p_points, transform, p_low, p_high)
		if worst.x <= 0.01:
			# The support points guide the push; an inward wall corner can still
			# catch a vertex between them, so confirm against every other vertex.
			worst = worst.max(_excess(p_builder, p_floor, p_rest, transform, p_low, p_high))
			if worst.x <= 0.01:
				# Buried rocks would cost triangles and show nothing.
				return {"transform": transform, "floor": p_floor, "protrusion": worst.y} if worst.y > 0.08 else {}
		origin -= out * (worst.x + 0.01)
		pushed += worst.x
		if pushed > MAX_PUSH_M:
			return {}
	return {}


## x: how far the worst vertex exceeds its protrusion limit (-INF if none is
## above the floor). y: the deepest protrusion.
static func _excess(p_builder: Builder, p_floor: float, p_vertices: PackedVector3Array,
		p_transform: Transform3D, p_low: float, p_high: float) -> Vector2:
	return p_builder.walls.protrusion(p_transform * p_vertices, p_floor, p_low, p_high, HIGH_FROM_Y,
			p_builder.is_inside)


static func _wall_basis(p_out: Vector2, p_pitch: float, p_roll: float, p_scale: Vector3) -> Basis:
	var yaw := atan2(p_out.x, p_out.y)
	return Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, p_pitch) * Basis(Vector3.BACK, p_roll) * Basis.from_scale(p_scale)


static func _place_walls(r_items: Array[Dictionary], p_edges: Array[Dictionary], p_doors: Array[Vector3],
		p_builder: Builder, p_support: Dictionary, p_rest: Dictionary, p_rng: RandomNumberGenerator) -> void:
	# Two passes: the main relief low on the wall, then a sparser upper band.
	for band in 2:
		var order := range(p_edges.size())
		RngStreams.shuffle(order, p_rng)
		var taken := {}
		var spacing := 1.6 if band == 0 else 2.4
		for index: int in order:
			var at: Vector2 = p_edges[index]["at"]
			var out: Vector2 = p_edges[index]["out"]
			var floor_y: float = p_edges[index]["floor"]
			if _is_taken(taken, at, floor_y, spacing) or _near_door(at, floor_y, p_doors, DOOR_CLEAR_FORMATION_M):
				continue
			var roll := p_rng.randf()
			var kind := "bulge"
			var size := p_rng.randf_range(0.85, 1.4)
			# Shallow in depth: the part that shows is then a broad mass, not a cap.
			var scale := Vector3(size, p_rng.randf_range(0.8, 1.25) * size, p_rng.randf_range(0.6, 0.85) * size)
			var y: float
			var tilt := p_rng.randf_range(-0.4, 0.4)
			if band == 0 and roll < 0.42:
				kind = "buttress"
				scale.y = p_rng.randf_range(0.85, 1.15)
				y = 1.75 * scale.y
				tilt *= 0.3
			elif roll > (0.85 if band == 0 else 0.7):
				kind = "ledge"
				# Thickened so it reads as a stratum rather than a shelf.
				scale.y *= 1.6
				y = p_rng.randf_range(1.0, 2.4) if band == 0 else p_rng.randf_range(2.8, 3.8)
				tilt = tilt * 0.35 + p_edges[index]["slope"]
			else:
				y = p_rng.randf_range(0.5, 2.0) if band == 0 else p_rng.randf_range(2.7, 3.8)
			var jitter := out.orthogonal() * p_rng.randf_range(-0.35, 0.35)
			var basis := _wall_basis(out, p_rng.randf_range(-0.18, -0.04), tilt, scale)
			var seated := _seat(p_builder, floor_y, p_support[kind], p_rest[kind], basis,
					Vector3(at.x + jitter.x, floor_y + y, at.y + jitter.y), out, PROTRUDE_LOW_M, PROTRUDE_HIGH_M)
			if seated.is_empty():
				continue
			_take(taken, at, floor_y)
			seated["mesh"] = kind
			r_items.append(seated)


## Spatial hash of used wall points, so spacing checks stay cheap on large maps.
static func _take(r_taken: Dictionary, p_at: Vector2, p_floor: float) -> void:
	var key := Vector2i((p_at / 3.0).floor())
	if not r_taken.has(key):
		r_taken[key] = []
	(r_taken[key] as Array).append([p_at, p_floor])


static func _is_taken(p_taken: Dictionary, p_at: Vector2, p_floor: float, p_radius: float) -> bool:
	var key := Vector2i((p_at / 3.0).floor())
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if _near_spot(p_at, p_floor, p_taken.get(key + Vector2i(dx, dy), []), p_radius):
				return true
	return false


static func _place_rubble(r_items: Array[Dictionary], p_edges: Array[Dictionary], p_doors: Array[Vector3],
		p_spots: Array, p_builder: Builder, p_support: Dictionary, p_rest: Dictionary,
		p_rng: RandomNumberGenerator) -> void:
	var order := range(p_edges.size())
	RngStreams.shuffle(order, p_rng)
	var taken := {}
	for index: int in order:
		var at: Vector2 = p_edges[index]["at"]
		var out: Vector2 = p_edges[index]["out"]
		var floor_y: float = p_edges[index]["floor"]
		if _is_taken(taken, at, floor_y, 1.5) or _near_door(at, floor_y, p_doors, DOOR_CLEAR_RUBBLE_M) \
				or _near_spot(at, floor_y, p_spots, SPOT_CLEAR_M):
			continue
		_take(taken, at, floor_y)
		# Gaps keep the wall foot from reading as a continuous kerb.
		if p_rng.randf() < 0.25:
			continue
		var size := p_rng.randf_range(0.65, 1.15)
		var basis := _wall_basis(out, 0.0, p_edges[index]["slope"] + p_rng.randf_range(-0.05, 0.05),
				Vector3(size, size * p_rng.randf_range(0.7, 1.1), size))
		if p_rng.randf() < 0.5:
			basis = basis * Basis(Vector3.UP, PI)
		var seated := _seat(p_builder, floor_y, p_support["rubble"], p_rest["rubble"], basis,
				Vector3(at.x, floor_y + 0.03, at.y), out, PROTRUDE_RUBBLE_M, PROTRUDE_RUBBLE_M)
		if seated.is_empty():
			continue
		seated["mesh"] = "rubble"
		r_items.append(seated)


static func _place_roof(r_items: Array[Dictionary], p_layout: Layout, p_builder: Builder,
		p_support: Dictionary, p_full: Dictionary, p_rng: RandomNumberGenerator) -> void:
	for sample: Array in p_builder.floor_samples(3.5):
		var floor_y: float = sample[1]
		var at: Vector2 = sample[0] + Vector2(p_rng.randf_range(-1.2, 1.2), p_rng.randf_range(-1.2, 1.2))
		var size := p_rng.randf_range(0.6, 1.5)
		var basis := Basis(Vector3.UP, p_rng.randf() * TAU) * Basis.from_scale(Vector3(size, size * p_rng.randf_range(0.7, 1.3), size))
		if p_rng.randf() < 0.2:
			continue
		var centre := p_builder.ceiling_near(at, floor_y)
		if is_nan(centre) or _over_ledge(p_layout, at, floor_y):
			continue
		var origin := Vector3(at.x, centre, at.y)
		var excess := -INF
		for local: Vector3 in p_support["roof"]:
			var point := origin + basis * local
			var roof_y := p_builder.ceiling_near(Vector2(point.x, point.z), floor_y)
			if not is_nan(roof_y):
				excess = maxf(excess, roof_y - point.y - (DROP_ROOF_M - ROOF_SEAT_MARGIN_M))
		if excess == -INF:
			continue
		origin.y += excess
		# A vertex between the support points can hang lower still across a
		# ceiling step: lift by whatever is left over the limit.
		var left := 0.0
		for local: Vector3 in p_full["roof"]:
			var point := origin + basis * local
			var roof_y := p_builder.ceiling_near(Vector2(point.x, point.z), floor_y)
			if not is_nan(roof_y):
				left = maxf(left, roof_y - point.y - DROP_ROOF_M)
		origin.y += left
		r_items.append({"mesh": "roof", "transform": Transform3D(basis, origin), "floor": floor_y, "protrusion": DROP_ROOF_M})


## A ceiling opening under a ledge: nothing may hang across it.
static func _over_ledge(p_layout: Layout, p_at: Vector2, p_floor: float) -> bool:
	for ledge in p_layout.ledges:
		if absf(p_layout.rooms[ledge["lower"]]["floor_y"] - p_floor) < 2.0:
			var hole: PackedVector2Array = ledge["hole"]
			if p_at.distance_to(hole[0]) < 6.0:
				return true
	return false


## A broken course of rocks along the line where wall meets ceiling, which hides
## the jagged seam between the two meshes.
static func _place_cornice(r_items: Array[Dictionary], p_edges: Array[Dictionary], p_builder: Builder,
		p_support: Dictionary, p_rest: Dictionary, p_rng: RandomNumberGenerator) -> void:
	var taken := {}
	# Wall order, not shuffled: the course should be evenly spaced.
	for edge in p_edges:
		var at: Vector2 = edge["at"]
		var out: Vector2 = edge["out"]
		var floor_y: float = edge["floor"]
		if _is_taken(taken, at, floor_y, CORNICE_SPACING_M):
			continue
		_take(taken, at, floor_y)
		var seam := p_builder.ceiling_near(at + out * 0.3, floor_y)
		if is_nan(seam):
			seam = floor_y + 4.8
		var kind := "bulge" if p_rng.randf() < 0.6 else "ledge"
		var size := p_rng.randf_range(0.8, 1.15)
		var scale := Vector3(size, size * (0.8 if kind == "bulge" else 1.3), size * 0.7)
		var basis := _wall_basis(out, p_rng.randf_range(0.1, 0.35), edge["slope"] + p_rng.randf_range(-0.25, 0.25), scale)
		var seated := _seat(p_builder, floor_y, p_support[kind], p_rest[kind], basis,
				Vector3(at.x, seam + p_rng.randf_range(-0.15, 0.15), at.y), out, PROTRUDE_HIGH_M, PROTRUDE_HIGH_M)
		if seated.is_empty():
			continue
		seated["mesh"] = kind
		r_items.append(seated)


## Rocks round each ledge opening: a low broken lip on the upper floor and a
## collar round the mouth in the ceiling below, so the edge reads from both.
## Own RNG stream: the other rocks do not move.
static func _place_rim(r_items: Array[Dictionary], p_layout: Layout, p_builder: Builder, p_full: Dictionary) -> void:
	var rng := RngStreams.make(p_layout.seed_value, RIM_STREAM)
	for index in p_layout.ledges.size():
		var ledge := p_layout.ledges[index]
		var upper: float = p_layout.rooms[ledge["upper"]]["floor_y"]
		var lower: float = p_layout.rooms[ledge["lower"]]["floor_y"]
		var outline := p_builder.openings[index]
		var length := 0.0
		for i in outline.size():
			length += outline[i].distance_to(outline[(i + 1) % outline.size()])
		var count := maxi(6, roundi(length / RIM_SPACING_M))
		for top: bool in [true, false]:
			var walked := 0.0
			var segment := 0
			for n in count:
				var target := length * (n + rng.randf_range(0.2, 0.8)) / count
				while segment < outline.size() - 1 \
						and walked + outline[segment].distance_to(outline[(segment + 1) % outline.size()]) < target:
					walked += outline[segment].distance_to(outline[(segment + 1) % outline.size()])
					segment += 1
				var a := outline[segment]
				var b := outline[(segment + 1) % outline.size()]
				var at := a.lerp(b, clampf((target - walked) / maxf(a.distance_to(b), 1e-4), 0.0, 1.0))
				# The outline runs counter-clockwise in XZ: its right is outward.
				var along := (outline[(segment + 2) % outline.size()] - outline[posmod(segment - 1, outline.size())]).normalized()
				var out := Vector2(along.y, -along.x)
				var kind := "rubble" if top else "bulge"
				var scale: Vector3
				if top:
					scale = Vector3(rng.randf_range(0.55, 0.85), rng.randf_range(0.7, 1.0), rng.randf_range(0.7, 1.0))
				else:
					scale = Vector3(rng.randf_range(0.35, 0.55), rng.randf_range(0.3, 0.45), rng.randf_range(0.45, 0.7))
				var basis := _wall_basis(out, rng.randf_range(-0.2, 0.2), rng.randf_range(-0.2, 0.2), scale)
				var floor_y := upper if top else lower
				var height := p_builder.ground_at(at, upper) if top else p_builder.ceiling_at(at, lower)
				var origin := Vector3(at.x + out.x * 0.2, height, at.y + out.y * 0.2)
				# Seat on every vertex: back off the opening, then limit how far
				# it stands above the floor, or hangs below the ceiling.
				var inward := -INF
				for local: Vector3 in p_full[kind]:
					var point := origin + basis * local
					inward = maxf(inward, -(Vector2(point.x, point.z) - at).dot(out))
				var shift := maxf(0.0, inward - RIM_OVERHANG_M)
				origin += Vector3(out.x, 0.0, out.y) * shift
				# Round a corner of the outline "out" is not away from the hole
				# for every vertex: measure against the hole itself.
				var reach := INF
				for attempt in 4:
					reach = -INF
					for local: Vector3 in p_full[kind]:
						var point := origin + basis * local
						reach = maxf(reach, Generator.inside_by(Vector2(point.x, point.z), ledge["hole"]))
					if reach <= RIM_OVERHANG_M:
						break
					origin += Vector3(out.x, 0.0, out.y) * (reach - RIM_OVERHANG_M + 0.02)
				if reach > RIM_OVERHANG_M:
					continue
				var high := -INF
				var low := INF
				for local: Vector3 in p_full[kind]:
					var point := origin + basis * local
					if top:
						high = maxf(high, point.y - p_builder.ground_at(Vector2(point.x, point.z), upper))
					else:
						low = minf(low, point.y - p_builder.ceiling_at(Vector2(point.x, point.z), lower))
				origin.y += RIM_HEIGHT_M - 0.04 - high if top else -(DROP_ROOF_M - 0.05) - low
				r_items.append({"mesh": kind, "transform": Transform3D(basis, origin), "floor": floor_y,
						"protrusion": RIM_OVERHANG_M, "ledge": index, "top": top})


# --- nodes ------------------------------------------------------------------

## One MultiMesh per (chunk, mesh, LOD). Instance transforms are relative to the
## chunk centre so visibility ranges measure from the chunk, not the world origin.
static func _chunked(p_name: String, p_items: Array[Dictionary], p_meshes: Dictionary, p_shadows: bool) -> Node3D:
	var holder := Node3D.new()
	holder.name = p_name
	var chunks := {}
	var deepest := 0.0
	for item in p_items:
		var origin: Vector3 = (item["transform"] as Transform3D).origin
		var key := [floori(origin.x / CHUNK_M), floori(origin.z / CHUNK_M), item["mesh"],
				floori((item["floor"] + 4.0) / 8.0)]
		if not chunks.has(key):
			chunks[key] = []
		(chunks[key] as Array).append(item)
		deepest = maxf(deepest, item["protrusion"])
	for key: Array in chunks:
		var members: Array = chunks[key]
		var centre := Vector3((key[0] + 0.5) * CHUNK_M, key[3] * 8.0, (key[1] + 0.5) * CHUNK_M)
		for lod in 2:
			var multimesh := MultiMesh.new()
			multimesh.transform_format = MultiMesh.TRANSFORM_3D
			multimesh.use_custom_data = true
			multimesh.mesh = p_meshes["%s_LOD%d" % [key[2], lod]]
			multimesh.instance_count = members.size()
			for n in members.size():
				var local: Transform3D = members[n]["transform"]
				local.origin -= centre
				multimesh.set_instance_transform(n, local)
				multimesh.set_instance_custom_data(n, Color(members[n]["floor"], 1.0, 0.0))
			var instance := MultiMeshInstance3D.new()
			instance.name = "%s_%d_%d_%d_LOD%d" % [key[2], key[0], key[1], key[3], lod]
			instance.position = centre
			instance.multimesh = multimesh
			instance.material_override = MATERIAL
			if lod == 0:
				instance.visibility_range_end = LOD_SWITCH_M
				instance.cast_shadow = (GeometryInstance3D.SHADOW_CASTING_SETTING_ON if p_shadows
						else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
			else:
				instance.visibility_range_begin = LOD_SWITCH_M
				instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			holder.add_child(instance)
	holder.set_meta("instances", p_items.size())
	holder.set_meta("max_protrusion_m", deepest)
	return holder
