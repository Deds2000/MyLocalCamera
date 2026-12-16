# F6-T12 / PT-6.03 no Samsung real: tempo do atalho de espelho (M) até o primeiro quadro espelhado
# no canvas da prévia. Detecta o espelhamento pelos pixels: o quadro novo fica mais parecido com o
# anterior invertido do que com o anterior. Precisa de uma cena assimétrica (tenta as duas câmeras).
param([string]$EvidencePath = $null, [int]$DeadlineSeconds = 240, [int]$Samples = 12)
if (-not $EvidencePath) {
    $EvidencePath = Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-6\F6-T12\mirror-latency.json'
}
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'LcF6.Common.ps1')
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$repo = $script:LcF6Root

$probeJs = @'
(() => {
  const W = 48, H = 27;
  const src = document.querySelector('[data-testid=preview-image]');
  const off = document.createElement('canvas'); off.width = W; off.height = H;
  const ctx = off.getContext('2d', { willReadFrequently: true });
  const grab = () => {
    ctx.drawImage(src, 0, 0, W, H);
    const d = ctx.getImageData(0, 0, W, H).data, g = new Float32Array(W * H);
    for (let i = 0; i < W * H; i++) g[i] = (d[4*i] + d[4*i+1] + d[4*i+2]) / 3;
    return g;
  };
  const flip = a => { const o = new Float32Array(a.length);
    for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) o[y*W + x] = a[y*W + W-1-x];
    return o; };
  const dist = (a, b) => { let s = 0; for (let i = 0; i < a.length; i++) s += Math.abs(a[i] - b[i]); return s / a.length; };
  window.__lcAsymmetry = () => { const a = grab(); return dist(a, flip(a)); };
  window.__lcMirrorSample = () => new Promise(resolve => {
    const ref = grab(), mir = flip(ref), start = performance.now();
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'm', code: 'KeyM', bubbles: true, cancelable: true }));
    const check = () => {
      const now = grab(), dt = performance.now() - start;
      if (dist(now, mir) < 0.6 * dist(now, ref)) return resolve(Math.round(dt * 10) / 10);
      if (dt > 3000) return resolve(-1);
      requestAnimationFrame(check);
    };
    requestAnimationFrame(check);
  });
  return src ? src.tagName : 'NO_PREVIEW';
})()
'@

$report = [ordered]@{ task = 'F6-T12'; test = 'PT-6.03'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null)
    cases = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
try {
    $s = Start-LcF6Session
    $report.checks.session = $s.Checks
    $phone = $script:LcF6.Phone
    Start-Sleep -Seconds 3
    $report.checks.element = Invoke-Pc $probeJs
    $asym = [ordered]@{}
    foreach ($face in @('back', 'front')) {
        [void](Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: 'camera.active', value: '$face' }] }).then(() => true)")
        Start-Sleep -Seconds 4
        $asym[$face] = [math]::Round([double](Invoke-Pc 'window.__lcAsymmetry()'), 2)
    }
    $face = if ($asym.front -gt $asym.back) { 'front' } else { 'back' }
    $report.checks.asymmetry = $asym
    $report.checks.camera = $face
    if ($asym[$face] -lt 6) { throw 'F6_SCENE_TOO_SYMMETRIC' }
    [void](Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: 'camera.active', value: '$face' }] }).then(() => true)")
    Start-Sleep -Seconds 4
    $values = @(); $misses = 0
    for ($i = 0; $i -lt $Samples; $i++) {
        $ms = [double](Invoke-Pc 'window.__lcMirrorSample()')
        if ($ms -lt 0) { $misses++ } else { $values += $ms }
        Start-Sleep -Milliseconds 2500
    }
    if ($values.Count -lt 8) { throw "F6_TOO_FEW_SAMPLES:$($values.Count)" }
    $sorted = @($values | Sort-Object)
    $median = $sorted[[int][math]::Floor($sorted.Count / 2)]
    $p95 = $sorted[[int][math]::Ceiling(0.95 * $sorted.Count) - 1]
    $report.cases.PT603 = [ordered]@{
        status = $(if ($median -le 50) { 'PASS' } else { 'FAIL' })
        limitMs = 50; medianMs = $median; p95Ms = $p95; samplesMs = $values; misses = $misses
        method = 'keydown M no WebView -> primeiro quadro de rAF em que o canvas (48x27, cinza) fica mais proximo do quadro anterior invertido; inclui a granularidade de 1 quadro de video (~33 ms).'
    }
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    $report.status = 'INCOMPLETE'
} finally {
    $report.cleanup = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    if ($report.failure -eq 'NOT_STARTED') {
        $statuses = @($report.cases.Values | ForEach-Object { [string]$_.status })
        if ($statuses -contains 'FAIL') { $report.status = 'FAIL'; $report.failure = 'CHECKS_FAILED' }
        else { $report.status = 'PASS'; $report.failure = 'NONE' }
    }
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    if ($script:LcF6 -and $script:LcF6.Work) { Remove-Item -LiteralPath $script:LcF6.Work -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host "F6MIRRORLAT $($report.status) failure=$($report.failure) t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
