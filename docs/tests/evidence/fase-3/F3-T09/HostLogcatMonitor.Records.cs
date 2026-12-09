using System;
using System.Globalization;
using System.IO;
using System.Buffers.Binary;
using System.Text;
using System.Text.RegularExpressions;

namespace LocalCamera
{
    public static partial class HostLogcatMonitor
    {
        private static readonly Regex Brief = new Regex(
            @"^([VDIWEF])/([^()\s]+)( {0,7})\(\s*(\d+)\): (.*)$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex Marker = new Regex(
            @"^LT302_MARKER:([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12})$",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private const string MainBufferHeader = "--------- beginning of main";
        private const string BufferHeaderPrefix = "--------- beginning of ";
        private const int MaxPayload = 4068;

        private static void ReadLogcat(Stream stream, State state)
        {
            var bytes = new byte[8192];
            var chars = new char[4096];
            var used = 0;
            var total = 0L;
            int read;
            while ((read = stream.Read(bytes, 0, bytes.Length)) > 0)
            {
                total += read;
                if (total > 256L * 1024 * 1024) throw new InvalidDataException("byte-limit");
                for (var i = 0; i < read; i++)
                {
                    if (bytes[i] == '\n')
                    {
                        ProcessLine(chars, used, state);
                        used = 0;
                    }
                    else if (used == chars.Length) throw new InvalidDataException("line-limit");
                    else chars[used++] = bytes[i] <= 127 ? (char)bytes[i] : '\uFFFD';
                }
            }
            if (used != 0 || !state.StopRequested)
                throw new InvalidDataException("logcat-stream-ended");
        }

        private static void ProcessLine(char[] chars, int length, State state)
        {
            if (!state.CountRecord()) throw new InvalidDataException("record-limit");
            if (length > 0 && chars[length - 1] == '\r') length--;

            var line = new string(chars, 0, length);
            var invalid = line.IndexOf("chatty", StringComparison.OrdinalIgnoreCase) >= 0 ||
                line.IndexOf("dropped", StringComparison.OrdinalIgnoreCase) >= 0 ||
                line.IndexOf("overrun", StringComparison.OrdinalIgnoreCase) >= 0;
            var match = Brief.Match(line);
            if (!match.Success)
            {
                if (line == MainBufferHeader)
                {
                    if (state.Observe(DateTime.UtcNow.Ticks, System.Diagnostics.Stopwatch.GetTimestamp(), 0, false, 0, "", invalid)) state.WriteStatus();
                    if (invalid) throw new InvalidDataException("logcat-non-brief-other");
                    return;
                }
                invalid = true;
                if (state.Observe(DateTime.UtcNow.Ticks, System.Diagnostics.Stopwatch.GetTimestamp(), 0, false, 0, "", invalid)) state.WriteStatus();
                throw new InvalidDataException(ClassifyNonBriefLine(line));
            }
            if (match.Groups[3].Length != 0 &&
                match.Groups[2].Length + match.Groups[3].Length != 8)
            {
                if (state.Observe(DateTime.UtcNow.Ticks, System.Diagnostics.Stopwatch.GetTimestamp(), 0, false, 0, "", true)) state.WriteStatus();
                throw new InvalidDataException(ClassifyBriefShape(line));
            }

            var priority = match.Groups[1].Value[0];
            var tag = match.Groups[2].Value;
            var text = match.Groups[5].Value;
            var pidValid = int.TryParse(
                match.Groups[4].Value, NumberStyles.None, CultureInfo.InvariantCulture, out var pid) && pid > 0;
            if (!pidValid)
            {
                pid = 0;
                invalid = true;
            }

            var markerPrefix = text.StartsWith("LT302_MARKER:", StringComparison.Ordinal);
            var markerCandidate = tag == "DeepLinkDispatchTest" && markerPrefix;
            var markerValid = markerCandidate && priority == 'I' && pidValid && Marker.IsMatch(text);
            // Treat a marker-looking payload as ambiguous even when its tag is unexpected.
            if (markerPrefix && !markerValid) invalid = true;

            var error = priority == 'E' || priority == 'F' ? 1 : 0;
            if (state.Observe(DateTime.UtcNow.Ticks, System.Diagnostics.Stopwatch.GetTimestamp(), pid, markerValid, error, error == 0 ? "" : ErrorCategory(tag, text, priority == 'F'), invalid))
                state.WriteStatus();
            if (invalid) throw new InvalidDataException("logcat-record-invalid");
        }

        // Android 13 log_msg header (28 bytes), main-buffer payload. The legacy
        // textual reader above remains unchanged for its regression fixtures.
        private static void ReadBinaryLogcat(Stream stream, State state)
        {
            const int headerSize = 28;
            var header = new byte[headerSize];
            var payload = new byte[MaxPayload];
            var total = 0L;
            while (true)
            {
                var got = ReadPart(stream, header, header.Length, ref total);
                if (got == 0)
                {
                    if (!state.StopRequested) throw new InvalidDataException("logcat-stream-ended");
                    return;
                }
                if (got != header.Length)
                {
                    if (!state.StopRequested) throw new InvalidDataException("logcat-stream-ended");
                    return;
                }
                var len = BinaryPrimitives.ReadUInt16LittleEndian(header);
                var hs = BinaryPrimitives.ReadUInt16LittleEndian(new ReadOnlySpan<byte>(header, 2, 2));
                var pid = BinaryPrimitives.ReadInt32LittleEndian(new ReadOnlySpan<byte>(header, 4, 4));
                var lid = BinaryPrimitives.ReadUInt32LittleEndian(new ReadOnlySpan<byte>(header, 20, 4));
                if (hs != headerSize || pid <= 0 || lid != 0 || len > MaxPayload || len + hs > 5120)
                    throw new InvalidDataException("logcat-record-invalid");
                got = ReadPart(stream, payload, len, ref total);
                if (got != len)
                {
                    if (!state.StopRequested) throw new InvalidDataException("logcat-stream-ended");
                    return;
                }
                if (!state.CountRecord()) throw new InvalidDataException("record-limit");
                ProcessBinaryRecord(payload, len, pid, state);
            }
        }

        private static int ReadPart(Stream stream, byte[] buffer, int count, ref long total)
        {
            var used = 0;
            while (used < count)
            {
                var read = stream.Read(buffer, used, count - used);
                if (read == 0) break;
                used += read;
                total += read;
                if (total > 256L * 1024 * 1024) throw new InvalidDataException("byte-limit");
            }
            return used;
        }

        private static void ProcessBinaryRecord(byte[] payload, int len, int pid, State state)
        {
            if (len < 3 || payload[0] < 2 || payload[0] > 7)
                throw new InvalidDataException("logcat-record-invalid");
            var tagEnd = Array.IndexOf(payload, (byte)0, 1, len - 1);
            var msgEnd = tagEnd < 0 ? -1 : Array.IndexOf(payload, (byte)0, tagEnd + 1, len - tagEnd - 1);
            if (tagEnd < 2 ||
                (msgEnd >= 0 && msgEnd != len - 1) ||
                (msgEnd < 0 && len != MaxPayload))
                throw new InvalidDataException("logcat-record-invalid");
            var tag = Encoding.UTF8.GetString(payload, 1, tagEnd - 1);
            var messageEnd = msgEnd >= 0 ? msgEnd : len;
            var text = Encoding.UTF8.GetString(payload, tagEnd + 1, messageEnd - tagEnd - 1);
            var lossIndicator = string.Equals(tag, "chatty", StringComparison.Ordinal);
            var invalid = lossIndicator;
            var markerPrefix = text.StartsWith("LT302_MARKER:", StringComparison.Ordinal);
            var marker = tag == "DeepLinkDispatchTest" && markerPrefix &&
                payload[0] == 4 && Marker.IsMatch(text);
            if (markerPrefix && !marker) invalid = true;
            var error = payload[0] == 6 || payload[0] == 7 ? 1 : 0;
            if (state.Observe(DateTime.UtcNow.Ticks, System.Diagnostics.Stopwatch.GetTimestamp(), pid, marker, error, error == 0 ? "" : ErrorCategory(tag, text, payload[0] == 7), invalid)) state.WriteStatus();
            if (lossIndicator) throw new InvalidDataException("logcat-loss-indicator");
            if (invalid) throw new InvalidDataException("logcat-record-invalid");
        }

        private static string ErrorCategory(string tag, string text, bool fatalPriority)
        {
            if (fatalPriority ||
                text.IndexOf("FATAL EXCEPTION", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("Fatal signal", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("SIGSEGV", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("SIGABRT", StringComparison.OrdinalIgnoreCase) >= 0)
                return "fatal";
            if (tag.IndexOf("fatal", StringComparison.OrdinalIgnoreCase) >= 0) return "fatal";
            if (tag.IndexOf("hiddenapi", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("hidden api", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("hidden method", StringComparison.OrdinalIgnoreCase) >= 0 ||
                text.IndexOf("getHistoricalEventTimeNano", StringComparison.OrdinalIgnoreCase) >= 0)
                return "hidden_api";
            if (tag.IndexOf("camera", StringComparison.OrdinalIgnoreCase) >= 0 || text.IndexOf("camera", StringComparison.OrdinalIgnoreCase) >= 0) return "camera";
            if (tag.IndexOf("codec", StringComparison.OrdinalIgnoreCase) >= 0 || text.IndexOf("codec", StringComparison.OrdinalIgnoreCase) >= 0) return "codec";
            if (tag.IndexOf("webview", StringComparison.OrdinalIgnoreCase) >= 0 || text.IndexOf("webview", StringComparison.OrdinalIgnoreCase) >= 0) return "webview";
            if (tag.IndexOf("runtime", StringComparison.OrdinalIgnoreCase) >= 0 || text.IndexOf("runtime", StringComparison.OrdinalIgnoreCase) >= 0) return "runtime";
            return "other";
        }

        private static string ClassifyNonBriefLine(string line)
        {
            if (line.Length == 0) return "logcat-non-brief-empty";
            if (line.StartsWith(BufferHeaderPrefix, StringComparison.Ordinal))
                return "logcat-non-brief-buffer-header";
            if (char.IsWhiteSpace(line[0])) return "logcat-non-brief-indented";
            if (line.IndexOf('\uFFFD') >= 0) return "logcat-non-brief-replacement-char";
            return ClassifyBriefShape(line);
        }

        private static string ClassifyBriefShape(string line)
        {
            if (line.Length == 0 || "VDIWEF".IndexOf(line[0]) < 0)
                return "logcat-brief-priority-invalid";
            if (line.Length < 2 || line[1] != '/')
                return "logcat-brief-slash-missing";

            var open = line.IndexOf('(' , 2);
            var closeBeforeOpen = line.IndexOf(')', 2);
            if (closeBeforeOpen >= 0 && (open < 0 || closeBeforeOpen < open))
                return "logcat-brief-tag-parenthesis";
            if (open < 0)
                return "logcat-brief-tag-missing";
            var tag = line.Substring(2, open - 2);
            if (tag.Length == 0) return "logcat-brief-tag-empty";
            var paddingStart = tag.Length;
            while (paddingStart > 0 && tag[paddingStart - 1] == ' ') paddingStart--;
            var paddingLength = tag.Length - paddingStart;
            var actualTagLength = paddingStart;
            if (paddingLength != 0 &&
                (paddingLength > 7 || actualTagLength == 0 || actualTagLength + paddingLength != 8))
                return "logcat-brief-tag-whitespace";
            for (var i = 0; i < actualTagLength; i++)
                if (char.IsWhiteSpace(tag[i])) return "logcat-brief-tag-whitespace";
            for (var i = 0; i < tag.Length; i++)
                if (tag[i] != ' ' && char.IsWhiteSpace(tag[i])) return "logcat-brief-tag-whitespace";
            if (tag.IndexOf(')') >= 0) return "logcat-brief-tag-parenthesis";

            var pidStart = open + 1;
            while (pidStart < line.Length && char.IsWhiteSpace(line[pidStart])) pidStart++;
            if (pidStart >= line.Length || line[pidStart] == ')' || line[pidStart] == ':' || line[pidStart] == ' ')
                return "logcat-brief-pid-missing";
            var pidEnd = pidStart;
            while (pidEnd < line.Length && char.IsDigit(line[pidEnd])) pidEnd++;
            if (pidEnd == pidStart) return "logcat-brief-pid-nonnumeric";
            if (pidEnd + 2 >= line.Length || line[pidEnd] != ')' ||
                line[pidEnd + 1] != ':' || line[pidEnd + 2] != ' ')
                return "logcat-brief-separator-invalid";
            return "logcat-non-brief-other";
        }

        private static ControlResult ReadControl(StreamReader reader)
        {
            var result = new ControlResult();
            var chunk = new char[2048];
            var line = new char[8193];
            var used = 0;
            var lines = 0;
            var total = 0L;
            int count;
            while ((count = reader.Read(chunk, 0, chunk.Length)) > 0)
            {
                total += count;
                if (total > 1024 * 1024) throw new InvalidDataException("stderr-byte-limit");
                for (var i = 0; i < count; i++)
                {
                    if (chunk[i] == '\n')
                    {
                        if (++lines > 256) throw new InvalidDataException("stderr-line-limit");
                        var value = new string(line, 0, used).TrimEnd('\r');
                        if (value != "LC_CLEANED" || result.Ack)
                            throw new InvalidDataException("stderr-unexpected");
                        result.Ack = true;
                        used = 0;
                    }
                    else if (used == 8192) throw new InvalidDataException("stderr-line-limit");
                    else line[used++] = chunk[i];
                }
            }
            if (used != 0) throw new InvalidDataException("stderr-truncated-line");
            return result;
        }
    }
}
