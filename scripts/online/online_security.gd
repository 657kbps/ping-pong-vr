class_name OnlineSecurity
extends RefCounted

# Relay endpoint and client configuration helpers.
#
# The relay runs as a plain-UDP Node.js service (relay/dist/server.js): there is no
# certificate, no TLS handshake and no pinned identity. This type only resolves
# where the relay lives and reads the optional online.json overrides.

const DEFAULT_RELAY := "49.235.191.8:31234"
const DEFAULT_PORT := 31234


static func diag_enabled() -> bool:
	# PINGPONG_ONLINE_DIAG=0 always wins (used by tests); 1 forces diagnostics in
	# release builds. Otherwise debug builds and --debug-log enable them.
	var value := OS.get_environment("PINGPONG_ONLINE_DIAG")
	if value == "0":
		return false
	if value == "1":
		return true
	return OS.is_debug_build() or OS.has_feature("debug") \
			or OS.get_cmdline_user_args().has("--debug-log")


static func is_relative_path(path: String) -> bool:
	var trimmed := path.strip_edges()
	if trimmed.is_empty():
		return false
	if trimmed.begins_with("/") or trimmed.begins_with("\\") \
			or trimmed.begins_with("user://") or trimmed.begins_with("res://"):
		return false
	return not (trimmed.length() >= 2 and trimmed[1] == ":")


static func parse_endpoint(raw: String, default_port: int = DEFAULT_PORT) -> Dictionary:
	var value := raw.strip_edges()
	var host := value
	var port := default_port
	if value.begins_with("["):
		var close := value.find("]")
		if close > 0:
			host = value.substr(1, close - 1)
			if close + 1 < value.length() and value[close + 1] == ":":
				port = int(value.substr(close + 2))
	else:
		var first_colon := value.find(":")
		var last_colon := value.rfind(":")
		if last_colon > 0 and first_colon == last_colon:
			host = value.substr(0, last_colon)
			port = int(value.substr(last_colon + 1))
	if host.is_empty():
		host = "127.0.0.1"
	if port <= 0 or port > 65535:
		port = default_port
	return {"host": host, "port": port}


static func load_config_file(extra_config_path: String = "") -> Dictionary:
	var paths: Array[String] = ["user://online.json"]
	if OS.has_feature("android"):
		paths.push_front(AppBuild.android_files_dir().path_join("online.json"))
	if not extra_config_path.strip_edges().is_empty():
		paths.push_front(extra_config_path.strip_edges())
	for path in paths:
		if not FileAccess.file_exists(path):
			continue
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if parsed is Dictionary:
			var result: Dictionary = parsed.duplicate()
			result["_config_dir"] = path.get_base_dir()
			return result
	return {}


static func resolve_client_config(default_relay: String = DEFAULT_RELAY,
		custom_args: PackedStringArray = PackedStringArray(),
		use_process_args: bool = true) -> Dictionary:
	var args := PackedStringArray()
	if not custom_args.is_empty() or not use_process_args:
		args.append_array(custom_args)
	else:
		args.append_array(OS.get_cmdline_args())
		args.append_array(OS.get_cmdline_user_args())
	var config_override := ""
	for arg in args:
		if arg.begins_with("--config="):
			config_override = arg.substr(9)
	var config := load_config_file(config_override)
	var value := OS.get_environment("PINGPONG_RELAY")
	for arg in args:
		if arg.begins_with("--relay="):
			value = arg.substr(8)
	if value.strip_edges().is_empty():
		value = str(config.get("relay", default_relay))
	var endpoint := parse_endpoint(value, DEFAULT_PORT)
	return {"host": endpoint["host"], "port": endpoint["port"]}
