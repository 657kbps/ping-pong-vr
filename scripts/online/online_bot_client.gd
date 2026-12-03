class_name OnlineBotClient
extends Node

# Simulated online opponent. Runs a real AIPlayer (+X side) and native Rust
# PingPongBall/SoftNet simulation over a plain-UDP OnlineSession so a single
# VR headset player (-X side) can test and play full online matches through a
# live relay.

signal match_started(server_slot: int, games_to_win: int)
signal point_scored(scores: Array, games: Array, reason: int)
signal match_finished(bot_won: bool, scores: Array, games: Array)
signal match_restarted

const PADDLE_SEND_INTERVAL := 1.0 / 90.0
const BALL_SEND_INTERVAL := 1.0 / 15.0
# Keep the AI's held/tossed serve ball smooth on the human receiver; rally
# checkpoints remain at 15 Hz.
const SERVE_BALL_SEND_INTERVAL := 1.0 / 90.0

var session: OnlineSession
var ball: PingPongBall
var ai: AIPlayer
var remote: RemoteOpponent
var is_host := true
var local_slot := 0
var peer_slot := 1
var server_slot := 0
var phase: int = OnlineMatch.Phase.WAITING
var scores := [0, 0]
var games := [0, 0]
var games_to_win := 1
var _requested_wins := 1
var rally_id := 0
var reason := 0
var last_hitter_slot := -1

var _local_authority := false
var _started := false
var _finished := false
var _last_match_seq := -1
var _server_phase: int = OnlineMatch.Phase.WAITING
var _stroke_id := 0
var _segment_stroke := 0
var _segment_hitter := -1
var _segment_age := 0.0
var _last_remote_ball_frame := -1
var _checkpoint_offset := Vector3.ZERO
var _paddle_accum := 0.0
var _ball_accum := 0.0
var _serve_accum := 0.0
var _rally_shot_counter := 0
var _ping_ball: PingBallView
var idle_returns := false
var _local_paddles: Array = []
var _no_paddles: Array = []
var _diag_enabled := false
var _serve_snapshot_logged := false
var _diag_rally_timer := 0.0
var _diag_file: FileAccess = null
var _remote_ball_checkpoints := 0
var _remote_paddle_packets := 0


func setup(online_session: OnlineSession, ball_ref: PingPongBall,
		ai_player: AIPlayer, remote_opponent: RemoteOpponent = null,
		host_mode: bool = true, wins: int = 1) -> void:
	session = online_session
	session.debug_logger = self
	ball = ball_ref
	ai = ai_player
	remote = remote_opponent
	is_host = host_mode
	local_slot = 0 if host_mode else 1
	peer_slot = 1 - local_slot
	games_to_win = wins if wins in [1, 3, 4] else 1
	_requested_wins = games_to_win
	_local_paddles = [ai.paddle]
	_diag_enabled = OnlineSecurity.diag_enabled()
	if _diag_enabled:
		ai.diagnostics_enabled = true
		ai.decision.connect(_on_ai_decision)
		_diag_file = FileAccess.open("user://online_bot_diag.log", FileAccess.WRITE)
		if _diag_file != null:
			print("BOT_DIAG_FILE ", ProjectSettings.globalize_path("user://online_bot_diag.log"))
	if remote != null:
		# In the bot's +X local world, the remote peer stands at the -X end.
		remote.debug_logger = self
		ai.opponent_paddle = remote.paddle
	session.paddle_received.connect(_on_remote_paddle)
	session.hit_received.connect(_on_remote_hit)
	session.ball_received.connect(_on_remote_ball)
	session.event_received.connect(_on_remote_event)
	session.match_received.connect(_on_match_state)
	session.peer_left.connect(_on_peer_left)
	ai.serve_launched.connect(_on_ai_serve_launched)
	ball.paddle_hit.connect(_on_local_hit)
	ball.table_bounced.connect(_on_local_table_bounce)
	ball.table_edge_touched.connect(_on_local_table_edge)
	ball.net_touched.connect(_on_local_net)
	ball.floor_bounced.connect(_on_local_floor)
	ball.left_play_area.connect(_on_local_left_area)


