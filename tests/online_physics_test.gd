extends "res://tests/online_test.gd"

# Actual human grab/release input and native ball/paddle integration. No HIT,
# bounce or scoring callback is injected in the rally below.

func _run() -> void:
	await _create_clients()
	if _failures == 0:
		await _test_handshake_and_start()
		await _test_timeout_rearms_serve()
		await _test_physical_serve()
	_cleanup()
	await _frames(2)
	print("ONLINE PHYSICS TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures else 0)


func _test_timeout_rearms_serve() -> void:
	var old_rally := _host_match.rally_id
	_host_human.set_serve_ball_available(false)
	# The relay owns the 8 s serve timeout, and it advances on wall time, so the
	# suite waits for the real server instead of ticking an in-process authority.
	_check(await _wait_until_wall(func(): return _host_match.rally_id > old_rally, 12.0),
			"serve timeout creates a new rally while phase remains WAITING_SERVE")
	_check(_host_human._serve_ball_available and _host_ball.simulation_enabled,
			"same-phase new rally restores serve availability and physics")
	_check(_host_ball.paddles.size() == 1 and _host_ball.paddles[0] == _host_human.paddle,
			"server's real local paddle is the only serve collider")
	_check(not _guest_ball.simulation_enabled and _guest_ball.paddles.is_empty(),
			"waiting receiver has no active collision simulation")


func _test_physical_serve() -> void:
	_host_ball.set_physics_process(true)
	_guest_ball.set_physics_process(true)
	_host_match.set_physics_process(true)
	_guest_match.set_physics_process(true)
	_host_match.set_process(true)
	_guest_match.set_process(true)
	_host_match.pingball_mode = 1
	_host_human.paddle.set_physics_process(false)
	_guest_human.paddle.set_target_transform(Transform3D(Basis.IDENTITY, Vector3(-5, 1, 0)), true)
	_guest_human.paddle.set_physics_process(false)
	var palm := Vector3(-1.15, 1.02, 0.2)
	_host_human._process_serve_input(false, palm)
	_host_human._process_serve_input(true, palm)
	_check(_host_ball.grabbed, "fresh free-hand press grabs the online serve ball")
	_host_human._offhand_velocity = Vector3.UP * 2.0
	_host_human._process_serve_input(false, palm)
	_check(_host_ball.active and not _host_ball.grabbed, "free-hand release tosses the online ball")
	var start := _host_ball.global_position
	for _tick in range(12):
		await physics_frame
	_check(_host_ball.global_position.y > start.y + 0.07 and _host_ball.velocity.y < 2.0,
			"normal toss moves upward and gravity evolves for twelve native steps")
	_check(not _host_match._ping_ball.visible, "PingBall stays hidden before a local hit and peer ACK")
	var normal := Vector3(0.75, -0.66, 0).normalized()
	var right := Vector3.UP.cross(normal).normalized()
	var up := normal.cross(right).normalized()
	var basis := Basis(right, up, normal)
	var center := _host_ball.global_position - Vector3.RIGHT * 0.12
	var hit_count := [0]
	_host_ball.paddle_hit.connect(func(_p, _c, _s, _n): hit_count[0] += 1)
	for _tick in range(60):
		center.x += 2.0 / 180.0
		center.y = _host_ball.global_position.y
		var pose := Transform3D(basis, center - up * GameConstants.PADDLE_BLADE_OFFSET)
		_host_human.paddle.global_transform = pose
		_host_human.paddle._tracked_motion = true
		_host_human.paddle._tracked_linear = Vector3.RIGHT * 2.0
		_host_human.paddle._tracked_angular = Vector3.ZERO
		await physics_frame
		if hit_count[0] > 0:
			break
	_check(hit_count[0] == 1 and _host_match.last_hitter_slot == 0,
			"native paddle CCD detects exactly one serve collision and emits network HIT")
	_check(await _wait_until(func(): return _guest_match._local_authority, 60),
			"real serve HIT reaches the receiving client's native simulation")
	_check(await _wait_until(func(): return _host_match._hit_confirmed, 60),
			"only the receiver's HIT_ACK confirms the local segment")
	_host_match._process(0.0)
	_check(_host_match._ping_ball.visible and not _guest_match._ping_ball.visible,
			"PingBall appears only on the acknowledged outgoing segment")
	var checkpoints := [0]
	_host_session.ball_received.connect(func(_data): checkpoints[0] += 1)
	var origin := _host_ball.global_position
	for _tick in range(30):
		await physics_frame
	_check(checkpoints[0] > 0 and _host_ball.simulation_enabled,
			"15 Hz remote checkpoints preserve continuous 180 Hz prediction")
	_check(_host_ball.global_position.distance_to(origin) > 0.10,
			"predicted main ball keeps moving between checkpoints")
	_check(await _wait_until(func(): return _host_match.phase == OnlineMatch.Phase.POINT, 500),
			"native table/floor/out contacts finish a rally without injected scoring callbacks")
	print("PHYSICAL_SERVE scores=", _host_match.scores, " reason=", _host_match.reason)
	_check(await _wait_until(func(): return _host_match.scores == [1, 0] and _guest_match.scores == [1, 0], 60),
			"physical serve bounces on both sides and the unreturned ball scores for the server")
	_host_match._process(0.0)
	_check(not _host_match._ping_ball.visible and _host_ball.get_visual_alpha() > 0.9,
			"point completion switches to the visible live main ball")
