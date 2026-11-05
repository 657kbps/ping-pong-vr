# Android / PICO 构建

项目使用 Godot 4.7.2 的预编译 Android 模板导出基础 APK，再通过 apktool 添加 PICO manifest 元数据与 OpenXR loader，最后对齐、签名并校验。当前流程不使用 Gradle。

Windows 和 Linux 各有一个构建入口，默认都会先编译当前桌面平台的 GDExtension 和 Android ARM64 扩展，再执行相同的 APK 后处理：

- Windows：[build_pico_apk.ps1](../tools/build_pico_apk.ps1)（PowerShell 7）
- Linux：[build_pico_apk.sh](../tools/build_pico_apk.sh)（Bash）

运行已构建应用不需要本页的 Android 工具链；原生无头测试只需要当前桌面平台的扩展。构建现有资源不需要重新执行 Blender 烘焙。

默认生成正式包；Linux 加 `--diagnostics`、Windows 加 `-Diagnostics` 生成调试诊断包。两者都使用本地 release key 签名，包名不同，可以同时安装，存储互相独立：

| 模式 | 标志 | Android 包名 | 默认输出 |
| --- | --- | --- | --- |
| 正式 | 不加标志 | `com.miragevr.tt` | `dist/PingPongVR-1.0.0-pico-release.apk` |
| 调试诊断 | `--diagnostics` / `-Diagnostics` | `com.miragevr.debug_tt` | `dist/PingPongVR-1.0.0-pico-diagnostics.apk` |

正式包自动执行私有标识符混淆、压缩 GDScript 字节码、原生符号裁剪及最高级别 ZIP 无损压缩。运行时关闭详细玩法/物理遥测和持久日志，并使用 `--quiet` 减少普通输出；警告与错误仍可通过 logcat 排查。正式 APK 的 Android `debuggable=false`，禁用 shell profiling；历史 `performance.json` 无法重新启用诊断或覆盖画质。调试包 `debuggable=true`，保留可读脚本标识符和详细日志。


## 1. 公共准备

### 1.1 签名材料

在 `build/keystore/keystore.properties` 中配置 release key（该目录被 Git 忽略，不要提交实际凭据）：

```properties
storeFile=C:/path/to/release.keystore
storePassword=your-local-password
keyAlias=your-alias
```

`keyPassword` 可选；省略时使用 `storePassword`。Windows 脚本直接使用 `storeFile`，Linux 脚本会把 `C:\...` 路径映射到 `build/keystore/` 下的同名文件；如果 keystore 在其他位置，建议在 Linux 上把 `storeFile` 改成绝对 Unix 路径。更换签名 key 会导致已安装应用无法原地升级，必须使用原 key 或卸载旧包。

### 1.2 apktool 与 PICO loader

两个构建入口都需要：

- apktool **3.0.3**：Windows 放在 `.tools/apktool.jar`；Linux 放在 `.tools/apktool/apktool.jar`（也可用 `--apktool` 指定）。
- PICO OpenXR loader：`.tools/pico-openxr/libopenxr_loader.so`，必须是 Android ARM64 版本。当前 manifest 的 SDK 编码为 `5110`，替换 loader 时需与 PICO 设备/OpenXR SDK 版本核对。

这些二进制不随 Git 仓库提交，迁移构建机时需要重新准备可信版本。

### 1.3 Godot 版本与 Android 模板

必须使用 **Godot 4.7.2 stable** 和同一版本的 export templates。Android release 模板至少包含：

- `.tools/export_templates/android_release.apk`（Windows 脚本使用），或
- `~/.local/share/godot/export_templates/4.7.2.stable/android_release.apk`（Linux 脚本会自动发现并链接到项目内）。

`export_presets.cfg` 的目标配置为 OpenXR、`arm64-v8a`、包名 `com.miragevr.tt`、版本 `1.0.0` / code `1`，渲染器由项目 `.mobile` 覆盖选择 Compatibility；物理 profile JSON 会包含在 APK 中，Rust 源码与构建缓存排除。

## 2. Windows 构建

### 2.1 依赖

