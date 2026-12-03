extends SceneTree

const BATCH := preload("res://scripts/cycles_static_batching.gd")
const MATERIALS := preload("res://scripts/cycles_room_material.gd")
const CULLING := preload("res://scripts/static_mesh_culling.gd")
var checks := 0
var failures := 0

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, label: String) -> void:
	checks += 1
	if not ok:
		failures += 1
		printerr("FAIL: ", label)


func _tabletop_material(top: MeshInstance3D) -> ShaderMaterial:
	if top == null:
		return null
	if top.material_override is ShaderMaterial:
		return top.material_override as ShaderMaterial
	for surface in range(top.mesh.get_surface_count()):
		var material := top.get_surface_override_material(surface) as ShaderMaterial
		if material != null and material.get_shader_parameter("table_sheen") != null:
			return material
	return null

func _run() -> void:
	_test_culling()
	_test_mirrored_and_fallback()
	var arena: Node3D = load("res://scenes/arena.tscn").instantiate()
	root.add_child(arena)
	var protected: Dictionary = {}
	var sheen: Material
	var sheen_strength := 0.0
	var cull_count := 0
	var double_count := 0
	for mesh: MeshInstance3D in arena.find_children("*", "MeshInstance3D", true, false):
		if str(mesh.name) in BATCH.DYNAMIC_NET or str(mesh.name).contains("Glass"):
			protected[mesh] = [mesh.visible, mesh.material_override, mesh.mesh]
		# The tabletop now uses one material override per surface; count every
		# active material so it stays covered by the conservative-culling check.
		var active_materials: Array[Material] = []
		if mesh.material_override != null:
			active_materials.append(mesh.material_override)
		else:
			for surface in range(mesh.mesh.get_surface_count()):
				active_materials.append(mesh.get_active_material(surface))
		for active_material in active_materials:
			if active_material is ShaderMaterial and MATERIALS.is_baked_material(active_material):
				if "cull_back" in active_material.shader.code:
					cull_count += 1
				else:
					double_count += 1
		if str(mesh.name) == "Tabletop_Play_Surface":
			sheen = _tabletop_material(mesh)
			if sheen != null:
				sheen_strength = float(sheen.get_shader_parameter("table_sheen"))
	for side in ["Near", "Far"]:
		for hardware_name in ["Net_Post_%s" % side, "NetClamp_%s_Body" % side]:
			var hardware := arena.find_child(hardware_name, true, false) as MeshInstance3D
			var material := hardware.get_active_material(0) if hardware != null else null
			_check(material == BATCH.NET_SILVER, hardware_name + " uses the offline silver reflection")
			if material == BATCH.NET_SILVER:
				var cubemap := material.get_shader_parameter("hall_reflection") as Cubemap
				_check(cubemap != null and cubemap.get_layers() == 6 and cubemap.has_mipmaps() and float(cubemap.get_meta("orientation_gpu_max_error", 1.0)) <= 0.025, hardware_name + " uses a verified six-face reflection with mipmaps")
	var before := _geometry(arena)
	var started := Time.get_ticks_usec()
	var report := BATCH.apply(arena)
	var build_ms := (Time.get_ticks_usec() - started) / 1000.0
	var after := _geometry(arena)
	_check(before == after, "world triangle positions and atlas UV2 preserved for every material")
	_check(report.door.source_meshes == 126 and report.door.source_surfaces == 150, "all current opaque door parts batched")
	_check(report.table.source_meshes == 30 and report.table.source_surfaces == 32, "all fixed table parts batched")
	_check(report.door.batches < 8, "shared Cycles door materials reduce below old eight batches")
	_check(report.table.batches == 6, "table batching keeps its six material batches")
	_check(cull_count > 100 and double_count > 0, "safe solids use culling while uncertain topology retains two sides")
	_check(sheen != null and sheen_strength > 0.0
			and is_equal_approx(float(sheen.get_shader_parameter("table_sheen")), sheen_strength), "table grazing sheen retained")
	_check(sheen != null and "cull_back" in sheen.shader.code, "tabletop shell still uses conservative back-face culling")
	var sheen_retained := false
	for mesh: MeshInstance3D in arena.find_children("*", "MeshInstance3D", true, false):
		if mesh.is_visible_in_tree() and mesh.get_active_material(0) == sheen:
			sheen_retained = true
	_check(sheen_retained, "tabletop keeps its distinct live material in a visible batch")
	for mesh: MeshInstance3D in protected:
		var state: Array = protected[mesh]
		_check(mesh.visible == state[0] and mesh.material_override == state[1] and mesh.mesh == state[2], "glass/net remain unchanged: " + str(mesh.name))
	var mesh_count := arena.find_children("*", "MeshInstance3D", true, false).size()
	_check(BATCH.apply(arena) == report, "second application returns original report")
	_check(arena.find_children("*", "MeshInstance3D", true, false).size() == mesh_count, "second application creates no duplicates")
	_check(preload("res://scripts/static_lighting_optimizer.gd").apply(arena), "live lighting layer optimizer applies after batching")
	for mesh: MeshInstance3D in arena.find_children("*", "MeshInstance3D", true, false):
		if mesh.is_visible_in_tree() and mesh.get_parent().name in ["MergedCyclesDoorHardware", "MergedCyclesTableHardware"]:
			_check(mesh.layers == 1 and mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "batches keep static layer and shadow policy")
	print("CYCLES_BATCH_RESULT ", JSON.stringify({"report": report, "safe_cull_meshes": cull_count, "two_sided_meshes": double_count, "startup_batch_ms_desktop": build_ms}))
	print("CYCLES BATCH TEST: %d checks, %d failures" % [checks, failures])
	arena.queue_free()
	await process_frame
	quit(1 if failures else 0)

