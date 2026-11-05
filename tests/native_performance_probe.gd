extends SceneTree

# Desktop native physics probe. Device telemetry provides headset measurements;
# these desktop numbers are not accepted as proof of PICO frame budgets.
var _robot: AIPlayer
var _net: SoftNet


func _initialize() -> void:
	call_deferred("_run")


func _measure(operation: Callable, count: int) -> Dictionary:
	for _index in range(10):
		operation.call()
	var samples: Array[float] = []
	for _index in range(count):
		var started := Time.get_ticks_usec()
		operation.call()
		samples.append(float(Time.get_ticks_usec() - started))
	samples.sort()
	var total := 0.0
	for sample in samples:
		total += sample
	return {"warmup_samples": 10, "samples": count, "mean_us": total / count,
		"p50_us": samples[int(count * 0.5)], "p95_us": samples[mini(int(count * 0.95), count - 1)],
		"p99_us": samples[mini(int(count * 0.99), count - 1)]}


func _stroke() -> void:
	_robot._solve_stroke(Vector3(1.25, 1.1, 0), Vector3(5, -1, 0), Vector3.ZERO)


func _window() -> void:
	Trajectory.return_window(Vector3(-1.5, 1.0, 0.2), Vector3(6, 1.5, 0), Vector3.ZERO, 0)


func _intercept() -> void:
	_robot._native.ai_intercept(Vector3(-1.5, 1.0, 0.2), Vector3(6, 1.5, 0), Vector3.ZERO,
			0, Vector3(1.65, 1.13, 0.12), 40.0, INF, 1.95)


func _serve_batch() -> void:
	_robot._native.ai_serve_begin(Vector3(1.52, 1.08, 0.1), Vector3(0, 120, -120), Vector3(-0.35, 0.76, -0.4), Vector3.ZERO)
	_robot._native.ai_serve_step()


func _net_step() -> void:
	_net._physics_process(1.0 / 180.0)


func _run() -> void:
	_robot = AIPlayer.new()
	_robot.difficulty = 4
	root.add_child(_robot)
	_robot.set_physics_process(false)
	_net = SoftNet.new()
	_net.sleep_enabled = false
	_net._build_particle_grid()
	_net._paddles = [null]
	var legacy_comparison := _measure(_stroke, 200)
	var tiers: Array[Dictionary] = []
	for level in range(1, 7):
		_robot.set_difficulty(level)
		_robot.requested_technique = AIPlayer.Technique.TOPSPIN if level >= 3 else AIPlayer.Technique.FEED
		_robot.shot_target = Vector3(-0.95, 0.76, -0.45) if level >= 3 else Vector3(-0.72, 0.76, 0.0)
		tiers.append({"level": level, "name": _robot.get_difficulty_name(), "requested_technique": _robot.requested_technique, "solve": _measure(_stroke, 200)})
	var result := {"backend": "rust", "engine": Engine.get_version_info()["string"],
		"profile_id": str(NativePhysics.profile().get("profile_id", "")),
		"profile_path": OS.get_environment("PINGPONG_PHYSICS_PROFILE") if not OS.get_environment("PINGPONG_PHYSICS_PROFILE").is_empty() else NativePhysics.DEFAULT_PROFILE,
		"display_server": DisplayServer.get_name(), "processor": OS.get_processor_name(),
		"processor_count": OS.get_processor_count(),
		"physics_hz": Engine.physics_ticks_per_second,
		"solve_stroke": legacy_comparison, "tiers": tiers,
		"intercept_stream": _measure(_intercept, 500), "serve_four_candidates": _measure(_serve_batch, 500),
		"return_window": _measure(_window, 500),
		"awake_net_step": _measure(_net_step, 500), "net_debug_mirror": _net._debug_arrays}
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://tests/results"))
	var file := FileAccess.open("res://tests/results/native-performance-rust.json", FileAccess.WRITE)
	if file == null:
		printerr("Cannot write benchmark result")
		quit(1)
		return
	file.store_string(JSON.stringify(result, "  "))
	file.close()
	print("PHYSICS PERFORMANCE ", JSON.stringify(result))
	_robot.free()
	_net.free()
	quit()
