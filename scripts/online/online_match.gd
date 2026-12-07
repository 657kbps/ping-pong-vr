class_name OnlineMatch
extends Node

signal remote_event(kind: int, position: Vector3, speed: float)
signal visual_contact_audio(kind: int, position: Vector3, speed: float)
signal point_scored(scores: Array, games: Array, reason: int)
signal match_finished(local_won: bool)
signal match_restarted

# Phase values intentionally match OnlineProtocol.Phase. TOSS is not a server phase:
# the local client may be tossing while the authoritative phase remains
# WAITING_SERVE.
enum Phase {
	WAITING,
	WELCOME,
	WAITING_SERVE,
	RALLY,
	POINT,
	GAME_OVER,
	PAUSED,
}

const PADDLE_SEND_INTERVAL := 1.0 / 90.0
const BALL_SEND_INTERVAL := 1.0 / 15.0
# The held/tossed serve ball is small and moves with the palm; 15 Hz made the
# receiver's ball visibly step between snapshots. Only this phase needs the
# higher rate; live rally BALL checkpoints remain at 15 Hz.
const SERVE_BALL_SEND_INTERVAL := 1.0 / 90.0
const MIRROR_ROTATION := PI
# Match notice values mirror MatchController so the net looks the same in
# single-player and online play. Durations follow the relay's phase timers.
const POINT_WIN_COLOR := Color(0.30, 0.95, 0.40)
const POINT_LOSS_COLOR := Color(1.0, 0.60, 0.18)
const SERVE_NOTICE_COLOR := Color.WHITE
const POINT_NOTICE_DURATION := 2.0
const LET_NOTICE_DURATION := 1.5
# The immediate prediction turns fully transparent as soon as the delayed
# PingBall becomes visible, so the hitter never sees two equally bright balls.
const PINGBALL_MAIN_BALL_ALPHA := 0.0
# Presentation audio kind for a point-tail paddle graze; the wire BallEvent
# enum has no paddle kind because paddle hits already travel as reliable HIT.
const CONTACT_PADDLE := 6

var session: OnlineSession
var ball: PingPongBall
var human: HumanPlayer
var remote: RemoteOpponent
var hud: GameHUD

var is_host := false
var local_slot := 0
var peer_slot := 1
var games_to_win := 1
var _requested_wins := 1
var phase := Phase.WAITING
var scores: Array[int] = [0, 0]
var games: Array[int] = [0, 0]
var server_slot := 0
var rally_id := 0
var last_hitter_slot := -1
var reason := 0

var _local_authority := false
var _server_phase := Phase.WAITING
var _started := false
var _finished := false
var _paddle_accum := 0.0
var _ball_accum := 0.0
var _serve_accum := 0.0
var _last_remote_ball_frame := -1
var _remote_checkpoints := 0
var _last_point_winner := -1
var _last_reason := ""
var _last_match_seq := -1
var _ping_ball: PingBallView
var _voice: OnlineVoice
var _stroke_id := 0
var _segment_stroke := 0
var _segment_hitter := -1
var _segment_age := 0.0
var _hit_sent_us := 0
var _hit_ack_delay_us := 0
var _hit_confirmed := false
var _checkpoint_offset := Vector3.ZERO
var _local_paddles: Array = []
var _no_paddles: Array = []
var pingball_mode := 0 # 0 auto, 1 on, 2 off
var voice_enabled := true
var debug_logger: Node = null

# Targeted online diagnostics. Debug builds write to logcat so a device run can
# distinguish a relay/snapshot problem from a presentation-alpha problem.
var _diag_enabled := OnlineSecurity.diag_enabled()
var _diag_last_ping := false
var _serve_snapshot_logged := false
var _serve_ignored_logged := false
var _point_tail_rebased := false
# True while the immediate prediction is faded out behind PingBall. Any path
# that hides PingBall must snap the main ball back in the same frame.
var _main_ball_hidden := false
var _rematch_requested := false


