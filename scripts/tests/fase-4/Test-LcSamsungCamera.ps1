#Requires -Version 7
<#
Fase 4 com o Samsung REAL (decisão do usuário 2026-12-09: sem mock-sender). Roda dentro de
Invoke-LcWithCamera.ps1, que registra/remove a câmera via E1 e compara a linha de base.
Reaproveita os blocos aprovados do F3 (seleção USB do Samsung, broker de pareamento + instrumentação
DeepLinkDispatchTest, aprovação "Só desta vez" via UIA, desktop release com perfil isolado).
  -Scenario Live      : uma sessão; com o preview desenhando, vcam-probe exige vídeo vivo na câmera.
  -Scenario Reconnect : F4-T02/AT-4.07/08: probe aberto antes do desktop; duas sessões de desktop
                        (cada uma encerrada pelo runtime); exige placeholder > vídeo > placeholder > vídeo
                        com a câmera aberta o tempo todo.
  -Scenario Latency   : PT-4.03: 60 s de vídeo vivo; casa cada quadro novo entregue pela câmera com o
                        último quadro escrito pelo desktop antes da entrega (slot "último vence" da DLL),
                        no relógio QPC comum; latência = chegada no consumidor - recepção no desktop.
Prazo total 280 s (os helpers do F3 abortam aos 285 s). Serial/IP ficam só em memória.
#>
[CmdletBinding()]
param([ValidateSet('Live', 'Reconnect', 'Latency')][string]$Scenario = 'Live', [string]$EvidencePath)
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$t10 = Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10'
$t11 = Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T11'
. (Join-Path $t10 'F3T10LT302.Device.ps1')
. (Join-Path $t11 'F3T11Disconnect.ps1')
. (Join-Path $t11 'F3T11SyntheticRuntime.ps1')
if (-not ('F3T10PairingBroker' -as [type])) { Add-Type -Path (Join-Path $t10 'F3T10PairingBroker.cs') }
if (-not ('F3T10InstrumentationCapture' -as [type])) { Add-Type -Path (Join-Path $t10 'F3T10InstrumentationCapture.cs') }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
if (!$EvidencePath) { $EvidencePath = Join-Path $Repo "docs\tests\evidence\fase-4\F4-T02\samsung-$($Scenario.ToLower()).json" }
$probeExe = Join-Path $Repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('LcSamsung-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)

$clock = [Diagnostics.Stopwatch]::StartNew()
$phone = $null; $adbPath = $null; $androidTest = $null; $capture = $null; $stderrTask = $null
$script:ownedAppPid = $null; $script:broker = $null; $script:sessionLaunched = $false
$report = [ordered]@{ schema = 'F4-samsung-camera-v1'; scenario = $Scenario; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    source = 'Samsung real via USB/ADB (sem mock)'; stages = [Collections.Generic.List[string]]::new()
    sessions = [Collections.Generic.List[object]]::new(); probe = $null; checks = [ordered]@{}
    androidCleanupConfirmed = $false; elapsedMs = 0 }

function Add-Stage([string]$Name) {
    if ($clock.Elapsed.TotalSeconds -ge 280) { throw 'F4S_TOTAL_DEADLINE' }
    $report.stages.Add("$Name@$([int]$clock.Elapsed.TotalSeconds)s"); Write-Host "STAGE $Name t=$([int]$clock.Elapsed.TotalSeconds)s"
}
function Start-CameraProbe([int]$Frames, [int]$TimeoutS, [string[]]$Extra) {
    $json = Join-Path $work ('probe-' + [guid]::NewGuid().ToString('N') + '.json')
    $a = @('--name', 'LocalCamera', '--frames', "$Frames", '--timeout-s', "$TimeoutS", '--json', $json) + $Extra
    $p = Start-Process -FilePath $probeExe -ArgumentList $a -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $work 'probe.out')
    [pscustomobject]@{ p = $p; json = $json; t = $TimeoutS; sw = [Diagnostics.Stopwatch]::StartNew() }
}
function Wait-CameraProbe($h) {
    $rest = [int][Math]::Max(1000, ($h.t + 10) * 1000 - $h.sw.ElapsedMilliseconds)
    if (!$h.p.WaitForExit($rest)) { try { $h.p.Kill($true) } catch { }; throw 'F4S_PROBE_HARD_TIMEOUT' }
    $h.p.WaitForExit()
    $r = if (Test-Path $h.json) { Get-Content -Raw $h.json | ConvertFrom-Json } else { $null }
    [pscustomobject]@{ exit = $h.p.ExitCode; report = $r }
}
function Get-Pct([double[]]$v, [double]$p) {
    if ($v.Count -eq 0) { return $null }
    $o = [double[]]($v | Sort-Object); $o[[Math]::Max(0, [int][Math]::Ceiling($p / 100 * $o.Count) - 1)]
}
# PT-4.03: casa as amostras novas do probe com o rastro do desktop (µs de QPC nos dois lados).
function Measure-Latency($probeRows, $desktopFrames) {
    $w = @($desktopFrames | ForEach-Object { , @([double]$_[0], [double]$_[1]) } | Sort-Object { $_[1] })
    $tot = [Collections.Generic.List[double]]::new(); $dll = [Collections.Generic.List[double]]::new()
    $fs = [Collections.Generic.List[double]]::new(); $ambiguous = 0; $unmatched = 0; $k = -1
    foreach ($row in $probeRows) {
        if ([int]$row[2] -ne 1) { continue }
        $d = [double]$row[0] / 10; $r = [double]$row[1]
        while ($k + 1 -lt $w.Count -and $w[$k + 1][1] -le $d) { $k++ }
        if ($k -lt 0 -or ($d - $w[$k][1]) -gt 200000) { $unmatched++; continue }
        if ($d - $w[$k][1] -lt 1000) { $ambiguous++ }
        $tot.Add($r - $w[$k][0]); $dll.Add($d - $w[$k][1]); $fs.Add($r - $d)
    }
    $pct = { param($l) if ($l.Count) { [ordered]@{ p50 = Get-Pct $l 50; p95 = Get-Pct $l 95; max = ($l | Measure-Object -Maximum).Maximum } } }
    $desk = [double[]]@($w | ForEach-Object { $_[1] - $_[0] })
    [ordered]@{ unit = 'us'; matched = $tot.Count; unmatched = $unmatched; ambiguousUnder1ms = $ambiguous
        desktopFrames = $w.Count; receptionToConsumer = (& $pct $tot); receptionToWrite = (& $pct $desk)
        writeToDllDelivery = (& $pct $dll); dllDeliveryToConsumer = (& $pct $fs) }
}
function Stop-OwnedAndroid {
    # Propriedade: cada sessão só começa com o pacote ocioso e é esta execução que lança a instrumentação;
    # então um processo do app vivo aqui nasceu dela. Com PID visto, exige que seja o mesmo (regra do F3-T11).
    $current = Get-PackageProcessId 'com.localcamera.app'
    $ours = $script:sessionLaunched -and ($null -eq $script:ownedAppPid -or $current -eq $script:ownedAppPid)
    if ($null -ne $current -and $ours) {
        [void](Invoke-Lt302AdbPrivate -Arguments @('-s', $phone.Serial, 'shell', 'am', 'force-stop', 'com.localcamera.app') -TimeoutSeconds 8)
    }
    if ($script:androidTest) {
        if (!$script:androidTest.HasExited -and !$script:androidTest.WaitForExit(8000)) { $script:androidTest.Kill($true); [void]$script:androidTest.WaitForExit(3000) }
        $script:androidTest.Dispose(); $script:androidTest = $null
    }
    $script:ownedAppPid = $null; $script:sessionLaunched = $false
    $idle = [Diagnostics.Stopwatch]::StartNew()
    do {
        $post = Test-Lt302AndroidPackages -Serial $phone.Serial
        $ok = (!$post.PreexistingProcess -and $null -eq (Get-PackageProcessId 'com.localcamera.app'))
        if (!$ok) { Start-Sleep -Milliseconds 500 }
    } while (!$ok -and $idle.Elapsed.TotalSeconds -lt 6)
    return $ok
}

# Uma vida do desktop: parear o Samsung, aprovar só desta vez, preview desenhando, ação, encerrar.
function Invoke-SamsungSession([int]$HoldSeconds, [scriptblock]$WhileStreaming) {
    $lcSess = [ordered]@{ paired = $false; approved = $false; previewDrawing = $false; streamSeconds = $HoldSeconds; androidIdleAfter = $false }
    $report.sessions.Add($lcSess)
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    if (!$state.PackagesInstalled -or $state.PreexistingProcess -or !$state.SafeToStart) { throw 'F4S_PACKAGES_NOT_IDLE' }
    $verify = {
        param($desktop, $hwnd)
        $window = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$hwnd)
        if (!$window -or $window.Current.ProcessId -ne $desktop.Id) { throw 'F4S_WINDOW_OWNERSHIP_INVALID' }
        Add-Stage 'pairing-broker'
        $pair = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
        $route = Get-Lt302PairingRoute -Interfaces @($pair.interfaces) -PhoneAddresses @($phone.Addresses)
        Assert-Lt302WifiRoute $phone.Serial $route
        $script:broker = [F3T10PairingBroker]::new([string]$pair.qrcodeUri, [string]$route.HostIp, [string]$route.PeerIp)
        $runner = 'com.localcamera.app.test/androidx.test.runner.AndroidJUnitRunner'
        $script:sessionLaunched = $true
        Start-AndroidInstrumentation @('-s', $phone.Serial, 'shell', 'am', 'instrument', '-w', '-r',
            '-e', 'class', 'com.localcamera.app.DeepLinkDispatchTest#actionView_deliversAndRedactsPairingData',
            '-e', 'pairingBroker', ('{0}:{1}' -f $route.HostIp, $script:broker.Port),
            '-e', 'holdStreamingMs', "$(($HoldSeconds + 60) * 1000)", '-e', 'expectOneTimeApproval', 'true', $runner)
        Wait-Local { [bool]$script:broker.RequestServed } 45 'F4S_PAIRING_BROKER_TIMEOUT'
        $script:broker.Dispose(); $script:broker = $null; $lcSess.paired = $true
        Add-Stage 'approve-one-time'
        Wait-Local { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')") } 45 'F4S_APPROVAL_DIALOG_TIMEOUT'
        # A árvore UIA do WebView2 expõe o botão depois do DOM: procurar por até 15 s.
        $button = $null; $uiaWait = [Diagnostics.Stopwatch]::StartNew()
        while (!$button -and $uiaWait.Elapsed.TotalSeconds -lt 15) {
            foreach ($label in 'Só desta vez', 'Just this time') {
                $button = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                    [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty, $label))
                if ($button) { break }
            }
            if (!$button) { Start-Sleep -Milliseconds 300 }
        }
        if (!$button) { throw 'F4S_APPROVE_ONCE_NOT_FOUND' }
        $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        $lcSess.approved = $true
        Wait-Local { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") -ge 30 } 45 'F4S_PREVIEW_NOT_DRAWING'
        $script:ownedAppPid = Get-PackageProcessId 'com.localcamera.app'
        if (!$script:ownedAppPid -or $script:androidTest.HasExited) { throw 'F4S_STREAM_NOT_ACTIVE' }
        $lcSess.previewDrawing = $true
        Add-Stage 'streaming'
        if ($WhileStreaming) { & $WhileStreaming } else { Start-Sleep -Seconds $HoldSeconds }
    }
    try { Invoke-F3T11Runtime -Repo $Repo -Verify $verify | Out-Null }
    finally {
        if ($script:broker) { $script:broker.Dispose(); $script:broker = $null }
        $lcSess.androidIdleAfter = Stop-OwnedAndroid
    }
}

$probeH = $null
try {
    Add-Stage 'usb-selection'
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $adbPath = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source
    if ($Scenario -eq 'Live') {
        Invoke-SamsungSession 0 {
            $h = Start-CameraProbe 300 45 @('--expect-live')
            $r = Wait-CameraProbe $h
            $report.probe = $r.report; $report.checks['probeExit'] = $r.exit
            $report.checks['liveOnCamera'] = ($r.exit -eq 0 -and $r.report -and $r.report.pass)
        }
    } elseif ($Scenario -eq 'Latency') {
        Invoke-SamsungSession 0 {
            $tracePath = Join-Path $work 'probe-trace.json'
            $h = Start-CameraProbe 1800 90 @('--expect-live', '--latency-trace', $tracePath)
            $r = Wait-CameraProbe $h
            Add-Stage 'desktop-trace'
            $dt = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('vcam_latency_trace', { windowMs: 120000 })"
            $rows = if (Test-Path $tracePath) { @((Get-Content -Raw $tracePath | ConvertFrom-Json).samples) } else { @() }
            $report.probe = $r.report; $report.checks['probeExit'] = $r.exit
            $report.checks['probeValid'] = ($r.exit -eq 0 -and $r.report -and $r.report.pass)
            $fsTransit = [double[]]@($rows | Where-Object { [int]$_[2] -eq 1 } | ForEach-Object { [double]$_[1] - [double]$_[0] / 10 })
            $report['sampleTimeOnQpc'] = [ordered]@{ p50us = Get-Pct $fsTransit 50; p95us = Get-Pct $fsTransit 95 }
            $report.checks['sampleTimeIsQpc'] = ($fsTransit.Count -gt 0 -and (Get-Pct $fsTransit 50) -ge 0 -and (Get-Pct $fsTransit 95) -lt 100000)
            $lat = Measure-Latency $rows @($dt.frames)
            $report['latency'] = $lat
            $report.checks['enoughMatched'] = ($lat.matched -ge 1500)
            $report.checks['p95Within30ms'] = ($lat.receptionToConsumer -and $lat.receptionToConsumer.p95 -le 30000)
        }
    } else {
        Add-Stage 'probe-open-before-desktop'
        $probeH = Start-CameraProbe 3600 130 @()
        Start-Sleep -Seconds 3
        Invoke-SamsungSession 8 $null
        Add-Stage 'desktop-closed-gap'
        Start-Sleep -Seconds 3
        Invoke-SamsungSession 8 $null
        Add-Stage 'wait-probe'
        $r = Wait-CameraProbe $probeH; $probeH = $null
        $report.probe = $r.report; $report.checks['probeExit'] = $r.exit
        $kinds = @($r.report.segments | ForEach-Object { $_.kind }) -join '>'
        $report.checks['segments'] = $kinds
        $report.checks['placeholderLivePlaceholderLive'] = ($kinds -match '^placeholder>live>placeholder>live')
        $report.checks['cameraStayedOpen'] = ($r.report -and $r.report.frames -ge 3600)
        $report.checks['probeValid'] = ($r.exit -eq 0 -and $r.report.pass)
    }
    $bad = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ })
    $report.status = if ($bad.Count -eq 0 -and @($report.sessions | Where-Object { -not $_.androidIdleAfter }).Count -eq 0) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'F4S_HARNESS_ERROR' }
    $report['errorDetail'] = ($m -replace '\d{1,3}(\.\d{1,3}){3}', '<ip>' -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>').Substring(0, [Math]::Min(200, $m.Length))
} finally {
    if ($probeH) { try { [void](Wait-CameraProbe $probeH) } catch { } }
    if ($phone) { try { $report.androidCleanupConfirmed = Stop-OwnedAndroid } catch { $report.androidCleanupConfirmed = $false } }
    if (!$report.androidCleanupConfirmed -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'F4S_ANDROID_CLEANUP' }
    $report.elapsedMs = [int]$clock.ElapsedMilliseconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 7), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "F4S $Scenario $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
