$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$temp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
$shim = Join-Path $temp 'shim'
$savedPath = $env:PATH
$pwsh = (Get-Command pwsh -ErrorAction Stop).Source
$job = $null
$waiter = $null
$owned = [Collections.Generic.List[Diagnostics.Process]]::new()
$runtimeStreams = @{}
$runtimeDiagnosticPath = Join-Path $temp 'runtime.json'
$gatePath = Join-Path $temp 'gate'
$gateReserved = $false
$failureCode = $null
$cleanupFailureCode = $null
$Repo = $temp
$metrics = $null
$ok = $false
$processDead = $true
$ownedDead = $true
$jobEmpty = $true
$gateClean = $false
$cleanupVerified = $false
$terminationSucceeded = $true
$drainsComplete = $true
$residualPath = $null
$safeReportStatus = 'missing'
$safePhase = 'missing'
$safePnpmResolved = $false
$safeCommandExitCode = $null
$safeExceptionType = 'missing'
$safeMetricsExitCode = $null

try {
    [void][IO.Directory]::CreateDirectory($shim)
    [IO.File]::WriteAllText((Join-Path $shim 'pnpm.cmd'), "@exit /b 37`r`n",
        [Text.Encoding]::ASCII)
    $system32 = [Environment]::GetFolderPath('System')
    if (-not $system32) { $system32 = Join-Path $env:WINDIR 'System32' }
    $env:PATH = "$shim;$system32"

    Add-Type -Path (Join-Path $PSScriptRoot 'F3T10OwnedJob.cs')
    $job = [F3T10OwnedJob]::CreateKillOnClose()
    . (Join-Path $PSScriptRoot 'F3T10AT306.Helpers.ps1')
    . (Join-Path $PSScriptRoot 'F3T10AT306.Startup.ps1')

    $waiter = Start-RuntimeWaiter $pwsh
    if ($waiter.StartInfo.ArgumentList.Count -ne 3 -or
        $waiter.StartInfo.ArgumentList[0] -cne '-NoProfile' -or
        $waiter.StartInfo.ArgumentList[1] -cne '-Command' -or
        [string]::IsNullOrWhiteSpace([string]$waiter.StartInfo.ArgumentList[2])) {
        throw 'VERIFY_ARGUMENT_FORWARDING'
    }
    if (-not $job.IsProcessInJob($waiter) -or
        [int]$job.ActiveProcessCount -ne 1 -or $waiter.HasExited) {
        throw 'VERIFY_MEMBERSHIP'
    }
    if (-not $waiter.WaitForExit(20000) -or -not $waiter.HasExited) {
        throw 'VERIFY_WAITER_TIMEOUT'
    }
    $metrics = Get-RuntimeStartupMetrics $waiter
    $report = $metrics.diagnosticReport
    $safeReportStatus = if ($metrics.diagnosticReportStatus -in @('valid', 'invalid', 'missing', 'incomplete')) {
        [string]$metrics.diagnosticReportStatus
    } else { 'incomplete' }
    $safePhase = if ($null -eq $report -or $null -eq $report.phase) { 'missing' }
        elseif ($report.phase -ceq 'tauri-dev-returned') { 'tauri-dev-returned' }
        else { 'other' }
    $safePnpmResolved = $null -ne $report -and $report.pnpmResolved -eq $true
    if ($null -ne $report -and $report.commandExitCode -is [int]) {
        $safeCommandExitCode = [int]$report.commandExitCode
    } elseif ($null -ne $report -and $report.commandExitCode -is [long]) {
        $safeCommandExitCode = [long]$report.commandExitCode
    }
    $candidateExceptionType = if ($null -ne $report) { $report.exceptionType } else { $null }
    if ($null -eq $candidateExceptionType) { $safeExceptionType = 'missing' }
    elseif ($candidateExceptionType -is [string] -and $candidateExceptionType.Length -le 128 -and
        $candidateExceptionType -match '^[A-Za-z_][A-Za-z0-9_.+`]*$') {
        $safeExceptionType = $candidateExceptionType
    } else { $safeExceptionType = 'invalid' }
    if ($metrics.exitCode -is [int]) { $safeMetricsExitCode = [int]$metrics.exitCode }
    elseif ($metrics.exitCode -is [long]) { $safeMetricsExitCode = [long]$metrics.exitCode }

    if ($safeReportStatus -ne 'valid' -or -not $metrics.diagnosticReportValid) { throw 'VERIFY_REPORT_STATUS' }
    if ($safePhase -ne 'tauri-dev-returned') { throw 'VERIFY_PHASE' }
    if (-not $safePnpmResolved) { throw 'VERIFY_PNPM_FLAG' }
    if ($safeCommandExitCode -ne 37) { throw 'VERIFY_COMMAND_EXIT' }
    if ($safeExceptionType -ne 'missing') { throw 'VERIFY_EXCEPTION' }
    if ($safeMetricsExitCode -ne 37) { throw 'VERIFY_PROCESS_EXIT' }
    $drainsComplete = $metrics.stdoutDrainState -eq 'complete' -and
        $metrics.stderrDrainState -eq 'complete'
    if (-not $drainsComplete) { throw 'VERIFY_STREAM_DRAIN' }
    if ([int]$job.ActiveProcessCount -ne 0) { throw 'VERIFY_JOB_NOT_EMPTY' }
    $ok = $true
} catch {
    if ($_.Exception.Message -match '^VERIFY_[A-Z_]+$') {
        $failureCode = $_.Exception.Message
    } else { $failureCode = 'VERIFY_RUNTIME_FAILURE' }
} finally {
    $env:PATH = $savedPath
    $waiterProcessId = $null
    $waiterStatusCaptured = $false
    if ($waiter) {
        try { $waiterProcessId = $waiter.Id }
        catch { $processDead = $false }
    }
    if ($job) {
        try {
            if ([int]$job.ActiveProcessCount -gt 0) {
                $terminationSucceeded = [bool]$job.TerminateAndWait(5000)
            }
        } catch {
            $terminationSucceeded = $false
            $cleanupFailureCode = 'CLEANUP_JOB_TERMINATE'
        }
    }
    foreach ($proc in $owned) {
        if ($proc) {
            try {
                if (-not $proc.HasExited) {
                    $proc.Kill()
                    if (-not $proc.WaitForExit(5000)) { $ownedDead = $false }
                }
                if (-not $proc.HasExited) { $ownedDead = $false }
            } catch { $ownedDead = $false }
            if ($null -ne $waiterProcessId -and $proc.Id -eq $waiterProcessId) {
                try {
                    $processDead = $proc.HasExited
                    $waiterStatusCaptured = $true
                } catch { $processDead = $false; $waiterStatusCaptured = $true }
            }
            try {
                $streams = $runtimeStreams[$proc.Id]
                if ($streams) {
                    $stdoutDone = $streams.stdout.Wait(5000)
                    $stderrDone = $streams.stderr.Wait(5000)
                    if ($streams.stdout.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion -or
                        $streams.stderr.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion -or
                        -not $stdoutDone -or -not $stderrDone) {
                        $drainsComplete = $false
                    }
                }
            } catch { $drainsComplete = $false }
            try { $proc.Dispose() } catch {}
        }
    }
    if ($waiter -and -not $waiterStatusCaptured) { $processDead = $false }
    if ($job) {
        try { $jobEmpty = [int]$job.ActiveProcessCount -eq 0 }
        catch { $jobEmpty = $false }
        try { $job.Dispose() } catch { $jobEmpty = $false }
    }
    if ($processDead -and $ownedDead -and $jobEmpty) {
        try {
            if ([IO.File]::Exists($gatePath)) {
                [IO.File]::Delete($gatePath)
            }
            $gateReserved = $false
            $gateClean = -not $gateReserved -and -not [IO.File]::Exists($gatePath)
            if (-not $gateClean) { $cleanupFailureCode = 'CLEANUP_GATE' }
        } catch {
            $gateClean = $false
            $cleanupFailureCode = 'CLEANUP_GATE'
        }
    }
    $cleanupVerified = $processDead -and $ownedDead -and $jobEmpty -and
        $terminationSucceeded -and $drainsComplete -and $gateClean -and
        -not [IO.File]::Exists($gatePath)
    if (-not $processDead -or -not $ownedDead -or -not $jobEmpty -or
        -not $terminationSucceeded -or -not $drainsComplete -or -not $gateClean) {
        $ok = $false
        if (-not $cleanupFailureCode) {
            $cleanupFailureCode = if (-not $gateClean) { 'CLEANUP_GATE' } else { 'CLEANUP_INCOMPLETE' }
        }
    }
    if ($cleanupVerified) {
        try {
            if ([IO.Directory]::Exists($temp)) {
                [IO.Directory]::Delete($temp, $true)
            }
        } catch { $ok = $false; $cleanupFailureCode = 'CLEANUP_TEMP_REMOVE'; $residualPath = $temp }
    } else { $residualPath = $temp }
}

if ($ok) {
    Write-Output "RESULT stage=complete type=runtime-waiter primaryCode=none cleanupCode=none reportStatus=$safeReportStatus phase=$safePhase pnpmResolved=$safePnpmResolved commandExitCode=$safeCommandExitCode exceptionType=$safeExceptionType metricsExitCode=$safeMetricsExitCode"
}
else {
    $kind = if ($cleanupFailureCode) { $cleanupFailureCode } elseif ($failureCode) {
        $failureCode
    } else { 'VERIFY_FAILED' }
    Write-Output "RESULT stage=failed type=$kind primaryCode=$failureCode cleanupCode=$cleanupFailureCode reportStatus=$safeReportStatus phase=$safePhase pnpmResolved=$safePnpmResolved commandExitCode=$safeCommandExitCode exceptionType=$safeExceptionType metricsExitCode=$safeMetricsExitCode"
    exit 1
}
