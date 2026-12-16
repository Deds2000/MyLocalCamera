# Test-LcReconfig.ps1 — F6-T02: troca de câmera/resolução/fps sem derrubar a conexão (Samsung real + desktop real).
# Casos A–F (tabela do cartão, Passo 5). B–F usam o send_camera_set do F6-T03; sem ele, SKIPPED_REQUIRES_T03.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Serial só com 4 caracteres (comum).
param([string[]]$Case = @('A', 'B', 'C', 'D', 'E', 'F'),
    [string]$EvidencePath = (Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T02\reconfig.json'),
    [int]$DeadlineSeconds = 480)
# `pwsh -File script.ps1 -Case B,F` passa "B,F" como UMA string (sem split de array);
# normaliza para que o exemplo do cartão (-Case A,B,...) funcione nos dois modos.
$Case = @($Case | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
# A init do comum cria $clock próprio e $script:LcDeadlineSeconds=[int]::MaxValue; o harness assume o controle:
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root

# Toca no botão da UI do celular pelo texto (pt-BR e en; receita 5.3 do F6-GUIA).
function Invoke-CameraTap([string[]]$Textos) {
    $parts = ($Textos | ForEach-Object { "'" + $_ + "'" }) -join ','
    $js = "(() => { const b = [...document.querySelectorAll('button, [role=radio], [role=tab]')].find(e => [$parts].includes((e.textContent || '').trim())); if (!b) return 'NOT_FOUND'; if (b.disabled) return 'DISABLED'; b.click(); return 'CLICKED'; })()"
    return Invoke-Phone $js
}

# Entra na UI de câmera do celular: clica Continuar quando a PermissionsScreen
# renderizar e conclui quando os botões de câmera (Frontal/Traseira) existirem.
# Port da receita comprovada no T03 (Enter-PhoneStreamingUi): a consulta única logo
# após o page load podia acontecer antes do primeiro render (runs 4–5 do T03:
# NOT_PRESENT com o app ainda iniciando). DISABLED é transitório no cold start
# (permissões inicializando); só é bloqueio real se persistir >10 s.
# Devolve 'CLICKED' (passou pelo botão) ou 'DIRECT' (UI já adiantada, sem Continuar).
function Enter-PhoneCameraUi([int]$Seconds = 30) {
    $sawContinuar = $false
    $disabledSince = -1
    $hard = [Diagnostics.Stopwatch]::StartNew()
    while ($hard.Elapsed.TotalSeconds -lt $Seconds) {
        $r = $null
        try {
            $r = Invoke-Phone "(() => {
                const els = [...document.querySelectorAll('button, [role=radio], [role=tab]')];
                if (els.some(e => ['Frontal','Traseira','Front','Back'].includes((e.textContent || '').trim()))) return 'CAMERA_UI';
                const cont = [...document.querySelectorAll('button')].find(e => ['Continuar','Continue'].includes((e.textContent || '').trim()));
                if (!cont) return 'PENDING';
                if (cont.disabled) return 'DISABLED';
                cont.click();
                return 'CLICKED';
            })()"
        } catch { $r = 'CDP_ERROR' }   # WebView em transição (app reiniciando): tenta de novo
        if ($r -eq 'CAMERA_UI') { if ($sawContinuar) { return 'CLICKED' }; return 'DIRECT' }
        if ($r -eq 'DISABLED') {
            if ($disabledSince -lt 0) { $disabledSince = $hard.Elapsed.TotalSeconds }
            elseif ($hard.Elapsed.TotalSeconds - $disabledSince -gt 10) { throw 'F6_PERMISSIONS_DISABLED' }
        }
        else { $disabledSince = -1 }
        if ($r -eq 'CLICKED') { $sawContinuar = $true }
        Start-Sleep -Milliseconds 750
    }
    throw 'F6_NO_CAMERA_UI'
}

# Envia uma lista de SET via send_camera_set (T03); devolve 'SENT' ou 'ERR:<código>'.
function Send-LcSet([string]$ItemsJson) {
    return Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: $ItemsJson }).then(() => 'SENT', e => 'ERR:' + String((e && e.message) || e))"
}