| 组件 | 版本 / 位置 | 准备方式 |
| --- | --- | --- |
| Godot | 4.7.2 stable；默认 `.tools/godot/Godot_v4.7.2-stable_win64_console.exe` | 从 Godot 官方发行获取匹配版本；也可用 `-Godot` 指定 |
| Android release 模板 | `.tools/export_templates/android_release.apk` | 从相同 Godot 版本的 export templates 包获取 |
| Android SDK | 默认 `%LOCALAPPDATA%\Android\Sdk` | 安装 platform-tools、Android platform 和 build-tools 36.0.0；可用 `-AndroidSdk` 覆盖 |
| Java | Android Studio JBR 或兼容 JDK | 默认 `JAVA_HOME`，否则使用 Windows 常见 Android Studio JBR 路径；可用 `-JavaHome` 覆盖 |
| apktool | 3.0.3，`.tools/apktool.jar` | 从 apktool 官方发行获取 |
| PICO OpenXR loader | `.tools/pico-openxr/libopenxr_loader.so` | 从适用的 PICO OpenXR SDK 获取 ARM64 loader |
| Python | 3；默认 `python` | 构建 Rust 原生库的跨平台入口；可用 `-Python` 指定 |
| Rust / MSVC | Rust 1.94.0、MSVC C++ Build Tools | 安装 `x86_64-pc-windows-msvc` 与 `aarch64-linux-android` target；建议在 Developer PowerShell 中构建 |
| Android NDK | r27 或更新版本 | 使用 `-AndroidNdk` / `ANDROID_NDK_HOME` / `ANDROID_NDK_ROOT`；未指定时在 SDK 的 `ndk` 目录查找最新版本 |
| PowerShell | 7 | 使用 `pwsh` 执行构建脚本 |

### 2.2 首次配置

安装 Rust targets、构建并测试 Windows 编辑器使用的原生扩展，然后导入资源：

```powershell
rustup target add x86_64-pc-windows-msvc aarch64-linux-android --toolchain 1.94.0
python ./scripts/build_native_physics.py windows --arch x86_64 --test

$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
& $godot --headless --editor --import --xr-mode off --path .
```

首次使用新的构建机时，还需在独立的 Godot 配置目录中填写 Android SDK / Java SDK 路径：

```powershell
$godot = '.\.tools\godot\Godot_v4.7.2-stable_win64_console.exe'
$previousAppData = $env:APPDATA
try {
    $env:APPDATA = Join-Path $PWD '.tools/godot_appdata'
    & $godot --editor --path .
} finally {
    $env:APPDATA = $previousAppData
}
```

在 Editor Settings → Export → Android 中设置 **Android SDK Path** 和 **Java SDK Path**，关闭编辑器后确认 `.tools/godot_appdata/Godot/editor_settings-4.7.tres` 已生成。命令行参数 `-AndroidSdk` / `-JavaHome` 不会自动改写这份编辑器配置，二者应保持一致。

### 2.3 执行构建

```powershell
pwsh -File ./tools/build_pico_apk.ps1
```

指定工具位置和输出名：

```powershell
pwsh -File ./tools/build_pico_apk.ps1 `
    -Godot 'C:/Tools/Godot/Godot.exe' `
    -JavaHome 'C:/Program Files/Android/Android Studio/jbr' `
    -AndroidSdk 'C:/Android/Sdk' `
    -BuildToolsVersion '36.0.0' `
    -AndroidNdk 'C:/Android/Sdk/ndk/27.2.12479018' `
    -OutputName 'PingPongVR-1.0.0-pico-release.apk'
```

可选参数：`-Diagnostics` 生成调试诊断包；`-KeepOptionalLinearAtlases` 保留大型线性 EXR 图集。脚本会检查必要文件，缺少原生工具链、模板、apktool、PICO loader 或签名材料时直接失败，不会静默生成回退 APK。

### 2.4 脚本流程

1. 构建并测试 Windows x86_64 扩展，再用 NDK 编译 Android ARM64 扩展。
2. 读取本地签名配置，在 `build/apk-stage-release/` 或 `build/apk-stage-diagnostics/` 创建独立项目副本；写入包名、模式与日志策略，正式模式执行混淆和原生符号裁剪，再使用 Godot `--export-release Android` 生成基础 APK。
3. 用 apktool 解码，添加 `pvr.app.type=vr`、`pvr.sdk.version=Godot OpenXR 4.7.2`、`pxr.sdk.version_code=5110`。
4. 将 PICO loader 复制到 APK 的 `lib/arm64-v8a/libopenxr_loader.so`。
5. 默认移除可选线性 EXR 的导入产物，保留正常运行使用的 AgX PNG 图集。
6. 用 apktool 重打包，正式模式对资源和原生库执行 DEFLATE level 9 无损压缩（`resources.arsc` 保持未压缩）；设置 `extractNativeLibs=true`，由 Android 安装器提取原生库。随后 zipalign 对齐、apksigner 签名并验证，最后生成 SHA-256。

中间文件写入 `build/`，最终 APK、可选 `.idsig` 和 `.sha256` 写入 `dist/`。两个目录都不提交；不要将清理 `build/` 等同于删除其中的签名密钥。

## 3. Linux 构建

### 3.1 依赖

| 组件 | 版本 / 位置 | 准备方式 |
| --- | --- | --- |
| Godot | 4.7.2 stable；默认 `godot` 或 `.tools/godot/Godot_v4.7.2-stable_linux.x86_64` | 用 `--godot` 指定 |
| Android release 模板 | `~/.local/share/godot/export_templates/4.7.2.stable/android_release.apk` | 安装匹配版本的 export templates；脚本也会检查 `.tools/export_templates/` 并自动链接 |
| Android SDK | `ANDROID_HOME` / `ANDROID_SDK_ROOT`，默认 `~/Android/Sdk` | 安装 platform-tools、Android platform 和 build-tools 36.0.0；可用 `--android-sdk` 覆盖 |
| Java | Android Studio JBR 或兼容 JDK | 设置 `JAVA_HOME`，或用 `--java-home` 指定 |
| apktool | 3.0.3，`.tools/apktool/apktool.jar` | 从 apktool 官方发行获取；也可用 `--apktool` |
| PICO OpenXR loader | `.tools/pico-openxr/libopenxr_loader.so` | 从适用的 PICO OpenXR SDK 获取 ARM64 loader；可用 `--pico-loader` |
| Python | 3；默认 `python3` | 构建 Rust 原生库；可用 `--python` |
| Rust | 1.94.0 + `aarch64-linux-android` target | 见下方安装命令；支持项目内 `.rustup-home` |
| Android NDK | r27 或更新版本 | 设置 `ANDROID_NDK_HOME` / `ANDROID_NDK_ROOT` 或用 `--android-ndk`；未指定时使用 SDK 的 `ndk` 最新版 |
| Shell | Bash 4+ | 执行 `tools/build_pico_apk.sh` |

### 3.2 首次配置

安装 Rust Android target（项目 `rust/rust-toolchain.toml` 选择 1.94.0）：

```sh
rustup target add aarch64-linux-android --toolchain 1.94.0
```

如果 `~/.rustup` 不可写，可以把工具链放到项目内；脚本会自动优先使用 `.rustup-home`：

```sh
export RUSTUP_HOME="$PWD/.rustup-home"
export CARGO_HOME="$PWD/.cargo-cache"
rustup toolchain install 1.94.0 --profile minimal --target aarch64-linux-android
```

设置 Android SDK、NDK 与 Java：

```sh
export JAVA_HOME=/path/to/android-studio/jbr
export ANDROID_HOME="$HOME/Android/Sdk"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/28.2.13676358"
```

准备 apktool 和 PICO loader：

```sh
mkdir -p .tools/apktool .tools/pico-openxr
curl -L -o .tools/apktool/apktool.jar \
  https://github.com/iBotPeaches/Apktool/releases/download/v3.0.3/apktool_3.0.3.jar
cp /path/to/pico-openxr/libopenxr_loader.so .tools/pico-openxr/
```

确认 Godot 模板存在；如果使用编辑器下载的模板，通常位于：

```sh
ls "$HOME/.local/share/godot/export_templates/4.7.2.stable/android_release.apk"
```

Linux 脚本会创建项目内的 `.godot_localappdata` / `.godot_appdata`，自动写入 Android SDK、Java SDK 和调试 keystore 设置，并自动链接 export templates；不需要手工改用户级 Godot 配置。

### 3.3 执行构建

```sh
./tools/build_pico_apk.sh
```

指定工具位置和输出名：

