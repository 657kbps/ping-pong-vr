# 联机对战

当前联机是 **纯 UDP 中继 + 服务器权威比分 + 接球方本地球权** 的实现。
中继服务用 **TypeScript** 编写（[relay/src](../relay/src)，编译到 `relay/dist/`），运行时零依赖，
不需要证书、TLS 或任何 Godot 运行时。
客户端和中继使用 **PPV3**；双方必须同时更新，旧 PPV2 包会被拒绝。
中继负责房间、比分、发球权、断线宽限期和比赛阶段；客户端只负责本地球拍/球模拟。

> **没有加密与身份认证。** 任何能访问中继 UDP 端口的人都能读取、伪造或篡改房间流量，
> 包括比分和球权。请只在可信网络（家里/局域网）中开放端口，不要直接暴露到公网。

## 玩法与菜单

主菜单分为一级模式页、单人设置页、联机页和赛后页。联机页顶部是 `创建房间` / `加入房间`
两个 tab，创建和加入不再分成两个独立页面：

- 一级菜单：`单人游戏` / `联机游戏` / `退出游戏`。
- `单人游戏`：原来的 AI 难度、赛制、常用手设置，带 `返回` 按钮。
- `联机游戏 · 创建房间`：赛制、常用手、房间密码、`PingBall`、`语音`、`创建房间`。
  房间号由 relay 自动分配，客户端不再输入；房间密码可留空，默认无密码。
- `联机游戏 · 加入房间`：展示 relay 返回的可加入房间列表；带密码的房间在右侧显示小锁图标，
  点击后弹出密码输入框。列表每 2 秒自动刷新，也可以按 `刷新` 手动刷新。
- 赛后页：`GAME_OVER` 后按暂停键只显示 `重新开始` / `退出房间` 两项。打开这个菜单
  不会断开房间；`退出房间` 才关闭会话并回到联机页。

两台设备联机：

1. 一台选择 `创建房间`，设置可选密码后确认；relay 分配四位房间号，HUD 会显示该房间号。
2. 另一台打开 `加入房间`，在房间列表中选择对应房间；有密码时输入密码。
3. 双方发送 `READY` 后，服务器开始比赛。房主先发，之后按每两分轮换；10:10
   后每分轮换。
4. 比赛结束后双方都点击 `重新开始`，服务器在原房间直接开始新一场；只有一方确认时
   会保持等待，不会误开下一场。

## 启动中继（Node.js）

需要 **Node.js 24**，不需要 Godot。仓库根目录的 `.nvmrc` 固定 Node 24，`relay/package.json` 的
`engines` 也限制为 `>=24 <25`。在能同时被两台设备访问的机器上运行：

```sh
cd relay && npm ci && npm run build   # 首次：安装 TypeScript/Biome 并编译到 dist/
node dist/server.js --port=31234 --bind=0.0.0.0
```

### 构建单文件可执行中继（发布用）

发布包可以把 relay 编译成单个平台原生可执行文件，运行时不需要安装 Node.js：

```sh
cd relay && npm ci
npm run build:sea
# 输出：../dist/pingpong-relay-linux-x64（文件名随构建平台/架构变化）
```

构建机仍需要 **Node.js 24**，因为 SEA（Single Executable Application）会把当前 Node
运行时一起嵌入；产物必须和构建平台/架构一致。构建脚本会先用 esbuild 把 ESM
TypeScript 打成一个 CommonJS bundle，再用 postject 注入当前 Node 二进制，并启动一次
临时端口做 `RELAY_SERVER_READY` 冒烟测试；同时生成 `.sha256`。注入流程目前在 Linux
x64 上验证；macOS 需要额外的 Mach-O 段名/签名处理，Windows 已签名二进制需先移除签名，
不要直接照搬本脚本产物。

运行方式：

```sh
./dist/pingpong-relay-linux-x64 --port=31234 --bind=0.0.0.0
```

成功日志包含（`port=0` 时由系统分配临时端口，实际端口以日志为准）：

```text
RELAY_SERVER_READY {"bind":"0.0.0.0","port":31234,"tls":"none"}
```

