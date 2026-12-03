# AGENTS.md

## 项目概况

Ping Pong VR 是一个基于 **Godot 4.7.2** 的 VR 乒乓球游戏，使用 **OpenXR** 驱动头显与双控制器，支持玩家对战 AI、联机对战、比赛计分、左右手选择和训练场。

- 物理固定 **180 Hz**；球、球拍与软网由 **Rust GDExtension** 统一实现，Jolt 只承担球拍刚体/控制器跟踪。项目不再保留 GDScript 物理回退，缺少原生库时必须构建失败或启动报错。
- 渲染面向移动端 XR：静态球馆使用 Blender Cycles 离线光照图集、运行时静态合批和保守背面剔除；动态球、球拍使用轻量接触阴影。
- 目标显示刷新率为 **90 Hz**（约 11.11 ms/帧），但“请求 90 Hz”不等于已在头显上稳定达到 90 FPS。
- `scenes/main.tscn` 是主场景；球、球拍、玩家手和计分 UI 由运行时代码生成。`scenes/arena.tscn` 是已序列化的静态球馆。
- 无头模式用于自动验证；完整图形运行需要可用的 OpenXR runtime。

## 项目结构

```text
ping-pong-vr/
├── assets/                  # 模型、纹理、光照图集、材质、字体、音频
├── scenes/                  # main.tscn 与 arena.tscn
├── scripts/                 # 全部运行时 GDScript
├── shaders/                 # 球网等自定义 shader
├── addons/pingpong_physics/ # GDExtension 描述文件与本机构建产物
├── rust/                    # Rust workspace：physics_core / godot_bridge / calibrate
├── physics_profiles/        # JSON 物理参数配置与 schema
├── tests/                   # Godot/Python 回归、fixtures、本地 results
├── tools/                   # 烘焙、预览、构建与设备性能采集工具
├── docs/                    # 构建、光照、物理、测试与维护文档
├── project.godot            # Godot 工程与渲染/物理设置
└── export_presets.cfg       # Android/PICO 导出预设
```

以下目录只用于本地环境或生成物，**不要提交，也不要当作源码修改**：`.godot/`、`.tools/`、`build/`、`dist/`、`tests/results/`、`rust/target/`、`.cargo-cache/`。`build/keystore/` 是本地签名材料，清理构建目录时必须保留。

主要运行模块：

| 文件 | 职责 |
| --- | --- |
| `scripts/main.gd` | OpenXR 初始化、场景组装、性能配置与事件连接 |
| `scripts/ball.gd` / `scripts/paddle.gd` | 球体空气动力与碰撞、持拍手和球拍刚体 |
| `scripts/ai_player.gd` / `scripts/trajectory.gd` | AI 拦截、挥拍规划与轨迹预测 |
| `scripts/game_constants.gd` | 共享尺寸、物理、胶皮与比赛常量 |
| `scripts/match_controller.gd` | 单机发球、计分、局分和胜负规则 |
| `scripts/online/` | UDP 会话、球权/比分同步与远端球拍代理；生产中继在 `relay/`（TypeScript，Biome 校验） |
| `scripts/room_builder.gd` / `scripts/soft_net.gd` | 静态球馆组装与可变形球网 |
| `scripts/native_physics.gd` / `rust/` | 唯一的 Rust 物理后端与参数 profile |
| `scripts/cycles_static_batching.gd` | 启动时生成静态光照合批 |
| `scripts/static_lighting_optimizer.gd` / `scripts/static_mesh_culling.gd` | 静态/动态受光分层与保守背面剔除 |

## 开发环境与常用命令

需要 Godot **4.7.2 stable**；原生物理开发和测试还需要 Python 3 与 Rust（仓库通过 `rust/rust-toolchain.toml` 固定工具链）。命令在项目根目录执行，`godot` 需在 PATH 中，或通过测试入口的 `--godot` 指定完整路径。

