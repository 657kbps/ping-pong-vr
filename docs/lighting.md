# 光照实现说明

最后更新：2026-11-03

适用版本：Blender 5.2.3 LTS、Godot 4.7.2

本文描述当前项目实际使用的光照管线。它是维护光照、重新烘焙以及排查画面问题时的基准说明。

## 1. 结论摘要

当前项目采用 **“Blender Cycles 离线烘焙 + Godot 运行时简单实时光照”** 的组合：

| 项目 | 当前实现 |
| --- | --- |
| 静态房间光照 | Blender Cycles 烘焙到 HDR 图集，Godot 用 unshaded 材质直接显示 |
| 大厅图集 | `assets/lightmaps/cycles_hall.exr`，4096 × 4096 |
| 球台图集 | `assets/lightmaps/cycles_table.exr`，2048 × 2048 |
| 运行时显示图集 | 默认使用同目录的 `_agx.png`（Blender AgX 显示图） |
| Environment | 日光色纯色背景，线性 tonemap、Exposure 1、无额外调色 |
| 动态光源 | 只有两盏 `AreaLight3D`：窗外日光、门上方长条灯带 |
| 动态阴影 | 球和球拍使用独立的软接触阴影；不启用 AreaLight3D 的实时 shadow map |
| 桌面渲染器 | Mobile（Windows D3D12），项目设置 `.mobile` 覆盖为 Compatibility（Android/PICO） |
| 静态烘焙引擎 | Cycles（GPU OPTIX），48 samples、12 bounces、Denoise |

核心原则：**Cycles 负责“把光算准”，Godot 负责“把烘焙结果和动态物件实时组合起来”**。

## 2. 数据流

```text
Blender 房间源文件
  └─ Cycles（OPTIX、48 samples、12 bounces）
       ├─ cycles_hall.exr / cycles_hall_agx.png   (4096²)
       ├─ cycles_table.exr / cycles_table_agx.png (2048²)
       └─ glTF 导出（保留层级、UV0、UV2）
             ↓
assets/models/ping_pong_hall_environment_lightmap_ready.glb
assets/models/ping_pong_table.glb
             ↓
Godot scenes/arena.tscn
  ├─ 静态表面：cycles_room(_display).gdshader 采样 UV2 图集
  ├─ 动态物件：球、球拍、球网使用实时层
  ├─ 两盏 AreaLight3D：WindowDaylight + LinearFixture
  └─ Environment：日光色背景
```

## 3. Blender 侧：Cycles 烘焙

### 3.1 输入与隔离

原始 Blender 场景尚未纳入仓库。当前本机烘焙使用以下隔离副本；新检出运行、测试和导出现有资源不需要重新烘焙，修改美术时需另行取得源场景与外部纹理：

```text
.tools/cycles-match/source-new.blend
```

不要直接在烘焙过程中修改用户正在编辑的源文件；需要重新复制时使用 `bpy.ops.wm.save_as_mainfile(..., copy=True)` 创建副本。

### 3.2 烘焙脚本

脚本：[`tools/bake_cycles_room.py`](../tools/bake_cycles_room.py)

当前烘焙设置如下。View Transform、Look 和 Exposure 继承输入 Blender 场景，脚本不会强制设置；重烘焙前应核对这些颜色管理值：

- 引擎：Cycles
- 设备：GPU / OPTIX
- Samples：48
- Denoise：开启
- Max Bounces：12
- Hall 分辨率：4096 × 4096
- Table 分辨率：2048 × 2048
- Margin：12 px
- Bake 类型：`COMBINED`
- 启用的 Bake Pass：Direct / Indirect / Color / Diffuse / Glossy / Transmission / Emit
- View Transform：AgX
- Look：`AgX - Medium High Contrast`
- Exposure：`0.1`

### 3.3 烘焙对象与 UV

大厅的烘焙根节点是 `LightmapRoot`，球台的烘焙根节点是 `TableTennisTable_ROOT`。脚本只处理根节点下可见、可渲染的 Mesh/Curve。

UV 处理规则：

