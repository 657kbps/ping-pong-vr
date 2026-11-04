# 实测乒乓球数据与物理参数说明

本文记录 `physics_profiles/measured-v4.json` 的来源、换算和当前实现边界。完整验证报告见 [physics-validation-report-2026-11-04.md](physics-validation-report-2026-11-04.md)。原始资料存放在本地 `reference_data/table_tennis/`（约 350 MB，含补下载的 AIMY；已在 `.gitignore` 中排除），来源清单见该目录的 `sources.csv`。

## 1. 运行时默认配置

| 项目 | 值 |
| --- | --- |
| 默认 profile | `res://physics_profiles/measured-v4.json` |
| 旧版基线 | `res://physics_profiles/default-v1.json`，只保留给校准工具和旧版对照 |
| 空气动力 | Sony AI `CD(Re, Sp)` + `CM(v, abs(omega))` 二维表 |
| 球台恢复系数 | 随法向撞击速度变化的分段曲线 |
| 胶皮恢复系数 | `e = e0 + slope * abs(vn)` 线性模型 |
| 自旋衰减 | `0.30 s^-1` |

## 2. 空气动力

主表来自 Sony AI 对 277 场职业/高水平比赛、约 58,000 段飞行轨迹的拟合（arXiv:2606.28805，来源编号 S13）。`measured-v4` 在此表基础上做两段修正：AIMY 等轮速零旋轨迹（80/20 split，367 条稳定飞行段）把 2.5 / 7.5 m/s 的 `CD` 行下调到 **0.70 倍**；TT3D 完整自由飞行段拟合把 12.5 / 17.5 m/s 的 `CD` 行上调到 **1.55 倍**：

- `CD(Re, Sp)`：4 个有效速度（2.5 / 7.5 / 12.5 / 17.5 m/s），每个速度 6 个 spin-ratio 断点；速度方向线性插值，17.5–30 m/s 按最后两行线性外推，之后保持端点。
- `CM(v, |ω|)`：6 个有效速度点；每个速度点按 `C_M` 的分段线性/二次式求值，再随速度线性插值，覆盖范围外夹到端点。AIMY 的高轮速差轨迹只用于横向加速度趋势核对，没有直接转速真值，因此 `CM` 仍是 Sony 先验而非独立拟合结果。
- 换算：
  - `k = 0.5 * ρ * CD * A / m = 0.28507044 * CD`（ρ=1.225 kg/m³，40 mm，2.7 g）
  - `C_M` 的加速度系数 `= ρ * V / m = 0.01520376`
- 表内数值原样保存在 `measured-v4.json` 的 `aero_tables` 中，不在脚本里重复硬编码。

`drag_speed_values` 仍保留为无旋一维参考曲线（约等于 Sony 表在 `Sp=0` 的 `k`），供旧 profile / 调试工具使用；存在 `aero_tables` 时运行时使用二维表。

## 3. 球台碰撞

| 速度区间 | 依据 | 当前值 |
| --- | --- | --- |
| 0–2 m/s | ITTF 30 cm 落台标准（e≈0.876）与 TT3D 976 次反弹（中位 e≈0.922）取保守低中速锚点 | 0.900–0.920 |
| 2–10 m/s | TT3D 反弹事件；PMC 2017 塑料球 1000 fps 回归在 10 m/s 为 0.9458 | 0.920–0.946 |
| 10–30 m/s | PMC 2017 回归 `e = 1.0418 - 0.0096*abs(vz)` | 0.946→0.754 |
| >30 m/s | 回归外推并夹到 0.70 | 0.700 |

摩擦系数保持 `μ=0.25`：PMC 回归的截距为 `0.2526`，其斜率使用接触点切向速度 `vcp`，不是 `table_speed_points` 的法向速度轴，因此没有把该斜率错误映射到法向速度曲线。

## 4. 胶皮 / 球拍

