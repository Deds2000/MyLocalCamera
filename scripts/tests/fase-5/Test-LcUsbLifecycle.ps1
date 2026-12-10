# Test-LcUsbLifecycle.ps1 — F5-T05: ciclo de vida do reverse e vários aparelhos.
# Estágios: ft509 (real: tela bloqueada + Conectar), at503 (simulação: `adb reconnect`
#   em sessão), ft502 (simulação: 30 reconnects em ~2 min), lt501 (30 ciclos
#   Conectar→vídeo→reconnect, ISOLADO — teto de 10 min do teste; acima => INCOMPLETE).
# IDs marcados S no cartão são SIMULAÇÃO (`adb reconnect` no lugar de puxar o cabo;
# desvio aceito 2026-12-09) — nunca PASS puro. NUNCA digitar PIN/senha do aparelho.
# Execução: padrão = preflight+ft509+at503+ft502 (lt501 = NOT_RUN_ISOLATED);
#   -OnlyLong = preflight+lt501; -OnlyAt503 / -OnlyFt502 = estágio isolado
#   (o `adb reconnect` derruba o transporte USB neste setup — bloqueio de
#   ambiente com 4 confirmações — e o ft502 exige aparelho vivo no início, então
#   at503 e ft502 rodam em invocações separadas, com recuperação do servidor adb
#   entre elas, feita pelo agente). Encerramento gracioso (WM_CLOSE) para o
#   handler Exit (remove_all_at_exit) rodar antes de matar a árvore do job.
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [switch]$OnlyLong,
    [switch]$OnlyAt503,
    [switch]$OnlyReplug,
    [switch]$OnlyFt502,
    [switch]$SkipFt509,
    [int]$DeadlineSeconds = 660
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
if ($OnlyLong) { $script:LcDeadlineSeconds = 780 } else { $script:LcDeadlineSeconds = $DeadlineSeconds }
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('FT05-' + [guid]::NewGuid().ToString('N'))
$evidenceDir = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T05'
$report = [ordered]@{
    task = 'F5-T05'; mode = $(if ($OnlyLong) { 'lt501' } else { 'short' })
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages = [System.Collections.Generic.List[string]]::new()
    checks = [ordered]@{}
    cleanup = $null
}
$checks = $report.checks
$script:Job = $null; $script:StageResults = [ordered]@{}; $phone = $null
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9241
. (Join-Path $Repo 'scripts\tests\fase-4\LcSamsungSession.ps1')
. (Join-Path $PSScriptRoot 'LcUsbLifecycle.Common.ps1')
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'

