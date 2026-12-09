[CmdletBinding()]
param(
    [string]$Repo,
    [string]$EvidencePath,
    [int]$Seconds = 120,
    [int]$CorruptPercent = 5
)
# FT-3.01: --corrupt 5 por 120 s no desktop Release real; toast "Imagem retomada" sem spam, sem crash.
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Repo)) {
    $Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\..')).Path
}
if ([string]::IsNullOrWhiteSpace($EvidencePath)) { $EvidencePath = Join-Path $PSScriptRoot 'ft-3.01.json' }
. (Join-Path $PSScriptRoot '..\F3-T09\Cdp.ps1')
. (Join-Path $PSScriptRoot '..\F3-T11\F3T11SyntheticRuntime.ps1')

$report = [ordered]@{
    schema = 'F3GATE-FT301-v1'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    startedUtc = [DateTime]::UtcNow.ToString('o'); endedUtc = $null; elapsedMs = 0
    fixture = 'pattern1080.h264'; corruptPercent = $CorruptPercent; fps = 30; seconds = $Seconds
    desktopSha256 = $null
    toastAppearances = $null; toastTimestampsMs = $null; maxSimultaneousToasts = $null
    recoveredEvents = $null; recoveredEventListener = $false
    framesDrawnTotal = $null; framesDrawnLast10s = $null
    desktopAliveAtEnd = $false; desktopAliveThroughout = $false
    mockCompleted = $false; mockExitCode = $null; mockRuntimeMs = $null; streamElapsedMs = $null
    criteria = $null; cleanupConfirmed = $false; harnessExit = $null
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:F3T11Mock = $null

$observerJs = @'
(() => {
  if (window.__ft301) return true;
  const o = { t0: Date.now(), seen: new WeakSet(), times: [], max: 0, events: [], listening: false };
  const re = /Imagem retomada|Video resumed/i;
  const scan = () => {
    let vis = 0;
    document.querySelectorAll('[data-sonner-toast]').forEach((el) => {
      if (!re.test(el.textContent || '')) return;
      if (!o.seen.has(el)) { o.seen.add(el); o.times.push(Date.now() - o.t0); }
      if (el.getAttribute('data-removed') !== 'true') vis++;
    });
    if (vis > o.max) o.max = vis;
  };
  new MutationObserver(scan).observe(document.documentElement,
    { subtree: true, childList: true, attributes: true, characterData: true });
  setInterval(scan, 40);
  window.__ft301 = o;
  return true;
})()
'@
$listenJs = @'
(async () => {
  try {
    const T = window.__TAURI_INTERNALS__;
    const id = T.transformCallback(() => window.__ft301.events.push(Date.now() - window.__ft301.t0));
    await T.invoke('plugin:event|listen',
      { event: 'session://decode-recovered', target: { kind: 'Any' }, handler: id });
    window.__ft301.listening = true;
    return true;
  } catch (e) { return false; }
})()
'@
$preStream = {
    [void](Invoke-PreviewJS $observerJs)
    $report.recoveredEventListener = [bool](Invoke-PreviewJS $listenJs)
}
$verify = {
    param($desktop, $hwnd)
    $report.desktopSha256 = $desktop.F3T11Sha256.Substring(0, 4)
    $mock = $script:F3T11Mock
    if (!$mock) { throw 'FT301_MOCK_HANDLE_MISSING' }
    $samples = [Collections.Generic.List[object]]::new()
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $alive = $true
    $deadline = $Seconds + 20
    while ($watch.Elapsed.TotalSeconds -lt $deadline) {
        if ($mock.HasExited) { break }
        $desktop.Refresh()
        if ($desktop.HasExited) { $alive = $false; break }
        try {
            $f = Invoke-PreviewJS "(()=>{const c=document.querySelector('[data-testid=preview-image]');return c?Number(c.dataset.previewFrames):-1})()"
            $samples.Add([pscustomobject]@{ s = $watch.Elapsed.TotalSeconds; f = [int]$f })
        } catch { }
        Start-Sleep -Milliseconds 1000
    }
    $report.streamElapsedMs = [int]$watch.Elapsed.TotalMilliseconds
    $desktop.Refresh()
    $report.desktopAliveThroughout = $alive
    $report.desktopAliveAtEnd = $alive -and !$desktop.HasExited
    $report.mockCompleted = $mock.HasExited
    if ($mock.HasExited) {
        $report.mockExitCode = $mock.ExitCode
        $report.mockRuntimeMs = [int]($mock.ExitTime - $mock.StartTime).TotalMilliseconds
    }
    $state = Invoke-PreviewJS "(()=>({times:window.__ft301.times,max:window.__ft301.max,events:window.__ft301.events.length}))()"
    $report.toastAppearances = @($state.times).Count
    $report.toastTimestampsMs = @($state.times)
    $report.maxSimultaneousToasts = [int]$state.max
    $report.recoveredEvents = if ($report.recoveredEventListener) { [int]$state.events } else { $null }
    if ($samples.Count -gt 0) {
        $last = $samples[$samples.Count - 1]
        $window = @($samples | Where-Object { $_.s -ge ($last.s - 10) })
        $report.framesDrawnTotal = $last.f
        $report.framesDrawnLast10s = [int]($window[$window.Count - 1].f - $window[0].f)
    }
}

try {
    Invoke-F3T11Runtime -Repo $Repo -Synthetic -Verify $verify -PreStream $preStream `
        -FixtureName 'pattern1080.h264' -MockSeconds ([string]$Seconds) `
        -MockExtraArgs @('--corrupt', [string]$CorruptPercent)
    $report.cleanupConfirmed = $true
    $report.failure = 'NONE'
} catch {
    $msg = [string]$_.Exception.Message
    $report.failure = if ($msg -match '^[A-Z0-9_]{3,64}$') { $msg } else { 'HARNESS_ERROR' }
    $report.cleanupConfirmed = ($msg -notmatch '^F3T11_CLEANUP_')
}
$leftover = @(Get-Process desktop, mock-sender -ErrorAction SilentlyContinue).Count
if ($leftover -gt 0) { $report.cleanupConfirmed = $false }
$report.criteria = [ordered]@{
    toastAtLeastOnce = ($report.toastAppearances -ge 1)
    maxSimultaneousIsOne = ($report.maxSimultaneousToasts -eq 1)
    desktopAliveFullRun = ($report.desktopAliveThroughout -and $report.desktopAliveAtEnd -and
        $report.mockRuntimeMs -ge ($Seconds * 1000 - 3000))
    framesLast10sPositive = ($report.framesDrawnLast10s -gt 0)
    mockCompleted = ($report.mockCompleted -and $report.mockExitCode -eq 0)
    cleanupConfirmed = $report.cleanupConfirmed
}
$report.status = if ($report.failure -eq 'NONE' -and
    @($report.criteria.Values | Where-Object { -not $_ }).Count -eq 0) { 'PASS' } else { 'FAIL' }
$report.endedUtc = [DateTime]::UtcNow.ToString('o')
$report.elapsedMs = [int]$clock.ElapsedMilliseconds
$report.harnessExit = if ($report.status -eq 'PASS') { 0 } else { 1 }
[IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 6),
    [Text.UTF8Encoding]::new($false))
Write-Output ("FT301 " + $report.status + " failure=" + $report.failure)
exit $report.harnessExit
