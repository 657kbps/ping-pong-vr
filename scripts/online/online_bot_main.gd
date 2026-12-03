extends Node

# Standalone simulated online opponent entry point:
#   godot --headless --xr-mode off --path . --scene res://scenes/online_bot.tscn -- \
#     --relay=127.0.0.1:31234 --difficulty=3
#
# One-command local mode: --with-relay spawns the Node.js relay
# (relay/dist/server.js) as a child process and then creates a room.
#   godot --headless --xr-mode off --path . --scene res://scenes/online_bot.tscn -- \
#     --with-relay --bind=0.0.0.0 --port=31234 --difficulty=3
#
# --latency-ms and --jitter-ms run the bot's UDP traffic through an in-process
# proxy to emulate different player-to-player network conditions:
#   ... --scene res://scenes/online_bot.tscn -- --with-relay --latency-ms=120

const DEFAULT_ROOM_CODE := 0
const DISCOVERY_POLL_US := 500_000
const DEFAULT_DIFFICULTY := 3
const RETRY_INTERVAL := 1.0
const RESET_DELAY := 0.30
const RELAY_PID_PREFIX := "res://tests/results/online_bot_relay_"

@export var auto_start := true

var _relay_pid := -1
var _relay_pid_path := ""
var _world: Node3D
var _ball: PingPongBall
var _ai: AIPlayer
var _remote: RemoteOpponent
var _session: OnlineSession
var _bot: OnlineBotClient

var _host := "127.0.0.1"
var _port := OnlineSecurity.DEFAULT_PORT
var _relay_endpoint := ""
var _create_mode := true
var _requested_room := DEFAULT_ROOM_CODE
var _room_arg_explicit := false
var _discovering := false
var _discovery_next_us := 0
var _password := ""
var _difficulty := DEFAULT_DIFFICULTY
var _wins := 1
var _latency_ms := 0
var _jitter_ms := 0
var _loss_percent := 0.0
var _duplicate_percent := 0.0
var _outage_after_start_ms := 0
var _outage_ms := 0
var _bot_fps := 0
var _idle_returns := false
var _voice_send := false
var _voice_recv := false
var _voice: OnlineVoice
var _voice_tone := PackedByteArray()
var _voice_next_us := 0
var _voice_send_active := false
var _voice_last_rx_packets := 0
var _voice_snr_min := INF
var _voice_snr_sum := 0.0
var _voice_snr_count := 0
var _voice_snr_last := 0.0
var _voice_summary_logged := false
var _outage_scheduled := false
var _summary_logged := false
var _visual_next_ms := 0
var _once := false
var _with_relay := false
var _bind := "0.0.0.0"
var _retry_timer := -1.0
var _waiting_logged := false
var _quitting := false
var _latency_proxy: OnlineLatencyProxy
var _status_next_ms := 0


func _ready() -> void:
	if not NativePhysics.require_runtime():
		get_tree().quit(1)
		return
	if auto_start:
		var args := OS.get_cmdline_args()
		args.append_array(OS.get_cmdline_user_args())
		if not start_from_args(args, true):
			get_tree().quit(1)


func start_from_args(args: PackedStringArray, manage_fps: bool = false) -> bool:
	_parse_args(args)
	_relay_endpoint = "%s:%d" % [_host, _port]
	if _bot_fps > 0:
		Engine.max_fps = _bot_fps
	if manage_fps and DisplayServer.get_name() == "headless" and Engine.max_fps == 0 and not args.has("--fixed-fps"):
		Engine.max_fps = 180
	if _with_relay:
		if not _start_node_relay():
			return false
		_host = "127.0.0.1"
		_relay_endpoint = "%s:%d" % [_host, _port]
	if _network_profile_active() and not _start_latency_proxy():
		return false
	_build_world()
	return _connect_bot()


func get_bot_client() -> OnlineBotClient:
	return _bot


func get_session() -> OnlineSession:
	return _session


func get_ai() -> AIPlayer:
	return _ai


func get_ball() -> PingPongBall:
	return _ball


