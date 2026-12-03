shader_type spatial;

// Flat, unshaded rounded rectangle for the VR menu. A quad is clipped to a
// rounded-rectangle SDF so panels and buttons stay perfectly flat (no bevel or
// extrusion) while keeping the soft corners of the Meta Horizon OS UI set.
// UI surfaces are coplanar; render_priority alone decides their paint order.
// Transparent sorting is intentional: it avoids relying on physical depth
// offsets, which would make the panel visibly float when seen from an angle.
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix;

uniform vec2 rect_size = vec2(1.0, 1.0);
uniform float radius = 0.016;
uniform vec4 color : source_color = vec4(1.0);

void fragment() {
	vec2 half_size = rect_size * 0.5;
	vec2 corner = max(vec2(0.0), half_size - vec2(min(radius, min(half_size.x, half_size.y))));
	vec2 point = abs((UV - vec2(0.5)) * rect_size);
	float distance = length(max(point - corner, vec2(0.0))) - min(radius, min(half_size.x, half_size.y));
	if (distance > 0.0) {
		discard;
	}
	ALBEDO = color.rgb;
	ALPHA = 1.0;
}
