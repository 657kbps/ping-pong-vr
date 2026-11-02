extends Node

# Desktop visual check of the same world-space UI used in VR.
func _ready() -> void:
	add_child(load("res://scenes/arena.tscn").instantiate())
	var hud := GameHUD.new()
	add_child(hud)
	var menu = load("res://scripts/game_menu.gd").new()
	add_child(menu)
	var camera := Camera3D.new()
	add_child(camera)
	camera.current = true
	camera.fov = 68.0
	camera.global_position = Vector3(-2.30, 1.65, 0.0)
	camera.look_at(Vector3(0.0, 1.30, 0.0))
	hud.set_score_visible(false)
	menu.show_menu(false)
	await _capture("menu-entry-preview.png")
	menu.hide_menu()
	hud.set_score_visible(true)
	hud.set_score(8, 6, 0, "")
	hud.set_match_score(1, 2, 3)
	await _capture("scoreboard-preview.png")
	hud.show_reason("得分！", 0.0, MatchController.POINT_WIN_COLOR)
	await _capture("point-reason-preview.png")
	hud.show_reason("失分 · 未过网", 0.0, MatchController.POINT_LOSS_COLOR)
	await _capture("point-loss-preview.png")
	hud.show_reason("发球失败", 0.0, MatchController.SERVE_NOTICE_COLOR)
	await _capture("serve-failure-preview.png")
	menu.show_menu(true)
	hud.show_reason("暂停", 0.0)
	await _capture("pause-menu-preview.png")
	get_tree().quit()

func _capture(filename: String) -> void:
	for _i in range(12):
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var path := "res://tests/results/" + filename
	print("UI PREVIEW ", path, " result=", image.save_png(path))
