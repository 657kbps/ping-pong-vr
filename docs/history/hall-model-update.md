# 双开门球馆环境更新

> 历史记录：参数、日志路径、外部输入和验证数量对应当时状态。当前流程见[项目说明](../../README.md)，旧 LightmapGI 已由 Cycles 替代。

来源：`C:\Users\lwq\Documents\deepseek-harness\blender\ping_pong_table_interior_double_door.blend`。

通过 Blender MCP 执行 `tools/export_hall.py`，覆盖项目当前使用的 `assets/models/ping_pong_hall_environment_lightmap_ready.glb`，保留其 Godot 导入 UID。GLB 包含 161 个节点、136 个网格，纹理内嵌；门轴、门扇、门框和闭门器层级保留。房屋保持原来的 12 × 10 m 朝向和地面原点，球台继续使用独立模型。施工切割体、隐藏备份、预览相机/灯光与球台不参与环境导出。

导出步骤只计算修改器的最终结果，不在源网格上应用 Boolean；导出脚本本身不保存 Blender 场景，并恢复用户的选区。下述长凳修整单独保存到源文件。`tools/export_hall.py` 需要在 Object Mode 下、打开指定源文件后执行。

接入修正：

- `scripts/hall_model.gd` 将门扇、门框和五金纳入静态 GI；门玻璃禁用 GI 与投影。
- 双开门位于 Godot 正 Z 墙，门扇中心 Z 约为 +5.061 m；窗户与原有 `WindowWallFinish` 位于负 Z 墙。保留源模型位置，窗墙 shader 无需额外开门洞。
- 使用独立副本 `.tools/double-door-bake` 的图形 Godot 编辑器重新烘焙，再将 `scenes/arena.lmbake` 与 `scenes/arena.exr` 应用回主项目。新烘焙包含两组 2048 × 2048 的方向光图集，每组四层，`scenes/arena.exr.import` 必须设置 `slices/vertical=8`。旧版设置为四层，漏同步会导致光照采样错位、墙地与门扇大面积发黑；环境测试同时校验层数和方形图集尺寸。
- `addons/lightmap_bake_helper/plugin.gd` 等待资源扫描、清除旧光照数据，烘焙期间临时隐藏玻璃和室外背景，结束后恢复可见性；插件只在独立副本启用。
- 原模型、场景、光照和相关设置备份在 `.tools/double-door-backup`。

门当前是静态环境模型，保留门轴层级便于后续开发开关交互。

## 窗边长凳源模型修整

原长凳的中间纵向横杆长 1.2 m，位于两排凳腿之间，却缺少两端的横向连接件，因此两端悬空。通过 Blender MCP 执行 `tools/refine_hall_bench.py`，在原源文件中新增 `Hall_Bench_Frame_Lightmapped`：

- 两根下部横撑连接原纵杆与四条凳腿，构成完整的 H 形下支架。
- 两根上部横撑及两根纵梁构成座板支承框，上表面与木座板底面贴合。
- 新钢架共六个构件，合为一个网格、一个材质面，沿用原凳腿钢材；边缘采用 1.5 mm 倒角，具有独立的 `UVMap` 和 `LightmapUV`。六个命名顶点组便于在 Blender 中继续编辑各构件。
- 原房屋网格、长凳座板与腿脚、原 UV、门洞 Boolean 均保留。新增构件完全在 Blender 源模型中完成，Godot 未增加长凳补片或运行时几何。

修整已保存回本记录开头的源 `.blend` 文件，再重新导出 GLB。修整前源文件备份为 `.tools/bench-backup/source-before-bench.blend`；该目录也保存更新前的 GLB、场景、光照及光照导入设置。修整脚本只运行一次，检测到已有钢架或备份时会停止，后续直接编辑源模型。

## 验证与预览

```powershell
# 重新导入资源
& '.tools\godot\Godot_v4.7.2-stable_win64_console.exe' --headless --xr-mode off --editor --path . --import
# 从 RoomBuilder 重建静态场景；此命令本身不烘焙 LightmapGI
& '.tools\godot\Godot_v4.7.2-stable_win64_console.exe' --headless --xr-mode off --path . --script res://tools/bake_arena.gd
# 环境集成检查（包括新光照数据的两片门扇绑定）
& '.tools\godot\Godot_v4.7.2-stable_win64_console.exe' --headless --xr-mode off --path . --scene res://tests/hall_environment_test.tscn -- --no-debug-log
# 无需头显的实际 Godot 渲染
& '.tools\godot\Godot_v4.7.2-stable_win64_console.exe' --xr-mode off --path . --resolution 1440x1000 --script res://tools/render_hall_preview.gd
```

最终验证：`tests/hall_environment_test.gd` 共 63 项检查，0 失败；光照贴图为 2048 × 2048 × 8 层，绑定 157 个静态网格，包含两片新门扇和长凳钢架。使用主项目 D3D12 / Forward Mobile 渲染器生成并检查了球馆全景、门近景和长凳同机位前后对比，门框、门扇、闭门器、推杆、连接完整的支架及其真实光照阴影均正常可见。

预览输出：`tests/results/hall-updated-overview.png`、`tests/results/hall-double-door-view.png`，以及长凳同机位对照 `tests/results/hall-bench-before.png` / `tests/results/hall-bench-after.png`。头显实际运行与帧率仍需使用 OpenXR 设备确认。
