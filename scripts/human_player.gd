class_name HumanPlayer
extends Node3D

signal pause_requested
signal hand_changed(hand_name: String)
signal serve_ball_grabbed
signal serve_ball_released(velocity: Vector3, spin: Vector3)

const LOCOMOTION_SPEED := 1.25
const TURN_SPEED := PI * 0.75
const PITCH_SPEED := PI * 0.5
const MAX_VIEW_PITCH := PI * 5.0 / 12.0
const STICK_DEADZONE := 0.18
const XR_RIG_POSITION := Vector3(-2.30, 0.0, 0.0)
const XR_RIG_YAW := -PI * 0.5
const SERVE_BALL_OFFSET := Vector3(0.0, 0.026, -0.070)
const GRIP_RAISE_DEGREES := 25.0
const GRIP_INWARD_DEGREES := 10.0
const GRIP_ROLL_DEGREES := 82.0
# The native kernel only reports completed strokes, so the gate can sit at a
# real touch. Typical human rally impacts are about 2.5-6.5 m/s (p99 ~6.6) and
# clean smashes approach 10 m/s; scaling to 18 m/s left every normal hit at
# 6-15% amplitude for ~15 ms, which is below what a PICO linear motor renders.
const PADDLE_HAPTIC_MIN_SPEED := 0.4
const PADDLE_HAPTIC_FULL_SPEED := 10.0
# PICO 4's wideband controller motor is specified around 50-500 Hz. A concrete
# frequency inside that band is more portable than asking the runtime for its
# default with 0 Hz (some runtimes ignore the default path for short pulses).
const PADDLE_HAPTIC_FREQUENCY := 160.0
const PADDLE_HAPTIC_MIN_AMPLITUDE := 0.18
const PADDLE_HAPTIC_MAX_AMPLITUDE := 1.0
const PADDLE_HAPTIC_MIN_DURATION := 0.035
const PADDLE_HAPTIC_MAX_DURATION := 0.085

var ball = null
var paddle: Paddle
var camera: Camera3D
var xr_origin: XROrigin3D
var left_controller: XRController3D
var right_controller: XRController3D
var left_aim: XRController3D
var right_aim: XRController3D
var offhand_controller: XRController3D
var dominant_controller: XRController3D
var paddle_hand := "right"
var lab_mode := false
var _serve_indicator = null
var _offhand_velocity := Vector3.ZERO
var _offhand_angular_velocity := Vector3.ZERO
var _rig_velocity := Vector3.ZERO
var _rig_angular_velocity := Vector3.ZERO
var _offhand_previous_position := Vector3.ZERO
var _offhand_previous_basis := Basis.IDENTITY
var _has_offhand_previous := false
var _serve_ball_available := false
var _holding_serve_ball := false
var _grab_cooldown := 0.0
var _summon_down := false
var _serve_blocked_until_release := false
var _locomotion_enabled := true
var _paused := false
var _gameplay_visible := true


func configure(ball_ref = null) -> void:
	ball = ball_ref


func _ready() -> void:
	_build_xr()


func _build_xr() -> void:
	xr_origin = XROrigin3D.new()
	xr_origin.name = "XROrigin"
	xr_origin.current = true
	xr_origin.position = XR_RIG_POSITION
	xr_origin.rotation.y = XR_RIG_YAW
	add_child(xr_origin)
	var xr_camera := XRCamera3D.new()
	xr_camera.name = "XRCamera"
	xr_camera.position = Vector3(0.0, 1.65, 0.0)
	xr_camera.near = 0.01
	xr_camera.far = 60.0
	xr_camera.current = true
	xr_origin.add_child(xr_camera)
	camera = xr_camera
	left_controller = _make_controller("LeftController", &"left_hand", &"grip")
	right_controller = _make_controller("RightController", &"right_hand", &"grip")
	left_aim = _make_controller("LeftAim", &"left_hand", &"aim")
	right_aim = _make_controller("RightAim", &"right_hand", &"aim")
	left_controller.button_pressed.connect(_on_controller_button_pressed.bind(left_controller))
	right_controller.button_pressed.connect(_on_controller_button_pressed.bind(right_controller))
	paddle = Paddle.new()
	paddle.name = "PlayerPaddle"
	paddle.setup(GameConstants.SIDE_PLAYER, "human")
	add_child(paddle)
	_serve_indicator = preload("res://scripts/serve_indicator.gd").new()
	_serve_indicator.name = "ServeIndicator"
	add_child(_serve_indicator)
	_attach_paddle_to_hand(paddle_hand, true)


