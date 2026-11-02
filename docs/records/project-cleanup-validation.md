# 项目整理验证记录

日期：2026-11-03。环境：Windows、Godot `4.7.2.stable.official.ed1daf0bf`、PowerShell 7。此记录对应初始 Git 版本的项目整理。

## 整理范围

- 重写项目入口说明，补充开发、测试、构建、资源来源与历史记录索引。
- 将相机机位迁入 `tests/fixtures/cycles/views.json`，烘焙与画面对照工具从固定输入读取，并自行创建输出目录。
- 将 APK 构建脚本迁入 `tools/`，导出模板改为项目相对路径，补充可配置工具路径与依赖预检。
- 将历史调校说明迁入 `docs/history/`，保留烘焙清单和测量元数据于 `docs/records/`。
- 删除旧 LightmapGI 工作副本、失效插件、未引用的旧 shader、测试截图、日志及缓存，共 1517 个文件、656,316,773 bytes，约 625.91 MiB。占用中的日志保留并忽略。
- 保留本地引擎、模板、原始 Blender 输入、音频输入、参考备份、签名材料与现有 APK；通过忽略规则排除提交。正在使用的主工程 Godot 缓存未删除。

## 执行结果

资源导入使用独立 `.tools/validation-appdata` 编辑器配置完成，避免写入正在使用的全局配置。项目继续使用 Jolt 180 Hz；以下回归固定显示帧率为 90。

```powershell
$env:APPDATA = Join-Path $PWD '.tools/validation-appdata'
$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
& $godot --headless --xr-mode off --editor --import --path .
./tests/run_tests.ps1 -Godot $godot -RenderFps 90
```

| 套件 | 检查数 | 失败数 |
| --- | ---: | ---: |
| 菜单流程 | 62 | 0 |
| 运行时冒烟 | 125 | 0 |
| 物理 | 48 | 0 |
| 击球接触实验 | 146 | 0 |
| AI | 199 | 0 |
| 可变形球网 | 11 | 0 |
| 球馆环境 | 66 | 0 |
| 音效 | 84 | 0 |
| 触觉反馈 | 40 | 0 |
| Cycles 合批 | 43 | 0 |
| 动态物件受光 | 50 | 0 |
| **合计** | **874** | **0** |

首次回归的 AI 套件检查为 0 失败，但出现 Jolt 任务池容量警告，按现有严格规则判为失败。随后完整复跑全部 11 套件通过，未再出现该警告；没有添加警告豁免，也没有改动物理参数。Windows 根证书库读取诊断仍按既有规则保留在日志中，不计作游戏断言失败。

其他检查：

- `python tests/performance_summary_test.py`：通过；重复阶段、预热窗口与零 FPS 停顿归属正确。
- `tools/` 和 `tests/` 下 PowerShell 脚本语法解析：通过。
- APK 输出名称边界检查：通过，拒绝带目录的输出名。
- 全部受版本管理 Python 文件的语法、本地 Markdown 链接、显式资源引用和固定相机输入完整性：通过。
- 待提交文件检查：不含本地工具、缓存、签名凭据、APK 和测试生成结果；资源导入参数与 UID 保留。

本次未重新导出 APK、连接头显或执行设备性能验收，也未执行 72 / 120 FPS 矩阵；不据此声明设备手感或稳定帧率。