func _exit_tree() -> void:
	if _diag_file != null:
		_diag_file.close()
		_diag_file = null


func _ready() -> void:
	_ping_ball = PingBallView.new()
	_ping_ball.name = "BotPingBall"
	_ping_ball.enabled = false
	_ping_ball.debug_logger = self
	add_child(_ping_ball)


func set_local_slot(slot: int) -> void:
	local_slot = slot
	peer_slot = 1 - slot
	is_host = slot == 0


func set_idle_returns(value: bool) -> void:
	idle_returns = value


func send_ready() -> void:
	if phase == OnlineMatch.Phase.GAME_OVER:
		return
	session.send_ready(_requested_wins if is_host else games_to_win)


func request_rematch() -> bool:
	if phase != OnlineMatch.Phase.GAME_OVER or session == null \
			or not session.connected or not session.peer_connected:
		return false
	session.send_ready(_requested_wins if is_host else games_to_win)
	return true


func pause_for_disconnect() -> void:
	if phase == OnlineMatch.Phase.GAME_OVER:
		return
	phase = OnlineMatch.Phase.PAUSED
	_server_phase = OnlineMatch.Phase.PAUSED
	_disable_ball()
	ai.reset_for_serve()


func reset_for_lobby() -> void:
	_started = false
	_finished = false
	_last_match_seq = -1
	phase = OnlineMatch.Phase.WAITING
	_server_phase = OnlineMatch.Phase.WAITING
	scores = [0, 0]
	games = [0, 0]
	rally_id = 0
	reason = 0
	last_hitter_slot = -1
	_local_authority = false
	_stroke_id = 0
	_segment_stroke = 0
	_segment_hitter = -1
	_segment_age = 0.0
	_last_remote_ball_frame = -1
	_checkpoint_offset = Vector3.ZERO
	_paddle_accum = 0.0
	_ball_accum = 0.0
	_serve_accum = 0.0
	_rally_shot_counter = 0
	_disable_ball()
	if ai != null:
		ai.reset_for_serve()
		ai.set_paused(true)
	if remote != null:
		remote.set_visible_state(false)


func _prepare_gameplay() -> void:
	ai.set_paused(idle_returns)
	if ai.paddle != null:
		ai.paddle.visible = true
		ai.paddle.collision_enabled = true
	if remote != null:
		remote.set_visible_state(true)
	_disable_ball()


func _diag(tag: String, detail: String) -> void:
	if not _diag_enabled:
		return
	print("BOT_DIAG ", tag, " | ", detail)
	if _diag_file != null:
		_diag_file.store_line("[%08.3f][%s] %s" % [Time.get_ticks_msec() / 1000.0, tag, detail])
		_diag_file.flush()


func _bot_state_text() -> String:
	if ball == null:
		return "ball=null"
	var paddle_pos := ai.paddle.global_position if ai != null and ai.paddle != null else Vector3.ZERO
	return "phase=%d server=%d local=%d ball_visible=%s held=%s active=%s alpha=%.2f authority=%s ai_serving=%s ai_rally=%s ai_paused=%s ai_paddle=%s ai_collision=%s" % [
		phase, server_slot, local_slot, ball.visible, ball.held, ball.active,
		ball.get_visual_alpha(), _local_authority, ai.serving if ai != null else false,
		ai.rally_active if ai != null else false, ai.paused if ai != null else false,
		paddle_pos, ai.paddle.collision_enabled if ai != null and ai.paddle != null else false]


func _on_ai_decision(event: String, details: String) -> void:
	_diag("AI_DECISION", "%s %s" % [event, details])


func log_external(tag: String, message: String) -> void:
	_diag("SESSION", "%s %s" % [tag, message])


