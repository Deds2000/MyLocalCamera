# F6-T11 / IT-6.03 no Samsung real: mudanças aleatórias (mesma semente, mesma sequência) vindas do
# PC e do celular; a cada 30 s e no fim confere que os dois lados mostram o mesmo estado.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`, nenhuma queda de conexão provocada.
param([int]$Seed = 42, [int]$Seconds = 300, [int]$DeadlineSeconds = 480)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
$suffix = if ($Seconds -eq 300) { '' } else { "-${Seconds}s" }
$EvidencePath = Join-Path $repo "docs\tests\evidence\fase-6\F6-T11\chaos-seed$Seed$suffix.json"

# Tudo é sorteado antes de qualquer ação: a sequência depende só da semente.
function New-Plan([int]$SeedValue) {
    $rng = [System.Random]::new($SeedValue)
    $faces = @('back', 'front')
    for ($i = 0; $i -lt 800; $i++) {
        $roll = $rng.Next(100)
        $kind = ''; $key = ''; $value = $null
        if ($roll -lt 25) { $kind = 'pc-mirror'; $key = "presentation.mirror.$($faces[$rng.Next(2)])"; $value = $rng.Next(2) -eq 1 }
        elseif ($roll -lt 45) { $kind = 'pc-rotation'; $key = "presentation.rotation.$($faces[$rng.Next(2)])"; $value = @(0, 90, 180, 270)[$rng.Next(4)] }
        elseif ($roll -lt 60) { $kind = 'pc-camera'; $key = 'camera.active'; $value = $faces[$rng.Next(2)] }
        elseif ($roll -lt 70) { $kind = 'pc-bitrate-burst'; $key = 'video.bitrateKbps'; $value = @(1..5 | ForEach-Object { $rng.Next(2000, 20001) }) }
        elseif ($roll -lt 80) { $kind = 'pc-invalid'; $key = 'video.fps'; $value = 7 }
        elseif ($roll -lt 90) { $kind = 'phone-mirror' }
        else { $kind = 'phone-rotate' }
        [ordered]@{ i = $i; kind = $kind; key = $key; value = $value; waitMs = 400 + $rng.Next(1100) }
    }
}
function Get-Sha256($Items) {
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json @($Items) -Depth 6 -Compress))
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Send-Items([object[]]$Items) {
    $json = ConvertTo-Json @($Items) -Depth 5 -Compress
    $r = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: $json }).then(() => 'SENT', e => 'ERR:' + String((e && e.message) || e))"
    return [string]$r
}
function Invoke-PhoneButton([string]$LabelsJs) {
    return [string](Invoke-Phone "(() => { const b = [...document.querySelectorAll('button')].find(e => $LabelsJs.includes((e.textContent || '').trim())); if (!b) return 'NOT_FOUND'; if (b.disabled) return 'DISABLED'; b.click(); return 'CLICKED'; })()")
}
function Invoke-Action($a) {
    switch ($a.kind) {
        'phone-mirror' { return Invoke-PhoneButton "['Espelho','Mirror']" }
        'phone-rotate' { return Invoke-PhoneButton "['Girar','Rotate']" }
        'pc-bitrate-burst' {
            $out = 'SENT'
            foreach ($v in $a.value) {
                $r = Send-Items @(@{ key = $a.key; value = $v }); if ($r -ne 'SENT') { $out = $r }
                Start-Sleep -Milliseconds 40
            }
            return $out
        }
        default { return Send-Items @(@{ key = $a.key; value = $a.value }) }
    }
}

function Assert-Foreground {
    $top = (Invoke-PhoneAdb @('shell', 'dumpsys', 'activity', 'activities') 10) -split "`n" |
        Where-Object { $_ -match 'topResumedActivity|mResumedActivity' } | Select-Object -First 1
    if ($top -notmatch 'com\.localcamera\.app') { throw 'APP_NOT_FOREGROUND' }
    $now = Get-PackageProcessId 'com.localcamera.app'
    if ($now -ne $script:Pid0) { $script:Pid1 = $now; throw 'APP_RESTARTED' }
}

function Test-Convergence([int]$ActionsDone) {
    Assert-Foreground
    Start-Sleep -Milliseconds 2500
    $auto = [bool](Invoke-Pc "Boolean((window.__lcStates.at(-1)?.s?.video?.bitrateAuto) ?? true)")
    [void](Send-Items @(@{ key = 'video.bitrateAuto'; value = !$auto }))
    Start-Sleep -Milliseconds 500
    [void](Send-Items @(@{ key = 'video.bitrateAuto'; value = $auto }))
    Start-Sleep -Milliseconds 800
    $s = (Invoke-Pc "JSON.stringify(window.__lcStates.at(-1) || null)" | ConvertFrom-Json).s
    $v = Invoke-Phone @"
(() => {
  const btns = [...document.querySelectorAll('button')];
  const front = btns.find(e => ['Frontal','Front'].includes((e.textContent || '').trim()));
  const mir = btns.find(e => ['Espelho','Mirror'].includes((e.textContent || '').trim()));
  if (!front || !mir) return 'NO_UI';
  return JSON.stringify({ camera: front.getAttribute('aria-checked') === 'true' ? 'front' : 'back',
    mirror: mir.getAttribute('aria-pressed') === 'true' });
})()
"@
    if ($v -eq 'NO_UI') { return [ordered]@{ at = (Get-Date).ToUniversalTime().ToString('o'); actionsDone = $ActionsDone; converged = $false; detail = 'celular sem a tela Transmitindo' } }
    $p = $v | ConvertFrom-Json
    $face = [string]$s.camera.active
    $pcMirror = [bool]$s.presentation.mirror.$face
    return [ordered]@{ at = (Get-Date).ToUniversalTime().ToString('o'); actionsDone = $ActionsDone
        converged = (($p.camera -eq $face) -and ($p.mirror -eq $pcMirror)); rev = [int]$s.rev
        pc = [ordered]@{ camera = $face; mirror = $pcMirror }; phone = [ordered]@{ camera = [string]$p.camera; mirror = [bool]$p.mirror } }
}

$plan = @(New-Plan $Seed)
$actions = [Collections.Generic.List[object]]::new()
$checks = [Collections.Generic.List[object]]::new()
$script:Pid0 = $null; $script:Pid1 = $null
$report = [ordered]@{ task = 'F6-T11'; test = 'IT-6.03'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; seed = $Seed; seconds = $Seconds
    startedUtc = (Get-Date).ToUniversalTime().ToString('o'); buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null)
    planSha256 = (Get-Sha256 $plan); cleanup = $null }
try {
    $s = Start-LcF6Session
    $report.session = $s.Checks
    $phone = $script:LcF6.Phone
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  return window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id }).then(() => true);
})()
'@ | Out-Null
    Start-PhoneCdp
    Wait-Until {
        $r = Invoke-Phone "(() => { const b = [...document.querySelectorAll('button')]; if (b.find(e => ['Espelho','Mirror'].includes((e.textContent || '').trim()))) return 'READY'; const c = b.find(e => ['Continuar','Continue'].includes((e.textContent || '').trim())); if (c && !c.disabled) c.click(); return 'WAIT'; })()"
        $r -eq 'READY'
    } 40 'F6_NO_STREAMING_UI'
    $script:Pid0 = Get-PackageProcessId 'com.localcamera.app'
    $script:Pid1 = $script:Pid0

    $window = [Diagnostics.Stopwatch]::StartNew()
    $acting = [Diagnostics.Stopwatch]::StartNew()
    foreach ($a in $plan) {
        if ($window.Elapsed.TotalSeconds -ge $Seconds) { break }
        if ($clock.Elapsed.TotalSeconds -ge $DeadlineSeconds) { throw 'DEADLINE' }
        $result = Invoke-Action $a
        $actions.Add([ordered]@{ i = $a.i; kind = $a.kind; key = $a.key; value = $a.value; waitMs = $a.waitMs; result = $result })
        Start-Sleep -Milliseconds $a.waitMs
        if ($acting.Elapsed.TotalSeconds -ge 30) {
            $c = Test-Convergence $actions.Count
            $checks.Add($c)
            Write-Host "$(Get-Date -Format 'HH:mm:ss') acoes=$($actions.Count) convergiu=$($c.converged)"
            $acting.Restart()
        }
    }
    $c = Test-Convergence $actions.Count
    $checks.Add($c)
    Write-Host "$(Get-Date -Format 'HH:mm:ss') final acoes=$($actions.Count) convergiu=$($c.converged)"
    Assert-Foreground
    # Volta ao padrão antes de encerrar.
    [void](Send-Items @(@{ key = 'camera.active'; value = 'back' }))
    Start-Sleep -Seconds 2
    [void](Send-Items @(
        @{ key = 'presentation.mirror.back'; value = $false }, @{ key = 'presentation.mirror.front'; value = $false },
        @{ key = 'presentation.rotation.back'; value = 0 }, @{ key = 'presentation.rotation.front'; value = 0 },
        @{ key = 'video.bitrateAuto'; value = $true }, @{ key = 'video.bitrateKbps'; value = 8000 }))
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    $report.status = if ($msg -eq 'APP_RESTARTED') { 'FAIL' } else { 'INCOMPLETE' }
} finally {
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    $report.pidStart = $script:Pid0; $report.pidEnd = $script:Pid1
    $report.actionCount = $actions.Count
    $report.sequenceSha256 = Get-Sha256 @($actions | ForEach-Object { [ordered]@{ i = $_.i; kind = $_.kind; key = $_.key; value = $_.value; waitMs = $_.waitMs } })
    $report.checksList = @($checks)
    $report.actions = @($actions)
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    if ($report.failure -eq 'NOT_STARTED') {
        $bad = @($checks | Where-Object { -not $_.converged })
        if ($checks.Count -eq 0 -or $bad.Count -gt 0) { $report.status = 'FAIL'; $report.failure = 'DIVERGED' }
        else { $report.status = 'PASS'; $report.failure = 'NONE' }
    }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6CHAOS $($report.status) failure=$($report.failure) acoes=$($actions.Count) checagens=$($checks.Count) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
