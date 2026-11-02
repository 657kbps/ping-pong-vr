extends Node

var _checks := 0
var _failures := 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if condition:
		print("PASS: ", message)
	else:
		_failures += 1
		printerr("FAIL: ", message)

func _ready() -> void:
	var game = load("res://scenes/main.tscn").instantiate()
	add_child(game)
	await get_tree().process_frame
	var human: HumanPlayer = game._human
	var match_controller: MatchController = game._match
	var hud: GameHUD = game._hud
	var ball: PingPongBall = game._ball
	var menu = game._menu
	human.set_physics_process(false)
	match_controller.set_process(false)
	menu.set_process(false)
	_check(match_controller.phase == MatchController.Phase.MENU, "entry waits in setup")
	_check(menu.visible and menu.get_hand_name() == "right", "menu defaults to right hand")
	_check(menu.get_games_to_win() == 1 and menu.get_difficulty_level() == 2, "menu defaults to one game and normal AI option")
	_check(not hud._score_label.visible and not hud._match_label.visible, "wall text is hidden before start")
	_check(hud._world_board.visible and hud._world_board.position.x > 5.8, "wall panel stays mounted before start")
	_check(not human.paddle.visible and not game._ai.paddle.visible, "both paddles start hidden")
	_check(not human._serve_indicator.visible, "setup has no serve instruction or rings")
	_check(human.paddle.freeze and not human.paddle.collision_enabled, "setup disables paddle physics")
	human._process_serve_input(true, Vector3(-1.7, 1.2, 0.0))
	match_controller._begin_serve()
	_check(not ball.visible and not ball.grabbed and not ball.simulation_enabled, "setup rejects serve and ball simulation")

	var ai_level: int = game._ai.get_difficulty()
	var button_center: Vector2 = menu._buttons[1]["bounds"].get_center()
	var ray_origin: Vector3 = menu.to_global(Vector3(button_center.x, button_center.y, 1.0))
	var ray_hit: Dictionary = menu.intersect_ray(ray_origin, -menu.global_basis.z)
	_check(not ray_hit.is_empty() and ray_hit["button"] == 1, "front aim ray hits the correct arrow button")
	_check(menu.intersect_ray(ray_origin, menu.global_basis.z).is_empty(), "ray pointing away cannot click menu")
	menu._activate_button(1)
	_check(menu.get_difficulty_level() == 3 and game._ai.get_difficulty() == ai_level, "AI arrow changes option only")
	menu._activate_button(0)
	menu._activate_button(3)
	menu._activate_button(4)
	_check(menu.get_games_to_win() == 3 and menu.get_hand_name() == "left", "format and hand arrows change selected options")
	menu._activate_button(6)
	_check(match_controller.games_to_win == 3 and human.paddle_hand == "left", "start applies format and dominant hand")
	_check(game._ai.get_difficulty() == ai_level, "menu AI option does not modify actual difficulty")
	_check(not menu.visible and hud._score_label.visible and hud._match_label.visible, "start hides menu and shows wall scores")
	_check(human.paddle.visible and game._ai.paddle.visible, "start reveals both paddles")
	match_controller._begin_serve()
	_check(ball.visible and ball.held and not ball.grabbed, "player serve shows ball before pressing a key")
	var palm := Vector3(-1.7, 1.2, 0.0)
	human._process_serve_input(true, palm)
	_check(not ball.grabbed and ball.visible, "start click cannot also grab the visible ball")
	_check(not human._serve_indicator.visible, "held menu trigger hides serve guidance without tossing")
	human._process_serve_input(false, palm)
	_check(human._serve_indicator.visible and not ball.active, "release after menu shows guidance without a toss")
	human._process_serve_input(true, palm)
	_check(ball.grabbed, "new press after release can grab the waiting ball")

	game._on_pause_requested()
	_check(match_controller.phase == MatchController.Phase.PAUSED and menu.visible, "pause opens floating menu")
	_check(not ball.simulation_enabled and human.paddle.freeze and game._ai.paddle.freeze, "pause freezes all gameplay bodies")
	_check(not human._serve_indicator.visible, "pause hides serve instruction and rings")
	_check(hud._status_label.text == "暂停" and hud._notice_persistent, "pause appears persistently above net")
	var eye := Vector3(-2.3, 1.65, 0.0)
	_check(menu.intersect_ray(eye, hud._notice_root.global_position - eye).is_empty(), "floating menu does not obscure pause text")
	_check(menu._start_label.text == "重新开始", "paused menu uses restart action")
	human._apply_paddle_offset()
	_check(not human.paddle.collision_enabled, "pose refresh cannot reenable paused paddle")
	human._process_serve_input(false, palm)
	human._process_serve_input(true, palm)
	_check(not ball.grabbed, "pause rejects summon")
	game._on_pause_requested()
	_check(match_controller.phase == MatchController.Phase.WAITING_SERVE and not menu.visible, "face button resumes paused game")
	_check(not hud._notice_root.visible, "resume removes pause text")
	_check(ball.visible and ball.held and not ball.grabbed, "resume restores the visible waiting ball")
	human._process_serve_input(false, palm)
	_check(human._serve_indicator.visible and not ball.active
			and match_controller.phase == MatchController.Phase.WAITING_SERVE,
			"release after pause restores guidance without launching the ball")

	# The selected format is a full match, including deuce and a fresh next game.
	match_controller.player_score = 10
	match_controller.ai_score = 10
	match_controller.phase = MatchController.Phase.RALLY
	match_controller._award_point(GameConstants.SIDE_PLAYER, "Ball out.")
	_check(match_controller.player_games == 0, "11 to 10 does not finish a game")
	_check(hud._status_label.text == "得分！", "scored point shows only 得分！")
	_check(hud._status_label.modulate == MatchController.POINT_WIN_COLOR, "scored point uses green text")
	match_controller.phase = MatchController.Phase.RALLY
	match_controller._award_point(GameConstants.SIDE_PLAYER, "The receiver could not return the ball.")
	_check(match_controller.player_games == 1 and match_controller._pending_game_over, "12 to 10 awards one game")
	_check(hud._status_label.text == "得分！", "game-winning point also shows only 得分！")
	match_controller._finish_game()
	_check(match_controller.phase == MatchController.Phase.WAITING_SERVE and match_controller.player_score == 0
			and match_controller.ai_score == 0 and match_controller.player_games == 1, "next game resets points and retains match score")
	for _i in range(2):
		match_controller.player_score = 10
		match_controller.ai_score = 0
		match_controller.phase = MatchController.Phase.RALLY
		match_controller._award_point(GameConstants.SIDE_PLAYER, "Ball out.")
		match_controller._finish_game()
	_check(match_controller.player_games == 3 and match_controller.phase == MatchController.Phase.GAME_OVER, "best of five ends at three game wins")
	_check(hud._score_label.text == "你 11:0 对手" and hud._match_label.text == "总比分 3:0", "wall shows point score and total games in requested format")
	hud._process(120.0)
	_check(hud._notice_root.visible and hud._status_label.text == "比赛获胜" and hud._notice_persistent, "victory notice survives time until a new match")
	game._on_pause_requested()
	_check(menu.visible and hud._status_label.text == "比赛获胜", "post-match menu preserves victory notice")
	_check(menu.intersect_ray(eye, hud._notice_root.global_position - eye).is_empty(), "post-match menu does not obscure victory notice")
	game._on_pause_requested()
	_check(match_controller.phase == MatchController.Phase.GAME_OVER and hud._notice_root.visible
			and hud._status_label.text == "比赛获胜" and hud._notice_root.position.is_equal_approx(GameHUD.NOTICE_POSITION),
			"closing post-match menu preserves victory notice and restores its net position")
	game._on_pause_requested()
	game._on_menu_start_requested(4, "right")
	_check(not hud._notice_root.visible and not hud._notice_persistent, "new match clears the final result notice")
	_check(match_controller.games_to_win == 4 and match_controller.player_games == 0
			and match_controller.ai_games == 0 and match_controller.player_score == 0, "restart resets whole match and applies best of seven")
	match_controller._begin_serve()
	match_controller._retry_serve("Serve: the ball hit the net.")
	_check(hud._status_label.text == "发球触网", "failed net serve shows a short Chinese reason")
	_check(hud._status_label.modulate == Color.WHITE, "failed serve uses white text")
	match_controller.phase = MatchController.Phase.RALLY
	match_controller.last_hitter_side = GameConstants.SIDE_PLAYER
	match_controller.serve_shot = false
	match_controller.on_table_bounce(Vector3(-0.5, GameConstants.TABLE_TOP, 0.0), 2.0, GameConstants.SIDE_PLAYER)
	_check(hud._status_label.text == "回球失误", "own-side return uses the match term without a loss prefix")
	_check(hud._status_label.modulate == MatchController.POINT_LOSS_COLOR, "lost point uses orange text")
	_check(match_controller._short_reason("Illegal serve - it must bounce on your side first.") == "发球违例", "illegal serve reason is short")
	_check(match_controller._short_reason("The serve landed on the server's own side.") == "发球失误", "own-side serve uses the standard serve-fault term")
	var reason_cases := [
		["The receiver missed the serve.", "接球失误"],
		["The receiver could not return the ball.", "回球失误"],
		["Double bounce - point.", "二次落台"],
		["The ball hit the table edge and went out.", "回球出界"],
		["Serve hit the table edge.", "发球碰边"],
		["Serve missed - toss again.", "发球失败"],
		["Ball out.", "回球出界"],
	]
	for reason_case in reason_cases:
		_check(match_controller._short_reason(reason_case[0]) == reason_case[1],
				"reason copy uses match term: " + reason_case[1])
	match_controller.phase = MatchController.Phase.RALLY
	match_controller._call_let("LET - the serve clipped the net.")
	_check(hud._status_label.text == "发球触网" and hud._status_label.modulate == Color.WHITE, "let serve has no replay suffix")
	hud._process(3.0)
	_check(not hud._notice_root.visible, "temporary reasons expire")
	match_controller.phase = MatchController.Phase.RALLY
	match_controller._rally_timer = MatchController.RALLY_TIMEOUT
	var score_before_timeout := Vector2i(match_controller.player_score, match_controller.ai_score)
	match_controller._process(0.1)
	_check(hud._status_label.text == "发球超时" and match_controller.phase == MatchController.Phase.POINT
			and Vector2i(match_controller.player_score, match_controller.ai_score) == score_before_timeout,
			"timeout uses requested notice and restarts without awarding points")
	ball.launch_from(Vector3(-0.8, 1.3, 0.0), Vector3(2.0, 1.0, 0.0), Vector3.ZERO)
	match_controller.phase = MatchController.Phase.RALLY
	game._on_pause_requested()
	var frozen_position := ball.global_position
	var frozen_velocity := ball.velocity
	for _frame in range(5):
		await get_tree().physics_frame
	_check(ball.global_position.is_equal_approx(frozen_position) and ball.velocity.is_equal_approx(frozen_velocity), "paused rally preserves ball position and velocity")
	game._on_pause_requested()
	_check(match_controller.phase == MatchController.Phase.RALLY and ball.simulation_enabled, "resume restores the same rally")
	match_controller._hit_lock = 0.0
	match_controller.last_hitter_side = GameConstants.SIDE_PLAYER
	var ai_points_before := match_controller.ai_score
	match_controller.on_paddle_hit(human.paddle, Vector3(-1.0, 1.0, 0.0), 2.0, Vector3.LEFT)
	_check(match_controller.ai_score == ai_points_before + 1 and hud._status_label.text == "连击", "a genuine second strike still loses the point")
	match_controller.phase = MatchController.Phase.RALLY
	match_controller._hit_lock = 0.0
	match_controller.last_hitter_side = GameConstants.SIDE_AI
	match_controller.last_bounce_side = 0
	match_controller.serve_shot = false
	match_controller.on_paddle_hit(human.paddle, Vector3(-1.0, 1.0, 0.0), 2.0, Vector3.LEFT)
	_check(hud._status_label.text == "未落台击球", "intercepting before the receiver bounce uses the clearance term")
	hud.clear_notice()
	human.set_paddle_hand("left")
	match_controller.set_difficulty(3)
	_check(not hud._notice_root.visible, "hand and difficulty changes no longer show toasts")
	match_controller.games_to_win = 1
	match_controller.player_games = 0
	match_controller.ai_games = 0
	match_controller.player_score = 0
	match_controller.ai_score = 10
	match_controller.phase = MatchController.Phase.RALLY
	match_controller._award_point(GameConstants.SIDE_AI, "Ball out.")
	match_controller._process(MatchController.POINT_PAUSE + 0.1)
	hud._process(120.0)
	_check(match_controller.phase == MatchController.Phase.GAME_OVER and hud._notice_root.visible
			and hud._status_label.text == "比赛结束" and hud._notice_persistent, "defeat notice also persists")
	game._on_pause_requested()
	_check(menu.visible and hud._status_label.text == "比赛结束", "post-match menu preserves defeat notice")
	_check(menu.intersect_ray(eye, hud._notice_root.global_position - eye).is_empty(), "post-match menu does not obscure defeat notice")
	game._on_menu_start_requested(1, "right")
	_check(not hud._notice_root.visible, "restart clears defeat notice")

	# Verify fixed physical controller roles and continuous rotation around the head.
	human.recenter()
	human.camera.position = Vector3(0.2, 1.65, 0.15)
	var head_before := human.camera.global_position
	var basis_before := human.camera.global_basis
	human.apply_locomotion_input(Vector2.ZERO, Vector2(0.5, 0.0), 0.01)
	var first_turn := basis_before.z.angle_to(human.camera.global_basis.z)
	_check(first_turn > 0.0001 and first_turn < 0.02, "right stick produces small continuous yaw")
	_check(head_before.distance_to(human.camera.global_position) < 0.0001, "turn pivots around tracked head without translation")
	basis_before = human.camera.global_basis
	human.apply_locomotion_input(Vector2.ZERO, Vector2(0.5, 0.0), 0.01)
	_check(is_equal_approx(first_turn, basis_before.z.angle_to(human.camera.global_basis.z)), "held right stick continues yaw on next frame")
	human.apply_locomotion_input(Vector2.ZERO, Vector2(0.0, 1.0), 1.0)
	_check(human.camera.global_basis.z.y < -0.1, "right stick forward tilts view upward")
	human.apply_locomotion_input(Vector2.ZERO, Vector2(0.0, 1.0), 10.0)
	_check(absf(human.xr_origin.global_rotation.x) <= HumanPlayer.MAX_VIEW_PITCH + 0.001, "pitch remains within safe bounds")
	human.recenter()
	for hand in ["left", "right"]:
		human.set_paddle_hand(hand)
		head_before = human.camera.global_position
		basis_before = human.camera.global_basis
		human.apply_locomotion_input(Vector2(0.5, 0.0), Vector2.ZERO, 0.05)
		_check(head_before.distance_to(human.camera.global_position) > 0.001
				and basis_before.is_equal_approx(human.camera.global_basis), "left stick only moves with %s dominant hand" % hand)
	var pause_count := [0]
	human.pause_requested.connect(func(): pause_count[0] += 1)
	for button in ["ax_button", "by_button"]:
		human._on_controller_button_pressed(button, human.left_controller)
		human._on_controller_button_pressed(button, human.right_controller)
	_check(pause_count[0] == 4, "A B X Y all request pause")
	human._on_controller_button_pressed("primary_click", human.left_controller)
	_check(pause_count[0] == 4, "stick click does not trigger an old shortcut")
	game._sound.stop_all()
	game.queue_free()
	await get_tree().process_frame
	print("MENU FLOW TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures else 0)
