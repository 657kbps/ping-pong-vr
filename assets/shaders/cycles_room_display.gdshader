shader_type spatial;
render_mode unshaded, cull_back;

// Blender Cycles radiance with Blender's AgX Medium High Contrast look baked
// into sRGB. The environment must use linear tonemapping at exposure 1.
uniform sampler2D radiance_atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float table_sheen = 0.0;
// White tabletop lines are drawn procedurally in UV space. This keeps them
// sharp at every distance without adding geometry or a second texture.
uniform bool tabletop_lines = false;
uniform vec2 tabletop_size = vec2(2.7356, 1.5206);
uniform float tabletop_border_width = 0.020;
uniform float tabletop_center_width = 0.003;
uniform vec3 tabletop_line_color : source_color = vec3(0.79, 0.76, 0.74);
// The tabletop shell is a solid tournament-blue material in the source model.
// Its beveled side faces collapse to tiny atlas islands, so keep a
// display-referred shell colour calibrated against the AgX atlas instead of
// letting filtering turn those edges grey or black. `source_color` is
// essential: the Compatibility renderer used on PICO keeps fragment colours
// in display space, while the Mobile renderer expects linear values. A plain
// vec3 bypasses that conversion and renders almost black on PICO.
uniform vec3 surface_color : source_color = vec3(0.082, 0.349, 0.545);
uniform bool use_surface_color = false;
// Compatibility renders and outputs in display space; Mobile keeps fragment
// values linear and converts at the end. The sheen addend is authored in
// linear light, so convert around it when running on Compatibility.
uniform bool display_pipeline = false;
varying vec3 object_normal;


vec3 srgb_to_linear(vec3 c) {
	vec3 low = c / 12.92;
	vec3 high = pow((c + vec3(0.055)) / 1.055, vec3(2.4));
	return mix(low, high, step(vec3(0.04045), c));
}


vec3 linear_to_srgb(vec3 c) {
	vec3 low = c * 12.92;
	vec3 high = 1.055 * pow(max(c, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055;
	return mix(low, high, step(vec3(0.0031308), c));
}

void fragment() {
	vec3 baked;
	if (use_surface_color) {
		float down = clamp(-normalize(object_normal).y, 0.0, 1.0);
		baked = surface_color * mix(1.0, 0.2, down);
	} else {
		baked = texture(radiance_atlas, UV2).rgb;
	}
	// A ceiling/daylight reflection increases toward a grazing table view.
	float grazing = 1.0 - clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
	// Use a steeper Fresnel-like falloff so the reflection only appears at
	// genuinely grazing angles instead of washing out the whole tabletop.
	float grazing2 = grazing * grazing;
	vec3 sheen = vec3(0.65, 0.61, 0.53) * table_sheen * grazing2 * grazing2;
	if (display_pipeline) {
		baked = linear_to_srgb(clamp(srgb_to_linear(baked) + sheen, vec3(0.0), vec3(1.0)));
	} else {
		baked = min(baked + sheen, vec3(1.0));
	}
	if (tabletop_lines) {
		// Use UV derivatives (not fwidth of an abs() distance). At the exact
		// centre line the derivative of abs(UV.y - 0.5) collapses to zero,
		// which left the 3 mm line sub-pixel and produced heavy shimmer in VR.
		vec2 pixel_m = (abs(dFdx(UV)) + abs(dFdy(UV))) * tabletop_size;
		vec2 edge = min(UV, vec2(1.0) - UV) * tabletop_size;
		float edge_distance = min(edge.x, edge.y);
		float edge_px = max(edge.x < edge.y ? pixel_m.x : pixel_m.y, 0.000001);
		float border = 1.0 - smoothstep(tabletop_border_width - edge_px * 0.5,
				tabletop_border_width + edge_px * 0.5, edge_distance);
		float center_distance = abs(UV.y - 0.5) * tabletop_size.y;
		float center_px = max(pixel_m.y, 0.000001);
		// Keep the centre line at its physical width. A screen-space minimum
		// width makes the far end wider in world space than the near end,
		// which reads as a line that grows with distance in VR. Let the pixel
		// footprint only provide antialiasing around the true 3 mm width.
		float center_half = tabletop_center_width * 0.5;
		float center_aa = center_px * 0.5;
		float center = 1.0 - smoothstep(center_half - center_aa,
				center_half + center_aa, center_distance);
		baked = mix(baked, tabletop_line_color, max(border, center));
	}
	ALBEDO = baked;
}
