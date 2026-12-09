#Requires -Version 7
<#
F4-T01 / M1.a (docs/planning/fase-4-execucao.md §3.5): viabilidade da câmera virtual no host, SEM elevação.
As ações elevadas passam só pela tarefa E1 (scripts\elevated\Request-LcElevated.ps1).
Passos: linha de base -> install-files -> register-clsid -> create-camera -> vcam-probe --list ->
vcam-probe --name LocalCamera (o Frame Server ativa a source da DLL; sem desktop = placeholder) ->
[finally] remove-camera -> unregister-clsid -> remove-files -> comparação com a linha de base.
Saída: JSON sanitizado (sem nomes de outros dispositivos, serial, IP ou usuário).
Códigos: 0 PASS; 1 FAIL; 3 base não restaurada (não iniciar outro teste); 124 orçamento esgotado.
#>
[CmdletBinding()]
param(
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path,
    [string]$EvidencePath,
    [ValidateRange(60, 540)][int]$BudgetSeconds = 540,
    [int]$Frames = 90,
    # ST-4.05: inspeção estática dos fontes + rastreamento ETW (etw-start/etw-stop da E1) em volta da leitura.
    [switch]$Etw
)
$ErrorActionPreference = 'Stop'
if (!$EvidencePath) {
    $EvidencePath = Join-Path $Repo ('docs\tests\evidence\fase-4\F4-T01\' + $(if ($Etw) { 'st-4.05.json' } else { 'viability.json' }))
}
$ps51 = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$client = Join-Path $Repo 'scripts\elevated\Request-LcElevated.ps1'
$baselineScript = Join-Path $Repo 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
$probe = Join-Path $Repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('F4T01-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$clock = [Diagnostics.Stopwatch]::StartNew()
$report = [ordered]@{
    card = 'F4-T01'; milestone = 'M1.a'; environment = 'H+E (host principal, tarefa E1)'
    startUtc = [DateTime]::UtcNow.ToString('o'); endUtc = $null; classification = $null
    dllSha256 = $null; steps = [Collections.ArrayList]::new(); probe = $null; listing = $null
    baselineEqual = $null; baselineDifferences = $null; cleanupConfirmed = $false
    st405 = $null
}

# ST-4.05, parte estática: APIs/caminhos de perfil do usuário nos fontes da DLL (devem ser 0).
function Get-LcStaticProfileScan {
    $pattern = 'SHGetKnownFolderPath|SHGetFolderPath|SHGetSpecialFolder|FOLDERID_|CSIDL_|GetUserProfileDirectory|' +
        'USERPROFILE|LOCALAPPDATA|APPDATA|HOMEPATH|getenv|GetEnvironmentVariable|ExpandEnvironmentStrings|\\\\Users\\\\'
    $files = @(Get-ChildItem -Path (Join-Path $Repo 'virtualcam\src'), (Join-Path $Repo 'virtualcam\include') -Recurse -Include *.cpp, *.h, *.def)
    $hits = @($files | Select-String -Pattern $pattern | ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
    $fileApi = @($files | Select-String -Pattern 'CreateFile[AW]?\(' | ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
    [ordered]@{ sourceFiles = $files.Count; profileApiHits = $hits; createFileCalls = $fileApi }
}

function Add-LcStep([string]$Name, $Code, $Detail) {
    [void]$report.steps.Add([ordered]@{ step = $Name; code = $Code; detail = $Detail; t = [int]$clock.Elapsed.TotalSeconds })
    Write-Host "STEP $Name code=$Code t=$([int]$clock.Elapsed.TotalSeconds)s"
}

# Roda um processo com prazo; no estouro encerra a árvore dele (só a dele) e devolve $null.
function Invoke-LcBounded([string]$File, [string[]]$Arguments, [int]$Seconds) {
    $remaining = $BudgetSeconds - [int]$clock.Elapsed.TotalSeconds
    $limit = [Math]::Max(5, [Math]::Min($Seconds, $remaining))
    $id = [guid]::NewGuid().ToString('N')
    $out = Join-Path $work "$id.out"; $err = Join-Path $work "$id.err"
    $p = Start-Process -FilePath $File -ArgumentList $Arguments -NoNewWindow -PassThru `
        -RedirectStandardOutput $out -RedirectStandardError $err
    if (-not $p.WaitForExit($limit * 1000)) {
        try { $p.Kill($true) } catch { }
        return [pscustomobject]@{ exit = $null; out = ''; err = 'TIMEOUT'; timedOut = $true }
    }
    $p.WaitForExit()
    [pscustomobject]@{ exit = $p.ExitCode; out = (Get-Content -Raw $out); err = (Get-Content -Raw $err); timedOut = $false }
}

function Invoke-LcE1([string]$Action) {
    $script:lastE1Code = $null
    $r = Invoke-LcBounded $ps51 @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$client`"", '-Action', $Action, '-TimeoutSec', '120') 160
    $code = if ($r.timedOut) { 'HARNESS_TIMEOUT' } else {
        try { ($r.out | ConvertFrom-Json).code } catch { "EXIT_$($r.exit)" } }
    Add-LcStep $Action $code $null
    $script:lastE1Code = $code
    return ($r.exit -eq 0)
}

$exitCode = 1
# A base tem nomes de dispositivos do host: fica fora do repositório (temp persistente), para
# conferir a restauração mesmo se o harness falhar; a evidência só registra as diferenças.
$baseDir = Join-Path ([IO.Path]::GetTempPath()) 'LocalCamera-F4T01'
New-Item -ItemType Directory -Path $baseDir -Force | Out-Null
$baseFile = Join-Path $baseDir 'viability-baseline.json'
try {
    $b = Invoke-LcBounded 'pwsh' @('-NoProfile', '-File', "`"$baselineScript`"", '-OutFile', "`"$baseFile`"") 60
    if ($b.exit -ne 0) { throw "BASELINE_FAILED exit=$($b.exit)" }
    Add-LcStep 'baseline' 'OK' $null
    $report.dllSha256 = (Get-FileHash (Join-Path $Repo 'build\virtualcam-vs2022\Release\LocalCameraMediaSource.dll') SHA256).Hash.ToLowerInvariant()
    $ok = (Invoke-LcE1 'install-files') -and (Invoke-LcE1 'register-clsid')
    # O Frame Server carrega a DLL já no create-camera (Start): o ETW tem de começar antes.
    if ($ok -and $Etw) { $report.st405 = [ordered]@{ static = (Get-LcStaticProfileScan); etwStarted = (Invoke-LcE1 'etw-start'); etw = $null } }
    $ok = $ok -and (Invoke-LcE1 'create-camera')
    if ($ok) {
        $l = Invoke-LcBounded $probe @('--list') 60
        $names = @(($l.out -split "`r?`n") | Where-Object { $_.Trim() })
        $report.listing = [ordered]@{ exit = $l.exit; deviceLines = $names.Count; localCameraListed = [bool]($names | Where-Object { $_ -match 'LocalCamera' }) }
        Add-LcStep 'probe-list' $l.exit $report.listing
        $json = Join-Path $work 'probe.json'
        $r = Invoke-LcBounded $probe @('--name', 'LocalCamera', '--frames', "$Frames", '--timeout-s', '45', '--expect-placeholder', '--json', "`"$json`"") 75
        $report.probe = if (Test-Path $json) { Get-Content -Raw $json | ConvertFrom-Json } else { $null }
        Add-LcStep 'probe-camera' $(if ($r.timedOut) { 'HARNESS_TIMEOUT' } else { $r.exit }) ($r.err | Select-Object -First 1)
        if (-not $r.timedOut -and $r.exit -eq 0 -and $report.listing.localCameraListed) { $exitCode = 0 }
        if ($Etw) {
            $e = Invoke-LcBounded $ps51 @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$client`"", '-Action', 'etw-stop', '-TimeoutSec', '420') 450
            $ej = try { $e.out | ConvertFrom-Json } catch { $null }
            Add-LcStep 'etw-stop' $(if ($ej) { $ej.code } else { "EXIT_$($e.exit)" }) $null
            $report.st405.etw = if ($ej) { $ej.data } else { $null }
            $d = $report.st405.etw
            $report.st405['pass'] = ($null -ne $d -and $report.st405.static.profileApiHits.Count -eq 0 -and
                $d.dllLoadProcesses -ge 1 -and $d.loadedInFrameServer -and
                $null -ne $d.PSObject.Properties['frameServerProfileHits'] -and $d.frameServerProfileHits -eq 0)
            if (-not $report.st405.pass) { $exitCode = 1 }
        }
    }
} catch {
    Add-LcStep 'error' 'EXCEPTION' "$($_.Exception.Message)"
} finally {
    foreach ($a in 'remove-camera', 'unregister-clsid', 'remove-files') { [void](Invoke-LcE1 $a) }
    if ($script:lastE1Code -eq 'DEST_IN_USE') {
        # O Frame Server mantém a DLL até parar por ociosidade; sem reinício forçado do serviço.
        $idle = [Diagnostics.Stopwatch]::StartNew()
        while ($idle.Elapsed.TotalSeconds -lt 150 -and (Get-Service FrameServer).Status -ne 'Stopped') { Start-Sleep -Seconds 3 }
        Add-LcStep 'frameserver-idle-wait' (Get-Service FrameServer).Status.ToString() ([int]$idle.Elapsed.TotalSeconds)
        [void](Invoke-LcE1 'remove-files')
    }
    if (Test-Path $baseFile) {
        $c = Invoke-LcBounded 'pwsh' @('-NoProfile', '-File', "`"$baselineScript`"", '-Compare', "`"$baseFile`"") 60
        $cmp = try { $c.out | ConvertFrom-Json } catch { $null }
        $report.baselineEqual = ($c.exit -eq 0)
        $report.baselineDifferences = if ($cmp) { $cmp.differences } else { $c.err }
        $report.cleanupConfirmed = $report.baselineEqual
        if (-not $report.baselineEqual) { $exitCode = 3 }
    }
    if ($clock.Elapsed.TotalSeconds -ge $BudgetSeconds -and $exitCode -eq 0) { $exitCode = 124 }
    $report.classification = @{ 0 = 'PASS'; 1 = 'FAIL'; 3 = 'BASE_NAO_RESTAURADA'; 124 = 'INTERROMPIDO' }[$exitCode]
    $report.endUtc = [DateTime]::UtcNow.ToString('o')
    New-Item -ItemType Directory -Path (Split-Path $EvidencePath) -Force | Out-Null
    [IO.File]::WriteAllText($EvidencePath, (ConvertTo-Json $report -Depth 8), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "F4T01 $($report.classification) exit=$exitCode baselineEqual=$($report.baselineEqual) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $exitCode
