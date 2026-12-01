[CmdletBinding()]
param([string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\..')).Path)
$ErrorActionPreference = 'Stop'
$Repo = [IO.Path]::GetFullPath($Repo)
$evidenceDir = [IO.Path]::GetFullPath($PSScriptRoot)
$evidencePath = Join-Path $evidenceDir 'at-3.11.json'
$attemptEvidencePath = Join-Path $evidenceDir "at-3.11-incomplete-$([guid]::NewGuid().ToString('N')).json"
$startedUtc = [DateTime]::UtcNow
$report = [ordered]@{
    schema = 'F3-T14a2-AT311-v1'; criterion = 'AT-3.11'
    startedUtc = $startedUtc.ToString('o'); finishedUtc = $null
    status = 'INCOMPLETE'; failureCode = 'NOT_RUN'
    cleanupConfirmed = $false; screenshotCleanupConfirmed = $true
    windowOwnershipConfirmed = $false; panelWidthsPass = $false; iconBreakpointPass = $false
    noClippingPass = $false
    failureStage = $null; resizeAttempt = $null
    desktopSha256 = $null; pairingRedacted = $false
    viewports = [Collections.Generic.List[object]]::new()
    screenshots = [Collections.Generic.List[object]]::new()
}
$script:report = $report
$script:verifySucceeded = $false
$script:captures = [Collections.Generic.List[object]]::new()
$script:ownedScreenshotFiles = [Collections.Generic.List[string]]::new()
$script:viewportProbe = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'ViewportProbe.js') -Raw
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T11\F3T11SyntheticRuntime.ps1')
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
function Set-AT311Stage([string]$Name) {
    if ($Name -notmatch '^[a-z0-9-]{1,48}$') { throw 'Invalid AT-3.11 stage' }
    $script:stage = $Name
    Write-Output "AT311_STAGE $Name"
}

function Capture-AT311Page([int]$Width, [int]$Height, [string]$Name) {
    $redacted = Invoke-PreviewJS @'
(() => {
  const qr = document.querySelector('[data-testid="preview-empty-state"] [role="img"]');
  const caption = document.querySelector('[data-testid="preview-empty-state"] [data-testid="network-caption"]');
  if (!qr || !caption || !document.querySelector('[data-testid="camera-tab"]')) return false;
  const id = 'at311-hide-pairing';
  if (!document.getElementById(id)) {
    const style = document.createElement('style');
    style.id = id;
    style.textContent = `
      [data-testid="preview-empty-state"] [role="img"],
      [data-testid="preview-empty-state"] [data-testid="network-caption"] { opacity: 0 !important; }
    `;
    document.head.append(style);
  }
  return [qr, caption].every((node) => getComputedStyle(node).opacity === '0');
})()
'@
    if (!$redacted) { throw 'AT311_PAIRING_REDACTION_UNCONFIRMED' }
    $report.pairingRedacted = $true
    $answer = Invoke-PreviewCdp 'Page.captureScreenshot' @{
        format = 'png'
        fromSurface = $true
        captureBeyondViewport = $false
    }
    $bytes = [Convert]::FromBase64String([string]$answer.result.data)
    if ($bytes.Length -lt 24 -or
        [BitConverter]::ToString($bytes[0..7]) -ne '89-50-4E-47-0D-0A-1A-0A') {
        throw 'AT311_SCREENSHOT_INVALID'
    }
    $pixelWidth = [BitConverter]::ToInt32([byte[]]@($bytes[19],$bytes[18],$bytes[17],$bytes[16]), 0)
    $pixelHeight = [BitConverter]::ToInt32([byte[]]@($bytes[23],$bytes[22],$bytes[21],$bytes[20]), 0)
    if ($pixelWidth -lt $Width -or $pixelHeight -lt $Height -or
        $pixelWidth -gt 8192 -or $pixelHeight -gt 4320) {
        throw 'AT311_SCREENSHOT_BOUNDS_INVALID'
    }
    $path = Join-Path $evidenceDir ("at-3.11-{0}.png" -f $Name)
    if ((Test-Path -LiteralPath $path) -or
        @($script:captures | Where-Object { $_.path -eq $path }).Count -gt 0) {
        throw 'AT311_SCREENSHOT_ALREADY_EXISTS'
    }
    $script:captures.Add([pscustomobject]@{
        path = $path
        bytes = $bytes
        width = $pixelWidth
        height = $pixelHeight
        viewportWidth = $Width
        viewportHeight = $Height
    })
}
$verify = {
    param($desktop, $hwnd)
    try {
        Set-AT311Stage 'owned-window'
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        $process = Get-Process -Id $desktop.Id -ErrorAction Stop
        $root = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$hwnd)
        if (!$root -or $root.Current.ProcessId -ne $process.Id -or
            [IntPtr]$process.MainWindowHandle -ne [IntPtr]$hwnd) {
            throw 'AT311_OWNED_WINDOW_INVALID'
        }
        $report.windowOwnershipConfirmed = $true
        $report.desktopSha256 = $desktop.F3T11Sha256
        Set-AT311Stage 'click-camera-tab'
        # Radix activates on mouse down; HTMLElement.click() skips that event.
        $point = Invoke-PreviewJS @'
(() => {
  const tab = document.querySelector('[data-testid="tab-camera"]');
  if (!(tab instanceof HTMLButtonElement) || tab.disabled) return null;
  const rect = tab.getBoundingClientRect();
  const x = rect.left + rect.width / 2;
  const y = rect.top + rect.height / 2;
  return tab.contains(document.elementFromPoint(x, y)) ? { x, y } : null;
})()
'@
        if (!$point) { throw 'AT311_CAMERA_TAB_NOT_HITTABLE' }
        [void](Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{
            type = 'mousePressed'; x = $point.x; y = $point.y; button = 'left'; buttons = 1; clickCount = 1
        })
        [void](Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{
            type = 'mouseReleased'; x = $point.x; y = $point.y; button = 'left'; buttons = 0; clickCount = 1
        })
        Set-AT311Stage 'wait-camera-selected'
        [void](Wait-PreviewJS "!!document.querySelector('[data-testid=tab-camera][aria-selected=true]')" 10)
        Set-AT311Stage 'wait-camera-content'
        [void](Wait-PreviewJS "!!document.querySelector('[data-testid=camera-tab]')" 10)
        Set-AT311Stage 'camera-tab-selected'
        $transform = $null
        if (!$root.TryGetCurrentPattern([System.Windows.Automation.TransformPattern]::Pattern, [ref]$transform)) {
            throw 'AT311_UIA_RESIZE_UNAVAILABLE'
        }
        Set-AT311Stage 'read-dpi-scale'
        $viewportExpression = '({width:innerWidth,height:innerHeight,dpr:devicePixelRatio})'
        $initial = Invoke-PreviewJS $viewportExpression
        $bounds = $root.Current.BoundingRectangle
        if ($initial.width -lt 1 -or $initial.height -lt 1 -or $bounds.Width -lt 1 -or $bounds.Height -lt 1) {
            throw 'AT311_INITIAL_BOUNDS_INVALID'
        }
        $dpr = [double]$initial.dpr
        if (![double]::IsFinite($dpr) -or $dpr -lt 0.5 -or $dpr -gt 3) {
            throw 'AT311_DPI_SCALE_INVALID'
        }
        $sizes = @([pscustomobject]@{ width = 1280; expectedPanel = 380; name = '1280' },
            [pscustomobject]@{ width = 1100; expectedPanel = 340; name = '1100' },
            [pscustomobject]@{ width = 960; expectedPanel = 300; name = '960' })
        foreach ($size in $sizes) {
            Set-AT311Stage ("resize-{0}" -f $size.name)
            # Scale the change in viewport size, retaining the original window frame.
            $windowWidth = [Math]::Round($bounds.Width + ($size.width - $initial.width) * $dpr)
            $windowHeight = [Math]::Round($bounds.Height + (800 - $initial.height) * $dpr)
            $report.resizeAttempt = [ordered]@{
                targetWidth = $size.width; targetHeight = 800; devicePixelRatio = $dpr
                initialWindowWidth = $bounds.Width; initialWindowHeight = $bounds.Height
                initialViewportWidth = $initial.width; initialViewportHeight = $initial.height
                requestedWindowWidth = $windowWidth; requestedWindowHeight = $windowHeight
                observedViewport = $null; observedWindowWidth = $null; observedWindowHeight = $null
            }
            try {
                $transform.Resize($windowWidth, $windowHeight)
                [void](Wait-PreviewJS (
                    "innerWidth === {0} && Math.abs(innerHeight-800) <= 2" -f $size.width
                ) 12)
            } catch {
                try {
                    $report.resizeAttempt.observedViewport = Invoke-PreviewJS $viewportExpression
                } catch {
                    $report.resizeAttempt.observedViewport = 'CDP_UNAVAILABLE'
                }
                try {
                    $observed = $root.Current.BoundingRectangle
                    $report.resizeAttempt.observedWindowWidth = $observed.Width
                    $report.resizeAttempt.observedWindowHeight = $observed.Height
                } catch {
                    $report.resizeAttempt.observedWindowStatus = 'UIA_UNAVAILABLE'
                }
                throw
            }
            $report.resizeAttempt = $null
            $sample = Invoke-PreviewJS $script:viewportProbe
            if ($sample -and $sample.viewportWidth -ne $size.width) { throw 'AT311_VIEWPORT_CHANGED' }
            if (!$sample.tabLabelsFit) { throw 'AT311_TAB_LABEL_CLIPPED' }
            if (!$sample.previewHintFits) { throw 'AT311_PREVIEW_HINT_CLIPPED' }
            if (!$sample -or $sample.tabCount -ne 4 -or $sample.panelHook -ne $size.expectedPanel -or
                [Math]::Abs([double]$sample.panelWidth - $size.expectedPanel) -gt 1 -or
                !$sample.panelInsideViewport -or !$sample.tabsInsidePanel -or
                !$sample.contentInsidePanel -or !$sample.scrollViewportInsideContent -or
                !$sample.startVisible -or !$sample.contentReachable -or
                !$sample.pageNoHorizontalOverflow -or !$sample.pageNoVerticalOverflow -or
                !$sample.panelNoHorizontalOverflow -or !$sample.tabListNoHorizontalOverflow) {
                throw 'AT311_PANEL_GEOMETRY_FAILED'
            }
            $expectCompact = $size.width -lt 1100
            $expectText = !$expectCompact
            $tabNames = @($sample.tabNames)
            $uniqueTabNames = @($tabNames | Select-Object -Unique)
            $ptNames = @('Conexão','Câmera','Áudio','Ajustes')
            $enNames = @('Connection','Camera','Audio','Settings')
            $ptLabelsMatch = @($tabNames | Where-Object { $_ -notin $ptNames }).Count -eq 0
            $enLabelsMatch = @($tabNames | Where-Object { $_ -notin $enNames }).Count -eq 0
            $labelsMatch = $tabNames.Count -eq 4 -and $uniqueTabNames.Count -eq 4 -and
                ($ptLabelsMatch -or $enLabelsMatch)
            $textMatch = if ($expectText) {
                @($sample.tabText | Where-Object { $_.Length -gt 0 }).Count -eq 4
            } else {
                @($sample.tabText | Where-Object { $_.Length -gt 0 }).Count -eq 0
            }
            if ($sample.compact -ne $expectCompact -or !$labelsMatch -or !$textMatch) {
                throw 'AT311_TAB_BREAKPOINT_FAILED'
            }
            if (!$sample.cameraSelected) { throw 'AT311_CAMERA_TAB_NOT_SELECTED' }
            $report.viewports.Add([ordered]@{
                requestedWidth = $size.width
                viewportWidth = [int]$sample.viewportWidth
                viewportHeight = [int]$sample.viewportHeight
                panelWidth = [int][Math]::Round($sample.panelWidth)
                panelWidthHook = [int]$sample.panelHook
                compactTabs = [bool]$sample.compact
                fourAccessibleTabs = [bool]$labelsMatch
                labelVisibilityMatchesBreakpoint = [bool]$textMatch
                labelsFit = [bool]$sample.tabLabelsFit
                previewHintVisible = [bool]$sample.previewHintFits
                noHorizontalOverflow = $true
                noVerticalClipping = [bool]$sample.contentReachable
                screenshot = ("at-3.11-{0}.png" -f $size.name)
            })
            Capture-AT311Page -Width $size.width -Height 800 -Name $size.name
        }
        $report.panelWidthsPass = $true
        $report.iconBreakpointPass = $true
        $report.noClippingPass = $true
        $report.status = 'PASS'
        $report.failureCode = 'NONE'
        $script:verifySucceeded = $true
        Set-AT311Stage 'verify-complete'
    } catch {
        $report.status = 'INCOMPLETE'
        $report.failureStage = $script:stage
        $report.failureCode = if ($_.Exception.Message -ceq 'Preview page condition exceeded its deadline') {
            'AT311_PREVIEW_WAIT_TIMEOUT'
        } elseif ($_.Exception.Message -match '^AT311_[A-Z0-9_]+$') {
            $_.Exception.Message
        } else { 'AT311_VERIFICATION_FAILED' }
        Write-Output "AT311_VERIFY_FAILURE $($report.failureCode)"
    }
}
try {
    if (Test-Path -LiteralPath $evidencePath) { throw 'AT311_EVIDENCE_ALREADY_EXISTS' }
    if (@('1280','1100','960' | ForEach-Object { Join-Path $evidenceDir "at-3.11-$_.png" } |
        Where-Object { Test-Path -LiteralPath $_ }).Count -gt 0) {
        throw 'AT311_SCREENSHOT_ALREADY_EXISTS'
    }
    [void][IO.Directory]::CreateDirectory($evidenceDir)
    Set-AT311Stage 'runtime-launch'
    Invoke-F3T11Runtime -Repo $Repo -Verify $verify
    $report.cleanupConfirmed = $true
    if (!$script:verifySucceeded) { $report.status = 'INCOMPLETE' }
} catch {
    if ($report.failureCode -eq 'NOT_RUN') {
        $report.failureCode = if ($_.Exception.Message -match '^AT311_[A-Z0-9_]+$') {
            $_.Exception.Message
        } else { 'AT311_RUNTIME_OR_CLEANUP_FAILED' }
    }
} finally {
    if ($report.status -eq 'PASS' -and $report.cleanupConfirmed) {
        try {
            foreach ($capture in $script:captures) {
                $stream = [IO.File]::Open($capture.path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                $script:ownedScreenshotFiles.Add($capture.path)
                try { $stream.Write($capture.bytes, 0, $capture.bytes.Length) } finally { $stream.Dispose() }
                $report.screenshots.Add([ordered]@{
                    file = [IO.Path]::GetFileName($capture.path)
                    width = $capture.width
                    height = $capture.height
                    viewportWidth = $capture.viewportWidth
                    viewportHeight = $capture.viewportHeight
                    sha256 = (Get-FileHash -LiteralPath $capture.path -Algorithm SHA256).Hash
                })
            }
        } catch {
            $screenshotCleanupFailed = $false
            foreach ($path in $script:ownedScreenshotFiles) {
                try {
                    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction Stop }
                    if (Test-Path -LiteralPath $path) { $screenshotCleanupFailed = $true }
                } catch {
                    $screenshotCleanupFailed = $true
                }
            }
            $report.screenshots.Clear()
            $report.screenshotCleanupConfirmed = !$screenshotCleanupFailed
            $report.status = 'INCOMPLETE'
            $report.failureCode = if ($screenshotCleanupFailed) {
                'AT311_SCREENSHOT_CLEANUP_FAILED'
            } else {
                'AT311_SCREENSHOT_PERSIST_FAILED'
            }
        }
    }
    $report.finishedUtc = [DateTime]::UtcNow.ToString('o')
    $json = $report | ConvertTo-Json -Depth 8
    $outputPath = if ($report.status -eq 'PASS' -and $report.cleanupConfirmed) {
        $evidencePath
    } else {
        $attemptEvidencePath
    }
    $tempPath = $outputPath + '.tmp'
    [IO.File]::WriteAllText($tempPath, $json, [Text.UTF8Encoding]::new($false))
    [IO.File]::Move($tempPath, $outputPath)
}
if ($report.status -ne 'PASS' -or !$report.cleanupConfirmed) {
    throw "AT-3.11 incomplete: $($report.failureCode)"
}
Get-Content -LiteralPath $evidencePath -Raw
