[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

# Offline contract check: extract pure diagnostic and ACK helpers from the
# wrapper AST. The wrapper body (including process/ADB setup) is never invoked.
$wrapper = Join-Path $PSScriptRoot 'Invoke-LocalCameraBounded.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    $wrapper, [ref]$tokens, [ref]$parseErrors
)
if ($parseErrors.Count) { throw 'wrapper_parse_failed' }
Write-Output '[offline] wrapper parser passed'
$wrapperText = [IO.File]::ReadAllText($wrapper)
if ($wrapperText -notmatch 'if \(\$MonitorHostLogcat\) \{ \$summary\.monitorSourceProvenance = \$monitorSourceProvenance \}' -or
    $wrapperText -notmatch 'compiledSourceSha256' -or $wrapperText -notmatch 'availableSourceSha256' -or
    $wrapperText -notmatch '\[IO\.File\]::ReadAllBytes\(\$sourcePaths\[\$i\]\)' -or
    $wrapperText -notmatch 'Add-Type -Path \$sourcePaths') {
    throw 'monitor_source_provenance_not_gated'
}
$sourceNames = @('HostLogcatMonitor.cs','HostLogcatMonitor.State.cs',
    'HostLogcatMonitor.Records.cs','HostLogcatMonitor.Drains.cs')
foreach ($status in @('compiledSourceSha256','availableSourceSha256')) {
    $fixture = [ordered]@{ version=1; status=$status; sources=[ordered]@{} }
    foreach ($name in $sourceNames) { $fixture.sources[$name] = 'a' * 64 }
    $json = $fixture | ConvertTo-Json -Depth 4 -Compress
    $roundTrip = ConvertFrom-Json $json
    if ((@($roundTrip.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'sources,status,version' -or
        $roundTrip.version -ne 1 -or $roundTrip.status -cnotin @('compiledSourceSha256','availableSourceSha256') -or
        (@($roundTrip.sources.PSObject.Properties.Name | Sort-Object) -join ',') -cne
            (($sourceNames | Sort-Object) -join ',') -or
        @($roundTrip.sources.PSObject.Properties.Value | Where-Object { $_ -notmatch '^[0-9a-f]{64}$' }).Count -ne 0 -or
        @($roundTrip.sources.PSObject.Properties.Name | Where-Object {
            $_ -notin $sourceNames -or $_ -match '[/\\:]|^\\\\'
        }).Count -ne 0 -or
        $json -match '(?i)([a-z]:\\|\\\\|serial|192\.168\.|secret://)') {
        throw 'monitor_source_provenance_shape_invalid'
    }
}
Write-Output '[offline] monitor source provenance allowlist passed'
$summaryFixture = [ordered]@{
    monitorSourceProvenance = [ordered]@{
        version = 1
        status = 'compiledSourceSha256'
        sources = [ordered]@{}
    }
}
foreach ($name in $sourceNames) { $summaryFixture.monitorSourceProvenance.sources[$name] = ('b' * 64) }
$summaryJson = $summaryFixture | ConvertTo-Json -Depth 5 -Compress
$summaryRoundTrip = ConvertFrom-Json $summaryJson
foreach ($name in $sourceNames) {
    if ($summaryRoundTrip.monitorSourceProvenance.sources.$name -cne ('b' * 64)) {
        throw 'summary_source_hash_roundtrip_failed'
    }
}
if ($wrapperText -notmatch '\$summaryJson\s*=\s*\$summary\s*\|\s*ConvertTo-Json\s+-Depth\s+5' -or
    $wrapperText -notmatch '\$summary\s*\|\s*ConvertTo-Json\s+-Depth\s+5\s+-Compress') {
    throw 'summary_json_depth_insufficient'
}
$summaryStart = [regex]::Match($wrapperText, '(?m)^\s*\$summary\s*=\s*\[ordered\]@\{')
$summaryEnd = [regex]::Match($wrapperText, '(?m)^\s*if \(\$MonitorHostLogcat\) \{ \$summary\.monitorSourceProvenance = \$monitorSourceProvenance \}')
if (-not $summaryStart.Success -or -not $summaryEnd.Success -or
    $summaryEnd.Index -le $summaryStart.Index) {
    throw 'summary_construction_block_missing'
}
$summaryBlock = $wrapperText.Substring($summaryStart.Index, $summaryEnd.Index - $summaryStart.Index)
if ($summaryBlock -notmatch '(?m)^\s*monitorHandshake\s*=\s*\$monitorHandshake\s*$' -or
    $summaryBlock -match '\$monitorAckLine|\.Exception\.Message') {
    throw 'handshake_summary_missing_or_unsafe'
}
if ($wrapperText -notmatch '\$monitorAckLine\s*=\s*\$null') {
    throw 'transient_ack_line_assignment_missing'
}
$summaryWriteIndex = $wrapperText.IndexOf('[IO.File]::WriteAllText($summaryPath, $summaryJson', [StringComparison]::Ordinal)
$lockReleaseIndex = $wrapperText.IndexOf('Remove-Item -LiteralPath $monitorActiveLock', [StringComparison]::Ordinal)
if ($summaryWriteIndex -lt 0 -or $lockReleaseIndex -le $summaryWriteIndex -or
    $wrapperText -notmatch 'New-HostMonitorFallbackSummary' -or
    $wrapperText -notmatch '\$summaryWritten\s*-and\s*\$releaseLockAfterSummary') {
    throw 'summary_fallback_must_precede_lock_release'
}
Write-Output '[offline] summary hash roundtrip passed'
$labelAllowlist = @('verification','host-logcat-smoke','LT-3.02')
$labelParameter = [regex]::Match($wrapperText, '(?s)\[ValidateSet\((?<values>[^)]*)\)\]\s*\[string\]\$Label')
if (-not $labelParameter.Success) { throw 'label_validateset_missing' }
$declaredLabels = @([regex]::Matches($labelParameter.Groups['values'].Value, "'([^']+)'") |
    ForEach-Object { $_.Groups[1].Value })
if (($declaredLabels -join ',') -cne ($labelAllowlist -join ',')) {
    throw 'label_validateset_changed'
}
foreach ($validLabel in $labelAllowlist) {
    if ($validLabel -cnotin $declaredLabels) { throw 'existing_label_rejected_by_contract' }
}
foreach ($invalidLabel in @('192.168.1.20','SERIAL-SYNTH','host/logcat','host\logcat','serial=private')) {
    if ($invalidLabel -cin $declaredLabels) { throw 'unsafe_label_accepted_by_contract' }
}
Write-Output '[offline] summary label allowlist passed'
$helpers = @('Get-SafeDiagnosticTypeName','Get-SafeDiagnosticFailureCode','Resolve-HostMonitorFault',
    'Read-HostMonitorFailureDiagnostic','Ensure-HostMonitorAckRead','Test-HostMonitorAckDecision',
    'Get-SafeHandshakeAckLineClass','Get-SafeHandshakeTaskStatus','Get-SafeHandshakeExceptionType',
    'New-HostMonitorHandshakeMetadata','New-HostMonitorFallbackSummary',
    'Read-HostMonitorStatus','Write-HostMonitorStatusWithAck')
$tempRoot = Join-Path $env:LOCALAPPDATA 'Temp\opencode'
[void][IO.Directory]::CreateDirectory($tempRoot)

# Compile the production monitor sources only; this does not construct or start
# the monitor and has no device/ADB dependency.
$monitorSources = @(
    'HostLogcatMonitor.cs',
    'HostLogcatMonitor.Records.cs',
    'HostLogcatMonitor.Drains.cs',
    'HostLogcatMonitor.State.cs'
) | ForEach-Object { Join-Path $PSScriptRoot $_ }
foreach ($source in $monitorSources) {
    if (-not [IO.File]::Exists($source)) { throw 'monitor_source_missing' }
}
Add-Type -Path $monitorSources
Write-Output '[offline] production monitor sources compiled'

Add-Type -TypeDefinition @'
using System;
using System.Reflection;

public static class HostMonitorFailureMetadataInvoker {
    public static string[] ProcessLine(string line, string tempRoot) {
        return ProcessLines(new[] { line }, tempRoot);
    }
    public static string[] ProcessLines(string[] lines, string tempRoot) {
        Type monitorType = null;
        foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            monitorType = assembly.GetType("LocalCamera.HostLogcatMonitor", false);
            if (monitorType != null) break;
        }
        var stateType = monitorType.GetNestedType("State", BindingFlags.NonPublic);
        var constructor = stateType.GetConstructor(
            BindingFlags.Instance | BindingFlags.NonPublic, null, new[] { typeof(string) }, null);
        var method = monitorType.GetMethod("ProcessLine", BindingFlags.Static | BindingFlags.NonPublic);
        var writeStatus = stateType.GetMethod("WriteStatus", BindingFlags.Instance | BindingFlags.NonPublic);
        var statePath = System.IO.Path.Combine(tempRoot,
            "host-monitor-line-" + Guid.NewGuid().ToString("N") + ".json");
        var state = constructor.Invoke(new object[] { statePath });
        try {
            foreach (var line in lines)
                method.Invoke(null, new object[] { line.ToCharArray(), line.Length, state });
            writeStatus.Invoke(state, null);
            return new[] {
                "", "",
                System.IO.File.Exists(statePath) ? System.IO.File.ReadAllText(statePath) : ""
            };
        } catch (TargetInvocationException exception) {
            return new[] {
                exception.InnerException.GetType().Name,
                exception.InnerException.Message,
                System.IO.File.Exists(statePath) ? System.IO.File.ReadAllText(statePath) : ""
            };
        } finally {
            if (System.IO.File.Exists(statePath)) System.IO.File.Delete(statePath);
            if (System.IO.File.Exists(statePath + ".tmp")) System.IO.File.Delete(statePath + ".tmp");
        }
    }
    public static string[] ReadBytes(byte[] bytes, bool requestStop, string tempRoot) {
        Type monitorType = null;
        foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            monitorType = assembly.GetType("LocalCamera.HostLogcatMonitor", false);
            if (monitorType != null) break;
        }
        var stateType = monitorType.GetNestedType("State", BindingFlags.NonPublic);
        var constructor = stateType.GetConstructor(
            BindingFlags.Instance | BindingFlags.NonPublic, null, new[] { typeof(string) }, null);
            var read = monitorType.GetMethod("ReadLogcat", BindingFlags.Static | BindingFlags.NonPublic);
        var applyStop = stateType.GetMethod("ApplyStop", BindingFlags.Instance | BindingFlags.NonPublic);
        var statePath = System.IO.Path.Combine(tempRoot,
            "host-monitor-read-" + Guid.NewGuid().ToString("N") + ".json");
        var state = constructor.Invoke(new object[] { statePath });
        try {
            if (requestStop) applyStop.Invoke(state, null);
             using (var stream = new System.IO.MemoryStream(bytes))
                read.Invoke(null, new object[] { stream, state });
            return new[] { "", "" };
        } catch (TargetInvocationException exception) {
            return new[] { exception.InnerException.GetType().Name, exception.InnerException.Message };
        } finally {
            if (System.IO.File.Exists(statePath)) System.IO.File.Delete(statePath);
            if (System.IO.File.Exists(statePath + ".tmp")) System.IO.File.Delete(statePath + ".tmp");
        }
    }
    public static string[] ReadBinaryBytes(byte[] bytes, bool requestStop, string tempRoot) {
        Type monitorType = null;
        foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            monitorType = assembly.GetType("LocalCamera.HostLogcatMonitor", false);
            if (monitorType != null) break;
        }
        var stateType = monitorType.GetNestedType("State", BindingFlags.NonPublic);
        var constructor = stateType.GetConstructor(BindingFlags.Instance | BindingFlags.NonPublic,
            null, new[] { typeof(string) }, null);
        var read = monitorType.GetMethod("ReadBinaryLogcat", BindingFlags.Static | BindingFlags.NonPublic);
        var applyStop = stateType.GetMethod("ApplyStop", BindingFlags.Instance | BindingFlags.NonPublic);
        var writeStatus = stateType.GetMethod("WriteStatus", BindingFlags.Instance | BindingFlags.NonPublic);
        var statePath = System.IO.Path.Combine(tempRoot, "host-monitor-binary-" + Guid.NewGuid().ToString("N") + ".json");
        var state = constructor.Invoke(new object[] { statePath });
        try {
            if (requestStop) applyStop.Invoke(state, null);
            string errorType="", errorMessage="";
            try { using (var stream = new System.IO.MemoryStream(bytes))
                      read.Invoke(null, new object[] { stream, state }); }
            catch (TargetInvocationException e) { errorType=e.InnerException.GetType().Name; errorMessage=e.InnerException.Message; }
            writeStatus.Invoke(state, null);
            return new[] { errorType, errorMessage, System.IO.File.ReadAllText(statePath) };
        } finally {
            if (System.IO.File.Exists(statePath)) System.IO.File.Delete(statePath);
            if (System.IO.File.Exists(statePath + ".tmp")) System.IO.File.Delete(statePath + ".tmp");
        }
    }
    public static Exception Classify(bool processExited, System.Threading.Tasks.Task output,
                                     System.Threading.Tasks.Task control) {
        var type = Type.GetType("LocalCamera.HostLogcatMonitor, " +
            typeof(HostMonitorFailureMetadataInvoker).Assembly.GetName().Name);
        if (type == null) {
            foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
                type = assembly.GetType("LocalCamera.HostLogcatMonitor", false);
                if (type != null) break;
            }
        }
        var method = type == null ? null : type.GetMethod("ClassifyPrematureEnd",
            BindingFlags.Static | BindingFlags.NonPublic);
        if (method == null) throw new InvalidOperationException("monitor_classifier_missing");
        return (Exception)method.Invoke(null, new object[] { processExited, output, control });
    }
    public static void Write(string statePath, string phase, Exception exception) {
        Type monitorType = null;
        foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            monitorType = assembly.GetType("LocalCamera.HostLogcatMonitor", false);
            if (monitorType != null) break;
        }
        if (monitorType == null) throw new InvalidOperationException("monitor_type_not_found");
        var stateType = monitorType.GetNestedType("State", BindingFlags.NonPublic);
        if (stateType == null) throw new InvalidOperationException("monitor_state_type_not_found");
        var constructor = stateType.GetConstructor(
            BindingFlags.Instance | BindingFlags.NonPublic, null, new[] { typeof(string) }, null);
        var writer = stateType.GetMethod("WriteFailureDiagnostic",
            BindingFlags.Instance | BindingFlags.NonPublic);
        if (constructor == null || writer == null)
            throw new InvalidOperationException("monitor_diagnostic_reflection_contract_missing");
        var state = constructor.Invoke(new object[] { statePath });
        writer.Invoke(state, new object[] { phase, exception });
    }
}
'@

