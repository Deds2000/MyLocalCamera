# F7-T03 no Samsung real: PV-1..PV-5 (preview da câmera na tela Transmitindo do celular).
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Screenshots SÓ em pasta temporária
# (Work da sessão): cada captura é lida em memória, vira números (média/desvio/diferença de luma)
# e o arquivo (local e no aparelho) é apagado na hora. A evidência guarda apenas números.
#
# Retângulo do preview em pixels do aparelho (mesmo mapeamento do app):
#   marcador = getBoundingClientRect() do [data-testid=preview-marker] (CSS px, relativo à WebView)
#   x dpr = pixels do aparelho relativos à WebView; + origem da WebView na tela, lida de
#   `dumpsys activity top` (View Hierarchy: soma dos "esq,topo" dos ancestrais até a WebView),
#   para cobrir barra de status/recorte. Amostra-se só o miolo (8% de margem: cantos arredondados).
# Liveness = contadores nativos (getPreviewStats); screencap só em PV1 e PV4 (1 captura cada, nunca na janela de fps
# do PV2 nem antes de trocar câmera). Limiares: não-sólido = desvio de luma >= 5; sólido = desvio < 2.
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 540, [int]$FpsWindowSeconds = 60)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-7\F7-T03\preview.json'
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\fase-6\LcF6.Common.ps1')
Add-Type -AssemblyName System.Drawing
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root
$pkg = 'com.localcamera.app'
$script:WebOrigin = $null
$limits = [ordered]@{ liveMinStd = 5.0; solidMaxStd = 2.0; pcFpsMin = 28 }
function Get-LastState {
    $r = Invoke-Pc 'JSON.stringify(window.__lcStates.at(-1) || null)'
    if (-not $r -or $r -eq 'null') { return $null }
    return ($r | ConvertFrom-Json)
}
function Send-Set([string]$ItemsJson) {
    Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: $ItemsJson }).then(() => 'SENT', e => 'ERR:' + String((e && e.message) || e))"
}
function Get-LogcatStream { (Invoke-PhoneAdb @('logcat', '-d', '-s', 'StreamSession:V') 15) -join "`n" }
function Get-StreamMode {   # última linha STREAM_CONFIG: "1920x1080@30"
    $m = [regex]::Matches((Get-LogcatStream), 'STREAM_CONFIG (\d+x\d+@\d+)')
    if ($m.Count -eq 0) { return $null }
    return $m[$m.Count - 1].Groups[1].Value
}
function Get-FaceCount([string]$Face) { [regex]::Matches((Get-LogcatStream), "STREAM_CONFIG [^\r\n]*face=$Face").Count }
function Get-BatteryTenthsC {
    $o = (Invoke-PhoneAdb @('shell', 'dumpsys', 'battery') 10) -join "`n"
    if ($o -match 'temperature:\s*(\d+)') { return [int]$Matches[1] }
    return $null
}

# --- botões do app do celular (CDP do WebView) ---
$hideLabels = "['Esconder prévia','Hide preview']"; $showLabels = "['Mostrar prévia','Show preview']"
function Tap-PreviewButton([string]$Which) {   # 'hide' | 'show'
    $labels = if ($Which -eq 'hide') { $hideLabels } else { $showLabels }
    Tap-Phone "(() => { const b = [...document.querySelectorAll('button')].find(e => $labels.includes((e.textContent || '').trim())); if (!b) return 'NOT_FOUND'; b.click(); return 'CLICKED'; })()" "PV_TAP_$Which"
}
function Test-PreviewHiddenInPage {
    [bool](Invoke-Phone "[...document.querySelectorAll('button')].some(e => $showLabels.includes((e.textContent || '').trim()))")
}

# --- retângulo e pixels ---
function Get-WebViewOrigin {
    $lines = (Invoke-PhoneAdb @('shell', 'dumpsys', 'activity', 'top') 25) -split "`r?`n"
    $start = [Array]::FindIndex($lines, [Predicate[string]] { param($l) $l -match 'View Hierarchy:' })
    if ($start -lt 0) { throw 'PV_NO_VIEW_HIERARCHY' }
    $stack = [Collections.Generic.List[object]]::new()
    foreach ($l in $lines[($start + 1)..($lines.Count - 1)]) {
        if ($l -notmatch '^(\s*)(\S+)\{[0-9a-f]+ \S+ \S+ (-?\d+),(-?\d+)-(-?\d+),(-?\d+)') { continue }
        $depth = $Matches[1].Length; $cls = $Matches[2]; $left = [int]$Matches[3]; $top = [int]$Matches[4]
        while ($stack.Count -gt 0 -and $stack[$stack.Count - 1].depth -ge $depth) { $stack.RemoveAt($stack.Count - 1) }
        $px = 0; $py = 0
        if ($stack.Count -gt 0) { $px = $stack[$stack.Count - 1].x; $py = $stack[$stack.Count - 1].y }
        $node = @{ depth = $depth; x = $px + $left; y = $py + $top }
        $stack.Add($node)
        if ($cls -like '*WebView') { return @{ x = $node.x; y = $node.y } }
    }
    throw 'PV_NO_WEBVIEW_BOUNDS'
}
function Get-PreviewRect {
    $j = Invoke-Phone "(() => { const m = document.querySelector('[data-testid=preview-marker]'); if (!m) return null; const r = m.getBoundingClientRect(); return JSON.stringify({ x: r.left, y: r.top, w: r.width, h: r.height, dpr: window.devicePixelRatio }); })()"
    if (-not $j) { throw 'PV_NO_MARKER' }
    $r = $j | ConvertFrom-Json
    if (-not $script:WebOrigin) { $script:WebOrigin = Get-WebViewOrigin }
    $ix = 0.08 * $r.w * $r.dpr; $iy = 0.08 * $r.h * $r.dpr
    return @{
        x = [int]($script:WebOrigin.x + $r.x * $r.dpr + $ix); y = [int]($script:WebOrigin.y + $r.y * $r.dpr + $iy)
        w = [int]($r.w * $r.dpr - 2 * $ix); h = [int]($r.h * $r.dpr - 2 * $iy)
    }
}
# Uma captura -> grade de luma do retângulo (números). O PNG nunca fica no disco após a leitura.
function Get-LumaGrid($Rect, [int]$Step = 8) {
    $remote = '/data/local/tmp/lcpv.png'
    $local = Join-Path $script:LcF6.Work 'pv-shot.png'
    try {
        [void](Invoke-PhoneAdb @('shell', 'screencap', '-p', $remote) 15)
        [void](Invoke-PhoneAdb @('pull', $remote, $local) 20)
    }
    finally { try { [void](Invoke-PhoneAdb @('shell', 'rm', '-f', $remote) 8) } catch { } }
    $bytes = [IO.File]::ReadAllBytes($local); Remove-Item -LiteralPath $local -Force
    $ms = [IO.MemoryStream]::new($bytes); $bmp = [Drawing.Bitmap]::new($ms)
    try {
        if ($Rect.w -lt 16 -or $Rect.h -lt 16 -or ($Rect.x + $Rect.w) -gt $bmp.Width -or ($Rect.y + $Rect.h) -gt $bmp.Height) { throw "PV_RECT_OUT_OF_SCREEN:$($bmp.Width)x$($bmp.Height)" }
        $vals = [Collections.Generic.List[double]]::new()
        for ($yy = $Rect.y; $yy -lt $Rect.y + $Rect.h; $yy += $Step) {
            for ($xx = $Rect.x; $xx -lt $Rect.x + $Rect.w; $xx += $Step) {
                $c = $bmp.GetPixel($xx, $yy); $vals.Add(0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B)
            }
        }
        return , $vals.ToArray()
    }
    finally { $bmp.Dispose(); $ms.Dispose() }
}
function Get-Std([double[]]$a) {
    $mean = ($a | Measure-Object -Average).Average
    $var = ($a | ForEach-Object { ($_ - $mean) * ($_ - $mean) } | Measure-Object -Average).Average
    return @{ mean = [math]::Round($mean, 2); std = [math]::Round([math]::Sqrt($var), 2) }
}
# Liveness principal: contadores nativos (getPreviewStats via CDP). Promise -> 2 passos (Invoke-Phone é síncrono).
function Get-PreviewStats {
    [void](Invoke-Phone "(() => { window.__pvStats = null; window.Capacitor.Plugins.LocalCamera.getPreviewStats().then(r => { window.__pvStats = JSON.stringify(r); }, e => { window.__pvStats = JSON.stringify({ error: String((e && e.message) || e) }); }); return true; })()")
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 200
        $j = Invoke-Phone 'window.__pvStats'
        if ($j) { $o = $j | ConvertFrom-Json; if ($o.error) { throw "PV_STATS_ERROR:$($o.error)" }; return $o }
    }
    throw 'PV_NO_STATS'
}
function Measure-StatsLive([int]$Seconds = 8) {   # vivo = framesShown sobe, overlay visível, rect != 0, último quadro < 2 s
    $sw = [Diagnostics.Stopwatch]::StartNew(); $a = Get-PreviewStats; $last = $null
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        Start-Sleep -Milliseconds 1200
        $b = Get-PreviewStats
        $ok = [bool]($b.overlayVisible -and $b.sinkAttached -and $b.wanted -and $b.rect.w -gt 0 -and $b.rect.h -gt 0 -and
            ($b.framesShown -gt $a.framesShown) -and $b.lastFrameAgeMs -ge 0 -and $b.lastFrameAgeMs -lt 2000)
        $last = [ordered]@{ live = $ok; framesShownDelta = ($b.framesShown - $a.framesShown); framesShown = $b.framesShown
            framesAnalyzed = $b.framesAnalyzed; framesOffered = $b.framesOffered; lastFrameAgeMs = $b.lastFrameAgeMs
            wanted = $b.wanted; sinkAttached = $b.sinkAttached; overlayVisible = $b.overlayVisible; available = $b.available
            rectW = $b.rect.w; rectH = $b.rect.h }
        if ($ok) { break }
        $a = $b
    }
    return $last
}
# Checagem visual: UMA captura (só PV1/PV4); devolve média/desvio de luma do miolo do retângulo.
function Measure-Pixels {
    $rect = Get-PreviewRect
    $sd = Get-Std (Get-LumaGrid $rect)
    return [ordered]@{ mean = $sd.mean; std = $sd.std; rectX = $rect.x; rectY = $rect.y; rectW = $rect.w; rectH = $rect.h
        webOriginX = $script:WebOrigin.x; webOriginY = $script:WebOrigin.y }
}
function Adb([string[]]$a, [int]$t = 10) { Invoke-PhoneAdb @($a | Where-Object { $_ }) $t }
function Get-AppPid {   # pidof sai com código 1 quando o app não roda -> $null
    try { $o = ((Adb @('shell', 'pidof', 'com.localcamera.app') 8) -join ' ').Trim(); if ($o -match '^(\d+)') { return [int]$Matches[1] } } catch { }
    return $null
}
function Switch-Face([string]$Face) {
    $before = Get-FaceCount $Face
    $send = Send-Set "[{ key: 'camera.active', value: '$Face' }]"
    if ($send -ne 'SENT') { throw "PV_SWITCH_SEND:$send" }
    Wait-Until { (Get-FaceCount $Face) -gt $before } 15 "PV_SWITCH_$Face"
}
function Measure-PixelsSolid {
    $px = Measure-Pixels
    return @{ solid = ($px.std -lt $limits.solidMaxStd); px = $px }
}
function Test-FramesRising([int]$Seconds = 3) { $f0 = Get-Frames; Start-Sleep -Seconds $Seconds; return ((Get-Frames) -gt $f0) }
$report = [ordered]@{ task = 'F7-T03'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null)
    limits = $limits; cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
