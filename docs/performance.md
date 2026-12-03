# Cycles 性能与维护说明

本文描述当前 Cycles 房间的运行时优化和维护边界。光照、图集与色彩空间细节见[光照实现说明](lighting.md)，APK 导出流程见[构建说明](apk-build.md)。本文不记录旧模型的性能数字，也不将桌面测试结果解释为头显上的稳定帧率。

## 默认质量与运行目标

配置以[项目设置](../project.godot)和[运行入口](../scripts/main.gd)为准：

| 项目 | 当前默认值与含义 |
| --- | --- |
| XR 渲染尺寸 | `XR_RENDER_SCALE = 1.0`，保持 OpenXR runtime 推荐的原生渲染尺寸；项目窗口尺寸不是每眼尺寸的依据 |
| MSAA | Android/mobile 的 `anti_aliasing/quality/msaa_3d.mobile = 2` 对应 4×；通用值为 1（2×） |
| 固定注视点渲染 FFR | level 1，低等级；`foveation_dynamic = false`；不缩小相机 FOV |
| 眼动与 subsampled images | 均关闭；保持当前 PICO runtime 可用的固定 FFR 路径 |
| 各向异性过滤 | `anisotropic_filtering_level = 3`，对应 8×；图集 sampler 使用各向异性 mipmap 过滤 |
| 显示刷新率 | 会话开始时检查 runtime 是否支持 90 Hz，支持才请求 90 Hz；这是目标，不是稳定 90 FPS 的测量结论 |
| CPU/GPU 性能等级 | 请求 `SUSTAINED_HIGH`，仍受 runtime 温控与功耗调度约束 |
| 物理 | 180 Hz，单步约 5.56 ms；显示目标 90 Hz 时每帧约两个物理步 |
| 渲染器 | Windows 默认 Mobile / D3D12，Android 的 `.mobile` 覆盖使用 Compatibility |

90 Hz 对应约 11.11 ms 的显示周期。启动日志中“请求 90 Hz”或 runtime 当前为 90 Hz，均不能证明每帧工作在预算内。Android 本轮优化保持原生分辨率、4× MSAA 和当前图集画质；桌面通用 MSAA 值与 Android 覆盖值应分别解释。固定站立机位和左右环视曾漏掉真实对局的俯视、贴网与近拍负载，不能据此声明普通对局稳定达标。

Compatibility 默认不启用 Vulkan VRS；固定 FFR 通过 runtime 路径设置。旧诊断构建和桌面性能配置可以覆盖渲染缩放、FFR、VRS 和 MSAA，因此复测前应确认构建模式及配置。当前[正式 APK 与交互式诊断 APK](apk-build.md#51-实机诊断包) 忽略历史 `performance.json`；正式包还会关闭详细遥测。读取位置和覆盖逻辑见[运行入口](../scripts/main.gd)与[可选性能采样器](../scripts/performance_probe.gd)。正式默认值不能根据一次带诊断覆盖的运行反推。

## Cycles 自动运行时合批

[运行入口](../scripts/main.gd)在启动时清除可能残留的 `LightmapGI.light_data`，然后调用[Cycles 静态合批](../scripts/cycles_static_batching.gd)。旧 LightmapGI 门/球台合批回退路径已移除。

合批输入是本次启动已导入、已应用[Cycles 材质](../scripts/cycles_room_material.gd)的当前几何与材质。它直接复制 UV2，不重新展开、不套用旧 LightmapGI 的 UV 矩形，也不依赖旧合批 manifest、旧图集页或旧模型哈希。更新模型后，无须为 Cycles 路径重建旧离线合批资源。

当前合批范围是 `Hall_DoubleDoor_ROOT` 下的固定门部件，以及 `Table/TableModel` 下符合条件的固定球台部件，生成 `MergedCyclesDoorHardware` 和 `MergedCyclesTableHardware`。大厅主体 `Hall_Static_Lightmapped` 已经是合并网格，不进入这两个分组。

分组键包含实际材质实例、渲染层、投影方式和 GI 模式。材质实例自然区分大厅与球台图集、背面剔除与双面变体，以及桌面独有的 sheen。即使 shader 相同，也不能将这些材质随意归并成同一实例。

维护时需要保留以下行为：

- 顶点转换到合批父节点坐标，法线使用逆转置变换并归一化；UV0、UV2、顶点色保持对应关系。
- 相对变换行列式为负时，基础三角形与各级 LOD 同时翻转绕序；奇异或近奇异变换跳过合批。
- 读取导入网格的 LOD 索引，按变换尺度调整误差阈值，并向上归并阈值。保持原有简化三角形，避免合批后丢失距离简化能力。
- 所有替代网格完成后才隐藏原节点；不删除原层级，不移动碰撞体。再次调用返回已保存的报告，不重复生成批次。
- 玻璃及六个动态网部件不合批：`Net_Vertical_Cords`、`Net_Horizontal_Cords`、`Net_Bottom_Band`、`Net_Top_Tape`、`Net_Side_Binding_Far`、`Net_Side_Binding_Near`。网柱、夹具等固定部件可以按实际材质进入合批。
- `Tabletop_Play_Surface` 在显示图集路径保留独立 `table_sheen = 0.15` 材质；普通静态表面使用无 sheen 计算的[基础显示 shader](../assets/shaders/cycles_room_display_base.gdshader)，不能用共享的普通静态材质替代台面材质。
- 台面白线是 `Tabletop_Play_Surface` 的独立 `Tabletop_Lines_Texture` 材质槽（primitive），GLB 不携带可用纹理；显示路径的[台面 shader](../assets/shaders/cycles_room_display.gdshader)按 UV 与桌面物理尺寸程序化绘制白色边框和中线，不依赖纹理 mipmap，因此在远近视角都保持清晰。
- 有子节点的网格保持原绘制，避免隐藏父网格时连带隐藏独立子节点；带 overlay、skin、blend shape、独立可见距离、非默认 LOD bias、未知 shader，或不支持的透明/法线贴图/next pass 材质时也保留原网格。Cycles 材质缺少完整 UV2、网格缺少法线或不是三角形时同样跳过。

门目前是静止环境的一部分。将来添加门动画时，需要把会动的门叶及附属件排除，或按运动根节点分别合批；保留铰链节点本身并不会让隐藏的原门叶驱动静态批次。

启动输出 `CYCLES_STATIC_BATCHES`，包含每组 `source_meshes`、`source_surfaces`、`batches`、`skipped_meshes`。**实际批次数以当前资源的运行日志为准，本文不预填固定数量。** 合批减少提交次数，但更大的包围盒可能降低遮挡或视锥剔除粒度，因此仍需按实际视角比较。

## 保守背面剔除

[线性图集 shader](../assets/shaders/cycles_room.gdshader)与[显示图集 shader](../assets/shaders/cycles_room_display.gdshader)默认使用 `cull_back`。[材质入口](../scripts/cycles_room_material.gd)根据[网格分类器](../scripts/static_mesh_culling.gd)选择该材质或缓存的 `cull_disabled` 变体；`render_mode` 通过 shader 变体区分，不能用普通 uniform 切换。

当前两个 GLB 的所有源材质均声明 `doubleSided = true`，其中也包括实体门叶和桌腿。该字段定义源材质绘制语义，不能证明几何一定需要双面；材质被替换后，也不会自动决定新 shader 的 cull 模式。

分类器跨材质 surface 按约 1 微米的位置网格焊接，排除近退化三角形，再要求每条无向边恰好有两次、方向相反的使用记录；最后逐连通分量检查带符号体积。Godot 的正面绕序为顺时针，朝外封闭体应为负体积。开口、非流形、向内、接近零体积或无法判断的几何保留双面。结果缓存在 Mesh 元数据中；若运行时直接修改同一 Mesh 的几何，必须使该缓存失效，重新分类。

不能只检查“没有开口”，也不能只看所有组件的总体积：闭合体仍可能整体朝内，多个组件的体积也可能相互抵消。当前 GLB 检查未发现负的组合节点变换，但负变换处理仍需保留，便于后续模型更新。

具体风险与例外：

| 部件 | 维护原则 |
| --- | --- |
| `Hall_Static_Lightmapped` | 大厅含跨材质连接、窗框微小退化面和混合拓扑。室内主要面朝向正常，也不能据此手动强制整个网格剔除；交给保守分类回退 |
| 两扇 `Door_*_ContinuousLeaf` | 当前是约 46 mm 厚的封闭实体，可由分类器放行；检查门内、门外和边缘 |
| 桌面、腿、围框、底框、边带及白线 | 当前主体为实体；白线是 `Tabletop_Play_Surface` 的独立 `Tabletop_Lines_Texture` 材质槽，不单独构成有厚度的几何，运行时由 shader 程序化绘制。以分类结果为准，不能仅按名称认定薄片 |
| 闭门器螺纹、铭牌及部分 `NetClamp_*` | 微小或非流形细节需要保守处理；模型更新后重新分类，不维护脱离几何的永久白名单 |
| `Hall_Light_Linear_Fixture` | 只读 GLB 检查发现两个封闭组件整体绕序朝内。现有特殊材质明确保持双面，并直接重建灯具颜色，不能随普通 shader 一起改为剔除 |
| 窗玻璃与门视窗玻璃 | 维持独立 unshaded、透明、双面材质，保留动态层 |
| 动态网 | 保留[SoftNet](../scripts/soft_net.gd)的变形与材质，不冻结到静态批次 |

## 光照成本的边界

静态室内辐射亮度已经在 Cycles 图集中，[材质入口](../scripts/cycles_room_material.gd)将其设为 unshaded、GI disabled、关闭实时投影。默认优先使用 AgX 显示 PNG，线性 EXR 路径用于 `--linear-atlas` 验证；不能给显示图集再叠一次 AgX 或额外光照。

[静态光照分层](../scripts/static_lighting_optimizer.gd)让静态表面使用 layer 1，球、球拍、动态网及玻璃等实时表面使用 layer 2，并将现场灯光的 cull mask 设为 2。两盏 AreaLight 的实时 shadow map 关闭，球和球拍的接触阴影仍由各自实现维护。静态合批不能破坏这些层或把旧 GI 重新绑定到批次。

网柱和夹具使用共享的离线金属反射材质，可继续参与静态合批，无需运行时捕获 ReflectionProbe。资源生成与更新流程见[独立重烘焙文档](rebaking.md)。

## 动态球拍与球网

[球拍](../scripts/paddle.gd)在复制私有网格之前对共享源几何运行同一保守分类器，只有封闭且朝外的源模型才启用背面剔除。无 albedo 纹理且无法线贴图的橡胶表面使用逐顶点漫反射并关闭高光；带烘焙木纹和法线贴图的刀身木层与木柄保留逐像素路径。不得因此重建或丢弃导入 LOD、UV、木纹、胶皮颜色、发光或每把球拍的独立材质。球拍实例保留导入 LOD 数据，但将 `lod_bias` 设为 `64`，避免 XR 宽视场下自动 LOD 把薄胶面简化成低级多边形并在掠角露出木板；该保护只作用于可持球拍，不影响静态合批。

[球网](../scripts/soft_net.gd)保留六个可变形／绑定部件和动态受光层。低成本 shader 使用逐顶点漫反射，粗糙度在 vertex 阶段赋值，关闭细绳高光；源网格也通过保守检查后才剔除背面。只沿法线的弓形位移是保持朝向的剪切；未知、开口或无法证明安全的源仍保留双面。shader 变体按照明和剔除组合缓存，不在热路径创建材质。物理形状和回正设计见[单弓形说明](net-modal-bow.md)。

本轮实机选择过程、隔离实验和后续验收边界见[对局负载记录](pico-gameplay-optimization-2026-11-04.md)；各候选的帧率从所链接的实际日志与摘要读取。

## 模型更新后的性能检查

重新导入后，检查 UV2、导入 LOD、材质分组、动态网排除和静态/动态受光层是否保留，再运行下方回归。Cycles 批次按当前资源自动生成，无需重建旧 GI 的离线批次。模型更新顺序、光照及金属反射重烘焙命令、配套输出和旧工具使用边界均见[重烘焙与模型更新](rebaking.md)。

## 验证命令与记录

Godot 需自行安装；下列 `$godot` 是本机缓存示例，可改为已安装引擎的路径。下面命令在项目根目录运行，均关闭 XR，不要求连接头显。命令是维护入口，本文没有据此预填本轮测试通过数或设备性能。

```powershell
$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'

# 更新 GLB / 纹理后先导入。
& $godot --headless --editor --import --xr-mode off --path .

# 合批、绕序、几何与 UV2 一致性，以及玻璃/动态网/台面材质保护。
& $godot --headless --xr-mode off --path . --script res://tests/cycles_batching_test.gd

# 实时物件灯光层回归。
& $godot --headless --xr-mode off --path . --script res://tests/dynamic_lighting_test.gd

# 完整运行 smoke test。
& $godot --headless --xr-mode off --path . --scene res://tests/runtime_test.tscn -- --no-debug-log

# 桌面渲染诊断；需要图形会话，不带 --headless。
& $godot --xr-mode off --path . --rendering-method gl_compatibility --script res://tools/cycles_optimization_probe.gd
```

维护入口：[Cycles 合批测试](../tests/cycles_batching_test.gd)、[动态光照测试](../tests/dynamic_lighting_test.gd)、[运行测试场景](../tests/runtime_test.tscn)及其[断言实现](../tests/runtime_test.gd)，以及[桌面优化探针](../tools/cycles_optimization_probe.gd)。探针使用当前图集与相同机位，先捕获原分散网格、全双面基线，再捕获保守剔除与合批结果；输出截图和 `render-metrics.json` 到 `tests/results/cycles-optimization/`，记录实际渲染器、draw calls 与 primitives。该对比不是旧模型复测，也不是双目设备 benchmark。

合批测试应覆盖合批前后的世界空间三角形与 UV2、Godot CW 体积符号、向内/开口几何回退、负缩放绕序、重复调用、动态网与玻璃保护，以及桌面 sheen 材质。测试输出的检查数、真实批次数和 `startup_batch_ms_desktop` 应从本轮日志补录；桌面启动耗时不是头显启动耗时。

视觉复核使用[已有相机](../tests/fixtures/cycles/views.json)和[相机截图工具](../tools/render_cycles_match.gd)，保持图集、相机、near 与色彩路径相同。除大厅全景与门近景外，补充桌下四角、桌面白线与边带掠视、门内外双向、窗框墙角及仰看灯具。检查漏墙、部件消失、图集错位、玻璃变化、网变形和距离 LOD 跳变。
