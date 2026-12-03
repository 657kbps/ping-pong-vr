# 联机双进程 E2E 测试指南

本文记录 [tests/online_two_bot_e2e.py](../tests/online_two_bot_e2e.py) 的设计、使用方式和踩坑经验。以后修改联机协议、中继、球权/计分、赛后菜单、语音或网络故障处理时，按本文复用这套测试，不要只依赖同一进程内的 Godot 套件。

相关文档：

- [multiplayer.md](multiplayer.md)：联机玩法、中继部署、客户端配置
- [multiplayer-design.md](multiplayer-design.md)：协议、球权、重连与语音设计
- [tests/README.md](../tests/README.md)：Godot/Python 回归入口

## 1. 这级测试解决什么问题

普通 `online_test` / `online_main_test` 在一个 Godot 进程里跑两个会话或两个主场景。它们快、适合逻辑回归，但跨不过以下边界：

- 真实 Node.js 中继进程、真实 UDP socket 和真实包序号；
- 两个独立 Godot 进程各自的网络超时、重连和帧调度；
- 中继的 wall-clock 定时器与客户端模拟时间不一致；
- 客户端退出、进程启动顺序、加入竞态和宽限期到期；
- 真实网络抖动/丢包/重复包对语音和视觉同步的影响。

双进程 E2E 专门覆盖这些边界，但不替代头显实机验收。

## 2. 架构

```text
creator bot (Godot) ── UDP proxy ──┐
                                   ├── Node.js relay ── UDP ── 真实房间/比分/重连
joiner bot  (Godot) ── UDP proxy ──┘
        │
        └── $PINGPONG_BOT_* 事件日志 ── Python harness 校验
```

| 部件 | 作用 |
| --- | --- |
| [relay/src](../relay/src) / `relay/dist/server.js` | 真实生产中继：房间、权威比分、阶段定时器、重连 token |
| [online_bot.tscn](../scenes/online_bot.tscn) | 两个独立 bot 进程；真实 `AIPlayer`、Rust 球/拍/软网、`OnlineBotClient` |
| [online_latency_proxy.gd](../scripts/online/online_latency_proxy.gd) | 进程内双向 UDP 代理：延迟、抖动、丢包、重复、完全断网 |
| [online_bot_main.gd](../scripts/online/online_bot_main.gd) | bot CLI、网络配置、视觉/语音测试遥测、退出码 |
| [online_two_bot_e2e.py](../tests/online_two_bot_e2e.py) | 启动进程、注入场景、解析 JSON 事件、校验结果、写报告 |

测试不直接改游戏状态。所有断言都来自 bot 打印的 JSON 事件和中继日志。

## 3. 快速开始

前置条件：

- 已导入 Godot 资源；
- `godot` 和 `node` 在 PATH 中；
- `relay/dist/server.js` 存在；修改过 `relay/src/` 后必须先构建。

```sh
cd relay && npm ci && npm run build
cd ..
python3 tests/online_two_bot_e2e.py
```

只跑某个场景：

```sh
python3 tests/online_two_bot_e2e.py --scenario latency_jitter
python3 tests/online_two_bot_e2e.py --scenario visual_state
python3 tests/online_two_bot_e2e.py --scenario voice_audio
python3 tests/online_two_bot_e2e.py --scenario outage_reconnect --scenario rematch
```

可选参数：

```sh
python3 tests/online_two_bot_e2e.py --timeout 300
python3 tests/online_two_bot_e2e.py --godot /path/to/godot --node /path/to/node
python3 tests/online_two_bot_e2e.py --out tests/results/e2e-two-bot/manual
```

结果写入 `tests/results/e2e-two-bot/<时间>/`：

- `summary.md` / `summary.json`：场景状态、失败原因、视觉/语音指标；
- `<scenario>-creator.log` / `-joiner.log`：两个 bot 的完整 stdout；
- `<scenario>-relay.log`：中继 stdout；
- 每个 bot 的 `ONLINE_BOT_VISUAL`、`ONLINE_BOT_STATUS`、`ONLINE_BOT_VOICE_SUMMARY` 都在日志里。

