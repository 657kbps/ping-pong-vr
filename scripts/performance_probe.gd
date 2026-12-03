extends Node
# Opt-in device validation only. Enabled by user://performance.json, absent in normal play.
var _main: Node
var _config: Dictionary
var _elapsed := 0.0
var _last_report := 0.0
var _last_launch := -100.0
var _phase_index := -1
var _frame_ms := PackedFloat64Array()
var _physics_ms := PackedFloat64Array()
var _process_ms := PackedFloat64Array()
var _phases: Array = []
var _net: Node
var _base_yaw := 0.0
var _view_pitch := 0.0
var _view_position := Vector3(-2.30, 1.65, 0.0)
var _near_paddle := false

func configure(main: Node, config: Dictionary) -> void:
	_main = main
	_config = config

func _ready() -> void:
	_phases = ["interactive"] if bool(_config.get("interactive", false)) else _config.get("phases", ["menu", "idle", "rally", "net", "door", "window"])
	_net = _main.get_node_or_null("Arena/SoftNet")
	if _net == null:
		_net = _main.find_child("SoftNet", true, false)
	if _net != null and _net.has_method("configure_rendering"):
		if _config.has("net_vertex_lighting") or _config.has("net_guarded_culling"):
			_net.configure_rendering(bool(_config.get("net_vertex_lighting", true)),
					bool(_config.get("net_guarded_culling", true)))
		print("PERF_NET_RENDER ", JSON.stringify(_net.get_render_configuration()))
	print("PERF_CONFIG ", JSON.stringify(_config), " user_dir=", OS.get_user_data_dir())
	var xr_size := Vector2.ZERO
	if _main.vr_active:
		xr_size = _main._xr_interface.get_render_target_size()
	print("PERF_RENDER_TARGET viewport=", get_viewport().size, " xr=", xr_size)
	for node_name in _config.get("hide_nodes", []):
		var matches := _main.find_children(str(node_name), "Node3D", true, false)
		for item in matches:
			item.visible = false
		print("PERF_HIDE ", node_name, " matches=", matches.size())
	if bool(_config.get("atlas_linear_filter", false)):
		var changed_shaders := {}
		for item: MeshInstance3D in _main.find_children("*", "MeshInstance3D", true, false):
			if item.mesh == null:
				continue
			for surface in range(item.mesh.get_surface_count()):
				var material := item.get_active_material(surface) as ShaderMaterial
				if material != null and material.shader != null and not changed_shaders.has(material.shader) \
						and material.shader.code.contains("uniform sampler2D radiance_atlas"):
					changed_shaders[material.shader] = true
					material.shader.code = material.shader.code.replace("filter_linear_mipmap_anisotropic", "filter_linear_mipmap")
	if bool(_config.get("paddle_vertex_lighting", false)):
		for item: MeshInstance3D in _main.find_children("*", "MeshInstance3D", true, false):
			if item.mesh == null or item.find_parent("PaddleModel") == null:
				continue
			for surface in range(item.mesh.get_surface_count()):
				var material := item.get_active_material(surface) as StandardMaterial3D
				if material != null and not material.normal_enabled:
					material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
					material.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	if bool(_config.get("disable_sky", false)):
		var environment: Environment = _main._room.get_node("Environment/RoomEnvironment").environment
		environment.background_mode = Environment.BG_CLEAR_COLOR
	if bool(_config.get("disable_net_physics", false)) and _net != null:
		_net.set_physics_process(false)
	if bool(_config.get("disable_lights", false)):
		for light in _main.find_children("*", "Light3D", true, false):
			light.visible = false
	if bool(_config.get("hide_door", false)):
		var door := _main.find_child("Hall_DoubleDoor_ROOT", true, false)
		if door != null:
			door.visible = false
	if _config.has("msaa_3d"):
		get_viewport().msaa_3d = int(_config["msaa_3d"]) as Viewport.MSAA
	if bool(_config.get("disable_msaa", false)):
		get_viewport().msaa_3d = Viewport.MSAA_DISABLED
	if bool(_config.get("vertex_static", false)):
		var table_root := _main.find_child("TableModel", true, false)
		var changed := {}
		for mesh: MeshInstance3D in _main.find_children("*", "MeshInstance3D", true, false):
			if mesh.gi_mode != GeometryInstance3D.GI_MODE_STATIC and not table_root.is_ancestor_of(mesh):
				continue
			for surface in range(mesh.mesh.get_surface_count()):
				var material := mesh.get_active_material(surface) as StandardMaterial3D
				if material == null:
					continue
				if not changed.has(material):
					var vertex_material := material.duplicate() as StandardMaterial3D
					vertex_material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
					changed[material] = vertex_material
				mesh.set_surface_override_material(surface, changed[material])
		print("PERF_VERTEX_STATIC materials=", changed.size())
	print("PERF_EFFECTIVE ", JSON.stringify({"msaa_3d": int(get_viewport().msaa_3d),
		"interactive": bool(_config.get("interactive", false)),
		"physics_telemetry": PhysicsTelemetry.enabled(),
		"collision_capture": bool(ProjectSettings.get_setting("physics/telemetry/collision_capture", false)),
		"telemetry_path": PhysicsTelemetry.output_path()}))