Add-Type -TypeDefinition @'
using System;
using System.Buffers.Binary;
public static class HostMonitorBinaryFixture {
  public static byte[] Frame(int pid, byte priority, string tag, string message, bool terminal=true) {
    var t=System.Text.Encoding.UTF8.GetBytes(tag+"\0"+message);
    var p=new byte[1+t.Length+(terminal?1:0)]; p[0]=priority; Array.Copy(t,0,p,1,t.Length);
    var b=new byte[28+p.Length]; BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(0,2),(ushort)p.Length);
    BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(2,2),28); BinaryPrimitives.WriteInt32LittleEndian(b.AsSpan(4,4),pid);
    BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(20,4),0); Array.Copy(p,0,b,28,p.Length); return b;
  }
  public static byte[] MaxPayloadWithoutNul(int pid, byte priority, string tag, string messagePrefix) {
    var t=System.Text.Encoding.UTF8.GetBytes(tag+"\0"+messagePrefix);
    if (t.Length >= 4068) throw new ArgumentException("payload_prefix_too_long");
    var p=new byte[4068]; p[0]=priority; Array.Copy(t,0,p,1,t.Length);
    for (var i=1+t.Length;i<p.Length;i++) p[i]=0x58;
    var b=new byte[28+p.Length]; BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(0,2),4068);
    BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(2,2),28); BinaryPrimitives.WriteInt32LittleEndian(b.AsSpan(4,4),pid);
    BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(20,4),0); Array.Copy(p,0,b,28,p.Length); return b;
  }
  public static byte[] Join(params byte[][] items) {
    var m=new System.IO.MemoryStream(); foreach(var b in items)m.Write(b,0,b.Length); return m.ToArray();
  }
}
'@
$markerFrame = [HostMonitorBinaryFixture]::Frame(4242,4,'DeepLinkDispatchTest',
    'LT302_MARKER:6f8d2a10-473b-4f57-9ce1-4ae883c32201')
$benignLossWordsFrame = [HostMonitorBinaryFixture]::Frame(4242,4,'Other','chatty dropped overrun')
$chattyTagFrame = [HostMonitorBinaryFixture]::Frame(4242,4,'chatty','dropped 1')
$maxPayloadFrame = [HostMonitorBinaryFixture]::MaxPayloadWithoutNul(4242,4,'Other','ordinary payload ')
$maxPayloadMarkerFrame = [HostMonitorBinaryFixture]::MaxPayloadWithoutNul(
    4242,4,'DeepLinkDispatchTest','LT302_MARKER:truncated')
$errorFrame = [HostMonitorBinaryFixture]::Frame(4242,6,'Other','error')
$foreignFrame = [HostMonitorBinaryFixture]::Frame(77,7,'Other','ignored')
$partialHeader = [byte[]]::new(9)
$partialPayload = [HostMonitorBinaryFixture]::Frame(4242,4,'Other','payload')
$partialPayload = $partialPayload[0..($partialPayload.Length-2)]
$badHeader = [HostMonitorBinaryFixture]::Frame(4242,4,'Other','bad')
$badHeader[2] = 27
foreach ($vector in @(
    @{ Name='PARTIAL_HEADER_STOP'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame,$errorFrame,$partialHeader); Stop=$true; Expected='' },
    @{ Name='PARTIAL_PAYLOAD_STOP'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame,$errorFrame,$partialPayload); Stop=$true; Expected='' },
    @{ Name='PARTIAL_HEADER_NO_STOP'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame,$errorFrame,$partialHeader); Stop=$false; Expected='logcat-stream-ended' },
    @{ Name='PARTIAL_PAYLOAD_NO_STOP'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame,$errorFrame,$partialPayload); Stop=$false; Expected='logcat-stream-ended' },
    @{ Name='INVALID_HEADER_WITH_STOP'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame,$badHeader); Stop=$true; Expected='logcat-record-invalid' },
    @{ Name='MISSING_TERMINAL_NUL'; Bytes=[HostMonitorBinaryFixture]::Frame(4242,4,'Other','bad',$false); Stop=$true; Expected='logcat-record-invalid' },
    @{ Name='MAX_PAYLOAD_INVALID_MARKER'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame,$maxPayloadMarkerFrame); Stop=$true; Expected='logcat-record-invalid' },
    @{ Name='CHATTTY_TAG_LOSS'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame,$chattyTagFrame); Stop=$true; Expected='logcat-loss-indicator' },
    @{ Name='EOF_WITHOUT_STOP'; Bytes=[HostMonitorBinaryFixture]::Join($markerFrame); Stop=$false; Expected='logcat-stream-ended' }
)) {
    $r=[HostMonitorFailureMetadataInvoker]::ReadBinaryBytes($vector.Bytes,$vector.Stop,$tempRoot)
    if ($r[1] -cne $vector.Expected) { throw "binary_vector_failed_$($vector.Name)" }
}
$maxPayloadAccepted = [HostMonitorFailureMetadataInvoker]::ReadBinaryBytes(
    [HostMonitorBinaryFixture]::Join($markerFrame,$maxPayloadFrame),$true,$tempRoot)
