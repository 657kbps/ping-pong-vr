extends RefCounted

# Bakes the procedurally built arena into a real .tscn so it can be opened
# and inspected in the Godot editor. RoomBuilder remains the single source
# of truth; rerun the bake after changing it.

const OUTPUT_PATH := "res://scenes/arena.tscn"


static func bake() -> Error:
	var arena := build_arena()
	var packed := PackedScene.new()
	var error := packed.pack(arena)
	if error == OK:
		error = ResourceSaver.save(packed, OUTPUT_PATH)
	arena.free()
	return error


static func build_arena() -> Node3D:
	var arena := Node3D.new()
	arena.name = "Arena"
	RoomBuilder.build(arena)
	_assign_owner(arena, arena)
	return arena


static func _assign_owner(node: Node, scene_root: Node) -> void:
	for child in node.get_children():
		child.owner = scene_root
		# Keep imported GLB scenes as instances in the baked scene instead of
		# flattening their internal node trees into the arena file.
		if not child.scene_file_path.is_empty():
			continue
		_assign_owner(child, scene_root)
