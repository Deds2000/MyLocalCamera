# LcElevated.Common.ps1 - constantes, validação do pedido e utilitários de caminho/ACL do executor
# E1 (docs/planning/fase-4-execucao.md §3.3). Carregar só define valores e funções.
# DLL de origem: saída Release do gerador "Visual Studio 17 2022 -A x64" (multi-config), F4-T01.
$LcRepoRoot = 'D:\Repositorios\MyLocalCamera'
$LcConst = @{
    TaskName        = 'LocalCamera-DevElevated'
    EventSource     = 'LocalCamera-DevElevated'
    Clsid           = '{B9F21301-DF91-4F89-AA49-94484F37218E}'  # camera_ids.h
    # Raiz em Program Files (não administradores não criam pastas ali), separada da pasta do
    # produto (C:\Program Files\LocalCamera), para que a limpeza do produto nunca a toque.
    DevRoot         = 'C:\Program Files\LocalCameraDev'
    ElevRoot        = 'C:\Program Files\LocalCameraDev\elevated'
    LogDir          = 'C:\Program Files\LocalCameraDev\elevated\log'
    StagingDir      = 'C:\Program Files\LocalCameraDev\elevated\staging'
    ResultsDir      = 'C:\Program Files\LocalCameraDev\elevated\results'  # Usuários: só leitura
    TmpDir          = 'C:\Program Files\LocalCameraDev\elevated\tmp'      # só Administradores/SYSTEM
    AllowedUserFile = 'C:\Program Files\LocalCameraDev\elevated\allowed-user.sid'  # SID de quem instalou
    PinFile         = 'C:\Program Files\LocalCameraDev\elevated\pinned-dll.sha256'  # opcional
    ProductRegKey   = 'SOFTWARE\LocalCamera'  # HKLM; valor REG_SZ AllowedUserSid (lido pela DLL)
    AllowedSidValue = 'AllowedUserSid'
    ScriptNames     = @('Invoke-LcElevated.ps1', 'LcElevated.Common.ps1', 'LcElevated.Actions.ps1',
        'Uninstall-LcElevatedTask.ps1', 'Set-LcPinnedDll.ps1', 'LcElevated.Camera.ps1')
    ResultMaxAgeHours = 24
    RepoRoot        = $LcRepoRoot
    DllSource       = "$LcRepoRoot\build\virtualcam-vs2022\Release\LocalCameraMediaSource.dll"
    DllName         = 'LocalCameraMediaSource.dll'
    InstallDir      = 'C:\Program Files\LocalCamera'
    DllDest         = 'C:\Program Files\LocalCamera\LocalCameraMediaSource.dll'
    DllMaxBytes     = 64MB
    DesktopExe      = "$LcRepoRoot\target\release\desktop.exe"
    FwName          = 'LocalCamera-DevE1-TCP-48650'
    FwDisplayName   = 'LocalCamera Dev E1 TCP 48650'
    FwDescription   = 'LocalCamera dev E1'
    Port            = 48650
    MaxRequestBytes = 4096
    IdPattern       = '^[A-Za-z0-9-]{1,36}$'
    WatchdogMs      = 600000
    Actions         = @('status', 'install-files', 'remove-files', 'register-clsid',
        'unregister-clsid', 'firewall-add', 'firewall-remove', 'restart-frameserver',
        'etw-start', 'etw-stop', 'cleanup-all', 'create-camera', 'remove-camera',
        'install-obs-virtualcam', 'remove-obs-virtualcam')
    # OBS VirtualCam (FT-4.10): DLLs e CLSID do instalador oficial do OBS
    # (virtualcam-install.bat/-uninstall.bat), com bitness correta por vista.
    # Caminho do layout OBS 33.x (core\win-dshow\data; no 32.x era
    # data\obs-plugins\win-dshow). Host atual: OBS 33.0.3 (verificado no bat oficial).
    ObsVcamDir      = 'C:\Program Files\obs-studio\core\win-dshow\data'
    ObsVcamClsid    = '{A3FCE0F5-3493-419F-958A-ABA1250EC20B}'
    ObsVcamDll64    = 'obs-virtualcam-module64.dll'
    ObsVcamDll32    = 'obs-virtualcam-module32.dll'
}
# SIDs bem conhecidos: Administradores, SYSTEM, Usuários, LocalService, ALL APPLICATION PACKAGES.
$LcSid = @{ Admins = 'S-1-5-32-544'; System = 'S-1-5-18'; Users = 'S-1-5-32-545'
    LocalService = 'S-1-5-19'; AllAppPackages = 'S-1-15-2-1' }
