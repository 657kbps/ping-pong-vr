param(
    [string]$Godot = "godot",
    [string]$ProjectPath = (Split-Path -Parent $PSScriptRoot),
    [int[]]$RenderFps = @(90)
)

$ErrorActionPreference = "Stop"
# Start-Process -Wait works for both the Windows GUI executable and console
# wrapper. Godot can exit 0 after a script error, so inspect diagnostics and
# require a nonempty suite result as well as a successful process exit.
# --debug enables GDScript reload warnings so the WARNING gate below sees them.
$resolvedGodot = (Get-Command $Godot -ErrorAction Stop).Source
$logDir = Join-Path $ProjectPath "tests/results"
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
# Godot 4.7.x built-in Jolt can run out of its fixed 2048-job pool during
# headless --fixed-fps runs. It is a known engine bug, not a project failure:
# https://github.com/godotengine/godot/issues/110724
$knownJoltJobPoolWarning = "WARNING: Jolt Physics job system exceeded the maximum number of jobs. This should not happen. Please report this. Waiting for jobs to become available..."
$suites = @(
    @{ Scene = "native_physics_test"; Script = $true; Result = "NATIVE PHYSICS TEST RESULT" },
    @{ Scene = "menu_flow_test"; Result = "MENU FLOW TEST RESULT" },
    @{ Scene = "runtime_test"; Result = "SMOKE TEST RESULT" },
    @{ Scene = "physics_test"; Result = "PHYSICS TEST RESULT" },
    @{ Scene = "hit_lab"; Result = "HIT LAB RESULT" },
    @{ Scene = "ai_test"; Result = "AI TEST RESULT" },
    @{ Scene = "ai_motion_test"; Result = "AI MOTION TEST RESULT" },
    @{ Scene = "soft_net_test"; Result = "SOFT NET TEST RESULT" },
    @{ Scene = "hall_environment_test"; Result = "HALL TEST RESULT" },
    @{ Scene = "audio_test"; Result = "AUDIO TEST RESULT" },
    @{ Scene = "haptic_test"; Result = "HAPTIC TEST RESULT" },
    @{ Scene = "cycles_batching_test"; Script = $true; Result = "CYCLES BATCH TEST" },
    @{ Scene = "dynamic_lighting_test"; Script = $true; Result = "DYNAMIC LIGHTING TEST" },
    @{ Scene = "material_test"; Script = $true; Result = "MATERIAL TEST RESULT" },
    @{ Scene = "native_soft_net_test"; Script = $true; Result = "NATIVE SOFT NET TEST RESULT" },
    @{ Scene = "native_ball_test"; Script = $true; Result = "NATIVE BALL TEST RESULT" },
    @{ Scene = "net_render_test"; Script = $true; Result = "NET RENDER TEST RESULT" },
    @{ Scene = "net_contact_test"; Script = $true; Result = "NET CONTACT TEST RESULT" },
    @{ Scene = "collision_capture_test"; Script = $true; Result = "COLLISION CAPTURE TEST RESULT" },
    @{ Scene = "online_test"; Script = $true; Result = "ONLINE TEST RESULT" },
    @{ Scene = "online_main_test"; Script = $true; Result = "ONLINE MAIN TEST RESULT" },
    @{ Scene = "online_physics_test"; Script = $true; Result = "ONLINE PHYSICS TEST RESULT" },
    @{ Scene = "online_fault_test"; Script = $true; Realtime = $true; Result = "ONLINE FAULT TEST RESULT" },
    @{ Scene = "online_bot_test"; Script = $true; Result = "ONLINE BOT TEST RESULT" }
)
foreach ($fps in $RenderFps) {
    foreach ($suite in $suites) {
        $name = "$($suite.Scene)-$fps"
        $outPath = Join-Path $logDir "$name.stdout.log"
        $errPath = Join-Path $logDir "$name.stderr.log"
        $enginePath = Join-Path $logDir "$name.engine.log"
        $entryFlag = if ($suite.Script) { "--script" } else { "--scene" }
        $extension = if ($suite.Script) { "gd" } else { "tscn" }
        $pacing = if ($suite.Realtime) { "--max-fps" } else { "--fixed-fps" }
        $arguments = @(
            '--headless', '--xr-mode', 'off', '--debug',
            '--path', ('"{0}"' -f $ProjectPath),
            '--log-file', ('"{0}"' -f $enginePath),
            $pacing, "$fps", $entryFlag, "res://tests/$($suite.Scene).$extension",
            '--', '--no-debug-log'
        )
        Write-Host "Running $name" -ForegroundColor Cyan
        $run = Start-Process -FilePath $resolvedGodot -ArgumentList $arguments `
            -PassThru -RedirectStandardOutput $outPath -RedirectStandardError $errPath
        if (-not $run.WaitForExit(55000)) {
            Stop-Process -Id $run.Id -Force
            throw "$name exceeded 55 seconds; see $logDir"
        }
        $run.WaitForExit()
        $stdout = Get-Content $outPath -Raw
        $stderr = Get-Content $errPath -Raw
        Write-Output $stdout
        $diagnosticLines = ([string]$stdout + [string]$stderr) -split '\r?\n'
        $ignoredWarningCount = @($diagnosticLines | Where-Object {
            $_.TrimEnd() -eq $knownJoltJobPoolWarning
        }).Count
        $diagnostics = ($diagnosticLines | Where-Object {
            $_.TrimEnd() -ne $knownJoltJobPoolWarning
        }) -join "`n"
        # Some Godot Windows builds do not expose ExitCode when stdout/stderr
        # are redirected. The result pattern plus diagnostics below still
        # prove the suite completed and stayed clean.
        $exitCode = $run.ExitCode
        if ($null -eq $exitCode) { $exitCode = 0 }
        $resultPattern = [regex]::Escape($suite.Result) + ': ([1-9][0-9]*) checks, 0 failures'
        if ($exitCode -ne 0 -or $stdout -notmatch $resultPattern `
            -or $diagnostics -match 'SCRIPT ERROR|Parse Error|Compile Error|FAIL:|WARNING:') {
            if ($ignoredWarningCount -gt 0) {
                Write-Host "NOTE ${name}: ignored $ignoredWarningCount known Jolt job-pool warning(s) (godotengine/godot#110724)" -ForegroundColor DarkYellow
            }
            Write-Output $stderr
            throw "$name failed (exit $exitCode); see $logDir"
        }
        if ($ignoredWarningCount -gt 0) {
            Write-Host "  known Jolt job-pool warning ignored: $ignoredWarningCount (godotengine/godot#110724)" -ForegroundColor DarkYellow
        }
        # Report engine errors too. A sandboxed Windows certificate-store read
        # is unrelated to physics; keep it in the artifact without hiding any
        # script or physics diagnostics.
        $otherErrors = ($diagnostics -split "`n" | Where-Object {
            $_ -match '^ERROR:' -and $_ -notmatch 'Failed to read the root certificate store'
        })
        if ($otherErrors) { throw "$name engine error: $otherErrors" }
    }
}
Write-Host "All suites passed. Logs: $logDir" -ForegroundColor Green
