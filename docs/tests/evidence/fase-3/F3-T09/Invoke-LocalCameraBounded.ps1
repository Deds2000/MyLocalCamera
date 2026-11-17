[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FilePath,
    [string[]]$ArgumentList = @(),
    [ValidateRange(1, 3600)][int]$MaxSeconds = 120,
    [ValidateRange(1, 600)][int]$IdleSeconds = 90,
    [string]$WorkingDirectory = 'D:\Repositorios\MyLocalCamera',
    [string]$Label = 'verification'
)
$ErrorActionPreference = 'Stop'
$run = Join-Path $env:LOCALAPPDATA (
    'Temp\opencode\localcamera-bounded\' + [guid]::NewGuid().ToString('N')
)
[void][IO.Directory]::CreateDirectory($run)
$psi = [Diagnostics.ProcessStartInfo]::new()
$psi.FileName = $FilePath
$psi.WorkingDirectory = $WorkingDirectory
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
foreach ($argument in $ArgumentList) { [void]$psi.ArgumentList.Add($argument) }
$child = [Diagnostics.Process]::new()
$child.StartInfo = $psi
$clock = [Diagnostics.Stopwatch]::new()
$idle = [Diagnostics.Stopwatch]::new()
$started = [DateTime]::UtcNow
$exitCode = 125
$childExitCode = $null
$timedOut = $false
$cleanupVerified = $false
$childPid = $null
$reason = $null
$outLog = [IO.StreamWriter]::new((Join-Path $run 'stdout.log'))
$errLog = [IO.StreamWriter]::new((Join-Path $run 'stderr.log'))
$outLog.AutoFlush = $true
$errLog.AutoFlush = $true
try {
    [void]$child.Start()
    $childPid = $child.Id
    $clock.Start()
    $idle.Start()
    Write-Output "$Label started: pid=$childPid hard=${MaxSeconds}s idle=${IdleSeconds}s"
    $outRead = $child.StandardOutput.ReadLineAsync()
    $errRead = $child.StandardError.ReadLineAsync()
    while ($true) {
        $lines = 0
        while ($outRead -and $outRead.IsCompleted -and $lines++ -lt 128) {
            $line = $outRead.GetAwaiter().GetResult()
            if ($null -eq $line) { $outRead = $null; break }
            $outLog.WriteLine($line)
            Write-Output $line
            $idle.Restart()
            $outRead = $child.StandardOutput.ReadLineAsync()
        }
        $lines = 0
        while ($errRead -and $errRead.IsCompleted -and $lines++ -lt 128) {
            $line = $errRead.GetAwaiter().GetResult()
            if ($null -eq $line) { $errRead = $null; break }
            $errLog.WriteLine($line)
            Write-Output $line
            $idle.Restart()
            $errRead = $child.StandardError.ReadLineAsync()
        }
        if ($child.HasExited -and !$outRead -and !$errRead) {
            $childExitCode = $child.ExitCode
            $exitCode = $childExitCode
            $cleanupVerified = $true
            break
        }
        if ($clock.Elapsed.TotalSeconds -ge $MaxSeconds -or
            $idle.Elapsed.TotalSeconds -ge $IdleSeconds) {
            $timedOut = $true
            $exitCode = 124
            $reason = if ($clock.Elapsed.TotalSeconds -ge $MaxSeconds) {
                'hard_deadline'
            } else { 'no_output_deadline' }
            if (!$child.HasExited) { $child.Kill($true) }
            $cleanupVerified = $child.WaitForExit(5000)
            break
        }
        # The watchdog owns this bounded wait; the manager never polls the job.
        [void]$child.WaitForExit(50)
    }
} catch {
    $reason = $_.Exception.Message
    Write-Output "watchdog failure: $reason"
} finally {
    if ($childPid -and !$child.HasExited) {
        $child.Kill($true)
        $cleanupVerified = $child.WaitForExit(5000)
    }
    $summary = [ordered]@{
        label = $Label
        pid = $childPid
        startedUtc = $started.ToString('o')
        finishedUtc = [DateTime]::UtcNow.ToString('o')
        elapsedSeconds = [Math]::Round($clock.Elapsed.TotalSeconds, 3)
        hardDeadlineSeconds = $MaxSeconds
        idleDeadlineSeconds = $IdleSeconds
        timedOut = $timedOut
        reason = $reason
        childExitCode = $childExitCode
        exitCode = $exitCode
        cleanupVerified = $cleanupVerified
    }
    $summary | ConvertTo-Json | Set-Content -Encoding utf8 (Join-Path $run 'summary.json')
    Write-Output ($summary | ConvertTo-Json -Compress)
    Write-Output "logs=$run"
    $outLog.Dispose()
    $errLog.Dispose()
    $child.Dispose()
}
exit $exitCode
