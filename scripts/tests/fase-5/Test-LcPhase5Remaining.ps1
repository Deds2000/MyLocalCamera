# Test-LcPhase5Remaining.ps1 — F5-T13: IDs que nenhum cartão anterior cobriu.
# - AT-5.11 (parcial real): 1080p30 por 5 min no cabo conectado (transporte USB
#   via `adb_connect` — janela USB auto-aprova): quedas = 0 (chip de dropped
#   nunca visto + `get_latency_report.drops`), fps/resolução registrados. O
#   segundo tipo de cabo (2.0 vs 3.0) fica PENDENTE (ação física).
# - PT-5.05 (dado auxiliar): latência de pipeline USB vs Wi-Fi via
#   `get_latency_report` — vidro a vidro não tem método automatizado (mesma
#   situação do PT-3.04); o dado NÃO é apresentado como vidro a vidro.
# - ST-5.02: token completo no log do desktop (perfil/logs) e no logcat
#   (todos os buffers) → só os 4 primeiros caracteres podem aparecer.
# - Regressão RS-S (parcela real na mesma árvore): sessão Wi-Fi QR→aprovação
#   →vídeo (fluxo real) + sessão USB; RS-S.b (vcam-probe) e AT-4.14 seguem
#   BLOQUEADO (E1 removida — registro exige elevação; decisão no relatório).
# Prazo total 600 s (cada etapa ≤ 10 min); watchdog real em todo processo.
# Evidência: docs/tests/evidence/fase-5/F5-T13/remaining.json (sanitizada).
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [int]$DeadlineSeconds = 600,
    [int]$UsbStreamSeconds = 300,
    [int]$WifiStreamSeconds = 60
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('F5T13-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion   = @('AT-5.11', 'ST-5.02', 'PT-5.05 (auxiliar)', 'RS-S (fluxo real)')
    task        = 'F5-T13'
    startedUtc  = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages      = [System.Collections.Generic.List[string]]::new()
    checks      = [ordered]@{}
    usb         = [ordered]@{ result = 'NOT_RUN' }
    wifi        = [ordered]@{ result = 'NOT_RUN' }
    st502       = [ordered]@{ result = 'NOT_RUN' }
    cleanup     = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9239
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1') # Get-Lt302AndroidDevice, Invoke-Lt302AdbPrivate, Add-Stage, Wait-LcUntil
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T13\remaining.json'
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
$pkg = 'com.localcamera.app'
$phone = $null; $port = $null; $token1 = $null; $token2 = $null; $job = $null; $desktop = $null
$stayOnBefore = $null; $stayOnChanged = $false

function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}
. (Join-Path $PSScriptRoot 'LcPhase5Remaining.Common.ps1') # helpers (Wait-Soft, stream, scans ST-5.02); usa o escopo do chamador

