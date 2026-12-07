extends SceneTree

var checks := 0
var failures := 0
var relay
var host
var guest

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	checks += 1
	if ok:
		print("PASS: ", label)
	else:
		failures += 1
		printerr("FAIL: ", label)

# The relay is a real process: WELCOME, POINT and reconnect timers advance on
# wall time, so those waits are measured on the clock instead of in frames.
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


func _menu_has_room(menu, room_code: int) -> bool:
	for entry in menu.get_room_list():
		if int(entry.get("code", 0)) == room_code:
			return true
	return false

func _run() -> void:
	relay = TestRelay.new()
	if not relay.start():
		quit(1)
		return
	OS.set_environment("PINGPONG_RELAY", "127.0.0.1:%d" % relay.port)
	var packed := load("res://scenes/main.tscn") as PackedScene
	host = packed.instantiate()
	guest = packed.instantiate()
	root.add_child(host)
	root.add_child(guest)
	await process_frame
	await process_frame
	host._menu.pingball_mode = 1
	host._menu.voice_enabled = false
	host._on_online_host_requested(1, "right", "")
	var host_ready := await _wait_until(func(): return host._online_session != null and host._online_session.connected, 120)
	_check(host_ready, "host main scene joins relay")
	var host_room: int = host._online_session.room_code
	_check(host_room >= 1000 and host_room <= 9999, "relay assigns a four-digit host room code")
	var waiting_snapshot := await _wait_until_wall(func():
		return host._online_match != null and host._online_match._last_match_seq >= 0, 3.0)
	_check(waiting_snapshot, "host receives the server WAITING snapshot before a guest joins")
	_check(host._online_match != null and not host._online_match._started
			and not host._remote_player.visible_state,
			"WAITING snapshot does not start gameplay or show the remote paddle")
	_check(host._hud.get_status_text() == I18n.t("online.waiting_opponent")
			and host._hud.get_sub_text().contains(I18n.tf("online.room_code", [host_room])),
			"lobby shows the relay-assigned room code before a guest joins")
	host._menu.show_menu(false, GameMenu.Page.ONLINE)
	host._menu.set_online_tab(GameMenu.OnlineTab.JOIN)
	_check(await _wait_until_wall(func(): return _menu_has_room(host._menu, host_room), 6.0),
			"join tab fetches the live room list from the relay")
	host._menu.hide_menu()
	guest._on_online_join_requested(1, "right", host_room, "")
	var both_ready := await _wait_until_wall(func():
		return guest._online_session != null and guest._online_session.connected \
			and host._online_match != null and host._online_match.phase == OnlineMatch.Phase.WAITING_SERVE \
			and guest._online_match != null and guest._online_match.phase == OnlineMatch.Phase.WAITING_SERVE, 300)
	_check(both_ready, "both main scenes reach online serve state")
	_check(not host._hud._notice_root.visible and not guest._hud._notice_root.visible,
			"online serve/rally states do not occupy the net notice like single-player")
	_check(host.online_mode and guest.online_mode, "both scenes enter online mode")
	_check(host._menu.visible == false and guest._menu.visible == false, "single-player menu stays hidden")
	_check(host._remote_player.visible_state and guest._remote_player.visible_state, "remote paddles visible")
	var host_remote_pose: Transform3D = host._remote_player.get_visual_pose()
	var guest_remote_pose: Transform3D = guest._remote_player.get_visual_pose()
	_check(host_remote_pose.origin.is_finite() and guest_remote_pose.origin.is_finite()
			and host._remote_player.has_pose and guest._remote_player.has_pose,
			"remote paddle poses are finite and present")
	_check(host._hud._score_label.visible and guest._hud._score_label.visible, "online scores visible")
	_check(host._online_match.pingball_mode == 1, "online menu applies PingBall mode")
	_check(not host._online_match.voice_enabled, "online menu applies voice toggle")
	_check(host._ball.visible and not host._ball.active and host._ball.is_mesh_visible(),
			"host serve ball waiting in hand with its mesh visible")
	var guest_has_serve_ball := func():
		return guest._ball.visible and not guest._ball.active and guest._ball.is_mesh_visible()
	_check(await _wait_until_wall(guest_has_serve_ball, 1.0),
			"guest sees remote serve ball waiting at the streamed anchor with its mesh visible")
	host._online_match._send_local_paddle()
	for _i in range(8):
		await process_frame
	_check(guest._remote_player.has_pose, "guest main scene receives host paddle")
	host._ball.set_physics_process(false)
	guest._ball.set_physics_process(false)
	var score_events := [0]
	host._online_match.point_scored.connect(func(_scores, _games, _reason): score_events[0] += 1)
	host._ball.apply_network_state(Vector3(-1.1, 1.1, 0.1), Vector3(6.0, -1.0, 0.0),
			Vector3(0.0, 10.0, 0.0), true)
	host._online_match.phase = OnlineMatch.Phase.WAITING_SERVE
	host._online_match._on_local_hit(host._human.paddle, Vector3(-1.1, 1.1, 0.1), 3.0, Vector3.RIGHT)
	var mirrored := await _wait_until(func(): return guest._online_match._local_authority, 60)
	_check(mirrored, "guest assumes authority after host serve hit")
	_check(guest._ball.global_position.distance_to(Vector3(1.1, 1.1, -0.1)) < 0.01,
			"guest ball state is in its mirrored local frame")
	guest._online_match._on_local_table_bounce(Vector3(0.7, GameConstants.TABLE_TOP, 0.1),
			2.0, GameConstants.SIDE_AI)
	await _wait_until(func(): return host._online_match.phase == OnlineMatch.Phase.RALLY, 30)
	guest._online_match._on_local_table_bounce(Vector3(-0.7, GameConstants.TABLE_TOP, 0.1),
			2.0, GameConstants.SIDE_PLAYER)
	await _wait_until(func(): return host._online_match.scores[0] >= 0, 10)
	guest._online_match._on_local_floor(Vector3(-1.2, 0.1, 0.1), 1.4)
	await _wait_until(func(): return host._online_match.scores[0] == 1, 120)
	await _wait_until(func(): return guest._online_match.scores[0] == 1 \
		and guest._online_match.phase == OnlineMatch.Phase.POINT, 60)
	_check(host._online_match.scores == [1, 0] and guest._online_match.scores == [1, 0],
			"host score reaches the guest through MATCH state")
	_check(host._hud._score_label.text.begins_with(I18n.tf("hud.score_line", [1, 0])), "host HUD shows the local point")
	_check(guest._hud._score_label.text.begins_with(I18n.tf("hud.score_line", [0, 1])), "guest HUD shows the mirrored score")
	_check(host._online_match.phase == OnlineMatch.Phase.POINT and
			guest._online_match.phase == OnlineMatch.Phase.POINT, "both HUDs enter point pause")
	_check(host._hud._notice_root.visible and host._hud._status_label.text == I18n.t("notice.point_won"),
			"online scored point shows the single-player point-won notice")
	_check(guest._hud._notice_root.visible
			and guest._hud._status_label.text == guest._online_match._last_reason
			and guest._hud._status_label.text != I18n.t("notice.point_lost"),
			"online lost point shows only the single-player reason text")
	_check(score_events[0] == 1, "online point emits a score event for the local score sound")
	host._on_online_peer_disconnected(45_000)
	host._online_match.phase = OnlineMatch.Phase.PAUSED
	var was_peer_connected: bool = host._online_session.peer_connected
	host._online_session.peer_connected = false
	host._online_match._update_status()
	_check(host._hud.get_status_text() == I18n.t("online.opponent_disconnected")
			and host._hud.get_sub_text().contains("45"),
			"PAUSED snapshots keep the reconnect countdown visible")
	host._online_session.peer_connected = was_peer_connected
	await _wait_until(func(): return host._online_match.phase == OnlineMatch.Phase.POINT, 30)
	guest._online_session.simulate_transport_loss()
	_check(await _wait_until_wall(func(): return guest._online_session.connected, 10.0),
			"main scene auto-reconnects its UDP session")
	_check(await _wait_until_wall(func():
			return host._online_match.phase == OnlineMatch.Phase.WAITING_SERVE \
				and guest._online_match.phase == OnlineMatch.Phase.WAITING_SERVE, 8.0),
			"server resumes the main-scene match after reconnect")
	guest._online_session.simulate_transport_loss()
	_check(guest._online_match.phase == OnlineMatch.Phase.PAUSED and not guest._ball.simulation_enabled,
			"own connection loss immediately pauses local gameplay")
	guest._on_pause_requested()
	await process_frame
	_check(not guest.online_mode and guest._menu.visible,
			"pause during own reconnect returns to the mode menu")
	host._online_match.phase = OnlineMatch.Phase.GAME_OVER
	host._on_pause_requested()
	await process_frame
	_check(host.online_mode and host._menu.visible
			and host._menu.get_page() == GameMenu.Page.ONLINE_RESULT,
			"post-match pause opens the restricted result menu without disconnecting")
	_check(host._online_session != null and host._online_match != null,
			"post-match menu keeps the online session and match nodes alive")
	_check(host._menu._buttons.size() == 2
			and host._menu._buttons[GameMenu.ONLINE_RESTART_BUTTON]["caption"] == I18n.t("menu.online_rematch")
			and host._menu._buttons[GameMenu.ONLINE_LEAVE_ROOM_BUTTON]["caption"] == I18n.t("menu.online_leave_room"),
			"post-match menu offers only restart and leave-room")
	# The guest left while testing its own reconnect path above; restore the
	# client-side presence bit so this check exercises the rematch request path
	# instead of the "opponent left" fallback.
	host._online_session.peer_connected = true
	host._menu._activate_button(GameMenu.ONLINE_RESTART_BUTTON)
	await process_frame
	_check(host.online_mode and not host._menu.visible
			and host._online_match != null and host._online_match.is_rematch_requested(),
			"restart sends an explicit rematch READY without dropping the room")
	# The guest's background LEAVE can pause the synthetic server state after
	# this test manually forced GAME_OVER; keep the local final result for the
	# result-menu check so the test does not depend on relay timer ordering.
	host._online_match.phase = OnlineMatch.Phase.GAME_OVER
	host._on_pause_requested()
	await process_frame
	_check(host._menu.visible and host._menu.get_page() == GameMenu.Page.ONLINE_RESULT,
			"the result menu can be reopened while waiting for the opponent")
	host._menu._activate_button(GameMenu.ONLINE_LEAVE_ROOM_BUTTON)
	await process_frame
	_check(not host.online_mode and host._menu.visible
			and host._menu.get_page() == GameMenu.Page.ONLINE,
			"leaving the room returns to the online settings page")
	_check(host._online_session == null and host._online_match == null,
			"leaving the room tears down the online session and match nodes")
	# A failed join (for example a finished room) must leave the player on the
	# online page so they can retry another room without re-entering the menu.
	host._on_online_join_requested(1, "right", 9999, "")
	_check(await _wait_until_wall(func(): return not host.online_mode and host._menu.visible, 5.0),
			"failed join returns to the menu")
	_check(host._menu.get_page() == GameMenu.Page.ONLINE,
			"failed join keeps the online page visible for retry")
	if host._online_session != null:
		host._online_session.close()
	if guest._online_session != null:
		guest._online_session.close()
	relay.stop()
	host.queue_free()
	guest.queue_free()
	await process_frame
	print("ONLINE MAIN TEST RESULT: %d checks, %d failures" % [checks, failures])
	quit(1 if failures else 0)
