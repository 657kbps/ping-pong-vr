extends Node

# Dedicated hit laboratory.  Unlike a smoke test, this suite measures the
# actual Jolt contact result for realistic ball speeds, off-centre hits, edge
# misses, moving paddles and tilted racket faces.  It exists because a passing
# smoke test can never tell you whether a 20 m/s ball tunnels through a paddle
# or whether an edge hit sends the ball into the net.
#
# Run:
#   godot --headless --xr-mode off --path . --fixed-fps 60 \
#         --scene res://tests/hit_lab.tscn -- --no-debug-log

const BLADE_Y := 1.20
const BLADE_Z := 0.20

var _checks := 0
var _failures := 0
var _room: Node3D


func _ready() -> void:
	await get_tree().process_frame
	print("=== HIT LAB (GODOT JOLT CONTACT MATRIX) ===")
	_room = Node3D.new()
	add_child(_room)
	RoomBuilder.build(_room)
	await get_tree().physics_frame

	await _test_static_speeds()
	await _test_off_centre()
	await _test_lower_face()
	await _test_edge_miss()
	await _test_moving_paddle()
	await _test_face_angle()
	await _test_fast_sweep()
	await _test_rotating_grip()
	await _test_tracked_velocity()
	await _test_brush_spin()
	await _test_lateral_restitution()
	await _test_rubber_sides()
	await _test_power_progression()
	await _test_tracking_correction_energy()
	await _test_tracked_power()
	await _test_chop_and_sidespin()
	await _test_serve_toss()
	await _test_tracking_pose_lag()
	await _test_separating_contact()
	await _test_paddle_contact_episodes()
	await _test_post_swing_recontacts()
	await _test_alternating_paddle_contacts()
	await _test_retreating_contact()
	await _test_pose_correction_near_ball()
	await _test_two_sided_serve_tracking()
	await _test_near_ball_tangential_tracking()

	print("HIT LAB RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _test_near_ball_tangential_tracking() -> void:
	for side in [-1.0, 1.0]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.2 + side * 0.06, BLADE_Y, BLADE_Z), Vector3.ZERO)
		ball.gravity_scale = 0.0
		var shifted := paddle._target_transform
		shifted.origin.z += 0.04
		for index in range(4):
			paddle.set_tracked_target(shifted, Vector3.ZERO, Vector3.ZERO)
			await get_tree().physics_frame
		_check("near %s face: tangential pose correction stays attached" % ("black" if side < 0 else "red"),
				paddle.global_position.distance_to(shifted.origin) < 0.002)
		_check("nearby ball does not receive correction energy", ball.rally_hits == 0 and ball.velocity.length() < 0.001)
		await _cleanup(ball, paddle)


func _test_two_sided_serve_tracking() -> void:
	for side in [-1.0, 1.0]:
		for wrist_speed in [0.0, 8.0]:
			var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
			var ball := await _make_ball(Vector3(-1.2 + side * 0.07, BLADE_Y + 0.015, BLADE_Z), Vector3(0.0, -0.45, 0.0))
			var target := paddle._target_transform
			var hit := {"count": 0}
			ball.paddle_hit.connect(func(_p, _c, _s, _n): hit["count"] += 1)
			for index in range(30):
				var dt := get_physics_process_delta_time()
				target.origin.x += side * 1.5 * dt
				target.basis = Basis(Vector3.UP, wrist_speed * dt) * target.basis
				paddle.set_tracked_target(target, Vector3.RIGHT * side * 1.5, Vector3.UP * wrist_speed)
				await get_tree().physics_frame
				if int(hit["count"]) > 0:
					break
			var label := "%s serve wrist %.0f" % ["black" if side < 0 else "red", wrist_speed]
			_check(label + " hits tossed ball", int(hit["count"]) == 1)
			_check(label + " uses correct rubber face", paddle.last_rubber_side == ("back" if side < 0 else "front") and ball.last_hit_used_rubber)
			_check(label + " transfers measured stroke velocity", ball.velocity.x * side > 1.0)
			await _cleanup(ball, paddle)


func _test_pose_correction_near_ball() -> void:
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var ball := await _make_ball(Vector3(-1.17, BLADE_Y, BLADE_Z), Vector3.ZERO)
	ball.gravity_scale = 0.0
	var shifted := paddle._target_transform
	shifted.origin.x += 0.06
	for index in range(3):
		paddle.set_tracked_target(shifted, Vector3.ZERO, Vector3.ZERO)
		await get_tree().physics_frame
	_check("60 mm pose correction cannot teleport through nearby ball",
			paddle.get_blade_global_position().x < ball.global_position.x - 0.025)
	_check("yielding pose correction creates no artificial hit", ball.rally_hits == 0)
	ball.velocity = Vector3.LEFT * 3.0
	var result := await _run_hit(ball, paddle, 0.0, 30)
	_check("yielded blade still receives incoming ball through CCD", bool(result["hit"]) and ball.velocity.x > 1.0,
			"hit=%s v=%s blade=%s ball=%s" % [result["hit"], ball.velocity, paddle.get_blade_global_position(), ball.global_position])
	await _cleanup(ball, paddle)


