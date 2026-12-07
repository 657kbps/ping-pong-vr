extends Node3D

# Ping Pong VR
# ------------
# OpenXR-only table tennis. Headless simulation is for automated tests.

var vr_active := false
var test_mode := false
var difficulty := 2

var _xr_interface: XRInterface
var _room: Node3D
var _sound: SoundBank
var _hud: GameHUD
var _human: HumanPlayer
var _ai: AIPlayer
var _ball: PingPongBall
var _match: MatchController
var _menu = null
var _test_range = null
var online_mode := false
var _online_session = null
var _online_match = null
var _remote_player = null
var _logger = null
var _pending_join_room := 0
var _performance_config: Dictionary = {}

const XR_RENDER_SCALE := 1.0
const FOVEATION_LEVEL := 1
const FOVEATION_ENABLED := true
const TEST_RANGE_SCRIPT := preload("res://scripts/test_range.gd")
const DEBUG_LOGGER_SCRIPT := preload("res://scripts/debug_logger.gd")
const ARENA_SCENE := preload("res://scenes/arena.tscn")
const REMOTE_OPPONENT_SCRIPT := preload("res://scripts/online/remote_opponent.gd")
const ONLINE_SESSION_SCRIPT := preload("res://scripts/online/online_session.gd")
const ONLINE_MATCH_SCRIPT := preload("res://scripts/online/online_match.gd")


func _ready() -> void:
	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	test_mode = AppBuild.diagnostics_allowed() and (args.has("--test-range") or args.has("--lab"))
	var performance_path := "user://performance.json"
	if OS.has_feature("android"):
		performance_path = AppBuild.android_files_dir().path_join("performance.json")
	if AppBuild.diagnostics_allowed() and FileAccess.file_exists(performance_path):
		var config = JSON.parse_string(FileAccess.get_file_as_string(performance_path))
		if config is Dictionary:
			_performance_config = config
	# A diagnostic APK keeps live input and shipping quality settings even when
	# an older automated performance run left overrides on the device.
	if AppBuild.diagnostics_allowed() and args.has("--device-diagnostics"):
		_performance_config = {"interactive": true, "fixed_view": false,
			"physics_telemetry": true, "physics_collision_capture": true}
		print("DEVICE_DIAGNOSTICS active; saved performance overrides ignored; live input and default XR quality")
	# Apply opt-in capture before ball/paddle construction can initialize telemetry.
	if _performance_config.has("physics_telemetry"):
		ProjectSettings.set_setting(PhysicsTelemetry.ENABLE_SETTING, bool(_performance_config["physics_telemetry"]))
	if _performance_config.has("physics_collision_capture"):
		ProjectSettings.set_setting("physics/telemetry/collision_capture", bool(_performance_config["physics_collision_capture"]))
	_initialize_xr()
	if not vr_active and DisplayServer.get_name() != "headless":
		push_error("OpenXR is required. Start your headset runtime before launching Ping Pong VR.")
		get_tree().quit(1)
		return
	if not NativePhysics.require_runtime():
		push_error("Rust physics GDExtension is required; rebuild addons/pingpong_physics.")
		get_tree().quit(1)
		return
	_build_world()
	_connect_signals()
	if test_mode:
		_test_range.start()
	else:
		_match.prepare_menu()
		_menu.show_menu(false)
	print("PingPongVR ready. Mode: %s%s  |  AI difficulty: %s" % [
		"OpenXR" if vr_active else "Headless validation",
		" / TEST RANGE" if test_mode else "",
		_ai.get_difficulty_name() if _ai != null else "LAB"
	])
	print("PHYSICS_BACKEND ", JSON.stringify({"native_available": NativePhysics.available(),
		"ball_backend": "rust",
		"profile_id": NativePhysics.value("profile_id", "default")}))
	if not _performance_config.is_empty():
		var probe := preload("res://scripts/performance_probe.gd").new()
		probe.configure(self, _performance_config)
		add_child(probe)


func _exit_tree() -> void:
	if _online_session != null and is_instance_valid(_online_session):
		_online_session.close()
	if _sound != null and is_instance_valid(_sound):
		_sound.stop_all()
	if vr_active and _xr_interface != null:
		if _xr_interface.is_initialized():
			_xr_interface.uninitialize()


func _initialize_xr() -> void:
	_xr_interface = XRServer.find_interface("OpenXR")
	if _xr_interface != null and DisplayServer.get_name() != "headless":
		var openxr := _xr_interface as OpenXRInterface
		if openxr != null:
			if not openxr.session_begun.is_connected(_on_xr_session_begun):
				openxr.session_begun.connect(_on_xr_session_begun)
			# Keep the native stereo resolution for ball edges, text and markings.
			var render_scale := clampf(float(_performance_config.get("render_scale", XR_RENDER_SCALE)), 0.25, 1.5)
			openxr.render_target_size_multiplier = render_scale
			print("XR render scale: %.3f" % render_scale)
		if not _xr_interface.is_initialized():
			_xr_interface.initialize()
		vr_active = _xr_interface.is_initialized()

	var viewport := get_viewport()
	# The root viewport enables 3D mouse physics picking by default in some
	# Godot builds. Godot disables it automatically for stereo rendering and
	# prints a warning on every launch; this project uses real paddle/ball
	# physics bodies and never needs the built-in mouse picker.
	viewport.physics_object_picking = false
	viewport.physics_object_picking_sort = false
	viewport.use_xr = vr_active
	if vr_active:
		Engine.max_fps = 0
		# Compatibility renders foveation through the runtime's scaled-bin
		# swapchain; VRS is a Vulkan/Forward+ path and must stay disabled there.
		if RenderingServer.get_current_rendering_method() != "gl_compatibility" and FOVEATION_ENABLED:
			viewport.vrs_mode = Viewport.VRS_XR
		else:
			viewport.vrs_mode = Viewport.VRS_DISABLED
		if bool(_performance_config.get("vrs_xr", false)):
			viewport.vrs_mode = Viewport.VRS_XR
		if FOVEATION_ENABLED:
			_configure_foveation()
		print("OpenXR initialized. Stereo XR viewport enabled.")