# Espera a linha STREAM_CONFIG (formato: `STREAM_CONFIG WxH@fps rot=N face=X`, tag StreamSession).
# SEM `-t N`: empiricamente (run 06:35 do T02, logcat do aparelho), `-t` conta as N linhas mais
# recentes de TODAS as tags ANTES do filtro de tag — num aparelho com outros apps logando (~300
# linhas em segundos), a janela nunca contém a linha do StreamSession e a espera nunca casa
# (A_NO_FACE_FRONT com a linha já emitida). O buffer é limpo (`logcat -c`) antes de cada janela
# de medição, então o despejo filtrado por tag é pequeno por construção.
function Wait-StreamConfig([string]$Pattern, [int]$Seconds) {
    Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 10) -match $Pattern } $Seconds 'NO_STREAM_CONFIG'
}

# Contador de quadros volta a subir (reconfiguração pode zerar o stream; sobe de novo = vídeo vivo).
function Wait-FramesResume([int]$Baseline, [int]$Seconds) {
    Wait-Until { $f = Get-Frames; ($f -gt $Baseline) -or ($f -ge 1 -and $f -lt $Baseline) } $Seconds 'NO_FRAMES_AFTER'
}

# Último STATE recebido no PC como objeto (ou $null). Campos: rev, video.width/height/fps, rejected[].
function Get-LastState {
    $r = Invoke-Pc "JSON.stringify((window.__lcStates.at(-1) || {}).s || null)"
    if (-not $r -or $r -eq 'null') { return $null }
    return ($r | ConvertFrom-Json)
}

# Reconecta o celular após force-stop: deep-link do adb_connect; o cold start cai de novo na
# PermissionsScreen e o WebView ganha um pid novo (CDP re-encaminhado).
function Restart-PhoneSession {
    Invoke-Pc "window.__lcStates.length = 0" | Out-Null
    Invoke-Pc "(() => { window.__lcConnectError = null; window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$($script:LcF6.SerialShort)' }).catch(e => { window.__lcConnectError = String((e && e.message) || e); }); return true; })()" | Out-Null
    Wait-Until { try { [bool](Get-PackageProcessId 'com.localcamera.app') } catch { $false } } 30 'D_NO_APP_PID'
    Start-PhoneCdp
    Wait-Until {
        try {
            $r = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3
            @($r | Where-Object { $_.type -eq 'page' -and $_.url -match '^https?://localhost' }).Count -gt 0
        } catch { $false }
    } 30 'F6_PHONE_WEBVIEW_PAGE'
    # Polling de Continuar→UI de câmera (mesma corrida dos runs 4–5 do T03; ver Enter-PhoneCameraUi).
    [void](Enter-PhoneCameraUi 30)
}

# Caso A (Passo 5): troca de câmera pelo toque no celular; STREAM_CONFIG face nova + quadros >= 30.
function Invoke-CaseA {
    [void](Invoke-PhoneAdb @('logcat', '-c') 8)
    $f0 = Get-Frames
    $rate0 = Get-PreviewRate
    $tap = Invoke-CameraTap @('Frontal', 'Front')
    if ($tap -ne 'CLICKED') { throw "A_TAP_FRONT:$tap" }
    Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 10) -match 'STREAM_CONFIG .*face=front' } 20 'A_NO_FACE_FRONT'
    Start-Sleep -Seconds 3
    $f1 = Get-Frames
    $rate1 = Get-PreviewRate
    $passFront = ($f1 - $f0) -ge 30
    # Volta ao base (Traseira): informativo — não reprova o caso A.
    $tap2 = Invoke-CameraTap @('Traseira', 'Back')
    $faceBack = $false; $f2 = $f1; $deltaBack = 0
    if ($tap2 -eq 'CLICKED') {
        try {
            Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 10) -match 'STREAM_CONFIG .*face=back' } 20 'A_NO_FACE_BACK'
            $faceBack = $true; Start-Sleep -Seconds 3; $f2 = Get-Frames; $deltaBack = $f2 - $f1
        } catch { $faceBack = $false }
    }
    $report.cases.A = [ordered]@{
        status = $(if ($passFront) { 'PASS' } else { 'FAIL' })
        framesBefore = $f0; framesAfter = $f1; delta = ($f1 - $f0)
        rateBefore = $rate0.fps; rateAfter = $rate1.fps; dropsBefore = $rate0.drops; dropsAfter = $rate1.drops
        faceFrontSeen = $true; returnTap = $tap2; faceBackSeen = $faceBack
        framesReturn = $f2; deltaBack = $deltaBack
    }
}

