# F6-T06 no Samsung real: AT-6.02 (toque no celular -> STATE no PC), FT-6.01 (recusa `busy`,
# simulação P4 via receiver de debug) e AT-6.12 (5 min só com toques, telas e STATE coerentes).
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`, nenhum screenshot.
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 560, [int]$SpacingSeconds = 19)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T06\phone-controls.json'
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root

$labels = @{
    Back = "['Traseira','Back']"; Front = "['Frontal','Front']"
    Mirror = "['Espelho','Mirror']"; Rotate = "['Girar','Rotate']"
}

function Invoke-PhoneTap([string]$Which) {
    $res = Invoke-Phone "(() => { const b = [...document.querySelectorAll('button')].find(e => $($labels[$Which]).includes((e.textContent || '').trim())); if (!b) return 'NOT_FOUND'; if (b.disabled) return 'DISABLED'; b.click(); return 'CLICKED'; })()"
    if ($res -ne 'CLICKED') { throw "F6_TAP_${Which}:$res" }
}

function Get-LastState {
    $r = Invoke-Pc "JSON.stringify(window.__lcStates.at(-1) || null)"
    if (-not $r -or $r -eq 'null') { return $null }
    return ($r | ConvertFrom-Json)
}

# O que a tela do celular mostra: câmera marcada, Espelho pressionado e giro do ícone.
function Get-PhoneView {
    $r = Invoke-Phone @"
(() => {
  const btns = [...document.querySelectorAll('button')];
  const front = btns.find(e => $($labels.Front).includes((e.textContent || '').trim()));
  const mir = btns.find(e => $($labels.Mirror).includes((e.textContent || '').trim()));
  const rot = btns.find(e => $($labels.Rotate).includes((e.textContent || '').trim()));
  const svg = rot ? rot.querySelector('svg') : null;
  const m = svg ? /rotate\((\d+)deg\)/.exec(svg.style.transform || '') : null;
  return JSON.stringify({
    camera: front && front.getAttribute('aria-checked') === 'true' ? 'front' : 'back',
    mirror: mir ? mir.getAttribute('aria-pressed') === 'true' : null,
    rotation: m ? Number(m[1]) : null });
})()
"@
    return ($r | ConvertFrom-Json)
}

function Test-Coherent {
    $s = (Get-LastState).s
    $v = Get-PhoneView
    if (-not $s) { return @{ ok = $false; detail = 'sem STATE' } }
    $face = [string]$s.camera.active
    $expect = @{ camera = $face; mirror = [bool]$s.presentation.mirror.$face; rotation = [int]$s.presentation.rotation.$face }
    $ok = ($v.camera -eq $expect.camera) -and ($v.mirror -eq $expect.mirror) -and ($v.rotation -eq $expect.rotation)
    return @{ ok = $ok; detail = "pc=$($expect.camera)/$($expect.mirror)/$($expect.rotation) celular=$($v.camera)/$($v.mirror)/$($v.rotation)" }
}

$report = [ordered]@{ task = 'F6-T06'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null)
    cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    $s = Start-LcF6Session
    $report.checks.session = $s.Checks
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  return window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id }).then(() => true);
})()
'@ | Out-Null
    $phone = $script:LcF6.Phone
    Start-PhoneCdp
    Wait-Until {
        $r = Invoke-Phone "(() => { const b = [...document.querySelectorAll('button')]; if (b.find(e => $($labels.Mirror).includes((e.textContent || '').trim()))) return 'READY'; const c = b.find(e => ['Continuar','Continue'].includes((e.textContent || '').trim())); if (c && !c.disabled) c.click(); return 'WAIT'; })()"
        $r -eq 'READY'
    } 40 'F6_NO_STREAMING_UI'
    $pid0 = Get-PackageProcessId 'com.localcamera.app'

    # --- AT-6.02 ---
    Start-Sleep -Seconds 2
    $f0 = Get-Frames
    $t0 = [long](Invoke-Pc 'Date.now()')
    Invoke-PhoneTap 'Front'
    Wait-Until { $st = Get-LastState; $st -and $st.s.camera.active -eq 'front' } 8 'F6_AT602_NO_STATE'
    $first = [long](Invoke-Pc "(window.__lcStates.find(x => x.t >= $t0 && x.s.camera.active === 'front') || {}).t || 0")
    $latency = $first - $t0
    Start-Sleep -Seconds 3
    $f1 = Get-Frames
    $report.cases.AT602 = [ordered]@{
        status = $(if ($latency -ge 0 -and $latency -lt 1000 -and $f1 -gt $f0) { 'PASS' } else { 'FAIL' })
        msToStateOnPc = $latency; limitMs = 1000; framesBefore = $f0; framesAfter = $f1
    }

    # --- FT-6.01 (simulação P4) ---
    $rev0 = [int](Get-LastState).s.rev
    [void](Invoke-PhoneAdb @('shell', 'am', 'broadcast', '-n', 'com.localcamera.app/com.localcamera.app.debug.CameraBusyReceiver', '-a', 'com.localcamera.app.debug.CAMERA_BUSY_ONCE') 10)
    Start-Sleep -Seconds 1
    Invoke-PhoneTap 'Back'
    $warned = $false; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 3.5 -and !$warned) {
        $warned = [bool](Invoke-Phone "/Não foi possível aplicar essa configuração|Couldn't apply that setting/.test(document.body.innerText)")
        if (!$warned) { Start-Sleep -Milliseconds 150 }
    }
    $last = Get-LastState
    $reason = @($last.s.rejected | Where-Object { $_ } | ForEach-Object { [string]$_.reason }) | Select-Object -First 1
    $co = Test-Coherent
    $report.cases.FT601 = [ordered]@{
        status = $(if ($reason -eq 'busy' -and $last.s.camera.active -eq 'front' -and $warned -and $co.ok) { 'PASS' } else { 'FAIL' })
        reason = $reason; pcCamera = [string]$last.s.camera.active; revBefore = $rev0; revAfter = [int]$last.s.rev
        warningShown = $warned; screens = $co.detail
        note = 'DESVIO ACEITO (simulacao P4): recusa forcada pelo receiver de debug CAMERA_BUSY_ONCE.'
    }

    # --- AT-6.12: 6 trocas de câmera, 4 Espelho, 4 Girar; o harness não envia nenhum SET ---
    $plan = @('Back', 'Mirror', 'Rotate', 'Front', 'Mirror', 'Rotate', 'Back', 'Front', 'Rotate', 'Back', 'Mirror', 'Front', 'Rotate', 'Mirror')
    $taps = @(); $window = [Diagnostics.Stopwatch]::StartNew()
    foreach ($tap in $plan) {
        $round = [Diagnostics.Stopwatch]::StartNew()
        $revBefore = [int](Get-LastState).s.rev
        Invoke-PhoneTap $tap
        Start-Sleep -Milliseconds 2500
        $c = Test-Coherent
        $taps += [ordered]@{ tap = $tap; atSeconds = [int]$window.Elapsed.TotalSeconds; ok = $c.ok
            revAdvanced = ([int](Get-LastState).s.rev -gt $revBefore); screens = $c.detail }
        Write-Host "$(Get-Date -Format 'HH:mm:ss') $tap ok=$($c.ok) $($c.detail)"
        $left = $SpacingSeconds * 1000 - [int]$round.Elapsed.TotalMilliseconds
        if ($left -gt 0) { Start-Sleep -Milliseconds $left }
    }
    $fEnd0 = Get-Frames; Start-Sleep -Seconds 3; $fEnd1 = Get-Frames
    $pid1 = Get-PackageProcessId 'com.localcamera.app'
    $bad = @($taps | Where-Object { -not $_.ok -or -not $_.revAdvanced })
    $report.cases.AT612 = [ordered]@{
        status = $(if ($bad.Count -eq 0 -and $pid0 -eq $pid1 -and $fEnd1 -gt $fEnd0) { 'PASS' } else { 'FAIL' })
        windowSeconds = [int]$window.Elapsed.TotalSeconds; taps = $taps
        samePid = ($pid0 -eq $pid1); framesRisingAtEnd = ($fEnd1 -gt $fEnd0)
    }
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    $report.status = 'INCOMPLETE'
} finally {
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
    Write-Host "F6PHONECONTROLS $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
