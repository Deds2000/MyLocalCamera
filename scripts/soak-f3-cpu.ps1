param(
    [string]$ProcessName = "desktop",
    [int]$Seconds = 90,
    [int]$IntervalSeconds = 5,
    [string]$Out = "cpu-f3.csv"
)
$ErrorActionPreference = 'Stop'
# Cultura invariavel para o -f (N1): em pt-BR "8,5" quebra o CSV (viram 2 colunas).
[System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::InvariantCulture

if ($IntervalSeconds -lt 1) { throw "IntervalSeconds deve ser >= 1" }
if ($Seconds -lt $IntervalSeconds * 2) { throw "Seconds deve permitir ao menos 2 amostras" }

function Get-ProcessTreeSnapshot([int]$RootPid, [long]$RootCreationTicks) {
    $processes = @(Get-CimInstance -ClassName Win32_Process)
    $byPid = @{}
    $childrenByParent = @{}
    foreach ($process in $processes) {
        $pidValue = [int]$process.ProcessId
        $creationTicks = $process.CreationDate.ToUniversalTime().Ticks
        $entry = [pscustomobject]@{
            Pid = $pidValue
            ParentPid = [int]$process.ParentProcessId
            CreationTicks = [long]$creationTicks
            CpuTicks = ([decimal]$process.KernelModeTime + [decimal]$process.UserModeTime)
            WorkingSetBytes = [long]$process.WorkingSetSize
            Handles = [int]$process.HandleCount
        }
        $byPid[$pidValue] = $entry
        if (-not $childrenByParent.ContainsKey($entry.ParentPid)) {
            $childrenByParent[$entry.ParentPid] = [Collections.Generic.List[object]]::new()
        }
        $childrenByParent[$entry.ParentPid].Add($entry)
    }

    if (-not $byPid.ContainsKey($RootPid)) {
        return @{ RootPresent = $false; Processes = @() }
    }
    if ($byPid[$RootPid].CreationTicks -ne $RootCreationTicks) {
        return @{ RootPresent = $false; Processes = @() }
    }

    $selected = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[int]]::new()
    $pending = [Collections.Generic.Queue[int]]::new()
    [void]$seen.Add($RootPid)
    $pending.Enqueue($RootPid)
    while ($pending.Count -gt 0) {
        $parentPid = $pending.Dequeue()
        $parent = $byPid[$parentPid]
        $selected.Add($parent)
        if (-not $childrenByParent.ContainsKey($parentPid)) { continue }
        foreach ($child in $childrenByParent[$parentPid]) {
            # A recycled parent PID cannot claim a child created before it.
            if ($child.CreationTicks -lt $parent.CreationTicks) { continue }
            if ($seen.Add($child.Pid)) { $pending.Enqueue($child.Pid) }
        }
    }
    return @{ RootPresent = $true; Processes = @($selected) }
}

$root = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $root) { throw "processo $ProcessName nao encontrado" }
$rootPid = [int]$root.Id
$rootStartTicks = $root.StartTime.ToUniversalTime().Ticks
$initialSnapshot = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $rootPid"
if (-not $initialSnapshot) { throw "nao foi possivel identificar o processo raiz" }
$rootCreationTicks = $initialSnapshot.CreationDate.ToUniversalTime().Ticks
if ([Math]::Abs($rootCreationTicks - $rootStartTicks) -gt [TimeSpan]::FromSeconds(2).Ticks) {
    throw "identidade do processo raiz mudou durante o preflight"
}

$timer = [Diagnostics.Stopwatch]::StartNew()
$baseline = Get-ProcessTreeSnapshot $rootPid $rootCreationTicks
if (-not $baseline.RootPresent) { throw "processo raiz terminou durante o preflight" }
$previous = @{}
foreach ($process in $baseline.Processes) {
    $key = "$($process.Pid)|$($process.CreationTicks)"
    $previous[$key] = $process
}
$previousAt = $timer.Elapsed.TotalSeconds
$samplingEnd = $previousAt + $Seconds

"t,cpu_pct,ws_mb,handles" | Set-Content -LiteralPath $Out
$nextSample = [TimeSpan]::FromSeconds($previousAt + $IntervalSeconds)
$firstCpu = $null
$lastCpu = $null
$avgCpu = 0.0
$sampleCount = 0

while ($nextSample.TotalSeconds -le $samplingEnd) {
    $remaining = $nextSample - $timer.Elapsed
    if ($remaining -gt [TimeSpan]::Zero) { Start-Sleep -Milliseconds ([Math]::Max(1, [int]$remaining.TotalMilliseconds)) }

    $snapshot = Get-ProcessTreeSnapshot $rootPid $rootCreationTicks
    if (-not $snapshot.RootPresent) {
        Write-Warning "processo raiz $ProcessName terminou ou seu PID foi reutilizado"
        break
    }
    $currentAt = $timer.Elapsed.TotalSeconds
    $now = [DateTime]::UtcNow
    $cpuSeconds = 0.0
    $workingSet = 0L
    $handles = 0
    $current = @{}
    foreach ($process in $snapshot.Processes) {
        $key = "$($process.Pid)|$($process.CreationTicks)"
        $current[$key] = $process
        $workingSet += $process.WorkingSetBytes
        $handles += $process.Handles
        if ($previous.ContainsKey($key)) {
            $deltaTicks = $process.CpuTicks - $previous[$key].CpuTicks
            if ($deltaTicks -gt 0) { $cpuSeconds += [double]$deltaTicks / 10000000.0 }
        }
    }
    $elapsed = $currentAt - $previousAt
    if ($elapsed -le 0) { throw "intervalo monotonic invalido" }
    $cpu = $cpuSeconds / $elapsed / [Environment]::ProcessorCount * 100
    if ($cpu -lt 0) { $cpu = 0.0 }
    "{0:o},{1:N1},{2:N1},{3}" -f $now, $cpu, ($workingSet / 1MB), $handles |
        Add-Content -LiteralPath $Out

    if ($null -eq $firstCpu) { $firstCpu = $cpu }
    $lastCpu = $cpu
    $avgCpu += $cpu
    $sampleCount++
    $previous = $current
    $previousAt = $currentAt
    $nextSample += [TimeSpan]::FromSeconds($IntervalSeconds)
    while ($nextSample.TotalSeconds -le $timer.Elapsed.TotalSeconds) {
        $nextSample += [TimeSpan]::FromSeconds($IntervalSeconds)
    }
}

if ($sampleCount -lt 2) { Write-Warning "menos de 2 amostras validas; sem resumo" ; exit 1 }
$avgCpu /= $sampleCount
Write-Host ("resumo da amostragem de CPU ({0} s, intervalo {1} s, {2} amostras)" -f $Seconds, $IntervalSeconds, $sampleCount)
Write-Host ("  cpu_pct (arvore / nucleos): primeira {0:N1}  media {1:N1}  ultima {2:N1}" -f $firstCpu, $avgCpu, $lastCpu)
Write-Host ("  csv: {0}" -f $Out)
exit 0
