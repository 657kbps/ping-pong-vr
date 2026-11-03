class_name SoftNet
extends Node3D

# Single signed, smooth local bow coupled to the existing dead-net contact law.
# Compatibility samples remain 21x7; they are not independent particles.
# One critically damped depth mode cannot generate travelling/alternating lobes.

const NET_WIDTH := 1.8
const NET_HEIGHT := GameConstants.NET_HEIGHT
const NET_BOTTOM := GameConstants.TABLE_TOP + 0.0005
const COLUMNS := 20
const ROWS := 6

const NET_MASS := 0.024
const MAX_DISPLACEMENT := 0.17
# Sleep only after sub-nanometre motion has remained quiet for 0.75 seconds.
# Contacts continue to be checked at the full physics cadence while sleeping.
const SLEEP_MAX_STEP := 1.0e-9
const SLEEP_MAX_SPEED := 1.0e-7
const SLEEP_SETTLE_TIME := 0.75

@export var sleep_enabled := true
var _sleeping := false
var _quiet_time := 0.0
var _sleep_transform := Transform3D.IDENTITY
var _sleep_rest_positions := PackedVector3Array()
var _sleep_physics_hz := 0
var _visual_dirty := true
var _visual_transform_valid := false
var _last_visual_transform := Transform3D.IDENTITY
var _visual_from_world := Transform3D.IDENTITY
var _last_mesh_transforms: Array[Transform3D] = []
var _displacement_shaders: Dictionary = {}
var _net_cull_safe := PackedByteArray()
var _render_vertex_lighting := true
var _render_guarded_culling := true

const CONTACT_COOLDOWN_MS := 90
const DISPLACEMENT_TEXTURE_RANGE := MAX_DISPLACEMENT
const PADDLE_CONTACT_RADIUS := 0.082

const NET_DEFORMATION_MESH := preload("res://scripts/net_deformation_mesh.gd")
const NET_SOURCE_CULLING := preload("res://scripts/static_mesh_culling.gd")
const DISPLACEMENT_SHADER := """
shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform sampler2D disp_tex : filter_linear, repeat_disable;
uniform vec3 net_origin = vec3(0.0, 0.7605, -0.9);
uniform mat4 net_from_mesh = mat4(1.0);
uniform mat4 mesh_from_net = mat4(1.0);
uniform vec2 net_size = vec2(1.8, 0.1525);
uniform vec2 disp_grid_size = vec2(21.0, 7.0);
uniform float disp_range = 0.17;
uniform vec3 albedo_color : source_color = vec3(0.04, 0.045, 0.055);
uniform float roughness_value = 0.52;
uniform float metallic_value = 0.0;

void vertex() {
	vec3 net_pos = (net_from_mesh * vec4(VERTEX, 1.0)).xyz;
	vec2 net_uv = vec2(
			(net_pos.z - net_origin.z) / net_size.x,
			(net_pos.y - net_origin.y) / net_size.y);
	// Displacement is stored as an unsigned 8-bit RGB offset so every mobile
	// renderer path can sample it.  Decode to +/- disp_range metres.
	// Particle samples belong at texel centres, including both anchored edges.
	vec2 tex_uv = (clamp(net_uv, vec2(0.0), vec2(1.0)) * (disp_grid_size - vec2(1.0)) + vec2(0.5)) / disp_grid_size;
	vec3 encoded = texture(disp_tex, tex_uv).rgb;
	vec3 disp = (encoded - vec3(0.5)) * (2.0 * disp_range);
	VERTEX += (mesh_from_net * vec4(disp, 0.0)).xyz;
}

void fragment() {
	ALBEDO = albedo_color;
	ROUGHNESS = roughness_value;
	METALLIC = metallic_value;
}
"""

# Particle arrays are compatibility/debug views. Reading one enables mirroring
# for this instance; production keeps all particle state inside RustSoftNet.
var _native_net: Variant = null
var _debug_arrays := false
var _script_positions := PackedVector3Array()
var _script_previous := PackedVector3Array()
var _script_velocities := PackedVector3Array()
var _script_rest_positions := PackedVector3Array()
var _script_inverse_mass := PackedFloat32Array()
@warning_ignore("unused_private_class_variable")
var _positions: PackedVector3Array:
	get:
		_enable_debug_mirror()
		return _script_positions
	set(value):
		_enable_debug_mirror()
		_script_positions = value
