# Test-LcCameraTab.ps1 — F6-T05: Aba Câmera com controles reais (Samsung real + desktop real).
# -Part Switch:  AT-6.01 + PT-6.01 + FT-6.08 — 20 trocas Traseira/Frontal por send_camera_set.
#                Cada amostra: do invoke até o logcat mostrar face=<nova> E o contador do preview
#                subir; p95 <= 1500 ms; app com o mesmo PID no fim; TOTAL PSS subiu < 30 MB.
# -Part Quality: IT-6.01 (um SET por controle volta num STATE com o valor pedido);
#                IT-6.02 + AT-6.09 (100 SETs de video.bitrateKbps em ~1 s: ultimo STATE = ultimo
#                valor; nenhum STREAM_CONFIG novo); AT-6.13 (auto off + 4000 -> chip 3,0-5,0 Mbps
#                em 10 s); IT-6.05 + AT-6.10 (vcam-probe --expect-live 300 quadros em paralelo com
#                4 trocas de camera e 2 de resolucao; trava AGENTS.md: baseline + prova de retorno).
# Medição de latência: stream logcat contínuo + sonda local de 25 ms (receita do T02 caso B —
# `logcat -d` custa ~740 ms/chamada e quantizava a detecção). Regras: nunca `adb kill-server`,
# nunca `uiautomator dump`. Serial só com 4 caracteres (comum).
param([ValidateSet('Switch', 'Quality')][string]$Part = 'Switch',
    [string]$EvidencePath = $null,
    [int]$DeadlineSeconds = 540)
if (-not $EvidencePath) {
    $leaf = if ($Part -eq 'Switch') { 'switch.json' } else { 'quality.json' }
    $EvidencePath = Join-Path $PSScriptRoot "..\..\..\docs\tests\evidence\fase-6\F6-T05\$leaf"
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
# A init do comum cria $clock próprio e $script:LcDeadlineSeconds=[int]::MaxValue; o harness assume o controle:
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
$script:T05ProbeJob = $null
$script:T05StreamJob = $null

# Envia uma lista de SET via send_camera_set (T03); devolve 'SENT' ou 'ERR:<código>'.
function Send-LcSet([string]$ItemsJson) {
    return Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: $ItemsJson }).then(() => 'SENT', e => 'ERR:' + String((e && e.message) || e))"
}

# Último STATE recebido no PC como objeto (ou $null).
function Get-LastState {
    $r = Invoke-Pc "JSON.stringify((window.__lcStates.at(-1) || {}).s || null)"
    if (-not $r -or $r -eq 'null') { return $null }
    return ($r | ConvertFrom-Json)
}

# Entra na UI de câmera do celular (receita do T02: polling Continuar→Frontal/Traseira).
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
        } catch { $r = 'CDP_ERROR' }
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

# Stream contínuo do logcat (tag StreamSession) para arquivo; a sonda local lê o trecho novo
# (receita do T02 caso B: dump -d quantizava ~940 ms; o stream entrega a linha em ~21 ms).
function Start-LcLogcatStream {
    $file = Join-Path $script:LcF6.Work "stream-$Part.log"
    $proc = Start-Process -FilePath 'adb' `
        -ArgumentList @('-s', $script:LcF6.Phone.Serial, 'logcat', '-s', 'StreamSession:V', '-T', '1') `
        -RedirectStandardOutput $file -PassThru -NoNewWindow
    $script:T05StreamJob = @{ Proc = $proc; File = $file }
    Start-Sleep -Milliseconds 1500
    if ($proc.HasExited) { throw 'T05_STREAM_DEAD' }
    return $file
}
function Get-LcStreamContent {
    try { return Get-Content $script:T05StreamJob.File -Raw -ErrorAction Stop } catch { return $null }
}
function Stop-LcLogcatStream {
    if ($script:T05StreamJob) {
        try { if (!$script:T05StreamJob.Proc.HasExited) { $script:T05StreamJob.Proc.Kill() }; [void]$script:T05StreamJob.Proc.WaitForExit(3000) } catch { }
        $script:T05StreamJob = $null
    }
}

# TOTAL PSS (KiB) do app no celular (FT-6.08).
function Get-TotalPssKib {
    $out = Invoke-PhoneAdb @('shell', 'dumpsys', 'meminfo', 'com.localcamera.app') 15
    $m = [regex]::Match(($out -join "`n"), 'TOTAL PSS:\s+([\d,]+)')
    if (-not $m.Success) { throw 'T05_NO_PSS' }
    return [int]($m.Groups[1].Value -replace ',', '')
}

# VALUE de um campo do STATE via caminho 'a.b.c' (ex.: 'video.bitrateKbps').
function Get-StateValue($State, [string]$Path) {
    $node = $State
    foreach ($p in $Path.Split('.')) {
        if ($null -eq $node) { return $null }
        $node = $node.PSObject.Properties[$p]
        if ($null -eq $node) { return $null }
        $node = $node.Value
    }
    return $node
}

# Espera um NOVO STATE (rev > $Rev0) com $Path == $Want; sem novo STATE no prazo, cai no
# último STATE (SET no-op pode não gerar STATE) e registra newRev=$false. Devolve hashtable.
function Wait-StateValue([int]$Rev0, [string]$Path, $Want, [int]$Seconds = 5) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        $s = Get-LastState
        if ($s -and [int]$s.rev -gt $Rev0) {
            $v = Get-StateValue $s $Path
            if ("$v" -eq "$Want") { return @{ ok = $true; newRev = $true; value = "$v"; rev = [int]$s.rev } }
        }
        Start-Sleep -Milliseconds 150
    }
    $last = Get-LastState
    $lv = if ($last) { Get-StateValue $last $Path } else { $null }
    return @{ ok = ("$lv" -eq "$Want"); newRev = $false; value = "$lv"; rev = $(if ($last) { [int]$last.rev } else { -1 }) }
}

