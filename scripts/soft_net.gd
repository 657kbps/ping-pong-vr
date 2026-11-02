class_name SoftNet
extends Node3D

# A two-way coupled table-tennis net.
#
# The visible net is the actual cord/tape geometry from ping_pong_table.glb.
# Those meshes are displaced on the GPU from a small particle grid simulated
# here (Verlet + position-based distance constraints).  Ball and paddle
# contacts push the same particles, so the rendered net and the physical
# response come from one state instead of a purely decorative wobble.
#
# The net is held along both side bindings and by the top tape/bottom band,
# while its centre is free to bow forward.  The woven constraint network
# provides the restoring tension; the top tape and bottom band can slide
# forward in depth but stay at their regulation height.

const NET_WIDTH := 1.8
const NET_HEIGHT := GameConstants.NET_HEIGHT
const NET_BOTTOM := GameConstants.TABLE_TOP + 0.0005
const COLUMNS := 20
const ROWS := 6

const NET_MASS := 0.024
const GRAVITY_SCALE := 0.22
const DAMPING := 4.5
const MAX_PARTICLE_SPEED := 14.0
const MAX_DISPLACEMENT := 0.17
const SOLVER_ITERATIONS := 8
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

# Contact model: a table-tennis net is deliberately dead.  It absorbs most of
# the normal energy instead of trampolining the ball back onto the table.
const BALL_RESTITUTION := 0.16
const BALL_FRICTION := 0.30
const NET_PATCH_MASS := 0.018
const CONTACT_COOLDOWN_MS := 90
const DISPLACEMENT_TEXTURE_RANGE := 0.08

const PADDLE_CONTACT_RADIUS := 0.082
const PADDLE_PUSH_GAIN := 0.45

const DISPLACEMENT_SHADER := """
shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform sampler2D disp_tex : filter_linear, repeat_disable;
uniform vec3 net_origin = vec3(0.0, 0.7605, 0.0);
uniform vec2 net_size = vec2(1.8, 0.1525);
uniform float disp_range = 0.08;
uniform vec3 albedo_color : source_color = vec3(0.04, 0.045, 0.055);
uniform float roughness_value = 0.52;
uniform float metallic_value = 0.0;

void vertex() {
	vec3 world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 net_uv = vec2(
			(world_pos.z - net_origin.z) / net_size.x,
			(world_pos.y - net_origin.y) / net_size.y);
	// Displacement is stored as an unsigned 8-bit RGB offset so every mobile
	// renderer path can sample it.  Decode to +/- disp_range metres.
	vec3 encoded = texture(disp_tex, clamp(net_uv, vec2(0.0), vec2(1.0))).rgb;
	vec3 disp = (encoded - vec3(0.5)) * (2.0 * disp_range);
	VERTEX += disp;
}

void fragment() {
	ALBEDO = albedo_color;
	ROUGHNESS = roughness_value;
	METALLIC = metallic_value;
}
"""

var _positions := PackedVector3Array()
var _previous := PackedVector3Array()
var _velocities := PackedVector3Array()
var _rest_positions := PackedVector3Array()
var _inverse_mass := PackedFloat32Array()

var _constraint_a := PackedInt32Array()
var _constraint_b := PackedInt32Array()
var _constraint_rest := PackedFloat32Array()
var _constraint_stiffness := PackedFloat32Array()
# Masses and boundary membership are fixed after grid construction. Keep the
# shares at float64 precision, matching the original per-step divisions.
var _constraint_first_share := PackedFloat64Array()
var _constraint_second_share := PackedFloat64Array()
var _active_constraints := PackedInt32Array()
var _boundary_indices := PackedInt32Array()

var _displacement_image: Image
var _displacement_texture: ImageTexture
var _last_displacement_data := PackedByteArray()
var _net_materials: Array[ShaderMaterial] = []
var _net_meshes: Array[MeshInstance3D] = []
var _paddles: Array = []
var _last_ball_position: Dictionary = {}
var _last_net_hit_frame: Dictionary = {}