func _on_xr_session_begun() -> void:
	var openxr := _xr_interface as OpenXRInterface
	if openxr == null:
		return
	var rates := openxr.get_available_display_refresh_rates()
	if rates.has(90.0):
		openxr.set_display_refresh_rate(90.0)
	else:
		push_warning("OpenXR runtime does not advertise 90 Hz: %s" % [rates])
	# Sustained high remains under runtime thermal control; do not use boost.
	openxr.set_cpu_level(OpenXRInterface.PERF_SETTINGS_LEVEL_SUSTAINED_HIGH)
	openxr.set_gpu_level(OpenXRInterface.PERF_SETTINGS_LEVEL_SUSTAINED_HIGH)
	print("OpenXR requested 90 Hz, sustained CPU/GPU; supported=%s current=%.1f" % [
		rates, openxr.get_display_refresh_rate()])


func _configure_foveation() -> void:
	var openxr := _xr_interface as OpenXRInterface
	if openxr == null:
		return
	# Project settings provide the initial values; apply them again after the
	# interface is initialized so the runtime receives the live foveation profile.
	openxr.foveation_level = clampi(int(_performance_config.get("foveation_level", FOVEATION_LEVEL)), 0, 3)
	openxr.foveation_dynamic = bool(_performance_config.get("foveation_dynamic", false))
	# PICO's current OpenXR runtime crashes when the Meta eye-tracked foveation
	# extension is requested, and its subsampled-image path is not usable.
	# Fixed foveation still works at full strength without either extension.
	openxr.foveation_with_subsampled_images = false
	print("OpenXR foveation: supported=%s level=%d dynamic=%s eye_tracked=%s" % [
		openxr.is_foveation_supported(),
		openxr.foveation_level,
		openxr.foveation_dynamic,
		ProjectSettings.get_setting("xr/openxr/foveation_eye_tracked", true),
	])



func _build_world() -> void:
	# The arena is a baked scene so it can be opened and inspected in the
	# Godot editor. main.tscn instances it directly; this fallback only runs
	# if the scene is built from code without that child.
	_room = get_node_or_null("Arena") as Node3D
	if _room == null:
		_room = ARENA_SCENE.instantiate() as Node3D
		_room.name = "Arena"
		add_child(_room)
	# Cycles atlases contain all static radiance; the old LightmapGI path has
	# been removed, so there is nothing to layer over the unshaded materials.
	for lightmap: LightmapGI in _room.find_children("*", "LightmapGI", true, false):
		lightmap.light_data = null
	preload("res://scripts/cycles_static_batching.gd").apply(_room)
	if vr_active:
		# Static room radiance is baked into the Cycles atlas. The two live
		# area lights only illuminate the ball, paddles and net, so their
		# shadow maps are unnecessary and expensive in stereo.

		for light_name in ["WindowDaylight", "LinearFixture"]:
			var live_light := _room.get_node_or_null("Lighting/" + light_name) as Light3D
			if live_light != null:
				live_light.shadow_enabled = false
		# Only the color-correction pass stays disabled to avoid a screen-space
		# pass on the Compatibility renderer; all other lighting/texture settings
		# use the scene and project defaults.
		var world_environment := _room.get_node_or_null("Environment/RoomEnvironment") as WorldEnvironment
		if world_environment != null and world_environment.environment != null:
			world_environment.environment.adjustment_enabled = false
		# The room is fully enclosed; the background is only visible through
		# the clear window, so keep the authored daylight background colour.
		if world_environment != null and world_environment.environment != null:
			world_environment.environment.background_mode = Environment.BG_COLOR

	_sound = SoundBank.new()
	_sound.name = "SoundBank"
	add_child(_sound)

	_hud = GameHUD.new()
	_hud.name = "HUD"
	add_child(_hud)

	# The ball is constructed first so both players can reference it, but it
	# is added to the tree after the paddles so its physics step runs last.
	_ball = PingPongBall.new()
	_ball.name = "Ball"

	_human = HumanPlayer.new()
	_human.name = "HumanPlayer"
	_human.configure(_ball)
	add_child(_human)

	if test_mode:
		add_child(_ball)
		_ball.set_paddles([_human.paddle])
		_test_range = TEST_RANGE_SCRIPT.new()
		_test_range.name = "TestRange"
		add_child(_test_range)
		_test_range.setup(_ball, _human, _hud, _sound, null)

		_logger = DEBUG_LOGGER_SCRIPT.new()
		_logger.name = "DebugLogger"
		add_child(_logger)
		_logger.setup(self, _human, null, _ball, null, vr_active)
		return

	_ai = AIPlayer.new()
	_ai.name = "AIPlayer"
	_ai.configure(_ball, difficulty)
	_ai.opponent_paddle = _human.paddle
	add_child(_ai)

	add_child(_ball)
	_ball.set_paddles([_human.paddle, _ai.paddle])

	_match = MatchController.new()
	_match.name = "MatchController"
	add_child(_match)
	_match.setup(_ball, _human, _ai, _hud, difficulty)

	_menu = load("res://scripts/game_menu.gd").new()
	_menu.name = "GameMenu"
	add_child(_menu)
	_menu.configure(_human)
	var online_defaults := _online_config_file()
	if online_defaults.has("pingball"):
		_menu.pingball_mode = int(online_defaults["pingball"])
	if online_defaults.has("voice"):
		_menu.voice_enabled = bool(online_defaults["voice"])
	var relay_endpoint := _online_relay_endpoint()
	_menu.set_relay_endpoint("%s:%d" % [relay_endpoint[0], relay_endpoint[1]])
	_menu.start_requested.connect(_on_menu_start_requested)
	_menu.online_host_requested.connect(_on_online_host_requested)
	_menu.online_join_requested.connect(_on_online_join_requested)
	_menu.online_restart_requested.connect(_on_online_restart_requested)
	_menu.online_leave_room_requested.connect(_on_online_leave_room_requested)
	_menu.quit_requested.connect(_on_quit_requested)
	_menu.menu_visibility_changed.connect(_on_menu_visibility_changed)
	_match.phase_changed.connect(_on_match_phase_changed)

	_logger = DEBUG_LOGGER_SCRIPT.new()
	_logger.name = "DebugLogger"
	add_child(_logger)
	_logger.setup(self, _human, _ai, _ball, _match, vr_active)
	_menu.debug_logger = _logger

	if vr_active:
		# Ball and paddle visuals select live-light layer 2 when constructed.
		# This pass separates Arena's baked surfaces from its live net/glass.
		var static_optimized: bool = preload("res://scripts/static_lighting_optimizer.gd").apply(_room)
		print("VR static lighting optimization: ", static_optimized)