func setup(session_ref: OnlineSession, ball_ref: PingPongBall, human_ref: HumanPlayer,
		remote_ref: RemoteOpponent, hud_ref: GameHUD, host: bool, slot: int,
		wins: int) -> void:
	session = session_ref
	ball = ball_ref
	human = human_ref
	remote = remote_ref
	hud = hud_ref
	is_host = host
	local_slot = slot
	peer_slot = 1 - slot
	_local_paddles.append(human.paddle)
	games_to_win = wins if wins in [1, 3, 4] else 1
	_requested_wins = games_to_win
	session.paddle_received.connect(_on_remote_paddle)
	session.hit_received.connect(_on_remote_hit)
	session.hit_acknowledged.connect(_on_hit_acknowledged)
	session.reconnecting.connect(_on_reconnecting)
	session.ball_received.connect(_on_remote_ball)
	session.event_received.connect(_on_remote_event)
	session.match_received.connect(_on_match_state)
	session.peer_left.connect(_on_peer_left)
	ball.paddle_hit.connect(_on_local_hit)
	ball.table_bounced.connect(_on_local_table_bounce)
	ball.table_edge_touched.connect(_on_local_table_edge)
	ball.net_touched.connect(_on_local_net)
	ball.floor_bounced.connect(_on_local_floor)
	ball.left_play_area.connect(_on_local_left_area)
	human.serve_ball_released.connect(_on_local_serve_released)
	_ping_ball = PingBallView.new()
	_ping_ball.name = "PingBall"
	_ping_ball.debug_logger = debug_logger
	_ping_ball.audio_contact_due.connect(_on_visual_contact_due)
	add_child(_ping_ball)
	_voice = OnlineVoice.new()
	_voice.name = "Voice"
	add_child(_voice)
	_voice.enabled = voice_enabled
	_voice.debug_logger = debug_logger
	_voice.setup(session)
	remote.debug_logger = debug_logger
	remote.set_visible_state(false)
	_serve_snapshot_logged = false
	_serve_ignored_logged = false
	_main_ball_hidden = false
	_rematch_requested = false
	_diag("SETUP", "host=%s local_slot=%d peer_slot=%d wins=%d pingball_mode=%d voice=%s %s" % [
		host, local_slot, peer_slot, games_to_win, pingball_mode, voice_enabled, _ball_state_text()])
	_update_hud()
	_update_status()


func set_local_slot(slot: int) -> void:
	local_slot = slot
	peer_slot = 1 - slot
	_update_hud()


func send_ready() -> void:
	# READY is also the lobby/reconnect handshake. After a finished match it
	# must never be sent implicitly: a reconnecting peer would otherwise pull
	# both players into an unwanted rematch. Only the explicit menu action may
	# start a new match.
	if phase == Phase.GAME_OVER:
		return
	if session != null and session.connected:
		session.send_ready(_requested_wins if is_host else games_to_win)


func request_rematch() -> bool:
	if not _started or phase != Phase.GAME_OVER:
		return false
	if session == null or not session.connected or not session.peer_connected:
		return false
	session.send_ready(_requested_wins if is_host else games_to_win)
	_rematch_requested = true
	_diag("REMATCH_REQUEST", "wins=%d %s" % [games_to_win, _ball_state_text()])
	return true


func is_rematch_requested() -> bool:
	return _rematch_requested


func set_voice_muted(value: bool) -> void:
	_diag("VOICE_MUTED", "value=%s voice_enabled=%s" % [value, voice_enabled])
	if _voice != null:
		_voice.set_muted(value)


func _prepare_gameplay() -> void:
	human.set_gameplay_visible(true)
	human.set_paused(false)
	human.cancel_serve_hold()
	human.set_serve_ball_available(false)
	remote.set_visible_state(true)
	remote.set_paused(false)
	ball.set_paddles(_no_paddles, false)
	ball.set_simulation_enabled(false)
	ball.hide_ball()
	_restore_main_ball_visibility()
	_ping_ball.clear()
	_point_tail_rebased = false
	_serve_accum = 0.0
	_ball_accum = 0.0
	human.block_serve_until_release()
	if hud != null:
		# Drop the lobby/connection notice exactly like a single-player match
		# start; serve and rally states are remembered but not shown on the net.
		hud.clear_notice()
	_update_hud()


func _process(_delta: float) -> void:
	if _ping_ball == null or session == null:
		return
	var ping_visible := false
	if phase == Phase.RALLY and last_hitter_slot == local_slot:
		var delay_us := maxi(int(session.rtt_ms * 1000.0), _hit_ack_delay_us)
		_ping_ball.enabled = _hit_confirmed and (pingball_mode == 1 or (pingball_mode == 0 and delay_us >= 60_000))
		_ping_ball.update_delayed(int(_segment_age * 1_000_000.0), delay_us)
		ping_visible = _ping_ball.visible and _ping_ball.has_samples()
	elif phase == Phase.POINT or phase == Phase.GAME_OVER:
		# A point is already locked. Keep the ball visible and hittable like
		# single-player: if the delayed PingBall was on screen, rebase the live
		# main ball to the last displayed sample before hiding the presentation
		# copy. This avoids both the invisible-ball collision gap and a visual
		# snap from the delayed position to the predicted position.
		if ball != null and ball.active and not _point_tail_rebased and last_hitter_slot == local_slot \
				and _ping_ball.visible and _ping_ball.has_samples():
			var now_us := int(_segment_age * 1_000_000.0)
			var point_delay_us := maxi(int(session.rtt_ms * 1000.0), _hit_ack_delay_us)
			var visual_position := _ping_ball.sample_delayed(now_us, point_delay_us)
			var visual_velocity := _ping_ball.sample_velocity(now_us, point_delay_us)
			var visual_spin := _ping_ball.sample_spin(now_us, point_delay_us)
			if visual_position.is_finite() and visual_velocity.is_finite() and visual_spin.is_finite():
				ball.apply_network_state(visual_position, visual_velocity, visual_spin, true)
				ball.set_paddles(_local_paddles, false)
				_diag("POINT_TAIL_REBASE", "pos=%s vel=%s %s" % [
					visual_position, visual_velocity, _ball_state_text()])
			_ping_ball.clear()
			_point_tail_rebased = true
		# A finished point never keeps the presentation copy on screen. When
		# the rebase above ran, the live main ball now represents the same
		# flight; otherwise the main ball is the only visible copy anyway.
		if _ping_ball.visible:
			# Contact sounds queued against the delayed ball must not outlive
			# the presentation copy. The main ball has just been rebased, so
			# play them now instead of silently clearing the ring.
			_ping_ball.flush_audio_contacts()
		_ping_ball.visible = false
	else:
		_ping_ball.visible = false
	if ball != null:
		if ping_visible:
			# Fade the immediate prediction out behind the delayed PingBall.
			if not _main_ball_hidden:
				_main_ball_hidden = true
				ball.set_visual_alpha(PINGBALL_MAIN_BALL_ALPHA)
		elif _main_ball_hidden:
			# PingBall was hidden by the point result, a remote return, a
			# serve setup or a transient empty sample window. Snap the main
			# ball back instead of fading in over 0.3 s, which looked like the
			# ball had disappeared for a moment.
			_main_ball_hidden = false
			ball.set_visual_alpha(1.0, true)
	if ping_visible != _diag_last_ping:
		_diag_last_ping = ping_visible
		_diag("PING_VISIBLE", "%s ping_visible=%s alpha=%.2f main_hidden=%s" % [_ball_state_text(),
			ping_visible, ball.get_visual_alpha() if ball != null else -1.0, _main_ball_hidden])


