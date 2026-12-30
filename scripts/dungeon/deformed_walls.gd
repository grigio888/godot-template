extends RefCounted
## Deformed walls: a subdivided mesh that follows a floor outline. Each
## wall column is pushed along its normal by domain-warped ridged noise,
## bulging into the floor by at most MAX_BULGE_M. Plain data only, so two
## builds of one seed give identical vertices.
##
## The core (from_outline) needs only closed outline loops with the floor on
## their left, a floor height per point and a wall top per point. build() is the
## adapter for the current raster and terrain.
##
## Multi-level layouts pass p_heights (one floor height per outline point). Loops
## may then lie above one another, so every column reads only its own loop:
## p_floor is unused, p_top gives the height above the floor, and
## front_distance() (which works in XZ alone) is replaced by surface_distance(),
## which takes the floor the query belongs to.

const Layout := preload("res://scripts/dungeon/dungeon_layout.gd")
const Raster := preload("res://scripts/dungeon/terrain_raster.gd")
const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")

const STREAM := "decor_walls"
const COLUMN_M := 0.4
## Row heights; one more row per column closes the gap to the roof.
const ROWS: Array[float] = [-0.2, 0.0, 0.3, 0.65, 1.05, 1.45, 1.9, 2.35, 2.8, 3.3, 3.8, 4.35, 4.9]
const ROW_COUNT := 14
## Stepped massing above TIER_START_M: three tiers (rows 3.8, 4.35 and 4.9 m),
## each 0.3 m from the last and never more than MAX_BULGE_M out. Applied after the
## slope limit. Rows are not added for them: each step spans one row (about 0.5 m),
## so it is chamfered, and the extra rows would have cost about a third more wall.
const TIER_START_M := 3.4
const TIER_OFFSETS: Array[float] = [-0.2, 0.1, 0.4]
const TIER_EDGES_M: Array[float] = [4.2, 4.6]
const CHUNK_M := 12.0
## Furthest the wall may stand out over walkable floor.
const MAX_BULGE_M := 0.5
## Deepest recess behind the floor edge, high on the wall.
const MAX_RECESS_M := 0.35
## Opposite corridor walls share this much bulge, so a 4 m corridor keeps
## at least 3.5 m clear.
const CORRIDOR_BUDGET_M := 0.44
## Doorway walls stay nearly flush this close to a portal centre (jambs 2 m).
const DOOR_FLUSH_M := 2.2
const DOOR_FULL_M := 3.8
## Wall-to-marker clearance (agent radius 0.5 plus a stub's half size).
const SPOT_CLEAR_M := 0.75
## How far the wall keeps in front of the backing.
const BACKING_GAP_M := 0.04
## Multi-level layouts: two walls back to back share the rock between them, so
## neither recesses more than half of it (less this) and they never cross.
const RIB_MARGIN_M := 0.02
## How far behind a column the wall on the other side of the rock is looked for.
const RIB_REACH_M := 1.2
## Steepest overhang or ledge, metres out per metre up. Keeps every face too
## steep to stand on.
const MAX_SLOPE := 0.85
const GRID_M := 0.25
const GRID_REACH_M := 1.6

## Per column: smoothed outline point, floor height, normal into the open, loop
## links.
var base := PackedVector2Array()
var floor_y := PackedFloat32Array()
var normal := PackedVector2Array()
var next := PackedInt32Array()
var prev := PackedInt32Array()
## Per vertex (column * ROW_COUNT + row): offset along the normal and position.
var offsets := PackedFloat32Array()
var vertices := PackedVector3Array()
var normals := PackedVector3Array()
## Per vertex: the wall as the collider sees it, with the outward part of the
## massing tiers removed (never in front of the visible wall, so no lip catches).
var proxy := PackedVector3Array()
## Array of {vertices, normals, indices, floors, faces}; faces is the proxy.
var chunks: Array = []

var _loops_in: Array = []
var _floor: Callable
var _top: Callable
## Height of solid ground behind the wall that must stay hidden (optional).
var _backing: Callable
## Per-point floor heights of the loops; empty for the single-level path.
var _heights: Array = []
## Signed distance of each smoothed column from its own raw outline.
var _own_past := PackedFloat32Array()
## Multi-level lookup: XZ bucket -> columns, and (cell, floor) -> nearest column.
var _buckets := {}
var _nearest := {}
## Vector3i(bucket, floor key) -> [columns, their base points]: the candidates
## for every cell of one bucket, so a lookup only measures distances.
var _near_columns := {}
var _grid := PackedInt32Array()
var _grid_origin := Vector2.ZERO
var _grid_width := 0
var _grid_depth := 0

