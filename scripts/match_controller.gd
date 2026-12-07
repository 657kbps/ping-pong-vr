class_name MatchController
extends Node

signal phase_changed(new_phase: int)
signal point_awarded(side: int, reason: String)
signal game_over(winner: int)

enum Phase {
	MENU,
	WELCOME,
	WAITING_SERVE,
	TOSS,
	RALLY,
	POINT,
	GAME_OVER,
	PAUSED,
}

const STRICT_SERVE := true
const WIN_SCORE := 11
const POINT_PAUSE := 2.15
const WELCOME_TIME := 0.6
const RALLY_TIMEOUT := 25.0
const POINT_WIN_COLOR := Color(0.30, 0.95, 0.40)
const POINT_LOSS_COLOR := Color(1.0, 0.60, 0.18)
const SERVE_NOTICE_COLOR := Color.WHITE

var phase: int = Phase.MENU
var player_score := 0
var ai_score := 0
var player_games := 0
var ai_games := 0
var games_to_win := 1
var server := 0 # 0 = player, 1 = AI
var difficulty := 2

var ball = null
var human = null
var ai = null
var hud = null

var last_hitter_side := 0
var serve_shot := false
var serve_first_own_bounce := false
var serve_net_touch := false
var bounces_since_hit := 0
var last_bounce_side := 0

var _state_timer := 0.0
var _toss_timer := 0.0
var _rally_timer := 0.0
var _pending_game_over := false
var _paused_phase: int = Phase.WELCOME
var _saved_status_main := ""
var _saved_status_sub := ""
var _saved_status_color := Color(0.82, 0.92, 1.0)


func setup(ball_ref, human_ref, ai_ref, hud_ref, difficulty_level: int = 2) -> void:
	ball = ball_ref
	human = human_ref
	ai = ai_ref
	hud = hud_ref
	difficulty = clampi(difficulty_level, 1, AIPlayer.PRESETS.size())
	if ai != null and not ai.serve_launched.is_connected(_on_ai_serve_launched):
		ai.serve_launched.connect(_on_ai_serve_launched)
	if human != null:
		if not human.serve_ball_grabbed.is_connected(_on_human_serve_grabbed):
			human.serve_ball_grabbed.connect(_on_human_serve_grabbed)
		if not human.serve_ball_released.is_connected(_on_human_serve_released):
			human.serve_ball_released.connect(_on_human_serve_released)


func prepare_menu() -> void:
	phase = Phase.MENU
	if ball != null:
		ball.hide_ball()
		ball.set_grabbable(false)
		ball.set_simulation_enabled(false)
	if ai != null:
		ai.set_paused(true)
		ai.set_rally_active(false)
		ai.paddle.visible = false
		ai.paddle.collision_enabled = false
	if human != null:
		human.cancel_serve_hold()
		human.set_serve_ball_available(false)
		human.set_paused(true)
		human.set_gameplay_visible(false)
	if hud != null:
		hud.set_score_visible(false)
		hud.clear_notice()
	phase_changed.emit(phase)


func set_match_format(wins: int) -> void:
	if wins in [1, 3, 4]:
		games_to_win = wins


func start_match() -> void:
	player_score = 0
	ai_score = 0
	player_games = 0
	ai_games = 0
	server = 0
	phase = Phase.WELCOME
	_state_timer = WELCOME_TIME
	_toss_timer = 0.0
	_rally_timer = 0.0
	_pending_game_over = false
	last_hitter_side = 0
	serve_shot = false
	serve_first_own_bounce = false
	serve_net_touch = false
	bounces_since_hit = 0
	last_bounce_side = 0
	if ball != null:
		ball.set_simulation_enabled(true)
		ball.hide_ball()
	if ai != null:
		ai.paddle.visible = true
		ai.set_paused(false)
		ai.set_rally_active(false)
		ai.reset_for_serve()
	if human != null:
		human.set_gameplay_visible(true)
		human.set_paused(false)
		human.cancel_serve_hold()
		human.set_serve_ball_available(false)
	if hud != null:
		hud.set_score_visible(true)
		hud.clear_notice()
		_update_hud_score()
		hud.set_status("GET READY", "Free-hand trigger or grip: hold ball  |  Lift + release to toss",
				Color(0.75, 0.9, 1.0))
		hud.pulse_score()
	phase_changed.emit(phase)


