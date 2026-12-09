[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FilePath,
    [string[]]$ArgumentList = @(),
    [ValidateRange(1, 4200)][int]$MaxSeconds = 120,
    [ValidateRange(1, 600)][int]$IdleSeconds = 90,
    [string]$WorkingDirectory = 'D:\Repositorios\MyLocalCamera',
    [ValidateSet('verification','host-logcat-smoke','LT-3.02')]
    [string]$Label = 'verification',
    [string]$MonitorSerial,
    [switch]$MonitorHostLogcat
)
$ErrorActionPreference = 'Stop'
$run = Join-Path $env:LOCALAPPDATA (
    'Temp\opencode\localcamera-bounded\' + [guid]::NewGuid().ToString('N')
)
$boundedRoot = Split-Path -Parent $run
[void][IO.Directory]::CreateDirectory($boundedRoot)
[void][IO.Directory]::CreateDirectory($run)
$monitorBlock = Join-Path $boundedRoot 'monitor-incomplete.block'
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
$activityClock = $null
$started = [DateTime]::UtcNow
$exitCode = 125
$childExitCode = $null
$timedOut = $false
$cleanupVerified = $false
$childPid = $null
$reason = $null
$cleanupFailure = $null
$pipeServer = $null
$monitorTask = $null
$monitorStopSent = $false
$monitorPipeConsumed = $false
$monitorAckReadTask = $null
$monitorAckLine = $null
$monitorFinal = $null
$monitorLastSequence = -1L
$monitorSequenceChangedUtc = [DateTime]::UtcNow
$pipeName = 'LocalCamera-' + [guid]::NewGuid().ToString('N')
$monitorControl = Join-Path $run ([guid]::NewGuid().ToString('N') + '.control')
$monitorStatus = Join-Path $run ([guid]::NewGuid().ToString('N') + '.status.json')
$monitorDiagnostic = $monitorStatus + '.diagnostic.json'
$monitorActiveLock = Join-Path $boundedRoot 'monitor-active.lock'
$monitorActiveLease = $null
$outLog = $null
$errLog = $null
$diagnosticStage = 'monitor-setup'
$diagnosticExceptionType = $null
$diagnosticFailureCode = $null
$diagnosticRootExceptionType = $null
$diagnosticRootFailureCode = $null
$monitorSourceProvenance = $null
function New-HostMonitorHandshakeMetadata {
    return [ordered]@{
        stopRequestStarted=$false; stopRequestSucceeded=$false; stopRequestDurationMs=[long]0
        stopRequestOutcome='not-started'; stopExceptionType=$null
        ackReadStarted=$false; ackReadCompleted=$false; ackLineClass='pending'
        monitorTaskCompleted=$false; monitorTaskStatus='not-started'; ackDecision='pending'
        statusReadAttempted=$false; statusReadSucceeded=$false; statusReadOutcome='not-attempted'
        statusUpdateAttempted=$false; statusUpdateSucceeded=$false; statusUpdateOutcome='not-attempted'
        statusExceptionType=$null
    }
}
$monitorHandshake = New-HostMonitorHandshakeMetadata

function New-HostMonitorFallbackSummary(
    [object]$Handshake, [string]$SummaryLabel, [DateTime]$StartedUtc,
    [DateTime]$FinishedUtc, [double]$ElapsedSeconds,
    [int]$HardDeadlineSeconds, [int]$IdleDeadlineSeconds
) {
    if (-not $Handshake) { $Handshake = New-HostMonitorHandshakeMetadata }
    return [ordered]@{
        label=$SummaryLabel; startedUtc=$StartedUtc.ToString('o'); finishedUtc=$FinishedUtc.ToString('o')
        elapsedSeconds=$ElapsedSeconds; hardDeadlineSeconds=$HardDeadlineSeconds
        idleDeadlineSeconds=$IdleDeadlineSeconds; timedOut=$false
        reason='finalization_failed'; childExitCode=$null; exitCode=125
        cleanupVerified=$false; cleanupFailure='summary-finalization-failed'
        diagnostic=[ordered]@{
            stage='summary-finalization'; exceptionType=$null
            failureCode='FINALIZATION_FAILED'; rootExceptionType=$null; rootFailureCode=$null
        }
        monitorHandshake=$Handshake; monitor=$null
    }
}

function Get-SafeHandshakeAckLineClass([object]$Line) {
    if ($null -eq $Line) { return 'EOF' }
    if ($Line -ceq 'CLEANED') { return 'CLEANED' }
    if ($Line -ceq 'INCOMPLETE') { return 'INCOMPLETE' }
    return 'other'
}

function Get-SafeHandshakeTaskStatus([object]$Task) {
    if (-not $Task) { return 'not-started' }
    if (-not $Task.IsCompleted) { return 'pending' }
    if ($Task.IsCanceled) { return 'canceled' }
    if ($Task.IsFaulted) { return 'faulted' }
    if ($Task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) { return 'ran-to-completion' }
    return 'other'
}

function Get-SafeHandshakeExceptionType([object]$Exception) {
    $name = Get-SafeDiagnosticTypeName $Exception
    if ($name -in @('IOException','InvalidOperationException','UnauthorizedAccessException',
        'JsonReaderException','ArgumentException','ObjectDisposedException')) { return $name }
    return 'OtherException'
}

function Get-SafeDiagnosticTypeName([object]$Exception) {
    $name = if ($Exception -and $Exception.GetType()) { $Exception.GetType().Name } else { '' }
    if ($name -match '^[A-Za-z][A-Za-z0-9]{0,63}$') { return $name }
    return 'UnknownException'
}