## _grid markers for cells with no column near: not classified, open, solid.
const UNKNOWN := -1
const OPEN := -2
const SOLID := -3


## p_loops: Array of PackedVector2Array. p_floor and p_top: (Vector2) -> float,
## world heights. p_backing: (Vector2) -> float, or an empty Callable.
static func from_outline(p_layout: Layout, p_loops: Array, p_floor: Callable, p_top: Callable,
		p_backing := Callable(), p_heights: Array = []) -> RefCounted:
	var walls: RefCounted = new()
	walls._heights = p_heights
	walls._build(p_layout, p_loops, p_floor, p_top, p_backing)
	return walls


func _build(p_layout: Layout, p_loops: Array, p_floor: Callable, p_top: Callable, p_backing: Callable) -> void:
	_loops_in = p_loops
	_floor = p_floor
	_top = p_top
	_backing = p_backing
	for i in p_loops.size():
		_add_columns(p_loops[i], _heights[i] if not _heights.is_empty() else PackedFloat32Array())
	var bulge := _bulge_limits(p_layout, _hash_segments(p_loops) if _heights.is_empty() else {})
	_displace(p_layout, bulge["limit"], bulge["past"])
	if _heights.is_empty():
		_build_grid()
	else:
		for k in base.size():
			var key := Vector2i((base[k] / GRID_REACH_M).floor())
			if not _buckets.has(key):
				_buckets[key] = []
			(_buckets[key] as Array).append(k)
	_build_chunks()


## Floor side of the outline (even-odd rule, so islands of rock count).
func _is_open(p_at: Vector2) -> bool:
	var inside := false
	for loop: PackedVector2Array in _loops_in:
		if Geometry2D.is_point_in_polygon(p_at, loop):
			inside = not inside
	return inside


# --- adapter for the raster and terrain --------------------------------------

static func build(p_layout: Layout, p_raster: Raster, p_roof: Dictionary) -> RefCounted:
	var heights: PackedFloat32Array = p_roof["heights"]
	var floor_height := func(_at: Vector2) -> float:
		return 0.0
	# Reach above the highest roof vertex nearby.
	var top := func(p_at: Vector2) -> float:
		var best := 0.0
		var u := Vector2i(((p_at - p_raster.origin) / p_raster.spacing).floor())
		for dj in range(-1, 3):
			for di in range(-1, 3):
				var i := clampi(u.x + di, 0, p_raster.count - 1)
				var j := clampi(u.y + dj, 0, p_raster.count - 1)
				var roof_y := heights[j * p_raster.count + i]
				if not is_nan(roof_y):
					best = maxf(best, roof_y + 0.5)
		return best
	return from_outline(p_layout, _raster_outline(p_raster), floor_height, top,
			func(p_at: Vector2) -> float: return _terrain_height(p_raster, p_at))


## Terrain3D collision height: cells split along the (0,0)-(1,1) diagonal.
static func _terrain_height(p_raster: Raster, p_at: Vector2) -> float:
	var u := (p_at.x - p_raster.origin.x) / p_raster.spacing
	var v := (p_at.y - p_raster.origin.y) / p_raster.spacing
	var i := clampi(floori(u), 0, p_raster.count - 2)
	var j := clampi(floori(v), 0, p_raster.count - 2)
	var fx := clampf(u - i, 0.0, 1.0)
	var fz := clampf(v - j, 0.0, 1.0)
	var k := j * p_raster.count + i
	var h := p_raster.heights
	var a := h[k]
	var d := h[k + p_raster.count + 1]
	if fx >= fz:
		return a + (h[k + 1] - a) * fx + (d - h[k + 1]) * fz
	return a + (h[k + p_raster.count] - a) * fz + (d - h[k + p_raster.count]) * fx


## Closed loops around the flat floor triangles, floor on the left.
static func _raster_outline(p_raster: Raster) -> Array:
	var edges := {}
	var count := p_raster.count
	for j in count - 1:
		for i in count - 1:
			var a := j * count + i
			var b := a + 1
			var c := a + count
			var d := c + 1
			for tri: Array in [[a, b, d], [a, d, c]]:
				if p_raster.open[tri[0]] == 0 or p_raster.open[tri[1]] == 0 or p_raster.open[tri[2]] == 0:
					continue
				for e in 3:
					var from_vertex: int = tri[e]
					var to_vertex: int = tri[(e + 1) % 3]
					# Shared edges appear once in each direction and cancel.
					if not edges.erase(Vector2i(to_vertex, from_vertex)):
						edges[Vector2i(from_vertex, to_vertex)] = true
	var from := {}
	for s: Vector2i in edges:
		if not from.has(s.x):
			from[s.x] = []
		(from[s.x] as Array).append(s.y)
	var loops: Array = []
	for start: int in from.keys():
		while not (from[start] as Array).is_empty():
			var loop := PackedVector2Array()
			var at := start
			while from.has(at) and not (from[at] as Array).is_empty():
				loop.append(p_raster.origin + Vector2(at % count, at / count) * p_raster.spacing)
				at = (from[at] as Array).pop_back()
			if loop.size() >= 3:
				loops.append(loop)
	return loops


