using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

// Retains only allowlisted outcome flags; instrumentation output can contain secrets.
public sealed class F3T10InstrumentationCapture
{
    private bool reportedSuccess;
    private bool completed;

    public bool Success => reportedSuccess && completed && !Failed;
    public bool Failed { get; private set; }
    public string Failure { get; private set; } = "UNKNOWN";
    public string HandshakeStep { get; private set; } = "UNKNOWN";
    public string HandshakeError { get; private set; } = "UNKNOWN";
    public string NonSdkCaller { get; private set; }
    private readonly List<string> controls = new List<string>();
    public IReadOnlyList<string> Controls { get { lock (controls) return controls.ToArray(); } }

    private static readonly Regex Handshake = new Regex(
        @"one-time approval did not start streaming \[LC_HANDSHAKE=(NO_EVENT|CONNECTING|PENDING|STREAMING|UNKNOWN):(NONE|APP_NOT_VISIBLE|PERMISSION_DENIED|BAD_URI|BAD_TOKEN|BUSY|NOT_APPROVED|CAMERA_ERROR|OTHER)\]$",
        RegexOptions.CultureInvariant);

    public Task ReadAsync(Stream stream) => Task.Run(() => Read(stream));

    private void Read(Stream stream)
    {
        var buffer = new byte[4096];
        var line = new StringBuilder();
        var total = 0;
        int count;
        while ((count = stream.Read(buffer, 0, buffer.Length)) > 0)
        {
            total += count;
            if (total > 1048576) throw new InvalidDataException("instrumentation-output-limit");
            for (var i = 0; i < count; i++)
            {
                if (buffer[i] == '\n')
                {
                    Classify(line.ToString().TrimEnd('\r'));
                    line.Clear();
                }
                else
                {
                    if (line.Length >= 8192) throw new InvalidDataException("instrumentation-line-limit");
                    line.Append(buffer[i] < 128 ? (char)buffer[i] : '\uFFFD');
                }
            }
        }
        if (line.Length > 0) Classify(line.ToString().TrimEnd('\r'));
    }

    private void Classify(string line)
    {
        const string callerPrefix = "INSTRUMENTATION_STATUS: lcNonSdkCaller=";
        if (line.StartsWith(callerPrefix, StringComparison.Ordinal))
        {
            var caller = line.Substring(callerPrefix.Length);
            if (caller.Length <= 1931 && Regex.IsMatch(caller,
                @"^[A-Za-z0-9_.$]+#[A-Za-z0-9_$<>]+(,[A-Za-z0-9_.$]+#[A-Za-z0-9_$<>]+){0,11}$",
                RegexOptions.CultureInvariant))
                NonSdkCaller = caller;
        }
        const string controlPrefix = "INSTRUMENTATION_STATUS: lcControl=";
        if (line.StartsWith(controlPrefix, StringComparison.Ordinal))
        {
            var result = line.Substring(controlPrefix.Length);
            if (result == "ROTATE_TOUCH" || result == "ROTATE_UI" || result == "MIRROR_TOUCH" || result == "MIRROR_UI" || result == "FRONT_OPEN" ||
                result == "BACK_OPEN" || result == "MIC_UI" || result == "STOP_IDLE")
                lock (controls) controls.Add(result);
        }
        if (line == "OK (1 test)" || line == "OK (1 tests)") reportedSuccess = true;
        if (line == "INSTRUMENTATION_CODE: -1") completed = true;
        else if (line.StartsWith("INSTRUMENTATION_CODE:", StringComparison.Ordinal)) Failed = true;
        if (line.Contains("FAILURES!!!") || line.Contains("INSTRUMENTATION_FAILED") ||
            line == "INSTRUMENTATION_STATUS_CODE: -1" || line == "INSTRUMENTATION_STATUS_CODE: -2") Failed = true;
        if (line.Contains("pairing state unexpectedly existed")) Failure = "EXISTING_KEY";
        else if (line.Contains("ACTION_VIEW was not observed")) Failure = "LINK_NOT_DELIVERED";
        else if (line.Contains("one-time approval did not start streaming"))
        {
            Failure = "STREAM_NOT_STARTED";
            var match = Handshake.Match(line);
            if (match.Success)
            {
                HandshakeStep = match.Groups[1].Value;
                HandshakeError = match.Groups[2].Value;
            }
        }
        else if (line.Contains("permissions screen could not advance")) Failure = "PERMISSIONS_SCREEN";
        else if (line.Contains("Capacitor App listener was unavailable") ||
                 line.Contains("temporary appUrlOpen observer")) Failure = "LISTENER_UNAVAILABLE";
        else if (line.Contains("stream controls were not found")) Failure = "CONTROLS_MISSING";
        else if (line.Contains("stream control UI state did not update")) Failure = "CONTROLS_UNCHANGED";
        else if (line.Contains("touch target was not verifiable") ||
                 line.Contains("touch could not be injected")) Failure = "TOUCH_FAILED";
        else if (line.Contains("physical camera did not open")) Failure = "CAMERA_NOT_OPEN";
        else if (line.Contains("Stop did not end the session")) Failure = "STOP_NOT_IDLE";
        else if (line.Contains("streaming connection was not continuously maintained")) Failure = "STREAM_INTERRUPTED";
        else if (line.Contains("streaming continuity check cadence exceeded")) Failure = "TEST_CADENCE";
    }
}
