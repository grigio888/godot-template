extends RefCounted
## Named, independent RNG streams derived from (seed, stream name).
## SHA-256 keeps the derivation stable and independent of engine hash().
## Never touches the global RNG.


static func derive(p_seed: int, p_stream: String) -> int:
	var digest: PackedByteArray = ("%d:%s" % [p_seed, p_stream]).sha256_buffer()
	return digest.decode_s64(0)


static func make(p_seed: int, p_stream: String) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = derive(p_seed, p_stream)
	return rng


## Fisher-Yates in place (Array.shuffle() would use the global RNG).
static func shuffle(p_array: Array, p_rng: RandomNumberGenerator) -> void:
	for i in range(p_array.size() - 1, 0, -1):
		var j := p_rng.randi_range(0, i)
		var tmp: Variant = p_array[i]
		p_array[i] = p_array[j]
		p_array[j] = tmp