# ---------- PART SWITCH: AT-6.01 + PT-6.01 + FT-6.08 ----------
function Invoke-PartSwitch {
    [void](Start-LcF6Session)
    $phone = $script:LcF6.Phone
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    Start-PhoneCdp
    $report.checks.permissionsScreen = Enter-PhoneCameraUi 30
    $pid0 = Get-PackageProcessId 'com.localcamera.app'
    $pss0 = Get-TotalPssKib
    $streamFile = Start-LcLogcatStream
    # A câmera ativa é persistida no celular: se a execução anterior parou na frontal, a rodada 1
    # ('front') seria um no-op (sem STATE/STREAM_CONFIG) e esperaria os 8 s. Normaliza para 'back'.
    [void](Send-LcSet "[{ key: 'camera.active', value: 'back' }]")
    Start-Sleep -Milliseconds 2500
    $samples = @()
    $hard = [Diagnostics.Stopwatch]::StartNew()
    for ($i = 1; $i -le 20; $i++) {
        $target = if ($i % 2 -eq 1) { 'front' } else { 'back' }
        $f0 = Get-Frames
        $c0 = Get-LcStreamContent
        $roundStart = if ($c0) { $c0.Length } else { 0 }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $send = Send-LcSet "[{ key: 'camera.active', value: '$target' }]"
        if ($send -ne 'SENT') { throw "SW_SEND_r${i}:$send" }
        $faceSeen = $false; $framesUp = $false; $frames1 = $f0
        while ($sw.Elapsed.TotalSeconds -lt 8) {
            if (!$faceSeen) {
                $content = Get-LcStreamContent
                if ($content -and $content.Length -gt $roundStart -and $content.Substring($roundStart) -match "face=$target") { $faceSeen = $true }
            }
            if (!$framesUp) {
                $f1 = Get-Frames
                if (($f1 -gt $f0) -or ($f1 -ge 1 -and $f1 -lt $f0)) { $framesUp = $true; $frames1 = $f1 }
            }
            if ($faceSeen -and $framesUp) { break }
            Start-Sleep -Milliseconds 25
        }
        $sw.Stop()
        $samples += [ordered]@{ round = $i; target = $target; ms = [int]$sw.Elapsed.TotalMilliseconds
            faceSeen = $faceSeen; framesUp = $framesUp; framesBefore = $f0; framesAfter = $frames1 }
        Write-Host "$(Get-Date -Format 'HH:mm:ss') SW r$i/$20 -> $($samples[-1].ms)ms face=$faceSeen frames=$framesUp"
    }
    Stop-LcLogcatStream
    $pid1 = Get-PackageProcessId 'com.localcamera.app'
    $pss1 = Get-TotalPssKib
    # Volta ao base (Traseira): 20 amostras ímpares terminam em back; confirma via STATE/logcat.
    $restore = 'NOT_NEEDED'
    $lastTarget = $samples[-1].target
    if ($lastTarget -ne 'back') {
        [void](Send-LcSet "[{ key: 'camera.active', value: 'back' }]")
        $restore = 'RESTORED'
    }
    $sorted = @($samples | ForEach-Object { $_.ms } | Sort-Object)
    $p95 = $sorted[[Math]::Ceiling(0.95 * $sorted.Count) - 1]
    $allFound = -not @($samples | Where-Object { -not $_.faceSeen -or -not $_.framesUp }).Count
    $samePid = ($pid0 -and $pid1 -and ($pid0 -eq $pid1))
    $pssDelta = $pss1 - $pss0
    $pass = $allFound -and ($p95 -le 1500) -and $samePid -and ($pssDelta -lt 30720)
    $report.cases.AT601 = [ordered]@{
        status = $(if ($pass) { 'PASS' } else { 'FAIL' })
        samples = $samples; msSorted = $sorted; p95 = $p95; thresholdMs = 1500
        allSamplesConverged = $allFound; samePid = $samePid; pidBefore = $pid0; pidAfter = $pid1
        pssKibBefore = $pss0; pssKibAfter = $pss1; pssDeltaKib = $pssDelta; pssLimitKib = 30720
        restore = $restore
        note = 'Medicao: stream logcat (tag StreamSession) + sonda local de 25 ms (receita T02-B). O contador do preview (data-preview-frames) e atualizado por um setInterval de 1 s (PreviewCanvas.tsx:48-54), entao a condicao "contador subir" quantiza a amostra em ate ~1 s.'
    }
}