func _process(delta: float) -> void:
	if phase == Phase.PAUSED:
		return

	match phase:
		Phase.WELCOME:
			_state_timer -= delta
			if _state_timer <= 0.0:
				_begin_serve()
		Phase.WAITING_SERVE:
			if ball != null and ball.held and server == 1 and ai != null:
				ball.update_held_position(ai.get_serve_anchor())
		Phase.TOSS:
			_toss_timer += delta
			if _toss_timer > 4.2:
				_retry_serve("Serve missed - toss again.")
		Phase.RALLY:
			_rally_timer += delta
			if _rally_timer > RALLY_TIMEOUT:
				_call_let("Rally reset - the ball was stuck.")
		Phase.POINT:
			_state_timer -= delta
			if _state_timer <= 0.0:
				if _pending_game_over:
					_finish_game()
				else:
					_begin_serve()
		_:
			pass


func _begin_serve() -> void:
	if phase in [Phase.MENU, Phase.PAUSED, Phase.GAME_OVER]:
		return
	if ball == null or human == null or ai == null or hud == null:
		return
	server = _calculate_server()
	last_hitter_side = 0
	serve_shot = false
	serve_first_own_bounce = false
	serve_net_touch = false
	bounces_since_hit = 0
	last_bounce_side = 0
	_toss_timer = 0.0
	_rally_timer = 0.0
	_pending_game_over = false

	if server == 0:
		ai.reset_for_serve()
		ai.set_rally_active(false)
		human.cancel_serve_hold()
		human.set_serve_ball_available(true)
		hud.set_status("YOUR SERVE", "Free-hand trigger or grip: hold  |  Lift + release: toss",
				Color(0.45, 0.9, 1.0))
	else:
		human.cancel_serve_hold()
		human.set_serve_ball_available(false)
		ai.prepare_serve()
		ball.hold_at(ai.get_serve_anchor())
		hud.set_status("OPPONENT SERVING", "Let the serve bounce on your side before you return.",
				Color(1.0, 0.62, 0.25))
	phase = Phase.WAITING_SERVE
	_update_hud_score()
	phase_changed.emit(phase)


func _on_human_serve_grabbed() -> void:
	if phase != Phase.WAITING_SERVE or server != 0 or ball == null:
		return
	ball.set_grabbable(false)
	hud.set_status("TOSS", "Lift your free hand and release the trigger.",
			Color(0.55, 0.9, 1.0))


func _on_human_serve_released(_velocity: Vector3, _spin: Vector3) -> void:
	if phase != Phase.WAITING_SERVE or server != 0 or ball == null:
		return
	phase = Phase.TOSS
	_toss_timer = 0.0
	serve_shot = false
	serve_first_own_bounce = false
	serve_net_touch = false
	last_hitter_side = 0
	bounces_since_hit = 0
	last_bounce_side = 0
	if hud != null and not hud._notice_persistent:
		hud.clear_notice()
	hud.set_status("SERVE", "Hit after the toss; it must bounce on your side first.",
			Color(0.55, 0.9, 1.0))
	phase_changed.emit(phase)


func _on_ai_serve_launched(origin: Vector3, velocity: Vector3, spin: Vector3) -> void:
	if phase != Phase.WAITING_SERVE or server != 1:
		return
	if ball == null:
		return
	ball.launch_from(origin, velocity, spin)
	last_hitter_side = GameConstants.SIDE_AI
	serve_shot = true
	serve_first_own_bounce = false
	serve_net_touch = false
	bounces_since_hit = 0
	last_bounce_side = 0
	_rally_timer = 0.0
	phase = Phase.RALLY
	ai.set_rally_active(true)
	if hud != null and not hud._notice_persistent:
		hud.clear_notice()
	hud.set_status("RALLY", "Return after the serve bounces on your side.", Color(0.82, 0.92, 1.0))
	phase_changed.emit(phase)


