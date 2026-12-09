#requires -Version 7
<#
Esqueleto de harness PT-4.02 / PT-4.05 (F4-T11). NÃO executar contra câmeras reais
sem a decisão da fase; só mede e grava: p50/p95, fps, drops, CPU, início/fim, exit code.

Uso: pwsh -NoProfile -File scripts/tests/fase-4-metrics.ps1 -Seconds 60 -OutJson out.json `
       [-Command <exe> -CommandArgs <args>] [-ProcessName localcamera-desktop] [-MetricsJson snap.json]
  -Command      comando limitado (prazo duro = Seconds + margem) por Invoke-LocalCameraBounded.ps1
  -ProcessName  processo do desktop cuja CPU é amostrada (1 s); % de UM núcleo
  -MetricsJson  JSON de VcamMetricsSnapshot (delivered_fps, reception_to_write p50/p95 em µs, drops)
  -WarmupSeconds  carga inicial excluída da CPU de regime (padrão 5)
Latência: recepção→escrita no pipe (reserva: compose; ver desktop/src-tauri/src/vcam/metrics.rs).
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 600)][int]$Seconds = 60,
    [Parameter(Mandatory)][string]$OutJson,
    [string]$Command,
    [string[]]$CommandArgs = @(),
    [string]$ProcessName = 'localcamera-desktop',
    [string]$MetricsJson,
    [ValidateRange(0, 60)][int]$WarmupSeconds = 5
)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$bounded = Join-Path $root 'docs\tests\evidence\fase-3\F3-T09\Invoke-LocalCameraBounded.ps1'
$startUtc = [DateTime]::UtcNow
$clock = [Diagnostics.Stopwatch]::StartNew()
$exitCode = 0
$status = 'ok'
$cpuSamples = [Collections.Generic.List[double]]::new()
$cores = [Environment]::ProcessorCount

# Alvo da CPU: o processo do desktop (sem argumento de aparelho/serial/IP no JSON).
function Get-TargetCpuSeconds {
    $p = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) { $p.TotalProcessorTime.TotalSeconds } else { $null }
}

$job = $null
$max = [Math]::Min(4200, $Seconds + 60)
if ($Command) {
    if (-not (Test-Path -LiteralPath $bounded)) { throw 'bounded_runner_missing' }
    $job = Start-ThreadJob -ScriptBlock {
        param($b, $c, $a, $m, $i)
        & pwsh -NoProfile -File $b -FilePath $c -ArgumentList $a -MaxSeconds $m -IdleSeconds $i
        $LASTEXITCODE
    } -ArgumentList $bounded, $Command, $CommandArgs, $max, ([Math]::Min(600, $max))
}

$prev = Get-TargetCpuSeconds
$prevT = $clock.Elapsed.TotalSeconds
while ($clock.Elapsed.TotalSeconds -lt $Seconds) {
    Start-Sleep -Seconds 1
    $cur = Get-TargetCpuSeconds
    $t = $clock.Elapsed.TotalSeconds
    if ($null -ne $cur -and $null -ne $prev -and $t -gt $prevT -and $t -ge $WarmupSeconds) {
        $cpuSamples.Add(100.0 * ($cur - $prev) / ($t - $prevT))   # % de um núcleo
    }
    ($prev, $prevT) = ($cur, $t)
    if ($job -and $job.State -ne 'Running') { break }
}
if ($job) {
    # Prazo duro: o runner limitado já encerra a árvore; aqui só colhe com limite finito.
    if (-not (Wait-Job $job -Timeout ($max + 30))) { Stop-Job $job; $status = 'interrupted' }
    $out = @(Receive-Job $job -ErrorAction SilentlyContinue)
    if ($out.Count -gt 0 -and $out[-1] -is [int]) { $exitCode = $out[-1] }
    Remove-Job $job -Force
}
if ($cpuSamples.Count -eq 0) { $status = if ($status -eq 'ok') { 'incomplete_no_cpu_samples' } else { $status } }

$m = $null
if ($MetricsJson -and (Test-Path -LiteralPath $MetricsJson)) { $m = Get-Content -Raw -LiteralPath $MetricsJson | ConvertFrom-Json }
if ($null -eq $m -and $status -eq 'ok') { $status = 'incomplete' }  # sem métricas não há aprovação
function Get-Percentile([double[]]$v, [int]$p) {
    if ($v.Count -eq 0) { return $null }
    $s = $v | Sort-Object
    $s[[Math]::Ceiling($p * $s.Count / 100) - 1]   # nearest-rank, igual ao Rust
}
$cpu = $cpuSamples.ToArray()
$result = [ordered]@{
    harness       = 'fase-4-metrics'
    status        = $status
    seconds_requested = $Seconds
    warmup_seconds    = $WarmupSeconds
    started_utc   = $startUtc.ToString('o')
    ended_utc     = [DateTime]::UtcNow.ToString('o')
    duration_s    = [Math]::Round($clock.Elapsed.TotalSeconds, 2)
    exit_code     = $exitCode
    latency_definition = 'reception_to_pipe_write_us (monotonic; fallback compose; delivery = WriteFile, not consumer read)'
    latency_p50_us = $m.reception_to_write.p50
    latency_p95_us = $m.reception_to_write.p95
    delivered_fps  = $m.delivered_fps
    drops          = $m.drops
    cpu_one_core_percent_avg = if ($cpu.Count) { [Math]::Round(($cpu | Measure-Object -Average).Average, 2) } else { $null }
    cpu_one_core_percent_p95 = Get-Percentile $cpu 95
    cpu_samples    = $cpu.Count
    logical_cores  = $cores
    note = 'CPU só é comparável no mesmo runner/configuração; caso contrário, inconclusivo.'
}
$result | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $OutJson -Encoding utf8
if ($status -ne 'ok') { exit 2 }
exit $exitCode
