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
        if ($iface -notmatch 'SWD#VCAMDEVAPI#') { continue }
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
        if ($iface -notmatch 'SWD#VCAMDEVAPI#') { continue }  # só câmeras virtuais (MFCreateVirtualCamera)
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

# --- ST-4.05 (F4-T01): rastreamento ETW de I/O de arquivo dos processos que carregam a DLL ---
# Duas sessões de nome fixo, sem parâmetros vindos do pedido: Kernel-File só com aberturas
# (KERNEL_FILE_KEYWORD_CREATE 0x80 = evento 12; CREATE_NEW_FILE 0x1000 = evento 30) e
# Kernel-Process só com ImageLoad (0x40 = evento 5; "Process %3 had an image loaded with name %7").
# Arquivos .etl circulares de no máximo 256 MB em tmp\ (só Administradores/SYSTEM). A análise roda
# aqui, como SYSTEM, e devolve só contagens e até 5 caminhos sanitizados; os .etl são apagados.
$LcEtwSessions = [ordered]@{
    'LocalCameraST405File'  = @{ provider = '{EDD08927-9CC4-4E65-B970-C2560FB5C289}'; keywords = '0x1080' }
    'LocalCameraST405Image' = @{ provider = '{22FB2CD6-0E7B-422B-A0C7-2FAD1FD0E716}'; keywords = '0x40' }
}

function Invoke-LcLogman([string[]]$Arguments) {
    $exe = Join-Path ([Environment]::SystemDirectory) 'logman.exe'
    $null = & $exe @Arguments 2>&1
    return $LASTEXITCODE
}

function Stop-LcEtwSessions {
    foreach ($n in $LcEtwSessions.Keys) { $null = Invoke-LcLogman @('stop', $n, '-ets') }
}

function Invoke-LcEtwStart {
    Stop-LcEtwSessions  # idempotente: recomeça do zero
    foreach ($n in $LcEtwSessions.Keys) {
        $etl = "$($LcConst.TmpDir)\$n.etl"
        if ([IO.File]::Exists($etl)) { [IO.File]::Delete($etl) }
        $s = $LcEtwSessions[$n]
        $code = Invoke-LcLogman @('start', $n, '-ets', '-p', $s.provider, $s.keywords, '4', '-o', $etl, '-f', 'bincirc', '-max', '256')
        if ($code -ne 0) {
            Stop-LcEtwSessions
            return New-LcResult $false 'ETW_START_FAILED' @{ session = $n; exitCode = $code }
        }
    }
    return New-LcResult $true 'OK' @{ sessions = @($LcEtwSessions.Keys) }
}

# Lê um .etl em ordem (EventLogReader, sem módulo); devolve os eventos com os IDs pedidos.
function Read-LcEtl([string]$Path, [int[]]$Ids) {
    $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery($Path, [Diagnostics.Eventing.Reader.PathType]::FilePath)
    $reader = New-Object Diagnostics.Eventing.Reader.EventLogReader($q)
    $list = New-Object Collections.ArrayList
    try {
        while ($null -ne ($e = $reader.ReadEvent())) {
            try {
                if ($Ids -contains $e.Id) {
                    $props = @($e.Properties | ForEach-Object { $_.Value })
                    [void]$list.Add(@{ id = $e.Id; pid = $e.ProcessId; props = $props })
                }
            } finally { $e.Dispose() }
        }
    } finally { $reader.Dispose() }
    return $list.ToArray()
}

