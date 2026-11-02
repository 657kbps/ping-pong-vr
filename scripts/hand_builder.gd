class_name HandBuilder
extends RefCounted

# Hands are deliberately simple, glove-like meshes.  No controller shells or
# arms are drawn: the player and the opponent are represented only by two
# hands, with the paddle physically held in the dominant hand.  Rounded
# capsules give the fingers a readable silhouette from inside a headset while
# keeping the vertex count low enough for standalone 90 Hz rendering.

static func build_open_hand(accent: Color, side: float = 1.0,
		glove_color: Color = Color(0.64, 0.47, 0.38)) -> Node3D:
	var root := Node3D.new()
	root.name = "OpenHand"

	var glove := _material(glove_color, 0.56, 0.0)
	var accent_material := _material(accent, 0.4, 0.1, accent * 0.65)

	_sphere(root, Vector3(0.039, 0.013, 0.049), Vector3(0.0, -0.008, -0.058), glove)
	for i in range(4):
		var x := -0.027 + float(i) * 0.018
		_capsule(root, 0.0063, 0.060, Vector3(x, 0.002, -0.117),
				Vector3(PI * 0.5 + 0.08, 0.0, 0.0), glove)
		_sphere(root, Vector3(0.0072, 0.0072, 0.0072), Vector3(x, 0.005, -0.084), glove)
	_capsule(root, 0.0075, 0.058, Vector3(0.045 * side, -0.008, -0.075),
			Vector3(PI * 0.5, -0.48 * side, 0.0), glove)
	_cylinder(root, 0.034, 0.010, Vector3(0.0, -0.005, -0.010), accent_material,
			Vector3(PI * 0.5, 0.0, 0.0))

	var palm_anchor := Marker3D.new()
	palm_anchor.name = "PalmAnchor"
	palm_anchor.position = Vector3(0.0, 0.026, -0.070)
	root.add_child(palm_anchor)

	return root


static func build_grip_hand(accent: Color, side: float = 1.0,
		glove_color: Color = Color(0.64, 0.47, 0.38)) -> Node3D:
	var root := Node3D.new()
	root.name = "GripHand"

	var glove := _material(glove_color, 0.56, 0.0)
	var accent_material := _material(accent, 0.4, 0.1, accent * 0.65)

	# Model in PADDLE space: the handle runs along +Y, centred at y=40 mm.
	# Four fingers stack along the handle and curl around it. The palm sits
	# behind the wood, rather than filling the handle with a solid fist.
	_sphere(root, Vector3(0.022, 0.037, 0.014), Vector3(-0.014 * side, 0.038, -0.026), glove)
	for i in range(4):
		var y := 0.012 + float(i) * 0.017
		_capsule(root, 0.007, 0.034, Vector3(-0.026 * side, y, -0.003),
				Vector3(PI * 0.5, 0.0, 0.0), glove)
		_capsule(root, 0.007, 0.035, Vector3(-0.005 * side, y, 0.019),
				Vector3(0.0, 0.0, PI * 0.5), glove)
		_capsule(root, 0.0065, 0.024, Vector3(0.016 * side, y, 0.010),
				Vector3(PI * 0.5, 0.0, 0.0), glove)
	_capsule(root, 0.008, 0.043, Vector3(0.027 * side, 0.060, -0.008),
			Vector3(0.0, 0.0, -0.35 * side), glove)
	_cylinder(root, 0.025, 0.012, Vector3(-0.014 * side, -0.012, -0.024), accent_material)

	var grip_anchor := Marker3D.new()
	grip_anchor.name = "GripCenter"
	grip_anchor.position = Vector3(0.0, 0.040, 0.0)
	root.add_child(grip_anchor)
	var palm_anchor := Marker3D.new()
	palm_anchor.name = "PalmCenter"
	palm_anchor.position = Vector3(-0.014 * side, 0.038, -0.026)
	root.add_child(palm_anchor)

	return root


static func _sphere(parent: Node3D, size: Vector3, local_position: Vector3,
		material: StandardMaterial3D) -> void:
	var mesh := SphereMesh.new()
	mesh.radius = 1.0
	mesh.height = 2.0
	mesh.radial_segments = 20
	mesh.rings = 10
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = local_position
	instance.scale = size
	parent.add_child(instance)


static func _capsule(parent: Node3D, radius: float, height: float, local_position: Vector3,
		rotation: Vector3, material: StandardMaterial3D) -> void:
	var mesh := CapsuleMesh.new()
	mesh.radius = radius
	mesh.height = maxf(height, radius * 2.0)
	mesh.radial_segments = 12
	mesh.rings = 3
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = local_position
	instance.rotation = rotation
	parent.add_child(instance)


static func _cylinder(parent: Node3D, radius: float, height: float, local_position: Vector3,
		material: StandardMaterial3D, rotation: Vector3 = Vector3.ZERO) -> void:
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = 18
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.position = local_position
	instance.rotation = rotation
	parent.add_child(instance)


static func _material(color: Color, roughness: float, metallic: float,
		emission: Color = Color.BLACK) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	material.metallic = metallic
	if emission != Color.BLACK:
		material.emission_enabled = true
		material.emission = emission
		material.emission_energy_multiplier = 0.45
	return material