@warning_ignore("unused_private_class_variable")
var _previous: PackedVector3Array:
	get:
		_enable_debug_mirror()
		return _script_previous
	set(value):
		_enable_debug_mirror()
		_script_previous = value
@warning_ignore("unused_private_class_variable")
var _velocities: PackedVector3Array:
	get:
		_enable_debug_mirror()
		return _script_velocities
	set(value):
		_enable_debug_mirror()
		_script_velocities = value
@warning_ignore("unused_private_class_variable")
var _rest_positions: PackedVector3Array:
	get:
		_enable_debug_mirror()
		return _script_rest_positions
	set(value):
		_enable_debug_mirror()
		_script_rest_positions = value
@warning_ignore("unused_private_class_variable")
var _inverse_mass: PackedFloat32Array:
	get:
		_enable_debug_mirror()
		return _script_inverse_mass
	set(value):
		_enable_debug_mirror()
		_script_inverse_mass = value

var _displacement_image: Image
var _displacement_texture: ImageTexture
var _last_displacement_data := PackedByteArray()
var _net_materials: Array[ShaderMaterial] = []
var _net_meshes: Array[MeshInstance3D] = []
var _paddles: Array = []
var _last_net_hit_frame: Dictionary = {}
var _contact_samples := 0
var _contact_events := 0
var _texture_updates := 0
var _visual_vertex_count := 0
var _visual_triangle_count := 0


# A coarse diagnostic read; never enables the compatibility particle mirror.
# Telemetry calls this only for accepted contact episodes (90ms cooldown).
func diagnostic_snapshot() -> Dictionary:
	var positions: PackedVector3Array = _native_net.positions()
	var rest: PackedVector3Array = _native_net.rest_positions()
	var max_displacement := 0.0
	var max_depth := 0.0
	for i in range(positions.size()):
		var displacement := positions[i] - rest[i]
		max_displacement = maxf(max_displacement, displacement.length())
		max_depth = maxf(max_depth, absf(displacement.x))
	var texture_depth := 0.0
	for i in range(0, _last_displacement_data.size(), 4):
		texture_depth = maxf(texture_depth, absf((float(_last_displacement_data[i]) / 255.0 - 0.5) * 2.0 * DISPLACEMENT_TEXTURE_RANGE))
	return {"backend": "rust", "sleeping": _sleeping,
		"contact_samples": _contact_samples, "contact_events": _contact_events,
		"max_particle_displacement_m": max_displacement, "max_particle_depth_m": max_depth,
		"uploaded_texture_depth_m": texture_depth, "texture_dirty": _visual_dirty,
		"texture_updates": _texture_updates, "mesh_count": _net_meshes.size(),
		"mesh_vertices": _visual_vertex_count, "mesh_triangles": _visual_triangle_count,
		"quantization_step_m": 2.0 * DISPLACEMENT_TEXTURE_RANGE / 255.0}


func _ready() -> void:
	add_to_group("soft_net")
	_build_particle_grid()
	_build_displacement_texture()
	_install_net_visuals()


func _enable_debug_mirror() -> void:
	assert(_native_net != null, "RustSoftNet is required; the GDScript net solver has been removed.")
	if not _debug_arrays:
		_debug_arrays = true
		_sync_debug_from_native()


func _sync_debug_to_native() -> void:
	if _debug_arrays:
		_native_net.import_state(_script_positions, _script_previous, _script_velocities,
				_script_rest_positions, _script_inverse_mass)


func _sync_debug_from_native() -> void:
	if not _debug_arrays:
		return
	_script_positions = _native_net.positions()
	_script_previous = _native_net.previous()
	_script_velocities = _native_net.velocities()
	_script_rest_positions = _native_net.rest_positions()
	_script_inverse_mass = _native_net.inverse_mass()


# The ball bridge borrows this core directly for every <=1ms substep. No arrays
# or per-substep dictionaries cross GDScript in that integration path.
func native_solver() -> Variant:
	_sync_debug_to_native()
	_native_net.set_support_transform(_support_transform())
	return _native_net


