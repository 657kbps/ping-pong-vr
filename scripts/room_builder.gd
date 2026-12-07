class_name RoomBuilder
extends RefCounted

# The hall GLB is authored in metres with its origin at the centre of the
# floor and its window wall on local -Z.  Keep that authored orientation: the
# player stands at -X and looks along +X, across the long 12 m dimension, with
# the window and bench along the left-hand wall.
const HALL_MODEL := preload("res://assets/models/ping_pong_hall_environment_lightmap_ready.glb")
const TABLE_MODEL := preload("res://assets/models/ping_pong_table.glb")
const HALL_MODEL_SCRIPT := preload("res://scripts/hall_model.gd")
const TABLE_MODEL_SCRIPT := preload("res://scripts/table_model.gd")
const SOFT_NET_SCRIPT := preload("res://scripts/soft_net.gd")


static func build(root: Node3D) -> void:
	_build_environment(_section(root, "Environment"))
	_build_hall(_section(root, "Room"))
	_build_table(_section(root, "Table"))
	_build_lighting(_section(root, "Lighting"))


static func build_table_only(root: Node3D) -> void:
	_build_table(_section(root, "Table"))


static func _section(root: Node3D, section_name: String) -> Node3D:
	var section := Node3D.new()
	section.name = section_name
	root.add_child(section)
	return section


static func _build_environment(root: Node3D) -> void:
	var world_environment := WorldEnvironment.new()
	world_environment.name = "RoomEnvironment"
	var environment := Environment.new()
	# A procedural sky gives the chrome net hardware something bright to
	# reflect while also providing a soft blue backdrop through the window.
	var sky_material := ProceduralSkyMaterial.new()
	sky_material.sky_top_color = Color(0.58, 0.66, 0.74)
	sky_material.sky_horizon_color = Color(0.82, 0.84, 0.85)
	sky_material.ground_bottom_color = Color(0.34, 0.31, 0.27)
	sky_material.ground_horizon_color = Color(0.61, 0.57, 0.51)
	sky_material.sun_angle_max = 24.0
	var sky := Sky.new()
	sky.sky_material = sky_material
	environment.sky = sky
	environment.background_mode = Environment.BG_SKY
	environment.background_energy_multiplier = 0.50
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_color = Color(0.95, 0.94, 0.92)
	environment.ambient_light_energy = 1.0
	environment.ambient_light_sky_contribution = 1.0
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	# AgX keeps the window highlights from clipping while lifting dark contact
	# areas; the reference Blender render uses AgX with medium-high contrast.
	environment.tonemap_mode = Environment.TONE_MAPPER_AGX
	environment.tonemap_exposure = 1.25
	environment.tonemap_white = 6.0
	# The reference is diffuse daylight; a bloom halo makes the window and
	# painted table look self-illuminated.
	environment.glow_enabled = false
	environment.adjustment_enabled = true
	environment.adjustment_brightness = 1.0
	environment.adjustment_contrast = 1.0
	environment.adjustment_saturation = 1.0
	if ResourceLoader.exists("res://assets/lightmaps/cycles_hall_agx.png"):
		# The static surfaces already carry the full Cycles radiance atlas. The
		# daylight background is only visible through the clear window and
		# supplies the ambient/reflection colour for the moving ball and net.
		environment.sky = null
		environment.background_mode = Environment.BG_COLOR
		environment.background_color = Color(1.0, 0.96414083, 0.93293536)
		environment.background_energy_multiplier = 1.0
		environment.ambient_light_source = Environment.AMBIENT_SOURCE_BG
		environment.ambient_light_color = Color(1.0, 0.96414083, 0.93293536)
		environment.ambient_light_energy = 1.0
		environment.ambient_light_sky_contribution = 1.0
		environment.reflected_light_source = Environment.REFLECTION_SOURCE_BG
		environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		environment.tonemap_exposure = 1.0
		environment.adjustment_enabled = false
	environment.fog_enabled = false
	world_environment.environment = environment
	root.add_child(world_environment)

	# Net hardware samples assets/reflections/hall_static.res in its material.
	# Rebuild that offline capture with tools/bake_net_reflection.gd when the
	# room changes. No reflection probe is created at scene load or per frame.


static func _build_hall(root: Node3D) -> void:
	var wrapper := Node3D.new()
	wrapper.name = "HallModel"
	wrapper.set_script(HALL_MODEL_SCRIPT)
	var hall := HALL_MODEL.instantiate()
	hall.name = "HallVisual"
	wrapper.add_child(hall)
	root.add_child(wrapper)

	# A single robust floor collider matches the hall floor at y = 0.  The
	# visual floor is part of the GLB; walls remain visual-only because the
	# match rules already reclaim balls that leave the play area.
	_add_static_box(root, Vector3(12.0, 0.08, 10.0), Vector3(0.0, -0.04, 0.0),
			"floor", 32, 0.55, 0.40)


