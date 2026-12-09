# fase-4-install.ps1 - harness FT-4.04 / ST-4.03 / ST-4.06 (F4-T06), executado SEM elevação.
# As ações elevadas passam só pela tarefa E1 (scripts\elevated\Request-LcElevated.ps1); este script
# não pede UAC, não altera ACL e não reinicia serviços. Pré-requisito: tarefa E1 instalada.
#   pwsh -NoProfile -File scripts/tests/fase-4-install.ps1
# Passos: linha de base -> instalação 1 -> instalação 2 (idempotência, sem câmera duplicada) ->
# DLL ausente (erro claro, nada duplicado) -> ST-4.03 (escrita não elevada em Program Files negada)
# -> inventário -> desinstalação -> inventário zerado -> comparação com a linha de base.
# Saída: JSON em -OutDir (sem serial, IP, usuário ou saída bruta). Códigos: 0 verde; 1 falha;
# 3 parcial/pendente; 4 E1 indisponível; 124 orçamento total esgotado (interrompido).
[CmdletBinding()]
param(
    [string]$OutDir = (Join-Path $PSScriptRoot '..\..\docs\tests\evidence\fase-4\F4-T06'),
    [ValidateRange(30, 300)][int]$RequestTimeoutSec = 120,
    [ValidateRange(60, 600)][int]$TotalBudgetSec = 540
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$client = Join-Path $repo 'scripts\elevated\Request-LcElevated.ps1'
$baselineScript = Join-Path $repo 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
$dllSource = Join-Path $repo 'build\virtualcam-vs2022\Release\LocalCameraMediaSource.dll'
$dllDest = 'C:\Program Files\LocalCamera\LocalCameraMediaSource.dll'
$installDir = 'C:\Program Files\LocalCamera'
$sw = [Diagnostics.Stopwatch]::StartNew()
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$report = [ordered]@{
    card = 'F4-T06'; startUtc = [DateTime]::UtcNow.ToString('o'); endUtc = $null; classification = $null
    criteria = [ordered]@{ 'FT-4.04' = 'PENDENTE'; 'ST-4.03' = 'PENDENTE'; 'ST-4.06' = 'PENDENTE' }
    steps = New-Object Collections.ArrayList; notes = New-Object Collections.ArrayList
    baselineEqual = $null; elevatedHarness = $null; exitCode = $null
}

function Save-LcReport([int]$ExitCode, [string]$Classification) {
    $report.endUtc = [DateTime]::UtcNow.ToString('o'); $report.exitCode = $ExitCode
    $report.classification = $Classification; $report['elapsedSec'] = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
    $path = Join-Path $OutDir 'fase-4-install.json'
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $report -Depth 8), (New-Object Text.UTF8Encoding($false)))
    Write-Host "Relatório: $path ($Classification, saída $ExitCode)"
    exit $ExitCode
}
function Test-LcBudget { if ($sw.Elapsed.TotalSeconds -gt $TotalBudgetSec) { [void]$report.notes.Add('TOTAL_BUDGET_EXCEEDED'); Save-LcReport 124 'interrompido' } }

# Pedido à tarefa E1 (o cliente tem prazo próprio); registra só códigos.
function Invoke-LcReq([string]$Action, [string]$Label) {
    Test-LcBudget
    $text = ''; $exit = 2
    try { $text = (& $client -Action $Action -TimeoutSec $RequestTimeoutSec | Out-String); $exit = $LASTEXITCODE }
    catch { [void]$report.notes.Add("CLIENT_ERROR $Label $($_.Exception.GetType().Name)") }
    $obj = $null
    try { $obj = ConvertFrom-Json -InputObject $text } catch { $obj = $null }
    $code = if ($null -ne $obj -and $obj.PSObject.Properties['code']) { [string]$obj.code } else { 'NO_JSON' }
    [void]$report.steps.Add([ordered]@{ label = $Label; action = $Action; code = $code; exit = $exit })
    if ($exit -eq 124 -or $code -eq 'CLIENT_TIMEOUT') { [void]$report.notes.Add("TIMEOUT $Label"); Save-LcReport 124 'interrompido' }
    return $obj
}
# Inventário reduzido a partir da ação status (contagens e booleanos).
function Get-LcInventory([string]$Label) {
    $s = Invoke-LcReq 'status' $Label
    if ($null -eq $s -or -not $s.ok) { return $null }
    $d = $s.data
    $inv = [ordered]@{ clsid = [bool]$d.clsid.present; allowedUserSid = [bool]$d.clsid.allowedUserSidPresent
        dllInstalled = [bool]$d.dll.installed; installDir = [bool]$d.installDirPresent
        firewallRule = [bool]$d.firewallRulePresent; cameraCount = [int]$d.cameraCount }
    $report[$Label] = $inv
    return $inv
}
function Invoke-LcRunWithTimeout([string[]]$ArgList, [int]$Seconds) {
    $p = Start-Process -FilePath 'pwsh' -ArgumentList $ArgList -NoNewWindow -PassThru
    if (-not $p.WaitForExit($Seconds * 1000)) { try { $p.Kill() } catch { }; return 124 }
    return $p.ExitCode
}
$installSteps = @('install-files', 'register-clsid', 'create-camera', 'firewall-add')
$uninstallSteps = @('remove-camera', 'firewall-remove', 'unregister-clsid', 'remove-files')

