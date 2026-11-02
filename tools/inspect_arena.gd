extends SceneTree

# Development probe: print the imported hierarchy, mesh UV sets and lightmap
# assignments of the baked arena.  Run with:
#   Godot --headless --xr-mode off --path . --script res://tools/inspect_arena.gd

func _initialize() -> void:
	var packed := load("res://scenes/arena.tscn") as PackedScene
	if packed == null:
		print("ARENA_LOAD_FAILED")
		quit(1)
		return
	var arena := packed.instantiate()
	root.add_child(arena)
	await process_frame
	_relevant(arena)
	var lm := arena.get_node_or_null("LightmapGI") as LightmapGI
	if lm == null:
		print("NO_LIGHTMAP_GI")
	else:
		print("LIGHTMAP quality=%d bounces=%d directional=%s texel=%.2f max=%d interior=%s data=%s" % [
			lm.quality, lm.bounces, str(lm.directional), lm.texel_scale,
			lm.max_texture_size, str(lm.interior), str(lm.light_data)])
		if lm.light_data != null:
			print("LIGHTMAP_DATA_CLASS ", lm.light_data.get_class())
			var textures: Array = lm.light_data.get_lightmap_textures()
			print("LIGHTMAP_TEXTURES ", textures.size())
			for i in range(textures.size()):
				var tex: TextureLayered = textures[i]
				print("  lightmap[%d] class=%s size=%dx%d layers=%d format=%d" % [
					i, tex.get_class(), tex.get_width(), tex.get_height(),
					tex.get_layers(), tex.get_format()])
			print("LIGHTMAP_USERS ", lm.light_data.get_user_count())
			for i in range(lm.light_data.get_user_count()):
				print("  user[%d]=", i, lm.light_data.get_user_path(i))
			var probe_value: Variant = lm.light_data.get("probe_data")
			if probe_value is PackedByteArray:
				print("LIGHTMAP_PROBE_BYTES ", (probe_value as PackedByteArray).size())
			elif probe_value is Dictionary:
				print("LIGHTMAP_PROBE_ENTRIES ", (probe_value as Dictionary).size())
				var probe_dict := probe_value as Dictionary
				for probe_key in probe_dict.keys():
					var probe_item: Variant = probe_dict[probe_key]
					var item_size := 0
					if probe_item is Array:
						item_size = (probe_item as Array).size()
					elif probe_item is PackedByteArray:
						item_size = (probe_item as PackedByteArray).size()
					print("  probe_key=", probe_key, " type=", typeof(probe_item), " size=", item_size)
			else:
				print("LIGHTMAP_PROBE_DATA_TYPE ", typeof(probe_value))
			var light_tex: TextureLayered = lm.light_data.get_light_texture()
			print("LIGHTMAP_LIGHT_TEXTURE ", light_tex)
	arena.queue_free()
	quit(0)


func _relevant(arena: Node) -> void:
	var visual := arena.get_node_or_null("Room/HallModel/HallVisual")
	for name in ["Hall_Static_Lightmapped", "Hall_Window_Glass_LightmapReady",
			"Hall_Exterior_Landscape_LightmapReady", "Hall_Exterior_Ground_LightmapReady"]:
		var mi := visual.find_child(name, true, false) as MeshInstance3D
		if mi == null:
			print("MISSING ", name)
			continue
		print("HALL ", name, " gi=", mi.gi_mode, " shadow=", mi.cast_shadow,
				" aabb=", mi.get_aabb(), " uv=", _uv_summary(mi.mesh))
	var table := arena.get_node_or_null("Table/TableModel/TableVisual")
	if table != null:
		var top := table.find_child("Tabletop_Play_Surface", true, false) as MeshInstance3D
		if top != null:
			print("TABLE top gi=", top.gi_mode, " uv=", _uv_summary(top.mesh),
					" material=", top.material_override)
	for light_name in ["WindowDaylight", "LinearFixture"]:
		var light := arena.get_node_or_null("Lighting/" + light_name) as Light3D
		if light != null:
			print("LIGHT ", light_name, " type=", light.get_class(), " bake=", light.light_bake_mode,
					" energy=", light.light_energy, " shadow=", light.shadow_enabled)


func _uv_summary(mesh: Mesh) -> String:
	if mesh == null:
		return "null"
	var out: Array[String] = []
	for surface in range(mesh.get_surface_count()):
		var arrays := mesh.surface_get_arrays(surface)
		var uv: Variant = arrays[Mesh.ARRAY_TEX_UV]
		var uv2: Variant = arrays[Mesh.ARRAY_TEX_UV2]
		out.append("s%d:uv=%d,uv2=%d" % [surface,
			uv.size() if uv != null else 0, uv2.size() if uv2 != null else 0])
	return ",".join(out)