function Invoke-LcEtwStop {
    Stop-LcEtwSessions
    $fileEtl = "$($LcConst.TmpDir)\LocalCameraST405File.etl"
    $imageEtl = "$($LcConst.TmpDir)\LocalCameraST405Image.etl"
    if (-not [IO.File]::Exists($fileEtl) -or -not [IO.File]::Exists($imageEtl)) { return New-LcResult $false 'ETW_NOT_RUNNING' $null }
    try {
        # Processos que carregaram a DLL (ImageLoad: %3 = processo, %7 = imagem).
        $pids = New-Object Collections.Generic.HashSet[int]
        $imageEvents = @(Read-LcEtl $imageEtl @(5))
        foreach ($e in $imageEvents) {
            $image = @($e.props | Where-Object { $_ -is [string] -and $_.EndsWith("\$($LcConst.DllName)", 'OrdinalIgnoreCase') })
            if ($image.Count -gt 0) {
                $p = if ($e.props.Count -ge 3 -and $e.props[2] -is [ValueType]) { [int]$e.props[2] } else { [int]$e.pid }
                [void]$pids.Add($p)
            }
        }
        $fs = Get-CimInstance -ClassName Win32_Service -Filter "Name='FrameServer'"
        $fsPid = if ($fs) { [int]$fs.ProcessId } else { 0 }
        $dllProcesses = $pids.Count; $loadedInFs = ($fsPid -ne 0 -and $pids.Contains($fsPid))
        # O FrameServer é analisado sempre: no controle (sem a DLL) mede o que o serviço faz sozinho.
        if ($fsPid -ne 0) { [void]$pids.Add($fsPid) }
        # Nomes fora desta lista viram <x> (pastas de outros apps do usuário não vão para a evidência).
        $keep = @('AppData', 'Local', 'LocalLow', 'Roaming', 'LocalCamera', 'elevated', 'Microsoft', 'Packages', 'Temp', 'Windows')
        $leaf = Split-Path -Leaf (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Get-LcUserElevatedDir (Get-LcAllowedUserSid))))))
        $profileMark = "\Users\$leaf\"
        # Atribuição por processo: o executor da E1 também carrega a DLL (MFCreateVirtualCamera no
        # create-camera) e lê o pedido no perfil; o critério do ST-4.05 vale para o FrameServer.
        $total = 0; $profileHits = 0; $otherUsersHits = 0; $fsOpens = 0; $fsProfileHits = 0; $fsLcHits = 0
        # Mecanismo: o FrameServer abre a imagem (.exe) de cada app cliente; o vcam-probe é um cliente fora do perfil.
        $fsExt = @{}; $fsProbeImage = 0
        $samples = New-Object Collections.ArrayList
        foreach ($e in @(Read-LcEtl $fileEtl @(12, 30))) {
            if (-not $pids.Contains([int]$e.pid)) { continue }
            $isFs = ($fsPid -ne 0 -and [int]$e.pid -eq $fsPid)
            $total++
            if ($isFs) { $fsOpens++ }
            $name = @($e.props | Where-Object { $_ -is [string] -and $_.StartsWith('\') }) | Select-Object -First 1
            if ($null -eq $name) { continue }
            if ($isFs -and $name.EndsWith('\vcam-probe.exe', [StringComparison]::OrdinalIgnoreCase)) { $fsProbeImage++ }
            $i = $name.IndexOf($profileMark, [StringComparison]::OrdinalIgnoreCase)
            if ($i -ge 0) {
                $profileHits++
                if ($isFs) {
                    $fsProfileHits++
                    $leafName = $name.Split('\')[-1]
                    $ext = if ($leafName.Contains('.')) { $leafName.Substring($leafName.LastIndexOf('.')).ToLowerInvariant() } else { '<sem-extensao>' }
                    $fsExt[$ext] = 1 + $(if ($fsExt.ContainsKey($ext)) { $fsExt[$ext] } else { 0 })
                }
                if ($isFs -and $name.IndexOf('\LocalCamera', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $fsLcHits++ }
                # Amostras distintas por processo (até 6 de cada), 4 níveis abaixo do perfil.
                $rest = @($name.Substring($i + $profileMark.Length).Split('\') | Select-Object -First 4 |
                        ForEach-Object { if ($keep -contains $_) { $_ } else { '<x>' } }) -join '\'
                $tag = $(if ($isFs) { 'frameserver:' } else { 'outro:' }) + "<perfil>\$rest"
                $sameKind = @($samples | Where-Object { $_.StartsWith($tag.Split(':')[0] + ':') }).Count
                if ($sameKind -lt 6 -and -not $samples.Contains($tag)) { [void]$samples.Add($tag) }
            } elseif ($name.IndexOf('\Users\', [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
                $name.IndexOf('\Users\Public\', [StringComparison]::OrdinalIgnoreCase) -lt 0) { $otherUsersHits++ }
        }
        return New-LcResult $true 'OK' @{ imageLoadEvents = $imageEvents.Count; dllLoadProcesses = $dllProcesses
            loadedInFrameServer = $loadedInFs; dllProcessFileOpens = $total; frameServerLocalCameraHits = $fsLcHits
            frameServerProfileExtensions = $fsExt; frameServerOpenedProbeImage = $fsProbeImage
            profileHits = $profileHits; otherUsersHits = $otherUsersHits; profileSamples = @($samples)
            frameServerFileOpens = $fsOpens; frameServerProfileHits = $fsProfileHits }
    } finally {
        foreach ($f in $fileEtl, $imageEtl) { if ([IO.File]::Exists($f)) { [IO.File]::Delete($f) } }
    }
}