func on_paddle_hit(paddle, contact: Vector3, _impact_speed: float, _normal: Vector3) -> void:
	# BallKernel emits scoring hits only after geometric stroke separation.
	# A frame-time cooldown would hide real rapid double hits and cannot
	# correctly merge a prolonged contact.
	if paddle == null:
		return
	if phase != Phase.TOSS and phase != Phase.RALLY:
		return
	var hitter_side := int(paddle.hitter_side)

	if phase == Phase.TOSS:
		if server != 0 or hitter_side != GameConstants.SIDE_PLAYER:
			return
		# The serve must be struck on the server's side of the net.
		if contact.x > 0.15:
			_award_point(GameConstants.SIDE_AI, "Reached over the net on the serve.")
			return
		phase = Phase.RALLY
		last_hitter_side = GameConstants.SIDE_PLAYER
		serve_shot = true
		serve_first_own_bounce = false
		serve_net_touch = false
		bounces_since_hit = 0
		last_bounce_side = 0
		_rally_timer = 0.0
		ai.set_rally_active(true)
		if hud != null and not hud._notice_persistent:
			hud.clear_notice()
		hud.set_status("RALLY", "Serve in play - keep it on the table.", Color(0.82, 0.92, 1.0))
		phase_changed.emit(phase)
		return

	if phase != Phase.RALLY:
		return

	if last_hitter_side == hitter_side:
		_award_point(-hitter_side, "Double hit - only one touch is allowed.")
		return

	if hitter_side == GameConstants.SIDE_PLAYER and contact.x > 0.08:
		_award_point(GameConstants.SIDE_AI, "Reached over the net.")
		return
	if hitter_side == GameConstants.SIDE_AI and contact.x < -0.08:
		_award_point(GameConstants.SIDE_PLAYER, "The opponent reached over the net.")
		return

	# A receiver must let the ball bounce on their side first. This also
	# covers volleying a serve.
	if last_hitter_side != 0 and last_bounce_side != hitter_side:
		if serve_shot and not serve_first_own_bounce:
			_award_point(hitter_side, "Illegal serve - it must bounce on your side first.")
		elif serve_shot and serve_net_touch:
			_call_let("LET - net serve.")
		else:
			_award_point(last_hitter_side, "Volley - let the ball bounce first.")
		return

	last_hitter_side = hitter_side
	serve_shot = false
	serve_first_own_bounce = false
	serve_net_touch = false
	bounces_since_hit = 0
	last_bounce_side = 0
	_rally_timer = 0.0


func on_table_bounce(_position: Vector3, _speed: float, side: int) -> void:
	if phase == Phase.TOSS:
		_retry_serve("Serve: hit the ball before it bounces.")
		return
	if phase != Phase.RALLY or last_hitter_side == 0:
		return

	var server_side := GameConstants.SIDE_AI if server == 1 else GameConstants.SIDE_PLAYER

	if serve_shot:
		if bounces_since_hit == 0:
			if side == server_side:
				serve_first_own_bounce = true
				bounces_since_hit = 1
				last_bounce_side = side
				return
			if side == -server_side:
				if STRICT_SERVE:
					_award_point(-server_side, "Illegal serve - it must bounce on your side first.")
				else:
					serve_shot = false
					bounces_since_hit = 1
					last_bounce_side = side
					hud.set_status("RALLY", "Serve in play.", Color(0.82, 0.92, 1.0))
				return
			return

		if bounces_since_hit == 1 and serve_first_own_bounce:
			if side == -server_side:
				if serve_net_touch:
					_call_let("LET - the serve clipped the net.")
				else:
					serve_shot = false
					serve_first_own_bounce = false
					bounces_since_hit = 1
					last_bounce_side = side
					hud.set_status("RALLY", "Serve in play - return after the bounce.", Color(0.82, 0.92, 1.0))
			elif side == server_side:
				_award_point(-server_side, "The serve bounced twice on the server's side.")
			return

		if side == -server_side and bounces_since_hit >= 2:
			_award_point(server_side, "The receiver missed the serve.")
		elif side == server_side:
			_award_point(-server_side, "The serve landed on the server's own side.")
		return

	bounces_since_hit += 1
	last_bounce_side = side
	var receiving_side := -last_hitter_side
	if side == receiving_side:
		if bounces_since_hit >= 2:
			_award_point(last_hitter_side, "Double bounce - point.")
	elif side == last_hitter_side:
		_award_point(-last_hitter_side, "The ball landed on your own side.")


func on_net_touch(_position: Vector3, _speed: float) -> void:
	if phase == Phase.TOSS:
		_retry_serve("Serve: the ball hit the net.")
		return
	if phase == Phase.RALLY and serve_shot:
		# Record the serve clip silently; NetNotice only displays settled outcomes.
		serve_net_touch = true


