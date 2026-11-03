extends SceneTree

# Contact order is gameplay behavior: a serve touching net then table in one
# coarse tick must reach the scoring controller in that same order.
class NetFixture extends SoftNet:
	func _ready() -> void:
		add_to_group("soft_net")
		_build_particle_grid()
		_paddles = [null]

var _checks := 0
var _failures := 0

func _initialize() -> void:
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
	var net := NetFixture.new()
	root.add_child(net)
	var ball := PingPongBall.new()
	root.add_child(ball)
	ball.set_physics_process(false)
	ball._soft_nets = [net]
	var events: Array[String] = []
	ball.net_touched.connect(func(_point, _speed): events.append("net"))
	ball.table_bounced.connect(func(_point, _speed, _side): events.append("table"))
	ball.launch_from(Vector3(-0.024, 0.795, 0.0), Vector3(8.0, -12.0, 0.0), Vector3.ZERO)
	ball._step_native_ball(1.0 / 180.0)
	print("CONTACT FIXTURE events=", events, " position=", ball.global_position, " velocity=", ball.velocity)
	_check("net and table both contacted within one coarse tick", events.has("net") and events.has("table"))
	_check("net gameplay event precedes table event", events.has("net") and events.find("net") < events.find("table"))
	_check("one legal table bounce recorded", ball.bounces_since_hit == 1)
	_check("contact-split telemetry starts a new trajectory", ball._telemetry_segment >= 2)
	_check("final native state remains finite", ball.global_position.is_finite() and ball.velocity.is_finite() and ball.spin.is_finite())
	print("NATIVE BALL TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	ball.free()
	net.free()
	OS.set_environment("PINGPONG_BALL_BACKEND", previous)
	quit(1 if _failures else 0)