func _make_controller(node_name: String, tracker_name: StringName, pose_name: StringName) -> XRController3D:
	var controller := XRController3D.new()
	controller.name = node_name
	controller.tracker = tracker_name
	controller.pose = pose_name
	xr_origin.add_child(controller)
	return controller


func _paddle_offset_transform(hand_sign: float = 1.0) -> Transform3D:
	var ray_mount := Basis(Vector3.RIGHT, Vector3.FORWARD, Vector3.UP)
	var raised := Basis(Vector3.RIGHT, deg_to_rad(GRIP_RAISE_DEGREES))
	var on_edge := Basis(Vector3.FORWARD, deg_to_rad(GRIP_ROLL_DEGREES) * hand_sign)
	var base := raised * on_edge * ray_mount
	# Inward means turning the RUBBER around its vertical/in-plane axis,
	# not swinging the shaft inward around the butt. Keep shaft direction.
	var inward := Basis(Vector3.UP, deg_to_rad(GRIP_INWARD_DEGREES) * hand_sign)
	var mount_basis := base * inward
	return Transform3D(mount_basis, -(mount_basis * Vector3(0.0, 0.040, 0.0)))


func _paddle_transform_from_poses(grip_transform: Transform3D, aim_transform: Transform3D,
		hand_sign: float = 1.0) -> Transform3D:
	return Transform3D(aim_transform.basis.orthonormalized(), grip_transform.origin) \
			* _paddle_offset_transform(hand_sign)


func _controller_paddle_transform(controller: XRController3D) -> Transform3D:
	var aim := right_aim if controller == right_controller else left_aim
	var pointing := aim.global_transform if aim != null and aim.get_is_active() else controller.global_transform
	return _paddle_transform_from_poses(controller.global_transform, pointing,
			1.0 if controller == right_controller else -1.0)


func _apply_paddle_offset() -> void:
	if paddle == null or dominant_controller == null:
		return
	var target := _controller_paddle_transform(dominant_controller)
	var pose := dominant_controller.get_pose()
	paddle.collision_enabled = _can_use_paddle_physics()
	if dominant_controller.get_is_active() and pose != null and pose.has_tracking_data:
		var world_basis := xr_origin.global_basis.orthonormalized()
		var wrist_velocity := _rig_angular_velocity + world_basis * pose.angular_velocity
		var origin_velocity := _rig_velocity + world_basis * pose.linear_velocity \
				+ _rig_angular_velocity.cross(dominant_controller.global_position - xr_origin.global_position) \
				+ wrist_velocity.cross(target.origin - dominant_controller.global_position)
		paddle.set_tracked_target(target, origin_velocity, wrist_velocity)
	else:
		paddle.set_target_transform(target)


func _attach_paddle_to_hand(hand_name: String, initial: bool = false) -> void:
	var restore_serve := _serve_ball_available or _holding_serve_ball
	cancel_serve_hold()
	paddle_hand = hand_name
	dominant_controller = right_controller if hand_name == "right" else left_controller
	offhand_controller = left_controller if hand_name == "right" else right_controller
	_apply_paddle_offset()
	paddle.set_target_transform(_controller_paddle_transform(dominant_controller), true)
	paddle.reset_motion()
	_refresh_offhand_tracking()
	if restore_serve and ball != null:
		set_serve_ball_available(true)
	_refresh_gameplay_visibility()
	if not initial:
		hand_changed.emit(paddle_hand)


func _get_active_free_controller() -> XRController3D:
	# Serving always belongs to the non-racket hand. Never silently switch
	# to the racket controller when offhand tracking is lost.
	return offhand_controller


func _get_palm_world_position() -> Vector3:
	if offhand_controller == null:
		return Vector3(-1.6, 1.15, -0.3)
	return offhand_controller.to_global(SERVE_BALL_OFFSET)


func get_serve_ball_spot() -> Vector3:
	return _get_palm_world_position()


func set_serve_ball_available(value: bool) -> void:
	_serve_ball_available = value
	_grab_cooldown = 0.0
	if ball != null:
		ball.set_grabbable(value)
	_refresh_serve_preview(_get_palm_world_position())


