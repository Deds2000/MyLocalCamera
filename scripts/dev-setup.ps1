# dev-setup.ps1 - instalação de desenvolvimento da câmera virtual (F4-T06, ADR 0002). Sem regsvr32.
# Executar de um cmd.exe ELEVADO, a partir da cópia numa pasta só de administradores com dev-setup.ps1 e
# a subpasta elevated\, depois de conferir o manifesto (ver scripts\elevated\README.md):
#   C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File <cópia>\dev-setup.ps1 [-Uninstall]
# Instalar: install-files -> register-clsid (+AllowedUserSid) -> create-camera -> firewall-add.
# -Uninstall: remove-camera -> firewall-remove -> unregister-clsid -> remove-files.
# Usa as mesmas funções do executor E1 (elevated\LcElevated.*.ps1), lidas e verificadas no handle.
# AllowedUserSid: SID do usuário do token elevado. No modo de aprovação de administrador do UAC, o
# token elevado e o token vinculado (filtrado) são da mesma conta, logo esse é o SID de quem invocou.
# Com credenciais de outra conta (elevação "por cima do ombro"), o token é de outro usuário: o script
# compara com o usuário interativo do console (Win32_ComputerSystem.UserName) e recusa se divergir.
# Saída: JSON em stdout. Códigos: 0 ok; 1 falha de etapa; 2 pré-condição (preflight).
[CmdletBinding()]
param([switch]$Uninstall)

# Preâmbulo (antes de qualquer cmdlet): módulos só do diretório do sistema (caminho via API, não
# por variável de ambiente), sem autoload, e importação explícita por caminho completo.
$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"
$PSModuleAutoLoadingPreference = 'None'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use o Windows PowerShell 5.1 (powershell.exe).' }
foreach ($LcMod in @('Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Security', 'CimCmdlets', 'NetSecurity')) {
    Import-Module "$env:PSModulePath\$LcMod\$LcMod.psd1" -ErrorAction Stop
}

# Próprio SHA-256 (comparar com a linha dev-setup.ps1 do manifesto informado pelo manager no chat).
[Console]::Error.WriteLine("SHA-256 deste dev-setup: $((Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash.ToLowerInvariant())")

$ErrorActionPreference = 'Stop'
$ConfirmPreference = 'None'
Set-StrictMode -Version 2.0
# Layout instalado (F9-T02): <INSTDIR>\resources\dev-setup.ps1 com <INSTDIR>\desktop.exe ao lado. Derivado só de
# $PSScriptRoot (sem parâmetro, sem variável de ambiente); a pasta ainda passa por Test-LcTrustedDir adiante.
$LcInstDir = [IO.Path]::GetDirectoryName($PSScriptRoot)
$LcInstalled = ([IO.Path]::GetFileName($PSScriptRoot) -ieq 'resources') -and -not [string]::IsNullOrEmpty($LcInstDir) -and
    [IO.File]::Exists((Join-Path $LcInstDir 'desktop.exe'))
$summary = [ordered]@{ mode = $(if ($Uninstall) { 'uninstall' } else { 'install' }); layout = $(if ($LcInstalled) { 'installed' } else { 'dev' })
    ok = $false; code = ''; steps = [ordered]@{} }
function Exit-LcSetup([int]$ExitCode, [string]$Code) {
    $summary.code = $Code; $summary.ok = ($ExitCode -eq 0)
    ConvertTo-Json -InputObject $summary -Depth 6
    exit $ExitCode
}

