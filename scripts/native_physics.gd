class_name NativePhysics
extends RefCounted

# The Rust GDExtension is the only physics backend. There is no script fallback:
# a missing or incompatible native library is a startup error.
const DEFAULT_PROFILE := "res://physics_profiles/measured-v1.json"
const USER_SELECTION := "user://physics_selection.json"
static var _attempted := false
static var _kernel: Variant = null
static var _profile: Dictionary = {}
static var _profile_text := ""


static func available() -> bool:
	return kernel() != null


static func kernel() -> Variant:
	if not _attempted:
		_attempted = true
		_ensure_profile()
		if not ClassDB.class_exists(&"PingPongPhysics"):
			push_error("PingPongPhysics GDExtension is required; build the native physics library before launching.")
			return null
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
	_ensure_profile()
	var presets: Dictionary = _profile.get("rubber_presets", GameConstants.RUBBER_PRESETS)
	var key := name.to_lower()
	return GameConstants.normalize_rubber_profile(presets.get(key, presets.get("balanced", GameConstants.RUBBER_PRESETS["balanced"])))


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
	return true


static func _defaults() -> Dictionary:
	return {
		"schema_version": 1, "profile_id": "default",
		"drag_speed_points": GameConstants.DRAG_SPEED_POINTS.duplicate(),
		"drag_speed_values": GameConstants.DRAG_SPEED_VALUES.duplicate(),
		"magnus_speed_points": GameConstants.MAGNUS_SPEED_POINTS.duplicate(),
		"magnus_speed_values": GameConstants.MAGNUS_SPEED_VALUES.duplicate(),
		"magnus_coeff": GameConstants.MAGNUS_COEFF,
		"magnus_spin_ratio_knee": GameConstants.MAGNUS_SPIN_RATIO_KNEE,
		"magnus_saturation_floor": GameConstants.MAGNUS_SATURATION_FLOOR,
		"spin_decay": GameConstants.SPIN_DECAY,
		"table_restitution": GameConstants.TABLE_RESTITUTION,
		"table_friction": GameConstants.TABLE_FRICTION,
		"table_speed_points": [], "table_restitution_values": [], "table_friction_values": [],
		"rubber_speed_decay": GameConstants.RUBBER_SPEED_DECAY,
		"rubber_presets": GameConstants.RUBBER_PRESETS.duplicate(true),
	}


static func _ensure_profile() -> void:
	if not _profile.is_empty():
		return
	_profile = _defaults()
	var packaged := _read_profile(DEFAULT_PROFILE)
	if not packaged.is_empty():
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
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not parsed is Dictionary:
		push_warning("Physics profile must be a JSON object: " + path)
		return {}
	var result := _defaults()
	result.merge(parsed, true)
	if not _valid_profile(result):
		push_warning("Invalid physics profile; retaining defaults: " + path)
		return {}
	return result