static func _build_table(root: Node3D) -> void:
	# The detailed GLB is authored 1:1 in metres with its origin at the floor
	# centre, exactly like the arena's arena-space table frame.  The wrapper
	# carries the runtime surface-material tuning through the arena bake.
	var wrapper := Node3D.new()
	wrapper.name = "TableModel"
	wrapper.set_script(TABLE_MODEL_SCRIPT)
	var model := TABLE_MODEL.instantiate()
	model.name = "TableVisual"
	wrapper.add_child(model)
	root.add_child(wrapper)

	# The playing surface remains a simple, robust box collision. The GLB's
	# visual top is 2.74 x 1.525 m at y = 0.76 m.
	_add_static_box(root, Vector3(GameConstants.TABLE_LENGTH, GameConstants.TABLE_THICKNESS, GameConstants.TABLE_WIDTH),
			Vector3(0.0, GameConstants.TABLE_TOP - GameConstants.TABLE_THICKNESS * 0.5, 0.0),
			"table", 8, GameConstants.TABLE_RESTITUTION, GameConstants.TABLE_FRICTION)

	# Chrome net posts are rigid; the net cloth between them is simulated by
	# SoftNet and deforms against both the ball and the paddles.
	for z_position in [-0.9, 0.9]:
		_add_static_cylinder(root, 0.016, 0.195,
				Vector3(0.0, GameConstants.TABLE_TOP + 0.084, float(z_position)),
				"net", 16, 0.20, 0.65)

	var soft_net := SOFT_NET_SCRIPT.new()
	soft_net.name = "SoftNet"
	root.add_child(soft_net)

	# The detailed table stays outside the hall atlas. Simple shadow-only
	# geometry lets it occlude baked daylight on the mat without lightmapping
	# every imported frame part or the deforming net.
	var shadow_rig := Node3D.new()
	shadow_rig.name = "TableShadowCasters"
	root.add_child(shadow_rig)
	_add_baked_shadow_box(shadow_rig, "Top", Vector3(2.74, 0.05, 1.525),
			Vector3(0.0, 0.735, 0.0))
	for x in [-1.0, 1.0]:
		for z in [-0.60, 0.60]:
			_add_baked_shadow_box(shadow_rig, "Leg_%s_%s" % [str(x), str(z)], Vector3(0.06, 0.70, 0.06),
					Vector3(x, 0.35, z))


static func _add_baked_shadow_box(parent: Node3D, node_name: String,
		size: Vector3, at: Vector3) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.add_uv2 = true
	var shadow := MeshInstance3D.new()
	shadow.name = node_name
	shadow.mesh = mesh
	shadow.position = at
	shadow.gi_mode = GeometryInstance3D.GI_MODE_STATIC
	shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	parent.add_child(shadow)


static func _build_lighting(root: Node3D) -> void:
	# Only two live area lights remain: the daylight source outside the window
	# and the linear fixture above the double doors. The static room radiance
	# is already in the Cycles atlas; these lights keep the moving ball,
	# paddles and net readable without the old five-light rig.
	var window_light := AreaLight3D.new()
	window_light.name = "WindowDaylight"
	window_light.position = Vector3(0.0, 2.0, -6.25)
	window_light.light_color = Color(0.94, 0.97, 1.0)
	window_light.light_energy = 4.0
	window_light.light_specular = 0.15
	window_light.area_size = Vector2(6.0, 2.0)
	window_light.area_range = 18.0
	window_light.area_attenuation = 1.0
	window_light.area_normalize_energy = true
	window_light.shadow_enabled = false
	window_light.light_bake_mode = Light3D.BAKE_DYNAMIC
	root.add_child(window_light)
	window_light.look_at_from_position(window_light.position, Vector3(0.0, 0.9, 0.0), Vector3.UP)

	var linear_light := AreaLight3D.new()
	linear_light.name = "LinearFixture"
	linear_light.position = Vector3(0.0, 2.8877, 4.90)
	linear_light.light_color = Color(1.0, 1.0, 1.0)
	linear_light.light_energy = 1.2
	linear_light.light_specular = 0.10
	linear_light.area_size = Vector2(3.5, 0.5)
	linear_light.area_range = 8.0
	linear_light.area_attenuation = 1.0
	linear_light.area_normalize_energy = true
	linear_light.shadow_enabled = false
	linear_light.light_bake_mode = Light3D.BAKE_DYNAMIC
	root.add_child(linear_light)
	linear_light.look_at_from_position(linear_light.position, Vector3(0.0, 0.4, 4.2), Vector3.UP)


static func _add_static_box(parent: Node3D, size: Vector3, local_position: Vector3,
		group: String, layer: int, bounce: float, friction: float) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = group.capitalize() + "Collision"
	# Persistent so the groups survive baking to arena.tscn. The ball uses
	# them to distinguish table, net and floor contacts.
	body.add_to_group(group, true)
	body.collision_layer = layer
	body.collision_mask = 0
	body.position = local_position

	var shape := BoxShape3D.new()
	shape.size = size
	var collision := CollisionShape3D.new()
	collision.shape = shape
	body.add_child(collision)

	var material := PhysicsMaterial.new()
	material.bounce = bounce
	material.friction = friction
	body.physics_material_override = material
	parent.add_child(body)
	return body


static func _add_static_cylinder(parent: Node3D, radius: float, height: float,
		local_position: Vector3, group: String, layer: int, bounce: float,
		friction: float) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = group.capitalize() + "PostCollision"
	body.add_to_group(group, true)
	body.collision_layer = layer
	body.collision_mask = 0
	body.position = local_position

	var shape := CylinderShape3D.new()
	shape.radius = radius
	shape.height = height
	var collision := CollisionShape3D.new()
	collision.shape = shape
	body.add_child(collision)

	var material := PhysicsMaterial.new()
	material.bounce = bounce
	material.friction = friction
	body.physics_material_override = material
	parent.add_child(body)
	return body