func _restore_main_ball_visibility() -> void:
	_main_ball_hidden = false
	if ball != null:
		ball.set_visual_alpha(1.0, true)


func _diag(tag: String, detail: String) -> void:
	if not _diag_enabled:
		return
	print("ONLINE_DIAG ", tag, " | ", detail)
	if debug_logger != null and debug_logger.has_method("log_external"):
		debug_logger.log_external("ONLINE_" + tag, detail)


func _ball_state_text() -> String:
	if ball == null:
		return "ball=null"
	return "phase=%d server=%d local=%d ball_visible=%s held=%s active=%s alpha=%.2f ping_mode=%d ping_visible=%s ping_samples=%d ping_pos=%s authority=%s" % [
		phase, server_slot, local_slot, ball.visible, ball.held, ball.active,
		ball.get_visual_alpha(), pingball_mode, _ping_ball.visible if _ping_ball != null else false,
		_ping_ball.get_sample_count() if _ping_ball != null else 0,
		_ping_ball.get_visual_position() if _ping_ball != null else Vector3.ZERO,
		_local_authority]


func _physics_process(delta: float) -> void:
	if not _started or phase == Phase.PAUSED or not session.connected:
		return
	_paddle_accum += delta
	if _paddle_accum >= PADDLE_SEND_INTERVAL:
		_paddle_accum = fmod(_paddle_accum, PADDLE_SEND_INTERVAL)
		_send_local_paddle()
	if phase == Phase.WAITING_SERVE and server_slot == local_slot:
		_serve_accum += delta
		if _serve_accum >= SERVE_BALL_SEND_INTERVAL:
			_serve_accum = fmod(_serve_accum, SERVE_BALL_SEND_INTERVAL)
			_send_serve_ball()
	# POINT/GAME_OVER keep the point-ending ball flying. The PingBall history
	# must keep growing while the result banner is visible; otherwise the
	# delayed copy freezes at its last pre-result sample and looks like a
	# stopped ball. The immediate main ball is still simulated here.
	if phase == Phase.POINT or phase == Phase.GAME_OVER:
		if last_hitter_slot == local_slot and _ping_ball != null and _ping_ball.has_samples():
			_segment_age += delta
			if ball != null and ball.visible:
				_ping_ball.record(ball.global_position,
						int(_segment_age * 1_000_000.0), ball.velocity, ball.spin)
		return
	if phase != Phase.RALLY:
		return
	_segment_age += delta
	if not _local_authority and _checkpoint_offset.length_squared() > 0.000001:
		var correction := _checkpoint_offset * minf(1.0, delta / 0.10)
		ball.global_position += correction
		_checkpoint_offset -= correction
	# Keep a trajectory history even when the view is disabled. Checkpoints
	# compare states at the same segment age, never rewind the immediate ball.
	if last_hitter_slot == local_slot and ball.visible:
		_ping_ball.record(ball.global_position, int(_segment_age * 1_000_000.0), ball.velocity, ball.spin)
	if _local_authority:
		_ball_accum += delta
		if _ball_accum >= BALL_SEND_INTERVAL:
			_ball_accum = fmod(_ball_accum, BALL_SEND_INTERVAL)
			session.send_ball(ball.global_position, ball.velocity, ball.spin,
					int(_segment_age * 1_000_000.0), _segment_stroke, _segment_hitter)


