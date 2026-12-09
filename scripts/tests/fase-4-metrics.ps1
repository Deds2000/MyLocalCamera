#Requires -Version 7
<#
F4-T11: IT-4.07 (latencia), PT-4.02 (CPU), PT-4.05 (zero drops) no ambiente H, nivel pipe.
Cadeia real: desktop release + mock-sender + vcam-probe --pipe (consumidor; sem camera virtual).
Fases (um unico desktop): baseline 60 s sem consumidor -> probe + aquecimento 10 s -> reset de metricas
-> 60 s de regime com amostragem de CPU 1 Hz -> leitura de vcam_metrics via CDP.
CPU = Get-Process.TotalProcessorTime do processo desktop (NAO inclui filhos do WebView2); inclui
decode+compose+preview, nao so o caminho vcam; custo vcam = delta(com consumidor - baseline).
Saida: it-4.07.json, pt-4.02.json, pt-4.05.json em -EvidenceDir. Orcamento total <= 10 min.
#>
[CmdletBinding()]
param(
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$EvidenceDir,
    [int]$SteadySeconds = 60,
    [int]$WarmupSeconds = 10,
    [int]$BudgetSeconds = 540
)
$ErrorActionPreference = 'Stop'
$Target = 'Pipe'
if (!$EvidenceDir) { $EvidenceDir = Join-Path $Repo 'docs\tests\evidence\fase-4\F4-T11' }
$ev = Join-Path $Repo 'docs\tests\evidence\fase-3'
$cdpSrc = (Get-Content -Raw -LiteralPath (Join-Path $ev 'F3-T09\Cdp.ps1')).Replace(
    "'^http://localhost:1420/'", "'^(https?|tauri)://(tauri\.)?localhost'")
Invoke-Expression $cdpSrc
Add-Type -Path (Join-Path $ev 'F3-T10\F3T10OwnedJob.cs')
$clock = [Diagnostics.Stopwatch]::StartNew()
$report = [ordered]@{ cleanupConfirmed = $false; leftoverProcesses = $null; mockExit = $null; desktopExeUtc = $null }
$script:stage = 'init'; $script:allIds = @(); $script:job = $null; $script:desktop = $null; $script:mock = $null
$profileRoot = Join-Path ([IO.Path]::GetTempPath()) ('F4T09-' + [guid]::NewGuid().ToString('N'))
. (Join-Path $PSScriptRoot 'fase-4-lifecycle-lib.ps1')
[void][IO.Directory]::CreateDirectory($EvidenceDir)
$cores = [Environment]::ProcessorCount
$startUtc = [DateTime]::UtcNow
$failure = 'NONE'; $detail = $null; $baseline = $null; $steady = $null; $snap = $null; $probeRes = $null

# Amostra CPU (% de um nucleo) a 1 Hz por $Sec segundos, com prazo absoluto.
function Sample-Cpu([int]$Sec) {
    $s = [Collections.Generic.List[double]]::new()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Get-Process -Id $desktop.Id
    $prev = $p.TotalProcessorTime.TotalSeconds; $prevT = $sw.Elapsed.TotalSeconds
    $startCpu = $prev; $next = 1.0
    while ($sw.Elapsed.TotalSeconds -lt $Sec) {
        $wait = $next - $sw.Elapsed.TotalSeconds
        if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) }
        $next += 1.0
        $p.Refresh(); $cur = $p.TotalProcessorTime.TotalSeconds; $t = $sw.Elapsed.TotalSeconds
        if ($t -gt $prevT) { $s.Add(100.0 * ($cur - $prev) / ($t - $prevT)) }
        $prev = $cur; $prevT = $t
    }
    $a = $s.ToArray(); $sorted = $a | Sort-Object
    [ordered]@{ seconds = [Math]::Round($prevT, 2); samples = $a.Count
        mean_pct_one_core = [Math]::Round(100.0 * ($prev - $startCpu) / $prevT, 2)
        p95_pct_one_core = $(if ($a.Count) { [Math]::Round($sorted[[Math]::Ceiling(0.95 * $a.Count) - 1], 2) } else { $null })
        max_pct_one_core = $(if ($a.Count) { [Math]::Round($sorted[-1], 2) } else { $null }) }
}
function Invoke-Vcam([string]$cmd, [string]$extra = '') {
    Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('$cmd'$extra)"
}

try {
    Initialize-Chain
    Start-Desktop
    Start-Mock 420
    Stage 'baseline-warmup'; Start-Sleep -Seconds $WarmupSeconds
    Stage 'baseline-60s'; $baseline = Sample-Cpu $SteadySeconds
    $baseline.vcam_consumers = 0
    Stage 'probe-start'
    $frames = 30 * ($WarmupSeconds + $SteadySeconds + 15)
    $h = Start-ProbeAsync $frames ($WarmupSeconds + $SteadySeconds + 40)
    Start-Sleep -Seconds $WarmupSeconds
    if ($h.proc.HasExited) { throw 'PROBE_EXITED_EARLY' }
    Stage 'reset'; [void](Invoke-Vcam 'vcam_metrics_reset')
    Stage 'steady-60s'; $steady = Sample-Cpu $SteadySeconds
    $snap = Invoke-Vcam 'vcam_metrics' ',{windowMs: 120000}'
    $steady.probe_alive_at_end = !$h.proc.HasExited
    Stage 'probe-finish'
    [void]$h.proc.WaitForExit(60000)
    if (!$h.proc.HasExited) { try { $h.proc.Kill($true) } catch { } }
    $probeRes = Get-AsyncResult $h
} catch {
    $m = [string]$_.Exception.Message
    $failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'HARNESS_ERROR' }
    $detail = Sanitize ("{0} | stage={1} | line={2}" -f $m, $script:stage, $_.InvocationInfo.ScriptLineNumber)
} finally { Stop-Chain }

