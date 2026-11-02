extends Node

# Focused checks for the replaceable table model and the deformation net.
# Run with:
#   Godot --headless --xr-mode off --path . --scene res://tests/soft_net_test.tscn -- --no-debug-log

const ARENA := preload("res://scenes/arena.tscn")

var _checks := 0
var _failures := 0


func _ready() -> void:
	await get_tree().process_frame
	await _test_table_and_ball_visual()
	await _test_ball_net_collision()
	await _test_paddle_net_collision()
	print("SOFT NET TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _check(condition: bool, message: String, detail: String = "") -> void:
	_checks += 1
	var text := message + (("  [" + detail + "]") if detail != "" else "")
	if condition:
		print("PASS: ", text)
	else:
		_failures += 1
		printerr("FAIL: ", text)


func _spawn_arena() -> Node3D:
	var arena := ARENA.instantiate() as Node3D
	add_child(arena)
	await get_tree().process_frame
	await get_tree().physics_frame
	return arena


func _max_net_bow(net: SoftNet) -> float:
	var maximum := 0.0
	for index in range(net._positions.size()):
		maximum = maxf(maximum, absf(net._positions[index].x))
	return maximum


func _test_table_and_ball_visual() -> void:
	var arena := await _spawn_arena()
	var table_model := arena.get_node_or_null("Table/TableModel")
	_check(table_model != null, "arena instantiates the detailed table GLB")
	var tabletop := table_model.find_child("Tabletop_Play_Surface", true, false) as MeshInstance3D
	_check(tabletop != null, "table GLB keeps its playing-surface mesh")
	if tabletop != null:
		var size := tabletop.mesh.get_aabb().size
		_check(absf(size.x - GameConstants.TABLE_LENGTH) < 0.001
				and absf(size.z - GameConstants.TABLE_WIDTH) < 0.001,
				"table GLB matches regulation 2.74 x 1.525 m",
				"size=%s" % str(size))

	var soft_net := arena.get_node_or_null("Table/SoftNet") as SoftNet
	_check(soft_net != null, "arena contains a SoftNet cloth node")
	if soft_net != null:
		_check(soft_net._net_meshes.size() >= 5, "SoftNet binds the GLB cord and tape meshes",
				"meshes=%d" % soft_net._net_meshes.size())

	var ball := PingPongBall.new()
	add_child(ball)
	await get_tree().process_frame
	var visual := ball.get_node_or_null("BallVisual")
	var mesh_children := 0
	if visual != null:
		for child in visual.get_children():
			if child is MeshInstance3D:
				mesh_children += 1
	_check(mesh_children == 1, "ping-pong ball has a clean shell without printed dots",
			"mesh_children=%d" % mesh_children)

	ball.queue_free()
	arena.queue_free()
	await get_tree().process_frame


func _test_ball_net_collision() -> void:
	var arena := await _spawn_arena()
	var soft_net := arena.get_node("Table/SoftNet") as SoftNet
	var ball := PingPongBall.new()
	add_child(ball)
	await get_tree().process_frame

	var net_events := {"count": 0, "speed": 0.0}
	ball.net_touched.connect(func(_position, speed):
		net_events["count"] = int(net_events["count"]) + 1
		net_events["speed"] = maxf(float(net_events["speed"]), speed)
	)
	ball.launch_from(Vector3(-0.62, 0.86, 0.12), Vector3(7.0, 0.0, 0.0), Vector3.ZERO)
	var peak_bow := 0.0
	var contact_frame := -1
	for frame in range(120):
		await get_tree().physics_frame
		peak_bow = maxf(peak_bow, _max_net_bow(soft_net))
		if int(net_events["count"]) > 0 and contact_frame < 0:
			contact_frame = frame
	_check(int(net_events["count"]) > 0, "ball reports a soft-net contact",
			"events=%d" % int(net_events["count"]))
	_check(peak_bow > 0.004, "ball impact bows the net mesh",
			"peak_bow=%.4f m" % peak_bow)
	_check(ball.velocity.x < 6.0, "net absorbs the ball's normal speed",
			"vx=%.2f" % ball.velocity.x)

	# Remove the ball from the interaction before judging the net's own
	# restoring behaviour; otherwise a slowly departing ball keeps loading it.
	ball.hide_ball()
	var settle_bow := peak_bow
	for _frame in range(180):
		await get_tree().physics_frame
		settle_bow = _max_net_bow(soft_net)
	_check(settle_bow < peak_bow * 0.6, "net springs back toward its rest shape",
			"rest=%.4f peak=%.4f" % [settle_bow, peak_bow])

	ball.queue_free()
	arena.queue_free()
	await get_tree().process_frame


func _test_paddle_net_collision() -> void:
	var arena := await _spawn_arena()
	var soft_net := arena.get_node("Table/SoftNet") as SoftNet
	var paddle := Paddle.new()
	paddle.setup(GameConstants.SIDE_PLAYER, "human")
	add_child(paddle)
	await get_tree().process_frame
	await get_tree().physics_frame
	var blade_center := Vector3(-0.055, 0.845, 0.18)
	var grip := paddle.global_transform
	grip.origin = blade_center - grip.basis.y.normalized() * GameConstants.PADDLE_BLADE_OFFSET
	paddle.global_transform = grip
	paddle.linear_velocity = Vector3(2.5, 0.0, 0.0)
	paddle._commanded_linear_velocity = Vector3(2.5, 0.0, 0.0)
	paddle._commanded_angular_velocity = Vector3.ZERO
	for _frame in range(4):
		soft_net._handle_paddle_contacts()
		await get_tree().physics_frame
	var bow := _max_net_bow(soft_net)
	_check(bow > 0.002, "paddle sweep deforms the net",
			"bow=%.4f m" % bow)
	paddle.queue_free()
	arena.queue_free()
	await get_tree().process_frame
