param(
    [string]$OutputName = "",
    [switch]$Diagnostics,
    [switch]$KeepOptionalLinearAtlases,
    [string]$Godot = (Join-Path $PSScriptRoot "..\.tools\godot\Godot_v4.7.2-stable_win64_console.exe"),
    [string]$JavaHome = $(if ($env:JAVA_HOME) { $env:JAVA_HOME } else { "C:\Program Files\Android\Android Studio\jbr" }),
    [string]$AndroidSdk = $(if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA "Android\Sdk" }),
    [string]$BuildToolsVersion = "36.0.0",
    [string]$Python = "python",
    [string]$AndroidNdk = $(if ($env:ANDROID_NDK_HOME) { $env:ANDROID_NDK_HOME } elseif ($env:ANDROID_NDK_ROOT) { $env:ANDROID_NDK_ROOT } else { "" })
)

$ErrorActionPreference = "Stop"
$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $root

$buildMode = if ($Diagnostics) { "diagnostics" } else { "release" }
if (-not $OutputName) { $OutputName = "PingPongVR-1.0.0-pico-$buildMode.apk" }
if ($OutputName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*\.apk$') {
    throw "OutputName must be a plain APK filename, without directories."
}
$godot = (Get-Command $Godot -ErrorAction Stop).Source
$apktool = Join-Path $root ".tools\apktool.jar"
$picoLoader = Join-Path $root ".tools\pico-openxr\libopenxr_loader.so"
$keystorePropsPath = Join-Path $root "build\keystore\keystore.properties"
$localAppData = Join-Path $root ".tools\godot_appdata"
$buildTools = Join-Path $AndroidSdk "build-tools\$BuildToolsVersion"

foreach ($path in @($godot, $apktool, $picoLoader, $keystorePropsPath,
        (Join-Path $root ".tools\export_templates\android_release.apk"),
        (Join-Path $JavaHome "bin\java.exe"),
        (Join-Path $AndroidSdk "platform-tools\adb.exe"),
        (Join-Path $buildTools "zipalign.exe"),
        (Join-Path $buildTools "apksigner.bat"),
        (Join-Path $localAppData "Godot\editor_settings-4.7.tres"))) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Missing required file: $path. See docs/apk-build.md for toolchain setup."
    }
}

# Build both the editor host library and the PICO ARM64 library before export.
# A release APK must never silently ship the GDScript fallback because a native
# artifact was forgotten. Rust sources and caches are excluded by the preset.
if (-not $AndroidNdk) {
    $ndkRoot = Join-Path $AndroidSdk "ndk"
    if (Test-Path -LiteralPath $ndkRoot -PathType Container) {
        $candidate = Get-ChildItem -LiteralPath $ndkRoot -Directory |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' } |
            Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
        if ($candidate) { $AndroidNdk = $candidate.FullName }
    }
}
if (-not $AndroidNdk) { throw "Set -AndroidNdk or ANDROID_NDK_HOME to an installed Android NDK r27+." }
& $Python (Join-Path $root "scripts\build_native_physics.py") windows --arch x86_64 --test
if ($LASTEXITCODE -ne 0) { throw "Native host physics build failed" }
& $Python (Join-Path $root "scripts\build_native_physics.py") android --arch arm64 --ndk $AndroidNdk
if ($LASTEXITCODE -ne 0) { throw "Native PICO ARM64 physics build failed" }

$props = @{}
Get-Content $keystorePropsPath | ForEach-Object {
    $i = $_.IndexOf("=")
    if ($i -gt 0) { $props[$_.Substring(0, $i)] = $_.Substring($i + 1) }
}

$buildDir = Join-Path $root "build"
$distDir = Join-Path $root "dist"
$baseApk = Join-Path $buildDir "PingPongVR-base-$buildMode.apk"
$apktoolDir = Join-Path $buildDir "apktool-pico-$buildMode"
$unsignedApk = Join-Path $buildDir "PingPongVR-pico-$buildMode-unsigned.apk"
$alignedApk = Join-Path $buildDir "PingPongVR-pico-$buildMode-aligned.apk"
$finalApk = Join-Path $distDir $OutputName
New-Item -ItemType Directory -Force $buildDir, $distDir | Out-Null
# Keep Godot from scanning previously decoded APK contents as project resources
# during a subsequent export. Only the export output belongs in these folders.
$null = New-Item -ItemType File -Force (Join-Path $buildDir ".gdignore")
$null = New-Item -ItemType File -Force (Join-Path $distDir ".gdignore")

