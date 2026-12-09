#Requires -Version 7
<#
F4-T05 com o Samsung REAL (sem mock), dentro de Invoke-LcWithCamera.ps1.
  - AT-4.13: com a câmera registrada, o rodapé só mostra "Em uso" com consumidor do probe; ao desconectar,
             volta para "pronta" sem inventar estado.
  - FT-4.03: com consumidor conectado, a E1 desregistra o CLSID; o rodapé mostra erro controlado em danger,
             o backend informa a causa e o desktop não trava.
A leitura combina o DOM real do rodapé (CDP) com `vcam_state` (dados do backend). Evidência sem serial/IP.
#>
[CmdletBinding()]
param(
    [ValidateRange(120, 420)][int]$DeadlineSeconds = 240,
    [Parameter(Mandatory)][string]$EvidencePath
)
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $PSScriptRoot 'LcSamsungSession.ps1')
$probeExe = Join-Path $Repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('LcVcamIndicator-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$clock = [Diagnostics.Stopwatch]::StartNew()
$phone = $null; $adbPath = $null; $script:activeProbe = $null; $script:activeProbeStop = $null
$script:LcDeadlineSeconds = $DeadlineSeconds
$report = [ordered]@{ schema = 'F4-vcam-indicator-v1'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    source = 'Samsung real via USB/ADB + desktop real (sem mock)'
    parameters = [ordered]@{ deadlineS = $DeadlineSeconds }
    stages = [Collections.Generic.List[string]]::new(); sessions = [Collections.Generic.List[object]]::new()
    checks = [ordered]@{}; androidCleanupConfirmed = $false; elapsedMs = 0 }

function Invoke-E1([string]$Action) {
    $ps51 = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $client = Join-Path $Repo 'scripts\elevated\Request-LcElevated.ps1'
    $out = & $ps51 -NoProfile -ExecutionPolicy Bypass -File $client -Action $Action -TimeoutSec 120 2>&1 | Out-String
    try { $result = $out | ConvertFrom-Json -ErrorAction Stop } catch { $result = $null }
    if ($null -eq $result) { return [pscustomobject]@{ ok = $false; code = "EXIT_$LASTEXITCODE"; data = $null } }
    return $result
}

function Get-VcamSnapshot {
    $dom = Invoke-PreviewJS @'
(() => {
  const g = document.querySelector('[data-testid="health-bar"] [data-testid="vcam-indicator"]');
  if (!g) return null;
  const h = g.querySelector('[data-kind="vcam"]');
  const dot = h && h.firstElementChild;
  const detail = g.querySelector('span.truncate');
  const alert = g.querySelector('[role="alert"]');
  const r = g.getBoundingClientRect();
  return {
    name: g.getAttribute('aria-label'), detail: detail ? detail.textContent.trim() : '',
    dotClass: dot ? dot.className : '', live: g.getAttribute('aria-live'), tabIndex: g.tabIndex,
    alert: alert ? alert.textContent.trim() : null, width: r.width, height: r.height
  };
})()
'@
    $api = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('vcam_state')"
    [pscustomobject]@{ dom = $dom; api = $api }
}

function Wait-VcamSnapshot([scriptblock]$Predicate, [int]$Seconds, [string]$Failure) {
    $script:vcamSnapshot = $null
    Wait-LcUntil {
        $script:vcamSnapshot = Get-VcamSnapshot
        if ($null -eq $script:vcamSnapshot) { return $false }
        return (& $Predicate $script:vcamSnapshot)
    } $Seconds $Failure
    return $script:vcamSnapshot
}

function Test-VcamText([string]$Text, [string]$Pattern) {
    return ($Text -match $Pattern)
}

try {
    Add-Stage 'usb-selection'
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $adbPath = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source

    Invoke-SamsungSession 120 {
        Add-Stage 'indicator-idle'
        $idle = Wait-VcamSnapshot {
            param($snap)
            $null -ne $snap.dom -and $null -ne $snap.api -and $snap.api.state -ceq 'registered' -and
            $snap.api.consumers -eq 0 -and $snap.dom.dotClass -match 'bg-ok' -and
            (Test-VcamText $snap.dom.detail '^(Câmera pronta|Camera ready)$')
        } 20 'F4T05_IDLE_STATE_MISSING'
        $report.checks['idle'] = [ordered]@{ api = $idle.api; dom = $idle.dom }

        Add-Stage 'consumer-open'
        $stopA = Join-Path $work 'probe-a.stop'
        $a = Start-CameraProbe 600 45 @('--expect-live', '--stop-file', $stopA)
        $script:activeProbe = $a; $script:activeProbeStop = $stopA
        $inUse = Wait-VcamSnapshot {
            param($snap)
            $null -ne $snap.dom -and $null -ne $snap.api -and $snap.api.state -ceq 'in_use' -and
            $snap.api.consumers -eq 1 -and $snap.dom.dotClass -match 'bg-brand' -and
            (Test-VcamText $snap.dom.detail '^(Câmera em uso \(1\)|Camera in use \(1\))$')
        } 20 'F4T05_IN_USE_STATE_MISSING'
        $report.checks['inUse'] = [ordered]@{ api = $inUse.api; dom = $inUse.dom }

        Add-Stage 'consumer-close'
        Start-Sleep -Seconds 3   # >=30 quadros reais antes de desconectar (AT-4.13 não pode aprovar com 1 quadro).
        [IO.File]::WriteAllText($stopA, 'stop')
        $ra = Wait-CameraProbe $a
        $script:activeProbe = $null; $script:activeProbeStop = $null
        $report.checks['consumerA'] = [ordered]@{ exit = $ra.exit; frames = $ra.report.frames; errors = @($ra.report.errors) }
        $ready = Wait-VcamSnapshot {
            param($snap)
            $null -ne $snap.dom -and $null -ne $snap.api -and $snap.api.state -ceq 'registered' -and
            $snap.api.consumers -eq 0 -and $snap.dom.dotClass -match 'bg-ok' -and
            (Test-VcamText $snap.dom.detail '^(Câmera pronta|Camera ready)$')
        } 20 'F4T05_NOT_LEFT_IN_USE'
        $report.checks['leftInUse'] = [ordered]@{ api = $ready.api; dom = $ready.dom }
        $report.checks['at413'] = ($ra.exit -eq 0 -and $ra.report.frames -ge 30 -and
            $inUse.api.state -ceq 'in_use' -and $ready.api.state -ceq 'registered')

        Add-Stage 'unregister-during-use'
        $stopB = Join-Path $work 'probe-b.stop'
        # Margem longa: o stop-file encerra antes; a folga evita que o probe termine antes da E1.
        $b = Start-CameraProbe 1800 60 @('--expect-live', '--stop-file', $stopB)
        $script:activeProbe = $b; $script:activeProbeStop = $stopB
        $bInUse = Wait-VcamSnapshot {
            param($snap)
            $null -ne $snap.dom -and $null -ne $snap.api -and $snap.api.state -ceq 'in_use' -and
            $snap.api.consumers -eq 1
        } 20 'F4T05_SECOND_CONSUMER_MISSING'
        $report.checks['beforeUnregister'] = [ordered]@{ api = $bInUse.api; dom = $bInUse.dom }
        $framesBefore = [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)")
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $e1 = Invoke-E1 'unregister-clsid'
        $report.checks['unregisterCode'] = $e1.code
        $report.checks['unregisterOk'] = ($e1.ok -eq $true)
        $report.checks['unregisterMs'] = [int]$sw.ElapsedMilliseconds
        $errored = Wait-VcamSnapshot {
            param($snap)
            $null -ne $snap.dom -and $null -ne $snap.api -and $snap.api.state -ceq 'error' -and
            $snap.api.errorCode -ceq 'registration_lost' -and $snap.api.consumers -ge 1 -and
            $snap.dom.dotClass -match 'bg-danger' -and $null -ne $snap.dom.alert -and
            (Test-VcamText $snap.dom.detail '^(Erro na câmera: Registro removido em uso|Camera error: Registration removed while in use)$')
        } 25 'F4T05_CONTROLLED_ERROR_MISSING'
        $report.checks['errorState'] = [ordered]@{ api = $errored.api; dom = $errored.dom }
        $desktop.Refresh()
        $report.checks['desktopAlive'] = !$desktop.HasExited
        $framesAfter = [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)")
        $report.checks['previewKeptDrawing'] = ($framesAfter -gt $framesBefore)
        $report.checks['phoneStillStreaming'] = ($script:androidTest -and !$script:androidTest.HasExited)
        [IO.File]::WriteAllText($stopB, 'stop')
        $rb = Wait-CameraProbe $b
        $script:activeProbe = $null; $script:activeProbeStop = $null
        $report.checks['consumerB'] = [ordered]@{ exit = $rb.exit; frames = $rb.report.frames; errors = @($rb.report.errors) }
        $report.checks['ft403'] = ($e1.ok -eq $true -and $errored.api.state -ceq 'error' -and
            $errored.api.errorCode -ceq 'registration_lost' -and $errored.dom.dotClass -match 'bg-danger' -and
            !$desktop.HasExited -and $framesAfter -gt $framesBefore -and $script:androidTest -and !$script:androidTest.HasExited)
    }

    $bad = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ })
    $idle = @($report.sessions | Where-Object { -not $_.androidIdleAfter }).Count -eq 0
    $report.status = if ($bad.Count -eq 0 -and $idle) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'F4T05_HARNESS_ERROR' }
    $report['errorDetail'] = ($m -replace '\d{1,3}(\.\d{1,3}){3}', '<ip>' -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>').Substring(0, [Math]::Min(200, $m.Length))
    if ($null -ne $script:vcamSnapshot) { $report['lastSnapshot'] = $script:vcamSnapshot }
} finally {
    if ($script:activeProbe) {
        try {
            if ($script:activeProbeStop -and !(Test-Path -LiteralPath $script:activeProbeStop)) {
                [IO.File]::WriteAllText($script:activeProbeStop, 'stop')
            }
            [void](Wait-CameraProbe $script:activeProbe)
        } catch { }
        $script:activeProbe = $null; $script:activeProbeStop = $null
    }
    if ($phone) { try { $report.androidCleanupConfirmed = Stop-OwnedAndroid } catch { $report.androidCleanupConfirmed = $false } }
    if (!$report.androidCleanupConfirmed -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'F4T05_ANDROID_CLEANUP' }
    $report.elapsedMs = [int]$clock.ElapsedMilliseconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "F4T05 $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