可选参数：

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--port=` | `31234` | UDP 端口；`0` 表示由系统分配 |
| `--bind=` | `0.0.0.0` | 监听地址 |
| `--parent-pid=` | 无 | 可选：监视该进程；只用于 `--with-relay` 的 bot 子进程场景 |

中继没有固定轮询循环：收包在 socket 回调里同步处理，其余（可靠包重传、对端存活、
比赛相位、MATCH 快照、宽限期清理）各自登记绝对截止时间，进程 `setTimeout` 睡到最早的
那一个。没有房间也没有连接时**一个定时器都不装**，空闲 CPU 占用为 0；只有显式传入
`--parent-pid=` 时才会额外安装一个 1 秒的父进程存活检查。

- 需要在防火墙/云安全组放行 **UDP 31234**（不是 TCP）。
- 进程日志用 `RELAY_SERVER_READY` / `RELAY_STOPPED` 两行 JSON 标记，便于 systemd/journal 采集。
- 源码是 TypeScript（`strict` + `noUncheckedIndexedAccess` + `erasableSyntaxOnly`），用 Biome 做 lint/格式化；
  改动后运行 `cd relay && npm run verify`（= `tsc --noEmit` + `biome check` + `npm test`，其中 `npm test` 会先 build 再运行 Node 测试）。`npm run build` 输出到 `relay/dist/`。

### Linux 云服务器常驻（systemd）

1. 把程序放到 `/opt/ping-pong-vr`：源码部署安装 Node.js 24（`relay/` 目录）；单文件部署
   只需把 `pingpong-relay-linux-x64` 放到该目录，无需安装 Node.js。
2. 创建低权限账号并安装服务单元：

```sh
sudo useradd --system --home-dir /var/lib/pingpong-relay --create-home --shell /usr/sbin/nologin pingpong
sudo chown -R pingpong:pingpong /opt/ping-pong-vr /var/lib/pingpong-relay

# 源码部署（Node.js 运行 dist/server.js）
sudo cp /opt/ping-pong-vr/tools/systemd/pingpong-relay.service /etc/systemd/system/
# 单文件部署（使用 release 包中的 pingpong-relay-linux-x64）
# 仍安装为同一个单元名，后续 enable/journalctl 命令无需区分部署方式。
sudo cp /opt/ping-pong-vr/tools/systemd/pingpong-relay-single.service /etc/systemd/system/pingpong-relay.service
sudo systemctl daemon-reload
sudo systemctl enable --now pingpong-relay
sudo journalctl -u pingpong-relay -f
```

3. 放行 UDP：

```sh
# Ubuntu / Debian (ufw)
sudo ufw allow 31234/udp

# Fedora / RHEL / Rocky (firewalld)
sudo firewall-cmd --permanent --add-port=31234/udp && sudo firewall-cmd --reload
```

## 配置客户端

客户端只需要知道中继地址，没有证书文件。优先级从高到低：

当前正式应用的默认中继是 **`49.235.191.8:31234`**（UDP）；可用命令行、环境变量或
`online.json` 覆盖。

1. 命令行：`--relay=49.235.191.8:31234`（或用 `--config=/path/online.json` 指定配置文件）
2. 环境变量：`PINGPONG_RELAY`
3. 配置文件：`user://online.json`；Android/PICO 额外读取应用外部数据目录
   `/sdcard/Android/data/<package>/files/online.json`（正式包 `com.miragevr.tt`、
   诊断包 `com.miragevr.debug_tt`）

`online.json` 内容示例：

```json
{
  "relay": "49.235.191.8:31234",
  "voice": true,
  "pingball": 0
}
```

- `relay` 支持 `host:port`、纯主机名（用默认端口）和 `[IPv6]:port`。
- `pingball`：`0=自动`、`1=开`、`2=关`。`voice` 为布尔值。
- 头显连接 USB / ADB 后，可用 [deploy_pico_online.py](../tools/deploy_pico_online.py)
  一键写入 `online.json`（默认同时写正式包和诊断包目录，要求先在头显启动过一次游戏
  或系统允许创建外置应用目录）：

```sh
python3 tools/deploy_pico_online.py --relay 49.235.191.8:31234
```

## 单头显联机测试（与模拟对手联机）