function Get-SafeDiagnosticFailureCode([string]$Message) {
    $known = @{
        'monitor_previous_incomplete'='MONITOR_PREVIOUS_INCOMPLETE'
        'monitor_already_active_or_residual'='MONITOR_ALREADY_ACTIVE'
        'monitor_configuration_invalid'='MONITOR_CONFIGURATION_INVALID'
        'monitor_ready_timeout'='MONITOR_READY_TIMEOUT'
        'monitor_ready_invalid'='MONITOR_READY_INVALID'
        'monitor_status_unavailable'='MONITOR_STATUS_UNAVAILABLE'
        'monitor_initialization_failed'='MONITOR_INITIALIZATION_FAILED'
        'child-output-limit'='CHILD_OUTPUT_LIMIT'
        'monitor-failed'='MONITOR_FAILED'
        'monitor_status_missing'='MONITOR_STATUS_MISSING'
        'monitor-unhealthy'='MONITOR_UNHEALTHY'
        'monitor_status_limit'='MONITOR_STATUS_INVALID'
        'monitor_status_shape'='MONITOR_STATUS_INVALID'
        'monitor_status_type'='MONITOR_STATUS_INVALID'
        'monitor_status_first_error_invalid'='MONITOR_STATUS_INVALID'
        'monitor_timestamp_invalid'='MONITOR_STATUS_INVALID'
        'monitor_sequence_regressed'='MONITOR_STATUS_INVALID'
        'monitor_sequence_stale'='MONITOR_STATUS_STALE'
        'monitor_heartbeat_stale'='MONITOR_STATUS_STALE'
        'start-handshake-timeout'='START_HANDSHAKE_TIMEOUT'
        'adb-start'='ADB_START_FAILED'
        'monitor-deadline'='MONITOR_DEADLINE'
        'monitor-ended-before-stop'='MONITOR_ENDED_BEFORE_STOP'
        'monitor-process-exited-before-stop'='MONITOR_PROCESS_EXITED_BEFORE_STOP'
        'logcat-output-ended-before-stop'='LOGCAT_OUTPUT_ENDED_BEFORE_STOP'
        'monitor-control-ended-before-stop'='MONITOR_CONTROL_ENDED_BEFORE_STOP'
        'logcat-output-canceled-before-stop'='LOGCAT_OUTPUT_CANCELED_BEFORE_STOP'
        'monitor-control-canceled-before-stop'='MONITOR_CONTROL_CANCELED_BEFORE_STOP'
        'adb-stop-timeout'='ADB_STOP_TIMEOUT'
        'monitor-finalization-failed'='MONITOR_FINALIZATION_FAILED'
        'byte-limit'='LOGCAT_BYTE_LIMIT'
        'line-limit'='LOGCAT_LINE_LIMIT'
        'record-limit'='LOGCAT_RECORD_LIMIT'
        'logcat-stream-ended'='LOGCAT_STREAM_ENDED'
        'ambiguous-record'='LOGCAT_RECORD_AMBIGUOUS'
        'logcat-non-brief-empty'='LOGCAT_NON_BRIEF_EMPTY'
        'logcat-non-brief-buffer-header'='LOGCAT_NON_BRIEF_BUFFER_HEADER'
        'logcat-non-brief-indented'='LOGCAT_NON_BRIEF_INDENTED'
        'logcat-non-brief-replacement-char'='LOGCAT_NON_BRIEF_REPLACEMENT_CHAR'
        'logcat-brief-priority-invalid'='LOGCAT_BRIEF_PRIORITY_INVALID'
        'logcat-brief-slash-missing'='LOGCAT_BRIEF_SLASH_MISSING'
        'logcat-brief-tag-missing'='LOGCAT_BRIEF_TAG_MISSING'
        'logcat-brief-tag-empty'='LOGCAT_BRIEF_TAG_EMPTY'
        'logcat-brief-tag-whitespace'='LOGCAT_BRIEF_TAG_WHITESPACE'
        'logcat-brief-tag-parenthesis'='LOGCAT_BRIEF_TAG_PARENTHESIS'
        'logcat-brief-pid-missing'='LOGCAT_BRIEF_PID_MISSING'
        'logcat-brief-pid-nonnumeric'='LOGCAT_BRIEF_PID_NONNUMERIC'
        'logcat-brief-separator-invalid'='LOGCAT_BRIEF_SEPARATOR_INVALID'
        'logcat-non-brief-other'='LOGCAT_NON_BRIEF_OTHER'
        'logcat-record-invalid'='LOGCAT_RECORD_INVALID'
        'stderr-byte-limit'='LOGCAT_STDERR_BYTE_LIMIT'
        'stderr-line-limit'='LOGCAT_STDERR_LINE_LIMIT'
        'stderr-unexpected'='LOGCAT_STDERR_UNEXPECTED'
        'stderr-truncated-line'='LOGCAT_STDERR_TRUNCATED'
        'wrapper-output-limit'='WRAPPER_OUTPUT_LIMIT'
        'wrapper-metadata-invalid'='WRAPPER_METADATA_INVALID'
        'wrapper-line-limit'='WRAPPER_LINE_LIMIT'
        'wrapper-output-truncated'='WRAPPER_OUTPUT_TRUNCATED'
        'wrapper-stderr-limit'='WRAPPER_STDERR_LIMIT'
    }
    if ($known.ContainsKey($Message)) { return $known[$Message] }
    return 'UNCLASSIFIED_EXCEPTION'
}

function Resolve-HostMonitorFault([object]$Task, [int]$WaitMilliseconds) {
    # Never wait beyond the caller's remaining watchdog budget. A finished
    # unhealthy status is failure even if its task has not surfaced the fault yet.
    $result = [ordered]@{ completed=$false; exceptionType=$null; failureCode=$null }
    if (-not $Task) { return $result }
    if (-not $Task.IsCompleted -and $WaitMilliseconds -gt 0) {
        try { [void]$Task.Wait([Math]::Min(1000, $WaitMilliseconds)) } catch { }
    }
    if ($Task.IsFaulted) {
        try {
            $root = $Task.Exception.GetBaseException()
            $result.completed = $true
            $result.exceptionType = Get-SafeDiagnosticTypeName $root
            $result.failureCode = Get-SafeDiagnosticFailureCode ([string]$root.Message)
        } catch { }
    } elseif ($Task.IsCompleted) {
        $result.completed = $true
    }
    return $result
}