# Leitores da DLL instalada (o Frame Server roda como LocalService).
$LcDllReaders = @($LcSid.Users, $LcSid.LocalService, $LcSid.AllAppPackages)

# Compilação sob demanda: no Windows PowerShell 5.1 o Add-Type grava em %TMP%; o executor
# só chama esta função depois de apontar TMP para a pasta protegida.
function Initialize-LcNative {
    if ('LcNative' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Threading;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class LcNative {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sa,
        uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern uint GetFinalPathNameByHandleW(SafeFileHandle h, StringBuilder buf, uint len, uint flags);
    [StructLayout(LayoutKind.Sequential)]
    struct Bhfi { public uint Attr, C1, C2, A1, A2, W1, W2, Vol, SizeHi, SizeLo, Links, IdxHi, IdxLo; }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle h, out Bhfi info);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetFileInformationByHandle(SafeFileHandle h, int cls, ref byte value, uint size);
    static Timer watchdog;

    // Modos fixos; sempre FILE_FLAG_OPEN_REPARSE_POINT (nunca segue link no último componente).
    // 0 = pedido: GENERIC_READ|DELETE, exclusivo, OPEN_EXISTING.
    // 2 = origem da DLL: GENERIC_READ, compartilhamento só de leitura, OPEN_EXISTING.
    // 3 = exclusão: DELETE|FILE_READ_ATTRIBUTES, abre também pastas (BACKUP_SEMANTICS).
    public static SafeFileHandle Open(string path, int mode) {
        uint access, share = 0, flags = 0x00200080u;
        if (mode == 0) { access = 0x80010000u; }
        else if (mode == 2) { access = 0x80000000u; share = 1; }
        else if (mode == 3) { access = 0x00010080u; share = 7; flags = 0x02200000u; }
        else { throw new ArgumentOutOfRangeException("mode"); }
        SafeFileHandle h = CreateFileW(path, access, share, IntPtr.Zero, 3, flags, IntPtr.Zero);
        if (h.IsInvalid) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
        return h;
    }
    // Apaga um arquivo ou pasta vazia sem seguir link; recusa reparse point ou tipo inesperado.
    public static void DeleteNoFollow(string path, bool isDir) {
        using (SafeFileHandle h = Open(path, 3)) {
            uint links; long size; uint attr = Info(h, out links, out size);
            if ((attr & 0x400u) != 0) { throw new IOException("REPARSE_POINT"); }
            if (((attr & 0x10u) != 0) != isDir) { throw new IOException("TYPE_MISMATCH"); }
            MarkDelete(h);
        }
    }
    public static string FinalPath(SafeFileHandle h) {
        StringBuilder sb = new StringBuilder(1024);
        uint n = GetFinalPathNameByHandleW(h, sb, 1024, 0);
        if (n == 0 || n >= 1024) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
        return sb.ToString();
    }
    public static uint Info(SafeFileHandle h, out uint links, out long size) {
        Bhfi i;
        if (!GetFileInformationByHandle(h, out i)) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
        links = i.Links; size = ((long)i.SizeHi << 32) | i.SizeLo; return i.Attr;
    }
    // FileDispositionInfo (4): apaga quando o último handle fechar.
    public static void MarkDelete(SafeFileHandle h) {
        byte del = 1;
        if (!SetFileInformationByHandle(h, 4, ref del, 1)) { throw new Win32Exception(Marshal.GetLastWin32Error()); }
    }
    // Os dois métodos abaixo fecham o handle ao terminar.
    public static byte[] ReadMax(SafeFileHandle h, int max) {
        using (FileStream fs = new FileStream(h, FileAccess.Read, 1, false)) {
            byte[] buf = new byte[max]; int total = 0, n;
            while (total < max && (n = fs.Read(buf, total, max - total)) > 0) { total += n; }
            Array.Resize(ref buf, total); return buf;
        }
    }
    public static void CopyTo(SafeFileHandle src, string dst) {
        using (FileStream s = new FileStream(src, FileAccess.Read, 81920, false))
        using (FileStream d = new FileStream(dst, FileMode.CreateNew, FileAccess.Write, FileShare.None)) { s.CopyTo(d); }
    }
    // Watchdog interno: ao vencer, registra uma linha fixa no log e encerra o processo.
    public static void StartWatchdog(int ms, string logPath) {
        watchdog = new Timer(delegate (object state) {
            try {
                File.AppendAllText(logPath, "{\"event\":\"watchdog_timeout\",\"code\":\"WATCHDOG_TIMEOUT\",\"utc\":\""
                    + DateTime.UtcNow.ToString("o") + "\"}\n");
            } catch (Exception) { }
            Environment.Exit(124);
        }, null, ms, Timeout.Infinite);
    }
}
'@
}

