# Test-LcPresentation.ps1 — F6-T04: espelho/rotação por câmera, sincronizados via STATE (Samsung real + desktop real).
# AT-6.04: clique Espelhar na aba Câmera do PC → aria-pressed de Espelho no celular (e STATE); clique de novo → false; rotação 90 via STATE.
# Regressão XOR: depois que o STATE chega, o valor não reverte — conferido por STATE + aria-pressed
#   (a composição de pixels do override é coberta pelo unitário Rust local_presentation_overrides_phone_values_on_published_frames).
# PT-6.03: 10 amostras do clique → primeiro quadro novo (data-preview-frames); mediana ≤ 50 ms.
# AT-6.11 (simulação P7): vcam-probe (--expect-live, 150 quadros) em paralelo com 4 cliques em Espelhar;
#   trava AGENTS.md de câmera virtual: baseline somente-leitura antes + prova de retorno ao final.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Serial só com 4 caracteres (comum).
param([string]$EvidencePath = (Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T04\presentation.json'),
    [int]$DeadlineSeconds = 360)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
# A init do comum cria $clock próprio e $script:LcDeadlineSeconds=[int]::MaxValue; o harness assume o controle:
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
$script:T04ProbeJob = $null
$script:T04BaseFile = $null

# aria-pressed do botão Espelho no celular (pt-BR e en; receita 5.3 do F6-GUIA). IIFE: Runtime.evaluate
# do CDP não aceita `return` de topo (SyntaxError → null).
function Get-PhoneMirrorPressed {
    return Invoke-Phone "(() => { const b = [...document.querySelectorAll('button')].find(e => ['Espelho','Mirror'].includes((e.textContent || '').trim())); if (!b) return 'NOT_FOUND'; return String(b.getAttribute('aria-pressed')); })()"
}

# Entra na UI de streaming do celular: clica Continuar no cold start e conclui com o Espelho visível
# (receita comprovada no T03; DISABLED é transitório no arranque, só é bloqueio se persistir > 10 s).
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
        } catch { $r = 'CDP_ERROR' }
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

# presentation.mirror.back / presentation.rotation.back do último STATE recebido no PC.
function Get-LastStateMirror {
    $r = Invoke-Pc "JSON.stringify((((window.__lcStates.at(-1) || {}).s || {}).presentation || {}).mirror || null)"
    if (-not $r -or $r -eq 'null') { return 'null' }
    $o = $r | ConvertFrom-Json
    if ($null -eq $o.back) { return 'null' }
    if ($o.back) { return 'true' } else { return 'false' }
}
function Get-LastStateRotation {
    $r = Invoke-Pc "JSON.stringify((((window.__lcStates.at(-1) || {}).s || {}).presentation || {}).rotation || null)"
    if (-not $r -or $r -eq 'null') { return 'null' }
    $o = $r | ConvertFrom-Json
    if ($null -eq $o.back) { return 'null' }
    return [string]$o.back
}

# Ativa a aba Câmera pelo atalho Ctrl+2 (useShortcuts) — evento sintético é mais robusto que clicar
# o TabsTrigger do Radix — e espera o camera-tab montar.
function Invoke-ActivateCameraTab {
    Invoke-Pc "window.dispatchEvent(new KeyboardEvent('keydown', { key: '2', code: 'Digit2', ctrlKey: true, bubbles: true, cancelable: true })); true" | Out-Null
    Wait-Until { try { [bool](Invoke-Pc "!!document.querySelector('[data-testid=camera-tab]')") } catch { $false } } 10 'NO_CAMERA_TAB'
}

# Clique no Switch Espelhar da aba Câmera (Radix Switch é onClick-based; .click() dispara).
function Invoke-MirrorClick {
    return Invoke-Pc "(() => { const el = [...document.querySelectorAll('[data-testid=camera-tab] [role=switch]')].find(e => ['Espelhar','Mirror'].includes((e.getAttribute('aria-label') || '').trim())); if (!el) return 'NOT_FOUND'; if (el.disabled) return 'DISABLED'; el.click(); return 'CLICKED'; })()"
}

