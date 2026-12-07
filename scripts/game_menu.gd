class_name GameMenu
extends Node3D

signal start_requested(games_to_win: int, hand_name: String)
signal online_host_requested(games_to_win: int, hand_name: String, password: String)
signal online_join_requested(games_to_win: int, hand_name: String, room_code: int, password: String)
signal online_restart_requested
signal online_leave_room_requested
signal quit_requested
signal menu_visibility_changed(is_open: bool)

enum Page {
	MODE,
	SINGLE,
	ONLINE,
	ONLINE_RESULT,
}

enum OnlineTab {
	CREATE,
	JOIN,
}

const MENU_POSITION := Vector3(-0.85, 1.30, 0.0)
const MENU_SCALE := 0.86
const PLAYER_FACING_BASIS := Basis(Vector3.BACK, Vector3.UP, Vector3.LEFT)
const PANEL_SIZE := Vector2(1.20, 1.00)
const MODE_PANEL_SIZE := Vector2(1.20, 0.82)
const ONLINE_PANEL_SIZE := Vector2(1.20, 1.30)
const RESULT_PANEL_SIZE := Vector2(1.20, 0.72)
const CONTENT_HALF_WIDTH := 0.46
const OPTION_BUTTON_DIAMETER := 0.09
const OPTION_CAPSULE_PADDING := 0.0125
const OPTION_CAPSULE_HEIGHT := 0.115
const OPTION_CONTROL_CENTER := 0.11
const OPTION_CONTROL_WIDTH := 0.70
# Every control on a page lives on exactly one physical plane. Paint order is
# expressed only through material render_priority; Z offsets are forbidden
# because they create visible parallax and make the flat menu look layered.
const HIT_PLANE_Z := 0.0
const DRAW_ORDER_PANEL := 0
const DRAW_ORDER_TRACK := 10
const DRAW_ORDER_CONTROL := 20
const DRAW_ORDER_LABEL := 100
const DRAW_ORDER_ICON := 110
const MODAL_PLANE_Z := 0.060
const MAX_RAY_DISTANCE := 4.5
const DIFFICULTY_KEYS := AIPlayer.DIFFICULTY_KEYS
const MATCH_KEYS := ["match.bo1", "match.bo5", "match.bo7"]
const MATCH_WINS := [1, 3, 4]
const HAND_NAMES := ["left", "right"]
const HAND_KEYS := ["hand.left", "hand.right"]
const PINGBALL_KEYS := ["pingball.auto", "pingball.on", "pingball.off"]
const VOICE_KEYS := ["voice.on", "voice.off"]
const ROOM_PAGE_SIZE := 5
const MODE_QUIT_BUTTON := 2
const ONLINE_RESTART_BUTTON := 0
const ONLINE_LEAVE_ROOM_BUTTON := 1

# Meta Horizon-style palette: neutral gray panels and flat controls, white
# type, muted secondary labels, and blue only as the hover/selected accent.
const COLOR_PANEL := Color(0.18, 0.185, 0.20)
const COLOR_SURFACE := Color(0.28, 0.285, 0.30)
const COLOR_SURFACE_DIM := Color(0.225, 0.23, 0.245)
const COLOR_SURFACE_HOVER := Color(0.20, 0.50, 1.0)
const COLOR_TRACK := Color(0.115, 0.12, 0.13)
const COLOR_MODAL := Color(0.225, 0.23, 0.245)
const COLOR_ACCENT := Color(0.145, 0.42, 0.92)
const COLOR_ACCENT_HOVER := Color(0.30, 0.60, 1.0)
const COLOR_TEXT := Color(0.945, 0.957, 0.973)
const COLOR_TEXT_MUTED := Color(0.68, 0.70, 0.73)
const COLOR_DANGER := Color(0.94, 0.33, 0.35)
const COLOR_LOCK := Color(0.78, 0.82, 0.88)
const FLAT_UI_SHADER = preload("res://shaders/flat_ui_rect.gdshader")
const UI_FONT = preload("res://assets/fonts/NotoSansCJKsc-Regular.otf")

# These values are intentionally independent from the active game. Changing
# an option applies it only when main handles a start/online request.
var difficulty_level: int = 2:
	set(value):
		difficulty_level = clampi(value, 1, DIFFICULTY_KEYS.size())
		_refresh_options()
var games_to_win: int = 1:
	set(value):
		games_to_win = value if value in MATCH_WINS else 1
		_refresh_options()
var hand_name: String = "right":
	set(value):
		hand_name = value if value in HAND_NAMES else "right"
		_refresh_options()
var pingball_mode: int = 0:
	set(value):
		pingball_mode = clampi(value, 0, PINGBALL_KEYS.size() - 1)
		_refresh_online_options()
var voice_enabled: bool = true:
	set(value):
		voice_enabled = value
		_refresh_online_options()
var room_password: String = "":
	set(value):
		room_password = value.left(OnlineProtocol.MAX_PASSWORD_LENGTH)
		_refresh_create_password()

var _human: HumanPlayer
var _font: Font
var debug_logger: Node = null
var _diag_enabled := OnlineSecurity.diag_enabled()
var _page := Page.MODE
var _online_tab: int = OnlineTab.CREATE
var _menu_open := false
var _restarting := false

var _mode_page: Node3D
var _single_page: Node3D
var _online_page: Node3D
var _online_result_page: Node3D
var _buttons: Array = []
var _page_buttons := {Page.MODE: [], Page.SINGLE: [], Page.ONLINE: [],
	Page.ONLINE_RESULT: []}
var _rays: Array[MeshInstance3D] = []
var _dots: Array[MeshInstance3D] = []
var _hovered: Array[int] = [-1, -1]
var _hover_applied: Array[int] = [-1, -1]
var _pressed_last: Array[bool] = [true, true]
var _release_armed: Array[bool] = [false, false]
# Cache the tracked controllers: rebuilding these arrays every rendered menu
# frame is unnecessary and the references only change when the hand changes.
var _aims: Array[XRController3D] = []
var _controllers: Array[XRController3D] = []

var _title: Label3D
var _start_label: Label3D
var _option_labels: Array[Label3D] = []
var _online_title: Label3D
var _online_option_labels: Array[Label3D] = []
var _online_result_title: Label3D
var _online_common_buttons: Array = []
var _online_create_buttons: Array = []
var _online_join_buttons: Array = []
var _online_join_control_buttons: Array = []
var _online_tab_create_button: Dictionary = {}
var _online_tab_join_button: Dictionary = {}
var _online_create_root: Node3D
var _online_join_root: Node3D
var _room_list_root: Node3D
var _room_empty_label: Label3D
var _room_status_label: Label3D
var _room_page_label: Label3D
var _room_prev_button: Dictionary = {}
var _room_next_button: Dictionary = {}
var _create_password_label: Label3D

var _password_modal: Node3D
var _password_modal_title: Label3D
var _password_modal_room: Label3D
var _password_modal_error: Label3D
var _password_modal_field: Label3D
var _password_modal_hint: Label3D
var _password_buttons: Array = []
var _password_input_layer: CanvasLayer
var _password_input: LineEdit
var _password_editing := false
var _password_mode := ""
var _password_room := 0
# Only commit a create-room password on 确认; cancelling must restore the value
# that was already configured.
var _password_draft := ""

var _room_list: Array = []
var _room_page := 0
var _room_list_pending := false
var _room_list_pending_since_us := 0
var _room_list_next_us := 0
var _lobby_retry_us := 0
var _room_list_status := ""
var _lobby_session: OnlineSession
var _relay_host := "127.0.0.1"
var _relay_port := OnlineSecurity.DEFAULT_PORT
var _lock_texture: ImageTexture
var _arrow_left_texture: ImageTexture
var _arrow_right_texture: ImageTexture
var _back_arrow_texture: ImageTexture
var _localized_labels: Array = []
var _localized_buttons: Array = []
var _online_result_custom := ""


