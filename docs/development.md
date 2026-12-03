# 开发与维护

## 目录与资源约定

- `scripts/` 保存运行时代码，`scenes/` 保存场景，`tools/` 保存开发工具，`tests/` 保存测试与固定输入。
- 保留 Godot 的 `.gd.uid` / `.gdshader.uid` 和资源 `.import` 文件；它们保存稳定标识与导入参数。`.godot/` 是可再生成的本地缓存，不提交。
- 测试固定输入放在 `tests/fixtures/`；输出统一写入 `tests/results/`。该输出目录的 `.gdignore` 防止 Godot 再次导入生成图片或临时场景。
- `.tools/`、`build/`、`dist/` 仅用于本地依赖、备份和产物。密钥及口令不进入仓库，清理构建目录时保留 `build/keystore/`。
- Windows 默认 Mobile / D3D12，Android 使用 Compatibility。修改渲染配置后必须分别验证目标平台，不用桌面帧率代替头显结果。

编码和换行遵循 [.editorconfig](../.editorconfig) 与 [.gitattributes](../.gitattributes)。现有源码未进行批量格式化；后续修改沿用所在文件风格。

## 常规开发

在项目根目录执行（`$godot` 可替换为引擎完整路径）：

```powershell
$godot = 'godot'
& $godot --headless --xr-mode off --editor --import --path .
./tests/run_tests.ps1 -Godot $godot
```

修改追踪、碰撞、空气动力或 AI 后，可再跑 `-RenderFps 72,90,120`。渲染和设备体验需要额外的图形预览与头显验收；修改文档时通常只需核对命令、链接和配置一致性。

### 场景与美术更新

[arena.tscn](../scenes/arena.tscn) 是已序列化的静态球馆。[RoomBuilder](../scripts/room_builder.gd) 提供场景组装源；[场景生成器](../tools/bake_arena.gd)会覆盖静态场景，运行前先检查人工调整。

```powershell
& $godot --headless --xr-mode off --path . --script res://tools/bake_arena.gd
```

该命令不烘焙 Cycles 光照。模型、UV2、图集必须配套更新，完整流程见[重烘焙说明](rebaking.md)。

当前运行资源均已入库，原始 Blender 场景和完整音频输入仍在本地 `.tools/` 或外部美术工作目录中，尚未作为仓库资产交付。新检出可以运行和测试现有资源；修改并重新烘焙时，需要先取得原始场景及其外部纹理。不要在清理本地工具时删除这些输入。

### 击球视觉与触觉反馈

球的拖尾使用固定白色，不再根据球速改变颜色；速度只用于判断是否生成拖尾（低于 `TRAIL_MIN_SPEED` 时清除轨迹）。调整拖尾透明度或长度时，仍建议先从 `tests/results/` 的 `trajectory_sample` 和 `paddle_hit` 统计实际速度分布，并在头显上检查可读性，避免把桌面无头结果当作头显手感。

击球震动走标准 OpenXR `haptic` 输出动作，`openxr_action_map.tres` 已为 PICO 4、Oculus Touch 和 KHR 通用手柄绑定左右手输出，不需要按品牌写分支。`PADDLE_HAPTIC_*` 把实际相对法向速度（典型对拉约 2.5–6.5 m/s，扣杀约 10 m/s）映射到 0.18–1.0 幅度、35–85 ms 时长和 160 Hz 频率；PICO 4 的宽频马达标称 50–500 Hz，避免在击球路径使用 0 Hz 或十几毫秒的短脉冲。触觉强度、延迟与持续帧率仍需在头显上验收。

## 日志与问题复现

桌面 Debug 构建或 `--debug-log` 开启遥测；Android 仅诊断包允许详细遥测，正式包关闭该功能。桌面输出到项目根目录的 `debug_session.log`，写入失败时回退到 Godot `user://`；Android 按启动保存到应用专属外部目录的 `debug_logs/`，便于 ADB 拉取。使用 `--no-debug-log` 可关闭。测试入口默认关闭玩家日志。默认开启玩法、碰撞和帧耗时记录的实机诊断 APK 构建与回收命令见 [APK 诊断包](apk-build.md#51-实机诊断包)。

核心事件包含 `PADDLE_HIT`、`HIT_RESPONSE`、`RACKET_MOTION`、`NEAR_MISS`、`MISS_POSE` 和 `AI_DECISION`。难度变化写入 AI 决策及 JSONL `ai_difficulty`；比赛阶段变化写入 JSONL `match_phase`，同时保留难度、比分与发球方，便于区分喂球策略和死球期碰撞。周期观测为 10 Hz，不能单独还原毫秒级触球时序；使用[近拍捕获与独立分析](pico-collision-capture.md)核对实体碰撞、禁用的球拍和显示姿态差异。

报告问题时记录引擎版本、平台、头显 / runtime、复现步骤、当前质量设置及相关日志。当前正式 APK 与交互式诊断 APK 均忽略遗留 `performance.json`；旧包和桌面配置仍可能覆盖质量参数，复测前应确认构建模式。

## 版本管理

提交源码、场景、运行资源、导入设置、UID、测试固定输入及维护文档。生成结果、编辑器缓存、工具链和签名文件由 [.gitignore](../.gitignore) 排除。

仓库保留线性 HDR EXR 供调色和 `--linear-atlas` 验证，其中大厅图集约 192 MiB。当前为本地 Git 仓库；若后续托管平台限制单文件大小，应在首次推送前规划 Git LFS 或独立资源存储，并同步更新资源获取步骤。
