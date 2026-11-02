extends SceneTree

# Godot --xr-mode off --path . --resolution 1280x960 --script res://tools/render_net_reflection_preview.gd
# Two views of the same offline cubemap: only the camera changes.

func _initialize() -> void:
	call_deferred("_render")


func _render() -> void:
	var arena := load("res://scenes/arena.tscn").instantiate() as Node3D
	root.add_child(arena)
	var camera := Camera3D.new()
	camera.near = 0.02
	camera.far = 60.0
	camera.fov = 38.0
	root.add_child(camera)
	camera.make_current()
	var views := [Vector3(0.38, 1.02, -1.38), Vector3(-0.38, 1.02, -1.38)]
	for index in range(views.size()):
		camera.global_position = views[index]
		camera.look_at(Vector3(0.0, 0.81, -0.85), Vector3.UP)
		for frame in range(12):
			await process_frame
		await RenderingServer.frame_post_draw
		var path := "res://tests/results/net-silver-reflection-%d.png" % (index + 1)
		var error := root.get_texture().get_image().save_png(path)
		print("CAPTURE %s -> %s" % [path, error])
		if error != OK:
			quit(1)
			return
	quit(0)