func _ready() -> void:
	# Positive local Z faces -X and tilts upward toward the player's eyes.
	transform = Transform3D(PLAYER_FACING_BASIS * Basis(Vector3.RIGHT, deg_to_rad(-12.0)), MENU_POSITION)
	scale = Vector3.ONE * MENU_SCALE
	_build_menu()
	_build_pointers()
	_refresh_options()
	_refresh_online_options()
	visible = _menu_open


func configure(human: HumanPlayer) -> void:
	_human = human
	_aims.clear()
	_controllers.clear()
	_diag("CONFIGURE", "hand=%s difficulty=%d wins=%d pingball=%d voice=%s" % [
		hand_name, difficulty_level, games_to_win, pingball_mode, voice_enabled])


func _cache_hand_nodes() -> void:
	if not is_instance_valid(_human):
		return
	if _aims.is_empty() and is_instance_valid(_human.left_aim) \
			and is_instance_valid(_human.right_aim):
		_aims = [_human.left_aim, _human.right_aim]
		_controllers = [_human.left_controller, _human.right_controller]


func _diag(tag: String, detail: String) -> void:
	if not _diag_enabled:
		return
	print("MENU_DIAG ", tag, " | ", detail)
	if debug_logger != null and debug_logger.has_method("log_external"):
		debug_logger.log_external("MENU_" + tag, detail)


func _menu_state_text() -> String:
	return "page=%d tab=%d menu_open=%s visible=%s password_editing=%s difficulty=%d wins=%d hand=%s pingball=%d voice=%s relay=%s" % [
		_page, _online_tab, _menu_open, visible, _password_editing, difficulty_level,
		games_to_win, hand_name, pingball_mode, voice_enabled,
		"%s:%d" % [_relay_host, _relay_port]]


func _page_name(page: int) -> String:
	var names := Page.keys()
	return names[page] if page >= 0 and page < names.size() else "UNKNOWN"


func set_relay_endpoint(endpoint: String) -> void:
	var parsed := OnlineSecurity.parse_endpoint(endpoint, OnlineSecurity.DEFAULT_PORT)
	_relay_host = str(parsed["host"])
	_relay_port = int(parsed["port"])
	_diag("RELAY_ENDPOINT", "endpoint=%s" % endpoint)


func set_online_result_title(text_value: String) -> void:
	_online_result_custom = text_value
	if _online_result_title != null:
		_online_result_title.text = text_value if not text_value.is_empty() else I18n.t("notice.match_lost")


func refresh_locale() -> void:
	for entry in _localized_labels:
		var label: Label3D = entry["label"]
		if is_instance_valid(label):
			label.text = I18n.t(entry["key"])
	for button in _localized_buttons:
		var key := str(button.get("caption_key", ""))
		if not key.is_empty():
			var translated := I18n.t(key)
			button["caption"] = translated
			var label: Label3D = button.get("label")
			if is_instance_valid(label):
				label.text = translated
	if not _online_result_custom.is_empty():
		set_online_result_title(_online_result_custom)
	elif _online_result_title != null:
		_online_result_title.text = I18n.t("notice.match_lost")
	_refresh_options()
	_refresh_online_options()
	_rebuild_room_rows()
	_refresh_join_status()


func show_menu(restarting: bool = false, page: int = -1) -> void:
	_close_password_input("show_menu")
	_diag("SHOW", "restarting=%s requested_page=%d %s" % [restarting, page, _menu_state_text()])
	_restarting = restarting
	_menu_open = true
	visible = true
	# A controller may already be holding trigger/grip when the menu opens.
	# Each tracked hand must first report a release before it can click.
	_pressed_last = [true, true]
	_release_armed = [false, false]
	_hovered = [-1, -1]
	if restarting:
		_show_page(Page.SINGLE)
	elif page >= 0:
		_show_page(page as Page)
	else:
		_show_page(Page.MODE)
	_refresh_options()
	_refresh_online_options()
	_refresh_hover()
	menu_visibility_changed.emit(true)


func hide_menu() -> void:
	_close_password_input("hide_menu")
	_close_lobby()
	_diag("HIDE", _menu_state_text())
	_menu_open = false
	visible = false
	_hovered = [-1, -1]
	_refresh_hover()
	for ray in _rays:
		ray.visible = false
	for dot in _dots:
		dot.visible = false
	menu_visibility_changed.emit(false)


func is_menu_visible() -> bool:
	return _menu_open and visible


func get_page() -> int:
	return _page


func get_online_tab() -> int:
	return _online_tab


func get_difficulty_level() -> int:
	return difficulty_level


func get_games_to_win() -> int:
	return games_to_win


func get_hand_name() -> String:
	return hand_name


func get_pingball_mode() -> int:
	return pingball_mode


func get_voice_enabled() -> bool:
	return voice_enabled


func get_room_password() -> String:
	return room_password


func set_room_password(value: String) -> void:
	room_password = value


func set_online_tab(tab: int) -> void:
	_set_online_tab(tab)


func get_room_list() -> Array:
	return _room_list


func get_option_values() -> Dictionary:
	return {"difficulty_level": difficulty_level, "games_to_win": games_to_win,
		"hand_name": hand_name, "pingball_mode": pingball_mode,
		"voice_enabled": voice_enabled, "room_password": room_password}


func cycle_option(row: int, direction: int) -> void:
	var step := signi(direction)
	match row:
		0:
			difficulty_level = wrapi(difficulty_level - 1 + step, 0, DIFFICULTY_KEYS.size()) + 1
		1:
			var index := MATCH_WINS.find(games_to_win)
			games_to_win = MATCH_WINS[wrapi(index + step, 0, MATCH_WINS.size())]
		2:
			var index := HAND_NAMES.find(hand_name)
			hand_name = HAND_NAMES[wrapi(index + step, 0, HAND_NAMES.size())]


func cycle_online_option(row: int, direction: int) -> void:
	var step := signi(direction)
	_diag("OPTION_CYCLE", "row=%d direction=%d before=%s" % [row, direction, _menu_state_text()])
	match row:
		0:
			var index := MATCH_WINS.find(games_to_win)
			games_to_win = MATCH_WINS[wrapi(index + step, 0, MATCH_WINS.size())]
		1:
			var index := HAND_NAMES.find(hand_name)
			hand_name = HAND_NAMES[wrapi(index + step, 0, HAND_NAMES.size())]
		2:
			# Password is edited through the password dialog, not arrow cycling.
			pass
		3:
			pingball_mode = wrapi(pingball_mode + step, 0, PINGBALL_KEYS.size())
		4:
			voice_enabled = not voice_enabled
	_diag("OPTION_CHANGED", "row=%d direction=%d after=%s" % [row, direction, _menu_state_text()])


func _active_panel_size() -> Vector2:
	match _page:
		Page.MODE:
			return MODE_PANEL_SIZE
		Page.SINGLE:
			return PANEL_SIZE
		Page.ONLINE:
			return ONLINE_PANEL_SIZE
		Page.ONLINE_RESULT:
			return RESULT_PANEL_SIZE
	return PANEL_SIZE


# Pure geometry hit testing also makes the menu testable without XR tracking.
# Returned local_point uses the panel's X/Y coordinates (Y points upward).
func intersect_ray(world_origin: Vector3, world_direction: Vector3) -> Dictionary:
	if world_direction.length_squared() < 0.000001:
		return {}
	var direction := world_direction.normalized()
	var inverse := global_transform.affine_inverse()
	var local_origin := inverse * world_origin
	var local_direction := inverse.basis * direction
	# Only the readable face accepts clicks, and parallel rays cannot hit it.
	if local_origin.z <= HIT_PLANE_Z or local_direction.z >= -0.00001:
		return {}
	var distance := (HIT_PLANE_Z - local_origin.z) / local_direction.z
	if distance < 0.0 or distance > MAX_RAY_DISTANCE:
		return {}
	var local_hit := local_origin + local_direction * distance
	var panel_size := _active_panel_size()
	if absf(local_hit.x) > panel_size.x * 0.5 or absf(local_hit.y) > panel_size.y * 0.5:
		return {}
	var point := Vector2(local_hit.x, local_hit.y)
	# The menu is scaled down; convert the hit back to world space so the
	# pointer dot/beam lands exactly on the panel instead of overshooting.
	var world_point := global_transform * local_hit
	return {"world_point": world_point,
		"local_point": point, "distance": world_origin.distance_to(world_point),
		"button": get_button_at(point)}


