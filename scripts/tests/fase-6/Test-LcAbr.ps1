# Test-LcAbr.ps1 — F6-T07: AT-6.06 + PT-6.04 (DESVIO ACEITO — simulação P2) e PT-6.05 no Samsung real + desktop real.
# Pré-condições do cartão: cena com textura (física — o harness NÃO controla; registra o que o chip mede),
# automático ligado e alvo 8000 (são os DEFAULTS do StateReducer/Messages — a 1ª linha "bitrate 8000 kbps
# (alvo 8000, auto=true)" do logcat é a prova em runtime).
# Critérios (cartão, passo 7):
#   AT606: broadcast SLOW_LINK (delayMs=300, seconds=20 — gancho de debug P2, receiver DUMP); 1ª linha
#          `bitrate N kbps` com N < 8000 em <= 5 s do broadcast (t_b = época da linha SlowLinkReceiver
#          no logcat — relógio do aparelho, sem dependência de sincronização com o PC).
#   PT604: contador do preview continua subindo durante os 20 s; dentro de 40 s após o fim do atraso
#          aparece linha com N maior que o mínimo atingido.
#   PT605: 60 s de sessão normal; bytes de STATS (60 msgs × 58 B = header 18 + JSON ~40; cadência 1 Hz
#          provada por stats_sent_once_per_second) vs bytes de vídeo (integral do chip preview-bitrate-chip
#          = video_kbps[0] do agregador 2 Hz, events_pump.rs:329); razão < 1%; números + método registrados.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Serial só nos 4 últimos caracteres (comum).
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 300)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot "..\..\..\docs\tests\evidence\fase-6\F6-T07\abr.json"
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
# A init do comum cria $clock próprio e $script:LcDeadlineSeconds=[int]::MaxValue; o harness assume o controle:
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
$script:T07StreamJob = $null

