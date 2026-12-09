function Test-JobCountIncrement([int]$Before) {
    $expected = $Before + 1
    $previous = $null
    for ($i = 0; $i -lt 20; $i++) {
        $count = [int]$script:job.ActiveProcessCount
        if ($count -eq $expected) { return $true }
        if ($null -ne $previous -and $count -eq $previous) { return $false }
        $previous = $count
        Start-Sleep -Milliseconds 50
    }
    return $false
}
function Start-Owned([string]$Exe, [string[]]$Arguments, [string]$Name, [bool]$Assign = $true) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe; $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] =
        '--remote-debugging-port=9230 --remote-debugging-address=127.0.0.1'
    foreach ($arg in $Arguments) { [void]$psi.ArgumentList.Add($arg) }
    $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi
    [void]$p.Start()
    if ($Name -eq 'mock-launcher') { $script:mockLauncher = $p }
    $assignFailed = $false
    $assignCountMismatch = $false
    try {
        if ($Name -eq 'runtime') { $script:waiter = $p }
        $owned.Add($p)
        if ($Name -eq 'android-test') {
            $script:instrumentationCapture = [F3T10InstrumentationCapture]::new()
            $outTask = $script:instrumentationCapture.ReadAsync($p.StandardOutput.BaseStream)
        } else {
            $outTask = $p.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null, 8192)
        }
        $errTask = $p.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null, 8192)
        $script:runtimeStreams[$p.Id] = @{ stdout=$outTask; stderr=$errTask
            startUtc=$p.StartTime.ToUniversalTime().ToString('o') }
        if ($Assign) {
            $before = [int]$script:job.ActiveProcessCount
            try {
                $script:job.AssignProcess($p)
                if (-not (Test-JobCountIncrement $before)) {
                    $assignFailed = $true
                    $assignCountMismatch = $true
                    $script:failureCode = 'JOB_ACTIVE_COUNT_MISMATCH'
                    throw 'assigned process did not increment owned job count'
                }
            }
            catch {
                $assignFailed = $true
                if (-not $assignCountMismatch) {
                    $script:failureCode = switch ($Name) {
                        'mock' { 'JOB_ASSIGN_MOCK' }
                        'cpu-before' { 'JOB_ASSIGN_CPU_BEFORE' }
                        'cpu-during' { 'JOB_ASSIGN_CPU_DURING' }
                        'cpu-after' { 'JOB_ASSIGN_CPU_AFTER' }
                        default { 'JOB_ASSIGN_PROCESS' }
                    }
                }
                throw
            }
        }
    } catch {
        if (-not $assignFailed) {
            $script:failureCode = switch ($Name) {
                'mock' { 'PROCESS_STARTUP_MOCK' }
                'cpu-before' { 'PROCESS_STARTUP_CPU_BEFORE' }
                'cpu-during' { 'PROCESS_STARTUP_CPU_DURING' }
                'cpu-after' { 'PROCESS_STARTUP_CPU_AFTER' }
                'runtime' { 'PROCESS_STARTUP_RUNTIME' }
                default { 'PROCESS_STARTUP_FAILED' }
            }
        }
        try { if (!$p.HasExited) { $p.Kill() } } catch {}
        $dead = $false
        try { $dead = $p.WaitForExit(5000) -and $p.HasExited } catch {}
        if (!$dead) { $script:cleanupFailureCode='CLEANUP_PROCESS_STARTUP_WAIT' }
        throw
    }
    return $p
}
function ConvertTo-PowerShellLiteral([string]$Value) {
    return "'" + $Value.Replace("'", "''") + "'"
}
function Start-MockThroughLauncher([string]$PowerShell, [string]$Exe, [string[]]$MockArgs) {
    if ([IO.File]::Exists($mockGatePath)) {
        $script:failureCode = 'GATE_COLLISION'
        throw 'mock gate collision'
    }
    $stream = [IO.File]::Open($mockGatePath, [IO.FileMode]::CreateNew,
        [IO.FileAccess]::Write, [IO.FileShare]::None)
    $stream.Dispose()
    $script:mockGateReserved = $true
    $invocation = '& ' + (ConvertTo-PowerShellLiteral $Exe) + ' ' +
        (($MockArgs | ForEach-Object { ConvertTo-PowerShellLiteral $_ }) -join ' ')
    $command = "while ([IO.File]::Exists($(ConvertTo-PowerShellLiteral $mockGatePath))) { Start-Sleep -Milliseconds 50 }; $invocation"
    $before = [int]$job.ActiveProcessCount
    $p = Start-Owned $PowerShell @('-NoProfile','-Command',$command) 'mock-launcher' $false
    $script:mockLauncher = $p
    try {
        $job.AssignProcess($p)
        if ([int]$job.ActiveProcessCount -ne ($before + 1)) {
            $script:failureCode = 'MOCK_JOB_WRAPPER_COUNT_MISMATCH'
            throw 'mock launcher was not uniquely associated with owned job'
        }
        $script:mockWrapperCount = [int]$job.ActiveProcessCount
        if ($p.HasExited) {
            $script:failureCode = 'MOCK_LAUNCHER_EXITED_BEFORE_RELEASE'
            throw 'mock launcher exited before gate release'
        }
        # The launcher creates mock-sender via PowerShell/CreateProcess. Windows Job Objects
        # documentation states child processes inherit the Job by default (no breakaway here).
        Remove-Item -LiteralPath $mockGatePath -Force -ErrorAction Stop
        $script:mockGateReserved = $false
    } catch {
        if ($script:failureCode -notin @(
            'MOCK_LAUNCHER_EXITED_BEFORE_RELEASE','MOCK_JOB_WRAPPER_COUNT_MISMATCH')) {
            $script:failureCode = 'JOB_ASSIGN_MOCK'
        }
        try { if (!$p.HasExited) { $p.Kill() } } catch {}
        $dead = $false
        try { $dead = $p.WaitForExit(5000) -and $p.HasExited } catch {}
        if ($dead -and $script:failureCode -ne 'MOCK_LAUNCHER_EXITED_BEFORE_RELEASE') {
            try { Remove-Item -LiteralPath $mockGatePath -Force -ErrorAction Stop; $script:mockGateReserved=$false }
            catch { $script:cleanupFailureCode='CLEANUP_MOCK_GATE' }
        } elseif (!$dead) { $script:cleanupFailureCode='CLEANUP_MOCK_LAUNCHER_NOT_EXITED' }
        throw
    }
    return $p
}
function Wait-Condition([scriptblock]$Check, [int]$Seconds, [string]$What) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        if (& $Check) { return }
        Start-Sleep -Milliseconds 200
    }
    throw "$What exceeded ${Seconds}s"
}
function Stage([string]$Name) { Write-Output "STAGE $Name" }
function Sample-Cpu([string]$Label, [int]$Seconds) {
    Stage "cpu-$Label-start"
    $csv = Join-Path $run "$Label.csv"
    $sampler = Join-Path $Repo 'scripts\soak-f3-cpu.ps1'
    $p = Start-Owned (Get-Command pwsh).Source @(
        '-NoProfile','-File',$sampler,'-ProcessName','desktop',
        '-Seconds',"$Seconds",'-IntervalSeconds','5','-Out',$csv
    ) "cpu-$Label"
    if (-not $p.WaitForExit(($Seconds + 25) * 1000)) {
        throw "CPU sampler $Label exceeded its bounded runtime"
    }
    if ($p.ExitCode -ne 0 -or !(Test-Path $csv)) { throw "CPU sampler $Label incomplete" }
    $rows = @(Import-Csv -LiteralPath $csv)
    $cpuCode = switch ($Label) {
            'before' { 'CPU_SAMPLES_BEFORE' }
            'during' { 'CPU_SAMPLES_DURING' }
            'after' { 'CPU_SAMPLES_AFTER' }
    }
    if ($rows.Count -lt 3) {
        $script:failureCode = $cpuCode
        throw 'CPU sample count below three'
    }
    $samples = @()
    try {
        foreach ($row in $rows) {
            $value = [double]::Parse($row.cpu_pct,[Globalization.NumberStyles]::Float,
                [Globalization.CultureInfo]::InvariantCulture)
            if (-not [double]::IsFinite($value) -or $value -lt 0) { throw 'invalid CPU sample' }
            $samples += $value
        }
    } catch { $script:failureCode = $cpuCode; throw 'invalid CPU sample' }
    Stage "cpu-$Label-complete samples=$($rows.Count)"
    return ,@{ csv = [IO.Path]::GetFileName($csv); samples = $samples }
}
 function Set-Minimized([bool]$Minimized,[IntPtr]$WindowHandle=[IntPtr]::Zero,[uint32]$WindowProcessId=0) {
    $name = if ($Minimized) { 'minimize' } else { 'restore' }
    $record = [ordered]@{
        substage = "$name-pattern"; patternObtained = $false
        stateBefore = 'Other'; setReturned = $false; stateAfter = 'Other'
        stateAtWaitEnd = 'Other'; waitDurationMs = 0; waitChecks = 0
        exceptionType = $null; exceptionHResult = $null; exceptionHResultHex = $null
    }
    $script:metrics["uiTransition_$name"] = $record
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $pattern = $null
    $stateName = {
        param($value)
        try {
            switch ([string]$value) {
                'Normal' { 'Normal'; break }
                'Maximized' { 'Maximized'; break }
                'Minimized' { 'Minimized'; break }
                default { 'Other' }
            }
        } catch { 'Other' }
    }
    $readState = {
        $v = $script:window.GetCurrentPattern(
            [System.Windows.Automation.WindowPattern]::Pattern).Current.WindowVisualState
        & $stateName $v
    }
    $annotateException = {
        param($exception)
        try {
            $record.exceptionType = $exception.GetType().Name
            $hr = [int]$exception.HResult
            $record.exceptionHResult = $hr
            $bits = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$hr), 0)
            $record.exceptionHResultHex = ('0x{0:X8}' -f $bits)
        } catch {}
    }
    $state = if ($Minimized) {
        [System.Windows.Automation.WindowVisualState]::Minimized
    } else { [System.Windows.Automation.WindowVisualState]::Normal }
    try {
        if($WindowHandle -ne [IntPtr]::Zero){
            # Post the real window transition without waiting inside the UIA provider.
            $record.substage = "$name-request"
            if(![F3T10WindowCommands]::Request($WindowHandle,$WindowProcessId,$Minimized)){
                throw 'LT302_WINDOW_REQUEST_FAILED'
            }
            $record.setReturned = $true
            $record.requestDurationMs = $sw.Elapsed.TotalMilliseconds
        }else{
            $record.substage = "$name-pattern"
            $pattern = $script:window.GetCurrentPattern(
                [System.Windows.Automation.WindowPattern]::Pattern)
            $record.patternObtained = $true
            $record.stateBefore = & $readState
            $record.substage = "$name-set"
            $pattern.SetWindowVisualState($state)
            $record.setReturned = $true
            $record.stateAfter = & $readState
        }
    } catch {
        & $annotateException $_.Exception
        $record.waitDurationMs = [long]$sw.ElapsedMilliseconds
        throw
    }
    $expected = if ($Minimized) {
        [System.Windows.Automation.WindowVisualState]::Minimized
    } else { [System.Windows.Automation.WindowVisualState]::Normal }
    $record.substage = "$name-state-wait"
    try {
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while ($wait.Elapsed.TotalSeconds -lt 12) {
            $record.waitChecks++
            $current = & $readState
            $record.stateAtWaitEnd = $current
            $elapsed = $wait.Elapsed.TotalSeconds
            if ($elapsed -ge 12) {
                $record.waitDurationMs = [long]$wait.ElapsedMilliseconds
                throw 'UIA window visual-state transition exceeded 12s'
            }
            if ($current -eq [string]$expected) {
                $record.waitDurationMs = [long]$wait.ElapsedMilliseconds
                return
            }
            Start-Sleep -Milliseconds 200
        }
        $record.waitDurationMs = [long]$wait.ElapsedMilliseconds
        throw 'UIA window visual-state transition exceeded 12s'
    } catch {
        & $annotateException $_.Exception
        if ($record.waitDurationMs -eq 0) { $record.waitDurationMs = [long]$sw.ElapsedMilliseconds }
        throw
    }
}
function Wait-DocumentHidden([int]$Seconds = 12) {
    $record = [ordered]@{
        substage = 'hidden-wait'; started = $false; result = $false
        durationMs = 0; checks = 0; visibilityState = 'Other'
        hiddenCount = 0; hiddenCondition = $false
        exceptionType = $null; exceptionHResult = $null; exceptionHResultHex = $null
    }
    $script:metrics.hiddenTransition = $record
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $record.started = $true
    try {
        while ($clock.Elapsed.TotalSeconds -lt $Seconds) {
            $record.checks++
            $snapshot = Invoke-PreviewJS "({visibility:document.visibilityState,hiddenCount:Number(window.__F310.hiddenCount)||0,hiddenCondition:document.visibilityState==='hidden'&&window.__F310.hiddenCount>=1})"
            $record.visibilityState = switch ([string]$snapshot.visibility) {
                'hidden' { 'hidden'; break }
                'visible' { 'visible'; break }
                default { 'Other' }
            }
            try { $record.hiddenCount = [int]$snapshot.hiddenCount } catch { $record.hiddenCount = 0 }
            $record.hiddenCondition = [bool]$snapshot.hiddenCondition
            $elapsed = $clock.Elapsed.TotalSeconds
            if ($elapsed -ge $Seconds) {
                $record.durationMs = [long]$clock.ElapsedMilliseconds
                throw 'document visibility hidden exceeded 12s'
            }
            if ($record.hiddenCondition) {
                $record.result = $true
                $record.durationMs = [long]$clock.ElapsedMilliseconds
                return
            }
            Start-Sleep -Milliseconds 200
        }
        $record.durationMs = [long]$clock.ElapsedMilliseconds
        throw 'document visibility hidden exceeded 12s'
    } catch {
        try {
            $e = $_.Exception
            $record.exceptionType = $e.GetType().Name
            $hr = [int]$e.HResult
            $record.exceptionHResult = $hr
            $bits = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$hr), 0)
            $record.exceptionHResultHex = ('0x{0:X8}' -f $bits)
        } catch {}
        if ($record.durationMs -eq 0) { $record.durationMs = [long]$clock.ElapsedMilliseconds }
        throw
    }
}