func _connect_signals() -> void:
	_ball.table_bounced.connect(_on_table_bounced)
	_ball.table_edge_touched.connect(_on_table_edge_touched)
	_ball.net_touched.connect(_on_net_touched)
	_ball.floor_bounced.connect(_on_floor_bounced)
	_ball.paddle_hit.connect(_on_paddle_hit)
	_ball.launched.connect(_on_ball_launched)
	_ball.left_play_area.connect(_on_ball_left_play_area)

	_human.pause_requested.connect(_on_pause_requested)

	if not test_mode and _match != null:
		_match.point_awarded.connect(_on_point_awarded)
		_match.game_over.connect(_on_game_over)


func _on_menu_start_requested(wins: int, hand_name: String) -> void:
	if online_mode:
		return
	if _match == null or _match.phase not in [MatchController.Phase.MENU,
			MatchController.Phase.PAUSED, MatchController.Phase.GAME_OVER]:
		return
	_human.set_paddle_hand(hand_name)
	difficulty = _menu.get_difficulty_level()
	_match.set_difficulty(difficulty)
	_match.set_match_format(wins)
	_menu.hide_menu()
	_match.start_match()
	_human.block_serve_until_release()
	_sound.play_ui_click()


func _on_match_phase_changed(new_phase: int) -> void:
	if online_mode:
		return
	if _match != null and PhysicsTelemetry.enabled():
		PhysicsTelemetry.record("match_phase", {"phase": MatchController.Phase.keys()[new_phase],
			"difficulty": _match.difficulty, "player_score": _match.player_score,
			"ai_score": _match.ai_score, "server": _match.server})
	if _menu == null:
		return
	if new_phase == MatchController.Phase.PAUSED:
		_menu.show_menu(true)
	elif new_phase != MatchController.Phase.MENU:
		_menu.hide_menu()
	if _hud != null:
		_hud.set_notice_above_menu(new_phase == MatchController.Phase.PAUSED)


func _on_pause_requested() -> void:
	if test_mode:
		return
	if online_mode:
		if _online_match != null and _online_match.phase == OnlineMatch.Phase.GAME_OVER:
			# The result is final and the room stays alive. Opening this menu
			# must never tear down the session: it only offers a rematch or
			# leaving the room explicitly.
			_toggle_online_result_menu()
			return
		if (_online_session != null and _online_session.is_reconnecting) or (
				_online_match != null and _online_match.phase in [OnlineMatch.Phase.WAITING,
				OnlineMatch.Phase.WELCOME, OnlineMatch.Phase.PAUSED]):
			_leave_online()
		elif _hud != null:
			_hud.show_reason(I18n.t("online.cannot_pause"), 1.4, Color(0.94, 0.88, 0.72))
		return
	if _match != null:
		_match.toggle_pause()
	_sound.play_ui_click()