func _send_local_paddle() -> void:
	if human == null or human.paddle == null or not human.paddle.visible:
		session.send_paddle(Transform3D.IDENTITY, Vector3.ZERO, Vector3.ZERO, false)
		return

	var pose := human.paddle.global_transform
	var linear: Vector3 = human.paddle.get_network_linear_velocity()
	var angular: Vector3 = human.paddle.get_network_angular_velocity()
	session.send_paddle(pose, linear, angular, true)


func _send_serve_ball() -> void:
	if session == null or not session.connected or ball == null or not ball.visible:
		return
	# While the local player owns the serve, the opponent has no local physics
	# state for the held/tossed ball. Send its position at the serve cadence
	# (90 Hz) so the remote proxy follows the actual palm/toss smoothly.
	session.send_ball(ball.global_position, Vector3.ZERO, Vector3.ZERO, 0, 0, local_slot)
	if not _serve_snapshot_logged:
		_serve_snapshot_logged = true
		_diag("LOCAL_SERVE_BALL", "pos=%s %s" % [ball.global_position, _ball_state_text()])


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
	remote.apply_pose(_mirror_transform(pose), _mirror_vec(linear), _mirror_vec(angular))


func _on_local_serve_released(_velocity: Vector3, _spin: Vector3) -> void:
	if not _started or server_slot != local_slot or phase != Phase.WAITING_SERVE:
		return
	ball.set_simulation_enabled(true)
	ball.set_paddles(_local_paddles, false)
	_restore_main_ball_visibility()
	if hud != null:
		hud.clear_notice()
		hud.set_status("SERVE", I18n.t("online.hit_before_bounce"), Color(0.55, 0.9, 1.0))


func _on_local_hit(paddle, contact: Vector3, _impact_speed: float, normal: Vector3) -> void:
	if paddle != human.paddle or not _started:
		return
	if phase != Phase.WAITING_SERVE and phase != Phase.RALLY:
		return
	if phase == Phase.WAITING_SERVE and server_slot != local_slot:
		return
	if phase == Phase.RALLY and not _local_authority:
		return
	phase = Phase.RALLY
	_local_authority = false
	last_hitter_slot = local_slot
	ball.set_paddles(_no_paddles, false)
	human.set_serve_ball_available(false)
	_stroke_id = OnlineReliableChannel.advance(_stroke_id)
	_segment_stroke = _stroke_id
	_segment_hitter = local_slot
	_segment_age = 0.0
	_serve_accum = 0.0
	_ball_accum = 0.0
	_checkpoint_offset = Vector3.ZERO
	_hit_sent_us = Time.get_ticks_usec()
	_hit_ack_delay_us = 0
	_hit_confirmed = false
	_ping_ball.clear()
	_restore_main_ball_visibility()
	_ping_ball.record(ball.global_position, 0, ball.velocity, ball.spin)
	session.send_hit(_stroke_id, Engine.get_physics_frames(),
			ball.global_position, ball.velocity, ball.spin, contact, normal)
	_diag("LOCAL_HIT", "stroke=%d %s" % [_stroke_id, _ball_state_text()])
	_update_status()


func _on_remote_hit(data: Dictionary) -> void:
	if not _started:
		return
	if int(data.get("slot", peer_slot)) == local_slot:
		return
	if phase == Phase.POINT or phase == Phase.GAME_OVER or phase == Phase.PAUSED:
		return
	# A HIT for the current rally may arrive before its MATCH snapshot. Accept
	# it only while the peer owns the serve; otherwise a delayed packet could
	# override the local server's WAITING_SERVE setup.
	if phase == Phase.WAITING_SERVE and server_slot == local_slot:
		return
	if phase != Phase.RALLY and phase != Phase.WAITING_SERVE:
		return
	var hit_position: Vector3 = data.get("position", Vector3.ZERO)
	var hit_velocity: Vector3 = data.get("velocity", Vector3.ZERO)
	var hit_spin: Vector3 = data.get("spin", Vector3.ZERO)
	if not OnlineProtocol.valid_ball_state(hit_position, hit_velocity, hit_spin):
		return
	ball.apply_network_state(_mirror_vec(hit_position), _mirror_vec(hit_velocity),
			_mirror_vec(hit_spin), true)
	# The remote HIT is now the authoritative visible copy; a delayed PingBall
	# from the previous local stroke must not keep the main ball invisible.
	_restore_main_ball_visibility()
	ball.set_paddles(_local_paddles, false)
	_diag("REMOTE_HIT", "stroke=%d %s" % [int(data.get("stroke_id", -1)), _ball_state_text()])
	_local_authority = true
	last_hitter_slot = peer_slot
	phase = Phase.RALLY
	_last_remote_ball_frame = -1
	_segment_stroke = int(data.get("stroke_id", 0))
	_segment_hitter = peer_slot
	_segment_age = 0.0
	_serve_accum = 0.0
	_ball_accum = 0.0
	_checkpoint_offset = Vector3.ZERO
	_hit_confirmed = false
	_ping_ball.clear()
	session.send_hit_ack(_segment_stroke)
	_update_status()