# 0) Pré-condições: não elevado (ST-4.03 exige token comum) e E1 respondendo.
$isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$report.elevatedHarness = $isAdmin
if ($isAdmin) { [void]$report.notes.Add('HARNESS_ELEVATED: ST-4.03 exige execução sem elevação'); Save-LcReport 3 'pendente' }
if (-not (Test-Path -LiteralPath $dllSource)) { [void]$report.notes.Add('DLL_SOURCE_MISSING (compile Release x64)'); Save-LcReport 3 'pendente' }
# Fora do repositório: a base tem nomes de dispositivos do host.
$baselinePath = Join-Path ([IO.Path]::GetTempPath()) 'LocalCamera-F4T06-baseline.json'
$bExit = Invoke-LcRunWithTimeout @('-NoProfile', '-File', $baselineScript, '-OutFile', $baselinePath) 90
if ($bExit -ne 0) { [void]$report.notes.Add("BASELINE_FAILED $bExit"); Save-LcReport 3 'pendente' }
$inv0 = Get-LcInventory 'inventoryBefore'
if ($null -eq $inv0) { [void]$report.notes.Add('E1_UNAVAILABLE'); Save-LcReport 4 'pendente' }
if ($inv0.cameraCount -ne 0 -or $inv0.clsid -or $inv0.dllInstalled) {
    [void]$report.notes.Add('PRE_EXISTING_INSTALL: o teste parte de host sem a vcam instalada'); Save-LcReport 3 'pendente'
}