func _parse_args(args: PackedStringArray) -> void:
	var config := OnlineSecurity.resolve_client_config("127.0.0.1:%d" % OnlineSecurity.DEFAULT_PORT, args, false)
	_host = str(config["host"])
	_port = int(config["port"])
	var has_explicit_port := false
	for arg in args:
		if arg == "--with-relay":
			_with_relay = true
		elif arg == "--create":
			_create_mode = true
		elif arg == "--join":
			_create_mode = false
		elif arg == "--once":
			_once = true
		elif arg == "--idle-returns":
			_idle_returns = true
		elif arg == "--voice-send":
			_voice_send = true
		elif arg == "--voice-recv":
			_voice_recv = true
		elif arg.begins_with("--bind="):
			_bind = arg.substr(7)
		elif arg.begins_with("--port="):
			_port = int(arg.substr(7))
			has_explicit_port = true
		elif arg.begins_with("--cert=") or arg.begins_with("--key="):
			push_warning("OnlineBotMain: %s is ignored; the relay no longer uses certificates" % arg)
		elif arg.begins_with("--room="):
			_requested_room = int(arg.substr(7))
			_room_arg_explicit = true
		elif arg.begins_with("--password="):
			_password = arg.substr(11).left(OnlineProtocol.MAX_PASSWORD_LENGTH)
		elif arg.begins_with("--difficulty="):
			_difficulty = clampi(int(arg.substr(13)), 1, AIPlayer.PRESETS.size())
		elif arg.begins_with("--latency-ms="):
			_latency_ms = clampi(int(arg.substr(13)), 0, 5000)
		elif arg.begins_with("--latency="):
			_latency_ms = clampi(int(arg.substr(10)), 0, 5000)
		elif arg.begins_with("--jitter-ms="):
			_jitter_ms = clampi(int(arg.substr(12)), 0, 1000)
		elif arg.begins_with("--jitter="):
			_jitter_ms = clampi(int(arg.substr(9)), 0, 1000)
		elif arg.begins_with("--loss-percent="):
			_loss_percent = clampf(float(arg.substr(15)), 0.0, 100.0)
		elif arg.begins_with("--duplicate-percent="):
			_duplicate_percent = clampf(float(arg.substr(20)), 0.0, 100.0)
		elif arg.begins_with("--outage-after-start-ms="):
			_outage_after_start_ms = maxi(0, int(arg.substr(24)))
		elif arg.begins_with("--outage-ms="):
			_outage_ms = maxi(0, int(arg.substr(12)))
		elif arg.begins_with("--bot-fps="):
			_bot_fps = clampi(int(arg.substr(10)), 1, 240)
		elif arg.begins_with("--wins="):
			var candidate := int(arg.substr(7))
			_wins = candidate if candidate in [1, 3, 4] else 1
	if _with_relay and not has_explicit_port and _port <= 0:
		_port = OnlineSecurity.DEFAULT_PORT
	if _create_mode:
		if _room_arg_explicit and _requested_room != 0:
			push_warning("OnlineBotMain: --room is ignored in --create mode; the relay allocates the room code")
		_requested_room = 0
	elif _requested_room != 0:
		_requested_room = clampi(_requested_room, 1000, 9999)


func _build_world() -> void:
	_world = Node3D.new()
	_world.name = "BotWorld"
	add_child(_world)
	RoomBuilder.build_table_only(_world)
	var local_net := _world.find_child("SoftNet", true, false)
	_ball = PingPongBall.new()
	_ball.name = "BotBall"
	if local_net != null:
		_ball.set_soft_nets([local_net])
	_ai = AIPlayer.new()
	_ai.name = "BotAI"
	_ai.configure(_ball, _difficulty)
	_world.add_child(_ai)
	_remote = RemoteOpponent.new()
	_remote.name = "RemoteHuman"
	_world.add_child(_remote)
	# Keep PingPongBall after AIPlayer in scene order so paddle kinematics run first.
	_world.add_child(_ball)
	_ball.set_simulation_enabled(false)
	_ball.set_paddles([], false)
	_session = OnlineSession.new()
	_session.name = "BotSession"
	add_child(_session)
	_session.room_joined.connect(_on_room_joined)
	_session.room_list_received.connect(_on_room_list_received)
	_session.reconnected.connect(_on_reconnected)
	_session.reconnecting.connect(_on_reconnecting)
	_session.peer_joined.connect(_on_peer_joined)
	_session.peer_reconnected.connect(_on_peer_reconnected)
	_session.peer_disconnected.connect(_on_peer_disconnected)
	_session.connection_lost.connect(_on_connection_lost)
	_session.relay_error.connect(_on_relay_error)
	_bot = OnlineBotClient.new()
	_bot.name = "OnlineBotClient"
	_bot.setup(_session, _ball, _ai, _remote, _create_mode, _wins)
	_bot.set_idle_returns(_idle_returns)
	add_child(_bot)
	if _voice_send or _voice_recv:
		_voice = OnlineVoice.new()
		_voice.name = "BotVoiceTest"
		_voice.enabled = false
		add_child(_voice)
		_voice.setup(_session)
		_voice.enabled = true
		_voice_tone = _make_voice_tone()
		print("ONLINE_BOT_VOICE_TEST ", JSON.stringify({
			"send": _voice_send,
			"recv": _voice_recv,
			"bytes": _voice_tone.size(),
		}))
	_bot.match_started.connect(_on_match_started)
	_bot.point_scored.connect(_on_point_scored)
	_bot.match_finished.connect(_on_match_finished)
	_bot.match_restarted.connect(_on_match_restarted)