# 1. Godot release export (XR mode is encoded in the export preset).
$env:APPDATA = $localAppData
$exportTemp = Join-Path $root ".tools\export-temp"
New-Item -ItemType Directory -Force $exportTemp | Out-Null
$env:TEMP = $exportTemp
$env:TMP = $exportTemp
$env:JAVA_HOME = $javaHome
$env:PATH = "$javaHome\bin;$env:PATH"
$env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH = $props["storeFile"]
$env:GODOT_ANDROID_KEYSTORE_RELEASE_USER = $props["keyAlias"]
$env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD = $props["storePassword"]
& $godot --headless --xr-mode off --editor --import --path $root
if ($LASTEXITCODE -ne 0) { throw "Root import failed" }
$symbols = Join-Path $buildDir "engine-api-symbols.json"
& $godot --headless --xr-mode off --path $root --script res://tools/export_api_symbols.gd -- $symbols
if ($LASTEXITCODE -ne 0) { throw "Engine API discovery failed" }
$stageDir = Join-Path $buildDir "apk-stage-$buildMode"
$policy = Join-Path $root "tools/apk_build_policy.py"
& $Python $policy prepare --stage $stageDir --mode $buildMode --symbols $symbols
if ($LASTEXITCODE -ne 0) { throw "APK staging failed" }
if (-not $Diagnostics) {
    $stripTool = Join-Path $AndroidNdk "toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-strip.exe"
    & $stripTool --strip-unneeded (Join-Path $stageDir "addons/pingpong_physics/bin/libpingpong_godot.android.arm64.so")
    if ($LASTEXITCODE -ne 0) { throw "Native symbol stripping failed" }
}
& $godot --headless --xr-mode off --editor --import --path $stageDir
if ($LASTEXITCODE -ne 0) { throw "Staging import failed" }
& $godot --headless --xr-mode off --path $stageDir --export-release "Android" $baseApk
if ($LASTEXITCODE -ne 0) { throw "Godot export failed with exit code $LASTEXITCODE" }

# 2. Decode and patch the Android manifest for PICO, then add PICO's OpenXR loader.
if (Test-Path $apktoolDir) { Remove-Item $apktoolDir -Recurse -Force }
$apktoolHome = Join-Path $buildDir "apktool-home"
New-Item -ItemType Directory -Force (Join-Path $apktoolHome "AppData\Local\apktool\framework") | Out-Null
$env:JAVA_TOOL_OPTIONS = "-Duser.home=$apktoolHome"
& "$javaHome\bin\java.exe" -jar $apktool d -f -s -o $apktoolDir $baseApk
if ($LASTEXITCODE -ne 0) { throw "apktool decode failed" }

& $Python $policy patch --decoded $apktoolDir --mode $buildMode
if ($LASTEXITCODE -ne 0) { throw "APK mode policy failed" }

$libDir = Join-Path $apktoolDir "lib\arm64-v8a"
New-Item -ItemType Directory -Force $libDir | Out-Null
Copy-Item $picoLoader (Join-Path $libDir "libopenxr_loader.so") -Force

# The default render path samples the display-referred *_agx.png atlases. The
# full linear EXR atlases are retained in the project for --linear-atlas
# validation but only bloat the shipping APK, so leave them out of the package.
if (-not $KeepOptionalLinearAtlases) {
    $importedDir = Join-Path $apktoolDir "assets\.godot\imported"
    if (Test-Path $importedDir) {
        $optionalAtlases = @(Get-ChildItem -Path $importedDir -Filter "cycles_*.exr-*.ctex" -File -ErrorAction SilentlyContinue)
        if ($optionalAtlases.Count -gt 0) {
            $removedMb = (($optionalAtlases | Measure-Object -Property Length -Sum).Sum / 1MB)
            $optionalAtlases | Remove-Item -Force
            Write-Output ("Stripped optional linear lightmap atlases: {0:N1} MB" -f $removedMb)
        }
    }
}

& "$javaHome\bin\java.exe" -jar $apktool b -f -o $unsignedApk $apktoolDir
if ($LASTEXITCODE -ne 0) { throw "apktool build failed" }

# 3. Align and sign with the project's local release key.
$alignInput = $unsignedApk
if (-not $Diagnostics) {
    $alignInput = Join-Path $buildDir "PingPongVR-pico-release-compressed.apk"
    & $Python $policy compress $unsignedApk $alignInput
    if ($LASTEXITCODE -ne 0) { throw "Release compression failed" }
}
& (Join-Path $buildTools "zipalign.exe") -p -f 4 $alignInput $alignedApk
if ($LASTEXITCODE -ne 0) { throw "zipalign failed" }
& (Join-Path $buildTools "apksigner.bat") sign --verbose --ks $props["storeFile"] --ks-pass "pass:$($props['storePassword'])" --ks-key-alias $props["keyAlias"] --out $finalApk $alignedApk
if ($LASTEXITCODE -ne 0) { throw "apksigner failed" }

& (Join-Path $buildTools "apksigner.bat") verify --verbose $finalApk
if ($LASTEXITCODE -ne 0) { throw "APK signature verification failed" }

$hash = (Get-FileHash -Algorithm SHA256 $finalApk).Hash
"$($hash.ToLower())  $([System.IO.Path]::GetFileName($finalApk))" | Set-Content -Path "$finalApk.sha256" -Encoding ascii

Write-Output "Built: $finalApk"
Write-Output "SHA256: $hash"
Get-Item $finalApk | Select-Object FullName, Length, LastWriteTime