func _physics_process(delta: float) -> void:
	if not _started or phase == OnlineMatch.Phase.PAUSED or session == null or not session.connected:
		return
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot and ai.serving:
		ball.update_held_position(ai.get_serve_anchor())
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot:
		_serve_accum += delta
		if _serve_accum >= SERVE_BALL_SEND_INTERVAL:
			_serve_accum = fmod(_serve_accum, SERVE_BALL_SEND_INTERVAL)
			_send_serve_ball()
	_paddle_accum += delta
	if _paddle_accum >= PADDLE_SEND_INTERVAL:
		_paddle_accum = fmod(_paddle_accum, PADDLE_SEND_INTERVAL)
		_send_local_paddle()
	if phase != OnlineMatch.Phase.RALLY:
		return
	_segment_age += delta
	if _diag_enabled:
		_diag_rally_timer += delta
		if _diag_rally_timer >= 0.20:
			_diag_rally_timer = 0.0
			_diag("RALLY_TICK", "ball_pos=%s ball_v=%s rally_hits=%d ai_bounces=%d ai_phase=%d ai_plan=%s ai_post=%.2f ai_contact=%.2f %s" % [
				ball.global_position, ball.velocity, ball.rally_hits, ball.ai_bounces_since_hit,
				ai.phase, ai._plan_valid, ai._post_serve_lock, ai._contact_at - ai._time, _bot_state_text()])

	if not _local_authority and _checkpoint_offset.length_squared() > 0.000001:
		var correction := _checkpoint_offset * minf(1.0, delta / 0.10)
		ball.global_position += correction
		_checkpoint_offset -= correction
	if last_hitter_slot == local_slot and ball.visible:
		_ping_ball.record(ball.global_position, int(_segment_age * 1_000_000.0), ball.velocity, ball.spin)
	if _local_authority:
		_ball_accum += delta
		if _ball_accum >= BALL_SEND_INTERVAL:
			_ball_accum = fmod(_ball_accum, BALL_SEND_INTERVAL)
			session.send_ball(OnlineMatch.mirror_vec(ball.global_position),
					OnlineMatch.mirror_vec(ball.velocity),
					OnlineMatch.mirror_vec(ball.spin),
					int(_segment_age * 1_000_000.0), _segment_stroke, _segment_hitter)


func _send_serve_ball() -> void:
	if session == null or not session.connected or ball == null or not ball.visible:
		return
	# The AI serves from a randomized palm anchor. Stream that held position so
	# the human receiver tracks the real anchor rather than a fixed placeholder.
	session.send_ball(OnlineMatch.mirror_vec(ball.global_position), Vector3.ZERO,
			Vector3.ZERO, 0, 0, local_slot)
	if not _serve_snapshot_logged:
		_serve_snapshot_logged = true
		_diag("AI_SERVE_BALL_SENT", "pos=%s %s" % [ball.global_position, _bot_state_text()])


func _send_local_paddle() -> void:
	if ai == null or ai.paddle == null or not ai.paddle.visible:
		session.send_paddle(Transform3D.IDENTITY, Vector3.ZERO, Vector3.ZERO, false)
		return
	session.send_paddle(
			OnlineMatch.mirror_transform(ai.paddle.global_transform),
			OnlineMatch.mirror_vec(ai.paddle.get_network_linear_velocity()),
			OnlineMatch.mirror_vec(ai.paddle.get_network_angular_velocity()),
			true)


func _on_remote_paddle(data: Dictionary) -> void:
	if remote == null or not remote.visible_state:
		return
	if not bool(data.get("valid", false)):
		return
	var pose: Transform3D = data.get("pose", Transform3D.IDENTITY)
	var linear: Vector3 = data.get("linear", Vector3.ZERO)
	var angular: Vector3 = data.get("angular", Vector3.ZERO)
	if not OnlineProtocol.valid_paddle_pose(pose, linear, angular):
		return
	_remote_paddle_packets += 1
	if _remote_paddle_packets == 1 or _remote_paddle_packets % 100 == 0:
		_diag("REMOTE_PADDLE", "count=%d pose=%s linear=%s angular=%s %s" % [
			_remote_paddle_packets, pose, linear, angular, _bot_state_text()])
	# Wire coordinates already place the sender on -X, which is the opponent end
	# relative to AIPlayer on +X.
	remote.apply_pose(pose, linear, angular)


