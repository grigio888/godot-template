shader_type spatial;
render_mode cull_back, depth_draw_opaque;

// PROTOTYPE, isolated benchmark only. VAT playback for the far-band enemy.
// Mirrors an ORMMaterial3D character setup (albedo, normal, ORM, rim, AO 0.6)
// and keeps Godot's built-in lighting, so every OmniLight3D/SpotLight3D acts normally.
// Per-instance custom data (MultiMesh use_custom_data):
//   r = texture row of the previous clip (held during the blend)
//   g = texture row of the current clip
//   b = blend weight from r to g, 0..1
// Tangents are approximated in vertex() from the rest frame.

uniform sampler2D vat_pos : filter_nearest, repeat_disable;
uniform sampler2D vat_nrm : filter_nearest, repeat_disable;
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D orm_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap, repeat_enable;
uniform float ao_light_affect = 0.6;
uniform float rim_amount = 1.0; // ORMMaterial3D default rim

void vertex() {
	int ra = int(INSTANCE_CUSTOM.r + 0.5);
	int rb = int(INSTANCE_CUSTOM.g + 0.5);
	float w = clamp(INSTANCE_CUSTOM.b, 0.0, 1.0);
	vec3 pa = texelFetch(vat_pos, ivec2(VERTEX_ID, ra), 0).xyz;
	vec3 pb = texelFetch(vat_pos, ivec2(VERTEX_ID, rb), 0).xyz;
	vec3 na = texelFetch(vat_nrm, ivec2(VERTEX_ID, ra), 0).xyz * 2.0 - 1.0;
	vec3 nb = texelFetch(vat_nrm, ivec2(VERTEX_ID, rb), 0).xyz * 2.0 - 1.0;
	VERTEX = mix(pa, pb, w);
	vec3 posed = normalize(mix(na, nb, w));
	// Tangents are not baked: swing the rest tangent frame by the rest-to-posed
	// normal rotation (twist about the normal is lost).
	vec3 axis = cross(NORMAL, posed);
	float c = dot(NORMAL, posed);
	if (c > -0.999) {
		TANGENT += cross(axis, TANGENT) + cross(axis, cross(axis, TANGENT)) / (1.0 + c);
		BINORMAL += cross(axis, BINORMAL) + cross(axis, cross(axis, BINORMAL)) / (1.0 + c);
	}
	NORMAL = posed;
}

void fragment() {
	ALBEDO = texture(albedo_tex, UV).rgb;
	vec3 orm = texture(orm_tex, UV).rgb;
	AO = orm.r;
	AO_LIGHT_AFFECT = ao_light_affect;
	ROUGHNESS = orm.g;
	METALLIC = orm.b;
	NORMAL_MAP = texture(normal_tex, UV).rgb;
	RIM = rim_amount;
	RIM_TINT = 0.5;
}
