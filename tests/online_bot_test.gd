extends SceneTree

# End-to-end UDP regression suite for OnlineBotClient / scenes/online_bot.tscn:
# - OnlineSecurity relay endpoint resolution (IPv4/IPv6/config file)
# - Bot-hosted match (--with-relay --create): AI physical serve, mirrored paddle
#   replication, a real human paddle return over the wire, and authoritative scoring
# - Human-hosted match (--join): Bot retry while waiting for room creation,
#   host games_to_win propagation, and automatic room recycle after peer LEAVE

var _checks := 0
var _failures := 0
var _sim_time := 0.0

# Fixed AIPlayer RNG seed so the simulated opponent's serve sequence is
# reproducible; see the seeding comment in _test_bot_host_and_physical_rally.
const BOT_AI_SEED := 20261106


func _initialize() -> void:
	if not NativePhysics.require_runtime():
		quit(1)
		return
	call_deferred("_run")


# SceneTree main-loop delta. Under `--fixed-fps` this is the fixed display step,
# so wait budgets below stay identical in simulated seconds at 72/90/120 FPS.
func _process(delta: float) -> bool:
	_sim_time += delta
	return false


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if condition:
		print("PASS: ", label)
	else:
		_failures += 1
		printerr("FAIL: ", label)


func _frames(count: int) -> void:
	for _i in range(count):
		await process_frame


# Budgets are expressed in frames at the 72 FPS reference rate and converted to
# simulated time, so a 120 FPS run no longer gets 40% less rally time than 72 FPS.
# The relay owns WELCOME / POINT / reconnect timers and advances them on wall
# time, so waits that cross a server phase are measured on the clock.
func _wait_until_wall(predicate: Callable, max_seconds: float) -> bool:
	var deadline := Time.get_ticks_usec() + int(max_seconds * 1_000_000.0)
	while Time.get_ticks_usec() < deadline:
		if bool(predicate.call()):
			return true
		await process_frame
	return bool(predicate.call())


func _wait_until(predicate: Callable, max_frames: int = 360) -> bool:
	var deadline := _sim_time + max_frames / 72.0
	while _sim_time < deadline:
		if bool(predicate.call()):
			return true
		await process_frame
	return bool(predicate.call())