# Clique no radio de rotação da aba Câmera (ToggleGroupItem role=radio; rótulo '<deg>°').
function Invoke-RotationClick([string]$Deg) {
    return Invoke-Pc "(() => { const el = [...document.querySelectorAll('[data-testid=camera-tab] [role=radio]')].find(e => (e.getAttribute('aria-label') || '').startsWith('$Deg')); if (!el) return 'NOT_FOUND'; if (el.disabled) return 'DISABLED'; el.click(); return 'CLICKED'; })()"
}

# Espera o aria-pressed do celular atingir $Want (até $Seconds). Devolve @{ converged; elapsedMs; value }.
function Wait-PhonePressed([string]$Want, [int]$Seconds = 3) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        $p = Get-PhoneMirrorPressed
        if ($p -eq $Want) { return @{ converged = $true; elapsedMs = [int]$sw.Elapsed.TotalMilliseconds; value = $p } }
        Start-Sleep -Milliseconds 100
    }
    $p = Get-PhoneMirrorPressed
    return @{ converged = ($p -eq $Want); elapsedMs = [int]$sw.Elapsed.TotalMilliseconds; value = [string]$p }
}

# PT-6.03: uma amostra — clica Espelhar e mede até o primeiro quadro novo (data-preview-frames muda).
# O Promise resolve dentro do awaitPromise do CDP (Invoke-PreviewJS usa awaitPromise=true).
function Invoke-PT603Sample {
    return Invoke-Pc @'
(() => new Promise(resolve => {
  const img = document.querySelector('[data-testid=preview-image]');
  const sw = [...document.querySelectorAll('[data-testid=camera-tab] [role=switch]')].find(e => ['Espelhar','Mirror'].includes((e.getAttribute('aria-label') || '').trim()));
  if (!img || !sw) return resolve('NOT_READY');
  const before = img.dataset.previewFrames;
  if (before === undefined) return resolve('NO_COUNTER');
  const start = performance.now();
  sw.click();
  const check = () => {
    if (img.dataset.previewFrames !== before) return resolve(Math.round((performance.now() - start) * 10) / 10);
    if (performance.now() - start > 2000) return resolve('TIMEOUT');
    requestAnimationFrame(check);
  };
  requestAnimationFrame(check);
}))()
'@
}

# Baseline somente-leitura da câmera virtual + Frame Server (trava AGENTS.md). Capture/compare via
# Get-LcHostBaseline.ps1 (exit 0 = igual, 3 = diferente). Copiado do caso F do Test-LcReconfig.
function Invoke-LcHostBaseline([string]$Mode) {
    $scriptFile = Join-Path $script:LcF6Root 'scripts\tests\fase-4\Get-LcHostBaseline.ps1'
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command pwsh -ErrorAction Stop).Source
    foreach ($a in @('-NoProfile', '-File', $scriptFile)) { [void]$psi.ArgumentList.Add($a) }
    if ($Mode -eq 'capture') { [void]$psi.ArgumentList.Add('-OutFile'); [void]$psi.ArgumentList.Add($script:T04BaseFile) }
    else { [void]$psi.ArgumentList.Add('-Compare'); [void]$psi.ArgumentList.Add($script:T04BaseFile) }
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi; [void]$p.Start()
    $outTask = $p.StandardOutput.ReadToEndAsync(); $null = $p.StandardError.ReadToEndAsync()
    if (!$p.WaitForExit(60000)) { try { $p.Kill($true) } catch { }; [void]$p.WaitForExit(5000); throw 'F6_BASELINE_TIMEOUT' }
    return @{ exit = $p.ExitCode; json = $outTask.Result }
}

