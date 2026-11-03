# 实测乒乓球数据与物理参数说明

本文记录 `physics_profiles/measured-v1.json` 的来源、换算和当前实现边界。原始资料存放在本地 `reference_data/table_tennis/`（约 175 MB，已在 `.gitignore` 中排除），来源清单见该目录的 `sources.csv`。

## 1. 运行时默认配置

| 项目 | 值 |
| --- | --- |
| 默认 profile | `res://physics_profiles/measured-v1.json` |
| 旧版基线 | `res://physics_profiles/default-v1.json`，只保留给校准工具和旧版对照 |
| 空气动力 | Sony AI `CD(Re, Sp)` + `CM(v, abs(omega))` 二维表 |
| 球台恢复系数 | 随法向撞击速度变化的分段曲线 |
| 胶皮恢复系数 | `e = e0 + slope * abs(vn)` 线性模型 |
| 自旋衰减 | `0.30 s^-1` |

## 2. 空气动力

数据来自 Sony AI 对 277 场职业/高水平比赛、约 58,000 段飞行轨迹的拟合（arXiv:2606.28805，来源编号 S13）：

- `CD(Re, Sp)`：4 个有效速度（2.5 / 7.5 / 12.5 / 17.5 m/s），每个速度 6 个 spin-ratio 断点；速度方向线性插值，17.5–30 m/s 按最后两行线性外推，之后保持端点。
- `CM(v, |ω|)`：6 个有效速度点；每个速度点按 `C_M` 的分段线性/二次式求值，再随速度线性插值，覆盖范围外夹到端点。
- 换算：
  - `k = 0.5 * ρ * CD * A / m = 0.28507044 * CD`（ρ=1.225 kg/m³，40 mm，2.7 g）
  - `C_M` 的加速度系数 `= ρ * V / m = 0.01520376`
- 表内数值原样保存在 `measured-v1.json` 的 `aero_tables` 中，不在脚本里重复硬编码。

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
| SOFT | 0.812 | -0.0177 | 0.724 | 0.635 | Defensive 1.8 mm 反胶组 |
| BALANCED | 0.860 | -0.0195 | 0.763 | 0.665 | 反胶组中点 |
| HARD | 0.914 | -0.0214 | 0.807 | 0.700 | Offensive 2.1 mm 反胶组 |

Sony AI 的球拍接触参数给出法向自旋保持系数 `es=0.805`，已作为 `spin_damping` 加入接触模型。摩擦、横向恢复系数和 throw 仍保留产品预设值：这批数据主要约束法向 COR，单相机平面实验不足以把切向参数稳定地映射到当前简化模型，需后续用设备端数据标定。

## 5. 自旋衰减

2002 年 ISBS 实测 40 mm 球飞行 1.8 m 后转速下降约 3.5%。取约 15 m/s 的平均速度，飞行时间约 0.12 s，指数模型 `exp(-λt)` 反推 `λ≈0.30 s^-1`。旧值 `0.12` 只能解释约 1.4% 的损失，已替换。

## 6. 与真实数据的拟合度检查

当前不是“训练集/留出集都已完成”的最终标定，而是第一版测量锚定参数。已做的离线核对如下（脚本直接读取 `reference_data/table_tennis/`）：

| 项目 | 数据 | 指标 | 结果 |
| --- | --- | --- | --- |
| 胶皮法向 COR | tt_rackets 原始 CSV，R04(SOFT) | RMSE / MAE / bias | 0.028 / 0.020 / +0.001 |
| 胶皮法向 COR | tt_rackets 原始 CSV，R01(HARD) | RMSE / MAE / bias | 0.026 / 0.020 / -0.001 |
| 胶皮法向 COR | 对比旧指数模型（同两组） | RMSE | 0.066–0.070；新线性模型提升约 57–62% |
| 台面恢复系数 | TT3D 976 次反弹（0.4–3.2 m/s） | RMSE / MAE / bias | 0.062 / 0.048 / -0.001 |
| 台面恢复系数 | 对比常数 0.915 | RMSE | 0.0624；低速度段几乎无差异，曲线主要价值在高速段外推 |
| 零旋飞行轨迹 | AIMY 480 条等轮速发射轨迹，200 Hz | 位置 RMSE 中位数 / p90 | 9.3 mm / 35.7 mm（旧一维阻力为 7.2 mm / 35.6 mm） |
| 1.8 m 飞行 | 2002 ISBS 参考 | 速度损失 / 转速损失 | 20 m/s 时约 19.7% / 3.0%；参考约 29% / 3.5% |

