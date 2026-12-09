#Requires -Version 5.1
<#
.SYNOPSIS
  Coleta breve PDH da GPU no subprocesso isolado. PIDs são passados como CSV:
  pwsh -File Measure-F3T17Gpu.ps1 -ProcessIds 123,456 -MaxSamples 10
  A saída é apenas um objeto JSON compacto; nenhuma instância/PID é exposta.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ProcessIds,
    [ValidateRange(3, 15)][int]$MaxSamples = 10
)

$ErrorActionPreference = 'Stop'
$culture = [Globalization.CultureInfo]::InvariantCulture
[Threading.Thread]::CurrentThread.CurrentCulture = $culture
$watch = [Diagnostics.Stopwatch]::StartNew()
$requested = $MaxSamples
$withTarget = 0
$peak = $null
$failure = $null
$status = 'INCOMPLETE'

try {
    if ($ProcessIds -cnotmatch '\A[1-9][0-9]{0,9}(?:,[1-9][0-9]{0,9}){0,63}\z') {
        throw 'INVALID_PROCESS_IDS'
    }

    $set = $null
    foreach ($name in @('GPU Engine', '*GPU Engine*', '*Engine da GPU*')) {
        $set = Get-Counter -ListSet $name -ErrorAction SilentlyContinue
        if ($set) { break }
    }
    if (-not $set) { throw 'GPU_COUNTER_SET_UNAVAILABLE' }

    $utilNames = @('Utilization Percentage', 'Porcentagem de utilização',
                   'Porcentagem de uso', 'Uso')
    $paths = @($set.Paths)
    $counter = $paths | Where-Object {
        $utilNames -contains (($_ -split '\\')[-1])
    } | Select-Object -First 1
    if (-not $counter) { throw 'GPU_UTILIZATION_COUNTER_UNAVAILABLE' }

    $pidSet = @{}
    foreach ($id in $ProcessIds.Split(',')) { $pidSet[$id] = $true }
    $enginePeaks = @{}
    Get-Counter -Counter $counter -SampleInterval 1 -MaxSamples $requested `
        -WarningAction SilentlyContinue -ErrorAction SilentlyContinue | ForEach-Object {
            $engines = @{}
            foreach ($sample in $_.CounterSamples) {
                # PDH reports both VALID_DATA (0) and NEW_DATA (1) as usable.
                if ($sample.Status -notin 0,1 -or
                    $sample.InstanceName -notmatch '^pid_([0-9]+)_(.+)$' -or
                    -not $pidSet.ContainsKey($Matches[1])) { continue }
                $value = [double]$sample.CookedValue
                if ([double]::IsNaN($value) -or [double]::IsInfinity($value) -or $value -lt 0) { continue }
                $engineKey = $Matches[2]
                if (-not $engines.ContainsKey($engineKey)) { $engines[$engineKey] = 0.0 }
                $engines[$engineKey] += $value
            }
            if ($engines.Count -gt 0) {
                $withTarget++
                foreach ($key in $engines.Keys) {
                    if (-not $enginePeaks.ContainsKey($key) -or $engines[$key] -gt $enginePeaks[$key]) {
                        $enginePeaks[$key] = $engines[$key]
                    }
                }
            }
        }
    if ($withTarget -lt 3) { throw 'INSUFFICIENT_TARGET_COVERAGE' }
    $peak = [double](($enginePeaks.Values | Measure-Object -Maximum).Maximum)
    $status = 'COLLECTED'
} catch {
    $failure = $_.Exception.Message
    if ($failure -notin @('INVALID_PROCESS_IDS', 'GPU_COUNTER_SET_UNAVAILABLE',
            'GPU_UTILIZATION_COUNTER_UNAVAILABLE', 'INSUFFICIENT_TARGET_COVERAGE')) {
        $failure = 'PDH_COLLECTION_FAILED'
    }
} finally {
    $watch.Stop()
    [pscustomobject]@{
        status = $status
        failure = $failure
        samplesRequested = $requested
        samplesWithTarget = $withTarget
        peakPercent = $peak
        sampledMs = $watch.ElapsedMilliseconds
    } | ConvertTo-Json -Compress
}
if ($status -ne 'COLLECTED') { exit 1 }
exit 0