```sh
# 首次打开或更新资源后先导入
godot --headless --xr-mode off --editor --import --path .

# 图形运行（需要 OpenXR runtime；无头测试必须加 --xr-mode off）
godot --path .

# 构建 Linux 原生扩展并运行 Rust 测试
python3 scripts/build_native_physics.py linux --test

# 跨平台 Godot 回归入口（推荐）
python3 tests/run_tests.py
python3 tests/run_tests.py --fps 72 90 120
python3 tests/run_tests.py --suite physics_test --suite ai_test

# 真实双进程联机 E2E：一个 Node.js relay + 两个独立 bot 进程
# 先确保 relay/dist 已构建：cd relay && npm run build
python3 tests/online_two_bot_e2e.py

# Rust 单元/属性测试
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
```

Windows 原生构建使用 `py -3 scripts/build_native_physics.py windows --arch x86_64 --test`；Android/PICO 构建见 [docs/apk-build.md](docs/apk-build.md)。原生测试必须先有可加载的扩展；测试入口会先验证三个原生类注册成功，缺少动态库时直接失败，不再静默回退。

## 开发约定

- 遵循 [.editorconfig](.editorconfig)：UTF-8、LF；GDScript / Godot 场景文件使用 **Tab**，Python / PowerShell / JSON 使用 4 空格。沿用所在文件现有命名、类型标注和注释风格。
- 保留 Godot 的 `.gd.uid`、`.gdshader.uid` 与资源 `.import` 文件；它们是稳定标识和导入参数。不要手工修改 `.godot/` 缓存。
- `scenes/arena.tscn` 由 `tools/bake_arena.gd` / `RoomBuilder` 生成，重新生成会覆盖人工调整；修改静态球馆前先确认场景来源和现有改动。
- 物理尺寸、速度、胶皮与比赛规则常量集中在 `game_constants.gd`；可调物理参数优先进入 `physics_profiles/` 的 schema v1 JSON，不要在多个脚本里复制魔法数字。
- Rust 原生物理是唯一物理路径，不保留 GDScript 回退。修改 `rust/` 或 `native_physics.gd` 后运行完整原生回归；缺失 `PingPongPhysics`、`RustBallKernel` 或 `RustSoftNet` 时 `NativePhysics.require_runtime()` 必须阻止游戏启动。
- 修改玩法、构建流程或性能基线时同步更新对应 `docs/` 文档；用户可见文本保持项目现有的中文风格。
- **修改联机相关代码后必须运行双进程 E2E。** 涉及 `scripts/online/`、`relay/`、联机菜单/HUD、赛后/重连、语音或协议时，除标准 Godot 联机回归外必须执行 `python3 tests/online_two_bot_e2e.py`；改了 `relay/src/` 先 `cd relay && npm run build`。测试设计、场景和常见坑见 [docs/online-e2e-testing.md](docs/online-e2e-testing.md)。
- 不要提交密钥、签名文件、APK、日志、测试输出或其他本地生成物。

## 性能优先

这是 VR 项目，性能是功能正确性的一部分。任何新增逻辑都必须先考虑每帧/每个物理步的 CPU、GPU 与内存开销。

**硬性约束：**

1. **守住帧预算。** 以 90 Hz、约 11.11 ms 的端到端帧预算为设计目标；物理固定 180 Hz，不要在运行时随意改变物理步频或 `max_physics_steps_per_frame`。
2. **热路径禁止无谓分配。** 不要在 `_process`、`_physics_process`、物理子步或逐球/逐拍循环中创建节点、`Array`/`Dictionary`、临时字符串、材质或闭包；缓存节点引用、复用数组/缓冲区，并优先使用类型化 GDScript。
3. **原生物理保持零分配倾向。** Rust 子步内不要回调 GDScript，不要复制 147 个球网粒子或大型状态数组；只有显式调试消费者才导出粒子数据。修改 `physics_core` 后运行分配、数值一致性和 Criterion 基准测试。
4. **保护静态渲染路径。** 静态球馆依赖 Cycles 图集 UV2、unshaded 材质、静态合批、受光层和保守背面剔除；不要随意改动网格层级、材质实例、UV2、渲染层、投影方式或 LOD，否则重新运行 `cycles_batching_test` 和 `dynamic_lighting_test`。动态网六个部件不得并入静态批次。
5. **控制 GPU 成本。** 避免新增实时投影灯、过多透明层、全屏后处理和逐帧网格/纹理上传；优先使用共享材质、遮挡剔除、LOD 与批量绘制。新增 shader 必须考虑移动端 Compatibility 路径。
6. **控制物理成本。** 使用简单碰撞形状、合理的 collision layer/mask 和 CCD 范围；不要在热路径频繁创建/销毁刚体，不要无谓增加接触对或射线查询。
7. **不要凭桌面结果改 XR 默认值。** 渲染缩放、FFR、MSAA、刷新率等默认值以 `project.godot` 和 `docs/performance.md` 为准；桌面窗口/无头结果不能代表头显持续帧率。设备端 `performance.json` 可能覆盖正式设置，复测前先确认其状态。

