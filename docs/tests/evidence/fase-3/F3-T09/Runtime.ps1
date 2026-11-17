[CmdletBinding()]
param([string]$Repo = 'D:\Repositorios\MyLocalCamera')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Cdp.ps1')
$started = [DateTime]::UtcNow
$run = Join-Path $PSScriptRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($run)
$owned = [Collections.Generic.List[object]]::new()
$desktop = $null
$result = 'INCOMPLETE'
$failure = $null
$snapshot = $null
$screenshot = $null
function Stage([string]$Name) { Write-Output "STAGE $Name" }
function Start-Owned([string]$Executable, [string[]]$Arguments, [string]$Name) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Executable
    $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] =
        '--remote-debugging-port=9230 --remote-debugging-address=127.0.0.1'
    foreach ($argument in $Arguments) { [void]$psi.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $psi
    [void]$process.Start()
    $owned.Add(@{
        process = $process
        name = $Name
        output = $process.StandardOutput.ReadToEndAsync()
        error = $process.StandardError.ReadToEndAsync()
    })
    return $process
}
try {
    Stage 'preflight'
    if (Get-Process desktop -ErrorAction SilentlyContinue) {
        throw 'Desktop already running; no existing app was touched'
    }
    $ports = @(1420, 48650, 9230)
    if (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalPort -in $ports }) {
        throw 'Required port occupied; no existing process was touched'
    }
    $mockExe = Join-Path $Repo 'target\debug\mock-sender.exe'
    if (!(Test-Path $mockExe)) { throw 'Build the current mock-sender before this harness' }
    Stage 'start-release-dev-runtime'
    $runtime = Start-Owned (Get-Command pwsh).Source @(
        '-NoProfile', '-Command',
        "pnpm --filter desktop tauri dev --release --no-watch`nexit `$LASTEXITCODE"
    ) 'runtime'
    $ready = $false
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $nextProgress = 0
    while ($clock.Elapsed.TotalSeconds -lt 150) {
        if ($runtime.HasExited) { throw 'Runtime exited before readiness' }
        try {
            $ready = [bool](Invoke-PreviewJS (
                "!!document.querySelector('[data-testid=preview-empty-state]')"
            ))
        } catch { $ready = $false }
        if ($ready) { break }
        if ($clock.Elapsed.TotalSeconds -ge $nextProgress) {
            Stage ("runtime-startup elapsed=" + [int]$clock.Elapsed.TotalSeconds)
            $nextProgress += 10
        }
        Start-Sleep -Milliseconds 250
    }
    if (!$ready) { throw 'Release dev app exceeded the 150s readiness deadline' }
    $listeners = @(Get-NetTCPConnection -State Listen |
        Where-Object { $_.LocalPort -eq 9230 })
    if (!$listeners.Count -or @($listeners | Where-Object {
        $_.LocalAddress -notin @('127.0.0.1', '::1')
    }).Count) { throw 'CDP listener is not confined to loopback' }
    $apps = @(Get-Process desktop | Where-Object {
        $_.StartTime.ToUniversalTime() -ge $started -and
        $_.Path -eq (Join-Path $Repo 'target\release\desktop.exe')
    })
    if ($apps.Count -ne 1) { throw 'Could not identify the owned desktop process' }
    $desktop = $apps[0]
    Stage 'instrument-only-owned-webview'
    [void](Invoke-PreviewJS @'
(() => {
  const test = window.__LC_PREVIEW_TEST = { received: 0, bytes: 0, times: [], kind: null };
  const internals = window.__TAURI_INTERNALS__;
  // Tauri defines transformCallback as non-writable. Its documented-in-source
  // debugging Map is mutable; observe registration on this one owned WebView.
  const callbacks = internals.callbacks;
  const originalSet = callbacks.set.bind(callbacks);
  callbacks.set = (id, callback) => originalSet(id, (value) => {
      if (value?.message instanceof ArrayBuffer) {
        test.kind = "ArrayBuffer";
        test.received++;
        test.bytes += value.message.byteLength;
      }
      return callback(value);
  });
  const probe = Symbol("observer-probe"), marker = () => {};
  callbacks.set(probe, marker);
  const installed = callbacks.get(probe) !== marker;
  callbacks.delete(probe);
  if (!installed) throw new Error("Channel observation was not installed");
  const originalDraw = CanvasRenderingContext2D.prototype.drawImage;
  CanvasRenderingContext2D.prototype.drawImage = function (...args) {
    const result = originalDraw.apply(this, args);
    if (this.canvas.dataset.testid === "preview-image") {
      test.times.push(performance.now());
      if (test.times.length > 600) test.times.shift();
    }
    return result;
  };
  return true;
})()
'@)
    # The URI/token are used only in memory and are never printed or persisted.
    $pairing = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $deviceId = 'F3-T09-' + [guid]::NewGuid().ToString('N')
    $stateFile = Join-Path $run 'mock-state.json'
    $mock = Start-Owned $mockExe @(
        '--uri', $pairing.qrcodeUri, '--device-id', $deviceId,
        '--name', $deviceId, '--state-file', $stateFile,
        '--file', (Join-Path $Repo 'fixtures\pattern1080.h264'),
        '--loop', '--fps', '30', '--seconds', '35'
    ) 'mock'
    Stage 'approve-only-owned-mock-via-UIA'
    [void](Wait-PreviewJS "!!document.querySelector('[role=alertdialog]')" 12)
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($desktop.MainWindowHandle)
    $dialogText = Invoke-PreviewJS "document.querySelector('[role=alertdialog]').textContent"
    if ($dialogText -notlike "*$deviceId*") { throw 'Approval is not for the owned mock' }
    $button = $null
    foreach ($label in @('Só desta vez', 'Just this time')) {
        $condition = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::NameProperty, $label)
        $button = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
        if ($button) { break }
    }
    if (!$button) { throw 'Owned approval button not found via UIA' }
    $invoke = $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $invoke.Invoke()
    [void](Wait-PreviewJS @'
(() => {
  const c = document.querySelector('[data-testid=preview-image]');
  return !!c && Number(c.dataset.previewFrames) >= 30;
})()
'@ 12)
    Stage 'sample-preview-30fps-for-10s'
    [void](Invoke-PreviewJS @'
(() => {
  const t = window.__LC_PREVIEW_TEST;
  t.received = 0; t.bytes = 0; t.times = []; t.start = performance.now();
  return true;
})()
'@)
    $sample = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Seconds 1
        $counts = Invoke-PreviewJS @'
(() => {
  const t = window.__LC_PREVIEW_TEST, c = document.querySelector('[data-testid=preview-image]');
  return { received: t.received, draws: t.times.length, fps: c?.dataset.previewFps };
})()
'@
        Stage ("sample elapsed={0:n1}s received={1} draws={2} playerFps={3}" -f
            $sample.Elapsed.TotalSeconds, $counts.received, $counts.draws, $counts.fps)
    } while ($sample.Elapsed.TotalSeconds -lt 10)
    $snapshot = Invoke-PreviewJS @'
(() => {
  const t = window.__LC_PREVIEW_TEST, c = document.querySelector('[data-testid=preview-image]');
  const elapsed = performance.now() - t.start;
  return {
    kind: t.kind, received: t.received, draws: t.times.length,
    drawFps: (t.times.length - 1) * 1000 / (t.times.at(-1) - t.times[0]),
    playerFps: Number(c?.dataset.previewFps), drops: Number(c?.dataset.previewDrops),
    meanBytes: t.bytes / t.received, megaBytesPerSecond: t.bytes / elapsed / 1000,
    elapsedMs: elapsed, dpr: devicePixelRatio,
    physicalWidth: c?.width, physicalHeight: c?.height,
    cssWidth: c?.getBoundingClientRect().width, cssHeight: c?.getBoundingClientRect().height,
    heapBytes: performance.memory?.usedJSHeapSize ?? null,
    fixtureOnly: true
  };
})()
'@
    Stage 'capture-only-synthetic-preview-canvas'
    $rect = Invoke-PreviewJS @'
(() => {
  const r = document.querySelector('[data-testid=preview-image]').getBoundingClientRect();
  return {x:r.x, y:r.y, width:r.width, height:r.height, scale:1};
})()
'@
    $shot = Invoke-PreviewCdp 'Page.captureScreenshot' @{
        format = 'png'; fromSurface = $true; captureBeyondViewport = $false; clip = $rect
    }
    $screenshot = Join-Path $run 'preview.png'
    [IO.File]::WriteAllBytes($screenshot, [Convert]::FromBase64String($shot.result.data))
    if ($snapshot.kind -ne 'ArrayBuffer' -or $snapshot.received -lt 250) {
        throw 'Raw IPC delivery criterion not reached'
    }
    if ($snapshot.drawFps -lt 28 -or $snapshot.playerFps -lt 28) {
        throw 'Preview did not sustain approximately 30 fps'
    }
    $result = 'PASS'
} catch {
    $failure = $_.Exception.Message
    Write-Output "INCOMPLETE $failure"
} finally {
    Stage 'cleanup-owned-runtime-only'
    if ($desktop -and !$desktop.HasExited) {
        [void]$desktop.CloseMainWindow()
        [void]$desktop.WaitForExit(3000)
    }
    foreach ($entry in $owned) {
        $process = $entry.process
        if (!$process.HasExited) { $process.Kill($true) }
        if (!$process.WaitForExit(5000)) { throw 'Owned process cleanup exceeded 5s' }
        foreach ($stream in @('output', 'error')) {
            if ($entry[$stream].Wait(3000)) {
                $entry[$stream].GetAwaiter().GetResult() |
                    Set-Content -Encoding utf8 (Join-Path $run "$($entry.name)-$stream.log")
            }
        }
    }
    if ($stateFile -and (Test-Path $stateFile)) { Remove-Item -LiteralPath $stateFile }
    $evidence = [ordered]@{
        test = 'F3-T09-AT-3.04'; result = $result; failure = $failure
        startedUtc = $started.ToString('o'); finishedUtc = [DateTime]::UtcNow.ToString('o')
        decoder = 'software forced'; metrics = $snapshot; screenshot = $screenshot
        screenshotSha256 = if ($screenshot) { (Get-FileHash $screenshot).Hash } else { $null }
        dpi150and200 = 'not measured; previously accepted deviation'
        fixtureSha256 = (Get-FileHash (Join-Path $Repo 'fixtures\pattern1080.h264')).Hash
    }
    $evidence | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8 (Join-Path $run 'evidence.json')
    Write-Output ($evidence | ConvertTo-Json -Depth 8 -Compress)
    Write-Output "evidence=$run"
}
if ($result -ne 'PASS') { exit 1 }
