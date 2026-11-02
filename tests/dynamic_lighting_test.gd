extends SceneTree

# Regression: live ball/paddles are siblings of Arena, outside its layer pass.
var checks := 0
var failures := 0

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, message: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		printerr("FAIL: ", message)

func _run() -> void:
	var world := Node3D.new()
	root.add_child(world)
	var arena: Node3D = load("res://scenes/arena.tscn").instantiate()
	world.add_child(arena)
	var new_report := preload("res://scripts/cycles_static_batching.gd").apply(arena)
	_check(new_report.table.batches > 0, "Cycles table batches installed")
	var batch_name := "MergedCyclesTableHardware"
	var ball := PingPongBall.new()
	world.add_child(ball)
	var live_meshes: Array[MeshInstance3D] = [ball.get_node("BallVisual/Ball")]
	for side in [GameConstants.SIDE_PLAYER, GameConstants.SIDE_AI]:
		var paddle := Paddle.new()
		paddle.setup(side)
		world.add_child(paddle)
		live_meshes.append(paddle.find_child("PaddleMesh", true, false))
	for mesh in live_meshes:
		_check(mesh.layers == 2, "constructed live mesh selects layer 2")
	for pass_index in range(2):
		_check(preload("res://scripts/static_lighting_optimizer.gd").apply(arena), "optimizer applies")
		for mesh in live_meshes:
			_check(not arena.is_ancestor_of(mesh), "regression exercises sibling player/ball hierarchy")
			for light: Light3D in arena.find_children("*", "Light3D", true, false):
				_check((mesh.layers & light.light_cull_mask) != 0, "live mesh receives " + light.name)
		var batches := arena.find_child(batch_name, true, false)
		_check(batches != null, "active table batch node exists")
		if batches == null:
			continue
		for mesh: MeshInstance3D in batches.find_children("*", "MeshInstance3D", true, false):
			_check(mesh.layers == 1, "table keeps baked layer")
			for light: Light3D in arena.find_children("*", "Light3D", true, false):
				_check((mesh.layers & light.light_cull_mask) == 0, "table stays outside real-time light loop")
	print("DYNAMIC LIGHTING TEST: %d checks, %d failures" % [checks, failures])
	world.queue_free()
	await process_frame
	quit(1 if failures else 0)
