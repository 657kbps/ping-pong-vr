extends SceneTree

var _checks := 0
var _failures := 0

func _initialize() -> void:
	call_deferred("_run")

func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)

func _vertex_count(mesh: Mesh) -> int:
	var result := 0
	for surface in range(mesh.get_surface_count()):
		result += mesh.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX].size()
	return result

func _triangle_count(mesh: Mesh) -> int:
	var result := 0
	for surface in range(mesh.get_surface_count()):
		var arrays := mesh.surface_get_arrays(surface)
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		result += int((indices.size() if not indices.is_empty() else arrays[Mesh.ARRAY_VERTEX].size()) / 3.0)
	return result

func _vertex_dent(net: SoftNet, mesh: MeshInstance3D) -> float:
	var to_net := net.global_transform.affine_inverse() * mesh.global_transform
	var result := 0.0
	for surface in range(mesh.mesh.get_surface_count()):
		for vertex in mesh.mesh.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX]:
			var p: Vector3 = to_net * vertex
			result = maxf(result, absf(net._sample_displacement(p.y, p.z).x))
	return result

func _interpolation_error(net: SoftNet, mesh: MeshInstance3D) -> float:
	# Compare the actual straight rendered triangles with the physical field,
	# rather than only checking that some vertex reaches the peak dent.
	var to_net := net.global_transform.affine_inverse() * mesh.global_transform
	var result := 0.0
	for surface in range(mesh.mesh.get_surface_count()):
		var arrays := mesh.mesh.surface_get_arrays(surface)
		var points := PackedVector3Array()
		var depths := PackedFloat32Array()
		for vertex in arrays[Mesh.ARRAY_VERTEX]:
			var p: Vector3 = to_net * vertex
			points.append(p)
			depths.append(net._sample_displacement(p.y, p.z).x)
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		for corner in range(0, indices.size(), 3):
			var a := indices[corner]
			var b := indices[corner + 1]
			var c := indices[corner + 2]
			var center := (points[a] + points[b] + points[c]) / 3.0
			var rendered := (depths[a] + depths[b] + depths[c]) / 3.0
			result = maxf(result, absf(rendered - net._sample_displacement(center.y, center.z).x))
	return result

func _decode_texel(data: PackedByteArray, column: int, row: int) -> float:
	var index := (row * (SoftNet.COLUMNS + 1) + column) * 4
	return (float(data[index]) / 255.0 - 0.5) * 2.0 * SoftNet.DISPLACEMENT_TEXTURE_RANGE

func _sample_texture(data: PackedByteArray, normalized: Vector2) -> float:
	# The fixed shader addresses particle texel centres before linear sampling.
	var size := Vector2(SoftNet.COLUMNS + 1, SoftNet.ROWS + 1)
	var uv := (normalized * (size - Vector2.ONE) + Vector2.ONE * 0.5) / size
	var texel := uv * size - Vector2.ONE * 0.5
	var c := clampi(floori(texel.x), 0, SoftNet.COLUMNS)
	var r := clampi(floori(texel.y), 0, SoftNet.ROWS)
	var next_c := mini(c + 1, SoftNet.COLUMNS)
	var next_r := mini(r + 1, SoftNet.ROWS)
	return lerpf(lerpf(_decode_texel(data, c, r), _decode_texel(data, next_c, r), texel.x - c),
			lerpf(_decode_texel(data, c, next_r), _decode_texel(data, next_c, next_r), texel.x - c), texel.y - r)

