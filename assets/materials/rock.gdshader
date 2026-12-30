shader_type spatial;
render_mode cull_back, depth_draw_opaque, diffuse_burley, specular_schlick_ggx;

#include "res://assets/materials/rock_common.gdshaderinc"

// Demo rock albedo and normal (roughness in the normal alpha is not used),
// projected in world space so rocks and walls share one texel density.
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 albedo_tint : source_color = vec4(0.53, 0.5, 0.48, 1.0);
uniform float uv_scale = 0.25;
uniform float tri_sharpness = 4.0;
uniform float normal_strength = 0.8;
// Fill on faces turned away from a light (fraction of a face-on lit surface).
// Without it, rock seen from its unlit side is pure black under a lone light
// and reads as a hole. It is part of the light's own contribution: nothing
// beyond the light's range, nothing with the light out, no emission.
uniform float backlight_strength : hint_range(0.0, 1.0) = 0.6;
// Low-frequency colour breakup (metres) and fine speckle breakup.
uniform float macro_scale = 0.35;
uniform float detail_scale = 2.2;
uniform float breakup_strength = 0.22;
// Wall-foot moisture: darker, glossier stone near the floor.
uniform float wet_height_m = 1.2;
uniform float wet_strength = 0.4;
// Near-camera pixel dither (0 disables). Matches the old distance fade.
uniform float fade_begin = 0.0;
uniform float fade_end = 0.0;
// Surface imperfections: grime and streaks that collect in the crevices
// (albedo darkening and roughness rise). 0 disables.
uniform float grime_strength = 0.3;
// Animated normals: a slowly running film on the wet band, scrolled down the
// wall. Strength 0 disables. Speed in normal-map repeats per second.
uniform float flow_normal_strength = 0.25;
uniform float flow_speed = 0.035;
// Parallax occlusion (higher quality tiers only; the low tier sets pom_enabled
// false). The height is the albedo alpha channel, which is UNVERIFIED for
// rock023_alb_ht.png: if it is opaque, POM is a no-op. Depth is in metres of
// relief; layers go from grazing (max) to head-on (min).
uniform bool pom_enabled = false;
uniform float pom_depth_m = 0.04;
uniform int pom_min_layers = 4;
uniform int pom_max_layers = 12;

// Height of the floor under this surface, so upper floors get a wet foot too:
// from UV2.x on the wall meshes, from the instance custom data on rocks.
varying float floor_height;

void vertex() {
	floor_height = INSTANCE_CUSTOM.y > 0.5 ? INSTANCE_CUSTOM.x : UV2.x;
}

// Ray-marches the albedo alpha along shift (uv units for the full relief) and
// returns the uv where the ray meets the surface.
vec2 pom_march(vec2 uv, vec2 shift, int layers) {
	float layer = 1.0 / float(layers);
	vec2 step_uv = shift * layer;
	vec2 p = uv;
	float depth = 0.0;
	float surface = 1.0 - textureLod(albedo_tex, p, 0.0).a;
	for (int i = 0; i < 12; i++) {
		if (i >= layers || depth >= surface) {
			break;
		}
		p += step_uv;
		depth += layer;
		surface = 1.0 - textureLod(albedo_tex, p, 0.0).a;
	}
	return p;
}

