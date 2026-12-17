# LcF10.Common.ps1 - helpers do F10-T13 (dot-sourceable; nada roda alem da init).
# Reusa LcInstalled.Common.ps1 (que reusa LcF6.Common.ps1): sessao do exe via CDP, Samsung por USB, backup/restauro do appData.
# Regras: nunca `adb kill-server`, logcat SEMPRE filtrado (LcLens/LcControls), serial nunca em evidencia, nunca restaurar trust.json.
. (Join-Path $PSScriptRoot '..\fase-9\LcInstalled.Common.ps1')

$script:LcLogFile = $null
$script:LcRunDir = $null
$script:LcReport = $null
$script:LcClock10 = [Diagnostics.Stopwatch]::StartNew()

# --- Log incremental e estagio (o launcher vigia o LastWriteTime do log e o orcamento do estagio) ----------------
function Write-LcLog([string]$Msg) {
    $line = '[{0:000}s] {1}' -f [int]$script:LcClock10.Elapsed.TotalSeconds, $Msg
    Write-Host $line
    if ($script:LcLogFile) { try { Add-Content -LiteralPath $script:LcLogFile -Value $line -Encoding utf8 } catch { } }
}
function Set-LcStage([string]$Name, [int]$Inactivity = 90) {
    if ($script:LcClock10.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'F10_TOTAL_DEADLINE' }
    if ($script:LcRunDir) {
        [IO.File]::WriteAllText((Join-Path $script:LcRunDir 'stage.json'), (@{ name = $Name; inactivitySeconds = $Inactivity } | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
    }
    $script:LcReport.stages.Add("$Name@$([int]$script:LcClock10.Elapsed.TotalSeconds)s")
    Write-LcLog "STAGE $Name (inatividade max ${Inactivity}s)"
    Save-LcReport
}
function Save-LcReport {
    if ($script:LcRunDir -and $script:LcReport) {
        try { [IO.File]::WriteAllText((Join-Path $script:LcRunDir 'partial.json'), ($script:LcReport | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false)) } catch { }
    }
}

# --- Sondas no PC (injetadas uma vez no WebView do app) -------------------------------------------------------
function Install-LcProbes {
    Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  // Quadros desenhados (drawImage no canvas da previa): instante de cada um, em ms de epoch.
  window.__lcFrames = [];
  const orig = CanvasRenderingContext2D.prototype.drawImage;
  CanvasRenderingContext2D.prototype.drawImage = function (...a) {
    const r = orig.apply(this, a);
    if (this.canvas && this.canvas.getAttribute('data-testid') === 'preview-image') {
      const w = window.__lcFrames; w.push(performance.timeOrigin + performance.now());
      if (w.length > 6000) w.splice(0, 2000);
    }
    return r;
  };
  // Luma media (Rec.601) dos pixels ja decodificados e desenhados no canvas da previa.
  window.__lcLuma = () => {
    const c = document.querySelector('[data-testid=preview-image]'); if (!c || !c.width) return -1;
    const d = c.getContext('2d').getImageData(0, 0, c.width, c.height).data; let s = 0, n = 0;
    for (let i = 0; i < d.length; i += 28) { s += 0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2]; n++; }
    return n ? s / n : -1;
  };
  // Espera (no proprio WebView) o 1o STATE com t >= since que satisfaz pred; resolve em <= timeout ms.
  window.__lcWait = (since, pred, timeout) => new Promise(res => {
    const t0 = Date.now();
    const chk = () => {
      const h = window.__lcStates.find(x => x.t >= since && pred(x.s));
      if (h) return res(JSON.stringify({ ok: true, t: h.t, s: h.s }));
      if (Date.now() - t0 > timeout) return res(JSON.stringify({ ok: false }));
      setTimeout(chk, 25);
    };
    chk();
  });
  return true;
})()
'@ | Out-Null
}

# SET via o mesmo comando Tauri da UI (setCameraValues -> send_camera_set). Devolve o instante (ms epoch) do envio.
function Send-LcSet([string]$Key, $Value) {
    $v = $Value | ConvertTo-Json -Compress
    return [long](Invoke-Pc "(async () => { const t = Date.now(); await window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: '$Key', value: $v }] }); return t; })()")
}
# Espera um STATE (depois de $Since) que satisfaz o predicado JS (funcao de s). Devolve @{ ok; t; s }.
function Wait-LcState([long]$Since, [string]$PredJs, [int]$Ms = 6000) {
    $r = Invoke-Pc "window.__lcWait($Since, s => ($PredJs), $Ms)"
    return ($r | ConvertFrom-Json)
}
function Get-LcLastState {
    $r = Invoke-Pc 'JSON.stringify((window.__lcStates.at(-1) || {}).s || null)'
    if (-not $r -or $r -eq 'null') { return $null }
    return ($r | ConvertFrom-Json)
}

# --- Quadros e luma ----------------------------------------------------------------------------------------------
function Get-LcFrameTimes([long]$From, [long]$To) {
    $r = Invoke-Pc "JSON.stringify(window.__lcFrames.filter(t => t >= $From && t <= $To))"
    return @(($r | ConvertFrom-Json) | ForEach-Object { [double]$_ })
}
# Maior intervalo sem quadro em [From,To] (inclui as bordas) e melhor janela de 1 s (quadros) iniciada em [From, To-1000].
function Measure-LcFrames([long]$From, [long]$To) {
    $t = @(Get-LcFrameTimes $From $To | Sort-Object)
    $pts = @([double]$From) + $t + @([double]$To)
    $gap = 0.0; for ($i = 1; $i -lt $pts.Count; $i++) { $gap = [Math]::Max($gap, $pts[$i] - $pts[$i - 1]) }
    $best = 0
    for ($s = [double]$From; $s -le $To - 1000; $s += 100) { $n = @($t | Where-Object { $_ -ge $s -and $_ -lt $s + 1000 }).Count; if ($n -gt $best) { $best = $n } }
    return [ordered]@{ frames = $t.Count; maxGapMs = [int]$gap; bestFps1s = $best }
}
function Get-LcLuma([int]$Samples = 5) {
    $v = @(); for ($i = 0; $i -lt $Samples; $i++) { $l = [double](Invoke-Pc 'window.__lcLuma()'); if ($l -ge 0) { $v += $l }; Start-Sleep -Milliseconds 250 }
    if ($v.Count -eq 0) { return $null }
    return [Math]::Round(($v | Measure-Object -Average).Average, 2)
}
function Get-LcP95([double[]]$Values) {   # nearest-rank
    $s = @($Values | Sort-Object); if ($s.Count -eq 0) { return $null }
    return $s[[Math]::Min($s.Count - 1, [Math]::Ceiling(0.95 * $s.Count) - 1)]
}

# --- Logcat filtrado: so tags LcLens/LcControls (nunca logcat sem filtro) -----------------------------------------
function Get-LcLensLog {
    $out = @(Invoke-PhoneAdb @('logcat', '-d', '-v', 'brief', '-s', 'LcLens:I', 'LcControls:I') 15)
    $rows = @()
    foreach ($l in @($out -join "`n" -split "\r?\n")) { if ($l -match 'lens=(\w+)\s+z=(\S+)\s+ms=(\d+)\s+ok=(\w+)') { $rows += [pscustomobject]@{ lens = $Matches[1]; z = $Matches[2]; ms = [int]$Matches[3]; ok = ($Matches[4] -eq 'true') } } }
    return $rows
}

# --- Mapeamento dourado de toque (porta de desktop/src/features/camera/controls-map.ts, displayToFrame) -------------------
# D6: inversa do compose Rust: giro horario total, depois espelho no quadro girado, depois fit no canvas 1920x1080.
function Get-LcFitScale($w, $h, $bw, $bh, $fit) { $sx = $bw / $w; $sy = $bh / $h; if ($fit -eq 'contain') { [Math]::Min($sx, $sy) } else { [Math]::Max($sx, $sy) } }
function Get-LcNorm($p, $size, $box) { ($p - ($box - $size) / 2) / $size }
# $px,$py = clique relativo ao elemento (px), $rect = @{w;h}, $g = get_preview_geometry. Mesma entrada de clickToGeometry (useTapFocus.ts).
function Convert-LcClickToFrame([double]$px, [double]$py, $rect, $g) {
    $cw = 1920.0; $ch = 1080.0
    $x = $px / $rect.w * $cw; $y = $py / $rect.h * $ch
    $rot = ((([Math]::Round([double]$g.rotationTotal / 90) % 4) + 4) % 4) * 90
    $fit = if ($g.cover) { 'cover' } else { 'contain' }
    $cu = Get-LcNorm $x $cw $cw; $cv = Get-LcNorm $y $ch $ch                 # elemento == canvas de saida (escala 1)
    if ($cu -lt 0 -or $cu -gt 1 -or $cv -lt 0 -or $cv -gt 1) { return $null }
    $swap = ($rot % 180) -ne 0
    $dw = if ($swap) { [double]$g.frameHeight } else { [double]$g.frameWidth }; $dh = if ($swap) { [double]$g.frameWidth } else { [double]$g.frameHeight }
    $fs = Get-LcFitScale $dw $dh $cw $ch $fit
    $u0 = Get-LcNorm $x ($dw * $fs) $cw; $v = Get-LcNorm $y ($dh * $fs) $ch
    if ($u0 -lt 0 -or $u0 -gt 1 -or $v -lt 0 -or $v -gt 1) { return $null }
    $u = if ($g.mirror) { 1 - $u0 } else { $u0 }
    switch ($rot) { 90 { return @{ x = $v; y = 1 - $u } } 180 { return @{ x = 1 - $u; y = 1 - $v } } 270 { return @{ x = 1 - $v; y = $u } } default { return @{ x = $u; y = $v } } }
}

