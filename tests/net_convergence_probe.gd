extends SceneTree

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var reference := load("res://.tools/performance-backup/reference_soft_net.gd") as GDScript
	for disturbed in [false, true]:
		var net = reference.new()
		net._build_particle_grid()
		net._paddles = [null]
		if disturbed:
			net._deform_patch(0.83, 0.13, Vector3.RIGHT, 0.04)
			net._apply_patch_impulse(0.83, 0.13, Vector3(0.006, 0.001, -0.001))
		var two_previous: PackedVector3Array = net._positions.duplicate()
		var previous: PackedVector3Array = net._positions.duplicate()
		var one_exact := 0
		var two_exact := 0
		var last_window_delta := 0.0
		var last_window_speed := 0.0
		for tick in range(7200):
			net._physics_process(1.0 / 180.0)
			var max_delta := 0.0
			var max_two_delta := 0.0
			var max_speed := 0.0
			for index in range(net._positions.size()):
				max_delta = maxf(max_delta, net._positions[index].distance_to(previous[index]))
				max_two_delta = maxf(max_two_delta, net._positions[index].distance_to(two_previous[index]))
				max_speed = maxf(max_speed, net._velocities[index].length())
			one_exact = one_exact + 1 if max_delta == 0.0 else 0
			two_exact = two_exact + 1 if max_two_delta == 0.0 else 0
			last_window_delta = maxf(last_window_delta, max_delta)
			last_window_speed = maxf(last_window_speed, max_speed)
			if tick in [179, 359, 719, 1199, 1799, 3599, 7199]:
				print("NET_CONVERGENCE ", JSON.stringify({"disturbed": disturbed, "tick": tick + 1, "last_step_delta_m": max_delta, "last_speed_mps": max_speed, "max_window_delta_m": last_window_delta, "max_window_speed_mps": last_window_speed, "one_step_exact_run": one_exact, "two_step_exact_run": two_exact, "two_step_delta_m": max_two_delta}))
				last_window_delta = 0.0
				last_window_speed = 0.0
			two_previous = previous
			previous = net._positions.duplicate()
		net.free()
	quit()