**性能验证要求：**

- 性能改动要有明确的**修改前/后对比**：记录场景、分辨率、MSAA、FFR、刷新率、设备/运行时版本、预热方式和样本量，报告 p95/p99 或稳定段 FPS，不用单次最好成绩代替。
- 优先使用 `scripts/performance_probe.gd`、`tests/performance_summary_test.py`、`tests/native_performance_probe.gd` 和 `tools/run_pico_performance.py` 的现有采集/汇总链路；性能日志写入 `tests/results/`，不要提交。
- 桌面 headless 通过只说明逻辑和数值正确；击球手感、追踪延迟和持续帧率仍需头显实机验收。

## 测试与完成标准

根据修改范围至少执行相关回归；不确定时直接跑完整入口。

| 修改内容 | 最低验证 |
| --- | --- |
| 纯文档 | 核对命令、路径、链接与配置一致性 |
| 普通 GDScript / 场景 | `python3 tests/run_tests.py` |
| 联机 / 菜单入口 | `python3 tests/run_tests.py --suite online_test --suite online_main_test --suite menu_flow_test` + `python3 tests/online_two_bot_e2e.py`（改了 `relay/src/` 先重新构建 relay） |
| 原生物理 / `rust/` | 构建扩展 + `cargo test` + `python3 tests/run_tests.py`（并跑 72/90/120 FPS 调度） |
| 物理、球拍、AI、球网 | `physics_test`、`hit_lab`、`ai_test`、`soft_net_test`、`net_contact_test` |
| 渲染、材质、合批、光照 | `cycles_batching_test`、`dynamic_lighting_test`、`net_render_test`、`material_test` |
| 性能相关 | 上述相关套件 + 72/90/120 FPS 调度验证 + 设备或基准数据 |

**联机硬性要求：** 标准 Godot 联机套件只覆盖单进程逻辑，不能替代双进程 E2E。修改联机功能后必须至少跑一遍双进程 E2E；涉及协议、中继阶段、重连、语音或视觉表现时应跑完整套件，并检查本轮 `tests/results/e2e-two-bot/<时间>/summary.md` / `summary.json`，不要引用历史结果。双进程 E2E 运行时间较长，不能塞进 `tests/run_tests.py` 的单套件 55 秒限制，需单独串行执行，避免和其他 Godot 回归并行争抢 CPU。

提交前检查 `git diff --check`，确认没有把 `tests/results/`、`build/`、`dist/`、`.godot/`、APK、日志或签名材料加入版本控制。测试通过数、设备指标和历史基线不要写死在本文件或文档中，应引用本轮实际日志。

## 参考文档

- [README.md](README.md)：项目介绍、操作方式和快速开始
- [docs/development.md](docs/development.md)：目录边界、资源导入、日志与版本管理
- [docs/multiplayer.md](docs/multiplayer.md)：中继启动、房间号、客户端配置与无头联机测试
- [docs/online-e2e-testing.md](docs/online-e2e-testing.md)：双进程联机 E2E 的场景、故障注入、视觉/语音校验与踩坑
- [docs/performance.md](docs/performance.md)：静态合批、背面剔除、光照成本与验证边界
- [docs/native-physics.md](docs/native-physics.md)：Rust 构建、后端切换、profile 与基准测试
- [tests/README.md](tests/README.md)：Godot/Python 回归套件与设备诊断
- [docs/apk-build.md](docs/apk-build.md)：Android / PICO 构建与签名
- [docs/lighting.md](docs/lighting.md) / [docs/rebaking.md](docs/rebaking.md)：光照图集与重新烘焙流程