只有一台 VR 头显时，可在电脑上运行无头模拟对手 [online_bot.tscn](../scenes/online_bot.tscn)。
它复用真实六档 `AIPlayer`、Rust `PingPongBall`/`SoftNet` 物理内核与 `OnlineSession`，
通过完整 PPV3 协议与头显对打（真实发球抛击、90 Hz 远端球拍同步、180 Hz 本地碰撞、
球权切换、PingBall 与服务器权威计分）。

### 一条命令（自动拉起 Node 中继）

```sh
godot --headless --xr-mode off --path . \
  --scene res://scenes/online_bot.tscn -- \
  --with-relay --bind=0.0.0.0 --port=31234 \
  --create --difficulty=4 --wins=1
```

`--with-relay` 会用 `node relay/dist/server.js` 启动真实中继子进程（可用 `PINGPONG_NODE`
指定 node 路径）。relay 会带 `--parent-pid` 监视 bot：即使 bot 被 SIGKILL，relay 也会在
约 1 秒内退出；bot 启动时还会清理同端口上次留下的 PID 并先探测端口。如果端口上已经有
**旧版本中继**在监听，bot 现在会直接报“relay port ... already in use”，不会再静默连上
旧进程。启动前先停掉旧进程；然后查本机局域网 IP（例如 `192.168.1.10`），把地址写进头显：

```sh
python3 tools/deploy_pico_online.py --relay 192.168.1.10:31234
```

戴上头显：`联机游戏` → **加入房间** → 在房间列表中选择 bot 创建的房间，即可与 4 档（专业）对手对打。

### 连接已有中继

手动启动的中继是独立的外部进程，**不会**自动监视 bot 退出；它需要由你用 Ctrl+C、
`systemctl stop` 或 `pkill` 停止。只有 `--with-relay` 的 bot 子进程才会传
`--parent-pid` 并在 bot 消失后自动退出。

```sh
# 外部中继 + bot 先建房，头显从 relay 房间列表加入：
node relay/dist/server.js --port=31234 --bind=0.0.0.0 &
godot --headless --xr-mode off --path . \
  --scene res://scenes/online_bot.tscn -- \
  --relay=127.0.0.1:31234 --create --difficulty=5

# 带密码房间：bot 创建时设置密码，头显加入时输入同一密码：
godot --headless --xr-mode off --path . \
  --scene res://scenes/online_bot.tscn -- \
  --relay=127.0.0.1:31234 --create --password=2468 --difficulty=5
```

| 参数 | 说明 |
| --- | --- |
| `--with-relay` | 用 Node 子进程启动中继（配合 `--bind=`、`--port=`） |
| `--relay=HOST:PORT` | 连接外部中继（也可用 `--config=/path/online.json`） |
| `--create` / `--join` | 创建房间（默认）或加入房间；`--join` 未指定 `--room` 时通过 relay 房间列表自动发现可加入房间 |
| `--room=1234` | 仅用于 `--join` 指定已知房间；`--create` 模式下会被忽略，房间号始终由 relay 分配 |
| `--password=...` | 房间密码；创建和加入使用同一个值，默认无密码 |
| `--difficulty=1..6` | `1=入门`、`2=普通`、`3=业余`、`4=专业`、`5=大师`、`6=不可战胜` |
| `--wins=1\|3\|4` | `--create` 建房时的赛制 |
| `--latency-ms=0..5000` | 模拟 bot 侧双向网络延迟，按 RTT 计（双向各一半，例如 `120` ≈ 单程 60 ms）；默认 `0` |
| `--jitter-ms=0..1000` | 每个包在固定延迟上再叠加的随机抖动；默认 `0` |
| `--once` | 打完整场后退出；默认常驻并在结束后重置房间 |
| `--debug-log` | 输出 `BOT_DIAG` 联机诊断并写入 `user://online_bot_diag.log` |

例如在本地 120 ms RTT 条件下测试 PingBall 和球权切换：

```sh
godot --headless --xr-mode off --path . \
  --scene res://scenes/online_bot.tscn -- \
  --with-relay --port=31234 --difficulty=4 --wins=1 \
  --latency-ms=120 --jitter-ms=10
```

