extends SceneTree

# Exercise the real imported resources and both arena entry points.
# godot --headless --xr-mode off --path . --script res://tests/material_test.gd
const ARENA := preload("res://scenes/arena.tscn")
const ROOM_MATERIAL := preload("res://scripts/cycles_room_material.gd")
var failures := 0
var checks := 0

func _initialize() -> void:
	call_deferred("_run")

func _check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("FAIL: ", message)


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


func _tabletop_line_material(top: MeshInstance3D) -> ShaderMaterial:
	if top == null:
		return null
	for surface in range(top.mesh.get_surface_count()):
		var material := top.get_surface_override_material(surface) as ShaderMaterial
		if material != null and bool(material.get_shader_parameter("tabletop_lines")):
			return material
	return null

func _run() -> void:
	var saved := ARENA.instantiate() as Node3D
	root.add_child(saved)
	var generated := Node3D.new()
	root.add_child(generated)
	RoomBuilder.build(generated)
	await process_frame
	var table_materials: Array[ShaderMaterial] = []
	for arena in [saved, generated]:
		var top := arena.find_child("Tabletop_Play_Surface", true, false) as MeshInstance3D
		var material := _tabletop_material(top)
		_check(material != null, "Saved and generated tables apply the local Cycles material")
		if material == null:
			continue
		table_materials.append(material)
		_check(material.get_shader_parameter("radiance_atlas") is Texture2D,
				"Tabletop keeps the shared display-shader atlas uniform")
		_check(bool(material.get_shader_parameter("use_surface_color")),
				"Tabletop shell uses the display-referred solid colour instead of filtered atlas edges")
		_check(is_equal_approx(float(material.get_shader_parameter("table_sheen")), ROOM_MATERIAL.TABLETOP_SHEEN),
				"Tabletop retains the authored subtle grazing reflection")
		_check(material.shader.code.replace("cull_disabled", "cull_back") == ROOM_MATERIAL.DISPLAY_SHADER.code,
				"Tabletop keeps its sheen shader with the selected face culling")
		var line_material := _tabletop_line_material(top)
		_check(line_material != null and bool(line_material.get_shader_parameter("tabletop_lines")),
				"Tabletop white lines use procedural UV coverage")
		_check(line_material != null and bool(line_material.get_shader_parameter("use_surface_color"))
				and (line_material.get_shader_parameter("surface_color") as Color).is_equal_approx(
					material.get_shader_parameter("surface_color") as Color),
				"Tabletop line surface shares the display-referred shell colour")
		_check(line_material != null
				and is_equal_approx(float(line_material.get_shader_parameter("tabletop_border_width")), 0.020)
				and is_equal_approx(float(line_material.get_shader_parameter("tabletop_center_width")), 0.003),
				"Tabletop white lines use the ITTF 20 mm border and 3 mm centre widths")
		var hall := arena.find_child("Hall_Static_Lightmapped", true, false) as MeshInstance3D
		var hall_material := hall.material_override as ShaderMaterial if hall != null else null
		var hall_sheen: Variant = hall_material.get_shader_parameter("table_sheen") if hall_material != null else null
		_check(hall_material != null and hall_material != material
				and (hall_sheen == null or is_zero_approx(float(hall_sheen))),
				"Table reflection tuning does not spread to the hall atlas material")
		if hall_material != null:
			_check(hall_material.shader.code.replace("cull_disabled", "cull_back") == ROOM_MATERIAL.DISPLAY_BASE_SHADER.code
					and not hall_material.shader.code.contains("NORMAL")
					and not hall_material.shader.code.contains("VIEW"),
					"Ordinary hall fragments only sample the atlas without sheen normal/view work")
			_check(hall_material.get_shader_parameter("radiance_atlas") == load("res://assets/lightmaps/cycles_hall_agx.png"),
					"Plain display shader retains the authored hall atlas")
	if table_materials.size() == 2:
		_check(table_materials[0].shader.code == table_materials[1].shader.code
				and table_materials[0].get_shader_parameter("table_sheen") == table_materials[1].get_shader_parameter("table_sheen"),
				"Saved and generated scenes use the same tabletop reflection")

	var imported := Paddle.PADDLE_MODEL.instantiate()
	var imported_mesh := imported.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	var source_mesh := imported_mesh.mesh as ArrayMesh
	var authored_materials: Array[StandardMaterial3D] = []
	for surface in range(source_mesh.get_surface_count()):
		authored_materials.append(source_mesh.surface_get_material(surface).duplicate() as StandardMaterial3D)
	var first := Paddle.new()
	var second := Paddle.new()
	root.add_child(first)
	root.add_child(second)
	first.freeze = true
	second.freeze = true
	var first_mesh := first._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	var second_mesh := second._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	_check(first_mesh.mesh != second_mesh.mesh and first_mesh.mesh != source_mesh,
			"Paddles retain independent runtime meshes without replacing the imported asset")
	_check(first_mesh.lod_bias == Paddle.PADDLE_LOD_BIAS and second_mesh.lod_bias == Paddle.PADDLE_LOD_BIAS,
			"Paddles keep the authored rubber silhouette instead of dropping to coarse XR LODs")
	_check(source_mesh.has_meta("cycles_can_cull_back") and bool(source_mesh.get_meta("cycles_can_cull_back", false)),
			"The current closed outward imported paddle passes the cached conservative culling guard")
	_check(bool(first_mesh.get_meta("paddle_backface_culling", false))
			and bool(second_mesh.get_meta("paddle_backface_culling", false))
			and bool(first_mesh.mesh.get_meta("paddle_backface_culling", false)),
			"Both bat instances expose the source classification for device probes")
	_check(int(first_mesh.get_meta("paddle_vertex_lit_surfaces", 0)) == 4
			and int(second_mesh.get_meta("paddle_vertex_lit_surfaces", 0)) == 4
			and int(first_mesh.mesh.get_meta("paddle_vertex_lit_surfaces", 0)) == 4,
			"Device probes report four optimized rubber surfaces on each imported bat")
	_check(first_mesh.mesh.get_surface_count() == source_mesh.get_surface_count()
			and second_mesh.mesh.get_surface_count() == source_mesh.get_surface_count(),
			"Both paddles preserve all imported material surfaces")
	var imported_lod_count := 0
	for surface in range(first_mesh.mesh.get_surface_count()):
		var material := first_mesh.mesh.surface_get_material(surface) as StandardMaterial3D
		var other := second_mesh.mesh.surface_get_material(surface) as StandardMaterial3D
		var source := source_mesh.surface_get_material(surface) as StandardMaterial3D
		var authored := authored_materials[surface]
		_check(material != other and material != source, "Runtime materials never mutate the imported asset or another paddle")
		_check(source.cull_mode == authored.cull_mode
				and source.shading_mode == authored.shading_mode and source.specular_mode == authored.specular_mode
				and source.roughness == authored.roughness
				and source.metallic_specular == authored.metallic_specular
				and source.emission_enabled == authored.emission_enabled
				and source.emission == authored.emission
				and source.emission_energy_multiplier == authored.emission_energy_multiplier,
				"Culling and highlight tuning leave the shared imported materials unchanged")
		_check(material.cull_mode == BaseMaterial3D.CULL_BACK and other.cull_mode == BaseMaterial3D.CULL_BACK,
				"Guarded closed paddle surfaces cull only their interior backs")
		_check(material.albedo_color == authored.albedo_color
				and material.albedo_texture == authored.albedo_texture
				and material.normal_texture == authored.normal_texture
				and material.normal_enabled == authored.normal_enabled
				and material.normal_scale == authored.normal_scale
				and material.uv1_scale == authored.uv1_scale and material.uv1_offset == authored.uv1_offset,
				"Culling preserves imported surface colours, wood texture mapping and normal detail")
		if surface <= 2:
			_check(authored.albedo_texture != null and authored.normal_enabled
					and authored.normal_texture != null,
					"All three blade wood layers carry baked albedo and normal textures")
			_check(material.shading_mode == authored.shading_mode
					and other.shading_mode == authored.shading_mode
					and material.specular_mode == authored.specular_mode
					and other.specular_mode == authored.specular_mode,
					"Textured blade wood layers retain authored fragment lighting")
		elif surface <= Paddle.BACK_RUBBER_SURFACE:
			_check(authored.albedo_texture == null and not authored.normal_enabled and authored.normal_texture == null,
					"The four rubber/sponge surfaces have no authored texture or normal detail to discard")
			_check(material.shading_mode == BaseMaterial3D.SHADING_MODE_PER_VERTEX
					and other.shading_mode == BaseMaterial3D.SHADING_MODE_PER_VERTEX
					and material.specular_mode == BaseMaterial3D.SPECULAR_DISABLED
					and other.specular_mode == BaseMaterial3D.SPECULAR_DISABLED,
					"Both bats use measured vertex diffuse lighting without fragment specular on untextured rubber")
		else:
			_check(material.shading_mode == authored.shading_mode and material.specular_mode == authored.specular_mode
					and other.shading_mode == authored.shading_mode and other.specular_mode == authored.specular_mode,
					"The textured handle on both bats retains authored fragment lighting and specular modes")
		var source_arrays := source_mesh.surface_get_arrays(surface)
		var runtime_arrays := first_mesh.mesh.surface_get_arrays(surface)
		_check(runtime_arrays[Mesh.ARRAY_VERTEX] == source_arrays[Mesh.ARRAY_VERTEX]
				and runtime_arrays[Mesh.ARRAY_NORMAL] == source_arrays[Mesh.ARRAY_NORMAL]
				and runtime_arrays[Mesh.ARRAY_TEX_UV] == source_arrays[Mesh.ARRAY_TEX_UV],
				"Paddle culling preserves imported positions, shading normals and texture coordinates")
		var source_data := RenderingServer.mesh_get_surface(source_mesh.get_rid(), surface)
		var first_data := RenderingServer.mesh_get_surface(first_mesh.mesh.get_rid(), surface)
		var second_data := RenderingServer.mesh_get_surface(second_mesh.mesh.get_rid(), surface)
		var source_lods: Array = source_data.get("lods", [])
		imported_lod_count += source_lods.size()
		_check(first_data.get("lods", []) == source_lods and second_data.get("lods", []) == source_lods,
				"Both runtime paddles retain every imported LOD threshold and triangle index")
		if surface in [Paddle.FRONT_RUBBER_SURFACE, Paddle.BACK_RUBBER_SURFACE]:
			_check(material.roughness >= 0.85 and material.metallic_specular <= 0.15,
					"Both rubber faces have broad, restrained highlights")
		elif material.resource_name == "Handle_Wood":
			_check(material.roughness >= 0.6 and material.metallic_specular <= 0.20001,
					"Textured wood handle avoids a polished glare")
			_check(material.normal_enabled and material.normal_texture != null and material.albedo_texture != null,
					"The wood handle keeps both its authored colour texture and active normal map")
		else:
			_check(is_equal_approx(material.roughness, source.roughness)
					and is_equal_approx(material.metallic_specular, source.metallic_specular),
					"Other paddle surfaces retain their authored highlight response")
	_check(imported_lod_count > 0, "LOD preservation is exercised against actual imported paddle simplifications")
	_check(first.front_material == first_mesh.mesh.surface_get_material(Paddle.FRONT_RUBBER_SURFACE)
			and first.back_material == first_mesh.mesh.surface_get_material(Paddle.BACK_RUBBER_SURFACE)
			and second.front_material == second_mesh.mesh.surface_get_material(Paddle.FRONT_RUBBER_SURFACE)
			and second.back_material == second_mesh.mesh.surface_get_material(Paddle.BACK_RUBBER_SURFACE),
			"Each bat's front and back tuning references still point to separate runtime face materials")
	for paddle in [first, second]:
		_check(paddle.front_material.emission_enabled
				and paddle.front_material.emission == Color(0.28, 0.01, 0.01)
				and is_equal_approx(paddle.front_material.emission_energy_multiplier, 0.25),
				"The red face retains its existing readability emission")
		_check(paddle.back_material.emission_enabled
				and paddle.back_material.emission == Color(0.02, 0.025, 0.03)
				and is_equal_approx(paddle.back_material.emission_energy_multiplier, 0.2),
				"The black face retains its existing readability emission")
	var slow_trail := PingPongBall.trail_color_for_speed(PingPongBall.TRAIL_MIN_SPEED)
	var blue_trail := PingPongBall.trail_color_for_speed(PingPongBall.TRAIL_BLUE_SPEED)
	var red_trail := PingPongBall.trail_color_for_speed(PingPongBall.TRAIL_RED_SPEED)
	_check(slow_trail.r > 0.85 and slow_trail.g > 0.9 and slow_trail.b > 0.9,
			"Ball trail stays white at slow speed")
	_check(blue_trail.b > 0.9 and blue_trail.b > blue_trail.r,
			"Ball trail turns blue at rally speed")
	_check(red_trail.r > 0.9 and red_trail.r > red_trail.b,
			"Ball trail turns red at smash speed")
	imported.free()
	first.free()
	second.free()
	saved.free()
	generated.free()
	print("MATERIAL TEST RESULT: %d checks, %d failures" % [checks, failures])
	quit(1 if failures > 0 else 0)
