class_name TestRange
extends Node3D

# Interactive VR physics lab.  It is deliberately independent of the match
# controller: balls can be dropped, fed with spin, or served without any rules
# getting in the way.  The paddle is rigidly attached to the controller, so the
# lab is also the place to judge the real hit direction and ball liveliness.

enum Mode {
	DROP_30,
	DROP_100,
	TOPSPIN,
	BACKSPIN,
	SIDESPIN,
	FEED,
	SERVE,
}

const MODE_NAMES := [
	"DROP 30 CM",
	"DROP 100 CM",
	"TOPSPIN LOOP",
	"BACKSPIN FLOAT",
	"SIDESPIN CURVE",
	"RALLY FEED",
	"SERVE PRACTICE",
]
const DROP_X := -0.72
const DROP_Z := 0.22
const FEED_ORIGIN := Vector3(1.42, 1.16, 0.18)
const FEED_TARGET := Vector3(-0.90, 0.78, 0.18)

var ball = null
var human = null
var hud = null
var sound = null
var fx = null

var mode := Mode.DROP_30

var _rng := RandomNumberGenerator.new()
var _bounced := false
var _impact_speed := 0.0
var _rebound_peak := 0.0
var _bounces := 0
var _launch_age := 0.0
var _hud_timer := 0.0
var _reset_timer := -1.0
var _connected := false


func setup(ball_ref, human_ref, hud_ref, sound_ref, fx_ref) -> void:
	ball = ball_ref
	human = human_ref
	hud = hud_ref
	sound = sound_ref
	fx = fx_ref


func start() -> void:
	_rng.randomize()
	_connect_controls()
	if human != null:
		human.set_lab_mode(true)
	if hud != null:
		hud.set_lab_mode()
		hud.set_score(0, 0, 0, "PHYSICS LAB")
		hud.set_header("TEST RANGE")
	print("TEST RANGE ready.  A/X mode  |  Trigger launch  |  Grip reset")
	_set_mode(Mode.DROP_30)


func _connect_controls() -> void:
	if _connected or human == null:
		return
	_connected = true
	for controller in [human.left_controller, human.right_controller]:
		if controller != null:
			controller.button_pressed.connect(_on_controller_button)


func _process(delta: float) -> void:
	if _reset_timer >= 0.0:
		_reset_timer -= delta
		if _reset_timer <= 0.0:
			_set_mode(mode)
		return

	if ball != null and ball.active:
		_launch_age += delta
		if _bounced and mode <= Mode.DROP_100:
			_rebound_peak = maxf(
				_rebound_peak,
				ball.global_position.y - GameConstants.TABLE_TOP - GameConstants.BALL_RADIUS
			)
		if _launch_age > 7.0:
			_reset_timer = 0.2

	_hud_timer -= delta
	if _hud_timer <= 0.0:
		_hud_timer = 0.12
		_update_hud()


func _set_mode(value: int) -> void:
	mode = wrapi(value, 0, MODE_NAMES.size()) as Mode
	_reset_timer = -1.0
	_reset_ball()
	_reset_stats()
	if mode == Mode.SERVE:
		if human != null and ball != null:
			ball.hide_ball()
			human.set_serve_ball_available(true)
	else:
		_launch_mode()
	if hud != null:
		hud.show_toast(MODE_NAMES[mode], 1.2)
	_update_hud()


func _launch_mode() -> void:
	if ball == null:
		return
	_reset_stats()
	match mode:
		Mode.DROP_30:
			ball.launch_from(
				Vector3(DROP_X, GameConstants.TABLE_TOP + GameConstants.BALL_RADIUS + 0.30, DROP_Z),
				Vector3.ZERO, Vector3.ZERO
			)
		Mode.DROP_100:
			ball.launch_from(
				Vector3(DROP_X, GameConstants.TABLE_TOP + GameConstants.BALL_RADIUS + 1.00, DROP_Z),
				Vector3.ZERO, Vector3.ZERO
			)
		Mode.TOPSPIN:
			_launch_feed(Vector3(0.0, 0.0, 220.0))
		Mode.BACKSPIN:
			_launch_feed(Vector3(0.0, 0.0, -220.0))
		Mode.SIDESPIN:
			_launch_feed(Vector3(0.0, 220.0, 0.0))
		Mode.FEED:
			_launch_feed(Vector3.ZERO)
		Mode.SERVE:
			pass
	_launch_age = 0.0


func _launch_feed(spin: Vector3) -> void:
	var target := FEED_TARGET
	if mode == Mode.SIDESPIN:
		target.z = 0.0
	var solution := Trajectory.find_shot(FEED_ORIGIN, target, spin, 14.0, _rng)
	ball.launch_from(FEED_ORIGIN, solution["velocity"], solution["spin"])
	if hud != null and not bool(solution["valid"]):
		hud.show_toast("SOLVER FALLBACK - CHECK TUNING", 2.0)


func _reset_ball() -> void:
	if human != null:
		human.cancel_serve_hold()
		human.set_serve_ball_available(false)
	if ball != null:
		ball.set_grabbable(false)
		ball.hide_ball()


func _reset_stats() -> void:
	_bounced = false
	_impact_speed = 0.0
	_rebound_peak = 0.0
	_bounces = 0
	_launch_age = 0.0
	_reset_timer = -1.0


func _update_hud() -> void:
	if hud == null:
		return
	var main: String = MODE_NAMES[mode]
	var sub := ""
	if mode <= Mode.DROP_100:
		var target_text := "0.23-0.26" if mode == Mode.DROP_30 else "0.55-0.85"
		if _bounced:
			main = "%s   BOUNCE %.2f m" % [MODE_NAMES[mode], _rebound_peak]
			sub = "Impact %.2f m/s  |  Target %s m" % [_impact_speed, target_text]
		else:
			sub = "Falling...  Target %s m" % target_text
	else:
		var ball_speed := 0.0
		var ball_spin := 0.0
		if ball != null:
			ball_speed = ball.velocity.length()
			ball_spin = ball.spin.length()
		main = "%s   BALL %.1f m/s" % [MODE_NAMES[mode], ball_speed]
		sub = "Spin %.0f rad/s  |  Bounces %d" % [ball_spin, _bounces]
	sub += "  |  A/X mode"
	hud.set_status(main, sub, Color(0.72, 0.92, 1.0))


func on_table_bounce(speed: float) -> void:
	_bounces += 1
	if not _bounced:
		_bounced = true
		_impact_speed = speed
		_rebound_peak = 0.0


func on_paddle_hit(impact_speed: float) -> void:
	if hud != null:
		hud.show_toast("PADDLE CONTACT  %.1f m/s" % impact_speed, 0.8)


func on_ball_lost() -> void:
	if _reset_timer < 0.0:
		_reset_timer = 0.8


func primary_action() -> void:
	if mode == Mode.SERVE:
		if ball == null or not ball.grabbable:
			_set_mode(mode)
	else:
		_launch_mode()


func cycle_mode() -> void:
	_set_mode(mode + 1)


func _on_controller_button(button_name: String, _controller: XRController3D) -> void:
	if button_name == "ax_button":
		cycle_mode()
	elif button_name == "trigger_click":
		if mode != Mode.SERVE:
			_launch_mode()
	elif button_name == "grip_click" or button_name == "by_button" or button_name == "select_button":
		if mode != Mode.SERVE:
			_set_mode(mode)
	elif button_name == "menu_button" or button_name == "primary_click":
		_set_mode(mode)
