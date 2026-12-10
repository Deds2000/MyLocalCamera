# Test-LcUsbAutoConnect.ps1 — F5-T11: AT-5.14 "Conectar automaticamente ao plugar".
# Fluxo: Conectar manual (grava o aparelho como conhecido) → sessão termina →
# interruptor LIGADO pelo CDP → `adb reconnect` (aparelho some e volta) → a
# conexão começa sozinha (sem clique) e o vídeo chega. ID S = simulação com
# `adb reconnect` no lugar de puxar o cabo (desvio aceito 2026-12-09) — nunca
# PASS puro. NUNCA digitar PIN/senha do aparelho.
# Prazo do cartão: 4 min; deadline interno 330 s (margem do primeiro build Rust
# do `tauri dev`); teto absoluto de 10 min por teste respeitado.
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [int]$DeadlineSeconds = 330
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('FT11-' + [guid]::NewGuid().ToString('N'))
$evidenceDir = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T11'
$report = [ordered]@{
    task = 'F5-T11'; criterion = 'AT-5.14'
    label = 'simulação: adb reconnect (desvio aceito 2026-12-09); nunca PASS puro'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages = [System.Collections.Generic.List[string]]::new()
    checks = [ordered]@{}
    cleanup = $null
}
$checks = $report.checks
$script:Job = $null; $phone = $null; $stage = $null
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9241
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1')
. (Join-Path $Repo 'scripts\tests\fase-5\LcUsbLifecycle.Common.ps1')
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'

function Write-StageEvidence([string]$Name) {
    Write-Json (Join-Path $evidenceDir "$Name.json") ([ordered]@{
            task = 'F5-T11'; stage = $Name; result = $stage.result
            finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
            serialShort = $checks.serialShort; buildCommit = $report.buildCommit
            elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
            data = $stage
        })
}

