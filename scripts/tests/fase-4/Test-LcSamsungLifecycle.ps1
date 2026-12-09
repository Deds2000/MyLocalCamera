#Requires -Version 7
<#
F4-T09 com o Samsung REAL (sem mock), dentro de Invoke-LcWithCamera.ps1 (câmera via E1 + linha de base).
  -Scenario PhoneDrop  : AT-4.08 / FT-4.08. Probe aberto com o desktop pronto; numa só vida do desktop, -Drops
                         conexões do Samsung, cada uma derrubada encerrando o app no celular. Exige uma
                         sequência vídeo > placeholder por queda, câmera aberta o tempo todo e handles estáveis.
  -Scenario WindowClose: AT-4.09. Com vídeo vivo, fecha a janela do desktop por UIA (saída limpa). Exige
                         processo encerrado em até 15 s, placeholder no consumidor e consumidor sem travar.
  -Scenario OpenClose  : AT-4.11 / LT-4.03. Com o Samsung transmitindo, abre/fecha a câmera -Cycles vezes
                         pelo probe (-FramesPerCycle quadros cada). Exige todos os ciclos OK, fps sem queda
                         (quando FramesPerCycle >= 30) e handles do desktop/Frame Server estáveis (<= +50).
  -Scenario FrameServerRestart: FT-4.02. Com o Samsung transmitindo e um consumidor aberto, a E1 reinicia o
                         serviço Frame Server e precisa provar PID novo com processo mais recente; um novo
                         consumidor precisa receber vídeo vivo (câmera de vida System volta e a DLL reconecta
                         ao pipe) com o desktop e o preview vivos o tempo todo.
Serial/IP só em memória; evidência sem identificadores.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('PhoneDrop', 'WindowClose', 'OpenClose', 'FrameServerRestart')][string]$Scenario,
    [ValidateRange(1, 40)][int]$Drops = 3,
    [ValidateRange(1, 250)][int]$Cycles = 50,
    [ValidateRange(1, 120)][int]$FramesPerCycle = 60,
    [ValidateRange(60, 470)][int]$DeadlineSeconds = 280,
    [switch]$FastApprove,
    [Parameter(Mandatory)][string]$EvidencePath
)
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $PSScriptRoot 'LcSamsungSession.ps1')
$probeExe = Join-Path $Repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('LcSamsungLife-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$clock = [Diagnostics.Stopwatch]::StartNew()
$phone = $null; $adbPath = $null; $androidTest = $null; $capture = $null; $stderrTask = $null
$script:LcDeadlineSeconds = $DeadlineSeconds
$report = [ordered]@{ schema = 'F4-samsung-lifecycle-v1'; scenario = $Scenario; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    source = 'Samsung real via USB/ADB (sem mock)'; parameters = [ordered]@{ drops = $Drops; cycles = $Cycles; framesPerCycle = $FramesPerCycle; deadlineS = $DeadlineSeconds }
    stages = [Collections.Generic.List[string]]::new(); sessions = [Collections.Generic.List[object]]::new()
    handles = [Collections.Generic.List[object]]::new(); probe = $null; cycles = $null; checks = [ordered]@{}
    androidCleanupConfirmed = $false; elapsedMs = 0 }

function Add-HandleSample([string]$Label, $Desktop) {
    $d = $null; $fs = $null
    try { $Desktop.Refresh(); if (!$Desktop.HasExited) { $d = $Desktop.HandleCount } } catch { }
    try {
        $svc = Get-CimInstance Win32_Service -Filter "Name='FrameServer'" -ErrorAction Stop
        if ($svc.ProcessId) { $fs = (Get-Process -Id $svc.ProcessId -ErrorAction Stop).HandleCount }
    } catch { }
    $report.handles.Add([ordered]@{ label = $Label; t = [int]$clock.Elapsed.TotalSeconds; desktop = $d; frameServer = $fs })
}
function Get-HandleGrowth([string]$Key) {
    $v = @($report.handles | Where-Object { $null -ne $_[$Key] -and $_[$Key] -gt 0 } | ForEach-Object { [int]$_[$Key] })
    if ($v.Count -lt 2) { return $null }
    # Base = 1ª amostra depois do aquecimento (2ª), comparada com a última.
    $v[-1] - $v[[Math]::Min(1, $v.Count - 1)]
}
function Invoke-E1([string]$Action) {
    $ps51 = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $client = Join-Path $Repo 'scripts\elevated\Request-LcElevated.ps1'
    $out = & $ps51 -NoProfile -ExecutionPolicy Bypass -File $client -Action $Action -TimeoutSec 120 2>&1 | Out-String
    try { $result = $out | ConvertFrom-Json -ErrorAction Stop }
    catch { $result = $null }
    if ($null -eq $result) {
        return [pscustomobject]@{ ok = $false; code = "EXIT_$LASTEXITCODE"; data = $null }
    }
    return $result
}
function Get-PreviewFrames { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") }
function Get-Segments($probeReport) { @($probeReport.segments | ForEach-Object { $_.kind }) -join '>' }

$script:probeH = $null
try {
    Add-Stage 'usb-selection'
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $adbPath = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source
    switch ($Scenario) {
        'PhoneDrop' {
            # Uma só sessão do probe do início ao fim; termina pelo --stop-file depois da última queda.
            $stopFile = Join-Path $work 'probe.stop'
            Invoke-DesktopLife {
                param($desktop, $window)
                Add-Stage 'probe-open'
                $script:probeH = Start-CameraProbe (30 * $DeadlineSeconds) $DeadlineSeconds @('--stop-file', $stopFile)
                Add-HandleSample 'desktop-ready' $desktop
                for ($i = 1; $i -le $Drops; $i++) {
                    if ($clock.Elapsed.TotalSeconds -ge $DeadlineSeconds - 30) { throw 'F4S_CYCLES_DEADLINE' }
                    $lcSess = New-LcSession 1
                    Connect-Samsung $window 1 $lcSess -Fast:$FastApprove
                    Add-Stage "streaming-$i"; Start-Sleep -Seconds 1
                    Add-Stage "drop-$i"
                    $lcSess.androidIdleAfter = Stop-OwnedAndroid
                    if (!$lcSess.androidIdleAfter) { throw 'F4S_ANDROID_NOT_IDLE_AFTER_DROP' }
                    Start-Sleep -Seconds 2   # > 1 s de repetição + 16 quadros de placeholder
                    if ($i -eq 1 -or $i % 5 -eq 0 -or $i -eq $Drops) { Add-HandleSample "after-drop-$i" $desktop }
                }
                Start-Sleep -Seconds 1
                Add-Stage 'stop-probe-with-desktop-alive'
                $openS = $script:probeH.sw.Elapsed.TotalSeconds
                [IO.File]::WriteAllText($stopFile, 'stop')
                $r = Wait-CameraProbe $script:probeH; $script:probeResult = $r; $script:probeH = $null
                $script:probeOpenSeconds = $openS
            }
            $r = $script:probeResult
            $report.probe = $r.report; $kinds = Get-Segments $r.report
            $report.checks['probeExit'] = $r.exit
            $report.checks['segments'] = $kinds
            $live = ([regex]::Matches($kinds, 'live')).Count
            $report.checks['liveSegments'] = $live
            $report.checks['onePlaceholderAfterEachDrop'] = ($live -eq $Drops -and $kinds -match '^(placeholder>)?(live>placeholder>?)+$')
            # Câmera aberta o tempo todo: quadros ~ 30 fps x tempo aberto (desconta ~3 s de abertura).
            $report.checks['probeOpenSeconds'] = [int]$script:probeOpenSeconds
            $report.checks['cameraStayedOpen'] = ($r.exit -eq 0 -and $r.report.frames -ge [int](0.95 * 30 * ($script:probeOpenSeconds - 3)))
            $g = Get-HandleGrowth 'desktop'; $report.checks['desktopHandleGrowth'] = $g
            $report.checks['desktopHandlesStable'] = ($null -ne $g -and $g -le 50)
            $gf = Get-HandleGrowth 'frameServer'; $report.checks['frameServerHandleGrowth'] = $gf
            if ($null -ne $gf) { $report.checks['frameServerHandlesStable'] = ($gf -le 50) }
        }
        'WindowClose' {
            Invoke-DesktopLife {
                param($desktop, $window)
                $lcSess = New-LcSession 5
                Connect-Samsung $window 5 $lcSess
                Add-Stage 'streaming-probe-open'
                $script:probeH = Start-CameraProbe 600 45 @(); Start-Sleep -Seconds 5
                Add-Stage 'close-window'
                $sw = [Diagnostics.Stopwatch]::StartNew()
                $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
                $exited = $desktop.WaitForExit(15000)
                $report.checks['desktopExitedCleanly'] = $exited
                $report.checks['desktopExitMs'] = [int]$sw.ElapsedMilliseconds
                if ($exited) { $report.checks['desktopExitCode'] = $desktop.ExitCode }
                $lcSess.androidIdleAfter = Stop-OwnedAndroid
                $r = Wait-CameraProbe $script:probeH; $script:probeResult = $r; $script:probeH = $null
            }
            $r = $script:probeResult
            $report.probe = $r.report; $kinds = Get-Segments $r.report
            $report.checks['probeExit'] = $r.exit
            $report.checks['segments'] = $kinds
            $report.checks['placeholderAfterClose'] = ($kinds -match '^(placeholder>)?live>placeholder$')
            $report.checks['consumerNotHung'] = ($r.exit -eq 0 -and $r.report.frames -ge 600)
        }
        'FrameServerRestart' {
            Invoke-SamsungSession 150 {
                Add-Stage 'consumer-a-open'
                $a = Start-CameraProbe 900 45 @()
                Start-Sleep -Seconds 4
                $framesBefore = Get-PreviewFrames
                Add-Stage 'restart-frameserver'
                $sw = [Diagnostics.Stopwatch]::StartNew()
                $e1 = Invoke-E1 'restart-frameserver'
                $e1Data = $e1.data
                $report.checks['restartCode'] = $e1.code
                $report.checks['restartOk'] = ($e1.ok -eq $true)
                $report.checks['restartMs'] = [int]$sw.ElapsedMilliseconds
                $report.checks['restartPidChanged'] = ($null -ne $e1Data -and $e1Data.pidChanged -eq $true)
                $report.checks['restartAfterRunning'] = ($null -ne $e1Data -and $null -ne $e1Data.after -and
                    $e1Data.after.state -ceq 'Running')
                $report.checks['restartMonitorPresent'] = ($null -ne $e1Data -and $null -ne $e1Data.monitorBefore -and
                    $null -ne $e1Data.monitorAfter -and $e1Data.monitorBefore.present -and $e1Data.monitorAfter.present)
                $ra = Wait-CameraProbe $a
                $report['consumerA'] = [ordered]@{ exit = $ra.exit; frames = $ra.report.frames; errors = @($ra.report.errors) }
                Add-Stage 'consumer-b-open'
                $rb = $null
                for ($k = 1; $k -le 3; $k++) {
                    $rb = Wait-CameraProbe (Start-CameraProbe 150 30 @('--expect-live'))
                    if ($rb.exit -eq 0) { break }
                    Start-Sleep -Seconds 3
                }
                $report.probe = $rb.report
                $report.checks['consumerBAttempts'] = $k
                $report.checks['liveAfterRestart'] = ($rb.exit -eq 0 -and $rb.report.pass)
                $desktop.Refresh()
                $report.checks['desktopAlive'] = !$desktop.HasExited
                $framesAfter = Get-PreviewFrames
                $report.checks['previewKeptDrawing'] = ($framesAfter -gt $framesBefore + 30)
                $report.checks['phoneStillStreaming'] = ($script:androidTest -and !$script:androidTest.HasExited)
            }
        }
        'OpenClose' {
            $hold = [Math]::Max(30, $DeadlineSeconds - 60)
            Invoke-SamsungSession $hold {
                Add-HandleSample 'streaming' $desktop
                $rows = [Collections.Generic.List[object]]::new()
                for ($i = 1; $i -le $Cycles; $i++) {
                    if ($clock.Elapsed.TotalSeconds -ge $DeadlineSeconds - 25) { throw 'F4S_CYCLES_DEADLINE' }
                    $sw = [Diagnostics.Stopwatch]::StartNew()
                    $r = Wait-CameraProbe (Start-CameraProbe $FramesPerCycle 30 @())
                    $rows.Add([ordered]@{ i = $i; exit = $r.exit; ms = [int]$sw.ElapsedMilliseconds
                        frames = $r.report.frames; fps = $r.report.fps })
                    if ($i -eq 1 -or $i % 10 -eq 0 -or $i -eq $Cycles) { Add-HandleSample "cycle-$i" $desktop }
                    if ($i % 25 -eq 0) { Add-Stage "cycle-$i" }
                }
                $script:cycleRows = $rows
            }
            $rows = $script:cycleRows; $report.cycles = $rows
            $report.checks['cyclesCompleted'] = $rows.Count
            $report.checks['allCyclesOk'] = ($rows.Count -eq $Cycles -and @($rows | Where-Object { $_.exit -ne 0 -or $_.frames -lt $FramesPerCycle }).Count -eq 0)
            $ms = @($rows | ForEach-Object { $_.ms } | Sort-Object)
            $report.checks['cycleMsP50'] = $ms[[int]($ms.Count / 2)]; $report.checks['cycleMsMax'] = $ms[-1]
            if ($FramesPerCycle -ge 30) {
                $fps = @($rows | ForEach-Object { [double]$_.fps })
                $report.checks['fpsMin'] = ($fps | Measure-Object -Minimum).Minimum
                $first = ($fps | Select-Object -First 10 | Measure-Object -Average).Average
                $last = ($fps | Select-Object -Last 10 | Measure-Object -Average).Average
                $report.checks['fpsFirst10'] = [Math]::Round($first, 2); $report.checks['fpsLast10'] = [Math]::Round($last, 2)
                $report.checks['noFpsDrop'] = ($last -ge $first - 0.5 -and $report.checks['fpsMin'] -ge 28.5)
            }
            $g = Get-HandleGrowth 'desktop'; $report.checks['desktopHandleGrowth'] = $g
            $report.checks['desktopHandlesStable'] = ($null -ne $g -and $g -le 50)
            $gf = Get-HandleGrowth 'frameServer'; $report.checks['frameServerHandleGrowth'] = $gf
            if ($null -ne $gf) { $report.checks['frameServerHandlesStable'] = ($gf -le 50) }
        }
    }
    $bad = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ })
    $idle = @($report.sessions | Where-Object { -not $_.androidIdleAfter }).Count -eq 0
    $report.status = if ($bad.Count -eq 0 -and $idle) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'F4S_HARNESS_ERROR' }
    $report['errorDetail'] = ($m -replace '\d{1,3}(\.\d{1,3}){3}', '<ip>' -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>').Substring(0, [Math]::Min(200, $m.Length))
} finally {
    if ($script:probeH) { try { [void](Wait-CameraProbe $script:probeH) } catch { } }
    if ($phone) { try { $report.androidCleanupConfirmed = Stop-OwnedAndroid } catch { $report.androidCleanupConfirmed = $false } }
    if (!$report.androidCleanupConfirmed -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'F4S_ANDROID_CLEANUP' }
    $report.elapsedMs = [int]$clock.ElapsedMilliseconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 7), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "F4S $Scenario $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