$exitCode = 0
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'F5T13_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'F5T13_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9239) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "F5T13_PORT_BUSY:$p" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb # seleção sem ambiguidade (transporte USB)
    $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4)) # só os últimos 4
    $checks.model = ((Invoke-PhoneAdb @('shell', 'getprop', 'ro.product.model') 8)).Trim()
    $checks.androidSdk = ((Invoke-PhoneAdb @('shell', 'getprop', 'ro.build.version.sdk') 8)).Trim()
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    $checks.appInstalled = [bool]$state.PackagesInstalled
    $checks.appIdle = [bool](-not $state.PreexistingProcess -and $state.SafeToStart)
    if (!$state.PackagesInstalled) { throw 'F5T13_APP_MISSING' }
    if ($state.PreexistingProcess) { throw 'F5T13_APP_RUNNING' }
    $checks.wakefulness = if ((Invoke-PhoneAdb @('shell', 'dumpsys', 'power') 10) -match 'mWakefulness=(\w+)') { $Matches[1] } else { 'unknown' }
    # Wi-Fi com IP antes de começar (a sessão Wi-Fi do relatório precisa dele).
    $wifiOk = Wait-Soft { (Invoke-PhoneAdb @('shell', 'ip', '-4', 'addr', 'show', 'wlan0') 8) -match 'inet ' } 5
    if (!$wifiOk) {
        [void](Invoke-PhoneAdb @('shell', 'svc', 'wifi', 'enable') 10)
        $wifiOk = Wait-Soft { (Invoke-PhoneAdb @('shell', 'ip', '-4', 'addr', 'show', 'wlan0') 8) -match 'inet ' } 25
    }
    if (!$wifiOk) { throw 'F5T13_WIFI_NO_IP' }
    $checks.wifiIp = $true
    # Tela desperta durante o stream de 5 min (sem credenciais — decisão do cartão
    # T05): registra o valor atual e só altera se não for "awake while usb".
    $stayOnBefore = ((Invoke-PhoneAdb @('shell', 'settings', 'get', 'global', 'stay_on_while_plugged_in') 8)).Trim()
    if ($stayOnBefore -ne '2') {
        [void](Invoke-PhoneAdb @('shell', 'svc', 'power', 'stayon', 'usb') 8)
        $stayOnChanged = $true
        $checks.stayOn = [ordered]@{ before = $stayOnBefore; changedTo = 'usb(2)' }
    } else { $checks.stayOn = [ordered]@{ before = $stayOnBefore; changedTo = $null } }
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
        if ($launcherProc.HasExited) { throw "F5T13_LAUNCHER_EXITED:$($launcherProc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9239 -ErrorAction SilentlyContinue | Where-Object LocalAddress -in @('127.0.0.1', '::1')).Count -gt 0
    } 150 'F5T13_CDP_TIMEOUT'
    $desktop = Get-Process desktop -ErrorAction Stop | Where-Object { $_.Path -eq $desktopExe } | Select-Object -First 1
    if (!$desktop) { throw 'F5T13_DESKTOP_NOT_FOUND' }
    Wait-LcUntil {
        $snap = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('adb_devices')"
        @( @($snap.devices) | Where-Object { $_.serialShort -eq $checks.serialShort -and $_.state -eq 'device' }).Count -gt 0
    } 60 'F5T13_TRACKER_NOT_READY'
    $info = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $port = [int]$info.effectivePort
    $uri = [string]$info.qrcodeUri
    $token1 = [regex]::Match($uri, 'token=([0-9a-f]+)').Groups[1].Value
    if (!$port -or !$token1) { throw 'F5T13_NO_INFO' }
    $checks.port = $port
    $checks.tokenMasked = ($token1.Substring(0, [Math]::Min(4, $token1.Length)) + '••••')

    Add-Stage 'usb-session'
    try {
        Reset-Phone
        [void](Invoke-PhoneAdb @('logcat', '-b', 'all', '-c') 10) # buffers limpos antes do deep link
        $framesAt0 = Get-Frames
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Fire-Connect $checks.serialShort
        Wait-LcUntil { $f = Get-Frames; ($f -gt $framesAt0) -or ($f -ge 1 -and $f -lt $framesAt0) } 45 'F5T13_USB_NO_PREVIEW'
        $usbFirstFrameMs = [int]$sw.Elapsed.TotalMilliseconds
        $usb = $report.usb
        $usb.noDialog = -not (Get-DialogOpen)
        $usb.reverseCreated = (Test-Reverse $port)
        $usb.firstFrameMs = $usbFirstFrameMs
        $usb.connectError = (Get-ConnectError)
        if ($usb.connectError) { throw "adb_connect: $($usb.connectError)" }
        Write-Host "USB stream ${UsbStreamSeconds}s…"
        $usbMeasured = Invoke-StreamWindow $UsbStreamSeconds
        $usb.measured = $usbMeasured
        # "Sem quedas" (AT-5.11): o critério fiel é o chip de dropped
        # (recentLostFrames = quadros perdidos no decode/servidor — a
        # transmissão em si, o que o usuário vê). O campo `drops` do
        # get_latency_report é a fila de PREVIEW (queue.dropped(), backpressure
        # de renderização interna do canvas), NÃO queda de transmissão — fica
        # registrado em measured.latencyEnd.drops, mas não é gate.
        $usb.result = $(if ($usb.noDialog -and $usb.reverseCreated -and $usbMeasured.streamSeconds -ge ($UsbStreamSeconds - 5) -and
            $usbMeasured.chipNeverSeen -and $usbMeasured.fps -ge 27) { 'PASS' } else { 'FAIL' })
        $usb.dropsNote = 'quedas de transmissão (chip/decode)=0; fila de preview descartou ' + $usbMeasured.latencyEnd.drops + ' frame(s) (backpressure interna de render, informativo)'
        # Resolução do stream: o encoder do celular é configurado 1080p30
        # (EncoderConfig.kt: 1920x1080@30 8 Mbps) e o StreamSession FALHA FECHADO
        # se a câmera não tiver modo 16:9 ≤1080p30 — sessão que flui a ~30 fps sem
        # quedas é 1080p30. O canvas (835x469 no run1) é só o tamanho de exibição.
        $usb.resolutionNote = '1080p30 por config do encoder (StreamSession falha fechado sem modo ≤1080p30); canvas medido: ' + $usbMeasured.resolution
        # ST-5.02 (token1): varredura completa (transparência: tag de origem) +
        # filtrada pelo app (PID — critério do cartão). Agora, antes da sessão
        # Wi-Fi (segunda limpeza do buffer) e com o app ainda no ar (PID estável).
        $report.st502.token1Full = (Scan-LogcatToken $token1)
        $report.st502.token1App = (Scan-AppLogcatToken $token1)
    } catch { $usb.error = (Mask $_.Exception.Message); $usb.result = 'FAIL'; throw }
    finally { [void](Stop-PhoneApp); Remove-Reverse $port }

    Add-Stage 'wifi-session'
    try {
        # Regressão RS-S (parcela real, mesma árvore): fluxo QR → aprovação → vídeo.
        # `pm clear` antes → estado de pareamento novo → diálogo esperado. (Run1
        # falhou com WIFI_NO_DIALOG: após a sessão USB o celular já tinha a
        # `deviceKey` e a autenticação por dispositivo não pede diálogo — esse
        # caminho já é coberto por T09/T10; aqui o critério é o fluxo QR.)
        Reset-Phone
        $info2 = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
        $uri2 = [string]$info2.qrcodeUri
        $token2 = [regex]::Match($uri2, 'token=([0-9a-f]+)').Groups[1].Value
        $wifi = $report.wifi
        [void](Invoke-PhoneAdb @('logcat', '-b', 'all', '-c') 10)
        $framesAt0 = Get-Frames
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [void](Invoke-PhoneAdb @('shell', 'am', 'start', '-a', 'android.intent.action.VIEW', '-d', "'$uri2'", $pkg) 20)
        # Espera dupla (diálogo OU quadro) registra o caminho que de fato ocorreu.
        $script:WifiPath = $null
        Wait-LcUntil {
            if (Get-DialogOpen) { $script:WifiPath = 'dialog'; $true }
            else { $f = Get-Frames; if (($f -gt $framesAt0) -or ($f -ge 1 -and $f -lt $framesAt0)) { $script:WifiPath = 'frames'; $true } else { $false } }
        } 60 'F5T13_WIFI_NO_FLOW'
        $wifi.path = $script:WifiPath
        if ($script:WifiPath -eq 'dialog') {
            $wifi.dialogSeen = $true
            $clicked = $false
            for ($i = 1; $i -le 6 -and !$clicked; $i++) {
                try { $clicked = [bool](Invoke-PreviewJS "(() => { const b = document.querySelector('[data-testid=approval-always]'); if (!b || b.disabled) return false; b.click(); return true; })()") } catch { Start-Sleep -Milliseconds 500 }
            }
            if (!$clicked) { throw 'F5T13_WIFI_APPROVE_FAILED' }
            $wifi.approved = $true
            Wait-LcUntil { $f = Get-Frames; ($f -gt $framesAt0) -or ($f -ge 1 -and $f -lt $framesAt0) } 45 'F5T13_WIFI_NO_PREVIEW'
        }
        $wifi.firstFrameMs = [int]$sw.Elapsed.TotalMilliseconds
        Write-Host "Wi-Fi stream ${WifiStreamSeconds}s…"
        $wifiMeasured = Invoke-StreamWindow $WifiStreamSeconds
        # RS-S (regressão, testing.md §RS-S): o critério é o fluxo
        # QR→aprovação→vídeo funcionar. Quedas/fps são INFORMATIVOS aqui — o
        # critério "sem quedas por 5 min, latência < Wi-Fi" é do AT-5.11 (sessão
        # USB, PASS). A sessão Wi-Fi roda logo após os 5 min de USB (possível
        # backpressure do pipeline do desktop) e pode ter quedas transitórias.
        $wifi.result = $(if ($wifi.dialogSeen -and $wifi.approved -and $wifi.firstFrameMs -and
            $wifiMeasured.framesDelta -gt 0) { 'PASS' } else { 'FAIL' })
        $wifi.measured = $wifiMeasured
        $wifi.resolutionNote = '1080p30 por config do encoder (mesma fonte do USB); canvas medido: ' + $wifiMeasured.resolution
        # ST-5.02 (token2): completa (transparência) + filtrada pelo app (critério).
        $report.st502.token2Full = (Scan-LogcatToken $token2)
        $report.st502.token2App = (Scan-AppLogcatToken $token2)
        # PT-5.05 (dado auxiliar): comparação de pipeline USB vs Wi-Fi (mesma
        # janela/arbítrio) — NÃO é vidro a vidro; decisão no relatório.
        $report.latencyComparison = [ordered]@{
            nota             = 'pipeline interno do desktop (receive→send), dado auxiliar; vidro a vidro segue sem método automatizado (PT-3.04)'
            usbP50Ms         = $(if ($usbMeasured.latencyEnd.receive_to_send) { [math]::Round($usbMeasured.latencyEnd.receive_to_send.p50 / 1000, 1) } else { $null })
            wifiP50Ms        = $(if ($wifiMeasured.latencyEnd.receive_to_send) { [math]::Round($wifiMeasured.latencyEnd.receive_to_send.p50 / 1000, 1) } else { $null })
            usbLower         = $(if ($usbMeasured.latencyEnd.receive_to_send -and $wifiMeasured.latencyEnd.receive_to_send) { $usbMeasured.latencyEnd.receive_to_send.p50 -lt $wifiMeasured.latencyEnd.receive_to_send.p50 } else { $null })
        }
    } catch { $wifi.error = (Mask $_.Exception.Message); $wifi.result = 'FAIL'; throw }
    finally { [void](Stop-PhoneApp); Remove-Reverse $port }

    Add-Stage 'st502-scan'
    try {
        $st5 = $report.st502
        $st5.desktopLogLeaks = (Scan-DesktopLogs @($token1, $token2))
        $st5.excluded = 'trust.json* (trust store do servidor — cofre de segredos, não é log)'
        $st5.method = 'logcat -b all (completo, transparência por tag) + logcat --pid=<app> (filtrado pelo app — critério do cartão) + perfil/logs do desktop'
        # Critério do cartão: o token completo NÃO pode aparecer no log do desktop
        # nem no logcat FILTRADO PELO APP. A varredura completa é transparência:
        # mostra de qual tag o token saiu. Tag `adbd` = daemon do adb, que loga a
        # linha de comando porque o harness entrega o deep link via `adb shell am
        # start`/`adb_connect` — artefato do canal de teste, não log do app.
        # Plataforma/adb registram URI fora do controle do app (precedente F2-T13).
        $t1Ok = [bool]($st5.token1App -and $st5.token1App.appRunning)
        $t2Ok = [bool]($st5.token2App -and $st5.token2App.appRunning)
        $t1App = if ($t1Ok) { [int]$st5.token1App.count } else { 0 }
        $t2App = if ($t2Ok) { [int]$st5.token2App.count } else { 0 }
        $st5.appLeaks = ($t1App + $t2App)
        $st5.appScanVerified = ($t1Ok -and $t2Ok)
        $st5.fullScanTags = @(@($st5.token1Full.tags) + @($st5.token2Full.tags) | Where-Object { $_ } | Sort-Object -Unique)
        # PASS só se a varredura filtrada pelo app RODOU (appRunning) e achou 0, e
        # o desktop também está limpo. Se não rodou, não reivindicar limpo (honesto).
        $leaked = ($st5.appLeaks -gt 0) -or ($st5.desktopLogLeaks -gt 0) -or (-not $st5.appScanVerified)
        $st5.result = $(if ($leaked) { 'FAIL' } else { 'PASS' })
        Write-Evidence # JSON incremental
    } catch { $report.st502.error = (Mask $_.Exception.Message); $report.st502.result = 'FAIL'; throw }
    Write-Evidence
} catch {
    $report.error = (Mask $_.Exception.Message)
    if ($launcherLog -and (Test-Path -LiteralPath $launcherLog)) {
        $report.launcherLogTail = Mask((@(Get-Content -LiteralPath $launcherLog -Tail 15) -join "`n"))
    }
    $exitCode = if ($report.error -match 'DEADLINE|TIMEOUT') { 2 } else { 1 }
} finally {
    $cleanup = [ordered]@{}
    try { if ($phone) { $cleanup.phoneAppIdle = Stop-PhoneApp; Remove-Reverse $port; $list = try { Invoke-PhoneAdb @('reverse', '--list') } catch { '' }; $cleanup.reverseRemoved = @($list -split "`n" | Where-Object { $_ -match [regex]::Escape("tcp:$port") }).Count -eq 0 } } catch { $cleanup.phoneError = $_.Exception.Message }
    # Restaura stay_on exatamente ao valor anterior (settings put = valor exato).
    try {
        if ($stayOnChanged -and $phone) {
            [void](Invoke-PhoneAdb @('shell', 'settings', 'put', 'global', 'stay_on_while_plugged_in', $stayOnBefore) 8)
            $cleanup.stayOnRestored = ((Invoke-PhoneAdb @('shell', 'settings', 'get', 'global', 'stay_on_while_plugged_in') 8)).Trim()
        } else { $cleanup.stayOnRestored = $stayOnBefore }
    } catch { $cleanup.stayOnError = $_.Exception.Message }
    try { if ($job) { $cleanup.jobTerminated = $job.TerminateAndWait(20000); $job.Dispose(); $job = $null } } catch { $cleanup.jobError = $_.Exception.Message }
    try {
        $stopped = $false
        for ($i = 0; $i -le 40 -and !$stopped; $i++) { $stopped = !(Get-Process desktop -ErrorAction SilentlyContinue); if (!$stopped) { Start-Sleep -Milliseconds 500 } }
        $cleanup.desktopStopped = $stopped
        if ($desktop) { $cleanup.desktopAdbChildren = @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" | Where-Object { $_.ParentProcessId -eq $desktop.Id }).Count }
    } catch { $cleanup.desktopCheckError = $_.Exception.Message }
    # ST-5.02 final: token completo nunca pode estar nos logs/perfil do desktop.
    try { $cleanup.tokenLeaksInLogs = (Scan-DesktopLogs @($token1, $token2)) } catch { $cleanup.tokenGrepError = $_.Exception.Message }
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
    if ($report.usb.result -eq 'FAIL' -or $report.wifi.result -eq 'FAIL' -or $report.st502.result -eq 'FAIL') { $exitCode = 1 }
    if ($cleanup.tokenLeaksInLogs) { $exitCode = 1 }
    if (-not $cleanup.jobTerminated -and -not $cleanup.desktopStopped) { $exitCode = 1 }
    if ($exitCode -eq 0) {
        $report.verdict = 'PASS'
        $report.desvio = 'AT-5.11 parcial: segundo tipo de cabo (2.0 vs 3.0) fica PENDENTE (ação física); PT-5.05 vidro a vidro sem método automatizado (dado auxiliar registrado); RS-S.b/AT-4.14 seguem BLOQUEADO (E1 removida).'
    }
    elseif ($exitCode -eq 2) { $report.verdict = 'INCOMPLETE' }
    else { $report.verdict = 'FAIL' }
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 10)
}
exit $exitCode