if ($maxPayloadAccepted[0] -or $maxPayloadAccepted[1] -or
    $maxPayloadAccepted[2] -notmatch '"markerSeen":true' -or
    $maxPayloadAccepted[2] -notmatch '"errorCount":0') {
    throw 'binary_max_payload_without_nul_rejected'
}
$benignLossWords = [HostMonitorFailureMetadataInvoker]::ReadBinaryBytes(
    [HostMonitorBinaryFixture]::Join($markerFrame,$benignLossWordsFrame),$true,$tempRoot)
if ($benignLossWords[0] -or $benignLossWords[1] -or
    $benignLossWords[2] -notmatch '"markerSeen":true' -or
    $benignLossWords[2] -notmatch '"errorCount":0') {
    throw 'binary_benign_loss_words_rejected'
}
$validFlow = [HostMonitorFailureMetadataInvoker]::ReadBinaryBytes(
    [HostMonitorBinaryFixture]::Join($markerFrame,$errorFrame,$foreignFrame),$true,$tempRoot)
if ($validFlow[0] -or $validFlow[1] -or $validFlow[2] -notmatch '"markerSeen":true' -or
    $validFlow[2] -notmatch '"errorCount":1' -or $validFlow[2] -notmatch '"monitorHealthy":true') {
    throw 'binary_valid_flow_state_failed'
}
$foreignErrors = [HostMonitorFailureMetadataInvoker]::ReadBinaryBytes(
    [HostMonitorBinaryFixture]::Join($markerFrame,$foreignFrame),$true,$tempRoot)
if ($foreignErrors[0] -or $foreignErrors[1] -or $foreignErrors[2] -notmatch '"errorCount":0') {
    throw 'binary_foreign_error_count_failed'
}
$duplicate = [HostMonitorFailureMetadataInvoker]::ReadBinaryBytes(
    [HostMonitorBinaryFixture]::Join($markerFrame,$markerFrame),$true,$tempRoot)
if ($duplicate[2] -notmatch '"markerSeen":true' -or
    $duplicate[2] -notmatch '"monitorHealthy":false' -or
    $duplicate[2] -notmatch '"failure":"logcat-record-invalid"') {
    throw 'binary_duplicate_marker_failed'
}
$partialPayloadStop = [HostMonitorFailureMetadataInvoker]::ReadBinaryBytes(
    [HostMonitorBinaryFixture]::Join($markerFrame,$errorFrame,$partialPayload),$true,$tempRoot)
if ($partialPayloadStop[0] -or $partialPayloadStop[1] -or $partialPayloadStop[2] -notmatch '"errorCount":1') {
    throw 'binary_partial_payload_stop_state_failed'
}
$syntheticPayload = 'PRIVATE synthetic URI serial=secret://not-for-output'
$headerResult = [HostMonitorFailureMetadataInvoker]::ProcessLine('--------- beginning of main', $tempRoot)
if ($headerResult[0] -cne '' -or $headerResult[1] -cne '') {
    throw 'logcat_header_rejected'
}
$nonBriefCases = @(
    @{ line=''; message='logcat-non-brief-empty'; code='LOGCAT_NON_BRIEF_EMPTY' },
    @{ line='--------- beginning of system'; message='logcat-non-brief-buffer-header'; code='LOGCAT_NON_BRIEF_BUFFER_HEADER' },
    @{ line="`tPRIVATE synthetic URI serial=secret://not-for-output"; message='logcat-non-brief-indented'; code='LOGCAT_NON_BRIEF_INDENTED' },
    @{ line="PRIVATE`u{FFFD} synthetic URI serial=secret://not-for-output"; message='logcat-non-brief-replacement-char'; code='LOGCAT_NON_BRIEF_REPLACEMENT_CHAR' }
)
foreach ($case in $nonBriefCases) {
    $result = [HostMonitorFailureMetadataInvoker]::ProcessLine($case.line, $tempRoot)
    if ($result[0] -cne 'InvalidDataException' -or $result[1] -cne $case.message -or
        $result[2] -notmatch '"monitorHealthy":false' -or
        $result[2] -notmatch '"failure":"logcat-record-invalid"' -or
        ($case.line.Length -gt 0 -and $result[2].Contains($case.line)) -or $result[2].Contains('PRIVATE') -or
        $result[2].Contains('secret://') -or $result[2].Contains('serial=')) {
        throw 'non_brief_line_classification_changed'
    }
}
$briefShapeInvalidCases = @(
    @{ name='priority-outside-set'; line="X/Tag(1): $syntheticPayload"; message='logcat-brief-priority-invalid'; code='LOGCAT_BRIEF_PRIORITY_INVALID' },
    @{ name='slash-missing'; line="I Tag(1): $syntheticPayload"; message='logcat-brief-slash-missing'; code='LOGCAT_BRIEF_SLASH_MISSING' },
    @{ name='tag-missing'; line="I/ $syntheticPayload"; message='logcat-brief-tag-missing'; code='LOGCAT_BRIEF_TAG_MISSING' },
    @{ name='tag-empty'; line="I/(1): $syntheticPayload"; message='logcat-brief-tag-empty'; code='LOGCAT_BRIEF_TAG_EMPTY' },
    @{ name='tag-whitespace'; line="I/Bad Tag(1): $syntheticPayload"; message='logcat-brief-tag-whitespace'; code='LOGCAT_BRIEF_TAG_WHITESPACE' },
    @{ name='tag-tab'; line="I/Bad`tTag(1): $syntheticPayload"; message='logcat-brief-tag-whitespace'; code='LOGCAT_BRIEF_TAG_WHITESPACE' },
    @{ name='padding-short'; line="I/Tag   (1): $syntheticPayload"; message='logcat-brief-tag-whitespace'; code='LOGCAT_BRIEF_TAG_WHITESPACE' },
    @{ name='padding-too-long'; line="I/Tag      (1): $syntheticPayload"; message='logcat-brief-tag-whitespace'; code='LOGCAT_BRIEF_TAG_WHITESPACE' },
    @{ name='padding-tab'; line="I/Tag`t   (1): $syntheticPayload"; message='logcat-brief-tag-whitespace'; code='LOGCAT_BRIEF_TAG_WHITESPACE' },
    @{ name='tag-parenthesis'; line="I/Bad)Tag(1): $syntheticPayload"; message='logcat-brief-tag-parenthesis'; code='LOGCAT_BRIEF_TAG_PARENTHESIS' },
    @{ name='pid-missing'; line="I/Tag(): $syntheticPayload"; message='logcat-brief-pid-missing'; code='LOGCAT_BRIEF_PID_MISSING' },
    @{ name='pid-nonnumeric'; line="I/Tag(pid): $syntheticPayload"; message='logcat-brief-pid-nonnumeric'; code='LOGCAT_BRIEF_PID_NONNUMERIC' },
    @{ name='closing-separator-invalid'; line="I/Tag(1]: $syntheticPayload"; message='logcat-brief-separator-invalid'; code='LOGCAT_BRIEF_SEPARATOR_INVALID' },
    @{ name='colon-space-missing'; line="I/Tag(1):$syntheticPayload"; message='logcat-brief-separator-invalid'; code='LOGCAT_BRIEF_SEPARATOR_INVALID' }
)
foreach ($case in $briefShapeInvalidCases) {
    $result = [HostMonitorFailureMetadataInvoker]::ProcessLine($case.line, $tempRoot)
    if ($result[0] -cne 'InvalidDataException' -or
        $result[1] -cne $case.message -or
        $result[2] -notmatch '"monitorHealthy":false' -or
        $result[2] -notmatch '"failure":"logcat-record-invalid"' -or
        $result[2].Contains($case.line) -or $result[2].Contains('PRIVATE') -or
        $result[2].Contains('secret://') -or $result[2].Contains('serial=')) {
        throw ('brief_shape_non_brief_contract_changed:' + $case.name)
    }
}
$briefValidResult = [HostMonitorFailureMetadataInvoker]::ProcessLine(
    'I/SyntheticTag(1): synthetic-safe', $tempRoot)
