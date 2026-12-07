extends Node

# Focused checks for the lightmap-ready hall GLB and the pre-baked lighting rig.
# Run with:
#   Godot --headless --xr-mode off --path . --scene res://tests/hall_environment_test.tscn -- --no-debug-log

const ARENA := preload("res://scenes/arena.tscn")

var _checks := 0
var _failures := 0


func _ready() -> void:
	await get_tree().process_frame
	if ResourceLoader.exists("res://assets/lightmaps/cycles_hall_agx.png"):
		await _test_cycles_room()
	else:
		await _test_hall_model()
		await _test_lightmap()
		await _test_lighting()
	print("HALL TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _check(condition: bool, message: String, detail: String = "") -> void:
	_checks += 1
	var text := message + (("  [" + detail + "]") if detail != "" else "")
	if condition:
		print("PASS: ", text)
	else:
		_failures += 1
		printerr("FAIL: ", text)


func _world_aabb_size(mesh_instance: MeshInstance3D) -> Vector3:
	var aabb := mesh_instance.mesh.get_aabb()
	var transformed := mesh_instance.global_transform * aabb
	return transformed.size


func _has_full_uv2(mesh: Mesh) -> bool:
	if mesh == null or mesh.get_surface_count() == 0:
		return false
	for surface in range(mesh.get_surface_count()):
		var arrays := mesh.surface_get_arrays(surface)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var uv2: Variant = arrays[Mesh.ARRAY_TEX_UV2]
		if uv2 == null or (uv2 as PackedVector2Array).size() != vertices.size():
			return false
	return true


func _cycles_surface_material(mesh: MeshInstance3D) -> ShaderMaterial:
	if mesh.material_override is ShaderMaterial:
		return mesh.material_override as ShaderMaterial
	for surface in range(mesh.mesh.get_surface_count()):
		var material := mesh.get_surface_override_material(surface) as ShaderMaterial
		if material != null and material.shader != null:
			return material
	return null


func _test_cycles_room() -> void:
	var arena := ARENA.instantiate() as Node3D
	add_child(arena)
	await get_tree().process_frame
	await get_tree().physics_frame

	var hall := arena.get_node_or_null("Room/HallModel") as Node3D
	var table := arena.get_node_or_null("Table/TableModel") as Node3D
	_check(hall != null and table != null, "Cycles arena retains hall and table wrappers")
	if hall == null or table == null:
		arena.queue_free()
		await get_tree().process_frame
		return

	var static_mesh := hall.find_child("Hall_Static_Lightmapped", true, false) as MeshInstance3D
	_check(static_mesh != null, "Cycles arena retains the merged hall geometry")
	if static_mesh != null:
		var size := _world_aabb_size(static_mesh)
		_check(absf(size.x - 12.24) < 0.1 and absf(size.z - 10.24) < 0.1,
				"Cycles hall keeps its authored orientation", "size=%s" % str(size))
	_check(hall.find_child("Hall_Bench_Frame_Lightmapped", true, false) != null,
			"Cycles hall retains the completed bench frame")
	var linear_fixture := hall.find_child("Hall_Light_Linear_Fixture", true, false) as MeshInstance3D
	_check(linear_fixture != null, "Cycles hall retains the new linear light fixture")
	if linear_fixture != null:
		_check(linear_fixture.mesh.get_surface_count() == 2,
				"linear light fixture keeps its frame and diffuser surfaces")
		var fixture_materials_ok := true
		var diffuser_is_white := false
		for surface in range(linear_fixture.mesh.get_surface_count()):
			var fixture_material := linear_fixture.get_surface_override_material(surface) as StandardMaterial3D
			if fixture_material == null \
					or fixture_material.shading_mode != BaseMaterial3D.SHADING_MODE_UNSHADED:
				fixture_materials_ok = false
			elif fixture_material.resource_name == "Cycles_LinearFixture_Diffuser":
				diffuser_is_white = fixture_material.albedo_color.is_equal_approx(Color(1.0, 1.0, 1.0))
		_check(fixture_materials_ok, "linear light fixture uses unshaded authored materials")
		_check(diffuser_is_white, "linear light fixture diffuser is neutral white")
	_check(table.find_child("Tabletop_Play_Surface", true, false) != null,
			"Cycles table retains its playing surface")
	var window_glass := hall.find_child("Hall_Window_Glass_LightmapReady", true, false) as MeshInstance3D
	_check(window_glass != null, "Cycles hall retains the window glazing")
	if window_glass != null:
		var window_material := window_glass.material_override as StandardMaterial3D
		_check(window_material != null
				and window_material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA
				and window_material.albedo_color.a <= 0.1,
				"hall window remains transparent over the daylight environment")
	_check(hall.find_child("Hall_DoubleDoor_ROOT", true, false) != null,
			"Cycles hall retains the authored double-door root")
	for side in ["Left", "Right"]:
		var leaf := hall.find_child("Door_%s_ContinuousLeaf" % side, true, false) as MeshInstance3D
		var pivot := hall.find_child("Door_%s_HingePivot" % side, true, false)
		_check(leaf != null and pivot != null and leaf.get_parent() == pivot,
				"Cycles %s door retains its hinge hierarchy" % side)
		_check(leaf != null and leaf.global_position.z > 5.0,
				"Cycles %s door stays on the authored positive-Z wall" % side)
	_check(hall.find_child("Hall_Doorway_Cutter", true, false) == null,
			"Cycles export excludes the construction cutter")

	_check_cycles_surfaces(hall, "cycles_hall", 4096)
	_check_cycles_surfaces(table, "cycles_table", 2048)
	_check_cycles_gi(arena, "before VR optimization")

	var net_materials: Dictionary = {}
	for mesh_name in ["Net_Vertical_Cords", "Net_Horizontal_Cords", "Net_Bottom_Band",
			"Net_Top_Tape", "Net_Side_Binding_Far", "Net_Side_Binding_Near"]:
		var mesh := table.find_child(mesh_name, true, false) as MeshInstance3D
		_check(mesh != null, "Cycles table retains deformable %s" % mesh_name)
		if mesh == null:
			continue
		var material := mesh.material_override as ShaderMaterial
		_check(mesh.layers == 2, "%s receives live lights before VR optimization" % mesh_name)
		_check(material != null and material.shader != null
				and material.shader.code.contains("void vertex()")
				and material.get_shader_parameter("disp_tex") is Texture2D,
				"%s uses the SoftNet displacement material" % mesh_name)
		net_materials[mesh] = material

	_check(preload("res://scripts/static_lighting_optimizer.gd").apply(arena),
			"Cycles VR static lighting optimization succeeds")
	_check_cycles_gi(arena, "after VR optimization")
	for mesh: MeshInstance3D in net_materials:
		_check(mesh.layers == 2 and mesh.material_override == net_materials[mesh],
				"VR optimization preserves %s live layer and deformation material" % mesh.name)
	_check_cycles_surfaces(hall, "cycles_hall", 4096)
	_check_cycles_surfaces(table, "cycles_table", 2048)

	var environment_node := arena.get_node_or_null("Environment/RoomEnvironment") as WorldEnvironment
	var environment: Environment = environment_node.environment if environment_node != null else null
	_check(environment != null, "Cycles environment exists")
	if environment != null:
		_check(environment.tonemap_mode == Environment.TONE_MAPPER_LINEAR
				and is_equal_approx(environment.tonemap_exposure, 1.0),
				"Cycles display atlas uses linear tonemapping at exposure 1")
		_check(not environment.adjustment_enabled and not environment.glow_enabled,
				"Cycles display atlas avoids extra color correction and glow")
		_check(environment.background_mode == Environment.BG_COLOR
				and environment.background_color.is_equal_approx(Color(1.0, 0.96414083, 0.93293536))
				and environment.ambient_light_source == Environment.AMBIENT_SOURCE_BG
				and is_equal_approx(environment.ambient_light_energy, 1.0),
				"Cycles dynamic surfaces use the daylight World background")
		_check(not environment.sdfgi_enabled and not environment.ssil_enabled
				and not environment.ssao_enabled,
				"Cycles arena avoids unsupported mobile screen-space GI")
	_check(arena.find_children("*", "ReflectionProbe", true, false).is_empty(),
			"Cycles arena does not introduce runtime reflection captures")
	var lighting := arena.get_node_or_null("Lighting") as Node3D
	_check(lighting != null and lighting.get_child_count() == 2,
			"Cycles arena keeps exactly two live lights")
	for light_name in ["WindowDaylight", "LinearFixture"]:
		var light := arena.get_node_or_null("Lighting/" + light_name) as Light3D
		_check(light is AreaLight3D and light.light_cull_mask == 2 and light.light_energy > 0.0,
				"%s remains an enabled area light for live layer 2" % light_name)
	var linear_light := arena.get_node_or_null("Lighting/LinearFixture") as AreaLight3D
	_check(linear_light != null and linear_light.light_color.is_equal_approx(Color(1.0, 1.0, 1.0)),
			"linear fixture live light is neutral white")
	for removed_name in ["CeilingFill", "TableSpot", "PlayerFill", "RoomFill"]:
		_check(arena.get_node_or_null("Lighting/" + removed_name) == null,
				"%s was removed from the live rig" % removed_name)

	arena.queue_free()
	await get_tree().process_frame


func _check_cycles_surfaces(wrapper: Node3D, atlas_name: String, min_resolution: int) -> void:
	var atlas_path := "res://assets/lightmaps/" + atlas_name + ".exr"
	var display_path := "res://assets/lightmaps/" + atlas_name + "_agx.png"
	var display_referred := ResourceLoader.exists(display_path) and (not ResourceLoader.exists(atlas_path) or not OS.get_cmdline_user_args().has("--linear-atlas"))
	var expected_path := display_path if display_referred else atlas_path
	_check(ResourceLoader.exists(expected_path), "%s atlas is importable" % atlas_name)
	var failures := PackedStringArray()
	var count := 0
	for mesh: MeshInstance3D in wrapper.find_children("*", "MeshInstance3D", true, false):
		if str(mesh.name).contains("Glass") or str(mesh.name).begins_with("Net_") \
				or str(mesh.name).begins_with("NetClamp_") \
				or str(mesh.name) == "Hall_Light_Linear_Fixture":
			continue
		count += 1
		if not _has_full_uv2(mesh.mesh):
			failures.append("%s lacks complete UV2" % mesh.name)
		if mesh.gi_mode != GeometryInstance3D.GI_MODE_DISABLED or mesh.layers != 1:
			failures.append("%s must be GI-disabled on layer 1" % mesh.name)
		var material := _cycles_surface_material(mesh)
		if material == null or material.shader == null:
			failures.append("%s lacks the Cycles shader" % mesh.name)
			continue
		# The two-sided culling variant is a runtime Shader clone without a
		# resource path; validate its code rather than its source path.
		if not material.shader.code.contains("unshaded") or not material.shader.code.contains("UV2"):
			failures.append("%s must use the unshaded Cycles UV2 shader" % mesh.name)
		var atlas := material.get_shader_parameter("radiance_atlas") as Texture2D
		if atlas == null or atlas.resource_path != expected_path:
			failures.append("%s is bound to the wrong atlas" % mesh.name)
		elif atlas.get_width() < min_resolution or atlas.get_height() < min_resolution:
			failures.append("%s atlas has insufficient resolution" % mesh.name)
	_check(count > 0 and failures.is_empty(),
			"%s static surfaces retain complete UV2, Cycles radiance materials and matching atlas (%d meshes)" % [atlas_name, count],
			"; ".join(failures))


func _check_cycles_gi(arena: Node3D, stage: String) -> void:
	var active_lightmaps := PackedStringArray()
	for lightmap: LightmapGI in arena.find_children("*", "LightmapGI", true, false):
		if lightmap.light_data != null:
			active_lightmaps.append(str(lightmap.get_path()))
	_check(active_lightmaps.is_empty(), "Cycles atlas has no old LightmapGI multiplication " + stage,
			", ".join(active_lightmaps))
	_check(arena.find_child("HallLightmapGI", true, false) == null
			and arena.find_child("TableLightmapGI", true, false) == null,
			"Cycles path avoids legacy hall/table GI replacements " + stage)


func _test_hall_model() -> void:
	var arena := ARENA.instantiate() as Node3D
	add_child(arena)
	await get_tree().process_frame
	await get_tree().physics_frame

	var hall := arena.get_node_or_null("Room/HallModel")
	var visual := arena.get_node_or_null("Room/HallModel/HallVisual")
	_check(hall != null and visual != null, "arena contains the lightmap-ready hall GLB")

	var static_mesh := visual.find_child("Hall_Static_Lightmapped", true, false) as MeshInstance3D
	_check(static_mesh != null, "merged static hall mesh is present")
	if static_mesh != null:
		var size := _world_aabb_size(static_mesh)
		_check(absf(size.x - 12.24) < 0.1 and absf(size.z - 10.24) < 0.1,
				"hall keeps its authored 12 x 10 m orientation", "size=%s" % str(size))
		_check(static_mesh.gi_mode == GeometryInstance3D.GI_MODE_STATIC,
				"merged hall geometry is marked GI Static")
		_check(_has_full_uv2(static_mesh.mesh),
				"merged hall geometry carries a complete LightmapUV set")

	var wall_finish := visual.get_node_or_null("WindowWallFinish") as MeshInstance3D
	_check(wall_finish != null, "window wall has a smooth finish overlay")
	if wall_finish != null:
		var finish_size := _world_aabb_size(wall_finish)
		_check(absf(finish_size.x - 12.24) < 0.1 and absf(finish_size.y - 3.4) < 0.1,
				"window wall finish covers the full wall",
				"size=%s" % str(finish_size))
		_check(wall_finish.material_override is ShaderMaterial,
				"window wall finish uses a smooth gradient shader")

	for disabled_name in ["Hall_Window_Glass_LightmapReady",
			"Hall_Exterior_Landscape_LightmapReady",
			"Hall_Exterior_Ground_LightmapReady"]:
		var mesh := visual.find_child(disabled_name, true, false) as MeshInstance3D
		_check(mesh != null and mesh.gi_mode == GeometryInstance3D.GI_MODE_DISABLED,
				"%s is excluded from GI" % disabled_name)
		_check(mesh != null and mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
				"%s does not cast baked shadows" % disabled_name)

	var doors := visual.find_child("Hall_DoubleDoor_ROOT", true, false) as Node3D
	_check(doors != null, "updated hall includes the authored double doors")
	for side in ["Left", "Right"]:
		var leaf := visual.find_child("Door_%s_ContinuousLeaf" % side, true, false) as MeshInstance3D
		_check(leaf != null and _has_full_uv2(leaf.mesh),
				"%s door leaf retains its lightmap UVs" % side)
		_check(leaf != null and leaf.gi_mode == GeometryInstance3D.GI_MODE_STATIC,
				"%s door leaf participates in the new hall bake" % side)
		var pivot := visual.find_child("Door_%s_HingePivot" % side, true, false)
		_check(leaf != null and leaf.get_parent() == pivot,
				"%s door retains its authored hinge hierarchy" % side)
		_check(leaf != null and leaf.global_position.z > 5.0,
				"%s door stays on the authored positive-Z wall opposite the window" % side)
		var glass := visual.find_child("Door_%s_VisionGlass" % side, true, false) as MeshInstance3D
		_check(glass != null and glass.gi_mode == GeometryInstance3D.GI_MODE_DISABLED
				and glass.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
				"%s door glazing does not block baked lighting" % side)
		if glass != null:
			var door_glass_material := glass.material_override as StandardMaterial3D
			_check(door_glass_material != null
					and door_glass_material.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA
					and door_glass_material.albedo_color.a <= 0.15,
					"%s door vision glass remains transparent" % side)
	_check(visual.find_child("Hall_Doorway_Cutter", true, false) == null,
			"construction cutter is excluded from the game environment")
	_check(visual.find_child("Door_Left_Closer_Blockout", true, false) == null,
			"backup closer geometry is excluded from the export")
	if wall_finish != null:
		var finish_bounds := wall_finish.global_transform * wall_finish.mesh.get_aabb()
		_check(finish_bounds.get_center().z < -4.9,
				"window finish remains on the negative-Z wall opposite the doors")

	var bench_frame := visual.find_child("Hall_Bench_Frame_Lightmapped", true, false) as MeshInstance3D
	_check(bench_frame != null and _has_full_uv2(bench_frame.mesh),
			"completed Blender bench frame imports with lightmap UVs")
	_check(bench_frame != null and bench_frame.gi_mode == GeometryInstance3D.GI_MODE_STATIC,
			"completed bench frame participates in static lighting")

	var tabletop := arena.find_child("Tabletop_Play_Surface", true, false) as MeshInstance3D
	_check(tabletop != null and tabletop.gi_mode == GeometryInstance3D.GI_MODE_DISABLED,
			"separate table stays out of the hall lightmap")
	_check(tabletop != null and tabletop.material_override is StandardMaterial3D,
			"table uses the matte tournament-blue surface override")
	if tabletop != null and tabletop.material_override is StandardMaterial3D:
		_check(tabletop.material_override.roughness >= 0.55,
				"table surface roughness suppresses mirror glare",
				"roughness=%.2f" % tabletop.material_override.roughness)

	arena.queue_free()
	await get_tree().process_frame


func _test_lightmap() -> void:
	var arena := ARENA.instantiate() as Node3D
	add_child(arena)
	await get_tree().process_frame

	var lightmap := arena.get_node_or_null("LightmapGI") as LightmapGI
	_check(lightmap != null, "arena contains a LightmapGI node")
	if lightmap == null:
		arena.queue_free()
		await get_tree().process_frame
		return

	_check(lightmap.quality >= LightmapGI.BAKE_QUALITY_HIGH,
			"lightmap uses medium-high or better quality", "quality=%d" % lightmap.quality)
	_check(lightmap.bounces == 3, "lightmap uses three indirect bounces")
	_check(lightmap.directional, "directional lightmap data is enabled")
	_check(lightmap.generate_probes_subdiv == LightmapGI.GENERATE_PROBES_DISABLED,
			"unused dynamic light probes are disabled")
	_check(lightmap.max_texture_size >= 4096,
			"lightmap allows a high-resolution atlas", "max=%d" % lightmap.max_texture_size)
	_check(lightmap.light_data != null, "baked LightmapGIData is assigned")
	if lightmap.light_data != null:
		var textures: Array = lightmap.light_data.get_lightmap_textures()
		_check(textures.size() > 0, "baked lightmap texture is present")
		if textures.size() > 0:
			var tex := textures[0] as TextureLayered
			_check(tex.get_width() >= 1024 and tex.get_height() >= 1024,
					"baked lightmap atlas has usable resolution",
					"%dx%d x%d layers" % [tex.get_width(), tex.get_height(), tex.get_layers()])
			_check(tex.get_layers() >= 4 and tex.get_layers() % 4 == 0,
					"directional bake stores four layers per atlas",
					"layers=%d" % tex.get_layers())
			_check(tex.get_layers() == 8 and tex.get_width() == tex.get_height(),
					"updated hall imports both directional atlases with the correct slices")
		_check(lightmap.light_data.get_user_count() >= 1,
				"baked lightmap is bound to static hall geometry",
				"users=%d" % lightmap.light_data.get_user_count())
		var bench_bound := false
		for index in range(lightmap.light_data.get_user_count()):
			if str(lightmap.light_data.get_user_path(index)).ends_with("Hall_Bench_Frame_Lightmapped"):
				bench_bound = true
		_check(bench_bound, "completed bench frame is bound to the refreshed lightmap")
		for side in ["Left", "Right"]:
			var bound := false
			for index in range(lightmap.light_data.get_user_count()):
				var path := str(lightmap.light_data.get_user_path(index))
				if path.ends_with("Door_%s_ContinuousLeaf" % side):
					bound = true
			_check(bound, "%s door leaf is bound to the refreshed lightmap" % side)

	arena.queue_free()
	await get_tree().process_frame


func _test_lighting() -> void:
	var arena := ARENA.instantiate() as Node3D
	add_child(arena)
	await get_tree().process_frame

	var world_environment := arena.get_node_or_null("Environment/RoomEnvironment") as WorldEnvironment
	var environment := world_environment.environment if world_environment != null else null
	_check(environment != null and environment.background_mode == Environment.BG_SKY,
			"environment background is Sky")
	_check(environment != null and environment.ambient_light_source == Environment.AMBIENT_SOURCE_SKY,
			"ambient light comes from the sky")
	_check(environment != null and environment.reflected_light_source == Environment.REFLECTION_SOURCE_SKY,
			"reflected light comes from the sky")
	var exposure_detail := "missing environment"
	if environment != null:
		exposure_detail = "exposure=%.2f sky=%.2f" % [
			environment.tonemap_exposure, environment.background_energy_multiplier]
	_check(environment != null and environment.tonemap_exposure > 0.0
			and environment.tonemap_exposure <= 1.3
			and environment.background_energy_multiplier <= 0.65,
			"daylight exposure retains indoor highlight headroom", exposure_detail)
	_check(environment != null and not environment.sdfgi_enabled
			and not environment.ssil_enabled and not environment.ssao_enabled,
			"mobile renderer avoids SDFGI, SSIL and SSAO")

	_check(arena.find_children("*", "ReflectionProbe", true, false).is_empty(),
			"arena uses offline reflections without runtime cubemap capture")
	var table := arena.get_node("Table/TableModel")
	for side in ["Near", "Far"]:
		for hardware_name in ["Net_Post_%s" % side, "NetClamp_%s_Body" % side]:
			var hardware := table.find_child(hardware_name, true, false) as MeshInstance3D
			var material := hardware.get_active_material(0) as ShaderMaterial if hardware != null else null
			_check(material != null, "%s uses the static silver reflection shader" % hardware_name)
			if material != null:
				var cubemap := material.get_shader_parameter("hall_reflection") as Cubemap
				_check(cubemap != null and cubemap.resource_path == "res://assets/reflections/hall_static.res"
						and cubemap.get_layers() == 6 and cubemap.get_width() >= 512
						and cubemap.has_mipmaps(),
						"%s reads the saved six-face reflection with mipmaps" % hardware_name)

	var lighting := arena.get_node_or_null("Lighting") as Node3D
	_check(lighting != null and lighting.get_child_count() == 2,
			"lighting rig contains exactly two live lights")
	var area_lights := 0
	if lighting != null:
		for child in lighting.get_children():
			if child is AreaLight3D and child.light_energy > 0.0:
				area_lights += 1
	_check(area_lights == 2, "both live lights are enabled area lights",
			"area_lights=%d" % area_lights)

	arena.queue_free()
	await get_tree().process_frame
