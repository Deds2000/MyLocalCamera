# Invoke-LcElevated.ps1 - executor da tarefa elevada E1 (docs/planning/fase-4-execucao.md §3.3).
# Executado SOMENTE pela tarefa agendada LocalCamera-DevElevated, como SYSTEM (ambiente da
# máquina, não do HKCU\Environment do usuário), sem argumentos, a partir de
# C:\Program Files\LocalCameraDev\elevated\ (escrita só Administradores/SYSTEM).
# Lê um único pedido em <perfil>\AppData\Local\LocalCamera\elevated\request.json do usuário
# autorizado (SID gravado pelo instalador; perfil via ProfileList em HKLM), tratado como entrada
# hostil, executa uma ação da lista fechada e grava o resultado em ...\elevated\results\ e o log.
# Os módulos são lidos uma vez, verificados no próprio handle e executados da memória.
# Códigos de saída: 0 ok; 1 ação/pedido com falha; 10-14 recusa de ambiente; 124 watchdog.
param()

# Preâmbulo (antes de qualquer cmdlet): módulos só do diretório do sistema (caminho via API, não
# por variável de ambiente), sem autoload, e importação explícita por caminho completo.
$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"
$PSModuleAutoLoadingPreference = 'None'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use o Windows PowerShell 5.1 (powershell.exe).' }
foreach ($LcMod in @('Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Security', 'CimCmdlets', 'NetSecurity')) {
    Import-Module "$env:PSModulePath\$LcMod\$LcMod.psd1" -ErrorAction Stop
}

$ErrorActionPreference = 'Stop'
$ConfirmPreference = 'None'
$ProgressPreference = 'SilentlyContinue'
Set-StrictMode -Version 2.0

# TEMP na pasta tmp\ (só Administradores/SYSTEM), antes de qualquer compilação.
$LcSystemDir = [Environment]::SystemDirectory
$LcDevRoot = 'C:\Program Files\LocalCameraDev'
$LcElevRoot = 'C:\Program Files\LocalCameraDev\elevated'
$env:TMP = "$LcElevRoot\tmp"
$env:TEMP = "$LcElevRoot\tmp"

