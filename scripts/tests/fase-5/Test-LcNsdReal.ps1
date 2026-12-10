# Test-LcNsdReal.ps1 — F5-T08 IT-5.06: Discovery no NSD REAL do Samsung contra o
# desktop real anunciando (F5-T06) na mesma rede. O `pcId` é lido pela ponte de
# teste (CDP `get_connection_info` → só `pcId`; o token do QR NUNCA é lido) e
# passado ao androidTest `DiscoveryRealTest` (`-e pcId=<id>`), que faz 5 resoluções
# ≤ 3 s e loga os tempos. Evidência: docs/tests/evidence/fase-5/F5-T08/nsd-real.json
# (IPs mascarados, sem serial/token). Prazo total 540 s; watchdog real no gradle.
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [int]$DeadlineSeconds = 560,
    [int]$GradleTimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('F5T08-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion = @('IT-5.06'); task = 'F5-T08'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages = [System.Collections.Generic.List[string]]::new()
    checks = [ordered]@{}
    it506 = 'NOT_RUN'
    cleanup = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9241
Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T08\nsd-real.json'
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'

function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}
function Add-Stage([string]$Name) {
    if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'LC_TOTAL_DEADLINE' }
    $report.stages.Add("$Name@$([int]$clock.Elapsed.TotalSeconds)s"); Write-Host "STAGE $Name t=$([int]$clock.Elapsed.TotalSeconds)s"
}
function Wait-LcUntil([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $until = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'LC_TOTAL_DEADLINE' }
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 200
    } while ($until.Elapsed.TotalSeconds -lt $Seconds)
    throw $Failure
}
function Wait-Soft([scriptblock]$Condition, [int]$Seconds) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    while ($w.Elapsed.TotalSeconds -lt $Seconds) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 250 }
    return $false
}
# IPs mascarados (2 primeiros octetos) na evidência.
function Mask-Hosts([string]$Hosts) {
    if (-not $Hosts) { return $null }
    ($Hosts -split ',') | ForEach-Object { if ($_ -match '^(\d+\.\d+)\.\d+\.\d+$') { "$($matches[1]).x.x" } else { 'masked' } }
}
# Avaliação CDP com diagnóstico (mesmo padrão do F5-T04/F5-T06).
function Invoke-PageJs([string]$Expression, [string]$Step, [int]$Attempts = 4) {
    $last = $null
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            $ans = Invoke-PreviewCdp 'Runtime.evaluate' @{ expression = $Expression; awaitPromise = $true; returnByValue = $true }
            $ex = $ans.result.exceptionDetails
            if ($ex) { $last = "[$Step] exceptionDetails: $($ex.text) | $($ex.exception.description)" }
            else { return $ans.result.result.value }
        } catch { $last = "[$Step] $($_.Exception.Message)" }
        Start-Sleep -Milliseconds 500
    }
    throw $last
}
function Wait-PageJs([string]$Expression, [string]$Step, [int]$Seconds, [string]$Failure) {
    $script:WaitPageJsValue = $null
    Wait-LcUntil { try { $script:WaitPageJsValue = Invoke-PageJs $Expression $Step 1; [bool]$script:WaitPageJsValue } catch { $false } } $Seconds $Failure
    return $script:WaitPageJsValue
}
# Sobe o desktop release em perfil isolado (gate + owned-job). Reusa o F5-T06.
function Start-LcDesktop([string]$Tag, [string]$DataOverride) {
    $profileRoot = Join-Path $work "profile-$Tag"
    [void][IO.Directory]::CreateDirectory($profileRoot)
    $configPath = Join-Path $work "tauri-$Tag.json"
    (@{ app = @{ appDirectoriesOverride = $DataOverride } } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
    $launcherPath = Join-Path $work "launch-$Tag.ps1"
    @"
param([string]`$Gate,[string]`$Repo,[string]`$Config,[string]`$Log)
while (!(Test-Path -LiteralPath `$Gate)) { Start-Sleep -Milliseconds 25 }
Set-Location -LiteralPath `$Repo
& pnpm --filter desktop tauri dev --release --no-watch --config `$Config 2>&1 | Out-File -FilePath `$Log -Encoding utf8
exit `$LASTEXITCODE
"@ | Set-Content -LiteralPath $launcherPath -Encoding utf8
    if (!$script:Job) { $script:Job = [F3T10OwnedJob]::CreateKillOnClose() }
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command pwsh -ErrorAction Stop).Source; $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
    $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--remote-debugging-port=9241 --remote-debugging-address=127.0.0.1'
    $log = Join-Path $work "launcher-$Tag.log"
    foreach ($a in @('-NoProfile', '-File', $launcherPath, '-Gate', (Join-Path $work "gate-$Tag"), '-Repo', $Repo, '-Config', $configPath, '-Log', $log)) { [void]$psi.ArgumentList.Add($a) }
    $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi
    [void]$proc.Start()
    $null = $proc.StandardOutput.ReadToEndAsync()
    $null = $proc.StandardError.ReadToEndAsync()
    $script:Job.AssignProcess($proc)
    [IO.File]::WriteAllText((Join-Path $work "gate-$Tag"), 'go', [Text.UTF8Encoding]::new($false))
    try {
        Wait-LcUntil {
            if ($proc.HasExited) { throw "NSD_LAUNCHER_EXITED:$($proc.ExitCode)" }
            @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -gt 0
        } 180 'NSD_CDP_TIMEOUT'
    } catch {
        # Diagnóstico no timeout: estado de processo/portas + PRESERVA o log do launcher
        # (pnpm tauri) em local estável, pois o cleanup remove $work.
        $diagDir = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('nsd-diag-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        [void][IO.Directory]::CreateDirectory($diagDir)
        $script:DiagInfo = [ordered]@{
            error           = $_.Exception.Message
            launcherExited  = $proc.HasExited
            launcherExitCode = $(if ($proc.HasExited) { $proc.ExitCode } else { $null })
            desktopProcess  = [bool](Get-Process desktop -ErrorAction SilentlyContinue)
            port1420Vite    = @(Get-NetTCPConnection -State Listen -LocalPort 1420 -ErrorAction SilentlyContinue).Count
            port48650Server = @(Get-NetTCPConnection -State Listen -LocalPort 48650 -ErrorAction SilentlyContinue).Count
            port9241Cdp     = @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count
        }
        if (Test-Path -LiteralPath $log) { Copy-Item -LiteralPath $log -Destination (Join-Path $diagDir 'launcher.log') -Force -ErrorAction SilentlyContinue }
        Write-Host "DIAG $diagDir : $($script:DiagInfo | ConvertTo-Json -Compress)"
        throw
    }
}
function Stop-LcDesktop {
    $jobOk = $false
    if ($script:Job) { $jobOk = $script:Job.TerminateAndWait(20000); $script:Job.Dispose(); $script:Job = $null }
    $portFree = [bool](Wait-Soft {
        @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -eq 0 -and
        @(Get-NetTCPConnection -State Listen -LocalPort 1420 -ErrorAction SilentlyContinue).Count -eq 0 -and
        !(Get-Process desktop -ErrorAction SilentlyContinue)
    } 25)
    return ($jobOk -and $portFree)
}
# Roda o gradle com watchdog REAL (WaitForExit + taskkill /T na árvore no prazo).
function Invoke-GradleNsd([string]$PcId, [int]$TimeoutSeconds) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $env:ComSpec
    $psi.Arguments = '/c gradlew.bat :app:connectedDebugAndroidTest --console=plain ' +
        '-Pandroid.testInstrumentationRunnerArguments.class=com.localcamera.app.net.discovery.DiscoveryRealTest ' +
        "-Pandroid.testInstrumentationRunnerArguments.pcId=$PcId"
    $psi.WorkingDirectory = Join-Path $Repo 'mobile\android'
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi
    [void]$proc.Start()
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    $finished = $proc.WaitForExit($TimeoutSeconds * 1000)
    if (-not $finished) {
        & taskkill /T /F /PID $proc.Id 2>&1 | Out-Null
        throw 'NSD_GRADLE_TIMEOUT'
    }
    $proc.WaitForExit()
    return [pscustomobject]@{ ExitCode = $proc.ExitCode; Out = $outTask.Result; Err = $errTask.Result }
}

$exitCode = 0
$script:Job = $null
$script:DiagInfo = $null
$serial = $null
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'NSD_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'NSD_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "NSD_PORT_BUSY:$p" } }
    # Dispositivo: exatamente um `device` (sem ambiguidade); serial só em memória.
    $devLines = @((& adb devices 2>&1) | Select-String "`tdevice$")
    if ($devLines.Count -ne 1) { throw "NSD_DEVICE_AMBIGUOUS:$($devLines.Count)" }
    $serial = ($devLines[0].Line -split "`t")[0]
    $wake = ((& adb -s $serial shell dumpsys power 2>&1) | Select-String 'mWakefulness=')
    if ($wake -notmatch 'Awake') { throw 'NSD_PHONE_NOT_AWAKE' }
    # Mesma /24 desktop↔celular (diagnóstico; multicast não atravessa sub-redes).
    $desktopIp = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceAlias -notmatch 'Loopback|vEthernet|Tailscale|WSL|Default Switch' -and $_.PrefixOrigin -ne 'WellKnown' } |
        Select-Object -First 1).IPAddress
    $phoneIpLine = ((& adb -s $serial shell ip -4 addr show wlan0 2>&1) | Select-String 'inet (\d+\.\d+\.\d+)\.\d+')
    $phoneIp = if ($phoneIpLine) { $phoneIpLine.Matches[0].Groups[1].Value } else { $null }
    $sameSubnet = ($desktopIp -and $phoneIp -and ($desktopIp.Substring(0, $desktopIp.LastIndexOf('.')) -eq $phoneIp))
    $checks.preflight = [ordered]@{ desktopIpMasked = (Mask-Hosts $desktopIp); phoneIpMasked = (Mask-Hosts $phoneIp); sameSubnet = [bool]$sameSubnet }
    if (-not $sameSubnet) { Write-Host "AVISO: desktop/phone em sub-redes diferentes ($($checks.preflight.desktopIpMasked) vs $($checks.preflight.phoneIpMasked)) — multicast pode não chegar" }
    [void][IO.Directory]::CreateDirectory($work)

    Add-Stage 'desktop'
    $dataDir = Join-Path $work 'profile-nsd\app-data'
    [void][IO.Directory]::CreateDirectory($dataDir)
    Start-LcDesktop 'nsd' $dataDir
    # Readiness: rodapé "Visível na rede" = anúncio mDNS ativo.
    $checks.footerDiscoveryOn = Wait-PageJs "(() => { const t = (document.querySelector('[data-kind=discovery]')?.textContent || '').trim(); return /Visível na rede|Visible on the network/.test(t) ? t : null; })()" 'footerOn' 60 'NSD_FOOTER_ON_TIMEOUT'
    # Ponte de teste: só `pcId` (não segredo; vai no TXT público). Token NUNCA lido.
    $pcId = Invoke-PageJs "window.__TAURI_INTERNALS__.invoke('get_connection_info').then(r => r.pcId)" 'pcId' 4
    if (-not $pcId) { throw 'NSD_NO_PCID' }
    $checks.pcIdShort = $pcId.Substring(0, [Math]::Min(8, $pcId.Length))

    Add-Stage 'nsd-test'
    & adb -s $serial logcat -c 2>&1 | Out-Null
    $gradle = Invoke-GradleNsd $pcId $GradleTimeoutSeconds
    $checks.gradleExitCode = $gradle.ExitCode
    $gradleOk = ($gradle.ExitCode -eq 0)
    # Tempos do logcat (evidência); IP já mascarado pelo próprio teste.
    $logcat = ((& adb -s $serial logcat -d -s DiscoveryRealTest 2>&1) | Out-String)
    $resultLine = ($logcat -split "`r?`n" | Select-String 'IT-5.06 RESULT' | Select-Object -Last 1)
    $times = $null; $worst = $null
    if ($resultLine -and $resultLine.Line -match 'times=\[([^\]]*)\]\s+worst=(\d+)ms') {
        $times = @($matches[1] -split ',' | ForEach-Object { [int]$_.Trim() })
        $worst = [int]$matches[2]
    }
    $checks.it506 = [ordered]@{
        gradleOk = $gradleOk; timesMs = $times; worstMs = $worst
        reps = if ($times) { $times.Count } else { 0 }
    }
    if ($gradleOk -and $worst -ne $null -and $worst -le 3000 -and $times.Count -eq 5) {
        $report.it506 = 'PASS'
    } elseif ($gradleOk) {
        $report.it506 = 'PASS_NO_TIMES'  # gradle ok mas não parsei os tempos
    } else {
        $report.it506 = 'FAIL'
        # Guarda as últimas linhas do gradle para diagnóstico (sem serial/token).
        $checks.gradleTail = @(($gradle.Out -split "`r?`n") | Select-Object -Last 15)
    }
} catch {
    $report.error = $_.Exception.Message
    if ($script:DiagInfo) { $report.diag = $script:DiagInfo }
    $exitCode = if ($_.Exception.Message -in @('LC_TOTAL_DEADLINE', 'NSD_GRADLE_TIMEOUT', 'NSD_CDP_TIMEOUT')) { 2 } else { 1 }
} finally {
    $cleanup = [ordered]@{}
    try { if ($script:Job) { $cleanup.jobTerminated = $script:Job.TerminateAndWait(20000); $script:Job.Dispose(); $script:Job = $null } } catch { $cleanup.jobError = $_.Exception.Message }
    try { $cleanup.desktopStopped = [bool](Wait-Soft { !(Get-Process desktop -ErrorAction SilentlyContinue) } 20) } catch { $cleanup.desktopCheckError = $_.Exception.Message }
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
    if ($report.it506 -ne 'PASS') { $exitCode = if ($exitCode -eq 0) { 1 } else { $exitCode } }
    foreach ($name in @('desktopStopped', 'profileRemoved')) { if ($cleanup.Contains($name) -and !$cleanup[$name]) { $exitCode = 1 } }
    if ($exitCode -eq 0 -and -not $report.Contains('error')) { $report.verdict = 'PASS' }
    elseif ($exitCode -eq 2) { $report.verdict = 'INCOMPLETE' }
    else { $report.verdict = 'FAIL' }
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 10)
}
exit $exitCode