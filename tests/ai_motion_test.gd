extends Node

var _checks := 0
var _failures := 0

func _check(ok: bool, text: String) -> void:
	_checks += 1
	if ok:
		print("PASS: ", text)
	else:
		_failures += 1
		printerr("FAIL: ", text)

func _turn(from: Quaternion, to: Quaternion) -> Vector3:
	var q := (to * from.inverse()).normalized()
	if q.w < 0.0:
		q = Quaternion(-q.x, -q.y, -q.z, -q.w)
	var axis := Vector3(q.x, q.y, q.z)
	var sine := axis.length()
	return axis * (2.0 * atan2(sine, q.w) / sine) if sine > 0.0000001 else axis * 2.0

func _ready() -> void:
	await get_tree().process_frame
	var dt := 1.0 / 180.0
	for tier in range(6):
		var driver := AIStrokeMotion.new()
		driver.reset(Vector3.ZERO, Basis.IDENTITY)
		var previous_v := Vector3.ZERO
		var previous_w := Vector3.ZERO
		var max_v := 0.0
		var max_a := 0.0
		var max_w := 0.0
		var max_alpha := 0.0
		for frame in range(720):
			var side := 1.0 if frame % 240 < 120 else -1.0
			var target := Vector3(0.4, 0.3, side * 0.6)
			var target_basis := Basis(Vector3.UP, side * 1.4)
			var before := driver.position
			var rotation_before := driver.rotation
			if frame < 480:
				driver.seek(target, target_basis, dt, AIPlayer.PRESETS[tier]["speed"],
						AIPlayer.MOTION_ACCELERATION[tier], AIPlayer.TURN_SPEED[tier], AIPlayer.TURN_ACCELERATION[tier])
			else:
				# Deliberately unreachable short deadlines still cannot teleport.
				driver.arrive(target, Vector3.ZERO, dt * 0.5, target_basis, Vector3.ZERO, dt * 0.5,
						dt, AIPlayer.PRESETS[tier]["speed"], AIPlayer.MOTION_ACCELERATION[tier],
						AIPlayer.TURN_SPEED[tier], AIPlayer.TURN_ACCELERATION[tier])
			var v := (driver.position - before) / dt
			var w := _turn(rotation_before, driver.rotation) / dt
			max_v = maxf(max_v, v.length())
			max_a = maxf(max_a, (v - previous_v).length() / dt)
			max_w = maxf(max_w, w.length())
			max_alpha = maxf(max_alpha, (w - previous_w).length() / dt)
			previous_v = v
			previous_w = w
		_check(max_v <= float(AIPlayer.PRESETS[tier]["speed"]) + 0.01,
				"tier %d bounds translation even at impossible deadlines: %.3f" % [tier + 1, max_v])
		_check(max_a <= AIPlayer.MOTION_ACCELERATION[tier] + 1.0,
				"tier %d accelerates/brakes continuously: %.3f" % [tier + 1, max_a])
		_check(max_w <= AIPlayer.TURN_SPEED[tier] + 0.01,
				"tier %d bounds turning rate: %.3f" % [tier + 1, max_w])
		_check(max_alpha <= AIPlayer.TURN_ACCELERATION[tier] + 1.0,
				"tier %d accelerates/brakes turning continuously: %.3f" % [tier + 1, max_alpha])
	var robot := AIPlayer.new()
	add_child(robot)
	robot.set_physics_process(false)
	robot.set_difficulty(6)
	var front := Vector3(-1.0, 0.2, 0.0).normalized()
	for backhand in [false, true]:
		var pose := robot._face_basis(front, 0, 1.1, backhand)
		_check(pose.z.dot(front) < -0.99999 if backhand else pose.z.dot(front) > 0.99999,
				"backhand=%s uses the actual opposite rubber" % backhand)
		_check(absf(pose.y.y) < 0.4 and pose.y.z * (1.0 if backhand else -1.0) > 0.8,
				"backhand=%s keeps a level shaft and the grip inside the blade" % backhand)
	var ready_pose := robot._ready_basis(0.0)
	_check(AIPlayer.HOME_CENTER.y >= 0.88 and AIPlayer.HOME_CENTER.y <= 1.00,
			"standby blade rests at natural waist-to-rib height instead of chest height")
	_check(ready_pose.y.y > 0.20 and ready_pose.y.y < 0.60 and ready_pose.y.z > 0.08,
			"standby racket shaft cocks upward and angles gently across the torso")
	var fh_rally := robot._face_basis(front, -0.35, 1.05, false)
	var bh_rally := robot._face_basis(front, 0.35, 1.05, true)
	_check(absf(fh_rally.y.y) < 0.12 and bh_rally.y.y < 0.0 and bh_rally.y.y > -0.22,
			"rally-height grip matches recorded human FH level shaft and BH elbow-lead wrist")
	for hand_bh in [false, true]:
		var basis_hit := robot._face_basis(front, 0.3 if hand_bh else -0.3, 1.05, hand_bh)
		var wiper := front * 2.7 * (1.0 if hand_bh else -1.0)
		var tip_vel := wiper.cross(basis_hit.y * GameConstants.PADDLE_BLADE_OFFSET)
		_check(tip_vel.y > 0.08, "backhand=%s topspin wrist roll wipes blade tip upward through contact" % hand_bh)
	robot._motion.reset(Vector3(1.5, 1.1, 0), robot._face_basis(front, 0, 1.1, false))
	robot._publish_motion(true)
	robot._choose_hand(Vector3(1.3, 1.1, 0.5), 0.01)
	_check(not robot._backhand, "late incoming ball retains reachable face instead of flipping instantly")
	robot._choose_hand(Vector3(1.3, 1.1, 0.5), 0.8)
	_check(robot._backhand, "enough preparation time selects a true backhand")
	var before_reset := robot.paddle._target_transform
	robot.reset_for_serve()
	_check(robot.paddle._target_transform.is_equal_approx(before_reset), "point reset preserves visible pose and recovers gradually")
	robot.requested_technique = AIPlayer.Technique.BANANA
	robot._choose_hand(Vector3(1.3, 1.1, 0), 0.8)
	_check(robot._backhand, "banana preparation selects the backhand rubber")
	var start := Vector3(1.4, 1.1, -0.2)
	var goal := Vector3(1.3, 1.0, 0.3)
	var final_v := Vector3(-1.0, 2.0, 0.2)
	var motion := AIStrokeMotion.new()
	motion.reset(start, Basis.IDENTITY)
	for tick in range(90):
		motion.arrive(goal, final_v, (90 - tick) * dt, Basis(Vector3.UP, 1.5), Vector3.ZERO,
				(90 - tick) * dt, dt, 40.0, 500.0, 24.0, 280.0)
	_check(motion.position.distance_to(goal) < 0.00001 and motion.velocity.distance_to(final_v) < 0.00001,
			"timed stroke reaches both contact point and physical contact velocity")
	_check(absf(motion.rotation.dot(Basis(Vector3.UP, 1.5).get_rotation_quaternion())) > 0.99999,
			"timed turn reaches solved contact orientation without final angle snap")
	var tracker := AIStrokeMotion.new()
	tracker.reset(Vector3.ZERO, Basis(Vector3.UP, 0.25))
	var last_w := Vector3.ZERO
	var max_tracking_alpha := 0.0
	for tick in range(180):
		var rotation_before := tracker.rotation
		tracker.track_rotation(Basis(Vector3.FORWARD, (tick + 1) * dt * 1.2), Vector3.FORWARD * 1.2, dt, 20.0, 240.0)
		var actual_w := _turn(rotation_before, tracker.rotation) / dt
		max_tracking_alpha = maxf(max_tracking_alpha, actual_w.distance_to(last_w) / dt)
		last_w = actual_w
	_check(Basis(tracker.rotation).z.angle_to(Vector3.BACK) < deg_to_rad(0.1), "moving wrist servo settles physical face while maintaining roll")
	_check(max_tracking_alpha <= 241.0, "moving wrist servo preserves published angular acceleration limit")
	var body := AIBodyMotion.new()
	for lateral in [-0.8, 0.0, 0.8]:
		var target := Vector3(1.25, 1.12, lateral)
		var pose := robot._face_basis(front, lateral, target.y, lateral > 0.1)
		for tick in range(180):
			body.advance(target, pose, dt, 5.2, 110.0)
		var constrained := body.constrain_center(target, pose)
		body.solve_joints(constrained, pose)
		_check(constrained.distance_to(target) < 0.01, "body positions shoulder to reach prepared FH/central/BH contact")
		_check(absf(body.shoulder.distance_to(body.elbow) - AIBodyMotion.UPPER_ARM) < 0.0001
				and absf(body.elbow.distance_to(body.wrist) - AIBodyMotion.FOREARM) < 0.0001,
				"analytic shoulder/elbow/wrist chain preserves both limb lengths")
		var far := body.constrain_center(target + Vector3(0, 0, 2), pose)
		_check((far - pose.y * GameConstants.PADDLE_BLADE_OFFSET).distance_to(body.shoulder) <= AIBodyMotion.MAX_REACH + 0.0001,
				"unreachable target is bounded by anatomical reach before motion interpolation")
	var easy_pressure := body.pressure(Vector3(1.3, 1.1, 0.6), Basis.IDENTITY, 0.8, Vector3(1.4, 1.1, 0.6), 5.2)
	var rushed_pressure := body.pressure(Vector3(1.3, 1.1, -0.9), Basis.IDENTITY, 0.05, Vector3(1.4, 1.1, 0.6), 5.2)
	_check(rushed_pressure > easy_pressure + 0.3, "late extended reach degrades stroke quality more than a settled contact")
	robot.queue_free()
	print("AI MOTION TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(0 if _failures == 0 else 1)
