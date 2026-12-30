// Shared world-space surface functions for rock: floor, walls, ceiling and
// rock formations all sample this same noise field at the same world scale, so
// they read as one rock mass. Everything is seedless and deterministic: the
// same world point always gives the same value. No textures are generated here.

float rock_hash(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

// Value noise in [0, 1] with a smoothstep fade.
float rock_vnoise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float n000 = rock_hash(i);
	float n100 = rock_hash(i + vec3(1.0, 0.0, 0.0));
	float n010 = rock_hash(i + vec3(0.0, 1.0, 0.0));
	float n110 = rock_hash(i + vec3(1.0, 1.0, 0.0));
	float n001 = rock_hash(i + vec3(0.0, 0.0, 1.0));
	float n101 = rock_hash(i + vec3(1.0, 0.0, 1.0));
	float n011 = rock_hash(i + vec3(0.0, 1.0, 1.0));
	float n111 = rock_hash(i + vec3(1.0, 1.0, 1.0));
	return mix(mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
			mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y), f.z);
}

// Two octaves of value noise: macro breakup of the surface.
float rock_fbm(vec3 p) {
	return 0.65 * rock_vnoise(p) + 0.35 * rock_vnoise(p * 2.07 + vec3(17.3, 5.1, 9.7));
}

// Triplanar weights from a world normal, sharpened so walls and floors
// switch projection cleanly.
vec3 rock_tri_weights(vec3 n, float sharpness) {
	vec3 w = pow(abs(n), vec3(sharpness));
	return w / (w.x + w.y + w.z);
}