function Exit-LcRefused([int]$Code, [string]$Reason) {
    try {
        [Diagnostics.EventLog]::WriteEntry('LocalCamera-DevElevated', "LocalCamera-DevElevated refused: $Reason",
            'Error', 1009)
    } catch { }
    exit $Code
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

# 1) Só como SYSTEM (principal da tarefa) e com token administrativo.
$LcIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$LcPrincipal = New-Object Security.Principal.WindowsPrincipal($LcIdentity)
if ($LcIdentity.User.Value -cne 'S-1-5-18' -or
    -not $LcPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Exit-LcRefused 10 'NOT_SYSTEM'
}
# 2) Só a partir da pasta protegida.
if (-not [string]::Equals($PSCommandPath, "$LcElevRoot\Invoke-LcElevated.ps1", 'OrdinalIgnoreCase')) {
    Exit-LcRefused 11 'WRONG_LOCATION'
}
# 3) Árvore protegida: raízes com herança redefinida; subpastas confiáveis; nenhum reparse point.
try {
    if ([IO.File]::GetAttributes('C:\Program Files') -band [IO.FileAttributes]::ReparsePoint) { Exit-LcRefused 12 'UNSAFE_TREE' }
} catch { Exit-LcRefused 12 'UNSAFE_TREE' }
foreach ($d in @($LcDevRoot, $LcElevRoot)) { if (-not (Test-LcTrustedDir $d $true)) { Exit-LcRefused 12 'UNSAFE_TREE' } }
foreach ($d in @('log', 'staging', 'results', 'tmp')) {
    if (-not (Test-LcTrustedDir "$LcElevRoot\$d" $true)) { Exit-LcRefused 12 'UNSAFE_TREE' }
}
# 4) Módulos lidos e verificados no handle, executados da memória (sem dot-source por caminho).
foreach ($m in @('LcElevated.Common.ps1', 'LcElevated.Actions.ps1', 'LcElevated.Camera.ps1')) {
    try { $LcModuleText = Read-LcVerifiedText "$LcElevRoot\$m" } catch { Exit-LcRefused 12 'UNSAFE_SCRIPT' }
    . ([scriptblock]::Create($LcModuleText))
}
Initialize-LcNative

# 5) Uma execução por vez.
$LcMutex = New-Object Threading.Mutex($false, 'Global\LocalCamera-DevElevated')
if (-not $LcMutex.WaitOne(0)) { Exit-LcRefused 13 'BUSY' }

# 6) Watchdog interno de 10 min (independente do ExecutionTimeLimit da tarefa).
[LcNative]::StartWatchdog($LcConst.WatchdogMs, (Get-LcLogPath))

$runId = [guid]::NewGuid().ToString('N').Substring(0, 12)
$startUtc = [DateTime]::UtcNow.ToString('o')
$executorSha = (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash.ToLowerInvariant()
# Defesa em profundidade: variáveis que injetam código no CLR (.NET Framework). Como SYSTEM o
# ambiente vem da máquina (só administradores alteram); se aparecerem, registra e recusa.
$suspectEnv = @(Get-ChildItem Env: | Where-Object { $_.Name -match '^(COR_ENABLE_PROFILING|COR_PROFILER.*|COMPLUS_.*)$' } |
    ForEach-Object { $_.Name })
Write-LcLog @{ event = 'start'; runId = $runId; executorSha256 = $executorSha; suspectEnvCount = $suspectEnv.Count }
Write-LcEvent 1000 'Information' "start runId=$runId"

$req = $null
$result = $null
try {
    $code = $null
    # 7) Usuário autorizado: SID do arquivo protegido; pasta do pedido derivada do ProfileList (HKLM).
    $userDir = Get-LcUserElevatedDir (Get-LcAllowedUserSid)
    $read = Read-LcRequestFile $userDir
    if (-not $read.ok) { $code = $read.code }
    if (-not $code) {
        $req = ConvertFrom-LcRequestBytes $read.bytes
        if (-not $req.ok) { $code = $req.code }
    }
    if (-not $code -and $suspectEnv.Count -gt 0) { $code = 'ENV_INJECTION_SUSPECTED' }
    if ($code) {
        $result = New-LcResult $false $code $null
    } else {
        Write-LcLog @{ event = 'request'; runId = $runId; id = $req.id; action = $req.action }
        $logger = { param($e) $e['runId'] = $runId; Write-LcLog $e }
        $result = Invoke-LcAction $req.action $logger
    }
} catch {
    $result = New-LcResult $false (Get-LcErrorCode $_) $null
}

# 8) Resultado (conveniência, pasta protegida legível por Usuários) e auditoria (autoritativa).
# Só valores validados vão ao log.
$reqId = if ($null -ne $req -and $null -ne $req.id) { $req.id } else { $null }
$reqAction = if ($null -ne $req -and $req.ok) { $req.action } else { $null }
$doc = [ordered]@{
    id = $reqId; action = $reqAction; ok = [bool]$result.ok; code = $result.code; data = $result.data
    runId = $runId; startUtc = $startUtc; endUtc = [DateTime]::UtcNow.ToString('o'); executorSha256 = $executorSha
}
$resultWritten = $false
if ($null -ne $reqId) {
    try {
        Write-LcResultFile $LcConst.ResultsDir $reqId (ConvertTo-Json -InputObject $doc -Depth 8)
        $resultWritten = $true
    } catch { $doc['resultWriteError'] = Get-LcErrorCode $_ }
}
Remove-LcOldResults $LcConst.ResultsDir $LcConst.ResultMaxAgeHours
$logEntry = @{ event = 'end'; resultWritten = $resultWritten }
foreach ($k in $doc.Keys) { $logEntry[$k] = $doc[$k] }
Write-LcLog $logEntry
$evType = if ($result.ok) { 'Information' } else { 'Warning' }
$evId = if ($result.ok) { 1001 } else { 1002 }
Write-LcEvent $evId $evType "end runId=$runId id=$reqId action=$reqAction code=$($result.code)"

$LcMutex.ReleaseMutex()
if ($result.ok) { exit 0 } else { exit 1 }
