# Install-LcElevatedTask.ps1 - instala a tarefa elevada E1 (docs/planning/fase-4-execucao.md §3.3).
# Executado pelo administrador num powershell.exe -NoProfile elevado, a partir de uma cópia de
# scripts\ (dev-setup.ps1 + elevated\) numa pasta só de administradores, a partir de um cmd.exe elevado (ver README):
#   C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File <cópia>\elevated\Install-LcElevatedTask.ps1 -ExpectedManifestSha256 <hash>
# Autocontido (não carrega outros arquivos). Imprime o próprio SHA-256. Confere o manifesto (nome +
# SHA-256 de cada arquivo instalado) contra o hash informado, cria de forma atômica
# C:\Program Files\LocalCameraDev\elevated\ com a DACL final, copia os arquivos, confere o manifesto
# das cópias, grava o SID de quem instala em allowed-user.sid, cria a origem do Event Log e
# registra a tarefa LocalCamera-DevElevated (principal SYSTEM, sem gatilho). Só esse SID
# (+ Administradores/SYSTEM) pode ler/disparar a tarefa.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9A-Fa-f]{64}$')]
    [string]$ExpectedManifestSha256
)

# Preâmbulo (antes de qualquer cmdlet): módulos só do diretório do sistema (caminho via API, não
# por variável de ambiente), sem autoload, e importação explícita por caminho completo.
$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"
$PSModuleAutoLoadingPreference = 'None'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use o Windows PowerShell 5.1 (powershell.exe).' }
foreach ($LcMod in @('Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Security', 'ScheduledTasks')) {
    Import-Module "$env:PSModulePath\$LcMod\$LcMod.psd1" -ErrorAction Stop
}

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# Constantes (mesmos valores de LcElevated.Common.ps1).
$TaskName = 'LocalCamera-DevElevated'
$EventSource = 'LocalCamera-DevElevated'
$DevRoot = 'C:\Program Files\LocalCameraDev'
$ElevRoot = 'C:\Program Files\LocalCameraDev\elevated'
$AllowedUserFile = "$ElevRoot\allowed-user.sid"
$InstallNames = @('Invoke-LcElevated.ps1', 'LcElevated.Common.ps1', 'LcElevated.Actions.ps1',
    'Uninstall-LcElevatedTask.ps1', 'Set-LcPinnedDll.ps1', 'LcElevated.Camera.ps1')
# Manifesto completo (texto idêntico em Get-LcElevatedManifest.ps1): todo arquivo de scripts\elevated\
# mais scripts\dev-setup.ps1, com nomes relativos a scripts\.
$ManifestNames = @('dev-setup.ps1', 'elevated\Get-LcElevatedManifest.ps1', 'elevated\Install-LcElevatedTask.ps1',
    'elevated\Invoke-LcElevated.ps1', 'elevated\LcElevated.Actions.ps1', 'elevated\LcElevated.Camera.ps1',
    'elevated\LcElevated.Common.ps1', 'elevated\README.md', 'elevated\Request-LcElevated.ps1',
    'elevated\Set-LcPinnedDll.ps1', 'elevated\Test-LcElevatedRequest.ps1', 'elevated\Uninstall-LcElevatedTask.ps1')
$SidAdmins = 'S-1-5-32-544'; $SidSystem = 'S-1-5-18'; $SidUsers = 'S-1-5-32-545'
# Pastas na ordem de criação e seus leitores (tmp\: só Administradores/SYSTEM).
$Tree = @(
    @{ path = $DevRoot; readers = @($SidUsers) }, @{ path = $ElevRoot; readers = @($SidUsers) },
    @{ path = "$ElevRoot\log"; readers = @($SidUsers) }, @{ path = "$ElevRoot\staging"; readers = @($SidUsers) },
    @{ path = "$ElevRoot\results"; readers = @($SidUsers) }, @{ path = "$ElevRoot\tmp"; readers = @() }
)

# --- Manifesto (texto idêntico em Get-LcElevatedManifest.ps1) ---
# Linhas "<sha256 minúsculo><2 espaços><nome>\n" em ordem ordinal do nome; UTF-8 sem BOM.
function Get-LcManifest([string]$Dir, [string[]]$Names) {
    $sorted = [string[]]@($Names)
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    $sb = New-Object Text.StringBuilder
    foreach ($n in $sorted) {
        $h = (Get-FileHash -LiteralPath (Join-Path $Dir $n) -Algorithm SHA256).Hash.ToLowerInvariant()
        [void]$sb.Append($h).Append('  ').Append($n).Append("`n")
    }
    $text = $sb.ToString()
    $alg = [Security.Cryptography.SHA256]::Create()
    try { $digest = $alg.ComputeHash((New-Object Text.UTF8Encoding($false)).GetBytes($text)) } finally { $alg.Dispose() }
    return @{ text = $text; sha256 = (-join ($digest | ForEach-Object { $_.ToString('x2') })) }
}
# --- fim do manifesto ---

