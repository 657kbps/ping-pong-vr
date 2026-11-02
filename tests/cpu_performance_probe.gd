extends SceneTree

# Exact-output CPU A/B probe. Run with --headless --xr-mode off --path .
# --script res://tests/cpu_performance_probe.gd -- --no-debug-log
# Reference scripts are generated only from the requested pre-change backups.
const BACKUP := "res://.tools/performance-backup/scripts/"
var _checks := 0
var _failures := 0

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: ", label)

func _reference(filename: String) -> GDScript:
	var path := BACKUP + filename
	if not FileAccess.file_exists(path):
		push_error("Missing original backup: " + path)
		quit(1)
		return null
	var source := FileAccess.get_file_as_string(path)
	var lines := source.split("\n")
	lines.remove_at(0) # Remove class_name; the production global class stays intact.
	source = "\n".join(lines)
	if filename == "ai_player.gd":
		source = source.replace("Trajectory.", "ReferenceTrajectory.")
		source = source.replace("extends Node3D", "extends Node3D\nconst ReferenceTrajectory = preload(\"res://.tools/performance-backup/reference_trajectory.gd\")")
	var reference_path := "res://.tools/performance-backup/reference_" + filename
	var file := FileAccess.open(reference_path, FileAccess.WRITE)
	file.store_string(source)
	file.close()
	return load(reference_path) as GDScript

func _bench(label: String, reference: Callable, current: Callable, iterations: int) -> void:
	# Alternating batches reduce warm-up and machine-load bias. Report medians.
	for index in range(4):
		reference.call()
		current.call()
	var before: Array[float] = []
	var after: Array[float] = []
	for batch in range(9):
		for side in ([0, 1] if batch % 2 == 0 else [1, 0]):
			var operation := reference if side == 0 else current
			var started := Time.get_ticks_usec()
			for index in range(iterations):
				operation.call()
			var cost := float(Time.get_ticks_usec() - started) / float(iterations)
			if side == 0:
				before.append(cost)
			else:
				after.append(cost)
	before.sort()
	after.sort()
	print("CPU_BENCH ", JSON.stringify({"name": label, "reference_us": before[4], "current_us": after[4], "improvement_percent": (1.0 - after[4] / before[4]) * 100.0, "iterations_per_batch": iterations}))