func _on_hit_acknowledged(stroke_id: int) -> void:
	if phase != Phase.RALLY or last_hitter_slot != local_slot or stroke_id != _segment_stroke:
		return
	_hit_confirmed = true
	_hit_ack_delay_us = Time.get_ticks_usec() - _hit_sent_us
	_diag("HIT_ACK", "stroke=%d ack_delay_us=%d %s" % [
		stroke_id, _hit_ack_delay_us, _ball_state_text()])


func _on_reconnecting(_attempt: int) -> void:
	if phase == Phase.GAME_OVER or _server_phase == Phase.GAME_OVER:
		# The result is final. Turning this into PAUSED would make the
		# reconnected handler send READY and could start an unintended rematch.
		return
	phase = Phase.PAUSED
	_disable_ball()
	human.set_serve_ball_available(false)
	human.cancel_serve_hold()
	_ping_ball.clear()
	set_voice_muted(true)


func _on_remote_ball(data: Dictionary) -> void:
	if not _started:
		return
	# The serving peer streams its held/tossed ball position in the same BALL
	# message. Keep the receiver's presentation ball on that exact anchor so it
	# does not jump from a fixed placeholder to the serve origin at HIT time.
	if phase == Phase.WAITING_SERVE and server_slot != local_slot:
		if int(data.get("slot", peer_slot)) != peer_slot:
			if not _serve_ignored_logged:
				_serve_ignored_logged = true
				_diag("REMOTE_SERVE_IGNORED", "wrong_slot=%d expected=%d %s" % [
					int(data.get("slot", -1)), peer_slot, _ball_state_text()])
			return
		if int(data.get("stroke_id", -1)) != 0:
			if not _serve_ignored_logged:
				_serve_ignored_logged = true
				_diag("REMOTE_SERVE_IGNORED", "wrong_stroke=%d %s" % [
					int(data.get("stroke_id", -1)), _ball_state_text()])
			return
		var serve_position := _mirror_vec(data["position"])
		if not OnlineProtocol.valid_ball_state(serve_position, Vector3.ZERO, Vector3.ZERO):
			return
		ball.hold_at_smoothed(serve_position)
		_main_ball_hidden = false
		if not _serve_snapshot_logged:
			_serve_snapshot_logged = true
			_diag("REMOTE_SERVE_BALL", "pos=%s sender=%d %s" % [
				serve_position, int(data.get("slot", -1)), _ball_state_text()])
		return
	if _local_authority or phase != Phase.RALLY or int(data.get("slot", peer_slot)) != peer_slot:
		return
	if int(data.get("stroke_id", -1)) != _segment_stroke or int(data.get("hitter", -1)) != _segment_hitter:
		return
	var frame := int(data.get("sim_time", 0))
	if frame <= _last_remote_ball_frame:
		return
	var position := _mirror_vec(data["position"])
	var velocity := _mirror_vec(data["velocity"])
	var spin := _mirror_vec(data["spin"])
	if not OnlineProtocol.valid_ball_state(position, velocity, spin):
		return
	_last_remote_ball_frame = frame
	_remote_checkpoints += 1
	var now := int(_segment_age * 1_000_000.0)
	# The receiver started this segment after a one-way network delay. Compare
	# its checkpoint with our saved prediction at that age, not our current
	# position. Keep local 180 Hz prediction running between 15 Hz snapshots.
	var age := maxi(0, now - frame)
	var predicted := _ping_ball.sample_delayed(now, age)
	_checkpoint_offset = (position - predicted).limit_length(0.5)
	ball.velocity += (velocity - _ping_ball.sample_velocity(now, age)).limit_length(2.0) * 0.25
	ball.spin += (spin - _ping_ball.sample_spin(now, age)) * 0.25
	if _remote_checkpoints == 1 or _remote_checkpoints % 60 == 0:
		_diag("CHECKPOINT", "count=%d frame=%d age_us=%d raw_pos=%s correction=%s %s" % [
			_remote_checkpoints, frame, age, position, _checkpoint_offset, _ball_state_text()])


func _on_local_table_bounce(position: Vector3, speed: float, side: int) -> void:
	if phase == Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_local_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.TABLE_BOUNCE, side, position, speed)


func _on_local_table_edge(position: Vector3, speed: float, normal: Vector3) -> void:
	if phase == Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_local_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.TABLE_EDGE, GameConstants.SIDE_AI,
			position, speed, normal)


func _on_local_net(position: Vector3, speed: float) -> void:
	if phase == Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_local_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.NET, GameConstants.SIDE_AI, position, speed)


func _on_local_floor(position: Vector3, speed: float) -> void:
	if phase == Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_local_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.FLOOR, GameConstants.SIDE_AI, position, speed)