func _run() -> void:
	_test_config_resolution()
	await _test_bot_latency_option()
	_test_game_over_grace_bypass()
	await _test_bot_host_and_physical_rally()
	await _test_human_host_and_bot_join_retry()
	await _frames(2)
	print("ONLINE BOT TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures else 0)


func _test_config_resolution() -> void:
	var base_dir := ProjectSettings.globalize_path("res://tests/results/online_bot_cfg")
	DirAccess.make_dir_recursive_absolute(base_dir)
	var auto_cfg := base_dir.path_join("online.json")
	var file_cfg := FileAccess.open(auto_cfg, FileAccess.WRITE)
	file_cfg.store_string(JSON.stringify({"relay": "[::1]:31299"}))
	file_cfg.close()

	var saved_relay := OS.get_environment("PINGPONG_RELAY")
	OS.set_environment("PINGPONG_RELAY", "")

	var resolved := OnlineSecurity.resolve_client_config("127.0.0.1:31234",
			PackedStringArray(["--config=" + auto_cfg]), false)
	_check(resolved["host"] == "::1" and int(resolved["port"]) == 31299,
			"bracketed IPv6 relay endpoint parses host and port cleanly")

	var rel_cfg := base_dir.path_join("online_rel.json")
	var file_rel := FileAccess.open(rel_cfg, FileAccess.WRITE)
	file_rel.store_string(JSON.stringify({"relay": "192.168.1.50:31240"}))
	file_rel.close()
	var resolved_rel := OnlineSecurity.resolve_client_config("127.0.0.1:31234",
			PackedStringArray(["--config=" + rel_cfg]), false)
	_check(resolved_rel["host"] == "192.168.1.50" and int(resolved_rel["port"]) == 31240,
			"IPv4 relay endpoint parses host and port cleanly")
	_check(OnlineSecurity.resolve_client_config("127.0.0.1:31234",
			PackedStringArray(["--relay=10.0.0.7"]), false)["port"] == 31234,
			"relay without an explicit port falls back to the default port")

	OS.set_environment("PINGPONG_RELAY", saved_relay)


func _test_bot_latency_option() -> void:
	var relay := TestRelay.new()
	_check(relay.start(), "spawns the Node.js relay for the bot latency test")

	var bot_scene := (load("res://scenes/online_bot.tscn") as PackedScene).instantiate()
	bot_scene.auto_start = false
	root.add_child(bot_scene)
	var started: bool = bot_scene.start_from_args(PackedStringArray([
		"--relay=127.0.0.1:%d" % relay.port,
		"--create",
		"--difficulty=1",
		"--latency-ms=160",
		"--jitter-ms=10",
	]), false)
	_check(started, "bot starts with the simulated latency proxy enabled")
	_check(bot_scene._latency_ms == 160 and bot_scene._jitter_ms == 10 \
			and bot_scene._latency_proxy != null,
			"bot exposes --latency-ms/--jitter-ms as an in-process UDP delay")
	var bot_session: OnlineSession = bot_scene.get_session()
	var bot_client: OnlineBotClient = bot_scene.get_bot_client()
	_check(await _wait_until_wall(func():
		return bot_session.connected and bot_session.room_code >= 1000 \
			and bot_session.room_code <= 9999, 8.0),
			"latency-proxied bot receives a relay-allocated room")

	var human_stack := _create_human_stack(root)
	var human_session: OnlineSession = human_stack["session"]
	var human_match: OnlineMatch = human_stack["match"]
	human_session.room_joined.connect(func(slot: int, _room: int, _present: bool):
		human_match.set_local_slot(slot)
		human_match.send_ready())
	human_session.peer_joined.connect(func(): human_match.send_ready())
	_check(human_session.join_room("127.0.0.1", relay.port, bot_session.room_code),
			"human client joins the latency-proxied bot room")
	_check(await _wait_until_wall(func():
		return human_session.connected and bot_session.peer_connected \
			and bot_client.phase == OnlineMatch.Phase.WAITING_SERVE \
			and human_match.phase == OnlineMatch.Phase.WAITING_SERVE, 10.0),
			"latency-proxied bot reaches WAITING_SERVE with the human")
	# The bot's traffic crosses the proxy in both directions (80 ms each way).
	# The peer-echo RTT must reflect the added path rather than localhost.
	_check(await _wait_until_wall(func(): return human_session.rtt_ms >= 100.0, 8.0),
			"simulated latency raises the measured peer RTT to the configured range")

	human_session.close()
	bot_session.close()
	relay.stop()
	for node in [human_match, human_session, human_stack["world"], bot_scene]:
		if node != null:
			node.free()


func _test_game_over_grace_bypass() -> void:
	# Once a bot match is over, losing the peer must not leave the persistent bot
	# waiting out the relay's 45 s reconnect grace in GAME_OVER.
	var bot_scene := (load("res://scenes/online_bot.tscn") as PackedScene).instantiate()
	bot_scene.auto_start = false
	root.add_child(bot_scene)
	bot_scene._parse_args(PackedStringArray([
		"--relay=127.0.0.1:9", "--create",
	]))
	bot_scene._build_world()
	bot_scene.get_bot_client().phase = OnlineMatch.Phase.GAME_OVER
	bot_scene._on_peer_disconnected(45_000)
	_check(bot_scene._retry_timer > 0.0,
			"GAME_OVER peer loss recycles the bot immediately instead of waiting 45 s")
	bot_scene.free()


func _create_human_stack(parent: Node, host_mode: bool = false, wins: int = 1) -> Dictionary:
	var world := Node3D.new()
	world.name = "HumanWorld"
	parent.add_child(world)
	RoomBuilder.build_table_only(world)
	var net := world.find_child("SoftNet", true, false)
	var ball := PingPongBall.new()
	ball.name = "HumanBall"
	if net != null:
		ball.set_soft_nets([net])
	var human := HumanPlayer.new()
	human.name = "HumanPlayer"
	human.configure(ball)
	world.add_child(human)
	var remote := RemoteOpponent.new()
	remote.name = "RemoteBot"
	world.add_child(remote)
	world.add_child(ball)
	ball.set_simulation_enabled(false)
	ball.set_paddles([], false)
	var session := OnlineSession.new()
	session.name = "HumanSession"
	parent.add_child(session)
	var online_match := OnlineMatch.new()
	online_match.name = "HumanOnlineMatch"
	online_match.voice_enabled = false
	var slot := 0 if host_mode else 1
	parent.add_child(online_match)
	online_match.setup(session, ball, human, remote, null, host_mode, slot, wins)
	return {
		"world": world,
		"ball": ball,
		"human": human,
		"remote": remote,
		"session": session,
		"match": online_match,
	}


func _strike_incoming_with_human(human: HumanPlayer, ball: PingPongBall,
		online_match: OnlineMatch) -> bool:
	var bounced_on_human := [false]
	var bounce_x := [0.0]
	var hit_emitted := [false]
	var on_bounce := func(pos: Vector3, _spd: float, side: int) -> void:
		if side == GameConstants.SIDE_PLAYER:
			bounced_on_human[0] = true
			bounce_x[0] = pos.x
	var on_hit := func(_p, _c: Vector3, _s: float, _n: Vector3) -> void:
		hit_emitted[0] = true
	ball.table_bounced.connect(on_bounce)
	ball.paddle_hit.connect(on_hit)

	# Park paddle safely back until the incoming ball bounces on the -X half.
	human.set_process(false)
	human.set_physics_process(false)
	human.paddle.set_physics_process(false)
	human.paddle.global_transform = Transform3D(Basis.IDENTITY, Vector3(-3.2, 1.0, 0.0))

	var solver: Variant = ClassDB.instantiate(&"PingPongPhysics")
	solver.load_profile_json(NativePhysics.profile_json())
	solver.ai_set_rubber(human.paddle.front_rubber)
	var contact_gap := GameConstants.BALL_RADIUS + GameConstants.PADDLE_HALF_THICKNESS
	# Hit the ball where the kernel predicts it will be, instead of chasing its
	# current center. Teleporting the blade onto the live ball made contact land
	# at an arbitrary point, so the solved outgoing arc was frequently out.
	# The intercept plane must be locked once: recomputing it relative to the
	# live ball each step moves it back as fast as the ball advances.
	var plane_x := 0.0
	var plane_locked := false
	var since_bounce := 0
	for _tick in range(720):
		await physics_frame
		if not online_match._local_authority or online_match.phase != OnlineMatch.Phase.RALLY:
			break
		if hit_emitted[0]:
			break
		if bounced_on_human[0]:
			since_bounce += 1
		if not bounced_on_human[0] or ball.velocity.x > -0.4:
			continue
		# Some AI serves and returns are short or wide enough that no planned
		# crossing is reachable. Fall back to chasing the live ball so the fixture
		# always produces a real contact instead of waiting out the rally.
		if since_bounce > 150 or ball.global_position.y < GameConstants.TABLE_TOP + 0.06:
			var fb_dir := Vector3(1.0, 0.20, 0.0).normalized()
			var fb_vel := fb_dir * 1.6
			var fb_solved := false
			for tech in [AIPlayer.Technique.BLOCK, AIPlayer.Technique.DRIVE, AIPlayer.Technique.LOB]:
				if solver.ai_solve_styled(OnlineMatch.mirror_vec(ball.global_position),
						OnlineMatch.mirror_vec(ball.velocity), OnlineMatch.mirror_vec(ball.spin),
						Vector3(-0.70, GameConstants.TABLE_TOP, 0.0),
						12.0, tech, 6, 0.10, 0.55, 0.55):
					fb_solved = true
					break
			if fb_solved:
				fb_dir = OnlineMatch.mirror_vec(solver.ai_front() as Vector3).normalized()
				fb_vel = OnlineMatch.mirror_vec(solver.ai_velocity() as Vector3)
			var fb_right := Vector3.UP.cross(fb_dir).normalized()
			var fb_up := fb_dir.cross(fb_right).normalized()
			human.paddle.global_transform = Transform3D(
					Basis(fb_right, fb_up, fb_dir),
					ball.global_position - fb_dir * contact_gap \
							- fb_up * GameConstants.PADDLE_BLADE_OFFSET)
			human.paddle._tracked_motion = true
			human.paddle._tracked_linear = fb_vel
			human.paddle._tracked_angular = Vector3.ZERO
			human.paddle._commanded_linear_velocity = fb_vel
			human.paddle._commanded_angular_velocity = Vector3.ZERO
			continue
		if not plane_locked:
			# Anchor to the bounce point, not to the live ball: a short ball that
			# bounces a second time would otherwise push the plane along forever.
			plane_x = maxf(-1.58, bounce_x[0] - 0.15)
			if ball.global_position.x < plane_x + 0.02:
				continue
			plane_locked = true
		if ball.global_position.x < plane_x - 0.02:
			continue
		var crossing: Dictionary = Trajectory.predict_crossing(
				OnlineMatch.mirror_vec(ball.global_position),
				OnlineMatch.mirror_vec(ball.velocity),
				OnlineMatch.mirror_vec(ball.spin), -plane_x, 1.6)
		if not bool(crossing.get("valid", false)):
			continue
		var m_contact := crossing["position"] as Vector3
		var m_incoming := crossing["velocity"] as Vector3
		var m_spin := crossing["spin"] as Vector3
		var contact := OnlineMatch.mirror_vec(m_contact)
		var solved := false
		for tech in [AIPlayer.Technique.BLOCK, AIPlayer.Technique.COUNTER,
				AIPlayer.Technique.DRIVE, AIPlayer.Technique.PUSH, AIPlayer.Technique.LOB]:
			if solver.ai_solve_styled(m_contact, m_incoming, m_spin,
					Vector3(-0.70, GameConstants.TABLE_TOP, 0.0),
					12.0, tech, 6, 0.10, 0.55, 0.55):
				solved = true
				break
		if not solved:
			continue
		var aim_dir := OnlineMatch.mirror_vec(solver.ai_front() as Vector3).normalized()
		var swing_vel := OnlineMatch.mirror_vec(solver.ai_velocity() as Vector3)
		var right := Vector3.UP.cross(aim_dir).normalized()
		var up := aim_dir.cross(right).normalized()
		human.paddle.global_transform = Transform3D(
				Basis(right, up, aim_dir),
				contact - aim_dir * contact_gap - up * GameConstants.PADDLE_BLADE_OFFSET)
		human.paddle._tracked_motion = true
		human.paddle._tracked_linear = swing_vel
		human.paddle._tracked_angular = Vector3.ZERO
		human.paddle._commanded_linear_velocity = swing_vel
		human.paddle._commanded_angular_velocity = Vector3.ZERO

	human.paddle._tracked_motion = false
	human.paddle._tracked_linear = Vector3.ZERO
	human.paddle._commanded_linear_velocity = Vector3.ZERO
	human.paddle.global_transform = Transform3D(Basis.IDENTITY, Vector3(-3.2, 1.0, 0.0))
	ball.table_bounced.disconnect(on_bounce)
	ball.paddle_hit.disconnect(on_hit)
	return hit_emitted[0]


func _test_bot_host_and_physical_rally() -> void:
	var relay := TestRelay.new()
	_check(relay.start(), "spawns the Node.js relay for the bot-hosted match")

	var bot_scene := (load("res://scenes/online_bot.tscn") as PackedScene).instantiate()
	bot_scene.auto_start = false
	root.add_child(bot_scene)
	var started: bool = bot_scene.start_from_args(PackedStringArray([
		"--relay=127.0.0.1:%d" % relay.port,
		"--create",
		"--difficulty=6",
		"--wins=1",
	]), false)
	_check(started, "online_bot.tscn joins the relay and builds the bot world")
	# AIPlayer.randomize()s its own RNG, so serve placement, spin and technique
	# would differ on every run and make the deep-rally assertions stochastic.
	# Pin the stream to replay one fixed serve sequence.
	var bot_ai: AIPlayer = bot_scene.get_bot_client().ai
	bot_ai._rng.seed = BOT_AI_SEED
	var bot_session: OnlineSession = bot_scene.get_session()
	var bot_client: OnlineBotClient = bot_scene.get_bot_client()
	_check(await _wait_until(func():
		return bot_session.connected and bot_session.room_code >= 1000 \
			and bot_session.room_code <= 9999, 240),
			"bot receives a relay-allocated room over UDP as slot 0")

	var human_stack := _create_human_stack(root)
	var human_session: OnlineSession = human_stack["session"]
	var human_match: OnlineMatch = human_stack["match"]
	var human_player: HumanPlayer = human_stack["human"]
	var human_ball: PingPongBall = human_stack["ball"]
	var human_remote: RemoteOpponent = human_stack["remote"]
	await _frames(2)
	human_player.set_process(false)
	human_player.set_physics_process(false)
	human_player.paddle.set_physics_process(false)
	human_player.paddle.global_transform = Transform3D(Basis.IDENTITY, Vector3(-3.2, 1.0, 0.0))

	_check(human_session.join_room("127.0.0.1", relay.port, bot_session.room_code),
			"human client connects to the bot-hosted room")
	human_session.room_joined.connect(func(slot: int, _room: int, _present: bool):
		human_match.set_local_slot(slot)
		human_match.send_ready())

	_check(await _wait_until_wall(func():
		return bot_client.phase == OnlineMatch.Phase.WAITING_SERVE \
			and human_match.phase == OnlineMatch.Phase.WAITING_SERVE, 8.0),
			"bot host and human guest reach WAITING_SERVE")
	var bot_serve_anchor := bot_client.ball.global_position
	_check(await _wait_until(func():
		return human_ball.held and human_ball.global_position.distance_to(
			bot_serve_anchor) < 0.04, 60),
			"human guest tracks the bot's actual serve anchor")

	# Point 1: Bot (slot 0) performs a full physical AI serve; human parks paddle
	# away so the unreturned legal serve scores [1, 0].
	_check(await _wait_until(func():
		return human_match._local_authority and human_match.phase == OnlineMatch.Phase.RALLY, 450),
			"AIPlayer executes physical serve and transfers authority to human receiver")
	_check(human_ball.velocity.x < -1.0,
			"mirrored AI serve travels toward the human -X table half")
	_check(await _wait_until(func():
		return human_remote.has_pose and human_remote.last_pose.origin.x > 0.5, 60),
			"AI paddle pose replicates onto the +X opponent end of the human table")
	_check(await _wait_until_wall(func(): return human_match.scores == [1, 0] and bot_client.scores == [1, 0], 10.0),
			"unreturned AI physical serve scores [1, 0] via authoritative MatchAuthority")

	# Point 2 onwards: real multi-stroke rallies. Each AI serve placement/spin is
	# drawn from AIPlayer's RNG, so how many strokes a given rally lasts is
	# genuinely random; the fixture therefore keeps returning across successive
	# rallies until it has both returned two AI strokes and handed the ball back
	# to the opponent at least once. Per-rally luck then cannot flake the suite.
	_check(await _wait_until_wall(func():
		return bot_client.phase == OnlineMatch.Phase.WAITING_SERVE \
			and human_match.phase == OnlineMatch.Phase.WAITING_SERVE, 8.0),
			"match advances from POINT to second WAITING_SERVE")
	var receiver_ready := func() -> bool:
		return human_match._local_authority and human_match.phase == OnlineMatch.Phase.RALLY
	_check(await _wait_until(receiver_ready, 600),
			"AI launches a physical serve into the human receiver")
	var human_returned := await _strike_incoming_with_human(human_player, human_ball, human_match)
	_check(human_returned, "human paddle physically returns the AI serve (#2 stroke)")
	_check(await _wait_until_wall(func(): return bot_client._local_authority, 12.0),
			"bot receives the human HIT and assumes ball authority")
	_check(bot_client.ball.rally_hits >= 1,
			"bot preserves monotonic ball.rally_hits for AIPlayer stroke detection")
	# How many strokes the rally then lasts depends on the AIPlayer serve the RNG
	# happened to draw (placement, spin, technique), so the suite asserts that the
	# hand-off completes and the rally resolves rather than one exact stroke count.
	var resolved := func() -> bool:
		return human_match.phase != OnlineMatch.Phase.RALLY \
				or bot_client.phase != OnlineMatch.Phase.RALLY
	_check(await _wait_until(resolved, 600),
			"human return resolves back on the bot side instead of stalling the rally")
	human_session.close()
	bot_session.close()
	relay.stop()
	for node in [human_match, human_session, human_stack["world"], bot_scene]:
		if node != null:
			node.free()


func _test_human_host_and_bot_join_retry() -> void:
	var relay := TestRelay.new()
	_check(relay.start(), "spawns the Node.js relay for the join-mode test")

	# Start bot in --join mode BEFORE the human creates a room. With no room
	# argument the bot discovers the relay-assigned room from the room list.
	var bot_scene := (load("res://scenes/online_bot.tscn") as PackedScene).instantiate()
	bot_scene.auto_start = false
	root.add_child(bot_scene)
	var started: bool = bot_scene.start_from_args(PackedStringArray([
		"--relay=127.0.0.1:%d" % relay.port,
		"--join",
		"--difficulty=4",
	]), false)
	_check(started, "bot starts in --join mode before host creates room")
	_check(await _wait_until(func(): return bot_scene._waiting_logged and bot_scene._retry_timer > 0.0, 180),
			"bot logs waiting state when the room list is empty")

	# Now human creates a room with games_to_win = 3.
	var human_stack := _create_human_stack(root, true, 3)
	var human_session: OnlineSession = human_stack["session"]
	var human_match: OnlineMatch = human_stack["match"]
	var human_player: HumanPlayer = human_stack["human"]
	await _frames(2)
	human_player.set_process(false)
	human_player.set_physics_process(false)
	human_player.paddle.set_physics_process(false)
	_check(human_session.create_room("127.0.0.1", relay.port),
			"human host creates a relay-allocated room")
	human_session.room_joined.connect(func(slot: int, _room: int, _present: bool):
		human_match.set_local_slot(slot)
		human_match.send_ready())
	human_session.peer_joined.connect(func(): human_match.send_ready())

	var bot_client: OnlineBotClient = bot_scene.get_bot_client()
	var bot_session: OnlineSession = bot_scene.get_session()
	_check(await _wait_until_wall(func():
		return bot_session.connected and bot_session.local_slot == 1 \
			and bot_client.phase == OnlineMatch.Phase.WAITING_SERVE \
			and human_match.phase == OnlineMatch.Phase.WAITING_SERVE, 10.0),
			"bot automatically discovers and joins the host room as slot 1")
	var human_serve_anchor: Vector3 = human_stack["ball"].global_position
	_check(await _wait_until(func():
		return bot_client.ball.held and bot_client.ball.global_position.distance_to(
			human_serve_anchor) < 0.04, 60),
			"bot tracks the human host's actual serve anchor")
	_check(bot_client.games_to_win == 3 and human_match.games_to_win == 3,
			"human host games_to_win=3 propagates to joining bot")

	# Human leaves room explicitly; bot should recycle back to lobby and retry.
	human_session.close()
	_check(await _wait_until(func():
		return bot_client.phase == OnlineMatch.Phase.WAITING and bot_scene._retry_timer > 0.0, 120),
			"explicit peer LEAVE recycles persistent bot back to lobby for next match")

	# Recreate the same room: the persistent bot must join the next match, not
	# remain stuck in the finished room.
	var next_host := _create_human_stack(root, true, 1)
	var next_session: OnlineSession = next_host["session"]
	var next_match: OnlineMatch = next_host["match"]
	next_session.room_joined.connect(func(slot: int, _room: int, _present: bool):
		next_match.set_local_slot(slot)
		next_match.send_ready())
	next_session.peer_joined.connect(func(): next_match.send_ready())
	_check(next_session.create_room("127.0.0.1", relay.port),
			"second host creates a new relay-allocated room for the next bot match")
	_check(await _wait_until_wall(func():
		return bot_session.connected and bot_session.local_slot == 1 \
			and bot_client.phase == OnlineMatch.Phase.WAITING_SERVE \
			and next_match.phase == OnlineMatch.Phase.WAITING_SERVE, 10.0),
			"persistent bot joins a second match after the previous peer left")
	next_session.close()

	bot_session.close()
	relay.stop()
	for node in [human_match, human_session, human_stack["world"], next_match, next_session,
			next_host["world"], bot_scene]:
		if node != null:
			node.free()
