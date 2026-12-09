#Requires -Version 7
<#
F4-T07 AT-4.12 no PC principal: câmera registrada pela E1 e app desktop + consumidor
rodam em sessão sem token elevado (decisão do usuário de 2026-12-09; conta pode ser
Administrators, mas o processo não é elevado). Dentro de Invoke-LcWithCamera.ps1.
Prova: estado real `registered`, consumidor real recebe vídeo vivo, assistente de primeiro
uso não aparece e o rodapé acompanha o estado. Evidência sem serial/IP/usuário.
#>
[CmdletBinding()]
param(
    [ValidateRange(120, 420)][int]$DeadlineSeconds = 180,
    [Parameter(Mandatory)][string]$EvidencePath
)
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $PSScriptRoot 'LcSamsungSession.ps1')
$probeExe = Join-Path $Repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('LcAt412-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$clock = [Diagnostics.Stopwatch]::StartNew()
$phone = $null; $adbPath = $null; $script:activeProbe = $null; $script:activeProbeStop = $null
$script:LcDeadlineSeconds = $DeadlineSeconds
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$report = [ordered]@{ schema = 'F4-at412-v1'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    source = 'Samsung real via USB/ADB + desktop real (sem mock)'
    token = [ordered]@{ elevated = $isAdmin; acceptedEquivalence = $true
        limitation = 'sessao nao elevada da conta atual; conta pode estar em Administrators' }
    parameters = [ordered]@{ deadlineS = $DeadlineSeconds }
    stages = [Collections.Generic.List[string]]::new(); sessions = [Collections.Generic.List[object]]::new()
    checks = [ordered]@{}; androidCleanupConfirmed = $false; elapsedMs = 0 }

function Get-DesktopFacts {
    $dom = Invoke-PreviewJS @'
(() => {
  const setup = document.querySelector('[data-testid="vcam-setup"]');
  const g = document.querySelector('[data-testid="health-bar"] [data-testid="vcam-indicator"]');
  const h = g && g.querySelector('[data-kind="vcam"]');
  const dot = h && h.firstElementChild;
  const detail = g && g.querySelector('span.truncate');
  return {
    assistantPresent: !!setup, indicatorPresent: !!g,
    detail: detail ? detail.textContent.trim() : '', dotClass: dot ? dot.className : '',
    name: g ? g.getAttribute('aria-label') : ''
  };
})()
'@
    $api = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('vcam_state')"
    [pscustomobject]@{ dom = $dom; api = $api }
}

function Wait-DesktopFacts([scriptblock]$Predicate, [int]$Seconds, [string]$Failure) {
    $script:facts = $null
    Wait-LcUntil {
        $script:facts = Get-DesktopFacts
        if ($null -eq $script:facts) { return $false }
        return (& $Predicate $script:facts)
    } $Seconds $Failure
    return $script:facts
}

try {
    if ($isAdmin) { throw 'AT412_ELEVATED_SESSION' }
    Add-Stage 'usb-selection'
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $adbPath = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source

    Invoke-SamsungSession 90 {
        Add-Stage 'registered-state'
        $registered = Wait-DesktopFacts {
            param($f)
            $null -ne $f.dom -and $null -ne $f.api -and $f.api.state -ceq 'registered' -and
            $f.api.consumers -eq 0 -and !$f.dom.assistantPresent -and
            $f.dom.dotClass -match 'bg-ok' -and
            ($f.dom.detail -match '^(Câmera pronta|Camera ready)$')
        } 20 'AT412_REGISTERED_STATE_MISSING'
        $report.checks['registered'] = [ordered]@{ api = $registered.api; dom = $registered.dom }

        Add-Stage 'consumer-open'
        $stopFile = Join-Path $work 'probe.stop'
        $probe = Start-CameraProbe 600 45 @('--expect-live', '--stop-file', $stopFile)
        $script:activeProbe = $probe; $script:activeProbeStop = $stopFile
        $inUse = Wait-DesktopFacts {
            param($f)
            $null -ne $f.dom -and $null -ne $f.api -and $f.api.state -ceq 'in_use' -and
            $f.api.consumers -eq 1 -and !$f.dom.assistantPresent -and
            $f.dom.dotClass -match 'bg-brand' -and
            ($f.dom.detail -match '^(Câmera em uso \(1\)|Camera in use \(1\))$')
        } 20 'AT412_IN_USE_STATE_MISSING'
        $report.checks['inUse'] = [ordered]@{ api = $inUse.api; dom = $inUse.dom }
        Start-Sleep -Seconds 3
        [IO.File]::WriteAllText($stopFile, 'stop')
        $r = Wait-CameraProbe $probe
        $script:activeProbe = $null; $script:activeProbeStop = $null
        $report.checks['consumer'] = [ordered]@{ exit = $r.exit; frames = $r.report.frames; errors = @($r.report.errors) }

        Add-Stage 'consumer-close'
        $left = Wait-DesktopFacts {
            param($f)
            $null -ne $f.dom -and $null -ne $f.api -and $f.api.state -ceq 'registered' -and
            $f.api.consumers -eq 0 -and !$f.dom.assistantPresent -and
            $f.dom.dotClass -match 'bg-ok' -and
            ($f.dom.detail -match '^(Câmera pronta|Camera ready)$')
        } 20 'AT412_NOT_LEFT_IN_USE'
        $report.checks['leftInUse'] = [ordered]@{ api = $left.api; dom = $left.dom }
        $desktop.Refresh()
        $report.checks['desktopAlive'] = !$desktop.HasExited
        $report.checks['phoneStillStreaming'] = ($script:androidTest -and !$script:androidTest.HasExited)
        $report.checks['at412'] = ($r.exit -eq 0 -and $r.report.frames -ge 30 -and
            $registered.api.state -ceq 'registered' -and $inUse.api.state -ceq 'in_use' -and
            $left.api.state -ceq 'registered' -and !$desktop.HasExited -and
            $script:androidTest -and !$script:androidTest.HasExited)
    }

    $bad = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ })
    $idle = @($report.sessions | Where-Object { -not $_.androidIdleAfter }).Count -eq 0
    $report.status = if ($bad.Count -eq 0 -and $idle) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'AT412_HARNESS_ERROR' }
    $report['errorDetail'] = ($m -replace '\d{1,3}(\.\d{1,3}){3}', '<ip>' -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>').Substring(0, [Math]::Min(200, $m.Length))
    if ($null -ne $script:facts) { $report['lastFacts'] = $script:facts }
} finally {
    if ($script:activeProbe) {
        try {
            if ($script:activeProbeStop -and !(Test-Path -LiteralPath $script:activeProbeStop)) {
                [IO.File]::WriteAllText($script:activeProbeStop, 'stop')
            }
            [void](Wait-CameraProbe $script:activeProbe)
        } catch { }
        $script:activeProbe = $null; $script:activeProbeStop = $null
    }
    if ($phone) { try { $report.androidCleanupConfirmed = Stop-OwnedAndroid } catch { $report.androidCleanupConfirmed = $false } }
    if (!$report.androidCleanupConfirmed -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'AT412_ANDROID_CLEANUP' }
    $report.elapsedMs = [int]$clock.ElapsedMilliseconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "AT412 $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