func get_button_at(local_point: Vector2) -> int:
	for index in range(_buttons.size()):
		var bounds: Rect2 = _buttons[index]["bounds"]
		if bounds.has_point(local_point):
			return index
	return -1


func _process(_delta: float) -> void:
	if not is_menu_visible():
		return
	_update_lobby_poll()
	_cache_hand_nodes()
	if _aims.size() != 2:
		return
	var activated := false
	for hand in range(2):
		var aim: XRController3D = _aims[hand]
		var controller: XRController3D = _controllers[hand]
		if not is_instance_valid(aim) or not is_instance_valid(controller) \
				or not aim.get_is_active() or not controller.get_is_active():
			_hide_pointer(hand)
			_release_armed[hand] = false
			_pressed_last[hand] = true
			continue
		var origin := aim.global_position
		var direction := -aim.global_basis.z.normalized()
		var hit := intersect_ray(origin, direction)
		_hovered[hand] = int(hit.get("button", -1))
		_update_pointer(hand, origin, direction, hit)
		var pressed := _selection_pressed(controller, _pressed_last[hand])
		if not pressed:
			_release_armed[hand] = true
		var press_edge := pressed and not _pressed_last[hand] and _release_armed[hand]
		_pressed_last[hand] = pressed
		if press_edge and _hovered[hand] >= 0 and not activated:
			activated = true
			_activate_button(_hovered[hand])
			# hide_menu happens before emitting start_requested. Stop immediately
			# so a second hand cannot also start/restart in this frame.
			if not is_menu_visible():
				return
	if _hovered != _hover_applied:
		_refresh_hover()


func _selection_pressed(controller: XRController3D, was_pressed: bool) -> bool:
	# Hysteresis prevents analogue trigger noise from generating extra edges.
	var threshold := 0.35 if was_pressed else 0.65
	return controller.get_float("trigger") > threshold \
		or controller.get_float("grip") > threshold \
		or controller.is_button_pressed("trigger_click") \
		or controller.is_button_pressed("grip_click")


func _activate_button(index: int) -> void:
	if index < 0 or index >= _buttons.size():
		return
	var button: Dictionary = _buttons[index]
	var action := str(button.get("action", ""))
	match action:
		"mode_single":
			_show_page(Page.SINGLE)
		"mode_online":
			_show_page(Page.ONLINE)
		"mode_quit":
			hide_menu()
			quit_requested.emit()
		"single_back":
			_show_page(Page.MODE)
		"single_start":
			# Main must block serving until controller release before unpausing
			# the human. Emitting synchronously lets it do so in this input frame.
			hide_menu()
			start_requested.emit(games_to_win, hand_name)
		"cycle_option":
			cycle_option(int(button.get("row", 0)), int(button.get("direction", 1)))
		"online_back":
			_show_page(Page.MODE)
		"online_tab_create":
			_set_online_tab(OnlineTab.CREATE)
		"online_tab_join":
			_set_online_tab(OnlineTab.JOIN)
		"online_cycle":
			cycle_online_option(int(button.get("row", 0)), int(button.get("direction", 1)))
		"edit_password":
			_open_password_input("create", 0, "")
		"create_room":
			_request_create()
		"join_room":
			_request_join(int(button.get("room", 0)))
		"refresh_rooms":
			_request_room_list(true)
		"room_page_prev":
			_set_room_page(_room_page - 1)
		"room_page_next":
			_set_room_page(_room_page + 1)
		"password_cancel":
			_close_password_input("cancel")
		"password_confirm":
			_confirm_password()
		"online_restart":
			hide_menu()
			online_restart_requested.emit()
		"online_leave":
			hide_menu()
			online_leave_room_requested.emit()


func _show_page(page: int) -> void:
	if page != Page.ONLINE:
		_close_password_input("page_change")
		_close_lobby()
	var old_page := _page
	_page = page as Page
	_diag("PAGE", "old=%s new=%s %s" % [_page_name(old_page), _page_name(page), _menu_state_text()])
	if _mode_page != null:
		_mode_page.visible = page == Page.MODE
	if _single_page != null:
		_single_page.visible = page == Page.SINGLE
	if _online_page != null:
		_online_page.visible = page == Page.ONLINE
	if _online_result_page != null:
		_online_result_page.visible = page == Page.ONLINE_RESULT
	if page == Page.ONLINE:
		_set_online_tab(_online_tab)
	else:
		_buttons = _page_buttons[page]
	_hovered = [-1, -1]
	_refresh_hover()


func _refresh_options() -> void:
	if _option_labels.size() != 3:
		return
	_option_labels[0].text = I18n.t(DIFFICULTY_KEYS[difficulty_level - 1])
	_option_labels[1].text = I18n.t(MATCH_KEYS[MATCH_WINS.find(games_to_win)])
	_option_labels[2].text = I18n.t(HAND_KEYS[HAND_NAMES.find(hand_name)])
	if _title != null:
		_title.text = I18n.t("menu.single_title_paused") if _restarting else I18n.t("menu.single_title")
	if _start_label != null:
		var start_text := I18n.t("menu.restart") if _restarting else I18n.t("menu.start")
		_start_label.text = start_text
		for button in _page_buttons.get(Page.SINGLE, []):
			if button.get("label") == _start_label:
				button["caption"] = start_text
	_refresh_online_options()


func _refresh_online_options() -> void:
	if _online_option_labels.size() != 4:
		return
	_online_option_labels[0].text = I18n.t(MATCH_KEYS[MATCH_WINS.find(games_to_win)])
	_online_option_labels[1].text = I18n.t(HAND_KEYS[HAND_NAMES.find(hand_name)])
	_online_option_labels[2].text = I18n.t(PINGBALL_KEYS[pingball_mode])
	_online_option_labels[3].text = I18n.t(VOICE_KEYS[0 if voice_enabled else 1])
	if _online_title != null:
		_online_title.text = I18n.t("menu.online_title")
	_refresh_create_password()


func _refresh_create_password() -> void:
	if _create_password_label == null:
		return
	if room_password.is_empty():
		_create_password_label.text = I18n.t("menu.password_none")
	elif _password_editing and _password_mode == "create":
		_create_password_label.text = _masked_password(room_password)
	else:
		_create_password_label.text = I18n.t("menu.password_set")


func _set_online_tab(tab: int) -> void:
	var next_tab: int = tab if tab == OnlineTab.CREATE or tab == OnlineTab.JOIN else int(OnlineTab.CREATE)
	_online_tab = next_tab
	if _online_create_root != null:
		_online_create_root.visible = _online_tab == OnlineTab.CREATE
	if _online_join_root != null:
		_online_join_root.visible = _online_tab == OnlineTab.JOIN
	_refresh_online_tab_styles()
	_refresh_online_buttons()
	if _page == Page.ONLINE:
		_buttons = _page_buttons[Page.ONLINE]
		_hovered = [-1, -1]
		_refresh_hover()
	if _online_tab == OnlineTab.JOIN:
		_ensure_lobby()
		_request_room_list(false)
	else:
		_close_lobby()
	_diag("TAB", "tab=%d %s" % [_online_tab, _menu_state_text()])