func _ready() -> void:
	add_to_group("soft_net")
	_build_particle_grid()
	_build_displacement_texture()
	_install_net_visuals()


func wake() -> void:
	_sleeping = false
	_quiet_time = 0.0
	_visual_dirty = true


func _support_transform() -> Transform3D:
	return global_transform if is_inside_tree() else transform


func _physics_process(_delta: float) -> void:
	if _sleeping:
		if not sleep_enabled or _sleep_physics_hz != Engine.physics_ticks_per_second \
				or _sleep_transform != _support_transform() or _sleep_rest_positions != _rest_positions:
			wake()
		else:
			# Paddle overlap and swept-ball handling stay active even while the
			# constraint solver is asleep. A contact wakes before applying force.
			_handle_paddle_contacts()
			return
	_visual_dirty = true
	var step := 1.0 / float(Engine.physics_ticks_per_second)
	var gravity := 9.80665 * GRAVITY_SCALE
	var damping := exp(-DAMPING * step)
	# Packed arrays used to be re-fetched through the object on every particle
	# and constraint access. Keep local references for the full step, then
	# publish once; arithmetic order and values are unchanged.
	var positions := _positions
	var previous := _previous
	var velocities := _velocities
	var inverse_mass := _inverse_mass

	for index in range(positions.size()):
		previous[index] = positions[index]
		if inverse_mass[index] <= 0.0:
			continue
		var velocity := velocities[index]
		velocity.y -= gravity * step
		velocity *= damping
		velocity = velocity.limit_length(MAX_PARTICLE_SPEED)
		velocities[index] = velocity
		positions[index] += velocity * step

	for _iteration in range(SOLVER_ITERATIONS):
		_solve_distance_constraints(positions)
		_constrain_boundaries(positions)

	var max_step_squared := 0.0
	var max_speed_squared := 0.0
	# The net cannot fall through the table; it may lift and bow, but not pass
	# through the playing surface or stretch arbitrarily far sideways.
	for index in range(positions.size()):
		if inverse_mass[index] <= 0.0:
			continue
		var particle_position := positions[index]
		particle_position.y = maxf(particle_position.y, NET_BOTTOM)
		particle_position.x = clampf(particle_position.x, -MAX_DISPLACEMENT, MAX_DISPLACEMENT)
		positions[index] = particle_position
		velocities[index] = (positions[index] - previous[index]) / step
		if sleep_enabled:
			max_step_squared = maxf(max_step_squared, positions[index].distance_squared_to(previous[index]))
			max_speed_squared = maxf(max_speed_squared, velocities[index].length_squared())

	_positions = positions
	_previous = previous
	_velocities = velocities
	_handle_paddle_contacts()
	if sleep_enabled and max_step_squared <= SLEEP_MAX_STEP * SLEEP_MAX_STEP \
			and max_speed_squared <= SLEEP_MAX_SPEED * SLEEP_MAX_SPEED:
		_quiet_time += step
		if _quiet_time >= SLEEP_SETTLE_TIME:
			_sleeping = true
			_sleep_transform = _support_transform()
			_sleep_rest_positions = _rest_positions.duplicate()
			_sleep_physics_hz = Engine.physics_ticks_per_second
	else:
		_quiet_time = 0.0


func _process(_delta: float) -> void:
	if _displacement_texture == null:
		return
	if _visual_dirty:
		_update_displacement_texture()
	var origin := global_position + Vector3(0.0, NET_BOTTOM, 0.0)
	for material in _net_materials:
		material.set_shader_parameter("net_origin", origin)


func _build_particle_grid() -> void:
	wake()
	var count := (COLUMNS + 1) * (ROWS + 1)
	_positions.resize(count)
	_previous.resize(count)
	_velocities.resize(count)
	_rest_positions.resize(count)
	_inverse_mass.resize(count)

	var particle_mass := NET_MASS / float(count)
	for row in range(ROWS + 1):
		for column in range(COLUMNS + 1):
			var index := _grid_index(column, row)
			var y := NET_BOTTOM + NET_HEIGHT * float(row) / float(ROWS)
			var z := (float(column) / float(COLUMNS) - 0.5) * NET_WIDTH
			var particle_position := Vector3(0.0, y, z)
			_positions[index] = particle_position
			_previous[index] = particle_position
			_rest_positions[index] = particle_position
			_velocities[index] = Vector3.ZERO
			# Side bindings are tied to the posts along their full height.
			var anchored := column == 0 or column == COLUMNS
			_inverse_mass[index] = 0.0 if anchored else 1.0 / particle_mass

	for column in range(COLUMNS + 1):
		_boundary_indices.append(_grid_index(column, 0))
		_boundary_indices.append(_grid_index(column, ROWS))

	# Structural weave, then shear and bending constraints.  Bending is kept
	# weak so the net folds and ripples locally like fabric instead of acting
	# like a rigid plate.
	# Horizontal weave is deliberately softer than the vertical threads: the
	# top tape tension lets the centre bow and then pulls it flat again.  The
	# rest lengths stay un-stretched, so the net recovers instead of staying
	# buckled after an impact.
	for row in range(ROWS + 1):
		for column in range(COLUMNS + 1):
			var index := _grid_index(column, row)
			if column < COLUMNS:
				_add_constraint(index, _grid_index(column + 1, row), 0.02)
			if row < ROWS:
				_add_constraint(index, _grid_index(column, row + 1), 1.0)
			if column < COLUMNS and row < ROWS:
				_add_constraint(index, _grid_index(column + 1, row + 1), 0.03)
				_add_constraint(_grid_index(column + 1, row), _grid_index(column, row + 1), 0.03)
			if column + 2 <= COLUMNS:
				_add_constraint(index, _grid_index(column + 2, row), 0.008)
			if row + 2 <= ROWS:
				_add_constraint(index, _grid_index(column, row + 2), 0.08)


func _add_constraint(first: int, second: int, stiffness: float) -> void:
	_constraint_a.append(first)
	_constraint_b.append(second)
	_constraint_rest.append(_rest_positions[first].distance_to(_rest_positions[second]))
	_constraint_stiffness.append(stiffness)
	var inverse_sum := _inverse_mass[first] + _inverse_mass[second]
	_constraint_first_share.append(_inverse_mass[first] / inverse_sum if inverse_sum > 0.0 else 0.0)
	_constraint_second_share.append(_inverse_mass[second] / inverse_sum if inverse_sum > 0.0 else 0.0)
	if inverse_sum > 0.0:
		_active_constraints.append(_constraint_a.size() - 1)


func _grid_index(column: int, row: int) -> int:
	return row * (COLUMNS + 1) + column


func _constrain_boundaries(positions: PackedVector3Array) -> void:
	# Top tape and bottom band are held at their regulation height by the
	# posts/table, but may bow forward with the cloth.  Side bindings stay on
	# the posts.  This is what keeps the net taut instead of hanging like a flag.
	var rest_positions := _rest_positions
	for index in _boundary_indices:
		var particle_position := positions[index]
		particle_position.y = rest_positions[index].y
		particle_position.z = rest_positions[index].z
		positions[index] = particle_position


func _solve_distance_constraints(positions: PackedVector3Array) -> void:
	var constraint_a := _constraint_a
	var constraint_b := _constraint_b
	var constraint_rest := _constraint_rest
	var constraint_stiffness := _constraint_stiffness
	var first_share := _constraint_first_share
	var second_share := _constraint_second_share
	for constraint_index in _active_constraints:
		var first := constraint_a[constraint_index]
		var second := constraint_b[constraint_index]
		var delta := positions[second] - positions[first]
		var distance := delta.length()
		if distance < 0.000001:
			continue
		var correction := delta * ((distance - constraint_rest[constraint_index])
				/ distance * constraint_stiffness[constraint_index])
		positions[first] += correction * first_share[constraint_index]
		positions[second] -= correction * second_share[constraint_index]