## Resamples one closed outline at COLUMN_M and rounds off the grid steps.
func _add_columns(p_loop: PackedVector2Array, p_heights := PackedFloat32Array()) -> void:
	var total := 0.0
	for i in p_loop.size():
		total += p_loop[i].distance_to(p_loop[(i + 1) % p_loop.size()])
	var count := maxi(8, roundi(total / COLUMN_M))
	var points := PackedVector2Array()
	var heights := PackedFloat32Array()
	var segment := 0
	var walked := 0.0
	for n in count:
		var target := total * n / count
		while true:
			var length := p_loop[segment].distance_to(p_loop[(segment + 1) % p_loop.size()])
			if walked + length >= target or segment == p_loop.size() - 1:
				points.append(p_loop[segment].lerp(p_loop[(segment + 1) % p_loop.size()], (target - walked) / length))
				if not p_heights.is_empty():
					heights.append(lerpf(p_heights[segment], p_heights[(segment + 1) % p_loop.size()],
							clampf((target - walked) / length, 0.0, 1.0)))
				break
			walked += length
			segment += 1
	var raw := points.duplicate()
	for iteration in 8:
		var smoothed := points.duplicate()
		for i in count:
			smoothed[i] = points[i] * 0.5 + (points[(i + count - 1) % count] + points[(i + 1) % count]) * 0.25
		points = smoothed
	if not heights.is_empty():
		for i in count:
			var best := INF
			var inside := false
			for n in range(-4, 4):
				var a := raw[posmod(i + n, count)]
				var b := raw[posmod(i + n + 1, count)]
				var closest := Geometry2D.get_closest_point_to_segment(points[i], a, b)
				if points[i].distance_to(closest) < best:
					best = points[i].distance_to(closest)
					inside = (b - a).orthogonal().dot(points[i] - a) < 0.0
			_own_past.append(best if inside else -best)
		floor_y.append_array(heights)
	var first := base.size()
	for i in count:
		var tangent := (points[(i + 2) % count] - points[(i + count - 2) % count]).normalized()
		base.append(points[i])
		normal.append(Vector2(-tangent.y, tangent.x))
		next.append(first + (i + 1) % count)
		prev.append(first + (i + count - 1) % count)


func _hash_segments(p_loops: Array) -> Dictionary:
	var cells := {}
	for loop: PackedVector2Array in p_loops:
		for i in loop.size():
			var a := loop[i]
			var b := loop[(i + 1) % loop.size()]
			# Long edges are cut up so the neighbourhood search finds them.
			var pieces := maxi(1, ceili(a.distance_to(b) / 1.5))
			for n in pieces:
				var from := a.lerp(b, float(n) / pieces)
				var to := a.lerp(b, float(n + 1) / pieces)
				var key := Vector2i(((from + to) * 0.5).floor())
				if not cells.has(key):
					cells[key] = []
				(cells[key] as Array).append([from, to])
	return cells


## Distance of a point past the floor edge: positive over floor, negative
## behind it.
func _past_edge(p_hash: Dictionary, p_at: Vector2) -> float:
	var best := 3.0
	var cell := Vector2i(p_at.floor())
	for dy in range(-2, 3):
		for dx in range(-2, 3):
			for s: Array in p_hash.get(cell + Vector2i(dx, dy), []):
				best = minf(best, p_at.distance_to(Geometry2D.get_closest_point_to_segment(p_at, s[0], s[1])))
	return best if _is_open(p_at) else -best


# --- limits -----------------------------------------------------------------

