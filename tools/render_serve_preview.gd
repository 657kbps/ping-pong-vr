extends Node

# Run from the project root (no editor/import pass or XR runtime required):
# godot --xr-mode off --path . --resolution 1600x1000 --scene res://tools/render_serve_preview.tscn
const ARENA := preload("res://scenes/arena.tscn")
const PLAYER_SCRIPT := preload("res://scripts/human_player.gd")
const BALL_SCRIPT := preload("res://scripts/ball.gd")
const INDICATOR_SCRIPT := preload("res://scripts/serve_indicator.gd")
const OUTPUT := "res://tests/results/serve-ready-preview.png"


func _ready() -> void:
	add_child(ARENA.instantiate())
	var ball := BALL_SCRIPT.new()
	ball.name = "PreviewBall"
	add_child(ball)
	var player := PLAYER_SCRIPT.new()
	player.name = "PreviewHumanPlayer"
	player.configure(ball)
	add_child(player)
	# Freeze the real rig's input/physics update, then pose its controllers.
	# This deliberately avoids calling the evolving serve interaction code.
	player.set_process(false)
	player.set_physics_process(false)
	player.left_controller.global_transform = Transform3D(
		Basis(Vector3.UP, -PI * 0.5), Vector3(-1.79, 1.13, -0.18))
	player.right_controller.global_transform = Transform3D(
		Basis(Vector3.UP, -PI * 0.5), Vector3(-1.70, 1.06, 0.25))
	player.right_aim.global_transform = player.right_controller.global_transform
	player.left_aim.global_transform = player.left_controller.global_transform
	player._apply_paddle_offset()
	var ball_position := player.get_serve_ball_spot()
	ball.hold_at(ball_position)
	ball.set_simulation_enabled(false)

	var camera := Camera3D.new()
	camera.name = "ServePreviewCamera"
	camera.near = 0.01
	camera.far = 60.0
	camera.fov = 58.0
	add_child(camera)
	camera.global_position = Vector3(-2.28, 1.57, -0.12)
	camera.look_at(ball_position + Vector3(0.18, 0.02, 0.025))
	camera.current = true

	var indicator := INDICATOR_SCRIPT.new()
	indicator.name = "ServeIndicator"
	add_child(indicator)
	indicator.set_active(true, ball_position)
	indicator.set_process(false)
	# Sample the 2.5 s two-ring cycle near its gentle peak (phase 0.12 / 0.62).
	indicator.advance_animation(0.30)
	# Warm the arena's materials and let the baked lighting settle without
	# changing the explicitly sampled ring phase.
	for _frame in range(24):
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var directory_error := DirAccess.make_dir_recursive_absolute("res://tests/results")
	if directory_error != OK:
		push_error("Could not create serve preview output directory: %s" % directory_error)
		get_tree().quit(1)
		return
	var image := get_viewport().get_texture().get_image()
	var error := image.save_png(OUTPUT)
	print("SERVE PREVIEW %s -> %s" % [OUTPUT, error])
	get_tree().quit(0 if error == OK else 1)