func _on_ai_serve_launched(origin: Vector3, velocity: Vector3, spin: Vector3) -> void:
	if not _started or phase != OnlineMatch.Phase.WAITING_SERVE or server_slot != local_slot:
		return
	ball.set_simulation_enabled(true)
	ball.launch_from(origin, velocity, spin)
	_rally_shot_counter += 1
	ball.rally_hits = _rally_shot_counter
	phase = OnlineMatch.Phase.RALLY
	_local_authority = false
	last_hitter_slot = local_slot
	ball.set_paddles(_no_paddles, false)
	ai.set_rally_active(true)
	if idle_returns:
		ai.set_paused(true)
	_stroke_id = OnlineReliableChannel.advance(_stroke_id)
	_segment_stroke = _stroke_id
	_segment_hitter = local_slot
	_segment_age = 0.0
	_serve_accum = 0.0
	_ball_accum = 0.0
	_checkpoint_offset = Vector3.ZERO
	_ping_ball.clear()
	_ping_ball.record(origin, 0, velocity, spin)
	_diag("AI_SERVE_LAUNCH", "stroke=%d origin=%s vel=%s %s" % [
		_stroke_id, origin, velocity, _bot_state_text()])
	session.send_hit(_stroke_id, Engine.get_physics_frames(),
			OnlineMatch.mirror_vec(origin),
			OnlineMatch.mirror_vec(velocity),
			OnlineMatch.mirror_vec(spin),
			OnlineMatch.mirror_vec(origin),
			Vector3.RIGHT)


func _on_local_hit(paddle, contact: Vector3, _impact_speed: float, normal: Vector3) -> void:
	if paddle != ai.paddle or not _started:
		return
	if phase != OnlineMatch.Phase.RALLY or not _local_authority:
		return
	_rally_shot_counter = maxi(_rally_shot_counter + 1, ball.rally_hits)
	ball.rally_hits = _rally_shot_counter
	_local_authority = false
	last_hitter_slot = local_slot
	ball.set_paddles(_no_paddles, false)
	_stroke_id = OnlineReliableChannel.advance(_stroke_id)
	_segment_stroke = _stroke_id
	_segment_hitter = local_slot
	_segment_age = 0.0
	_serve_accum = 0.0
	_ball_accum = 0.0
	_checkpoint_offset = Vector3.ZERO
	_ping_ball.clear()
	_ping_ball.record(ball.global_position, 0, ball.velocity, ball.spin)
	session.send_hit(_stroke_id, Engine.get_physics_frames(),
			OnlineMatch.mirror_vec(ball.global_position),
			OnlineMatch.mirror_vec(ball.velocity),
			OnlineMatch.mirror_vec(ball.spin),
			OnlineMatch.mirror_vec(contact),
			OnlineMatch.mirror_vec(normal))
	_diag("AI_HIT", "stroke=%d rally_hits=%d %s" % [_stroke_id, ball.rally_hits, _bot_state_text()])


