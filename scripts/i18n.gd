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
	"menu.title": "Ping Pong VR",
	"menu.mode_quit": "Quit",
	"menu.single_title": "Match Setup",
	"menu.single_title_paused": "Paused · Match Setup",
	"menu.row_ai_level": "AI Level",
	"menu.row_match_format": "Format",
	"menu.row_hand": "Hand",
	"menu.start": "Start Match",
	"menu.restart": "Restart",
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
	"notice.view_recentered": "View Recentered",
	"notice.hold_trigger_ball": "Hold free-hand trigger to get a ball",
	"notice.lab_no_difficulty": "Difficulty is disabled in Test Range",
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
	"menu.title": "Ping Pong VR",
	"menu.mode_quit": "退出游戏",
	"menu.single_title": "游戏设置",
	"menu.single_title_paused": "暂停 · 游戏设置",
	"menu.row_ai_level": "AI 级别",
	"menu.row_match_format": "赛制",
	"menu.row_hand": "常用手",
	"menu.start": "开始游戏",
	"menu.restart": "重新开始",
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
	"notice.view_recentered": "视角已居中",
	"notice.hold_trigger_ball": "按住空闲手扳机取球",
	"notice.lab_no_difficulty": "训练场不使用难度设置",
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
