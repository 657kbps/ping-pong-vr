# 乒乓球物理实现实测验证报告

- 日期：2026-11-04
- 分支：`feat/measured-physics-calibration`
- 当前工作树：`measured-v4`（见本分支最新提交）
- 运行时 profile：`physics_profiles/measured-v4.json`（schema v1）
- 物理后端：Rust GDExtension（`PingPongPhysics` + `RustBallKernel` + `RustSoftNet`），无 GDScript 回退
- 参考数据目录：`reference_data/table_tennis/`（本地忽略，约 350 MB）
- 自动验证报告：`tests/results/measured-physics-validation.json`（由 [validate_measured_physics.py](../tools/validate_measured_physics.py) 生成）

> 结论先行：这是一份 **“测量锚定 + 留出集核对”** 报告，不是经过独立设备复现的最终数字孪生。胶皮法向 COR 和台面低速 COR 的拟合质量较好；空气阻力低速段已用 AIMY 修正，高速度段已用 TT3D 完整飞行段校正并把 1.8 m 速度衰减对齐到参考；高速段与 JSTAGE 实验仍存在冲突，Magnus 绝对幅值仍缺少独立真值。

## 1. 验证范围

本报告验证当前 Rust 原生物理在以下九个方面的实现：

1. 球和球台的固定几何/质量参数
2. 空气阻力 `CD(Re, SpinRatio)`
3. Magnus 力 `CM(v, |omega|)`
4. 球台法向恢复系数 `e`
5. 球台摩擦系数 `mu`
6. 胶皮法向恢复系数
7. 胶皮切向响应 / 自旋阻尼
8. 自旋衰减
9. 端到端飞行和 AI 行为回归

不验证：

- OpenXR 追踪延迟、头显端手感、音频和触觉主观效果
- PICO 真机的持续帧率
- 未公开的 Sony AI residual neural network 或原始 277 场比赛轨迹

## 2. 数据清单与证据等级