func _render_variant_checks(net: SoftNet) -> void:
	var original_shader_ids: Array[int] = []
	for material in net._net_materials:
		original_shader_ids.append(material.shader.get_instance_id())
	for options in [[false, false], [false, true], [true, false], [true, true]]:
		net.configure_rendering(options[0], options[1])
		var summary := net.get_render_configuration()
		_check(summary.vertex_lighting == options[0] and summary.guarded_culling == options[1],
				"net reports the actual same-APK render options")
		for i in range(net._net_materials.size()):
			var material := net._net_materials[i]
			var mesh := net._net_meshes[i]
			var source: Mesh = mesh.get_meta("net_source_mesh")
			var safe := SoftNet.NET_SOURCE_CULLING.can_cull_back(source)
			var code := material.shader.code
			var fragment := code.substr(code.find("void fragment()"))
			_check(mesh.get_meta("net_backface_culling_safe") == safe
					and code.contains("cull_back") == (safe and options[1]),
					str(mesh.name) + ": only closed outward original sources use backface culling")
			if options[0]:
				_check(code.contains("vertex_lighting") and code.contains("diffuse_lambert")
						and code.contains("specular_disabled") and not code.contains("unshaded"),
						str(mesh.name) + ": cheap net keeps diffuse dynamic vertex lighting without specular")
				_check(code.find("ROUGHNESS = roughness_value;") < code.find("void fragment()")
						and not fragment.contains("ROUGHNESS") and not fragment.contains("METALLIC"),
						str(mesh.name) + ": vertex roughness and minimal albedo-only fragment")
			elif not options[1]:
				_check(code == SoftNet.DISPLACEMENT_SHADER, "false/false exactly restores the original two-sided PBR net shader")
			_check(material.get_shader_parameter("disp_tex") == net._displacement_texture
					and material.get_shader_parameter("albedo_color") is Color,
					str(mesh.name) + ": render switches retain the displacement texture and authored color")
	var restored_ids: Array[int] = []
	for material in net._net_materials:
		restored_ids.append(material.shader.get_instance_id())
	_check(original_shader_ids == restored_ids and net._displacement_shaders.size() <= 4,
			"render switches reuse cached shader variants and restore their identities")
	var open_source := PlaneMesh.new()
	_check(not SoftNet.NET_SOURCE_CULLING.can_cull_back(open_source)
			and net._net_shader(false).code.contains("cull_disabled"),
			"open/unproven surfaces retain both visible sides")
	var source_culling: Dictionary = {}
	for mesh in net._net_meshes:
		source_culling[str(mesh.name)] = mesh.get_meta("net_backface_culling_safe")
	print("NET_RENDER_CONFIGURATION ", JSON.stringify(net.get_render_configuration()),
			" SOURCES ", JSON.stringify(source_culling))