结论：

- **胶皮 COR 的拟合改善最大**，线性模型基本消除了旧模型系统性高估约 0.05 的偏差。
- **台面低速度段拟合已接近数据本身的离散度**；但 TT3D 没有高速段样本，10–30 m/s 曲线只是 PMC 回归先验，尚未独立验证。
- **当前 Sony AI 二维气动表在 2–6 m/s 零旋发射机上反而比旧一维曲线差约 2 mm 中位 RMSE**。Sony 论文也说明低速 `CD` 估计方差大、对轨迹影响小；这说明下一步应把 AIMY 低速数据加入阻力拟合，而不是盲信 Sony 低速行。
- **速度衰减仍偏小**：1.8 m 实测约 29%，当前模型约 20%。这比“台面/胶皮参数”更可能是端到端落点误差来源，下一轮应优先重新拟合阻力或检查 2002 数据的初始速度定义。

## 7. 桌面性能对照


同一台机器、同一 Godot 4.7.2 headless、`tests/native_performance_probe.gd`、180 Hz 配置下，仅切换 profile：

| 操作 | `default-v1`（旧一维模型） | `measured-v1`（二维表） | 变化 |
| --- | ---: | ---: | ---: |
| AI stroke search mean / p95 | 2863 / 2899 µs | 3235 / 3260 µs | +13% / +12% |
| Return window mean / p95 | 80 / 81 µs | 80 / 82 µs | ~0 |
| Awake net step mean / p95 | 2.28 / 3 µs | 2.27 / 3 µs | ~0 |

二维表只影响飞行/预测；桌面 headless 的 3.2 ms 不代表头显持续帧率，PICO 上仍需用 `performance_probe.gd` 和正式场景复测。该开销来自每次子步的 `CD(Re, Sp)` / `CM(v, ω)` 插值，未引入堆分配。

## 8. 验证入口

```sh
# profile 结构与耦合约束
cargo run --locked --manifest-path rust/Cargo.toml -p pingpong-calibrate -- \
  validate --profile physics_profiles/measured-v1.json

# Rust 核心 + 二维气动表
CARGO_HOME="$PWD/.cargo-cache" cargo test --locked --manifest-path rust/Cargo.toml -p pingpong_core

# Godot 数值回归
XDG_DATA_HOME="$PWD/.godot_appdata" python3 tests/run_tests.py \
  --suite physics_test --suite native_physics_test
```

## 9. 局限

- Sony AI 的 `CD/CM` 来自职业比赛拟合，器材为 Nittaku Nexcel 40+、SAN-EI 球台、 Butterfly Dignics05 + VICTAS 底板；换球/胶皮后仍需重新标定。
- TT3D 是业余选手的 200 Hz 三维跟踪，台面反弹样本只覆盖约 0.8–3.2 m/s，不能单独约束高速段。
- 没有“高速相机 + 旋转标记”的 3D 真值；AIMY 数据集提供了 3,250 条真实发射轨迹，但只有位置/速度和发射轮速，本轮只用它做趋势核对，未直接拟合到生产 profile。
- `BALL_MAX_SPIN` 仍为项目原有的 900 rad/s（约 143 rps），略低于 2002 年实测最高 146.8 rps；这是玩法安全上限，不作为物理测量结果。
