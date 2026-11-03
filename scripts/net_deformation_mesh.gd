extends RefCounted

# Keep authored six-sided cords/caps; add shared axial rings only where the
# physical displacement field changes cell. Recursive triangle splitting made
# 84k thin triangles and regressed headset GPU time.
static var _cache: Dictionary = {}

static func prepare(source: Mesh, to_net: Transform3D, cell_size: Vector2, grid_origin: Vector2) -> Mesh:
	if not source is ArrayMesh or source.get_blend_shape_count() > 0:
		return source
	var descriptor := {"transform": to_net, "cell_size": cell_size, "origin": grid_origin, "layout": "axial_quads"}
	if source.get_meta("soft_net_deformation_grid", {}) == descriptor:
		return source
	var key := [source, to_net, cell_size, grid_origin]
	if _cache.has(key):
		return _cache[key]
	var result := ArrayMesh.new()
	result.resource_name = source.resource_name + "_AxialClothGrid"
	for surface in range(source.get_surface_count()):
		if source.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			return source
		var arrays := source.surface_get_arrays(surface).duplicate(true)
		if arrays[Mesh.ARRAY_BONES] != null and not arrays[Mesh.ARRAY_BONES].is_empty():
			return source
		var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		if indices.is_empty():
			return source
		var adjacency: Dictionary = {}
		for corner in range(0, indices.size(), 3):
			for e in range(3):
				var a := indices[corner + e]
				var b := indices[corner + (e + 1) % 3]
				var edge := Vector2i(mini(a, b), maxi(a, b))
				if not adjacency.has(edge):
					adjacency[edge] = []
				adjacency[edge].append(corner)
		var consumed: Dictionary = {}
		var output := PackedInt32Array()
		var interpolated: Dictionary = {}
		for corner in range(0, indices.size(), 3):
			if consumed.has(corner):
				continue
			var triangle := [indices[corner], indices[corner + 1], indices[corner + 2]]
			var merged := false
			for e in range(3):
				var a: int = triangle[e]
				var b: int = triangle[(e + 1) % 3]
				var edge := Vector2i(mini(a, b), maxi(a, b))
				for neighbor in adjacency[edge]:
					if neighbor == corner or consumed.has(neighbor):
						continue
					var quad := triangle.duplicate()
					for k in range(3):
						var index: int = indices[neighbor + k]
						if not quad.has(index):
							quad.append(index)
					if quad.size() == 4 and _axial_quad(arrays, quad, to_net, cell_size, grid_origin, output, interpolated):
						consumed[neighbor] = true
						merged = true
						break
				if merged:
					break
			if not merged:
				output.append_array(PackedInt32Array(triangle))
		arrays[Mesh.ARRAY_INDEX] = output
		result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		result.surface_set_material(surface, source.surface_get_material(surface))
	result.set_meta("soft_net_deformation_grid", descriptor)
	_cache[key] = result
	return result

static func _axial_quad(arrays: Array, corners: Array, to_net: Transform3D, cell_size: Vector2,
		grid_origin: Vector2, output: PackedInt32Array, interpolated: Dictionary) -> bool:
	var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var points: Array[Vector3] = []
	var low := Vector3(INF, INF, INF)
	var high := Vector3(-INF, -INF, -INF)
	for index in corners:
		var p: Vector3 = to_net * positions[index]
		points.append(p)
		low = low.min(p)
		high = high.max(p)
	var extent := high - low
	var axis := 1 if extent.y / cell_size.y > extent.z / cell_size.x else 2
	var spacing := cell_size.y if axis == 1 else cell_size.x
	var origin := grid_origin.y if axis == 1 else grid_origin.x
	if extent[axis] <= spacing * 1.00001:
		return false
	var lows: Array[int] = []
	var highs: Array[int] = []
	for k in range(4):
		if absf(points[k][axis] - low[axis]) < 0.000001:
			lows.append(k)
		elif absf(points[k][axis] - high[axis]) < 0.000001:
			highs.append(k)
		else:
			return false
	if lows.size() != 2 or highs.size() != 2:
		return false
	var delta := points[highs[0]] - points[lows[0]]
	delta[axis] = 0.0
	if delta.length_squared() > 0.000000000001:
		highs.reverse()
	for k in range(2):
		delta = points[highs[k]] - points[lows[k]]
		delta[axis] = 0.0
		if delta.length_squared() > 0.000000000001:
			return false
	var l0: int = corners[lows[0]]
	var l1: int = corners[lows[1]]
	var h0: int = corners[highs[0]]
	var h1: int = corners[highs[1]]
	var original_normal := (positions[corners[1]] - positions[corners[0]]).cross(positions[corners[2]] - positions[corners[0]])
	var new_normal := (positions[h0] - positions[l0]).cross(positions[h1] - positions[l0])
	if absf(original_normal.normalized().dot(new_normal.normalized())) < 0.99999:
		return false
	var forward := original_normal.dot(new_normal) > 0.0
	var start0 := l0
	var start1 := l1
	var cut := (floorf((low[axis] - origin) / spacing) + 1.0) * spacing + origin
	while cut < high[axis] - 0.000001:
		var fraction := (cut - low[axis]) / extent[axis]
		var end0 := _interpolate(arrays, l0, h0, fraction, interpolated)
		var end1 := _interpolate(arrays, l1, h1, fraction, interpolated)
		_append_quad(output, start0, start1, end0, end1, forward)
		start0 = end0
		start1 = end1
		cut += spacing
	_append_quad(output, start0, start1, h0, h1, forward)
	return true

static func _append_quad(output: PackedInt32Array, a: int, b: int, c: int, d: int, forward: bool) -> void:
	output.append_array(PackedInt32Array([a, c, d, a, d, b] if forward else [a, d, c, a, b, d]))

static func _interpolate(arrays: Array, a: int, b: int, fraction: float, cache: Dictionary) -> int:
	if a > b:
		var swap := a
		a = b
		b = swap
		fraction = 1.0 - fraction
	var key := Vector3i(a, b, roundi(fraction * 100000000.0))
	if cache.has(key):
		return cache[key]
	var index: int = arrays[Mesh.ARRAY_VERTEX].size()
	arrays[Mesh.ARRAY_VERTEX].append(arrays[Mesh.ARRAY_VERTEX][a].lerp(arrays[Mesh.ARRAY_VERTEX][b], fraction))
	for channel in [Mesh.ARRAY_NORMAL, Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2, Mesh.ARRAY_COLOR]:
		if arrays[channel] == null or arrays[channel].is_empty():
			continue
		var value: Variant = arrays[channel][a].lerp(arrays[channel][b], fraction)
		if channel == Mesh.ARRAY_NORMAL:
			value = value.normalized()
		arrays[channel].append(value)
	if arrays[Mesh.ARRAY_TANGENT] != null and not arrays[Mesh.ARRAY_TANGENT].is_empty():
		var tangent: PackedFloat32Array = arrays[Mesh.ARRAY_TANGENT]
		var direction := Vector3(tangent[a * 4], tangent[a * 4 + 1], tangent[a * 4 + 2]).lerp(
				Vector3(tangent[b * 4], tangent[b * 4 + 1], tangent[b * 4 + 2]), fraction).normalized()
		arrays[Mesh.ARRAY_TANGENT].append_array(PackedFloat32Array([direction.x, direction.y, direction.z, tangent[a * 4 + 3]]))
	cache[key] = index
	return index