func _run() -> void:
	var packed := load("res://scenes/arena.tscn") as PackedScene
	var arena := packed.instantiate()
	var before: Dictionary = {}
	var vertices_before := 0
	var triangles_before := 0
	for child in arena.find_children("Net_*", "MeshInstance3D", true, false):
		if child.name in ["Net_Vertical_Cords", "Net_Horizontal_Cords", "Net_Bottom_Band", "Net_Top_Tape", "Net_Side_Binding_Far", "Net_Side_Binding_Near"]:
			before[str(child.name)] = child.mesh
			vertices_before += _vertex_count(child.mesh)
			triangles_before += _triangle_count(child.mesh)
	var started := Time.get_ticks_usec()
	root.add_child(arena)
	var first_init_us := Time.get_ticks_usec() - started
	var net := arena.find_child("SoftNet", true, false) as SoftNet
	net.set_physics_process(false)
	var diagnostics := net.diagnostic_snapshot()
	_check(not net._debug_arrays, "diagnostic snapshot does not enable particle mirroring")
	_check(net._net_meshes.size() == 6, "all six deformable authored meshes found")
	_check(int(diagnostics.mesh_vertices) > vertices_before, "deformable mesh has interior sampling vertices")
	_check(int(diagnostics.mesh_triangles) > triangles_before,
			"new interior vertices participate in subdivided triangles")
	_check(int(diagnostics.mesh_triangles) <= 7500 and int(diagnostics.mesh_vertices) <= 9000,
			"single-bow geometry stays below the budget without vertical subdivision")
	var mesh_ids: Array[int] = []
	var meshes: Dictionary = {}
	for mesh in net._net_meshes:
		meshes[str(mesh.name)] = mesh
		mesh_ids.append(mesh.mesh.get_instance_id())
		var source: Mesh = before[str(mesh.name)]
		_check(mesh.mesh.get_aabb().position.distance_to(source.get_aabb().position) < 0.000001 and
				mesh.mesh.get_aabb().size.distance_to(source.get_aabb().size) < 0.000001,
				str(mesh.name) + ": authored shape/bounds preserved")
		_check((mesh.material_override as ShaderMaterial).get_shader_parameter("disp_grid_size") == Vector2(21, 7),
				str(mesh.name) + ": shader receives particle grid dimensions")
	var raw_vertices_after := 0
	for source in before.values():
		raw_vertices_after += _vertex_count(source)
	_check(raw_vertices_after == vertices_before, "shared imported source meshes are not modified")
	net._install_net_visuals()
	var repeated_ids: Array[int] = []
	for mesh in net._net_meshes:
		repeated_ids.append(mesh.mesh.get_instance_id())
	_check(mesh_ids == repeated_ids and net._net_materials.size() == 6 and net._net_meshes.size() == 6,
			"repeated installation is idempotent and reuses prepared meshes")
	var arena2 := packed.instantiate()
	started = Time.get_ticks_usec()
	root.add_child(arena2)
	var cached_init_us := Time.get_ticks_usec() - started
	var net2 := arena2.find_child("SoftNet", true, false) as SoftNet
	var cached_ids: Array[int] = []
	for mesh in net2._net_meshes:
		cached_ids.append(mesh.mesh.get_instance_id())
	_check(cached_ids == mesh_ids, "another arena reuses cached geometry")
	var shader_ids: Dictionary = {}
	var material_ids: Dictionary = {}
	for material in net._net_materials:
		shader_ids[material.shader.get_instance_id()] = true
		material_ids[material.get_instance_id()] = true
	_check(shader_ids.size() <= 2 and material_ids.size() == 6,
			"six mesh-specific transforms share only the necessary guarded shader variants")
	_render_variant_checks(net)
	arena.transform = Transform3D(Basis(Vector3.UP, 0.35).scaled(Vector3(0.9, 1.1, 1.0)), Vector3(0.3, 0.2, -0.1))
	net._process(0.0)
	for mesh in net._net_meshes:
		var material := mesh.material_override as ShaderMaterial
		var into_net: Transform3D = material.get_shader_parameter("net_from_mesh")
		var into_mesh: Transform3D = material.get_shader_parameter("mesh_from_net")
		var vertex: Vector3 = mesh.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX][0]
		var original_position := net.global_transform.affine_inverse() * (mesh.global_transform * vertex)
		var displacement := Vector3(0.04, 0.003, -0.002)
		var original_offset := mesh.global_basis.inverse() * (net.global_basis * displacement)
		_check((into_net * vertex).distance_to(original_position) < 0.000001 and
				(into_mesh.basis * displacement).distance_to(original_offset) < 0.000001,
				str(mesh.name) + ": CPU-prepared affine shader transforms match the original world round-trip")
	var moving_mesh: MeshInstance3D = meshes["Net_Top_Tape"]
	var original_transform := moving_mesh.transform
	moving_mesh.position += Vector3(0.003, 0.002, 0.0)
	net._process(0.0)
	var refreshed: Transform3D = (moving_mesh.material_override as ShaderMaterial).get_shader_parameter("net_from_mesh")
	_check(refreshed.is_equal_approx(net.global_transform.affine_inverse() * moving_mesh.global_transform),
			"independent mesh transform changes refresh its shader uniforms")
	moving_mesh.transform = original_transform
	net._process(0.0)
	net._deform_patch(0.84, 0.0, Vector3.RIGHT, 0.05)
	var vertical_dent := _vertex_dent(net, meshes["Net_Vertical_Cords"])
	var horizontal_dent := _vertex_dent(net, meshes["Net_Horizontal_Cords"])
	_check(vertical_dent > 0.035, "vertical cord vertices sample a central cloth dent")
	_check(horizontal_dent > 0.035, "horizontal cord vertices sample a central cloth dent")
	var vertical_error := _interpolation_error(net, meshes["Net_Vertical_Cords"])
	var horizontal_error := _interpolation_error(net, meshes["Net_Horizontal_Cords"])
	_check(vertical_error < 0.001, "vertical rendered triangles follow the dent within a cord diameter")
	_check(horizontal_error < 0.001, "horizontal rendered triangles follow the dent within a cord diameter")
	net._build_particle_grid()
	net._deform_patch(SoftNet.NET_BOTTOM + SoftNet.NET_HEIGHT, 0.0, Vector3.RIGHT, 0.05)
	var tape_dent := _vertex_dent(net, meshes["Net_Top_Tape"])
	_check(tape_dent > 0.035, "top tape has interior vertices that bend with cloth")
	var tape_error := _interpolation_error(net, meshes["Net_Top_Tape"])
	_check(tape_error < 0.002, "rendered tape triangles follow the dent within 10% of ball radius")

	# An asymmetric 120mm particle displacement exposes both the old 80mm
	# encoding saturation and sampling at cell boundaries instead of centres.
	net._build_particle_grid()
	var middle := net._grid_index(10, 3)
	net._positions[middle].x = 0.12
	net._update_displacement_texture()
	var data := net._last_displacement_data
	var tolerance := 2.0 * SoftNet.DISPLACEMENT_TEXTURE_RANGE / 255.0 + 0.000001
	_check(absf(_decode_texel(data, 10, 3) - 0.12) < tolerance,
			"120mm physical dent does not saturate displacement encoding")
	var grid_error := 0.0
	for row in range(SoftNet.ROWS + 1):
		for column in range(SoftNet.COLUMNS + 1):
			var uv := Vector2(float(column) / SoftNet.COLUMNS, float(row) / SoftNet.ROWS)
			var p := net._rest_positions[net._grid_index(column, row)]
			var physical := net._sample_displacement(p.y, p.z).x
			grid_error = maxf(grid_error, absf(_sample_texture(data, uv) - physical))
	_check(grid_error < tolerance, "every particle maps to its own texture texel within RGBA8 quantization")
	var midpoint_uv := Vector2(10.25 / SoftNet.COLUMNS, 3.25 / SoftNet.ROWS)
	var physical_midpoint := net._sample_displacement(SoftNet.NET_BOTTOM + midpoint_uv.y * SoftNet.NET_HEIGHT,
			(midpoint_uv.x - 0.5) * SoftNet.NET_WIDTH).x
	_check(absf(_sample_texture(data, midpoint_uv) - physical_midpoint) < tolerance,
			"between-particle texture interpolation matches the collision field")
	net._build_particle_grid()
	net._update_displacement_texture()
	var rest_offset := _decode_texel(net._last_displacement_data, 10, 3)
	_check(absf(rest_offset + SoftNet.DISPLACEMENT_TEXTURE_RANGE / 255.0) < 0.0000001,
			"unchanged floor encoding has a documented half-step resting offset")
	print("NET_RENDER_GEOMETRY ", JSON.stringify({"vertices_before": vertices_before,
		"triangles_before": triangles_before, "vertices_after": diagnostics.mesh_vertices,
		"triangles_after": diagnostics.mesh_triangles, "first_init_us": first_init_us,
		"cached_init_us": cached_init_us, "central_vertical_dent_m": vertical_dent,
		"central_horizontal_dent_m": horizontal_dent, "top_tape_dent_m": tape_dent,
		"vertical_triangle_error_m": vertical_error, "horizontal_triangle_error_m": horizontal_error,
		"tape_triangle_error_m": tape_error, "texture_grid_error_m": grid_error, "neutral_offset_m": rest_offset}))
	print("NET RENDER TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	arena2.free()
	arena.free()
	quit(1 if _failures else 0)
