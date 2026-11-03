extends Node

# Physics / feel suite driven by the real Godot RigidBody3D + Jolt solver.
# No custom ball integration and no custom collision sweeps: every measurement
# below comes from the engine's actual contacts, restitution and friction.

var _checks := 0
var _failures := 0
var _room: Node3D


func _ready() -> void:
	await get_tree().process_frame
	print("=== PING PONG VR PHYSICS TEST SUITE (GODOT PHYSICS) ===")
	_room = Node3D.new()
	add_child(_room)
	RoomBuilder.build(_room)
	await get_tree().physics_frame

	await _test_drop(0.30, 0.23, 0.26)
	await _test_drop(1.00, 0.55, 0.85)
	_test_air_curves()
	await _test_rubber_profiles()
	_test_rubber_contact_model()
	await _test_paddle(false)
	await _test_paddle(true)
	await _test_spin_curve()
	await _test_shell_contact()
	_test_table_contact_boundaries()
	await _test_table_edges()
	await _test_table_edge_rules()
	await _test_floor_rest()
	await _test_serve_hold_and_release()
	print("PHYSICS TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _check_range(label: String, value: float, minimum: float, maximum: float,
		unit: String = "") -> void:
	_checks += 1
	var suffix := (" " + unit) if unit != "" else ""
	if value >= minimum and value <= maximum:
		print("PASS: %s = %.3f%s (target %.3f..%.3f%s)" % [
			label, value, suffix, minimum, maximum, suffix
		])
	else:
		_failures += 1
		printerr("FAIL: %s = %.3f%s (target %.3f..%.3f%s)" % [
			label, value, suffix, minimum, maximum, suffix
		])


