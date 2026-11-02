extends SceneTree

# Offline camera capture of the baked hall, never a ReflectionProbe render.
# Run graphically: Godot --xr-mode off --path . --script res://tools/bake_net_reflection.gd
# A GPU samplerCube round-trip verifies face orientation before saving.
const ARENA_PATH := "res://scenes/arena.tscn"
const OUTPUT := "res://assets/reflections/hall_static.res"
const SIZE := 512
const ORIGIN := Vector3(0.0, 0.85, 0.0)
const LABELS := ["px", "nx", "py", "ny", "pz", "nz"]
const DIRECTIONS := [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]
const UPS := [Vector3.DOWN, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD, Vector3.DOWN, Vector3.DOWN]
const SAMPLE_PIXELS := [Vector2i(256, 256), Vector2i(128, 128), Vector2i(384, 128), Vector2i(128, 384), Vector2i(384, 384)]

var _viewport: SubViewport
var _arena: Node3D
var _camera: Camera3D
var _images: Array[Image] = []
var _sample_directions := PackedVector3Array()
var _expected: Array[Color] = []


func _initialize() -> void:
	call_deferred("_bake")


func _bake() -> void:
	if DisplayServer.get_name() == "headless":
		_fail("Graphical rendering is required; do not pass --headless.")
		return
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(SIZE, SIZE)
	_viewport.own_world_3d = true
	_viewport.use_hdr_2d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport.msaa_3d = Viewport.MSAA_4X
	root.add_child(_viewport)
	var packed := load(ARENA_PATH) as PackedScene
	if packed == null:
		_fail("Cannot load arena.")
		return
	_arena = packed.instantiate() as Node3D
	var disabled_probes := 0
	for node in _arena.find_children("*", "ReflectionProbe", true, false):
		node.get_parent().remove_child(node)
		node.free()
		disabled_probes += 1
	_viewport.add_child(_arena)
	var world_environment := _arena.get_node("Environment/RoomEnvironment") as WorldEnvironment
	var capture_environment := world_environment.environment.duplicate(true) as Environment
	capture_environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	capture_environment.tonemap_exposure = 1.0
	capture_environment.adjustment_enabled = false
	world_environment.environment = capture_environment
	_camera = Camera3D.new()
	_camera.fov = 90.0
	_camera.near = 0.03
	_camera.far = 60.0
	_camera.cull_mask = 1
	_camera.environment = capture_environment
	_viewport.add_child(_camera)
	_camera.position = ORIGIN
	_camera.current = true
	# Cycles puts the static tabletop on layer 1 too. Exclude the complete
	# table visual explicitly, as the old layer-2 table capture used to do.
	var table_visual := _arena.get_node_or_null("Table/TableModel") as Node3D
	if table_visual != null:
		table_visual.visible = false
	var cycles_materials := 0
	for mesh: MeshInstance3D in _arena.find_children("*", "MeshInstance3D", true, false):
		if mesh.is_visible_in_tree() and preload("res://scripts/cycles_room_material.gd").is_baked_material(mesh.material_override):
			cycles_materials += 1
	if cycles_materials > 0:
		print("BAKE room camera, Cycles atlas meshes=%d, table excluded, disabled probes=%d, renderer=%s" % [cycles_materials, disabled_probes, RenderingServer.get_current_rendering_method()])
	else:
		_fail("Arena has no Cycles atlas materials.")
		return
	await _settle(12)
	for face in range(6):
		_camera.look_at(ORIGIN + DIRECTIONS[face], UPS[face])
		await _settle(5)
		var image := _viewport.get_texture().get_image()
		if image == null or image.is_empty():
			_fail("Capture returned an empty image.")
			return
		print("FACE %s source_format=%d center=%s" % [LABELS[face], image.get_format(), image.get_pixel(SIZE / 2, SIZE / 2)])
		if image.get_format() not in [Image.FORMAT_RGBAH, Image.FORMAT_RGBAF, Image.FORMAT_RGBH, Image.FORMAT_RGBF]:
			image.convert(Image.FORMAT_RGBA8)
			image.srgb_to_linear()
			push_warning("Renderer returned LDR; dynamic range above 1.0 is unavailable.")
		image.convert(Image.FORMAT_RGBAH)
		for pixel in SAMPLE_PIXELS:
			var screen := (Vector2(pixel) + Vector2(0.5, 0.5)) / float(SIZE) * 2.0 - Vector2.ONE
			_sample_directions.append((_camera.global_basis * Vector3(screen.x, -screen.y, -1.0)).normalized())
			_expected.append(image.get_pixelv(pixel))
		_images.append(image)
	var cubemap := Cubemap.new()
	if cubemap.create_from_images(_images) != OK:
		_fail("Cubemap creation failed.")
		return
	var error := await _orientation_error(cubemap)
	if error > 0.025:
		print("ORIENTATION raw max_error=%.6f; testing vertical correction" % error)
		for image in _images:
			image.flip_y()
		cubemap = Cubemap.new()
		cubemap.create_from_images(_images)
		error = await _orientation_error(cubemap)
	if error > 0.025:
		_fail("Cubemap orientation verification failed, max RGB error=%.6f" % error)
		return
	print("ORIENTATION PASS: 30 world-direction GPU samples, max RGB error=%.6f" % error)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://assets/reflections"))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://tests/results"))
	var peak := 0.0
	for face in range(6):
		var image := _images[face]
		for y in range(0, SIZE, 4):
			for x in range(0, SIZE, 4):
				var color := image.get_pixel(x, y)
				peak = maxf(peak, maxf(color.r, maxf(color.g, color.b)))
		var preview := image.duplicate() as Image
		preview.convert(Image.FORMAT_RGBA8)
		preview.linear_to_srgb()
		preview.save_png("res://tests/results/reflection-face-%s.png" % LABELS[face])
		if image.generate_mipmaps() != OK:
			_fail("Mipmap generation failed.")
			return
	cubemap = Cubemap.new()
	cubemap.resource_name = "Hall_Static_Linear_Reflection"
	cubemap.create_from_images(_images)
	cubemap.set_meta("capture_position", ORIGIN)
	cubemap.set_meta("face_order", "+X,-X,+Y,-Y,+Z,-Z")
	cubemap.set_meta("color_space", "linear")
	cubemap.set_meta("orientation_gpu_max_error", error)
	cubemap.set_meta("sampled_peak_radiance", peak)
	var save_error := ResourceSaver.save(cubemap, OUTPUT, ResourceSaver.FLAG_COMPRESS)
	if save_error != OK:
		_fail("Resource save failed: %s" % error_string(save_error))
		return
	var reloaded := ResourceLoader.load(OUTPUT, "Cubemap", ResourceLoader.CACHE_MODE_IGNORE) as Cubemap
	if reloaded == null or reloaded.get_layers() != 6 or not reloaded.has_mipmaps():
		_fail("Saved resource validation failed.")
		return
	print("BAKE SAVED %s: %dx%d layers=%d format=%d mipmaps=%s levels=%d peak=%.6f" % [OUTPUT, reloaded.get_width(), reloaded.get_height(), reloaded.get_layers(), reloaded.get_format(), reloaded.has_mipmaps(), _images[0].get_mipmap_count() + 1, peak])
	_viewport.queue_free()
	await process_frame
	quit(0)