func prepare_native_ball(previous: Vector3, current: Vector3) -> void:
	if not _sleeping:
		return
	var inverse := _support_transform().affine_inverse()
	_prepare_local_ball(inverse * previous, inverse * current)


func _prepare_local_ball(a: Vector3, b: Vector3) -> void:
	if not _sleeping:
		return
	var reach := GameConstants.BALL_RADIUS + 0.056
	if maxf(a.y, b.y) + reach < NET_BOTTOM or minf(a.y, b.y) - reach > NET_BOTTOM + NET_HEIGHT \
			or minf(a.z, b.z) > NET_WIDTH * 0.5 + reach or maxf(a.z, b.z) < -NET_WIDTH * 0.5 - reach:
		return
	if minf(absf(a.x), absf(b.x)) < MAX_DISPLACEMENT + reach or a.x * b.x <= 0.0:
		wake()


func consume_native_contact(ball: Node, point: Vector3, speed: float) -> void:
	wake()
	_sync_debug_from_native()
	_emit_net_touch(ball, point, speed)


func wake() -> void:
	_sleeping = false
	_quiet_time = 0.0
	_visual_dirty = true


func _support_transform() -> Transform3D:
	return global_transform if is_inside_tree() else transform


func _physics_process(_delta: float) -> void:
	if _sleeping:
		if not sleep_enabled or _sleep_physics_hz != Engine.physics_ticks_per_second \
				or _sleep_transform != _support_transform() or _sleep_rest_positions != _script_rest_positions:
			wake()
		else:
			_handle_paddle_contacts()
			return
	_visual_dirty = true
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	_sync_debug_to_native()
	_native_net.set_support_transform(_support_transform())
	var native_metrics: Vector2 = _native_net.step(step)
	_sync_debug_from_native()
	_handle_paddle_contacts()
	_update_sleep_state(step, native_metrics.x, native_metrics.y)


func _update_sleep_state(step: float, max_step_squared: float, max_speed_squared: float) -> void:
	if sleep_enabled and max_step_squared <= SLEEP_MAX_STEP * SLEEP_MAX_STEP \
			and max_speed_squared <= SLEEP_MAX_SPEED * SLEEP_MAX_SPEED:
		_quiet_time += step
		if _quiet_time >= SLEEP_SETTLE_TIME:
			_sleeping = true
			_sleep_transform = _support_transform()
			_sleep_rest_positions = _script_rest_positions.duplicate()
			_sleep_physics_hz = Engine.physics_ticks_per_second
	else:
		_quiet_time = 0.0


func _process(_delta: float) -> void:
	if _displacement_texture == null:
		return
	if _visual_dirty:
		_update_displacement_texture()
	var support := _support_transform()
	var support_changed := not _visual_transform_valid or support != _last_visual_transform
	if support_changed:
		_visual_from_world = support.affine_inverse()
		_last_visual_transform = support
	for i in range(_net_meshes.size()):
		var mesh_transform := _net_meshes[i].global_transform
		if support_changed or mesh_transform != _last_mesh_transforms[i]:
			var net_from_mesh := _visual_from_world * mesh_transform
			_net_materials[i].set_shader_parameter("net_from_mesh", net_from_mesh)
			_net_materials[i].set_shader_parameter("mesh_from_net", net_from_mesh.affine_inverse())
			_last_mesh_transforms[i] = mesh_transform
	_visual_transform_valid = true


