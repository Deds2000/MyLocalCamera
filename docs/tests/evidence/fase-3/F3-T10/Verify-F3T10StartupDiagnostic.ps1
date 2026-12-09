$ErrorActionPreference = 'Stop'
$ok = $false
$cleanupVerified = $false
$residualPath = 'none'
$job = $null
$process = $null
$stdoutDrain = $null
$stderrDrain = $null
$temp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
$marker = Join-Path $temp 'gate'
$report = Join-Path $temp 'report.json'
$pwsh = $null
$jobCount = -1
$member = $false
$aliveAtGate = $false
$exitCode = -999
$keysValid = $false
$stage = 'temp-create'
$failureType = 'none'
$jobTerminationSucceeded = $true
try {
    [void][IO.Directory]::CreateDirectory($temp)
    $stage = 'extract'
    $sourcePath = Join-Path $PSScriptRoot 'F3T10AT306.Startup.ps1'
    $source = [IO.File]::ReadAllText($sourcePath)
    $match = [regex]::Match($source, '(?s)\$command\s*=\s*@''\r?\n(.*?)\r?\n''@')
    if (-not $match.Success) { throw 'embedded command not found' }
    $embedded = $match.Groups[1].Value
    function ConvertTo-Literal([string]$Value) {
        "'" + $Value.Replace("'", "''") + "'"
    }
    $instantiated = $embedded.Replace('__REPORT_PATH__', (ConvertTo-Literal $report)).
        Replace('__GATE_PATH__', (ConvertTo-Literal $marker))
    if ($instantiated -match '__[A-Za-z0-9_]+__') { throw 'unresolved embedded placeholder' }
    $stage = 'parse-instantiated'
    $tokens = $null; $parseErrors = $null
    [void][Management.Automation.Language.Parser]::ParseInput(
        $instantiated, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -ne 0) { throw 'instantiated command parse failed' }
    $wrapper = $instantiated
    # Only this harness injection shadows the real external command.
    $wrapper = "function pnpm { `$global:LASTEXITCODE=37 }`r`n" + $wrapper
    $stage = 'parse-injected'
    $tokens = $null; $parseErrors = $null
    [void][Management.Automation.Language.Parser]::ParseInput(
        $wrapper, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -ne 0) { throw 'injected wrapper parse failed' }

    $stage = 'job-create'
    $file = [IO.File]::Open($marker, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $file.Dispose()
    Add-Type -Path (Join-Path $PSScriptRoot 'F3T10OwnedJob.cs')
    $job = [F3T10OwnedJob]::CreateKillOnClose()
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $stage = 'process-start'
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    $psi.FileName = $pwsh
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($arg in @('-NoProfile','-NonInteractive','-Command',$wrapper)) {
        $psi.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($psi)
    $stage = 'drain-start'
    $stdoutDrain = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null, 8192)
    $stderrDrain = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null, 8192)
    $stage = 'assign'
    $job.AssignProcess($process)
    $member = $job.IsProcessInJob($process)
    $jobCount = $job.ActiveProcessCount
    $aliveAtGate = -not $process.HasExited
    if (-not $member -or $jobCount -ne 1 -or -not $aliveAtGate) { throw 'job gate precondition failed' }
    $stage = 'handshake'
    $handshakeDeadline = [Diagnostics.Stopwatch]::StartNew()
    $handshakeReady = $false
    while ($handshakeDeadline.ElapsedMilliseconds -lt 5000) {
        if (-not [IO.File]::Exists($marker)) { throw 'gate marker disappeared before handshake' }
        if ($process.HasExited -or -not $job.IsProcessInJob($process) -or
            $job.ActiveProcessCount -ne 1) { throw 'job gate changed during handshake' }
        if ([IO.File]::Exists($report)) {
            try {
                $candidate = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json -ErrorAction Stop
                $candidateNames = @($candidate.PSObject.Properties.Name)
                $handshakeReady = ($candidateNames.Count -eq 4 -and
                    (@('phase','pnpmResolved','commandExitCode','exceptionType') |
                        Where-Object { $_ -notin $candidateNames }).Count -eq 0 -and
                    $candidate.phase -is [string] -and $candidate.phase -ceq 'wrapper-start' -and
                    $candidate.pnpmResolved -is [bool] -and -not $candidate.pnpmResolved -and
                    $null -eq $candidate.commandExitCode -and $null -eq $candidate.exceptionType)
            } catch { $handshakeReady = $false }
            if ($handshakeReady) { break }
        }
        Start-Sleep -Milliseconds 50
    }
    if (-not $handshakeReady) { throw 'wrapper-start diagnostic handshake timed out or invalid' }
    $stage = 'release'
    Remove-Item -LiteralPath $marker -Force -ErrorAction Stop
    $stage = 'wait'
    if (-not $process.WaitForExit(12000)) { throw 'child wait timed out' }
    [void]$stdoutDrain.Wait(3000); [void]$stderrDrain.Wait(3000)
    if ($stdoutDrain.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion -or
        $stderrDrain.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion) { throw 'pipe drain incomplete' }
    $exitCode = $process.ExitCode
    $stage = 'report'
    if (-not [IO.File]::Exists($report)) { throw 'diagnostic report missing' }
    $record = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json -ErrorAction Stop
    $names = @($record.PSObject.Properties.Name)
    $keysValid = ($names.Count -eq 4 -and
        (@('phase','pnpmResolved','commandExitCode','exceptionType') | Where-Object { $_ -notin $names }).Count -eq 0)
    if (-not $keysValid -or $record.phase -isnot [string] -or
        $record.phase -cne 'tauri-dev-returned' -or $record.pnpmResolved -isnot [bool] -or
        -not $record.pnpmResolved -or
        ($record.commandExitCode -isnot [int] -and $record.commandExitCode -isnot [long]) -or
        $record.commandExitCode -ne 37 -or
        $null -ne $record.exceptionType -or $exitCode -ne 37) { throw 'final diagnostic mismatch' }
    $ok = $true
} catch {
    $ok = $false
    $failureType = $_.Exception.GetType().Name
}
finally {
    if ($job) {
        try {
            if ($job.ActiveProcessCount -gt 0) {
                $jobTerminationSucceeded = [bool]$job.TerminateAndWait(5000)
            }
        } catch { $jobTerminationSucceeded = $false }
    }
    $dead = $null -eq $process
    if ($process) {
        try {
            if (-not $process.HasExited) {
                try { $process.Kill() } catch {}
                $dead = $process.WaitForExit(5000) -and $process.HasExited
            } else {
                $dead = $process.HasExited
            }
        } catch { $dead = $false }
    }
    $empty = $null -eq $job
    if ($job) {
        try { $empty = ($job.ActiveProcessCount -eq 0) } catch { $empty = $false }
        try { $job.Dispose() } catch { $empty = $false }
    }
    $drainsComplete = $true
    foreach ($task in @($stdoutDrain,$stderrDrain)) {
        if ($task) {
            if (-not $task.IsCompleted) {
                try { [void]$task.Wait(3000) } catch {}
            }
            if ($task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion) {
                $drainsComplete = $false
            }
        }
    }
    if ($process) { $process.Dispose() }
    $cleanupVerified = $jobTerminationSucceeded -and $dead -and $empty -and $drainsComplete
    if ($cleanupVerified) {
        try { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction Stop } catch { $cleanupVerified = $false }
    }
    if (-not $cleanupVerified) { $ok = $false; $residualPath = $temp }
}
Write-Output ("RESULT ok={0} stage={1} failureType={2} member={3} count={4} aliveAtGate={5} exit={6} keys={7} cleanupVerified={8} residualPath={9}" -f `
    $ok,$stage,$failureType,$member,$jobCount,$aliveAtGate,$exitCode,$keysValid,$cleanupVerified,$residualPath)
if (-not $ok) { exit 1 }
exit 0