func _test_separating_contact() -> void:
	# Recorded 98.089 s: relative normal velocity +0.176 m/s, essentially
	# unchanged ball velocity, yet body_entered awarded a double-hit fault.
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var ball := await _make_ball(Vector3(-0.9, BLADE_Y, BLADE_Z), Vector3.RIGHT * 4.404)
	ball.last_contact_paddle = paddle
	ball.last_contact_normal = Vector3.RIGHT
	ball.last_contact_position = paddle.get_blade_global_position() + Vector3.RIGHT * 0.006
	ball._last_velocity = Vector3.RIGHT * 4.404
	ball._last_spin = Vector3.ZERO
	ball._last_contact_impulse = Vector3.ZERO
	paddle._commanded_linear_velocity = Vector3.RIGHT * 4.228
	ball.last_rubber_tangential_speed = 12.0
	var hits := {"count": 0}
	ball.paddle_hit.connect(func(_p, _c, _s, _n): hits["count"] += 1)
	ball._on_body_entered(paddle)
	_check("departing overlap emits no hit or double-hit fault", int(hits["count"]) == 0 and ball.rally_hits == 0)
	_check("departing overlap does not consume next contact", ball._paddle_hit_ms.is_empty() and ball._paddle_contact_episodes.is_empty())
	_check("departing overlap clears stale rubber diagnostics", not ball.last_hit_used_rubber and ball.last_rubber_tangential_speed == 0.0)
	_check("departing overlap preserves ball velocity", ball.velocity.distance_to(Vector3.RIGHT * 4.404) < 0.001)
	# A genuine approaching contact must still be emitted, even if the
	# engine body velocity has already recoiled away from its command.
	ball._last_velocity = Vector3.LEFT * 3.0
	paddle._commanded_linear_velocity = Vector3.RIGHT * 1.0
	paddle.linear_velocity = Vector3.LEFT * 2.0
	ball._on_body_entered(paddle)
	var expected := GameConstants.rubber_contact(Vector3.RIGHT, Vector3.LEFT * 3.0,
			Vector3.ZERO, Vector3.RIGHT, paddle.front_rubber)
	_check("approaching impact uses commanded bat speed before recoil",
			ball.velocity.distance_to(expected["velocity"]) < 0.001 and ball.last_hit_used_rubber)
	_check("approaching impact emits exactly once", int(hits["count"]) == 1 and ball.rally_hits == 1)
	ball._on_body_entered(paddle)
	_check("same contact is still debounced", int(hits["count"]) == 1)
	await _cleanup(ball, paddle)


func _test_paddle_contact_episodes() -> void:
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var center := paddle.get_blade_global_position()
	var surface := center + Vector3.RIGHT * (GameConstants.PADDLE_HALF_THICKNESS + GameConstants.BALL_RADIUS)
	var ball := await _make_ball(surface, Vector3.ZERO)
	# Hold geometry fixed and feed the same delayed solver manifold repeatedly.
	# Real Jolt response/alternation is exercised separately below.
	paddle.freeze = true
	paddle.set_physics_process(false)
	ball.freeze = true
	ball.set_physics_process(false)
	ball.gravity_scale = 0.0
	ball.last_contact_paddle = paddle
	ball.last_contact_normal = Vector3.RIGHT
	ball.last_contact_position = center + Vector3.RIGHT * GameConstants.PADDLE_HALF_THICKNESS
	ball._last_contact_impulse = Vector3.ZERO
	ball._solver_paddle_contacts[paddle.get_instance_id()] = true
	var hits := {"count": 0}
	ball.paddle_hit.connect(func(_p, _c, _s, _n): hits["count"] += 1)
	ball.velocity = Vector3.RIGHT
	ball._on_body_entered(paddle)
	_check("speculative manifold does not consume an episode", hits["count"] == 0 and ball._paddle_contact_episodes.is_empty())
	# No second body_entered is necessary: a later real impact in the same
	# manifold must still use the existing persistent-contact retry path.
	ball.velocity = Vector3.LEFT * 3.0
	ball._last_contact_impulse = Vector3.RIGHT * ball.mass
	ball._physics_process(get_physics_process_delta_time())
	_check("persistent speculative contact retries its first real impact", hits["count"] == 1 and ball.last_hit_used_rubber)
	var first_incoming := ball.last_hit_incoming_velocity
	for _frame in range(36):
		await get_tree().physics_frame
		ball.velocity = Vector3.RIGHT * 2.0
		ball._last_contact_impulse = Vector3.RIGHT * ball.mass * 5.0
		ball._physics_process(get_physics_process_delta_time())
		ball._on_body_entered(paddle)
	var episode_age := int(Engine.get_physics_frames() * 1000.0 / Engine.physics_ticks_per_second) - int(ball._paddle_hit_ms[paddle.get_instance_id()])
	_check("continuous contact beyond 150ms emits exactly once", episode_age > PingPongBall.PADDLE_RECONTACT_GUARD_MS and hits["count"] == 1 and ball.rally_hits == 1)
	_check("continuous manifold does not reapply analytic rubber impulse", ball.velocity.is_equal_approx(Vector3.RIGHT * 2.0))
	_check("continuous manifold preserves accepted hit diagnostics", ball.last_hit_incoming_velocity.is_equal_approx(first_incoming))
	# Missing solver contact alone is insufficient, including a 1mm gap
	# smaller than the release shell. No body_exited timer is involved.
	ball._solver_paddle_contacts.clear()
	ball.global_position = surface + Vector3.RIGHT * 0.001
	ball._refresh_paddle_contact_episodes()
	ball.velocity = Vector3.LEFT * 3.0
	ball._on_body_entered(paddle)
	_check("one-step contact chatter inside separation shell stays latched", hits["count"] == 1 and ball._paddle_contact_episodes.has(paddle.get_instance_id()))
	ball.global_position = surface + Vector3.RIGHT * 0.010
	ball._solver_paddle_contacts[paddle.get_instance_id()] = true
	ball._refresh_paddle_contact_episodes()
	_check("solver contact cannot be reset by geometry alone", ball._paddle_contact_episodes.has(paddle.get_instance_id()))
	ball._solver_paddle_contacts.clear()
	ball._refresh_paddle_contact_episodes()
	_check("clear geometric separation rearms accepted episode", ball._paddle_contact_episodes.is_empty())
	ball.global_position = surface
	ball.velocity = Vector3.LEFT * 3.0
	ball._last_contact_impulse = Vector3.ZERO
	ball._on_body_entered(paddle)
	_check("real independent contact after separation is counted again", hits["count"] == 2 and ball.rally_hits == 2 and ball.last_hit_used_rubber)
	ball.global_position = surface + Vector3.RIGHT * 0.010
	ball._refresh_paddle_contact_episodes()
	ball.global_position = surface
	ball.velocity = Vector3.LEFT * 3.0
	ball._on_body_entered(paddle)
	_check("brief separated chatter retains per-paddle recontact guard", hits["count"] == 2)
	ball.hold_at(surface)
	_check("new ball resets episode and impulse snapshots", ball._paddle_contact_episodes.is_empty() and ball._paddle_hit_ms.is_empty() and ball._last_accepted_paddle_id == 0 and ball.last_contact_paddle == null and ball._last_contact_impulse == Vector3.ZERO)
	await _cleanup(ball, paddle)