1. 保留作者原来的 `UVMap`（UV0）。
2. 新增 `CyclesBakeUV` 作为 UV2。
3. 所有目标对象一起执行 Smart Project：
   - Angle Limit：66°
   - Island Margin：0.008
   - Area Weight：1.0
   - Correct Aspect：开启
   - Scale To Bounds：开启
4. 材质名包含 `Glass` 的对象不参与烘焙，保持玻璃透明。
5. 烘焙时把目标复制并临时 Join 成一个对象，以减少 Cycles 对大量小物件（铰链、螺丝等）的场景同步开销；烘焙结束后删除临时对象，不改变导出层级。

### 3.4 输出文件

| 文件 | 内容 |
| --- | --- |
| `assets/lightmaps/cycles_hall.exr` | 大厅线性 Rec.709 HDR 辐射亮度 |
| `assets/lightmaps/cycles_hall_agx.png` | 用 Blender AgX 烘焙的显示参考图（默认运行时使用） |
| `assets/lightmaps/cycles_table.exr` | 球台线性 HDR 辐射亮度 |
| `assets/lightmaps/cycles_table_agx.png` | 球台 AgX 显示图 |
| `assets/models/ping_pong_hall_environment_lightmap_ready.glb` | 大厅 + 门 + 灯具等层级和 UV |
| `assets/models/ping_pong_table.glb` | 球台、网柱、网线等 |
| `tests/results/cycles-match/bake_manifest.json` | 烘焙清单：源文件、samples、bounces、图集分辨率、网格列表 |

`_agx.png` 是 **display-referred**（已经过 Blender AgX 和 Exposure 0.1），所以 Godot 使用它时必须配合线性 tonemap、Exposure 1，不能再做一次 AgX 或额外曝光。EXR 则保存 scene-linear 数据，供 `--linear-atlas` 测试或后续重新调色使用。

### 3.5 分辨率与性能

当前 4096² / 2048² 是偏质量优先的配置，不是必须值。运行时静态表面只做一次 unshaded 图集采样，所以每帧 shader 指令成本不高；主要成本是显存、纹理带宽/缓存压力，以及烘焙和导入时间。

按当前 Godot 导入设置（PNG Lossless，运行时 RGBA8，带 mipmap）估算：

| 图集 | 基础像素 | 含 mipmap 的显存 |
| --- | ---: | ---: |
| Hall 4096² | 64 MiB | 约 85 MiB |
| Table 2048² | 16 MiB | 约 21 MiB |
| 合计 | 80 MiB | 约 107 MiB |

如果 PICO/Android 的显存预算紧张，建议先测试：

- Hall `2048²`、Table `1024²`：像素量约为当前的 1/4，显存约 27 MiB（未压缩）；
- 或保留 4096²/2048²，将 PNG 导入设置为 VRAM Compressed（ETC2/BC7），显存可降到约 13–14 MiB；
- 两种方案都要用 [固定机位](../tests/fixtures/cycles/views.json) 重新截图确认木纹、门框和软阴影是否可接受。

4096² 对桌面预览没有问题，但对 PICO 这类移动 XR 设备偏高；如果最终目标主要是 PICO，建议优先采用 2048²/1024² 或 VRAM 压缩。`cycles_hall.exr`（约 201 MB）和 `cycles_table.exr`（约 50 MB）是线性调试备用资源，默认运行走 `_agx.png`；移动包体应避免把未使用的 EXR 打包进去。

## 4. Godot 侧：静态图集材质

### 4.1 `cycles_room_material.gd`

文件：[`scripts/cycles_room_material.gd`](../scripts/cycles_room_material.gd)

`apply_meshes(wrapper, atlas_path)` 是静态表面的统一入口：

