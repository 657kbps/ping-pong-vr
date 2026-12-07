extends SceneTree

# Run: godot --headless --path . --script tests/native_physics_test.gd
# This suite fails when native registration is missing; Rust is the only backend.
var _checks := 0
var _failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _check(label: String, passed: bool) -> void:
	_checks += 1
	if not passed:
		_failures += 1
		printerr("FAIL: " + label)
	else:
		print("PASS: " + label)


func _run() -> void:
	_check("native class registered", ClassDB.class_exists(&"PingPongPhysics"))
	_check("native ball registered", ClassDB.class_exists(&"RustBallKernel"))
	_check("native cloth registered", ClassDB.class_exists(&"RustSoftNet"))
	_check("native facade available", NativePhysics.available())
	_check("versioned packaged profile present and valid", FileAccess.file_exists(NativePhysics.DEFAULT_PROFILE) and not NativePhysics._read_profile(NativePhysics.DEFAULT_PROFILE).is_empty())
	if not NativePhysics.available():
		quit(1)
		return
	var native: Variant = NativePhysics.kernel()
	var original := NativePhysics.profile_json()
	_check("effective profile accepted by serde", bool(native.load_profile_json(original)))
	var parsed: Variant = JSON.parse_string(original)
	_check("profile schema normalized", int(parsed["schema_version"]) == 1)
	_check("default profile (measured-v5) loaded", str(parsed["profile_id"]) == "measured-v5")
	_check("measured aero tables loaded", parsed.has("aero_tables") 			and (parsed["aero_tables"]["drag_rows"] as Array).size() == 4 			and (parsed["aero_tables"]["magnus_rows"] as Array).size() == 6)
	var normalized_original := str(native.profile_json())
	_check("invalid schema rejected atomically", not bool(native.load_profile_json('{"schema_version":2}')) and str(native.profile_json()) == normalized_original)
	_check("invalid curve rejected", not bool(native.load_profile_json('{"drag_speed_points":[0,0]}')))

	var acceleration: Vector3 = GameConstants.air_acceleration(Vector3(6, 0, 0), Vector3.ZERO)
	_check("air coefficients exact", acceleration.distance_to(Vector3(-4.170695, -9.80665, 0)) < 0.00001)
	var bounce: Dictionary = GameConstants.table_bounce(Vector3(0, -4, 0), Vector3.ZERO)
	_check("table normal restitution exact", (bounce["velocity"] as Vector3).distance_to(Vector3(0, 3.615467, 0)) < 0.00001)
	var contact := GameConstants.rubber_contact(Vector3.LEFT, Vector3(8, 2, 1), Vector3.ZERO, Vector3.ZERO, GameConstants.rubber_preset("balanced"))
	_check("rubber response metadata", bool(contact["valid"]) and float(contact["normal_speed"]) == 8.0 and (contact["velocity"] as Vector3).x < 0.0)
	_check("rubber preset values", is_equal_approx(float(GameConstants.rubber_preset("hard")["friction"]), 0.60))

	_check("profile hot load accepted", bool(native.load_profile_json('{"profile_id":"test","drag_speed_values":[0,0,0,0,0]}')))
	_check("shared contact honors loaded profile", GameConstants.air_acceleration(Vector3(6, 0, 0), Vector3.ZERO).distance_to(GameConstants.GRAVITY) < 0.00001)
	_check("profile restored", bool(native.load_profile_json(original)))
	_check("table speed curves accepted", bool(native.load_profile_json('{"table_speed_points":[0,10],"table_restitution_values":[0.95,0.75],"table_friction_values":[0.2,0.4]}')))
	var curved: Dictionary = native.table_bounce(Vector3(0, -5, 0), Vector3.ZERO)
	_check("table restitution uses impact speed", absf((curved["velocity"] as Vector3).y - 4.25) < 0.00001)
	_check("mismatched table curves rejected", not bool(native.load_profile_json('{"table_speed_points":[0,10]}')))
	_check("profile restored after table curve test", bool(native.load_profile_json(original)))

	var origin := Vector3(1.52, 1.08, 0)
	var serve := Trajectory.find_serve(origin, Vector3.ZERO)
	_check("native serve search legal", bool(serve["valid"]) and serve["bounces"].size() == 2)
	var verified: Dictionary = native.evaluate_serve(origin, serve["velocity"], serve["spin"])
	_check("serve evaluation agrees with search", bool(verified["valid"]))
	var shot := Trajectory.find_shot(Vector3(1.3, 1.1, 0), Vector3(-0.72, 0.78, 0), Vector3.ZERO)
	_check("native shot search legal", bool(shot["valid"]))
	var landing := Trajectory.evaluate_first_bounce(Vector3(1.3, 1.1, 0), shot["velocity"], shot["spin"])
	_check("shot evaluation agrees with search", bool(landing["valid"]) and (landing["position"] as Vector3).distance_to(shot["bounce"]) < 0.00001)
	var samples := Trajectory.return_window(Vector3(-1, 1.1, 0), Vector3(6, 1, 0), Vector3.ZERO, 0)
	_check("return window contains legal samples", not samples.is_empty())
	var intercept := Trajectory.predict_intercept(Vector3(-1, 1.1, 0), Vector3(6, 1, 0), Vector3.ZERO, 1.4)
	_check("intercept follows legal bounce", bool(intercept["valid"]))
	var crossing := Trajectory.predict_crossing(Vector3(0.3, 1.0, 0), Vector3(5, 1, 0), Vector3.ZERO, 1.0)
	_check("crossing before next bounce", bool(crossing["valid"]))
	var stroke: Dictionary = native.solve_stroke(Vector3(1.25, 1.1, 0), Vector3(5, -1, 0), Vector3.ZERO, GameConstants.rubber_preset("balanced"))
	_check("batched coarse/refined stroke found", is_finite(float(stroke["score"])) and (stroke["front"] as Vector3).is_normalized())
	var limited_stroke: Dictionary = native.solve_stroke_limited(Vector3(1.25, 1.1, 0), Vector3(5, -1, 0), Vector3.ZERO, GameConstants.rubber_preset("balanced"), 2.6)
	_check("stroke respects available movement speed", (limited_stroke["velocity"] as Vector3).length() <= 2.60001)
	var rng_a := RandomNumberGenerator.new()
	var rng_b := RandomNumberGenerator.new()
	rng_a.seed = 2718
	rng_b.seed = 2718
	var serve_a := Trajectory.find_serve(origin, Vector3.ZERO, rng_a)
	var serve_b := Trajectory.find_serve(origin, Vector3.ZERO, rng_b)
	_check("serve RNG remains deterministic in GDScript", serve_a["velocity"] == serve_b["velocity"])

	_test_facade_profile_loading(original)
	print("NATIVE PHYSICS TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures else 0)


func _test_facade_profile_loading(original: String) -> void:
	var path := "user://native_physics_test_%d.json" % OS.get_process_id()
	var file := FileAccess.open(path, FileAccess.WRITE)
	_check("user profile fixture writable", file != null)
	if file == null:
		return
	file.store_string('{"profile_id":"facade-test","table_speed_points":[0,10],"table_restitution_values":[0.95,0.75],"table_friction_values":[0.2,0.4]}')
	file.close()
	_check("facade accepts user profile with optional curves", NativePhysics.load_profile(path))
	_check("facade native profile synchronized", str(NativePhysics.kernel().profile_id()) == "facade-test")
	var curve_bounce := GameConstants.table_bounce(Vector3(0, -5, 0), Vector3.ZERO)
	_check("facade uses selected table curve", absf((curve_bounce["velocity"] as Vector3).y - 4.25) < 0.00001)
	_test_facade_default_completion(path)
	_test_drag_tail(path, original)
	file = FileAccess.open(path, FileAccess.WRITE)
	file.store_string(original)
	file.close()
	_check("facade profile restored atomically", NativePhysics.load_profile(path))
	var absolute := ProjectSettings.globalize_path(path)
	if absolute.begins_with(ProjectSettings.globalize_path("user://")) and absolute.get_file() == "native_physics_test_%d.json" % OS.get_process_id():
		DirAccess.remove_absolute(absolute)


func _test_facade_default_completion(path: String) -> void:
	var legacy: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://physics_profiles/baseline-v1.json"))
	legacy["schema_version"] = int(legacy["schema_version"])
	legacy.erase("rubber_presets")
	var fixtures := [
		legacy,
		{"profile_id": "partial-rubber", "rubber_presets": {"hard": {"name": "HARD", "friction": 0.9}}},
		{"profile_id": "linear-only", "rubber_presets": {"balanced": {"restitution_slope_per_m_s": -0.02}}},
		{"profile_id": "damping-only", "rubber_presets": {"balanced": {"spin_damping": 0.8}}},
	]
	var direct: Variant = ClassDB.instantiate(&"PingPongPhysics")
	for fixture: Dictionary in fixtures:
		var text := JSON.stringify(fixture)
		var file := FileAccess.open(path, FileAccess.WRITE)
		file.store_string(text)
		file.close()
		var label := str(fixture["profile_id"])
		_check(label + " accepted directly and through facade", bool(direct.load_profile_json(text)) and NativePhysics.load_profile(path))
		var expected: Dictionary = JSON.parse_string(str(direct.profile_json()))
		expected["schema_version"] = int(expected["schema_version"])
		var actual := NativePhysics.profile()
		actual.erase("calibration")
		_check(label + " complete physics profile matches Rust defaults", actual == expected)
		for preset_name in ["balanced", "hard", "soft", "missing"]:
			var native_rubber: Dictionary = direct.rubber_preset(preset_name)
			var facade_rubber := NativePhysics.rubber_preset(preset_name)
			_check(label + " " + preset_name + " defaults match", facade_rubber == native_rubber)
			var native_contact: Dictionary = direct.rubber_contact(Vector3.LEFT, Vector3(8, 2, 1), Vector3(100, 70, 30), Vector3.ZERO, native_rubber)
			var facade_contact := GameConstants.rubber_contact(Vector3.LEFT, Vector3(8, 2, 1), Vector3(100, 70, 30), Vector3.ZERO, facade_rubber)
			_check(label + " " + preset_name + " contact matches direct Rust", (native_contact["velocity"] as Vector3).distance_to(facade_contact["velocity"]) < 0.000001 and (native_contact["spin"] as Vector3).distance_to(facade_contact["spin"]) < 0.000001)
		var balanced := NativePhysics.rubber_preset("balanced")
		if label == "linear-only":
			_check("linear model does not opt into spin damping", balanced.has("restitution_slope_per_m_s") and not balanced.has("spin_damping"))
		elif label == "damping-only":
			_check("spin damping does not opt into linear restitution", balanced.has("spin_damping") and not balanced.has("restitution_slope_per_m_s"))
		else:
			_check(label + " preserves legacy optional fields", not balanced.has("restitution_slope_per_m_s") and not balanced.has("spin_damping"))


func _test_drag_tail(path: String, original: String) -> void:
	var candidate: Dictionary = JSON.parse_string(original)
	candidate["schema_version"] = int(candidate["schema_version"])
	candidate["aero_tables"]["drag_rows"] = [
		{"speed": 12.5, "spin_points": [0.0, 2.0], "cd_values": [0.5, 0.8]},
		{"speed": 17.5, "spin_points": [0.0, 2.0], "cd_values": [0.45, 0.2]},
	]
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify(candidate))
	file.close()
	_check("declining drag tail profile accepted", NativePhysics.load_profile(path))
	var no_energy_added := true
	for speed in [17.5, 20.0, 25.0, 30.0, 42.0]:
		var velocity := Vector3(speed, 0, 0)
		for ratio in [0.0, 0.5, 1.0, 1.5, 2.0]:
			var spin := Vector3(0, 0, ratio * speed / GameConstants.BALL_RADIUS)
			var aero := GameConstants.air_acceleration(velocity, spin) - GameConstants.GRAVITY
			no_energy_added = no_energy_added and aero.is_finite() and aero.dot(velocity) <= 0.000001
	_check("extrapolated drag never supplies kinetic energy", no_energy_added)
	var high_spin := Vector3(0, 0, 3000)
	_check("negative extrapolation is bounded at zero", is_zero_approx(GameConstants.drag_coefficient(30.0, high_spin)))
	_check("positive extrapolation is preserved", absf(GameConstants.drag_coefficient(30.0) - 0.325 * GameConstants.AIR_DRAG_PER_CD) < 0.000001)
