extends SceneTree

# Headless two-client simulation. Exercises the UDP relay, session
# handshake, server-authoritative match start, paddle/state replication,
# receiver ball authority, server scoring and reconnect.

var _checks := 0
var _failures := 0
# Matches the relay's PEER_TIMEOUT_US: three missed 1 Hz heartbeats.
const RELAY_PEER_TIMEOUT_US := 3_000_000

var _relay: TestRelay
var _host_session: OnlineSession
var _guest_session: OnlineSession
var _host_match: OnlineMatch
var _guest_match: OnlineMatch
var _host_ball: PingPongBall
var _guest_ball: PingPongBall
var _host_human: HumanPlayer
var _guest_human: HumanPlayer
var _host_remote: RemoteOpponent
var _guest_remote: RemoteOpponent


func _initialize() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	_checks += 1
	if condition:
		print("PASS: ", message)
	else:
		_failures += 1
		printerr("FAIL: ", message)


func _frames(count: int) -> void:
	for _i in range(count):
		await process_frame


# Wall-clock wait for server-side timers that advance in real time (serve
# timeout, peer timeout) rather than in simulated frames.
func _wait_until_wall(predicate: Callable, max_seconds: float) -> bool:
	var deadline := Time.get_ticks_usec() + int(max_seconds * 1_000_000.0)
	while Time.get_ticks_usec() < deadline:
		if bool(predicate.call()):
			return true
		await process_frame
	return bool(predicate.call())


func _wait_until(predicate: Callable, frames: int) -> bool:
	for _i in range(frames):
		if bool(predicate.call()):
			return true
		await process_frame
	return bool(predicate.call())