$fail = $false
$restoreName = $null
try {
    # 1) FT-4.04: duas instalações seguidas, sem câmera duplicada.
    $ok1 = $true
    foreach ($a in $installSteps) { $r = Invoke-LcReq $a "install1:$a"; if ($null -eq $r -or -not $r.ok) { $ok1 = $false } }
    $inv1 = Get-LcInventory 'inventoryInstall1'
    $ok2 = $true
    foreach ($a in $installSteps) { $r = Invoke-LcReq $a "install2:$a"; if ($null -eq $r -or -not $r.ok) { $ok2 = $false } }
    $inv2 = Get-LcInventory 'inventoryInstall2'
    # DLL ausente: renomeia a saída de build (pasta do usuário) e espera erro claro, sem duplicar nada.
    $restoreName = "$dllSource.lc-ft404.bak"
    Rename-Item -LiteralPath $dllSource -NewName ([IO.Path]::GetFileName($restoreName))
    $rMissing = Invoke-LcReq 'install-files' 'missing:install-files'
    Rename-Item -LiteralPath $restoreName -NewName ([IO.Path]::GetFileName($dllSource)); $restoreName = $null
    $inv3 = Get-LcInventory 'inventoryAfterMissing'
    $missingOk = ($null -ne $rMissing -and -not $rMissing.ok -and $rMissing.code -eq 'SOURCE_MISSING')
    $installed = { param($i) $null -ne $i -and $i.clsid -and $i.allowedUserSid -and $i.dllInstalled -and $i.firewallRule -and $i.cameraCount -eq 1 }
    $ft404 = $ok1 -and $ok2 -and $missingOk -and (& $installed $inv1) -and (& $installed $inv2) -and (& $installed $inv3)
    $report.criteria['FT-4.04'] = if ($ft404) { 'verde' } else { 'falha' }
    if (-not $ft404) { $fail = $true }

    # 2) ST-4.03: token comum não substitui a DLL nem cria arquivo em Program Files\LocalCamera.
    $denied = 0
    try { $fs = [IO.File]::Open($dllDest, 'Open', 'Write', 'None'); $fs.Dispose() } catch [UnauthorizedAccessException] { $denied++ } catch { [void]$report.notes.Add("ST403_OPEN $($_.Exception.GetType().Name)") }
    $probe = Join-Path $installDir ('st403-probe-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try { [IO.File]::WriteAllText($probe, 'x'); Remove-Item -LiteralPath $probe -Force; [void]$report.notes.Add('ST403_PROBE_CREATED') }
    catch [UnauthorizedAccessException] { $denied++ } catch { [void]$report.notes.Add("ST403_CREATE $($_.Exception.GetType().Name)") }
    $report.criteria['ST-4.03'] = if ($denied -eq 2) { 'verde' } else { 'falha' }
    if ($denied -ne 2) { $fail = $true }
} finally {
    if ($null -ne $restoreName -and (Test-Path -LiteralPath $restoreName)) {
        Rename-Item -LiteralPath $restoreName -NewName ([IO.Path]::GetFileName($dllSource))
    }
}

# 3) ST-4.06: inventário antes, desinstalação na ordem do dev-setup -Uninstall, inventário zerado.
$null = Get-LcInventory 'inventoryBeforeUninstall'
$uninstallCodes = @{}
foreach ($a in $uninstallSteps) { $r = Invoke-LcReq $a "uninstall:$a"; $uninstallCodes[$a] = if ($null -ne $r) { [string]$r.code } else { 'NO_JSON' } }
if ($uninstallCodes['remove-files'] -eq 'DEST_IN_USE') {
    # Após create-camera o Frame Server mantém a DLL até parar por ociosidade (M1.a): espera até
    # 150 s, sem reinício forçado do serviço, e tenta remover de novo.
    $idle = [Diagnostics.Stopwatch]::StartNew()
    while ($idle.Elapsed.TotalSeconds -lt 150 -and (Get-Service FrameServer).Status -ne 'Stopped') { Start-Sleep -Seconds 3 }
    [void]$report.notes.Add("FRAMESERVER_IDLE_WAIT $([int]$idle.Elapsed.TotalSeconds)s status=$((Get-Service FrameServer).Status)")
    $r = Invoke-LcReq 'remove-files' 'uninstall:remove-files-retry'
    $uninstallCodes['remove-files'] = if ($null -ne $r) { [string]$r.code } else { 'NO_JSON' }
}
$invAfter = Get-LcInventory 'inventoryAfterUninstall'
$zero = ($null -ne $invAfter -and -not $invAfter.clsid -and -not $invAfter.allowedUserSid -and -not $invAfter.dllInstalled -and
    -not $invAfter.installDir -and -not $invAfter.firewallRule -and $invAfter.cameraCount -eq 0)
if ($zero) { $report.criteria['ST-4.06'] = 'verde' }
elseif ($uninstallCodes['remove-files'] -eq 'DEST_IN_USE') {
    # Reiniciar o Frame Server só é permitido em FT-4.02; aqui fica PARCIAL com a causa registrada.
    $report.criteria['ST-4.06'] = 'PARCIAL'; [void]$report.notes.Add('DLL_IN_USE_BY_FRAMESERVER: sem reinício (permitido só em FT-4.02)')
} else { $report.criteria['ST-4.06'] = 'falha'; $fail = $true }

# 4) Retorno à linha de base.
$cExit = Invoke-LcRunWithTimeout @('-NoProfile', '-File', $baselineScript, '-Compare', $baselinePath) 90
$report.baselineEqual = ($cExit -eq 0)
if ($cExit -ne 0) { [void]$report.notes.Add("BASELINE_DIFF exit=$cExit"); $fail = $true }

if ($fail) { Save-LcReport 1 'falha' }
if (@($report.criteria.Values | Where-Object { $_ -ne 'verde' }).Count -gt 0) { Save-LcReport 3 'parcial' }
Save-LcReport 0 'verde'
