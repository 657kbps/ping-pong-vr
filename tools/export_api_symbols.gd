extends SceneTree
## Export API names must survive private identifier obfuscation.
func _initialize() -> void:
	var names := {}
	for type_name in ClassDB.get_class_list():
		for method in ClassDB.class_get_method_list(type_name, true):
			names[str(method["name"])] = true
		for property in ClassDB.class_get_property_list(type_name, true):
			names[str(property["name"])] = true
	var file := FileAccess.open(OS.get_cmdline_user_args()[0], FileAccess.WRITE)
	if file == null:
		quit(1)
		return
	file.store_string(JSON.stringify(names.keys()))
	quit()
