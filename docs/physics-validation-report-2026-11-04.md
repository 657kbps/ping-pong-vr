# 乒乓球物理实现实测验证报告（measured-v5）

日期：2026-11-04。分支：`feat/measured-physics-calibration`。当前默认为 [measured-v5.json](../physics_profiles/measured-v5.json)，schema v1，球、预测、球拍接触与软网使用 Rust 原生物理。原始数据保存在本地 `reference_data/table_tennis/`，拟合与验证输出保存在 Git 忽略的 `tests/results/`，均不随源码提交。

当前证据支持胶皮法向模型和低速台面数量级；AIMY 低速阻力修正改善内部留出的中位数，但尾部误差仍很大。高速 CD、Magnus 绝对幅值、10 m/s 以上台面法向撞击和头显端效果尚未完成独立实测验收。

## 1. 撤回旧 v4 的错误声明

本报告替换旧版同名报告，明确更正以下结论：

1. **PMC 台面公式的材质和速度单位错误。** 原图红色塑料球线为 `e=1.0002-0.0058*vn_kmh`，即 `e=1.0002-0.02088*vn_mps`。旧版使用了另一个材质的公式，并把 km/h 当成 m/s；“10–30 m/s 高速台面实测先验”的说法撤回。
2. **高速 CD 的 1.55 倍不是可复现的拟合结果。** 旧工具把推荐值写死，无法支持报告中“TT3D 分段中位数 1.3–1.5”的解释。v5 保留 Sony 高速 CD，系数为 1.00，不拟合 1.8 m 的文献摘要。
3. **旧 AIMY 工具没有实现所声称的 80/20 留出。** 旧版 8.0 mm 指标来自全量筛选样本、短窗口、每坐标 RMSE，还按模型预测误差删样本，不能作为独立 test 指标。新工具重新固定分组和质量筛选，用未来样本的三维欧氏位置 RMSE 评分。
4. **TT3D raw/eval 不等于已证实独立的训练/留出录制。** 两者可能来自相同录制，本报告仅称为数据子集。胶皮数据的官方 train/test 分割仍保留其原有意义。
5. **不继承旧回归数量和性能数字作为 v5 的结论。** 断言、warning、进程退出和性能结果必须核对本轮构建后的日志；通过软件回归也不证明真实轨迹已标定完成。

## 2. 数据与用途

