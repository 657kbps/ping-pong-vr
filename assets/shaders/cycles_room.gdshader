shader_type spatial;
render_mode unshaded, cull_back;

// The atlas contains Cycles' full outgoing static radiance, in scene-linear
// Rec.709. Do not multiply by albedo or apply live lighting a second time.
uniform sampler2D radiance_atlas : filter_linear_mipmap_anisotropic, repeat_disable;

void fragment() {
	ALBEDO = max(texture(radiance_atlas, UV2).rgb, vec3(0.0));
}