func _on_local_left_area(position: Vector3) -> void:
	if phase == Phase.WAITING_SERVE and server_slot == local_slot:
		_retry_local_serve()
		return
	if not _local_authority:
		return
	session.send_event(OnlineProtocol.BallEvent.OUT, GameConstants.SIDE_AI, position, 0.0)


func _on_remote_event(data: Dictionary) -> void:
	var kind := int(data["kind"])
	var position := _mirror_vec(data["position"])
	var speed := float(data["speed"])
	# At the end of a rally the visible ball is the locally rebased main ball.
	# A remote event describes the same flight at a different point in its
	# network history; playing it immediately is the "sound from the hidden
	# ball" mismatch. Local contacts drive the point-tail audio instead.
	if phase == Phase.POINT or phase == Phase.GAME_OVER:
		_diag("REMOTE_EVENT_SUPPRESSED", "kind=%d pos=%s speed=%.2f %s" % [
			kind, position, speed, _ball_state_text()])
		return
	_diag("REMOTE_EVENT", "kind=%d pos=%s speed=%.2f %s" % [kind, position, speed, _ball_state_text()])
	remote_event.emit(kind, position, speed)


func _retry_local_serve() -> void:
	# A toss that hits the table/net or falls to the floor before the paddle
	# contact must return to the free hand. Otherwise WAITING_SERVE has no
	# phase timer and the match cannot advance.
	if phase != Phase.WAITING_SERVE or server_slot != local_slot or ball == null or human == null:
		return
	_diag("SERVE_RETRY", "%s" % _ball_state_text())
	_serve_accum = 0.0
	_ball_accum = 0.0
	ball.set_simulation_enabled(false)
	ball.set_paddles(_no_paddles, false)
	_ping_ball.clear()
	_restore_main_ball_visibility()
	human.set_serve_ball_available(false)
	human.cancel_serve_hold()
	human.set_serve_ball_available(true)
	if hud != null:
		hud.clear_notice()
		hud.set_status("SERVE AGAIN", I18n.t("online.serve_not_hit"), SERVE_NOTICE_COLOR)


func should_play_local_contact_audio() -> bool:
	# Contact audio follows the locally simulated point-ending ball after the
	# score has been decided; authority has already been released by then.
	return _started and (_local_authority or phase == Phase.POINT or phase == Phase.GAME_OVER
			or (phase == Phase.WAITING_SERVE and server_slot == local_slot))


func should_defer_local_contact_audio() -> bool:
	# PingBall is the visible copy at the end of a rally. The immediate ball is
	# still simulated (and may bounce on the floor), but its sound must wait for
	# the delayed visual ball to reach the same contact point.
	return _ping_ball != null and _ping_ball.visible and _ping_ball.has_samples() \
			and (phase == Phase.POINT or phase == Phase.GAME_OVER)


func defer_local_contact_audio(kind: int, world_position: Vector3, speed: float) -> bool:
	if not should_defer_local_contact_audio():
		return false
	_ping_ball.queue_audio_contact(kind, world_position, speed, int(_segment_age * 1_000_000.0))
	_diag("CONTACT_AUDIO_DEFER", "kind=%d pos=%s speed=%.2f visual_delay_us=%d %s" % [
		kind, world_position, speed, int(session.rtt_ms * 1000.0) if session != null else 0,
		_ball_state_text()])
	return true


