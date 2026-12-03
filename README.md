# Ping Pong VR

基于 **Godot 4.7.2、OpenXR 和 Rust 原生物理** 的 VR 乒乓球项目（Jolt 负责球拍刚体与控制器跟踪），面向头显与双控制器游玩。提供玩家对战 AI、比赛计分、左右手选择，以及用于物理调校的训练场。

当前实现使用 Blender Cycles 离线光照图集、运行时静态合批、可变形球网、真实碰撞音效与持拍手触觉反馈。桌面窗口用于镜像或开发预览；无头模式用于自动验证。

## 环境要求

| 用途 | 要求 |
| --- | --- |
| 编辑与运行 | Godot **4.7.2 stable**；球/球拍/球网使用 Rust GDExtension，Jolt 负责球拍刚体与控制器跟踪 |
| VR 游玩 | 支持 OpenXR 的头显、双控制器及已启动的 OpenXR runtime，例如 SteamVR、PICO Connect 或 Quest Link |
| 自动测试 | Godot 4.7.2、PowerShell 7；常规测试不需要头显 |
| 联机中继 | 源码运行/构建需要 Node.js 24（仓库根目录 `.nvmrc`）；发布包可生成无需 Node 的 Linux 单文件，详见[联机说明](docs/multiplayer.md) |
| Android / PICO 构建 | 匹配版本的 Godot Android 导出模板、Android SDK、JDK、apktool、PICO OpenXR loader 与本地签名配置，详见[构建说明](docs/apk-build.md) |
| 美术重烘焙（可选） | Blender 5.2 系列、可用的 Cycles OPTIX GPU 和原始 Blender 场景，详见[重烘焙说明](docs/rebaking.md) |

游戏运行所需的 GLB、纹理、光照图集、字体和音频均保存在仓库中。本地引擎、SDK、签名密钥、APK 和导入缓存不纳入版本管理。

## 快速开始

以下命令均在项目根目录的 PowerShell 中执行。将 `$godot` 改为实际安装的 Godot 路径；如果已加入 PATH，可使用 `godot`。

```powershell
$godot = 'godot'

# 首次打开或更新资源后，先完成导入。
& $godot --headless --xr-mode off --editor --import --path .

# 在编辑器中打开项目。
& $godot --editor --path .

# 启动头显的 OpenXR runtime 后运行游戏，或在编辑器中按 F5。
& $godot --path .
```

没有可用 OpenXR runtime 时，图形模式会报错退出。玩家默认站在球台负 X 端，球台中心为世界原点。

只查看场景时，在编辑器打开 [main.tscn](scenes/main.tscn) 或 [arena.tscn](scenes/arena.tscn)，无需启动头显。可选中主场景的 `EditorPreviewCamera` 使用相机预览；球、球拍、玩家手与计分 UI 由运行时生成。

## 游玩与操作

进入游戏后，用任一控制器指向悬浮菜单，再按 Trigger 或 Grip 选择赛制、AI 难度与常用手，点击“开始游戏”。支持一局一胜、五局三胜和七局四胜；每局先得 11 分且领先 2 分获胜。

| 输入 | 操作 |
| --- | --- |
| 自由手按住 Trigger / Grip | 在允许发球时将球召到掌心 |
| 保持按住、上抬自由手后松开 | 按控制器真实速度抛球，再挥拍击打 |
| 挥动或转动持拍手 | 击球；拍速、拍面角度和切向刷动共同影响出球及旋转 |
| 左手柄摇杆 | 平面移动 |
| 右手柄摇杆 | 连续水平转向与俯仰 |
| A / B / X / Y 或 Menu / Select | 暂停 / 恢复比赛；联机赛后打开赛后菜单 |
| 暂停菜单“重新开始” | 单机时应用所选赛制、AI 难度与常用手，重置整场比赛 |
| 一级菜单“退出游戏” | 关闭游戏 |
| 联机赛后“重新开始 / 退出房间” | 双方确认后在同一房间开新一场，或断开房间返回联机菜单 |

