function Get-AT308RollingMaximum([double[]]$Timestamps, [double]$WindowMs = 1000) {
    $maximum = 0
    $left = 0
    for ($right = 0; $right -lt $Timestamps.Count; $right++) {
        while ($Timestamps[$right] - $Timestamps[$left] -ge $WindowMs) { $left++ }
        $maximum = [Math]::Max($maximum, $right - $left + 1)
    }
    return [int]$maximum
}

function Get-AT308SnapshotDecision($Snapshot) {
    $code = $null
    if ($null -eq $Snapshot.profilerTimestampsNonDecreasing -or !$Snapshot.profilerTimestampsNonDecreasing) {
        $code = 'INVALID_PROFILER_TIMESTAMP_ORDER'
    }
    elseif ($Snapshot.statsCount -lt 1) { $code = 'STATS_ABSENT' }
    elseif ($Snapshot.statsCount -lt 2) { $code = 'STATS_TOO_FEW' }
    elseif ($null -eq $Snapshot.statsTimestampsNonDecreasing -or !$Snapshot.statsTimestampsNonDecreasing) { $code = 'INVALID_STATS_TIMESTAMP_ORDER' }
    elseif (!$Snapshot.valid -or !$Snapshot.aligned -or !$Snapshot.drawTimestampsStrictlyIncreasing) { $code = 'INVALID_SAMPLE_DATA' }
    elseif ($Snapshot.overflow) { $code = 'SAMPLE_CAP_OVERFLOW' }
    elseif ($Snapshot.durationMs -lt 4900 -or $Snapshot.durationMs -gt 5500) { $code = 'SAMPLE_DURATION' }
    elseif ($Snapshot.drawCount -lt 125 -or $Snapshot.drawFps -lt 25 -or $Snapshot.drawFps -gt 35) { $code = 'DRAW_CADENCE' }
    elseif ($Snapshot.profilerRate -gt 4 -or $Snapshot.profilerMaxInAnySecond -gt 4) { $code = 'PROFILER_RATE' }
    elseif ($null -eq $Snapshot.statsRate -or
        ![double]::IsFinite([double]$Snapshot.statsRate) -or
        $Snapshot.statsRate -lt 0) { $code = 'INVALID_SAMPLE_DATA' }
    elseif ($Snapshot.statsRate -gt 2) { $code = 'STATS_RATE' }
    elseif ($null -eq $Snapshot.statsIntervalMinMs -or $null -eq $Snapshot.statsIntervalMaxMs -or
        ![double]::IsFinite([double]$Snapshot.statsIntervalMinMs) -or
        ![double]::IsFinite([double]$Snapshot.statsIntervalMaxMs) -or
        $Snapshot.statsIntervalMinMs -lt 0 -or $Snapshot.statsIntervalMaxMs -lt 0) { $code = 'INVALID_SAMPLE_DATA' }
    elseif ($Snapshot.statsIntervalMinMs -lt 450 -or $Snapshot.statsIntervalMaxMs -gt 580) { $code = 'STATS_BURST' }
    elseif ($Snapshot.profilerCommits -ge $Snapshot.drawCount) { $code = 'RENDER_PER_FRAME' }
    return [pscustomobject]@{
        failureCode = $code
        fewerProfilerCommitsThanDraws = [bool]($Snapshot.profilerCommits -lt $Snapshot.drawCount)
        atNoRenderPerFramePass = [bool]($null -eq $code -and $Snapshot.profilerCommits -lt $Snapshot.drawCount)
        ptProfilerRatePass = [bool]($Snapshot.profilerRate -le 4 -and $Snapshot.profilerMaxInAnySecond -le 4)
        statsRatePass = [bool]($null -ne $Snapshot.statsRate -and
            [double]::IsFinite([double]$Snapshot.statsRate) -and
            $Snapshot.statsRate -ge 0 -and $Snapshot.statsRate -le 2 -and
            $null -ne $Snapshot.statsIntervalMinMs -and
            $null -ne $Snapshot.statsIntervalMaxMs -and
            [double]::IsFinite([double]$Snapshot.statsIntervalMinMs) -and
            [double]::IsFinite([double]$Snapshot.statsIntervalMaxMs) -and
            $Snapshot.statsIntervalMinMs -ge 450 -and $Snapshot.statsIntervalMaxMs -le 580)
    }
}