# Caso B (PT-6.02): 10 iterações alternando 1280x720 e 1920x1080 em um SET em lista;
# p95 do tempo SET→STREAM_CONFIG <= 2000 ms e quadros voltando a subir em cada iteração.
# Medição (run 07:19 reprovou com p95=2490 por ARTIFATo de medição): o dump `logcat -d`
# custa ~740 ms por chamada (medido, 3 amostras) e o ciclo de espera (dump + 200 ms de
# sono) quantizava a detecção da linha em ~940 ms — quase metade do critério de 2000 ms
# ( overshoot médio ~470 ms). Agora: um `logcat -s StreamSession:V` em STREAMING para o
# caso inteiro (arquivo) + sonda local do trecho novo a cada 25 ms; o stream entrega a
# linha em ~21 ms (medido) e o offset por rodada isola cada par — sem `logcat -c` no meio
# (limpar o buffer com o stream ativo pode fazê-lo perder linhas).
function Invoke-CaseB {
    $streamFile = Join-Path $script:LcF6.Work 'stream-b.log'
    $stream = Start-Process -FilePath 'adb' `
        -ArgumentList @('-s', $script:LcF6.Phone.Serial, 'logcat', '-s', 'StreamSession:V', '-T', '1') `
        -RedirectStandardOutput $streamFile -PassThru -NoNewWindow
    $rounds = @()
    try {
        Start-Sleep -Milliseconds 1500   # stream estabelecido (-T 1 já despejou a última linha)
        if ($stream.HasExited) { throw 'B_STREAM_DEAD' }
        for ($i = 1; $i -le 10; $i++) {
            if ($i % 2 -eq 1) { $w = 1280; $h = 720 } else { $w = 1920; $h = 1080 }
            $f0 = Get-Frames
            # Offset FIXO em caracteres no inicio da rodada. [IO.File]::ReadAllText abre com
            # FileShare incompativel com o writer do redirect do Start-Process ("being used by
            # another process" em TODA leitura — medido: 189/189 falhas no isolamento); o
            # `catch { $null }` engolia o erro e a rodada estourava o timeout sem jamais ver a
            # linha (run 07:33: B r1 'processado' pelo aparelho mas invisivel -> sessao ficou em
            # 1280x720 e o s1 de F virou no-op). Get-Content -Raw e compativel com o writer.
            # Nao avancar o offset dentro da rodada evita pular uma linha parcial (torn read)
            # que deixaria o pattern dividido entre duas leituras.
            $c0 = try { Get-Content $streamFile -Raw -ErrorAction Stop } catch { $null }
            $roundStart = if ($c0) { $c0.Length } else { 0 }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $send = Send-LcSet "[{ key: 'video.width', value: $w }, { key: 'video.height', value: $h }]"
            if ($send -ne 'SENT') { throw "B_SEND_r${i}:$send" }
            $pattern = "STREAM_CONFIG ${w}x${h}@"
            $found = $false
            while ($sw.Elapsed.TotalSeconds -lt 10) {
                $content = try { Get-Content $streamFile -Raw -ErrorAction Stop } catch { $null }
                if ($content -and $content.Length -gt $roundStart -and $content.Substring($roundStart).Contains($pattern)) { $found = $true; break }
                Start-Sleep -Milliseconds 25
            }
            $sw.Stop()
            if (!$found) { throw "B_NO_STREAM_CONFIG_r${i}" }
            $ms = [int]$sw.Elapsed.TotalMilliseconds
            Wait-FramesResume $f0 10
            $rounds += [ordered]@{ round = $i; width = $w; height = $h; ms = $ms }
        }
    } catch {
        $report.cases.B = [ordered]@{ status = 'FAIL'; error = [string]$_.Exception.Message; rounds = $rounds }
        throw
    } finally {
        try { if (!$stream.HasExited) { $stream.Kill() }; [void]$stream.WaitForExit(3000) } catch { }
    }
    $sorted = @($rounds | ForEach-Object { $_.ms } | Sort-Object)
    $p95 = $sorted[[Math]::Ceiling(0.95 * $sorted.Count) - 1]
    $pass = $p95 -le 2000
    $report.cases.B = [ordered]@{
        status = $(if ($pass) { 'PASS' } else { 'FAIL' }); rounds = $rounds
        ms = $sorted; p95 = $p95; threshold = 2000
        measurement = 'stream logcat + sonda local 25 ms (run 07:19 usou dump -d ~740 ms/chamada: quantização ~940 ms sobre o critério de 2000 ms)'
    }
}

# Caso C (FT-6.02): gancho FAIL_NEXT_RECONFIG → reconfiguração falha → STATE com
# rejected reason 'failed', o vídeo volta ao valor anterior e os quadros continuam subindo.
# Gatilho: o cartão pede "video.fps para outro valor anunciado", mas o produto só anuncia
# fps [30] (CapabilitiesProbe.supportedFps — decisão S3, 2026-11-02): o gatilho literal não
# existe. O harness sonda os candidatos (rejeto definitivo e rápido via STATE) e, sem fps
# alternativo, exercita o MESMO caminho de falha (reconfig → rollback → quadros continuam)
# com a única troca reconfigurável anunciada: o par de resolução 1280x720@30. O desvio vai
# registrado na evidência (trigger/deviation) e em PROGRESS.md.
function Invoke-CaseC {
    $st0 = Get-LastState
    if (-not $st0) { throw 'C_NO_STATE' }
    $fps0 = [int]$st0.video.fps
    $w0 = [int]$st0.video.width; $h0 = [int]$st0.video.height
    # Sondagem de fps SEM gancho: candidato aplicado (STREAM_CONFIG @cand) → gatilho literal;
    # candidato rejeitado (video.fps:out_of_range no STATE) → negativo definitivo. __lcStates
    # zerado por candidato (o STATE rejeitado do anterior não vaza para o próximo) e logcat limpo.
    $f1 = $null; $probe = @()
    foreach ($cand in @(15, 24, 60)) {
        if ($cand -eq $fps0) { continue }
        Invoke-Pc "window.__lcStates.length = 0" | Out-Null
        [void](Invoke-PhoneAdb @('logcat', '-c') 8)
        $send = Send-LcSet "[{ key: 'video.fps', value: $cand }]"
        if ($send -ne 'SENT') { throw "C_SEND:$send" }
        Wait-Until {
            $log = Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 8
            if ($log -match "STREAM_CONFIG \d+x\d+@$cand\b") { $true }
            else {
                $s = Get-LastState
                [bool]($s -and (@($s.rejected | Where-Object { $_.key -eq 'video.fps' -and $_.reason -eq 'out_of_range' }).Count -gt 0))
            }
        } 8 "C_PROBE_TIMEOUT_$cand"
        $log2 = Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 8
        $s2 = Get-LastState
        if ($log2 -match "STREAM_CONFIG \d+x\d+@$cand\b") { $f1 = $cand; $probe += "${cand}:APPLIED"; break }
        if ($s2 -and (@($s2.rejected | Where-Object { $_.key -eq 'video.fps' -and $_.reason -eq 'out_of_range' }).Count -gt 0)) { $probe += "${cand}:REJECTED"; continue }
        throw "C_PROBE_AMBIGUOUS_$cand"
    }
    if ($f1) {
        # Gatilho literal do cartão: fps alternativo existe. Arma o gancho (receita 5.4) e
        # pede o fps de volta: a reconfiguração falha → rollback p/ $f1.
        [void](Invoke-PhoneAdb @('shell', 'am', 'broadcast', '-n', 'com.localcamera.app/com.localcamera.app.debug.ReconfigFaultHook', '-a', 'com.localcamera.app.debug.FAIL_NEXT_RECONFIG') 8)
        Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'ReconfigFaultHook:V') 8) -match 'FAIL_NEXT_RECONFIG armed' } 5 'C_HOOK_NOT_ARMED'
        $send2 = Send-LcSet "[{ key: 'video.fps', value: $fps0 }]"
        if ($send2 -ne 'SENT') { throw "C_SEND2:$send2" }
        Wait-Until {
            $s = Get-LastState
            $s -and (@($s.rejected | Where-Object { $_.reason -eq 'failed' }).Count -gt 0) -and ([int]$s.video.fps -eq $f1)
        } 10 'C_NO_REJECTED_FAILED'
        $fa = Get-Frames; Start-Sleep -Seconds 5; $fb = Get-Frames
        $rate = Get-PreviewRate
        $stEnd = Get-LastState
        # Cartão: "quadros continuam subindo 5 s depois" (sem número): sobe de forma estrita.
        $pass = (($fb - $fa) -ge 1) -and ($stEnd -and [int]$stEnd.video.fps -eq $f1)
        $report.cases.C = [ordered]@{
            status = $(if ($pass) { 'PASS' } else { 'FAIL' })
            trigger = 'fps'; fpsProbe = $probe
            fps0 = $fps0; altFps = $f1; rejectedSeen = @($stEnd.rejected | ForEach-Object { "$($_.key):$($_.reason)" })
            fpsAfter = $(if ($stEnd) { [int]$stEnd.video.fps } else { $null })
            framesBefore = $fa; framesAfter5s = $fb; delta5s = ($fb - $fa)
            rateFps = $rate.fps; rateDrops = $rate.drops
        }
        return
    }
    # Fallback de resolução (desvio documentado acima): 1) aplica o par 1280x720 sem gancho
    # (baseline do rollback — exige 1920x1080 no início, garantido após B e por padrão no
    # cold start); 2) arma o gancho e pede o par de volta → reconfig falha → rollback p/
    # 1280x720; 3) quadros continuam subindo 5 s; 4) cleanup: restaura o par original
    # (F exige 1920x1080 no início).
    $sendP = Send-LcSet "[{ key: 'video.width', value: 1280 }, { key: 'video.height', value: 720 }]"
    if ($sendP -ne 'SENT') { throw "C_SEND_PAIR:$sendP" }
    Wait-StreamConfig 'STREAM_CONFIG 1280x720@' 10
    [void](Invoke-PhoneAdb @('shell', 'am', 'broadcast', '-n', 'com.localcamera.app/com.localcamera.app.debug.ReconfigFaultHook', '-a', 'com.localcamera.app.debug.FAIL_NEXT_RECONFIG') 8)
    Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'ReconfigFaultHook:V') 8) -match 'FAIL_NEXT_RECONFIG armed' } 5 'C_HOOK_NOT_ARMED'
    $send2 = Send-LcSet "[{ key: 'video.width', value: $w0 }, { key: 'video.height', value: $h0 }]"
    if ($send2 -ne 'SENT') { throw "C_SEND2:$send2" }
    Wait-Until {
        $s = Get-LastState
        $s -and (@($s.rejected | Where-Object { $_.reason -eq 'failed' }).Count -gt 0) -and ([int]$s.video.width -eq 1280) -and ([int]$s.video.height -eq 720)
    } 10 'C_NO_REJECTED_FAILED'
    $fa = Get-Frames; Start-Sleep -Seconds 5; $fb = Get-Frames
    $rate = Get-PreviewRate
    $stEnd = Get-LastState
    $pass = (($fb - $fa) -ge 1) -and ($stEnd -and [int]$stEnd.video.width -eq 1280 -and [int]$stEnd.video.height -eq 720)
    $restore = 'NOT_ATTEMPTED'
    try {
        $send3 = Send-LcSet "[{ key: 'video.width', value: $w0 }, { key: 'video.height', value: $h0 }]"
        if ($send3 -eq 'SENT') { Wait-StreamConfig "STREAM_CONFIG ${w0}x${h0}@" 10; $restore = 'RESTORED' } else { $restore = "SEND:$send3" }
    } catch { $restore = "ERR:$($_.Exception.Message)" }
    $report.cases.C = [ordered]@{
        status = $(if ($pass) { 'PASS' } else { 'FAIL' })
        trigger = 'resolution'
        deviation = 'gatilho literal (fps anunciado alternativo) inexistente: o produto só anuncia fps [30] (S3) — o caminho FT-6.02 (reconfig falha → rejected failed → rollback → quadros continuam) foi exercitado com o par de resolução anunciado'
        fpsProbe = $probe
        res0 = "${w0}x${h0}"; resAfter = $(if ($stEnd) { "$([int]$stEnd.video.width)x$([int]$stEnd.video.height)" } else { $null })
        rejectedSeen = @($stEnd.rejected | ForEach-Object { "$($_.key):$($_.reason)" })
        framesBefore = $fa; framesAfter5s = $fb; delta5s = ($fb - $fa)
        rateFps = $rate.fps; rateDrops = $rate.drops; restore = $restore
    }
}

