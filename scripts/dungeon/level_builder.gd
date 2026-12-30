extends Node3D
## Meshes a multi-level layout (level_layout.gd): floor, walls, ceiling, ledge
## shafts, collision and navmesh. Add it to the tree, then call build().
##
## The floor plan is sampled on a SPACING_M grid. Every vertex holds one span
## per space passing through it (height + signed distance inside the floor
## outline), so stacked floors stay separate while connected rooms, corridors
## and ramps merge. Floor and ceiling are meshed from the spans; the walls come
## from the zero contour, handed to deformed_walls.from_outline with a height per
## point. Everything between two spaces is rock (never meshed).
##
## The single-height roof builder (vault_roof.gd) is not reused: it holds one
## height per XZ vertex and would hang its rim across ramp mouths.

const Layout := preload("res://scripts/dungeon/level_layout.gd")
const Generator := preload("res://scripts/dungeon/level_generator.gd")
const Walls := preload("res://scripts/dungeon/deformed_walls.gd")
const Graph := preload("res://scripts/dungeon/dungeon_graph.gd")
const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")
const HeightRelief := preload("res://scripts/dungeon/height_relief.gd")

const SPACING_M := 0.5
## Shared "no spans here", so a miss allocates nothing. Never written to.
const NO_SPANS: Array = []
## Contributions closer in height than this belong to one space.
const SAME_SPACE_M := 2.0
## Largest height step between neighbouring vertices of one floor.
const STEP_M := 1.0
## Signed distance kept around the floor outline.
const REACH_M := 1.5
## Floor and ceiling run this far behind the walls.
const FLOOR_SKIRT_M := 0.8
const CEILING_SKIRT_M := 1.1
## Ceiling: at least CLEARANCE_M, vaulted higher away from walls. The maximum
## (CLEARANCE + VAULT + NOISE = 6.4 m) leaves 1.6 m of rock under the next floor.
const CLEARANCE_M := 4.6
const VAULT_M := 1.4
const VAULT_REACH_M := 4.0
const NOISE_M := 0.4
const WALL_TOP_M := 5.6
const CHUNK_M := 16.0
const FLOOR_WET_OFFSET_M := 0.65
const DRY_OFFSET_M := 100.0
## Ledge openings: the layout's hole is widened into a ragged outline, only ever
## outward, by at most this much. The hole itself stays fully open.
const LEDGE_RAGGED_M := 0.45
const LEDGE_POINTS_PER_EDGE := 4
const LEDGE_STREAM := "decor_ledges"
## The shaft is broken into courses, each point pushed into the rock (never into
## the opening) by up to this much.
const SHAFT_ROUGH_M := 0.3
## The shaft stays vertical this far above the ceiling and below the floor: just
## outside the rim both can lie higher or lower than at the edge.
const SHAFT_FOOT_M := 0.7
const SHAFT_HEAD_M := 0.4
## One rock surface for floor, walls, ceiling and shafts.
const ROCK_MATERIAL := preload("res://assets/materials/rock.tres")
## Floor relief: ridged and domain-warped, at most RELIEF_M up or down. Zero within
## RELIEF_FLAT_M of a room outline (walls, doorways and corridors stay on the flat
## floor) and full RELIEF_FULL_M inside. Neighbouring 0.5 m vertices differ by well
## under the 0.25 m navmesh climb and the slope stays under 30 degrees.
const RELIEF_M := 0.2
const RELIEF_FLAT_M := 1.0
const RELIEF_FULL_M := 3.0
const RELIEF_FREQUENCY := 0.1
const RELIEF_WARP_M := 2.5
## Ceiling terraces: the vault and bumps step up in tiers of this height, so the
## roof reads as stepped massing. Never below CLEARANCE_M.
const CEILING_TIER_M := 0.35
const CEILING_FREQUENCY := 0.12
const CEILING_WARP_M := 2.0
var walls: Walls
var nav_region: NavigationRegion3D
## Milliseconds per build stage.
var timings := {}
## Called with the stage name as each stage of build() ends.
var on_stage := Callable()
## Outline of each ledge opening as built, in the order of the layout's ledges.
var openings: Array[PackedVector2Array] = []
## Contour chains that failed to close (must be 0).
var open_loops := 0
## All triangles per surface kind, three vertices each.
var faces := {"floor": PackedVector3Array(), "ceiling": PackedVector3Array(), "shaft": PackedVector3Array()}

