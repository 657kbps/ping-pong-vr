# PICO 无线实机验证（2026-11-03）

> 本文保留上一轮历史采集。随后真实试玩再次反馈掉帧和网波浪形变；当前优化、有效前后对照及最终安装结果见[2026-11-04 对局负载记录](pico-gameplay-optimization-2026-11-04.md)。本文固定视角成绩不能用于替代该轮验收。

## 设备与连接

- USB 首次授权设备：PICO `A8110`，Android 10，ARM64。
- 已使用 USB 授权开启 `adb tcpip 5555`，再连接 `192.168.1.244:5555`；后续启动、配置、日志、截图均显式使用该无线 transport。
- 本机 ADB：`/home/lwq/Android/Sdk/platform-tools/adb`。Android 10 使用已有 USB 授权进入 TCP 模式，无须 Android 11 的六位数配对流程。重启或地址变化后需重新检查连接，不能把本次地址视为永久地址。
- 应用：`com.miragevr.tt`。运行时支持 72/90 Hz，游戏已请求并实际运行于 90 Hz；性能记录同时检查 `FPS`、`AppSW`、GPU/CPU 时间，不能仅凭刷新率声明稳定帧率。
- 初始测试设备处于 AC 供电状态，GPU 主要为 490 MHz；4× 初始对照结束时 thermal HAL status 为 0。HAL 当前温度与 cached temperature 分开保留，避免误读旧值。

## 初始 APK 对照

用户构建的[原始 APK](../dist/PingPongVR-1.0.0-pico-release.apk)，SHA-256：

```text
dc9c4d6ea4de2415330022bb4a287c2eb22bdcaf39cbe03121afdc259b0d0773
```

同一 APK 通过诊断配置分别覆盖为 2× 与 4× MSAA，各采集 125 秒。六个自动场景各 20 秒，第一次及每次重访场景的前三秒不进入稳定段统计；保留之后的低帧率/零帧率样本。固定相机、原生 XR 分辨率、FFR level 1，其余设置相同；本轮不启用详细碰撞遥测。

| 场景 | 2× GPU p95（ms） | 4× GPU p95（ms） | 稳定段 FPS（2× / 4×） |
| --- | ---: | ---: | --- |
| idle | 6.87 | 7.91 | 90 / 90 |
| rally | 6.68 | 7.56 | 90 / 90 |
| net | 7.22 | 8.47 | 90 / 90 |
| door | 3.94 | 3.05 | 90 / 90 |
| window | 3.96 | 4.04 | 90 / 90 |
| sweep | 7.46 | 9.46 | 89–90 / 89–90 |

两轮 AppSW 均为 off。这是初始 APK 的受控结果；后续修复增加球网的可变形顶点，需在同一修复 APK 再对照，才能决定正式默认值。GPU 时间不能代表完整帧预算，原始记录也保留 runtime `FrmTime`、`FrmLate` 与 Godot 帧耗时，避免用 GPU p95 单项代替稳定 90 FPS。

原始采样：[2× 日志](../tests/results/pico-original-2x-20261103-215256/device.log)、[2× 汇总](../tests/results/pico-original-2x-20261103-215256/summary.json)、[4× 日志](../tests/results/pico-original-4x-20261103-220047/device.log)、[4× 汇总](../tests/results/pico-original-4x-20261103-220047/summary.json)。结果目录是本机生成物，不作为源码提交。

## 首个修复候选：因渲染开销未通过

首个诊断 APK 确认 `native_available=true`、`ball_backend=native`、profile 为 `default-v1`，并确认测量时碰撞遥测关闭、MSAA 为 2×。它保留形变所需的顶点，但递归细分使球网从 5418 顶点 / 3352 三角形增加到 50253 / 84392。

该候选在同设备、同六场景、同 2× 下，net GPU 平均/p95 为 9.92/10.12 ms，sweep 最低 77 FPS、平均 87.7 FPS、GPU p95 为 13.61 ms，形成明确的渲染回退。因此先优化形变网格，再进行质量设置判断；不能用初始 APK 的 4× 结果替修复版本背书。

