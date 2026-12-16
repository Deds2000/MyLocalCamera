# Test-LcKeyframe.ps1 — F6-T08: AT-6.07 (DESVIO ACEITO — simulação P3) no Samsung real + desktop real.
# Sobe o desktop com a feature `test-hooks` e LOCALCAMERA_TEST_DROP_FRAME_ONCE=1: o gancho derruba
# um quadro NÃO-key por volta do quadro 300 (~10 s a 30 fps) → o PC emite REQUEST_KEYFRAME → o
# celular (APK do T08) registra "REQUEST_KEYFRAME recebido (atendido=true)" no logcat.
# Critérios (cartão, passo 5):
#   AT607a: ≥1 linha logcat `atendido=true` com timestamp ≥ t0+5 s, onde t0 = último STREAM_CONFIG
#           (início do vídeo). O filtro separa o pedido do gancho (~t0+10 s) de uma possível corrida
#           de abertura (t0+0–2 s) — o gancho é a causa exigida pelo cartão.
#   AT607b: o preview não congela — amostra o contador a cada 200 ms por 5 s; nenhum intervalo sem
#           quadro novo > 1500 ms. LIMITE (desvio registrado): `data-preview-frames` é atualizado
#           por um setInterval de 1 s (PreviewCanvas.tsx:48-54) → piso ~1,0-1,2 s mesmo saudável;
#           limiar 1500 ms = piso + margem; detecta congelamento ≥ ~0,3 s (mais estrito que a
#           intenção de 1 s do cartão, pois o sinal não resolve intervalos < 1 s).
# Corroboração registrada (não é critério): contagem de `atendido=false` (duplicatas suprimidas =
# limitador do celular) e presença/ausência da linha do gancho no launcher.log — o subscriber do
# desktop é somente ErrorCounter (error_counter.rs:131, sem fmt layer), então o `tracing::warn!`
# do gancho NÃO é observável em log; por isso a causalidade vem do filtro de timestamps acima.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Serial só com 4 caracteres (comum).
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 240)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot "..\..\..\docs\tests\evidence\fase-6\F6-T08\keyframe.json"
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
# A init do comum cria $clock próprio e $script:LcDeadlineSeconds=[int]::MaxValue; o harness assume o controle:
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
$script:T08StreamJob = $null

# Stream contínuo do logcat (tag StreamSession) para arquivo, COM timestamps epoch (-v epoch) —
# o formato padrão (brief) não traz timestamp e o filtro de causalidade depende dele. `-T 60`
# pega a cauda do ring buffer (o STREAM_CONFIG da sessão atual já aconteceu antes do capture).
function Start-LcLogcatStream {
    $file = Join-Path $script:LcF6.Work 'stream-keyframe.log'
    $proc = Start-Process -FilePath 'adb' `
        -ArgumentList @('-s', $script:LcF6.Phone.Serial, 'logcat', '-s', 'StreamSession:V', '-T', '60', '-v', 'epoch') `
        -RedirectStandardOutput $file -PassThru -NoNewWindow
    $script:T08StreamJob = @{ Proc = $proc; File = $file }
    Start-Sleep -Milliseconds 1500
    if ($proc.HasExited) { throw 'T08_STREAM_DEAD' }
    return $file
}
function Stop-LcLogcatStream {
    if ($script:T08StreamJob) {
        try { if (!$script:T08StreamJob.Proc.HasExited) { $script:T08StreamJob.Proc.Kill() }; [void]$script:T08StreamJob.Proc.WaitForExit(3000) } catch { }
        $script:T08StreamJob = $null
    }
}