1. 检查 `atlas_path` 是否存在。
2. 如果存在 `_agx.png` 且命令行没有 `--linear-atlas`，使用 PNG 显示图集。
3. 否则使用 EXR 线性图集。
4. 创建 `ShaderMaterial`，把图集绑定到 `radiance_atlas`。
5. 遍历 wrapper 下的所有 `MeshInstance3D`：
   - `gi_mode = GI_MODE_DISABLED`
   - `cast_shadow = SHADOW_CASTING_SETTING_OFF`
   - 普通静态表面：layer 1，使用 Cycles unshaded 材质
   - `Net_*`：layer 2，保留 SoftNet 的顶点变形材质
   - 玻璃：按名称应用透明材质
   - `Hall_Light_Linear_Fixture`：单独应用灯具材质
   - `Tabletop_Play_Surface`：在 PNG 路径下按源材质拆成两个 surface override；蓝色壳体使用与 AgX 图集匹配的 display-referred 纯色底加 `table_sheen = 0.15` 的掠射高光补偿（shader 内按 `grazing^4` 衰减，仅桌沿近距离出现），白线 surface（GLB 中的独立 `Tabletop_Lines_Texture` 材质槽）复用同一底色，由 shader 按 UV/物理尺寸程序化绘制白线，不采样纹理、不增加几何厚度

`cycles_room.gdshader`（EXR 路径）：

```glsl
shader_type spatial;
render_mode unshaded, cull_back;

uniform sampler2D radiance_atlas : filter_linear_mipmap_anisotropic, repeat_disable;

void fragment() {
    ALBEDO = max(texture(radiance_atlas, UV2).rgb, vec3(0.0));
}
```

`cycles_room_display.gdshader`（PNG 路径）：

- `source_color` 采样 AgX 图集；
- 仍然 `unshaded`；
- `table_sheen` 只对球台表面增加轻微的掠射高光，不参与其他静态表面；
- 台面蓝色顶面与侧壳使用与 AgX 图集匹配的 display-referred 纯色（不是直接使用 GLB 的线性 baseColor，否则显示会偏暗），避免极薄的侧边 UV 岛在 2048 图集里被过滤成灰黑；该颜色必须用 `Color` + shader 的 `source_color` 传入，不能传 `Vector3`：PICO 使用的 Compatibility 渲染器在显示空间合成，绕过着色器颜色管理会把颜色输出成近黑，而桌面 Mobile 渲染器则按线性空间处理。GLB 中 `Tabletop_Lines_Texture` 是独立的顶面 primitive，运行时用同一底色并由 shader 按 UV 和桌面物理尺寸程序化绘制 ITTF 规定的 20 mm 边框与 3 mm 中线，不依赖纹理 mipmap，不使用额外几何厚度；中线严格按物理宽度投影，不用屏幕空间最小值扩张，否则远处桌面变窄时白线会反而变粗。该路径不采样顶面图集，因此顶面亮度由 `TABLETOP_SURFACE_COLOR` 决定；修改图集或颜色时应在头显上对照检查。

两个 shader 的默认实体路径均为 `cull_back`。材质入口用 [`static_mesh_culling.gd`](../scripts/static_mesh_culling.gd) 检查完整网格：跨 surface 焊接位置、检查边的闭合和方向一致性，并逐连通分量验证 Godot 顺时针绕序下的朝外体积。不能证明安全的网格共享 `cull_disabled` 变体，不会直接强制剔除。当前大厅混合网格、部分细小五金和夹具保持双面；玻璃及绕序朝内的线性灯具也保持其独立双面材质。

### 4.2 大厅与球台加载

- [`scripts/hall_model.gd`](../scripts/hall_model.gd)
  - `_ready()` 只应用 `cycles_room_material.apply_meshes(self, "res://assets/lightmaps/cycles_hall.exr")` 的 Cycles 图集材质；旧 LightmapGI/窗墙 finish 回退路径已移除。

- [`scripts/table_model.gd`](../scripts/table_model.gd)
  - 同样只应用 `cycles_table.exr`。
  - 随后为两侧网柱和夹具的 `Net_Post_Chrome` / `Clamp_Black_Anodized` 表面绑定[离线银色反射材质](../assets/materials/net_silver.tres)，不替换橡胶及其他非金属表面。

