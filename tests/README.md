# 测试与诊断

以下命令在项目根目录执行，先将 Godot 4.7.2 加入 PATH，或传入完整路径。

```powershell
$godot = 'godot'
& $godot --headless --xr-mode off --editor --import --path .
./tests/run_tests.ps1 -Godot $godot
./tests/run_tests.ps1 -Godot $godot -RenderFps 72,90,120
```

[run_tests.ps1](run_tests.ps1) 包含菜单流程、运行时冒烟、物理、接触实验、AI、球网、球馆环境、音频、轻震，以及 Cycles 合批和动态物件受光回归。每个套件都要求非空检查结果、0 失败，并检查退出状态、脚本错误、引擎错误与警告。Windows 根证书库读取错误按现有规则单独豁免。

唯一的已知引擎警告例外是 Godot 4.7.x 内置 Jolt 在 headless `--fixed-fps` 运行时可能打印的 `Jolt Physics job system exceeded the maximum number of jobs...`。`run_tests.py` 与 `run_tests.ps1` 只对完整原文的该行做计数豁免，日志仍原样保存并打印忽略次数；其他任何 `WARNING:` 仍导致失败。该豁免不代表引擎问题已修复，详见上游 [godotengine/godot#110724](https://github.com/godotengine/godot/issues/110724)，升级到带官方修复的 Godot 后应删除。

`RenderFps` 控制固定显示帧率，物理频率仍为项目设置的 180 Hz。各套件输出会写入 `tests/results/`；目录内容是本地产物，只有 `.gdignore` 入库。相机机位等稳定输入放在 [fixtures/cycles/views.json](fixtures/cycles/views.json)。

## Rust 原生回归

先构建当前平台的扩展，再执行跨平台 Python 入口：

```sh
python3 scripts/build_native_physics.py linux --test
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
python3 tests/run_tests.py
python3 tests/run_tests.py --fps 72 90 120
```

Windows 将构建命令的平台改为 `windows --arch x86_64`。`run_tests.py` 检查退出码、非空测试结果和引擎诊断，支持 `--suite hit_lab --suite ai_test` 选择套件；每次运行都会先要求扩展的三个类成功注册，缺少原生库直接失败。原生专项测试包含共享参数、轨迹/击球批量求解、profile 热加载、软网状态与睡眠、零分配内循环、网格数值一致性和纹理编码。日志写入本地 `tests/results/`。

球体接触和 AI 套件全部跑 Rust 球/球拍/球网内核；Jolt 只负责球拍刚体和控制器跟踪。原生球体采用最长 1 ms 的子步，保持计分与游戏事件接口；专项回归还覆盖同一物理步内先碰网、再落台的事件顺序。构建与 profile 见 [native-physics.md](../docs/native-physics.md)，标定 CLI、测量格式和设备遥测见 [physics-calibration.md](../docs/physics-calibration.md)，实测拟合与性能见[物理数据说明](../docs/physics-measurements.md)。

[球网显示回归](net_render_test.gd)读取实际导入网格，检查形变覆盖、纹理采样、范围与缓存；[球网接触回归](net_contact_test.gd)覆盖实体响应、擦边计分和高速 CCD；[碰撞捕获回归](collision_capture_test.gd)验证近拍记录、姿态时间戳和接触状态。

## Python 回归

性能日志汇总测试只需要 Python 标准库：

```powershell
python tests/performance_summary_test.py
python tests/analyze_pico_collisions_test.py
```

它验证重复阶段归属、预热窗口和零 FPS 停顿不会被错误丢弃。输出位于 `tests/results/performance-summary-regression/`。

实测物理重建和内部留出验证需要本地原始数据、`h5py`/`numpy`；`.tools/pylibs` 是可选的本地依赖目录。先构建实际 Rust CLI，再执行：

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo build --locked --manifest-path rust/Cargo.toml \
  -p pingpong-calibrate --release
PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py \
  --profile physics_profiles/measured-v1.json \
  --contact-profile physics_profiles/measured-v4.json \
  --output tests/results/measured-v5-fit.json \
  --apply-output-profile tests/results/measured-v5-candidate.json \
  --profile-id measured-v5
PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py \
  --profile physics_profiles/measured-v5.json \
  --output tests/results/measured-v5-validation.json \
  --native-cli rust/target/release/physics-calibrate --require-data
NATIVE_PHYSICS_CLI="$PWD/rust/target/release/physics-calibrate" \
  PYTHONPATH=.tools/pylibs python3 -m unittest discover -s tests -p measured_calibration_test.py
```

[fit_flight_drag.py](../tools/fit_flight_drag.py) 仅用 AIMY train 选择低速 CD 缩放，高速保留 Sony 先验；胶皮/自旋取明确指定的接触源，台面公式由生成器修正。AIMY 按全部五项发射参数分组、TT3D 按整录制分组，用版本化 SHA-256 规则固定划分。前 15 个样本只拟合初态，未来样本才计算欧氏三维 RMSE，不因候选残差大而删样本。TT3D 未知自旋，仿真仅为诊断。

[measured_calibration_test.py](measured_calibration_test.py) 检查训练不读取 test 位置、前缀与评分分离、分割稳定性、接触源保留、跟踪缺口、接触缓冲、PMC 塑料球单位和非负 CD 尾部。该回归使用合成小样本，不要求完整本地数据；接触缓冲用例需要 h5py。上方 `NATIVE_PHYSICS_CLI` 环境变量启用完整轨迹的 Python/Rust 内核一致性检查（绝对容差 `1e-10`）；省略时该项会跳过。`--require-data` 则要求正式验证确实读取 AIMY/TT3D，数据或依赖缺失直接失败。

这些公开数据此前已用于开发，所以 test 是可复现的内部留出，不是新采集的外部验收。当前默认 [measured-v5.json](../physics_profiles/measured-v5.json) 的中位数和尾部对比及旧声明更正见[验证报告](../docs/physics-validation-report-2026-11-04.md)。生成的 JSON、cohort manifest 和日志均属于忽略的本地产物，不提交。

## 可选开发探针

- [cpu_performance_probe.gd](cpu_performance_probe.gd)、[net_convergence_probe.gd](net_convergence_probe.gd) 和 [net_sleep_probe.gd](net_sleep_probe.gd) 用于历史算法 A/B 对照，需要本地 `.tools/performance-backup/` 参考脚本，不属于常规回归入口。干净检出不包含该备份。
- [cycles_optimization_probe.gd](../tools/cycles_optimization_probe.gd) 对当前资源执行桌面合批 / 剔除画面对比，需要图形会话及 GPU；相关命令见[性能文档](../docs/performance.md)。
- [run_pico_performance.ps1](../tools/run_pico_performance.ps1) 会通过 ADB 安装或启动应用、上传诊断配置并读取设备指标，应仅在准备好的测试设备上手动运行。

音频空间混音验证需要真实 AudioServer，可用 Dummy mixer 在图形会话中执行：

```powershell
& $godot --xr-mode off --audio-driver Dummy --rendering-method mobile --rendering-driver d3d12 --resolution 320x240 --path . --scene res://tests/audio_test.tscn -- --no-debug-log
```

常规无头回归不代表已验收设备上的声音、轻震、追踪手感或持续帧率。执行结果以终端和本地日志为准。
