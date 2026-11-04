class_name AIPlayer
extends Node3D

signal serve_launched(origin: Vector3, velocity: Vector3, spin: Vector3)
signal decision(event: String, details: String)

# Difficulty changes reachable speed and reaction, never a dice roll to miss.
const PRESETS := [
	{"name": "ROOKIE", "speed": 2.6, "reaction": 0.20},
	{"name": "NORMAL", "speed": 3.8, "reaction": 0.12},
	{"name": "PRO", "speed": 5.2, "reaction": 0.075},
	{"name": "MASTER", "speed": 6.5, "reaction": 0.035},
]
const HOME_CENTER := Vector3(1.65, 1.13, 0.12)
const SERVE_LIFT_TIME := 1.15
const SWING_LEAD := 0.12
const CONTACT_OFFSET := GameConstants.BALL_RADIUS + GameConstants.PADDLE_HALF_THICKNESS
# AI planning does not need the live 180 Hz contact cadence. A 60 Hz rollout
# keeps the landing estimate accurate while cutting solver CPU cost by half.
const SOLVER_SIM_DT := 1.0 / 60.0
# Lobbed balls can be struck above the normal 1.95 m envelope. Only widen the
# window while the ball is still descending, so the AI does not chase a ball
# that is already rising away after a bounce.
const HIGH_ARC_BALL_Y := 1.40
const HIGH_ARC_CONTACT_MAX_Y := 2.10

enum Phase { READY, TRACK, STRIKE, RECOVER }
var difficulty := 2
var ball = null
var paddle: Paddle
var rally_active := false
var serving := false
var paused := false
var phase := Phase.READY
var _rng := RandomNumberGenerator.new()
var _time := 0.0
var _serve_timer := 0.0
var _serve_z := 0.0
var _post_serve_lock := 0.0
var _read_shot_id := -999
var _reaction_until := 0.0
var _next_prediction := 0.0
var _contact_at := 0.0
var _contact_center := HOME_CENTER
var _stroke_front := Vector3(-1.0, 0.18, 0.0).normalized()
var _stroke_velocity := Vector3(-0.7, 0.0, 0.0)
var _stroke_basis := Basis.IDENTITY
var _recovery_until := 0.0
var _plan_valid := false
var _reported_unreachable := false
var _solved_velocity := Vector3.INF
var _solved_bounces := -1


func configure(ball_ref = null, difficulty_level: int = 2) -> void:
	ball = ball_ref
	set_difficulty(difficulty_level)


func _ready() -> void:
	_rng.randomize()
	paddle = Paddle.new()
	paddle.name = "AIPaddle"
	paddle.setup(GameConstants.SIDE_AI, "ai", self)
	add_child(paddle)
	_apply_difficulty_rubber()
	if ball != null:
		ball.net_touched.connect(_on_net_touched)
	reset_for_serve()


func set_difficulty(level: int) -> void:
	difficulty = clampi(level, 1, 4)
	if paddle != null:
		_apply_difficulty_rubber()


func _apply_difficulty_rubber() -> void:
	# Equipment is part of difficulty, as in the reference game: a world-class
	# opponent uses a tackier sheet, not an invisible impulse or extra reach.
	var preset: String = ["soft", "balanced", "hard", "hard"][difficulty - 1]
	paddle.set_rubber_preset(preset)


func get_difficulty_name() -> String:
	return str(PRESETS[difficulty - 1]["name"])


func get_difficulty() -> int:
	return difficulty


func _move_speed() -> float:
	return float(PRESETS[difficulty - 1]["speed"])


func set_rally_active(value: bool) -> void:
	rally_active = value
	if not value:
		_plan_valid = false
		_read_shot_id = -999
		phase = Phase.READY


func set_paused(value: bool) -> void:
	paused = value
	if paddle != null:
		paddle.freeze = value
		if value:
			paddle.collision_enabled = false
		paddle.reset_motion()


