extends SceneTree

# Runs both backends in-process; native assertions require a built extension.
# godot --headless --xr-mode off --path . --script res://tests/native_soft_net_test.gd -- --no-debug-log
var _checks := 0
var _failures := 0

class ContactBall extends Node:
	var contacts := 0
	func notify_net_contact(_point: Vector3, _speed: float) -> void:
		contacts += 1

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)

func _fixture(native: bool) -> SoftNet:
	var net := SoftNet.new()
	net._build_particle_grid()
	net._paddles = [null]
	if not native:
		net._native_net = null
	return net

func _exercise(native: bool) -> void:
	var label := "native" if native else "fallback"
	var net := _fixture(native)
	_check(not net._debug_arrays, label + ": construction does not enable array mirroring")
	for _tick in range(30):
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(not net._debug_arrays, label + ": normal physics leaves arrays in native ownership")
	var middle := net._grid_index(10, 3)
	var original := net._positions[middle]
	_check(net._debug_arrays == native, label + ": array access enables compatibility only when native")
	net._positions[middle] = original + Vector3(0.025, 0.0, 0.0)
	net._velocities[middle] = Vector3(0.2, 0.0, 0.0)
	net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(net._positions[middle].x > 0.005, label + ": direct particle edits survive the next native step")
	if native:
		var pinned := net._positions[middle]
		net._inverse_mass[middle] = 0.0
		net._deform_patch(pinned.y, pinned.z, Vector3.RIGHT, 0.015)
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
		_check(net._positions[middle] == pinned, label + ": direct inverse-mass edits pin particles and refresh constraint shares")
	var boundary := net._grid_index(10, SoftNet.ROWS)
	net._rest_positions[boundary].y += 0.001
	net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(absf(net._positions[boundary].y - net._rest_positions[boundary].y) < 0.000001,
			label + ": direct support edits are imported before constraints")
	net._last_ball_position[123] = Vector3.ONE
	net._last_net_hit_frame[123] = 99
	net._build_particle_grid()
	net._build_particle_grid()
	_check(net._constraint_a.is_empty() and net._boundary_indices.size() == 42,
			label + ": repeated reset does not duplicate topology")
	_check(net._last_ball_position.is_empty() and net._last_net_hit_frame.is_empty(),
			label + ": reset clears swept-ball and event cooldown caches")
	# Rebuild restores configured backend; force the fallback again for this case.
	if not native:
		net._native_net = null
	_check(net._positions == net._rest_positions, label + ": reset restores the complete rest shape")
	var support := Transform3D(Basis(Vector3.UP, 0.7), Vector3(1.3, 0.5, -0.3))
	net.transform = support
	var previous := support * Vector3(-0.04, 0.84, 0.13)
	var current := support * Vector3(-0.005, 0.84, 0.13)
	var incoming := support.basis * Vector3(7.0, 0.2, 0.0)
	var result := net.resolve_native_ball(previous, current, incoming, Vector3.ZERO)
	_check(result["touched"], label + ": rotated and translated net catches the swept ball")
	var local_position: Vector3 = support.affine_inverse() * (result["position"] as Vector3)
	var local_velocity: Vector3 = support.basis.inverse() * (result["velocity"] as Vector3)
	var local_contact: Vector3 = support.affine_inverse() * (result["contact_position"] as Vector3)
	_check(local_position.x < -0.019 and absf(local_contact.x) < 0.00001,
			label + ": corrected position and contact point return in world coordinates")
	_check(local_velocity.x < 2.0, label + ": world velocity receives the cloth impulse")
	_check(net._sample_velocity(0.84, 0.13).x > 0.0,
			label + ": opposite impulse reaches the Rust-owned particle patch")
	net._build_displacement_texture()
	net._update_displacement_texture()
	_check(net._last_displacement_data.size() == 21 * 7 * 4,
			label + ": texture contains one RGBA pixel for each particle")
	var before := net._last_displacement_data
	net._update_displacement_texture()
	_check(net._last_displacement_data == before and not net._visual_dirty,
			label + ": unchanged texture data stays unchanged after rendering")
	var ball := ContactBall.new()
	net.consume_native_contact(ball, result["contact_position"], result["impact_speed"])
	net.consume_native_contact(ball, result["contact_position"], result["impact_speed"])
	_check(ball.contacts == 1 and not net._sleeping,
			label + ": native contacts wake cloth and preserve event cooldown")
	ball.free()
	net.free()

func _sleep_and_benchmark(native: bool) -> void:
	var net := _fixture(native)
	for _tick in range(900):
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
		if net._sleeping:
			break
	_check(net._sleeping, "native" + str(native) + ": undisturbed net reaches sleep")
	var miss := net.resolve_native_ball(Vector3(-0.02, 1.6, 0.0), Vector3(0.02, 1.6, 0.0), Vector3.RIGHT * 7.0, Vector3.ZERO)
	_check(net._sleeping and not miss["touched"], "above-net ball crossing does not wake sleeping cloth")
	net._build_displacement_texture()
	net._process(0.0)
	var asleep_data := net._last_displacement_data
	for _frame in range(10):
		net._process(0.0)
	_check(net._sleeping and not net._visual_dirty and net._last_displacement_data == asleep_data,
			"sleeping render frames keep texture clean and state asleep")
	net.transform = Transform3D(Basis(Vector3.UP, 0.4), Vector3(0.6, 0.2, 0.1))
	net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(not net._sleeping, "native" + str(native) + ": support movement wakes sleeping cloth")
	net.sleep_enabled = false
	var started := Time.get_ticks_usec()
	for _tick in range(360):
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
	var cost := float(Time.get_ticks_usec() - started) / 360.0
	_check(not net._debug_arrays, "benchmark does not trigger debug array copies")
	print("SOFT_NET_NATIVE_BENCH ", JSON.stringify({"native": native, "physics_us": cost, "debug_mirror": net._debug_arrays}))
	net.free()

