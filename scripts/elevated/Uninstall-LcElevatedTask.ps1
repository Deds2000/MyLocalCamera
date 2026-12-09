# Uninstall-LcElevatedTask.ps1 - remove a tarefa elevada E1 (docs/planning/fase-4-execucao.md §3.3, item 7).
# Roda SOMENTE a cópia instalada pelo instalador, numa sessão PowerShell elevada:
#   powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDev\elevated\Uninstall-LcElevatedTask.ps1"
# A cópia do repositório só imprime estas instruções (não executa código do repositório elevado).
# Ordem: remove a tarefa, depois cleanup-all (regra de firewall, CLSID e AllowedUserSid em HKLM, DLL em Program Files,
# staging), remoção da tarefa, dos arquivos conhecidos/enumerados (sem recursão, cada um conferido
# no handle) e das pastas vazias, e da origem do Event Log. Idempotente.
[CmdletBinding()]
param()

# Preâmbulo (antes de qualquer cmdlet): módulos só do diretório do sistema (caminho via API, não
# por variável de ambiente), sem autoload, e importação explícita por caminho completo.
$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"
$PSModuleAutoLoadingPreference = 'None'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use o Windows PowerShell 5.1 (powershell.exe).' }
foreach ($LcMod in @('Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Security', 'CimCmdlets', 'NetSecurity', 'ScheduledTasks')) {
    Import-Module "$env:PSModulePath\$LcMod\$LcMod.psd1" -ErrorAction Stop
}

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$LcDevRoot = 'C:\Program Files\LocalCameraDev'
$LcElevRoot = 'C:\Program Files\LocalCameraDev\elevated'
$self = "$LcElevRoot\Uninstall-LcElevatedTask.ps1"

if (-not [string]::Equals($PSCommandPath, $self, 'OrdinalIgnoreCase')) {
    Write-Host 'Esta é a cópia do repositório e não executa nada. Para remover o E1, numa sessão elevada:'
    Write-Host "  powershell -NoProfile -ExecutionPolicy Bypass -File `"$self`""
    Write-Host 'Se a pasta não existir, remova a tarefa: Unregister-ScheduledTask -TaskName LocalCamera-DevElevated'
    exit 0
}
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Execute este script numa sessão PowerShell elevada (Executar como administrador).'
}
$env:TMP = "$LcElevRoot\tmp"
$env:TEMP = "$LcElevRoot\tmp"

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

foreach ($d in @($LcDevRoot, $LcElevRoot, "$LcElevRoot\tmp")) {
    if (-not (Test-LcTrustedDir $d $true)) { throw "Pasta não confiável: $d. Nada foi alterado; inspecione manualmente." }
}
foreach ($m in @('LcElevated.Common.ps1', 'LcElevated.Actions.ps1', 'LcElevated.Camera.ps1')) {
    . ([scriptblock]::Create((Read-LcVerifiedText "$LcElevRoot\$m")))
}
Initialize-LcNative
$logger = { param($e) Write-LcLog $e }

# 1) Tarefa agendada primeiro (achado da revisão de segurança): um cleanup parcial
# forçado pelo usuário (DLL em uso) não pode manter a tarefa SYSTEM viva.
$taskCode = 'ALREADY_ABSENT'
if ($null -ne (Get-ScheduledTask -TaskName $LcConst.TaskName -TaskPath '\' -ErrorAction SilentlyContinue)) {
    Unregister-ScheduledTask -TaskName $LcConst.TaskName -TaskPath '\' -Confirm:$false
    $taskCode = 'OK'
}
& $logger @{ event = 'uninstall-task'; code = $taskCode }

# 2) cleanup-all com a mesma lógica do executor (lista fechada, valores fixos).
$cleanup = Invoke-LcCleanupAll $logger
& $logger @{ event = 'uninstall-cleanup'; ok = $cleanup.ok; code = $cleanup.code; steps = $cleanup.data.steps }
if (-not $cleanup.ok) {
    # A tarefa já foi removida; mantém só a pasta para nova tentativa com esta cópia instalada.
    foreach ($k in $cleanup.data.steps.Keys) { Write-Host "  $k : $($cleanup.data.steps[$k])" }
    Write-Host 'Cleanup parcial (ex.: DLL em uso pelo Frame Server). Nada mais foi removido; reinicie o serviço FrameServer e rode de novo.'
    exit 1
}

# 3) Arquivos: nomes conhecidos na raiz e arquivos enumerados (sem recursão) nas subpastas,
# cada um aberto sem seguir link e conferido no handle; depois as pastas vazias.
$failed = New-Object Collections.Generic.List[string]
function Remove-LcItem([string]$Path, [bool]$IsDir) {
    try { [LcNative]::DeleteNoFollow($Path, $IsDir) }
    catch { $failed.Add("$Path ($($_.Exception.GetBaseException().Message))") }
}
foreach ($d in @('log', 'results', 'staging', 'tmp')) {
    $dir = "$LcElevRoot\$d"
    if (-not [IO.Directory]::Exists($dir)) { continue }
    foreach ($f in [IO.Directory]::GetFiles($dir)) { Remove-LcItem $f $false }
}
foreach ($n in @($LcConst.ScriptNames + @('allowed-user.sid', 'pinned-dll.sha256'))) {
    if ([IO.File]::Exists("$LcElevRoot\$n")) { Remove-LcItem "$LcElevRoot\$n" $false }
}
foreach ($d in @("$LcElevRoot\log", "$LcElevRoot\results", "$LcElevRoot\staging", "$LcElevRoot\tmp", $LcElevRoot, $LcDevRoot)) {
    if ([IO.Directory]::Exists($d)) { Remove-LcItem $d $true }
}

# 4) Origem do Event Log (os eventos já gravados permanecem no log Application).
$sourceCode = 'ALREADY_ABSENT'
if ([Diagnostics.EventLog]::SourceExists($LcConst.EventSource)) {
    [Diagnostics.EventLog]::DeleteEventSource($LcConst.EventSource)
    $sourceCode = 'OK'
}

Write-Host 'LocalCamera E1 removido:'
Write-Host "  cleanup-all     : $($cleanup.code)"
foreach ($k in $cleanup.data.steps.Keys) { Write-Host "    $k : $($cleanup.data.steps[$k])" }
Write-Host "  Tarefa          : $taskCode"
Write-Host "  Origem Event Log: $sourceCode"
if ($failed.Count -gt 0) { Write-Host '  Itens não removidos (inspecione):'; foreach ($f in $failed) { Write-Host "    $f" } }
if ($failed.Count -gt 0) { exit 1 }
