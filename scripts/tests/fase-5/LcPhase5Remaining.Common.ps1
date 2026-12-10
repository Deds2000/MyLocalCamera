# LcPhase5Remaining.Common.ps1 — helpers compartilhados do harness F5-T13
# (Test-LcPhase5Remaining.ps1). Dot-source no escopo do chamador, que define:
# $work, $phone, $pkg, $clock, $report, $script:LcDeadlineSeconds, $token1 e
# $token2. Depende de Cdp.ps1 (Invoke-PreviewJS) e LcSamsungSession.ps1
# (Invoke-Lt302AdbPrivate, Get-PackageProcessId, Wait-LcUntil, Add-Stage) já
# dot-sourceados antes.
function Wait-Soft([scriptblock]$Condition, [int]$Seconds) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    while ($w.Elapsed.TotalSeconds -lt $Seconds) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 200 }
    return $false
}
# Mascara tokens completos em qualquer texto que vá para a evidência.
function Mask([string]$Text) {
    foreach ($t in @($token1, $token2)) { if ($t -and $Text) { $Text = $Text -replace [regex]::Escape($t), 'TOKEN' } }
    return $Text
}
function Invoke-PhoneAdb([string[]]$Arguments, [int]$TimeoutSeconds = 8) {
    return Invoke-Lt302AdbPrivate -Arguments (@('-s', $phone.Serial) + $Arguments) -TimeoutSeconds $TimeoutSeconds
}
function Get-Frames { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") }
function Get-DialogOpen { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')") }
function Get-DroppedChip { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-dropped-chip]')") }
function Get-LatencyReport { Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_latency_report')" }
function Get-CanvasRes { Invoke-PreviewJS "(() => { const c = document.querySelector('[data-testid=preview-image]'); return c ? (c.width + 'x' + c.height) : null; })()" }
function Fire-Connect([string]$Short) {
    # Fire-and-forget: `adb_connect` leva segundos e o CDP tem prazo de 8 s.
    Invoke-PreviewJS "(() => { window.__lcConnectError = null; window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$Short' }).catch(e => { window.__lcConnectError = String((e && e.message) || e); }); return true; })()" | Out-Null
}
function Get-ConnectError { Invoke-PreviewJS "window.__lcConnectError" }
function Set-Reverse([int]$P) { [void](Invoke-PhoneAdb @('reverse', "tcp:$P", "tcp:$P") 10) }
function Remove-Reverse([int]$P) { try { [void](Invoke-PhoneAdb @('reverse', '--remove', "tcp:$P")) } catch { } }
function Test-Reverse([int]$P) {
    $list = Invoke-PhoneAdb @('reverse', '--list')
    @($list -split "`n" | Where-Object { $_ -match [regex]::Escape("tcp:$P") }).Count -gt 0
}
function Stop-PhoneApp {
    if (Get-PackageProcessId $pkg) { [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', $pkg)) }
    [void](Wait-Soft { -not (Get-PackageProcessId $pkg) } 6)
    return -not (Get-PackageProcessId $pkg)
}
# pm clear + re-concessão de permissões => estado de pareamento novo (diálogo QR).
function Reset-Phone {
    [void](Invoke-PhoneAdb @('shell', 'pm', 'clear', $pkg) 15)
    foreach ($perm in 'android.permission.CAMERA', 'android.permission.RECORD_AUDIO', 'android.permission.POST_NOTIFICATIONS') {
        [void](Invoke-PhoneAdb @('shell', 'pm', 'grant', $pkg, $perm) 10)
    }
}
# Laço de stream: conta quadros, vigia o chip de dropped e amostra a latência
# (meio + fim). Devolve medidas (sem side-effect no pipeline — tudo atribuído).
function Invoke-StreamWindow([int]$Seconds) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $f0 = Get-Frames
    $chip = $false; $mid = $null
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'F5T13_TOTAL_DEADLINE' }
        try { if (Get-DroppedChip) { $chip = $true } } catch { }
        if ($null -eq $mid -and $sw.Elapsed.TotalSeconds -ge ($Seconds / 2)) { try { $mid = Get-LatencyReport } catch { } }
        Start-Sleep -Milliseconds 2000
    }
    $f1 = Get-Frames
    return [ordered]@{
        streamSeconds  = [int][Math]::Round($sw.Elapsed.TotalSeconds)
        framesDelta    = ($f1 - $f0)
        fps            = [math]::Round(($f1 - $f0) / [Math]::Max(1, $sw.Elapsed.TotalSeconds), 1)
        chipNeverSeen  = (-not $chip)
        latencyMid     = $mid
        latencyEnd     = (Get-LatencyReport)
        resolution     = (Get-CanvasRes)
    }
}
# ST-5.02: token completo no logcat (todos os buffers). Nunca registra a linha
# (conteria o token) — só contagem e a TAG de origem (classificação sanitizada).
function Scan-LogcatToken([string]$Tok) {
    if (-not $Tok) { return $null }
    $log = Invoke-PhoneAdb @('logcat', '-d', '-b', 'all') 25
    $hits = @($log -split "`n" | Where-Object { $_.Contains($Tok) })
    $tags = @($hits | ForEach-Object { if ($_ -match '^\d{2}-\d{2}\s+\S+\s+\d+\s+\d+\s+\w\s+(\S+)\s*:') { $matches[1] } else { 'unclassified' } } | Sort-Object -Unique)
    return [ordered]@{ count = $hits.Count; tags = @($tags) }
}
# ST-5.02 (critério do cartão): logcat FILTRADO PELO APP (PID do processo). A
# varredura completa acha o token na tag `adbd` (daemon do adb) porque o harness
# entrega o deep link via `adb shell am start`/`adb_connect` — artefato do canal
# de teste, não log do app. O app é single-process (manifest sem android:process);
# filtrar pelo PID isola os logs do app (plataforma/adb loga URI fora do controle
# do app — precedente F2-T13).
function Scan-AppLogcatToken([string]$Tok) {
    if (-not $Tok) { return $null }
    $pidOut = ([string](Invoke-PhoneAdb @('shell', 'pidof', $pkg) 8)).Trim()
    $appPid = @($pidOut -split '\s+' | Where-Object { $_ -match '^\d+$' }) | Select-Object -First 1
    if (-not $appPid) { return [ordered]@{ count = 0; appRunning = $false; note = 'app sem PID no momento da varredura' } }
    $log = Invoke-PhoneAdb @('logcat', '-d', '-b', 'all', "--pid=$appPid") 25
    $hits = @($log -split "`n" | Where-Object { $_.Contains($Tok) })
    return [ordered]@{ count = $hits.Count; appRunning = $true; appPid = $appPid }
}
# ST-5.02: token completo nos logs/perfil do desktop (grep; só a contagem sai).
# O trust store do servidor (`trust.json*` em app-data) NÃO é log — é o cofre
# de segredos do servidor (pair_token/device hashes); excluído por design.
function Scan-DesktopLogs([string[]]$Toks) {
    $hits = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $work -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @('.log', '.txt', '.json') -and $_.Name -notlike 'trust.json*' })) {
        foreach ($t in $Toks) {
            if ($t -and (Select-String -LiteralPath $f.FullName -Pattern $t -Quiet -ErrorAction SilentlyContinue)) { $hits++; break }
        }
    }
    return $hits
}