```sh
./tools/build_pico_apk.sh \
  --godot /usr/bin/godot \
  --java-home "$JAVA_HOME" \
  --android-sdk "$ANDROID_HOME" \
  --android-ndk "$ANDROID_NDK_HOME" \
  --build-tools-version 36.0.0 \
  --output-name PingPongVR-1.0.0-pico-release.apk
```

可选参数：

- `--skip-host-build`：跳过 Linux 编辑器扩展及其核心测试；只有已构建过当前平台扩展时才使用。
- `--keep-optional-linear-atlases`：保留大型线性 EXR 图集，用于 `--linear-atlas` 诊断。
- `--apktool`、`--pico-loader`、`--python`：覆盖对应工具路径。

脚本会先运行 `scripts/build_native_physics.py linux --arch x86_64 --test`（ARM64 主机自动使用 `arm64`），再编译 Android ARM64 扩展；缺少 Rust target、NDK、模板、apktool、loader 或签名配置时会明确失败。

### 3.4 脚本流程

1. 构建并测试 Linux 主机 GDExtension，再用 NDK 编译 Android ARM64 扩展。
2. 用项目内 XDG 配置和 release key 调用 Godot `--export-release Android`。
3. 用 apktool 解码并写入 PICO manifest 元数据。
4. 复制 PICO OpenXR loader。
5. 默认删除 `cycles_*.exr-*.ctex` 线性图集。
6. 重打包、zipalign、apksigner 签名、验证并生成 `.sha256`。

`build/` 和 `dist/` 会创建 `.gdignore`，避免 Godot 把上一次解码出来的 APK 内容当作项目资源扫描；导出预设也排除了 `build/`、`dist/`、`.tools/` 和原生库路径。这样重复构建不会出现同一个 `.so` 被打包两次的错误。

### 3.5 输出

最终文件位于 `dist/`：

- `PingPongVR-1.0.0-pico-release.apk`
- `PingPongVR-1.0.0-pico-release.apk.sha256`
- 可选 `.idsig`

`build/` 保留基础 APK、apktool 工作目录和签名中间文件；这些都属于本地产物。

## 4. 验证与安装

确认包名、版本、`arm64-v8a`、PICO / OpenXR 元数据和签名证书，再安装到头显。

Windows：

```powershell
$sdkTools = Join-Path $env:LOCALAPPDATA 'Android/Sdk/build-tools/36.0.0'
$apk = './dist/PingPongVR-1.0.0-pico-release.apk'
& "$sdkTools/apksigner.bat" verify --print-certs --verbose $apk
& "$sdkTools/zipalign.exe" -c -p 4 $apk
& "$sdkTools/aapt2.exe" dump badging $apk
Get-FileHash $apk -Algorithm SHA256
adb install -r $apk
```

Linux：

```sh
BT="$ANDROID_HOME/build-tools/36.0.0"
APK=./dist/PingPongVR-1.0.0-pico-release.apk
"$BT/apksigner" verify --print-certs --verbose "$APK"
"$BT/zipalign" -c -p 4 "$APK"
"$BT/aapt2" dump badging "$APK"
sha256sum "$APK"
adb install -r "$APK"
```

如果旧应用由其他密钥签名，应使用原签名重新构建，或在接受丢失旧应用数据的前提下卸载旧包后安装；`adb install -r -d` 不能绕过签名不一致。

## 5. 可选诊断包

默认包使用 `cycles_hall_agx.png` 与 `cycles_table_agx.png`，会删除只用于 `--linear-atlas` 验证的线性 EXR 导入产物，以减小 APK 体积。

Windows：

```powershell
pwsh -File ./tools/build_pico_apk.ps1 -KeepOptionalLinearAtlases
```

Linux：

```sh
./tools/build_pico_apk.sh --keep-optional-linear-atlases
```

正式包不要启用依赖这些 EXR 的线性验证路径；包体大小以每次实际输出为准。

### 5.1 实机诊断包

Linux：

```sh
./tools/build_pico_apk.sh --diagnostics
```

Windows：

```powershell
pwsh -File ./tools/build_pico_apk.ps1 -Diagnostics
```

安装生成的诊断包：

```sh
adb -s DEVICE_SERIAL install -r dist/PingPongVR-1.0.0-pico-diagnostics.apk
adb -s DEVICE_SERIAL shell am start -n com.miragevr.debug_tt/com.godot.game.GodotAppLauncher
```

