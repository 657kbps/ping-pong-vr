extends RefCounted

# Cycles atlases already use final UV2 coordinates. Build from the CURRENT
# imported meshes/materials at startup, without old LightmapGI manifests.
const MATERIALS := preload("res://scripts/cycles_room_material.gd")
const NET_SILVER := preload("res://assets/materials/net_silver.tres")
const DYNAMIC_NET := ["Net_Vertical_Cords", "Net_Horizontal_Cords", "Net_Bottom_Band", "Net_Top_Tape", "Net_Side_Binding_Far", "Net_Side_Binding_Near"]
const META := "cycles_static_batches"

static func apply(arena: Node3D) -> Dictionary:
	if arena.has_meta(META):
		return arena.get_meta(META)
	var hall := arena.get_node_or_null("Room/HallModel")
	var door := hall.find_child("Hall_DoubleDoor_ROOT", true, false) if hall != null else null
	var table := arena.get_node_or_null("Table/TableModel")
	var report := {"door": _batch(door, "MergedCyclesDoorHardware"),
		"table": _batch(table, "MergedCyclesTableHardware")}
	arena.set_meta(META, report)
	print("CYCLES_STATIC_BATCHES ", JSON.stringify(report))
	return report

static func _batch(parent: Node3D, batch_name: String) -> Dictionary:
	var report := {"source_meshes": 0, "source_surfaces": 0, "batches": 0, "skipped_meshes": 0}
	if parent == null or absf(parent.global_basis.determinant()) < 0.000001:
		return report
	var groups: Dictionary = {}
	var sources: Array[MeshInstance3D] = []
	var inverse := parent.global_transform.affine_inverse()
	for node: MeshInstance3D in parent.find_children("*", "MeshInstance3D", true, false):
		if not _eligible(node):
			report.skipped_meshes += 1
			continue
		var transform := inverse * node.global_transform
		if absf(transform.basis.determinant()) < 0.000001:
			report.skipped_meshes += 1
			continue
		var normal_transform := transform.basis.inverse().transposed()
		var mirrored := transform.basis.determinant() < 0.0
		for surface in range(node.mesh.get_surface_count()):
			var material := node.get_active_material(surface)
			var key := "%s:%d:%d:%d" % [material.get_instance_id(), node.layers, node.cast_shadow, node.gi_mode]
			if not groups.has(key):
				groups[key] = {"material": material, "layers": node.layers, "shadow": node.cast_shadow,
					"gi": node.gi_mode, "vertices": PackedVector3Array(), "normals": PackedVector3Array(),
					"uv": PackedVector2Array(), "uv2": PackedVector2Array(), "colors": PackedColorArray(),
					"indices": PackedInt32Array(), "parts": []}
			var group: Dictionary = groups[key]
			var arrays := node.mesh.surface_get_arrays(surface)
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV] if arrays[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
			var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2] if arrays[Mesh.ARRAY_TEX_UV2] != null else PackedVector2Array()
			var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR] if arrays[Mesh.ARRAY_COLOR] != null else PackedColorArray()
			var indices := _indices(arrays, vertices.size(), mirrored)
			var offset: int = group.vertices.size()
			for v in range(vertices.size()):
				group.vertices.append(transform * vertices[v])
				group.normals.append((normal_transform * normals[v]).normalized())
				group.uv.append(uv[v] if not uv.is_empty() else Vector2.ZERO)
				group.uv2.append(uv2[v] if not uv2.is_empty() else Vector2.ZERO)
				group.colors.append(colors[v] if not colors.is_empty() else Color.WHITE)
			for index in indices:
				group.indices.append(index + offset)
			# Retain imported LOD triangles and conservative world-space thresholds.
			var raw := RenderingServer.mesh_get_surface(node.mesh.get_rid(), surface)
			var stride: int = raw.get("index_data", PackedByteArray()).size() / maxi(1, int(raw.get("index_count", 0)))
			var scale_vector := transform.basis.get_scale().abs()
			var max_scale := scale_vector[scale_vector.max_axis_index()]
			var lods: Array = []
			for raw_lod: Dictionary in raw.get("lods", []):
				var packed: PackedByteArray = raw_lod.index_data
				var decoded := PackedInt32Array()
				if stride not in [2, 4]:
					continue
				for j in range(int(packed.size() / float(stride))):
					decoded.append(packed.decode_u16(j * stride) if stride == 2 else packed.decode_u32(j * stride))
				if mirrored:
					_flip_winding(decoded)
				var error := float(raw_lod.edge_length) * max_scale
				if error > 0.0:
					lods.append({"error": error, "indices": decoded})
			group.parts.append({"offset": offset, "indices": indices, "lods": lods})
			report.source_surfaces += 1
		sources.append(node)
	if groups.size() >= int(report.source_surfaces):
		return {"source_meshes": 0, "source_surfaces": 0, "batches": 0, "skipped_meshes": report.skipped_meshes}
	# Finish all replacements before hiding a source. Original nodes and their
	# parents remain intact; colliders, glass and SoftNet are not merged.
	var merged := Node3D.new()
	merged.name = batch_name
	for key in groups:
		var group: Dictionary = groups[key]
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = group.vertices
		arrays[Mesh.ARRAY_NORMAL] = group.normals
		arrays[Mesh.ARRAY_TEX_UV] = group.uv
		arrays[Mesh.ARRAY_TEX_UV2] = group.uv2
		arrays[Mesh.ARRAY_COLOR] = group.colors
		arrays[Mesh.ARRAY_INDEX] = group.indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], _batch_lods(group))
		mesh.surface_set_material(0, group.material)
		var instance := MeshInstance3D.new()
		instance.name = "Batch%02d" % merged.get_child_count()
		instance.mesh = mesh
		instance.layers = group.layers
		instance.cast_shadow = group.shadow
		instance.gi_mode = group.gi
		merged.add_child(instance)
	parent.add_child(merged)
	for source in sources:
		source.visible = false
	report.source_meshes = sources.size()
	report.batches = groups.size()
	return report