`--latency-ms` 只影响 bot 进程自己的 UDP 收发：bot 与中继之间使用一个进程内 UDP 代理，
两个方向各延迟一半，因此头显测到的 peer RTT 也会包含这段延迟，适合对比 0/50/100/200 ms
等状态下的接球、PingBall 和计分表现。受中继 3 秒心跳超时限制，双向 RTT 建议不超过约
2000 ms。默认常驻模式在比赛结束、对手离开或断线后会自动回收房间并让 relay 重新分配房间号，
可连续进行多场测试；`--once` 适合单场脚本。

### 联机诊断日志

排查联机发球、PingBall 或 AI 行为时，在 bot 命令后加 `--debug-log`；bot 会打印
`BOT_DIAG` 并把同样的内容写入 `user://online_bot_diag.log`（启动时会打印完整路径）。
debug APK 的 `ONLINE_DIAG` 会写入设备
`/sdcard/Android/data/com.miragevr.debug_tt/files/debug_logs/<session>.log`，包含比赛阶段、
发球方、快照接收、PingBall 可见性与球透明度。若日志中没有 `REMOTE_SERVE_BALL`，说明
接收端没有收到服务端的 `WAITING_SERVE` 球位快照，应检查/重启中继。

设备日志按标签分区：`SESSION_*`（连接、重连、RTT、房间与语音收发）、`ONLINE_*`
（比赛阶段、发球、PingBall）、`VOICE_*`（麦克风权限/采集 RMS/峰值/队列/丢包）、
`REMOTE_*`（远端球拍包间隔与插值误差）、`PINGBALL_*`（延迟球采样与显示）、
`MENU_*`（联机 tab、房间密码输入与联机选项）、`AUDIO_*`（击球/落台/得分音频门控；
判定后由可见主球播放接触音，`AUDIO_VISUAL_CONTACT` 仅在延迟视觉路径启用时出现）、
`NET_*`（大厅与断线重连 UI 事件）。`SESSION_BALL_TX` / `SESSION_BALL_RX`
会记录发球球位和回合 BALL 快照的发送/接收计数、`rally_id`、`stroke_id`、发球方
与位置，用来区分“客户端没发”“中继没转发”“接收端没收到”三种情况。bot 的
`user://online_bot_diag.log` 还会记录 `AI_*`、`HUMAN_*`、`BALL_CHECKPOINT`、
`REMOTE_PADDLE` 与 `SESSION_*`。

## 网络模型

```text
客户端 A ══ UDP ══┐
                  ├── Node.js RelayServer（房间 + 比分权威 + 转发）
客户端 B ══ UDP ══┘
```

- **传输**：明文 UDP。中继按来源地址识别连接；换端口或换 NAT 映射等于新连接，
  需要靠重连 token 找回 slot。连接表按房间数设上限（最多 8192 个来源），超过的新来源包直接丢弃，避免公网地址扫描无限占用内存。
- **握手/房间**：`CREATE` 包不含房间号字段，只携带可选密码，由 relay 分配房间号；`JOIN` 携带房间号与密码；
  `LIST`/`ROOM_LIST` 提供大厅房间列表（房间号、密码标记、在线人数）。`ROOM` 返回 slot 和
  房间重连 token。握手每 500 ms 重试；重复请求返回原 slot/token，首个 `ROOM` 丢失也不会另建房间。
  密码是明文 UDP 上的房间入口限制，不是加密或身份认证。
- **球拍**：90 Hz 发送本地拍位姿、线速度、角速度；远端只做显示，不参与本地碰撞。远端使用三包窗口（33.3 ms）插值，并在丢包时短暂按线速度外推，降低 10 ms 级抖动带来的卡顿。
  远端拍按三包窗口插值，首个真实姿态到达前不显示固定锚点占位拍，
  避免开局或发球时闪到发球位置。
- **发球球位**：`WAITING_SERVE` 期间，发球方以 90 Hz `BALL` 快照发送手中/抛球球位；
  接球方把远端球平滑放在该实际锚点上，而不是固定占位点，避免发球瞬间跳到 AI 球拍/发球点。