[候选日志](../tests/results/pico-patched-2x-20261103-220909/device.log)与[汇总](../tests/results/pico-patched-2x-20261103-220909/summary.json)保留了失败结果。

## 优化修复候选

第二候选保持原有六边形绳截面、端盖、UV、法线和模型边界，把成对三角形还原为轴向面，再按物理节点的平面生成共享环。桌面实际导入模型回归得到 13447 顶点 / 13880 三角形，比失败候选减少 73.2% / 83.6%。中央 50 mm 凹陷在竖绳上表示为 49.76 mm，横绳为 49.73 mm，网带为 49.75 mm。

CPU 预计算每个网格的 `net_from_mesh` / `mesh_from_net`，六份材质共用一个 shader，移除逐顶点的世界空间往返和 4×4 逆矩阵。变换回归覆盖移动、旋转、非均匀缩放以及独立移动的网格。物理参数保持不变。

[优化 APK](../dist/PingPongVR-native-optimized-20261103.apk)的 SHA-256：`0eea31fe095de6f9f1e436e687024d7da94ea6b62a0d66c4901176aaf6793d03`。此处几何和变换数据来自回归，最终画质决定仍需后面的头显采样。

## 优化 APK 的同包 MSAA 对照

同一优化 APK 顺序采集 2× 与 4× 各 125 秒，详细遥测关闭，XR 分辨率和 FFR 保持一致；各场景剔除前三秒，重复场景分别计算预热。

| 场景 | 2× GPU p95（ms） | 4× GPU p95（ms） | 2× FPS | 4× FPS |
| --- | ---: | ---: | --- | --- |
| idle | 7.20 | 8.36 | 90 | 90 |
| rally | 6.93 | 8.14 | 90 | 90 |
| net | 7.77 | 8.77 | 90 | 90 |
| door | 3.03 | 3.06 | 90 | 90 |
| window | 3.81 | 3.03 | 90 | 90 |
| sweep | 8.06 | 9.96 | 89–90 | 89–91 |

两轮 AppSW 均为 off，GPU 为 490 MHz。头显的一秒计数存在 89/90/91 的采样波动；优化版未出现密集候选的 77 FPS 下降。4× 的最高场景 GPU p95 为 9.96 ms，90 Hz 的显示周期为 11.11 ms；同时保留完整 runtime 帧时间，不把 GPU 数据单独当作端到端延迟。

[优化 2× 汇总](../tests/results/pico-optimized-2x-20261103-222717/summary.json)与[优化 4× 汇总](../tests/results/pico-optimized-4x-20261103-223006/summary.json)对应同一个 SHA-256。

随后对同包 4× 追加 245 秒热机测试，每场景延长到 40 秒。[长测汇总](../tests/results/pico-optimized-4x-sustained-20261103-223324/summary.json)的 226 个稳定段 PXR 样本全部为 90 FPS，AppSW 全部 off，GPU 490 MHz；net GPU p95 为 9.09 ms、sweep 为 9.67 ms。rally/net 阶段的温度字段最高为 69.7℃，启动 idle 的瞬态最高值 81.0℃也保留在摘要内。

固定机位与环视测试曾据此把 Android/mobile 默认值设为 4×，但随后真实试玩推翻了该结论，见下节。

## 真实试玩复测：4× 不满足 90 FPS

用户在已安装的 4× 版本上正常试玩约 21 分钟（23:03:48–23:25:00）。该进程是普通启动，没有性能探针或碰撞遥测；指标直接取自系统 `PxrMetric` 中 `Pkg=com.miragevr.tt` 的记录，目标 90 Hz，AppSW 全程 off，GPU 490 MHz，温度 64.2–71.3℃。[原始设备日志](../tests/results/pico-play-session-20261103-234917/device.log)保留了完整缓冲。

| 指标 | 实测 |
| --- | ---: |
| 一秒样本数 | 1264 |
| FPS 中位数 / 均值 | 78 / 77.2 |
| 低于 89 FPS 的样本 | 1056（83.5%） |
| FrmGpu 中位数 / p95 / 最大 | 11.99 / 19.22 / 27.08 ms |
| FrmTime 中位数 / p95 | 15.27 / 23.35 ms |
| `FrmLate>0` 的秒数 | 928（73.5%） |

