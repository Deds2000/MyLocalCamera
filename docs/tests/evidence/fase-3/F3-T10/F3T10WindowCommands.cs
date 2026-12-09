using System;
using System.Runtime.InteropServices;

public static class F3T10WindowCommands
{
    private const int SwMinimize = 6;
    private const int SwRestore = 9;

    public static bool Request(IntPtr window, uint expectedProcessId, bool minimize)
    {
        return window != IntPtr.Zero
            && expectedProcessId != 0
            && GetWindowThreadProcessId(window, out uint ownerProcessId) != 0
            && ownerProcessId == expectedProcessId
            && ShowWindowAsync(window, minimize ? SwMinimize : SwRestore);
    }

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ShowWindowAsync(IntPtr window, int command);
}