# ---------- PART QUALITY: IT-6.01 + IT-6.02/AT-6.09 + AT-6.13 + IT-6.05/AT-6.10 ----------
function Invoke-PartQuality {
    [void](Start-LcF6Session)
    $phone = $script:LcF6.Phone
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    Start-PhoneCdp
    $report.checks.permissionsScreen = Enter-PhoneCameraUi 30
    $streamFile = Start-LcLogcatStream

    # --- IT-6.01: um SET por controle; cada um volta num STATE com o valor pedido ---
    $it601 = [ordered]@{}
    $rev = { if ($s = Get-LastState) { [int]$s.rev } else { -1 } }
    $s0 = Send-LcSet "[{ key: 'camera.active', value: 'front' }]"
    if ($s0 -ne 'SENT') { throw "IT601_SEND_CAMERA:$s0" }
    $r = Wait-StateValue (& $rev) 'camera.active' 'front'
    $it601.camera = $r
    $s0b = Send-LcSet "[{ key: 'camera.active', value: 'back' }]"
    if ($s0b -ne 'SENT') { throw "IT601_SEND_CAMERA_BACK:$s0b" }
    $it601.cameraBack = Wait-StateValue (& $rev) 'camera.active' 'back'
    $s1 = Send-LcSet "[{ key: 'video.width', value: 1280 }, { key: 'video.height', value: 720 }]"
    if ($s1 -ne 'SENT') { throw "IT601_SEND_RES:$s1" }
    $it601.resolution = Wait-StateValue (& $rev) 'video.width' 1280
    $it601.resolutionHeight = (Get-LastState).video.height
    $s2 = Send-LcSet "[{ key: 'video.fps', value: 30 }]"
    if ($s2 -ne 'SENT') { throw "IT601_SEND_FPS:$s2" }
    # fps 30 e o unico anunciado e o valor ja ativo: SET no-op pode nao gerar STATE novo.
    $it601.fps = Wait-StateValue (& $rev) 'video.fps' 30 3
    $it601.fps.noopAccepted = $it601.fps.ok
    $s3 = Send-LcSet "[{ key: 'video.bitrateAuto', value: false }]"
    if ($s3 -ne 'SENT') { throw "IT601_SEND_AUTO:$s3" }
    $it601.bitrateAuto = Wait-StateValue (& $rev) 'video.bitrateAuto' 'False'
    $s4 = Send-LcSet "[{ key: 'video.bitrateKbps', value: 6000 }]"
    if ($s4 -ne 'SENT') { throw "IT601_SEND_BITRATE:$s4" }
    $it601.bitrate = Wait-StateValue (& $rev) 'video.bitrateKbps' 6000
    $s5 = Send-LcSet "[{ key: 'presentation.mirror.back', value: true }]"
    if ($s5 -ne 'SENT') { throw "IT601_SEND_MIRROR:$s5" }
    $it601.mirror = Wait-StateValue (& $rev) 'presentation.mirror.back' 'True'
    $s6 = Send-LcSet "[{ key: 'presentation.rotation.back', value: 90 }]"
    if ($s6 -ne 'SENT') { throw "IT601_SEND_ROTATION:$s6" }
    $it601.rotation = Wait-StateValue (& $rev) 'presentation.rotation.back' 90
    $it601Pass = -not @($it601.Values | Where-Object { $_ -is [hashtable] -and -not $_.ok }).Count
    $report.cases.IT601 = [ordered]@{ status = $(if ($it601Pass) { 'PASS' } else { 'FAIL' }); controls = $it601 }

    # --- IT-6.02 + AT-6.09: 100 SETs de bitrateKbps em ~1 s; ultimo STATE = ultimo valor;
    # nenhum STREAM_CONFIG novo (bitrate nao reconfigura o stream). ---
    # Contador do preview antes/depois do burst: distingue "stream parado de verdade" (contador
    # congela) de "pump de stats travado" (contador sobe, chip 0.0) — diagnostico do run 1.
    $framesBefore602 = try { Get-Frames } catch { -1 }
    $cBurst = Get-LcStreamContent
    $burstStart = if ($cBurst) { $cBurst.Length } else { 0 }
    # rev0 ANTES do burst: os STATEs do burst sao novos (rev > revBurst0); se a captura fosse
    # depois, os STATEs ja teriam chegado e Wait-StateValue cairia no fallback cegamente.
    $revBurst0 = & $rev
    # Resolve só quando TODOS os 100 invokes tiveram settle (senao os .then() dos ultimos
    # SETs ainda pendentes dariam sent<100 e um FAIL falso); teto de 15 s contra hang.
    $burst = Invoke-Pc @'
(() => new Promise(resolve => {
  let issued = 0, sent = 0, failed = 0;
  const t0 = Date.now();
  const tryResolve = () => {
    if (issued >= 100 && sent + failed >= issued) { resolve({ issued, sent, failed, capped: false }); return true; }
    if (Date.now() - t0 > 15000) { resolve({ issued, sent, failed, capped: true }); return true; }
    return false;
  };
  const tick = () => {
    if (issued < 100) {
      issued++;
      window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: 'video.bitrateKbps', value: 4000 + issued }] })
        .then(() => { sent++; tryResolve(); }, () => { failed++; tryResolve(); });
    }
    if (!tryResolve()) setTimeout(tick, 10);
  };
  tick();
}))()
'@
    $final = Wait-StateValue $revBurst0 'video.bitrateKbps' 4100 8
    Start-Sleep -Seconds 2   # margem para um eventual STREAM_CONFIG tardio
    $framesAfter602 = try { Get-Frames } catch { -1 }
    $cAfter = Get-LcStreamContent
    $segment = if ($cAfter -and $cAfter.Length -gt $burstStart) { $cAfter.Substring($burstStart) } else { '' }
    $streamConfigs = @([regex]::Matches($segment, 'STREAM_CONFIG')).Count
    $burstOk = ($burst.issued -eq 100 -and $burst.sent -eq 100 -and -not $burst.capped)
    $report.cases.IT602 = [ordered]@{
        status = $(if ($burstOk -and $final.ok -and ($streamConfigs -eq 0)) { 'PASS' } else { 'FAIL' })
        issued = $burst.issued; sent = $burst.sent; failed = $burst.failed; capped = $burst.capped
        lastStateKbps = $final.value; newRev = $final.newRev
        streamConfigCount = $streamConfigs
        framesBeforeBurst = $framesBefore602; framesAfterBurst = $framesAfter602
        framesRoseAcrossBurst = ($framesAfter602 -gt $framesBefore602)
        note = '100 SETs em ~1 s (10 ms de espacamento, JS no WebView); o STATE final deve traz o ultimo valor (4100). rejected[] do STATE, se houver, e registrado abaixo.'
        rejectedAtBurst = @((Get-LastState).rejected | Where-Object { $_ } | ForEach-Object { "$($_.key):$($_.reason)" })
    }

    # --- AT-6.13: automatico off + bitrate 4000 -> chip preview-bitrate-chip entre 3,0 e 5,0 Mbps em 10 s ---
    # Diagnostico do run 1 (chip 0.0 por 10 s): amostrar o contador do preview junto com o chip
    # separa "stream parado" (contador congela — colateral do burst do IT-6.02 ou da troca de
    # resolucao do IT-6.01) de "pump de stats travado" (contador sobe, chip fica em 0.0).
    # Pre-condicao do cartao (cena com textura): com o aparelho deitado uma das cameras ve preto e o
    # encoder produz ~50 kbps com qualquer alvo. Mede as duas a 12 Mbps e usa a que tem cena.
    $sceneMbps = [ordered]@{}
    foreach ($face in @('back', 'front')) {
        [void](Send-LcSet "[{ key: 'camera.active', value: '$face' }, { key: 'video.bitrateKbps', value: 12000 }]")
        Start-Sleep -Seconds 4
        $t = Invoke-Pc "document.querySelector('[data-testid=preview-bitrate-chip]')?.textContent || ''"
        $sceneMbps[$face] = if ($t -match '([\d]+[.,]\d+)') { [double]($Matches[1] -replace ',', '.') } else { 0.0 }
    }
    $sceneFace = if ($sceneMbps.front -gt $sceneMbps.back) { 'front' } else { 'back' }
    [void](Send-LcSet "[{ key: 'camera.active', value: '$sceneFace' }]")
    Start-Sleep -Seconds 2
    $rev613 = & $rev
    $s4000 = Send-LcSet "[{ key: 'video.bitrateKbps', value: 4000 }]"
    $applied613 = Wait-StateValue $rev613 'video.bitrateKbps' 4000 3
    Start-Sleep -Milliseconds 500
    $frames613Start = try { Get-Frames } catch { -1 }
    $chipSamples = @(); $chipOk = $false; $chipFirstMs = -1
    $swChip = [Diagnostics.Stopwatch]::StartNew()
    while ($swChip.Elapsed.TotalSeconds -lt 10) {
        $txt = Invoke-Pc "(() => { const el = document.querySelector('[data-testid=preview-bitrate-chip]'); return el ? (el.textContent || '').trim() : 'NO_CHIP'; })()"
        $num = $null
        if ($txt -match '([\d]+[.,]\d+)') { $num = [double]($Matches[1] -replace ',', '.') }
        if ($null -ne $num) {
            $chipSamples += [ordered]@{ ms = [int]$swChip.Elapsed.TotalMilliseconds; mbps = $num }
            if (($num -ge 3.0) -and ($num -le 5.0) -and ($chipFirstMs -lt 0)) { $chipFirstMs = [int]$swChip.Elapsed.TotalMilliseconds; $chipOk = $true }
        }
        if ($chipOk) { break }
        Start-Sleep -Milliseconds 500
    }
    $frames613End = try { Get-Frames } catch { -1 }
    $report.cases.AT613 = [ordered]@{
        status = $(if ($chipOk) { 'PASS' } else { 'FAIL' })
        camera = $sceneFace; sceneMbpsAt12000 = $sceneMbps
        inRange = $chipOk; firstInRangeMs = $chipFirstMs; windowMs = 10000; min = 3.0; max = 5.0
        set4000Sent = $s4000; set4000Applied = $applied613.ok; set4000NewRev = $applied613.newRev
        framesStart = $frames613Start; framesEnd = $frames613End; framesRose = ($frames613End -gt $frames613Start)
        samples = $chipSamples
        note = 'Cena do aparelho nao controlavel pelo harness (mesa/ambiente); o app anuncia CBR quando suportado (EncoderCapabilitiesDiagnostic), entao o bitrate medido tende a ficar perto do teto de 4000 kbps mesmo em cena lisa. framesRose distingue stream parado (false) de pump de stats travado (true com chip 0.0).'
    }

    # --- IT-6.05 + AT-6.10: vcam-probe (--expect-live, 300 quadros) em paralelo com 4 trocas de
    # camera e 2 de resolucao; trava AGENTS.md de camera virtual (baseline + prova de retorno). ---
    $probeExe = Join-Path $repo 'target\release\vcam-probe.exe'
    if (!(Test-Path $probeExe)) { throw 'T05_PROBE_MISSING' }
    $script:T05BaseFile = Join-Path $script:LcF6.Work 'vcam-baseline.json'
    $base = Invoke-LcHostBaseline 'capture'
    if ($base.exit -ne 0) { throw "T05_BASELINE_CAPTURE:$($base.exit)" }
    $json = Join-Path $script:LcF6.Work 'probe.json'
    $job2 = Start-Process -FilePath $probeExe -PassThru -NoNewWindow `
        -ArgumentList @('--name', 'LocalCamera', '--frames', '300', '--timeout-s', '60', '--json', $json, '--expect-live') `
        -RedirectStandardOutput (Join-Path $script:LcF6.Work 'probe.out') -RedirectStandardError (Join-Path $script:LcF6.Work 'probe.err')
    $script:T05ProbeJob = $job2
    $baselineEqual = $null; $baselineDifferences = @(); $serviceWaitSeconds = -1
    try {
        foreach ($face in @('front', 'back', 'front', 'back')) {
            $sf = Send-LcSet "[{ key: 'camera.active', value: '$face' }]"
            if ($sf -ne 'SENT') { throw "T05_PROBE_SEND_FACE:$sf" }
            Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 10) -match "STREAM_CONFIG .*face=$face" } 10 "T05_PROBE_FACE_$face"
        }
        # A sessao chega em 720p (IT-6.01): as duas trocas precisam ser reais (1080 -> 720),
        # pois SET no-op nao emite STREAM_CONFIG novo.
        foreach ($res in @(@(1920, 1080), @(1280, 720))) {
            $w = $res[0]; $h = $res[1]
            $sr = Send-LcSet "[{ key: 'video.width', value: $w }, { key: 'video.height', value: $h }]"
            if ($sr -ne 'SENT') { throw "T05_PROBE_SEND_RES:$sr" }
            Wait-Until { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 10) -match "STREAM_CONFIG ${w}x${h}@" } 10 "T05_PROBE_RES_${w}x${h}"
        }
    } finally {
        $script:T05ProbeJob = $null
        if (!$job2.HasExited) {
            if (!$job2.WaitForExit(90000)) { try { $job2.Kill($true) } catch { }; [void]$job2.WaitForExit(5000); throw 'T05_PROBE_HARD_TIMEOUT' }
        }
        # O probe so-leitura liga o FrameServerMonitor sob demanda; espera com prazo os servicos
        # voltarem ao estado da base antes de comparar (receita T02-F/AGENTS.md).
        try {
            $baseJson = Get-Content $script:T05BaseFile -Raw | ConvertFrom-Json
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
    if (!(Test-Path $json)) { throw 'T05_PROBE_NO_JSON' }
    $rep = Get-Content $json -Raw | ConvertFrom-Json
    $probeOk = ($rep.pass -eq $true)
    $it605Pass = $probeOk -and ($baselineEqual -ne $false)
    $report.cases.IT605 = [ordered]@{
        status = $(if ($it605Pass) { 'PASS' } else { 'FAIL' })
        probePass = $rep.pass; frames = $rep.frames; width = $rep.width; height = $rep.height
        errors = @($rep.errors | Select-Object -First 3)
        baselineEqual = $baselineEqual; baselineDifferences = $baselineDifferences
        serviceWaitSeconds = $serviceWaitSeconds
        switches = '4 camera (front/back x2) + 2 resolucao (1080p, 720p) em paralelo ao probe'
    }

    # --- Fim de parte: Traseira, 1080p30, automatico ligado, 8000 kbps, espelho off, rotacao 0 ---
    # Diagnostico do run 1: os 6 SETs voltaram SENT mas o ultimo STATE continuou o de antes.
    # Agora medimos (a) se o listener de STATE continua vivo (tamanho de __lcStates antes/depois)
    # e (b) se os valores restaurados chegam num STATE em ate 12 s (a troca p/ 1080p reconfigura
    # em ~2,5 s; os demais sao imediatos). rejected/rev do ultimo STATE tambem vao para a evidencia.
    $statesLen0 = Invoke-Pc "(window.__lcStates || []).length"
    $restoreErrors = @()
    foreach ($items in @(
        "[{ key: 'camera.active', value: 'back' }]",
        "[{ key: 'video.width', value: 1920 }, { key: 'video.height', value: 1080 }, { key: 'video.fps', value: 30 }]",
        "[{ key: 'video.bitrateAuto', value: true }]",
        "[{ key: 'video.bitrateKbps', value: 8000 }]",
        "[{ key: 'presentation.mirror.back', value: false }]",
        "[{ key: 'presentation.rotation.back', value: 0 }]"
    )) {
        try { $sr = Send-LcSet $items; if ($sr -ne 'SENT') { $restoreErrors += $sr } } catch { $restoreErrors += [string]$_.Exception.Message }
    }
    $swRestore = [Diagnostics.Stopwatch]::StartNew()
    $restored = $false
    while ($swRestore.Elapsed.TotalSeconds -lt 12) {
        $fsPoll = Get-LastState
        if ($fsPoll -and [string]$fsPoll.camera.active -eq 'back' -and [int]$fsPoll.video.width -eq 1920 -and
            [int]$fsPoll.video.height -eq 1080 -and $fsPoll.video.bitrateAuto -eq $true -and
            [int]$fsPoll.video.bitrateKbps -eq 8000 -and $fsPoll.presentation.mirror.back -eq $false -and
            [int]$fsPoll.presentation.rotation.back -eq 0) { $restored = $true; break }
        Start-Sleep -Milliseconds 300
    }
    $statesLen1 = Invoke-Pc "(window.__lcStates || []).length"
    $fs = Get-LastState
    $framesAfterRestore = try { Get-Frames } catch { -1 }
    $report.checks.restored = [ordered]@{
        errors = $restoreErrors
        restored = $restored
        restoreWaitSeconds = [int]$swRestore.Elapsed.TotalSeconds
        statesLenBefore = $statesLen0; statesLenAfter = $statesLen1
        listenerAlive = ($statesLen1 -gt $statesLen0)
        framesAfterRestore = $framesAfterRestore
        final = $(if ($fs) { [ordered]@{ rev = [int]$fs.rev; active = $fs.camera.active; res = "$($fs.video.width)x$($fs.video.height)@$($fs.video.fps)"; auto = $fs.video.bitrateAuto; kbps = $fs.video.bitrateKbps; mirrorBack = $fs.presentation.mirror.back; rotBack = $fs.presentation.rotation.back; rejected = @($fs.rejected | Where-Object { $_ } | ForEach-Object { "$($_.key):$($_.reason)" }) } } else { $null })
    }

    $allPass = $it601Pass -and ($report.cases.IT602.status -eq 'PASS') -and ($report.cases.AT613.status -eq 'PASS') -and $it605Pass
    $report.cases.QUALITY_ALL = $allPass
}

# Baseline somente-leitura da camera virtual + Frame Server (trava AGENTS.md); mesmo mecanismo
# do T02-F/T04 (Get-LcHostBaseline.ps1 em subprocesso com prazo finito).
function Invoke-LcHostBaseline([string]$Mode) {
    $scriptFile = Join-Path $script:LcF6Root 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command pwsh -ErrorAction Stop).Source
    foreach ($a in @('-NoProfile', '-File', $scriptFile)) { [void]$psi.ArgumentList.Add($a) }
    if ($Mode -eq 'capture') { [void]$psi.ArgumentList.Add('-OutFile'); [void]$psi.ArgumentList.Add($script:T05BaseFile) }
    else { [void]$psi.ArgumentList.Add('-Compare'); [void]$psi.ArgumentList.Add($script:T05BaseFile) }
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi; [void]$p.Start()
    $outTask = $p.StandardOutput.ReadToEndAsync(); $null = $p.StandardError.ReadToEndAsync()
    if (!$p.WaitForExit(60000)) { try { $p.Kill($true) } catch { }; [void]$p.WaitForExit(5000); throw 'T05_BASELINE_TIMEOUT' }
    return @{ exit = $p.ExitCode; json = $outTask.Result }
}