if ($briefValidResult[0] -cne '' -or $briefValidResult[1] -cne '' -or
    ($briefValidResult[2] -and $briefValidResult[2] -notmatch '"monitorHealthy":true')) {
    throw 'brief_valid_record_rejected'
}
$ascii = [Text.Encoding]::ASCII
$readLogcatCases = @(
    @{ name='lf-valid-parentheses'; bytes=$ascii.GetBytes("I/ParenTag(1): value (safe)`n"); stop=$true; type=''; message='' },
    @{ name='crlf-padded-valid'; bytes=$ascii.GetBytes("I/Tag     (1): synthetic-safe`r`n"); stop=$true; type=''; message='' },
    @{ name='empty-line'; bytes=$ascii.GetBytes("`n"); stop=$false; type='InvalidDataException'; message='logcat-non-brief-empty' },
    @{ name='fragment-with-stop'; bytes=$ascii.GetBytes('I/Tag(1): fragment'); stop=$true; type='InvalidDataException'; message='logcat-stream-ended' },
    @{ name='eof-without-stop'; bytes=$ascii.GetBytes(''); stop=$false; type='InvalidDataException'; message='logcat-stream-ended' },
    @{ name='non-ascii-unrecognized'; bytes=[byte[]]@(0x58,0x2f,0x54,0x61,0x67,0x28,0x31,0x29,0x3a,0x20,0xff,0x0a); stop=$false; type='InvalidDataException'; message='logcat-non-brief-replacement-char' },
    @{ name='utf8-replacement-in-pid-structure'; bytes=[byte[]]@(0x49,0x2f,0x54,0x61,0x67,0x28,0x31,0xc3,0xa9,0x29,0x3a,0x20,0x76,0x61,0x6c,0x75,0x65,0x0a); stop=$false; type='InvalidDataException'; message='logcat-non-brief-replacement-char' },
    @{ name='utf8-replacement-in-brief-payload'; bytes=[byte[]]@(0x49,0x2f,0x54,0x61,0x67,0x28,0x31,0x29,0x3a,0x20,0xc3,0xa9,0x0a); stop=$true; type=''; message='' },
    @{ name='utf8-replacement-after-invalid-pid-separator'; bytes=[byte[]]@(0x49,0x2f,0x54,0x61,0x67,0x28,0x31,0x5d,0x3a,0x20,0xc3,0xa9,0x0a); stop=$false; type='InvalidDataException'; message='logcat-non-brief-replacement-char' },
    @{ name='ambiguous-parenthesis'; bytes=$ascii.GetBytes("I/Bad)Tag(1): synthetic-safe`n"); stop=$false; type='InvalidDataException'; message='logcat-brief-tag-parenthesis' },
    @{ name='separator-close-paren-invalid'; bytes=$ascii.GetBytes("I/Tag(1]: synthetic-safe`n"); stop=$false; type='InvalidDataException'; message='logcat-brief-separator-invalid' },
    @{ name='separator-colon-missing'; bytes=$ascii.GetBytes("I/Tag(1) synthetic-safe`n"); stop=$false; type='InvalidDataException'; message='logcat-brief-separator-invalid' },
    @{ name='separator-space-missing'; bytes=$ascii.GetBytes("I/Tag(1):synthetic-safe`n"); stop=$false; type='InvalidDataException'; message='logcat-brief-separator-invalid' },
     # AOSP Android 13 android-13.0.0_r1/liblog/logprint.cpp:1572-1579
     # formats brief as "%c/%-8.*s(%s%5d): " (empty uid here). This is a
     # possible formatter output for synthetic input, not an attribution to Samsung.
     @{ name='numeric-parenthesis-structural-variant'; bytes=$ascii.GetBytes("I/Tag(123)(  456): synthetic-safe`n"); stop=$false; type='InvalidDataException'; message='logcat-brief-separator-invalid' },
    @{ name='separator-truncated-after-pid'; bytes=$ascii.GetBytes("I/Tag(1`n"); stop=$false; type='InvalidDataException'; message='logcat-brief-separator-invalid' }
)
foreach ($case in $readLogcatCases) {
    $actual = [HostMonitorFailureMetadataInvoker]::ReadBytes($case.bytes, $case.stop, $tempRoot)
    if ($actual[0] -cne $case.type -or $actual[1] -cne $case.message) {
        throw ('read_logcat_case_changed:' + $case.name)
    }
}
Write-Output '[offline] production ReadLogcat synthetic stream cases passed'
$multiParenBase = 'I/Tag(1): synthetic-safe'
$multiParenInsertions = @('(', ')')
$multiParenAllowedOutcomes = @(
    'accepted',
    'logcat-brief-priority-invalid',
    'logcat-brief-slash-missing',
    'logcat-brief-tag-empty',
    'logcat-brief-tag-parenthesis',
    'logcat-brief-pid-missing',
    'logcat-brief-pid-nonnumeric',
    'logcat-brief-separator-invalid'
)
$multiParenExpectedOutcomes = @{
    'accepted' = 480
    'logcat-brief-priority-invalid' = 100
    'logcat-brief-slash-missing' = 96
    'logcat-brief-tag-empty' = 46
    'logcat-brief-tag-parenthesis' = 172
    'logcat-brief-pid-missing' = 41
    'logcat-brief-pid-nonnumeric' = 161
    'logcat-brief-separator-invalid' = 204
}
$multiParenOutcomes = @{}
$multiParenCases = 0
for ($first = 0; $first -le $multiParenBase.Length; $first++) {
    for ($second = $first; $second -le $multiParenBase.Length; $second++) {
        foreach ($firstParen in $multiParenInsertions) {
            foreach ($secondParen in $multiParenInsertions) {
                $line = $multiParenBase.Substring(0, $first) + $firstParen +
                    $multiParenBase.Substring($first, $second - $first) + $secondParen +
                    $multiParenBase.Substring($second)
                $actual = [HostMonitorFailureMetadataInvoker]::ReadBytes(
                    $ascii.GetBytes($line + "`n"), $true, $tempRoot)
                if ($actual[0] -cnotin @('', 'InvalidDataException')) {
                    throw 'read_logcat_multi_parenthesis_exception_type_changed'
                }
                $outcome = if ($actual[0]) { $actual[1] } else { 'accepted' }
                if ($outcome -ceq 'logcat-non-brief-other') {
                    throw 'read_logcat_multi_parenthesis_reached_other'
                }
                if ($outcome -cnotin $multiParenAllowedOutcomes) {
                    throw 'read_logcat_multi_parenthesis_unexpected_outcome'
                }
                if (-not $multiParenOutcomes.ContainsKey($outcome)) {
                    $multiParenOutcomes[$outcome] = 0
                }
                $multiParenOutcomes[$outcome]++
                $multiParenCases++
            }
        }
    }
}
if ($multiParenCases -ne (4 * (($multiParenBase.Length + 1) * ($multiParenBase.Length + 2) / 2)) -or
    $multiParenOutcomes.Count -ne $multiParenExpectedOutcomes.Count) {
    throw 'read_logcat_multi_parenthesis_sweep_incomplete'
}
foreach ($outcome in $multiParenExpectedOutcomes.Keys) {
    if ($multiParenOutcomes[$outcome] -ne $multiParenExpectedOutcomes[$outcome]) {
        throw 'read_logcat_multi_parenthesis_outcome_count_changed'
    }
}
Write-Output ('[offline] production ReadLogcat two-parenthesis insertion sweep passed; cases=' +
    $multiParenCases + '; outcomes=' + ($multiParenOutcomes | ConvertTo-Json -Compress))
$briefPaddedResult = [HostMonitorFailureMetadataInvoker]::ProcessLine(
    'I/Tag     (1): synthetic-safe', $tempRoot)
if ($briefPaddedResult[0] -cne '' -or $briefPaddedResult[1] -cne '' -or
    ($briefPaddedResult[2] -and $briefPaddedResult[2] -notmatch '"monitorHealthy":true')) {
    throw 'android_brief_padded_record_rejected'
}
$syntheticMarker = 'I/DeepLinkDispatchTest( 123): LT302_MARKER:123e4567-e89b-42d3-a456-426614174000'
$briefPaddedSequence = [HostMonitorFailureMetadataInvoker]::ProcessLines(@(
    $syntheticMarker,
    'E/Tag     ( 123): synthetic-safe',
    'F/Tag     ( 123): synthetic-safe',
    'E/Tag     ( 124): synthetic-safe'
), $tempRoot)
$briefPaddedStatus = ConvertFrom-Json -InputObject $briefPaddedSequence[2]
if ($briefPaddedSequence[0] -cne '' -or $briefPaddedSequence[1] -cne '' -or
    -not $briefPaddedStatus.markerSeen -or $briefPaddedStatus.errorCount -ne 2) {
    throw 'android_brief_padded_error_count_changed'
}
$briefEightCharTag = [HostMonitorFailureMetadataInvoker]::ProcessLine(
    'I/Eight888(1): synthetic-safe', $tempRoot)
if ($briefEightCharTag[0] -cne '' -or $briefEightCharTag[1] -cne '') {
    throw 'un-padded_eight_character_tag_rejected'
}
$briefInvalidResult = [HostMonitorFailureMetadataInvoker]::ProcessLine(
    'I/DeepLinkDispatchTest(1): LT302_MARKER:bad', $tempRoot)