void fragment() {
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 wn = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);

	if (fade_end > 0.0) {
		float d = distance(wp, CAMERA_POSITION_WORLD);
		float keep = smoothstep(fade_begin, fade_end, d);
		float dither = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
		if (keep < dither) {
			discard;
		}
	}

	vec3 w = rock_tri_weights(wn, tri_sharpness);
	vec2 ux = wp.zy * uv_scale;
	vec2 uy = wp.xz * uv_scale;
	vec2 uz = wp.xy * uv_scale;

	// Parallax occlusion on the dominant projection only: the other projections
	// carry at most half the weight there, so the seam stays hidden.
	if (pom_enabled) {
		vec3 view = normalize(wp - CAMERA_POSITION_WORLD);
		if (w.y >= w.x && w.y >= w.z && w.y > 0.5) {
			int layers = int(mix(float(pom_min_layers), float(pom_max_layers), 1.0 - abs(view.y)));
			uy = pom_march(uy, view.xz / max(abs(view.y), 0.2) * pom_depth_m * uv_scale, layers);
		} else if (w.x >= w.z && w.x > 0.5) {
			int layers = int(mix(float(pom_min_layers), float(pom_max_layers), 1.0 - abs(view.x)));
			ux = pom_march(ux, view.zy / max(abs(view.x), 0.2) * pom_depth_m * uv_scale, layers);
		} else if (w.z > 0.5) {
			int layers = int(mix(float(pom_min_layers), float(pom_max_layers), 1.0 - abs(view.z)));
			uz = pom_march(uz, view.xy / max(abs(view.z), 0.2) * pom_depth_m * uv_scale, layers);
		}
	}

	vec3 alb = texture(albedo_tex, ux).rgb * w.x
			+ texture(albedo_tex, uy).rgb * w.y
			+ texture(albedo_tex, uz).rgb * w.z;

	// Tangent-space normals from each projection, mapped to world axes with
	// the face sign, then blended as a perturbation of the geometric normal.
	vec3 tx = texture(normal_tex, ux).xyz * 2.0 - 1.0;
	vec3 ty = texture(normal_tex, uy).xyz * 2.0 - 1.0;
	vec3 tz = texture(normal_tex, uz).xyz * 2.0 - 1.0;
	vec3 sx = vec3(sign(wn.x), 0.0, 0.0);
	vec3 sy = vec3(0.0, sign(wn.y), 0.0);
	vec3 sz = vec3(0.0, 0.0, sign(wn.z));
	vec3 pert_x = vec3(tx.z * sign(wn.x), tx.y, tx.x);
	vec3 pert_y = vec3(ty.x, ty.z * sign(wn.y), ty.y);
	vec3 pert_z = vec3(tz.x, tz.y, tz.z * sign(wn.z));
	vec3 base = sx * w.x + sy * w.y + sz * w.z;
	vec3 perturb = pert_x * w.x + pert_y * w.y + pert_z * w.z;
	vec3 world_n = normalize(wn + (perturb - base) * normal_strength);

	// Breakup and wetness, all from the shared world-space field.
	float macro = rock_fbm(wp * macro_scale);
	float detail = rock_vnoise(wp * detail_scale);
	float wall = 1.0 - abs(wn.y);
	float wet = wall * smoothstep(wet_height_m, 0.1, wp.y - floor_height) * smoothstep(0.35, 0.7, macro) * wet_strength;
	float wet_mask = clamp(wet / max(wet_strength, 1e-4), 0.0, 1.0);

	// Animated normals on the wet band: one normal-map sample from the dominant
	// wall projection, scrolled down the wall, perturbing the shading normal.
	// Sampled unconditionally (not inside a per-pixel branch) so mip derivatives stay valid.
	float flow = TIME * flow_speed;
	vec2 fuv = (w.x > w.z ? ux : uz) * 1.6 + vec2(0.0, -flow);
	vec3 fn = texture(normal_tex, fuv).xyz * 2.0 - 1.0;
	vec3 flow_pert = w.x > w.z
			? vec3(fn.z * sign(wn.x), fn.y, fn.x)
			: vec3(fn.x, fn.y, fn.z * sign(wn.z));
	world_n = normalize(world_n + flow_pert * flow_normal_strength * wet_mask);

	// Grime and streaks: darker, rougher where the macro field sits in a cavity.
	float streak = rock_vnoise(wp * vec3(9.0, 1.5, 9.0));
	float grime = grime_strength * smoothstep(0.45, 0.85, macro) * (0.5 + 0.5 * smoothstep(0.55, 0.9, streak));
	grime *= 1.0 - 0.5 * smoothstep(0.5, 1.0, wn.y);

	alb *= mix(1.0 - breakup_strength, 1.0 + 0.5 * breakup_strength, macro);
	alb *= mix(0.92, 1.06, detail);
	alb *= mix(1.0, 0.7, wet);
	alb *= mix(1.0, 1.06, smoothstep(0.5, 1.0, wn.y) * macro);
	alb *= mix(1.0, 0.6, grime);

	ALBEDO = alb * albedo_tint.rgb;
	BACKLIGHT = vec3(backlight_strength);
	ROUGHNESS = clamp(mix(0.93, 0.62, wet) + (detail - 0.5) * 0.12 + grime * 0.2, 0.3, 1.0);
	SPECULAR = 0.4;
	// Cavity: crevices are darker through baked-looking occlusion without an atlas.
	AO = mix(0.6, 1.0, rock_vnoise(wp * 2.4));
	AO_LIGHT_AFFECT = 0.6;
	NORMAL = normalize(mat3(VIEW_MATRIX) * world_n);
}
