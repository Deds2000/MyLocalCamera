# F8-T08 (IT-8.01 adaptado) no Samsung real: bipe REAL do celular -> microfone do celular -> rede -> app do PC
# -> VB-CABLE -> captura de "CABLE Output" pela sonda tools/cable-probe. A evidencia guarda so numeros.
# Estimulo fisico: receiver debug AudioBeepHook (AudioTrack no alto-falante; o AudioRecord do app e quem grava).
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`; sem WAV/PCM; sem serial/IP/nome de aparelho.
# Pre-requisitos: VB-CABLE instalado; `cargo build -p cable-probe --release`; app debug instalado no celular;
# celular DESBLOQUEADO (o AudioRecord do app em segundo plano sem tela pode ser silenciado); volume de midia audivel.
# Opcional: -MediaVolume N ajusta o volume de midia (STREAM_MUSIC) antes do teste (nao restaura).
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 540, [int]$ProbeSeconds = 36,
    [int]$BeepCount = 30, [int]$MediaVolume = -1)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-8\F8-T08\audio-e2e.json'
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\fase-6\LcF6.Common.ps1')
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
$pkg = 'com.localcamera.app'
$hook = "$pkg/$pkg.debug.AudioBeepHook"
$probeExe = Join-Path $repo 'target\release\cable-probe.exe'
$limits = [ordered]@{ freqHz = 1000; freqToleranceHz = 20; beepsExpected = $BeepCount; beepsMin = [int][math]::Ceiling($BeepCount * 25 / 30)
    maxBeepIntervalMs = 1500; samplesTolerance = 0.005; maxDigitalSilenceMs = 500 }
$script:Probe = $null
$runId = $null
$report = [ordered]@{ task = 'F8-T08'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null)
    stimulus = 'real beep from phone speaker (AudioBeepHook, AudioTrack) captured by the phone microphone'
    limits = $limits; checks = [ordered]@{}; result = $null; cleanup = $null }

function Adb([string[]]$a, [int]$t = 10) { Invoke-PhoneAdb @($a | Where-Object { $_ }) $t }
function Get-AppPid {   # pidof sai com codigo 1 quando o app nao roda -> $null
    try { $o = ((Adb @('shell', 'pidof', $pkg) 8) -join ' ').Trim(); if ($o -match '^(\d+)') { return [int]$Matches[1] } } catch { }
    return $null
}
function Get-AudioState {
    $r = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('audio_get_state').then(s => JSON.stringify(s), e => JSON.stringify({ error: String((e && e.message) || e) }))"
    if (-not $r) { return $null }
    return ($r | ConvertFrom-Json)
}
function Get-PhoneUiState {   # tela acesa / keyguard: o app so grava de forma confiavel com o celular em uso
    $kg = $null; $awake = $null
    try {
        $w = (Adb @('shell', 'dumpsys', 'window') 20) -join "`n"
        if ($w -match '(?:mDreamingLockscreen|isKeyguardShowing|mShowingLockscreen)=(true|false)') { $kg = ($Matches[1] -eq 'true') }
        $p = (Adb @('shell', 'dumpsys', 'power') 15) -join "`n"
        if ($p -match 'mWakefulness=(\w+)') { $awake = ($Matches[1] -eq 'Awake') }
    } catch { }
    return [ordered]@{ keyguardShowing = $kg; screenAwake = $awake }
}
function Get-MediaVolume {
    try { $o = (Adb @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get') 8) -join ' '
        if ($o -match 'volume is (\d+) in range \[(\d+)\.\.(\d+)\]') { return [ordered]@{ level = [int]$Matches[1]; min = [int]$Matches[2]; max = [int]$Matches[3] } } } catch { }
    return $null
}
function Get-BeepLog([string]$RunId) { ((Adb @('logcat', '-d', '-s', 'AudioBeepHook:V') 15) -join "`n") -split "`r?`n" | Where-Object { $_ -match "runId=$RunId" } }
function Send-Beep([string]$RunId) {
    $o = (Adb @('shell', 'am', 'broadcast', '-n', $hook, '-a', "$pkg.debug.AUDIO_BEEP", '--ei', 'count', "$BeepCount",
        '--ei', 'freq', "$($limits.freqHz)", '--ei', 'beepMs', '300', '--ei', 'volumePct', '40', '--es', 'runId', $RunId) 15) -join ' '
    return ($o -match 'Broadcast completed' -and $o -notmatch 'Permission Denial|Error')
}
function Stop-Beep { try { [void](Adb @('shell', 'am', 'broadcast', '-n', $hook, '-a', "$pkg.debug.AUDIO_BEEP", '--ez', 'stop', 'true') 10) } catch { } }
function Stop-ProbeTree {   # so a arvore iniciada por este harness
    if ($script:Probe -and -not $script:Probe.HasExited) {
        try { & taskkill.exe /T /F /PID $script:Probe.Id 2>&1 | Out-Null } catch { }
        try { [void]$script:Probe.WaitForExit(5000) } catch { }
    }
}
function Get-Verdict($p) {
    $a = $p.analysis
    $c = [ordered]@{}
    $c.probeCaptured = ($p.status -eq 'CAPTURED')
    if (-not $a) { return $c }
    $c.frequency = ([math]::Abs([double]$a.dominantHz - $limits.freqHz) -le $limits.freqToleranceHz)
    $c.beepsDetected = ([int]$a.beepCount -ge $limits.beepsMin)
    $c.maxBeepInterval = ($null -ne $a.maxIntervalMs -and [int]$a.maxIntervalMs -le $limits.maxBeepIntervalMs)
    $c.sampleCount = ([math]::Abs([double]$p.samplesDeviation) -le $limits.samplesTolerance)
    $c.noLongDigitalSilence = ([int]$a.longestDigitalSilenceMs -le $limits.maxDigitalSilenceMs)
    $c.noStreamErrors = ([int]$p.streamErrors -eq 0)
    return $c
}

try {
    if (-not (Test-Path -LiteralPath $probeExe)) { throw 'E2E_NO_PROBE_BINARY' }
    $vb = (& pwsh -NoProfile -File (Join-Path $repo 'scripts\vbcable-setup.ps1') -Status) | ConvertFrom-Json
    $report.checks.vbCableInstalled = [bool]$vb.installed
    if (-not $vb.installed) { throw 'E2E_VBCABLE_MISSING' }
    $s = Start-LcF6Session
    $report.checks.session = $s.Checks
    $pid0 = Get-AppPid
    $report.checks.appRunning = ($null -ne $pid0)
    $report.checks.phoneUi = Get-PhoneUiState
    if ($report.checks.phoneUi.keyguardShowing -eq $true) { throw 'E2E_PHONE_LOCKED' }
    if ($MediaVolume -ge 0) { [void](Adb @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--set', "$MediaVolume") 8) }
    $report.checks.mediaVolume = Get-MediaVolume
    # NAO esperar STATE espontaneo: o estado do audio vem do comando audio_get_state (poll com prazo).
    Wait-Until { $st = Get-AudioState; $st -and $st.state -eq 'playing' } 45 'E2E_AUDIO_NOT_PLAYING'
    $report.checks.audioStateBefore = (Get-AudioState).state
    $runId = 'e2e' + (Get-Date).ToString('HHmmss')
    $outFile = Join-Path $script:LcF6.Work 'probe.json'
    $errFile = Join-Path $script:LcF6.Work 'probe.err'
    $script:Probe = Start-Process -FilePath $probeExe -ArgumentList @('--seconds', "$ProbeSeconds", '--freq', "$($limits.freqHz)") `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile -NoNewWindow -PassThru
    Start-Sleep -Seconds 2   # a sonda ja captura; o bipe comeca ~2 s depois
    $sent = Send-Beep $runId
    $report.checks.beepBroadcastAccepted = $sent
    if (-not $sent) { throw 'E2E_BEEP_BROADCAST_REJECTED' }
    if (-not $script:Probe.WaitForExit(($ProbeSeconds + 30) * 1000)) { throw 'E2E_PROBE_DEADLINE' }
    $framesPc = Get-Frames
    $report.checks.audioStateAfter = (Get-AudioState).state
    $report.checks.pcFramesAfter = ($framesPc -gt 0)
    Wait-Until { (Get-BeepLog $runId) -match 'BEEP_DONE' } 15 'E2E_BEEP_NOT_DONE'
    $log = (Get-BeepLog $runId) -join "`n"
    $report.checks.beepLogStart = [bool]($log -match 'BEEP_START')
    $report.checks.beepsPlayed = if ($log -match 'BEEP_DONE[^\r\n]*played=(\d+)') { [int]$Matches[1] } else { $null }
    $report.checks.sameAppPid = ($pid0 -eq (Get-AppPid))
    $probe = (Get-Content -LiteralPath $outFile -Raw) | ConvertFrom-Json
    $verdict = Get-Verdict $probe
    $report.result = [ordered]@{ probeExit = $script:Probe.ExitCode; probe = $probe; verdict = $verdict }
    $ok = @($verdict.Values | Where-Object { -not $_ }).Count -eq 0
    $ok = $ok -and ($report.checks.audioStateBefore -eq 'playing') -and ($report.checks.audioStateAfter -eq 'playing') `
        -and ($report.checks.beepsPlayed -eq $BeepCount) -and $report.checks.sameAppPid
    $report.status = if ($ok) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($ok) { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    $report.status = 'INCOMPLETE'
} finally {
    Stop-ProbeTree
    $beepStopped = $null
    try {
        if ($script:LcF6) {
            Stop-Beep; Start-Sleep -Seconds 2
            if ($runId) { $beepStopped = [bool]((Get-BeepLog $runId) -match 'BEEP_DONE') }
        }
    } catch { }
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($report.cleanup -is [Collections.IDictionary]) { $report.cleanup['probeExited'] = [bool]($script:Probe -and $script:Probe.HasExited); $report.cleanup['beepStopped'] = $beepStopped; $report.cleanup['audioFilesSaved'] = $false }
    if ($script:LcF6 -and $script:LcF6.Checks -and !$report.checks.Contains('session')) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    if ($clock.Elapsed.TotalSeconds -gt $DeadlineSeconds -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'DEADLINE_EXCEEDED' }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F8E2E $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