func _connect_bot() -> bool:
	_retry_timer = -1.0
	_bot.reset_for_lobby()
	if not _create_mode and _requested_room == 0:
		return _start_discovery()
	if _create_mode:
		return _session.create_room(_host, _port, _password)
	return _session.join_room(_host, _port, _requested_room, _password)


func _start_discovery() -> bool:
	if _session == null:
		return false
	_discovering = true
	_discovery_next_us = 0
	_waiting_logged = false
	if not _session.is_lobby_active():
		if not _session.connect_lobby(_host, _port):
			_discovering = false
			_retry_timer = RETRY_INTERVAL
			return false
	print("ONLINE_BOT_DISCOVER ", JSON.stringify({
		"relay": _relay_endpoint if not _relay_endpoint.is_empty() else "%s:%d" % [_host, _port],
		"mode": "join",
	}))
	return true


func _poll_discovery() -> void:
	if not _discovering:
		return
	var now := Time.get_ticks_usec()
	if now < _discovery_next_us:
		return
	_discovery_next_us = now + DISCOVERY_POLL_US
	if _session == null or not _session.is_lobby_active():
		_discovering = false
		_retry_timer = RETRY_INTERVAL
		return
	_session.request_room_list()


func _on_room_list_received(rooms: Array) -> void:
	if not _discovering:
		return
	for entry in rooms:
		var room := int(entry.get("code", 0))
		if room < 1000 or room > 9999:
			continue
		if int(entry.get("players", 1)) >= 2:
			continue
		if bool(entry.get("has_password", false)) and _password.is_empty():
			continue
		_discovering = false
		_retry_timer = -1.0
		print("ONLINE_BOT_DISCOVERED ", JSON.stringify({"room": room}))
		call_deferred("_join_discovered_room", room)
		return
	if not _waiting_logged:
		_waiting_logged = true
		_retry_timer = RETRY_INTERVAL
		print("ONLINE_BOT_WAITING ", JSON.stringify({
			"room": 0,
			"mode": "discover",
			"relay": _relay_endpoint if not _relay_endpoint.is_empty() else "%s:%d" % [_host, _port],
			"hint": "等待 relay 房间列表出现可加入房间",
		}))


func _join_discovered_room(room: int) -> void:
	if _quitting or _create_mode:
		return
	if not _session.join_room(_host, _port, room, _password):
		_discovering = true
		_discovery_next_us = 0
		_retry_timer = RETRY_INTERVAL


# --- Simulated network latency ---------------------------------------------

func _network_profile_active() -> bool:
	return _latency_ms > 0 or _jitter_ms > 0 or _loss_percent > 0.0 \
			or _duplicate_percent > 0.0 or _outage_ms > 0


