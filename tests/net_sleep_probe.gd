extends SceneTree

const ARENA := preload("res://scenes/arena.tscn")
var _checks := 0
var _failures := 0

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: ", label)

func _sleeping_fixture() -> SoftNet:
	var net := SoftNet.new()
	net._build_particle_grid()
	net._paddles = [null]
	for tick in range(900):
		net._physics_process(1.0 / Engine.physics_ticks_per_second)
		if net._sleeping:
			break
	_check(net._sleeping, "undisturbed net reaches conservative sleep threshold")
	return net

func _max_bow(net: SoftNet) -> float:
	var bow := 0.0
	for particle in net._positions:
		bow = maxf(bow, absf(particle.x))
	return bow

func _wait_for_sleep(net: SoftNet) -> void:
	for tick in range(900):
		await physics_frame
		if net._sleeping:
			break
	_check(net._sleeping, "live arena net settles to sleep before interaction")

func _live_contact_tests() -> void:
	var arena := ARENA.instantiate() as Node3D
	root.add_child(arena)
	await process_frame
	var net := arena.get_node("Table/SoftNet") as SoftNet
	await _wait_for_sleep(net)
	var ball := PingPongBall.new()
	root.add_child(ball)
	await process_frame
	var contact := {"count": 0}
	ball.net_touched.connect(func(_position, _speed): contact["count"] += 1)
	ball.launch_from(Vector3(-0.62, 0.86, 0.12), Vector3(7.0, 0.0, 0.0), Vector3.ZERO)
	var awake_before_contact := false
	var bow := 0.0
	for tick in range(120):
		await physics_frame
		if not net._sleeping and contact["count"] == 0:
			awake_before_contact = true
		bow = maxf(bow, _max_bow(net))
	_check(awake_before_contact, "swept ball approach wakes net before first contact")
	_check(contact["count"] > 0, "ball still reports actual sleeping-net contact")
	_check(bow > 0.004, "ball contact deforms previously sleeping net")
	_check(ball.velocity.x < 6.0, "previously sleeping net still absorbs normal ball speed")
	ball.queue_free()
	arena.queue_free()
	await process_frame

	arena = ARENA.instantiate() as Node3D
	root.add_child(arena)
	await process_frame
	net = arena.get_node("Table/SoftNet") as SoftNet
	await _wait_for_sleep(net)
	var paddle := Paddle.new()
	paddle.setup(GameConstants.SIDE_PLAYER, "human")
	root.add_child(paddle)
	await process_frame
	var grip := paddle.global_transform
	grip.origin = Vector3(-0.055, 0.845, 0.18) - grip.basis.y.normalized() * GameConstants.PADDLE_BLADE_OFFSET
	paddle.global_transform = grip
	paddle.linear_velocity = Vector3(2.5, 0.0, 0.0)
	paddle._commanded_linear_velocity = Vector3(2.5, 0.0, 0.0)
	paddle._commanded_angular_velocity = Vector3.ZERO
	net._handle_paddle_contacts()
	_check(not net._sleeping, "paddle overlap immediately wakes the sleeping net")
	_check(_max_bow(net) > 0.002, "paddle applies deformation on the same call as waking")
	paddle.queue_free()
	arena.queue_free()
	await process_frame

func _run() -> void:
	var original_hz := Engine.physics_ticks_per_second
	Engine.physics_ticks_per_second = 180
	var reference_script := load("res://.tools/performance-backup/reference_soft_net.gd") as GDScript
	var reference = reference_script.new()
	reference._build_particle_grid()
	reference._build_displacement_texture()
	reference._paddles = [null]
	var current := SoftNet.new()
	current._build_particle_grid()
	current._build_displacement_texture()
	current._paddles = [null]
	var sleep_tick := -1
	var max_position_error := 0.0
	var max_velocity_error := 0.0
	var image_mismatches := 0
	for tick in range(3600):
		reference._physics_process(1.0 / 180.0)
		current._physics_process(1.0 / 180.0)
		if current._sleeping and sleep_tick < 0:
			sleep_tick = tick + 1
		for index in range(current._positions.size()):
			max_position_error = maxf(max_position_error, current._positions[index].distance_to(reference._positions[index]))
			max_velocity_error = maxf(max_velocity_error, current._velocities[index].distance_to(reference._velocities[index]))
		if tick % 2 == 0:
			reference._update_displacement_texture()
			current._update_displacement_texture()
			if current._last_displacement_data != reference._displacement_image.get_data():
				image_mismatches += 1
	_check(sleep_tick > 0, "net sleeps after sustained measured convergence")
	_check(max_position_error < 1.0e-8, "20-second sleeping-net position error remains below 10nm")
	_check(image_mismatches == 0, "1800 displayed displacement images are byte-identical to original")
	print("NET_SLEEP_ERROR ", JSON.stringify({"sleep_tick": sleep_tick, "physics_steps": 3600, "max_position_error_m": max_position_error, "max_velocity_error_mps": max_velocity_error, "render_frames": 1800, "image_mismatches": image_mismatches}))
	var reference_started := Time.get_ticks_usec()
	for tick in range(500):
		reference._physics_process(1.0 / 180.0)
	var reference_us := float(Time.get_ticks_usec() - reference_started) / 500.0
	var current_started := Time.get_ticks_usec()
	for tick in range(500):
		current._physics_process(1.0 / 180.0)
	var current_us := float(Time.get_ticks_usec() - current_started) / 500.0
	print("NET_SLEEP_BENCH ", JSON.stringify({"reference_us": reference_us, "sleeping_us": current_us, "reduction_percent": 100.0 * (1.0 - current_us / reference_us)}))
	current._apply_patch_impulse(0.83, 0.13, Vector3(0.002, 0.0, 0.0))
	_check(not current._sleeping and current._sample_velocity(0.83, 0.13).x > 0.0, "patch impulse wakes before changing particle momentum")
	current.free()
	reference.free()

	current = _sleeping_fixture()
	current._deform_patch(0.83, 0.13, Vector3.RIGHT, 0.01)
	_check(not current._sleeping and _max_bow(current) > 0.002, "direct deformation immediately wakes and moves particles")
	current.free()
	current = _sleeping_fixture()
	current.position.x += 0.1
	current._physics_process(1.0 / 180.0)
	_check(not current._sleeping, "support transform change wakes net")
	current.free()
	current = _sleeping_fixture()
	current._rest_positions[0] += Vector3(0.0, 0.001, 0.0)
	current._physics_process(1.0 / 180.0)
	_check(not current._sleeping, "rest support geometry change wakes net")
	current.free()
	current = _sleeping_fixture()
	Engine.physics_ticks_per_second = 360
	current._physics_process(1.0 / 360.0)
	_check(not current._sleeping, "physics timestep change wakes net")
	current.free()
	Engine.physics_ticks_per_second = 180
	current = _sleeping_fixture()
	current.sleep_enabled = false
	current._physics_process(1.0 / 180.0)
	_check(not current._sleeping, "sleep opt-out immediately resumes full solver")
	current.free()
	await _live_contact_tests()
	Engine.physics_ticks_per_second = original_hz
	print("NET SLEEP PROBE RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
