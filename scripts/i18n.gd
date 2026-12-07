class_name I18n
extends RefCounted

const DEFAULT_LOCALE := "en"
const SUPPORTED_LOCALES := ["en", "zh"]

const _EN := {
	"difficulty.beginner": "Beginner",
	"difficulty.normal": "Normal",
	"difficulty.amateur": "Amateur",
	"difficulty.pro": "Pro",
	"difficulty.master": "Master",
	"difficulty.unbeatable": "Unbeatable",
	"match.bo1": "Best of 1",
	"match.bo5": "Best of 5",
	"match.bo7": "Best of 7",
	"hand.left": "Left",
	"hand.right": "Right",
	"pingball.auto": "Auto",
	"pingball.on": "On",
	"pingball.off": "Off",
	"voice.on": "On",
	"voice.off": "Off",
	"menu.title": "Ping Pong VR",
	"menu.select_mode": "Select Mode",
	"menu.mode_single": "Single Player",
	"menu.mode_online": "Online Match",
	"menu.mode_quit": "Quit",
	"menu.single_title": "Match Setup",
	"menu.single_title_paused": "Paused · Match Setup",
	"menu.row_ai_level": "AI Level",
	"menu.row_match_format": "Format",
	"menu.row_hand": "Hand",
	"menu.start": "Start Match",
	"menu.restart": "Restart",
	"menu.online_title": "Online Match",
	"menu.tab_create": "Create Room",
	"menu.tab_join": "Join Room",
	"menu.row_password": "Password",
	"menu.password_none": "None",
	"menu.password_set": "Password Set",
	"menu.row_pingball": "PingBall",
	"menu.row_voice": "Voice",
	"menu.create_room": "Create Room",
	"menu.no_rooms": "No Rooms Available",
	"menu.refresh": "Refresh",
	"menu.fetching_rooms": "Fetching room list…",
	"menu.relay_unreachable": "Relay unreachable · Tap Refresh",
	"menu.rooms_found": "%d room(s) available",
	"menu.rooms_empty_hint": "No rooms available · Tap Refresh",
	"menu.rooms_select_hint": "Select a room to join",
	"menu.room_row": "Room %04d",
	"menu.password_set_title": "Set Room Password",
	"menu.password_enter_title": "Enter Room Password",
	"menu.password_optional_desc": "Leave blank for no password",
	"menu.password_required_desc": "Room %04d requires a password",
	"menu.password_create_hint": "Up to %d chars · Use system keyboard",
	"menu.password_join_hint": "Enter password and tap Confirm to join",
	"menu.password_empty_field": "No password (optional)",
	"menu.password_enter_error": "Please enter the room password",
	"menu.cancel": "Cancel",
	"menu.confirm": "Confirm",
	"menu.online_result_subtitle": "Match complete",
	"menu.online_rematch": "Rematch",
	"menu.online_leave_room": "Leave Room",
	"menu.online_rematch_hint": "Rematch requires both players to confirm",
	"hud.score_line": "You %d:%d Opp",
	"hud.match_score_line": "Match %d:%d",
	"hud.physics_lab": "Physics Lab",
	"hud.test_range": "Test Range",
	"hud.serve_instruction": "Press Trigger / Grip to Serve",
	"notice.paused": "Paused",
	"notice.point_won": "Point!",
	"notice.point_lost": "Point Lost",
	"notice.match_won": "Victory",
	"notice.match_lost": "Match Over",
	"notice.let": "Let",
	"notice.serve_again": "Serve Again",
	"notice.net_serve": "Net Serve",
	"notice.net": "Net",
	"notice.reach_over": "Reach Over",
	"notice.double_hit": "Double Hit",
	"notice.volley": "Volley",
	"notice.illegal_serve": "Illegal Serve",
	"notice.serve_fault": "Serve Fault",
	"notice.return_fault": "Return Fault",
	"notice.double_bounce": "Double Bounce",
	"notice.missed_serve": "Missed Serve",
	"notice.serve_edge": "Serve Edge",
	"notice.out": "Out",
	"notice.toss_hit_table": "Toss Hit Table",
	"notice.serve_missed": "Serve Missed",
	"notice.serve_timeout": "Serve Timeout",
	"notice.serve_out": "Serve Out",
	"notice.rally_timeout": "Rally Timeout",
	"notice.reconnected_resume": "Reconnected",
	"notice.opponent_forfeit": "Opponent Timed Out",
	"notice.view_recentered": "View Recentered",
	"notice.hold_trigger_ball": "Hold free-hand trigger to get a ball",
	"notice.lab_no_difficulty": "Difficulty is disabled in Test Range",
	"online.cannot_pause": "Cannot pause in online match",
	"online.opponent_left_no_rematch": "Opponent left; rematch unavailable",
	"online.waiting_rematch": "Waiting for opponent to confirm rematch",
	"online.connecting": "Connecting",
	"online.room_auto": "Room Auto",
	"online.room_code": "Room %04d",
	"online.connected": "Connected",
	"online.waiting_ready_server": "Waiting for both players · Server will start",
	"online.waiting_opponent": "Waiting for Opponent",
	"online.waiting_opponent_list": "Room %04d · Waiting for opponent to join",
	"online.waiting_server_start": "Waiting for server to start",
	"online.opponent_ready_room": "Room %04d · Opponent ready",
	"online.opponent_ready": "Opponent ready",
	"online.reconnected_sub": "Reconnected",
	"online.reconnected": "Reconnected",
	"online.waiting_server_resume": "Waiting for server to resume match",
	"online.reconnecting": "Reconnecting",
	"online.reconnect_attempt": "Attempt %d",
	"online.opponent_disconnected": "Opponent Disconnected",
	"online.wait_reconnect_sec": "Waiting for reconnect (%d s)",
	"online.opponent_left": "Opponent Left",
	"online.waiting_server_settle": "Waiting for server to settle",
	"online.waiting_new_opponent": "Room %04d · Waiting for new opponent",
	"online.opponent_reconnected": "Opponent Reconnected",
	"online.opponent_reconnected_rematch": "Opponent reconnected · Rematch available",
	"online.waiting_both_ready": "Waiting for both players",
	"online.rtt_jitter": "RTT %.0f ms · Jitter %.0f ms",
	"online.error_default": "Room not found or full",
	"online.error_room_not_found": "Room not found",
	"online.error_room_full": "Room is full",
	"online.error_wrong_password": "Incorrect room password",
	"online.error_wrong_password_retry": "Incorrect password, please try again",
	"online.error_reconnect_expired": "Reconnect window expired",
	"online.error_connect_timeout": "Relay connection timed out",
	"online.error_match_over": "Room match already ended; retry later or create a new room",
	"online.error_relay_connect": "Unable to reach relay",
	"online.waiting_start": "Waiting to Start",
	"online.waiting_both_start": "Server starts when both players are ready",
	"online.ready_title": "Get Ready",
	"online.match_starting": "Online match starting",
	"online.your_serve": "Your Serve",
	"online.serve_hint": "Free hand: hold ball · Lift and release to toss",
	"online.opponent_serve": "Opponent Serve",
	"online.receive_hint": "Ready to receive",
	"online.rally_title": "Rally",
	"online.rally_hint": "Receiver validates incoming hit locally",
	"online.hit_before_bounce": "Hit before the ball bounces",
	"online.serve_not_hit": "Serve missed · Ball returned to hand",
	"online.game_over_hint": "Press Pause to rematch or leave room",
	"lab.drop_30": "Drop 30 cm",
	"lab.drop_100": "Drop 100 cm",
	"lab.topspin": "Topspin Loop",
	"lab.backspin": "Backspin Float",
	"lab.sidespin": "Sidespin Curve",
	"lab.feed": "Rally Feed",
	"lab.serve": "Serve Practice",
	"lab.bounce_fmt": "%s   Bounce %.2f m",
	"lab.impact_fmt": "Impact %.2f m/s  |  Target %s m",
	"lab.falling_fmt": "Falling...  Target %s m",
	"lab.ball_fmt": "%s   Ball %.1f m/s",
	"lab.spin_fmt": "Spin %.0f rad/s  |  Bounces %d",
	"lab.mode_hint": "A/X mode",
}

