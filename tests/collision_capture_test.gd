extends SceneTree

# Real bridge capture smoke; no XR runtime or device data is required.
var _checks := 0
var _failures := 0

func _initialize() -> void:
	ProjectSettings.set_setting("physics/telemetry/enabled", true)
	ProjectSettings.set_setting("physics/telemetry/collision_capture", true)
	call_deferred("_run")

func _check(label: String, ok: bool) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: ", label)
	else:
		print("PASS: ", label)

func _run() -> void:
	_check("native kernel required", NativePhysics.available() and ClassDB.class_exists("RustBallKernel"))
	if not NativePhysics.available():
		quit(1)
		return
	var previous := OS.get_environment("PINGPONG_BALL_BACKEND")
	OS.set_environment("PINGPONG_BALL_BACKEND", "native")
	var paddle := Paddle.new()
	paddle.controlled_by = "human"
	root.add_child(paddle)
	paddle.set_target_transform(Transform3D(Basis.IDENTITY, Vector3(2.0, 2.0, 0.0)), true)
	paddle.update_visual_transform(paddle.global_transform)
	var ball := PingPongBall.new()
	root.add_child(ball)
	ball.set_physics_process(false)
	ball.set_paddles([paddle])
	_check("rebuilt native bridge exposes opt-in capture", ball._native_ball.has_method("set_collision_capture"))
	ball.launch_from(Vector3(2.0, 2.165, 0.05), Vector3(0.0, 0.0, -8.0), Vector3.ZERO)
	ball._step_native_ball(1.0 / 90.0)
	# Capture real contact-free flight as well as the first hit, then leave
	# the proximity window so the analyzer also exercises its replay checks.
	for index in range(16):
		ball._step_native_ball(1.0 / 90.0)
	PhysicsTelemetry.flush()
	var file := FileAccess.open(PhysicsTelemetry.output_path(), FileAccess.READ)
	var profile_event := {}
	var tick_event := {}
	var tick_count := 0
	if file != null:
		while not file.eof_reached():
			var text := file.get_line()
			if text.strip_edges().is_empty():
				continue
			var record = JSON.parse_string(text)
			if not record is Dictionary:
				continue
			if record.get("event") == "collision_profile":
				profile_event = record["data"]
			if record.get("event") == "collision_tick":
				tick_count += 1
				if tick_event.is_empty():
					tick_event = record["data"]
	_check("nearby flight captured but far ticks gated out", tick_count > 1 and tick_count < 17)
	_check("profile metadata captured before replay inputs", not profile_event.is_empty())
	_check("near-paddle native tick captured", not tick_event.is_empty())
	if not tick_event.is_empty():
		var motion: Dictionary = tick_event["paddle_motions"][0]
		_check("motion quaternions serialized in XYZW arrays", motion["rotation"].size() == 4 and motion["end_rotation"].size() == 4)
		var tracking: Dictionary = tick_event["tracking"][0]
		_check("target and visual clocks captured", tracking["target_sample_us"] > 0 and tracking["visual_sample_us"] > 0)
		var result: Dictionary = tick_event["kernel_result"]
		_check("native diagnostics capture real blade candidate", result.get("collision_diagnostics", [{}])[0].get("blade_candidates", 0) > 0)
		_check("contact has incoming and outgoing center positions", not result["events"].is_empty() and result["events"][0].has("incoming_position") and result["events"][0].has("outgoing_position"))
		_check("diagnostic time is a native tick clock", result.has("kernel_time_start"))
	print("COLLISION CAPTURE OUTPUT: ", ProjectSettings.globalize_path(PhysicsTelemetry.output_path()))
	print("COLLISION CAPTURE TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	ball.free()
	paddle.free()
	OS.set_environment("PINGPONG_BALL_BACKEND", previous)
	quit(1 if _failures else 0)
