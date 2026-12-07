@tool
extends Node3D

# Runtime material tuning for the imported table GLB. Applying this on a
# wrapper node keeps the settings alive when RoomBuilder bakes arena.tscn,
# because property overrides inside the imported scene instance are not saved.

const NET_SILVER := preload("res://assets/materials/net_silver.tres")


func _ready() -> void:
	var applied := preload("res://scripts/cycles_room_material.gd").apply_meshes(
			self, "res://assets/lightmaps/cycles_table_agx.png")
	if not applied:
		push_error("Cycles table atlas missing or invalid: res://assets/lightmaps/cycles_table_agx.png")
	_apply_net_reflections()


func _apply_net_reflections() -> void:
	for mesh: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		if mesh.mesh == null or not (str(mesh.name).begins_with("Net_Post_") or str(mesh.name).begins_with("NetClamp_")):
			continue
		var materials: Array[Material] = []
		var has_metal := false
		for surface in range(mesh.mesh.get_surface_count()):
			var source := mesh.mesh.surface_get_material(surface)
			var is_metal := source != null and source.resource_name in ["Net_Post_Chrome", "Clamp_Black_Anodized"]
			materials.append(NET_SILVER if is_metal else mesh.get_active_material(surface))
			has_metal = has_metal or is_metal
		if not has_metal:
			continue
		# material_override would mask surface overrides in the Cycles path.
		mesh.material_override = null
		for surface in range(materials.size()):
			mesh.set_surface_override_material(surface, materials[surface])