func _process(delta: float) -> void:
	_elapsed += delta
	var duration := maxf(5.0, float(_config.get("phase_seconds", 30.0)))
	var index := int(_elapsed / duration) % _phases.size()
	if index != _phase_index:
		_phase_index = index
		_enter_phase(str(_phases[index]))
	var phase := str(_phases[index])
	if bool(_config.get("fixed_view", true)) and not bool(_config.get("interactive", false)):
		var human = _main._human
		var yaw := _base_yaw
		if phase == "sweep":
			yaw += sin(_elapsed * 0.25) * PI
		var view_basis := Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, _view_pitch)
		var target := Transform3D(view_basis, _view_position)
		# Only opt-in automated views cancel the resting headset pose.
		human.xr_origin.global_transform = target * human.camera.transform.affine_inverse()
		# Fix the rendered bat pose as well: a resting/untracked controller can
		# otherwise intersect one eye and dominate every camera-view benchmark.
		# The physical body and contact solver retain the real tracked pose.
		var bat_offset := Vector3(-0.18, -0.28, -0.60)
		if _near_paddle:
			bat_offset = Vector3(-0.13, -0.13, -0.35)
		human.paddle._visual_root.global_transform = target * Transform3D(Basis.IDENTITY, bat_offset)
	if phase == "match_cycle":
		_drive_match_cycle()
	if phase in ["rally", "net", "sweep", "near_down", "lean_net", "table_graze", "floor_down", "paddle_near"] and _elapsed - _last_launch > 1.0:
		_last_launch = _elapsed
		if phase == "net":
			_main._ball.launch_from(Vector3(-0.65, 0.84, sin(_elapsed) * 0.5), Vector3(6.0, 0.0, 0.0), Vector3(0.0, 20.0, 0.0))
		else:
			_main._ball.launch_from(Vector3(-0.95, 1.0, sin(_elapsed) * 0.4), Vector3(5.0, 1.6, 0.0), Vector3(0.0, 30.0, 0.0))
	_frame_ms.append(delta * 1000.0)
	_physics_ms.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
	_process_ms.append(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0)
	if _elapsed - _last_report >= 1.0:
		_last_report = _elapsed
		_frame_ms.sort()
		var info := {"elapsed": snappedf(_elapsed, 0.1), "phase": phase,
			"fps": Engine.get_frames_per_second(), "frame_p95_ms": _percentile(_frame_ms, 0.95),
			"frame_p99_ms": _percentile(_frame_ms, 0.99),
			"match_phase": int(_main._match.phase),
			"player_score": int(_main._match.player_score), "ai_score": int(_main._match.ai_score),
			"paddle_eye_distance": _main._human.camera.global_position.distance_to(_main._human.paddle._visual_root.global_position),
			"camera_position": [_main._human.camera.global_position.x, _main._human.camera.global_position.y, _main._human.camera.global_position.z],
			"frame_max_ms": _frame_ms[-1], "physics_mean_ms": _mean(_physics_ms),
			"process_mean_ms": _mean(_process_ms),
			"draws": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
			"primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)}
		print("PERF ", JSON.stringify(info))
		if PhysicsTelemetry.enabled():
			PhysicsTelemetry.record("frame_distribution", info)
			PhysicsTelemetry.flush()
		_frame_ms.clear()
		_physics_ms.clear()
		_process_ms.clear()

func _enter_phase(phase: String) -> void:
	if phase == "interactive":
		print("PERF_PHASE ", phase)
		return
	_base_yaw = -PI * 0.5
	if phase == "door":
		_base_yaw = PI
	elif phase == "window":
		_base_yaw = 0.0
	_view_position = Vector3(-2.30, 1.65, 0.0)
	_view_pitch = 0.0
	_near_paddle = false
	var view: Dictionary = _config.get("views", {}).get(phase, {})
	if not view.is_empty():
		var position: Array = view.get("position", [-2.30, 1.65, 0.0])
		_view_position = Vector3(float(position[0]), float(position[1]), float(position[2]))
		_base_yaw = deg_to_rad(float(view.get("yaw_degrees", -90.0)))
		_view_pitch = deg_to_rad(float(view.get("pitch_degrees", 0.0)))
		_near_paddle = bool(view.get("near_paddle", false))
		print("PERF_VIEW ", JSON.stringify(view))
	if phase == "menu":
		_main._match.prepare_menu()
		_main._menu.show_menu(false, int(_config.get("menu_page", 0)))
		if _config.has("menu_tab"):
			_main._menu.set_online_tab(int(_config["menu_tab"]))
		if bool(_config.get("menu_password", false)):
			_main._menu.open_join_password_for_test(7777)
	else:
		_main._menu.hide_menu()
		_main._match.start_match()
		_main._match.set_process(phase == "match_cycle")
		if phase != "match_cycle":
			_main._human.set_serve_ball_available(false)
		_main._ai.set_rally_active(phase in ["rally", "sweep", "near_down", "lean_net", "table_graze", "floor_down", "paddle_near"])
	print("PERF_PHASE ", phase)

func _drive_match_cycle() -> void:
	# Synthetic human shots exercise the real serve/score/AI lifecycle. This
	# opt-in workload does not measure physical hand tracking or impact latency.
	var controller: MatchController = _main._match
	var ball: PingPongBall = _main._ball
	if controller.phase == MatchController.Phase.GAME_OVER:
		controller.start_match()
	elif controller.phase == MatchController.Phase.WAITING_SERVE and controller.server == 0 \
			and _elapsed - _last_launch > 2.0:
		_main._human.set_serve_ball_available(false)
		_main._human.serve_ball_released.emit(Vector3.ZERO, Vector3.ZERO)
		var origin := Vector3(-1.90, 0.98, 0.10)
		ball.launch_from(origin, Vector3(5.2, -0.8, 0.0), Vector3(0.0, 0.0, 25.0))
		controller.on_paddle_hit(_main._human.paddle, origin, 5.2, Vector3.RIGHT)
		_last_launch = _elapsed
	elif controller.phase == MatchController.Phase.RALLY \
			and controller.last_hitter_side == GameConstants.SIDE_AI \
			and controller.last_bounce_side == GameConstants.SIDE_PLAYER \
			and ball.global_position.x < -0.90 and ball.linear_velocity.x < 0.0 \
			and _elapsed - _last_launch > 1.0:
		controller.on_paddle_hit(_main._human.paddle, ball.global_position, 5.2, Vector3.RIGHT)
		if controller.phase == MatchController.Phase.RALLY:
			ball.launch_from(ball.global_position, Vector3(5.2, 1.8, 0.0), Vector3(0.0, 0.0, 25.0))
		_last_launch = _elapsed


func _mean(values: PackedFloat64Array) -> float:
	var total := 0.0
	for value in values:
		total += value
	return total / maxf(1.0, values.size())

func _percentile(values: PackedFloat64Array, percentile: float) -> float:
	return values[clampi(int(ceil(values.size() * percentile)) - 1, 0, values.size() - 1)]
