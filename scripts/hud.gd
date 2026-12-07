class_name GameHUD
extends Node3D

# Local +Z is the readable face of every panel; the player is on world -X.
const PLAYER_FACING_BASIS := Basis(Vector3.BACK, Vector3.UP, Vector3.LEFT)
const BOARD_POSITION := Vector3(5.94, 2.28, 0.35)
const NOTICE_POSITION := Vector3(0.0, 1.20, 0.0)
const INK := Color(0.96, 0.93, 0.84)
const DEEP_GREEN := Color(0.075, 0.19, 0.14)
const NOTICE_COLOR := Color(1.0, 0.94, 0.79)
const UI_FONT = preload("res://assets/fonts/NotoSansCJKsc-Regular.otf")

var _score_label: Label3D
var _match_label: Label3D
var _format_label: Label3D
var _status_label: Label3D
var _sub_label: Label3D
var _world_board: Node3D
var _notice_root: Node3D
var _font: Font
var _notice_timer := 0.0
var _notice_persistent := false
var _showing_reason := false
var _last_status_text := ""
var _last_sub_text := ""
var _sub_suffix := ""
var _last_status_color := NOTICE_COLOR
var _player_score := 0
var _ai_score := 0
var _player_games := 0
var _ai_games := 0
var _games_to_win := 1
var _score_visible := true
var _scoreboard_visible := true
var _lab_mode := false
var _header := ""
var _pulse_tween: Tween


func _ready() -> void:
	_build_world_board()
	_build_notice()
	_refresh_scores()
	set_score_visible(_score_visible)


# Keep these four arguments for match, lab and existing test callers.
func set_score(player_score: int, ai_score: int, _server: int, _difficulty_name: String) -> void:
	_player_score = player_score
	_ai_score = ai_score
	if not _lab_mode:
		_header = ""
	_refresh_scores()


func set_match_score(player_games: int, ai_games: int, games_to_win: int) -> void:
	_player_games = maxi(0, player_games)
	_ai_games = maxi(0, ai_games)
	_games_to_win = games_to_win if games_to_win in [1, 3, 4] else 1
	_refresh_scores()


func set_score_visible(value: bool) -> void:
	_score_visible = value
	if is_instance_valid(_score_label):
		_score_label.visible = value
		_match_label.visible = value
		_format_label.visible = value
	if is_instance_valid(_world_board):
		_world_board.visible = value and _scoreboard_visible


func set_scoreboard_visible(value: bool) -> void:
	_scoreboard_visible = value
	if is_instance_valid(_world_board):
		_world_board.visible = value and _score_visible


func set_header(text_value: String) -> void:
	_header = _localize_legacy(text_value)
	_refresh_scores()


func set_lab_mode() -> void:
	_lab_mode = true
	_refresh_scores()


func show_status(main_text: String, sub_text: String,
		color: Color = NOTICE_COLOR, duration: float = 0.0) -> void:
	# Online lobby/connection notices have no separate panel; show both lines
	# above the net. Match play uses set_status/show_reason like single-player.
	set_status(main_text, sub_text, color)
	show_reason(main_text, duration, color)
	if is_instance_valid(_sub_label):
		_sub_label.text = _compose_sub_text()


func set_sub_status(text_value: String) -> void:
	# Low-priority extra metric (for example RTT). Append it instead of
	# replacing the current room code or serve prompt.
	if is_instance_valid(_sub_label) and _notice_root.visible:
		_sub_suffix = text_value
		_sub_label.text = _compose_sub_text()


func _compose_sub_text() -> String:
	var base := _localize_legacy(_last_sub_text)
	if _sub_suffix.is_empty():
		return base
	if base.is_empty():
		return _sub_suffix
	return "%s · %s" % [base, _sub_suffix]


