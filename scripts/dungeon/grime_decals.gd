extends RefCounted
## Seeded grime decals for multi-level dungeons: dark blotches projected onto
## the rock walls and floor. Albedo and roughness only, never emissive. Visual only:
## no collision and no navmesh input, so layout and walkable area are untouched.
## Placement comes from its own RNG stream, so the same seed gives the same decals.

const Builder := preload("res://scripts/dungeon/level_builder.gd")
const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")

const STREAM := "decor_decals"
const WALL_COUNT := 36
const FLOOR_COUNT := 14
## Wall decal: width, projection depth (local Y, into the wall), height.
const WALL_SIZE := Vector3(1.2, 1.6, 1.2)
const FLOOR_SIZE := Vector3(1.6, 0.6, 1.6)
## Decal origin this far out from the wall outline: the box (+-0.8 m) covers the
## whole wall surface, which lies between 0.35 m behind and 0.5 m ahead of it.
const WALL_OFFSET_M := 0.1
const TEXTURE_SIZE := 64
## Wall decals keep this far from each other (metres, spatial hash cell 3 m).
const SPACING_M := 2.5


## Returns a "Decals" node under p_builder. Uses the builder's walls and floor samples.
static func build(p_seed: int, p_builder: Builder) -> Node3D:
	var root := Node3D.new()
	root.name = "Decals"
	var rng := RngStreams.make(p_seed, STREAM)
	var texture := _texture(p_seed)
	var walls := p_builder.walls
	var taken := {}
	var placed := 0
	var attempts := 0
	var columns := walls.base.size()
	while placed < WALL_COUNT and attempts < WALL_COUNT * 12 and columns > 0:
		attempts += 1
		var k := rng.randi_range(0, columns - 1)
		var at: Vector2 = walls.base[k]
		var out: Vector2 = walls.normal[k]
		var floor_y: float = walls.floor_y[k]
		if out == Vector2.ZERO or _taken(taken, at, SPACING_M):
			continue
		_take(taken, at)
		var height := rng.randf_range(0.6, 2.6)
		var normal := Vector3(out.x, 0.0, out.y).normalized()
		var basis := _wall_basis(normal).rotated(normal, rng.randf() * TAU)
		root.add_child(_decal(texture, Transform3D(basis, Vector3(at.x, floor_y + height, at.y) + normal * WALL_OFFSET_M),
				WALL_SIZE, rng))
		placed += 1
	var samples: Array = p_builder.floor_samples(4.0)
	for i in mini(FLOOR_COUNT, samples.size()):
		var sample: Array = samples[rng.randi_range(0, samples.size() - 1)]
		var at: Vector2 = sample[0]
		var floor_y: float = sample[1]
		var basis := Basis(Vector3.UP, rng.randf() * TAU)
		root.add_child(_decal(texture, Transform3D(basis, Vector3(at.x, floor_y, at.y)), FLOOR_SIZE, rng))
	return root


static func _decal(texture: Texture2D, p_transform: Transform3D, p_size: Vector3, rng: RandomNumberGenerator) -> Decal:
	var decal := Decal.new()
	decal.name = "Grime%d" % rng.randi()
	decal.transform = p_transform
	decal.size = p_size
	decal.texture_albedo = texture
	decal.albedo_mix = rng.randf_range(0.4, 0.6)
	decal.distance_fade_enabled = true
	decal.distance_fade_begin = 10.0
	decal.distance_fade_length = 6.0
	return decal


## Local Y (the projection direction after the basis) points along the wall normal,
## so the decal projects into the wall. X and Z are horizontal.
static func _wall_basis(p_normal: Vector3) -> Basis:
	var x := Vector3.UP.cross(p_normal).normalized()
	return Basis(x, p_normal, x.cross(p_normal))


## Soft dark blotch, seeded noise inside a radial falloff. Same seed, same texture.
static func _texture(p_seed: int) -> ImageTexture:
	var noise := FastNoiseLite.new()
	noise.seed = int(RngStreams.derive(p_seed, STREAM + "_tex") & 0x7fffffff)
	noise.frequency = 0.07
	noise.fractal_octaves = 3
	var image := Image.create(TEXTURE_SIZE, TEXTURE_SIZE, false, Image.FORMAT_RGBA8)
	var centre := Vector2(TEXTURE_SIZE, TEXTURE_SIZE) * 0.5
	for y in TEXTURE_SIZE:
		for x in TEXTURE_SIZE:
			var radius := Vector2(x, y).distance_to(centre) / (TEXTURE_SIZE * 0.5)
			var n := noise.get_noise_2d(x, y) * 0.5 + 0.5
			var alpha := clampf((n - 0.35) * 2.2, 0.0, 1.0) * (1.0 - smoothstep(0.55, 1.0, radius))
			image.set_pixel(x, y, Color(0.07, 0.065, 0.06, alpha))
	return ImageTexture.create_from_image(image)


static func _taken(p_taken: Dictionary, p_at: Vector2, p_radius: float) -> bool:
	var key := Vector2i((p_at / 3.0).floor())
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			for other: Vector2 in p_taken.get(key + Vector2i(dx, dy), []):
				if other.distance_to(p_at) < p_radius:
					return true
	return false


static func _take(p_taken: Dictionary, p_at: Vector2) -> void:
	var key := Vector2i((p_at / 3.0).floor())
	if not p_taken.has(key):
		p_taken[key] = []
	(p_taken[key] as Array).append(p_at)
