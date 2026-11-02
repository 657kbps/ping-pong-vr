extends Node

# Renders editor-facing preview images of the baked arena and the deformable
# net.  Run with:
#   Godot --xr-mode off --path . --resolution 1600x1000 --scene res://tools/render_preview.tscn

const ARENA := preload("res://scenes/arena.tscn")

var _arena: Node3D
var _camera: Camera3D
var _ball: PingPongBall
var _net: SoftNet


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://tests/results"))
	_arena = ARENA.instantiate() as Node3D
	add_child(_arena)
	await get_tree().process_frame
	await get_tree().physics_frame
	_net = _arena.get_node("Table/SoftNet") as SoftNet

	_camera = Camera3D.new()
	_camera.name = "PreviewCamera"
	_camera.near = 0.03
	_camera.far = 60.0
	add_child(_camera)
	_camera.current = true

	# Match the supplied reference's tighter framing without changing the
	# editor camera or the player's XR view.
	_camera.fov = 36.0
	_camera.global_position = Vector3(0.0, 2.05, 4.4)
	_camera.look_at(Vector3(0.0, 1.10, -0.6), Vector3.UP)
	await _settle(20)
	await _capture("res://tests/results/lighting-reference-view.png")

	# Hero shot using the authored reference view of the hall: window behind
	# the table, bench to the right, table centred.
	_camera.fov = 60.0
	_camera.global_position = Vector3(0.0, 2.05, 4.4)
	_camera.look_at(Vector3(0.0, 0.78, -0.6), Vector3.UP)
	await _settle(20)
	await _capture("res://tests/results/table-preview.png")

	# Eye-level view from the player's end of the table.
	_camera.global_position = Vector3(-2.7, 1.62, 0.0)
	_camera.look_at(Vector3(0.0, 0.80, 0.0), Vector3.UP)
	_camera.fov = 68.0
	await _settle(8)
	await _capture("res://tests/results/hall-player-view.png")

	# Close-up from the net's three-quarter angle.
	_camera.global_position = Vector3(1.35, 1.02, -2.05)
	_camera.look_at(Vector3(0.0, 0.832, 0.05), Vector3.UP)
	_camera.fov = 40.0
	await _settle(10)
	await _capture("res://tests/results/net-preview-rest.png")

	# Fire a ball into the net, freeze at the first large deflection and render
	# the same framing so rest/impact can be compared directly.
	_ball = PingPongBall.new()
	add_child(_ball)
	await get_tree().process_frame
	_ball.launch_from(Vector3(-0.62, 0.86, 0.12), Vector3(7.0, 0.0, 0.0), Vector3.ZERO)
	var peak := 0.0
	var frames := 0
	while frames < 80:
		await get_tree().physics_frame
		frames += 1
		var bow := 0.0
		for position in _net._positions:
			bow = maxf(bow, absf(position.x))
		peak = maxf(peak, bow)
		if bow > 0.015:
			Engine.time_scale = 0.0
			break
	_net._update_displacement_texture()
	await get_tree().process_frame
	await _capture("res://tests/results/net-preview-impact.png")
	_ball.visible = false
	await get_tree().process_frame
	await _capture("res://tests/results/net-preview-impact-clean.png")
	print("NET PREVIEW peak bow=%.4f m at frame %d" % [peak, frames])
	get_tree().quit(0)


func _settle(frames: int) -> void:
	for _frame in range(frames):
		await get_tree().physics_frame
	await get_tree().process_frame
	await RenderingServer.frame_post_draw


func _capture(path: String) -> void:
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var error := image.save_png(path)
	print("CAPTURE %s -> %s" % [path, error])