func _stage_face_impact(ball: PingPongBall, paddle: Paddle, normal: Vector3, speed: float) -> void:
	# Set incident solver inputs without changing cooldowns or episode state.
	ball.global_position = paddle.get_blade_global_position() + normal * (
			GameConstants.PADDLE_HALF_THICKNESS + GameConstants.BALL_RADIUS)
	ball.last_contact_paddle = paddle
	ball.last_contact_normal = normal
	ball.last_contact_position = paddle.get_blade_global_position() + normal * GameConstants.PADDLE_HALF_THICKNESS
	ball._last_contact_impulse = Vector3.ZERO
	ball.velocity = -normal * speed
	ball.spin = Vector3.ZERO


func _test_post_swing_recontacts() -> void:
	var left := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var right := await _make_paddle(Vector3(-0.6, BLADE_Y, BLADE_Z), Vector3.LEFT)
	for paddle in [left, right]:
		paddle.freeze = true
		paddle.set_physics_process(false)
	# Recorded same-stroke secondary contacts. Physics ticks naturally round
	# each sample up to the next available step (e.g. 93ms -> about 94ms).
	for sample in [{"ms": 93, "speed": 0.076}, {"ms": 96, "speed": 2.001}, {"ms": 110, "speed": 0.063}]:
		var ball := await _make_ball(Vector3(-0.95, BLADE_Y, BLADE_Z), Vector3.ZERO)
		ball.freeze = true
		ball.set_physics_process(false)
		ball.gravity_scale = 0.0
		var hits: Array[int] = []
		ball.paddle_hit.connect(func(p, _c, _s, _n): hits.append(p.get_instance_id()))
		_stage_face_impact(ball, left, Vector3.RIGHT, 3.0)
		ball._on_body_entered(left)
		var first_ms := int(ball._paddle_hit_ms.get(left.get_instance_id(), -1000))
		_check("%dms recontact fixture starts with accepted hit" % sample["ms"], hits.size() == 1 and ball.last_hit_used_rubber)
		# Real geometry moves 10mm clear of the blade; the production shape
		# query must release the episode. Do not erase the episode in the test.
		ball.global_position += Vector3.RIGHT * 0.010
		ball._refresh_paddle_contact_episodes()
		_check("%dms sample has reliable geometric separation" % sample["ms"], not ball._paddle_contact_episodes.has(left.get_instance_id()))
		var elapsed_ms := 0
		while elapsed_ms < int(sample["ms"]):
			await get_tree().physics_frame
			elapsed_ms = int(Engine.get_physics_frames() * 1000.0 / Engine.physics_ticks_per_second) - first_ms
		_check("%dms sample advances simulation within 150ms window" % sample["ms"], elapsed_ms >= int(sample["ms"]) and elapsed_ms < 150, "actual=%dms" % elapsed_ms)
		_stage_face_impact(ball, left, Vector3.RIGHT, float(sample["speed"]))
		ball._on_body_entered(left)
		_check("%dms separated same-stroke recontact emits no duplicate" % sample["ms"], hits.size() == 1 and ball.rally_hits == 1 and int(ball._paddle_hit_ms[left.get_instance_id()]) == first_ms)
		# A speculative touch from the other paddle must not reset protection.
		_stage_face_impact(ball, right, Vector3.LEFT, -1.0)
		ball._on_body_entered(right)
		_stage_face_impact(ball, left, Vector3.RIGHT, 3.0)
		ball._on_body_entered(left)
		_check("%dms speculative other paddle cannot unlock same-swing guard" % sample["ms"], hits.size() == 1)
		# A real other-paddle hit DOES permit fast legal A-B-A, even though
		# the first A hit is less than 150ms old. Geometry still releases B.
		_stage_face_impact(ball, right, Vector3.LEFT, 3.0)
		ball._on_body_entered(right)
		_check("%dms guard is independent for the other paddle" % sample["ms"], hits.size() == 2 and hits[1] == right.get_instance_id() and ball.last_hit_used_rubber and ball.velocity.x < -0.5)
		ball.global_position = Vector3(-0.95, BLADE_Y, BLADE_Z)
		ball._refresh_paddle_contact_episodes()
		_stage_face_impact(ball, left, Vector3.RIGHT, 3.0)
		ball._on_body_entered(left)
		_check("%dms window allows legal fast A-B-A after separation" % sample["ms"], hits.size() == 3 and hits[2] == left.get_instance_id() and ball.last_hit_used_rubber and ball.velocity.x > 0.5)
		var latest_left_ms := int(ball._paddle_hit_ms[left.get_instance_id()])
		ball.global_position += Vector3.RIGHT * 0.010
		ball._refresh_paddle_contact_episodes()
		elapsed_ms = 0
		while elapsed_ms <= PingPongBall.PADDLE_RECONTACT_GUARD_MS:
			await get_tree().physics_frame
			elapsed_ms = int(Engine.get_physics_frames() * 1000.0 / Engine.physics_ticks_per_second) - latest_left_ms
		_stage_face_impact(ball, left, Vector3.RIGHT, 3.0)
		ball._on_body_entered(left)
		_check("%dms sample accepts truly separated next same-paddle hit after 150ms" % sample["ms"], hits.size() == 4 and hits[3] == left.get_instance_id() and ball.rally_hits == 4 and ball.last_hit_used_rubber and ball.velocity.x > 0.5, "actual=%dms" % elapsed_ms)
		ball.queue_free()
		await get_tree().process_frame
	right.queue_free()
	await _cleanup(null, left)