func _toggle_online_result_menu() -> void:
	if _menu == null:
		return
	if _menu.is_menu_visible():
		_menu.hide_menu()
		if _hud != null:
			_hud.set_notice_above_menu(false)
		return
	_menu.show_menu(false, GameMenu.Page.ONLINE_RESULT)
	if _hud != null:
		_hud.set_notice_above_menu(true)
	_sound.play_ui_click()


func _on_online_restart_requested() -> void:
	if not online_mode or _online_match == null:
		return
	if not _online_match.request_rematch():
		# Keep the only two valid post-match choices on screen; a transient
		# toast would be hidden behind the persistent result notice.
		if _hud != null:
			_hud.set_sub_status(I18n.t("online.opponent_left_no_rematch"))
			_hud.set_notice_above_menu(true)
		if _menu != null:
			_menu.show_menu(false, GameMenu.Page.ONLINE_RESULT)
		return
	if _hud != null:
		_hud.set_notice_above_menu(false)
		_hud.set_sub_status(I18n.t("online.waiting_rematch"))
	_sound.play_ui_click()


func _on_online_leave_room_requested() -> void:
	if not online_mode:
		return
	_sound.play_ui_click()
	_leave_online(GameMenu.Page.ONLINE)


func _on_quit_requested() -> void:
	_sound.play_ui_click()
	get_tree().quit()


func _on_menu_visibility_changed(is_open: bool) -> void:
	# The wall scoreboard must not show through the menu on the PICO display.
	# Hide the whole board while the floating menu is visible.
	if _hud != null:
		_hud.set_scoreboard_visible(not is_open)
		_hud.set_score_visible(not is_open)


func _on_online_host_requested(wins: int, hand_name: String, password: String) -> void:
	_start_online(true, wins, hand_name, password)


func _on_online_join_requested(wins: int, hand_name: String, room_code: int, password: String) -> void:
	_start_online(false, wins, hand_name, password, room_code)


func _start_online(create: bool, wins: int, hand_name: String, password: String,
		room_code: int = 0) -> void:
	if online_mode:
		return
	var config := _online_relay_config()
	_pending_join_room = 0 if create else room_code
	_net_diag("START", "create=%s wins=%d hand=%s room=%s password_len=%d relay=%s:%d pingball=%d voice=%s" % [
		create, wins, hand_name, "auto" if create else "%04d" % room_code, password.length(),
		config["host"], int(config["port"]), _menu.get_pingball_mode(), _menu.get_voice_enabled()])
	online_mode = true
	_menu.hide_menu()
	_human.set_paddle_hand(hand_name)
	_human.set_locomotion_enabled(true)
	_match.set_process(false)
	_match.prepare_menu()
	_ai.set_paused(true)
	_ai.set_physics_process(false)
	_ai.paddle.visible = false
	_ball.set_paddles([_human.paddle], false)
	_ball.hide_ball()
	_ball.set_simulation_enabled(false)
	_hud.set_score_visible(true)
	_hud.clear_notice()

	_remote_player = REMOTE_OPPONENT_SCRIPT.new()
	_remote_player.name = "RemoteOpponent"
	add_child(_remote_player)
	_remote_player.set_visible_state(false)

	_online_session = ONLINE_SESSION_SCRIPT.new()
	_online_session.name = "OnlineSession"
	_online_session.debug_logger = _logger
	add_child(_online_session)
	_online_session.room_joined.connect(_on_online_room_joined)
	_online_session.peer_joined.connect(_on_online_peer_joined)
	_online_session.peer_left.connect(_on_online_peer_left)
	_online_session.relay_error.connect(_on_online_relay_error)
	_online_session.rtt_updated.connect(_on_online_rtt_updated)
	_online_session.ready_received.connect(_on_online_ready)
	_online_session.reconnected.connect(_on_online_reconnected)
	_online_session.reconnecting.connect(_on_online_reconnecting)
	_online_session.peer_disconnected.connect(_on_online_peer_disconnected)
	_online_session.peer_reconnected.connect(_on_online_peer_reconnected)

	_online_match = ONLINE_MATCH_SCRIPT.new()
	_online_match.name = "OnlineMatch"
	_online_match.debug_logger = _logger
	_online_match.voice_enabled = _menu.get_voice_enabled()
	_online_match.pingball_mode = _menu.get_pingball_mode()
	add_child(_online_match)
	_online_match.setup(_online_session, _ball, _human, _remote_player, _hud,
			create, 0 if create else 1, wins)
	_online_match.remote_event.connect(_on_online_remote_event)
	_online_match.visual_contact_audio.connect(_on_online_visual_contact_audio)
	_online_match.point_scored.connect(_on_online_point_scored)
	_online_match.match_finished.connect(_on_online_match_finished)
	_online_match.match_restarted.connect(_on_online_match_restarted)

	_hud.show_status(I18n.t("online.connecting"),
			I18n.t("online.room_auto") if create else I18n.tf("online.room_code", [room_code]),
			Color(0.75, 0.9, 1.0))
	var relay_host := str(config["host"])
	var relay_port := int(config["port"])
	var connected_ok: bool = _online_session.create_room(relay_host, relay_port, password) if create \
			else _online_session.join_room(relay_host, relay_port, room_code, password)
	if not connected_ok:
		_fail_online(I18n.t("online.error_relay_connect"))