- **PingBall 视觉**：PingBall 使用与主球相同的颜色并保持不透明，是延迟到达的权威视觉球；
  PingBall 出现时，击球方的主预测球在 0.3 秒内降到 0% 不透明度（完全透明）。
  回合进入 `POINT` / `GAME_OVER` 后，主球会先对齐 PingBall 最后显示的位置和速度，再隐藏 PingBall、
  立即恢复主球不透明度，所以判定后的球既可见也能被本地球拍继续击打；下一发球再复位。
  收到对手回球、暂停、重新发球或 PingBall 采样暂时为空时，主球同样立即恢复可见，
  不会留下“两边都透明”的空档。
- **语音**：16 kHz 单声道、20 ms 一帧；使用 IMA ADPCM 4:1 压缩（每帧 163 B），
  每个语音包还携带上一帧作为 FEC。接收端按序列号补齐缺帧：单包丢失直接由下一包恢复，
  连续丢失用 20 ms 渐弱 PLC 填充；抖动缓冲从 60 ms 起步，随抖动/欠载自动升到最多
  200 ms。播放端带 90 Hz 高通与轻度压缩，减少闷响和音量忽大忽小。含 FEC 的语音带宽
  约为 16 KB/s，比原始 PCM 减半，弱网下仍会优先保证连续发声而不是每丢一包停顿一次。
  语音包格式已从原始 PCM 改为 ADPCM/FEC；中继与两端应一起更新。新中继仍接受旧 PCM
  上行包，但旧客户端无法解码新的 ADPCM 下行包。
- **回合结束**：`POINT` / `GAME_OVER` 阶段主球继续按物理飞行，本地球拍仍可继续击球（但
  `_on_local_hit` 已在非回合阶段锁定，不会改变比分或发送网络事件）；只有下一回合
  `WAITING_SERVE` 的 `_apply_serve_setup()` 才停止并复位；与单机行为一致。
- **球网提示**：联机比赛复用单机的 `NetNotice` 逻辑与文本：比赛进行中的等待、发球、回合等
  普通状态只记录不弹提示；得分显示 `得分！`，失分只显示原因，LET 显示发球触网/回合超时，
  赛末显示 `比赛获胜` / `比赛结束`，颜色与单机一致。
- **球权**：击球方本地完成碰撞后发送 `HIT`，球权交给接球方；接球方用 Rust
  `BallKernel` 继续模拟，并上报落台/触网/出界事件。击球方的主球继续以 180 Hz 预测；
  15 Hz 检查点按同一击球段的历史时间比较误差，渐进修正位置/速度/旋转。
- **比分权威**：中继的 `MatchAuthority` 校验球权、发球顺序、落台/触网/出界事件，
  计算比分、发球权、局分和比赛阶段，再以 `MATCH` 快照广播给双方。25 秒没有新击球时
  与单机一致触发卡球保护：进入 `POINT` 并重新发球，不改变比分。
- **在线状态顺序**：客户端用服务器包序号约束 `PEER_JOINED`/`PEER_LEFT` 与 `MATCH`
  中的在线位图，避免抖动/丢包下旧的在线快照覆盖新的上线事件。
- **可靠事件**：每条 UDP 会话的两个方向分别维护可靠序列，从 1 开始，ACK 在中继
  终止；上行和下行分别重传。接收窗口 256 包，120 ms 重传，超过 8 秒未确认
  或发送窗口耗尽则重建连接。乱序先缓存，重复只确认，禁止在缺包时跳序交付。
- **来源校验**：中继将房间、slot 绑定到来源地址，先校验长度、消息类型、
  回合和球权，再更新规则并转发；客户端不能发布 `MATCH`/`POINT`。
- **回合隔离**：游戏消息包含 `rally_id`；新回合会重新装配发球状态；旧回合事件被丢弃。
  发球触网只记录标记，必须随后合法落到接发方台面才判 LET。
- **坐标镜像**：客户端本地玩家都在 -X 端；接收对手状态时绕 Y 轴旋转 180°。

## 断线重连

- 心跳每秒发送（`PING`）。中继连续 **3 个心跳（3 秒）** 没有收到该 slot 的任何包，就把比赛置为 `PAUSED` 并通知对手，保留 slot/token **45 秒**。
  阈值是 `PEER_TIMEOUT_US = 3 × HEARTBEAT_INTERVAL_US`，改心跳频率时超时会跟着变。
