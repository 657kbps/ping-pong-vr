extends SceneTree

var _checks := 0
var _failures := 0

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
	var label := "rust" if native else "gdscript"
	for side in [-1.0, 1.0]:
		var net := _fixture(native)
		var incoming := Vector3(-side * 10.0, 0.0, 0.0)
		# The old 16-point nearest sample was on the outgoing side here, so
		# fallback rejected an approaching sphere as a separating contact.
		var crossing := net.resolve_native_ball(Vector3(side * 0.04, 0.84, 0.13),
				Vector3(-side * 0.014, 0.84, 0.13), incoming, Vector3.ZERO)
		_check(crossing.touched and crossing.position.x * side > 0.02,
				label + ": asymmetric sweep resolves on incident side")
		_check(crossing.velocity.x * side >= 0.0 and absf(crossing.velocity.x) < 0.1,
				label + ": asymmetric sweep applies existing dead-net impulse")
		net._build_particle_grid()
		if not native:
			net._native_net = null
		var top := SoftNet.NET_BOTTOM + SoftNet.NET_HEIGHT
		var end := Vector3(-side * 0.014, top + 0.023, 0.13)
		var graze := net.resolve_native_ball(Vector3(side * 0.04, top + 0.023, 0.13), end, incoming, Vector3.ZERO)
		_check(graze.touched and graze.position == end and graze.velocity == incoming,
				label + ": deliberate 6mm scoring margin leaves 23mm-high graze flight unchanged")
		net._build_particle_grid()
		if not native:
			net._native_net = null
		var miss := net.resolve_native_ball(Vector3(side * 0.04, top + 0.028, 0.13),
				Vector3(-side * 0.014, top + 0.028, 0.13), incoming, Vector3.ZERO)
		_check(not miss.touched, label + ": outside scoring margin is a true clear miss")
		net.free()
	var tape_net := _fixture(native)
	var tape_height := SoftNet.NET_BOTTOM + SoftNet.NET_HEIGHT
	var tape := tape_net.resolve_native_ball(Vector3(0, tape_height + 0.03, 0.13), Vector3(0, tape_height - 0.03, 0.13),
			Vector3(2, -42, 0), Vector3.ZERO)
	_check(tape.touched and tape.position.y > tape_height + GameConstants.BALL_RADIUS and tape.velocity.y > -3.0,
			label + ": fast downward tape crossing keeps first incident upward normal")
	tape_net.free()

	# Controlled, fixed-height normal impacts isolate repeated contact response
	# from gravity/table interactions. Match the native ball's <=1ms substeps.
	var matrix: Array[Dictionary] = []
	for speed in [0.5, 2.0, 7.0, 15.0, 28.0, 42.0]:
		for side in [-1.0, 1.0]:
			var net := _fixture(native)
			var position := Vector3(side * 0.15, 0.84, 0.13)
			var velocity := Vector3(-side * speed, 0, 0)
			var passed := false
			var solid := 0
			var grazes := 0
			var max_dent := 0.0
			for _tick in range(90):
				net._physics_process(1.0 / 180.0)
				var remaining := 1.0 / 180.0
				while remaining > 0.000000001:
					var dt := minf(remaining, 0.001)
					var current := position + velocity * dt
					var result := net.resolve_native_ball(position, current, velocity, Vector3.ZERO)
					if result.touched:
						if result.velocity.distance_to(velocity) > 0.000001:
							solid += 1
						else:
							grazes += 1
					position = result.position
					velocity = result.velocity
					passed = passed or position.x * side < -0.05
					remaining -= dt
				max_dent = maxf(max_dent, float(net.diagnostic_snapshot().max_particle_depth_m))
			_check(solid > 0 and not passed, "%s: %.1fm/s side%+.0f has a physical response without full cloth pass-through" % [label, speed, side])
			_check(position.is_finite() and velocity.is_finite() and max_dent <= SoftNet.MAX_DISPLACEMENT + 0.000001,
					label + ": repeated response stays finite and within existing cloth depth limit")
			matrix.append({"speed": speed, "side": side, "physical_contacts": solid,
				"scoring_only_contacts": grazes, "passed": passed, "peak_depth_m": max_dent})
			net.free()
	print("NET_CONTACT_MATRIX ", label, " ", JSON.stringify(matrix))

func _run() -> void:
	_exercise(false)
	if NativePhysics.enabled():
		_check(NativePhysics.available(), "native mode requires extension")
		if NativePhysics.available():
			_exercise(true)
	print("NET CONTACT TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures else 0)
