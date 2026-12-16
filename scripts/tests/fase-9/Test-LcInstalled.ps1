<#
F9-T07: condutor das etapas de verificacao da instalacao real (IT-9.01 / AT-9.08 / AT-9.09). Sem elevacao; NUNCA instala nem
desinstala (isso e `scripts/install.ps1`, com o UAC do usuario). Cada etapa grava evidencia so com numeros/estados em
docs/tests/evidence/fase-9/F9-T07/<etapa>.json. A base (nomes de cameras) fica FORA do repo: %TEMP%\LocalCamera-F9T07\baseline.json.
  -Stage Baseline    : antes de instalar. Frame Server ocioso, Get-LcHostBaseline -OutFile, Test-LcResidue (esperado clean=true).
  -Stage PostInstall : depois de install.ps1 -Action Install. Residuos presentes (instalado), exe/DLL, camera "LocalCamera", Frame Server.
  -Stage Smoke       : app instalado + Samsung (Test-LcInstalledSmoke.ps1) em processo filho com WATCHDOG de 540 s; so mata a arvore propria.
  -Stage Compare     : depois de install.ps1 -Action Uninstall. Test-LcResidue clean=true E Get-LcHostBaseline -Compare equal=true.
Saida: 0 verde, 1 vermelho/incompleto, 5 watchdog (a limpeza propria roda sozinha).
#>
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('Baseline', 'PostInstall', 'Smoke', 'Compare')][string]$Stage,
    [int]$WatchdogSeconds = 540, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
if (-not $EvidenceDir) { $EvidenceDir = Join-Path $repo 'docs\tests\evidence\fase-9\F9-T07' }
$workDir = Join-Path ([IO.Path]::GetTempPath()) 'LocalCamera-F9T07'; $baseFile = Join-Path $workDir 'baseline.json'
$baselineScript = Join-Path $repo 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
$residueScript = Join-Path $repo 'scripts\Test-LcResidue.ps1'
$smokeScript = Join-Path $PSScriptRoot 'Test-LcInstalledSmoke.ps1'
$clock = [Diagnostics.Stopwatch]::StartNew()
[void][IO.Directory]::CreateDirectory($workDir); [void][IO.Directory]::CreateDirectory($EvidenceDir)
. (Join-Path $repo 'scripts\tests\fase-4\LcFrameServerIdle.ps1')

# Roda um script filho com prazo; mata so a arvore dele. Devolve @{ exit; out; timedOut }.
function Invoke-Owned([string]$File, [string[]]$Arguments, [int]$Seconds) {
    $out = Join-Path $workDir ([guid]::NewGuid().ToString('N') + '.out')
    $p = Start-Process -FilePath (Get-Command pwsh).Source -ArgumentList (@('-NoProfile', '-File', $File) + $Arguments) -NoNewWindow -PassThru -RedirectStandardOutput $out
    if (-not $p.WaitForExit($Seconds * 1000)) {
        try { & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null } catch { }
        [void]$p.WaitForExit(10000)
        return @{ exit = $null; out = (Get-Content -LiteralPath $out -Raw -ErrorAction SilentlyContinue); timedOut = $true }
    }
    $p.WaitForExit()
    return @{ exit = $p.ExitCode; out = (Get-Content -LiteralPath $out -Raw -ErrorAction SilentlyContinue); timedOut = $false }
}
function ConvertFrom-LcJsonText($t) { try { return ($t | ConvertFrom-Json) } catch { return $null } }
function Get-Residue { $r = Invoke-Owned $residueScript @() 60; $j = ConvertFrom-LcJsonText $r.out
    if ($null -eq $j) { return $null }; return $j }
