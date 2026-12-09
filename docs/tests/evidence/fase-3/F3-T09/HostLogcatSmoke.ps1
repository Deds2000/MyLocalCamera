[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Serial,
    [string]$Wrapper = (Join-Path $PSScriptRoot 'Invoke-LocalCameraBounded.ps1')
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Serial) -or $Serial -match '\s') { throw 'smoke_configuration_invalid' }
$boundedRoot = Join-Path $env:LOCALAPPDATA 'Temp\opencode\localcamera-bounded'
$block = Join-Path $boundedRoot 'monitor-incomplete.block'
$active = Join-Path $boundedRoot 'monitor-active.lock'
if ((Test-Path $block) -or (Test-Path $active)) { throw 'monitor_previous_incomplete_or_active' }
$adb = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source
$pwsh = (Get-Command pwsh.exe -CommandType Application -ErrorAction Stop).Source
if (-not ('LocalCamera.HostLogcatMonitor' -as [type])) {
    Add-Type -Path @(
        (Join-Path $PSScriptRoot 'HostLogcatMonitor.cs'),
        (Join-Path $PSScriptRoot 'HostLogcatMonitor.State.cs'),
        (Join-Path $PSScriptRoot 'HostLogcatMonitor.Records.cs'),
        (Join-Path $PSScriptRoot 'HostLogcatMonitor.Drains.cs')
    )
}
$adbArgs = @(
    '-s', $Serial, 'shell', '-T', 'am', 'instrument', '-w',
    '-e', 'class',
    'com.localcamera.app.AndroidErrorLogMonitorTest#emitsUniqueNonSecretBoundaryMarkerForHostSmoke',
    'com.localcamera.app.test/androidx.test.runner.AndroidJUnitRunner'
)
$payload = [ordered]@{ wrapper=$Wrapper; adb=$adb; serial=$Serial; args=$adbArgs } |
    ConvertTo-Json -Compress
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
$command = "`$p=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$encoded'))|ConvertFrom-Json; " +
    "& `$p.wrapper -FilePath `$p.adb -ArgumentList ([string[]]`$p.args) -MaxSeconds 90 " +
    "-IdleSeconds 30 -Label 'host-logcat-smoke' -MonitorSerial `$p.serial -MonitorHostLogcat"
$psi = [Diagnostics.ProcessStartInfo]::new()
$psi.FileName = $pwsh
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
foreach ($arg in @('-NoProfile','-Command',$command)) { [void]$psi.ArgumentList.Add($arg) }
$proc = [Diagnostics.Process]::new()
$proc.StartInfo = $psi
$stdout = $null
$stderr = $null
$summaryPath = $null
$incomplete = $false
$procStarted = $false
$started = [Diagnostics.Stopwatch]::StartNew()
try {
    if (-not $proc.Start()) { throw 'smoke_child_start_failed' }
    $procStarted = $true
    $stdout = [Threading.Tasks.Task[string]](
        [LocalCamera.HostLogcatMonitor]::DrainWrapperMetadataAsync($proc.StandardOutput.BaseStream)
    )
    $stderr = [Threading.Tasks.Task[long]](
        [LocalCamera.HostLogcatMonitor]::DrainDiscardAsync($proc.StandardError.BaseStream)
    )
    while (-not $proc.HasExited -and $started.Elapsed.TotalSeconds -lt 120) {
        if ($stdout.IsFaulted -or $stderr.IsFaulted) { throw 'smoke_output_limit' }
        [void]$proc.WaitForExit(50)
    }
    if (-not $proc.HasExited) {
        $incomplete = $true
        try { $proc.Kill($true) } catch { }
        [void]$proc.WaitForExit(5000)
        throw 'smoke_wrapper_timeout'
    }
    if (-not $stdout.Wait(5000) -or -not $stderr.Wait(5000) -or $stdout.IsFaulted -or $stderr.IsFaulted) {
        $incomplete = $true
        throw 'smoke_output_incomplete'
    }
    $runPath = $stdout.GetAwaiter().GetResult()
    if ($proc.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($runPath)) {
        $incomplete = $true
        throw 'smoke_execution_incomplete'
    }
    $summaryPath = Join-Path $runPath 'summary.json'
    if (-not (Test-Path -LiteralPath $summaryPath) -or
        (Get-Item -LiteralPath $summaryPath).Length -gt 8192) {
        $incomplete = $true
        throw 'smoke_evidence_missing_or_oversized'
    }
    $summary = Get-Content -LiteralPath $summaryPath -Raw | ConvertFrom-Json
    if ($summary.timedOut -or $summary.exitCode -ne 0 -or
        $summary.cleanupVerified -ne $true -or $summary.cleanupFailure -or
        -not $summary.monitor -or $summary.monitor.markerSeen -ne $true -or
        $summary.monitor.errorCount -ne 0 -or $summary.monitor.monitorHealthy -ne $true -or
        $summary.monitor.finished -ne $true -or $summary.monitor.cleanupAck -ne $true -or
        $summary.monitor.wrapperAck -ne $true) {
        $incomplete = $true
        throw 'smoke_monitor_criteria_incomplete'
    }
} catch {
    $incomplete = $true
    if ($procStarted -and !$proc.HasExited) {
        try { $proc.Kill($true) } catch { }
        try { [void]$proc.WaitForExit(5000) } catch { }
    }
} finally {
    foreach ($drain in @($stdout,$stderr)) {
        if ($drain -and -not $drain.IsCompleted) {
            try { [void]$drain.Wait(5000) } catch { }
            if (-not $drain.IsCompleted) { $incomplete = $true }
        }
    }
    if ($incomplete) {
        [void][IO.Directory]::CreateDirectory($boundedRoot)
        try { [IO.File]::WriteAllText($block, 'INCOMPLETE; inspect and recover before next ADB run', [Text.Encoding]::ASCII) } catch { }
    }
    $proc.Dispose()
}
if ($incomplete) { throw 'HOST_MONITOR_SMOKE_INCOMPLETE' }
Write-Output 'HOST_MONITOR_SMOKE_CLEANUP_ACKNOWLEDGED'
Write-Output 'Host stream marker/count/STOP/ACK smoke only; it does not approve the real-stream soak.'
