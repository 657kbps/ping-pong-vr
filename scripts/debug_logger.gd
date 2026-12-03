class_name DebugLogger
extends Node

# Debug logging system for VR Table Tennis physics, tracking, and feel analysis.
# Only enabled in debug builds (OS.is_debug_build()) or when launched with --debug-log.
# Logs to an app-scoped, per-session Android file; desktop uses the project log.

const LOG_FILE_RES := "res://debug_session.log"
const LOG_FILE_USER := "user://debug_session.log"
const TELEMETRY_INTERVAL := 0.10 # 10 Hz telemetry during live points
const NEAR_MISS_THRESHOLD := 0.35 # 35 cm distance to track near misses
const CONSOLE_TAGS := ["INIT", "SYSTEM", "SERVE_GRAB", "SERVE_RELEASE", "PADDLE_HIT", "NEAR_MISS", "POINT_AWARDED", "GAME_OVER"]
const CONSOLE_PREFIXES := ["ONLINE_", "SESSION_", "VOICE_", "PINGBALL_", "REMOTE_", "MENU_", "AUDIO_", "NET_"]

var enabled := false
var log_path := ""

var _file: FileAccess
var _main: Node3D
var _human: HumanPlayer
var _ai: AIPlayer
var _ball: PingPongBall
var _match: MatchController
var _vr_mode := false

var _telemetry_timer := 0.0
var _prev_ball_vel := Vector3.ZERO
var _prev_ball_spin := Vector3.ZERO
var _prev_ball_pos := Vector3.ZERO
var _tracking_near_miss := false
var _min_near_miss_dist := 999.0
var _near_miss_ball_pos := Vector3.ZERO
var _near_miss_paddle_pos := Vector3.ZERO
var _near_miss_rel_vel := Vector3.ZERO
var _near_miss_paddle_transform := Transform3D.IDENTITY
var _near_miss_target_transform := Transform3D.IDENTITY
var _hit_occurred_in_flyby := false


func _ready() -> void:
	set_physics_process(enabled and _file != null)


func setup(main_ref: Node3D, human_ref: HumanPlayer, ai_ref: AIPlayer,
		ball_ref: PingPongBall, match_ref: MatchController, vr: bool) -> void:
	set_physics_process(false)
	_main = main_ref
	_human = human_ref
	_ai = ai_ref
	_ball = ball_ref
	_match = match_ref
	_vr_mode = vr

	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	enabled = AppBuild.diagnostics_allowed() and (OS.is_debug_build() or OS.has_feature("debug") or args.has("--debug-log") or args.has("--log"))
	# Automated suites instantiate the main scene too.  Never let a test run
	# append synthetic 0.3 s sessions to the player's real telemetry log.
	if args.has("--no-debug-log") or args.has("--run-tests"):
		enabled = false
	var scene := get_tree().current_scene
	if scene != null and scene.scene_file_path.begins_with("res://tests/"):
		enabled = false
	if not enabled:
		return

	_open_log_file()
	if _file == null:
		enabled = false
		return

	_log_header()
	_connect_signals()
	set_physics_process(true)


func _exit_tree() -> void:
	if _file != null:
		_log("SYSTEM", "Session ended. Total runtime: %.2f s" % (Time.get_ticks_msec() / 1000.0))
		_file.flush()
		_file.close()
		_file = null


func _open_log_file() -> void:
	if OS.has_feature("android"):
		var android_directory := AppBuild.android_files_dir().path_join("debug_logs")
		var error := DirAccess.make_dir_recursive_absolute(android_directory)
		if error == OK:
			var session := "%s-%s" % [int(Time.get_unix_time_from_system()), Time.get_ticks_usec()]
			log_path = "%s/%s.log" % [android_directory, session]
			_file = FileAccess.open(log_path, FileAccess.WRITE)
			if _file != null:
				print("[DebugLogger] Active -> ", log_path)
				return
		push_warning("Android diagnostic log unavailable; falling back to user storage")
	var path_to_use := LOG_FILE_RES
	if FileAccess.file_exists(LOG_FILE_RES):
		var check := FileAccess.open(LOG_FILE_RES, FileAccess.READ)
		if check != null:
			if check.get_length() > 3000000:
				check.close()
				_file = FileAccess.open(LOG_FILE_RES, FileAccess.WRITE)
			else:
				check.close()
				_file = FileAccess.open(LOG_FILE_RES, FileAccess.READ_WRITE)
				if _file != null:
					_file.seek_end()
	else:
		_file = FileAccess.open(LOG_FILE_RES, FileAccess.WRITE)

	if _file == null:
		path_to_use = LOG_FILE_USER
		_file = FileAccess.open(LOG_FILE_USER, FileAccess.WRITE)

	if _file != null:
		log_path = ProjectSettings.globalize_path(path_to_use)
		print("[DebugLogger] Active -> ", log_path)


func _log_header() -> void:
	_log("SYSTEM", "=== PING PONG VR TELEMETRY & PHYSICS DEBUG LOG ===")
	_log("SYSTEM", "Timestamp: %s" % Time.get_datetime_string_from_system())
	_log("SYSTEM", "OS: %s | CPU: %s | Model: %s" % [OS.get_name(), OS.get_processor_name(), OS.get_model_name()])
	_log("SYSTEM", "VR Mode: %s" % ("OpenXR Stereo" if _vr_mode else "Headless validation"))
	var xr_interface := XRServer.find_interface("OpenXR")
	if xr_interface != null:
		_log("SYSTEM", "XR Interface: %s (initialized=%s)" % [xr_interface.get_name(), xr_interface.is_initialized()])
	_log("SYSTEM", "Contact model: oriented approach gate + pre-solve commanded bat velocity; contact episodes with geometric separation; hit snapshots v3; two-sided shape-swept pose correction")
	_log("SYSTEM", "Physics rate: %d Hz | Rust ball/net solver; Jolt paddle body and controller tracking" % [
		Engine.physics_ticks_per_second
	])
	_log("SYSTEM", "Jolt limits: max_linear=%.1f m/s max_angular=%.1f rad/s | bounce_threshold=%.3f m/s | penetration_slop=%.4f m" % [
		float(ProjectSettings.get_setting("physics/jolt_physics_3d/limits/max_linear_velocity", 500.0)),
		float(ProjectSettings.get_setting("physics/jolt_physics_3d/limits/max_angular_velocity", 47.1239)),
		float(ProjectSettings.get_setting("physics/jolt_physics_3d/simulation/bounce_velocity_threshold", 1.0)),
		float(ProjectSettings.get_setting("physics/jolt_physics_3d/simulation/penetration_slop", 0.02))
	])
	_log("SYSTEM", "Constants: TABLE_RESTITUTION=%.3f TABLE_FRICTION=%.3f PADDLE_RESTITUTION=%.3f AIR_DRAG_REF=%.4f MAGNUS_REF=%.5f SPIN_DECAY=%.3f" % [
		GameConstants.TABLE_RESTITUTION, GameConstants.TABLE_FRICTION,
		GameConstants.PADDLE_RESTITUTION,
		GameConstants.AIR_DRAG, GameConstants.MAGNUS_COEFF, GameConstants.SPIN_DECAY
	])
	_log("SYSTEM", "Air curves: drag 5 m/s=%.4f 15 m/s=%.4f 30 m/s=%.4f | magnus 5 m/s=%.5f 30 m/s=%.5f" % [
		GameConstants.drag_coefficient(5.0), GameConstants.drag_coefficient(15.0),
		GameConstants.drag_coefficient(30.0),
		GameConstants.magnus_coefficient(5.0, Vector3.ZERO),
		GameConstants.magnus_coefficient(30.0, Vector3.ZERO)
	])
	if _human != null and _human.paddle != null:
		var p := _human.paddle
		var front := p.front_rubber
		var back := p.back_rubber
		_log("CONFIG", "Rubber: preset=%s | front=%s e0=%.3f e_inf=%.3f mu=%.3f e_lat=%.4f throw=%.3f | back=%s e0=%.3f e_inf=%.3f mu=%.3f e_lat=%.4f throw=%.3f" % [
			p.rubber_preset_name,
			str(front.get("name", "?")), float(front.get("restitution_at_rest", 0.0)),
			float(front.get("restitution_at_speed", 0.0)), float(front.get("friction", 0.0)),
			float(front.get("lateral_restitution", 0.0)), float(front.get("throw_coefficient", 1.0)),
			str(back.get("name", "?")), float(back.get("restitution_at_rest", 0.0)),
			float(back.get("restitution_at_speed", 0.0)), float(back.get("friction", 0.0)),
			float(back.get("lateral_restitution", 0.0)), float(back.get("throw_coefficient", 1.0))
		])
	if _human != null and _human.paddle != null:
		var p := _human.paddle
		_log("CONFIG", "Human Paddle Setup: hand=%s mount_rel_rot_deg=(%s) | local +Y=handle, local +Z=face | blade_offset=%.3f m mass=%.3f kg" % [
			_human.paddle_hand, _rot_deg(_human._paddle_offset_transform(
					1.0 if _human.paddle_hand == "right" else -1.0).basis),
			GameConstants.PADDLE_BLADE_OFFSET, p.mass
		])
	_log("CONFIG", "Rubber face mapping: front=red local+Z, back=black local-Z; identical collision geometry")
	_log("CONFIG", "Shakehand mount: raise=%.1f inward=%.1f mirrored_roll=%.1f degrees | aim reference + fixed local offset" % [
		HumanPlayer.GRIP_RAISE_DEGREES, HumanPlayer.GRIP_INWARD_DEGREES, HumanPlayer.GRIP_ROLL_DEGREES])
	_file.flush()


func _connect_signals() -> void:
	if _ai != null:
		_ai.diagnostics_enabled = true
		_ai.decision.connect(func(event: String, details: String):
			_log("AI_DECISION", "%s %s" % [event, details])
		)
	if _ball != null:
		_ball.table_bounced.connect(_on_table_bounced)
		_ball.table_edge_touched.connect(_on_table_edge_touched)
		_ball.net_touched.connect(_on_net_touched)
		_ball.floor_bounced.connect(_on_floor_bounced)
		_ball.paddle_hit.connect(_on_paddle_hit)

	if _human != null:
		_human.serve_ball_grabbed.connect(_on_serve_ball_grabbed)
		_human.serve_ball_released.connect(_on_serve_ball_released)
		_human.hand_changed.connect(func(hand): _log("EVENT", "Paddle hand changed to: %s" % hand))

	if _match != null:
		_match.phase_changed.connect(func(p): _log("PHASE", "Phase changed to: %s" % _match_phase_name(p)))
		_match.point_awarded.connect(_on_point_awarded)
		_match.game_over.connect(func(winner): _log("GAME_OVER", "Winner: %s | Final: %d - %d" % [
			"PLAYER" if winner == GameConstants.SIDE_PLAYER else "AI", _match.player_score, _match.ai_score
		]))


func _physics_process(delta: float) -> void:
	if not enabled or _ball == null:
		return

	# Remember ball velocity right before simulation step for impact deltas:
	if _ball.active:
		_prev_ball_vel = _ball.velocity
		_prev_ball_spin = _ball.spin
		_prev_ball_pos = _ball.global_position

		_update_near_miss_tracking()

		# Periodic 10 Hz telemetry during live rally/toss:
		_telemetry_timer -= delta
		if _telemetry_timer <= 0.0:
			_telemetry_timer = TELEMETRY_INTERVAL
			_log_telemetry_snapshot()
	else:
		_tracking_near_miss = false
		_min_near_miss_dist = 999.0


func _log_telemetry_snapshot() -> void:
	if _match == null or (_match.phase != MatchController.Phase.TOSS and _match.phase != MatchController.Phase.RALLY):
		return

	var hmd_pos := Vector3.ZERO
	if _human != null and _human.camera != null:
		hmd_pos = _human.camera.global_position

	var ctrl_pos := Vector3.ZERO
	var ctrl_vel := Vector3.ZERO
	var dominant := _human.dominant_controller if _human != null else null
	if dominant != null:
		ctrl_pos = dominant.global_position
		if dominant.has_method("get_pose"):
			var pose: XRPose = dominant.get_pose()
			if pose != null and pose.has_tracking_data:
				var xr_origin := dominant.get_parent() as XROrigin3D
				var ob := xr_origin.global_basis if xr_origin != null else Basis.IDENTITY
				ctrl_vel = ob * pose.linear_velocity

	var paddle_blade_pos := Vector3.ZERO
	var paddle_normal := Vector3.ZERO
	var paddle_handle := Vector3.ZERO
	var paddle_vel := Vector3.ZERO
	var ball_local := Vector3.ZERO
	var radial := 0.0
	var relative_speed := 0.0
	if _human != null and _human.paddle != null:
		var pad := _human.paddle
		paddle_blade_pos = pad.get_blade_global_position()
		paddle_normal = pad.global_basis.z.normalized()
		paddle_handle = pad.global_basis.y.normalized()
		paddle_vel = pad.get_contact_velocity(paddle_blade_pos)
		ball_local = pad.global_transform.affine_inverse() * _ball.global_position
		radial = Vector2(ball_local.x, ball_local.y - GameConstants.PADDLE_BLADE_OFFSET).length()
		relative_speed = (_ball.velocity - pad.get_contact_velocity(_ball.global_position)).length()

	_log("TELEMETRY", "phase=%s ball_p=(%s) ball_v=(%s) spd=%.2f spin=(%s) | hmd_p=(%s) hmd_deg=(%s) | ctrl_p=(%s) ctrl_deg=(%s) ctrl_v=(%s) | pad_blade=(%s) pad_norm=(%s) pad_handle=(%s) pad_v=(%s) | ball_local=(%s) radial=%.3f rel_spd=%.2f" % [
		_match_phase_name(_match.phase),
		_v3(_ball.global_position), _v3(_ball.velocity), _ball.velocity.length(), _v3(_ball.spin),
		_v3(hmd_pos), _rot_deg(_human.camera.global_basis if _human != null and _human.camera != null else Basis.IDENTITY),
		_v3(ctrl_pos), _rot_deg(dominant.global_basis if dominant != null else Basis.IDENTITY), _v3(ctrl_vel),
		_v3(paddle_blade_pos), _v3(paddle_normal), _v3(paddle_handle), _v3(paddle_vel),
		_v3(ball_local), radial, relative_speed
	])

	if _ai != null and _ai.paddle != null:
		var ai_pad := _ai.paddle
		var ai_target := ai_pad._target_transform * Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)
		_log("AI_MOTION", "phase=%s blade=(%s) target_error_mm=%.1f velocity=(%s) normal=(%s) grip=(%s) shaft=(%s) angular=(%s) hand=%s planned_v=(%s) driver_v=(%s) remaining=%.4f" % [
			AIPlayer.Phase.keys()[_ai.phase], _v3(ai_pad.get_blade_global_position()),
			ai_target.distance_to(ai_pad.get_blade_global_position()) * 1000.0,
			_v3(ai_pad.get_contact_velocity(ai_pad.get_blade_global_position())), _v3(ai_pad.global_basis.z),
			_v3(ai_pad.global_position), _v3(ai_pad.global_basis.y), _v3(ai_pad._commanded_angular_velocity),
			"backhand" if _ai._backhand else "forehand", _v3(_ai._stroke_velocity), _v3(_ai._motion.velocity),
			_ai._contact_at - _ai._time])
	if _human != null and _human.paddle != null:
		var pad := _human.paddle
		var target_blade := pad._target_transform * Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)
		_log("TRACKING", "physics_target_error_mm=%.1f controller_active=%s offhand_v=(%s) offhand_w=(%s)" % [
				1000.0 * target_blade.distance_to(pad.get_blade_global_position()),
				dominant.get_is_active() if dominant != null else false,
				_v3(_human._offhand_velocity), _v3(_human._offhand_angular_velocity)])
		_log("RACKET_MOTION", "raw_grip_v=(%s) raw_w=(%s) solver_com_v=(%s) pose_error_mm=%.1f angle_error_deg=%.1f rubber_e=%.3f rubber_e_lat=%.3f rubber_throw=%.3f rubber_side=%s rubber_profile=%s" % [
			_v3(pad._tracked_linear), _v3(pad._tracked_angular), _v3(pad.linear_velocity),
			pad.tracking_position_error * 1000.0, rad_to_deg(pad.tracking_angle_error),
			pad.last_surface_restitution, pad.last_lateral_restitution,
			pad.last_throw_coefficient, pad.last_rubber_side, pad.last_rubber_profile_name])


func _update_near_miss_tracking() -> void:
	if _human == null or _human.paddle == null:
		return
	var blade_pos := _human.paddle.get_blade_global_position()
	var dist := _ball.global_position.distance_to(blade_pos)

	if dist < NEAR_MISS_THRESHOLD:
		if not _tracking_near_miss:
			_tracking_near_miss = true
			_min_near_miss_dist = dist
			_hit_occurred_in_flyby = false
			_near_miss_target_transform = _human.paddle._target_transform
			_near_miss_ball_pos = _ball.global_position
			_near_miss_paddle_pos = blade_pos
			_near_miss_paddle_transform = _human.paddle.global_transform
			_near_miss_rel_vel = _ball.velocity - _human.paddle.get_contact_velocity(blade_pos)
		elif dist < _min_near_miss_dist:
			_near_miss_target_transform = _human.paddle._target_transform
			_min_near_miss_dist = dist
			_near_miss_ball_pos = _ball.global_position
			_near_miss_paddle_pos = blade_pos
			_near_miss_paddle_transform = _human.paddle.global_transform
			_near_miss_rel_vel = _ball.velocity - _human.paddle.get_contact_velocity(blade_pos)
	elif _tracking_near_miss:
		# Ball has left proximity:
		if not _hit_occurred_in_flyby and _min_near_miss_dist < 0.28:
			var local_ball := _near_miss_paddle_transform.affine_inverse() * _near_miss_ball_pos
			var radial := Vector2(local_ball.x, local_ball.y - GameConstants.PADDLE_BLADE_OFFSET).length()
			var target_local := _near_miss_target_transform.affine_inverse() * _near_miss_ball_pos
			var target_radial := Vector2(target_local.x, target_local.y - GameConstants.PADDLE_BLADE_OFFSET).length()
			_log("MISS_POSE", "physical_side=%s target_side=%s target_local_z=%.3f target_radial=%.3f blade_error_mm=%.1f" % [
				"red" if local_ball.z >= 0.0 else "black",
				"red" if target_local.z >= 0.0 else "black", target_local.z, target_radial,
				1000.0 * (_near_miss_target_transform * (Vector3.UP * GameConstants.PADDLE_BLADE_OFFSET)).distance_to(_near_miss_paddle_pos)])
			_log("NEAR_MISS", "Closest approach: %.3f m | local_z=%.3f m (blade half-thickness=%.3f) | radial=%.3f m (max_radius=%.3f) | rel_spd=%.2f m/s | pad_face=(%s)" % [
				_min_near_miss_dist, local_ball.z, GameConstants.PADDLE_HALF_THICKNESS,
				radial, GameConstants.PADDLE_RADIUS + GameConstants.BALL_RADIUS,
				_near_miss_rel_vel.length(), _v3(_near_miss_paddle_transform.basis.z)
			])
			_file.flush()
		_tracking_near_miss = false
		_min_near_miss_dist = 999.0


func _on_serve_ball_grabbed() -> void:
	var hand_pos := Vector3.ZERO
	if _human != null and _human.offhand_controller != null:
		hand_pos = _human.offhand_controller.global_position
	var dist := hand_pos.distance_to(_ball.global_position) if _ball != null else 0.0
	_log("SERVE_GRAB", "Hand p=(%s) Ball p=(%s) dist=%.3f m" % [
		_v3(hand_pos), _v3(_ball.global_position if _ball != null else Vector3.ZERO), dist
	])
	_file.flush()


func _on_serve_ball_released(release_vel: Vector3, release_spin: Vector3) -> void:
	_log("SERVE_RELEASE", "Release pos=(%s) vel=(%s) spd=%.2f m/s spin=(%s)" % [
		_v3(_ball.global_position if _ball != null else Vector3.ZERO),
		_v3(release_vel), release_vel.length(), _v3(release_spin)
	])
	_file.flush()


func _on_paddle_hit(paddle, contact: Vector3, impact_speed: float, normal: Vector3) -> void:
	var is_human: bool = paddle == (_human.paddle if _human != null else null)
	if is_human:
		_hit_occurred_in_flyby = true
	var pad_vel := _ball.last_hit_paddle_velocity
	var incoming := _ball.last_hit_incoming_velocity
	var incoming_spin := _ball.last_hit_incoming_spin
	var blade_pos: Vector3 = paddle.get_blade_global_position() if paddle.has_method("get_blade_global_position") else paddle.global_position
	var local_contact: Vector3 = paddle.global_transform.affine_inverse() * contact if paddle is Node3D else Vector3.ZERO
	var radial_dist := Vector2(local_contact.x, local_contact.y - GameConstants.PADDLE_BLADE_OFFSET).length()
	var engine_normal: Vector3 = _ball.last_contact_normal if _ball != null else Vector3.ZERO
	var engine_contact: Vector3 = _ball.last_contact_position if _ball != null else Vector3.ZERO
	var face: Vector3 = paddle.global_basis.z.normalized() if paddle is Node3D else Vector3.ZERO
	var handle: Vector3 = paddle.global_basis.y.normalized() if paddle is Node3D else Vector3.ZERO
	var rel_speed := (incoming - pad_vel).length()

	_log("PADDLE_HIT", "Hitter: %s | contact=(%s) normal=(%s) engine_normal=(%s) engine_contact=(%s) | impact_spd=%.2f rel_spd=%.2f | ball_before_v=(%s) ball_after_v=(%s) spd_after=%.2f | ball_before_spin=(%s) spin_after=(%s) | pad_v=(%s) pad_lin=(%s) pad_ang=(%s) | blade_center=(%s) radial_offset=%.3f m | face=(%s) handle=(%s)" % [
		"PLAYER" if is_human else "AI",
		_v3(contact), _v3(normal), _v3(engine_normal), _v3(engine_contact), impact_speed, rel_speed,
		_v3(incoming), _v3(_ball.velocity), _ball.velocity.length(),
		_v3(incoming_spin), _v3(_ball.spin),
		_v3(pad_vel), _v3(paddle.linear_velocity if "linear_velocity" in paddle else Vector3.ZERO),
		_v3(paddle.angular_velocity if "angular_velocity" in paddle else Vector3.ZERO),
		_v3(blade_pos), radial_dist, _v3(face), _v3(handle)
	])
	var bat_normal := pad_vel.dot(normal)
	var incoming_normal := incoming.dot(normal)
	var tangential := pad_vel - normal * bat_normal
	_log("HIT_RESPONSE", "normal_bat=%.3f tangent_bat=%.3f incoming_normal=%.3f outgoing_normal=%.3f rubber_e=%.3f rubber_e_lat=%.3f rubber_throw=%.3f rubber_side=%s rubber_profile=%s rubber_tangent=%.3f rubber_limit=%s rubber_applied=%s approach=%.3f separation=%.3f" % [
		bat_normal, tangential.length(), incoming_normal, _ball.velocity.dot(normal),
		paddle.last_surface_restitution, paddle.last_lateral_restitution,
		paddle.last_throw_coefficient, paddle.last_rubber_side,
		paddle.last_rubber_profile_name, _ball.last_rubber_tangential_speed,
		str(_ball.last_rubber_reached_limit), str(_ball.last_hit_used_rubber),
		-(incoming - pad_vel).dot(normal), (_ball.velocity - pad_vel).dot(normal)])
	_file.flush()


func _on_table_bounced(world_position: Vector3, speed: float, side: int) -> void:
	var v_before := _prev_ball_vel
	var v_after := _ball.velocity
	var horiz_retention := 0.0
	var h_before := Vector2(v_before.x, v_before.z).length()
	var h_after := Vector2(v_after.x, v_after.z).length()
	if h_before > 0.01:
		horiz_retention = (h_after / h_before) * 100.0

	_log("TABLE_BOUNCE", "Side: %s | pos=(%s) impact_vy=%.2f | before_v=(%s) after_v=(%s) | horiz_retention=%.1f%% | spin_before=(%s) spin_after=(%s)" % [
		"PLAYER" if side == GameConstants.SIDE_PLAYER else "AI",
		_v3(world_position), speed,
		_v3(v_before), _v3(v_after), horiz_retention,
		_v3(_prev_ball_spin), _v3(_ball.spin)
	])
	_file.flush()


func _on_table_edge_touched(world_position: Vector3, speed: float, normal: Vector3) -> void:
	_log("TABLE_EDGE", "pos=(%s) speed=%.2f normal=(%s)" % [
		_v3(world_position), speed, _v3(normal)
	])
	_file.flush()


func _on_net_touched(world_position: Vector3, speed: float) -> void:
	_log("NET_TOUCH", "pos=(%s) contact_spd=%.2f ball_v=(%s)" % [
		_v3(world_position), speed, _v3(_ball.velocity if _ball != null else Vector3.ZERO)
	])
	_file.flush()


func _on_floor_bounced(world_position: Vector3, speed: float) -> void:
	_log("FLOOR_BOUNCE", "pos=(%s) impact_spd=%.2f" % [_v3(world_position), speed])


func _on_point_awarded(side: int, reason: String) -> void:
	_log("POINT_AWARDED", "Winner: %s | Score: YOU %d - %d AI | Reason: %s | Rally Hits: %d" % [
		"PLAYER" if side == GameConstants.SIDE_PLAYER else "AI",
		_match.player_score if _match != null else 0,
		_match.ai_score if _match != null else 0,
		reason,
		_ball.rally_hits if _ball != null else 0
	])
	_file.flush()


func log_external(tag: String, message: String) -> void:
	# OnlineMatch/OnlineBotClient use the same per-session file as the local
	# single-player telemetry so device runs have one complete timeline. Flush
	# each event: an online session may be force-stopped before the next buffer
	# flush, and diagnostics are event-level, not per-frame.
	_log(tag, message)
	if _file != null:
		_file.flush()


func _log(tag: String, message: String) -> void:
	if _file == null:
		return
	var time_sec := Time.get_ticks_msec() / 1000.0
	var line := "[%08.3f][%s] %s" % [time_sec, tag, message]
	_file.store_line(line)
	# Also print key events to engine output for instant console viewing:
	var console_visible := tag in CONSOLE_TAGS
	if not console_visible:
		for prefix in CONSOLE_PREFIXES:
			if tag.begins_with(prefix):
				console_visible = true
				break
	if console_visible:
		print(line)


func _v3(v: Vector3) -> String:
	return "%.3f,%.3f,%.3f" % [v.x, v.y, v.z]


func _rot_deg(b: Basis) -> String:
	var e := b.orthonormalized().get_euler()
	return "%.1f,%.1f,%.1f" % [rad_to_deg(e.x), rad_to_deg(e.y), rad_to_deg(e.z)]


func _match_phase_name(phase: int) -> String:
	match phase:
		MatchController.Phase.WELCOME:
			return "WELCOME"
		MatchController.Phase.WAITING_SERVE:
			return "WAITING_SERVE"
		MatchController.Phase.TOSS:
			return "TOSS"
		MatchController.Phase.RALLY:
			return "RALLY"
		MatchController.Phase.POINT:
			return "POINT"
		MatchController.Phase.GAME_OVER:
			return "GAME_OVER"
		MatchController.Phase.PAUSED:
			return "PAUSED"
	return str(phase)
