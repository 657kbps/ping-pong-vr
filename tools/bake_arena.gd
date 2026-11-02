extends SceneTree

# Command-line entry point:
#   Godot --headless --path . --script res://tools/bake_arena.gd

const ArenaBaker = preload("res://tools/arena_baker.gd")


func _initialize() -> void:
	var error: Error = ArenaBaker.bake()
	if error == OK:
		print("Arena baked to %s" % ArenaBaker.OUTPUT_PATH)
		quit(0)
	else:
		printerr("Failed to bake arena: error %d" % error)
		quit(1)