func _on_visual_contact_due(kind: int, world_position: Vector3, speed: float) -> void:
	_diag("VISUAL_CONTACT_AUDIO", "kind=%d pos=%s speed=%.2f %s" % [
		kind, world_position, speed, _ball_state_text()])
	visual_contact_audio.emit(kind, world_position, speed)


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
			and scores[1] == int(data["scores"][1]) and games[0] == int(data["games"][0]) and games[1] == int(data["games"][1]):
		return
	var previous := _server_phase
	var previous_rally := rally_id
	var predicted_rally := phase == Phase.RALLY and last_hitter_slot == local_slot
	# WAITING is the lobby state. The server broadcasts it as soon as the room is
	# created, before both players are present; starting gameplay here would show
	# the remote paddle and replace the lobby's room-code status.
	if not _started and new_phase != Phase.WAITING:
		_started = true
		_prepare_gameplay()
	var old_score0 := scores[0]
	var old_score1 := scores[1]
	var old_game0 := games[0]
	var old_game1 := games[1]
	_server_phase = new_phase as Phase
	phase = _server_phase
	server_slot = int(data["server"])
	scores[0] = int(data["scores"][0])
	scores[1] = int(data["scores"][1])
	games[0] = int(data["games"][0])
	games[1] = int(data["games"][1])
	if data.has("games_to_win") and not (is_host and _server_phase == Phase.WAITING):
		games_to_win = int(data["games_to_win"])
	rally_id = int(data["rally_id"])
	session.rally_id = rally_id
	if phase == Phase.WAITING_SERVE and predicted_rally and previous_rally == rally_id:
		phase = Phase.RALLY
	reason = int(data.get("reason", 0))
	_last_reason = _reason_text(reason)
	_diag("MATCH_STATE", "prev=%d new=%d server=%d local=%d rally=%d scores=%s games=%s reason=%d %s" % [
		previous, new_phase, server_slot, local_slot, rally_id, str(scores), str(games),
		reason, _ball_state_text()])
	if phase == Phase.POINT or phase == Phase.GAME_OVER:
		_point_tail_rebased = false
		if phase == Phase.POINT:
			if games[0] > old_game0 or scores[0] > old_score0:
				_last_point_winner = 0
			elif games[1] > old_game1 or scores[1] > old_score1:
				_last_point_winner = 1
			elif reason == OnlineProtocol.Reason.LET_NET \
					or reason == OnlineProtocol.Reason.RALLY_TIMEOUT:
				_last_point_winner = -2
			else:
				_last_point_winner = -1
			if _last_point_winner >= 0:
				point_scored.emit(scores.duplicate(), games.duplicate(), reason)
		# Match single-player: the ball keeps flying through the point pause.
		# Only the new-serve setup is allowed to stop and reposition it.
		_disable_ball(true)
		human.set_serve_ball_available(false)
		human.cancel_serve_hold()
		remote.set_visible_state(true)
	elif phase == Phase.PAUSED:
		_disable_ball()
		human.set_serve_ball_available(false)
		human.cancel_serve_hold()
	elif phase == Phase.WAITING_SERVE:
		if previous != Phase.WAITING_SERVE or previous_rally != rally_id:
			_apply_serve_setup()
	elif phase == Phase.WELCOME:
		# WELCOME also starts a rematch in the same room. Clear the previous
		# result so the second match can emit its own finish sound/event.
		var rematch := _finished
		_finished = false
		_rematch_requested = false
		_last_point_winner = -1
		_last_reason = ""
		_prepare_gameplay()
		if rematch:
			match_restarted.emit()
	elif phase == Phase.RALLY:
		# HIT normally precedes MATCH; do not reset an already-authoritative ball.
		pass
	if phase == Phase.GAME_OVER and not _finished:
		_finished = true
		match_finished.emit(games[local_slot] > games[peer_slot])
	_update_hud()
	if _started and phase != Phase.WAITING:
		_update_status()


func _apply_serve_setup() -> void:
	if hud != null:
		# A new serve starts a fresh net state; do not let a point/LET notice
		# spill into the next rally.
		hud.clear_notice()
	human.set_gameplay_visible(true)
	human.set_paused(false)
	human.cancel_serve_hold()
	set_voice_muted(false)
	_ping_ball.clear()
	_point_tail_rebased = false
	_segment_stroke = 0
	_segment_hitter = -1
	_checkpoint_offset = Vector3.ZERO
	_serve_accum = 0.0
	_ball_accum = 0.0
	remote.set_visible_state(true)
	ball.set_simulation_enabled(server_slot == local_slot)
	ball.set_paddles(_no_paddles, false)
	_restore_main_ball_visibility()
	_local_authority = false
	if server_slot == local_slot:
		ball.set_paddles(_local_paddles, false)
		human.set_serve_ball_available(true)
	else:
		human.set_serve_ball_available(false)
		human.cancel_serve_hold()
		# The receiver's presentation ball appears from the server's first
		# WAITING_SERVE BALL snapshot (actual palm/toss anchor).
		ball.hide_ball()
	phase = Phase.WAITING_SERVE
	_serve_snapshot_logged = false
	_serve_ignored_logged = false
	_diag("SERVE_SETUP", "server=%d local=%d %s" % [server_slot, local_slot, _ball_state_text()])


func _disable_ball(keep_moving: bool = false) -> void:
	var before := _ball_state_text()
	if _ping_ball != null and not keep_moving:
		_ping_ball.clear()
	_local_authority = false
	if ball != null:
		# Match single-player after a point: the ball keeps flying and the local
		# paddle remains a collider so the player can rally it freely. The point
		# is already locked: _on_local_hit ignores POINT/GAME_OVER, and no BALL
		# packets are sent while _local_authority is false. Only pause/peer-loss
		# paths clear the collider.
		ball.set_simulation_enabled(keep_moving)
		ball.set_paddles(_local_paddles if keep_moving else _no_paddles, false)
	if not keep_moving:
		# Pause/peer-loss hides the delayed copy; the frozen main ball must stay
		# visible instead of inheriting the faded-out prediction alpha.
		_restore_main_ball_visibility()
	_diag("DISABLE_BALL", "keep_moving=%s paddles=%d before={%s} after={%s}" % [
		keep_moving, ball.paddles.size() if ball != null else 0, before, _ball_state_text()])


func _on_peer_left() -> void:
	if not _started or phase == Phase.GAME_OVER:
		return
	# Connection status is owned by main.gd, which also receives the grace
	# timeout and keeps the reconnect countdown visible. Only stop local ball
	# prediction here; the authoritative PAUSED snapshot follows.
	_disable_ball()


