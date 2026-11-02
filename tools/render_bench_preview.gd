extends SceneTree

func _initialize() -> void:
	call_deferred("_render")

func _render() -> void:
	var arena := load("res://scenes/arena.tscn").instantiate() as Node3D
	root.add_child(arena)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.near = 0.03
	camera.far = 30.0
	camera.fov = 54.0
	camera.position = Vector3(3.12, 0.68, -3.25)
	camera.look_at(Vector3(4.45, 0.27, -4.54))
	camera.current = true
	for _i in range(24):
		await process_frame
	await RenderingServer.frame_post_draw
	var stage := "after"
	if not OS.get_cmdline_user_args().is_empty():
		stage = OS.get_cmdline_user_args()[0].validate_filename()
	var path := "res://tests/results/hall-bench-%s.png" % stage
	var error := root.get_texture().get_image().save_png(path)
	print("BENCH_PREVIEW ", path, " -> ", error)
	arena.queue_free()
	camera.queue_free()
	await process_frame
	quit(0 if error == OK else 1)