func _test_alternating_paddle_contacts() -> void:
	var left := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var right := await _make_paddle(Vector3(-0.6, BLADE_Y, BLADE_Z), Vector3.LEFT)
	# Fixed physical blades provide a repeatable real Jolt A-B-A sequence.
	for paddle in [left, right]:
		paddle.freeze = true
		paddle.set_physics_process(false)
	var ball := await _make_ball(Vector3(-0.95, BLADE_Y, BLADE_Z), Vector3.LEFT * 4.0)
	ball.gravity_scale = 0.0
	var hits: Array[int] = []
	ball.paddle_hit.connect(func(p, _c, _s, _n): hits.append(p.get_instance_id()))
	for _frame in range(240):
		await get_tree().physics_frame
		if hits.size() >= 3:
			break
	_check("real separated Jolt impacts allow A-B-A paddle alternation", hits.size() >= 3 and hits[0] == left.get_instance_id() and hits[1] == right.get_instance_id() and hits[2] == left.get_instance_id(), "sequence=%s" % str(hits))
	_check("reaccepted physical impact retains rubber rebound", hits.size() >= 3 and ball.last_hit_used_rubber and ball.velocity.x > 0.5)
	right.queue_free()
	await _cleanup(ball, left)


func _test_retreating_contact() -> void:
	# A bat retreating faster than the rebound can leave the ball moving
	# toward -X in world space while separating correctly in the bat frame.
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var ball := await _make_ball(Vector3(-1.06, BLADE_Y, BLADE_Z), Vector3.LEFT * 6.0)
	var result := await _run_hit(ball, paddle, 4.0)
	_check("retreating bat contacts incoming ball", bool(result["hit"]))
	_check("retreating bat applies shared rubber law", ball.last_hit_used_rubber)
	if bool(result["hit"]):
		var expected := GameConstants.rubber_contact(result["normal"],
				ball.last_hit_incoming_velocity, ball.last_hit_incoming_spin,
				ball.last_hit_paddle_velocity, paddle.front_rubber)
		_check("retreating contact matches bat-frame rebound", ball.velocity.distance_to(expected["velocity"]) < 0.15)
		_check("retreating contact can leave negative world normal speed",
				ball.velocity.dot(result["normal"]) < 0.0)
		_check("retreating contact still separates from the bat",
				(ball.velocity - ball.last_hit_paddle_velocity).dot(result["normal"]) > 0.1)
	await _cleanup(ball, paddle)