if ($briefInvalidResult[0] -cne 'InvalidDataException' -or
    $briefInvalidResult[1] -cne 'logcat-record-invalid') {
    throw 'brief_invalid_record_classification_changed'
}
Write-Output '[offline] production logcat line classification passed'
$completedOutput = [Threading.Tasks.Task]::CompletedTask
$completedControl = [Threading.Tasks.Task]::CompletedTask
$faultOutput = [Threading.Tasks.Task]::FromException([IO.IOException]::new('logcat-stream-ended'))
$faultControl = [Threading.Tasks.Task]::FromException([IO.IOException]::new('start-handshake-timeout'))
$canceledSource = [Threading.CancellationTokenSource]::new()
$canceledSource.Cancel()
$canceledTask = [Threading.Tasks.Task]::FromCanceled($canceledSource.Token)
foreach ($case in @(
    @{ exited=$true; output=$completedOutput; control=$completedControl; type='IOException'; message='monitor-process-exited-before-stop' },
    @{ exited=$false; output=$faultOutput; control=$completedControl; type='IOException'; message='logcat-stream-ended' },
    @{ exited=$false; output=$completedOutput; control=$completedControl; type='IOException'; message='logcat-output-ended-before-stop' },
    @{ exited=$false; output=$completedOutput; control=$faultControl; type='IOException'; message='logcat-output-ended-before-stop' }
)) {
    $classified = [HostMonitorFailureMetadataInvoker]::Classify(
        $case.exited, $case.output, $case.control)
    if ($classified.GetType().Name -cne $case.type -or $classified.Message -cne $case.message) {
        throw 'premature_end_classifier_contract_failed'
    }
}
$pendingOutput = [Threading.Tasks.TaskCompletionSource[object]]::new()
foreach ($case in @(
    @{ control=$faultControl; type='IOException'; message='start-handshake-timeout' },
    @{ control=$completedControl; type='IOException'; message='monitor-control-ended-before-stop' },
    @{ control=$canceledTask; type='IOException'; message='monitor-control-canceled-before-stop' }
)) {
    $classified = [HostMonitorFailureMetadataInvoker]::Classify(
        $false, $pendingOutput.Task, $case.control)
    if ($classified.GetType().Name -cne $case.type -or $classified.Message -cne $case.message) {
        throw 'control_end_classifier_contract_failed'
    }
}
foreach ($case in @(
    @{ output=$canceledTask; control=$completedControl; message='logcat-output-canceled-before-stop' },
    @{ output=$pendingOutput.Task; control=$pendingOutput.Task; message='monitor-ended-before-stop' }
)) {
    $classified = [HostMonitorFailureMetadataInvoker]::Classify(
        $false, $case.output, $case.control)
    if ($classified.GetType().Name -cne 'IOException' -or
        $classified.Message -cne $case.message) {
        throw 'premature_end_fallback_contract_failed'
    }
}
Write-Output '[offline] premature-end classifier cases passed'
$writerTestDirectory = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($writerTestDirectory)
$writerStatePath = Join-Path $writerTestDirectory 'state.json'
$writerDiagnosticPath = "$writerStatePath.diagnostic.json"
try {
    foreach ($case in @(
         @{ message='logcat-stream-ended'; expected='LOGCAT_STREAM_ENDED'; type='IOException' },
         @{ message='logcat-non-brief-empty'; expected='LOGCAT_NON_BRIEF_EMPTY'; type='InvalidDataException' },
          @{ message='logcat-non-brief-buffer-header'; expected='LOGCAT_NON_BRIEF_BUFFER_HEADER'; type='InvalidDataException' },
          @{ message='logcat-non-brief-indented'; expected='LOGCAT_NON_BRIEF_INDENTED'; type='InvalidDataException' },
          @{ message='logcat-non-brief-replacement-char'; expected='LOGCAT_NON_BRIEF_REPLACEMENT_CHAR'; type='InvalidDataException' },
           @{ message='logcat-non-brief-other'; expected='LOGCAT_NON_BRIEF_OTHER'; type='InvalidDataException' },
          @{ message='logcat-brief-priority-invalid'; expected='LOGCAT_BRIEF_PRIORITY_INVALID'; type='InvalidDataException' },
          @{ message='logcat-brief-slash-missing'; expected='LOGCAT_BRIEF_SLASH_MISSING'; type='InvalidDataException' },
          @{ message='logcat-brief-tag-missing'; expected='LOGCAT_BRIEF_TAG_MISSING'; type='InvalidDataException' },
          @{ message='logcat-brief-tag-empty'; expected='LOGCAT_BRIEF_TAG_EMPTY'; type='InvalidDataException' },
        @{ message='logcat-brief-tag-whitespace'; expected='LOGCAT_BRIEF_TAG_WHITESPACE'; type='InvalidDataException' },
          @{ message='logcat-brief-tag-parenthesis'; expected='LOGCAT_BRIEF_TAG_PARENTHESIS'; type='InvalidDataException' },
          @{ message='logcat-brief-pid-missing'; expected='LOGCAT_BRIEF_PID_MISSING'; type='InvalidDataException' },
          @{ message='logcat-brief-pid-nonnumeric'; expected='LOGCAT_BRIEF_PID_NONNUMERIC'; type='InvalidDataException' },
          @{ message='logcat-brief-separator-invalid'; expected='LOGCAT_BRIEF_SEPARATOR_INVALID'; type='InvalidDataException' },
        @{ message='monitor-process-exited-before-stop'; expected='MONITOR_PROCESS_EXITED_BEFORE_STOP'; type='IOException' },
        @{ message='logcat-output-ended-before-stop'; expected='LOGCAT_OUTPUT_ENDED_BEFORE_STOP'; type='IOException' },
        @{ message='monitor-control-ended-before-stop'; expected='MONITOR_CONTROL_ENDED_BEFORE_STOP'; type='IOException' },
        @{ message='logcat-output-canceled-before-stop'; expected='LOGCAT_OUTPUT_CANCELED_BEFORE_STOP'; type='IOException' },
        @{ message='monitor-control-canceled-before-stop'; expected='MONITOR_CONTROL_CANCELED_BEFORE_STOP'; type='IOException' },
        @{ message='PRIVATE synthetic URI serial=secret://not-for-output'; expected='UNCLASSIFIED_EXCEPTION'; type='IOException' }
    )) {
        $exception = if ($case.type -ceq 'InvalidDataException') {
            [IO.InvalidDataException]::new($case.message)
        } else { [IO.IOException]::new($case.message) }
        [HostMonitorFailureMetadataInvoker]::Write($writerStatePath, 'monitor-run', $exception)
        if (-not [IO.File]::Exists($writerDiagnosticPath)) {
            throw 'production_writer_did_not_create_sidecar'
        }
        $jsonText = [IO.File]::ReadAllText($writerDiagnosticPath)
        $sidecar = ConvertFrom-Json -InputObject $jsonText
        $propertyNames = @($sidecar.PSObject.Properties.Name | Sort-Object)
        if (($propertyNames -join ',') -cne 'exceptionType,failureCode,phase,version' -or
            $sidecar.version -ne 1 -or $sidecar.phase -cne 'monitor-run' -or
            $sidecar.exceptionType -cne $case.type -or $sidecar.failureCode -cne $case.expected) {
            throw 'production_writer_sidecar_contract_failed'
        }
        if ($jsonText.Contains($case.message) -or $jsonText.Contains('secret://') -or
            $jsonText.Contains('serial=') -or $jsonText.Contains('PRIVATE')) {
            throw 'production_writer_message_leaked'
        }
        Remove-Item -LiteralPath $writerDiagnosticPath -Force
    }
} finally {
    if ([IO.File]::Exists($writerDiagnosticPath)) {
        Remove-Item -LiteralPath $writerDiagnosticPath -Force
    }
    if ([IO.Directory]::Exists($writerTestDirectory)) {
        Remove-Item -LiteralPath $writerTestDirectory -Force -Recurse
    }
    if ([IO.File]::Exists($writerDiagnosticPath) -or
        [IO.Directory]::Exists($writerTestDirectory)) {
        throw 'production_writer_temp_cleanup_failed'
    }
}
Write-Output '[offline] production sidecar writer cases passed'

$script:monitorDiagnosticTempDirectory = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
$script:monitorDiagnostic = Join-Path $script:monitorDiagnosticTempDirectory 'monitor-diagnostic.json'
foreach ($name in $helpers) {
    $functionAst = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
            $node.Name -ceq $name
    }, $true)
    if (-not $functionAst) { throw 'diagnostic_helper_missing' }
    . ([scriptblock]::Create($functionAst.Extent.Text))
}

# Exercise the exact production ACK helpers with CLR tasks/readers; no wrapper
# body, process, device, or ADB setup is invoked.
Add-Type -TypeDefinition @'
using System.IO;
using System;
using System.Threading.Tasks;
public sealed class OfflineAckReader {
    public int Calls;
    public Task<string> Pending;
    public Task<string> ReadLineAsync() { Calls++; return Pending; }
}
public static class OfflineAckCompletion {
    public static Task CompleteAfterDelay(TaskCompletionSource<object> target, int delayMs) {
        if (target == null) throw new ArgumentNullException("target");
        if (delayMs < 0 || delayMs > 500) throw new ArgumentOutOfRangeException("delayMs");
        return Task.Run(async () => {
            await Task.Delay(delayMs).ConfigureAwait(false);
            target.TrySetResult(null);
        });
    }
}
'@
$pendingAck = [Threading.Tasks.TaskCompletionSource[string]]::new(
    [Threading.Tasks.TaskCreationOptions]::RunContinuationsAsynchronously)
$reader = [OfflineAckReader]::new()
$reader.Pending = $pendingAck.Task
$read1 = Ensure-HostMonitorAckRead $reader $null
$read2 = Ensure-HostMonitorAckRead $reader $read1
if (-not [object]::ReferenceEquals($read1, $read2) -or $reader.Calls -ne 1) {
    throw 'ack_read_must_be_single_pending_task'
}
$done = [Threading.Tasks.Task]::CompletedTask
$running = [Threading.Tasks.TaskCompletionSource[object]]::new(
    [Threading.Tasks.TaskCreationOptions]::RunContinuationsAsynchronously)
if (-not (Test-HostMonitorAckDecision 'CLEANED' $done 0)) { throw 'completed_ack_rejected' }
if ((Test-HostMonitorAckDecision 'INCOMPLETE' $done 0) -or
    (Test-HostMonitorAckDecision $null $done 0) -or
    (Test-HostMonitorAckDecision '' $done 0)) { throw 'invalid_ack_line_accepted' }
if (Test-HostMonitorAckDecision 'CLEANED' $running.Task 0) { throw 'pending_task_acknowledged' }
$zeroDeadlinePending = [Threading.Tasks.TaskCompletionSource[object]]::new(
    [Threading.Tasks.TaskCreationOptions]::RunContinuationsAsynchronously)
$deadlineClock = [Diagnostics.Stopwatch]::StartNew()
if (Test-HostMonitorAckDecision 'CLEANED' $zeroDeadlinePending.Task 0) {
    throw 'zero_remaining_acknowledged'
}
$deadlineClock.Stop()
if ($deadlineClock.ElapsedMilliseconds -gt 150) { throw 'zero_remaining_waited' }

$running.SetResult([object]$null)
if (-not (Test-HostMonitorAckDecision 'CLEANED' $running.Task 1000)) {
    throw 'completed_within_budget_ack_rejected'
}
$delayedAck = [Threading.Tasks.TaskCompletionSource[object]]::new(
    [Threading.Tasks.TaskCreationOptions]::RunContinuationsAsynchronously)
