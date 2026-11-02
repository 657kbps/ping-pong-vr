shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// Captured offline by tools/bake_net_reflection.gd. No runtime scene capture.
uniform samplerCube hall_reflection : filter_linear_mipmap;
uniform vec4 silver_color : source_color = vec4(0.92, 0.93, 0.95, 1.0);
uniform float metalness : hint_range(0.0, 1.0) = 0.96;
uniform float surface_roughness : hint_range(0.02, 1.0) = 0.14;
uniform float reflection_energy : hint_range(0.0, 4.0) = 1.0;
uniform vec3 capture_position = vec3(0.0, 0.85, 0.0);
uniform vec3 room_min = vec3(-6.0, 0.0, -5.0);
uniform vec3 room_max = vec3(6.0, 3.4, 5.0);

void fragment() {
	vec3 world_position = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 world_reflection = normalize(mat3(INV_VIEW_MATRIX) * reflect(-VIEW, NORMAL));
	// Parallax correction keeps the room reflection anchored as the viewer moves.
	vec3 ray_sign = mix(vec3(-1.0), vec3(1.0), greaterThanEqual(world_reflection, vec3(0.0)));
	vec3 ray = ray_sign * max(abs(world_reflection), vec3(0.0001));
	vec3 boundary = mix(room_min, room_max, greaterThan(ray, vec3(0.0)));
	vec3 distances = (boundary - world_position) / ray;
	float distance_to_wall = min(distances.x, min(distances.y, distances.z));
	vec3 sample_direction = world_position + ray * distance_to_wall - capture_position;
	vec3 reflected_room = textureLod(hall_reflection, sample_direction, surface_roughness * 8.0).rgb;

	ALBEDO = silver_color.rgb;
	METALLIC = metalness;
	ROUGHNESS = surface_roughness;
	RADIANCE = vec4(reflected_room * reflection_energy, 1.0);
}
