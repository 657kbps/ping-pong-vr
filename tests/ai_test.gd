extends Node

var _checks := 0
var _failures := 0
var _trace_enabled := false
var _trace_label := ""
var _trace_started := 0.0
var _motion_frames: Array[Dictionary] = []
var _motion_hits: Array[Dictionary] = []
var _shot_outcomes: Array[Dictionary] = []
var _front_hits := [0, 0, 0, 0, 0, 0, 0]
var _back_hits := [0, 0, 0, 0, 0, 0, 0]


func _check(ok: bool, text: String) -> void:
	_checks += 1
	if ok:
		print("PASS: ", text)
	else:
		_failures += 1
		printerr("FAIL: ", text)


func _ready() -> void:
	_trace_enabled = OS.get_cmdline_user_args().has("--motion-trace")
	await get_tree().process_frame
	var room := Node3D.new()
	add_child(room)
	RoomBuilder.build(room)
	var ball := PingPongBall.new()
	var robot := AIPlayer.new()
	robot.configure(ball, 6)
	robot.diagnostics_enabled = true
	add_child(robot)
	add_child(ball)
	ball.set_paddles([robot.paddle])
	ball.simulation_enabled = true
	await get_tree().physics_frame
	var state := {"hits": 0, "own": 0, "returned": 0, "nets": 0, "illegal": false, "decisions": [],
			"face_error": INF, "bat_velocity_error": INF, "apex": 0.0}
	ball.net_touched.connect(func(_position, _speed): state["nets"] = int(state["nets"]) + 1)
	ball.paddle_hit.connect(func(_paddle, _pos, _speed, normal):
		state["hits"] = int(state["hits"]) + 1
		state["face_error"] = normal.angle_to(robot._stroke_front)
		state["bat_velocity_error"] = ball.last_hit_paddle_velocity.distance_to(robot._stroke_velocity)
		if robot.paddle.last_rubber_side == "back":
			_back_hits[robot.difficulty] += 1
		else:
			_front_hits[robot.difficulty] += 1
		if _trace_enabled and not _trace_label.is_empty():
			_motion_hits.append({"label": _trace_label, "level": robot.difficulty, "time": robot._time - _trace_started,
					"rubber": robot.paddle.last_rubber_side, "angular_rad_s": robot.paddle._commanded_angular_velocity.length(),
					"speed_m_s": ball.last_hit_paddle_velocity.length(), "face_error_deg": rad_to_deg(float(state["face_error"])),
					"velocity_error_m_s": state["bat_velocity_error"], "technique": AIPlayer.TECHNIQUE_NAMES[robot.technique]})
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
	# near-net log shots. Under the current calibrated physics, the 38 s shot clears the tape;
	# the 73 s shot also clears the actual tape once the old 6 mm scoring halo is removed.
	shots.append({"name": "log_low_serve_19s", "origin": Vector3(-1.407, 0.933, 0.175),
		"v": Vector3(3.285, 1.321, -0.875), "spin": Vector3(-20.219, 5.854, -38.727), "z": 0.175})
	shots.append({"name": "log_net_clear_38s", "origin": Vector3(-1.157, 0.863, 0.142),
		"v": Vector3(2.661, 2.564, -0.040), "spin": Vector3(11.332, 18.455, 43.156), "z": 0.142,
		"net_expect": "clear"})
	shots.append({"name": "log_net_clip_73s", "origin": Vector3(-0.907748, 1.162238, -0.030232),
		"v": Vector3(2.705184, 1.068483, -0.387386), "spin": Vector3(-12.977, 3.588, 54.511), "z": 0.017,
		"net_expect": "clear"})
	# 2026-11-07 master single-player: a player return clipped the tape and
	# dropped almost vertically on the AI side. It bounced twice near the net
	# because the short-ball chase was clamped behind the table edge. Start at
	# the measured post-net state so this regression is independent of cloth
	# deflection.
	shots.append({"name": "log_short_drop_515s", "origin": Vector3(0.02, 0.925, 0.213),
		"v": Vector3(0.198, 0.923, -0.745), "spin": Vector3(-34.8, 5.1, -31.6), "z": 0.213,
		"master_only": true})
	# 2026-11-05 PICO: these legal, moderately slow serves caused repeated
	# feed solve failures. Start at the real ball centre after rubber contact.
	shots.append({"name": "log_pico_773s", "origin": Vector3(-1.667271, 0.933859, 0.305586),
		"v": Vector3(3.005557, 2.328522, 0.201496), "spin": Vector3(-20.425014, 9.501528, -144.409470), "z": 0.305586})
	shots.append({"name": "log_pico_778s", "origin": Vector3(-1.730963, 0.965566, 0.328092),
		"v": Vector3(3.169981, 1.858148, -0.072767), "spin": Vector3(-21.775108, 0.980294, -134.354416), "z": 0.328092})
	var real_fixtures: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/pico_ai_short_and_own_half.json"))
	for real_shot: Dictionary in real_fixtures["shots"]:
		var origin_values: Array = real_shot["origin"]
		var velocity_values: Array = real_shot["velocity"]
		var spin_values: Array = real_shot["spin"]
		shots.append({"name": real_shot["name"], "origin": Vector3(origin_values[0], origin_values[1], origin_values[2]),
				"v": Vector3(velocity_values[0], velocity_values[1], velocity_values[2]),
				"spin": Vector3(spin_values[0], spin_values[1], spin_values[2]), "z": origin_values[2]})
	var serve := Trajectory.find_serve(Vector3(1.51, 1.27, 0.1), Vector3.ZERO)
	var serve_v: Vector3 = serve["velocity"]
	serve_v.x = -serve_v.x
	shots.append({"name": "two_bounce_serve", "v": serve_v, "spin": Vector3.ZERO, "z": 0.1,
			"origin": Vector3(-1.51, 1.27, 0.1)})
	# Reproducible legal stress shots, with compound spin and mixed depths/angles.
	# Rotate a native-validated AI-to-player shot 180 degrees around Y.
	var stress_rng := RandomNumberGenerator.new()
	stress_rng.seed = 987654
	for index in range(30):
		var from := Vector3(1.50, stress_rng.randf_range(0.98, 1.65), stress_rng.randf_range(-0.55, 0.55))
		var target := Vector3(stress_rng.randf_range(-1.22, -0.25), GameConstants.TABLE_TOP, stress_rng.randf_range(-0.60, 0.60))
		var spin := Vector3(stress_rng.randf_range(-50.0, 50.0), stress_rng.randf_range(-180.0, 180.0), stress_rng.randf_range(-200.0, 200.0))
		var solution := Trajectory.find_shot(from, target, spin, 19.0)
		_check(bool(solution["valid"]), "native-generated compound-spin stress fixture %d is legal" % index)
		if bool(solution["valid"]):
			var v: Vector3 = solution["velocity"]
			shots.append({"name": "compound_stress_%02d" % index, "origin": Vector3(-from.x, from.y, -from.z),
				"v": Vector3(-v.x, v.y, -v.z), "spin": Vector3(-spin.x, spin.y, -spin.z), "z": -from.z, "elite_only": true})
	_test_policies(robot, ball)
	var elite_techniques := 0
	for level in range(1, 7):
		robot.set_difficulty(level)
		robot._rng.seed = 20261104 + level
		var returned_total := 0
		var attempted := 0
		for shot in shots:
			if bool(shot.get("elite_only", false)) and level != 6:
				continue
			if bool(shot.get("master_only", false)) and level < 5:
				continue
			ball.hide_ball()
			robot.reset_for_serve()
			# Point reset recovers visibly; independent fixtures start settled.
			for ready_tick in range(90):
				await get_tree().physics_frame
			state["hits"] = 0
			state["nets"] = 0
			state["own"] = 0
			state["returned"] = 0
			state["illegal"] = false
			state["decisions"] = []
			state["face_error"] = INF
			state["bat_velocity_error"] = INF
			state["apex"] = 0.0
			robot.set_rally_active(true)
			if bool(shot.get("elite_only", false)):
				robot._exchange = attempted
			if level == 6 and str(shot["name"]) == "pico_2059_unbeatable_own_half":
				robot._tactic_step = 2 # Recorded failure requested drive (next tactic step 3).
			var predictions_before := robot.prediction_count
			var started_at := robot._time
			_trace_started = started_at
			_trace_label = str(shot["name"])
			var max_motion_speed := 0.0
			var min_table_clearance := INF
			var forecast_face := Vector3.ZERO
			var bounce_face_change := 0.0
			ball.launch_from(shot.get("origin", Vector3(-1.5, 1.0, float(shot["z"]))), shot["v"], shot["spin"])
			for tick in range(450):
				var before := robot._target_center()
				await get_tree().physics_frame
				if _trace_enabled and level == 6 and _trace_label in ["drive", "backspin", "wide_forehand", "wide_backhand", "sidespin", "high_arc"]:
					_record_motion_frame(robot)
				max_motion_speed = maxf(max_motion_speed, before.distance_to(robot._target_center()) * Engine.physics_ticks_per_second)
				min_table_clearance = minf(min_table_clearance, robot._target_center().y - robot._pose_floor(robot.paddle._target_transform.basis))
				min_table_clearance = minf(min_table_clearance, robot.paddle.get_blade_global_position().y - robot._pose_floor(robot.paddle.global_basis))
				if robot._plan_valid and int(state["hits"]) == 0:
					if int(state["own"]) == 0:
						forecast_face = robot._stroke_front
					elif forecast_face.length_squared() > 0.5:
						bounce_face_change = maxf(bounce_face_change, forecast_face.angle_to(robot._stroke_front))
				if int(state["hits"]) > 0:
					state["apex"] = maxf(float(state["apex"]), ball.global_position.y)
				if int(state["returned"]) > 0 or int(state["own"]) >= 2 or ball.global_position.y < 0.25:
					break
			if _trace_enabled:
				_shot_outcomes.append({"level": level, "label": _trace_label, "hits": state["hits"], "returned": state["returned"]})
			attempted += 1
			returned_total += 1 if int(state["returned"]) > 0 else 0
			var prediction_budget := ceili((robot._time - started_at) * float(AIPlayer.PRESETS[level - 1]["hz"])) + 1
			_check(robot.prediction_count - predictions_before <= prediction_budget, "perception respects configured Hz")
			_check(max_motion_speed <= robot._move_speed() + 0.015, "racket movement respects tier speed cap")
			_check(min_table_clearance >= -0.0001, "entire racket stays above table during preparation/strike/recovery: tier=%d shot=%s clearance=%.6f" % [level, shot["name"], min_table_clearance])
			var label := "%s %s" % [robot.get_difficulty_name(), shot["name"]]
			if str(shot["name"]).begins_with("log_net_"):
				var expect_clip := str(shot.get("net_expect", "clip")) == "clip"
				if expect_clip:
					_check(int(state["nets"]) > 0, label + " physically clips the net before interception")
				else:
					_check(int(state["nets"]) == 0, label + " clears the physical tape under the active profile")
			_check(int(state["own"]) >= 1, label + " fixture bounces on AI side")
			_check(not bool(state["illegal"]) and int(state["hits"]) <= 1, label + " respects bounce and single-contact rules")
			if level >= 3:
				_check(int(state["hits"]) == 1, label + " makes one legal physical return")
				_check(int(state["returned"]) >= 1, label + " lands on player table")
			elif str(shot["name"]) == "drive" or str(shot["name"]).begins_with("log_pico_"):
				_check(int(state["hits"]) == 1 and int(state["returned"]) > 0, label + " actively feeds a playable ball")
				if str(shot["name"]) == "drive":
					_check(float(state["apex"]) > 1.15, label + " feed rises high enough for an attacking opportunity")
			if level == 6 and str(shot["name"]) == "pico_2059_unbeatable_own_half":
				_check(forecast_face.length_squared() > 0.5 and bounce_face_change < deg_to_rad(0.5),
						"predicted legal bounce retains executable drive face instead of flipping it during the swing")
			if level == 6:
				elite_techniques |= 1 << robot.technique
				# All elite shots must contact the solved rubber face, including
				# compound side spin that previously caught the moving rim.
				_check(float(state["face_error"]) < deg_to_rad(0.25),
						label + " reaches the solved face before impact")
				_check(float(state["bat_velocity_error"]) < 0.05,
						label + " holds the solved bat velocity at impact")
			if level >= 3 and (int(state["returned"]) == 0 or (level == 6 and float(state["face_error"]) >= deg_to_rad(0.25))):
				print("AI_DIAGNOSTIC ", label, " ball=", ball.global_position, " velocity=", ball.velocity,
						" bat=", robot.paddle.get_blade_global_position(), " face_error=", state["face_error"], " bat_error=", state["bat_velocity_error"], " actual_in=", ball.last_hit_incoming_velocity, " solved_in=", robot._solved_velocity, " decisions=", state["decisions"])
		if level >= 3:
			_check(_front_hits[level] > 0 and _back_hits[level] > 0,
					"tier %d live returns physically use both rubber faces" % level)
		print("AI_TIER_RETURNS level=", level, " returns=", returned_total, " shots=", attempted)
		_check(returned_total >= 3, "tier %d physically returns ordinary practice shots" % level)
		if level == 2:
			_check(returned_total == attempted, "ordinary tier preserves all baseline feeding returns")
	_trace_label = ""
	print("AI_ELITE_TECHNIQUES mask=", elite_techniques)
	_check(String.num_int64(elite_techniques, 2).count("1") >= 6, "elite live returns execute at least six distinct physical techniques")
	await _test_avoid_and_preparation(robot, ball, state)
	await _test_serves(robot)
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
	for index in range(16):
		state["hits"] = 0
		state["own"] = 0
		state["returned"] = 0
		state["illegal"] = false
		state["decisions"] = []
		state["face_error"] = INF
		state["bat_velocity_error"] = INF
		var rally_shot: Dictionary = shots[index % 10]
		ball.global_position = rally_shot.get("origin", Vector3(-1.5, 1.0, float(rally_shot["z"])))
		ball.velocity = rally_shot["v"]
		ball.spin = rally_shot["spin"]
		ball.rally_hits += 1
		ball.ai_bounces_since_hit = 0
		ball.player_bounces_since_hit = 0
		for tick in range(400):
			await get_tree().physics_frame
			if int(state["returned"]) > 0 or int(state["own"]) >= 2:
				break
		if int(state["hits"]) != 1 or int(state["returned"]) == 0 or bool(state["illegal"]):
			print("ONGOING_DIAGNOSTIC index=", index, " hits=", state["hits"], " return=", state["returned"], " ball=", ball.global_position, " v=", ball.velocity, " face=", state["face_error"], " bat_error=", state["bat_velocity_error"], " actual_in=", ball.last_hit_incoming_velocity, " solved=", robot._solved_velocity, " decisions=", state["decisions"])
		_check(int(state["hits"]) == 1 and int(state["returned"]) > 0 and not bool(state["illegal"]),
				"ongoing rally strike %d re-arms after previous return" % index)
	if _trace_enabled:
		var output := FileAccess.open("res://tests/results/ai-motion-live-traces.json", FileAccess.WRITE)
		output.store_string(JSON.stringify({"physics_hz": Engine.physics_ticks_per_second,
				"frames": _motion_frames, "hits": _motion_hits, "outcomes": _shot_outcomes, "front_hits": _front_hits, "back_hits": _back_hits}))
	robot.queue_free()
	ball.queue_free()
	room.queue_free()
	await get_tree().process_frame
	print("AI TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _vec(value: Vector3) -> Array[float]:
	return [value.x, value.y, value.z]


func _record_motion_frame(robot: AIPlayer) -> void:
	var pose := robot.paddle.global_transform
	_motion_frames.append({"label": _trace_label, "time": robot._time - _trace_started,
			"position": _vec(robot.paddle.get_blade_global_position()), "grip": _vec(pose.origin),
			"shaft": _vec(pose.basis.y), "normal": _vec(pose.basis.z), "target": _vec(robot._target_center()),
			"velocity": _vec(robot.paddle.get_contact_velocity(robot.paddle.get_blade_global_position())),
			"angular": _vec(robot.paddle._commanded_angular_velocity), "phase": AIPlayer.Phase.keys()[robot.phase],
			"hand": "backhand" if robot._backhand else "forehand"})


func _test_policies(robot: AIPlayer, ball: PingPongBall) -> void:
	robot.set_physics_process(false)
	var previous_speed := 0.0
	var previous_hz := 0.0
	var previous_reaction := INF
	var professional_advanced := 0
	var master_advanced := 0
	for level in range(1, 7):
		robot.set_difficulty(level)
		robot._rng.seed = 61453
		var techniques := 0
		var advanced := 0
		var lobs := 0
		var minimum_x := INF
		var maximum_x := -INF
		var minimum_arc := INF
		var maximum_arc := -INF
		for index in range(48):
			# Every exchange is the first receive of a new point.
			robot.set_rally_active(false)
			robot.set_rally_active(true)
			ball.rally_hits = index
			robot._begin_incoming()
			minimum_x = minf(minimum_x, robot.shot_target.x)
			maximum_x = maxf(maximum_x, robot.shot_target.x)
			minimum_arc = minf(minimum_arc, robot._style_clearance)
			maximum_arc = maxf(maximum_arc, robot._style_clearance)
			techniques |= 1 << robot.requested_technique
			if robot.requested_technique in [AIPlayer.Technique.SIDESPIN, AIPlayer.Technique.BANANA,
					AIPlayer.Technique.COUNTER, AIPlayer.Technique.DROP, AIPlayer.Technique.LOB]:
				advanced += 1
			if robot.requested_technique == AIPlayer.Technique.LOB:
				lobs += 1
		if level == 4:
			professional_advanced = advanced
			_check(String.num_int64(techniques, 2).count("1") >= 6, "professional varies physical opening tactics across points")
		elif level == 5:
			master_advanced = advanced
		if level >= 4:
			_check(techniques & (1 << AIPlayer.Technique.FEED) == 0 and lobs <= 3,
					"professional and above avoid routine feeds and frequent high lobs")
		_check(maximum_x - minimum_x > 0.08 and maximum_arc - minimum_arc > 0.02,
				"tier %d continuously varies depth and arc within its tactical family" % level)
		var velocity_bias := robot._velocity_bias
		var spin_bias := robot._spin_bias
		var sample_target := robot.shot_target
		robot.requested_technique = AIPlayer.Technique.FEED if level <= 2 else AIPlayer.Technique.TOPSPIN
		var contact := Vector3(1.25, 1.1, 0.0)
		var incoming := Vector3(5.0, -1.0, 0.0)
		_check(robot._solve_stroke(contact, incoming, Vector3.ZERO), "stable trait fixture has a physical solution")
		var solved_front := robot._stroke_front
		var solved_velocity := robot._stroke_velocity
		_check(robot._solve_stroke(contact, incoming, Vector3.ZERO)
				and robot._stroke_front.distance_to(solved_front) < 0.000001
				and robot._stroke_velocity.distance_to(solved_velocity) < 0.000001
				and robot._velocity_bias == velocity_bias and robot._spin_bias == spin_bias
				and robot.shot_target == sample_target, "replanning holds perception, execution and style samples for the whole stroke")
		var preset: Dictionary = AIPlayer.PRESETS[level - 1]
		_check(not preset.has("miss"), "tier %d has no deliberate-miss mechanism" % level)
		if level <= 2:
			_check(techniques == 1 << AIPlayer.Technique.FEED, "low tiers always request a lifted feed")
		elif level >= 5:
			_check(String.num_int64(techniques, 2).count("1") >= 6, "elite policy varies six technique families across short rallies")
		_check(float(preset["speed"]) > previous_speed and float(preset["hz"]) > previous_hz
				and float(preset["reaction"]) < previous_reaction, "tier %d has faster movement, perception and reaction" % level)
		previous_speed = float(preset["speed"])
		previous_hz = float(preset["hz"])
		previous_reaction = float(preset["reaction"])
		var before_net := robot.requested_technique
		robot._on_net_touched(Vector3.ZERO, 1.0)
		_check(robot.requested_technique == before_net, "net deflection preserves tactical intent")
	_check(professional_advanced > 0 and professional_advanced < master_advanced,
			"professional uses advanced techniques less frequently than master")
	robot.set_difficulty(6)
	var physical_techniques := 0
	var previous_spin := Vector3.ZERO
	for skill in range(10):
		robot.requested_technique = skill as AIPlayer.Technique
		robot.shot_target = Vector3(-0.90, GameConstants.TABLE_TOP, -0.40)
		_check(robot._solve_stroke(Vector3(0.45, 0.9, 0.0) if skill == AIPlayer.Technique.PUSH else Vector3(1.25, 1.1, 0.1), Vector3(5.0, -1.0, 0.0), Vector3.ZERO),
				"physical stroke search accepts technique %d" % skill)
		print("TECHNIQUE_SEARCH requested=", skill, " actual=", robot.technique, " spin=", robot._native.ai_outgoing_spin())
		physical_techniques |= 1 << robot.technique
		var spin: Vector3 = robot._native.ai_outgoing_spin()
		if skill == AIPlayer.Technique.TOPSPIN:
			_check(spin.distance_to(previous_spin) > 20.0, "push and topspin produce distinct outgoing spin")
		previous_spin = spin
	_check(physical_techniques & (1 << AIPlayer.Technique.TOPSPIN) != 0
			and physical_techniques & (1 << AIPlayer.Technique.PUSH) != 0
			and physical_techniques & (1 << AIPlayer.Technique.SIDESPIN) != 0,
			"advanced search actually selects topspin, push and sidespin rather than only naming them")
	robot.reset_for_serve()
	robot.set_physics_process(true)


func _test_avoid_and_preparation(robot: AIPlayer, ball: PingPongBall, state: Dictionary) -> void:
	var out_shots := [
		{"name": "wide_left", "p": Vector3(-1.5, 1.15, -0.84), "v": Vector3(4.0, 2.4, -0.1), "side": -1.0},
		{"name": "wide_right", "p": Vector3(-1.5, 1.15, 0.84), "v": Vector3(4.0, 2.4, 0.1), "side": 1.0},
		{"name": "long", "p": Vector3(-1.5, 1.1, 0.12), "v": Vector3(8.0, 4.0, 0.0), "side": 0.0},
		{"name": "body_long", "p": Vector3(-1.5, 1.00, 0.05), "v": Vector3(9.4, 1.85, -0.02), "side": 0.0},
		# 2026-11-05 PICO: AI volleyed this wide unbounced ball at 1183 s.
		{"name": "pico_1183", "p": Vector3(-1.173, 1.425, -0.338), "v": Vector3(3.875, 2.504, -0.959),
			"spin": Vector3(24.788, -28.903, 125.649), "side": -1.0},
	]
	for level in range(1, 7):
		robot.set_difficulty(level)
		for shot in out_shots:
			ball.hide_ball()
			robot.reset_for_serve()
			# Point reset recovers visibly; independent fixtures start settled.
			for ready_tick in range(90):
				await get_tree().physics_frame
			var start_z := robot._target_center().z
			var peak_toward := 0.0
			state["hits"] = 0
			state["own"] = 0
			robot.set_rally_active(true)
			ball.launch_from(shot["p"], shot["v"], shot.get("spin", Vector3.ZERO))
			var left := false
			var stopped := false
			var solid := true
			var side_dir := float(shot.get("side", 0.0))
			for _tick in range(300):
				await get_tree().physics_frame
				left = left or robot._leave_incoming
				stopped = stopped or robot._leave_stopped
				solid = solid and robot.paddle.collision_enabled
				if absf(side_dir) > 0.5:
					peak_toward = maxf(peak_toward, (robot._target_center().z - start_z) * side_dir)
				if ball.global_position.y < 0.30:
					break
			_check(left and int(state["hits"]) == 0 and int(state["own"]) == 0,
					"tier %d physically leaves unbounced out ball %s" % [level, shot["name"]])
			_check(solid, "out-ball dodge preserves solid visible paddle")
			if absf(side_dir) > 0.5:
				_check(peak_toward > 0.08 and stopped,
						"tier %d approaches wide out ball %s then checks before contact" % [level, shot["name"]])
	# Out-ball stop timing must vary across consecutive points rather than freezing at a fixed instant.
	robot.set_difficulty(4)
	robot._rng.seed = 9001
	var stop_offsets: Array[float] = []
	for _point_index in range(6):
		ball.hide_ball()
		robot.reset_for_serve()
		for _ready_tick in range(30):
			await get_tree().physics_frame
		robot.set_rally_active(true)
		ball.launch_from(Vector3(-1.5, 1.15, -0.86), Vector3(4.0, 2.4, -0.1), Vector3.ZERO)
		var captured := -1.0
		for _tick in range(150):
			await get_tree().physics_frame
			if robot._leave_incoming and captured < 0.0:
				captured = robot._leave_stop_at - robot._time
				break
		if captured > 0.0:
			stop_offsets.append(captured)
	var min_stop := 99.0
	var max_stop := 0.0
	for s_val in stop_offsets:
		min_stop = minf(min_stop, s_val)
		max_stop = maxf(max_stop, s_val)
	_check(stop_offsets.size() == 6 and max_stop - min_stop > 0.08,
			"out-ball receive check randomizes its stop moment: count=%d span=%.3f" % [stop_offsets.size(), max_stop - min_stop])
	# Recorded 2026-11-05 PICO novice fast drives (8.22 m/s and 9.95 m/s) + extreme unreachable lunge.
	robot.set_difficulty(1)
	for fast_case in [
		{"name": "pico_novice_8_2ms", "p": Vector3(-1.148, 1.077, 0.056), "v": Vector3(7.972, 0.779, -1.825),
			"spin": Vector3(-10.1, 21.6, -42.5)},
		{"name": "pico_novice_10_0ms", "p": Vector3(-1.425, 1.097, 0.140), "v": Vector3(9.723, 1.157, -1.787),
			"spin": Vector3(-9.7, 17.6, -77.1)},
	]:
		ball.hide_ball()
		robot.reset_for_serve()
		for _ready_tick in range(90):
			await get_tree().physics_frame
		state["hits"] = 0
		state["own"] = 0
		robot.set_rally_active(true)
		ball.launch_from(fast_case["p"], fast_case["v"], fast_case["spin"])
		for _tick in range(280):
			await get_tree().physics_frame
			if int(state["hits"]) > 0 or int(state["own"]) >= 2 or ball.global_position.y < 0.25:
				break
		_check(int(state["own"]) == 1 and int(state["hits"]) == 1,
				"novice tier intercepts recorded fast player drive %s" % fast_case["name"])
	ball.hide_ball()
	robot.reset_for_serve()
	for _ready_tick in range(90):
		await get_tree().physics_frame
	var start_lunge_z := robot._target_center().z
	var max_lunge := 0.0
	robot.set_rally_active(true)
	ball.launch_from(Vector3(-1.20, 0.99, 0.10), Vector3(14.8, 0.45, -3.1), Vector3(0.0, 0.0, -90.0))
	for _tick in range(180):
		await get_tree().physics_frame
		max_lunge = maxf(max_lunge, start_lunge_z - robot._target_center().z)
		if ball.global_position.y < 0.25:
			break
	_check(max_lunge > 0.20, "novice tier still lunges toward an unreachable wide smash instead of freezing")
	ball.hide_ball()
	robot.reset_for_serve()
	robot.set_difficulty(6)
	robot.set_physics_process(false)
	ball.set_physics_process(false)
	ball.active = true
	ball.held = false
	ball.global_position = Vector3(0.3, 1.1, 0.0)
	ball.velocity = Vector3(3.0, 0.0, 0.0)
	ball.ai_bounces_since_hit = 1
	robot.set_rally_active(true)
	robot._begin_incoming()
	robot._leave_incoming = true
	robot._physics_process(1.0 / 180.0)
	_check(not robot._leave_incoming, "observed legal bounce cancels prior out-ball forecast")
	robot._next_prediction = robot._time + 2.0
	robot._plan_valid = true
	robot._contact_at = robot._time + 0.60
	robot._contact_center = Vector3(1.4, 1.05, 0.0)
	robot._stroke_velocity = Vector3(0.0, -9.0, 0.0)
	robot._stroke_basis = robot._ready_basis(0.0)
	var highest := 0.0
	for _tick in range(30):
		robot._physics_process(1.0 / 180.0)
		highest = maxf(highest, robot._target_center().y)
	_check(highest <= 1.26, "fast downward preparation stays near low contact instead of parking overhead")
	robot._contact_at = robot._time - 0.10
	robot._physics_process(1.0 / 180.0)
	_check(not robot._plan_valid and robot.phase == AIPlayer.Phase.READY,
			"expired stroke stops extrapolating and returns to ready")
	ball.hide_ball()
	robot.reset_for_serve()
	ball.set_physics_process(true)
	robot.set_physics_process(true)


func _test_serves(robot: AIPlayer) -> void:
	var depths: Array[float] = []
	for level in range(1, 7):
		robot.set_difficulty(level)
		robot._rng.seed = 20261105 + level
		var families := [0, 0, 0, 0, 0, 0]
		var velocities := {}
		var origins := {}
		var min_z := INF
		var max_z := -INF
		var retained := 0
		var spinning := 0
		var previous_kind := -1
		for variation in range(12):
			robot.prepare_serve()
			_check(robot._serve_kind != previous_kind, "shuffled serve bag avoids immediate repeats across bag boundaries")
			previous_kind = robot._serve_kind
			families[robot._serve_kind] += 1
			var origin := robot.get_serve_anchor()
			origins[origin.snapped(Vector3.ONE * 0.001)] = true
			min_z = minf(min_z, origin.z)
			max_z = maxf(max_z, origin.z)
			var requested := robot._serve_spin
			for _step in range(150):
				if robot._native.ai_serve_step():
					break
			_check(robot._native.ai_serve_valid(), "incremental serve completes within toss budget")
			robot._serve_velocity = robot._native.ai_serve_velocity()
			robot._serve_spin = robot._native.ai_serve_spin()
			velocities[robot._serve_velocity.snapped(Vector3.ONE * 0.001)] = true
			if requested.length() > 0.1:
				spinning += 1
				retained += 1 if requested.distance_to(robot._serve_spin) < 0.01 else 0
			var prediction := Trajectory._evaluate_serve(origin, robot._serve_velocity, robot._serve_spin)
			_check(bool(prediction["valid"]), "tier %d serve variation %d has two legal bounces" % [level, variation])
			print("AI_SERVE_VARIATION level=", level, " family=", robot._serve_kind, " origin=", origin,
					" velocity=", robot._serve_velocity, " requested_spin=", requested, " actual_spin=", robot._serve_spin)
			if bool(prediction["valid"]) and level == 6:
				depths.append(float(prediction["bounces"][1]["position"].x))
			robot.reset_for_serve()
		_check(families == [2, 2, 2, 2, 2, 2], "tier %d shuffled bags represent six serve families equally" % level)
		_check(origins.size() == 12 and velocities.size() == 12 and max_z - min_z > 0.30,
				"tier %d varies serve origins and launch velocities continuously" % level)
		_check(retained == spinning, "tier %d preserves selected spin families without fallback bias: %d/%d" % [level, retained, spinning])
		await get_tree().physics_frame
	var min_depth := 0.0
	var max_depth := -2.0
	for depth in depths:
		min_depth = minf(min_depth, depth)
		max_depth = maxf(max_depth, depth)
	_check(max_depth - min_depth > 0.25, "elite serves vary short and deep landings")
	robot.set_difficulty(6)
	robot.set_rally_active(true)
