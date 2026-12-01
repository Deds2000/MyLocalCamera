# Dot-source this file; callbacks observe/assert the caller's own WebView only.
if (-not ('F3T11KeyboardNative' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class F3T11KeyboardNative {
  [StructLayout(LayoutKind.Explicit)] public struct INPUTUNION {
    [FieldOffset(0)] public MOUSEINPUT mi;
    [FieldOffset(0)] public KEYBDINPUT ki;
    [FieldOffset(0)] public HARDWAREINPUT hi;
  }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT {
    public uint type; public INPUTUNION data;
  }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT {
    public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra;
  }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT {
    public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra;
  }
  [StructLayout(LayoutKind.Sequential)] public struct HARDWAREINPUT {
    public uint msg; public ushort paramL, paramH;
  }
  [StructLayout(LayoutKind.Sequential)] public struct RECT {
    public int left, top, right, bottom;
  }
  [StructLayout(LayoutKind.Sequential)] public struct GUITHREADINFO {
    public uint cbSize, flags;
    public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
    public RECT rcCaret;
  }
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
  [DllImport("user32.dll", SetLastError=true)] public static extern uint SendInput(uint n, INPUT[] inputs, int size);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool GetGUIThreadInfo(uint idThread, ref GUITHREADINFO info);
  [DllImport("user32.dll")] public static extern bool IsChild(IntPtr parent, IntPtr child);
  private static bool ModifiersUp() {
    return (GetAsyncKeyState(0x10) & 0x8000) == 0 &&
      (GetAsyncKeyState(0x11) & 0x8000) == 0 &&
      (GetAsyncKeyState(0x12) & 0x8000) == 0 &&
      (GetAsyncKeyState(0x5B) & 0x8000) == 0 &&
      (GetAsyncKeyState(0x5C) & 0x8000) == 0;
  }
  private static bool OwnsGuiFocus(IntPtr hwnd, uint owner) {
    uint pid;
    if (hwnd == IntPtr.Zero || GetForegroundWindow() != hwnd ||
        GetWindowThreadProcessId(hwnd, out pid) == 0 || pid != owner) return false;
    var info = new GUITHREADINFO();
    info.cbSize = (uint)Marshal.SizeOf(typeof(GUITHREADINFO));
    if (!GetGUIThreadInfo(0, ref info) || info.hwndActive != hwnd || info.hwndFocus == IntPtr.Zero)
      return false;
    return info.hwndFocus == hwnd || IsChild(hwnd, info.hwndFocus);
  }
  public static bool HasOwnedGuiFocus(IntPtr hwnd, uint owner) {
    return OwnsGuiFocus(hwnd, owner);
  }
  public static int SendOwnedTab(IntPtr hwnd, uint owner) {
    if (!OwnsGuiFocus(hwnd, owner)) return 0;
    if (!ModifiersUp()) return 1;
    var inputs = new INPUT[2];
    inputs[0].type = 1; inputs[0].data.ki.wVk = 0x09;
    inputs[1].type = 1; inputs[1].data.ki.wVk = 0x09; inputs[1].data.ki.dwFlags = 2;
    // Revalidate ownership and GUI focus immediately before the global keyboard injection.
    if (!OwnsGuiFocus(hwnd, owner)) return 0;
    if (!ModifiersUp()) return 1;
    if (SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT))) != 2)
      throw new InvalidOperationException("Windows rejected owned Tab input");
    return 2;
  }
  public static void SendKey(IntPtr hwnd, uint owner, ushort vk) {
    uint pid;
    if (hwnd == IntPtr.Zero || GetForegroundWindow() != hwnd ||
        GetWindowThreadProcessId(hwnd, out pid) == 0 || pid != owner)
      throw new InvalidOperationException("Refusing input: owned HWND is not foreground");
    if (!ModifiersUp())
      throw new InvalidOperationException("Refusing input while a modifier key is held");
    var inputs = new INPUT[2];
    inputs[0].type = 1; inputs[0].data.ki.wVk = vk;
    inputs[1].type = 1; inputs[1].data.ki.wVk = vk; inputs[1].data.ki.dwFlags = 2;
    if (SendInput(2, inputs, Marshal.SizeOf(typeof(INPUT))) != 2)
      throw new InvalidOperationException("Windows rejected keyboard input");
  }
}
'@
}

function Test-F3T11Keyboard {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][Diagnostics.Process]$Process,
        [Parameter(Mandatory)][IntPtr]$Hwnd,
        # Each observer must be bounded (<=3s), read-only and tied to this WebView.
        [Parameter(Mandatory)][scriptblock]$ObserveMirrorPressed,
        [Parameter(Mandatory)][scriptblock]$AssertRotationGolden,
        [Parameter(Mandatory)][scriptblock]$ObservePreviewFillsWindow,
        [Parameter(Mandatory)][scriptblock]$ObserveChromeRestored,
        [scriptblock]$BeforeInput
    )
    $ErrorActionPreference = 'Stop'
    if ($Hwnd -eq [IntPtr]::Zero -or $Process.HasExited) { throw 'Desktop process/HWND unavailable' }
    $owner = [uint32]0
    [void][F3T11KeyboardNative]::GetWindowThreadProcessId($Hwnd, [ref]$owner)
    if ($owner -ne [uint32]$Process.Id) { throw 'HWND does not belong to supplied desktop process' }

    # The caller verifies focus inside this owned WebView before invoking keyboard input.
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
    if ($null -eq $root -or $root.Current.ProcessId -ne $Process.Id) { throw 'UIA root ownership mismatch' }
    $check = {
        param([scriptblock]$Callback, [object[]]$Arguments, [string]$Label)
        $result = @(& $Callback @Arguments)
        if ($result.Count -ne 1 -or $result[0] -isnot [bool] -or -not $result[0]) {
            throw "$Label assertion returned false or non-boolean"
        }
    }
    $before = @(& $ObserveMirrorPressed)
    if ($before.Count -ne 1 -or $before[0] -isnot [bool]) { throw 'Mirror observer must return one bool' }
    if ($BeforeInput) { & $BeforeInput 'M' }
    [F3T11KeyboardNative]::SendKey($Hwnd, [uint32]$Process.Id, [uint16]0x4D)
    & $check $ObserveMirrorPressed @(-not [bool]$before[0]) 'M/aria-pressed'

    if ($BeforeInput) { & $BeforeInput 'R' }
    [F3T11KeyboardNative]::SendKey($Hwnd, [uint32]$Process.Id, [uint16]0x52)
    & $check $AssertRotationGolden @() 'R/golden rotation'

    if ($BeforeInput) { & $BeforeInput 'F' }
    [F3T11KeyboardNative]::SendKey($Hwnd, [uint32]$Process.Id, [uint16]0x46)
    & $check $ObservePreviewFillsWindow @() 'F/full-window preview'
    if ($BeforeInput) { & $BeforeInput 'Esc' }
    [F3T11KeyboardNative]::SendKey($Hwnd, [uint32]$Process.Id, [uint16]0x1B)
    & $check $ObserveChromeRestored @() 'Escape/chrome restoration'
    return [pscustomobject]@{ status='PASS'; inputs=@('M','R','F','Esc') }
}