菜单开始或恢复后，需要先松开自由手按键，再次按下才能召球，避免菜单点击误触发球。正常回合中不能召球。

AI 提供 **入门、普通、业余、专业、大师、不可战胜** 六档，菜单选择在开局或重新开始时生效。入门、普通主动喂出慢速高球，为玩家提供扣杀机会；业余及以上逐步加入搓削、上旋、侧旋、变线与旋转发球，大师与最高档跨回合组合弧线、旋转和落点，最高档采用零反应延迟和每物理步预测。各档移动、反应、技术与物理验证范围见 [AI 说明](docs/ai.md)。

### 训练场

```powershell
& $godot --path . -- --test-range
```

提供 30 cm / 100 cm 落球、上旋、下旋、侧旋、连续喂球与发球练习。A / X 切换模式，Trigger 发射，Grip / B / Y 重置；发球练习使用自由手召球与抛球。训练场同样需要头显。

## 联机对战

主菜单可选择 `单人游戏` 或 `联机游戏`。联机模式通过 **纯 UDP 中继** 连接两名玩家，
中继用 **Node.js** 实现（零依赖、无需证书）：服务器权威比分/发球权，客户端保持接球方
本地球权；支持断线重连、PingBall 延迟双球和 ADPCM 压缩语音（带 FEC 与抖动缓冲）。正式构建默认中继为
`49.235.191.8:31234`（UDP），可用 `online.json` 覆盖；中继启动、房间号和配置见
[联机说明](docs/multiplayer.md)。**流量未加密**，请只在可信网络中开放端口。

```sh
# 在可被两台设备访问的机器上启动中继（Node.js 24，首次先编译 TypeScript）
cd relay && npm ci && npm run build && cd ..
node relay/dist/server.js --port=31234 --bind=0.0.0.0

# 发布用：生成不依赖 Node.js 的 Linux 单文件
cd relay && npm ci && npm run build:sea && cd ..
./dist/pingpong-relay-linux-x64 --port=31234 --bind=0.0.0.0

# 只有一台头显时，一条命令启动中继 + 模拟联机对手（房间号由 relay 分配）
godot --headless --xr-mode off --path . \
  --scene res://scenes/online_bot.tscn -- \
  --with-relay --bind=0.0.0.0 --port=31234 \
  --create --difficulty=4
```

PICO 头显可用 `python3 tools/deploy_pico_online.py --relay <IP>:31234` 一键通过 ADB 写入
`online.json`。服务器在断线后保留 45 秒重连窗口；联机菜单可设置 PingBall 自动/开/关和
语音开关。systemd 云部署与单头显模拟对打完整说明见 [联机说明](docs/multiplayer.md)。
当前仍未包含加密、匹配、排位、P2P 直连和完整反作弊。

## 自动验证

首次执行前先完成资源导入，再运行：

```powershell
# 菜单、运行时、物理、接触、AI、球网、环境、音效、轻震，以及合批与受光回归。
./tests/run_tests.ps1 -Godot $godot

# 按三个显示帧率验证；物理步频保持项目设置的 180 Hz。
./tests/run_tests.ps1 -Godot $godot -RenderFps 72,90,120

# 双进程真实网络 E2E（一个 relay + 两个 bot，注入延迟/抖动/丢包/断网）
python3 tests/online_two_bot_e2e.py
```

测试入口会检查结果标记、检查数、失败数、进程退出状态和脚本 / 引擎诊断。输出写入被 Git 忽略的 `tests/results/`，不会覆盖玩家调试日志。其他诊断及 Python 测试见[测试说明](tests/README.md)。

自动测试用于验证数值和程序行为；头显上的击球手感、追踪延迟、画面和持续帧率仍需要实机验收。历史检查数量与设备测量不代表当前版本结果。

## 项目结构