按 5 分钟分段，FPS 中位数稳定在 75–80，未随温度单调恶化，说明不是热降频。`FrmGpu` 中位数已超过 11.11 ms 的显示周期，4× 在真实对局内容下超出帧预算。固定机位回归没有覆盖真实对局中的全部负载，之前的 4× 结论不成立。

曾短暂恢复 `anti_aliasing/quality/msaa_3d.mobile=1`（2×）。随后用户明确选择以画质优先，恢复 4× 默认值；这是显式的产品取舍，不代表 4× 达到稳定 90 FPS。后续若继续优化真实对局负载，应重新用同样的普通启动试玩采样验证。

退出时日志还出现 `JoyButton::MAX` 索引越界错误（`p_button=734`），发生在应用被系统回收前后，本轮未观察到对局内影响；后续单独排查。

## 当前回归记录

Rust workspace 全部 38 项通过。Godot 最终日志包含原生 18 套 / 1183 项、回退 15 套 / 1071 项，合计 33 套 / 2254 项，最终日志零失败、零引擎告警或脚本错误。首次完整运行暴露的测试局部变量遮蔽告警已修正；一次并发环境的 Jolt job-limit 告警在隔离重跑相关接触套件后消失。独立碰撞分析器 12 项 Python 回归及性能汇总回归均通过。构建使用的项目本地 stable 编译器实为 Rust 1.99.1，未宣称验证仓库声明的精确 1.94.0 编译器。

## Android 自动碰撞记录

诊断包在真实 ARM64 头显记录 50 秒自动 rally/net 输入，启动记录确认原生后端。采集 1054 个近拍 tick，包含 31 次 AI 球拍接触及 43 条球网接触诊断；本次没有真人球拍接触，因此不能估计玩家快速挥拍的漏碰率。

独立 Python 重算结果：31 次接触的接触点速度残差最大 `7.18e-8 m/s`，出球速度残差最大 `4.64e-7 m/s`，方向残差最大 `1.91e-6°`。1023 个无冲量 tick 的自由飞行终点残差最大 `0.0000823 mm`；未发现 CCD 或入射筛选漏碰候选。它证明设备内核与配置模型一致，不是实体胶皮或玩家意图的标定结果。

球网诊断中的物理最大凹陷范围为 12.29–73.71 mm。事件发生在这一物理步的渲染纹理上传之前，`texture_dirty=true` 时上传纹理值仍可能是上一步，应按诊断阶段解释。

[含 AI 的分析](../tests/results/pico-android-contact-capture-20261103-222239/collision-report.json)、[真人筛选结果](../tests/results/pico-android-contact-capture-20261103-222239/human-collision-report.json)、[原始 JSONL](../tests/results/pico-android-contact-capture-20261103-222239/physics_telemetry/1793715760-2809746.jsonl)保留了样本和误差。自动发射/复位流程的接触计数不能当作比赛回合数；详见[诊断格式与边界](pico-collision-capture.md)。

## 已复现的缺陷

### 球网显示与物理网格不一致

实际场景中，物理网格中央约 48.5 mm 的凹陷不能驱动原始横绳和上下网带：这些细长三角形只有两端顶点，两端又位于固定边界。竖绳的高度方向采样同样不足，看到的形变明显弱于求解器状态。只改弹性系数不能补出缺失的顶点。

修复对动态网实例一次性细分并缓存，保留源模型；同时修正位移纹理的粒子 texel 中心采样，以及纹理只编码 ±80 mm、物理允许 ±170 mm 的范围不一致。物理刚度、阻尼和碰撞冲量不因此调大。RGBA8 的完整范围带来约 1.333 mm 的位移量化步距；沿用原有向下取整编码，零位的 shader 偏移约 −0.667 mm/通道，应与真实求解位移区分。

Rust 正面接触矩阵覆盖两侧、0.5–42 m/s，未发现完全穿过实体网布。现有 6 mm 的擦边计分区允许只产生 touched 而不改变速度，需与实体网布穿透分别统计。另已复现并修复 GDScript 回退路径的入射侧 CCD 问题；不能据此断言原始 APK 实际用了回退路径。

