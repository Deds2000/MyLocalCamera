# Test-LcSetReconcile.ps1 — F6-T03: SET PC→celular com reconciliação (Samsung real + desktop real).
# AT-6.03: mesma opção nos dois lados (5 rodadas: send_camera_set + toque em Espelho convergem).
# IT-6.04: SET durante reconexão (force-stop → no_active_session → reconectar → 1º STATE coerente).
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Serial só com 4 caracteres (comum).
param([string]$EvidencePath = (Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T03\set-reconcile.json'),
    [int]$DeadlineSeconds = 360)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
# A init do comum cria $clock próprio e $script:LcDeadlineSeconds=[int]::MaxValue; o harness assume o controle:
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root

# Espelho no celular: clica ou lê aria-pressed (pt-BR e en; receita 5.3 do F6-GUIA).
# IIFE obrigatório: Runtime.evaluate do CDP não aceita `return` de topo (SyntaxError → null).
function Invoke-MirrorPhone([switch]$Read) {
    $find = "[...document.querySelectorAll('button')].find(e => ['Espelho','Mirror'].includes((e.textContent || '').trim()))"
    if ($Read) {
        return Invoke-Phone "(() => { const b = $find; if (!b) return 'NOT_FOUND'; return String(b.getAttribute('aria-pressed')); })()"
    }
    return Invoke-Phone "(() => { const b = $find; if (!b) return 'NOT_FOUND'; b.click(); return 'CLICKED'; })()"
}

# Entra na UI de streaming do celular: clica Continuar quando a PermissionsScreen
# renderizar e conclui quando o Espelho existir. A consulta única logo após o
# page load podia acontecer antes do primeiro render (run-4: cont2 NOT_PRESENT
# com o app ainda iniciando → F6_NO_MIRROR_UI). Retorna 'CLICKED' ou 'DIRECT'.
function Enter-PhoneStreamingUi([int]$Seconds = 30) {
    $sawContinuar = $false
    $disabledSince = -1
    $hard = [Diagnostics.Stopwatch]::StartNew()
    while ($hard.Elapsed.TotalSeconds -lt $Seconds) {
        $r = $null
        try {
            $r = Invoke-Phone "(() => {
                const btns = [...document.querySelectorAll('button')];
                const mir = btns.find(e => ['Espelho','Mirror'].includes((e.textContent || '').trim()));
                if (mir) return 'MIRROR';
                const cont = btns.find(e => ['Continuar','Continue'].includes((e.textContent || '').trim()));
                if (!cont) return 'PENDING';
                if (cont.disabled) return 'DISABLED';
                cont.click();
                return 'CLICKED';
            })()"
        } catch { $r = 'CDP_ERROR' }   # WebView em transição (app reiniciando): tenta de novo
        # Continuar DESABILITADO é transitório no cold start (permissões ainda
        # inicializando — run-5: 1 btn no DOM enquanto a sessão do app subia);
        # só é bloqueio real se persistir por 10 s.
        if ($r -eq 'DISABLED') {
            if ($disabledSince -lt 0) { $disabledSince = $hard.Elapsed.TotalSeconds }
            elseif ($hard.Elapsed.TotalSeconds - $disabledSince -gt 10) { throw 'F6_PERMISSIONS_DISABLED' }
        }
        else { $disabledSince = -1 }
        if ($r -eq 'CLICKED') { $sawContinuar = $true }
        if ($r -eq 'MIRROR') { if ($sawContinuar) { return 'CLICKED' } return 'DIRECT' }
        Start-Sleep -Milliseconds 750
    }
    throw 'F6_NO_STREAMING_UI'
}

# Estado do espelho no último STATE do PC ("true"/"false"/"null").
function Get-LastStateMirror {
    $r = Invoke-Pc "JSON.stringify((((window.__lcStates.at(-1) || {}).s || {}).presentation || {}).mirror || null)"
    if (-not $r -or $r -eq 'null') { return 'null' }
    $o = $r | ConvertFrom-Json
    if ($null -eq $o.back) { return 'null' }
    if ($o.back) { return 'true' } else { return 'false' }
}

