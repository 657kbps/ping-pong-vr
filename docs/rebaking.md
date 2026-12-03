# 重烘焙与模型更新

本文集中记录 Cycles 光照与球网两侧金属反射的重烘焙步骤。光照与色彩空间原理见[光照实现说明](lighting.md)，运行时优化见[性能优化说明](performance.md)。

## 什么时候需要重烘焙

- 静态几何、UV、材质、光源或遮挡关系改变后，重新生成对应的 Cycles 图集及 GLB。
- 房间外观或光照改变后，再更新网柱和夹具使用的离线金属反射。
- 如果两者都需要更新，先完成 Cycles 烘焙与 Godot 导入，再捕获金属反射，避免反射仍使用旧房间。

## Cycles 光照与模型更新

1. 从可恢复的 Blender 源副本更新模型；保留 `LightmapRoot`、`TableTennisTable_ROOT`、门铰链、玻璃、灯具与动态网的名称及层级约定。新增动态对象需要同步更新[合批排除规则](../scripts/cycles_static_batching.gd)。
2. 使用[Cycles 烘焙脚本](../tools/bake_cycles_room.py)重新烘焙受影响图集。脚本为烘焙临时复制并 join，随后删除副本，导出仍保留原层级；这不等同于修复法线或绕序。源副本准备、Blender 命令和参数见[光照文档的重新烘焙章节](lighting.md#8-重新烘焙与验证)。
3. 将下列 GLB 和对应图集视为配套输出，不能将新 UV2 与旧图集混用：

| 模型 | 线性图集 | 默认显示图集 |
| --- | --- | --- |
| [大厅 GLB](../assets/models/ping_pong_hall_environment_lightmap_ready.glb) | [大厅 EXR](../assets/lightmaps/cycles_hall.exr) | [大厅 AgX PNG](../assets/lightmaps/cycles_hall_agx.png) |
| [球台 GLB](../assets/models/ping_pong_table.glb) | [球台 EXR](../assets/lightmaps/cycles_table.exr) | [球台 AgX PNG](../assets/lightmaps/cycles_table_agx.png) |

4. 检查本次生成的 `tests/results/cycles-match/bake_manifest.json` 中的源文件、网格列表、图集大小及烘焙参数；该清单用于溯源，不是 Cycles 运行时合批的加载依赖。
5. 在 Godot 重新导入，保留导入 LOD 和 UV2。不要重新 unwrap 当前 Cycles 网格；UV2 已经指向最终烘焙图集。默认画面使用 AgX PNG，因此只替换 EXR 不会更新默认显示效果。台面白线由显示 shader 按 UV/物理尺寸程序化绘制，不读取白线 PNG，也不增加白线几何厚度；若模型改变白线宽度或位置，需同步更新 `cycles_room_material.gd` 中的 `TABLETOP_*` 参数。

Linux 下 Blender 烘焙命令（在项目根目录执行；`blender` 需在 `PATH`，`.tools/cycles-match/source-new.blend` 为本地源副本）：

```bash
blender --background .tools/cycles-match/source-new.blend --python tools/bake_cycles_room.py
```

脚本优先使用 OptiX/CUDA，没有可用 GPU 时自动回退 CPU；烘焙统一使用 AgX、Medium High Contrast 和 0.1 曝光。

如果 Linux 发行版自带 Blender 报 `OpenColorIO ... config.ocio ... version 2.5 ... not able to load`，说明系统 OpenColorIO 版本低于 Blender 自带配置版本。可生成一份兼容副本并通过 `OCIO` 启动（Blender 数据目录按实际安装版本调整）：

```bash
rm -rf /tmp/ocio
cp -a /usr/share/blender/5.2/datafiles/colormanagement /tmp/ocio
sed -i 's/^ocio_profile_version: 2.5/ocio_profile_version: 2.4/' /tmp/ocio/config.ocio
OCIO=/tmp/ocio/config.ocio blender --background .tools/cycles-match/source-new.blend --python tools/bake_cycles_room.py
```

在项目根目录执行导入；Godot 需自行安装，下列本机缓存路径可替换为实际引擎路径。

Windows（PowerShell）：

```powershell
$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
& $godot --headless --editor --import --xr-mode off --path .
```

Linux（bash；`godot` 已在 `PATH`，否则替换为实际可执行文件路径）：

```bash
godot --headless --editor --import --xr-mode off --path .
```

## 球拍木纹烘焙

球拍刀身是五层木板，Blender 源材质使用程序化 Generated 坐标木纹。当前 GLB 的三层刀身木纹和木柄木纹都是烘焙后的 PBR 纹理；修改刀身几何或木纹后，先用已有 `bake_paddle_wood.py` 完成木柄，再从该 GLB 生成刀身纹理：

```bash
blender --background /path/to/ping_pong_paddle.blend --python tools/bake_paddle_blade.py -- \
  --input assets/models/table_tennis_paddle.glb \
  --output .tools/paddle-export/table_tennis_paddle-blade.glb --size 512
```

脚本只替换 `Blade_Limba_Outer`、`Blade_Wenge_Layer`、`Blade_Ayous_Core` 三个 primitive 的 UV、albedo 和 normal 属性，保留其余表面、材质顺序、节点变换和已有木柄纹理。输出先检查 `.tools/paddle-export/blade-*-albedo.png` 与 `blade-*-normal.png`，确认后再替换 `assets/models/table_tennis_paddle.glb` 并重新导入。GLB 导入参数中的 `meshes/force_disable_compression` 必须保持开启，否则 Godot 对 UV 接缝顶点做独立压缩会使保守背面剔除误判。

## 球网两侧金属反射重烘焙

### 执行命令

在项目根目录运行[反射烘焙脚本](../tools/bake_net_reflection.gd)。

Windows（PowerShell，D3D12）：

```powershell
& '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe' --xr-mode off --path . --rendering-method mobile --rendering-driver d3d12 --script res://tools/bake_net_reflection.gd
```

Linux（bash，Vulkan）：

```bash
godot --xr-mode off --path . --rendering-method mobile --rendering-driver vulkan --script res://tools/bake_net_reflection.gd
```

命令需要图形会话和可用 GPU，不能加 `--headless`。脚本只支持当前 Cycles 图集场景。

### 捕获与输出

脚本从 `(0, 0.85, 0)` 捕获房间六个方向。捕获时隐藏整个球台视觉，排除金属自反射，并移除捕获副本中的 ReflectionProbe；这些操作只作用于本次烘焙的场景实例，不保存到主竞技场景。

| 输出 | 内容 |
| --- | --- |
| [离线 Cubemap](../assets/reflections/hall_static.res) | 512 × 512 × 6、RGBA16F 线性浮点、10 级 mipmap |
| `tests/results/reflection-face-px.png`、`tests/results/reflection-face-nx.png` | 左右方向 |
| `tests/results/reflection-face-py.png`、`tests/results/reflection-face-ny.png` | 上下方向 |
| `tests/results/reflection-face-pz.png`、`tests/results/reflection-face-nz.png` | 前后方向 |

保存前，脚本执行 30 个世界方向的 GPU 采样校验；必要时翻转各面的垂直方向并重新校验。方向误差必须不大于 `0.025`，随后重新加载保存的资源，检查六面及 mipmap。

日志应出现：

```text
ORIENTATION PASS: 30 world-direction GPU samples, max RGB error=...
BAKE SAVED res://assets/reflections/hall_static.res: 512x512 layers=6 ... mipmaps=true levels=10 ...
```

### 材质绑定与验收

[球台材质入口](../scripts/table_model.gd)为 `Net_Post_Chrome` / `Clamp_Black_Anodized` 源材质绑定[银色反射材质](../assets/materials/net_silver.tres)。橡胶手轮、保护垫及其他表面保留当前材质。

银色材质通过[反射 shader](../shaders/net_silver.gdshader)读取保存的 Cubemap，不需要运行时捕获。它也受[静态合批入口](../scripts/cycles_static_batching.gd)支持。重新运行场景后检查 Near / Far 两侧网柱及夹具均使用新反射，动态网仍能变形。

验证材质绑定、六面资源、mipmap、合批及受光层：

Windows（PowerShell）：

```powershell
$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
& $godot --headless --xr-mode off --path . --script res://tests/cycles_batching_test.gd
& $godot --headless --xr-mode off --path . --script res://tests/dynamic_lighting_test.gd
```

Linux（bash）：

```bash
godot --headless --xr-mode off --path . --script res://tests/cycles_batching_test.gd
godot --headless --xr-mode off --path . --script res://tests/dynamic_lighting_test.gd
```

2026-11-03 的历史反射烘焙记录：30 个方向采样通过，最大 RGB 误差为 0，六面资源及 mipmap 保存验证通过。历史合批与反射回归为 43 项、0 失败，历史受光回归为 50 项、0 失败；球台固定部件仍为 4 个静态批次。

## 旧 LightmapGI 管线

旧 LightmapGI 烘焙插件、门/球台离线合批脚本、旧批次资源与 `arena.lmbake`/`arena.exr` 已移除。当前工程只保留 Cycles 图集管线；不要重新引入 `LightmapGI` 烘焙或旧合批清单。

[场景生成入口](../tools/bake_arena.gd)、[编辑器生成入口](../tools/bake_arena_editor.gd)和[场景生成器](../tools/arena_baker.gd)另属场景序列化工具，会从[RoomBuilder](../scripts/room_builder.gd)覆盖[主竞技场景](../scenes/arena.tscn)，并不是 Cycles 光照烘焙。确需重建场景时先检查生成器与当前场景差异，避免覆盖人工调整；模型重新导入本身不要求重建竞技场景。