func _build_displacement_texture() -> void:
	_displacement_image = Image.create(COLUMNS + 1, ROWS + 1, false, Image.FORMAT_RGBA8)
	_displacement_image.fill(Color(0.5, 0.5, 0.5, 1.0))
	_displacement_texture = ImageTexture.create_from_image(_displacement_image)
	_last_displacement_data = _displacement_image.get_data()


func _update_displacement_texture() -> void:
	var encode_scale := 0.5 / DISPLACEMENT_TEXTURE_RANGE
	for row in range(ROWS + 1):
		# Image row 0 is sampled at UV v = 0 (bottom of the net).
		var image_row := row
		for column in range(COLUMNS + 1):
			var index := _grid_index(column, row)
			var displacement := _positions[index] - _rest_positions[index]
			_displacement_image.set_pixel(column, image_row, Color(
					clampf(displacement.x * encode_scale + 0.5, 0.0, 1.0),
					clampf(displacement.y * encode_scale + 0.5, 0.0, 1.0),
					clampf(displacement.z * encode_scale + 0.5, 0.0, 1.0), 1.0))
	# The displayed image is RGBA8: small ongoing cloth motion can encode to
	# the same pixels. Keep simulating, but avoid resubmitting identical data.
	var displacement_data := _displacement_image.get_data()
	if displacement_data != _last_displacement_data:
		_displacement_texture.update(_displacement_image)
		_last_displacement_data = displacement_data
	_visual_dirty = false


func _install_net_visuals() -> void:
	var table_root := get_parent()
	var model := table_root.get_node_or_null("TableModel") as Node3D
	if model == null:
		model = table_root.find_child("TableTennisTable_ROOT", true, false) as Node3D
	if model == null:
		push_warning("SoftNet: ping_pong_table.glb instance not found")
		return

	var cord_material := _make_net_material(Color(0.035, 0.040, 0.048), 0.48, 0.0)
	var tape_material := _make_net_material(Color(0.90, 0.92, 0.94), 0.34, 0.0)
	var band_material := _make_net_material(Color(0.045, 0.050, 0.060), 0.55, 0.0)

	var mesh_materials := {
		"Net_Vertical_Cords": cord_material,
		"Net_Horizontal_Cords": cord_material,
		"Net_Bottom_Band": band_material,
		"Net_Top_Tape": tape_material,
		"Net_Side_Binding_Far": band_material,
		"Net_Side_Binding_Near": band_material,
	}
	for mesh_name in mesh_materials:
		var mesh_instance := model.find_child(mesh_name, true, false) as MeshInstance3D
		if mesh_instance == null:
			push_warning("SoftNet: missing net mesh %s" % mesh_name)
			continue
		mesh_instance.material_override = mesh_materials[mesh_name]
		mesh_instance.extra_cull_margin = 0.18
		mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_net_meshes.append(mesh_instance)


func _make_net_material(color: Color, roughness: float, metallic: float) -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = DISPLACEMENT_SHADER
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("disp_tex", _displacement_texture)
	material.set_shader_parameter("net_origin", global_position + Vector3(0.0, NET_BOTTOM, 0.0))
	material.set_shader_parameter("net_size", Vector2(NET_WIDTH, NET_HEIGHT))
	material.set_shader_parameter("disp_range", DISPLACEMENT_TEXTURE_RANGE)
	material.set_shader_parameter("albedo_color", color)
	material.set_shader_parameter("roughness_value", roughness)
	material.set_shader_parameter("metallic_value", metallic)
	_net_materials.append(material)
	return material


func _sample_weights(y: float, z: float) -> Dictionary:
	var u := clampf((z + NET_WIDTH * 0.5) / NET_WIDTH, 0.0, 1.0) * float(COLUMNS)
	var v := clampf((y - NET_BOTTOM) / NET_HEIGHT, 0.0, 1.0) * float(ROWS)
	var column := mini(floori(u), COLUMNS)
	var row := mini(floori(v), ROWS)
	var next_column := mini(column + 1, COLUMNS)
	var next_row := mini(row + 1, ROWS)
	var du := u - float(column)
	var dv := v - float(row)
	return {
		"indices": [
			_grid_index(column, row),
			_grid_index(next_column, row),
			_grid_index(column, next_row),
			_grid_index(next_column, next_row),
		],
		"weights": [
			(1.0 - du) * (1.0 - dv),
			du * (1.0 - dv),
			(1.0 - du) * dv,
			du * dv,
		],
	}