function Read-HostMonitorFailureDiagnostic {
    if (-not (Test-Path -LiteralPath $monitorDiagnostic)) { return $null }
    try {
        if ((Get-Item -LiteralPath $monitorDiagnostic).Length -gt 4096) { return $null }
        $value = Get-Content -LiteralPath $monitorDiagnostic -Raw | ConvertFrom-Json -ErrorAction Stop
        $expected = @('exceptionType','failureCode','phase','version')
        if ((@($value.PSObject.Properties.Name | Sort-Object) -join ',') -cne
            (($expected | Sort-Object) -join ',')) { return $null }
        if ($value.version -isnot [long] -or $value.version -ne [long]1 -or
            $value.phase -cne 'monitor-run' -or
            $value.exceptionType -notmatch '^[A-Za-z][A-Za-z0-9]{0,63}$' -or
            $value.failureCode -notin @('START_HANDSHAKE_TIMEOUT','ADB_START_FAILED','MONITOR_DEADLINE',
                'MONITOR_ENDED_BEFORE_STOP','MONITOR_PROCESS_EXITED_BEFORE_STOP',
                'LOGCAT_OUTPUT_ENDED_BEFORE_STOP','MONITOR_CONTROL_ENDED_BEFORE_STOP',
                'LOGCAT_OUTPUT_CANCELED_BEFORE_STOP','MONITOR_CONTROL_CANCELED_BEFORE_STOP',
                'ADB_STOP_TIMEOUT','MONITOR_FINALIZATION_FAILED',
                'LOGCAT_BYTE_LIMIT','LOGCAT_LINE_LIMIT','LOGCAT_STREAM_ENDED','LOGCAT_RECORD_LIMIT',
                'LOGCAT_RECORD_AMBIGUOUS','LOGCAT_NON_BRIEF_EMPTY','LOGCAT_NON_BRIEF_BUFFER_HEADER',
                'LOGCAT_NON_BRIEF_INDENTED','LOGCAT_NON_BRIEF_REPLACEMENT_CHAR',
                'LOGCAT_BRIEF_PRIORITY_INVALID','LOGCAT_BRIEF_SLASH_MISSING','LOGCAT_BRIEF_TAG_MISSING',
                'LOGCAT_BRIEF_TAG_EMPTY','LOGCAT_BRIEF_TAG_WHITESPACE','LOGCAT_BRIEF_TAG_PARENTHESIS',
                'LOGCAT_BRIEF_PID_MISSING','LOGCAT_BRIEF_PID_NONNUMERIC','LOGCAT_BRIEF_SEPARATOR_INVALID',
                'LOGCAT_NON_BRIEF_OTHER',
                'LOGCAT_RECORD_INVALID','LOGCAT_STDERR_BYTE_LIMIT',
                'LOGCAT_STDERR_LINE_LIMIT','LOGCAT_STDERR_UNEXPECTED','LOGCAT_STDERR_TRUNCATED',
                'CHILD_OUTPUT_LIMIT','WRAPPER_OUTPUT_LIMIT','WRAPPER_METADATA_INVALID',
                'WRAPPER_LINE_LIMIT','WRAPPER_OUTPUT_TRUNCATED','WRAPPER_STDERR_LIMIT',
                'UNCLASSIFIED_EXCEPTION')) { return $null }
        return $value
    } catch { return $null }
}

