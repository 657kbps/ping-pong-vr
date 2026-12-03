extends RefCounted

# glTF marks every current room material doubleSided, including solid parts.
# Only cull a closed, consistently wound, outward mesh. Open sheets, mixed
# topology and inward shells retain their original two-sided appearance.
static func can_cull_back(mesh: Mesh) -> bool:
	if mesh.has_meta("cycles_can_cull_back"):
		return bool(mesh.get_meta("cycles_can_cull_back"))
	var safe := _closed_outward(mesh)
	mesh.set_meta("cycles_can_cull_back", safe)
	return safe

static func _closed_outward(mesh: Mesh) -> bool:
	if not mesh is ArrayMesh:
		return false
	var welded: Dictionary = {}
	var positions: Array[Vector3] = []
	var parents: Array[int] = []
	var faces: Array[Vector3i] = []
	var edges: Dictionary = {}
	for surface in range(mesh.get_surface_count()):
		if (mesh as ArrayMesh).surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			return false
		var arrays := mesh.surface_get_arrays(surface)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var vertex_remap: Array[int] = []
		for point in vertices:
			# Godot compresses each glTF surface independently, so coincident
			# seam vertices can drift a few micrometres apart between surfaces.
			# A 5 µm weld grid reunites them while staying well below the
			# paddle's intentional 20 µm rubber-layer offsets.
			var key := Vector3i(roundi(point.x * 200000.0), roundi(point.y * 200000.0), roundi(point.z * 200000.0))
			if not welded.has(key):
				welded[key] = positions.size()
				parents.append(positions.size())
				positions.append(point)
			vertex_remap.append(int(welded[key]))
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		if indices.is_empty():
			for i in range(vertices.size()):
				indices.append(i)
		if indices.size() % 3 != 0:
			return false
		for i in range(0, indices.size(), 3):
			var ids := Vector3i(vertex_remap[indices[i]], vertex_remap[indices[i + 1]], vertex_remap[indices[i + 2]])
			if ids.x == ids.y or ids.y == ids.z or ids.z == ids.x:
				continue
			if (positions[ids.y] - positions[ids.x]).cross(positions[ids.z] - positions[ids.x]).length_squared() < 1e-24:
				continue
			faces.append(ids)
			parents[_root(parents, ids.y)] = _root(parents, ids.x)
			parents[_root(parents, ids.z)] = _root(parents, ids.x)
			for edge in [Vector2i(ids.x, ids.y), Vector2i(ids.y, ids.z), Vector2i(ids.z, ids.x)]:
				var key := Vector2i(mini(edge.x, edge.y), maxi(edge.x, edge.y))
				var counts: Vector2i = edges.get(key, Vector2i.ZERO)
				counts.x += 1
				counts.y += 1 if edge.x < edge.y else -1
				edges[key] = counts
	if faces.is_empty():
		return false
	for counts: Vector2i in edges.values():
		if counts != Vector2i(2, 0):
			return false
	var origins: Dictionary = {}
	var volumes: Dictionary = {}
	for face in faces:
		var component := _root(parents, face.x)
		if not origins.has(component):
			origins[component] = positions[face.x]
			volumes[component] = 0.0
		var origin: Vector3 = origins[component]
		volumes[component] += (positions[face.x] - origin).dot((positions[face.y] - origin).cross(positions[face.z] - origin)) / 6.0
	for volume: float in volumes.values():
		# Godot front faces wind clockwise: an outward closed shell has
		# negative signed volume, opposite to the source glTF convention.
		if volume >= -1e-12:
			return false
	return true

static func _root(parents: Array[int], vertex: int) -> int:
	var current := vertex
	while parents[current] != current:
		parents[current] = parents[parents[current]]
		current = parents[current]
	return current