# Stream contínuo do logcat (StreamSession + SlowLinkReceiver) COM timestamps epoch (-v epoch).
# `-T 60` pega a cauda do ring buffer (linhas "bitrate ..." do início da sessão já podem ter saído).
function Start-LcLogcatStream {
    $file = Join-Path $script:LcF6.Work 'stream-abr.log'
    $proc = Start-Process -FilePath 'adb' `
        -ArgumentList @('-s', $script:LcF6.Phone.Serial, 'logcat', '-s', 'StreamSession:V', 'SlowLinkReceiver:V', '-T', '60', '-v', 'epoch') `
        -RedirectStandardOutput $file -PassThru -NoNewWindow
    $script:T07StreamJob = @{ Proc = $proc; File = $file }
    Start-Sleep -Milliseconds 1500
    if ($proc.HasExited) { throw 'T07_STREAM_DEAD' }
    return $file
}
function Stop-LcLogcatStream {
    if ($script:T07StreamJob) {
        try { if (!$script:T07StreamJob.Proc.HasExited) { $script:T07StreamJob.Proc.Kill() }; [void]$script:T07StreamJob.Proc.WaitForExit(3000) } catch { }
        $script:T07StreamJob = $null
    }
}
# Lê o stream com FileShare (o writer do adb segura o arquivo — receita T02/T08) e devolve as linhas.
function Read-LcStream([string]$File) {
    try {
        $fs = [IO.File]::Open($File, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $sr = [IO.StreamReader]::new($fs); $text = $sr.ReadToEnd(); $sr.Close()
        return @($text -split "`n" | Where-Object { $_ })
    } catch { return @() }
}
# Linhas `bitrate N kbps (alvo M, auto=X)` com época (formato -v epoch: espaços à esquerda — regex T08).
function Get-BitrateLines([string[]]$LogLines) {
    $out = @()
    foreach ($line in $LogLines) {
        if ($line -notmatch '^\s*(\d+(?:\.\d+)?)\s') { continue }
        $epoch = [double]$Matches[1]
        $m = [regex]::Match($line, 'bitrate (\d+) kbps \(alvo (\d+), auto=(true|false)\)')
        if ($m.Success) {
            $out += [ordered]@{ epoch = $epoch; kbps = [int]$m.Groups[1].Value; target = [int]$m.Groups[2].Value; auto = $m.Groups[3].Value }
        }
    }
    return $out
}
# Texto do chip de bitrate do desktop (ex.: "8,0 Mbps" / "0,1 Mbps" / "—").
function Get-ChipMbps {
    $t = Invoke-Pc "(() => { const c = document.querySelector('[data-testid=preview-bitrate-chip]'); return c ? c.textContent : ''; })()"
    $m = [regex]::Match([string]$t, '\d+(?:[.,]\d+)?')
    if ($m.Success) { return [double]($m.Value -replace ',', '.') }
    return $null
}

$report = [ordered]@{ task = 'F6-T07'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    # Build normal (sem features): o gancho P2 é do APK de debug (SlowLinkReceiver), não do desktop.
    $s = Start-LcF6Session
    $report.checks.session = $s.Checks
    $logFile = Start-LcLogcatStream

    # --- AT-6.06 / PT-6.04: broadcast SLOW_LINK (receiver DUMP — convenção T02: componente explícito) ---
    $bc = Invoke-PhoneAdb @('shell', 'am', 'broadcast', '-n', 'com.localcamera.app/com.localcamera.app.debug.SlowLinkReceiver', '-a', 'com.localcamera.app.debug.SLOW_LINK', '--ei', 'delayMs', '300', '--ei', 'seconds', '20') 10
    $report.checks.broadcast = (($bc -join ' ') -replace '\s+', ' ').Trim()
    $tB = $null
    Wait-Until {
        $lines = Read-LcStream $logFile
        foreach ($l in $lines) { if ($l -match 'SLOW_LINK delay=300 seconds=20' -and $l -match '^\s*(\d+(?:\.\d+)?)\s') { $script:T07tB = [double]$Matches[1]; break } }
        $null -ne $script:T07tB
    } 10 'T07_HOOK_NOT_ARMED'
    $tB = $script:T07tB
    $report.checks.hookEpoch = $tB

    # AT606a: 1ª linha `bitrate N kbps` com N < 8000 em <= 5 s de tB (espera ativa até 8 s;
    # timeout NÃO derruba a execução — vira AT606=FAIL com diagnóstico, não INCOMPLETE).
    $firstDrop = $null
    try {
        Wait-Until {
            $bl = Get-BitrateLines (Read-LcStream $logFile)
            foreach ($b in $bl) { if (($b.kbps -lt 8000) -and ($b.epoch -ge ($tB - 0.5)) -and ($b.epoch -le ($tB + 5))) { $script:T07firstDrop = $b; break } }
            $null -ne $script:T07firstDrop
        } 8 'T07_NO_DROP_IN_5S'
    } catch { $report.checks.at606Wait = [string]$_.Exception.Message }
    $firstDrop = $script:T07firstDrop

    # PT604a: contador do preview continua subindo durante os 20 s do gancho (amostra a cada 2 s).
    $framesSamples = @()
    $swH = [Diagnostics.Stopwatch]::StartNew()
    while ($swH.Elapsed.TotalSeconds -lt 20) {
        $framesSamples += [ordered]@{ ms = [int]$swH.Elapsed.TotalMilliseconds; frames = (Get-Frames) }
        Start-Sleep -Milliseconds 2000
    }
    $fDelta = $framesSamples[-1].frames - $framesSamples[0].frames
    $fStall = $false
    $zeroRun = 0; $maxZeroRun = 0
    for ($i = 1; $i -lt $framesSamples.Count; $i++) {
        $d = $framesSamples[$i].frames - $framesSamples[$i - 1].frames
        if ($d -lt 0) { $fStall = $true }
        if ($d -le 0) { $zeroRun++; if ($zeroRun -gt $maxZeroRun) { $maxZeroRun = $zeroRun } } else { $zeroRun = 0 }
    }
    if ($maxZeroRun -ge 3) { $fStall = $true }   # >= 6 s sem quadro novo (amostras de 2 s)

    # PT604b: dentro de 40 s após o fim do atraso (tB+20) aparece linha com N > mínimo atingido.
    $minBefore = 999999
    $blPre = Get-BitrateLines (Read-LcStream $logFile)
    foreach ($b in $blPre) { if ($b.kbps -lt $minBefore) { $minBefore = $b.kbps } }
    $recovery = $null
    $swR = [Diagnostics.Stopwatch]::StartNew()
    while ($swR.Elapsed.TotalSeconds -lt 40 -and $null -eq $recovery) {
        $bl = Get-BitrateLines (Read-LcStream $logFile)
        foreach ($b in $bl) {
            if ($b.epoch -ge ($tB + 20) -and ($b.kbps -gt $minBefore)) { $recovery = $b; break }
        }
        if ($null -eq $recovery) { Start-Sleep -Milliseconds 1000 }
    }
    $report.checks.recoveryWaitSeconds = [int]$swR.Elapsed.TotalSeconds
    $report.checks.minBeforeRecovery = $minBefore

    # --- PT-6.05: 60 s de sessão normal (gancho já expirou); amostra chip + preview a cada 1 s ---
    $pt605 = @()
    $swP = [Diagnostics.Stopwatch]::StartNew()
    $f0 = Get-Frames
    while ($swP.Elapsed.TotalSeconds -lt 60) {
        $pt605 += [ordered]@{ ms = [int]$swP.Elapsed.TotalMilliseconds; mbps = (Get-ChipMbps); frames = (Get-Frames) }
        Start-Sleep -Milliseconds 1000
    }
    $f1 = Get-Frames
    $mbpsVals = @($pt605 | ForEach-Object { $_.mbps } | Where-Object { $null -ne $_ })
    $meanMbps = if ($mbpsVals.Count -gt 0) { [math]::Round(($mbpsVals | Measure-Object -Average).Average, 3) } else { $null }
    $videoBytes = if ($null -ne $meanMbps) { [int64]($meanMbps * 125000 * 60) } else { $null }   # Mbps×1e6/8×60 s
    $statsBytes = 60 * 58                                                                                                                    # 60 msgs (1 Hz) × (18 B header + ~40 B JSON)
    $ratio = if ($videoBytes -and $videoBytes -gt 0) { [math]::Round($statsBytes / $videoBytes * 100, 4) } else { $null }                      # %

    # Linhas de bitrate completas (contexto: pré/pós broadcast) para a evidência.
    # Filtro epoch >= tB-120: o `-T 60` pode trazer linhas de execuções anteriores (ring buffer).
    $allLines = @(Get-BitrateLines (Read-LcStream $logFile) | Where-Object { $_.epoch -ge ($tB - 120) })
    $report.checks.bitrateLines = $allLines
    $report.checks.streamStats = [ordered]@{ lines = (Read-LcStream $logFile).Count; sizeBytes = (Get-Item -LiteralPath $logFile).Length }
    $report.checks.pt605 = [ordered]@{ samples = $pt605; sampleCount = $pt605.Count; meanMbps = $meanMbps; framesDelta = ($f1 - $f0); chipNulls = @($mbpsVals.Count -eq 0) }

    $at606Pass = ($null -ne $firstDrop) -and (-not $fStall) -and ($fDelta -gt 0)
    $pt604Pass = ($fDelta -gt 0) -and (-not $fStall) -and ($null -ne $recovery)
    $pt605Pass = ($null -ne $ratio) -and ($ratio -lt 1.0)
    $report.cases.AT606 = [ordered]@{
        status = $(if ($at606Pass) { 'PASS' } else { 'FAIL' })
        firstReduction = $firstDrop
        secondsFromBroadcast = $(if ($firstDrop) { [math]::Round($firstDrop.epoch - $tB, 2) } else { $null })
        limitSeconds = 5
        framesSamples = $framesSamples
        note = 'DESVIO ACEITO (simulacao P2): gancho SlowLinkReceiver (debug) soma +300 ms fila medida por 20 s -> AIMD reduz. tB = epoca da linha SLOW_LINK no logcat (relogio do aparelho).'
    }
    $report.cases.PT604 = [ordered]@{
        status = $(if ($pt604Pass) { 'PASS' } else { 'FAIL' })
        previewKeptRising = ($fDelta -gt 0 -and -not $fStall)
        framesDelta = $fDelta
        recoveryLine = $recovery
        recoverySecondsAfterHookEnd = $(if ($recovery) { [math]::Round($recovery.epoch - ($tB + 20), 2) } else { $null })
        limitSeconds = 40
        minBeforeRecovery = $minBefore
    }
    $report.cases.PT605 = [ordered]@{
        status = $(if ($pt605Pass) { 'PASS' } else { 'FAIL' })
        windowSeconds = 60
        videoBytesMeasured = $videoBytes
        statsBytesEstimate = $statsBytes
        ratioPercent = $ratio
        meanChipMbps = $meanMbps
        framesDelta = ($f1 - $f0)
        method = 'bytes video = media do chip preview-bitrate-chip (video_kbps[0] do agregador 2 Hz, events_pump.rs:329) x 60 s x 125000 B/Mbps; bytes STATS = 60 msgs x 58 B (header 18 B + JSON ~40 B; cadencia 1 Hz provada por stats_sent_once_per_second); razao = STATS/video em %.'
        note = 'Cena com textura e pre-condicao FISICA fora do controle do harness (mesa/ambiente — mesma raiz do bloqueio AT-6.13 do T05): se o chip medir bitrate muito baixo, a razao pode falhar pelo denominador, nao por STATS pesado; os numeros brutos ficam em checks.pt605.'
    }
} catch {
    $msg = [string]$_.Exception.Message
    if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
    $report.failure = $msg
    $report.status = 'INCOMPLETE'
    try { $report.checks.uiTestids = Invoke-Pc "[...new Set([...document.querySelectorAll('[data-testid]')].map(e => e.getAttribute('data-testid')))].join(',')" } catch { $report.checks.uiTestids = 'UNREADABLE' }
} finally {
    Stop-LcLogcatStream
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($script:LcF6 -and $script:LcF6.Checks -and !$report.checks.Contains('session')) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    # OrderedDictionary NÃO é [hashtable]: filtro de status via IDictionary (receita T02/T05/T08).
    if ($report.failure -eq 'NOT_STARTED') {
        $statuses = @($report.cases.Values | ForEach-Object {
            if ($_ -is [System.Collections.IDictionary] -and $_.Contains('status')) { [string]$_.status }
        })
        if ($statuses -contains 'FAIL') { $report.status = 'FAIL'; $report.failure = 'CHECKS_FAILED' }
        else { $report.status = 'PASS'; $report.failure = 'NONE' }
    }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    # Cópia de socorro do stream bruto para scratch (NÃO vai para a evidência — pode conter nome do PC).
    if ($script:LcF6 -and $script:LcF6.Work) {
        try { Copy-Item -LiteralPath (Join-Path $script:LcF6.Work 'stream-abr.log') -Destination 'C:\Users\PC\AppData\Local\Temp\opencode\t07-stream-last.log' -Force -ErrorAction SilentlyContinue } catch { }
        Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue
    }
    Write-Host "F6ABR $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })