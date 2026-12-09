using System;
using System.Globalization;
using System.IO;
using System.Text;
using System.Threading;

namespace LocalCamera
{
    public static partial class HostLogcatMonitor
    {
        private sealed class State
        {
            internal readonly object Sync = new object();
            private readonly object _writeSync = new object();
            private readonly string _path;
            private readonly string _diagnosticPath;
            private bool _healthy = true;
            private bool _finished;
            private bool _cleanupAck;
            private bool _markerSeen;
            private bool _stopRequested;
            private bool _remoteAck;
            private bool _controlHealthy = true;
            private int _errorCount;
            private int _targetPid;
            private int _markerCount;
            private int _recordCount;
            private long _lastRecord;
            private long _sequence;
            private long _heartbeat;
            private long _markerMonotonic;
            private string _firstErrorCategory = "";
            private long _firstErrorElapsedMs = -1;
            private string _failure = "";

            internal State(string path) { _path = path; _diagnosticPath = path + ".diagnostic.json"; }

            internal void WriteFailureDiagnostic(string phase, Exception exception)
            {
                try
                {
                    var type = exception == null ? "UnknownException" : exception.GetType().Name;
                    if (!System.Text.RegularExpressions.Regex.IsMatch(type, "^[A-Za-z][A-Za-z0-9]{0,63}$"))
                        type = "UnknownException";
                    var message = exception == null ? "" : exception.Message;
                    var known = new System.Collections.Generic.Dictionary<string, string>(StringComparer.Ordinal)
                    {
                        ["start-handshake-timeout"]="START_HANDSHAKE_TIMEOUT",
                        ["adb-start"]="ADB_START_FAILED", ["monitor-deadline"]="MONITOR_DEADLINE",
                        ["monitor-ended-before-stop"]="MONITOR_ENDED_BEFORE_STOP",
                        ["monitor-process-exited-before-stop"]="MONITOR_PROCESS_EXITED_BEFORE_STOP",
                        ["logcat-output-ended-before-stop"]="LOGCAT_OUTPUT_ENDED_BEFORE_STOP",
                        ["monitor-control-ended-before-stop"]="MONITOR_CONTROL_ENDED_BEFORE_STOP",
                        ["logcat-output-canceled-before-stop"]="LOGCAT_OUTPUT_CANCELED_BEFORE_STOP",
                        ["monitor-control-canceled-before-stop"]="MONITOR_CONTROL_CANCELED_BEFORE_STOP",
                        ["adb-stop-timeout"]="ADB_STOP_TIMEOUT",
                        ["monitor-finalization-failed"]="MONITOR_FINALIZATION_FAILED",
                        ["byte-limit"]="LOGCAT_BYTE_LIMIT", ["line-limit"]="LOGCAT_LINE_LIMIT",
                        ["logcat-stream-ended"]="LOGCAT_STREAM_ENDED",
                        ["record-limit"]="LOGCAT_RECORD_LIMIT",
                        ["ambiguous-record"]="LOGCAT_RECORD_AMBIGUOUS",
                        ["logcat-non-brief-empty"]="LOGCAT_NON_BRIEF_EMPTY",
                        ["logcat-non-brief-buffer-header"]="LOGCAT_NON_BRIEF_BUFFER_HEADER",
                        ["logcat-non-brief-indented"]="LOGCAT_NON_BRIEF_INDENTED",
                        ["logcat-non-brief-replacement-char"]="LOGCAT_NON_BRIEF_REPLACEMENT_CHAR",
                        ["logcat-brief-priority-invalid"]="LOGCAT_BRIEF_PRIORITY_INVALID",
                        ["logcat-brief-slash-missing"]="LOGCAT_BRIEF_SLASH_MISSING",
                        ["logcat-brief-tag-missing"]="LOGCAT_BRIEF_TAG_MISSING",
                        ["logcat-brief-tag-empty"]="LOGCAT_BRIEF_TAG_EMPTY",
                        ["logcat-brief-tag-whitespace"]="LOGCAT_BRIEF_TAG_WHITESPACE",
                        ["logcat-brief-tag-parenthesis"]="LOGCAT_BRIEF_TAG_PARENTHESIS",
                        ["logcat-brief-pid-missing"]="LOGCAT_BRIEF_PID_MISSING",
                        ["logcat-brief-pid-nonnumeric"]="LOGCAT_BRIEF_PID_NONNUMERIC",
                        ["logcat-brief-separator-invalid"]="LOGCAT_BRIEF_SEPARATOR_INVALID",
                        ["logcat-non-brief-other"]="LOGCAT_NON_BRIEF_OTHER",
                        ["logcat-record-invalid"]="LOGCAT_RECORD_INVALID",
                        ["stderr-byte-limit"]="LOGCAT_STDERR_BYTE_LIMIT",
                        ["stderr-line-limit"]="LOGCAT_STDERR_LINE_LIMIT",
                        ["stderr-unexpected"]="LOGCAT_STDERR_UNEXPECTED",
                        ["stderr-truncated-line"]="LOGCAT_STDERR_TRUNCATED",
                        ["child-output-limit"]="CHILD_OUTPUT_LIMIT",
                        ["wrapper-output-limit"]="WRAPPER_OUTPUT_LIMIT",
                        ["wrapper-metadata-invalid"]="WRAPPER_METADATA_INVALID",
                        ["wrapper-line-limit"]="WRAPPER_LINE_LIMIT",
                        ["wrapper-output-truncated"]="WRAPPER_OUTPUT_TRUNCATED",
                        ["wrapper-stderr-limit"]="WRAPPER_STDERR_LIMIT"
                    };
                    string code;
                    if (!known.TryGetValue(message, out code)) code = "UNCLASSIFIED_EXCEPTION";
                    if (phase != "monitor-run") phase = "monitor-run";
                    var json = "{\"version\":1,\"phase\":\"" + phase +
                        "\",\"exceptionType\":\"" + type + "\",\"failureCode\":\"" + code + "\"}";
                    var temp = _diagnosticPath + ".tmp";
                    File.WriteAllText(temp, json, new UTF8Encoding(false));
                    if (File.Exists(_diagnosticPath)) File.Replace(temp, _diagnosticPath, null);
                    else File.Move(temp, _diagnosticPath);
                }
                catch { /* Diagnostic persistence must not interfere with cleanup. */ }
            }