## Vector2i vertex -> Array of [signed distance, floor height, distance inside a room].
var _spans := {}
var _ceiling_relief: HeightRelief
var _floor_relief: HeightRelief
var _layout: Layout


## p_walls_ready is called once spans, openings and walls are done, before the
## colliders and navmesh.
func build(p_layout: Layout, p_walls_ready := Callable()) -> void:
	_layout = p_layout
	_ceiling_relief = HeightRelief.new(p_layout.seed_value, "decor_ceiling", CEILING_FREQUENCY, CEILING_WARP_M)
	_floor_relief = HeightRelief.new(p_layout.seed_value, "decor_floor", RELIEF_FREQUENCY, RELIEF_WARP_M)
	var t := Time.get_ticks_usec()
	for room in p_layout.rooms:
		_rasterise_room(room)
	for corridor in p_layout.corridors:
		_rasterise_corridor(corridor)
	_fill_heights()
	_shape_openings()
	t = _time("spans", t)
	_mesh_walls()
	t = _time("walls", t)
	# Walls before floor and ceiling (neither needs the other), so whoever waits
	# for the walls can start sooner.
	if p_walls_ready.is_valid():
		p_walls_ready.call()
	_mesh_surfaces()
	_mesh_shafts()
	t = _time("floor_ceiling", t)
	_add_bodies()
	t = _time("bodies", t)
	_bake_navigation()
	t = _time("navmesh", t)


func _time(p_stage: String, p_since: int) -> int:
	var now := Time.get_ticks_usec()
	timings[p_stage] = (now - p_since) / 1000.0
	if on_stage.is_valid():
		on_stage.call(p_stage)
		# The hook's time belongs to no stage.
		now = Time.get_ticks_usec()
	return now


# --- spans ------------------------------------------------------------------

func _add(p_vertex: Vector2i, p_distance: float, p_height: float, p_room := -1.0) -> void:
	if not _spans.has(p_vertex):
		_spans[p_vertex] = [[p_distance, p_height, p_room]]
		return
	for span: Array in _spans[p_vertex]:
		if absf(span[1] - p_height) < SAME_SPACE_M:
			span[2] = maxf(span[2], p_room)
			if p_distance > span[0]:
				span[0] = p_distance
				span[1] = p_height
			return
	(_spans[p_vertex] as Array).append([p_distance, p_height, p_room])


func _rasterise_room(p_room: Dictionary) -> void:
	var rect := (p_room["rect"] as Rect2).grow(REACH_M)
	var from := Vector2i((rect.position / SPACING_M).floor())
	var to := Vector2i((rect.end / SPACING_M).ceil())
	var outline: PackedVector2Array = p_room["outline"]
	for j in range(from.y, to.y + 1):
		for i in range(from.x, to.x + 1):
			var d := Generator.inside_by(Vector2(i, j) * SPACING_M, outline)
			if d > -REACH_M:
				_add(Vector2i(i, j), d, p_room["floor_y"], d)


func _rasterise_corridor(p_corridor: Dictionary) -> void:
	var path: PackedVector3Array = p_corridor["path"]
	var half: float = p_corridor["width"] * 0.5
	for n in path.size() - 1:
		var a := Vector2(path[n].x, path[n].z)
		var b := Vector2(path[n + 1].x, path[n + 1].z)
		var rect := Rect2(a, Vector2.ZERO).expand(b).grow(half + REACH_M)
		var from := Vector2i((rect.position / SPACING_M).floor())
		var to := Vector2i((rect.end / SPACING_M).ceil())
		var along := b - a
		for j in range(from.y, to.y + 1):
			for i in range(from.x, to.x + 1):
				var at := Vector2(i, j) * SPACING_M
				var t := clampf((at - a).dot(along) / maxf(along.length_squared(), 1e-8), 0.0, 1.0)
				var d := half - at.distance_to(a + along * t)
				if d > -REACH_M:
					_add(Vector2i(i, j), d, lerpf(path[n].y, path[n + 1].y, t))


