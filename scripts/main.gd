extends Node3D

# Ping Pong VR
# ------------
# OpenXR-only single-player table tennis. Headless simulation is for automated tests.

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
var _logger = null
var _performance_config: Dictionary = {}

const XR_RENDER_SCALE := 1.0
const FOVEATION_LEVEL := 1
const FOVEATION_ENABLED := true
const TEST_RANGE_SCRIPT := preload("res://scripts/test_range.gd")
const DEBUG_LOGGER_SCRIPT := preload("res://scripts/debug_logger.gd")
const ARENA_SCENE := preload("res://scenes/arena.tscn")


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
	_menu.start_requested.connect(_on_menu_start_requested)
	_menu.quit_requested.connect(_on_quit_requested)
	_menu.menu_visibility_changed.connect(_on_menu_visibility_changed)
	_match.phase_changed.connect(_on_match_phase_changed)

	_logger = DEBUG_LOGGER_SCRIPT.new()
	_logger.name = "DebugLogger"
	add_child(_logger)
	_logger.setup(self, _human, _ai, _ball, _match, vr_active)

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
	if _match != null:
		_match.toggle_pause()
	_sound.play_ui_click()


func _on_quit_requested() -> void:
	_sound.play_ui_click()
	get_tree().quit()


func _on_menu_visibility_changed(is_open: bool) -> void:
	# The wall scoreboard must not show through the menu on the PICO display.
	# Hide the whole board while the floating menu is visible.
	if _hud != null:
		_hud.set_scoreboard_visible(not is_open)
		_hud.set_score_visible(not is_open)


func _on_table_bounced(world_position: Vector3, speed: float, side: int) -> void:
	_sound.play_table(world_position, speed)
	if test_mode:
		if _test_range != null:
			_test_range.on_table_bounce(speed)
		return
	_match.on_table_bounce(world_position, speed, side)


func _on_table_edge_touched(world_position: Vector3, speed: float, normal: Vector3) -> void:
	_sound.play_table(world_position, speed * 0.7)
	if test_mode:
		return
	_match.on_table_edge_touched(world_position, speed, normal)


func _on_net_touched(world_position: Vector3, speed: float) -> void:
	_sound.play_net(world_position, speed)
	if test_mode:
		return
	_match.on_net_touch(world_position, speed)


func _on_floor_bounced(world_position: Vector3, speed: float) -> void:
	_sound.play_floor(world_position, speed)
	if test_mode:
		return
	_match.on_floor_bounce(world_position, speed)


func _on_paddle_hit(paddle, contact: Vector3, impact_speed: float, normal: Vector3) -> void:
	var live := _is_point_live()
	# Keep the already-awarded point's ball audible if it grazes a paddle while
	# flying out; only scoring/feedback is gated by the live point.
	var point_tail := _match != null and _match.phase == MatchController.Phase.POINT
	if not live and not point_tail:
		return
	_sound.play_paddle(contact, impact_speed, paddle == (_ai.paddle if _ai != null else null))
	if paddle == _human.paddle and live:
		_human.haptic_paddle_hit(impact_speed)
	if test_mode or not live:
		return
	_match.on_paddle_hit(paddle, contact, impact_speed, normal)


func _on_ball_launched(world_position: Vector3) -> void:
	_sound.play_serve(world_position)


func _on_ball_left_play_area(world_position: Vector3) -> void:
	if test_mode:
		if _test_range != null:
			_test_range.on_ball_lost()
		return
	_match.on_ball_lost(world_position)


func _on_point_awarded(_side: int, _reason: String) -> void:
	_sound.play_score()


func _on_game_over(winner: int) -> void:
	if winner == GameConstants.SIDE_PLAYER:
		_sound.play_win()
	else:
		_sound.play_lose()


func _is_point_live() -> bool:
	if test_mode:
		return true
	return _match != null and (_match.phase == MatchController.Phase.TOSS or _match.phase == MatchController.Phase.RALLY)
