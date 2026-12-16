# F6-T10 / AT-6.08 no Samsung real: muda câmera, espelho, rotação e bitrate, mata o app,
# reconecta e confere que o STATE voltou igual. Limpa as preferências do app ao fim.
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 300)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T10\prefs-restore.json'
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root

function Get-StateSummary {
    $r = Invoke-Pc "JSON.stringify(window.__lcStates.at(-1) || null)"
    if (-not $r -or $r -eq 'null') { return $null }
    $s = ($r | ConvertFrom-Json).s
    return [ordered]@{ active = [string]$s.camera.active; mirrorFront = [bool]$s.presentation.mirror.front
        rotationFront = [int]$s.presentation.rotation.front; bitrateAuto = [bool]$s.video.bitrateAuto
        bitrateKbps = [int]$s.video.bitrateKbps }
}
function Test-Wanted($s) {
    $s -and $s.active -eq 'front' -and $s.mirrorFront -and $s.rotationFront -eq 90 -and !$s.bitrateAuto -and $s.bitrateKbps -eq 6000
}
function Send-Set([string]$Items) {
    $r = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: $Items }).then(() => 'SENT', e => 'ERR:' + String((e && e.message) || e))"
    if ($r -ne 'SENT') { throw "F6_SET:$r" }
}

$report = [ordered]@{ task = 'F6-T10'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null)
    cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    $s = Start-LcF6Session
    $report.checks.session = $s.Checks
    $phone = $script:LcF6.Phone
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  return window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id }).then(() => true);
})()
'@ | Out-Null
    Start-Sleep -Seconds 3
    # Em passos separados: a troca de câmera é uma reconfiguração; o resto é aplicado na hora.
    Send-Set "[{ key: 'camera.active', value: 'front' }]"
    Wait-Until { $x = Get-StateSummary; $x -and $x.active -eq 'front' } 10 'F6_T10_NO_FRONT'
    Start-Sleep -Seconds 2
    Send-Set "[{ key: 'presentation.mirror.front', value: true }, { key: 'presentation.rotation.front', value: 90 }, { key: 'video.bitrateAuto', value: false }, { key: 'video.bitrateKbps', value: 6000 }]"
    Wait-Until { Test-Wanted (Get-StateSummary) } 10 'F6_T10_SET_NOT_APPLIED'
    Start-Sleep -Seconds 4
    $before = Get-StateSummary

    [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app'))
    $port = $script:LcF6.Port
    Wait-Until { @(Get-NetTCPConnection -State Established -LocalPort $port -ErrorAction SilentlyContinue).Count -eq 0 } 30 'F6_T10_STILL_CONNECTED'
    Start-Sleep -Seconds 4
    Invoke-Pc "(() => { window.__lcStates = []; return true; })()" | Out-Null
    $f0 = Get-Frames
    Invoke-Pc "(() => { window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$($script:LcF6.SerialShort)' }).catch(() => {}); return true; })()" | Out-Null
    Wait-Until { $f = Get-Frames; ($f -gt $f0) -or ($f -ge 1 -and $f -lt $f0) } 60 'F6_T10_NO_PREVIEW_AFTER'
    Start-Sleep -Seconds 6
    $first = Invoke-Pc "JSON.stringify((window.__lcStates[0] || {}).s || null)"
    $after = Get-StateSummary
    $f1 = Get-Frames; Start-Sleep -Seconds 2; $f2 = Get-Frames
    $firstActive = if ($first -and $first -ne 'null') { [string]($first | ConvertFrom-Json).camera.active } else { $null }
    $report.cases.AT608 = [ordered]@{
        status = $(if ((Test-Wanted $after) -and $f2 -gt $f1) { 'PASS' } else { 'FAIL' })
        beforeKill = $before; afterReconnect = $after; firstStateCamera = $firstActive
        framesRising = ($f2 -gt $f1)
    }
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    $report.status = 'INCOMPLETE'
} finally {
    # Stop-LcF6Session mata o app, apaga stream-prefs.json e descarta o perfil temporário do PC
    # (onde ficam espelho e rotação salvos).
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($script:LcF6 -and $script:LcF6.Checks -and !$report.checks.Contains('session')) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    if ($report.failure -eq 'NOT_STARTED') {
        $statuses = @($report.cases.Values | ForEach-Object { [string]$_.status })
        if ($statuses -contains 'FAIL') { $report.status = 'FAIL'; $report.failure = 'CHECKS_FAILED' }
        else { $report.status = 'PASS'; $report.failure = 'NONE' }
    }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6PREFS $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