func _on_remote_hit(data: Dictionary) -> void:
	if not _started:
		return
	if phase == OnlineMatch.Phase.POINT or phase == OnlineMatch.Phase.GAME_OVER \
			or phase == OnlineMatch.Phase.PAUSED:
		return
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot:
		return
	if phase != OnlineMatch.Phase.RALLY and phase != OnlineMatch.Phase.WAITING_SERVE:
		return
	var position: Vector3 = data["position"]
	var velocity: Vector3 = data["velocity"]
	var spin: Vector3 = data["spin"]
	if not position.is_finite() or not velocity.is_finite() or not spin.is_finite():
		return
	if absf(position.x) > GameConstants.ROOM_HALF_X + 4.0 \
			or absf(position.z) > GameConstants.ROOM_HALF_Z + 4.0 \
			or position.y < -3.0 or position.y > 6.0:
		return
	if velocity.length() > GameConstants.BALL_MAX_SPEED + 0.5 \
			or spin.length() > GameConstants.BALL_MAX_SPIN + 1.0:
		return
	_ping_ball.clear()
	_checkpoint_offset = Vector3.ZERO
	phase = OnlineMatch.Phase.RALLY
	_local_authority = true
	_ball_accum = 0.0
	_serve_accum = 0.0
	_segment_age = 0.0
	_last_remote_ball_frame = -1
	last_hitter_slot = peer_slot
	_segment_stroke = int(data.get("stroke_id", 0))
	_segment_hitter = peer_slot
	session.send_hit_ack(_segment_stroke)
	ai.serving = false
	ball.set_simulation_enabled(true)
	ball.apply_network_state(position, velocity, spin, true)
	# Preserve strictly monotonic rally_hits across remote strokes so AIPlayer
	# triggers _begin_incoming() on every incoming return.
	_rally_shot_counter += 1
	ball.rally_hits = _rally_shot_counter
	ball.set_paddles(_local_paddles, false)
	ai.set_rally_active(true)
	if idle_returns:
		ai.set_paused(true)
	_diag("HUMAN_HIT", "stroke=%d pos=%s vel=%s %s" % [
		_segment_stroke, position, velocity, _bot_state_text()])


func _on_remote_ball(data: Dictionary) -> void:
	if not _started:
		return
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot != local_slot:
		if int(data.get("slot", peer_slot)) != peer_slot:
			return
		if int(data.get("stroke_id", -1)) != 0:
			return
		var serve_position: Vector3 = data["position"]
		if not OnlineProtocol.valid_ball_state(serve_position, Vector3.ZERO, Vector3.ZERO):
			return
		# The human sender is already on -X in the bot's local frame; the BALL
		# payload is not mirrored again here.
		ball.hold_at(serve_position)
		if not _serve_snapshot_logged:
			_serve_snapshot_logged = true
			_diag("HUMAN_SERVE_BALL", "pos=%s sender=%d %s" % [
				serve_position, int(data.get("slot", -1)), _bot_state_text()])
		return
	if not _started or phase != OnlineMatch.Phase.RALLY or _local_authority:
		return
	if int(data.get("stroke_id", -1)) != _segment_stroke or int(data.get("hitter", -1)) != _segment_hitter:
		return
	var frame := int(data.get("sim_time", 0))
	if frame <= _last_remote_ball_frame:
		return
	var position: Vector3 = data["position"]
	var velocity: Vector3 = data["velocity"]
	var spin: Vector3 = data["spin"]
	if not OnlineProtocol.valid_ball_state(position, velocity, spin):
		return
	_last_remote_ball_frame = frame
	_remote_ball_checkpoints += 1
	if _remote_ball_checkpoints == 1 or _remote_ball_checkpoints % 30 == 0:
		_diag("BALL_CHECKPOINT", "count=%d frame=%d pos=%s vel=%s %s" % [
			_remote_ball_checkpoints, frame, position, velocity, _bot_state_text()])
	var now := int(_segment_age * 1_000_000.0)
	var age := maxi(0, now - frame)
	var predicted := _ping_ball.sample_delayed(now, age)
	_checkpoint_offset = (position - predicted).limit_length(0.5)
	ball.velocity += (velocity - _ping_ball.sample_velocity(now, age)).limit_length(2.0) * 0.25
	ball.spin += (spin - _ping_ball.sample_spin(now, age)) * 0.25