# Cada caso falha sozinho (FAIL com código); só o prazo total aborta tudo.
function Invoke-Case([string]$Name, [scriptblock]$Body) {
    try { $report.cases[$Name] = & $Body }
    catch {
        $msg = [string]$_.Exception.Message
        if ($msg -eq 'F4S_TOTAL_DEADLINE') { throw }
        $report.cases[$Name] = [ordered]@{ status = 'FAIL'; error = $msg.Substring(0, [Math]::Min(160, $msg.Length)) }
    }
}
function Get-Status([bool]$Ok) { if ($Ok) { 'PASS' } else { 'FAIL' } }
try {
    $s = Start-LcF6Session
    $report.checks.session = $s.Checks
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  return window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id }).then(() => true);
})()
'@ | Out-Null
    Start-PhoneCdp
    Wait-Until {
        $r = Invoke-Phone "(() => { if (document.querySelector('[data-testid=preview-marker]')) return 'READY'; const c = [...document.querySelectorAll('button')].find(e => ['Continuar','Continue'].includes((e.textContent || '').trim())); if (c && !c.disabled) c.click(); return 'WAIT'; })()"
        $r -eq 'READY'
    } 40 'PV_NO_STREAMING_UI'
    if (Test-PreviewHiddenInPage) { Tap-PreviewButton 'show' }   # escolha salva de um run anterior
    Start-Sleep -Seconds 3   # primeiros quadros do preview nativo
    Invoke-Case 'PV1' {
        $face = 'back'
        $m = Measure-StatsLive 10
        $px = Measure-Pixels
        $notSolid = ($px.std -ge $limits.liveMinStd)
        if (-not $notSolid) {   # traseira de frente para a mesa fica quase preta: repete na frontal, depois volta
            $backPx = $px; Switch-Face 'front'; Start-Sleep -Seconds 3; $face = 'front'
            $m = Measure-StatsLive 10; $px = Measure-Pixels; $notSolid = ($px.std -ge $limits.liveMinStd)
            Switch-Face 'back'; Start-Sleep -Seconds 2
        }
        [ordered]@{ status = (Get-Status ($m.live -and $notSolid)); cameraUsedForPixels = $face; backPixelsIfFallback = $backPx; stats = $m; pixels = $px; pixelsNotSolid = $notSolid }
    }
    Invoke-Case 'PV2' {   # sem screencap dentro da janela de fps
        $modeStart = Get-StreamMode; $t0 = Get-BatteryTenthsC
        $fps = @(); $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt $FpsWindowSeconds) {
            Start-Sleep -Seconds 5
            $r = Get-PreviewRate; if ($null -ne $r.fps) { $fps += [double]$r.fps }
        }
        $endLive = Measure-StatsLive 6
        $modeEnd = Get-StreamMode; $t1 = Get-BatteryTenthsC
        $sorted = @($fps | Sort-Object); $median = if ($sorted.Count) { $sorted[[int][math]::Floor(($sorted.Count - 1) / 2)] } else { 0 }
        $ok = ($sorted.Count -ge 8) -and ($median -ge $limits.pcFpsMin) -and ($modeStart -eq '1920x1080@30') -and ($modeEnd -eq $modeStart) -and $endLive.live
        [ordered]@{ status = (Get-Status $ok); windowSeconds = [int]$sw.Elapsed.TotalSeconds; samples = $sorted.Count
            fpsMedian = $median; fpsMin = $(if ($sorted.Count) { $sorted[0] } else { $null }); streamModeStart = $modeStart; streamModeEnd = $modeEnd
            previewLiveAtEnd = $endLive.live; framesShownDelta = $endLive.framesShownDelta; batteryTenthsCStart = $t0; batteryTenthsCEnd = $t1 }
    }
    Invoke-Case 'PV3' {   # sem screencap: o tráfego do PNG pelo mesmo adb USB congestiona o túnel de vídeo
        $rounds = @()
        foreach ($face in @('front', 'back', 'front', 'back')) {
            Switch-Face $face
            Wait-Until { $st = Get-LastState; $st -and $st.s.camera.active -eq $face } 8 "PV3_NO_STATE_$face"
            $m = Measure-StatsLive 8; $rising = Test-FramesRising 2
            $rounds += [ordered]@{ face = $face; pcFramesRising = $rising; previewLive = $m.live; framesShownDelta = $m.framesShownDelta; lastFrameAgeMs = $m.lastFrameAgeMs }
        }
        $bad = @($rounds | Where-Object { -not $_.pcFramesRising -or -not $_.previewLive })
        [ordered]@{ status = (Get-Status ($bad.Count -eq 0)); rounds = $rounds }
    }
    Invoke-Case 'PV4' {
        Tap-PreviewButton 'hide'; Start-Sleep -Seconds 2
        $hs = Get-PreviewStats
        $solid = Measure-PixelsSolid
        $f0 = Get-Frames; Start-Sleep -Seconds 5; $f1 = Get-Frames
        $rate = Get-PreviewRate
        Tap-PreviewButton 'show'; Start-Sleep -Seconds 2
        $live = Measure-StatsLive 8
        $ok = (-not $hs.overlayVisible) -and (-not $hs.wanted) -and $solid.solid -and ($f1 -gt $f0) -and $live.live -and ([double]$rate.fps -ge $limits.pcFpsMin)
        [ordered]@{ status = (Get-Status $ok); hiddenOverlayVisible = $hs.overlayVisible; hiddenWanted = $hs.wanted; hiddenSolid = $solid.solid
            hiddenPixels = $solid.px; pcFramesDuringHide = ($f1 - $f0); pcFpsWhileHidden = $rate.fps; liveAfterShow = $live.live
            framesShownDeltaAfterShow = $live.framesShownDelta }
    }
    Invoke-Case 'PV6' {   # Girar: stats.rotation segue o STATE da câmera ativa em <= 1 s; sem screencap
        $rounds = @()
        foreach ($i in 1..4) {
            $t0 = [Diagnostics.Stopwatch]::StartNew()
            Tap-Phone "(() => { const b = [...document.querySelectorAll('button')].find(e => ['Girar','Rotate'].includes((e.textContent || '').trim())); if (!b) return 'NOT_FOUND'; b.click(); return 'CLICKED'; })()" 'PV6_TAP'
            $ok = $false; $stRot = $null; $pvRot = $null; $ms = -1
            while ($t0.Elapsed.TotalMilliseconds -lt 1500 -and -not $ok) {
                $st = Get-LastState; $face = [string]$st.s.camera.active
                $stRot = [int]$st.s.presentation.rotation.$face
                $ps = Get-PreviewStats; $pvRot = [int]$ps.rotation
                $ok = ($stRot -eq $pvRot) -and ($stRot -eq ($i * 90) % 360)
                if ($ok) { $ms = [int]$t0.Elapsed.TotalMilliseconds } else { Start-Sleep -Milliseconds 100 }
            }
            $rounds += [ordered]@{ tap = $i; stateRotation = $stRot; previewRotation = $pvRot; followed = $ok; msToFollow = $ms }
            Start-Sleep -Milliseconds 500
        }
        $live = Measure-StatsLive 8
        $bad = @($rounds | Where-Object { -not $_.followed -or $_.msToFollow -gt 1000 })
        [ordered]@{ status = (Get-Status (($bad.Count -eq 0) -and $live.live)); rounds = $rounds; previewLiveAfter = $live.live; mirrored = (Get-PreviewStats).mirrored }
    }
    Invoke-Case 'PV5' {
        $pid0 = Get-AppPid
        [void](Adb @('shell', 'input', 'keyevent', 'KEYCODE_HOME'))
        Start-Sleep -Seconds 3; $fB = Get-Frames; Start-Sleep -Seconds 7; $fC = Get-Frames
        [void](Adb @('shell', 'am', 'start', '-n', 'com.localcamera.app/com.localcamera.app.MainActivity') 15)
        Wait-Until { try { [bool](Invoke-Phone "!!document.querySelector('[data-testid=preview-marker]')") } catch { $false } } 20 'PV5_UI_NOT_BACK'
        Start-Sleep -Seconds 3
        $fD = Get-Frames; Start-Sleep -Seconds 2; $fE = Get-Frames
        $live = Measure-StatsLive 10; $pid1 = Get-AppPid
        $during = ($fC -gt $fB); $after = ($fE -gt $fD)
        [ordered]@{ status = (Get-Status ($during -and $after -and $live.live -and ($null -ne $pid0) -and ($pid0 -eq $pid1)))
            pcFramesRisingInBackground = $during; framesInBackground = ($fC - $fB); pcFramesRisingAfterReopen = $after
            previewLiveAfterReopen = $live.live; framesShownDelta = $live.framesShownDelta; samePid = ($pid0 -eq $pid1) }
    }
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    $report.status = 'INCOMPLETE'
} finally {
    try { if ($script:LcF6 -and (Test-PreviewHiddenInPage)) { Tap-PreviewButton 'show' } } catch { }
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    if ($report.cleanup -is [Collections.IDictionary]) { $report.cleanup['screenshotsInRepo'] = $false }
    if ($script:LcF6 -and $script:LcF6.Checks -and !$report.checks.Contains('session')) { $report.checks.session = $script:LcF6.Checks }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    if ($report.failure -eq 'NOT_STARTED') {
        $statuses = @($report.cases.Values | ForEach-Object { [string]$_.status })
        if ($statuses.Count -lt 6 -or $statuses -contains 'FAIL') { $report.status = 'FAIL'; $report.failure = 'CHECKS_FAILED' }
        else { $report.status = 'PASS'; $report.failure = 'NONE' }
    }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F7PREVIEW $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
