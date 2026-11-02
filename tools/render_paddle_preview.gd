extends Node3D

# Desktop, real runtime materials (no editor/import pass or XR runtime needed):
# godot --xr-mode off --path . --resolution 1600x1100 --scene res://tools/render_paddle_preview.tscn
# Append: -- --before   to preserve a baseline before changing model resources.
const OUTPUT := "res://tests/results/paddle-wood-preview.png"
const BEFORE_OUTPUT := "res://tests/results/paddle-before-preview.png"

var _paddles: Array[Paddle] = []
var _camera: Camera3D
var _captions: CanvasLayer


func _ready() -> void:
	get_window().content_scale_size = Vector2i(1600, 1100)
	_build_lighting()
	_add_paddle("FrontPaddle", Vector3(-0.116, 0.0, 0.0), deg_to_rad(-26.0))
	_add_paddle("BackPaddle", Vector3(0.116, 0.0, 0.0), deg_to_rad(154.0))
	if not _validate_runtime_materials():
		get_tree().quit(1)
		return
	_camera = Camera3D.new()
	_camera.name = "PaddlePreviewCamera"
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.size = 0.345
	_camera.near = 0.01
	_camera.far = 10.0
	add_child(_camera)
	_camera.position = Vector3(0.0, 0.158, 0.85)
	_camera.look_at(Vector3(0.0, 0.132, 0.0))
	_camera.current = true
	_build_captions()
	var directory_error := DirAccess.make_dir_recursive_absolute("res://tests/results")
	if directory_error != OK:
		push_error("Could not create paddle preview directory: %s" % directory_error)
		get_tree().quit(1)
		return
	var output := BEFORE_OUTPUT if OS.get_cmdline_user_args().has("--before") else OUTPUT
	var error := await _save_frame(output)
	if error != OK:
		get_tree().quit(1)
		return
	# The supplementary close-up uses the same real paddles and unchanged light.
	_captions.hide()
	_camera.size = 0.135
	_camera.position = Vector3(0.0, 0.058, 0.85)
	_camera.look_at(Vector3(0.0, 0.047, 0.0))
	# A tighter horizontal layout keeps both grips large in a single image.
	_pose_paddle(_paddles[0], Vector3(-0.045, 0.0, 0.0), deg_to_rad(-26.0))
	_pose_paddle(_paddles[1], Vector3(0.045, 0.0, 0.0), deg_to_rad(154.0))
	error = await _save_frame(output.trim_suffix(".png") + "-handles.png")
	get_tree().quit(0 if error == OK else 1)


func _add_paddle(node_name: String, origin: Vector3, yaw: float) -> void:
	var paddle := Paddle.new()
	paddle.name = node_name
	add_child(paddle)
	# _ready() intentionally sets freeze=false, so freeze only after add_child.
	paddle.freeze = true
	paddle.set_process(false)
	paddle.set_physics_process(false)
	_pose_paddle(paddle, origin, yaw)
	_paddles.append(paddle)


func _pose_paddle(paddle: Paddle, origin: Vector3, yaw: float) -> void:
	paddle.set_target_transform(Transform3D(Basis(Vector3.UP, yaw), origin), true)
	paddle.reset_motion()


func _validate_runtime_materials() -> bool:
	var first := _paddles[0]._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	var second := _paddles[1]._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	if first == null or second == null:
		push_error("Preview needs the real imported PaddleMesh on both paddles")
		return false
	if first.mesh == second.mesh or first.mesh.get_surface_count() != second.mesh.get_surface_count():
		push_error("Runtime paddles must have separate, matching meshes")
		return false
	for index in range(first.mesh.get_surface_count()):
		var material := first.mesh.surface_get_material(index) as StandardMaterial3D
		var other := second.mesh.surface_get_material(index) as StandardMaterial3D
		if material == null or other == null or material == other:
			push_error("Surface %d must retain independent StandardMaterial3D instances" % index)
			return false
		print("PADDLE MATERIAL %d %s albedo_texture=%s normal_texture=%s" % [
				index, material.resource_name, material.albedo_texture != null,
				material.normal_texture != null])
	print("PADDLE PREVIEW: independent runtime meshes/materials verified; AABB=", first.get_aabb())
	return true


func _build_lighting() -> void:
	var world := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.055, 0.065, 0.082)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.91, 0.94, 1.0)
	environment.ambient_light_energy = 0.55
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	world.environment = environment
	add_child(world)
	_add_soft_light("Key", Vector3(-0.35, 0.50, 0.70), 0.85, Color(1.0, 0.96, 0.90))
	_add_soft_light("Fill", Vector3(0.40, 0.22, 0.45), 0.40, Color(0.91, 0.95, 1.0))
	_add_soft_light("Edge", Vector3(0.25, 0.32, -0.35), 0.50, Color(1.0, 0.97, 0.91))


func _add_soft_light(node_name: String, origin: Vector3, energy: float, color: Color) -> void:
	var light := OmniLight3D.new()
	light.name = node_name
	light.position = origin
	light.light_energy = energy
	light.light_color = color
	light.omni_range = 2.0
	light.omni_attenuation = 1.0
	light.light_size = 0.25
	add_child(light)


func _build_captions() -> void:
	_captions = CanvasLayer.new()
	add_child(_captions)
	_add_caption("RUNTIME PADDLE / MATERIAL INSPECTION", Vector2(0.0, 38.0), Vector2(1600.0, 45.0), 24, Color(0.72, 0.77, 0.85))
	_add_caption("FRONT / RED RUBBER", Vector2(0.0, 1050.0), Vector2(800.0, 40.0), 22, Color(0.79, 0.82, 0.87))
	_add_caption("BACK / BLACK RUBBER", Vector2(800.0, 1050.0), Vector2(800.0, 40.0), 22, Color(0.79, 0.82, 0.87))


func _add_caption(text: String, origin: Vector2, dimensions: Vector2, font_size: int, color: Color) -> void:
	var label := Label.new()
	label.text = text
	label.position = origin
	label.size = dimensions
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	_captions.add_child(label)


func _save_frame(output: String) -> Error:
	for _frame in range(24):
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var error := image.save_png(output)
	print("PADDLE PREVIEW %s -> %s (%dx%d)" % [output, error, image.get_width(), image.get_height()])
	return error
