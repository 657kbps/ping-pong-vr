extends Node

# Run with Godot --headless --xr-mode off --path . --scene res://tests/haptic_test.tscn
# XRController3D.get_is_active/trigger_haptic_pulse are native, nonvirtual methods.
# Capture the real controller output through XRInterfaceExtension's supported virtual API.
class RecordingXR extends XRInterfaceExtension:
	var pulses: Array[Dictionary] = []

	func _get_name() -> StringName:
		return &"HapticTest"

	func _is_initialized() -> bool:
		return true

	func _trigger_haptic_pulse(action_name: String, tracker_name: StringName,
			frequency: float, amplitude: float, duration_sec: float, delay_sec: float) -> void:
		pulses.append({"action": action_name, "tracker": tracker_name,
			"frequency": frequency, "amplitude": amplitude,
			"duration": duration_sec, "delay": delay_sec})


class SilentSound extends SoundBank:
	func play_paddle(_position: Vector3, _speed: float, _ai_paddle: bool) -> void:
		pass


const MAIN_SCRIPT := preload("res://scripts/main.gd")
var _checks := 0
var _failures := 0


func _ready() -> void:
	_test_parameters()
	_test_openxr_haptic_bindings()
	_test_controller_output_and_main_routing()
	print("HAPTIC TEST RESULT: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures > 0 else 0)


func _check(condition: bool, message: String) -> void:
	_checks += 1
	if condition:
		print("PASS: ", message)
	else:
		_failures += 1
		printerr("FAIL: ", message)


func _test_parameters() -> void:
	for speed in [-1.0, 0.0, 0.3999, 0.4, NAN, INF, -INF]:
		_check(HumanPlayer._paddle_hit_haptic_parameters(speed) == Vector2.ZERO,
				"non-impact/invalid speed %s produces no pulse" % speed)
	var previous := Vector2.ZERO
	for speed in [0.4001, 0.5, 1.0, 2.5, 4.0, 6.0, 10.0, 40.0]:
		var pulse := HumanPlayer._paddle_hit_haptic_parameters(speed)
		_check(pulse.x >= HumanPlayer.PADDLE_HAPTIC_MIN_AMPLITUDE
				and pulse.x <= HumanPlayer.PADDLE_HAPTIC_MAX_AMPLITUDE + 0.000001
				and pulse.y >= HumanPlayer.PADDLE_HAPTIC_MIN_DURATION
				and pulse.y <= HumanPlayer.PADDLE_HAPTIC_MAX_DURATION + 0.000001,
				"%.4f m/s stays inside the usable amplitude/duration range" % speed)
		_check(pulse.x >= previous.x and pulse.y >= previous.y,
				"%.4f m/s preserves monotonic speed feedback" % speed)
		previous = pulse
	var near_threshold := HumanPlayer._paddle_hit_haptic_parameters(0.4001)
	_check(near_threshold.x < 0.181 and near_threshold.y < 0.036,
			"barely valid collision starts near 0.18 amplitude and 35 ms")
	var typical := HumanPlayer._paddle_hit_haptic_parameters(2.5)
	_check(typical.x >= 0.30 and typical.y >= 0.040,
			"typical rally impact is strong and long enough for a PICO linear motor")
	_check(HumanPlayer._paddle_hit_haptic_parameters(4.0).is_equal_approx(Vector2(0.4875, 0.05375)),
			"4 m/s maps to a clearly perceptible mid-strength pulse")
	_check(HumanPlayer._paddle_hit_haptic_parameters(10.0).is_equal_approx(Vector2(1.0, 0.085))
			and HumanPlayer._paddle_hit_haptic_parameters(1000.0).is_equal_approx(Vector2(1.0, 0.085)),
			"hard and extreme impacts cap at full amplitude and 85 ms")
	_check(HumanPlayer.PADDLE_HAPTIC_FREQUENCY >= 50.0
			and HumanPlayer.PADDLE_HAPTIC_FREQUENCY <= 500.0,
			"hit frequency stays inside PICO 4's documented 50-500 Hz motor band")


func _test_openxr_haptic_bindings() -> void:
	var action_map := load("res://openxr_action_map.tres") as OpenXRActionMap
	_check(action_map != null, "OpenXR action map resource loads")
	if action_map == null:
		return
	var haptic: OpenXRAction = null
	for action_set in action_map.action_sets:
		for action in action_set.actions:
			if String(action.resource_name) == "haptic":
				haptic = action
	# OpenXRAction's GDScript enum omits the internal haptic value (4) in 4.7,
	# but the serialized action map and OpenXRInterface both use it.
	_check(haptic != null and haptic.action_type == 4,
			"OpenXR action map defines a dedicated haptic output action")
	var pico_profile_found := false
	var pico_left := false
	var pico_right := false
	for profile in action_map.interaction_profiles:
		if String(profile.interaction_profile_path) != "/interaction_profiles/bytedance/pico4_controller":
			continue
		pico_profile_found = true
		for binding in profile.bindings:
			if haptic != null and binding.action == haptic:
				match String(binding.binding_path):
					"/user/hand/left/output/haptic":
						pico_left = true
					"/user/hand/right/output/haptic":
						pico_right = true
	_check(pico_profile_found, "Action map contains the PICO 4 controller interaction profile")
	_check(pico_left and pico_right,
			"PICO 4 profile binds haptic output for both controllers, so no brand-specific code path is needed")


func _make_tracker(tracker_name: StringName) -> XRPositionalTracker:
	var tracker := XRPositionalTracker.new()
	tracker.type = XRServer.TRACKER_CONTROLLER
	tracker.name = tracker_name
	tracker.set_pose(&"grip", Transform3D.IDENTITY, Vector3.ZERO, Vector3.ZERO,
			XRPose.XR_TRACKING_CONFIDENCE_HIGH)
	XRServer.add_tracker(tracker)
	return tracker


func _check_pulse(pulse: Dictionary, tracker_name: StringName, expected: Vector2,
		message: String) -> void:
	_check(pulse["action"] == "haptic" and pulse["tracker"] == tracker_name
			and is_equal_approx(float(pulse["frequency"]), HumanPlayer.PADDLE_HAPTIC_FREQUENCY)
			and is_zero_approx(float(pulse["delay"]))
			and is_equal_approx(float(pulse["amplitude"]), expected.x)
			and is_equal_approx(float(pulse["duration"]), expected.y), message)


func _test_controller_output_and_main_routing() -> void:
	var previous_interface := XRServer.primary_interface
	var runtime := RecordingXR.new()
	XRServer.add_interface(runtime)
	XRServer.primary_interface = runtime
	var left_tracker := _make_tracker(&"/haptic_test/left")
	var right_tracker := _make_tracker(&"/haptic_test/right")
	var player := HumanPlayer.new()
	add_child(player)
	# Bind actual controller nodes to isolated synthetic trackers, without a headset.
	player.left_controller.tracker = left_tracker.name
	player.left_controller.pose = &"grip"
	player.right_controller.tracker = right_tracker.name
	player.right_controller.pose = &"grip"
	_check(player.left_controller.get_is_active() and player.right_controller.get_is_active(),
			"real XRController3D nodes become active through registered grip poses")

	player.haptic_paddle_hit(6.0)
	_check(runtime.pulses.size() == 1, "one valid hit produces exactly one controller pulse")
	if not runtime.pulses.is_empty():
		_check_pulse(runtime.pulses.back(), right_tracker.name,
				HumanPlayer._paddle_hit_haptic_parameters(6.0),
				"right dominant receives the speed-scaled pulse on the PICO-safe frequency")

	var before := runtime.pulses.size()
	for speed in [-1.0, 0.0, 0.0499, 0.05, NAN, INF]:
		player.haptic_paddle_hit(speed)
	_check(runtime.pulses.size() == before, "active controller receives nothing below collision gate")
	player.dominant_controller = null
	player.haptic_paddle_hit(6.0)
	_check(runtime.pulses.size() == before, "missing dominant controller is safe and silent")
	player.dominant_controller = player.right_controller
	XRServer.remove_tracker(right_tracker)
	_check(not player.right_controller.get_is_active(), "removing tracker makes real controller inactive")
	player.haptic_paddle_hit(6.0)
	_check(runtime.pulses.size() == before,
			"inactive dominant is silent even while the offhand is active")
	XRServer.add_tracker(right_tracker)

	player.toggle_paddle_hand()
	_check(runtime.pulses.size() == before + 1 and player.dominant_controller == player.left_controller,
			"actual hand switch updates dominant controller and keeps its original UI pulse")
	if runtime.pulses.size() > before:
		var menu: Dictionary = runtime.pulses.back()
		_check(menu["tracker"] == left_tracker.name and is_equal_approx(menu["frequency"], 72.0)
				and is_equal_approx(menu["amplitude"], 0.3) and is_equal_approx(menu["duration"], 0.07),
				"hand-switch feedback retains 72 Hz, 0.3 amplitude, and 70 ms")
	before = runtime.pulses.size()
	player.haptic_paddle_hit(12.0)
	_check(runtime.pulses.size() == before + 1, "left-handed hit also produces exactly one pulse")
	if runtime.pulses.size() > before:
		_check_pulse(runtime.pulses.back(), left_tracker.name,
				HumanPlayer._paddle_hit_haptic_parameters(12.0),
				"after switching hands only the current left dominant receives hit feedback")

	before = runtime.pulses.size()
	player.haptic_toss()
	_check(runtime.pulses.size() == before + 1, "serve toss still produces its offhand pulse")
	if runtime.pulses.size() > before:
		var toss: Dictionary = runtime.pulses.back()
		_check(toss["tracker"] == right_tracker.name and is_equal_approx(toss["frequency"], 60.0)
				and is_equal_approx(toss["amplitude"], 0.4) and is_equal_approx(toss["duration"], 0.06),
				"toss feedback retains 60 Hz, 0.4 amplitude, and 60 ms")

	# Exercise main's real handler without starting a match or playing audio/effects.
	var game = MAIN_SCRIPT.new()
	game.test_mode = true
	game._human = player
	game._sound = SilentSound.new()
	game.add_child(game._sound)
	var ai := AIPlayer.new()
	ai.paddle = Paddle.new()
	ai.paddle.setup(GameConstants.SIDE_AI, "ai")
	ai.add_child(ai.paddle)
	game._ai = ai
	game.add_child(ai)
	before = runtime.pulses.size()
	game._on_paddle_hit(ai.paddle, Vector3.ZERO, 8.5, Vector3.UP)
	_check(runtime.pulses.size() == before, "AI paddle event never vibrates the player's controller")
	game._on_paddle_hit(player.paddle, Vector3.ZERO, 8.5, Vector3.UP)
	_check(runtime.pulses.size() == before + 1, "main routes player paddle event to exactly one hit pulse")
	if runtime.pulses.size() > before:
		_check_pulse(runtime.pulses.back(), left_tracker.name,
				HumanPlayer._paddle_hit_haptic_parameters(8.5),
				"main forwards actual m/s without old normalization or menu-pulse clamping")
	game.test_mode = false
	before = runtime.pulses.size()
	game._on_paddle_hit(player.paddle, Vector3.ZERO, 8.5, Vector3.UP)
	_check(runtime.pulses.size() == before, "non-live point keeps player haptics silent")

	game.free()
	player.free()
	XRServer.remove_tracker(left_tracker)
	XRServer.remove_tracker(right_tracker)
	XRServer.primary_interface = previous_interface
	XRServer.remove_interface(runtime)