func _refresh_online_tab_styles() -> void:
	var create_selected := _online_tab == OnlineTab.CREATE
	# Selected tabs are the one place where blue stays visible at rest; the
	# other tab stays neutral gray until hovered. This makes the current mode
	# readable without turning every ordinary button blue.
	if create_selected:
		_apply_button_style(_online_tab_create_button, COLOR_ACCENT, COLOR_ACCENT_HOVER)
		_apply_button_style(_online_tab_join_button, COLOR_TRACK, COLOR_SURFACE)
	else:
		_apply_button_style(_online_tab_create_button, COLOR_TRACK, COLOR_SURFACE)
		_apply_button_style(_online_tab_join_button, COLOR_ACCENT, COLOR_ACCENT_HOVER)
	var create_label: Label3D = _online_tab_create_button.get("label")
	var join_label: Label3D = _online_tab_join_button.get("label")
	if create_label != null:
		create_label.modulate = COLOR_TEXT if create_selected else COLOR_TEXT_MUTED
	if join_label != null:
		join_label.modulate = COLOR_TEXT if not create_selected else COLOR_TEXT_MUTED
	# The tab styles write the base colour directly; re-apply the hover tint so a
	# hovered tab does not stay visually unselected.
	_refresh_hover()


func _refresh_online_buttons() -> void:
	if _page_buttons.is_empty():
		return
	var content: Array = _online_create_buttons if _online_tab == OnlineTab.CREATE \
			else _online_join_buttons + _online_join_control_buttons
	_page_buttons[Page.ONLINE] = _online_common_buttons + content
	if _page == Page.ONLINE and _password_modal != null and not _password_modal.visible:
		_buttons = _page_buttons[Page.ONLINE]


func _request_create() -> void:
	var password := room_password.left(OnlineProtocol.MAX_PASSWORD_LENGTH)
	_close_lobby()
	_diag("CREATE", "password_len=%d %s" % [password.length(), _menu_state_text()])
	hide_menu()
	online_host_requested.emit(games_to_win, hand_name, password)


func _request_join(room_code: int) -> void:
	if room_code < 1000 or room_code > 9999:
		return
	if _room_has_password(room_code):
		_open_password_input("join", room_code, "")
		return
	_emit_join(room_code, "")


func _emit_join(room_code: int, password: String) -> void:
	_diag("JOIN", "room=%04d password_len=%d %s" % [room_code, password.length(), _menu_state_text()])
	_close_password_input("join_submit")
	_close_lobby()
	hide_menu()
	online_join_requested.emit(games_to_win, hand_name, room_code, password)


func _room_has_password(room_code: int) -> bool:
	for entry in _room_list:
		if int(entry.get("code", 0)) == room_code:
			return bool(entry.get("has_password", false))
	return false


func reopen_join_password(room_code: int, message: String) -> void:
	if not is_menu_visible():
		show_menu(false, Page.ONLINE)
	_set_online_tab(OnlineTab.JOIN)
	_open_password_input("join", room_code, message)


func _set_room_page(page: int) -> void:
	var page_count := maxi(1, ceili(float(_room_list.size()) / float(ROOM_PAGE_SIZE)))
	_room_page = clampi(page, 0, page_count - 1)
	_rebuild_room_rows()


# ---- lobby room list -------------------------------------------------------

func _ensure_lobby() -> void:
	if _lobby_session == null:
		_lobby_session = OnlineSession.new()
		_lobby_session.name = "MenuLobbySession"
		add_child(_lobby_session)
		_lobby_session.room_list_received.connect(_on_room_list_received)
	if not _lobby_session.is_lobby_active():
		var now := Time.get_ticks_usec()
		if now < _lobby_retry_us:
			return
		_lobby_retry_us = now + 2_000_000
		if _lobby_session.connect_lobby(_relay_host, _relay_port):
			_room_list_pending = false
			_room_list_next_us = 0


func _close_lobby() -> void:
	if _lobby_session != null and _lobby_session.is_lobby_active():
		_lobby_session.close()
	_room_list_pending = false
	_lobby_retry_us = 0


func _request_room_list(force: bool) -> void:
	if _page != Page.ONLINE or _online_tab != OnlineTab.JOIN:
		return
	_ensure_lobby()
	if _lobby_session == null or not _lobby_session.is_lobby_active():
		return
	var now := Time.get_ticks_usec()
	if not force and now < _room_list_next_us:
		return
	_room_list_next_us = now + 2_000_000
	if _lobby_session.request_room_list():
		if not _room_list_pending:
			_room_list_pending = true
			_room_list_pending_since_us = now
		if _room_list.size() == 0 and _room_list_status.is_empty():
			_room_list_status = I18n.t("menu.fetching_rooms")
			_refresh_join_status()


func _update_lobby_poll() -> void:
	if _page != Page.ONLINE or _online_tab != OnlineTab.JOIN:
		return
	if _lobby_session == null or not _lobby_session.is_lobby_active():
		_ensure_lobby()
		if _lobby_session == null or not _lobby_session.is_lobby_active():
			return
	var now := Time.get_ticks_usec()
	if _room_list_pending and now - _room_list_pending_since_us > 3_000_000:
		_room_list_pending = false
		_room_list_status = I18n.t("menu.relay_unreachable")
		_refresh_join_status()
	if now >= _room_list_next_us:
		_request_room_list(false)


func _on_room_list_received(rooms: Array) -> void:
	var previous: Array = _room_list.duplicate(true)
	var previous_page := _room_page
	var next: Array = []
	for entry in rooms:
		var code := int(entry.get("code", 0))
		if code < 1000 or code > 9999:
			continue
		next.append({"code": code,
			"has_password": bool(entry.get("has_password", false)),
			"players": clampi(int(entry.get("players", 1)), 1, 2)})
	_room_list_pending = false
	_room_list_status = I18n.tf("menu.rooms_found", [next.size()]) if not next.is_empty() else ""
	if next == previous:
		_refresh_join_status()
		return
	_room_list = next
	_room_page = previous_page
	_rebuild_room_rows()
	_refresh_join_status()


func set_room_list(rooms: Array) -> void:
	_on_room_list_received(rooms)


func _rebuild_room_rows() -> void:
	if _room_list_root == null:
		return
	for child in _room_list_root.get_children():
		_room_list_root.remove_child(child)
		child.queue_free()
	_online_join_buttons.clear()
	var page_count := maxi(1, ceili(float(_room_list.size()) / float(ROOM_PAGE_SIZE)))
	_room_page = clampi(_room_page, 0, page_count - 1)
	var start := _room_page * ROOM_PAGE_SIZE
	var end := mini(start + ROOM_PAGE_SIZE, _room_list.size())
	for index in range(start, end):
		var entry: Dictionary = _room_list[index]
		var row_y := 0.175 - float(index - start) * 0.092
		_add_room_row(_room_list_root, entry, row_y)
	if _room_empty_label != null:
		_room_empty_label.visible = _room_list.is_empty()
	if _room_page_label != null:
		_room_page_label.text = "%d / %d" % [_room_page + 1, page_count]
	_apply_button_style(_room_prev_button,
			COLOR_SURFACE if _room_page > 0 else COLOR_TRACK,
			COLOR_SURFACE_HOVER if _room_page > 0 else COLOR_TRACK)
	_apply_button_style(_room_next_button,
			COLOR_SURFACE if _room_page + 1 < page_count else COLOR_TRACK,
			COLOR_SURFACE_HOVER if _room_page + 1 < page_count else COLOR_TRACK)
	_refresh_online_buttons()
	_refresh_hover()


func _add_room_row(parent: Node3D, entry: Dictionary, row_y: float) -> void:
	var room_code := int(entry.get("code", 0))
	var caption := I18n.tf("menu.room_row", [room_code])
	var mesh := _add_rounded_rect(parent, "Room%d" % room_code, Vector2(0.0, row_y),
			Vector2(0.90, 0.080), COLOR_SURFACE, 0.022, DRAW_ORDER_CONTROL)
	var label := _add_label(parent, caption, Vector2(-0.20, row_y), 20,
			COLOR_TEXT)
	_add_label(parent, "%d/2" % int(entry.get("players", 1)),
			Vector2(0.26, row_y), 14, COLOR_TEXT_MUTED)
	var material: ShaderMaterial = mesh.material_override
	var button := {"bounds": Rect2(Vector2(-0.45, row_y - 0.040), Vector2(0.90, 0.080)),
		"material": material, "action": "join_room", "row": -1, "direction": 0,
		"caption": caption, "node": mesh, "label": label,
		"room": room_code, "base_color": COLOR_SURFACE,
		"hover_color": COLOR_SURFACE_HOVER}
	_online_join_buttons.append(button)
	if bool(entry.get("has_password", false)):
		_add_lock_icon(parent, Vector2(0.415, row_y))