function Read-HostMonitorStatus {
    $script:monitorHandshake.statusReadAttempted=$true
    $script:monitorHandshake.statusReadSucceeded=$false
    $script:monitorHandshake.statusReadOutcome='invalid'
    $script:monitorHandshake.statusExceptionType=$null
    $maxAttempts = 8
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $stream = $null
        $retry = $false
        $missing = $false
        $sharingException = $null
        $statusIoStage = $true
        try {
        $stream = [IO.File]::Open(
            $monitorStatus, [IO.FileMode]::Open, [IO.FileAccess]::Read,
            [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
        )
    if ($stream.Length -gt 4096) { throw 'monitor_status_limit' }
    $bytes = [byte[]]::new(4097)
    $count = 0
    while ($count -lt $bytes.Length) {
        $read = $stream.Read($bytes, $count, $bytes.Length - $count)
        if ($read -eq 0) { break }
        $count += $read
        }
        if ($count -gt 4096) { throw 'monitor_status_limit' }
        $statusIoStage = $false
        $json = [Text.Encoding]::UTF8.GetString($bytes, 0, $count)
    $state = ConvertFrom-Json -InputObject $json -ErrorAction Stop
    $expected = @('cleanupAck','errorCount','failure','finished','firstErrorCategory','firstErrorElapsedMs','heartbeatUtcTicks','lastRecordUtcTicks','markerSeen','monitorHealthy','sequence','wrapperAck')
    $actual = @($state.PSObject.Properties.Name | Sort-Object)
    if (($actual -join ',') -cne (($expected | Sort-Object) -join ',')) { throw 'monitor_status_shape' }
    foreach ($flag in @('markerSeen','monitorHealthy','finished','cleanupAck','wrapperAck')) {
        if ($state.$flag -isnot [bool]) { throw 'monitor_status_type' }
    }
    $allowedFailures = @('','byte-limit','line-limit','record-limit','logcat-stream-ended',
        'logcat-loss-indicator','ambiguous-error-record','ambiguous-logcat-line','ambiguous-error-pid',
        'marker-malformed-or-wrong-priority','marker-ambiguous','marker-missing','stderr-byte-limit',
        'stderr-line-limit','stderr-unexpected','stderr-truncated-line','monitor-incomplete','wrapper-ack-invalid',
        'logcat-record-invalid','monitor-deadline','adb-stop-timeout','monitor-ended-before-stop',
        'monitor-finalization-failed','start-handshake-timeout')
    if ($state.sequence -isnot [ValueType] -or $state.sequence -is [bool] -or [long]$state.sequence -lt 1 -or [long]$state.sequence -gt 2000000 -or
        $state.errorCount -isnot [ValueType] -or $state.errorCount -is [bool] -or [long]$state.errorCount -lt 0 -or [long]$state.errorCount -gt 1000000 -or
        $state.heartbeatUtcTicks -isnot [ValueType] -or $state.heartbeatUtcTicks -is [bool] -or
        $state.lastRecordUtcTicks -isnot [ValueType] -or $state.lastRecordUtcTicks -is [bool] -or
        $state.failure -isnot [string] -or $state.failure -notin $allowedFailures) {
        throw 'monitor_status_type'
    }
    $allowedErrorCategories = @('','fatal','hidden_api','camera','codec','webview','runtime','other')
    if ($state.firstErrorCategory -isnot [string] -or $state.firstErrorCategory -cnotin $allowedErrorCategories -or
        $state.firstErrorElapsedMs -isnot [ValueType] -or $state.firstErrorElapsedMs -is [bool]) {
        throw 'monitor_status_first_error_invalid'
    }
    $firstErrorElapsedNumber = 0.0
    if (-not [double]::TryParse([string]$state.firstErrorElapsedMs, [Globalization.NumberStyles]::Float,
            [Globalization.CultureInfo]::InvariantCulture, [ref]$firstErrorElapsedNumber) -or
        -not [double]::IsFinite($firstErrorElapsedNumber) -or
        $firstErrorElapsedNumber -ne [math]::Truncate($firstErrorElapsedNumber)) {
        throw 'monitor_status_first_error_invalid'
    }
    if (([long]$state.errorCount -eq 0 -and ($state.firstErrorCategory -cne '' -or $firstErrorElapsedNumber -ne -1)) -or
        ([long]$state.errorCount -gt 0 -and ($state.firstErrorCategory -ceq '' -or
            $firstErrorElapsedNumber -lt 0 -or $firstErrorElapsedNumber -gt 900000))) {
        throw 'monitor_status_first_error_invalid'
    }
    if ([long]$state.heartbeatUtcTicks -lt 0 -or [long]$state.heartbeatUtcTicks -gt [DateTime]::MaxValue.Ticks -or
        [long]$state.lastRecordUtcTicks -lt 0 -or [long]$state.lastRecordUtcTicks -gt [DateTime]::MaxValue.Ticks) {
        throw 'monitor_timestamp_invalid'
    }
    $sequence = [long]$state.sequence
    if ($sequence -lt $script:monitorLastSequence) { throw 'monitor_sequence_regressed' }
    if ($sequence -gt $script:monitorLastSequence) {
        $script:monitorLastSequence = $sequence; $script:monitorSequenceChangedUtc = [DateTime]::UtcNow
    } elseif (-not $state.finished -and ([DateTime]::UtcNow - $script:monitorSequenceChangedUtc).TotalSeconds -gt 8) {
        throw 'monitor_sequence_stale'
    }
    $heartbeat = [DateTime]::new([long]$state.heartbeatUtcTicks, [DateTimeKind]::Utc)
    if (-not $state.finished -and ([DateTime]::UtcNow - $heartbeat).TotalSeconds -gt 8) {
        throw 'monitor_heartbeat_stale'
    }
        $script:monitorHandshake.statusReadSucceeded=$true
        $script:monitorHandshake.statusReadOutcome='succeeded'
        $script:monitorHandshake.statusExceptionType=$null
        return $state
        } catch {
            # Static .NET calls can surface IO failures inside a
            # MethodInvocationException. Classify the underlying IO exception,
            # not the PowerShell invocation wrapper.
            $baseException = $_.Exception.GetBaseException()
            if ($statusIoStage -and ($baseException -is [IO.FileNotFoundException] -or
                $baseException -is [IO.DirectoryNotFoundException])) {
                $missing = $true
            } elseif ($statusIoStage -and $baseException -is [IO.IOException] -and
                $baseException.HResult -eq -2147024864) {
                $retry = $true
                $sharingException = $baseException
            } else {
                $script:monitorHandshake.statusReadSucceeded=$false
                $script:monitorHandshake.statusExceptionType=Get-SafeHandshakeExceptionType $baseException
                throw $baseException
            }
        } finally {
            if ($stream) { $stream.Dispose() }
        }
        if ($attempt -lt $maxAttempts -and ($missing -or $retry)) {
            Start-Sleep -Milliseconds 5
            continue
        }
        if ($missing) {
            $script:monitorHandshake.statusReadOutcome='missing'
            $script:monitorHandshake.statusReadSucceeded=$false
            $script:monitorHandshake.statusExceptionType=$null
            return $null
        }
        if ($retry) {
            $script:monitorHandshake.statusReadSucceeded=$false
            $script:monitorHandshake.statusExceptionType='IOException'
            throw $sharingException
        }
    }
}

function Ensure-HostMonitorAckRead([object]$Reader, [object]$ReadTask) {
    if (-not $ReadTask) { return $Reader.ReadLineAsync() }
    return $ReadTask
}

function Test-HostMonitorAckDecision([string]$Line, [object]$MonitorTask, [int]$RemainingMilliseconds) {
    if ($Line -cne 'CLEANED' -or -not $MonitorTask) { return $false }
    if (-not $MonitorTask.IsCompleted -and $RemainingMilliseconds -gt 0) {
        try { [void]$MonitorTask.Wait($RemainingMilliseconds) } catch { return $false }
    }
    return ($MonitorTask.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion)
}