func _check(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		print("PASS: %s%s" % [label, ("  [" + detail + "]") if detail != "" else ""])
	else:
		_failures += 1
		printerr("FAIL: %s%s" % [label, ("  [" + detail + "]") if detail != "" else ""])


func _make_ball(position: Vector3, velocity: Vector3, spin: Vector3 = Vector3.ZERO) -> PingPongBall:
	var ball := PingPongBall.new()
	add_child(ball)
	await get_tree().process_frame
	ball.set_paddles(get_tree().get_nodes_in_group("paddle"))
	ball.launch_from(position, velocity, spin)
	return ball


func _test_drop(height: float, minimum: float, maximum: float) -> void:
	var ball := await _make_ball(
		Vector3(-0.72, GameConstants.TABLE_TOP + GameConstants.BALL_RADIUS + height, 0.22),
		Vector3.ZERO
	)
	var state := {"bounced": false, "impact": 0.0, "peak": 0.0}
	ball.table_bounced.connect(func(_pos, speed, _side):
		if not bool(state["bounced"]):
			state["bounced"] = true
			state["impact"] = speed
	)
	for _i in range(240):
		await get_tree().physics_frame
		if bool(state["bounced"]):
			state["peak"] = maxf(float(state["peak"]),
				ball.global_position.y - GameConstants.TABLE_TOP - GameConstants.BALL_RADIUS)
			if ball.velocity.y < 0.0:
				break
	_check_range("drop %.2f m rebound" % height, float(state["peak"]), minimum, maximum, "m")
	_check_range("drop %.2f m impact speed" % height, float(state["impact"]), 1.0, 5.5, "m/s")
	print("      bounce ratio: %.1f%%" % (100.0 * float(state["peak"]) / maxf(height, 0.001)))
	ball.queue_free()
	await get_tree().process_frame


func _test_air_curves() -> void:
	var drag_low := GameConstants.drag_coefficient(4.0)
	var drag_mid := GameConstants.drag_coefficient(15.0)
	var drag_high := GameConstants.drag_coefficient(35.0)
	_check("drag curve is positive across the shot range", drag_low > 0.10 and drag_high > 0.10)
	_check("drag falls above the reference speed", drag_high <= drag_mid + 0.001 and drag_high < drag_low)
	var magnus_linear := GameConstants.magnus_coefficient(6.0, Vector3(0.0, 0.0, 60.0))
	var magnus_saturated := GameConstants.magnus_coefficient(6.0, Vector3(0.0, 0.0, 600.0))
	_check("Magnus saturates at a high spin ratio", magnus_saturated < magnus_linear)
	_check_range("Magnus reference at 6 m/s", magnus_linear, 0.0035, 0.0055)
	_check_range("Sony zero-spin drag at 15 m/s", drag_mid, 0.1335, 0.1345)
	_check("measured drag trough reduces drag at high spin",
			GameConstants.drag_coefficient(15.0, Vector3(0.0, 0.0, 900.0)) < drag_mid)
	_check_range("TT3D/PMC table restitution at 10 m/s", GameConstants.table_coefficients(10.0).x, 0.9455, 0.9465)
	var acceleration_a := GameConstants.air_acceleration(Vector3(0.0, 0.0, -10.0), Vector3.ZERO)
	var acceleration_b := GameConstants.air_acceleration(Vector3(0.0, 0.0, -10.001), Vector3.ZERO)
	_check("air acceleration is continuous across curve knots",
			acceleration_a.distance_to(acceleration_b) < 0.01)


func _test_rubber_profiles() -> void:
	var soft := GameConstants.rubber_preset("soft")
	var balanced := GameConstants.rubber_preset("balanced")
	var hard := GameConstants.rubber_preset("hard")
	_check("soft rubber has lower restitution than hard",
			float(soft["restitution_at_speed"]) < float(hard["restitution_at_speed"]))
	_check("hard rubber has higher friction", float(hard["friction"]) > float(soft["friction"]))
	_check("balanced lateral restitution sits in the reference range",
			float(balanced["lateral_restitution"]) > 0.60 \
			and float(balanced["lateral_restitution"]) < 0.75)
	var invalid := GameConstants.normalize_rubber_profile({
		"name": "custom", "restitution_at_rest": 2.0, "restitution_at_speed": 0.1,
		"friction": -1.0, "lateral_restitution": 2.0, "throw_coefficient": 5.0,
	})
	_check("custom rubber is clamped to the product limits",
			float(invalid["restitution_at_rest"]) <= 0.9501 and float(invalid["friction"]) >= 0.3999 \
			and float(invalid["lateral_restitution"]) <= 0.9001 \
			and float(invalid["throw_coefficient"]) <= 1.3501)
	_check("high-speed restitution never exceeds rest restitution",
			float(invalid["restitution_at_speed"]) <= float(invalid["restitution_at_rest"]))
	_check_range("balanced linear rubber COR at 10 m/s",
			GameConstants.rubber_restitution(10.0, balanced), 0.664, 0.666)
	_check("measured rubber declares normal-spin damping",
			is_equal_approx(float(balanced.get("spin_damping", 0.0)), 0.805))

	var paddle := Paddle.new()
	paddle.setup(GameConstants.SIDE_PLAYER, "human")
	add_child(paddle)
	await get_tree().process_frame
	_check("paddle defaults to balanced rubber", paddle.rubber_preset_name == "BALANCED")
	var first: String = paddle.cycle_rubber_preset()
	var second: String = paddle.cycle_rubber_preset()
	_check("racket squeeze cycles the three products", first == "HARD" and second == "SOFT")
	paddle.set_rubber_profiles(GameConstants.rubber_preset("soft"), GameConstants.rubber_preset("hard"))
	_check("front and back rubber can differ",
			str(paddle.front_rubber["name"]) == "SOFT" and str(paddle.back_rubber["name"]) == "HARD")
	_check("profile lookup follows the contact normal",
			str(paddle.rubber_profile_for_normal(paddle.global_basis.z)["name"]) == "SOFT" \
			and str(paddle.rubber_profile_for_normal(-paddle.global_basis.z)["name"]) == "HARD")
	paddle.queue_free()
	await get_tree().process_frame


func _test_rubber_contact_model() -> void:
	var profile := GameConstants.rubber_preset("balanced")
	var normal := Vector3.LEFT
	var static_result := GameConstants.rubber_contact(
			normal, Vector3(6.0, 0.0, 0.0), Vector3.ZERO, Vector3.ZERO, profile)
	_check("static rubber contact reverses normal velocity",
			bool(static_result["valid"]) and float(static_result["velocity"].x) < -2.0)
	var before := GameConstants.ball_kinetic_energy_relative(
			Vector3(6.0, 0.0, 0.0), Vector3.ZERO, Vector3.ZERO)
	var after := GameConstants.ball_kinetic_energy_relative(
			static_result["velocity"], static_result["spin"], Vector3.ZERO)
	_check("static rubber contact is dissipative", after <= before * 1.002)
	var moving := GameConstants.rubber_contact(
			normal, Vector3(6.0, 0.0, 0.0), Vector3.ZERO, Vector3(-4.0, 0.0, 0.0), profile)
	_check("moving bat does work on the ball",
			bool(moving["valid"]) and float(moving["velocity"].x) < float(static_result["velocity"].x) - 1.0)
	var low_lateral: Dictionary = profile.duplicate(true)
	low_lateral["lateral_restitution"] = 0.30
	var high_lateral: Dictionary = profile.duplicate(true)
	high_lateral["lateral_restitution"] = 0.80
	var incoming := Vector3(6.0, 2.0, 0.0)
	var low := GameConstants.rubber_contact(normal, incoming, Vector3.ZERO, Vector3.ZERO, low_lateral)
	var high := GameConstants.rubber_contact(normal, incoming, Vector3.ZERO, Vector3.ZERO, high_lateral)
	_check("lateral restitution increases transferred spin",
			Vector3(high["spin"]).length() > Vector3(low["spin"]).length() + 1.0)


func _make_paddle(blade_center: Vector3, face_direction: Vector3) -> Paddle:
	var paddle := Paddle.new()
	paddle.setup(GameConstants.SIDE_PLAYER, "human")
	add_child(paddle)
	await get_tree().process_frame
	var front := face_direction.normalized()
	var right := Vector3.UP.cross(front).normalized()
	var up := front.cross(right).normalized()
	paddle.set_target_transform(Transform3D(Basis(right, up, front),
			blade_center - up * GameConstants.PADDLE_BLADE_OFFSET), true)
	paddle.reset_motion()
	await get_tree().physics_frame
	return paddle


func _test_paddle(moving: bool) -> void:
	var paddle := await _make_paddle(Vector3(-1.30, 1.20, 0.20), Vector3.RIGHT)
	var target := paddle._target_transform
	var ball := await _make_ball(Vector3(-1.68, 1.20, 0.20), Vector3(4.0, 0.0, 0.0))
	for _i in range(80):
		if moving and ball.velocity.x > 0.0:
			target.origin.x -= 4.0 * get_physics_process_delta_time()
			paddle.set_target_transform(target)
		await get_tree().physics_frame
		if ball.velocity.x < 0.0:
			await get_tree().physics_frame
			await get_tree().physics_frame
			break
	var outgoing := ball.velocity.length()
	var label := "moving paddle outgoing speed" if moving else "stationary paddle rebound"
	var minimum := 6.0 if moving else 2.8
	var maximum := 18.0 if moving else 4.6
	_check_range(label, outgoing, minimum, maximum, "m/s")
	_check("paddle reverses the ball", ball.velocity.x < -1.0,
			"vx=%.2f" % ball.velocity.x)
	ball.queue_free()
	paddle.queue_free()
	await get_tree().process_frame


func _first_bounce(spin_z: float, spin_y: float = 0.0) -> Dictionary:
	var ball := await _make_ball(Vector3(-1.00, 1.08, 0.18), Vector3(5.0, 1.2, 0.0),
			Vector3(0.0, spin_y, spin_z))
	var result := {"x": 99.0, "z": 99.0, "valid": false}
	ball.table_bounced.connect(func(pos, _speed, _side):
		if not bool(result["valid"]):
			result["valid"] = true
			result["x"] = pos.x
			result["z"] = pos.z
	)
	for _i in range(300):
		await get_tree().physics_frame
		if bool(result["valid"]):
			break
	ball.queue_free()
	await get_tree().process_frame
	return result


func _test_spin_curve() -> void:
	var flat := await _first_bounce(0.0)
	var topspin := await _first_bounce(-220.0)
	var sidespin := await _first_bounce(0.0, 220.0)
	_check("flat drive bounces on table", bool(flat["valid"]))
	_check("topspin drive bounces on table", bool(topspin["valid"]))
	_check("topspin lands earlier than flat", float(topspin["x"]) < float(flat["x"]) - 0.15,
			"topspin x=%.2f flat x=%.2f" % [topspin["x"], flat["x"]])
	_check("sidespin curves sideways", absf(float(sidespin["z"]) - 0.18) > 0.06,
			"z=%.2f m" % sidespin["z"])
	print("      flat x=%.2f topspin x=%.2f sidespin z=%.2f" % [
		flat["x"], topspin["x"], sidespin["z"]
	])


func _test_shell_contact() -> void:
	# A shallow bounce has little flight time before contact. Check the
	# measured impulse against an independent shell calculation, not just a
	# sign test that a solid sphere would also pass.
	for spin_z in [-160.0, 0.0, 160.0]:
		var initial := Vector3(4.0, -2.0, 0.0)
		var initial_spin := Vector3(0.0, 0.0, spin_z)
		var expected := GameConstants.table_bounce(initial, initial_spin)
		var ball := await _make_ball(Vector3(-0.7, 0.785, 0.3), initial, initial_spin)
		var result := {"hit": false, "v": Vector3.ZERO, "w": Vector3.ZERO}
		ball.table_bounced.connect(func(_p, _s, _side):
			if not bool(result["hit"]):
				result["hit"] = true
				result["v"] = ball.velocity
				result["w"] = ball.spin
		)
		for _i in range(30):
			await get_tree().physics_frame
			if bool(result["hit"]):
				break
		_check("shell contact %.0f rad/s occurs" % spin_z, bool(result["hit"]))
		if bool(result["hit"]):
			var measured: Vector3 = result["v"]
			var measured_spin: Vector3 = result["w"]
			_check_range("shell horizontal impulse %.0f" % spin_z,
					measured.x - float(expected["velocity"].x), -0.14, 0.14, "m/s error")
			_check_range("shell spin impulse %.0f" % spin_z,
					measured_spin.z - float(expected["spin"].z), -12.0, 12.0, "rad/s error")
			var before_energy := 0.5 * GameConstants.BALL_MASS * initial.length_squared() \
					+ 0.5 * GameConstants.BALL_INERTIA * initial_spin.length_squared()
			var after_energy := 0.5 * GameConstants.BALL_MASS * measured.length_squared() \
					+ 0.5 * GameConstants.BALL_INERTIA * measured_spin.length_squared()
			_check("passive table does not create energy %.0f" % spin_z,
					after_energy <= before_energy * 1.02)
		ball.queue_free()
		await get_tree().process_frame


func _test_table_contact_boundaries() -> void:
	var upper_rim := Vector3(-0.7, GameConstants.TABLE_TOP - 0.0004,
			GameConstants.TABLE_HALF_WIDTH)
	var shallow_normal := Vector3(0.0, 0.02, 1.0).normalized()
	_check("shallow upward rim is a playing-surface touch",
			PingPongBall._is_table_top_contact(upper_rim, shallow_normal))
	_check("vertical side inside the top tolerance is invalid",
			not PingPongBall._is_table_top_contact(upper_rim, Vector3.BACK))
	_check("missing contact normal cannot establish a legal touch",
			not PingPongBall._is_table_top_contact(upper_rim, Vector3.ZERO))
	_check("downward normal cannot establish a legal touch",
			not PingPongBall._is_table_top_contact(upper_rim, Vector3.DOWN))
	_check("positive normal below the thin top band is invalid",
			not PingPongBall._is_table_top_contact(upper_rim - Vector3.UP * 0.001,
					shallow_normal))
	_check("positive normal outside the actual table is invalid",
			not PingPongBall._is_table_top_contact(upper_rim + Vector3.BACK * 0.002,
					shallow_normal))


func _test_table_edges() -> void:
	# At 180 Hz the shallow rim contact has normal.y ~= 0.24 and the
	# event's ball centre has already moved beyond width + radius. Both
	# the old 0.55 normal cutoff and a centre-only bounds check reject it.
	for direction in [-1.0, 1.0]:
		await _table_contact_case("width upper rim %+.0f" % direction,
				Vector3(-0.7, 0.85, direction * (GameConstants.TABLE_HALF_WIDTH + 0.018)),
				Vector3(0.0, -2.0, 0.0), true)
		await _table_contact_case("length upper rim %+.0f" % direction,
				Vector3(direction * (GameConstants.TABLE_HALF_LENGTH + 0.018), 0.85, 0.3),
				Vector3(0.0, -2.0, 0.0), true)
		# A side only 2 mm below the top must remain invalid, including an
		# upward-moving approach. Height or enlarged table bounds alone fail.
		for vertical_speed in [0.0, 0.1]:
			await _table_contact_case("width vertical side %+.0f vy=%.1f" % [direction, vertical_speed],
					Vector3(-0.7, GameConstants.TABLE_TOP - 0.002,
						direction * (GameConstants.TABLE_HALF_WIDTH + 0.06)),
					Vector3(0.0, vertical_speed, -direction * 3.0), false)
			await _table_contact_case("length vertical side %+.0f vy=%.1f" % [direction, vertical_speed],
					Vector3(direction * (GameConstants.TABLE_HALF_LENGTH + 0.06),
						GameConstants.TABLE_TOP - 0.002, 0.3),
					Vector3(-direction * 3.0, vertical_speed, 0.0), false)
		await _table_contact_case("vertical side inside 1 mm band %+.0f" % direction,
				Vector3(-0.7, GameConstants.TABLE_TOP - 0.0005,
					direction * (GameConstants.TABLE_HALF_WIDTH + 0.025)),
				Vector3(0.0, 0.0, -direction * 3.0), false)
		for z_direction in [-1.0, 1.0]:
			await _table_contact_case("upper corner %+.0f/%+.0f" % [direction, z_direction],
					Vector3(direction * (GameConstants.TABLE_HALF_LENGTH + 0.012), 0.85,
						z_direction * (GameConstants.TABLE_HALF_WIDTH + 0.012)),
					Vector3(0.0, -2.0, 0.0), true)
	await _table_contact_case("table underside",
			Vector3(-0.7, GameConstants.TABLE_TOP - GameConstants.TABLE_THICKNESS - 0.06, 0.3),
			Vector3(0.0, 3.0, 0.0), false)
	await _table_contact_case("clear miss beyond upper rim",
			Vector3(-0.7, 0.85, GameConstants.TABLE_HALF_WIDTH + 0.035),
			Vector3(0.0, -2.0, 0.0), false, false)


func _table_contact_case(label: String, position: Vector3, initial_velocity: Vector3,
		legal: bool, expect_contact: bool = true) -> void:
	var ball := await _make_ball(position, initial_velocity)
	var state := {"bounces": 0, "edges": 0, "side": 0, "normal": Vector3.ZERO}
	ball.table_bounced.connect(func(_p, _s, side):
		state["bounces"] = int(state["bounces"]) + 1
		state["side"] = side
		state["normal"] = ball.last_table_normal
	)
	ball.table_edge_touched.connect(func(_p, _s, normal):
		state["edges"] = int(state["edges"]) + 1
		state["normal"] = normal
	)
	for _i in range(24):
		await get_tree().physics_frame
	var expected_bounces := 1 if expect_contact and legal else 0
	var expected_edges := 1 if expect_contact and not legal else 0
	_check(label + " classifies exactly once",
			int(state["bounces"]) == expected_bounces and int(state["edges"]) == expected_edges,
			"bounces=%d edges=%d normal=%s" % [state["bounces"], state["edges"], state["normal"]])
	_check(label + " updates only legal bounce counters",
			ball.bounces_since_hit == expected_bounces
			and ball.player_bounces_since_hit + ball.ai_bounces_since_hit == expected_bounces
			and (not legal or int(state["side"]) == GameConstants.side_from_x(position.x)))
	ball.queue_free()
	await get_tree().process_frame


func _drop_rim_for_match(controller: MatchController, x: float) -> PingPongBall:
	var ball := await _make_ball(Vector3(x, 0.85, GameConstants.TABLE_HALF_WIDTH + 0.018),
			Vector3(0.0, -2.0, 0.0))
	controller.ball = ball
	ball.table_bounced.connect(controller.on_table_bounce)
	ball.table_edge_touched.connect(controller.on_table_edge_touched)
	ball.floor_bounced.connect(controller.on_floor_bounce)
	for _i in range(24):
		await get_tree().physics_frame
	return ball


func _test_table_edge_rules() -> void:
	var hud := GameHUD.new()
	add_child(hud)
	var controller := MatchController.new()
	add_child(controller)
	controller.set_process(false)
	controller.hud = hud
	controller.phase = MatchController.Phase.RALLY
	controller.last_hitter_side = GameConstants.SIDE_PLAYER
	var ball := await _drop_rim_for_match(controller, 0.7)
	_check("receiver upper rim keeps the rally alive",
			controller.phase == MatchController.Phase.RALLY
			and controller.bounces_since_hit == 1
			and controller.last_bounce_side == GameConstants.SIDE_AI
			and controller.player_score == 0 and controller.ai_score == 0)
	for _i in range(120):
		await get_tree().physics_frame
		if controller.phase == MatchController.Phase.POINT:
			break
	_check("unreturned upper rim awards the hitter on real floor contact",
			controller.phase == MatchController.Phase.POINT
			and controller.player_score == 1 and controller.ai_score == 0)
	ball.queue_free()
	await get_tree().process_frame

	for net_touch in [false, true]:
		controller.phase = MatchController.Phase.RALLY
		controller.player_score = 0
		controller.ai_score = 0
		controller.last_hitter_side = GameConstants.SIDE_PLAYER
		controller.server = 0
		controller.serve_shot = true
		controller.serve_first_own_bounce = false
		controller.serve_net_touch = false
		controller.bounces_since_hit = 0
		controller.last_bounce_side = 0
		var own_ball := await _drop_rim_for_match(controller, -0.7)
		_check("serve own-side upper rim is the first legal bounce net=%s" % net_touch,
				controller.phase == MatchController.Phase.RALLY
				and controller.serve_first_own_bounce and controller.bounces_since_hit == 1
				and controller.last_bounce_side == GameConstants.SIDE_PLAYER)
		own_ball.queue_free()
		await get_tree().process_frame
		if net_touch:
			controller.on_net_touch(Vector3(0.0, GameConstants.NET_TOP, 0.0), 2.0)
		var receiver_ball := await _drop_rim_for_match(controller, 0.7)
		if net_touch:
			_check("net serve with receiver upper rim is a scoreless LET",
					controller.phase == MatchController.Phase.POINT
					and controller.player_score == 0 and controller.ai_score == 0
					and hud.get_status_text() == "LET")
		else:
			_check("serve upper rims on both sides enter normal rally",
					controller.phase == MatchController.Phase.RALLY
					and not controller.serve_shot and not controller.serve_first_own_bounce
					and controller.bounces_since_hit == 1
					and controller.last_bounce_side == GameConstants.SIDE_AI
					and controller.player_score == 0 and controller.ai_score == 0)
		receiver_ball.queue_free()
		await get_tree().process_frame
	controller.queue_free()
	hud.queue_free()
	await get_tree().process_frame


func _test_floor_rest() -> void:
	var ball := await _make_ball(Vector3(0.0, GameConstants.BALL_RADIUS + 0.005, 0.0),
			Vector3(0.0, -0.12, 0.0))
	var floors := {"count": 0}
	ball.floor_bounced.connect(func(_p, _s): floors["count"] = int(floors["count"]) + 1)
	for _i in range(120):
		await get_tree().physics_frame
	_check("slow floor contact does not loop forever", int(floors["count"]) <= 1,
			"events=%d" % int(floors["count"]))
	ball.queue_free()
	await get_tree().process_frame


func _test_serve_hold_and_release() -> void:
	var ball := PingPongBall.new()
	add_child(ball)
	await get_tree().process_frame
	ball.place_on_table(Vector3(-1.24, GameConstants.TABLE_TOP + GameConstants.BALL_RADIUS, 0.30))
	ball.set_grabbable(true)
	_check("serve ball rests on table", ball.on_table and ball.held and ball.grabbable)
	ball.grab_into_hand(Vector3(-1.24, 1.15, 0.30))
	_check("serve ball can be grabbed", ball.grabbed and not ball.active)
	ball.update_grabbed_position(Vector3(-1.20, 1.35, 0.30))
	ball.release_from_hand(Vector3(-1.20, 1.35, 0.30), Vector3(0.0, 2.8, 0.0), Vector3.ZERO)
	_check("release applies upward hand velocity", ball.active and ball.velocity.y > 2.0,
			"vy=%.2f" % ball.velocity.y)
	for _i in range(90):
		await get_tree().physics_frame
	_check("gravity brings the ball back down", ball.velocity.y < 2.5,
			"vy=%.2f" % ball.velocity.y)
	ball.queue_free()
	await get_tree().process_frame