func _online_relay_config() -> Dictionary:
	return OnlineSecurity.resolve_client_config(OnlineSecurity.DEFAULT_RELAY)


func _online_relay_endpoint() -> Array:
	var config := _online_relay_config()
	return [config["host"], config["port"]]


func _online_config_file() -> Dictionary:
	return OnlineSecurity.load_config_file()


func _on_online_room_joined(slot: int, joined_room: int, peer_present: bool) -> void:
	_net_diag("ROOM_JOINED", "slot=%d room=%04d peer_present=%s" % [slot, joined_room, peer_present])
	if not online_mode or _online_match == null or _remote_player == null:
		return
	_online_match.set_local_slot(slot)
	_remote_player.set_visible_state(peer_present)
	if peer_present:
		_hud.show_status(I18n.t("online.connected"), I18n.t("online.waiting_ready_server"), Color(0.75, 0.9, 1.0))
	else:
		_hud.show_status(I18n.t("online.waiting_opponent"),
				I18n.tf("online.waiting_opponent_list", [joined_room]),
				Color(0.75, 0.9, 1.0))
	# Send READY even before the peer appears. The server stores it; this avoids
	# a lost PEER_JOINED control packet deadlocking the lobby.
	_online_match.send_ready()


func _on_online_peer_joined() -> void:
	_net_diag("PEER_JOINED", "room=%04d" % (_online_session.room_code if _online_session != null else 0))
	if not online_mode or _remote_player == null or _online_match == null:
		return
	_remote_player.set_visible_state(true)
	_hud.show_status(I18n.t("online.connected"), I18n.t("online.waiting_server_start"), Color(0.75, 0.9, 1.0))
	_online_match.send_ready()


func _on_online_ready(_slot: int) -> void:
	_net_diag("READY", "slot=%d" % _slot)
	if not online_mode or _hud == null:
		return
	if _online_match != null and _online_match.phase == OnlineMatch.Phase.WAITING:
		_hud.show_status(I18n.t("online.connected"),
				I18n.tf("online.opponent_ready_room", [_online_session.room_code]),
				Color(0.75, 0.9, 1.0))
	else:
		_hud.set_sub_status(I18n.t("online.opponent_ready"))


func _on_online_reconnected(slot: int, joined_room: int, peer_present: bool) -> void:
	_net_diag("RECONNECTED", "slot=%d room=%04d peer_present=%s" % [slot, joined_room, peer_present])
	if not online_mode or _online_match == null:
		return
	_online_match.set_local_slot(slot)
	if _remote_player != null:
		_remote_player.set_visible_state(peer_present)
	if _online_match.phase == OnlineMatch.Phase.GAME_OVER \
			or _online_match._server_phase == OnlineMatch.Phase.GAME_OVER:
		# Do not auto-send READY after the result: that would turn a reconnect
		# into an unintended rematch request.
		_hud.set_sub_status(I18n.t("online.reconnected_sub"))
		return
	_hud.show_status(I18n.t("online.reconnected"), I18n.t("online.waiting_server_resume"), Color(0.3, 0.95, 0.4), 0.0)
	_online_match.send_ready()


func _on_online_reconnecting(attempt: int) -> void:
	_net_diag("RECONNECTING", "attempt=%d" % attempt)
	if online_mode and _hud != null:
		_hud.show_status(I18n.t("online.reconnecting"),
				I18n.tf("online.reconnect_attempt", [attempt]), Color(1.0, 0.62, 0.25), 0.0)


func _on_online_peer_disconnected(grace_ms: int) -> void:
	_net_diag("PEER_DISCONNECTED", "grace_ms=%d" % grace_ms)
	if not online_mode or _hud == null:
		return
	if _online_match != null and _online_match.phase == OnlineMatch.Phase.GAME_OVER:
		# The result stays final. Let the player know a rematch is no longer
		# available, but keep the room menu reachable so they can leave.
		_hud.set_sub_status(I18n.t("online.opponent_left_no_rematch"))
		return
	if grace_ms > 0:
		_hud.show_status(I18n.t("online.opponent_disconnected"),
				I18n.tf("online.wait_reconnect_sec", [maxi(1, int(grace_ms / 1000.0))]),
				Color(1.0, 0.62, 0.25), 0.0)
	else:
		var lobby: bool = _online_match != null and _online_match.phase in [OnlineMatch.Phase.WAITING,
				OnlineMatch.Phase.WELCOME]
		var sub_text := I18n.t("online.waiting_server_settle")
		if lobby:
			sub_text = I18n.tf("online.waiting_new_opponent", [_online_session.room_code])
		_hud.show_status(I18n.t("online.opponent_left"), sub_text, Color(1.0, 0.62, 0.25), 0.0)


func _on_online_peer_reconnected() -> void:
	_net_diag("PEER_RECONNECTED", "room=%04d" % (_online_session.room_code if _online_session != null else 0))
	if not online_mode:
		return
	if _online_match != null and _online_match.phase == OnlineMatch.Phase.GAME_OVER:
		if _hud != null:
			_hud.set_sub_status(I18n.t("online.opponent_reconnected_rematch"))
		return
	if _hud != null:
		_hud.show_status(I18n.t("online.opponent_reconnected"), I18n.t("online.waiting_both_ready"), Color(0.3, 0.95, 0.4), 0.0)
	if _online_match != null:
		_online_match.send_ready()