$report = [ordered]@{ task = 'F6-T03'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    Start-LcF6Session | Out-Null
    # Get-PackageProcessId (F3T11Disconnect.ps1:168) lê $phone.Serial do escopo dinâmico do
    # chamador — sem isto, os Wait-Until inline abaixo veem $phone nulo (IT604_NO_APP_PID falso).
    $phone = $script:LcF6.Phone
    # Listeners (receita 5.2): STATE e conexão.
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    Invoke-Pc @'
(() => {
  window.__lcConnections = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcConnections.push({ t: Date.now(), s: e.payload.state, c: e.payload.errorCode || null }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://connection', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    Start-PhoneCdp
    # Atravessa a tela de permissões do cold start (mesmo passo do Test-LcReconfig).
    Wait-Until {
        try {
            $r = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3
            @($r | Where-Object { $_.type -eq 'page' -and $_.url -match '^https?://localhost' }).Count -gt 0
        } catch { $false }
    } 30 'F6_PHONE_WEBVIEW_PAGE'
    $report.checks.permissionsScreen = Enter-PhoneStreamingUi 30

    # ---------- AT-6.03: 5 rodadas, mesma opção nos dois lados ----------
    $rounds = @()
    $atPass = $true
    for ($i = 1; $i -le 5; $i++) {
        Invoke-Pc "window.__lcStates.length = 0" | Out-Null
        $send = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: 'presentation.mirror.back', value: true }] }).then(() => 'SENT', e => 'ERR:' + String((e && e.message) || e))"
        $tap = Invoke-MirrorPhone   # sem esperar o SET convergir: o toque vai imediatamente atrás
        Start-Sleep -Milliseconds 2500
        $stateMirror = Get-LastStateMirror
        $pressed = Invoke-MirrorPhone -Read
        $roundPass = ($send -eq 'SENT') -and ($tap -eq 'CLICKED') -and ($stateMirror -eq $pressed) -and ($stateMirror -in 'true', 'false')
        $rounds += [ordered]@{ round = $i; send = $send; tap = $tap; stateMirror = $stateMirror; pressed = [string]$pressed; pass = $roundPass }
        if (-not $roundPass) { $atPass = $false }
    }
    $report.cases.AT603 = [ordered]@{ status = $(if ($atPass) { 'PASS' } else { 'FAIL' }); rounds = $rounds }

    # ---------- IT-6.04: SET durante reconexão ----------
    Invoke-Pc "window.__lcStates.length = 0; window.__lcConnections.length = 0" | Out-Null
    [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app') 8)
    $disconnected = Wait-Until {
        $c = Invoke-Pc "JSON.stringify(window.__lcConnections || [])"
        ($c | ConvertFrom-Json) | Where-Object { $_.s -and $_.s -ne 'streaming' } | Select-Object -First 1
    } 15 'IT604_NO_DISCONNECT_EVENT'
    Start-Sleep -Milliseconds 500   # margem: o evento de desconexão pode sair antes do registro liberar a sessão
    $rej = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: 'presentation.mirror.back', value: true }] }).then(() => 'ACCEPTED', e => String((e && e.message) || e))"
    # Reconecta: o adb_connect faz deep-link do app; o cold start cai de novo na PermissionsScreen
    # e o WebView ganha um pid novo (o CDP do celular precisa ser re-encaminhado).
    Invoke-Pc "window.__lcStates.length = 0" | Out-Null
    Invoke-Pc "(() => { window.__lcConnectError = null; window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$($script:LcF6.SerialShort)' }).catch(e => { window.__lcConnectError = String((e && e.message) || e); }); return true; })()" | Out-Null
    Wait-Until { try { [bool](Get-PackageProcessId 'com.localcamera.app') } catch { $false } } 30 'IT604_NO_APP_PID'
    Start-PhoneCdp
    Wait-Until {
        try {
            $r = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3
            @($r | Where-Object { $_.type -eq 'page' -and $_.url -match '^https?://localhost' }).Count -gt 0
        } catch { $false }
    } 30 'F6_PHONE_WEBVIEW_PAGE'
    $report.checks.permissionsScreenReconnect = Enter-PhoneStreamingUi 30
    Wait-Until { (Invoke-Pc "window.__lcStates.length") -gt 0 } 45 'IT604_NO_RECONNECT_STATE'
    Start-Sleep -Seconds 2
    $firstMirror = Get-LastStateMirror
    $pressed2 = [string](Invoke-MirrorPhone -Read)
    $itPass = ($rej -eq 'no_active_session') -and ($firstMirror -eq $pressed2) -and ($firstMirror -in 'true', 'false')
    $report.cases.IT604 = [ordered]@{ status = $(if ($itPass) { 'PASS' } else { 'FAIL' }); rejection = $rej
        firstStateMirror = $firstMirror; phonePressedAfterReconnect = $pressed2 }

    $report.status = if ($atPass -and $itPass) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $msg = [string]$_.Exception.Message
    if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
    $report.failure = $msg
    $report.status = 'INCOMPLETE'
    # Diagnóstico pós-falha (o desktop ainda está vivo — o cleanup só roda no
    # finally): erro real do adb_connect + testids da UI (home vs streaming).
    try { $report.checks.connectError = Invoke-Pc "window.__lcConnectError" } catch { $report.checks.connectError = 'UNREADABLE' }
    try { $report.checks.uiTestids = Invoke-Pc "[...new Set([...document.querySelectorAll('[data-testid]')].map(e => e.getAttribute('data-testid')))].join(',')" } catch { $report.checks.uiTestids = 'UNREADABLE' }
    try { $report.checks.phoneDom = Invoke-Phone "document.querySelectorAll('button').length + ' btns: ' + [...document.querySelectorAll('[data-testid]')].map(e => e.getAttribute('data-testid')).join(',')" } catch { $report.checks.phoneDom = 'UNREADABLE' }
} finally {
    # Cleanup com proteção: se falhar, a evidência ainda é gravada.
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($script:LcF6 -and $script:LcF6.Checks) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6SETREC $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
