#Requires -Version 7
<#
F4-T09: ciclo de vida e testes por ciclos (cadeia desktop release + mock-sender + vcam-probe).
  -Scenario reconnect|openclose|phone-drop|desktop-restart|short   -Target Pipe|Camera
Resultado em -Target Pipe e "pre-evidencia nivel pipe (nao substitui o ID na camera)".
Orcamento por cenario <= 10 min (BudgetSeconds, padrao 540); cleanup mata so o job proprio.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('reconnect', 'openclose', 'phone-drop', 'desktop-restart', 'short')][string]$Scenario,
    [ValidateSet('Pipe', 'Camera')][string]$Target = 'Pipe',
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$EvidenceDir,
    [int]$Cycles = 0,
    [int]$BudgetSeconds = 540,
    [int]$MaxHandleGrowth = 50,
    [int]$MaxWorkingSetGrowthMB = 150
)
$ErrorActionPreference = 'Stop'
if (!$EvidenceDir) { $EvidenceDir = Join-Path $Repo 'docs\tests\evidence\fase-4\F4-T09' }
$ev = Join-Path $Repo 'docs\tests\evidence\fase-3'
$cdpSrc = (Get-Content -Raw -LiteralPath (Join-Path $ev 'F3-T09\Cdp.ps1')).Replace(
    "'^http://localhost:1420/'", "'^(https?|tauri)://(tauri\.)?localhost'")
Invoke-Expression $cdpSrc
Add-Type -Path (Join-Path $ev 'F3-T10\F3T10OwnedJob.cs')
$clock = [Diagnostics.Stopwatch]::StartNew()
$label = 'pre-evidencia nivel pipe (nao substitui o ID na camera)'
$report = [ordered]@{
    schema = 'F4T09-lifecycle-v1'; scenario = $Scenario; target = $Target
    level = $(if ($Target -eq 'Pipe') { $label } else { 'camera' })
    status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = [DateTime]::UtcNow.ToString('o'); endedUtc = $null
    elapsedMs = 0; budgetSeconds = $BudgetSeconds; desktopExeUtc = $null
    result = $null; metricsBefore = $null; metricsAfter = $null
    cleanupConfirmed = $false; leftoverProcesses = $null; mockExit = $null; errorDetail = $null; harnessExit = $null
}
$script:stage = 'init'; $script:allIds = @(); $script:job = $null; $script:desktop = $null; $script:mock = $null
$profileRoot = Join-Path ([IO.Path]::GetTempPath()) ('F4T09-' + [guid]::NewGuid().ToString('N'))
. (Join-Path $PSScriptRoot 'fase-4-lifecycle-lib.ps1')
[void][IO.Directory]::CreateDirectory($EvidenceDir)
$csvPath = Join-Path $EvidenceDir "$Scenario-$($Target.ToLower()).csv"

function Run-Cycles([int]$N, [int]$Frames, [int]$SampleEvery) {
    $rows = [Collections.Generic.List[object]]::new(); $ok = 0; $incomplete = $false
    for ($i = 1; $i -le $N; $i++) {
        if ((Left-Seconds) -lt 25) { $incomplete = $true; break }
        $r = Invoke-Probe $Frames 15
        $good = ($r.exit -eq 0 -and $r.report -and $r.report.frames -ge $Frames)
        if ($good) { $ok++ }
        $m = if ($i % $SampleEvery -eq 0) { Get-DesktopMetrics } else { $null }
        $rows.Add([pscustomobject]@{ cycle = $i; ok = [int]$good; exit = $r.exit; wallMs = $r.ms
            frames = $(if ($r.report) { $r.report.frames } else { 0 }); handles = $m.handles; workingSetMB = $m.workingSetMB })
    }
    $rows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8
    $ms = @($rows | ForEach-Object wallMs | Sort-Object)
    [ordered]@{ requested = $N; completed = $rows.Count; succeeded = $ok; incomplete = $incomplete; framesPerCycle = $Frames
        wallMsP50 = $(if ($ms.Count) { $ms[[int]($ms.Count * 0.5)] } else { $null }); wallMsP95 = $(if ($ms.Count) { $ms[[Math]::Min($ms.Count - 1, [int]($ms.Count * 0.95))] } else { $null })
        wallMsMax = $(if ($ms.Count) { $ms[-1] } else { $null }); csv = (Split-Path $csvPath -Leaf)
        note = 'wallMs = tempo do processo probe (inicio, conexao ao pipe, N quadros, saida); inclui startup do probe' }
}
function Check-Bounds($res) {
    $b = $report.metricsBefore; $a = $report.metricsAfter
    $res.handleGrowth = $a.handles - $b.handles; $res.workingSetGrowthMB = [Math]::Round($a.workingSetMB - $b.workingSetMB, 1)
    $res.bounds = "handles <= +$MaxHandleGrowth (limite de vazamento operacional, escolha do harness); workingSet <= +$MaxWorkingSetGrowthMB MB"
    $res.desktopAlive = [bool](Get-Process -Id $desktop.Id -ErrorAction SilentlyContinue)
    return ($res.handleGrowth -le $MaxHandleGrowth -and $res.workingSetGrowthMB -le $MaxWorkingSetGrowthMB -and $res.desktopAlive)
}
function Run-Counted([int]$N, [int]$Frames) {
    $warm = Invoke-Probe $Frames 15   # aquecimento: nao conta
    $report.metricsBefore = Get-DesktopMetrics
    $res = Run-Cycles $N $Frames 10
    $report.metricsAfter = Get-DesktopMetrics
    $bounded = Check-Bounds $res
    $res.pass = ($warm.exit -eq 0 -and $res.succeeded -eq $N -and $res.completed -eq $N -and $bounded)
    $report.result = $res
    return $res.pass
}
function Wait-Exit($h, [int]$Sec) { [void]$h.proc.WaitForExit($Sec * 1000) }

$pass = $false
try {
    Initialize-Chain
    Start-Desktop
    Start-Mock 300
    switch ($Scenario) {
        'reconnect' { $n = if ($Cycles) { $Cycles } else { 100 }; Stage 'cycles'; $pass = Run-Counted $n 5 }
        'openclose' { $n = if ($Cycles) { $Cycles } else { 200 }; Stage 'cycles'; $pass = Run-Counted $n 1 }
        'short' {
            $report.metricsBefore = Get-DesktopMetrics
            $a = Run-Cycles 5 5 5; $b = Invoke-Probe 1 15
            $report.metricsAfter = Get-DesktopMetrics
            $report.result = [ordered]@{ reconnect5 = $a; open1Exit = $b.exit }
            $pass = ($a.succeeded -eq 5 -and $b.exit -eq 0)
        }
        'phone-drop' {
            Stage 'phone-drop'
            $h = Start-ProbeAsync 450 60
            Start-Sleep -Seconds 4
            $mockA = $mock; $mockA.Kill($true); $tKill = $clock.Elapsed
            Start-Sleep -Seconds 4
            $aliveDuringDrop = !$h.proc.HasExited
            $m2 = Start-Mock 60 -NoDialogOk
            $approval = $script:lastMockApproval
            Wait-Exit $h 45
            $r = Get-AsyncResult $h
            $rep = $r.report
            $res = [ordered]@{ consumerAliveDuringDrop = $aliveDuringDrop; secondMockApproval = $approval; probeExit = $r.exit
                probeMs = $r.ms; frames = $rep.frames; gaps = $rep.gaps; dropped_estimate = $rep.dropped_estimate
                maxDeltaMs = $rep.delta_ms.max; errors = $rep.errors; desktopAlive = [bool](Get-Process -Id $desktop.Id -ErrorAction SilentlyContinue)
                interpretation = 'consumidor segue conectado ao pipe; quadros retomam quando novo mock conecta (maxDeltaMs ~ janela sem quadros)' }
            # exit 2 e esperado: a lacuna provoca fps/jitter/dropped; qualquer outro erro (pipe_closed, seq, pts) reprova.
            $other = @($rep.errors | Where-Object { $_ -notmatch '^(fps|jitter|dropped):' })
            $res.unexpectedErrors = $other
            $res.pass = ($aliveDuringDrop -and $rep.frames -ge 450 -and $rep.gaps -ge 1 -and $other.Count -eq 0 -and $res.desktopAlive)
            $report.result = $res; $pass = $res.pass
        }
        'desktop-restart' {
            Stage 'desktop-restart'
            $h = Start-ProbeAsync 100000 60
            Start-Sleep -Seconds 4
            $tKill = [Diagnostics.Stopwatch]::StartNew()
            $desktop.Kill($true)
            Wait-Exit $h 20
            $detectMs = [int]$tKill.ElapsedMilliseconds
            $r1 = Get-AsyncResult $h
            if (!$h.proc.HasExited) { try { $h.proc.Kill($true) } catch { } }
            $report.metricsBefore = $null
            Start-Desktop
            Start-Mock 60
            $tr = [Diagnostics.Stopwatch]::StartNew()
            $r2 = Invoke-Probe 60 20
            $res = [ordered]@{ consumerSawDisconnect = $h.proc.HasExited -and $r1.exit -ne 0; disconnectDetectMs = $detectMs; probeAExit = $r1.exit
                probeAErrors = $r1.report.errors; reconnectProbeExit = $r2.exit; reconnectFrames = $r2.report.frames; reconnectMs = $r2.ms
                restartedDesktopMetrics = Get-DesktopMetrics }
            $res.pass = ($res.consumerSawDisconnect -and $r2.exit -eq 0 -and $r2.report.frames -ge 60)
            $report.result = $res; $pass = $res.pass
        }
    }
    $report.failure = 'NONE'
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'HARNESS_ERROR' }
    $report.errorDetail = Sanitize ("{0} | stage={1} | line={2}" -f $m, $script:stage, $_.InvocationInfo.ScriptLineNumber)
} finally {
    Stop-Chain
}
$report.status = if ($report.failure -eq 'NONE' -and $pass -and $report.cleanupConfirmed) { 'PASS' }
    elseif ($report.result -and $report.result.incomplete) { 'INCOMPLETE' } else { 'FAIL' }
$report.endedUtc = [DateTime]::UtcNow.ToString('o'); $report.elapsedMs = [int]$clock.ElapsedMilliseconds
$report.harnessExit = if ($report.status -eq 'PASS') { 0 } else { 1 }
[IO.File]::WriteAllText((Join-Path $EvidenceDir "$Scenario-$($Target.ToLower()).json"), ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
Write-Output ("F4T09 {0} {1} failure={2} elapsed={3}s" -f $Scenario, $report.status, $report.failure, [int]$clock.Elapsed.TotalSeconds)
exit $report.harnessExit