$endUtc = [DateTime]::UtcNow
$envInfo = [ordered]@{ environment = 'H (host principal, release desktop, mock-sender 1080p30 fixture pattern1080, vcam-probe --pipe)'
    logical_cores = $cores; os = [Environment]::OSVersion.VersionString; desktop_exe_utc = $report.desktopExeUtc
    consumer = 'vcam-probe --pipe (camera virtual nao usada)'; level = 'pipe' }
$base = [ordered]@{ schema = 'F4T11-v1'; started_utc = $startUtc.ToString('o'); ended_utc = $endUtc.ToString('o')
    elapsed_s = [int]$clock.Elapsed.TotalSeconds; warmup_s = $WarmupSeconds; steady_s = $SteadySeconds
    harness_failure = $failure; harness_detail = $detail; probe_exit = $(if ($probeRes) { $probeRes.exit } else { $null })
    mock_exit = $report.mockExit; cleanup_confirmed = $report.cleanupConfirmed; leftover_processes = $report.leftoverProcesses
    environment = $envInfo }
function Verdict($ok) { if ($failure -ne 'NONE' -or !$snap -or !$report.cleanupConfirmed) { 'INCOMPLETE' } elseif ($ok) { 'PASS' } else { 'FAIL' } }
$p95 = if ($snap -and $snap.reception_to_write) { [double]$snap.reception_to_write.p95 } else { $null }
$delta = if ($steady -and $baseline) { [Math]::Round($steady.mean_pct_one_core - $baseline.mean_pct_one_core, 2) } else { $null }
$latency = [ordered]@{ definition = 'reception (Instant no decoder/preview) -> fim do WriteFile no pipe; nao inclui leitura pelo consumidor; relogio monotonico; populacao = quadros escritos com consumidor conectado apos reset'
    samples = $snap.samples; p50_us = $snap.reception_to_write.p50; p95_us = $snap.reception_to_write.p95; max_us = $snap.reception_to_write_max_us
    origin_reception_frames = $snap.origin_reception_frames; origin_compose_frames = $snap.origin_compose_frames }
$it = [ordered]@{ id = 'IT-4.07'; threshold = 'p95 <= 30000 us'; status = (Verdict ($null -ne $p95 -and $p95 -le 30000)) } + $base + [ordered]@{ result = $latency
    note = 'Mede o trecho recepcao->escrita no pipe do desktop; nao inclui decode antes da recepcao nem a camera/Frame Server.' }
$pt02 = [ordered]@{ id = 'PT-4.02'; threshold = 'custo vcam <= 5% de um nucleo (1080p30)'; status = (Verdict ($null -ne $delta -and $delta -le 5)) } + $base + [ordered]@{
    result = [ordered]@{ baseline_no_consumer = $baseline; with_consumer = $steady; vcam_path_cost_delta_pct_one_core = $delta
        desktop_total_with_consumer_le_5 = ($steady.mean_pct_one_core -le 5) }
    caveat = 'CPU = TotalProcessorTime do processo desktop (sem filhos WebView2). Inclui decode software+compose+preview, nao so o caminho vcam; o custo vcam e o delta com/sem consumidor na mesma cadeia. Ambiente H (host nao dedicado): comparabilidade limitada.' }
$pt05 = [ordered]@{ id = 'PT-4.05'; threshold = 'zero quadros descartados em regime (slot_overwrites + write_failures = 0)'
    status = (Verdict ($snap -and $snap.drops -eq 0 -and $snap.samples -ge 0.9 * 30 * $SteadySeconds)) } + $base + [ordered]@{
    result = [ordered]@{ drops = $snap.drops; slot_overwrites = $snap.slot_overwrites; write_failures = $snap.write_failures
        delivered_total = $snap.delivered_total; delivered_fps = $snap.delivered_fps; samples = $snap.samples
        probe_report_errors = $probeRes.report.errors; probe_frames = $probeRes.report.frames } }
foreach ($kv in @(@('it-4.07', $it), @('pt-4.02', $pt02), @('pt-4.05', $pt05))) {
    [IO.File]::WriteAllText((Join-Path $EvidenceDir "$($kv[0]).json"), ($kv[1] | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
}
Write-Output ("F4T11 IT-4.07={0} PT-4.02={1} PT-4.05={2} failure={3} p95_us={4} delta_cpu={5} drops={6} elapsed={7}s" -f $it.status, $pt02.status, $pt05.status, $failure, $p95, $delta, $snap.drops, [int]$clock.Elapsed.TotalSeconds)
if ($failure -ne 'NONE') { exit 2 }
exit 0