`tt_rackets_bounce` 包含 8,194 次真实碰撞、10 种胶皮/底板组合，法向撞击速度约 3.3–11.7 m/s，按 370 fps 采集。项目三个产品预设取反胶组的拟合结果：

| 预设 | `e0` | `slope` | e(5 m/s) | e(10 m/s) | 说明 |
| --- | --- | --- | --- | --- | --- |
| SOFT | 0.813 | -0.0179 | 0.724 | 0.634 | Defensive 1.8 mm 反胶组（R04） |
| BALANCED | 0.870 | -0.0185 | 0.778 | 0.685 | R02/R09 反胶训练组中点 |
| HARD | 0.917 | -0.0217 | 0.809 | 0.700 | Offensive 2.1 mm 反胶组（R01） |

独立高速核对：[ISJOS 2021](https://www.isjos.org/pdfs/ISJOS_v15_p2.pdf) 对同一类球拍的实测给出 `e = -0.019u + 0.87`（1.4–20.2 m/s）；`HARD` 预设按当前线性式在 20 m/s 为 `0.483`，与该式 `0.49` 基本一致。该数据是球拍法向 COR，不是台面数据。

Sony AI 的球拍接触参数给出法向自旋保持系数 `es=0.805`，已作为 `spin_damping` 加入接触模型。切向参数用 tt_rackets 的 train 分割拟合、test 分割评估：当前简化接触模型的拟合值落在 `mu≈0.60`、`lateral≈0.65`，三个产品预设在测量分辨率内使用同一有效切向参数。

## 5. 自旋衰减

2002 年 ISBS 实测 40 mm 球飞行 1.8 m 后转速下降约 3.5%。取约 15 m/s 的平均速度，飞行时间约 0.12 s，指数模型 `exp(-λt)` 反推 `λ≈0.30 s^-1`。旧值 `0.12` 只能解释约 1.4% 的损失，已替换。

## 6. 与真实数据的拟合度检查

当前是 `measured-v4`：胶皮和台面做了 train/留出集核对，AIMY 用于低速零旋阻力修正，TT3D 用于完整自由飞行段的高速阻力修正；仍不是完整的数字孪生。已做的离线核对如下（脚本直接读取 `reference_data/table_tennis/`）：

| 项目 | 数据 | 指标 | 结果 |
| --- | --- | --- | --- |
| 胶皮法向 COR | tt_rackets **test** 分割，R04(SOFT) | RMSE / contact score | 0.031 / 0.174 |
| 胶皮法向 COR | tt_rackets **test** 分割，R01(HARD) | RMSE / contact score | 0.024 / 0.193 |
| 胶皮法向 COR | tt_rackets **test** 分割，R02(BALANCED) | RMSE / contact score | 0.024 / 0.176 |
| 胶皮切向模型 | tt_rackets train 拟合 / test 评估 | 总体 normalized contact score | 约 0.19 |
| 台面恢复系数 | TT3D **eval** 留出集（137 次反弹） | RMSE / MAE / bias | 0.055 / 0.044 / +0.006 |
| 台面恢复系数 | TT3D raw 训练段（839 次反弹） | RMSE / MAE / bias | 0.063 / 0.048 / -0.002 |
| 台面恢复系数 | 对比常数 0.915（eval） | RMSE | 0.0624；低速段几乎无差异，曲线主要价值在高速段外推 |
| 零旋飞行轨迹 | AIMY 367 条等轮速稳定飞行段，200 Hz | 位置 RMSE 中位数 / p90 | 8.0 mm / 56.6 mm（v1 为 9.6 / 52.9 mm，旧一维为 10.9 / 63.7 mm） |
| 旋转趋势 | AIMY 高轮速差组 vs 等轮速组 | 横向加速度中位 | 3.45 vs 3.06 m/s²；旋转项方向/量级合理，但无直接转速真值 |
| 1.8 m 飞行 | 2002 ISBS 参考 | 速度损失 / 转速损失 | 20 m/s 时约 28.6% / 3.2%；参考约 29% / 3.5% |

结论：

- **胶皮 COR 的拟合改善最大**，线性模型基本消除了旧模型系统性高估约 0.05 的偏差。
- **台面低速度段拟合已接近数据本身的离散度**；eval 留出集 RMSE 0.055，但 TT3D 没有高速段样本，10–30 m/s 曲线只是 PMC 回归先验，尚未独立验证。
- **低速阻力采用 AIMY 纯拟合值 0.70**：AIMY 80/20 split 中位 RMSE 从 v1 的 9.6 mm 降到 8.0 mm，旧一维为 10.9 mm；p90 约 56.6 mm。为此已同步重标定 AI `high_arc` 夹具和接球窗口，并把 38 s 记录球更新为“当前物理下过网”的回归条件。
- **速度衰减已基本对齐**：`measured-v4` 在 20 m/s、1.8 m 飞行为 **28.6% / 3.2%**，参考为 29% / 3.5%。该修正来自 TT3D 完整自由飞行段拟合的高速度段约束。
- **高速台面仍缺独立原始数据**：10–30 m/s 的曲线来自 PMC 2017 回归，属于先验；TT3D 只覆盖约 0.4–3.2 m/s 的法向撞击。已把 PMC 回归的 10/15/20/25/30 m/s 点固定进 profile，但没有额外的逐次原始事件可做留出验证。

## 7. 数据验证入口

```sh
PYTHONPATH=.tools/pylibs python3 tools/validate_measured_physics.py
```

输出 `tests/results/measured-physics-validation.json`，包含 TT3D raw/eval、tt_rackets train/test、PMC 高速先验和 AIMY 零旋/旋转趋势。

## 8. 桌面性能对照


同一台机器、同一 Godot 4.7.2 headless、`tests/native_performance_probe.gd`、180 Hz 配置下，仅切换 profile：

| 操作 | `default-v1`（旧一维模型） | `measured-v4`（二维表） | 变化 |
| --- | ---: | ---: | ---: |
| AI stroke search mean / p95 | 2863 / 2899 µs | 3312 / 3334 µs | +16% / +15% |
| Return window mean / p95 | 80 / 81 µs | 80 / 82 µs | ~0 |
| Awake net step mean / p95 | 2.28 / 3 µs | 2.19 / 3 µs | ~0 |

二维表只影响飞行/预测；桌面 headless 的 3.2 ms 不代表头显持续帧率，PICO 上仍需用 `performance_probe.gd` 和正式场景复测。该开销来自每次子步的 `CD(Re, Sp)` / `CM(v, ω)` 插值，未引入堆分配。

## 9. 回归与 profile 校验

```sh
# profile 结构与耦合约束
cargo run --locked --manifest-path rust/Cargo.toml -p pingpong-calibrate -- \
  validate --profile physics_profiles/measured-v4.json

# Rust 核心 + 二维气动表
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml -p pingpong_core

# Godot 数值回归
XDG_DATA_HOME="$PWD/.godot_appdata" python3 tests/run_tests.py \
  --suite physics_test --suite native_physics_test
```

## 10. 局限

- Sony AI 的 `CD/CM` 来自职业比赛拟合，器材为 Nittaku Nexcel 40+、SAN-EI 球台、 Butterfly Dignics05 + VICTAS 底板；换球/胶皮后仍需重新标定。
- TT3D 是业余选手的 200 Hz 三维跟踪，台面反弹样本只覆盖约 0.8–3.2 m/s，不能单独约束高速段。
- 没有“高速相机 + 旋转标记”的 3D 真值；AIMY 数据集提供了 3,250 条真实发射轨迹，但只有位置/速度和发射轮速。`measured-v4` 用等轮速零旋 AIMY 轨迹修正低速阻力、用 TT3D 完整飞行段修正高速阻力；旋转 `CM` 仍无法独立闭合。
- `BALL_MAX_SPIN` 仍为项目原有的 900 rad/s（约 143 rps），略低于 2002 年实测最高 146.8 rps；这是玩法安全上限，不作为物理测量结果。