# --- Bootstrap verificado (texto idêntico em Invoke-LcElevated, Uninstall-LcElevatedTask e Set-LcPinnedDll) ---
# DACL confiável: dono Administradores/SYSTEM/TrustedInstaller e nenhuma ACE de escrita, exclusão
# ou troca de permissão/dono para outros SIDs (inclui GENERIC_ALL/GENERIC_WRITE).
function Test-LcTrustedAcl($Security, [bool]$RequireProtected) {
    $trusted = @('S-1-5-32-544', 'S-1-5-18', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    if ($RequireProtected -and -not $Security.AreAccessRulesProtected) { return $false }
    if ($trusted -notcontains $Security.GetOwner([Security.Principal.SecurityIdentifier]).Value) { return $false }
    foreach ($r in $Security.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($r.AccessControlType -ne 'Allow' -or $trusted -contains $r.IdentityReference.Value) { continue }
        # ACE só de herança de CREATOR OWNER (padrão de Program Files) não se aplica ao objeto.
        if ($r.IdentityReference.Value -eq 'S-1-3-0' -and ($r.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly)) { continue }
        if (([int]$r.FileSystemRights -band 0x500D0156) -ne 0) { return $false }
    }
    return $true
}
function Test-LcTrustedDir([string]$Path, [bool]$RequireProtected) {
    try { $attr = [IO.File]::GetAttributes($Path) } catch { return $false }
    if (($attr -band [IO.FileAttributes]::ReparsePoint) -or -not ($attr -band [IO.FileAttributes]::Directory)) { return $false }
    return (Test-LcTrustedAcl (Get-Acl -LiteralPath $Path) $RequireProtected)
}
# Abre o arquivo uma vez (sem escritores concorrentes), confere dono/DACL no próprio handle e lê.
function Read-LcVerifiedText([string]$Path) {
    $attr = [IO.File]::GetAttributes($Path)
    if ($attr -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Directory)) { throw 'SCRIPT_NOT_REGULAR' }
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        if ($PSVersionTable.PSEdition -eq 'Desktop') { $sec = $fs.GetAccessControl() }
        else { $sec = [IO.FileSystemAclExtensions]::GetAccessControl($fs) }
        if (-not (Test-LcTrustedAcl $sec $false)) { throw 'SCRIPT_ACL_UNTRUSTED' }
        if ($fs.Length -gt 1MB) { throw 'SCRIPT_TOO_LARGE' }
        $buf = New-Object byte[] ([int]$fs.Length); $n = 0
        while ($n -lt $buf.Length) { $got = $fs.Read($buf, $n, $buf.Length - $n); if ($got -le 0) { break }; $n += $got }
    } finally { $fs.Dispose() }
    $off = 0
    if ($n -ge 3 -and $buf[0] -eq 0xEF -and $buf[1] -eq 0xBB -and $buf[2] -eq 0xBF) { $off = 3 }
    return (New-Object Text.UTF8Encoding($false, $true)).GetString($buf, $off, $n - $off)
}
# --- fim do bootstrap ---

# 1) Preflight: elevação, Windows 11 (build >= 22000), x64, pasta confiável.
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Exit-LcSetup 2 'NOT_ELEVATED'
}
$build = [Environment]::OSVersion.Version.Build
$summary['windowsBuild'] = $build
if ($build -lt 22000) { Exit-LcSetup 2 'WINDOWS_BUILD_UNSUPPORTED' }
if (-not ([Environment]::Is64BitOperatingSystem -and [Environment]::Is64BitProcess)) { Exit-LcSetup 2 'ARCH_UNSUPPORTED' }
$moduleDir = Join-Path $PSScriptRoot 'elevated'
foreach ($d in @($PSScriptRoot, $moduleDir)) {
    if (-not (Test-LcTrustedDir $d $false)) { Exit-LcSetup 2 'UNTRUSTED_FOLDER' }  # copie para pasta só de administradores
}