## The span at a vertex belonging to the floor near p_height; [] if none.
func _span(p_vertex: Vector2i, p_height: float) -> Array:
	for span: Array in _spans.get(p_vertex, NO_SPANS):
		if absf(span[1] - p_height) < STEP_M:
			return span
	return []


## Floor height at a vertex on one span (filled by _fill_heights).
func _ground(_p_vertex: Vector2i, p_span: Array) -> float:
	return p_span[3]


## Ceiling at a vertex on one span (filled by _fill_heights).
func _ceiling_height(_p_vertex: Vector2i, p_span: Array) -> float:
	return p_span[4]


## Ground and ceiling for every span, once the spans are complete. Span gets
## [3] = ground: the level's flat floor plus relief, which fades in only well
## inside a room (span[2] is the distance inside a room); and [4] = ceiling: at
## least CLEARANCE_M above the ground, vaulted toward the middle of a room, ridged
## bumps, then stepped up in CEILING_TIER_M terraces. Rock placement queries these
## thousands of times, so they are read from here rather than recomputed.
func _fill_heights() -> void:
	for vertex: Vector2i in _spans:
		var at := Vector2(vertex) * SPACING_M
		var bumps := NOISE_M * clampf(_ceiling_relief.value(at) * 0.5 + 0.5, 0.0, 1.0)
		for span: Array in _spans[vertex]:
			var ground: float = span[1]
			var fade := smoothstep(RELIEF_FLAT_M, RELIEF_FULL_M, span[2])
			if fade > 0.0:
				ground += RELIEF_M * fade * _floor_relief.value(at)
			var rise := VAULT_M * smoothstep(0.0, VAULT_REACH_M, span[0]) + bumps
			span.resize(3)
			span.append(ground)
			span.append(ground + CLEARANCE_M + CEILING_TIER_M * floorf(rise / CEILING_TIER_M))


# --- ledge openings ---------------------------------------------------------

## Every new point lies radially outward of a point on a hole edge, and the
## hole's corners are kept as anchors, so the ragged outline contains the hole.
func _shape_openings() -> void:
	openings.clear()
	var rng := RngStreams.make(_layout.seed_value, LEDGE_STREAM)
	for ledge in _layout.ledges:
		var hole: PackedVector2Array = ledge["hole"]
		var centre := _mean(hole)
		var phase := rng.randf() * TAU
		var outline := PackedVector2Array()
		for i in hole.size():
			for n in LEDGE_POINTS_PER_EDGE:
				var on_edge := hole[i].lerp(hole[(i + 1) % hole.size()], n / float(LEDGE_POINTS_PER_EDGE))
				var out := centre.direction_to(on_edge)
				# Two or three broad bites, with teeth on top of them.
				var lobe := maxf(0.0, sin(out.angle() * 3.0 + phase))
				var reach := 0.6 * lobe + (rng.randf_range(0.35, 0.7) if n % 2 == 1 else rng.randf_range(0.0, 0.2))
				outline.append(on_edge + out * LEDGE_RAGGED_M * clampf(reach, 0.0, 1.0))
		openings.append(outline)


static func _mean(p_points: PackedVector2Array) -> Vector2:
	var total := Vector2.ZERO
	for point in p_points:
		total += point
	return total / p_points.size()


# --- floor and ceiling ------------------------------------------------------

