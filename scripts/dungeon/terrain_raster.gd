extends RefCounted
## Plain-data rasterisation of a layout onto the terrain vertex grid.
## Vertex (i, j) sits at world (origin.x + i * spacing, origin.y + j * spacing).

const Layout := preload("res://scripts/dungeon/dungeon_layout.gd")
## Radius of the rounded room corners.
const CORNER_M := 2.0
## Rock kept between the footprint and the terrain edge.
const PADDING_M := 8.0

var origin := Vector2.ZERO
var spacing := 1.0
## Vertices per side; a whole number of terrain regions.
var count := 0
## 1 = floor vertex, 0 = rock vertex.
var open := PackedByteArray()
## Terrain heights (32-bit float).
var heights := PackedFloat32Array()


static func build(p_layout: Layout, p_type: Resource) -> RefCounted:
	var raster: RefCounted = new()
	raster._build(p_layout, p_type)
	return raster


func _build(p_layout: Layout, p_type: Resource) -> void:
	spacing = p_type.vertex_spacing_m
	var region_m: float = p_type.region_size * spacing
	var footprint: float = p_layout.params["footprint_m"]
	var start := floorf(-PADDING_M / region_m) * region_m
	var end := ceilf((footprint + PADDING_M) / region_m) * region_m
	origin = Vector2(start, start)
	count = roundi((end - start) / spacing)
	open.resize(count * count)
	open.fill(0)

	for room in p_layout.rooms:
		_carve_room(room["rect"])
	for corridor in p_layout.corridors:
		var half: float = corridor["width"] * 0.5
		var area := Rect2(corridor["from"], Vector2.ZERO).expand(corridor["to"])
		if area.size.x >= area.size.y:
			area = area.grow_individual(0.0, half, 0.0, half)
		else:
			area = area.grow_individual(half, 0.0, half, 0.0)
		_carve_rect(area)

	var noise := FastNoiseLite.new()
	noise.seed = p_layout.roof_noise_seed ^ 0x5a5a5a
	noise.frequency = 0.08
	heights.resize(count * count)
	for j in count:
		for i in count:
			var k := j * count + i
			if open[k] == 1:
				heights[k] = 0.0
			else:
				var at := origin + Vector2(i, j) * spacing
				heights[k] = p_type.wall_height_m + p_type.rock_noise_m * clampf(noise.get_noise_2d(at.x, at.y) * 0.5 + 0.5, 0.0, 1.0)


func _carve_rect(p_rect: Rect2) -> void:
	var i0 := maxi(0, ceili((p_rect.position.x - origin.x) / spacing - 0.001))
	var i1 := mini(count - 1, floori((p_rect.end.x - origin.x) / spacing + 0.001))
	var j0 := maxi(0, ceili((p_rect.position.y - origin.y) / spacing - 0.001))
	var j1 := mini(count - 1, floori((p_rect.end.y - origin.y) / spacing + 0.001))
	for j in range(j0, j1 + 1):
		for i in range(i0, i1 + 1):
			open[j * count + i] = 1


func _carve_room(p_rect: Rect2) -> void:
	_carve_rect(p_rect.grow_individual(-CORNER_M, 0.0, -CORNER_M, 0.0))
	_carve_rect(p_rect.grow_individual(0.0, -CORNER_M, 0.0, -CORNER_M))
	var inner := p_rect.grow(-CORNER_M)
	for corner: Vector2 in [inner.position, Vector2(inner.end.x, inner.position.y), inner.end, Vector2(inner.position.x, inner.end.y)]:
		var i0 := ceili((corner.x - CORNER_M - origin.x) / spacing)
		var i1 := floori((corner.x + CORNER_M - origin.x) / spacing)
		var j0 := ceili((corner.y - CORNER_M - origin.y) / spacing)
		var j1 := floori((corner.y + CORNER_M - origin.y) / spacing)
		for j in range(maxi(0, j0), mini(count - 1, j1) + 1):
			for i in range(maxi(0, i0), mini(count - 1, i1) + 1):
				if (origin + Vector2(i, j) * spacing).distance_to(corner) <= CORNER_M + 0.3:
					open[j * count + i] = 1


func is_open(p_i: int, p_j: int) -> bool:
	return p_i >= 0 and p_j >= 0 and p_i < count and p_j < count and open[p_j * count + p_i] == 1