func reset_for_serve() -> void:
	serving = false
	set_rally_active(false)
	_post_serve_lock = 0.0
	_recovery_until = 0.0
	if paddle != null:
		paddle.collision_enabled = false
		_set_pose(HOME_CENTER, _ready_basis(HOME_CENTER.z), 0.0, true)


func prepare_serve() -> void:
	reset_for_serve()
	serving = true
	_serve_timer = SERVE_LIFT_TIME
	_serve_z = _rng.randf_range(-0.42, 0.42)


func get_serve_anchor() -> Vector3:
	var progress := clampf(1.0 - _serve_timer / SERVE_LIFT_TIME, 0.0, 1.0)
	var toss_t := clampf((progress - 0.18) / 0.82, 0.0, 1.0)
	return Vector3(1.52, 1.08 + sin(toss_t * PI) * 0.30, _serve_z * 0.55)


func _execute_serve() -> void:
	var spin := Vector3(_rng.randf_range(-24.0, 24.0), 0.0, _rng.randf_range(-45.0, 45.0))
	var origin := get_serve_anchor()
	var solution := Trajectory.find_serve(origin, spin, _rng)
	serving = false
	_post_serve_lock = 0.28
	serve_launched.emit(origin, solution["velocity"], solution["spin"])


func _physics_process(delta: float) -> void:
	if paused:
		return
	_time += delta
	if serving:
		_serve_timer -= delta
		var progress := clampf(1.0 - _serve_timer / SERVE_LIFT_TIME, 0.0, 1.0)
		var anchor := get_serve_anchor()
		var serve_center := Vector3(2.0, anchor.y - 0.10, anchor.z).lerp(
				Vector3(1.55, anchor.y + 0.01, anchor.z), smoothstep(0.58, 0.96, progress))
		_set_pose(serve_center, _ready_basis(serve_center.z), delta)
		if _serve_timer <= 0.0:
			_execute_serve()
		return
	_post_serve_lock = maxf(0.0, _post_serve_lock - delta)
	if not rally_active or ball == null or not ball.active or ball.held:
		_plan_valid = false
		_read_shot_id = -999
		phase = Phase.READY
		paddle.collision_enabled = false
		_set_pose(HOME_CENTER, _ready_basis(HOME_CENTER.z), delta)
		return

	if phase == Phase.RECOVER:
		paddle.collision_enabled = false
		# Follow through with the impact face fixed, then return to ready.
		if _time < _recovery_until:
			var follow_through_center := _target_center() + _stroke_velocity * delta * 0.5
			_set_pose(follow_through_center, _stroke_basis, delta)
			return
		phase = Phase.READY

	var incoming: bool = ball.velocity.x > 0.12 and int(ball.ai_bounces_since_hit) < 2
	if not incoming or _post_serve_lock > 0.0:
		paddle.collision_enabled = false
		_plan_valid = false
		phase = Phase.READY
		_set_pose(HOME_CENTER, _ready_basis(HOME_CENTER.z), delta)
		return

	if int(ball.rally_hits) != _read_shot_id:
		_read_shot_id = int(ball.rally_hits)
		_reaction_until = _time + float(PRESETS[difficulty - 1]["reaction"])
		_next_prediction = _reaction_until
		_plan_valid = false
		_reported_unreachable = false
		phase = Phase.TRACK

	# A real bounce can occur during the backswing; reconcile it once even
	# after committing, before the final constant-velocity contact segment.
	if _time >= _next_prediction and (phase != Phase.STRIKE \
			or (_solved_bounces != int(ball.ai_bounces_since_hit) and _contact_at - _time > 0.04)):
		_next_prediction = _time + 0.045
		_update_plan()

	if not _plan_valid:
		paddle.collision_enabled = false
		# Read the approaching ball even when a net clip has no predictable
		# crossing yet. Waiting motionless at the end line makes a legal
		# dribbler impossible to reach after its first bounce.
		if _time >= _reaction_until:
			var ready_center := Vector3(1.02, 1.04, clampf(ball.global_position.z + ball.velocity.z * 0.30, -0.85, 0.85))
			_set_pose(ready_center, _ready_basis(ready_center.z), delta)
		return
	var remaining := _contact_at - _time
	if remaining <= SWING_LEAD:
		phase = Phase.STRIKE
	# Positioning ends BEFORE impact; the last segment has a fixed face and
	# constant deliberate bat velocity, not a servo chasing the departing ball.
	var center := _contact_center - _stroke_velocity * minf(remaining, SWING_LEAD)
	_set_pose(center, _stroke_basis, delta, false, phase == Phase.STRIKE)
	paddle.collision_enabled = int(ball.ai_bounces_since_hit) == 1
	if remaining < -0.16:
		decision.emit("miss", "ball=%s bat=%s" % [ball.global_position, paddle.get_blade_global_position()])
		_plan_valid = false
		phase = Phase.READY