func set_status(main_text: String, sub_text: String, color: Color = NOTICE_COLOR) -> void:
	# Preserve raw values: the lab, logger and pause snapshots read them back.
	_last_status_text = main_text
	_last_sub_text = sub_text
	_sub_suffix = ""
	_last_status_color = color
	if main_text.to_upper() == "PAUSED" or main_text == "暂停" or main_text == I18n.t("notice.paused"):
		show_reason(I18n.t("notice.paused"), 0.0, color)
	elif _lab_mode and not _notice_persistent and not _showing_reason and is_instance_valid(_status_label):
		# Lab statistics are useful, but belong above the net, never on the wall.
		_status_label.text = _localize_legacy(main_text)
		_status_label.modulate = color
		_sub_label.text = _compose_sub_text()
		_notice_root.visible = true
		_notice_timer = 0.35
	# Ordinary rally/serve statuses are deliberately only remembered. The
	# match controller explicitly calls show_reason for important events.


func set_notice_above_menu(value: bool) -> void:
	if is_instance_valid(_notice_root):
		_notice_root.position = Vector3(0.0, 2.20, 0.0) if value else NOTICE_POSITION


func show_toast(text: String, duration: float = 1.6) -> void:
	show_reason(_localize_legacy(text), duration)


func show_reason(text: String, duration: float = 1.8, color: Color = NOTICE_COLOR) -> void:
	if not is_instance_valid(_notice_root):
		return
	if text.strip_edges().is_empty():
		clear_notice()
		return
	# Transient messages must not erase a pause or final match result.
	if _notice_persistent and duration > 0.0:
		return
	_showing_reason = true
	set_notice_above_menu(_is_pause_text(text))
	_status_label.text = _localize_legacy(text)
	_status_label.modulate = color
	_sub_label.text = ""
	_notice_root.visible = true
	_notice_persistent = duration <= 0.0
	_notice_timer = maxf(0.0, duration)


func clear_notice() -> void:
	_notice_persistent = false
	_showing_reason = false
	_notice_timer = 0.0
	_sub_suffix = ""
	if is_instance_valid(_notice_root):
		_notice_root.visible = false
		_status_label.text = ""
		_sub_label.text = ""


func pulse_score() -> void:
	if not is_instance_valid(_score_label):
		return
	if _pulse_tween != null and _pulse_tween.is_valid():
		_pulse_tween.kill()
	_score_label.scale = Vector3.ONE * 1.08
	_pulse_tween = create_tween()
	_pulse_tween.set_trans(Tween.TRANS_SINE)
	_pulse_tween.set_ease(Tween.EASE_OUT)
	_pulse_tween.tween_property(_score_label, "scale", Vector3.ONE, 0.22)


func get_status_text() -> String:
	return _last_status_text


func get_sub_text() -> String:
	return _last_sub_text


func get_status_color() -> Color:
	return _last_status_color


func _process(delta: float) -> void:
	if _notice_persistent or _notice_timer <= 0.0:
		return
	_notice_timer = maxf(0.0, _notice_timer - delta)
	if _notice_timer <= 0.0:
		clear_notice()


func _refresh_scores() -> void:
	if not is_instance_valid(_score_label):
		return
	_score_label.text = _header if not _header.is_empty() else I18n.tf("hud.score_line", [_player_score, _ai_score])
	_match_label.text = I18n.tf("hud.match_score_line", [_player_games, _ai_games])
	_format_label.text = ""
	if _lab_mode:
		_match_label.text = I18n.t("hud.physics_lab")
		_format_label.text = ""


func refresh_locale() -> void:
	_refresh_scores()
	if is_instance_valid(_notice_root) and _notice_root.visible:
		if is_instance_valid(_status_label) and not _last_status_text.is_empty():
			_status_label.text = _localize_legacy(_last_status_text)
		if is_instance_valid(_sub_label):
			_sub_label.text = _compose_sub_text()


func _is_pause_text(text: String) -> bool:
	return text == "暂停" or text.to_upper() == "PAUSED" or text == I18n.t("notice.paused")