## Per column: how far past the floor edge the wall may stand ("limit") and how
## far past it the smoothed outline already is ("past").
func _bulge_limits(p_layout: Layout, p_hash: Dictionary) -> Dictionary:
	var count := base.size()
	var past := PackedFloat32Array()
	past.resize(count)
	var limit := PackedFloat32Array()
	limit.resize(count)
	for k in count:
		past[k] = _past_edge(p_hash, base[k]) if _heights.is_empty() else _own_past[k]

	var rng := RngStreams.make(p_layout.seed_value, STREAM + ":corridors")
	var share := FastNoiseLite.new()
	share.seed = rng.randi() & 0x7fffffff
	share.frequency = 0.16
	var doors: Array[Vector2] = []
	var corridors: Array = []
	# Multi-level corridors have no straight portals; their width allows for the
	# full bulge on both sides.
	for corridor in (p_layout.corridors if _heights.is_empty() else []):
		var a: Vector2 = corridor["portal_a"]
		var b: Vector2 = corridor["portal_b"]
		doors.append(a)
		doors.append(b)
		var along := (b - a).normalized()
		corridors.append([a, along, along.orthogonal(), a.distance_to(b), corridor["width"] * 0.5])
	var spots: Array[Vector2] = [p_layout.player_start(), p_layout.objective_position()]
	for group in p_layout.groups:
		spots.append(group["anchor"])
		spots.append_array(group["members"])
	for spawn in p_layout.wave_spawns:
		spots.append(spawn["pos"])
	for remain in p_layout.remains:
		spots.append(remain["pos"])
	var spot_cells := {}
	for spot in spots:
		var key := Vector2i((spot / 4.0).floor())
		if not spot_cells.has(key):
			spot_cells[key] = []
		(spot_cells[key] as Array).append(spot)

	for k in count:
		var at := base[k]
		var most := MAX_BULGE_M
		for c in corridors.size():
			var info: Array = corridors[c]
			var rel: Vector2 = at - (info[0] as Vector2)
			var t := rel.dot(info[1])
			var side := rel.dot(info[2])
			if t < -0.5 or t > info[3] + 0.5 or absf(side) > info[4] + 0.6:
				continue
			var w := clampf(0.5 + share.get_noise_2d(t, c * 53.0), 0.15, 0.85)
			most = minf(most, CORRIDOR_BUDGET_M * (w if side > 0.0 else 1.0 - w))
		for door in doors:
			var distance := at.distance_to(door)
			if distance < DOOR_FULL_M:
				most = minf(most, lerpf(0.06, MAX_BULGE_M, smoothstep(DOOR_FLUSH_M, DOOR_FULL_M, distance)))
		var cell := Vector2i((at / 4.0).floor())
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				for spot: Vector2 in spot_cells.get(cell + Vector2i(dx, dy), []):
					var rel: Vector2 = spot - at
					var front := rel.dot(normal[k])
					if front > -0.5 and front < 2.5 and absf(rel.dot(normal[k].orthogonal())) < 1.2:
						most = minf(most, maxf(-0.15, front + past[k] - SPOT_CLEAR_M))
		limit[k] = most

	# Narrow windows: take the minimum, then average, so no column ends above
	# its own limit.
	return {"limit": _average(_minimum(limit, 3), 3), "past": _average(past, 2)}


func _minimum(p_values: PackedFloat32Array, p_radius: int) -> PackedFloat32Array:
	var result := p_values.duplicate()
	for k in p_values.size():
		var a := k
		var b := k
		for step in p_radius:
			a = prev[a]
			b = next[b]
			result[k] = minf(result[k], minf(p_values[a], p_values[b]))
	return result


func _average(p_values: PackedFloat32Array, p_radius: int) -> PackedFloat32Array:
	var result := p_values.duplicate()
	for k in p_values.size():
		var a := k
		var b := k
		for step in p_radius:
			a = prev[a]
			b = next[b]
			result[k] += p_values[a] + p_values[b]
		result[k] /= p_radius * 2 + 1
	return result


# --- displacement -----------------------------------------------------------

## Per column: how far behind its base point the wall may go. INF except where
## another wall of the same floor stands back to back with it.
func _recess_limits() -> PackedFloat32Array:
	var count := base.size()
	var limit := PackedFloat32Array()
	limit.resize(count)
	limit.fill(INF)
	if _heights.is_empty():
		return limit
	var cells := {}
	for k in count:
		var key := Vector2i((base[k] / RIB_REACH_M).floor())
		if not cells.has(key):
			cells[key] = []
		(cells[key] as Array).append(k)
	for k in count:
		var at := base[k]
		var into := -normal[k]
		var key := Vector2i((at / RIB_REACH_M).floor())
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				for j: int in cells.get(key + Vector2i(dx, dy), []):
					if normal[j].dot(into) < 0.3 or absf(floor_y[j] - floor_y[k]) > 4.0:
						continue
					var rel := base[j] - at
					var thick := rel.dot(into)
					if thick > -0.3 and thick < RIB_REACH_M and absf(rel.dot(into.orthogonal())) < 0.6:
						limit[k] = minf(limit[k], maxf(0.0, thick * 0.5 - RIB_MARGIN_M))
	return _minimum(limit, 2)