`tests/results/` 已被 Git 忽略，不要提交。

## 4. 场景矩阵

| 场景 | 网络条件 | 重点 |
| --- | --- | --- |
| `clean` | 无 | 两侧完整 AI 对打的固定步长控制组 |
| `latency_jitter` | 双向 RTT + 抖动/乱序 | 球拍/球/PingBall 容忍延迟 |
| `loss_duplicate` | 4% 丢包、2% 重复、抖动 | 可靠重传与快照抗丢包 |
| `loss_heavy` | 12% 丢包、3% 重复、抖动 | 长时间弱网、重排、可靠窗口 |
| `outage_reconnect` | 完全断网数秒 | 客户端超时、token 重连、PAUSED 恢复 |
| `outage_expired` | 断网超过宽限期 | 失败方退出、对手 FORFEIT、不再误重赛 |
| `join_race` | 加入方先启动 | 房间不存在重试、握手重试 |
| `latency_extreme` | 单侧约 300 ms RTT | HIT/球快照/PingBall 延迟路径 |
| `rematch` | 无 | 赛后同房间双方 READY 重赛；连续两场 |
| `visual_state` | 无 | 球网格/透明度/运动、球拍位姿、跨进程镜像 |
| `voice_audio` | 80 ms RTT、4% 丢包、2% 重复、抖动 | 合成 440 Hz 语音经 ADPCM/FEC 后的解码音频 |

设计原则：

- 只验证真实可达的状态，不绕过中继直接改服务器状态。
- 每个场景必须有界时间，失败要能拿到进程日志和最后状态。
- 网络故障场景把弱侧 bot 设为 `--idle-returns`：仍会发球，但不接对手回球，避免两个高水平 AI 在真实 90 Hz 下无限对拉。`clean` 保留双方完整 AI 对打；这个取舍必须在结果里可追溯。
- `--once` 场景必须在比赛结束后自行退出 0；`rematch` 保持常驻，跑满指定场数后由 harness 停止。

## 5. 网络故障注入

bot 的代理是可复用的测试工具，不进入生产游戏路径：

```text
--latency-ms=120        # 双向 RTT，代理每方向各一半
--jitter-ms=40          # 每包随机抖动，可能产生乱序
--loss-percent=4        # 每个方向按概率丢包
--duplicate-percent=2   # 每个方向按概率复制包
--outage-after-start-ms=5000
--outage-ms=6000        # 比赛开始后定时完全断网
```

要点：

- 延迟是双向各一半；两个 bot 都开代理时，实际 peer RTT 会叠加。
- 抖动不要求 base delay；零延迟也能乱序。
- 丢包/重复在 `_enqueue()` 处按方向注入；断网会丢弃已经排队的包，模拟 Wi-Fi 冻结而不是延迟送达。
- 丢包会同时影响可靠流和快照，但可靠消息由 [OnlineReliableChannel](../scripts/online/online_reliable_channel.gd) 重传；不要用“可靠流没断”代替对快照/语音的检查。
- 断网时间要覆盖客户端 4 秒接收超时和服务端 3 秒心跳超时；要测宽限期边界就让它超过 45 秒。

## 6. 遥测与断言

### 6.1 bot 生命周期事件

`ONLINE_BOT_MATCH_STARTED`、`ONLINE_BOT_MATCH_RESTARTED`、`ONLINE_BOT_SCORE`、`ONLINE_BOT_MATCH_FINISHED`、`ONLINE_BOT_REMATCH_READY`、`ONLINE_BOT_RECONNECTING`、`ONLINE_BOT_RECONNECTED`、`ONLINE_BOT_PEER_DISCONNECTED`、`ONLINE_BOT_RELAY_ERROR`、`ONLINE_BOT_SUMMARY`。

harness 校验：