func _on_online_peer_left() -> void:
	_net_diag("PEER_LEFT", "room=%04d" % (_online_session.room_code if _online_session != null else 0))
	if not online_mode:
		return
	if _remote_player != null:
		_remote_player.set_visible_state(false)
	if _online_match != null and _online_match.phase == OnlineMatch.Phase.GAME_OVER:
		return
	# Leave the detailed status to _on_online_peer_disconnected(), which carries
	# the server's grace-window countdown and runs immediately before this.
	# A transient UDP loss must not become a permanent "left" notice.


func _on_online_relay_error(reason: int) -> void:
	_net_diag("RELAY_ERROR", "reason=%d" % reason)
	if not online_mode:
		return
	var text := I18n.t("online.error_default")
	if reason == OnlineProtocol.ERROR_ROOM_NOT_FOUND:
		text = I18n.t("online.error_room_not_found")
	elif reason == OnlineProtocol.ERROR_ROOM_FULL:
		text = I18n.t("online.error_room_full")
	elif reason == OnlineProtocol.ERROR_WRONG_PASSWORD:
		text = I18n.t("online.error_wrong_password")
	elif reason == OnlineProtocol.ERROR_RECONNECT_EXPIRED:
		text = I18n.t("online.error_reconnect_expired")
	elif reason == OnlineProtocol.ERROR_CONNECT_TIMEOUT:
		text = I18n.t("online.error_connect_timeout")
	elif reason == OnlineProtocol.ERROR_MATCH_OVER:
		text = I18n.t("online.error_match_over")
	var retry_room := _pending_join_room
	_fail_online(text)
	if reason == OnlineProtocol.ERROR_WRONG_PASSWORD and _menu != null:
		_menu.reopen_join_password(retry_room, I18n.t("online.error_wrong_password_retry"))


func _on_online_rtt_updated(rtt: float, jitter: float) -> void:
	if not online_mode or _hud == null:
		return
	# Keep the RTT readout in the lobby only; during play the secondary line
	# belongs to the serve/point prompt and must not be replaced.
	if _online_match == null or _online_match.phase != OnlineMatch.Phase.WAITING:
		return
	if _online_session == null or not _online_session.peer_connected:
		return
	_hud.set_sub_status(I18n.tf("online.rtt_jitter", [rtt, jitter]))


func _leave_online(menu_page: int = -1) -> void:
	_net_diag("LEAVE", "menu_page=%d room=%04d" % [menu_page,
		_online_session.room_code if _online_session != null else 0])
	_pending_join_room = 0
	var leaving_session = _online_session
	_online_session = null
	if leaving_session != null:
		# Detach before any background work so a late relay_error/reconnected
		# from this session can never tear down a newer online match.
		_detach_online_signals(leaving_session)
		if leaving_session.is_reconnecting and not leaving_session.connected:
			# Let it reconnect in the background and send LEAVE; otherwise the
			# opponent would wait out the full 45 s grace window.
			leaving_session.request_leave()
		else:
			leaving_session.close()
			leaving_session.queue_free()
	if _online_match != null:
		_online_match.queue_free()
		_online_match = null
	if _remote_player != null:
		_remote_player.queue_free()
		_remote_player = null
	online_mode = false
	_hud.clear_notice()
	_hud.set_notice_above_menu(false)
	_ai.set_paused(false)
	_ai.set_physics_process(true)
	_match.set_process(true)
	_match.prepare_menu()
	_ball.set_paddles([_human.paddle, _ai.paddle], true)
	_ball.set_simulation_enabled(false)
	_human.set_gameplay_visible(false)
	_menu.show_menu(false, menu_page)


func _detach_online_signals(session_ref) -> void:
	var pairs := [
		[session_ref.room_joined, _on_online_room_joined],
		[session_ref.peer_joined, _on_online_peer_joined],
		[session_ref.peer_left, _on_online_peer_left],
		[session_ref.relay_error, _on_online_relay_error],
		[session_ref.rtt_updated, _on_online_rtt_updated],
		[session_ref.ready_received, _on_online_ready],
		[session_ref.reconnected, _on_online_reconnected],
		[session_ref.reconnecting, _on_online_reconnecting],
		[session_ref.peer_disconnected, _on_online_peer_disconnected],
		[session_ref.peer_reconnected, _on_online_peer_reconnected],
	]
	for pair in pairs:
		var sig: Signal = pair[0]
		var callback: Callable = pair[1]
		if sig.is_connected(callback):
			sig.disconnect(callback)


func _fail_online(message: String) -> void:
	# Stay on the online page so a bad room code / finished room can be retried
	# without walking back through the top-level mode menu.
	_leave_online(GameMenu.Page.ONLINE)
	_hud.show_reason(message, 3.0, Color(1.0, 0.6, 0.18))


func _audio_diag(tag: String, detail: String) -> void:
	if _logger == null or not _logger.has_method("log_external"):
		return
	_logger.log_external("AUDIO_" + tag, detail)