func _retry_ai_serve() -> void:
	# The bot's own toss can miss the bat before the rally starts. Keep the
	# authoritative WAITING_SERVE state from becoming a dead end just like the
	# human serve retry path.
	if phase != OnlineMatch.Phase.WAITING_SERVE or server_slot != local_slot or ai == null:
		return
	_diag("AI_SERVE_RETRY", "%s" % _bot_state_text())
	_serve_accum = 0.0
	_ball_accum = 0.0
	ai.prepare_serve()
	ball.set_simulation_enabled(false)
	ball.set_paddles(_no_paddles, false)
	ball.set_visual_alpha(1.0)
	ball.hold_at(ai.get_serve_anchor())


func _on_local_table_bounce(position: Vector3, speed: float, side: int) -> void:
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_ai_serve()
		return
	if not _local_authority:
		return
	# Wire side convention: -1 = sender's own half (+X for bot), +1 = opponent half (-X).
	session.send_event(OnlineProtocol.BallEvent.TABLE_BOUNCE, -side,
			OnlineMatch.mirror_vec(position), speed)


func _on_local_table_edge(position: Vector3, speed: float, normal: Vector3) -> void:
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_ai_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.TABLE_EDGE, GameConstants.SIDE_PLAYER,
			OnlineMatch.mirror_vec(position), speed, OnlineMatch.mirror_vec(normal))


func _on_local_net(position: Vector3, speed: float) -> void:
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_ai_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.NET, GameConstants.SIDE_PLAYER,
			OnlineMatch.mirror_vec(position), speed)


func _on_local_floor(position: Vector3, speed: float) -> void:
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_ai_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.FLOOR, GameConstants.SIDE_PLAYER,
			OnlineMatch.mirror_vec(position), speed)


func _on_local_left_area(position: Vector3) -> void:
	if phase == OnlineMatch.Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_ai_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.OUT, GameConstants.SIDE_PLAYER,
			OnlineMatch.mirror_vec(position), 0.0)


func _on_remote_event(data: Dictionary) -> void:
	_diag("REMOTE_EVENT", "kind=%d pos=%s speed=%.2f %s" % [
		int(data["kind"]), data["position"], float(data["speed"]), _bot_state_text()])


func _on_peer_left() -> void:
	_diag("PEER_LEFT", _bot_state_text())


