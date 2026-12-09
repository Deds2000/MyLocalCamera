if ($pages -and $probeInstall.ok) {
        try { if (!(Invoke-PreviewJS 'window.__F310.restore()')) { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_PROBE_RESTORE' } }
        catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_PROBE_RESTORE' }
    }
    if ($job) {
        try {
            if ($job.ActiveProcessCount -gt 0 -and !$job.TerminateAndWait(5000)) {
                $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_JOB_TIMEOUT'
            }
            if ($job.ActiveProcessCount -ne 0) { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_JOB_RESIDUAL' }
        } catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_JOB_ERROR' }
        try { $job.Dispose() } catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_JOB_DISPOSE' }
    }
    if ($null -ne $waiter) {
        try {
            if (!$waiter.HasExited) { $waiter.Kill() }
        } catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_WAITER_NOT_EXITED' }
        $waiterDead = $false
        try { $waiterDead = $waiter.WaitForExit(5000) -and $waiter.HasExited }
        catch { $waiterDead = $false }
        if (-not $waiterDead) {
            $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_WAITER_NOT_EXITED'
        }
    }
    foreach ($p in $owned) {
        try {
            if (!$p.HasExited) {
                try { $p.Kill() } catch {}
                try { [void]$p.WaitForExit(5000) } catch {}
            }
            if (!$p.HasExited) { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_PROCESS_WAIT' }
        } catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_PROCESS_ERROR' }
        try {
            if ($script:runtimeStreams.ContainsKey($p.Id)) {
                $s=$script:runtimeStreams[$p.Id]
                try { [void]$s.stdout.Wait(2000) } catch {}
                try { [void]$s.stderr.Wait(2000) } catch {}
                $s.stdoutState = if ($s.stdout.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) {'complete'} elseif ($s.stdout.IsFaulted) {'faulted'} elseif ($s.stdout.IsCanceled) {'canceled'} else {'pending'}
                $s.stderrState = if ($s.stderr.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) {'complete'} elseif ($s.stderr.IsFaulted) {'faulted'} elseif ($s.stderr.IsCanceled) {'canceled'} else {'pending'}
                if ($s.stdoutState -notin @('complete','faulted','canceled') -or $s.stderrState -notin @('complete','faulted','canceled')) {
                    $cleanupFailureCode = 'CLEANUP_STREAM_DRAIN'; $result='INCOMPLETE'
                }
                if (-not $metrics.streamTasks) { $metrics.streamTasks = @{} }
                $metrics.streamTasks["$($p.Id)"] = @{ stdout=$s.stdoutState; stderr=$s.stderrState }
                if ($s.stdoutState -ne 'complete' -or $s.stderrState -ne 'complete') {
                    $cleanupFailureCode = 'CLEANUP_STREAM_DRAIN'
                    $result = 'INCOMPLETE'
                }
                try { $p.StandardOutput.Dispose() } catch {}
                try { $p.StandardError.Dispose() } catch {}
            }
        } catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_STREAM_DRAIN' }
        try { $p.Dispose() } catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_PROCESS_DISPOSE' }
    }
    if ($gateReserved) {
        try {
            if ($null -eq $waiter) {
                Remove-Item -LiteralPath $gatePath -Force -ErrorAction Stop
                $gateReserved = $false
            } elseif ($waiter.HasExited) {
                Remove-Item -LiteralPath $gatePath -Force -ErrorAction Stop
                $gateReserved = $false
            } else { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_WAITER_NOT_EXITED' }
        } catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_GATE' }
    }
    if ($null -ne $stateFile -and -not [string]::IsNullOrEmpty([string]$stateFile)) {
        try {
            if (Test-Path -LiteralPath $stateFile) {
                Remove-Item -LiteralPath $stateFile -Force -ErrorAction Stop
                if (Test-Path -LiteralPath $stateFile) { throw 'State file still exists after removal' }
            }
        }
        catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_STATE_FILE' }
    }
    if ($cleanupFailureCode) { $result='INCOMPLETE' }
    if (-not $primaryFailureCode) {
        if ($cleanupFailureCode) {
            $primaryFailureCode = $cleanupFailureCode
        } else {
            $primaryFailureCode = if ($result -eq 'PASS') { 'NONE' } else { $failureCode }
        }
    }
    $evidence = [ordered]@{ test='F3-T10-AT-3.06';result=$result;failureCode=$primaryFailureCode;cleanupFailureCode=$cleanupFailureCode
        startedUtc=$started.ToString('o');finishedUtc=[DateTime]::UtcNow.ToString('o')
        metrics=$metrics;screenshot=if(Test-Path $shotPath){[IO.Path]::GetFileName($shotPath)}else{$null} }
    $evidencePath = Join-Path $run 'evidence.json'
    $evidenceTempPath = Join-Path $run 'evidence.json.tmp'
    $evidenceTempOwned = $false
    $evidenceFinalOwned = $false
    try {
        $json = $evidence | ConvertTo-Json -Depth 8 -ErrorAction Stop
        $evidenceStream = [IO.File]::Open($evidenceTempPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $evidenceTempOwned = $true
        $utf8NoBom = [Text.UTF8Encoding]::new($false)
        $writer = [IO.StreamWriter]::new($evidenceStream, $utf8NoBom)
        $writer.Write($json)
        $writer.Flush()
        $writer.Dispose()
        $evidenceStream = $null
        [IO.File]::Move($evidenceTempPath, $evidencePath)
        $evidenceFinalOwned = $true
    } catch {
        $result='INCOMPLETE'
        $cleanupFailureCode='EVIDENCE_SERIALIZATION_OR_WRITE_FAILED'
        if ($writer) { try { $writer.Dispose() } catch {} }
        if ($evidenceStream) { try { $evidenceStream.Dispose() } catch {} }
        if ($evidenceTempOwned) {
            try { if ([IO.File]::Exists($evidenceTempPath)) { [IO.File]::Delete($evidenceTempPath) } }
            catch { $cleanupFailureCode='EVIDENCE_TEMP_CLEANUP_FAILED' }
        }
        if ($evidenceFinalOwned) {
            try { if ([IO.File]::Exists($evidencePath)) { [IO.File]::Delete($evidencePath) } }
            catch { $cleanupFailureCode='EVIDENCE_FINAL_CLEANUP_FAILED' }
        }
        Write-Output 'INCOMPLETE EVIDENCE_SERIALIZATION_OR_WRITE_FAILED'
        return
    }
    Write-Output "evidence=$run"
