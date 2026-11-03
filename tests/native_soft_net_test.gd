extends SceneTree

# Native-only cloth regression. The GDScript fallback solver was removed;
# these checks require RustSoftNet and its compatibility array mirror.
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

func _fixture() -> SoftNet:
	var net := SoftNet.new()
	net._build_particle_grid()
	net._paddles = [null]
	return net


func _exercise() -> void:
	var net := _fixture()
	_check(not net._debug_arrays, "construction does not enable array mirroring")
	for _tick in range(30):
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(not net._debug_arrays, "normal physics leaves arrays in native ownership")
	var middle := net._grid_index(10, 3)
	var original := net._positions[middle]
	_check(net._debug_arrays, "array access enables compatibility mirroring")
	net._positions[middle] = original + Vector3(0.025, 0.0, 0.0)
	net._velocities[middle] = Vector3(0.2, 0.0, 0.0)
	net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(net._positions[middle].x > 0.005, "direct particle edits survive the next native step")
	var pinned := net._positions[middle]
	net._inverse_mass[middle] = 0.0
	net._deform_patch(pinned.y, pinned.z, Vector3.RIGHT, 0.015)
	net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(net._positions[middle] == pinned, "direct inverse-mass edits pin particles")
	var boundary := net._grid_index(10, SoftNet.ROWS)
	net._rest_positions[boundary].y += 0.001
	net._physics_process(1.0 / Engine.physics_ticks_per_second)
	_check(absf(net._positions[boundary].y - net._rest_positions[boundary].y) < 0.000001,
			"direct support edits are imported before constraints")
	net._last_net_hit_frame[123] = 99
	net._build_particle_grid()
	net._build_particle_grid()
	_check(net._last_net_hit_frame.is_empty(), "reset clears event cooldown caches")
	_check(net._positions == net._rest_positions, "reset restores the complete rest shape")
	var support := Transform3D(Basis(Vector3.UP, 0.7), Vector3(1.3, 0.5, -0.3))
	net.transform = support
	var previous := support * Vector3(-0.04, 0.84, 0.13)
	var current := support * Vector3(-0.005, 0.84, 0.13)
	var incoming := support.basis * Vector3(7.0, 0.2, 0.0)
	var result := net.resolve_native_ball(previous, current, incoming, Vector3.ZERO)
	_check(result["touched"], "rotated and translated net catches the swept ball")
	var local_position: Vector3 = support.affine_inverse() * (result["position"] as Vector3)
	var local_velocity: Vector3 = support.basis.inverse() * (result["velocity"] as Vector3)
	var local_contact: Vector3 = support.affine_inverse() * (result["contact_position"] as Vector3)
	_check(local_position.x < -0.019 and absf(local_contact.x) < 0.00001,
			"corrected position and contact point return in world coordinates")
	_check(local_velocity.x < 2.0, "world velocity receives the cloth impulse")
	_check(net._sample_velocity(0.84, 0.13).x > 0.0,
			"opposite impulse reaches the Rust-owned particle patch")
	net._build_displacement_texture()
	net._update_displacement_texture()
	_check(net._last_displacement_data.size() == 21 * 7 * 4,
			"texture contains one RGBA pixel for each particle")
	var before := net._last_displacement_data
	net._update_displacement_texture()
	_check(net._last_displacement_data == before and not net._visual_dirty,
			"unchanged texture data stays unchanged after rendering")
	var ball := ContactBall.new()
	net.consume_native_contact(ball, result["contact_position"], result["impact_speed"])
	net.consume_native_contact(ball, result["contact_position"], result["impact_speed"])
	_check(ball.contacts == 1 and not net._sleeping,
			"native contacts wake cloth and preserve event cooldown")
	ball.free()
	net.free()


func _sleep_and_benchmark() -> void:
	var net := _fixture()
	for _tick in range(900):
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
		if net._sleeping:
			break
	_check(net._sleeping, "undisturbed net reaches sleep")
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
	_check(not net._sleeping, "support movement wakes sleeping cloth")
	net.sleep_enabled = false
	var started := Time.get_ticks_usec()
	for _tick in range(360):
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
	var cost := float(Time.get_ticks_usec() - started) / 360.0
	_check(not net._debug_arrays, "benchmark does not trigger debug array copies")
	print("SOFT_NET_NATIVE_BENCH ", JSON.stringify({"physics_us": cost, "debug_mirror": net._debug_arrays}))
	net.free()


func _texture_bytes() -> void:
	var net := _fixture()
	net._deform_patch(0.83, 0.13, Vector3.RIGHT, 0.025)
	net._build_displacement_texture()
	net._update_displacement_texture()
	var expected := Image.create(SoftNet.COLUMNS + 1, SoftNet.ROWS + 1, false, Image.FORMAT_RGBA8)
	expected.fill(Color(0.5, 0.5, 0.5, 1.0))
	var scale := 0.5 / SoftNet.DISPLACEMENT_TEXTURE_RANGE
	for row in range(SoftNet.ROWS + 1):
		for column in range(SoftNet.COLUMNS + 1):
			var index := net._grid_index(column, row)
			var displacement := net._positions[index] - net._rest_positions[index]
			expected.set_pixel(column, row, Color(
					clampf(displacement.x * scale + 0.5, 0.0, 1.0),
					clampf(displacement.y * scale + 0.5, 0.0, 1.0),
					clampf(displacement.z * scale + 0.5, 0.0, 1.0), 1.0))
	_check(net._last_displacement_data == expected.get_data(),
			"Rust packed RGBA bytes match the compatibility mirror")
	net.free()


func _modal_shape() -> void:
	for center in [-0.8, -0.13, 0.0, 0.41, 0.83]:
		for side in [-1.0, 1.0]:
			var net := _fixture()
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
			_check(sane, "signed unimodal width bow, no vertical/ripple modes, monotone bounded return z=" + str(center))
			_check(net._positions == net._rest_positions, "exact rest after damped return")
			_check(net._sleeping, "damped bow sleeps while contact checks remain enabled")
			net._deform_patch(0.84, -center, Vector3.LEFT * side, 0.025)
			_check(not net._sleeping, "reverse contact wakes resting bow")
			net.free()


func _run() -> void:
	var hz := Engine.physics_ticks_per_second
	Engine.physics_ticks_per_second = 180
	_check(NativePhysics.available() and ClassDB.class_exists("RustSoftNet"), "native mode loads RustSoftNet")
	if NativePhysics.available():
		_modal_shape()
		_exercise()
		_sleep_and_benchmark()
		_texture_bytes()
	Engine.physics_ticks_per_second = hz
	print("NATIVE SOFT NET TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