func _test_tracking_pose_lag() -> void:
	# Real log: 55 mm P95, 166 mm max during 2-3 m/s strokes. Native
	# velocity and sparse pose updates must not leave the physical rubber
	# many centimetres behind the rendered blade, or add correction speed.
	var paddle := await _make_paddle(Vector3(-1.2, 1.2, 0.0), Vector3.RIGHT)
	var base := paddle._target_transform
	var elapsed := 0.0
	var sample_time := -1.0
	var maximum_error := 0.0
	for index in range(180):
		var dt := get_physics_process_delta_time()
		elapsed += dt
		if elapsed - sample_time >= 1.0 / 90.0 - 0.00001:
			sample_time = elapsed
		var target := base
		target.origin.z += 0.20 * sin(sample_time * 12.0)
		var velocity := Vector3(0.0, 0.0, 2.4 * cos(sample_time * 12.0))
		paddle.set_tracked_target(target, velocity, Vector3.ZERO)
		await get_tree().physics_frame
		if index > 20:
			var desired := target * Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)
			maximum_error = maxf(maximum_error, desired.distance_to(paddle.get_blade_global_position()))
			_check_velocity_sample(paddle, velocity, index)
	_check_range("90 Hz curved hand motion: physical blade stays within 25 mm", maximum_error * 1000.0, 0.0, 25.0, " mm")
	var shifted := paddle.global_transform
	shifted.origin.z += 0.12
	for index in range(5):
		paddle.set_tracked_target(shifted, Vector3.ZERO, Vector3.ZERO)
		await get_tree().physics_frame
	var shifted_blade := shifted * Vector3(0.0, GameConstants.PADDLE_BLADE_OFFSET, 0.0)
	_check_range("120 mm pose discrepancy settles within five physics steps", shifted_blade.distance_to(
			paddle.get_blade_global_position()) * 1000.0, 0.0, 20.0, " mm")
	_check("large pose correction adds no bat speed", paddle.linear_velocity.length() < 0.001)
	paddle.queue_free()
	await get_tree().process_frame


func _check_velocity_sample(paddle: Paddle, velocity: Vector3, index: int) -> void:
	if index == 80:
		_check("pose reconciliation preserves native contact velocity",
			paddle.linear_velocity.distance_to(velocity) < 0.001)


func _check(label: String, ok: bool, detail: String = "") -> void:
	_checks += 1
	var text := label + (("  [" + detail + "]") if detail != "" else "")
	if ok:
		print("PASS: " + text)
	else:
		_failures += 1
		printerr("FAIL: " + text)


func _check_range(label: String, value: float, low: float, high: float, unit: String = "") -> void:
	_check(label, value >= low and value <= high,
			"%.3f%s (target %.3f..%.3f)" % [value, unit, low, high])


func _make_paddle(centre: Vector3, face: Vector3) -> Paddle:
	var paddle := Paddle.new()
	paddle.setup(GameConstants.SIDE_PLAYER, "human")
	add_child(paddle)
	await get_tree().process_frame
	var front: Vector3 = face.normalized()
	var right: Vector3 = Vector3.UP.cross(front).normalized()
	if right.length() < 0.001:
		right = Vector3.RIGHT
	var up: Vector3 = front.cross(right).normalized()
	paddle.set_target_transform(Transform3D(Basis(right, up, front),
			centre - up * GameConstants.PADDLE_BLADE_OFFSET), true)
	paddle.reset_motion()
	await get_tree().physics_frame
	await get_tree().physics_frame
	return paddle


func _make_ball(position: Vector3, velocity: Vector3, spin: Vector3 = Vector3.ZERO) -> PingPongBall:
	var ball := PingPongBall.new()
	add_child(ball)
	await get_tree().process_frame
	ball.set_paddles(get_tree().get_nodes_in_group("paddle"))
	ball.launch_from(position, velocity, spin)
	return ball


func _run_hit(ball: PingPongBall, paddle: Paddle, moving_speed: float = 0.0,
		frames: int = 90) -> Dictionary:
	var state := {"hit": false, "contact": Vector3.ZERO, "normal": Vector3.ZERO, "frames": 0, "paddle_id": 0}
	var callback := func(_pad, contact, _speed, normal):
		if not bool(state["hit"]):
			state["hit"] = true
			state["contact"] = contact
			state["normal"] = normal
			state["paddle_id"] = _pad.get_instance_id() if _pad != null else 0
	ball.paddle_hit.connect(callback)
	var target := paddle._target_transform
	for i in range(frames):
		if moving_speed != 0.0:
			target.origin.x -= moving_speed * get_physics_process_delta_time()
			paddle.set_target_transform(target)
		await get_tree().physics_frame
		state["frames"] = i
		if bool(state["hit"]):
			break
	ball.paddle_hit.disconnect(callback)
	state["velocity"] = ball.velocity
	state["speed"] = ball.velocity.length()
	return state


func _cleanup(ball: PingPongBall, paddle: Paddle) -> void:
	if is_instance_valid(ball):
		ball.queue_free()
	if is_instance_valid(paddle):
		paddle.queue_free()
	await get_tree().process_frame