func _geometry(parent: Node3D) -> Array[String]:
	var records: Array[String] = []
	for mesh: MeshInstance3D in parent.find_children("*", "MeshInstance3D", true, false):
		if not mesh.is_visible_in_tree() or mesh.mesh == null or mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue
		for surface in range(mesh.mesh.get_surface_count()):
			var material := mesh.get_active_material(surface)
			var arrays := mesh.mesh.surface_get_arrays(surface)
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2] if arrays[Mesh.ARRAY_TEX_UV2] != null else PackedVector2Array()
			var indices := BATCH._indices(arrays, vertices.size(), mesh.global_basis.determinant() < 0.0)
			for i in range(0, indices.size(), 3):
				var corners: Array[String] = []
				for j in range(3):
					var v := indices[i + j]
					var p := mesh.global_transform * vertices[v]
					var uv := uv2[v] if not uv2.is_empty() else Vector2.ZERO
					corners.append("%d,%d,%d/%d,%d" % [roundi(p.x * 10000), roundi(p.y * 10000), roundi(p.z * 10000), roundi(uv.x * 10000), roundi(uv.y * 10000)])
				corners.sort()
				records.append("%d:" % material.get_instance_id() + "|".join(corners))
	records.sort()
	return records

func _cube(inward := false) -> ArrayMesh:
	var arrays := BoxMesh.new().surface_get_arrays(0)
	if inward:
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		BATCH._flip_winding(indices)
		arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh

func _test_culling() -> void:
	_check(CULLING.can_cull_back(_cube()), "Godot clockwise outward cube may cull back faces")
	_check(not CULLING.can_cull_back(_cube(true)), "closed inward shell stays two-sided")
	var plane := ArrayMesh.new()
	plane.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, PlaneMesh.new().surface_get_arrays(0))
	_check(not CULLING.can_cull_back(plane), "open thin plane stays two-sided")
	var mixed := _cube()
	var large := _cube().surface_get_arrays(0)
	var large_vertices: PackedVector3Array = large[Mesh.ARRAY_VERTEX]
	for i in range(large_vertices.size()):
		large_vertices[i] *= 2.0
	large[Mesh.ARRAY_VERTEX] = large_vertices
	mixed.clear_surfaces()
	mixed.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, large)
	var inward := _cube(true).surface_get_arrays(0)
	var inward_vertices: PackedVector3Array = inward[Mesh.ARRAY_VERTEX]
	for i in range(inward_vertices.size()):
		inward_vertices[i] += Vector3(4, 0, 0)
	inward[Mesh.ARRAY_VERTEX] = inward_vertices
	mixed.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, inward)
	_check(not CULLING.can_cull_back(mixed), "large outward volume cannot hide a separate inward component")

func _test_mirrored_and_fallback() -> void:
	var arena := Node3D.new()
	var table := Node3D.new()
	table.name = "Table"
	arena.add_child(table)
	var model := Node3D.new()
	model.name = "TableModel"
	table.add_child(model)
	root.add_child(arena)
	var material := StandardMaterial3D.new()
	for i in range(2):
		var part := MeshInstance3D.new()
		part.mesh = _cube()
		part.material_override = material
		model.add_child(part)
		part.position.x = i * 3.0
		part.scale = Vector3(-1, 2, 1) if i == 0 else Vector3.ONE
	var unknown := MeshInstance3D.new()
	unknown.name = "UnsupportedShader"
	unknown.mesh = _cube()
	unknown.material_override = ShaderMaterial.new()
	model.add_child(unknown)
	var parent_mesh := MeshInstance3D.new()
	parent_mesh.mesh = _cube()
	parent_mesh.material_override = material
	model.add_child(parent_mesh)
	parent_mesh.position.x = 6.0
	var nested_unknown := MeshInstance3D.new()
	nested_unknown.mesh = _cube()
	nested_unknown.material_override = unknown.material_override
	parent_mesh.add_child(nested_unknown)
	var before := _geometry(arena)
	var report := BATCH.apply(arena)
	_check(report.table.source_meshes == 2 and report.table.batches == 1, "mirrored/scaled solids merge")
	_check(unknown.visible, "unknown shader stays on original mesh")
	_check(parent_mesh.is_visible_in_tree() and nested_unknown.is_visible_in_tree(), "parent fallback preserves excluded descendants")
	_check(before == _geometry(arena), "negative scale preserves world geometry and UV")
	var merged := model.get_node("MergedCyclesTableHardware/Batch00") as MeshInstance3D
	var arrays := merged.mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var winding_ok := true
	for i in range(0, indices.size(), 3):
		var a := indices[i]
		var b := indices[i + 1]
		var c := indices[i + 2]
		winding_ok = winding_ok and (vertices[b] - vertices[a]).cross(vertices[c] - vertices[a]).dot(normals[a]) < 0.0
	_check(winding_ok, "mirrored instance retains outward clockwise winding and transformed normals")
	arena.queue_free()