func on_table_edge_touched(_world_position: Vector3, _speed: float, _normal: Vector3) -> void:
	if phase == Phase.TOSS:
		_retry_serve("Serve hit the table edge.")
		return
	if phase != Phase.RALLY or last_hitter_side == 0:
		return
	# Once the ball has already bounced legally on the receiver's side, the
	# shot is good. A later side/edge contact is just an out-of-bounds path;
	# let the rally continue until the receiver returns it or it hits the floor.
	if bounces_since_hit >= 1 and last_bounce_side == -last_hitter_side:
		return
	_award_point(-last_hitter_side, "The ball hit the table edge and went out.")


func on_floor_bounce(_position: Vector3, _speed: float) -> void:
	_handle_ball_lost()


func on_ball_lost(_position: Vector3) -> void:
	_handle_ball_lost()


func _handle_ball_lost() -> void:
	if phase == Phase.TOSS:
		_retry_serve("Serve missed - toss again.")
		return
	if phase != Phase.RALLY or last_hitter_side == 0:
		return

	if bounces_since_hit >= 1 and last_bounce_side == -last_hitter_side:
		_award_point(last_hitter_side, "The receiver could not return the ball.")
	else:
		_award_point(-last_hitter_side, "Serve failed to reach the receiver's side." if serve_shot and serve_net_touch else "Ball out.")


func _award_point(side: int, reason: String) -> void:
	if phase in [Phase.MENU, Phase.WELCOME, Phase.POINT, Phase.GAME_OVER, Phase.PAUSED]:
		return
	if human != null:
		human.cancel_serve_hold()
		human.set_serve_ball_available(false)
	if ball != null:
		ball.set_grabbable(false)
	if side == GameConstants.SIDE_PLAYER:
		player_score += 1
	else:
		ai_score += 1
	_pending_game_over = _is_game_won()
	if _pending_game_over:
		if side == GameConstants.SIDE_PLAYER:
			player_games += 1
		else:
			ai_games += 1
	phase = Phase.POINT
	_state_timer = POINT_PAUSE
	if ai != null:
		ai.set_rally_active(false)
	if hud != null:
		_update_hud_score()
		var player_scored := side == GameConstants.SIDE_PLAYER
		var title := I18n.t("notice.point_won") if player_scored else I18n.t("notice.point_lost")
		var color := POINT_WIN_COLOR if player_scored else POINT_LOSS_COLOR
		var message := I18n.t("notice.point_won") if player_scored else _short_reason(reason)
		hud.set_status(title, reason, color)
		hud.show_reason(message, POINT_PAUSE, color)
		hud.pulse_score()
	point_awarded.emit(side, reason)
	phase_changed.emit(phase)


func _call_let(reason: String) -> void:
	if phase in [Phase.MENU, Phase.WELCOME, Phase.POINT, Phase.GAME_OVER, Phase.PAUSED]:
		return
	if human != null:
		human.cancel_serve_hold()
		human.set_serve_ball_available(false)
	if ball != null:
		ball.set_grabbable(false)
	phase = Phase.POINT
	_state_timer = 1.85
	_pending_game_over = false
	if ai != null:
		ai.set_rally_active(false)
	if hud != null:
		hud.set_status("LET", reason, SERVE_NOTICE_COLOR)
		hud.show_reason(_short_reason(reason), 1.85, SERVE_NOTICE_COLOR)
	phase_changed.emit(phase)


func _retry_serve(reason: String) -> void:
	if phase in [Phase.MENU, Phase.WELCOME, Phase.POINT, Phase.GAME_OVER, Phase.PAUSED]:
		return
	# A missed toss immediately restores the visible ball at the free hand,
	# without a point pause or a new ball on the table.
	_begin_serve()
	if hud != null:
		hud.set_status("SERVE AGAIN", reason, SERVE_NOTICE_COLOR)
		hud.show_reason(_short_reason(reason), 2.0, SERVE_NOTICE_COLOR)