func _run() -> void:
	var original_rate := Engine.physics_ticks_per_second
	var reference_trajectory := _reference("trajectory.gd")
	var reference_net := _reference("soft_net.gd")
	var reference_ai := _reference("ai_player.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 207190
	for index in range(24):
		var origin := Vector3(rng.randf_range(-1.6, 1.6), rng.randf_range(0.81, 1.9), rng.randf_range(-0.7, 0.7))
		var velocity := Vector3(rng.randf_range(-10.0, 10.0), rng.randf_range(-3.0, 4.0), rng.randf_range(-2.0, 2.0))
		var spin := Vector3(rng.randf_range(-120.0, 120.0), rng.randf_range(-120.0, 120.0), rng.randf_range(-120.0, 120.0))
		_check(reference_trajectory.predict_intercept(origin, velocity, spin, 1.3) == Trajectory.predict_intercept(origin, velocity, spin, 1.3), "predict_intercept exact %d" % index)
		_check(reference_trajectory.return_window(origin, velocity, spin, index % 2) == Trajectory.return_window(origin, velocity, spin, index % 2), "return_window exact %d" % index)
		_check(reference_trajectory.predict_crossing(origin, velocity, spin, 1.3) == Trajectory.predict_crossing(origin, velocity, spin, 1.3), "predict_crossing exact %d" % index)
		for step in [1.0 / 60.0, 1.0 / 120.0, 1.0 / 180.0]:
			_check(reference_trajectory.evaluate_first_bounce(origin, velocity, spin, 2.2, step) == Trajectory.evaluate_first_bounce(origin, velocity, spin, 2.2, step), "first_bounce exact %d dt=%f" % [index, step])
		_check(reference_trajectory.find_shot(origin, Vector3(-0.7, 0.76, 0.1), spin) == Trajectory.find_shot(origin, Vector3(-0.7, 0.76, 0.1), spin), "find_shot exact %d" % index)
		_check(reference_trajectory.find_serve(Vector3(1.52, 1.2, 0.15), spin) == Trajectory.find_serve(Vector3(1.52, 1.2, 0.15), spin), "find_serve exact %d" % index)
	var before_net = reference_net.new()
	var after_net := SoftNet.new()
	after_net.sleep_enabled = false # Dedicated net_sleep_probe verifies the sleep approximation.
	before_net._build_particle_grid()
	after_net._build_particle_grid()
	before_net._paddles = [null]
	after_net._paddles = [null]
	for rate in [90, 180, 360]:
		Engine.physics_ticks_per_second = rate
		for tick in range(180):
			if tick % 30 == 0:
				var y := 0.81 + float(tick % 3) * 0.03
				before_net._deform_patch(y, 0.13, Vector3.RIGHT, 0.018)
				after_net._deform_patch(y, 0.13, Vector3.RIGHT, 0.018)
				before_net._apply_patch_impulse(y, 0.13, Vector3(0.004, 0.001, -0.001))
				after_net._apply_patch_impulse(y, 0.13, Vector3(0.004, 0.001, -0.001))
			before_net._physics_process(1.0 / rate)
			after_net._physics_process(1.0 / rate)
			_check(before_net._positions == after_net._positions and before_net._velocities == after_net._velocities and before_net._previous == after_net._previous, "net exact rate=%d tick=%d" % [rate, tick])
	Engine.physics_ticks_per_second = original_rate
	before_net._build_displacement_texture()
	after_net._build_displacement_texture()
	var duplicate_uploads := 0
	for tick in range(1200):
		before_net._physics_process(1.0 / original_rate)
		after_net._physics_process(1.0 / original_rate)
		_check(before_net._positions == after_net._positions and before_net._velocities == after_net._velocities, "quiet net exact tick=%d" % tick)
		if tick % 2 == 0:
			var old_data := after_net._last_displacement_data
			before_net._update_displacement_texture()
			after_net._update_displacement_texture()
			_check(before_net._displacement_image.get_data() == after_net._last_displacement_data, "displayed net bytes exact tick=%d" % tick)
			if old_data == after_net._last_displacement_data:
				duplicate_uploads += 1
	print("CPU_TEXTURE_UPLOADS ", JSON.stringify({"render_frames": 600, "identical_uploads_skipped": duplicate_uploads, "current_uploads": 600 - duplicate_uploads, "physics_steps": 1200}))
	print("CPU_GRID ", JSON.stringify({"particles": after_net._positions.size(), "constraints": after_net._constraint_a.size(), "iterations": SoftNet.SOLVER_ITERATIONS, "physics_hz": original_rate}))
	var before_ai = reference_ai.new()
	var after_ai := AIPlayer.new()
	var before_paddle := Paddle.new()
	var after_paddle := Paddle.new()
	before_ai.paddle = before_paddle
	after_ai.paddle = after_paddle
	for preset in ["soft", "balanced", "hard"]:
		before_paddle.front_rubber = GameConstants.rubber_preset(preset)
		after_paddle.front_rubber = GameConstants.rubber_preset(preset)
		for index in range(12):
			var contact := Vector3(rng.randf_range(0.4, 1.7), rng.randf_range(0.86, 1.5), rng.randf_range(-0.7, 0.7))
			var incoming := Vector3(rng.randf_range(2.0, 10.0), rng.randf_range(-2.0, 2.0), rng.randf_range(-2.0, 2.0))
			var spin := Vector3(0.0, rng.randf_range(-120.0, 120.0), rng.randf_range(-120.0, 120.0))
			before_ai._solve_stroke(contact, incoming, spin)
			after_ai._solve_stroke(contact, incoming, spin)
			_check(before_ai._stroke_front == after_ai._stroke_front and before_ai._stroke_velocity == after_ai._stroke_velocity, "AI exact %s %d" % [preset, index])
	var bench_origin := Vector3(1.25, 1.1, 0.2)
	var bench_incoming := Vector3(6.0, -1.0, 0.4)
	var bench_spin := Vector3(0.0, 80.0, -120.0)
	_bench("trajectory_first_bounce_60hz", func(): return reference_trajectory.evaluate_first_bounce(bench_origin, Vector3(-6.0, 1.2, 0.0), bench_spin, 2.2, 1.0 / 60.0), func(): return Trajectory.evaluate_first_bounce(bench_origin, Vector3(-6.0, 1.2, 0.0), bench_spin, 2.2, 1.0 / 60.0), 500)
	_bench("trajectory_return_window", func(): return reference_trajectory.return_window(Vector3(-1.5, 1.0, 0.2), Vector3(6.0, 1.5, 0.0), bench_spin, 0), func(): return Trajectory.return_window(Vector3(-1.5, 1.0, 0.2), Vector3(6.0, 1.5, 0.0), bench_spin, 0), 150)
	_bench("trajectory_find_serve", func(): return reference_trajectory.find_serve(Vector3(1.52, 1.2, 0.15), bench_spin), func(): return Trajectory.find_serve(Vector3(1.52, 1.2, 0.15), bench_spin), 5)
	_bench("ai_solve_87_candidates", func(): before_ai._solve_stroke(bench_origin, bench_incoming, bench_spin), func(): after_ai._solve_stroke(bench_origin, bench_incoming, bench_spin), 20)
	_bench("soft_net_physics_step", func(): before_net._physics_process(1.0 / original_rate), func(): after_net._physics_process(1.0 / original_rate), 50)
	before_net._build_displacement_texture()
	after_net._build_displacement_texture()
	_bench("soft_net_texture_update", func(): before_net._update_displacement_texture(), func(): after_net._update_displacement_texture(), 200)
	var logger := DebugLogger.new()
	root.add_child(logger)
	_check(not logger.is_physics_processing(), "unconfigured logger has no physics callback")
	logger.setup(null, null, null, null, null, false)
	_check(not logger.enabled and not logger.is_physics_processing(), "disabled logger has no physics callback")
	logger.free()
	before_net.free()
	after_net.free()
	before_ai.free()
	after_ai.free()
	before_paddle.free()
	after_paddle.free()
	print("CPU PERFORMANCE PROBE RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
