shader_type spatial;
render_mode unshaded, cull_back;

// Display-referred Cycles radiance for ordinary static surfaces. The tabletop
// keeps its separate grazing sheen shader; the room only needs an atlas sample.
uniform sampler2D radiance_atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;

void fragment() {
	ALBEDO = texture(radiance_atlas, UV2).rgb;
}
