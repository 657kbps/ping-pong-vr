extends SceneTree

const Telemetry = preload("res://scripts/physics_telemetry.gd")

func _initialize() -> void:
	if not Telemetry.enabled():
		assert(Telemetry.output_path().is_empty())
		Telemetry.record("disabled_probe", {"position": Vector3.ONE})
		Telemetry.flush()
		print("TELEMETRY_SMOKE disabled pass")
		quit(0)
		return
	Telemetry.record("trajectory_sample", {"trajectory_id": "SYNTHETIC-smoke", "t": 0.0,
		"position": Vector3(0, 1, 0), "velocity": Vector3(2, 1, 0), "spin": Vector3.ZERO})
	for duration in [10.0, 20.0, 30.0, 40.0, 100.0]:
		Telemetry.record("physics_timing", {"duration_us": duration, "backend": "SYNTHETIC-smoke"})
	Telemetry.record("prediction_actual", {"predicted_position": Vector3.ONE,
		"actual_position": Vector3(1.1, 1.0, 1.0), "horizon_s": 0.1})
	Telemetry.flush()
	var path: String = Telemetry.output_path()
	var file := FileAccess.open(path, FileAccess.READ)
	assert(file != null)
	var events: Array = []
	while not file.eof_reached():
		var line := file.get_line()
		if line.is_empty():
			continue
		var record = JSON.parse_string(line)
		assert(record is Dictionary)
		assert(record["schema_version"] == 1)
		events.append(record)
	assert(events.size() == 4)
	assert(events[0]["event"] == "session")
	assert(events[1]["data"]["position"] == [0.0, 1.0, 0.0])
	assert(events[2]["event"] == "prediction_actual")
	assert(events[3]["event"] == "physics_timing_distribution")
	assert(events[3]["data"]["count"] == 5)
	assert(events[3]["data"]["context"]["backend"] == "SYNTHETIC-smoke")
	assert(events[3]["data"]["p50_us"] == 30.0)
	assert(events[3]["data"]["p95_us"] == 100.0)
	print("TELEMETRY_SMOKE enabled pass path=", path)
	quit(0)