```text
ping-pong-vr/
├── assets/                 # 模型、纹理、图集、音频、字体与材质
├── scenes/                 # 主场景与已序列化的静态球馆
├── scripts/                # 游戏、XR、物理、AI、UI、联机与运行时优化
├── shaders/                # 球网金属反射 shader
├── tests/
│   ├── fixtures/           # 受版本管理的固定输入（例如相机机位）
│   └── results/            # 本地生成结果，不提交
├── tools/                  # 场景生成、美术处理、预览与 APK 构建工具
├── docs/                   # 构建、光照与维护说明
├── project.godot           # Godot 工程入口
└── export_presets.cfg      # Android 导出预设，不含签名凭据
```

`.tools/` 用于本地工具链、原始美术输入与备份，`build/` 用于构建中间文件和本地签名配置，`dist/` 用于 APK；三者均被忽略。部分旧版性能对照探针需要本地备份输入，详见[测试说明](tests/README.md)。

主要运行模块：

| 模块 | 职责 |
| --- | --- |
| [main.gd](scripts/main.gd) | OpenXR 初始化、单机/联机入口、场景组装与事件连接 |
| [human_player.gd](scripts/human_player.gd) / [paddle.gd](scripts/paddle.gd) | 控制器挂载、召球 / 抛球、追踪及球拍刚体 |
| [ball.gd](scripts/ball.gd) / [game_constants.gd](scripts/game_constants.gd) | 球的空气动力、碰撞与共享胶皮接触模型 |
| [ai_player.gd](scripts/ai_player.gd) / [trajectory.gd](scripts/trajectory.gd) | AI 拦截规划、挥拍与轨迹预测 |
| [scripts/online/](scripts/online/) | UDP relay、联机会话、球权/比分同步与远端球拍代理 |
| [match_controller.gd](scripts/match_controller.gd) | 单机比赛阶段、发球、计分与胜负规则 |
| [room_builder.gd](scripts/room_builder.gd) / [soft_net.gd](scripts/soft_net.gd) | 静态球馆组装与球网变形 |
| [cycles_static_batching.gd](scripts/cycles_static_batching.gd) | 按当前几何、UV2 和材质生成静态批次 |

## 渲染、构建与维护

当前默认配置为 Windows Mobile / D3D12，Android/PICO Compatibility；XR 原生渲染倍率 `1.0`、2× MSAA、低等级固定注视点渲染（level 1、dynamic=false），会话支持时请求 90 Hz。静态光照使用 Cycles 图集，球与球拍使用软接触阴影。目标刷新率不等于已验证的持续帧率。

- [六级 AI 与击球规划](docs/ai.md)：难度参数、战术、原生求解、性能与验证范围。
- [开发与维护约定](docs/development.md)：目录边界、格式、资源导入、日志和本地文件管理。
- [Android / PICO 构建](docs/apk-build.md)：工具链准备、签名配置、构建和安装命令。
- [光照实现](docs/lighting.md)：图集、色彩空间、动态灯光与材质。
- [重烘焙与模型更新](docs/rebaking.md)：Cycles、金属反射与场景生成流程。
- [性能与维护](docs/performance.md)：静态合批、背面剔除与验证边界。
- [实测物理数据](docs/physics-measurements.md)：真实乒乓球数据来源、气动/台面/胶皮参数换算与验证边界。
- [物理验证报告](docs/physics-validation-report-2026-11-04.md)：当前 `measured-v5` 的数据对照、内部留出指标、v4 声明更正与剩余缺口。
- [联机对战](docs/multiplayer.md)：中继启动、房间号、客户端配置、协议与测试。
- [原生物理与校准](docs/native-physics.md)：Rust 后端、profile 选择与回归命令。
- [球网提示文本](docs/net-notice-texts.md)：界面文字、时机与颜色。

## 资源与许可

第三方资源来源及已知许可见[资源声明](THIRD_PARTY_NOTICES.md)。中文字体随附 OFL；音频的来源和处理参数保存在资源目录。项目尚未声明整体开源许可证，第三方资源各自的许可不代表项目整体的授权。
