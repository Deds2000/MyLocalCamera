# Funções comuns dos harnesses da Fase 4 com o Samsung REAL (sem mock). Dot-source no escopo do script.
# O chamador define: $Repo, $clock, $report (com .sessions), $work, $probeExe, $phone, $adbPath e
# $script:LcDeadlineSeconds (prazo total). Reaproveita os blocos aprovados do F3-T10/T11.
$t10 = Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10'
$t11 = Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T11'
. (Join-Path $t10 'F3T10LT302.Device.ps1')
. (Join-Path $t11 'F3T11Disconnect.ps1')
. (Join-Path $t11 'F3T11SyntheticRuntime.ps1')
if (-not ('F3T10PairingBroker' -as [type])) { Add-Type -Path (Join-Path $t10 'F3T10PairingBroker.cs') }
if (-not ('F3T10InstrumentationCapture' -as [type])) { Add-Type -Path (Join-Path $t10 'F3T10InstrumentationCapture.cs') }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$script:ownedAppPid = $null; $script:broker = $null; $script:sessionLaunched = $false; $script:lastAndroidIdle = $false

function Add-Stage([string]$Name) {
    if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'F4S_TOTAL_DEADLINE' }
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

function New-LcSession([int]$HoldSeconds) {
    $lcSess = [ordered]@{ paired = $false; approved = $false; previewDrawing = $false; streamSeconds = $HoldSeconds; androidIdleAfter = $false }
    $report.sessions.Add($lcSess); $lcSess
}
function Wait-LcUntil([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $until = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'F4S_TOTAL_DEADLINE' }
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 200
    } while ($until.Elapsed.TotalSeconds -lt $Seconds)
    throw $Failure
}

# Uma conexão do Samsung com o desktop já aberto: broker de pareamento + instrumentação, aprovação
# "Só desta vez" por UIA e preview desenhando. $HoldSeconds = tempo extra que a instrumentação segura o stream.
# -Fast (ciclos repetidos do FT-4.08): clica "Só desta vez" pelo DOM (data-testid approval-once) e aceita
# 5 quadros desenhados; a aprovação por UIA já é coberta pelos demais cenários.
function Connect-Samsung($window, [int]$HoldSeconds, $lcSess, [switch]$Fast) {
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    if (!$state.PackagesInstalled -or $state.PreexistingProcess -or !$state.SafeToStart) { throw 'F4S_PACKAGES_NOT_IDLE' }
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
    Wait-LcUntil { [bool]$script:broker.RequestServed } 45 'F4S_PAIRING_BROKER_TIMEOUT'
    $script:broker.Dispose(); $script:broker = $null; $lcSess.paired = $true
    Add-Stage 'approve-one-time'
    Wait-LcUntil { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')") } 45 'F4S_APPROVAL_DIALOG_TIMEOUT'
    $button = $null; $uiaWait = [Diagnostics.Stopwatch]::StartNew()
    if ($Fast) {
        $clicked = Invoke-PreviewJS "(() => { const b = document.querySelector('[data-testid=approval-once]'); if (!b || b.disabled) return false; b.click(); return true; })()"
        if (!$clicked) { throw 'F4S_APPROVE_ONCE_NOT_FOUND' }
        $uiaWait = $null
    }
    # A árvore UIA do WebView2 expõe o botão depois do DOM: procurar por até 15 s.
    while ($uiaWait -and !$button -and $uiaWait.Elapsed.TotalSeconds -lt 15) {
        foreach ($label in 'Só desta vez', 'Just this time') {
            $button = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty, $label))
            if ($button) { break }
        }
        if (!$button) { Start-Sleep -Milliseconds 300 }
    }
    if (!$Fast) {
        if (!$button) { throw 'F4S_APPROVE_ONCE_NOT_FOUND' }
        $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
    $lcSess.approved = $true
    $minFrames = if ($Fast) { 5 } else { 30 }
    Wait-LcUntil { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") -ge $minFrames } 45 'F4S_PREVIEW_NOT_DRAWING'
    $script:ownedAppPid = Get-PackageProcessId 'com.localcamera.app'
    if (!$script:ownedAppPid -or $script:androidTest.HasExited) { throw 'F4S_STREAM_NOT_ACTIVE' }
    $lcSess.previewDrawing = $true
}

# Uma vida do desktop (encerrada à força pelo runtime ao fim de $Body). $Body recebe ($desktop, $window).
function Invoke-DesktopLife([scriptblock]$Body) {
    $verify = {
        param($desktop, $hwnd)
        $window = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$hwnd)
        if (!$window -or $window.Current.ProcessId -ne $desktop.Id) { throw 'F4S_WINDOW_OWNERSHIP_INVALID' }
        & $Body $desktop $window
    }
    try { Invoke-F3T11Runtime -Repo $Repo -Verify $verify | Out-Null }
    finally {
        if ($script:broker) { $script:broker.Dispose(); $script:broker = $null }
        $script:lastAndroidIdle = Stop-OwnedAndroid
    }
}

# Uma vida do desktop com uma conexão do Samsung; $WhileStreaming roda com o preview desenhando.
function Invoke-SamsungSession([int]$HoldSeconds, [scriptblock]$WhileStreaming) {
    $lcSess = New-LcSession $HoldSeconds
    try {
        Invoke-DesktopLife {
            param($desktop, $window)
            Connect-Samsung $window $HoldSeconds $lcSess
            Add-Stage 'streaming'
            if ($WhileStreaming) { & $WhileStreaming } else { Start-Sleep -Seconds $HoldSeconds }
        }
    } finally { $lcSess.androidIdleAfter = $script:lastAndroidIdle }
}