| 数据 | 类型 | 本地位置/来源 | 本报告用途 |
| --- | --- | --- | --- |
| Sony AI 职业比赛拟合 | B：大样本拟合 | [arXiv:2606.28805](https://arxiv.org/abs/2606.28805)，`measurements/05–08` | `CD(Re,Sp)`、`CM(v,ω)`、球拍 `es` 先验 |
| JSTAGE 2016 风洞/飞行实验 | A：直接测量 | `measurements/03`，[J-STAGE](https://doi.org/10.1299/jsmemecj.2016.j2340102) | 高速 `CD` 趋势对照 |
| TT3D 200 Hz 三维轨迹 | A：直接测量/派生 | `datasets/TT3D_*`、`measurements/15*` | 台面反弹 `e` 的 train/eval 验证 |
| PMC 2017 台面反弹 | A：1000 fps 实验 | `measurements/09`，[PMC5304273](https://pmc.ncbi.nlm.nih.gov/articles/PMC5304273/) | 10–30 m/s 台面 `e` 先验和高速度段 |
| ITTF T3 / 规则 | A：官方标准 | `measurements/01–02` | 球尺寸、质量、球台反弹标准 |
| `tt_rackets_bounce` | A：8194 次真实碰撞 | `datasets/tt_rackets_bounce`，[arXiv:2604.11349](https://arxiv.org/abs/2604.11349) | 胶皮法向/切向参数，官方 train/test 分割 |
| PLOS 2024 球弹性 | A：9 种球实测 | `datasets/PLOS2024_ball_elasticity`、`measurements/19` | 球间 COR 差异参考 |
| AIMY 发射轨迹 | A：3250 条真实发射轨迹 | `datasets/AIMY_trajectories`，[DOI:10.17617/3.BIVUVL](https://doi.org/10.17617/3.BIVUVL) | 低速零旋阻力修正、高轮速差旋转趋势 |
| ISJOS 2021 球拍 COR | A：1.4–20.2 m/s 高速相机 | [ISJOS PDF](https://www.isjos.org/pdfs/ISJOS_v15_p2.pdf) | 高速球拍 COR 独立对照 |

## 3. 验证方法

### 3.1 台面 rebound

对 TT3D 的每个反弹事件定义：

```text
e = vz_after / (-vz_before)
```

`measurements/15_TT3D_table_bounce_events.csv` 把 TT3D 分为：

- `raw`：839 次反弹，用作模型训练段
- `eval`：137 次反弹，用作留出段
- 全部事件的采样率约 200 Hz，法向撞击速度约 0.4–3.2 m/s

模型曲线为 `table_speed_points` / `table_restitution_values` 的分段线性插值。报告同时比较常数 `e=0.915` 基线。

### 3.2 胶皮 COR 和切向接触

`tt_rackets_bounce/data` 自带 `train` / `test` 文件。法向模型：

```text
e = e0 + slope * |vn|
```

只用 train 拟合 `e0/slope`，在 test 上报告：

- `cor_rmse`：法向恢复系数 RMSE
- `contact_score`：由 `vx/vy/vz` 和 `wx/wy/wz` 组成的归一化接触残差（速度除以 2 m/s，转速除以 80 rad/s，越低越好）

切向模型使用当前运行时的薄壳接触模型：

```text
relative = v_ball + omega x (-r*n) - v_paddle
tangent   = relative - n*(relative·n)
delta     = -tangent * (1 + lateral_restitution)
|delta|  <= 2.5 * friction * (1 + e) * |normal_speed|
```

在 train 上拟合 `friction`、`lateral_restitution`；`spin_damping` 取 Sony AI 的 `es=0.805`，在 test 上评估。

### 3.3 AIMY 零旋飞行

从 AIMY HDF5 的 `originals` 中选出三轮轮速完全相同的轨迹（零旋）。每条轨迹：

- 截取稳定飞行段，去掉发射起始和接触前 3 个样本
- 只取前 40 个样本（约 0.2 s）作为验证窗口
- 对前 15 个样本做局部二次拟合，得到初始位置和速度
- 用当前 profile 的空气阻力做零旋自由飞行仿真
- 计算三维位置 RMSE
- 按轨迹 80/20 分割；0.70 的缩放值来自 train 搜索，test 只用于报告

### 3.4 飞行衰减

对初速 10/15/20/25 m/s、初转速 100 rps 的球，在无接触条件下仿真 1.8 m 飞行，比较：

- 速度损失
- 转速损失

参考值为 2002 ISBS 实测：1.8 m 后速度约降低 29%，转速约降低 3.5%。

## 4. 实测结果

### 4.1 球和球台固定参数

| 项目 | 实现值 | 标准值/实测值 | 结论 |
| --- | ---: | ---: | --- |
| 球直径 | 40 mm | 40 mm（非赛璐珞单球 40.00–40.60 mm） | 符合 |
| 球质量 | 2.7 g | 2.67–2.77 g | 符合 |
| 球惯量 | `2/3 m r²` | 薄壳球近似 | 合理近似 |
| 台长 / 台宽 | 2.74 / 1.525 m | ITTF 标准 | 符合 |
| 台高 / 网高 | 0.76 / 0.1525 m | ITTF 标准 | 符合 |

### 4.2 空气阻力

当前 `measured-v4` 的 `CD` 表（零旋）：

| 速度 | 当前 CD | Sony 原始 CD | 说明 |
| ---: | ---: | ---: | --- |
| 2.5 m/s | 0.385 | 0.550 | AIMY 低速修正后 |
| 6 m/s | 0.356 | 0.508 | 用于普通推挡/弧圈低速段 |
| 7.5 m/s | 0.343 | 0.490 | AIMY 低速修正后 |
| 10 m/s | 0.536 | 0.470 | 过渡段，受高速度段修正影响 |
| 12.5–17.5 m/s | 0.729 | 0.470 | TT3D 完整飞行段修正 |
| 20 m/s 以上 | 0.729 | 0.470（Sony 外推） | TT3D 高速段修正，1.8 m 衰减对齐 ISBS |
| 30 m/s | 0.729 | 0.470（Sony 外推） | 高速段仍为外推，无独立原始事件 |

运行时换算：

```text
k = 0.5 * rho * CD * A / m = 0.28507044 * CD   [1/m]
a_drag = -k * |v| * v
```

AIMY 零旋验证：

| 模型 | 位置 RMSE 中位数 | p90 | 说明 |
| --- | ---: | ---: | --- |
| 旧一维曲线 | 10.9 mm | 63.7 mm | 旧 `default-v1` |
| `measured-v1` | 9.6 mm | 52.9 mm | Sony 表，未做低速修正 |
| `measured-v4` | **8.0 mm** | **56.6 mm** | AIMY 80/20 分割，0.70 缩放 |

解释：

- AIMY 的绝对误差仍包含发射初始状态拟合误差、约 200 Hz 采样和轨迹噪声；
- v4 的中位误差低于旧一维曲线，但 p90 仍然有约 56 mm；
- 低速段非单调 `CD`（10–12.5 m/s 过渡）是 2.5/7.5 行整体缩放造成的副作用，后续应改成连续修正曲线。

高速阻力对照 JSTAGE：

- JSTAGE 2016 在约 15.1 m/s、零旋附近给出 `CD≈0.421`；
- 在约 33.9 m/s、自旋比约 0.48 时给出 `CD≈0.354`；
- `measured-v4` 在 15 m/s 为 `CD=0.729`（TT3D 完整飞行段修正）；JSTAGE 在 15.1 m/s 给出约 0.421。两者方向相反，说明 TT3D 的未测自旋/跟踪误差与 JSTAGE 风洞条件存在冲突；高速 `CD` 仍不能视为最终结论。

### 4.3 Magnus 力

当前 `CM(v, |omega|)` 完全采用 Sony AI 表：

| 速度 | 线性段参数（m1,s,ω_b） | 二次段（a,b,c） |
| ---: | --- | --- |
| 2.0 | 0, 0.08, 150 | -1.852e-7, -1.296e-4, 0.0983 |
| 7.5 | -8.0e-4, 0.37, 350 | -2.0e-7, 1.70e-4, 0.0587 |
| 10.5 | -6.58e-4, 0.375, 440 | -2.604e-7, 3.646e-4, -0.0225 |
| 17.0 | -4.48e-4, 0.371, 650 | -1.0e-7, 2.30e-4, -0.0375 |

运行时：

```text
a_M = C_M(v, |omega|) * rho * V / m * (omega x v)
```

`rho * V / m ≈ 0.01520376`。

AIMY 旋转趋势：

| 分组 | 横向加速度中位数 |
| --- | ---: |
| 等轮速/零旋 | 3.06 m/s² |
| 高轮速差 | 3.45 m/s² |

高轮速差组确实表现出更大的横向加速度，方向和量级与 Magnus 项一致；但 AIMY 没有直接转速标签，不能据此验证 `CM` 的绝对幅值。**结论：方向性 sanity check 通过，绝对系数未独立验证。**

### 4.4 台面法向恢复系数

当前曲线：

| 法向撞击速度 | e |
| ---: | ---: |
| 0 m/s | 0.900 |
| 2 m/s | 0.920 |
| 5 m/s | 0.930 |
| 10 m/s | 0.946 |
| 15 m/s | 0.898 |
| 20 m/s | 0.850 |
| 25 m/s | 0.802 |
| 30 m/s | 0.754 |
| 42 m/s | 0.700 |

TT3D 留出验证：

| 数据段 | 事件数 | RMSE | MAE | bias |
| --- | ---: | ---: | ---: | ---: |
| `raw` 训练段 | 839 | 0.063 | 0.048 | -0.002 |
| `eval` 留出段 | 137 | **0.055** | 0.044 | +0.006 |
| 全部 | 976 | 0.062 | 0.048 | -0.001 |

常数 `e=0.915` 在 eval 段 RMSE 为 **0.0544**，与当前曲线的 0.0548 基本相同。原因是 TT3D 的法向速度只有约 0.4–3.2 m/s，低速度段数据离散本身就有 0.055 左右的 RMSE。**当前曲线的价值主要在 10–30 m/s 高速段，不是低速度段的拟合改进。**

与标准的对照：

- ITTF 30 cm 落台标准反推 `e≈0.876`；
- TT3D 中位 `e≈0.922`；
- 当前曲线在 2.43 m/s 为 `e≈0.921`，更接近 TT3D，而不是 ITTF 单点标准；
- 这说明 ITTF 标准、TT3D 器材/球和实验条件之间存在差异，不能同时精确满足。

高速台面：

- PMC 2017 的 1000 fps 回归提供 10 / 15 / 20 / 25 / 30 m/s 的 `e` 值（0.946 / 0.898 / 0.850 / 0.802 / 0.754），当前 profile 已使用；
- 但原始 PMC 逐次事件不在本地，10–30 m/s 仍是“回归先验”，不是独立原始数据。
- `10_table_bounce_PMC2017_shot_conditions.csv` 是发球/扣杀/拉球的工况汇总，不是可直接当法向 COR 的独立事件；报告不把它当作高速验证集。

### 4.5 球台摩擦

当前使用常数 `mu=0.25`。

- PMC 塑料球回归截距为 `0.2526`，当前值符合低速度截距；
- PMC 的摩擦斜率使用接触点切向速度 `vcp`，不是法向速度；把斜率直接映射到 `table_speed_points`（法向速度轴）会引入物理错误，因此没有使用；
- 目前没有独立测量验证恒定 `mu=0.25` 在高速或强旋条件下的误差。

### 4.6 胶皮法向 COR

当前预设：

| 预设 | e0 | slope | e(5 m/s) | e(10 m/s) |
| --- | ---: | ---: | ---: | ---: |
| SOFT | 0.813 | -0.0179 | 0.723 | 0.634 |
| BALANCED | 0.870 | -0.0185 | 0.778 | 0.685 |
| HARD | 0.917 | -0.0217 | 0.809 | 0.700 |

`tt_rackets` test 分割：

| 配置 | 映射预设 | n | 法向 COR RMSE | 接触综合 score |
| --- | --- | ---: | ---: | ---: |
| racket_01（反胶进攻 2.1） | HARD | 199 | **0.024** | 0.193 |
| racket_02（反胶全能 1.8） | BALANCED | 156 | **0.024** | 0.176 |
| racket_03（反胶防守 2.1） | BALANCED | 154 | 0.035 | 0.200 |
| racket_04（反胶防守 1.8） | SOFT | 165 | 0.031 | 0.174 |
| racket_09（反胶全能 2.1） | BALANCED | 153 | 0.026 | 0.203 |
| 合计/平均 | — | 827 | — | **0.190** |

旧线性模型对照组（同一原始 CSV、R04/R01）的 RMSE 约 0.066–0.070；新模型改善约 55–65%。

独立高速核对：

- ISJOS 2021 的球拍法向 COR 拟合为 `e = -0.019u + 0.87`（1.4–20.2 m/s）；
- 当前 HARD 在 20 m/s 为 `0.917 - 0.0217×20 = 0.483`；
- ISJOS 线性式在 20 m/s 为 `0.49`；
- 两者一致，说明硬胶高速外推方向合理。

注意：`tt_rackets` 是特定胶皮/底板组合；SOFT/BALANCED/HARD 是产品预设映射，不是对每一种真实胶皮的直接复刻。

### 4.7 胶皮切向模型

拟合结果（train 拟合 / test 评估）：

- `friction = 0.60`
- `lateral_restitution = 0.65`
- `spin_damping = 0.805`（Sony AI `es`）

test 接触综合 score 约 **0.19**（越低越好）。该分数包含：

```text
velocity residual / 2 m/s
spin residual / 80 rad/s
```

它不是“速度 RMSE”，不能直接和米/秒比较。切向模型仍然是简化模型：

- 没有显式拟合 `throw_coefficient`；
- 没有区分滑动/滚动状态；
- 没有对 pips、防弧胶等非反胶做独立预设；
- `lateral_restitution` 和 `friction` 在当前模型里是有效集总参数，不是材料常数。

### 4.8 自旋衰减与飞行衰减

当前 `spin_decay = 0.30 s^-1`。

| 初速 | 1.8 m 后速度损失 | 转速损失 |
| ---: | ---: | ---: |
| 10 m/s | 21.1% | 6.0% |
| 15 m/s | 27.7% | 4.2% |
| 20 m/s | **28.6%** | **3.2%** |
| 25 m/s | 30.1% | 2.6% |

2002 ISBS 参考为速度损失约 **29%**、转速损失约 **3.5%**。`measured-v4` 在 20 m/s 的速度损失为 **28.6%**，已基本对齐；这是 P0 的主要完成标志。但 15 m/s 以上的 `CD` 同时与 JSTAGE 风洞值冲突，因此“速度衰减拟合对齐”不等于“高速阻力物理解释已经闭合”。

### 4.9 端到端行为回归

这些测试验证“程序行为”，不是物理真值：

| 套件 | 检查数 | 失败 |
| --- | ---: | ---: |
| `native_physics_test` | 37 | 0 |
| `physics_test` | 99 | 0 |
| `hit_lab` | 102 | 0 |
| `ai_test` | 199 | 0 |
| `native_soft_net_test` | 62 | 0 |
| `runtime_test` | 125 | 0 |
| 其余 12 个 Godot 套件 | 649 | 0 |
| **合计** | **1273** | **0** |

Rust：

- `cargo test --workspace`：43 项通过。

完整批量 runner 偶尔会在 headless 环境输出既有的 Jolt job-system warning 并被 runner 标红，但这不是物理断言失败；本报告采用检查项本身的 0 failures 统计。单独重跑 `runtime_test` 和 `ai_test` 可以干净通过。

AI `high_arc` 已在 `measured-v4` / 低阻力 0.70、高速度段 1.55 下重标定：

- 夹具从 `(5.0, 3.2, 0.0)` 调整为 `(4.5, 3.2, 0.0)`；
- AI 对下降中的高球允许最高 `2.10 m` 的接球窗口（正常球仍为 `1.95 m`）；
- ROOKIE / NORMAL / PRO / MASTER 四个难度全部通过；
- 旧日志 `log_net_clip_38s` 在当前物理下变为过网，标记为 `log_net_clear_38s`；`log_net_clip_73s` 仍是真实擦网回归。

## 5. 综合评级

| 子系统 | 评级 | 依据 |
| --- | --- | --- |
| 球/球台固定参数 | A：可复现标准值 | ITTF T3 / 规则 |
| 胶皮法向 COR | A-：train/test 留出通过 | test RMSE 0.024–0.035 |
| 台面低速 COR | B+：留出误差与数据离散同量级 | TT3D eval RMSE 0.055 |
| 低速空气阻力 | B：AIMY 留出中位 8.0 mm | p90 56.6 mm，仍有尾部误差 |
| 球台高速 COR | C+：回归先验，无原始留出集 | PMC 回归 10–30 m/s |
| 胶皮切向响应 | C+：有效模型拟合，物理可解释性有限 | contact score 0.19 |
| Magnus 绝对幅值 | C：仅方向/趋势 sanity check | AIMY 无直接转速真值 |
| 飞行速度衰减 | B+：与 1.8 m 参考对齐 | 28.6% vs 参考 29%；但高速 CD 与 JSTAGE 冲突 |
| 端到端游戏行为 | A-：native 回归稳定 | 1273 项检查 0 失败 |

## 6. 主要缺口与优化优先级

### P0：速度衰减（已完成本轮）

`measured-v4` 把 12.5/17.5 m/s 的 `CD` 行从 Sony 基准上调 1.55×，使 20 m/s、1.8 m 的速度损失从 19.7% 提升到 **28.6%**，对齐 2002 ISBS 的约 29%。该因子来自 TT3D 完整自由飞行段拟合的高速度段中位数（6–12 m/s 约 1.3–1.5），并用 1.8 m 参考做最终取舍。

仍建议继续做：

1. 用 AIMY 与 TT3D 的完整飞行段拟合连续的速度修正曲线，而不是两个分段常数；
2. 复核 2002 数据的初始速度和测量距离；
3. 用独立的高速风洞/飞行数据解决 TT3D 与 JSTAGE 的 `CD` 冲突；
4. 在新数据到来前，把 15 m/s 以上的 `CD` 标为“多源冲突/待定”，不要对外声称已定标。

### P1：高速台面数据

当前高速台面 e 是 PMC 回归值，不是原始逐次事件。建议：

- 用 1000 fps 或更高帧率相机采集 10–30 m/s 法向弹跳；
- 或寻找公开原始数据（每球质量、球台、入射角、转速和前后速度）；
- 在获得数据前，报告必须把 10–30 m/s 标成“先验”，不能标成“已验证”。

### P1：旋转气动项

当前 `CM` 是 Sony 表，AIMY 只能做趋势检查。建议：

- 用带旋转标记球的高速相机获取直接 `omega`；
- 或利用 AIMY 的三轮轮速反推初始角速度，并做轨迹拟合；
- 验证 `CM` 在 100–800 rad/s、5–17 m/s 的绝对幅值。

### P2：胶皮切向模型

当前 `mu=0.60`、`lateral=0.65` 是有效集总参数。建议：

- 用 tt_rackets 的 train 数据分别拟合不同胶皮类型；
- 对 `throw_coefficient`、滑动/滚动切换和速度相关横向恢复做模型选择；
- 用 test 分割报告速度分量和转速分量的 RMSE，而不是只看综合 score。

### P2：台面低速曲线

当前 TT3D eval 的 RMSE 0.055 与常数 0.915 的 0.0544 几乎相同；曲线的主要价值在高速段。建议：

- 保留实测低速锚点，但用单调/平滑约束避免 10–12.5 m/s 的非单调过渡；
- 针对高速段单独建表，不要用同一组低速度事件外推。

## 7. 复现命令

```sh
# 1. 生成数据验证报告（需要 h5py/numpy 读取 AIMY；缺失时只跳过 AIMY 段）
PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py

# 2. 重跑 AIMY + TT3D 完整飞行段阻力拟合
PYTHONPATH=.tools/pylibs python3 tools/fit_flight_drag.py --profile physics_profiles/measured-v1.json

# 3. Rust 核心/属性测试
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml --workspace

# 4. Godot 原生回归
XDG_DATA_HOME="$PWD/.godot_appdata" python3 tests/run_tests.py

# 5. 调度帧率
XDG_DATA_HOME="$PWD/.godot_appdata" python3 tests/run_tests.py --fps 72 90 120 \
  --suite physics_test --suite hit_lab --suite ai_test
```

`tools/validate_measured_physics.py` 输出 `tests/results/measured-physics-validation.json`，本报告中的 table/rubber/AIMY 数字均以该文件为本轮基准。

## 8. 结论

当前实现已经做到：

- 球和球台的标准几何/质量参数正确；
- 胶皮法向 COR 在独立 test 分割上有可量化拟合（RMSE 0.024–0.035），显著优于旧模型；
- 台面低速 COR 在 TT3D eval 上 RMSE 0.055，和实验数据自身的离散度同量级；
- 低速零旋阻力通过 AIMY 留出验证，中位轨迹误差约 8 mm；
- 20 m/s、1.8 m 飞行速度损失达到 28.6%，基本对齐 29% 参考；
- 统一 Rust 物理后端的所有 1273 项回归检查通过。

仍不应声称：

- “已经完成真实乒乓球数字孪生”；
- “10–30 m/s 台面 e 已验证”；
- “Magnus 绝对幅值已验证”；
- “高速空气阻力已经独立验证”。

下一步最有价值的工作是 **解决 TT3D 与 JSTAGE 的高速 `CD` 冲突、补高速台面原始数据**；速度衰减本身已经用 `measured-v4` 对齐到参考。
