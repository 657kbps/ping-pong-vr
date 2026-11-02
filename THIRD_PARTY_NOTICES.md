# 第三方资源声明

本文件记录当前可确认的资源来源，便于维护与后续发布核对。项目整体尚未指定开源许可证。

| 资源 | 来源与许可 |
| --- | --- |
| Noto Sans CJK SC Regular | [Noto CJK](https://github.com/notofonts/noto-cjk)，SIL Open Font License 1.1；许可原文随附于 [OFL.txt](assets/fonts/OFL.txt) |
| 球拍碰撞音效 `paddle_01`–`paddle_04` | michorvath 的 [Ping pong ball hit / Freesound 269718](https://freesound.org/people/michorvath/sounds/269718/)，CC0 1.0；由同一次实录生成四个变体 |
| 台面碰撞音效 `table_01`–`table_04` | 用户提供的 `freesound_community-ping-pong-ball-100140.mp3` 的切片；当前来源记录未附可确认的原始许可文本 |
| 球馆、球台与球拍模型及纹理 | 来自项目既有美术输入；仓库未附独立的模型与纹理许可说明 |

音频的详细处理过程、来源与样本参数见[音频说明](assets/audio/impacts/README.md)、[manifest.json](assets/audio/impacts/manifest.json) 和 [source_status.json](assets/audio/impacts/source_status.json)。未使用的候选音源不作为运行资产。

Godot、Blender、Android SDK、apktool 与 PICO OpenXR loader 为外部开发依赖，其许可适用于各自组件；本地工具链与 loader 不随本仓库提交。对外分发前，应补齐来源尚未明确的资源授权记录。