func _settle(frames: int) -> void:
	for frame in range(frames):
		await process_frame
	await RenderingServer.frame_post_draw


func _orientation_error(cubemap: Cubemap) -> float:
	var check_viewport := SubViewport.new()
	check_viewport.size = Vector2i(_sample_directions.size(), 1)
	check_viewport.use_hdr_2d = true
	check_viewport.disable_3d = true
	check_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(check_viewport)
	var shader := Shader.new()
	shader.code = "shader_type canvas_item; render_mode unshaded; uniform samplerCube cube_tex : filter_nearest; uniform vec3 rays[30]; void fragment() { int i = clamp(int(floor(UV.x * 30.0)), 0, 29); COLOR = vec4(textureLod(cube_tex, rays[i], 0.0).rgb, 1.0); }"
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("cube_tex", cubemap)
	material.set_shader_parameter("rays", _sample_directions)
	var rect := ColorRect.new()
	rect.size = Vector2(check_viewport.size)
	rect.material = material
	check_viewport.add_child(rect)
	await _settle(4)
	var result := check_viewport.get_texture().get_image()
	var max_error := 0.0
	for i in range(_expected.size()):
		var delta := result.get_pixel(i, 0) - _expected[i]
		max_error = maxf(max_error, maxf(absf(delta.r), maxf(absf(delta.g), absf(delta.b))))
	check_viewport.queue_free()
	await process_frame
	return max_error


func _fail(message: String) -> void:
	push_error(message)
	quit(1)
