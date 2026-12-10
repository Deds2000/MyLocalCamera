# Test-LcAdbTracker.ps1 — F5-T02: FT-5.01, FT-5.04 e PT-5.04 no Samsung real.
# Pré-condição: Samsung por USB (`Get-Lt302AndroidDevice -AdbTransport Usb`); FT-5.01 adia
# o kill-server se outro cliente (Android Studio/scrcpy/adb estranho) usar o servidor.
# Prazo total 360 s (cartão); o chamador deve usar watchdog externo (prazo > 360 s + cleanup).
param([string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')), [int]$DeadlineSeconds = 360)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$approvedTemp = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))
$work = Join-Path $approvedTemp ('AT502-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion = @('FT-5.01', 'FT-5.04', 'PT-5.04')
    task = 'F5-T02'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages = [System.Collections.Generic.List[string]]::new()
    sessions = [System.Collections.Generic.List[object]]::new()
    checks = [ordered]@{}
    ft501 = [ordered]@{ attempted = $false; result = 'NOT_RUN' }
    ft504 = [ordered]@{ result = 'NOT_RUN' }
    pt504 = [ordered]@{ result = 'NOT_RUN' }
    cleanup = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9238
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1')
$adbPath = (Get-Command 'adb.exe' -CommandType Application -ErrorAction Stop).Source
$checks.adbFound = $true
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T02\tracker.json'
function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
}
function Get-Snapshot { Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('adb_devices')" }
function Get-SerialShort { $s = $phone.Serial; $s.Substring([Math]::Max(0, $s.Length - 4)) }
function Test-HasSamsung { param($Snap) @( @($Snap.devices) | Where-Object { $_.serialShort -eq (Get-SerialShort) -and $_.state -eq 'device' } ).Count -gt 0 }
function Get-ForkServerPid {
    $srv = @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" | Where-Object { $_.CommandLine -match 'fork-server' })
    if ($srv.Count -gt 1) { throw 'mais de um fork-server adb' }
    if ($srv.Count -eq 1) { return [int]$srv[0].ProcessId }
    return $null
}
function Get-DesktopAdbChildren([int]$DesktopId) {
    @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" | Where-Object { $_.ParentProcessId -eq $DesktopId })
}
function Get-ForkServerStarted {
    $s = @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" | Where-Object { $_.CommandLine -match 'fork-server' }) | Select-Object -First 1
    if ($s) { $s.CreationDate.ToString('HH:mm:ss') } else { $null }
}

$exitCode = 0
$job = $null
$secondClient = $null
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
$trackChildPid = $null
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'AT502_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'AT502_DESKTOP_RUNNING' }
    foreach ($port in 1420, 48650, 9238) { if (Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue) { throw "AT502_PORT_BUSY:$port" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $checks.samsungSelected = $true
    $checks.serialShort = Get-SerialShort # só os últimos 4 (privacidade do cartão)
    [void][IO.Directory]::CreateDirectory($work)
    $marker = [IO.File]::Open((Join-Path $work '.owner'), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $marker.Dispose()
    $profileRoot = Join-Path $work 'profile'
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data')); [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $configPath = Join-Path $work 'tauri-config.json'
    (@{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } |
        ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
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
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--remote-debugging-port=9238 --remote-debugging-address=127.0.0.1'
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
        if ($launcherProc.HasExited) { throw "AT502_LAUNCHER_EXITED:$($launcherProc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9238 -ErrorAction SilentlyContinue | Where-Object LocalAddress -in @('127.0.0.1', '::1')).Count -gt 0
    } 150 'AT502_CDP_TIMEOUT'
    $desktop = Get-Process desktop -ErrorAction Stop |
        Where-Object { $_.Path -eq $desktopExe } | Select-Object -First 1
    if (!$desktop) { throw 'AT502_DESKTOP_NOT_FOUND' }
    # Tracker pronto: status tracking/polling e Samsung como device.
    Wait-LcUntil {
        $snap = Get-Snapshot
        (Test-HasSamsung $snap) -and $snap.status -in @('tracking', 'polling')
    } 60 'AT502_TRACKER_NOT_READY'
    $initial = Get-Snapshot
    $checks.initialStatus = $initial.status
    $children = Get-DesktopAdbChildren $desktop.Id
    $checks.initialAdbChildren = $children.Count
    $trackChildPid = if ($children.Count -ge 1) { [int]$children[0].ProcessId } else { $null }

    Add-Stage 'ft501'
    $otherClients = @(Get-Process studio64,scrcpy -ErrorAction SilentlyContinue)
    $strayAdb = @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" |
        Where-Object { $_.CommandLine -notmatch 'fork-server' -and [int]$_.ProcessId -ne $trackChildPid })
    if ($otherClients.Count -gt 0 -or $strayAdb.Count -gt 0) {
        $report.ft501.result = 'DEFERRED'
        $report.ft501.reason = "outro cliente usa o servidor ADB (studio/scrcpy=$($otherClients.Count), adb estranho=$($strayAdb.Count))"
        Write-Evidence
    } else {
        $report.ft501.attempted = $true
        $t0 = Get-Date
        & adb kill-server 2>&1 | Out-Null
        $detected = $false
        try {
            Wait-LcUntil { (Get-Snapshot).status -eq 'restarting_server' } 8 'AT502_FT501_NOT_DETECTED'
            $detected = $true
        } catch { $checks.ft501Detection = "not_observed:status=$((Get-Snapshot).status)" }
        if ($detected) { $checks.ft501DetectionMs = [int]((Get-Date) - $t0).TotalMilliseconds }
        # Recuperação real: o status só volta a `tracking` quando um bloco novo
        # chega do track-devices relançado (snapshot fresco, não o último conhecido).
        $recovered = $false
        try {
            Wait-LcUntil {
                $snap = Get-Snapshot
                (Test-HasSamsung $snap) -and $snap.status -eq 'tracking'
            } 10 'AT502_FT501_NOT_RECOVERED'
            $recovered = $true
        } catch { $checks.ft501Recovery = "not_observed:status=$((Get-Snapshot).status)" }
        $recoveryMs = [int]((Get-Date) - $t0).TotalMilliseconds
        $checks.ft501RecoveryMs = $recoveryMs
        $checks.ft501Within10s = ($recoveryMs -le 10000)
        $checks.ft501Detected = $detected
        $checks.ft501Recovered = $recovered
        $snapAfter = Get-Snapshot; $checks.ft501RestartCount = $snapAfter.restartCount; $checks.ft501LastOutcome = $snapAfter.lastOutcome
        # Relançamento comprovado: novo filho track-devices com PID diferente.
        $newChild = @(Get-DesktopAdbChildren $desktop.Id | Where-Object { [int]$_.ProcessId -ne $trackChildPid }) | Select-Object -First 1
        $checks.ft501NewChild = [bool]$newChild
        if ($newChild) { $trackChildPid = [int]$newChild.ProcessId }
        $report.ft501.result =
            if ($detected -and $recovered -and $checks.ft501Within10s -and $checks.ft501NewChild) { 'PASS' } else { 'FAIL' }
        Write-Evidence
    }

    Add-Stage 'ft504'
    # Estabiliza o servidor antes da linha de base (o FT-5.01 pode ter deixado o
    # servidor em relançamento): PID existente e igual em duas leituras a 2 s.
    $serverPidBefore = $null
    Wait-LcUntil {
        $pid1 = Get-ForkServerPid
        if ($null -eq $pid1) { return $false }
        Start-Sleep -Seconds 2
        $pid2 = Get-ForkServerPid
        ($null -ne $pid2) -and ($pid1 -eq $pid2)
    } 30 'AT502_FT504_SERVER_UNSTABLE'
    $serverPidBefore = Get-ForkServerPid
    # Segundo cliente simulando o Android Studio: start-server + devices em laço por 60 s.
    $loopScript = Join-Path $work 'second-client.ps1'
    @'
param()
$end = (Get-Date).AddSeconds(60)
adb start-server 2>&1 | Out-Null
while ((Get-Date) -lt $end) { adb devices 2>&1 | Out-Null; Start-Sleep -Milliseconds 500 }
'@ | Set-Content -LiteralPath $loopScript -Encoding utf8
    $secondClient = Start-Process pwsh -ArgumentList @('-NoProfile', '-File', $loopScript) -PassThru -WindowStyle Hidden
    $samples = @()
    $loopEnd = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $loopEnd) {
        $snap = Get-Snapshot
        $samples += [pscustomobject]@{ at = (Get-Date).ToString('HH:mm:ss'); hasSamsung = (Test-HasSamsung $snap); status = $snap.status; restartCount = $snap.restartCount; lastOutcome = $snap.lastOutcome; serverPid = (Get-ForkServerPid); serverStarted = (Get-ForkServerStarted); history = (@($snap.history | ForEach-Object { "$($_.atMs):$($_.code)" }) -join ' ') }
        Start-Sleep -Seconds 5
    }
    $secondClient | Stop-Process -Force -ErrorAction SilentlyContinue
    $serverPidAfter = Get-ForkServerPid
    $checks.ft504ServerPidBefore = $serverPidBefore
    $checks.ft504ServerPidAfter = $serverPidAfter
    $checks.ft504ServerPidStable = ($null -ne $serverPidBefore -and $serverPidBefore -eq $serverPidAfter)
    $checks.ft504ListConsistent = (@($samples | Where-Object { -not $_.hasSamsung }).Count -eq 0)
    $checks.ft504Samples = $samples.Count
    $checks.ft504SamplesDetail = $samples
    $report.ft504.result = if ($checks.ft504ServerPidStable -and $checks.ft504ListConsistent) { 'PASS' } else { 'FAIL' }
    Write-Evidence

    Add-Stage 'pt504'
    # CPU em repouso por 60 s: processo desktop + filho track-devices (amostras a cada 5 s).
    # O FT-5.01 pode ter reiniciado o track-devices: colher de novo desktop e filho.
    # Reexecução limitada (15 s): em backoff o filho pode não existir no instante exato.
    $desktop = Get-Process -Id $desktop.Id -ErrorAction Stop
    $childProc = $null
    $ptReadyClock = [Diagnostics.Stopwatch]::StartNew()
    while ($ptReadyClock.Elapsed.TotalSeconds -lt 15) {
        $childProc = @(Get-DesktopAdbChildren $desktop.Id) | Select-Object -First 1
        if ($childProc) { break }
        Start-Sleep -Milliseconds 500
    }
    if (!$childProc) { throw "AT502_PT504_NO_TRACK_CHILD:status=$((Get-Snapshot).status)" }
    $trackChildPid = [int]$childProc.ProcessId
    $checks.pt504StatusAtStart = (Get-Snapshot).status
    $checks.pt504ChildCommandLine = $childProc.CommandLine
    $childNow = Get-Process -Id $trackChildPid -ErrorAction SilentlyContinue
    $prevDesktop = $desktop.TotalProcessorTime.TotalSeconds
    $prevChild = if ($childNow) { $childNow.TotalProcessorTime.TotalSeconds } else { 0.0 }
    $dPcts = [System.Collections.Generic.List[double]]::new()
    $cPcts = [System.Collections.Generic.List[double]]::new()
    $ptEnd = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $ptEnd) {
        Start-Sleep -Seconds 5
        $nowDesktop = Get-Process -Id $desktop.Id -ErrorAction SilentlyContinue
        if (!$nowDesktop) { break }
        $d = $nowDesktop.TotalProcessorTime.TotalSeconds
        $dPcts.Add((($d - $prevDesktop) / 5) * 100)
        $prevDesktop = $d
        $nowChild = Get-Process -Id $trackChildPid -ErrorAction SilentlyContinue
        if ($nowChild) {
            $c = $nowChild.TotalProcessorTime.TotalSeconds
            $cPcts.Add((($c - $prevChild) / 5) * 100)
            $prevChild = $c
        } else { $cPcts.Add(0.0) }
    }
    if ($dPcts.Count -lt 6) { throw "AT502_PT504_TOO_FEW_SAMPLES:$($dPcts.Count)" }
    $checks.pt504DesktopAvgPct = [math]::Round(($dPcts | Measure-Object -Average).Average, 3)
    $checks.pt504DesktopPeakPct = [math]::Round(($dPcts | Measure-Object -Maximum).Maximum, 3)
    $checks.pt504TrackChildAvgPct = [math]::Round(($cPcts | Measure-Object -Average).Average, 3)
    $checks.pt504TrackChildPeakPct = [math]::Round(($cPcts | Measure-Object -Maximum).Maximum, 3)
    $checks.pt504Samples = $dPcts.Count
    $report.pt504.result = 'MEASURED'
    Write-Evidence
} catch {
    $report.error = $_.Exception.Message
    if ($launcherLog -and (Test-Path -LiteralPath $launcherLog)) {
        $report.launcherLogTail = (@(Get-Content -LiteralPath $launcherLog -Tail 15) -join "`n")
    }
    $exitCode = 1
} finally {
    # Cleanup isolado por etapa (lição do F5-T01): uma falha não pula as demais.
    $cleanup = [ordered]@{}
    try {
        if ($secondClient) { $secondClient | Stop-Process -Force -ErrorAction SilentlyContinue }
    } catch { $cleanup.secondClientError = $_.Exception.Message }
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
        if ($trackChildPid) {
            # FT-5.01: nenhum processo adb órfão do app (o filho track-devices morreu).
            $cleanup.trackChildGone = ($null -eq (Get-Process -Id $trackChildPid -ErrorAction SilentlyContinue))
        }
    } catch { $cleanup.desktopCheckError = $_.Exception.Message }
    try {
        $removed = $false
        $removeClock = [Diagnostics.Stopwatch]::StartNew()
        do {
            try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop; $removed = !(Test-Path -LiteralPath $work) } catch {
                $hresult = $_.Exception.HResult -band 0xffff
                if ($hresult -notin @(32, 33) -or $removeClock.ElapsedMilliseconds -ge 10000) { throw }
                Start-Sleep -Milliseconds 250
            }
        } while (!$removed -and $removeClock.ElapsedMilliseconds -lt 10000)
        $cleanup.profileRemoved = $removed
    } catch { $cleanup.profileError = $_.Exception.Message }
    $report.cleanup = $cleanup
    # Veredito: 0 PASS, 1 FAIL, 3 PASS parcial (FT-5.01 adiado).
    foreach ($name in @($checks.Keys)) {
        if ($checks[$name] -is [bool] -and !$checks[$name]) { $exitCode = 1 }
    }
    if ($report.ft501.result -eq 'FAIL' -or $report.ft504.result -eq 'FAIL') { $exitCode = 1 }
    if ($report.ft501.result -eq 'DEFERRED' -and $exitCode -eq 0) { $exitCode = 3 }
    $report.verdict = switch ($exitCode) { 0 { 'PASS' } 3 { 'PASS_FT501_DEFERRED' } default { 'FAIL' } }
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 8)
}
exit $exitCode
