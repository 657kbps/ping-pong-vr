extends SceneTree

# Godot --xr-mode off --path . --resolution 1440x1000 --script res://tools/render_hall_preview.gd
# Uses the actual arena/materials without needing an OpenXR headset.

func _initialize() -> void:
	call_deferred("_render")


func _render() -> void:
	var arena := load("res://scenes/arena.tscn").instantiate() as Node3D
	root.add_child(arena)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.current = true
	camera.near = 0.03
	camera.far = 60.0
	camera.fov = 70.0
	camera.position = Vector3(0.0, 2.05, 4.4)
	camera.look_at(Vector3(-0.6, 1.1, -1.0))
	await _capture("res://tests/results/hall-updated-overview.png")
	camera.fov = 64.0
	camera.position = Vector3(-4.25, 1.55, 2.75)
	camera.look_at(Vector3(-4.3, 1.13, 5.06))
	await _capture("res://tests/results/hall-double-door-view.png")
	quit(0)


func _capture(path: String) -> void:
	for _frame in range(20):
		await process_frame
	await RenderingServer.frame_post_draw
	var error := root.get_texture().get_image().save_png(path)
	print("HALL_PREVIEW %s -> %s" % [path, error])
	assert(error == OK)