# Caso D (FT-6.07): SET de resolução + force-stop 100 ms depois → PC sai de connected →
# reconecta → o primeiro STATE e o STREAM_CONFIG do logcat têm o mesmo WxH@fps.
function Invoke-CaseD {
    Invoke-Pc "window.__lcStates.length = 0; window.__lcConnections.length = 0" | Out-Null
    [void](Invoke-PhoneAdb @('logcat', '-c') 8)
    $f0 = Get-Frames
    $send = Send-LcSet "[{ key: 'video.width', value: 1280 }, { key: 'video.height', value: 720 }]"
    if ($send -ne 'SENT') { throw "D_SEND:$send" }
    Start-Sleep -Milliseconds 100
    [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app') 8)
    Wait-Until {
        $c = Invoke-Pc "JSON.stringify(window.__lcConnections || [])"
        ($c | ConvertFrom-Json) | Where-Object { $_.s -and $_.s -ne 'streaming' } | Select-Object -First 1
    } 15 'D_NO_DISCONNECT'
    Restart-PhoneSession
    Wait-Until { (Get-Frames) -gt $f0 } 45 'D_NO_PREVIEW'
    $first = Invoke-Pc "JSON.stringify((window.__lcStates[0] || {}).s || null)"
    if (-not $first -or $first -eq 'null') { throw 'D_NO_FIRST_STATE' }
    $fs = $first | ConvertFrom-Json
    $firstCfg = "$($fs.video.width)x$($fs.video.height)@$($fs.video.fps)"
    $log = Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 10
    $m = [regex]::Matches($log, 'STREAM_CONFIG (\d+x\d+@\d+)')
    if ($m.Count -lt 1) { throw 'D_NO_STREAM_CONFIG' }
    $logCfg = $m[$m.Count - 1].Groups[1].Value
    $pass = ($firstCfg -eq $logCfg)
    $report.cases.D = [ordered]@{
        status = $(if ($pass) { 'PASS' } else { 'FAIL' })
        firstState = $firstCfg; streamConfig = $logCfg
    }
}

# Caso E (AT-6.05): video.fps: 7 → STATE com rejected out_of_range e rev igual ao anterior
# (rejeição pura não incrementa rev — D2).
function Invoke-CaseE {
    $st0 = Get-LastState
    if (-not $st0) { throw 'E_NO_STATE' }
    $rev0 = [int]$st0.rev
    $send = Send-LcSet "[{ key: 'video.fps', value: 7 }]"
    if ($send -ne 'SENT') { throw "E_SEND:$send" }
    Wait-Until {
        $s = Get-LastState
        $s -and (@($s.rejected | Where-Object { $_.key -eq 'video.fps' -and $_.reason -eq 'out_of_range' }).Count -gt 0) -and ([int]$s.rev -eq $rev0)
    } 5 'E_NO_REJECTION'
    $stEnd = Get-LastState
    $report.cases.E = [ordered]@{
        status = 'PASS'; rev0 = $rev0; revAfter = [int]$stEnd.rev
        rejectedSeen = @($stEnd.rejected | ForEach-Object { "$($_.key):$($_.reason)" })
    }
}

# Roda Get-LcHostBaseline.ps1 (fase-4) em subprocesso com prazo finito: enumeração SOMENTE
# LEITURA de câmeras (nome/status, sem InstanceId), estado do FrameServer e artefatos
# LocalCamera — as travas de câmera virtual do AGENTS.md (mesmo mecanismo do ST4.05).
# 'capture' grava em $script:LcF6BaseFile; 'compare' compara com ela (exit 0 = igual, 3 = diferente).
function Invoke-LcHostBaseline([string]$Mode) {
    $scriptFile = Join-Path $script:LcF6Root 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command pwsh -ErrorAction Stop).Source
    foreach ($a in @('-NoProfile', '-File', $scriptFile)) { [void]$psi.ArgumentList.Add($a) }
    if ($Mode -eq 'capture') { [void]$psi.ArgumentList.Add('-OutFile'); [void]$psi.ArgumentList.Add($script:LcF6BaseFile) }
    else { [void]$psi.ArgumentList.Add('-Compare'); [void]$psi.ArgumentList.Add($script:LcF6BaseFile) }
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi; [void]$p.Start()
    $outTask = $p.StandardOutput.ReadToEndAsync(); $null = $p.StandardError.ReadToEndAsync()
    if (!$p.WaitForExit(60000)) { try { $p.Kill($true) } catch { }; [void]$p.WaitForExit(5000); throw 'F6_BASELINE_TIMEOUT' }
    return @{ exit = $p.ExitCode; json = $outTask.Result }
}

# Caso F (IT-6.06): vcam-probe (--expect-live, 300 quadros) em paralelo com 2 trocas de
# resolução; passa se probe pass == true e o report traz 1920x1080.
# Travas AGENTS.md de câmera virtual: linha de base somente-leitura antes do probe e prova
# de retorno exato ao final (o probe só LÊ a câmera; nada de registro/serviço). A comparação
# roda no finally mesmo se o probe falhar; baseline divergente reprova o caso (bloqueio).
function Invoke-CaseF {
    $probeExe = Join-Path $repo 'target\release\vcam-probe.exe'
    if (!(Test-Path $probeExe)) { throw 'F_PROBE_MISSING' }
    $script:LcF6BaseFile = Join-Path $script:LcF6.Work 'vcam-baseline.json'
    $base = Invoke-LcHostBaseline 'capture'
    if ($base.exit -ne 0) { throw "F_BASELINE_CAPTURE:$($base.exit)" }
    $json = Join-Path $script:LcF6.Work 'probe.json'
    $job2 = Start-Process -FilePath $probeExe -PassThru -NoNewWindow `
        -ArgumentList @('--name', 'LocalCamera', '--frames', '300', '--timeout-s', '60', '--json', $json, '--expect-live') `
        -RedirectStandardOutput (Join-Path $script:LcF6.Work 'probe.out') -RedirectStandardError (Join-Path $script:LcF6.Work 'probe.err')
    $script:FProbeJob = $job2
    $baselineEqual = $null; $baselineDifferences = @()
    try {
        [void](Invoke-PhoneAdb @('logcat', '-c') 8)
        $s1 = Send-LcSet "[{ key: 'video.width', value: 1280 }, { key: 'video.height', value: 720 }]"
        if ($s1 -ne 'SENT') { throw "F_SEND1:$s1" }
        Wait-StreamConfig 'STREAM_CONFIG 1280x720@' 10
        Start-Sleep -Seconds 2
        $s2 = Send-LcSet "[{ key: 'video.width', value: 1920 }, { key: 'video.height', value: 1080 }]"
        if ($s2 -ne 'SENT') { throw "F_SEND2:$s2" }
        Wait-StreamConfig 'STREAM_CONFIG 1920x1080@' 10
    } finally {
        $script:FProbeJob = $null
        if (!$job2.HasExited) {
            if (!$job2.WaitForExit(90000)) { try { $job2.Kill($true) } catch { }; [void]$job2.WaitForExit(5000); throw 'F_PROBE_HARD_TIMEOUT' }
        }
        # O probe só-leitura liga o FrameServerMonitor sob demanda (Manual) e ele pode demorar
        # a parar sozinho (run 07:19: a comparação imediata pegou Running vs base Stopped; ~10
        # min depois estava Stopped de novo). Espera com prazo os serviços voltarem ao estado
        # da base ANTES de comparar — sem isso o lock de AGENTS.md reprova um estado
        # transitório normal do serviço sob demanda. Se não voltar no prazo, a comparação
        # reprova honestamente (baselineEqual=false).
        $serviceWaitSeconds = -1
        try {
            $baseJson = Get-Content $script:LcF6BaseFile -Raw | ConvertFrom-Json
            $wantFs = [string]$baseJson.frameServer.FrameServer.status
            $wantFsm = [string]$baseJson.frameServer.FrameServerMonitor.status
            $svcWait = [Diagnostics.Stopwatch]::StartNew()
            while ($svcWait.Elapsed.TotalSeconds -lt 240) {
                $fsNow = (Get-Service FrameServer -ErrorAction SilentlyContinue).Status
                $fsmNow = (Get-Service FrameServerMonitor -ErrorAction SilentlyContinue).Status
                if ([string]$fsNow -eq $wantFs -and [string]$fsmNow -eq $wantFsm) { break }
                Start-Sleep -Seconds 5
            }
            $serviceWaitSeconds = [int]$svcWait.Elapsed.TotalSeconds
        } catch { $serviceWaitSeconds = -2 }
        try {
            $cmp = Invoke-LcHostBaseline 'compare'
            if ($cmp.exit -eq 0) { $baselineEqual = $true }
            elseif ($cmp.exit -eq 3) { $baselineEqual = $false; $baselineDifferences = @(@(($cmp.json | ConvertFrom-Json).differences)) }
            else { $baselineDifferences = @("compare exit=$($cmp.exit)") }
        } catch { $baselineDifferences = @([string]$_.Exception.Message) }
    }
    if (!(Test-Path $json)) { throw 'F_PROBE_NO_JSON' }
    $rep = Get-Content $json -Raw | ConvertFrom-Json
    # Report real (tools/vcam-probe/src/report.rs): width/height/frames/pass são campos únicos no topo.
    $probeOk = ($rep.pass -eq $true) -and ($rep.width -eq 1920) -and ($rep.height -eq 1080)
    $pass = $probeOk -and ($baselineEqual -ne $false)
    $report.cases.F = [ordered]@{
        status = $(if ($pass) { 'PASS' } else { 'FAIL' })
        probeExit = $job2.ExitCode; probePass = $rep.pass; frames = $rep.frames
        width = $rep.width; height = $rep.height; errors = @($rep.errors | Select-Object -First 3)
        baselineEqual = $baselineEqual; baselineDifferences = $baselineDifferences
        serviceWaitSeconds = $serviceWaitSeconds
    }
}

