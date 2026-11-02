# 黑面发球与接触连续性优化

> 历史记录：参数、日志路径、外部输入和验证数量对应当时状态。当前流程见[项目说明](../../README.md)，旧 LightmapGI 已由 Cycles 替代。

## 输入与证据边界

用户反馈：继续对照 Eleven 实现优化，尤其黑面发球经常打不中。输入为 2026-10-30 15:23:27 的 `debug_session.log`（8,239,383 字节，1761.59 秒）及本地 Eleven 包体。原始日志保留未改。

最新日志：

- 7158 个 TRACKING 样本，目标拍面距离 P50=0.0 mm、P95=45.9 mm、最大526.2 mm；TOSS阶段639个样本的P95=52.5 mm。10 Hz样本不能还原每次碰撞时刻。
- 161次抛球中28次没有记录到玩家触球；TOSS阶段133次玩家触球中109次使用back（本项目黑面）、24次使用front（红面）。这不代表黑面命中率：未触球的尝试没有可靠的正反面身份。
- 玩家387次触球中360次经过解析胶皮，27次未经过；后者可能是柄/边缘接触，不能仅凭`rubber_tangent=0`判断是无旋球门限。例如第1897行径向偏心140 mm、接触法线与拍面不一致，符合非胶皮接触。
- 33条NEAR_MISS的径向位置小于97 mm，但法向距离均超过26 mm。该日志只采样物理拍面且按最近距离取点，不能据此排除可见拍面穿球或帧间漏碰撞。

## 本轮直接检查的 Eleven 素材

`settings/paddle-eleven.json`：advanced正反面均为bounce=0.8、friction=0.93、lateralRestitution=0.6773077、throw=1。两面默认对称，独立配置通过separateSides实现。该存档还启用了oversized，但没有公开尺寸，未据此放大本项目拍面。

`settings/controller-eleven.json`：多平台独立追踪选项；该存档的Steam/Oculus曲线修正关闭，multiHitProtection=false。这些是玩家存档，不可当作通用默认值。

使用 `.tools/il2cpp_metadata_dump.js` 直接解析 `global-metadata.dat`，输出 `.tools/eleven-inspection/types.tsv`：

- `SimpleKinematicMeasure`: t1/t2、p1/p2、v1/v2、a1/a2、q1/q2，GetTimeFraction、GetPositionAndRotation、GetVelocityOfLocalPoint。
- `ElevenPhysicsNativeAdapter`: GetEarliestDynamicCollision*、ProcessDynamicCollisionCS、FastForwardBallPosition、lastNonSoftCollision。
- `ElevenCollision`: ballTime、timeRatio、collisionState、postCollisionState、relativeVelocity、patchVelocity、penetration、reachedFrictionalLimit。
- `ElevenXRTrackedPoseDriver`: PoseBuffer、PoseTimeBuffer、OnBeforeRender。

`ElevenPhysicsDebug.dll`可读字符串包含collisionTimeRatio、midTransform、startTransform、relativeVelocity、rotationCrossVelocity、collisionNormal、penetration。

以上直接支持“显式时间/接触状态、按碰撞时刻取触点运动”的设计方向；没有完整反编译机器码，不能宣称已还原其扫掠算法或浮点参数。本轮借鉴这种职责分离：几何跟随检测是否撞球，真实运动决定撞击能量，持续接触由实际冲量驱动事件。

## 修复

1. **几何纠偏改为真实拍形扫掠。** 旧球形保护包络只要球靠近就禁止全部纠偏，安全的切向移动也被拦住。现在球形查询仅作粗筛，附近有球时对拍面及柄进行shape cast。旋转按最外点约1 mm行程分段，并扩展查询margin覆盖该段弧线；在实际接触前停止纠偏，保留SDK测得速度的Jolt CCD推进。两面使用同一检测，不增大拍面。
2. **补齐持续接触事件。** 回归场景复现了“初次静止/推测重叠被接近速度门拒绝，随后来球被Jolt弹开，但因碰撞对仍存在而不再触发body_entered”。现在每物理步对存在真实冲量的持续接触重访击球入口，保留原有去重和接近速度门。必要时用Jolt接触冲量重建碰前速度/旋转，避免把已反弹的快照当作来球。零冲量分离重叠仍不会计双击。
3. **初始化来球快照。** 外部设置velocity/spin时同步碰前缓存，减少抛球/发射紧贴拍面时使用上一次球状态的机会。
4. **增加漏球对照。** 会话版本更新为v3并明确front=red/+Z、back=black/-Z。新增MISS_POSE记录最近接近时的物理面、目标面、目标局部距离与拍面误差，便于核对可见/物理错位。

## 验证

```powershell
./tests/run_tests.ps1 -Godot 'C:\Program Files (Custom)\Godot\Godot.exe' -RenderFps 72,90,120
```

最终每组runtime 107、physics 48、hit_lab 109、AI 199，共463项；三组合计 **1389项，0失败**。完整输出 `tests/results/two-sided-serve-matrix.log`。测试工具同时检查退出码、脚本错误与引擎警告。

本轮新增16项检查：红黑两面的平击/8 rad/s转腕发球、正确胶皮选择和出球方向，以及附近球不阻止安全切向跟随、不产生纠偏能量。原有持续重叠后接球用例在修改中曾稳定复现事件遗漏，修复后通过；分离接触不计双击、退拍卸力与纠偏不穿球回归仍通过。

早期验证曾出现Jolt任务池警告，测试工具按失败处理；最终三帧率运行没有该警告，未增加豁免。真实头显尚未复测，仍需优先比较黑面发球、抛球后转腕、轻挡和连续对拉。当前保留Jolt球体求解和SDK速度，没有完整实现Eleven的碰撞时刻位姿缓冲或独立旋转CCD。