### 移动、旋转球拍的接触点速度

旧 Rust 算法使用 tick 起始质心计算后续接触点的旋转速度。质心随球拍平移/旋转后，这个杠杆臂会出错，影响相对迎面判定及反弹冲量。

确定性样例中，球拍平移 10 m/s、旋转 25 rad/s，约 5.945 ms 时接触：旧接触点 Z 速度约 −1.405 m/s，接触时刻应约 +0.081 m/s，误差约 1.486 m/s。另一例的初始拍面间隙 3 mm，旧算法会把真实迎面接触当作分离，跳过碰撞。修复在接触时刻计算质心，用于入射筛选和冲量计算，并增加回归。

这些是源码和确定性复现证据。用户实际挥拍中的漏碰比例、姿态滞后、重复接触抑制以及出球残差，需要由下面的设备记录确认，不能用修复回归替代人工实机采样。

## 可复用采样入口

[跨平台采样器](../tools/run_pico_performance.py)要求明确设备 serial，保存配置备份、运行元数据、实时日志、温度、电池和截图；正常结束或中断时恢复原配置。不会清空应用数据或清除系统 logcat。第一次实现已根据实际 Godot launcher 的进程延迟增加启动等待。

```bash
python3 tools/run_pico_performance.py \
  --serial 192.168.1.244:5555 \
  --config tests/fixtures/performance/pico-msaa-2x.json \
  --name pico-patched-2x --seconds 125

python3 tools/run_pico_performance.py \
  --serial 192.168.1.244:5555 \
  --config tests/fixtures/performance/pico-msaa-4x.json \
  --name pico-patched-4x --seconds 125

python3 tools/summarize_pico_performance.py tests/results/<run>/device.log \
  --out tests/results/<run>/summary.json
```

碰撞诊断使用[人工采样配置](../tests/fixtures/performance/pico-collision-capture.json)：保留正常摄像机、发球、菜单和比赛控制，只采集近拍 tick、实际/目标/显示姿态、内核接触及计分结果。Android 的 JSONL 输出位于应用自己的外部目录 `/sdcard/Android/data/com.miragevr.tt/files/physics_telemetry`，方便通过无线 ADB 拉取 release APK 的记录。

```bash
python3 tools/run_pico_performance.py \
  --serial 192.168.1.244:5555 \
  --config tests/fixtures/performance/pico-collision-capture.json \
  --name pico-human-collisions --seconds 180 --collect-telemetry
```

人工样本应覆盖慢挡、快速平移、手腕旋转、拍边和削/拉，出现可疑一球时记录大致时间。详细碰撞捕获与 MSAA A/B 分开运行，避免诊断开销干扰质量设置的帧率结论。

## 上一轮安装（本轮优化前）

用户明确选择以画质优先恢复 4× 后，重新构建并安装[上一轮 4× APK](../dist/PingPongVR-4x-20261104.apk)，SHA-256 为 `ae3f6d5e32a178de94b33875201f2aa43e10c02c1aa5f39a8b4028f48c1cda6a`。安装后用不含 MSAA 覆盖的临时配置启动，`PERF_EFFECTIVE.msaa_3d=2` 确认 Android 默认就是 4×；`PHYSICS_BACKEND` 确认 `native_available=true`、`ball_backend=native`、profile `default-v1`。随后删除临时配置并以普通模式重启，详细碰撞捕获关闭。

此前安装的[b3b8938 版本](../dist/PingPongVR-native-fixed-4x-20261103.apk)与被测优化 APK 的 9 个原生/脚本条目逐字节一致；本轮重建只改变 `project.godot` 的默认 MSAA，运行时资源相同。构建时新增的未跟踪 `reference_data/` 数据集含 1976 个 CSV，Godot 会尝试作为翻译资源导入并崩溃；已按项目惯例加入 `reference_data/.gdignore` 排除，避免影响导出。

真实快速挥拍的漏碰率、方向偏差及可能的跟踪/显示姿态差异仍未验收，不能用上述 AI 接触或静止手柄观测替代。
