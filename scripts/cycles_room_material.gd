@tool
extends RefCounted

const SHADER := preload("res://assets/shaders/cycles_room.gdshader")
const DISPLAY_SHADER := preload("res://assets/shaders/cycles_room_display.gdshader")
const DISPLAY_BASE_SHADER := preload("res://assets/shaders/cycles_room_display_base.gdshader")
const CULLING := preload("res://scripts/static_mesh_culling.gd")
const TABLETOP_LINE_SIZE := Vector2(2.7356, 1.5206)
# ITTF table markings: 20 mm edge/side lines and a 3 mm centre line.
const TABLETOP_BORDER_WIDTH := 0.020
const TABLETOP_CENTER_WIDTH := 0.003
# Display-referred tournament blue sampled from the AgX table atlas. Keep this
# as a Color (not Vector3): with the shader's `source_color` hint Godot converts
# it to linear for the Mobile renderer and leaves it in display space for the
# Compatibility renderer used on PICO, so both paths match the baked atlas.
const TABLETOP_SURFACE_COLOR := Color(0.082, 0.349, 0.545)
const TABLETOP_LINE_COLOR := Color(0.79, 0.76, 0.74)
# Subtle grazing reflection of the ceiling/daylight. The shader applies a
# fourth-power falloff, so this only appears near the far edges of the table.
const TABLETOP_SHEEN := 0.15
static var _double_sided_shaders: Dictionary = {}

static func is_baked_material(material: Material) -> bool:
	return material is ShaderMaterial and bool(material.get_meta("cycles_radiance", false))

static func _two_sided_shader(source: Shader) -> Shader:
	if not _double_sided_shaders.has(source):
		var shader := Shader.new()
		shader.code = source.code.replace("cull_back", "cull_disabled")
		_double_sided_shaders[source] = shader
	return _double_sided_shaders[source]

static func apply_meshes(wrapper: Node3D, atlas_path: String) -> bool:
	if not ResourceLoader.exists(atlas_path):
		return false
	var display_path := atlas_path if atlas_path.ends_with("_agx.png") else atlas_path.get_basename() + "_agx.png"
	var display_referred := ResourceLoader.exists(display_path) and (atlas_path.ends_with("_agx.png") or not OS.get_cmdline_user_args().has("--linear-atlas"))
	var atlas := load(display_path if display_referred else atlas_path) as Texture2D
	if atlas == null:
		return false
	var baked := ShaderMaterial.new()
	baked.resource_name = "Cycles_Static_Radiance"
	baked.set_meta("cycles_radiance", true)
	if display_referred:
		baked.shader = DISPLAY_BASE_SHADER
	else:
		baked.shader = SHADER
	baked.set_shader_parameter("radiance_atlas", atlas)
	var two_sided := baked.duplicate() as ShaderMaterial
	two_sided.shader = _two_sided_shader(baked.shader)
	for child in wrapper.find_children("*", "MeshInstance3D", true, false):
		var mesh := child as MeshInstance3D
		if mesh.mesh == null:
			continue
		mesh.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if str(mesh.name).begins_with("Net_"):
			mesh.layers = 2
			continue
		if str(mesh.name).contains("Glass"):
			if str(mesh.name).contains("Window_Glass"):
				# The hall window is a 6% tinted transparent sheet in Blender.
				# Keep it transparent so the WorldEnvironment daylight colour is
				# visible through the opening instead of an opaque grey panel.
				var window_glass := StandardMaterial3D.new()
				window_glass.resource_name = "Cycles_Clear_Window_Glass"
				window_glass.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				window_glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				window_glass.albedo_color = Color(0.776, 0.871, 0.880, 0.06)
				window_glass.cull_mode = BaseMaterial3D.CULL_DISABLED
				mesh.material_override = window_glass
				mesh.layers = 2
				continue
			var glass := StandardMaterial3D.new()
			glass.resource_name = "Cycles_Clear_Door_Glass"
			glass.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			glass.albedo_color = Color(0.80, 0.90, 0.93, 0.10)
			glass.cull_mode = BaseMaterial3D.CULL_DISABLED
			mesh.material_override = glass
			mesh.layers = 2
			continue
		if str(mesh.name) == "Hall_Light_Linear_Fixture":
			# The new linear fixture is an emissive prop. Its tiny UV island is
			# intentionally outside the shared hall atlas layout, so reproduce
			# the Blender fixture materials directly instead of sampling black.
			_apply_linear_fixture(mesh)
			continue
		# Authored mesh names and hierarchy remain intact, including hinges and
		# the net parts used by the cloth simulation.
		var cull_back := CULLING.can_cull_back(mesh.mesh)
		var selected := baked if cull_back else two_sided
		if display_referred and str(mesh.name).contains("Tabletop_Play_Surface"):
			_apply_tabletop_display(mesh, selected, cull_back)
		else:
			mesh.material_override = selected
		mesh.layers = 1
	return true