func _update_hud() -> void:
	if hud == null:
		return
	hud.set_score_visible(true)
	hud.set_score(scores[local_slot], scores[peer_slot],
			0 if server_slot == local_slot else 1, "ONLINE")
	hud.set_match_score(games[local_slot], games[peer_slot], games_to_win)


func _update_status() -> void:
	if hud == null:
		return
	# Match single-player: ordinary serve/rally states are only remembered by
	# set_status(); the net shows only settled scoring/LET/final results via
	# show_reason(). This also keeps online wording and colours identical.
	match phase:
		Phase.WAITING:
			hud.set_status(I18n.t("online.waiting_start"), I18n.t("online.waiting_both_start"), Color(0.75, 0.9, 1.0))
		Phase.WELCOME:
			hud.set_status(I18n.t("online.ready_title"), I18n.t("online.match_starting"), Color(0.75, 0.9, 1.0))
		Phase.WAITING_SERVE:
			if server_slot == local_slot:
				hud.set_status(I18n.t("online.your_serve"), I18n.t("online.serve_hint"), Color(0.45, 0.9, 1.0))
			else:
				hud.set_status(I18n.t("online.opponent_serve"), I18n.t("online.receive_hint"), Color(1.0, 0.62, 0.25))
		Phase.RALLY:
			hud.set_status(I18n.t("online.rally_title"), I18n.t("online.rally_hint"), Color(0.82, 0.92, 1.0))
		Phase.POINT:
			if _last_point_winner == -2:
				# LET: white reason only, same as MatchController._call_let().
				hud.set_status("LET", _last_reason, SERVE_NOTICE_COLOR)
				hud.show_reason(_last_reason, LET_NOTICE_DURATION, SERVE_NOTICE_COLOR)
			else:
				var local_scored := _last_point_winner == local_slot
				var color := POINT_WIN_COLOR if local_scored else POINT_LOSS_COLOR
				var message := I18n.t("notice.point_won") if local_scored else _last_reason
				if message.is_empty():
					message = I18n.t("notice.point_lost")
				hud.set_status(I18n.t("notice.point_won") if local_scored else I18n.t("notice.point_lost"), _last_reason, color)
				hud.show_reason(message, POINT_NOTICE_DURATION, color)
		Phase.GAME_OVER:
			var local_won := games[local_slot] > games[peer_slot]
			var color := POINT_WIN_COLOR if local_won else POINT_LOSS_COLOR
			var result_title := I18n.t("notice.match_won") if local_won else I18n.t("notice.match_lost")
			hud.set_status(result_title,
					"%d : %d" % [games[local_slot], games[peer_slot]], color)
			hud.show_reason(result_title, 0.0, color)
			hud.set_sub_status(I18n.t("online.game_over_hint"))
		Phase.PAUSED:
			# Pauses only exist for disconnect/reconnect, whose countdown and
			# "reconnected" messages are owned by main.gd. Never replace them
			# with a generic status from periodic MATCH snapshots.
			return


func _reason_text(code: int) -> String:
	match code:
		OnlineProtocol.Reason.ILLEGAL_SERVE:
			return I18n.t("notice.illegal_serve")
		OnlineProtocol.Reason.SERVE_FAULT:
			return I18n.t("notice.serve_fault")
		OnlineProtocol.Reason.OWN_SIDE:
			return I18n.t("notice.return_fault")
		OnlineProtocol.Reason.DOUBLE_BOUNCE:
			return I18n.t("notice.double_bounce")
		OnlineProtocol.Reason.EDGE_OUT:
			return I18n.t("notice.out")
		OnlineProtocol.Reason.RECEIVER_MISS:
			return I18n.t("notice.missed_serve")
		OnlineProtocol.Reason.BALL_OUT:
			return I18n.t("notice.out")
		OnlineProtocol.Reason.LET_NET:
			return I18n.t("notice.net_serve")
		OnlineProtocol.Reason.RALLY_TIMEOUT:
			return I18n.t("notice.rally_timeout")
		OnlineProtocol.Reason.RECONNECT:
			return I18n.t("notice.reconnected_resume")
		OnlineProtocol.Reason.FORFEIT:
			return I18n.t("notice.opponent_forfeit")
		OnlineProtocol.Reason.DOUBLE_HIT:
			return I18n.t("notice.double_hit")
		OnlineProtocol.Reason.VOLLEY:
			return I18n.t("notice.volley")
		_:
			return ""


static func mirror_vec(value: Vector3) -> Vector3:
	return Vector3(-value.x, value.y, -value.z)


static func mirror_transform(value: Transform3D) -> Transform3D:
	var rotation := Basis(Vector3.UP, MIRROR_ROTATION)
	return Transform3D(rotation * value.basis,
			Vector3(-value.origin.x, value.origin.y, -value.origin.z))


static func _mirror_vec(value: Vector3) -> Vector3:
	return mirror_vec(value)


static func _mirror_transform(value: Transform3D) -> Transform3D:
	return mirror_transform(value)