static func _eligible(node: MeshInstance3D) -> bool:
	if not node.mesh is ArrayMesh or not node.is_visible_in_tree() or str(node.name) in DYNAMIC_NET or str(node.name).contains("Glass"):
		return false
	# Hiding a source also hides all descendants. Keep non-leaf meshes intact
	# so excluded children (glass, deformed net, labels, etc.) stay visible.
	if node.get_child_count() > 0:
		return false
	if node.material_overlay != null or node.skin != null or node.mesh.get_blend_shape_count() > 0:
		return false
	if node.visibility_range_begin != 0.0 or node.visibility_range_end != 0.0 or node.lod_bias != 1.0:
		return false
	if node.mesh.get_surface_count() == 0:
		return false
	for surface in range(node.mesh.get_surface_count()):
		if node.mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			return false
		var material := node.get_active_material(surface)
		if material is StandardMaterial3D:
			if material.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED or material.normal_enabled or material.next_pass != null:
				return false
			for property_name in ["uv1_triplanar", "uv2_triplanar", "heightmap_enabled", "detail_enabled", "billboard_mode", "grow", "proximity_fade_enabled", "distance_fade_mode"]:
				if bool(material.get(property_name)):
					return false
		elif material != NET_SILVER and not MATERIALS.is_baked_material(material):
			return false
		var arrays := node.mesh.surface_get_arrays(surface)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if vertices.is_empty() or arrays[Mesh.ARRAY_NORMAL] == null or arrays[Mesh.ARRAY_NORMAL].size() != vertices.size():
			return false
		if MATERIALS.is_baked_material(material) and (arrays[Mesh.ARRAY_TEX_UV2] == null or arrays[Mesh.ARRAY_TEX_UV2].size() != vertices.size()):
			return false
		if _indices(arrays, vertices.size(), false).size() % 3 != 0:
			return false
	return true

static func _indices(arrays: Array, vertex_count: int, mirrored: bool) -> PackedInt32Array:
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX].duplicate() if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	if indices.is_empty():
		for i in range(vertex_count):
			indices.append(i)
	if mirrored:
		_flip_winding(indices)
	return indices

static func _flip_winding(indices: PackedInt32Array) -> void:
	for i in range(0, indices.size() - 2, 3):
		var swap := indices[i + 1]
		indices[i + 1] = indices[i + 2]
		indices[i + 2] = swap

static func _batch_lods(group: Dictionary) -> Dictionary:
	var thresholds: Dictionary = {}
	for part: Dictionary in group.parts:
		for lod: Dictionary in part.lods:
			thresholds[pow(2.0, ceil(log(lod.error) / log(2.0) * 2.0) / 2.0)] = true
	var errors: Array = thresholds.keys()
	errors.sort()
	var output: Dictionary = {}
	var last_count: int = group.indices.size()
	for error: float in errors:
		var combined := PackedInt32Array()
		for part: Dictionary in group.parts:
			var selected: PackedInt32Array = part.indices
			for lod: Dictionary in part.lods:
				if float(lod.error) <= error:
					selected = lod.indices
			for index in selected:
				combined.append(index + int(part.offset))
		if combined.size() < last_count:
			output[error] = combined
			last_count = combined.size()
	return output