func _test_static_speeds() -> void:
	for speed_value in [4.0, 12.0, 22.0, 35.0]:
		var paddle := await _make_paddle(Vector3(-1.20, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.60, BLADE_Y, BLADE_Z),
				Vector3(speed_value, 0.0, 0.0))
		var result: Dictionary = await _run_hit(ball, paddle)
		_check("static %.0f m/s: ball makes contact" % speed_value, bool(result["hit"]),
				"closest frame=%d" % int(result["frames"]))
		if bool(result["hit"]):
			var outgoing: Vector3 = result["velocity"]
			_check("static %.0f m/s: outgoing is toward the striker" % speed_value,
					outgoing.x < -0.5, "vx=%.2f" % outgoing.x)
			var ratio: float = float(result["speed"]) / float(speed_value)
			# tt_rackets measured inverted-rubber COR falls roughly linearly
			# from ~0.81 at 5 m/s to ~0.70 at 10 m/s and keeps falling at
			# match speeds. Keep a broad sanity band per speed rather than the
			# old constant-COR gameplay range.
			var minimum := 0.55
			var maximum := 1.15
			if speed_value >= 30.0:
				minimum = 0.30
				maximum = 0.65
			elif speed_value >= 20.0:
				minimum = 0.35
				maximum = 0.75
			_check_range("static %.0f m/s: rebound ratio" % speed_value, ratio, minimum, maximum)
		await _cleanup(ball, paddle)


func _test_off_centre() -> void:
	for offset in [0.030, 0.060]:
		var paddle := await _make_paddle(Vector3(-1.20, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.60, BLADE_Y + offset, BLADE_Z + offset * 0.5),
				Vector3(6.0, 0.0, 0.0))
		var result: Dictionary = await _run_hit(ball, paddle)
		_check("off-centre %.0f mm: ball makes contact" % (offset * 1000.0), bool(result["hit"]))
		if bool(result["hit"]):
			_check("off-centre %.0f mm: ball still leaves forward" % (offset * 1000.0),
					float(result["velocity"].x) < -0.3, "vx=%.2f" % result["velocity"].x)
		await _cleanup(ball, paddle)


func _test_lower_face() -> void:
	# Regression: the old handle box overlapped the lower blade and stuck
	# through its rubber. A low face hit acquired an upward corner normal.
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var ball := await _make_ball(Vector3(-1.36, BLADE_Y - 0.04, BLADE_Z), Vector3(6.0, 0.0, 0.0))
	var result := await _run_hit(ball, paddle)
	_check("lower rubber makes contact", bool(result["hit"]))
	if bool(result["hit"]):
		var normal: Vector3 = result["normal"]
		_check("lower rubber has a flat face normal", absf(normal.x) > 0.995,
				"normal=%s" % normal)
		_check("lower rubber does not launch off handle corner", float(result["velocity"].y) < 0.5)
	await _cleanup(ball, paddle)


