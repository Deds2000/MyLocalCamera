using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace LocalCamera
{
    public static partial class HostLogcatMonitor
    {
        private const int StopMs = 5000;
        private const int HeartbeatMs = 2000;
        private static string DataCommand(string token)
        {
            return "d=/data/local/tmp/localcamera-monitor-" + token + ".pid; " +
                "exec 2>/dev/null; rm -f $d; logcat -B -b main -T 1 </dev/null 2>/dev/null & p=$!; " +
                "echo $p > $d; wait $p; rc=$?; rm -f $d; [ $rc -eq 0 ] || [ $rc -eq 143 ]";
        }

        private static string StopCommand(string token)
        {
            return "d=/data/local/tmp/localcamera-monitor-" + token + ".pid; i=0; " +
                "while [ ! -s $d ] && [ $i -lt 10 ]; do sleep 0.1; i=$((i+1)); done; " +
                "p=$(cat $d 2>/dev/null); [ -n \"$p\" ] || { echo LC_NO_PID; exit 41; }; " +
                "case $p in *[!0-9]*) echo LC_BAD_PID; exit 44;; esac; " +
                "[ \"$(readlink /proc/$p/exe 2>/dev/null)\" = \"/system/bin/logcat\" ] || { echo LC_NOT_LOGCAT; exit 42; }; " +
                "kill -TERM $p 2>/dev/null; i=0; " +
                "while kill -0 $p 2>/dev/null && [ $i -lt 20 ]; do sleep 0.1; i=$((i+1)); done; " +
                "kill -0 $p 2>/dev/null && { echo LC_STILL_RUNNING; exit 43; }; " +
                "rm -f $d; echo LC_CLEANED";
        }

        public static Task StartAsync(string serial, string pipeName, string controlPath, string statusPath)
        {
            return Task.Run(() => Run(serial, pipeName, controlPath, statusPath));
        }

        public static void Run(string serial, string pipeName, string controlPath, string statusPath)
        {
            var state = new State(statusPath);
            using (var pipe = new NamedPipeClientStream(
                ".", pipeName, PipeDirection.InOut,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly))
            {
                pipe.Connect(10000);
                using (var writer = new StreamWriter(pipe, Encoding.ASCII, 128, true) { AutoFlush = true })
                using (var reader = new StreamReader(pipe, Encoding.ASCII, false, 128, true))
                {
                    state.WriteStatus();
                    writer.WriteLine("READY");
                    var start = reader.ReadLineAsync();
                    if (!start.Wait(10000) || start.GetAwaiter().GetResult() != "START")
                        throw new TimeoutException("start-handshake-timeout");

                    using (var process = new Process())
                    {
                        var token = Guid.NewGuid().ToString("N");
                        process.StartInfo = new ProcessStartInfo
                        {
                            FileName = "adb.exe",
                            UseShellExecute = false,
                            CreateNoWindow = true,
                            RedirectStandardInput = false,
                            RedirectStandardOutput = true,
                            RedirectStandardError = true
                        };
                        foreach (var argument in new[] { "-s", serial, "exec-out", DataCommand(token) })
                            process.StartInfo.ArgumentList.Add(argument);
                        if (!process.Start()) throw new InvalidOperationException("adb-start");

                        var output = Task.Run(() => ReadBinaryLogcat(process.StandardOutput.BaseStream, state));
                        var control = DrainDiscardAsync(process.StandardError.BaseStream);
                        var clock = Stopwatch.StartNew();
                        var heartbeat = Stopwatch.StartNew();
                        try
                        {
                            while (!process.HasExited && !output.IsCompleted)
                            {
                                if (clock.Elapsed.TotalSeconds > 4000)
                                    throw new TimeoutException("monitor-deadline");
                                if (heartbeat.ElapsedMilliseconds >= HeartbeatMs)
                                {
                                    state.WriteStatus();
                                    heartbeat.Restart();
                                }
                                if (IsStopRequested(controlPath))
                                {
                                    state.ApplyStop();
                                    if (!StopRemote(serial, token))
                                        throw new IOException("adb-stop-timeout");
                                    break;
                                }
                                Thread.Sleep(50);
                            }
                            if (!state.StopRequested)
                                throw ClassifyPrematureEnd(process.HasExited, output, control);

                            var cleanup = Stopwatch.StartNew();
                            while (!process.HasExited || !output.IsCompleted || !control.IsCompleted)
                            {
                                if (cleanup.ElapsedMilliseconds >= StopMs)
                                    throw new TimeoutException("adb-stop-timeout");
                                if (heartbeat.ElapsedMilliseconds >= HeartbeatMs)
                                {
                                    state.WriteStatus();
                                    heartbeat.Restart();
                                }
                                Thread.Sleep(25);
                            }

                            if (output.IsFaulted) throw output.Exception.GetBaseException();
                            if (control.IsFaulted) throw control.Exception.GetBaseException();
                            if (output.IsCanceled || control.IsCanceled ||
                                !output.IsCompleted || !control.IsCompleted)
                                throw new IOException("monitor-finalization-failed");
                            if (!state.MarkerSeen) { state.Fail("marker-missing"); throw new IOException("monitor-finalization-failed"); }
                            if (process.ExitCode != 0)
                                throw new IOException("monitor-finalization-failed");

                            state.Control(new ControlResult { Ack = true });
                            state.Finish(true);
                            state.WriteStatus();
                            writer.WriteLine("CLEANED");
                        }
                        catch (Exception failure)
                        {
                            state.WriteFailureDiagnostic("monitor-run", failure);
                            var clean = TryBoundedCleanup(process, output, control);
                            if (clean)
                            {
                                ObserveCompletedReader(output);
                                ObserveCompletedReader(control);
                                state.Fail("monitor-incomplete");
                                state.Finish(false);
                                state.WriteStatus();
                                try { writer.WriteLine("INCOMPLETE"); } catch { }
                            }
                            // If readers/process are not all confirmed complete, leave the last
                            // non-final snapshot untouched. The wrapper retains its lock/block.
                            throw;
                        }
                    }
                }
            }
        }

        private static bool StopRemote(string serial, string token)
        {
            using (var process = new Process())
            {
                process.StartInfo = new ProcessStartInfo
                {
                    FileName = "adb.exe", UseShellExecute = false, CreateNoWindow = true,
                    RedirectStandardOutput = true, RedirectStandardError = true
                };
                foreach (var argument in new[] { "-s", serial, "shell", "-T", StopCommand(token) })
                    process.StartInfo.ArgumentList.Add(argument);
                if (!process.Start()) return false;
                var stdout = ReadBounded(process.StandardOutput.BaseStream, 4097);
                var stderr = ReadBounded(process.StandardError.BaseStream, 1);
                var deadline = Stopwatch.StartNew();
                while (!process.HasExited && deadline.ElapsedMilliseconds < 4000) Thread.Sleep(20);
                if (!process.HasExited)
                {
                    try { process.Kill(true); } catch { }
                    return false;
                }
                var remaining = Math.Max(0, 4000 - (int)deadline.ElapsedMilliseconds);
                if (!Task.WaitAll(new Task[] { stdout, stderr }, remaining))
                {
                    try { process.Kill(true); } catch { }
                    return false;
                }
                if (process.ExitCode != 0 || stderr.Result.Length != 0 || stdout.Result.Length > 4096)
                    return false;
                var lines = Encoding.ASCII.GetString(stdout.Result).Split('\n');
                var cleaned = 0;
                foreach (var line in lines)
                {
                    var value = line.TrimEnd('\r');
                    if (value.Length == 0) continue;
                    if (value != "LC_CLEANED") return false;
                    cleaned++;
                }
                return cleaned == 1;
            }
        }

        private static Task<byte[]> ReadBounded(Stream stream, int max)
        {
            return Task.Run(() =>
            {
                using (var output = new MemoryStream())
                {
                    var buffer = new byte[1024];
                    int read;
                    while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
                    {
                        var keep = (int)Math.Min(read, Math.Max(0, max - output.Length));
                        if (keep > 0) output.Write(buffer, 0, keep);
                    }
                    return output.ToArray();
                }
            });
        }

        // This reports the first condition visible in polling order, not proven
        // causality: multiple completions may have occurred between polls.
        private static Exception ClassifyPrematureEnd(bool processExited, Task output, Task control)
        {
            if (processExited) return new IOException("monitor-process-exited-before-stop");
            if (output.IsFaulted) return output.Exception.GetBaseException();
            if (output.IsCanceled) return new IOException("logcat-output-canceled-before-stop");
            if (output.IsCompleted) return new IOException("logcat-output-ended-before-stop");
            if (control.IsFaulted) return control.Exception.GetBaseException();
            if (control.IsCanceled) return new IOException("monitor-control-canceled-before-stop");
            if (control.IsCompleted) return new IOException("monitor-control-ended-before-stop");
            return new IOException("monitor-ended-before-stop");
        }

        private static bool TryBoundedCleanup(Process process, Task output, Task control)
        {
            var deadline = Stopwatch.StartNew();
            try
            {
                if (!process.HasExited) process.Kill(true);
            }
            catch { }

            try
            {
                var remaining = Math.Max(0, StopMs - (int)deadline.ElapsedMilliseconds);
                if (!process.HasExited) process.WaitForExit(remaining);
            }
            catch { }

            while (deadline.ElapsedMilliseconds < StopMs &&
                   (!process.HasExited || !output.IsCompleted || !control.IsCompleted))
                Thread.Sleep(20);

            try
            {
                return process.HasExited && output.IsCompleted && control.IsCompleted;
            }
            catch { return false; }
        }

        private static void ObserveCompletedReader(Task task)
        {
            if (task.IsFaulted) _ = task.Exception;
        }

        private static bool IsStopRequested(string path)
        {
            try
            {
                using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                {
                    if (file.Length != 4) return false;
                    var bytes = new byte[4];
                    return file.Read(bytes, 0, 4) == 4 &&
                        bytes[0] == 'S' && bytes[1] == 'T' && bytes[2] == 'O' && bytes[3] == 'P';
                }
            }
            catch (IOException) { return false; }
        }
    }
}