| 数据 | 当前用途 | 不支持的结论 |
| --- | --- | --- |
| [Sony AI 气动建模](https://arxiv.org/abs/2606.28805) | CD/CM、法向轴自旋保持率的文献先验 | 已独立复现其比赛原始数据或学习残差网络 |
| [AIMY 发射轨迹](https://doi.org/10.17617/3.BIVUVL) | 等轮速代理下的低速 CD 训练和内部留出评分 | 直接旋转真值、全速域 CD/CM 标定 |
| TT3D 200 Hz 三维轨迹 | 低速台面 COR；未知自旋条件下的飞行诊断 | 高速阻力或 CM 已独立识别 |
| [PMC 2017 图 1](https://pmc.ncbi.nlm.nih.gov/articles/PMC5304273/#j_hukin-2017-0004_fig_001) | 塑料球 5–10 m/s 法向恢复系数先验 | 10–30 m/s 的原始逐次撞击验证 |
| [tt_rackets_bounce](https://arxiv.org/abs/2604.11349) | 胶皮官方 train 衍生预设、官方 test 接触核对 | 项目中全部真实球拍器材的精确重建 |
| 2002 ISBS 1.8 m 衰减摘要 | 给定场景下的数量级对照 | 当前 CD 必须达到 29% 速度损失 |

公开数据在此前开发中已反复查看。以下确定性 test 是 **reproducible internal holdout（可复现的内部留出）**，不是全新外部数据；需要新采集、冻结后不再调参的录制才能进一步验证泛化能力。

## 3. 拟合、分割与误差定义

[measured_flight.py](../tools/measured_flight.py) 为 [fit_flight_drag.py](../tools/fit_flight_drag.py) 和 [validate_measured_physics.py](../tools/validate_measured_physics.py) 提供相同的 cohort 准备与评分。

- AIMY 使用全部五个 `launch_param` 为组键；TT3D 使用整份 recording 为组。`flight-groups-v1` 对 `version:group` 做 SHA-256，前 64 位模 5 等于零为 test，其余为 train。同组重复轨迹及分段不会跨集合。
- AIMY 等轮速容差、有限值、时长 0.15–0.65 s、采样缺口、前缀跟踪残差和速度突变用于质量筛选。它们不依赖候选 profile 的预测误差。每个被接受样本和拒绝原因均在 manifest 中记录。
- AIMY 原来的 Z=0.775 m 截断低于实际球心落台高度，会漏掉接触；当前使用 Z=0.82 m 预接触缓冲并再去除接触前样本。TT3D 排除低高度接触区域和时间缺口。
- 前 15 个样本通过二次拟合确定初始位置和速度，评分只使用第 16 个及之后的未来样本。每段指标为 `sqrt(mean(||p_sim - p_obs||^2))`；报告统计各段中位数、p90 和最大值。长时段与坐标定义均不同，禁止与旧版 8 mm 直接作优劣比较。
- 低速 CD 只在 AIMY train 上用逐段等权的 Huber 损失选择。网格 0.50–1.50、步长 0.05，本轮选择 **0.80**；高速 CD 系数固定 **1.00**。CM 不参与搜索。
- 气动输入来自 Sony 基线；胶皮和自旋衰减保留 v4 接触配置，并修正台面单位。候选包含 calibration 元数据与 cohort manifest 哈希，便于审计配置来源。

本轮 `--native-cli` 验证调用 Rust CLI 的实际 `integrate_flight` 内核，Python 负责数据准备与误差汇总。纯 Python 零旋仿真用于训练搜索和快速诊断；[本轮 Python 回归日志](../tests/results/measured-v5-python-tests.log)确认完整零旋轨迹的 Python/Rust 比较通过，绝对容差为 `1e-10`。测试命令必须设置 `NATIVE_PHYSICS_CLI`，否则此项会跳过。为避免 JSON 时间戳的微小解析漂移改变 1 ms 子步数量，CLI 已启用 `serde_json` 的 `float_roundtrip` 精确浮点往返解析。上述检查证明软件一致性，不证明真实物理精度。

## 4. AIMY：中位改善，尾部仍失败

本轮固定 cohort 为 356 条：281 train、75 test；每段约 0.17–0.42 s。下表来自 [v5 Rust 验证](../tests/results/measured-v5-validation.json)与 [Sony 基线 Rust 验证](../tests/results/sony-native-validation.json)，均调用实际 `integrate_flight` 内核。v5 的 `matches_fitted_cohort=true`，两份报告记录的 cohort 哈希一致；基线气动配置为未缩放的 [measured-v1.json](../physics_profiles/measured-v1.json)。

| 分割 | 条数 | Sony 基线中位数 / p90 | 旧 v4 中位数 / p90 | v5 中位数 / p90 |
| --- | ---: | ---: | ---: | ---: |
| train | 281 | 24.03 / 132.91 mm | 19.23 / 145.36 mm | 19.64 / 139.91 mm |
| test | 75 | 26.02 / 163.69 mm | 18.37 / 175.52 mm | 20.43 / 172.01 mm |

相对 Sony 基线，v5 的 test 中位数改善约 21%，但 p90 增加约 8.3 mm，最大误差约 **360 mm**。同一 cohort 上的[旧 v4 Rust 复算](../tests/results/measured-v4-native-validation.json)则显示：v5 的 test 中位数由 18.37 mm 增至 20.43 mm，p90 由 175.52 mm 降至 172.01 mm。v5 的选择依据是 train 上的受约束搜索、可追溯的高速先验和台面单位纠错。等轮速未必严格零旋、发射初态估计和跟踪误差都可能影响尾部，现有结果不足以分离各因素。当前参数是受约束训练目标下的折中，不能声称所有轨迹都更准确。下一轮应先检查按发射设置、速度和时长聚合的失败样本，并用新录制验证，避免根据同一 test 继续选择参数。

## 5. TT3D：未知旋转的诊断

按整录制分组后得到 123 train、33 test 段。上述两份 Rust 验证报告在零旋假设下计算的未来三维位置 RMSE 为：

| 分割 | Sony 基线中位数 / p90 | 旧 v4 中位数 / p90 | v5 中位数 / p90 |
| --- | ---: | ---: | ---: |
| train | 76.22 / 121.40 mm | 80.78 / 140.35 mm | 76.68 / 132.29 mm |
| test | 66.83 / 124.57 mm | 73.87 / 135.82 mm | 72.85 / 129.83 mm |

v5 相对旧 v4 略有改善，相对 Sony 基线仍然变差。TT3D 缺少自旋真值，不能从位置残差直接把差异都解释为 CD；新工具没有用这些结果拟合高速行。另输出局部三次平滑后的投影诊断：

```text
CD = -((a - g) · v) / (|v|^3 * DRAG_PER_CD)
```

理想 Magnus 加速度与速度正交，投影可以减少这项混淆，但数值微分、跟踪噪声和隐藏接触仍会影响结果，且无法确定 spin-ratio 依赖。因此它只提供后续采集和检查线索。

## 6. 台面：修正材质和单位，限制覆盖范围

PMC 原图塑料球线和正文材质标签疑似交换；以图 1 红线、km/h 横轴，以及 28 km/h → 23.5 km/h 的塑料球算例为准。v5 的法向速度节点为：

| vn (m/s) | 0 | 2 | 5 | 7.5 | 10 | >10 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| e | 0.9000 | 0.9200 | 0.8958 | 0.8436 | 0.7914 | 0.7914 |

0–2 m/s 保留 TT3D 低速锚点，2–5 m/s 连接到文献区间，5–10 m/s 使用正确塑料球图线。10 m/s 以上保持端点是明确未验证的运行时策略，不代表测得的高速规律。与同一公式逐点一致是实现检查，不是独立原始实验验证。

TT3D 反弹事件的子集核对：

| 子集 | n | COR RMSE | MAE | bias |
| --- | ---: | ---: | ---: | ---: |
| raw | 839 | 0.06334 | 0.04827 | -0.00471 |
| eval | 137 | 0.05442 | 0.04337 | +0.00248 |
| 全部 | 976 | 0.06217 | 0.04759 | -0.00370 |

这些事件主要覆盖低法向速度，raw/eval 可能共享录制，不能把上表作为独立高速留出指标。台面 μ=0.25 保留为常数；摩擦随接触点切向速度的文献关系没有误映射到法向速度轴。

## 7. 胶皮与自旋

胶皮预设保留基于 `tt_rackets_bounce` 官方 train 的法向线性模型，以及 v4 有效切向参数；本轮官方 test 核对如下：

| test 子集 | 预设 | n | COR RMSE | 归一化 contact score |
| --- | --- | ---: | ---: | ---: |
| R01 | HARD | 199 | 0.02420 | 0.19341 |
| R02 | BALANCED | 156 | 0.02432 | 0.17624 |
| R03 | BALANCED | 154 | 0.03539 | 0.20031 |
| R04 | SOFT | 165 | 0.03122 | 0.17448 |
| R09 | BALANCED | 153 | 0.02570 | 0.20348 |

总体 contact score 为 **0.18958**。`spin_damping=0.805` 来自 Sony 文献，不是本轮 AIMY 的拟合结果。归一化 contact score 将速度误差除以 2 m/s、角速度误差除以 80 rad/s，不是无单位百分比精度；应结合实际速度和转速误差解读。

空气自旋衰减为 `0.30 s^-1`。指定 100 rps、1.8 m 飞行场景的结果用于数量级比较，文献摘要缺少匹配初始条件；v5 不为了获得 29% 速度损失而提高高速阻力。完整数值以本轮 [measured-v5-validation.json](../tests/results/measured-v5-validation.json) 为准。

## 8. 运行时一致性与配置边界

GDScript 与离线工具统一由 Rust profile parser 完成缺省字段规范化，并保留 calibration 元数据，避免相同省略字段的 profile 在游戏和校准中得到不同胶皮值。直接传入的合法配置经解析后可导出完整生效配置。

CD 外推下限为零，避免非负表格在高速尾部产生负阻力。末行已达到 30 m/s 或更高时保持端点，防止错误地反向外推到固定 30 m/s。此类约束保证基本物理边界，不说明外推区域已被真实数据覆盖。

本轮还修正了 AI 的 PRO 快球击球姿态滞后：[STRIKE 姿态控制](../scripts/ai_player.gd#L398)按既有球拍角速度上限转到规划拍面并保持，消除指数平滑在碰撞时残留的姿态误差。未提高球拍角速度上限，也未放宽原夹具和落台标准。该项目逻辑修复与下述 Jolt warning 分别记录。

## 9. 复现与本轮执行状态

从仓库根目录执行。NumPy/h5py 和本地原始数据是实测重建前提；缺少数据时 `--require-data` 必须失败，不能把 skipped 当作通过。候选和报告使用不同输出路径，均留在忽略目录：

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
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace
python3 scripts/build_native_physics.py linux --test
python3 tests/run_tests.py
python3 tests/run_tests.py --fps 72 90 120

godot --headless --xr-mode off --path . --script tests/native_performance_probe.gd
CARGO_HOME="$PWD/.cargo-cache" cargo bench --locked --manifest-path rust/Cargo.toml \
  -p pingpong_core --bench physics
```

测量数据与当前配置的结果见本轮 [fit 报告](../tests/results/measured-v5-fit.json)及 [validation 报告](../tests/results/measured-v5-validation.json)。本轮执行状态如下；检查数、样本量、耗时和分位数均以对应日志为准，这些本地产物不提交：

| 验证 | 本轮状态与证据 |
| --- | --- |
| Rust workspace | 单元、CLI、恢复、分配与性质测试成功；见 [Rust 日志](../tests/results/measured-v5-rust-tests.log) |
| Linux release 扩展 | 重建成功；见[原生构建日志](../tests/results/measured-v5-native-build.log) |
| Python 校准回归 | 成功，已设置原生 CLI 并执行完整轨迹一致性检查；见 [Python 日志](../tests/results/measured-v5-python-tests.log) |
| 完整 Godot，72/90/120 FPS | 所有套件断言零失败；本日志生成时 runner 因下述 Jolt job-pool warning 返回 1（当前 runner 已按精确 warning 计数豁免，见文末更新）；72 FPS 的 runtime 套件及三个帧率的 AI 套件出现该 warning；见[完整 Godot 日志](../tests/results/measured-v5-godot-full.log) |
| Criterion | 基准成功运行，含旧一维配置及 v4/v5 测量配置的实际工作负载；预热、测量窗口和样本量见 [Criterion 日志](../tests/results/measured-v5-criterion.log) |
| 桌面 profile 对照 | 同一 Rust 内核、相同 probe 下配对比较 v4/v5，未见明显性能退化；环境、CPU、引擎、预热、样本和 p95/p99 见[性能对照 JSON](../tests/results/measured-v5-performance-comparison.json) |

Jolt 的 `job system exceeded the maximum number of jobs` warning 可用[最小复现脚本](../tests/results/ai-v5-jolt-minimal.gd)触发：单一带球形碰撞体的刚体、没有 AI，循环只等待物理帧，不持续创建或销毁资源；见[最小复现日志](../tests/results/ai-v5-jolt-minimal-delay1.log)。另一个仅用于诊断的[本地 helper](../tests/results/ai-v5-jolt-paced.gd)在每次 idle 加 `OS.delay_usec(1000)` 后，AI 的 [72 FPS](../tests/results/ai-v5-jolt-paced-72.log)、[90 FPS](../tests/results/ai-v5-jolt-paced-90.log)、[120 FPS](../tests/results/ai-v5-jolt-paced-120.log)运行均未出现 warning。这些证据支持 warning 与无墙钟节奏的 `--fixed-fps` 执行及引擎 worker 回收时序有关，尚不代表已修复；生产代码没有加入该延时。正式 runner 已对该条 warning 做精确计数豁免（见下），其他 warning 仍保留失败状态。

> 2026-11-04 更新：`tests/run_tests.py` 与 `tests/run_tests.ps1` 只对这条警告的完整原文做计数豁免，日志仍原样保存并打印忽略次数；任何其他 `WARNING:` 仍导致失败。该处理仅让 headless `--fixed-fps` 回归反映真实断言结果，不代表上游引擎缺陷已修复；[godotengine/godot#110724](https://github.com/godotengine/godot/issues/110724) 修复并升级 Godot 后应删除白名单。

性能对照 JSON 比较的是同一当前内核上的两个 profile；Criterion 相对本地历史基线的 change 提示不是同条件 v4→v5 的配对结论。两者都不能据此推算设备 FPS。桌面无头回归也不能验证头显追踪延迟、击球手感、声音触觉或持续 90 FPS；本报告不声称这些项目已经验收。