function Write-StageEvidence([string]$Name, $Stage) {
    Write-Json (Join-Path $evidenceDir "$Name.json") ([ordered]@{
            task = 'F5-T05'; stage = $Name; result = $Stage.result
            finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
            serialShort = $checks.serialShort; buildCommit = $report.buildCommit
            elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
            data = $Stage
        })
}
function Invoke-Ft509 {
    $stage = [ordered]@{ result = 'FAIL'; note = 'FT-5.09 real: tela bloqueada (KEYCODE_SLEEP) + Conectar; nunca digitar PIN/senha.' }
    Add-Stage 'ft509'
    try {
        Start-LcDesktop 'ft509'
        Wait-RowReady 90 'FT509_ROW_TIMEOUT'
        $stage.baselineAwake = [bool](Wait-Soft { Test-ScreenAwake 2 } 10)
        [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', 'KEYCODE_SLEEP') 8)
        $stage.locked = [bool](Wait-Soft { !(Test-ScreenAwake 2) } 15)
        Click-Connect 'ft509'
        $sw = [Diagnostics.Stopwatch]::StartNew(); $stage.outcome = $null
        while ($sw.Elapsed.TotalSeconds -lt 30) {
            $err = $null; try { $err = Invoke-PageJs $script:JsError 'ft509err' 1 } catch { }
            if ($err) { $stage.outcome = 'guidance'; $stage.errorText = $err; break }
            if (Wait-Soft { try { [bool](Invoke-PageJs $script:JsSessionActive 'ft509sess' 1) } catch { $false } } 1) { $stage.outcome = 'openedOverLock'; break }
            Start-Sleep -Milliseconds 400
        }
        if (-not $stage.outcome) {
            try { $stage.finalBadge = Invoke-PageJs "(() => { const b = document.querySelector('[data-testid=usb-device-badge]'); return b ? (b.textContent || '').trim() : null; })()" 'ft509badge' 1 } catch { }
            throw 'FT509_NO_OUTCOME'
        }
        [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP') 8)
        $stage.awakeAfter = [bool](Wait-Soft { Test-ScreenAwake 2 } 15)
        $stage.result = 'PASS'
    } catch {
        $stage.reason = $_.Exception.Message
        try { [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP') 8) } catch { }
    } finally {
        $stage.desktopStopped = Stop-LcDesktop
        try { $stage.exitReverseClean = -not ((Invoke-PhoneAdb @('reverse', '--list') 8) -match 'tcp:') } catch { $stage.exitReverseClean = $null }
        Write-StageEvidence 'ft509' $stage
    }
    return $stage
}
function Invoke-At503 {
    $stage = [ordered]@{ result = 'FAIL'; note = 'AT-5.03 simulação: `adb reconnect` em sessão (desvio aceito 2026-12-09); nunca PASS puro.' }
    Add-Stage 'at503'
    try {
        Start-LcDesktop 'at503'
        Wait-RowReady 90 'AT503_ROW_TIMEOUT'
        Click-Connect 'at503'
        $stage.sessionActive = Wait-SessionActive 30
        if (!$stage.sessionActive) { throw 'AT503_NO_SESSION' }
        [void](Invoke-AdbRoot @('-s', $phone.Serial, 'reconnect') 8)
        # Observação do critério do cartão: "sessão cai limpa, UI 'Reconectando'
        # -> volta ou 'Aparelho removido'". Janela de 75 s cobre o prazo de
        # remoção do app (10 s) e um eventual timeout de sessão; cada marco é
        # registrado com tempo. Bloqueio de ambiente (4 confirmações): neste
        # setup Windows+Samsung o `adb reconnect` não recupera o transporte USB
        # nem derruba o túnel da sessão — os ramos "volta"/"sessão cai limpa"
        # podem não ser observáveis; o ramo "Aparelho removido" é.
        $stage.reconnectingObserved = $false; $stage.removedObserved = $false
        $stage.sessionEndedCleanly = $false; $stage.deviceBackObserved = $false
        $pollSw = [Diagnostics.Stopwatch]::StartNew()
        $poll = 0
        $stage.timeline = @()
        while ($pollSw.Elapsed.TotalSeconds -lt 75 -and -not ($stage.sessionEndedCleanly -and ($stage.deviceBackObserved -or $stage.removedObserved))) {
            $poll++
            $lc = 'CDP_ERR'; try { $lc = Invoke-PageJs $script:JsLifecycle 'at503lc' 1 } catch { }
            if ($lc -eq 'reconnecting' -and !$stage.reconnectingObserved) { $stage.reconnectingObserved = $true; $stage.reconnectingMs = [int]$pollSw.Elapsed.TotalMilliseconds }
            if ($lc -eq 'removed' -and !$stage.removedObserved) { $stage.removedObserved = $true; $stage.removedMs = [int]$pollSw.Elapsed.TotalMilliseconds }
            if (!$stage.sessionEndedCleanly) {
                try { if (Invoke-PageJs $script:JsSessionEnded 'at503end' 1) { $stage.sessionEndedCleanly = $true; $stage.sessionEndedMs = [int]$pollSw.Elapsed.TotalMilliseconds } } catch { }
            }
            $devState = $null; $rowText = $null
            $wantEntry = (($poll % 5) -eq 0 -or $poll -le 3)
            if ($wantEntry) {
                # Diagnóstico: estado do adb + texto das linhas USB (lista
                # montada? linha fantasma? aparelho ainda no tracker?).
                try {
                    $dout = Invoke-AdbRoot @('devices') 6
                    if (Test-AdbState $dout 'device') { $devState = 'device' } elseif ($dout -match [regex]::Escape($phone.Serial)) { $devState = 'presente-estado-estranho' } else { $devState = 'ausente' }
                } catch { $devState = 'adb_err' }
                try { $rowText = Invoke-PageJs "(() => { const rows = [...document.querySelectorAll('[data-testid=usb-device-row], [data-testid=usb-lifecycle-row]')]; return rows.map((r) => (r.textContent || '').replace(/\s+/g, ' ').slice(0, 60)).join(' | ') || 'nenhuma-linha'; })()" 'at503rows' 1 } catch { $rowText = 'CDP_ERR' }
                $stage.timeline += [pscustomobject]@{ t = [int]$pollSw.Elapsed.TotalMilliseconds; lc = $lc; dev = $devState; rows = $rowText }
            }
            if (($poll % 10) -eq 0 -and !$stage.deviceBackObserved) {
                try { if (Test-AdbState (Invoke-AdbRoot @('devices') 6) 'device') { $stage.deviceBackObserved = $true; $stage.deviceBackMs = [int]$pollSw.Elapsed.TotalMilliseconds } } catch { }
            }
            Start-Sleep -Milliseconds 350
        }
        $stage.deviceRecovered = [bool]($stage.deviceBackObserved -or (Wait-Soft { try { Test-AdbState (Invoke-AdbRoot @('devices') 6) 'device' } catch { $false } } 15))
        $stage.uiRecovered = $false
        if ($stage.deviceRecovered) {
            $stage.uiRecovered = [bool](Wait-Soft { try { [bool](Invoke-PageJs $script:JsRowReady 'at503ui' 1) } catch { $false } } 15)
        }
        $stage.criterionBranch = if ($stage.deviceRecovered -and $stage.uiRecovered) { 'volta' } elseif ($stage.removedObserved) { 'removido' } else { 'nenhum' }
        if ($stage.sessionEndedCleanly -and $stage.uiRecovered -and $stage.deviceRecovered) {
            $stage.result = 'PASS_DESVIO_SIMULACAO'
        } elseif ($stage.reconnectingObserved -and $stage.criterionBranch -ne 'nenhum') {
            # Ramo do critério verificado no aparelho; os fragmentos restantes
            # ("sessão cai limpa"/"volta") ficam bloqueados pelo ambiente.
            $stage.result = 'PARCIAL_DESVIO_SIMULACAO'
            $stage.blockedBy = 'ambiente: `adb reconnect` não recupera o transporte USB nem derruba o túnel da sessão neste setup Windows+Samsung; "sessão cai limpa"/"volta" não observáveis'
        } else {
            $stage.reason = 'UI não mostrou Reconectando nem Aparelho removido'
        }
    } catch { $stage.reason = $_.Exception.Message }
    finally {
        $stage.desktopStopped = Stop-LcDesktop
        try { $stage.exitReverseClean = -not ((Invoke-PhoneAdb @('reverse', '--list') 8) -match 'tcp:') } catch { $stage.exitReverseClean = $null }
        Write-StageEvidence 'at503' $stage
    }
    return $stage
}
$script:Diag = [Collections.Generic.List[string]]::new()
# Diagnóstico por ~1 s até o chip AO VIVO: estado da UI, reverse e processo do app (fora do repo).
function Watch-Session([string]$Label, [int]$Seconds) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        $ui = 'ERR'; try { $ui = Invoke-PageJs "(() => JSON.stringify({live: !!document.querySelector('[data-testid=preview-live-chip]'), canvas: !!document.querySelector('[data-testid=preview-canvas]'), st: [...document.querySelectorAll('[data-testid^=preview-]')].map(e=>e.dataset.testid).filter(x=>!x.includes('chip')).join(','), err: (document.querySelector('[data-testid=usb-connect-error]')||{}).textContent||null, spin: !!document.querySelector('[data-testid^=usb-connecting-]')}))()" 'diag' 1 } catch { }
        $rev = 'ERR'; try { $rev = ((Invoke-PhoneAdb @('reverse', '--list') 5) -replace '\s+', ' ').Trim() } catch { }
        $pidOk = $null; try { $pidOk = [bool]((Invoke-PhoneAdb @('shell', 'pidof', 'com.localcamera.app') 5) -match '\d') } catch { }
        $script:Diag.Add(('{0} {1} ui={2} rev=[{3}] pid={4}' -f $Label, [int]$sw.Elapsed.TotalMilliseconds, $ui, $rev, $pidOk))
        if ($ui -match '"live":true') { return $true }
        Start-Sleep -Milliseconds 700
    }
    return $false
}
function Save-Diag([string]$Tag) {
    if (!$env:LC_DIAG_DIR) { return }
    try { (Invoke-PageJs "JSON.stringify(window.__lcEv || null)" 'evRead' 1) | Set-Content -LiteralPath (Join-Path $env:LC_DIAG_DIR "$Tag-events.txt") -Encoding utf8 } catch { }
    $script:Diag | Set-Content -LiteralPath (Join-Path $env:LC_DIAG_DIR "$Tag-ui.txt") -Encoding utf8
    # Só as tags do LocalCamera (filtro do próprio logcat): nada de outros apps.
    try { ((Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamingService:V', 'StreamSession:V', 'StateReducer:V', 'PrimaryConn:V', 'LocalCameraPlugin:V', 'VideoEncoder:V', 'CameraXBackend:V') 20) -split "`r?`n") | Select-Object -Last 200 | ForEach-Object { $_ -replace 'token=[^&\s]+', 'token=<redacted>' } | Set-Content -LiteralPath (Join-Path $env:LC_DIAG_DIR "$Tag-logcat.txt") -Encoding utf8 } catch { }
    try { Get-Content -LiteralPath (Join-Path $work "launcher-$Tag.log") -Tail 250 | ForEach-Object { $_ -replace 'token=[^&\s]+', 'token=<redacted>' } | Set-Content -LiteralPath (Join-Path $env:LC_DIAG_DIR "$Tag-desktop.txt") -Encoding utf8 } catch { }
}
function Invoke-Replug {
    # Cenário do usuário: cabo em uso -> tira -> põe de novo -> clicar Conectar volta a funcionar.
    # Simulação (desvio): `adb reconnect` derruba o transporte; "o cabo voltou" = servidor adb
    # reiniciado (único meio de reenumerar o aparelho neste setup); o tracker do app precisa
    # se recuperar sozinho, a linha voltar a Conectar e a nova sessão exibir vídeo.
    $stage = [ordered]@{ result = 'FAIL'; note = 'Replug: `adb reconnect` + reinício do servidor adb no lugar de tirar/pôr o cabo (desvio); nunca PASS puro.' }
    Add-Stage 'replug'
    try {
        Start-LcDesktop 'replug'
        Wait-RowReady 90 'REPLUG_ROW_TIMEOUT'
        # Diagnóstico: registra os eventos `session://connection` (estado + código; sem token).
        try { $stage.eventHook = Invoke-PageJs "(async () => { const T = window.__TAURI_INTERNALS__; if (!T) return 'no-internals'; window.__lcEv = []; const t0 = performance.now(); const cb = T.transformCallback((e) => { const p = e.payload || {}; window.__lcEv.push(Math.round(performance.now()-t0) + ':' + p.state + ':' + (p.errorCode || '-')); }); await T.invoke('plugin:event|listen', { event: 'session://connection', target: { kind: 'Any' }, handler: cb }); return 'ok'; })()" 'evHook' 1 } catch { $stage.eventHook = 'ERR' }
        Click-Connect 'replug1'
        $stage.firstSession = Watch-Session 'first' 40
        if (!$stage.firstSession) { throw 'REPLUG_NO_SESSION' }
        # Cabo puxado derruba o túnel da sessão: force-stop do app derruba o túnel antes do reconnect.
        [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app') 8)
        [void](Invoke-AdbRoot @('-s', $phone.Serial, 'reconnect') 8)
        $stage.sessionEnded = [bool](Wait-Soft { try { -not [bool](Invoke-PageJs "!!document.querySelector('[data-testid=preview-live-chip]')" 'rpEnd' 1) } catch { $false } } 40)
        $stage.reconnectingObserved = [bool](Wait-Soft { try { (Invoke-PageJs $script:JsLifecycle 'rpLc' 1) -eq 'reconnecting' } catch { $false } } 10)
        # "Cabo volta": reinício do servidor adb (sem outros clientes além do app, cujo tracker se reconecta).
        try { [void](Invoke-AdbRoot @('kill-server') 10) } catch { }
        Start-Sleep -Seconds 2
        try { [void](Invoke-AdbRoot @('start-server') 15) } catch { }
        $stage.deviceBack = [bool](Wait-Soft { try { Test-AdbState (Invoke-AdbRoot @('devices') 6) 'device' } catch { $false } } 30)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $stage.rowReadyAgain = [bool](Wait-Soft { try { [bool](Invoke-PageJs $script:JsRowReady 'rpRow' 1) } catch { $false } } 60)
        $stage.rowReadyMs = [int]$sw.Elapsed.TotalMilliseconds
        if ($stage.rowReadyAgain) {
            Click-Connect 'replug2'
            $stage.secondSession = Watch-Session 'second' 40
            try { $stage.appPidAfter = [bool]((Invoke-PhoneAdb @('shell','pidof','com.localcamera.app') 8) -match '\d') } catch { $stage.appPidAfter = $null }
            try { $stage.diagAfterClick = Invoke-PageJs "(() => JSON.stringify({canvas: !!document.querySelector('[data-testid=preview-canvas]'), empty: !!document.querySelector('[data-testid=preview-empty-state]'), err: (document.querySelector('[data-testid=usb-connect-error]')||{}).textContent||null, rows: [...document.querySelectorAll('[data-testid=usb-device-row],[data-testid=usb-lifecycle-row]')].map(r=>(r.textContent||'').slice(0,80)), body: (document.body.innerText||'').replace(/\\s+/g,' ').slice(0,300)}))()" 'rpDiag' 1 } catch { $stage.diagAfterClick = 'ERR' }
        }
        if ($stage.sessionEnded -and $stage.deviceBack -and $stage.rowReadyAgain -and $stage.secondSession -and $stage.appPidAfter) { $stage.result = 'PASS_DESVIO_SIMULACAO' }
        else { $stage.reason = 'replug incompleto: ver deviceBack/rowReadyAgain/secondSession' }
    } catch { $stage.reason = $_.Exception.Message }
    finally {
        Save-Diag 'replug'
        $stage.desktopStopped = Stop-LcDesktop
        try { $stage.exitReverseClean = -not ((Invoke-PhoneAdb @('reverse', '--list') 8) -match 'tcp:') } catch { $stage.exitReverseClean = $null }
        Write-StageEvidence 'replug' $stage
    }
    return $stage
}
function Invoke-Ft502 {
    $stage = [ordered]@{ result = 'FAIL'; note = 'FT-5.02 simulação: 30 `adb reconnect` (~2 min alvo; tempo real registrado) (desvio aceito); nunca PASS puro.' }
    Add-Stage 'ft502'
    try {
        Start-LcDesktop 'ft502'
        Wait-RowReady 90 'FT502_ROW_TIMEOUT'
        Click-Connect 'ft502'
        $stage.sessionActiveBefore = Wait-SessionActive 30
        $stormSw = [Diagnostics.Stopwatch]::StartNew()
        $stage.cycles = 0; $stage.recovered = 0; $stage.recoveryTimeouts = 0; $stage.reconnectErrors = 0
        $stage.cyclesSessionActive = 0; $stage.uiErrors = 0
        for ($i = 1; $i -le 30; $i++) {
            if ($clock.Elapsed.TotalSeconds -ge ($script:LcDeadlineSeconds - 120)) { $stage.stormTruncatedAt = $i; break }
            try { [void](Invoke-AdbRoot @('-s', $phone.Serial, 'reconnect') 10) } catch { $stage.reconnectErrors++ }
            $stage.cycles = $i
            if (Wait-Soft { Test-AdbState (Invoke-AdbRoot @('devices') 5) 'device' } 5) { $stage.recovered++ } else { $stage.recoveryTimeouts++ }
            try {
                if (Invoke-PageJs $script:JsSessionActive 'ft502sess' 1) { $stage.cyclesSessionActive++ }
                if (!(Invoke-PageJs $script:JsListAlive 'ft502list' 1)) { $stage.uiErrors++ }
            } catch { $stage.uiErrors++ }
        }
        $stage.stormSeconds = [int]$stormSw.Elapsed.TotalSeconds
        # Critério do cartão: "30 `adb reconnect` em 2 min durante a sessão ->
        # sem travar, sem reverse vazado, UI coerente" — NÃO exige recuperação
        # do aparelho. `recoveryAfterStorm` é informativo: com o bloqueio de
        # ambiente (transporte não volta após o 1º reconnect) o ciclo 1 derruba
        # o aparelho e os demais exercitam robustez (comando repetido com
        # aparelho fora, app vivo, UI coerente), não recuperação repetida.
        $stage.uiCoherent = ($stage.uiErrors -eq 0)
        $stage.recoveryAfterStorm = $false
        if (Wait-Soft { try { [bool](Invoke-PageJs $script:JsRowReady 'ft502rec' 1) } catch { $false } } 20) {
            try {
                Click-Connect 'ft502rec'
                $stage.recoveryAfterStorm = Wait-SessionActive 25
            } catch { $stage.recoveryAfterStorm = $false }
        }
        if ($stage.cycles -eq 30 -and $stage.uiCoherent -and !$stage.stormTruncatedAt) {
            $stage.result = 'PASS_DESVIO_SIMULACAO'
            if ($stage.recoveryTimeouts -gt 0) {
                $stage.stormFaithfulness = "aparelho não recuperou em $($stage.recoveryTimeouts)/$($stage.cycles) reconnects (bloqueio de ambiente: transporte USB não volta após \`adb reconnect\` neste setup); vazamento de reverse verificado por processos adb (appAdbConnectZombies) e saída graciosa — checagem no aparelho indisponível com ele fora do adb"
            }
        } else { $stage.reason = 'tempestade incompleta ou UI incoerente' }
    } catch { $stage.reason = $_.Exception.Message }
    finally {
        $stage.desktopStopped = Stop-LcDesktop
        try { $stage.exitReverseClean = -not ((Invoke-PhoneAdb @('reverse', '--list') 8) -match 'tcp:') } catch { $stage.exitReverseClean = $null }
        Write-StageEvidence 'ft502' $stage
    }
    return $stage
}
function Invoke-Lt501 {
    $stage = [ordered]@{ result = 'FAIL'; note = 'LT-5.01 simulação: 30 ciclos Conectar→vídeo→`adb reconnect` dentro de 10 min (desvio aceito); acima => INCOMPLETE.' }
    Add-Stage 'lt501'
    $stage.cycleSeconds = @(); $stage.cycleFailures = 0; $stage.recoveryTimeouts = 0
    try {
        Start-LcDesktop 'lt501'
        Wait-RowReady 90 'LT501_ROW_TIMEOUT'
        $stageSw = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 1; $i -le 30; $i++) {
            if ($stageSw.Elapsed.TotalSeconds -gt 600) { $stage.incompleteAtCycle = $i; break }
            $cSw = [Diagnostics.Stopwatch]::StartNew()
            try {
                Wait-RowReady 20 'LT501_ROW_NOT_READY'
                Click-Connect 'lt501'
                if (!(Wait-SessionActive 25)) { throw 'LT501_SESSION_TIMEOUT' }
                $stage.cycles = $i
                Start-Sleep -Milliseconds 800 # vídeo: alguns frames fluem antes do reconnect
                [void](Invoke-AdbRoot @('-s', $phone.Serial, 'reconnect') 10)
                if (!(Wait-Soft { Test-AdbState (Invoke-AdbRoot @('devices') 5) 'device' } 10)) { $stage.recoveryTimeouts++ }
            } catch {
                $stage.cycleFailures++
                $stage.lastCycleError = $_.Exception.Message
            }
            $stage.cycleSeconds += [int]$cSw.Elapsed.TotalSeconds
        }
        $stage.totalSeconds = [int]$stageSw.Elapsed.TotalSeconds
        if ($stage.incompleteAtCycle) { $stage.result = 'INCOMPLETE' }
        elseif ($stage.cycles -eq 30 -and $stage.cycleFailures -eq 0 -and $stage.recoveryTimeouts -eq 0) { $stage.result = 'PASS_DESVIO_SIMULACAO' }
        else { $stage.result = 'FAIL' }
    } catch {
        $stage.reason = $_.Exception.Message
        if ($stage.cycles -lt 30) { $stage.result = 'INCOMPLETE' }
    } finally {
        $stage.desktopStopped = Stop-LcDesktop
        try { $stage.exitReverseClean = -not ((Invoke-PhoneAdb @('reverse', '--list') 8) -match 'tcp:') } catch { $stage.exitReverseClean = $null }
        Write-StageEvidence 'lt501' $stage
    }
    return $stage
}

$exitCode = 0
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'FT05_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'FT05_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "FT05_PORT_BUSY:$p" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $checks.samsungSelected = $true
    $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4))
    $ss = $checks.serialShort
    $script:JsRowReady = "(() => { const btn = document.querySelector('[data-testid=usb-connect-$ss]'); if (!btn || btn.disabled) return false; const rows = [...document.querySelectorAll('[data-testid=usb-device-row]')]; const row = rows.find(r => (r.textContent || '').includes('$ss')); const b = row ? row.querySelector('[data-testid=usb-device-badge]') : null; return !b || /Pronto|Ready/.test(b.textContent); })()"
    $script:JsClickConnect = "(() => { const b = document.querySelector('[data-testid=usb-connect-$ss]'); if (!b) return 'no-button'; if (b.disabled) return 'disabled'; b.click(); return 'clicked'; })()"
    $script:JsSessionActive = "!!document.querySelector('[data-testid=preview-canvas]')"
    $script:JsSessionEnded = "!!document.querySelector('[data-testid=preview-empty-state]')"
    $script:JsListAlive = "!!document.querySelector('[data-testid=usb-device-list]')"
    $script:JsError = "(() => { const e = document.querySelector('[data-testid=usb-connect-error]'); return e ? (e.textContent || '').trim().slice(0, 160) : null; })()"
    $script:JsLifecycle = "(() => { const g = document.querySelector('[data-testid=usb-lifecycle-row]'); if (g) return /Removido|removed/i.test(g.textContent || '') ? 'removed' : 'reconnecting'; const rows = [...document.querySelectorAll('[data-testid=usb-device-row]')]; return rows.some(r => /Reconectando|Reconnecting/.test(r.textContent || '')) ? 'reconnecting' : null; })()"
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    $checks.appInstalled = [bool]$state.PackagesInstalled
    $checks.appIdle = [bool](-not $state.PreexistingProcess -and $state.SafeToStart)
    if (!$state.PackagesInstalled) { throw 'FT05_APP_MISSING' }
    if ($state.PreexistingProcess) { throw 'FT05_APP_RUNNING' }
    if ((Invoke-PhoneAdb @('reverse', '--list') 10) -match 'tcp:') { throw 'FT05_REVERSE_BASELINE_DIRTY' }
    $checks.reverseBaselineClean = $true
    # Os testes de sessão exigem a tela DESBLOQUEADA (ft509 prova: bloqueada =>
    # am start ok mas sem HELLO => device_locked_or_asleep). Acorda a tela (sem
    # credenciais) e aborta cedo se o Bouncer (PIN/padrão) aparecer: a IA não
    # digita credenciais — decisão mínima: desbloquear o Samsung.
    [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP') 8)
    Start-Sleep -Seconds 1
    if (((Invoke-PhoneAdb @('shell', 'dumpsys', 'window') 10) | Out-String) -match 'mCurrentFocus=.*Bouncer') {
        throw 'FT05_PHONE_LOCKED: desbloqueie a tela do Samsung (a IA não digita PIN/padrão) para os testes de sessão'
    }
    $l = @(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue)
    $checks.userServerPidBefore = if ($l.Count -gt 0) { $l[0].OwningProcess } else { $null }
    if (!$checks.userServerPidBefore) { throw 'FT05_NO_ADB_SERVER' }
    [void][IO.Directory]::CreateDirectory($work)
    Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
    if ($OnlyLong) {
        $script:StageResults.lt501 = Invoke-Lt501
    } elseif ($OnlyReplug) {
        $script:StageResults.replug = Invoke-Replug
        $script:StageResults.at503 = 'NOT_RUN'; $script:StageResults.ft502 = 'NOT_RUN'
        $script:StageResults.ft509 = 'SKIPPED_REUSED_EVIDENCE'; $script:StageResults.lt501 = 'NOT_RUN_ISOLATED'
    } elseif ($OnlyAt503) {
        # Isolado: o `adb reconnect` derruba o transporte USB (bloqueio de
        # ambiente) e o ft502 exige aparelho vivo no início — estágios em
        # invocações separadas, com recuperação do servidor adb entre elas
        # (feita pelo agente em servidor ocioso; desvio documentado).
        $script:StageResults.at503 = Invoke-At503
        $script:StageResults.ft502 = 'NOT_RUN'
        $script:StageResults.ft509 = 'SKIPPED_REUSED_EVIDENCE'
        $script:StageResults.lt501 = 'NOT_RUN_ISOLATED'
    } elseif ($OnlyFt502) {
        $script:StageResults.ft502 = Invoke-Ft502
        $script:StageResults.at503 = 'NOT_RUN'
        $script:StageResults.ft509 = 'SKIPPED_REUSED_EVIDENCE'
        $script:StageResults.lt501 = 'NOT_RUN_ISOLATED'
    } else {
        # ft509 BLOQUEIA a tela e roda por último: os testes de sessão
        # (at503/ft502) exigem a tela desbloqueada; ft509 primeiro travaria os
        # demais num Samsung com bloqueio seguro (a IA não digita PIN).
        $script:StageResults.at503 = Invoke-At503
        $script:StageResults.ft502 = Invoke-Ft502
        if ($SkipFt509) {
            # Reutiliza a evidência FT-5.09 já gravada (PASS no run anterior):
            # reexecutá-lo travaria a tela do Samsung e a IA não digita PIN/padrão.
            $checks.ft509Reused = $true
            $script:StageResults.ft509 = 'SKIPPED_REUSED_EVIDENCE'
        } else {
            $script:StageResults.ft509 = Invoke-Ft509
        }
        $script:StageResults.lt501 = 'NOT_RUN_ISOLATED'
    }
} catch {
    $report.error = $_.Exception.Message
    $exitCode = 1
} finally {
    $cleanup = [ordered]@{}
    try {
        if ($script:Job) { $cleanup.jobTerminated = $script:Job.TerminateAndWait(15000); $script:Job.Dispose(); $script:Job = $null }
    } catch { $cleanup.jobError = $_.Exception.Message }
    try {
        $stopped = $false
        for ($i = 0; $i -lt 30 -and !$stopped; $i++) { $stopped = !(Get-Process desktop -ErrorAction SilentlyContinue); if (!$stopped) { Start-Sleep -Milliseconds 500 } }
        $cleanup.desktopStopped = $stopped
    } catch { $cleanup.desktopCheckError = $_.Exception.Message }
    try {
        if ($phone) {
            $rev = Invoke-PhoneAdb @('reverse', '--list') 8
            $cleanup.reverseLeakedByApp = [bool]($rev -match 'tcp:')
            if ($cleanup.reverseLeakedByApp) { [void](Invoke-PhoneAdb @('reverse', '--remove', 'tcp:48650') 8) }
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
        $adbProcs = @(Get-CimInstance Win32_Process -Filter "Name='adb.exe'" -ErrorAction SilentlyContinue)
        $cleanup.appAdbTrackDevices = @($adbProcs | Where-Object { $_.CommandLine -match 'track-devices' }).Count
        $cleanup.appAdbConnectZombies = @($adbProcs | Where-Object { $_.CommandLine -match 'am start|reverse tcp' }).Count
    } catch { $cleanup.adbProcError = $_.Exception.Message }
    try {
        $lAfter = @(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue)
        $cleanup.userServerIntact = [bool]$lAfter.Count -and ($lAfter[0].OwningProcess -eq $checks.userServerPidBefore)
        # replug reinicia o servidor adb de propósito (simulação de "cabo volta").
        if ($OnlyReplug) { $cleanup.userServerIntact = [bool]$lAfter.Count; $cleanup.userServerRestartedByReplug = $true }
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
    # Critérios de saída por estágio.
    foreach ($name in $script:StageResults.Keys) {
        $r = $script:StageResults[$name]
        if ($r -is [string]) { continue } # NOT_RUN_ISOLATED
        if ($name -eq 'ft509' -and $r.result -ne 'PASS') { $exitCode = 1 }
        if ($name -in @('at503', 'ft502', 'lt501', 'replug') -and $r.result -ne 'PASS_DESVIO_SIMULACAO') { $exitCode = 1 }
        if (-not $r.desktopStopped) { $exitCode = 1 }
        if ($null -ne $r.exitReverseClean -and -not $r.exitReverseClean) { $exitCode = 1 }
    }
    foreach ($name in @('desktopStopped', 'appIdle', 'appInstalled', 'phoneStillDevice', 'reverseEmpty', 'userServerIntact', 'workRemoved')) {
        if ($cleanup.Contains($name) -and -not $cleanup[$name]) { $exitCode = 1 }
    }
    if ($cleanup.Contains('appAdbTrackDevices') -and $cleanup.appAdbTrackDevices -gt 1) { $exitCode = 1 }
    if ($cleanup.Contains('appAdbConnectZombies') -and $cleanup.appAdbConnectZombies -gt 0) { $exitCode = 1 }
    $hasIncomplete = @($script:StageResults.Values | Where-Object { $_ -isnot [string] -and $_.result -eq 'INCOMPLETE' }).Count -gt 0
    $hasParcial = @($script:StageResults.Values | Where-Object { $_ -isnot [string] -and $_.result -eq 'PARCIAL_DESVIO_SIMULACAO' }).Count -gt 0
    $verdict = if ($exitCode -eq 0) { 'PASS' } elseif ($hasIncomplete) { 'INCOMPLETE' } elseif ($hasParcial) { 'PARCIAL' } else { 'FAIL' }
    $report.verdict = $verdict
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    Write-Json (Join-Path $evidenceDir 'summary.json') $report
    Write-Host ($report | ConvertTo-Json -Depth 10)
}
exit $exitCode