func _test_edge_miss() -> void:
	var paddle := await _make_paddle(Vector3(-1.20, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	# The ball falls a little during its flight, so start it 17 cm above the
	# blade centre: clearly outside the 77 mm blade + 20 mm ball envelope.
	var ball := await _make_ball(Vector3(-1.60, BLADE_Y + 0.17, BLADE_Z),
			Vector3(6.0, 0.0, 0.0))
	var result: Dictionary = await _run_hit(ball, paddle, 0.0, 60)
	_check("outside the blade is a clean miss", not bool(result["hit"]))
	await _cleanup(ball, paddle)


func _test_moving_paddle() -> void:
	var paddle := await _make_paddle(Vector3(-1.20, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var ball := await _make_ball(Vector3(-1.60, BLADE_Y, BLADE_Z), Vector3(5.0, 0.0, 0.0))
	var result: Dictionary = await _run_hit(ball, paddle, 4.0)
	_check("moving paddle makes contact", bool(result["hit"]))
	if bool(result["hit"]):
		_check("moving paddle adds speed", float(result["speed"]) > 5.0,
				"outgoing=%.2f" % result["speed"])
	await _cleanup(ball, paddle)


func _test_face_angle() -> void:
	# The ball approaches from -X, so the incident side of the blade is the
	# back face.  Tilting the blade down at the top (normal towards -Y) makes
	# that incident side point upward and lifts the ball.
	var face := Vector3(1.0, -0.20, 0.0).normalized()
	var paddle := await _make_paddle(Vector3(-1.20, BLADE_Y, BLADE_Z), face)
	var ball := await _make_ball(Vector3(-1.60, BLADE_Y, BLADE_Z), Vector3(6.0, 0.0, 0.0))
	var result: Dictionary = await _run_hit(ball, paddle)
	_check("tilted face makes contact", bool(result["hit"]))
	if bool(result["hit"]):
		var outgoing: Vector3 = result["velocity"]
		_check("tilted face deflects the ball upward", outgoing.y > 0.15,
				"vy=%.2f" % outgoing.y)
		_check("tilted face reverses the ball", outgoing.dot(face.normalized()) < -1.0,
				"dot=%.2f" % outgoing.dot(face.normalized()))
	await _cleanup(ball, paddle)


func _test_fast_sweep() -> void:
	for speed_value in [8.0, 16.0]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.6, BLADE_Y, BLADE_Z), Vector3(12.0, 0.0, 0.0))
		var result := await _run_hit(ball, paddle, speed_value)
		_check("fast %.0f m/s opposing sweep hits" % speed_value, bool(result["hit"]))
		_check("fast sweep reverses ball", float(result["velocity"].x) < -10.0)
		await _cleanup(ball, paddle)


func _test_rotating_grip() -> void:
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var target := paddle._target_transform
	var grip := target.origin
	var worst_error := 0.0
	var elapsed := 0.0
	for _i in range(30):
		elapsed += get_physics_process_delta_time()
		target.basis = Basis(Vector3.FORWARD, elapsed * 8.0) * Basis(
				Vector3(0.0, 0.0, -1.0), Vector3.UP, Vector3.RIGHT)
		target.origin = grip
		paddle.set_target_transform(target)
		await get_tree().physics_frame
		# Compare grip rather than COM: a wrist turn must not translate the
		# hand. Allow two solver ticks for SceneTree signal synchronization.
		worst_error = maxf(worst_error, paddle.global_position.distance_to(grip))
	_check_range("8 rad/s wrist rotation grip drift", worst_error, 0.0, 0.025, " m")
	paddle.queue_free()
	await get_tree().process_frame


func _test_tracked_velocity() -> void:
	# Simulate a 72 Hz XR pose stream feeding 180 Hz physics. Native tracked
	# velocity must remain continuous between pose refreshes, with bounded
	# grip error instead of alternating between zero and a large spike.
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var start := paddle._target_transform
	var elapsed := 0.0
	var minimum_speed := INF
	var maximum_speed := 0.0
	var maximum_error := 0.0
	for i in range(60):
		elapsed += get_physics_process_delta_time()
		var sample_time := floorf(elapsed * 72.0) / 72.0
		var sample := start
		sample.origin.x += 2.0 * sample_time
		paddle.set_tracked_target(sample, Vector3(2.0, 0.0, 0.0), Vector3.ZERO)
		await get_tree().physics_frame
		if i > 15:
			minimum_speed = minf(minimum_speed, paddle.linear_velocity.x)
			maximum_speed = maxf(maximum_speed, paddle.linear_velocity.x)
			maximum_error = maxf(maximum_error,
					absf(paddle.global_position.x - start.origin.x - 2.0 * elapsed))
	_check_range("72 Hz tracking has no stopped physics ticks", minimum_speed, 0.8, 2.5, " m/s")
	_check_range("72 Hz tracking has no speed spikes", maximum_speed, 1.5, 3.3, " m/s")
	_check_range("72 Hz tracking grip error", maximum_error, 0.0, 0.035, " m")
	paddle.queue_free()
	await get_tree().process_frame


func _test_brush_spin() -> void:
	for brush in [-2.0, 2.0]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.38, BLADE_Y, BLADE_Z), Vector3(5.0, 0.0, 0.0))
		var target := paddle._target_transform
		var hit := {"value": false}
		ball.paddle_hit.connect(func(_p, _c, _s, _n): hit["value"] = true)
		for _i in range(35):
			target.origin.y += brush * get_physics_process_delta_time()
			paddle.set_target_transform(target)
			await get_tree().physics_frame
			if bool(hit["value"]):
				break
		_check("brush %.0f m/s contacts rubber" % brush, bool(hit["value"]))
		_check("brush transfers spin with correct sign", ball.spin.z * brush > 20.0,
				"spin_z=%.1f rad/s" % ball.spin.z)
		await _cleanup(ball, paddle)


func _test_power_progression() -> void:
	var previous_speed := 0.0
	for bat_speed in [0.0, 0.5, 1.5, 3.0, 6.0]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.40, BLADE_Y, BLADE_Z), Vector3(4.0, 0.0, 0.0))
		var result := await _run_hit(ball, paddle, bat_speed)
		_check("power %.1f m/s makes contact" % bat_speed, bool(result["hit"]))
		var outgoing := -float(result["velocity"].x)
		_check("harder normal swing increases speed %.1f" % bat_speed,
				outgoing > previous_speed + 0.25, "outgoing=%.2f" % outgoing)
		previous_speed = outgoing
		await _cleanup(ball, paddle)


func _test_tracking_correction_energy() -> void:
	var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
	var target := paddle._target_transform
	target.origin.x += 0.05
	paddle.set_tracked_target(target, Vector3.ZERO, Vector3.ZERO)
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check("50 mm tracking correction does not create impact speed",
			paddle.linear_velocity.length() < 0.01, "solver speed=%.3f" % paddle.linear_velocity.length())
	paddle.queue_free()
	await get_tree().process_frame


func _test_tracked_power() -> void:
	var previous := 0.0
	for speed_value in [0.5, 2.0, 5.0]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.4, BLADE_Y, BLADE_Z), Vector3(4.0, 0.0, 0.0))
		var start := paddle._target_transform
		var hit := {"value": false}
		ball.paddle_hit.connect(func(_p, _c, _s, _n): hit["value"] = true)
		var elapsed := 0.0
		for _i in range(60):
			elapsed += get_physics_process_delta_time()
			var sample := start
			# 90 Hz samples with 180 Hz physics and a native velocity feed.
			sample.origin.x -= speed_value * floorf(elapsed * 90.0) / 90.0
			paddle.set_tracked_target(sample, Vector3(-speed_value, 0.0, 0.0), Vector3.ZERO)
			await get_tree().physics_frame
			if bool(hit["value"]):
				break
		_check("tracked swing %.1f contacts ball" % speed_value, bool(hit["value"]))
		var outgoing := -ball.velocity.x
		_check("tracked swing power is monotonic %.1f" % speed_value,
				outgoing > previous + 0.8, "outgoing=%.2f" % outgoing)
		_check("tracked contact speed matches measured hand speed",
				absf(paddle._commanded_linear_velocity.x + speed_value) < 0.05)
		previous = outgoing
		await _cleanup(ball, paddle)