func _refresh_serve_preview(palm_position: Vector3) -> void:
	var waiting := _serve_ball_available and not _holding_serve_ball \
			and not _paused and _gameplay_visible and ball != null
	if waiting:
		if not ball.held or not ball.visible:
			ball.hold_at(palm_position)
		else:
			ball.update_held_position(palm_position)
		ball.set_grabbable(true)
	if _serve_indicator != null:
		_serve_indicator.set_active(waiting and not _summon_down, palm_position)


func cancel_serve_hold() -> void:
	if (_holding_serve_ball or _serve_ball_available) and ball != null:
		ball.cancel_grab()
		ball.hide_ball()
	_holding_serve_ball = false
	_serve_ball_available = false
	_summon_down = false
	_refresh_serve_preview(_get_palm_world_position())


func is_holding_serve_ball() -> bool:
	return _holding_serve_ball


func toggle_paddle_hand() -> void:
	_attach_paddle_to_hand("left" if paddle_hand == "right" else "right")
	haptic_pulse(0.3)


func set_paddle_hand(hand_name: String) -> void:
	if hand_name in ["left", "right"] and hand_name != paddle_hand:
		_attach_paddle_to_hand(hand_name)


func recenter() -> void:
	var primary := XRServer.primary_interface
	if primary != null and primary.is_initialized():
		XRServer.center_on_hmd(XRServer.RESET_BUT_KEEP_TILT, true)
	xr_origin.position = XR_RIG_POSITION
	xr_origin.rotation = Vector3(0.0, XR_RIG_YAW, 0.0)
	_rig_velocity = Vector3.ZERO
	_rig_angular_velocity = Vector3.ZERO
	_apply_paddle_offset()
	paddle.reset_motion()
	_refresh_offhand_tracking()


func get_offhand_velocity() -> Vector3:
	return _offhand_velocity


static func _paddle_hit_haptic_parameters(impact_speed: float) -> Vector2:
	# x = amplitude, y = seconds. Input is the real relative normal speed in m/s.
	if not is_finite(impact_speed) or impact_speed <= PADDLE_HAPTIC_MIN_SPEED:
		return Vector2.ZERO
	var weight := clampf(inverse_lerp(PADDLE_HAPTIC_MIN_SPEED,
			PADDLE_HAPTIC_FULL_SPEED, impact_speed), 0.0, 1.0)
	return Vector2(
			lerpf(PADDLE_HAPTIC_MIN_AMPLITUDE, PADDLE_HAPTIC_MAX_AMPLITUDE, weight),
			lerpf(PADDLE_HAPTIC_MIN_DURATION, PADDLE_HAPTIC_MAX_DURATION, weight))


func haptic_paddle_hit(impact_speed: float) -> void:
	var pulse := _paddle_hit_haptic_parameters(impact_speed)
	if pulse == Vector2.ZERO or dominant_controller == null or not dominant_controller.get_is_active():
		return
	# Only the controller holding the paddle is the dominant controller here.
	dominant_controller.trigger_haptic_pulse("haptic", PADDLE_HAPTIC_FREQUENCY,
			pulse.x, pulse.y, 0.0)


func haptic_pulse(strength: float) -> void:
	if dominant_controller != null and dominant_controller.get_is_active():
		dominant_controller.trigger_haptic_pulse("haptic", 72.0, clampf(strength, 0.12, 1.0), 0.07, 0.0)


func haptic_toss() -> void:
	if offhand_controller != null and offhand_controller.get_is_active():
		offhand_controller.trigger_haptic_pulse("haptic", 60.0, 0.40, 0.06, 0.0)


func _can_use_paddle_physics() -> bool:
	return _gameplay_visible and not _paused and dominant_controller != null \
			and (dominant_controller.get_is_active() or DisplayServer.get_name() == "headless")


func _refresh_gameplay_visibility() -> void:
	if paddle != null:
		paddle.visible = _gameplay_visible
		paddle.freeze = _paused or not _gameplay_visible
		paddle.collision_enabled = _can_use_paddle_physics()
	_refresh_serve_preview(_get_palm_world_position())


func set_gameplay_visible(value: bool) -> void:
	if _gameplay_visible != value:
		block_serve_until_release()
	_gameplay_visible = value
	_refresh_gameplay_visibility()
	if paddle != null:
		paddle.reset_motion()


