class_name ImpactFX
extends Node3D

var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()


func table_ripple(world_position: Vector3, impact_speed: float) -> void:
	var strength := clampf(impact_speed / 6.0, 0.35, 1.6)
	var flash_color := Color(0.55, 0.88, 1.0, 0.38)
	_spawn_disc(Vector3(world_position.x, GameConstants.TABLE_TOP + 0.003, world_position.z),
			flash_color, 0.025 * strength, 0.14 * strength, 0.24)
	if impact_speed > 4.5:
		_spawn_disc(Vector3(world_position.x, GameConstants.TABLE_TOP + 0.0025, world_position.z),
				Color(0.9, 0.97, 1.0, 0.24), 0.012, 0.07, 0.16)
	for _i in range(2):
		var direction := Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(0.3, 1.0), _rng.randf_range(-1.0, 1.0)).normalized()
		_spawn_spark(world_position, direction, Color(0.65, 0.92, 1.0, 0.7), 0.006, 0.16, 0.10)


func paddle_impact(world_position: Vector3, normal: Vector3, impact_speed: float, side: int) -> void:
	var color := Color(0.32, 0.9, 1.0, 0.8) if side == GameConstants.SIDE_PLAYER else Color(1.0, 0.62, 0.22, 0.8)
	var power := clampf(impact_speed / 12.0, 0.25, 1.4)
	_spawn_sphere(world_position + normal * 0.008, color, 0.012 + 0.010 * power, 0.075 + 0.04 * power, 0.16)
	for _i in range(3):
		var direction := (normal + Vector3(_rng.randf_range(-0.6, 0.6), _rng.randf_range(-0.2, 0.8), _rng.randf_range(-0.6, 0.6))).normalized()
		_spawn_spark(world_position, direction, color, 0.008, 0.22, _rng.randf_range(0.07, 0.17) * (0.7 + power))


func net_contact(world_position: Vector3, impact_speed: float) -> void:
	var strength := clampf(impact_speed / 8.0, 0.3, 1.0)
	_spawn_sphere(world_position, Color(0.7, 0.82, 0.95, 0.35), 0.025, 0.12 * strength, 0.24)
	for _i in range(4):
		var direction := Vector3(_rng.randf_range(-0.8, 0.8), _rng.randf_range(0.0, 0.7), _rng.randf_range(-0.8, 0.8)).normalized()
		_spawn_spark(world_position, direction, Color(0.6, 0.72, 0.86, 0.4), 0.007, 0.30, _rng.randf_range(0.06, 0.16))


func floor_puff(world_position: Vector3, impact_speed: float) -> void:
	var strength := clampf(impact_speed / 10.0, 0.2, 1.0)
	_spawn_disc(Vector3(world_position.x, 0.004, world_position.z), Color(0.48, 0.52, 0.58, 0.22),
			0.03 * strength, 0.18 * strength, 0.28)
	for _i in range(3):
		var direction := Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(0.2, 0.8), _rng.randf_range(-1.0, 1.0)).normalized()
		_spawn_spark(world_position, direction, Color(0.45, 0.48, 0.52, 0.25), 0.007, 0.36, _rng.randf_range(0.08, 0.20))


func _spawn_sphere(world_position: Vector3, color: Color, start_size: float, end_size: float,
		duration: float) -> void:
	var mesh := SphereMesh.new()
	mesh.radius = 1.0
	mesh.height = 2.0
	mesh.radial_segments = 12
	mesh.rings = 6
	var material := _make_material(color)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)
	instance.global_position = world_position
	instance.scale = Vector3.ONE * start_size
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(instance, "scale", Vector3.ONE * end_size, duration).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(material, "albedo_color", Color(color.r, color.g, color.b, 0.0), duration)
	tween.chain().tween_callback(Callable(instance, "queue_free"))


func _spawn_disc(world_position: Vector3, color: Color, start_size: float, end_size: float,
		duration: float) -> void:
	var mesh := CylinderMesh.new()
	mesh.top_radius = 1.0
	mesh.bottom_radius = 1.0
	mesh.height = 0.002
	mesh.radial_segments = 28
	mesh.rings = 1
	var material := _make_material(color)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)
	instance.global_position = world_position
	instance.scale = Vector3(start_size, 1.0, start_size)
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(instance, "scale", Vector3(end_size, 1.0, end_size), duration).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(material, "albedo_color", Color(color.r, color.g, color.b, 0.0), duration)
	tween.chain().tween_callback(Callable(instance, "queue_free"))


func _spawn_spark(world_position: Vector3, direction: Vector3, color: Color, size: float,
		duration: float, distance: float) -> void:
	var mesh := SphereMesh.new()
	mesh.radius = 1.0
	mesh.height = 2.0
	mesh.radial_segments = 8
	mesh.rings = 4
	var material := _make_material(color)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)
	instance.global_position = world_position
	instance.scale = Vector3.ONE * size
	var target := world_position + direction * distance + Vector3(0.0, 0.025, 0.0)
	var tween := create_tween()
	tween.set_parallel(true)
	tween.tween_property(instance, "global_position", target, duration).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(instance, "scale", Vector3.ONE * size * 0.25, duration)
	tween.tween_property(material, "albedo_color", Color(color.r, color.g, color.b, 0.0), duration)
	tween.chain().tween_callback(Callable(instance, "queue_free"))


func _make_material(color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.albedo_color = color
	material.emission_enabled = true
	material.emission = Color(color.r, color.g, color.b)
	material.emission_energy_multiplier = 1.6
	return material
