extends RefCounted

# Runtime-only optimization for the Cycles-baked interior. The hall and table
# use unshaded atlas materials; real-time lights are restricted to the moving
# ball, paddles, dynamic net and the few deliberately unbaked glass/exterior
# surfaces.

static func apply(arena: Node3D) -> bool:
	var hall_model := arena.get_node_or_null("Room/HallModel")
	var table_model := arena.get_node_or_null("Table/TableModel")
	for mesh: MeshInstance3D in arena.find_children("*", "MeshInstance3D", true, false):
		var static_surface: bool = (hall_model != null and hall_model.is_ancestor_of(mesh)) \
			or (table_model != null and table_model.is_ancestor_of(mesh))
		var deformable_net: bool = mesh.name in ["Net_Vertical_Cords", "Net_Horizontal_Cords",
			"Net_Bottom_Band", "Net_Top_Tape", "Net_Side_Binding_Far", "Net_Side_Binding_Near"]
		var live_surface: bool = deformable_net or mesh.name.contains("VisionGlass") or mesh.name.contains("Window_Glass") \
			or mesh.name.begins_with("Hall_Exterior_") or mesh.name == "WindowWallFinish"
		mesh.layers = 1 if static_surface and not live_surface else 2
	for light: Light3D in arena.find_children("*", "Light3D", true, false):
		light.light_cull_mask = 2
	for lightmap: LightmapGI in arena.find_children("*", "LightmapGI", true, false):
		lightmap.light_data = null
	print("Cycles room lighting: static atlas materials; live lights on layer 2.")
	return true