# The bot connects to an in-process UDP proxy instead of the relay; the proxy
# delays/faults both directions of the bot's traffic without changing relay
# behavior or the production protocol.
func _start_latency_proxy() -> bool:
	_latency_proxy = OnlineLatencyProxy.new()
	_latency_proxy.name = "BotLatencyProxy"
	add_child(_latency_proxy)
	var relay_host := _host
	var relay_port := _port
	var proxy_port := _latency_proxy.start(relay_host, relay_port, _latency_ms,
			_jitter_ms, _loss_percent, _duplicate_percent)
	if proxy_port <= 0:
		push_error("OnlineBotMain: cannot bind the simulated network proxy")
		return false
	_host = "127.0.0.1"
	_port = proxy_port
	print("ONLINE_BOT_NET_PROFILE ", JSON.stringify({
		"relay": _relay_endpoint,
		"latency_ms": _latency_ms,
		"jitter_ms": _jitter_ms,
		"loss_percent": _loss_percent,
		"duplicate_percent": _duplicate_percent,
		"outage_after_start_ms": _outage_after_start_ms,
		"outage_ms": _outage_ms,
		"proxy": "%s:%d" % [_host, _port],
	}))
	return true


func _stop_latency_proxy() -> void:
	if _latency_proxy != null:
		_latency_proxy.stop()
		_latency_proxy.queue_free()
		_latency_proxy = null


func _process(delta: float) -> void:
	if _voice != null:
		if _voice_send_active:
			_pump_voice_tx()
		if _voice_recv:
			_poll_voice_rx()
	if OS.get_environment("PINGPONG_BOT_VISUAL_PROBE") == "1":
		var now_ms := Time.get_ticks_msec()
		if now_ms >= _visual_next_ms:
			_visual_next_ms = now_ms + 100
			_print_visual_probe()
	if OS.get_environment("PINGPONG_BOT_STATUS") == "1":
		var now_ms := Time.get_ticks_msec()
		if now_ms >= _status_next_ms:
			_status_next_ms = now_ms + 1000
			_print_status()
	if _quitting:
		return
	if _discovering:
		_poll_discovery()
		return
	if _retry_timer < 0.0:
		return
	_retry_timer -= delta
	if _retry_timer <= 0.0:
		_retry_timer = -1.0
		_connect_bot()


func _vec3_array(value: Vector3) -> Array:
	return [value.x, value.y, value.z]


func _quat_array(value: Quaternion) -> Array:
	return [value.x, value.y, value.z, value.w]


func _print_visual_probe() -> void:
	if _bot == null or _session == null or _ball == null or _ai == null or _ai.paddle == null \
			or _remote == null or _remote.paddle == null:
		return
	var ball_visible := _ball.visible
	var remote_visual := _remote.get_visual_pose()
	print("ONLINE_BOT_VISUAL ", JSON.stringify({
		# Wall-clock epoch milliseconds: two bot processes have independent
		# monotonic ticks, so cross-process visual pairing needs a shared clock.
		"t_ms": int(Time.get_unix_time_from_system() * 1000.0),
		"ticks_ms": Time.get_ticks_msec(),
		"phase": _bot.phase,
		"rally": _bot.rally_id,
		"scores": _bot.scores,
		"server": _bot.server_slot,
		"slot": _bot.local_slot,
		"authority": _bot._local_authority,
		"connected": _session.connected,
		"peer": _session.peer_connected,
		"ai_serving": _ai.serving,
		"ai_paused": _ai.paused,
		"ball": {
			"visible": ball_visible,
			"mesh_visible": _ball.is_mesh_visible(),
			"alpha": _ball.get_visual_alpha(),
			"active": _ball.active,
			"held": _ball.held,
			"sim": _ball.simulation_enabled,
			"pos": _vec3_array(_ball.global_position),
			"vel": _vec3_array(_ball.velocity),
			"spin": _vec3_array(_ball.spin),
		},
		"paddle": {
			"visible": _ai.paddle.visible,
			"collision": _ai.paddle.collision_enabled,
			"pos": _vec3_array(_ai.paddle.global_position),
			"rot": _quat_array(_ai.paddle.global_basis.get_rotation_quaternion()),
		},
		"remote": {
			"visible": _remote.visible_state,
			"has_pose": _remote.has_pose,
			"has_visual": _remote._has_visual,
			"paddle_visible": _remote.paddle.visible,
			"pos": _vec3_array(remote_visual.origin),
			"target_pos": _vec3_array(_remote.last_pose.origin),
			"rot": _quat_array(remote_visual.basis.get_rotation_quaternion()),
			"extrapolating": _remote._extrapolate_elapsed > 0.0,
		},
	}))