$report = [ordered]@{ task = 'F6-T08'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    # Variável do gancho: propaga launcher → pnpm → tauri → desktop.exe (mesmo mecanismo do
    # LOCALCAMERA_FORCE_SW_DECODE do Start-LcF6Session). Desktop pré-compilado com --features test-hooks.
    $env:LOCALCAMERA_TEST_DROP_FRAME_ONCE = '1'
    $s = Start-LcF6Session -TauriFeatures 'test-hooks'
    $report.checks.session = $s.Checks
    # Stream de logcat após a conexão (Start-LcF6Session já esperou o 1º quadro); `-T 60` cobre o
    # STREAM_CONFIG anterior ao capture. O gancho dispara ~7 s depois deste ponto (quadro 300).
    $logFile = Start-LcLogcatStream
    # Passo 5.2: espera o contador do preview passar de 450 (~15 s a 30 fps): gancho e recuperação já ocorreram.
    Wait-Until { (Get-Frames) -gt 450 } 90 'T08_FRAMES_450'
    $report.checks.frames450 = Get-Frames
    # Passo 5.4: amostra o contador a cada 200 ms por 5 s; gap = intervalo entre aumentos.
    $swS = [Diagnostics.Stopwatch]::StartNew()
    $lastVal = Get-Frames
    $lastChangeMs = 0
    $maxGapMs = 0
    $samples = @()
    while ($swS.Elapsed.TotalSeconds -lt 5) {
        $v = Get-Frames
        $ms = [int]$swS.Elapsed.TotalMilliseconds
        $samples += [ordered]@{ ms = $ms; frames = $v }
        if ($v -ne $lastVal) {
            $gap = $ms - $lastChangeMs
            if ($gap -gt $maxGapMs) { $maxGapMs = $gap }
            $lastChangeMs = $ms
            $lastVal = $v
        }
        Start-Sleep -Milliseconds 200
    }
    $deltaFrames = $samples[-1].frames - $samples[0].frames
    # Passo 5.3: análise do logcat — t0 = último STREAM_CONFIG; pedidos "tardios" (≥ t0+5 s) = do gancho.
    Start-Sleep -Milliseconds 500
    # Leitura com FileShare (o writer do adb segura o arquivo — fracasso de compartilhamento
    # medido no T02) + diagnóstico de tamanho/linhas gravado na evidência.
    # Formato observado (teste isolado): threadtime com epoch à esquerda e ESPAÇOS antes
    # ("         1797426011.034  pid  tid I tag : msg") — a regex tolera espaços e inteiros.
    $logContent = ''
    $logStats = [ordered]@{ sizeBytes = 0; lines = 0; readError = $null }
    try {
        $fs = [IO.File]::Open($logFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $sr = [IO.StreamReader]::new($fs); $logContent = $sr.ReadToEnd(); $sr.Close()
        $logStats.sizeBytes = (Get-Item -LiteralPath $logFile).Length
    } catch { $logStats.readError = [string]$_.Exception.Message.Substring(0, [Math]::Min(120, $_.Exception.Message.Length)) }
    $logLines = @($logContent -split "`n" | Where-Object { $_ })
    $logStats.lines = $logLines.Count
    $report.checks.logcat = $logStats
    $reqRe = [regex]'REQUEST_KEYFRAME recebido \(atendido=(true|false)\)'
    $t0 = $null
    $t0Source = 'none'
    $firstEpoch = $null
    foreach ($line in $logLines) {
        if ($line -notmatch '^\s*(\d+(?:\.\d+)?)\s') { continue }
        $epoch = [double]$Matches[1]
        if ($null -eq $firstEpoch) { $firstEpoch = $epoch }
        if ($line -match 'STREAM_CONFIG ') { $t0 = $epoch; $t0Source = 'streamConfig' }
    }
    $baseEpoch = if ($null -ne $t0) { $t0 } elseif ($null -ne $firstEpoch) { $firstEpoch; $t0Source = 'firstLine' } else { $null }
    $reqTrueLate = 0; $reqFalse = 0; $reqTrueEarly = 0; $firstLateLine = $null
    if ($null -ne $baseEpoch) {
        foreach ($line in $logLines) {
            if ($line -notmatch '^\s*(\d+(?:\.\d+)?)\s') { continue }
            $epoch = [double]$Matches[1]
            $m = $reqRe.Match($line)
            if (!$m.Success) { continue }
            if ($m.Groups[1].Value -eq 'false') { $reqFalse++; continue }
            if ($epoch -ge ($baseEpoch + 5)) { $reqTrueLate++; if (!$firstLateLine) { $firstLateLine = $line.Trim() } } else { $reqTrueEarly++ }
        }
    }
    $gapPass = ($maxGapMs -le 1500) -and ($deltaFrames -gt 0)
    $report.checks.samples = $samples
    $report.checks.keyframeLines = [ordered]@{ trueLate = $reqTrueLate; trueEarly = $reqTrueEarly; false = $reqFalse }
    $report.checks.t0Source = $t0Source
    $report.cases.AT607 = [ordered]@{
        status = $(if (($reqTrueLate -ge 1) -and $gapPass) { 'PASS' } else { 'FAIL' })
        keyframeRequestsTrueLate = $reqTrueLate
        keyframeRequestsTrueEarly = $reqTrueEarly
        keyframeRequestsSuppressed = $reqFalse
        firstLateLine = $firstLateLine
        maxGapMs = $maxGapMs
        deltaFrames = $deltaFrames
        samples = $samples.Count
        thresholdMs = 1500
        note = 'DESVIO ACEITO (simulacao P3 + resolucao do sinal): gancho test-hooks derruba 1 quadro nao-key ~quadro 300 (~t0+10 s); criterio = pedido atendido >= t0+5 s (causalidade do gancho) + gap <= 1500 ms. data-preview-frames atualiza por setInterval de 1 s (PreviewCanvas.tsx:48-54): piso ~1,0-1,2 s mesmo saudavel; limiar 1500 ms = piso + margem (detecta congelamento >= ~0,3 s). O tracing::warn do gancho nao e observavel (subscriber sem fmt layer - error_counter.rs:131).'
    }
} catch {
    $msg = [string]$_.Exception.Message
    if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
    $report.failure = $msg
    $report.status = 'INCOMPLETE'
    # Diagnóstico de falha intermitente (RS_NO_PREVIEW do T03): testids no DOM no instante da falha.
    try { $report.checks.uiTestids = Invoke-Pc "[...new Set([...document.querySelectorAll('[data-testid]')].map(e => e.getAttribute('data-testid')))].join(',')" } catch { $report.checks.uiTestids = 'UNREADABLE' }
} finally {
    Stop-LcLogcatStream
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($script:LcF6 -and $script:LcF6.Checks -and !$report.checks.Contains('session')) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    # OrderedDictionary ([ordered]@{}) NÃO é [hashtable]: o filtro de status usa IDictionary (receita T02/T05).
    # Caminho de sucesso: failure segue NOT_STARTED até aqui (catch marca failure=<msg> e mantém INCOMPLETE).
    if ($report.failure -eq 'NOT_STARTED') {
        $statuses = @($report.cases.Values | ForEach-Object {
            if ($_ -is [System.Collections.IDictionary] -and $_.Contains('status')) { [string]$_.status }
        })
        if ($statuses -contains 'FAIL') { $report.status = 'FAIL'; $report.failure = 'CHECKS_FAILED' }
        else { $report.status = 'PASS'; $report.failure = 'NONE' }
    }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    # Cópia de socorro do stream bruto para scratch (NÃO vai para a evidência — pode conter nome
    # do PC na linha WELCOME); permite pós-mortem se o parse falhar de novo.
    if ($script:LcF6 -and $script:LcF6.Work) {
        try { Copy-Item -LiteralPath (Join-Path $script:LcF6.Work 'stream-keyframe.log') -Destination 'C:\Users\PC\AppData\Local\Temp\opencode\t08-stream-last.log' -Force -ErrorAction SilentlyContinue } catch { }
        Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue
    }
    Write-Host "F6KEYFRAME $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })