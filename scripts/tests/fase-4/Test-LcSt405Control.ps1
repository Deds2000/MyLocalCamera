#Requires -Version 7
<#
F4-T01 / ST-4.05, execução de controle (H+E, sem elevação): a mesma sessão ETW da E1 enquanto o Frame
Server serve OUTRA câmera do host, sem a DLL LocalCamera instalada. Mostra quais aberturas no perfil o
serviço faz sozinho, para separá-las das que poderiam vir da DLL. Não registra câmera nem CLSID.
Passos: espera ociosa -> linha de base (fora do repo) -> etw-start -> vcam-probe na outra câmera
(60 quadros, sem exigir vídeo vivo) -> etw-stop -> espera ociosa -> comparação com a base.
Códigos: 0 = controle medido e base igual; 1 = controle sem medida; 3 = base não voltou; 124 = prazo.
#>
[CmdletBinding()]
param([string]$EvidencePath)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $PSScriptRoot 'LcFrameServerIdle.ps1')
if (!$EvidencePath) { $EvidencePath = Join-Path $repo 'docs\tests\evidence\fase-4\F4-T01\st-4.05-control.json' }
$ps51 = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$client = Join-Path $repo 'scripts\elevated\Request-LcElevated.ps1'
$baselineScript = Join-Path $repo 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
$probe = Join-Path $repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('LocalCamera-ST405C-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null
$baseFile = Join-Path $work 'baseline.json'
$clock = [Diagnostics.Stopwatch]::StartNew()
$report = [ordered]@{ schema = 'F4T01-st405-control-v1'; startUtc = [DateTime]::UtcNow.ToString('o')
    controlDevice = '<outra camera do host>'; steps = [Collections.ArrayList]::new(); probe = $null; etw = $null
    baselineEqual = $null; baselineDifferences = $null; exitCode = $null; endUtc = $null }

function Add-LcStep([string]$Name, $Code) {
    [void]$report.steps.Add([ordered]@{ step = $Name; code = $Code; t = [int]$clock.Elapsed.TotalSeconds })
    Write-Host "STEP $Name code=$Code t=$([int]$clock.Elapsed.TotalSeconds)s"
}
function Invoke-LcProc([string]$File, [string[]]$Arguments, [int]$Seconds) {
    $out = Join-Path $work ([guid]::NewGuid().ToString('N') + '.out')
    $p = Start-Process -FilePath $File -ArgumentList $Arguments -NoNewWindow -PassThru -RedirectStandardOutput $out
    if (-not $p.WaitForExit($Seconds * 1000)) { try { $p.Kill($true) } catch { }; return [pscustomobject]@{ exit = $null; out = '' } }
    $p.WaitForExit()
    [pscustomobject]@{ exit = $p.ExitCode; out = $(if (Test-Path $out) { Get-Content -Raw $out } else { '' }) }
}
function Invoke-LcE1([string]$Action, [int]$Timeout = 120) {
    $r = Invoke-LcProc $ps51 @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$client`"", '-Action', $Action, '-TimeoutSec', "$Timeout") ($Timeout + 30)
    $j = try { $r.out | ConvertFrom-Json } catch { $null }
    Add-LcStep $Action $(if ($j) { $j.code } else { "EXIT_$($r.exit)" })
    return $j
}

$exitCode = 1
try {
    Add-LcStep 'idle-before' (Wait-LcFrameServerIdle 45)
    if ((Invoke-LcProc 'pwsh' @('-NoProfile', '-File', "`"$baselineScript`"", '-OutFile', "`"$baseFile`"") 60).exit -ne 0) { throw 'BASELINE_FAILED' }
    Add-LcStep 'baseline' 'OK'
    $list = Invoke-LcProc $probe @('--list') 30
    $device = @($list.out -split "`r?`n" | Where-Object { $_ -and $_ -notmatch 'LocalCamera' } |
            ForEach-Object { ($_ -split "`t")[0].Trim() } | Where-Object { $_ }) | Select-Object -First 1
    if (!$device) { throw 'NO_CONTROL_CAMERA' }
    if ((Invoke-LcE1 'etw-start').code -ne 'OK') { throw 'ETW_START_FAILED' }
    $json = Join-Path $work 'probe.json'
    $r = Invoke-LcProc $probe @('--name', "`"$device`"", '--frames', '60', '--timeout-s', '30', '--json', "`"$json`"") 45
    Add-LcStep 'probe-control' $r.exit
    if (Test-Path $json) {
        $pj = Get-Content -Raw $json | ConvertFrom-Json
        $report.probe = [ordered]@{ exit = $r.exit; frames = $pj.frames; fps = $pj.fps; errors = @($pj.errors | ForEach-Object { ($_ -replace [regex]::Escape($device), '<cam>') }) }
    }
    $e = Invoke-LcE1 'etw-stop' 420
    $report.etw = if ($e) { $e.data } else { $null }
    if ($report.etw -and $report.etw.dllLoadProcesses -eq 0) { $exitCode = 0 }
} catch {
    Add-LcStep 'error' "$($_.Exception.Message)"
} finally {
    if ($report.steps | Where-Object { $_.step -eq 'etw-start' -and $_.code -eq 'OK' } | Select-Object -First 1) {
        if (-not $report.etw) { [void](Invoke-LcE1 'etw-stop' 420) }
    }
    Add-LcStep 'idle-after' (Wait-LcFrameServerIdle 120)
    if (Test-Path $baseFile) {
        $c = Invoke-LcProc 'pwsh' @('-NoProfile', '-File', "`"$baselineScript`"", '-Compare', "`"$baseFile`"") 60
        $report.baselineEqual = ($c.exit -eq 0)
        $report.baselineDifferences = try { ($c.out | ConvertFrom-Json).differences } catch { $null }
        if (-not $report.baselineEqual) { $exitCode = 3 }
    }
    if ($clock.Elapsed.TotalSeconds -ge 540 -and $exitCode -eq 0) { $exitCode = 124 }
    $report.exitCode = $exitCode; $report.endUtc = [DateTime]::UtcNow.ToString('o')
    New-Item -ItemType Directory -Path (Split-Path $EvidencePath) -Force | Out-Null
    [IO.File]::WriteAllText($EvidencePath, (ConvertTo-Json $report -Depth 6), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "ST405-CONTROL exit=$exitCode baselineEqual=$($report.baselineEqual) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $exitCode