func _mesh_surfaces() -> void:
	var floor_holes: Array = []
	var ceiling_holes: Array = []
	for i in _layout.ledges.size():
		var ledge := _layout.ledges[i]
		var box := Rect2(openings[i][0], Vector2.ZERO)
		for point in openings[i]:
			box = box.expand(point)
		floor_holes.append([openings[i], _layout.rooms[ledge["upper"]]["floor_y"], box.grow(1.0)])
		ceiling_holes.append([openings[i], _layout.rooms[ledge["lower"]]["floor_y"], box.grow(1.0)])
	const CORNERS: Array[Vector2i] = [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]
	var floor_out := PackedVector3Array()
	var ceiling_out := PackedVector3Array()
	for vertex: Vector2i in _spans:
		for span: Array in _spans[vertex]:
			var height: float = span[1]
			var s1 := _span(vertex + CORNERS[1], height)
			var s2 := _span(vertex + CORNERS[2], height)
			var s3 := _span(vertex + CORNERS[3], height)
			var least := -INF
			if not (s1.is_empty() or s2.is_empty() or s3.is_empty()):
				least = minf(minf(minf(span[0], s1[0]), s2[0]), s3[0])
			if least <= -CEILING_SKIRT_M:
				continue
			var at := Vector2(vertex) * SPACING_M
			var far := Vector2(vertex + CORNERS[3]) * SPACING_M
			# Front faces are clockwise: up for the floor, down for the ceiling.
			if least > -FLOOR_SKIRT_M:
				var g0 := Vector3(at.x, span[3], at.y)
				var g1 := Vector3(far.x, s1[3], at.y)
				var g2 := Vector3(at.x, s2[3], far.y)
				var g3 := Vector3(far.x, s3[3], far.y)
				_add_triangle(floor_out, g0, g1, g2, floor_holes, height)
				_add_triangle(floor_out, g1, g3, g2, floor_holes, height)
			var c0 := Vector3(at.x, span[4], at.y)
			var c1 := Vector3(far.x, s1[4], at.y)
			var c2 := Vector3(at.x, s2[4], far.y)
			var c3 := Vector3(far.x, s3[4], far.y)
			_add_triangle(ceiling_out, c0, c2, c1, ceiling_holes, height)
			_add_triangle(ceiling_out, c1, c2, c3, ceiling_holes, height)
	faces["floor"] = floor_out
	faces["ceiling"] = ceiling_out


## Appends a triangle to r_out (changed in place), cut by any ledge hole
## belonging to this floor.
func _add_triangle(r_out: PackedVector3Array, p_a: Vector3, p_b: Vector3, p_c: Vector3, p_holes: Array,
		p_floor: float) -> void:
	for hole: Array in p_holes:
		# The box first: most triangles are nowhere near an opening.
		if absf(hole[1] - p_floor) >= STEP_M or not (hole[2] as Rect2).has_point(Vector2(p_a.x, p_a.z)):
			continue
		var polygon: PackedVector2Array = hole[0]
		var flat := PackedVector2Array([Vector2(p_a.x, p_a.z), Vector2(p_b.x, p_b.z), Vector2(p_c.x, p_c.z)])
		var near := false
		for point in flat:
			near = near or Generator.inside_by(point, polygon) > -1.0
		if not near:
			continue
		var plane := Plane(p_a, p_b, p_c)
		var sign_in := signf((flat[1] - flat[0]).cross(flat[2] - flat[0]))
		for piece: PackedVector2Array in Geometry2D.clip_polygons(flat, polygon):
			# triangulate_polygon gives up on a sliver, which would leave a
			# pinhole into the rock: three points are already a triangle.
			var indices := PackedInt32Array([0, 1, 2]) if piece.size() == 3 else Geometry2D.triangulate_polygon(piece)
			for t in range(0, indices.size(), 3):
				var a := piece[indices[t]]
				var b := piece[indices[t + 1]]
				var c := piece[indices[t + 2]]
				if signf((b - a).cross(c - a)) != sign_in:
					var swap := b
					b = c
					c = swap
				for point: Vector2 in [a, b, c]:
					r_out.append(Vector3(point.x, (plane.d - plane.normal.x * point.x - plane.normal.z * point.y) / plane.normal.y, point.y))
		return
	r_out.append(p_a)
	r_out.append(p_b)
	r_out.append(p_c)


## Ceiling height of one floor at any point (same triangles as the mesh).
func ceiling_at(p_at: Vector2, p_floor: float) -> float:
	var u := p_at / SPACING_M
	var cell := Vector2i(u.floor())
	var f := u - Vector2(cell)
	var corners: Array[Vector2i] = [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1)]
	var weights: Array[float] = [1.0 - f.x - f.y, f.x, f.y]
	if f.x + f.y > 1.0:
		corners = [Vector2i(1, 1), Vector2i(0, 1), Vector2i(1, 0)]
		weights = [f.x + f.y - 1.0, 1.0 - f.x, 1.0 - f.y]
	var height := 0.0
	for n in 3:
		var span := _span(cell + corners[n], p_floor)
		height += weights[n] * (_ceiling_height(cell + corners[n], span) if not span.is_empty() else p_floor + CLEARANCE_M)
	return height