func block_serve_until_release() -> void:
	# Clear a held ball without tossing it. Even an already-held menu trigger
	# must be released before the next press can summon a gameplay ball.
	_serve_blocked_until_release = true
	if _holding_serve_ball and ball != null:
		ball.cancel_grab()
		ball.hide_ball()
	_holding_serve_ball = false


func set_paused(value: bool) -> void:
	if _paused != value:
		block_serve_until_release()
	_paused = value
	# Locomotion remains available in menus/pre-game; disable it explicitly if desired.
	_refresh_gameplay_visibility()
	if paddle != null:
		paddle.reset_motion()
	_refresh_offhand_tracking()


func set_locomotion_enabled(value: bool) -> void:
	_locomotion_enabled = value


func set_lab_mode(value: bool) -> void:
	lab_mode = value


func _process(delta: float) -> void:
	_grab_cooldown = maxf(0.0, _grab_cooldown - delta)
	paddle.update_visual_transform(_controller_paddle_transform(dominant_controller))


func _physics_process(delta: float) -> void:
	_update_vr_locomotion(delta)
	_apply_paddle_offset()
	_update_offhand_velocity(delta)
	_update_serve_interaction(delta)


func _refresh_offhand_tracking() -> void:
	_offhand_previous_position = _get_palm_world_position()
	_offhand_previous_basis = offhand_controller.global_basis if offhand_controller != null else Basis.IDENTITY
	_offhand_velocity = Vector3.ZERO
	_offhand_angular_velocity = Vector3.ZERO
	_has_offhand_previous = true


func _update_offhand_velocity(delta: float) -> void:
	if offhand_controller == null:
		return
	var current := _get_palm_world_position()
	var current_basis := offhand_controller.global_basis.orthonormalized()
	if _has_offhand_previous and delta > 0.0:
		var weight := 1.0 - exp(-delta / 0.012)
		_offhand_velocity = _offhand_velocity.lerp(((current - _offhand_previous_position) / delta).limit_length(9.0), weight)
		var rotation_delta := current_basis.get_rotation_quaternion() * _offhand_previous_basis.get_rotation_quaternion().inverse()
		if rotation_delta.w < 0.0:
			rotation_delta = -rotation_delta
		var angular := Vector3.ZERO
		if rotation_delta.get_angle() > 0.00005:
			angular = rotation_delta.get_axis() * rotation_delta.get_angle() / delta
		_offhand_angular_velocity = _offhand_angular_velocity.lerp(angular.limit_length(35.0), weight)
	var pose := offhand_controller.get_pose()
	if offhand_controller.get_is_active() and pose != null and pose.has_tracking_data:
		var world_basis := xr_origin.global_basis.orthonormalized()
		_offhand_angular_velocity = _rig_angular_velocity + world_basis * pose.angular_velocity
		_offhand_velocity = _rig_velocity + world_basis * pose.linear_velocity \
				+ _rig_angular_velocity.cross(offhand_controller.global_position - xr_origin.global_position) \
				+ _offhand_angular_velocity.cross(current - offhand_controller.global_position)
	_offhand_previous_position = current
	_offhand_previous_basis = current_basis
	_has_offhand_previous = true


func _get_grab_input() -> float:
	if offhand_controller == null:
		return 0.0
	var analog := maxf(offhand_controller.get_float("trigger"), offhand_controller.get_float("grip"))
	if offhand_controller.is_button_pressed("trigger_click") \
			or offhand_controller.is_button_pressed("grip_click"):
		return 1.0
	return analog


func _update_serve_interaction(_delta: float) -> void:
	if offhand_controller == null:
		return
	if not offhand_controller.get_is_active() and DisplayServer.get_name() != "headless":
		return
	var release_threshold := 0.15 if _serve_blocked_until_release else 0.60
	_process_serve_input(_get_grab_input() > release_threshold, _get_palm_world_position())


func _process_serve_input(pressed: bool, palm_position: Vector3) -> void:
	# The ball is already visible at the free hand. A fresh trigger/grip press
	# takes hold; release after lifting tosses it with the measured hand velocity.
	var newly_pressed := pressed and not _summon_down
	_summon_down = pressed
	_refresh_serve_preview(palm_position)
	if _serve_blocked_until_release:
		if not pressed:
			_serve_blocked_until_release = false
		return
	if _paused or not _gameplay_visible or ball == null or _grab_cooldown > 0.0:
		return
	if not _holding_serve_ball:
		if not _serve_ball_available or not newly_pressed:
			return
		ball.set_grabbable(true)
		ball.grab_into_hand(palm_position)
		_holding_serve_ball = true
		serve_ball_grabbed.emit()
		haptic_toss()
		return
	ball.update_grabbed_position(palm_position)
	if not pressed:
		var release_velocity := _offhand_velocity.limit_length(8.0)
		_holding_serve_ball = false
		_serve_ball_available = false
		ball.release_from_hand(palm_position, release_velocity, Vector3.ZERO)
		serve_ball_released.emit(release_velocity, Vector3.ZERO)
		_grab_cooldown = 0.12
		haptic_toss()


func _update_vr_locomotion(delta: float) -> void:
	var left_stick := left_controller.get_vector2("primary") if left_controller != null else Vector2.ZERO
	var right_stick := right_controller.get_vector2("primary") if right_controller != null else Vector2.ZERO
	apply_locomotion_input(left_stick, right_stick, delta)


static func _stick_axis(value: float) -> float:
	if absf(value) <= STICK_DEADZONE:
		return 0.0
	return signf(value) * clampf((absf(value) - STICK_DEADZONE) / (1.0 - STICK_DEADZONE), 0.0, 1.0)


func apply_locomotion_input(left_stick: Vector2, right_stick: Vector2, delta: float) -> void:
	# Public, deterministic input seam: physical left always moves; physical right
	# always turns, independently of paddle hand, pause and gameplay visibility.
	_rig_velocity = Vector3.ZERO
	_rig_angular_velocity = Vector3.ZERO
	if not _locomotion_enabled or xr_origin == null or camera == null or delta <= 0.0:
		return
	var before := xr_origin.global_transform
	var turn := Vector2(_stick_axis(right_stick.x), _stick_axis(right_stick.y))
	if turn != Vector2.ZERO:
		var head_pivot := camera.global_position
		var view_rotation := xr_origin.global_basis.orthonormalized().get_euler()
		view_rotation.y -= turn.x * TURN_SPEED * delta
		view_rotation.x = clampf(view_rotation.x + turn.y * PITCH_SPEED * delta,
				-MAX_VIEW_PITCH, MAX_VIEW_PITCH)
		# Keep a stable yaw/pitch tracking frame rather than accumulating roll.
		xr_origin.global_basis = Basis.from_euler(view_rotation)
		xr_origin.global_position += head_pivot - camera.global_position
	var stick := Vector2(_stick_axis(left_stick.x), _stick_axis(left_stick.y)).limit_length(1.0)
	if stick != Vector2.ZERO:
		var forward := -Vector3(camera.global_basis.z.x, 0.0, camera.global_basis.z.z)
		if forward.length_squared() < 0.0001:
			forward = -Vector3(xr_origin.global_basis.z.x, 0.0, xr_origin.global_basis.z.z)
		forward = forward.normalized()
		var right := forward.cross(Vector3.UP)
		var movement := (right * stick.x + forward * stick.y) * LOCOMOTION_SPEED * delta
		# Bound the head, not the origin: rotation about an offset tracked head
		# must not translate the user's head when close to a room boundary.
		var head_position := camera.global_position
		var destination := head_position + movement
		destination.x = clampf(destination.x, -5.2, -1.55)
		destination.z = clampf(destination.z, -3.4, 3.4)
		xr_origin.global_position += destination - head_position
	_rig_velocity = (xr_origin.global_position - before.origin) / delta
	var rotation_delta := xr_origin.global_basis.get_rotation_quaternion() \
			* before.basis.get_rotation_quaternion().inverse()
	if rotation_delta.w < 0.0:
		rotation_delta = -rotation_delta
	if rotation_delta.get_angle() > 0.00005:
		_rig_angular_velocity = rotation_delta.get_axis() * rotation_delta.get_angle() / delta


func _on_controller_button_pressed(button_name: String, _controller: XRController3D) -> void:
	if button_name in ["ax_button", "by_button", "a_button", "b_button", "x_button", "y_button",
			"menu_button", "select_button"]:
		pause_requested.emit()
