#Requires -Version 7
<#
Fase 4 com o Samsung REAL (decisão do usuário 2026-12-09: sem mock-sender). Roda dentro de
Invoke-LcWithCamera.ps1, que registra/remove a câmera via E1 e compara a linha de base.
Reaproveita os blocos aprovados do F3 (seleção USB do Samsung, broker de pareamento + instrumentação
DeepLinkDispatchTest, aprovação "Só desta vez" via UIA, desktop release com perfil isolado).
  -Scenario Live      : uma sessão; com o preview desenhando, vcam-probe exige vídeo vivo na câmera.
  -Scenario Reconnect : F4-T02/AT-4.07/08: probe aberto antes do desktop; duas sessões de desktop
                        (cada uma encerrada pelo runtime); exige placeholder > vídeo > placeholder > vídeo
                        com a câmera aberta o tempo todo.
  -Scenario Latency   : PT-4.03: 60 s de vídeo vivo; casa cada quadro novo entregue pela câmera com o
                        último quadro escrito pelo desktop antes da entrega (slot "último vence" da DLL),
                        no relógio QPC comum; latência = chegada no consumidor - recepção no desktop.
Prazo total 280 s (os helpers do F3 abortam aos 285 s). Serial/IP ficam só em memória.
#>
[CmdletBinding()]
param([ValidateSet('Live', 'Reconnect', 'Latency')][string]$Scenario = 'Live', [string]$EvidencePath)
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $PSScriptRoot 'LcSamsungSession.ps1')
if (!$EvidencePath) { $EvidencePath = Join-Path $Repo "docs\tests\evidence\fase-4\F4-T02\samsung-$($Scenario.ToLower()).json" }
$probeExe = Join-Path $Repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('LcSamsung-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)

$clock = [Diagnostics.Stopwatch]::StartNew()
$phone = $null; $adbPath = $null; $androidTest = $null; $capture = $null; $stderrTask = $null
$script:LcDeadlineSeconds = 280
$report = [ordered]@{ schema = 'F4-samsung-camera-v1'; scenario = $Scenario; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    source = 'Samsung real via USB/ADB (sem mock)'; stages = [Collections.Generic.List[string]]::new()
    sessions = [Collections.Generic.List[object]]::new(); probe = $null; checks = [ordered]@{}
    androidCleanupConfirmed = $false; elapsedMs = 0 }

function Get-Pct([double[]]$v, [double]$p) {
    if ($v.Count -eq 0) { return $null }
    $o = [double[]]($v | Sort-Object); $o[[Math]::Max(0, [int][Math]::Ceiling($p / 100 * $o.Count) - 1)]
}
# PT-4.03: casa as amostras novas do probe com o rastro do desktop (µs de QPC nos dois lados).
function Measure-Latency($probeRows, $desktopFrames) {
    $w = @($desktopFrames | ForEach-Object { , @([double]$_[0], [double]$_[1]) } | Sort-Object { $_[1] })
    $tot = [Collections.Generic.List[double]]::new(); $dll = [Collections.Generic.List[double]]::new()
    $fs = [Collections.Generic.List[double]]::new(); $ambiguous = 0; $unmatched = 0; $k = -1
    foreach ($row in $probeRows) {
        if ([int]$row[2] -ne 1) { continue }
        $d = [double]$row[0] / 10; $r = [double]$row[1]
        while ($k + 1 -lt $w.Count -and $w[$k + 1][1] -le $d) { $k++ }
        if ($k -lt 0 -or ($d - $w[$k][1]) -gt 200000) { $unmatched++; continue }
        if ($d - $w[$k][1] -lt 1000) { $ambiguous++ }
        $tot.Add($r - $w[$k][0]); $dll.Add($d - $w[$k][1]); $fs.Add($r - $d)
    }
    $pct = { param($l) if ($l.Count) { [ordered]@{ p50 = Get-Pct $l 50; p95 = Get-Pct $l 95; max = ($l | Measure-Object -Maximum).Maximum } } }
    $desk = [double[]]@($w | ForEach-Object { $_[1] - $_[0] })
    [ordered]@{ unit = 'us'; matched = $tot.Count; unmatched = $unmatched; ambiguousUnder1ms = $ambiguous
        desktopFrames = $w.Count; receptionToConsumer = (& $pct $tot); receptionToWrite = (& $pct $desk)
        writeToDllDelivery = (& $pct $dll); dllDeliveryToConsumer = (& $pct $fs) }
}
$probeH = $null
try {
    Add-Stage 'usb-selection'
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $adbPath = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source
    if ($Scenario -eq 'Live') {
        Invoke-SamsungSession 0 {
            $h = Start-CameraProbe 300 45 @('--expect-live')
            $r = Wait-CameraProbe $h
            $report.probe = $r.report; $report.checks['probeExit'] = $r.exit
            $report.checks['liveOnCamera'] = ($r.exit -eq 0 -and $r.report -and $r.report.pass)
        }
    } elseif ($Scenario -eq 'Latency') {
        Invoke-SamsungSession 0 {
            $tracePath = Join-Path $work 'probe-trace.json'
            $h = Start-CameraProbe 1800 90 @('--expect-live', '--latency-trace', $tracePath)
            $r = Wait-CameraProbe $h
            Add-Stage 'desktop-trace'
            $dt = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('vcam_latency_trace', { windowMs: 120000 })"
            $rows = if (Test-Path $tracePath) { @((Get-Content -Raw $tracePath | ConvertFrom-Json).samples) } else { @() }
            $report.probe = $r.report; $report.checks['probeExit'] = $r.exit
            $report.checks['probeValid'] = ($r.exit -eq 0 -and $r.report -and $r.report.pass)
            $fsTransit = [double[]]@($rows | Where-Object { [int]$_[2] -eq 1 } | ForEach-Object { [double]$_[1] - [double]$_[0] / 10 })
            $report['sampleTimeOnQpc'] = [ordered]@{ p50us = Get-Pct $fsTransit 50; p95us = Get-Pct $fsTransit 95 }
            $report.checks['sampleTimeIsQpc'] = ($fsTransit.Count -gt 0 -and (Get-Pct $fsTransit 50) -ge 0 -and (Get-Pct $fsTransit 95) -lt 100000)
            $lat = Measure-Latency $rows @($dt.frames)
            $report['latency'] = $lat
            $report.checks['enoughMatched'] = ($lat.matched -ge 1500)
            $report.checks['p95Within30ms'] = ($lat.receptionToConsumer -and $lat.receptionToConsumer.p95 -le 30000)
        }
    } else {
        Add-Stage 'probe-open-before-desktop'
        $probeH = Start-CameraProbe 3600 130 @()
        Start-Sleep -Seconds 3
        Invoke-SamsungSession 8 $null
        Add-Stage 'desktop-closed-gap'
        Start-Sleep -Seconds 3
        Invoke-SamsungSession 8 $null
        Add-Stage 'wait-probe'
        $r = Wait-CameraProbe $probeH; $probeH = $null
        $report.probe = $r.report; $report.checks['probeExit'] = $r.exit
        $kinds = @($r.report.segments | ForEach-Object { $_.kind }) -join '>'
        $report.checks['segments'] = $kinds
        $report.checks['placeholderLivePlaceholderLive'] = ($kinds -match '^placeholder>live>placeholder>live')
        $report.checks['cameraStayedOpen'] = ($r.report -and $r.report.frames -ge 3600)
        $report.checks['probeValid'] = ($r.exit -eq 0 -and $r.report.pass)
    }
    $bad = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ })
    $report.status = if ($bad.Count -eq 0 -and @($report.sessions | Where-Object { -not $_.androidIdleAfter }).Count -eq 0) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'F4S_HARNESS_ERROR' }
    $report['errorDetail'] = ($m -replace '\d{1,3}(\.\d{1,3}){3}', '<ip>' -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>').Substring(0, [Math]::Min(200, $m.Length))
} finally {
    if ($probeH) { try { [void](Wait-CameraProbe $probeH) } catch { } }
    if ($phone) { try { $report.androidCleanupConfirmed = Stop-OwnedAndroid } catch { $report.androidCleanupConfirmed = $false } }
    if (!$report.androidCleanupConfirmed -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'F4S_ANDROID_CLEANUP' }
    $report.elapsedMs = [int]$clock.ElapsedMilliseconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 7), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "F4S $Scenario $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
