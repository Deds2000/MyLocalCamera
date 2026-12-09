#Requires -Version 7
<#
F4-T11: IT-4.07 (latencia), PT-4.02 (CPU), PT-4.05 (zero drops) no ambiente H, nivel pipe.
Cadeia real: desktop release + mock-sender + vcam-probe --pipe (consumidor; sem camera virtual).
Fases (um unico desktop): A1 baseline 60 s sem consumidor -> B1 (probe + aquecimento 10 s, reset de
metricas, 60 s de regime, leitura de vcam_metrics via CDP) -> A2 -> B2. CPU amostrada a 250 ms.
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
$failure = 'NONE'; $detail = $null; $runsA = @(); $runsB = @(); $snaps = @(); $probes = @()

# Amostra CPU (% de um nucleo) a 1 Hz por $Sec segundos, com prazo absoluto.
function Sample-Cpu([int]$Sec) {
    $s = [Collections.Generic.List[double]]::new()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Get-Process -Id $desktop.Id
    $prev = $p.TotalProcessorTime.TotalSeconds; $prevT = $sw.Elapsed.TotalSeconds
    $startCpu = $prev; $next = 0.25
    while ($sw.Elapsed.TotalSeconds -lt $Sec) {
        $wait = $next - $sw.Elapsed.TotalSeconds
        if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) }
        $next += 0.25
        $p.Refresh(); $cur = $p.TotalProcessorTime.TotalSeconds; $t = $sw.Elapsed.TotalSeconds
        if ($t -gt $prevT) { $s.Add(100.0 * ($cur - $prev) / ($t - $prevT)) }
        $prev = $cur; $prevT = $t
    }
    $a = $s.ToArray(); $sorted = $a | Sort-Object
    [ordered]@{ seconds = [Math]::Round($prevT, 2); samples = $a.Count
        interval_ms = 250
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
    Stage 'warmup'; Start-Sleep -Seconds $WarmupSeconds
    $runsA = @(); $runsB = @(); $snaps = @(); $probes = @()
    for ($k = 1; $k -le 2; $k++) {
        Stage "A$k-baseline"; $r = Sample-Cpu $SteadySeconds; $r.vcam_consumers = 0; $runsA += , $r
        Stage "B$k-probe-start"
        $frames = 30 * ($WarmupSeconds + $SteadySeconds + 15)
        $h = Start-ProbeAsync $frames ($WarmupSeconds + $SteadySeconds + 40)
        Start-Sleep -Seconds $WarmupSeconds
        if ($h.proc.HasExited) { throw 'PROBE_EXITED_EARLY' }
        [void](Invoke-Vcam 'vcam_metrics_reset')
        Stage "B$k-steady"; $r = Sample-Cpu $SteadySeconds
        $snaps += , (Invoke-Vcam 'vcam_metrics' ',{windowMs: 120000}')
        $r.probe_alive_at_end = !$h.proc.HasExited; $runsB += , $r
        [void]$h.proc.WaitForExit(60000)
        if (!$h.proc.HasExited) { try { $h.proc.Kill($true) } catch { } }
        $probes += , (Get-AsyncResult $h)
        Start-Sleep -Seconds 3
    }
} catch {
    $m = [string]$_.Exception.Message
    $failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'HARNESS_ERROR' }
    $detail = Sanitize ("{0} | stage={1} | line={2}" -f $m, $script:stage, $_.InvocationInfo.ScriptLineNumber)
} finally { Stop-Chain }

$endUtc = [DateTime]::UtcNow
$complete = ($failure -eq 'NONE' -and $snaps.Count -eq 2 -and $runsA.Count -eq 2 -and $runsB.Count -eq 2)
function Mean($v) { ($v | Measure-Object -Average).Average }
function Rnd($v, $n = 2) { if ($null -eq $v) { $null } else { [Math]::Round([double]$v, $n) } }
$envInfo = [ordered]@{ environment = 'H (host principal, release desktop, mock-sender 1080p30 fixture pattern1080, vcam-probe --pipe)'
    logical_cores = $cores; os = [Environment]::OSVersion.VersionString; desktop_exe_utc = $report.desktopExeUtc
    consumer = 'vcam-probe --pipe (camera virtual nao usada)'; level = 'pipe' }
$base = [ordered]@{ schema = 'F4T11-v2'; started_utc = $startUtc.ToString('o'); ended_utc = $endUtc.ToString('o')
    elapsed_s = [int]$clock.Elapsed.TotalSeconds; warmup_s = $WarmupSeconds; steady_s = $SteadySeconds; cpu_sample_interval_ms = 250
    design = 'A1(baseline) B1(com consumidor) A2 B2, mesma cadeia, 60 s cada'
    harness_failure = $failure; harness_detail = $detail; probe_exits = @($probes | ForEach-Object exit)
    mock_exit = $report.mockExit; cleanup_confirmed = $report.cleanupConfirmed; leftover_processes = $report.leftoverProcesses
    environment = $envInfo }
function Verdict($ok) { if (!$complete -or !$report.cleanupConfirmed) { 'INCOMPLETE' } elseif ($ok) { 'PASS' } else { 'FAIL' } }
$perRun = @(); $p95max = $null; $dp95max = $null; $dropsTot = $null; $minSamples = $null
if ($complete) {
    $i = 0
    foreach ($sn in $snaps) {
        $i++
        $perRun += [ordered]@{ run = "B$i"; samples = $sn.samples; delivered_fps = Rnd $sn.delivered_fps 3
            reception_to_write_us = [ordered]@{ p50 = $sn.reception_to_write.p50; p95 = $sn.reception_to_write.p95; max = $sn.reception_to_write_max_us }
            decoded_to_write_us = [ordered]@{ p50 = $sn.decoded_to_write.p50; p95 = $sn.decoded_to_write.p95; max = $sn.decoded_to_write_max_us; samples = $sn.decoded_samples }
            origin_reception_frames = $sn.origin_reception_frames; origin_compose_frames = $sn.origin_compose_frames
            drops = $sn.drops; slot_overwrites = $sn.slot_overwrites; write_failures = $sn.write_failures }
    }
    $p95max = ($snaps | ForEach-Object { $_.reception_to_write.p95 } | Measure-Object -Maximum).Maximum
    $dp95max = ($snaps | ForEach-Object { $_.decoded_to_write.p95 } | Measure-Object -Maximum).Maximum
    $dropsTot = ($snaps | Measure-Object drops -Sum).Sum
    $minSamples = ($snaps | Measure-Object samples -Minimum).Minimum
}
$aM = @($runsA | ForEach-Object mean_pct_one_core); $bM = @($runsB | ForEach-Object mean_pct_one_core)
$delta = $null; $cpuRes = $null
if ($complete) {
    $delta = Rnd ((Mean $bM) - (Mean $aM))
    $cpuRes = [ordered]@{ baseline_runs = $runsA; with_consumer_runs = $runsB
        baseline_mean_pct = Rnd (Mean $aM); with_consumer_mean_pct = Rnd (Mean $bM)
        vcam_path_cost_delta_mean_pct_one_core = $delta
        paired_deltas_pct = @((Rnd ($bM[0] - $aM[0])), (Rnd ($bM[1] - $aM[1])))
        noise_baseline_AA_diff_pct = Rnd ([Math]::Abs($aM[0] - $aM[1])); noise_consumer_BB_diff_pct = Rnd ([Math]::Abs($bM[0] - $bM[1]))
        delta_spread_min_max_pct = @((Rnd ([Math]::Min($bM[0] - $aM[0], $bM[1] - $aM[1]))), (Rnd ([Math]::Max($bM[0] - $aM[0], $bM[1] - $aM[1])))) }
}
$latency = [ordered]@{ definition = 'reception (Instant no decoder/preview) -> fim do WriteFile no pipe; nao inclui leitura pelo consumidor; relogio monotonico; populacao = quadros escritos com consumidor conectado apos reset. decoded_to_write: a partir do fim da decodificacao (isola o trecho vcam da latencia herdada da F3)'
    official_metric = 'reception_to_write'; worst_p95_reception_to_write_us = $p95max; worst_p95_decoded_to_write_us = $dp95max; runs = $perRun }
$it = [ordered]@{ id = 'IT-4.07'; threshold = 'p95 reception_to_write <= 30000 us (nas duas execucoes B)'; status = (Verdict ($null -ne $p95max -and $p95max -le 30000)) } + $base + [ordered]@{ result = $latency
    note = 'Metrica oficial: reception_to_write. decoded_to_write e informativa (nao tem limiar no cartao).' }
$pt02 = [ordered]@{ id = 'PT-4.02'; threshold = 'custo vcam <= 5% de um nucleo (1080p30)'; status = (Verdict ($null -ne $delta -and $delta -le 5)) } + $base + [ordered]@{
    result = $cpuRes
    caveat = 'CPU = TotalProcessorTime do processo desktop (sem filhos WebView2). Inclui decode software+compose+preview, nao so o caminho vcam; o custo vcam e o delta com/sem consumidor (media das duas rodadas). Ambiente H (host nao dedicado): ruido estimado por A-A e B-B.' }
$pt05 = [ordered]@{ id = 'PT-4.05'; threshold = 'zero quadros descartados em regime (slot_overwrites + write_failures = 0) nas duas execucoes B'
    status = (Verdict ($null -ne $dropsTot -and $dropsTot -eq 0 -and $minSamples -ge 0.9 * 30 * $SteadySeconds)) } + $base + [ordered]@{
    result = [ordered]@{ drops_total = $dropsTot; runs = $perRun; probe_reports = @($probes | ForEach-Object { [ordered]@{ exit = $_.exit; frames = $_.report.frames; errors = $_.report.errors } }) } }
foreach ($kv in @(@('it-4.07', $it), @('pt-4.02', $pt02), @('pt-4.05', $pt05))) {
    [IO.File]::WriteAllText((Join-Path $EvidenceDir "$($kv[0]).json"), ($kv[1] | ConvertTo-Json -Depth 9), [Text.UTF8Encoding]::new($false))
}
Write-Output ("F4T11 IT-4.07={0} PT-4.02={1} PT-4.05={2} failure={3} worst_p95_us={4} worst_dec_p95_us={5} delta_cpu={6} drops={7} elapsed={8}s" -f $it.status, $pt02.status, $pt05.status, $failure, $p95max, $dp95max, $delta, $dropsTot, [int]$clock.Elapsed.TotalSeconds)
if ($failure -ne 'NONE') { exit 2 }
exit 0