static func _valid_profile(p: Dictionary) -> bool:
	if not p.get("schema_version") is float and not p.get("schema_version") is int:
		return false
	if float(p["schema_version"]) != 1.0 or not p.get("profile_id") is String or str(p["profile_id"]).strip_edges().is_empty():
		return false
	p["schema_version"] = 1
	for prefix in ["drag", "magnus"]:
		var points: Variant = p.get(prefix + "_speed_points")
		var values: Variant = p.get(prefix + "_speed_values")
		if not points is Array or not values is Array or points.is_empty() or points.size() != values.size():
			return false
		for index in range(points.size()):
			if not _finite_number(points[index]) or not _finite_number(values[index]) or float(points[index]) < 0.0 or float(values[index]) < 0.0:
				return false
			if index > 0 and float(points[index]) <= float(points[index - 1]):
				return false
	for key in ["magnus_coeff", "magnus_spin_ratio_knee", "magnus_saturation_floor", "spin_decay", "table_restitution", "table_friction", "rubber_speed_decay"]:
		if not _finite_number(p.get(key)) or float(p[key]) < 0.0:
			return false
	if float(p["rubber_speed_decay"]) <= 0.0 or float(p["table_restitution"]) > 1.0 or float(p["magnus_saturation_floor"]) > 1.0:
		return false
	var table_points: Variant = p.get("table_speed_points")
	var table_restitution: Variant = p.get("table_restitution_values")
	var table_friction: Variant = p.get("table_friction_values")
	if not table_points is Array or not table_restitution is Array or not table_friction is Array:
		return false
	if table_points.size() != table_restitution.size() or table_points.size() != table_friction.size():
		return false
	for index in range(table_points.size()):
		if not _finite_number(table_points[index]) or not _finite_number(table_restitution[index]) or not _finite_number(table_friction[index]):
			return false
		if float(table_points[index]) < 0.0 or float(table_restitution[index]) < 0.0 or float(table_restitution[index]) > 1.0 or float(table_friction[index]) < 0.0:
			return false
		if index > 0 and float(table_points[index]) <= float(table_points[index - 1]):
			return false
	if p.has("aero_tables"):
		var aero: Variant = p["aero_tables"]
		if not aero is Dictionary:
			return false
		var drag_rows: Variant = aero.get("drag_rows")
		var magnus_rows: Variant = aero.get("magnus_rows")
		if not drag_rows is Array or not magnus_rows is Array or drag_rows.size() < 2 or magnus_rows.size() < 2:
			return false
		var row_speed := 0.0
		for row_index in range(drag_rows.size()):
			var row: Variant = drag_rows[row_index]
			if not row is Dictionary:
				return false
			var speed: Variant = row.get("speed")
			var spin_points: Variant = row.get("spin_points")
			var cds: Variant = row.get("cd_values")
			if not _finite_number(speed) or float(speed) <= 0.0:
				return false
			if row_index > 0 and float(speed) <= row_speed:
				return false
			row_speed = float(speed)
			if not spin_points is Array or not cds is Array or spin_points.size() < 2 or spin_points.size() != cds.size():
				return false
			for point_index in range(spin_points.size()):
				if not _finite_number(spin_points[point_index]) or not _finite_number(cds[point_index]):
					return false
				if float(spin_points[point_index]) < 0.0 or float(cds[point_index]) < 0.0:
					return false
				if point_index > 0 and float(spin_points[point_index]) <= float(spin_points[point_index - 1]):
					return false
		row_speed = 0.0
		for row_index in range(magnus_rows.size()):
			var row: Variant = magnus_rows[row_index]
			if not row is Dictionary:
				return false
			var speed: Variant = row.get("speed")
			if not _finite_number(speed) or float(speed) <= 0.0:
				return false
			if row_index > 0 and float(speed) <= row_speed:
				return false
			row_speed = float(speed)
			for field in ["m1", "s", "omega_b", "a", "b", "c"]:
				if not _finite_number(row.get(field)):
					return false
			if float(row["omega_b"]) <= 0.0:
				return false
	if not p.get("rubber_presets") is Dictionary:
		return false
	var defaults := GameConstants.RUBBER_PRESETS.duplicate(true)
	for key in p["rubber_presets"]:
		var rubber: Variant = p["rubber_presets"][key]
		if not rubber is Dictionary:
			return false
		var merged: Dictionary = GameConstants.RUBBER_PRESETS["balanced"].duplicate()
		# Keep optional measured fields opt-in. A legacy profile that omits
		# them must keep the exponential restitution / no spin-damping path.
		merged.erase("restitution_slope_per_m_s")
		merged.erase("spin_damping")
		merged.merge(rubber, true)
		for field in ["restitution_at_rest", "restitution_at_speed", "friction", "lateral_restitution", "throw_coefficient"]:
			if not _finite_number(merged.get(field)):
				return false
		var normalized := GameConstants.normalize_rubber_profile(merged)
		for field in normalized:
			if field != "name" and float(merged[field]) != float(normalized[field]):
				return false
		for field in ["restitution_slope_per_m_s", "spin_damping"]:
			if merged.has(field):
				if not _finite_number(merged[field]) or float(merged[field]) != float(normalized.get(field)):
					return false
		defaults[key] = normalized
	p["rubber_presets"] = defaults
	return true


static func _finite_number(v: Variant) -> bool:
	return (v is float or v is int) and is_finite(float(v))
