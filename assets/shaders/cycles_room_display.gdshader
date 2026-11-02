shader_type spatial;
render_mode unshaded, cull_back;

// Blender Cycles radiance with Blender's AgX Medium High Contrast look baked
// into sRGB. The environment must use linear tonemapping at exposure 1.
uniform sampler2D radiance_atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float table_sheen = 0.0;

void fragment() {
	vec3 baked = texture(radiance_atlas, UV2).rgb;
	// A broad ceiling reflection increases toward a grazing table view.
	float grazing = 1.0 - clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
	ALBEDO = min(baked + vec3(0.65, 0.61, 0.53) * table_sheen * grazing * grazing, vec3(1.0));
}
