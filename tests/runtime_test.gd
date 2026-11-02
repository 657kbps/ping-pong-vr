extends Node

# Headless smoke test. Run with:
#   Godot --headless --xr-mode off --path . --scene res://tests/runtime_test.tscn -- --no-debug-log

var _checks := 0
var _failures := 0


func _ready() -> void:
	await get_tree().process_frame
	_test_constants()
	_test_trajectory()
	await _test_paddle()
	await _test_hit_response()
	await _test_ball()
	await _test_vr_rig()
	await _test_human_vr_hit()
	await _test_ai_return()
	await _test_main_scene()
	print("SMOKE TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _check(condition: bool, message: String, detail: String = "") -> void:
	_checks += 1
	var text := message + (("  [" + detail + "]") if detail != "" else "")
	if condition:
		print("PASS: ", text)
	else:
		_failures += 1
		printerr("FAIL: ", text)


func _test_constants() -> void:
	_check(is_equal_approx(GameConstants.TABLE_LENGTH, 2.74), "table length is regulation")
	_check(is_equal_approx(GameConstants.TABLE_WIDTH, 1.525), "table width is regulation")
	_check(is_equal_approx(GameConstants.NET_TOP - GameConstants.TABLE_TOP, 0.1525), "net height is regulation")
	_check(is_equal_approx(GameConstants.BALL_RADIUS * 2.0, 0.04), "ball diameter is 40 mm")
	var topspin_accel := GameConstants.air_acceleration(Vector3(0.0, 0.0, -12.0), Vector3(-150.0, 0.0, 0.0))
	_check(topspin_accel.y < GameConstants.GRAVITY.y - 1.0, "topspin bends the ball downward")
	var sidespin_accel := GameConstants.air_acceleration(Vector3(0.0, 0.0, -12.0), Vector3(0.0, 150.0, 0.0))
	_check(sidespin_accel.x < -1.0, "sidespin curves the ball sideways")


func _test_trajectory() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var serve := Trajectory.find_serve(Vector3(1.51, 1.27, 0.1), Vector3(0.0, 0.0, 25.0), rng)
	_check(bool(serve["valid"]), "robot serve solver finds a legal serve")
	var bounces: Array = serve["bounces"]
	if bounces.size() >= 2:
		_check(int(bounces[0]["side"]) == GameConstants.SIDE_AI, "serve first bounces on robot side")
		_check(int(bounces[1]["side"]) == GameConstants.SIDE_PLAYER, "serve second bounces on player side")
	else:
		_check(false, "serve solver returned two bounces")

	var shot := Trajectory.find_shot(Vector3(1.72, 1.10, 0.2), Vector3(-0.8, 0.78, 0.15),
			Vector3(0.0, 0.0, 90.0), 13.0, rng)
	_check(bool(shot["valid"]), "robot shot solver finds a table return")
	var bounce := Trajectory.evaluate_first_bounce(Vector3(1.72, 1.10, 0.2), shot["velocity"], shot["spin"])
	_check(bool(bounce["valid"]), "solved return hits the table")
	if bounce["valid"]:
		_check(int(bounce["side"]) == GameConstants.SIDE_PLAYER, "solved return lands on player side")
		_check(not bool(bounce["net_hit"]), "solved return clears the net")


func _test_paddle() -> void:
	var paddle := Paddle.new()
	paddle.setup(GameConstants.SIDE_AI, "ai")
	add_child(paddle)
	await get_tree().process_frame
	_check(paddle is RigidBody3D, "paddle is a real dynamic Godot physics body")
	_check(paddle.continuous_cd, "paddle uses continuous collision detection")
	_check(paddle.get_node_or_null("BladeCollision") != null,
			"paddle has one flat blade collision shape")
	_check(paddle.get_node_or_null("BladeVolume") == null,
			"paddle has no fake thick blade volume")
	_check(paddle._visual_root != null and paddle._visual_root.top_level,
			"paddle has a render-only visual root that follows the controller exactly")
	_test_paddle_wood(paddle)
	paddle.queue_free()
	await get_tree().process_frame


func _test_paddle_wood(paddle: Paddle) -> void:
	var model := paddle._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	_check(model != null, "runtime paddle uses the imported model")
	if model == null:
		return
	var mesh := model.mesh as ArrayMesh
	var handle_surface := -1
	for index in range(mesh.get_surface_count()):
		var material := mesh.surface_get_material(index)
		if material != null and material.resource_name == "Handle_Wood":
			handle_surface = index
			break
	_check(handle_surface >= 0, "imported paddle retains its wood handle surface")
	if handle_surface < 0:
		return
	var wood := mesh.surface_get_material(handle_surface) as StandardMaterial3D
	_check(wood != null and wood.albedo_texture != null,
			"handle uses baked walnut colour instead of a flat brown material")
	_check(wood != null and wood.normal_enabled and wood.normal_texture != null,
			"handle retains the original subtle baked surface grain")
	var arrays := mesh.surface_get_arrays(handle_surface)
	var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	_check(not uvs.is_empty() and uvs.size() == positions.size(),
			"every handle vertex has wood texture coordinates")
	if not uvs.is_empty():
		var uv_min := uvs[0]
		var uv_max := uvs[0]
		for uv in uvs:
			uv_min = uv_min.min(uv)
			uv_max = uv_max.max(uv)
		_check((uv_max - uv_min).x > 0.5 and (uv_max - uv_min).y > 0.5,
				"handle UVs cover the baked wood atlas")
	if wood != null and wood.albedo_texture != null:
		var image := wood.albedo_texture.get_image()
		_check(image != null and not image.is_empty(), "baked walnut image is available at runtime")
		if image != null and not image.is_empty():
			if image.is_compressed():
				image.decompress()
			var darkest := 1.0
			var lightest := 0.0
			# Follow one broad UV island, staying inside its painted interior.
			for step in range(16):
				var colour := image.get_pixel(int(image.get_width() * 0.1),
						int(image.get_height() * (0.35 + step * 0.03)))
				var luminance := colour.get_luminance()
				darkest = minf(darkest, luminance)
				lightest = maxf(lightest, luminance)
			_check(lightest - darkest > 0.015,
					"baked walnut contains visible grain rather than a uniform colour")
	var other := Paddle.new()
	add_child(other)
	other.freeze = true
	var other_model := other._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	_check(other_model != null and other_model.mesh != mesh,
			"each runtime paddle has a private mesh")
	if other_model != null:
		var other_wood := other_model.mesh.surface_get_material(handle_surface) as StandardMaterial3D
		_check(other_wood != null and other_wood != wood and other_wood.albedo_texture != null,
				"both paddles retain wood grain with independent materials")
	other.queue_free()


func _test_hit_response() -> void:
	var ball := PingPongBall.new()
	var paddle := Paddle.new()
	paddle.setup(GameConstants.SIDE_AI, "ai")
	add_child(ball)
	add_child(paddle)
	await get_tree().process_frame
	var front := Vector3(-1.0, 0.0, 0.0)
	var up := Vector3.UP
	var right := up.cross(front).normalized()
	var corrected_up := front.cross(right).normalized()
	var blade_center := Vector3(1.72, 1.20, 0.20)
	paddle.set_target_transform(Transform3D(Basis(right, corrected_up, front),
			blade_center - corrected_up * GameConstants.PADDLE_BLADE_OFFSET), true)
	paddle.reset_motion()
	ball.launch_from(Vector3(1.44, 1.20, 0.20), Vector3(5.0, 0.0, 0.0), Vector3.ZERO)
	for _i in range(50):
		await get_tree().physics_frame
		if ball.velocity.x < 0.0:
			break
	_check(ball.velocity.x < -2.0, "engine paddle rebound reverses the ball",
			"vx=%.2f" % ball.velocity.x)
	_check(ball.velocity.length() > 2.5, "engine paddle rebound keeps realistic speed",
			"speed=%.2f" % ball.velocity.length())
	ball.queue_free()
	paddle.queue_free()
	await get_tree().process_frame


func _test_ball() -> void:
	var room := Node3D.new()
	add_child(room)
	RoomBuilder.build(room)
	var ball := PingPongBall.new()
	add_child(ball)
	await get_tree().process_frame
	await get_tree().physics_frame

	_check(ball is RigidBody3D, "ball is a real Godot RigidBody3D")
	_check(ball.get_node_or_null("BallCollision") != null, "ball has a sphere collision shape")

	var events := {"bounces": 0, "side": 0, "nets": 0, "edges": 0}
	ball.table_bounced.connect(func(_pos, _speed, side):
		events["bounces"] = int(events["bounces"]) + 1
		events["side"] = side
	)
	ball.net_touched.connect(func(_pos, _speed):
		events["nets"] = int(events["nets"]) + 1
	)
	ball.table_edge_touched.connect(func(_pos, _speed, _normal):
		events["edges"] = int(events["edges"]) + 1
	)

	ball.launch_from(Vector3(0.9, 1.50, 0.2), Vector3(-4.0, 0.0, 0.0), Vector3.ZERO)
	for _i in range(150):
		await get_tree().physics_frame
		if int(events["bounces"]) > 0:
			break
	_check(int(events["bounces"]) >= 1, "ball collides with the table top through the engine")
	_check(int(events["side"]) == GameConstants.SIDE_PLAYER, "table bounce reports the player side")

	events["edges"] = 0
	events["bounces"] = 0
	ball.launch_from(Vector3(-1.60, 0.75, 0.30), Vector3(3.0, 0.0, 0.0), Vector3.ZERO)
	for _i in range(80):
		await get_tree().physics_frame
		if int(events["edges"]) > 0:
			break
	_check(int(events["edges"]) >= 1, "table side is a separate edge contact")
	_check(int(events["bounces"]) == 0, "table side is not a legal table bounce")

	ball.place_on_table(Vector3(-1.24, GameConstants.TABLE_TOP + GameConstants.BALL_RADIUS, 0.30))
	ball.set_grabbable(true)
	_check(ball.on_table and ball.held and ball.grabbable, "serve ball rests on the table and is grabbable")
	ball.grab_into_hand(Vector3(-1.24, 1.15, 0.30))
	_check(ball.grabbed and not ball.active, "ball can be grabbed by the free hand")
	ball.update_grabbed_position(Vector3(-1.20, 1.35, 0.30))
	ball.release_from_hand(Vector3(-1.20, 1.35, 0.30), Vector3(0.0, 2.5, 0.0), Vector3.ZERO)
	_check(ball.active and not ball.grabbed and ball.velocity.y > 2.0, "releasing the ball launches it with the hand velocity")

	ball.queue_free()
	room.queue_free()
	await get_tree().process_frame


func _test_vr_rig() -> void:
	var player := HumanPlayer.new()
	player.configure(null)
	add_child(player)
	await get_tree().process_frame
	await get_tree().physics_frame
	_check(player.paddle != null, "VR rig builds a paddle")
	_check(player.dominant_controller != null, "VR rig attaches the paddle to a controller")
	for controller in [player.left_controller, player.right_controller,
			player.left_aim, player.right_aim]:
		_check(controller.find_children("*", "MeshInstance3D", true, false).is_empty(),
				"VR controllers have no visible hand models")
	_check(player.paddle.get_parent() == player,
			"paddle is a world-space physics body driven by the controller target")
	var mounted_grip := player.paddle.global_transform * Vector3(0.0, 0.040, 0.0)
	_check(mounted_grip.distance_to(player.right_controller.global_position) < 0.001,
			"racket grip centre matches the gripping hand")
	var paddle_face := (player.paddle.global_basis * Vector3(0.0, 0.0, 1.0)).normalized()
	var paddle_handle := player.paddle.global_basis.y.normalized()
	_check(absf(paddle_face.dot(Vector3.UP)) < 0.25,
			"neutral rubber is nearly vertical rather than facing the ceiling")
	_check(paddle_handle.y > 0.35 and paddle_handle.y < 0.55,
			"neutral racket tip is raised above the controller ray")
	# The logged relaxed right-hand grip must also produce an upright blade.
	# World orientation still follows the wrist, including deliberately open
	# faces for serves or closed faces for topspin.
	var natural_basis := Basis.from_euler(Vector3(deg_to_rad(7.9), deg_to_rad(-97.0), deg_to_rad(1.8)))
	player.right_controller.global_transform = Transform3D(natural_basis,
			player.right_controller.global_position)
	player._apply_paddle_offset()
	player.paddle.reset_motion()
	await get_tree().physics_frame
	await get_tree().physics_frame
	var natural_face := (player.paddle.global_basis * Vector3(0.0, 0.0, 1.0)).normalized()
	var natural_handle := (player.paddle.global_basis * Vector3(0.0, 1.0, 0.0)).normalized()
	_check(absf(natural_face.dot(Vector3.UP)) < 0.35,
			"logged relaxed grip keeps the rubber close to vertical",
			"face=(%.2f, %.2f, %.2f)" % [natural_face.x, natural_face.y, natural_face.z])
	_check(natural_handle.y > 0.25 and natural_handle.dot(-natural_basis.z) > 0.80,
			"logged relaxed grip raises the racket tip forward",
			"handle=(%.2f, %.2f, %.2f)" % [natural_handle.x, natural_handle.y, natural_handle.z])
	# Test physical posture bounds independently of the offset constants.
	# Neutral pointing frame: forward=-Z, up=+Y, player centre toward -X
	# for the right hand and +X for the left hand.
	for hand_sign in [1.0, -1.0]:
		var grip_pose := Transform3D(natural_basis, Vector3(1.0, 1.2, 0.3))
		var neutral_aim := Transform3D(Basis.IDENTITY, Vector3(1.2, 1.4, 0.5))
		var neutral := player._paddle_transform_from_poses(grip_pose, neutral_aim, hand_sign)
		var face := neutral.basis.z
		var shaft := neutral.basis.y
		var face_angle := rad_to_deg(acos(clampf(absf(face.y), 0.0, 1.0)))
		var tip_raise := rad_to_deg(asin(shaft.y))
		_check(face_angle > 75.0 and face_angle <= 90.0,
				"neutral rubber stands near vertical with a slight inward lean",
				"plane to floor=%.1f degrees" % face_angle)
		_check(tip_raise > 18.0 and tip_raise < 32.0,
				"neutral shaft tilts upward for a relaxed wrist", "raise=%.1f degrees" % tip_raise)
		_check(absf(shaft.x) < 0.001,
				"inward face rotation does not swing shaft toward player centre")
		var ray_mount := Basis(Vector3.RIGHT, Vector3.FORWARD, Vector3.UP)
		var untilted := Basis(Vector3.RIGHT, deg_to_rad(25.0)) \
				* Basis(Vector3.FORWARD, deg_to_rad(82.0) * hand_sign) * ray_mount
		_check(neutral.basis.y.dot(untilted.y) > 0.99999,
				"face yaw leaves the raised shaft direction unchanged")
		for roll in [0.0, PI * 0.5, -PI * 0.5]:
			var wrist_roll := Basis(Vector3.FORWARD, roll)
			var aim_pose := Transform3D(wrist_roll, neutral_aim.origin)
			var mount := player._paddle_transform_from_poses(grip_pose, aim_pose, hand_sign)
			_check((mount * Vector3(0.0, 0.04, 0.0)).distance_to(grip_pose.origin) < 0.0001,
					"wrist roll preserves handle position at the grip")
			_check(mount.basis.z.dot(wrist_roll * face) > 0.999,
					"wrist roll opens and closes the rubber without world auto-level")
			_check(mount.basis.y.dot(wrist_roll * shaft) > 0.999,
					"raised shaft stays rigidly attached throughout the swing")
	_check(player._get_active_free_controller() == player.left_controller, "serve belongs to the free hand")
	player.toggle_paddle_hand()
	await get_tree().process_frame
	_check(player.paddle_hand == "left", "hand switch moves the paddle to the other controller")
	var left_grip := player.paddle._target_transform * Vector3(0.0, 0.040, 0.0)
	_check(left_grip.distance_to(player.left_controller.global_position) < 0.001,
			"left-handed racket retains the same centred grip mount")
	player.haptic_pulse(0.5)
	player.recenter()
	player.queue_free()
	await get_tree().process_frame


func _test_human_vr_hit() -> void:
	var player := HumanPlayer.new()
	player.configure(null)
	add_child(player)
	await get_tree().process_frame
	var controller := player.right_controller
	controller.transform = Transform3D(Basis(Vector3.FORWARD, PI * 0.5), Vector3(0.0, 1.20, 0.0))
	await get_tree().process_frame
	player._apply_paddle_offset()
	player.paddle.set_target_transform(controller.global_transform * player._paddle_offset_transform(), true)
	player.paddle.reset_motion()
	await get_tree().physics_frame
	await get_tree().physics_frame

	var blade := player.paddle.get_blade_global_position()
	var ball := PingPongBall.new()
	add_child(ball)
	await get_tree().process_frame
	ball.set_paddles([player.paddle])
	var normal := player.paddle.global_basis.z.normalized()
	var hit := {"value": false, "outward_speed": 0.0}
	ball.paddle_hit.connect(func(_pad, _pos, _speed, _normal):
		hit["value"] = true
		hit["outward_speed"] = ball.velocity.dot(normal)
	)
	ball.launch_from(blade + normal * 0.26, -normal * 5.0, Vector3.ZERO)
	for _i in range(60):
		await get_tree().physics_frame
		if bool(hit["value"]):
			break
	_check(bool(hit["value"]), "human paddle mounted on the controller makes engine contact")
	_check(float(hit["outward_speed"]) > 1.0, "shakehand-mounted paddle rebounds the ball away from its rubber",
			"normal speed=%.2f" % float(hit["outward_speed"]))
	ball.queue_free()
	player.queue_free()
	await get_tree().process_frame


func _test_ai_return() -> void:
	var room := Node3D.new()
	add_child(room)
	RoomBuilder.build(room)
	var ball := PingPongBall.new()
	var robot := AIPlayer.new()
	robot.configure(ball, 4)
	add_child(robot)
	add_child(ball)
	ball.set_paddles([robot.paddle])
	await get_tree().process_frame
	await get_tree().physics_frame

	var state := {"hit": false, "hits": 0, "paddle": null, "ai_bounces": 0, "player_bounces": 0}
	ball.paddle_hit.connect(func(paddle, _pos, _speed, _normal):
		state["hits"] = int(state["hits"]) + 1
		state["hit"] = true
		state["paddle"] = paddle
	)
	ball.table_bounced.connect(func(_pos, _speed, side):
		if side == GameConstants.SIDE_AI:
			state["ai_bounces"] = int(state["ai_bounces"]) + 1
		elif bool(state["hit"]):
			state["player_bounces"] = int(state["player_bounces"]) + 1
	)

	robot.set_rally_active(true)
	ball.simulation_enabled = true
	_check(robot.get_node_or_null("Robot") == null, "AI has no visible robot body")
	_check(robot.get_node_or_null("AIFreeHand") == null and robot.get_node_or_null("AIGripHand") == null,
			"AI shows no hands")
	# A realistic rally ball: it clears the net, bounces once on the robot
	# side and is still rising when it reaches the robot's paddle plane.  (The
	# old test mirrored a short solver shot that double-bounced before the
	# paddle could legally return it.)
	robot._rng.seed = 2468
	ball.launch_from(Vector3(-1.5, 1.0, 0.2), Vector3(6.0, 1.5, 0.0), Vector3.ZERO)
	var min_x := INF
	for _i in range(30):
		await get_tree().create_timer(0.1).timeout
		if bool(state["hit"]):
			min_x = minf(min_x, ball.global_position.x)
		if int(state["player_bounces"]) >= 1 and min_x < -0.5:
			break
	_check(int(state["ai_bounces"]) >= 1, "incoming shot bounces on the robot side")
	_check(bool(state["hit"]), "robot paddle intercepts the incoming rally ball")
	if bool(state["hit"]):
		_check(state["paddle"] == robot.paddle, "robot paddle is the hitting paddle")
		_check(min_x < -0.5, "robot return travels back toward the player")
		_check(int(state["player_bounces"]) >= 1, "robot return lands on the player side")
		_check(int(state["hits"]) == 1, "robot emits one hit event for the return",
				"hits=%d" % int(state["hits"]))

	robot.queue_free()
	ball.queue_free()
	room.queue_free()
	await get_tree().process_frame


func _test_main_scene() -> void:
	var packed := load("res://scenes/main.tscn") as PackedScene
	_check(packed != null, "main scene loads")
	if packed == null:
		return
	var game = packed.instantiate()
	add_child(game)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(not game.get_viewport().physics_object_picking,
			"3D mouse picking is disabled (XR stereo compatible)")
	var match_controller = game._match
	var ball = game._ball
	var human = game._human
	_check(match_controller != null, "match controller exists")
	_check(ball != null, "ball exists")
	if match_controller == null or ball == null:
		game.queue_free()
		return

	await get_tree().create_timer(3.0).timeout
	_check(match_controller.phase == MatchController.Phase.MENU,
			"match stays in setup until start is clicked")
	_check(game._menu.visible and not ball.visible and not ball.grabbable,
			"setup shows menu and disables serving")
	_check(not human.paddle.visible and not game._ai.paddle.visible,
			"both paddles are hidden before start")
	human._process_serve_input(true, Vector3(-1.65, 1.20, -0.20))
	_check(not ball.grabbed, "setup rejects serve input")
	game._on_menu_start_requested(1, "right")
	# The menu click must be released before the first serve can be summoned.
	human._process_serve_input(false, Vector3.ZERO)
	await get_tree().create_timer(0.8).timeout
	_check(match_controller.phase == MatchController.Phase.WAITING_SERVE,
			"match reaches the first serve after clicking start")
	_check(ball.visible and ball.held and not ball.grabbed and ball.grabbable,
			"serve ball is visible before any trigger or grip press")
	_check(human._serve_indicator.visible, "idle serve shows the white instruction and rings")
	human.set_physics_process(false)
	var grab_position := Vector3(-1.65, 1.20, -0.20)
	human._process_serve_input(false, grab_position)
	_check(ball.global_position.is_equal_approx(grab_position) and not ball.active,
			"unpressed serve ball follows the free hand without entering simulation")
	_check(human._serve_indicator.global_position.is_equal_approx(ball.global_position),
			"serve rings stay centred on the waiting ball")
	human._process_serve_input(true, grab_position)
	await get_tree().process_frame
	_check(ball.grabbed, "free-hand trigger takes hold of the visible ball")
	_check(not human._serve_indicator.visible, "holding the serve key hides instruction and rings")
	_check(match_controller.phase == MatchController.Phase.WAITING_SERVE, "grab keeps the serve in waiting phase")

	human._offhand_velocity = Vector3(0.2, 2.4, 0.0)
	human._process_serve_input(false, grab_position + Vector3(0.0, 0.12, 0.0))
	await get_tree().process_frame
	_check(match_controller.phase == MatchController.Phase.TOSS, "release starts the toss phase")
	_check(ball.velocity.y > 2.0, "serve release inherits actual upward hand velocity")
	_check(ball.spin.length() < 0.001, "toss adds no artificial wrist spin")
	_check(not human._serve_indicator.visible, "tossed ball has no serve instruction or rings")
	match_controller._retry_serve("Automated missed-toss retry")
	_check(match_controller.phase == MatchController.Phase.WAITING_SERVE and ball.visible
			and human._serve_indicator.visible and not ball.grabbed,
			"missed toss immediately restores visible ball and serve guidance")
	human._process_serve_input(true, grab_position)
	_check(ball.grabbed, "trigger can take hold again after a missed toss")
	human.toggle_paddle_hand()
	_check(ball.visible and not ball.grabbed and human._serve_ball_available,
			"switching hands preserves the visible waiting ball")
	_check(ball.global_position.is_equal_approx(human.get_serve_ball_spot()),
			"hand switch moves the waiting ball to the new free controller")
	human._process_serve_input(true, grab_position)
	_check(ball.grabbed, "new offhand can take hold after hand switch")
	human._process_serve_input(true, grab_position + Vector3.UP * 0.05)
	_check(ball.grabbed and not ball.active, "holding trigger keeps the ball attached")
	human._process_serve_input(false, grab_position + Vector3.UP * 0.05)
	_check(game.get_node_or_null("HUD/DesktopHUD") == null,
			"VR game contains no desktop overlay")
	_check(human.get_node_or_null("DesktopCamera") == null,
			"VR game contains no desktop camera")

	# Force an AI serve to exercise the opponent serve, hands, ball flight and rules.
	match_controller.player_score = 1
	match_controller.ai_score = 1
	match_controller._begin_serve()
	await get_tree().create_timer(0.2).timeout
	_check(match_controller.server == 1, "AI serves after two points")
	_check(not human._serve_indicator.visible, "opponent serve has no player serve guidance")
	_check(match_controller.phase == MatchController.Phase.WAITING_SERVE,
			"AI serve enters waiting phase")
	var bounces = {"count": 0}
	ball.table_bounced.connect(func(_pos, _speed, _side):
		bounces["count"] = int(bounces["count"]) + 1
	)
	await get_tree().create_timer(2.2).timeout
	_check(match_controller.phase == MatchController.Phase.RALLY
			or match_controller.phase == MatchController.Phase.POINT,
			"AI serve launches into a rally")
	_check(int(bounces["count"]) >= 1, "AI serve bounces on the table")
	await get_tree().create_timer(3.0).timeout
	_check(match_controller.player_score == 1, "player score stays unchanged after a missed serve")
	_check(match_controller.ai_score >= 2, "AI receives the point when the player misses")

	game._sound.stop_all()
	game.queue_free()
	await get_tree().process_frame
	await get_tree().create_timer(0.5).timeout