包名和应用名在独立导出副本中设置，诊断参数写入生成 APK 的 `assets/_cl_`；源项目和正式导出预设保持可编辑。两种模式都使用 Godot release 引擎模板；诊断模式开启 Android 调试权限（可 `adb shell run-as com.miragevr.debug_tt`）、AI 决策日志、10 Hz 玩法快照、击球/触网/判分事件、近拍碰撞捕获和逐秒帧耗时分布。日志记录有额外开销。

应用保留正常画质与实时头手追踪，忽略旧 `performance.json` 的自动演示和画质覆盖，保留原配置文件。历史性能采集脚本默认面向 `com.miragevr.tt`，不能直接作为新诊断包的配置覆盖入口；当前交互式诊断直接使用下面的独立包名与目录。

日志位于 `/sdcard/Android/data/com.miragevr.debug_tt/files/`：`debug_logs/` 按启动保存详细文本，`physics_telemetry/` 按启动保存 JSONL（含帧耗时分布），`godot-diagnostic.log` 保存引擎输出与错误。测试后保持设备连接，可整目录拉回：

```sh
adb -s DEVICE_SERIAL pull /sdcard/Android/data/com.miragevr.debug_tt/files/ tests/results/device-diagnostics/
```

不要在拉取日志前清除应用数据或卸载。重新启动会为详细文本和 JSONL 建立新会话。正式包使用自身的 `com.miragevr.tt` 数据目录，关闭这些详细记录。

### 5.2 正式包混淆与压缩

两个入口共用 [APK 构建策略](../tools/apk_build_policy.py)。正式模式在独立副本中改写 GDScript 私有字段、内部函数等标识符，并移除注释；Godot 引擎 API 与回调、字符串反射、序列化资源和 shader 接口按需保留。Godot 原生 API 名单由 [API 导出脚本](../tools/export_api_symbols.gd) 从当前引擎收集，GDScript 以压缩二进制模式导出，源 `.gd` 文件不进入 APK。

正式包对项目 Android 原生库执行 `llvm-strip --strip-unneeded`，并对 APK 中的原生库和资源使用 DEFLATE level 9。纹理格式和 XR 默认画质保持一致；压缩以安装包体积为目标，原生库在安装时解压。两种包默认都会移除可选线性 EXR 图集。

`build/release-obfuscation-map.json` 保存私有标识符反向映射，供本地排查正式包问题；映射和构建副本均不会导出到 APK。两种模式使用不同默认输出名与中间目录，同一工作区仍应顺序构建以避免共享 Godot/Cargo 缓存竞争。

更改混淆策略后，除常规回归外，应在混淆副本中运行同一套回归：

```sh
python3 tests/apk_build_policy_test.py
python3 build/apk-stage-release/tests/run_tests.py --fps 72 90 120
```

## 6. 常见问题

- **缺少工具或配置**：按错误路径准备依赖，尤其确认 Godot 4.7.2 模板、Android SDK/build-tools、NDK、JDK、apktool 和 PICO loader 的架构/版本。
- **Godot 模板找不到**：Linux 检查 `~/.local/share/godot/export_templates/4.7.2.stable/`；Windows 检查预设里的 `.tools/export_templates/android_release.apk`。
- **重复 `.so` / `Multiple ZIP entries`**：使用脚本生成的 `build/.gdignore` 和当前导出预设；如果手工在 `build/` 解码过 APK，确保 `build/.gdignore` 存在，删除 `.godot/extension_list.cfg` 中指向 `res://build/` 的旧项后重新导入。
- **签名失败或路径找不到**：Windows 的 `storeFile=C:\...` 在 Linux 会被映射为 `build/keystore/` 下的同名文件；自定义 keystore 请改成实际 Unix 路径。密码和 keyAlias 必须与证书匹配。
- **PICO 启动失败**：检查 `libopenxr_loader.so` 的 ARM64 架构、SDK 编码、manifest 的 `pvr.*` 元数据和设备 OpenXR runtime。
- **性能与预期不符**：先确认包的模式与日志开销；正式包与交互式诊断包均忽略历史 `performance.json` 覆盖，按[性能文档](performance.md)重新采样；请求 90 Hz 不代表稳定 90 FPS。