func _print_status() -> void:
	if _bot == null or _session == null:
		return
	print("ONLINE_BOT_STATUS ", JSON.stringify({
		"room": _session.room_code,
		"phase": _bot.phase,
		"server": _bot.server_slot,
		"slot": _bot.local_slot,
		"rally": _bot.rally_id,
		"scores": _bot.scores,
		"games": _bot.games,
		"authority": _bot._local_authority,
		"last_hitter": _bot.last_hitter_slot,
		"connected": _session.connected,
		"peer": _session.peer_connected,
		"reconnecting": _session.is_reconnecting,
		"rtt": _session.rtt_ms,
		"jitter": _session.jitter_ms,
		"ball_visible": _ball.visible if _ball != null else false,
		"ball_held": _ball.held if _ball != null else false,
		"ball_active": _ball.active if _ball != null else false,
		"ball_sim": _ball.simulation_enabled if _ball != null else false,
		"ball_alpha": _ball.get_visual_alpha() if _ball != null else -1.0,
		"ball_pos": _ball.global_position if _ball != null else Vector3.ZERO,
		"ball_vel": _ball.velocity if _ball != null else Vector3.ZERO,
		"segment_age": _bot._segment_age,
		"ai_serving": _ai.serving if _ai != null else false,
		"ai_paused": _ai.paused if _ai != null else true,
	}))


func _on_room_joined(slot: int, joined_room: int, peer_present: bool) -> void:
	_discovering = false
	_waiting_logged = false
	_bot.set_local_slot(slot)
	_bot.send_ready()
	var hint := "在头显联机菜单打开【加入房间】，选择房间 %04d" % joined_room if _create_mode \
			else "已加入房间 %04d，等待比赛开始" % joined_room
	print("ONLINE_BOT_READY ", JSON.stringify({
		"room": joined_room,
		"slot": slot,
		"mode": "create" if _create_mode else "join",
		"difficulty": _difficulty,
		"difficulty_name": _ai.get_difficulty_name(),
		"wins": _wins,
		"latency_ms": _latency_ms,
		"jitter_ms": _jitter_ms,
		"loss_percent": _loss_percent,
		"duplicate_percent": _duplicate_percent,
		"idle_returns": _idle_returns,
		"peer_present": peer_present,
		"relay": _relay_endpoint if not _relay_endpoint.is_empty() else "%s:%d" % [_host, _port],
		"hint": hint,
	}))


func _on_reconnected(slot: int, _joined_room: int, _peer_present: bool) -> void:
	print("ONLINE_BOT_RECONNECTED ", JSON.stringify({
		"room": _session.room_code if _session != null else 0,
		"slot": slot,
		"peer_present": _peer_present,
	}))
	_bot.set_local_slot(slot)
	_bot.send_ready()


func _on_peer_joined() -> void:
	_bot.send_ready()
	print("ONLINE_BOT_PEER_JOINED ", JSON.stringify({"room": _session.room_code}))


func _on_peer_reconnected() -> void:
	print("ONLINE_BOT_PEER_RECONNECTED ", JSON.stringify({
		"room": _session.room_code if _session != null else 0,
	}))
	_bot.send_ready()


func _on_peer_disconnected(grace_ms: int) -> void:
	print("ONLINE_BOT_PEER_DISCONNECTED ", JSON.stringify({
		"grace_ms": grace_ms,
		"phase": _bot.phase if _bot != null else -1,
	}))
	# Once the result is final there is nothing to reconnect for. Recycle the
	# room immediately instead of sitting in GAME_OVER for the 45 s grace
	# period, which would keep rejecting the next test player as MATCH_OVER.
	if _bot.phase == OnlineMatch.Phase.GAME_OVER:
		if _once:
			_finish_and_quit()
		else:
			_recycle_for_next_match()
		return
	if grace_ms > 0:
		return
	# Permanent peer exit (LEAVE or expired reconnect grace): recycle the room
	# unless running in one-shot mode.
	if not _once:
		_recycle_for_next_match()


func _recycle_for_next_match() -> void:
	if _session != null:
		_session.close()
	_bot.reset_for_lobby()
	_waiting_logged = false
	_retry_timer = RESET_DELAY


func _on_reconnecting(attempt: int) -> void:
	print("ONLINE_BOT_RECONNECTING ", JSON.stringify({
		"attempt": attempt,
		"room": _session.room_code if _session != null else 0,
	}))
	_bot.pause_for_disconnect()


