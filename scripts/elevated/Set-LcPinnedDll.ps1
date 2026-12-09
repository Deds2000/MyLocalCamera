# Set-LcPinnedDll.ps1 - fixação opcional, por build, do SHA-256 da DLL instalada pelo E1.
# Roda SOMENTE a cópia instalada, numa sessão PowerShell elevada (não é uma ação da tarefa):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDev\elevated\Set-LcPinnedDll.ps1" -Sha256 <hash>
#   powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDev\elevated\Set-LcPinnedDll.ps1" -Clear
# Com pinned-dll.sha256 presente, install-files recusa (PIN_MISMATCH) qualquer DLL com outro hash.
[CmdletBinding(DefaultParameterSetName = 'Set')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Set')]
    [ValidatePattern('^[0-9A-Fa-f]{64}$')]
    [string]$Sha256,
    [Parameter(Mandatory = $true, ParameterSetName = 'Clear')]
    [switch]$Clear
)

# Preâmbulo (antes de qualquer cmdlet): módulos só do diretório do sistema (caminho via API, não
# por variável de ambiente), sem autoload, e importação explícita por caminho completo.
$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"
$PSModuleAutoLoadingPreference = 'None'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use o Windows PowerShell 5.1 (powershell.exe).' }
foreach ($LcMod in @('Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Security')) {
    Import-Module "$env:PSModulePath\$LcMod\$LcMod.psd1" -ErrorAction Stop
}

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$LcDevRoot = 'C:\Program Files\LocalCameraDev'
$LcElevRoot = 'C:\Program Files\LocalCameraDev\elevated'
$pinFile = "$LcElevRoot\pinned-dll.sha256"

if (-not [string]::Equals($PSCommandPath, "$LcElevRoot\Set-LcPinnedDll.ps1", 'OrdinalIgnoreCase')) {
    throw "Execute a cópia instalada: $LcElevRoot\Set-LcPinnedDll.ps1 (sessão elevada)."
}
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Execute este script numa sessão PowerShell elevada (Executar como administrador).'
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

foreach ($d in @($LcDevRoot, $LcElevRoot, "$LcElevRoot\log")) {
    if (-not (Test-LcTrustedDir $d $true)) { throw "Pasta não confiável: $d. Nada foi alterado." }
}
if ([IO.File]::Exists($pinFile)) {
    if ([IO.File]::GetAttributes($pinFile) -band [IO.FileAttributes]::ReparsePoint) { throw 'pinned-dll.sha256 é reparse point.' }
    [IO.File]::Delete($pinFile)
}
if ($PSCmdlet.ParameterSetName -eq 'Set') {
    $value = $Sha256.ToLowerInvariant()
    # Arquivo novo herda a DACL protegida da pasta; dono Administradores.
    $fs = New-Object IO.FileStream($pinFile, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $b = [Text.Encoding]::ASCII.GetBytes($value); $fs.Write($b, 0, $b.Length) } finally { $fs.Dispose() }
    $acl = Get-Acl -LiteralPath $pinFile
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
    Set-Acl -LiteralPath $pinFile -AclObject $acl
    $event = 'pin-set'
} else { $value = $null; $event = 'pin-clear' }

$entry = [ordered]@{ event = $event; sha256 = $value; utc = [DateTime]::UtcNow.ToString('o') }
[IO.File]::AppendAllText("$LcElevRoot\log\pin.jsonl", (ConvertTo-Json -InputObject $entry -Compress) + "`n",
    (New-Object Text.UTF8Encoding($false)))
if ($value) { Write-Host "DLL fixada: install-files só aceita SHA-256 $value" }
else { Write-Host 'Fixação removida: install-files volta a aceitar a DLL da saída de build (risco residual aceito).' }
