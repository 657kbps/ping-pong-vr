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

func configure(main: Node, config: Dictionary) -> void:
	_main = main
	_config = config

func _ready() -> void:
	_phases = _config.get("phases", ["menu", "idle", "rally", "net", "door", "window"])
	_net = _main.get_node_or_null("Arena/SoftNet")
	if _net == null:
		_net = _main.find_child("SoftNet", true, false)
	print("PERF_CONFIG ", JSON.stringify(_config), " user_dir=", OS.get_user_data_dir())
	print("PERF_RENDER_TARGET viewport=", get_viewport().size, " xr=", _main._xr_interface.get_render_target_size())
	for node_name in _config.get("hide_nodes", []):
		var item := _main.find_child(str(node_name), true, false) as Node3D
		if item != null:
			item.visible = false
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

func _process(delta: float) -> void:
	_elapsed += delta
	var duration := maxf(5.0, float(_config.get("phase_seconds", 30.0)))
	var index := int(_elapsed / duration) % _phases.size()
	if index != _phase_index:
		_phase_index = index
		_enter_phase(str(_phases[index]))
	var phase := str(_phases[index])
	if bool(_config.get("fixed_view", true)):
		var human = _main._human
		var yaw := _base_yaw
		if phase == "sweep":
			yaw += sin(_elapsed * 0.25) * PI
		var target := Transform3D(Basis(Vector3.UP, yaw), Vector3(-2.30, 1.65, 0.0))
		# Counter the resting headset pose only in the opt-in automated benchmark.
		human.xr_origin.global_transform = target * human.camera.transform.affine_inverse()
	if phase in ["rally", "net", "sweep"] and _elapsed - _last_launch > 1.0:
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
			"frame_max_ms": _frame_ms[-1], "physics_mean_ms": _mean(_physics_ms),
			"process_mean_ms": _mean(_process_ms),
			"draws": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
			"primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)}
		print("PERF ", JSON.stringify(info))
		_frame_ms.clear()
		_physics_ms.clear()
		_process_ms.clear()

func _enter_phase(phase: String) -> void:
	_base_yaw = -PI * 0.5
	if phase == "door":
		_base_yaw = PI
	elif phase == "window":
		_base_yaw = 0.0
	if phase == "menu":
		_main._match.prepare_menu()
		_main._menu.show_menu(false)
	else:
		_main._menu.hide_menu()
		_main._match.start_match()
		_main._match.set_process(false)
		_main._human.set_serve_ball_available(false)
		_main._ai.set_rally_active(phase in ["rally", "sweep"])
	print("PERF_PHASE ", phase)

func _mean(values: PackedFloat64Array) -> float:
	var total := 0.0
	for value in values:
		total += value
	return total / maxf(1.0, values.size())

func _percentile(values: PackedFloat64Array, percentile: float) -> float:
	return values[clampi(int(ceil(values.size() * percentile)) - 1, 0, values.size() - 1)]