            internal bool ApplyStop()
            {
                lock (Sync) { _stopRequested = true; return true; }
            }

            internal bool StopRequested { get { lock (Sync) return _stopRequested; } }
            internal bool MarkerSeen { get { lock (Sync) return _markerSeen; } }
            internal bool RemoteAck { get { lock (Sync) return _remoteAck; } }
            internal bool ControlHealthy { get { lock (Sync) return _controlHealthy; } }

            internal bool CountRecord()
            {
                lock (Sync) return ++_recordCount <= 1000000;
            }

            internal bool Observe(long ticks, long monotonic, int markerPid, bool marker, int error, string category, bool invalid)
            {
                lock (Sync)
                {
                    _lastRecord = ticks;
                    var changed = false;
                    if (marker)
                    {
                        _markerCount++;
                        if (_markerCount == 1)
                        {
                            _markerSeen = true;
                            _targetPid = markerPid;
                            _markerMonotonic = monotonic;
                            changed = true;
                        }
                        else invalid = true;
                    }
                    if (error > 0 && _markerSeen && markerPid == _targetPid)
                    {
                        _errorCount += error;
                        if (_firstErrorElapsedMs < 0)
                        {
                            _firstErrorCategory = category;
                            _firstErrorElapsedMs = (long)((monotonic - _markerMonotonic) * 1000.0 / System.Diagnostics.Stopwatch.Frequency);
                        }
                        changed = true;
                    }
                    if (invalid)
                    {
                        _healthy = false;
                        _failure = "logcat-record-invalid";
                        changed = true;
                    }
                    return changed;
                }
            }

            internal void Control(ControlResult result)
            {
                lock (Sync) { _remoteAck = result.Ack; }
            }

            internal void ControlFailed(string code)
            {
                lock (Sync)
                {
                    _controlHealthy = false;
                    _healthy = false;
                    _failure = code;
                }
            }

            internal void Fail(string code)
            {
                lock (Sync) { _healthy = false; _failure = code; }
            }

            internal void Finish(bool ack)
            {
                lock (Sync) { _finished = true; _cleanupAck = ack; }
            }

            internal void WriteStatus()
            {
                lock (_writeSync)
                {
                    string json;
                    lock (Sync)
                    {
                        _heartbeat = DateTime.UtcNow.Ticks;
                        _sequence++;
                        json = "{\"cleanupAck\":" + _cleanupAck.ToString().ToLowerInvariant() +
                            ",\"errorCount\":" + _errorCount.ToString(CultureInfo.InvariantCulture) +
                            ",\"firstErrorCategory\":\"" + _firstErrorCategory +
                            "\",\"firstErrorElapsedMs\":" + _firstErrorElapsedMs.ToString(CultureInfo.InvariantCulture) +
                            ",\"failure\":\"" + _failure +
                            "\",\"finished\":" + _finished.ToString().ToLowerInvariant() +
                            ",\"heartbeatUtcTicks\":" + _heartbeat +
                            ",\"lastRecordUtcTicks\":" + _lastRecord +
                            ",\"markerSeen\":" + _markerSeen.ToString().ToLowerInvariant() +
                            ",\"monitorHealthy\":" + _healthy.ToString().ToLowerInvariant() +
                            ",\"sequence\":" + _sequence +
                            ",\"wrapperAck\":false}";
                    }
                    var temp = _path + ".tmp";
                    File.WriteAllText(temp, json, new UTF8Encoding(false));
                    // Windows can deny an overwrite while a reader has the previous snapshot open.
                    for (var attempt = 1; ; attempt++)
                    {
                        try
                        {
                            File.Move(temp, _path, overwrite: true);
                            break;
                        }
                        catch (IOException failure) when (attempt < 32 && failure.HResult == unchecked((int)0x80070020))
                        {
                            Thread.Sleep(5);
                        }
                        catch (UnauthorizedAccessException failure) when (attempt < 32 && failure.HResult == unchecked((int)0x80070005))
                        {
                            Thread.Sleep(5);
                        }
                    }
                }
            }
        }

        private sealed class ControlResult
        {
            internal bool Ack;
        }
    }
}