func _build_particle_grid() -> void:
	# Clear every cache on rebuild; tests and scene resets may call this twice.
	_native_net = null
	_debug_arrays = false
	_last_net_hit_frame.clear()
	_contact_samples = 0
	_contact_events = 0
	_texture_updates = 0
	_sleep_rest_positions.clear()
	wake()
	var count := (COLUMNS + 1) * (ROWS + 1)
	_script_positions.resize(count)
	_script_previous.resize(count)
	_script_velocities.resize(count)
	_script_rest_positions.resize(count)
	_script_inverse_mass.resize(count)

	var particle_mass := NET_MASS / float(count)
	for row in range(ROWS + 1):
		for column in range(COLUMNS + 1):
			var index := _grid_index(column, row)
			var y := NET_BOTTOM + NET_HEIGHT * float(row) / float(ROWS)
			var z := (float(column) / float(COLUMNS) - 0.5) * NET_WIDTH
			var particle_position := Vector3(0.0, y, z)
			_script_positions[index] = particle_position
			_script_previous[index] = particle_position
			_script_rest_positions[index] = particle_position
			_script_velocities[index] = Vector3.ZERO
			# Side bindings are tied to the posts along their full height.
			var anchored := column == 0 or column == COLUMNS
			_script_inverse_mass[index] = 0.0 if anchored else 1.0 / particle_mass

	if not NativePhysics.available() or not ClassDB.class_exists("RustSoftNet"):
		push_error("RustSoftNet is required; the GDScript cloth solver has been removed.")
		return
	_native_net = ClassDB.instantiate("RustSoftNet")
	if _native_net == null:
		push_error("RustSoftNet failed to instantiate.")
		return
	_native_net.import_state(_script_positions, _script_previous, _script_velocities,
			_script_rest_positions, _script_inverse_mass)
	_native_net.set_support_transform(_support_transform())


func _grid_index(column: int, row: int) -> int:
	return row * (COLUMNS + 1) + column


func _build_displacement_texture() -> void:
	_displacement_image = Image.create(COLUMNS + 1, ROWS + 1, false, Image.FORMAT_RGBA8)
	_displacement_image.fill(Color(0.5, 0.5, 0.5, 1.0))
	_displacement_texture = ImageTexture.create_from_image(_displacement_image)
	_last_displacement_data = _displacement_image.get_data()


func _update_displacement_texture() -> void:
	_sync_debug_to_native()
	var native_data: PackedByteArray = _native_net.displacement_bytes()
	if native_data != _last_displacement_data:
		_displacement_image.set_data(COLUMNS + 1, ROWS + 1, false, Image.FORMAT_RGBA8, native_data)
		_displacement_texture.update(_displacement_image)
		_texture_updates += 1
		_last_displacement_data = native_data
	_visual_dirty = false


func _install_net_visuals() -> void:
	var table_root := get_parent()
	var model := table_root.get_node_or_null("TableModel") as Node3D
	if model == null:
		model = table_root.find_child("TableTennisTable_ROOT", true, false) as Node3D
	if model == null:
		push_warning("SoftNet: ping_pong_table.glb instance not found")
		return

	_net_materials.clear()
	_net_cull_safe.clear()
	_net_meshes.clear()
	_last_mesh_transforms.clear()
	_visual_vertex_count = 0
	_visual_triangle_count = 0
	_visual_transform_valid = false
	var cord := [Color(0.035, 0.040, 0.048), 0.48]
	var tape := [Color(0.90, 0.92, 0.94), 0.34]
	var band := [Color(0.045, 0.050, 0.060), 0.55]
	var mesh_materials := {
		"Net_Vertical_Cords": cord,
		"Net_Horizontal_Cords": cord,
		"Net_Bottom_Band": band,
		"Net_Top_Tape": tape,
		"Net_Side_Binding_Far": band,
		"Net_Side_Binding_Near": band,
	}
	for mesh_name in mesh_materials:
		var mesh_instance := model.find_child(mesh_name, true, false) as MeshInstance3D
		if mesh_instance == null:
			push_warning("SoftNet: missing net mesh %s" % mesh_name)
			continue
		# Classify the authored source before adding axial rings. Displacement is
		# X-only shear, with Jacobian determinant one, so it keeps orientation.
		if not mesh_instance.has_meta("net_source_mesh"):
			mesh_instance.set_meta("net_source_mesh", mesh_instance.mesh)
		var source: Mesh = mesh_instance.get_meta("net_source_mesh")
		var cull_safe := NET_SOURCE_CULLING.can_cull_back(source)
		_net_cull_safe.append(1 if cull_safe else 0)
		mesh_instance.set_meta("net_backface_culling_safe", cull_safe)
		mesh_instance.set_meta("net_backface_culling", cull_safe and _render_guarded_culling)
		var local_to_net := _support_transform().affine_inverse() * mesh_instance.global_transform
		# The side bindings are tied to posts and never deform.
		if mesh_name not in ["Net_Side_Binding_Far", "Net_Side_Binding_Near"]:
			mesh_instance.mesh = NET_DEFORMATION_MESH.prepare(mesh_instance.mesh, local_to_net,
					Vector2(NET_WIDTH / COLUMNS, NET_HEIGHT * 2.0), Vector2(-NET_WIDTH * 0.5, NET_BOTTOM))
		var options: Array = mesh_materials[mesh_name]
		var material := _make_net_material(options[0], options[1], 0.0, cull_safe)
		material.set_shader_parameter("net_from_mesh", local_to_net)
		material.set_shader_parameter("mesh_from_net", local_to_net.affine_inverse())
		mesh_instance.material_override = material
		_last_mesh_transforms.append(mesh_instance.global_transform)
		mesh_instance.extra_cull_margin = 0.18
		mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_net_meshes.append(mesh_instance)
		for surface in range(mesh_instance.mesh.get_surface_count()):
			var arrays := mesh_instance.mesh.surface_get_arrays(surface)
			_visual_vertex_count += arrays[Mesh.ARRAY_VERTEX].size()
			var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			var corner_count: int = indices.size() if not indices.is_empty() else arrays[Mesh.ARRAY_VERTEX].size()
			_visual_triangle_count += int(corner_count / 3.0)