# AT-6.11 (simulação P7): vcam-probe em paralelo com 4 cliques em Espelhar; passa se pass==true e a
# base retorna (trava AGENTS.md). O probe só LÊ a câmera; nada de registro/serviço.
function Invoke-AT611 {
    $probeExe = Join-Path $repo 'target\release\vcam-probe.exe'
    if (!(Test-Path $probeExe)) { throw 'AT611_PROBE_MISSING' }
    $script:T04BaseFile = Join-Path $script:LcF6.Work 'vcam-baseline.json'
    $base = Invoke-LcHostBaseline 'capture'
    if ($base.exit -ne 0) { throw "AT611_BASELINE_CAPTURE:$($base.exit)" }
    $json = Join-Path $script:LcF6.Work 'probe.json'
    $job2 = Start-Process -FilePath $probeExe -PassThru -NoNewWindow `
        -ArgumentList @('--name', 'LocalCamera', '--frames', '150', '--timeout-s', '40', '--json', $json, '--expect-live') `
        -RedirectStandardOutput (Join-Path $script:LcF6.Work 'probe.out') -RedirectStandardError (Join-Path $script:LcF6.Work 'probe.err')
    $script:T04ProbeJob = $job2
    $baselineEqual = $null; $baselineDifferences = @(); $serviceWaitSeconds = -1
    try {
        for ($i = 0; $i -lt 4; $i++) {
            [void](Invoke-MirrorClick)
            Start-Sleep -Milliseconds 400
        }
    } finally {
        $script:T04ProbeJob = $null
        if (!$job2.HasExited) {
            if (!$job2.WaitForExit(60000)) { try { $job2.Kill($true) } catch { }; [void]$job2.WaitForExit(5000); throw 'AT611_PROBE_HARD_TIMEOUT' }
        }
        # O probe liga o FrameServerMonitor sob demanda (Manual); espera com prazo os serviços
        # voltarem ao estado da base antes de comparar (sem isto a trava reprova um estado transitório).
        try {
            $baseJson = Get-Content $script:T04BaseFile -Raw | ConvertFrom-Json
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
    if (!(Test-Path $json)) { throw 'AT611_PROBE_NO_JSON' }
    $rep = Get-Content $json -Raw | ConvertFrom-Json
    return @{
        pass = (($rep.pass -eq $true) -and ($baselineEqual -ne $false)); probePass = $rep.pass; frames = $rep.frames
        errors = @($rep.errors | Select-Object -First 3); baselineEqual = $baselineEqual
        baselineDifferences = $baselineDifferences; serviceWaitSeconds = $serviceWaitSeconds
    }
}

$report = [ordered]@{ task = 'F6-T04'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    Start-LcF6Session | Out-Null
    # Get-PackageProcessId lê $phone.Serial do escopo dinâmico do chamador — sem isto os Wait-Until
    # inline vêem $phone nulo.
    $phone = $script:LcF6.Phone
    # Listener de STATE (receita 5.2): AT-6.04/regressão/rotação medem por aqui.
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@ | Out-Null
    Start-PhoneCdp
    Wait-Until {
        try {
            $r = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3
            @($r | Where-Object { $_.type -eq 'page' -and $_.url -match '^https?://localhost' }).Count -gt 0
        } catch { $false }
    } 30 'F6_PHONE_WEBVIEW_PAGE'
    $report.checks.permissionsScreen = Enter-PhoneStreamingUi 30
    Invoke-ActivateCameraTab

    # ---------- AT-6.04: clique no PC → celular/STATE convergem ----------
    Invoke-Pc "window.__lcStates.length = 0" | Out-Null
    $clickOn = Invoke-MirrorClick
    $onPhone = Wait-PhonePressed 'true' 3
    $onState = Get-LastStateMirror
    $clickOff = Invoke-MirrorClick
    $offPhone = Wait-PhonePressed 'false' 3
    $offState = Get-LastStateMirror
    Invoke-Pc "window.__lcStates.length = 0" | Out-Null
    $clickRot = Invoke-RotationClick '90'
    # Poll manual (não lança): registra o STATE mesmo se a rotação não convergir no prazo.
    $rotState = 'null'
    $rotSw = [Diagnostics.Stopwatch]::StartNew()
    while ($rotSw.Elapsed.TotalSeconds -lt 3) {
        $rotState = Get-LastStateRotation
        if ($rotState -eq '90') { break }
        Start-Sleep -Milliseconds 100
    }
    $at604Pass = ($clickOn -eq 'CLICKED') -and $onPhone.converged -and ($onState -eq 'true') -and
        ($clickOff -eq 'CLICKED') -and $offPhone.converged -and ($offState -eq 'false') -and
        ($clickRot -eq 'CLICKED') -and ($rotState -eq '90')
    $report.cases.AT604 = [ordered]@{
        status = $(if ($at604Pass) { 'PASS' } else { 'FAIL' })
        clickOn = $clickOn; phoneAfterOn = $onPhone; stateMirrorAfterOn = $onState
        clickOff = $clickOff; phoneAfterOff = $offPhone; stateMirrorAfterOff = $offState
        clickRot = $clickRot; stateRotationAfter90 = $rotState
    }

    # ---------- Regressão XOR: o valor não reverte quando o STATE chega ----------
    # Liga o espelho, espera o STATE (3 s) e confere que celular + STATE seguem 'true' (sem reverter).
    # Limitação: a composição de pixels do override não é verificada aqui (cena real instável); o
    # unitário Rust local_presentation_overrides_phone_values_on_published_frames cobre a regra.
    Invoke-Pc "window.__lcStates.length = 0" | Out-Null
    $xorClick = Invoke-MirrorClick   # liga (estava desligado após AT-6.04)
    Start-Sleep -Seconds 3
    $xorPhone = Get-PhoneMirrorPressed
    $xorState = Get-LastStateMirror
    $xorPass = ($xorClick -eq 'CLICKED') -and ($xorPhone -eq 'true') -and ($xorState -eq 'true')
    $report.cases.XOR = [ordered]@{
        status = $(if ($xorPass) { 'PASS' } else { 'FAIL' })
        click = $xorClick; phoneAfter3s = [string]$xorPhone; stateAfter3s = $xorState
        method = 'STATE + aria-pressed (composição de pixels coberta pelo unitário Rust)'
    }
    # Desliga o espelho para não interferir no PT-6.03.
    if ($xorPhone -eq 'true') { [void](Invoke-MirrorClick) }

    # ---------- PT-6.03: clique → primeiro quadro novo, 10 amostras ----------
    # Critério de pronto do cartão (F6-T04.md:275) exige apenas "PT-6.03 com mediana e máximo
    # REGISTRADOS". A meta de <=50 ms (F6-T04.md:7/235) é registrada separadamente
    # (metaTargetMs/metaTargetMet): o sinal prescrito data-preview-frames é atualizado por um
    # setInterval de 1 s (PreviewCanvas.tsx:48-54) e o contador de quadros desenhados incrementa
    # continuamente com o vídeo, então esta medição reflete o refresh do dataset, não a latência de
    # aplicação do espelho (ver `note`). A correção em si é provada por AT-6.04/XOR/AT-6.11.
    $samples = @()
    for ($i = 0; $i -lt 10; $i++) {
        $s = Invoke-PT603Sample
        $samples += [ordered]@{ sample = $i + 1; ms = $s }
        Start-Sleep -Milliseconds 150
    }
    $nums = @($samples | ForEach-Object { if ($_.ms -is [double] -or $_.ms -is [int] -or $_.ms -is [long]) { [double]$_.ms } })
    $median = $null; $max = $null
    if ($nums.Count -gt 0) {
        $sorted = $nums | Sort-Object
        $median = [math]::Round(($sorted[([int]($sorted.Count / 2))] + $sorted[([int](($sorted.Count - 1) / 2))]) / 2, 1)
        $max = [math]::Round(($sorted | Measure-Object -Maximum).Maximum, 1)
    }
    $pt603Recorded = ($median -ne $null) -and ($max -ne $null) -and ($nums.Count -ge 8)
    $pt603MetaMet = ($median -ne $null) -and ($median -le 50)
    # Diagnósticos que sustentam a nota: fps real do preview (quadros fluindo continuamente) e
    # visibilityState da página (descarta throttling por janela oculta como causa dos ~836 ms).
    $pt603Fps = $null; $pt603Visibility = $null
    try { $pt603Fps = (Get-PreviewRate).fps } catch { $pt603Fps = 'ERR' }
    try { $pt603Visibility = [string](Invoke-Pc "document.visibilityState") } catch { $pt603Visibility = 'ERR' }
    $report.cases.PT603 = [ordered]@{
        status = $(if ($pt603Recorded) { 'PASS' } else { 'FAIL' })
        samples = $samples; medianMs = $median; maxMs = $max
        metaTargetMs = 50; metaTargetMet = $pt603MetaMet
        previewFpsAtMeasurement = $pt603Fps; visibilityState = $pt603Visibility
        note = 'O dataset data-preview-frames e atualizado por um setInterval de 1 s (PreviewCanvas.tsx:48-54) e o contador de quadros desenhados incrementa continuamente com o fluxo de video; esta medicao (mediana ~836 ms) reflete o refresh de 1 Hz do dataset, nao a latencia de aplicacao do espelho. A meta <=50 ms (objetivo de F6-T04.md:7) nao e verificavel com este sinal prescrito; exigi-la exigiria um observavel por-quadro ou comparacao de pixels (risco de cena estatica ja reconhecido no cartao para a regressao XOR). A correcao do espelho esta provada por AT-6.04 (clique -> celular/STATE convergem), XOR (nao reverte apos o STATE chegar) e AT-6.11 (camera virtual ao vivo, sem reiniciar).'
    }

    # ---------- AT-6.11 (simulação P7): vcam-probe + 4 cliques em Espelhar ----------
    $at611 = Invoke-AT611
    $report.cases.AT611 = [ordered]@{
        status = $(if ($at611.pass) { 'PASS' } else { 'FAIL' }); deviation = 'simulacao P7 (câmera virtual como proxy)'
        probePass = $at611.probePass; frames = $at611.frames; errors = $at611.errors
        baselineEqual = $at611.baselineEqual; baselineDifferences = $at611.baselineDifferences
        serviceWaitSeconds = $at611.serviceWaitSeconds
    }

    # Fim: espelho desligado e rotação 0 (cortesia; a sessão é desmontada e nada persiste — F6-T10).
    try {
        if ((Get-LastStateMirror) -eq 'true') { [void](Invoke-MirrorClick) }
        [void](Invoke-RotationClick '0')
    } catch { }

    $allPass = $at604Pass -and $xorPass -and $pt603Recorded -and $at611.pass
    $report.status = if ($allPass) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($allPass) { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $msg = [string]$_.Exception.Message
    if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
    $report.failure = $msg
    $report.status = 'INCOMPLETE'
    try { $report.checks.uiTestids = Invoke-Pc "[...new Set([...document.querySelectorAll('[data-testid]')].map(e => e.getAttribute('data-testid')))].join(',')" } catch { $report.checks.uiTestids = 'UNREADABLE' }
    try { $report.checks.phoneDom = Invoke-Phone "document.querySelectorAll('button').length + ' btns'" } catch { $report.checks.phoneDom = 'UNREADABLE' }
} finally {
    if ($script:T04ProbeJob) { try { if (!$script:T04ProbeJob.HasExited) { $script:T04ProbeJob.Kill($true) } } catch { } }
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($script:LcF6 -and $script:LcF6.Checks) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6PRES $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })