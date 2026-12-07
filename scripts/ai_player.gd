class_name AIPlayer
extends Node3D

signal serve_launched(origin: Vector3, velocity: Vector3, spin: Vector3)
signal decision(event: String, details: String)

# Shared with the menu. Frequencies are perception/planning Hz; motion stays at 180 Hz.
const DIFFICULTY_KEYS := [
	"difficulty.beginner",
	"difficulty.normal",
	"difficulty.amateur",
	"difficulty.pro",
	"difficulty.master",
	"difficulty.unbeatable",
]
const DIFFICULTY_NAMES := ["入门", "普通", "业余", "专业", "大师", "不可战胜"]
const PRESETS := [
	{"speed": 3.55, "reaction": 0.175, "hz": 36.0, "bat": 2.9, "rubber": "soft"},
	{"speed": 3.95, "reaction": 0.14, "hz": 45.0, "bat": 3.8, "rubber": "balanced"},
	{"speed": 5.2, "reaction": 0.085, "hz": 60.0, "bat": 5.2, "rubber": "balanced"},
	{"speed": 7.0, "reaction": 0.045, "hz": 90.0, "bat": 7.0, "rubber": "hard"},
	{"speed": 10.0, "reaction": 0.020, "hz": 120.0, "bat": 10.0, "rubber": "hard"},
	{"speed": 40.0, "reaction": 0.0, "hz": 180.0, "bat": 16.0, "rubber": "hard"},
]
enum Technique { BLOCK, DRIVE, PUSH, TOPSPIN, SIDESPIN, BANANA, COUNTER, SMASH, DROP, LOB, FEED }
const TECHNIQUE_NAMES := ["推挡", "快攻", "搓削", "弧圈", "侧旋", "反手拧拉", "迎前反拉", "扣杀", "摆短", "放高球", "喂高球"]
const HOME_CENTER := Vector3(1.58, 0.94, 0.04)
const SERVE_LIFT_TIME := 1.15
const SWING_LEAD := 0.13
const BACKSWING_DISTANCE := 0.22
const FOLLOW_THROUGH_DISTANCE := 0.22
const MOTION_ACCELERATION := [56.0, 68.0, 110.0, 280.0, 360.0, 500.0]
const TURN_SPEED := [14.0, 16.0, 18.0, 20.0, 22.0, 24.0]
const TURN_ACCELERATION := [160.0, 320.0, 200.0, 220.0, 240.0, 280.0]
const FACE_SETTLE_TIME := 0.075
const CONTACT_OFFSET := GameConstants.BALL_RADIUS + GameConstants.PADDLE_HALF_THICKNESS
const HIGH_ARC_BALL_Y := 1.40
const HIGH_ARC_CONTACT_MAX_Y := 2.10
# Relative velocity/spin estimation, timing seconds and physical execution noise.
# Samples are held per incoming stroke; the perfect tier has zero uncertainty.
const SPEED_ERROR := [0.016, 0.009, 0.006, 0.003, 0.001, 0.0]
const SPIN_ERROR := [0.08, 0.05, 0.03, 0.015, 0.006, 0.0]
const TIMING_ERROR := [0.006, 0.004, 0.0025, 0.0015, 0.0006, 0.0]
const FACE_ERROR := [0.006, 0.004, 0.0025, 0.0015, 0.0006, 0.0]
const EXECUTION_ERROR := [0.025, 0.018, 0.012, 0.007, 0.003, 0.0]

enum Phase { READY, TRACK, STRIKE, RECOVER }
var difficulty := 2
var ball = null
var paddle: Paddle
var opponent_paddle: Paddle
var rally_active := false
var serving := false
var paused := false
var diagnostics_enabled := false
var phase := Phase.READY
var technique := Technique.BLOCK
var requested_technique := Technique.BLOCK
var shot_target := Vector3(-0.72, GameConstants.TABLE_TOP, 0.0)
var prediction_count := 0
var stroke_solve_count := 0
var _native: Variant
var _profile_revision := -1
var _rng := RandomNumberGenerator.new()
var _time := 0.0
var _serve_timer := 0.0
var _serve_z := 0.0
var _serve_x := 1.52
var _serve_y := 1.08
var _serve_kind := -1
var _serve_order: Array[int] = [0, 1, 2, 3, 4, 5]
var _serve_cursor := 6
var _serve_target := Vector3.ZERO
var _serve_requested_spin := Vector3.ZERO
var _serve_velocity := Vector3.ZERO
var _serve_spin := Vector3.ZERO
var _post_serve_lock := 0.0
var _read_shot_id := -999
var _reaction_until := 0.0
var _next_prediction := 0.0
var _contact_at := 0.0
var _contact_center := HOME_CENTER
var _stroke_front := Vector3(-1.0, 0.18, 0.0).normalized()
var _stroke_velocity := Vector3.ZERO
var _stroke_basis := Basis.IDENTITY
var _recovery_until := 0.0
var _follow_center := HOME_CENTER
var _motion := AIStrokeMotion.new()
var _body := AIBodyMotion.new()
var _velocity_bias := Vector3.ZERO
var _spin_bias := Vector3.ZERO
var _execution_bias := Vector3.ZERO
var _face_bias := 0.0
var _timing_bias := 0.0
var _shot_pressure := 0.0
var _shot_challenge := 0.18
var _style_clearance := 0.10
var _style_pace := 1.0
var _style_spin := 1.0
var _backhand := false
var _hand_chosen := false
var _stroke_angular := Vector3.ZERO
var _follow_duration := 0.18
var _follow_velocity := Vector3.ZERO
var _follow_angular := Vector3.ZERO
var _follow_arc := Vector3.ZERO
var _follow_wrap := Vector3.ZERO
var _follow_basis := Basis.IDENTITY
var _follow_started := 0.0
var _incoming_started := 0.0
var _leave_incoming := false
var _avoid_z := 1.0
var _leave_pass_point := Vector3.ZERO
var _leave_approach_center := HOME_CENTER
var _leave_hold_center := HOME_CENTER
var _leave_stop_at := 0.0
var _leave_stopped := false
var _leave_backhand := false
var _chase_valid := false
var _chase_center := HOME_CENTER
var _chase_at := 0.0
var _plan_valid := false
var _exchange := 0
# Persists across points so opening returns do not repeat the same technique.
var _tactic_step := 0
var _solved_velocity := Vector3.INF
var _solved_bounces := -1
var _solved_contact := Vector3.INF
var _solved_spin := Vector3.INF
var _failed_contact := Vector3.INF
var _failed_velocity := Vector3.INF
var _failed_spin := Vector3.INF
var _failed_bounces := -1
var _failure_retry_at := 0.0


func configure(ball_ref = null, difficulty_level: int = 2) -> void:
	ball = ball_ref
	set_difficulty(difficulty_level)


func _ready() -> void:
	_rng.randomize()
	NativePhysics.require_kernel()
	_native = ClassDB.instantiate(&"PingPongPhysics")
	var profile_loaded: bool = _native.load_profile_json(NativePhysics.profile_json())
	assert(profile_loaded, "AI requires a valid native physics profile")
	_profile_revision = NativePhysics.profile_revision
	paddle = Paddle.new()
	paddle.name = "AIPaddle"
	paddle.setup(GameConstants.SIDE_AI, "ai", self)
	add_child(paddle)
	_apply_difficulty_rubber()
	if ball != null:
		ball.net_touched.connect(_on_net_touched)
	reset_for_serve()


func set_difficulty(level: int) -> void:
	difficulty = clampi(level, 1, PRESETS.size())
	if paddle != null:
		_apply_difficulty_rubber()
	# Re-read the next live ball using the new reaction and tactical policy.
	_plan_valid = false
	_read_shot_id = -999
	if diagnostics_enabled:
		decision.emit("difficulty", "level=%d name=%s" % [difficulty, get_difficulty_name()])
	if PhysicsTelemetry.enabled():
		PhysicsTelemetry.record("ai_difficulty", {"level": difficulty, "name": get_difficulty_name()})


func _apply_difficulty_rubber() -> void:
	paddle.set_rubber_preset(PRESETS[difficulty - 1]["rubber"])
	_native.ai_set_rubber(paddle.back_rubber if _backhand else paddle.front_rubber)


func get_difficulty_name() -> String:
	return I18n.t(DIFFICULTY_KEYS[difficulty - 1])


func get_difficulty() -> int:
	return difficulty


func _move_speed() -> float:
	return float(PRESETS[difficulty - 1]["speed"])


func set_rally_active(value: bool) -> void:
	rally_active = value
	if not value:
		_leave_incoming = false
		_leave_stopped = false
		_chase_valid = false
		_plan_valid = false
		_read_shot_id = -999
		_exchange = 0
		phase = Phase.READY


func set_paused(value: bool) -> void:
	paused = value
	if paddle != null:
		paddle.freeze = value
		paddle.collision_enabled = not value and paddle.visible
		paddle.reset_motion()
		_motion.stop()


func reset_for_serve() -> void:
	serving = false
	set_rally_active(false)
	_post_serve_lock = 0.0
	_recovery_until = 0.0
	if paddle != null and not _motion.initialized:
		_set_pose(HOME_CENTER, _ready_basis(HOME_CENTER.z), 0.0, true)


func prepare_serve() -> void:
	_sync_native_profile()
	reset_for_serve()
	serving = true
	_serve_timer = SERVE_LIFT_TIME
	# Six equally represented families in a shuffled bag. Length and placement
	# are independent choices; neither deep serves nor alternating corners get
	# an implicit weight from a fixed modulo sequence.
	if _serve_cursor >= _serve_order.size():
		for index in range(_serve_order.size() - 1, 0, -1):
			var other := _rng.randi_range(0, index)
			var saved := _serve_order[index]
			_serve_order[index] = _serve_order[other]
			_serve_order[other] = saved
		if _serve_order[0] == _serve_kind:
			var other := _rng.randi_range(1, _serve_order.size() - 1)
			var saved := _serve_order[0]
			_serve_order[0] = _serve_order[other]
			_serve_order[other] = saved
		_serve_cursor = 0
	_serve_kind = _serve_order[_serve_cursor]
	_serve_cursor += 1
	_serve_x = _rng.randf_range(1.48, 1.64)
	_serve_y = _rng.randf_range(1.03, 1.13)
	_serve_z = _rng.randf_range(-0.42, 0.42)
	var strength := (12.0 if difficulty <= 2 else 35.0 + float(difficulty - 3) * 32.0) * (0.93 + _triangular() * 0.20)
	match _serve_kind:
		0: _serve_spin = Vector3(0.0, 0.0, -strength)
		1: _serve_spin = Vector3(0.0, 0.0, strength)
		2: _serve_spin = Vector3(0.0, strength, 0.0)
		3: _serve_spin = Vector3(0.0, -strength, 0.0)
		4: _serve_spin = Vector3(0.0, strength * (1.0 if _rng.randf() < 0.5 else -1.0), strength * 0.75)
		5: _serve_spin = Vector3.ZERO
	var depth := _rng.randf_range(-0.48, -0.25) if _rng.randf() < 0.5 else _rng.randf_range(-1.17, -0.87)
	var width := 0.25 if difficulty <= 2 else 0.55
	_serve_target = Vector3(depth, GameConstants.TABLE_TOP, _triangular() * width)
	_serve_requested_spin = _serve_spin
	_native.ai_serve_begin(get_serve_anchor(), _serve_spin, _serve_target,
			Vector3(_rng.randf_range(-0.16, 0.16), _rng.randf_range(-0.12, 0.12), _rng.randf_range(-0.15, 0.15)))


func get_serve_anchor() -> Vector3:
	var progress := clampf(1.0 - _serve_timer / SERVE_LIFT_TIME, 0.0, 1.0)
	var toss_t := clampf((progress - 0.18) / 0.82, 0.0, 1.0)
	return Vector3(_serve_x, _serve_y + sin(toss_t * PI) * 0.30, _serve_z)


func _execute_serve() -> void:
	if not _native.ai_serve_valid():
		push_error("Native AI cannot find a legal serve")
		return
	_serve_velocity = _native.ai_serve_velocity()
	_serve_spin = _native.ai_serve_spin()
	if diagnostics_enabled:
		decision.emit("serve", "kind=%d origin=%s target=%s velocity=%s requested_spin=%s spin=%s" % [
				_serve_kind, get_serve_anchor(), _serve_target, _serve_velocity, _serve_requested_spin, _serve_spin])
	serving = false
	_post_serve_lock = 0.12 if difficulty >= 4 else 0.28
	serve_launched.emit(get_serve_anchor(), _serve_velocity, _serve_spin)


func _triangular() -> float:
	return _rng.randf() - _rng.randf()


func _sample_stroke_traits() -> void:
	_velocity_bias = Vector3(_triangular(), _triangular(), _triangular())
	_spin_bias = Vector3(_triangular(), _triangular(), _triangular())
	_execution_bias = Vector3(_triangular(), _triangular(), _triangular())
	_face_bias = _triangular()
	_timing_bias = _triangular()
	_shot_pressure = 0.0
	# Continuous variation within the selected tactical family, centred around
	# its intention. Bounded triangular draws avoid extreme endpoint clustering.
	shot_target.x = clampf(shot_target.x + _triangular() * 0.10, -1.22, -0.22)
	shot_target.z = clampf(shot_target.z + _triangular() * (0.07 if difficulty <= 2 else 0.12), -0.58, 0.58)
	_style_clearance = (0.16 if difficulty <= 2 else 0.10) + _triangular() * 0.035
	_style_pace = 1.0 + _triangular() * 0.12
	_style_spin = 1.0 + _triangular() * 0.22


func _begin_incoming() -> void:
	_leave_incoming = false
	_leave_stopped = false
	_chase_valid = false
	_hand_chosen = false
	_read_shot_id = int(ball.rally_hits)
	_incoming_started = _time
	_reaction_until = _time + float(PRESETS[difficulty - 1]["reaction"])
	_next_prediction = _reaction_until
	_plan_valid = false
	_solved_bounces = -1
	phase = Phase.TRACK
	_failure_retry_at = 0.0
	_exchange += 1
	_tactic_step += 1
	_select_tactic()
	_sample_stroke_traits()


func _select_tactic() -> void:
	var opponent_z := 0.0
	if is_instance_valid(opponent_paddle):
		opponent_z = opponent_paddle.get_blade_global_position().z
	var direction := -1.0 if opponent_z > 0.08 else 1.0
	if absf(opponent_z) < 0.08:
		direction = -1.0 if _exchange % 2 == 0 else 1.0
	# Alternate corners against a centred player; occasionally jam the elbow
	# or change length. Tactical intent persists across bounce corrections.
	var pattern := _exchange % 5
	if difficulty <= 2:
		shot_target = Vector3(-0.82, GameConstants.TABLE_TOP, clampf(opponent_z * 0.6, -0.22, 0.22))
		requested_technique = Technique.FEED
		return
	if difficulty == 4:
		# Keep opening strokes varied across points; advanced strokes appear
		# regularly, with a lower frequency than master/unbeatable.
		pattern = _tactic_step % 12
		shot_target = Vector3(-1.01, GameConstants.TABLE_TOP, direction * 0.43)
		match pattern:
			0, 3, 7: requested_technique = Technique.DRIVE
			1, 5, 9, 11: requested_technique = Technique.TOPSPIN
			2: requested_technique = Technique.PUSH
			4: requested_technique = Technique.SIDESPIN
			6: requested_technique = Technique.COUNTER
			8: requested_technique = Technique.BANANA
			10: requested_technique = Technique.DROP
		if pattern == 10:
			shot_target.x = -0.33
		return
	if difficulty >= 5:
		# A lob is an occasional height variation, not every eighth opening.
		pattern = _tactic_step % 16
		shot_target = Vector3(-1.06, GameConstants.TABLE_TOP, direction * 0.51)
		match pattern:
			0, 6, 8, 11: requested_technique = Technique.TOPSPIN
			1, 5, 9: requested_technique = Technique.SIDESPIN
			2: requested_technique = Technique.PUSH
			3, 13: requested_technique = Technique.DRIVE
			4, 12: requested_technique = Technique.BANANA
			7, 10: requested_technique = Technique.COUNTER
			14: requested_technique = Technique.DROP
			15: requested_technique = Technique.LOB
		if pattern == 2 or pattern == 14:
			shot_target.x = -0.36
		elif pattern == 6:
			shot_target.z = clampf(opponent_z, -0.35, 0.35)
		return
	var width := 0.32 + float(difficulty - 3) * 0.075
	var depth := -0.88 - float(difficulty - 3) * 0.065
	shot_target = Vector3(depth, GameConstants.TABLE_TOP, direction * width)
	if difficulty >= 4 and pattern == 0:
		shot_target = Vector3(-0.95, GameConstants.TABLE_TOP, clampf(opponent_z, -0.4, 0.4))
	elif difficulty >= 4 and pattern == 3:
		shot_target.x = -0.30
	requested_technique = Technique.TOPSPIN
	if pattern == 1:
		requested_technique = Technique.PUSH
	elif difficulty >= 4 and pattern == 2:
		requested_technique = Technique.SIDESPIN
	elif difficulty >= 4 and pattern == 3:
		requested_technique = Technique.DROP
	elif difficulty >= 5 and pattern == 4:
		requested_technique = Technique.BANANA


func _physics_process(delta: float) -> void:
	if paused:
		return
	# Tactical decisions may wait for a legal bounce; visible physical geometry
	# remains solid during preparation, recovery and the point intermission.
	paddle.collision_enabled = paddle.visible
	_time += delta
	if serving:
		_native.ai_serve_step()
		_serve_timer -= delta
		var progress := clampf(1.0 - _serve_timer / SERVE_LIFT_TIME, 0.0, 1.0)
		var anchor := get_serve_anchor()
		var serve_center := Vector3(anchor.x + 0.48, anchor.y - 0.10, anchor.z).lerp(
				Vector3(anchor.x + 0.03, anchor.y + 0.01, anchor.z), smoothstep(0.58, 0.96, progress))
		_set_pose(serve_center, _face_basis(Vector3(-1.0, 0.18, 0.0).normalized(),
				serve_center.z, serve_center.y, _backhand), delta)
		if _serve_timer <= 0.0:
			_execute_serve()
		return
	_post_serve_lock = maxf(0.0, _post_serve_lock - delta)
	if not rally_active or ball == null or not ball.active or ball.held:
		_plan_valid = false
		_chase_valid = false
		_read_shot_id = -999
		phase = Phase.READY
		_set_pose(_ready_sway(HOME_CENTER), _ready_sway_basis(HOME_CENTER.z), delta)
		return
	if phase == Phase.RECOVER:
		if _time < _recovery_until and not (int(ball.rally_hits) != _read_shot_id and ball.velocity.x > 0.12):
			_advance_follow_through(delta)
			return
		phase = Phase.READY
	var incoming: bool = ball.velocity.x > 0.12 and int(ball.ai_bounces_since_hit) < 2
	if not incoming or _post_serve_lock > 0.0:
		_plan_valid = false
		_chase_valid = false
		phase = Phase.READY
		var idle_center := _recovery_center()
		_set_pose(_ready_sway(idle_center), _ready_sway_basis(idle_center.z), delta)
		return
	if int(ball.rally_hits) != _read_shot_id:
		_begin_incoming()
	# An observed legal bounce overrides the earlier leave forecast.
	if _leave_incoming and ball.ai_bounces_since_hit == 1:
		_leave_incoming = false
		_leave_stopped = false
		_next_prediction = _time
		_failure_retry_at = 0.0
	# Reconcile bounce/deflection before committing the final constant-velocity
	# stroke; changing the face during the last 40 ms creates unintended spin.
	if not _leave_incoming and _time >= _next_prediction and (phase != Phase.STRIKE or (
			_solved_bounces != int(ball.ai_bounces_since_hit) and _contact_at - _time > 0.04)):
		_next_prediction = maxf(_next_prediction + 1.0 / float(PRESETS[difficulty - 1]["hz"]), _time)
		_update_plan()
	if _leave_incoming:
		_advance_leave_incoming(delta)
		return
	if not _plan_valid:
		if _time < _reaction_until:
			if _time >= _incoming_started + 0.075:
				var rough_z := clampf(ball.global_position.z + ball.velocity.z * 0.22, -0.65, 0.65)
				var drift := Vector3(HOME_CENTER.x + 0.02, HOME_CENTER.y, rough_z)
				var drift_basis := _ready_basis(rough_z)
				drift.y = maxf(drift.y, _pose_floor(drift_basis) + 0.001)
				_motion.seek(drift, drift_basis, delta, _move_speed() * 0.58, MOTION_ACCELERATION[difficulty - 1],
						TURN_SPEED[difficulty - 1], TURN_ACCELERATION[difficulty - 1])
				_publish_motion()
			return
		if _chase_valid and _chase_at - _time > -0.06:
			# A net-cord drop can land almost on the net. The normal back-of-
			# the-table clamp made the master AI watch it bounce twice; allow
			# the chase target to move inside the table (the body reach and
			# table-floor guard still prevent clipping).
			var min_x := 0.35 if int(ball.ai_bounces_since_hit) == 0 else 0.10
			var chase := Vector3(clampf(_chase_center.x, min_x, 2.45),
					clampf(_chase_center.y, 0.89, 1.55), clampf(_chase_center.z, -1.22, 1.22))
			var chase_bh := chase.z > 0.10
			var chase_front := Vector3(-0.95, 0.24, clampf(-chase.z * 0.22, -0.24, 0.24)).normalized()
			_set_pose(chase, _face_basis(chase_front, chase.z, chase.y, chase_bh), delta)
			return
		var ready_center := _recovery_center()
		_set_pose(_ready_sway(ready_center), _ready_sway_basis(ready_center.z), delta)
		return
	var remaining := _contact_at - _time
	if remaining < -0.04:
		if diagnostics_enabled:
			decision.emit("miss", "ball=%s bat=%s" % [ball.global_position, paddle.get_blade_global_position()])
		_plan_valid = false
		_chase_valid = false
		phase = Phase.READY
		var fallback_center := _recovery_center()
		_set_pose(_ready_sway(fallback_center), _ready_sway_basis(fallback_center.z), delta)
		return
	var speed := maxf(_stroke_velocity.length(), 0.01)
	var swing_time := maxf(clampf(2.0 * BACKSWING_DISTANCE / speed, 0.065, 0.20),
			2.0 * speed / MOTION_ACCELERATION[difficulty - 1] + 0.035)
	if remaining > swing_time:
		var depth_load := clampf(0.055 - maxf(-_stroke_velocity.x, 0.0) * 0.018, 0.0, 0.055)
		var drop_load := (-0.022 if _backhand else -0.036) if _stroke_velocity.y >= -0.2 else 0.0
		var coil := Vector3(depth_load, drop_load, -0.042)
		var back := _contact_center - _stroke_velocity * minf(SWING_LEAD, BACKSWING_DISTANCE / speed) + coil
		var loaded := _rolled_basis(Basis(_stroke_basis.x, deg_to_rad(7.5)) * _stroke_basis, -_stroke_angular * 0.10)
		if remaining > 0.50:
			_set_pose(back, loaded, delta)
		else:
			_body.advance(_contact_center, _stroke_basis, delta, _move_speed(), MOTION_ACCELERATION[difficulty - 1])
			back = _body.constrain_center(back, loaded)
			back.y = maxf(back.y, _pose_floor(loaded) + 0.001)
			_motion.seek_position(back, delta, _move_speed(), MOTION_ACCELERATION[difficulty - 1])
			_aim_stroke_rotation(delta, remaining)
			_publish_motion()
	else:
		phase = Phase.STRIKE
		_advance_stroke(delta, remaining)


func _recovery_center() -> Vector3:
	# Recover toward the likely return bisector after a wide placement.
	return HOME_CENTER if difficulty <= 2 else Vector3(1.56, HOME_CENTER.y + 0.02, shot_target.z * 0.28)


func _ready_sway(base_center: Vector3) -> Vector3:
	return base_center + Vector3(sin(_time * 1.35) * 0.006, sin(_time * 2.15) * 0.005, cos(_time * 1.10) * 0.008)


func _ready_sway_basis(lateral: float) -> Basis:
	var base := _ready_basis(lateral)
	return Basis(base.x, deg_to_rad(sin(_time * 2.15) * 1.4)) * base


func _begin_leave_incoming() -> void:
	_leave_incoming = true
	_leave_stopped = false
	_chase_valid = false
	_plan_valid = false
	phase = Phase.TRACK
	var pass_p: Vector3 = _native.ai_leave_position()
	var pass_dt := maxf(float(_native.ai_leave_time()), 0.12)
	_leave_pass_point = pass_p
	_leave_backhand = pass_p.z > 0.08
	_leave_stop_at = _time + pass_dt * _rng.randf_range(0.26, 0.68)
	var cur := _target_center()
	if absf(pass_p.z) > GameConstants.TABLE_HALF_WIDTH - 0.02:
		# Wide out ball: step toward the ball on the same side, stopping inside a safe margin.
		var approach_z := signf(pass_p.z) * minf(absf(pass_p.z) - 0.36, 0.60)
		_leave_approach_center = Vector3(1.62, clampf(pass_p.y - 0.06, 0.90, 1.08), approach_z)
	elif pass_p.y >= 1.18:
		# High long ball: track laterally toward the ball while staying safely tucked underneath.
		_leave_approach_center = Vector3(1.64, 0.89, clampf(pass_p.z, -0.58, 0.58))
	else:
		# Low/flat long ball over the endline: approach toward its corridor edge without entering it.
		var side_sign := -1.0 if cur.z <= pass_p.z else 1.0
		var safe_z := pass_p.z + side_sign * 0.38
		if absf(safe_z) > 1.05:
			safe_z = pass_p.z - side_sign * 0.38
		_leave_approach_center = Vector3(1.65, clampf(pass_p.y - 0.05, 0.90, 1.04), clampf(safe_z, -1.05, 1.05))
	_avoid_z = _leave_approach_center.z
	if diagnostics_enabled:
		decision.emit("leave_out", "ball=%s velocity=%s pass=%s stop_in=%.2f approach=%s" % [
				ball.global_position, ball.velocity, pass_p, _leave_stop_at - _time, _leave_approach_center])


func _advance_leave_incoming(delta: float) -> void:
	# Approach as if preparing to receive, then check/hold at a randomized cutoff
	# while keeping the solid physical paddle strictly clear of the out-ball corridor.
	if not _leave_stopped and _time >= _leave_stop_at:
		_leave_stopped = true
		var pull_z := clampf(_target_center().z * 0.92, -1.05, 1.05)
		_leave_hold_center = Vector3(maxf(_target_center().x, 1.62), maxf(_target_center().y - 0.015, 0.89), pull_z)
	var desired := _leave_hold_center if _leave_stopped else _leave_approach_center
	var pose_basis := _ready_basis(desired.z) if _leave_stopped else _face_basis(
			Vector3(-0.94, 0.26, clampf(-desired.z * 0.25, -0.25, 0.25)).normalized(),
			desired.z, desired.y, _leave_backhand)
	desired = _enforce_leave_clearance(desired, pose_basis)
	var cap := _move_speed() * (0.62 if _leave_stopped else 0.82)
	desired.y = maxf(desired.y, _pose_floor(pose_basis) + 0.001)
	_motion.seek(desired, pose_basis, delta, cap, MOTION_ACCELERATION[difficulty - 1],
			TURN_SPEED[difficulty - 1], TURN_ACCELERATION[difficulty - 1])
	_publish_motion()


func _enforce_leave_clearance(desired: Vector3, pose_basis: Basis) -> Vector3:
	var out := desired
	var ball_pos: Vector3 = ball.global_position
	var ball_vel: Vector3 = ball.velocity
	var vx := maxf(ball_vel.x, 0.4)
	var t_plane := clampf((out.x - ball_pos.x) / vx, 0.0, 0.45)
	if t_plane > 0.36:
		return out
	var pred := ball_pos + ball_vel * t_plane + Vector3(0.0, -0.5 * 9.81 * t_plane * t_plane, 0.0)
	var grip := out - pose_basis.y * GameConstants.PADDLE_BLADE_OFFSET
	var dy_blade := out.y - pred.y
	var dz_blade := out.z - pred.z
	var dy_grip := grip.y - pred.y
	var dz_grip := grip.z - pred.z
	var min_yz := minf(sqrt(dy_blade * dy_blade + dz_blade * dz_blade), sqrt(dy_grip * dy_grip + dz_grip * dz_grip))
	if min_yz < 0.28:
		if pred.y >= 1.18:
			out.y = minf(out.y, pred.y - 0.29)
		else:
			var side := -1.0 if out.z <= pred.z else 1.0
			var pushed_z := pred.z + side * 0.32
			if absf(pushed_z) > 1.08:
				pushed_z = pred.z - side * 0.32
			out.z = clampf(pushed_z, -1.08, 1.08)
	return out


func _update_plan() -> void:
	_sync_native_profile()
	prediction_count += 1
	var planned_x := (_contact_center + _stroke_front * CONTACT_OFFSET).x if _plan_valid else INF
	var max_y := HIGH_ARC_CONTACT_MAX_Y if ball.global_position.y > HIGH_ARC_BALL_Y and ball.velocity.y < 0.0 else 1.95
	if not _native.ai_intercept(ball.global_position, ball.velocity, ball.spin, int(ball.ai_bounces_since_hit),
			_target_center(), _move_speed(), planned_x, max_y):
		if _native.ai_should_leave():
			_begin_leave_incoming()
		elif _native.ai_has_chase():
			_chase_valid = true
			_chase_center = _native.ai_chase_contact()
			_chase_at = _time + float(_native.ai_chase_time())
		return
	_chase_valid = false
	var contact: Vector3 = _native.ai_contact()
	var incoming_velocity: Vector3 = _native.ai_incoming()
	var incoming_spin: Vector3 = _native.ai_incoming_spin()
	if not _hand_chosen:
		_choose_hand(contact, float(_native.ai_contact_time()))
	if _time < _failure_retry_at and _failed_bounces == int(ball.ai_bounces_since_hit) \
			and contact.distance_to(_failed_contact) < 0.06 \
			and incoming_velocity.distance_to(_failed_velocity) < 0.30 \
			and incoming_spin.distance_to(_failed_spin) < 12.0:
		return
	# A predicted legal bounce is already included in the appointment's velocity
	# and spin. Re-solving solely because it was observed resamples body pressure
	# and can switch between incompatible faces just before the swing.
	if not _plan_valid or incoming_velocity.distance_to(_solved_velocity) > 0.30 \
			or contact.distance_to(_solved_contact) > 0.06 or incoming_spin.distance_to(_solved_spin) > 12.0:
		if not _solve_stroke(contact, incoming_velocity, incoming_spin, float(_native.ai_contact_time())):
			_failed_contact = contact
			_failed_velocity = incoming_velocity
			_failed_spin = incoming_spin
			_failed_bounces = int(ball.ai_bounces_since_hit)
			_failure_retry_at = _time + 0.10
			_chase_valid = true
			_chase_center = contact
			_chase_at = _time + float(_native.ai_contact_time())
			if diagnostics_enabled:
				decision.emit("solve_failed", "contact=%s incoming=%s phase=%d remaining=%.3f" % [contact, incoming_velocity, phase, _contact_at - _time])
			_plan_valid = false
			return
		_solved_velocity = incoming_velocity
		_solved_contact = contact
		_solved_spin = incoming_spin
	_solved_bounces = int(ball.ai_bounces_since_hit)
	if diagnostics_enabled and _plan_valid and absf(contact.x - planned_x) > 0.04:
		decision.emit("shift", "from=%.3f to=%s t=%.3f phase=%d" % [planned_x, contact, float(_native.ai_contact_time()), phase])
	_contact_center = contact - _stroke_front * CONTACT_OFFSET
	_contact_at = _time + float(_native.ai_contact_time()) + _timing_bias * TIMING_ERROR[difficulty - 1] * _shot_challenge
	_stroke_basis = _face_basis(_stroke_front, contact.z, contact.y, _backhand)
	var wrist_rate := 2.7
	if technique == Technique.PUSH or technique == Technique.DROP:
		wrist_rate = -1.1
	elif technique == Technique.FEED or technique == Technique.BLOCK:
		wrist_rate = 1.25
	# Upward wiper roll through impact around the rubber normal: (-X) x (+Z) = +Y on FH,
	# (+X) x (-Z) = +Y on BH, matching captured PICO human wrist pronation/supination.
	wrist_rate *= 1.0 - _shot_pressure * 0.50
	_stroke_angular = _stroke_front * wrist_rate * (1.0 if _backhand else -1.0)
	if not _plan_valid and diagnostics_enabled:
		decision.emit("plan", "contact=%s in=%.3f technique=%s target=%s" % [contact,
				float(_native.ai_contact_time()), TECHNIQUE_NAMES[technique], shot_target])
	_plan_valid = true


func _solve_stroke(contact: Vector3, incoming: Vector3, incoming_spin: Vector3, seconds: float = 0.5) -> bool:
	stroke_solve_count += 1
	var choice := requested_technique
	if difficulty >= 4:
		if contact.y > 1.40 and (choice == Technique.COUNTER or choice == Technique.TOPSPIN):
			choice = Technique.SMASH
		elif contact.x < 0.70 and difficulty >= 5 and choice == Technique.COUNTER:
			choice = Technique.BANANA if _backhand else Technique.DROP
		elif incoming.length() > 8.0 and difficulty >= 5 and choice == Technique.DROP:
			choice = Technique.COUNTER
		elif contact.x > 2.0 and contact.y < 1.0 and difficulty >= 5 and choice == Technique.DROP:
			choice = Technique.LOB
	var pose := _face_basis(Vector3(-1.0, 0.2, 0.0).normalized(), contact.z, contact.y, _backhand)
	_shot_pressure = _body.pressure(contact, pose, seconds, _target_center(), _move_speed())
	var target := shot_target.lerp(Vector3(-0.72, GameConstants.TABLE_TOP, 0.0), _shot_pressure * 0.52)
	# Stretched receivers keep a defensive stroke rather than attacking from
	# a fully extended or late pose. Low tiers retain their lifted-feed policy.
	if _shot_pressure > 0.72 and difficulty >= 3 and choice != Technique.PUSH and choice != Technique.LOB and choice != Technique.DROP:
		choice = Technique.BLOCK
	var budget := float(PRESETS[difficulty - 1]["bat"]) * (1.0 - _shot_pressure * 0.24)
	var challenge := 0.18 + 0.82 * maxf(smoothstep(5.0, 14.0, incoming.length()), smoothstep(40.0, 240.0, incoming_spin.length()))
	_shot_challenge = challenge
	var perceived_v: Vector3 = incoming + _velocity_bias * (incoming.length() * SPEED_ERROR[difficulty - 1] * challenge)
	var perceived_spin: Vector3 = incoming_spin + _spin_bias * (incoming_spin.length() * SPIN_ERROR[difficulty - 1] * challenge)
	if not _native.ai_solve_styled(contact, perceived_v, perceived_spin, target,
			budget, choice, difficulty, _style_clearance + _shot_pressure * 0.04,
			_style_pace * (1.0 - _shot_pressure * 0.25), _style_spin * (1.0 - _shot_pressure * 0.30)):
		return false
	_stroke_front = (_native.ai_front() as Vector3).rotated(Vector3.UP, _face_bias * FACE_ERROR[difficulty - 1] * challenge)
	_stroke_velocity = ((_native.ai_velocity() as Vector3) + _execution_bias * EXECUTION_ERROR[difficulty - 1] * challenge).limit_length(budget)
	technique = int(_native.ai_technique()) as Technique
	return true


func _sync_native_profile() -> void:
	if _profile_revision == NativePhysics.profile_revision:
		return
	var loaded: bool = _native.load_profile_json(NativePhysics.profile_json())
	assert(loaded, "AI requires a valid native physics profile")
	_profile_revision = NativePhysics.profile_revision
	_apply_difficulty_rubber()
	_plan_valid = false


func _on_net_touched(_position: Vector3, _speed: float) -> void:
	if not rally_active or serving or phase == Phase.RECOVER:
		return
	_leave_incoming = false
	_plan_valid = false
	phase = Phase.TRACK
	_failure_retry_at = 0.0
	_next_prediction = maxf(_reaction_until, _time + 1.0 / float(PRESETS[difficulty - 1]["hz"]))
	if diagnostics_enabled:
		decision.emit("net_replan", "ball=%s velocity=%s" % [ball.global_position, ball.velocity])


func _choose_hand(contact: Vector3, seconds: float) -> void:
	# A right-handed opponent faces -X: its forehand is world -Z. Keep a
	# central hysteresis band; a late bounce must not flip the bat at contact.
	var preferred := _backhand
	if requested_technique == Technique.BANANA:
		preferred = true
	elif contact.z > 0.12:
		preferred = true
	elif contact.z < -0.12:
		preferred = false
	var front := Vector3(-1.0, 0.20, 0.0).normalized()
	var desired := _face_basis(front, contact.z, contact.y, preferred).get_rotation_quaternion()
	var other := _face_basis(front, contact.z, contact.y, not preferred).get_rotation_quaternion()
	var current := paddle._target_transform.basis.get_rotation_quaternion()
	var angle := current.angle_to(desired)
	var turn_time := maxf(angle * 1.8 / TURN_SPEED[difficulty - 1], 2.4 * sqrt(angle / TURN_ACCELERATION[difficulty - 1]))
	if seconds < turn_time + FACE_SETTLE_TIME and current.angle_to(other) + 0.20 < angle:
		preferred = not preferred
	_backhand = preferred
	_hand_chosen = true
	_native.ai_set_rubber(paddle.back_rubber if _backhand else paddle.front_rubber)


func _face_basis(front: Vector3, lateral: float, height: float = 1.1, backhand: bool = false) -> Basis:
	# Calibrated against 302 recorded PICO human strokes: forehand keeps a level-to-slightly-cocked
	# blade at table rally height, while backhand leads with the elbow and a slight natural wrist drop.
	var base_low := 99.0 if backhand else 98.0
	var base_mid := 93.0 if backhand else 88.0
	var roll := lerpf(base_low, base_mid, smoothstep(0.84, 1.28, height))
	roll = lerpf(roll, 62.0 if backhand else 58.0, smoothstep(1.42, 2.08, height))
	roll += clampf(lateral, -0.8, 0.8) * (3.0 if backhand else -3.5)
	var shaft := Vector3.UP.rotated(front, deg_to_rad(-roll if backhand else roll))
	shaft = (shaft - front * shaft.dot(front)).normalized()
	var local_front := -front if backhand else front
	return Basis(shaft.cross(local_front).normalized(), shaft, local_front).orthonormalized()


func _ready_basis(lateral: float) -> Basis:
	# Right-handed shakehand waist-ready stance: blade cocked ~20 degrees up in front of the
	# belly/ribcage, angled gently inward from the right forearm, neutral between FH and BH.
	var yaw := clampf(lateral, -0.7, 0.7) * 0.16
	var shaft := Vector3(-0.922, 0.345, 0.175).rotated(Vector3.UP, yaw).normalized()
	var front := Vector3(-0.22, 0.14, 0.965).rotated(Vector3.UP, yaw)
	front = (front - shaft * front.dot(shaft)).normalized()
	return Basis(shaft.cross(front).normalized(), shaft, front).orthonormalized()


func _target_center() -> Vector3:
	return paddle._target_transform * Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)


func _pose_floor(pose_basis: Basis) -> float:
	var blade_extent := (GameConstants.PADDLE_RADIUS + 0.002) * sqrt(maxf(0.0, 1.0 - pose_basis.z.y * pose_basis.z.y))
	blade_extent += GameConstants.PADDLE_HALF_THICKNESS * absf(pose_basis.z.y)
	var handle_extent := GameConstants.PADDLE_BLADE_OFFSET * maxf(pose_basis.y.y, 0.0) + 0.018
	return GameConstants.TABLE_TOP + 0.012 + maxf(blade_extent, handle_extent)


func _set_pose(center: Vector3, pose_basis: Basis, delta: float, snap: bool = false, _strike: bool = false) -> void:
	if delta > 0.0:
		_body.advance(_contact_center if _plan_valid else center, _stroke_basis if _plan_valid else pose_basis,
				delta, _move_speed(), MOTION_ACCELERATION[difficulty - 1])
	pose_basis = _body.preparation_basis(center, pose_basis)
	var target := _body.constrain_center(center, pose_basis)
	target.y = maxf(target.y, _pose_floor(pose_basis) + 0.001)
	if snap or not _motion.initialized:
		_motion.reset(target, pose_basis)
		_publish_motion(true)
		return
	if delta <= 0.0:
		return
	_motion.seek(target, pose_basis, delta, _move_speed(), MOTION_ACCELERATION[difficulty - 1],
			TURN_SPEED[difficulty - 1], TURN_ACCELERATION[difficulty - 1])
	_publish_motion()


func _advance_stroke(delta: float, remaining: float) -> void:
	_body.advance(_contact_center, _stroke_basis, delta, _move_speed(), MOTION_ACCELERATION[difficulty - 1])
	var entry := minf(0.035, BACKSWING_DISTANCE * 0.7 / maxf(_stroke_velocity.length(), 0.01))
	var end_time := minf(remaining, entry)
	var center := _body.constrain_center(_contact_center - _stroke_velocity * (end_time - 2.0 * delta), _stroke_basis)
	center.y = maxf(center.y, _pose_floor(_stroke_basis) + 0.001)
	_motion.arrive_position(center, _stroke_velocity, maxf(remaining - entry, 0.0) + delta,
			delta, _move_speed(), MOTION_ACCELERATION[difficulty - 1])
	_aim_stroke_rotation(delta, remaining)
	_publish_motion()


func _aim_stroke_rotation(delta: float, remaining: float) -> void:
	var turn_time := minf(remaining, FACE_SETTLE_TIME)
	var turn := _stroke_angular * -(turn_time - 2.0 * delta)
	var pose_basis := _rolled_basis(_stroke_basis, turn)
	if remaining <= FACE_SETTLE_TIME:
		_motion.track_rotation(pose_basis, _stroke_angular, delta, TURN_SPEED[difficulty - 1], TURN_ACCELERATION[difficulty - 1])
	else:
		_motion.arrive_rotation(pose_basis, _stroke_angular, remaining - FACE_SETTLE_TIME + delta,
				delta, TURN_SPEED[difficulty - 1], TURN_ACCELERATION[difficulty - 1])


func _rolled_basis(pose_basis: Basis, turn: Vector3) -> Basis:
	var angle := turn.length()
	return Basis(turn / angle, angle) * pose_basis if angle > 0.000001 else pose_basis


func _advance_follow_through(delta: float) -> void:
	var elapsed := clampf(_time - _follow_started, 0.0, _follow_duration)
	var u := elapsed / _follow_duration
	var distance_time := elapsed * (1.0 - u * u + 0.5 * u * u * u)
	var speed_weight := 1.0 - smoothstep(0.0, 1.0, u)
	var arc_blend := u * u * (3.0 - 2.0 * u)
	var arc_rate := (6.0 * u * (1.0 - u)) / maxf(_follow_duration, 0.05)
	var center := _follow_center + _follow_velocity * distance_time + _follow_arc * arc_blend
	var pose_basis := _rolled_basis(_follow_basis, _follow_angular * distance_time + _follow_wrap * arc_blend)
	_body.advance(center, pose_basis, delta, _move_speed(), MOTION_ACCELERATION[difficulty - 1])
	center = _body.constrain_center(center, pose_basis)
	center.y = maxf(center.y, _pose_floor(pose_basis) + 0.001)
	_motion.arrive(center, _follow_velocity * speed_weight + _follow_arc * arc_rate, delta,
			pose_basis, _follow_angular * speed_weight + _follow_wrap * arc_rate, delta, delta,
			_move_speed(), MOTION_ACCELERATION[difficulty - 1],
			TURN_SPEED[difficulty - 1], TURN_ACCELERATION[difficulty - 1])
	_publish_motion()


func _publish_motion(snap: bool = false) -> void:
	var pose_basis := Basis(_motion.rotation)
	# The collision geometry remains authoritative near the tabletop. A
	# constrained turn waits for clearance instead of rotating through it.
	if not snap and _motion.position.y < _pose_floor(pose_basis):
		pose_basis = paddle._target_transform.basis
		_motion.rotation = pose_basis.get_rotation_quaternion()
		_motion.angular_velocity = Vector3.ZERO
		_motion.angular_acceleration = Vector3.ZERO
		_motion.position.y = maxf(_motion.position.y, _pose_floor(pose_basis) + 0.001)
	_body.solve_joints(_motion.position, pose_basis)
	paddle.set_target_transform(Transform3D(pose_basis,
			_motion.position - pose_basis.y * GameConstants.PADDLE_BLADE_OFFSET), snap)
	if snap:
		paddle.reset_motion()


func on_ball_hit(_ball_node, contact: Vector3, _normal: Vector3) -> void:
	if serving or not rally_active:
		return
	if diagnostics_enabled:
		decision.emit("contact", "point=%s planned=%s technique=%s target=%s face=%s actual=%s physical=%s center=%s rubber=%s angular=%s remaining=%.4f hand=%s target_face=%s driver_w=%s" % [contact, _contact_center, TECHNIQUE_NAMES[technique], shot_target, _stroke_front, _normal, paddle.global_basis.z, paddle.get_blade_global_position(), str(ball.last_hit_used_rubber), paddle._commanded_angular_velocity, _contact_at - _time, "backhand" if _backhand else "forehand", paddle._target_transform.basis.z, _motion.angular_velocity])
	phase = Phase.RECOVER
	_follow_started = _time
	_follow_center = _target_center()
	_follow_basis = paddle._target_transform.basis
	_follow_velocity = _motion.velocity
	_follow_angular = _motion.angular_velocity
	var speed := maxf(_follow_velocity.length(), 0.1)
	var arc_scale := clampf(speed / 3.5, 0.35, 1.0)
	var up_arc := 0.045 if _follow_velocity.y >= -0.3 else 0.01
	_follow_arc = (Vector3(-0.045, up_arc, 0.065) if _backhand else Vector3(-0.04, up_arc + 0.01, 0.075)) * arc_scale
	_follow_wrap = Vector3(0.0, -0.32 if _backhand else 0.36, 0.0) * arc_scale
	_follow_duration = maxf(2.0 * FOLLOW_THROUGH_DISTANCE / speed,
			1.5 * speed / MOTION_ACCELERATION[difficulty - 1])
	_follow_duration = clampf(_follow_duration, 0.10, 0.25)
	_recovery_until = _time + _follow_duration
	_plan_valid = false
	_chase_valid = false