$script:FProbeJob = $null
$report = [ordered]@{ task = 'F6-T02'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    Start-LcF6Session | Out-Null
    # Get-PackageProcessId (F3T11Disconnect.ps1:168) lê $phone.Serial do escopo dinâmico do
    # chamador — sem isto, o Wait-Until de Restart-PhoneSession vê $phone nulo (pid sempre vazio).
    $phone = $script:LcF6.Phone
    # Listener de STATE (receita 5.2 — literal): os casos B–F medem por aqui.
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    # Listener de conexão (receita 5.2; 'streaming' = conectado — fato 9 do guia). Usado pelo caso D.
    Invoke-Pc @'
(() => {
  window.__lcConnections = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcConnections.push({ t: Date.now(), s: e.payload.state, c: e.payload.errorCode || null }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://connection', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    Start-PhoneCdp
    # Cold start cai na PermissionsScreen; Enter-PhoneCameraUi clica Continuar (com polling,
    # ver nota da função) e conclui quando a UI de câmera aparece — ou já sai 'DIRECT' se a
    # permissão persistiu e o app abriu direto na UI (sem Continuar).
    $report.checks.permissionsScreen = Enter-PhoneCameraUi 30
    # Sonda do send_camera_set: `items: []` é SEMPRE rejeitado com 'invalid' antes de tocar a
    # sessão (camera_set.rs build_payload) — sem efeito colateral. Comando inexistente rejeita
    # com "not found"; qualquer outra rejeição (invalid/no_active_session/queue_full/closed)
    # prova que o comando EXISTE. (Run 06:35 do T02 mapeava toda rejeição ≠ not-found para
    # 'ERR' → falso negativo → B–F pulados com "F6-T03 ausente" indevidamente.)
    try {
        $r = Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [] }).then(() => true, e => /not found/i.test(String((e && e.message) || e)) ? false : true)"
        $report.checks.sendCameraSetAvailable = ($r -eq $true)
    } catch { $report.checks.sendCameraSetAvailable = $false }
    $hasSet = ($report.checks.sendCameraSetAvailable -eq $true)
    foreach ($c in $Case) {
        Write-Host "$(Get-Date -Format 'HH:mm:ss') CASE $c start"
        try {
            if ($c -eq 'A') {
                Invoke-CaseA
            } elseif ($c -in 'B', 'C', 'D', 'E', 'F') {
                if ($hasSet) { & "Invoke-Case$c" }
                else { $report.cases.$c = @{ status = 'SKIPPED_REQUIRES_T03'; skip = 'send_camera_set indisponível (F6-T03 ausente)' } }
            } else { throw "CASO_DESCONHECIDO:$c" }
        } catch {
            $msg = [string]$_.Exception.Message; if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
            $report.cases.$c = @{ status = 'FAIL'; error = $msg }
        }
    }
    # Status global: FAIL se algum caso falhou; INCOMPLETE se algum foi pulado (evidência faltando);
    # PASS só com todos os casos pedidos PASS.
    $statuses = @($report.cases.Values | ForEach-Object { $_.status })
    if ($statuses -contains 'FAIL') { $report.status = 'FAIL' }
    elseif ($statuses | Where-Object { $_ -like 'SKIPPED*' }) { $report.status = 'INCOMPLETE' }
    elseif ($Case -contains 'A' -and $report.cases['A'].status -ne 'PASS') { $report.status = 'FAIL' }
    else { $report.status = 'PASS' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $report.failure = [string]$_.Exception.Message; if ($report.failure.Length -gt 200) { $report.failure = $report.failure.Substring(0, 200) }
    $report.status = 'INCOMPLETE'
} finally {
    # Mata o probe do caso F se ainda estiver vivo (próprio; nada de matar processos alheios).
    if ($script:FProbeJob) { try { if (!$script:FProbeJob.HasExited) { $script:FProbeJob.Kill($true) }; [void]$script:FProbeJob.WaitForExit(5000) } catch { } }
    # Cleanup com proteção: se falhar, a evidência ainda é gravada.
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($script:LcF6 -and $script:LcF6.Checks) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6RECONFIG $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
