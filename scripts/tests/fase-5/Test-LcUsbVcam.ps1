# Test-LcUsbVcam.ps1 — RS-S-usb: Samsung real -> USB (adb reverse) -> desktop -> câmera virtual "LocalCamera"
# com quadros vivos (vcam-probe --expect-live). Pré-condição: câmera virtual já instalada (dev-setup).
# Reaproveita o lançamento isolado de Test-LcUsbConnect.ps1. Prazo total 480 s. Serial só com 4 caracteres.
param([string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')), [int]$DeadlineSeconds = 480,
    [string]$EvidencePath = (Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-5\RS-S-usb\usb-vcam.json'))
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetTempPath()) ('RSUSB-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{ task = 'RS-S-usb'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null); stages = [Collections.Generic.List[string]]::new(); checks = [ordered]@{}; probe = $null; cleanup = $null }
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9239
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1')
function Get-Frames { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") }
function Invoke-PhoneAdb([string[]]$Arguments, [int]$TimeoutSeconds = 8) { Invoke-Lt302AdbPrivate -Arguments (@('-s', $phone.Serial) + $Arguments) -TimeoutSeconds $TimeoutSeconds }
$job = $null; $phone = $null; $port = $null; $probeExe = Join-Path $Repo 'target\release\vcam-probe.exe'
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
try {
    Add-Stage 'preflight'
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'RS_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9239, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "RS_PORT_BUSY:$p" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4))
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    if (!$state.PackagesInstalled) { throw 'RS_APP_MISSING' }
    if ($state.PreexistingProcess) { throw 'RS_APP_RUNNING' }
    $checks.listBefore = @(& $probeExe --list 2>&1 | ForEach-Object { ($_ -split "`t")[0] })
    [void][IO.Directory]::CreateDirectory($work)
    $profileRoot = Join-Path $work 'profile'
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data')); [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $configPath = Join-Path $work 'tauri-config.json'
    (@{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
    $launcherPath = Join-Path $work 'launch.ps1'; $launcherLog = Join-Path $work 'launcher.log'
    @"
param([string]`$Gate,[string]`$Repo,[string]`$Config,[string]`$Log)
while (!(Test-Path -LiteralPath `$Gate)) { Start-Sleep -Milliseconds 25 }
Set-Location -LiteralPath `$Repo
& pnpm --filter desktop tauri dev --release --no-watch --config `$Config 2>&1 | Out-File -FilePath `$Log -Encoding utf8
exit `$LASTEXITCODE
"@ | Set-Content -LiteralPath $launcherPath -Encoding utf8
    Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
    $job = [F3T10OwnedJob]::CreateKillOnClose()
    Add-Stage 'launch'
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command pwsh -ErrorAction Stop).Source; $psi.WorkingDirectory = $Repo; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
    $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--remote-debugging-port=9239 --remote-debugging-address=127.0.0.1'
    foreach ($arg in @('-NoProfile', '-File', $launcherPath, '-Gate', (Join-Path $work 'gate'), '-Repo', $Repo, '-Config', $configPath, '-Log', $launcherLog)) { [void]$psi.ArgumentList.Add($arg) }
    $launcherProc = [Diagnostics.Process]::new(); $launcherProc.StartInfo = $psi; [void]$launcherProc.Start()
    $null = $launcherProc.StandardOutput.ReadToEndAsync(); $null = $launcherProc.StandardError.ReadToEndAsync()
    $job.AssignProcess($launcherProc)
    [IO.File]::WriteAllText((Join-Path $work 'gate'), 'go', [Text.UTF8Encoding]::new($false))
    Wait-LcUntil {
        if ($launcherProc.HasExited) { throw "RS_LAUNCHER_EXITED:$($launcherProc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9239 -ErrorAction SilentlyContinue | Where-Object LocalAddress -in @('127.0.0.1', '::1')).Count -gt 0
    } 150 'RS_CDP_TIMEOUT'
    Wait-LcUntil {
        $snap = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('adb_devices')"
        @(@($snap.devices) | Where-Object { $_.serialShort -eq $checks.serialShort -and $_.state -eq 'device' }).Count -gt 0
    } 60 'RS_TRACKER_NOT_READY'
    $power = Invoke-PhoneAdb @('shell', 'dumpsys', 'power') 10
    $checks.wakefulness = if ($power -match 'mWakefulness=(\w+)') { $Matches[1] } else { 'unknown' }
    $port = [int](Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')").effectivePort
    $checks.port = $port
    Add-Stage 'connect-usb'
    $f0 = Get-Frames
    Invoke-PreviewJS "(() => { window.__lcConnectError = null; window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$($checks.serialShort)' }).catch(e => { window.__lcConnectError = String((e && e.message) || e); }); return true; })()" | Out-Null
    Wait-LcUntil { $f = Get-Frames; ($f -gt $f0) -or ($f -ge 1 -and $f -lt $f0) } 45 'RS_NO_PREVIEW'
    $checks.connectError = Invoke-PreviewJS "window.__lcConnectError"
    $rev = Invoke-PhoneAdb @('reverse', '--list')
    $checks.reverseList = (@($rev -split "`n" | Where-Object { $_ -match 'tcp:' } | ForEach-Object { $_.Trim() -replace '^\S+\s+', '' }) -join ' | ')
    $checks.usbReverseTcp48650 = [bool]($rev -match "tcp:$port")
    $checks.noDialog = -not [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')")
    $checks.transportUsb = [bool]($checks.usbReverseTcp48650 -and (@(Get-NetTCPConnection -State Established -LocalPort $port -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -in @('127.0.0.1', '::1') }).Count -gt 0))
    $checks.previewFrames = Get-Frames
    Add-Stage 'probe-live'
    $json = Join-Path $work 'probe.json'
    $pr = Start-Process -FilePath $probeExe -ArgumentList @('--name', 'LocalCamera', '--frames', '60', '--timeout-s', '30', '--json', $json, '--expect-live') -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $work 'probe.out')
    if (!$pr.WaitForExit(50000)) { try { $pr.Kill($true) } catch { }; throw 'RS_PROBE_HARD_TIMEOUT' }
    $pr.WaitForExit()
    $checks.probeExit = $pr.ExitCode
    if (Test-Path $json) { $report.probe = Get-Content -Raw $json | ConvertFrom-Json }
    $checks.previewFramesAfter = Get-Frames
    $checks.liveOnCamera = ($pr.ExitCode -eq 0 -and $report.probe -and $report.probe.pass)
    $report.status = if ($checks.liveOnCamera -and $checks.transportUsb) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $report.failure = [string]$_.Exception.Message
    if ($report.failure.Length -gt 200) { $report.failure = $report.failure.Substring(0, 200) }
} finally {
    $cl = [ordered]@{}
    try { if ($phone -and $port) { [void](Invoke-PhoneAdb @('reverse', '--remove', "tcp:$port")) } } catch { }
    try { if ($phone) { [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app')) } } catch { }
    if ($job) { try { $job.Dispose() } catch { } }
    Get-Process desktop -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $desktopExe } | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
    $cl.desktopGone = -not (Get-Process desktop -ErrorAction SilentlyContinue)
    $cl.appIdle = if ($phone) { $null -eq (Get-PackageProcessId 'com.localcamera.app') } else { $null }
    $cl.reverseEmpty = if ($phone) { -not [bool]((Invoke-PhoneAdb @('reverse', '--list')) -match 'tcp:') } else { $null }
    $cl.portsFree = -not (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object LocalPort -in 9239, 9241, 1420, 48650)
    $report.cleanup = $cl
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "RSUSB $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