func _update_plan() -> void:
	var samples := Trajectory.return_window(ball.global_position, ball.velocity, ball.spin,
			int(ball.ai_bounces_since_hit))
	var best: Dictionary = {}
	var best_score := INF
	var current := _target_center()
	var move_speed := _move_speed()
	var planned_contact_x := (_contact_center + _stroke_front * CONTACT_OFFSET).x
	var contact_max_y := 1.95
	if ball.global_position.y > HIGH_ARC_BALL_Y and ball.velocity.y < 0.0:
		contact_max_y = HIGH_ARC_CONTACT_MAX_Y
	for sample in samples:
		var pos: Vector3 = sample["position"]
		var t: float = sample["time"]
		# Keep the whole blade above the table. Reach forward for short balls,
		# and step outside the end line for deep ones.
		if pos.x < 0.20 or pos.x > 2.35 or pos.y < 0.85 or pos.y > contact_max_y or absf(pos.z) > 1.20:
			continue
		var travel := current.distance_to(pos + Vector3(0.10, 0.0, 0.0))
		if not _plan_valid and travel > move_speed * maxf(t - 0.055, 0.0):
			continue
		var score := absf(pos.x - 1.30) * 0.45 + absf(pos.y - 1.10) * 0.7 + travel * 0.15
		if _plan_valid:
			# Correct the same interception after the real table bounce. Do not
			# keep moving the appointment downstream as remaining time shrinks.
			score = absf(pos.x - planned_contact_x) * 10.0
		if t < 0.16:
			score += 0.6
		if score < best_score:
			best_score = score
			best = sample
	if best.is_empty():
		if not _plan_valid and not _reported_unreachable:
			decision.emit("unreachable", "samples=%d ball=%s velocity=%s" % [samples.size(), ball.global_position, ball.velocity])
			_reported_unreachable = true
		return
	var contact: Vector3 = best["position"]
	# Solve only when acquiring or when bounce/spin changes the contact state.
	var incoming_velocity: Vector3 = best["velocity"]
	if not _plan_valid or _solved_bounces != int(ball.ai_bounces_since_hit) \
			or incoming_velocity.distance_to(_solved_velocity) > 0.15:
		_solve_stroke(contact, incoming_velocity, best["spin"])
		_solved_velocity = incoming_velocity
		_solved_bounces = int(ball.ai_bounces_since_hit)
	_contact_center = contact - _stroke_front * CONTACT_OFFSET
	_contact_at = _time + float(best["time"])
	_stroke_basis = _face_basis(_stroke_front, contact.z, contact.y)
	if not _plan_valid:
		decision.emit("plan", "contact=%s in=%.3f bat_velocity=%s normal=%s" % [contact, float(best["time"]), _stroke_velocity, _stroke_front])
	_plan_valid = true


func _solve_stroke(contact: Vector3, incoming: Vector3, incoming_spin: Vector3) -> void:
	var native: Variant = NativePhysics.kernel()
	if native != null:
		var solution: Dictionary = native.solve_stroke_limited(contact, incoming, incoming_spin, paddle.front_rubber, _move_speed())
		_stroke_front = solution["front"]
		_stroke_velocity = solution["velocity"]
		return
	_stroke_front = Vector3(-1.0, 0.2, 0.0).normalized()
	_stroke_velocity = Vector3(-0.7, 0.0, 0.0)
	# Face yaw counters sideways incoming motion as well as sidespin. Solve
	# the same thin-shell friction impulse as the real rubber contact.
	var yaw_center := atan2(-incoming.z, maxf(incoming.x, 0.5)) * 0.5
	var best := {"score": INF, "elevation": 0.0, "yaw": 0.0, "speed": 0.0,
			"front": _stroke_front, "velocity": _stroke_velocity}

	# Coarse search: 5 elevations x 3 yaws x 4 speeds = 60 candidates.
	for elevation in [-15.0, 0.0, 15.0, 30.0, 45.0]:
		for yaw_offset in [-10.0, 0.0, 10.0]:
			var normal := _stroke_candidate_normal(yaw_center, elevation, yaw_offset)
			for speed in [0.0, 1.0, 2.2, 3.8]:
				var candidate := _score_stroke_with_normal(
						contact, incoming, incoming_spin, elevation, yaw_offset, speed, normal)
				if float(candidate["score"]) < float(best["score"]):
					best = candidate

	# Refine around the coarse winner: 3 x 3 x 3 = 27 more candidates.
	if float(best["score"]) < INF:
		var base_elevation := float(best["elevation"])
		var base_yaw := float(best["yaw"])
		var base_speed := float(best["speed"])
		for elevation in [base_elevation - 7.5, base_elevation, base_elevation + 7.5]:
			for yaw_offset in [base_yaw - 5.0, base_yaw, base_yaw + 5.0]:
				var normal := _stroke_candidate_normal(yaw_center, elevation, yaw_offset)
				for speed in [maxf(0.0, base_speed - 0.8), base_speed,
						minf(4.0, base_speed + 0.8)]:
					var candidate := _score_stroke_with_normal(
							contact, incoming, incoming_spin, elevation, yaw_offset, speed, normal)
					if float(candidate["score"]) < float(best["score"]):
						best = candidate

	_stroke_front = best["front"]
	_stroke_velocity = best["velocity"]


func _score_stroke_candidate(contact: Vector3, incoming: Vector3, incoming_spin: Vector3,
		yaw_center: float, elevation: float, yaw_offset: float, speed: float) -> Dictionary:
	return _score_stroke_with_normal(contact, incoming, incoming_spin,
			elevation, yaw_offset, speed, _stroke_candidate_normal(yaw_center, elevation, yaw_offset))


func _stroke_candidate_normal(yaw_center: float, elevation: float, yaw_offset: float) -> Vector3:
	var pitch := deg_to_rad(elevation)
	var yaw := yaw_center + deg_to_rad(yaw_offset)
	return Vector3(-cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw))


func _score_stroke_with_normal(contact: Vector3, incoming: Vector3, incoming_spin: Vector3,
		elevation: float, yaw_offset: float, speed: float, normal: Vector3) -> Dictionary:
	speed = clampf(speed, 0.0, _move_speed())
	var bat_velocity := Vector3(-speed, 0.0, 0.0)
	var relative := incoming - bat_velocity
	if relative.dot(normal) >= -0.1:
		return {"score": INF}
	# Share the live rubber law (normal curve, Coulomb limit, lateral
	# restitution and thin-shell spin) with the AI plan. The AI never adds
	# an impulse after contact; it only chooses a face and a bat speed that
	# this model predicts will land.
	var response := GameConstants.rubber_contact(
			normal, incoming, incoming_spin, bat_velocity, paddle.front_rubber)
	if not bool(response.get("valid", false)):
		return {"score": INF}
	var outgoing: Vector3 = response["velocity"]
	var outgoing_spin: Vector3 = response["spin"]
	var landing := Trajectory.evaluate_first_bounce(
			contact, outgoing, outgoing_spin, 2.2, SOLVER_SIM_DT)
	if not bool(landing.get("valid", false)) or int(landing.get("side", 0)) != GameConstants.SIDE_PLAYER:
		return {"score": INF}
	var pos: Vector3 = landing["position"]
	var score: float = absf(pos.x + 0.72) + absf(pos.z) * 0.9 + speed * 0.025
	if absf(pos.z) > 0.58 or pos.x < -1.15 or pos.x > -0.22:
		score += 1.0
	# Prefer a visible safety margin over the net; a low clearing shot can
	# clip on the live contact because the solver's contact pose is approximate.
	var clearance := float(landing.get("net_clearance", 999.0))
	if clearance < 0.06:
		score += (0.06 - clearance) * 20.0
	return {"score": score, "elevation": elevation, "yaw": yaw_offset,
			"speed": speed, "front": normal, "velocity": bat_velocity}