function Start-Owned([string]$Exe, [string[]]$Arguments, [bool]$Assign = $true) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$Exe; $psi.WorkingDirectory=$Repo; $psi.UseShellExecute=$false
    $psi.CreateNoWindow=$true; $psi.RedirectStandardOutput=$true; $psi.RedirectStandardError=$true
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE']='1'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS']='--remote-debugging-port=9230 --remote-debugging-address=127.0.0.1'
    foreach ($arg in $Arguments) { [void]$psi.ArgumentList.Add($arg) }
    $p=[Diagnostics.Process]::new(); $p.StartInfo=$psi; [void]$p.Start()
    if (!$Assign) {
        $script:waiter=$p
        foreach ($marker in @($script:gateRefs.Keys)) {
            if ($null -eq $script:gateRefs[$marker]) { $script:gateRefs[$marker]=$p; break }
        }
    }
    try {
        $owned.Add($p)
        $streams[$p.Id]=@{ stdout=$p.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null,8192); stderr=$p.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null,8192) }
    } catch {
        try {
            if (!$p.HasExited) { $p.Kill() }
            if (!$p.WaitForExit(5000) -or !$p.HasExited) { $script:cleanupFailureCode='CLEANUP_PROCESS_START' }
        } catch { $script:cleanupFailureCode='CLEANUP_PROCESS_START' }
        throw 'owned process stream setup failed'
    }
    if ($Assign) {
        try {
            $before=[int]$job.ActiveProcessCount
            $job.AssignProcess($p)
            if ([int]$job.ActiveProcessCount -ne ($before + 1)) { $script:failureCode='JOB_ACTIVE_COUNT_MISMATCH'; throw 'job active process count did not increase by one' }
        } catch {
            if ($script:failureCode -ne 'JOB_ACTIVE_COUNT_MISMATCH') { $script:failureCode='JOB_ASSIGN_PROCESS' }
            $stopped=$false
            try { if (!$p.HasExited) { $p.Kill() }; $stopped=[bool]$p.WaitForExit(5000) -and [bool]$p.HasExited } catch { $stopped=$false }
            if (!$stopped) { $script:cleanupFailureCode='CLEANUP_ASSIGNMENT_PROCESS_UNCONFIRMED' }
            throw 'job assignment failed'
        }
    }
    return $p
}

function Wait-Condition([scriptblock]$Check,[int]$Seconds) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $Seconds) { if (& $Check) { return }; Start-Sleep -Milliseconds 200 }
    throw 'bounded readiness wait expired'
}

function Start-RuntimeWaiter([string]$PowerShell,[string]$Gate) {
    $file=[IO.File]::Open($Gate,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None); $file.Dispose()
    $script:gateReserved=$true; $script:gateRefs[$Gate]=$null
    $command="while ([IO.File]::Exists('$Gate')) { Start-Sleep -Milliseconds 50 }; & pnpm --filter desktop tauri dev --release --no-watch; exit `$LASTEXITCODE"
    $p=Start-Owned $PowerShell @('-NoProfile','-Command',$command) $false
    $script:gateRefs[$Gate]=$p
    try {
        $before=[int]$job.ActiveProcessCount; $job.AssignProcess($p)
        if ([int]$job.ActiveProcessCount -ne ($before + 1)) { $script:failureCode='JOB_ACTIVE_COUNT_MISMATCH'; throw 'job active process count mismatch' }
    } catch {
        if ($script:failureCode -ne 'JOB_ACTIVE_COUNT_MISMATCH') { $script:failureCode='JOB_ASSIGN_RUNTIME' }
        $stopped=$false
        try { if (!$p.HasExited) { $p.Kill() }; $stopped=[bool]$p.WaitForExit(5000) -and [bool]$p.HasExited } catch { $stopped=$false }
        if (!$stopped) { $script:cleanupFailureCode='CLEANUP_ASSIGNMENT_PROCESS_UNCONFIRMED' }
        throw 'runtime waiter assignment failed'
    }
    if ($p.HasExited) { $script:failureCode='RUNTIME_WRAPPER_EXITED_BEFORE_RELEASE'; throw 'runtime waiter exited before gate release' }
    Remove-Item -LiteralPath $Gate -Force
    $script:gateRefs.Remove($Gate); $script:gateReserved=($script:gateRefs.Count -gt 0)
    return $p
}

function Start-GatedMock([string]$PowerShell,[string]$Gate,[string]$Exe,[string[]]$Arguments) {
    $file=[IO.File]::Open($Gate,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None); $file.Dispose()
    $script:gateReserved=$true; $script:gateRefs[$Gate]=$null
    $payload=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((ConvertTo-Json -InputObject @($Exe,$Arguments) -Compress)))
    $command="`$d=ConvertFrom-Json ([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('$payload'))); while ([IO.File]::Exists('$Gate')) { Start-Sleep -Milliseconds 50 }; `$exe=`$d[0]; `$childArgs=@(`$d[1]); & `$exe @childArgs; exit `$LASTEXITCODE"
    $p=Start-Owned $PowerShell @('-NoProfile','-Command',$command) $false
    $script:gateRefs[$Gate]=$p
    try {
        $before=[int]$job.ActiveProcessCount; $job.AssignProcess($p)
        if ([int]$job.ActiveProcessCount -ne ($before + 1)) { $script:failureCode='JOB_ACTIVE_COUNT_MISMATCH'; throw 'job active process count mismatch' }
    } catch {
        if ($script:failureCode -ne 'JOB_ACTIVE_COUNT_MISMATCH') { $script:failureCode='JOB_ASSIGN_MOCK' }
        $stopped=$false
        try { if (!$p.HasExited) { $p.Kill() }; $stopped=[bool]$p.WaitForExit(5000) -and [bool]$p.HasExited } catch { $stopped=$false }
        if (!$stopped) { $script:cleanupFailureCode='CLEANUP_ASSIGNMENT_PROCESS_UNCONFIRMED' }
        throw 'mock wrapper assignment failed'
    }
    if ($p.HasExited) { $script:failureCode='MOCK_WRAPPER_EXITED_BEFORE_RELEASE'; throw 'mock wrapper exited before gate release' }
    $script:mockWrapperCount=[int]$job.ActiveProcessCount
    Remove-Item -LiteralPath $Gate -Force
    $script:gateRefs.Remove($Gate); $script:gateReserved=($script:gateRefs.Count -gt 0)
    return $p
}