func _on_connection_lost() -> void:
	_bot.pause_for_disconnect()
	if _bot.phase == OnlineMatch.Phase.GAME_OVER:
		if _once:
			_finish_and_quit()
		else:
			_recycle_for_next_match()
		return
	print("ONLINE_BOT_DISCONNECTED ", JSON.stringify({
		"room": _session.room_code if _session != null else _requested_room,
	}))
	_retry_timer = RETRY_INTERVAL


func _on_relay_error(reason: int) -> void:
	if not _create_mode and _requested_room == 0:
		print("ONLINE_BOT_DISCOVERY_RETRY ", JSON.stringify({"reason": reason}))
		_discovering = true
		_discovery_next_us = 0
		_retry_timer = RETRY_INTERVAL
		return
	if not _create_mode and reason == OnlineProtocol.ERROR_ROOM_NOT_FOUND:
		if not _waiting_logged:
			_waiting_logged = true
			print("ONLINE_BOT_WAITING ", JSON.stringify({
				"room": _requested_room,
				"mode": "join",
				"relay": _relay_endpoint if not _relay_endpoint.is_empty() else "%s:%d" % [_host, _port],
				"hint": "等待房间 %04d 出现（由另一个 bot 或测试创建）" % _requested_room,
			}))
		_retry_timer = RETRY_INTERVAL
		return
	print("ONLINE_BOT_RELAY_ERROR ", JSON.stringify({"reason": reason, "room": _requested_room}))
	if _once:
		_quitting = true
		_session.close()
		get_tree().quit(1)
		return
	_retry_timer = RETRY_INTERVAL


func _on_match_started(first_server: int, target_wins: int) -> void:
	print("ONLINE_BOT_MATCH_STARTED ", JSON.stringify({
		"room": _session.room_code,
		"server_slot": first_server,
		"bot_slot": _bot.local_slot,
		"games_to_win": target_wins,
	}))
	if _voice_send:
		_voice_send_active = true
	if _latency_proxy != null and _outage_ms > 0 and not _outage_scheduled:
		_outage_scheduled = true
		_latency_proxy.schedule_outage(_outage_after_start_ms, _outage_ms)
		print("ONLINE_BOT_OUTAGE_SCHEDULED ", JSON.stringify({
			"after_start_ms": _outage_after_start_ms,
			"duration_ms": _outage_ms,
		}))


func _on_match_restarted() -> void:
	print("ONLINE_BOT_MATCH_RESTARTED ", JSON.stringify({
		"room": _session.room_code if _session != null else 0,
		"bot_slot": _bot.local_slot,
		"server_slot": _bot.server_slot,
		"games_to_win": _bot.games_to_win,
	}))


func _on_point_scored(point_scores: Array, match_games: Array, point_reason: int) -> void:
	print("ONLINE_BOT_SCORE ", JSON.stringify({
		"scores": point_scores,
		"games": match_games,
		"reason": point_reason,
	}))


func _on_match_finished(bot_won: bool, point_scores: Array, match_games: Array) -> void:
	_voice_send_active = false
	print("ONLINE_BOT_MATCH_FINISHED ", JSON.stringify({
		"bot_won": bot_won,
		"scores": point_scores,
		"games": match_games,
	}))
	if _once:
		_finish_and_quit()
		return
	# Stay in the room and request a rematch. The human still has to choose
	# 重新开始 in the post-match menu; when both READY messages arrive the relay
	# starts a fresh match without reconnecting or changing rooms.
	if _bot.request_rematch():
		print("ONLINE_BOT_REMATCH_READY ", JSON.stringify({
			"room": _session.room_code if _session != null else 0,
		}))


func _make_voice_tone() -> PackedByteArray:
	var tone := PackedByteArray()
	tone.resize(OnlineVoice.FRAME_BYTES)
	for index in range(OnlineVoice.FRAME_SAMPLES):
		var sample := int(sin(TAU * 440.0 * float(index) / float(OnlineVoice.MIX_RATE)) * 9000.0)
		tone[index * 2] = sample & 0xFF
		tone[index * 2 + 1] = (sample >> 8) & 0xFF
	return tone


