class_name Paddle
extends RigidBody3D

const PADDLE_MODEL := preload("res://assets/models/table_tennis_paddle.glb")
const PADDLE_CULLING := preload("res://scripts/static_mesh_culling.gd")
const PADDLE_MODEL_MESH := "PaddleMesh"
const FRONT_RUBBER_SURFACE := 4
const BACK_RUBBER_SURFACE := 6
const PADDLE_SHADOW_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
uniform vec4 shadow_color : source_color = vec4(0.0, 0.0, 0.0, 0.10);
void fragment() {
	vec2 p = UV - vec2(0.5);
	float d = length(p) * 2.0;
	ALBEDO = shadow_color.rgb;
	ALPHA = smoothstep(1.0, 0.12, d) * shadow_color.a;
}
"""

# A held 170 g bat, driven in physics time. CCD handles translational sweeps;
# 180 Hz physics also bounds rotation between thin-blade contact queries.
# Linear velocity is always expressed at the body's centre of mass, as Jolt
# requires. The controller target, however, is the grip origin.
#
# The local origin is the grip, the blade centre is +Y * PADDLE_BLADE_OFFSET and
# the blade face normal is local +Z.

var hitter_side := GameConstants.SIDE_PLAYER
var controlled_by := "human"
var ai_controller = null
var collision_enabled := true:
	set(value):
		collision_enabled = value
		if _blade_collision != null:
			_blade_collision.disabled = not value
		if _handle_collision != null:
			_handle_collision.disabled = not value

var front_material: StandardMaterial3D
var back_material: StandardMaterial3D

var _blade_collision: CollisionShape3D
var _handle_collision: CollisionShape3D
var _visual_root: Node3D
var _target_transform := Transform3D.IDENTITY
var _has_target := false
var _tracked_motion := false
var _tracked_linear := Vector3.ZERO
var _tracked_angular := Vector3.ZERO
var _commanded_linear_velocity := Vector3.ZERO
var _commanded_angular_velocity := Vector3.ZERO
var _shadow: MeshInstance3D
var _shadow_material: ShaderMaterial
var _shadow_position := Vector3.ZERO
var _shadow_size := 0.0
var _shadow_alpha := 0.0
var _shadow_initialized := false
var _contact_material: PhysicsMaterial
var _local_center_of_mass := Vector3.ZERO
var tracking_position_error := 0.0
var tracking_angle_error := 0.0
# Detailed pose clocks are opt-in; normal play performs no diagnostic clock reads.
var _capture_tracking := false
var diagnostic_target_us := 0
var diagnostic_target_frame := -1
var diagnostic_visual_us := 0
var diagnostic_solver_us := 0
var diagnostic_solver_frame := -1
var diagnostic_solver_start := Transform3D.IDENTITY
var diagnostic_solver_reconciled := Transform3D.IDENTITY
var last_surface_restitution := GameConstants.PADDLE_RESTITUTION
var last_lateral_restitution := 0.6773
var last_throw_coefficient := 1.0
var last_rubber_side := "front"
var last_rubber_profile_name := "BALANCED"
var last_reached_frictional_limit := false

# Two independent rubber sheets, like a real bat. The product preset keeps
# both sides equal; set_rubber_profiles() exposes the red/black split that
# the reference game uses for tacky forehand / slick backhand setups.
var front_rubber: Dictionary = {}
var back_rubber: Dictionary = {}
var rubber_preset_name := "BALANCED"


func setup(side: int, controller: String = "human", ai_ref = null) -> void:
	hitter_side = side
	controlled_by = controller
	ai_controller = ai_ref


func _ready() -> void:
	_capture_tracking = PhysicsTelemetry.enabled() and bool(ProjectSettings.get_setting("physics/telemetry/collision_capture", false))
	collision_layer = 4
	collision_mask = 2
	# Rust ball contacts query blade geometry directly; Jolt body stays for
	# controller tracking but must not also collide with the ball.
	collision_mask = 0
	add_to_group("paddle")
	set_meta("paddle_node", self)

	# A real 170 g bat.  Gravity is disabled because the player's hand holds it;
	# the ball still exchanges real momentum with the bat through the solver.
	mass = 0.17
	gravity_scale = 0.0
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = 0.0
	can_sleep = false
	continuous_cd = true
	freeze = false

	var material := PhysicsMaterial.new()
	if front_rubber.is_empty():
		front_rubber = GameConstants.rubber_preset("balanced")
	if back_rubber.is_empty():
		back_rubber = GameConstants.rubber_preset("balanced")
	material.bounce = GameConstants.rubber_restitution(0.0, front_rubber)
	# Both players use the same contact law. The per-side profile decides the
	# coefficients; the engine material is updated before each contact.
	material.friction = float(front_rubber.get("friction", GameConstants.PADDLE_FRICTION))
	material.rough = true
	physics_material_override = material
	_contact_material = material
	last_surface_restitution = material.bounce
	last_rubber_profile_name = str(front_rubber.get("name", "BALANCED"))

	# One flat, round blade shape with the real rubber thickness.  A single
	# flat shape is essential: a thick sphere volume would tilt the contact
	# normal on off-centre hits and send the ball in scripted-looking
	# directions.  Continuous collision detection on the ball handles fast
	# approaches.
	var blade := CylinderShape3D.new()
	blade.radius = GameConstants.PADDLE_RADIUS + 0.002
	blade.height = GameConstants.PADDLE_HALF_THICKNESS * 2.0
	_blade_collision = CollisionShape3D.new()
	_blade_collision.name = "BladeCollision"
	_blade_collision.shape = blade
	_blade_collision.rotation.x = PI * 0.5
	_blade_collision.position = Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)
	add_child(_blade_collision)

	var handle := BoxShape3D.new()
	# Stop the grip below the blade. The previous box extended 31 mm
	# inside the rubber and protruded beyond both faces: low face contacts
	# struck its corner and launched upward instead of rebounding flat.
	handle.size = Vector3(0.031, 0.080, 0.018)
	_handle_collision = CollisionShape3D.new()
	_handle_collision.name = "HandleCollision"
	_handle_collision.shape = handle
	_handle_collision.position = Vector3(0.0, 0.040, 0.0)
	add_child(_handle_collision)

	_visual_root = Node3D.new()
	_visual_root.name = "PaddleVisual"
	_visual_root.top_level = true
	add_child(_visual_root)
	_build_visuals()
	_build_shadow()
	_target_transform = global_transform
	_has_target = true
	_visual_root.global_transform = _target_transform


func update_visual_transform(value: Transform3D) -> void:
	if _capture_tracking:
		diagnostic_visual_us = Time.get_ticks_usec()
	if _visual_root != null:
		_visual_root.global_transform = value


func set_target_transform(value: Transform3D, snap: bool = false) -> void:
	if _capture_tracking:
		diagnostic_target_us = Time.get_ticks_usec()
		diagnostic_target_frame = Engine.get_physics_frames()
		diagnostic_visual_us = diagnostic_target_us
	_target_transform = value.orthonormalized()
	_tracked_motion = false
	_has_target = true
	if _visual_root != null:
		# The hand and the rendered bat stay exactly on the controller pose;
		# only the invisible physics body is allowed to trail by one solver
		# step.  This removes the visible gap between fist and handle during a
		# fast swing.
		_visual_root.global_transform = value
	if snap:
		global_transform = value
		linear_velocity = Vector3.ZERO
		angular_velocity = Vector3.ZERO
		_commanded_linear_velocity = Vector3.ZERO
		_commanded_angular_velocity = Vector3.ZERO
		_shadow_initialized = false


func set_tracked_target(value: Transform3D, grip_velocity: Vector3, wrist_velocity: Vector3) -> void:
	set_target_transform(value)
	_tracked_motion = true
	_tracked_linear = grip_velocity.limit_length(GameConstants.PADDLE_MAX_SPEED)
	_tracked_angular = wrist_velocity.limit_length(GameConstants.PADDLE_MAX_ANGULAR_SPEED)


func reset_motion() -> void:
	_tracked_motion = false
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	_commanded_linear_velocity = Vector3.ZERO
	_commanded_angular_velocity = Vector3.ZERO
	_shadow_initialized = false
	if _has_target:
		global_transform = _target_transform
		if _visual_root != null:
			_visual_root.global_transform = _target_transform


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if _capture_tracking:
		diagnostic_solver_us = Time.get_ticks_usec()
		diagnostic_solver_frame = Engine.get_physics_frames()
		diagnostic_solver_start = state.transform
		diagnostic_solver_reconciled = state.transform
	if not _has_target:
		state.linear_velocity = Vector3.ZERO
		state.angular_velocity = Vector3.ZERO
		return

	var step := maxf(state.step, 0.0001)
	var delta_position := _target_transform.origin - state.transform.origin

	# A huge target jump means the hand was switched or the rig was recentered;
	# snap only in that reset case.  Normal swings never use this path.
	if delta_position.length() > 1.2:
		state.transform = _target_transform
		if _capture_tracking:
			diagnostic_solver_reconciled = state.transform
		state.linear_velocity = Vector3.ZERO
		state.angular_velocity = Vector3.ZERO
		_commanded_linear_velocity = Vector3.ZERO
		_commanded_angular_velocity = Vector3.ZERO
		return

	var current_quaternion := state.transform.basis.get_rotation_quaternion()
	var target_quaternion := _target_transform.basis.get_rotation_quaternion()
	var delta_quaternion := target_quaternion * current_quaternion.inverse()
	if delta_quaternion.w < 0.0:
		delta_quaternion = Quaternion(-delta_quaternion.x, -delta_quaternion.y,
				-delta_quaternion.z, -delta_quaternion.w)
	var angle := delta_quaternion.get_angle()
	var commanded_angular := Vector3.ZERO
	if angle > 0.00005:
		commanded_angular = delta_quaternion.get_axis().normalized() * (angle / step)
		commanded_angular = commanded_angular.limit_length(GameConstants.PADDLE_MAX_ANGULAR_SPEED)

	# Jolt integrates translation at the centre of mass, which is near the
	# blade, not the grip. Driving grip translation as COM translation causes
	# a rotating racket to orbit the wrong point and miss visible contacts.
	var local_com := state.center_of_mass_local
	_local_center_of_mass = local_com
	var current_com := state.transform * local_com
	var target_com := _target_transform * local_com
	var commanded_linear := ((target_com - current_com) / step).limit_length(
			GameConstants.PADDLE_MAX_SPEED)

	if _tracked_motion:
		# Pose correction must NOT become impact energy. Previous velocity
		# servo added 40 * pose_error to racket velocity (5 cm = 2 m/s!),
		# magnifying light contacts and cancelling some hard swings.
		# Align bounded pose error geometrically, then let CCD sweep with
		# measured velocity. Exponential following of an already predicted XR
		# pose added another lag (latest log: blade error P95 37.1 mm).
		# Translation remains capped per step; rotation stays speed limited.
		# Neither correction contributes velocity to the rubber impact.
		tracking_position_error = current_com.distance_to(target_com)
		tracking_angle_error = angle
		var correction_weight := minf(1.0,
				GameConstants.PADDLE_MAX_ANGULAR_SPEED * step / maxf(angle, 0.00001))
		var corrected := state.transform
		corrected.origin += (target_com - current_com).limit_length(0.06)
		corrected.basis = Basis(current_quaternion.slerp(target_quaternion, correction_weight))
		# Rotation about the grip needs a COM translation compensation.
		corrected.origin += state.transform.basis * local_com - corrected.basis * local_com
		# Sweep the actual blade/handle, not a sphere around the entire bat.
		# The broad sphere used before froze tangential pose correction whenever
		# a tossed ball approached, leaving the collider behind the visible bat.
		corrected = sweep_pose_correction(state.get_space_state(), state.transform, corrected)
		state.transform = corrected
		commanded_linear = (_tracked_linear \
				+ _tracked_angular.cross(corrected.basis * local_com)).limit_length(GameConstants.PADDLE_MAX_SPEED)
		commanded_angular = _tracked_angular

	# Jolt integrates the commanded velocity after pose reconciliation, sweeps
	# the blade with CCD and uses this velocity in the restitution/friction
	# impulse applied to the ball.
	state.linear_velocity = commanded_linear
	state.angular_velocity = commanded_angular
	_commanded_linear_velocity = commanded_linear
	_commanded_angular_velocity = commanded_angular
	if _capture_tracking:
		diagnostic_solver_reconciled = state.transform


func sweep_pose_correction(space: PhysicsDirectSpaceState3D,
		start: Transform3D, target: Transform3D) -> Transform3D:
	# Translational shape casts find the earliest contact on either rubber
	# face. Subdivide wrist rotation so each blade point moves at most 1 mm
	# between queries; expand the cast margin by that arc to cover rotation.
	var angle := start.basis.get_rotation_quaternion().angle_to(
			target.basis.get_rotation_quaternion())
	if start.origin.distance_squared_to(target.origin) < 0.0000000001 and angle < 0.00001:
		return target
	var reach := GameConstants.PADDLE_BLADE_OFFSET + GameConstants.PADDLE_RADIUS
	# Cheap broad phase: do detailed casts only if a ball is close enough
	# to intersect the moving blade or handle. This query never blocks motion.
	var bounds := SphereShape3D.new()
	bounds.radius = reach + start.origin.distance_to(target.origin) + angle * reach
	var broad := PhysicsShapeQueryParameters3D.new()
	broad.shape = bounds
	broad.transform = Transform3D(Basis.IDENTITY, start.origin)
	broad.collision_mask = 2
	if space.intersect_shape(broad, 1).is_empty():
		return target
	var segments := maxi(1, ceili(angle * reach / 0.001))
	var pose := start
	var query := PhysicsShapeQueryParameters3D.new()
	query.collision_mask = 2
	query.exclude = [get_rid()]
	query.margin = 0.0005 + angle * reach / segments
	for index in range(segments):
		var next := start.interpolate_with(target, float(index + 1) / segments)
		var safe_fraction := 1.0
		for collider in [_blade_collision, _handle_collision]:
			if collider == null or collider.disabled:
				continue
			query.shape = collider.shape
			query.transform = pose * collider.transform
			query.motion = (next * collider.transform).origin - query.transform.origin
			# Starting overlap needs no further geometric movement. Jolt resolves
			# the real contact using measured velocity on the ensuing step.
			if not space.intersect_shape(query, 1).is_empty():
				return pose
			var fractions := space.cast_motion(query)
			safe_fraction = minf(safe_fraction, fractions[0])
		var candidate := pose.interpolate_with(next, safe_fraction)
		# cast_motion translates a fixed orientation; validate the rotated end
		# too, with the angular travel already included in the query margin.
		for collider in [_blade_collision, _handle_collision]:
			if collider == null or collider.disabled:
				continue
			query.shape = collider.shape
			query.transform = candidate * collider.transform
			query.motion = Vector3.ZERO
			if not space.intersect_shape(query, 1).is_empty():
				return pose
		pose = candidate
		if safe_fraction < 1.0:
			return pose
	return pose


func get_contact_velocity(world_point: Vector3) -> Vector3:
	var world_com := global_transform * _local_center_of_mass
	return linear_velocity + angular_velocity.cross(world_point - world_com)


func get_impact_velocity(world_point: Vector3) -> Vector3:
	# The solver may already have recoiled the 170 g body when body_entered
	# runs. Rubber needs the held bat's commanded velocity BEFORE that impulse.
	var world_com := global_transform * _local_center_of_mass
	return _commanded_linear_velocity \
			+ _commanded_angular_velocity.cross(world_point - world_com)


func prepare_rubber_contact(ball_velocity: Vector3, ball_position: Vector3) -> void:
	if _contact_material == null:
		return
	var face := global_basis.z.normalized()
	var relative := ball_velocity - get_impact_velocity(ball_position)
	var approach := relative.dot(face)
	var profile := front_rubber if approach <= 0.0 else back_rubber
	var normal_speed := absf(approach)
	last_surface_restitution = GameConstants.rubber_restitution(normal_speed, profile)
	last_lateral_restitution = float(profile.get("lateral_restitution", 0.6773))
	last_throw_coefficient = float(profile.get("throw_coefficient", 1.0))
	last_rubber_profile_name = str(profile.get("name", "BALANCED"))
	last_rubber_side = "front" if approach <= 0.0 else "back"
	_contact_material.bounce = last_surface_restitution
	_contact_material.friction = float(profile.get("friction", GameConstants.PADDLE_FRICTION))


func rubber_profile_for_normal(normal: Vector3) -> Dictionary:
	# `normal` points from the blade toward the ball. A positive dot with the
	# local +Z face means the front (red) sheet was struck.
	if normal.dot(global_basis.z) >= 0.0:
		return front_rubber
	return back_rubber


func set_rubber_preset(preset_name: String) -> bool:
	var key := preset_name.to_lower()
	var known := GameConstants.RUBBER_PRESETS.has(key)
	var profile := GameConstants.rubber_preset(key)
	front_rubber = profile.duplicate(true)
	back_rubber = profile.duplicate(true)
	rubber_preset_name = str(profile.get("name", "BALANCED"))
	last_rubber_profile_name = rubber_preset_name
	last_lateral_restitution = float(profile.get("lateral_restitution", 0.6773))
	last_throw_coefficient = float(profile.get("throw_coefficient", 1.0))
	if _contact_material != null:
		_contact_material.friction = float(profile.get("friction", GameConstants.PADDLE_FRICTION))
		_contact_material.bounce = GameConstants.rubber_restitution(0.0, profile)
	return known


func cycle_rubber_preset() -> String:
	var current := "balanced"
	for key in GameConstants.RUBBER_PRESET_ORDER:
		if str(GameConstants.RUBBER_PRESETS[key]["name"]).to_upper() == rubber_preset_name:
			current = str(key)
			break
	var index := GameConstants.RUBBER_PRESET_ORDER.find(current)
	var next_key: String = GameConstants.RUBBER_PRESET_ORDER[
			(index + 1) % GameConstants.RUBBER_PRESET_ORDER.size()]
	set_rubber_preset(next_key)
	return rubber_preset_name


func set_rubber_profiles(front: Dictionary, back: Dictionary) -> void:
	front_rubber = GameConstants.normalize_rubber_profile(front)
	back_rubber = GameConstants.normalize_rubber_profile(back)
	var front_name := str(front_rubber.get("name", "CUSTOM"))
	var back_name := str(back_rubber.get("name", "CUSTOM"))
	rubber_preset_name = front_name if front_name == back_name else "CUSTOM"
	last_rubber_profile_name = front_name
	last_lateral_restitution = float(front_rubber.get("lateral_restitution", 0.6773))
	last_throw_coefficient = float(front_rubber.get("throw_coefficient", 1.0))
	if _contact_material != null:
		_contact_material.friction = float(front_rubber.get("friction", GameConstants.PADDLE_FRICTION))
		_contact_material.bounce = GameConstants.rubber_restitution(0.0, front_rubber)


func is_rubber_contact(contact: Vector3, normal: Vector3) -> bool:
	# Ignore the handle and the cylindrical blade edge: only a flat face hit
	# should receive the rubber-face response.
	var local := global_transform.affine_inverse() * contact
	var radial := Vector2(local.x, local.y - GameConstants.PADDLE_BLADE_OFFSET).length()
	if radial > GameConstants.PADDLE_RADIUS + GameConstants.BALL_RADIUS * 0.6:
		return false
	if absf(local.z) > GameConstants.PADDLE_HALF_THICKNESS + GameConstants.BALL_RADIUS * 1.2:
		return false
	return absf(normal.normalized().dot(global_basis.z.normalized())) >= 0.55


func get_blade_global_position() -> Vector3:
	return global_transform * Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)


func on_ball_hit(ball_node, contact: Vector3, normal: Vector3) -> void:
	if controlled_by == "ai" and ai_controller != null and is_instance_valid(ai_controller):
		if ai_controller.has_method("on_ball_hit"):
			ai_controller.on_ball_hit(ball_node, contact, normal)


func _build_visuals() -> void:
	# The GLB is authored in the same local frame as the physics body: +Y is
	# the blade direction, +Z is the red rubber face, and the grip origin is
	# at (0, 0, 0). Keep the node transform identity so the visual and the
	# collision body share one mount.
	var model := PADDLE_MODEL.instantiate()
	model.name = "PaddleModel"
	_visual_root.add_child(model)

	var paddle_mesh := model.find_child(PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	if paddle_mesh == null:
		push_warning("Paddle GLB has no %s mesh" % PADDLE_MODEL_MESH)
		return

	# Duplicate the mesh and its materials per bat. This keeps each paddle's
	# surface materials private, so rubber tuning on the player's red sheet
	# cannot affect the AI paddle.
	var source_mesh := paddle_mesh.mesh as ArrayMesh
	# Classify the shared imported mesh before duplicating it. The conservative
	# result is cached on that resource and reused by the second bat.
	var cull_back := PADDLE_CULLING.can_cull_back(source_mesh)
	var mesh_copy := source_mesh.duplicate() as ArrayMesh
	paddle_mesh.set_meta("paddle_backface_culling", cull_back)
	mesh_copy.set_meta("paddle_backface_culling", cull_back)
	var vertex_lit_surfaces := 0
	for surface_index in range(source_mesh.get_surface_count()):
		var source := source_mesh.surface_get_material(surface_index)
		if source == null:
			continue
		var material := source.duplicate() as StandardMaterial3D
		if material == null:
			continue
		if cull_back:
			material.cull_mode = BaseMaterial3D.CULL_BACK
		# The dense untextured blade/rubber surfaces need only vertex diffuse
		# lighting. Keep textured/normal-mapped surfaces, especially the walnut
		# handle, on their authored fragment shader for close-up wood detail.
		if surface_index <= BACK_RUBBER_SURFACE and material.albedo_texture == null \
				and not material.normal_enabled and material.normal_texture == null:
			material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
			material.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
			vertex_lit_surfaces += 1
		# glTF's specular extension is not mapped by every Godot importer.
		# Keep the moving rubber and walnut matte under the unchanged room lights.
		if surface_index in [FRONT_RUBBER_SURFACE, BACK_RUBBER_SURFACE]:
			material.metallic_specular = 0.12
			material.roughness = maxf(material.roughness, 0.88)
		elif material.resource_name == "Handle_Wood":
			material.metallic_specular = 0.2
			material.roughness = maxf(material.roughness, 0.62)
		mesh_copy.surface_set_material(surface_index, material)
		if surface_index == FRONT_RUBBER_SURFACE:
			front_material = material
		elif surface_index == BACK_RUBBER_SURFACE:
			back_material = material
	paddle_mesh.mesh = mesh_copy
	paddle_mesh.set_meta("paddle_vertex_lit_surfaces", vertex_lit_surfaces)
	mesh_copy.set_meta("paddle_vertex_lit_surfaces", vertex_lit_surfaces)
	print("PADDLE_RENDER ", JSON.stringify({"paddle": str(name),
		"backface_culling": cull_back, "surfaces": mesh_copy.get_surface_count(),
		"vertex_lit_surfaces": vertex_lit_surfaces}))
	# Paddles are children of the players, outside Arena's layer traversal.
	# Keep both players on the same live-light layer as the soft net.
	paddle_mesh.layers = 2
	# The soft projected shadow below replaces the noisy real-time shadow map.
	paddle_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	if front_material != null:
		front_material.emission_enabled = true
		front_material.emission = Color(0.28, 0.01, 0.01)
		front_material.emission_energy_multiplier = 0.25
	if back_material != null:
		back_material.emission_enabled = true
		back_material.emission = Color(0.02, 0.025, 0.03)
		back_material.emission_energy_multiplier = 0.2


func _build_shadow() -> void:
	var shadow_mesh := QuadMesh.new()
	shadow_mesh.size = Vector2(1.0, 1.0)
	_shadow_material = ShaderMaterial.new()
	var shadow_shader := Shader.new()
	shadow_shader.code = PADDLE_SHADOW_SHADER
	_shadow_material.shader = shadow_shader
	_shadow_material.render_priority = 1
	_shadow_material.set_shader_parameter("shadow_color", Color(0.0, 0.0, 0.0, 0.16))
	_shadow = MeshInstance3D.new()
	_shadow.name = "PaddleShadow"
	_shadow.mesh = shadow_mesh
	_shadow.material_override = _shadow_material
	_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_shadow.top_level = true
	_shadow.rotation.x = -PI * 0.5
	_shadow.visible = false
	add_child(_shadow)


func _process(delta: float) -> void:
	_update_shadow(delta)


func _update_shadow(delta: float) -> void:
	if not is_instance_valid(_shadow) or _visual_root == null:
		return
	if not visible:
		_shadow.visible = false
		_shadow_initialized = false
		return
	var blade_center := _visual_root.global_transform * Vector3(
			0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)
	if blade_center.y <= 0.01:
		_shadow.visible = false
		_shadow_initialized = false
		return
	# Keep the transparent quad a few millimetres above the receiving surface;
	# 1.5 mm was close enough to z-fight on the PICO depth buffer.
	var surface_y := 0.006
	if absf(blade_center.x) <= GameConstants.TABLE_HALF_LENGTH \
			and absf(blade_center.z) <= GameConstants.TABLE_HALF_WIDTH \
			and blade_center.y > GameConstants.TABLE_TOP:
		surface_y = GameConstants.TABLE_TOP + 0.006
	var height := maxf(blade_center.y - surface_y, 0.005)
	var target_diameter := clampf(GameConstants.PADDLE_RADIUS * 2.4 + height * 0.06, 0.185, 0.34)
	var target_alpha := clampf(0.16 - height * 0.10, 0.02, 0.16)
	var target_position := Vector3(blade_center.x, surface_y, blade_center.z)
	if not _shadow_initialized:
		_shadow_position = target_position
		_shadow_size = target_diameter
		_shadow_alpha = target_alpha
		_shadow_initialized = true
	else:
		# Damp sub-millimetre controller tracking noise in the projected shadow
		# without making the shadow visibly lag behind a real swing.
		var offset := target_position - _shadow_position
		if offset.length() < 0.0004:
			target_position = _shadow_position
		var weight := 1.0 - exp(-18.0 * maxf(delta, 0.001))
		_shadow_position = _shadow_position.lerp(target_position, weight)
		_shadow_size = lerpf(_shadow_size, target_diameter, weight)
		_shadow_alpha = lerpf(_shadow_alpha, target_alpha, weight)
	_shadow.visible = true
	_shadow.global_position = _shadow_position
	_shadow.scale = Vector3(_shadow_size, _shadow_size, 1.0)
	_shadow_material.set_shader_parameter("shadow_color", Color(0.0, 0.0, 0.0, _shadow_alpha))