func _net_diag(tag: String, detail: String) -> void:
	if _logger == null or not _logger.has_method("log_external"):
		return
	_logger.log_external("NET_" + tag, detail)


func _audio_match_text() -> String:
	if _online_match == null:
		return "mode=single"
	return "mode=online phase=%d authority=%s last_hitter=%d server=%d local=%d scores=%s games=%s" % [
		_online_match.phase, _online_match._local_authority, _online_match.last_hitter_slot,
		_online_match.server_slot, _online_match.local_slot,
		_online_match.scores, _online_match.games]


func _on_online_remote_event(kind: int, world_position: Vector3, speed: float) -> void:
	_audio_diag("REMOTE_EVENT", "kind=%d pos=%s speed=%.2f %s" % [
		kind, world_position, speed, _audio_match_text()])
	if _sound == null:
		return
	match kind:
		OnlineProtocol.BallEvent.TABLE_BOUNCE:
			_sound.play_table(world_position, speed)
		OnlineProtocol.BallEvent.TABLE_EDGE:
			_sound.play_table(world_position, speed * 0.7)
		OnlineProtocol.BallEvent.NET:
			_sound.play_net(world_position, speed)
		OnlineProtocol.BallEvent.FLOOR:
			_sound.play_floor(world_position, speed)


func _on_online_visual_contact_audio(kind: int, world_position: Vector3, speed: float) -> void:
	_audio_diag("VISUAL_CONTACT", "kind=%d pos=%s speed=%.2f %s" % [
		kind, world_position, speed, _audio_match_text()])
	if _sound == null:
		return
	match kind:
		OnlineProtocol.BallEvent.TABLE_BOUNCE:
			_sound.play_table(world_position, speed)
		OnlineProtocol.BallEvent.TABLE_EDGE:
			_sound.play_table(world_position, speed * 0.7)
		OnlineProtocol.BallEvent.NET:
			_sound.play_net(world_position, speed)
		OnlineProtocol.BallEvent.FLOOR:
			_sound.play_floor(world_position, speed)
		OnlineMatch.CONTACT_PADDLE:
			_sound.play_paddle(world_position, speed, false)


func _on_online_point_scored(scores: Array, games: Array, reason: int) -> void:
	_audio_diag("POINT", "scores=%s games=%s reason=%d sound=score %s" % [
		scores, games, reason, _audio_match_text()])
	if _sound != null:
		_sound.play_score()
	if _hud != null and scores.size() >= 2 and games.size() >= 2:
		_hud.set_score(int(scores[_online_match.local_slot]),
				int(scores[_online_match.peer_slot]),
				0 if _online_match.server_slot == _online_match.local_slot else 1, "ONLINE")
		_hud.set_match_score(int(games[_online_match.local_slot]),
				int(games[_online_match.peer_slot]), _online_match.games_to_win)
		_hud.pulse_score()


func _on_online_match_restarted() -> void:
	# The opponent may have confirmed while this player had the result menu
	# open. The new match already started on the server; close the menu so the
	# player is not stuck behind it, and put notices back on the net.
	if _menu != null and _menu.is_menu_visible():
		_menu.hide_menu()
	if _hud != null:
		_hud.set_notice_above_menu(false)


func _on_online_match_finished(local_won: bool) -> void:
	_audio_diag("MATCH_FINISH", "local_won=%s sound=%s %s" % [
		local_won, "win" if local_won else "lose", _audio_match_text()])
	if _menu != null:
		_menu.set_online_result_title(I18n.t("notice.match_won") if local_won else I18n.t("notice.match_lost"))
	if _sound != null:
		if local_won:
			_sound.play_win()
		else:
			_sound.play_lose()


func _on_table_bounced(world_position: Vector3, speed: float, side: int) -> void:
	if online_mode:
		# Only the current ball authority produces authoritative contact audio;
		# the point-ending flight remains audible after authority is released.
		var allowed: bool = _online_match != null and _online_match.should_play_local_contact_audio()
		var deferred: bool = allowed and _online_match != null \
				and _online_match.defer_local_contact_audio(OnlineProtocol.BallEvent.TABLE_BOUNCE, world_position, speed)
		_audio_diag("TABLE", "side=%d pos=%s speed=%.2f allowed=%s deferred=%s sound=%s %s" % [
			side, world_position, speed, allowed, deferred, "none" if deferred else ("table" if allowed else "none"), _audio_match_text()])
		if allowed and not deferred:
			_sound.play_table(world_position, speed)
		return
	_audio_diag("TABLE", "side=%d pos=%s speed=%.2f allowed=true sound=table %s" % [
		side, world_position, speed, _audio_match_text()])
	_sound.play_table(world_position, speed)
	if test_mode:
		if _test_range != null:
			_test_range.on_table_bounce(speed)
		return
	_match.on_table_bounce(world_position, speed, side)