## Walking surface height at p_at on the space at about p_floor: the same
## triangles as the floor mesh, so it matches what the player stands on.
func ground_at(p_at: Vector2, p_floor: float) -> float:
	var u := p_at / SPACING_M
	var cell := Vector2i(u.floor())
	var f := u - Vector2(cell)
	var corners: Array[Vector2i] = [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1)]
	var weights: Array[float] = [1.0 - f.x - f.y, f.x, f.y]
	if f.x + f.y > 1.0:
		corners = [Vector2i(1, 1), Vector2i(0, 1), Vector2i(1, 0)]
		weights = [f.x + f.y - 1.0, 1.0 - f.x, 1.0 - f.y]
	var height := 0.0
	for n in 3:
		var span := _span(cell + corners[n], p_floor)
		height += weights[n] * (_ground(cell + corners[n], span) if not span.is_empty() else p_floor)
	return height


## Rock walls of each ledge opening, from the lower ceiling up to the upper floor.
## The top edge follows the floor's relief round the rim: a flat top leaves a slot
## to see through wherever the floor stands above it.
func _mesh_shafts() -> void:
	var out: PackedVector3Array = faces["shaft"]
	for index in _layout.ledges.size():
		var ledge := _layout.ledges[index]
		var hole := openings[index]
		var top: float = _layout.rooms[ledge["upper"]]["floor_y"]
		var below: float = _layout.rooms[ledge["lower"]]["floor_y"]
		for i in hole.size():
			var a := hole[i]
			var b := hole[(i + 1) % hole.size()]
			var cuts := _grid_cuts(a, b)
			for n in cuts.size() - 1:
				var p := a.lerp(b, cuts[n])
				var q := a.lerp(b, cuts[n + 1])
				var p_low := Vector3(p.x, ceiling_at(p, below) - 0.03, p.y)
				var q_low := Vector3(q.x, ceiling_at(q, below) - 0.03, q.y)
				var p_high := Vector3(p.x, ground_at(p, top), p.y)
				var q_high := Vector3(q.x, ground_at(q, top), q.y)
				# The centre the outline was shaped round, so it is star-shaped
				# about it.
				var centre := _mean(ledge["hole"])
				var near := _shaft_line(p_low, p_high, centre)
				var far := _shaft_line(q_low, q_high, centre)
				for row in near.size() - 1:
					out.append_array([near[row], near[row + 1], far[row + 1], near[row], far[row + 1], far[row]])
				# The shaft hangs 3 cm below the ceiling to close the seam; face
				# that lip outward too.
				var p_lip := p_low + Vector3.UP * 0.03
				var q_lip := q_low + Vector3.UP * 0.03
				out.append_array([p_low, q_lip, p_lip, p_low, q_low, q_lip])
	faces["shaft"] = out


## One vertical line of the shaft wall, bottom to top, broken in the middle. It
## depends only on its ends, so neighbouring segments meet without a gap.
func _shaft_line(p_low: Vector3, p_high: Vector3, p_centre: Vector2) -> PackedVector3Array:
	var out := p_centre.direction_to(Vector2(p_low.x, p_low.z))
	var foot := minf(p_low.y + SHAFT_FOOT_M, p_high.y)
	var head := maxf(p_high.y - SHAFT_HEAD_M, foot)
	# Straight up to the foot and from the head: the lip above the ceiling and
	# the edge under the floor stay exactly on the outline.
	var line := PackedVector3Array([p_low, Vector3(p_low.x, foot, p_low.z)])
	for n in 3:
		# Smooth in the angle round the opening, so points keep their order and
		# no segment folds over to show its back.
		var rough := SHAFT_ROUGH_M * absf(sin(out.angle() * 4.0 + n * 2.6 + _layout.seed_value % 97))
		if head - foot < 0.3:
			rough = 0.0
		line.append(Vector3(p_low.x + out.x * rough, lerpf(foot, head, (n + 1) * 0.25), p_low.z + out.y * rough))
	line.append(Vector3(p_low.x, head, p_low.z))
	line.append(p_high)
	return line