func _solver_parity() -> void:
	var native := _fixture(true)
	var fallback := _fixture(false)
	native.sleep_enabled = false
	fallback.sleep_enabled = false
	var hz := Engine.physics_ticks_per_second
	var position_error := 0.0
	var velocity_error := 0.0
	for rate in [90, 180, 360]:
		Engine.physics_ticks_per_second = rate
		for tick in range(90):
			if tick % 30 == 0:
				native._deform_patch(0.83, 0.13, Vector3.RIGHT, 0.018)
				fallback._deform_patch(0.83, 0.13, Vector3.RIGHT, 0.018)
				native._apply_patch_impulse(0.83, 0.13, Vector3(0.004, 0.001, -0.001))
				fallback._apply_patch_impulse(0.83, 0.13, Vector3(0.004, 0.001, -0.001))
			native._physics_process(1.0 / rate)
			fallback._physics_process(1.0 / rate)
			var positions := native._positions
			var velocities := native._velocities
			for index in range(positions.size()):
				position_error = maxf(position_error, positions[index].distance_to(fallback._positions[index]))
				velocity_error = maxf(velocity_error, velocities[index].distance_to(fallback._velocities[index]))
	Engine.physics_ticks_per_second = hz
	_check(position_error < 0.00001 and velocity_error < 0.001,
			"Rust cloth tracks fallback at90/180/360Hz: position=%.9f velocity=%.9f" % [position_error, velocity_error])
	print("SOFT_NET_PARITY ", JSON.stringify({"max_position_error": position_error, "max_velocity_error": velocity_error}))
	native.free()
	fallback.free()


func _texture_parity() -> void:
	var native := _fixture(true)
	var fallback := _fixture(false)
	native._deform_patch(0.83, 0.13, Vector3.RIGHT, 0.025)
	fallback._positions = native._positions.duplicate()
	fallback._rest_positions = native._rest_positions.duplicate()
	native._build_displacement_texture()
	fallback._build_displacement_texture()
	native._update_displacement_texture()
	fallback._update_displacement_texture()
	_check(native._last_displacement_data == fallback._last_displacement_data,
			"Rust packed RGBA bytes match Godot Image encoding for the same state: native=%s fallback=%s" % [str(native._last_displacement_data.slice(0, 12)), str(fallback._last_displacement_data.slice(0, 12))])
	native.free()
	fallback.free()


func _modal_shape(native: bool) -> void:
	var label := "native" if native else "fallback"
	for center in [-0.8, -0.13, 0.0, 0.41, 0.83]:
		for side in [-1.0, 1.0]:
			var net := _fixture(native)
			net._deform_patch(0.84, center, Vector3.RIGHT * side, 0.05)
			var sane := true
			var old_peak := SoftNet.MAX_DISPLACEMENT
			for _tick in range(360):
				var positions := net._positions
				var rest := net._rest_positions
				var rising := true
				var previous := 0.0
				var peak := 0.0
				for column in range(SoftNet.COLUMNS + 1):
					var x := absf(positions[column].x)
					if x < previous - 1.0e-8:
						rising = false
					if x > previous + 1.0e-8 and not rising:
						sane = false
					peak = maxf(peak, x)
					for row in range(SoftNet.ROWS + 1):
						var i := net._grid_index(column, row)
						sane = sane and positions[i].x == positions[column].x and positions[i].x * side >= 0.0
						sane = sane and positions[i].y == rest[i].y and positions[i].z == rest[i].z
					previous = x
				sane = sane and peak <= old_peak + 1.0e-8 and peak <= SoftNet.MAX_DISPLACEMENT
				old_peak = peak
				net._physics_process(1.0 / 180.0)
			_check(sane, label + ": signed unimodal width bow, no vertical/ripple modes, monotone bounded return z=" + str(center))
			_check(net._positions == net._rest_positions, label + ": exact rest after damped return")
			_check(net._sleeping, label + ": damped bow sleeps while contact checks remain enabled")
			net._deform_patch(0.84, -center, Vector3.LEFT * side, 0.025)
			_check(not net._sleeping, label + ": reverse contact wakes resting bow")
			net.free()


func _run() -> void:
	var hz := Engine.physics_ticks_per_second
	Engine.physics_ticks_per_second = 180
	var native := NativePhysics.available() and ClassDB.class_exists("RustSoftNet")
	if NativePhysics.enabled():
		_check(native, "native mode loads RustSoftNet")
	_modal_shape(false)
	_exercise(false)
	_sleep_and_benchmark(false)
	if native:
		_modal_shape(true)
		_exercise(true)
		_sleep_and_benchmark(true)
		_solver_parity()
		_texture_parity()
	Engine.physics_ticks_per_second = hz
	print("NATIVE SOFT NET TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
