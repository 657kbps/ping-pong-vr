# 实测乒乓球数据与物理参数说明

本文说明当前默认 [measured-v5.json](../physics_profiles/measured-v5.json) 的来源、换算和使用边界。本轮数据对照、旧版结论更正及复现方法见[验证报告](physics-validation-report-2026-11-04.md)。原始资料放在本地 `reference_data/table_tennis/`，不随仓库提交；其来源清单为该目录下的 `sources.csv`。

## 1. 当前配置与证据边界

| 项目 | 当前实现 | 证据边界 |
| --- | --- | --- |
| 默认 profile | `res://physics_profiles/measured-v5.json` | Rust 是唯一物理后端 |
| 空气动力 | Sony AI `CD(Re, Sp)`、`CM(v, abs(omega))` 二维表 | 低速 CD 用 AIMY 训练组修正；高速 CD、CM 保留文献先验 |
| 台面恢复系数 | 法向撞击速度的分段曲线 | 低速 TT3D 锚点；5–10 m/s 用 PMC 图 1 塑料球回归；更高速未验证 |
| 胶皮恢复系数 | `e = e0 + slope * abs(vn)` | 反胶组测量衍生预设，按官方 test 分割核对 |
| 自旋衰减 | `0.30 s^-1` | 由文献摘要和代表性飞行时间估计，未做独立转速真值拟合 |

[default-v1.json](../physics_profiles/default-v1.json) 保留测量前的玩法参数供对照；[measured-v1.json](../physics_profiles/measured-v1.json) 是本轮低速阻力拟合的 Sony 表基线。生成器单独从 [measured-v4.json](../physics_profiles/measured-v4.json) 保留胶皮与自旋衰减，替换其错误的台面曲线和高速阻力缩放；历史 v2–v4 不作为当前校准完成的证据。

## 2. 空气动力与低速训练拟合

Sony AI 的[比赛轨迹建模论文](https://arxiv.org/abs/2606.28805)提供 `CD(Re, Sp)` 和 `CM(v, |ω|)` 参数。换算使用空气密度 1.225 kg/m³、半径 0.02 m、质量 0.0027 kg：

```text
k = 0.5 * rho * CD * pi*r^2 / m = 0.28507044 * CD   [1/m]
Magnus 加速度乘子 = rho * (4*pi*r^3/3) / m * CM = 0.01520376 * CM
```

v5 的 2.5 / 7.5 m/s CD 行乘以 **0.80**；12.5 / 17.5 m/s 行保留 Sony 值，系数为 **1.00**。0.80 来自 AIMY 训练组的 Huber 网格搜索（0.50–1.50、步长 0.05），没有用 test 位置或 1.8 m 衰减摘要选择参数。低速缩放应用于整行，但 AIMY 等轮速只提供零旋代理，不能据此证明非零 spin-ratio 列也已独立标定。

CD 在速度和各行 spin-ratio 节点间线性插值；末行速度低于 30 m/s 时，用末两行外推到 30 m/s，并把 CD 下限夹为零，之后保持端点。若表本身覆盖到 30 m/s 或更高，超过末行直接保持其端点。CM 在各速度点按线性/二次式求值，再随速度插值；2.0–17.0 m/s 外保持边界值。CM 未经 AIMY 或 TT3D 转速真值验证。

存在 `aero_tables` 时，原生内核使用二维表。[measured-v5.json](../physics_profiles/measured-v5.json) 中的一维 `drag_speed_values` 同步为零旋等效 k，供兼容工具使用。

## 3. 飞行数据的固定分组与评分

[measured_flight.py](../tools/measured_flight.py) 统一拟合与验证的数据准备：

- AIMY 以全部五个 `launch_param` 构成组键；相同发射设置的重复轨迹始终属于同一组。TT3D 以整份 recording 为组，分段后保持原组。
- 分割版本为 `flight-groups-v1`：对 `version:group` 做 SHA-256，前 64 位模 5 为零的组进入 test，其余进入 train。分割是确定性的，数量不要求恰好为 80/20。本轮 AIMY 为 **281 train / 75 test**，TT3D 为 **123 / 33** 段。
- 输入文件哈希、接受样本 ID、组、分割、时长及各项拒绝原因写入拟合报告的 manifest。筛选只依赖观测数据的时长、有限值、时间缺口、前缀跟踪残差和速度突变，不按候选模型残差删样本。
- AIMY 去掉发射起始样本，在球心下降到 Z=0.82 m 的预接触缓冲前截断，并去掉接触前的额外样本。旧 Z=0.775 m 阈值会漏掉球心约 Z=0.78 m 的实际落台。TT3D 排除低高度接触区和时间缺口。
- 每段前 15 个样本只用于二次拟合初始位置/速度；仿真评分仅使用此后的未来样本。指标是 `sqrt(mean(||p_sim - p_obs||^2))`，即每段三维欧氏位置 RMSE，随后统计各段中位数、p90 和最大值。

这些公开数据在此前开发中已被多次查看，因此应称为**可复现的内部留出评估**，不等于新采集的外部验证。等轮速也只是零旋代理。TT3D 没有转速真值，其零旋仿真和去重力后沿速度方向投影的 CD 估计只作诊断，不用于提高高速阻力或校准 CM。

本轮 [v5 Rust 验证](../tests/results/measured-v5-validation.json)与 [Sony 基线 Rust 验证](../tests/results/sony-native-validation.json)在相同固定 AIMY cohort 上对比如下，均调用游戏实际 `integrate_flight` 内核。v5 的 `matches_fitted_cohort=true`，两份报告的 cohort 哈希一致；基线是未缩放的 Sony 表：

| 分割 | 条数 | Sony 基线三维 RMSE 中位数 / p90 | 旧 v4 中位数 / p90 | v5 中位数 / p90 |
| --- | ---: | ---: | ---: | ---: |
| train | 281 | 24.03 / 132.91 mm | 19.23 / 145.36 mm | 19.64 / 139.91 mm |
| test | 75 | 26.02 / 163.69 mm | 18.37 / 175.52 mm | 20.43 / 172.01 mm |

相对 Sony 基线，中位数改善约 21%，但 test p90 变差，最大误差约 360 mm。[同 cohort 的旧 v4 复算](../tests/results/measured-v4-native-validation.json)显示，v5 相对 v4 的中位数略差、p90 略好。v5 的选择依据是 train 上受约束搜索和物理来源纠错，当前模型仍存在明显尾部失败，不能概括为所有轨迹都更准。新指标使用更长的未来窗口和欧氏误差，不能与旧版“8 mm”的短窗口、每坐标 RMSE 混比。

## 4. 球台碰撞与 PMC 更正

[PMC 2017 原论文图 1](https://pmc.ncbi.nlm.nih.gov/articles/PMC5304273/#j_hukin-2017-0004_fig_001) 的法向速度横轴为 **km/h**；塑料球红线为：

```text
e = 1.0002 - 0.0058 * abs(vn_kmh)
  = 1.0002 - 0.02088 * abs(vn_mps)
```

正文中材质标签疑似互换，采用原图红线；论文 28 km/h 入射、23.5 km/h 出射的塑料球扣杀算例也与此式吻合。图示法向速度约 2–11 m/s，不支持旧文档中的“10–30 m/s 高速实测”解释。

| 法向入速 | v5 恢复系数 | 来源或策略 |
| --- | ---: | --- |
| 0 m/s | 0.9000 | 低速锚点 |
| 2 m/s | 0.9200 | TT3D 低速事件锚点 |
| 5 m/s | 0.8958 | PMC 塑料球图线 |
| 7.5 m/s | 0.8436 | PMC 塑料球图线 |
| 10 m/s | 0.7914 | PMC 塑料球图线 |
| >10 m/s | 0.7914 | 保持端点；未验证的运行时策略 |

节点间线性插值，2–5 m/s 是低速锚点与文献区间的连接。摩擦系数保持 μ=0.25；PMC 的摩擦斜率以接触点切向速度为轴，不能映射到法向撞击速度曲线。

TT3D 现有反弹 CSV 的 raw / eval 是数据子集，可能来自相同录制，不称为独立训练/留出实验。本轮 raw 839 次事件 COR RMSE **0.0633**，eval 137 次为 **0.0544**。200 Hz 跟踪提取的碰前/碰后速度有噪声，这只支持低速数量级核对，不能验证高速端点。

## 5. 胶皮、自旋与场景对照

`tt_rackets_bounce` 的官方 train/test 分割用于核对胶皮法向与切向接触。当前预设的线性法向参数和产品切向参数如下；精确值以 [profile](../physics_profiles/measured-v5.json) 为准：

| 预设 | e0 | slope / (m/s) | μ | lateral |
| --- | ---: | ---: | ---: | ---: |
| SOFT | 0.813 | -0.0179 | 0.60 | 0.65 |
| BALANCED | 0.870 | -0.0185 | 0.60 | 0.65 |
| HARD | 0.917 | -0.0217 | 0.60 | 0.65 |

法向参数来自反胶组训练回归；μ=0.60、lateral=0.65 是此前在官方 train 上获得的简化接触模型有效参数，由 v5 接触源保留，本轮飞行拟合不重新选择它们。法向轴自旋保持率 `spin_damping=0.805` 来自 Sony 先验。本轮官方 test 的 R01/R02/R03/R04/R09 COR RMSE 为 **0.0242 / 0.0243 / 0.0354 / 0.0312 / 0.0257**，总体 contact score 为 **0.1896**。归一化分数把速度残差除以 2 m/s、角速度残差除以 80 rad/s，不是百分比误差。

飞行自旋衰减 `0.30 s^-1` 是用 2002 ISBS 约 1.8 m 后损失 3–4% 及代表性飞行时间估计。该摘要没有与当前仿真匹配的完整初始条件，不能唯一识别阻力或自旋衰减。v5 在 20 m/s、100 rps、1.8 m 的指定场景中速度损失约 **19.70%**、转速损失 **2.98%**；保留这一差异，不再为了对齐“29%”而上调高速 CD。

## 6. 重建与验证

本地需要原始数据、NumPy 和 h5py；`.tools/pylibs` 是可选的本地依赖目录，已在 Python 环境安装依赖时可省略 `PYTHONPATH`。所有输出均放在被忽略的 `tests/results/`，不要入库。

```sh
CARGO_HOME="$PWD/.cargo-cache" cargo build --locked --manifest-path rust/Cargo.toml \
  -p pingpong-calibrate --release

# 使用 Sony 表气动基线和独立接触源重建候选，不覆盖默认 profile。
PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py \
  --profile physics_profiles/measured-v1.json \
  --contact-profile physics_profiles/measured-v4.json \
  --output tests/results/measured-v5-fit.json \
  --apply-output-profile tests/results/measured-v5-candidate.json \
  --profile-id measured-v5

# 调用实际 Rust 飞行内核；缺少飞行数据或依赖时要求失败。
PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py \
  --profile physics_profiles/measured-v5.json \
  --output tests/results/measured-v5-validation.json \
  --native-cli rust/target/release/physics-calibrate --require-data

# 数据准备、分组、防泄漏、评分及 PMC 单位回归。
NATIVE_PHYSICS_CLI="$PWD/rust/target/release/physics-calibrate" \
  PYTHONPATH=.tools/pylibs python3 -m unittest discover -s tests -p measured_calibration_test.py

CARGO_HOME="$PWD/.cargo-cache" cargo run --locked --manifest-path rust/Cargo.toml \
  -p pingpong-calibrate -- validate --profile physics_profiles/measured-v5.json
```

完整构建、Godot 调度与性能采集命令见[验证报告](physics-validation-report-2026-11-04.md)和[原生物理说明](native-physics.md)。程序断言通过只说明实现和预期一致，不替代真实球轨迹、转速与头显手感验收。当前不沿用旧 v4 的通过数量或性能值作为 v5 结果；本轮执行状态和耗时以实际日志为准。