## Fractions of the edge a-b where it crosses a side or diagonal of the floor
## grid, with 0 and 1, in order. Between two of them the floor and the ceiling are
## each one flat triangle, so a straight shaft segment meets both exactly.
static func _grid_cuts(p_a: Vector2, p_b: Vector2) -> Array[float]:
	var crossings: Array[float] = []
	for ends: Vector2 in [Vector2(p_a.x, p_b.x), Vector2(p_a.y, p_b.y), Vector2(p_a.x + p_a.y, p_b.x + p_b.y)]:
		var from := ends.x / SPACING_M
		var to := ends.y / SPACING_M
		for line in range(floori(minf(from, to)) + 1, ceili(maxf(from, to))):
			crossings.append((line - from) / (to - from))
	crossings.sort()
	var cuts: Array[float] = [0.0]
	for t in crossings:
		# Through a grid vertex several lines cross at once: keep one.
		if t - cuts[-1] > 0.001 and t < 0.999:
			cuts.append(t)
	cuts.append(1.0)
	return cuts


# --- queries for rock placement ---------------------------------------------

## True if the floor plan of the space at about p_floor covers the point.
func is_inside(p_at: Vector2, p_floor: float) -> bool:
	var span := _span_near(Vector2i((p_at / SPACING_M).round()), p_floor)
	return not span.is_empty() and span[0] > 0.0


func _span_near(p_vertex: Vector2i, p_floor: float) -> Array:
	for span: Array in _spans.get(p_vertex, NO_SPANS):
		if absf(span[1] - p_floor) < SAME_SPACE_M:
			return span
	return []


## Signed horizontal distance from the wall surface of the space at about
## p_floor: positive on the open side, +-3 away from any wall.
func front_distance(p_point: Vector3, p_floor: float) -> float:
	var distance := walls.surface_distance(p_point, p_floor)
	if is_nan(distance):
		return 3.0 if is_inside(Vector2(p_point.x, p_point.z), p_floor) else -3.0
	return distance


## Ceiling height over a point of the space at about p_floor; NAN outside it.
func ceiling_near(p_at: Vector2, p_floor: float) -> float:
	var vertex := Vector2i((p_at / SPACING_M).round())
	var span := _span_near(vertex, p_floor)
	return NAN if span.is_empty() else ceiling_at(p_at, span[1])


## Grid points every p_step_m inside the floor plan: [Vector2, floor height].
func floor_samples(p_step_m: float) -> Array:
	var step := maxi(1, roundi(p_step_m / SPACING_M))
	var found: Array = []
	for vertex: Vector2i in _spans:
		if posmod(vertex.x, step) != 0 or posmod(vertex.y, step) != 0:
			continue
		for span: Array in _spans[vertex]:
			if span[0] > 0.3:
				found.append([Vector2(vertex) * SPACING_M, _ground(vertex, span)])
	return found


# --- walls ------------------------------------------------------------------

