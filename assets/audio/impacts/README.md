# 乒乓球按材质区分的真实碰撞采样

当前包含 4 个本地弹跳切片和 4 个真实球拍击球音色变体，48 kHz、单声道、16-bit PCM，每个 135 ms。球拍变体派生自同一次真实击球，不是四次独立录音。资源预加载，击球时不读盘、不解码 MP3、不生成振荡器波形。

## 来源与材质

- **台面弹跳组** `table_01..04`：用户提供的 `freesound_community-ping-pong-ball-100140.mp3`，取约 1.150 / 1.642 / 2.044 / 2.384 秒的四次弹跳。原始 24 kHz 双声道，5.784 秒；升采样不会恢复 12 kHz 以上的录音细节。此组用于硬台面碰撞，保留较高频的球壳敲击声。
- **球拍击球组** `paddle_01..04`：michorvath 的 [Ping pong ball hit，Freesound 269718](https://freesound.org/people/michorvath/sounds/269718/)。作者明确描述 **“A ping pong ball getting hit by a paddle.”**，许可为 [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)。本项目使用其[公开 HQ MP3 预览](https://cdn.freesound.org/previews/269/269718_3094998-hq.mp3)，44.1 kHz 双声道、约 0.454 秒，并非需登录下载的原始 WAV。截取约 0.086 秒起的真实球拍触球瞬态，保留较低的频谱重心与短促起音；四个变体仅有不超过 ±0.6 dB 的宽频 EQ 和轻微尾音阻尼。作者未说明具体胶皮、裸木或球拍型号，因此不作这些材质鉴定承诺。
- **指定 YouTube 视频仍未使用**：<https://www.youtube.com/watch?v=VPqat30N0FY>。默认、Node、Android VR、web_embedded 接口均要求登录确认；新球拍组来自上方 CC0 实录，没有把它标成视频采样。

`manifest.json` 逐片记录材质、真实来源、源 WAV SHA-256、起点、时长和变体处理参数。`source_status.json` 记录使用中的材料来源及视频的待获取状态。台面与球拍不再从同一段弹跳录音中随意分组。

通用处理包含瞬态对齐、180 Hz 以下清理、16 kHz 以上衰减、短尾处理、首尾淡化与约 -2.16 dBFS 峰值归一化。球拍与台面原录音本身已经具有不同频谱；运行时再分别控制材质响应。

## 动态播放

`scripts/sound_bank.gd` 使用碰撞前的**相对法向接近速度**，小于等于 0.05 m/s 不播放：

| 材质 | 力度参考上限 | 音高范围 | 独立低通范围 | 响度范围 |
| --- | --- | --- | --- | --- |
| 球拍 | 16 m/s | 0.88–1.01 | 2.4–9.2 kHz | -10 至 +16 dB |
| 台面 | 9 m/s | 0.99–1.09 | 5.6–16.5 kHz | -16 至 +10 dB |

表中响度是距离衰减之前的声部总线增益，不是最终输出电平。响度使用 `sqrt(power)` 提高中等力度的可听度，音高与频率仍沿用原来的 `power`；球拍另加 4 dB，补偿短促实录的能量。两类源采样和材质频谱不变。

- 音高额外随机 ±2.2%、截止频率 ±6%、响度 ±0.6 dB。即便处于相反随机极值，相同碰撞速度下台面仍保持较高的音高与亮度，随机变化不覆盖材质差异。
- 每组四个样本/变体随机轮换，避免相邻重复。球拍的四个变体来自同一次录音，不能算四次独立击球。
- 球拍事件只选球拍实录，台面与台边事件只选台面弹跳；地面/球网借用台面组并额外降低音高、亮度、音量。
- 保留碰撞点的 3D 定位和 12 声部重叠。空间播放器固定 0 dB，1 米以内不额外放大，1 米以外按逆距离衰减，32 米截止；力度增益由各声部总线控制，防止 `max_db` 把近处力度与距离一起压平。每声部独立滤波，汇入专用碰撞混音总线，经 −1 dBFS 峰值限制后送往 Master；退出时移除全部 13 条自有总线。
- 计分、胜负和菜单提示保留原有合成提示。

## 握拍手轻震

`HumanPlayer.haptic_paddle_hit()` 只对当前激活的持拍手控制器发出震动。0.05–18 m/s 对应强度 0.06–0.28、时长 12–26 ms，超过上限封顶，频率 0 交给 OpenXR 设备。AI、非 live 状态、无控制器、inactive 控制器不触发；换手和抛球原反馈保留。

## 重新生成与试听

先解码两份不同的录音（本地 MP3 和 Freesound 269718 HQ 预览）：

```powershell
ffmpeg -i '.tools/audio-source/freesound_community-ping-pong-ball-100140.mp3' -ar 48000 -ac 1 -c:a pcm_s16le .tools/audio-source/local.wav
ffmpeg -i .tools/audio-source/paddle-candidate.mp3 -ar 48000 -ac 1 -c:a pcm_s16le .tools/audio-source/paddle-recorded.wav
python tools/build_impact_samples.py --local .tools/audio-source/local.wav --paddle .tools/audio-source/paddle-recorded.wav
```

工具依赖 Python + numpy，必须明确提供球拍来源，不会默认以弹跳声替代球拍。以后取得视频音轨，需确认所选瞬态确实是球拍触球，再用下列命令替换：

```powershell
python tools/build_impact_samples.py --local .tools/audio-source/local.wav --youtube .tools/audio-source/youtube.wav --youtube-peaks <秒1> <秒2> <秒3> <秒4>
```

生成清单与来源状态会同步更新。试听文件均在 `.tools/audio-source`：

- `material-comparison.wav`：每对先桌面、后球拍；轻、中、重三段（1 / 6 / 16 m/s），每段四对。
- `impact-preview.wav`：依次播放每个样本的轻/中/重力度。

前两份试听使用材质曲线的离线近似，不包含空间衰减，按整段统一缩放至不超过 −1 dBFS，保留力度与材质的相对比例。`spatial-distance-preview.wav` 来自真实 AudioServer 捕获，保持原始输出增益：依次为同一记 4 m/s 球拍触球在 0.75 / 4 / 6 米的声音、2 米处台面弹跳、0.5 米处两记叠加重击。头显实际听感及震动舒适度仍需设备体验。完整源录音与下载工具不参与游戏运行。

## 验证

音效检查覆盖导入 PCM 的频谱区分、相同速度及随机极值下的材质区分、真实播放声部的采样路由与滤波隔离，以及停止/退出后的资源释放。轻震检查使用真实 XRController3D 与测试 XRInterfaceExtension 验证原生触觉分派。

```powershell
./tests/run_tests.ps1 -Godot 'godot' -RenderFps 90
& 'godot' --xr-mode off --audio-driver Dummy --rendering-method mobile --rendering-driver d3d12 --resolution 320x240 --path . --scene res://tests/audio_test.tscn -- --no-debug-log
```

统一入口为 `tests/run_tests.ps1`，当前套件范围见[测试说明](../../../tests/README.md)。以下为音效开发时的历史测量，原始临时输出已清理： 90 FPS 完整回归为 **733 项，0 失败**。真实 AudioServer / Dummy mixer 验证含空间捕获及试听导出，共 **109 项，0 失败**，结果见 `tests/results/spatial-mix.engine.log`；在上面的 Dummy 命令最后追加 `--write-audio-preview` 可导出空间试听。

同样的 4 m/s 球拍触球在 0.75 米与 4 米之间实测能量相差 14.88 dB，4 米到 6 米再降低 4.53 dB；4 / 6 米处每通道峰值分别约 0.112 / 0.065，2 米处台面峰值约 0.154。0.5 米处两记 16 m/s 重击叠加，峰值为 0.8913（−1 dBFS）。这些是引擎输出测量，不能代替头显音量与佩戴听感。Windows 已知的根证书库读取失败单独记录，不属于音效断言失败。