$delayWatchdog = [Threading.Tasks.Task]::Delay(1000)
$completionWorker = [OfflineAckCompletion]::CompleteAfterDelay($delayedAck, 30)
$waitClock = [Diagnostics.Stopwatch]::StartNew()
$waitAccepted = Test-HostMonitorAckDecision 'CLEANED' $delayedAck.Task 200
$waitClock.Stop()
if (-not $waitAccepted -or $waitClock.ElapsedMilliseconds -gt 500 -or
    -not $delayedAck.Task.IsCompleted -or $delayWatchdog.IsCompleted) {
    throw 'pending_ack_not_completed_within_budget'
}
[void]$completionWorker.GetAwaiter().GetResult()
if (-not $completionWorker.IsCompleted -or
    $completionWorker.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion) {
    throw 'ack_completion_worker_not_observed'
}
$faultedAckTask = [Threading.Tasks.Task]::FromException([IO.IOException]::new('read-fault'))
$canceledAckSource = [Threading.CancellationTokenSource]::new()
$canceledAckSource.Cancel()
foreach ($badTask in @($faultedAckTask, [Threading.Tasks.Task]::FromCanceled($canceledAckSource.Token))) {
    if (Test-HostMonitorAckDecision 'CLEANED' $badTask 0) { throw 'faulted_or_canceled_task_acknowledged' }
}
$readExceptionReader = [OfflineAckReader]::new()
$readExceptionReader.Pending = [Threading.Tasks.Task]::FromException[string]([IO.IOException]::new('read-fault'))
$failedRead = Ensure-HostMonitorAckRead $readExceptionReader $null
try { [void]$failedRead.GetAwaiter().GetResult(); throw 'read_exception_not_propagated' } catch [IO.IOException] { }
if ($failedRead.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) {
    throw 'read_exception_task_must_fault'
}
Write-Output '[offline] production ACK decision and single-read task behavior passed'
$safeAckValues = @(
    @{ value='CLEANED'; expected='CLEANED' },
    @{ value='INCOMPLETE'; expected='INCOMPLETE' },
    @{ value=$null; expected='EOF' },
    @{ value='PRIVATE serial=secret://x'; expected='other' }
)
foreach ($case in $safeAckValues) {
    if ((Get-SafeHandshakeAckLineClass $case.value) -cne $case.expected) {
        throw 'handshake_ack_line_classification_failed'
    }
}
if ((Get-SafeHandshakeAckLineClass 'pending') -cne 'other' -or
    (Get-SafeHandshakeAckLineClass 'faulted') -cne 'other') {
    throw 'handshake_ack_class_allowlist_failed'
}
foreach ($case in @(
    @{ task=$null; expected='not-started' },
    @{ task=$pendingAck.Task; expected='pending' },
    @{ task=[Threading.Tasks.Task]::CompletedTask; expected='ran-to-completion' },
    @{ task=$faultedAckTask; expected='faulted' }
)) {
    if ((Get-SafeHandshakeTaskStatus $case.task) -cne $case.expected) {
        throw 'handshake_task_status_classification_failed'
    }
}
if ((Get-SafeHandshakeExceptionType ([IO.IOException]::new('PRIVATE serial=secret://x'))) -cne 'IOException' -or
    (Get-SafeHandshakeExceptionType ([System.Security.SecurityException]::new('PRIVATE'))) -cne 'OtherException') {
    throw 'handshake_exception_type_not_sanitized'
}
$expectedHandshakeFields = @('stopRequestStarted','stopRequestSucceeded','stopRequestDurationMs',
    'stopRequestOutcome','stopExceptionType','ackReadStarted','ackReadCompleted','ackLineClass',
    'monitorTaskCompleted','monitorTaskStatus','ackDecision','statusReadAttempted','statusReadSucceeded',
    'statusReadOutcome','statusUpdateAttempted','statusUpdateSucceeded','statusUpdateOutcome','statusExceptionType')
$boolHandshakeFields = @('stopRequestStarted','stopRequestSucceeded','ackReadStarted','ackReadCompleted',
    'monitorTaskCompleted','statusReadAttempted','statusReadSucceeded','statusUpdateAttempted','statusUpdateSucceeded')
$metadataDirectory = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($metadataDirectory)
try {
    $handshake = New-HostMonitorHandshakeMetadata
    foreach ($name in $boolHandshakeFields) {
        if ($handshake[$name] -isnot [bool]) { throw 'handshake_factory_bool_type_invalid' }
    }
    if ($handshake.stopRequestDurationMs -isnot [long] -or $handshake.stopRequestDurationMs -lt 0 -or
        $handshake.stopRequestOutcome -cne 'not-started' -or
        $handshake.ackLineClass -cne 'pending' -or
        $handshake.monitorTaskStatus -cne 'not-started' -or
        $handshake.ackDecision -cne 'pending' -or
        $handshake.statusReadOutcome -cne 'not-attempted' -or
        $handshake.statusUpdateOutcome -cne 'not-attempted') {
        throw 'handshake_factory_default_invalid'
    }
    $handshake.stopRequestStarted=$true
    $handshake.stopRequestSucceeded=$true
    $handshake.stopRequestDurationMs=[long]17
    $handshake.stopRequestOutcome='acknowledged'
    $handshake.stopExceptionType='IOException'
    $handshake.ackReadStarted=$true
    $handshake.ackReadCompleted=$true
    $handshake.ackLineClass='CLEANED'
    $handshake.monitorTaskCompleted=$true
    $handshake.monitorTaskStatus='ran-to-completion'
    $handshake.ackDecision='accepted'
    $handshake.statusReadAttempted=$true
    $handshake.statusReadSucceeded=$true
    $handshake.statusReadOutcome='succeeded'
    $handshake.statusUpdateAttempted=$true
    $handshake.statusUpdateSucceeded=$true
    $handshake.statusUpdateOutcome='succeeded'
    $handshake.statusExceptionType=$null
    $handshakeJson = $handshake | ConvertTo-Json -Compress
    $handshakeRoundTrip = ConvertFrom-Json $handshakeJson
    if ((@($handshakeRoundTrip.PSObject.Properties.Name | Sort-Object) -join ',') -cne
        (($expectedHandshakeFields | Sort-Object) -join ',') -or
        $handshakeRoundTrip.stopRequestDurationMs -isnot [long] -or
        $handshakeRoundTrip.stopRequestDurationMs -lt 0 -or
        $handshakeRoundTrip.stopRequestOutcome -cnotin @('not-started','succeeded','acknowledged',
            'deadline','exception','already-sent','rejected') -or
        $handshakeRoundTrip.ackLineClass -cnotin @('CLEANED','INCOMPLETE','EOF','other','pending','faulted') -or
        $handshakeRoundTrip.monitorTaskStatus -cnotin @('not-started','pending','canceled','faulted',
            'ran-to-completion','other') -or
        $handshakeRoundTrip.ackDecision -cnotin @('pending','accepted','rejected','fault','timeout','already-sent') -or
        $handshakeRoundTrip.statusReadOutcome -cnotin @('not-attempted','succeeded','missing','invalid') -or
        $handshakeRoundTrip.statusUpdateOutcome -cnotin @('not-attempted','succeeded','exception') -or
        $handshakeRoundTrip.stopExceptionType -cnotin @('IOException','InvalidOperationException',
            'UnauthorizedAccessException','JsonReaderException','ArgumentException','ObjectDisposedException',
            'OtherException') -or
        $handshakeRoundTrip.statusExceptionType -ne $null -or
        $handshakeJson -match '(?i)(PRIVATE|serial=|secret://|192\.168\.|[a-z]:\\)') {
        throw 'handshake_summary_allowlist_invalid'
    }
    $fallbackSummary = New-HostMonitorFallbackSummary -Handshake $handshake -SummaryLabel 'host-logcat-smoke' `
        -StartedUtc ([DateTime]::UtcNow) -FinishedUtc ([DateTime]::UtcNow) -ElapsedSeconds 1.25 `
        -HardDeadlineSeconds 120 -IdleDeadlineSeconds 90
    $fallbackJson = $fallbackSummary | ConvertTo-Json -Depth 5 -Compress
    if ($fallbackSummary.exitCode -ne 125 -or $fallbackSummary.cleanupVerified -ne $false -or
        $fallbackSummary.monitor -ne $null -or
        $fallbackSummary.monitorHandshake.stopRequestDurationMs -ne 17 -or
        $fallbackJson.Length -gt 8192 -or
        $fallbackJson -match '(?i)(PRIVATE|serial=|secret://|192\.168\.|[a-z]:\\)') {
        throw 'handshake_fallback_summary_contract_failed'
    }

    $monitorStatus = Join-Path $metadataDirectory 'status.json'
    $monitorHandshake = New-HostMonitorHandshakeMetadata
    $monitorLastSequence = -1L
    $monitorSequenceChangedUtc = [DateTime]::UtcNow
    if ($null -ne (Read-HostMonitorStatus) -or
        -not $monitorHandshake.statusReadAttempted -or $monitorHandshake.statusReadSucceeded -or
        $monitorHandshake.statusReadOutcome -cne 'missing') {
        throw 'status_missing_metadata_contract_failed'
    }
    $validStatus = [ordered]@{
        cleanupAck=$false; errorCount=[long]0; failure=''; finished=$false
        heartbeatUtcTicks=[long][DateTime]::UtcNow.Ticks; lastRecordUtcTicks=[long]0
        markerSeen=$false; monitorHealthy=$true; sequence=[long]1; wrapperAck=$false
    }
    [IO.File]::WriteAllText($monitorStatus, ($validStatus | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
    $monitorHandshake = New-HostMonitorHandshakeMetadata
    $monitorLastSequence = -1L
    $monitorSequenceChangedUtc = [DateTime]::UtcNow
    $readStatus = Read-HostMonitorStatus
    if (-not $readStatus -or -not $monitorHandshake.statusReadAttempted -or
        -not $monitorHandshake.statusReadSucceeded -or
        $monitorHandshake.statusReadOutcome -cne 'succeeded') {
        throw 'status_valid_metadata_contract_failed'
    }
    $readStatus | Add-Member -NotePropertyName wrapperAck -NotePropertyValue $true -Force
    $readStatus.sequence = [long]$readStatus.sequence + 1
    $monitorHandshake = New-HostMonitorHandshakeMetadata
    if (-not (Write-HostMonitorStatusWithAck $readStatus) -or
        -not $monitorHandshake.statusUpdateAttempted -or
        -not $monitorHandshake.statusUpdateSucceeded -or
        $monitorHandshake.statusUpdateOutcome -cne 'succeeded') {
        throw 'status_update_success_metadata_contract_failed'
    }
    $monitorStatus = Join-Path $metadataDirectory 'missing-parent\\status.json'
    $monitorHandshake = New-HostMonitorHandshakeMetadata
    try { [void](Write-HostMonitorStatusWithAck $readStatus); throw 'status_update_failure_not_propagated' }
    catch {
        if ($_.Exception.Message -ceq 'status_update_failure_not_propagated') { throw }
    }
    if (-not $monitorHandshake.statusUpdateAttempted -or $monitorHandshake.statusUpdateSucceeded -or
        $monitorHandshake.statusUpdateOutcome -cne 'exception' -or
        $monitorHandshake.statusExceptionType -notin @('IOException','InvalidOperationException',
            'UnauthorizedAccessException','JsonReaderException','ArgumentException','ObjectDisposedException',
            'OtherException')) {
        throw 'status_update_failure_metadata_contract_failed'
    }
    $monitorStatus = Join-Path $metadataDirectory 'status.json'
    [IO.File]::WriteAllText($monitorStatus, '{', [Text.UTF8Encoding]::new($false))
    $monitorHandshake = New-HostMonitorHandshakeMetadata
    $monitorLastSequence = -1L
    $monitorSequenceChangedUtc = [DateTime]::UtcNow
    try { [void](Read-HostMonitorStatus); throw 'status_invalid_not_propagated' }
    catch {
        if ($_.Exception.Message -ceq 'status_invalid_not_propagated') { throw }
    }
    if (-not $monitorHandshake.statusReadAttempted -or $monitorHandshake.statusReadSucceeded -or
        $monitorHandshake.statusReadOutcome -cne 'invalid' -or
        $monitorHandshake.statusExceptionType -notin @('IOException','InvalidOperationException',
            'UnauthorizedAccessException','JsonReaderException','ArgumentException','ObjectDisposedException',
            'OtherException')) {
        throw 'status_invalid_metadata_contract_failed'
    }
    Write-Output '[offline] production handshake factory, status flags and fallback summary passed'
} finally {
    if ([IO.Directory]::Exists($metadataDirectory)) {
        Remove-Item -LiteralPath $metadataDirectory -Force -Recurse -ErrorAction SilentlyContinue
    }
}

Add-Type -TypeDefinition @'
using System;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
public sealed class HostMonitorStatusWriteResult {
    public int Writes;
    public int Failures;
}
public static class HostMonitorStatusRaceWriter {
    public static object CreateAndWriteInitial(string path) {
        Type monitorType = null;
        foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            monitorType = assembly.GetType("LocalCamera.HostLogcatMonitor", false);
            if (monitorType != null) break;
        }
        if (monitorType == null) throw new InvalidOperationException("monitor_type_missing");
        var stateType = monitorType.GetNestedType("State", BindingFlags.NonPublic);
        var constructor = stateType.GetConstructor(BindingFlags.Instance | BindingFlags.NonPublic,
            null, new[] { typeof(string) }, null);
        var writer = stateType.GetMethod("WriteStatus", BindingFlags.Instance | BindingFlags.NonPublic);
        var state = constructor.Invoke(new object[] { path });
        writer.Invoke(state, null);
        return state;
    }
    public static Task<HostMonitorStatusWriteResult> Start(object state, int expectedWrites,
                                                            ManualResetEventSlim gate) {
        if (state == null || gate == null || expectedWrites != 128)
            throw new ArgumentException("status_race_arguments_invalid");
        var stateType = state.GetType();
        var writer = stateType.GetMethod("WriteStatus", BindingFlags.Instance | BindingFlags.NonPublic);
        if (writer == null) throw new InvalidOperationException("monitor_status_writer_missing");
        return Task.Run(() => {
            if (!gate.Wait(8000)) throw new TimeoutException("status_race_gate_timeout");
            var result = new HostMonitorStatusWriteResult();
            for (var i = 0; i < expectedWrites; i++) {
                try { writer.Invoke(state, null); result.Writes++; }
                catch { result.Failures++; }
                Thread.Sleep(3);
            }
            return result;
        });
    }
}
'@
$statusRaceDirectory = Join-Path $tempRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($statusRaceDirectory)
$statusRacePath = Join-Path $statusRaceDirectory 'status.json'
$statusRaceGate = [Threading.ManualResetEventSlim]::new($false)
try {
    $monitorStatus = $statusRacePath
    $monitorLastSequence = -1L
    $monitorSequenceChangedUtc = [DateTime]::UtcNow
    $monitorHandshake = New-HostMonitorHandshakeMetadata
    $expectedWrites = 128
    $raceState = [HostMonitorStatusRaceWriter]::CreateAndWriteInitial($statusRacePath)
    $writerTask = [HostMonitorStatusRaceWriter]::Start($raceState, $expectedWrites, $statusRaceGate)
    $raceClock = [Diagnostics.Stopwatch]::StartNew()
    $readFailures = 0
    $readSuccesses = 0
    $concurrentReadSuccesses = 0
    $lastRaceStatus = $null
    # While the CLR writer is gated, prove a real successful status read; then
    # release it and continue reading during its finite 128-write sequence.
    $candidate = Read-HostMonitorStatus
    if (-not $candidate) { throw 'status_replace_race_initial_read_failed' }
    $readSuccesses++
    $lastRaceStatus = $candidate
    if ($writerTask.IsCompleted) { throw 'status_replace_race_writer_not_pending' }
    $statusRaceGate.Set()
    while (-not $writerTask.IsCompleted -and $raceClock.ElapsedMilliseconds -lt 8000) {
         try {
            $candidate = Read-HostMonitorStatus
            if (-not $candidate) { $readFailures++ } else {
                $readSuccesses++
                $concurrentReadSuccesses++
                $lastRaceStatus = $candidate
            }
        } catch {
            $readFailures++
        }
    }
    $remainingRaceMs = 8000 - [int]$raceClock.ElapsedMilliseconds
    if ($remainingRaceMs -le 0 -or -not $writerTask.Wait($remainingRaceMs)) {
        throw 'status_replace_race_deadline'
    }
    $raceClock.Stop()
    $writerResult = $writerTask.GetAwaiter().GetResult()
    $monitorHandshake = New-HostMonitorHandshakeMetadata
    $monitorLastSequence = -1L
    $monitorSequenceChangedUtc = [DateTime]::UtcNow
    $lastRaceStatus = Read-HostMonitorStatus
    if ($writerResult.Writes -ne $expectedWrites -or $writerResult.Failures -ne 0 -or
        $readFailures -ne 0 -or $readSuccesses -lt 1 -or $concurrentReadSuccesses -lt 1 -or
        -not $lastRaceStatus -or
        $lastRaceStatus.sequence -ne ($expectedWrites + 1) -or
        -not $monitorHandshake.statusReadSucceeded -or
        $monitorHandshake.statusReadOutcome -cne 'succeeded') {
        throw 'status_replace_race_contract_failed'
    }
} finally {
    $writerStopped = $null -eq $writerTask -or $writerTask.IsCompleted
    if (-not $writerStopped) {
        $statusRaceGate.Set()
        try {
            $writerStopped = $writerTask.Wait(2000)
        } catch {
            $writerStopped = $writerTask.IsCompleted
            if ($writerStopped) {
                try { $null = $writerTask.GetAwaiter().GetResult() } catch { }
            }
        }
    }
    if (-not $writerStopped) {
        throw 'status_replace_race_writer_drain_failed'
    }
    $statusRaceGate.Dispose()
    if ([IO.Directory]::Exists($statusRaceDirectory)) {
        Remove-Item -LiteralPath $statusRaceDirectory -Force -Recurse -ErrorAction SilentlyContinue
        if ([IO.Directory]::Exists($statusRaceDirectory)) {
            throw 'status_replace_race_temp_cleanup_failed'
        }
    }
}
Write-Output '[offline] production status atomic-replace reader/writer race passed'

$known = Get-SafeDiagnosticFailureCode 'monitor_ready_timeout'
if ($known -cne 'MONITOR_READY_TIMEOUT') { throw 'known_failure_code_changed' }
$hyphenated = Get-SafeDiagnosticFailureCode 'monitor-ended-before-stop'
if ($hyphenated -cne 'MONITOR_ENDED_BEFORE_STOP') { throw 'hyphenated_failure_code_changed' }
foreach ($case in @(
    @{ message='logcat-stream-ended'; code='LOGCAT_STREAM_ENDED' },
    @{ message='logcat-non-brief-empty'; code='LOGCAT_NON_BRIEF_EMPTY' },
    @{ message='logcat-non-brief-buffer-header'; code='LOGCAT_NON_BRIEF_BUFFER_HEADER' },
    @{ message='logcat-non-brief-indented'; code='LOGCAT_NON_BRIEF_INDENTED' },
    @{ message='logcat-non-brief-replacement-char'; code='LOGCAT_NON_BRIEF_REPLACEMENT_CHAR' },
    @{ message='logcat-non-brief-other'; code='LOGCAT_NON_BRIEF_OTHER' },
    @{ message='logcat-brief-priority-invalid'; code='LOGCAT_BRIEF_PRIORITY_INVALID' },
    @{ message='logcat-brief-slash-missing'; code='LOGCAT_BRIEF_SLASH_MISSING' },
    @{ message='logcat-brief-tag-missing'; code='LOGCAT_BRIEF_TAG_MISSING' },
    @{ message='logcat-brief-tag-empty'; code='LOGCAT_BRIEF_TAG_EMPTY' },
    @{ message='logcat-brief-tag-whitespace'; code='LOGCAT_BRIEF_TAG_WHITESPACE' },
    @{ message='logcat-brief-tag-parenthesis'; code='LOGCAT_BRIEF_TAG_PARENTHESIS' },
    @{ message='logcat-brief-pid-missing'; code='LOGCAT_BRIEF_PID_MISSING' },
    @{ message='logcat-brief-pid-nonnumeric'; code='LOGCAT_BRIEF_PID_NONNUMERIC' },
    @{ message='logcat-brief-separator-invalid'; code='LOGCAT_BRIEF_SEPARATOR_INVALID' },
    @{ message='monitor-process-exited-before-stop'; code='MONITOR_PROCESS_EXITED_BEFORE_STOP' },
    @{ message='logcat-output-ended-before-stop'; code='LOGCAT_OUTPUT_ENDED_BEFORE_STOP' },
    @{ message='monitor-control-ended-before-stop'; code='MONITOR_CONTROL_ENDED_BEFORE_STOP' },
    @{ message='logcat-output-canceled-before-stop'; code='LOGCAT_OUTPUT_CANCELED_BEFORE_STOP' },
    @{ message='monitor-control-canceled-before-stop'; code='MONITOR_CONTROL_CANCELED_BEFORE_STOP' },
    @{ message='wrapper-metadata-invalid'; code='WRAPPER_METADATA_INVALID' },
    @{ message='child-output-limit'; code='CHILD_OUTPUT_LIMIT' }
)) {
    if ((Get-SafeDiagnosticFailureCode $case.message) -cne $case.code) {
        throw 'monitor_source_failure_code_changed'
    }
}
$aggregate = [AggregateException]::new([IO.IOException]::new('start-handshake-timeout'))
$root = $aggregate.GetBaseException()
if ((Get-SafeDiagnosticFailureCode $root.Message) -cne 'START_HANDSHAKE_TIMEOUT' -or
    (Get-SafeDiagnosticTypeName $root) -cne 'IOException') { throw 'aggregate_failure_code_changed' }
$unknownMessage = 'PRIVATE synthetic URI serial=secret://not-for-output'
$unknown = Get-SafeDiagnosticFailureCode $unknownMessage
if ($unknown -cne 'UNCLASSIFIED_EXCEPTION') { throw 'unknown_failure_not_sanitized' }
$safeType = Get-SafeDiagnosticTypeName ([InvalidOperationException]::new($unknownMessage))
if ($safeType -cne 'InvalidOperationException') { throw 'exception_type_contract_failed' }

$faulted = [Threading.Tasks.Task]::FromException([IO.IOException]::new('logcat-stream-ended'))
$faultResult = Resolve-HostMonitorFault $faulted 0
if (-not $faultResult.completed -or $faultResult.exceptionType -cne 'IOException' -or
    $faultResult.failureCode -cne 'LOGCAT_STREAM_ENDED') { throw 'faulted_task_root_diagnostic_failed' }
# Use a genuine CLR task completion source: throwing in a PowerShell scriptblock
# converted to Action can be wrapped in RuntimeException before Task observes it.
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
public static class HostMonitorFailureTaskFactory {
    public static Task StartDelayedIOException() {
        var completion = new TaskCompletionSource<object>(
            TaskCreationOptions.RunContinuationsAsynchronously);
        ThreadPool.QueueUserWorkItem(_ => {
            Thread.Sleep(40);
            completion.TrySetException(new IOException("logcat-stream-ended"));
        });
        return completion.Task;
    }
}
'@
$withinLimit = [HostMonitorFailureTaskFactory]::StartDelayedIOException()
$withinResult = Resolve-HostMonitorFault $withinLimit 500
if (-not $withinResult.completed -or $withinResult.exceptionType -cne 'IOException' -or
    $withinResult.failureCode -cne 'LOGCAT_STREAM_ENDED') { throw 'in_limit_fault_diagnostic_failed' }
$pending = [Threading.Tasks.TaskCompletionSource[object]]::new()
$pendingResult = Resolve-HostMonitorFault $pending.Task 20
if ($pendingResult.completed -or $pendingResult.exceptionType -or
    $pendingResult.failureCode) { throw 'pending_task_must_remain_unresolved' }
$boundedClock = [Diagnostics.Stopwatch]::StartNew()
$pendingResult = Resolve-HostMonitorFault $pending.Task 30
$boundedClock.Stop()
if ($boundedClock.ElapsedMilliseconds -gt 150 -or $pendingResult.completed) {
    throw 'pending_task_wait_unbounded'
}

$releaseGateAst = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $node.Left.VariablePath.UserPath -ceq 'monitorCanRelease' -and
        $node.Right.Extent.Text -match '\$MonitorHostLogcat'
}, $true)
if (-not $releaseGateAst) { throw 'monitor_release_gate_missing' }
$releaseGate = [scriptblock]::Create($releaseGateAst.Extent.Text)
function Test-ExtractedMonitorReleaseGate(
    [bool]$Enabled, [int]$Code, [bool]$WasTimedOut, [bool]$Cleanup,
    [object]$Status, [scriptblock]$Gate
) {
    $MonitorHostLogcat = $Enabled
    $exitCode = $Code
    $timedOut = $WasTimedOut
    $cleanupVerified = $Cleanup
    $monitorFinal = $Status
    . $Gate
    return [bool]$monitorCanRelease
}
$healthyStatus = [pscustomobject]@{
    monitorHealthy=$true; markerSeen=$true; errorCount=[long]0
    cleanupAck=$true; wrapperAck=$true
}
if (-not (Test-ExtractedMonitorReleaseGate $true 0 $false $true $healthyStatus $releaseGate)) {
    throw 'healthy_status_release_gate_contract_failed'
}
$unhealthyStatus = [pscustomobject]@{
    monitorHealthy=$false; markerSeen=$true; errorCount=[long]0
    cleanupAck=$true; wrapperAck=$true
}
if (Test-ExtractedMonitorReleaseGate $true 0 $false $true $unhealthyStatus $releaseGate) {
    throw 'unhealthy_status_must_never_release'
}
Write-Output '[offline] actual wrapper release-gate predicate passed'
$serialized = ([ordered]@{
    failureCode='MONITOR_UNHEALTHY'; exceptionType='RuntimeException'
    rootFailureCode='MONITOR_FAILURE_UNRESOLVED'; rootExceptionType='UnknownException'
    monitorHealthy=$false; exitCode=125
} | ConvertTo-Json -Compress)
if ($serialized.Contains($unknownMessage) -or $serialized.Contains('secret://') -or
    $serialized.Contains('PRIVATE')) { throw 'private_message_leaked' }
try {
    [void][IO.Directory]::CreateDirectory($script:monitorDiagnosticTempDirectory)
    [IO.File]::WriteAllText($script:monitorDiagnostic,
        '{"version":1,"phase":"monitor-run","exceptionType":"IOException","failureCode":"LOGCAT_STREAM_ENDED"}')
    $parsed = Read-HostMonitorFailureDiagnostic
    if (-not $parsed -or $parsed.exceptionType -cne 'IOException' -or
        $parsed.failureCode -cne 'LOGCAT_STREAM_ENDED') { throw 'known_sidecar_rejected' }
    foreach ($invalidVersion in @('1.1', '"1"', 'true')) {
        [IO.File]::WriteAllText($script:monitorDiagnostic,
            ('{"version":' + $invalidVersion +
                ',"phase":"monitor-run","exceptionType":"IOException","failureCode":"LOGCAT_STREAM_ENDED"}'))
        if (Read-HostMonitorFailureDiagnostic) { throw 'invalid_sidecar_version_accepted' }
    }
    foreach ($failureCode in @(
        'MONITOR_PROCESS_EXITED_BEFORE_STOP',
        'LOGCAT_OUTPUT_ENDED_BEFORE_STOP',
        'MONITOR_CONTROL_ENDED_BEFORE_STOP',
        'LOGCAT_OUTPUT_CANCELED_BEFORE_STOP',
        'MONITOR_CONTROL_CANCELED_BEFORE_STOP',
        'LOGCAT_NON_BRIEF_EMPTY','LOGCAT_NON_BRIEF_BUFFER_HEADER','LOGCAT_NON_BRIEF_INDENTED',
        'LOGCAT_NON_BRIEF_REPLACEMENT_CHAR','LOGCAT_NON_BRIEF_OTHER',
        'LOGCAT_BRIEF_PRIORITY_INVALID','LOGCAT_BRIEF_SLASH_MISSING','LOGCAT_BRIEF_TAG_MISSING',
        'LOGCAT_BRIEF_TAG_EMPTY','LOGCAT_BRIEF_TAG_WHITESPACE','LOGCAT_BRIEF_TAG_PARENTHESIS',
        'LOGCAT_BRIEF_PID_MISSING','LOGCAT_BRIEF_PID_NONNUMERIC','LOGCAT_BRIEF_SEPARATOR_INVALID'
    )) {
        [IO.File]::WriteAllText($script:monitorDiagnostic,
            ('{"version":1,"phase":"monitor-run","exceptionType":"IOException","failureCode":"' +
                $failureCode + '"}'))
        $parsed = Read-HostMonitorFailureDiagnostic
        if (-not $parsed -or $parsed.failureCode -cne $failureCode) {
            throw 'new_sidecar_code_rejected'
        }
    }
    [IO.File]::WriteAllText($script:monitorDiagnostic,
        '{"version":1,"phase":"monitor-run","exceptionType":"InvalidDataException","failureCode":"WRAPPER_METADATA_INVALID"}')
    $parsed = Read-HostMonitorFailureDiagnostic
    if (-not $parsed -or $parsed.failureCode -cne 'WRAPPER_METADATA_INVALID') {
        throw 'wrapper_sidecar_rejected'
    }
    [IO.File]::WriteAllText($script:monitorDiagnostic,
        '{"version":1,"phase":"monitor-run","exceptionType":"RuntimeException","failureCode":"UNCLASSIFIED_EXCEPTION"}')
    if ((Read-HostMonitorFailureDiagnostic).failureCode -cne 'UNCLASSIFIED_EXCEPTION') {
        throw 'unknown_sidecar_rejected'
    }
    [IO.File]::WriteAllText($script:monitorDiagnostic,
        '{"version":1,"phase":"monitor-run","exceptionType":"IOException","failureCode":"LOGCAT_STREAM_ENDED","message":"PRIVATE serial=secret://x"}')
    if (Read-HostMonitorFailureDiagnostic) { throw 'extra_sidecar_field_accepted' }
    [IO.File]::WriteAllText($script:monitorDiagnostic, '{malformed')
    if (Read-HostMonitorFailureDiagnostic) { throw 'malformed_sidecar_accepted' }
    [IO.File]::WriteAllText($script:monitorDiagnostic, ('x' * 4097))
    if (Read-HostMonitorFailureDiagnostic) { throw 'oversized_sidecar_accepted' }
} finally {
    Remove-Item -LiteralPath $script:monitorDiagnostic -Force -ErrorAction SilentlyContinue
    if ([IO.Directory]::Exists($script:monitorDiagnosticTempDirectory)) {
        [IO.Directory]::Delete($script:monitorDiagnosticTempDirectory, $false)
    }
    if ([IO.File]::Exists($script:monitorDiagnostic) -or
        [IO.Directory]::Exists($script:monitorDiagnosticTempDirectory)) {
        throw 'monitor_diagnostic_temp_cleanup_failed'
    }
}
Write-Output 'offline metadata verifier: PASS'
exit 0
