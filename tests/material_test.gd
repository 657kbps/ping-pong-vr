extends SceneTree

# Exercise the real imported resources and both arena entry points.
# godot --headless --xr-mode off --path . --script res://tests/material_test.gd
const ARENA := preload("res://scenes/arena.tscn")
var failures := 0
var checks := 0

func _initialize() -> void:
	call_deferred("_run")

func _check(condition: bool, message: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		printerr("FAIL: ", message)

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
		var material := top.material_override as ShaderMaterial if top != null else null
		_check(material != null, "Saved and generated tables apply the local Cycles material")
		if material == null:
			continue
		table_materials.append(material)
		_check(material.get_shader_parameter("radiance_atlas") is Texture2D,
				"Tabletop retains its baked radiance atlas")
		_check(float(material.get_shader_parameter("table_sheen")) > 0.0,
				"Tabletop retains a local grazing reflection")
		var hall := arena.find_child("Hall_Static_Lightmapped", true, false) as MeshInstance3D
		var hall_material := hall.material_override as ShaderMaterial if hall != null else null
		var hall_sheen: Variant = hall_material.get_shader_parameter("table_sheen") if hall_material != null else null
		_check(hall_material != null and hall_material != material
				and (hall_sheen == null or is_zero_approx(float(hall_sheen))),
				"Table reflection tuning does not spread to the hall atlas material")
	if table_materials.size() == 2:
		_check(table_materials[0].shader.code == table_materials[1].shader.code
				and table_materials[0].get_shader_parameter("table_sheen") == table_materials[1].get_shader_parameter("table_sheen"),
				"Saved and generated scenes use the same tabletop reflection")

	var first := Paddle.new()
	var second := Paddle.new()
	root.add_child(first)
	root.add_child(second)
	first.freeze = true
	second.freeze = true
	var first_mesh := first._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	var second_mesh := second._visual_root.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	var imported := Paddle.PADDLE_MODEL.instantiate()
	var imported_mesh := imported.find_child(Paddle.PADDLE_MODEL_MESH, true, false) as MeshInstance3D
	_check(first_mesh.mesh != second_mesh.mesh, "Paddles retain independent runtime meshes")
	for surface in range(first_mesh.mesh.get_surface_count()):
		var material := first_mesh.mesh.surface_get_material(surface) as StandardMaterial3D
		var other := second_mesh.mesh.surface_get_material(surface) as StandardMaterial3D
		var source := imported_mesh.mesh.surface_get_material(surface) as StandardMaterial3D
		_check(material != other and material != source, "Runtime materials never mutate the imported asset or another paddle")
		_check(material.albedo_color == source.albedo_color
				and material.albedo_texture == source.albedo_texture
				and material.normal_texture == source.normal_texture,
				"Highlight tuning preserves imported surface colours and wood textures")
		if surface in [Paddle.FRONT_RUBBER_SURFACE, Paddle.BACK_RUBBER_SURFACE]:
			_check(material.roughness >= 0.85 and material.metallic_specular <= 0.15,
					"Both rubber faces have broad, restrained highlights")
		elif material.resource_name == "Handle_Wood":
			_check(material.roughness >= 0.6 and material.metallic_specular <= 0.20001,
					"Textured wood handle avoids a polished glare")
		else:
			_check(is_equal_approx(material.roughness, source.roughness)
					and is_equal_approx(material.metallic_specular, source.metallic_specular),
					"Other paddle surfaces retain their authored highlight response")
	var untouched_emission := second.front_material.emission_energy_multiplier
	first.flash()
	await process_frame
	_check(is_equal_approx(second.front_material.emission_energy_multiplier, untouched_emission),
			"A hit flash remains isolated to its paddle")
	imported.free()
	first.free()
	second.free()
	saved.free()
	generated.free()
	print("MATERIAL TEST RESULT: %d checks, %d failures" % [checks, failures])
	quit(1 if failures > 0 else 0)
