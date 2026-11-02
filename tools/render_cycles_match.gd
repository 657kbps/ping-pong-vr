extends SceneTree

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://tests/results/cycles-match"))
	root.size = Vector2i(1200, 800)
	root.content_scale_size = Vector2i(1200, 800)
	root.use_xr = false
	var arena = load("res://scenes/arena.tscn").instantiate()
	root.add_child(arena)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.current = true
	camera.keep_aspect = Camera3D.KEEP_WIDTH
	camera.near = 0.03
	var views = JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/cycles/views.json"))
	var prefix := "before"
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--prefix="):
			prefix = arg.trim_prefix("--prefix=")
	for view in views:
		var m = view.matrix
		camera.transform = Transform3D(Basis(Vector3(m[0][0],m[2][0],-m[1][0]),Vector3(m[0][1],m[2][1],-m[1][1]),Vector3(m[0][2],m[2][2],-m[1][2])),Vector3(m[0][3],m[2][3],-m[1][3]))
		camera.fov = rad_to_deg(view.angle)
		for frame in range(12):
			await process_frame
		await RenderingServer.frame_post_draw
		var path = "res://tests/results/cycles-match/%s_%s.png" % [prefix,view.name]
		var error = root.get_texture().get_image().save_png(path)
		print("CAPTURE ", path, " ", error)
	quit()
