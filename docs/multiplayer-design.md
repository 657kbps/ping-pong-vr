# 联机方案设计与实现边界

> 状态：闭环测试实现（2026-11-06），头显双机持续对打和音频体验仍待实机验收。当前包含单人/联机一级菜单、明文 UDP
> relay（Node.js 24 生产实现 + 无头测试客户端）、服务器权威比分/发球权、token 断线重连、
> PingBall 延迟双球、ADPCM 语音和无头联机测试；流量不加密，匹配、排位、影子物理裁判和
> P2P 直连仍属于后续阶段。
> 操作与限制见 [multiplayer.md](multiplayer.md)。第 1–10 节保留架构建议及后续目标，
> 具体已实现行为以第 11 节和操作文档为准；其中提出的插值缓冲、profile 握手等并非现有能力。

## 0. 结论

建议做 **“区域中继 + 轻量权威”**，而不是一开始做“服务器跑 180 Hz 球物理”的全权威服务器：

- **中继服务器负责网络路径**：房间、匹配、鉴权、时钟、NAT 穿透失败时的 UDP 转发。
- **服务器轻量权威负责比赛规则**：发球权、比分、局分、暂停/认输、结算；不逐帧计算球。
- **球权采用“接球方权威”**：谁要接这一拍，谁就在本地用现有 Rust `BallKernel` 模拟球；击球方本地立即给出击球反馈，然后把击球后的 `BallState` 交给对方作为下一段权威状态。
- **客户端发送 90 Hz 球拍姿态、10–20 Hz 球状态检查点，以及可靠的击球/落台/得分事件**；不要用 `MultiplayerSynchronizer` 同步球和球拍。
- **首版中继-only 可以接受**，但协议从一开始就要为后续 P2P 直连和服务器影子裁判留接口。

一句话：**服务器管“这一分怎么算”，客户端管“这一拍怎么打”；不要让服务器回传的球决定你的击球手感。**

## 1. Eleven Table Tennis 调研

公开资料（社区 Wiki 和开发者回帖）能确认的行为特征如下。注意这些是“可观察行为”，不是 Eleven 的完整实现细节：

- **默认优先 P2P，服务器只做 fallback**。Eleven 会先尝试点对点连接；打洞失败时才走全球 relay 节点。UDP 端口 `13497` 可手动做端口映射改善连接。参见 [Relay vs. P2P connections](https://eleven-vr.fandom.com/wiki/Relay_vs._P2P_connections) 和 [Multiplayer](https://eleven-vr.fandom.com/wiki/Multiplayer)。
- **匹配按距离/延迟优先**。大厅按玩家间估计距离排序并显示信号条；Wiki 明确说，**稳定但较高的 ping 通常比低但抖动的 ping 更好打**。这说明“区域选择 + 抖动”比单纯追求最低 RTT 更重要。
- **PingBall 是核心延迟补偿**。开发者说明：PingBall 会生成第二颗球，沿同一飞行路径，延迟约一个 ping；它在你击中球、对方 ACK 这次球拍-球碰撞后生成。这样对方拍子总能正确击中 PingBall；而“正常球”可能已经二次落台或撞到后墙。参见 [PingBall](https://eleven-vr.fandom.com/wiki/Pingball) 和 [开发者回帖](https://steamcommunity.com/app/488310/discussions/0/3595590330330031936/)。
- **Ping Compensation 是旧方案**：只在自己的画面里放慢自己击出的球，使对方回球到达时位置更对得上；Wiki 明确说它不完美，低延迟时不应使用。
- **结论**：从公开行为看，Eleven 的关键不是“把服务器每帧球状态当作唯一真相”，而是 **本地击球权威 + 延迟/双球显示 + 事件同步**。这正是我们应该借鉴的部分。

但也要看到：Eleven 优先 P2P，而 relay-only 会多走一段服务器路径。对同区域玩家，额外延迟通常只有几毫秒到十几毫秒；对跨区域玩家，relay 也救不了物理延迟。因此：

- 首版可以 relay-only，先把网络、房间、规则跑通。
- 如果要做排位/竞技，后续应增加 P2P 直连（失败自动回 relay），并把 relay 保留为兜底。

## 2. 方案对比

| 方案 | 击球手感 | 服务器成本 | 反作弊 | 实现复杂度 | 适用阶段 |
| --- | --- | --- | --- | --- | --- |
| P2P 直连 | 最好，路径最短 | 几乎无转发成本 | 弱，依赖客户端互信 | 高：STUN/打洞/中继兜底 | 后期优化 |
| 纯 UDP relay | 好，多一段服务器路径 | 带宽和包处理 | 很弱 | 低–中 | M0 验证 |
| **Relay + 轻量权威** | **好** | **低：只转发 + 事件状态机** | **中：可校验比分/事件** | **中** | **推荐** |
| 服务器权威球物理 | 通常差：除非做复杂预测，否则击球反馈要等 RTT | 高：每场 180 Hz 模拟 | 强 | 很高：预测/回滚/纠偏 | 不推荐首版 |

### 2.1 为什么不做服务器权威球物理

乒乓球的击球点是“拍面 contact + 拍速 + 来球速度/旋转”的瞬时结果。服务器要复现这个接触，必须拿到**精确到碰撞时刻**的球拍轨迹；但网络只能送来延迟、抖动的姿态采样。结果通常是：

- 客户端本地已经击中，服务器却因为姿态晚到而判没击中；
- 或者服务器判击中了，但出球方向和客户端看到的不一样，需要回滚/瞬移；
- 为了弥补，又得做客户端预测和服务器纠正，复杂度远高于“客户端权威击球 + 服务器校验”。

服务器权威适合“玩家位置由服务器说了算”的射击/MOBA，不适合把球拍当输入、球当刚体的高频 VR 乒乓。

### 2.2 纯 relay 的问题

纯 relay 只转发字节，服务器不知道比分和发球权。两个人各跑一套 `MatchController`，只要一次事件丢失或时序不同，就可能出现：

- 一边显示 8:7，另一边显示 7:8；
- 一边认为该 A 发球，另一边认为该 B 发球；
- 一方断线后无法恢复比赛。

所以即使数据面是纯 relay，**控制面也最好有一个轻量比赛状态机**。这不是“服务器算物理”，只是“服务器记分和管房间”。

## 3. 目标架构

```text
                        ┌──────────────────────────────┐
                        │ Lobby / Matchmaking / Auth   │
                        │ HTTPS + WSS                  │
                        └──────────────┬───────────────┘
                                       │ room token, relay address
                                       │
┌──────────────────┐    UDP    ┌───────▼────────┐    UDP    ┌──────────────────┐
│ PICO / PC client │◄─────────►│  Regional      │◄─────────►│ PICO / PC client │
│ A                │           │  UDP Relay     │           │ B                │
└──────────────────┘           └───────┬────────┘           └──────────────────┘
                                       │ optional
                               ┌───────▼────────┐
                               │ Shadow Referee │
                               │ pingpong_core  │
                               └────────────────┘
```

- **控制面**：账号/匿名设备 ID、房间创建/加入、匹配、邀请码、比赛结果、排行榜。用 HTTPS + WebSocket 即可，不需要低延迟。
- **数据面**：UDP relay，转发球拍姿态、球状态、击球/落台/得分事件。服务器只做会话转发和必要的包校验。
- **影子裁判（后续）**：服务器用同一份 `pingpong_core` 从 `HitEvent` 重放球轨迹，校验比分和异常事件；不参与实时手感。
- **比分权威**：由 relay 上的 `MatchAuthority` 承担；客户端只上报击球/落台事件，不自行加分。

### 3.1 为什么数据面用 UDP

乒乓球每 11.11 ms 一帧，丢一个包不能等重传：

- TCP/WebSocket 的队头阻塞会让一次丢包卡住后面所有球状态；
- UDP 可以直接丢弃过期快照，用最新状态继续；
- 关键事件（击球、得分）单独做轻量 ACK/重传，非关键姿态用“最新覆盖旧值”。

如果团队不想自己写可靠性层，Godot 的 `ENetMultiplayerPeer` 也可以作为 M0 的传输；但长期建议保留自定义二进制协议，避免把 `MultiplayerSynchronizer` 的高层复制逻辑绑死在球和球拍上。

## 4. 球权模型：接球方权威

这是整个方案最核心的部分。

### 4.1 状态机

每个球在一个时刻只有一个“球权方”：

- `LOCAL_AUTHORITY`：本客户端拥有球，负责这半段飞行、落台、触网和得分事件。
- `REMOTE_AUTHORITY`：对方拥有球，本客户端只做显示和本地预测，不用来判分。

流程：

1. 发球前，发球方客户端拥有球（球在手上/抛球中）。
2. 发球方击球，记录击球后的 `position / velocity / spin / sim_time`，发送 `HitEvent`，球权交给接球方。
3. 接球方从该状态开始本地模拟；它的球拍碰撞、落台、触网判定是权威结果。
4. 接球方回球时，同样发送 `HitEvent`，球权再交回。
5. 如果接球方没接到，由接球方报告 `PointEvent`（例如“我这边二次落台/球出界”），服务器确认比分。
6. 发球方在等待期间仍显示一条本地预测轨迹，但**不以它判分**；它只用于即时视觉。

这个模型的好处：

- 击球方在本地完成碰撞，**击球反馈不吃 RTT**。
- 接球方模拟的是“朝自己飞来的球”，它用本地球拍碰撞，命中判定最自然。
- 不需要服务器把球状态回传给击球方来“批准”这次击球。
- 不需要回滚整个场景，只回滚/切换一颗球。

### 4.2 本地预测球与权威球

为了不让“击球方看到的球”和“接球方权威轨迹”打架，建议保留两层表示：

- **Immediate / Prediction Ball**：本地击球后立即出现，沿击球后的 `BallState` 预测飞行，用于击球视觉、音效、拖尾和触觉反馈。
- **Authoritative Ball**：由当前球权方维护；接球方的模拟结果就是权威结果。

低延迟（例如 RTT < 50 ms）时两者差异很小，可以只显示一个球。高延迟或抖动大时，参考 Eleven 的 PingBall：

- 额外显示一颗沿同一路径、延迟约一个 ping 的“PingBall”；
- 让玩家实际对打的球始终是“对方拍子能正确击中的那颗”；
- 另一颗球只作为自己击球的即时反馈，不做判分。

第一版不需要把 PingBall 做得很复杂：先测量 RTT/jitter，只在高延迟时启用延迟显示；低延迟时关闭，避免视觉重影。

### 4.3 球拍同步

- 本地球拍：物理 180 Hz 驱动，和现在一样；网络发送 60–90 Hz 的采样即可。
- 远端球拍：只用于显示，**不参与本地球的物理碰撞**。用一个 `RemotePaddleProxy`（或 `Paddle.controlled_by = "remote"` 的 visual-only 模式）接收姿态。
- 远端姿态用插值缓冲：保存最近 2–3 个包，显示时间取 `now - 50~80 ms`；位置用 Hermite/线性插值，旋转用四元数 slerp；丢失跟踪时冻结，不要瞬移。
- 发 `valid` 标志：手柄丢失跟踪、换手、暂停时停止更新远端姿态。
- 每个玩家使用稳定的 `slot`（0/1），不要用 Godot 的 `get_instance_id()` 作为网络 ID；本机重启后 ID 会变。

### 4.4 球的网络状态

建议把 `BallState` 定义为：

```text
position: Vec3      // 米
velocity: Vec3      // 米/秒
spin:     Vec3      // 弧度/秒
sim_time: u64       // 本段模拟时间，微秒或 1/180 秒 tick
```

`HitEvent` 至少包含：

```text
rally_id, stroke_id, player_slot
sim_time, ball_state (post-contact)
contact_position, contact_normal
client_tick
```

`BallCheckpoint` 每 10–20 Hz 发送一次当前权威球状态；`BallEvent` 在落台、触网、撞柱、出界时发送。接收方：

- 小误差（< 2 cm / < 0.1 m/s）用插值吸收；
- 大误差或事件不一致时，在下一个可安全时刻重置到权威状态；
- 绝不因为一个迟到包把球拉回很久以前的位置。

### 4.5 固定步长与确定性

当前 `BallKernel` 内部以 1 ms 子步进，但外层 `step_ball` 的 `dt` 来自 Godot 的 `_physics_process(delta)`。网络回放不能依赖本机帧率，需要：

- 网络模式下用累加器固定调用 `step_ball(..., 1.0 / 180.0, ...)`；
- 不要用可变的 `delta` 做权威模拟；
- 所有客户端和服务端加载同一个 `physics_profile`，加入房时校验 `profile_id`/profile hash；
- 网络传输前量化 `position`（例如 0.1 mm）、`velocity`（0.01 m/s）、`spin`（0.1 rad/s），让两端从完全相同的输入开始；
- 跨平台浮点可能有细微差异，不要求“永远零误差”，用 10–20 Hz checkpoint 纠偏即可。

当前 Rust 球核的 `BallKernel.time` 和击球 latch 没有暴露给 GDScript；需要新增一个网络用的重置/快照接口，例如：

```text
reset_for_segment(state, sim_time)
get_network_state() -> {position, velocity, spin, sim_time}
```

不要在每次网络包时重新创建 `BallKernel`，只在球权切换时 reset。

## 5. 比赛规则与发球

### 5.1 比赛状态权威

服务器维护一个很小的状态机（`relay/src/match.ts`），不需要节点/HUD：

```text
phase: MENU / WELCOME / WAITING_SERVE / TOSS / RALLY / POINT / GAME_OVER / PAUSED
server_slot: 0/1
score[2], games[2], games_to_win
rally_id, stroke_seq
```

客户端发送 `PointEvent` / `HitEvent` / `ServeFault`，服务器按规则接受或拒绝，然后广播 `MatchState`。客户端本地可以先预测 HUD，收到 `MatchState` 后校正。

### 5.2 发球

- 服务器决定 `server_slot` 并发送 `ServeStart`。
- 发球方本地用现有的“召球/抛球/挥拍”逻辑；抛球和击球状态通过 `ServeToss`/`HitEvent` 同步。
  当前实现用 `WAITING_SERVE` 阶段的 15 Hz `BALL` 快照携带发球方真实持球/抛球位置，接球方据此放置展示球。
- 接球方看到发球方的球在手上或抛起；不需要让接球方本地物理模拟发球方的手。
- 发球触网 LET、未落自己半台等由接球方权威模拟检测后报给服务器；抛球失败由发球方本地检测并上报。服务器确认最终结果。
- 发球方的本地预测球可以显示，但不能自己先加分。

### 5.3 规则重构

当前 [match_controller.gd](../scripts/match_controller.gd) 同时承担：

- 规则状态机；
- 人类/AI 两侧的具体引用；
- HUD、音效、暂停菜单；
- 发球/得分/局分。

联机前建议拆成：

- `MatchRules`：纯逻辑，输入 `side/event`，输出 `phase/score/server`，无节点依赖，可单测；
- `MatchPresenter`：HUD、音效、暂停菜单；
- `LocalMatchEndpoint` / `RemoteMatchEndpoint`：本地人类、远端人类、AI 的统一抽象。

这样单机 AI、联机、未来观战都复用同一套规则。

## 6. 与现有代码的落点

| 文件 | 需要改动 |
| --- | --- |
| [scripts/main.gd](../scripts/main.gd) | 增加 `OFFLINE_AI` / `ONLINE_HOST` / `ONLINE_CLIENT` 模式；按 `local_slot` 创建本地玩家和远端代理；不再假设 `_human` 永远是 `SIDE_PLAYER`。 |
| [scripts/match_controller.gd](../scripts/match_controller.gd) | 拆出规则状态机；`player_score/ai_score` 改成 `score[2]`；`server` 使用 slot，不再绑定 AI。 |
| [scripts/human_player.gd](../scripts/human_player.gd) | 支持 `setup_side(side)`：本地玩家可能在 +X 端，需要镜像 `XR_RIG_POSITION`、朝向、菜单/HUD 面板位置。 |
| [scripts/paddle.gd](../scripts/paddle.gd) | 增加 visual-only/remote 模式，跳过本地 Jolt 控制；增加稳定的 `network_id`；保留现有本地物理路径。 |
| [scripts/ball.gd](../scripts/ball.gd) | 暴露 `get_network_state` / `apply_network_state` / `reset_for_segment`；网络模式下 `paddles` 只包含本地拍；远端球拍不参与碰撞。 |
| [rust/godot_bridge/src/ball_bridge.rs](../rust/godot_bridge/src/ball_bridge.rs) | 暴露 `BallKernel` 的 `time`/重置接口；不要改变现有 `step_ball` 物理行为。 |
| [rust/physics_core/src/ball.rs](../rust/physics_core/src/ball.rs) | 物理核心原则上不改；增加网络快照/重放测试。 |
| [scripts/game_menu.gd](../scripts/game_menu.gd) | 增加“联机/房间”入口；第一版可用邀请码，暂不做完整匹配。 |
| [scripts/hud.gd](../scripts/hud.gd) | HUD 计分板目前固定在 -X 侧墙；+X 端玩家需要镜像面板或增加第二块板。 |
| 新增 `scripts/network_session.gd` | UDP `PacketPeerUDP` 轮询、序列号、ACK、时钟同步、包分发；每帧限制处理包数，避免影响 90 Hz 预算。 |
| 新增 `rust/net_protocol` / `rust/relay` | 协议类型、二进制编解码、Rust UDP relay；后续影子裁判复用 `pingpong_core`。 |

### 6.1 不建议的做法

- **不要用 `MultiplayerSynchronizer` 同步球/球拍**：它是场景属性复制，默认按固定间隔发 Variant，缺少我们需要的球权、事件顺序、延迟补偿和回滚控制；90 Hz VR 下带宽和抖动都不可控。
- **不要让远端球拍参与本地物理**：否则对方一个迟到姿态就能改变本地球的碰撞，和权威球权冲突。
- **不要把 `MatchController` 直接 RPC 到两端**：规则、表现、节点引用耦合在一起，容易出现两边状态不一致。
- **不要用 TCP/WebSocket 传实时球状态**：控制面可以，数据面不行。
- **不要把房间 token 当成长期账号 token**：短期、一次性、绑定 relay 会话。

## 7. 服务器实现建议

### 7.1 当前实现：Node.js relay + 无头测试客户端

生产中继是 [relay/src](../relay/src)（TypeScript，编译到 `relay/dist/`）：零运行时依赖的 Node.js 服务，明文 UDP，
自带房间管理、可靠流 ACK/重传和 `MatchAuthority` 比分权威。客户端（[online_session.gd](../scripts/online/online_session.gd)、
[online_match.gd](../scripts/online/online_match.gd)）完全不关心服务端语言，只按 PPV3 收发。

只有一份实现：无头回归通过 [test_relay.gd](../tests/test_relay.gd) 启动同一个
`relay/dist/server.js` 进程，端口用 JOIN 探测确认就绪；服务端规则（发球/LET/双跳/宽限期）
由 [relay/test](../relay/test) 的 `node --test` 直接覆盖，客户端侧故障注入则放在 UDP 代理层
（[online_fault_test.gd](../tests/online_fault_test.gd)），不再维护第二份服务器代码。

如将来需要加密与身份认证，可选方案见下文：

在现有 Cargo workspace 中增加：

```text
rust/
├── physics_core/       # 已有，球物理；服务器影子裁判复用
├── godot_bridge/       # 已有，GDExtension
├── net_protocol/       # 新增：消息结构、二进制 codec、版本号
└── relay/              # 新增：tokio UDP relay + 可选 lobby/referee
```

`relay` 的职责：

- 接收 `Join`（带 HTTPS 获取的短期 token），建立 `session_id`；
- 维护 `session -> {slot0_addr, slot1_addr, last_seen}`；
- 转发数据包，在包前加服务器接收时间戳（用于时钟同步/抖动统计）；
- 心跳 1 s，10 s 无包则判离线；
- 包大小上限 1200 bytes，避免 IP 分片；
- 每 IP/每 token 限速，防止 UDP 放大和刷包；
- 记录 RTT/jitter/丢包统计，供匹配和客服排查。

### 7.2 M0 快速替代：Godot headless + ENet

如果希望几天内先看到两个头显动起来，可以用 Godot headless 服务器 + `ENetMultiplayerPeer`：

- 服务器同时做 relay 和房间管理；
- 控制消息用可靠 channel，姿态用 unreliable channel；
- 客户端仍然自己维护球权模型。

优点是复用 GDScript、无需新协议栈；缺点是每个服务器进程带 Godot 运行时，GDScript 处理大量包时 CPU 不如 Rust，长期扩展性一般。可以作为 M0，不建议作为最终正式服务。

### 7.3 区域部署

- 至少准备 3 个区域：华东/华南、香港/新加坡、欧洲/美西（按目标用户调整）。
- 客户端登录时并发 ping 所有 relay，选择 `rtt + 2 * jitter` 最小的节点；匹配时把区域作为硬/软约束。
- 中国区如果公开运营，提前确认 ICP/备案、云厂商 UDP 限制和安全组；PICO 设备走 Wi-Fi 时 NAT 类型差异很大，relay 比 P2P 更省心。
- 同一对玩家如果跨区域，显示“高延迟”提示；不要用“信号格”掩盖实际 RTT。

### 7.4 安全

- M0 封闭测试：短期 token + HMAC 防篡改，不传输账号密码/个人信息。
- 正式版：数据面用 QUIC datagram 或 DTLS 1.3；如果客户端继续用 `PacketPeerUDP`，可在 Rust GDExtension 中封装 `quinn`，但这是一项独立工程。
- 任何客户端上报的比分都不可信；服务器至少校验 `phase / server / score` 合法转移，排位赛再加影子裁判。

## 8. 影子裁判（排位阶段）

服务器不需要实时算球，但可以“事后/旁路”重放：

- 收到 `HitEvent` 后，用 `pingpong_core::ball::BallKernel` 从 post-contact 状态开始模拟；
- 用同一 `physics_profile` 检查落台、触网、出界和下一拍时间；
- 比较客户端上报的 `PointEvent`，不一致时以服务器重放为准；
- 对每个 `HitEvent` 做基本合法性检查：球速 ≤ 42 m/s、旋转 ≤ 900 rad/s、击球点接近球拍、两拍间隔不小于物理下限；
- 保存最近 60 s 的击球/事件环，用于申诉和回放。

这比“服务器每帧跑球并回传”便宜得多，也能在排位赛提供足够的反作弊能力。

## 9. 分阶段实施

### M0：局域网/单区域打通（1–2 周）

- 两个客户端通过 UDP relay 互连；
- 只做 1v1 邀请码/命令行直连；
- 球拍姿态 + 击球事件 + 球权切换；
- 无匹配、无排位、无观战；
- 用 `tc netem` 模拟 0/30/60/100 ms RTT 和 0/10/30 ms jitter。

验收：

- 90 Hz 下网络处理不超每帧 0.3 ms；
- 10 分钟对打无“双方比分不一致”；
- 100 ms RTT 下不出现“对方还没碰到球，自己这边已经判二次落台”的假得分（PingBall/延迟显示生效）。

### M1：可玩房间（2–4 周）

- 房间创建/加入、准备、开始；
- 服务器权威比分/发球权/暂停/认输；
- 区域选择、RTT/jitter 显示；
- 断线重连/超时判负；
- PICO 真机 Wi-Fi 测试。

### M2：匹配与竞技

- 匹配队列、Elo/隐藏分；
- 影子裁判、异常检测、回放；
- P2P 直连优先 + relay fallback（复用同一协议）；
- 观战/好友；语音已用 ADPCM/FEC 跑在 relay 实时包内，后续可评估 Opus/WebRTC 与回声消除。

## 10. 必须提前定的产品问题

1. 首发市场是 PICO 国内、全球，还是 PCVR + PICO 跨平台？这决定 relay 区域和合规。
2. 首版是否需要排位/排行榜？如果只是好友房，M0 可以先不上服务器权威。
3. 是否要语音/观战？这两项会改变控制面和带宽预算。
4. 团队更愿意维护 Rust 服务，还是 Godot headless 服务？如果没有人长期维护服务器，先做 Godot M0 更稳。

## 参考资料

- [Eleven-VR Wiki: Multiplayer](https://eleven-vr.fandom.com/wiki/Multiplayer)
- [Eleven-VR Wiki: Relay vs. P2P connections](https://eleven-vr.fandom.com/wiki/Relay_vs._P2P_connections)
- [Eleven-VR Wiki: Pingball](https://eleven-vr.fandom.com/wiki/Pingball)
- [Eleven Table Tennis 开发者关于 PingBall / Ping Compensation 的说明](https://steamcommunity.com/app/488310/discussions/0/3595590330330031936/)
- 项目内参考：[Rust 球核](../rust/physics_core/src/ball.rs)、[球节点](../scripts/ball.gd)、[比赛控制器](../scripts/match_controller.gd)

## 11. 当前实现位置

当前实现没有引入 Rust 网络 crate，而是用 GDScript 跑通端到端链路：

- [online_protocol.gd](../scripts/online/online_protocol.gd)：固定头部、二进制编解码、消息类型，以及与中继共享的 Phase/Reason 枚举。
- [online_session.gd](../scripts/online/online_session.gd)：UDP 会话、握手、Ping、可靠事件的 ACK/重传与排序。
- [relay/src](../relay/src)：唯一的 relay 实现（房间、转发、可靠流、比分权威），TypeScript + Biome 约束。
- [online_match.gd](../scripts/online/online_match.gd)：球权切换、发球展示、客户端对服务器 MATCH 状态的应用。
- [online_security.gd](../scripts/online/online_security.gd)：中继地址与客户端配置解析。
- [online_voice.gd](../scripts/online/online_voice.gd) / [ping_ball_view.gd](../scripts/online/ping_ball_view.gd)：语音和 PingBall。
- [online_latency_proxy.gd](../scripts/online/online_latency_proxy.gd)：联机 bot 专用的进程内 UDP 延迟代理，用于模拟不同 RTT/抖动。
- [remote_opponent.gd](../scripts/online/remote_opponent.gd)：只显示、不参与本地碰撞的远端球拍。
- [main.gd](../scripts/main.gd)：一级菜单回调、联机模式装配、连接失败/退出恢复。

实现补充：

1. 当前线协议为 **PPV3**；`CREATE` 使用 15 字节、无 `room` 字段的头部，其余包使用 17 字节、带 `room` 的头部。relay 为每个 UDP 来源的两个方向独立维护可靠有序流，
   以 [online_reliable_channel.gd](../scripts/online/online_reliable_channel.gd) 复用窗口、
   去重与重传；上游 ACK 与下游 ACK 分开。窗口满或可靠缺口持续 8 秒会重连，不跳序。
2. relay 绑定 room/slot/来源地址，先执行规则校验再转发。`MATCH` 只能由保留 slot 2 的
   服务器发送；游戏消息带回合 ID，球检查点再带击球段 ID 和击球者。
3. `MATCH` 在状态变化时可靠发送，约 5 Hz 发送恢复快照，包含在线 slot 位图；
   客户端遗漏对手上线通知也能恢复 READY 流程。发球超时生成新回合并重置本地物理。
   `RALLY` 25 秒无新击球时中继触发卡球保护，不改变比分并重新发球。客户端用服务器
   包序号约束 `PEER_JOINED`/`PEER_LEFT` 与 `MATCH` 在线位图，避免抖动/丢包下旧快照
   覆盖新上线事件。
4. 主球在击球后继续 180 Hz Rust 预测，按历史同龄状态比较 15 Hz 接收方检查点，
   渐进吸收误差。球权切换重置原生接触锁，远端拍始终只显示。
5. PingBall 只记录本地出球段，收到接球方的 `HIT_ACK` 才显示；回球、暂停和计分
   清除。延迟使用经对手 echo 测得的 RTT，而不是客户端到 relay 的 RTT。
6. 客户端静默 4 秒会重连；服务器依据每秒心跳，连续 3 个心跳（3 秒）无包即暂停并保留 token 45 秒；连续
   失败自动重试，客户端绝对重连期限不延长。暂停键允许在自己的重连期间退出：客户端保留一个
   后台会话，重连成功后立即发送 LEAVE，避免对手白等完整的宽限期；后台会话只保留 10 秒。
7. 关闭语音不初始化音频/权限；Android 等待授权后才开始录音。采集帧经 IMA ADPCM
   4:1 压缩，每个包携带上一帧作为 FEC；接收端按序列号补帧、渐弱 PLC 和自适应抖动
   缓冲（60–200 ms）。发送帧、接收环形队列、协议缓冲和快照字典复用；可靠事件的有界
   留存仍有必要的分配。播放端高通与轻度压缩用于稳定音色，不替代 Opus/回声消除。
8. [物理联机回归](../tests/online_physics_test.gd) 通过真实抓握抛球、原生碰撞和自然
   接触得分；[网络故障回归](../tests/online_fault_test.gd) 在 UDP 上注入丢失、
   重复、乱序和静默黑洞；[双进程 E2E](../tests/online_two_bot_e2e.py) 启动真实 relay
   和两个独立 bot 进程，覆盖延迟/抖动、4%/12% 丢包、断网重连、宽限期到期、加入竞态
   和同房间重新开始；视觉探针校验球网格/透明度/运动与双方球拍镜像，语音探针用合成
   440 Hz PCM 走 ADPCM/FEC 后校验解码 SNR。它们验证逻辑与真实进程边界，不代替双头显
   延迟、持续帧率及语音验收。

操作、配置和无头测试命令见 [multiplayer.md](multiplayer.md)。