# Sintaxe (pura): caminho absoluto local, sem '..', '.', ADS, curingas ou UNC, já canônico.
function Test-LcPathSyntax([string]$Path) {
    if ([string]::IsNullOrEmpty($Path) -or $Path.Length -gt 240) { return $false }
    if ($Path -notmatch '^[A-Za-z]:\\[^\\]' -or $Path -match '(^|\\)\.{1,2}(\\|$)') { return $false }
    if ($Path -match '[*?"<>|/%]' -or $Path.IndexOf(':', 2) -ge 0 -or $Path.EndsWith('\')) { return $false }
    return [string]::Equals([IO.Path]::GetFullPath($Path), $Path, 'OrdinalIgnoreCase')
}

# Sintaxe válida e nenhum reparse point em componente existente (inclusive o próprio alvo).
function Test-LcPathSafe([string]$Path) {
    if (-not (Test-LcPathSyntax $Path)) { return $false }
    $cur = $Path
    while ($cur) {
        $attr = $null
        try { $attr = [IO.File]::GetAttributes($cur) }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { $attr = $null }
        catch { return $false }
        if ($null -ne $attr -and ($attr -band [IO.FileAttributes]::ReparsePoint)) { return $false }
        $cur = [IO.Path]::GetDirectoryName($cur)
    }
    return $true
}

# Confere, pelo handle já aberto, que o arquivo é exatamente o caminho esperado.
function Test-LcHandlePath($Handle, [string]$Expected) {
    $final = [LcNative]::FinalPath($Handle)
    return [string]::Equals($final, '\\?\' + $Expected, 'OrdinalIgnoreCase')
}

# Lê request.json de $Dir: abre exclusivo (sem seguir link), confere caminho final,
# rejeita reparse point, diretório e hardlink, marca para apagar e lê no máximo 4 KB + 1.
function Read-LcRequestFile([string]$Dir) {
    $fail = { param($c) @{ ok = $false; code = $c; bytes = $null } }
    $path = "$Dir\request.json"
    if (-not (Test-LcPathSafe $Dir) -or -not (Test-LcPathSafe $path)) { return & $fail 'REQUEST_UNSAFE_PATH' }
    if (-not [IO.File]::Exists($path)) { return & $fail 'REQUEST_MISSING' }
    try { $h = [LcNative]::Open($path, 0) } catch { return & $fail 'REQUEST_OPEN_FAILED' }
    try {
        if (-not (Test-LcHandlePath $h $path)) { return & $fail 'REQUEST_PATH_MISMATCH' }
        $links = [uint32]0; $size = [int64]0
        $attr = [LcNative]::Info($h, [ref]$links, [ref]$size)
        if (($attr -band 0x410) -ne 0) { return & $fail 'REQUEST_NOT_REGULAR' }
        if ($links -ne 1) { return & $fail 'REQUEST_HARDLINK' }
        [LcNative]::MarkDelete($h)  # apagado ao ler: execução única, sem replay
        $bytes = [LcNative]::ReadMax($h, $LcConst.MaxRequestBytes + 1)
        $h = $null
        return @{ ok = $true; code = 'OK'; bytes = $bytes }
    } finally { if ($null -ne $h) { $h.Dispose() } }
}

# Validação estrita do pedido (entrada hostil). Retorna id só se o id for válido.
function ConvertFrom-LcRequestBytes([byte[]]$Bytes) {
    $r = @{ ok = $false; code = ''; id = $null; action = $null }
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { $r.code = 'REQUEST_EMPTY'; return $r }
    if ($Bytes.Length -gt $LcConst.MaxRequestBytes) { $r.code = 'REQUEST_TOO_LARGE'; return $r }
    $off = 0
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) { $off = 3 }
    try { $text = (New-Object Text.UTF8Encoding($false, $true)).GetString($Bytes, $off, $Bytes.Length - $off) }
    catch { $r.code = 'REQUEST_ENCODING'; return $r }
    # Só os caracteres que um pedido válido precisa: sem escapes, aspas simples, pontos ou colchetes.
    if ($text -cnotmatch '^[A-Za-z0-9{}":,\- \t\r\n]+$') { $r.code = 'REQUEST_CHARSET'; return $r }
    # Exatamente três chaves no documento inteiro (detecta duplicadas e params não vazio).
    if ([regex]::Matches($text, '"[^"]*"\s*:').Count -ne 3) { $r.code = 'REQUEST_SCHEMA'; return $r }
    try { $obj = ConvertFrom-Json -InputObject $text -ErrorAction Stop } catch { $r.code = 'REQUEST_JSON'; return $r }
    if ($null -eq $obj -or $obj.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') {
        $r.code = 'REQUEST_SCHEMA'; return $r
    }
    $names = @($obj.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object)
    if (($names -join ',') -cne 'action,id,params') { $r.code = 'REQUEST_SCHEMA'; return $r }
    $id = $obj.PSObject.Properties['id'].Value
    if ($id -isnot [string] -or $id -cnotmatch $LcConst.IdPattern) { $r.code = 'REQUEST_BAD_ID'; return $r }
    $r.id = $id
    $action = $obj.PSObject.Properties['action'].Value
    if ($action -isnot [string] -or $LcConst.Actions -cnotcontains $action) { $r.code = 'REQUEST_BAD_ACTION'; return $r }
    $params = $obj.PSObject.Properties['params'].Value
    if ($null -eq $params -or $params.GetType().FullName -ne 'System.Management.Automation.PSCustomObject' -or
        @($params.PSObject.Properties).Count -ne 0) { $r.code = 'REQUEST_BAD_PARAMS'; return $r }
    $r.action = $action; $r.ok = $true; $r.code = 'OK'
    return $r
}

# SID do usuário autorizado: só contas de usuário (S-1-5-21-...), nunca SYSTEM/serviços.
function Test-LcUserSid([string]$Sid) { return ($Sid -cmatch '^S-1-5-21-\d{1,10}-\d{1,10}-\d{1,10}-\d{1,10}$') }

# Lê o SID do usuário autorizado gravado pelo instalador (arquivo protegido).
function Get-LcAllowedUserSid {
    $sid = ([IO.File]::ReadAllText($LcConst.AllowedUserFile)).Trim()
    if (-not (Test-LcUserSid $sid)) { throw 'ALLOWED_SID_INVALID' }
    return $sid
}

# Pura: ProfileImagePath bruto (não expandido) + unidade do sistema => pasta de pedidos.
# Só aceita %SystemDrive% como variável; qualquer outra, UNC ou caminho relativo é recusado.
function ConvertTo-LcUserElevatedDir([string]$RawProfilePath, [string]$SystemDrive) {
    if ($SystemDrive -cnotmatch '^[A-Za-z]:$') { throw 'SYSTEM_DRIVE_INVALID' }
    $profDir = ([string]$RawProfilePath) -ireplace '%SystemDrive%', $SystemDrive
    $dir = "$profDir\AppData\Local\LocalCamera\elevated"
    if ([string]::IsNullOrEmpty($RawProfilePath) -or -not (Test-LcPathSyntax $dir)) { throw 'PROFILE_PATH_INVALID' }
    return $dir
}

# Pasta de pedidos do usuário autorizado, derivada do ProfileList (HKLM), sem variáveis de ambiente.
function Get-LcUserElevatedDir([string]$Sid) {
    if (-not (Test-LcUserSid $Sid)) { throw 'SID_INVALID' }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $k = $base.OpenSubKey("SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$Sid")
        if ($null -eq $k) { throw 'PROFILE_NOT_FOUND' }
        try { $raw = [string]$k.GetValue('ProfileImagePath', $null, 'DoNotExpandEnvironmentNames') } finally { $k.Dispose() }
    } finally { $base.Dispose() }
    $drive = [IO.Path]::GetPathRoot([Environment]::SystemDirectory).TrimEnd('\')
    return ConvertTo-LcUserElevatedDir $raw $drive
}

function Test-LcSha256Hex([string]$Value) { return ($Value -match '^[0-9A-Fa-f]{64}$') } # SHA-256 em hex

# Resultado na pasta protegida (Usuários só leem): arquivo novo, nunca sobrescreve.
function Write-LcResultFile([string]$Dir, [string]$Id, [string]$Text) {
    if ($Id -cnotmatch $LcConst.IdPattern) { throw 'RESULT_BAD_ID' }
    $path = "$Dir\result-$Id.json"
    if (-not (Test-LcPathSafe $Dir) -or -not (Test-LcPathSafe $path)) { throw 'RESULT_UNSAFE_PATH' }
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($Text)
    $fs = New-Object IO.FileStream($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
}

# Poda resultados antigos: só arquivos result-*.json diretamente na pasta, sem recursão.
function Remove-LcOldResults([string]$Dir, [int]$MaxAgeHours) {
    if (-not (Test-LcPathSafe $Dir)) { return }
    $limit = [DateTime]::UtcNow.AddHours(-$MaxAgeHours)
    foreach ($f in [IO.Directory]::GetFiles($Dir, 'result-*.json')) {
        try { if ([IO.File]::GetLastWriteTimeUtc($f) -lt $limit) { [LcNative]::DeleteNoFollow($f, $false) } } catch { }
    }
}

# ACL protegida (herança redefinida): dono Administradores; controle total só para
# Administradores/SYSTEM; leitura e execução para os SIDs indicados.
function Set-LcProtectedAcl([string]$Path, [string[]]$ReaderSids) {
    $isDir = [IO.Directory]::Exists($Path)
    if ($isDir) { $acl = New-Object Security.AccessControl.DirectorySecurity; $inh = 'ContainerInherit, ObjectInherit' }
    else { $acl = New-Object Security.AccessControl.FileSecurity; $inh = 'None' }
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier $LcSid.Admins))
    $rules = @(@($LcSid.Admins, 'FullControl'), @($LcSid.System, 'FullControl'))
    foreach ($s in $ReaderSids) { $rules += , @($s, 'ReadAndExecute') }
    foreach ($r in $rules) {
        $sid = New-Object Security.Principal.SecurityIdentifier $r[0]
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid, $r[1], $inh, 'None', 'Allow')))
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}

# Log JSONL sanitizado (fonte autoritativa) e evento no Event Log.
function Write-LcLog([hashtable]$Entry) {
    $Entry['utc'] = [DateTime]::UtcNow.ToString('o'); $Entry['pid'] = $PID
    $line = (ConvertTo-Json -InputObject $Entry -Compress -Depth 6) + "`n"
    [IO.File]::AppendAllText((Get-LcLogPath), $line, (New-Object Text.UTF8Encoding($false)))
}
function Get-LcLogPath { "$($LcConst.LogDir)\elevated-$([DateTime]::UtcNow.ToString('yyyyMMdd')).jsonl" }
function Write-LcEvent([int]$EventId, [string]$Type, [string]$Message) {
    try { [Diagnostics.EventLog]::WriteEntry($LcConst.EventSource, $Message, $Type, $EventId) } catch { }
}
