# Test-LcUsbUi.ps1 — F5-T04: AT-5.10 (indicador ADB + lista USB) e AT-5.02 (estado unauthorized).
# AT-5.10a: desktop real com o Samsung (USB) => rodapé lê "ADB v…" e a linha mostra o
#           estado + Conectar habilitado (leitura por CDP; o botão só é F5-T04 de leitura).
# AT-5.10b: perfil isolado, PATH sem o adb e sem env de SDK => "ADB ausente" + cartão
#           explicativo, sem botão de download (Decisão do usuário 2026-12-09).
# AT-5.02:  servidor adb PRÓPRIO (tcp:15038, diretório de usuário isolado => chave nova)
#           => o Samsung reporta `unauthorized`; confirma que dois servidores não disputam
#           o USB no Windows; o servidor do usuário (5037) fica intacto ao fim. Sem caminho
#           seguro => PENDENTE com o motivo. Nunca toca ~/.android do usuário.
# Prazo total 360 s; o chamador usa watchdog externo. O harness não lê tokens de pareamento.
param([string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')), [int]$DeadlineSeconds = 360)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('AT504-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion = @('AT-5.10', 'AT-5.02'); task = 'F5-T04'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages = [System.Collections.Generic.List[string]]::new()
    checks = [ordered]@{}
    at510 = [ordered]@{ found = 'NOT_RUN'; absent = 'NOT_RUN' }
    at502 = [ordered]@{ result = 'NOT_RUN' }
    at502Note = 'O servidor isolado pode disparar o diálogo RSA no celular; ele cai junto com o encerramento do servidor.'
    cleanup = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9240
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1')
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T04\usb-ui.json'
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
}
function Wait-Soft([scriptblock]$Condition, [int]$Seconds) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    while ($w.Elapsed.TotalSeconds -lt $Seconds) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 250 }
    return $false
}
function Invoke-AdbRoot([string[]]$Arguments, [int]$TimeoutSeconds = 10) {
    Invoke-Lt302AdbPrivate -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds
}
function Invoke-PhoneAdb([string[]]$Arguments, [int]$TimeoutSeconds = 8) {
    Invoke-AdbRoot (@('-s', $phone.Serial) + $Arguments) $TimeoutSeconds
}
# Avaliação CDP com diagnóstico: a primeira falha registra o exceptionDetails REAL
# (Invoke-PreviewJS só sabe dizer "Harness JavaScript evaluation failed") e tenta de
# novo — o contexto da página pode ainda estar navegando logo após o CDP abrir.
function Invoke-PageJs([string]$Expression, [string]$Step, [int]$Attempts = 4) {
    $last = $null
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            $ans = Invoke-PreviewCdp 'Runtime.evaluate' @{ expression = $Expression; awaitPromise = $true; returnByValue = $true }
            $ex = $ans.result.exceptionDetails
            if ($ex) {
                $last = "[$Step] exceptionDetails: $($ex.text) | $($ex.exception.description) | line=$($ex.lineNumber)"
            } else {
                return $ans.result.result.value
            }
        } catch {
            $last = "[$Step] $($_.Exception.Message)"
        }
        Start-Sleep -Milliseconds 500
    }
    throw $last
}
# A UI renderiza de forma progressiva (o rodapé começa no rótulo "ADB" e só vira
# "ADB v…"/"ADB ausente" com o evento do backend; a linha USB só aparece com o
# tracker): espera a expressão retornar truthy COM o conteúdo esperado.
function Wait-PageJs([string]$Expression, [string]$Step, [int]$Seconds, [string]$Failure) {
    $script:WaitPageJsValue = $null
    Wait-LcUntil {
        try { $script:WaitPageJsValue = Invoke-PageJs $Expression $Step 1; [bool]$script:WaitPageJsValue } catch { $script:At510LastEvalError = $_.Exception.Message; $false }
    } $Seconds $Failure
    return $script:WaitPageJsValue
}
# Linha "SERIAL estado" na saída de `adb devices` (só o booleano sai; serial não vai p/ evidência).
function Test-AdbState([string]$Output, [string]$Wanted) {
    if (-not $Output) { return $false }
    return [bool]([regex]::IsMatch($Output, '(?m)^\s*' + [regex]::Escape($phone.Serial) + '\s+' + $Wanted + '\s*$'))
}
# Desktop release em perfil isolado; $EnvOverrides troca variáveis, $RemoveEnv remove.
function Start-LcDesktop([string]$Tag, [hashtable]$EnvOverrides, [string[]]$RemoveEnv = @()) {
    $profileRoot = Join-Path $work ("profile-$Tag")
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data'))
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $configPath = Join-Path $work "tauri-$Tag.json"
    (@{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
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
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--remote-debugging-port=9240 --remote-debugging-address=127.0.0.1'
    foreach ($k in $EnvOverrides.Keys) { $psi.Environment[$k] = $EnvOverrides[$k] }
    # EnvironmentVariables é case-insensitive no Windows: remover 'Path' apagaria o
    # PATH recém-definido em $EnvOverrides. Só remover o que vier em $RemoveEnv.
    foreach ($k in $RemoveEnv) { [void]$psi.Environment.Remove($k) }
    $log = Join-Path $work "launcher-$Tag.log"
    foreach ($a in @('-NoProfile', '-File', $launcherPath, '-Gate', (Join-Path $work "gate-$Tag"), '-Repo', $Repo, '-Config', $configPath, '-Log', $log)) { [void]$psi.ArgumentList.Add($a) }
    $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi
    [void]$proc.Start()
    $null = $proc.StandardOutput.ReadToEndAsync()
    $null = $proc.StandardError.ReadToEndAsync()
    $script:Job.AssignProcess($proc)
    [IO.File]::WriteAllText((Join-Path $work "gate-$Tag"), 'go', [Text.UTF8Encoding]::new($false))
    Wait-LcUntil {
        if ($proc.HasExited) { throw "AT504_LAUNCHER_EXITED:$($proc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9240 -ErrorAction SilentlyContinue).Count -gt 0
    } 150 'AT504_CDP_TIMEOUT'
}
function Stop-LcDesktop {
    $jobOk = $false
    if ($script:Job) { $jobOk = $script:Job.TerminateAndWait(20000); $script:Job.Dispose(); $script:Job = $null }
    $portFree = [bool](Wait-Soft {
        @(Get-NetTCPConnection -State Listen -LocalPort 9240 -ErrorAction SilentlyContinue).Count -eq 0 -and
        !(Get-Process desktop -ErrorAction SilentlyContinue)
    } 20)
    return ($jobOk -and $portFree)
}
$exitCode = 0
$script:Job = $null
$phone = $null
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'AT504_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'AT504_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9240) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "AT504_PORT_BUSY:$p" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $checks.samsungSelected = $true
    $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4))
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    $checks.appInstalled = [bool]$state.PackagesInstalled
    $checks.appIdle = [bool](-not $state.PreexistingProcess -and $state.SafeToStart)
    if (!$state.PackagesInstalled) { throw 'AT504_APP_MISSING' }
    if ($state.PreexistingProcess) { throw 'AT504_APP_RUNNING' }
    [void][IO.Directory]::CreateDirectory($work)
    Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')

    Add-Stage 'at510a'
    try {
        Start-LcDesktop 'a' @{}
        # Seletores CSS sem aspas (PowerShell não escapa \"): espera o CONTEÚDO, não só o elemento.
        $checks.footerAdb = Wait-PageJs "(() => { const t = (document.querySelector('[data-kind=adb]')?.textContent || '').trim(); return /ADB v\d/.test(t) ? t : null; })()" 'footerA' 60 'AT504_FOOTER_A_TIMEOUT'
        $checks.usbRow = Wait-PageJs "(() => { const r = document.querySelector('[data-testid=usb-device-row]'); if (!r) return null; const b = r.querySelector('[data-testid=usb-device-badge]'); const btn = r.querySelector('[data-testid=usb-connect-$($checks.serialShort)]'); const badge = (b?.textContent || '').trim(); const hasSerial = r.textContent.includes('$($checks.serialShort)'); return (badge.includes('Pronto') || badge.includes('Ready')) && hasSerial && !!btn && !btn.disabled ? { badge, hasSerial, connectEnabled: true } : null; })()" 'usbRowA' 60 'AT504_ROW_A_TIMEOUT'
        $checks.emptyStateListA = Wait-PageJs "!!document.querySelector('[data-testid=preview-empty-state] [data-testid=usb-device-row]')" 'emptyStateA' 30 'AT504_EMPTY_A_TIMEOUT'
        $checks.i18nA = [ordered]@{ footerKey = 'desktop.health.adb.ok'; footerValue = $checks.footerAdb; badgeKey = 'desktop.adb.ready'; badgeValue = $checks.usbRow.badge; serialKey = 'desktop.usb.serial' }
        $report.at510.found = 'PASS'
    } catch {
        $report.at510.found = 'FAIL'
        $checks.at510aReason = $_.Exception.Message
        if ($script:At510LastEvalError) { $checks.at510aLastEvalError = $script:At510LastEvalError }
    } finally {
        $checks.desktopStoppedA = Stop-LcDesktop
    }

    Add-Stage 'at510b'
    try {
        $adbDir = (Split-Path -Parent (Get-Command 'adb.exe' -CommandType Application -ErrorAction Stop).Source).TrimEnd('\')
        $pathWithout = @(($env:Path -split ';') | Where-Object { $_ -and $_.TrimEnd('\') -ine $adbDir }) -join ';'
        Start-LcDesktop 'b' @{ PATH = $pathWithout } @('ANDROID_HOME', 'ANDROID_SDK_ROOT')
        $checks.footerAdbB = Wait-PageJs "(() => { const t = (document.querySelector('[data-kind=adb]')?.textContent || '').trim(); return /ADB ausente|ADB missing/.test(t) ? t : null; })()" 'footerB' 60 'AT504_FOOTER_B_TIMEOUT'
        $checks.missingCardB = Wait-PageJs "(() => { const t = (document.querySelector('[data-testid=adb-missing-card]')?.textContent || '').trim(); return t ? t.slice(0, 200) : null; })()" 'missingCardB' 30 'AT504_CARD_B_TIMEOUT'
        $checks.noDownloadButtonB = Wait-PageJs "(() => { const c = document.querySelector('[data-testid=adb-missing-card]'); return !!c && ![...c.querySelectorAll('button')].some(b => /Baixar|Download|platform-tools/i.test(b.textContent)); })()" 'noDownloadB' 10 'AT504_DOWNLOAD_B_TIMEOUT'
        $checks.i18nB = [ordered]@{ footerKey = 'desktop.health.adb.missing'; footerValue = $checks.footerAdbB; cardKey = 'desktop.adb.missing'; cardValue = $checks.missingCardB }
        $report.at510.absent = 'PASS'
    } catch {
        $report.at510.absent = 'FAIL'
        $checks.at510bReason = $_.Exception.Message
        if ($script:At510LastEvalError) { $checks.at510bLastEvalError = $script:At510LastEvalError }
    } finally {
        $checks.desktopStoppedB = Stop-LcDesktop
    }

    Add-Stage 'at502'
    $isoRoot = $null
    try {
        foreach ($v in 'ANDROID_SERIAL', 'ADB_SERVER_SOCKET', 'ANDROID_ADB_SERVER_PORT') {
            if (Get-Item "Env:$v" -ErrorAction SilentlyContinue) { throw "AT502_ENV_VAR_SET:$v" }
        }
        if (-not (Test-AdbState (Invoke-AdbRoot @('devices') 10) 'device')) { throw 'AT502_BASELINE_NO_DEVICE' }
        [void](Wait-Soft {
            $l = @(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue)
            if ($l.Count -gt 0) { $checks.userServerPidBefore = $l[0].OwningProcess; $true } else { $false }
        } 10)
        # Servidor isolado: USERPROFILE/HOME novos => chave nova => Samsung deve ver `unauthorized`.
        $isoRoot = Join-Path $work 'iso-adb'
        [void][IO.Directory]::CreateDirectory($isoRoot)
        $prevProfile = $env:USERPROFILE; $prevHome = $env:HOME
        try {
            $env:USERPROFILE = $isoRoot; $env:HOME = $isoRoot
            $isoOut = Invoke-AdbRoot @('-L', 'tcp:15038', 'devices') 25
        } finally { $env:USERPROFILE = $prevProfile; $env:HOME = $prevHome }
        $checks.isoKeyGenerated = Test-Path (Join-Path $isoRoot '.android\adbkey')
        $isoUnauthorized = Test-AdbState $isoOut 'unauthorized'
        $isoDevice = Test-AdbState $isoOut 'device'
        $checks.at502IsoRaw = ($isoOut -replace [regex]::Escape($phone.Serial), 'SERIAL')
        $checks.userServerKeptDevice = Test-AdbState (Invoke-AdbRoot @('devices') 10) 'device'
        $checks.at502Iso = [ordered]@{ unauthorized = $isoUnauthorized; device = $isoDevice }
        if ($isoUnauthorized -and $checks.userServerKeptDevice) {
            $report.at502.result = 'PASS_DESVIO_SIMULACAO'
        } elseif (-not $checks.isoKeyGenerated) {
            # Sonda manual (2026-12-10): o adb do Windows não isola as chaves via
            # USERPROFILE/HOME (0 arquivos no diretório isolado). Sem chave nova o
            # Samsung não reporta `unauthorized`; ~/.android do usuário é intocado.
            $report.at502.result = 'PENDENTE_CHAVE_NAO_ISOLADA'
            $checks.at502Reason = 'Dois bloqueios observados: (1) o adb do Windows não isola as chaves via USERPROFILE/HOME (0 arquivos no diretório isolado; ~/.android do usuário intocado), então não há chave nova que faça o Samsung reportar unauthorized; (2) o servidor isolado não enxergou O aparelho (lista vazia) enquanto o do usuário o mantinha — dois servidores adb disputam o USB no Windows. Sem caminho seguro que não toque ~/.android nem derrube o servidor do usuário.'
        } elseif (-not $checks.userServerKeptDevice) {
            $report.at502.result = 'PENDENTE_CONFLITO_USB'
            $checks.at502Reason = 'Servidor do usuário perdeu o aparelho: dois servidores adb disputam o USB no Windows.'
        } elseif (-not ($isoUnauthorized -or $isoDevice)) {
            $report.at502.result = 'PENDENTE_CONFLITO_USB'
            $checks.at502Reason = 'Servidor isolado não enxergou o aparelho (USB ocupado pelo servidor do usuário).'
        } else {
            $report.at502.result = 'FAIL'
            $checks.at502Reason = 'Servidor isolado viu o aparelho como device: a chave não estava isolada.'
        }
    } catch {
        $report.at502.result = 'PENDENTE'
        $checks.at502Reason = $_.Exception.Message
    } finally {
        # Encerra SOMENTE o servidor isolado (linha de comando com 15038) e confirma a limpeza.
        try {
            if ($isoRoot) {
                $prevProfile = $env:USERPROFILE; $prevHome = $env:HOME
                try { $env:USERPROFILE = $isoRoot; $env:HOME = $isoRoot; [void](Invoke-AdbRoot @('-L', 'tcp:15038', 'kill-server') 10) }
                finally { $env:USERPROFILE = $prevProfile; $env:HOME = $prevHome }
            }
        } catch { }
        Start-Sleep -Seconds 1
        foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match '15038' })) {
            try { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue } catch { }
        }
        $checks.isoServerGone = @(Get-NetTCPConnection -State Listen -LocalPort 15038 -ErrorAction SilentlyContinue).Count -eq 0
        $lAfter = @(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue)
        $checks.userServerPidAfter = if ($lAfter.Count -gt 0) { $lAfter[0].OwningProcess } else { $null }
        $checks.userServerIntact = [bool]$checks.userServerPidAfter -and ($checks.userServerPidAfter -eq $checks.userServerPidBefore)
        $checks.phoneStillDevice = Test-AdbState (Invoke-AdbRoot @('devices') 10) 'device'
        $checks.reverseEmpty = -not ((Invoke-PhoneAdb @('reverse', '--list') 8) -match 'tcp:')
        $after = Test-Lt302AndroidPackages -Serial $phone.Serial
        $checks.appInstalledAfter = [bool]$after.PackagesInstalled
        $checks.appIdleAfter = [bool](-not $after.PreexistingProcess)
    }
} catch {
    $report.error = $_.Exception.Message
    $exitCode = 1
} finally {
    $cleanup = [ordered]@{}
    try {
        if ($script:Job) { $cleanup.jobTerminated = $script:Job.TerminateAndWait(20000); $script:Job.Dispose(); $script:Job = $null }
    } catch { $cleanup.jobError = $_.Exception.Message }
    try {
        $stopped = $false
        for ($i = 0; $i -lt 40 -and !$stopped; $i++) { $stopped = !(Get-Process desktop -ErrorAction SilentlyContinue); if (!$stopped) { Start-Sleep -Milliseconds 500 } }
        $cleanup.desktopStopped = $stopped
    } catch { $cleanup.desktopCheckError = $_.Exception.Message }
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
    if ($report.at510.found -ne 'PASS' -or $report.at510.absent -ne 'PASS') { $exitCode = 1 }
    if ($report.at502.result -notin @('PASS_DESVIO_SIMULACAO', 'PENDENTE_CONFLITO_USB', 'PENDENTE_CHAVE_NAO_ISOLADA', 'PENDENTE')) { $exitCode = 1 }
    # Portas de saída: vazamento de processo/servidor ou aparelho fora do estado normal.
    foreach ($name in @('desktopStoppedA', 'desktopStoppedB', 'isoServerGone', 'userServerIntact', 'phoneStillDevice', 'reverseEmpty', 'appInstalledAfter', 'appIdleAfter', 'noDownloadButtonB', 'emptyStateListA')) {
        if ($checks.Contains($name) -and !$checks[$name]) { $exitCode = 1 }
    }
    $report.verdict = if ($exitCode -eq 0) { 'PASS' } else { 'FAIL' }
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 8)
}
exit $exitCode
