param(
    [Parameter(Mandatory = $true)][string]$ProcessName,
    [int]$Minutes = 30,
    [string]$Out = "soak.csv",
    [int]$WarmupMinutes = 1,
    [ValidateScript({ [double]::IsFinite([double]$_) -and [double]$_ -ge 0 })]
    [double]$MaxWorkingSetGrowthMb = 5,
    [int]$ProcessId = 0,
    [string]$ExpectedProcessPath = "",
    [string]$ExpectedProcessStartUtc = "",
    [string]$MetricsOut = ""
)
$ErrorActionPreference = 'Stop'
[System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::InvariantCulture

function Get-SoakProcess {
    if ($ProcessId -gt 0) {
        $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if (-not $process) { throw "processo alvo $ProcessId encerrou durante o soak" }
        $startUtc = $process.StartTime.ToUniversalTime().ToString('o')
        if ($process.ProcessName -ne $ProcessName -or $process.Path -ne $ExpectedProcessPath -or $startUtc -cne $ExpectedProcessStartUtc) {
            throw "identidade do processo alvo mudou durante o soak"
        }
        return $process
    }
    return Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Select-Object -First 1
}
function Write-AtomicJson([string]$Path, $Value) {
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes(($Value | ConvertTo-Json -Depth 8))
    $f = [IO.File]::Open($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $f.Write($bytes, 0, $bytes.Length); $f.Flush($true) } finally { $f.Dispose() }
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, $null) } else { [IO.File]::Move($tmp, $Path) }
}

if ($Minutes -le 0 -or $WarmupMinutes -lt 0) { throw "duracao invalida" }
if ($ProcessId -lt 0) { throw "ProcessId deve ser positivo ou zero" }
if ($ProcessId -gt 0 -and ([string]::IsNullOrWhiteSpace($ExpectedProcessPath) -or [string]::IsNullOrWhiteSpace($ExpectedProcessStartUtc))) {
    throw "ProcessId requer caminho e horário UTC esperados"
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$duration = [double]$Minutes * 60
$warmup = [double]$WarmupMinutes * 60
$firstUtc = [DateTime]::UtcNow
"t,cpu_pct,ws_mb,handles,threads" | Set-Content $Out
$prev = $null; $first = $null; $last = $null
$maxWs = 0.0; $maxHandles = 0; $maxCpu = 0.0; $count = 0; $maxGap = 0.0
$lastElapsed = $null
$firstSampleElapsed = $null; $lastSampleElapsed = $null
$firstSampleUtc = $null; $lastSampleUtc = $null
$nextSample = 0.0
while ($clock.Elapsed.TotalSeconds -lt $duration) {
    $wait = $nextSample - $clock.Elapsed.TotalSeconds
    if ($wait -gt 0) { Start-Sleep -Milliseconds ([int][math]::Max(1, [math]::Ceiling($wait * 1000))) }
    $scheduledElapsed = $clock.Elapsed.TotalSeconds
    if ($scheduledElapsed -ge $duration) { break }
    $p = Get-SoakProcess
    if (-not $p) {
        if ($ProcessId -gt 0) { throw "processo alvo $ProcessId ausente" }
        Write-Warning "processo $ProcessName nao encontrado"
        $nextSample = $scheduledElapsed + 10
        continue
    }
    $ws = $p.WorkingSet64 / 1MB; $handles = $p.HandleCount; $threads = $p.Threads.Count
    # Timestamp the sample only after all process properties have been collected.
    $elapsed = $clock.Elapsed.TotalSeconds
    if ($elapsed -ge $duration) { break }
    $now = [DateTime]::UtcNow
    if ($null -ne $lastElapsed) { $gap = $elapsed - $lastElapsed; if ($gap -gt $maxGap) { $maxGap = $gap } }
    if ($null -ne $prev) {
        $cpu = (($p.TotalProcessorTime - $prev.cpu).TotalSeconds / ($elapsed - $prev.elapsed)) / [Environment]::ProcessorCount * 100
    } else { $cpu = 0 }
    $prev = @{ cpu = $p.TotalProcessorTime; elapsed = $elapsed }
    $lastElapsed = $elapsed
    "{0:o},{1:N1},{2:N1},{3},{4}" -f $now, $cpu, $ws, $handles, $threads | Add-Content $Out
    if ($null -eq $firstSampleElapsed) { $firstSampleElapsed = $elapsed; $firstSampleUtc = $now }
    $lastSampleElapsed = $elapsed; $lastSampleUtc = $now
    $count++
    if ($elapsed -ge $warmup) {
        if (-not $first) { $first = @{ ws = $ws; handles = $handles } }
        $last = @{ ws = $ws; handles = $handles }
        if ($ws -gt $maxWs) { $maxWs = $ws }; if ($handles -gt $maxHandles) { $maxHandles = $handles }; if ($cpu -gt $maxCpu) { $maxCpu = $cpu }
    }
    # Schedule from actual sample time: no burst/catch-up after a delayed sample.
    $nextSample = $elapsed + 10
}
if (-not $first) { Write-Warning "nenhuma amostra apos o aquecimento ($WarmupMinutes min)"; exit 1 }
$wsGrowth = $last.ws - $first.ws
$handleGrowth = 0.0
if ($first.handles -gt 0) { $handleGrowth = ($last.handles - $first.handles) / $first.handles * 100 }
$failed = ($wsGrowth -gt $MaxWorkingSetGrowthMb) -or ([math]::Abs($handleGrowth) -gt 5)
$exitCode = if ($failed) { 1 } else { 0 }
Write-Host ("resumo do soak ({0} min, aquecimento {1} min)" -f $Minutes, $WarmupMinutes)
Write-Host ("  ws_mb: inicio {0:N1} fim {1:N1} maximo {2:N1} crescimento {3:N1} MB" -f $first.ws, $last.ws, $maxWs, $wsGrowth)
Write-Host ("  handles: inicio {0} fim {1} maximo {2} crescimento {3:N1}%" -f $first.handles, $last.handles, $maxHandles, $handleGrowth)
Write-Host ("  cpu_pct: maximo {0:N1}% (media do processo / nucleos)" -f $maxCpu)
Write-Host ("  csv: {0}" -f $Out)
if ($MetricsOut) {
    Write-AtomicJson $MetricsOut ([ordered]@{
        elapsedSeconds = $clock.Elapsed.TotalSeconds; sampleCount = $count; maxMonotonicGapSeconds = $maxGap
        firstSampleElapsedSeconds = $firstSampleElapsed; lastSampleElapsedSeconds = $lastSampleElapsed
        sampleSpanSeconds = ($lastSampleElapsed - $firstSampleElapsed)
        firstSampleUtc = $firstSampleUtc.ToString('o'); lastSampleUtc = $lastSampleUtc.ToString('o')
        firstUtc = $firstUtc.ToString('o'); lastUtc = [DateTime]::UtcNow.ToString('o')
        exitCode = $exitCode; metrics = @{ wsGrowthMb = $wsGrowth; handleGrowthPercent = $handleGrowth; maxWorkingSetMb = $maxWs; maxHandles = $maxHandles; maxCpuPercent = $maxCpu }
    })
}
exit $exitCode