func _finish_game() -> void:
	_pending_game_over = false
	if maxi(player_games, ai_games) < games_to_win:
		player_score = 0
		ai_score = 0
		_begin_serve()
		return
	phase = Phase.GAME_OVER
	if human != null:
		human.cancel_serve_hold()
		human.set_serve_ball_available(false)
	if ball != null:
		ball.set_grabbable(false)
	if ai != null:
		ai.set_rally_active(false)
	if hud != null:
		_update_hud_score()
		var player_won := player_games > ai_games
		var title := I18n.t("notice.match_won") if player_won else I18n.t("notice.match_lost")
		var color := POINT_WIN_COLOR if player_won else POINT_LOSS_COLOR
		hud.set_status(title, "%d : %d" % [player_games, ai_games], color)
		hud.show_reason(title, 0.0, color)
		hud.pulse_score()
	game_over.emit(GameConstants.SIDE_PLAYER if player_games > ai_games else GameConstants.SIDE_AI)
	phase_changed.emit(phase)


func _is_game_won() -> bool:
	return maxi(player_score, ai_score) >= WIN_SCORE and absi(player_score - ai_score) >= 2


func _calculate_server() -> int:
	var total := player_score + ai_score
	var divisor := 1 if (player_score >= 10 and ai_score >= 10) else 2
	return (int(float(total) / float(divisor)) + player_games + ai_games) % 2


func _update_hud_score() -> void:
	if hud != null:
		hud.set_score(player_score, ai_score, _calculate_server(), "")
		hud.set_match_score(player_games, ai_games, games_to_win)


func set_difficulty(level: int) -> void:
	difficulty = clampi(level, 1, AIPlayer.PRESETS.size())
	if ai != null:
		ai.set_difficulty(difficulty)
	_update_hud_score()


func toggle_pause() -> void:
	if phase == Phase.MENU:
		return
	if phase == Phase.PAUSED:
		phase = _paused_phase
		if ball != null:
			ball.set_simulation_enabled(true)
		if ai != null:
			ai.set_paused(false)
		if human != null:
			human.block_serve_until_release()
			human.set_paused(false)
		if hud != null and phase != Phase.GAME_OVER:
			hud.set_status(_saved_status_main, _saved_status_sub, _saved_status_color)
			hud.clear_notice()
		phase_changed.emit(phase)
		return

	_paused_phase = phase
	_saved_status_main = hud.get_status_text() if hud != null else ""
	_saved_status_sub = hud.get_sub_text() if hud != null else ""
	_saved_status_color = hud.get_status_color() if hud != null else Color.WHITE
	phase = Phase.PAUSED
	if ball != null:
		ball.set_simulation_enabled(false)
	if ai != null:
		ai.set_paused(true)
	if human != null:
		human.set_paused(true)
	if hud != null and _paused_phase != Phase.GAME_OVER:
		var paused_text := I18n.t("notice.paused")
		hud.set_status(paused_text, "", Color(0.94, 0.88, 0.72))
		hud.show_reason(paused_text, 0.0, Color(0.94, 0.88, 0.72))
	phase_changed.emit(phase)


func restart_match() -> void:
	start_match()


func _short_reason(reason: String) -> String:
	var text := reason.to_lower()
	if "clipped the net" in text or "net serve" in text or "hit the net" in text:
		return I18n.t("notice.net_serve") if serve_shot or "serve" in text or "let" in text else I18n.t("notice.net")
	if "reached over" in text:
		return I18n.t("notice.reach_over")
	if "double hit" in text:
		return I18n.t("notice.double_hit")
	if "volley" in text:
		return I18n.t("notice.volley")
	if "illegal serve" in text:
		return I18n.t("notice.illegal_serve")
	if "serve bounced twice" in text or ("serve" in text and "own side" in text):
		return I18n.t("notice.serve_fault")
	if "own side" in text:
		return I18n.t("notice.return_fault")
	if "double bounce" in text:
		return I18n.t("notice.double_bounce")
	if "missed the serve" in text:
		return I18n.t("notice.missed_serve")
	if "serve failed" in text:
		return I18n.t("notice.serve_fault")
	if "receiver" in text:
		return I18n.t("notice.return_fault")
	if "edge" in text:
		return I18n.t("notice.serve_edge") if serve_shot or "serve" in text else I18n.t("notice.out")
	if "before it bounces" in text:
		return I18n.t("notice.toss_hit_table")
	if "serve missed" in text:
		return I18n.t("notice.serve_missed")
	if "stuck" in text:
		return I18n.t("notice.serve_timeout")
	if "out" in text:
		return I18n.t("notice.serve_out") if serve_shot else I18n.t("notice.out")
	return I18n.t("notice.return_fault")