func _sample_displacement(y: float, z: float) -> Vector3:
	var sample := _sample_weights(y, z)
	var indices: Array = sample["indices"]
	var weights: Array = sample["weights"]
	return _positions[indices[0]] * weights[0] \
			+ _positions[indices[1]] * weights[1] \
			+ _positions[indices[2]] * weights[2] \
			+ _positions[indices[3]] * weights[3]


func _sample_velocity(y: float, z: float) -> Vector3:
	var sample := _sample_weights(y, z)
	var indices: Array = sample["indices"]
	var weights: Array = sample["weights"]
	return _velocities[indices[0]] * weights[0] \
			+ _velocities[indices[1]] * weights[1] \
			+ _velocities[indices[2]] * weights[2] \
			+ _velocities[indices[3]] * weights[3]


func _surface_normal(y: float, z: float, side: float) -> Vector3:
	var epsilon := 0.006
	var center := _sample_displacement(y, z).x
	var slope_y := (_sample_displacement(y + epsilon, z).x - center) / epsilon
	var slope_z := (_sample_displacement(y, z + epsilon).x - center) / epsilon
	var normal := Vector3(1.0, -slope_y, -slope_z).normalized()
	return normal if side >= 0.0 else -normal


func resolve_ball(ball: RigidBody3D, state: PhysicsDirectBodyState3D) -> void:
	# Called from PingPongBall._integrate_forces, using the pre-solve state so
	# a fast ball cannot tunnel through the cloth between two render frames.
	var ball_id := ball.get_instance_id()
	var current := state.transform.origin
	if not _last_ball_position.has(ball_id):
		_last_ball_position[ball_id] = current
		return
	var previous: Vector3 = _last_ball_position[ball_id]
	_last_ball_position[ball_id] = current
	if previous.distance_squared_to(current) > 0.25:
		return

	var radius := GameConstants.BALL_RADIUS
	var margin := 0.006
	if maxf(previous.y, current.y) + radius + margin < NET_BOTTOM \
			or minf(previous.y, current.y) - radius - margin > NET_BOTTOM + NET_HEIGHT \
			or absf((previous.z + current.z) * 0.5) > NET_WIDTH * 0.5 + radius + margin:
		return

	# Resume before an approaching ball reaches the cloth, rather than after
	# its impulse. The existing swept contact test still runs every ball tick.
	if _sleeping and (minf(absf(previous.x), absf(current.x)) < MAX_DISPLACEMENT + radius + margin + 0.05 \
			or previous.x * current.x <= 0.0):
		wake()

	# Swept sphere against the net rectangle.  Sampling the segment catches
	# slow top-tape grazes and fast crossings with the same code; a pure
	# x-plane crossing test misses balls that descend into the net while their
	# centre is already inside the ball radius.
	var best_distance := INF
	var best_center := current
	var best_point := Vector3.ZERO
	var sample_count := 16
	for sample_index in range(sample_count + 1):
		var t := float(sample_index) / float(sample_count)
		var center := previous.lerp(current, t)
		var clamped_y := clampf(center.y, NET_BOTTOM, NET_BOTTOM + NET_HEIGHT)
		var clamped_z := clampf(center.z, -NET_WIDTH * 0.5, NET_WIDTH * 0.5)
		var surface := _sample_displacement(clamped_y, clamped_z)
		var point := Vector3(surface.x, clamped_y, clamped_z)
		var distance := center.distance_to(point)
		if distance < best_distance:
			best_distance = distance
			best_center = center
			best_point = point

	if best_distance > radius + margin:
		return

	var normal := best_center - best_point
	if normal.length() < 0.00001:
		normal = Vector3(1.0 if previous.x >= 0.0 else -1.0, 0.0, 0.0)
	else:
		normal = normal.normalized()

	var contact_offset := -normal * radius
	var ball_velocity := state.linear_velocity + state.angular_velocity.cross(contact_offset)
	var net_velocity := _sample_velocity(best_point.y, best_point.z)
	var relative := ball_velocity - net_velocity
	var normal_speed := relative.dot(normal)
	var penetrating := best_distance < radius - 0.0002
	if not penetrating:
		# Within the fuzzy top-tape margin but not actually overlapping the
		# ball: register the clip for sound/scoring without changing the flight.
		_deform_patch(best_point.y, best_point.z, -normal, 0.0015)
		_emit_net_touch(ball, best_point, maxf(-normal_speed, 0.15))
		return
	if normal_speed >= -0.02:
		return

	# The white top tape is a taut, slick band rather than the open mesh.  It
	# bounces a clipping ball with the old tournament-net feel and only dents
	# a couple of millimetres; the open cord field below is the soft part.
	var top_tape := absf(normal.y) > 0.45
	var ball_inverse := 1.0 / maxf(ball.mass, 0.0001)
	var net_inverse := 1.0 / NET_PATCH_MASS
	var impulse_normal := Vector3.ZERO
	if normal_speed < 0.0:
		var restitution := 0.10 if top_tape else BALL_RESTITUTION
		var impulse_magnitude := -(1.0 + restitution) * normal_speed \
				/ (ball_inverse + net_inverse)
		var impulse_direction := normal
		if top_tape:
			# The tape's tension responds vertically; it does not grab the
			# ball's horizontal speed like the open mesh does.
			impulse_direction = Vector3(0.0, signf(normal.y), 0.0)
			normal_speed = relative.dot(impulse_direction)
			impulse_magnitude = -(1.0 + restitution) * normal_speed \
					/ (ball_inverse + net_inverse)
		impulse_normal = impulse_direction * impulse_magnitude
		state.linear_velocity += impulse_normal * ball_inverse

	var tangent := relative - normal * normal_speed
	var impulse_tangent := Vector3.ZERO
	if tangent.length() > 0.0001 and impulse_normal.length() > 0.000001 and not top_tape:
		var max_tangent := BALL_FRICTION * impulse_normal.length()
		var tangent_magnitude := minf(tangent.length() / (ball_inverse + net_inverse), max_tangent)
		impulse_tangent = -tangent.normalized() * tangent_magnitude
		state.linear_velocity += impulse_tangent * ball_inverse
		state.angular_velocity += contact_offset.cross(impulse_tangent) / GameConstants.BALL_INERTIA

	if impulse_normal.length() > 0.000001 and not top_tape:
		_apply_patch_impulse(best_point.y, best_point.z, -(impulse_normal + impulse_tangent))

	# A real net is a tensioned membrane: even a light ball dents it by a few
	# centimetres.  Add the geometric dent explicitly (the PBD constraints
	# pull it back), while the impulse above handles the momentum exchange.
	var dent_depth := 0.0015 if top_tape else clampf(-normal_speed * 0.0055, 0.004, 0.05)
	_deform_patch(best_point.y, best_point.z, -normal, dent_depth)

	var corrected := state.transform
	corrected.origin = best_point + normal * (radius + 0.0015)
	state.transform = corrected

	_emit_net_touch(ball, best_point, maxf(-normal_speed, 0.0))


