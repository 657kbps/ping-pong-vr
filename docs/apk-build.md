# Android / PICO 构建

项目使用 Godot 4.7.2 的预编译 Android 模板导出基础 APK，再通过 apktool 添加 PICO manifest 元数据与 OpenXR loader，最后对齐、签名并校验。当前流程不使用 Gradle。

正常运行与无头测试不需要本页的工具链。构建现有资源也不需要重新执行 Blender 烘焙。

## 1. 准备工具链

| 组件 | 版本 / 位置 | 准备方式 |
| --- | --- | --- |
| Godot | 4.7.2 stable；默认 `.tools/godot/Godot_v4.7.2-stable_win64_console.exe` | 从 Godot 官方发行获取匹配版本；也可用 `-Godot` 指定安装路径 |
| Android release 模板 | `.tools/export_templates/android_release.apk` | 从相同 Godot 版本的 export templates 包获取；调试时另放 `android_debug.apk` |
| Android SDK | 默认 `%LOCALAPPDATA%/Android/Sdk` | 安装 platform-tools、目标 Android platform 和 build-tools 36.0.0；可用 `-AndroidSdk` / `-BuildToolsVersion` 覆盖 |
| Java | Android Studio JBR 或兼容的 JDK | 默认采用 `JAVA_HOME`，未设置时使用 Windows 常见 Android Studio JBR 路径；可用 `-JavaHome` 覆盖 |
| apktool | 3.0.3，`.tools/apktool.jar` | 从 apktool 官方发行获取 |
| PICO OpenXR loader | `.tools/pico-openxr/libopenxr_loader.so` | 从适用的 PICO OpenXR SDK 获取 arm64 loader；当前 manifest SDK 编码为 5110，需与设备及 SDK 版本核对 |
| 签名材料 | `build/keystore/` | 使用自己的 release keystore，并按下文建立本地配置 |
| PowerShell | 7 | 使用 `pwsh` 执行构建脚本 |

以上二进制依赖不随 Git 仓库提交；迁移构建机时需要重新安装或复制可信工具链。`android_source.zip` 只用于另行开发的 Gradle 构建，不是此脚本的依赖。

[export_presets.cfg](../export_presets.cfg) 的模板位置使用 `res://.tools/export_templates/` 相对路径。Android 为 OpenXR、`arm64-v8a`、包名 `com.miragevr.tt`、版本 `1.0.0` / code `1`，渲染器由项目 `.mobile` 覆盖选择 Compatibility。

### 配置 Godot 的 Android SDK / Java SDK

构建脚本使用独立的 `.tools/godot_appdata` 保存本机 Godot 编辑器配置。首次在新机器准备时，以相同配置目录启动编辑器：

```powershell
$godot = '你的 Godot 4.7.2 可执行文件路径'
$previousAppData = $env:APPDATA
try {
    $env:APPDATA = Join-Path $PWD '.tools/godot_appdata'
    & $godot --editor --path .
} finally {
    $env:APPDATA = $previousAppData
}
```

在 Editor Settings → Export → Android 中设置 **Android SDK Path** 与 **Java SDK Path**，关闭编辑器后确认 `.tools/godot_appdata/Godot/editor_settings-4.7.tres` 已生成。构建参数与编辑器中填写的 SDK / JDK 路径应一致；仅传命令行参数不会改写该编辑器配置。

### 配置 release 签名

在 `build/keystore/keystore.properties` 中写入以下本机内容（占位值需自行替换，不要提交实际凭据）：

```properties
storeFile=C:/path/to/release.keystore
keyAlias=your-alias
storePassword=your-local-password
```

当前脚本按密钥与 keystore 使用相同密码的方式签名。保留已有应用签名材料的备份；密钥与密码文件已被 Git 忽略。

## 2. 执行构建

先导入现有资源，再在独立 PowerShell 进程中构建，避免构建脚本设置的环境变量影响当前终端：

```powershell
$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
& $godot --headless --editor --import --xr-mode off --path .
pwsh -File ./tools/build_pico_apk.ps1
```

也可指定工具安装位置和输出名：

```powershell
pwsh -File ./tools/build_pico_apk.ps1 `
    -Godot 'C:/Tools/Godot/Godot.exe' `
    -JavaHome 'C:/Program Files/Android/Android Studio/jbr' `
    -AndroidSdk 'C:/Android/Sdk' `
    -BuildToolsVersion '36.0.0' `
    -OutputName 'PingPongVR-1.0.0-pico-release.apk'
```

[构建脚本](../tools/build_pico_apk.ps1)会先检查必要文件，再依次执行：

1. 读取本地签名配置，使用 Godot `--export-release Android` 生成基础 APK。
2. 用 apktool 解码，添加 `pvr.app.type=vr`、`pvr.sdk.version=Godot OpenXR 4.7.2`、`pxr.sdk.version_code=5110`。
3. 将 PICO loader 复制到 APK 的 `lib/arm64-v8a/libopenxr_loader.so`。
4. 默认移除可选线性 EXR 的导入产物，保留正常运行使用的 AgX PNG 图集。
5. 用 apktool 重打包、zipalign 对齐、apksigner 签名并验证，最后生成 SHA-256。

中间文件写入 `build/`，最终 APK、可选 `.idsig` 和 `.sha256` 写入 `dist/`。目录均不提交；不要将清理 `build/` 等同于删除其中的签名密钥。

### 包含线性图集的诊断包

```powershell
pwsh -File ./tools/build_pico_apk.ps1 -KeepOptionalLinearAtlases
```

默认显示使用 `cycles_hall_agx.png` 与 `cycles_table_agx.png`，线性 EXR 用于 `--linear-atlas` 验证。移除 EXR 导入产物后仍保留其导入描述；因此正式包不要启用依赖这些 EXR 的线性验证路径。包体大小以每次实际输出为准，旧版测量不可作为当前包大小结论。

## 3. 验证与安装

脚本已检查签名和生成哈希；必要时进一步核对：

```powershell
$sdkTools = Join-Path $env:LOCALAPPDATA 'Android/Sdk/build-tools/36.0.0'
$apk = './dist/PingPongVR-1.0.0-pico-release.apk'
& "$sdkTools/apksigner.bat" verify --print-certs --verbose $apk
& "$sdkTools/zipalign.exe" -c -p 4 $apk
& "$sdkTools/aapt2.exe" dump badging $apk
Get-FileHash $apk -Algorithm SHA256

adb install -r $apk
```

确认包名、版本、`arm64-v8a`、OpenXR / PICO 元数据与预期一致，再进行头显运行验收。如果旧应用由其他密钥签名，应使用原签名重新构建，或在接受丢失旧应用数据的前提下卸载旧包后安装；`adb install -r -d` 不能绕过签名不一致。

## 4. 常见问题

- **缺少工具或配置文件**：按错误路径准备依赖；尤其注意相同 Godot 版本的模板和隔离配置目录中的 SDK / JDK 设置。
- **导出后静态资源缺失**：先运行资源导入，检查模型、AgX 图集与 `.import` 设置是否配套；开发工具和测试资源已由导出过滤排除。
- **PICO 启动失败**：检查 loader 的架构 / SDK 兼容性、manifest 元数据、设备 OpenXR runtime 和系统日志。
- **性能与预期不符**：确认设备没有残留 `performance.json` 覆盖，按[性能文档](performance.md)重新采样。请求 90 Hz 不代表稳定 90 FPS。