static func _apply_tabletop_display(mesh: MeshInstance3D, source: ShaderMaterial, cull_back: bool) -> void:
	# Keep the authored two-material layout: the blue shell and the thin
	# top-face line surface need different runtime uniforms. Using surface
	# overrides avoids running the line branch on the tabletop side walls.
	mesh.material_override = null
	var shader := DISPLAY_SHADER if cull_back else _two_sided_shader(DISPLAY_SHADER)
	var display_pipeline := RenderingServer.get_current_rendering_method() == "gl_compatibility"
	var line_surfaces := 0
	for surface in range(mesh.mesh.get_surface_count()):
		var authored := mesh.mesh.surface_get_material(surface)
		var lines := authored != null and authored.resource_name == "Tabletop_Lines_Texture"
		if lines:
			line_surfaces += 1
		var material := source.duplicate() as ShaderMaterial
		material.resource_name = "Cycles_Tabletop_Lines" if lines else "Cycles_Tabletop_Surface"
		material.shader = shader
		material.set_meta("cycles_radiance", true)
		material.set_shader_parameter("table_sheen", TABLETOP_SHEEN)
		material.set_shader_parameter("tabletop_lines", lines)
		material.set_shader_parameter("tabletop_size", TABLETOP_LINE_SIZE)
		material.set_shader_parameter("tabletop_border_width", TABLETOP_BORDER_WIDTH)
		material.set_shader_parameter("tabletop_center_width", TABLETOP_CENTER_WIDTH)
		material.set_shader_parameter("tabletop_line_color", TABLETOP_LINE_COLOR)
		material.set_shader_parameter("surface_color", TABLETOP_SURFACE_COLOR)
		material.set_shader_parameter("display_pipeline", display_pipeline)
		# The baked line surface contains a low-resolution copy of the white
		# border; use the same display-referred shell colour as its base and let
		# the procedural mask above provide the only line detail.
		material.set_shader_parameter("use_surface_color", true)
		mesh.set_surface_override_material(surface, material)
	if line_surfaces == 0:
		push_warning("Tabletop: no Tabletop_Lines_Texture surface found; white lines are disabled")


static func _apply_linear_fixture(mesh: MeshInstance3D) -> void:
	mesh.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mesh.material_override = null
	mesh.layers = 1
	for surface in range(mesh.mesh.get_surface_count()):
		var source := mesh.mesh.surface_get_material(surface)
		var material := StandardMaterial3D.new()
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		if source != null and source.resource_name == "Hall_LightFixture_Diffuser":
			material.resource_name = "Cycles_LinearFixture_Diffuser"
			# Unshaded materials on the Mobile renderer output their albedo
			# directly. Keep the diffuser neutral white to match the source
			# fixture; the AgX-baked wall glow remains in the hall atlas.
			material.albedo_color = Color(1.0, 1.0, 1.0)
			material.emission_enabled = false
		else:
			material.resource_name = "Cycles_LinearFixture_Frame"
			material.albedo_color = Color(0.02, 0.024, 0.03)
		mesh.set_surface_override_material(surface, material)