离线金属反射由 [`bake_net_reflection.gd`](../tools/bake_net_reflection.gd) 从当前房间捕获，保存到[六面 Cubemap](../assets/reflections/hall_static.res)。脚本隐藏球台视觉以避免自反射，并校验 GPU 采样方向与 mipmap。重烘焙命令和检查项见[重烘焙与模型更新](rebaking.md#球网两侧金属反射重烘焙)。

### 4.3 `main.gd` 与 Cycles 合批

[`scripts/main.gd`](../scripts/main.gd) 在 `_build_world()` 中：

- 清除场景中可能残留的 `LightmapGI.light_data`；随后调用 [`cycles_static_batching.gd`](../scripts/cycles_static_batching.gd)，从当前模型、UV2 和当前材质自动合批静态门及球台固定部件；
- 旧 `door_batching.gd` / `table_batching.gd` 回退路径已移除；
- 常规比赛分支在 `vr_active` 时调用 `static_lighting_optimizer.apply(_room)`（训练场会提前返回），把静态表面放到 layer 1、动态表面放到 layer 2，并关闭两盏 AreaLight3D 的实时阴影。

合批保留当前材质实例（包含图集、剔除方式和台面 `table_sheen`）、原始 UV2、法线和导入 LOD。玻璃、六个变形球网网格及不支持的材质保留独立绘制；原模型节点仅隐藏，碰撞层级保持不变。重新导入模型或重烘焙后，下次启动会按新数据生成，无需重建旧 GI 的合批资源。维护步骤见[性能优化与更新检查](performance.md)。

### 4.4 `static_lighting_optimizer.gd`

[`scripts/static_lighting_optimizer.gd`](../scripts/static_lighting_optimizer.gd) 的静态光照分层：

- Hall/Table 下属于静态层级的 mesh → layer 1；
- `Net_Vertical_Cords`、`Net_Horizontal_Cords`、`Net_Bottom_Band`、`Net_Top_Tape`、`Net_Side_Binding_Far`、`Net_Side_Binding_Near` → layer 2；
- `VisionGlass`、`Window_Glass`、`Exterior`、`WindowWallFinish` → layer 2；
- 所有 `Light3D.light_cull_mask = 2`；
- 清空 `LightmapGI.light_data`。

非 VR 的编辑器预览和 `render_cycles_match.gd` 不依赖这个优化器，而是由 `cycles_room_material.gd` 自己设置层和材质。

## 5. Environment 与实时灯光

### 5.1 当前 Environment

`scenes/arena.tscn` 的 `RoomEnvironment` 当前序列化值：

```text
background_mode = 1                    # BG_COLOR
background_color = Color(1, 0.96414083, 0.93293536)
```

其余为 Godot Environment 默认值。实际运行效果：

- 背景颜色作为日光色；
- 默认 `ambient_light_source = BG`，因此该背景色也为动态物件提供柔和环境光；
- 默认 tonemap 为 Linear，Exposure 1；
- 不启用 Glow、SSAO、SSIL、SDFGI；
- 透明窗户和门视窗直接透出这个背景色。

[`scripts/room_builder.gd`](../scripts/room_builder.gd) 的 `_build_environment()` 已同步为同一套日光背景设置，避免重新生成 `arena.tscn` 时回到旧的 Sky 设置。

### 5.2 两盏 AreaLight3D

`scenes/arena.tscn` 的 `Lighting` 节点下当前只有两盏灯：

| 节点 | 类型 | 位置 | 面积 | 颜色 | 能量 | Range |
| --- | --- | --- | --- | --- | ---: | ---: |
| `WindowDaylight` | `AreaLight3D` | `(0, 2.0, -6.25)` | `6 × 2 m` | `(0.94, 0.97, 1.0)` 冷白 | 4.0 | 18 m |
| `LinearFixture` | `AreaLight3D` | `(0, 2.8877, 4.90)` | `3.5 × 0.5 m` | `(1.0, 1.0, 1.0)` 白色 | 1.2 | 8 m |

两盏灯的共同设置：

- `light_bake_mode = 2`（Dynamic）
- `area_normalize_energy = true`
- `area_attenuation = 1.0`
- `shadow_enabled = false`
- 朝向分别指向室内和门上方灯带下方（`AreaLight3D` 沿本地 -Z 方向发光）

`WindowDaylight` 位于窗外，尺寸对应窗洞；`LinearFixture` 对应 Blender 中新增的门上方线性灯具。旧的 `CeilingFill`、`TableSpot`、`PlayerFill`、`RoomFill` 已移除。

`scripts/room_builder.gd` 的 `_build_lighting()` 生成同样的两盏 `AreaLight3D`；[`scripts/main.gd`](../scripts/main.gd) 在 VR 下会确保这两盏灯的 shadow 关闭。

## 6. 玻璃与灯具特例

### 6.1 窗户玻璃

`Hall_Window_Glass_LightmapReady` 在 Blender 中是 Alpha 0.06 的透明玻璃，不参与烘焙。Godot 中由 `cycles_room_material.gd` 创建：

- `StandardMaterial3D`
- `SHADING_MODE_UNSHADED`
- `TRANSPARENCY_ALPHA`
- `albedo_color = Color(0.776, 0.871, 0.880, 0.06)`
- `cull_mode = CULL_DISABLED`
- layer 2

因此从室内可以透过窗户看到 Environment 的日光背景色。

### 6.2 门视窗玻璃

`Door_Left_VisionGlass` / `Door_Right_VisionGlass` 同样不参与烘焙，Godot 中使用：

- `TRANSPARENCY_ALPHA`
- `albedo_color = Color(0.80, 0.90, 0.93, 0.10)`
- unshaded、双面显示、layer 2

### 6.3 长条灯具

`Hall_Light_Linear_Fixture` 是新增的发光灯具网格。它在共享图集中的 UV 岛落在空白区域，直接采样会显示为黑色，因此 `cycles_room_material.gd` 对它单独生成两套 unshaded 材质：

- `Hall_LightFixture_Diffuser`：纯白 `Color(1.0, 1.0, 1.0)`；
- `Frame_Anthracite`：深色 `Color(0.02, 0.024, 0.03)`。

这不会改变其他静态表面的图集绑定。

## 7. 阴影

当前实现有两套完全不同的阴影：

### 7.1 静态阴影

静态阴影完全烘焙在 Cycles 图集中，包括：

- 窗光、灯光在墙面、地板、桌面上的软阴影；
- 家具、门、灯具等静态物体产生的间接明暗；
- 球台和网柱在地面上的阴影轮廓（通过 `TableShadowCasters` 的 shadow-only 几何参与烘焙）。

静态表面使用 `unshaded` 图集材质，不接收 Godot 的实时灯影。这是刻意的性能设计，也避免实时 shadow map 在 VR 头部微动时产生边缘爬动。

### 7.2 球和球拍的接触阴影

球和球拍本身不依赖实时 shadow map。它们各自维护一个透明 Quad 接触阴影：

- `BallShadow`：[`scripts/ball.gd`](../scripts/ball.gd) 中创建，跟随球位置，贴在桌面或地面，随高度变大、变淡，最大 alpha 约 0.16；
- `PaddleShadow`：[`scripts/paddle.gd`](../scripts/paddle.gd) 中创建，跟随球拍位置，带亚毫米级手柄跟踪抖动阻尼，最大 alpha 约 0.16。

因此即使两盏 `AreaLight3D` 的 `shadow_enabled = false`，球和球拍仍然有稳定的软接触阴影。若需要“球拍在桌面上向侧面拉长的真实投影”，需要额外增加能接收实时阴影的 shadow receiver；单纯打开 AreaLight3D 的 shadow 不会让当前 unshaded 静态桌面显示投影。

## 8. 重新烘焙与验证

### 8.1 烘焙

在项目根目录运行（Blender 安装路径仅为示例，需自行安装；先准备上述本地源场景）：

```powershell
& 'C:\Program Files\Blender Foundation\Blender 5.2\blender.exe' `
  --background .tools\cycles-match\source-new.blend `
  --python tools\bake_cycles_room.py
```

完成后检查：

- `assets/lightmaps/cycles_hall.exr`、`cycles_hall_agx.png`
- `assets/lightmaps/cycles_table.exr`、`cycles_table_agx.png`
- `assets/models/ping_pong_hall_environment_lightmap_ready.glb`
- `assets/models/ping_pong_table.glb`
- `tests/results/cycles-match/bake_manifest.json`
- `CYCLES_ROOM_COMPLETE` 出现在烘焙日志中

### 8.2 导入与验收

Godot 导入：

```powershell
& .\.tools\godot\Godot_v4.7.2-stable_win64_console.exe `
  --headless --editor --import --xr-mode off --path . `
  --log-file tests/results/import.log
```

匹配机位截图：

```powershell
& .\.tools\godot\Godot_v4.7.2-stable_win64_console.exe `
  --path . --xr-mode off --rendering-method mobile --rendering-driver vulkan `
  --resolution 1200x800 --script res://tools/render_cycles_match.gd -- --prefix=after
```

回归测试：

```powershell
& .\.tools\godot\Godot_v4.7.2-stable_win64_console.exe `
  --headless --xr-mode off --path . `
  --scene res://tests/hall_environment_test.tscn -- --no-debug-log

& .\.tools\godot\Godot_v4.7.2-stable_win64_console.exe `
  --headless --xr-mode off --path . `
  --scene res://tests/runtime_test.tscn -- --no-debug-log
```

## 9. 维护注意事项

1. **修改静态几何或 Blender 灯光后必须重新烘焙。** 只改 Godot 端材质或 AreaLight3D 不会更新静态图集。
2. **新增静态物件要挂到 `LightmapRoot` 或 `TableTennisTable_ROOT` 下**，否则不会进入对应图集。
3. **玻璃不要烘焙。** 新的玻璃材质名应包含 `Glass`，否则会被当成不透明静态表面。
4. **默认显示图集是 `_agx.png`。** 改 `cycles_hall.exr` 后必须同时重新生成 `_agx.png`，并让 Godot 重新导入；只替换 EXR 不会改变默认运行画面。
5. **Environment 与图集曝光要匹配。** PNG 路径必须保持 Linear tonemap + Exposure 1，不能再叠加 AgX/额外曝光。
6. **旧 LightmapGI 管线已移除。** `hall_model.gd` / `table_model.gd` 只接受 Cycles 图集；缺少图集时会报错，不再回退到旧 GI。
7. **AreaLight3D 阴影关闭是有意的。** 静态表面为 unshaded，打开 shadow map 不会让静态地面/桌面显示实时阴影，只会增加开销；动态物体的接触阴影由 `ball.gd` / `paddle.gd` 单独处理。
8. **AreaLight3D 在 Mobile/Compatibility 渲染器下支持有限。** 当前两盏灯均关闭实时 shadow，避免 PCSS/阴影贴图成本；若未来要启用，先在目标头显上验证帧率与边缘质量。
9. **台面纯色和 sheen 必须跨渲染器一致。** `TABLETOP_SURFACE_COLOR` 保持 `Color` 并通过 shader 的 `source_color` 传入；修改 `cycles_room_display.gdshader` 中的 sheen 时同时验证 Mobile（桌面编辑器）和 Compatibility（PICO）截图，避免一边偏亮、一边偏黑。

## 10. 相关文件索引

| 文件 | 用途 |
| --- | --- |
| [`tools/bake_cycles_room.py`](../tools/bake_cycles_room.py) | Blender Cycles 烘焙、图集与 GLB 导出 |
| [`scripts/cycles_room_material.gd`](../scripts/cycles_room_material.gd) | 静态图集材质、玻璃、灯具特例 |
| [`assets/shaders/cycles_room.gdshader`](../assets/shaders/cycles_room.gdshader) | EXR 线性图集 shader |
| [`assets/shaders/cycles_room_display.gdshader`](../assets/shaders/cycles_room_display.gdshader) | AgX PNG 显示图集 shader |
| [`scripts/hall_model.gd`](../scripts/hall_model.gd) / [`scripts/table_model.gd`](../scripts/table_model.gd) | 应用 Cycles 图集材质 |
| [`scripts/room_builder.gd`](../scripts/room_builder.gd) | Environment 与两盏 AreaLight3D 的场景源 |
| [`scripts/main.gd`](../scripts/main.gd) | Cycles 静态合批、VR 静态光照优化 |
| [`scripts/static_lighting_optimizer.gd`](../scripts/static_lighting_optimizer.gd) | 静态/动态层分离 |
| [`scenes/arena.tscn`](../scenes/arena.tscn) | 运行时静态场景，两盏 AreaLight3D 和日光 Environment |