func _pump_voice_tx() -> void:
	if _voice == null or _voice_tone.size() != OnlineVoice.FRAME_BYTES:
		return
	if _session == null or not _session.connected:
		return
	if _bot == null or _bot.phase not in [OnlineMatch.Phase.WAITING_SERVE,
			OnlineMatch.Phase.RALLY, OnlineMatch.Phase.POINT]:
		return
	var now := Time.get_ticks_usec()
	if now < _voice_next_us:
		return
	_voice_next_us = now + 20_000
	_voice.send_test_pcm(_voice_tone)


func _poll_voice_rx() -> void:
	if _voice == null or _voice.packets_received <= _voice_last_rx_packets:
		return
	_voice_last_rx_packets = _voice.packets_received
	var decoded := _voice.get_last_decoded_frame()
	if decoded.size() != OnlineVoice.FRAME_BYTES or _voice_tone.size() != OnlineVoice.FRAME_BYTES:
		return
	var signal_energy := 0.0
	var noise_energy := 0.0
	for index in range(OnlineVoice.FRAME_SAMPLES):
		var reference := int(_voice_tone[index * 2]) | (int(_voice_tone[index * 2 + 1]) << 8)
		var actual := int(decoded[index * 2]) | (int(decoded[index * 2 + 1]) << 8)
		if reference >= 32768:
			reference -= 65536
		if actual >= 32768:
			actual -= 65536
		signal_energy += float(reference * reference)
		noise_energy += float((actual - reference) * (actual - reference))
	var snr := 99.0 if noise_energy <= 0.0 else 10.0 * log(signal_energy / noise_energy) / log(10.0)
	_voice_snr_last = snr
	_voice_snr_min = minf(_voice_snr_min, snr)
	_voice_snr_sum += snr
	_voice_snr_count += 1


func _log_voice_summary() -> void:
	if _voice_summary_logged:
		return
	_voice_summary_logged = true
	if _voice == null:
		return
	var session_voice_tx := 0
	var session_voice_rx := 0
	var session_voice_missing := 0
	var session_voice_dropped := 0
	if _session != null:
		session_voice_tx = _session.voice_packets_sent
		session_voice_rx = _session.voice_packets_received
		session_voice_missing = _session.voice_packets_missing
		session_voice_dropped = _session.voice_packets_dropped
	print("ONLINE_BOT_VOICE_SUMMARY ", JSON.stringify({
		"room": _session.room_code if _session != null else 0,
		"send": _voice_send,
		"recv": _voice_recv,
		"packets_sent": _voice.packets_sent,
		"packets_received": _voice.packets_received,
		"session_voice_tx": session_voice_tx,
		"session_voice_rx": session_voice_rx,
		"session_voice_missing": session_voice_missing,
		"session_voice_dropped": session_voice_dropped,
		"snr_min": _voice_snr_min if _voice_snr_count > 0 else 0.0,
		"snr_avg": _voice_snr_sum / float(maxi(_voice_snr_count, 1)),
		"snr_last": _voice_snr_last,
		"snr_samples": _voice_snr_count,
		"queue_bytes": _voice.get_queue_bytes(),
		"rx_overflows": _voice.get_rx_overflows(),
		"play_underruns": _voice.get_play_underruns(),
	}))


func _finish_and_quit() -> void:
	if _quitting:
		return
	_quitting = true
	_voice_send_active = false
	_log_voice_summary()
	_log_summary()
	if _session != null:
		_session.close()
	_stop_latency_proxy()
	_stop_node_relay()
	if auto_start:
		get_tree().quit(0)


func _log_summary() -> void:
	if _summary_logged:
		return
	_summary_logged = true
	var session_data := {}
	if _session != null:
		session_data = {
			"packets_sent": _session.packets_sent,
			"packets_received": _session.packets_received,
			"ball_packets_sent": _session.ball_packets_sent,
			"ball_packets_received": _session.ball_packets_received,
			"voice_packets_sent": _session.voice_packets_sent,
			"voice_packets_received": _session.voice_packets_received,
			"rtt_ms": _session.rtt_ms,
			"relay_rtt_ms": _session.relay_rtt_ms,
			"jitter_ms": _session.jitter_ms,
			"reconnect_attempt": _session.reconnect_attempt,
			"connected": _session.connected,
			"peer_connected": _session.peer_connected,
		}
	print("ONLINE_BOT_SUMMARY ", JSON.stringify({
		"room": _session.room_code if _session != null else 0,
		"phase": _bot.phase if _bot != null else -1,
		"session": session_data,
	}))


