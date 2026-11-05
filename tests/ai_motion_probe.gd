extends SceneTree

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var robot := AIPlayer.new()
	root.add_child(robot)
	robot.set_physics_process(false)
	robot.set_difficulty(6)
	var targets: Array[Transform3D] = []
	for index in range(512):
		var t := float(index) / 180.0
		var center := Vector3(1.5 + 0.12 * sin(t * 5.0), 1.12 + 0.04 * sin(t * 8.0), 0.48 * sin(t * 4.0))
		var front := Vector3(-1.0, 0.20 + 0.08 * sin(t * 3.0), 0.15 * sin(t * 6.0)).normalized()
		# Freeze the original target sequence for comparable before/after data.
		var shaft := Vector3.UP.rotated(front, deg_to_rad(52.0 if center.z >= 0.0 else -52.0))
		shaft = (shaft - front * shaft.dot(front)).normalized()
		var pose_basis := Basis(shaft.cross(front).normalized(), shaft, front).orthonormalized()
		targets.append(Transform3D(pose_basis, center))
	var cost: Array[float] = []
	var speeds: Array[float] = []
	var accelerations: Array[float] = []
	var angular_speeds: Array[float] = []
	var angular_accelerations: Array[float] = []
	var previous_velocity := Vector3.ZERO
	var previous_angular := Vector3.ZERO
	var dt := 1.0 / 180.0
	for index in range(8192):
		var target := targets[index % targets.size()]
		var before := robot.paddle._target_transform
		var center_before := robot._target_center()
		var started := Time.get_ticks_usec()
		robot._set_pose(target.origin, target.basis, dt, false, index % 120 >= 80)
		var elapsed := Time.get_ticks_usec() - started
		var velocity := (robot._target_center() - center_before) / dt
		var turn := robot.paddle._target_transform.basis.get_rotation_quaternion() * before.basis.get_rotation_quaternion().inverse()
		if turn.w < 0.0:
			turn = Quaternion(-turn.x, -turn.y, -turn.z, -turn.w)
		var angular := Vector3.ZERO if turn.get_angle() < 0.00001 else turn.get_axis().normalized() * (turn.get_angle() / dt)
		if index >= 512:
			cost.append(float(elapsed))
			speeds.append(velocity.length())
			accelerations.append((velocity - previous_velocity).length() / dt)
			angular_speeds.append(angular.length())
			angular_accelerations.append((angular - previous_angular).length() / dt)
		previous_velocity = velocity
		previous_angular = angular
	var data := {"physics_hz": 180, "display_server": DisplayServer.get_name(), "processor": OS.get_processor_name(),
			"engine": Engine.get_version_info().string, "samples": cost.size(), "warmup": 512,
			"set_pose_us": _distribution(cost), "speed_m_s": _distribution(speeds),
			"acceleration_m_s2": _distribution(accelerations), "angular_speed_rad_s": _distribution(angular_speeds),
			"angular_acceleration_rad_s2": _distribution(angular_accelerations)}
	var output := FileAccess.open("res://tests/results/ai-motion-probe.json", FileAccess.WRITE)
	output.store_string(JSON.stringify(data, "  "))
	print("AI_MOTION_PROBE ", JSON.stringify(data))
	robot.queue_free()
	quit()

func _distribution(values: Array[float]) -> Dictionary:
	values.sort()
	return {"p50": values[int(values.size() * 0.5)], "p95": values[int(values.size() * 0.95)],
			"p99": values[int(values.size() * 0.99)], "max": values[-1]}
