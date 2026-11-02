extends SceneTree

# Desktop visual regression only. Does not connect to XR or change assets.
const MATERIALS := preload("res://scripts/cycles_room_material.gd")
const OUT := "res://tests/results/cycles-optimization/"
var camera: Camera3D
var poses: Array = []
var metrics: Dictionary = {}

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	root.size = Vector2i(1200, 800)
	root.content_scale_size = root.size
	root.use_xr = false
	root.msaa_3d = Viewport.MSAA_2X
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var arena: Node3D = load("res://scenes/arena.tscn").instantiate()
	root.add_child(arena)
	camera = Camera3D.new()
	root.add_child(camera)
	camera.current = true
	camera.near = 0.03
	camera.keep_aspect = Camera3D.KEEP_WIDTH
	var reference: Array = JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/cycles/views.json"))
	for view: Dictionary in reference:
		var m: Array = view.matrix
		var transform := Transform3D(Basis(Vector3(m[0][0], m[2][0], -m[1][0]), Vector3(m[0][1], m[2][1], -m[1][1]), Vector3(m[0][2], m[2][2], -m[1][2])), Vector3(m[0][3], m[2][3], -m[1][3]))
		poses.append({"name": view.name, "transform": transform, "fov": rad_to_deg(view.angle)})
	_add_pose("player", Vector3(-2.3, 1.65, 0), Vector3(0, 0.8, 0))
	_add_pose("under_near", Vector3(-1.8, 0.28, 0.8), Vector3(0.0, 0.5, 0.0))
	_add_pose("under_far", Vector3(1.8, 0.28, -0.8), Vector3(0.0, 0.5, 0.0))
	_add_pose("table_grazing", Vector3(-1.6, 0.79, 0), Vector3(0.5, 0.77, 0))
	_add_pose("window", Vector3(2.8, 1.6, -3.5), Vector3(4, 2, -5))
	var leaf := arena.find_child("Door_Left_ContinuousLeaf", true, false) as MeshInstance3D
	if leaf != null:
		var center := leaf.global_transform * leaf.get_aabb().get_center()
		_add_pose("door_inside", center + Vector3(0, 0, -0.8), center)
		_add_pose("door_outside", center + Vector3(0, 0, 0.8), center)
	var fixture := arena.find_child("Hall_Light_Linear_Fixture", true, false) as MeshInstance3D
	if fixture != null:
		var center := fixture.global_transform * fixture.get_aabb().get_center()
		_add_pose("fixture", center + Vector3(0, -0.8, -1.2), center)
	# Recreate the pre-fix rendering: same current atlas and appearance, all
	# Cycles meshes two-sided, original separate hardware, no scene edits.
	var originals: Dictionary = {}
	var replacements: Dictionary = {}
	for mesh: MeshInstance3D in arena.find_children("*", "MeshInstance3D", true, false):
		var material := mesh.material_override as ShaderMaterial
		if not MATERIALS.is_baked_material(material):
			continue
		originals[mesh] = material
		if not replacements.has(material):
			var replacement := material.duplicate() as ShaderMaterial
			replacement.shader = MATERIALS._two_sided_shader(material.shader)
			replacements[material] = replacement
		mesh.material_override = replacements[material]
	await _capture("before")
	for mesh: MeshInstance3D in originals:
		mesh.material_override = originals[mesh]
	var report := preload("res://scripts/cycles_static_batching.gd").apply(arena)
	await _capture("after")
	metrics["batches"] = report
	metrics["renderer"] = RenderingServer.get_current_rendering_method()
	FileAccess.open(OUT + "render-metrics.json", FileAccess.WRITE).store_string(JSON.stringify(metrics, "\t"))
	print("CYCLES_OPTIMIZATION_CAPTURE_COMPLETE ", JSON.stringify(metrics))
	arena.queue_free()
	await process_frame
	quit()

func _add_pose(label: String, from: Vector3, target: Vector3) -> void:
	camera.position = from
	camera.look_at(target)
	poses.append({"name": label, "transform": camera.transform, "fov": 72.0})

func _capture(stage: String) -> void:
	metrics[stage] = {}
	for pose: Dictionary in poses:
		camera.transform = pose.transform
		camera.fov = pose.fov
		for frame in range(15):
			await process_frame
		await RenderingServer.frame_post_draw
		var label := str(pose.name)
		var error := root.get_texture().get_image().save_png(OUT + label + "_" + stage + ".png")
		assert(error == OK)
		metrics[stage][label] = {"draws": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME), "primitives": RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)}
		print("CAPTURE ", stage, " ", label, " ", JSON.stringify(metrics[stage][label]))
