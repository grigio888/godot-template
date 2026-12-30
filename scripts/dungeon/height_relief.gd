extends RefCounted
## Ridged, domain-warped height field for rough floors and ceilings. Two warp
## fields offset the sample point by up to warp_m, then a ridged transform
## (1 - |noise|) gives sharp crests. value() is in [-1, 1]. Built from its own
## stream seed, so it never shares state with layout, waves, loot or walls.

const RngStreams := preload("res://scripts/dungeon/rng_streams.gd")

var _warp_x: FastNoiseLite
var _warp_y: FastNoiseLite
var _ridge: FastNoiseLite
var _warp_m: float


func _init(p_seed: int, p_stream: String, p_frequency: float, p_warp_m: float) -> void:
	var rng := RngStreams.make(p_seed, p_stream)
	_warp_x = _noise(rng.randi(), p_frequency)
	_warp_y = _noise(rng.randi(), p_frequency)
	_ridge = _noise(rng.randi(), p_frequency)
	_warp_m = p_warp_m


func value(p_at: Vector2) -> float:
	var warp := Vector2(_warp_x.get_noise_2d(p_at.x, p_at.y), _warp_y.get_noise_2d(p_at.x, p_at.y))
	var at := p_at + warp * _warp_m
	return 2.0 * (1.0 - absf(_ridge.get_noise_2d(at.x, at.y))) - 1.0


static func _noise(p_seed: int, p_frequency: float) -> FastNoiseLite:
	var noise := FastNoiseLite.new()
	noise.seed = p_seed & 0x7fffffff
	noise.frequency = p_frequency
	noise.fractal_type = FastNoiseLite.FRACTAL_NONE
	return noise