const _ZH := {
	"difficulty.beginner": "入门",
	"difficulty.normal": "普通",
	"difficulty.amateur": "业余",
	"difficulty.pro": "专业",
	"difficulty.master": "大师",
	"difficulty.unbeatable": "不可战胜",
	"match.bo1": "一局一胜",
	"match.bo5": "五局三胜",
	"match.bo7": "七局四胜",
	"hand.left": "左手",
	"hand.right": "右手",
	"pingball.auto": "自动",
	"pingball.on": "开",
	"pingball.off": "关",
	"voice.on": "开",
	"voice.off": "关",
	"menu.title": "Ping Pong VR",
	"menu.select_mode": "选择游戏模式",
	"menu.mode_single": "单人游戏",
	"menu.mode_online": "联机游戏",
	"menu.mode_quit": "退出游戏",
	"menu.single_title": "游戏设置",
	"menu.single_title_paused": "暂停 · 游戏设置",
	"menu.row_ai_level": "AI 级别",
	"menu.row_match_format": "赛制",
	"menu.row_hand": "常用手",
	"menu.start": "开始游戏",
	"menu.restart": "重新开始",
	"menu.online_title": "联机游戏",
	"menu.tab_create": "创建房间",
	"menu.tab_join": "加入房间",
	"menu.row_password": "房间密码",
	"menu.password_none": "无密码",
	"menu.password_set": "已设置密码",
	"menu.row_pingball": "PingBall",
	"menu.row_voice": "语音",
	"menu.create_room": "创建房间",
	"menu.no_rooms": "暂无可用房间",
	"menu.refresh": "刷新",
	"menu.fetching_rooms": "正在获取房间列表…",
	"menu.relay_unreachable": "无法连接中继 · 点击刷新重试",
	"menu.rooms_found": "共 %d 个可用房间",
	"menu.rooms_empty_hint": "暂无可用房间 · 点击刷新",
	"menu.rooms_select_hint": "点击房间即可加入",
	"menu.room_row": "房间 %04d",
	"menu.password_set_title": "设置房间密码",
	"menu.password_enter_title": "输入房间密码",
	"menu.password_optional_desc": "留空表示不设置密码",
	"menu.password_required_desc": "房间 %04d 已设置密码",
	"menu.password_create_hint": "最多 %d 个字符 · 使用系统键盘输入",
	"menu.password_join_hint": "输入密码后点击确认加入",
	"menu.password_empty_field": "无密码（可留空）",
	"menu.password_enter_error": "请输入房间密码",
	"menu.cancel": "取消",
	"menu.confirm": "确认",
	"menu.online_result_subtitle": "本局已结束",
	"menu.online_rematch": "重新开始",
	"menu.online_leave_room": "退出房间",
	"menu.online_rematch_hint": "重新开始需要双方确认",
	"hud.score_line": "你 %d:%d 对手",
	"hud.match_score_line": "总比分 %d:%d",
	"hud.physics_lab": "物理实验",
	"hud.test_range": "训练场",
	"hud.serve_instruction": "按下扳机键 / 侧键发球",
	"notice.paused": "暂停",
	"notice.point_won": "得分！",
	"notice.point_lost": "失分",
	"notice.match_won": "比赛获胜",
	"notice.match_lost": "比赛结束",
	"notice.let": "重发",
	"notice.serve_again": "重新发球",
	"notice.net_serve": "发球触网",
	"notice.net": "触网",
	"notice.reach_over": "越网击球",
	"notice.double_hit": "连击",
	"notice.volley": "未落台击球",
	"notice.illegal_serve": "发球违例",
	"notice.serve_fault": "发球失误",
	"notice.return_fault": "回球失误",
	"notice.double_bounce": "二次落台",
	"notice.missed_serve": "接球失误",
	"notice.serve_edge": "发球碰边",
	"notice.out": "回球出界",
	"notice.toss_hit_table": "抛球落台",
	"notice.serve_missed": "发球失败",
	"notice.serve_timeout": "发球超时",
	"notice.serve_out": "发球出界",
	"notice.rally_timeout": "回合超时",
	"notice.reconnected_resume": "重连恢复",
	"notice.opponent_forfeit": "对手超时未重连",
	"notice.view_recentered": "视角已居中",
	"notice.hold_trigger_ball": "按住空闲手扳机取球",
	"notice.lab_no_difficulty": "训练场不使用难度设置",
	"online.cannot_pause": "联机中无法暂停",
	"online.opponent_left_no_rematch": "对手已离开，无法重新开始",
	"online.waiting_rematch": "等待对手开始新一局",
	"online.connecting": "连接中",
	"online.room_auto": "自动分配",
	"online.room_code": "房间 %04d",
	"online.connected": "已连接",
	"online.waiting_ready_server": "等待双方准备，由服务器开始",
	"online.waiting_opponent": "等待对手",
	"online.waiting_opponent_list": "房间 %04d · 等待对手在房间列表加入",
	"online.waiting_server_start": "等待服务器开始",
	"online.opponent_ready_room": "房间 %04d · 对手已准备",
	"online.opponent_ready": "对手已准备",
	"online.reconnected_sub": "已重连",
	"online.reconnected": "已重连",
	"online.waiting_server_resume": "等待服务器恢复比赛",
	"online.reconnecting": "重连中",
	"online.reconnect_attempt": "第 %d 次尝试",
	"online.opponent_disconnected": "对手断线",
	"online.wait_reconnect_sec": "等待重连 %d 秒",
	"online.opponent_left": "对手已离开",
	"online.waiting_server_settle": "等待服务器结算",
	"online.waiting_new_opponent": "房间 %04d · 等待新对手加入",
	"online.opponent_reconnected": "对手已重连",
	"online.opponent_reconnected_rematch": "对手已重连，可重新开始",
	"online.waiting_both_ready": "等待双方准备",
	"online.rtt_jitter": "RTT %.0f ms · 抖动 %.0f ms",
	"online.error_default": "房间不存在或已满",
	"online.error_room_not_found": "房间不存在",
	"online.error_room_full": "房间已满",
	"online.error_wrong_password": "房间密码错误",
	"online.error_wrong_password_retry": "密码错误，请重新输入",
	"online.error_reconnect_expired": "重连已超时",
	"online.error_connect_timeout": "连接中继超时",
	"online.error_match_over": "该房间比赛已结束，请稍后重新加入或创建新房间",
	"online.error_relay_connect": "无法连接中继",
	"online.waiting_start": "等待开始",
	"online.waiting_both_start": "双方准备后由服务器开始",
	"online.ready_title": "准备",
	"online.match_starting": "联机比赛即将开始",
	"online.your_serve": "你的发球",
	"online.serve_hint": "自由手召球 · 上抬后松开抛球",
	"online.opponent_serve": "对手发球",
	"online.receive_hint": "准备接发球",
	"online.rally_title": "回合",
	"online.rally_hint": "接球方本地判定击球",
	"online.hit_before_bounce": "在球落台前击球",
	"online.serve_not_hit": "发球未击球，球已回到持球手",
	"online.game_over_hint": "按暂停键选择重新开始或退出房间",
	"lab.drop_30": "落球 30 厘米",
	"lab.drop_100": "落球 100 厘米",
	"lab.topspin": "上旋球",
	"lab.backspin": "下旋球",
	"lab.sidespin": "侧旋球",
	"lab.feed": "连续喂球",
	"lab.serve": "发球练习",
	"lab.bounce_fmt": "%s   回弹 %.2f m",
	"lab.impact_fmt": "碰撞速度 %.2f m/s  |  目标 %s m",
	"lab.falling_fmt": "下落中  目标 %s m",
	"lab.ball_fmt": "%s   球速 %.1f m/s",
	"lab.spin_fmt": "旋转 %.0f rad/s  |  弹跳次数 %d",
	"lab.mode_hint": "A/X 切换模式",
}