# Cached variants permit same-APK device A/B without material allocation in
# the render/physics loop. false/false restores the original PBR/two-sided code.
func _net_shader(cull_safe: bool) -> Shader:
	var cull := _render_guarded_culling and cull_safe
	var key := (2 if _render_vertex_lighting else 0) + (1 if cull else 0)
	if not _displacement_shaders.has(key):
		var code := DISPLACEMENT_SHADER
		if _render_vertex_lighting:
			code = code.replace("diffuse_burley, specular_schlick_ggx", "vertex_lighting, diffuse_lambert, specular_disabled")
			code = code.replace("\n\tROUGHNESS = roughness_value;", "")
			code = code.replace("\n\tMETALLIC = metallic_value;", "")
			code = code.replace("void vertex() {", "void vertex() {\n\tROUGHNESS = roughness_value;")
		if cull:
			code = code.replace("cull_disabled", "cull_back")
		var shader := Shader.new()
		shader.code = code
		_displacement_shaders[key] = shader
	return _displacement_shaders[key]


func configure_rendering(vertex_lighting: bool, guarded_culling: bool) -> void:
	_render_vertex_lighting = vertex_lighting
	_render_guarded_culling = guarded_culling
	for i in range(_net_materials.size()):
		_net_materials[i].shader = _net_shader(_net_cull_safe[i] != 0)
		_net_meshes[i].set_meta("net_backface_culling", guarded_culling and _net_cull_safe[i] != 0)


func get_render_configuration() -> Dictionary:
	var culled := 0
	for safe in _net_cull_safe:
		culled += 1 if safe != 0 and _render_guarded_culling else 0
	return {"vertex_lighting": _render_vertex_lighting, "guarded_culling": _render_guarded_culling,
		"culled_meshes": culled, "meshes": _net_meshes.size()}


func _make_net_material(color: Color, roughness: float, metallic: float, cull_safe: bool) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = _net_shader(cull_safe)
	material.set_shader_parameter("disp_tex", _displacement_texture)
	material.set_shader_parameter("net_origin", Vector3(0.0, NET_BOTTOM, -NET_WIDTH * 0.5))
	material.set_shader_parameter("net_size", Vector2(NET_WIDTH, NET_HEIGHT))
	material.set_shader_parameter("disp_grid_size", Vector2(COLUMNS + 1, ROWS + 1))
	material.set_shader_parameter("disp_range", DISPLACEMENT_TEXTURE_RANGE)
	material.set_shader_parameter("albedo_color", color)
	material.set_shader_parameter("roughness_value", roughness)
	material.set_shader_parameter("metallic_value", metallic)
	_net_materials.append(material)
	return material


func _sample_displacement(y: float, z: float) -> Vector3:
	_sync_debug_to_native()
	return _native_net.sample_position(y, z)


func _sample_velocity(y: float, z: float) -> Vector3:
	_sync_debug_to_native()
	return _native_net.sample_velocity(y, z)


func _surface_normal(y: float, z: float, side: float) -> Vector3:
	_sync_debug_to_native()
	return _native_net.surface_normal(y, z, side)


