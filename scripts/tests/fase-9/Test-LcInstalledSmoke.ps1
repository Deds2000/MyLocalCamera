# F9-T07 (AT-9.08 adaptado): fumaca do app INSTALADO (%ProgramFiles%\LocalCamera\desktop.exe) com o Samsung real por USB.
#  (i) preview do PC desenha; (ii) vcam-probe le >= 90 quadros a >= 28 fps da camera "LocalCamera";
#  (iii) bipe REAL do celular chega em "CABLE Output" (cable-probe, ~10 bipes); (iv) o app fecha limpo.
# Evidencia so com numeros/estados. Sem serial/IP/audio/imagem. Nunca `adb kill-server`. Sem elevacao.
# -CleanupOnly: limpeza de uma execucao interrompida (Wi-Fi, reverse, app do celular, desktop instalado, dados do app).
# Pre-requisitos: app instalado (install.ps1), VB-CABLE, `cargo build -p vcam-probe -p cable-probe --release`, APK debug,
# celular desbloqueado, volume de midia audivel. Usada por Test-LcInstalled.ps1 -Stage Smoke (com watchdog externo).
param([string]$EvidencePath, [int]$DeadlineSeconds = 540, [int]$BeepCount = 10, [int]$ProbeSeconds = 18, [switch]$CleanupOnly)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcInstalled.Common.ps1')
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
if (-not $EvidencePath) { $EvidencePath = Join-Path $repo 'docs\tests\evidence\fase-9\F9-T07\smoke.json' }

if ($CleanupOnly) {   # so recursos proprios deste teste; idempotente
    $cl = [ordered]@{ task = 'F9-T07'; mode = 'CLEANUP_ONLY' }
    try {
        $phone = Get-Lt302AndroidDevice -AdbTransport Usb
        $script:LcF6 = @{ Phone = $phone; Port = 48650; WifiDisabled = $true; Job = $null; DesktopExe = $script:LcInstExe
            Work = (Join-Path $script:LcInstWork 'run-none') }
        $cl.session = Stop-LcF6Session
    } catch { $cl.session = 'PHONE_UNAVAILABLE' }
    $cl.appData = Restore-LcAppData
    $cl | ConvertTo-Json -Depth 6
    exit 0
}

$pkg = 'com.localcamera.app'; $hook = "$pkg/$pkg.debug.AudioBeepHook"
$vcamExe = Join-Path $repo 'target\release\vcam-probe.exe'; $cableExe = Join-Path $repo 'target\release\cable-probe.exe'
$limits = [ordered]@{ minVcamFrames = 90; minVcamFps = 28; freqHz = 1000; freqToleranceHz = 20; beepsExpected = $BeepCount
    beepsMin = [int][math]::Ceiling($BeepCount * 25 / 30); maxBeepIntervalMs = 1500; samplesTolerance = 0.005; maxDigitalSilenceMs = 500; closeSeconds = 15 }
$script:Probe = $null; $runId = $null; $appDataRestore = $null
$report = [ordered]@{ task = 'F9-T07'; test = 'AT-9.08'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o'); buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null)
    target = 'installed desktop.exe + Samsung real via USB'; limits = $limits; checks = [ordered]@{}; stages = [Collections.Generic.List[string]]::new()
    video = $null; audio = $null; cleanup = $null; appData = $null }
function Stage([string]$n) { $report.stages.Add("$n@$([int]$clock.Elapsed.TotalSeconds)s"); Write-Host "STAGE $n t=$([int]$clock.Elapsed.TotalSeconds)s" }
function Adb([string[]]$a, [int]$t = 10) { Invoke-PhoneAdb @($a | Where-Object { $_ }) $t }
function Get-AppPid { try { $o = ((Adb @('shell', 'pidof', $pkg) 8) -join ' ').Trim(); if ($o -match '^(\d+)') { return [int]$Matches[1] } } catch { }; return $null }
function Get-AudioState {
    $r = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('audio_get_state').then(s => JSON.stringify(s), e => JSON.stringify({ error: String((e && e.message) || e) }))"
    if ($r) { return ($r | ConvertFrom-Json) } else { return $null }
}
function Get-BeepLog([string]$id) { ((Adb @('logcat', '-d', '-s', 'AudioBeepHook:V') 15) -join "`n") -split "`r?`n" | Where-Object { $_ -match "runId=$id" } }
function Send-Beep([string]$id) {
    $o = (Adb @('shell', 'am', 'broadcast', '-n', $hook, '-a', "$pkg.debug.AUDIO_BEEP", '--ei', 'count', "$BeepCount", '--ei', 'freq', "$($limits.freqHz)",
        '--ei', 'beepMs', '300', '--ei', 'volumePct', '40', '--es', 'runId', $id) 15) -join ' '
    return ($o -match 'Broadcast completed' -and $o -notmatch 'Permission Denial|Error')
}
function Stop-Beep { try { [void](Adb @('shell', 'am', 'broadcast', '-n', $hook, '-a', "$pkg.debug.AUDIO_BEEP", '--ez', 'stop', 'true') 10) } catch { } }
function Stop-ProbeTree { if ($script:Probe -and -not $script:Probe.HasExited) { try { & taskkill.exe /T /F /PID $script:Probe.Id 2>&1 | Out-Null } catch { }; try { [void]$script:Probe.WaitForExit(5000) } catch { } } }
function Start-Tool([string]$exe, [string[]]$a, [string]$out) { Start-Process -FilePath $exe -ArgumentList $a -RedirectStandardOutput $out -RedirectStandardError ($out + '.err') -NoNewWindow -PassThru }

try {
    foreach ($t in $vcamExe, $cableExe) { if (-not (Test-Path -LiteralPath $t)) { throw 'SMOKE_NO_PROBE_BINARY' } }
    $vb = (& pwsh -NoProfile -File (Join-Path $repo 'scripts\vbcable-setup.ps1') -Status) | ConvertFrom-Json
    $report.checks.vbCableInstalled = [bool]$vb.installed
    if (-not $vb.installed) { throw 'SMOKE_VBCABLE_MISSING' }
    Stage 'session-start'
    $s = Start-LcInstalledSession
    $report.checks.session = $s.Checks
    $report.checks.installedExeRunning = [bool]($s.Proc -and -not $s.Proc.HasExited)
    $pid0 = Get-AppPid; $report.checks.phoneAppRunning = ($null -ne $pid0)
    $ui = (Adb @('shell', 'dumpsys', 'window') 20) -join "`n"
    if ($ui -match '(?:mDreamingLockscreen|isKeyguardShowing|mShowingLockscreen)=true') { throw 'SMOKE_PHONE_LOCKED' }

    Stage 'video'
    $f0 = Get-Frames
    Wait-Until { (Get-Frames) -ge ($f0 + 30) } 30 'SMOKE_PREVIEW_NOT_RISING'
    $framesPc = Get-Frames
    $vjson = Join-Path $s.Work 'vcam.json'
    $vp = Start-Tool $vcamExe @('--name', 'LocalCamera', '--frames', '90', '--timeout-s', '40', '--expect-live', '--json', $vjson) (Join-Path $s.Work 'vcam.out')
    if (-not $vp.WaitForExit(55000)) { try { $vp.Kill($true) } catch { }; throw 'SMOKE_VCAM_PROBE_DEADLINE' }
    $vr = if (Test-Path -LiteralPath $vjson) { (Get-Content -LiteralPath $vjson -Raw | ConvertFrom-Json) } else { $null }
    $report.video = [ordered]@{ previewFramesBefore = $f0; previewFramesAfterRise = $framesPc; probeExit = $vp.ExitCode
        frames = if ($vr) { $vr.frames } else { $null }; fps = if ($vr) { [math]::Round([double]$vr.fps, 2) } else { $null }
        width = if ($vr) { $vr.width } else { $null }; height = if ($vr) { $vr.height } else { $null }
        repeats = if ($vr) { $vr.repeats } else { $null }; gaps = if ($vr) { $vr.gaps } else { $null }
        segments = if ($vr) { (@($vr.segments | ForEach-Object { "$($_.kind):$($_.frames)" }) -join '>') } else { $null }; probePass = [bool]($vr -and $vr.pass) }
    $report.checks.previewRising = ($framesPc -ge $f0 + 30)
    $report.checks.vcamFrames = [bool]($vr -and [int]$vr.frames -ge $limits.minVcamFrames)
    $report.checks.vcamFps = [bool]($vr -and [double]$vr.fps -ge $limits.minVcamFps)
    $report.checks.vcamLive = [bool]($vr -and $vr.pass -and $vp.ExitCode -eq 0)

    Stage 'audio'
    Wait-Until { $st = Get-AudioState; $st -and $st.state -eq 'playing' } 45 'SMOKE_AUDIO_NOT_PLAYING'
    $runId = 'inst' + (Get-Date).ToString('HHmmss')
    $ajson = Join-Path $s.Work 'cable.json'
    $script:Probe = Start-Tool $cableExe @('--seconds', "$ProbeSeconds", '--freq', "$($limits.freqHz)") $ajson
    Start-Sleep -Seconds 2
    $report.checks.beepBroadcastAccepted = Send-Beep $runId
    if (-not $report.checks.beepBroadcastAccepted) { throw 'SMOKE_BEEP_BROADCAST_REJECTED' }
    if (-not $script:Probe.WaitForExit(($ProbeSeconds + 30) * 1000)) { throw 'SMOKE_CABLE_PROBE_DEADLINE' }
    Wait-Until { (Get-BeepLog $runId) -match 'BEEP_DONE' } 15 'SMOKE_BEEP_NOT_DONE'
    $log = (Get-BeepLog $runId) -join "`n"
    $played = if ($log -match 'BEEP_DONE[^\r\n]*played=(\d+)') { [int]$Matches[1] } else { $null }
    $pr = (Get-Content -LiteralPath $ajson -Raw) | ConvertFrom-Json; $a = $pr.analysis
    $report.audio = [ordered]@{ probeStatus = $pr.status; beepsPlayed = $played; dominantHz = if ($a) { $a.dominantHz } else { $null }
        beepCount = if ($a) { $a.beepCount } else { $null }; maxIntervalMs = if ($a) { $a.maxIntervalMs } else { $null }
        longestDigitalSilenceMs = if ($a) { $a.longestDigitalSilenceMs } else { $null }; samplesDeviation = $pr.samplesDeviation; streamErrors = $pr.streamErrors
        audioStateAfter = (Get-AudioState).state }
    $report.checks.cableCaptured = ($pr.status -eq 'CAPTURED' -and $null -ne $a)
    if ($a) {
        $report.checks.cableFrequency = ([math]::Abs([double]$a.dominantHz - $limits.freqHz) -le $limits.freqToleranceHz)
        $report.checks.cableBeeps = ([int]$a.beepCount -ge $limits.beepsMin)
        $report.checks.cableBeepInterval = ($null -ne $a.maxIntervalMs -and [int]$a.maxIntervalMs -le $limits.maxBeepIntervalMs)
        $report.checks.cableSamples = ([math]::Abs([double]$pr.samplesDeviation) -le $limits.samplesTolerance)
        $report.checks.cableNoSilence = ([int]$a.longestDigitalSilenceMs -le $limits.maxDigitalSilenceMs)
        $report.checks.cableNoStreamErrors = ([int]$pr.streamErrors -eq 0)
    }
    $report.checks.allBeepsPlayed = ($played -eq $BeepCount); $report.checks.audioStillPlaying = ($report.audio.audioStateAfter -eq 'playing')
    $report.checks.samePhoneAppPid = ($pid0 -eq (Get-AppPid))

    Stage 'close'
    $closeS = Close-LcInstalledApp $limits.closeSeconds
    $report.checks.closedGracefully = ($null -ne $closeS); $report.checks.closeSeconds = $closeS
    $ok = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ }).Count -eq 0
    $report.status = if ($ok) { 'PASS' } else { 'FAIL' }; $report.failure = if ($ok) { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = $m.Substring(0, [Math]::Min(200, $m.Length)) -replace '\d{1,3}(\.\d{1,3}){3}', '<ip>' -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>'
    $report.status = 'INCOMPLETE'
} finally {
    Stop-ProbeTree
    try { if ($script:LcF6) { Stop-Beep; Start-Sleep -Seconds 2 } } catch { }
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($report.cleanup -is [Collections.IDictionary]) { $report.cleanup['probeExited'] = [bool](-not $script:Probe -or $script:Probe.HasExited); $report.cleanup['audioFilesSaved'] = $false }
    $report.appData = try { if ($script:LcF6 -and $script:LcF6.AppDataBackedUp) { Restore-LcAppData } else { 'NOT_BACKED_UP' } } catch { 'RESTORE_FAILED' }
    if ($report.appData -is [Collections.IDictionary] -and -not $report.appData.restored) { $report.status = 'INCOMPLETE'; $report.failure = 'APPDATA_NOT_RESTORED' }
    if ($report.cleanup -is [Collections.IDictionary] -and ($report.cleanup.desktopGone -ne $true -or $report.cleanup.appIdle -eq $false) -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'CLEANUP_FAILED' }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    if ($clock.Elapsed.TotalSeconds -gt $DeadlineSeconds -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'DEADLINE_EXCEEDED' }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F9T07 SMOKE $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
