extends RefCounted
## Vaulted roof geometry (plain arrays, no nodes), generated on the terrain
## vertex grid. A single height per vertex: over open floor it stays at least
## roof_min_clearance_m up; past the openings it curves down to a rim buried
## inside the rock, so the surface is sealed against the terrain.

const Layout := preload("res://scripts/dungeon/dungeon_layout.gd")
const Raster := preload("res://scripts/dungeon/terrain_raster.gd")
## The roof reaches this far past floor openings (vertices up to ~2.24 m).
const OVERHANG_M := 2.5


## Returns {"heights": PackedFloat32Array (NAN = no roof), "rim": PackedByteArray,
## "chunks": Array of {origin: Vector2, vertices, normals, indices}}.
static func build(p_layout: Layout, p_type: Resource, p_raster: Raster) -> Dictionary:
	var count := p_raster.count
	var spacing := p_raster.spacing
	var reach: float = p_type.roof_vault_reach_m

	# Distance from rock vertices to the floor, and from floor vertices to rock.
	var out_dist := PackedFloat32Array()
	out_dist.resize(count * count)
	out_dist.fill(INF)
	var in_dist := PackedFloat32Array()
	in_dist.resize(count * count)
	in_dist.fill(reach)
	var out_offsets := _offsets(OVERHANG_M, spacing)
	var in_offsets := _offsets(reach, spacing)
	for j in count:
		for i in count:
			var k := j * count + i
			if p_raster.open[k] == 1:
				out_dist[k] = 0.0
				# Only floor vertices on an opening edge need to stamp outward.
				if _touches(p_raster, i, j, false):
					for o in out_offsets:
						var x := i + int(o.x)
						var y := j + int(o.y)
						if x >= 0 and y >= 0 and x < count and y < count and p_raster.open[y * count + x] == 0:
							out_dist[y * count + x] = minf(out_dist[y * count + x], o.z)
			elif _touches(p_raster, i, j, true):
				for o in in_offsets:
					var x := i + int(o.x)
					var y := j + int(o.y)
					if x >= 0 and y >= 0 and x < count and y < count and p_raster.open[y * count + x] == 1:
						in_dist[y * count + x] = minf(in_dist[y * count + x], o.z)

	var noise := FastNoiseLite.new()
	noise.seed = p_layout.roof_noise_seed
	noise.frequency = 0.12
	noise.fractal_octaves = 3
	var clearance: float = p_type.roof_min_clearance_m
	var heights := PackedFloat32Array()
	heights.resize(count * count)
	for j in count:
		for i in count:
			var k := j * count + i
			if out_dist[k] > OVERHANG_M:
				heights[k] = NAN
				continue
			var at := p_raster.origin + Vector2(i, j) * spacing
			var bumps: float = p_type.roof_noise_m * clampf(noise.get_noise_2d(at.x, at.y) * 0.8 + 0.5, 0.0, 1.0)
			var h: float
			if out_dist[k] == 0.0:
				h = clearance + p_type.roof_vault_rise_m * smoothstep(0.0, reach, in_dist[k]) + bumps
			elif out_dist[k] <= 1.0:
				h = clearance + bumps
			else:
				h = lerpf(clearance, p_type.roof_rim_height_m, clampf(out_dist[k] - 1.0, 0.0, 1.0))
			heights[k] = h

	# Rim: vertices of the roof that border a missing quad.
	var rim := PackedByteArray()
	rim.resize(count * count)
	var has_quad := func(i: int, j: int) -> bool:
		if i < 0 or j < 0 or i >= count - 1 or j >= count - 1:
			return false
		var k := j * count + i
		return not (is_nan(heights[k]) or is_nan(heights[k + 1]) or is_nan(heights[k + count]) or is_nan(heights[k + count + 1]))
	for j in count:
		for i in count:
			var around := int(has_quad.call(i - 1, j - 1)) + int(has_quad.call(i, j - 1)) + int(has_quad.call(i - 1, j)) + int(has_quad.call(i, j))
			if around > 0 and around < 4:
				var k := j * count + i
				rim[k] = 1
				heights[k] = minf(heights[k], p_type.roof_rim_height_m)

	var chunks: Array = []
	var step := maxi(1, roundi(p_type.roof_chunk_m / spacing))
	for cj in range(0, count - 1, step):
		for ci in range(0, count - 1, step):
			var vertices := PackedVector3Array()
			var normals := PackedVector3Array()
			var indices := PackedInt32Array()
			var remap := {}
			for j in range(cj, mini(cj + step, count - 1)):
				for i in range(ci, mini(ci + step, count - 1)):
					if not has_quad.call(i, j):
						continue
					var quad: Array[int] = []
					for corner: Vector2i in [Vector2i(i, j), Vector2i(i + 1, j), Vector2i(i, j + 1), Vector2i(i + 1, j + 1)]:
						var k := corner.y * count + corner.x
						if not remap.has(k):
							remap[k] = vertices.size()
							var at := p_raster.origin + Vector2(corner) * spacing
							vertices.append(Vector3(at.x, heights[k], at.y))
							normals.append(_normal(heights, count, corner.x, corner.y, spacing))
						quad.append(remap[k])
					# Clockwise seen from below: the front face looks down.
					indices.append_array([quad[0], quad[2], quad[1], quad[1], quad[2], quad[3]])
			if not indices.is_empty():
				chunks.append({"origin": p_raster.origin + Vector2(ci, cj) * spacing, "vertices": vertices, "normals": normals, "indices": indices})
	return {"heights": heights, "rim": rim, "chunks": chunks}


static func _offsets(p_radius: float, p_spacing: float) -> Array[Vector3]:
	var result: Array[Vector3] = []
	var n := ceili(p_radius / p_spacing)
	for y in range(-n, n + 1):
		for x in range(-n, n + 1):
			var d := Vector2(x, y).length() * p_spacing
			if d > 0.0 and d <= p_radius:
				result.append(Vector3(x, y, d))
	return result


## True if any 4-neighbour is floor (p_open) or rock (not p_open).
static func _touches(p_raster: Raster, p_i: int, p_j: int, p_open: bool) -> bool:
	return (p_raster.is_open(p_i - 1, p_j) == p_open or p_raster.is_open(p_i + 1, p_j) == p_open
			or p_raster.is_open(p_i, p_j - 1) == p_open or p_raster.is_open(p_i, p_j + 1) == p_open)


## Downward-facing normal of the height field.
static func _normal(p_heights: PackedFloat32Array, p_count: int, p_i: int, p_j: int, p_spacing: float) -> Vector3:
	var k := p_j * p_count + p_i
	var h := p_heights[k]
	var left := p_heights[k - 1] if p_i > 0 and not is_nan(p_heights[k - 1]) else h
	var right := p_heights[k + 1] if p_i < p_count - 1 and not is_nan(p_heights[k + 1]) else h
	var back := p_heights[k - p_count] if p_j > 0 and not is_nan(p_heights[k - p_count]) else h
	var front := p_heights[k + p_count] if p_j < p_count - 1 and not is_nan(p_heights[k + p_count]) else h
	return Vector3((right - left) / (2.0 * p_spacing), -1.0, (front - back) / (2.0 * p_spacing)).normalized()
