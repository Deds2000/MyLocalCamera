using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

/// <summary>
/// Owns a Windows job object configured to terminate its members when its
/// handle is closed. It never discovers or terminates processes by name.
/// API/layout references:
/// https://learn.microsoft.com/windows/win32/api/jobapi2/nf-jobapi2-createjobobjectw
/// https://learn.microsoft.com/windows/win32/api/winnt/ns-winnt-jobobject_extended_limit_information
/// https://learn.microsoft.com/windows/win32/api/winnt/ns-winnt-jobobject_basic_accounting_information
/// https://learn.microsoft.com/windows/win32/procthread/nested-jobs
/// </summary>
public sealed class F3T10OwnedJob : IDisposable
{
    private const uint JobObjectLimitKillOnJobClose = 0x00002000;
    private const int JobObjectBasicAccountingInformationClass = 1;
    private const int JobObjectExtendedLimitInformationClass = 9;
    private static readonly IntPtr InvalidHandleValue = new IntPtr(-1);

    private readonly object sync = new object();
    private IntPtr handle;
    private bool disposed;

    private F3T10OwnedJob(IntPtr jobHandle) { handle = jobHandle; }

    public static F3T10OwnedJob CreateKillOnClose()
    {
        IntPtr job = CreateJobObject(IntPtr.Zero, null);
        if (job == IntPtr.Zero || job == InvalidHandleValue)
            throw new Win32Exception(Marshal.GetLastWin32Error());

        try
        {
            var limits = new JobObjectExtendedLimitInformation();
            // All other flags (including both breakaway flags) remain disabled.
            limits.BasicLimitInformation.LimitFlags = JobObjectLimitKillOnJobClose;
            int size = Marshal.SizeOf<JobObjectExtendedLimitInformation>();
            IntPtr buffer = Marshal.AllocHGlobal(size);
            try
            {
                Marshal.StructureToPtr(limits, buffer, false);
                if (!SetInformationJobObject(job, JobObjectExtendedLimitInformationClass, buffer, (uint)size))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
            return new F3T10OwnedJob(job);
        }
        catch (Exception originalException)
        {
            if (!CloseHandle(job))
            {
                var closeException = new Win32Exception(Marshal.GetLastWin32Error());
                throw new AggregateException(
                    "Configuring the job object failed, and closing the partially created job object also failed.",
                    originalException, closeException);
            }
            throw;
        }
    }

    public void AssignProcess(Process process)
    {
        if (process == null) throw new ArgumentNullException(nameof(process));
        lock (sync)
        {
            ThrowIfDisposed();
            if (!AssignProcessToJobObject(handle, process.Handle))
                throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    public bool IsProcessInJob(Process process)
    {
        if (process == null) throw new ArgumentNullException(nameof(process));
        lock (sync)
        {
            ThrowIfDisposed();
            if (!IsProcessInJobNative(process.Handle, handle, out bool inJob))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return inJob;
        }
    }

    public int ActiveProcessCount
    {
        get
        {
            lock (sync)
            {
                ThrowIfDisposed();
                var accounting = new JobObjectBasicAccountingInformation();
                int size = Marshal.SizeOf<JobObjectBasicAccountingInformation>();
                IntPtr buffer = Marshal.AllocHGlobal(size);
                try
                {
                    if (!QueryInformationJobObject(handle, JobObjectBasicAccountingInformationClass,
                        buffer, (uint)size, out _))
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                    accounting = Marshal.PtrToStructure<JobObjectBasicAccountingInformation>(buffer);
                    if (accounting.ActiveProcesses > int.MaxValue)
                        throw new InvalidOperationException("Job process count exceeds Int32.");
                    return (int)accounting.ActiveProcesses;
                }
                finally { Marshal.FreeHGlobal(buffer); }
            }
        }
    }

    public bool TerminateAndWait(int timeoutMilliseconds)
    {
        if (timeoutMilliseconds < 0) throw new ArgumentOutOfRangeException(nameof(timeoutMilliseconds));
        lock (sync)
        {
            ThrowIfDisposed();
            if (ActiveProcessCount == 0) return true;

            var timer = Stopwatch.StartNew();
            if (!TerminateJobObject(handle, 1))
                throw new Win32Exception(Marshal.GetLastWin32Error());

            while (true)
            {
                if (ActiveProcessCount == 0) return true;
                long remaining = (long)timeoutMilliseconds - timer.ElapsedMilliseconds;
                if (remaining <= 0) return false;
                Thread.Sleep((int)Math.Min(50, remaining));
            }
        }
    }

    public void Dispose()
    {
        lock (sync)
        {
            if (disposed) return;
            IntPtr owned = handle;
            if (owned != IntPtr.Zero && owned != InvalidHandleValue && !CloseHandle(owned))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            handle = IntPtr.Zero;
            disposed = true;
        }
    }

    private void ThrowIfDisposed()
    {
        if (disposed) throw new ObjectDisposedException(nameof(F3T10OwnedJob));
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JobObjectBasicLimitInformation
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IoCounters
    {
        public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount;
        public ulong ReadTransferCount, WriteTransferCount, OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JobObjectExtendedLimitInformation
    {
        public JobObjectBasicLimitInformation BasicLimitInformation;
        public IoCounters IoInfo;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JobObjectBasicAccountingInformation
    {
        public long TotalUserTime, TotalKernelTime, ThisPeriodTotalUserTime, ThisPeriodTotalKernelTime;
        public uint TotalPageFaultCount, TotalProcesses, ActiveProcesses, TotalTerminatedProcesses;
    }

    [DllImport("kernel32.dll", EntryPoint = "CreateJobObjectW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateJobObject(IntPtr attributes, string name);
    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetInformationJobObject(IntPtr job, int infoClass, IntPtr info, uint length);
    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll", EntryPoint = "IsProcessInJob", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsProcessInJobNative(IntPtr process, IntPtr job,
        [MarshalAs(UnmanagedType.Bool)] out bool result);
    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool QueryInformationJobObject(IntPtr job, int infoClass, IntPtr info,
        uint length, out uint returnLength);
    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool TerminateJobObject(IntPtr job, uint exitCode);
    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(IntPtr handle);
}
