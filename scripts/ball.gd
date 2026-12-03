class_name PingPongBall
extends RigidBody3D

signal table_bounced(world_position: Vector3, speed: float, side: int)
signal table_edge_touched(world_position: Vector3, speed: float, normal: Vector3)
signal net_touched(world_position: Vector3, speed: float)
signal floor_bounced(world_position: Vector3, speed: float)
signal paddle_hit(paddle, contact_position: Vector3, impact_speed: float, normal: Vector3)
signal launched(world_position: Vector3)
signal released(world_position: Vector3)
signal left_play_area(world_position: Vector3)

# The trail is deliberately monochrome; ball speed only gates whether it is
# sampled. One fixed colour keeps it subtle and independent of velocity noise.
const TRAIL_MAX_POINTS := 14
const TRAIL_MIN_SPEED := 1.8
const TRAIL_COLOR := Color(1.0, 1.0, 1.0)
const TRAIL_MAX_ALPHA := 0.20
const BALL_COLOR := Color(0.97, 0.96, 0.92)
# Online PingBall compensation fades the immediate prediction out when the
# delayed authoritative ball appears; this rate reaches 0% in 0.3 s.
const VISUAL_ALPHA_RATE := 1.0 / 0.3
const SHADOW_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled;
uniform vec4 shadow_color : source_color = vec4(0.0, 0.0, 0.0, 0.14);
void fragment() {
	vec2 p = UV - vec2(0.5);
	float d = length(p) * 2.0;
	ALBEDO = shadow_color.rgb;
	ALPHA = smoothstep(1.0, 0.12, d) * shadow_color.a;
}
"""

var active := false
var held := false
# Remote serve snapshots are sparse compared with the render frame. Keep a
# visual target and ease toward it; local hand-held positions still use the
# exact hold_at() path.
var _hold_target := Vector3.ZERO
var _hold_smoothing := false
var grabbed := false
var grabbable := false
var on_table := false
var simulation_enabled := true

var paddles: Array = []
var _paddle_group_fallback := true
var last_hit_by = null
var last_hit_side := 0
var rally_hits := 0
var bounces_since_hit := 0
var player_bounces_since_hit := 0
var ai_bounces_since_hit := 0
var last_bounce_side := 0
var is_serve := false

# Compatibility properties: game logic reads ball.velocity / ball.spin.
var velocity: Vector3:
	get:
		return linear_velocity
	set(value):
		linear_velocity = value
		# A toss/launch can contact before the next _physics_process snapshot.
		_last_velocity = value

var spin: Vector3:
	get:
		return angular_velocity
	set(value):
		angular_velocity = value
		_last_spin = value

var _last_velocity := Vector3.ZERO
var _last_spin := Vector3.ZERO
var last_rubber_normal_speed := 0.0
var last_rubber_tangential_speed := 0.0
var last_rubber_reached_limit := false
# Immutable inputs for this hit; observers must not resample a recoiling bat.
var last_hit_incoming_velocity := Vector3.ZERO
var last_hit_incoming_spin := Vector3.ZERO
var last_hit_paddle_velocity := Vector3.ZERO
var last_hit_used_rubber := false
var last_contact_normal := Vector3.ZERO
var last_contact_position := Vector3.ZERO
var last_contact_paddle = null
var last_table_normal := Vector3.ZERO
var last_table_position := Vector3.ZERO
var _trail_points: Array = []
var _trail_mesh: ImmediateMesh
var _trail_instance: MeshInstance3D
var _trail_material: StandardMaterial3D
var _visual: Node3D
var _ball_mesh: MeshInstance3D
var _ball_material: StandardMaterial3D
var _visual_alpha := 1.0
var _visual_alpha_target := 1.0
var _shadow: MeshInstance3D
var _shadow_material: ShaderMaterial
var _soft_nets: Array = []
var _native_ball: Variant = null
var _native_prediction: Dictionary = {}
var _telemetry_tick := 0
var _telemetry_segment := 0
var _collision_capture_enabled := false
var _collision_capture_profile := ""


func _ready() -> void:
	mass = GameConstants.BALL_MASS
	inertia = Vector3.ONE * GameConstants.BALL_INERTIA
	gravity_scale = 1.0
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = float(NativePhysics.value("spin_decay", GameConstants.SPIN_DECAY))
	collision_layer = 2
	can_sleep = false

	var shape := SphereShape3D.new()
	shape.radius = GameConstants.BALL_RADIUS
	var collision := CollisionShape3D.new()
	collision.name = "BallCollision"
	collision.shape = shape
	add_child(collision)
	_build_visuals()
	_update_shadow()
	_update_trail()
	freeze = true
	freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	visible = false
	# Jolt still drives held bats; the ball itself is stepped only by Rust.
	collision_mask = 0
	process_physics_priority = 10
	if not ClassDB.class_exists("RustBallKernel"):
		push_error("RustBallKernel is required; the GDScript ball fallback has been removed.")
		return
	_native_ball = ClassDB.instantiate("RustBallKernel")
	if _native_ball == null:
		push_error("RustBallKernel failed to instantiate.")
	_setup_physics_telemetry()
	_collision_capture_enabled = PhysicsTelemetry.enabled() and bool(ProjectSettings.get_setting("physics/telemetry/collision_capture", false))


func set_paddles(values: Array, fallback_to_group: bool = true) -> void:
	paddles = values
	# Online matches set an explicit, possibly empty, paddle list. An empty
	# list must mean "no collider", not "use every paddle in the scene".
	_paddle_group_fallback = fallback_to_group


func notify_net_contact(world_position: Vector3, speed: float) -> void:
	# SoftNet reports its two-way cloth contact through the same signal as a
	# regular physics net body, so scoring, sound and AI replanning stay intact.
	net_touched.emit(world_position, speed)


func set_soft_nets(nets: Array) -> void:
	_soft_nets = nets


func _soft_net_nodes() -> Array:
	if _soft_nets.is_empty():
		_soft_nets = get_tree().get_nodes_in_group("soft_net")
	return _soft_nets


func set_simulation_enabled(value: bool) -> void:
	simulation_enabled = value
	_update_freeze()


# Presentation-only opacity. Physics, scoring and network state stay untouched;
# used when the online PingBall becomes the authoritative visible copy.
# `immediate` snaps the value in one frame: when the delayed PingBall is hidden
# (remote return, point result, serve setup) the main ball must never spend
# another 0.3 s fading back in, because that reads as the ball disappearing.
func set_visual_alpha(value: float, immediate: bool = false) -> void:
	_visual_alpha_target = clampf(value, 0.0, 1.0)
	if immediate:
		_visual_alpha = _visual_alpha_target
		_apply_visual_alpha()


func get_visual_alpha() -> float:
	return _visual_alpha


func is_mesh_visible() -> bool:
	return _ball_mesh != null and _ball_mesh.visible


func _update_visual_alpha(delta: float) -> void:
	if is_equal_approx(_visual_alpha, _visual_alpha_target):
		return
	_visual_alpha = move_toward(_visual_alpha, _visual_alpha_target,
			VISUAL_ALPHA_RATE * maxf(delta, 0.0))
	_apply_visual_alpha()


func _apply_visual_alpha() -> void:
	# Alpha-blend the unique ball material instead of GeometryInstance3D
	# transparency: the latter is ignored by the Compatibility renderer used
	# on the PICO build.
	if _ball_material != null:
		var color := _ball_material.albedo_color
		color.a = _visual_alpha
		_ball_material.albedo_color = color
	if _ball_mesh != null:
		_ball_mesh.visible = _visual_alpha > 0.01


func _update_freeze() -> void:
	# The RigidBody3D is a transform host only; Rust owns ball integration.
	freeze = true


func _reset_ball_tracking() -> void:
	if _native_ball != null:
		_native_ball.reset()
	_visual_alpha = 1.0
	_visual_alpha_target = 1.0
	_apply_visual_alpha()
	_native_prediction.clear()
	last_hit_by = null
	last_hit_side = 0
	rally_hits = 0
	bounces_since_hit = 0
	player_bounces_since_hit = 0
	ai_bounces_since_hit = 0
	last_bounce_side = 0
	is_serve = false
	last_table_normal = Vector3.ZERO
	last_table_position = Vector3.ZERO
	last_contact_paddle = null
	last_contact_normal = Vector3.ZERO
	last_contact_position = Vector3.ZERO
	_trail_points.clear()
	_update_trail()


func hold_at(world_position: Vector3) -> void:
	_hold_smoothing = false
	_hold_target = world_position
	active = false
	held = true
	grabbed = false
	on_table = false
	grabbable = false
	visible = true
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	global_position = world_position
	_reset_ball_tracking()
	_update_freeze()
	_update_shadow()


func hold_at_smoothed(world_position: Vector3) -> void:
	# Remote serve positions arrive at 90 Hz while the headset renders at 90+
	# fps and network jitter can leave gaps. Do not reset all tracking state on
	# every packet; ease the visible ball toward the newest authoritative anchor.
	if not held or not _hold_smoothing:
		hold_at(world_position)
		_hold_smoothing = true
		return
	_hold_target = world_position
	visible = true
	_update_shadow()


func place_on_table(world_position: Vector3) -> void:
	_hold_smoothing = false
	active = false
	held = true
	grabbed = false
	on_table = true
	grabbable = false
	visible = true
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	global_position = world_position
	_reset_ball_tracking()
	_update_freeze()
	_update_shadow()


func set_grabbable(value: bool) -> void:
	grabbable = value


func grab_into_hand(world_position: Vector3) -> void:
	_hold_smoothing = false
	if not grabbable and not on_table:
		return
	active = false
	held = true
	grabbed = true
	on_table = false
	grabbable = false
	visible = true
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	global_position = world_position
	_reset_ball_tracking()
	_update_freeze()
	_update_shadow()


func update_grabbed_position(world_position: Vector3) -> void:
	if not grabbed:
		return
	global_position = world_position
	_update_shadow()


func release_from_hand(world_position: Vector3, release_velocity: Vector3,
		release_spin: Vector3) -> void:
	_hold_smoothing = false
	grabbed = false
	held = false
	on_table = false
	grabbable = false
	active = true
	visible = true
	global_position = world_position
	# Unfreeze before writing velocities: a frozen RigidBody3D discards the
	# angular velocity that is assigned while it is still sleeping in the
	# physics server.
	_update_freeze()
	velocity = release_velocity.limit_length(GameConstants.BALL_MAX_SPEED)
	spin = GameConstants.limit_spin(release_spin)
	_reset_ball_tracking()
	is_serve = true
	sleeping = false
	_update_shadow()
	released.emit(world_position)


func cancel_grab() -> void:
	grabbed = false
	held = true
	on_table = false
	grabbable = false
	active = false
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	_update_freeze()
	_update_shadow()


func update_held_position(world_position: Vector3) -> void:
	if not held:
		return
	global_position = world_position
	_update_shadow()


func toss(toss_velocity: Vector3) -> void:
	if not held:
		return
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	active = true
	_update_freeze()
	velocity = toss_velocity
	spin = Vector3.ZERO
	_reset_ball_tracking()
	is_serve = true
	sleeping = false
	_update_shadow()


func launch_from(world_position: Vector3, initial_velocity: Vector3, initial_spin: Vector3) -> void:
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	active = true
	visible = true
	global_position = world_position
	_update_freeze()
	velocity = initial_velocity.limit_length(GameConstants.BALL_MAX_SPEED)
	spin = GameConstants.limit_spin(initial_spin)
	_reset_ball_tracking()
	is_serve = true
	sleeping = false
	_update_shadow()
	launched.emit(world_position)


func apply_network_state(world_position: Vector3, network_velocity: Vector3,
		network_spin: Vector3, simulate: bool = true) -> void:
	# Each HIT starts a new receiver-owned segment. Reset native contact
	# latches so the preceding segment cannot suppress a legitimate collision.
	_reset_ball_tracking()
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	active = true
	visible = true
	global_position = world_position
	velocity = network_velocity.limit_length(GameConstants.BALL_MAX_SPEED)
	spin = GameConstants.limit_spin(network_spin)
	simulation_enabled = simulate
	_update_freeze()
	sleeping = false
	_update_shadow()


func hide_ball() -> void:
	active = false
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	visible = false
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	_trail_points.clear()
	_update_trail()
	_update_freeze()
	_update_shadow()


func freeze_in_place() -> void:
	active = false
	held = false
	grabbed = false
	on_table = false
	grabbable = false
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	_update_freeze()
	_update_trail()


func _physics_process(_delta: float) -> void:
	if not simulation_enabled or not active or held or grabbed:
		return
	_step_native_ball(_delta)
	_sample_trail_points()
	_check_play_area()


func _check_play_area() -> void:
	if absf(global_position.x) > GameConstants.ROOM_HALF_X + 2.0 \
			or absf(global_position.z) > GameConstants.ROOM_HALF_Z + 2.0 \
			or global_position.y < -2.0:
		active = false
		_update_freeze()
		left_play_area.emit(global_position)


func _step_native_ball(delta: float) -> void:
	var started := Time.get_ticks_usec()
	var motions: Array[Dictionary] = []
	var by_id: Dictionary = {}
	var active_paddles: Array = paddles
	if active_paddles.is_empty() and _paddle_group_fallback:
		active_paddles = get_tree().get_nodes_in_group("paddle")
	for paddle in active_paddles:
		if not is_instance_valid(paddle) or not paddle.collision_enabled:
			continue
		var pose: Transform3D = paddle.global_transform
		var angular: Vector3 = paddle._commanded_angular_velocity
		var bat_center_of_mass: Vector3 = pose * paddle._local_center_of_mass
		var linear: Vector3 = paddle._commanded_linear_velocity
		# Geometry follows the physics bat. Only measured/commanded velocity
		# powers impact; capture records target and visual poses separately.
		if paddle._tracked_motion:
			linear = paddle._tracked_linear + paddle._tracked_angular.cross(pose.basis * paddle._local_center_of_mass)
			angular = paddle._tracked_angular
		var end_pose := pose
		end_pose.origin += linear * delta
		if angular.length() > 0.00001:
			end_pose.basis = Basis(angular.normalized(), angular.length() * delta) * pose.basis
			end_pose.origin += pose.basis * paddle._local_center_of_mass - end_pose.basis * paddle._local_center_of_mass
		motions.append({"id": paddle.get_instance_id(), "origin": pose.origin,
			"end_origin": end_pose.origin, "rotation": pose.basis.get_rotation_quaternion(),
			"end_rotation": end_pose.basis.get_rotation_quaternion(), "velocity": linear,
			"angular_velocity": angular, "center_of_mass": bat_center_of_mass,
			"front": paddle.front_rubber, "back": paddle.back_rubber})
		by_id[paddle.get_instance_id()] = paddle
	var native_nets: Array = []
	var net_transforms: Array[Transform3D] = []
	var net_nodes: Array = []
	for net in _soft_net_nodes():
		if is_instance_valid(net) and net.has_method("native_solver"):
			net.prepare_native_ball(global_position, global_position + velocity * delta)
			var solver: Variant = net.native_solver()
			if solver != null:
				native_nets.append(solver)
				net_transforms.append(net.global_transform)
				net_nodes.append(net)
	var capture_tick := _collision_capture_enabled and _collision_is_near_paddle(active_paddles, delta)
	var capture_inputs: Dictionary = {}
	if _collision_capture_enabled and _native_ball.has_method("set_collision_capture"):
		_native_ball.set_collision_capture(capture_tick)
	if capture_tick:
		capture_inputs = _collision_tick_inputs(active_paddles, motions, delta)
	var result: Dictionary = _native_ball.step_ball(global_position, velocity, spin, delta,
			gravity_scale, NativePhysics.profile_json(), motions, native_nets, net_transforms)
	if not bool(result.get("valid", false)):
		if capture_tick:
			_record_collision_tick(capture_inputs, result)
		return
	var net_cursor := 0
	for event in result["events"]:
		velocity = event["velocity"]
		spin = event["spin"]
		global_position = Vector3(event["position"]) + Vector3(event["normal"]) * GameConstants.BALL_RADIUS
		if str(event["kind"]) == "net" and net_cursor < result["net_events"].size():
			var net_event: Dictionary = result["net_events"][net_cursor]
			net_cursor += 1
			var net_index := int(net_event["index"])
			if net_index < net_nodes.size():
				net_nodes[net_index].consume_native_contact(self, net_event["position"], net_event["speed"])
		_dispatch_native_contact(event, by_id)
		if not active or held or grabbed or not simulation_enabled:
			break
	if active and not held and not grabbed and simulation_enabled:
		global_position = result["position"]
		velocity = result["velocity"]
		spin = result["spin"]
	_last_velocity = velocity
	_last_spin = spin
	if capture_tick:
		_record_collision_tick(capture_inputs, result)
	if PhysicsTelemetry.enabled():
		PhysicsTelemetry.record("physics_timing", {"duration_us": Time.get_ticks_usec() - started, "backend": "rust"})
		_record_trajectory_sample()


func _collision_is_near_paddle(values: Array, delta: float) -> bool:
	var reach := 0.45 + velocity.length() * delta
	for paddle in values:
		if is_instance_valid(paddle) and global_position.distance_to(paddle.get_blade_global_position()) <= reach:
			return true
	return false


static func _collision_pose(pose: Transform3D) -> Dictionary:
	var pose_rotation := pose.basis.get_rotation_quaternion()
	return {"origin": pose.origin, "rotation_xyzw": [pose_rotation.x, pose_rotation.y, pose_rotation.z, pose_rotation.w]}


func _collision_tick_inputs(values: Array, motions: Array[Dictionary], delta: float) -> Dictionary:
	var profile_text := NativePhysics.profile_json()
	if profile_text != _collision_capture_profile:
		_collision_capture_profile = profile_text
		PhysicsTelemetry.record("collision_profile", {"profile_json": profile_text,
			"ball_radius_m": GameConstants.BALL_RADIUS, "blade_radius_m": GameConstants.PADDLE_RADIUS + 0.002,
			"blade_offset_m": GameConstants.PADDLE_BLADE_OFFSET, "blade_half_thickness_m": GameConstants.PADDLE_HALF_THICKNESS,
			"capture_radius_m": 0.45, "pose_rotation_order": "xyzw", "replay_scope": "ball/paddle; cloth state excluded"})
	var motion_records: Array[Dictionary] = []
	for motion in motions:
		var item := motion.duplicate(true)
		for key in ["rotation", "end_rotation"]:
			var motion_rotation: Quaternion = item[key]
			item[key] = [motion_rotation.x, motion_rotation.y, motion_rotation.z, motion_rotation.w]
		motion_records.append(item)
	var tracking: Array[Dictionary] = []
	for paddle in values:
		if not is_instance_valid(paddle):
			continue
		var visual_pose: Transform3D = paddle._visual_root.global_transform if is_instance_valid(paddle._visual_root) else paddle.global_transform
		tracking.append({"id": paddle.get_instance_id(), "controlled_by": paddle.controlled_by,
			"collision_enabled": paddle.collision_enabled, "tracked_motion": paddle._tracked_motion,
			"physics_pose": _collision_pose(paddle.global_transform), "target_pose": _collision_pose(paddle._target_transform),
			"visual_pose": _collision_pose(visual_pose), "solver_start_pose": _collision_pose(paddle.diagnostic_solver_start),
			"solver_reconciled_pose": _collision_pose(paddle.diagnostic_solver_reconciled),
			"target_sample_us": paddle.diagnostic_target_us, "target_physics_frame": paddle.diagnostic_target_frame,
			"visual_sample_us": paddle.diagnostic_visual_us, "solver_sample_us": paddle.diagnostic_solver_us,
			"solver_physics_frame": paddle.diagnostic_solver_frame, "local_center_of_mass": paddle._local_center_of_mass,
			"tracked_grip_velocity": paddle._tracked_linear, "tracked_angular_velocity": paddle._tracked_angular,
			"commanded_com_velocity": paddle._commanded_linear_velocity, "commanded_angular_velocity": paddle._commanded_angular_velocity,
			"engine_com_velocity": paddle.linear_velocity, "engine_angular_velocity": paddle.angular_velocity,
			"tracking_position_error_m": paddle.tracking_position_error, "tracking_angle_error_rad": paddle.tracking_angle_error})
	return {"sample_us": Time.get_ticks_usec(), "physics_frame": Engine.get_physics_frames(), "ball_id": get_instance_id(), "launch_id": _telemetry_tick,
		"trajectory_segment": _telemetry_segment, "backend": "native", "dt_s": delta, "gravity_scale": gravity_scale,
		"profile_id": NativePhysics.value("profile_id", "unknown"), "ball_before": {"position": global_position, "velocity": velocity, "spin": spin},
		"paddle_motions": motion_records, "tracking": tracking}


func _record_collision_tick(inputs: Dictionary, result: Dictionary) -> void:
	inputs["kernel_result"] = result
	inputs["gameplay_after"] = {"position": global_position, "velocity": velocity, "spin": spin,
		"active": active, "held": held, "simulation_enabled": simulation_enabled}
	PhysicsTelemetry.record("collision_tick", inputs)


func _dispatch_native_contact(event: Dictionary, by_id: Dictionary) -> void:
	var point: Vector3 = event["position"]
	var normal: Vector3 = event["normal"]
	var incoming: Vector3 = event["incoming_velocity"]
	match str(event["kind"]):
		"table":
			last_table_normal = normal
			last_table_position = point
			var side := GameConstants.side_from_x(point.x)
			bounces_since_hit += 1
			last_bounce_side = side
			if side == GameConstants.SIDE_AI:
				ai_bounces_since_hit += 1
			else:
				player_bounces_since_hit += 1
			_record_native_contact("table_bounced", event)
			table_bounced.emit(global_position, absf(incoming.dot(normal)), side)
		"table_edge":
			last_table_normal = normal
			last_table_position = point
			table_edge_touched.emit(global_position, incoming.length(), normal)
		"floor":
			if absf(incoming.y) > 0.20:
				floor_bounced.emit(global_position, absf(incoming.y))
		"net_post":
			notify_net_contact(point, incoming.length())
		"paddle":
			var paddle: Variant = by_id.get(int(event["paddle_id"]))
			if not is_instance_valid(paddle):
				return
			last_contact_normal = normal
			last_contact_position = point
			last_contact_paddle = paddle
			last_hit_incoming_velocity = incoming
			last_hit_incoming_spin = event["incoming_spin"]
			last_hit_paddle_velocity = event["paddle_velocity"]
			last_hit_used_rubber = event["rubber"]
			var relative := incoming + last_hit_incoming_spin.cross(-normal * GameConstants.BALL_RADIUS) - last_hit_paddle_velocity
			last_rubber_normal_speed = maxf(-relative.dot(normal), 0.0)
			last_rubber_tangential_speed = (relative - normal * relative.dot(normal)).length()
			var profile: Dictionary = paddle.rubber_profile_for_normal(normal)
			var response := GameConstants.rubber_contact(normal, incoming, last_hit_incoming_spin, last_hit_paddle_velocity, profile)
			last_rubber_reached_limit = bool(response.get("reached_frictional_limit", false))
			paddle.last_reached_frictional_limit = last_rubber_reached_limit
			paddle.last_rubber_side = "front" if normal.dot(paddle.global_basis.z) >= 0.0 else "back"
			paddle.last_rubber_profile_name = str(profile.get("name", "CUSTOM"))
			paddle.last_surface_restitution = float(response.get("normal_restitution", 0.82))
			paddle.last_lateral_restitution = float(profile.get("lateral_restitution", 0.6773))
			paddle.last_throw_coefficient = float(profile.get("throw_coefficient", 1.0))
			# Native impulses and diagnostics include every recontact. Scoring,
			# bounce counters and AI recovery advance once per continuous stroke.
			_record_native_contact("paddle_hit", event, str(profile.get("name", "balanced")).to_lower())
			if bool(event["new_stroke"]):
				rally_hits += 1
				bounces_since_hit = 0
				player_bounces_since_hit = 0
				ai_bounces_since_hit = 0
				last_bounce_side = 0
				paddle.on_ball_hit(self, global_position, normal)
				paddle_hit.emit(paddle, global_position, last_rubber_normal_speed, normal)
	_native_prediction.clear()
	_telemetry_segment += 1


func _record_native_contact(event_name: String, event: Dictionary, rubber: String = "") -> void:
	if not PhysicsTelemetry.enabled():
		return
	PhysicsTelemetry.record(event_name, {"velocity_in": event["incoming_velocity"], "spin_in": event["incoming_spin"],
		"velocity_out": event["velocity"], "spin_out": event["spin"], "normal": event["normal"],
		"paddle_velocity": event["paddle_velocity"], "rubber": rubber, "position": event["position"],
		"new_stroke": bool(event["new_stroke"])})
	if event_name == "table_bounced" and bool(_native_prediction.get("valid", false)):
		var predicted: Vector3 = _native_prediction["position"]
		var actual: Vector3 = Vector3(event["position"]) + Vector3(event["normal"]) * GameConstants.BALL_RADIUS
		PhysicsTelemetry.record("prediction_actual", {"predicted": predicted, "actual": actual,
			"error_m": predicted.distance_to(actual), "position_convention": "ball_center", "profile": NativePhysics.profile_json()})


func _record_trajectory_sample() -> void:
	PhysicsTelemetry.record("trajectory_sample", {"trajectory_id": "%d:%d:%d" % [get_instance_id(), _telemetry_tick, _telemetry_segment],
		"t": float(Engine.get_physics_frames()) / Engine.physics_ticks_per_second,
		"position": global_position, "velocity": velocity, "spin": spin})
	if _native_prediction.is_empty():
		_native_prediction = Trajectory.evaluate_first_bounce(global_position, velocity, spin)


func _setup_physics_telemetry() -> void:
	if not PhysicsTelemetry.enabled():
		return
	launched.connect(func(_p): _telemetry_tick += 1)
	released.connect(func(_p): _telemetry_tick += 1)


func _exit_tree() -> void:
	PhysicsTelemetry.flush()


func _process(delta: float) -> void:
	if held and _hold_smoothing:
		# 28 ms critically damped-ish follow; the target remains authoritative.
		var weight := 1.0 - exp(-delta / 0.028)
		global_position = global_position.lerp(_hold_target, weight)
		_update_shadow()
	_update_visual_alpha(delta)
	if _ball_material != null:
		var target_emission := 0.35
		if grabbable and visible:
			target_emission = 0.55 + sin(Time.get_ticks_msec() * 0.006) * 0.25
		_ball_material.emission_energy_multiplier = lerpf(
			_ball_material.emission_energy_multiplier, target_emission, 0.15
		)
	_update_trail()
	_update_shadow()


func _build_visuals() -> void:
	var ball_material := StandardMaterial3D.new()
	ball_material.albedo_color = BALL_COLOR
	# Required for the PingBall fade on the mobile Compatibility renderer.
	ball_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ball_material.roughness = 0.32
	ball_material.metallic = 0.0
	ball_material.emission_enabled = true
	ball_material.emission = Color(0.16, 0.18, 0.2)
	ball_material.emission_energy_multiplier = 0.35

	_ball_material = ball_material
	_visual = Node3D.new()
	_visual.name = "BallVisual"
	add_child(_visual)

	var sphere := SphereMesh.new()
	sphere.radius = GameConstants.BALL_RADIUS
	sphere.height = GameConstants.BALL_RADIUS * 2.0
	sphere.radial_segments = 24
	sphere.rings = 12
	var ball_mesh := MeshInstance3D.new()
	ball_mesh.name = "Ball"
	# Static-light optimization reserves layer 2 for moving lit objects.
	# The ball lives beside Arena, so Arena's layer pass cannot reach it.
	ball_mesh.layers = 2
	ball_mesh.mesh = sphere
	ball_mesh.material_override = ball_material
	# The soft contact shadow below is stable in world space; a second
	# real-time shadow map only adds a crawling, double-darkened edge.
	ball_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_visual.add_child(ball_mesh)
	_ball_mesh = ball_mesh

	_trail_mesh = ImmediateMesh.new()
	_trail_material = StandardMaterial3D.new()
	_trail_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_trail_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_trail_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_trail_material.vertex_color_use_as_albedo = true
	_trail_material.vertex_color_is_srgb = true
	_trail_material.albedo_color = Color.WHITE

	_trail_instance = MeshInstance3D.new()
	_trail_instance.name = "BallTrail"
	_trail_instance.mesh = _trail_mesh
	_trail_instance.material_override = _trail_material
	_trail_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_trail_instance.top_level = true
	add_child(_trail_instance)

	var shadow_mesh := QuadMesh.new()
	shadow_mesh.size = Vector2(1.0, 1.0)
	_shadow_material = ShaderMaterial.new()
	var shadow_shader := Shader.new()
	shadow_shader.code = SHADOW_SHADER
	_shadow_material.shader = shadow_shader
	_shadow_material.set_shader_parameter("shadow_color", Color(0.0, 0.0, 0.0, 0.14))
	_shadow = MeshInstance3D.new()
	_shadow.name = "BallShadow"
	_shadow.mesh = shadow_mesh
	_shadow.material_override = _shadow_material
	_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_shadow.top_level = true
	_shadow.rotation.x = -PI * 0.5
	add_child(_shadow)


func _sample_trail_points() -> void:
	var speed := velocity.length()
	if not active or held or speed < TRAIL_MIN_SPEED:
		_trail_points.clear()
		return
	if _trail_points.size() == 0:
		_trail_points.append(global_position)
	else:
		var last_point: Vector3 = _trail_points[_trail_points.size() - 1]
		if last_point.distance_to(global_position) > 0.020:
			_trail_points.append(global_position)
			while _trail_points.size() > TRAIL_MAX_POINTS:
				_trail_points.remove_at(0)


func _update_trail() -> void:
	if not is_instance_valid(_trail_mesh):
		return
	if _visual_alpha <= 0.01:
		if _trail_mesh.get_surface_count() > 0:
			_trail_mesh.clear_surfaces()
		_trail_instance.visible = false
		return
	# Also sample the rendered pose, as before, without losing the intervening
	# physics samples. A camera move still rebuilds the camera-facing ribbon.
	_sample_trail_points()
	if _trail_points.size() < 2:
		if _trail_mesh.get_surface_count() > 0:
			_trail_mesh.clear_surfaces()
		_trail_instance.visible = false
		return
	_trail_mesh.clear_surfaces()
	_trail_instance.visible = true

	var camera := get_viewport().get_camera_3d()
	var camera_position := Vector3(0.0, 1.6, -3.0)
	if camera != null:
		camera_position = camera.global_position

	_trail_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	var point_count := _trail_points.size()
	var inverse_span := 1.0 / float(point_count - 1)
	for i in range(point_count):
		var point: Vector3 = _trail_points[i]
		var previous_point: Vector3 = _trail_points[maxi(i - 1, 0)]
		var next_point: Vector3 = _trail_points[mini(i + 1, point_count - 1)]
		var tangent := next_point - previous_point
		if tangent.length() < 0.0001:
			tangent = Vector3(1.0, 0.0, 0.0)
		var to_camera := camera_position - point
		var side := tangent.cross(to_camera)
		if side.length() < 0.0001:
			side = Vector3(0.0, 0.0, 0.01)
		else:
			side = side.normalized() * lerpf(0.0035, 0.009, float(i) * inverse_span)
		var alpha := lerpf(0.0, TRAIL_MAX_ALPHA, float(i) * inverse_span) * _visual_alpha
		var color := Color(TRAIL_COLOR.r, TRAIL_COLOR.g, TRAIL_COLOR.b, alpha)
		_trail_mesh.surface_set_color(color)
		_trail_mesh.surface_add_vertex(point - side)
		_trail_mesh.surface_set_color(color)
		_trail_mesh.surface_add_vertex(point + side)
	_trail_mesh.surface_end()


func _update_shadow() -> void:
	if not is_instance_valid(_shadow):
		return
	if not visible or (not active and not held):
		_shadow.visible = false
		return
	var pos := global_position
	if pos.y <= 0.01:
		_shadow.visible = false
		return

	var surface_y := 0.006
	if absf(pos.x) <= GameConstants.TABLE_HALF_LENGTH and absf(pos.z) <= GameConstants.TABLE_HALF_WIDTH:
		if pos.y > GameConstants.TABLE_TOP:
			surface_y = GameConstants.TABLE_TOP + 0.006
	var height := maxf(pos.y - surface_y, 0.01)
	var diameter := clampf(0.10 + height * 0.04, 0.10, 0.26)
	_shadow.visible = true
	_shadow.global_position = Vector3(pos.x, surface_y, pos.z)
	_shadow.scale = Vector3(diameter, diameter, 1.0)
	# This soft projected shadow is the ball's only shadow in the lightmapped
	# arena; it stays stable while the headset moves and fades with height.
	var alpha := clampf(0.16 - height * 0.040, 0.025, 0.16) * _visual_alpha
	_shadow.visible = alpha > 0.001
	_shadow_material.set_shader_parameter("shadow_color", Color(0.0, 0.0, 0.0, alpha))