func _displace(p_layout: Layout, p_limit: PackedFloat32Array, p_past: PackedFloat32Array) -> void:
	var rng := RngStreams.make(p_layout.seed_value, STREAM)
	var warp := _noise(rng, 0.17)
	var large := _noise(rng, 0.2)
	var small := _noise(rng, 0.75)
	var count := base.size()
	var recess := _recess_limits()
	offsets.resize(count * ROW_COUNT)
	vertices.resize(count * ROW_COUNT)
	floor_y.resize(count)
	var tiers := PackedFloat32Array()
	tiers.resize(count * ROW_COUNT)
	var bulge := PackedFloat32Array()
	bulge.resize(ROW_COUNT)
	var heights := PackedFloat32Array()
	heights.resize(ROW_COUNT)

	for k in count:
		var at := base[k]
		if _heights.is_empty():
			floor_y[k] = _floor.call(at)
		var ground := floor_y[k]
		var top := maxf(5.6, float(_top.call(at)) - (ground if _heights.is_empty() else 0.0))
		for r in ROW_COUNT:
			heights[r] = ROWS[r] if r < ROWS.size() else top

		var most := p_limit[k]
		for r in ROW_COUNT:
			var y := clampf(heights[r], 0.3, 4.9)
			var point := Vector3(at.x, ground + y, at.y)
			point += Vector3(warp.get_noise_3dv(point), warp.get_noise_3dv(point + Vector3(31.7, 0, 0)) * 0.5,
					warp.get_noise_3dv(point + Vector3(0, 0, 57.3))) * 2.2
			# Stretched in Y so ridges run as strata rather than round knobs.
			# Steepened: simplex values crowd around zero, which would leave
			# most of the wall on one flat plateau at full bulge.
			var big := maxf(0.0, 1.0 - 1.8 * absf(large.get_noise_3dv(point * Vector3(1.0, 1.5, 1.0))))
			var fine := maxf(0.0, 1.0 - 1.8 * absf(small.get_noise_3dv(point * Vector3(1.0, 1.35, 1.0))))
			var f := 0.72 * big + 0.28 * fine
			# The recess stays in front of the terrain ramp (y / 5 out per m up).
			var least := maxf(-MAX_RECESS_M, 0.06 - maxf(0.0, y - 0.3) / 5.5)
			bulge[r] = lerpf(minf(least, most), most, f)

		# No face flat enough to climb.
		for r in range(1, ROW_COUNT):
			bulge[r] = minf(bulge[r], bulge[r - 1] + MAX_SLOPE * (heights[r] - heights[r - 1]))
		for r in range(ROW_COUNT - 2, -1, -1):
			bulge[r] = minf(bulge[r], bulge[r + 1] + MAX_SLOPE * (heights[r + 1] - heights[r]))
		# The capsule covers 0.5-2 m. Feet must not sink into the wall foot. The
		# camera arm is a 0.5 m sphere cast from 2.3 m: if it starts overlapping
		# a wall it ignores that wall, so nothing up to 2.8 m may stand further
		# out than what already stops the capsule.
		var body := -MAX_RECESS_M
		for r in ROW_COUNT:
			if heights[r] >= 0.6 and heights[r] <= 1.95:
				body = maxf(body, bulge[r])
		for r in ROW_COUNT:
			if heights[r] < 0.6:
				bulge[r] = minf(bulge[r], body + 0.08)
			elif heights[r] > 1.95 and heights[r] < 2.9:
				bulge[r] = minf(bulge[r], body - 0.08)
			elif heights[r] >= 2.9 and heights[r] < 3.4:
				bulge[r] = minf(bulge[r], body + 0.18)
		# Massing tiers after the slope limit, so their steps stay sharp.
		for r in ROW_COUNT:
			tiers[k * ROW_COUNT + r] = _tier_offset(heights[r])
			bulge[r] = minf(bulge[r] + tiers[k * ROW_COUNT + r], MAX_BULGE_M)

		var n := normal[k]
		for r in ROW_COUNT:
			var y := heights[r]
			var offset := bulge[r] - p_past[k]
			# Stay in front of the terrain so it never shows through.
			while _backing.is_valid() and y > 0.01 and offset < 1.2:
				var behind := at + n * (offset - BACKING_GAP_M)
				if float(_backing.call(behind)) < ground + y:
					break
				offset += 0.05
			offsets[k * ROW_COUNT + r] = offset
		# The skirt drops straight below the floor, tucked back a little: the
		# backing only starts to rise at the floor edge.
		offsets[k * ROW_COUNT] = offsets[k * ROW_COUNT + 2] - 0.05
		offsets[k * ROW_COUNT + 1] = offsets[k * ROW_COUNT + 2] - 0.05
		for r in ROW_COUNT:
			# Never forward past the floor edge, however thin the rock.
			offsets[k * ROW_COUNT + r] = maxf(offsets[k * ROW_COUNT + r], minf(-recess[k], -p_past[k]))
			var xz := at + n * offsets[k * ROW_COUNT + r]
			vertices[k * ROW_COUNT + r] = Vector3(xz.x, ground + heights[r], xz.y)

	if _backing.is_valid():
		_clear_backing()

	normals.resize(vertices.size())
	for k in count:
		for r in ROW_COUNT:
			var along := vertices[next[k] * ROW_COUNT + r] - vertices[prev[k] * ROW_COUNT + r]
			var up := vertices[k * ROW_COUNT + mini(r + 1, ROW_COUNT - 1)] - vertices[k * ROW_COUNT + maxi(r - 1, 0)]
			normals[k * ROW_COUNT + r] = along.cross(up).normalized()
	# Collider: the wall without any outward tier, so it never stands in front of
	# the visible wall and nothing invisible catches the camera or the capsule.
	proxy.resize(vertices.size())
	for k in count:
		for r in ROW_COUNT:
			var v := k * ROW_COUNT + r
			proxy[v] = vertices[v] - Vector3(normal[k].x, 0.0, normal[k].y) * maxf(tiers[v], 0.0)