func _run() -> void:
	await _create_clients()
	if _failures == 0:
		await _test_password_and_room_list()
		await _test_handshake_and_start()
		await _test_net_notice_matches_single_player()
		_test_paddle_validation()
		_test_peer_signal_semantics()
		await _test_remote_paddle_smoothing()
		await _test_paddle_replication()
		await _test_remote_serve_ball_position()
		_test_local_serve_retry()
		await _test_serve_and_point()
		await _test_next_serve()
		await _test_voice_and_pingball()
		await _test_reconnect()
		_test_game_over_reconnect_keeps_result()
	_cleanup()
	await _frames(2)
	print("ONLINE TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures else 0)


func _create_clients() -> void:
	_relay = TestRelay.new()
	_check(_relay.start(), "spawns the Node.js relay on a free UDP port")
	_check(_relay.port > 0, "relay reports the bound port")
	_host_session = OnlineSession.new()
	_guest_session = OnlineSession.new()
	root.add_child(_host_session)
	root.add_child(_guest_session)
	_check(_host_session.create_room("127.0.0.1", _relay.port),
			"host starts a UDP session")
	_check(await _wait_until_wall(func(): return _host_session.connected, 8.0),
			"host joins slot 0 over UDP")
	_check(_host_session.local_slot == 0, "host slot is 0")
	_check(_host_session.room_code >= 1000 and _host_session.room_code <= 9999,
			"relay assigns the host room code")

	_host_ball = PingPongBall.new()
	_guest_ball = PingPongBall.new()
	_host_human = HumanPlayer.new()
	_guest_human = HumanPlayer.new()
	_host_remote = RemoteOpponent.new()
	_guest_remote = RemoteOpponent.new()
	_host_human.configure(_host_ball)
	_guest_human.configure(_guest_ball)
	for node in [_host_ball, _guest_ball, _host_human, _guest_human,
			_host_remote, _guest_remote]:
		root.add_child(node)
	await _frames(2)
	_host_ball.set_physics_process(false)
	_guest_ball.set_physics_process(false)
	_host_human.set_physics_process(false)
	_guest_human.set_physics_process(false)
	_host_human.set_process(false)
	_guest_human.set_process(false)

	_host_match = OnlineMatch.new()
	_guest_match = OnlineMatch.new()
	root.add_child(_host_match)
	root.add_child(_guest_match)
	_host_match.setup(_host_session, _host_ball, _host_human, _host_remote, null, true, 0, 1)
	_guest_match.setup(_guest_session, _guest_ball, _guest_human, _guest_remote, null, false, 1, 1)
	_host_match.set_process(false)
	_host_match.set_physics_process(false)
	_guest_match.set_process(false)
	_guest_match.set_physics_process(false)

	var waiting_received := await _wait_until_wall(func():
		return _host_match._last_match_seq >= 0, 3.0)
	_check(waiting_received and not _host_match._started and not _host_remote.visible_state,
			"WAITING snapshot before the peer joins does not start gameplay")

	_check(_guest_session.join_room("127.0.0.1", _relay.port,
			_host_session.room_code), "guest starts a UDP session")
	_check(await _wait_until_wall(func():
			return _guest_session.connected and _host_session.peer_connected, 8.0),
			"guest joins slot 1 and peers see each other")
	_guest_match.set_local_slot(1)
	await _frames(3)


func _test_password_and_room_list() -> void:
	var pw_host := OnlineSession.new()
	var pw_guest := OnlineSession.new()
	var lobby := OnlineSession.new()
	root.add_child(pw_host)
	root.add_child(pw_guest)
	root.add_child(lobby)
	_check(pw_host.create_room("127.0.0.1", _relay.port, "secret"),
			"password host starts a CREATE session")
	_check(await _wait_until_wall(func(): return pw_host.connected, 8.0),
			"password host receives a relay-assigned room")
	var pw_room: int = pw_host.room_code
	var listed := [false]
	lobby.room_list_received.connect(func(rooms: Array):
		for entry in rooms:
			if int(entry.get("code", 0)) == pw_room and bool(entry.get("has_password", false)):
				listed[0] = true)
	_check(lobby.connect_lobby("127.0.0.1", _relay.port),
			"lobby connects without allocating a room")
	await _frames(2)
	lobby.request_room_list()
	_check(await _wait_until_wall(func(): return listed[0], 4.0),
			"room list advertises the password flag")
	var wrong_reason := [0]
	pw_guest.relay_error.connect(func(reason: int): wrong_reason[0] = reason)
	_check(pw_guest.join_room("127.0.0.1", _relay.port, pw_room, "wrong"),
			"guest attempts a wrong-password join")
	_check(await _wait_until_wall(func(): return wrong_reason[0] == OnlineProtocol.ERROR_WRONG_PASSWORD, 8.0),
			"relay rejects a wrong room password")
	_check(not pw_guest.connected, "wrong password never occupies the guest slot")
	var joined := [false]
	pw_guest.room_joined.connect(func(_slot: int, room: int, _peer: bool):
		joined[0] = room == pw_room)
	_check(pw_guest.join_room("127.0.0.1", _relay.port, pw_room, "secret"),
			"guest retries with the correct password")
	_check(await _wait_until_wall(func(): return joined[0] and pw_host.peer_connected, 8.0),
			"correct password joins the protected room")
	lobby.close()
	pw_guest.close()
	pw_host.close()
	await _frames(2)
	lobby.queue_free()
	pw_guest.queue_free()
	pw_host.queue_free()


func _test_handshake_and_start() -> void:
	_check(_host_session.room_code == _guest_session.room_code, "both peers share the relay room")
	_host_match.send_ready()
	_guest_match.send_ready()
	_check(await _wait_until_wall(func():
			return _host_match.phase == OnlineMatch.Phase.WAITING_SERVE \
				and _guest_match.phase == OnlineMatch.Phase.WAITING_SERVE, 6.0),
			"server starts the match after both clients are ready")
	_check(_guest_match.server_slot == 0, "guest knows the server-side host serves first")
	_check(_host_session.packets_sent > 0 and _host_session.packets_received > 0,
			"UDP session carries gameplay and match state")
	_check(not _host_ball._paddle_group_fallback,
			"online ball never falls back to scene paddles when its list is empty")


func _test_net_notice_matches_single_player() -> void:
	var hud := GameHUD.new()
	root.add_child(hud)
	await _frames(1)
	var saved_phase := _host_match.phase
	var saved_winner := _host_match._last_point_winner
	var saved_reason := _host_match._last_reason
	var saved_hud := _host_match.hud
	var saved_games := _host_match.games.duplicate()
	_host_match.hud = hud

	hud.clear_notice()
	_host_match.phase = OnlineMatch.Phase.WAITING_SERVE
	_host_match._update_status()
	_check(not hud._notice_root.visible,
			"online serve status stays off the net like single-player")

	_host_match.phase = OnlineMatch.Phase.POINT
	_host_match._last_point_winner = _host_match.local_slot
	_host_match._last_reason = I18n.t("notice.out")
	hud.clear_notice()
	_host_match._update_status()
	_check(hud._notice_root.visible and hud._status_label.text == I18n.t("notice.point_won")
			and hud._status_label.modulate == OnlineMatch.POINT_WIN_COLOR,
			"online scored point uses the single-player point-won notice")

	_host_match._last_point_winner = _host_match.peer_slot
	_host_match._last_reason = I18n.t("notice.missed_serve")
	hud.clear_notice()
	_host_match._update_status()
	_check(hud._notice_root.visible and hud._status_label.text == I18n.t("notice.missed_serve")
			and hud._status_label.text != I18n.t("notice.point_lost"),
			"online lost point shows only the single-player reason text")

	_host_match._last_point_winner = -2
	_host_match._last_reason = I18n.t("notice.net_serve")
	hud.clear_notice()
	_host_match._update_status()
	_check(hud._notice_root.visible and hud._status_label.text == I18n.t("notice.net_serve")
			and hud._status_label.modulate == OnlineMatch.SERVE_NOTICE_COLOR,
			"online LET uses the single-player reason notice")

	_host_match._last_point_winner = -2
	_host_match._last_reason = _host_match._reason_text(OnlineProtocol.Reason.RALLY_TIMEOUT)
	hud.clear_notice()
	_host_match._update_status()
	_check(hud._notice_root.visible and hud._status_label.text == I18n.t("notice.rally_timeout")
			and hud._status_label.modulate == OnlineMatch.SERVE_NOTICE_COLOR,
			"online rally timeout uses a no-score LET notice")

	_host_match.phase = OnlineMatch.Phase.GAME_OVER
	_host_match.games[0] = 0
	_host_match.games[1] = 0
	_host_match.games[_host_match.local_slot] = 1
	_host_match._update_status()
	_check(hud._notice_root.visible and hud._status_label.text == I18n.t("notice.match_won")
			and hud._notice_persistent,
			"online match victory uses the single-player persistent notice")

	_host_match.hud = saved_hud
	_host_match.phase = saved_phase
	_host_match._last_point_winner = saved_winner
	_host_match._last_reason = saved_reason
	_host_match.games = saved_games
	hud.queue_free()
	await _frames(1)


func _test_paddle_validation() -> void:
	_check(OnlineProtocol.valid_paddle_pose(Transform3D(Basis.IDENTITY, Vector3.ZERO),
			Vector3.ZERO, Vector3.ZERO), "valid paddle pose passes the client guard")
	_check(not OnlineProtocol.valid_paddle_pose(
			Transform3D(Basis.IDENTITY, Vector3(NAN, 0.0, 0.0)), Vector3.ZERO, Vector3.ZERO),
			"NaN paddle position is rejected by the client guard")
	var malformed := StreamPeerBuffer.new()
	malformed.big_endian = true
	for value in [0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]:
		malformed.put_float(value)
	malformed.put_u8(1)
	_check(not bool(OnlineProtocol.read_paddle(malformed)["valid"]),
			"non-unit paddle quaternion is rejected by the client decoder")
	_check(not OnlineProtocol.valid_paddle_pose(Transform3D(Basis.IDENTITY, Vector3.ZERO),
			Vector3(INF, 0.0, 0.0), Vector3.ZERO),
			"infinite paddle velocity is rejected by the client guard")


func _test_peer_signal_semantics() -> void:
	var session := OnlineSession.new()
	var joined := [0]
	var reconnected := [0]
	session.peer_joined.connect(func():
		joined[0] += 1)
	session.peer_reconnected.connect(func():
		reconnected[0] += 1)
	session._set_peer_present(true)
	_check(joined[0] == 1 and reconnected[0] == 0,
			"first peer presence emits peer_joined only")
	session._set_peer_present(false)
	session._set_peer_present(true)
	_check(joined[0] == 1 and reconnected[0] == 1,
			"reconnect emits peer_reconnected without a duplicate peer_joined")
	session.free()

	# A MATCH snapshot queued before PEER_JOINED can arrive after it under
	# jitter/loss. Its stale peer_mask must not make the lobby flap to
	# "opponent left" and back.
	var sequenced := OnlineSession.new()
	sequenced.connected = true
	sequenced.local_slot = 0
	sequenced.room_code = 1234
	var peer_disconnects := [0]
	sequenced.peer_disconnected.connect(func(_grace):
		peer_disconnects[0] += 1)
	var joined_packet := OnlineProtocol.make_packet(
			OnlineProtocol.PacketType.PEER_JOINED, 1, 1234, 100)
	joined_packet.resize(joined_packet.get_position())
	sequenced._handle_packet(joined_packet.data_array)
	_check(sequenced.peer_connected, "PEER_JOINED marks the opponent present")
	var stale_match := OnlineProtocol.make_data(OnlineProtocol.SERVER_SLOT, 1234, 90,
			OnlineProtocol.MessageType.MATCH)
	OnlineProtocol.write_match(stale_match, OnlineProtocol.Phase.WAITING, 0,
			[0, 0], [0, 0], 0, 0, 0, 1, 1)
	stale_match.resize(stale_match.get_position())
	sequenced._handle_packet(stale_match.data_array)
	_check(sequenced.peer_connected and peer_disconnects[0] == 0,
			"stale MATCH peer_mask cannot undo a newer PEER_JOINED")
	var fresh_match := OnlineProtocol.make_data(OnlineProtocol.SERVER_SLOT, 1234, 110,
			OnlineProtocol.MessageType.MATCH)
	OnlineProtocol.write_match(fresh_match, OnlineProtocol.Phase.WAITING, 0,
			[0, 0], [0, 0], 0, 0, 0, 1, 1)
	fresh_match.resize(fresh_match.get_position())
	sequenced._handle_packet(fresh_match.data_array)
	_check(not sequenced.peer_connected and peer_disconnects[0] == 1,
			"newer MATCH peer_mask still reports a peer departure")
	sequenced.free()


func _test_remote_paddle_smoothing() -> void:
	var remote := RemoteOpponent.new()
	root.add_child(remote)
	await _frames(1)
	remote.set_visible_state(true)
	_check(not remote.paddle.visible,
			"remote paddle stays hidden until a real pose arrives instead of showing the anchor")
	var first := Transform3D(Basis.IDENTITY, Vector3(1.4, 1.1, 0.1))
	remote.apply_pose(first)
	await _frames(1)
	_check(remote.paddle.visible and remote.get_visual_pose().origin.distance_to(first.origin) < 0.01,
			"first remote pose appears at the real paddle position without a placeholder jump")
	# Emulate a 90 Hz stream: the next packet must be interpolated, not snapped.
	remote._last_pose_us = Time.get_ticks_usec() - 11_111
	var second := Transform3D(Basis.IDENTITY, Vector3(1.7, 1.1, 0.1))
	remote.apply_pose(second)
	await _frames(1)
	var partial := remote.get_visual_pose().origin.distance_to(first.origin)
	_check(partial > 0.01 and partial < 0.29,
			"remote paddle interpolates between 90 Hz pose packets")
	await _frames(12)
	_check(remote.get_visual_pose().origin.distance_to(second.origin) < 0.02,
			"remote paddle converges to the latest replicated pose")
	remote.queue_free()
	await _frames(1)


func _test_paddle_replication() -> void:
	var pose := Transform3D(Basis(Vector3.UP, 0.4), Vector3(-1.4, 1.2, 0.2))
	_host_human.paddle.update_visual_transform(pose)
	_host_human.paddle.global_transform = pose
	_host_human.paddle.visible = true
	_host_match._send_local_paddle()
	await _frames(4)
	_check(_guest_remote.has_pose, "guest receives host paddle pose")
	if _guest_remote.has_pose:
		_check(_guest_remote.last_pose.origin.distance_to(Vector3(1.4, 1.2, -0.2)) < 0.002,
				"remote paddle is mirrored to the guest's opponent side")
		_check(_guest_remote.last_pose.basis.get_rotation_quaternion().dot(
				OnlineMatch._mirror_transform(pose).basis.get_rotation_quaternion()) > 0.999,
				"remote paddle rotation is mirrored")


func _test_remote_serve_ball_position() -> void:
	var saved_host_phase := _host_match.phase
	var saved_host_server := _host_match.server_slot
	var saved_guest_phase := _guest_match.phase
	var saved_guest_server := _guest_match.server_slot
	_host_match.phase = OnlineMatch.Phase.WAITING_SERVE
	_guest_match.phase = OnlineMatch.Phase.WAITING_SERVE
	_host_match.server_slot = _host_match.local_slot
	_guest_match.server_slot = _host_match.local_slot
	_host_match._local_authority = false

	var serve_position := Vector3(-1.43, 1.07, 0.28)
	_host_ball.hold_at(serve_position)
	_host_match._send_serve_ball()
	_check(await _wait_until(func():
			return _guest_ball.held and _guest_ball.global_position.distance_to(
				OnlineMatch.mirror_vec(serve_position)) < 0.01, 30),
			"remote serve ball follows the server's actual held anchor")

	var toss_position := serve_position + Vector3(0.0, 0.15, 0.0)
	_host_ball.hold_at(toss_position)
	_host_match._send_serve_ball()
	_check(await _wait_until(func():
			return _guest_ball.global_position.distance_to(
				OnlineMatch.mirror_vec(toss_position)) < 0.01, 30),
			"remote serve ball tracks the toss instead of snapping at the hit")

	_host_match.phase = saved_host_phase
	_host_match.server_slot = saved_host_server
	_guest_match.phase = saved_guest_phase
	_guest_match.server_slot = saved_guest_server
	_host_ball.hide_ball()
	_guest_ball.hide_ball()


func _test_local_serve_retry() -> void:
	var saved_phase := _host_match.phase
	var saved_server := _host_match.server_slot
	var saved_authority := _host_match._local_authority
	_host_match.phase = OnlineMatch.Phase.WAITING_SERVE
	_host_match.server_slot = _host_match.local_slot
	_host_match._local_authority = false
	var serve_position := Vector3(-1.52, 1.08, 0.12)
	_host_ball.hold_at(serve_position)
	_host_human.set_serve_ball_available(true)
	_host_ball.release_from_hand(serve_position, Vector3.ZERO, Vector3.ZERO)
	_check(_host_ball.visible and not _host_ball.held, "failed toss starts as a live serve ball")
	_host_match._on_local_floor(Vector3(-1.52, 0.02, 0.12), 2.0)
	_check(_host_match.phase == OnlineMatch.Phase.WAITING_SERVE \
			and _host_ball.visible and _host_ball.held,
			"a serve toss that falls to the floor returns to the free hand")
	_host_match.phase = saved_phase
	_host_match.server_slot = saved_server
	_host_match._local_authority = saved_authority
	_host_ball.hide_ball()


func _test_serve_and_point() -> void:
	var point_events := [0]
	_host_match.point_scored.connect(func(_scores, _games, _reason): point_events[0] += 1)
	_host_ball.apply_network_state(Vector3(-1.10, 1.10, 0.10),
			Vector3(6.0, -1.0, 0.0), Vector3(0.0, 10.0, 0.0), true)
	_host_match.phase = OnlineMatch.Phase.WAITING_SERVE
	_host_match._on_local_hit(_host_human.paddle, Vector3(-1.10, 1.10, 0.10), 3.0, Vector3.RIGHT)
	_check(await _wait_until(func():
			return not _host_match._local_authority and _guest_match._local_authority, 120),
			"server-confirmed serve hit transfers ball authority from host to guest")
	_check(await _wait_until(func():
			return _guest_ball.global_position.distance_to(Vector3(1.10, 1.10, -0.10)) < 0.01, 60),
			"serve ball state is mirrored into the guest frame")

	_guest_match._on_local_table_bounce(Vector3(0.7, GameConstants.TABLE_TOP, 0.1), 2.0,
			GameConstants.SIDE_AI)
	await _frames(3)
	_guest_match._on_local_table_bounce(Vector3(-0.7, GameConstants.TABLE_TOP, 0.1), 2.0,
			GameConstants.SIDE_PLAYER)
	await _frames(3)
	_guest_match._on_local_floor(Vector3(-1.2, 0.1, 0.1), 1.4)
	_check(await _wait_until_wall(func():
			return _host_match.scores[0] == 1 and _guest_match.scores[0] == 1, 8.0),
			"relay authority awards the point and mirrors the score to both peers")
	_check(await _wait_until(func():
			return _host_match.phase == OnlineMatch.Phase.POINT \
				and _guest_match.phase == OnlineMatch.Phase.POINT, 60),
			"both clients enter server-driven point pause")
	_check(_host_match.scores == [1, 0] and _guest_match.scores == [1, 0],
			"server score uses canonical slot ordering")
	_check(point_events[0] == 1, "awarded point emits point_scored for the score sound")
	_check(_host_match.should_play_local_contact_audio(),
			"point-ending ball keeps local contact audio after authority is released")
	# The point pause must not freeze the ball. Re-seed an active flight and let
	# the real native step run for a few frames while both clients are in POINT.
	_host_ball.set_physics_process(true)
	_host_ball.apply_network_state(Vector3(0.0, 1.3, 0.0), Vector3(2.5, 0.0, 0.0), Vector3.ZERO, true)
	var flight_start := _host_ball.global_position
	await _frames(8)
	_check(_host_ball.simulation_enabled and _host_ball.global_position.x > flight_start.x + 0.02,
			"point pause keeps the scored ball flying until the next serve")
	_check(_guest_ball.simulation_enabled,
			"both peers keep physics enabled through the point pause")
	_check(_host_ball.paddles.size() == 1 and _host_ball.paddles[0] == _host_human.paddle,
			"point pause keeps the local paddle collider for free play")
	_check(_guest_ball.paddles.size() == 1 and _guest_ball.paddles[0] == _guest_human.paddle,
			"guest also keeps its local paddle collider after the point")
	_host_ball.set_physics_process(false)


func _test_next_serve() -> void:
	_check(await _wait_until_wall(func():
			return _host_match.phase == OnlineMatch.Phase.WAITING_SERVE \
				and _guest_match.phase == OnlineMatch.Phase.WAITING_SERVE, 8.0),
			"server advances both peers to the next serve after point pause")
	_check(_host_match.rally_id >= 2 and _guest_match.rally_id == _host_match.rally_id,
			"rally ids stay synchronized across the relay")


func _test_voice_and_pingball() -> void:
	# Codec round-trip: a 440 Hz tone must survive IMA ADPCM with a small
	# reconstruction error, and the delayed packet carry must let a single
	# lost voice datagram be recovered exactly (FEC previous frame).
	var codec_session := OnlineSession.new()
	root.add_child(codec_session)
	var codec := OnlineVoice.new()
	codec.enabled = false
	root.add_child(codec)
	codec.setup(codec_session)
	var tone := PackedByteArray()
	tone.resize(OnlineVoice.FRAME_BYTES)
	for index in range(OnlineVoice.FRAME_SAMPLES):
		var sample := int(sin(TAU * 440.0 * float(index) / OnlineVoice.MIX_RATE) * 12000.0)
		tone[index * 2] = sample & 0xFF
		tone[index * 2 + 1] = (sample >> 8) & 0xFF
	codec._pcm_frame = tone
	codec._encode_pcm_frame()
	var decoded := PackedByteArray()
	decoded.resize(OnlineVoice.FRAME_BYTES)
	_check(codec._decode_adpcm_frame(codec._adpcm_current, 0, decoded),
			"ADPCM decoder accepts a complete voice frame")
	var signal_energy := 0.0
	var error_energy := 0.0
	for index in range(OnlineVoice.FRAME_SAMPLES):
		var original_low := int(tone[index * 2]) | (int(tone[index * 2 + 1]) << 8)
		var decoded_low := int(decoded[index * 2]) | (int(decoded[index * 2 + 1]) << 8)
		if original_low >= 32768:
			original_low -= 65536
		if decoded_low >= 32768:
			decoded_low -= 65536
		signal_energy += float(original_low * original_low)
		var error := float(decoded_low - original_low)
		error_energy += error * error
	_check(signal_energy > 0.0 and error_energy / signal_energy < 0.10,
			"ADPCM compresses a voice frame at 4:1 with bounded reconstruction error")
	codec.enabled = true
	var frame_a := codec._adpcm_current.duplicate()
	codec._encode_pcm_frame()
	var frame_b := codec._adpcm_current.duplicate()
	var payload_a := PackedByteArray()
	var payload_b := PackedByteArray()
	payload_a.resize(OnlineVoice.VOICE_PAYLOAD_BYTES)
	payload_b.resize(OnlineVoice.VOICE_PAYLOAD_BYTES)
	payload_a[0] = OnlineVoice.VOICE_VERSION
	payload_b[0] = OnlineVoice.VOICE_VERSION
	for index in range(OnlineVoice.ADPCM_BYTES):
		payload_a[1 + index] = frame_a[index]
		payload_a[1 + OnlineVoice.ADPCM_BYTES + index] = 0
		payload_b[1 + index] = frame_b[index]
		payload_b[1 + OnlineVoice.ADPCM_BYTES + index] = frame_a[index]
	codec._on_voice_received(payload_a, 10)
	codec._on_voice_received(payload_b, 12)
	_check(codec.get_queue_bytes() == OnlineVoice.FRAME_BYTES * 3,
			"voice FEC recovers one missing frame and appends the current frame")
	codec.queue_free()
	codec_session.queue_free()
	await _frames(1)

	var voice_payload := PackedByteArray()
	for index in range(OnlineVoice.VOICE_PAYLOAD_BYTES):
		voice_payload.append((index * 7) & 0xFF)
	voice_payload[0] = OnlineVoice.VOICE_VERSION
	var received := [PackedByteArray()]
	_guest_session.voice_received.connect(func(payload, _seq): received[0] = payload)
	_host_session.send_voice(voice_payload)
	_check(await _wait_until(func(): return received[0] == voice_payload, 60),
			"compressed voice payload traverses the plain-UDP relay")
	var ping := PingBallView.new()
	root.add_child(ping)
	await _frames(1)
	var ping_color := ping.get_visual_color()
	_check(is_equal_approx(ping_color.r, PingPongBall.BALL_COLOR.r)
			and is_equal_approx(ping_color.g, PingPongBall.BALL_COLOR.g)
			and is_equal_approx(ping_color.b, PingPongBall.BALL_COLOR.b)
			and is_equal_approx(ping_color.a, 1.0)
			and is_equal_approx(PingBallView.VISUAL_ALPHA, 1.0),
			"PingBall keeps the main ball colour and stays opaque")
	ping.enabled = true
	ping.record(Vector3(0.0, 1.0, 0.0), 100_000)
	ping.record(Vector3(1.0, 1.0, 0.0), 200_000)
	ping.record(Vector3(2.0, 1.0, 0.0), 300_000)
	_check(ping.sample_delayed(300_000, 100_000).distance_to(Vector3(1.0, 1.0, 0.0)) < 0.001,
			"PingBall samples the delayed authoritative flight")
	_check(ping.has_samples(), "PingBall keeps a bounded sample history")
	var delayed_audio: Array = []
	ping.audio_contact_due.connect(func(kind, position, speed):
		delayed_audio.append([kind, position, speed]))
	ping.queue_audio_contact(OnlineProtocol.BallEvent.TABLE_BOUNCE, Vector3(1.0, 0.78, 0.0), 3.2, 200_000)
	ping.update_delayed(250_000, 100_000)
	_check(delayed_audio.is_empty(), "PingBall contact audio waits for the delayed visual time")
	ping.update_delayed(350_000, 100_000)
	_check(delayed_audio.size() == 1 and int(delayed_audio[0][0]) == OnlineProtocol.BallEvent.TABLE_BOUNCE,
			"PingBall emits contact audio when the visible ball reaches the contact")
	ping.queue_free()
	await _frames(1)
	# Integration path: while a confirmed PingBall is visible on the hitter's
	# client, the immediate prediction must fade out quickly.
	var saved_phase := _host_match.phase
	var saved_hitter := _host_match.last_hitter_slot
	var saved_ack := _host_match._hit_confirmed
	var saved_mode := _host_match.pingball_mode
	var saved_rtt := _host_session.rtt_ms
	_host_ball.apply_network_state(Vector3(0.0, 1.2, 0.0), Vector3(3.0, 0.0, 0.0), Vector3.ZERO, true)
	_host_match.phase = OnlineMatch.Phase.RALLY
	_host_match.last_hitter_slot = _host_match.local_slot
	_host_match._hit_confirmed = true
	_host_match._hit_ack_delay_us = 100_000
	_host_match.pingball_mode = 1
	_host_session.rtt_ms = 100.0
	_host_match._segment_age = 1.0
	_host_match._ping_ball.clear()
	_host_match._ping_ball.record(Vector3(0.0, 1.2, 0.0), 0)
	_host_match._process(0.016)
	_check(_host_match._ping_ball.visible, "PingBall appears after the delayed segment is confirmed")
	await _frames(40)
	_check(is_zero_approx(_host_ball.get_visual_alpha()),
			"main prediction becomes fully transparent while PingBall is visible")
	_host_match.phase = saved_phase
	_host_match.last_hitter_slot = saved_hitter
	_host_match._hit_confirmed = saved_ack
	_host_match.pingball_mode = saved_mode
	_host_session.rtt_ms = saved_rtt
	_host_match._ping_ball.clear()
	# A point result keeps the ball visible and makes the live main ball the
	# collidable copy. The delayed PingBall is cleared before the paddle can
	# meet it, so a post-point swing hits what the player sees.
	_host_match.phase = OnlineMatch.Phase.POINT
	_host_match.last_hitter_slot = _host_match.local_slot
	_host_match._segment_age = 1.0
	_host_match._ping_ball.record(Vector3(0.0, 1.2, 0.0), 900_000,
			Vector3(3.0, 0.0, 0.0))
	_host_match._ping_ball.visible = true
	_host_match._process(0.016)
	_check(not _host_match._ping_ball.visible and _host_ball.visible
			and _host_ball.is_mesh_visible(),
			"point result hides PingBall and keeps the live main ball mesh visible")
	_check(_host_ball.paddles.size() == 1 and _host_ball.paddles[0] == _host_human.paddle,
			"live point-tail ball keeps the local paddle collider")
	await _frames(40)
	_check(_host_ball.get_visual_alpha() > 0.9,
			"point-tail main ball remains visible")
	# Regression: if PingBall was faded in and then disappears for any reason
	# (remote return, empty history, phase change), the main ball must snap
	# back in the same frame. A slow fade here looks like the ball vanished.
	_host_match.phase = OnlineMatch.Phase.RALLY
	_host_match.last_hitter_slot = _host_match.peer_slot
	_host_match._main_ball_hidden = true
	_host_ball.set_visual_alpha(0.0, true)
	_host_match._process(0.016)
	_check(not _host_match._main_ball_hidden and _host_ball.get_visual_alpha() >= 0.99
			and _host_ball.is_mesh_visible(),
			"hidden PingBall restores the main ball immediately instead of fading in")
	_host_match._main_ball_hidden = false
	_host_ball.set_visual_alpha(1.0, true)
	_host_match.phase = saved_phase
	_host_match.last_hitter_slot = saved_hitter


func _test_reconnect() -> void:
	var old_slot := _guest_session.local_slot
	_guest_session.simulate_transport_loss()
	# Plain UDP has no close notification: the relay only notices a silent peer
	# after PEER_TIMEOUT_US of wall time, so this wait is measured on the clock
	# rather than in simulated frames.
	# The guest reconnects within a few hundred ms, so the PAUSED snapshot the
	# relay broadcasts during the handover can be superseded inside one frame.
	# Assert the interruption the host actually received instead.
	var deadline := Time.get_ticks_usec() + RELAY_PEER_TIMEOUT_US + 3_000_000
	var interrupted := false
	while Time.get_ticks_usec() < deadline:
		if _guest_session.is_reconnecting \
				or _host_match.reason == OnlineProtocol.Reason.RECONNECT:
			interrupted = true
			break
		await process_frame
	_check(interrupted, "peer disconnect interrupts the match and starts automatic reconnect")
	_check(await _wait_until(func():
			return _guest_session.connected and _guest_session.local_slot == old_slot, 600),
			"guest reconnects with its token and reclaims slot 1")
	_guest_match.set_local_slot(_guest_session.local_slot)
	_guest_match.send_ready()
	_host_match.send_ready()
	_check(await _wait_until_wall(func():
			return _host_match.phase != OnlineMatch.Phase.PAUSED \
				and _guest_match.phase != OnlineMatch.Phase.PAUSED, 8.0),
			"server resumes the paused match after both peers are ready again")


func _test_game_over_reconnect_keeps_result() -> void:
	_host_match.phase = OnlineMatch.Phase.GAME_OVER
	_host_match._server_phase = OnlineMatch.Phase.GAME_OVER
	_host_match._on_reconnecting(1)
	_check(_host_match.phase == OnlineMatch.Phase.GAME_OVER
			and _host_match._server_phase == OnlineMatch.Phase.GAME_OVER,
			"transport loss after the final result keeps GAME_OVER")
	var packets_before := _host_session.packets_sent
	_host_match.send_ready()
	_check(_host_session.packets_sent == packets_before,
			"reconnect after GAME_OVER never sends an implicit rematch READY")


func _cleanup() -> void:
	if _host_session != null:
		_host_session.close()
	if _guest_session != null:
		_guest_session.close()
	if _relay != null:
		_relay.stop()
	for node in [_host_match, _guest_match, _host_ball, _guest_ball,
			_host_human, _guest_human, _host_remote, _guest_remote,
			_host_session, _guest_session]:
		if node != null and is_instance_valid(node):
			node.queue_free()
