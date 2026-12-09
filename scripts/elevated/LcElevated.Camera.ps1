# LcElevated.Camera.ps1 - criação/remoção da câmera virtual do produto (ADR 0002, F4-T06).
# Requer LcElevated.Common.ps1 e LcElevated.Actions.ps1 carregados antes. Carregar só define funções.
# MFCreateVirtualCamera (mfsensorgroup.dll, conforme mfvirtualcamera.h/mfsensorgroup.lib do SDK
# 10.0.22621) com valores fixos: nome "LocalCamera", sourceId = CLSID do produto,
# MFVirtualCameraType_SoftwareCameraSource (0), MFVirtualCameraLifetime_System (1),
# MFVirtualCameraAccess_AllUsers (1). Remoção espelha spikes/s1/uninstall.ps1: lê os metadados
# da câmera nas chaves de interface de dispositivo e recria o objeto para chamar Remove().

$LcCameraName = 'LocalCamera'
$LcCameraInterfaceKey = 'SYSTEM\CurrentControlSet\Control\DeviceInterfaces\{e5323777-f976-4f5b-9b55-b94699c46e44}'

# Compilação sob demanda: só depois de TMP apontar para uma pasta protegida (executor/dev-setup).
function Initialize-LcVCam {
    if ('LcVCam' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class LcVCam {
    [DllImport("mfplat.dll", ExactSpelling = true)]
    static extern int MFStartup(uint version, uint flags);
    [DllImport("mfplat.dll", ExactSpelling = true)]
    static extern int MFShutdown();
    [DllImport("mfsensorgroup.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    static extern int MFCreateVirtualCamera(int type, int lifetime, int access, string friendlyName,
        string sourceId, IntPtr categories, uint categoryCount, out IntPtr camera);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int Fn0(IntPtr self);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int Fn1(IntPtr self, IntPtr arg);
    // Vtable de IMFVirtualCamera: IUnknown (3) + IMFAttributes (30) + AddDeviceSourceInfo,
    // AddProperty, AddRegistryEntry, Start (36), Stop, Remove (38), ..., Shutdown (43).
    const int StartSlot = 36, RemoveSlot = 38, ShutdownSlot = 43;
    static Delegate Slot(IntPtr obj, int index, Type t) {
        IntPtr vtbl = Marshal.ReadIntPtr(obj);
        return Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, index * IntPtr.Size), t);
    }
    // create = true: Start + Shutdown (persiste pelo lifetime System); false: Remove + Shutdown.
    public static int Run(bool create, string friendlyName, string sourceId, int lifetime, int access) {
        int hr = MFStartup(0x00020070u, 0u);  // MF_VERSION (mfapi.h)
        if (hr < 0) { return hr; }
        try {
            IntPtr cam;
            hr = MFCreateVirtualCamera(0, lifetime, access, friendlyName, sourceId, IntPtr.Zero, 0u, out cam);
            if (hr < 0) { return hr; }
            try {
                if (create) { hr = ((Fn1)Slot(cam, StartSlot, typeof(Fn1)))(cam, IntPtr.Zero); }
                else { hr = ((Fn0)Slot(cam, RemoveSlot, typeof(Fn0)))(cam); }
                int hrShutdown = ((Fn0)Slot(cam, ShutdownSlot, typeof(Fn0)))(cam);
                return hr < 0 ? hr : hrShutdown;
            } finally { Marshal.Release(cam); }
        } finally { MFShutdown(); }
    }
}
'@
}

function Format-LcHresult([int]$Hr) { '0x{0:X8}' -f $Hr }