func _apply_patch_impulse(y: float, z: float, impulse: Vector3) -> void:
	wake()
	var sample := _sample_weights(y, z)
	var indices: Array = sample["indices"]
	var weights: Array = sample["weights"]
	for index in range(4):
		var particle_index: int = indices[index]
		if _inverse_mass[particle_index] <= 0.0:
			continue
		_velocities[particle_index] += impulse * (float(weights[index]) / NET_PATCH_MASS)


func _deform_patch(y: float, z: float, direction: Vector3, depth: float) -> void:
	wake()
	var radius := 0.075
	for index in range(_positions.size()):
		if _inverse_mass[index] <= 0.0:
			continue
		var particle_position := _positions[index]
		var distance := Vector2(particle_position.z - z, particle_position.y - y).length()
		if distance >= radius:
			continue
		var falloff := 0.5 + 0.5 * cos(PI * distance / radius)
		particle_position += direction * depth * falloff
		particle_position.x = clampf(particle_position.x, -MAX_DISPLACEMENT, MAX_DISPLACEMENT)
		_positions[index] = particle_position


func _emit_net_touch(ball: Node, contact_position: Vector3, impact_speed: float) -> void:
	var ball_id := ball.get_instance_id()
	var now := Engine.get_physics_frames()
	var last_frame := int(_last_net_hit_frame.get(ball_id, -1000))
	var cooldown_frames := int(ceil(float(CONTACT_COOLDOWN_MS) * 0.001
			* float(Engine.physics_ticks_per_second)))
	if now - last_frame < cooldown_frames:
		return
	_last_net_hit_frame[ball_id] = now
	if ball.has_method("notify_net_contact"):
		ball.notify_net_contact(contact_position, impact_speed)


