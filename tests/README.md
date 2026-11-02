# 测试与诊断

以下命令在项目根目录执行，先将 Godot 4.7.2 加入 PATH，或传入完整路径。

```powershell
$godot = 'godot'
& $godot --headless --xr-mode off --editor --import --path .
./tests/run_tests.ps1 -Godot $godot
./tests/run_tests.ps1 -Godot $godot -RenderFps 72,90,120
```

[run_tests.ps1](run_tests.ps1) 包含菜单流程、运行时冒烟、物理、接触实验、AI、球网、球馆环境、音频、轻震，以及 Cycles 合批和动态物件受光回归。每个套件都要求非空检查结果、0 失败，并检查退出状态、脚本错误、引擎错误与警告。Windows 根证书库读取错误按现有规则单独豁免。

`RenderFps` 控制固定显示帧率，物理频率仍为项目设置的 180 Hz。各套件输出会写入 `tests/results/`；目录内容是本地产物，只有 `.gdignore` 入库。相机机位等稳定输入放在 [fixtures/cycles/views.json](fixtures/cycles/views.json)。

## Python 回归

性能日志汇总测试只需要 Python 标准库：

```powershell
python tests/performance_summary_test.py
```

它验证重复阶段归属、预热窗口和零 FPS 停顿不会被错误丢弃。输出位于 `tests/results/performance-summary-regression/`。

## 可选开发探针

- [cpu_performance_probe.gd](cpu_performance_probe.gd)、[net_convergence_probe.gd](net_convergence_probe.gd) 和 [net_sleep_probe.gd](net_sleep_probe.gd) 用于历史算法 A/B 对照，需要本地 `.tools/performance-backup/` 参考脚本，不属于常规回归入口。干净检出不包含该备份。
- [cycles_optimization_probe.gd](../tools/cycles_optimization_probe.gd) 对当前资源执行桌面合批 / 剔除画面对比，需要图形会话及 GPU；相关命令见[性能文档](../docs/performance.md)。
- [run_pico_performance.ps1](../tools/run_pico_performance.ps1) 会通过 ADB 安装或启动应用、上传诊断配置并读取设备指标，应仅在准备好的测试设备上手动运行。

音频空间混音验证需要真实 AudioServer，可用 Dummy mixer 在图形会话中执行：

```powershell
& $godot --xr-mode off --audio-driver Dummy --rendering-method mobile --rendering-driver d3d12 --resolution 320x240 --path . --scene res://tests/audio_test.tscn -- --no-debug-log
```

常规无头回归不代表已验收设备上的声音、轻震、追踪手感或持续帧率。历史调校过程见[历史记录](../docs/history/README.md)，本次执行结果以终端和本地日志为准。