# --- Aba Camera do PC (mesmas receitas de Test-LcPresentation.ps1) --------------------------------------------------
function Show-LcCameraTab {
    Invoke-Pc "window.dispatchEvent(new KeyboardEvent('keydown', { key: '2', code: 'Digit2', ctrlKey: true, bubbles: true, cancelable: true })); true" | Out-Null
    Wait-Until { try { [bool](Invoke-Pc "!!document.querySelector('[data-testid=camera-tab]')") } catch { $false } } 10 'F10_NO_CAMERA_TAB'
}
function Invoke-LcMirrorClick { Invoke-Pc "(() => { const el = [...document.querySelectorAll('[data-testid=camera-tab] [role=switch]')].find(e => ['Espelhar','Mirror'].includes((e.getAttribute('aria-label') || '').trim())); if (!el) return 'NOT_FOUND'; if (el.disabled) return 'DISABLED'; el.click(); return 'CLICKED'; })()" }
function Invoke-LcRotationClick([string]$Deg) { Invoke-Pc "(() => { const el = [...document.querySelectorAll('[data-testid=camera-tab] [role=radio]')].find(e => (e.getAttribute('aria-label') || '').startsWith('$Deg')); if (!el) return 'NOT_FOUND'; if (el.disabled) return 'DISABLED'; el.click(); return 'CLICKED'; })()" }
function Get-LcGeometry { return (Invoke-Pc "window.__TAURI_INTERNALS__.invoke('get_preview_geometry')") }

# --- Preflight do aparelho ------------------------------------------------------------------------------------------
# Devolve @{ ok; reason; notices } sem imprimir serial. Exige 1 unico adb device, tela acordada/destravada e app fechado.
function Test-LcPhonePreflight {
    $notices = @()
    $devs = @(Invoke-Lt302AdbPrivate -Arguments @('devices') -TimeoutSeconds 10 | Where-Object { $_ -match '\sdevice\s*$' })
    if ($devs.Count -ne 1) { return @{ ok = $false; reason = "ADB_DEVICE_COUNT:$($devs.Count)"; notices = $notices } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $script:LcF6 = @{ Phone = $phone }                      # Invoke-PhoneAdb le Phone daqui; Start-LcInstalledSession substitui
    if (((Invoke-PhoneAdb @('shell', 'dumpsys', 'power') 10) -join "`n") -notmatch 'mWakefulness=Awake') { [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', '224') 10); Start-Sleep -Seconds 2; $notices += 'screen woken' }
    $kg = (Invoke-PhoneAdb @('shell', 'dumpsys', 'window', 'policy') 15) -join "`n"
    if ($kg -match '(?i)(isKeyguardShowing|mShowingLockscreen|keyguardShowing|mDreamingLockscreen|isStatusBarKeyguard|KeyguardServiceDelegate[^\n]*showing)\s*=\s*true') { return @{ ok = $false; reason = 'PHONE_KEYGUARD_SHOWING'; notices = $notices } }
    if ($null -ne (Get-PackageProcessId 'com.localcamera.app')) {
        Write-LcLog 'AVISO: app do celular ja estava rodando; force-stop antes de iniciar (preflight).'
        [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app') 10); Start-Sleep -Seconds 2; $notices += 'phone app force-stopped'
        if ($null -ne (Get-PackageProcessId 'com.localcamera.app')) { return @{ ok = $false; reason = 'PHONE_APP_STILL_RUNNING'; notices = $notices } }
    }
    $script:LcF6 = $null
    return @{ ok = $true; reason = $null; notices = $notices }
}
