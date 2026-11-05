class_name NativePhysics
extends RefCounted

# The Rust GDExtension is the only physics backend. There is no script fallback:
# a missing or incompatible native library is a startup error.
const DEFAULT_PROFILE := "res://physics_profiles/measured-v5.json"
const USER_SELECTION := "user://physics_selection.json"
static var _attempted := false
static var _kernel: Variant = null
static var _profile: Dictionary = {}
static var _profile_text := ""
# Consumers with persistent native planners reload only after an explicit change.
static var profile_revision := 0


static func available() -> bool:
	return kernel() != null


static func kernel() -> Variant:
	if not _attempted:
		_attempted = true
		if not ClassDB.class_exists(&"PingPongPhysics"):
			push_error("PingPongPhysics GDExtension is required; build the native physics library before launching.")
			return null
		_ensure_profile()
		_kernel = ClassDB.instantiate(&"PingPongPhysics")
		if _kernel == null or not bool(_kernel.load_profile_json(_profile_text)):
			push_error("PingPongPhysics failed to initialize the measured physics profile.")
			_kernel = null
	return _kernel


static func require_kernel() -> Variant:
	var native: Variant = kernel()
	assert(native != null, "Rust physics backend is required; GDScript fallback has been removed.")
	return native


# Startup gate: all three native classes are mandatory.
static func require_runtime() -> bool:
	if not FileAccess.file_exists(DEFAULT_PROFILE):
		push_error("Measured physics profile is missing: " + DEFAULT_PROFILE)
		return false
	for native_class in ["PingPongPhysics", "RustBallKernel", "RustSoftNet"]:
		if not ClassDB.class_exists(native_class):
			push_error("Required native physics class is missing: " + native_class)
			return false
	return available()


static func profile_json() -> String:
	_ensure_profile()
	return _profile_text


static func profile() -> Dictionary:
	_ensure_profile()
	return _profile.duplicate(true)


static func value(key: String, fallback: Variant) -> Variant:
	_ensure_profile()
	return _profile.get(key, fallback)


static func rubber_preset(name: String) -> Dictionary:
	# Use the same missing-preset and missing-field defaults as direct Rust loads.
	return require_kernel().rubber_preset(name)


# Explicit reload is useful for calibration tools; the last valid profile is retained
# if an explicit path fails. Existing balls consume profile_json on their next tick.
static func load_profile(path: String) -> bool:
	_ensure_profile()
	var candidate := _read_profile(path)
	if candidate.is_empty():
		return false
	var text := JSON.stringify(candidate)
	if _kernel != null and not bool(_kernel.load_profile_json(text)):
		return false
	_profile = candidate
	_profile_text = text
	profile_revision += 1
	return true


static func _ensure_profile() -> void:
	if not _profile.is_empty():
		return
	var packaged := _read_profile(DEFAULT_PROFILE)
	if packaged.is_empty():
		return
	_profile = packaged
	var selection := str(ProjectSettings.get_setting("pingpong/physics/profile_path", ""))
	if FileAccess.file_exists(USER_SELECTION):
		var selected: Variant = JSON.parse_string(FileAccess.get_file_as_string(USER_SELECTION))
		if selected is Dictionary:
			selection = str(selected.get("profile", selection))
	var override := OS.get_environment("PINGPONG_PHYSICS_PROFILE")
	if not override.is_empty():
		selection = override
	if not selection.is_empty():
		var chosen := _read_profile(selection)
		if not chosen.is_empty():
			_profile = chosen
	_profile_text = JSON.stringify(_profile)


static func _read_profile(path: String) -> Dictionary:
	if not FileAccess.file_exists(path) or not ClassDB.class_exists(&"PingPongPhysics"):
		return {}
	# Rust owns validation and default completion. In particular, omitted legacy
	# rubber fields must never inherit measured slope/spin damping from UI presets.
	var text := FileAccess.get_file_as_string(path)
	var parser: Variant = ClassDB.instantiate(&"PingPongPhysics")
	if parser == null or not bool(parser.load_profile_json(text)):
		push_warning("Invalid physics profile; retaining the previous profile: " + path)
		return {}
	var normalized: Variant = JSON.parse_string(str(parser.profile_json()))
	if normalized is Dictionary:
		# Godot JSON parses all numbers as floats; serde expects this field to
		# remain an integer when the completed profile is serialized again.
		normalized["schema_version"] = int(normalized["schema_version"])
		# Keep provenance for telemetry without changing Rust's physics fields.
		var source: Variant = JSON.parse_string(text)
		if source is Dictionary and source.get("calibration") is Dictionary:
			normalized["calibration"] = source["calibration"]
		return normalized
	return {}
