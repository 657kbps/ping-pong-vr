# 球网提示文本清单（NetNotice）

本文集中记录 PingPongVR 中显示在球网上方的全部浮动提示文本、显示时机、持续时间与颜色，供文案调整和本地化时对照。

## 1. 显示机制

- 提示节点：`HUD/NetNotice`，由 [hud.gd](../scripts/hud.gd#L198-L214) 的 `GameHUD._build_notice()` 创建。
- 默认位置：世界坐标 `(0, 1.20, 0)`，即球网正上方。
- 暂停提示会临时移到 `(0, 2.20, 0)`。
- 比赛模式只使用主标签 `_status_label` 显示一行文本；副标签 `_sub_label` 为空。
- 训练场（物理实验）模式会同时使用主标签和副标签。
- 普通提示由 [hud.gd](../scripts/hud.gd#L101-L118) 的 `show_reason()` 控制；持续时间结束后自动隐藏，持续时间为 `0` 时一直保留到 `clear_notice()`。
- 得分/失分的暂停停顿为 `2.15` 秒（`POINT_PAUSE`）。

### 颜色对照

| 颜色 | RGB | 用途 |
|---|---|---|
| 绿色 | `(0.30, 0.95, 0.40)` | 得分、比赛获胜 |
| 橙色 | `(1.00, 0.60, 0.18)` | 失分、比赛结束 |
| 白色 | `(1.00, 1.00, 1.00)` | 发球重试、LET 重发 |
| 米白 | `(1.00, 0.94, 0.79)` | 普通 toast（默认颜色）、换手提示 |
| 米色 | `(0.94, 0.88, 0.72)` | 暂停 |
| 浅蓝 | `(0.72, 0.92, 1.00)` | 训练场主状态文字 |

## 2. 得分（玩家赢分）

| 显示文本 | 颜色 | 持续时间 | 显示时机 |
|---|---|---|---|
| `得分！` | 绿色 | 2.15 秒 | 玩家赢下这一分时。无论得分原因是对方失误还是主动得分，都只显示这一句，不带原因；若该分同时结束整场比赛，之后才显示 `比赛获胜` / `比赛结束`。 |

实现：[match_controller.gd](../scripts/match_controller.gd#L415-L447) 的 `_award_point()`；已验证测试见 [menu_flow_test.gd](../tests/menu_flow_test.gd#L88-L99)。

## 3. 失分（玩家丢分）

统一格式：`失分 · 原因`，橙色，持续 2.15 秒。

| 显示文本 | 触发场景 | 对应判定文本（代码内部） |
|---|---|---|
| `失分 · 越网击球` | 玩家发球时越网击球；或回合中玩家伸手越过球网击球 | `Reached over the net on the serve.` / `Reached over the net.` |
| `失分 · 连续击球` | 玩家在同一回合连续击球两次 | `Double hit - only one touch is allowed.` |
| `失分 · 凌空击球` | 对方来球尚未在玩家一侧台面弹起，玩家就截击 | `Volley - let the ball bounce first.` |
| `失分 · 发球违例` | 玩家发球时球先落在对方台面，未先在本方台面弹一次 | `Illegal serve - it must bounce on your side first.` |
| `失分 · 未过网` | 发球在本方台面弹两次；发球落在本方台面；或回球落在本方台面 | `The serve bounced twice on the server's side.` / `The serve landed on the server's own side.` / `The ball landed on your own side.` |
| `失分 · 二次落台` | 对方来球在玩家一侧台面二次落台，玩家未能接回 | `Double bounce - point.` |
| `失分 · 未能接回` | 玩家没接住对方发球，或没接住对方回球 | `The receiver missed the serve.` / `The receiver could not return the ball.` |
| `失分 · 出界` | 玩家回球出界，包括擦到台边后飞出 | `The ball hit the table edge and went out.` / `Ball out.` |
| `失分 · 发球触网` | 玩家发球触网后该分判给对方 | `Serve hit the net.` |

原因缩写规则见 [match_controller.gd](../scripts/match_controller.gd#L573-L601) 的 `_short_reason()`。

## 4. 发球重试（TOSS 阶段）

均为白色，持续 2 秒；显示时重新开始发球，不改变比分。

| 显示文本 | 触发时机 | 对应判定文本（代码内部） |
|---|---|---|
| `发球失败` | 抛球后 4.2 秒内没有击中球 | `Serve missed - toss again.` |
| `抛球落台` | 发球时球先落到台面才被击打 | `Serve: hit the ball before it bounces.` |
| `发球触网` | 发球阶段球触网 | `Serve: the ball hit the net.` |
| `发球碰边` | 发球阶段球碰到台边 | `Serve hit the table edge.` |

实现：[match_controller.gd](../scripts/match_controller.gd#L471-L479) 的 `_retry_serve()`，调用点在 `_process()`（TOSS 超时）、`on_table_bounce()`、`on_net_touch()` 和 `on_table_edge_touched()`。

## 5. LET 重发

均为白色，持续 1.85 秒。

| 显示文本 | 触发时机 | 对应判定文本（代码内部） |
|---|---|---|
| `发球触网 · 重发` | 发球擦网但仍落在对方台面，形成 LET 重发 | `LET - net serve.` / `LET - the serve clipped the net.` |
| `回合超时 · 重发` | 回合超过 25 秒仍未结束，判定球卡住 | `Rally reset - the ball was stuck.` |

实现：[match_controller.gd](../scripts/match_controller.gd#L451-L468) 的 `_call_let()`。

## 6. 暂停与赛末提示

| 显示文本 | 颜色 | 持续时间 | 显示时机 |
|---|---|---|---|
| `暂停` | 米色 | 常驻，直到恢复比赛 | 比赛中任意非菜单阶段按暂停；提示同时上移到 `(0, 2.20, 0)` |
| `比赛获胜` | 绿色 | 4 秒 | 玩家赢下整场比赛，`_finish_game()` 时显示 |
| `比赛结束` | 橙色 | 4 秒 | 玩家输掉整场比赛，`_finish_game()` 时显示 |

实现：[match_controller.gd](../scripts/match_controller.gd#L482-L506)（赛末）与 [match_controller.gd](../scripts/match_controller.gd#L552-L566)（暂停）。

## 7. Toast 提示

| 显示文本 | 持续时间 | 显示时机 |
|---|---|---|
| `常用手：右手` / `常用手：左手` | 1.6 秒 | `hand_changed` 信号触发时，即运行中换手；从菜单开局触发的换手会被 `start_match()` 的 `clear_notice()` 立即清掉，通常看不到 |
| `对手级别：普通` / `对手级别：专业` / `对手级别：大师` | 1.8 秒 | `match_controller.set_difficulty()` 的提示；当前菜单只记录难度选项，没有调用该方法，正常流程不触发。难度 1 的 `ROOKIE` 没有中文映射，会显示 `对手级别：ROOKIE` |
| `训练场：握键或 B/Y 重置` | 1.6 秒 | 仅在 test range 模式下按暂停键时显示 |
| `轨迹求解回退，请检查参数` | 2 秒 | 训练场轨迹求解失败时显示 |
| `球拍触球  {速度} m/s` | 0.8 秒 | 训练场中球拍触球时显示，例如 `球拍触球  2.3 m/s` |

实现位置：[main.gd](../scripts/main.gd#L285-L295)、[match_controller.gd](../scripts/match_controller.gd#L525-L531)、[test_range.gd](../scripts/test_range.gd#L149-L156) 和 [test_range.gd](../scripts/test_range.gd#L209-L211)。

## 8. 训练场（物理实验）模式

### 8.1 模式切换提示

切换模式时以 toast 显示 1.2 秒：

`落球 30 厘米`、`落球 100 厘米`、`上旋球`、`下旋球`、`侧旋球`、`连续喂球`、`发球练习`

### 8.2 持续状态

训练场每 0.12 秒刷新一次 `set_status()`，提示窗口保持约 0.35 秒，因此效果上是持续显示；主文字为浅蓝色。

| 模式 | 主标签 | 副标签 |
|---|---|---|
| 落球 30 厘米（未弹起） | `落球 30 厘米` | `下落中  目标 0.23-0.26 m  \|  A/X 切换模式` |
| 落球 30 厘米（已弹起） | `落球 30 厘米   回弹 {高度} m` | `碰撞速度 {碰撞速度} m/s  \|  目标 0.23-0.26 m  \|  A/X 切换模式` |
| 落球 100 厘米（未弹起） | `落球 100 厘米` | `下落中  目标 0.55-0.85 m  \|  A/X 切换模式` |
| 落球 100 厘米（已弹起） | `落球 100 厘米   回弹 {高度} m` | `碰撞速度 {碰撞速度} m/s  \|  目标 0.55-0.85 m  \|  A/X 切换模式` |
| 上旋球 / 下旋球 / 侧旋球 / 连续喂球 / 发球练习 | `{模式名}   球速 {球速} m/s` | `旋转 {转速} rad/s  \|  弹跳次数 {次数}  \|  A/X 切换模式` |

其中 `{高度}` 和 `{碰撞速度}` 保留两位小数，`{球速}` 保留一位小数，`{转速}` 和 `{次数}` 为整数。

实现：[test_range.gd](../scripts/test_range.gd#L177-L198) 的 `_update_hud()`。

## 9. 代码中保留但当前不显示的文本

以下翻译键存在于 [hud.gd](../scripts/hud.gd#L252-L275) 的 `_localize_legacy()` 中，但当前项目没有实际调用点，不会出现在球网上：

- `重新开始`（`REMATCH`）
- `视角已居中`（`VIEW RECENTERED`）
- `按住空闲手扳机取球`（`HOLD FREE-HAND TRIGGER TO GET A BALL`）
- `训练场不使用难度设置`（`DIFFICULTY IS DISABLED IN THE TEST RANGE`）
- `胶皮：`（`RUBBER:`）

另外，`_short_reason()` 中有两个兜底词当前规则不会触发：

- `回球失误` — 未匹配任何已知原因时的默认值
- `触网` — 目前所有含 `hit the net` 的判定都带 `serve`，因此实际会走 `发球触网`

## 10. 不在 NetNotice 上的其他界面文字

为避免和球网提示混淆，记录如下：

- 墙面计分板：[hud.gd](../scripts/hud.gd#L162-L170) 的 `_refresh_scores()`，显示 `玩家   {玩家分} : {对手分}   对手` 和 `局数   {玩家局数} : {对手局数}`；训练场模式显示 `训练场` 和 `物理实验`。
- 球附近的发球指引：`按下扳机键 / 侧键发球`，由 [serve_indicator.gd](../scripts/serve_indicator.gd#L87-L108) 的 `ServeInstruction` 标签显示，跟随球/手，不在球网上方。
- 暂停菜单、游戏设置菜单的标题与选项文字由 [game_menu.gd](../scripts/game_menu.gd) 自己绘制，不经过 `NetNotice`。

## 11. 代码来源

- [hud.gd](../scripts/hud.gd#L198-L214)：`NetNotice` 节点、主/副标签、默认位置
- [hud.gd](../scripts/hud.gd#L79-L118)：`set_status()`、`show_reason()`、持续时间与暂停逻辑
- [hud.gd](../scripts/hud.gd#L252-L275)：`_localize_legacy()` 文案本地化
- [match_controller.gd](../scripts/match_controller.gd#L415-L601)：得分、失分、发球重试、LET、暂停、赛末与原因缩写
- [test_range.gd](../scripts/test_range.gd#L105-L198)：训练场模式名和持续状态
- [main.gd](../scripts/main.gd#L285-L295)：换手与 test range 暂停 toast
- [README.md](../README.md#游玩与操作)：球网提示的设计说明