- 每场 start/finish 数量精确匹配场景目标；
- 双方最终 scores/games 一致，胜负互补；
- 实际得分事件数量等于最终比分总和；
- 同一场比分/局分不倒退；重赛允许从 0 重新开始；
- 非故障场景不允许意外重连或对手掉线；
- 故障场景要求出现重连/宽限期事件，且宽限期场景不能在重连成功后又误判；
- 一次性进程退出码为 0；宽限期到期场景允许且要求失败方退出非 0。

**终局后的对手离开不是 bug。** 一次性 bot 收到自己的 GAME_OVER 后可能立刻关闭会话，对手可能在处理自己的最后一个 POINT/GAME_OVER 快照前先收到 PEER_LEFT。harness 只在“决定胜负的那一分之前”把掉线视为异常。

### 6.2 视觉探针

bot 每 100 ms 打印 `ONLINE_BOT_VISUAL`，包含：

- 球：`visible`、`mesh_visible`、`alpha`、`active`、`held`、`sim`、位置、速度、旋转；
- 本地球拍：可见性、碰撞开关、位置、四元数；
- 远端代理：`visible_state`、`has_pose`、`has_visual`、paddle 可见性、位置、目标位置、四元数、是否外推。

校验内容：

- 可见球必须有可见 mesh 和正常 alpha；活动球不能“根节点可见但 mesh 隐藏”；
- 活球在回合/发球阶段位于球场范围，并持续运动；
- 本地球拍位于本侧半场，远端球拍位于对手半场；
- 远端代理必须收到真实 pose 并产生位移；
- `visual_state` 额外做跨客户端镜像：本地球拍位置镜像后与对端代理位置比较，发球持球位置镜像后与对端球位置比较。

跨进程比较必须使用 **Unix wall clock**（`Time.get_unix_time_from_system()`），不能用 `Time.get_ticks_msec()`。后者是进程启动后的相对时间，两个进程启动相差几百毫秒，会制造十几厘米的虚假球/拍误差。

bot 世界只构建球桌，没有真实球馆的地板/墙。因此视觉边界检查在 RALLY 阶段要求球在球场内；POINT/GAME_OVER 的球已经结算，允许继续落到桌外。真实 `main.tscn` 有地板和球馆碰撞，另有主场景回归。

### 6.3 合成语音

`voice_audio` 场景使用生产代码路径，而不是单独写一个假编解码器：

```text
发送 bot: OnlineVoice.send_test_pcm(440 Hz PCM)
          -> _encode_pcm_frame() -> _send_voice_frame() -> OnlineSession -> relay
接收 bot: OnlineSession -> OnlineVoice._on_voice_received()
          -> ADPCM/FEC 解码 -> 抖动队列
```

接收方用同一参考波形计算 SNR，并记录：

- `packets_sent` / `packets_received`；
- session 层 `voice_packets_sent/received/missing/dropped`；
- `snr_min` / `snr_avg` / `snr_last` / `snr_samples`；
- 解码队列字节数、队列溢出、播放欠载。

阈值写在 [`validate_voice()`](../tests/online_two_bot_e2e.py) 中。**不要拿某个历史 SNR 数字当产品基线**；应以本地同一 `OnlineVoice` 编解码器的同波形结果作参照，判断真实网络后是否仍接近编解码器本身的质量。

headless bot 没有真实 AudioServer 播放和扬声器，所以这里验证的是“收到的 PCM 波形/队列”，不是耳机最终出声。回声消除、耳机音色和真实 Android 音频设备仍需头显验收。

## 7. 踩坑清单