func _on_table_edge_touched(world_position: Vector3, speed: float, normal: Vector3) -> void:
	if online_mode:
		var allowed: bool = _online_match != null and _online_match.should_play_local_contact_audio()
		var deferred: bool = allowed and _online_match != null \
				and _online_match.defer_local_contact_audio(OnlineProtocol.BallEvent.TABLE_EDGE, world_position, speed)
		_audio_diag("TABLE_EDGE", "pos=%s speed=%.2f normal=%s allowed=%s deferred=%s sound=%s %s" % [
			world_position, speed, normal, allowed, deferred, "none" if deferred else ("table" if allowed else "none"), _audio_match_text()])
		if allowed and not deferred:
			_sound.play_table(world_position, speed * 0.7)
		return
	_audio_diag("TABLE_EDGE", "pos=%s speed=%.2f normal=%s allowed=true sound=table %s" % [
		world_position, speed, normal, _audio_match_text()])
	_sound.play_table(world_position, speed * 0.7)
	if test_mode:
		return
	_match.on_table_edge_touched(world_position, speed, normal)


func _on_net_touched(world_position: Vector3, speed: float) -> void:
	if online_mode:
		var allowed: bool = _online_match != null and _online_match.should_play_local_contact_audio()
		var deferred: bool = allowed and _online_match != null \
				and _online_match.defer_local_contact_audio(OnlineProtocol.BallEvent.NET, world_position, speed)
		_audio_diag("NET", "pos=%s speed=%.2f allowed=%s deferred=%s sound=%s %s" % [
			world_position, speed, allowed, deferred, "none" if deferred else ("net" if allowed else "none"), _audio_match_text()])
		if allowed and not deferred:
			_sound.play_net(world_position, speed)
		return
	_audio_diag("NET", "pos=%s speed=%.2f allowed=true sound=net %s" % [
		world_position, speed, _audio_match_text()])
	_sound.play_net(world_position, speed)
	if test_mode:
		return
	_match.on_net_touch(world_position, speed)


func _on_floor_bounced(world_position: Vector3, speed: float) -> void:
	if online_mode:
		var allowed: bool = _online_match != null and _online_match.should_play_local_contact_audio()
		var deferred: bool = allowed and _online_match != null \
				and _online_match.defer_local_contact_audio(OnlineProtocol.BallEvent.FLOOR, world_position, speed)
		_audio_diag("FLOOR", "pos=%s speed=%.2f allowed=%s deferred=%s sound=%s %s" % [
			world_position, speed, allowed, deferred, "none" if deferred else ("floor" if allowed else "none"), _audio_match_text()])
		if allowed and not deferred:
			_sound.play_floor(world_position, speed)
		return
	_audio_diag("FLOOR", "pos=%s speed=%.2f allowed=true sound=floor %s" % [
		world_position, speed, _audio_match_text()])
	_sound.play_floor(world_position, speed)
	if test_mode:
		return
	_match.on_floor_bounce(world_position, speed)


func _on_paddle_hit(paddle, contact: Vector3, impact_speed: float, normal: Vector3) -> void:
	var live := _is_point_live()
	# Keep the already-awarded point's ball audible if it grazes a paddle while
	# flying out; only scoring/feedback is gated by the live point.
	var point_tail: bool = (_online_match != null and _online_match.phase in [OnlineMatch.Phase.POINT, OnlineMatch.Phase.GAME_OVER]) \
			if online_mode else (_match != null and _match.phase == MatchController.Phase.POINT)
	var deferred := false
	if online_mode and point_tail and not live and _online_match != null:
		deferred = _online_match.defer_local_contact_audio(OnlineMatch.CONTACT_PADDLE, contact, impact_speed)
	_audio_diag("PADDLE", "live=%s point_tail=%s deferred=%s impact=%.2f contact=%s normal=%s sound=%s %s" % [
		live, point_tail, deferred, impact_speed, contact, normal,
		"none" if deferred else ("paddle" if live or point_tail else "none"), _audio_match_text()])
	if deferred or (not live and not point_tail):
		return
	_sound.play_paddle(contact, impact_speed, paddle == (_ai.paddle if _ai != null else null))
	if paddle == _human.paddle and live:
		_human.haptic_paddle_hit(impact_speed)
	if test_mode or online_mode or not live:
		return
	_match.on_paddle_hit(paddle, contact, impact_speed, normal)


func _on_ball_launched(world_position: Vector3) -> void:
	_audio_diag("SERVE", "pos=%s sound=serve %s" % [world_position, _audio_match_text()])
	_sound.play_serve(world_position)


func _on_ball_left_play_area(world_position: Vector3) -> void:
	if test_mode:
		if _test_range != null:
			_test_range.on_ball_lost()
		return
	if online_mode:
		return
	_match.on_ball_lost(world_position)


func _on_point_awarded(_side: int, reason: String) -> void:
	_audio_diag("POINT", "side=%d reason=%s sound=score %s" % [_side, reason, _audio_match_text()])
	_sound.play_score()


func _on_game_over(winner: int) -> void:
	_audio_diag("GAME_OVER", "winner=%d sound=%s %s" % [
		winner, "win" if winner == GameConstants.SIDE_PLAYER else "lose", _audio_match_text()])
	if winner == GameConstants.SIDE_PLAYER:
		_sound.play_win()
	else:
		_sound.play_lose()


func _is_point_live() -> bool:
	if test_mode:
		return true
	if online_mode:
		return _online_match != null and _online_match.phase in [OnlineMatch.Phase.WAITING_SERVE, OnlineMatch.Phase.RALLY]
	return _match != null and (_match.phase == MatchController.Phase.TOSS or _match.phase == MatchController.Phase.RALLY)