# 2) TEMP/staging próprios: pasta nova, criada já com DACL só Administradores/SYSTEM.
$winTemp = Join-Path ([IO.Path]::GetDirectoryName([Environment]::SystemDirectory)) 'Temp'
if ([IO.File]::GetAttributes($winTemp) -band [IO.FileAttributes]::ReparsePoint) { Exit-LcSetup 2 'UNSAFE_TEMP' }
$setupTmp = Join-Path $winTemp ('LocalCameraDevSetup-' + [guid]::NewGuid().ToString('N'))
$sec = New-Object Security.AccessControl.DirectorySecurity
$sec.SetAccessRuleProtection($true, $false)
$sec.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
foreach ($s in @('S-1-5-32-544', 'S-1-5-18')) {
    $sec.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((New-Object Security.Principal.SecurityIdentifier $s),
        'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
}
if (Test-Path -LiteralPath $setupTmp) { Exit-LcSetup 2 'UNSAFE_TEMP' }
[void][IO.Directory]::CreateDirectory($setupTmp, $sec)
if (-not (Test-LcTrustedDir $setupTmp $true)) { Exit-LcSetup 2 'UNSAFE_TEMP' }
$env:TMP = $setupTmp
$env:TEMP = $setupTmp

$exitCode = 0
try {
    # 3) Mesmas funções do executor, lidas uma vez, verificadas no handle e executadas da memória.
    foreach ($m in @('LcElevated.Common.ps1', 'LcElevated.Actions.ps1', 'LcElevated.Camera.ps1')) {
        . ([scriptblock]::Create((Read-LcVerifiedText (Join-Path $moduleDir $m))))
    }
    $LcConst.StagingDir = $setupTmp
    $LcConst.TmpDir = $setupTmp
    if ($LcInstalled) {
        # Só estes valores mudam; DllDest/InstallDir/CLSID/porta continuam os fixos do módulo.
        $LcConst.DllSource = Join-Path $PSScriptRoot 'LocalCameraMediaSource.dll'
        $LcConst.DesktopExe = Join-Path $LcInstDir 'desktop.exe'
        $LcConst.FwName = 'LocalCamera-TCP-48650'
        $LcConst.FwDisplayName = 'LocalCamera TCP 48650'
        $LcConst.FwDescription = 'LocalCamera'
    }
    Initialize-LcNative

    if (-not $Uninstall) {
        if (-not [IO.File]::Exists($LcConst.DllSource)) { $summary.code = 'DLL_MISSING'; $exitCode = 2 }
        else {
            $sid = $identity.User.Value
            $console = [string](Get-CimInstance -ClassName Win32_ComputerSystem).UserName
            $consoleSid = $null
            if ($console) { $consoleSid = (New-Object Security.Principal.NTAccount $console).Translate([Security.Principal.SecurityIdentifier]).Value }
            if (-not (Test-LcUserSid $sid)) { $summary.code = 'ALLOWED_SID_INVALID'; $exitCode = 2 }
            elseif ($consoleSid -and $consoleSid -cne $sid) { $summary.code = 'ALLOWED_USER_AMBIGUOUS'; $exitCode = 2 }
            else {
                $summary['allowedUserRid'] = ($sid -split '-')[-1]
                $steps = @(
                    @{ n = 'install-files'; f = { Invoke-LcInstallFiles } },
                    @{ n = 'register-clsid'; f = { Invoke-LcRegisterClsid $sid } },
                    @{ n = 'create-camera'; f = { Invoke-LcCreateCamera } },
                    @{ n = 'firewall-add'; f = { Invoke-LcFirewallAdd } })
                foreach ($st in $steps) {
                    $r = & $st.f
                    $summary.steps[$st.n] = $r.code
                    if (-not $r.ok) { $summary.code = 'STEP_FAILED'; $exitCode = 1; break }
                }
            }
        }
    } else {
        foreach ($n in @('remove-camera', 'firewall-remove', 'unregister-clsid', 'remove-files')) {
            try {
                $r = Invoke-LcAction $n $null
                if ($n -eq 'remove-files' -and -not $r.ok) {
                    # DLL em uso pelo Frame Server: uma única nova tentativa depois de reiniciar o serviço (não o Windows).
                    $summary.steps['remove-files-first'] = $r.code
                    try { $rs = Invoke-LcAction 'restart-frameserver' $null; $summary.steps['restart-frameserver'] = $rs.code }
                    catch { $summary.steps['restart-frameserver'] = Get-LcErrorCode $_ }
                    $r = Invoke-LcAction $n $null
                }
                $summary.steps[$n] = $r.code; if (-not $r.ok) { $exitCode = 1 }
            }
            catch { $summary.steps[$n] = Get-LcErrorCode $_; $exitCode = 1 }
        }
        if ($exitCode -ne 0) { $summary.code = 'STEP_FAILED' }
    }
    if ($exitCode -eq 0) { $summary.code = 'OK' }
} catch {
    $summary.code = 'ERROR_' + $_.Exception.GetType().Name; $exitCode = 1
} finally {
    # 4) Remove o TEMP próprio sem recursão, cada item aberto sem seguir link.
    try {
        foreach ($f in [IO.Directory]::GetFiles($setupTmp)) { [LcNative]::DeleteNoFollow($f, $false) }
        [LcNative]::DeleteNoFollow($setupTmp, $true)
    } catch { $summary['tempLeft'] = $true }
}
Exit-LcSetup $exitCode $summary.code
