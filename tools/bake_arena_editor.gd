extends EditorScript

# Run from the Godot editor with this script open:
#   File > Run  (Ctrl + Shift + X)
# Regenerates scenes/arena.tscn from RoomBuilder.

const ArenaBaker = preload("res://tools/arena_baker.gd")


func _run() -> void:
	var error: Error = ArenaBaker.bake()
	if error == OK:
		EditorInterface.get_resource_filesystem().scan()
		print("Arena baked to %s" % ArenaBaker.OUTPUT_PATH)
	else:
		push_error("Failed to bake arena: error %d" % error)