# DACL esperada: protegida, dono Administradores, controle total Administradores/SYSTEM, leitura
# e execução para os leitores; herança para subpastas e arquivos.
function New-LcDirSecurity([string[]]$Readers) {
    $sec = New-Object Security.AccessControl.DirectorySecurity
    $sec.SetAccessRuleProtection($true, $false)
    $sec.SetOwner((New-Object Security.Principal.SecurityIdentifier $SidAdmins))
    $rules = @(@($SidAdmins, 'FullControl'), @($SidSystem, 'FullControl'))
    foreach ($s in $Readers) { $rules += , @($s, 'ReadAndExecute') }
    foreach ($r in $rules) {
        $id = New-Object Security.Principal.SecurityIdentifier $r[0]
        $sec.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($id, $r[1],
            'ContainerInherit, ObjectInherit', 'None', 'Allow')))
    }
    return $sec
}
function Get-LcAceList($Security) {
    $sddl = $Security.GetSecurityDescriptorSddlForm('Access')
    return $sddl.Substring([Math]::Max(0, $sddl.IndexOf('(')))
}
# Pasta é "nossa": sem reparse point, dono Administradores/SYSTEM, protegida e com as ACEs exatas.
function Test-LcOurDir([string]$Path, [string[]]$Readers) {
    try { $attr = [IO.File]::GetAttributes($Path) } catch { return $false }
    if (($attr -band [IO.FileAttributes]::ReparsePoint) -or -not ($attr -band [IO.FileAttributes]::Directory)) { return $false }
    $acl = Get-Acl -LiteralPath $Path
    if (@($SidAdmins, $SidSystem) -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) { return $false }
    if (-not $acl.AreAccessRulesProtected) { return $false }
    return ((Get-LcAceList $acl) -ceq (Get-LcAceList (New-LcDirSecurity $Readers)))
}
# Criação atômica com a DACL final já aplicada.
function New-LcDir([string]$Path, [string[]]$Readers) {
    if (Test-Path -LiteralPath $Path) { throw "Já existe: $Path" }
    $sec = New-LcDirSecurity $Readers
    if ($PSVersionTable.PSEdition -eq 'Desktop') { [void][IO.Directory]::CreateDirectory($Path, $sec) }
    else { [IO.FileSystemAclExtensions]::Create((New-Object IO.DirectoryInfo $Path), $sec) }
    if (-not (Test-LcOurDir $Path $Readers)) { throw "DACL inesperada após criação: $Path" }
}
function Set-LcAdminOwner([string]$Path) {
    $acl = Get-Acl -LiteralPath $Path
    $acl.SetOwner((New-Object Security.Principal.SecurityIdentifier $SidAdmins))
    Set-Acl -LiteralPath $Path -AclObject $acl
}

# 1) Pré-condições.
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Execute este script numa sessão PowerShell elevada (Executar como administrador).'
}
$sid = $identity.User.Value
if ($sid -cnotmatch '^S-1-5-21-\d{1,10}-\d{1,10}-\d{1,10}-\d{1,10}$') { throw 'O SID atual não é de uma conta de usuário.' }
# Próprio SHA-256, para o administrador comparar com o valor publicado (pode rodar de qualquer pasta).
Write-Host "SHA-256 deste instalador: $((Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash.ToLowerInvariant())"

# 2) Manifesto completo da cópia de instalação (pasta pai) contra o hash informado; guarda o hash
# esperado de cada arquivo instalado, conferido de novo nas cópias.
$srcManifest = Get-LcManifest ([IO.Path]::GetDirectoryName($PSScriptRoot)) $ManifestNames
Write-Host 'Manifesto:'
Write-Host -NoNewline $srcManifest.text
Write-Host "SHA-256 do manifesto: $($srcManifest.sha256)"
if ($srcManifest.sha256 -ne $ExpectedManifestSha256.ToLowerInvariant()) {
    throw 'Manifesto diferente do hash informado (-ExpectedManifestSha256). Nada foi alterado.'
}
$expectedHash = @{}
foreach ($line in $srcManifest.text.Split("`n")) { if ($line.Length -gt 66) { $expectedHash[$line.Substring(66)] = $line.Substring(0, 64) } }

# 3) Árvore protegida: reutiliza só uma instalação nossa anterior; senão cria atomicamente.
if (Test-Path -LiteralPath $DevRoot) {
    foreach ($t in $Tree) {
        if (-not (Test-LcOurDir $t.path $t.readers)) {
            throw "$DevRoot já existe e não confere com uma instalação E1 anterior ($($t.path)). Remova-o manualmente após inspeção."
        }
    }
    $mode = 'reinstalacao'
} else {
    foreach ($t in $Tree) { New-LcDir $t.path $t.readers }
    $mode = 'nova'
}

