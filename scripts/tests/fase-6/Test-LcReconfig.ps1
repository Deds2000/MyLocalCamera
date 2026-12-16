# Test-LcReconfig.ps1 — F6-T02: troca de câmera/resolução/fps sem derrubar a conexão (Samsung real + desktop real).
# Caso A implementado (toque no celular via CDP + logcat + contador de quadros).
# Casos B–F exigem send_camera_set (F6-T03): stub SKIPPED_REQUIRES_T03 por enquanto.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Serial só com 4 caracteres (comum).
param([string[]]$Case = @('A', 'B', 'C', 'D', 'E', 'F'),
    [string]$EvidencePath = (Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T02\reconfig.json'),
    [int]$DeadlineSeconds = 480)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
# A init do comum cria $clock próprio e $script:LcDeadlineSeconds=[int]::MaxValue; o harness assume o controle:
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root

# Toca no botão da UI do celular pelo texto (pt-BR e en; receita 5.3 do F6-GUIA).
# Devolve 'CLICKED' | 'NOT_FOUND' | 'DISABLED' (ou lança erro de CDP).
function Invoke-CameraTap([string[]]$Textos) {
    $parts = ($Textos | ForEach-Object { "'" + $_ + "'" }) -join ','
    $js = "(() => { const b = [...document.querySelectorAll('button, [role=radio], [role=tab]')].find(e => [$parts].includes((e.textContent || '').trim())); if (!b) return 'NOT_FOUND'; if (b.disabled) return 'DISABLED'; b.click(); return 'CLICKED'; })()"
    return Invoke-Phone $js
}

# Caso A (Passo 5 do cartão): troca de câmera pelo toque no celular.
# Critério: STREAM_CONFIG com a face nova no logcat e contador de quadros subindo >= 30.
function Invoke-CaseA {
    [void](Invoke-PhoneAdb @('logcat', '-c') 8)                      # limpa o buffer (padrão dos harnesses F5)
    $f0 = Get-Frames
    $tap = Invoke-CameraTap @('Frontal', 'Front')
    if ($tap -ne 'CLICKED') { throw "A_TAP_FRONT:$tap" }
    # O app loga "STREAM_CONFIG WxH@fps rot=N face=X" na tag StreamSession a cada STREAM_CONFIG enviado.
    Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-t', '300', '-s', 'StreamSession:V') 10) -match 'STREAM_CONFIG .*face=front' } 20 'A_NO_FACE_FRONT'
    Start-Sleep -Seconds 3
    $f1 = Get-Frames
    $passFront = ($f1 - $f0) -ge 30                                  # contador subiu >= 30
    # Volta ao base (Traseira): informativo — não reprova o caso A, mas registra o que aconteceu.
    $tap2 = Invoke-CameraTap @('Traseira', 'Back')
    $faceBack = $false; $f2 = $f1; $deltaBack = 0
    if ($tap2 -eq 'CLICKED') {
        try {
            Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-t', '300', '-s', 'StreamSession:V') 10) -match 'STREAM_CONFIG .*face=back' } 20 'A_NO_FACE_BACK'
            $faceBack = $true; Start-Sleep -Seconds 3; $f2 = Get-Frames; $deltaBack = $f2 - $f1
        } catch { $faceBack = $false }
    }
    $report.cases.A = [ordered]@{
        status = $(if ($passFront) { 'PASS' } else { 'FAIL' })
        framesBefore = $f0; framesAfter = $f1; delta = ($f1 - $f0)
        faceFrontSeen = $true; returnTap = $tap2; faceBackSeen = $faceBack
        framesReturn = $f2; deltaBack = $deltaBack
    }
}

$report = [ordered]@{ task = 'F6-T02'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    Start-LcF6Session | Out-Null
    # Listener de STATE (receita 5.2 — literal): os casos B–F medem por aqui depois do F6-T03.
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    Start-PhoneCdp
    # Primeiro plano: cold start cai na PermissionsScreen (permissionsDone=false; PERMISSIONS_DONE só
    # sai do botão "Continuar"/"Continue" — PermissionsScreen.tsx:92). Com as permissões já concedidas
    # (pm grant) o botão habilita. Aguarda a página do WebView (Capacitor serve http://localhost).
    Wait-Until {
        try {
            $r = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3
            @($r | Where-Object { $_.type -eq 'page' -and $_.url -match '^https?://localhost' }).Count -gt 0
        } catch { $false }
    } 30 'F6_PHONE_WEBVIEW_PAGE'
    $cont = Invoke-Phone "(() => { const b = [...document.querySelectorAll('button')].find(e => ['Continuar','Continue'].includes((e.textContent || '').trim())); if (!b) return 'NOT_PRESENT'; if (b.disabled) return 'DISABLED'; b.click(); return 'CLICKED'; })()"
    $report.checks.permissionsScreen = $cont
    if ($cont -eq 'DISABLED') { throw 'F6_PERMISSIONS_DISABLED' }
    Wait-Until { Invoke-Phone "!![...document.querySelectorAll('button, [role=radio], [role=tab]')].find(e => ['Frontal','Traseira','Front','Back'].includes((e.textContent || '').trim()))" } 20 'F6_NO_CAMERA_UI'
    # Sonda do send_camera_set (diagnóstico; Invoke-PreviewJS espera Promise; comando inexistente rejeita com "not found"):
    try {
        $r = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [] }).then(() => true, e => /not found/i.test(String((e && e.message) || e)) ? false : 'ERR')"
        $report.checks.sendCameraSetAvailable = ($r -eq $true)
    } catch { $report.checks.sendCameraSetAvailable = $false }
    foreach ($c in $Case) {
        try {
            if ($c -eq 'A') {
                Invoke-CaseA
            } elseif ($c -in 'B', 'C', 'D', 'E', 'F') {
                $report.cases.$c = @{ status = 'SKIPPED_REQUIRES_T03'; skip = 'casos B–F exigem send_camera_set (F6-T03); implementação adiada para a janela pós-T03' }
            } else { throw "CASO_DESCONHECIDO:$c" }
        } catch {
            $msg = [string]$_.Exception.Message; if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
            $report.cases.$c = @{ status = 'FAIL'; error = $msg }
        }
    }
    $statuses = @($report.cases.Values | ForEach-Object { $_.status })
    $report.status = if (($statuses -contains 'FAIL') -or ($Case -contains 'A' -and $report.cases['A'].status -ne 'PASS')) { 'FAIL' } else { 'PASS' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $report.failure = [string]$_.Exception.Message; if ($report.failure.Length -gt 200) { $report.failure = $report.failure.Substring(0, 200) }
    $report.status = 'INCOMPLETE'
} finally {
    # Cleanup com proteção: se falhar, a evidência ainda é gravada.
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    # Checks da sessão (serialShort 4 chars, portas, reverse, noDialog, frames) — receita 5.6.
    if ($script:LcF6 -and $script:LcF6.Checks) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6RECONFIG $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })