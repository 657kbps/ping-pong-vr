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


func _ready() -> void:
	await get_tree().process_frame
	var room := Node3D.new()
	add_child(room)
	RoomBuilder.build(room)
	var ball := PingPongBall.new()
	var robot := AIPlayer.new()
	robot.configure(ball, 4)
	add_child(robot)
	add_child(ball)
	ball.set_paddles([robot.paddle])
	ball.simulation_enabled = true
	await get_tree().physics_frame
	var state := {"hits": 0, "own": 0, "returned": 0, "nets": 0, "illegal": false, "decisions": [],
			"face_error": INF, "bat_velocity_error": INF}
	ball.net_touched.connect(func(_position, _speed): state["nets"] = int(state["nets"]) + 1)
	ball.paddle_hit.connect(func(_paddle, _pos, _speed, normal):
		state["hits"] = int(state["hits"]) + 1
		state["face_error"] = normal.angle_to(robot._stroke_front)
		state["bat_velocity_error"] = ball.last_hit_paddle_velocity.distance_to(robot._stroke_velocity)
		if int(state["own"]) != 1:
			state["illegal"] = true
	)
	ball.table_bounced.connect(func(_pos, _speed, side):
		if side == GameConstants.SIDE_AI:
			state["own"] = int(state["own"]) + 1
		elif int(state["hits"]) > 0:
			state["returned"] = int(state["returned"]) + 1
	)
	robot.decision.connect(func(event, details): state["decisions"].append(event + ": " + details))
	_check(absf(robot.paddle.global_basis.y.dot(Vector3.UP)) < 0.8,
			"ready racket shaft rests diagonally rather than upright")
	for lateral in [-0.6, 0.6]:
		var front := Vector3(-1.0, 0.3, 0.1).normalized()
		var basis := robot._face_basis(front, lateral)
		_check(basis.z.distance_to(front) < 0.0001 and absf(basis.y.y) < 0.8,
				"forehand/backhand roll preserves solved rubber normal: %.1f" % lateral)
	var shots := [
		{"name": "drive", "v": Vector3(6.0, 1.5, 0.0), "spin": Vector3.ZERO, "z": 0.2},
		{"name": "short", "v": Vector3(3.0, 1.7, 0.0), "spin": Vector3.ZERO, "z": -0.15, "origin": Vector3(-0.8, 1.1, -0.15)},
		{"name": "fast", "v": Vector3(10.0, 0.6, 0.0), "spin": Vector3.ZERO, "z": 0.1},
		{"name": "topspin", "v": Vector3(6.0, 1.8, 0.0), "spin": Vector3(0.0, 0.0, -120.0), "z": 0.1},
		{"name": "backspin", "v": Vector3(5.0, 1.5, 0.0), "spin": Vector3(0.0, 0.0, 120.0), "z": -0.1},
		{"name": "sidespin", "v": Vector3(6.0, 1.5, 0.0), "spin": Vector3(0.0, 120.0, 0.0), "z": 0.2},
		{"name": "wide_forehand", "v": Vector3(6.0, 1.5, 1.3), "spin": Vector3.ZERO, "z": 0.0},
		{"name": "wide_backhand", "v": Vector3(6.0, 1.5, -1.3), "spin": Vector3.ZERO, "z": 0.0},
		{"name": "reverse_sidespin", "v": Vector3(6.0, 1.5, 0.0), "spin": Vector3(0.0, -120.0, 0.0), "z": -0.2},
		{"name": "high_arc", "v": Vector3(4.5, 3.2, 0.0), "spin": Vector3.ZERO, "z": -0.1},
	]
	# Real session 2026-10-30 11:07:14: low double-bounce serve and two
	# near-net log shots. Under measured-v3 the 38 s shot clears the tape;
	# the 73 s shot remains a genuine net clip.
	shots.append({"name": "log_low_serve_19s", "origin": Vector3(-1.407, 0.933, 0.175),
		"v": Vector3(3.285, 1.321, -0.875), "spin": Vector3(-20.219, 5.854, -38.727), "z": 0.175})
	shots.append({"name": "log_net_clear_38s", "origin": Vector3(-1.157, 0.863, 0.142),
		"v": Vector3(2.661, 2.564, -0.040), "spin": Vector3(11.332, 18.455, 43.156), "z": 0.142,
		"net_expect": "clear"})
	shots.append({"name": "log_net_clip_73s", "origin": Vector3(-0.907748, 1.162238, -0.030232),
		"v": Vector3(2.705184, 1.068483, -0.387386), "spin": Vector3(-12.977, 3.588, 54.511), "z": 0.017,
		"net_expect": "clip"})
	var serve := Trajectory.find_serve(Vector3(1.51, 1.27, 0.1), Vector3.ZERO)
	var serve_v: Vector3 = serve["velocity"]
	serve_v.x = -serve_v.x
	shots.append({"name": "two_bounce_serve", "v": serve_v, "spin": Vector3.ZERO, "z": 0.1,
			"origin": Vector3(-1.51, 1.27, 0.1)})
	for level in range(1, 5):
		robot.set_difficulty(level)
		for shot in shots:
			ball.hide_ball()
			robot.reset_for_serve()
			await get_tree().physics_frame
			state["hits"] = 0
			state["nets"] = 0
			state["own"] = 0
			state["returned"] = 0
			state["illegal"] = false
			state["decisions"] = []
			state["face_error"] = INF
			state["bat_velocity_error"] = INF
			robot.set_rally_active(true)
			ball.launch_from(shot.get("origin", Vector3(-1.5, 1.0, float(shot["z"]))), shot["v"], shot["spin"])
			for tick in range(450):
				await get_tree().physics_frame
				if int(state["returned"]) > 0 or int(state["own"]) >= 2 or ball.global_position.y < 0.25:
					break
			var label := "%s %s" % [robot.get_difficulty_name(), shot["name"]]
			if str(shot["name"]).begins_with("log_net_"):
				var expect_clip := str(shot.get("net_expect", "clip")) == "clip"
				if expect_clip:
					_check(int(state["nets"]) > 0, label + " physically clips the net before interception")
				else:
					_check(int(state["nets"]) == 0, label + " clears the net under measured-v3")
			_check(int(state["own"]) >= 1, label + " fixture bounces on AI side")
			_check(int(state["hits"]) == 1 and not bool(state["illegal"]), label + " makes one legal physical return")
			_check(int(state["returned"]) >= 1, label + " lands on player table")
			if level == 3 and str(shot["name"]) == "fast":
				# This bounce changes the plan from a near-flat block to a
				# 45-degree face with only ~50 ms left. The live contact must
				# use the solved face and velocity, not a still-turning bat.
				_check(float(state["face_error"]) < deg_to_rad(0.25),
						label + " reaches the solved face before impact")
				_check(float(state["bat_velocity_error"]) < 0.05,
						label + " holds the solved bat velocity at impact")
			if int(state["returned"]) == 0:
				print("AI_DIAGNOSTIC ", label, " ball=", ball.global_position, " velocity=", ball.velocity,
						" bat=", robot.paddle.get_blade_global_position(), " decisions=", state["decisions"])
	# Consecutive shots reuse the live AI state, including its recovery and
	# shot-id bookkeeping; launch_from resets rally_hits to zero each round.
	for index in range(12):
		ball.hide_ball()
		await get_tree().create_timer(0.45).timeout
		state["hits"] = 0
		state["own"] = 0
		state["returned"] = 0
		state["illegal"] = false
		var z := -0.3 if index % 2 == 0 else 0.3
		ball.launch_from(Vector3(-1.5, 1.0, z), Vector3(6.0, 1.5, 0.0), Vector3.ZERO)
		for tick in range(400):
			await get_tree().physics_frame
			if int(state["returned"]) > 0 or int(state["own"]) >= 2:
				break
		_check(int(state["hits"]) == 1 and int(state["returned"]) > 0 and not bool(state["illegal"]),
				"consecutive round %d reacquires and returns" % index)
	# A player strike must also re-arm an ongoing rally without resetting the
	# opponent or replacing its state. Preserve increasing hit IDs here.
	for index in range(8):
		state["hits"] = 0
		state["own"] = 0
		state["returned"] = 0
		state["illegal"] = false
		ball.global_position = Vector3(-1.5, 1.0, -0.25 if index % 2 == 0 else 0.25)
		ball.velocity = Vector3(6.0, 1.5, 0.0)
		ball.spin = Vector3.ZERO
		ball.rally_hits += 1
		ball.ai_bounces_since_hit = 0
		ball.player_bounces_since_hit = 0
		for tick in range(400):
			await get_tree().physics_frame
			if int(state["returned"]) > 0 or int(state["own"]) >= 2:
				break
		_check(int(state["hits"]) == 1 and int(state["returned"]) > 0 and not bool(state["illegal"]),
				"ongoing rally strike %d re-arms after previous return" % index)
	robot.queue_free()
	ball.queue_free()
	room.queue_free()
	await get_tree().process_frame
	print("AI TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)