## Zero contour of the spans (marching squares), floor on the left, one height
## per point. Returns {"loops": Array[PackedVector2Array], "heights": Array}.
func outlines() -> Dictionary:
	const CORNERS: Array[Vector2i] = [Vector2i(0, 0), Vector2i(1, 0), Vector2i(1, 1), Vector2i(0, 1)]
	var cells := {}
	for vertex: Vector2i in _spans:
		for offset in CORNERS:
			cells[vertex - offset] = true
	var segments := {}   # start key -> [start: Vector3(x, height, z), end key]
	for cell: Vector2i in cells:
		if not _may_cross(cell):
			continue
		var heights: Array[float] = []
		for offset in CORNERS:
			for span: Array in _spans.get(cell + offset, []):
				var known := false
				for h in heights:
					known = known or absf(h - span[1]) < STEP_M
				if not known:
					heights.append(span[1])
		for height in heights:
			var values: Array[float] = []
			var levels: Array[float] = []
			for offset in CORNERS:
				var span := _span(cell + offset, height)
				var value: float = span[0] if not span.is_empty() else -REACH_M
				# A contour exactly through a grid vertex would give several
				# segments the same end point and break the chain.
				values.append(value if absf(value) >= 0.02 else 0.02)
				levels.append(span[1] if not span.is_empty() else height)
			# Crossings in order round the cell; "enter" starts a segment.
			var crossing: Array = []
			for edge in 4:
				var a := edge
				var b := (edge + 1) % 4
				var a_in := values[a] > 0.0
				if a_in == (values[b] > 0.0):
					continue
				var inner := a if a_in else b
				var outer := b if a_in else a
				var t := values[inner] / (values[inner] - values[outer])
				var at := (Vector2(cell + CORNERS[inner])).lerp(Vector2(cell + CORNERS[outer]), t) * SPACING_M
				crossing.append([Vector3(at.x, levels[inner], at.y), a_in])
			var count := crossing.size()
			var centre_in: bool = values[0] + values[1] + values[2] + values[3] > 0.0
			for n in count:
				if not crossing[n][1]:
					continue
				var step := 1 if (count == 2 or centre_in) else count - 1
				var from: Vector3 = crossing[n][0]
				var to: Vector3 = crossing[(n + step) % count][0]
				segments[_key(from)] = [from, _key(to)]

	var loops: Array = []
	var loop_heights: Array = []
	open_loops = 0
	while not segments.is_empty():
		var start: Vector3i = segments.keys()[0]
		var key := start
		var points := PackedVector2Array()
		var heights := PackedFloat32Array()
		while segments.has(key):
			var segment: Array = segments[key]
			segments.erase(key)
			var point: Vector3 = segment[0]
			# Drop near-duplicate points (contour through a grid vertex).
			if points.is_empty() or points[-1].distance_to(Vector2(point.x, point.z)) > 0.02:
				points.append(Vector2(point.x, point.z))
				heights.append(point.y)
			key = segment[1]
		if key != start:
			open_loops += 1
		if points.size() >= 8:
			loops.append(points)
			loop_heights.append(heights)
	return {"loops": loops, "heights": loop_heights}


## False if the contour cannot cross this cell: every corner is outside (as
## marching squares below counts it), or every corner has just one span, all
## inside and on one floor. Most cells are one or the other.
func _may_cross(p_cell: Vector2i) -> bool:
	var s0: Array = _spans.get(p_cell, NO_SPANS)
	var s1: Array = _spans.get(p_cell + Vector2i(1, 0), NO_SPANS)
	var s2: Array = _spans.get(p_cell + Vector2i(1, 1), NO_SPANS)
	var s3: Array = _spans.get(p_cell + Vector2i(0, 1), NO_SPANS)
	if s0.size() == 1 and s1.size() == 1 and s2.size() == 1 and s3.size() == 1:
		var a: Array = s0[0]
		var b: Array = s1[0]
		var c: Array = s2[0]
		var d: Array = s3[0]
		if a[0] > -0.02 and b[0] > -0.02 and c[0] > -0.02 and d[0] > -0.02 and absf(b[1] - a[1]) < STEP_M \
				and absf(c[1] - a[1]) < STEP_M and absf(d[1] - a[1]) < STEP_M:
			return false
	for spans: Array in [s0, s1, s2, s3]:
		for span: Array in spans:
			if span[0] > -0.02:
				return true
	return false


static func _key(p_point: Vector3) -> Vector3i:
	return Vector3i(roundi(p_point.x * 1000.0), roundi(p_point.y * 2.0), roundi(p_point.z * 1000.0))


func _mesh_walls() -> void:
	var contour := outlines()
	walls = Walls.from_outline(_layout, contour["loops"], Callable(),
			func(_at: Vector2) -> float: return WALL_TOP_M, Callable(), contour["heights"])


# --- bodies -----------------------------------------------------------------