func _test_chop_and_sidespin() -> void:
	for tangent in [Vector3(0.0, -3.0, 0.0), Vector3(0.0, 0.0, 3.0)]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		var ball := await _make_ball(Vector3(-1.33, BLADE_Y, BLADE_Z), Vector3(5.0, 0.0, 0.0))
		var target := paddle._target_transform
		var hit := {"value": false}
		ball.paddle_hit.connect(func(_p, _c, _s, _n): hit["value"] = true)
		for _i in range(25):
			target.origin += tangent * get_physics_process_delta_time()
			paddle.set_target_transform(target)
			await get_tree().physics_frame
			if bool(hit["value"]):
				break
		_check("chop / side brush touches rubber", bool(hit["value"]))
		var axis := Vector3.FORWARD if tangent.y < 0.0 else Vector3.DOWN
		_check("chop / side brush produces intended spin", ball.spin.dot(axis) > 35.0,
				"spin=%s" % ball.spin)
		_check("brush keeps a forward rebound", ball.velocity.x < -2.0)
		await _cleanup(ball, paddle)


func _test_lateral_restitution() -> void:
	var low_profile := GameConstants.rubber_preset("balanced")
	low_profile["lateral_restitution"] = 0.30
	var high_profile := GameConstants.rubber_preset("balanced")
	high_profile["lateral_restitution"] = 0.85
	var spins: Array[float] = []
	for profile in [low_profile, high_profile]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		paddle.set_rubber_profiles(profile, profile)
		var ball := await _make_ball(Vector3(-1.38, BLADE_Y, BLADE_Z), Vector3(5.0, 0.0, 0.0))
		var target := paddle._target_transform
		var hit := {"value": false}
		ball.paddle_hit.connect(func(_p, _c, _s, _n): hit["value"] = true)
		for _i in range(35):
			target.origin.y += 2.0 * get_physics_process_delta_time()
			paddle.set_target_transform(target)
			await get_tree().physics_frame
			if bool(hit["value"]):
				break
		_check("lateral profile brush makes contact", bool(hit["value"]))
		spins.append(absf(ball.spin.z))
		await _cleanup(ball, paddle)
	_check("higher lateral restitution transfers more brush spin",
			spins[1] > spins[0] * 1.15,
			"low=%.1f high=%.1f rad/s" % [spins[0], spins[1]])


func _test_rubber_sides() -> void:
	var soft := GameConstants.rubber_preset("soft")
	var hard := GameConstants.rubber_preset("hard")
	var speeds: Array[float] = []
	var profiles: Array[String] = []
	for back_profile in [hard, soft]:
		var paddle := await _make_paddle(Vector3(-1.2, BLADE_Y, BLADE_Z), Vector3.RIGHT)
		paddle.set_rubber_profiles(soft, back_profile)
		var ball := await _make_ball(Vector3(-1.6, BLADE_Y, BLADE_Z), Vector3(6.0, 0.0, 0.0))
		var result := await _run_hit(ball, paddle)
		_check("side-profile contact is a back-face hit", paddle.last_rubber_side == "back",
				"side=%s profile=%s" % [paddle.last_rubber_side, paddle.last_rubber_profile_name])
		speeds.append(-float(result["velocity"].x))
		profiles.append(paddle.last_rubber_profile_name)
		if bool(result["hit"]):
			var predicted := GameConstants.rubber_contact(Vector3.LEFT,
					Vector3(6.0, 0.0, 0.0), Vector3.ZERO, Vector3.ZERO, paddle.back_rubber)
			_check("live head-on contact follows the shared rubber model",
					absf(float(result["velocity"].x) - float(predicted["velocity"].x)) < 0.8,
					"actual=%.2f predicted=%.2f" % [float(result["velocity"].x),
							float(predicted["velocity"].x)])
		await _cleanup(ball, paddle)
	_check("hard back rubber rebounds faster than soft",
			speeds[0] > speeds[1] + 0.15, "hard=%.2f soft=%.2f" % [speeds[0], speeds[1]])
	_check("back-face profile selection is reported", profiles[0] == "HARD" and profiles[1] == "SOFT")


func _test_serve_toss() -> void:
	var release_y := GameConstants.TABLE_TOP + GameConstants.BALL_RADIUS + 0.30
	var ball := await _make_ball(Vector3(-1.32, release_y, 0.30), Vector3(0.0, 2.4, 0.0))
	var peak := ball.global_position.y
	var table_hit := {"value": false}
	ball.table_bounced.connect(func(_p, _s, _side): table_hit["value"] = true)
	for _i in range(180):
		await get_tree().physics_frame
		peak = maxf(peak, ball.global_position.y)
		if bool(table_hit["value"]):
			break
	var rise := peak - release_y
	_check_range("serve toss rise above release", rise, 0.22, 0.38, " m")
	_check("serve toss falls back to the table", bool(table_hit["value"]))
	await _cleanup(ball, null)