func _on_match_state(data: Dictionary) -> void:
	if int(data.get("slot", OnlineProtocol.SERVER_SLOT)) != OnlineProtocol.SERVER_SLOT:
		return
	var match_seq := int(data.get("seq", -1))
	if match_seq >= 0:
		if _last_match_seq >= 0 and not OnlineReliableChannel.newer(match_seq, _last_match_seq):
			return
		_last_match_seq = match_seq
	var new_phase := int(data["phase"])
	if _started and new_phase == phase and new_phase == _server_phase and rally_id == int(data["rally_id"]) \
			and server_slot == int(data["server"]) and reason == int(data["reason"]) \
			and games_to_win == int(data["games_to_win"]) and scores[0] == int(data["scores"][0]) \
			and scores[1] == int(data["scores"][1]) and games[0] == int(data["games"][0]) \
			and games[1] == int(data["games"][1]):
		return
	var previous := _server_phase
	var previous_rally := rally_id
	var predicted_rally := phase == OnlineMatch.Phase.RALLY and last_hitter_slot == local_slot
	var first_start := not _started and new_phase != OnlineMatch.Phase.WAITING
	if first_start:
		_started = true
		_prepare_gameplay()
	_server_phase = new_phase as OnlineMatch.Phase
	phase = _server_phase
	server_slot = int(data["server"])
	var old_score0: int = scores[0]
	var old_score1: int = scores[1]
	var old_game0: int = games[0]
	var old_game1: int = games[1]
	scores[0] = int(data["scores"][0])
	scores[1] = int(data["scores"][1])
	games[0] = int(data["games"][0])
	games[1] = int(data["games"][1])
	if data.has("games_to_win") and not (is_host and _server_phase == OnlineMatch.Phase.WAITING):
		games_to_win = int(data["games_to_win"])
	rally_id = int(data["rally_id"])
	session.rally_id = rally_id
	if phase == OnlineMatch.Phase.WAITING_SERVE and predicted_rally and previous_rally == rally_id:
		phase = OnlineMatch.Phase.RALLY
	reason = int(data.get("reason", 0))
	_diag("MATCH_STATE", "prev=%d new=%d server=%d local=%d rally=%d scores=%s games=%s reason=%d %s" % [
		previous, new_phase, server_slot, local_slot, rally_id, str(scores), str(games),
		reason, _bot_state_text()])
	if first_start:
		match_started.emit(server_slot, games_to_win)
	if phase == OnlineMatch.Phase.POINT or phase == OnlineMatch.Phase.GAME_OVER:
		# Keep the ball flying through the point pause, matching single-player.
		_disable_ball(true)
		ai.reset_for_serve()
		if remote != null:
			remote.set_visible_state(true)
		var scored: bool = scores[0] > old_score0 or scores[1] > old_score1 \
				or games[0] > old_game0 or games[1] > old_game1
		if phase == OnlineMatch.Phase.POINT and previous != OnlineMatch.Phase.POINT and scored:
			point_scored.emit(scores.duplicate(), games.duplicate(), reason)
	elif phase == OnlineMatch.Phase.PAUSED:
		_disable_ball()
		ai.reset_for_serve()
	elif phase == OnlineMatch.Phase.WAITING_SERVE:
		if previous != OnlineMatch.Phase.WAITING_SERVE or previous_rally != rally_id:
			_apply_serve_setup()
	elif phase == OnlineMatch.Phase.WELCOME:
		# A rematch in the same room starts here again; clear the previous
		# result so the next GAME_OVER can emit match_finished.
		var rematch := _finished
		_finished = false
		_prepare_gameplay()
		if rematch:
			match_restarted.emit()
	if idle_returns and phase == OnlineMatch.Phase.RALLY:
		ai.set_paused(true)
	if phase == OnlineMatch.Phase.GAME_OVER and not _finished:
		_finished = true
		match_finished.emit(games[local_slot] > games[peer_slot], scores.duplicate(), games.duplicate())


func _apply_serve_setup() -> void:
	ai.set_paused(false)
	if ai.paddle != null:
		ai.paddle.visible = true
		ai.paddle.collision_enabled = true
	_ping_ball.clear()
	_segment_stroke = 0
	_segment_hitter = -1
	_checkpoint_offset = Vector3.ZERO
	_rally_shot_counter = 0
	_serve_accum = 0.0
	_ball_accum = 0.0
	if remote != null:
		remote.set_visible_state(true)
	_local_authority = false
	ball.set_paddles(_no_paddles, false)
	ball.set_simulation_enabled(false)
	ball.set_visual_alpha(1.0)
	if server_slot == local_slot:
		ai.set_paused(false)
		ai.prepare_serve()
		ball.hold_at(ai.get_serve_anchor())
	else:
		ai.reset_for_serve()
		if idle_returns:
			# Network-harness handicap: keep this bot serving but do not let
			# it return the opponent's ball, so two bot processes can finish a
			# match under injected faults in bounded wall time.
			ai.set_paused(true)
		# The presentation ball appears from the server's first WAITING_SERVE
		# BALL snapshot at its actual palm/toss anchor.
		ball.hide_ball()
	phase = OnlineMatch.Phase.WAITING_SERVE
	_serve_snapshot_logged = false
	_diag("SERVE_SETUP", "server=%d local=%d %s" % [server_slot, local_slot, _bot_state_text()])


func _disable_ball(keep_moving: bool = false) -> void:
	if _ping_ball != null:
		_ping_ball.clear()
	_local_authority = false
	if ball != null:
		ball.set_simulation_enabled(keep_moving)
		ball.set_paddles(_no_paddles, false)