func _on_net_touched(_position: Vector3, _speed: float) -> void:
	if not rally_active or serving or phase == Phase.RECOVER:
		return
	# The collision changed both velocity and spin without a new shot ID.
	# Invalidate the appointment, not the player's reaction timer. Predict
	# on the next physics tick, after Jolt has resolved the net contact.
	_plan_valid = false
	phase = Phase.TRACK
	_next_prediction = _time + 1.0 / float(Engine.physics_ticks_per_second)
	_reported_unreachable = false
	decision.emit("net_replan", "ball=%s velocity=%s" % [ball.global_position, ball.velocity])


func _face_basis(front: Vector3, lateral: float, height: float = 1.1) -> Basis:
	# Roll about the rubber normal leaves its physical face unchanged. The
	# handle lies diagonally across the body, mirroring forehand/backhand.
	# Low net dribblers need a nearly sideways handle so the grip and
	# blade stay above the table rather than imposing a fixed height gate.
	var roll := lerpf(80.0, 52.0, smoothstep(0.85, 0.99, height))
	var shaft := Vector3.UP.rotated(front, deg_to_rad(roll if lateral >= 0.0 else -roll))
	shaft = (shaft - front * shaft.dot(front)).normalized()
	return Basis(shaft.cross(front).normalized(), shaft, front).orthonormalized()


func _ready_basis(lateral: float) -> Basis:
	return _face_basis(Vector3(-1.0, 0.22, 0.0).normalized(), lateral)


func _target_center() -> Vector3:
	return paddle._target_transform * Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)


func _set_pose(center: Vector3, pose_basis: Basis, delta: float, snap: bool = false, strike: bool = false) -> void:
	var next_center := center
	var next_basis := pose_basis
	if not snap:
		next_center = _target_center().move_toward(center, _move_speed() * delta)
		var current := paddle._target_transform.basis.get_rotation_quaternion()
		var target := pose_basis.get_rotation_quaternion()
		var rotation_weight := minf(delta * 18.0, 1.0)
		if strike:
			# A bounce can change the solved face during the backswing. Finish
			# that turn at the bat's bounded angular speed, then hold the exact
			# face: exponential smoothing leaves residual rotation at impact
			# and invalidates the solver's fixed-normal contact prediction.
			var angle := current.angle_to(target)
			rotation_weight = minf(GameConstants.PADDLE_MAX_ANGULAR_SPEED * delta / maxf(angle, 0.00001), 1.0)
		next_basis = Basis(current.slerp(target, rotation_weight))
	paddle.set_target_transform(Transform3D(next_basis,
			next_center - next_basis.y * GameConstants.PADDLE_BLADE_OFFSET), snap)
	if snap:
		paddle.reset_motion()


func on_ball_hit(_ball_node, contact: Vector3, _normal: Vector3) -> void:
	if serving or not rally_active:
		return
	decision.emit("contact", "point=%s planned=%s error_mm=%.1f" % [contact, _contact_center, contact.distance_to(_contact_center) * 1000.0])
	phase = Phase.RECOVER
	_recovery_until = _time + 0.16
	_plan_valid = false
	# No ball impulses, velocity replacement or post-contact corrections.