func _add_bodies() -> void:
	# No near-camera dither: the camera collides with these surfaces.
	var material: ShaderMaterial = ROCK_MATERIAL.duplicate()
	material.set_shader_parameter("fade_end", 0.0)
	# UV2.x is the height the shader's wet band starts from: the floor itself is
	# half wet on every level, ceiling and shafts are dry.
	_add_holder("Floor", _chunked(faces["floor"], FLOOR_WET_OFFSET_M), material)
	_add_holder("Ceiling", _chunked(faces["ceiling"], DRY_OFFSET_M), material)
	_add_holder("Shafts", _chunked(faces["shaft"], DRY_OFFSET_M, true), material)
	var meshes: Array = []
	for chunk: Dictionary in walls.chunks:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = chunk["vertices"]
		arrays[Mesh.ARRAY_NORMAL] = chunk["normals"]
		arrays[Mesh.ARRAY_INDEX] = chunk["indices"]
		arrays[Mesh.ARRAY_TEX_UV2] = chunk["floors"]
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		meshes.append(mesh)
	var collision: Array = []
	for chunk: Dictionary in walls.chunks:
		collision.append(chunk["faces"])
	_add_holder("Walls", meshes, material, collision)


## Triangle soup to one smooth-shaded mesh per CHUNK_M cell.
func _chunked(p_faces: PackedVector3Array, p_wet_offset: float, p_flat := false) -> Array:
	var cells := {}
	for t in range(0, p_faces.size(), 3):
		var centre := (p_faces[t] + p_faces[t + 1] + p_faces[t + 2]) / 3.0
		var key := Vector3i(floori(centre.x / CHUNK_M), floori((centre.y + 2.0) / 8.0), floori(centre.z / CHUNK_M))
		if not cells.has(key):
			cells[key] = []
		(cells[key] as Array).append(t)
	var meshes: Array = []
	for triangles: Array in cells.values():
		var vertices := PackedVector3Array()
		var uv2 := PackedVector2Array()
		vertices.resize(triangles.size() * 3)
		uv2.resize(triangles.size() * 3)
		var v := 0
		for t: int in triangles:
			for n in 3:
				var point := p_faces[t + n]
				vertices[v] = point
				uv2[v] = Vector2(point.y - p_wet_offset, 0.0)
				v += 1
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_TEX_UV2] = uv2
		var tool := SurfaceTool.new()
		tool.create_from_arrays(arrays)
		# Unindexed triangles get a normal each: broken rock, not a smooth tube.
		if not p_flat:
			tool.index()
		tool.generate_normals()
		meshes.append(tool.commit())
	return meshes


## One StaticBody per mesh. The collider uses p_faces[i] when given (a simpler
## proxy than the visible mesh), otherwise the mesh itself.
func _add_holder(p_name: String, p_meshes: Array, p_material: Material, p_faces: Array = []) -> void:
	var holder := Node3D.new()
	holder.name = p_name
	add_child(holder)
	for i in p_meshes.size():
		var mesh: ArrayMesh = p_meshes[i]
		var body := StaticBody3D.new()
		body.name = "Chunk%d" % holder.get_child_count()
		body.collision_layer = 1
		body.collision_mask = 0
		var instance := MeshInstance3D.new()
		instance.name = "Mesh"
		instance.mesh = mesh
		instance.material_override = p_material
		body.add_child(instance)
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(p_faces[i] if not p_faces.is_empty() else mesh.get_faces())
		shape.backface_collision = true
		var collider := CollisionShape3D.new()
		collider.name = "Collider"
		collider.shape = shape
		body.add_child(collider)
		holder.add_child(body)


## Source geometry: floor, walls and shafts. The ceiling is never parsed.
func _bake_navigation() -> void:
	var template := NavigationMesh.new()
	template.agent_height = 2.0
	template.agent_radius = 0.5
	template.agent_max_climb = 0.25
	template.agent_max_slope = 30.0
	var source := NavigationMeshSourceGeometryData3D.new()
	# Collider faces: the same triangles as the mesh for floor and shafts, the
	# simplified proxy for walls.
	for holder: String in ["Floor", "Walls", "Shafts"]:
		for body in get_node(holder).get_children():
			var shape := (body.get_node("Collider") as CollisionShape3D).shape as ConcavePolygonShape3D
			source.add_faces(shape.get_faces(), Transform3D.IDENTITY)
	NavigationServer3D.bake_from_source_geometry_data(template, source)
	Graph.drop_unreachable(template)
	nav_region = NavigationRegion3D.new()
	nav_region.name = "Navigation"
	nav_region.use_edge_connections = false
	nav_region.navigation_mesh = template
	add_child(nav_region)
