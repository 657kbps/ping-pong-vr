class_name PhysicsTelemetry
extends RefCounted
## Opt-in, local-only JSONL capture. Static use; no autoload is required.
## Parent records timing and contact/trajectory events, then flushes on shutdown.

const SCHEMA_VERSION := 1
const ENABLE_SETTING := "physics/telemetry/enabled"
const DIRECTORY := "user://physics_telemetry"
# Release APK user:// is internal app storage; use the app-scoped external
# directory for explicitly enabled wireless ADB captures.
const ANDROID_DIRECTORY := "/sdcard/Android/data/com.miragevr.tt/files/physics_telemetry"
const MAX_BUFFER_RECORDS := 128

static var _initialized := false
static var _enabled := false
static var _file: FileAccess
static var _path := ""
static var _buffer: Array[String] = []
static var _timings: Array[float] = []
static var _timing_context: Dictionary = {}
static var _last_flush_us := 0
static var _last_distribution_us := 0


static func enabled() -> bool:
	_initialize()
	return _enabled


static func output_path() -> String:
	_initialize()
	return _path


static func record(event: String, data: Dictionary) -> void:
	_initialize()
	if not _enabled:
		return
	var now := Time.get_ticks_usec()
	if event == "physics_timing":
		var context := data.duplicate(true)
		context.erase("duration_us")
		if context != _timing_context:
			_distribution(now)
			_timing_context = context
		var duration := float(data.get("duration_us", -1.0))
		if is_finite(duration) and duration >= 0.0:
			_timings.append(duration)
		if now - _last_distribution_us >= 1000000 or _timings.size() >= 4096:
			_distribution(now)
	else:
		_append(event, data, now)
	if _buffer.size() >= MAX_BUFFER_RECORDS or now - _last_flush_us >= 1000000:
		_write_buffer()


static func flush() -> void:
	_initialize()
	if not _enabled:
		return
	_distribution(Time.get_ticks_usec())
	_write_buffer()
	if _file != null:
		_file.flush()


static func _initialize() -> void:
	if _initialized:
		return
	_initialized = true
	_enabled = bool(ProjectSettings.get_setting(ENABLE_SETTING, false))
	var arguments := OS.get_cmdline_args() + OS.get_cmdline_user_args()
	if "--physics-telemetry" in arguments:
		_enabled = true
	if not _enabled:
		return
	var directory := ANDROID_DIRECTORY if OS.has_feature("android") else DIRECTORY
	var error := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory))
	if error != OK:
		_fail("Cannot create telemetry directory: %s" % error)
		return
	var session_id := "%s-%s" % [int(Time.get_unix_time_from_system()), Time.get_ticks_usec()]
	_path = "%s/%s.jsonl" % [directory, session_id]
	_file = FileAccess.open(_path, FileAccess.WRITE)
	if _file == null:
		_fail("Cannot open telemetry file: %s" % FileAccess.get_open_error())
		return
	_last_flush_us = Time.get_ticks_usec()
	_last_distribution_us = _last_flush_us
	_append("session", {
		"session_id": session_id,
		"provenance": "device telemetry; simulated observations, not physical ground truth",
		"units": {"position": "m", "velocity": "m/s", "spin": "rad/s", "t": "s", "duration_us": "us"},
		"coordinates": "Godot world, Y up",
		"physics_ticks_per_second": Engine.physics_ticks_per_second,
		"engine_version": Engine.get_version_info().get("string", "unknown"),
		"platform": OS.get_name(), "process_id": OS.get_process_id(),
		"native_available": NativePhysics.available(),
		"ball_backend": NativePhysics.ball_backend() if NativePhysics.available() else "gdscript",
		"profile_id": NativePhysics.value("profile_id", "default"),
	}, _last_flush_us)
	_write_buffer()


static func _append(event: String, data: Dictionary, now: int) -> void:
	var normalized = _json_value(data)
	if normalized == null:
		push_warning("PhysicsTelemetry skipped nonfinite or unsupported event: %s" % event)
		return
	_buffer.append(JSON.stringify({"schema_version": SCHEMA_VERSION,
		"event": event, "monotonic_us": now, "data": normalized}))


static func _json_value(value: Variant) -> Variant:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return value
		TYPE_FLOAT:
			return value if is_finite(value) else null
		TYPE_VECTOR3:
			if not value.is_finite():
				return null
			return [value.x, value.y, value.z]
		TYPE_DICTIONARY:
			var result := {}
			for key in value:
				var converted = _json_value(value[key])
				if converted == null and value[key] != null:
					return null
				result[str(key)] = converted
			return result
		TYPE_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR3_ARRAY:
			var result: Array = []
			for element in value:
				var converted = _json_value(element)
				if converted == null and element != null:
					return null
				result.append(converted)
			return result
	return null


static func _distribution(now: int) -> void:
	if _timings.is_empty():
		return
	_timings.sort()
	var total := 0.0
	for duration in _timings:
		total += duration
	_append("physics_timing_distribution", {
		"count": _timings.size(), "window_us": now - _last_distribution_us,
		"context": _timing_context,
		"min_us": _timings[0], "max_us": _timings[-1],
		"mean_us": total / _timings.size(), "p50_us": _percentile(0.50),
		"p95_us": _percentile(0.95), "p99_us": _percentile(0.99),
	}, now)
	_timings.clear()
	_last_distribution_us = now


static func _percentile(quantile: float) -> float:
	return _timings[clampi(int(ceil(quantile * _timings.size())) - 1, 0, _timings.size() - 1)]


static func _write_buffer() -> void:
	if _file == null:
		return
	for line in _buffer:
		_file.store_line(line)
	_buffer.clear()
	_file.flush()
	_last_flush_us = Time.get_ticks_usec()
	if _file.get_error() != OK:
		_fail("Telemetry write failed: %s" % _file.get_error())


static func _fail(message: String) -> void:
	push_warning("PhysicsTelemetry: " + message)
	_enabled = false
	_buffer.clear()
	_timings.clear()
	_file = null