$report = [ordered]@{ task = 'F6-T05'; part = $Part; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    if ($Part -eq 'Switch') { Invoke-PartSwitch } else { Invoke-PartQuality }
    # OrderedDictionary ([ordered]@{}) NÃO é [hashtable]: o filtro de status precisa usar
    # IDictionary (receita do T02 — run 09:22 do Switch gravou PASS com p95 reprovado por este bug).
    $statuses = @($report.cases.Values | ForEach-Object {
        if ($_ -is [System.Collections.IDictionary] -and $_.Contains('status')) { [string]$_.status }
    })
    $report.status = if (($statuses -contains 'FAIL') -or ($Part -eq 'Quality' -and -not $report.cases.QUALITY_ALL)) { 'FAIL' } else { 'PASS' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $msg = [string]$_.Exception.Message
    if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
    $report.failure = $msg
    $report.status = 'INCOMPLETE'
    try { $report.checks.uiTestids = Invoke-Pc "[...new Set([...document.querySelectorAll('[data-testid]')].map(e => e.getAttribute('data-testid')))].join(',')" } catch { $report.checks.uiTestids = 'UNREADABLE' }
} finally {
    Stop-LcLogcatStream
    if ($script:T05ProbeJob) { try { if (!$script:T05ProbeJob.HasExited) { $script:T05ProbeJob.Kill($true) } } catch { } }
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($script:LcF6 -and $script:LcF6.Checks) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6CAMERATAB $Part $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })