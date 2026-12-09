function Start-RuntimeWaiter([string]$PowerShell) {
    if ([IO.File]::Exists($gatePath)) { $script:failureCode = 'GATE_COLLISION'; throw 'gate collision' }
    $stream = [IO.File]::Open($gatePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $stream.Dispose()
    $script:gateReserved = $true
    $reportLiteral = ConvertTo-PowerShellLiteral $script:runtimeDiagnosticPath
    $command = @'
$reportPath = __REPORT_PATH__
$tmpPath = $reportPath + '.tmp'
$phase = 'wrapper-start'
$pnpmResolved = $false
$commandExitCode = $null
$exceptionType = $null
function Write-RuntimeDiagnostic {
    $record = [ordered]@{ phase=$phase; pnpmResolved=$pnpmResolved
        commandExitCode=$commandExitCode; exceptionType=$exceptionType }
    $json = ConvertTo-Json -InputObject $record -Compress
    [IO.File]::WriteAllText($tmpPath, $json, [Text.UTF8Encoding]::new($false))
    [IO.File]::Move($tmpPath, $reportPath, $true)
}
try {
    Write-RuntimeDiagnostic
    while ([IO.File]::Exists(__GATE_PATH__)) { Start-Sleep -Milliseconds 50 }
    $pnpmCommand = Get-Command pnpm -ErrorAction Stop
    $pnpmResolved = $true
    $phase = 'pnpm-resolved'
    Write-RuntimeDiagnostic
    & pnpm --filter desktop tauri dev --release --no-watch
    $commandExitCode = [int]$LASTEXITCODE
    $phase = 'tauri-dev-returned'
    Write-RuntimeDiagnostic
    exit $commandExitCode
} catch {
    $phase = 'powershell-exception'
    $exceptionType = $_.Exception.GetType().Name
    try { Write-RuntimeDiagnostic } catch {
        foreach ($diagnosticFile in @($reportPath, $tmpPath)) {
            try {
                if ([IO.File]::Exists($diagnosticFile)) {
                    [IO.File]::Delete($diagnosticFile)
                }
            } catch {}
        }
    }
    exit 1
}
'@
    $command = $command.Replace('__REPORT_PATH__', $reportLiteral).Replace(
        '__GATE_PATH__', (ConvertTo-PowerShellLiteral $gatePath))
    $p = Start-Owned $PowerShell @('-NoProfile','-Command',$command) 'runtime' $false
    $script:waiter = $p
    $before = [int]$job.ActiveProcessCount
    $countMismatch = $false
    try {
        $job.AssignProcess($p)
        if (-not (Test-JobCountIncrement $before)) {
            $countMismatch = $true
            $script:failureCode = 'JOB_ACTIVE_COUNT_MISMATCH'
            throw 'runtime waiter did not increment owned job count'
        }
    }
    catch {
        if (-not $countMismatch) {
            $script:failureCode = 'JOB_ASSIGN_RUNTIME'
        }
        try { if (!$p.HasExited) { $p.Kill() } } catch {}
        $dead = $false
        try { $dead = $p.WaitForExit(5000) -and $p.HasExited } catch {}
        if ($dead) {
            try {
                Remove-Item -LiteralPath $gatePath -Force -ErrorAction Stop
                $script:gateReserved = $false
            } catch { $script:cleanupFailureCode = 'CLEANUP_GATE' }
        }
        else { $script:cleanupFailureCode = 'CLEANUP_WAITER_NOT_EXITED' }
        throw
    }
    if ($p.HasExited) {
        $script:failureCode = 'RUNTIME_WRAPPER_EXITED_BEFORE_RELEASE'
        try { if (!$p.HasExited) { $p.Kill() } } catch {}
        $dead = $false
        try { $dead = $p.WaitForExit(5000) -and $p.HasExited } catch {}
        if ($dead) {
            try {
                Remove-Item -LiteralPath $gatePath -Force -ErrorAction Stop
                $script:gateReserved = $false
            } catch { $script:cleanupFailureCode = 'CLEANUP_GATE' }
        } else { $script:cleanupFailureCode = 'CLEANUP_WAITER_NOT_EXITED' }
        throw 'runtime wrapper exited before gate release'
    }
    try { Remove-Item -LiteralPath $gatePath -Force -ErrorAction Stop }
    catch { $script:failureCode='GATE_RELEASE_FAILED'; throw 'runtime gate release failed' }
    $script:gateReserved = $false
    return $p
}
function Get-RuntimeStartupMetrics([Diagnostics.Process]$Process) {
    $streams = $script:runtimeStreams[$Process.Id]
    $stdoutComplete = $false; $stderrComplete = $false
    if ($streams) {
        try { [void]$streams.stdout.Wait(1000) } catch {}
        try { [void]$streams.stderr.Wait(1000) } catch {}
        $stdoutComplete = $streams.stdout.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion
        $stderrComplete = $streams.stderr.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion
    }
    $exited = $Process.HasExited
    $report = $null
    $reportValid = $false
    $reportStatus = 'missing'
    $reportPhases = @('wrapper-start','pnpm-resolved','tauri-dev-returned','powershell-exception')
    try {
        if ([IO.File]::Exists($script:runtimeDiagnosticPath)) {
            $candidate = Get-Content -LiteralPath $script:runtimeDiagnosticPath -Raw |
                ConvertFrom-Json -ErrorAction Stop
            $properties = @($candidate.PSObject.Properties.Name)
            $validExit = ($null -eq $candidate.commandExitCode) -or
                ($candidate.commandExitCode -is [int]) -or ($candidate.commandExitCode -is [long])
            $validException = ($null -eq $candidate.exceptionType) -or
                ($candidate.exceptionType -is [string] -and
                 $candidate.exceptionType.Length -le 128 -and
                 $candidate.exceptionType -match '^[A-Za-z_][A-Za-z0-9_.+`]*$')
            $phaseConsistent = switch ($candidate.phase) {
                'wrapper-start' {
                    ($candidate.pnpmResolved -eq $false) -and
                    ($null -eq $candidate.commandExitCode) -and
                    ($null -eq $candidate.exceptionType)
                }
                'pnpm-resolved' {
                    ($candidate.pnpmResolved -eq $true) -and
                    ($null -eq $candidate.commandExitCode) -and
                    ($null -eq $candidate.exceptionType)
                }
                'tauri-dev-returned' {
                    ($candidate.pnpmResolved -eq $true) -and
                    ($candidate.commandExitCode -is [int] -or
                     $candidate.commandExitCode -is [long]) -and
                    ($null -eq $candidate.exceptionType)
                }
                'powershell-exception' {
                    ($candidate.exceptionType -is [string]) -and
                    ($candidate.exceptionType.Length -gt 0) -and
                    ($candidate.exceptionType.Length -le 128) -and
                    ($candidate.exceptionType -match '^[A-Za-z_][A-Za-z0-9_.+`]*$') -and
                    ($candidate.pnpmResolved -is [bool]) -and
                    ($null -eq $candidate.commandExitCode)
                }
                default { $false }
            }
            $reportValid = ($properties.Count -eq 4 -and
                $candidate.phase -is [string] -and $candidate.phase -cin $reportPhases -and
                $candidate.pnpmResolved -is [bool] -and $validExit -and $validException -and
                $phaseConsistent)
            if ($reportValid) {
                $reportStatus = 'valid'
                $report = @{ phase=$candidate.phase; pnpmResolved=$candidate.pnpmResolved
                    commandExitCode=$candidate.commandExitCode; exceptionType=$candidate.exceptionType }
            } else { $reportStatus = 'invalid' }
            $candidate = $null
        } elseif ([IO.File]::Exists("$($script:runtimeDiagnosticPath).tmp")) {
            $reportStatus = 'incomplete'
        }
    } catch { $reportStatus = 'invalid' }
    foreach ($diagnosticFile in @($script:runtimeDiagnosticPath, "$($script:runtimeDiagnosticPath).tmp")) {
        try {
            if ($diagnosticFile -and [IO.File]::Exists($diagnosticFile)) {
                Remove-Item -LiteralPath $diagnosticFile -Force -ErrorAction Stop
            }
        } catch {
            $reportValid = $false
            $reportStatus = 'invalid'
            $report = $null
        }
    }
    return @{ diagnosticCode = if ($exited) { 'RUNTIME_EXITED_BEFORE_READY' } else { $null }
        pid = $Process.Id; executablePath = $Process.StartInfo.FileName
        startUtc = $streams.startUtc; endUtc = [DateTime]::UtcNow.ToString('o')
        exitCode = if ($exited) { $Process.ExitCode } else { $null }
        diagnosticReportValid = $reportValid; diagnosticReportStatus = $reportStatus
        diagnosticReport = $report
        rawStreamsCaptured = $false
        stdoutDrainState = if ($streams.stdout.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) {'complete'} elseif ($streams.stdout.IsFaulted) {'faulted'} elseif ($streams.stdout.IsCanceled) {'canceled'} else {'pending'}
        stderrDrainState = if ($streams.stderr.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) {'complete'} elseif ($streams.stderr.IsFaulted) {'faulted'} elseif ($streams.stderr.IsCanceled) {'canceled'} else {'pending'} }
}
