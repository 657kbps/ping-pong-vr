# 真实对局负载优化与采样边界（2026-11-04）

目标是 Android 原生 XR 分辨率、4× MSAA、FFR level 1 下持续接近请求的 90 Hz。固定物理仍为 180 Hz。默认值见[运行入口](../scripts/main.gd)及[项目配置](../project.godot)。本文引用实际输出，不将请求刷新率、主机通过数或旧静止视角成绩当作普通对局达标证明。

## 保留的真实试玩证据

[上一轮实机记录](pico-device-validation-2026-11-03.md#真实试玩复测4-不满足-90-fps)已记录固定视角与真实试玩的差异。本轮修改前再次保存[原始设备缓冲](../tests/results/pico-real-play-before-20261104-030258/device.log)、[配置状态](../tests/results/pico-real-play-before-20261104-030258/config-state.txt)、[包状态](../tests/results/pico-real-play-before-20261104-030258/package.txt)和[修正后的汇总](../tests/results/pico-real-play-before-20261104-030258/summary.json)。缓冲混合了不同启动进程，必须按包名及 PID 解释；保存时的空闲温度不能代表历史对局温度。

掉帧记录的 GPU 时间超出预算，CPU 主线程明显更轻。球网求解简化仍用于改善形状和减少 CPU 工作，但不能单独解释或解决主要 GPU 问题。

## 对照方法与被排除的采集

旧探针只在站立高度左右转头，还冻结比赛控制器，未充分覆盖俯视、贴网、近拍及比赛状态切换。本轮[压力视角配置](../tests/fixtures/performance/pico-match-stress-4x.json)增加不同高度、俯仰和距离。固定测试也指定显示球拍的位置；物理球拍保留真实追踪输入。普通视角与近拍视角使用明确的显示距离，避免休眠手柄的缓存姿态恰好穿入单眼，制造无关的巨大近面负载。

[旧包探针移植工具](../tools/make_pico_instrumented_baseline.py)只替换已编译探针、对应 remap 和 sparse pack 索引中的长度/MD5，其余有效载荷逐项校验。不能仅替换 ZIP 内的脚本：Godot 的旧索引会截断变长后的脚本。第一次索引未同步的采集加载失败，不计入性能结论；后来保留了缓存手柄穿眼姿态的压力采集，也不作为正常持拍条件的前后基线。

有效对照：

- 原始运行时：[元数据](../tests/results/pico-controlled-original-4x-20261104-032907/run.json)、[完整日志](../tests/results/pico-controlled-original-4x-20261104-032907/device.log)、[汇总](../tests/results/pico-controlled-original-4x-20261104-032907/summary.json)。
- 首轮球网模态、球拍剔除及静态 shader 优化：[元数据](../tests/results/pico-controlled-optimized-4x-20261104-033118/run.json)、[日志](../tests/results/pico-controlled-optimized-4x-20261104-033118/device.log)、[汇总](../tests/results/pico-controlled-optimized-4x-20261104-033118/summary.json)。此候选仍有视角未达标。

[采集器](../tools/run_pico_performance.py)保留配置备份并在结束或中断后恢复；现在先等待当前 PID 的 `PERF_EFFECTIVE`，初始化脚本错误会使采集失败，避免把存活进程误当作有效游戏运行。[汇总器](../tools/summarize_pico_performance.py)按日期处理跨午夜时间，普通启动以首个样本为预热起点，按每次阶段进入分别剔除预热，并输出 p95/p99。低 FPS、零 FPS 与重复阶段不丢弃。

## 按证据选择的改动

[单模态球网](net-modal-bow.md)替代迭代布料约束。一次撞击形成局部、沿高度一致的法向弓形，强阻尼回正且不跨零反摆；同向接触取请求凹陷的最大值，避免重复擦网逐步泵入位移。保留接触 CCD、计分边界和死网冲量规则，原生和回退共享形状模型。几何只沿弯曲需要的方向切分，六个动态部件继续排除在静态批次之外。

[球拍材质](../scripts/paddle.gd)仅在源网格通过封闭、绕序和体积检查后剔除背面；无纹理、无法线贴图的表面使用逐顶点漫反射并关闭高光，木柄仍保留逐像素法线纹理。独立材质、颜色、发光、UV 和实际 LOD 索引保持完整。逐顶点照明的实机隔离证据见[配置](../tests/fixtures/performance/pico-paddle-vertex-4x.json)与[汇总](../tests/results/pico-paddle-vertex-4x-20261104-033441/summary.json)。

[普通静态表面](../assets/shaders/cycles_room_display_base.gdshader)直接读取 UV2 显示图集；[台面](../assets/shaders/cycles_room_display.gdshader)继续保留原有 sheen。维持静态合批、图集、受光层及无实时投影路径。

贴网负载随后通过[仅隐藏网显示的隔离采集](../tests/results/pico-isolate-net-hidden-4x-20261104-033722/summary.json)定位到球网 GPU 绘制；接触物理继续运行。球网材质候选改用逐顶点漫反射、关闭高光，并只对通过源网格检查的部件剔除背面。位移、网孔和动态受光继续保留；可通过探针的 `net_vertex_lighting`、`net_guarded_culling` 分别关闭以在同一安装包比较，均关闭恢复先前的完整 PBR／双面 shader。

未据此调整正式画质的实验：

- [FFR level 3 隔离](../tests/results/pico-isolate-ffr3-4x-20261104-033603/summary.json)未解决贴网瓶颈。支持标记或 level getter 不能替代实际 GPU 收益。
- [图集线性过滤隔离](../tests/results/pico-isolate-atlas-linear-4x-20261104-033813/summary.json)也未解决瓶颈。因此保留图集、各向异性采样及默认 FFR，不引入图集有损压缩或渲染尺寸降低。

## 最终候选实机结果

最终候选 [APK](../dist/PingPongVR-gameplay-optimized-20261104.apk) 的 SHA-256 为 `4ef940661f620ab20c37649f39818780bc73eba262932eb2233796d72037ca66`。同一安装包以 4320×2160 视口（每眼 1504×1504）、4× MSAA、渲染缩放 1.0、请求 FFR level 1 采集 180 秒（启动日志提示 subsampled-image foveation 被当前渲染特性禁用；本轮收益不依赖 FFR），七类视角各覆盖两个以上完整周期；[日志](../tests/results/pico-final-stress-4x-20261104-034701/device.log)与[汇总](../tests/results/pico-final-stress-4x-20261104-034701/summary.json)显示 AppSW 全为 off，GPU 固定 490 MHz。每阶段前 3 秒预热不计入，低帧率样本不丢弃。

| 视角 | 稳定段 FPS（均值，范围） | GPU p95（ms） |
| --- | --- | ---: |
| rally | 90.0（90–90） | 6.33 |
| net | 90.0（90–90） | 6.45 |
| near_down | 89.9（89–90） | 6.77 |
| lean_net | 89.9（89–90） | 7.18 |
| table_graze | 90.0（89–91） | 6.49 |
| floor_down | 90.0（89–91） | 5.44 |
| paddle_near | 90.0（90–90） | 7.12 |

作为同一可复现视角与持拍距离下的参照，[原始运行时汇总](../tests/results/pico-controlled-original-4x-20261104-032907/summary.json)中 rally 为 83.5 FPS、lean_net 48.0 FPS、paddle_near 53.3 FPS。最终候选将所测最重的 GPU p95 从 23.75 ms 降到 7.18 ms；这些是设备采样结果，不是仅凭桌面回归推断。实际的一秒计数有 89/90/91 波动，不能写成每个采样都恰好 90。

[同包比赛生命周期采集](../tests/results/pico-final-match-lifecycle-4x-20261104-035142/device.log)让真实 MatchController 和 AI 推进发球、回合、计分、提示与比赛重开，只用合成玩家击球代替手部追踪输入；运行期间仍为 4× MSAA，详细遥测关闭。180 秒共 181 个有效采样，FPS 89–91、均值 90.0，GPU 平均 5.32 ms、p95 6.32 ms，AppSW 全为 off；AI 得分从 0 推进到 11 后比赛重新开始。该自动负载不验证真人挥拍手感、追踪延迟或漏碰率。

## 回归与验证边界

[Rust 本轮日志](../tests/results/net-modal-workspace-20261104-032443.log)包含 workspace、数值与零分配检查；Criterion 输出位于本地构建结果目录。主机成本不代表头显帧率。Godot 原生与回退均验证接触、形状、回位和显示几何；[渲染回归](../tests/net_render_test.gd)、[材质回归](../tests/material_test.gd)、[合批回归](../tests/cycles_batching_test.gd)及[受光层回归](../tests/dynamic_lighting_test.gd)保护视觉资源与路径。

完整多帧率回归曾出现主机 Jolt job-limit 警告。[合并 stdout/stderr 的复现](../tests/results/runtime-teardown-before-merged-8.log)将它定位到实际 AI 回合期间，不能因汇总日志把 stderr 放在结尾就归因于退出清理；该警告也对应 Godot 已知的固定 2048 job 池问题（[godot#110724](https://github.com/godotengine/godot/issues/110724)）。未保留无法证明有效的清理改动，也不通过过滤警告宣称通过；最终全量矩阵的所有断言均为 0 failures，但严格警告检查仍会把这类上游主机警告记为非零退出，需按原始日志区分，不能写成全绿。

[比赛生命周期配置](../tests/fixtures/performance/pico-match-lifecycle-4x.json)使用真实 MatchController、AI 发球、计分与提示界面，只用合成玩家击球驱动输入；日志包含实际比赛阶段和比分。它仍是自动负载，不验证真人挥拍追踪、触觉、漏碰率或连续佩戴下的全部视角。最终实机记录和安装结果应引用本轮采集目录，不以以上中间候选结果替代。

## 安装与普通启动

最终候选已通过无线 ADB 安装到 `com.miragevr.tt`（versionName 1.0.0）；测试结束后已删除临时 `performance.json`，重新以普通模式启动。当前进程存在，[普通启动画面](../tests/results/pico-final-normal-launch/screen.png)显示游戏菜单，未带性能探针覆盖。正式默认值为 Android/mobile 4× MSAA、原生渲染缩放 1.0、请求 FFR level 1，物理 180 Hz/Jolt 不变。

真人试玩仍是最后一道验收：自动视角对局和合成击球只能证明本轮已覆盖的渲染、比赛状态与 AI 负载，不能替代实际挥拍、佩戴和长时间稳定帧率。若正常试玩再现掉帧，应保留新日志并按本页采集方法比较，而不是回退到固定站立机位结论。