func _exit_tree() -> void:
	_voice_send_active = false
	_log_voice_summary()
	_log_summary()
	if _session != null:
		_session.close()
	_stop_latency_proxy()
	_stop_node_relay()


# --- Node.js relay child process -------------------------------------------

# `--with-relay` runs the real production relay (relay/dist/server.js), the same
# binary headset clients connect to, so the simulated opponent exercises the
# exact server build.
func _start_node_relay() -> bool:
	var relay_script := ProjectSettings.globalize_path("res://relay/dist/server.js")
	if not FileAccess.file_exists(relay_script):
		push_error("OnlineBotMain: relay/dist/server.js is missing; run `cd relay && npm ci && npm run build`")
		return false
	_relay_pid_path = "%s%d.pid" % [RELAY_PID_PREFIX, _port]
	_clear_stale_relay()
	# A child that loses a bind race exits immediately, while a plain
	# OS.create_process() would still return a pid and the bot would silently
	# connect to whatever old relay already owns the port. Probe first.
	var probe := PacketPeerUDP.new()
	if probe.bind(_port, _bind) != OK:
		probe.close()
		push_error("OnlineBotMain: relay port %d is already in use; stop the stale relay process first" % _port)
		return false
	probe.close()
	var pid := OS.create_process(OS.get_environment("PINGPONG_NODE") if not OS.get_environment("PINGPONG_NODE").is_empty() else "node",
			PackedStringArray([relay_script, "--port=%d" % _port, "--bind=%s" % _bind,
				"--parent-pid=%d" % OS.get_process_id()]))
	if pid <= 0:
		push_error("OnlineBotMain: cannot start the Node relay (is Node.js installed?)")
		return false
	_relay_pid = pid
	_write_relay_pid(pid)
	OS.delay_msec(150)
	if not OS.is_process_running(pid):
		_stop_node_relay()
		push_error("OnlineBotMain: the Node relay failed to start on port %d (check the relay build and port)" % _port)
		return false
	print("RELAY_SPAWNED ", JSON.stringify({"pid": pid, "port": _port, "bind": _bind, "server": relay_script, "parent_pid": OS.get_process_id()}))
	return true


func _clear_stale_relay() -> void:
	if not FileAccess.file_exists(_relay_pid_path):
		return
	var file := FileAccess.open(_relay_pid_path, FileAccess.READ)
	if file == null:
		return
	var stale_pid := int(file.get_line().strip_edges())
	file.close()
	_remove_relay_pid_file()
	if stale_pid <= 0:
		return
	# This file is written only by a previous _start_node_relay() on this exact
	# port, so the pid is ours, not an unrelated process. Do not use
	# OS.is_process_running() here: Godot only considers its own children, and
	# a relay left by an older bot is intentionally not our child.
	print("RELAY_CLEANUP ", JSON.stringify({"pid": stale_pid, "port": _port}))
	_terminate_process(stale_pid)
	OS.delay_msec(200)


func _terminate_process(pid: int) -> void:
	# OS.kill() only accepts children of this Godot process. A relay left by an
	# older bot run is not our child, so use the OS utility for that case.
	if OS.get_name() == "Windows":
		OS.execute("taskkill", PackedStringArray(["/PID", str(pid), "/F"]))
	else:
		OS.execute("kill", PackedStringArray(["-TERM", str(pid)]))


func _write_relay_pid(pid: int) -> void:
	var file := FileAccess.open(_relay_pid_path, FileAccess.WRITE)
	if file == null:
		return
	file.store_line(str(pid))
	file.close()


func _remove_relay_pid_file() -> void:
	if _relay_pid_path.is_empty():
		return
	DirAccess.remove_absolute(ProjectSettings.globalize_path(_relay_pid_path))


func _stop_node_relay() -> void:
	if _relay_pid <= 0:
		return
	var pid := _relay_pid
	_terminate_process(pid)
	var deadline := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline and OS.is_process_running(pid):
		OS.delay_msec(20)
	_relay_pid = -1
	_remove_relay_pid_file()
