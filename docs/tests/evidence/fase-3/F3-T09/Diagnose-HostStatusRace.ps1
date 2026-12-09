[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

# Diagnóstico apenas: uma execução não aprova a regressão; depende de revisão
# independente do manager e Luna. Este harness não executa verifier nem soak.
$tempRoot = Join-Path $env:LOCALAPPDATA 'Temp\opencode'
$runId = [guid]::NewGuid().ToString('N')
$dir = Join-Path $tempRoot $runId
$statusPath = Join-Path $dir 'status.json'
$wrapperPath = Join-Path $PSScriptRoot 'Invoke-LocalCameraBounded.ps1'
$monitorSources = @('HostLogcatMonitor.cs','HostLogcatMonitor.State.cs',
    'HostLogcatMonitor.Records.cs','HostLogcatMonitor.Drains.cs') |
    ForEach-Object { Join-Path $PSScriptRoot $_ }
$task = $null
$gate = $null
$writerStopped = $false
$clock = [Diagnostics.Stopwatch]::StartNew()
$reads = 0; $successes = 0; $failures = 0; $concurrent = 0; $concurrentFailures = 0
$histogram = @{}
$last = $null
$finalStatus = $null
$finalReadOutcome = 'not-run'
$writerResult = $null
$writerCategory = 'writer_ok'

function Get-ReadFailureCategory {
    param($Exception)
    $base = if ($Exception) { $Exception.GetBaseException() } else { $null }
    if ($null -eq $base) { return 'other_exception' }
    $safe = Get-SafeHandshakeExceptionType $base
    if ($base -is [IO.IOException]) {
        $category = switch ($base.HResult) {
            -2147024864 { 'io_sharing_violation' }
            -2147024894 { 'io_file_not_found' }
            -2147024893 { 'io_path_not_found' }
            -2147024891 { 'io_access_denied' }
            default { 'io_other_io' }
        }
        return $category
    }
    if ($safe -ceq 'OtherException') {
        $category = switch -CaseSensitive ([string]$base.Message) {
            'monitor_status_limit' { 'logic_status_limit' }
            'monitor_status_shape' { 'logic_status_shape' }
            'monitor_status_type' { 'logic_status_type' }
            'monitor_timestamp_invalid' { 'logic_timestamp' }
            'monitor_sequence_regressed' { 'logic_sequence_regressed' }
            'monitor_sequence_stale' { 'logic_sequence_stale' }
            'monitor_heartbeat_stale' { 'logic_heartbeat_stale' }
            default { 'other_exception' }
        }
        return $category
    }
    $category = switch ($safe) {
        'InvalidOperationException' { 'exception_invalid_operation' }
        'UnauthorizedAccessException' { 'exception_access_denied' }
        'JsonReaderException' { 'exception_json' }
        'ArgumentException' { 'exception_argument' }
        'ObjectDisposedException' { 'exception_disposed' }
        default { 'other_exception' }
    }
    return $category
}

try {
    [void][IO.Directory]::CreateDirectory($tempRoot)
    [void][IO.Directory]::CreateDirectory($dir)
    Add-Type -Path $monitorSources
    $tokens = $null; $parseErrors = $null
    $wrapperAst = [Management.Automation.Language.Parser]::ParseFile(
        $wrapperPath, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count) { throw 'wrapper_parse_failed' }
    $names = @('New-HostMonitorHandshakeMetadata',
        'Get-SafeDiagnosticTypeName','Get-SafeHandshakeExceptionType',
        'Read-HostMonitorStatus')
    foreach ($name in $names) {
        $node = $wrapperAst.Find({
            param($n)
            $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name
        }, $true)
        if (-not $node) { throw 'wrapper_reader_missing' }
        . ([scriptblock]::Create($node.Extent.Text))
    }
    Add-Type -TypeDefinition @'
using System;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
public sealed class RaceResult {
    public int Writes;
    public int Failures;
    public string FailureType;
    public int FailureHResult;
}
public static class RaceWriter {
    public static object NewState(string path) {
        Type t = null;
        foreach (var a in AppDomain.CurrentDomain.GetAssemblies()) {
            t = a.GetType("LocalCamera.HostLogcatMonitor", false);
            if (t != null) break;
        }
        if (t == null) throw new InvalidOperationException("writer_type_missing");
        var st = t.GetNestedType("State", BindingFlags.NonPublic);
        var ctor = st.GetConstructor(BindingFlags.Instance | BindingFlags.NonPublic,
            null, new[] { typeof(string) }, null);
        var state = ctor.Invoke(new object[] { path });
        st.GetMethod("WriteStatus", BindingFlags.Instance | BindingFlags.NonPublic)
            .Invoke(state, null);
        return state;
    }
    public static Task<RaceResult> Start(object state, ManualResetEventSlim gate) {
        var writer = state.GetType().GetMethod("WriteStatus", BindingFlags.Instance | BindingFlags.NonPublic);
        return Task.Run(() => {
            if (!gate.Wait(8000)) throw new TimeoutException("race_gate_timeout");
            var r = new RaceResult();
            for (int i = 0; i < 128; i++) {
                try { writer.Invoke(state, null); r.Writes++; }
                catch (Exception e) {
                    r.Failures++;
                    var x = e is TargetInvocationException && e.InnerException != null ? e.InnerException : e;
                    if (r.FailureType == null) {
                        var n = x.GetType().Name;
                        switch (n) {
                            case "IOException": r.FailureType = "IOException"; break;
                            case "InvalidOperationException": r.FailureType = "InvalidOperationException"; break;
                            case "UnauthorizedAccessException": r.FailureType = "UnauthorizedAccessException"; break;
                            case "JsonReaderException": r.FailureType = "JsonReaderException"; break;
                            case "ArgumentException": r.FailureType = "ArgumentException"; break;
                            case "ObjectDisposedException": r.FailureType = "ObjectDisposedException"; break;
                            default: r.FailureType = "OtherException"; break;
                        }
                        r.FailureHResult = x.HResult;
                    }
                }
                Thread.Sleep(3);
            }
            return r;
        });
    }
}
'@
    $script:monitorStatus = $statusPath
    $script:monitorLastSequence = -1L
    $script:monitorSequenceChangedUtc = [DateTime]::UtcNow
    $script:monitorHandshake = New-HostMonitorHandshakeMetadata
    $gate = [Threading.ManualResetEventSlim]::new($false)
    $state = [RaceWriter]::NewState($statusPath)
    $task = [RaceWriter]::Start($state, $gate)
    $raceBudgetMs = 15000
    $raceClock = [Diagnostics.Stopwatch]::StartNew()
    while (-not $task.IsCompleted -and $raceClock.ElapsedMilliseconds -lt $raceBudgetMs) {
        $attemptWasConcurrent = $gate.IsSet -and -not $task.IsCompleted
        $reads++
        try {
            $last = Read-HostMonitorStatus
            if ($null -eq $last) {
                $failures++
                $key = if ([string]$script:monitorHandshake.statusReadOutcome -ceq 'missing') {
                    'null_missing'
                } else { 'null_invalid' }
                if ($attemptWasConcurrent) { $concurrentFailures++ }
            } else {
                $successes++
                if ($attemptWasConcurrent) { $concurrent++ }
                $key = $null
            }
        } catch {
            $failures++
            $ex = $_.Exception
            $base = $ex.GetBaseException()
            if ($attemptWasConcurrent) { $concurrentFailures++ }
            $key = Get-ReadFailureCategory $base
        }
        if ($key) {
            if (-not $histogram.ContainsKey($key)) { $histogram[$key] = 0 }
            $histogram[$key]++
        }
        if (-not $gate.IsSet) { $gate.Set() }
    }
    if (-not $gate.IsSet) { $gate.Set() }
    $left = $raceBudgetMs - [int]$raceClock.ElapsedMilliseconds
    try { if ($left -gt 0) { [void]$task.Wait($left) } } catch { }
    $writerStopped = $task.IsCompleted
    if ($writerStopped) {
        try { $writerResult = $task.GetAwaiter().GetResult() }
        catch { $writerCategory = 'writer_task_faulted' }
    }
    $raceClock.Stop()
    if ($writerStopped) {
        if ($writerResult -and $writerResult.Failures -gt 0) {
            $writerCategory = switch ([string]$writerResult.FailureType) {
                'IOException' {
                    switch ($writerResult.FailureHResult) {
                        -2147024864 { 'io_sharing_violation' }
                        -2147024894 { 'io_file_not_found' }
                        -2147024893 { 'io_path_not_found' }
                        -2147024891 { 'io_access_denied' }
                        default { 'io_other_io' }
                    }
                }
                'InvalidOperationException' { 'exception_invalid_operation' }
                'UnauthorizedAccessException' { 'exception_access_denied' }
                'JsonReaderException' { 'exception_json' }
                'ArgumentException' { 'exception_argument' }
                'ObjectDisposedException' { 'exception_disposed' }
                default { 'other_exception' }
            }
        }
        $script:monitorLastSequence = -1L
        $script:monitorSequenceChangedUtc = [DateTime]::UtcNow
        $script:monitorHandshake = New-HostMonitorHandshakeMetadata
        try {
            $finalStatus = Read-HostMonitorStatus; $reads++
            if ($finalStatus) {
                $successes++
                $finalReadOutcome = 'succeeded'
            }
            else {
                $failures++
                $finalReadOutcome = if ([string]$script:monitorHandshake.statusReadOutcome -ceq 'missing') { 'missing' } else { 'invalid' }
                $key = if ($finalReadOutcome -ceq 'missing') { 'null_missing' } else { 'null_invalid' }
                if (-not $histogram.ContainsKey($key)) { $histogram[$key] = 0 }; $histogram[$key]++
            }
        } catch {
            $reads++; $failures++
            $finalStatus = $null
            $finalReadOutcome = 'invalid'
            $key = Get-ReadFailureCategory $_.Exception
            if (-not $histogram.ContainsKey($key)) { $histogram[$key] = 0 }; $histogram[$key]++
        }
    }
} catch {
    throw 'race_diagnostic_failed'
} finally {
    if ($gate) { $gate.Set() }
    if ($task) {
        if (-not $task.IsCompleted) { try { [void]$task.Wait(2000) } catch { } }
        $writerStopped = $task.IsCompleted
        if ($writerStopped) {
            try { $writerResult = $task.GetAwaiter().GetResult() }
            catch { $writerCategory = 'writer_task_faulted' }
        }
    } else { $writerStopped = $true }
    $clock.Stop()
    if (-not $writerStopped) { throw 'race_writer_drain_failed' }
    if ($gate) { $gate.Dispose() }
    if ([IO.Directory]::Exists($dir)) {
        try { Remove-Item -LiteralPath $dir -Force -Recurse -ErrorAction Stop }
        catch { throw 'race_temp_cleanup_failed' }
        if ([IO.Directory]::Exists($dir)) { throw 'race_temp_cleanup_failed' }
    }
}
$hist = @($histogram.Keys | Sort-Object | ForEach-Object { "$_=$($histogram[$_])" }) -join ','
$w = if ($writerResult) { $writerResult.Writes } else { 0 }
$wf = if ($writerResult) { $writerResult.Failures } else { 0 }
$finalSequence = if ($finalStatus) { [long]$finalStatus.sequence } else { -1 }
Write-Output ("race writes={0} writerFailures={1} writerFirstFailureCategory={2} reads={3} successes={4} failures={5} concurrent={6} concurrentFailures={7} elapsedMs={8} histogram={9}" -f
    $w,$wf,$writerCategory,$reads,$successes,$failures,$concurrent,$concurrentFailures,[int]$clock.ElapsedMilliseconds,$hist)
Write-Output ("finalSequence={0} finalReadOutcome={1}" -f $finalSequence,$finalReadOutcome)