# Câmeras cujo sourceId é o CLSID do produto (metadados gravados pelo próprio Windows em HKLM).
function Get-LcCameraEntries {
    $list = New-Object Collections.ArrayList
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $k = $base.OpenSubKey($LcCameraInterfaceKey)
        if ($null -eq $k) { return }
        try {
            foreach ($n in $k.GetSubKeyNames()) {
                $s = $k.OpenSubKey($n)
                if ($null -eq $s) { continue }
                try {
                    if ([string]::Equals([string]$s.GetValue('DeviceInterface_VCamCreate_SourceId'), $LcConst.Clsid, 'OrdinalIgnoreCase')) {
                        # O nome gravado só é comparado ao fixo; nunca é passado ao MFCreateVirtualCamera.
                        [void]$list.Add(@{ nameMatches = [string]::Equals([string]$s.GetValue('DeviceInterface_VCamCreate_FriendlyName'), $LcCameraName, 'Ordinal')
                            lifetime = $s.GetValue('DeviceInterface_VCamCreate_Lifetime')
                            access = $s.GetValue('DeviceInterface_VCamCreate_Access') })
                    }
                } finally { $s.Dispose() }
            }
        } finally { $k.Dispose() }
    } finally { $base.Dispose() }
    # Sem vírgula unária: os chamadores usam @(...); com ', ' o array vazio virava 1 elemento.
    return $list.ToArray()
}

# Idempotente: se já existe câmera com o CLSID do produto, não cria outra (FT-4.04).
function Invoke-LcCreateCamera {
    $existing = @(Get-LcCameraEntries)
    if (@($existing | Where-Object { -not $_.nameMatches }).Count -gt 0) { return New-LcResult $false 'CAMERA_NAME_MISMATCH' @{ cameraCount = $existing.Count } }
    if ($existing.Count -gt 0) { return New-LcResult $true 'ALREADY_PRESENT' @{ cameraCount = $existing.Count } }
    if (-not [IO.File]::Exists($LcConst.DllDest)) { return New-LcResult $false 'DLL_NOT_INSTALLED' $null }
    Initialize-LcVCam
    $hr = [LcVCam]::Run($true, $LcCameraName, $LcConst.Clsid, 1, 1)
    if ($hr -lt 0) { return New-LcResult $false 'CAMERA_CREATE_FAILED' @{ hresult = (Format-LcHresult $hr) } }
    return New-LcResult $true 'OK' @{ cameraCount = @(Get-LcCameraEntries).Count }
}

# Remove as câmeras com o CLSID do produto e o nome fixo; lifetime/access gravados (validados 0..1).
# Câmera com nosso CLSID e outro nome: não é removida e o resultado sai CAMERA_NAME_MISMATCH.
function Invoke-LcRemoveCamera {
    $entries = @(Get-LcCameraEntries)
    if ($entries.Count -eq 0) { return New-LcResult $true 'ALREADY_ABSENT' @{ cameraCount = 0 } }
    Initialize-LcVCam
    $errors = New-Object Collections.ArrayList
    foreach ($e in $entries) {
        if (-not $e.nameMatches) { [void]$errors.Add('CAMERA_NAME_MISMATCH'); continue }  # não é a câmera que criamos
        $lifetime = 1; $access = 0  # padrões do spike S1 quando o valor não existe
        if ($null -ne $e.lifetime) { $lifetime = [int]$e.lifetime }
        if ($null -ne $e.access) { $access = [int]$e.access }
        if ($lifetime -notin 0, 1 -or $access -notin 0, 1) { [void]$errors.Add('CAMERA_METADATA_INVALID'); continue }
        $hr = [LcVCam]::Run($false, $LcCameraName, $LcConst.Clsid, $lifetime, $access)
        if ($hr -lt 0) { [void]$errors.Add((Format-LcHresult $hr)) }
    }
    $left = @(Get-LcCameraEntries).Count
    if ($left -eq 0) { return New-LcResult $true 'OK' @{ cameraCount = 0 } }
    $code = if ($errors -contains 'CAMERA_NAME_MISMATCH') { 'CAMERA_NAME_MISMATCH' } else { 'CAMERA_REMOVE_FAILED' }
    return New-LcResult $false $code @{ cameraCount = $left; errors = @($errors) }
}