func _handle_paddle_contacts() -> void:
	if _paddles.is_empty():
		_paddles = get_tree().get_nodes_in_group("paddle")
	for paddle in _paddles:
		if not is_instance_valid(paddle) or not paddle.has_method("get_blade_global_position"):
			continue
		var blade_center: Vector3 = paddle.get_blade_global_position()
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
			side = 1.0 if paddle.linear_velocity.x >= 0.0 else -1.0
		var normal := _surface_normal(blade_center.y, blade_center.z, side)
		var contact_point := blade_center - normal * radius
		var paddle_velocity: Vector3 = paddle.linear_velocity
		if paddle.has_method("get_impact_velocity"):
			paddle_velocity = paddle.get_impact_velocity(contact_point)
		var approach := paddle_velocity.dot(-normal)
		if approach <= 0.01 and absf(offset) >= radius:
			continue
		wake()
		if approach > 0.05:
			_deform_patch(blade_center.y, blade_center.z, -normal,
					clampf(approach * 0.0035, 0.002, 0.028))

		# Only particles inside the paddle's bounding rectangle can possibly be
		# within the circular contact radius. This preserves the exact contact
		# set while avoiding a full 147-particle world/local transform pair for
		# every paddle at every 180 Hz physics tick.
		var local_center := to_local(blade_center)
		var contact_limit := radius + 0.025
		var cell_y := NET_HEIGHT / float(ROWS)
		var cell_z := NET_WIDTH / float(COLUMNS)
		var min_row := clampi(floori((local_center.y - contact_limit - NET_BOTTOM) / cell_y), 0, ROWS)
		var max_row := clampi(ceili((local_center.y + contact_limit - NET_BOTTOM) / cell_y), 0, ROWS)
		var min_column := clampi(floori((local_center.z - contact_limit + NET_WIDTH * 0.5) / cell_z), 0, COLUMNS)
		var max_column := clampi(ceili((local_center.z + contact_limit + NET_WIDTH * 0.5) / cell_z), 0, COLUMNS)
		for row in range(min_row, max_row + 1):
			for column in range(min_column, max_column + 1):
				var index := _grid_index(column, row)
				if _inverse_mass[index] <= 0.0:
					continue
				var particle_position := _positions[index]
				if absf(particle_position.y - local_center.y) > contact_limit \
						or absf(particle_position.z - local_center.z) > contact_limit:
					continue
				var particle_world := to_global(particle_position)
				var delta := particle_world - blade_center
				var distance := delta.length()
				if distance > contact_limit:
					continue
				var weight := clampf(1.0 - distance / contact_limit, 0.0, 1.0)
				if distance < radius:
					var push_direction := delta.normalized() if distance > 0.0001 else normal
					particle_world += push_direction * (radius - distance)
					_positions[index] = to_local(particle_world)
				if approach > 0.0:
					_velocities[index] += normal * (approach * PADDLE_PUSH_GAIN * weight)
