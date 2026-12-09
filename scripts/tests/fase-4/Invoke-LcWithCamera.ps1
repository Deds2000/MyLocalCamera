#Requires -Version 7
<#
Fase 4 (H+E, sem elevação): roda um harness filho com a câmera virtual registrada pela tarefa E1.
Passos: linha de base -> install-files -> register-clsid -> create-camera -> harness filho (prazo próprio)
-> [finally] remove-camera -> unregister-clsid -> remove-files (espera o Frame Server ficar ocioso, sem
reinício) -> comparação com a linha de base. A base fica fora do repositório (tem nomes de dispositivos).
Uso: pwsh -NoProfile -File scripts\tests\fase-4\Invoke-LcWithCamera.ps1 -Script <harness.ps1> -ScriptArgs @(...)
Linha de base e comparação são tiradas com o Frame Server e o FrameServerMonitor ociosos (espera
limitada, sem reiniciar serviços). Prazo total do invólucro: 595 s (o filho recebe o que sobra).
Códigos: o do filho se a base voltou; 3 se a base NÃO voltou (não iniciar outro teste); 4 se a E1 falhou
na preparação; 124 se o filho estourou o prazo.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Script,
    [string[]]$ScriptArgs = @(),
    [ValidateRange(60, 480)][int]$ChildSeconds = 420,
    [string]$SummaryPath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcFrameServerIdle.ps1')
$TotalSeconds = 595
$CleanupReserve = 175
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$ps51 = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$client = Join-Path $repo 'scripts\elevated\Request-LcElevated.ps1'
$baselineScript = Join-Path $repo 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
$baseDir = Join-Path ([IO.Path]::GetTempPath()) 'LocalCamera-F4Camera'
New-Item -ItemType Directory -Path $baseDir -Force | Out-Null
$baseFile = Join-Path $baseDir 'baseline.json'
$clock = [Diagnostics.Stopwatch]::StartNew()
$summary = [ordered]@{ script = (Split-Path -Leaf $Script); startUtc = [DateTime]::UtcNow.ToString('o'); steps = [Collections.ArrayList]::new()
    childExit = $null; baselineEqual = $null; baselineDifferences = $null; exitCode = $null; endUtc = $null }

function Add-LcStep([string]$Name, $Code) {
    [void]$summary.steps.Add([ordered]@{ step = $Name; code = $Code; t = [int]$clock.Elapsed.TotalSeconds })
    Write-Host "CAMERA-WRAP $Name code=$Code t=$([int]$clock.Elapsed.TotalSeconds)s"
}

function Invoke-LcProc([string]$File, [string[]]$Arguments, [int]$Seconds, [switch]$Inherit) {
    $p = if ($Inherit) { Start-Process -FilePath $File -ArgumentList $Arguments -NoNewWindow -PassThru }
    else {
        $out = Join-Path $baseDir ([guid]::NewGuid().ToString('N') + '.out')
        Start-Process -FilePath $File -ArgumentList $Arguments -NoNewWindow -PassThru -RedirectStandardOutput $out
    }
    if (-not $p.WaitForExit($Seconds * 1000)) {
        try { $p.Kill($true) } catch { }
        return [pscustomobject]@{ exit = $null; out = ''; timedOut = $true }
    }
    $p.WaitForExit()
    $text = if (-not $Inherit -and (Test-Path $out)) { Get-Content -Raw $out; Remove-Item $out -Force } else { '' }
    [pscustomobject]@{ exit = $p.ExitCode; out = $text; timedOut = $false }
}

function Invoke-LcE1([string]$Action) {
    $r = Invoke-LcProc $ps51 @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$client`"", '-Action', $Action, '-TimeoutSec', '120') 160
    $code = if ($r.timedOut) { 'HARNESS_TIMEOUT' } else { try { ($r.out | ConvertFrom-Json).code } catch { "EXIT_$($r.exit)" } }
    Add-LcStep $Action $code
    return $code
}

$exitCode = 4
try {
    Add-LcStep 'idle-before' (Wait-LcFrameServerIdle 45)
    $b = Invoke-LcProc 'pwsh' @('-NoProfile', '-File', "`"$baselineScript`"", '-OutFile', "`"$baseFile`"") 60
    if ($b.exit -ne 0) { throw 'BASELINE_FAILED' }
    Add-LcStep 'baseline' 'OK'
    $ready = $true
    foreach ($a in 'install-files', 'register-clsid', 'create-camera') {
        if ((Invoke-LcE1 $a) -notin 'OK', 'ALREADY_CURRENT', 'ALREADY_PRESENT') { $ready = $false; break }
    }
    if ($ready) {
        $childArgs = @('-NoProfile', '-File', "`"$((Resolve-Path $Script).Path)`"") + $ScriptArgs
        $childBudget = [int][Math]::Min($ChildSeconds, $TotalSeconds - $CleanupReserve - $clock.Elapsed.TotalSeconds)
        Add-LcStep 'child-budget' $childBudget
        if ($childBudget -lt 60) { throw 'CHILD_BUDGET_TOO_SMALL' }
        $c = Invoke-LcProc 'pwsh' $childArgs $childBudget -Inherit
        $summary.childExit = $c.exit
        Add-LcStep 'child' $(if ($c.timedOut) { 'TIMEOUT' } else { $c.exit })
        $exitCode = if ($c.timedOut) { 124 } else { [int]$c.exit }
    }
} catch {
    Add-LcStep 'error' "$($_.Exception.Message)"
} finally {
    [void](Invoke-LcE1 'remove-camera'); [void](Invoke-LcE1 'unregister-clsid')
    if ((Invoke-LcE1 'remove-files') -eq 'DEST_IN_USE') {
        # O Frame Server mantém a DLL até parar por ociosidade; sem reinício forçado do serviço.
        Add-LcStep 'frameserver-idle-wait' (Wait-LcFrameServerIdle 150)
        [void](Invoke-LcE1 'remove-files')
    }
    if (Test-Path $baseFile) {
        $left = [int][Math]::Max(0, $TotalSeconds - 15 - $clock.Elapsed.TotalSeconds)
        Add-LcStep 'idle-after' (Wait-LcFrameServerIdle ([Math]::Min(90, $left)))
        $cmp = Invoke-LcProc 'pwsh' @('-NoProfile', '-File', "`"$baselineScript`"", '-Compare', "`"$baseFile`"") 60
        $summary.baselineEqual = ($cmp.exit -eq 0)
        $summary.baselineDifferences = try { ($cmp.out | ConvertFrom-Json).differences } catch { $null }
        if (-not $summary.baselineEqual) { $exitCode = 3 }
    }
    $summary.exitCode = $exitCode; $summary.endUtc = [DateTime]::UtcNow.ToString('o')
    if ($SummaryPath) {
        New-Item -ItemType Directory -Path (Split-Path $SummaryPath) -Force | Out-Null
        [IO.File]::WriteAllText($SummaryPath, (ConvertTo-Json $summary -Depth 6), [Text.UTF8Encoding]::new($false))
    }
    Write-Host "CAMERA-WRAP exit=$exitCode baselineEqual=$($summary.baselineEqual) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $exitCode