## Offset of the massing tier at a wall height (0 below TIER_START_M).
static func _tier_offset(p_height: float) -> float:
	if p_height < TIER_START_M:
		return 0.0
	var tier := 0
	while tier < TIER_EDGES_M.size() and p_height >= TIER_EDGES_M[tier]:
		tier += 1
	return TIER_OFFSETS[tier]


## Columns clear the backing at their own vertices; inward-curving backing can still
## poke through between them, so push out any triangle that it crosses.
## A quad is named by its lower left vertex. After the first pass only quads
## next to a moved vertex are tested again.
func _clear_backing() -> void:
	var pending := {}
	for k in base.size():
		for r in range(1, ROW_COUNT - 1):
			pending[k * ROW_COUNT + r] = true
	for attempt in 6:
		var again := {}
		for quad: int in pending:
			var k := quad / ROW_COUNT
			var r := quad % ROW_COUNT
			var other := next[k]
			var corners: Array[int] = [quad, other * ROW_COUNT + r, quad + 1, other * ROW_COUNT + r + 1]
			if not _crosses_backing(corners, normal[k], floor_y[k], floor_y[other]):
				continue
			for i in 4:
				var column := k if i % 2 == 0 else other
				var v := corners[i]
				offsets[v] += 0.04
				vertices[v] += Vector3(normal[column].x, 0.0, normal[column].y) * 0.04
			for column: int in [prev[k], k, other]:
				for row in range(maxi(1, r - 1), mini(ROW_COUNT - 1, r + 2)):
					again[column * ROW_COUNT + row] = true
		if again.is_empty():
			return
		pending = again


func _crosses_backing(p_corners: Array[int], p_normal: Vector2, p_floor_a: float, p_floor_b: float) -> bool:
	var a := vertices[p_corners[0]]
	var b := vertices[p_corners[1]]
	var c := vertices[p_corners[2]]
	var d := vertices[p_corners[3]]
	# Most quads stand well over the floor: nothing within 0.35 m behind them.
	var reach := p_normal * 0.35
	var clear := true
	for corner: Vector3 in [a, b, c, d]:
		var behind := Vector2(corner.x - reach.x, corner.z - reach.y)
		clear = clear and float(_backing.call(behind)) <= minf(p_floor_a, p_floor_b) + 0.001
	if clear:
		return false
	var back := p_normal * BACKING_GAP_M
	for i in 4:
		var u := i / 3.0
		for j in 5:
			var v := j / 4.0
			var point := (a + (b - a) * u + (c - a) * v if u + v <= 1.0
					else d + (c - d) * (1.0 - u) + (b - d) * (1.0 - v))
			if (point.y - lerpf(p_floor_a, p_floor_b, u) > 0.03
					and float(_backing.call(Vector2(point.x - back.x, point.z - back.y))) >= point.y):
				return true
	return false


func _noise(p_rng: RandomNumberGenerator, p_frequency: float) -> FastNoiseLite:
	var noise := FastNoiseLite.new()
	noise.seed = p_rng.randi() & 0x7fffffff
	noise.frequency = p_frequency
	noise.fractal_type = FastNoiseLite.FRACTAL_NONE
	return noise


# --- surface queries --------------------------------------------------------

