# Test-LcAdbMissing.ps1 — AT-5.09 (F5-T01): sem adb o app explica e segue por Wi-Fi.
# Desktop real em perfil isolado com PATH sem adb e sem config; depois o harness
# aponta o caminho em Ajustes e o rodapé passa a "ADB v…". Prazo total 5 min
# (cartão); o chamador deve usar watchdog externo (prazo > 300 s + cleanup).
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [int]$DeadlineSeconds = 300
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$approvedTemp = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))
$work = Join-Path $approvedTemp ('AT509-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion = 'AT-5.09'
    task = 'F5-T01'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages = [System.Collections.Generic.List[string]]::new()
    sessions = [System.Collections.Generic.List[object]]::new()
    checks = [ordered]@{}
    wifi = [ordered]@{ attempted = $false; result = 'NOT_RUN' }
    cleanup = $null
}
$checks = $report.checks

# Helpers reutilizados: CDP do preview, seleção do Samsung, broker e instrumentação.
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9237
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1')
$adbPath = (Get-Command 'adb.exe' -CommandType Application -ErrorAction Stop).Source
$adbDir = (Split-Path -Parent $adbPath).TrimEnd('\')
$strippedPath = (($env:PATH -split ';') |
    Where-Object { $_ -and ($_.TrimEnd('\') -ine $adbDir) }) -join ';'
$checks.adbStrippedFromPath = !(($strippedPath -split ';') |
    Where-Object { $_.TrimEnd('\') -ieq $adbDir })

function Invoke-PreviewMouse([double]$X, [double]$Y) {
    Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{ type = 'mousePressed'; x = $X; y = $Y; button = 'left'; clickCount = 1 } | Out-Null
    Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{ type = 'mouseReleased'; x = $X; y = $Y; button = 'left'; clickCount = 1 } | Out-Null
}

$exitCode = 0
$job = $null
try {
    Add-Stage 'preflight'
    $desktopExe = Join-Path $Repo 'target\release\desktop.exe'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'AT509_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'AT509_DESKTOP_RUNNING' }
    foreach ($port in 1420, 48650, 9237) {
        if (Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue) {
            throw "AT509_PORT_BUSY:$port"
        }
    }
    [void][IO.Directory]::CreateDirectory($work)
    $marker = [IO.File]::Open((Join-Path $work '.owner'), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $marker.Dispose()
    $profileRoot = Join-Path $work 'profile'
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data'))
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $configPath = Join-Path $work 'tauri-config.json'
    $configJson = @{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText($configPath, $configJson, [Text.UTF8Encoding]::new($false))
    $launcherPath = Join-Path $work 'launch.ps1'
    $launcherLog = Join-Path $work 'launcher.log'
    $launcher = @"
param([string]`$Gate,[string]`$Repo,[string]`$Config,[string]`$Log)
while (!(Test-Path -LiteralPath `$Gate)) { Start-Sleep -Milliseconds 25 }
Set-Location -LiteralPath `$Repo
& pnpm --filter desktop tauri dev --release --no-watch --config `$Config 2>&1 |
    Out-File -FilePath `$Log -Encoding utf8
exit `$LASTEXITCODE
"@
    [IO.File]::WriteAllText($launcherPath, $launcher, [Text.UTF8Encoding]::new($false))
    Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
    $job = [F3T10OwnedJob]::CreateKillOnClose()
    $gate = Join-Path $work 'gate'
    # Mesmo padrao do F3T11: ProcessStartInfo com ArgumentList (sem problema de citacao)
    # e ambiente do launcher com o PATH sem o diretorio do adb.
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $pwsh; $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.Environment['PATH'] = $strippedPath
    # ANDROID_HOME/SDK_ROOT tambem nao podem entregar o adb: o locate as consulta
    # depois do PATH (F5-T01). Sem elas, o cenario e "adb ausente" de verdade.
    $psi.Environment.Remove('ANDROID_HOME')
    $psi.Environment.Remove('ANDROID_SDK_ROOT')
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
    $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] =
        '--remote-debugging-port=9237 --remote-debugging-address=127.0.0.1'
    foreach ($arg in @('-NoProfile', '-File', $launcherPath,
        '-Gate', $gate, '-Repo', $Repo, '-Config', $configPath, '-Log', $launcherLog)) {
        [void]$psi.ArgumentList.Add($arg)
    }
    $launcherProc = [Diagnostics.Process]::new(); $launcherProc.StartInfo = $psi
    [void]$launcherProc.Start()
    $null = $launcherProc.StandardOutput.ReadToEndAsync()
    $null = $launcherProc.StandardError.ReadToEndAsync()
    $job.AssignProcess($launcherProc)
    [IO.File]::WriteAllText($gate, 'go', [Text.UTF8Encoding]::new($false))

    Add-Stage 'launch'
    Wait-LcUntil {
        if ($launcherProc.HasExited) { throw "AT509_LAUNCHER_EXITED:$($launcherProc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9237 -ErrorAction SilentlyContinue |
            Where-Object LocalAddress -in @('127.0.0.1', '::1')).Count -gt 0
    } 180 'AT509_CDP_TIMEOUT'

    Add-Stage 'check-absent'
    $footerExpr = "document.querySelector('[data-kind=adb]')?.textContent?.trim() ?? ''"
    Start-Sleep -Seconds 5
    $checks.footerAfterInit = Invoke-PreviewJS $footerExpr
    Wait-LcUntil { (Invoke-PreviewJS $footerExpr) -in @('ADB ausente', 'ADB missing') } 60 'AT509_FOOTER_ABSENT_TIMEOUT'
    $checks.footerAbsent = $true
    $checks.footerText = Invoke-PreviewJS $footerExpr
    $card = Invoke-PreviewJS "document.querySelector('[data-testid=adb-missing-card]')?.textContent ?? ''"
    $checks.missingCardExplains = ($card -match 'platform-tools')
    $downloadExpr = "Array.from(document.querySelectorAll('button')).some((b) => /Baixar platform-tools|Download platform-tools/i.test(b.textContent))"
    $checks.noDownloadButton = -not (Invoke-PreviewJS $downloadExpr)
    $checks.qrVisible = [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=qr-card] svg')")
    $info = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $checks.serverListening = ([int]$info.effectivePort) -gt 0

    Add-Stage 'wifi'
    $report.wifi.attempted = $true
    try {
        $phone = Get-Lt302AndroidDevice -AdbTransport Usb
        $lcSess = New-LcSession 5
        Connect-Samsung $null 5 $lcSess -Fast
        $report.wifi.result = 'PASS'
    } catch {
        $report.wifi.result = 'BLOCKED'
        $report.wifi.reason = $_.Exception.Message
    }

    Add-Stage 'configure-adb'
    $tab = Invoke-PreviewJS "(() => { const el = document.querySelector('[data-testid=tab-settings]'); if (!el) return null; const r = el.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()"
    if (!$tab) { throw 'AT509_SETTINGS_TAB_MISSING' }
    $inputExpr = "!!document.querySelector('[data-testid=adb-path-input]')"
    Invoke-PreviewMouse ([double]$tab[0]) ([double]$tab[1])
    # O conteudo da aba monta depois da animacao de saida (AnimatePresence mode=wait).
    try {
        Wait-LcUntil { [bool](Invoke-PreviewJS $inputExpr) } 20 'AT509_ADB_INPUT_TIMEOUT'
    } catch {
        Invoke-PreviewMouse ([double]$tab[0]) ([double]$tab[1])
        Wait-LcUntil { [bool](Invoke-PreviewJS $inputExpr) } 15 'AT509_ADB_INPUT_TIMEOUT'
    }
    $typed = Invoke-PreviewJS "(() => {
        const input = document.querySelector('[data-testid=adb-path-input]');
        if (!input) return 'NO_INPUT';
        const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
        setter.call(input, $( $adbPath | ConvertTo-Json ));
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
        return 'OK';
    })()"
    $checks.inputAccepted = ($typed -eq 'OK')
    Wait-LcUntil { (Invoke-PreviewJS $footerExpr) -match '^ADB v' } 30 'AT509_FOOTER_VERSION_TIMEOUT'
    $checks.footerVersion = Invoke-PreviewJS $footerExpr
    # Fonte e estado ao vivo do backend apos configurar (evidencia pedida pelo cartao).
    $liveStatus = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('adb_status')"
    $checks.adbStateAfterConfig = $liveStatus.state
    $checks.adbSourceAfterConfig = $liveStatus.source
    $checks.usbListShowsSamsung = 'deferred to F5-T02/F5-T04 (no tracker yet)'
} catch {
    $report.error = $_.Exception.Message
    if ($launcherLog -and (Test-Path -LiteralPath $launcherLog)) {
        $report.launcherLogTail = (@(Get-Content -LiteralPath $launcherLog -Tail 15) -join "`n")
    }
    $exitCode = 1
} finally {
    # Cada etapa de cleanup isolada: uma falha nao pode pular as demais.
    $cleanup = [ordered]@{}
    try {
        if ($script:broker) { $script:broker.Dispose(); $script:broker = $null }
    } catch { $cleanup.brokerError = $_.Exception.Message }
    # Stop-OwnedAndroid exige $phone; se a selecao falhou, nao ha instrumentacao nossa.
    if ($phone) {
        try { $cleanup.androidIdle = Stop-OwnedAndroid } catch { $cleanup.androidIdleError = $_.Exception.Message }
    } else {
        $cleanup.androidIdle = 'NOT_ATTEMPTED'
    }
    try {
        if ($job) {
            $cleanup.jobTerminated = $job.TerminateAndWait(20000)
            $job.Dispose(); $job = $null
        }
    } catch { $cleanup.jobError = $_.Exception.Message }
    try {
        $stopped = $false
        for ($i = 0; $i -lt 40 -and !$stopped; $i++) {
            $stopped = !(Get-Process desktop -ErrorAction SilentlyContinue)
            if (!$stopped) { Start-Sleep -Milliseconds 500 }
        }
        $cleanup.desktopStopped = $stopped
    } catch { $cleanup.desktopCheckError = $_.Exception.Message }
    try {
        # Remocao com retry limitado: o WebView2 pode soltar o lock pouco apos o job morrer.
        $removed = $false
        $removeClock = [Diagnostics.Stopwatch]::StartNew()
        do {
            try {
                Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop
                $removed = !(Test-Path -LiteralPath $work)
            } catch {
                $hresult = $_.Exception.HResult -band 0xffff
                if ($hresult -notin @(32, 33) -or $removeClock.ElapsedMilliseconds -ge 10000) { throw }
                Start-Sleep -Milliseconds 250
            }
        } while (!$removed -and $removeClock.ElapsedMilliseconds -lt 10000)
        $cleanup.profileRemoved = $removed
    } catch { $cleanup.profileError = $_.Exception.Message }
    $report.cleanup = $cleanup
    $evidenceDir = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T01'
    [void][IO.Directory]::CreateDirectory($evidenceDir)
    # Veredito antes da serialização: 0 PASS, 1 FALHA, 3 PASS c/ Wi-Fi bloqueado.
    foreach ($name in @($checks.Keys)) {
        if ($checks[$name] -is [bool] -and !$checks[$name]) { $exitCode = 1 }
    }
    if ($report.wifi.result -eq 'BLOCKED' -and $exitCode -eq 0) { $exitCode = 3 }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    $report.exitCode = $exitCode
    $report.verdict = switch ($exitCode) { 0 { 'PASS' } 3 { 'PASS_WIFI_BLOCKED' } default { 'FAIL' } }
    $reportJson = $report | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText((Join-Path $evidenceDir 'at-5.09.json'), $reportJson, [Text.UTF8Encoding]::new($false))
    Write-Host $reportJson
}
exit $exitCode