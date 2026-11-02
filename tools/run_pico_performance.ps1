param(
    [Parameter(Mandatory=$true)][string]$ConfigPath,
    [string]$ApkPath = "",
    [string]$Name = "pico-performance",
    [ValidateRange(10,3600)][int]$Seconds = 130,
    [switch]$KeepConfig
)
$ErrorActionPreference = "Stop"
$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ($Name -notmatch '^[a-zA-Z0-9_-]+$') { throw "Name must be a simple result label." }
$adb = Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"
$config = (Resolve-Path $ConfigPath).Path
$outDir = Join-Path $root "tests\results\$Name"
New-Item -ItemType Directory -Force $outDir | Out-Null
$remoteConfig = "/sdcard/Android/data/com.miragevr.tt/files/performance.json"
& $adb shell am force-stop com.miragevr.tt
if ($ApkPath) {
    & $adb install -r (Resolve-Path $ApkPath).Path
    if ($LASTEXITCODE -ne 0) { throw "APK installation failed." }
}
& $adb push $config $remoteConfig
if ($LASTEXITCODE -ne 0) { throw "Cannot upload performance configuration." }
$deviceStart = (& $adb shell date '+%Y-%m-%dT%H:%M:%S%z') -join ''
& $adb shell am start -n com.miragevr.tt/com.godot.game.GodotAppLauncher
if ($LASTEXITCODE -ne 0) { throw "Cannot launch PICO app." }
$run = @{ host_start = (Get-Date).ToString("o"); device_start = $deviceStart; seconds = $Seconds; config = (Get-Content $config -Raw | ConvertFrom-Json) }
$timer = [Diagnostics.Stopwatch]::StartNew()
while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
    Start-Sleep -Seconds 10
    Write-Output ("PICO sample {0:N0}/{1}s" -f $timer.Elapsed.TotalSeconds, $Seconds)
}
$run.app_pid = ((& $adb shell pidof com.miragevr.tt) -join '').Trim()
& $adb shell logcat -d -t 60000 -s PxrMetric:I godot:I APxrRuntime:W xrt_session:W > (Join-Path $outDir "device.log")
& $adb shell dumpsys thermalservice > (Join-Path $outDir "thermal.txt")
& $adb shell dumpsys battery > (Join-Path $outDir "battery.txt")
& $adb shell screencap -p /sdcard/Pictures/ping-pong-performance.png
& $adb pull /sdcard/Pictures/ping-pong-performance.png (Join-Path $outDir "screen.png")
if ($ApkPath) { $run.apk_sha256 = (Get-FileHash -Algorithm SHA256 (Resolve-Path $ApkPath).Path).Hash }
$run | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $outDir "run.json") -Encoding utf8
if (-not $KeepConfig) {
    # This exact file was uploaded by this run. Remove it and restore ordinary play.
    & $adb shell am force-stop com.miragevr.tt
    & $adb shell rm /sdcard/Android/data/com.miragevr.tt/files/performance.json
    & $adb shell am start -n com.miragevr.tt/com.godot.game.GodotAppLauncher
}
Write-Output "Results: $outDir"