func _refresh_join_status() -> void:
	if _room_status_label == null:
		return
	if not _room_list_status.is_empty():
		_room_status_label.text = _room_list_status
	elif _room_list.is_empty():
		_room_status_label.text = I18n.t("menu.rooms_empty_hint")
	else:
		_room_status_label.text = I18n.t("menu.rooms_select_hint")


func _add_lock_icon(parent: Node3D, center: Vector2) -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2(0.022, 0.022)
	var icon := MeshInstance3D.new()
	icon.name = "PasswordLock"
	icon.mesh = quad
	icon.material_override = _make_icon_material(_get_lock_texture(), COLOR_LOCK)
	icon.position = Vector3(center.x, center.y, 0.0)
	icon.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(icon)


func _get_lock_texture() -> ImageTexture:
	if _lock_texture != null:
		return _lock_texture
	var image := Image.create(32, 32, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	for y in range(32):
		for x in range(32):
			var ring := Vector2(x - 16.0, y - 13.5).length()
			var in_shackle := y <= 15 and ring >= 5.2 and ring <= 8.2
			var in_body := x >= 6 and x <= 26 and y >= 14 and y <= 27
			var in_keyhole := Vector2(x - 16.0, y - 20.0).length() < 2.2
			if (in_shackle or in_body) and not in_keyhole:
				image.set_pixel(x, y, Color.WHITE)
	_lock_texture = ImageTexture.create_from_image(image)
	return _lock_texture


# ---- password dialog -------------------------------------------------------

func _build_password_dialog() -> void:
	_password_modal = Node3D.new()
	_password_modal.name = "PasswordDialog"
	_password_modal.visible = false
	# The password dialog is a separate panel, so it may sit in front of the
	# page as a whole. Everything inside it still shares one local plane.
	_password_modal.position.z = MODAL_PLANE_Z
	add_child(_password_modal)
	_add_rounded_rect(_password_modal, "PasswordShadow", Vector2.ZERO,
			Vector2(1.22, 1.12), Color(0.04, 0.045, 0.055), 0.034, DRAW_ORDER_PANEL)
	_add_rounded_rect(_password_modal, "PasswordBackdrop", Vector2.ZERO,
			Vector2(1.18, 1.08), COLOR_MODAL, 0.030, DRAW_ORDER_TRACK)
	_password_modal_title = _add_label(_password_modal, I18n.t("menu.password_set_title"), Vector2(0.0, 0.30), 28,
			COLOR_TEXT)
	_password_modal_room = _add_label(_password_modal, "", Vector2(0.0, 0.225), 17,
			COLOR_TEXT_MUTED)
	_password_modal_error = _add_label(_password_modal, "", Vector2(0.0, 0.16), 15,
			COLOR_DANGER)
	_add_rounded_rect(_password_modal, "PasswordField", Vector2(0.0, 0.04),
			Vector2(0.72, 0.15), COLOR_TRACK, 0.028, DRAW_ORDER_CONTROL)
	_password_modal_field = _add_label(_password_modal, "", Vector2(0.0, 0.04), 24,
			COLOR_TEXT)
	_password_modal_hint = _add_label(_password_modal, "", Vector2(0.0, -0.08), 14,
			COLOR_TEXT_MUTED)
	_password_buttons.clear()
	_add_button(_password_modal, _password_buttons, "PasswordCancel", Vector2(-0.17, -0.28),
			Vector2(0.28, 0.085), I18n.t("menu.cancel"), 18, "password_cancel", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.cancel")
	_add_button(_password_modal, _password_buttons, "PasswordConfirm", Vector2(0.17, -0.28),
			Vector2(0.28, 0.085), I18n.t("menu.confirm"), 18, "password_confirm", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.confirm")

	_password_input_layer = CanvasLayer.new()
	_password_input_layer.name = "PasswordKeyboardLayer"
	_password_input_layer.layer = 20
	_password_input_layer.visible = false
	add_child(_password_input_layer)
	_password_input = LineEdit.new()
	_password_input.name = "PasswordInput"
	_password_input.virtual_keyboard_enabled = true
	_password_input.virtual_keyboard_show_on_focus = true
	_password_input.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_DEFAULT
	_password_input.focus_mode = Control.FOCUS_ALL
	_password_input.max_length = OnlineProtocol.MAX_PASSWORD_LENGTH
	_password_input.secret = true
	_password_input.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_password_input.modulate = Color(1, 1, 1, 0)
	_password_input.anchor_left = 0.0
	_password_input.anchor_top = 0.0
	_password_input.anchor_right = 0.0
	_password_input.anchor_bottom = 0.0
	_password_input.offset_left = -4.0
	_password_input.offset_top = -4.0
	_password_input.offset_right = -1.0
	_password_input.offset_bottom = -1.0
	_password_input.add_theme_font_override("font", _font)
	_password_input.add_theme_font_size_override("font_size", 30)
	_password_input.text_changed.connect(_on_password_text_changed)
	_password_input.text_submitted.connect(_on_password_submitted)
	_password_input_layer.add_child(_password_input)


func _open_password_input(mode: String, room_code: int, error: String) -> void:
	if _password_modal == null:
		return
	_password_mode = mode
	_password_room = room_code
	_password_editing = true
	_password_draft = room_password if mode == "create" else ""
	# Hide the page underneath while the modal is open. The dialog is a
	# separate panel; hiding page controls prevents any transparent-sorting
	# bleed through its opaque backdrop.
	if _page == Page.ONLINE and _online_page != null:
		_online_page.visible = false
	_password_modal.visible = true
	_password_modal_title.text = I18n.t("menu.password_set_title") if mode == "create" else I18n.t("menu.password_enter_title")
	_password_modal_room.text = I18n.t("menu.password_optional_desc") if mode == "create" \
			else I18n.tf("menu.password_required_desc", [room_code])
	_password_modal_hint.text = I18n.tf("menu.password_create_hint", [OnlineProtocol.MAX_PASSWORD_LENGTH]) if mode == "create" \
			else I18n.t("menu.password_join_hint")
	_password_input.text = _password_draft
	_password_input_layer.visible = true
	_password_input.grab_focus()
	_password_input.select_all()
	_on_password_text_changed(_password_input.text)
	# Set the error after the text change callback, which intentionally clears
	# stale validation errors while typing.
	_password_modal_error.text = error
	if OS.has_feature("android"):
		DisplayServer.virtual_keyboard_show(_password_input.text, Rect2i(),
				DisplayServer.KEYBOARD_TYPE_DEFAULT, OnlineProtocol.MAX_PASSWORD_LENGTH)
	_buttons = _password_buttons
	_hovered = [-1, -1]
	_refresh_hover()
	_diag("PASSWORD_OPEN", "mode=%s room=%04d %s" % [mode, room_code, _menu_state_text()])


func _close_password_input(reason: String = "") -> void:
	if _password_modal == null or not _password_modal.visible:
		_password_editing = false
		_password_draft = ""
		return
	_diag("PASSWORD_CLOSE", "reason=%s mode=%s room=%04d %s" % [
		reason, _password_mode, _password_room, _menu_state_text()])
	_password_editing = false
	_password_draft = ""
	_password_modal.visible = false
	if _page == Page.ONLINE and _online_page != null:
		_online_page.visible = true
	if _password_input_layer != null:
		_password_input_layer.visible = false
	if _password_input != null:
		_password_input.text = ""
		_password_input.release_focus()
	if OS.has_feature("android"):
		DisplayServer.virtual_keyboard_hide()
	if _page == Page.ONLINE:
		_refresh_online_buttons()
		_buttons = _page_buttons[Page.ONLINE]
	_refresh_create_password()
	_refresh_hover()


func _on_password_text_changed(new_text: String) -> void:
	var sanitized := new_text.strip_edges().left(OnlineProtocol.MAX_PASSWORD_LENGTH)
	if sanitized != new_text:
		_password_input.text = sanitized
		_password_input.caret_column = sanitized.length()
	if _password_modal_field != null:
		_password_modal_field.text = _masked_password(sanitized) if not sanitized.is_empty() \
				else (I18n.t("menu.password_empty_field") if _password_mode == "create" else "")
	if _password_modal_error != null and not _password_modal_error.text.is_empty():
		_password_modal_error.text = ""
	_password_draft = sanitized


func _masked_password(value: String) -> String:
	return "•".repeat(value.length())


func _on_password_submitted(_text: String) -> void:
	_confirm_password()


func _confirm_password() -> void:
	var value := _password_draft.strip_edges().left(OnlineProtocol.MAX_PASSWORD_LENGTH)
	if _password_mode == "create":
		room_password = value
		_close_password_input("saved")
		return
	if _password_mode != "join" or _password_room < 1000 or _password_room > 9999:
		return
	if value.is_empty() and _room_has_password(_password_room):
		_password_modal_error.text = I18n.t("menu.password_enter_error")
		return
	_emit_join(_password_room, value)

func is_password_input_visible() -> bool:
	return _password_modal != null and _password_modal.visible


func submit_password_for_test(text: String) -> void:
	_password_input.text = text
	_on_password_text_changed(text)
	_confirm_password()


func open_join_password_for_test(room_code: int) -> void:
	_open_password_input("join", room_code, "")


# ---- page construction -----------------------------------------------------

func _build_menu() -> void:
	_font = UI_FONT
	_mode_page = _make_page("ModePage")
	_single_page = _make_page("SinglePage")
	_online_page = _make_page("OnlinePage")
	_online_result_page = _make_page("OnlineResultPage")
	_build_mode_page(_mode_page)
	_build_single_page(_single_page)
	_build_online_page(_online_page)
	_build_online_result_page(_online_result_page)
	_build_password_dialog()
	# _show_page() applies the MODE page's visibility and button table.
	_show_page(Page.MODE)


func _make_page(page_name: String) -> Node3D:
	var page := Node3D.new()
	page.name = page_name
	add_child(page)
	return page


func _build_mode_page(page: Node3D) -> void:
	var buttons: Array = []
	_add_rounded_rect(page, "ModePanel", Vector2.ZERO, MODE_PANEL_SIZE, COLOR_PANEL,
			0.035, DRAW_ORDER_PANEL)
	_add_label(page, I18n.t("menu.title"), Vector2(0.0, 0.26), 32, COLOR_TEXT,
			HORIZONTAL_ALIGNMENT_CENTER, "menu.title")
	_add_label(page, I18n.t("menu.select_mode"), Vector2(0.0, 0.19), 17, COLOR_TEXT_MUTED,
			HORIZONTAL_ALIGNMENT_CENTER, "menu.select_mode")
	_add_button(page, buttons, "SinglePlayer", Vector2(0.0, 0.05), Vector2(0.92, 0.13),
			I18n.t("menu.mode_single"), 27, "mode_single", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.mode_single")
	_add_button(page, buttons, "OnlinePlay", Vector2(0.0, -0.10), Vector2(0.92, 0.13),
			I18n.t("menu.mode_online"), 27, "mode_online", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.mode_online")
	_add_button(page, buttons, "QuitGame", Vector2(0.0, -0.25), Vector2(0.92, 0.11),
			I18n.t("menu.mode_quit"), 27, "mode_quit", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.mode_quit")
	_page_buttons[Page.MODE] = buttons


func _build_single_page(page: Node3D) -> void:
	var buttons: Array = []
	_add_rounded_rect(page, "SinglePanel", Vector2.ZERO, PANEL_SIZE, COLOR_PANEL,
			0.035, DRAW_ORDER_PANEL)
	_title = _add_label(page, I18n.t("menu.single_title"), Vector2(0.0, 0.34), 31, COLOR_TEXT)
	var row_keys := ["menu.row_ai_level", "menu.row_match_format", "menu.row_hand"]
	for row in range(3):
		var row_y := 0.16 - float(row) * 0.145
		_add_rounded_rect(page, "OptionRow%d" % row, Vector2(OPTION_CONTROL_CENTER, row_y),
				Vector2(OPTION_CONTROL_WIDTH, OPTION_CAPSULE_HEIGHT), COLOR_SURFACE_DIM,
				OPTION_CAPSULE_HEIGHT * 0.5, DRAW_ORDER_TRACK)
		_add_label(page, I18n.t(row_keys[row]), Vector2(-CONTENT_HALF_WIDTH, row_y), 19,
				COLOR_TEXT_MUTED, HORIZONTAL_ALIGNMENT_LEFT, row_keys[row])
		_add_icon_button(page, buttons, "Previous%d" % row, Vector2(-0.1825, row_y),
				OPTION_BUTTON_DIAMETER, "cycle_option", -1, row, -1)
		_option_labels.append(_add_label(page, "", Vector2(OPTION_CONTROL_CENTER, row_y), 26,
				COLOR_TEXT))
		_add_icon_button(page, buttons, "Next%d" % row, Vector2(0.4025, row_y),
				OPTION_BUTTON_DIAMETER, "cycle_option", 1, row, 1)
	_start_label = _add_button(page, buttons, "Start", Vector2(0.0, -0.36),
			Vector2(0.92, 0.115), I18n.t("menu.start"), 25, "single_start", -1, 0,
			COLOR_ACCENT, COLOR_ACCENT_HOVER)
	_add_icon_button(page, buttons, "Back", Vector2(-0.40, 0.34), 0.10,
			"single_back", 0)
	_page_buttons[Page.SINGLE] = buttons


func _build_online_page(page: Node3D) -> void:
	_add_rounded_rect(page, "OnlinePanel", Vector2.ZERO, ONLINE_PANEL_SIZE,
			COLOR_PANEL, 0.035, DRAW_ORDER_PANEL)
	_online_title = _add_label(page, I18n.t("menu.online_title"), Vector2(0.0, 0.53), 30, COLOR_TEXT,
			HORIZONTAL_ALIGNMENT_CENTER, "menu.online_title")
	_online_common_buttons.clear()
	_add_icon_button(page, _online_common_buttons, "Back", Vector2(-0.40, 0.53), 0.10,
			"online_back", 0)
	_add_rounded_rect(page, "TabTrack", Vector2(0.0, 0.34), Vector2(0.92, 0.10),
			COLOR_TRACK, 0.022, DRAW_ORDER_TRACK)
	# 0.011 padding on every side of each tab inside the 0.92 x 0.10 track.
	_add_button(page, _online_common_buttons, "TabCreate", Vector2(-0.22725, 0.34),
			Vector2(0.4435, 0.078), I18n.t("menu.tab_create"), 17, "online_tab_create", -1, 0,
			COLOR_TRACK, COLOR_SURFACE_HOVER, -1.0, "menu.tab_create")
	_online_tab_create_button = _online_common_buttons[-1]
	_add_button(page, _online_common_buttons, "TabJoin", Vector2(0.22725, 0.34),
			Vector2(0.4435, 0.078), I18n.t("menu.tab_join"), 17, "online_tab_join", -1, 0,
			COLOR_TRACK, COLOR_SURFACE_HOVER, -1.0, "menu.tab_join")
	_online_tab_join_button = _online_common_buttons[-1]

	_online_create_root = Node3D.new()
	_online_create_root.name = "CreateTab"
	page.add_child(_online_create_root)
	_online_create_buttons.clear()
	_online_option_labels.clear()
	var row_y := [0.20, 0.055, -0.09, -0.235, -0.37]
	_add_option_row(_online_create_root, _online_create_buttons, "menu.row_match_format", row_y[0], 0)
	_add_option_row(_online_create_root, _online_create_buttons, "menu.row_hand", row_y[1], 1)
	_add_password_row(_online_create_root, _online_create_buttons, -0.09)
	_add_option_row(_online_create_root, _online_create_buttons, "menu.row_pingball", row_y[3], 3)
	_add_option_row(_online_create_root, _online_create_buttons, "menu.row_voice", row_y[4], 4)
	_add_button(_online_create_root, _online_create_buttons, "CreateRoom",
			Vector2(0.0, -0.50), Vector2(0.92, 0.095), I18n.t("menu.create_room"), 22, "create_room",
			-1, 0, COLOR_ACCENT, COLOR_ACCENT_HOVER, -1.0, "menu.create_room")

	_online_join_root = Node3D.new()
	_online_join_root.name = "JoinTab"
	page.add_child(_online_join_root)
	_add_rounded_rect(_online_join_root, "RoomListPanel", Vector2(0.0, -0.02),
			Vector2(0.92, 0.53), COLOR_TRACK, 0.028, DRAW_ORDER_TRACK)
	_room_list_root = Node3D.new()
	_room_list_root.name = "RoomList"
	_online_join_root.add_child(_room_list_root)
	_room_empty_label = _add_label(_online_join_root, I18n.t("menu.no_rooms"), Vector2(0.0, -0.02),
			18, COLOR_TEXT_MUTED, HORIZONTAL_ALIGNMENT_CENTER, "menu.no_rooms")
	_online_join_buttons.clear()
	_online_join_control_buttons.clear()
	_add_button(_online_join_root, _online_join_control_buttons, "RefreshRooms",
			Vector2(-0.33, -0.405), Vector2(0.22, 0.070), I18n.t("menu.refresh"), 15, "refresh_rooms",
			-1, 0, COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.refresh")
	_add_icon_button(_online_join_root, _online_join_control_buttons, "PrevPage",
			Vector2(0.02, -0.405), 0.065, "room_page_prev", -1)
	_room_prev_button = _online_join_control_buttons[-1]
	_room_page_label = _add_label(_online_join_root, "1 / 1", Vector2(0.14, -0.405),
			14, COLOR_TEXT_MUTED)
	_add_icon_button(_online_join_root, _online_join_control_buttons, "NextPage",
			Vector2(0.26, -0.405), 0.065, "room_page_next", 1)
	_room_next_button = _online_join_control_buttons[-1]
	_room_status_label = _add_label(_online_join_root, I18n.t("menu.fetching_rooms"), Vector2(0.0, -0.575),
			13, COLOR_TEXT_MUTED)
	_refresh_online_tab_styles()
	_set_online_tab(OnlineTab.CREATE)


func _add_option_row(parent: Node3D, buttons: Array, caption_key: String, row_y: float,
		row: int) -> void:
	_add_rounded_rect(parent, "OptionRow%d" % row, Vector2(OPTION_CONTROL_CENTER, row_y),
			Vector2(OPTION_CONTROL_WIDTH, OPTION_CAPSULE_HEIGHT), COLOR_SURFACE_DIM,
			OPTION_CAPSULE_HEIGHT * 0.5, DRAW_ORDER_TRACK)
	_add_label(parent, I18n.t(caption_key), Vector2(-CONTENT_HALF_WIDTH, row_y), 18,
			COLOR_TEXT_MUTED, HORIZONTAL_ALIGNMENT_LEFT, caption_key)
	_add_icon_button(parent, buttons, "Prev%d" % row, Vector2(-0.1825, row_y),
			OPTION_BUTTON_DIAMETER, "online_cycle", -1, row, -1)
	_online_option_labels.append(_add_label(parent, "", Vector2(OPTION_CONTROL_CENTER, row_y), 21,
			COLOR_TEXT))
	_add_icon_button(parent, buttons, "Next%d" % row, Vector2(0.4025, row_y),
			OPTION_BUTTON_DIAMETER, "online_cycle", 1, row, 1)


func _add_password_row(parent: Node3D, buttons: Array, row_y: float) -> void:
	_add_label(parent, I18n.t("menu.row_password"), Vector2(-CONTENT_HALF_WIDTH, row_y), 18,
			COLOR_TEXT_MUTED, HORIZONTAL_ALIGNMENT_LEFT, "menu.row_password")
	_create_password_label = _add_button(parent, buttons, "EditPassword",
			Vector2(OPTION_CONTROL_CENTER, row_y), Vector2(OPTION_CONTROL_WIDTH, OPTION_CAPSULE_HEIGHT),
			I18n.t("menu.password_none"), 18, "edit_password", -1, 0, COLOR_SURFACE_DIM, COLOR_SURFACE_HOVER,
			OPTION_CAPSULE_HEIGHT * 0.5)


func _build_online_result_page(page: Node3D) -> void:
	var buttons: Array = []
	_add_rounded_rect(page, "OnlineResultPanel", Vector2.ZERO, RESULT_PANEL_SIZE,
			COLOR_PANEL, 0.035, DRAW_ORDER_PANEL)
	_online_result_title = _add_label(page, I18n.t("notice.match_lost"), Vector2(0.0, 0.22), 31, COLOR_TEXT)
	_add_label(page, I18n.t("menu.online_result_subtitle"), Vector2(0.0, 0.15), 16, COLOR_TEXT_MUTED,
			HORIZONTAL_ALIGNMENT_CENTER, "menu.online_result_subtitle")
	_add_button(page, buttons, "RestartOnline", Vector2(0.0, 0.03), Vector2(0.92, 0.12),
			I18n.t("menu.online_rematch"), 24, "online_restart", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.online_rematch")
	_add_button(page, buttons, "LeaveOnlineRoom", Vector2(0.0, -0.13), Vector2(0.92, 0.12),
			I18n.t("menu.online_leave_room"), 24, "online_leave", -1, 0,
			COLOR_SURFACE, COLOR_SURFACE_HOVER, -1.0, "menu.online_leave_room")
	_add_label(page, I18n.t("menu.online_rematch_hint"), Vector2(0.0, -0.25), 14, COLOR_TEXT_MUTED,
			HORIZONTAL_ALIGNMENT_CENTER, "menu.online_rematch_hint")
	_page_buttons[Page.ONLINE_RESULT] = buttons


func _add_button(parent: Node3D, buttons: Array, node_name: String, center: Vector2,
		size: Vector2, caption: String, font_size: int = 20, action: String = "",
		row: int = -1, direction: int = 0,
		base_color: Color = COLOR_SURFACE, hover_color: Color = COLOR_SURFACE_HOVER,
		radius: float = -1.0, caption_key: String = "") -> Label3D:
	var corner_radius := minf(size.y * 0.28, 0.022) if radius < 0.0 else radius
	var mesh := _add_rounded_rect(parent, node_name, center, size, base_color,
			corner_radius, DRAW_ORDER_CONTROL)
	var label := _add_label(parent, caption, center, font_size, COLOR_TEXT)
	var button := {"bounds": Rect2(center - size * 0.5, size),
		"material": mesh.material_override, "action": action, "row": row,
		"direction": direction, "caption": caption, "node": mesh, "label": label,
		"base_color": base_color, "hover_color": hover_color}
	if not caption_key.is_empty():
		button["caption_key"] = caption_key
		_localized_buttons.append(button)
	buttons.append(button)
	return label


func _add_circle_button(parent: Node3D, buttons: Array, node_name: String, center: Vector2,
		diameter: float, caption: String, font_size: int, action: String,
		row: int = -1, direction: int = 0) -> Label3D:
	return _add_button(parent, buttons, node_name, center, Vector2(diameter, diameter),
			caption, font_size, action, row, direction, COLOR_SURFACE,
			COLOR_SURFACE_HOVER, diameter * 0.5)


func _add_icon_button(parent: Node3D, buttons: Array, node_name: String, center: Vector2,
		diameter: float, action: String, icon_kind: int, row: int = -1,
		direction: int = 0) -> Label3D:
	var label := _add_button(parent, buttons, node_name, center, Vector2(diameter, diameter),
			"", 1, action, row, direction, COLOR_SURFACE, COLOR_SURFACE_HOVER,
			diameter * 0.5)
	_add_arrow_icon(parent, center, icon_kind, diameter * 0.48)
	return label


func _add_arrow_icon(parent: Node3D, center: Vector2, kind: int, icon_size: float) -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2(icon_size, icon_size)
	var icon := MeshInstance3D.new()
	icon.name = "ArrowIcon"
	icon.mesh = quad
	icon.material_override = _make_icon_material(_get_arrow_texture(kind), COLOR_TEXT)
	icon.position = Vector3(center.x, center.y, 0.0)
	icon.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(icon)


func _make_icon_material(texture: Texture2D, color: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_texture = texture
	material.albedo_color = color
	# Alpha blending keeps the icon in the transparent queue, where
	# render_priority can place it over the coplanar button without a Z offset.
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	material.render_priority = DRAW_ORDER_ICON
	return material


func _get_arrow_texture(kind: int) -> ImageTexture:
	var cached: ImageTexture
	if kind == 0:
		cached = _back_arrow_texture
	elif kind > 0:
		cached = _arrow_right_texture
	else:
		cached = _arrow_left_texture
	if cached != null:
		return cached
	# Draw at high resolution and let mipmapped linear filtering handle the
	# final size. Rounded line caps give both the back arrow and the compact
	# option chevrons a clean, consistent silhouette.
	var texture_size := 128
	var image := Image.create(texture_size, texture_size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	var strokes: Array = []
	if kind == 0:
		strokes.append(PackedVector2Array([Vector2(100, 64), Vector2(54, 64)]))
		strokes.append(PackedVector2Array([Vector2(58, 32), Vector2(26, 64), Vector2(58, 96)]))
	elif kind > 0:
		strokes.append(PackedVector2Array([Vector2(38, 24), Vector2(90, 64), Vector2(38, 104)]))
	else:
		strokes.append(PackedVector2Array([Vector2(90, 24), Vector2(38, 64), Vector2(90, 104)]))
	var half_width := 5.5
	for y in range(texture_size):
		for x in range(texture_size):
			var point := Vector2(x + 0.5, y + 0.5)
			var distance := INF
			for stroke in strokes:
				for index in range(stroke.size() - 1):
					distance = minf(distance, _distance_to_segment(point, stroke[index], stroke[index + 1]))
			var alpha := 1.0 - smoothstep(half_width - 0.75, half_width + 0.75, distance)
			if alpha > 0.0:
				image.set_pixel(x, y, Color(1, 1, 1, alpha))
	image.generate_mipmaps()
	var texture := ImageTexture.create_from_image(image)
	if kind == 0:
		_back_arrow_texture = texture
	elif kind > 0:
		_arrow_right_texture = texture
	else:
		_arrow_left_texture = texture
	return texture


func _distance_to_segment(point: Vector2, start: Vector2, finish: Vector2) -> float:
	var direction := finish - start
	var length_squared := maxf(direction.length_squared(), 0.0001)
	var t := clampf((point - start).dot(direction) / length_squared, 0.0, 1.0)
	return point.distance_to(start + direction * t)


func _add_rounded_rect(parent: Node3D, node_name: String, center: Vector2, size: Vector2,
		color: Color, radius: float = 0.02,
		draw_order: int = DRAW_ORDER_CONTROL) -> MeshInstance3D:
	var quad := QuadMesh.new()
	quad.size = size
	var mesh := MeshInstance3D.new()
	mesh.name = node_name
	mesh.mesh = quad
	# All page controls are exactly coplanar. Draw order is a renderer sorting
	# concern only, so it must never be encoded as a physical Z offset.
	mesh.position = Vector3(center.x, center.y, 0.0)
	var material := ShaderMaterial.new()
	material.shader = FLAT_UI_SHADER
	material.set_shader_parameter("rect_size", size)
	material.set_shader_parameter("radius", maxf(0.001, radius))
	material.set_shader_parameter("color", color)
	material.render_priority = draw_order
	mesh.material_override = material
	mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mesh)
	return mesh


func _add_label(parent: Node3D, caption: String, at: Vector2, size: int,
		color: Color, alignment: int = HORIZONTAL_ALIGNMENT_CENTER,
		loc_key: String = "") -> Label3D:
	var label := Label3D.new()
	label.text = caption
	label.font = _font
	label.font_size = size
	label.pixel_size = 0.0018
	label.modulate = color
	label.position = Vector3(at.x, at.y, 0.0)
	label.outline_size = 0
	label.alpha_cut = Label3D.ALPHA_CUT_DISABLED
	label.render_priority = DRAW_ORDER_LABEL
	label.double_sided = true
	label.horizontal_alignment = alignment as HorizontalAlignment
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	parent.add_child(label)
	if not loc_key.is_empty():
		_localized_labels.append({"label": label, "key": loc_key})
	return label


func _apply_button_style(button: Dictionary, base_color: Color, hover_color: Color) -> void:
	if button.is_empty():
		return
	button["base_color"] = base_color
	button["hover_color"] = hover_color
	var material: ShaderMaterial = button.get("material")
	if material != null:
		material.set_shader_parameter("color", base_color)


func _build_pointers() -> void:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(0.55, 0.75, 1.0)
	for hand in range(2):
		# Top-level roots keep pointer geometry in world space while still
		# inheriting this menu's visibility, without physics bodies or addons.
		var pointer := Node3D.new()
		pointer.name = "LeftPointer" if hand == 0 else "RightPointer"
		pointer.top_level = true
		add_child(pointer)
		var cylinder := CylinderMesh.new()
		cylinder.top_radius = 0.0012
		cylinder.bottom_radius = 0.0012
		cylinder.height = 1.0
		cylinder.radial_segments = 6
		var ray := MeshInstance3D.new()
		ray.name = "Ray"
		ray.mesh = cylinder
		ray.material_override = material
		ray.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pointer.add_child(ray)
		ray.visible = false
		_rays.append(ray)
		var sphere := SphereMesh.new()
		sphere.radius = 0.006
		sphere.height = 0.012
		sphere.radial_segments = 12
		sphere.rings = 6
		var dot := MeshInstance3D.new()
		dot.name = "HitPoint"
		dot.mesh = sphere
		dot.material_override = material
		dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pointer.add_child(dot)
		dot.visible = false
		_dots.append(dot)


func _hide_pointer(hand: int) -> void:
	_hovered[hand] = -1
	_rays[hand].visible = false
	_dots[hand].visible = false


func _update_pointer(hand: int, origin: Vector3, direction: Vector3, hit: Dictionary) -> void:
	var distance := float(hit.get("distance", 2.3))
	var ray := _rays[hand]
	ray.visible = true
	ray.global_transform = Transform3D(Basis(Quaternion(Vector3.UP, direction)),
			origin + direction * distance * 0.5)
	ray.scale = Vector3(1.0, maxf(distance, 0.001), 1.0)
	var dot := _dots[hand]
	dot.visible = not hit.is_empty()
	if dot.visible:
		# Pull the dot slightly toward the controller to avoid Z-fighting.
		dot.global_position = hit["world_point"] - direction * 0.004
		dot.scale = Vector3.ONE * (1.25 if _hovered[hand] >= 0 else 0.85)


func _refresh_hover() -> void:
	_hover_applied = _hovered.duplicate()
	for index in range(_buttons.size()):
		var button: Dictionary = _buttons[index]
		var material: ShaderMaterial = button["material"]
		var color: Color = button.get("hover_color", COLOR_SURFACE_HOVER) \
				if index in _hovered else button.get("base_color", COLOR_SURFACE)
		material.set_shader_parameter("color", color)
