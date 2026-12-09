using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
namespace LocalCamera
{
    public sealed class ActivityClock
    {
        private long _lastActivity;
        public ActivityClock() { _lastActivity = Stopwatch.GetTimestamp(); }
        public void Touch() { Interlocked.Exchange(ref _lastActivity, Stopwatch.GetTimestamp()); }
        public double ElapsedSeconds
        {
            get { return (Stopwatch.GetTimestamp() - Interlocked.Read(ref _lastActivity)) / (double)Stopwatch.Frequency; }
        }
    }

    public static partial class HostLogcatMonitor
    {
        public static Task<long> DrainChildBoundedAsync(Stream stream, long limit, ActivityClock activityClock)
        {
            return Task.Run(() => DrainChildBounded(stream, limit, activityClock));
        }

        private static long DrainChildBounded(Stream stream, long limit, ActivityClock activityClock)
        {
            const int ChunkSize = 8192;
            var buffer = new byte[ChunkSize];
            long total = 0;
            int read;
            while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
            {
                if (read > limit - total) throw new InvalidDataException("child-output-limit");
                total += read;
                activityClock.Touch();
            }
            return total;
        }

        public static Task<string> DrainWrapperMetadataAsync(Stream stream)
        {
            return Task.Run(() => DrainWrapperMetadata(stream));
        }

        public static Task<long> DrainDiscardAsync(Stream stream)
        {
            return Task.Run(() => DrainDiscard(stream));
        }

        // Smoke-parent drains only bounded wrapper metadata; the wrapper's child streams are
        // independently discarded by Invoke-LocalCameraBounded in monitor mode.
        public static string DrainWrapperMetadata(Stream stream)
        {
            var bytes = new byte[4096];
            var chars = new char[2048];
            int used = 0, read;
            long total = 0;
            string runPath = null;
            bool pathSeen = false;
            while ((read = stream.Read(bytes, 0, bytes.Length)) > 0)
            {
                total += read;
                if (total > 65536) throw new InvalidDataException("wrapper-output-limit");
                for (int i = 0; i < read; i++)
                {
                    if (bytes[i] == (byte)'\n')
                    {
                        var line = new string(chars, 0, used).TrimEnd('\r');
                        if (line.StartsWith("logs=", StringComparison.Ordinal))
                        {
                            var candidate = line.Substring(5);
                            if (pathSeen || candidate.Length == 0 || candidate.Length > 512)
                                throw new InvalidDataException("wrapper-metadata-invalid");
                            pathSeen = true;
                            runPath = candidate;
                        }
                        used = 0;
                    }
                    else if (used < chars.Length) chars[used++] = bytes[i] <= 0x7f ? (char)bytes[i] : '\uFFFD';
                    else throw new InvalidDataException("wrapper-line-limit");
                }
            }
            if (used > 0) throw new InvalidDataException("wrapper-output-truncated");
            return runPath;
        }

        public static long DrainDiscard(Stream stream)
        {
            var buffer = new byte[4096];
            long total = 0;
            int read;
            while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
            {
                total += read;
                if (total > 65536) throw new InvalidDataException("wrapper-stderr-limit");
            }
            return total;
        }

    }
}