# Standalone native-ball compatibility API. The batch Rust ball bridge borrows
# native_solver() instead, and calls consume_native_contact() once per event.
func resolve_native_ball(previous: Vector3, current: Vector3, velocity: Vector3, spin: Vector3) -> Dictionary:
	return _resolve_world_ball(previous, current, velocity, spin, GameConstants.BALL_MASS)


func _resolve_world_ball(previous: Vector3, current: Vector3, velocity: Vector3, spin: Vector3, mass: float) -> Dictionary:
	var support := _support_transform()
	var inverse := support.affine_inverse()
	var local_previous := inverse * previous
	var local_current := inverse * current
	var local_velocity := inverse.basis * velocity
	var local_spin := inverse.basis * spin
	_prepare_local_ball(local_previous, local_current)
	_sync_debug_to_native()
	var result: Dictionary = _native_net.resolve_ball(local_previous, local_current,
			local_velocity, local_spin, mass)
	_sync_debug_from_native()
	if result["touched"]:
		wake()
	result["position"] = support * (result["position"] as Vector3)
	result["velocity"] = support.basis * (result["velocity"] as Vector3)
	result["spin"] = support.basis * (result["spin"] as Vector3)
	result["contact_position"] = support * (result["contact_position"] as Vector3)
	return result


func _apply_patch_impulse(y: float, z: float, impulse: Vector3) -> void:
	wake()
	_sync_debug_to_native()
	_native_net.apply_patch_impulse(y, z, impulse)
	_sync_debug_from_native()


func _deform_patch(y: float, z: float, direction: Vector3, depth: float) -> void:
	wake()
	_sync_debug_to_native()
	_native_net.deform_patch(y, z, direction, depth)
	_sync_debug_from_native()


func _emit_net_touch(ball: Node, contact_position: Vector3, impact_speed: float) -> void:
	_contact_samples += 1
	var ball_id := ball.get_instance_id()
	var now := Engine.get_physics_frames()
	var last_frame := int(_last_net_hit_frame.get(ball_id, -1000))
	var cooldown_frames := int(ceil(float(CONTACT_COOLDOWN_MS) * 0.001
			* float(Engine.physics_ticks_per_second)))
	if now - last_frame < cooldown_frames:
		return
	_last_net_hit_frame[ball_id] = now
	_contact_events += 1
	if PhysicsTelemetry.enabled():
		var diagnostics := diagnostic_snapshot()
		diagnostics["contact_position"] = contact_position
		diagnostics["impact_speed"] = impact_speed
		PhysicsTelemetry.record("net_contact_diagnostics", diagnostics)
	if ball.has_method("notify_net_contact"):
		ball.notify_net_contact(contact_position, impact_speed)


func _handle_paddle_contacts() -> void:
	if _paddles.is_empty():
		if not is_inside_tree():
			return
		_paddles = get_tree().get_nodes_in_group("paddle")
	var support := _support_transform()
	var inverse := support.affine_inverse()
	for paddle in _paddles:
		if not is_instance_valid(paddle) or not paddle.has_method("get_blade_global_position"):
			continue
		var blade_center: Vector3 = inverse * paddle.get_blade_global_position()
		var local_linear: Vector3 = inverse.basis * paddle.linear_velocity
		var radius := PADDLE_CONTACT_RADIUS
		if blade_center.y + radius < NET_BOTTOM \
				or blade_center.y - radius > NET_BOTTOM + NET_HEIGHT \
				or absf(blade_center.z) > NET_WIDTH * 0.5 + radius:
			continue

		var surface := _sample_displacement(blade_center.y, blade_center.z)
		var offset := blade_center.x - surface.x
		var side := signf(offset)
		if absf(offset) > radius + 0.035:
			continue
		if absf(offset) < 0.0001:
			side = 1.0 if local_linear.x >= 0.0 else -1.0
		var normal := _surface_normal(blade_center.y, blade_center.z, side)
		var contact_point := support * (blade_center - normal * radius)
		var paddle_velocity := local_linear
		if paddle.has_method("get_impact_velocity"):
			paddle_velocity = inverse.basis * paddle.get_impact_velocity(contact_point)
		_sync_debug_to_native()
		var touched: bool = _native_net.paddle_contact(blade_center, paddle_velocity)
		if touched:
			wake()
			_sync_debug_from_native()