$exitCode = 0
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'FT11_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'FT11_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "FT11_PORT_BUSY:$p" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $checks.samsungSelected = $true
    $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4))
    $ss = $checks.serialShort
    $script:JsRowReady = "(() => { const btn = document.querySelector('[data-testid=usb-connect-$ss]'); if (!btn || btn.disabled) return false; const rows = [...document.querySelectorAll('[data-testid=usb-device-row]')]; const row = rows.find(r => (r.textContent || '').includes('$ss')); const b = row ? row.querySelector('[data-testid=usb-device-badge]') : null; return !b || /Pronto|Ready/.test(b.textContent); })()"
    $script:JsClickConnect = "(() => { const b = document.querySelector('[data-testid=usb-connect-$ss]'); if (!b) return 'no-button'; if (b.disabled) return 'disabled'; b.click(); return 'clicked'; })()"
    $script:JsSessionActive = "!!document.querySelector('[data-testid=preview-canvas]')"
    $script:JsSessionEnded = "!!document.querySelector('[data-testid=preview-empty-state]')"
    $script:JsError = "(() => { const e = document.querySelector('[data-testid=usb-connect-error]'); return e ? (e.textContent || '').trim().slice(0, 160) : null; })()"
    $script:JsPreviewFrames = "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)"
    $script:JsAutoSwitchRead = "(() => { const el = document.querySelector('[data-testid=usb-auto-connect-switch]'); return el ? el.getAttribute('aria-checked') : null; })()"
    $script:JsAutoSwitchToggle = "(() => { const el = document.querySelector('[data-testid=usb-auto-connect-switch]'); if (!el) return 'no-switch'; if (el.disabled) return 'disabled'; el.click(); return 'clicked'; })()"
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    $checks.appInstalled = [bool]$state.PackagesInstalled
    $checks.appIdle = [bool](-not $state.PreexistingProcess -and $state.SafeToStart)
    if (!$state.PackagesInstalled) { throw 'FT11_APP_MISSING' }
    if ($state.PreexistingProcess) { throw 'FT11_APP_RUNNING' }
    if ((Invoke-PhoneAdb @('reverse', '--list') 10) -match 'tcp:') { throw 'FT11_REVERSE_BASELINE_DIRTY' }
    $checks.reverseBaselineClean = $true
    # Os testes de sessão exigem a tela DESBLOQUEADA (ft509 provou: bloqueada =>
    # am start ok mas sem HELLO). Acorda a tela (sem credenciais) e aborta cedo
    # se o Bouncer aparecer: a IA não digita PIN/padrão.
    [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP') 8)
    Start-Sleep -Seconds 1
    if (((Invoke-PhoneAdb @('shell', 'dumpsys', 'window') 10) | Out-String) -match 'mCurrentFocus=.*Bouncer') {
        throw 'FT11_PHONE_LOCKED: desbloqueie a tela do Samsung (a IA não digita PIN/padrão)'
    }
    $checks.wakefulness = if (Test-ScreenAwake 5) { 'Awake' } else { 'Asleep' }
    $l = @(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue)
    $checks.userServerPidBefore = if ($l.Count -gt 0) { $l[0].OwningProcess } else { $null }
    if (!$checks.userServerPidBefore) { throw 'FT11_NO_ADB_SERVER' }
    [void][IO.Directory]::CreateDirectory($work)
    Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')

    # 1. Conectar manual: o sucesso do `adb_connect` grava o aparelho como
    #    conhecido (F5-T11 passo 1) — sem isso o auto-conectar não dispara.
    $stage = [ordered]@{ result = 'FAIL'; note = 'AT-5.14: auto-conectar ao plugar; simulação `adb reconnect`.' }
    Add-Stage 'manual-connect'
    Start-LcDesktop 'auto'
    Wait-RowReady 90 'FT11_ROW_TIMEOUT'
    Click-Connect 'manual'
    $stage.sessionManual = Wait-SessionActive 40
    if (!$stage.sessionManual) { throw 'FT11_MANUAL_NO_SESSION' }
    $stage.framesManual = [bool](Wait-Soft { try { [int](Invoke-PageJs $script:JsPreviewFrames 'frames0' 1) -ge 5 } catch { $false } } 30)
    if (!$stage.framesManual) { throw 'FT11_MANUAL_NO_FRAMES' }

    # 2. Termina a sessão (app do celular encerrado — é a sessão que esta
    #    execução abriu): estado limpo para o aparecimento seguinte.
    Add-Stage 'end-session'
    [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app') 8)
    $stage.sessionEnded = [bool](Wait-Soft { try { [bool](Invoke-PageJs $script:JsSessionEnded 'end' 1) } catch { $false } } 30)

    # 3. Interruptor LIGADO pelo CDP (padrão desligado provado pelo unitário).
    Add-Stage 'toggle-on'
    $res = Invoke-PageJs $script:JsAutoSwitchToggle 'toggleon' 2
    if ($res -ne 'clicked') { throw "FT11_TOGGLE:$res" }
    $stage.switchOn = [bool](Wait-Soft { try { (Invoke-PageJs $script:JsAutoSwitchRead 'sw' 1) -eq 'true' } catch { $false } } 10)
    if (!$stage.switchOn) { throw 'FT11_SWITCH_NOT_ON' }

    # 4. `adb reconnect`: o aparelho some e volta; a conexão deve começar
    #    sozinha (o backend emite `usb-auto-connect`; a UI roda `adb_connect`).
    Add-Stage 'auto-connect'
    [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP') 8)
    $autoSw = [Diagnostics.Stopwatch]::StartNew()
    [void](Invoke-AdbRoot @('-s', $phone.Serial, 'reconnect') 10)
    $stage.deviceRecovered = [bool](Wait-Soft { Test-AdbState (Invoke-AdbRoot @('devices') 6) 'device' } 30)
    $stage.sessionStarted = [bool](Wait-Soft { try { [bool](Invoke-PageJs $script:JsSessionActive 'auto' 1) } catch { $false } } 90)
    $stage.autoConnectMs = [int]$autoSw.Elapsed.TotalMilliseconds
    $frames0 = 0
    if ($stage.sessionStarted) { try { $frames0 = [int](Invoke-PageJs $script:JsPreviewFrames 'f0' 1) } catch { $frames0 = 0 } }
    $stage.framesFlow = [bool](Wait-Soft { try { [int](Invoke-PageJs $script:JsPreviewFrames 'f1' 1) -gt $frames0 } catch { $false } } 20)
    # Sem laço nem erro: após 15 s a sessão continua única e estável.
    Start-Sleep -Seconds 15
    try { $stage.errorShown = [bool](Invoke-PageJs $script:JsError 'err' 1) } catch { $stage.errorShown = $false }
    $stage.sessionStillActive = [bool](Wait-Soft { try { [bool](Invoke-PageJs $script:JsSessionActive 'still' 1) } catch { $false } } 5)
    $stage.switchStillOn = [bool](Wait-Soft { try { (Invoke-PageJs $script:JsAutoSwitchRead 'sw2' 1) -eq 'true' } catch { $false } } 5)
    $stage.stableFrames = [bool](Wait-Soft { try { [int](Invoke-PageJs $script:JsPreviewFrames 'f2' 1) -gt $frames0 } catch { $false } } 10)
    if ($stage.deviceRecovered -and $stage.sessionStarted -and $stage.framesFlow -and $stage.stableFrames -and
        !$stage.errorShown -and $stage.sessionStillActive -and $stage.switchStillOn) {
        $stage.result = 'PASS_DESVIO_SIMULACAO'
    } else {
        $stage.reason = 'aparelho não voltou, sessão não started sozinha, vídeo não fluiu ou houve erro/laço'
    }
} catch {
    if (!$stage) { $stage = [ordered]@{ result = 'FAIL'; note = 'AT-5.14' } }
    $stage.reason = $_.Exception.Message
    $report.error = $_.Exception.Message
    $exitCode = 1
} finally {
    $cleanup = [ordered]@{}
    # Interruptor desligado de novo no perfil isolado (evidência do cartão);
    # melhor esforço: depende da página estar viva antes do Stop-LcDesktop.
    try {
        $alive = @(Get-Process desktop -ErrorAction SilentlyContinue).Count -gt 0
        if ($alive) {
            $before = Invoke-PageJs $script:JsAutoSwitchRead 'sw-off' 1
            if ($before -eq 'true') {
                [void](Invoke-PageJs $script:JsAutoSwitchToggle 'sw-off' 1)
                $cleanup.switchOff = [bool](Wait-Soft { try { (Invoke-PageJs $script:JsAutoSwitchRead 'sw-off2' 1) -eq 'false' } catch { $false } } 8)
            } else { $cleanup.switchOff = $true }
        } else { $cleanup.switchOff = $null }
    } catch { $cleanup.switchOffError = $_.Exception.Message }
    try { $cleanup.desktopStopped = Stop-LcDesktop } catch { $cleanup.desktopStopped = $false }
    try {
        if ($phone) {
            $rev = Invoke-PhoneAdb @('reverse', '--list') 8
            $cleanup.reverseLeaked = [bool]($rev -match 'tcp:')
            if ($cleanup.reverseLeaked) { [void](Invoke-PhoneAdb @('reverse', '--remove', 'tcp:48650') 8) }
            $after = Test-Lt302AndroidPackages -Serial $phone.Serial
            if ($after.PreexistingProcess) {
                [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app') 8)
                Start-Sleep -Seconds 1
                $after = Test-Lt302AndroidPackages -Serial $phone.Serial
            }
            $cleanup.appIdle = [bool](-not $after.PreexistingProcess)
            $cleanup.appInstalled = [bool]$after.PackagesInstalled
            $cleanup.phoneStillDevice = [bool](Test-AdbState (Invoke-AdbRoot @('devices') 10) 'device')
            $cleanup.reverseEmpty = -not ((Invoke-PhoneAdb @('reverse', '--list') 8) -match 'tcp:')
        }
    } catch { $cleanup.phoneError = $_.Exception.Message }
    try {
        $lAfter = @(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue)
        $cleanup.userServerIntact = [bool]$lAfter.Count -and ($lAfter[0].OwningProcess -eq $checks.userServerPidBefore)
    } catch { $cleanup.userServerError = $_.Exception.Message }
    try {
        $removeClock = [Diagnostics.Stopwatch]::StartNew()
        do {
            try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop; break } catch {
                if (($_.Exception.HResult -band 0xffff) -notin @(32, 33) -or $removeClock.ElapsedMilliseconds -ge 10000) { throw }
                Start-Sleep -Milliseconds 250
            }
        } while ($removeClock.ElapsedMilliseconds -lt 10000)
        $cleanup.workRemoved = !(Test-Path -LiteralPath $work)
    } catch { $cleanup.workError = $_.Exception.Message }
    $report.cleanup = $cleanup
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    if ($stage.result -ne 'PASS_DESVIO_SIMULACAO') { $exitCode = 1 }
    foreach ($name in 'desktopStopped', 'appIdle', 'appInstalled', 'phoneStillDevice', 'reverseEmpty', 'userServerIntact', 'workRemoved') {
        if ($cleanup.Contains($name) -and -not $cleanup[$name]) { $exitCode = 1 }
    }
    if ($cleanup.Contains('switchOff') -and $null -ne $cleanup.switchOff -and -not $cleanup.switchOff) { $exitCode = 1 }
    $report.verdict = if ($exitCode -eq 0) { 'PASS_DESVIO_SIMULACAO' } else { 'FAIL' }
    $report.stage = $stage
    Write-StageEvidence 'at514'
    Write-Json (Join-Path $evidenceDir 'summary.json') $report
    Write-Host ($report | ConvertTo-Json -Depth 10)
}
exit $exitCode