## Nearest column per GRID_M cell, within GRID_REACH_M of the outline.
func _build_grid() -> void:
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for point in base:
		low = low.min(point)
		high = high.max(point)
	_grid_origin = low - Vector2.ONE * GRID_REACH_M
	_grid_width = ceili((high.x - low.x + 2.0 * GRID_REACH_M) / GRID_M) + 1
	_grid_depth = ceili((high.y - low.y + 2.0 * GRID_REACH_M) / GRID_M) + 1
	_grid.resize(_grid_width * _grid_depth)
	_grid.fill(UNKNOWN)
	var best := PackedFloat32Array()
	best.resize(_grid.size())
	best.fill(INF)
	var reach := ceili(GRID_REACH_M / GRID_M)
	for k in base.size():
		var local := (base[k] - _grid_origin) / GRID_M
		var cx := floori(local.x)
		var cy := floori(local.y)
		for y in range(maxi(0, cy - reach), mini(_grid_depth, cy + reach + 1)):
			for x in range(maxi(0, cx - reach), mini(_grid_width, cx + reach + 1)):
				var d := (x + 0.5 - local.x) * (x + 0.5 - local.x) + (y + 0.5 - local.y) * (y + 0.5 - local.y)
				var i := y * _grid_width + x
				if d < best[i]:
					best[i] = d
					_grid[i] = k


## Signed horizontal distance from the wall surface: positive on the open side.
func front_distance(p_point: Vector3) -> float:
	var x := floori((p_point.x - _grid_origin.x) / GRID_M)
	var y := floori((p_point.z - _grid_origin.y) / GRID_M)
	var at := Vector2(p_point.x, p_point.z)
	if x < 0 or y < 0 or x >= _grid_width or y >= _grid_depth:
		return -3.0
	var cell := y * _grid_width + x
	var k := _grid[cell]
	if k == UNKNOWN:
		k = OPEN if _is_open(at) else SOLID
		_grid[cell] = k
	if k < 0:
		return 3.0 if k == OPEN else -3.0
	return _column_distance(k, p_point)


## Floors this far from a query's floor belong to it. Unconnected spaces that
## overlap in XZ are at least 6.6 m apart in height.
const FLOOR_REACH_M := 3.5


## front_distance() for stacked floors: only walls whose floor is near p_floor
## count. NAN if there is no such wall within GRID_REACH_M.
func surface_distance(p_point: Vector3, p_floor: float) -> float:
	var at := Vector2(p_point.x, p_point.z)
	var cell := Vector2i((at / GRID_M).floor())
	var key := Vector3i(cell.x, cell.y, roundi(p_floor * 0.5))
	var k: int = _nearest.get(key, UNKNOWN - 2)
	if k == UNKNOWN - 2:
		k = _nearest_column(cell, key.z)
		_nearest[key] = k
	return _column_distance(k, p_point) if k >= 0 else NAN


func _nearest_column(p_cell: Vector2i, p_floor_key: int) -> int:
	var centre := (Vector2(p_cell) + Vector2(0.5, 0.5)) * GRID_M
	var bucket := Vector2i((centre / GRID_REACH_M).floor())
	var near_key := Vector3i(bucket.x, bucket.y, p_floor_key)
	var near: Array = _near_columns.get(near_key, [])
	if near.is_empty():
		var columns := PackedInt32Array()
		var points := PackedVector2Array()
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				for column: int in _buckets.get(bucket + Vector2i(dx, dy), []):
					if absf(floor_y[column] - p_floor_key * 2.0) <= FLOOR_REACH_M:
						columns.append(column)
						points.append(base[column])
		near = [columns, points]
		_near_columns[near_key] = near
	var points: PackedVector2Array = near[1]
	var best := GRID_REACH_M * GRID_REACH_M
	var found := -1
	for i in points.size():
		var d := centre.distance_squared_to(points[i])
		if d < best:
			best = d
			found = i
	return (near[0] as PackedInt32Array)[found] if found >= 0 else UNKNOWN


