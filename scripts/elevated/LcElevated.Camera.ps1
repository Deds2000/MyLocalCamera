# LcElevated.Camera.ps1 - criação/remoção da câmera virtual do produto (ADR 0002, F4-T06).
# Requer LcElevated.Common.ps1 e LcElevated.Actions.ps1 carregados antes. Carregar só define funções.
# MFCreateVirtualCamera (mfsensorgroup.dll, conforme mfvirtualcamera.h/mfsensorgroup.lib do SDK
# 10.0.22621) com valores fixos: nome "LocalCamera", sourceId = CLSID do produto,
# MFVirtualCameraType_SoftwareCameraSource (0), MFVirtualCameraLifetime_System (1),
# MFVirtualCameraAccess_AllUsers (1). Detecção pela cfgmgr32: interfaces KSCATEGORY_VIDEO_CAMERA
# de dispositivos SWD\VCAMDEVAPI com nome "LocalCamera" (DEVPKEY_DeviceInterface_FriendlyName,
# devpkey.h). A chave Control\DeviceInterfaces\{...} com valores VCamCreate_* do spike S1 não existe
# no Windows 11 26300 (M1.a, 2026-12-09). Remoção: recria o objeto com os mesmos valores fixos da
# criação e chama Remove(); MF_E_INVALIDREQUEST = câmera inexistente.

$LcCameraName = 'LocalCamera'
$LcVideoCameraCategory = [Guid]'e5323777-f976-4f5b-9b55-b94699c46e44'  # KSCATEGORY_VIDEO_CAMERA (ksmedia.h)
$LcHrInvalidRequest = [int]0xC00D36B2  # MF_E_INVALIDREQUEST (mferror.h)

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

    [StructLayout(LayoutKind.Sequential)] struct DevPropKey { public Guid fmtid; public uint pid; }
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_List_SizeW(out uint len, ref Guid cls, string dev, uint flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_ListW(ref Guid cls, string dev, char[] buf, uint len, uint flags);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode)]
    static extern int CM_Get_Device_Interface_PropertyW(string iface, ref DevPropKey key, out uint type,
        byte[] buf, ref uint size, uint flags);
    // Todas as interfaces registradas da categoria (CM_GET_DEVICE_INTERFACE_LIST_ALL_DEVICES = 1).
    public static string[] Interfaces(Guid category) {
        for (int attempt = 0; attempt < 3; attempt++) {
            uint len; int cr = CM_Get_Device_Interface_List_SizeW(out len, ref category, null, 1u);
            if (cr != 0) { throw new InvalidOperationException("CM_LIST_SIZE_" + cr); }
            char[] buf = new char[len];
            cr = CM_Get_Device_Interface_ListW(ref category, null, buf, len, 1u);
            if (cr == 0x1A) { continue; }  // CR_BUFFER_SMALL: a lista mudou entre as chamadas
            if (cr != 0) { throw new InvalidOperationException("CM_LIST_" + cr); }
            return new string(buf).Split(new[] { '\0' }, StringSplitOptions.RemoveEmptyEntries);
        }
        throw new InvalidOperationException("CM_LIST_UNSTABLE");
    }
    // DEVPKEY_DeviceInterface_FriendlyName (devpkey.h): {026e516e-b814-414b-83cd-856d6fef4822}, 2.
    public static string FriendlyName(string iface) {
        DevPropKey key = new DevPropKey { fmtid = new Guid("026e516e-b814-414b-83cd-856d6fef4822"), pid = 2 };
        uint type, size = 0;
        CM_Get_Device_Interface_PropertyW(iface, ref key, out type, null, ref size, 0u);
        if (size == 0 || size > 1024) { return null; }
        byte[] buf = new byte[size];
        if (CM_Get_Device_Interface_PropertyW(iface, ref key, out type, buf, ref size, 0u) != 0 || type != 0x12) { return null; }
        return System.Text.Encoding.Unicode.GetString(buf, 0, (int)size).TrimEnd('\0');
    }
}
'@
}

function Format-LcHresult([int]$Hr) { '0x{0:X8}' -f $Hr }

# Câmeras cujo sourceId é o CLSID do produto (metadados gravados pelo próprio Windows em HKLM).
# O Windows pode acrescentar um sufixo localizado ao nome da interface, como
# "LocalCamera (Câmera Virtual do Windows)" no MF. Aceita o nome fixo exato ou com sufixo entre parênteses.
function Test-LcCameraName([string]$Name) {
    if ([string]::IsNullOrEmpty($Name)) { return $false }
    if ([string]::Equals($Name, $LcCameraName, 'Ordinal')) { return $true }
    return ($Name.StartsWith("$LcCameraName (", [StringComparison]::Ordinal) -and $Name.EndsWith(')', [StringComparison]::Ordinal))
}

# Diagnóstico sanitizado das interfaces de câmera virtual vistas pelo executor (status): nomes de
# outras câmeras não são registrados.
function Get-LcVirtualCameraDiag {
    Initialize-LcVCam
    $out = New-Object Collections.ArrayList
    foreach ($iface in [LcVCam]::Interfaces($LcVideoCameraCategory)) {
        if ($iface -notmatch '#SWD#VCAMDEVAPI#') { continue }
        $name = [LcVCam]::FriendlyName($iface)
        $shown = if ($null -eq $name) { '<sem nome>' } elseif ($name.StartsWith($LcCameraName, [StringComparison]::Ordinal)) { $name } else { '<outra>' }
        [void]$out.Add(@{ name = $shown; matches = (Test-LcCameraName $name) })
    }
    return $out.ToArray()
}

function Get-LcCameraEntries {
    Initialize-LcVCam
    $list = New-Object Collections.ArrayList
    foreach ($iface in [LcVCam]::Interfaces($LcVideoCameraCategory)) {
        if ($iface -notmatch '#SWD#VCAMDEVAPI#') { continue }  # só câmeras virtuais (MFCreateVirtualCamera)
        if (Test-LcCameraName ([LcVCam]::FriendlyName($iface))) {
            # O nome lido só é comparado ao fixo; nunca é passado ao MFCreateVirtualCamera.
            [void]$list.Add(@{ nameMatches = $true; lifetime = $null; access = $null })
        }
    }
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

# Só a câmera com o nome e o CLSID fixos do produto é afetada por Remove().
function Invoke-LcRemoveCamera {
    Initialize-LcVCam
    # Mesmos valores fixos da criação (System, AllUsers): Remove() não depende da enumeração, que
    # pode não ver a interface. MF_E_INVALIDREQUEST = não havia câmera com esse nome e CLSID.
    $hr = [LcVCam]::Run($false, $LcCameraName, $LcConst.Clsid, 1, 1)
    $left = @(Get-LcCameraEntries).Count
    if ($hr -eq $LcHrInvalidRequest -and $left -eq 0) { return New-LcResult $true 'ALREADY_ABSENT' @{ cameraCount = 0 } }
    if ($hr -ge 0 -and $left -eq 0) { return New-LcResult $true 'OK' @{ cameraCount = 0 } }
    return New-LcResult $false 'CAMERA_REMOVE_FAILED' @{ cameraCount = $left; hresult = (Format-LcHresult $hr) }
}