- 客户端 4 秒没有收到中继包即开始重连，立即暂停本地球、持球交互和 PingBall。
- 客户端自动重建 UDP 会话，并发送带 token 的 `RECONNECT`；失败后间隔 500 ms 再试，
  连续失败不会重置最初的 45 秒截止时间；成功后在原 slot 恢复。
- 双方重新 `READY` 后，服务器从 `WELCOME` 恢复，当前回合重置为发球，不扣分。
- 超过宽限期，服务器判剩余一方获胜（`FORFEIT`）；若尚未开球（`WAITING`/`WELCOME`），
  对手离开只会回到大厅，不产生比分和局分。

## 自动化测试

```sh
# 真实 Node.js 中继（无头，默认 90 FPS 调度）
python3 tests/run_tests.py --fps 90 --suite online_test --suite online_main_test \
  --suite online_physics_test --suite online_fault_test --suite online_bot_test

# 双进程端到端：真实 relay + 两个独立 bot 进程，注入延迟/抖动/丢包/断网
python3 tests/online_two_bot_e2e.py
python3 tests/online_two_bot_e2e.py --scenario outage_reconnect --scenario rematch

# Node.js 中继与真实客户端的互通
python3 tests/relay_node_test.py
```

- `online_test` 覆盖 UDP 握手、房间、球拍镜像、开局、球权切换、得分、下一发球、
  ADPCM 编解码/FEC、PingBall、断线暂停和 token 重连。
- `online_main_test` 启动两个完整 `main.tscn`，覆盖菜单创建/加入、HUD、真实 UDP 得分、
  赛后菜单不断线、重新开始请求和退出房间返回联机页。
- `online_physics_test` 用自由手抛球、真实 Rust 拍球碰撞完成得分。
- `online_fault_test` 用可丢包/重排的中继与 UDP 黑洞代理覆盖各类故障，按墙钟运行。
- `online_bot_test` 驱动真实 `online_bot.tscn` 与玩家联机栈。
- `online_two_bot_e2e.py` 启动一个真实 Node.js 中继和两个独立 Godot bot 进程，通过
  真实 UDP 对打；覆盖 clean、延迟/抖动、4%/12% 丢包、重复包、乱序、6 秒断网重连、
  45 秒宽限期到期、加入竞态、同房间重新开始、球体/球拍视觉一致性和合成语音。默认把
  弱侧 bot 设为只发球不接球以减少时长，clean 场景仍让两侧 AI 完整对打。视觉探针检查
  球网格可见性、透明度、运动范围和两侧球拍位姿/镜像误差；语音探针把 440 Hz 合成 PCM
  经真实中继、ADPCM、FEC 和丢包/抖动发送后解码，校验队列与 SNR。每次结果写入
  `tests/results/e2e-two-bot/<时间>/summary.md`，`summary.json` 同时保存视觉与语音指标；
  测试设计、故障注入和扩展方法见 [online-e2e-testing.md](online-e2e-testing.md)。
- `relay_node_test.py` 启动 `relay/dist/server.js` 并用真实客户端验证 CREATE/JOIN、
  MATCH 广播、PING/PONG、双向转发与 LEAVE。

## 已知限制

- 没有加密、没有身份认证：可被窃听、伪造与作弊；房间密码只在大厅入口校验，
  不是加密，也不能防止暴力尝试。
- 没有匹配、好友、排位、Elo、观战、锦标赛。
- 语音使用 IMA ADPCM + FEC + PLC，不是 Opus，也没有回声消除/降噪；VR 头显应使用耳机。
- 没有 P2P 直连/TURN；中继是唯一路径。
- 一局一房：同一 `GAME_OVER` 房间支持双方确认后重新开始，但不再接受新对手；
  bot 常驻模式会自动回收并重建房间，普通房间如需换人请返回菜单创建新房间。
- 单区域中继，没有跨区域调度/自动选优。
- 远端球拍采用 90 Hz 快照 + 三包窗口插值/短时外推；网络延迟和抖动仍会叠加在远端显示上，无法消除物理 RTT。