function Save-Evidence([string]$Name, $Obj) {
    $Obj['elapsedSeconds'] = [int]$clock.Elapsed.TotalSeconds; $Obj['finishedUtc'] = (Get-Date).ToUniversalTime().ToString('o')
    [IO.File]::WriteAllText((Join-Path $EvidenceDir "$Name.json"), ($Obj | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
}
function Get-Names($c) { @($c | ForEach-Object { [string]$_.friendlyName }) }
$report = [ordered]@{ task = 'F9-T07'; stage = $Stage; status = 'INCOMPLETE'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); checks = [ordered]@{} }
$code = 1
try {
    switch ($Stage) {
        'Baseline' {
            $report.frameServerIdleWait = Wait-LcFrameServerIdle 45
            $b = Invoke-Owned $baselineScript @('-OutFile', $baseFile) 60
            $base = if (Test-Path -LiteralPath $baseFile) { Get-Content -LiteralPath $baseFile -Raw | ConvertFrom-Json } else { $null }
            $res = Get-Residue
            $report.checks.baselineSaved = [bool]($b.exit -eq 0 -and $base)
            $report.checks.residueClean = [bool]($res -and $res.clean -eq $true -and $res.unknown -eq 0)
            $report.baseline = [ordered]@{ cameraCount = if ($base) { $base.cameraCount } else { $null }
                frameServer = if ($base) { $base.frameServer.FrameServer.status } else { $null }
                frameServerMonitor = if ($base) { $base.frameServer.FrameServerMonitor.status } else { $null }
                localCameraInBase = [bool]($base -and @(Get-Names $base.cameras | Where-Object { $_ -match 'LocalCamera' }).Count -gt 0) }
            $report.checks.noLocalCameraInBase = ($report.baseline.localCameraInBase -eq $false)
        }
        'PostInstall' {
            $res = Get-Residue
            $present = if ($res) { @($res.items | Where-Object { $_.present -eq $true } | ForEach-Object { $_.name }) } else { @() }
            $report.residueItemsPresent = $present; $report.residueUnknown = if ($res) { $res.unknown } else { $null }
            foreach ($n in 'clsid-com', 'install-dir', 'firewall-rules', 'uninstall-entry') { $report.checks["present_$n"] = ($present -contains $n) }
            $report.checks.exeInstalled = (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'LocalCamera\desktop.exe'))
            $report.checks.dllInstalled = [bool](Get-ChildItem -LiteralPath (Join-Path $env:ProgramFiles 'LocalCamera') -Recurse -Filter 'LocalCameraMediaSource.dll' -ErrorAction SilentlyContinue)
            $report.frameServerIdleWait = Wait-LcFrameServerIdle 45
            $b = Invoke-Owned $baselineScript @() 60; $now = ConvertFrom-LcJsonText $b.out
            $base = if (Test-Path -LiteralPath $baseFile) { Get-Content -LiteralPath $baseFile -Raw | ConvertFrom-Json } else { $null }
            $report.cameraCount = [ordered]@{ base = if ($base) { $base.cameraCount } else { $null }; now = if ($now) { $now.cameraCount } else { $null } }
            # A camera persistente do hook e um dispositivo SWD\VCAMDEVAPI; o nome "LocalCamera" so aparece na
            # interface de camera, entao a prova vem do item 'virtual-camera' do verificador de residuos.
            $report.checks.cameraEnumerated = ($present -contains 'virtual-camera')
            $report.frameServer = if ($now) { [ordered]@{ FrameServer = $now.frameServer.FrameServer.status; Monitor = $now.frameServer.FrameServerMonitor.status } } else { $null }
            $report.checks.frameServerNotDegraded = [bool]($now -and $now.frameServer.FrameServer -and $now.frameServer.FrameServer.status -in 'Stopped', 'Running')
        }
        'Smoke' {
            $ev = Join-Path $EvidenceDir 'smoke.json'
            $r = Invoke-Owned $smokeScript @('-EvidencePath', $ev, '-DeadlineSeconds', "$($WatchdogSeconds - 20)") $WatchdogSeconds
            $report.smokeExit = $r.exit; $report.watchdogFired = $r.timedOut
            if ($r.timedOut) {   # watchdog: limpeza so do que este teste criou (Wi-Fi, reverse, app do celular, desktop instalado, dados do app)
                $c = Invoke-Owned $smokeScript @('-CleanupOnly') 90
                $report.cleanupOnlyExit = $c.exit; $report.cleanupOnly = ConvertFrom-LcJsonText $c.out
                $report.failure = 'WATCHDOG_TIMEOUT'; $code = 5
            }
            $sm = if (Test-Path -LiteralPath $ev) { Get-Content -LiteralPath $ev -Raw | ConvertFrom-Json } else { $null }
            $report.checks.smokePass = [bool]($sm -and $sm.status -eq 'PASS' -and $r.exit -eq 0)
        }
        'Compare' {
            $res = Get-Residue
            $report.checks.residueClean = [bool]($res -and $res.clean -eq $true -and $res.unknown -eq 0)
            $report.residueItemsPresent = if ($res) { @($res.items | Where-Object { $_.present -eq $true } | ForEach-Object { $_.name }) } else { $null }
            $report.frameServerIdleWait = Wait-LcFrameServerIdle 90
            $c = Invoke-Owned $baselineScript @('-Compare', $baseFile) 60; $cj = ConvertFrom-LcJsonText $c.out
            $report.checks.baselineEqual = [bool]($cj -and $cj.equal -eq $true -and $c.exit -eq 0)
            $report.baselineDifferenceCount = if ($cj) { @($cj.differences).Count } else { $null }
        }
    }
    $bad = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ })
    $report.status = if ($report.watchdogFired) { 'INCOMPLETE' } elseif ($bad.Count -eq 0) { 'PASS' } else { 'FAIL' }
    if ($report.status -eq 'PASS') { $code = 0 }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = ($m -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>').Substring(0, [Math]::Min(200, $m.Length))
} finally {
    if ($Stage -ne 'Smoke') { Save-Evidence ($Stage.ToLower()) $report } else { Save-Evidence 'smoke-run' $report }
    Write-Host "F9T07 $Stage $($report.status) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $code
