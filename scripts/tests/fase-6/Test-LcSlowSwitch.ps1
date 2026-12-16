# F6-T12 / FT-6.06 no Samsung real (simulação P2): troca de câmera com a rede lenta. Passa se em
# até 10 s a troca acontece ou é recusada com `rejected`, o preview continua e o app não reinicia.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`.
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 180)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T12\slow-switch.json'
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root

$report = [ordered]@{ task = 'F6-T12'; test = 'FT-6.06'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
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
    Start-Sleep -Seconds 5
    $pid0 = Get-PackageProcessId 'com.localcamera.app'
    $bc = (Invoke-PhoneAdb @('shell', 'am', 'broadcast', '-n', 'com.localcamera.app/com.localcamera.app.debug.SlowLinkReceiver', '-a', 'com.localcamera.app.debug.SLOW_LINK', '--ei', 'delayMs', '400', '--ei', 'seconds', '30') 10) -join ' '
    if ($bc -notmatch 'Broadcast completed') { throw 'F6_SLOWLINK_BROADCAST' }
    Start-Sleep -Seconds 3
    # O buffer do logcat guarda sessões anteriores: conta as linhas que já existiam.
    function Get-FrontConfigs { [int](((Invoke-PhoneAdb @('shell', "logcat -d -s StreamSession:V | grep -c 'STREAM_CONFIG .*face=front' || true") 15) -join '').Trim()) }
    $configsBefore = Get-FrontConfigs
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $sent = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: 'camera.active', value: 'front' }] }).then(() => 'SENT', e => 'ERR:' + String((e && e.message) || e))"
    if ($sent -ne 'SENT') { throw "F6_SET:$sent" }
    $outcome = $null; $outcomeMs = -1
    while ($sw.Elapsed.TotalSeconds -lt 10 -and -not $outcome) {
        if ((Get-FrontConfigs) -gt $configsBefore) { $outcome = 'switched' }
        else {
            $rej = Invoke-Pc "JSON.stringify(window.__lcStates.filter(x => (x.s.rejected || []).length).map(x => x.s.camera.active))"
            if ($rej -and $rej -ne '[]') { $outcome = 'rejected' }
        }
        if ($outcome) { $outcomeMs = [int]$sw.Elapsed.TotalMilliseconds } else { Start-Sleep -Milliseconds 300 }
    }
    Start-Sleep -Seconds 2
    $active = Invoke-Pc "String(window.__lcStates.at(-1)?.s?.camera?.active)"
    $f0 = Get-Frames; Start-Sleep -Seconds 6; $f1 = Get-Frames
    $pid1 = Get-PackageProcessId 'com.localcamera.app'
    $coherent = ($outcome -eq 'switched' -and $active -eq 'front') -or ($outcome -eq 'rejected' -and $active -ne 'front')
    $report.cases.FT606 = [ordered]@{
        status = $(if ($coherent -and $f1 -gt $f0 -and $pid0 -eq $pid1) { 'PASS' } else { 'FAIL' })
        outcome = $outcome; outcomeMs = $outcomeMs; limitMs = 10000; cameraAfter = $active
        framesBefore = $f0; framesAfter = $f1; samePid = ($pid0 -eq $pid1)
        note = 'DESVIO ACEITO (simulacao P2): rede lenta pelo gancho SlowLinkReceiver de debug (+400 ms por 30 s).'
    }
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    $report.status = 'INCOMPLETE'
} finally {
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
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
    Write-Host "F6SLOWSWITCH $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
