# Test-LcUsbConnect.ps1 — F5-T03: AT-5.04, AT-5.01 e PT-5.01 no Samsung real.
# AT-5.04 primeiro (perfil novo => Samsung não pareado com este pcId => diálogo
# normal), depois AT-5.01 (janela USB => auto-aprova => vídeo, sem diálogo) e
# PT-5.01 (10 tentativas clique→vídeo; "desconectar entre tentativas" =
# force-stop + reverse --remove). O botão "Conectar" é F5-T04; aqui `adb_connect`
# é invocado via CDP, como o cartão permite. Prazo total 480 s + watchdog externo.
param([string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')), [int]$DeadlineSeconds = 480)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('AT503-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion   = @('AT-5.04', 'AT-5.01', 'PT-5.01')
    task        = 'F5-T03'
    startedUtc  = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages      = [System.Collections.Generic.List[string]]::new()
    checks      = [ordered]@{}
    at504       = [ordered]@{ result = 'NOT_RUN' }
    at501       = [ordered]@{ result = 'NOT_RUN' }
    pt501       = [ordered]@{ result = 'NOT_RUN' }
    cleanup     = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9239
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1')
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T03\usb-connect.json'
function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
}
function Get-Frames { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") }
function Get-DialogOpen { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')") }
function Wait-Soft([scriptblock]$Condition, [int]$Seconds) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    while ($w.Elapsed.TotalSeconds -lt $Seconds) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 200 }
    return $false
}
function Mask([string]$Text) { if ($token -and $Text) { $Text -replace [regex]::Escape($token), 'TOKEN' } else { $Text } }
# Conexões TCP estabelecidas no servidor vindas do loopback (adbd do reverse).
function Get-ServerConn { @(Get-NetTCPConnection -State Established -LocalPort $port -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -in @('127.0.0.1', '::1') }).Count }
function Fire-Connect([string]$Short) {
    # Fire-and-forget: `adb_connect` leva segundos e o CDP tem prazo de 8 s.
    Invoke-PreviewJS "(() => { window.__lcConnectError = null; window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$Short' }).catch(e => { window.__lcConnectError = String((e && e.message) || e); }); return true; })()" | Out-Null
}
function Get-ConnectError { Invoke-PreviewJS "window.__lcConnectError" }
function Invoke-PhoneAdb([string[]]$Arguments, [int]$TimeoutSeconds = 8) {
    Invoke-Lt302AdbPrivate -Arguments (@('-s', $phone.Serial) + $Arguments) -TimeoutSeconds $TimeoutSeconds
}
function Set-Reverse([int]$Port) { [void](Invoke-PhoneAdb @('reverse', "tcp:$Port", "tcp:$Port") 10) }
function Remove-Reverse([int]$Port) { try { [void](Invoke-PhoneAdb @('reverse', '--remove', "tcp:$Port")) } catch { } }
function Test-Reverse([int]$Port) {
    $list = Invoke-PhoneAdb @('reverse', '--list')
    @($list -split "`n" | Where-Object { $_ -match [regex]::Escape("tcp:$Port") }).Count -gt 0
}
function Stop-PhoneApp {
    if (Get-PackageProcessId 'com.localcamera.app') { [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app')) }
    [void](Wait-Soft { -not (Get-PackageProcessId 'com.localcamera.app') } 6)
    return -not (Get-PackageProcessId 'com.localcamera.app')
}
$exitCode = 0
$job = $null
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
$port = $null
$token = $null
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'AT503_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'AT503_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9239) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "AT503_PORT_BUSY:$p" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $checks.samsungSelected = $true
    $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4)) # só os últimos 4
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    $checks.appInstalled = [bool]$state.PackagesInstalled
    $checks.appIdle = [bool](-not $state.PreexistingProcess -and $state.SafeToStart)
    if (!$state.PackagesInstalled) { throw 'AT503_APP_MISSING' }
    if ($state.PreexistingProcess) { throw 'AT503_APP_RUNNING' }
    [void][IO.Directory]::CreateDirectory($work)
    $marker = [IO.File]::Open((Join-Path $work '.owner'), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $marker.Dispose()
    $profileRoot = Join-Path $work 'profile'
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data')); [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $configPath = Join-Path $work 'tauri-config.json'
    (@{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
    $launcherPath = Join-Path $work 'launch.ps1'
    $launcherLog = Join-Path $work 'launcher.log'
    @"
param([string]`$Gate,[string]`$Repo,[string]`$Config,[string]`$Log)
while (!(Test-Path -LiteralPath `$Gate)) { Start-Sleep -Milliseconds 25 }
Set-Location -LiteralPath `$Repo
& pnpm --filter desktop tauri dev --release --no-watch --config `$Config 2>&1 |
    Out-File -FilePath `$Log -Encoding utf8
exit `$LASTEXITCODE
"@ | Set-Content -LiteralPath $launcherPath -Encoding utf8
    Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
    $job = [F3T10OwnedJob]::CreateKillOnClose()

    Add-Stage 'launch'
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $pwsh; $psi.WorkingDirectory = $Repo; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
    $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--remote-debugging-port=9239 --remote-debugging-address=127.0.0.1'
    foreach ($arg in @('-NoProfile', '-File', $launcherPath,
        '-Gate', (Join-Path $work 'gate'), '-Repo', $Repo, '-Config', $configPath, '-Log', $launcherLog)) {
        [void]$psi.ArgumentList.Add($arg)
    }
    $launcherProc = [Diagnostics.Process]::new(); $launcherProc.StartInfo = $psi
    [void]$launcherProc.Start()
    $null = $launcherProc.StandardOutput.ReadToEndAsync()
    $null = $launcherProc.StandardError.ReadToEndAsync()
    $job.AssignProcess($launcherProc)
    [IO.File]::WriteAllText((Join-Path $work 'gate'), 'go', [Text.UTF8Encoding]::new($false))
    Wait-LcUntil {
        if ($launcherProc.HasExited) { throw "AT503_LAUNCHER_EXITED:$($launcherProc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9239 -ErrorAction SilentlyContinue | Where-Object LocalAddress -in @('127.0.0.1', '::1')).Count -gt 0
    } 150 'AT503_CDP_TIMEOUT'
    $desktop = Get-Process desktop -ErrorAction Stop | Where-Object { $_.Path -eq $desktopExe } | Select-Object -First 1
    if (!$desktop) { throw 'AT503_DESKTOP_NOT_FOUND' }
    Wait-LcUntil {
        $snap = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('adb_devices')"
        @( @($snap.devices) | Where-Object { $_.serialShort -eq $checks.serialShort -and $_.state -eq 'device' } ).Count -gt 0
    } 60 'AT503_TRACKER_NOT_READY'
    $power = Invoke-PhoneAdb @('shell', 'dumpsys', 'power') 10
    $checks.wakefulness = if ($power -match 'mWakefulness=(\w+)') { $Matches[1] } else { 'unknown' }
    $info = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $port = [int]$info.effectivePort
    $uri = [string]$info.qrcodeUri
    # URI USB = mesma URI do QR com hosts=127.0.0.1 (protocolo §5: nada de mDNS por USB).
    $usbUri = $uri -replace 'hosts=[^&]*', 'hosts=127.0.0.1'
    $token = [regex]::Match($uri, 'token=([0-9a-f]+)').Groups[1].Value
    $checks.port = $port
    $checks.tokenMasked = ($token.Substring(0, [Math]::Min(4, $token.Length)) + '••••')
    $checks.uriHostsLoopback = $usbUri.Contains('hosts=127.0.0.1')

    Add-Stage 'at504'
    try {
        if (Get-DialogOpen) { throw 'AT503_DIALOG_BEFORE' }
        Set-Reverse $port
        $checks.at504ReverseListed = Test-Reverse $port
        [void](Invoke-PhoneAdb @('logcat', '-c') 8)
        [void](Invoke-PhoneAdb @('shell', 'am', 'start', '-a', 'android.intent.action.VIEW', '-d', "'$usbUri'", 'com.localcamera.app') 15)
        $checks.at504AppStarted = Wait-Soft { Get-PackageProcessId 'com.localcamera.app' } 10
        # Amostra as conexões do servidor durante a espera: sem HELLO o servidor
        # fecha aos 5 s (hello_timeout); com HELLO pendura até 30 s (approval).
        $timeline = [System.Collections.Generic.List[string]]::new()
        $dialogSeen = $false
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while ($wait.Elapsed.TotalSeconds -lt 45 -and !$dialogSeen) {
            $c = Get-ServerConn
            if ($c -gt 0) { $timeline.Add("$([int]$wait.Elapsed.TotalSeconds):$c") }
            $dialogSeen = Get-DialogOpen
            if (!$dialogSeen) { Start-Sleep -Milliseconds 500 }
        }
        $checks.at504ConnTimeline = (@($timeline | Select-Object -First 12) -join ' ')
        if (!$dialogSeen) {
            # Diagnóstico dirigido: o que o aparelho fez com a URI? (token mascarado)
            $appPid = Get-PackageProcessId 'com.localcamera.app'
            if ($appPid) {
                $log = Invoke-PhoneAdb @('logcat', '-d', '--pid', [string]$appPid, '-t', '300') 10
                $tail = @($log -split "`n" | Where-Object { $_ -match 'StreamSession|LocalCameraPlugin|WifiNetwork|StreamingService' } | Select-Object -Last 12)
                $checks.at504LogcatTail = Mask($tail -join "`n")
            }
            throw 'AT503_NO_DIALOG'
        }
        $checks.at504DialogSeen = $true
        $clicked = Invoke-PreviewJS "(() => { const b = document.querySelector('[data-testid=approval-reject]'); if (!b || b.disabled) return false; b.click(); return true; })()"
        $checks.at504RejectClicked = [bool]$clicked
        Wait-LcUntil { -not (Get-DialogOpen) } 8 'AT503_DIALOG_STUCK'
        $checks.at504DialogClosed = $true
        $report.at504.result = if ($checks.at504RejectClicked) { 'PASS' } else { 'FAIL' }
    } catch {
        $report.at504.result = 'FAIL'
        $checks.at504Reason = $_.Exception.Message
    } finally {
        [void](Stop-PhoneApp); Remove-Reverse $port
    }

    Add-Stage 'at501'
    try {
        $framesAt0 = Get-Frames
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Fire-Connect $checks.serialShort
        Wait-LcUntil { $f = Get-Frames; ($f -gt $framesAt0) -or ($f -ge 1 -and $f -lt $framesAt0) } 45 'AT501_NO_PREVIEW'
        $sw.Stop()
        $checks.at501FirstFrameMs = [int]$sw.Elapsed.TotalMilliseconds
        $checks.at501ConnectError = Get-ConnectError
        if ($checks.at501ConnectError) { throw "adb_connect: $($checks.at501ConnectError)" }
        $checks.at501NoDialog = -not (Get-DialogOpen)
        $checks.at501ReverseCreated = Test-Reverse $port
        $report.at501.result = if ($checks.at501NoDialog -and $checks.at501ReverseCreated) { 'PASS' } else { 'FAIL' }
    } catch {
        $report.at501.result = 'FAIL'
        $checks.at501Reason = $_.Exception.Message
    } finally {
        [void](Stop-PhoneApp); Remove-Reverse $port
    }

    Add-Stage 'pt501'
    $attempts = @()
    for ($i = 1; $i -le 10; $i++) {
        if ($clock.Elapsed.TotalSeconds -ge ($script:LcDeadlineSeconds - 90)) { $checks.pt501TruncatedAt = $i; break }
        $framesAt0 = Get-Frames
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Fire-Connect $checks.serialShort
        $firstMs = $null
        $poll = [Diagnostics.Stopwatch]::StartNew()
        while ($poll.Elapsed.TotalSeconds -lt 15) {
            $f = Get-Frames
            if (($f -gt $framesAt0) -or ($f -ge 1 -and $f -lt $framesAt0)) { $firstMs = [int]$sw.Elapsed.TotalMilliseconds; break }
            Start-Sleep -Milliseconds 200
        }
        $sw.Stop()
        $attempts += [pscustomobject]@{ n = $i; firstFrameMs = $firstMs; error = (Get-ConnectError) }
        Write-Evidence # JSON incremental (prazo total do harness)
        [void](Stop-PhoneApp) # "desconectar entre tentativas"
        Remove-Reverse $port
        Start-Sleep -Seconds 1
    }
    $ms = @($attempts | Where-Object { $null -ne $_.firstFrameMs } | ForEach-Object { $_.firstFrameMs } | Sort-Object)
    $checks.pt501Attempts = $attempts
    $checks.pt501Completed = $ms.Count
    if ($ms.Count -gt 0) {
        $mid = [int][math]::Floor(($ms.Count - 1) / 2)
        $checks.pt501MedianMs = [int](($ms[$mid] + $ms[$ms.Count - 1 - $mid]) / 2)
        $checks.pt501MaxMs = [int]$ms[-1]
        $checks.pt501MedianWithin3s = ($checks.pt501MedianMs -le 3000)
    }
    $report.pt501.result = if ($ms.Count -ge 8) { 'MEASURED' } else { 'FAIL' }
    Write-Evidence
} catch {
    $report.error = $_.Exception.Message
    if ($launcherLog -and (Test-Path -LiteralPath $launcherLog)) {
        $report.launcherLogTail = Mask((@(Get-Content -LiteralPath $launcherLog -Tail 15) -join "`n"))
    }
    $exitCode = 1
} finally {
    $cleanup = [ordered]@{}
    try {
        if ($phone) {
            $cleanup.phoneAppIdle = Stop-PhoneApp
            Remove-Reverse $port
            $list = try { Invoke-PhoneAdb @('reverse', '--list') } catch { '' }
            $cleanup.reverseRemoved = @($list -split "`n" | Where-Object { $_ -match [regex]::Escape("tcp:$port") }).Count -eq 0
        }
    } catch { $cleanup.phoneError = $_.Exception.Message }
    try {
        if ($job) {
            $cleanup.jobTerminated = $job.TerminateAndWait(20000)
            $job.Dispose(); $job = $null
        }
    } catch { $cleanup.jobError = $_.Exception.Message }
    try {
        $stopped = $false
        for ($i = 0; $i -lt 40 -and !$stopped; $i++) { $stopped = !(Get-Process desktop -ErrorAction SilentlyContinue); if (!$stopped) { Start-Sleep -Milliseconds 500 } }
        $cleanup.desktopStopped = $stopped
        if ($desktop) {
            $cleanup.desktopAdbChildren = @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" | Where-Object { $_.ParentProcessId -eq $desktop.Id }).Count
        }
    } catch { $cleanup.desktopCheckError = $_.Exception.Message }
    # Token completo nunca pode estar nos logs/profile (grep; só a contagem sai).
    try {
        if ($token) {
            $hits = 0
            foreach ($f in @(Get-ChildItem -LiteralPath $work -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -in @('.log', '.txt', '.json') })) {
                if (Select-String -LiteralPath $f.FullName -Pattern $token -Quiet -ErrorAction SilentlyContinue) { $hits++ }
            }
            $cleanup.tokenLeaksInLogs = $hits
        }
    } catch { $cleanup.tokenGrepError = $_.Exception.Message }
    try {
        $removeClock = [Diagnostics.Stopwatch]::StartNew()
        do {
            try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop; break } catch {
                if (($_.Exception.HResult -band 0xffff) -notin @(32, 33) -or $removeClock.ElapsedMilliseconds -ge 10000) { throw }
                Start-Sleep -Milliseconds 250
            }
        } while ($removeClock.ElapsedMilliseconds -lt 10000)
        $cleanup.profileRemoved = !(Test-Path -LiteralPath $work)
    } catch { $cleanup.profileError = $_.Exception.Message }
    $report.cleanup = $cleanup
    foreach ($name in @($checks.Keys | Where-Object { $_ -ne 'pt501MedianWithin3s' })) {
        if ($checks[$name] -is [bool] -and !$checks[$name]) { $exitCode = 1 } # mediana fora da meta = desvio (exit 3)
    }
    if ($report.at504.result -eq 'FAIL' -or $report.at501.result -eq 'FAIL' -or $report.pt501.result -eq 'FAIL') { $exitCode = 1 }
    if ($cleanup.tokenLeaksInLogs) { $exitCode = 1 }
    if ($exitCode -eq 0 -and $checks.Contains('pt501MedianWithin3s') -and -not $checks.pt501MedianWithin3s) { $exitCode = 3 }
    $report.verdict = switch ($exitCode) { 0 { 'PASS' } 3 { 'PASS_PT501_DEVIATION' } default { 'FAIL' } }
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 8)
}
exit $exitCode