function Write-HostMonitorStatusWithAck([object]$State) {
    if (-not $State) { throw 'monitor_status_missing' }
    $script:monitorHandshake.statusUpdateAttempted=$true
    $script:monitorHandshake.statusUpdateSucceeded=$false
    $script:monitorHandshake.statusUpdateOutcome='exception'
    try {
        $temp = $monitorStatus + '.wrapper.tmp'
        [IO.File]::WriteAllText($temp, ($State | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
        [IO.File]::Move($temp, $monitorStatus, $true)
        $script:monitorHandshake.statusUpdateSucceeded=$true
        $script:monitorHandshake.statusUpdateOutcome='succeeded'
        return $true
    } catch {
        $script:monitorHandshake.statusExceptionType=Get-SafeHandshakeExceptionType $_.Exception
        throw
    }
}

function Stop-HostMonitor([switch]$AlreadyRequested) {
    $stopClock = [Diagnostics.Stopwatch]::StartNew()
    $script:monitorHandshake.stopRequestStarted=$true
    $script:monitorHandshake.stopRequestOutcome='exception'
    try {
        if ($monitorStopSent) {
            $script:monitorHandshake.stopRequestOutcome='already-sent'
            $script:monitorHandshake.ackDecision='already-sent'
            return $false
        }
        $script:monitorStopSent = $true
        if (-not $AlreadyRequested) {
            [IO.File]::WriteAllText($monitorControl, 'STOP', [Text.Encoding]::ASCII)
        }
        $script:monitorHandshake.stopRequestSucceeded=$true
        $script:monitorHandshake.stopRequestOutcome='succeeded'
        # Start exactly one pipe read after STOP and retain it through all polls.
        $script:monitorHandshake.ackReadStarted=$true
        $script:monitorAckReadTask = Ensure-HostMonitorAckRead $pipeReader $monitorAckReadTask
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while ($wait.ElapsedMilliseconds -lt 12000) {
            Complete-HostMonitorHandshake ([Math]::Max(0, 12000 - [int]$wait.ElapsedMilliseconds))
            $state = Read-HostMonitorStatus
            if ($state) {
                if ($state.finished -and $state.wrapperAck) {
                    $script:monitorFinal = $state
                    $script:monitorHandshake.stopRequestOutcome=if ($state.cleanupAck) { 'acknowledged' } else { 'rejected' }
                    return ($state.cleanupAck -eq $true)
                }
            }
            Start-Sleep -Milliseconds 50
        }
        $script:monitorHandshake.stopRequestOutcome='deadline'
        if ($script:monitorHandshake.ackDecision -eq 'pending') {
            $script:monitorHandshake.ackDecision='timeout'
        }
        return $false
    } catch {
        $script:monitorHandshake.stopRequestOutcome='exception'
        $script:monitorHandshake.stopExceptionType=Get-SafeHandshakeExceptionType $_.Exception
        if ($script:monitorHandshake.ackDecision -eq 'pending') {
            $script:monitorHandshake.ackDecision='fault'
        }
        return $false
    } finally {
        $stopClock.Stop()
        $script:monitorHandshake.stopRequestDurationMs=[long]$stopClock.ElapsedMilliseconds
        $script:monitorHandshake.monitorTaskCompleted=[bool]($monitorTask -and $monitorTask.IsCompleted)
        $script:monitorHandshake.monitorTaskStatus=Get-SafeHandshakeTaskStatus $monitorTask
    }
}

function Complete-HostMonitorHandshake([int]$RemainingMilliseconds = 0) {
    if (-not $monitorStopSent -or -not $monitorAckReadTask) { return }
    if (-not $monitorPipeConsumed) {
        if (-not $monitorAckReadTask.IsCompleted -and $RemainingMilliseconds -gt 0) {
            [void]$monitorAckReadTask.Wait([Math]::Min(50, $RemainingMilliseconds))
        }
        if (-not $monitorAckReadTask.IsCompleted) { return }
        try {
            $script:monitorAckLine = $monitorAckReadTask.GetAwaiter().GetResult()
            $script:monitorHandshake.ackReadCompleted=$true
            $script:monitorHandshake.ackLineClass=Get-SafeHandshakeAckLineClass $monitorAckLine
        }
        catch {
            $script:monitorPipeConsumed = $true
            $script:monitorHandshake.ackReadCompleted=$true
            $script:monitorHandshake.ackLineClass='faulted'
            $script:monitorHandshake.ackDecision='fault'
            return
        }
        $script:monitorPipeConsumed = $true
    }
    if ($monitorAckLine -cne 'CLEANED') {
        $script:monitorHandshake.ackDecision='rejected'
        return
    }
    if (-not $monitorTask -or $monitorTask.IsFaulted -or $monitorTask.IsCanceled) {
        $script:monitorHandshake.ackDecision='fault'
        return
    }
    if (-not (Test-HostMonitorAckDecision $monitorAckLine $monitorTask $RemainingMilliseconds)) {
        if ($RemainingMilliseconds -le 0) { $script:monitorHandshake.ackDecision='timeout' }
        return
    }
    $script:monitorHandshake.monitorTaskCompleted=[bool]($monitorTask -and $monitorTask.IsCompleted)
    $script:monitorHandshake.monitorTaskStatus=Get-SafeHandshakeTaskStatus $monitorTask
    try {
        $state = Read-HostMonitorStatus
        if (-not $state) { throw 'monitor_status_missing' }
        $state | Add-Member -NotePropertyName wrapperAck -NotePropertyValue $true -Force
        $state.sequence = [long]$state.sequence + 1
        $state.heartbeatUtcTicks = [DateTime]::UtcNow.Ticks
        [void](Write-HostMonitorStatusWithAck $state)
        $script:monitorHandshake.ackDecision='accepted'
        $script:monitorFinal = $state
    } catch {
        if ($script:monitorHandshake.statusUpdateAttempted) {
            $script:monitorHandshake.statusUpdateSucceeded=$false
            $script:monitorHandshake.statusUpdateOutcome='exception'
            $script:monitorHandshake.statusExceptionType=Get-SafeHandshakeExceptionType $_.Exception
        }
        $script:monitorHandshake.ackDecision='fault'
        $script:monitorFinal = $null
    }
}

try {
    $diagnosticStage = 'monitor-setup'
    if ($MonitorHostLogcat) {
        if (Test-Path -LiteralPath $monitorBlock) { throw 'monitor_previous_incomplete' }
        if (Test-Path -LiteralPath $monitorActiveLock) { throw 'monitor_already_active_or_residual' }
        $monitorActiveLease = [IO.File]::Open(
            $monitorActiveLock, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None
        )
        if ([string]::IsNullOrWhiteSpace($MonitorSerial) -or $MonitorSerial -match '\s') {
            throw 'monitor_configuration_invalid'
        }
        $sourceNames = @('HostLogcatMonitor.cs','HostLogcatMonitor.State.cs',
            'HostLogcatMonitor.Records.cs','HostLogcatMonitor.Drains.cs')
        $sourcePaths = @($sourceNames | ForEach-Object { Join-Path $PSScriptRoot $_ })
        $sourceHashes = [ordered]@{}
        for ($i = 0; $i -lt $sourcePaths.Count; $i++) {
            $bytes = [IO.File]::ReadAllBytes($sourcePaths[$i])
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $sourceHashes[$sourceNames[$i]] = ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() }
            finally { $sha.Dispose() }
        }
        if (-not ('LocalCamera.HostLogcatMonitor' -as [type])) {
            # Hashes above were computed immediately before Add-Type over exactly its input files.
            Add-Type -Path $sourcePaths
            $monitorSourceProvenance = [ordered]@{ version=1; status='compiledSourceSha256'; sources=$sourceHashes }
        } else {
            # Existing type may have come from different sources; these are only currently available files.
            $monitorSourceProvenance = [ordered]@{ version=1; status='availableSourceSha256'; sources=$sourceHashes }
        }
        $pipeServer = [IO.Pipes.NamedPipeServerStream]::new(
            $pipeName, [IO.Pipes.PipeDirection]::InOut, 1,
            [IO.Pipes.PipeTransmissionMode]::Byte,
            [IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly
        )
        $monitorTask = [LocalCamera.HostLogcatMonitor]::StartAsync(
            $MonitorSerial, $pipeName, $monitorControl, $monitorStatus
        )
        $diagnosticStage = 'monitor-ready'
        if (-not $pipeServer.WaitForConnectionAsync().Wait(10000)) {
            throw 'monitor_ready_timeout'
        }
        $pipeReader = [IO.StreamReader]::new($pipeServer, [Text.Encoding]::ASCII, $false, 128, $true)
        $readyTask = $pipeReader.ReadLineAsync()
        if (-not $readyTask.Wait(10000) -or $readyTask.GetAwaiter().GetResult() -cne 'READY') {
            throw 'monitor_ready_invalid'
        }
        $diagnosticStage = 'monitor-initial-status'
        $initialStatus = Read-HostMonitorStatus
        if (-not $initialStatus) { throw 'monitor_status_unavailable' }
        if (-not $initialStatus.monitorHealthy) { throw 'monitor_initialization_failed' }
        $pipeWriter = [IO.StreamWriter]::new($pipeServer, [Text.Encoding]::ASCII, 128, $true)
        $pipeWriter.AutoFlush = $true
        $pipeWriter.WriteLine('START')
        $diagnosticStage = 'monitor-start-sent'
    }
    if (-not $MonitorHostLogcat) {
        $outLog = [IO.StreamWriter]::new((Join-Path $run 'stdout.log'))
        $errLog = [IO.StreamWriter]::new((Join-Path $run 'stderr.log'))
        $outLog.AutoFlush = $true; $errLog.AutoFlush = $true
    } else {
        $psi.Environment['LOCALCAMERA_LOGCAT_CONTROL'] = $monitorControl
        $psi.Environment['LOCALCAMERA_LOGCAT_STATUS'] = $monitorStatus
        # Private child-process handoff only; do not emit or persist the target identity.
        $psi.Environment['LOCALCAMERA_LOGCAT_TRANSPORT'] = $MonitorSerial
    }
    [void]$child.Start()
    $diagnosticStage = 'child-start'
    $childPid = $child.Id
    $clock.Start()
    $idle.Start()
    if ($MonitorHostLogcat) { $activityClock = [LocalCamera.ActivityClock]::new() }
    if ($MonitorHostLogcat) {
        $diagnosticStage = 'drains'
        Write-Output "$Label started: hard=${MaxSeconds}s idle=${IdleSeconds}s"
    } else {
        Write-Output "$Label started: pid=$childPid hard=${MaxSeconds}s idle=${IdleSeconds}s"
    }
    if ($MonitorHostLogcat) {
        $outTask = [Threading.Tasks.Task[long]](
            [LocalCamera.HostLogcatMonitor]::DrainChildBoundedAsync(
                $child.StandardOutput.BaseStream, 33554432L, $activityClock
            )
        )
        $errTask = [Threading.Tasks.Task[long]](
            [LocalCamera.HostLogcatMonitor]::DrainChildBoundedAsync(
                $child.StandardError.BaseStream, 33554432L, $activityClock
            )
        )
    } else {
        $outRead = $child.StandardOutput.ReadLineAsync()
        $errRead = $child.StandardError.ReadLineAsync()
    }
    while ($true) {
        $diagnosticStage = 'main-loop'
        if ($MonitorHostLogcat) {
            if (($outTask.IsFaulted) -or ($errTask.IsFaulted)) {
                throw 'child-output-limit'
            }
            $diagnosticStage = 'monitor-handshake'
            if (-not $monitorStopSent -and [IO.File]::Exists($monitorControl)) {
                $childRequestedStop = try { [IO.File]::ReadAllText($monitorControl) -ceq 'STOP' } catch { $false }
                if ($childRequestedStop -and -not (Stop-HostMonitor -AlreadyRequested)) {
                    $cleanupFailure = 'remote_stop_unacknowledged'
                    throw 'monitor_child_stop_unacknowledged'
                }
            }
            Complete-HostMonitorHandshake
            $diagnosticStage = 'monitor-task'
            if ($monitorTask.IsFaulted) {
                $monitorException = $monitorTask.Exception.GetBaseException()
                $diagnosticExceptionType = Get-SafeDiagnosticTypeName $monitorException
                $diagnosticFailureCode = Get-SafeDiagnosticFailureCode ([string]$monitorException.Message)
                throw 'monitor-failed'
            }
            $diagnosticStage = 'monitor-status'
            $status = Read-HostMonitorStatus
            if (-not $status) { throw 'monitor_status_missing' }
            if (-not $status.monitorHealthy) {
                $remainingMs = [Math]::Max(0, [int][Math]::Floor([Math]::Min(
                    ($MaxSeconds - $clock.Elapsed.TotalSeconds) * 1000,
                    ($IdleSeconds - $activityClock.ElapsedSeconds) * 1000
                )))
                $fault = Resolve-HostMonitorFault $monitorTask $remainingMs
                $metadata = Read-HostMonitorFailureDiagnostic
                if ($fault.completed -and $fault.exceptionType) {
                    $diagnosticRootExceptionType = $fault.exceptionType
                    $diagnosticRootFailureCode = $fault.failureCode
                } elseif ($metadata) {
                    $diagnosticStage = $metadata.phase
                    $diagnosticRootExceptionType = $metadata.exceptionType
                    $diagnosticRootFailureCode = $metadata.failureCode
                } else {
                    $diagnosticRootExceptionType = 'UnknownException'
                    $diagnosticRootFailureCode = 'MONITOR_FAILURE_UNRESOLVED'
                }
                # A final read may capture the monitor's last published state,
                # but must never turn an unhealthy status into success.
                try { $status = Read-HostMonitorStatus } catch { }
                throw 'monitor-unhealthy'
            }
            $diagnosticStage = 'child-check'
            if ($child.HasExited -and $outTask.IsCompleted -and $errTask.IsCompleted) {
                $childExitCode = $child.ExitCode; $exitCode = $childExitCode
                $cleanupVerified = $true
                break
            }
            $diagnosticStage = 'deadline-check'
            if ($clock.Elapsed.TotalSeconds -ge $MaxSeconds -or
                $activityClock.ElapsedSeconds -ge $IdleSeconds) {
                $timedOut = $true; $exitCode = 124
                $reason = if ($clock.Elapsed.TotalSeconds -ge $MaxSeconds) { 'hard_deadline' } else { 'no_output_deadline' }
                [void](Stop-HostMonitor)
                if (!$child.HasExited) { $child.Kill($true) }
                [void]$child.WaitForExit(5000)
                $cleanupVerified = $false; $cleanupFailure = 'execution_timed_out'
                break
            }
            [void]$child.WaitForExit(50)
            continue
        }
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
            if ($MonitorHostLogcat) {
                $cleanupVerified = Stop-HostMonitor
                if (-not $cleanupVerified) { $cleanupFailure = 'remote_stop_unacknowledged' }
            }
            if (!$child.HasExited) { $child.Kill($true) }
            $localClean = $child.WaitForExit(5000)
            $cleanupVerified = $false
            if ($MonitorHostLogcat) { $cleanupFailure = 'execution_timed_out' }
            break
        }
        # The watchdog owns this bounded wait; the manager never polls the job.
        [void]$child.WaitForExit(50)
    }
} catch {
    if (-not $diagnosticExceptionType) { $diagnosticExceptionType = Get-SafeDiagnosticTypeName $_.Exception }
    if (-not $diagnosticFailureCode) { $diagnosticFailureCode = Get-SafeDiagnosticFailureCode ([string]$_.Exception.Message) }
    $reason = 'watchdog_failure'
    Write-Output "watchdog failure: $reason"
} finally {
    $summaryPath = Join-Path $run 'summary.json'
    $summaryWritten = $false
    $releaseLockAfterSummary = $false
    $monitorCanRelease = $false
    try {
    if ($MonitorHostLogcat -and $pipeServer -and $pipeServer.IsConnected -and
        -not $monitorStopSent) {
        $cleanupVerified = Stop-HostMonitor
        if (-not $cleanupVerified) { $cleanupFailure = 'remote_stop_unacknowledged' }
    }
    if ($childPid -and !$child.HasExited) {
        try {
            $child.Kill($true)
            $localClean = $child.WaitForExit(5000) -and $child.HasExited
            if (-not $localClean -or -not $MonitorHostLogcat) { $cleanupVerified = $localClean }
            if (-not $localClean) { $cleanupFailure = 'child_cleanup_failed' }
        } catch {
            $cleanupVerified = $false
            $cleanupFailure = 'child_cleanup_failed'
        }
    }
    foreach ($drain in @($outTask, $errTask)) {
        if ($drain -and -not $drain.IsCompleted) {
            try { [void]$drain.Wait(5000) } catch { }
            if (-not $drain.IsCompleted) {
                $cleanupVerified = $false
                $cleanupFailure = 'child_stream_drain_incomplete'
            }
        }
    }
    if ($monitorTask -and -not $monitorTask.IsCompleted) {
        try {
            if (-not $monitorTask.Wait(1000)) { $cleanupVerified = $false; $cleanupFailure = 'monitor_thread_incomplete' }
        } catch {
            $cleanupVerified = $false; $cleanupFailure = 'monitor_thread_failed'
        }
    }
    if ($MonitorHostLogcat -and $monitorTask -and $monitorTask.IsFaulted) {
        if (-not $monitorFinal -or $monitorFinal.cleanupAck -ne $true -or
            $monitorFinal.wrapperAck -ne $true) {
            $cleanupVerified = $false
            $cleanupFailure = 'monitor_failed'
        }
    }
    if ($MonitorHostLogcat -and
        (-not $cleanupVerified -or -not $monitorFinal -or
         $monitorFinal.wrapperAck -ne $true -or
         $monitorFinal.monitorHealthy -ne $true -or -not $monitorFinal.markerSeen -or
         [long]$monitorFinal.errorCount -ne 0) -and -not $timedOut) {
        $exitCode = 125
        if (-not $reason) { $reason = 'monitor_incomplete' }
    }
    if ($MonitorHostLogcat -and $monitorActiveLease -and ($exitCode -ne 0 -or $timedOut -or
        -not $cleanupVerified -or -not $monitorFinal -or
        $monitorFinal.monitorHealthy -ne $true -or $monitorFinal.cleanupAck -ne $true -or
        $monitorFinal.wrapperAck -ne $true)) {
        try { [IO.File]::WriteAllText($monitorBlock, 'INCOMPLETE; inspect and recover before next ADB run', [Text.Encoding]::ASCII) } catch { }
    }
    # On any incomplete monitor run keep a persistent lock/block; recovery must inspect residuals first.
    $monitorCanRelease = $MonitorHostLogcat -and $exitCode -eq 0 -and -not $timedOut -and
        $cleanupVerified -and $monitorFinal -and $monitorFinal.monitorHealthy -eq $true -and
        $monitorFinal.markerSeen -eq $true -and [long]$monitorFinal.errorCount -eq 0 -and
        $monitorFinal.cleanupAck -eq $true -and $monitorFinal.wrapperAck -eq $true
    if ($monitorActiveLease) {
        try {
            $monitorActiveLease.Dispose()
            $releaseLockAfterSummary = $monitorCanRelease -and
                -not (Test-Path -LiteralPath $monitorBlock)
        } catch {
            $monitorCanRelease = $false
            $releaseLockAfterSummary = $false
            $exitCode = 125
            $cleanupVerified = $false
            $cleanupFailure = 'monitor_lock_finalize_failed'
            if (-not $reason) { $reason = 'monitor_incomplete' }
            try { [IO.File]::WriteAllText($monitorBlock, 'INCOMPLETE; inspect and recover before next ADB run', [Text.Encoding]::ASCII) } catch { }
        }
    }
    } catch {
        $exitCode = 125
        $cleanupVerified = $false
        $cleanupFailure = 'finalization_failed'
        $reason = 'finalization_failed'
        $releaseLockAfterSummary = $false
        if ($monitorActiveLease) { try { $monitorActiveLease.Dispose() } catch { } }
        if ($MonitorHostLogcat) {
            try { [IO.File]::WriteAllText($monitorBlock, 'INCOMPLETE; inspect and recover before next ADB run', [Text.Encoding]::ASCII) } catch { }
        }
    }
    try {
    $resourceDisposeFailed = $false
    foreach ($resource in @($outLog, $errLog, $child, $pipeServer)) {
        if ($resource) {
            try { $resource.Dispose() } catch { $resourceDisposeFailed = $true }
        }
    }
    if ($resourceDisposeFailed) { throw 'finalization_resource_dispose_failed' }
    $summary = [ordered]@{
        label = $Label
        pid = if ($MonitorHostLogcat) { $null } else { $childPid }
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
        cleanupFailure = $cleanupFailure
        diagnostic = [ordered]@{
            stage = $diagnosticStage
            exceptionType = $diagnosticExceptionType
            failureCode = $diagnosticFailureCode
            rootExceptionType = $diagnosticRootExceptionType
            rootFailureCode = $diagnosticRootFailureCode
        }
        monitorHandshake = $monitorHandshake
        monitor = if ($monitorFinal) { [ordered]@{
            markerSeen=$monitorFinal.markerSeen; errorCount=$monitorFinal.errorCount
            monitorHealthy=$monitorFinal.monitorHealthy; finished=$monitorFinal.finished
            cleanupAck=$monitorFinal.cleanupAck; wrapperAck=$monitorFinal.wrapperAck
            lossModel='bounded observed stream; independent 2s heartbeat, detectable loss checks; no lossless guarantee'
        } } else { $null }
    }
    if ($MonitorHostLogcat) { $summary.monitorSourceProvenance = $monitorSourceProvenance }
    $summaryJson = $summary | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($summaryPath, $summaryJson, [Text.UTF8Encoding]::new($false))
    $summaryWritten = $true
    } catch {
        $exitCode = 125
        $cleanupVerified = $false
        $cleanupFailure = 'summary-finalization-failed'
        $reason = 'finalization_failed'
        $releaseLockAfterSummary = $false
        if ($MonitorHostLogcat) {
            try { [IO.File]::WriteAllText($monitorBlock, 'INCOMPLETE; inspect and recover before next ADB run', [Text.Encoding]::ASCII) } catch { }
        }
        $summary = New-HostMonitorFallbackSummary `
            -Handshake $monitorHandshake -SummaryLabel $Label -StartedUtc $started `
            -FinishedUtc ([DateTime]::UtcNow) -ElapsedSeconds ([Math]::Round($clock.Elapsed.TotalSeconds, 3)) `
            -HardDeadlineSeconds $MaxSeconds -IdleDeadlineSeconds $IdleSeconds
        try {
            $summaryJson = $summary | ConvertTo-Json -Depth 5
            [IO.File]::WriteAllText($summaryPath, $summaryJson, [Text.UTF8Encoding]::new($false))
            $summaryWritten = $true
        } catch {
            $summaryWritten = $false
        }
    }
    if ($summaryWritten -and $releaseLockAfterSummary -and
        -not (Test-Path -LiteralPath $monitorBlock)) {
        try {
            Remove-Item -LiteralPath $monitorActiveLock -Force -ErrorAction Stop
        } catch {
            $exitCode = 125
            $cleanupVerified = $false
            $cleanupFailure = 'monitor_lock_release_failed'
            $reason = 'monitor_incomplete'
            try { [IO.File]::WriteAllText($monitorBlock, 'INCOMPLETE; inspect and recover before next ADB run', [Text.Encoding]::ASCII) } catch { }
            $summary.exitCode = 125
            $summary.cleanupVerified = $false
            $summary.cleanupFailure = 'monitor_lock_release_failed'
            $summary.reason = 'monitor_incomplete'
            try {
                $summaryJson = $summary | ConvertTo-Json -Depth 5
                [IO.File]::WriteAllText($summaryPath, $summaryJson, [Text.UTF8Encoding]::new($false))
            } catch { }
        }
    }
    if ($summaryWritten) {
        Write-Output ($summary | ConvertTo-Json -Depth 5 -Compress)
    }
    Write-Output "logs=$run"
}
exit $exitCode