## How the points above p_floor stand to the wall surface of that floor, in one
## loop (rock seating asks millions of times). Returns (the furthest any point
## exceeds its limit, p_low below p_high_from and p_high above, -INF if none is
## above the floor; the deepest distance in front of the wall, at least 0).
## Same arithmetic as surface_distance() and _column_distance(). Away from any
## wall a point counts as +-3, by p_inside.
func protrusion(p_points: PackedVector3Array, p_floor: float, p_low: float, p_high: float,
		p_high_from: float, p_inside: Callable) -> Vector2:
	var excess := -INF
	var deepest := 0.0
	var floor_key := roundi(p_floor * 0.5)
	var nearest := _nearest
	var at_base := base
	var floors := floor_y
	var after := next
	var before := prev
	var out := offsets
	var normal_at := normal
	for point: Vector3 in p_points:
		if point.y <= p_floor:
			continue
		var at := Vector2(point.x, point.z)
		var cell := Vector2i((at / GRID_M).floor())
		var key := Vector3i(cell.x, cell.y, floor_key)
		var k: int = nearest.get(key, -3)
		if k == -3:
			k = _nearest_column(cell, floor_key)
			nearest[key] = k
		var depth: float
		if k < 0:
			depth = 3.0 if p_inside.call(at, p_floor) else -3.0
		else:
			var from := at_base[k]
			var other := after[k]
			if (at - from).dot(at_base[other] - from) < 0.0:
				other = before[k]
			var edge := at_base[other] - from
			var t := clampf((at - from).dot(edge) / maxf(edge.length_squared(), 1e-8), 0.0, 1.0)
			var height := point.y - lerpf(floors[k], floors[other], t)
			var row := 0
			while row < ROW_COUNT - 2 and height > ROWS[row + 1]:
				row += 1
			var low_row := ROWS[row]
			var above := ROWS[row + 1] if row + 1 < ROWS.size() else 5.6
			var s := clampf((height - low_row) / (above - low_row), 0.0, 1.0)
			var a := k * ROW_COUNT + row
			var b := other * ROW_COUNT + row
			var offset := lerpf(lerpf(out[a], out[a + 1], s), lerpf(out[b], out[b + 1], s), t)
			depth = (at - from.lerp(at_base[other], t)).dot(normal_at[k].lerp(normal_at[other], t).normalized()) - offset
		if depth > deepest:
			deepest = depth
		var over := depth - (p_low if point.y - p_floor < p_high_from else p_high)
		if over > excess:
			excess = over
	return Vector2(excess, deepest)


func _column_distance(k: int, p_point: Vector3) -> float:
	var at := Vector2(p_point.x, p_point.z)
	var other := next[k]
	if (at - base[k]).dot(base[other] - base[k]) < 0.0:
		other = prev[k]
	var edge := base[other] - base[k]
	var t := clampf((at - base[k]).dot(edge) / maxf(edge.length_squared(), 1e-8), 0.0, 1.0)
	var height := p_point.y - lerpf(floor_y[k], floor_y[other], t)
	var row := 0
	while row < ROW_COUNT - 2 and height > ROWS[row + 1]:
		row += 1
	var above := ROWS[row + 1] if row + 1 < ROWS.size() else 5.6
	var s := clampf((height - ROWS[row]) / (above - ROWS[row]), 0.0, 1.0)
	var a := k * ROW_COUNT + row
	var b := other * ROW_COUNT + row
	var offset := lerpf(lerpf(offsets[a], offsets[a + 1], s), lerpf(offsets[b], offsets[b + 1], s), t)
	return (at - base[k].lerp(base[other], t)).dot(normal[k].lerp(normal[other], t).normalized()) - offset


# --- mesh -------------------------------------------------------------------

func _build_chunks() -> void:
	var cells := {}
	for k in base.size():
		var other := next[k]
		var middle := (base[k] + base[other]) * 0.5
		var key := Vector2i((middle / CHUNK_M).floor())
		if not cells.has(key):
			cells[key] = []
		(cells[key] as Array).append(k)
	# Vertex id -> index in the chunk being built.
	var remap := PackedInt32Array()
	remap.resize(vertices.size())
	for key: Vector2i in cells:
		var chunk_vertices := PackedVector3Array()
		var chunk_normals := PackedVector3Array()
		var indices := PackedInt32Array()
		var floors := PackedVector2Array()
		var faces := PackedVector3Array()
		remap.fill(-1)
		for k: int in cells[key]:
			var other := next[k]
			for r in ROW_COUNT - 1:
				var v0 := k * ROW_COUNT + r
				var v1 := other * ROW_COUNT + r
				var v2 := v0 + 1
				var v3 := v1 + 1
				for v: int in [v0, v1, v2, v3]:
					if remap[v] < 0:
						remap[v] = chunk_vertices.size()
						chunk_vertices.append(vertices[v])
						chunk_normals.append(normals[v])
						floors.append(Vector2(floor_y[v / ROW_COUNT], 1.0))
				# Clockwise seen from the open side.
				indices.append(remap[v0])
				indices.append(remap[v2])
				indices.append(remap[v1])
				indices.append(remap[v1])
				indices.append(remap[v2])
				indices.append(remap[v3])
				faces.append(proxy[v0])
				faces.append(proxy[v2])
				faces.append(proxy[v1])
				faces.append(proxy[v1])
				faces.append(proxy[v2])
				faces.append(proxy[v3])
		chunks.append({"vertices": chunk_vertices, "normals": chunk_normals, "indices": indices, "floors": floors, "faces": faces})