func _build_world_board() -> void:
	_font = UI_FONT
	_world_board = Node3D.new()
	_world_board.name = "Scoreboard"
	# The authored double door is on +Z near x=-4.3. The +X wall is clear.
	_world_board.transform = Transform3D(PLAYER_FACING_BASIS, BOARD_POSITION)
	add_child(_world_board)
	_add_panel(_world_board, "WarmFrame", Vector3(3.02, 1.22, 0.035),
			Vector3.ZERO, Color(0.76, 0.69, 0.54))
	_add_panel(_world_board, "GreenFace", Vector3(2.92, 1.12, 0.012),
			Vector3(0.0, 0.0, 0.024), DEEP_GREEN)
	_score_label = _make_world_label("", 78, 0.0036, INK)
	_score_label.name = "PointScore"
	_score_label.position = Vector3(0.0, 0.20, 0.035)
	_world_board.add_child(_score_label)
	_match_label = _make_world_label("", 44, 0.0035, INK)
	_match_label.name = "MatchScore"
	_match_label.position = Vector3(0.0, -0.14, 0.035)
	_world_board.add_child(_match_label)
	_format_label = _make_world_label("", 34, 0.0033, Color(0.79, 0.83, 0.70))
	_format_label.name = "MatchFormat"
	_format_label.position = Vector3(0.0, -0.39, 0.035)
	_world_board.add_child(_format_label)


func _build_notice() -> void:
	_notice_root = Node3D.new()
	_notice_root.name = "NetNotice"
	_notice_root.transform = Transform3D(PLAYER_FACING_BASIS, NOTICE_POSITION)
	add_child(_notice_root)
	_status_label = _make_world_label("", 38, 0.0025, NOTICE_COLOR)
	_status_label.outline_size = 4
	_status_label.outline_modulate = Color(0.04, 0.06, 0.04, 0.85)
	_status_label.name = "Reason"
	_status_label.width = 720.0
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_notice_root.add_child(_status_label)
	_sub_label = _make_world_label("", 23, 0.0020, INK)
	_sub_label.name = "LabDetail"
	_sub_label.position = Vector3(0.0, -0.105, 0.002)
	_notice_root.add_child(_sub_label)
	_notice_root.visible = false


func _add_panel(parent: Node3D, node_name: String, size: Vector3, at: Vector3, color: Color) -> void:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.94
	var box := BoxMesh.new()
	box.size = size
	var panel := MeshInstance3D.new()
	panel.name = node_name
	panel.mesh = box
	panel.material_override = material
	panel.position = at
	panel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(panel)


func _make_world_label(text_value: String, size: int, pixel: float, color: Color) -> Label3D:
	var label := Label3D.new()
	label.text = text_value
	label.font = _font
	label.font_size = size
	label.pixel_size = pixel
	label.modulate = color
	label.outline_size = 0
	label.no_depth_test = false
	label.alpha_cut = Label3D.ALPHA_CUT_DISABLED
	label.render_priority = 2
	label.double_sided = true
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label


func _localize_legacy(text: String) -> String:
	# Compatibility for unchanged lab and older callers: map legacy English
	# tokens through I18n so both en and zh follow the active locale.
	var key_map := {
		"PAUSED": "notice.paused",
		"暂停": "notice.paused",
		"REMATCH": "menu.restart",
		"TEST RANGE": "hud.test_range",
		"PHYSICS LAB": "hud.physics_lab",
		"VIEW RECENTERED": "notice.view_recentered",
		"HOLD FREE-HAND TRIGGER TO GET A BALL": "notice.hold_trigger_ball",
		"DIFFICULTY IS DISABLED IN THE TEST RANGE": "notice.lab_no_difficulty",
		"DROP 30 CM": "lab.drop_30",
		"DROP 100 CM": "lab.drop_100",
		"TOPSPIN LOOP": "lab.topspin",
		"BACKSPIN FLOAT": "lab.backspin",
		"SIDESPIN CURVE": "lab.sidespin",
		"RALLY FEED": "lab.feed",
		"SERVE PRACTICE": "lab.serve",
	}
	if key_map.has(text):
		return I18n.t(key_map[text])
	return text