1. **中继没构建。** 改了 `relay/src/` 后 `relay/dist/server.js` 还是旧代码，E2E 会测到旧规则。先 `cd relay && npm run build`。
2. **进程相对时钟。** 两个 bot 的 `Time.get_ticks_msec()` 起点不同，跨进程对齐必须用 Unix 时间。
3. **未节流的固定步长。** `--fixed-fps` 在 headless 下可能让模拟跑得比墙钟快很多，产生数千包/秒的失真压力。网络场景使用 `--bot-fps=90` 按真实帧率跑；`clean` 的固定步长只作为 AI 对打控制组。
4. **只跑 `--max-fps` 或只跑 `--fixed-fps`。** 只设置其中一个可能得到不符合预期的调度。bot 的 `--bot-fps` 会显式设置 `Engine.max_fps`，网络场景优先用它。
5. **诊断日志淹没结果。** 测试环境设置 `PINGPONG_ONLINE_DIAG=0`；需要详细排查时再单独开 `PINGPONG_ONLINE_DIAG=1` 或 `--debug-log`。
6. **`--idle-returns` 不是完整对打。** 它只用于让弱网场景在有限时间内结束；不要用它替代 `clean` 的两侧 AI 控制组。
7. **赛后掉线误报。** 终局后一方退出，另一方收到 PEER_LEFT 是正常竞态；只在决定分之前把掉线当异常。
8. **bot 没有球馆地板。** 结算后的球落到桌外/负 Y 不代表显示错误；不要在 POINT/GAME_OVER 套用 RALLY 的球场边界。
9. **串行运行。** 双 bot + relay 已占多个 CPU 核心；不要并行跑多个 E2E 场景或同时跑完整 Godot 回归，否则延迟/超时会不稳定。
10. **场景要有界。** 不要等待“自然结束”而不设超时；不要用固定 sleep 等比赛开始，等待 `ONLINE_BOT_MATCH_STARTED` 等事件。

## 8. 修改联机代码后的检查清单

1. 构建/校验中继：
   ```sh
   cd relay && npm run verify
   ```
2. 标准联机与菜单回归：
   ```sh
   python3 tests/run_tests.py --fps 90 \
     --suite online_test --suite online_main_test \
     --suite online_physics_test --suite online_fault_test \
     --suite online_bot_test --suite menu_flow_test
   ```
3. 双进程 E2E：
   ```sh
   python3 tests/online_two_bot_e2e.py
   ```
   至少要跑与改动相关的场景；涉及协议、中继阶段、重连、语音或视觉时跑完整套件。
4. 查看本轮 `summary.md`/`summary.json`，不要用历史结果代替本轮结果。
5. 触觉、手柄追踪、头显显示、耳机音色和持续帧率仍需设备验收。

## 9. 扩展新场景

在 [online_two_bot_e2e.py](../tests/online_two_bot_e2e.py) 的 `SCENARIOS` 中新增 `Scenario`：

- 用 `NetProfile` 描述延迟/抖动/丢包/重复/断网；
- 用 `creator_extra_args` / `joiner_extra_args` 传入 bot 测试参数（例如 `--voice-send`）；
- 用 `idle_joiner` 控制是否启用弱侧让球；
- 用 `cross_visual` 决定是否跑跨客户端镜像断言；
- 在 `validate_*` 中只解析 JSON 事件，不解析易变的人类可读日志；
- 新场景必须有明确超时、可区分的事件和失败原因；
- 不要写死中继端口；relay 用 `--port=0`，由 harness 解析实际端口。房间号由 relay 动态分配，joiner 通过房间列表发现当前场景的唯一可加入房间；必须保证每个场景使用独立 relay。

## 10. 已知边界

- 本机回环 UDP + 用户态代理，不是真实 Wi-Fi、蜂窝网络、NAT 或丢包硬件；
- 没有像素级渲染比对；headless 只能验证场景图/网格可见性/透明度/变换；
- 没有扬声器输出、麦克风采集、AEC/降噪和 Android 音频设备验证；
- 没有匹配、观战、鉴权、加密、恶意包/作弊对抗；
- 没有真实头显的追踪延迟、手感和持续帧率；
- 网络场景的 `--idle-returns` 是测试专用让球，不代表真实玩家行为。

这些边界不削弱 E2E 的价值：它专门捕捉“单进程套件看不到”的进程边界、真实 relay、wall-clock 定时器和网络故障问题。头显验收仍是最后一道关。