# 4) Cópias (arquivo novo herda a DACL da pasta), dono Administradores, manifesto das cópias.
foreach ($n in $InstallNames) {
    $dest = Join-Path $ElevRoot $n
    if (Test-Path -LiteralPath $dest) { [IO.File]::Delete($dest) }
    [IO.File]::Copy((Join-Path $PSScriptRoot $n), $dest, $false)
    Set-LcAdminOwner $dest
}
$copyOk = $true
foreach ($n in $InstallNames) {
    $h = (Get-FileHash -LiteralPath (Join-Path $ElevRoot $n) -Algorithm SHA256).Hash.ToLowerInvariant()
    if (-not $expectedHash.ContainsKey("elevated\$n") -or $h -cne $expectedHash["elevated\$n"]) { $copyOk = $false }
}
$dstManifest = Get-LcManifest $ElevRoot $InstallNames
if (-not $copyOk) {
    foreach ($n in $InstallNames) { [IO.File]::Delete((Join-Path $ElevRoot $n)) }
    throw 'Manifesto das cópias difere da origem (arquivo alterado durante a cópia). Cópias removidas.'
}
if (Test-Path -LiteralPath $AllowedUserFile) { [IO.File]::Delete($AllowedUserFile) }
[IO.File]::WriteAllText($AllowedUserFile, $sid, (New-Object Text.UTF8Encoding($false)))
Set-LcAdminOwner $AllowedUserFile

# 5) Origem própria no log Application (não reutiliza origens de terceiros).
if (-not [Diagnostics.EventLog]::SourceExists($EventSource)) { [Diagnostics.EventLog]::CreateEventSource($EventSource, 'Application') }

# 6) Tarefa: caminho absoluto fixo; principal SYSTEM (logon ServiceAccount), cujo ambiente vem da
# máquina. Nome da conta obtido do SID S-1-5-18 (independe do idioma do Windows).
$psExe = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
$psArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ElevRoot\Invoke-LcElevated.ps1`""
$systemAccount = (New-Object Security.Principal.SecurityIdentifier $SidSystem).Translate([Security.Principal.NTAccount]).Value
$action = New-ScheduledTaskAction -Execute $psExe -Argument $psArgs
$taskPrincipal = New-ScheduledTaskPrincipal -UserId $systemAccount -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $TaskName -TaskPath '\' -Action $action -Principal $taskPrincipal `
    -Settings $settings -Description 'LocalCamera dev E1 (Fase 4). Remover ao fim da fase.' -Force | Out-Null
# Descritor da tarefa (API COM documentada IRegisteredTask): só o SID de quem instalou lê/dispara.
$sddl = "D:P(A;;FA;;;BA)(A;;FA;;;SY)(A;;GRGX;;;$sid)"
$svc = New-Object -ComObject 'Schedule.Service'
$svc.Connect()
$task = $svc.GetFolder('\').GetTask($TaskName)
$task.SetSecurityDescriptor($sddl, 0)
$appliedDacl = $task.GetSecurityDescriptor(4)  # DACL_SECURITY_INFORMATION

# 7) Registro e resumo.
$rid = ($sid -split '-')[-1]
$entry = [ordered]@{ event = 'install'; mode = $mode; manifestSha256 = $srcManifest.sha256; installedSha256 = $dstManifest.sha256; taskDacl = $appliedDacl
    principal = $SidSystem; allowedUserRid = $rid; utc = [DateTime]::UtcNow.ToString('o') }
[IO.File]::AppendAllText("$ElevRoot\log\install.jsonl", (ConvertTo-Json -InputObject $entry -Compress) + "`n",
    (New-Object Text.UTF8Encoding($false)))
Write-Host "LocalCamera E1 instalado ($mode):"
Write-Host "  Pasta protegida : $ElevRoot (escrita: Administradores/SYSTEM; Usuários: leitura; tmp\: só Administradores/SYSTEM)"
Write-Host "  Usuário autoriz.: S-1-5-21-...-$rid"
Write-Host "  Tarefa          : \$TaskName (principal SYSTEM, sem gatilho, IgnoreNew, PT10M)"
Write-Host "  Ação            : $psExe $psArgs"
Write-Host "  DACL da tarefa  : $appliedDacl"
Write-Host "  Remoção         : powershell -NoProfile -ExecutionPolicy Bypass -File `"$ElevRoot\Uninstall-LcElevatedTask.ps1`" (elevado)"
Write-Host "  Fixar DLL (opc.): powershell -NoProfile -ExecutionPolicy Bypass -File `"$ElevRoot\Set-LcPinnedDll.ps1`" -Sha256 <hash> (elevado)"