static var _locale: String = ""
static var _initialized: bool = false
static var _translations_registered: bool = false


static func resolve_locale(raw_locale: String) -> String:
	var normalized := raw_locale.strip_edges().replace("-", "_").to_lower()
	if normalized == "zh" or normalized.begins_with("zh_"):
		return "zh"
	return DEFAULT_LOCALE


static func get_locale() -> String:
	_ensure_initialized()
	return _locale


static func set_locale(raw_locale: String) -> String:
	_register_translations()
	_locale = resolve_locale(raw_locale)
	_initialized = true
	TranslationServer.set_locale(_locale)
	return _locale


static func reset_to_system_locale() -> String:
	return set_locale(_detect_system_locale())


static func t(key: String) -> String:
	_ensure_initialized()
	if _locale == "zh" and _ZH.has(key):
		return _ZH[key]
	if _EN.has(key):
		return _EN[key]
	return key


static func tf(key: String, args: Array) -> String:
	return t(key) % args


static func en_keys() -> Array:
	return _EN.keys()


static func zh_keys() -> Array:
	return _ZH.keys()


static func _ensure_initialized() -> void:
	if _initialized:
		return
	set_locale(_detect_system_locale())


static func _detect_system_locale() -> String:
	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	for arg in args:
		if arg.begins_with("--locale="):
			return arg.trim_prefix("--locale=")
	var locale := OS.get_locale()
	if locale.strip_edges().is_empty():
		locale = OS.get_locale_language()
	return locale


static func _register_translations() -> void:
	if _translations_registered:
		return
	_translations_registered = true
	_add_translation_table("en", _EN)
	_add_translation_table("zh", _ZH)


static func _add_translation_table(locale_code: String, table: Dictionary) -> void:
	var translation := Translation.new()
	translation.locale = locale_code
	for key in table:
		translation.add_message(key, str(table[key]))
	TranslationServer.add_translation(translation)
